// compiler/backend/arm64/prod_ext/tls_record.s
// 100% Pure ARM64 Assembly: Handle Table, Buffered & Non-Blocking Socket I/O (#156, #687),
// Transcript Helper, and Unified 9-Version SSL/TLS/DTLS Record Layer
// (SSL 2.0, SSL 3.0, TLS 1.0, TLS 1.1, TLS 1.2, TLS 1.3, DTLS 1.0, DTLS 1.2, DTLS 1.3)
// Preserves #538 cached AES-GCM/CBC key schedules (TLS_WRITE_AES_CTX=33280, TLS_READ_AES_CTX=33920, 36864B obj).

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
2:  mov x0, #TLS_OBJ_SIZE   // 36864B: conn + rx_buf + udp_buf + write/read AES key/GHASH caches (#538)
    blr x20                 // alloc_fn(36864)
    cbz x0, 8f
    str x0, [sp, #32]
    mov w1, #0
    mov x2, #TLS_OBJ_SIZE
    bl pe_memset
    ldr x1, [sp, #32]
    str x23, [x1, #TLS_MAGIC]
    str x1, [x21, x24, lsl #3]
    mov x0, x24
    b 9f
8:  mov x0, #TLS_ERR_IO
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

// tls_is_sha384_cipher(x0=cipher) -> x0=1 if AES-256-GCM-SHA384 (0x1302/0xC02C/0xC030), else 0 (#683)
tls_is_sha384_cipher:
    mov x9, #0x1302
    cmp x0, x9
    b.eq 1f
    mov x9, #0xC02C
    cmp x0, x9
    b.eq 1f
    mov x9, #0xC030
    cmp x0, x9
    b.eq 1f
    mov x0, #0
    ret
1:  mov x0, #1
    ret

// ============================================================================
// 2. Transcript Append & Buffered/Non-Blocking Socket I/O (TCP + UDP/DTLS)
// ============================================================================
// tls_tr_data(x0=conn) -> x0=tr_ptr, x1=tr_len
tls_tr_data:
    ldr x9, [x0, #TLS_TR_PTR]
    add x10, x0, #TLS_TR_INLINE
    cmp x9, #0
    csel x9, x10, x9, eq
    ldr x1, [x0, #TLS_TR_LEN]
    mov x0, x9
    ret

// tls_tr_append(x0=conn, x1=buf, x2=len) -> x0=0|-1
// Dynamically grows transcript buffer up to 131072 bytes (128 KiB), returning -1 on overflow/OOM.
tls_tr_append:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // conn
    mov x24, x1             // buf
    mov x25, x2             // len
    cbz x25, .Ltra_ok
    mov x11, #131072
    cmp x25, x11
    b.hi .Ltra_err
    ldr x26, [x23, #TLS_TR_LEN]
    add x27, x26, x25       // new_len
    cmp x27, x11
    b.hi .Ltra_err
    ldr x28, [x23, #TLS_TR_PTR]
    ldr x9,  [x23, #TLS_TR_CAP]
    cbnz x28, 1f
    add x28, x23, #TLS_TR_INLINE
    mov x9, #8176
    str x28, [x23, #TLS_TR_PTR]
    str x9,  [x23, #TLS_TR_CAP]
1:  cmp x27, x9
    b.ls 3f
    lsl x9, x9, #1
    mov x10, #16384
    cmp x9, x10
    csel x9, x10, x9, lo
2:  cmp x9, x27
    b.hs 21f
    lsl x9, x9, #1
    b 2b
21: mov x11, #131072
    cmp x9, x11
    csel x9, x11, x9, hi
    str x9, [sp, #-16]!
    mov x0, x9
    blr x20
    ldr x9, [sp], #16
    cbz x0, .Ltra_err
    mov x10, x0             // new_ptr
    cbz x26, 22f
    stp x9, x10, [sp, #-16]!
    mov x0, x10
    mov x1, x28
    mov x2, x26
    bl pe_memcpy
    ldp x9, x10, [sp], #16
22: mov x28, x10
    str x28, [x23, #TLS_TR_PTR]
    str x9,  [x23, #TLS_TR_CAP]
3:  add x0, x28, x26
    mov x1, x24
    mov x2, x25
    bl pe_memcpy
    str x27, [x23, #TLS_TR_LEN]
.Ltra_ok:
    mov x0, #0
    b .Ltra_ret
.Ltra_err:
    mov x0, #TLS_ERR_IO
.Ltra_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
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
    // Validate port range 0..65535 (unsigned rejects <0 and >65535, #684)
    mov x9, #65535
    cmp x1, x9
    b.hi .Lsa_err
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
    // DNS A lookup (pe_dns_query returns 1 on success, 0 on failure, issue #239)
    mov x0, x23
    mov x1, #1
    add x2, sp, #48
    bl pe_dns_query
    cbnz x0, .Lsa_v4_ok
    // Fallback DNS AAAA lookup
    mov x0, x23
    mov x1, #28
    add x2, sp, #48
    bl pe_dns_query
    cbnz x0, .Lsa_v6_ok
.Lsa_err:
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

// .Ltls_is_eagain(x0=syscall_ret) -> x0=1 if EAGAIN/EWOULDBLOCK on current OS, else 0 (#156)
.Ltls_is_eagain:
    mov x9, #-11                // Linux EAGAIN
    mov x10, #-35               // Darwin/FreeBSD EAGAIN
    cmp x22, #0
    csel x9, x10, x9, ne
    cmp x0, x9
    cset x0, eq
    ret

// tls_io_flush_pending(x0=conn) -> x0=0 (empty/flushed) | TLS_ERR_AGAIN(-11) | TLS_ERR_IO(-1) (#156)
tls_io_flush_pending:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0
    add x14, x23, #TLS_HI_BASE
    ldr x25, [x14, #(TLS_TX_PEND_LEN - TLS_HI_BASE)]
    cbz x25, .Lfp_ok
    ldr x24, [x14, #(TLS_TX_BUF_PTR - TLS_HI_BASE)]
    ldr x26, [x14, #(TLS_TX_PEND_POS - TLS_HI_BASE)]
1:  cmp x26, x25
    b.hs .Lfp_done
    ldr x0, [x23, #TLS_FD]
    add x1, x24, x26
    sub x2, x25, x26
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #64                 // Linux write
    mov x16, #4                 // Darwin write
    bl pe_syscall6
    cmp x0, #0
    b.gt 2f
    cmn x0, #4                  // EINTR -> retry immediately!
    b.eq 1b
    bl .Ltls_is_eagain
    cbz x0, .Lfp_err
    // Save partial write progress for resumption (#156)
    add x14, x23, #TLS_HI_BASE
    str x26, [x14, #(TLS_TX_PEND_POS - TLS_HI_BASE)]
    mov x0, #TLS_ERR_AGAIN
    b 9f
2:  add x26, x26, x0
    b 1b
.Lfp_done:
    add x14, x23, #TLS_HI_BASE
    str xzr, [x14, #(TLS_TX_PEND_POS - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_TX_PEND_LEN - TLS_HI_BASE)]
.Lfp_ok:
    mov x0, #0
    b 9f
.Lfp_err:
    add x14, x23, #TLS_HI_BASE
    str xzr, [x14, #(TLS_TX_PEND_POS - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_TX_PEND_LEN - TLS_HI_BASE)]
    mov x0, #TLS_ERR_IO
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls_io_write_frame(x0=conn, x1=buf, x2=len) -> x0=0 | TLS_ERR_AGAIN(-11) | TLS_ERR_IO(-1) (#156)
// buf MUST be conn->tx_buf (or saved into tx_buf_ptr) when partial writes are resumable!
tls_io_write_frame:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0             // conn
    mov x24, x1             // buf
    mov x25, x2             // len
    ldr x9, [x23, #TLS_IS_DTLS]
    cbnz x9, .Lw_udp
    mov x26, #0
1:  cmp x26, x25
    b.hs 2f
    ldr x0, [x23, #TLS_FD]
    add x1, x24, x26
    sub x2, x25, x26
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #64
    mov x16, #4
    bl pe_syscall6
    cmp x0, #0
    b.gt 15f
    cmn x0, #4              // EINTR -> retry
    b.eq 1b
    bl .Ltls_is_eagain
    cbz x0, 8f
    // Non-blocking EAGAIN: persist unsent record tail in conn for resumption (#156)
    add x14, x23, #TLS_HI_BASE
    str x24, [x14, #(TLS_TX_BUF_PTR - TLS_HI_BASE)]
    str x26, [x14, #(TLS_TX_PEND_POS - TLS_HI_BASE)]
    str x25, [x14, #(TLS_TX_PEND_LEN - TLS_HI_BASE)]
    mov x0, #TLS_ERR_AGAIN
    b 9f
15: add x26, x26, x0
    b 1b
2:  mov x0, #0
    b 9f
.Lw_udp:
    ldr x0, [x23, #TLS_FD]
    mov x1, x24
    mov x2, x25
    mov x3, #0
    ldr x5, [x23, #TLS_PEER_SALEN]
    add x4, x23, #TLS_PEER_SA
    cbnz x5, 3f
    mov x4, #0              // connected UDP socket
3:  mov x8, #206
    mov x16, #133
    bl pe_syscall6
    cmp x0, #0
    b.ge 2b
    cmn x0, #4              // EINTR
    b.eq .Lw_udp
    bl .Ltls_is_eagain
    cbz x0, 8f
    mov x0, #TLS_ERR_AGAIN
    b 9f
8:  mov x0, #TLS_ERR_IO
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls_tcp_ensure(x0=conn, x1=need) -> x0=0 (ready) | TLS_ERR_AGAIN(-11) | TLS_ERR_IO(-1) (#156, #687)
// Reads as much as available into reusable 32KB conn->raw_rx_buf in a single read() syscall,
// preserving partial bytes across non-blocking EAGAIN returns!
tls_tcp_ensure:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0             // conn
    mov x24, x1             // need (<= 32768)
    add x14, x23, #TLS_HI_BASE
    ldr x25, [x14, #(TLS_RAW_RX_PTR - TLS_HI_BASE)]
    cbnz x25, 0f
    mov x0, #32768
    blr x20
    cbz x0, .Lte_err
    mov x25, x0
    add x14, x23, #TLS_HI_BASE
    str x25, [x14, #(TLS_RAW_RX_PTR - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
0:  add x14, x23, #TLS_HI_BASE
    ldr x9,  [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    ldr x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    sub x11, x9, x10        // avail
    cmp x11, x24
    b.hs .Lte_ok
    // Compact buffer if pos > 0 and remaining capacity is insufficient for need
    cbz x10, 1f
    cbnz x11, 05f
    str xzr, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    mov x9, #0
    mov x10, #0
    b 1f
05: mov x12, #32768
    sub x12, x12, x10       // capacity from pos
    cmp x12, x24
    b.hs 1f
    mov x0, x25
    add x1, x25, x10
    mov x2, x11
    str x11, [sp, #-16]!
    bl pe_memcpy
    ldr x11, [sp], #16
    add x14, x23, #TLS_HI_BASE
    str x11, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    mov x9, x11
    mov x10, #0
1:  // Loop read(fd, raw_rx_buf + len, 32768 - len) until (len - pos) >= need
    add x14, x23, #TLS_HI_BASE
    ldr x9,  [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    ldr x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    sub x11, x9, x10
    cmp x11, x24
    b.hs .Lte_ok
    mov x2, #32768
    sub x2, x2, x9
    cbz x2, .Lte_err
    ldr x0, [x23, #TLS_FD]
    add x1, x25, x9
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #63             // Linux read
    mov x16, #3             // Darwin read
    bl pe_syscall6
    cmp x0, #0
    b.gt 2f
    cbz x0, .Lte_err        // EOF
    cmn x0, #4              // EINTR -> retry immediately!
    b.eq 1b
    bl .Ltls_is_eagain
    cbz x0, .Lte_err
    mov x0, #TLS_ERR_AGAIN
    b 9f
2:  add x14, x23, #TLS_HI_BASE
    ldr x9, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    add x9, x9, x0
    str x9, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    b 1b
.Lte_ok:
    mov x0, #0
    b 9f
.Lte_err:
    mov x0, #TLS_ERR_IO
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls_io_udp_recv(x0=conn, x1=buf, x2=max_len) -> x0=nread | TLS_ERR_AGAIN | TLS_ERR_IO
tls_io_udp_recv:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0
    mov x24, x1
    mov x25, x2
0:  mov w9, #32
    str w9, [sp, #48]
    ldr x0, [x23, #TLS_FD]
    mov x1, x24
    mov x2, x25
    mov x3, #0
    add x4, x23, #TLS_PEER_SA
    add x5, sp, #48
    ldr x10, [x23, #TLS_PEER_SALEN]
    cbz x10, 1f
    // Already have peer_sa: pass NULL src_addr/addrlen to recvfrom
    mov x4, #0
    mov x5, #0
1:  mov x8, #207
    mov x16, #29
    bl pe_syscall6
    cmp x0, #0
    b.gt 2f
    cbz x0, 8f
    cmn x0, #4              // EINTR -> retry
    b.eq 0b
    bl .Ltls_is_eagain
    cbz x0, 8f
    mov x0, #TLS_ERR_AGAIN
    b 9f
2:  ldr x10, [x23, #TLS_PEER_SALEN]
    cbnz x10, 9f
    ldr w9, [sp, #48]
    str x9, [x23, #TLS_PEER_SALEN]
    b 9f
8:  mov x0, #TLS_ERR_IO
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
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
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, x3
    mov x27, x4
    mov x28, x5
    add x0, x27, #80
    blr x20
    str x0, [sp, #64]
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
    add x2, sp, #80
    bl pe_sha1_raw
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
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, x3
    mov x27, x4
    mov x28, x5
    str x6, [sp, #-16]!
    add x0, x28, #16
    blr x20
    mov x9, x0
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
//    tls_send_record(x0=conn, x1=rtype, x2=payload, x3=len) -> x0=0 | TLS_ERR_AGAIN(-11) | TLS_ERR_IO(-1)
//    Reuses conn->tx_buf (20480B) and encrypts TLS 1.3 records in-place (#687, #156).
// ============================================================================
// tls_check_write_seq(x0=conn) -> x0=0 ok, -1 wrap (H10: prevent 48b DTLS / 64b TLS nonce reuse!)
tls_check_write_seq:
    ldr x9, [x0, #TLS_WRITE_SEQ]
    ldr x10, [x0, #TLS_IS_DTLS]
    cbnz x10, 1f
    cmn x9, #1
    b.eq 8f
    mov x0, #0
    ret
1:  mov x11, #0xFFFFFFFFFFFF
    cmp x9, x11
    b.hs 8f
    mov x0, #0
    ret
8:  mov x0, #-1
    ret

// tls_dtls_replay_check(x0=conn, x1=epoch_seq64) -> x0=1 ok, 0 reject (H10: RFC 6347 §4.1.2.6)
tls_dtls_replay_check:
    lsr x9, x1, #48                     // epoch
    and x10, x1, #0xFFFFFFFFFFFF        // seq48
    mov x11, #0xFFFFFFFFFFFF
    cmp x10, x11
    b.hs 8f                             // reject 48-bit wrap
    ldr x12, [x0, #TLS_READ_EPOCH]
    cmp x9, x12
    b.ne 8f                             // wrong epoch
    add x14, x0, #TLS_HI_BASE
    ldr x12, [x14, #(TLS_DTLS_REPLAY_MAX - TLS_HI_BASE)]
    cbz x12, 7f                         // empty window
    ldr x13, [x14, #(TLS_DTLS_REPLAY_EPOCH - TLS_HI_BASE)]
    cmp x9, x13
    b.ne 7f                             // new epoch
    sub x12, x12, #1                    // max_seq
    cmp x10, x12
    b.hi 7f                             // newer than max_seq
    sub x13, x12, x10                   // diff = max_seq - seq48
    cmp x13, #64
    b.hs 8f                             // too old
    ldr x15, [x14, #(TLS_DTLS_REPLAY_MASK - TLS_HI_BASE)]
    lsr x15, x15, x13
    tbnz x15, #0, 8f                    // duplicate
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// tls_dtls_replay_update(x0=conn, x1=epoch_seq64) — call ONLY after AEAD/MAC verification succeeds!
tls_dtls_replay_update:
    lsr x9, x1, #48                     // epoch
    and x10, x1, #0xFFFFFFFFFFFF        // seq48
    add x14, x0, #TLS_HI_BASE
    ldr x11, [x14, #(TLS_DTLS_REPLAY_MAX - TLS_HI_BASE)]
    cbz x11, 1f
    ldr x12, [x14, #(TLS_DTLS_REPLAY_EPOCH - TLS_HI_BASE)]
    cmp x9, x12
    b.ne 1f
    sub x11, x11, #1                    // max_seq
    cmp x10, x11
    b.hi 2f
    sub x12, x11, x10                   // diff (< 64)
    mov x13, #1
    lsl x13, x13, x12
    ldr x15, [x14, #(TLS_DTLS_REPLAY_MASK - TLS_HI_BASE)]
    orr x15, x15, x13
    str x15, [x14, #(TLS_DTLS_REPLAY_MASK - TLS_HI_BASE)]
    ret
2:  sub x12, x10, x11                   // shift = seq48 - max_seq
    mov x13, #1
    cmp x12, #64
    b.hs 3f
    ldr x15, [x14, #(TLS_DTLS_REPLAY_MASK - TLS_HI_BASE)]
    lsl x15, x15, x12
    orr x13, x15, #1
3:  add x10, x10, #1
    str x10, [x14, #(TLS_DTLS_REPLAY_MAX - TLS_HI_BASE)]
    str x13, [x14, #(TLS_DTLS_REPLAY_MASK - TLS_HI_BASE)]
    ret
1:  str x9, [x14, #(TLS_DTLS_REPLAY_EPOCH - TLS_HI_BASE)]
    add x10, x10, #1
    str x10, [x14, #(TLS_DTLS_REPLAY_MAX - TLS_HI_BASE)]
    mov x13, #1
    str x13, [x14, #(TLS_DTLS_REPLAY_MASK - TLS_HI_BASE)]
    ret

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

    // Flush any previously interrupted partial non-blocking write first (#156)
    mov x0, x23
    bl tls_io_flush_pending
    cmp x0, #0
    b.lt .Lsr_ret

    // Reuse 20480B frame buffer in conn->tx_buf_ptr (or allocate larger if needed, #687)
    add x9, x26, #128
    mov x10, #20480
    cmp x9, x10
    b.hi 01f
    add x14, x23, #TLS_HI_BASE
    ldr x27, [x14, #(TLS_TX_BUF_PTR - TLS_HI_BASE)]
    cbnz x27, 02f
    mov x0, #20480
    blr x20
    cbz x0, .Lsr_err
    mov x27, x0
    add x14, x23, #TLS_HI_BASE
    str x27, [x14, #(TLS_TX_BUF_PTR - TLS_HI_BASE)]
    b 02f
01: mov x0, x9
    blr x20
    cbz x0, .Lsr_err
    mov x27, x0
02:
    ldr x9, [x23, #TLS_NEG_VER]
    ldr x10, [x23, #TLS_ENC_ACTIVE]
    tst x10, #1
    b.ne .Lsr_enc

    // --- PLAINTEXT RECORD ---
    cmp x9, #0x0002
    b.eq .Lsr_plain_ssl2
    ldr x11, [x23, #TLS_IS_DTLS]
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
    bl tls_io_write_frame
    b .Lsr_ret

.Lsr_plain_ssl2:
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
    bl tls_io_write_frame
    b .Lsr_ret

.Lsr_plain_dtls:
    mov x0, x23
    bl tls_check_write_seq
    cbnz x0, .Lsr_err
    ldr x9, [x23, #TLS_NEG_VER]
    mov w12, w9
    mov w13, #0xFEFC
    cmp w12, w13
    mov w13, #0xFEFD
    csel w12, w13, w12, eq
    strb w24, [x27, #0]
    lsr w13, w12, #8
    strb w13, [x27, #1]
    strb w12, [x27, #2]
    ldr x13, [x23, #TLS_WRITE_EPOCH]
    lsr w14, w13, #8
    strb w14, [x27, #3]
    strb w13, [x27, #4]
    ldr x14, [x23, #TLS_WRITE_SEQ]
    add x15, x14, #1
    str x15, [x23, #TLS_WRITE_SEQ]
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
    bl tls_io_write_frame
    b .Lsr_ret

    // --- ENCRYPTED RECORD (ALL 9 VERSIONS!) ---
.Lsr_enc:
    mov x0, x23
    bl tls_check_write_seq
    cbnz x0, .Lsr_err
    ldr x9, [x23, #TLS_NEG_VER]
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
    b .Lsr_enc_cbc

.Lsr_enc_tls13:
    // TLS 1.3 (0x0304) & DTLS 1.3 (0xFEFC): in-place encryption in tx_buf (#687)!
    // Supports AES-128-GCM (0x1301), AES-256-GCM (0x1302, #683), ChaCha20-Poly1305 (0x1303).
    add x10, x26, #1        // inner_len = plen + 1
    add x11, x10, #16       // ct_with_tag_len
    ldr x12, [x23, #TLS_IS_DTLS]
    ldr x13, [x23, #TLS_WRITE_SEQ]
    add x14, x13, #1
    str x14, [x23, #TLS_WRITE_SEQ]
    cbz x12, 1f
    ldr x14, [x23, #TLS_WRITE_EPOCH]
    orr x13, x13, x14, lsl #48
1:  ldr x14, [x23, #TLS_WRITE_IV]
    ldr w15, [x23, #(TLS_WRITE_IV + 8)]
    str x14, [sp, #64]
    str w15, [sp, #72]
    rev x14, x13
    ldr x15, [sp, #68]
    eor x15, x15, x14
    str x15, [sp, #68]      // nonce12 ready at [sp+64..75]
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
    mov x14, #5
    b 3f
2:  // 13-byte DTLS 1.3 header
    mov w14, #0x17
    strb w14, [x27, #0]
    mov w14, #0xFE
    strb w14, [x27, #1]
    mov w14, #0xFC
    strb w14, [x27, #2]
    rev x15, x13
    str x15, [x27, #3]
    lsr w14, w11, #8
    strb w14, [x27, #11]
    strb w11, [x27, #12]
    mov x14, #13
3:  str x14, [sp, #128]     // hdr_len
    str x11, [sp, #136]     // ct_with_tag_len
    // Copy payload + inner content type directly into tx_buf + hdr_len and encrypt in place (#687)!
    add x28, x27, x14       // in_out = frame + hdr_len
    mov x0, x28
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    strb w24, [x28, x26]    // append inner content type
    ldr x14, [sp, #128]     // hdr_len
    add x10, x26, #1        // inner_len
    ldr x15, [x23, #TLS_CIPHER]
    mov x9, #0x1303
    cmp x15, x9
    b.eq 4f
    // AES-128-GCM (0x1301) or AES-256-GCM (0x1302, #683)
    mov x0, x15
    bl tls_is_sha384_cipher
    mov x1, x0              // is256 (0 or 1)
    ldr x14, [sp, #128]
    add x10, x26, #1
    add x9, x28, x10        // tag16
    add x2, sp, #64         // nonce12 (compute BEFORE sub sp!)
    sub sp, sp, #48
    str x28, [sp, #0]       // in  = frame + hdr_len (in-place!)
    str x10, [sp, #8]       // in_len = plen + 1
    str x28, [sp, #16]      // out = frame + hdr_len (in-place!)
    str x9,  [sp, #24]      // tag16
    str xzr, [sp, #32]      // is_dec = 0
    add x0, x23, #TLS_WRITE_KEY
    mov x3, x27             // aad = header
    mov x4, x14             // aad_len
    mov x5, #TLS_WRITE_AES_CTX
    add x5, x23, x5         // write_aes_ctx (#538)
    bl pe_aes_gcm_cached
    add sp, sp, #48
    b 5f
4:  // NEON ChaCha20-Poly1305 (in-place!)
    add x7, x28, x10        // tag16
    add x1, sp, #64         // nonce12
    sub sp, sp, #48
    str x28, [sp, #0]
    str x10, [sp, #8]
    str x28, [sp, #16]
    str x7,  [sp, #24]
    str xzr, [sp, #32]
    add x0, x23, #TLS_WRITE_KEY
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
    bl tls_io_write_frame
    b .Lsr_ret

.Lsr_enc_tls12:
    // TLS 1.2 (0x0303) & DTLS 1.2 (0xFEFD): AES-128-GCM / AES-256-GCM (#683)
    ldr x12, [x23, #TLS_IS_DTLS]
    ldr x13, [x23, #TLS_WRITE_SEQ]
    add x14, x13, #1
    str x14, [x23, #TLS_WRITE_SEQ]
    cbz x12, 1f
    ldr x14, [x23, #TLS_WRITE_EPOCH]
    orr x13, x13, x14, lsl #48
1:  ldr w14, [x23, #TLS_WRITE_IV]
    str w14, [sp, #64]
    rev x14, x13
    str x14, [sp, #68]      // explicit_nonce8
    // AAD13 at [sp+80..92]: seq64BE || rtype || ver16 || plen16
    str x14, [sp, #80]
    strb w24, [sp, #88]
    ldr x9, [x23, #TLS_NEG_VER]
    lsr w15, w9, #8
    strb w15, [sp, #89]
    strb w9, [sp, #90]
    lsr w15, w26, #8
    strb w15, [sp, #91]
    strb w26, [sp, #92]
    add x11, x26, #24
    cbnz x12, 2f
    strb w24, [x27, #0]
    mov w15, #0x03
    strb w15, [x27, #1]
    strb w15, [x27, #2]
    lsr w15, w11, #8
    strb w15, [x27, #3]
    strb w11, [x27, #4]
    mov x28, #5
    b 3f
2:  strb w24, [x27, #0]
    mov w15, #0xFE
    strb w15, [x27, #1]
    mov w15, #0xFD
    strb w15, [x27, #2]
    str x14, [x27, #3]
    lsr w15, w11, #8
    strb w15, [x27, #11]
    strb w11, [x27, #12]
    mov x28, #13
3:  str x14, [x27, x28]     // explicit_nonce8
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x1, x0              // is256 (0 or 1, #683)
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
    add x0, x23, #TLS_WRITE_KEY
    mov x4, #13
    mov x5, #TLS_WRITE_AES_CTX
    add x5, x23, x5         // write_aes_ctx (#538)
    bl pe_aes_gcm_cached
    add sp, sp, #48
    cmp x0, #0
    b.lt .Lsr_err
    mov x0, x23
    mov x1, x27
    add x2, x28, x26
    add x2, x2, #24
    bl tls_io_write_frame
    b .Lsr_ret

.Lsr_enc_cbc:
    // TLS 1.0 (0x0301, chained IV), TLS 1.1 (0x0302, explicit IV), DTLS 1.0 (0xFEFF, explicit IV)
    ldr x12, [x23, #TLS_IS_DTLS]
    ldr x13, [x23, #TLS_WRITE_SEQ]
    add x14, x13, #1
    str x14, [x23, #TLS_WRITE_SEQ]
    cbz x12, 1f
    ldr x14, [x23, #TLS_WRITE_EPOCH]
    orr x13, x13, x14, lsl #48
1:  str x13, [sp, #128]
    add x0, x23, #TLS_WRITE_MAC
    mov x1, x13
    mov x2, x24
    ldr x3, [x23, #TLS_NEG_VER]
    mov x4, x25
    mov x5, x26
    add x6, sp, #96
    bl tls_cbc_mac
    add x9, x26, #20
    and x10, x9, #15
    mov x11, #16
    sub x11, x11, x10
    add x28, x9, x11
    str x28, [sp, #136]
    str x11, [sp, #144]
    add x0, x28, #32
    blr x20
    str x0, [sp, #152]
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
    ldr x9, [x23, #TLS_NEG_VER]
    cmp x9, #0x0301
    b.eq 2f
    // Explicit 16B random IV (NOTE: pe_getrandom clobbers x9 on macOS, #610!)
    add x0, sp, #64
    mov x1, #16
    bl pe_getrandom
    cbnz x0, .Lsr_err
    mov x10, #16
    b 3f
2:  mov x10, #0
3:  str x10, [sp, #160]
    ldr x9, [x23, #TLS_NEG_VER] // Reload neg_ver AFTER pe_getrandom (#610)!
    ldr x11, [sp, #136]
    add x11, x11, x10
    ldr x12, [x23, #TLS_IS_DTLS]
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
5:  str x14, [sp, #168]
    cbz x10, 6f
    add x0, x27, x14
    add x1, sp, #64
    mov x2, #16
    bl pe_memcpy
    add x2, sp, #64
    b 7f
6:  add x2, x23, #TLS_WRITE_IV
7:  ldr x14, [sp, #168]
    ldr x10, [sp, #160]
    add x0, x23, #TLS_WRITE_KEY
    mov x1, #0
    ldr x3, [sp, #152]
    add x4, x27, x14
    add x4, x4, x10
    ldr x5, [sp, #136]
    mov x6, #0
    mov x7, #TLS_WRITE_AES_CTX
    add x7, x23, x7         // write_aes_ctx (#538)
    bl pe_aes_cbc_tls_cached
    ldr x14, [sp, #168]
    ldr x10, [sp, #160]
    ldr x11, [sp, #136]
    mov x0, x23
    mov x1, x27
    add x2, x14, x10
    add x2, x2, x11
    bl tls_io_write_frame
    b .Lsr_ret

.Lsr_enc_ssl3:
    ldr x13, [x23, #TLS_WRITE_SEQ]
    add x14, x13, #1
    str x14, [x23, #TLS_WRITE_SEQ]
    add x0, x23, #TLS_WRITE_MAC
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
    add x0, x23, #TLS_RC4_W
    add x1, x27, #5
    mov x2, x1
    add x3, x26, #20
    bl pe_rc4_crypt
    mov x0, x23
    mov x1, x27
    add x2, x26, #25
    bl tls_io_write_frame
    b .Lsr_ret

.Lsr_enc_ssl2:
    ldr x13, [x23, #TLS_WRITE_SEQ]
    add x14, x13, #1
    str x14, [x23, #TLS_WRITE_SEQ]
    str x13, [sp, #128]
    add x0, x26, #32
    blr x20
    mov x28, x0
    add x1, x23, #TLS_WRITE_KEY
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
    add x2, sp, #96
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
    add x0, x23, #TLS_RC4_W
    add x1, x27, #2
    mov x2, x1
    add x3, x26, #16
    bl pe_rc4_crypt
    mov x0, x23
    mov x1, x27
    add x2, x26, #18
    bl tls_io_write_frame
    b .Lsr_ret

.Lsr_err:
    mov x0, #TLS_ERR_IO
.Lsr_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// ============================================================================
// 5. Unified 9-Version Record Receiver:
//    tls_recv_record(x0=conn, x1=out_buf, x2=max_len)
//      -> x0 = plen (>=0) | TLS_ERR_AGAIN(-11) | TLS_ERR_OVERFLOW(-5) | TLS_ERR_BAD_MAC(-4) | TLS_ERR_IO(-1)
//         x1 = rtype
//    Uses buffered single-read TCP socket buffer (#687) & preserves partial records on EAGAIN (#156)!
// ============================================================================
tls_recv_record:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..79]: nonce12/iv16, [sp+80..95]: aad13/hdr13, [sp+96..127]: mac/tag
    mov x23, x0             // conn
    mov x24, x1             // out_buf
    mov x25, x2             // max_len
    str xzr, [sp, #160]     // ccs_cnt = 0 (H10: bound consecutive CCS records)

.Lrr_again:
    ldr x9, [x23, #TLS_NEG_VER]
    ldr x10, [x23, #TLS_IS_DTLS]
    cbnz x10, .Lrr_read_dtls
    cmp x9, #0x0002
    b.eq .Lrr_read_ssl2

    // Ensure 5-byte TLS/SSL3 header is buffered (without advancing pos yet, #156 & #687!)
    mov x0, x23
    mov x1, #5
    bl tls_tcp_ensure
    cmp x0, #0
    b.lt .Lrr_err_code
    add x14, x23, #TLS_HI_BASE
    ldr x9,  [x14, #(TLS_RAW_RX_PTR - TLS_HI_BASE)]
    ldr x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    add x9, x9, x10
    ldrb w26, [x9, #0]      // rtype
    ldrb w11, [x9, #3]
    ldrb w12, [x9, #4]
    orr w27, w12, w11, lsl #8 // rec_len
    mov x13, #18432
    cmp x27, x13
    b.hi .Lrr_err_ovf
    // Ensure full (5 + rec_len) bytes are buffered (1 syscall total if already arrived!)
    mov x0, x23
    add x1, x27, #5
    bl tls_tcp_ensure
    cmp x0, #0
    b.lt .Lrr_err_code
    // Re-fetch ptr/pos (tls_tcp_ensure may have compacted raw_rx_buf!)
    add x14, x23, #TLS_HI_BASE
    ldr x9,  [x14, #(TLS_RAW_RX_PTR - TLS_HI_BASE)]
    ldr x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    ldr x11, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    add x12, x9, x10
    // Copy 5-byte header to [sp+80..84] for AAD
    ldr w13, [x12, #0]
    str w13, [sp, #80]
    ldrb w13, [x12, #4]
    strb w13, [sp, #84]
    add x28, x12, #5        // raw body in raw_rx_buf (ZERO alloc, ZERO copy!)
    add x10, x10, #5
    add x10, x10, x27
    cmp x10, x11
    b.lo 01f
    str xzr, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    b 02f
01: str x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
02: mov x14, #5
    str x14, [sp, #128]
    b .Lrr_have_rec

.Lrr_read_ssl2:
    mov x0, x23
    mov x1, #2
    bl tls_tcp_ensure
    cmp x0, #0
    b.lt .Lrr_err_code
    add x14, x23, #TLS_HI_BASE
    ldr x9,  [x14, #(TLS_RAW_RX_PTR - TLS_HI_BASE)]
    ldr x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    add x9, x9, x10
    ldrb w11, [x9, #0]
    ldrb w12, [x9, #1]
    and w11, w11, #0x7F
    orr w27, w12, w11, lsl #8
    cmp x27, #16384
    b.hi .Lrr_err_ovf
    mov x0, x23
    add x1, x27, #2
    bl tls_tcp_ensure
    cmp x0, #0
    b.lt .Lrr_err_code
    add x14, x23, #TLS_HI_BASE
    ldr x9,  [x14, #(TLS_RAW_RX_PTR - TLS_HI_BASE)]
    ldr x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    ldr x11, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    add x28, x9, x10
    add x28, x28, #2
    add x10, x10, #2
    add x10, x10, x27
    cmp x10, x11
    b.lo 03f
    str xzr, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    b 04f
03: str x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
04: mov x26, #0x17
    b .Lrr_have_rec

.Lrr_read_dtls:
    // Multi-record UDP datagram aware reader (TLS_UDP_LEN / TLS_UDP_POS / TLS_UDP_BUF)
    mov x14, #TLS_UDP_LEN
    add x15, x23, x14
    ldr x9, [x15, #0]
    ldr x10, [x15, #8]
    sub x11, x9, x10
    cmp x11, #13
    b.hs 1f
    mov x0, x23
    add x1, x15, #16
    mov x2, #4080
    bl tls_io_udp_recv
    cmp x0, #0
    b.lt .Lrr_err_code
    cmp x0, #13
    b.lt .Lrr_err
    mov x14, #TLS_UDP_LEN
    add x15, x23, x14
    str x0, [x15, #0]
    str xzr, [x15, #8]
    mov x9, x0
    mov x10, #0
    sub x11, x9, x10
1:  add x28, x15, #16
    add x28, x28, x10
    stp x9, x10, [sp, #-16]!
    add x0, sp, #96         // sp+80 + 16
    mov x1, x28
    mov x2, #13
    bl pe_memcpy
    ldp x9, x10, [sp], #16
    ldrb w26, [sp, #80]     // rtype
    ldrb w11, [sp, #91]
    ldrb w12, [sp, #92]
    orr w27, w12, w11, lsl #8
    add x13, x27, #13
    add x10, x10, x13
    cmp x10, x9
    b.hi .Lrr_err
    mov x14, #TLS_UDP_LEN
    add x15, x23, x14
    cmp x10, x9
    b.lo 2f
    str xzr, [x15, #0]
    str xzr, [x15, #8]
    b 3f
2:  str x10, [x15, #8]
3:  add x0, x27, #32
    blr x20
    cbz x0, .Lrr_err
    mov x15, x0
    add x1, x28, #13
    mov x2, x27
    bl pe_memcpy
    mov x28, x15
    mov x14, #13
    str x14, [sp, #128]

.Lrr_have_rec:
    ldr x10, [x23, #TLS_ENC_ACTIVE]
    tst x10, #2             // bit 1 = read encrypted
    b.ne .Lrr_dec

    // Plaintext: copy to out_buf
    cmp x27, x25
    b.hi .Lrr_err_ovf
    mov x0, x24
    mov x1, x28
    mov x2, x27
    bl pe_memcpy
    mov x0, x27
    mov x1, x26
    b 9f

.Lrr_dec:
    // TLS 1.3 middlebox compat: silently skip plaintext ChangeCipherSpec (rtype 0x14)!
    ldr x9, [x23, #TLS_NEG_VER]
    cmp x9, #0x0304
    b.eq 1f
    mov x11, #0xFEFC
    cmp x9, x11
    b.ne 2f
1:  cmp x26, #0x14
    b.ne .Lrr_dec_tls13
    ldr x9, [sp, #160]
    add x9, x9, #1
    cmp x9, #2
    b.hi .Lrr_err_unexp
    str x9, [sp, #160]
    b .Lrr_again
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
    b.lo .Lrr_err_mac
    sub x11, x27, #16       // inner_len
    cmp x11, x25
    b.hi .Lrr_err_ovf
    ldr x12, [x23, #TLS_IS_DTLS]
    cbnz x12, 10f
    ldr x13, [x23, #TLS_READ_SEQ]
    cmn x13, #1             // guard 64-bit seq wrap (H10)
    b.eq .Lrr_err_mac
    add x14, x13, #1
    str x14, [x23, #TLS_READ_SEQ]
    b 1f
10: ldr x13, [sp, #83]
    rev x13, x13
    str x13, [sp, #168]     // dtls_eseq
    mov x0, x23
    mov x1, x13
    bl tls_dtls_replay_check
    cbz x0, .Lrr_err_mac
    ldr x13, [sp, #168]
    sub x11, x27, #16
1:  ldr x14, [x23, #TLS_READ_IV]
    ldr w15, [x23, #(TLS_READ_IV + 8)]
    str x14, [sp, #64]
    str w15, [sp, #72]
    rev x14, x13
    ldr x15, [sp, #68]
    eor x15, x15, x14
    str x15, [sp, #68]      // nonce12
    ldr x14, [sp, #128]     // hdr_len (5 or 13)
    ldr x15, [x23, #TLS_CIPHER]
    mov x9, #0x1303
    cmp x15, x9
    b.eq 2f
    // AES-128-GCM (0x1301) or AES-256-GCM (0x1302, #683) decrypt
    mov x0, x15
    bl tls_is_sha384_cipher
    mov x1, x0              // is256
    sub x11, x27, #16
    ldr x14, [sp, #128]
    add x9, x28, x11        // tag16
    add x2, sp, #64
    add x3, sp, #80         // aad = header
    mov x10, #1
    sub sp, sp, #48
    str x28, [sp, #0]
    str x11, [sp, #8]
    str x24, [sp, #16]
    str x9,  [sp, #24]
    str x10, [sp, #32]      // is_dec = 1
    add x0, x23, #TLS_READ_KEY
    mov x4, x14
    mov x5, #TLS_READ_AES_CTX
    add x5, x23, x5         // read_aes_ctx (#538)
    bl pe_aes_gcm_cached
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
    add x0, x23, #TLS_READ_KEY
    mov x3, x14
    bl pe_chacha_poly_raw
    add sp, sp, #48
3:  cmp x0, #0
    b.lt .Lrr_err_mac
    // Update DTLS anti-replay window ONLY after AEAD authentication succeeds (H10)
    ldr x12, [x23, #TLS_IS_DTLS]
    cbz x12, 4f
    str x0, [sp, #176]
    mov x0, x23
    ldr x1, [sp, #168]
    bl tls_dtls_replay_update
    ldr x0, [sp, #176]
    // Strip trailing zero padding + extract real inner content type
4:  cbz x0, 41f
    sub x0, x0, #1
    ldrb w1, [x24, x0]
    cbz w1, 4b
    b 9f
41: mov x0, x24
    mov w1, #0
    sub x2, x27, #16
    bl pe_memset
    b .Lrr_err_mac

.Lrr_dec_tls12:
    cmp x27, #24
    b.lo .Lrr_err_mac
    sub x11, x27, #24
    cmp x11, x25
    b.hi .Lrr_err_ovf
    ldr x12, [x23, #TLS_IS_DTLS]
    cbnz x12, 10f
    ldr x13, [x23, #TLS_READ_SEQ]
    cmn x13, #1             // guard 64-bit seq wrap (H10)
    b.eq .Lrr_err_mac
    add x14, x13, #1
    str x14, [x23, #TLS_READ_SEQ]
    b 1f
10: ldr x13, [sp, #83]
    rev x13, x13
    str x13, [sp, #168]
    mov x0, x23
    mov x1, x13
    bl tls_dtls_replay_check
    cbz x0, .Lrr_err_mac
    ldr x13, [sp, #168]
    sub x11, x27, #24
1:  ldr w14, [x23, #TLS_READ_IV]
    str w14, [sp, #64]
    ldr x14, [x28, #0]
    str x14, [sp, #68]
    rev x14, x13
    str x14, [sp, #144]
    strb w26, [sp, #152]
    ldr x9, [x23, #TLS_NEG_VER]
    lsr w15, w9, #8
    strb w15, [sp, #153]
    strb w9, [sp, #154]
    lsr w15, w11, #8
    strb w15, [sp, #155]
    strb w11, [sp, #156]
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x1, x0              // is256 (#683)
    sub x11, x27, #24
    add x5, x28, #8         // ct
    add x9, x5, x11         // tag16
    add x2, sp, #64
    add x3, sp, #144
    mov x10, #1
    sub sp, sp, #48
    str x5,  [sp, #0]
    str x11, [sp, #8]
    str x24, [sp, #16]
    str x9,  [sp, #24]
    str x10, [sp, #32]      // is_dec = 1
    add x0, x23, #TLS_READ_KEY
    mov x4, #13
    mov x5, #TLS_READ_AES_CTX
    add x5, x23, x5         // read_aes_ctx (#538)
    bl pe_aes_gcm_cached
    add sp, sp, #48
    cmp x0, #0
    b.lt .Lrr_err_mac
    ldr x12, [x23, #TLS_IS_DTLS]
    cbz x12, 11f
    str x0, [sp, #176]
    mov x0, x23
    ldr x1, [sp, #168]
    bl tls_dtls_replay_update
    ldr x0, [sp, #176]
11: mov x1, x26
    b 9f

.Lrr_dec_cbc:
    ldr x12, [x23, #TLS_IS_DTLS]
    cbnz x12, 10f
    ldr x13, [x23, #TLS_READ_SEQ]
    cmn x13, #1             // guard 64-bit seq wrap (H10)
    b.eq .Lrr_err_mac
    add x14, x13, #1
    str x14, [x23, #TLS_READ_SEQ]
    b 1f
10: ldr x13, [sp, #83]
    rev x13, x13
    str x13, [sp, #168]
    mov x0, x23
    mov x1, x13
    bl tls_dtls_replay_check
    cbz x0, .Lrr_err_mac
    ldr x13, [sp, #168]
1:  str x13, [sp, #128]
    ldr x9, [x23, #TLS_NEG_VER]
    cmp x9, #0x0301
    b.eq 2f
    cmp x27, #48
    b.lo .Lrr_err_mac
    add x0, sp, #64
    mov x1, x28
    mov x2, #16
    bl pe_memcpy
    add x28, x28, #16
    sub x27, x27, #16
    add x2, sp, #64
    b 3f
2:  cmp x27, #32
    b.lo .Lrr_err_mac
    add x2, x23, #TLS_READ_IV
3:  tst x27, #15
    b.ne .Lrr_err_mac
    cmp x27, x25
    b.hi .Lrr_err_ovf
    str x27, [sp, #184]     // save cbc_total_len for zero-on-fail (H7)
    add x0, x23, #TLS_READ_KEY
    mov x1, #0
    mov x3, x28
    mov x4, x24
    mov x5, x27
    mov x6, #1
    mov x7, #TLS_READ_AES_CTX
    add x7, x23, x7         // read_aes_ctx (#538)
    bl pe_aes_cbc_tls_cached
    // H7: Constant-time full padding validation + unconditional HMAC + zero output on fail
    sub x9, x27, #1
    ldrb w10, [x24, x9]     // pad_val (0..255)
    add x11, x10, #21       // pad_bytes + 20 = pad_val + 1 + 20
    cmp x11, x27
    cset x12, hi            // pad_err = (pad_val + 21 > cbc_len) ? 1 : 0
    sub x13, x27, x11       // candidate pt_len
    cmp x11, x27
    csel x13, xzr, x13, hi  // eff_pt_len = valid ? (cbc_len - pad_val - 21) : 0
    str x13, [sp, #192]
    // Constant-time scan over min(256, cbc_len) trailing bytes
    mov x14, #256
    cmp x27, x14
    csel x14, x27, x14, lo  // scan_len = min(256, cbc_len)
    mov x15, #0             // k = 0..scan_len-1
.Lcbc_pad_lp:
    cmp x15, x14
    b.hs .Lcbc_pad_done
    sub x16, x9, x15        // idx = cbc_len - 1 - k
    ldrb w17, [x24, x16]
    eor w17, w17, w10       // b ^ pad_val
    cmp x15, x10
    csetm w0, ls            // mask = (k <= pad_val) ? 0xFFFFFFFF : 0
    and w17, w17, w0
    orr x12, x12, x17
    add x15, x15, #1
    b .Lcbc_pad_lp
.Lcbc_pad_done:
    str x12, [sp, #176]     // save pad_err
    // Always compute HMAC over clamped eff_pt_len (never branch before HMAC!)
    add x0, x23, #TLS_READ_MAC
    ldr x1, [sp, #128]
    mov x2, x26
    ldr x3, [x23, #TLS_NEG_VER]
    mov x4, x24
    ldr x5, [sp, #192]
    add x6, sp, #96
    bl tls_cbc_mac
    ldr x27, [sp, #192]     // eff_pt_len
    add x0, sp, #96
    add x1, x24, x27
    mov x2, #20
    bl pe_ct_memcmp
    ldr x12, [sp, #176]     // pad_err
    orr x0, x0, x12
    cbnz x0, .Lcbc_fail_zero
    ldr x12, [x23, #TLS_IS_DTLS]
    cbz x12, 12f
    mov x0, x23
    ldr x1, [sp, #168]
    bl tls_dtls_replay_update
12: mov x0, x27
    mov x1, x26
    b 9f
.Lcbc_fail_zero:
    mov x0, x24
    mov w1, #0
    ldr x2, [sp, #184]
    bl pe_memset
    b .Lrr_err_mac

.Lrr_dec_ssl3:
    cmp x27, #20
    b.lo .Lrr_err_mac
    sub x11, x27, #20
    cmp x11, x25
    b.hi .Lrr_err_ovf
    add x0, x23, #TLS_RC4_R
    mov x1, x28
    mov x2, x28
    mov x3, x27
    bl pe_rc4_crypt
    ldr x13, [x23, #TLS_READ_SEQ]
    add x14, x13, #1
    str x14, [x23, #TLS_READ_SEQ]
    add x0, x23, #TLS_READ_MAC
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
    cbnz x0, .Lrr_err_mac
    mov x0, x24
    mov x1, x28
    mov x2, x11
    bl pe_memcpy
    mov x0, x11
    mov x1, x26
    b 9f

.Lrr_dec_ssl2:
    cmp x27, #16
    b.lo .Lrr_err_mac
    sub x11, x27, #16
    cmp x11, x25
    b.hi .Lrr_err_ovf
    add x0, x23, #TLS_RC4_R
    mov x1, x28
    mov x2, x28
    mov x3, x27
    bl pe_rc4_crypt
    ldr x13, [x23, #TLS_READ_SEQ]
    add x14, x13, #1
    str x14, [x23, #TLS_READ_SEQ]
    str x13, [sp, #128]
    str x11, [sp, #136]
    add x0, x11, #32
    blr x20
    mov x15, x0
    str x15, [sp, #144]
    add x1, x23, #TLS_READ_KEY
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
    cbnz x0, .Lrr_err_mac
    ldr x11, [sp, #136]
    mov x0, x24
    add x1, x28, #16
    mov x2, x11
    bl pe_memcpy
    mov x0, x11
    mov x1, #0x17
    b 9f

.Lrr_err_ovf:
    mov x0, #TLS_ERR_OVERFLOW
    mov x1, #0
    b 9f
.Lrr_err_unexp:
    mov x0, #TLS_ERR_UNEXPECTED
    mov x1, #0
    b 9f
.Lrr_err_mac:
    mov x0, #TLS_ERR_BAD_MAC
    mov x1, #0
    b 9f
.Lrr_err:
    mov x0, #TLS_ERR_IO
.Lrr_err_code:
    mov x1, #0
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #224
    ret
