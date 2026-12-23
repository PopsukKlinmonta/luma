fn sieve_round(comp: &mut [u8], limit: usize) -> i64 {
    for x in comp.iter_mut().take(limit + 1) {
        *x = 0;
    }
    let mut p: usize = 2;
    while p * p <= limit {
        if comp[p] == 0 {
            let mut m = p * p;
            while m <= limit {
                comp[m] = 1;
                m += p;
            }
        }
        p += 1;
    }
    let mut count: i64 = 0;
    for i in 2..=limit {
        if comp[i] == 0 {
            count += 1;
        }
    }
    count
}

fn bench_sieve(rounds: i64) -> i64 {
    let mut comp = [0u8; 60001];
    let mut total: i64 = 0;
    for _ in 0..rounds {
        total += sieve_round(&mut comp, 60000);
    }
    total
}

fn bsearch(xs: &[i64], target: i64) -> i64 {
    let mut lo: i64 = 0;
    let mut hi: i64 = xs.len() as i64 - 1;
    while lo <= hi {
        let mid = lo + (hi - lo) / 2;
        let v = xs[mid as usize];
        if v == target {
            return mid;
        }
        if v < target {
            lo = mid + 1;
        } else {
            hi = mid - 1;
        }
    }
    -1
}

fn bench_bsearch(queries: i64) -> i64 {
    let mut sorted = [0i64; 16384];
    for i in 0..16384 {
        sorted[i] = (i as i64) * 3 + 7;
    }
    let mut seed: i64 = 987654321;
    let mut sum_idx: i64 = 0;
    for _ in 0..queries {
        seed = seed.wrapping_mul(1103515245).wrapping_add(12345) & 0x7FFFFFFF;
        let target = seed % 50000;
        let idx = bsearch(&sorted, target);
        if idx >= 0 {
            sum_idx += idx;
        }
    }
    sum_idx
}

fn bench_splitmix(iters: i64) -> i64 {
    let mut state: u64 = 0x123456789ABCDEF0;
    let mut acc: u64 = 0;
    for _ in 0..iters {
        state = state.wrapping_add(0x9E3779B97F4A7C15);
        let mut z = state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58476D1CE4E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D049BB133111EB);
        z ^= z >> 31;
        acc ^= z;
    }
    (acc & 0x7FFFFFFF) as i64
}

fn matmul_once(a: &[i64], b: &[i64], c: &mut [i64], n: usize) -> i64 {
    let total_cells = n * n;
    for idx in 0..total_cells {
        c[idx] = 0;
    }
    for i in 0..n {
        let row_off = i * n;
        for k in 0..n {
            let aik = a[row_off + k];
            let b_off = k * n;
            for j in 0..n {
                c[row_off + j] = c[row_off + j].wrapping_add(aik.wrapping_mul(b[b_off + j]));
            }
        }
    }
    let mut trace: i64 = 0;
    for i in 0..n {
        trace = trace.wrapping_add(c[i * n + i]);
    }
    trace
        .wrapping_add(c[0])
        .wrapping_add(c[total_cells - 1])
        & 0x7FFFFFFF
}

fn bench_matmul(rounds: usize) -> i64 {
    let n = 64usize;
    let mut a = [0i64; 4096];
    let mut b = [0i64; 4096];
    let mut c = [0i64; 4096];
    for i in 0..n {
        for j in 0..n {
            a[i * n + j] = (((i as i64) * 7 + (j as i64) * 13 + 5) % 97) - 48;
            b[i * n + j] = (((i as i64) * 11 + (j as i64) * 3 + 17) % 89) - 44;
        }
    }
    let mut total: i64 = 0;
    for r in 0..rounds {
        total = total.wrapping_add(matmul_once(&a, &b, &mut c, n)) & 0x7FFFFFFF;
        a[r] = a[r].wrapping_add(1);
    }
    total
}

fn main() {
    let r1 = bench_sieve(20);
    let r2 = bench_bsearch(400000);
    let r3 = bench_splitmix(4000000);
    let r4 = bench_matmul(6);
    let checksum = r1
        .wrapping_add(r2)
        .wrapping_add(r3)
        .wrapping_add(r4)
        & 0x7FFFFFFF;

    println!("sieve(20x60k): {}", r1);
    println!("bsearch(400k): {}", r2);
    println!("splitmix(4M): {}", r3);
    println!("matmul(6x64x64): {}", r4);
    println!("checksum: {}", checksum);
}
