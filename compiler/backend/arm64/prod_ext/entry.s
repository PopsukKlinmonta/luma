// compiler/backend/arm64/prod_ext/entry.s
// 100% Pure Hand-Written ARM64 Assembly Production Runtime Engine (0 C, 0 libc, 0 relocations)
// Covers: Crypto (SHA-1/256/384/512, HMAC, HKDF, HW AES-GCM, NEON ChaCha20-Poly1305, X25519, Ed25519, P-256),
//         Gzip/Deflate/Inflate/HW-CRC32, DNS/IPv6 Sockets, and 9-version SSL/TLS/DTLS Engine.
//
// Entry ABI:
//   x0 = op (0..95)
//   x1 = args_ptr (ProdArgs on stack: pairs of {ptr_or_val, len} at +0,+16,+32,+48,+64,+80)
//   x5 = alloc_fn (Luma arena allocator: x0=size -> x0=ptr)
//   x6 = bss_ptr  (4096-byte zero-initialized state block)
//   x7 = os_flag  (0 = Linux ARM64, 1 = macOS ARM64, 2 = FreeBSD ARM64)
// Preserves callee-saved registers x19..x29, x30. Never touches x18.

.text
.p2align 4
.globl _luma_a64_prod_ext_start
_luma_a64_prod_ext_start:
    // Save frame and callee-saved registers (x19..x28 + x29/x30 = 12 regs = 96 bytes)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    // Global context registers across all handlers:
    //   x19 = args_ptr
    //   x20 = alloc_fn
    //   x21 = bss_ptr
    //   x22 = os_flag
    mov x19, x1
    mov x20, x5
    mov x21, x6
    mov x22, x7

    // Dispatch table via 4-byte branch table (0 relocations, 0 memory loads, O(1)!)
    cmp x0, #96
    b.hi .Lpe_ret_neg1
    adr x9, .Lpe_btab
    add x9, x9, x0, lsl #2
    br x9

