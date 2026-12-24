use super::*;
// Preserve legacy strip numbers and mask bits for all saved Banana mixes.
pub const OUT: [usize; 8] = [5, 6, 7, 8, 9, 13, 14, 15];
static MODE: U = U::new(1);
#[no_mangle]
pub extern "C" fn layout(mode: u32) {
    MODE.store(mode.min(2), Release)
}
pub fn current() -> u32 {
    MODE.load(Acquire)
}
pub fn strips(m: u32) -> &'static [usize] {
    match m {
        0 => &[0, 1, 3],
        1 => &[0, 1, 2, 3, 4],
        _ => &[0, 1, 2, 10, 11, 3, 4, 12],
    }
}
pub fn buses(m: u32) -> &'static [usize] {
    match m {
        0 => &[0, 3],
        1 => &[0, 1, 2, 3, 4],
        _ => &[0, 1, 2, 5, 6, 3, 4, 7],
    }
}
pub fn input(i: usize) -> bool {
    i < 5 || (10..=12).contains(&i)
}
// Wet returns are local to each strip. No inter-bus cycle can be created.
const LEN: usize = 48001;
static mut TAPS: [[F; LEN]; 13] = [[Z; LEN]; 13];
#[derive(Clone, Copy)]
pub struct Fx {
    phase: f32,
    pitch_count: usize,
    pos: usize,
    history: usize,
    lp: F,
    smooth: F,
    env: f32,
}
pub const CLEAN: Fx = Fx {
    phase: 0.,
    pitch_count: 0,
    pos: 0,
    history: 0,
    lp: Z,
    smooth: Z,
    env: 0.,
};
impl Fx {
    pub fn run(&mut self, i: usize, data: &mut [F], rate: f32) {
        let get = |k| studio::value(i, k);
        let echo = get(15);
        let room = get(16);
        let ess = get(17);
        let hp = get(18);
        let pitch = get(24);
        self.pitch(i, data, rate, pitch);
        if echo + room + ess + hp == 0. {
            if pitch != 0. {
                return;
            }
            *self = CLEAN;
            return;
        }
        let lag = ((get(19) * rate / 1000.) as usize).clamp(1, LEN - 1);
        let early = (0.0297 * rate) as usize;
        let late = (0.0411 * rate) as usize;
        let coeff = 1. - (-std::f32::consts::TAU * if hp > 0. { hp } else { 5500. } / rate).exp();
        let line = unsafe { &mut TAPS[i] };
        for f in data {
            let read = |age: usize| {
                if self.history < age {
                    Z
                } else {
                    line[(self.pos + LEN - age) % LEN]
                }
            };
            let d = read(lag);
            let a = read(early);
            let b = read(late);
            let mut next = Z;
            for c in 0..2 {
                let x = f[c];
                self.lp[c] += coeff * (x - self.lp[c]);
                let dry = if hp > 0. { x - self.lp[c] } else { x };
                self.smooth[c] += (dry - self.smooth[c]) * (1. - (-34557.5 / rate).exp());
                self.env = (self.env * 0.998).max((dry - self.smooth[c]).abs());
                let voice =
                    dry - (dry - self.smooth[c]) * ess * ((self.env - 0.04) * 6.).clamp(0., 1.);
                let diffuse = 0.55 * a[1 - c] + 0.45 * b[c];
                let wet = echo * d[1 - c] + room * diffuse;
                next[c] = (voice + 0.31 * echo * d[c] + 0.62 * room * diffuse).clamp(-2., 2.);
                f[c] = voice + wet;
            }
            line[self.pos] = next;
            self.pos = (self.pos + 1) % LEN;
            self.history = (self.history + 1).min(LEN - 1);
        }
    }
}

// Two crossfaded variable-delay heads. Disabled at unison.
static mut PITCH: [[F; 4096]; 13] = [[Z; 4096]; 13];
impl Fx {
    fn pitch(&mut self, i: usize, b: &mut [F], rate: f32, st: f32) {
        if st == 0. {
            self.pitch_count = 0;
            self.phase = 0.;
            return;
        }
        let line = unsafe { &mut PITCH[i] };
        let size = rate * 0.032;
        let delta = (1. - 2f32.powf(st / 12.)) / size;
        for f in b {
            line[self.pitch_count % 4096] = *f;
            let read = |p: f32| {
                let lag = 2. + p * size;
                let k = lag as usize;
                if self.pitch_count <= k {
                    return Z;
                }
                let a = line[(self.pitch_count - k) % 4096];
                let b = line[(self.pitch_count - k - 1) % 4096];
                std::array::from_fn(|c| a[c] + (b[c] - a[c]) * lag.fract())
            };
            let a = read(self.phase);
            let b = read((self.phase + 0.5).fract());
            let w = 1. - (2. * self.phase - 1.).abs();
            for c in 0..2 {
                f[c] = w * a[c] + (1. - w) * b[c];
            }
            self.phase = (self.phase + delta).rem_euclid(1.);
            self.pitch_count += 1;
        }
    }
}
