// VBAN audio, revision 13, sections 2-3. Packet bytes are little endian.
// Only native, byte-aligned PCM is accepted. All counts are in sample frames.
use super::F;
pub const MAX_DATA: usize = 1436;
pub const WIDTHS: [usize; 6] = [1, 2, 3, 4, 4, 8];

// Existing scene codes 0/1/2/3 are stereo 16/24 and mono 16/24.
pub fn format(code: u32) -> (u8, usize) {
    let id = (code & 1) + ((code >> 2) * 2);
    (
        [1, 2, 3, 4, 0, 5][id as usize],
        if code & 2 == 0 { 2 } else { 1 },
    )
}
pub fn valid(p: &[u8], h: &[u8]) -> bool {
    if !(28..=28 + MAX_DATA).contains(&p.len())
        || p[..5] != h[..5]
        || p[8..24] != h[8..24]
        || p[6] >= 8
    {
        return false;
    }
    let Some(size) = WIDTHS.get(p[7] as usize) else {
        return false;
    };
    let count = (1 + p[5] as usize) * (1 + p[6] as usize);
    p.len() == 28 + count * size
}
#[inline]
fn clean(v: f32) -> f32 {
    if v.is_finite() {
        v.clamp(-1., 1.)
    } else {
        0.
    }
}
#[inline]
fn sample(data: &[u8], kind: u8) -> f32 {
    match kind {
        0 => (data[0] as f32 - 128.) * (1. / 128.),
        1 => i16::from_le_bytes(data[..2].try_into().unwrap()) as f32 * (1. / 32768.),
        2 => i32::from_le_bytes([0, data[0], data[1], data[2]]) as f32 * (1. / 2147483648.),
        3 => i32::from_le_bytes(data[..4].try_into().unwrap()) as f32 * (1. / 2147483648.),
        4 => clean(f32::from_le_bytes(data[..4].try_into().unwrap())),
        5 => clean(f64::from_le_bytes(data[..8].try_into().unwrap()) as f32),
        _ => 0.,
    }
}
#[inline]
fn write(data: &mut [u8], kind: u8, v: f32) {
    let x = clean(v);
    match kind {
        0 => data[0] = ((128. * x).round() + 128.) as u8,
        1 => data.copy_from_slice(&((x * 32768.).round() as i16).to_le_bytes()),
        2 => data.copy_from_slice(
            &((x * 8388608.).round().clamp(-8388608., 8388607.) as i32).to_le_bytes()[..3],
        ),
        3 => data.copy_from_slice(&((x * 2147483648.).round() as i32).to_le_bytes()),
        4 => data.copy_from_slice(&x.to_le_bytes()),
        5 => data.copy_from_slice(&(x as f64).to_le_bytes()),
        _ => unreachable!(),
    }
}
pub struct Decoder<'a> {
    data: &'a [u8],
    kind: u8,
    stride: usize,
    offsets: [Option<usize>; 2],
}
impl<'a> Decoder<'a> {
    // The caller has checked the packet size, format and channel count.
    pub fn new(p: &'a [u8], sides: Option<[i32; 2]>) -> Self {
        let kind = p[7];
        let bytes = WIDTHS[kind as usize];
        let channels = 1 + p[6] as usize;
        let sides = sides.unwrap_or([0, if channels == 1 { 0 } else { 1 }]);
        let offsets = sides.map(|index| {
            let c = index as usize;
            if c < channels {
                Some(c * bytes)
            } else {
                None
            }
        });
        Self {
            data: &p[28..],
            kind,
            stride: channels * bytes,
            offsets,
        }
    }
    #[inline]
    pub fn at(&self, j: usize) -> F {
        let frame = &self.data[j * self.stride..];
        self.offsets
            .map(|pos| pos.map_or(0., |k| sample(&frame[k..], self.kind)))
    }
}
pub fn encode(buf: &[F], kind: u8, channels: usize, dst: &mut [u8]) {
    // Preserve the fast path for the default PC headset setup.
    if kind == 1 && channels == 2 {
        for (pair, out) in buf.iter().zip(dst.chunks_exact_mut(4)) {
            write(&mut out[..2], 1, pair[0]);
            write(&mut out[2..], 1, pair[1]);
        }
        return;
    }
    let bytes = WIDTHS[kind as usize];
    let pairs = channels.div_ceil(2);
    for (frame, out) in buf
        .chunks_exact(pairs)
        .zip(dst.chunks_exact_mut(channels * bytes))
    {
        for (c, part) in out.chunks_exact_mut(bytes).enumerate() {
            let x = if channels == 1 {
                0.5 * (frame[0][0] + frame[0][1])
            } else {
                frame[c / 2][c % 2]
            };
            write(part, kind, x);
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use crate::header;
    #[test]
    fn exact_samples_and_limits() {
        let samples: [&[u8]; 6] = [
            &[64],
            &[0, 192],
            &[0, 0, 192],
            &[0, 0, 0, 192],
            &[0, 0, 0, 191],
            &[0, 0, 0, 0, 0, 0, 224, 191],
        ];
        for (kind, bytes) in samples.iter().enumerate() {
            assert_eq!(sample(bytes, kind as u8), -0.5);
            let mut out = [0u8; 8];
            write(&mut out[..bytes.len()], kind as u8, -0.5);
            assert_eq!(&out[..bytes.len()], *bytes);
        }
        assert_eq!(sample(&f32::NAN.to_le_bytes(), 4), 0.);
        assert_eq!(sample(&f64::INFINITY.to_le_bytes(), 5), 0.);
        assert_eq!(sample(&5f32.to_le_bytes(), 4), 1.);
        assert_eq!(sample(&[128], 0), 0.);
        let mut mono = [0; 1];
        encode(&[[0.5, -0.5]], 0, 1, &mut mono);
        assert_eq!(mono, [128]);
    }
    #[test]
    fn native_channel_formats_and_bounds() {
        let h = header("Channels", 3, 64);
        let mut p = [0u8; 1464];
        p[..28].copy_from_slice(&h[..28]);
        for (kind, &bytes) in WIDTHS.iter().enumerate() {
            for channels in 1..=8usize {
                let pairs = channels.div_ceil(2);
                let n = (MAX_DATA / (channels * bytes)).min(256);
                let len = 28 + n * channels * bytes;
                p[5] = (n - 1) as u8;
                p[6] = (channels - 1) as u8;
                p[7] = kind as u8;
                let frames: Vec<F> = (0..n * pairs)
                    .map(|j| {
                        let x =
                            ((j / pairs) % 3) as f32 * 0.125 + ((j % pairs) * 2) as f32 * 0.0625;
                        [x, if channels == 1 { x } else { x + 0.0625 }]
                    })
                    .collect();
                encode(&frames, kind as u8, channels, &mut p[28..len]);
                assert!(valid(&p[..len], &h));
                assert!(!valid(&p[..len - 1], &h));
                for c in 0..channels {
                    let d = Decoder::new(&p[..len], Some([c as i32, -1]));
                    for j in 0..n {
                        assert_eq!(d.at(j), [frames[j * pairs + c / 2][c % 2], 0.]);
                    }
                }
                let auto = Decoder::new(&p[..len], None);
                assert_eq!(auto.at(n - 1), frames[(n - 1) * pairs]);
                let outside = Decoder::new(&p[..len], Some([8, -1]));
                assert_eq!(outside.at(0), [0., 0.]);
            }
        }
        for bad in [6, 7, 8, 16, 0xf1] {
            p[7] = bad;
            assert!(!valid(&p, &h));
        }
        p[7] = 1;
        p[6] = 8;
        p[5] = 0;
        assert!(!valid(&p[..46], &h));
        assert!(!valid(&[], &h));
    }
}
