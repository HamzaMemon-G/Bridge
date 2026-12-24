// One atomic snapshot for the entire hardware patch. Sources are final
// post-fader bus slots in display order, never raw input or another patch.
use super::*;
static MAP: AtomicU64 = AtomicU64::new(0);
#[no_mangle]
pub unsafe extern "C" fn live_map(width: u32, lanes: *const i32) -> i32 {
    if width == 0 {
        MAP.store(0, Release);
        return 1;
    }
    let mode = layout::current();
    if lanes.is_null() || !matches!(width, 2 | 4 | 6 | 8) || width > [2, 6, 8][mode as usize] {
        return 0;
    }
    let mut word = (width as u64 / 2) << 48;
    for j in 0..width as usize {
        let source = *lanes.add(j);
        if source < -1 || source >= 2 * layout::buses(mode).len() as i32 {
            return 0;
        }
        word |= ((source + 1) as u64) << (5 * j);
    }
    MAP.store(word, Release);
    1
}
pub fn snapshot(patch: bool, group: usize) -> u64 {
    if patch || group != 0 {
        0
    } else {
        MAP.load(Acquire)
    }
}
pub fn publish<const B: usize>(word: u64, buses: &[[F; 512]; B], n: usize) {
    for slot in 0..(word >> 48) as usize {
        let dest = [5, 6, 7, 13][slot];
        let routes = word >> (10 * slot);
        let muted = PARAM[dest][7].load(Relaxed) & 1 != 0;
        let channel = |c: usize, k: usize| {
            let v = ((routes >> (5 * c)) & 31) as usize;
            if muted || v == 0 || v > 2 * B {
                0.
            } else {
                buses[(v - 1) / 2][k][(v - 1) % 2]
            }
        };
        Q[dest].push(n, |k| [channel(0, k), channel(1, k)]);
    }
}
