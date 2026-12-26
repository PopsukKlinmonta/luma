// Included in the same correctness and timing harness as quick_sort.
fn radix_sort<'a>(mut src: &'a mut [i64], mut dst: &'a mut [i64]) {
    let (mut low, mut high) = (src[0], src[0]);
    for &x in src.iter() {
        low = low.min(x);
        high = high.max(x);
    }
    let span = high.wrapping_sub(low) as u64;
    let mut shift = 0;
    while shift < 64 && (span >> shift) != 0 {
        let digit = |x: i64| ((x.wrapping_sub(low) as u64 >> shift) & 255) as usize;
        let mut counts = [0usize; 256];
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
        shift += 8;
    }
    if shift % 16 != 0 {
        dst.copy_from_slice(src);
    }
}
