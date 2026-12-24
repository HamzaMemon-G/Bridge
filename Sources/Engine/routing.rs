// One atomic per strip packs the eight routing modes. Bits 0..2 select the
// stereo mapping, bit 3 selects pre-fader, bit 4 flips polarity, bit 5 extends the map index.
use super::*;
static ROUTES: [AtomicU64; 16] = [const { AtomicU64::new(0) }; 16];
static DUCK: [AtomicU64; 16] = [const { AtomicU64::new(0) }; 16];
#[no_mangle]
pub extern "C" fn send_modes(i: usize, modes: u64) {
    ROUTES[i].store(modes, Release)
}
pub fn modes(i: usize) -> u64 {
    ROUTES[i].load(Acquire)
}
pub fn pre_mask(modes: u64) -> u32 {
    if modes & 0x0808080808080808 == 0 {
        return 0;
    }
    let mut mask = 0;
    for k in 0..8 {
        mask |= (((modes >> (8 * k + 3)) & 1) as u32) << k;
    }
    mask
}
#[inline]
pub fn add(dst: &mut [F], src: &[F], gain: f32, mode: u8) {
    let gain = if mode & 16 != 0 { -gain } else { gain };
    macro_rules! route {
        ($l:ident,$r:ident,$x:expr,$y:expr) => {{
            for (y, &[$l, $r]) in dst.iter_mut().zip(src) {
                y[0] += ($x) * gain;
                y[1] += ($y) * gain;
            }
        }};
    }
    match mode & 39 {
        32 => route!(l, r, (l - r) * 0.5, (r - l) * 0.5),
        33 => route!(l, r, (l + r) * 0.5, (l - r) * 0.5),
        34 => route!(l, r, (l + r) * 0.5, (l + r) * 0.25),
        1 => route!(l, r, r, l),
        2 => route!(l, _r, l, l),
        3 => route!(_l, r, r, r),
        4 => route!(l, r, (l + r) * 0.5, (l + r) * 0.5),
        5 => route!(l, r, (l + r) * 0.5, 0.),
        6 => route!(l, r, 0., (l + r) * 0.5),
        7 => route!(l, r, l, -r),
        _ => route!(l, r, l, r),
    }
}
#[no_mangle]
pub extern "C" fn duck_config(
    i: usize,
    key: i32,
    threshold: f32,
    depth: f32,
    attack: u32,
    release: u32,
) {
    let packed = if !(0..16).contains(&key) || key as usize == i || depth <= 0. {
        0
    } else {
        (key as u64 + 1)
            | (((-threshold).clamp(0., 80.).round() as u64) << 8)
            | ((depth.clamp(0., 48.).round() as u64) << 16)
            | ((attack.clamp(1, 500) as u64) << 24)
            | ((release.clamp(10, 3000) as u64) << 40)
    };
    DUCK[i].store(packed, Release)
}
#[derive(Clone, Copy)]
pub struct Ducker {
    settings: u64,
    rate: u32,
    threshold: f32,
    floor: f32,
    attack: f32,
    release: f32,
    gain: f32,
}
pub const OFF: Ducker = Ducker {
    settings: 0,
    rate: 0,
    threshold: 0.,
    floor: 1.,
    attack: 0.,
    release: 0.,
    gain: 1.,
};
impl Ducker {
    pub fn run(&mut self, i: usize, levels: &[f32; 16], buf: &mut [F]) {
        let p = DUCK[i].load(Acquire);
        if p == 0 {
            if self.settings != 0 {
                *self = OFF;
            }
            return;
        }
        let rate = RATE.load(Relaxed);
        if p != self.settings || rate != self.rate {
            self.settings = p;
            self.rate = rate;
            self.threshold = 10f32.powf(-(((p >> 8) & 255) as f32) / 20.);
            self.floor = 10f32.powf(-(((p >> 16) & 255) as f32) / 20.);
            let speed = |ms: u64| 1. - (-1000. / (ms as f32 * rate as f32)).exp();
            self.attack = speed((p >> 24) & 65535);
            self.release = speed(p >> 40);
        }
        let active = levels[(p & 255) as usize - 1] >= self.threshold;
        let (target, speed) = if active {
            (self.floor, self.attack)
        } else {
            (1., self.release)
        };
        if self.gain == 1. && !active {
            return;
        }
        for x in buf {
            self.gain += (target - self.gain) * speed;
            x[0] *= self.gain;
            x[1] *= self.gain;
        }
        if !active && self.gain > 0.999 {
            self.gain = 1.
        }
    }
}
#[cfg(test)]
pub fn verify() {
    let mut d = OFF;
    let mut levels = [0.; 16];
    levels[0] = 0.5;
    duck_config(3, 0, -30., 12., 1, 10);
    let mut x = [[1., 0.5]; 512];
    d.run(3, &levels, &mut x);
    assert!((x[511][0] - 0.2512).abs() < 0.001 && x[511][0] == 2. * x[511][1]);
    levels[0] = 0.;
    for _ in 0..12 {
        x.fill([1.; 2]);
        d.run(3, &levels, &mut x);
    }
    assert!(x[511][0] > 0.99);
    duck_config(3, -1, 0., 0., 0, 0);
    assert_eq!(pre_mask(8 | (8 << 56)), 129);
    for (k, expect) in [
        [1., 0.5],
        [0.5, 1.],
        [1., 1.],
        [0.5, 0.5],
        [0.75, 0.75],
        [0.75, 0.],
        [0., 0.75],
        [1., -0.5],
        [0.25, -0.25],
        [0.75, 0.25],
        [0.75, 0.375],
    ]
    .into_iter()
    .enumerate()
    {
        let k = if k >= 8 { k + 24 } else { k };
        let mut out = [Z];
        add(&mut out, &[[1., 0.5]], 1., k as u8);
        assert_eq!(out[0], expect);
        add(&mut out, &[[1., 0.5]], 1., k as u8 | 16);
        assert_eq!(out[0], Z);
    }
}
