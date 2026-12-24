// Block-rate parameters. Pack each band into one atomic so the callback
// never sees a partially edited coefficient set.
use super::*;
static EQ: [[AtomicU64; 12]; 17] = [const { [const { AtomicU64::new(0) }; 12] }; 17];
static OPTIONS: [[U; 25]; 16] = [const { [const { U::new(0) }; 25] }; 16];
#[no_mangle]
pub extern "C" fn band(i: usize, k: usize, hz: u32, db: f32, q: f32) {
    set_filter(i, k, hz, db, q, 0);
    set_filter(i, k + 6, hz, db, q, 0);
}
#[no_mangle]
pub extern "C" fn set_filter(i: usize, k: usize, hz: u32, db: f32, q: f32, kind: u32) {
    let packed = ((kind as u64) << 48)
        | hz.clamp(20, 20000) as u64
        | ((((db.clamp(-18., 18.) * 100.).round() as i16) as u16 as u64) << 16)
        | (((q.clamp(0.2, 12.) * 100.).round() as u64) << 32);
    EQ[i][k].store(if db == 0. && kind <= 2 { 0 } else { packed }, Relaxed);
}
#[no_mangle]
pub extern "C" fn option_value(i: usize, k: usize, x: f32) {
    OPTIONS[i][k].store(x.to_bits(), Relaxed)
}
pub fn value(i: usize, k: usize) -> f32 {
    f32::from_bits(OPTIONS[i][k].load(Relaxed))
}
fn lin(x: f32) -> f32 {
    if x == 0. {
        1.
    } else if x <= -60. {
        0.
    } else {
        10f32.powf(x / 20.)
    }
}
pub fn send_gain(i: usize, b: usize) -> f32 {
    lin(value(i, if b < 5 { b } else { b + 6 }))
}
#[derive(Copy, Clone)]
struct Bell {
    key: u64,
    coef: [f32; 5],
    s1: F,
    s2: F,
}
const FLAT: Bell = Bell {
    key: 0,
    coef: [1., 0., 0., 0., 0.],
    s1: Z,
    s2: Z,
};
impl Bell {
    fn prepare(&mut self, key: u64, rate: f32) {
        if key != self.key {
            *self = FLAT;
            if key == 0 {
                return;
            }
            self.key = key;
            let freq = (key & 65535) as f32;
            let db = ((key >> 16) as i16) as f32 / 100.;
            let q = ((key >> 32) & 65535) as f32 / 100.;
            let a = 10f32.powf(db / 40.);
            let (s, c) = (std::f32::consts::TAU * freq / rate).sin_cos();
            let alpha = s / (2. * q);
            let v = a + 1.;
            let w = a - 1.;
            let t = 2. * a.sqrt() * alpha;
            let [p0, p1, p2, d0, d1, d2] = match key >> 48 {
                1 => [
                    a * (v - w * c + t),
                    2. * a * (w - v * c),
                    a * (v - w * c - t),
                    v + w * c + t,
                    -2. * (w + v * c),
                    v + w * c - t,
                ],
                2 => [
                    a * (v + w * c + t),
                    -2. * a * (w + v * c),
                    a * (v + w * c - t),
                    v - w * c + t,
                    2. * (w - v * c),
                    v - w * c - t,
                ],
                3 => [
                    (1. + c) / 2.,
                    -1. - c,
                    (1. + c) / 2.,
                    1. + alpha,
                    -2. * c,
                    1. - alpha,
                ],
                4 => [
                    (1. - c) / 2.,
                    1. - c,
                    (1. - c) / 2.,
                    1. + alpha,
                    -2. * c,
                    1. - alpha,
                ],
                5 => [1., -2. * c, 1., 1. + alpha, -2. * c, 1. - alpha],
                6 => [alpha, 0., -alpha, 1. + alpha, -2. * c, 1. - alpha],
                _ => [
                    1. + alpha * a,
                    -2. * c,
                    1. - alpha * a,
                    1. + alpha / a,
                    -2. * c,
                    1. - alpha / a,
                ],
            };
            self.coef = [p0 / d0, p1 / d0, p2 / d0, -d1 / d0, -d2 / d0];
        }
    }
}
fn run_pair(pair: &mut [Bell], keys: [u64; 2], rate: f32, buf: &mut [F]) {
    if keys == [0, 0] && pair[0].key == 0 && pair[1].key == 0 {
        return;
    }
    for c in 0..2 {
        pair[c].prepare(keys[c], rate)
    }
    if keys == [0, 0] {
        return;
    }
    let coefs = [pair[0].coef, pair[1].coef];
    let mut s1 = [pair[0].s1[0], pair[1].s1[0]];
    let mut s2 = [pair[0].s2[0], pair[1].s2[0]];
    #[cfg(target_arch = "aarch64")]
    unsafe {
        use core::arch::aarch64::*;
        let [b0, b1, b2, a1, a2] =
            [0, 1, 2, 3, 4].map(|j| vld1_f32([coefs[0][j], coefs[1][j]].as_ptr()));
        let (mut z1, mut z2) = (vld1_f32(s1.as_ptr()), vld1_f32(s2.as_ptr()));
        for f in buf {
            let x = vld1_f32(f.as_ptr());
            let y = vfma_f32(z1, x, b0);
            z1 = vfma_f32(vfma_f32(z2, x, b1), y, a1);
            z2 = vfma_f32(vmul_f32(x, b2), y, a2);
            vst1_f32(f.as_mut_ptr(), y);
        }
        vst1_f32(s1.as_mut_ptr(), z1);
        vst1_f32(s2.as_mut_ptr(), z2);
    }
    #[cfg(not(target_arch = "aarch64"))]
    for f in buf {
        for c in 0..2 {
            let [b0, b1, b2, a1, a2] = coefs[c];
            let x = f[c];
            let y = x * b0 + s1[c];
            s1[c] = x * b1 + y * a1 + s2[c];
            s2[c] = x * b2 + y * a2;
            f[c] = y;
        }
    }
    for c in 0..2 {
        pair[c].s1[0] = s1[c];
        pair[c].s2[0] = s2[c];
    }
}
#[derive(Clone, Copy)]
pub struct Rack {
    pos: usize,
    history: usize,
    eq: [Bell; 12],
    reduction: f32,
}
pub const EMPTY_RACK: Rack = Rack {
    pos: 0,
    history: 0,
    eq: [FLAT; 12],
    reduction: 1.,
};
pub fn before(i: usize, r: &mut Rack, buf: &mut [F], rate: f32) {
    let width = value(i, 5) + 1.;
    let trim = lin(value(i, 6));
    let mode = value(i, 7) as u32;
    if width != 1. || trim != 1. || mode != 0 {
        for f in buf.iter_mut() {
            let [l, h] = *f;
            let mid = (l + h) * 0.5 * trim;
            let side = (l - h) * 0.5 * width * trim;
            *f = match mode {
                1 => [h * trim, l * trim],
                2 => [l * trim; 2],
                3 => [h * trim; 2],
                4 => [mid, side],
                5 => [mid + side, side - mid],
                _ => [mid + side, mid - side],
            };
        }
    }
    cascade(i, r, rate, buf);
}
// Three cascaded stereo biquads in one pass. Keep each stage's recurrence
// independent so the processor can overlap work across successive frames.
#[cfg(target_arch = "aarch64")]
fn triple(pair: &mut [Bell], keys: [[u64; 2]; 3], rate: f32, buf: &mut [F]) {
    for j in 0..6 {
        pair[j].prepare(keys[j / 2][j % 2], rate);
    }
    unsafe {
        use core::arch::aarch64::*;
        let p = [0, 2, 4].map(|i| {
            [0, 1, 2, 3, 4].map(|j| vld1_f32([pair[i].coef[j], pair[i + 1].coef[j]].as_ptr()))
        });
        let mut a = [0, 2, 4].map(|i| vld1_f32([pair[i].s1[0], pair[i + 1].s1[0]].as_ptr()));
        let mut b = [0, 2, 4].map(|i| vld1_f32([pair[i].s2[0], pair[i + 1].s2[0]].as_ptr()));
        for frame in buf {
            let mut x = vld1_f32(frame.as_ptr());
            for j in 0..3 {
                let [b0, b1, b2, a1, a2] = p[j];
                let y = vfma_f32(a[j], x, b0);
                a[j] = vfma_f32(vfma_f32(b[j], x, b1), y, a1);
                b[j] = vfma_f32(vmul_f32(x, b2), y, a2);
                x = y;
            }
            vst1_f32(frame.as_mut_ptr(), x);
        }
        for j in 0..3 {
            let mut s1 = Z;
            let mut s2 = Z;
            vst1_f32(s1.as_mut_ptr(), a[j]);
            vst1_f32(s2.as_mut_ptr(), b[j]);
            for c in 0..2 {
                pair[2 * j + c].s1[0] = s1[c];
                pair[2 * j + c].s2[0] = s2[c];
            }
        }
    }
}
fn cascade(i: usize, r: &mut Rack, rate: f32, buf: &mut [F]) {
    for base in [0, 3] {
        let keys = [base, base + 1, base + 2]
            .map(|k| [EQ[i][k].load(Relaxed), EQ[i][k + 6].load(Relaxed)]);
        #[cfg(target_arch = "aarch64")]
        if keys.iter().all(|k| *k != [0, 0]) {
            triple(&mut r.eq[base * 2..base * 2 + 6], keys, rate, buf);
            continue;
        }
        for (n, key) in keys.into_iter().enumerate() {
            let k = base + n;
            run_pair(&mut r.eq[2 * k..2 * k + 2], key, rate, buf);
        }
    }
}
pub fn ceiling(i: usize) -> f32 {
    lin(value(i, 8))
}
pub fn limit(r: &mut Rack, f: &mut F, max: f32) {
    let peak = f[0].abs().max(f[1].abs());
    // At unity and below ceiling both the release and clamp are identities.
    if r.reduction == 1. && peak <= max {
        return;
    }
    r.reduction += (1. - r.reduction) * 0.00035;
    if peak * r.reduction > max {
        r.reduction = max / peak;
    }
    for x in f {
        *x = (*x * r.reduction).clamp(-max, max)
    }
}
// Correction follows smoothed packet queue occupancy. Fractional phase
// persists across blocks. Do not change rate on every packet boundary.
#[derive(Clone, Copy)]
pub struct Clock {
    phase: f64,
    error: f64,
}
pub const CLOCK: Clock = Clock {
    phase: 0.,
    error: 0.,
};
impl Clock {
    #[cfg(test)]
    fn read(&mut self, q: &Queue, out: &mut [F], reserve: usize) -> bool {
        self.read_at(q, out, reserve, q.w.load(Acquire))
    }
    fn read_at(&mut self, q: &Queue, out: &mut [F], reserve: usize, published: u32) -> bool {
        let h = published.wrapping_sub(q.r.load(Relaxed)) as usize;
        let n = out.len();
        if h < n || h > reserve + 3 * n + 512 {
            *self = CLOCK;
            // After a burst resume at the configured depth. The generic
            // queue's "newest block" path drains the jitter target too,
            // making even one delayed packet force a second startup.
            if h >= n + reserve {
                let skip = h - n - reserve;
                let next = q.r.load(Relaxed).wrapping_add(skip as u32);
                q.r.store(next, Release);
            }
            return q.pop_at(out, N, published);
        }
        if h == reserve + n && self.error == 0. && self.phase == 0. {
            return q.pop_at(out, N, published);
        }
        let diff = h as f64 - (reserve + n) as f64;
        self.error += 0.012 * (diff - self.error);
        let ratio = 1. + (self.error * 0.000003).clamp(-0.0015, 0.0015);
        let end = self.phase + ratio * n as f64;
        if h < (end.ceil() as usize) + 1 {
            *self = CLOCK;
            return q.pop_at(out, N, published);
        }
        let start = q.r.load(Relaxed);
        let at = |j: usize| {
            let v = q.data[(start as usize + j) % N].load(Relaxed);
            [f32::from_bits(v as u32), f32::from_bits((v >> 32) as u32)]
        };
        for f in out {
            let j = self.phase as usize;
            let frac = self.phase.fract() as f32;
            let a = at(j);
            let b = at(j + 1);
            for c in 0..2 {
                f[c] = a[c] + (b[c] - a[c]) * frac;
            }
            self.phase += ratio;
        }
        q.r.store(start.wrapping_add(self.phase as u32), Release);
        self.phase = self.phase.fract();
        true
    }
}
// A stalled input never waits for a socket on the render thread. Fade only
// the discontinuity. The steady path copies no extra blocks, and a session
// reset discards the tail.
#[derive(Clone, Copy)]
pub struct Receiver {
    clock: Clock,
    ready: bool,
    restarting: bool,
    pub shortfall: usize,
    pub rebuffering: bool,
    last: F,
}
pub const RECEIVER: Receiver = Receiver {
    clock: CLOCK,
    ready: false,
    restarting: false,
    shortfall: 0,
    rebuffering: false,
    last: Z,
};
impl Receiver {
    // Return true exactly once on a playing -> starved transition.
    #[cfg(test)]
    fn pull(&mut self, q: &Queue, data: &mut [F], reserve: usize, smooth: bool) -> bool {
        self.pull_at(q, data, reserve, smooth, q.w.load(Acquire))
    }
    pub fn pull_at(
        &mut self,
        q: &Queue,
        data: &mut [F],
        reserve: usize,
        smooth: bool,
        published: u32,
    ) -> bool {
        if data.is_empty() {
            return false;
        }
        let available = published.wrapping_sub(q.r.load(Relaxed)) as usize;
        // A split datagram burst can already have supplied a usable prefix.
        // On the next tick take a complete block immediately if one arrived.
        // A longer gap returns to the normal jitter target, without growing it.
        let partial = self.shortfall > 0 && self.shortfall < data.len();
        self.shortfall = 0;
        self.rebuffering = false;
        if !self.ready {
            let need = data.len() + if partial { 0 } else { reserve };
            if available < need {
                self.rebuffering = self.restarting;
                data.fill(Z);
                return false;
            }
            self.ready = true;
        }
        if self.clock.read_at(q, data, reserve, published) {
            if self.restarting && smooth {
                ramp(data, None);
            }
            self.restarting = false;
            self.last = data[data.len() - 1];
            false
        } else {
            // read_at leaves a short queue untouched. Read only the frames
            // committed in the snapshot, even if more packets arrived since.
            let valid = available.min(data.len());
            self.shortfall = data.len() - valid;
            if valid > 0 {
                q.pop_at(&mut data[..valid], N, published);
                self.last = data[valid - 1];
            }
            if smooth && valid < data.len() {
                ramp(&mut data[valid..], Some(self.last));
            }
            self.ready = false;
            self.restarting = true;
            self.last = Z;
            true
        }
    }
}
fn ramp(data: &mut [F], tail: Option<F>) {
    let n = data.len().min(48);
    let step = 1. / n as f32;
    for (j, frame) in data[..n].iter_mut().enumerate() {
        let p = (j + 1) as f32 * step;
        let fade = p * p * (3. - 2. * p);
        for c in 0..2 {
            frame[c] = match tail {
                Some(end) => end[c] * (1. - fade),
                None => frame[c] * fade,
            };
        }
    }
}
static CAPTURE: [Queue; 16] = [const { Queue::new() }; 16];
// The control thread disarms before the writer drains its final block.
// Never wait in the render callback.
static WRITING: AtomicBool = AtomicBool::new(false);
static ARM: U = U::new(0);
static DROPS: U = U::new(0);
#[no_mangle]
pub extern "C" fn arm_tracks(mask: u32) {
    if mask != 0 {
        DROPS.store(0, Relaxed)
    }
    ARM.store(mask, SeqCst);
    if mask == 0 {
        while WRITING.load(SeqCst) {
            thread::yield_now();
        }
    }
}
#[no_mangle]
pub extern "C" fn arm(i: u32) {
    arm_tracks(if i == 0 { 0 } else { 1 << i })
}
pub fn record_mask(n: usize) -> u32 {
    if ARM.load(Relaxed) == 0 {
        return 0;
    }
    WRITING.store(true, SeqCst);
    let mask = ARM.load(SeqCst);
    if mask == 0 {
        end_record();
        return 0;
    }
    if mask != 0 && (0..16).any(|i| mask & (1 << i) != 0 && CAPTURE[i].len() + n > N) {
        end_record();
        DROPS.fetch_add(1, Relaxed);
        return 0;
    }
    mask
}
pub fn end_record() {
    WRITING.store(false, SeqCst)
}
pub fn record(i: usize, data: &[F]) {
    CAPTURE[i].push(data.len(), |j| data[j]);
}
#[no_mangle]
pub extern "C" fn dropped() -> u32 {
    DROPS.load(Relaxed)
}
#[no_mangle]
pub unsafe extern "C" fn drain_track(i: usize, data: *mut f32, capacity: usize) -> usize {
    let n = capacity.min(CAPTURE[i].len());
    if n > 0 {
        CAPTURE[i].pop(std::slice::from_raw_parts_mut(data.cast::<F>(), n), N);
    }
    n
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn unity_bypass_matches_limiter_and_release() {
        for cap in [0.25_f32, 0.5, 1.] {
            let mut rack = EMPTY_RACK;
            let mut gain = 1_f32;
            for i in 0..4096 {
                let mut expected = match i {
                    0 => [-0., 0.],
                    1 => [cap, -cap],
                    2 => [-cap * 0.5, cap * 0.25],
                    3 | 1800 => [-cap * 2., cap * 0.5],
                    _ => [cap * 0.3, -cap * 0.7],
                };
                let mut actual = expected;
                let peak = expected[0].abs().max(expected[1].abs());
                gain += (1. - gain) * 0.00035;
                if peak * gain > cap {
                    gain = cap / peak;
                }
                for x in &mut expected {
                    *x = (*x * gain).clamp(-cap, cap);
                }
                limit(&mut rack, &mut actual, cap);
                assert_eq!(actual.map(f32::to_bits), expected.map(f32::to_bits));
                assert_eq!(rack.reduction, gain);
            }
        }
    }

    #[test]
    fn limiter_preserves_stereo_ratio() {
        let mut rack = EMPTY_RACK;
        let mut f = [-2., 1.];
        limit(&mut rack, &mut f, 0.5);
        assert_eq!(f, [-0.5, 0.25]);
    }
    #[cfg(target_arch = "aarch64")]
    #[test]
    fn cascade_matches_individual_filters() {
        let mut reference = [FLAT; 6];
        let mut fused = reference;
        for n in [1, 63, 128, 255, 512, 17] {
            let hz = 1000u64 | (600 << 16) | (100 << 32);
            let keys = [[hz, hz + 300], [hz + 2400, 0], [hz + 50, hz + 90]];
            let mut data: Vec<F> = (0..n)
                .map(|i| [(i as f32 * 0.1).sin(), (i as f32 * 0.31).cos()])
                .collect();
            let mut check = data.clone();
            for k in 0..3 {
                run_pair(&mut reference[2 * k..2 * k + 2], keys[k], 48000., &mut data);
            }
            triple(&mut fused, keys, 48000., &mut check);
            assert_eq!(check, data);
        }
    }
    #[test]
    fn parametric_center() {
        let mut b = [FLAT; 2];
        let mut data = [Z; 4800];
        for (j, f) in data.iter_mut().enumerate() {
            f[0] = (std::f32::consts::TAU * (j % 48) as f32 / 48.).sin()
        }
        let key = 1000u64 | (600 << 16) | (100 << 32);
        run_pair(&mut b, [key, 0], 48000., &mut data);
        assert!((data[4764][0] - 1.995).abs() < 0.005);
        assert_eq!(data[4764][1], 0.);
    }
    #[test]
    fn channel_filters() {
        for kind in 0..=6u64 {
            let mut filter = [FLAT; 2];
            let mut samples = [[1., 0.25]; 4096];
            run_pair(
                &mut filter,
                [1000 | (600 << 16) | (71 << 32) | (kind << 48), 0],
                48000.,
                &mut samples,
            );
            assert!(samples.iter().all(|f| f[0].is_finite() && f[1] == 0.25));
            let expected = match kind {
                1 => 1.995,
                3 | 6 => 0.,
                _ => 1.,
            };
            assert!((samples[4095][0] - expected).abs() < 0.002);
        }
    }
    #[test]
    fn incoming_gap_edges_are_bounded_without_lookahead() {
        for smooth in [false, true] {
            let q = Queue::new();
            let mut rx = RECEIVER;
            let mut data = [Z; 256];
            let v = [0.8, -0.25];
            assert!(!rx.pull(&q, &mut data, 256, smooth));
            q.push(512, |_| v);
            for _ in 0..2 {
                assert!(!rx.pull(&q, &mut data, 256, smooth));
                assert_eq!(data, [v; 256]);
            }
            assert!(rx.pull(&q, &mut data, 256, smooth));
            if smooth {
                assert!(data[0][0] > 0.79 && data[0][1] < -0.24);
                for pair in data.windows(2) {
                    assert!(pair[1][0] <= pair[0][0] && pair[1][1] >= pair[0][1]);
                    assert!(pair[0][0] - pair[1][0] < 0.026);
                }
                assert!(data[47..].iter().all(|f| *f == Z));
            } else {
                assert_eq!(data, [Z; 256]);
            }
            assert!(!rx.pull(&q, &mut data, 256, smooth));
            assert_eq!(data, [Z; 256]);
            q.push(512, |_| v);
            assert!(!rx.pull(&q, &mut data, 256, smooth));
            assert_eq!(q.len(), 256);
            if smooth {
                assert!(data[0][0] < 0.01 && data[0][1] > -0.01);
            } else {
                assert_eq!(data[0], v);
            }
            assert!(data[47..].iter().all(|f| *f == v));
        }
    }
    #[test]
    fn partial_burst_uses_every_available_frame_immediately() {
        for count in [1, 64, 128, 192, 255] {
            for smooth in [false, true] {
                let q = Queue::new();
                let mut rx = RECEIVER;
                let mut data = [Z; 256];
                let v = [0.25, -0.5];
                q.push(512, |_| v);
                for _ in 0..2 {
                    assert!(!rx.pull(&q, &mut data, 256, smooth));
                }
                q.push(count, |k| [k as f32 + 1., -0.25]);
                assert!(rx.pull(&q, &mut data, 256, smooth));
                assert_eq!(q.len(), 0);
                assert_eq!(rx.shortfall, 256 - count);
                for (k, f) in data[..count].iter().enumerate() {
                    assert_eq!(*f, [k as f32 + 1., -0.25]);
                }
                if smooth {
                    assert_eq!(data[255], Z);
                } else {
                    assert!(data[count..].iter().all(|x| *x == Z));
                }
                q.push(512 - count, |_| v);
                assert!(!rx.pull(&q, &mut data, 256, smooth));
                assert_eq!(data[255], v);
                assert!(q.len() <= 257 - count);
            }
        }
    }
    #[test]
    fn incoming_burst_preserves_target_and_sample_order() {
        // Include the measured seven-block catch-up, all NQ settings,
        // and both a physical ring wrap and a 32-bit cursor wrap.
        for n in [64usize, 128, 256, 512] {
            for reserve in [128usize, 256, 512, 1024, 2048] {
                let q = Queue::new();
                let start = u32::MAX - 31;
                q.r.store(start, Relaxed);
                q.w.store(start, Relaxed);
                let mut clock = Clock {
                    phase: 0.75,
                    error: 200.,
                };
                let mut data = [Z; 512];
                let batch = (7 * n).max(reserve + 3 * n + 513);
                q.push(batch, |k| [k as f32, -(k as f32)]);
                assert!(clock.read(&q, &mut data[..n], reserve));
                assert_eq!(q.len(), reserve, "n={n} after {batch} frames");
                let first = batch - n - reserve;
                for (k, f) in data[..n].iter().enumerate() {
                    let x = (first + k) as f32;
                    assert_eq!(*f, [x, -x]);
                }
                assert_eq!(clock.phase, 0.);
                assert_eq!(clock.error, 0.);
                if reserve >= n {
                    // One missing tick immediately following a burst.
                    assert!(clock.read(&q, &mut data[..n], reserve));
                    assert_eq!(data[0][0], (first + n) as f32);
                }
            }
        }
    }
    #[test]
    fn incoming_clock_offset() {
        for delta in [-1i32, 1] {
            let q = Queue::new();
            let mut clock = CLOCK;
            let mut block = [Z; 128];
            q.push(256, |_| [0.25; 2]);
            for i in 0..24000 {
                let n = 128 + if i % 40 == 0 { delta } else { 0 };
                q.push(n as usize, |_| [0.25; 2]);
                assert!(clock.read(&q, &mut block, 256));
                assert!(q.len() > 100 && q.len() < 410);
                assert_eq!(block[127], [0.25; 2]);
            }
        }
    }
}

// Playback is fed by a file decoder outside the audio callback and mixed
// through the Aux strip. Only the callback advances the read cursor.
static DECK: Queue = Queue::new();
static PAUSED: AtomicBool = AtomicBool::new(false);
static DISCARD: AtomicU64 = AtomicU64::new(0);
#[no_mangle]
pub extern "C" fn pause_player(v: i32) {
    PAUSED.store(v != 0, Release)
}
#[no_mangle]
pub extern "C" fn seek_player() {
    DISCARD.store((DECK.w.load(Acquire) as u64) + 1, Release)
}
static PLAY: AtomicBool = AtomicBool::new(false);
#[no_mangle]
pub extern "C" fn deck_play(on: i32) {
    PLAY.store(on != 0, Release)
}
#[no_mangle]
pub extern "C" fn deck_space() -> usize {
    N.saturating_sub(DECK.len())
}
#[no_mangle]
pub unsafe extern "C" fn deck_fill(data: *const f32, n: usize) {
    if n <= deck_space() {
        let src = std::slice::from_raw_parts(data.cast::<F>(), n);
        DECK.push(n, |j| src[j]);
    }
}
const PLAYER_EQ: usize = 16;
#[no_mangle]
pub extern "C" fn player_eq(k: usize, db: f32) {
    if let Some(&hz) = [60, 160, 500, 1500, 4500, 12000].get(k) {
        band(PLAYER_EQ, k, hz, db, 1.);
    }
}
pub fn playback(eq: &mut Rack, buf: &mut [F]) {
    let drop = DISCARD.swap(0, AcqRel);
    if drop != 0 {
        *eq = EMPTY_RACK;
        DECK.r.store((drop - 1) as u32, Release);
    }
    if PAUSED.load(Acquire) {
        return;
    }
    if !PLAY.load(Acquire) {
        if eq.history != 0 {
            *eq = EMPTY_RACK;
        }
        DECK.r.store(DECK.w.load(Acquire), Release);
        return;
    }
    let mut tmp = [Z; 512];
    let n = DECK.len().min(buf.len());
    if n > 0 && DECK.pop(&mut tmp[..n], N) {
        eq.history = 1;
        for k in 0..6 {
            let key = EQ[PLAYER_EQ][k].load(Relaxed);
            run_pair(
                &mut eq.eq[2 * k..2 * k + 2],
                [key; 2],
                RATE.load(Relaxed) as f32,
                &mut tmp[..n],
            );
        }
        for (frame, x) in buf.iter_mut().zip(tmp.iter().take(n)) {
            frame[0] += x[0];
            frame[1] += x[1];
        }
    }
}
pub fn reset_deck() {
    DISCARD.store(0, Relaxed);
    PAUSED.store(false, Relaxed);
    PLAY.store(false, Release);
    DECK.r.store(DECK.w.load(Acquire), Release);
}
const MAX_DELAY: usize = 24001;
static mut DELAY: [[F; MAX_DELAY]; 11] = [[Z; MAX_DELAY]; 11];
// Called only on the mixer thread. Reset history lengths on restart.
pub fn delay(i: usize, r: &mut Rack, buf: &mut [F]) {
    let rate = RATE.load(Relaxed) as f32;
    let frames = [9, 10].map(|k| (value(i, k) * rate / 1000.).round().clamp(0., 24000.) as usize);
    if frames == [0, 0] {
        r.history = 0;
        return;
    }
    let ring = unsafe { &mut DELAY[i - 5] };
    for f in buf {
        ring[r.pos] = *f;
        for c in 0..2 {
            let lag = frames[c];
            f[c] = if lag > r.history {
                0.
            } else {
                ring[(r.pos + MAX_DELAY - lag) % MAX_DELAY][c]
            };
        }
        r.pos = (r.pos + 1) % MAX_DELAY;
        r.history = (r.history + 1).min(MAX_DELAY);
    }
}
pub fn playing() -> bool {
    PLAY.load(Acquire)
}

// Recorder queue only. Read the common prefix and consume each independent
// track once, even when several output lanes select the same source.
#[no_mangle]
pub unsafe extern "C" fn drain_composite(
    map: *const i32,
    channels: usize,
    dst: *mut f32,
    capacity: usize,
) -> usize {
    if !matches!(channels, 2 | 4 | 6 | 8) || capacity > N || map.is_null() || dst.is_null() {
        return 0;
    }
    let lanes = std::slice::from_raw_parts(map, channels);
    let mut mask = 0u32;
    let mut n = capacity;
    for &lane in lanes {
        if lane == -1 {
            continue;
        }
        if !(0..32).contains(&lane) {
            return 0;
        }
        let i = lane as usize / 2;
        mask |= 1 << i;
        n = n.min(CAPTURE[i].len());
    }
    if mask == 0 || n == 0 {
        return 0;
    }
    let frames = std::slice::from_raw_parts_mut(dst, n * channels);
    for (j, &lane) in lanes.iter().enumerate() {
        if lane < 0 {
            for row in frames.chunks_exact_mut(channels) {
                row[j] = 0.;
            }
            continue;
        }
        let q = &CAPTURE[lane as usize / 2];
        let start = q.r.load(Relaxed) as usize;
        for (k, row) in frames.chunks_exact_mut(channels).enumerate() {
            let word = q.data[(start + k) % N].load(Relaxed);
            row[j] = f32::from_bits((word >> ((lane & 1) * 32)) as u32);
        }
    }
    for (i, q) in CAPTURE.iter().enumerate() {
        if mask & (1 << i) != 0 {
            q.r.store(q.r.load(Relaxed).wrapping_add(n as u32), Release);
        }
    }
    n
}
