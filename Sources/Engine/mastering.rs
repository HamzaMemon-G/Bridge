use super::{studio, Relaxed, F, U, Z};
type Render = extern "C" fn(usize, *mut f32, usize);
// Set only between closing all devices and starting the next render session.
static mut HOST: (Option<Render>, u32) = (None, 0);
#[no_mangle]
pub unsafe extern "C" fn set_host(render: Option<Render>, mask: u32) {
    HOST = (render, mask)
}
pub fn insert(i: usize, b: &mut [F]) {
    let (render, mask) = unsafe { HOST };
    if mask & (1 << i) != 0 {
        if let Some(f) = render {
            f(i, b.as_mut_ptr().cast(), b.len())
        }
    }
}
static SAFE: [U; 16] = [const { U::new(0) }; 16];
#[no_mangle]
pub extern "C" fn protect_bus(i: usize, on: u32) {
    if i < 16 {
        SAFE[i].store(on, Relaxed)
    }
}
static GROUP: U = U::new(0);
#[no_mangle]
pub extern "C" fn surround(pairs: u32, gain: f32) {
    GROUP.store(
        (pairs << 24) | ((gain.clamp(0., 1.) * 1_000_000.).round() as u32),
        Relaxed,
    )
}
pub fn group(mode: usize, patch: bool) -> (usize, f32) {
    let v = GROUP.load(Relaxed);
    let pairs = (v >> 24) as usize;
    if !patch && ((pairs == 3 && mode >= 1) || (pairs == 4 && mode == 2)) {
        (pairs, (v & 0xffffff) as f32 / 1_000_000.)
    } else {
        (0, 1.)
    }
}
#[derive(Clone, Copy)]
pub struct Master {
    history: [F; 12],
    gain: f32,
    hold: u32,
    active: bool,
    sub: [f32; 2],
}
pub const CLEAR: Master = Master {
    history: [Z; 12],
    gain: 1.,
    hold: 0,
    active: false,
    sub: Z,
};
// Quarter-frame interpolators, 12 taps, Blackman window, unity DC.
const FIR: [[f32; 12]; 3] = [
    [
        -0.0006270763,
        0.0050258782,
        -0.0192129107,
        0.055488711,
        -0.1507597507,
        0.8938803894,
        0.2816103163,
        -0.0904911053,
        0.0333877762,
        -0.010327505,
        0.0020860056,
        -6.07286e-05,
    ],
    [
        -0.0003656163,
        0.0046988549,
        -0.020121561,
        0.0611150669,
        -0.1641083815,
        0.618781637,
        0.618781637,
        -0.1641083815,
        0.0611150669,
        -0.020121561,
        0.0046988549,
        -0.0003656163,
    ],
    [
        -6.07286e-05,
        0.0020860056,
        -0.010327505,
        0.0333877762,
        -0.0904911053,
        0.2816103163,
        0.8938803894,
        -0.1507597507,
        0.055488711,
        -0.0192129107,
        0.0050258782,
        -0.0006270763,
    ],
];
fn peak(h: &[F; 12]) -> f32 {
    let mut high = h[11][0].abs().max(h[11][1].abs());
    for taps in FIR {
        let mut v = Z;
        for (x, t) in h.iter().zip(taps) {
            v[0] += x[0] * t;
            v[1] += x[1] * t
        }
        high = high.max(v[0].abs()).max(v[1].abs());
    }
    high
}
impl Master {
    fn limit(&mut self, b: &mut [F], cap: f32, hz: f32) {
        self.active = true;
        // Each FIR row has absolute coefficient sum below 1.9. Below
        // half ceiling even the worst interpolation cannot trigger gain
        // reduction. Keep the exact 12-frame delay and history in bulk.
        let bound = cap * 0.5;
        if self.gain == 1.
            && self.hold == 0
            && b.len() >= 12
            && self
                .history
                .iter()
                .chain(b.iter())
                .all(|x| x[0].abs() < bound && x[1].abs() < bound)
        {
            let split = b.len() - 12;
            let old = self.history;
            self.history.copy_from_slice(&b[split..]);
            b.copy_within(..split, 12);
            b[..12].copy_from_slice(&old);
            return;
        }
        self.limit_samples(b, cap, hz);
    }
    fn limit_samples(&mut self, b: &mut [F], cap: f32, hz: f32) {
        let release = 1. / (hz * 0.08);
        for x in b {
            let y = self.history[0];
            self.history.copy_within(1.., 0);
            self.history[11] = *x;
            let p = peak(&self.history);
            if p * self.gain >= cap {
                self.gain = cap / p;
                self.hold = 24
            } else if self.hold > 0 {
                self.hold -= 1
            } else {
                self.gain += (1. - self.gain) * release
            }
            *x = y.map(|v| (v * self.gain).clamp(-cap, cap));
        }
    }
    pub fn run(&mut self, i: usize, b: &mut [F], gain: f32, lfe: bool, mute: bool, hz: f32) {
        if mute || gain == 0. {
            *self = CLEAR;
            b.fill(Z);
            return;
        }
        if lfe {
            let a = 754. / (hz + 754.);
            for x in &mut *b {
                self.sub[0] += a * (x[1] - self.sub[0]);
                self.sub[1] += a * (self.sub[0] - self.sub[1]);
                x[1] = self.sub[1]
            }
        } else {
            self.sub = Z
        }
        if SAFE[i].load(Relaxed) != 0 {
            self.limit(b, studio::ceiling(i), hz)
        } else if self.active {
            self.active = false;
            self.history = [Z; 12];
            self.gain = 1.;
            self.hold = 0
        }
        if gain != 1. {
            for x in b {
                *x = x.map(|v| v * gain)
            }
        }
    }
}
#[test]
fn intersample() {
    let mut m = CLEAR;
    let mut b = std::array::from_fn::<_, 256, _>(|i| [if i % 4 < 2 { 0.9 } else { -0.9 }, 0.25]);
    assert!(peak(b[1..13].try_into().unwrap()) > 1.24);
    m.limit(&mut b, 1., 48000.);
    assert_eq!(b[..12], [Z; 12]);
    for h in b[40..].windows(12) {
        assert!(peak(h.try_into().unwrap()) <= 1.001)
    }
    m.run(5, &mut b, 1., false, true, 48000.);
    assert_eq!(b, [Z; 256]);
    assert_eq!(m.history, [Z; 12]);
}

#[test]
fn bulk_limit_matches_interpolator() {
    for taps in FIR {
        assert!(taps.iter().map(|x| x.abs()).sum::<f32>() < 1.9);
    }
    let mut fast = CLEAR;
    let mut reference = CLEAR;
    for n in [1, 12, 13, 23, 256, 512, 11, 128, 256] {
        let mut block = [Z; 512];
        for (i, x) in block[..n].iter_mut().enumerate() {
            *x = [0.49 * (i as f32).sin(), -0.49 * (i as f32).cos()];
        }
        if n == 11 {
            block[10][1] = 1.25;
        }
        let mut expected = block;
        fast.limit(&mut block[..n], 1., 48000.);
        reference.limit_samples(&mut expected[..n], 1., 48000.);
        assert_eq!(block, expected);
        assert_eq!(fast.history, reference.history);
        assert_eq!(fast.gain, reference.gain);
        assert_eq!(fast.hold, reference.hold);
    }
}
