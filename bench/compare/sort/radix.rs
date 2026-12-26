// Included in the same correctness and timing harness as quick_sort.
const BITS: u32 = if cfg!(wide) { 11 } else { 8 };
const BUCKETS: usize = 1 << BITS;

fn radix_sort<'a>(mut src: &'a mut [i64], mut dst: &'a mut [i64]) {
    let (mut low, mut high) = (src[0], src[0]);
    for &x in src.iter() {
        low = low.min(x);
        high = high.max(x);
    }
    let span = high.wrapping_sub(low) as u64;
    let mut shift = 0u32;
    while shift < 64 && (span >> shift) != 0 {
        let digit = |x: i64| (x.wrapping_sub(low) as u64 >> shift) as usize & (BUCKETS - 1);
        let mut counts = [0usize; BUCKETS];
        for &x in src.iter() {
            counts[digit(x)] += 1;
        }
        let mut offset = 0;
        for count in &mut counts {
            let n = *count;
            *count = offset;
            offset += n;
        }
        for &x in src.iter() {
            let pos = &mut counts[digit(x)];
            dst[*pos] = x;
            *pos += 1;
        }
        std::mem::swap(&mut src, &mut dst);
        shift += BITS;
    }
    if shift % (2 * BITS) != 0 {
        dst.copy_from_slice(src);
    }
}
