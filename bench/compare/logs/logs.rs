fn main() {
    let log = std::fs::read("requests.csv").unwrap();
    let (mut requests, mut errors, mut bytes, mut field) = (0i64, 0i64, 0i64, 0i64);
    for &c in &log {
        match c {
            b',' => {
                if field >= 500 { errors += 1; }
                field = 0;
            }
            b'\n' => {
                requests += 1;
                bytes += field;
                field = 0;
            }
            _ => field = field * 10 + i64::from(c) - 48,
        }
    }
    println!("{requests}\n{errors}\n{bytes}");
}
