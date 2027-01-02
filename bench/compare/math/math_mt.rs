use std::env;
use std::sync::atomic::{AtomicI64, Ordering};
use std::thread;

const FIB_SEQ_CUTOFF: i64 = 25;
const GCD_CHUNK: i64 = 1;

fn is_prime(n: i64) -> i64 {
    if n < 2 { return 0; }
    if n == 2 { return 1; }
    if n % 2 == 0 { return 0; }
    let mut d: i64 = 3;
    while d * d <= n {
        if n % d == 0 { return 0; }
        d += 2;
    }
    1
}

fn parallel_sum<F>(start: i64, end_incl: i64, chunk: i64, f: F) -> i64
where
    F: Fn(i64, i64) -> i64 + Sync,
{
    let nthreads = thread::available_parallelism().map(|n| n.get()).unwrap_or(1);
    let next = AtomicI64::new(start);
    let total = AtomicI64::new(0);
    thread::scope(|s| {
        for _ in 0..nthreads {
            s.spawn(|| {
                let mut local = 0i64;
                loop {
                    let lo = next.fetch_add(chunk, Ordering::Relaxed);
                    if lo > end_incl { break; }
                    let hi = (lo + chunk - 1).min(end_incl);
                    local += f(lo, hi);
                }
                total.fetch_add(local, Ordering::Relaxed);
            });
        }
    });
    total.into_inner()
}

fn bench_primes(limit: i64) -> i64 {
    parallel_sum(2, limit, 1024, |lo, hi| {
        let mut sum = 0i64;
        for x in lo..=hi {
            sum += is_prime(x);
        }
        sum
    })
}

fn fib_seq(n: i64) -> i64 {
    if n <= 1 { return n; }
    fib_seq(n - 1) + fib_seq(n - 2)
}

fn fib_par(n: i64) -> i64 {
    if n <= FIB_SEQ_CUTOFF { return fib_seq(n); }
    thread::scope(|s| {
        let left = s.spawn(|| fib_par(n - 1));
        let right = fib_par(n - 2);
        left.join().unwrap() + right
    })
}

fn collatz_steps(start: i64) -> i64 {
    let mut n = start;
    let mut steps: i64 = 0;
    while n > 1 {
        if n % 2 == 0 { n /= 2; } else { n = 3 * n + 1; }
        steps += 1;
    }
    steps
}

fn bench_collatz(limit: i64) -> i64 {
    parallel_sum(1, limit, 1024, |lo, hi| {
        let mut sum = 0i64;
        for i in lo..=hi {
            sum += collatz_steps(i);
        }
        sum
    })
}

fn gcd(mut a: i64, mut b: i64) -> i64 {
    while b != 0 {
        let t = a % b;
        a = b;
        b = t;
    }
    a
}

fn bench_gcd(n: i64) -> i64 {
    parallel_sum(1, n, GCD_CHUNK, |lo, hi| {
        let mut sum = 0i64;
        for i in lo..=hi {
            for j in 1..=n {
                sum += gcd(i, j);
            }
        }
        sum
    })
}

fn mod_pow(base_in: i64, exp_in: i64, mod_val: i64) -> i64 {
    let mut result: i64 = 1;
    let mut base = base_in % mod_val;
    let mut exp = exp_in;
    while exp > 0 {
        if exp % 2 == 1 { result = (result * base) % mod_val; }
        base = (base * base) % mod_val;
        exp /= 2;
    }
    result
}

fn bench_mod_pow(count: i64) -> i64 {
    let mod_val: i64 = 1_000_000_007;
    parallel_sum(1, count, 2048, |lo, hi| {
        let mut sum = 0i64;
        for i in lo..=hi {
            sum = (sum + mod_pow(i + 2, i + 10, mod_val)) % mod_val;
        }
        sum
    }) % mod_val
}

fn parse_arg(args: &[String], idx: usize, fallback: i64) -> i64 {
    args.get(idx).and_then(|s| s.parse::<i64>().ok()).unwrap_or(fallback)
}

fn main() {
    let args: Vec<String> = env::args().collect();
    let primes_limit = parse_arg(&args, 1, 200_000);
    let fib_n = parse_arg(&args, 2, 34);
    let collatz_limit = parse_arg(&args, 3, 200_000);
    let gcd_n = parse_arg(&args, 4, 600);
    let mod_pow_count = parse_arg(&args, 5, 300_000);

    let r1 = bench_primes(primes_limit);
    let r2 = fib_par(fib_n);
    let r3 = bench_collatz(collatz_limit);
    let r4 = bench_gcd(gcd_n);
    let r5 = bench_mod_pow(mod_pow_count);

    println!("primes({}): {}", primes_limit, r1);
    println!("fib({}): {}", fib_n, r2);
    println!("collatz({}): {}", collatz_limit, r3);
    println!("gcd_sum({}): {}", gcd_n, r4);
    println!("mod_pow({}): {}", mod_pow_count, r5);
    println!("checksum: {}", r1 + r2 + r3 + r4 + r5);
}
