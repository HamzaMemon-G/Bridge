// macOS, mach/thread_policy.h. A separate worker owns nonblocking UDP.
// The HAL callback always remains under Core Audio's own scheduling policy.
use std::{
    ffi::c_void,
    sync::atomic::{AtomicBool, AtomicU32, Ordering::*},
};
const STANDARD: i32 = 1;
const CONSTRAINED: i32 = 2;
extern "C" {
    fn pthread_self() -> *mut c_void;
    fn pthread_mach_thread_np(p: *mut c_void) -> u32;
    fn thread_policy_set(t: u32, flavor: i32, policy: *mut u32, count: u32) -> i32;
    fn mach_timebase_info(out: *mut [u32; 2]) -> i32;
    fn mach_absolute_time() -> u64;
    fn clock_gettime_nsec_np(clock: i32) -> u64;
}
static REQUEST: AtomicBool = AtomicBool::new(false);
static STATUS: AtomicU32 = AtomicU32::new(0);

#[no_mangle]
pub extern "C" fn network_deadline(enabled: i32) {
    REQUEST.store(enabled != 0, Release);
}

#[no_mangle]
pub extern "C" fn delivery_status() -> u32 {
    STATUS.load(Acquire)
}
pub fn reset() {
    STATUS.store(0, Release);
}

// A single preempted syscall is not CPU overload. Account for thread CPU
// over eight periods and separately cap packet processing in one period.
// Check at batch boundaries and after at most eight additional operations.
const THREAD_CPU: i32 = 16;
const CPU_BUDGET_NS: u64 = 500_000;
const PERIODS: u64 = 8;

struct Budget {
    period: u64,
    next: u64,
    operations: u32,
    window: u64,
    initial_cpu: u64,
}
impl Budget {
    fn new(period: u64, now: u64, cpu: u64) -> Self {
        Self {
            period,
            next: now + period,
            operations: 0,
            window: now + period * PERIODS,
            initial_cpu: cpu,
        }
    }
    fn allow(&mut self, now: u64, cpu: u64, operations: u32) -> bool {
        if cpu < self.initial_cpu || cpu - self.initial_cpu > PERIODS * CPU_BUDGET_NS {
            return false;
        }
        if now >= self.window {
            self.initial_cpu = cpu;
            self.window = now + self.period * PERIODS;
        }
        if now >= self.next {
            self.next = now + self.period;
            self.operations = 0;
        }
        self.operations += operations;
        self.operations <= 64
    }
}
pub struct Worker {
    thread: u32,
    budget: Budget,
    active: bool,
    pending: u32,
}
impl Worker {
    pub fn start(hz: u32, eligible: bool) -> Option<Self> {
        if !REQUEST.load(Acquire) {
            return None;
        }
        if !eligible || !matches!(hz, 44100 | 48000 | 96000) {
            STATUS.store(2, Release);
            return None;
        }
        STATUS.store(3, Release);
        let mut scale = [0u32; 2];
        if unsafe { mach_timebase_info(&mut scale) } != 0 || scale.contains(&0) {
            return None;
        }
        let ticks = |ns: u64| ns * scale[1] as u64 / scale[0] as u64;
        let period = ticks(256_000_000_000 / hz as u64);
        let budget = Budget::new(period, unsafe { mach_absolute_time() }, unsafe {
            clock_gettime_nsec_np(THREAD_CPU)
        });
        let thread = unsafe { pthread_mach_thread_np(pthread_self()) };
        // mach_absolute_time units. A nominal 0.5 ms of work due in 1 ms.
        let mut policy = [
            period as u32,
            ticks(CPU_BUDGET_NS) as u32,
            ticks(1_000_000) as u32,
            1,
        ];
        if unsafe { thread_policy_set(thread, CONSTRAINED, policy.as_mut_ptr(), 4) } != 0 {
            return None;
        }
        STATUS.store(1, Release);
        Some(Self {
            thread,
            budget,
            active: true,
            pending: 0,
        })
    }
    pub fn charge(&mut self, operations: u32) {
        if !self.active {
            return;
        }
        self.pending += operations;
        if operations != 0 && self.pending < 8 {
            return;
        }
        let now = unsafe { mach_absolute_time() };
        let cpu = unsafe { clock_gettime_nsec_np(THREAD_CPU) };
        if !self.budget.allow(now, cpu, self.pending) {
            self.lower();
        }
        self.pending = 0;
    }
    fn lower(&mut self) {
        if self.active {
            let mut standard = 0;
            if unsafe { thread_policy_set(self.thread, STANDARD, &mut standard, 0) } == 0 {
                self.active = false;
                STATUS.store(4, Release);
            } else {
                STATUS.store(5, Release);
            }
        }
    }
}
impl Drop for Worker {
    fn drop(&mut self) {
        self.lower();
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn overload_fallback_does_not_accumulate_idle_time() {
        let mut b = Budget::new(5000, 100, 3000);
        assert!(b.allow(100, 3000, 4));
        assert!(b.allow(1200, 3100, 60));
        assert!(!b.allow(1202, 3102, 1));
        assert!(b.allow(7101, 3200, 64));
        assert!(!b.allow(7102, 3200, 1));
        assert!(b.allow(13000, 3300, 4));
        assert!(!b.allow(19000, 4_003_001, 4));
        let mut idle = Budget::new(5000, 0, 3000);
        assert!(idle.allow(2_500_000, 3100, 8));
        assert!(idle.allow(2_500_010, 3300, 8));
        assert!(!idle.allow(2_500_100, 0, 0));
    }
}
