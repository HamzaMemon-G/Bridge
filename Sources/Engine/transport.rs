use super::*;
static SETTINGS: [U; 16] = [const { U::new(0) }; 16];
// RX 4: unfilled frames on interrupted edges. 5: subsequent recovery
// silence. 6: longest observed interval between accepted datagrams (us).
static COUNTS: [[U; 7]; 16] = [const { [const { U::new(0) }; 7] }; 16];
#[no_mangle]
pub extern "C" fn stream_option(i: usize, format: u32, quality: i32) {
    if i >= 16 || LIVE.load(Acquire) {
        return;
    }
    SETTINGS[i].store(
        format.min(11) | (((quality.clamp(-1, 4) + 1) as u32) << 8),
        Relaxed,
    );
}
pub fn quality(i: usize, default: u32) -> u32 {
    (SETTINGS[i].load(Relaxed) >> 8)
        .checked_sub(1)
        .unwrap_or(default)
}
pub fn reset() {
    for row in &COUNTS {
        for v in row {
            v.store(0, Relaxed)
        }
    }
}
#[no_mangle]
pub extern "C" fn stream_stat(i: usize, k: usize) -> u32 {
    COUNTS
        .get(i)
        .and_then(|r| r.get(k))
        .map_or(0, |v| v.load(Relaxed))
}
pub fn count(i: usize, k: usize, n: u32) {
    COUNTS[i][k].fetch_add(n, Relaxed);
}
// TX rows reuse the RX starvation column for peak queued frames.
pub fn queued(slot: usize, frames: u32) {
    maximum(OUT[slot], 3, frames);
}
pub fn maximum(i: usize, k: usize, frames: u32) {
    let peak = &COUNTS[i][k];
    if frames > peak.load(Relaxed) {
        peak.store(frames, Relaxed);
    }
}
pub struct Sender {
    slot: usize,
    n: usize,
    pairs: usize,
    converter: Option<rates::Converter>,
    scratch: Vec<F>,
    ip: Ipv4Addr,
    port: u16,
    packet: [u8; 1464],
    seq: u32,
    bytes: usize,
    ch: usize,
}
impl Sender {
    pub fn new(l: &Link, mix: u32, default: u32) -> Self {
        let id = OUT[l.slot];
        let (kind, base) = pcm::format(SETTINGS[id].load(Relaxed) & 15);
        let ch = stream_patch::channels(l.slot, base);
        let bytes = pcm::WIDTHS[kind as usize];
        let n = (64usize << quality(id, default).min(2)).min(pcm::MAX_DATA / (bytes * ch));
        let hz = rates::wire(id, mix);
        let rate = rates::code(hz).unwrap();
        let pairs = ch.div_ceil(2);
        let converter = rates::Converter::new(mix, hz, pairs);
        let length = if converter.is_some() {
            (n * mix as usize).div_ceil(hz as usize) * pairs
        } else {
            0
        };
        let mut packet = [0; 1464];
        packet[..28].copy_from_slice(&header(&l.name, rate, n)[..28]);
        packet[6] = (ch - 1) as u8;
        packet[7] = kind;
        Self {
            slot: l.slot,
            pairs,
            converter,
            scratch: vec![Z; length],
            n,
            ip: l.ip,
            port: l.port,
            packet,
            seq: 0,
            bytes,
            ch,
        }
    }
    pub fn converting(&self) -> bool {
        self.converter.is_some()
    }
    pub fn flush(&mut self, sock: &UdpSocket, buf: &mut [F; 1024]) -> bool {
        let queue = &Q[16 + self.slot];
        let pairs = self.pairs;
        let frames = queue.len() / pairs;
        queued(self.slot, frames as u32);
        let packet = &mut buf[..self.n * pairs];
        if let Some(filter) = &mut self.converter {
            let needed = filter.needed(self.n);
            if frames < needed {
                return false;
            }
            let input = &mut self.scratch[..needed * pairs];
            if !queue.pop(input, 4096 * pairs) {
                return false;
            }
            if frames > 4096 {
                filter.reset_history();
            }
            filter.render(needed, |k, j| input[k * pairs + j], packet);
            if PARAM[OUT[self.slot]][7].load(Relaxed) & 1 != 0 {
                filter.reset_history();
                packet.fill(Z);
            }
        } else if frames < self.n || !queue.pop(packet, 4096 * pairs) {
            return false;
        }
        self.send(sock, packet);
        true
    }
    fn encode(&mut self, buf: &[F]) -> &[u8] {
        self.packet[24..28].copy_from_slice(&self.seq.to_le_bytes());
        self.seq = self.seq.wrapping_add(1);
        let size = 28 + self.n * self.ch * self.bytes;
        pcm::encode(buf, self.packet[7], self.ch, &mut self.packet[28..size]);
        &self.packet[..size]
    }
    pub fn send(&mut self, sock: &UdpSocket, buf: &[F]) {
        let addr = (self.ip, self.port);
        let id = OUT[self.slot];
        if sock.send_to(self.encode(buf), addr).is_ok() {
            count(id, 0, 1);
            STATS[1].fetch_add(1, Relaxed);
        } else {
            count(id, 2, 1)
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn wire_formats() {
        let l = Link {
            slot: 7,
            ip: Ipv4Addr::LOCALHOST,
            port: 6980,
            out: true,
            name: "Stereo".into(),
        };
        for format in 0..4 {
            SETTINGS[15].store(format | (3 << 8), Relaxed);
            let mut s = Sender::new(&l, 48000, 0);
            let buf = [[1., -0.5]; 256];
            let p = s.encode(&buf);
            assert!(valid(p, &header("Stereo", 3, 64)));
            assert_eq!(p[5], if format == 1 { 238 } else { 255 });
            match format {
                0 => assert_eq!(&p[28..32], &[255, 127, 0, 192]),
                1 => assert_eq!(&p[28..34], &[255, 255, 127, 0, 0, 192]),
                2 => assert_eq!(&p[28..30], &[0, 32]),
                _ => assert_eq!(&p[28..31], &[0, 0, 32]),
            }
        }
        SETTINGS[15].store(0, Relaxed);
    }
}
