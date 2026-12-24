// Only the render callback owns the delay lines. UI changes are atomic.
use super::*;
static ENABLE: U = U::new(0);
static SEND: [[U; 2]; 16] = [const { [const { U::new(0) }; 2] }; 16];
static PRE: U = U::new(0);
static SETTINGS: [U; 3] = [const { U::new(0) }; 3];
static PLAYER: U = U::new(0);
static LEVEL: U = U::new(0);
static COMP: [[U; 6]; 16] = [const { [const { U::new(0) }; 6] }; 16];
#[no_mangle]
pub extern "C" fn wet_config(enabled: u32, ms: f32, feedback: f32, room: f32) {
    for (i, v) in [
        ms.clamp(25., 750.),
        feedback.clamp(0., 0.88),
        room.clamp(0., 0.93),
    ]
    .iter()
    .enumerate()
    {
        SETTINGS[i].store(v.to_bits(), Relaxed)
    }
    ENABLE.store(enabled, Release)
}
#[no_mangle]
pub extern "C" fn wet_level(i: usize, delay: f32, room: f32, pre: i32) {
    for (k, v) in [delay, room].iter().enumerate() {
        SEND[i][k].store(v.clamp(0., 1.).to_bits(), Relaxed)
    }
    if pre != 0 {
        PRE.fetch_or(1 << i, Relaxed);
    } else {
        PRE.fetch_and(!(1 << i), Relaxed);
    }
}
#[no_mangle]
pub extern "C" fn deck_route(mask: u32, level: f32) {
    LEVEL.store(level.clamp(0., 2.).to_bits(), Relaxed);
    PLAYER.store(mask, Release)
}
pub fn player() -> u32 {
    PLAYER.load(Acquire)
}
pub fn advance<const B: usize>(
    eq: &mut studio::Rack,
    buses: &mut [[F; 512]; B],
    bits: &[usize],
    n: usize,
    routes: u32,
) {
    if !studio::playing() {
        studio::playback(eq, &mut []);
        return;
    }
    let mut buf = [Z; 512];
    studio::playback(eq, &mut buf[..n]);
    let level = f32::from_bits(LEVEL.load(Relaxed));
    for (j, &k) in bits.iter().enumerate() {
        if routes & (1 << k) != 0 {
            add(&mut buses[j][..n], &buf, level);
        }
    }
}
fn add(dst: &mut [F], src: &[F], amount: f32) {
    if amount > 0. {
        for (y, x) in dst.iter_mut().zip(src) {
            y[0] += x[0] * amount;
            y[1] += x[1] * amount;
        }
    }
}
const LEN: usize = 72001;
static mut ECHO: [F; LEN] = [Z; LEN];
static mut ROOM: [[f32; 5600]; 4] = [[0.; 5600]; 4];
pub struct Space {
    delay: [F; 512],
    room: [F; 512],
    time: usize,
    damp: [f32; 4],
    active: bool,
    pre: u32,
}
pub const SPACE: Space = Space {
    delay: [Z; 512],
    room: [Z; 512],
    time: 0,
    damp: [0.; 4],
    active: false,
    pre: 0,
};
impl Space {
    pub fn begin(&mut self, n: usize) -> bool {
        self.active = ENABLE.load(Acquire) != 0;
        if !self.active {
            self.time = 0;
            self.damp = [0.; 4];
            return false;
        }
        self.pre = PRE.load(Relaxed);
        self.delay[..n].fill(Z);
        self.room[..n].fill(Z);
        true
    }
    pub fn pre(&self, i: usize) -> bool {
        self.pre & (1 << i) != 0
    }
    pub fn send(&mut self, i: usize, x: &[F]) {
        let n = x.len();
        add(
            &mut self.delay[..n],
            x,
            f32::from_bits(SEND[i][0].load(Relaxed)),
        );
        add(
            &mut self.room[..n],
            x,
            f32::from_bits(SEND[i][1].load(Relaxed)),
        );
    }
    pub fn render(&mut self, n: usize) {
        let get = |k: usize| f32::from_bits(SETTINGS[k].load(Relaxed));
        let rate = RATE.load(Relaxed) as f32;
        let lag = ((rate * get(0) * 0.001).round() as usize).clamp(1, LEN - 1);
        let taps = [0.0297, 0.0371, 0.0427, 0.0539].map(|s| (rate * s) as usize);
        let feedback = get(1);
        let tail = get(2);
        for j in 0..n {
            let t = self.time;
            let read = |age: usize| {
                if t >= age {
                    unsafe { ECHO[(t - age) % LEN] }
                } else {
                    Z
                }
            };
            let d = read(lag);
            let e = read((lag / 2).max(1));
            let x = self.delay[j];
            unsafe {
                ECHO[t % LEN] = [
                    (x[0] + d[1] * feedback).clamp(-4., 4.),
                    (x[1] + d[0] * feedback).clamp(-4., 4.),
                ];
            }
            self.delay[j] = [0.7 * d[1] + 0.3 * e[0], 0.7 * d[0] + 0.3 * e[1]];
            let r = self.room[j];
            for k in 0..4 {
                let a = if t >= taps[k] {
                    unsafe { ROOM[k][t % taps[k]] }
                } else {
                    0.
                };
                self.damp[k] += 0.36 * (a - self.damp[k]);
            }
            let [a, b, c, d] = self.damp;
            for (k, v) in [a + b + c + d, a - b + c - d, a + b - c - d, a - b - c + d]
                .iter()
                .enumerate()
            {
                unsafe { ROOM[k][t % taps[k]] = (r[k % 2] * 0.5 + v * (0.5 * tail)).clamp(-4., 4.) }
            }
            self.room[j] = [a + c, b + d];
            self.time += 1;
        }
    }
    pub fn ret(&self, i: usize, b: &mut [F]) {
        add(b, &self.delay, f32::from_bits(SEND[i][0].load(Relaxed)));
        add(b, &self.room, f32::from_bits(SEND[i][1].load(Relaxed)));
    }
}
#[no_mangle]
pub unsafe extern "C" fn dynamics(i: usize, on: u32, amount: *const f32) {
    for j in 0..5 {
        COMP[i][j].store((*amount.add(j)).clamp(0., 1.).to_bits(), Relaxed)
    }
    COMP[i][5].store(on, Release);
}
// Pack the four split points into one coherent update.
static CUTS: [AtomicU64; 16] =
    [const { AtomicU64::new(120 | 450 << 16 | 1800 << 32 | 6000 << 48) }; 16];
