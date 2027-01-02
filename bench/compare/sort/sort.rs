fn insertion_sort(xs: &mut [i64]) {
    for i in 1..xs.len() {
        let key = xs[i];
        let mut j = i as i64 - 1;
        while j >= 0 && xs[j as usize] > key {
            xs[(j + 1) as usize] = xs[j as usize];
            j -= 1;
        }
        xs[(j + 1) as usize] = key;
    }
}

fn quick_sort(xs: &mut [i64], lo: i64, hi: i64) {
    if lo >= hi { return; }
    let pivot = xs[(lo + (hi - lo) / 2) as usize];
    let mut i = lo - 1;
    let mut j = hi + 1;
    loop {
        i += 1;
        while xs[i as usize] < pivot { i += 1; }
        j -= 1;
        while xs[j as usize] > pivot { j -= 1; }
        if i >= j { break; }
        xs.swap(i as usize, j as usize);
    }
    quick_sort(xs, lo, j);
    quick_sort(xs, j + 1, hi);
}

fn is_sorted(xs: &[i64]) -> bool {
    for i in 1..xs.len() {
        if xs[i - 1] > xs[i] { return false; }
    }
    true
}

fn array_sum_wrap(xs: &[i64]) -> i64 {
    let mut s = 0i64;
    for &v in xs { s = s.wrapping_add(v); }
    s
}

fn array_xor(xs: &[i64]) -> i64 {
    let mut x = 0i64;
    for &v in xs { x ^= v; }
    x
}

fn verify_cases() -> bool {
    let mut ok = true;

    let mut small = [5, 3, 8, 1, 9, 2, 7, 4, 6, 0];
    let (s1, x1) = (array_sum_wrap(&small), array_xor(&small));
    insertion_sort(&mut small);
    if !is_sorted(&small) || array_sum_wrap(&small) != s1 || array_xor(&small) != x1 || small[0] != 0 || small[9] != 9 {
        ok = false;
    }

    let mut edge = [0, -1, 1, i64::MAX, i64::MIN, -42, 42, -1_000_000, 1_000_000, 0];
    let (s2, x2) = (array_sum_wrap(&edge), array_xor(&edge));
    quick_sort(&mut edge, 0, 9);
    if !is_sorted(&edge) || array_sum_wrap(&edge) != s2 || array_xor(&edge) != x2 || edge[0] != i64::MIN || edge[9] != i64::MAX {
        ok = false;
    }

    let mut rev = [0i64; 2000];
    for i in 0..2000 { rev[i] = 2000 - i as i64; }
    let (s3, x3) = (array_sum_wrap(&rev), array_xor(&rev));
    quick_sort(&mut rev, 0, 1999);
    if !is_sorted(&rev) || array_sum_wrap(&rev) != s3 || array_xor(&rev) != x3 || rev[0] != 1 || rev[1999] != 2000 {
        ok = false;
    }

    quick_sort(&mut rev, 0, 1999);
    if !is_sorted(&rev) || rev[0] != 1 || rev[1999] != 2000 {
        ok = false;
    }

    let mut dup = [777i64; 2000];
    quick_sort(&mut dup, 0, 1999);
    if !is_sorted(&dup) || dup[0] != 777 || dup[1999] != 777 {
        ok = false;
    }

    ok
}

fn main() {
    let edge_ok = verify_cases();
    let mut arr = [0i64; 10_000];
    let mut seed: i64 = 123_456_789;
    let mut checksum: i64 = 0;
    let mut all_sorted = edge_ok;

    for _round in 0..40 {
        let mut sum_before: i64 = 0;
        let mut xor_before: i64 = 0;
        for i in 0..arr.len() {
            seed = (seed * 1_103_515_245 + 12_345) % 2_147_483_648;
            let val = (seed % 2_000_001) - 1_000_000;
            arr[i] = val;
            sum_before = sum_before.wrapping_add(val);
            xor_before ^= val;
        }
        quick_sort(&mut arr, 0, 9999);
        if !is_sorted(&arr) || array_sum_wrap(&arr) != sum_before || array_xor(&arr) != xor_before {
            all_sorted = false;
        }
        checksum = checksum.wrapping_add(arr[0]).wrapping_add(arr[5000]).wrapping_add(arr[9999]);
    }

    println!("edge_cases_ok: {}", edge_ok);
    println!("all_sorted_ok: {}", all_sorted);
    println!("checksum: {}", checksum);
    if !edge_ok || !all_sorted {
        std::process::exit(1);
    }
}
