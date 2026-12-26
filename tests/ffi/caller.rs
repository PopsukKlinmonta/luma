use std::ffi::CStr;
use std::os::raw::c_char;

#[link(name = "bridge")]
extern "C" {
    fn norm(x: f64, y: f64) -> f64;
    fn magnitude(x: f32) -> f32;
    fn upper(s: *const c_char) -> *const c_char;
}

fn main() {
    // The input is NUL-terminated. The library owns the returned strings.
    unsafe {
        assert_eq!(norm(3.0, 4.0), 5.0);
        assert_eq!(magnitude(-1.25), 1.25);
        let saved = CStr::from_ptr(upper(b"hello\0".as_ptr().cast()));
        for _ in 0..96000 {
            let temp = CStr::from_ptr(upper(b"another\0".as_ptr().cast()));
            assert_eq!(temp.to_bytes(), b"ANOTHER");
        }
        assert_eq!(saved.to_bytes(), b"HELLO");
    }
}
