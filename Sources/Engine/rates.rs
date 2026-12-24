// Sample-rate conversion lives entirely on the network worker. Matching rates
// use the original packet path with no history, allocation or filter delay.
use super::*;
static OVERRIDE: [U; 16] = [const { U::new(0) }; 16];
// VBAN protocol rev 13, page 8. Only the supported wire rates are selectable.
const RATES: [(u32, u8); 12] = [
    (8000, 7),
    (11025, 14),
    (12000, 1),
    (16000, 8),
    (22050, 15),
    (24000, 2),
    (32000, 9),
    (44100, 16),
    (48000, 3),
    (64000, 10),
    (88200, 17),
    (96000, 4),
];
pub fn code(hz: u32) -> Option<u8> {
    RATES.iter().find(|x| x.0 == hz).map(|x| x.1)
}
#[no_mangle]
pub extern "C" fn stream_rate(i: usize, hz: u32) -> i32 {
    if i >= 16 || LIVE.load(Acquire) || (hz != 0 && code(hz).is_none()) {
        return 0;
    }
    OVERRIDE[i].store(hz, Relaxed);
    1
}
pub fn wire(i: usize, mix: u32) -> u32 {
    match OVERRIDE[i].load(Relaxed) {
        0 => mix,
        hz => hz,
    }
}
pub fn clear() {
    for v in &OVERRIDE {
        v.store(0, Relaxed);
    }
}

