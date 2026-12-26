mod composite;
mod delivery;
mod devices;
mod effects;
mod layout;
mod mastering;
mod midi;
mod pcm;
mod rates;
mod routing;
mod stream_patch;
#[cfg(test)]
use pcm::valid;
mod studio;
mod transport;
mod wake;
use layout::OUT;
use std::{
    ffi::{c_char, CStr},
    net::{Ipv4Addr, UdpSocket},
    os::fd::{AsRawFd, OwnedFd},
    sync::{
        atomic::{AtomicBool, AtomicU32 as U, AtomicU64, Ordering::*},
        Mutex,
    },
    thread,
    time::{Duration, Instant},
};
type F = [f32; 2];
const Z: F = [0.; 2];
const N: usize = 16384;
// Single producer and consumer per queue. Publish once per block.
struct Queue {
    data: [AtomicU64; N],
    w: U,
    r: U,
}
impl Queue {
    const fn new() -> Self {
        Self {
            data: [const { AtomicU64::new(0) }; N],
            w: U::new(0),
            r: U::new(0),
        }
    }
    fn push(&self, n: usize, mut read: impl FnMut(usize) -> F) {
        let w = self.w.load(Relaxed);
        if w.wrapping_sub(self.r.load(Acquire)) as usize + n > N {
            return;
        }
        for j in 0..n {
            let [a, b] = read(j);
            self.data[(w as usize + j) % N]
                .store(a.to_bits() as u64 | ((b.to_bits() as u64) << 32), Relaxed);
        }
        self.w.store(w.wrapping_add(n as u32), Release);
    }
    fn len(&self) -> usize {
        self.w.load(Acquire).wrapping_sub(self.r.load(Relaxed)) as usize
    }
    fn pop(&self, out: &mut [F], limit: usize) -> bool {
        self.pop_at(out, limit, self.w.load(Acquire))
    }
    fn pop_at(&self, out: &mut [F], limit: usize, end: u32) -> bool {
        let h = end.wrapping_sub(self.r.load(Relaxed)) as usize;
        if h < out.len() {
            out.fill(Z);
            return false;
        }
        let r =
            self.r
                .load(Relaxed)
                .wrapping_add(if h > limit { (h - out.len()) as u32 } else { 0 });
        for (j, f) in out.iter_mut().enumerate() {
            let v = self.data[(r as usize + j) % N].load(Relaxed);
            *f = [f32::from_bits(v as u32), f32::from_bits((v >> 32) as u32)];
        }
        self.r.store(r.wrapping_add(out.len() as u32), Release);
        true
    }
}
static Q: [Queue; 24] = [const { Queue::new() }; 24];
static PARAM: [[U; 9]; 16] = [const { [const { U::new(0) }; 9] }; 16];
static PEAK: [[U; 2]; 16] = [const { [const { U::new(0) }; 2] }; 16];
static STATS: [U; 5] = [const { U::new(0) }; 5];
static INSERT: AtomicBool = AtomicBool::new(false);
#[no_mangle]
pub extern "C" fn main_insert(enabled: i32) {
    INSERT.store(enabled != 0, Release);
}
static SMOOTH_RX: AtomicBool = AtomicBool::new(true);
#[no_mangle]
pub extern "C" fn smooth_rx(on: i32) {
    SMOOTH_RX.store(on != 0, Relaxed);
}
static JITTER: U = U::new(1);
static RATE: U = U::new(48000);
static SEND: AtomicBool = AtomicBool::new(false);
static LIVE: AtomicBool = AtomicBool::new(false);
static SIGNALED: AtomicBool = AtomicBool::new(false);
static WAKE: U = U::new(0);
#[no_mangle]
pub extern "C" fn traffic(i: usize) -> u32 {
    STATS[i].load(Relaxed)
}
#[no_mangle]
pub extern "C" fn control(
    i: usize,
    g: f32,
    p: f32,
    flags: u32,
    routes: u32,
    lo: f32,
    mid: f32,
    hi: f32,
    gate: f32,
    comp: f32,
) {
    for (k, x) in [g, p, lo, mid, hi, gate, comp].iter().enumerate() {
        PARAM[i][k].store(x.to_bits(), Relaxed)
    }
    PARAM[i][7].store(flags, Relaxed);
    PARAM[i][8].store(
        if i == 0 && flags & 8 == 0 {
            routes & !8
        } else {
            routes
        },
        Release,
    );
}
#[no_mangle]
pub extern "C" fn meter(i: usize, c: usize) -> f32 {
    f32::from_bits(PEAK[i][c].swap(0, Relaxed))
}
#[derive(Clone, Copy)]
struct Filter {
    rack: studio::Rack,
    low: F,
    broad: F,
    env: f32,
    reduce: f32,
    gain: f32,
}
const EMPTY: Filter = Filter {
    rack: studio::EMPTY_RACK,
    low: Z,
    broad: Z,
    env: 0.,
    reduce: 1.,
    gain: 0.,
};
struct State {
    scratch: [[F; 512]; 8],
    masters: [mastering::Master; 16],
    ducker: [routing::Ducker; 16],
    levels: [f32; 16],
    player_eq: studio::Rack,
    space: effects::Space,
    bands: [effects::Bands; 16],
    receiver: [studio::Receiver; 16],
    fx: [layout::Fx; 16],
    filters: [Filter; 16],
}
const INIT: State = State {
    scratch: [[Z; 512]; 8],
    masters: [mastering::CLEAR; 16],
    ducker: [routing::OFF; 16],
    levels: [0.; 16],
    player_eq: studio::EMPTY_RACK,
    space: effects::SPACE,
    bands: [effects::FLAT; 16],
    receiver: [studio::RECEIVER; 16],
    fx: [layout::CLEAN; 16],
    filters: [EMPTY; 16],
};
// Owned exclusively by strip 3's Core Audio callback until all devices stop.
static mut STATE: State = INIT;
// One snapshot and one coefficient pair for all strips and buses in a block.
#[derive(Clone, Copy)]
struct Tone {
    rate: f32,
    low: f32,
    broad: f32,
}
impl Tone {
    fn current() -> Self {
        let rate = RATE.load(Relaxed) as f32;
        Self {
            rate,
            low: 1. - (-1256. / rate).exp(),
            broad: 1. - (-25132. / rate).exp(),
        }
    }
}
fn fx<const INPUT: bool>(i: usize, s: &mut Filter, buf: &mut [F], solo: bool, tone: Tone) -> f32 {
    let p = &PARAM[i];
    let flags = p[7].load(Relaxed);
    let [g, pan, l, m, h, gate, comp] = std::array::from_fn(|j| f32::from_bits(p[j].load(Relaxed)));
    let gain = if flags & 1 != 0 || solo && flags & 2 == 0 {
        0.
    } else {
        g
    };
    let mut peaks = Z;
    let ceiling = studio::ceiling(i);
    let (rate, a, b) = (tone.rate, tone.low, tone.broad);
    studio::before(i, &mut s.rack, buf, rate);
    // Common transparent strip. Keep the detector and tone histories current
    // so engaging dynamics or changing tone mid-stream has no cold start.
    if s.reduce == 1.
        && gate == 0.
        && comp == 0.
        && studio::value(i, 23) == 0.
        && l == 1.
        && m == 1.
        && h == 1.
        && flags & 4 == 0
        && pan == 0.
    {
        for f in buf {
            s.gain += (gain - s.gain) * 0.04;
            s.env = (s.env * 0.9995).max(f[0].abs()).max(f[1].abs());
            for c in 0..2 {
                let x = f[c];
                s.low[c] += a * (x - s.low[c]);
                s.broad[c] += b * (x - s.broad[c]);
                f[c] = if gain == 0. { 0. } else { x * s.gain };
            }
            studio::limit(&mut s.rack, f, ceiling);
            if INPUT {
                for c in 0..2 {
                    peaks[c] = peaks[c].max(f[c].abs())
                }
            }
        }
        return if INPUT { publish_peak(i, peaks) } else { 0. };
    }
    let threshold = studio::value(i, 20);
    let threshold = if threshold == 0. {
        0.18
    } else {
        10f32.powf(threshold / 20.)
    };
    let attack = 1. - (-1000. / (rate * studio::value(i, 21).max(0.5))).exp();
    let decay = 1. - (-1000. / (rate * studio::value(i, 22).max(10.))).exp();
    let noise = studio::value(i, 23);
    let floor = if noise == 0. {
        0.
    } else {
        10f32.powf((-70. + noise * 4.) / 20.)
    };
    for f in buf {
        if flags & 4 != 0 {
            *f = [(f[0] + f[1]) * 0.5; 2]
        }
        s.gain += (gain - s.gain) * 0.04;
        s.env = (s.env * 0.9995).max(f[0].abs()).max(f[1].abs());
        let target = if s.env < gate {
            0.
        } else if s.env < floor {
            (s.env / floor).powi(2)
        } else {
            1. / (1. + comp * (s.env - threshold).max(0.))
        };
        let smoothing = if target < s.reduce { attack } else { decay };
        s.reduce += (target - s.reduce) * smoothing;
        let dyn_gain = s.reduce;
        for c in 0..2 {
            let x = f[c];
            s.low[c] += a * (x - s.low[c]);
            s.broad[c] += b * (x - s.broad[c]);
            let y = if l == 1. && m == 1. && h == 1. {
                x
            } else {
                l * s.low[c] + m * (s.broad[c] - s.low[c]) + h * (x - s.broad[c])
            };
            let balance = if c == 0 {
                1. - pan.max(0.)
            } else {
                1. + pan.min(0.)
            };
            f[c] = if gain == 0. {
                0.
            } else {
                y * s.gain * balance * dyn_gain
            };
        }
        studio::limit(&mut s.rack, f, ceiling);
        if INPUT {
            for c in 0..2 {
                peaks[c] = peaks[c].max(f[c].abs());
            }
        }
    }
    if !INPUT {
        return 0.;
    }
    publish_peak(i, peaks)
}
fn publish_peak(i: usize, peaks: F) -> f32 {
    for c in 0..2 {
        PEAK[i][c].fetch_max(peaks[c].to_bits(), Relaxed);
    }
    peaks[0].max(peaks[1])
}
fn mix(state: &mut State, playback: &[F]) {
    match layout::current() {
        0 => mix_for::<0, 2>(state, playback),
        1 => mix_for::<1, 5>(state, playback),
        _ => mix_for::<2, 8>(state, playback),
    }
}
// Specialize the inner loop once per layout. No per-sample mode checks.
#[inline(never)]
fn mix_for<const M: u32, const B: usize>(state: &mut State, playback: &[F]) {
    let n = playback.len();
    let m = M;
    let tone = Tone::current();
    // Main owns this storage. Clear only the samples rendered this tick.
    let buses: &mut [[F; 512]; B] = (&mut state.scratch[..B]).try_into().unwrap();
    for bus in buses.iter_mut() {
        bus[..n].fill(Z);
    }
    let capture = studio::record_mask(n);
    let wet = state.space.begin(n);
    let player = effects::player();
    if player != 0 {
        effects::advance(&mut state.player_eq, buses, layout::buses(m), n, player);
    }

    let mut temp = [Z; 512];
    let patch = INSERT.load(Acquire);
    let previous = state.levels;
    let rx_ends = stream_patch::Snapshot::take();
    let solo = layout::strips(m)
        .iter()
        .any(|&i| (!patch || i != 1) && PARAM[i][7].load(Relaxed) & 2 != 0);
    for &i in layout::strips(m) {
        if patch && i == 1 {
            continue;
        }
        let buf = &mut temp[..n];
        if i == 3 {
            if patch {
                let main = PARAM[3][7].load(Relaxed);
                let live =
                    main & 1 == 0 && (!solo || main & 2 != 0) && PARAM[6][7].load(Relaxed) & 1 == 0;
                Q[6].push(n, |k| if live { playback[k] } else { Z });
                devices::pull(1, &Q[1], buf);
                if capture & 2 != 0 {
                    studio::record(1, buf)
                }
                if !live || PARAM[1][7].load(Relaxed) & 1 != 0 {
                    buf.fill(Z);
                }
            } else {
                buf.copy_from_slice(playback)
            }
        } else if RXMASK.load(Relaxed) & (1 << i) != 0 {
            let j = 128usize << transport::quality(i, JITTER.load(Relaxed));
            if state.receiver[i].pull_at(&Q[i], buf, j, SMOOTH_RX.load(Relaxed), rx_ends.end(i)) {
                STATS[4].fetch_add(1, Relaxed);
                transport::count(i, 3, 1);
                transport::count(i, 4, state.receiver[i].shortfall as u32);
                STATS[3].fetch_add(1, Relaxed);
            } else if state.receiver[i].rebuffering {
                transport::count(i, 5, buf.len() as u32);
            }
        } else {
            devices::pull(i, &Q[i], buf);
        }
        if player == 0 && i == (if m == 0 { 3 } else { 4 }) {
            studio::playback(&mut state.player_eq, buf);
        }
        if capture & (1 << i) != 0 {
            studio::record(i, if patch && i == 3 { playback } else { buf });
        }
        mastering::insert(i, buf);
        state.fx[i].run(i, buf, tone.rate);
        state.ducker[i].run(i, &previous, buf);
        let modes = routing::modes(i);
        let mask = PARAM[i][8].load(Acquire) & !BLOCK[i].load(Relaxed);
        let pre = routing::pre_mask(modes) & mask;
        if pre != 0 {
            let flags = PARAM[i][7].load(Relaxed);
            if flags & 1 == 0 && (!solo || flags & 2 != 0) {
                for (slot, &b) in layout::buses(m).iter().enumerate() {
                    if pre & (1 << b) != 0 {
                        routing::add(
                            &mut buses[slot],
                            buf,
                            studio::send_gain(i, b),
                            (modes >> (8 * b)) as u8,
                        );
                    }
                }
            }
        }
        let send = wet
            && RXMASK.load(Relaxed) & (1 << i) == 0
            && PARAM[i][7].load(Relaxed) & 1 == 0
            && (!solo || PARAM[i][7].load(Relaxed) & 2 != 0);
        if send && state.space.pre(i) {
            state.space.send(i, buf);
        }
        state.levels[i] = fx::<true>(i, &mut state.filters[i], buf, solo, tone);
        if send && !state.space.pre(i) {
            state.space.send(i, buf);
        }
        for (slot, &b) in layout::buses(m).iter().enumerate() {
            if mask & !pre & (1 << b) != 0 {
                routing::add(
                    &mut buses[slot],
                    buf,
                    studio::send_gain(i, b),
                    (modes >> (8 * b)) as u8,
                );
            }
        }
    }

    let (linked, space) = devices::batch(n);
    let (pairs, group_gain) = mastering::group(m as usize, patch);
    let map = composite::snapshot(patch, pairs);
    let mapped = (map >> 48) as usize;
    if wet {
        state.space.render(n);
    }
    for (slot, &b) in layout::buses(m).iter().enumerate() {
        let bus = &mut buses[slot];
        let i = OUT[b];
        if wet {
            state.space.ret(i, &mut bus[..n]);
        }
        mastering::insert(i, &mut bus[..n]);
        state.ducker[i].run(i, &state.levels, &mut bus[..n]);
        state.bands[i].process(i, &mut bus[..n]);
        fx::<false>(i, &mut state.filters[i], &mut bus[..n], false, tone);
        studio::delay(i, &mut state.filters[i].rack, &mut bus[..n]);
        state.masters[i].run(
            i,
            &mut bus[..n],
            if slot < pairs { group_gain } else { 1. },
            pairs > 0 && i == 6,
            PARAM[i][7].load(Relaxed) & 1 != 0,
            tone.rate,
        );
        let mut peaks = Z;
        for f in &bus[..n] {
            for c in 0..2 {
                peaks[c] = peaks[c].max(f[c].abs());
            }
        }
        publish_peak(i, peaks);
        if capture & (1 << i) != 0 {
            studio::record(i, &bus[..n]);
        }
        if slot >= mapped && (!patch || i != 6) && (slot >= linked || space) {
            Q[if i == 8 { 3 } else { i }].push(n, |k| bus[k]);
        }
        if m == 0 && i == 5 && !patch {
            Q[6].push(n, |k| bus[k]);
        }
    }
    let tx = TXMASK.load(Relaxed);
    if tx != 0 {
        for (slot, &b) in layout::buses(m).iter().enumerate() {
            if tx & (1 << b) != 0 {
                stream_patch::send(b, slot, buses, n)
            }
        }
    }
    if mapped > 0 && space {
        composite::publish(map, buses, n);
    }
    if linked > 0 && space {
        devices::commit()
    }
    if capture != 0 {
        studio::end_record()
    }
}
extern "C" {
    #[cfg(target_os = "macos")]
    fn pthread_set_qos_class_self_np(class: u32, relative: i32) -> i32;

}
#[no_mangle]
pub unsafe extern "C" fn process(
    i: usize,
    x: *const f32,
    r: *const f32,
    c: usize,
    y: *mut f32,
    s: *mut f32,
    d: usize,
    n: usize,
) {
    let mut block = [Z; 512];
    for off in (0..n).step_by(512) {
        let len = (n - off).min(512);
        // Main stereo buffers already have the native frame layout. Borrow
        // for the duration of this synchronous render, never across callbacks.
        if i == 3 && c == 2 && r.is_null() {
            let frames = std::slice::from_raw_parts(x.add(off * 2).cast::<F>(), len);
            mix(&mut *std::ptr::addr_of_mut!(STATE), frames);
        } else if layout::input(i) {
            let read = |j: usize| {
                let k = off + j;
                let a = *x.add(k * c);
                [
                    a,
                    if !r.is_null() {
                        *r.add(k)
                    } else if c > 1 {
                        *x.add(k * c + 1)
                    } else {
                        a
                    },
                ]
            };
            if i == 3 {
                for k in 0..len {
                    block[k] = read(k)
                }
                mix(&mut *std::ptr::addr_of_mut!(STATE), &block[..len]);
            } else {
                Q[i].push(len, read);
            }
        } else if d == 2 && s.is_null() {
            // HAL interleaved stereo already matches a Rust frame.
            let dst = std::slice::from_raw_parts_mut(y.add(off * 2).cast::<F>(), len);
            devices::pull(i, &Q[if i == 8 { 3 } else { i }], dst);
        } else {
            devices::pull(i, &Q[if i == 8 { 3 } else { i }], &mut block[..len]);
            for j in 0..len {
                let k = off + j;
                let [a, b] = block[j];
                *y.add(k * d) = a;
                if !s.is_null() {
                    *s.add(k) = b
                } else if d > 1 {
                    *y.add(k * d + 1) = b
                } else {
                    *y.add(k) = (a + b) * 0.5
                }
            }
        }
    }
    // One pending notification covers a burst. The worker acknowledges
    // before consuming the queues so a racing producer can wake it again.
    if i == 3 && SEND.load(Relaxed) && !SIGNALED.swap(true, AcqRel) {
        if !wake::signal(WAKE.load(Relaxed) as i32) {
            SIGNALED.store(false, Release);
        }
    }
}
static WORK: Mutex<Option<(OwnedFd, thread::JoinHandle<()>)>> = Mutex::new(None);
fn header(name: &str, rate: u8, n: usize) -> [u8; 1052] {
    let mut p = [0; 1052];
    p[..8].copy_from_slice(&[86, 66, 65, 78, rate, (n - 1) as u8, 1, 1]);
    p[8..8 + name.len()].copy_from_slice(name.as_bytes());
    p
}
struct Link {
    slot: usize,
    out: bool,
    ip: Ipv4Addr,
    port: u16,
    name: String,
}
static EXTRA: Mutex<Vec<Link>> = Mutex::new(Vec::new());
static BLOCK: [U; 16] = [const { U::new(0) }; 16];
static RXMASK: U = U::new(0);
static TXMASK: U = U::new(0);
#[no_mangle]
pub extern "C" fn clear_links() {
    if LIVE.load(Acquire) {
        return;
    }
    stream_patch::clear();
    rates::clear();
    EXTRA.lock().unwrap().clear()
}
#[no_mangle]
pub unsafe extern "C" fn add_link(
    slot: usize,
    out: i32,
    addr: *const c_char,
    title: *const c_char,
    port: u16,
) -> i32 {
    let Ok(ip) = CStr::from_ptr(addr).to_string_lossy().parse::<Ipv4Addr>() else {
        return 1;
    };
    let name = CStr::from_ptr(title).to_string_lossy().into_owned();
    if name.is_empty() || name.len() > 16 || port == 0 {
        return 2;
    }
    if out == 0 && ![1, 2, 10, 11].contains(&slot) || out != 0 && slot >= 8 {
        return 2;
    }
    EXTRA.lock().unwrap().push(Link {
        slot,
        out: out != 0,
        ip,
        port,
        name,
    });
    0
}
#[no_mangle]
pub unsafe extern "C" fn network(
    bind: *const c_char,
    pc: *const c_char,
    rx: u16,
    tx: u16,
    rin: *const c_char,
    tout: *const c_char,
    hz: u32,
    nq: u32,
    quality: u32,
    listen: i32,
    send: i32,
) -> i32 {
    if LIVE.load(Acquire) {
        return 4;
    }
    if !matches!(hz, 44100 | 48000 | 96000) {
        return 5;
    }
    let string = |p| CStr::from_ptr(p).to_string_lossy().into_owned();
    let (local, remote, a, b) = (string(bind), string(pc), string(rin), string(tout));
    // Startup only, before producer threads and device callbacks. Fault in
    // queue storage here so the first wrap doesn't allocate pages during IO.
    for q in &Q {
        for j in (0..N).step_by(512) {
            q.data[j].store(0, Relaxed);
        }
    }
    RATE.store(hz, Relaxed);
    JITTER.store(nq.min(4), Relaxed);
    wake::reset();
    delivery::reset();
    let mc = midi::take();
    let no_peer = listen == 0 && send == 0 && !mc.rx && !mc.tx;
    if no_peer && EXTRA.lock().unwrap().is_empty() {
        return 0;
    }
    let Ok(ip) = (if no_peer {
        "127.0.0.1"
    } else {
        remote.as_str()
    })
    .parse::<Ipv4Addr>() else {
        return 1;
    };
    if a.len() > 16 || b.len() > 16 || a.is_empty() || b.is_empty() || a == b {
        return 2;
    }
    let Ok(sock) = UdpSocket::bind((if local.is_empty() { "0.0.0.0" } else { &local }, rx)) else {
        return 3;
    };
    let Some(wake) = wake::open(sock.as_raw_fd()) else {
        return 4;
    };
    let event = wake.as_raw_fd();
    if sock.set_nonblocking(true).is_err() {
        return 4;
    }
    SIGNALED.store(false, Release);
    WAKE.store(wake.as_raw_fd() as u32, Relaxed);
    LIVE.store(true, Release);

    let mut links = std::mem::take(&mut *EXTRA.lock().unwrap());
    if listen != 0 {
        links.push(Link {
            slot: 0,
            out: false,
            ip,
            port: rx,
            name: a,
        })
    }
    if send != 0 {
        links.push(Link {
            slot: 3,
            out: true,
            ip,
            port: tx,
            name: b,
        })
    }
    for (j, x) in links.iter().enumerate() {
        if links[..j].iter().any(|y| {
            (x.out == y.out && x.slot == y.slot)
                || ((x.out || y.out) && x.ip == y.ip && x.name == y.name)
        }) {
            LIVE.store(false, Release);
            return 2;
        }
    }
    let mut inputs = Vec::new();
    let mut outputs = Vec::new();
    for link in &links {
        if link.out {
            if !layout::buses(layout::current()).contains(&link.slot) {
                LIVE.store(false, Release);
                return 5;
            }
            outputs.push(transport::Sender::new(link, hz, quality));
        } else if let Err(code) = stream_patch::Input::configure(&mut inputs, link, hz, nq.min(4)) {
            LIVE.store(false, Release);
            return code;
        }
    }
    let Ok(mut midi) = midi::start(mc, &sock, ip, tx) else {
        LIVE.store(false, Release);
        return 4;
    };
    for group in &mut inputs {
        group.commit_group(hz);
    }
    for l in &links {
        if l.out {
            TXMASK.fetch_or(1 << l.slot, Relaxed);
        } else {
            RXMASK.fetch_or(1 << l.slot, Relaxed);
            let protect = links
                .iter()
                .filter(|x| x.out && x.ip == l.ip)
                .fold(0u32, |mask, x| mask | stream_patch::protection(x.slot));
            BLOCK[l.slot].store(protect, Release);
        }
    }
    SEND.store(!outputs.is_empty(), Release);
    let worker = thread::spawn(move || {
        // User-initiated priority for VBAN only. HAL owns device scheduling.
        #[cfg(target_os = "macos")]
        unsafe {
            let _ = pthread_set_qos_class_self_np(0x19, 0);
        }
        let mut data = [0; 1500];
        let mut buf = [Z; 1024];
        // Share backlog across streams without allocating on the worker.
        let mut flush = |outputs: &mut [transport::Sender],
                         rounds: usize,
                         scheduling: &mut Option<delivery::Worker>| {
            for _ in 0..rounds {
                let mut sent = false;
                for sender in &mut *outputs {
                    if sender.flush(&sock, &mut buf) {
                        if let Some(w) = scheduling.as_mut() {
                            w.charge(1);
                        }
                        sent = true;
                    }
                }
                if !sent {
                    break;
                }
            }
        };
        // Limit elevated scheduling to a single bidirectional PCM pair.
        // No MIDI delivery, UI work or mutex acquisition in this path.
        let eligible = midi.is_none()
            && inputs.iter().all(|x| !x.converting())
            && outputs.iter().all(|x| !x.converting())
            && inputs.len() <= 1
            && outputs.len() <= 1
            && !(inputs.is_empty() && outputs.is_empty());
        let mut scheduling = delivery::Worker::start(hz, eligible);
        while LIVE.load(Acquire) {
            let Some((tx_ready, rx_ready)) = wake::wait(event) else {
                break;
            };
            if tx_ready {
                SIGNALED.swap(false, AcqRel);
            }
            if rx_ready {
                // Bound receive work ahead of freshly queued audio.
                for index in 0..64 {
                    if index % 8 == 0 && (tx_ready || SIGNALED.load(Acquire)) {
                        flush(&mut outputs, 1, &mut scheduling);
                    }
                    let Ok((len, src)) = sock.recv_from(&mut data) else {
                        break;
                    };
                    if let Some(w) = scheduling.as_mut() {
                        w.charge(1);
                    }
                    if midi
                        .as_mut()
                        .is_some_and(|r| r.receive(&data[..len], src.ip()))
                    {
                        continue;
                    }
                    if let Some(input) = inputs
                        .iter_mut()
                        .find(|g| g.matches(&data[..len], src.ip()))
                    {
                        input.receive(&data[..len]);
                    } else {
                        STATS[2].fetch_add(1, Relaxed);
                    }
                }
            }
            flush(&mut outputs, 64, &mut scheduling);
            if let Some(w) = scheduling.as_mut() {
                w.charge(0);
            }
        }
    });
    *WORK.lock().unwrap() = Some((wake, worker));
    0
}
#[no_mangle]
pub unsafe extern "C" fn finish() {
    LIVE.store(false, Release);
    SEND.store(false, Release);
    if let Some((wake, t)) = WORK.lock().unwrap().take() {
        while !wake::signal(wake.as_raw_fd())
            && std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted
        {}
        let _ = t.join();
    }
    delivery::reset();
    delivery::network_deadline(0);
    RXMASK.store(0, Relaxed);
    TXMASK.store(0, Relaxed);
    for v in &BLOCK {
        v.store(0, Relaxed)
    }
    for q in &Q {
        q.r.store(0, Relaxed);
        q.w.store(0, Relaxed)
    }
    for v in &STATS {
        v.store(0, Relaxed)
    }
    main_insert(0);
    midi::stop();
    transport::reset();
    stream_patch::clear();
    rates::clear();
    composite::live_map(0, std::ptr::null());
    devices::reset();
    studio::reset_deck();
    STATE = INIT;
}

