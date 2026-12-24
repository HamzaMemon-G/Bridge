// Control traffic stays off the audio thread. Only complete channel voice messages are supported.
use super::*;
use std::collections::VecDeque;
#[derive(Default)]
pub struct Config {
    pub rx: bool,
    pub tx: bool,
    input: String,
    output: String,
}
static NOTIFY: Mutex<Option<extern "C" fn()>> = Mutex::new(None);
#[no_mangle]
pub extern "C" fn midi_notify(callback: Option<extern "C" fn()>) {
    *NOTIFY.lock().unwrap() = callback;
}
static CONFIG: Mutex<Option<Config>> = Mutex::new(None);
static INBOX: Mutex<VecDeque<u32>> = Mutex::new(VecDeque::new());
static OUTBOX: Mutex<Option<(UdpSocket, Ipv4Addr, u16, [u8; 31], u32)>> = Mutex::new(None);
#[no_mangle]
pub unsafe extern "C" fn midi_config(
    rx: i32,
    tx: i32,
    input: *const c_char,
    output: *const c_char,
) -> i32 {
    let read = |p| CStr::from_ptr(p).to_string_lossy().into_owned();
    let (input, output) = (read(input), read(output));
    if (rx != 0 && !(1..=16).contains(&input.len()))
        || (tx != 0 && !(1..=16).contains(&output.len()))
        || (rx != 0 && tx != 0 && input == output)
    {
        return 2;
    }
    *CONFIG.lock().unwrap() = Some(Config {
        rx: rx != 0,
        tx: tx != 0,
        input,
        output,
    });
    0
}
pub fn take() -> Config {
    CONFIG.lock().unwrap().take().unwrap_or_default()
}
pub fn stop() {
    *OUTBOX.lock().unwrap() = None;
    INBOX.lock().unwrap().clear();
    take();
}
pub struct Receiver {
    ip: Ipv4Addr,
    name: [u8; 16],
    last: Option<(u32, Instant)>,
}
fn packet(name: &str) -> [u8; 31] {
    let mut h = [0; 31];
    h[..8].copy_from_slice(b"VBAN\x2e\0\0\x10");
    h[8..8 + name.len()].copy_from_slice(name.as_bytes());
    h
}
pub fn start(
    c: Config,
    s: &UdpSocket,
    ip: Ipv4Addr,
    port: u16,
) -> std::io::Result<Option<Receiver>> {
    if c.tx {
        *OUTBOX.lock().unwrap() = Some((s.try_clone()?, ip, port, packet(&c.output), 0))
    }
    Ok(c.rx.then(|| Receiver {
        ip,
        name: packet(&c.input)[8..24].try_into().unwrap(),
        last: None,
    }))
}
fn size(status: u8) -> usize {
    match status >> 4 {
        8..=11 | 14 => 3,
        12 | 13 => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn midi_send(word: u32) -> i32 {
    let [kind, status, a, b] = word.to_be_bytes();
    let n = size(status);
    if kind >> 4 != 2 || n == 0 || a >= 128 || b >= 128 {
        return 0;
    }
    let mut out = OUTBOX.lock().unwrap();
    let Some((sock, ip, port, p, id)) = out.as_mut() else {
        return 0;
    };
    p[24..28].copy_from_slice(&id.to_le_bytes());
    p[28..].copy_from_slice(&[status, a, b]);
    *id = id.wrapping_add(1);
    sock.send_to(&p[..28 + n], (*ip, *port)).is_ok() as i32
}
#[no_mangle]
pub extern "C" fn midi_next() -> u32 {
    INBOX.lock().unwrap().pop_front().unwrap_or(0)
}
impl Receiver {
    pub fn receive(&mut self, p: &[u8], ip: std::net::IpAddr) -> bool {
        if ip != self.ip
            || !(30..=1464).contains(&p.len())
            || &p[..4] != b"VBAN"
            || p[4] & 0xe0 != 0x20
            || p[5] & 128 != 0
            || !matches!(p[7], 0 | 16)
            || p[8..24] != self.name
        {
            return false;
        }
        let id = u32::from_le_bytes(p[24..28].try_into().unwrap());
        if let Some((last, t)) = self.last {
            if t.elapsed() < Duration::from_secs(1) && id.wrapping_sub(last) as i32 <= 0 {
                return true;
            }
        }
        let mut bytes = &p[28..];
        let mut batch = [0u32; 718];
        let mut count = 0;
        while !bytes.is_empty() {
            let n = size(bytes[0]);
            if n == 0 || bytes.len() < n || bytes[1..n].iter().any(|&x| x >= 128) {
                return false;
            }
            batch[count] =
                u32::from_be_bytes([0x20, bytes[0], bytes[1], if n == 3 { bytes[2] } else { 0 }]);
            count += 1;
            bytes = &bytes[n..];
        }
        let mut q = INBOX.lock().unwrap();
        if q.len() + count > 1024 {
            return false;
        }
        let wake = q.is_empty();
        q.extend(&batch[..count]);
        drop(q);
        if wake {
            if let Some(signal) = *NOTIFY.lock().unwrap() {
                signal()
            }
        }
        self.last = Some((id, Instant::now()));
        true
    }
}