static TIMES: [U; 16] = [const { U::new(25 | 100 << 16) }; 16];
#[no_mangle]
pub extern "C" fn compressor_shape(
    i: usize,
    a: u32,
    b: u32,
    c: u32,
    d: u32,
    attack_tenths: u32,
    release_ms: u32,
) {
    let hz = [
        a.clamp(40, 250),
        b.clamp(260, 1000),
        c.clamp(1010, 4000),
        d.clamp(4010, 16000),
    ];
    CUTS[i].store(
        hz.into_iter()
            .enumerate()
            .fold(0, |bits, (k, h)| bits | ((h as u64) << (16 * k))),
        Relaxed,
    );
    TIMES[i].store(
        attack_tenths.clamp(1, 1000) | (release_ms.clamp(10, 1500) << 16),
        Relaxed,
    );
}
#[derive(Clone, Copy)]
pub struct Bands {
    rate: u32,
    cuts: u64,
    times: u32,
    cross: [f32; 4],
    attack: f32,
    release: f32,
    low: [F; 4],
    gain: [f32; 5],
    on: bool,
}
pub const FLAT: Bands = Bands {
    rate: 0,
    cuts: 0,
    times: 0,
    cross: [0.; 4],
    attack: 0.,
    release: 0.,
    low: [Z; 4],
    gain: [1.; 5],
    on: false,
};
impl Bands {
    pub fn process(&mut self, i: usize, buf: &mut [F]) {
        if COMP[i][5].load(Acquire) == 0 {
            if self.on {
                *self = FLAT
            }
            return;
        }
        self.on = true;
        let rate = RATE.load(Relaxed);
        let cuts = CUTS[i].load(Relaxed);
        let times = TIMES[i].load(Relaxed);
        if (rate, cuts, times) != (self.rate, self.cuts, self.times) {
            let sr = rate as f32;
            self.cross = std::array::from_fn(|k| {
                1. - (-std::f32::consts::TAU * ((cuts >> (16 * k)) & 65535) as f32 / sr).exp()
            });
            self.attack = 1. - (-10000. / ((times & 65535) as f32 * sr)).exp();
            self.release = 1. - (-1000. / ((times >> 16) as f32 * sr)).exp();
            (self.rate, self.cuts, self.times) = (rate, cuts, times);
        }
        let (cross, attack, release) = (self.cross, self.attack, self.release);
        let strength: [f32; 5] = std::array::from_fn(|j| f32::from_bits(COMP[i][j].load(Relaxed)));

        for f in buf {
            let mut prev = Z;
            let mut sum = Z;
            for k in 0..5 {
                let mut x = *f;
                if k < 4 {
                    for c in 0..2 {
                        self.low[k][c] += cross[k] * (x[c] - self.low[k][c]);
                    }
                    x = self.low[k]
                }
                let y = [x[0] - prev[0], x[1] - prev[1]];
                prev = x;
                let peak = y[0].abs().max(y[1].abs());
                let target = 1. / (1. + strength[k] * 10. * (peak - 0.125).max(0.));
                let g = &mut self.gain[k];
                *g += (target - *g) * if target < *g { attack } else { release };
                sum[0] += y[0] * *g;
                sum[1] += y[1] * *g;
            }
            *f = sum;
        }
    }
}

#[cfg(test)]
pub fn compressor_response() {
    let mut b = FLAT;
    let mut x = [[0.9, 0.45]; 256];
    let dry = x;
    b.process(13, &mut x);
    assert_eq!(x, dry);
    unsafe { dynamics(13, 1, [1.; 5].as_ptr()) }
    compressor_shape(13, 80, 390, 1600, 9000, 5, 50);
    b.process(13, &mut x);
    let fast = b.attack;
    let low = b.cross[0];
    let release = b.release;
    assert!(x[255][0] < 0.3);
    compressor_shape(13, 220, 850, 3500, 12000, 800, 1200);
    b.process(13, &mut x);
    assert!(b.attack < fast && b.cross[0] > low && b.release < release);
    unsafe { dynamics(13, 0, [0.; 5].as_ptr()) }
    b.process(13, &mut x);
    assert!(!b.on && b.rate == 0);
}
