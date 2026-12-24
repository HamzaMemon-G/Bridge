// One reader per selected device. Only physical devices use this path.
// Coefficients are prepared at open time, never on the render thread.
use super::*;
const K: usize = 24;
const STEPS: usize = 256;
struct Reader {
    step: f64,
    phase: f64,
    offset: f64,
    primed: bool,
    kernel: [[f32; K]; STEPS],
    reserve: usize,
}
const NEW: Reader = Reader {
    step: 0.,
    phase: 0.,
    offset: 0.,
    primed: false,
    kernel: [[0.; K]; STEPS],
    reserve: 0,
};
static mut READERS: [Reader; 16] = [const { NEW }; 16];
static EXTRA_FRAMES: U = U::new(0);
static RECOVERY: U = U::new(0);
static ADDED: [U; 16] = [const { U::new(0) }; 16];
#[no_mangle]
pub extern "C" fn adaptive_reserve(block: u32) {
    RECOVERY.store(block.min(1024), Relaxed)
}
#[no_mangle]
pub extern "C" fn reserve_added(i: usize) -> u32 {
    ADDED.get(i).map_or(0, |v| v.load(Relaxed))
}
fn grow(i: usize, block: u32) -> usize {
    let old = reserve_added(i);
    let cap = (block * 2).min(8192 - EXTRA_FRAMES.load(Relaxed));
    let new = (old + block).min(cap);
    ADDED[i].store(new, Relaxed);
    (new - old) as usize
}
// Estimate producer deficit during virtual playback recovery. Count time the
// steady consumer would have consumed, less frames available at this tick.
// Ignore deliberate startup priming. Only this output's reader writes STALLED.
static STALLED: [U; 16] = [const { U::new(0) }; 16];
static NEEDED: [U; 16] = [const { U::new(0) }; 16];
#[no_mangle]
pub extern "C" fn reserve_needed(i: usize) -> u32 {
    NEEDED.get(i).map_or(0, |v| v.load(Relaxed))
}
fn starvation(i: usize, frames: usize, available: usize, initial: bool) {
    let baseline = if initial {
        EXTRA_FRAMES.load(Relaxed) + reserve_added(i)
    } else {
        STALLED[i].load(Relaxed)
    };
    if baseline == 0 && !initial {
        return;
    }
    let target = baseline.saturating_add(frames as u32);
    STALLED[i].store(target, Relaxed);
    NEEDED[i].fetch_max(target.saturating_sub(available as u32), Relaxed);
}
static READY: [AtomicBool; 16] = [const { AtomicBool::new(false) }; 16];
#[no_mangle]
pub extern "C" fn output_reserve(frames: u32) {
    EXTRA_FRAMES.store(frames.min(8192), Relaxed)
}
// One producer publishes all hardware pairs only after writing the whole group.
// The shared hardware callback snapshots this cursor before reading any pair.
const IDS: [usize; 4] = [5, 6, 7, 13];
static PAIRS: U = U::new(0);
static COMMIT: U = U::new(0);
static SNAPSHOT: U = U::new(0);
#[no_mangle]
pub extern "C" fn sync_pairs(n: u32) {
    COMMIT.store(0, Relaxed);
    SNAPSHOT.store(0, Relaxed);
    PAIRS.store(if (2..=4).contains(&n) { n } else { 0 }, Release);
}
#[no_mangle]
pub extern "C" fn sync_snapshot() {
    SNAPSHOT.store(COMMIT.load(Acquire), Relaxed)
}
pub fn batch(n: usize) -> (usize, bool) {
    let count = PAIRS.load(Relaxed) as usize;
    let ready = IDS[..count]
        .iter()
        .all(|&i| Q[i].w.load(Relaxed).wrapping_sub(Q[i].r.load(Acquire)) as usize + n <= N);
    (count, ready)
}
pub fn commit() {
    COMMIT.store(Q[5].w.load(Relaxed), Release)
}
static ACTIVE: U = U::new(0);
impl Reader {
    fn configure(&mut self, step: f64, period: usize) {
        self.step = step;
        self.phase = 0.;
        self.offset = 0.;
        self.primed = false;
        self.reserve = period.clamp(64, 4096) + K;
        let cutoff = 0.94 / step.max(1.);
        for (p, row) in self.kernel.iter_mut().enumerate() {
            let mut sum = 0.;
            for (k, v) in row.iter_mut().enumerate() {
                let x = k as f64 - 11. - p as f64 / STEPS as f64;
                let angle = std::f64::consts::PI * x;
                let w = 0.42 + 0.5 * (angle / 12.).cos() + 0.08 * (angle / 6.).cos();
                *v = (w * if x.abs() < 1e-10 {
                    cutoff
                } else {
                    (angle * cutoff).sin() / angle
                }) as f32;
                sum += *v;
            }
            for v in row {
                *v /= sum
            }
        }
    }
    fn pull(&mut self, q: &Queue, dst: &mut [F], end: u32) {
        let h = end.wrapping_sub(q.r.load(Relaxed)) as usize;
        let n = dst.len();
        let need = (n as f64 * self.step).ceil() as usize;
        let target = self.reserve + need;
        if !self.primed && h >= target {
            self.primed = true
        }
        if !self.primed || h < need + K + 3 {
            if self.primed {
                STATS[3].fetch_add(1, Relaxed);
            }
            self.primed = false;
            self.phase = 0.;
            self.offset = 0.;
            dst.fill(Z);
            return;
        }
        let mut read = q.r.load(Relaxed);
        if h > target + 2 * self.reserve + 512 {
            read = read.wrapping_add((h - target) as u32);
            self.offset = 0.;
        }
        self.offset += 0.01 * (h as f64 - target as f64 - self.offset);
        let delta = self.step * (1. + (self.offset * 0.000002).clamp(-0.0015, 0.0015));
        let mut input = [Z; 1200];
        let count = (delta * n as f64 + self.phase).ceil() as usize + K;
        if count > input.len() || count > end.wrapping_sub(read) as usize {
            dst.fill(Z);
            self.primed = false;
            return;
        }
        for (j, f) in input[..count].iter_mut().enumerate() {
            let v = q.data[(read as usize + j) % N].load(Relaxed);
            *f = [f32::from_bits(v as u32), f32::from_bits((v >> 32) as u32)]
        }
        for f in dst {
            let j = self.phase as usize;
            let row = &self.kernel[(self.phase.fract() * STEPS as f64) as usize];
            let mut l = 0.;
            let mut r = 0.;
            for (k, x) in input[j..j + K].iter().enumerate() {
                l += x[0] * row[k];
                r += x[1] * row[k];
            }
            *f = [l, r];
            self.phase += delta;
        }
        q.r.store(read.wrapping_add(self.phase as u32), Release);
        self.phase = self.phase.fract();
    }
}
#[no_mangle]
pub unsafe extern "C" fn device_clock(i: usize, source: f64, dest: f64, period: usize) {
    READERS[i].configure(source / dest, period);
    if !layout::input(i) {
        READERS[i].reserve += EXTRA_FRAMES.load(Relaxed) as usize;
    }
    ACTIVE.fetch_or(1 << i, Release);
}
pub fn pull(i: usize, q: &Queue, data: &mut [F]) {
    let recovery = if layout::input(i) || (i == 6 && INSERT.load(Relaxed)) {
        0
    } else {
        RECOVERY.load(Relaxed)
    };
    if ACTIVE.load(Acquire) & (1 << i) == 0 {
        let extra = (EXTRA_FRAMES.load(Relaxed) + reserve_added(i)) as usize;
        // Even with no reserve, count gaps after the first successful read.
        if layout::input(i) {
            q.pop(data, 4096);
            return;
        }
        let ready = &READY[i];
        if !ready.load(Relaxed) {
            let available = q.len();
            if available < extra + data.len() {
                starvation(i, data.len(), available, false);
                data.fill(Z);
                return;
            }
            STALLED[i].store(0, Relaxed);
            ready.store(true, Relaxed);
        }
        if !q.pop(data, 4096 + extra) {
            starvation(i, data.len(), 0, true);
            STATS[3].fetch_add(1, Relaxed);
            if recovery > 0 {
                grow(i, recovery);
            }
            ready.store(false, Relaxed);
        }
    } else {
        let n = PAIRS.load(Relaxed) as usize;
        let end = if n > 0 && IDS[..n].contains(&i) {
            SNAPSHOT.load(Relaxed)
        } else {
            q.w.load(Acquire)
        };
        unsafe {
            let reader = &mut READERS[i];
            let started = reader.primed;
            reader.pull(q, data, end);
            if recovery > 0 && started && !reader.primed {
                reader.reserve += grow(i, recovery)
            }
        }
    }
}
pub fn reset() {
    sync_pairs(0);
    adaptive_reserve(0);
    for x in STALLED.iter().chain(NEEDED.iter()) {
        x.store(0, Relaxed)
    }
    for x in &ADDED {
        x.store(0, Relaxed)
    }
    output_reserve(0);
    for r in &READY {
        r.store(false, Relaxed)
    }
    ACTIVE.store(0, Release);
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn conversion() {
        for (from, to) in [
            (44100, 48000),
            (96000, 44100),
            (48000, 96000),
            (48000, 48000),
        ] {
            let mut reader = NEW;
            let step = from as f64 / to as f64;
            reader.configure(step, 256);
            let q = Queue::new();
            let mut dst = [Z; 256];
            let mut source = 0;
            let mut crossings = 0;
            let mut prev = 0.;
            for block in 1..=375 {
                let end = (block as f64 * 256. * step).ceil() as usize + 280;
                q.push(end - source, |k| {
                    [
                        ((source + k) as f32 * std::f32::consts::TAU * 1000. / from as f32).sin(),
                        0.,
                    ]
                });
                source = end;
                reader.pull(&q, &mut dst, q.w.load(Acquire));
                for [l, r] in dst {
                    assert!(l.is_finite() && r == 0.);
                    if prev <= 0. && l > 0. {
                        crossings += 1
                    }
                    prev = l
                }
            }
            assert!((crossings as f64 - 96000000. / to as f64).abs() < 3.);
        }
    }
}