.p2align 2
.Lpe_btab:
    b .Lpe_op_sha1              // 0:  crypto.sha1
    b .Lpe_op_sha384            // 1:  crypto.sha384
    b .Lpe_op_sha512            // 2:  crypto.sha512
    b .Lpe_op_hmac384           // 3:  crypto.hmacSha384
    b .Lpe_op_hmac512           // 4:  crypto.hmacSha512
    b .Lpe_op_hkdf_ext          // 5:  crypto.hkdfExtract
    b .Lpe_op_hkdf_exp          // 6:  crypto.hkdfExpand
    b .Lpe_op_aes128_gcm_enc    // 7:  crypto.aes128GcmEncrypt
    b .Lpe_op_aes128_gcm_dec    // 8:  crypto.aes128GcmDecrypt
    b .Lpe_op_aes256_gcm_enc    // 9:  crypto.aes256GcmEncrypt
    b .Lpe_op_aes256_gcm_dec    // 10: crypto.aes256GcmDecrypt
    b .Lpe_op_chacha_enc        // 11: crypto.chacha20Poly1305Encrypt
    b .Lpe_op_chacha_dec        // 12: crypto.chacha20Poly1305Decrypt
    b .Lpe_op_x25519_pub        // 13: crypto.x25519Public
    b .Lpe_op_x25519_shared     // 14: crypto.x25519Shared
    b .Lpe_op_ed25519_pub       // 15: crypto.ed25519Public
    b .Lpe_op_ed25519_sign      // 16: crypto.ed25519Sign
    b .Lpe_op_ed25519_verify    // 17: crypto.ed25519Verify
    b .Lpe_op_p256_pub          // 18: crypto.p256Public
    b .Lpe_op_p256_shared       // 19: crypto.p256Shared
    b .Lpe_op_gzip_comp         // 20: gzip.compress
    b .Lpe_op_gzip_decomp       // 21: gzip.decompress
    b .Lpe_op_gzip_deflate      // 22: gzip.deflate
    b .Lpe_op_gzip_inflate      // 23: gzip.inflate
    b .Lpe_op_gzip_crc32        // 24: gzip.crc32
    b .Lpe_op_net_resolve       // 25: net.resolve
    b .Lpe_op_net_resolve6      // 26: net.resolve6
    b .Lpe_op_net_listen6       // 27: net.tcpListen6
    b .Lpe_op_net_connect6      // 28: net.tcpConnect6
    b .Lpe_op_net_udp_bind6     // 29: net.udpBind6
    b .Lpe_op_net_udp_send6     // 30: net.udpSendTo6
    b .Lpe_op_net_udp_recv6     // 31: net.udpRecvFrom6
    b .Lpe_op_tls_connect       // 32: tls.connect
    b .Lpe_op_tls_connect_ver   // 33: tls.connectVersion
    b .Lpe_op_tls_listen        // 34: tls.listen
    b .Lpe_op_tls_listen_ver    // 35: tls.listenVersion
    b .Lpe_op_tls_accept        // 36: tls.accept
    b .Lpe_op_tls_send          // 37: tls.send
    b .Lpe_op_tls_send_bytes    // 38: tls.sendBytes
    b .Lpe_op_tls_recv          // 39: tls.recv
    b .Lpe_op_tls_recv_bytes    // 40: tls.recvBytes
    b .Lpe_op_tls_version       // 41: tls.protocolVersion
    b .Lpe_op_tls_close         // 42: tls.close
    b .Lpe_op_dtls_connect      // 43: tls.dtlsConnect
    b .Lpe_op_dtls_listen       // 44: tls.dtlsListen
    b .Lpe_op_dtls_accept       // 45: tls.dtlsAccept
    b .Lpe_op_tls_wrap_fd       // 46: tls.wrapFd
    b .Lpe_op_uuid_v4       // 47
    b .Lpe_op_uuid_v7       // 48
    b .Lpe_op_uuid_nil       // 49
    b .Lpe_op_uuid_isvalid       // 50
    b .Lpe_op_uuid_version       // 51
    b .Lpe_op_uuid_variant       // 52
    b .Lpe_op_uuid_v3       // 53
    b .Lpe_op_uuid_v5       // 54
    b .Lpe_op_uuid_tobytes       // 55
    b .Lpe_op_uuid_frombytes       // 56
    b .Lpe_op_sha3_256       // 57
    b .Lpe_op_sha3_512       // 58
    b .Lpe_op_blake2b        // 59
    b .Lpe_op_pbkdf2         // 60
    b .Lpe_op_hmac_sha1      // 61
    b .Lpe_op_hmac_md5       // 62
    b .Lpe_op_aes128_ctr_xor       // 63
    b .Lpe_op_aes256_ctr_xor       // 64
    b .Lpe_op_aes128_cbc_enc       // 65
    b .Lpe_op_aes128_cbc_dec       // 66
    b .Lpe_op_aes256_cbc_enc       // 67
    b .Lpe_op_aes256_cbc_dec       // 68
    b .Lpe_op_bytes_copy       // 69
    b .Lpe_op_bytes_fill       // 70
    b .Lpe_op_bytes_compare       // 71
    b .Lpe_op_bytes_equal       // 72
    b .Lpe_op_bytes_findbyte       // 73
    b .Lpe_op_bits_popcount       // 74
    b .Lpe_op_bits_clz       // 75
    b .Lpe_op_bits_ctz       // 76
    b .Lpe_op_bits_width       // 77
    b .Lpe_op_bits_rotl       // 78
    b .Lpe_op_bits_rotr       // 79
    b .Lpe_op_bits_bswap       // 80
    b .Lpe_op_bits_bitreverse       // 81
    b .Lpe_op_bits_is_pow2       // 82
    b .Lpe_op_time_iso8601       // 83
    b .Lpe_op_time_year       // 84
    b .Lpe_op_time_month       // 85
    b .Lpe_op_time_day       // 86
    b .Lpe_op_time_hour       // 87
    b .Lpe_op_time_minute       // 88
    b .Lpe_op_time_second       // 89
    b .Lpe_op_time_weekday       // 90
    b .Lpe_op_time_yearday       // 91
    b .Lpe_op_time_days_from_civil       // 92
    b .Lpe_op_b64u_enc       // 93
    b .Lpe_op_base32_enc       // 94
    b .Lpe_op_url_enc       // 95
    b .Lpe_op_net_udp_send_bytes6 // 96: net.udpSendToBytes6

