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

fn bench_primes(limit: i64) -> i64 {
    let mut count: i64 = 0;
    for n in 2..=limit {
        if is_prime(n) == 1 { count += 1; }
    }
    count
}

fn fib(n: i64) -> i64 {
    if n <= 1 { return n; }
    fib(n - 1) + fib(n - 2)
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
    let mut total: i64 = 0;
    for i in 1..=limit {
        total += collatz_steps(i);
    }
    total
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
    let mut total: i64 = 0;
    for i in 1..=n {
        for j in 1..=n {
            total += gcd(i, j);
        }
    }
    total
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
    let mut total: i64 = 0;
    for i in 1..=count {
        total = (total + mod_pow(i + 2, i + 10, mod_val)) % mod_val;
    }
    total
}

fn main() {
    let r1 = bench_primes(200_000);
    let r2 = fib(34);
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
