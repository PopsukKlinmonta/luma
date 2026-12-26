use std::env;
use std::io::{Read, Write};
use std::net::TcpListener;

const RESP: &[u8] =
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello Luma\n";

fn main() {
    let port = env::args().nth(1).unwrap_or_else(|| "18953".to_string());
    let listener = TcpListener::bind(format!("127.0.0.1:{}", port)).expect("bind failed");
    let workers = env::args().nth(2).map_or(1, |s| s.parse::<usize>().unwrap());
    assert!((1..=128).contains(&workers));
    for _ in 1..workers {
        let shared = listener.try_clone().unwrap();
        std::thread::spawn(move || serve(shared));
    }
    serve(listener);
}

fn serve(listener: TcpListener) {
    let mut buf = [0u8; 1024];
    for stream in listener.incoming() {
        if let Ok(mut s) = stream {
            let _ = s.set_nodelay(true);
            let _ = s.read(&mut buf);
            let _ = s.write_all(RESP);
        }
    }
}