.Lpe_ret_neg1:
    mov x0, #-1
.Lpe_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// Common Pure-Assembly Helpers (leaf routines except pe_bytes_to_hex -> alloc_fn and pe_hex_to_bytes -> .Lpe_hval)
// ============================================================================

// pe_strlen(x0=s) -> x0=len (32-byte aligned NEON uminv SIMD, page-safe)
pe_strlen:
    cbz x0, 9f
    mov x1, x0
1:  tst x1, #31
    b.eq 2f
    ldrb w2, [x1], #1
    cbnz w2, 1b
    sub x0, x1, x0
    sub x0, x0, #1
    ret
.p2align 4
2:  ldp q0, q1, [x1]
    umin v2.16b, v0.16b, v1.16b
    uminv b2, v2.16b
    fmov w2, s2
    cbz w2, 3f
    add x1, x1, #32
    b 2b
3:  ldrb w2, [x1], #1
    cbnz w2, 3b
    sub x0, x1, x0
    sub x0, x0, #1
    ret
9:  mov x0, #0
    ret

// pe_memcpy(x0=dst, x1=src, x2=len)
pe_memcpy:
    cbz x2, 3f
1:  cmp x2, #8
    b.lo 2f
    ldr x3, [x1], #8
    str x3, [x0], #8
    sub x2, x2, #8
    b 1b
2:  cbz x2, 3f
    ldrb w3, [x1], #1
    strb w3, [x0], #1
    sub x2, x2, #1
    b 2b
3:  ret

// pe_memset(x0=dst, w1=val, x2=len)
pe_memset:
    cbz x2, 3f
    and x1, x1, #0xff
    mov x3, #0x0101
    movk x3, #0x0101, lsl #16
    movk x3, #0x0101, lsl #32
    movk x3, #0x0101, lsl #48
    mul x1, x1, x3
1:  cmp x2, #8
    b.lo 2f
    str x1, [x0], #8
    sub x2, x2, #8
    b 1b
2:  cbz x2, 3f
    strb w1, [x0], #1
    sub x2, x2, #1
    b 2b
3:  ret

// pe_ct_memcmp(x0=a, x1=b, x2=len) -> x0=0 if equal, 1 if different (constant-time)
pe_ct_memcmp:
    mov w3, #0
1:  cbz x2, 2f
    ldrb w4, [x0], #1
    ldrb w5, [x1], #1
    eor w4, w4, w5
    orr w3, w3, w4
    sub x2, x2, #1
    b 1b
2:  cmp w3, #0
    cset x0, ne
    ret