fn gcd(mut a: usize, mut b: usize) -> usize {
    while b != 0 {
        (a, b) = (b, a % b);
    }
    a
}
// One rational phase for all channel pairs in a packet group. Coefficients are
// prepared before the worker starts. Mirrored history avoids a wrap per tap.
pub struct Converter {
    from: usize,
    to: usize,
    ticks: usize,
    phases: usize,
    taps: usize,
    pairs: usize,
    head: usize,
    coeff: Vec<f32>,
    history: Vec<F>,
}
impl Converter {
    pub fn new(from: u32, to: u32, pairs: usize) -> Option<Self> {
        if from == to {
            return None;
        }
        debug_assert!(code(from).is_some() && code(to).is_some() && (1..=5).contains(&pairs));
        let (from, to) = (from as usize, to as usize);
        let divisor = gcd(from, to);
        let (from, to) = (from / divisor, to / divisor);
        // Exact phase table for common ratios including 147:160.
        let phases = to.min(512);
        let ratio = (from as f64 / to as f64).max(1.);
        let cutoff = 0.92 / ratio;
        let taps = 8 * (8. * ratio).ceil() as usize;
        let half = taps as f64 * 0.5;
        let mut coeff = vec![0f32; taps * (phases + 1)];
        for (idx, row) in coeff.chunks_exact_mut(taps).enumerate() {
            let delay = half - idx as f64 / phases as f64;
            let mut sum = 0.;
            for (k, v) in row.iter_mut().enumerate() {
                let a = std::f64::consts::PI * (k as f64 - delay);
                let win = 0.42 + 0.5 * (a / half).cos() + 0.08 * (2. * a / half).cos();
                let sinc = if a.abs() < 1e-10 {
                    cutoff
                } else {
                    (a * cutoff).sin() / a
                };
                *v = (win * sinc) as f32;
                sum += *v;
            }
            for v in row {
                *v /= sum;
            }
        }
        Some(Self {
            from,
            to,
            ticks: to,
            phases,
            taps,
            pairs,
            head: 0,
            coeff,
            history: vec![Z; pairs * taps * 2],
        })
    }
    // The integer numerator counts how far into future input the next
    // output lies. An unconsumed source tail may be shorter than one step.
    pub fn needed(&self, out: usize) -> usize {
        if out == 0 {
            return 0;
        }
        (self.ticks + (out - 1) * self.from) / self.to
    }
    pub fn available(&self, input: usize) -> usize {
        ((input + 1) * self.to)
            .saturating_sub(self.ticks)
            .div_ceil(self.from)
    }
    pub fn reset_history(&mut self) {
        self.history.fill(Z);
    }
    #[inline]
    fn store(&mut self, index: usize, read: &mut impl FnMut(usize, usize) -> F) {
        self.head = if self.head == 0 {
            self.taps - 1
        } else {
            self.head - 1
        };
        for pair in 0..self.pairs {
            let v = read(index, pair);
            let k = pair * self.taps * 2 + self.head;
            self.history[k] = v;
            self.history[k + self.taps] = v;
        }
    }
    // TX requests exactly one packet. RX consumes a complete datagram and
    // produces every frame available, even for tiny or oddly sized packets.
    pub fn render(&mut self, input: usize, mut read: impl FnMut(usize, usize) -> F, out: &mut [F]) {
        debug_assert_eq!(out.len() % self.pairs, 0);
        debug_assert!(self.needed(out.len() / self.pairs) <= input);
        let mut used = 0;
        for frame in out.chunks_exact_mut(self.pairs) {
            let n = self.ticks / self.to;
            for _ in 0..n {
                self.store(used, &mut read);
                used += 1;
            }
            let r = self.ticks % self.to;
            let phase = (r * self.phases + self.to / 2) / self.to;
            self.ticks = self.from + r;
            let c = &self.coeff[phase * self.taps..(phase + 1) * self.taps];
            for (pair, dest) in frame.iter_mut().enumerate() {
                let k = self.head + pair * self.taps * 2;
                let data = &self.history[k..k + self.taps];
                let mut sums = [Z; 4];
                for (x, f) in data.chunks_exact(4).zip(c.chunks_exact(4)) {
                    for j in 0..4 {
                        sums[j][0] += x[j][0] * f[j];
                        sums[j][1] += x[j][1] * f[j];
                    }
                }
                *dest =
                    std::array::from_fn(|i| (sums[0][i] + sums[1][i]) + (sums[2][i] + sums[3][i]));
            }
        }
        for index in used..input {
            self.store(index, &mut read);
        }
        self.ticks -= (input - used) * self.to;
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn codes_and_same_rate_bypass() {
        assert_eq!(code(48000), Some(3));
        assert_eq!(code(44100), Some(16));
        assert_eq!(code(96000), Some(4));
        assert_eq!(code(99999), None);
        for (hz, _) in RATES {
            assert!(Converter::new(hz, hz, 1).is_none());
        }
    }
    fn tone(index: usize, from: u32, freq: f64) -> F {
        let a = (index as f64 * freq * std::f64::consts::TAU / from as f64).sin() as f32;
        [a, -a]
    }
    #[test]
    fn exact_duration_stereo_isolation_and_alias_rejection() {
        for (a, b) in [
            (44100, 48000),
            (48000, 44100),
            (96000, 16000),
            (8000, 96000),
            (48000, 88200),
            (96000, 44100),
        ] {
            let mut c = Converter::new(a, b, 2).unwrap();
            let mut pos = 0;
            let mut samples = Vec::new();
            for n in [1, 3, 17, 53, 128, 256, 251].into_iter().cycle() {
                let n = n.min(a as usize - pos);
                let count = c.available(n);
                let start = samples.len();
                samples.resize(start + count * 2, Z);
                c.render(
                    n,
                    |k, j| {
                        if j == 0 {
                            tone(pos + k, a, 1000.)
                        } else {
                            [0., 0.25]
                        }
                    },
                    &mut samples[start..],
                );
                pos += n;
                if pos == a as usize {
                    break;
                }
            }
            assert_eq!(samples.len(), b as usize * 2);
            let mut power = 0.;
            let mut crossings = 0;
            let mut prev = 0.;
            for pair in samples[2048..].chunks_exact(2) {
                assert_eq!(pair[0][0], -pair[0][1]);
                assert_eq!(pair[1][0], 0.);
                assert!((pair[1][1] - 0.25).abs() < 1e-5);
                power += pair[0][0] as f64 * pair[0][0] as f64;
                if prev <= 0. && pair[0][0] > 0. {
                    crossings += 1
                }
                prev = pair[0][0];
            }
            assert!((crossings as f64 - 1000. * (1. - 1024. / b as f64)).abs() < 2.);
            assert!((power / (b - 1024) as f64 - 0.5).abs() < 0.002);
            // Asking for a fixed number of TX samples must match the RX
            // packet-by-packet stream exactly, irrespective of packet splits.
            let mut tx = Converter::new(a, b, 2).unwrap();
            let mut consumed = 0;
            for chunk in samples.chunks_mut(2 * 79) {
                let n = tx.needed(chunk.len() / 2);
                let mut out = vec![Z; chunk.len()];
                tx.render(
                    n,
                    |k, j| {
                        if j == 0 {
                            tone(consumed + k, a, 1000.)
                        } else {
                            [0., 0.25]
                        }
                    },
                    &mut out,
                );
                assert_eq!(chunk, out);
                consumed += n;
            }
            assert!(
                consumed <= a as usize && a as usize - consumed < (a as usize).div_ceil(b as usize)
            );
        }
        for (a, b, freq) in [
            (96000, 48000, 30000.),
            (48000, 16000, 10000.),
            (48000, 44100, 23500.),
        ] {
            let mut c = Converter::new(a, b, 1).unwrap();
            let mut out = vec![Z; c.available(12000)];
            c.render(12000, |j, _| tone(j, a, freq), &mut out);
            let peak = out[256..].iter().map(|v| v[0].abs()).fold(0f32, f32::max);
            assert!(peak < 0.001, "{a} {b}: {peak}");
            c.reset_history();
            c.render(c.needed(32), |_, _| Z, &mut out[..32]);
            assert!(out[..32].iter().all(|v| *v == Z));
        }
    }
}
