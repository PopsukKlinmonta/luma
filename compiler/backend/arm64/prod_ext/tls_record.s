// compiler/backend/arm64/prod_ext/tls_record.s
// 100% Pure ARM64 Assembly: Handle Table, Raw Socket I/O, Transcript Helper,
// and Unified 9-Version SSL/TLS/DTLS Record Layer
// (SSL 2.0, SSL 3.0, TLS 1.0, TLS 1.1, TLS 1.2, TLS 1.3, DTLS 1.0, DTLS 1.2, DTLS 1.3)

// ============================================================================
// 1. Handle Table (bss_ptr[0..2047] = 256 slots x 8B, handles 1..255)
// ============================================================================
// tls_alloc_obj(x0=magic) -> x0=handle(1..255 or -1), x1=obj_ptr(36864B zeroed)
tls_alloc_obj:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0             // magic
    mov x24, #1
1:  cmp x24, #256
    b.hs 8f
    ldr x9, [x21, x24, lsl #3]
    cbz x9, 2f
    add x24, x24, #1
    b 1b
2:  mov x0, #36864
    blr x20                 // alloc_fn(36864)
    cbz x0, 8f
    str x0, [sp, #32]
    mov w1, #0
    mov x2, #36864
    bl pe_memset
    ldr x1, [sp, #32]
    str x23, [x1, #0]       // magic
    str x1, [x21, x24, lsl #3]
    mov x0, x24
    b 9f
8:  mov x0, #-1
    mov x1, #0
9:  ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls_get_obj(x0=handle) -> x0=ptr or 0
tls_get_obj:
    cmp x0, #1
    b.lt 1f
    cmp x0, #255
    b.hi 1f
    ldr x0, [x21, x0, lsl #3]
    ret
1:  mov x0, #0
    ret

// tls_free_obj(x0=handle)
tls_free_obj:
    cmp x0, #1
    b.lt 1f
    cmp x0, #255
    b.hi 1f
    str xzr, [x21, x0, lsl #3]
1:  ret

// ============================================================================
// 2. Transcript Append & Exact Socket I/O (TCP + UDP/DTLS)
// ============================================================================
// tls_tr_append(x0=conn, x1=buf, x2=len)
tls_tr_append:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    ldr x9, [x23, #2144]    // tr_len
    add x10, x9, x2
    cmp x10, #8192
    b.hi 9f
    add x0, x23, #2152
    add x0, x0, x9
    str x10, [x23, #2144]
    bl pe_memcpy
9:  ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tls_close_fd(x0=fd)
tls_close_fd:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cmp x0, #0
    b.lt 9f
    mov x1, #0
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #57             // Linux close
    mov x16, #6             // Darwin close
    bl pe_syscall6
9:  ldp x29, x30, [sp], #16
    ret

// tls_sock_make_addr(x0=host_cstr, x1=port, x2=sa_out32) -> x0=family(2=AF_INET, 10/30=AF_INET6, -1=err), x1=salen
tls_sock_make_addr:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0             // host
    mov x24, x1             // port
    mov x25, x2             // sa_out
    mov x0, x25
    mov w1, #0
    mov x2, #32
    bl pe_memset
    // Empty host or "0.0.0.0" -> 0.0.0.0
    cbz x23, .Lsa_any4
    ldrb w9, [x23]
    cbz w9, .Lsa_any4
    // Try IPv4 literal
    mov x0, x23
    add x1, sp, #48
    bl pe_parse_ipv4
    cbnz x0, .Lsa_v4_ok
    // Try IPv6 literal
    mov x0, x23
    add x1, sp, #48
    bl pe_parse_ipv6
    cbnz x0, .Lsa_v6_ok
    // DNS A lookup
    mov x0, x23
    mov x1, #1
    add x2, sp, #48
    bl pe_dns_query
    cmp x0, #4
    b.eq .Lsa_v4_ok
    // Fallback DNS AAAA lookup
    mov x0, x23
    mov x1, #28
    add x2, sp, #48
    bl pe_dns_query
    cmp x0, #16
    b.eq .Lsa_v6_ok
    mov x0, #-1
    mov x1, #0
    b 9f
.Lsa_any4:
    str wzr, [sp, #48]
.Lsa_v4_ok:
    cbz x22, 1f
    mov w9, #16
    strb w9, [x25, #0]
    mov w9, #2
    strb w9, [x25, #1]
    b 2f
1:  mov w9, #2
    strh w9, [x25, #0]
2:  rev16 w9, w24
    strh w9, [x25, #2]
    ldr w9, [sp, #48]
    str w9, [x25, #4]
    mov x0, #2
    mov x1, #16
    b 9f
.Lsa_v6_ok:
    mov x0, x25
    add x1, sp, #48
    mov x2, x24
    bl pe_make_sa6
    mov x0, #10
    mov x9, #30
    cbz x22, 3f
    mov x0, x9
    mov x9, #28
    cmp x22, #2
    csel x0, x9, x0, eq
3:  mov x1, #28
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// tls_sock_connect(x0=host, x1=port, x2=is_udp, x3=sa_out32, x4=salen_out) -> x0=fd|-1
tls_sock_connect:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x2             // is_udp
    mov x24, x3             // sa_out
    mov x25, x4             // salen_out
    mov x2, x24
    bl tls_sock_make_addr
    cmp x0, #0
    b.lt 8f
    str x1, [x25]
    mov x26, x1             // salen
    // socket(fam, is_udp?2:1, 0)
    mov x1, #1
    mov x9, #2
    cmp x23, #0
    csel x1, x9, x1, ne
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #198
    mov x16, #97
    bl pe_syscall6
    cmp x0, #0
    b.lt 8f
    mov x9, x23             // save is_udp
    mov x23, x0             // fd
    cbnz x9, 6f             // UDP uses sendto(peer_sa) directly (avoid Darwin EISCONN!)
    mov x1, x24
    mov x2, x26
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #203
    mov x16, #98
    bl pe_syscall6
    cmp x0, #0
    b.lt 7f
6:  mov x0, x23
    b 9f
7:  mov x0, x23
    bl tls_close_fd
8:  mov x0, #-1
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tls_sock_listen(x0=addr, x1=port, x2=is_udp) -> x0=fd|-1
tls_sock_listen:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x2             // is_udp
    add x2, sp, #48         // sa[32]
    bl tls_sock_make_addr
    cmp x0, #0
    b.lt 8f
    mov x24, x1             // salen
    mov x1, #1
    mov x9, #2
    cmp x23, #0
    csel x1, x9, x1, ne
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #198
    mov x16, #97
    bl pe_syscall6
    cmp x0, #0
    b.lt 8f
    mov x25, x0             // fd
    // SO_REUSEADDR = 1
    mov w9, #1
    str w9, [sp, #80]
    mov x0, x25
    mov x1, #1
    mov x2, #2
    cbz x22, 2f
    mov x1, #0xFFFF
    mov x2, #4
2:  add x3, sp, #80
    mov x4, #4
    mov x5, #0
    mov x8, #208
    mov x16, #105
    bl pe_syscall6
    // bind(fd, sa, salen)
    mov x0, x25
    add x1, sp, #48
    mov x2, x24
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #200
    mov x16, #104
    bl pe_syscall6
    cmp x0, #0
    b.lt 7f
    cbnz x23, 6f            // UDP doesn't listen()
    mov x0, x25
    mov x1, #128
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #201
    mov x16, #106
    bl pe_syscall6
    cmp x0, #0
    b.lt 7f
6:  mov x0, x25
    b 9f
7:  mov x0, x25
    bl tls_close_fd
8:  mov x0, #-1
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// tls_io_write_all(x0=conn, x1=buf, x2=len) -> x0=len|-1
tls_io_write_all:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0             // conn
    mov x24, x1             // buf
    mov x25, x2             // len
    ldr x9, [x23, #24]      // is_dtls
    cbnz x9, .Lw_udp
    mov x26, #0
1:  cmp x26, x25
    b.hs 2f
    ldr x0, [x23, #8]
    add x1, x24, x26
    sub x2, x25, x26
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #64
    mov x16, #4
    bl pe_syscall6
    cmp x0, #0
    b.le 8f
    add x26, x26, x0
    b 1b
2:  mov x0, x25
    b 9f
.Lw_udp:
    ldr x0, [x23, #8]
    mov x1, x24
    mov x2, x25
    mov x3, #0
    ldr x5, [x23, #144]     // peer_salen
    add x4, x23, #112       // peer_sa
    cbnz x5, 3f
    mov x4, #0              // connected UDP socket
3:  mov x8, #206
    mov x16, #133
    bl pe_syscall6
    cmp x0, #0
    b.lt 8f
    b 9f
8:  mov x0, #-1
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls_io_read_exact(x0=conn, x1=buf, x2=len) -> x0=len|-1
tls_io_read_exact:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, #0
1:  cmp x26, x25
    b.hs 2f
    ldr x0, [x23, #8]
    add x1, x24, x26
    sub x2, x25, x26
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #63
    mov x16, #3
    bl pe_syscall6
    cmp x0, #0
    b.le 8f
    add x26, x26, x0
    b 1b
2:  mov x0, x25
    b 9f
8:  mov x0, #-1
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls_dtls_next_wseq(x0=conn) -> x0=seq48 (preserves x1..x13, x16..x28)
tls_dtls_next_wseq:
    ldr x14, [x0, #152]     // dtls_st
    cbz x14, 1f
    ldr x15, [x0, #80]      // write_epoch
    and x15, x15, #3
    add x14, x14, #64       // &dtls_st->epoch_wseq[0]
    add x14, x14, x15, lsl #3
    ldr x0, [x14]
    add x15, x0, #1
    str x15, [x14]
    ret
1:  ldr x14, [x0, #64]
    add x15, x14, #1
    str x15, [x0, #64]
    mov x0, x14
    ret

// tls_io_udp_recv(x0=conn, x1=buf, x2=max_len) -> x0=nread|-1(err)|-2(timeout)
tls_io_udp_recv:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0             // conn
    mov x24, x1             // buf
    mov x25, x2             // max_len
    // If DTLS handshake active with poll_timeout_ms > 0, poll(POLLIN) first
    ldr x9, [x23, #152]     // dtls_st
    cbz x9, .Liur_recv
    ldr x10, [x9, #32]      // in_handshake
    cbz x10, .Liur_recv
    ldr x26, [x9, #40]      // poll_timeout_ms
    cmp x26, #0
    b.le .Liur_recv
.Liur_poll:
    ldr w9, [x23, #8]       // fd
    str w9, [sp, #48]       // pollfd.fd
    mov w9, #1
    strh w9, [sp, #52]      // pollfd.events = POLLIN
    strh wzr, [sp, #54]     // pollfd.revents = 0
    cbz x22, .Liur_ppoll
    // Darwin (230) / FreeBSD (mapped to 209 in pe_syscall6) poll(&pfd, 1, timeout_ms)
    add x0, sp, #48
    mov x1, #1
    mov x2, x26
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x16, #230
    bl pe_syscall6
    b .Liur_poll_chk
.Liur_ppoll:
    // Linux ARM64 ppoll(&pfd, 1, &ts, NULL, 8), syscall 73
    mov x9, #1000
    udiv x10, x26, x9       // tv_sec
    msub x11, x10, x9, x26  // rem_ms
    mov x12, #0x4240
    movk x12, #0x000F, lsl #16 // 1_000_000
    mul x11, x11, x12       // tv_nsec
    str x10, [sp, #56]
    str x11, [sp, #64]
    add x0, sp, #48
    mov x1, #1
    add x2, sp, #56
    mov x3, #0
    mov x4, #8
    mov x5, #0
    mov x8, #73
    bl pe_syscall6
.Liur_poll_chk:
    cmn x0, #4              // -EINTR?
    b.eq .Liur_poll
    cbz x0, .Liur_timeout
    cmp x0, #0
    b.lt .Liur_err
    ldrh w9, [sp, #54]      // revents
    tst w9, #0x20           // POLLNVAL
    b.ne .Liur_err
.Liur_recv:
    mov w9, #32
    str w9, [sp, #72]
    ldr x0, [x23, #8]
    mov x1, x24
    mov x2, x25
    mov x3, #0
    add x4, x23, #112       // peer_sa
    add x5, sp, #72         // &salen
    ldr x10, [x23, #144]
    cbz x10, 1f
    // Already have peer_sa: still pass temp sa so we don't clobber
    add x4, sp, #76
    mov w9, #28
    str w9, [sp, #72]
1:  mov x8, #207
    mov x16, #29
    bl pe_syscall6
    cmn x0, #4              // -EINTR?
    b.eq .Liur_recv
    cmp x0, #0
    b.lt .Liur_err
    cmp x0, #13
    b.lt 9f                 // do not latch peer_sa on 0-byte/short bogus datagrams
    ldr x10, [x23, #144]
    cbnz x10, 9f
    ldr w9, [sp, #72]
    str x9, [x23, #144]
    b 9f
.Liur_timeout:
    mov x0, #-2
    b 9f
.Liur_err:
    mov x0, #-1
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ============================================================================
// 3. SSLv3 MAC Helper (RFC 6101) & TLS 1.0/1.1/DTLS 1.0 HMAC-SHA1 Helper
// ============================================================================
// tls_ssl3_mac(x0=mac_key20, x1=seq64, x2=rtype, x3=payload, x4=plen, x5=out20)
tls_ssl3_mac:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // mac_key20
    mov x24, x1             // seq
    mov x25, x2             // rtype
    mov x26, x3             // payload
    mov x27, x4             // plen
    mov x28, x5             // out20
    // inner = SHA1(mac_key20 || 40x0x36 || seq64BE || rtype || plen16BE || payload)
    add x0, x27, #80
    blr x20
    str x0, [sp, #64]       // tmp buf
    mov x1, x23
    mov x2, #20
    bl pe_memcpy
    ldr x0, [sp, #64]
    add x0, x0, #20
    mov w1, #0x36
    mov x2, #40
    bl pe_memset
    ldr x9, [sp, #64]
    rev x10, x24
    str x10, [x9, #60]
    strb w25, [x9, #68]
    lsr w10, w27, #8
    strb w10, [x9, #69]
    strb w27, [x9, #70]
    add x0, x9, #71
    mov x1, x26
    mov x2, x27
    bl pe_memcpy
    ldr x0, [sp, #64]
    add x1, x27, #71
    add x2, sp, #80         // inner20
    bl pe_sha1_raw
    // outer = SHA1(mac_key20 || 40x0x5c || inner20) (80B at [sp+104..183])
    add x0, sp, #104
    mov x1, x23
    mov x2, #20
    bl pe_memcpy
    add x0, sp, #124
    mov w1, #0x5c
    mov x2, #40
    bl pe_memset
    add x0, sp, #164
    add x1, sp, #80
    mov x2, #20
    bl pe_memcpy
    add x0, sp, #104
    mov x1, #80
    mov x2, x28
    bl pe_sha1_raw
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// tls_cbc_mac(x0=mac_key20, x1=seq64, x2=rtype, x3=ver16, x4=payload, x5=plen, x6=out20)
tls_cbc_mac:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // mac_key20
    mov x24, x1             // seq64 (or epoch16||seq48 for DTLS)
    mov x25, x2             // rtype
    mov x26, x3             // ver16
    mov x27, x4             // payload
    mov x28, x5             // plen
    str x6, [sp, #-16]!
    add x0, x28, #16
    blr x20
    mov x9, x0              // tmp buf (13 + plen)
    rev x10, x24
    str x10, [x9, #0]
    strb w25, [x9, #8]
    lsr w10, w26, #8
    strb w10, [x9, #9]
    strb w26, [x9, #10]
    lsr w10, w28, #8
    strb w10, [x9, #11]
    strb w28, [x9, #12]
    str x9, [sp, #-16]!
    add x0, x9, #13
    mov x1, x27
    mov x2, x28
    bl pe_memcpy
    ldr x2, [sp], #16
    ldr x4, [sp], #16
    mov x0, x23
    mov x1, #20
    add x3, x28, #13
    bl pe_hmac_sha1_raw
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// 4. Unified 9-Version Record Sender:
//    tls_send_record(x0=conn, x1=rtype, x2=payload, x3=len) -> x0=0|-1
// ============================================================================
tls_send_record:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..79]: nonce12/iv16, [sp+80..95]: aad13, [sp+96..127]: mac/tag
    mov x23, x0             // conn
    mov x24, x1             // rtype
    mov x25, x2             // payload
    mov x26, x3             // plen

    // Allocate frame buffer (plen + 128)
    add x0, x26, #128
    blr x20
    mov x27, x0             // frame

    ldr x9, [x23, #48]      // neg_ver
    ldr x10, [x23, #96]     // enc_active
    tst x10, #1
    b.ne .Lsr_enc

    // --- PLAINTEXT RECORD ---
    cmp x9, #0x0002
    b.eq .Lsr_plain_ssl2
    ldr x11, [x23, #24]     // is_dtls
    cbnz x11, .Lsr_plain_dtls
    // Standard 5-byte TLS/SSL3 header: rtype, rec_ver16, plen16
    mov w12, #0x0303
    cmp x9, #0x0300
    b.eq 1f
    cmp x9, #0x0301
    b.eq 1f
    cmp x9, #0x0302
    b.eq 1f
    b 2f
1:  mov w12, w9
2:  strb w24, [x27, #0]
    lsr w13, w12, #8
    strb w13, [x27, #1]
    strb w12, [x27, #2]
    lsr w13, w26, #8
    strb w13, [x27, #3]
    strb w26, [x27, #4]
    add x0, x27, #5
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    mov x0, x23
    mov x1, x27
    add x2, x26, #5
    bl tls_io_write_all
    cmp x0, #0
    b.lt .Lsr_err
    b .Lsr_ok

.Lsr_plain_ssl2:
    // SSL 2.0 2-byte header: (0x8000 | plen)
    orr w12, w26, #0x8000
    lsr w13, w12, #8
    strb w13, [x27, #0]
    strb w12, [x27, #1]
    add x0, x27, #2
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    mov x0, x23
    mov x1, x27
    add x2, x26, #2
    bl tls_io_write_all
    cmp x0, #0
    b.lt .Lsr_err
    b .Lsr_ok

.Lsr_plain_dtls:
    // 13-byte DTLS header: rtype, ver16, epoch16, seq48, plen16
    mov w12, w9
    mov w13, #0xFEFC
    cmp w12, w13        // DTLS 1.3 plaintext records use legacy_record_version 0xFEFD
    mov w13, #0xFEFD
    csel w12, w13, w12, eq
    strb w24, [x27, #0]
    lsr w13, w12, #8
    strb w13, [x27, #1]
    strb w12, [x27, #2]
    ldr x13, [x23, #80]     // write_epoch
    lsr w14, w13, #8
    strb w14, [x27, #3]
    strb w13, [x27, #4]
    mov x0, x23
    bl tls_dtls_next_wseq
    mov x14, x0             // per-epoch write_seq
    lsr x15, x14, #40
    strb w15, [x27, #5]
    lsr x15, x14, #32
    strb w15, [x27, #6]
    lsr x15, x14, #24
    strb w15, [x27, #7]
    lsr x15, x14, #16
    strb w15, [x27, #8]
    lsr x15, x14, #8
    strb w15, [x27, #9]
    strb w14, [x27, #10]
    lsr w13, w26, #8
    strb w13, [x27, #11]
    strb w26, [x27, #12]
    add x0, x27, #13
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    mov x0, x23
    mov x1, x27
    add x2, x26, #13
    bl tls_io_write_all
    cmp x0, #0
    b.lt .Lsr_err
    b .Lsr_ok

    // --- ENCRYPTED RECORD (ALL 9 VERSIONS!) ---
.Lsr_enc:
    cmp x9, #0x0304
    b.eq .Lsr_enc_tls13
    mov x11, #0xFEFC
    cmp x9, x11
    b.eq .Lsr_enc_tls13
    cmp x9, #0x0303
    b.eq .Lsr_enc_tls12
    mov x11, #0xFEFD
    cmp x9, x11
    b.eq .Lsr_enc_tls12
    cmp x9, #0x0300
    b.eq .Lsr_enc_ssl3
    cmp x9, #0x0002
    b.eq .Lsr_enc_ssl2
    // Else: TLS 1.0 (0x0301), TLS 1.1 (0x0302), DTLS 1.0 (0xFEFF) -> AES-128-CBC-HMAC-SHA1!
    b .Lsr_enc_cbc

.Lsr_enc_tls13:
    // TLS 1.3 (0x0304) & DTLS 1.3 (0xFEFC): inner = payload || rtype, AEAD AES-128-GCM or ChaCha20-Poly1305
    add x0, x26, #16
    blr x20
    mov x28, x0             // inner_pt
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    strb w24, [x28, x26]    // append inner content type
    add x10, x26, #1        // inner_len
    add x11, x10, #16       // ct_with_tag_len
    // Header (5B for TLS 1.3, 13B for DTLS 1.3)
    ldr x12, [x23, #24]     // is_dtls
    cbnz x12, 10f
    ldr x13, [x23, #64]     // write_seq
    add x14, x13, #1
    str x14, [x23, #64]
    b 1f
10: mov x0, x23
    bl tls_dtls_next_wseq
    mov x13, x0
    ldr x14, [x23, #80]
    orr x13, x13, x14, lsl #48
1:  ldr x14, [x23, #288]
    ldr w15, [x23, #296]
    str x14, [sp, #64]
    str w15, [sp, #72]
    rev x14, x13
    ldr x15, [sp, #68]
    eor x15, x15, x14
    str x15, [sp, #68]      // nonce12 ready at [sp+64..75]!
    cbnz x12, 2f
    // 5-byte TLS 1.3 header
    mov w14, #0x17
    strb w14, [x27, #0]
    mov w14, #0x03
    strb w14, [x27, #1]
    strb w14, [x27, #2]
    lsr w14, w11, #8
    strb w14, [x27, #3]
    strb w11, [x27, #4]
    mov x14, #5             // hdr_len
    b 3f
2:  // 13-byte DTLS 1.3 header (0x17, 0xFE, 0xFC, epoch16, seq48, len16)
    mov w14, #0x17
    strb w14, [x27, #0]
    mov w14, #0xFE
    strb w14, [x27, #1]
    mov w14, #0xFC
    strb w14, [x27, #2]
    rev x15, x13            // epoch16 || seq48 in BE!
    str x15, [x27, #3]
    lsr w14, w11, #8
    strb w14, [x27, #11]
    strb w11, [x27, #12]
    mov x14, #13            // hdr_len
3:  str x14, [sp, #128]     // save hdr_len
    str x11, [sp, #136]     // save ct_with_tag_len
    ldr x15, [x23, #56]     // cipher
    mov x9, #0x1303
    cmp x15, x9
    b.eq 4f
    // HW AES-128-GCM: x0=key, x1=is256, x2=iv12, x3=aad, x4=aad_len, [sp+0..32]={in, in_len, out, tag16, is_dec}
    add x7, x27, x14        // out = frame + hdr_len
    add x9, x7, x10         // tag16
    add x2, sp, #64         // nonce12 (compute BEFORE sub sp!)
    sub sp, sp, #48
    str x28, [sp, #0]       // in = inner_pt
    str x10, [sp, #8]       // in_len = plen+1
    str x7,  [sp, #16]      // out
    str x9,  [sp, #24]      // tag16
    str xzr, [sp, #32]      // is_dec = 0
    add x0, x23, #224       // write_key
    mov x1, #0              // AES-128
    mov x3, x27             // aad = header
    mov x4, x14             // aad_len
    bl pe_aes_gcm_raw
    add sp, sp, #48
    b 5f
4:  // NEON ChaCha20-Poly1305: x0=key32, x1=nonce12, x2=aad, x3=aad_len, [sp+0..32]={in, in_len, out, tag16, is_dec}
    add x6, x27, x14        // out
    add x7, x6, x10         // tag16
    add x1, sp, #64         // nonce12
    sub sp, sp, #48
    str x28, [sp, #0]
    str x10, [sp, #8]
    str x6,  [sp, #16]
    str x7,  [sp, #24]
    str xzr, [sp, #32]
    add x0, x23, #224
    mov x2, x27
    mov x3, x14
    bl pe_chacha_poly_raw
    add sp, sp, #48
5:  cmp x0, #0
    b.lt .Lsr_err
    ldr x14, [sp, #128]
    ldr x11, [sp, #136]
    mov x0, x23
    mov x1, x27
    add x2, x14, x11
    bl tls_io_write_all
    cmp x0, #0
    b.lt .Lsr_err
    b .Lsr_ok

.Lsr_enc_tls12:
    // TLS 1.2 (0x0303) & DTLS 1.2 (0xFEFD): AES-128-GCM with 4B implicit IV + 8B explicit nonce
    ldr x12, [x23, #24]     // is_dtls
    cbnz x12, 10f
    ldr x13, [x23, #64]     // write_seq
    add x14, x13, #1
    str x14, [x23, #64]
    b 1f
10: mov x0, x23
    bl tls_dtls_next_wseq
    mov x13, x0
    ldr x14, [x23, #80]
    orr x13, x13, x14, lsl #48
1:  // nonce12 = write_iv[0..3] || seq64BE
    ldr w14, [x23, #288]
    str w14, [sp, #64]
    rev x14, x13
    str x14, [sp, #68]      // explicit_nonce8 at [sp+68..75]
    // AAD13 at [sp+80..92]: seq64BE || rtype || ver16 || plen16
    str x14, [sp, #80]
    strb w24, [sp, #88]
    ldr x9, [x23, #48]
    lsr w15, w9, #8
    strb w15, [sp, #89]
    strb w9, [sp, #90]
    lsr w15, w26, #8
    strb w15, [sp, #91]
    strb w26, [sp, #92]
    // Record payload = explicit_nonce8 || ct(plen) || tag16 -> rec_len = plen + 24
    add x11, x26, #24
    cbnz x12, 2f
    // 5B TLS 1.2 header
    strb w24, [x27, #0]
    mov w15, #0x03
    strb w15, [x27, #1]
    strb w15, [x27, #2]
    lsr w15, w11, #8
    strb w15, [x27, #3]
    strb w11, [x27, #4]
    mov x28, #5
    b 3f
2:  // 13B DTLS 1.2 header
    strb w24, [x27, #0]
    mov w15, #0xFE
    strb w15, [x27, #1]
    mov w15, #0xFD
    strb w15, [x27, #2]
    str x14, [x27, #3]      // epoch16 || seq48 BE
    lsr w15, w11, #8
    strb w15, [x27, #11]
    strb w11, [x27, #12]
    mov x28, #13
3:  // Write explicit_nonce8 at frame + hdr_len
    str x14, [x27, x28]
    add x7, x27, x28
    add x7, x7, #8          // out = frame + hdr_len + 8
    add x9, x7, x26         // tag16
    add x2, sp, #64         // nonce12
    add x3, sp, #80         // aad13
    sub sp, sp, #48
    str x25, [sp, #0]       // in
    str x26, [sp, #8]       // plen
    str x7,  [sp, #16]      // out
    str x9,  [sp, #24]      // tag16
    str xzr, [sp, #32]      // is_dec = 0
    add x0, x23, #224       // write_key
    mov x1, #0
    mov x4, #13
    bl pe_aes_gcm_raw
    add sp, sp, #48
    cmp x0, #0
    b.lt .Lsr_err
    mov x0, x23
    mov x1, x27
    add x2, x28, x26
    add x2, x2, #24
    bl tls_io_write_all
    cmp x0, #0
    b.lt .Lsr_err
    b .Lsr_ok

.Lsr_enc_cbc:
    // TLS 1.0 (0x0301, chained IV), TLS 1.1 (0x0302, explicit IV), DTLS 1.0 (0xFEFF, explicit IV)
    ldr x12, [x23, #24]     // is_dtls
    cbnz x12, 10f
    ldr x13, [x23, #64]     // seq
    add x14, x13, #1
    str x14, [x23, #64]
    b 1f
10: mov x0, x23
    bl tls_dtls_next_wseq
    mov x13, x0
    ldr x14, [x23, #80]
    orr x13, x13, x14, lsl #48
1:  str x13, [sp, #128]     // save seq64
    // Compute HMAC-SHA1(write_mac, seq64, rtype, neg_ver, payload, plen) -> [sp+96..115]
    add x0, x23, #320
    mov x1, x13
    mov x2, x24
    ldr x3, [x23, #48]
    mov x4, x25
    mov x5, x26
    add x6, sp, #96
    bl tls_cbc_mac
    // Build padded plaintext: payload || mac20 || pad(1..16)
    add x9, x26, #20
    and x10, x9, #15
    mov x11, #16
    sub x11, x11, x10       // pad_bytes = 1..16 (pad_val = pad_bytes - 1)
    add x28, x9, x11        // cbc_len (multiple of 16)
    str x28, [sp, #136]
    str x11, [sp, #144]
    add x0, x28, #32
    blr x20
    str x0, [sp, #152]      // pt_pad buf
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    ldr x0, [sp, #152]
    add x0, x0, x26
    add x1, sp, #96
    mov x2, #20
    bl pe_memcpy
    ldr x0, [sp, #152]
    add x0, x0, x26
    add x0, x0, #20
    ldr x2, [sp, #144]
    sub w1, w2, #1
    bl pe_memset
    // Determine explicit IV (TLS 1.1 / DTLS 1.0) vs chained IV (TLS 1.0)
    ldr x9, [x23, #48]
    cmp x9, #0x0301
    b.eq 2f
    // Explicit 16B random IV
    add x0, sp, #64
    mov x1, #16
    bl pe_getrandom
    mov x10, #16            // iv_wire_len = 16
    b 3f
2:  // Chained IV from conn->write_iv (will be updated in-place!)
    mov x10, #0
3:  str x10, [sp, #160]
    ldr x11, [sp, #136]     // cbc_len
    add x11, x11, x10       // rec_body_len
    ldr x12, [x23, #24]     // is_dtls
    cbnz x12, 4f
    // 5B header
    strb w24, [x27, #0]
    lsr w13, w9, #8
    strb w13, [x27, #1]
    strb w9, [x27, #2]
    lsr w13, w11, #8
    strb w13, [x27, #3]
    strb w11, [x27, #4]
    mov x14, #5
    b 5f
4:  // 13B DTLS 1.0 header
    strb w24, [x27, #0]
    mov w13, #0xFE
    strb w13, [x27, #1]
    mov w13, #0xFF
    strb w13, [x27, #2]
    ldr x13, [sp, #128]
    rev x13, x13
    str x13, [x27, #3]
    lsr w13, w11, #8
    strb w13, [x27, #11]
    strb w11, [x27, #12]
    mov x14, #13
5:  str x14, [sp, #168]     // hdr_len
    cbz x10, 6f
    // Copy explicit IV to frame + hdr_len
    add x0, x27, x14
    add x1, sp, #64
    mov x2, #16
    bl pe_memcpy
    add x2, sp, #64         // iv ptr for pe_aes_cbc
    b 7f
6:  add x2, x23, #288       // chained conn->write_iv
7:  ldr x14, [sp, #168]
    ldr x10, [sp, #160]
    add x0, x23, #224       // write_key
    mov x1, #0              // AES-128
    ldr x3, [sp, #152]      // pt_pad
    add x4, x27, x14
    add x4, x4, x10         // ct out
    ldr x5, [sp, #136]      // cbc_len
    mov x6, #0              // encrypt
    bl pe_aes_cbc
    ldr x14, [sp, #168]
    ldr x10, [sp, #160]
    ldr x11, [sp, #136]
    mov x0, x23
    mov x1, x27
    add x2, x14, x10
    add x2, x2, x11
    bl tls_io_write_all
    cmp x0, #0
    b.lt .Lsr_err
    b .Lsr_ok

.Lsr_enc_ssl3:
    // SSL 3.0 (0x0300): RC4-128 + SSLv3 SHA1 MAC
    ldr x13, [x23, #64]
    add x14, x13, #1
    str x14, [x23, #64]
    add x0, x23, #320
    mov x1, x13
    mov x2, x24
    mov x3, x25
    mov x4, x26
    add x5, sp, #96
    bl tls_ssl3_mac
    add x11, x26, #20
    strb w24, [x27, #0]
    mov w12, #0x03
    strb w12, [x27, #1]
    strb wzr, [x27, #2]
    lsr w12, w11, #8
    strb w12, [x27, #3]
    strb w11, [x27, #4]
    add x0, x27, #5
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    add x0, x27, #5
    add x0, x0, x26
    add x1, sp, #96
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #384       // rc4_w
    add x1, x27, #5
    mov x2, x1
    add x3, x26, #20
    bl pe_rc4_crypt
    mov x0, x23
    mov x1, x27
    add x2, x26, #25
    bl tls_io_write_all
    cmp x0, #0
    b.lt .Lsr_err
    b .Lsr_ok

.Lsr_enc_ssl2:
    // SSL 2.0 (0x0002): 2B header + RC4-128(MD5(write_key16 || payload || seq32BE) || payload)
    ldr x13, [x23, #64]
    add x14, x13, #1
    str x14, [x23, #64]
    str x13, [sp, #128]
    add x0, x26, #32
    blr x20
    mov x28, x0
    add x1, x23, #224       // write_key16
    mov x2, #16
    bl pe_memcpy
    add x0, x28, #16
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    ldr x13, [sp, #128]
    rev w13, w13
    add x9, x28, #16
    str w13, [x9, x26]
    mov x0, x28
    add x1, x26, #20
    add x2, sp, #96         // mac16
    bl pe_md5_raw
    add x11, x26, #16
    orr w12, w11, #0x8000
    lsr w13, w12, #8
    strb w13, [x27, #0]
    strb w12, [x27, #1]
    add x0, x27, #2
    add x1, sp, #96
    mov x2, #16
    bl pe_memcpy
    add x0, x27, #18
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    add x0, x23, #384       // rc4_w
    add x1, x27, #2
    mov x2, x1
    add x3, x26, #16
    bl pe_rc4_crypt
    mov x0, x23
    mov x1, x27
    add x2, x26, #18
    bl tls_io_write_all
    cmp x0, #0
    b.lt .Lsr_err

.Lsr_ok:
    mov x0, #0
    b 9f
.Lsr_err:
    mov x0, #-1
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// ============================================================================
// 5. Unified 9-Version Record Receiver:
//    tls_recv_record(x0=conn, x1=out_buf, x2=max_len) -> x0=plen|-1, x1=rtype
// ============================================================================
tls_recv_record:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..79]: nonce12/iv16, [sp+80..95]: aad13/hdr13, [sp+96..127]: mac/tag, [sp+176]: dtls skip_cnt
    mov x23, x0             // conn
    mov x24, x1             // out_buf
    mov x25, x2             // max_len
    str xzr, [sp, #176]     // skip_cnt = 0

.Lrr_again:
    ldr x9, [x23, #48]      // neg_ver
    ldr x10, [x23, #24]     // is_dtls
    cbnz x10, .Lrr_read_dtls
    cmp x9, #0x0002
    b.eq .Lrr_read_ssl2

    // Read 5-byte TLS/SSL3 header into [sp+80..84]
    mov x0, x23
    add x1, sp, #80
    mov x2, #5
    bl tls_io_read_exact
    cmp x0, #5
    b.ne .Lrr_err
    ldrb w26, [sp, #80]     // rtype
    ldrb w11, [sp, #83]
    ldrb w12, [sp, #84]
    orr w27, w12, w11, lsl #8 // rec_len
    mov x13, #18432
    cmp x27, x13
    b.hi .Lrr_err
    add x0, x27, #32
    blr x20
    mov x28, x0             // raw body
    mov x0, x23
    mov x1, x28
    mov x2, x27
    bl tls_io_read_exact
    cmp x0, x27
    b.ne .Lrr_err
    mov x14, #5             // hdr_len
    str x14, [sp, #128]
    b .Lrr_have_rec

.Lrr_read_ssl2:
    mov x0, x23
    add x1, sp, #80
    mov x2, #2
    bl tls_io_read_exact
    cmp x0, #2
    b.ne .Lrr_err
    ldrb w11, [sp, #80]
    ldrb w12, [sp, #81]
    and w11, w11, #0x7F
    orr w27, w12, w11, lsl #8
    cmp x27, #16384
    b.hi .Lrr_err
    add x0, x27, #32
    blr x20
    mov x28, x0
    mov x0, x23
    mov x1, x28
    mov x2, x27
    bl tls_io_read_exact
    cmp x0, x27
    b.ne .Lrr_err
    mov x26, #0x17
    b .Lrr_have_rec

.Lrr_read_dtls:
    // Multi-record UDP datagram aware reader (OpenSSL DTLS 1.2 packs CKE+CCS+Finished in 1 UDP datagram!)
    // Uses conn+28792 (udp_len), conn+28800 (udp_pos), conn+28808 (udp_buf[4080B])
    mov x14, #28792
    add x15, x23, x14
    ldr x9, [x15, #0]       // udp_len
    ldr x10, [x15, #8]      // udp_pos
    sub x11, x9, x10
    cmp x11, #13
    b.hs 1f
    // Read next UDP datagram into conn+28808
    mov x0, x23
    add x1, x15, #16
    mov x2, #4080
    bl tls_io_udp_recv
    cmn x0, #2              // timeout (-2)?
    b.eq .Lrr_timeout
    cmp x0, #0
    b.lt .Lrr_err
    cmp x0, #13
    b.lt .Lrr_dtls_skip     // short bogus datagram: discard
    mov x14, #28792
    add x15, x23, x14
    str x0, [x15, #0]       // udp_len = nread
    str xzr, [x15, #8]      // udp_pos = 0
    mov x9, x0
    mov x10, #0
    sub x11, x9, x10
1:  add x28, x15, #16
    add x28, x28, x10       // cur record ptr in udp_buf
    // Copy 13B header to [sp+80..92]
    stp x9, x10, [sp, #-16]!
    add x0, sp, #96         // sp+80 + 16
    mov x1, x28
    mov x2, #13
    bl pe_memcpy
    ldp x9, x10, [sp], #16
    ldrb w26, [sp, #80]     // rtype
    ldrb w11, [sp, #91]
    ldrb w12, [sp, #92]
    orr w27, w12, w11, lsl #8 // rec_len
    // Bounds-check record against remaining datagram bytes!
    add x13, x27, #13
    sub x14, x9, x10        // avail = udp_len - udp_pos
    cmp x13, x14
    b.ls 15f
    mov x14, #28792
    add x15, x23, x14
    str xzr, [x15, #0]
    str xzr, [x15, #8]
    b .Lrr_dtls_skip
15: add x10, x10, x13
    mov x14, #28792
    add x15, x23, x14
    cmp x10, x9
    b.lo 2f
    str xzr, [x15, #0]
    str xzr, [x15, #8]
    b 3f
2:  str x10, [x15, #8]
3:  // Check DTLS record epoch against conn->read_epoch!
    ldrb w11, [sp, #83]
    ldrb w12, [sp, #84]
    orr w11, w12, w11, lsl #8 // rec_epoch
    ldr x12, [x23, #88]       // conn->read_epoch
    cmp x11, x12
    b.eq 4f
    // Epoch mismatch: in DTLS 1.3 FINISHED state (read_epoch=3, rec_epoch=2), peer is retransmitting
    // server flight because client Finished was lost -> retransmit saved final flight once!
    cmp x12, #3
    b.ne .Lrr_dtls_skip
    cmp x11, #2
    b.ne .Lrr_dtls_skip
    ldr x13, [x23, #48]
    mov x14, #0xFEFC
    cmp x13, x14
    b.ne .Lrr_dtls_skip
    ldr x13, [x23, #152]    // dtls_st
    cbz x13, .Lrr_dtls_skip
    ldr x14, [x13, #32]     // in_handshake
    cbnz x14, .Lrr_dtls_skip
    ldr x14, [x13, #24]     // flight_rx_started
    cbnz x14, .Lrr_dtls_skip
    ldr x14, [x13, #8]      // flight_cnt
    cbz x14, .Lrr_dtls_skip
    ldr x14, [x13, #48]     // fin_rtx_cnt
    cmp x14, #8
    b.hs .Lrr_dtls_skip
    add x14, x14, #1
    str x14, [x13, #48]
    mov x0, x23
    bl dtls_retransmit_flight
    b .Lrr_dtls_skip
4:  // Copy body out of udp_buf into fresh buffer so subsequent records/writes don't alias
    add x0, x27, #32
    blr x20
    mov x15, x0
    add x1, x28, #13
    mov x2, x27
    bl pe_memcpy
    mov x28, x15
    mov x14, #13
    str x14, [sp, #128]

.Lrr_have_rec:
    ldr x10, [x23, #96]     // enc_active
    tst x10, #2             // bit 1 = read encrypted
    b.ne .Lrr_dec

    // Plaintext: copy to out_buf
    cmp x27, x25
    b.hi .Lrr_err
    mov x0, x24
    mov x1, x28
    mov x2, x27
    bl pe_memcpy
    mov x0, x27
    mov x1, x26
    b 9f

.Lrr_dec:
    // TLS 1.3 middlebox compat: silently skip plaintext ChangeCipherSpec (rtype 0x14)!
    ldr x9, [x23, #48]
    cmp x9, #0x0304
    b.eq 1f
    mov x11, #0xFEFC
    cmp x9, x11
    b.ne 2f
1:  cmp x26, #0x14
    b.eq .Lrr_again
    b .Lrr_dec_tls13
2:  cmp x9, #0x0303
    b.eq .Lrr_dec_tls12
    mov x11, #0xFEFD
    cmp x9, x11
    b.eq .Lrr_dec_tls12
    cmp x9, #0x0300
    b.eq .Lrr_dec_ssl3
    cmp x9, #0x0002
    b.eq .Lrr_dec_ssl2
    b .Lrr_dec_cbc

.Lrr_dec_tls13:
    cmp x27, #17
    b.lo .Lrr_dec_fail
    sub x11, x27, #16       // inner_len
    cmp x11, x25
    b.hi .Lrr_err
    ldr x12, [x23, #24]     // is_dtls
    ldr x13, [x23, #72]     // read_seq
    add x14, x13, #1
    str x14, [x23, #72]
    cbz x12, 1f
    ldr x13, [sp, #83]      // epoch16||seq48 BE from wire DTLS header!
    rev x13, x13
1:  ldr x14, [x23, #304]    // read_iv[0..7]
    ldr w15, [x23, #312]    // read_iv[8..11]
    str x14, [sp, #64]
    str w15, [sp, #72]
    rev x14, x13
    ldr x15, [sp, #68]
    eor x15, x15, x14
    str x15, [sp, #68]      // nonce12
    ldr x14, [sp, #128]     // hdr_len (5 or 13)
    ldr x15, [x23, #56]     // cipher
    mov x9, #0x1303
    cmp x15, x9
    b.eq 2f
    // AES-128-GCM decrypt
    add x9, x28, x11        // tag16
    add x2, sp, #64
    add x3, sp, #80         // aad = header
    mov x10, #1
    sub sp, sp, #48
    str x28, [sp, #0]       // ct
    str x11, [sp, #8]       // pt_len (= inner_len)
    str x24, [sp, #16]      // out
    str x9,  [sp, #24]      // tag16
    str x10, [sp, #32]      // is_dec = 1
    add x0, x23, #256       // read_key
    mov x1, #0
    mov x4, x14
    bl pe_aes_gcm_raw
    add sp, sp, #48
    b 3f
2:  // ChaCha20-Poly1305 decrypt
    add x7, x28, x11
    add x1, sp, #64
    add x2, sp, #80
    mov x9, #1
    sub sp, sp, #48
    str x28, [sp, #0]
    str x11, [sp, #8]
    str x24, [sp, #16]
    str x7,  [sp, #24]
    str x9,  [sp, #32]
    add x0, x23, #256
    mov x3, x14
    bl pe_chacha_poly_raw
    add sp, sp, #48
3:  cmp x0, #0
    b.lt .Lrr_dec_fail
    // Strip trailing zero padding + extract real inner content type
4:  cbz x0, .Lrr_dec_fail
    sub x0, x0, #1
    ldrb w1, [x24, x0]
    cbz w1, 4b
    b 9f

.Lrr_dec_tls12:
    cmp x27, #24
    b.lo .Lrr_dec_fail
    sub x11, x27, #24       // pt_len
    cmp x11, x25
    b.hi .Lrr_err
    ldr x12, [x23, #24]
    ldr x13, [x23, #72]     // read_seq
    add x14, x13, #1
    str x14, [x23, #72]
    cbz x12, 1f
    ldr x13, [sp, #83]      // epoch16||seq48 BE from DTLS header
    rev x13, x13
1:  // nonce12 = read_iv[0..3] || explicit_nonce8 (first 8 bytes of body!)
    ldr w14, [x23, #304]
    str w14, [sp, #64]
    ldr x14, [x28, #0]
    str x14, [sp, #68]
    // AAD13 at [sp+144..156]: seq64BE || rtype || ver16 || pt_len16
    rev x14, x13
    str x14, [sp, #144]
    strb w26, [sp, #152]
    ldr x9, [x23, #48]
    lsr w15, w9, #8
    strb w15, [sp, #153]
    strb w9, [sp, #154]
    lsr w15, w11, #8
    strb w15, [sp, #155]
    strb w11, [sp, #156]
    add x5, x28, #8         // ct
    add x9, x5, x11         // tag16
    add x2, sp, #64         // nonce12
    add x3, sp, #144        // aad13
    mov x10, #1
    sub sp, sp, #48
    str x5,  [sp, #0]       // ct
    str x11, [sp, #8]       // pt_len
    str x24, [sp, #16]      // out
    str x9,  [sp, #24]      // tag16
    str x10, [sp, #32]      // is_dec = 1
    add x0, x23, #256       // read_key
    mov x1, #0
    mov x4, #13
    bl pe_aes_gcm_raw
    add sp, sp, #48
    cmp x0, #0
    b.lt .Lrr_dec_fail
    mov x1, x26
    b 9f

.Lrr_dec_cbc:
    // TLS 1.0 (0x0301), TLS 1.1 (0x0302), DTLS 1.0 (0xFEFF)
    ldr x12, [x23, #24]
    ldr x13, [x23, #72]
    add x14, x13, #1
    str x14, [x23, #72]
    cbz x12, 1f
    ldr x13, [sp, #83]
    rev x13, x13
1:  str x13, [sp, #128]
    ldr x9, [x23, #48]
    cmp x9, #0x0301
    b.eq 2f
    // Explicit 16B IV at start of body
    cmp x27, #48
    b.lo .Lrr_dec_fail
    add x0, sp, #64
    mov x1, x28
    mov x2, #16
    bl pe_memcpy
    add x28, x28, #16
    sub x27, x27, #16
    add x2, sp, #64
    b 3f
2:  cmp x27, #32
    b.lo .Lrr_err
    add x2, x23, #304       // chained conn->read_iv
3:  tst x27, #15
    b.ne .Lrr_dec_fail
    cmp x27, x25
    b.hi .Lrr_err
    add x0, x23, #256       // read_key
    mov x1, #0
    mov x3, x28
    mov x4, x24
    mov x5, x27
    mov x6, #1              // decrypt
    bl pe_aes_cbc
    // Remove TLS padding (last byte = pad_len, total pad = pad_len + 1)
    sub x9, x27, #1
    ldrb w10, [x24, x9]
    add x10, x10, #1
    add x11, x10, #20
    cmp x11, x27
    b.hi .Lrr_dec_fail
    sub x27, x27, x11       // pt_len!
    // Verify HMAC-SHA1
    add x0, x23, #352       // read_mac
    ldr x1, [sp, #128]
    mov x2, x26
    ldr x3, [x23, #48]
    mov x4, x24
    mov x5, x27
    add x6, sp, #96
    bl tls_cbc_mac
    add x0, sp, #96
    add x1, x24, x27
    mov x2, #20
    bl pe_ct_memcmp
    cbnz x0, .Lrr_dec_fail
    mov x0, x27
    mov x1, x26
    b 9f

.Lrr_dec_ssl3:
    cmp x27, #20
    b.lo .Lrr_err
    sub x11, x27, #20
    cmp x11, x25
    b.hi .Lrr_err
    add x0, x23, #656       // rc4_r
    mov x1, x28
    mov x2, x28
    mov x3, x27
    bl pe_rc4_crypt
    ldr x13, [x23, #72]
    add x14, x13, #1
    str x14, [x23, #72]
    add x0, x23, #352       // read_mac
    mov x1, x13
    mov x2, x26
    mov x3, x28
    mov x4, x11
    add x5, sp, #96
    str x11, [sp, #128]
    bl tls_ssl3_mac
    ldr x11, [sp, #128]
    add x0, sp, #96
    add x1, x28, x11
    mov x2, #20
    bl pe_ct_memcmp
    cbnz x0, .Lrr_err
    mov x0, x24
    mov x1, x28
    mov x2, x11
    bl pe_memcpy
    mov x0, x11
    mov x1, x26
    b 9f

.Lrr_dec_ssl2:
    cmp x27, #16
    b.lo .Lrr_err
    sub x11, x27, #16
    cmp x11, x25
    b.hi .Lrr_err
    add x0, x23, #656       // rc4_r
    mov x1, x28
    mov x2, x28
    mov x3, x27
    bl pe_rc4_crypt
    ldr x13, [x23, #72]
    add x14, x13, #1
    str x14, [x23, #72]
    str x13, [sp, #128]
    str x11, [sp, #136]
    // Verify MD5(read_key16 || payload || seq32BE) == x28[0..15]
    add x0, x11, #32
    blr x20
    mov x15, x0
    str x15, [sp, #144]
    add x1, x23, #256       // read_key16
    mov x2, #16
    bl pe_memcpy
    ldr x15, [sp, #144]
    ldr x11, [sp, #136]
    add x0, x15, #16
    add x1, x28, #16
    mov x2, x11
    bl pe_memcpy
    ldr x15, [sp, #144]
    ldr x11, [sp, #136]
    ldr x13, [sp, #128]
    rev w13, w13
    add x9, x15, #16
    str w13, [x9, x11]
    mov x0, x15
    add x1, x11, #20
    add x2, sp, #96
    bl pe_md5_raw
    add x0, sp, #96
    mov x1, x28
    mov x2, #16
    bl pe_ct_memcmp
    cbnz x0, .Lrr_err
    ldr x11, [sp, #136]
    mov x0, x24
    add x1, x28, #16
    mov x2, x11
    bl pe_memcpy
    mov x0, x11
    mov x1, #0x17
    b 9f

.Lrr_dec_fail:
    // RFC 6347 Section 4.1.2.7: invalid DTLS records are silently discarded
    ldr x9, [x23, #24]
    cbz x9, .Lrr_err
.Lrr_dtls_skip:
    ldr x9, [sp, #176]
    add x9, x9, #1
    str x9, [sp, #176]
    cmp x9, #64
    b.lo .Lrr_again
    b .Lrr_err
.Lrr_timeout:
    mov x0, #-2
    mov x1, #0
    b 9f
.Lrr_err:
    mov x0, #-1
    mov x1, #0
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #224
    ret