#[cfg(test)]
mod tests {
    use super::*;
    fn set(i: usize, flags: u32, mask: u32) {
        control(i, 1., 0., flags, mask, 1., 1., 1., 0., 0.)
    }
    #[test]
    fn matrix_and_udp() {
        unsafe {
            finish();
        }
        layout::layout(2);
        let map = [15, 14, -1, 0, 4, 4, 1, 2];
        unsafe {
            assert_eq!(composite::live_map(8, map.as_ptr()), 1);
            assert_eq!(composite::live_map(2, [16, 0].as_ptr()), 0);
        }
        let mut channels = [[Z; 512]; 8];
        for (i, c) in channels.iter_mut().enumerate() {
            c[0] = [(2 * i + 1) as f32, (2 * i + 2) as f32];
        }
        assert_eq!(composite::snapshot(true, 0), 0);
        assert_eq!(composite::snapshot(false, 3), 0);
        set(13, 1, 0);
        composite::publish(composite::snapshot(false, 0), &channels, 1);
        for (i, expect) in [(5, [16., 15.]), (6, [0., 1.]), (7, [5., 5.]), (13, Z)] {
            let mut x = [Z];
            assert!(Q[i].pop(&mut x, 4096));
            assert_eq!(x[0], expect)
        }
        set(13, 0, 0);
        unsafe { finish() }
        layout::layout(1);
        // A profile change must never replay stale headset samples or reset
        // another output. No adaptive playback reserve is introduced.
        unsafe { devices::device_clock(5, 48000., 44100., 256) }
        for hz in [16000., 44100.] {
            Q[5].push(1024, |_| [1.; 2]);
            Q[6].push(256, |_| [0.5; 2]);
            unsafe { devices::prepare_headset(48000., hz, 256) }
            assert_eq!(Q[5].len(), 1024);
            // Fresh audio written while HAL negotiates is playable immediately.
            Q[5].push(1280, |_| [0.25, -0.25]);
            devices::activate_headset();
            assert_eq!(Q[5].len(), 1280);
            let mut result = [Z; 256];
            devices::pull(5, &Q[5], &mut result);
            assert!((result[255][0] - 0.25).abs() < 0.0001);
            assert!((result[255][1] + 0.25).abs() < 0.0001);
            assert_eq!(devices::device_underruns(5), 0);
            assert!(Q[5].len() <= 281);
            Q[5].r.store(Q[5].w.load(Acquire), Release);
            assert_eq!(Q[6].len(), 256);
            assert_eq!(devices::reserve_added(5), 0);
            assert!(Q[6].pop(&mut [Z; 256], 4096));
        }
        // Race the old reader against publication on either side of u32 wrap.
        // At 48 kHz the cursor wraps in just under 25 hours of playback.
        for (start, consumed) in [(u32::MAX - 63, 0), (u32::MAX - 191, 256)] {
            Q[5].r.store(start, Relaxed);
            Q[5].w.store(start, Relaxed);
            Q[5].push(128, |_| [1.; 2]);
            unsafe { devices::prepare_headset(48000., 16000., 256) }
            Q[5].push(512, |i| [i as f32; 2]);
            if consumed > 0 {
                assert!(Q[5].pop(&mut [Z; 256], 4096));
            }
            devices::activate_headset();
            let played = consumed.max(128) - 128;
            assert_eq!(Q[5].len(), 512 - played);
            let mut sample = [Z];
            assert!(Q[5].pop(&mut sample, 4096));
            assert_eq!(sample[0], [played as f32; 2]);
            assert_eq!(devices::reserve_added(5), 0);
        }
        unsafe { finish() }
        layout::layout(1);
        // A producer commit between pair reads must not change this cycle.
        devices::sync_pairs(4);
        let ids = [5, 6, 7, 13];
        for i in ids {
            unsafe { devices::device_clock(i, 48000., 44100., 256) }
            Q[i].push(768, |k| [k as f32; 2]);
        }
        devices::commit();
        devices::sync_snapshot();
        let mut expected = [Z; 256];
        devices::pull(5, &Q[5], &mut expected);
        assert!(expected[120][0] > 100.);
        for i in ids {
            Q[i].push(1024, |_| [1.; 2]);
        }
        devices::commit();
        for i in [6, 7, 13] {
            let mut actual = [Z; 256];
            devices::pull(i, &Q[i], &mut actual);
            assert_eq!(actual, expected);
        }
        assert!(!devices::batch(N).1);
        unsafe { finish() }
        let mut recovered = [Z; 256];
        devices::pull(8, &Q[3], &mut recovered);
        assert_eq!(traffic(3), 0);
        for _ in 0..2 {
            Q[3].push(256, |_| [1.; 2]);
            devices::pull(8, &Q[3], &mut recovered);
            assert_eq!(recovered[255], [1.; 2]);
            devices::pull(8, &Q[3], &mut recovered);
            assert_eq!(recovered[0], Z);
        }
        assert_eq!(traffic(3), 2);
        assert_eq!(devices::reserve_added(8), 0);
        assert_eq!(devices::reserve_needed(8), 256);
        unsafe { finish() }
        devices::adaptive_reserve(256);
        for blocks in [1, 2, 3, 3] {
            for _ in 0..blocks {
                Q[3].push(256, |_| [1.; 2]);
                devices::pull(8, &Q[3], &mut recovered);
            }
            assert_eq!(recovered[0], [1.; 2]);
            for _ in 0..blocks {
                devices::pull(8, &Q[3], &mut recovered);
            }
            assert_eq!(recovered[0], Z);
            assert_eq!(devices::reserve_added(8), blocks.min(2) * 256);
        }
        unsafe { finish() }
        assert_eq!(devices::reserve_added(8), 0);
        devices::output_reserve(256);
        devices::adaptive_reserve(256);
        for _ in 0..4 {
            devices::pull(8, &Q[3], &mut recovered);
        }
        assert_eq!(devices::reserve_needed(8), 0);
        Q[3].push(512, |_| [1.; 2]);
        for _ in 0..7 {
            devices::pull(8, &Q[3], &mut recovered);
        }
        assert_eq!(devices::reserve_needed(8), 1536);
        Q[3].push(512, |_| [1.; 2]);
        devices::pull(8, &Q[3], &mut recovered);
        assert_eq!(devices::reserve_needed(8), 1536);
        unsafe { finish() }
        assert_eq!(devices::reserve_needed(8), 0);
        for blocks in [1, 2, 3, 4, 8] {
            devices::output_reserve(blocks * 256);
            let mut protected = [Z; 256];
            for k in 0..=blocks {
                Q[3].push(256, |_| [k as f32 + 1.; 2]);
                devices::pull(8, &Q[3], &mut protected);
                assert_eq!(protected[255], if k < blocks { Z } else { [1.; 2] });
            }
            for k in 2..=blocks + 1 {
                devices::pull(8, &Q[3], &mut protected);
                assert_eq!(protected[0], [k as f32; 2]);
            }
            assert_eq!(traffic(3), 0);
            devices::pull(8, &Q[3], &mut protected);
            assert_eq!(protected[0], Z);
            assert_eq!(traffic(3), 1);
            unsafe {
                finish();
            }
        }
        routing::verify();
        effects::compressor_response();
        unsafe {
            finish();
        }
        for i in 0..10 {
            set(i, 0, 0)
        }
        let mut out = [Z; 256];
        for mode in 0..3 {
            layout::layout(mode);
            for i in 0..16 {
                set(i, 8, 0)
            }
            for &source in layout::strips(mode) {
                for &dest in layout::buses(mode) {
                    unsafe { finish() }
                    let mut state = INIT;
                    set(source, 8, 1 << dest);
                    let sound = [[0.4, -0.25]; 256];
                    if source != 3 {
                        Q[source].push(256, |k| sound[k]);
                    }
                    let silence = [Z; 256];
                    mix(&mut state, if source == 3 { &sound } else { &silence });
                    for &bit in layout::buses(mode) {
                        let i = OUT[bit];
                        assert!(Q[if i == 8 { 3 } else { i }].pop(&mut out, N));
                        if bit == dest {
                            assert!(out[255][0] > 0.39 && out[255][1] < -0.24)
                        } else {
                            assert_eq!(out[255], Z)
                        }
                        if mode == 0 && bit == 0 {
                            let mut mirror = [Z; 256];
                            assert!(Q[6].pop(&mut mirror, N));
                            assert_eq!(out, mirror);
                        }
                    }
                    if mode > 0 && source == 3 && dest == 0 {
                        let pairs = if mode == 1 { 3 } else { 4 };
                        set(source, 8, 255);
                        for gain in [0.5, 0.] {
                            mastering::surround(pairs, gain);
                            mix(&mut state, &sound);
                            for (slot, &bit) in layout::buses(mode).iter().enumerate() {
                                let i = OUT[bit];
                                assert!(Q[if i == 8 { 3 } else { i }].pop(&mut out, N));
                                let expected = if slot < pairs as usize {
                                    0.4 * gain
                                } else {
                                    0.4
                                };
                                assert!((out[255][0] - expected).abs() < 0.01);
                                if i == 6 && gain > 0. {
                                    assert!(out[0][1].abs() < 0.01 && out[255][1] < -0.1);
                                }
                            }
                        }
                        mastering::surround(0, 1.);
                    }
                    set(source, 8, 0);
                }
            }
        }
        layout::layout(1);
        unsafe { finish() }
        set(0, 0, 24);
        assert_eq!(PARAM[0][8].load(Relaxed), 16);
        set(3, 1, 8);
        let mut st = INIT;
        mix(&mut st, &[[0.8; 2]; 256]);
        assert!(Q[3].pop(&mut out, N));
        assert_eq!(out[255], Z);
        unsafe {
            finish();
        }
        set(3, 0, 8);
        let peer = UdpSocket::bind("127.0.0.1:0").unwrap();
        let addr = peer.local_addr().unwrap();
        peer.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
        let local = UdpSocket::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap();
        let ip = c"127.0.0.1".as_ptr();
        unsafe {
            assert_eq!(add_link(1, 0, ip, c"Other".as_ptr(), addr.port()), 0);
            assert_eq!(add_link(0, 1, ip, c"Feed".as_ptr(), addr.port()), 0);
        }
        set(1, 8, 1 | 8);
        unsafe {
            assert_eq!(
                midi::midi_config(1, 1, c"MIDI1".as_ptr(), c"MIDI2".as_ptr()),
                0
            );
            assert_eq!(
                network(
                    ip,
                    ip,
                    local.port(),
                    addr.port(),
                    c"Mic".as_ptr(),
                    c"Laptop".as_ptr(),
                    48000,
                    1,
                    0,
                    1,
                    1
                ),
                0
            );
        }
        assert_eq!(midi::midi_send(0x20903c7f), 1);
        let mut serial = [0; 64];
        assert_eq!(peer.recv(&mut serial).unwrap(), 31);
        assert_eq!(&serial[..8], b"VBAN\x2e\0\0\x10");
        assert_eq!(&serial[28..31], &[0x90, 60, 127]);
        serial[8..13].copy_from_slice(b"MIDI1");
        serial[31..34].copy_from_slice(&[0xb0, 7, 42]);
        serial[34..37].copy_from_slice(&[0xe5, 1, 64]);
        for _ in 0..2 {
            peer.send_to(&serial[..37], local).unwrap();
        }
        let mut mono = header("Other", 3, 256);
        mono[6] = 0;
        mono[7] = 2;
        for v in mono[28..796].chunks_exact_mut(3) {
            v.copy_from_slice(&[0, 0, 32])
        }
        for j in [0u32, 1, 1, 3] {
            mono[24..28].copy_from_slice(&j.to_le_bytes());
            peer.send_to(&mono[..796], local).unwrap();
        }
        let mut p = header("Mic", 3, 256);
        for v in p[28..].chunks_exact_mut(2) {
            v.copy_from_slice(&8192i16.to_le_bytes());
        }
        for j in 0..4u32 {
            p[24..28].copy_from_slice(&j.to_le_bytes());
            peer.send_to(&p, local).unwrap();
        }
        for _ in 0..100 {
            if traffic(0) == 7 {
                break;
            }
            thread::sleep(Duration::from_millis(2));
        }
        assert_eq!(traffic(0), 7);
        assert_eq!(transport::stream_stat(1, 1), 1);
        assert_eq!(transport::stream_stat(1, 2), 1);
        assert_eq!(BLOCK[1].load(Relaxed), 9);
        let main = [0.5f32; 512];
        unsafe {
            process(
                3,
                main.as_ptr(),
                std::ptr::null(),
                2,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                0,
                256,
            )
        }
        let mut packet = [0; 1500];
        let mut got = [0; 2];
        for _ in 0..8 {
            let n = peer.recv(&mut packet).unwrap();
            if valid(&packet[..n], &header("Feed", 3, 64)) {
                got[0] += 1;
                assert!(packet[28..n].iter().all(|x| *x == 0));
            } else {
                assert!(valid(&packet[..n], &header("Laptop", 3, 64)));
                got[1] += 1;
                assert!(i16::from_le_bytes([packet[n - 2], packet[n - 1]]) <= 16384);
            }
        }
        assert_eq!(got, [4, 4]);
        assert_eq!(transport::stream_stat(8, 3), 256);
        assert_eq!(midi::midi_next(), 0x20903c7f);
        assert_eq!(midi::midi_next(), 0x20b0072a);
        assert_eq!(midi::midi_next(), 0x20e50140);
        assert_eq!(midi::midi_next(), 0);
        assert!(meter(1, 1) > 0.24);
        assert!(Q[9].pop(&mut out, N));
        assert!(out[255][0] > 0.24);
        // Starve both incoming streams while the output queues have room.
        for _ in 0..5 {
            unsafe {
                process(
                    3,
                    main.as_ptr(),
                    std::ptr::null(),
                    2,
                    std::ptr::null_mut(),
                    std::ptr::null_mut(),
                    0,
                    256,
                );
            }
        }
        assert_eq!(traffic(4), 2);
        assert_eq!(transport::stream_stat(0, 3), 1);
        assert_eq!(transport::stream_stat(1, 3), 1);
        unsafe {
            finish();
        }
        assert_eq!(traffic(4), 0);
        assert_eq!(transport::stream_stat(8, 3), 0);

        for i in 0..16 {
            set(i, 8, 0);
        }
        control(3, 0., 0., 8, 3, 1., 1., 1., 0., 0.);
        routing::send_modes(3, 9);
        let mut pretest = INIT;
        mix(&mut pretest, &[[0.4, 0.2]; 256]);
        assert!(Q[5].pop(&mut out, N));
        assert!((out[255][0] - 0.2).abs() < 0.001);
        assert!(Q[6].pop(&mut out, N));
        assert_eq!(out, [Z; 256]);
        set(3, 9, 3);
        mix(&mut pretest, &[[0.4; 2]; 256]);
        assert!(Q[5].pop(&mut out, N));
        assert_eq!(out, [Z; 256]);
        routing::send_modes(3, 0);
        unsafe {
            finish();
        }
        main_insert(1);
        set(3, 8, 1);
        set(1, 8, 1);
        Q[1].push(256, |_| [0.2; 2]);
        let mut inserted = INIT;
        mix(&mut inserted, &[[0.4; 2]; 256]);
        assert!(Q[6].pop(&mut out, N));
        assert_eq!(out[255], [0.4; 2]);
        assert!(Q[5].pop(&mut out, N));
        assert!((out[255][0] - 0.2).abs() < 0.001);
        set(3, 9, 1);
        mix(&mut inserted, &[[0.4; 2]; 256]);
        assert!(Q[6].pop(&mut out, N));
        assert_eq!(out, [Z; 256]);
        unsafe {
            finish();
        }
        set(3, 8, 0);
        set(1, 8, 0);
        effects::wet_config(1, 25., 0., 0.5);
        effects::wet_level(3, 1., 1., 0);
        effects::wet_level(5, 1., 1., 0);
        let mut state = INIT;
        let mut signal = [Z; 256];
        signal[200] = [0.5; 2];
        let mut peak = 0f32;
        for j in 0..10 {
            mix(&mut state, &signal);
            signal.fill(Z);
            assert!(Q[5].pop(&mut out, N));
            if j == 0 {
                assert_eq!(out, [Z; 256]);
            }
            for f in out {
                peak = peak.max(f[0].abs());
            }
            assert!(Q[6].pop(&mut out, N));
            assert_eq!(out, [Z; 256]);
        }
        assert!(peak > 0.3);
        effects::wet_config(0, 25., 0., 0.);
        effects::deck_route(1, 0.5);
        studio::deck_play(1);
        unsafe {
            studio::deck_fill([0.5f32; 512].as_ptr(), 256);
        }
        mix(&mut state, &signal);
        assert!(Q[5].pop(&mut out, N));
        assert!((out[255][0] - 0.25).abs() < 0.001);
        assert!(Q[6].pop(&mut out, N));
        assert_eq!(out, [Z; 256]);
        let tone: [F; 256] = std::array::from_fn(|k| {
            [
                (k as f32 * std::f32::consts::TAU * 1500. / 48000.).sin() * 0.1,
                0.,
            ]
        });
        studio::player_eq(3, 6.);
        unsafe {
            studio::deck_fill(tone.as_ptr().cast(), 256);
        }
        let mut mixed = [[0.2; 2]; 256];
        studio::playback(&mut state.player_eq, &mut mixed);
        assert!((mixed[232][0] - 0.4).abs() < 0.005 && mixed.iter().all(|f| f[1] == 0.2));
        studio::player_eq(3, 0.);
        studio::deck_play(0);
        effects::deck_route(0, 1.);
        unsafe {
            effects::dynamics(5, 1, [1.; 5].as_ptr());
        }
        let mut loud = [[0.8, 0.4]; 512];
        state.bands[5].process(5, &mut loud);
        assert!(loud[511][0] < 0.4 && loud[511][0] == 2. * loud[511][1]);
        unsafe {
            effects::dynamics(5, 0, [0.; 5].as_ptr());
            finish();
        }
    }
}