// pe_bytes_to_hex(x0=in, x1=len) -> x0=allocated hex str (uses x20=alloc_fn)
pe_bytes_to_hex:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    str x25, [sp, #32]
    mov x23, x0
    mov x24, x1
    lsl x0, x1, #1
    add x0, x0, #1
    blr x20
    mov x25, x0
    cbz x0, 3f
    adr x4, .Lpe_hex_tbl
    mov x5, #0
1:  cmp x5, x24
    b.hs 2f
    ldrb w6, [x23, x5]
    lsr w7, w6, #4
    and w6, w6, #15
    ldrb w7, [x4, x7]
    ldrb w6, [x4, x6]
    strb w7, [x0], #1
    strb w6, [x0], #1
    add x5, x5, #1
    b 1b
2:  strb wzr, [x0]
    mov x0, x25
3:  ldr x25, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

.Lpe_hex_tbl:
    .ascii "0123456789abcdef"

// pe_hex_to_bytes(x0=hex, x1=hlen, x2=out, x3=cap) -> x0=nbytes
pe_hex_to_bytes:
    stp x29, x30, [sp, #-16]!
    lsr x1, x1, #1
    cmp x1, x3
    csel x1, x3, x1, hi
    mov x4, #0
1:  cmp x4, x1
    b.hs 9f
    ldrb w5, [x0], #1
    bl .Lpe_hval
    cmp w5, #0
    b.lt 8f
    lsl w6, w5, #4
    ldrb w5, [x0], #1
    bl .Lpe_hval
    cmp w5, #0
    b.lt 8f
    orr w6, w6, w5
    strb w6, [x2, x4]
    add x4, x4, #1
    b 1b
8:  mov x0, #0
    ldp x29, x30, [sp], #16
    ret
9:  mov x0, x4
    ldp x29, x30, [sp], #16
    ret

.Lpe_hval:
    sub w7, w5, #'0'
    cmp w7, #9
    b.ls 1f
    orr w7, w5, #0x20
    sub w7, w7, #'a'
    cmp w7, #5
    b.hi 2f
    add w5, w7, #10
    ret
1:  mov w5, w7
    ret
2:  mov w5, #-1
    ret

// pe_syscall6(x0..x5=args, x8=linux_nr, x16=darwin_nr; uses x22=os_flag: 0=Linux, 1=Darwin, 2=FreeBSD, >=3=unsupported) -> x0=result (<0 on err)
pe_syscall6:
    cmp x22, #3
    b.hs 9f
    cbnz x22, 1f
    svc #0
    ret
1:  cmp x22, #2
    b.eq 3f
    svc #0x80
    b.cc 2f
    neg x0, x0
2:  ret
3:  mov x8, x16
    cmp x8, #230                // Darwin poll(230) -> FreeBSD poll(209)
    b.ne 4f
    mov x8, #209
4:  svc #0
    b.cc 2b
    neg x0, x0
    ret
9:  mov x0, #-38                // -ENOSYS on UEFI/Windows
    ret

// pe_getrandom(x0=buf, x1=len) -> x0=0 on success, -1 on failure (uses x22=os_flag)
// Retries Linux/FreeBSD EINTR and rejects unsupported os_flag >= 3.
// Clobbers: x0, x1, x2, x8, x9, x16, flags. Preserves x19..x28.
pe_getrandom:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    str x25, [sp, #32]
    cmp x22, #3
    b.hs 8f
    mov x23, x0
    mov x24, x1
1:  cbz x24, 7f
    mov x0, x23
    mov x1, x24
    cbz x22, 2f
    cmp x22, #2
    b.eq 3f
    // macOS getentropy(buf, len <= 256), syscall 500 (Darwin svc #0x80 clobbers x1!)
    cmp x1, #256
    mov x9, #256
    csel x1, x9, x1, hi
    mov x25, x1
    mov x16, #500
    svc #0x80
    b.cs 8f
    add x23, x23, x25
    sub x24, x24, x25
    b 1b
3:  // FreeBSD getrandom(buf, len, 0), syscall 563
    mov x2, #0
    mov x8, #563
    svc #0
    b.cc 31f
    cmp x0, #4
    b.eq 1b
    b 8f
31: cmp x0, #0
    b.le 8f
    add x23, x23, x0
    sub x24, x24, x0
    b 1b
2:  // Linux getrandom(buf, len, 0), syscall 278 (retry -EINTR = -4)
    mov x2, #0
    mov x8, #278
    svc #0
    cmn x0, #4
    b.eq 1b
    cmp x0, #0
    b.le 8f
    add x23, x23, x0
    sub x24, x24, x0
    b 1b
7:  mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldr x25, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// Modular Pure-Assembly Subsystems
.equ PE_HWCAP, 2576             // offset in the state block of what pe_hwcap found
.include "compiler/backend/arm64/hwcap.inc"
HWCAP pe_hwcap, x22
.include "compiler/backend/arm64/prod_ext/hashes.s"
.include "compiler/backend/arm64/prod_ext/aead.s"
.include "compiler/backend/arm64/prod_ext/ecc.s"
.include "compiler/backend/arm64/prod_ext/gzip_net.s"
.include "compiler/backend/arm64/prod_ext/tls_kdf.s"
.include "compiler/backend/arm64/prod_ext/tls_record.s"
.include "compiler/backend/arm64/prod_ext/tls.s"
.include "compiler/backend/arm64/prod_ext/extras.s"
.include "compiler/backend/arm64/prod_ext/sha3.s"
.include "compiler/backend/arm64/prod_ext/blake2b.s"

.p2align 2
.globl _luma_a64_prod_ext_end
_luma_a64_prod_ext_end:
