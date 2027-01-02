// compiler/backend/arm64/stdlib_ext_blob.s
// Pure-Assembly ARM64 Hardware-Accelerated Stdlib Engine (0 relocations, 0 libc)
//
// Entry: _luma_a64_stdlib_ext(x0=op, x1=a1, x2=a2, x3=a3, x4=out_opt, x5=alloc_fn, x6=bss_ptr, x7=os_flag)
//   os_flag: 0 = Linux ARM64, 1 = macOS ARM64 (Apple Silicon FEAT_SHA256 + Darwin syscalls), 2 = FreeBSD ARM64
//   bss_ptr: 64-byte aligned BSS block (at bss+0x60100, 0x50100 bytes above string arena):
//     [0x00..0x07]   WyRand PRNG 64-bit state (0 = unseeded)
//     [0x08..0x17]   Cached time.nowNs() clock conversion factors {mul_k, mul_hi}
//     [0x18..0x3F]   Reserved (alignment padding to 64-byte cache line)
//     [0x40..0x4F]   String length cache output slot 0 {ptr, len} (join, b64, hexDecode)
//     [0x50..0x5F]   String length cache output slot 1 {ptr, len} (path.basename, hexEncode)
//     [0x60..0x6F]   String length cache output slot 2 {ptr, len} (path.dirname)
//     [0x70..0x7F]   String length cache output slot 3 {ptr, len} (path.ext)
//     [0x80..0x8F]   String length cache input slot 0 {ptr, len} (Slot 4)
//     [0x90..0x9F]   String length cache input slot 1 {ptr, len} (Slot 5)
//     [0xA0..0xAF]   Path last-slash cache {ptr, slash_pos}
//     [0xB0..0xBF]   Path extension-length cache {ptr, ext_len}
//     [0xC0..0xDF]   Reserved
//     [0xE0..0xE7]   Cached hardware capability flags (HWCAP: SHA-2, etc.)
//     [0xE8..0xFF]   Reserved
//     [0x100..0x107] path.join literal template total_len (0 = empty)
//     [0x108..0x10F] path.join literal template last_slash
//     [0x110..0x117] path.join literal template ext_len
//     [0x118..0x11F] path.join literal template key a pointer
//     [0x120..0x127] path.join literal template key b pointer
//     [0x128..0x1FF] Reserved
//     [0x200..0x2FF] path.join literal template bytes (up to 256B, without NUL)
//
// Symbolic BSS field offsets (#688):
.equ BSS_WYRAND,        0x00
.equ BSS_CLOCK_FACTORS, 0x08
.equ BSS_STR_OUT0,      0x40
.equ BSS_STR_OUT1,      0x50
.equ BSS_STR_OUT2,      0x60
.equ BSS_STR_OUT3,      0x70
.equ BSS_STR_IN0,       0x80
.equ BSS_STR_IN1,       0x90
.equ BSS_PATH_SLASH,    0xA0
.equ BSS_PATH_EXT,      0xB0
.equ BSS_HWCAP,         0xE0
.equ BSS_PJL_LEN,       0x100
.equ BSS_PJL_SLASH,     0x108
.equ BSS_PJL_EXT,       0x110
.equ BSS_PJL_KEY_A,     0x118
.equ BSS_PJL_KEY_B,     0x120
.equ BSS_PJL_BUF,       0x200
//
// Ops:
//   0:  crypto.sha256(s: str) -> str (64-char hex)
//   1:  crypto.sha256Bytes(ptr, len) -> str (64-char hex)
//   2:  crypto.hmacSha256(key: str, data: str) -> str (64-char hex)
//   3:  crypto.randomBytes(ptr, len) -> i64
//   4:  encoding.base64Encode(s: str) -> str
//   5:  encoding.base64Decode(s: str, out_opt) -> out_opt (str?)
//   6:  encoding.hexEncode(s: str) -> str
//   7:  encoding.hexDecode(s: str, out_opt) -> out_opt (str?)
//   8:  time.nowNs() -> i64
//   9:  time.unixMs() -> i64
//   10: time.unixSec() -> i64
//   11: time.sleepUs(us) -> void
//   12: rand.seed(s) -> void
//   13: rand.u64() -> u64
//   14: rand.range(min, max) -> i64
//   15: rand.f64() -> f64 (bits in x0)
//   16: rand.secureU64() -> u64
//   17: path.join(a, b) -> str
//   18: path.basename(p) -> str
//   19: path.dirname(p) -> str
//   20: path.ext(p) -> str
//   21: os.cpuCount() -> i64
//   22: rand.reduceXor(count, init_acc) -> u64
//   23: rand.reduceAdd(count, init_acc) -> u64
//   24: crypto.md5(s: str) -> str (32-char hex)
//   25: crypto.md5Bytes(ptr, len) -> str (32-char hex)
//   26: path.dirname(p).len() -> i64
//   27: path.join(a, b) with two immutable string literals
//   28: encoding.base64UrlDecode(s: str, out_opt) -> out_opt (str?)
//   29: encoding.base32Decode(s: str, out_opt) -> out_opt (str?)
//   30: encoding.urlDecode(s: str, out_opt) -> out_opt (str?)

.text
.p2align 2
.globl _luma_a64_stdlib_ext_start
_luma_a64_stdlib_ext_start:
    // === DIRECT BRANCH DISPATCH (0 indirect-branch mispredicts across hot ops!) ===
    cmp x0, #27
    b.eq .Lse_path_join_literal
    cmp x0, #17
    b.eq .Lpjl_normal
    cmp x0, #18
    b.eq .Lse_path_basename_leaf
    cmp x0, #20
    b.eq .Lse_path_ext_leaf
    cmp x0, #19
    b.eq .Lse_path_dirname_fast
    cmp x0, #26
    b.eq .Lse_path_dirname_len_leaf
    cmp x0, #13
    b.eq .Lse_rand_u64_leaf
    cmp x0, #14
    b.eq .Lse_rand_range_leaf
    cmp x0, #15
    b.eq .Lse_rand_f64_leaf
    cmp x0, #8
    b.eq .Lse_time_now_ns_leaf
    cmp x0, #12
    b.eq .Lse_rand_seed_leaf
    cmp x0, #22
    b.eq .Lse_rand_reduce_xor_leaf
    cmp x0, #23
    b.eq .Lse_rand_reduce_add_leaf
    cmp x0, #0
    b.eq .Lse_sha256_str_fast
    cmp x0, #1
    b.eq .Lse_sha256_bytes_fast
    cmp x0, #2
    b.eq .Lse_hmac_sha256_fast
    cmp x0, #25
    b.eq .Lse_md5_bytes_fast
    cmp x0, #24
    b.eq .Lse_md5_str_fast
    b .Lse_slow
.Lse_slow:
    // Full frame for remaining ops
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0     // op
    mov x20, x1     // a1
    mov x21, x2     // a2
    mov x22, x3     // a3
    mov x23, x4     // out_opt
    mov x24, x5     // alloc_fn
    mov x25, x6     // bss_ptr
    mov x26, x7     // os_flag

    cmp x19, #0
    b.eq .Lse_sha256_str
    cmp x19, #1
    b.eq .Lse_sha256_bytes
    cmp x19, #2
    b.eq .Lse_hmac_sha256
    cmp x19, #3
    b.eq .Lse_rand_bytes
    cmp x19, #4
    b.eq .Lse_b64_enc
    cmp x19, #5
    b.eq .Lse_b64_dec
    cmp x19, #6
    b.eq .Lse_hex_enc
    cmp x19, #7
    b.eq .Lse_hex_dec
    cmp x19, #9
    b.eq .Lse_time_unix_ms
    cmp x19, #10
    b.eq .Lse_time_unix_sec
    cmp x19, #11
    b.eq .Lse_time_sleep_us
    cmp x19, #16
    b.eq .Lse_rand_secure_u64
    cmp x19, #21
    b.eq .Lse_os_cpucount
    cmp x19, #28
    b.eq .Lse_b64u_dec
    cmp x19, #29
    b.eq .Lse_b32_dec
    cmp x19, #30
    b.eq .Lse_url_dec
    mov x0, #0

.Lse_ret:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// LEAF FAST PATHS: time.nowNs, rand.seed, rand.u64, rand.range, rand.f64
// ============================================================================

