// VBAN channel patches. Configuration is frozen for the entire session.
// Each lane is silence (0) or a one-based channel. Width zero is direct mode.
use super::*;
static PATCH: [AtomicU64; 16] = [const { AtomicU64::new(0) }; 16];
static GROUP: [U; 16] = [const { U::new(0) }; 16];
static LEADERS: U = U::new(0);
static RECEIVED: [U; 16] = [const { U::new(0) }; 16];

pub fn clear() {
    LEADERS.store(0, Relaxed);
    for i in 0..16 {
        PATCH[i].store(0, Relaxed);
        GROUP[i].store(0, Relaxed);
        RECEIVED[i].store(0, Relaxed);
    }
}
#[no_mangle]
pub extern "C" fn received_format(i: usize) -> u32 {
    RECEIVED.get(i).map_or(0, |v| v.load(Relaxed))
}
#[no_mangle]
pub unsafe extern "C" fn stream_patch(i: usize, width: usize, lanes: *const i32) -> i32 {
    if i >= 16 || LIVE.load(Acquire) {
        return 0;
    }
    if width == 0 {
        PATCH[i].store(0, Release);
        return 1;
    }
    if lanes.is_null() || !(2..=8).contains(&width) {
        return 0;
    }
    let mode = layout::current();
    let buses = layout::buses(mode);
    let rx = layout::input(i);
    if rx && (!matches!(i, 0 | 1 | 2 | 10 | 11) || width != 2 || !layout::strips(mode).contains(&i))
    {
        return 0;
    }
    if !rx && !buses.iter().any(|&b| OUT[b] == i) {
        return 0;
    }
    let mut word = (width as u64) << 48;
    for j in 0..width {
        let lane = *lanes.add(j);
        let source = if lane == -1 {
            0
        } else if rx && (0..8).contains(&lane) {
            lane + 1
        } else if !rx && (0..16).contains(&lane) {
            // Persist stable bus bits. Resolve the layout position only once.
            let Some(pos) = buses.iter().position(|b| *b == lane as usize / 2) else {
                return 0;
            };
            pos as i32 * 2 + (lane & 1) + 1
        } else {
            return 0;
        };
        word |= (source as u64) << (5 * j);
    }
    PATCH[i].store(word, Release);
    1
}
fn route(i: usize) -> u64 {
    PATCH[i].load(Acquire)
}
fn width(word: u64) -> usize {
    (word >> 48) as usize
}
fn lane(word: u64, j: usize) -> usize {
    ((word >> (5 * j)) & 31) as usize
}
pub fn channels(slot: usize, default: usize) -> usize {
    let w = width(route(OUT[slot]));
    if w == 0 {
        default
    } else {
        w
    }
}
pub fn protection(slot: usize) -> u32 {
    let word = route(OUT[slot]);
    let mut bits = 1 << slot;
    let buses = layout::buses(layout::current());
    for j in 0..width(word) {
        let v = lane(word, j);
        if v > 0 {
            bits |= 1 << buses[(v - 1) / 2];
        }
    }
    bits
}
// Publish all pairs in a single SPSC transaction after every bus is ready.
// An unmatched last channel has a silent partner inside the queue only.
pub fn send<const B: usize>(bit: usize, slot: usize, buses: &[[F; 512]; B], n: usize) {
    let word = route(OUT[bit]);
    let q = &Q[16 + bit];
    let channels = width(word);
    if channels == 0 {
        q.push(n, |j| buses[slot][j]);
        return;
    }
    let pairs = channels.div_ceil(2);
    let mute = PARAM[OUT[bit]][7].load(Relaxed) & 1 != 0;
    q.push(n * pairs, |j| {
        let frame = j / pairs;
        let first = 2 * (j % pairs);
        std::array::from_fn(|c| {
            let v = lane(word, first + c);
            if mute || v == 0 || v > 2 * B {
                0.
            } else {
                buses[(v - 1) / 2][frame][(v - 1) % 2]
            }
        })
    });
}

