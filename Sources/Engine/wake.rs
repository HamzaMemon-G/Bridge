// Darwin sys/event.h, kevent64 ABI. The kernel coalesces EVFILT_USER
// triggers until delivered. UDP stays level-triggered for bounded RX batches.
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicU64, Ordering::*};
const READ: i16 = -1;
const USER: i16 = -10;
const ADD: u16 = 1;
const CLEAR: u16 = 0x20;
const TRIGGER: u32 = 0x01000000;
#[repr(C)]
#[derive(Default, Clone, Copy)]
struct Event {
    id: u64,
    filter: i16,
    flags: u16,
    notes: u32,
    data: i64,
    user: u64,
    ext: [u64; 2],
}
const _: () = assert!(size_of::<Event>() == 48);
extern "C" {
    fn kqueue() -> i32;
    fn kevent64(
        fd: i32,
        changes: *const Event,
        n: i32,
        events: *mut Event,
        max: i32,
        flags: u32,
        timeout: *const std::ffi::c_void,
    ) -> i32;
    fn mach_absolute_time() -> u64;
}
static START: AtomicU64 = AtomicU64::new(0);
static PEAK: AtomicU64 = AtomicU64::new(0);
#[no_mangle]
pub extern "C" fn wake_peak_ticks() -> u64 {
    PEAK.load(Relaxed)
}
pub fn reset() {
    PEAK.store(0, Relaxed);
}
pub fn open(socket: i32) -> Option<OwnedFd> {
    let fd = unsafe { kqueue() };
    if fd < 0 {
        return None;
    }
    let owner = unsafe { OwnedFd::from_raw_fd(fd) };
    let list = [
        Event {
            id: socket as u64,
            filter: READ,
            flags: ADD,
            ..Default::default()
        },
        Event {
            filter: USER,
            flags: ADD | CLEAR,
            ..Default::default()
        },
    ];
    if unsafe {
        kevent64(
            owner.as_raw_fd(),
            list.as_ptr(),
            2,
            null_mut(),
            0,
            0,
            null(),
        )
    } < 0
    {
        return None;
    }
    Some(owner)
}
pub fn signal(fd: i32) -> bool {
    let change = Event {
        filter: USER,
        notes: TRIGGER,
        ..Default::default()
    };
    unsafe {
        START.store(mach_absolute_time(), Release);
        kevent64(fd, &change, 1, null_mut(), 0, 0, null()) >= 0
    }
}
pub fn wait(fd: i32) -> Option<(bool, bool)> {
    let mut events = [Event::default(); 2];
    let n = unsafe { kevent64(fd, null(), 0, events.as_mut_ptr(), 2, 0, null()) };
    if n < 0 {
        if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
            return Some((false, false));
        }
        return None;
    }
    let list = &events[..n as usize];
    let tx = list.iter().any(|e| e.filter == USER);
    if tx {
        let start = START.load(Acquire);
        let ticks = unsafe { mach_absolute_time() }.saturating_sub(start);
        if ticks > PEAK.load(Relaxed) {
            PEAK.store(ticks, Relaxed)
        }
    }
    Some((tx, list.iter().any(|e| e.filter == READ)))
}
