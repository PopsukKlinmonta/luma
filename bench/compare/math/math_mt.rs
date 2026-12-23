use std::sync::atomic::{AtomicI64, Ordering};
use std::thread;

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

fn parallel_sum(start: i64, end_incl: i64, chunk: i64, f: fn(i64) -> i64) -> i64 {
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
                    for x in lo..=hi {
                        local += f(x);
                    }
                }
                total.fetch_add(local, Ordering::Relaxed);
            });
        }
    });
    total.into_inner()
}

fn bench_primes(limit: i64) -> i64 {
    parallel_sum(2, limit, 1024, is_prime)
}

fn fib_seq(n: i64) -> i64 {
    if n <= 1 { return n; }
    fib_seq(n - 1) + fib_seq(n - 2)
}

fn fib_par(n: i64, depth: u32) -> i64 {
    if n <= 22 || depth == 0 { return fib_seq(n); }
    thread::scope(|s| {
        let left = s.spawn(|| fib_par(n - 1, depth - 1));
        let right = fib_par(n - 2, depth - 1);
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
    parallel_sum(1, limit, 1024, collatz_steps)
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
    let nthreads = thread::available_parallelism().map(|v| v.get()).unwrap_or(1);
    let next = AtomicI64::new(1);
    let total = AtomicI64::new(0);
    thread::scope(|s| {
        for _ in 0..nthreads {
            s.spawn(|| {
                let mut local = 0i64;
                loop {
                    let i = next.fetch_add(1, Ordering::Relaxed);
                    if i > n { break; }
                    for j in 1..=n {
                        local += gcd(i, j);
                    }
                }
                total.fetch_add(local, Ordering::Relaxed);
            });
        }
    });
    total.into_inner()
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
    let nthreads = thread::available_parallelism().map(|v| v.get()).unwrap_or(1);
    let next = AtomicI64::new(1);
    let total = AtomicI64::new(0);
    thread::scope(|s| {
        for _ in 0..nthreads {
            s.spawn(|| {
                let mut local = 0i64;
                loop {
                    let lo = next.fetch_add(2048, Ordering::Relaxed);
                    if lo > count { break; }
                    let hi = (lo + 2047).min(count);
                    for i in lo..=hi {
                        local = (local + mod_pow(i + 2, i + 10, mod_val)) % mod_val;
                    }
                }
                total.fetch_add(local, Ordering::Relaxed);
            });
        }
    });
    total.into_inner() % mod_val
}

fn main() {
    let r1 = bench_primes(200_000);
    let r2 = fib_par(34, 5);
    let r3 = bench_collatz(200_000);
    let r4 = bench_gcd(600);
    let r5 = bench_mod_pow(300_000);

    println!("primes(200000): {}", r1);
    println!("fib(34): {}", r2);
    println!("collatz(200000): {}", r3);
    println!("gcd_sum(600): {}", r4);
    println!("mod_pow(300000): {}", r5);
    println!("checksum: {}", r1 + r2 + r3 + r4 + r5);
}