// When one stream feeds several strips, the final member's cursor is
// published last. Snapshot it once per mix so no pair gets ahead by a block.
pub struct Snapshot {
    ends: [u32; 12],
    groups: u32,
}
impl Snapshot {
    pub fn take() -> Self {
        let mut leaders = LEADERS.load(Acquire);
        let mut s = Self {
            ends: [0; 12],
            groups: leaders,
        };
        while leaders != 0 {
            let i = leaders.trailing_zeros() as usize;
            s.ends[i] = Q[i].w.load(Acquire);
            leaders &= leaders - 1;
        }
        s
    }
    #[inline]
    pub fn end(&self, i: usize) -> u32 {
        if self.groups != 0 {
            let index = GROUP[i].load(Relaxed) as usize;
            if index > 0 {
                return self.ends[index - 1];
            }
        }
        Q[i].w.load(Acquire)
    }
}
#[derive(Copy, Clone)]
struct Member {
    slot: usize,
    sides: Option<[i32; 2]>,
}
impl Member {
    fn new(slot: usize) -> Self {
        let word = route(slot);
        let sides = (word != 0).then(|| [lane(word, 0) as i32 - 1, lane(word, 1) as i32 - 1]);
        Self { slot, sides }
    }
}
pub struct Input {
    ip: Ipv4Addr,
    header: [u8; 28],
    rows: Vec<Member>,
    last: Option<(u32, Instant)>,
    nq: u32,
    hz: u32,
    converter: Option<rates::Converter>,
    scratch: Vec<F>,
    last_format: u32,
}
impl Input {
    pub fn configure(
        inputs: &mut Vec<Input>,
        link: &Link,
        mix: u32,
        quality: u32,
    ) -> Result<(), i32> {
        if !layout::strips(layout::current()).contains(&link.slot) {
            return Err(5);
        }
        let hz = rates::wire(link.slot, mix);
        let h = header(&link.name, rates::code(hz).unwrap(), 1);
        let row = Member::new(link.slot);
        let nq = transport::quality(link.slot, quality);
        if let Some(g) = inputs
            .iter_mut()
            .find(|g| g.ip == link.ip && g.header[8..24] == h[8..24])
        {
            if g.nq != nq || g.hz != hz || g.rows.iter().any(|s| s.sides == row.sides) {
                return Err(6);
            }
            g.rows.push(row);
        } else {
            inputs.push(Input {
                ip: link.ip,
                header: h[..28].try_into().unwrap(),
                rows: vec![row],
                last: None,
                nq,
                hz,
                converter: None,
                scratch: Vec::new(),
                last_format: 0,
            });
        }
        Ok(())
    }
    pub fn converting(&self) -> bool {
        self.converter.is_some()
    }
    pub fn commit_group(&mut self, mix: u32) {
        self.converter = rates::Converter::new(self.hz, mix, self.rows.len());
        if self.converter.is_some() {
            self.scratch =
                vec![Z; (256 * mix as usize).div_ceil(self.hz as usize) * self.rows.len()];
        }
        if self.rows.len() < 2 {
            return;
        }
        let leader = self.rows.last().unwrap().slot;
        for row in &self.rows {
            GROUP[row.slot].store(leader as u32 + 1, Relaxed);
        }
        LEADERS.fetch_or(1 << leader, Release);
    }
    pub fn matches(&self, p: &[u8], ip: std::net::IpAddr) -> bool {
        ip == self.ip && pcm::valid(p, &self.header)
    }
    fn count(&self, k: usize, n: u32) {
        for r in &self.rows {
            transport::count(r.slot, k, n);
        }
    }
    pub fn receive(&mut self, p: &[u8]) {
        let id = u32::from_le_bytes(p[24..28].try_into().unwrap());
        let now = Instant::now();
        let info = ((p[6] as u32 + 1) << 8) | p[7] as u32;
        let mut discontinuity = info != self.last_format;
        if let Some((last, seen)) = self.last {
            let interval = now.duration_since(seen);
            if interval < Duration::from_millis(250) {
                let diff = id.wrapping_sub(last) as i32;
                if diff <= 0 {
                    self.count(2, 1);
                    return;
                }
                if diff > 1 {
                    self.count(1, (diff - 1) as u32);
                    discontinuity = true;
                }
            } else {
                discontinuity = true;
            }
            for row in &self.rows {
                transport::maximum(
                    row.slot,
                    6,
                    interval.as_micros().min(u32::MAX as u128) as u32,
                );
            }
        }
        self.last = Some((id, now));
        self.last_format = info;
        let samples = 1 + p[5] as usize;
        let n = self
            .converter
            .as_ref()
            .map_or(samples, |c| c.available(samples));
        if self.rows.iter().any(|r| Q[r.slot].len() + n > N) {
            if let Some(c) = &mut self.converter {
                c.reset_history();
            }
            STATS[2].fetch_add(1, Relaxed);
            return;
        }
        let pairs = self.rows.len();
        if let Some(filter) = &mut self.converter {
            if discontinuity {
                filter.reset_history();
            }
            let decoders: [Option<pcm::Decoder<'_>>; 5] =
                std::array::from_fn(|j| self.rows.get(j).map(|r| pcm::Decoder::new(p, r.sides)));
            filter.render(
                samples,
                |k, j| decoders[j].as_ref().unwrap().at(k),
                &mut self.scratch[..n * pairs],
            );
        }
        for (index, row) in self.rows.iter().enumerate() {
            if self.converter.is_some() {
                Q[row.slot].push(n, |j| self.scratch[j * pairs + index]);
            } else {
                let decoder = pcm::Decoder::new(p, row.sides);
                Q[row.slot].push(n, |j| decoder.at(j));
            }
            RECEIVED[row.slot].store(info, Relaxed);
            transport::count(row.slot, 0, 1);
        }
        STATS[0].fetch_add(1, Relaxed);
    }
}
