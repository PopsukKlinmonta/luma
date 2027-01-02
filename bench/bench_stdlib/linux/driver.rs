// Rust owns the timed loops. The same native OpenSSL and zlib bindings serve both drivers.
use std::ffi::{c_char, CStr};
use std::hint::black_box;
use std::path::Path;
use std::time::Instant;

extern "C" {
    fn init_standard();
    fn sha256(i: u32);
    fn md5(i: u32);
    fn hmac_sha(i: u32);
    fn hash_result() -> *const c_char;
    fn b64_enc() -> u64;
    fn b64_dec() -> u64;
    fn b64_enc_chk() -> u64;
    fn b64_dec_chk() -> u64;
    fn check_encoding();
    fn hex_ed() -> u64;
    fn hex_enc_chk() -> u64;
    fn hex_dec_chk() -> u64;
    fn check_hex();
    fn init_production();
    fn gz_enc(i: u32);
    fn gz_dec(i: u32);
    fn gz_text_enc(i: u32);
    fn gz_text_dec(i: u32);
    fn gz_rand_enc(i: u32);
    fn gz_rand_dec(i: u32);
    fn crc_sum() -> u64;
    fn aes_gcm(i: u32);
    fn chacha(i: u32);
    fn save_cipher(name: *const c_char);
    fn x25519(i: u32);
    fn sha384(i: u32);
    fn finish_production();
}

fn measure(name: &str, count: u32, op: unsafe extern "C" fn(u32), hash: bool) {
    let start = Instant::now();
    for i in 0..count {
        unsafe { op(i) };
    }
    let elapsed = start.elapsed().as_nanos();
    let output = if hash {
        unsafe { CStr::from_ptr(hash_result()) }.to_str().unwrap()
    } else {
        ""
    };
    println!("{name} {elapsed} {output}");
}

fn sum(name: &str, count: u32, op: unsafe extern "C" fn() -> u64) {
    let start = Instant::now();
    let total: u64 = (0..count).map(|_| unsafe { op() }).sum();
    println!("{} {} {}", name, start.elapsed().as_nanos(), total);
}

fn main() {
    if std::env::args().nth(1).as_deref() == Some("production") {
        unsafe { init_production() };
        measure("gz_enc", 128, gz_enc, false);
        measure("gz_dec", 128, gz_dec, false);
        measure("gz_text_enc", 128, gz_text_enc, false);
        measure("gz_text_dec", 128, gz_text_dec, false);
        measure("gz_rand_enc", 128, gz_rand_enc, false);
        measure("gz_rand_dec", 128, gz_rand_dec, false);
        sum("crc32", 4096, crc_sum);
        measure("aes_gcm", 1024, aes_gcm, false);
        unsafe { save_cipher(c"aes_gcm".as_ptr()) };
        measure("chacha", 512, chacha, false);
        unsafe { save_cipher(c"chacha".as_ptr()) };
        measure("x25519", 1000, x25519, false);
        measure("sha384", 512, sha384, true);
        unsafe { finish_production() };
        return;
    }

    unsafe { init_standard() };
    measure("sha256", 320, sha256, true);
    measure("md5", 320, md5, true);
    measure("hmac", 20000, hmac_sha, true);
    {
        let start = Instant::now();
        let total: u64 = (0..320).map(|_| unsafe { b64_enc() }).sum();
        let dt = start.elapsed().as_nanos();
        println!("b64_enc {} {} {}", dt, total, unsafe { b64_enc_chk() });
    }
    {
        let start = Instant::now();
        let total: u64 = (0..320).map(|_| unsafe { b64_dec() }).sum();
        let dt = start.elapsed().as_nanos();
        println!("b64_dec {} {} {}", dt, total, unsafe { b64_dec_chk() });
    }
    unsafe { check_encoding() };
    {
        let start = Instant::now();
        let total: u64 = (0..240).map(|_| unsafe { hex_ed() }).sum();
        let dt = start.elapsed().as_nanos();
        println!("hex_ed {} {} {}:{}", dt, total, unsafe { hex_enc_chk() }, unsafe { hex_dec_chk() });
    }
    unsafe { check_hex() };

    let mut state = 123456789_u64;
    let mut result = 0;
    let start = Instant::now();
    for _ in 0..1_250_000 {
        for _ in 0..4 {
            state = state.wrapping_add(0xa0761d6478bd642f);
            let p = state as u128 * (state ^ 0xe7037ed1a0b428db) as u128;
            result ^= p as u64 ^ (p >> 64) as u64;
        }
    }
    println!("rand {} {}", start.elapsed().as_nanos(), result);
    let start = Instant::now();
    let mut prev = start;
    let mut ok = 0;
    for _ in 0..2_000_000 {
        let cur = Instant::now();
        ok += (cur >= prev) as usize;
        prev = cur;
    }
    println!("time {} {}", start.elapsed().as_nanos(), ok);
    let mut path = String::with_capacity(128);
    let mut total = 0;
    let start = Instant::now();
    for _ in 0..200_000 {
        path.clear();
        path.push_str(black_box("/usr/local/share/").trim_end_matches('/'));
        path.push('/');
        path.push_str(black_box("luma/compiler/main.lm"));
        let p = Path::new(&path);
        total += path.len() + p.file_name().unwrap().len()
            + p.parent().unwrap().as_os_str().len() + p.extension().unwrap().len() + 1;
    }
    println!("path {} {}", start.elapsed().as_nanos(), total);
}