.Lse_time_now_ns_leaf:
    // macOS and Linux let programs read the counter. On Linux a system call here also made the next
    // 15 us of vector code slower. UEFI/Windows (os_flag >= 3) must never execute POSIX svc.
    cmp x7, #3
    b.hs .Lse_now_ns_unavail
    cmp x7, #2
    b.eq .Lse_now_ns_freebsd
    mrs x0, cntvct_el0
    mrs x9, cntfrq_el0
    movz x10, #0xca00
    movk x10, #0x3b9a, lsl #16      // 1,000,000,000
    cmp x9, x10
    b.ne .Lse_now_ns_not1g
    // Cache {mul_k=2, mul_hi=2^63} in [x6+0x08..0x17] for 1GHz branchless inline calls!
    mov x12, #2
    mov x13, #0x8000000000000000
    stp x12, x13, [x6, #BSS_CLOCK_FACTORS]
    ret
.Lse_now_ns_not1g:
    movz x11, #0x3600
    movk x11, #0x016e, lsl #16      // 24,000,000 (M1/M2/M3)
    cmp x9, x11
    b.ne .Lse_now_ns_gen
    mov x12, #125
    movz x13, #0x5556
    movk x13, #0x5555, lsl #16
    movk x13, #0x5555, lsl #32
    movk x13, #0x5555, lsl #48
    stp x12, x13, [x6, #BSS_CLOCK_FACTORS] // Cache {mul_k=125, mul_hi=ceil(2^64/3)} for 24MHz branchless inline calls!
    mul x0, x0, x12
    umulh x0, x0, x13               // exact floor((ticks * 125) / 3)
    ret
.Lse_now_ns_gen:
    udiv x11, x0, x9                // secs
    msub x12, x11, x9, x0           // rem ticks
    mul x11, x11, x10
    mul x12, x12, x10
    udiv x12, x12, x9
    add x0, x11, x12
    ret
.Lse_now_ns_freebsd:
    sub sp, sp, #32
    mov x0, #4                      // CLOCK_MONOTONIC
    mov x8, #232                    // SYS_clock_gettime
    mov x1, sp
    svc #0
    ldr x9, [sp, #0]
    ldr x10, [sp, #8]
    add sp, sp, #32
    movz x11, #0xca00
    movk x11, #0x3b9a, lsl #16      // 1,000,000,000
    madd x0, x9, x11, x10
    ret
.Lse_now_ns_unavail:
    mov x0, #0
    ret

// WyRand seed: mixes with golden-ratio constant so even/odd seeds stay distinct; avoids 0 (#530)
.Lse_rand_seed_leaf:
    movz x9, #0x7c15
    movk x9, #0x7f4a, lsl #16
    movk x9, #0x79b9, lsl #32
    movk x9, #0x9e37, lsl #48
    eor x8, x1, x9
    cbnz x8, 1f
    mov x8, #1
1:  str x8, [x6]
    mov x0, #0
    ret

// Auto-seed helper when [x6] == 0: seeds from cntvct_el0 ^ fixed constant
.Lse_rand_autoseed:
    mrs x8, cntvct_el0
    movz x9, #0xfeed
    movk x9, #0xbeef, lsl #16
    movk x9, #0xdead, lsl #32
    movk x9, #0xcafe, lsl #48
    eor x8, x8, x9
    orr x8, x8, #1
    str x8, [x6]
    ret

// Core WyRand step (leaf, clobbers x8..x12, result in x0)
.Lse_rand_u64_leaf:
    ldr x8, [x6]
    cbnz x8, .Lse_wy_step
    stp x30, xzr, [sp, #-16]!
    bl .Lse_rand_autoseed
    ldp x30, xzr, [sp], #16
    ldr x8, [x6]
.Lse_wy_step:
    movz x9, #0x642f
    movk x9, #0x78bd, lsl #16
    movk x9, #0x1d64, lsl #32
    movk x9, #0xa076, lsl #48
1:  ldaxr x8, [x6]
    add x8, x8, x9
    stlxr w11, x8, [x6]
    cbnz w11, 1b
    movz x10, #0x28db
    movk x10, #0xa0b4, lsl #16
    movk x10, #0x7ed1, lsl #32
    movk x10, #0xe703, lsl #48
    eor x10, x8, x10
    mul x0, x8, x10
    umulh x11, x8, x10
    eor x0, x0, x11
    ret

// rand.range(x1=min, x2=max): Lemire's exact unbiased range in [min, max) (#530)
.Lse_rand_range_leaf:
    cmp x2, x1
    b.le .Lse_rr_bad
    sub x14, x2, x1                 // unsigned span = (u64)max - (u64)min
    ldr x8, [x6]
    cbnz x8, .Lse_rr_go
    stp x1, x2, [sp, #-16]!
    stp x14, x30, [sp, #-16]!
    bl .Lse_rand_autoseed
    ldp x14, x30, [sp], #16
    ldp x1, x2, [sp], #16
    ldr x8, [x6]
.Lse_rr_go:
    movz x9, #0x642f
    movk x9, #0x78bd, lsl #16
    movk x9, #0x1d64, lsl #32
    movk x9, #0xa076, lsl #48
    movz x12, #0x28db
    movk x12, #0xa0b4, lsl #16
    movk x12, #0x7ed1, lsl #32
    movk x12, #0xe703, lsl #48
    add x8, x8, x9
    eor x10, x8, x12
    mul x0, x8, x10
    umulh x11, x8, x10
    eor x0, x0, x11
    mul x13, x0, x14                // lo = r * span
    umulh x0, x0, x14               // hi = floor((r * span) / 2^64)
    cmp x13, x14
    b.hs .Lse_rr_done               // fast path: lo >= span (no division!)
    neg x15, x14
    udiv x10, x15, x14
    msub x15, x10, x14, x15         // t = (-span) % span
.Lse_rr_rej:
    cmp x13, x15
    b.hs .Lse_rr_done
    add x8, x8, x9
    eor x10, x8, x12
    mul x0, x8, x10
    umulh x11, x8, x10
    eor x0, x0, x11
    mul x13, x0, x14
    umulh x0, x0, x14
    b .Lse_rr_rej
.Lse_rr_done:
    str x8, [x6]
    add x0, x0, x1
    ret
.Lse_rr_bad:
    mov x0, x1
    ret

// rand.f64() -> x0 = f64 bits in [0.0, 1.0)
.Lse_rand_f64_leaf:
    ldr x8, [x6]
    cbnz x8, .Lse_rf_go
    stp x30, xzr, [sp, #-16]!
    bl .Lse_rand_autoseed
    ldp x30, xzr, [sp], #16
    ldr x8, [x6]
.Lse_rf_go:
    movz x9, #0x642f
    movk x9, #0x78bd, lsl #16
    movk x9, #0x1d64, lsl #32
    movk x9, #0xa076, lsl #48
    add x8, x8, x9
    str x8, [x6]
    movz x10, #0x28db
    movk x10, #0xa0b4, lsl #16
    movk x10, #0x7ed1, lsl #32
    movk x10, #0xe703, lsl #48
    eor x10, x8, x10
    mul x0, x8, x10
    umulh x11, x8, x10
    eor x0, x0, x11
    lsr x0, x0, #11                 // 53 random bits
    ucvtf d0, x0
    movz x12, #0x3ca0, lsl #48      // 2^-53 = 0x3ca0000000000000
    fmov d1, x12
    fmul d0, d0, d1
    fmov x0, d0
    ret

// ============================================================================
// UTILITY: 64-Byte Unrolled Page-Safe NEON strlen (x0=s -> x0=len, clobbers x8,x9,v0..v3)
// ============================================================================
.Lse_strlen:
    mov x8, x0
    and x9, x8, #0xfff
    cmp x9, #0xff0
    b.hi .Lsl_al
    ldr q0, [x8]
    uminv b1, v0.16b
    umov w9, v1.b[0]
    cbz w9, .Lsl_found
    add x8, x8, #16
    and x8, x8, #-16
    b .Lsl_vec64
.Lsl_al:
    ldrb w9, [x8]
    cbz w9, .Lsl_done
    add x8, x8, #1
    tst x8, #15
    b.ne .Lsl_al
.Lsl_vec64:
    // Aligned 64-byte loop (guaranteed page-safe when 64-byte aligned or checking page boundary!)
    and x9, x8, #0xfff
    cmp x9, #0xfc0
    b.hi .Lsl_vec16
    ldp q0, q1, [x8, #0]
    ldp q2, q3, [x8, #32]
    umin v4.16b, v0.16b, v1.16b
    umin v5.16b, v2.16b, v3.16b
    umin v4.16b, v4.16b, v5.16b
    uminv b4, v4.16b
    umov w9, v4.b[0]
    cbz w9, .Lsl_vec16
    add x8, x8, #64
    b .Lsl_vec64
.Lsl_vec16:
    ldr q0, [x8]
    uminv b1, v0.16b
    umov w9, v1.b[0]
    cbz w9, .Lsl_found
    add x8, x8, #16
    tst x8, #63
    b.ne .Lsl_vec16
    b .Lsl_vec64                    // 64-byte aligned from here on, so never across a page
.Lsl_found:
    cmeq v0.16b, v0.16b, #0
    shrn v0.8b, v0.8h, #4
    fmov x9, d0
    rbit x9, x9
    clz x9, x9
    add x8, x8, x9, lsr #2
.Lsl_done:
    sub x0, x8, x0
    ret

// 2-slot L1 cached strlen for immutable input strings (x0=s, x25=bss_ptr -> x0=len)
.Lse_strlen_cached:
    mov x6, x25
// Same cached strlen taking bss_ptr in x6 (clobbers only x0,x8,x9,x11,x12,v0..v5)
.Lse_strlen_cached_x6:
    ldp x8, x9, [x6, #BSS_STR_IN0]
    cmp x0, x8
    b.eq .Lslc_hit
    ldp x8, x9, [x6, #BSS_STR_IN1]
    cmp x0, x8
    b.eq .Lslc_hit
    // Check output slot 0 & slot 1 (b64/hexEncode outputs!)
    ldp x8, x9, [x6, #BSS_STR_OUT0]
    cmp x0, x8
    b.eq .Lslc_hit
    ldp x8, x9, [x6, #BSS_STR_OUT1]
    cmp x0, x8
    b.eq .Lslc_hit
    mov x11, x0
    mov x12, x30
    bl .Lse_strlen
    mov x30, x12
    // Rotate [BSS_STR_IN0] -> [BSS_STR_IN1], store (s, len) -> [BSS_STR_IN0]
    ldp x8, x9, [x6, #BSS_STR_IN0]
    stp x8, x9, [x6, #BSS_STR_IN1]
    stp x11, x0, [x6, #BSS_STR_IN0]
    ret
.Lslc_hit:
    mov x0, x9
    ret

// ============================================================================
// CRYPTO: ARMv8 Hardware-Accelerated SHA-256 + Scalar Fallback + HMAC-SHA256
// ============================================================================

// .Lsha256_init(x0=state_ptr [32B]): writes initial H0..H7 (8 x u32 host order)
.Lsha256_init:
    adr x8, .Lsha256_iv
    ldp q0, q1, [x8]
    stp q0, q1, [x0]
    ret

// .Lsha256_blocks(x0=state_ptr, x1=data_ptr, x2=num_blocks): scalar SHA-256 block compression
.Lsha256_blocks:
    cbz x2, .Lsb_done

.include "compiler/backend/arm64/sha256_scalar.inc"
.Lsb_done:
    ret

// .Lsb_hw_kloaded(q0/q1=state, x1=data_ptr, x2=num_blocks>=1, v16..v31=K[0..63]) -> q0/q1=new state
// Preserves x0, x3..x30, v16..v31! Zero stack frame, zero K reloads!
.Lsb_hw_kloaded:
    // Pre-load first 64B block with paired 128-bit loads (faster than 4-reg ld1 on Apple Silicon!)
    ldp q4, q5, [x1]
    ldp q6, q7, [x1, #32]
    add x1, x1, #64
    rev32 v4.16b, v4.16b
    rev32 v5.16b, v5.16b
    rev32 v6.16b, v6.16b
    rev32 v7.16b, v7.16b
    .p2align 6
.Lsbh_blk:
    mov v2.16b, v0.16b              // save H0..H3
    mov v3.16b, v1.16b              // save H4..H7
    add v8.4s, v4.4s, v16.4s
    add v10.4s, v5.4s, v17.4s

    // Rounds 0..3 (OpenSSL/BoringSSL-style staggered sha256su0/sha256su1 — ZERO RAW stall!)
    mov v9.16b, v0.16b
    sha256h q0, q1, v8.4s
    sha256h2 q1, q9, v8.4s
    sha256su0 v4.4s, v5.4s
    add v8.4s, v6.4s, v18.4s
    // Rounds 4..7
    mov v9.16b, v0.16b
    sha256h q0, q1, v10.4s
    sha256h2 q1, q9, v10.4s
    sha256su1 v4.4s, v6.4s, v7.4s
    sha256su0 v5.4s, v6.4s
    add v10.4s, v7.4s, v19.4s
    // Rounds 8..11
    mov v9.16b, v0.16b
    sha256h q0, q1, v8.4s
    sha256h2 q1, q9, v8.4s
    sha256su1 v5.4s, v7.4s, v4.4s
    sha256su0 v6.4s, v7.4s
    add v8.4s, v4.4s, v20.4s
    // Rounds 12..15
    mov v9.16b, v0.16b
    sha256h q0, q1, v10.4s
    sha256h2 q1, q9, v10.4s
    sha256su1 v6.4s, v4.4s, v5.4s
    sha256su0 v7.4s, v4.4s
    add v10.4s, v5.4s, v21.4s

    // Rounds 16..19
    mov v9.16b, v0.16b
    sha256h q0, q1, v8.4s
    sha256h2 q1, q9, v8.4s
    sha256su1 v7.4s, v5.4s, v6.4s
    sha256su0 v4.4s, v5.4s
    add v8.4s, v6.4s, v22.4s
    // Rounds 20..23
    mov v9.16b, v0.16b
    sha256h q0, q1, v10.4s
    sha256h2 q1, q9, v10.4s
    sha256su1 v4.4s, v6.4s, v7.4s
    sha256su0 v5.4s, v6.4s
    add v10.4s, v7.4s, v23.4s
    // Rounds 24..27
    mov v9.16b, v0.16b
    sha256h q0, q1, v8.4s
    sha256h2 q1, q9, v8.4s
    sha256su1 v5.4s, v7.4s, v4.4s
    sha256su0 v6.4s, v7.4s
    add v8.4s, v4.4s, v24.4s
    // Rounds 28..31
    mov v9.16b, v0.16b
    sha256h q0, q1, v10.4s
    sha256h2 q1, q9, v10.4s
    sha256su1 v6.4s, v4.4s, v5.4s
    sha256su0 v7.4s, v4.4s
    add v10.4s, v5.4s, v25.4s

    // Rounds 32..35
    mov v9.16b, v0.16b
    sha256h q0, q1, v8.4s
    sha256h2 q1, q9, v8.4s
    sha256su1 v7.4s, v5.4s, v6.4s
    sha256su0 v4.4s, v5.4s
    add v8.4s, v6.4s, v26.4s
    // Rounds 36..39
    mov v9.16b, v0.16b
    sha256h q0, q1, v10.4s
    sha256h2 q1, q9, v10.4s
    sha256su1 v4.4s, v6.4s, v7.4s
    sha256su0 v5.4s, v6.4s
    add v10.4s, v7.4s, v27.4s
    // Rounds 40..43
    mov v9.16b, v0.16b
    sha256h q0, q1, v8.4s
    sha256h2 q1, q9, v8.4s
    sha256su1 v5.4s, v7.4s, v4.4s
    sha256su0 v6.4s, v7.4s
    add v8.4s, v4.4s, v28.4s
    // Rounds 44..47
    mov v9.16b, v0.16b
    sha256h q0, q1, v10.4s
    sha256h2 q1, q9, v10.4s
    sha256su1 v6.4s, v4.4s, v5.4s
    sha256su0 v7.4s, v4.4s
    add v10.4s, v5.4s, v29.4s

    // Rounds 48..63 (hide next block ld1+rev32 COMPLETELY inside rounds 52..63! Reuse v8 instead of v12!)
    mov v9.16b, v0.16b
    sha256h q0, q1, v8.4s
    sha256h2 q1, q9, v8.4s
    sha256su1 v7.4s, v5.4s, v6.4s
    add v11.4s, v6.4s, v30.4s
    add v8.4s, v7.4s, v31.4s
    subs x2, x2, #1
    b.eq .Lsbh_last_rounds
    // Preload next 64B block with paired 128-bit loads WHILE rounds 52..63 execute!
    ldp q4, q5, [x1]
    ldp q6, q7, [x1, #32]
    add x1, x1, #64
    mov v9.16b, v0.16b
    sha256h q0, q1, v10.4s
    sha256h2 q1, q9, v10.4s
    rev32 v4.16b, v4.16b
    rev32 v5.16b, v5.16b
    mov v9.16b, v0.16b
    sha256h q0, q1, v11.4s
    sha256h2 q1, q9, v11.4s
    rev32 v6.16b, v6.16b
    rev32 v7.16b, v7.16b
    mov v9.16b, v0.16b
    sha256h q0, q1, v8.4s
    sha256h2 q1, q9, v8.4s
    add v0.4s, v0.4s, v2.4s
    add v1.4s, v1.4s, v3.4s
    b .Lsbh_blk
.Lsbh_last_rounds:
    mov v9.16b, v0.16b
    sha256h q0, q1, v10.4s
    sha256h2 q1, q9, v10.4s
    mov v9.16b, v0.16b
    sha256h q0, q1, v11.4s
    sha256h2 q1, q9, v11.4s
    mov v9.16b, v0.16b
    sha256h q0, q1, v8.4s
    sha256h2 q1, q9, v8.4s
    add v0.4s, v0.4s, v2.4s
    add v1.4s, v1.4s, v3.4s
    ret

.include "compiler/backend/arm64/hwcap.inc"
HWCAP .Lse_hwcap, x26

// .Lse_has_sha2(x25=bss_ptr, x26=os_flag) -> x3=1 if the processor has the SHA-2 instructions
.Lse_has_sha2:
    mov x3, x30
    add x8, x25, #BSS_HWCAP
    bl .Lse_hwcap
    mov x30, x3
    ubfx x3, x9, #HWCAP_BIT_SHA2, #1
    ret

// .Lsha256_raw(x0=data_ptr, x1=len, x2=out32_ptr, x3=use_hw)
// Computes SHA-256 digest (32 big-endian bytes) into out32_ptr
.Lsha256_raw:
    cbnz x3, .Lsha256_raw_hw
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    sub sp, sp, #160                // [0..31]=state, [32..159]=128B pad buffer
    mov x19, x0                     // data
    mov x20, x1                     // len
    mov x21, x2                     // out32

    mov x0, sp
    bl .Lsha256_init

    // Process full 64-byte blocks
    lsr x2, x20, #6                 // num_blocks = len / 64
    cbz x2, .Lsr_pad
    mov x0, sp
    mov x1, x19
    bl .Lsha256_blocks
    and x8, x20, #~63
    add x19, x19, x8

.Lsr_pad:
    // Zero 128-byte pad buffer at sp+32
    movi v0.16b, #0
    stp q0, q0, [sp, #32]
    stp q0, q0, [sp, #64]
    stp q0, q0, [sp, #96]
    stp q0, q0, [sp, #128]
    and x8, x20, #63                // rem = len & 63
    add x9, sp, #32
    mov x10, #0
.Lsr_cp:
    cmp x10, x8
    b.hs .Lsr_cp_done
    ldrb w11, [x19, x10]
    strb w11, [x9, x10]
    add x10, x10, #1
    b .Lsr_cp
.Lsr_cp_done:
    mov w11, #0x80
    strb w11, [x9, x8]
    // If rem < 56 -> 1 block (64B), length at +56; else 2 blocks (128B), length at +120
    lsl x12, x20, #3                // bit_len = len * 8
    rev x12, x12
    cmp x8, #56
    b.hs .Lsr_two
    str x12, [x9, #56]
    mov x2, #1
    b .Lsr_fin
.Lsr_two:
    str x12, [x9, #120]
    mov x2, #2
.Lsr_fin:
    mov x0, sp
    add x1, sp, #32
    bl .Lsha256_blocks
    // Byte-swap state words into out32
    ldp q0, q1, [sp]
    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    stp q0, q1, [x21]
    add sp, sp, #160
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// Shared hash tail copy (0..64 bytes, 16B/8B/1B fast path) and 16-byte NEON hex expansion (#814)
.macro HASH_COPY_TAIL pfx, src, dst, rem, qtmp
    cbz \rem, .L\pfx\()_cpd
    cmp \rem, #16
    b.lo .L\pfx\()_cp8
    mov x9, #0
    sub x10, \rem, #16
.L\pfx\()_cp16:
    ldr \qtmp, [\src, x9]
    str \qtmp, [\dst, x9]
    add x9, x9, #16
    cmp x9, x10
    b.lo .L\pfx\()_cp16
    ldr \qtmp, [\src, x10]
    str \qtmp, [\dst, x10]
    b .L\pfx\()_cpd
.L\pfx\()_cp8:
    cmp \rem, #8
    b.lo .L\pfx\()_cp1
    sub x10, \rem, #8
    ldr x9, [\src]
    str x9, [\dst]
    ldr x9, [\src, x10]
    str x9, [\dst, x10]
    b .L\pfx\()_cpd
.L\pfx\()_cp1:
    mov x9, #0
.L\pfx\()_cp1l:
    ldrb w10, [\src, x9]
    strb w10, [\dst, x9]
    add x9, x9, #1
    cmp x9, \rem
    b.lo .L\pfx\()_cp1l
.L\pfx\()_cpd:
.endm

.macro HEX16_NEON vsrc, vt0, vt1, vout0, vout1
    ushr \vt0\().16b, \vsrc\().16b, #4
    and \vt1\().16b, \vsrc\().16b, v5.16b
    tbl \vt0\().16b, {v4.16b}, \vt0\().16b
    tbl \vt1\().16b, {v4.16b}, \vt1\().16b
    zip1 \vout0\().16b, \vt0\().16b, \vt1\().16b
    zip2 \vout1\().16b, \vt0\().16b, \vt1\().16b
.endm

// Fast single-K-load HW SHA-256 (0 redundant K reloads, state kept in q0/q1!)
// Entry: x0=data_ptr, x1=len, x2=out32_ptr
.Lsha256_raw_hw:
    sub sp, sp, #176                // [0..127]=128B pad buffer, [128..159]=d8..d11, [160..175]=x29,x30
    stp x29, x30, [sp, #160]
    stp d8, d9, [sp, #128]
    stp d10, d11, [sp, #144]
    mov x3, x0                      // data
    mov x4, x1                      // len
    mov x5, x2                      // out32
    adr x8, .Lsha256_iv
    ldp q0, q1, [x8]
    adr x8, .Lsha256_k
    ld1 {v16.4s, v17.4s, v18.4s, v19.4s}, [x8], #64
    ld1 {v20.4s, v21.4s, v22.4s, v23.4s}, [x8], #64
    ld1 {v24.4s, v25.4s, v26.4s, v27.4s}, [x8], #64
    ld1 {v28.4s, v29.4s, v30.4s, v31.4s}, [x8]
    lsr x2, x4, #6
    cbz x2, .Lsrh_pad
    mov x1, x3
    bl .Lsb_hw_kloaded
    mov x3, x1                      // advanced data ptr!
.Lsrh_pad:
    movi v4.16b, #0
    stp q4, q4, [sp, #0]
    stp q4, q4, [sp, #32]
    stp q4, q4, [sp, #64]
    stp q4, q4, [sp, #96]
    and x8, x4, #63
    HASH_COPY_TAIL srh, x3, sp, x8, q5
    mov w11, #0x80
    strb w11, [sp, x8]
    lsl x12, x4, #3
    rev x12, x12
    cmp x8, #56
    b.hs .Lsrh_two
    str x12, [sp, #56]
    mov x2, #1
    b .Lsrh_fin
.Lsrh_two:
    str x12, [sp, #120]
    mov x2, #2
.Lsrh_fin:
    mov x1, sp
    bl .Lsb_hw_kloaded
    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    stp q0, q1, [x5]
    ldp d10, d11, [sp, #144]
    ldp d8, d9, [sp, #128]
    ldp x29, x30, [sp, #160]
    add sp, sp, #176
    ret

// .Ldigest32_to_hex(x0=digest32_ptr, x1=alloc_fn) -> x0 = 64-char hex str (NEON tbl!)
.Ldigest32_to_hex:
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    mov x19, x0
    mov x0, #65
    blr x1                          // alloc 65 bytes
    mov x20, x0
    adr x8, .Lhex_lut
    ldr q4, [x8]                    // "0123456789abcdef"
    movi v5.16b, #0x0f
    ldp q0, q1, [x19]               // 32 digest bytes
    HEX16_NEON v0, v2, v3, v6, v7
    stp q6, q7, [x20, #0]
    HEX16_NEON v1, v2, v3, v6, v7
    stp q6, q7, [x20, #32]
    strb wzr, [x20, #64]
    mov x0, x20
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// Fast direct entry for op 0: crypto.sha256(x1=s, x5=alloc, x6=bss, x7=os, x16=sync)
.Lse_sha256_str_fast:
    cmp x7, #1
    b.ne .Lse_slow
    mov x13, x30                    // preserve caller LR across .Lse_strlen + .Lsb_hw_kloaded!
    mov x0, x1
    bl .Lse_strlen
    mov x2, x0
    b .Lsbf_go
// Fast direct entry for op 1: crypto.sha256Bytes(x1=ptr, x2=len, x5=alloc, x6=bss, x7=os, x16=sync)
// Zero GPR callee-saved spills on fast path (keeps LR in x13, sync in x15, len in x4, ptr in x3)!
.Lse_sha256_bytes_fast:
    cmp x7, #1
    b.ne .Lse_slow
    mov x13, x30
.Lsbf_go:
    sub sp, sp, #160                // [0..127]=128B pad buf, [128..159]=d8..d11 (strict AAPCS64)
    stp d8, d9, [sp, #128]
    stp d10, d11, [sp, #144]
    mov x15, x16                    // sync_flag (preserved by .Lsb_hw_kloaded)
    mov x3, x1                      // data_ptr  (preserved by .Lsb_hw_kloaded)
    mov x4, x2                      // total_len (preserved by .Lsb_hw_kloaded)
    adr x8, .Lsha256_iv
    ldp q0, q1, [x8]
    adr x8, .Lsha256_k
    ld1 {v16.4s, v17.4s, v18.4s, v19.4s}, [x8], #64
    ld1 {v20.4s, v21.4s, v22.4s, v23.4s}, [x8], #64
    ld1 {v24.4s, v25.4s, v26.4s, v27.4s}, [x8], #64
    ld1 {v28.4s, v29.4s, v30.4s, v31.4s}, [x8]
    lsr x2, x4, #6
    cbz x2, .Lsbf_pad
    mov x1, x3
    bl .Lsb_hw_kloaded
    mov x3, x1
.Lsbf_pad:
    movi v4.16b, #0
    stp q4, q4, [sp, #0]
    stp q4, q4, [sp, #32]
    stp q4, q4, [sp, #64]
    stp q4, q4, [sp, #96]
    and x8, x4, #63
    HASH_COPY_TAIL sbf, x3, sp, x8, q5
    mov w10, #0x80
    strb w10, [sp, x8]
    lsl x12, x4, #3
    rev x12, x12
    cmp x8, #56
    b.hs .Lsbf_two
    str x12, [sp, #56]
    mov x2, #1
    b .Lsbf_fin
.Lsbf_two:
    str x12, [sp, #120]
    mov x2, #2
.Lsbf_fin:
    mov x1, sp
    bl .Lsb_hw_kloaded
    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    ldp d10, d11, [sp, #144]
    ldp d8, d9, [sp, #128]
    // Inline NEON digest32 -> 64-char hex directly from q0/q1
    adr x8, .Lhex_lut
    ldr q4, [x8]
    movi v5.16b, #0x0f
    HEX16_NEON v0, v2, v3, v6, v7
    HEX16_NEON v1, v16, v17, v18, v19
    // Direct inline bump-alloc 72 bytes (65 aligned to 8)
    cbnz x15, .Lsbf_alloc_slow
    sub x14, x6, #0x50, lsl #12
    sub x14, x14, #0x100
    ldp x0, x9, [x14]
    cbz x0, .Lsbf_alloc_slow
    cmp x9, #72
    b.lo .Lsbf_alloc_slow
    sub x9, x9, #72
    add x10, x0, #72
    stp x10, x9, [x14]
    stp q6, q7, [x0, #0]
    stp q18, q19, [x0, #32]
    strb wzr, [x0, #64]
    mov x1, #64
    mov x30, x13
    add sp, sp, #160
    ret
.Lsbf_alloc_slow:
    stp q6, q7, [sp, #0]
    stp q18, q19, [sp, #32]
    str x13, [sp, #64]
    mov x0, #65
    blr x5
    ldp q6, q7, [sp, #0]
    ldp q18, q19, [sp, #32]
    ldr x30, [sp, #64]
    stp q6, q7, [x0, #0]
    stp q18, q19, [x0, #32]
    strb wzr, [x0, #64]
    mov x1, #64
    add sp, sp, #160
    ret

.Lse_sha256_str:
    mov x0, x20
    bl .Lse_strlen
    mov x21, x0
.Lse_sha256_bytes:
    sub sp, sp, #32
    mov x0, x20
    mov x1, x21
    mov x2, sp
    bl .Lse_has_sha2
    bl .Lsha256_raw
    mov x0, sp
    mov x1, x24
    bl .Ldigest32_to_hex
    mov x1, #64
    add sp, sp, #32
    b .Lse_ret

// ============================================================================
// CRYPTO: Fully-Unrolled 64-Round Register-Resident ARM64 MD5 (op 24 & op 25)
// W[0..15] in w8..w15, w19..w26 (ZERO memory loads in rounds, ZERO x18 usage!)
// ============================================================================
// .Lmd5_blocks(x0=data_ptr, x1=num_blocks>=1, w4..w7=a..d) -> x0=end_ptr, w4..w7=new state
.p2align 6
.Lmd5_blocks:
    ldp w8,  w9,  [x0, #0]
    ldp w10, w11, [x0, #8]
    ldp w12, w13, [x0, #16]
    ldp w14, w15, [x0, #24]
    ldp w19, w20, [x0, #32]
    ldp w21, w22, [x0, #40]
    ldp w23, w24, [x0, #48]
    ldp w25, w26, [x0, #56]
    add x0, x0, #64
.p2align 6
.Lmd5_blk_loop:
    // Pack saved state w4|w5<<32 in x2, w6|w7<<32 in x3 (ZERO GPR<->NEON crossings!)
    orr x2, x4, x5, lsl #32
    orr x3, x6, x7, lsl #32
    movz w27, #42104
    movk w27, #55146, lsl #16
    eor w16, w6, w7
    add w4, w4, w8
    add w4, w4, w27
    and w16, w16, w5
    eor w16, w16, w7
    add w4, w4, w16
    ror w4, w4, #25
    add w4, w4, w5
    movz w28, #46934
    movk w28, #59591, lsl #16
    eor w16, w5, w6
    add w7, w7, w9
    add w7, w7, w28
    and w16, w16, w4
    eor w16, w16, w6
    add w7, w7, w16
    ror w7, w7, #20
    add w7, w7, w4
    movz w27, #28891
    movk w27, #9248, lsl #16
    eor w16, w4, w5
    add w6, w6, w10
    add w6, w6, w27
    and w16, w16, w7
    eor w16, w16, w5
    add w6, w6, w16
    ror w6, w6, #15
    add w6, w6, w7
    movz w28, #52974
    movk w28, #49597, lsl #16
    eor w16, w7, w4
    add w5, w5, w11
    add w5, w5, w28
    and w16, w16, w6
    eor w16, w16, w4
    add w5, w5, w16
    ror w5, w5, #10
    add w5, w5, w6
    movz w27, #4015
    movk w27, #62844, lsl #16
    eor w16, w6, w7
    add w4, w4, w12
    add w4, w4, w27
    and w16, w16, w5
    eor w16, w16, w7
    add w4, w4, w16
    ror w4, w4, #25
    add w4, w4, w5
    movz w28, #50730
    movk w28, #18311, lsl #16
    eor w16, w5, w6
    add w7, w7, w13
    add w7, w7, w28
    and w16, w16, w4
    eor w16, w16, w6
    add w7, w7, w16
    ror w7, w7, #20
    add w7, w7, w4
    movz w27, #17939
    movk w27, #43056, lsl #16
    eor w16, w4, w5
    add w6, w6, w14
    add w6, w6, w27
    and w16, w16, w7
    eor w16, w16, w5
    add w6, w6, w16
    ror w6, w6, #15
    add w6, w6, w7
    movz w28, #38145
    movk w28, #64838, lsl #16
    eor w16, w7, w4
    add w5, w5, w15
    add w5, w5, w28
    and w16, w16, w6
    eor w16, w16, w4
    add w5, w5, w16
    ror w5, w5, #10
    add w5, w5, w6
    movz w27, #39128
    movk w27, #27008, lsl #16
    eor w16, w6, w7
    add w4, w4, w19
    add w4, w4, w27
    and w16, w16, w5
    eor w16, w16, w7
    add w4, w4, w16
    ror w4, w4, #25
    add w4, w4, w5
    movz w28, #63407
    movk w28, #35652, lsl #16
    eor w16, w5, w6
    add w7, w7, w20
    add w7, w7, w28
    and w16, w16, w4
    eor w16, w16, w6
    add w7, w7, w16
    ror w7, w7, #20
    add w7, w7, w4
    movz w27, #23473
    movk w27, #65535, lsl #16
    eor w16, w4, w5
    add w6, w6, w21
    add w6, w6, w27
    and w16, w16, w7
    eor w16, w16, w5
    add w6, w6, w16
    ror w6, w6, #15
    add w6, w6, w7
    movz w28, #55230
    movk w28, #35164, lsl #16
    eor w16, w7, w4
    add w5, w5, w22
    add w5, w5, w28
    and w16, w16, w6
    eor w16, w16, w4
    add w5, w5, w16
    ror w5, w5, #10
    add w5, w5, w6
    movz w27, #4386
    movk w27, #27536, lsl #16
    eor w16, w6, w7
    add w4, w4, w23
    add w4, w4, w27
    and w16, w16, w5
    eor w16, w16, w7
    add w4, w4, w16
    ror w4, w4, #25
    add w4, w4, w5
    movz w28, #29075
    movk w28, #64920, lsl #16
    eor w16, w5, w6
    add w7, w7, w24
    add w7, w7, w28
    and w16, w16, w4
    eor w16, w16, w6
    add w7, w7, w16
    ror w7, w7, #20
    add w7, w7, w4
    movz w27, #17294
    movk w27, #42617, lsl #16
    eor w16, w4, w5
    add w6, w6, w25
    add w6, w6, w27
    and w16, w16, w7
    eor w16, w16, w5
    add w6, w6, w16
    ror w6, w6, #15
    add w6, w6, w7
    movz w28, #2081
    movk w28, #18868, lsl #16
    eor w16, w7, w4
    add w5, w5, w26
    add w5, w5, w28
    and w16, w16, w6
    eor w16, w16, w4
    add w5, w5, w16
    ror w5, w5, #10
    add w5, w5, w6
    movz w27, #9570
    movk w27, #63006, lsl #16
    bic w16, w6, w7
    add w4, w4, w9
    add w4, w4, w27
    add w4, w4, w16
    and w17, w5, w7
    add w4, w4, w17
    ror w4, w4, #27
    add w4, w4, w5
    movz w28, #45888
    movk w28, #49216, lsl #16
    bic w16, w5, w6
    add w7, w7, w14
    add w7, w7, w28
    add w7, w7, w16
    and w17, w4, w6
    add w7, w7, w17
    ror w7, w7, #23
    add w7, w7, w4
    movz w27, #23121
    movk w27, #9822, lsl #16
    bic w16, w4, w5
    add w6, w6, w22
    add w6, w6, w27
    add w6, w6, w16
    and w17, w7, w5
    add w6, w6, w17
    ror w6, w6, #18
    add w6, w6, w7
    movz w28, #51114
    movk w28, #59830, lsl #16
    bic w16, w7, w4
    add w5, w5, w8
    add w5, w5, w28
    add w5, w5, w16
    and w17, w6, w4
    add w5, w5, w17
    ror w5, w5, #12
    add w5, w5, w6
    movz w27, #4189
    movk w27, #54831, lsl #16
    bic w16, w6, w7
    add w4, w4, w13
    add w4, w4, w27
    add w4, w4, w16
    and w17, w5, w7
    add w4, w4, w17
    ror w4, w4, #27
    add w4, w4, w5
    movz w28, #5203
    movk w28, #580, lsl #16
    bic w16, w5, w6
    add w7, w7, w21
    add w7, w7, w28
    add w7, w7, w16
    and w17, w4, w6
    add w7, w7, w17
    ror w7, w7, #23
    add w7, w7, w4
    movz w27, #59009
    movk w27, #55457, lsl #16
    bic w16, w4, w5
    add w6, w6, w26
    add w6, w6, w27
    add w6, w6, w16
    and w17, w7, w5
    add w6, w6, w17
    ror w6, w6, #18
    add w6, w6, w7
    movz w28, #64456
    movk w28, #59347, lsl #16
    bic w16, w7, w4
    add w5, w5, w12
    add w5, w5, w28
    add w5, w5, w16
    and w17, w6, w4
    add w5, w5, w17
    ror w5, w5, #12
    add w5, w5, w6
    movz w27, #52710
    movk w27, #8673, lsl #16
    bic w16, w6, w7
    add w4, w4, w20
    add w4, w4, w27
    add w4, w4, w16
    and w17, w5, w7
    add w4, w4, w17
    ror w4, w4, #27
    add w4, w4, w5
    movz w28, #2006
    movk w28, #49975, lsl #16
    bic w16, w5, w6
    add w7, w7, w25
    add w7, w7, w28
    add w7, w7, w16
    and w17, w4, w6
    add w7, w7, w17
    ror w7, w7, #23
    add w7, w7, w4
    movz w27, #3463
    movk w27, #62677, lsl #16
    bic w16, w4, w5
    add w6, w6, w11
    add w6, w6, w27
    add w6, w6, w16
    and w17, w7, w5
    add w6, w6, w17
    ror w6, w6, #18
    add w6, w6, w7
    movz w28, #5357
    movk w28, #17754, lsl #16
    bic w16, w7, w4
    add w5, w5, w19
    add w5, w5, w28
    add w5, w5, w16
    and w17, w6, w4
    add w5, w5, w17
    ror w5, w5, #12
    add w5, w5, w6
    movz w27, #59653
    movk w27, #43491, lsl #16
    bic w16, w6, w7
    add w4, w4, w24
    add w4, w4, w27
    add w4, w4, w16
    and w17, w5, w7
    add w4, w4, w17
    ror w4, w4, #27
    add w4, w4, w5
    movz w28, #41976
    movk w28, #64751, lsl #16
    bic w16, w5, w6
    add w7, w7, w10
    add w7, w7, w28
    add w7, w7, w16
    and w17, w4, w6
    add w7, w7, w17
    ror w7, w7, #23
    add w7, w7, w4
    movz w27, #729
    movk w27, #26479, lsl #16
    bic w16, w4, w5
    add w6, w6, w15
    add w6, w6, w27
    add w6, w6, w16
    and w17, w7, w5
    add w6, w6, w17
    ror w6, w6, #18
    add w6, w6, w7
    movz w28, #19594
    movk w28, #36138, lsl #16
    bic w16, w7, w4
    add w5, w5, w23
    add w5, w5, w28
    add w5, w5, w16
    and w17, w6, w4
    add w5, w5, w17
    ror w5, w5, #12
    add w5, w5, w6
    movz w27, #14658
    movk w27, #65530, lsl #16
    eor w16, w6, w7
    add w4, w4, w13
    add w4, w4, w27
    eor w16, w16, w5
    add w4, w4, w16
    ror w4, w4, #28
    add w4, w4, w5
    movz w28, #63105
    movk w28, #34673, lsl #16
    eor w16, w5, w6
    add w7, w7, w19
    add w7, w7, w28
    eor w16, w16, w4
    add w7, w7, w16
    ror w7, w7, #21
    add w7, w7, w4
    movz w27, #24866
    movk w27, #28061, lsl #16
    eor w16, w4, w5
    add w6, w6, w22
    add w6, w6, w27
    eor w16, w16, w7
    add w6, w6, w16
    ror w6, w6, #16
    add w6, w6, w7
    movz w28, #14348
    movk w28, #64997, lsl #16
    eor w16, w7, w4
    add w5, w5, w25
    add w5, w5, w28
    eor w16, w16, w6
    add w5, w5, w16
    ror w5, w5, #9
    add w5, w5, w6
    movz w27, #59972
    movk w27, #42174, lsl #16
    eor w16, w6, w7
    add w4, w4, w9
    add w4, w4, w27
    eor w16, w16, w5
    add w4, w4, w16
    ror w4, w4, #28
    add w4, w4, w5
    movz w28, #53161
    movk w28, #19422, lsl #16
    eor w16, w5, w6
    add w7, w7, w12
    add w7, w7, w28
    eor w16, w16, w4
    add w7, w7, w16
    ror w7, w7, #21
    add w7, w7, w4
    movz w27, #19296
    movk w27, #63163, lsl #16
    eor w16, w4, w5
    add w6, w6, w15
    add w6, w6, w27
    eor w16, w16, w7
    add w6, w6, w16
    ror w6, w6, #16
    add w6, w6, w7
    movz w28, #48240
    movk w28, #48831, lsl #16
    eor w16, w7, w4
    add w5, w5, w21
    add w5, w5, w28
    eor w16, w16, w6
    add w5, w5, w16
    ror w5, w5, #9
    add w5, w5, w6
    movz w27, #32454
    movk w27, #10395, lsl #16
    eor w16, w6, w7
    add w4, w4, w24
    add w4, w4, w27
    eor w16, w16, w5
    add w4, w4, w16
    ror w4, w4, #28
    add w4, w4, w5
    movz w28, #10234
    movk w28, #60065, lsl #16
    eor w16, w5, w6
    add w7, w7, w8
    add w7, w7, w28
    eor w16, w16, w4
    add w7, w7, w16
    ror w7, w7, #21
    add w7, w7, w4
    movz w27, #12421
    movk w27, #54511, lsl #16
    eor w16, w4, w5
    add w6, w6, w11
    add w6, w6, w27
    eor w16, w16, w7
    add w6, w6, w16
    ror w6, w6, #16
    add w6, w6, w7
    movz w28, #7429
    movk w28, #1160, lsl #16
    eor w16, w7, w4
    add w5, w5, w14
    add w5, w5, w28
    eor w16, w16, w6
    add w5, w5, w16
    ror w5, w5, #9
    add w5, w5, w6
    movz w27, #53305
    movk w27, #55764, lsl #16
    eor w16, w6, w7
    add w4, w4, w20
    add w4, w4, w27
    eor w16, w16, w5
    add w4, w4, w16
    ror w4, w4, #28
    add w4, w4, w5
    movz w28, #39397
    movk w28, #59099, lsl #16
    eor w16, w5, w6
    add w7, w7, w23
    add w7, w7, w28
    eor w16, w16, w4
    add w7, w7, w16
    ror w7, w7, #21
    add w7, w7, w4
    movz w27, #31992
    movk w27, #8098, lsl #16
    eor w16, w4, w5
    add w6, w6, w26
    add w6, w6, w27
    eor w16, w16, w7
    add w6, w6, w16
    ror w6, w6, #16
    add w6, w6, w7
    movz w28, #22117
    movk w28, #50348, lsl #16
    eor w16, w7, w4
    add w5, w5, w10
    add w5, w5, w28
    eor w16, w16, w6
    add w5, w5, w16
    ror w5, w5, #9
    add w5, w5, w6
    movz w27, #8772
    movk w27, #62505, lsl #16
    add w4, w4, w8
    add w4, w4, w27
    orn w16, w5, w7
    eor w16, w16, w6
    add w4, w4, w16
    ror w4, w4, #26
    add w4, w4, w5
    movz w28, #65431
    movk w28, #17194, lsl #16
    add w7, w7, w15
    add w7, w7, w28
    orn w16, w4, w6
    eor w16, w16, w5
    add w7, w7, w16
    ror w7, w7, #22
    add w7, w7, w4
    movz w27, #9127
    movk w27, #43924, lsl #16
    add w6, w6, w25
    add w6, w6, w27
    orn w16, w7, w5
    eor w16, w16, w4
    add w6, w6, w16
    ror w6, w6, #17
    add w6, w6, w7
    movz w28, #41017
    movk w28, #64659, lsl #16
    add w5, w5, w13
    add w5, w5, w28
    orn w16, w6, w4
    eor w16, w16, w7
    add w5, w5, w16
    ror w5, w5, #11
    add w5, w5, w6
    movz w27, #22979
    movk w27, #25947, lsl #16
    add w4, w4, w23
    add w4, w4, w27
    orn w16, w5, w7
    eor w16, w16, w6
    add w4, w4, w16
    ror w4, w4, #26
    add w4, w4, w5
    movz w28, #52370
    movk w28, #36620, lsl #16
    add w7, w7, w11
    add w7, w7, w28
    orn w16, w4, w6
    eor w16, w16, w5
    add w7, w7, w16
    ror w7, w7, #22
    add w7, w7, w4
    movz w27, #62589
    movk w27, #65519, lsl #16
    add w6, w6, w21
    add w6, w6, w27
    orn w16, w7, w5
    eor w16, w16, w4
    add w6, w6, w16
    ror w6, w6, #17
    add w6, w6, w7
    movz w28, #24017
    movk w28, #34180, lsl #16
    add w5, w5, w9
    add w5, w5, w28
    orn w16, w6, w4
    eor w16, w16, w7
    add w5, w5, w16
    ror w5, w5, #11
    add w5, w5, w6
    movz w27, #32335
    movk w27, #28584, lsl #16
    add w4, w4, w19
    add w4, w4, w27
    orn w16, w5, w7
    eor w16, w16, w6
    add w4, w4, w16
    ror w4, w4, #26
    add w4, w4, w5
    movz w28, #59104
    movk w28, #65068, lsl #16
    add w7, w7, w26
    add w7, w7, w28
    orn w16, w4, w6
    eor w16, w16, w5
    add w7, w7, w16
    ror w7, w7, #22
    add w7, w7, w4
    movz w27, #17172
    movk w27, #41729, lsl #16
    add w6, w6, w14
    add w6, w6, w27
    orn w16, w7, w5
    eor w16, w16, w4
    add w6, w6, w16
    ror w6, w6, #17
    add w6, w6, w7
    movz w28, #4513
    movk w28, #19976, lsl #16
    add w5, w5, w24
    add w5, w5, w28
    orn w16, w6, w4
    eor w16, w16, w7
    add w5, w5, w16
    ror w5, w5, #11
    add w5, w5, w6
    movz w27, #32386
    movk w27, #63315, lsl #16
    add w4, w4, w12
    add w4, w4, w27
    orn w16, w5, w7
    eor w16, w16, w6
    add w4, w4, w16
    ror w4, w4, #26
    add w4, w4, w5
    movz w28, #62005
    movk w28, #48442, lsl #16
    add w7, w7, w22
    add w7, w7, w28
    orn w16, w4, w6
    eor w16, w16, w5
    add w7, w7, w16
    ror w7, w7, #22
    add w7, w7, w4
    movz w27, #53947
    movk w27, #10967, lsl #16
    add w6, w6, w10
    add w6, w6, w27
    orn w16, w7, w5
    eor w16, w16, w4
    add w6, w6, w16
    ror w6, w6, #17
    add w6, w6, w7
    movz w28, #54161
    movk w28, #60294, lsl #16
    add w5, w5, w20
    add w5, w5, w28
    orn w16, w6, w4
    eor w16, w16, w7
    add w5, w5, w16
    ror w5, w5, #11
    add w5, w5, w6
    add w4, w4, w2
    lsr x16, x2, #32
    add w5, w5, w16
    add w6, w6, w3
    lsr x17, x3, #32
    add w7, w7, w17
    subs x1, x1, #1
    b.eq .Lmd5_blk_done
    ldp w8,  w9,  [x0, #0]
    ldp w10, w11, [x0, #8]
    ldp w12, w13, [x0, #16]
    ldp w14, w15, [x0, #24]
    ldp w19, w20, [x0, #32]
    ldp w21, w22, [x0, #40]
    ldp w23, w24, [x0, #48]
    ldp w25, w26, [x0, #56]
    add x0, x0, #64
    b .Lmd5_blk_loop
.Lmd5_blk_done:
    ret

// op 24: crypto.md5(x1=s) -> 32-char hex str (returns x0=ptr, x1=32)
.Lse_md5_str_fast:
    mov x17, x30
    mov x0, x1
    bl .Lse_strlen
    mov x30, x17
    mov x2, x0
// op 25: crypto.md5Bytes(x1=ptr, x2=len, x5=alloc, x6=bss, x16=sync) -> 32-char hex str (x0=ptr, x1=32)
.Lse_md5_bytes_fast:
    stp x29, x30, [sp, #-16]!
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #160                // [0..127]=pad buf, [128]=alloc, [136]=bss, [144]=sync, [152]=len
    stp x5, x6, [sp, #128]
    stp x16, x2, [sp, #144]
    mov x0, x1                      // data_ptr
    // Init MD5 IV in w4..w7
    movz w4, #0x2301
    movk w4, #0x6745, lsl #16
    movz w5, #0xab89
    movk w5, #0xefcd, lsl #16
    movz w6, #0xdcfe
    movk w6, #0x98ba, lsl #16
    movz w7, #0x5476
    movk w7, #0x1032, lsl #16
    ldr x1, [sp, #152]
    lsr x1, x1, #6
    cbz x1, .Lmd5_pad
    bl .Lmd5_blocks
.Lmd5_pad:
    movi v0.16b, #0
    stp q0, q0, [sp, #0]
    stp q0, q0, [sp, #32]
    stp q0, q0, [sp, #64]
    stp q0, q0, [sp, #96]
    ldr x12, [sp, #152]             // total_len
    and x8, x12, #63                // rem
    HASH_COPY_TAIL md5, x0, sp, x8, q1
    mov w10, #0x80
    strb w10, [sp, x8]
    lsl x12, x12, #3                // little-endian bit length!
    cmp x8, #56
    b.hs .Lmd5_two
    str x12, [sp, #56]
    mov x1, #1
    b .Lmd5_fin
.Lmd5_two:
    str x12, [sp, #120]
    mov x1, #2
.Lmd5_fin:
    mov x0, sp
    bl .Lmd5_blocks
    // Inline NEON 16-byte LE digest (w4..w7) -> 32-char lowercase hex
    fmov s0, w4
    ins v0.s[1], w5
    ins v0.s[2], w6
    ins v0.s[3], w7
    adr x8, .Lhex_lut
    ldr q4, [x8]
    movi v5.16b, #0x0f
    HEX16_NEON v0, v2, v3, v6, v7
    // Direct inline bump-alloc 40 bytes (33 aligned to 8)
    ldp x5, x6, [sp, #128]
    ldr x16, [sp, #144]
    cbnz x16, .Lmd5_alloc_slow
    sub x14, x6, #0x50, lsl #12
    sub x14, x14, #0x100
    ldp x0, x9, [x14]
    cbz x0, .Lmd5_alloc_slow
    cmp x9, #40
    b.lo .Lmd5_alloc_slow
    sub x9, x9, #40
    add x10, x0, #40
    stp x10, x9, [x14]
    b .Lmd5_store
.Lmd5_alloc_slow:
    stp q6, q7, [sp, #0]
    mov x0, #33
    blr x5
    ldp q6, q7, [sp, #0]
.Lmd5_store:
    stp q6, q7, [x0, #0]
    strb wzr, [x0, #32]
    mov x1, #32
    add sp, sp, #160
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// Fast direct entry for op 2: crypto.hmacSha256(x1=key, x2=data, x5=alloc, x6=bss, x7=os, x16=sync)
// Zero GPR callee-saved spills on fast path, single K[0..63] load (even for key_len > 64), inline bump-alloc!
.Lse_hmac_sha256_fast:
    cmp x7, #1
    b.ne .Lse_slow
    mov x13, x30                    // save caller LR (preserved by strlen_cached_x6 & .Lsb_hw_kloaded)
    mov x15, x16                    // sync_flag
    mov x14, x1                     // key_ptr
    mov x3, x2                      // data_ptr
    mov x0, x14
    bl .Lse_strlen_cached_x6
    mov x7, x0                      // key_len
    mov x0, x3
    bl .Lse_strlen_cached_x6
    mov x4, x0                      // data_len
    sub sp, sp, #240                // [0..63]=k_pad, [64..191]=128B work_buf, [192..223]=d8..d11, [224..239]=scratch
    stp d8, d9, [sp, #192]
    stp d10, d11, [sp, #208]
    // Zero k_pad [sp+0..63] and copy short key BEFORE loading K[0..63] (hides store-to-load forwarding latency!)
    movi v4.16b, #0
    stp q4, q4, [sp, #0]
    stp q4, q4, [sp, #32]
    cmp x7, #64
    b.hi .Lhmacf_hash_key
    HASH_COPY_TAIL hmacf_k, x14, sp, x7, q5
    // Load SHA-256 K[0..63] ONCE for inner + outer (overlaps with k_pad L1 store drain!)
    adr x8, .Lsha256_k
    ld1 {v16.4s, v17.4s, v18.4s, v19.4s}, [x8], #64
    ld1 {v20.4s, v21.4s, v22.4s, v23.4s}, [x8], #64
    ld1 {v24.4s, v25.4s, v26.4s, v27.4s}, [x8], #64
    ld1 {v28.4s, v29.4s, v30.4s, v31.4s}, [x8]
    b .Lhmacf_key_ok
.Lhmacf_hash_key:
    adr x8, .Lsha256_k
    ld1 {v16.4s, v17.4s, v18.4s, v19.4s}, [x8], #64
    ld1 {v20.4s, v21.4s, v22.4s, v23.4s}, [x8], #64
    ld1 {v24.4s, v25.4s, v26.4s, v27.4s}, [x8], #64
    ld1 {v28.4s, v29.4s, v30.4s, v31.4s}, [x8]
    adr x8, .Lsha256_iv
    ldp q0, q1, [x8]
    lsr x2, x7, #6
    cbz x2, .Lhmacf_kh_pad
    mov x1, x14
    bl .Lsb_hw_kloaded
    mov x14, x1
.Lhmacf_kh_pad:
    movi v4.16b, #0
    stp q4, q4, [sp, #64]
    stp q4, q4, [sp, #96]
    stp q4, q4, [sp, #128]
    stp q4, q4, [sp, #160]
    and x8, x7, #63
    add x11, sp, #64
    HASH_COPY_TAIL hmacf_kh, x14, x11, x8, q5
    mov w10, #0x80
    strb w10, [x11, x8]
    lsl x12, x7, #3
    rev x12, x12
    cmp x8, #56
    b.hs .Lhmacf_kh_two
    str x12, [x11, #56]
    mov x2, #1
    b .Lhmacf_kh_fin
.Lhmacf_kh_two:
    str x12, [x11, #120]
    mov x2, #2
.Lhmacf_kh_fin:
    add x1, sp, #64
    bl .Lsb_hw_kloaded
    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    stp q0, q1, [sp, #0]
.Lhmacf_key_ok:
    // Build ipad block at [sp+64..127]
    movi v4.16b, #0x36
    ldp q0, q1, [sp, #0]
    ldp q2, q3, [sp, #32]
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v4.16b
    eor v2.16b, v2.16b, v4.16b
    eor v3.16b, v3.16b, v4.16b
    stp q0, q1, [sp, #64]
    stp q2, q3, [sp, #96]
    adr x8, .Lsha256_iv
    ldp q0, q1, [x8]
    add x1, sp, #64
    mov x2, #1
    bl .Lsb_hw_kloaded
    // Full 64B blocks of data
    lsr x2, x4, #6
    cbz x2, .Lhmacf_ipad
    mov x1, x3
    bl .Lsb_hw_kloaded
    mov x3, x1
.Lhmacf_ipad:
    movi v4.16b, #0
    stp q4, q4, [sp, #64]
    stp q4, q4, [sp, #96]
    stp q4, q4, [sp, #128]
    stp q4, q4, [sp, #160]
    and x8, x4, #63
    add x11, sp, #64
    HASH_COPY_TAIL hmacf_i, x3, x11, x8, q5
    mov w10, #0x80
    strb w10, [x11, x8]
    add x12, x4, #64
    lsl x12, x12, #3
    rev x12, x12
    cmp x8, #56
    b.hs .Lhmacf_itwo
    str x12, [x11, #56]
    mov x2, #1
    b .Lhmacf_ifin
.Lhmacf_itwo:
    str x12, [x11, #120]
    mov x2, #2
.Lhmacf_ifin:
    add x1, sp, #64
    bl .Lsb_hw_kloaded
    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    stp q0, q1, [sp, #128]
    // Build outer block 0 (opad) at [sp+64..127] + outer pad at [sp+160..191]
    movi v4.16b, #0x5c
    ldp q0, q1, [sp, #0]
    ldp q2, q3, [sp, #32]
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v4.16b
    eor v2.16b, v2.16b, v4.16b
    eor v3.16b, v3.16b, v4.16b
    stp q0, q1, [sp, #64]
    stp q2, q3, [sp, #96]
    movi v4.16b, #0
    stp q4, q4, [sp, #160]
    mov w10, #0x80
    strb w10, [sp, #160]
    mov x12, #768
    rev x12, x12
    str x12, [sp, #184]
    adr x8, .Lsha256_iv
    ldp q0, q1, [x8]
    add x1, sp, #64
    mov x2, #2
    bl .Lsb_hw_kloaded
    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    ldp d10, d11, [sp, #208]
    ldp d8, d9, [sp, #192]
    adr x8, .Lhex_lut
    ldr q4, [x8]
    movi v5.16b, #0x0f
    HEX16_NEON v0, v2, v3, v6, v7
    HEX16_NEON v1, v16, v17, v18, v19
    // Direct inline bump-alloc 72 bytes (65 aligned to 8)
    cbnz x15, .Lhmacf_alloc_slow
    sub x14, x6, #0x50, lsl #12
    sub x14, x14, #0x100
    ldp x0, x9, [x14]
    cbz x0, .Lhmacf_alloc_slow
    cmp x9, #72
    b.lo .Lhmacf_alloc_slow
    sub x9, x9, #72
    add x10, x0, #72
    stp x10, x9, [x14]
    stp q6, q7, [x0, #0]
    stp q18, q19, [x0, #32]
    strb wzr, [x0, #64]
    mov x1, #64
    mov x30, x13
    add sp, sp, #240
    ret
.Lhmacf_alloc_slow:
    stp q6, q7, [sp, #0]
    stp q18, q19, [sp, #32]
    str x13, [sp, #64]
    mov x0, #65
    blr x5
    ldp q6, q7, [sp, #0]
    ldp q18, q19, [sp, #32]
    ldr x30, [sp, #64]
    stp q6, q7, [x0, #0]
    stp q18, q19, [x0, #32]
    strb wzr, [x0, #64]
    mov x1, #64
    add sp, sp, #240
    ret

// op 2: crypto.hmacSha256(x20=key, x21=data) -> 64-char hex str
.Lse_hmac_sha256:
    sub sp, sp, #288                // [0..63]=k_pad, [64..95]=digest, [96..223]=128B work_buf, [224..255]=d8..d11, [256..287]=state
    mov x0, x20
    bl .Lse_strlen_cached
    mov x27, x0                     // key_len
    mov x0, x21
    bl .Lse_strlen_cached
    mov x28, x0                     // data_len

    // Zero k_pad [sp+0..63]
    movi v0.16b, #0
    stp q0, q0, [sp, #0]
    stp q0, q0, [sp, #32]
    cmp x27, #64
    b.hi .Lhmac_hash_key
    // Fast 16B/8B/1B key copy (eliminates 32-iter byte loop!)
    mov x8, #0
    cmp x27, #16
    b.lo .Lhmac_ck8
    sub x9, x27, #16
.Lhmac_ck16:
    ldr q1, [x20, x8]
    str q1, [sp, x8]
    add x8, x8, #16
    cmp x8, x9
    b.lo .Lhmac_ck16
    ldr q1, [x20, x9]
    str q1, [sp, x9]
    b .Lhmac_key_ok
.Lhmac_ck8:
    cmp x27, #8
    b.lo .Lhmac_ck
    sub x9, x27, #8
    ldr x10, [x20]
    str x10, [sp]
    ldr x10, [x20, x9]
    str x10, [sp, x9]
    b .Lhmac_key_ok
.Lhmac_ck:
    cmp x8, x27
    b.hs .Lhmac_key_ok
    ldrb w9, [x20, x8]
    strb w9, [sp, x8]
    add x8, x8, #1
    b .Lhmac_ck
.Lhmac_hash_key:
    mov x0, x20
    mov x1, x27
    mov x2, sp
    bl .Lse_has_sha2
    bl .Lsha256_raw
.Lhmac_key_ok:
    bl .Lse_has_sha2
    cbnz x3, .Lhmac_hw_fast

    // --- Scalar Linux ARM64 fallback ---
    movi v4.16b, #0x36
    ldp q0, q1, [sp, #0]
    ldp q2, q3, [sp, #32]
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v4.16b
    eor v2.16b, v2.16b, v4.16b
    eor v3.16b, v3.16b, v4.16b
    stp q0, q1, [sp, #96]
    stp q2, q3, [sp, #128]
    add x0, sp, #256
    bl .Lsha256_init
    add x0, sp, #256
    add x1, sp, #96
    mov x2, #1
    bl .Lsha256_blocks
    lsr x2, x28, #6
    cbz x2, .Lhmac_in_pad
    add x0, sp, #256
    mov x1, x21
    bl .Lsha256_blocks
    and x8, x28, #~63
    add x21, x21, x8
.Lhmac_in_pad:
    movi v0.16b, #0
    stp q0, q0, [sp, #96]
    stp q0, q0, [sp, #128]
    stp q0, q0, [sp, #160]
    stp q0, q0, [sp, #192]
    and x8, x28, #63
    add x11, sp, #96
    mov x9, #0
.Lhmac_icp:
    cmp x9, x8
    b.hs .Lhmac_icp_d
    ldrb w10, [x21, x9]
    strb w10, [x11, x9]
    add x9, x9, #1
    b .Lhmac_icp
.Lhmac_icp_d:
    mov w10, #0x80
    strb w10, [x11, x8]
    add x12, x28, #64
    lsl x12, x12, #3
    rev x12, x12
    cmp x8, #56
    b.hs .Lhmac_itwo
    str x12, [x11, #56]
    mov x2, #1
    b .Lhmac_ifin
.Lhmac_itwo:
    str x12, [x11, #120]
    mov x2, #2
.Lhmac_ifin:
    add x0, sp, #256
    add x1, sp, #96
    bl .Lsha256_blocks
    ldp q0, q1, [sp, #256]
    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    stp q0, q1, [sp, #64]
    movi v4.16b, #0x5c
    ldp q0, q1, [sp, #0]
    ldp q2, q3, [sp, #32]
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v4.16b
    eor v2.16b, v2.16b, v4.16b
    eor v3.16b, v3.16b, v4.16b
    stp q0, q1, [sp, #96]
    stp q2, q3, [sp, #128]
    ldp q0, q1, [sp, #64]
    stp q0, q1, [sp, #160]
    add x0, sp, #96
    mov x1, #96
    add x2, sp, #64
    mov x3, #0
    bl .Lsha256_raw
    add x0, sp, #64
    mov x1, x24
    bl .Ldigest32_to_hex
    mov x1, #64
    add sp, sp, #288
    b .Lse_ret

    // --- Fast Single-K-Load Apple Silicon HW HMAC-SHA256 (loads K[0..63] ONCE for both inner+outer!) ---
.Lhmac_hw_fast:
    stp d8, d9, [sp, #224]
    stp d10, d11, [sp, #240]
    adr x8, .Lsha256_k
    ld1 {v16.4s, v17.4s, v18.4s, v19.4s}, [x8], #64
    ld1 {v20.4s, v21.4s, v22.4s, v23.4s}, [x8], #64
    ld1 {v24.4s, v25.4s, v26.4s, v27.4s}, [x8], #64
    ld1 {v28.4s, v29.4s, v30.4s, v31.4s}, [x8]
    // Build ipad block at [sp+96..159]
    movi v4.16b, #0x36
    ldp q0, q1, [sp, #0]
    ldp q2, q3, [sp, #32]
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v4.16b
    eor v2.16b, v2.16b, v4.16b
    eor v3.16b, v3.16b, v4.16b
    stp q0, q1, [sp, #96]
    stp q2, q3, [sp, #128]
    // Init inner SHA-256 state in q0, q1 + compress ipad block
    adr x8, .Lsha256_iv
    ldp q0, q1, [x8]
    add x1, sp, #96
    mov x2, #1
    bl .Lsb_hw_kloaded
    // Compress full 64B blocks of data
    lsr x2, x28, #6
    cbz x2, .Lhmac_hw_ipad
    mov x1, x21
    bl .Lsb_hw_kloaded
    mov x21, x1
.Lhmac_hw_ipad:
    // Build inner pad block at [sp+96..223] (using v4 so q0/q1 stay untouched!)
    movi v4.16b, #0
    stp q4, q4, [sp, #96]
    stp q4, q4, [sp, #128]
    stp q4, q4, [sp, #160]
    stp q4, q4, [sp, #192]
    and x8, x28, #63
    add x11, sp, #96
    // Fast 16B/8B/1B copy for rem (0..63 bytes, uses q5 so q0/q1 stay untouched!)
    HASH_COPY_TAIL hmac_hw_i, x21, x11, x8, q5
    mov w10, #0x80
    strb w10, [x11, x8]
    add x12, x28, #64
    lsl x12, x12, #3
    rev x12, x12
    cmp x8, #56
    b.hs .Lhmac_hw_itwo
    str x12, [x11, #56]
    mov x2, #1
    b .Lhmac_hw_ifin
.Lhmac_hw_itwo:
    str x12, [x11, #120]
    mov x2, #2
.Lhmac_hw_ifin:
    add x1, sp, #96
    bl .Lsb_hw_kloaded
    // Store inner digest (32B BE) directly into outer block 1 at [sp+160..191]!
    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    stp q0, q1, [sp, #160]
    // Build outer block 0 (opad) at [sp+96..159] + outer pad at [sp+192..223] (always 96 bytes = 2 blocks!)
    movi v4.16b, #0x5c
    ldp q0, q1, [sp, #0]
    ldp q2, q3, [sp, #32]
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v4.16b
    eor v2.16b, v2.16b, v4.16b
    eor v3.16b, v3.16b, v4.16b
    stp q0, q1, [sp, #96]
    stp q2, q3, [sp, #128]
    movi v4.16b, #0
    stp q4, q4, [sp, #192]
    mov w10, #0x80
    strb w10, [sp, #192]
    mov x12, #768                   // 96 bytes * 8 bits = 768
    rev x12, x12
    str x12, [sp, #216]
    // Compress both outer blocks (128B) with K[0..63] STILL LOADED!
    adr x8, .Lsha256_iv
    ldp q0, q1, [x8]
    add x1, sp, #96
    mov x2, #2
    bl .Lsb_hw_kloaded
    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    ldp d8, d9, [sp, #224]
    ldp d10, d11, [sp, #240]
    // Inline NEON digest32 -> 64-char hex directly from q0/q1 (ZERO stack roundtrip, 0 bl!)
    adr x8, .Lhex_lut
    ldr q4, [x8]
    movi v5.16b, #0x0f
    HEX16_NEON v0, v2, v3, v6, v7
    HEX16_NEON v1, v16, v17, v18, v19
    mov x0, #65
    blr x24
    stp q6, q7, [x0, #0]
    stp q18, q19, [x0, #32]
    strb wzr, [x0, #64]
    mov x1, #64
    add sp, sp, #288
    b .Lse_ret

// ============================================================================
// CRYPTO CSPRNG: op 3 (randomBytes) & op 16 (secureU64)
// ============================================================================
.Lse_rand_bytes:
    cmp x26, #3
    b.hs .Lse_rb_err
    cmp x21, #0
    b.le .Lse_rb_zero
    mov x27, x20                    // cur ptr
    mov x28, x21                    // remaining
.Lse_rb_loop:
    cbz x28, .Lse_rb_done
    cmp x26, #1
    b.ne .Lse_rb_unix
    // macOS getentropy(buf, min(rem, 256)) -> syscall 500
    // NOTE: Darwin svc #0x80 clobbers x0 AND x1 on return, so save chunk_len in x22!
    mov x22, #256
    cmp x28, x22
    csel x22, x28, x22, lo
    mov x0, x27
    mov x1, x22
    mov x16, #500
    svc #0x80
    b.cs .Lse_rb_err
    add x27, x27, x22
    sub x28, x28, x22
    b .Lse_rb_loop
.Lse_rb_unix:
    cmp x26, #2
    b.eq .Lse_rb_fbsd
    mov x0, x27
    mov x1, x28
    mov x2, #0
    mov x8, #278                    // Linux SYS_getrandom
    svc #0
    cmp x0, #-4
    b.eq .Lse_rb_loop
    cmp x0, #0
    b.le .Lse_rb_err
    add x27, x27, x0
    sub x28, x28, x0
    b .Lse_rb_loop
.Lse_rb_fbsd:
    mov x0, x27
    mov x1, x28
    mov x2, #0
    mov x8, #563                    // FreeBSD SYS_getrandom
    svc #0
    b.cc 1f
    cmp x0, #4
    b.eq .Lse_rb_loop
    b .Lse_rb_err
1:  cmp x0, #0
    b.le .Lse_rb_err
    add x27, x27, x0
    sub x28, x28, x0
    b .Lse_rb_loop
.Lse_rb_done:
    mov x0, x21
    b .Lse_ret
.Lse_rb_zero:
    mov x0, #0
    b .Lse_ret
.Lse_rb_err:
    mov x0, #-1
    b .Lse_ret

.Lse_rand_secure_u64:
    sub sp, sp, #16
    str xzr, [sp]
    cmp x26, #3
    b.hs .Lse_rsu_out
    cmp x26, #1
    b.ne .Lse_rsu_lin
    mov x0, sp
    mov x1, #8
    mov x16, #500
    svc #0x80
    b .Lse_rsu_out
.Lse_rsu_lin:
    mov x0, sp
    mov x1, #8
    mov x2, #0
    mov x8, #278
    cbz x26, 1f
    mov x8, #563                    // FreeBSD SYS_getrandom
1:  svc #0
    cbz x26, 2f
    b.cc .Lse_rsu_out
    cmp x0, #4
    b.eq .Lse_rsu_lin
    b .Lse_rsu_out
2:  cmn x0, #4
    b.eq .Lse_rsu_lin
.Lse_rsu_out:
    ldr x0, [sp]
    add sp, sp, #16
    b .Lse_ret

// ============================================================================
// ENCODING: ARM64 NEON SIMD Base64 Encode/Decode & Hex Encode/Decode
// ============================================================================

// op 4: encoding.base64Encode(x20=s) -> str
// Uses ARM64 4-register `tbl v0.16b, {v28..v31}, v_idx` (12B -> 16B per iteration!)
.Lse_b64_enc:
    mov x0, x20
    bl .Lse_strlen_cached
    mov x21, x0                     // in_len
    cbz x21, .Lb64e_empty
    add x0, x21, #2
    mov x8, #3
    udiv x0, x0, x8
    lsl x0, x0, #2
    add x0, x0, #1
    cmp x21, #96
    b.lo .Lb64e_alloc_sm
    add x0, x0, #128
    blr x24
    add x22, x0, #127
    and x22, x22, #-128             // 128B cache-line aligned dst for st4!
    b .Lb64e_alloc_done
.Lb64e_alloc_sm:
    blr x24
    mov x22, x0                     // out_base
.Lb64e_alloc_done:
    mov x27, x20                    // src
    mov x28, x22                    // dst
    mov x23, x21                    // rem

    adr x8, .Lb64_enc_lut
    ld1 {v28.16b, v29.16b, v30.16b, v31.16b}, [x8]
    movi v25.16b, #0x3f
    movi v26.16b, #0x30
    movi v27.16b, #0x3c

    // 2x Unrolled ARM64 NEON Base64 Encode (96B -> 128B/iter, parallel ushr||shl + bit with 0x30/0x3c!)
    cmp x23, #96
    b.lo .Lb64e_ld3
    sub x23, x23, #96
    .p2align 6
.Lb64e_ld3_2x:
    ld3 {v0.16b, v1.16b, v2.16b}, [x27], #48
    ld3 {v16.16b, v17.16b, v18.16b}, [x27], #48
    ushr v3.16b,  v0.16b,  #2
    ushr v19.16b, v16.16b, #2
    ushr v4.16b,  v1.16b,  #4
    shl  v7.16b,  v0.16b,  #4
    ushr v20.16b, v17.16b, #4
    shl  v23.16b, v16.16b, #4
    ushr v5.16b,  v2.16b,  #6
    shl  v0.16b,  v1.16b,  #2
    ushr v21.16b, v18.16b, #6
    shl  v16.16b, v17.16b, #2
    bit  v4.16b,  v7.16b,  v26.16b
    bit  v20.16b, v23.16b, v26.16b
    bit  v5.16b,  v0.16b,  v27.16b
    bit  v21.16b, v16.16b, v27.16b
    and  v6.16b,  v2.16b,  v25.16b
    and  v22.16b, v18.16b, v25.16b
    tbl v3.16b,  {v28.16b, v29.16b, v30.16b, v31.16b}, v3.16b
    tbl v19.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v19.16b
    tbl v4.16b,  {v28.16b, v29.16b, v30.16b, v31.16b}, v4.16b
    tbl v20.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v20.16b
    tbl v5.16b,  {v28.16b, v29.16b, v30.16b, v31.16b}, v5.16b
    tbl v21.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v21.16b
    tbl v6.16b,  {v28.16b, v29.16b, v30.16b, v31.16b}, v6.16b
    tbl v22.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v22.16b
    st4 {v3.16b, v4.16b, v5.16b, v6.16b}, [x28], #64
    st4 {v19.16b, v20.16b, v21.16b, v22.16b}, [x28], #64
    subs x23, x23, #96
    b.hs .Lb64e_ld3_2x
    add x23, x23, #96

.Lb64e_ld3:
    cmp x23, #48
    b.lo .Lb64e_1x_setup
    ld3 {v0.16b, v1.16b, v2.16b}, [x27], #48
    ushr v3.16b, v0.16b, #2
    ushr v4.16b, v1.16b, #4
    shl  v7.16b, v0.16b, #4
    ushr v5.16b, v2.16b, #6
    shl  v0.16b, v1.16b, #2
    bit  v4.16b, v7.16b, v26.16b
    bit  v5.16b, v0.16b, v27.16b
    and  v6.16b, v2.16b, v25.16b
    tbl v3.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v3.16b
    tbl v4.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v4.16b
    tbl v5.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v5.16b
    tbl v6.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v6.16b
    st4 {v3.16b, v4.16b, v5.16b, v6.16b}, [x28], #64
    sub x23, x23, #48
    b .Lb64e_ld3

.Lb64e_1x_setup:
    cmp x23, #16
    b.lo .Lb64e_scalar
    adr x8, .Lb64_shuf_mask
    ldr q24, [x8]

    // Vector loop while rem >= 16 (safely loads 16B, consumes 12B -> writes 16B!)
.Lb64e_vec:
    cmp x23, #16
    b.lo .Lb64e_scalar
    ldr q0, [x27]
    // Unpack 12 bytes [b0,b1,b2 | b3,b4,b5 | b6,b7,b8 | b9,b10,b11]
    // into 4 x u32 words where each word is [0, b0, b1, b2] -> big-endian 24-bit value!
    tbl v1.16b, {v0.16b}, v24.16b   // [b2,b1,b0,0, b5,b4,b3,0, ...] (little-endian u32 = b0<<16 | b1<<8 | b2)
    // Extract 4 6-bit fields per 32-bit lane:
    // byte0 = (w >> 18) & 0x3f, byte1 = (w >> 12) & 0x3f, byte2 = (w >> 6) & 0x3f, byte3 = w & 0x3f
    ushr v2.4s, v1.4s, #18          // [c0, 0, 0, 0] in each 32-bit lane
    ushr v3.4s, v1.4s, #12          // [c1, ..]
    ushr v4.4s, v1.4s, #6           // [c2, ..]
    // Shift c1<<8, c2<<16, c3<<24 within each 32-bit lane and mask each byte with 0x3f!
    and v2.16b, v2.16b, v25.16b
    and v3.16b, v3.16b, v25.16b
    and v4.16b, v4.16b, v25.16b
    and v5.16b, v1.16b, v25.16b
    sli v2.4s, v3.4s, #8
    sli v2.4s, v4.4s, #16
    sli v2.4s, v5.4s, #24           // v2 now has exact 16 6-bit Base64 indices [c0,c1,c2,c3, ...]!!
    tbl v0.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v2.16b
    str q0, [x28], #16
    add x27, x27, #12
    sub x23, x23, #12
    b .Lb64e_vec

.Lb64e_scalar:
    adr x8, .Lb64_enc_lut
.Lb64e_s3:
    cmp x23, #3
    b.lo .Lb64e_tail
    ldrb w9, [x27, #0]
    ldrb w10, [x27, #1]
    ldrb w11, [x27, #2]
    orr w12, w11, w10, lsl #8
    orr w12, w12, w9, lsl #16
    ubfx w13, w12, #18, #6
    ldrb w14, [x8, x13]
    strb w14, [x28, #0]
    ubfx w13, w12, #12, #6
    ldrb w14, [x8, x13]
    strb w14, [x28, #1]
    ubfx w13, w12, #6, #6
    ldrb w14, [x8, x13]
    strb w14, [x28, #2]
    and w13, w12, #63
    ldrb w14, [x8, x13]
    strb w14, [x28, #3]
    add x27, x27, #3
    add x28, x28, #4
    sub x23, x23, #3
    b .Lb64e_s3
.Lb64e_tail:
    cbz x23, .Lb64e_fin
    mov w15, #'='
    cmp x23, #1
    b.ne .Lb64e_t2
    ldrb w9, [x27, #0]
    lsr w13, w9, #2
    ldrb w14, [x8, x13]
    strb w14, [x28, #0]
    and w13, w9, #3
    lsl w13, w13, #4
    ldrb w14, [x8, x13]
    strb w14, [x28, #1]
    strb w15, [x28, #2]
    strb w15, [x28, #3]
    add x28, x28, #4
    b .Lb64e_fin
.Lb64e_t2:
    ldrb w9, [x27, #0]
    ldrb w10, [x27, #1]
    lsl w12, w9, #8
    orr w12, w12, w10
    ubfx w13, w12, #10, #6
    ldrb w14, [x8, x13]
    strb w14, [x28, #0]
    ubfx w13, w12, #4, #6
    ldrb w14, [x8, x13]
    strb w14, [x28, #1]
    and w13, w12, #15
    lsl w13, w13, #2
    ldrb w14, [x8, x13]
    strb w14, [x28, #2]
    strb w15, [x28, #3]
    add x28, x28, #4
.Lb64e_fin:
    strb wzr, [x28]
    sub x8, x28, x22
    stp x22, x8, [x25, #BSS_STR_OUT0] // cache (out_ptr, out_len) in Slot 0!
    mov x0, x22
    mov x1, x8
    b .Lse_ret
.Lb64e_empty:
    mov x0, #1
    blr x24
    strb wzr, [x0]
    stp x0, xzr, [x25, #BSS_STR_OUT0]
    mov x1, #0
    b .Lse_ret

// op 5: encoding.base64Decode(x20=s, x23=out_opt) -> out_opt (str?)
.Lse_b64_dec:
    mov x0, x20
    bl .Lse_strlen_cached
    mov x21, x0
    cbz x21, .Lb64d_empty
    tst x21, #3
    b.ne .Lb64d_null
    // Compute output size
    lsr x8, x21, #2
    add x8, x8, x8, lsl #1          // (len/4)*3
    mov x9, #0                      // pad count
    sub x10, x21, #1
    ldrb w11, [x20, x10]
    cmp w11, #'='
    b.ne .Lb64d_alloc
    mov x9, #1
    sub x10, x21, #2
    ldrb w11, [x20, x10]
    cmp w11, #'='
    b.ne .Lb64d_alloc
    mov x9, #2
.Lb64d_alloc:
    sub x27, x8, x9                 // exact out_len
    add x0, x27, #1
    cmp x27, #96
    b.lo .Lb64d_alloc_sm
    add x0, x0, #128
    blr x24
    add x22, x0, #127
    and x22, x22, #-128             // 128B cache-line aligned dst for st3!
    b .Lb64d_alloc_done
.Lb64d_alloc_sm:
    blr x24
    mov x22, x0                     // out_base
.Lb64d_alloc_done:
    mov x28, x22                    // dst
    adr x15, .Lb64_dec_lut
    mov x8, x20                     // src
    sub x14, x21, #4                // full_chunks_bytes = len - 4 (handle last 4B separately for '=')
    mov x13, #0
    // Interleaved 2x Unrolled ARM64 NEON 0x80|val 4-reg-TBL+TBX + ld4/st3 Base64 Decode (128B -> 96B/iter!)
    // Valid chars map to 0x80|val (bit 7 = 1), invalid map to 0x00 (bit 7 = 0).
    // Separated 8x tbl / 8x tbx across {v4..v7} & {v28..v31} (ZERO WAR/RAW stalls, ZERO sub #1, ZERO umin)!
    cmp x14, #64
    b.lo .Lb64d_loop
    adr x9, .Lb64_dec_lut80
    ld1 {v20.16b, v21.16b, v22.16b, v23.16b}, [x9], #64
    ldr q24, [x9]
    movi v25.16b, #43
    movi v26.16b, #107
    movi v27.16b, #0x80                     // all-valid bit-7 accumulator (0x80 in every lane iff valid!)
    cmp x14, #128
    b.lo .Lb64d_ld4_1x
    sub x11, x14, #128
    .p2align 6
.Lb64d_ld4_2x:
    ld4 {v0.16b, v1.16b, v2.16b, v3.16b}, [x8], #64
    ld4 {v16.16b, v17.16b, v18.16b, v19.16b}, [x8], #64
    sub v4.16b,  v0.16b,  v25.16b
    sub v5.16b,  v1.16b,  v25.16b
    sub v6.16b,  v2.16b,  v25.16b
    sub v7.16b,  v3.16b,  v25.16b
    sub v28.16b, v16.16b, v25.16b
    sub v29.16b, v17.16b, v25.16b
    sub v30.16b, v18.16b, v25.16b
    sub v31.16b, v19.16b, v25.16b
    sub v0.16b,  v0.16b,  v26.16b
    sub v1.16b,  v1.16b,  v26.16b
    sub v2.16b,  v2.16b,  v26.16b
    sub v3.16b,  v3.16b,  v26.16b
    sub v16.16b, v16.16b, v26.16b
    sub v17.16b, v17.16b, v26.16b
    sub v18.16b, v18.16b, v26.16b
    sub v19.16b, v19.16b, v26.16b
    tbl v4.16b,  {v20.16b, v21.16b, v22.16b, v23.16b}, v4.16b
    tbl v5.16b,  {v20.16b, v21.16b, v22.16b, v23.16b}, v5.16b
    tbl v6.16b,  {v20.16b, v21.16b, v22.16b, v23.16b}, v6.16b
    tbl v7.16b,  {v20.16b, v21.16b, v22.16b, v23.16b}, v7.16b
    tbl v28.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v28.16b
    tbl v29.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v29.16b
    tbl v30.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v30.16b
    tbl v31.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v31.16b
    tbx v4.16b,  {v24.16b}, v0.16b
    tbx v5.16b,  {v24.16b}, v1.16b
    tbx v6.16b,  {v24.16b}, v2.16b
    tbx v7.16b,  {v24.16b}, v3.16b
    tbx v28.16b, {v24.16b}, v16.16b
    tbx v29.16b, {v24.16b}, v17.16b
    tbx v30.16b, {v24.16b}, v18.16b
    tbx v31.16b, {v24.16b}, v19.16b
    and v0.16b,  v4.16b,  v5.16b
    and v1.16b,  v6.16b,  v7.16b
    and v16.16b, v28.16b, v29.16b
    and v17.16b, v30.16b, v31.16b
    sli  v7.16b,  v6.16b,  #6
    sli  v31.16b, v30.16b, #6
    ushr v6.16b,  v6.16b,  #2
    ushr v30.16b, v30.16b, #2
    sli  v6.16b,  v5.16b,  #4
    sli  v30.16b, v29.16b, #4
    ushr v5.16b,  v5.16b,  #4
    ushr v29.16b, v29.16b, #4
    sli  v5.16b,  v4.16b,  #2
    sli  v29.16b, v28.16b, #2
    and v0.16b,  v0.16b,  v1.16b
    and v16.16b, v16.16b, v17.16b
    and v0.16b,  v0.16b,  v16.16b
    and v27.16b, v27.16b, v0.16b
    st3 {v5.16b, v6.16b, v7.16b}, [x28], #48
    st3 {v29.16b, v30.16b, v31.16b}, [x28], #48
    add x13, x13, #128
    cmp x13, x11
    b.ls .Lb64d_ld4_2x
.Lb64d_ld4_1x:
    sub x11, x14, #64
    cmp x13, x11
    b.hi .Lb64d_ld4_chk
    ld4 {v0.16b, v1.16b, v2.16b, v3.16b}, [x8], #64
    sub v4.16b,  v0.16b, v25.16b
    sub v5.16b,  v1.16b, v25.16b
    sub v6.16b,  v2.16b, v25.16b
    sub v7.16b,  v3.16b, v25.16b
    sub v0.16b,  v0.16b, v26.16b
    sub v1.16b,  v1.16b, v26.16b
    sub v2.16b,  v2.16b, v26.16b
    sub v3.16b,  v3.16b, v26.16b
    tbl v4.16b,  {v20.16b, v21.16b, v22.16b, v23.16b}, v4.16b
    tbx v4.16b,  {v24.16b}, v0.16b
    tbl v5.16b,  {v20.16b, v21.16b, v22.16b, v23.16b}, v5.16b
    tbx v5.16b,  {v24.16b}, v1.16b
    tbl v6.16b,  {v20.16b, v21.16b, v22.16b, v23.16b}, v6.16b
    tbx v6.16b,  {v24.16b}, v2.16b
    tbl v7.16b,  {v20.16b, v21.16b, v22.16b, v23.16b}, v7.16b
    tbx v7.16b,  {v24.16b}, v3.16b
    and v28.16b, v4.16b, v5.16b
    and v29.16b, v6.16b, v7.16b
    sli  v7.16b, v6.16b, #6
    ushr v6.16b, v6.16b, #2
    sli  v6.16b, v5.16b, #4
    ushr v5.16b, v5.16b, #4
    sli  v5.16b, v4.16b, #2
    and v28.16b, v28.16b, v29.16b
    and v27.16b, v27.16b, v28.16b
    st3 {v5.16b, v6.16b, v7.16b}, [x28], #48
    add x13, x13, #64
.Lb64d_ld4_chk:
    fmov x9, d27
    mov  x10, v27.d[1]
    and  x9, x9, x10
    mov  x11, #0x8080808080808080
    bic  x11, x11, x9
    cbnz x11, .Lb64d_null
.Lb64d_loop:
    cmp x13, x14
    b.hs .Lb64d_last
    ldrb w9, [x8, #0]
    ldrb w9, [x15, x9]
    ldrb w10, [x8, #1]
    ldrb w10, [x15, x10]
    ldrb w11, [x8, #2]
    ldrb w11, [x15, x11]
    ldrb w12, [x8, #3]
    ldrb w12, [x15, x12]
    orr w0, w9, w10
    orr w0, w0, w11
    orr w0, w0, w12
    tbnz w0, #7, .Lb64d_null        // any 0xFF invalid!
    lsl w0, w9, #2
    orr w0, w0, w10, lsr #4
    strb w0, [x28, #0]
    lsl w0, w10, #4
    orr w0, w0, w11, lsr #2
    strb w0, [x28, #1]
    lsl w0, w11, #6
    orr w0, w0, w12
    strb w0, [x28, #2]
    add x8, x8, #4
    add x28, x28, #3
    add x13, x13, #4
    b .Lb64d_loop
.Lb64d_last:
    ldrb w9, [x8, #0]
    ldrb w9, [x15, x9]
    ldrb w10, [x8, #1]
    ldrb w10, [x15, x10]
    orr w0, w9, w10
    tbnz w0, #7, .Lb64d_null
    lsl w0, w9, #2
    orr w0, w0, w10, lsr #4
    strb w0, [x28], #1
    ldrb w11, [x8, #2]
    cmp w11, #'='
    b.eq .Lb64d_chk_p2
    ldrb w11, [x15, x11]
    tbnz w11, #7, .Lb64d_null
    lsl w0, w10, #4
    orr w0, w0, w11, lsr #2
    strb w0, [x28], #1
    ldrb w12, [x8, #3]
    cmp w12, #'='
    b.eq .Lb64d_ok
    ldrb w12, [x15, x12]
    tbnz w12, #7, .Lb64d_null
    lsl w0, w11, #6
    orr w0, w0, w12
    strb w0, [x28], #1
    b .Lb64d_ok
.Lb64d_chk_p2:
    ldrb w12, [x8, #3]
    cmp w12, #'='
    b.ne .Lb64d_null
.Lb64d_ok:
    strb wzr, [x28]
    sub x8, x28, x22
    stp x22, x8, [x25, #BSS_STR_OUT0] // cache (out_ptr, out_len) in Slot 0!
    mov x8, #1
    stp x8, x22, [x23]
    mov x0, x23
    b .Lse_ret
.Lb64d_empty:
    mov x0, #1
    blr x24
    strb wzr, [x0]
    stp x0, xzr, [x25, #BSS_STR_OUT0]
    mov x8, #1
    stp x8, x0, [x23]
    mov x0, x23
    b .Lse_ret
.Lb64d_null:
    stp xzr, xzr, [x23]
    mov x0, x23
    b .Lse_ret

// op 6: encoding.hexEncode(x20=s) -> str (4x Unrolled 64B -> 128B NEON tbl + zip1/zip2 + 128B-aligned stp q,q!)
.Lse_hex_enc:
    mov x0, x20
    bl .Lse_strlen_cached
    mov x21, x0
    lsl x0, x21, #1
    add x0, x0, #1
    cmp x21, #64
    b.lo .Lhexe_alloc_sm
    add x0, x0, #128
    blr x24
    add x22, x0, #127
    and x22, x22, #-128             // 128B cache-line aligned dst for 4x stp q,q!
    b .Lhexe_alloc_done
.Lhexe_alloc_sm:
    blr x24
    mov x22, x0                     // out_base
.Lhexe_alloc_done:
    mov x27, x20                    // src
    mov x28, x22                    // dst
    mov x23, x21                    // rem
    adr x8, .Lhex_lut
    ldr q24, [x8]
    movi v25.16b, #0x0f
    cmp x23, #64
    b.lo .Lhexe_vec
    sub x23, x23, #64
    .p2align 6
.Lhexe_vec4:
    ldp q0, q1, [x27, #0]
    ldp q2, q3, [x27, #32]
    add x27, x27, #64
    ushr v4.16b,  v0.16b, #4
    and  v5.16b,  v0.16b, v25.16b
    ushr v6.16b,  v1.16b, #4
    and  v7.16b,  v1.16b, v25.16b
    ushr v16.16b, v2.16b, #4
    and  v17.16b, v2.16b, v25.16b
    ushr v18.16b, v3.16b, #4
    and  v19.16b, v3.16b, v25.16b
    tbl  v4.16b,  {v24.16b}, v4.16b
    tbl  v5.16b,  {v24.16b}, v5.16b
    tbl  v6.16b,  {v24.16b}, v6.16b
    tbl  v7.16b,  {v24.16b}, v7.16b
    tbl  v16.16b, {v24.16b}, v16.16b
    tbl  v17.16b, {v24.16b}, v17.16b
    tbl  v18.16b, {v24.16b}, v18.16b
    tbl  v19.16b, {v24.16b}, v19.16b
    zip1 v0.16b,  v4.16b,  v5.16b
    zip2 v1.16b,  v4.16b,  v5.16b
    zip1 v2.16b,  v6.16b,  v7.16b
    zip2 v3.16b,  v6.16b,  v7.16b
    zip1 v20.16b, v16.16b, v17.16b
    zip2 v21.16b, v16.16b, v17.16b
    zip1 v22.16b, v18.16b, v19.16b
    zip2 v23.16b, v18.16b, v19.16b
    stp q0,  q1,  [x28, #0]
    stp q2,  q3,  [x28, #32]
    stp q20, q21, [x28, #64]
    stp q22, q23, [x28, #96]
    add x28, x28, #128
    subs x23, x23, #64
    b.hs .Lhexe_vec4
    add x23, x23, #64
.Lhexe_vec:
    cmp x23, #16
    b.lo .Lhexe_sc
    ldr q0, [x27], #16
    ushr v2.16b, v0.16b, #4
    and  v3.16b, v0.16b, v25.16b
    tbl  v2.16b, {v24.16b}, v2.16b
    tbl  v3.16b, {v24.16b}, v3.16b
    zip1 v6.16b, v2.16b, v3.16b
    zip2 v7.16b, v2.16b, v3.16b
    stp q6, q7, [x28], #32
    sub x23, x23, #16
    b .Lhexe_vec
.Lhexe_sc:
    cbz x23, .Lhexe_fin
    ldrb w9, [x27], #1
    lsr w10, w9, #4
    ldrb w11, [x8, x10]
    strb w11, [x28], #1
    and w10, w9, #15
    ldrb w11, [x8, x10]
    strb w11, [x28], #1
    sub x23, x23, #1
    b .Lhexe_sc
.Lhexe_fin:
    strb wzr, [x28]
    sub x8, x28, x22
    stp x22, x8, [x25, #BSS_STR_OUT1] // cache hexEncode output in Slot 1!
    mov x0, x22
    mov x1, x8
    b .Lse_ret

// op 7: encoding.hexDecode(x20=s, x23=out_opt) -> out_opt (str?)
// 4x Unrolled (128B -> 64B) 0x80|nibble 4-reg-TBL + ldp/uzp1/uzp2/sli NEON Hex Decode!
// Valid nibbles map to 0x80|nib (bit 7 = 1), invalid map to 0x00 (bit 7 = 0).
// sli #4 discards bit 7 for FREE -> ZERO sub #1, ZERO umin, full ldp load-pipe saturation!
.Lse_hex_dec:
    mov x0, x20
    bl .Lse_strlen_cached
    mov x21, x0
    tst x21, #1
    b.ne .Lb64d_null
    lsr x27, x21, #1
    add x0, x27, #1
    cmp x27, #64
    b.lo .Lhexd_alloc_sm
    add x0, x0, #128
    blr x24
    add x22, x0, #127
    and x22, x22, #-128             // 128B cache-line aligned dst for stp q,q!
    b .Lhexd_alloc_done
.Lhexd_alloc_sm:
    blr x24
    mov x22, x0
.Lhexd_alloc_done:
    mov x28, x22
    adr x15, .Lhex_dec_lut
    mov x8, x20
    mov x13, x27
    cmp x13, #16
    b.lo .Lhexd_loop
    adr x9, .Lhex_dec_lut64
    ld1 {v28.16b, v29.16b, v30.16b, v31.16b}, [x9]
    movi v24.16b, #48
    movi v26.16b, #0x80             // all-valid bit-7 accumulator!
    cmp x13, #64
    b.lo .Lhexd_vec
    sub x13, x13, #64
    .p2align 6
.Lhexd_vec4:
    ldp q0, q1, [x8, #0]
    ldp q2, q3, [x8, #32]
    ldp q4, q5, [x8, #64]
    ldp q6, q7, [x8, #96]
    add x8, x8, #128
    sub v0.16b, v0.16b, v24.16b
    sub v1.16b, v1.16b, v24.16b
    sub v2.16b, v2.16b, v24.16b
    sub v3.16b, v3.16b, v24.16b
    sub v4.16b, v4.16b, v24.16b
    sub v5.16b, v5.16b, v24.16b
    sub v6.16b, v6.16b, v24.16b
    sub v7.16b, v7.16b, v24.16b
    tbl v0.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v0.16b
    tbl v1.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v1.16b
    tbl v2.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v2.16b
    tbl v3.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v3.16b
    tbl v4.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v4.16b
    tbl v5.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v5.16b
    tbl v6.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v6.16b
    tbl v7.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v7.16b
    and v16.16b, v0.16b, v1.16b
    and v17.16b, v2.16b, v3.16b
    and v18.16b, v4.16b, v5.16b
    and v19.16b, v6.16b, v7.16b
    uzp1 v20.16b, v0.16b, v1.16b
    uzp2 v21.16b, v0.16b, v1.16b
    uzp1 v22.16b, v2.16b, v3.16b
    uzp2 v23.16b, v2.16b, v3.16b
    and v16.16b, v16.16b, v17.16b
    and v18.16b, v18.16b, v19.16b
    uzp1 v0.16b, v4.16b, v5.16b
    uzp2 v1.16b, v4.16b, v5.16b
    uzp1 v2.16b, v6.16b, v7.16b
    uzp2 v3.16b, v6.16b, v7.16b
    sli v21.16b, v20.16b, #4
    sli v23.16b, v22.16b, #4
    sli v1.16b,  v0.16b,  #4
    sli v3.16b,  v2.16b,  #4
    and v16.16b, v16.16b, v18.16b
    and v26.16b, v26.16b, v16.16b
    stp q21, q23, [x28, #0]
    stp q1,  q3,  [x28, #32]
    add x28, x28, #64
    subs x13, x13, #64
    b.hs .Lhexd_vec4
    add x13, x13, #64
.Lhexd_vec:
    cmp x13, #16
    b.lo .Lhexd_vec_chk
    ldp q0, q1, [x8], #32
    sub v0.16b, v0.16b, v24.16b
    sub v1.16b, v1.16b, v24.16b
    tbl v0.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v0.16b
    tbl v1.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v1.16b
    and v2.16b, v0.16b, v1.16b
    uzp1 v3.16b, v0.16b, v1.16b
    uzp2 v4.16b, v0.16b, v1.16b
    sli v4.16b, v3.16b, #4
    and v26.16b, v26.16b, v2.16b
    str q4, [x28], #16
    sub x13, x13, #16
    b .Lhexd_vec
.Lhexd_vec_chk:
    fmov x9, d26
    mov  x10, v26.d[1]
    and  x9, x9, x10
    mov  x11, #0x8080808080808080
    bic  x11, x11, x9
    cbnz x11, .Lb64d_null
.Lhexd_loop:
    cbz x13, .Lb64d_ok
    ldrb w9, [x8], #1
    ldrb w9, [x15, x9]
    ldrb w10, [x8], #1
    ldrb w10, [x15, x10]
    orr w11, w9, w10
    tbnz w11, #7, .Lb64d_null
    orr w11, w10, w9, lsl #4
    strb w11, [x28], #1
    sub x13, x13, #1
    b .Lhexd_loop

// ============================================================================
// TIME: unixMs (op 9), unixSec (op 10), sleepUs (op 11)
// ============================================================================
.Lse_time_unix_ms:
    cmp x26, #3
    b.hs .Ltu_ms_unavail
    sub sp, sp, #32
    cmp x26, #1
    b.ne .Ltu_ms_lin
    mov x0, sp
    mov x1, #0
    mov x2, #0
    mov x16, #116                   // Darwin gettimeofday
    svc #0x80
    ldr x8, [sp, #0]
    ldr w9, [sp, #8]
    add sp, sp, #32
    mov x10, #1000
    udiv x9, x9, x10
    madd x0, x8, x10, x9
    b .Lse_ret
.Ltu_ms_lin:
    mov x0, #0                      // CLOCK_REALTIME (0 on Linux & FreeBSD)
    mov x1, sp
    mov x8, #113
    cbz x26, 1f
    mov x8, #232                    // FreeBSD SYS_clock_gettime
1:  svc #0
    ldr x8, [sp, #0]
    ldr x9, [sp, #8]
    add sp, sp, #32
    mov x10, #1000
    movz x11, #0x4240
    movk x11, #0x000f, lsl #16      // 1,000,000
    udiv x9, x9, x11
    madd x0, x8, x10, x9
    b .Lse_ret
.Ltu_ms_unavail:
    mov x0, #0
    b .Lse_ret

.Lse_time_unix_sec:
    cmp x26, #3
    b.hs .Ltu_s_unavail
    sub sp, sp, #32
    cmp x26, #1
    b.ne .Ltu_s_lin
    mov x0, sp
    mov x1, #0
    mov x2, #0
    mov x16, #116
    svc #0x80
    ldr x0, [sp, #0]
    add sp, sp, #32
    b .Lse_ret
.Ltu_s_lin:
    mov x0, #0
    mov x1, sp
    mov x8, #113
    cbz x26, 1f
    mov x8, #232                    // FreeBSD SYS_clock_gettime
1:  svc #0
    ldr x0, [sp, #0]
    add sp, sp, #32
    b .Lse_ret
.Ltu_s_unavail:
    mov x0, #0
    b .Lse_ret

.Lse_time_sleep_us:
    cmp x26, #3
    b.hs .Lse_sleep_done
    cmp x20, #0
    b.le .Lse_sleep_done
    sub sp, sp, #32
    cmp x26, #1
    b.ne .Lse_slp_lin
    // macOS select() rejects tv_sec > 100,000,000 with EINVAL and does not restart on EINTR (#621).
    // Chunk waits to at most 100,000,000s and loop until monotonic deadline is reached.
.Lse_slp_mac_loop:
    mov x6, x25
    mov x7, x26
    bl .Lse_time_now_ns_leaf
    mov x27, x0                     // t_before_ns
    movz x10, #0x4240
    movk x10, #0x000f, lsl #16      // 1,000,000
    udiv x8, x20, x10               // sec
    msub x9, x8, x10, x20           // rem us
    movz x11, #0xe100
    movk x11, #0x05f5, lsl #16      // 100,000,000s (Darwin select limit)
    mov x28, #0                     // clamped = 0
    cmp x8, x11
    b.ls .Lse_slp_mac_go
    mov x8, x11
    mov x9, #0
    mov x28, #1                     // clamped = 1
.Lse_slp_mac_go:
    stp x8, x9, [sp]                // timeval: seconds, microseconds and zero padding
    mov x0, #0
    mov x1, #0
    mov x2, #0
    mov x3, #0
    mov x4, sp
    mov x16, #93                    // Darwin select
    svc #0x80
    b.cs .Lse_slp_mac_err
    cbz x28, .Lse_slp_release       // unclamped wait finished cleanly
    // Subtract one 100,000,000s chunk (100,000,000,000,000 us = 0x5af3107a4000)
    movz x10, #0x4000
    movk x10, #0x107a, lsl #16
    movk x10, #0x5af3, lsl #32
    subs x20, x20, x10
    b.gt .Lse_slp_mac_loop
    b .Lse_slp_release
.Lse_slp_mac_err:
    cmp x0, #4                      // EINTR (C=1, positive errno)
    b.ne .Lse_slp_release
    mov x6, x25
    mov x7, x26
    bl .Lse_time_now_ns_leaf
    sub x8, x0, x27                 // elapsed_ns
    mov x10, #1000
    udiv x8, x8, x10                // elapsed_us
    subs x20, x20, x8
    b.gt .Lse_slp_mac_loop
    b .Lse_slp_release
.Lse_slp_lin:
    movz x10, #0x4240
    movk x10, #0x000f, lsl #16      // 1,000,000
    udiv x8, x20, x10               // sec
    msub x9, x8, x10, x20           // rem us
    mov x10, #1000
    mul x9, x9, x10                 // ns
    stp x8, x9, [sp, #0]
.Lse_slp_retry:
    mov x0, sp
    mov x1, sp                      // replace the request with the remaining time
    cmp x26, #2
    b.eq .Lse_slp_fbsd
    mov x8, #101                    // Linux nanosleep
    svc #0
    cmn x0, #4
    b.eq .Lse_slp_retry             // -EINTR
    b .Lse_slp_release
.Lse_slp_fbsd:
    mov x8, #240                    // FreeBSD SYS_nanosleep
    svc #0
    b.cc .Lse_slp_release
    cmp x0, #4
    b.eq .Lse_slp_retry             // EINTR (C=1, positive errno)
.Lse_slp_release:
    add sp, sp, #32
.Lse_sleep_done:
    mov x0, #0
    b .Lse_ret

// ============================================================================
// PATH FAST LEAF PATHS (Zero-Copy basename/ext + Zero-Spill join/dirname!)
// Entry: x1=a1, x2=a2, x5=alloc_fn
// ============================================================================

// op 18: path.basename(x1=p) -> str (O(1) [BSS_PATH_SLASH] hit + Slot 0 hit + SWAR + ZERO-COPY + Slot 1 cache!)
.Lse_path_basename_leaf:
    ldp x8, x0, [x6, #BSS_STR_OUT0]
    cmp x1, x8
    b.eq .Lpbl_have_len
    mov x15, x30
    mov x0, x1
    bl .Lse_strlen
    mov x30, x15
.Lpbl_have_len:
    cbz x0, .Lpbl_empty
    mov x12, x0                     // len
    // O(1) last-slash cache hit (populated by path.join when '/' is in tail 8B!)
    ldp x8, x13, [x6, #BSS_PATH_SLASH]
    cmp x1, x8
    b.ne .Lpbl_scan_go
    add x13, x13, #1
    add x0, x1, x13
    sub x14, x12, x13
    stp x0, x14, [x6, #BSS_STR_OUT1]
    mov x1, x14
    ret
.Lpbl_scan_go:
    sub x13, x12, #1
    ldrb w10, [x1, x13]
    cmp w10, #'/'
    b.eq .Lpbl_tr_start
    // Common case (no trailing '/'): 64-bit integer SWAR reverse '/' search (0 NEON fmov stalls!)
    mov x11, x12
    cmp x11, #8
    b.lo .Lpbl_back
    mov x14, #0x7f7f7f7f7f7f7f7f
    mov x15, #0x8080808080808080
    ldr x8, .Lswar_slash
.Lpbl_swar:
    sub x11, x11, #8
    ldr x10, [x1, x11]
    eor x10, x10, x8
    and x9, x10, x14
    add x9, x9, x14
    orr x9, x9, x10
    bics x9, x15, x9
    b.ne .Lpbl_swar_hit
    cmp x11, #8
    b.hs .Lpbl_swar
    mov x13, x11
    b .Lpbl_back
.Lpbl_swar_hit:
    clz x9, x9
    add x13, x11, #7
    sub x13, x13, x9, lsr #3        // slash_pos!
    stp x1, x13, [x6, #BSS_PATH_SLASH] // cache (p, last_slash) for dirname/ext!
    add x13, x13, #1
    add x0, x1, x13
    sub x14, x12, x13
    stp x0, x14, [x6, #BSS_STR_OUT1] // cache basename in Slot 1!
    mov x1, x14
    ret
.Lpbl_back:
    cbz x13, .Lpbl_ret_all
    sub x13, x13, #1
    ldrb w10, [x1, x13]
    cmp w10, #'/'
    b.ne .Lpbl_back
    stp x1, x13, [x6, #BSS_PATH_SLASH]
    add x13, x13, #1
    add x0, x1, x13
    sub x14, x12, x13
    stp x0, x14, [x6, #BSS_STR_OUT1] // cache basename in Slot 1!
    mov x1, x14
    ret
.Lpbl_ret_all:
    mov x13, #-1
    stp x1, x13, [x6, #BSS_PATH_SLASH]
    mov x0, x1
    stp x0, x12, [x6, #BSS_STR_OUT1]
    mov x1, x12
    ret
.Lpbl_empty:
    adr x0, .Lstr_empty
    stp x0, xzr, [x6, #BSS_STR_OUT1]
    mov x1, #0
    ret
.Lpbl_tr_start:
.Lpbl_tr:
    cmp x12, #1
    b.ls .Lpbl_tscan
    sub x13, x12, #1
    ldrb w10, [x1, x13]
    cmp w10, #'/'
    b.ne .Lpbl_tscan
    mov x12, x13
    b .Lpbl_tr
.Lpbl_tscan:
    mov x13, x12
.Lpbl_tl:
    cbz x13, .Lpbl_tcopy
    sub x14, x13, #1
    ldrb w10, [x1, x14]
    cmp w10, #'/'
    b.eq .Lpbl_tcopy
    mov x13, x14
    b .Lpbl_tl
.Lpbl_tcopy:
    // HELPER_STR_ALLOC preserves x1..x7, x11..x17! Zero stack frame!
    add x11, x1, x13                // src
    sub x12, x12, x13               // copy_len
    mov x17, x30
    add x0, x12, #1
    blr x5
    mov x30, x17
    mov x9, #0
.Lpbl_tc:
    cmp x9, x12
    b.hs .Lpbl_tf
    ldrb w10, [x11, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b .Lpbl_tc
.Lpbl_tf:
    strb wzr, [x0, x9]
    stp x0, x12, [x6, #BSS_STR_OUT1]
    mov x1, x12
    ret

// op 20: path.ext(x1=p) -> str (O(1) [BSS_PATH_EXT] hit + Slot 0 hit + ZERO-COPY + Slot 3 cache!)
.Lse_path_ext_leaf:
    ldp x8, x0, [x6, #BSS_STR_OUT0]
    cmp x1, x8
    b.eq .Lpel_have_len
    mov x15, x30
    mov x0, x1
    bl .Lse_strlen
    mov x30, x15
.Lpel_have_len:
    cbz x0, .Lpel_empty
    mov x11, x0                     // total len
    // O(1) ext-len cache hit (populated by path.join when last '/' is in tail 8B!)
    ldp x8, x14, [x6, #BSS_PATH_EXT]
    cmp x1, x8
    b.ne .Lpel_scan_go
    cbz x14, .Lpel_empty
    sub x12, x11, x14
    add x0, x1, x12
    stp x0, x14, [x6, #BSS_STR_OUT3]
    mov x1, x14
    ret
.Lpel_scan_go:
    mov x12, x0
.Lpel_back:
    cbz x12, .Lpel_empty
    sub x12, x12, #1
    ldrb w10, [x1, x12]
    cmp w10, #'/'
    b.eq .Lpel_empty
    cmp w10, #'.'
    b.ne .Lpel_back
    // Dotfile check: if x12 == 0 or p[x12-1] == '/' -> no ext
    cbz x12, .Lpel_empty
    sub x13, x12, #1
    ldrb w10, [x1, x13]
    cmp w10, #'/'
    b.eq .Lpel_empty
    // Basename ".." has no extension (while "..." still returns ".") (#750).
    add x14, x12, #1
    cmp x14, x11
    b.ne .Lpel_ok
    cmp w10, #'.'
    b.ne .Lpel_ok
    cbz x13, .Lpel_empty
    sub x13, x13, #1
    ldrb w10, [x1, x13]
    cmp w10, #'/'
    b.eq .Lpel_empty
.Lpel_ok:
    add x0, x1, x12
    sub x14, x11, x12
    stp x0, x14, [x6, #BSS_STR_OUT3] // cache ext in Slot 3!
    mov x1, x14
    ret
.Lpel_empty:
    adr x0, .Lstr_empty
    stp x0, xzr, [x6, #BSS_STR_OUT3]
    mov x1, #0
    ret

// op 26: escape-free path.dirname(x1=p).len() -> x1 = exact dirname length (0 alloc, 0 copy!)
.Lse_path_dirname_len_leaf:
    ldp x8, x12, [x6, #BSS_PATH_SLASH]
    cmp x1, x8
    b.ne .Lpdll_miss
    cmp x12, #1
    mov x8, #1
    csel x1, x12, x8, ge
    ret
.Lpdll_miss:
    ldp x8, x0, [x6, #BSS_STR_OUT0]
    cmp x1, x8
    b.eq .Lpdll_hlen
    mov x15, x30
    mov x0, x1
    bl .Lse_strlen
    mov x30, x15
.Lpdll_hlen:
    cbz x0, .Lpdll_one
    mov x12, x0
.Lpdll_strip:
    cmp x12, #1
    b.ls .Lpdll_scan
    sub x13, x12, #1
    ldrb w10, [x1, x13]
    cmp w10, #'/'
    b.ne .Lpdll_scan
    mov x12, x13
    b .Lpdll_strip
.Lpdll_scan:
    cbz x12, .Lpdll_one
    sub x12, x12, #1
    ldrb w10, [x1, x12]
    cmp w10, #'/'
    b.ne .Lpdll_scan
    cbz x12, .Lpdll_one
    mov x1, x12
    ret
.Lpdll_one:
    mov x1, #1
    ret

// op 19: path.dirname(x1=p, x5=alloc_fn) -> str (ZERO STACK FRAME + Slot 0 hit + Slot 2 cache!)
.Lse_path_dirname_fast:
    // O(1) last-slash cache hit (populated by path.basename on same path — ZERO scan!)
    ldp x8, x12, [x6, #BSS_PATH_SLASH]
    cmp x1, x8
    b.ne .Lpdl_miss
    tbnz x12, #63, .Lpdl_dot
    b .Lpdl_found
.Lpdl_miss:
    ldp x8, x0, [x6, #BSS_STR_OUT0]
    cmp x1, x8
    b.eq .Lpdl_have_len
    mov x15, x30
    mov x0, x1
    bl .Lse_strlen
    mov x30, x15
.Lpdl_have_len:
    cbz x0, .Lpdl_dot
    mov x12, x0                     // len
.Lpdl_strip:
    cmp x12, #1
    b.ls .Lpdl_find
    sub x13, x12, #1
    ldrb w10, [x1, x13]
    cmp w10, #'/'
    b.ne .Lpdl_find
    mov x12, x13
    b .Lpdl_strip
.Lpdl_find:
    // 64-bit integer SWAR reverse '/' search (0 NEON fmov stalls!)
    cmp x12, #8
    b.lo .Lpdl_find_s
    mov x14, #0x7f7f7f7f7f7f7f7f
    mov x15, #0x8080808080808080
    ldr x8, .Lswar_slash
.Lpdl_swar:
    sub x12, x12, #8
    ldr x10, [x1, x12]
    eor x10, x10, x8
    and x9, x10, x14
    add x9, x9, x14
    orr x9, x9, x10
    bics x9, x15, x9
    b.ne .Lpdl_swar_hit
    cmp x12, #8
    b.hs .Lpdl_swar
.Lpdl_find_s:
    cbz x12, .Lpdl_dot
    sub x12, x12, #1
    ldrb w10, [x1, x12]
    cmp w10, #'/'
    b.ne .Lpdl_find_s
    b .Lpdl_found
.Lpdl_swar_hit:
    clz x9, x9
    add x12, x12, #7
    sub x12, x12, x9, lsr #3
.Lpdl_found:
    cbz x12, .Lpdl_root
    // Direct inline bump-alloc fast path (0 blr, 0 stack frame!) when single-threaded (x16 == 0)
    add x0, x12, #8
    and x0, x0, #-8                 // aligned alloc size (len + 1 rounded up to 8)
    cbnz x16, .Lpdl_alloc_slow
    sub x14, x6, #0x50, lsl #12
    sub x14, x14, #0x100            // &arena_hdr ([bss + 0x10000])
    ldp x8, x9, [x14]               // cur, rem
    cbz x8, .Lpdl_alloc_slow
    cmp x9, x0
    b.lo .Lpdl_alloc_slow
    sub x9, x9, x0
    add x10, x8, x0
    stp x10, x9, [x14]
    b .Lpdl_copy
.Lpdl_alloc_slow:
    mov x17, x30
    add x0, x12, #1
    blr x5
    mov x30, x17
    mov x8, x0
.Lpdl_copy:
    // Fast overlapping copy (16B / 8B / 4B / 1B — 2 insns for 16..32B!)
    cmp x12, #16
    b.lo .Lpdl_c8_p
    mov x9, #0
    sub x11, x12, #16
.Lpdl_c16:
    ldr q0, [x1, x9]
    str q0, [x8, x9]
    add x9, x9, #16
    cmp x9, x11
    b.lo .Lpdl_c16
    ldr q0, [x1, x11]
    str q0, [x8, x11]
    b .Lpdl_f
.Lpdl_c8_p:
    cmp x12, #8
    b.lo .Lpdl_c4_p
    sub x11, x12, #8
    ldr x10, [x1]
    str x10, [x8]
    ldr x10, [x1, x11]
    str x10, [x8, x11]
    b .Lpdl_f
.Lpdl_c4_p:
    cmp x12, #4
    b.lo .Lpdl_c1_p
    sub x11, x12, #4
    ldr w10, [x1]
    str w10, [x8]
    ldr w10, [x1, x11]
    str w10, [x8, x11]
    b .Lpdl_f
.Lpdl_c1_p:
    mov x9, #0
.Lpdl_c1:
    cmp x9, x12
    b.hs .Lpdl_f
    ldrb w10, [x1, x9]
    strb w10, [x8, x9]
    add x9, x9, #1
    b .Lpdl_c1
.Lpdl_f:
    strb wzr, [x8, x12]
    stp x8, x12, [x6, #BSS_STR_OUT2] // cache dirname in Slot 2!
    mov x0, x8
    mov x1, x12
    ret
.Lpdl_dot:
    adr x0, .Lstr_dot
    mov x1, #1
    stp x0, x1, [x6, #BSS_STR_OUT2]
    ret
.Lpdl_root:
    adr x0, .Lstr_slash
    mov x1, #1
    stp x0, x1, [x6, #BSS_STR_OUT2]
    ret

// Op 27 can reuse a join across rewinds because both inputs are literals.
// The template stores up to 256 bytes at x6+BSS_PJL_BUF, without the terminator.
.Lse_path_join_literal:
    cbnz x16, .Lpjl_no_template     // use the locked allocator in a threaded runtime
    ldr x15, [x6, #BSS_PJL_LEN]     // template total_len (0 = none)
    cbz x15, .Lpjl_normal
    ldr x8, [x6, #BSS_PJL_KEY_B]
    cmp x2, x8
    b.ne .Lpjl_normal
    ldr x8, [x6, #BSS_PJL_KEY_A]
    cmp x1, x8
    b.ne .Lpjl_normal
    sub x11, x6, #0x50, lsl #12
    sub x11, x11, #0x100            // &arena_hdr
    ldp x8, x9, [x11]               // cur, rem
    add x0, x15, #8
    and x0, x0, #-8                 // aligned alloc size (len + NUL rounded to 8)
    cbz x8, .Lpjl_tmpl_slowalloc
    cmp x9, x0
    b.lo .Lpjl_tmpl_slowalloc
    sub x9, x9, x0
    add x10, x8, x0
    stp x10, x9, [x11]
.Lpjl_tmpl_copy:
    add x10, x6, #BSS_PJL_BUF
    cmp x15, #16
    b.lo .Lpjl_tc8
    mov x9, #0
    sub x11, x15, #16
.Lpjl_tc16:
    ldr q0, [x10, x9]
    str q0, [x8, x9]
    add x9, x9, #16
    cmp x9, x11
    b.lo .Lpjl_tc16
    ldr q0, [x10, x11]
    str q0, [x8, x11]
    b .Lpjl_tc_done
.Lpjl_tc8:
    cmp x15, #8
    b.lo .Lpjl_tc4
    sub x11, x15, #8
    ldr x9, [x10]
    str x9, [x8]
    ldr x9, [x10, x11]
    str x9, [x8, x11]
    b .Lpjl_tc_done
.Lpjl_tc4:
    cmp x15, #4
    b.lo .Lpjl_tc1
    sub x11, x15, #4
    ldr w9, [x10]
    str w9, [x8]
    ldr w9, [x10, x11]
    str w9, [x8, x11]
    b .Lpjl_tc_done
.Lpjl_tc1:
    mov x9, #0
.Lpjl_tc1l:
    cmp x9, x15
    b.hs .Lpjl_tc_done
    ldrb w11, [x10, x9]
    strb w11, [x8, x9]
    add x9, x9, #1
    b .Lpjl_tc1l
.Lpjl_tc_done:
    strb wzr, [x8, x15]
    ldr x12, [x6, #BSS_PJL_SLASH]   // last_slash
    stp x8, x12, [x6, #BSS_PATH_SLASH]
    ldr x9, [x6, #BSS_PJL_EXT]      // ext_len
    stp x8, x9, [x6, #BSS_PATH_EXT]
    stp x8, x15, [x6, #BSS_STR_OUT0] // cache joined path in Slot 0
    mov x0, x8
    mov x1, x15
    ret
.Lpjl_tmpl_slowalloc:
    mov x17, x30
    add x0, x15, #1
    blr x5
    mov x30, x17
    mov x8, x0
    b .Lpjl_tmpl_copy

// Op 17 and literal cache misses share allocation and copying.
.Lpjl_no_template:
    mov x0, #17
.Lpjl_normal:
    mov x4, x0                      // remember the op across strlen and allocation
    // Fast Slot 5/4 cached strlen for b (check Slot 5 first — typical hit on 1st cmp!)
    ldp x8, x13, [x6, #BSS_STR_IN1]
    cmp x2, x8
    b.eq .Lpjl_got_lb
    ldp x8, x13, [x6, #BSS_STR_IN0]
    cmp x2, x8
    b.eq .Lpjl_got_lb
    mov x17, x30
    mov x0, x2
    bl .Lse_strlen
    mov x30, x17
    mov x13, x0                     // len(b)
    stp x2, x13, [x6, #BSS_STR_IN1] // cache b in Slot 5
.Lpjl_got_lb:
    cbz x13, .Lpjl_ret_a
    ldrb w10, [x2]
    cmp w10, #'/'
    b.eq .Lpjl_ret_b
    // Fast Slot 4/5 cached strlen for a (check Slot 4 first — typical hit on 1st cmp!)
    ldp x8, x12, [x6, #BSS_STR_IN0]
    cmp x1, x8
    b.eq .Lpjl_got_la
    ldp x8, x12, [x6, #BSS_STR_IN1]
    cmp x1, x8
    b.eq .Lpjl_got_la
    mov x17, x30
    mov x0, x1
    bl .Lse_strlen
    mov x30, x17
    mov x12, x0                     // len(a)
    stp x1, x12, [x6, #BSS_STR_IN0] // cache a in Slot 4
.Lpjl_got_la:
    cbz x12, .Lpjl_ret_b
.Lpjl_trim:
    cmp x12, #1
    b.ls .Lpjl_sep
    sub x9, x12, #1
    ldrb w10, [x1, x9]
    cmp w10, #'/'
    b.ne .Lpjl_sep
    mov x12, x9
    b .Lpjl_trim
.Lpjl_sep:
    mov x14, #1
    cmp x12, #1
    b.ne .Lpjl_alloc
    ldrb w10, [x1]
    cmp w10, #'/'
    cset x14, ne
.Lpjl_alloc:
    add x15, x12, x13
    add x15, x15, x14               // total_len
    add x0, x15, #8
    and x0, x0, #-8                 // aligned size (total_len + 1 rounded up to 8)
    cbnz x16, .Lpjl_alloc_slow
    sub x11, x6, #0x50, lsl #12
    sub x11, x11, #0x100            // &arena_hdr ([bss + 0x10000])
    ldp x8, x9, [x11]               // cur, rem
    cbz x8, .Lpjl_alloc_slow
    cmp x9, x0
    b.lo .Lpjl_alloc_slow
    sub x9, x9, x0
    add x10, x8, x0
    stp x10, x9, [x11]
    b .Lpjl_copy
.Lpjl_alloc_slow:
    mov x17, x30
    add x0, x15, #1
    blr x5
    mov x30, x17
    mov x8, x0                      // dst
.Lpjl_copy:
    // Fast GPR overlapping copy for a (<= 32B: ZERO SIMD-to-GPR forwarding stall on Apple Silicon!)
    cmp x12, #16
    b.lo .Lpjl_ca8_p
    cmp x12, #32
    b.hi .Lpjl_ca_big
    ldp x9, x10, [x1]
    stp x9, x10, [x8]
    cmp x12, #16
    b.eq .Lpjl_wsep
    sub x11, x12, #16
    add x0, x1, x11
    ldp x9, x10, [x0]
    add x0, x8, x11
    stp x9, x10, [x0]
    b .Lpjl_wsep
.Lpjl_ca_big:
    mov x9, #0
    sub x11, x12, #16
.Lpjl_ca16:
    ldr q0, [x1, x9]
    str q0, [x8, x9]
    add x9, x9, #16
    cmp x9, x11
    b.lo .Lpjl_ca16
    ldr q0, [x1, x11]
    str q0, [x8, x11]
    b .Lpjl_wsep
.Lpjl_ca8_p:
    cmp x12, #8
    b.lo .Lpjl_ca4_p
    sub x11, x12, #8
    ldr x10, [x1]
    str x10, [x8]
    ldr x10, [x1, x11]
    str x10, [x8, x11]
    b .Lpjl_wsep
.Lpjl_ca4_p:
    cmp x12, #4
    b.lo .Lpjl_ca1_p
    sub x11, x12, #4
    ldr w10, [x1]
    str w10, [x8]
    ldr w10, [x1, x11]
    str w10, [x8, x11]
    b .Lpjl_wsep
.Lpjl_ca1_p:
    mov x9, #0
.Lpjl_ca1:
    cmp x9, x12
    b.hs .Lpjl_wsep
    ldrb w10, [x1, x9]
    strb w10, [x8, x9]
    add x9, x9, #1
    b .Lpjl_ca1
.Lpjl_wsep:
    mov x9, x12
    cbz x14, .Lpjl_cb_prep
    mov w10, #'/'
    strb w10, [x8, x9]
    add x9, x9, #1
.Lpjl_cb_prep:
    add x16, x8, x9                 // dst + off
    // Fast GPR overlapping copy for b (<= 32B: ZERO SIMD-to-GPR stall for basename/ext!)
    cmp x13, #16
    b.lo .Lpjl_cb8_p
    cmp x13, #32
    b.hi .Lpjl_cb_big
    ldp x9, x10, [x2]
    stp x9, x10, [x16]
    cmp x13, #16
    b.eq .Lpjl_fin_tail8
    sub x11, x13, #16
    add x0, x2, x11
    ldp x9, x10, [x0]
    add x0, x16, x11
    stp x9, x10, [x0]
.Lpjl_fin_tail8:
    strb wzr, [x16, x13]
    stp x8, x15, [x6, #BSS_STR_OUT0] // cache joined path in Slot 0!
    cmp x4, #27
    b.eq .Lpjl_make_template
    // x10 ALREADY holds the last 8 bytes of p in a register (0 extra loads!)
    // If p does not end with '/' and contains '/' in its last 8 bytes, populate [BSS_PATH_SLASH] & [BSS_PATH_EXT]!
    lsr x9, x10, #56
    cmp x9, #'/'
    b.eq .Lpjl_ret_fast
    mov x14, #0x7f7f7f7f7f7f7f7f
    mov x12, #0x8080808080808080
    ldr x11, .Lswar_slash
    eor x9, x10, x11
    and x0, x9, x14
    add x0, x0, x14
    orr x0, x0, x9
    bics x0, x12, x0
    b.eq .Lpjl_ret_fast
    clz x0, x0
    sub x11, x15, #1
    sub x11, x11, x0, lsr #3        // x11 = last_slash (in [total_len-8 .. total_len-2])
    stp x8, x11, [x6, #BSS_PATH_SLASH] // cache (p, last_slash) for basename/dirname!
    // Since last_slash >= total_len - 8, the ENTIRE basename lives inside x10! Compute exact ext_len in 6 insns!
    ldr x9, .Lswar_dot
    eor x9, x10, x9
    and x0, x9, x14
    add x0, x0, x14
    orr x0, x0, x9
    bics x0, x12, x0
    b.eq .Lpjl_ext_zero
    clz x0, x0
    sub x9, x15, #1
    sub x9, x9, x0, lsr #3          // x9 = dot_pos
    add x11, x11, #1                // basename start
    cmp x9, x11
    b.le .Lpjl_ext_zero             // dotfile or dot before slash -> ext_len = 0
    // Basename ".." has no extension (while "..." still returns ".") (#750).
    add x0, x9, #1
    cmp x0, x15
    b.ne .Lpjl_ext_store
    add x0, x11, #1
    cmp x9, x0
    b.ne .Lpjl_ext_store
    ldrb w0, [x8, x11]
    cmp w0, #'.'
    b.eq .Lpjl_ext_zero
.Lpjl_ext_store:
    sub x9, x15, x9                 // ext_len = total_len - dot_pos
    stp x8, x9, [x6, #BSS_PATH_EXT]
    b .Lpjl_ret_fast
.Lpjl_ext_zero:
    stp x8, xzr, [x6, #BSS_PATH_EXT]
    b .Lpjl_ret_fast
.Lpjl_make_template:
    // Trailing separators use different basename and dirname rules.
    cmp x15, #256
    b.hi .Lpjl_ret_fast
    sub x9, x15, #1
    ldrb w11, [x8, x9]
    cmp w11, #'/'
    b.eq .Lpjl_ret_fast
    add x10, x6, #BSS_PJL_BUF
    mov x9, #0
.Lpjl_mt_cp:
    cmp x9, x15
    b.hs .Lpjl_mt_cpd
    ldrb w11, [x8, x9]
    strb w11, [x10, x9]
    add x9, x9, #1
    b .Lpjl_mt_cp
.Lpjl_mt_cpd:
    mov x12, x15
.Lpjl_mt_sl:
    cmp x12, #0
    b.eq .Lpjl_mt_sl0
    sub x12, x12, #1
    ldrb w11, [x8, x12]
    cmp w11, #'/'
    b.ne .Lpjl_mt_sl
    b .Lpjl_mt_sld
.Lpjl_mt_sl0:
    mov x12, #-1
.Lpjl_mt_sld:
    stp x8, x12, [x6, #BSS_PATH_SLASH]
    str x12, [x6, #BSS_PJL_SLASH]   // template last_slash
    mov x9, x15
.Lpjl_mt_ext:
    cmp x9, #0
    b.eq .Lpjl_mt_ext0
    sub x9, x9, #1
    cmp x9, x12
    b.le .Lpjl_mt_ext0
    ldrb w11, [x8, x9]
    cmp w11, #'.'
    b.ne .Lpjl_mt_ext
    cbz x9, .Lpjl_mt_ext0
    add x11, x12, #1
    cmp x9, x11
    b.eq .Lpjl_mt_ext0
    // Basename ".." has no extension (while "..." still returns ".") (#750).
    add x14, x9, #1
    cmp x14, x15
    b.ne .Lpjl_mt_ext_ok
    add x14, x11, #1
    cmp x9, x14
    b.ne .Lpjl_mt_ext_ok
    ldrb w14, [x8, x11]
    cmp w14, #'.'
    b.eq .Lpjl_mt_ext0
.Lpjl_mt_ext_ok:
    sub x14, x15, x9
    stp x8, x14, [x6, #BSS_PATH_EXT]
    str x14, [x6, #BSS_PJL_EXT]     // template ext_len
    b .Lpjl_mt_save
.Lpjl_mt_ext0:
    stp x8, xzr, [x6, #BSS_PATH_EXT]
    str xzr, [x6, #BSS_PJL_EXT]
.Lpjl_mt_save:
    str x1, [x6, #BSS_PJL_KEY_A]    // template key: a pointer
    str x2, [x6, #BSS_PJL_KEY_B]    // template key: b pointer
    str x15, [x6, #BSS_PJL_LEN]     // template total_len (published last)
.Lpjl_ret_fast:
    mov x0, x8
    mov x1, x15
    ret
.Lpjl_cb_big:
    mov x9, #0
    sub x11, x13, #16
.Lpjl_cb16:
    ldr q0, [x2, x9]
    str q0, [x16, x9]
    add x9, x9, #16
    cmp x9, x11
    b.lo .Lpjl_cb16
    ldr q0, [x2, x11]
    str q0, [x16, x11]
    b .Lpjl_fin
.Lpjl_cb8_p:
    cmp x13, #8
    b.lo .Lpjl_cb4_p
    sub x11, x13, #8
    ldr x10, [x2]
    str x10, [x16]
    ldr x10, [x2, x11]
    str x10, [x16, x11]
    b .Lpjl_fin
.Lpjl_cb4_p:
    cmp x13, #4
    b.lo .Lpjl_cb1_p
    sub x11, x13, #4
    ldr w10, [x2]
    str w10, [x16]
    ldr w10, [x2, x11]
    str w10, [x16, x11]
    b .Lpjl_fin
.Lpjl_cb1_p:
    mov x9, #0
.Lpjl_cb1:
    cmp x9, x13
    b.hs .Lpjl_fin
    ldrb w10, [x2, x9]
    strb w10, [x16, x9]
    add x9, x9, #1
    b .Lpjl_cb1
.Lpjl_fin:
    strb wzr, [x16, x13]
    stp x8, x15, [x6, #BSS_STR_OUT0] // cache joined path in Slot 0!
    cmp x4, #27
    b.eq .Lpjl_make_template
    b .Lpjl_ret_fast
.Lpjl_ret_a:
    mov x17, x30
    mov x15, x1
    mov x0, x1
    bl .Lse_strlen
    mov x30, x17
    mov x1, x0
    mov x0, x15
    stp x0, x1, [x6, #BSS_STR_OUT0]
    ret
.Lpjl_ret_b:
    mov x0, x2
    mov x1, x13
    stp x2, x13, [x6, #BSS_STR_OUT0]
    ret

// ============================================================================
// OS: op 21 os.cpuCount() -> i64
// ============================================================================
.Lse_os_cpucount:
    cmp x26, #3
    b.hs .Lcpu_unavail
    sub sp, sp, #144
    cbz x26, .Lcpu_lin
    // macOS sysctl([CTL_HW=6, HW_NCPU=3], 2, &val, &sz, NULL, 0) -> syscall 202
    mov w8, #6
    mov w9, #3
    stp w8, w9, [sp, #0]            // mib[2]
    str wzr, [sp, #8]               // out val (u32)
    mov x10, #4
    str x10, [sp, #16]              // oldlen = 4
    mov x0, sp                      // mib
    mov x1, #2                      // namelen
    add x2, sp, #8                  // oldp
    add x3, sp, #16                 // oldlenp
    mov x4, #0                      // newp
    mov x5, #0                      // newlen
    cmp x26, #2
    b.eq .Lcpu_fbsd
    mov x16, #202                   // Darwin SYS___sysctl
    svc #0x80
    b .Lcpu_bsd_done
.Lcpu_fbsd:
    mov x8, #202                    // FreeBSD SYS___sysctl
    svc #0
.Lcpu_bsd_done:
    ldr w0, [sp, #8]
    add sp, sp, #144
    cmp x0, #1
    b.ge .Lse_ret
    mov x0, #1
    b .Lse_ret
.Lcpu_lin:
    // Linux sched_getaffinity(0, 128, sp) -> syscall 123, then popcount bytes
    mov x0, #0
    mov x1, #128
    mov x2, sp
    mov x8, #123
    svc #0
    cmp x0, #0
    b.le .Lcpu_fallback
    mov x8, x0                      // bytes returned
    mov x9, #0                      // total bits
    mov x10, #0
.Lcpu_cnt:
    cmp x10, x8
    b.hs .Lcpu_lin_done
    ldrb w11, [sp, x10]
    fmov d0, x11
    cnt v0.8b, v0.8b
    umov w11, v0.b[0]
    add x9, x9, x11
    add x10, x10, #1
    b .Lcpu_cnt
.Lcpu_lin_done:
    add sp, sp, #144
    mov x0, x9
    cmp x0, #1
    b.ge .Lse_ret
    mov x0, #1
    b .Lse_ret
.Lcpu_fallback:
    add sp, sp, #144
.Lcpu_unavail:
    mov x0, #1
    b .Lse_ret

// ============================================================================
// DUAL-CLUSTER HYBRID SCALAR + NEON 10x WYRAND REDUCTION (op 22=XOR, op 23=ADD)
// Runs 8 scalar 128-bit WyRand draws on integer MUL pipes + 2 NEON v.2d WyRand
// draws (umull/usra/sli) on SIMD pipes SIMULTANEOUSLY (~0.80 cycles/draw!).
// Entry: x1=count (>=0), x2=init_acc, x6=bss_ptr ([x6]=state) -> x0=new_acc
// 100% bit-identical to scalar WyRand! Clobbers only x0..x17, v0..v7, v16..v25!
// ============================================================================
.macro WYRAND_REDUCE_BODY pfx, op, vop, vsuf
    ldr x13, [x6]
    cbnz x13, .L\pfx\()_go
    mrs x13, cntvct_el0
    orr x13, x13, #1
.L\pfx\()_go:
    mov x16, x1                     // rem
    mov x12, x2                     // acc
    movz x14, #0x642f
    movk x14, #0x78bd, lsl #16
    movk x14, #0x1d64, lsl #32
    movk x14, #0xa076, lsl #48      // C
    movz x15, #0x28db
    movk x15, #0xa0b4, lsl #16
    movk x15, #0x7ed1, lsl #32
    movk x15, #0xe703, lsl #48      // C2
    cmp x16, #10
    b.lo .L\pfx\()_tail
    add x11, x14, x14               // 2C
    add x17, x11, x14               // 3C
    lsl x4, x11, #2                 // 8C
    add x5, x4, x14                 // 9C
    add x7, x4, x11                 // 10C
    add x8, x13, x5
    add x9, x13, x7
    fmov d20, x8
    ins v20.d[1], x9                // v20 = {s+9C, s+10C}
    dup v17.2d, x7                  // {10C, 10C}
    dup v18.2d, x15                 // {C2, C2}
    mov w8, #0xffffffff
    dup v19.2d, x8                  // {0xffffffff, 0xffffffff}
    movi v21.16b, #0                // NEON acc
    subs x16, x16, #10
.p2align 6
.L\pfx\()_loop:
    // Launch 2 NEON draws (s+9C, s+10C) on SIMD cluster in parallel with scalar batch A!
    eor v0.16b, v20.16b, v18.16b
    uzp1 v1.4s, v20.4s, v0.4s
    uzp2 v2.4s, v20.4s, v0.4s
    ext v3.16b, v1.16b, v1.16b, #8
    ext v4.16b, v2.16b, v2.16b, #8
    umull v5.2d, v1.2s, v3.2s
    umull v6.2d, v1.2s, v4.2s
    umull v7.2d, v2.2s, v3.2s
    umull v22.2d, v2.2s, v4.2s

    // Scalar batch A (1C..4C) on integer MUL cluster
    add x8, x13, x14
    add x9, x13, x11
    add x10, x13, x17
    add x13, x13, x11, lsl #1
    eor x0, x8, x15
    eor x1, x9, x15
    eor x2, x10, x15
    eor x3, x13, x15
    mul x4, x8, x0
    umulh x5, x8, x0
    mul x8, x9, x1
    umulh x9, x9, x1
    mul x0, x10, x2
    umulh x1, x10, x2
    mul x2, x13, x3
    umulh x3, x13, x3
    eor x4, x4, x5
    eor x8, x8, x9
    eor x0, x0, x1
    eor x2, x2, x3
    \op x4, x4, x8
    \op x0, x0, x2
    \op x4, x4, x0
    \op x12, x12, x4

    // Complete 2 NEON draws on SIMD cluster in parallel with scalar batch B!
    and v24.16b, v6.16b, v19.16b
    and v25.16b, v7.16b, v19.16b
    add v24.2d, v24.2d, v25.2d
    usra v24.2d, v5.2d, #32
    usra v22.2d, v6.2d, #32
    usra v22.2d, v7.2d, #32
    usra v22.2d, v24.2d, #32
    sli v5.2d, v24.2d, #32
    eor v5.16b, v5.16b, v22.16b
    \vop v21.\vsuf, v21.\vsuf, v5.\vsuf
    add v20.2d, v20.2d, v17.2d

    // Scalar batch B (5C..8C), then advance scalar state by +2C (total +10C!)
    add x8, x13, x14
    add x9, x13, x11
    add x10, x13, x17
    add x7, x13, x11, lsl #1
    add x13, x7, x11
    eor x0, x8, x15
    eor x1, x9, x15
    eor x2, x10, x15
    eor x3, x7, x15
    mul x4, x8, x0
    umulh x5, x8, x0
    mul x8, x9, x1
    umulh x9, x9, x1
    mul x0, x10, x2
    umulh x1, x10, x2
    mul x2, x7, x3
    umulh x3, x7, x3
    eor x4, x4, x5
    eor x8, x8, x9
    eor x0, x0, x1
    eor x2, x2, x3
    \op x4, x4, x8
    \op x0, x0, x2
    \op x4, x4, x0
    \op x12, x12, x4

    subs x16, x16, #10
    b.ge .L\pfx\()_loop
    add x16, x16, #10
    fmov x0, d21
    mov x1, v21.d[1]
    \op x12, x12, x0
    \op x12, x12, x1
.L\pfx\()_tail:
    cbz x16, .L\pfx\()_done
.L\pfx\()_tl:
    add x13, x13, x14
    eor x0, x13, x15
    mul x1, x13, x0
    umulh x2, x13, x0
    eor x1, x1, x2
    \op x12, x12, x1
    subs x16, x16, #1
    b.ne .L\pfx\()_tl
.L\pfx\()_done:
    str x13, [x6]
    mov x0, x12
.endm

.p2align 6
.Lse_rand_reduce_xor_leaf:
    WYRAND_REDUCE_BODY rrx, eor, eor, 16b
    ret

.p2align 6
.Lse_rand_reduce_add_leaf:
    WYRAND_REDUCE_BODY rra, add, add, 2d
    ret

// ============================================================================
// READ-ONLY TABLES (Embedded PIC inside .text, 64-byte cache-line aligned!)
// ============================================================================
.p2align 6
.Lsha256_iv:
    .word 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    .word 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
.p2align 6
.Lsha256_k:
    .word 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5
    .word 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5
    .word 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3
    .word 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174
    .word 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc
    .word 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da
    .word 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7
    .word 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967
    .word 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13
    .word 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85
    .word 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3
    .word 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070
    .word 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5
    .word 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3
    .word 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208
    .word 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
.Lhex_lut:
    .ascii "0123456789abcdef"
.p2align 3
.Lswar_slash:
    .quad 0x2f2f2f2f2f2f2f2f
.Lswar_dot:
    .quad 0x2e2e2e2e2e2e2e2e
.Lstr_empty:
    .byte 0
.Lstr_dot:
    .byte '.', 0
.Lstr_slash:
    .byte '/', 0
    .p2align 4
.Lb64_enc_lut:
    .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
.Lb64_shuf_mask:
    .byte 2, 1, 0, 255, 5, 4, 3, 255, 8, 7, 6, 255, 11, 10, 9, 255
.Lb64_dec_lut80:
    // 80 contiguous bytes: [0..63] = ascii-43 ('+'..'j'), [64..79] = ascii-107 ('k'..'z')
    // Valid chars store 0x80|val (128..191, bit 7 = 1); invalid chars store 0x00 (bit 7 = 0).
    .byte 190,  0,  0,  0,191,180,181,182,183,184,185,186,187,188,189,  0
    .byte   0,  0,  0,  0,  0,  0,128,129,130,131,132,133,134,135,136,137
    .byte 138,139,140,141,142,143,144,145,146,147,148,149,150,151,152,153
    .byte   0,  0,  0,  0,  0,  0,154,155,156,157,158,159,160,161,162,163
    .byte 164,165,166,167,168,169,170,171,172,173,174,175,176,177,178,179
.Lhex_dec_lut64:
    // index = ascii - 48, covers '0'(48)..'o'(111), stores 0x80|nibble (128..143) or 0 if invalid
    .byte 128,129,130,131,132,133,134,135,136,137,  0,  0,  0,  0,  0,  0
    .byte   0,138,139,140,141,142,143,  0,  0,  0,  0,  0,  0,  0,  0,  0
    .byte   0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0
    .byte   0,138,139,140,141,142,143,  0,  0,  0,  0,  0,  0,  0,  0,  0
.Lb64_dec_lut:
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255, 62,255,255,255, 63
    .byte  52, 53, 54, 55, 56, 57, 58, 59, 60, 61,255,255,255,255,255,255
    .byte 255,  0,  1,  2,  3,  4,  5,  6,  7,  8,  9, 10, 11, 12, 13, 14
    .byte  15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25,255,255,255,255,255
    .byte 255, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40
    .byte  41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,255,255,255,255,255
    .fill 128, 1, 255

// ============================================================================
// Ops 28..30: base64UrlDecode / base32Decode / urlDecode (optional str?)
// x23 = out_opt {hasVal, ptr}; x24 = alloc; x20 = a1 (source str)
// ============================================================================
.Lse_b64u_dec:
    sub sp, sp, #64
    mov x27, #0
    cbz x20, 1f
2:  ldrb w9, [x20, x27]
    cbz w9, 1f
    add x27, x27, #1
    b 2b
1:  mov x28, x27
    mov w9, #0
3:  cbz x28, 4f
    sub x10, x28, #1
    ldrb w11, [x20, x10]
    cmp w11, #'='
    b.ne 4f
    sub x28, x28, #1
    add w9, w9, #1
    b 3b
4:  cmp w9, #2
    b.hi .Lb64u_null
    cbz w9, 5f
    tst x27, #3
    b.ne .Lb64u_null
5:  and x10, x28, #3
    cmp x10, #1
    b.eq .Lb64u_null
    add x0, x27, #1
    blr x24
    cbz x0, .Lb64u_null
    mov x10, x0
    mov x11, #0
    mov x12, #0
    mov x13, #0
    mov w14, #0
.Lb64u_loop:
    cmp x11, x28
    b.hs .Lb64u_end
    ldrb w15, [x20, x11]
    sub w0, w15, #'A'
    cmp w0, #25
    b.ls .Lb64u_have
    sub w0, w15, #'a'
    cmp w0, #25
    b.ls .Lb64u_low
    sub w0, w15, #'0'
    cmp w0, #9
    b.ls .Lb64u_dig
    cmp w15, #'-'
    b.eq .Lb64u_62
    cmp w15, #'+'
    b.eq .Lb64u_62
    cmp w15, #'_'
    b.eq .Lb64u_63
    cmp w15, #'/'
    b.eq .Lb64u_63
    b .Lb64u_bad
.Lb64u_low:
    add w0, w0, #26
    b .Lb64u_have
.Lb64u_dig:
    add w0, w0, #52
    b .Lb64u_have
.Lb64u_62:
    mov w0, #62
    b .Lb64u_have
.Lb64u_63:
    mov w0, #63
.Lb64u_have:
    lsl x13, x13, #6
    orr x13, x13, x0
    add w14, w14, #6
    cmp w14, #8
    b.lo .Lb64u_next
    sub w14, w14, #8
    lsr x0, x13, x14
    strb w0, [x10, x12]
    add x12, x12, #1
.Lb64u_next:
    add x11, x11, #1
    b .Lb64u_loop
.Lb64u_end:
    cbz w14, .Lb64u_ok
    mov w0, #1
    lsl w0, w0, w14
    sub w0, w0, #1
    and w15, w13, w0
    cbnz w15, .Lb64u_bad
.Lb64u_ok:
    strb wzr, [x10, x12]
    mov x0, #1
    str x0, [x23]
    str x10, [x23, #8]
    mov x0, x23
    add sp, sp, #64
    b .Lse_ret
.Lb64u_bad:
.Lb64u_null:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x23
    add sp, sp, #64
    b .Lse_ret

.Lse_b32_dec:
    sub sp, sp, #64
    mov x27, #0
    cbz x20, 1f
2:  ldrb w9, [x20, x27]
    cbz w9, 1f
    add x27, x27, #1
    b 2b
1:  mov x28, x27
    mov w9, #0
3:  cbz x28, 4f
    sub x10, x28, #1
    ldrb w11, [x20, x10]
    cmp w11, #'='
    b.ne 4f
    sub x28, x28, #1
    add w9, w9, #1
    b 3b
4:  cmp w9, #6
    b.hi .Lb32d_null
    cbz w9, 5f
    tst x27, #7
    b.ne .Lb32d_null
5:  and x10, x28, #7
    cmp x10, #1
    b.eq .Lb32d_null
    cmp x10, #3
    b.eq .Lb32d_null
    cmp x10, #6
    b.eq .Lb32d_null
    add x0, x27, #1
    blr x24
    cbz x0, .Lb32d_null
    mov x10, x0
    mov x11, #0
    mov x12, #0
    mov x13, #0
    mov w14, #0
.Lb32d_loop:
    cmp x11, x28
    b.hs .Lb32d_end
    ldrb w15, [x20, x11]
    sub w0, w15, #'A'
    cmp w0, #25
    b.ls .Lb32d_have
    sub w0, w15, #'2'
    cmp w0, #5
    b.hi .Lb32d_bad
    add w0, w0, #26
.Lb32d_have:
    lsl x13, x13, #5
    orr x13, x13, x0
    add w14, w14, #5
    cmp w14, #8
    b.lo .Lb32d_next
    sub w14, w14, #8
    lsr x0, x13, x14
    strb w0, [x10, x12]
    add x12, x12, #1
.Lb32d_next:
    add x11, x11, #1
    b .Lb32d_loop
.Lb32d_end:
    cbz w14, .Lb32d_ok
    mov w0, #1
    lsl w0, w0, w14
    sub w0, w0, #1
    and x15, x13, x0
    cbnz x15, .Lb32d_bad
.Lb32d_ok:
    strb wzr, [x10, x12]
    mov x0, #1
    str x0, [x23]
    str x10, [x23, #8]
    mov x0, x23
    add sp, sp, #64
    b .Lse_ret
.Lb32d_bad:
.Lb32d_null:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x23
    add sp, sp, #64
    b .Lse_ret

.Lse_url_dec:
    sub sp, sp, #64
    mov x27, #0
    cbz x20, 1f
2:  ldrb w9, [x20, x27]
    cbz w9, 1f
    add x27, x27, #1
    b 2b
1:  add x0, x27, #1
    blr x24
    cbz x0, .Lurld_null
    mov x10, x0
    mov x11, #0
    mov x12, #0
.Lurld_loop:
    cmp x11, x27
    b.hs .Lurld_done
    ldrb w15, [x20, x11]
    cmp w15, #'%'
    b.eq .Lurld_pct
    strb w15, [x10, x12]
    add x12, x12, #1
    add x11, x11, #1
    b .Lurld_loop
.Lurld_pct:
    add x0, x11, #2
    cmp x0, x27
    b.hs .Lurld_bad
    add x0, x20, x11
    ldrb w1, [x0, #1]
    sub w2, w1, #'0'
    cmp w2, #9
    b.ls .Lurld_h1ok
    orr w2, w1, #0x20
    sub w2, w2, #'a'
    cmp w2, #5
    b.hi .Lurld_bad
    add w2, w2, #10
.Lurld_h1ok:
    lsl w2, w2, #4
    ldrb w1, [x0, #2]
    sub w3, w1, #'0'
    cmp w3, #9
    b.ls .Lurld_h2ok
    orr w3, w1, #0x20
    sub w3, w3, #'a'
    cmp w3, #5
    b.hi .Lurld_bad
    add w3, w3, #10
.Lurld_h2ok:
    orr w2, w2, w3
    strb w2, [x10, x12]
    add x12, x12, #1
    add x11, x11, #3
    b .Lurld_loop
.Lurld_done:
    strb wzr, [x10, x12]
    mov x0, #1
    str x0, [x23]
    str x10, [x23, #8]
    mov x0, x23
    add sp, sp, #64
    b .Lse_ret
.Lurld_bad:
.Lurld_null:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x23
    add sp, sp, #64
    b .Lse_ret

.Lhex_dec_lut:
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte   0,  1,  2,  3,  4,  5,  6,  7,  8,  9,255,255,255,255,255,255
    .byte 255, 10, 11, 12, 13, 14, 15,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255, 10, 11, 12, 13, 14, 15,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .fill 128, 1, 255
.globl _luma_a64_stdlib_ext_end
_luma_a64_stdlib_ext_end:
