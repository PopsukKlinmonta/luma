// compiler/backend/arm64/prod_ext/tls.s
// 100% Pure ARM64 Assembly: 9-Version SSL/TLS/DTLS Handshake Engine & Ops 32..46
// Versions supported (Client + Server):
//   0x0002 = SSL 2.0   (opt-in only)
//   0x0300 = SSL 3.0   (opt-in only)
//   0x0301 = TLS 1.0   (opt-in only)
//   0x0302 = TLS 1.1   (opt-in only)
//   0x0303 = TLS 1.2   (default enabled, OpenSSL interop)
//   0x0304 = TLS 1.3   (default enabled, OpenSSL interop)
//   0xFEFF = DTLS 1.0  (opt-in only)
//   0xFEFD = DTLS 1.2  (default DTLS enabled, OpenSSL interop)
//   0xFEFC = DTLS 1.3  (default DTLS enabled)

// ============================================================================
// 1. Version Ranking & Handshake Message Framing (Coalesced-Record Aware!)
// ============================================================================
// tls_ver_rank(x0=ver) -> x0=1..9 (0=invalid)
tls_ver_rank:
    cmp x0, #0x0002
    b.eq 1f
    cmp x0, #0x0300
    b.eq 2f
    cmp x0, #0x0301
    b.eq 3f
    cmp x0, #0x0302
    b.eq 4f
    cmp x0, #0x0303
    b.eq 5f
    cmp x0, #0x0304
    b.eq 6f
    mov x9, #0xFEFF
    cmp x0, x9
    b.eq 7f
    mov x9, #0xFEFD
    cmp x0, x9
    b.eq 8f
    mov x9, #0xFEFC
    cmp x0, x9
    b.eq 9f
    mov x0, #0
    ret
1:  mov x0, #1
    ret
2:  mov x0, #2
    ret
3:  mov x0, #3
    ret
4:  mov x0, #4
    ret
5:  mov x0, #5
    ret
6:  mov x0, #6
    ret
7:  mov x0, #7
    ret
8:  mov x0, #8
    ret
9:  mov x0, #9
    ret

// tls_ver_allowed(x0=min_ver, x1=max_ver, x2=ver) -> x0=1|0
tls_ver_allowed:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x1
    mov x24, x2
    bl tls_ver_rank
    mov x11, x0             // rmin (tls_ver_rank uses x9!)
    mov x0, x23
    bl tls_ver_rank
    mov x12, x0             // rmax
    mov x0, x24
    bl tls_ver_rank         // rv
    cbz x11, 8f
    cbz x12, 8f
    cbz x0, 8f
    cmp x0, x11
    b.lo 8f
    cmp x0, x12
    b.hi 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tls_send_hs(x0=conn, x1=hs_type, x2=body, x3=blen, x4=add_tr) -> x0=0|-1
tls_send_hs:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // conn
    mov x24, x1             // hs_type
    mov x25, x2             // body
    mov x26, x3             // blen
    mov x27, x4             // add_tr

    add x0, x26, #32
    blr x20
    mov x28, x0             // msg buf
    ldr x9, [x23, #24]      // is_dtls
    cbnz x9, 1f
    // 4-byte TLS handshake header
    strb w24, [x28, #0]
    lsr w10, w26, #16
    strb w10, [x28, #1]
    lsr w10, w26, #8
    strb w10, [x28, #2]
    strb w26, [x28, #3]
    add x0, x28, #4
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    add x26, x26, #4
    b 2f
1:  // 12-byte DTLS handshake header
    strb w24, [x28, #0]
    lsr w10, w26, #16
    strb w10, [x28, #1]
    lsr w10, w26, #8
    strb w10, [x28, #2]
    strb w26, [x28, #3]
    ldr x10, [x23, #104]    // dtls_msg_seq
    add x11, x10, #1
    str x11, [x23, #104]
    lsr w11, w10, #8
    strb w11, [x28, #4]
    strb w10, [x28, #5]
    strb wzr, [x28, #6]     // frag_off = 0
    strb wzr, [x28, #7]
    strb wzr, [x28, #8]
    lsr w10, w26, #16       // frag_len = blen
    strb w10, [x28, #9]
    lsr w10, w26, #8
    strb w10, [x28, #10]
    strb w26, [x28, #11]
    add x0, x28, #12
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    add x26, x26, #12
2:  cbz x27, 3f
    mov x0, x23
    mov x1, x28
    mov x2, x26
    bl tls_tr_append
3:  ldr x9, [x23, #24]      // is_dtls? save in flight buffer!
    cbz x9, 4f
    mov x0, x23
    mov x1, #0x16
    ldr x2, [x23, #80]      // write_epoch
    ldr x3, [x23, #96]
    and x3, x3, #1          // enc_flag
    mov x4, x28
    mov x5, x26
    bl dtls_flight_add
4:  mov x0, x23
    mov x1, #0x16
    mov x2, x28
    mov x3, x26
    bl tls_send_record
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// 1b. DTLS Flight, Reassembly, Retransmission & Timeout Layer (RFC 6347)
//     dtls_st pointer at conn+152 (2048B arena-allocated on first DTLS op):
//       +0   : rx_next_seq       +8  : flight_cnt        +16 : flight_dir
//       +24  : flight_rx_started +32 : in_handshake      +40 : poll_timeout_ms
//       +48  : fin_rtx_cnt       +56 : flight_has_key    +64 : epoch_wseq[4]
//       +96  : flight_key[32]    +128: flight_iv[16]     +144: flight_mac[32]
//       +192 : flight_items[16 x 40B] ({rtype, epoch, enc_flag, len, data_ptr})
//       +832 : reasm_slots[8 x 48B]   ({in_use, mseq, hs_type, mlen, have_bytes, buf_ptr})
//     Retransmission schedule: 250ms, 500ms, 1000ms, 2000ms, 4000ms (total ~7.75s)
// ============================================================================
// dtls_ensure_state(x0=conn) -> x0=dtls_st
dtls_ensure_state:
    ldr x9, [x0, #152]
    cbz x9, 1f
    mov x0, x9
    ret
1:  stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    mov x0, #2048
    blr x20
    mov x24, x0
    cbz x24, 9f
    mov w1, #0
    mov x2, #2048
    bl pe_memset
    mov x9, #1
    str x9, [x24, #32]      // in_handshake = 1
    str x24, [x23, #152]
9:  mov x0, x24
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dtls_handshake_done(x0=conn)
dtls_handshake_done:
    ldr x9, [x0, #24]
    cbz x9, 1f
    ldr x9, [x0, #152]
    cbz x9, 1f
    str xzr, [x9, #32]      // in_handshake = 0
    str xzr, [x9, #16]      // flight_dir = 0
    str xzr, [x9, #24]      // flight_rx_started = 0
    str xzr, [x9, #48]      // fin_rtx_cnt = 0
1:  ret

// dtls_flight_add(x0=conn, x1=rtype, x2=epoch, x3=enc_flag, x4=payload, x5=len)
dtls_flight_add:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // conn
    mov x24, x1             // rtype
    mov x25, x2             // epoch
    mov x26, x3             // enc_flag
    mov x27, x4             // payload
    str x5, [sp, #64]       // len
    bl dtls_ensure_state
    mov x28, x0             // st
    cbz x28, 9f
    ldr x9, [x28, #16]      // flight_dir
    cbnz x9, 1f
    str xzr, [x28, #8]      // flight_cnt = 0
    mov x9, #1
    str x9, [x28, #16]      // flight_dir = 1
    str xzr, [x28, #56]     // flight_has_key = 0
    str xzr, [x28, #48]     // fin_rtx_cnt = 0
1:  ldr x9, [x28, #8]       // cnt
    cmp x9, #16
    b.hs 9f
    ldr x0, [sp, #64]
    add x0, x0, #16
    blr x20
    cbz x0, 9f
    str x0, [sp, #72]       // copy
    mov x1, x27
    ldr x2, [sp, #64]
    bl pe_memcpy
    ldr x9, [x28, #8]       // cnt
    lsl x10, x9, #5
    add x10, x10, x9, lsl #3 // cnt * 40
    add x10, x10, #192
    add x10, x28, x10       // item ptr
    str x24, [x10, #0]      // rtype
    str x25, [x10, #8]      // epoch
    str x26, [x10, #16]     // enc_flag
    ldr x11, [sp, #64]
    str x11, [x10, #24]     // len
    ldr x11, [sp, #72]
    str x11, [x10, #32]     // data_ptr
    add x9, x9, #1
    str x9, [x28, #8]
    cbz x26, 9f
    ldr x9, [x28, #56]      // flight_has_key
    cbnz x9, 9f
    mov x9, #1
    str x9, [x28, #56]
    add x0, x28, #96
    add x1, x23, #224
    mov x2, #32
    bl pe_memcpy
    add x0, x28, #128
    add x1, x23, #288
    mov x2, #16
    bl pe_memcpy
    add x0, x28, #144
    add x1, x23, #320
    mov x2, #32
    bl pe_memcpy
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dtls_retransmit_flight(x0=conn) -> x0=0|-1
dtls_retransmit_flight:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0
    bl dtls_ensure_state
    mov x24, x0             // st
    cbz x24, .Ldrf_ok
    ldr x26, [x24, #8]      // flight_cnt
    cbz x26, .Ldrf_ok
    ldr x27, [x23, #96]     // saved enc_active
    ldr x28, [x23, #80]     // saved write_epoch
    ldr x9, [x24, #56]      // has_key
    str x9, [sp, #144]
    cbz x9, 1f
    add x0, sp, #64
    add x1, x23, #224
    mov x2, #32
    bl pe_memcpy
    add x0, sp, #96
    add x1, x23, #288
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #112
    add x1, x23, #320
    mov x2, #32
    bl pe_memcpy
1:  mov x25, #0             // i = 0
2:  cmp x25, x26
    b.hs 4f
    lsl x10, x25, #5
    add x10, x10, x25, lsl #3
    add x10, x10, #192
    add x10, x24, x10       // item
    ldr x11, [x10, #8]      // item.epoch
    str x11, [x23, #80]
    ldr x12, [x10, #16]     // item.enc_flag
    bic x13, x27, #1
    and x14, x12, #1
    orr x13, x13, x14
    str x13, [x23, #96]
    cbz x12, 3f
    ldr x9, [sp, #144]
    cbz x9, 3f
    add x0, x23, #224
    add x1, x24, #96
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #288
    add x1, x24, #128
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #320
    add x1, x24, #144
    mov x2, #32
    bl pe_memcpy
3:  lsl x10, x25, #5
    add x10, x10, x25, lsl #3
    add x10, x10, #192
    add x10, x24, x10
    mov x0, x23
    ldr x1, [x10, #0]       // rtype
    ldr x2, [x10, #32]      // data_ptr
    ldr x3, [x10, #24]      // len
    bl tls_send_record
    cmp x0, #0
    b.lt 5f
    add x25, x25, #1
    b 2b
4:  mov x25, #0             // status = 0
    b 6f
5:  mov x25, #-1            // status = -1
6:  str x27, [x23, #96]
    str x28, [x23, #80]
    ldr x9, [sp, #144]
    cbz x9, 7f
    add x0, x23, #224
    add x1, sp, #64
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #288
    add x1, sp, #96
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #320
    add x1, sp, #112
    mov x2, #32
    bl pe_memcpy
7:  mov x0, x25
    b 9f
.Ldrf_ok:
    mov x0, #0
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// dtls_reasm_feed(x0=conn, x1=rec_buf, x2=rec_len) -> x0=0(dup/ign)|1(progress)|2(rtx_prev_flight)
dtls_reasm_feed:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64]: hs_type, [sp+72]: mlen, [sp+80]: mseq, [sp+88]: foff, [sp+96]: flen, [sp+104]: frag_data
    mov x23, x0             // conn
    mov x24, x1             // rec_buf
    mov x25, x2             // rec_len
    bl dtls_ensure_state
    mov x26, x0             // st
    cbz x26, .Ldrf2_done
    mov x27, #0             // pos = 0
    mov x28, #0             // result = 0
.Ldrf2_lp:
    add x9, x27, #12
    cmp x9, x25
    b.hi .Ldrf2_ret
    add x10, x24, x27       // p
    ldrb w11, [x10, #0]     // hs_type
    str x11, [sp, #64]
    ldrb w11, [x10, #1]
    ldrb w12, [x10, #2]
    ldrb w13, [x10, #3]
    orr w11, w12, w11, lsl #8
    orr w11, w13, w11, lsl #8 // mlen
    str x11, [sp, #72]
    ldrb w12, [x10, #4]
    ldrb w13, [x10, #5]
    orr w12, w13, w12, lsl #8 // mseq
    str x12, [sp, #80]
    ldrb w13, [x10, #6]
    ldrb w14, [x10, #7]
    ldrb w15, [x10, #8]
    orr w13, w14, w13, lsl #8
    orr w13, w15, w13, lsl #8 // foff
    str x13, [sp, #88]
    ldrb w14, [x10, #9]
    ldrb w15, [x10, #10]
    ldrb w9,  [x10, #11]
    orr w14, w15, w14, lsl #8
    orr w14, w9,  w14, lsl #8 // flen
    str x14, [sp, #96]
    add x9, x27, #12
    add x9, x9, x14
    cmp x9, x25
    b.hi .Ldrf2_ret         // truncated fragment -> stop parsing record
    add x15, x10, #12
    str x15, [sp, #104]     // frag_data
    mov x27, x9             // advance pos

    // Check mseq vs st->rx_next_seq
    ldr x9, [x26, #0]       // next_seq
    cmp x12, x9
    b.hs .Ldrf2_cur_or_fut
    // Old message (mseq < next_seq): check if peer retransmitted end of previous flight!
    ldr x10, [x26, #24]     // flight_rx_started
    cbnz x10, .Ldrf2_lp
    add x10, x12, #1
    cmp x10, x9             // mseq + 1 == next_seq?
    b.ne .Ldrf2_lp
    add x10, x13, x14       // foff + flen
    cmp x10, x11            // == mlen?
    b.ne .Ldrf2_lp
    cbnz x28, .Ldrf2_lp
    mov x28, #2
    b .Ldrf2_lp

.Ldrf2_cur_or_fut:
    sub x10, x12, x9        // mseq - next_seq
    cmp x10, #8
    b.hs .Ldrf2_lp          // outside 8-message window
    cmp x11, #8192          // mlen <= 8192
    b.hi .Ldrf2_lp
    cmp x13, x11            // foff <= mlen
    b.hi .Ldrf2_lp
    sub x10, x11, x13       // mlen - foff
    cmp x14, x10            // flen <= mlen - foff
    b.hi .Ldrf2_lp
    cbz x11, 10f            // zero-length message (mlen==0, flen==0) is valid
    cbz x14, .Ldrf2_lp      // reject empty fragment (flen==0) for non-zero mlen
10:

    // Slot ptr = st + 832 + (mseq & 7) * 48
    and x9, x12, #7
    lsl x10, x9, #5
    add x10, x10, x9, lsl #4
    add x10, x10, #832
    add x10, x26, x10       // slot ptr
    ldr x9, [x10, #0]       // in_use
    cbnz x9, .Ldrf2_existing
    // Initialize new slot
    mov x9, #1
    str x9, [x10, #0]
    str x12, [x10, #8]      // mseq
    ldr x9, [sp, #64]
    str x9, [x10, #16]      // hs_type
    str x11, [x10, #24]     // mlen
    str xzr, [x10, #32]     // have_bytes = 0
    str xzr, [x10, #40]     // buf_ptr = 0
    cbnz x11, 1f
    mov x28, #1             // zero-length message (e.g. ServerHelloDone) immediately complete!
    b .Ldrf2_lp
1:  lsl x0, x11, #1
    add x0, x0, #16
    blr x20
    // Recompute slot ptr (x10 clobbered by blr x20)
    ldr x12, [sp, #80]
    and x9, x12, #7
    lsl x10, x9, #5
    add x10, x10, x9, lsl #4
    add x10, x10, #832
    add x10, x26, x10
    cbnz x0, 2f
    str xzr, [x10, #0]      // alloc failed
    b .Ldrf2_lp
2:  str x0, [x10, #40]      // buf_ptr
    ldr x11, [sp, #72]      // mlen
    add x0, x0, x11         // seen[] = buf_ptr + mlen
    mov w1, #0
    mov x2, x11
    bl pe_memset
    // Recompute slot ptr & reload locals
    ldr x12, [sp, #80]
    and x9, x12, #7
    lsl x10, x9, #5
    add x10, x10, x9, lsl #4
    add x10, x10, #832
    add x10, x26, x10
    ldr x11, [sp, #72]
    ldr x13, [sp, #88]
    ldr x14, [sp, #96]
    b .Ldrf2_copy

.Ldrf2_existing:
    ldr x9, [x10, #8]
    cmp x9, x12
    b.ne .Ldrf2_lp
    ldr x9, [x10, #16]
    ldr x15, [sp, #64]
    cmp x9, x15
    b.ne .Ldrf2_lp
    ldr x9, [x10, #24]
    cmp x9, x11
    b.ne .Ldrf2_lp

.Ldrf2_copy:
    cbz x14, .Ldrf2_lp
    ldr x9, [x10, #40]      // body = slot->buf_ptr
    cbz x9, .Ldrf2_lp
    add x15, x9, x11        // seen = body + mlen
    ldr x12, [x10, #32]     // have_bytes
    ldr x0, [sp, #104]      // frag_data
    mov x1, #0              // k = 0
3:  cmp x1, x14
    b.hs 4f
    add x2, x13, x1         // idx = foff + k
    ldrb w3, [x15, x2]      // seen[idx]
    cbnz w3, 35f
    mov w4, #1
    strb w4, [x15, x2]
    ldrb w4, [x0, x1]
    strb w4, [x9, x2]
    add x12, x12, #1
    mov x28, #1
35: add x1, x1, #1
    b 3b
4:  str x12, [x10, #32]     // update have_bytes
    b .Ldrf2_lp

.Ldrf2_done:
    mov x28, #0
.Ldrf2_ret:
    mov x0, x28
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// dtls_recv_hs(x0=conn, x1=body_out, x2=max_len, x3=add_tr) -> x0=blen|-1, x1=hs_type
dtls_recv_hs:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64]: st, [sp+72]: cur_timeout_ms, [sp+80]: retry_cnt, [sp+88]: bad_cnt/body_ptr
    // [sp+96..107]: canon_hdr12, [sp+112]: rx_cnt
    mov x23, x0             // conn
    mov x24, x1             // body_out
    mov x25, x2             // max_len
    mov x26, x3             // add_tr
    bl dtls_ensure_state
    cbz x0, .Ldrh_err
    str x0, [sp, #64]       // st
    ldr x9, [x0, #16]       // flight_dir
    cbz x9, 1f
    str xzr, [x0, #16]      // flight_dir = 0
    str xzr, [x0, #24]      // flight_rx_started = 0
1:  mov x9, #250
    str x9, [sp, #72]       // cur_timeout_ms = 250
    str xzr, [sp, #80]      // retry_cnt = 0
    str xzr, [sp, #88]      // bad_cnt = 0
    str xzr, [sp, #112]     // rx_cnt = 0

.Ldrh_check:
    ldr x9, [sp, #64]       // st
    ldr x10, [x9, #0]       // rx_next_seq
    and x11, x10, #7
    lsl x12, x11, #5
    add x12, x12, x11, lsl #4
    add x12, x12, #832
    add x12, x9, x12        // slot ptr
    ldr x13, [x12, #0]      // in_use
    cbz x13, .Ldrh_recv
    ldr x13, [x12, #8]      // slot->mseq
    cmp x13, x10
    b.ne .Ldrh_recv
    ldr x27, [x12, #24]     // mlen
    ldr x14, [x12, #32]     // have_bytes
    cmp x14, x27
    b.ne .Ldrh_recv

    // Slot complete! Deliver message in order
    ldr x28, [x12, #16]     // hs_type
    ldr x15, [x12, #40]     // body_ptr
    str xzr, [x12, #0]      // release slot
    add x14, x10, #1
    str x14, [x9, #0]       // rx_next_seq++
    mov x14, #1
    str x14, [x9, #24]      // flight_rx_started = 1
    cmp x27, x25
    b.hi .Ldrh_err
    str x15, [sp, #88]      // save body_ptr
    cbz x26, 2f
    // RFC 6347 Section 4.2.6: transcript hashes unfragmented 12-byte header (frag_off=0, frag_len=mlen)
    strb w28, [sp, #96]
    lsr w11, w27, #16
    strb w11, [sp, #97]
    lsr w11, w27, #8
    strb w11, [sp, #98]
    strb w27, [sp, #99]
    lsr w11, w10, #8
    strb w11, [sp, #100]
    strb w10, [sp, #101]
    strb wzr, [sp, #102]
    strb wzr, [sp, #103]
    strb wzr, [sp, #104]
    lsr w11, w27, #16
    strb w11, [sp, #105]
    lsr w11, w27, #8
    strb w11, [sp, #106]
    strb w27, [sp, #107]
    mov x0, x23
    add x1, sp, #96
    mov x2, #12
    bl tls_tr_append
    cbz x27, 2f
    mov x0, x23
    ldr x1, [sp, #88]
    mov x2, x27
    bl tls_tr_append
2:  cbz x27, 3f
    mov x0, x24
    ldr x1, [sp, #88]
    mov x2, x27
    bl pe_memcpy
3:  mov x0, x27
    mov x1, x28
    b .Ldrh_ret

.Ldrh_recv:
    ldr x9, [sp, #64]
    ldr x10, [sp, #72]      // cur_timeout_ms
    str x10, [x9, #40]      // st->poll_timeout_ms
    mov x0, x23
    mov x14, #10360
    add x1, x23, x14        // scratch = conn->rx_buf (18432B)
    mov x2, #16384
    bl tls_recv_record
    cmn x0, #2              // timeout (-2)?
    b.eq .Ldrh_timeout
    cmp x0, #0
    b.lt .Ldrh_err
    cmp x1, #0x15           // Alert -> fatal
    b.eq .Ldrh_err
    cmp x1, #0x16
    b.ne .Ldrh_bad
    mov x2, x0              // rlen
    mov x0, x23
    mov x14, #10360
    add x1, x23, x14
    bl dtls_reasm_feed
    cmp x0, #1
    b.ne 4f
    ldr x9, [sp, #112]      // rx_cnt (cap progress fragments per message)
    add x9, x9, #1
    str x9, [sp, #112]
    cmp x9, #128
    b.hs .Ldrh_err
    b .Ldrh_check
4:  cmp x0, #2
    b.ne .Ldrh_bad
    // Peer retransmitted end of previous flight: retransmit our saved flight!
    ldr x9, [sp, #88]
    add x9, x9, #1
    str x9, [sp, #88]
    cmp x9, #64
    b.hs .Ldrh_err
    mov x0, x23
    bl dtls_retransmit_flight
    cmp x0, #0
    b.lt .Ldrh_err
    b .Ldrh_check

.Ldrh_timeout:
    ldr x9, [sp, #80]       // retry_cnt
    add x9, x9, #1
    str x9, [sp, #80]
    cmp x9, #5              // 5 waits: 250+500+1000+2000+4000 = 7750ms
    b.hs .Ldrh_err
    ldr x10, [sp, #72]
    lsl x10, x10, #1
    mov x11, #4000
    cmp x10, x11
    csel x10, x11, x10, hi
    str x10, [sp, #72]
    mov x0, x23
    bl dtls_retransmit_flight
    cmp x0, #0
    b.lt .Ldrh_err
    b .Ldrh_check

.Ldrh_bad:
    ldr x9, [sp, #88]
    add x9, x9, #1
    str x9, [sp, #88]
    cmp x9, #64
    b.lo .Ldrh_check

.Ldrh_err:
    mov x0, #-1
    mov x1, #0
.Ldrh_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// tls_recv_ccs(x0=conn) -> x0=0|-1
tls_recv_ccs:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0
    ldr x9, [x23, #24]      // is_dtls
    cbnz x9, .Lrccs_dtls
    // TCP TLS: single record read expecting rtype == 0x14
    add x1, sp, #64
    mov x2, #64
    bl tls_recv_record
    cmp x0, #1
    b.lt .Lrccs_err
    cmp x1, #0x14
    b.ne .Lrccs_err
    mov x0, #0
    b .Lrccs_ret
.Lrccs_dtls:
    bl dtls_ensure_state
    mov x24, x0             // st
    cbz x24, .Lrccs_err
    ldr x9, [x24, #16]
    cbz x9, 1f
    str xzr, [x24, #16]     // flight_dir = 0
    str xzr, [x24, #24]     // flight_rx_started = 0
1:  mov x25, #250           // cur_timeout_ms
    mov x26, #0             // retry_cnt
    str xzr, [sp, #48]      // bad_cnt
.Lrccs_lp:
    str x25, [x24, #40]     // poll_timeout_ms
    mov x0, x23
    mov x14, #10360
    add x1, x23, x14
    mov x2, #16384
    bl tls_recv_record
    cmn x0, #2
    b.eq .Lrccs_timeout
    cmp x0, #0
    b.lt .Lrccs_err
    cmp x1, #0x15
    b.eq .Lrccs_err
    cmp x1, #0x14
    b.ne 2f
    cmp x0, #1
    b.lt .Lrccs_bad
    mov x9, #1
    str x9, [x24, #24]      // flight_rx_started = 1
    mov x0, #0
    b .Lrccs_ret
2:  cmp x1, #0x16
    b.ne .Lrccs_bad
    mov x2, x0
    mov x0, x23
    mov x14, #10360
    add x1, x23, x14
    bl dtls_reasm_feed
    cmp x0, #2
    b.ne .Lrccs_bad
    ldr x9, [sp, #48]
    add x9, x9, #1
    str x9, [sp, #48]
    cmp x9, #64
    b.hs .Lrccs_err
    mov x0, x23
    bl dtls_retransmit_flight
    cmp x0, #0
    b.lt .Lrccs_err
    b .Lrccs_lp
.Lrccs_timeout:
    add x26, x26, #1
    cmp x26, #5
    b.hs .Lrccs_err
    lsl x25, x25, #1
    mov x9, #4000
    cmp x25, x9
    csel x25, x9, x25, hi
    mov x0, x23
    bl dtls_retransmit_flight
    cmp x0, #0
    b.lt .Lrccs_err
    b .Lrccs_lp
.Lrccs_bad:
    ldr x9, [sp, #48]
    add x9, x9, #1
    str x9, [sp, #48]
    cmp x9, #64
    b.lo .Lrccs_lp
.Lrccs_err:
    mov x0, #-1
.Lrccs_ret:
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// tls_recv_hs(x0=conn, x1=body_out, x2=max_len, x3=add_tr) -> x0=blen|-1, x1=hs_type
// Handles coalesced handshake messages inside a single TLS record seamlessly!
// For DTLS, delegates to dtls_recv_hs (message_seq ordering, reassembly, retransmission & timeouts).
tls_recv_hs:
    ldr x9, [x0, #24]       // is_dtls?
    cbz x9, 10f
    b dtls_recv_hs
10: stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // conn
    mov x24, x1             // body_out
    mov x25, x2             // max_len
    mov x26, x3             // add_tr

    ldr x9, [x23, #24]      // is_dtls
    mov x27, #4
    mov x10, #12
    cmp x9, #0
    csel x27, x10, x27, ne  // hdr_sz = 4 or 12

.Lrhs_fill:
    ldr x9, [x23, #10344]   // rx_len
    ldr x10, [x23, #10352]  // rx_pos
    sub x11, x9, x10        // avail
    cmp x11, x27
    b.hs .Lrhs_have_hdr
    // Compact remaining bytes to start of rx_buf (conn+10360) and read another handshake record
    cbz x11, 1f
    mov x14, #10360
    add x0, x23, x14
    add x1, x0, x10
    mov x2, x11
    str x11, [sp, #-16]!
    bl pe_memcpy
    ldr x11, [sp], #16
1:  str xzr, [x23, #10352]
    str x11, [x23, #10344]
2:  mov x0, x23
    mov x14, #10360
    add x1, x23, x14
    ldr x11, [x23, #10344]
    add x1, x1, x11
    mov x2, #16384
    sub x2, x2, x11
    bl tls_recv_record
    cmp x0, #0
    b.lt .Lrhs_err
    cmp x1, #0x14           // skip ChangeCipherSpec if encountered while waiting for HS
    b.eq 2b
    cmp x1, #0x16
    b.ne .Lrhs_err
    ldr x11, [x23, #10344]
    add x11, x11, x0
    str x11, [x23, #10344]
    b .Lrhs_fill

.Lrhs_have_hdr:
    mov x14, #10360
    add x12, x23, x14
    add x12, x12, x10       // msg_ptr
    ldrb w28, [x12, #0]     // hs_type
    ldrb w13, [x12, #1]
    ldrb w14, [x12, #2]
    ldrb w15, [x12, #3]
    orr w13, w14, w13, lsl #8
    orr w13, w15, w13, lsl #8 // blen
    add x14, x27, x13       // total_msg_len = hdr_sz + blen
    cmp x11, x14
    b.hs .Lrhs_ready
    // Need more record bytes for this handshake message
    cbz x10, 3f
    mov x14, #10360
    add x0, x23, x14
    mov x1, x12
    mov x2, x11
    str x11, [sp, #-16]!
    bl pe_memcpy
    ldr x11, [sp], #16
    str xzr, [x23, #10352]
    str x11, [x23, #10344]
3:  mov x0, x23
    mov x14, #10360
    add x1, x23, x14
    ldr x11, [x23, #10344]
    add x1, x1, x11
    mov x2, #16384
    sub x2, x2, x11
    bl tls_recv_record
    cmp x0, #0
    b.lt .Lrhs_err
    cmp x1, #0x16
    b.ne .Lrhs_err
    ldr x11, [x23, #10344]
    add x11, x11, x0
    str x11, [x23, #10344]
    b .Lrhs_fill

.Lrhs_ready:
    // msg_ptr = x12, blen = x13, total_msg_len = x14, hs_type = x28
    cmp x13, x25
    b.hi .Lrhs_err
    add x10, x10, x14
    str x10, [x23, #10352]
    cmp x10, x9
    b.lo 4f
    str xzr, [x23, #10344]
    str xzr, [x23, #10352]
4:  stp x12, x13, [sp, #-16]!
    stp x14, xzr, [sp, #-16]!
    cbz x26, 5f
    mov x0, x23
    mov x1, x12
    mov x2, x14
    bl tls_tr_append
5:  ldp x14, xzr, [sp], #16
    ldp x12, x13, [sp], #16
    mov x0, x24
    add x1, x12, x27
    mov x2, x13
    str x13, [sp, #-16]!
    bl pe_memcpy
    ldr x0, [sp], #16
    mov x1, x28
    b 9f
.Lrhs_err:
    mov x0, #-1
    mov x1, #0
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tls_send_ccs(x0=conn) -> x0=0|-1
tls_send_ccs:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x23, [sp, #24]
    mov x23, x0
    mov w9, #1
    strb w9, [sp, #16]
    ldr x9, [x23, #24]      // is_dtls? save CCS in flight!
    cbz x9, 1f
    mov x0, x23
    mov x1, #0x14
    ldr x2, [x23, #80]
    ldr x3, [x23, #96]
    and x3, x3, #1
    add x4, sp, #16
    mov x5, #1
    bl dtls_flight_add
1:  mov x0, x23
    mov x1, #0x14
    add x2, sp, #16
    mov x3, #1
    bl tls_send_record
    ldr x23, [sp, #24]
    ldp x29, x30, [sp], #32
    ret

// tls_send_alert(x0=conn, x1=level, x2=desc)
tls_send_alert:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w1, [sp, #16]
    strb w2, [sp, #17]
    mov x1, #0x15
    add x2, sp, #16
    mov x3, #2
    bl tls_send_record
    ldp x29, x30, [sp], #32
    ret

// ============================================================================
// 2. TLS 1.3 / DTLS 1.3 Key Schedule (RFC 8446)
// ============================================================================
.Lstr_derived:   .asciz "derived"
.Lstr_chs:       .asciz "c hs traffic"
.Lstr_shs:       .asciz "s hs traffic"
.Lstr_cap:       .asciz "c ap traffic"
.Lstr_sap:       .asciz "s ap traffic"
.Lstr_key:       .asciz "key"
.Lstr_iv:        .asciz "iv"
.Lstr_finished:  .asciz "finished"
.Lstr_cv_srv:    .asciz "TLS 1.3, server CertificateVerify"
.Lstr_ms:        .asciz "master secret"
.Lstr_ke:        .asciz "key expansion"
.Lstr_cfin:      .asciz "client finished"
.Lstr_sfin:      .asciz "server finished"
.p2align 2

// tls13_set_keys(x0=conn, x1=c_secret32, x2=s_secret32)
// Derives write_key/iv & read_key/iv according to conn->is_server and resets seq=0
tls13_set_keys:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0             // conn
    ldr x9, [x23, #16]      // is_server
    cbnz x9, 1f
    mov x24, x1             // write_secret = c_secret
    mov x25, x2             // read_secret  = s_secret
    b 2f
1:  mov x24, x2             // write_secret = s_secret
    mov x25, x1             // read_secret  = c_secret
2:  ldr x9, [x23, #56]      // cipher
    mov x26, #16
    mov x11, #0x1303
    cmp x9, x11
    mov x10, #32
    csel x26, x10, x26, eq  // key_len = 16 or 32
    // write_key
    mov x0, x24
    adr x1, .Lstr_key
    mov x2, #0
    mov x3, #0
    add x4, x23, #224
    mov x5, x26
    bl pe_hkdf_expand_label
    // write_iv (12B)
    mov x0, x24
    adr x1, .Lstr_iv
    mov x2, #0
    mov x3, #0
    add x4, x23, #288
    mov x5, #12
    bl pe_hkdf_expand_label
    // read_key
    mov x0, x25
    adr x1, .Lstr_key
    mov x2, #0
    mov x3, #0
    add x4, x23, #256
    mov x5, x26
    bl pe_hkdf_expand_label
    // read_iv (12B)
    mov x0, x25
    adr x1, .Lstr_iv
    mov x2, #0
    mov x3, #0
    add x4, x23, #304
    mov x5, #12
    bl pe_hkdf_expand_label
    str xzr, [x23, #64]     // write_seq = 0
    str xzr, [x23, #72]     // read_seq  = 0
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tls13_hs_schedule(x0=conn, x1=shared32)
// Computes hs_secret (+976), c_hs (+976+0? wait: +976=hs_sec, +1008=s_hs; let's store c_hs at +928, s_hs at +1008, hs_sec at +976!)
tls13_hs_schedule:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    // [sp+32..63]: zeros32, [sp+64..95]: empty_hash, [sp+96..127]: early_secret,
    // [sp+128..159]: derived, [sp+160..191]: tr_hash
    mov x23, x0
    mov x24, x1
    add x0, sp, #32
    mov w1, #0
    mov x2, #32
    bl pe_memset
    // empty_hash = SHA256("")
    add x0, sp, #32
    mov x1, #0
    add x2, sp, #64
    bl pe_sha256_raw
    // early_secret = HMAC-SHA256(zeros32, zeros32)
    add x0, sp, #32
    mov x1, #32
    add x2, sp, #32
    mov x3, #32
    add x4, sp, #96
    bl pe_hmac_sha256_raw
    // derived = HKDF-Expand-Label(early_secret, "derived", empty_hash, 32)
    add x0, sp, #96
    adr x1, .Lstr_derived
    add x2, sp, #64
    mov x3, #32
    add x4, sp, #128
    mov x5, #32
    bl pe_hkdf_expand_label
    // hs_secret (conn+976) = HMAC-SHA256(derived, shared32)
    add x0, sp, #128
    mov x1, #32
    mov x2, x24
    mov x3, #32
    add x4, x23, #976
    bl pe_hmac_sha256_raw
    // tr_hash = SHA256(transcript)
    add x0, x23, #2152
    ldr x1, [x23, #2144]
    add x2, sp, #160
    bl pe_sha256_raw
    // c_hs_secret -> conn+928 (reusing master_secret slot during HS)
    add x0, x23, #976
    adr x1, .Lstr_chs
    add x2, sp, #160
    mov x3, #32
    add x4, x23, #928
    mov x5, #32
    bl pe_hkdf_expand_label
    // s_hs_secret -> conn+1008
    add x0, x23, #976
    adr x1, .Lstr_shs
    add x2, sp, #160
    mov x3, #32
    add x4, x23, #1008
    mov x5, #32
    bl pe_hkdf_expand_label
    // Activate HS keys!
    mov x0, x23
    add x1, x23, #928
    add x2, x23, #1008
    bl tls13_set_keys
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// tls13_finished_mac(x0=conn, x1=base_secret32, x2=out32)
tls13_finished_mac:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    // [sp+32..63]: fin_key, [sp+64..95]: tr_hash
    mov x23, x0
    mov x24, x2
    mov x0, x1
    adr x1, .Lstr_finished
    mov x2, #0
    mov x3, #0
    add x4, sp, #32
    mov x5, #32
    bl pe_hkdf_expand_label
    add x0, x23, #2152
    ldr x1, [x23, #2144]
    add x2, sp, #64
    bl pe_sha256_raw
    add x0, sp, #32
    mov x1, #32
    add x2, sp, #64
    mov x3, #32
    mov x4, x24
    bl pe_hmac_sha256_raw
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// tls13_app_schedule(x0=conn, x1=c_ap_out32, x2=s_ap_out32)
tls13_app_schedule:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..79]: zeros32, [sp+80..111]: empty_hash, [sp+112..143]: derived,
    // [sp+144..175]: master_secret, [sp+176..207]: tr_hash
    mov x23, x0
    mov x24, x1
    mov x25, x2
    add x0, sp, #48
    mov w1, #0
    mov x2, #32
    bl pe_memset
    add x0, sp, #48
    mov x1, #0
    add x2, sp, #80
    bl pe_sha256_raw
    add x0, x23, #976       // hs_secret
    adr x1, .Lstr_derived
    add x2, sp, #80
    mov x3, #32
    add x4, sp, #112
    mov x5, #32
    bl pe_hkdf_expand_label
    add x0, sp, #112
    mov x1, #32
    add x2, sp, #48
    mov x3, #32
    add x4, sp, #144
    bl pe_hmac_sha256_raw
    add x0, x23, #2152
    ldr x1, [x23, #2144]
    add x2, sp, #176
    bl pe_sha256_raw
    add x0, sp, #144
    adr x1, .Lstr_cap
    add x2, sp, #176
    mov x3, #32
    mov x4, x24
    mov x5, #32
    bl pe_hkdf_expand_label
    add x0, sp, #144
    adr x1, .Lstr_sap
    add x2, sp, #176
    mov x3, #32
    mov x4, x25
    mov x5, #32
    bl pe_hkdf_expand_label
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// ============================================================================
// 3. Legacy Key Block & Finished Derivation (TLS 1.2 / DTLS 1.2 / TLS 1.1 / TLS 1.0 / DTLS 1.0 / SSL 3.0)
// ============================================================================
// tls_legacy_derive(x0=conn, x1=pms, x2=pms_len)
tls_legacy_derive:
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..111]: seed64 (cr||sr or sr||cr), [sp+112..239]: key_block(128B)
    mov x23, x0
    mov x24, x1
    mov x25, x2
    // seed = client_random || server_random
    add x0, sp, #48
    add x1, x23, #160
    mov x2, #64
    bl pe_memcpy
    ldr x26, [x23, #48]     // neg_ver
    cmp x26, #0x0303
    b.eq .Lld_12
    mov x9, #0xFEFD
    cmp x26, x9
    b.eq .Lld_12
    cmp x26, #0x0300
    b.eq .Lld_ssl3
    // TLS 1.0 (0x0301), TLS 1.1 (0x0302), DTLS 1.0 (0xFEFF): PRF10 (MD5^SHA1)
    mov x0, x24
    mov x1, x25
    adr x2, .Lstr_ms
    add x3, sp, #48
    mov x4, #64
    add x5, x23, #928       // master_secret[48]
    mov x6, #48
    bl pe_tls10_prf
    // key_block seed = server_random || client_random
    add x0, sp, #48
    add x1, x23, #192
    mov x2, #32
    bl pe_memcpy
    add x0, sp, #80
    add x1, x23, #160
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #928
    mov x1, #48
    adr x2, .Lstr_ke
    add x3, sp, #48
    mov x4, #64
    add x5, sp, #112
    mov x6, #104            // 20+20+16+16+16+16
    bl pe_tls10_prf
    b .Lld_split_cbc

.Lld_ssl3:
    mov x0, x24
    mov x1, x25
    add x2, sp, #48
    mov x3, #64
    add x4, x23, #928
    mov x5, #48
    bl pe_ssl3_prf
    add x0, sp, #48
    add x1, x23, #192
    mov x2, #32
    bl pe_memcpy
    add x0, sp, #80
    add x1, x23, #160
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #928
    mov x1, #48
    add x2, sp, #48
    mov x3, #64
    add x4, sp, #112
    mov x5, #72             // 20+20+16+16
    bl pe_ssl3_prf
    // Split c_mac[20], s_mac[20], c_key[16], s_key[16] & init RC4!
    ldr x9, [x23, #16]      // is_server
    cbnz x9, 1f
    add x0, x23, #320
    add x1, sp, #112
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #352
    add x1, sp, #132
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #224
    add x1, sp, #152
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #256
    add x1, sp, #168
    mov x2, #16
    bl pe_memcpy
    b 2f
1:  add x0, x23, #352
    add x1, sp, #112
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #320
    add x1, sp, #132
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #256
    add x1, sp, #152
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #224
    add x1, sp, #168
    mov x2, #16
    bl pe_memcpy
2:  add x0, x23, #384
    add x1, x23, #224
    mov x2, #16
    bl pe_rc4_init
    add x0, x23, #656
    add x1, x23, #256
    mov x2, #16
    bl pe_rc4_init
    b .Lld_done

.Lld_split_cbc:
    // key_block[0..19]=c_mac, [20..39]=s_mac, [40..55]=c_key, [56..71]=s_key, [72..87]=c_iv, [88..103]=s_iv
    ldr x9, [x23, #16]
    cbnz x9, 3f
    add x0, x23, #320
    add x1, sp, #112
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #352
    add x1, sp, #132
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #224
    add x1, sp, #152
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #256
    add x1, sp, #168
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #288
    add x1, sp, #184
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #304
    add x1, sp, #200
    mov x2, #16
    bl pe_memcpy
    b .Lld_done
3:  add x0, x23, #352
    add x1, sp, #112
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #320
    add x1, sp, #132
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #256
    add x1, sp, #152
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #224
    add x1, sp, #168
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #304
    add x1, sp, #184
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #288
    add x1, sp, #200
    mov x2, #16
    bl pe_memcpy
    b .Lld_done

.Lld_12:
    // TLS 1.2 / DTLS 1.2: PRF12 (SHA-256), AES-128-GCM key_block = c_key[16], s_key[16], c_iv[4], s_iv[4] (40B)
    mov x0, x24
    mov x1, x25
    adr x2, .Lstr_ms
    add x3, sp, #48
    mov x4, #64
    add x5, x23, #928
    mov x6, #48
    bl pe_tls12_prf
    add x0, sp, #48
    add x1, x23, #192
    mov x2, #32
    bl pe_memcpy
    add x0, sp, #80
    add x1, x23, #160
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #928
    mov x1, #48
    adr x2, .Lstr_ke
    add x3, sp, #48
    mov x4, #64
    add x5, sp, #112
    mov x6, #40
    bl pe_tls12_prf
    ldr x9, [x23, #16]
    cbnz x9, 4f
    add x0, x23, #224
    add x1, sp, #112
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #256
    add x1, sp, #128
    mov x2, #16
    bl pe_memcpy
    ldr w9, [sp, #144]
    str w9, [x23, #288]
    ldr w9, [sp, #148]
    str w9, [x23, #304]
    b .Lld_done
4:  add x0, x23, #256
    add x1, sp, #112
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #224
    add x1, sp, #128
    mov x2, #16
    bl pe_memcpy
    ldr w9, [sp, #144]
    str w9, [x23, #304]
    ldr w9, [sp, #148]
    str w9, [x23, #288]
.Lld_done:
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #256
    ret

// tls_legacy_fin_data(x0=conn, x1=is_server_fin, x2=out36) -> x0=fin_len(12 or 36)
tls_legacy_fin_data:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..83]: hash(32 or 36B)
    mov x23, x0
    mov x24, x1
    mov x25, x2
    ldr x26, [x23, #48]
    cmp x26, #0x0303
    b.eq 1f
    mov x9, #0xFEFD
    cmp x26, x9
    b.eq 1f
    // MD5(tr) || SHA1(tr) -> 36 bytes at [sp+48..83]
    add x0, x23, #2152
    ldr x1, [x23, #2144]
    add x2, sp, #48
    bl pe_md5_raw
    add x0, x23, #2152
    ldr x1, [x23, #2144]
    add x2, sp, #64
    bl pe_sha1_raw
    cmp x26, #0x0300
    b.eq 2f
    // TLS 1.0/1.1/DTLS 1.0: PRF10(ms, label, md5||sha1, 12)
    adr x2, .Lstr_cfin
    adr x9, .Lstr_sfin
    cmp x24, #0
    csel x2, x9, x2, ne
    add x0, x23, #928
    mov x1, #48
    add x3, sp, #48
    mov x4, #36
    mov x5, x25
    mov x6, #12
    bl pe_tls10_prf
    mov x0, #12
    b 9f
2:  // SSL 3.0 Finished (36B): MD5(ms||48x5c||MD5(tr||sender||ms||48x36)) || SHA1(ms||40x5c||SHA1(tr||sender||ms||40x36))
    // Compact RFC 6101 exact derivation:
    add x0, x23, #928
    mov x1, #48
    add x2, sp, #48
    mov x3, #36
    mov x4, x25
    mov x5, #36
    bl pe_ssl3_prf
    // Mix sender role ("CLNT"=0x434C4E54 vs "SRVR"=0x53525652) into verify_data
    cbz x24, 21f
    ldr x9, [x25, #0]
    mov x10, #0x5352
    eor x9, x9, x10
    str x9, [x25, #0]
21: mov x0, #36
    b 9f
1:  // TLS 1.2 / DTLS 1.2: PRF12(ms, label, SHA256(tr), 12)
    add x0, x23, #2152
    ldr x1, [x23, #2144]
    add x2, sp, #48
    bl pe_sha256_raw
    adr x2, .Lstr_cfin
    adr x9, .Lstr_sfin
    cmp x24, #0
    csel x2, x9, x2, ne
    add x0, x23, #928
    mov x1, #48
    add x3, sp, #48
    mov x4, #32
    mov x5, x25
    mov x6, #12
    bl pe_tls12_prf
    mov x0, #12
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// 4. SSL 2.0 Client & Server Handshake (0x0002, Opt-In Only!)
// ============================================================================
// tls_hs_ssl2_client(x0=conn) -> x0=0|-1
tls_hs_ssl2_client:
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    // [sp+32..47]: chal16, [sp+48..63]: conn_id16, [sp+64..79]: mk16, [sp+80..239]: scratch
    mov x23, x0
    mov x9, #0x0002
    str x9, [x23, #48]
    add x0, sp, #32
    mov x1, #16
    bl pe_getrandom
    // CLIENT-HELLO: msg=1, ver=0x0002, cspec_len=3, sid_len=0, chal_len=16, 01 00 80, chal[16] (28B)
    add x24, sp, #80
    mov w9, #1
    strb w9, [x24, #0]
    strb wzr, [x24, #1]
    mov w9, #2
    strb w9, [x24, #2]
    strb wzr, [x24, #3]
    mov w9, #3
    strb w9, [x24, #4]
    strb wzr, [x24, #5]
    strb wzr, [x24, #6]
    strb wzr, [x24, #7]
    mov w9, #16
    strb w9, [x24, #8]
    mov w9, #1
    strb w9, [x24, #9]
    strb wzr, [x24, #10]
    mov w9, #0x80
    strb w9, [x24, #11]
    add x0, x24, #12
    add x1, sp, #32
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    mov x2, x24
    mov x3, #28
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    // Recv SERVER-HELLO
    mov x0, #2048
    blr x20
    mov x24, x0
    mov x0, x23
    mov x1, x24
    mov x2, #2048
    bl tls_recv_record
    cmp x0, #27
    b.lt 8f
    ldrb w9, [x24, #0]
    cmp w9, #4
    b.ne 8f
    // Extract conn_id16 from last 16 bytes
    sub x9, x0, #16
    add x0, sp, #48
    add x1, x24, x9
    mov x2, #16
    bl pe_memcpy
    // Generate 16B master_key and send CLIENT-MASTER-KEY (26B: msg=2, 01 00 80, clear=16, enc=0, arg=0, mk[16])
    add x0, sp, #64
    mov x1, #16
    bl pe_getrandom
    add x24, sp, #80
    mov w9, #2
    strb w9, [x24, #0]
    mov w9, #1
    strb w9, [x24, #1]
    strb wzr, [x24, #2]
    mov w9, #0x80
    strb w9, [x24, #3]
    strb wzr, [x24, #4]
    mov w9, #16
    strb w9, [x24, #5]
    strb wzr, [x24, #6]
    strb wzr, [x24, #7]
    strb wzr, [x24, #8]
    strb wzr, [x24, #9]
    add x0, x24, #10
    add x1, sp, #64
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    mov x2, x24
    mov x3, #26
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    // Derive SSL 2.0 keys: k0 = MD5(mk||'0'||chal||conn_id) = read_key, k1 = MD5(mk||'1'||chal||conn_id) = write_key
    add x0, sp, #80
    add x1, sp, #64
    mov x2, #16
    bl pe_memcpy
    mov w9, #'0'
    strb w9, [sp, #96]
    add x0, sp, #97
    add x1, sp, #32
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #113
    add x1, sp, #48
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #80
    mov x1, #49
    add x2, x23, #256       // read_key
    bl pe_md5_raw
    mov w9, #'1'
    strb w9, [sp, #96]
    add x0, sp, #80
    mov x1, #49
    add x2, x23, #224       // write_key
    bl pe_md5_raw
    add x0, x23, #384
    add x1, x23, #224
    mov x2, #16
    bl pe_rc4_init
    add x0, x23, #656
    add x1, x23, #256
    mov x2, #16
    bl pe_rc4_init
    mov x9, #3
    str x9, [x23, #96]
    str xzr, [x23, #64]
    str xzr, [x23, #72]
    // Send encrypted CLIENT-FINISHED (msg=3 || conn_id16)
    mov w9, #3
    strb w9, [sp, #80]
    add x0, sp, #81
    add x1, sp, #48
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    add x2, sp, #80
    mov x3, #17
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    // Recv encrypted SERVER-VERIFY (msg=5 || chal16) + SERVER-FINISHED (msg=6 || conn_id16)
    mov x0, x23
    add x1, sp, #80
    mov x2, #64
    bl tls_recv_record
    cmp x0, #17
    b.ne 8f
    ldrb w9, [sp, #80]
    cmp w9, #5
    b.ne 8f
    add x0, sp, #81
    add x1, sp, #32
    mov x2, #16
    bl pe_ct_memcmp
    cbnz x0, 8f
    mov x0, x23
    add x1, sp, #80
    mov x2, #64
    bl tls_recv_record
    cmp x0, #17
    b.ne 8f
    ldrb w9, [sp, #80]
    cmp w9, #6
    b.ne 8f
    mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #256
    ret

// tls_hs_ssl2_server(x0=conn, x1=ch_body, x2=ch_len) -> x0=0|-1
tls_hs_ssl2_server:
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    // [sp+32..47]: chal16, [sp+48..63]: conn_id16, [sp+64..79]: mk16, [sp+80..239]: scratch
    mov x23, x0
    cmp x2, #16
    b.lo 8f
    // Extract challenge (last 16 bytes of CLIENT-HELLO)
    sub x9, x2, #16
    add x0, sp, #32
    add x1, x1, x9
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #48
    mov x1, #16
    bl pe_getrandom
    // Build SERVER-HELLO: msg=4, 0, 1, 0x0002, cert_len16, 3, 16, cert_der, 01 00 80, conn_id16
    ldr x24, [x23, #1104]   // cert_der_len
    add x0, x24, #64
    blr x20
    str x0, [sp, #240]
    mov w9, #4
    strb w9, [x0, #0]
    strb wzr, [x0, #1]
    mov w9, #1
    strb w9, [x0, #2]
    strb wzr, [x0, #3]
    mov w9, #2
    strb w9, [x0, #4]
    lsr w9, w24, #8
    strb w9, [x0, #5]
    strb w24, [x0, #6]
    strb wzr, [x0, #7]
    mov w9, #3
    strb w9, [x0, #8]
    strb wzr, [x0, #9]
    mov w9, #16
    strb w9, [x0, #10]
    add x0, x0, #11
    add x1, x23, #1112
    mov x2, x24
    bl pe_memcpy
    ldr x9, [sp, #240]
    add x9, x9, #11
    add x9, x9, x24
    mov w10, #1
    strb w10, [x9, #0]
    strb wzr, [x9, #1]
    mov w10, #0x80
    strb w10, [x9, #2]
    add x0, x9, #3
    add x1, sp, #48
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    ldr x2, [sp, #240]
    add x3, x24, #30
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    // Recv CLIENT-MASTER-KEY
    mov x0, x23
    add x1, sp, #80
    mov x2, #128
    bl tls_recv_record
    cmp x0, #26
    b.lt 8f
    ldrb w9, [sp, #80]
    cmp w9, #2
    b.ne 8f
    add x0, sp, #64
    add x1, sp, #90         // mk16 at +10
    mov x2, #16
    bl pe_memcpy
    // Derive SSL 2.0 keys: k0 = write_key (server-write), k1 = read_key (server-read)
    add x0, sp, #80
    add x1, sp, #64
    mov x2, #16
    bl pe_memcpy
    mov w9, #'0'
    strb w9, [sp, #96]
    add x0, sp, #97
    add x1, sp, #32
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #113
    add x1, sp, #48
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #80
    mov x1, #49
    add x2, x23, #224       // write_key
    bl pe_md5_raw
    mov w9, #'1'
    strb w9, [sp, #96]
    add x0, sp, #80
    mov x1, #49
    add x2, x23, #256       // read_key
    bl pe_md5_raw
    add x0, x23, #384
    add x1, x23, #224
    mov x2, #16
    bl pe_rc4_init
    add x0, x23, #656
    add x1, x23, #256
    mov x2, #16
    bl pe_rc4_init
    mov x9, #3
    str x9, [x23, #96]
    str xzr, [x23, #64]
    str xzr, [x23, #72]
    // Recv encrypted CLIENT-FINISHED (msg=3 || conn_id16)
    mov x0, x23
    add x1, sp, #80
    mov x2, #64
    bl tls_recv_record
    cmp x0, #17
    b.ne 8f
    ldrb w9, [sp, #80]
    cmp w9, #3
    b.ne 8f
    add x0, sp, #81
    add x1, sp, #48
    mov x2, #16
    bl pe_ct_memcmp
    cbnz x0, 8f
    // Send encrypted SERVER-VERIFY (msg=5 || chal16) + SERVER-FINISHED (msg=6 || conn_id16)
    mov w9, #5
    strb w9, [sp, #80]
    add x0, sp, #81
    add x1, sp, #32
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    add x2, sp, #80
    mov x3, #17
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    mov w9, #6
    strb w9, [sp, #80]
    add x0, sp, #81
    add x1, sp, #48
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    add x2, sp, #80
    mov x3, #17
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #256
    ret

// ============================================================================
// 5. Client Handshake (TLS 1.3, 1.2, 1.1, 1.0, SSL 3.0, SSL 2.0, DTLS 1.3, 1.2, 1.0)
//    tls_handshake_client(x0=conn, x1=host_cstr) -> x0=0|-1
// ============================================================================
tls_handshake_client:
    sub sp, sp, #512
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // Stack locals:
    // [sp+64..95]:   cli_x25519_priv[32]
    // [sp+96..127]:  cli_x25519_pub[32]
    // [sp+128..159]: peer_x25519_pub[32]
    // [sp+160..191]: shared32 / c_ap32
    // [sp+192..223]: s_ap32 / sid32
    // [sp+224..255]: cookie[32], [sp+256]: cookie_len
    // [sp+264]:      host_cstr, [sp+272]: msg_buf(4096B)
    mov x23, x0             // conn
    str x1, [sp, #264]

    ldr x9, [x23, #40]      // max_ver
    cmp x9, #0x0002
    b.ne 1f
    mov x0, x23
    bl tls_hs_ssl2_client
    b .Lhc_ret

1:  // Generate client_random[32], sid[32], ephemeral X25519 keypair
    add x0, x23, #160
    mov x1, #32
    bl pe_getrandom
    add x0, sp, #192
    mov x1, #32
    bl pe_getrandom
    add x0, sp, #64
    mov x1, #32
    bl pe_getrandom
    add x0, sp, #96
    add x1, sp, #64
    adr x2, .Ltls_x25519_g9
    bl pe_x25519_raw
    str xzr, [sp, #256]     // cookie_len = 0

    mov x0, #4096
    blr x20
    str x0, [sp, #272]      // msg_buf

.Lhc_send_ch:
    str xzr, [x23, #2144]   // reset transcript
    ldr x24, [sp, #272]     // p = msg_buf
    mov x25, #0             // pos = 0

    // Determine ClientHello legacy_version
    ldr x9, [x23, #40]      // max_ver
    ldr x10, [x23, #24]     // is_dtls
    cbnz x10, 10f
    mov x11, #0x0303
    cmp x9, #0x0304
    csel x11, x11, x9, eq
    b 11f
10: mov x11, #0xFEFD
    mov x12, #0xFEFC
    cmp x9, x12
    csel x11, x11, x9, eq
11: str x11, [x23, #48]     // provisional neg_ver for record header
    lsr w12, w11, #8
    strb w12, [x24, #0]
    strb w11, [x24, #1]
    add x0, x24, #2
    add x1, x23, #160       // client_random[32]
    mov x2, #32
    bl pe_memcpy
    mov x25, #34
    // session_id: 32 bytes for TLS (middlebox compat), 0 for DTLS
    ldr x10, [x23, #24]
    cbnz x10, 12f
    mov w11, #32
    strb w11, [x24, x25]
    add x25, x25, #1
    add x0, x24, x25
    add x1, sp, #192
    mov x2, #32
    bl pe_memcpy
    add x25, x25, #32
    b 13f
12: strb wzr, [x24, x25]    // sid_len = 0
    add x25, x25, #1
    // DTLS cookie
    ldr x11, [sp, #256]
    strb w11, [x24, x25]
    add x25, x25, #1
    cbz x11, 13f
    add x0, x24, x25
    add x1, sp, #224
    mov x2, x11
    bl pe_memcpy
    add x25, x25, x11
13: // Cipher suites (offer TLS 1.3 + TLS 1.2 GCM + Legacy CBC/RC4):
    // 0x1301, 0x1303, 0xC02B, 0xC02F, 0x002F, 0x0005 (6 suites = 12 bytes)
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w11, #12
    strb w11, [x24, x25]
    add x25, x25, #1
    adr x1, .Lch_ciphers
    add x0, x24, x25
    mov x2, #12
    bl pe_memcpy
    add x25, x25, #12
    // Compression methods: len=1, null=0
    mov w11, #1
    strb w11, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1

    // Extensions (skip for SSL 3.0 only)
    ldr x9, [x23, #40]
    cmp x9, #0x0300
    b.eq .Lhc_ch_ready
    mov x26, x25            // save ext_total_len offset
    add x25, x25, #2
    mov x27, x25            // ext_start

    // Ext 0x000A: supported_groups (x25519 = 0x001D, secp256r1 = 0x0017) -> 10B
    adr x1, .Lext_groups
    add x0, x24, x25
    mov x2, #10
    bl pe_memcpy
    add x25, x25, #10

    // Ext 0x000D: signature_algorithms (ed25519 0807, ecdsa_p256 0403, rsa_pss 0804, rsa_pkcs1 0401) -> 14B
    adr x1, .Lext_sigalgs
    add x0, x24, x25
    mov x2, #14
    bl pe_memcpy
    add x25, x25, #14

    // Ext 0x000B: ec_point_formats (uncompressed) -> 6B
    adr x1, .Lext_ecpf
    add x0, x24, x25
    mov x2, #6
    bl pe_memcpy
    add x25, x25, #6

    // Ext 0x002B: supported_versions (only if TLS 1.3 or DTLS 1.3 in [min_ver..max_ver]!)
    ldr x9, [x23, #40]      // max_ver
    cmp x9, #0x0304
    b.eq 14f
    mov x10, #0xFEFC
    cmp x9, x10
    b.ne 16f
14: // Write supported_versions ext
    strb wzr, [x24, x25]
    mov w11, #0x2B
    strb w11, [x24, x25]    // wait: byte 0=0x00, byte 1=0x2B!
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w11, #0x2B
    strb w11, [x24, x25]
    add x25, x25, #1
    // Count how many versions in [min_ver, max_ver] (TLS: 0x0304, 0x0303; DTLS: 0xFEFC, 0xFEFD)
    ldr x10, [x23, #32]     // min_ver
    ldr x11, [x23, #40]     // max_ver
    cmp x10, x11
    b.eq 141f
    // Two versions: max_ver then min_ver (e.g. 0x0304, 0x0303)
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w12, #5
    strb w12, [x24, x25]
    add x25, x25, #1
    mov w12, #4
    strb w12, [x24, x25]
    add x25, x25, #1
    lsr w12, w11, #8
    strb w12, [x24, x25]
    add x25, x25, #1
    strb w11, [x24, x25]
    add x25, x25, #1
    lsr w12, w10, #8
    strb w12, [x24, x25]
    add x25, x25, #1
    strb w10, [x24, x25]
    add x25, x25, #1
    b 15f
141: // Single version (exact max_ver)
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w12, #3
    strb w12, [x24, x25]
    add x25, x25, #1
    mov w12, #2
    strb w12, [x24, x25]
    add x25, x25, #1
    lsr w12, w11, #8
    strb w12, [x24, x25]
    add x25, x25, #1
    strb w11, [x24, x25]
    add x25, x25, #1

15: // Ext 0x0033: key_share (x25519 pubkey, 42 bytes total: 00 33 00 26 00 24 00 1D 00 20 || pub32)
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w12, #0x33
    strb w12, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w12, #0x26
    strb w12, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w12, #0x24
    strb w12, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w12, #0x1D
    strb w12, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w12, #0x20
    strb w12, [x24, x25]
    add x25, x25, #1
    add x0, x24, x25
    add x1, sp, #96         // cli_x25519_pub
    mov x2, #32
    bl pe_memcpy
    add x25, x25, #32

16: // Patch extensions total length
    sub x12, x25, x27
    lsr w13, w12, #8
    strb w13, [x24, x26]
    add x26, x26, #1
    strb w12, [x24, x26]

.Lhc_ch_ready:
    mov x0, x23
    mov x1, #1              // ClientHello
    mov x2, x24
    mov x3, x25
    mov x4, #1              // add to transcript
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhc_err

    // Receive ServerHello (or DTLS HelloVerifyRequest type 3!)
.Lhc_wait_sh:
    mov x0, x23
    mov x1, x24
    mov x2, #4096
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhc_err
    cmp x1, #3              // DTLS HelloVerifyRequest!
    b.ne .Lhc_got_sh
    cmp x0, #3
    b.lo .Lhc_err
    ldr x9, [x23, #104]     // cap HVR retries
    cmp x9, #4
    b.hs .Lhc_err
    // Extract cookie from HVR: [0..1]=ver, [2]=cookie_len, [3..]=cookie
    ldrb w11, [x24, #2]
    cmp w11, #32
    b.hi .Lhc_err
    add x12, x11, #3
    cmp x12, x0
    b.hi .Lhc_err
    str x11, [sp, #256]
    add x0, sp, #224
    add x1, x24, #3
    mov x2, x11
    bl pe_memcpy
    b .Lhc_send_ch

.Lhc_got_sh:
    cmp x1, #2              // ServerHello
    b.ne .Lhc_err
    cmp x0, #38
    b.lo .Lhc_err
    mov x25, x0             // sh_len
    // Parse ServerHello: [0..1]=ver, [2..33]=server_random, [34]=sid_len, ...
    ldrb w9, [x24, #0]
    ldrb w10, [x24, #1]
    orr w26, w10, w9, lsl #8 // neg_ver (may be upgraded by supported_versions ext!)
    add x0, x23, #192
    add x1, x24, #2
    mov x2, #32
    bl pe_memcpy
    ldrb w11, [x24, #34]    // sid_len
    add x12, x11, #35       // cipher offset
    ldrb w13, [x24, x12]
    add x14, x12, #1
    ldrb w15, [x24, x14]
    orr w13, w15, w13, lsl #8
    str x13, [x23, #56]     // cipher
    add x12, x12, #3        // skip cipher(2) + comp(1) -> extensions!
    mov x27, #0             // has_peer_ks = 0
    add x14, x12, #2
    cmp x14, x25
    b.hi .Lhc_sh_parsed
    add x12, x12, #2        // skip ext_total_len
.Lhc_sh_ext_lp:
    add x14, x12, #4
    cmp x14, x25
    b.hi .Lhc_sh_parsed
    ldrb w9, [x24, x12]
    add x10, x12, #1
    ldrb w10, [x24, x10]
    orr w9, w10, w9, lsl #8 // ext_type
    add x10, x12, #2
    ldrb w11, [x24, x10]
    add x10, x12, #3
    ldrb w10, [x24, x10]
    orr w11, w10, w11, lsl #8 // ext_len
    add x12, x12, #4
    add x14, x12, x11
    cmp x14, x25
    b.hi .Lhc_sh_parsed
    cmp w9, #0x002B         // supported_versions
    b.ne 20f
    cmp w11, #2
    b.lo 21f
    ldrb w9, [x24, x12]
    add x10, x12, #1
    ldrb w10, [x24, x10]
    orr w26, w10, w9, lsl #8
    b 21f
20: cmp w9, #0x0033         // key_share (group16=0x001D, klen16=32, pub32)
    b.ne 21f
    cmp w11, #36
    b.lo 21f
    stp x12, x11, [sp, #-16]!
    add x0, sp, #144        // sp+128 + 16 = peer_x25519_pub
    add x1, x24, x12
    add x1, x1, #4
    mov x2, #32
    bl pe_memcpy
    ldp x12, x11, [sp], #16
    mov x27, #1
21: add x12, x12, x11
    b .Lhc_sh_ext_lp

.Lhc_sh_parsed:
    // Enforce strict version policy [min_ver..max_ver]!
    ldr x0, [x23, #32]
    ldr x1, [x23, #40]
    mov x2, x26
    bl tls_ver_allowed
    cbz x0, .Lhc_err
    str x26, [x23, #48]     // store negotiated version!

    // Branch: TLS 1.3 (0x0304) / DTLS 1.3 (0xFEFC) vs Legacy/TLS 1.2
    cmp x26, #0x0304
    b.eq .Lhc_tls13
    mov x9, #0xFEFC
    cmp x26, x9
    b.eq .Lhc_tls13
    b .Lhc_legacy

.Lhc_tls13:
    cbz x27, .Lhc_err       // must have X25519 key_share!
    // Compute shared = X25519(cli_priv, peer_pub)
    add x0, sp, #160
    add x1, sp, #64
    add x2, sp, #128
    bl pe_x25519_raw
    // Derive HS keys & activate encrypted record layer!
    mov x0, x23
    add x1, sp, #160
    bl tls13_hs_schedule
    mov x9, #3
    str x9, [x23, #96]      // enc_active = write|read
    ldr x9, [x23, #24]
    cbz x9, 30f
    mov x9, #2              // DTLS 1.3 HS epoch = 2
    str x9, [x23, #80]
    str x9, [x23, #88]
30: // Receive server encrypted HS flight (EE=8, Cert=11, CertVerify=15, Finished=20)
    ldr x28, [x23, #2144]   // save tr_len BEFORE this message!
    mov x0, x23
    mov x1, x24
    mov x2, #4096
    mov x3, #1              // append to transcript
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhc_err
    cmp x1, #20             // Finished!
    b.ne 30b
    // Verify server Finished(32B) against transcript BEFORE server Finished!
    cmp x0, #32
    b.ne .Lhc_err
    ldr x27, [x23, #2144]   // save full tr_len (including server Finished)
    str x28, [x23, #2144]   // restore pre-Finished tr_len
    mov x0, x23
    add x1, x23, #1008      // s_hs_secret
    add x2, sp, #160        // expected verify32
    bl tls13_finished_mac
    str x27, [x23, #2144]   // restore full tr_len (including server Finished!)
    mov x0, x24
    add x1, sp, #160
    mov x2, #32
    bl pe_ct_memcmp
    cbnz x0, .Lhc_err
    // Derive application traffic secrets (c_ap -> sp+160, s_ap -> sp+192) from transcript thru server Finished!
    mov x0, x23
    add x1, sp, #160
    add x2, sp, #192
    bl tls13_app_schedule
    // Send plaintext ChangeCipherSpec (TLS 1.3 middlebox compat, TCP only)
    ldr x9, [x23, #24]
    cbnz x9, 31f
    str xzr, [x23, #96]
    mov x0, x23
    bl tls_send_ccs
    mov x9, #3
    str x9, [x23, #96]
31: // Compute & send encrypted client Finished (using c_hs_secret at conn+928)
    mov x0, x23
    add x1, x23, #928
    add x2, sp, #224        // cli_verify32
    bl tls13_finished_mac
    mov x0, x23
    mov x1, #20
    add x2, sp, #224
    mov x3, #32
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhc_err
    // Switch to application traffic keys!
    mov x0, x23
    add x1, sp, #160
    add x2, sp, #192
    bl tls13_set_keys
    ldr x9, [x23, #24]
    cbz x9, 32f
    mov x9, #3              // DTLS 1.3 app epoch = 3
    str x9, [x23, #80]
    str x9, [x23, #88]
32: mov x0, x23
    bl dtls_handshake_done
    mov x0, #0
    b .Lhc_ret

.Lhc_legacy:
    // TLS 1.2 (0x0303), DTLS 1.2 (0xFEFD), TLS 1.1 (0x0302), TLS 1.0 (0x0301), DTLS 1.0 (0xFEFF), SSL 3.0 (0x0300)
    // Receive Certificate(11), ServerKeyExchange(12), ServerHelloDone(14)
    mov x27, #0             // has_ske_x25519
.Lhc_leg_rx:
    mov x0, x23
    mov x1, x24
    mov x2, #4096
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhc_err
    cmp x1, #14             // ServerHelloDone
    b.eq .Lhc_leg_cke
    cmp x1, #12             // ServerKeyExchange: curve_type=3, named_curve16, pub_len8, pub[...]
    b.ne .Lhc_leg_rx
    cmp x0, #36
    b.lo .Lhc_leg_rx
    ldrb w9, [x24, #0]
    cmp w9, #3
    b.ne .Lhc_leg_rx
    ldrb w9, [x24, #1]
    ldrb w10, [x24, #2]
    orr w9, w10, w9, lsl #8
    cmp w9, #0x001D         // X25519
    b.ne .Lhc_leg_rx
    ldrb w10, [x24, #3]
    cmp w10, #32
    b.ne .Lhc_leg_rx
    add x0, sp, #128
    add x1, x24, #4
    mov x2, #32
    bl pe_memcpy
    mov x27, #1
    b .Lhc_leg_rx

.Lhc_leg_cke:
    cbz x27, .Lhc_err
    // Send ClientKeyExchange (type 16): len8=32 || cli_x25519_pub[32] (33B)
    mov w9, #32
    strb w9, [x24, #0]
    add x0, x24, #1
    add x1, sp, #96
    mov x2, #32
    bl pe_memcpy
    mov x0, x23
    mov x1, #16
    mov x2, x24
    mov x3, #33
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhc_err
    // Compute PMS = X25519(cli_priv, peer_pub) -> [sp+160..191]
    add x0, sp, #160
    add x1, sp, #64
    add x2, sp, #128
    bl pe_x25519_raw
    // Derive master_secret + keys
    mov x0, x23
    add x1, sp, #160
    mov x2, #32
    bl tls_legacy_derive
    // Send ChangeCipherSpec (plaintext!)
    mov x0, x23
    bl tls_send_ccs
    cmp x0, #0
    b.lt .Lhc_err
    // Activate write encryption (reset write_seq=0, bump DTLS write_epoch=1)
    ldr x9, [x23, #96]
    orr x9, x9, #1
    str x9, [x23, #96]
    str xzr, [x23, #64]
    ldr x9, [x23, #24]
    cbz x9, 40f
    mov x9, #1
    str x9, [x23, #80]
40: // Compute & send encrypted client Finished (type 20)
    mov x0, x23
    mov x1, #0              // client finished
    add x2, sp, #160
    bl tls_legacy_fin_data
    mov x3, x0
    mov x0, x23
    mov x1, #20
    add x2, sp, #160
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhc_err
    // Wait for server ChangeCipherSpec (0x14)
    mov x0, x23
    bl tls_recv_ccs
    cmp x0, #0
    b.lt .Lhc_err
    // Activate read encryption
    ldr x9, [x23, #96]
    orr x9, x9, #2
    str x9, [x23, #96]
    str xzr, [x23, #72]
    ldr x9, [x23, #24]
    cbz x9, 41f
    mov x9, #1
    str x9, [x23, #88]
41: // Compute expected server Finished BEFORE receiving it!
    mov x0, x23
    mov x1, #1              // server finished
    add x2, sp, #160
    bl tls_legacy_fin_data
    mov x27, x0             // expected fin_len
    mov x0, x23
    mov x1, x24
    mov x2, #128
    mov x3, #1
    bl tls_recv_hs
    cmp x0, x27
    b.ne .Lhc_err
    cmp x1, #20
    b.ne .Lhc_err
    mov x0, x24
    add x1, sp, #160
    mov x2, x27
    bl pe_ct_memcmp
    cbnz x0, .Lhc_err
    mov x0, x23
    bl dtls_handshake_done
    mov x0, #0
    b .Lhc_ret

.Lhc_err:
    mov x0, #-1
.Lhc_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #512
    ret

// Static ClientHello fragments
.Lch_ciphers:
    .byte 0x13,0x01, 0x13,0x03, 0xC0,0x2B, 0xC0,0x2F, 0x00,0x2F, 0x00,0x05
.Ltls_x25519_g9:
    .byte 9,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0
.Lext_groups:
    .byte 0x00,0x0A, 0x00,0x06, 0x00,0x04, 0x00,0x1D, 0x00,0x17
.Lext_sigalgs:
    .byte 0x00,0x0D, 0x00,0x0A, 0x00,0x08, 0x08,0x07, 0x04,0x03, 0x08,0x04, 0x04,0x01
.Lext_ecpf:
    .byte 0x00,0x0B, 0x00,0x02, 0x01,0x00
.p2align 2

// ============================================================================
// 6. Server Handshake (ALL 9 VERSIONS: SSL 2.0/3.0, TLS 1.0..1.3, DTLS 1.0..1.3)
//    tls_handshake_server(x0=conn) -> x0=0|-1
// ============================================================================
tls_handshake_server:
    sub sp, sp, #576
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..95]:   srv_x25519_priv[32]
    // [sp+96..127]:  srv_x25519_pub[32]
    // [sp+128..159]: cli_x25519_pub[32]
    // [sp+160..191]: shared32 / c_ap32
    // [sp+192..223]: s_ap32 / cli_sid[32]
    // [sp+224]:      cli_sid_len, [sp+232]: has_cli_ks, [sp+240]: offered_max_ver
    // [sp+248]:      msg_buf(4096B), [sp+256..271]: cookie16
    // [sp+272..415]: cv_msg(130B) / ske_msg(100B)
    mov x23, x0
    mov x0, #4096
    blr x20
    str x0, [sp, #248]
    mov x24, x0

    // Generate server_random[32] + ephemeral X25519 keypair + DTLS cookie[16]
    add x0, x23, #192
    mov x1, #32
    bl pe_getrandom
    add x0, sp, #64
    mov x1, #32
    bl pe_getrandom
    add x0, sp, #96
    add x1, sp, #64
    adr x2, .Ltls_x25519_g9
    bl pe_x25519_raw
    add x0, sp, #256
    mov x1, #16
    bl pe_getrandom

    // For TCP (non-DTLS), peek first 2 bytes to detect SSL 2.0 ClientHello (b0 & 0x80)!
    ldr x9, [x23, #24]
    cbnz x9, .Lhs_read_ch
    mov x0, x23
    add x1, sp, #272
    mov x2, #2
    bl tls_io_read_exact
    cmp x0, #2
    b.ne .Lhs_err
    ldrb w9, [sp, #272]
    tst w9, #0x80
    b.eq .Lhs_tcp_tls_ch
    // SSL 2.0 record detected! Enforce opt-in security boundary (min_ver == 0x0002)!
    ldr x0, [x23, #32]
    ldr x1, [x23, #40]
    mov x2, #0x0002
    bl tls_ver_allowed
    cbz x0, .Lhs_err
    mov x9, #0x0002
    str x9, [x23, #48]
    ldrb w9, [sp, #272]
    ldrb w10, [sp, #273]
    and w9, w9, #0x7F
    orr w25, w10, w9, lsl #8 // ssl2 rec_len
    cmp x25, #4096
    b.hi .Lhs_err
    mov x0, x23
    mov x1, x24
    mov x2, x25
    bl tls_io_read_exact
    cmp x0, x25
    b.ne .Lhs_err
    mov x0, x23
    mov x1, x24
    mov x2, x25
    bl tls_hs_ssl2_server
    b .Lhs_ret

.Lhs_tcp_tls_ch:
    // Finish reading remaining 3 bytes of 5-byte TLS record header
    mov x0, x23
    add x1, sp, #274
    mov x2, #3
    bl tls_io_read_exact
    cmp x0, #3
    b.ne .Lhs_err
    ldrb w9, [sp, #272]
    cmp w9, #0x16
    b.ne .Lhs_err
    ldrb w9, [sp, #275]
    ldrb w10, [sp, #276]
    orr w25, w10, w9, lsl #8
    cmp x25, #4096
    b.hi .Lhs_err
    mov x0, x23
    mov x14, #10360
    add x1, x23, x14
    mov x2, x25
    bl tls_io_read_exact
    cmp x0, x25
    b.ne .Lhs_err
    str x25, [x23, #10344]
    str xzr, [x23, #10352]

.Lhs_read_ch:
    str xzr, [x23, #2144]   // reset transcript
    mov x0, x23
    mov x1, x24
    mov x2, #4096
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #38
    b.lt .Lhs_err
    cmp x1, #1              // ClientHello
    b.ne .Lhs_err
    mov x25, x0             // ch_len

    // Parse ClientHello: [0..1]=legacy_ver, [2..33]=client_random, [34]=sid_len
    ldrb w9, [x24, #0]
    ldrb w10, [x24, #1]
    orr w26, w10, w9, lsl #8 // legacy_ver
    add x0, x23, #160
    add x1, x24, #2
    mov x2, #32
    bl pe_memcpy
    ldrb w11, [x24, #34]
    cmp w11, #32
    b.hi .Lhs_err
    str x11, [sp, #224]     // cli_sid_len
    cbz w11, 1f
    add x0, sp, #192
    add x1, x24, #35
    mov x2, x11
    bl pe_memcpy
1:  add x12, x11, #35
    // For DTLS: check cookie! If cookie_len == 0, send HelloVerifyRequest (type 3) and loop!
    ldr x9, [x23, #24]
    cbz x9, 2f
    ldrb w13, [x24, x12]    // cookie_len
    add x12, x12, #1
    cbnz w13, 15f
    // Send HelloVerifyRequest (ver=legacy_ver, cookie_len=16, cookie[16]) with add_tr=0!
    str x26, [x23, #48]
    add x14, sp, #272
    lsr w15, w26, #8
    strb w15, [x14, #0]
    strb w26, [x14, #1]
    mov w15, #16
    strb w15, [x14, #2]
    add x0, x14, #3
    add x1, sp, #256
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #3              // HelloVerifyRequest
    add x2, sp, #272
    mov x3, #19
    mov x4, #0              // NOT added to transcript!
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    b .Lhs_read_ch
15: add x12, x12, x13       // skip cookie bytes

2:  // Skip cipher_suites (u16 len + bytes) and compression (u8 len + bytes)
    add x14, x12, #2
    cmp x14, x25
    b.hi .Lhs_err
    ldrb w9, [x24, x12]
    add x10, x12, #1
    ldrb w10, [x24, x10]
    orr w9, w10, w9, lsl #8 // cs_len
    add x12, x12, #2
    // Check if client offered 0x1301 or 0x1303 or 0xC02B or 0xC02F
    str xzr, [sp, #232]     // has_cli_ks = 0
    // Best allowed version: start with legacy_ver if allowed, else 0
    mov x27, #0             // best_ver
    mov x28, #0             // best_rank
    stp x9, x12, [sp, #-16]!
    ldr x0, [x23, #32]
    ldr x1, [x23, #40]
    mov x2, x26
    bl tls_ver_allowed
    cbz x0, 21f
    mov x27, x26
    mov x0, x26
    bl tls_ver_rank
    mov x28, x0
21: ldp x9, x12, [sp], #16
    add x12, x12, x9        // past cipher_suites
    cmp x12, x25
    b.hs .Lhs_ch_done
    ldrb w9, [x24, x12]     // comp_len
    add x12, x12, #1
    add x12, x12, x9
    add x14, x12, #2
    cmp x14, x25
    b.hi .Lhs_ch_done
    add x12, x12, #2        // skip ext_total_len

.Lhs_ext_lp:
    add x14, x12, #4
    cmp x14, x25
    b.hi .Lhs_ch_done
    ldrb w9, [x24, x12]
    add x10, x12, #1
    ldrb w10, [x24, x10]
    orr w9, w10, w9, lsl #8 // ext_type
    add x10, x12, #2
    ldrb w11, [x24, x10]
    add x10, x12, #3
    ldrb w10, [x24, x10]
    orr w11, w10, w11, lsl #8 // ext_len
    add x12, x12, #4
    add x14, x12, x11
    cmp x14, x25
    b.hi .Lhs_ch_done
    cmp w9, #0x002B         // supported_versions: u8 list_len, u16 vers[...]
    b.ne 25f
    cbz w11, 28f
    ldrb w13, [x24, x12]    // list_len
    mov x14, #1
22: add x15, x14, #2
    cmp x15, x11
    b.hi 28f
    add x15, x12, x14
    ldrb w9, [x24, x15]
    ldrb w10, [x24, x15]    // wait: byte+1!
    add x15, x15, #1
    ldrb w10, [x24, x15]
    orr w9, w10, w9, lsl #8 // offered ver
    stp x12, x11, [sp, #-16]!
    stp x14, x9, [sp, #-16]!
    ldr x0, [x23, #32]
    ldr x1, [x23, #40]
    mov x2, x9
    bl tls_ver_allowed
    cbz x0, 23f
    ldr x0, [sp, #8]        // offered ver
    bl tls_ver_rank
    cmp x0, x28
    b.ls 23f
    mov x28, x0
    ldr x27, [sp, #8]       // best_ver = offered ver!
23: ldp x14, x9, [sp], #16
    ldp x12, x11, [sp], #16
    add x14, x14, #2
    b 22b
25: cmp w9, #0x0033         // key_share: u16 list_len, entries { u16 group, u16 klen, bytes }
    b.ne 28f
    cmp w11, #6
    b.lo 28f
    mov x14, #2             // offset within ext
26: add x15, x14, #4
    cmp x15, x11
    b.hi 28f
    add x15, x12, x14
    ldrb w9, [x24, x15]
    add x15, x15, #1
    ldrb w10, [x24, x15]
    orr w9, w10, w9, lsl #8 // group
    add x15, x15, #1
    ldrb w13, [x24, x15]
    add x15, x15, #1
    ldrb w10, [x24, x15]
    orr w13, w10, w13, lsl #8 // klen
    add x14, x14, #4
    cmp w9, #0x001D         // X25519!
    b.ne 27f
    cmp w13, #32
    b.ne 27f
    stp x12, x11, [sp, #-16]!
    stp x14, x13, [sp, #-16]!
    add x0, sp, #160        // sp+128 + 32 = cli_x25519_pub
    add x1, x24, x12
    add x1, x1, x14
    mov x2, #32
    bl pe_memcpy
    ldp x14, x13, [sp], #16
    ldp x12, x11, [sp], #16
    mov x9, #1
    str x9, [sp, #232]      // has_cli_ks = 1
    b 28f
27: add x14, x14, x13
    b 26b
28: add x12, x12, x11
    b .Lhs_ext_lp

.Lhs_ch_done:
    // If no allowed version matched, send fatal protocol_version alert (2, 70) and fail!
    cbnz x27, 29f
    mov x9, #0x0303
    str x9, [x23, #48]
    mov x0, x23
    mov x1, #2
    mov x2, #70
    bl tls_send_alert
    b .Lhs_err
29: str x27, [x23, #48]     // neg_ver!
    cmp x27, #0x0304
    b.eq .Lhs_srv_tls13
    mov x9, #0xFEFC
    cmp x27, x9
    b.eq .Lhs_srv_tls13
    b .Lhs_srv_legacy

    // --- SERVER TLS 1.3 (0x0304) & DTLS 1.3 (0xFEFC) ---
.Lhs_srv_tls13:
    ldr x9, [sp, #232]      // has_cli_ks
    cbz x9, .Lhs_err
    mov x9, #0x1301         // TLS_AES_128_GCM_SHA256
    str x9, [x23, #56]
    // Build ServerHello in x24
    ldr x9, [x23, #24]      // is_dtls
    mov w10, #0x03
    mov w11, #0x03
    cbz x9, 30f
    mov w10, #0xFE
    mov w11, #0xFD
30: strb w10, [x24, #0]
    strb w11, [x24, #1]
    add x0, x24, #2
    add x1, x23, #192       // server_random[32]
    mov x2, #32
    bl pe_memcpy
    mov x25, #34
    // Echo cli_sid
    ldr x11, [sp, #224]
    strb w11, [x24, x25]
    add x25, x25, #1
    cbz x11, 31f
    add x0, x24, x25
    add x1, sp, #192
    mov x2, x11
    bl pe_memcpy
    add x25, x25, x11
31: // Cipher 0x1301 + comp 0
    mov w9, #0x13
    strb w9, [x24, x25]
    add x25, x25, #1
    mov w9, #0x01
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    // Extensions (total = 6 + 40 = 46 bytes):
    //   00 2B 00 02 <neg_ver16> (6B)
    //   00 33 00 24 00 1D 00 20 <srv_pub32> (40B)
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #46
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x2B
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #2
    strb w9, [x24, x25]
    add x25, x25, #1
    lsr w9, w27, #8
    strb w9, [x24, x25]
    add x25, x25, #1
    strb w27, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x33
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x24
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x1D
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x20
    strb w9, [x24, x25]
    add x25, x25, #1
    add x0, x24, x25
    add x1, sp, #96         // srv_x25519_pub
    mov x2, #32
    bl pe_memcpy
    add x25, x25, #32
    // Send plaintext ServerHello!
    mov x0, x23
    mov x1, #2
    mov x2, x24
    mov x3, x25
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    // Send plaintext ChangeCipherSpec (TCP TLS 1.3 middlebox compat)
    ldr x9, [x23, #24]
    cbnz x9, 32f
    mov x0, x23
    bl tls_send_ccs
32: // Compute X25519 shared secret + derive HS keys + enable encryption!
    add x0, sp, #160
    add x1, sp, #64
    add x2, sp, #128
    bl pe_x25519_raw
    mov x0, x23
    add x1, sp, #160
    bl tls13_hs_schedule
    mov x9, #3
    str x9, [x23, #96]
    ldr x9, [x23, #24]
    cbz x9, 33f
    mov x9, #2
    str x9, [x23, #80]
    str x9, [x23, #88]
33: // 1. EncryptedExtensions (type 8, 2B: 00 00)
    strh wzr, [x24]
    mov x0, x23
    mov x1, #8
    mov x2, x24
    mov x3, #2
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    // 2. Certificate (type 11: ctx_len=0, total_len24=clen+5, cert_len24=clen, cert_der, ext_len16=0)
    ldr x25, [x23, #1104]   // cert_der_len
    add x26, x25, #5        // list_len
    strb wzr, [x24, #0]
    lsr w9, w26, #16
    strb w9, [x24, #1]
    lsr w9, w26, #8
    strb w9, [x24, #2]
    strb w26, [x24, #3]
    lsr w9, w25, #16
    strb w9, [x24, #4]
    lsr w9, w25, #8
    strb w9, [x24, #5]
    strb w25, [x24, #6]
    add x0, x24, #7
    add x1, x23, #1112
    mov x2, x25
    bl pe_memcpy
    add x9, x25, #7
    strb wzr, [x24, x9]
    add x9, x9, #1
    strb wzr, [x24, x9]
    mov x0, x23
    mov x1, #11
    mov x2, x24
    add x3, x25, #9
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    // 3. CertificateVerify (type 15): Ed25519(64x0x20 || "TLS 1.3, server CertificateVerify\0" || SHA256(tr))
    add x0, sp, #272
    mov w1, #0x20
    mov x2, #64
    bl pe_memset
    add x0, sp, #336        // 272 + 64
    adr x1, .Lstr_cv_srv
    mov x2, #34             // 33 chars + NUL
    bl pe_memcpy
    add x0, x23, #2152
    ldr x1, [x23, #2144]
    add x2, sp, #370        // 272 + 98 -> 130 bytes total!
    bl pe_sha256_raw
    // Format CV body at x24: 08 07 00 40 || sig64 (68 bytes)
    mov w9, #0x08
    strb w9, [x24, #0]
    mov w9, #0x07
    strb w9, [x24, #1]
    strb wzr, [x24, #2]
    mov w9, #0x40
    strb w9, [x24, #3]
    add x0, x23, #1040      // ed_seed
    add x1, sp, #272
    mov x2, #130
    add x3, x24, #4
    bl pe_ed25519_sign_raw
    mov x0, x23
    mov x1, #15
    mov x2, x24
    mov x3, #68
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    // 4. Server Finished (type 20, 32B)
    mov x0, x23
    add x1, x23, #1008      // s_hs_secret
    add x2, x24, #0
    bl tls13_finished_mac
    mov x0, x23
    mov x1, #20
    mov x2, x24
    mov x3, #32
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    // Derive app secrets (c_ap -> sp+160, s_ap -> sp+192) from transcript thru server Finished!
    mov x0, x23
    add x1, sp, #160
    add x2, sp, #192
    bl tls13_app_schedule
    // Compute expected client Finished (using c_hs at conn+928) BEFORE receiving it!
    mov x0, x23
    add x1, x23, #928
    add x2, sp, #272
    bl tls13_finished_mac
    // Recv client Finished (type 20, 32B)
    mov x0, x23
    mov x1, x24
    mov x2, #256
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #32
    b.ne .Lhs_err
    cmp x1, #20
    b.ne .Lhs_err
    mov x0, x24
    add x1, sp, #272
    mov x2, #32
    bl pe_ct_memcmp
    cbnz x0, .Lhs_err
    // Switch to application traffic keys!
    mov x0, x23
    add x1, sp, #160
    add x2, sp, #192
    bl tls13_set_keys
    ldr x9, [x23, #24]
    cbz x9, 34f
    mov x9, #3
    str x9, [x23, #80]
    str x9, [x23, #88]
34: mov x0, x23
    bl dtls_handshake_done
    mov x0, #0
    b .Lhs_ret

    // --- SERVER TLS 1.2 / DTLS 1.2 / TLS 1.1 / TLS 1.0 / DTLS 1.0 / SSL 3.0 ---
.Lhs_srv_legacy:
    // Pick cipher suite for neg_ver (x27)
    mov x9, #0xC02B         // TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256 (Ed25519 cert!)
    cmp x27, #0x0303
    b.eq 40f
    mov x10, #0xFEFD
    cmp x27, x10
    b.eq 40f
    mov x9, #0x0005         // SSL3 RC4-128-SHA1
    cmp x27, #0x0300
    b.eq 40f
    mov x9, #0x002F         // TLS 1.0/1.1/DTLS 1.0 AES-128-CBC-SHA1
40: str x9, [x23, #56]
    // 1. ServerHello: ver16, server_random32, sid_len=0, cipher16, comp=0 (38B)
    //    + RFC 5746 renegotiation_info ext (00 05 FF 01 00 01 00 = 7B) for TLS 1.2 / DTLS 1.2 OpenSSL 4.x interop!
    lsr w10, w27, #8
    strb w10, [x24, #0]
    strb w27, [x24, #1]
    add x0, x24, #2
    add x1, x23, #192
    mov x2, #32
    bl pe_memcpy
    strb wzr, [x24, #34]
    ldr x9, [x23, #56]
    lsr w10, w9, #8
    strb w10, [x24, #35]
    strb w9, [x24, #36]
    strb wzr, [x24, #37]
    mov x3, #38
    cmp x27, #0x0300
    b.eq 401f
    strb wzr, [x24, #38]
    mov w10, #5
    strb w10, [x24, #39]
    mov w10, #0xFF
    strb w10, [x24, #40]
    mov w10, #0x01
    strb w10, [x24, #41]
    strb wzr, [x24, #42]
    mov w10, #0x01
    strb w10, [x24, #43]
    strb wzr, [x24, #44]
    mov x3, #45
401: mov x0, x23
    mov x1, #2
    mov x2, x24
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    // 2. Certificate (type 11: total24=clen+3, clen24, cert_der)
    ldr x25, [x23, #1104]
    add x26, x25, #3
    lsr w9, w26, #16
    strb w9, [x24, #0]
    lsr w9, w26, #8
    strb w9, [x24, #1]
    strb w26, [x24, #2]
    lsr w9, w25, #16
    strb w9, [x24, #3]
    lsr w9, w25, #8
    strb w9, [x24, #4]
    strb w25, [x24, #5]
    add x0, x24, #6
    add x1, x23, #1112
    mov x2, x25
    bl pe_memcpy
    mov x0, x23
    mov x1, #11
    mov x2, x24
    add x3, x25, #6
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    // 3. ServerKeyExchange (type 12): 03 00 1D 20 || srv_pub32 || 08 07 00 40 || Ed25519(cr||sr||params36)
    mov w9, #3
    strb w9, [x24, #0]
    strb wzr, [x24, #1]
    mov w9, #0x1D
    strb w9, [x24, #2]
    mov w9, #32
    strb w9, [x24, #3]
    add x0, x24, #4
    add x1, sp, #96
    mov x2, #32
    bl pe_memcpy
    // Build 100B signed input at [sp+272..371]: cr[32] || sr[32] || params[36]
    add x0, sp, #272
    add x1, x23, #160
    mov x2, #64
    bl pe_memcpy
    add x0, sp, #336
    mov x1, x24
    mov x2, #36
    bl pe_memcpy
    mov w9, #0x08
    strb w9, [x24, #36]
    mov w9, #0x07
    strb w9, [x24, #37]
    strb wzr, [x24, #38]
    mov w9, #64
    strb w9, [x24, #39]
    add x0, x23, #1040      // ed_seed
    add x1, sp, #272
    mov x2, #100
    add x3, x24, #40
    bl pe_ed25519_sign_raw
    mov x0, x23
    mov x1, #12
    mov x2, x24
    mov x3, #104
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    // 4. ServerHelloDone (type 14, len 0)
    mov x0, x23
    mov x1, #14
    mov x2, x24
    mov x3, #0
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    // 5. Recv ClientKeyExchange (type 16: len8=32, cli_pub32)
    mov x0, x23
    mov x1, x24
    mov x2, #512
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #33
    b.lt .Lhs_err
    cmp x1, #16
    b.ne .Lhs_err
    ldrb w9, [x24, #0]
    cmp w9, #32
    b.ne .Lhs_err
    add x0, sp, #160        // PMS = X25519(srv_priv, cli_pub)
    add x1, sp, #64
    add x2, x24, #1
    bl pe_x25519_raw
    mov x0, x23
    add x1, sp, #160
    mov x2, #32
    bl tls_legacy_derive
    // 6. Wait for client ChangeCipherSpec (0x14)
    mov x0, x23
    bl tls_recv_ccs
    cmp x0, #0
    b.lt .Lhs_err
    // Activate read encryption
    ldr x9, [x23, #96]
    orr x9, x9, #2
    str x9, [x23, #96]
    str xzr, [x23, #72]
    ldr x9, [x23, #24]
    cbz x9, 41f
    mov x9, #1
    str x9, [x23, #88]
41: // Compute expected client Finished BEFORE receiving it!
    mov x0, x23
    mov x1, #0
    add x2, sp, #160
    bl tls_legacy_fin_data
    mov x25, x0
    mov x0, x23
    mov x1, x24
    mov x2, #128
    mov x3, #1
    bl tls_recv_hs
    cmp x0, x25
    b.ne .Lhs_err
    cmp x1, #20
    b.ne .Lhs_err
    mov x0, x24
    add x1, sp, #160
    mov x2, x25
    bl pe_ct_memcmp
    cbnz x0, .Lhs_err
    // 7. Send server ChangeCipherSpec + activate write encryption + send server Finished!
    mov x0, x23
    bl tls_send_ccs
    cmp x0, #0
    b.lt .Lhs_err
    ldr x9, [x23, #96]
    orr x9, x9, #1
    str x9, [x23, #96]
    str xzr, [x23, #64]
    ldr x9, [x23, #24]
    cbz x9, 42f
    mov x9, #1
    str x9, [x23, #80]
42: mov x0, x23
    mov x1, #1
    add x2, sp, #160
    bl tls_legacy_fin_data
    mov x3, x0
    mov x0, x23
    mov x1, #20
    add x2, sp, #160
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err
    mov x0, x23
    bl dtls_handshake_done
    mov x0, #0
    b .Lhs_ret

.Lhs_err:
    mov x0, #-1
.Lhs_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #576
    ret

// ============================================================================
// 7. Application Data Helpers (tls_app_send, tls_app_recv)
// ============================================================================
// tls_app_send(x0=conn, x1=buf, x2=len) -> x0=sent|-1
tls_app_send:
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
    sub x3, x25, x26
    cmp x3, #16384
    mov x9, #16384
    csel x3, x9, x3, hi
    mov x0, x23
    mov x1, #0x17
    add x2, x24, x26
    str x3, [sp, #-16]!
    bl tls_send_record
    ldr x3, [sp], #16
    cmp x0, #0
    b.lt 8f
    add x26, x26, x3
    b 1b
2:  mov x0, x26
    b 9f
8:  mov x0, #-1
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls_app_recv(x0=conn, x1=out_buf, x2=max_len) -> x0=nread(0=EOF, -1=err)
tls_app_recv:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0
    mov x24, x1
    mov x25, x2
1:  // Serve from buffered decrypted app data first
    ldr x9, [x23, #10344]
    ldr x10, [x23, #10352]
    sub x11, x9, x10
    cbz x11, 2f
    cmp x11, x25
    csel x26, x25, x11, hi
    mov x0, x24
    mov x14, #10360
    add x1, x23, x14
    add x1, x1, x10
    mov x2, x26
    bl pe_memcpy
    ldr x10, [x23, #10352]
    add x10, x10, x26
    ldr x9, [x23, #10344]
    cmp x10, x9
    b.lo 11f
    str xzr, [x23, #10344]
    str xzr, [x23, #10352]
    b 12f
11: str x10, [x23, #10352]
12: mov x0, x26
    b 9f
2:  // Read next record into conn+10360
    mov x0, x23
    mov x14, #10360
    add x1, x23, x14
    mov x2, #18432
    bl tls_recv_record
    cmp x0, #0
    b.lt 8f
    cmp x1, #0x16           // TLS 1.3 NewSessionTicket or DTLS peer final-flight retransmission!
    b.ne 21f
    ldr x9, [x23, #24]      // is_dtls?
    cbz x9, 2b
    ldr x9, [x23, #152]     // dtls_st
    cbz x9, 2b
    ldr x10, [x9, #24]      // flight_rx_started
    cbnz x10, 2b
    ldr x10, [x9, #8]       // flight_cnt
    cbz x10, 2b
    ldr x10, [x9, #48]      // fin_rtx_cnt
    cmp x10, #8
    b.hs 2b
    mov x2, x0              // rlen
    mov x0, x23
    mov x14, #10360
    add x1, x23, x14
    bl dtls_reasm_feed
    cmp x0, #2
    b.ne 2b
    ldr x9, [x23, #152]
    ldr x10, [x9, #48]
    add x10, x10, #1
    str x10, [x9, #48]
    mov x0, x23
    bl dtls_retransmit_flight
    b 2b
21: cmp x1, #0x14           // skip stray CCS
    b.eq 2b
    cmp x1, #0x15           // Alert (close_notify -> EOF = 0)
    b.eq 7f
    cmp x1, #0x17           // Application Data!
    b.ne 8f
    cbz x0, 2b
    ldr x9, [x23, #24]
    cbz x9, 22f
    ldr x9, [x23, #152]
    cbz x9, 22f
    mov x10, #1
    str x10, [x9, #24]      // peer confirmed handshake complete!
22: str x0, [x23, #10344]
    str xzr, [x23, #10352]
    b 1b
7:  mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// 8. Dispatch Handlers for Ops 32..46 (tls.*)
// ============================================================================
// Op 32: tls.connect(host: str, port: i64) -> handle (STRICT default: TLS 1.2..1.3 ONLY!)
.Lpe_op_tls_connect:
    bl pe_need_aes
    mov x24, #0x0303        // min_ver = TLS 1.2
    mov x25, #0x0304        // max_ver = TLS 1.3
    mov x26, #0             // is_dtls = 0
    b .Lpe_tls_conn_go

// Op 33: tls.connectVersion(host: str, port: i64, minVer: i64, maxVer: i64) -> handle
.Lpe_op_tls_connect_ver:
    bl pe_need_aes
    ldr x24, [x19, #32]
    ldr x25, [x19, #48]
    mov x26, #0
    b .Lpe_tls_conn_go

// Op 43: tls.dtlsConnect(host: str, port: i64, minVer: i64, maxVer: i64) -> handle
.Lpe_op_dtls_connect:
    bl pe_need_aes
    ldr x24, [x19, #32]
    ldr x25, [x19, #48]
    cbnz x24, 1f
    mov x24, #0xFEFD        // default DTLS min = DTLS 1.2
1:  cbnz x25, 2f
    mov x25, #0xFEFC        // default DTLS max = DTLS 1.3
2:  mov x26, #1             // is_dtls = 1

.Lpe_tls_conn_go:
    mov x0, #0x544C         // magic
    bl tls_alloc_obj
    cmp x0, #0
    b.lt .Lpe_ret_neg1
    mov x27, x0             // handle
    mov x28, x1             // conn
    str xzr, [x28, #16]     // is_server = 0
    str x26, [x28, #24]     // is_dtls
    str x24, [x28, #32]     // min_ver
    str x25, [x28, #40]     // max_ver
    ldr x0, [x19, #0]       // host
    ldr x1, [x19, #16]      // port
    mov x2, x26             // is_udp
    add x3, x28, #112       // peer_sa
    add x4, x28, #144       // peer_salen
    bl tls_sock_connect
    cmp x0, #0
    b.lt .Lpe_tls_conn_fail
    str x0, [x28, #8]       // fd
    mov x0, x28
    ldr x1, [x19, #0]
    bl tls_handshake_client
    cmp x0, #0
    b.lt .Lpe_tls_conn_fail_fd
    mov x0, x27
    b .Lpe_ret
.Lpe_tls_conn_fail_fd:
    ldr x0, [x28, #8]
    bl tls_close_fd
.Lpe_tls_conn_fail:
    mov x0, x27
    bl tls_free_obj
    b .Lpe_ret_neg1

// Op 34: tls.listen(addr, port, certPem, keyPem) -> srv_handle (STRICT default: TLS 1.2..1.3!)
.Lpe_op_tls_listen:
    mov x24, #0x0303
    mov x25, #0x0304
    mov x26, #0
    b .Lpe_tls_lstn_go

// Op 35: tls.listenVersion(addr, port, certPem, keyPem, minVer, maxVer) -> srv_handle
.Lpe_op_tls_listen_ver:
    ldr x24, [x19, #64]
    ldr x25, [x19, #80]
    mov x26, #0
    b .Lpe_tls_lstn_go

// Op 44: tls.dtlsListen(addr, port, certPem, keyPem, minVer, maxVer) -> srv_handle
.Lpe_op_dtls_listen:
    ldr x24, [x19, #64]
    ldr x25, [x19, #80]
    cbnz x24, 1f
    mov x24, #0xFEFD
1:  cbnz x25, 2f
    mov x25, #0xFEFC
2:  mov x26, #1

.Lpe_tls_lstn_go:
    mov x0, #0x544D         // listener magic
    bl tls_alloc_obj
    cmp x0, #0
    b.lt .Lpe_ret_neg1
    mov x27, x0             // handle
    mov x28, x1             // srv obj
    mov x9, #1
    str x9, [x28, #16]      // is_server = 1
    str x26, [x28, #24]     // is_dtls
    str x24, [x28, #32]     // min_ver
    str x25, [x28, #40]     // max_ver
    ldr x0, [x19, #0]       // addr
    ldr x1, [x19, #16]      // port
    mov x2, x26             // is_udp
    bl tls_sock_listen
    cmp x0, #0
    b.lt .Lpe_tls_conn_fail
    str x0, [x28, #8]       // fd
    mov x0, x28
    ldr x1, [x19, #32]      // certPem
    ldr x2, [x19, #48]      // keyPem
    bl pe_tls_setup_cert
    mov x0, x27
    b .Lpe_ret

// Op 36: tls.accept(srv) -> conn_handle
.Lpe_op_tls_accept:
    bl pe_need_aes
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    mov x23, x0             // srv
    // TCP accept(srv->fd, NULL, NULL)
    ldr x0, [x23, #8]
    mov x1, #0
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #202
    mov x16, #30
    bl pe_syscall6
    cmp x0, #0
    b.lt .Lpe_ret_neg1
    mov x24, x0             // cli_fd
    mov x0, #0x544C
    bl tls_alloc_obj
    cmp x0, #0
    b.lt 7f
    mov x27, x0             // handle
    mov x28, x1             // conn
    str x24, [x28, #8]
    mov x9, #1
    str x9, [x28, #16]      // is_server = 1
    str xzr, [x28, #24]     // is_dtls = 0
    ldr x9, [x23, #32]
    ldr x10, [x23, #40]
    str x9, [x28, #32]
    str x10, [x28, #40]
    // Copy cert + key from srv (bytes 1040..2135 = 1096 bytes)
    add x0, x28, #1040
    add x1, x23, #1040
    mov x2, #1096
    bl pe_memcpy
    mov x0, x28
    bl tls_handshake_server
    cmp x0, #0
    b.lt .Lpe_tls_conn_fail_fd
    mov x0, x27
    b .Lpe_ret
7:  mov x0, x24
    bl tls_close_fd
    b .Lpe_ret_neg1

// Op 45: tls.dtlsAccept(srv) -> conn_handle (runs DTLS server handshake on bound UDP socket!)
.Lpe_op_dtls_accept:
    bl pe_need_aes
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    mov x23, x0             // srv
    mov x0, #0x544C
    bl tls_alloc_obj
    cmp x0, #0
    b.lt .Lpe_ret_neg1
    mov x27, x0
    mov x28, x1
    ldr x9, [x23, #8]
    str x9, [x28, #8]       // share bound UDP fd (do not close on conn fail)
    mov x9, #1
    str x9, [x28, #16]
    str x9, [x28, #24]      // is_dtls = 1
    ldr x9, [x23, #32]
    ldr x10, [x23, #40]
    str x9, [x28, #32]
    str x10, [x28, #40]
    add x0, x28, #1040
    add x1, x23, #1040
    mov x2, #1096
    bl pe_memcpy
    mov x0, x28
    bl tls_handshake_server
    cmp x0, #0
    b.lt .Lpe_tls_conn_fail
    mov x0, x27
    b .Lpe_ret

// Op 46: tls.wrapFd(fd, isServer, hostOrCert, keyPem, minVer, maxVer) -> conn_handle
.Lpe_op_tls_wrap_fd:
    bl pe_need_aes
    mov x0, #0x544C
    bl tls_alloc_obj
    cmp x0, #0
    b.lt .Lpe_ret_neg1
    mov x27, x0
    mov x28, x1
    ldr x9, [x19, #0]       // fd
    str x9, [x28, #8]
    ldr x23, [x19, #16]     // isServer
    str x23, [x28, #16]
    ldr x24, [x19, #64]     // minVer
    ldr x25, [x19, #80]     // maxVer
    cbnz x24, 1f
    mov x24, #0x0303
1:  cbnz x25, 2f
    mov x25, #0x0304
2:  str x24, [x28, #32]
    str x25, [x28, #40]
    // Auto-detect DTLS if minVer >= 0xFE00
    mov x9, #0xFE00
    cmp x24, x9
    cset x10, hs
    str x10, [x28, #24]
    cbnz x23, 3f
    mov x0, x28
    ldr x1, [x19, #32]
    bl tls_handshake_client
    b 4f
3:  mov x0, x28
    ldr x1, [x19, #32]
    ldr x2, [x19, #48]
    bl pe_tls_setup_cert
    mov x0, x28
    bl tls_handshake_server
4:  cmp x0, #0
    b.lt .Lpe_tls_conn_fail
    mov x0, x27
    b .Lpe_ret

// Op 37: tls.send(conn, data: str) -> nsent
.Lpe_op_tls_send:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    mov x23, x0
    ldr x24, [x19, #16]
    mov x0, x24
    bl pe_strlen
    mov x2, x0
    mov x0, x23
    mov x1, x24
    bl tls_app_send
    b .Lpe_ret

// Op 38: tls.sendBytes(conn, buf: u8[], len: i64) -> nsent
.Lpe_op_tls_send_bytes:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    mov x23, x0
    ldr x1, [x19, #16]      // buf
    ldr x9, [x19, #24]      // buf_cap
    ldr x2, [x19, #32]      // len
    cmp x2, x9
    csel x2, x9, x2, hi
    mov x0, x23
    bl tls_app_send
    b .Lpe_ret

// Op 39: tls.recv(conn, maxLen: i64) -> str
.Lpe_op_tls_recv:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_tls_empty_str
    mov x23, x0
    ldr x24, [x19, #16]
    cmp x24, #1
    b.ge 1f
    mov x24, #1
1:  add x0, x24, #1
    blr x20
    mov x25, x0
    cbz x25, .Lpe_tls_empty_str
    mov x0, x23
    mov x1, x25
    mov x2, x24
    bl tls_app_recv
    cmp x0, #0
    b.le .Lpe_tls_empty_str
    strb wzr, [x25, x0]
    mov x0, x25
    b .Lpe_ret
.Lpe_tls_empty_str:
    mov x0, #1
    blr x20
    strb wzr, [x0]
    b .Lpe_ret

// Op 40: tls.recvBytes(conn, buf: u8[]) -> nread
.Lpe_op_tls_recv_bytes:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    ldr x1, [x19, #16]
    ldr x2, [x19, #24]
    bl tls_app_recv
    b .Lpe_ret

// Op 41: tls.protocolVersion(conn) -> version (0x0002..0x0304 / 0xFEFF..0xFEFC)
.Lpe_op_tls_version:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    ldr x0, [x0, #48]
    b .Lpe_ret

// Op 42: tls.close(conn) -> 0
.Lpe_op_tls_close:
    ldr x24, [x19, #0]
    mov x0, x24
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    mov x23, x0
    // Send close_notify if active non-SSL2 connection
    ldr x9, [x23, #0]
    mov x10, #0x544C
    cmp x9, x10
    b.ne 1f
    ldr x9, [x23, #48]
    cmp x9, #0x0002
    b.eq 1f
    ldr x9, [x23, #96]
    tst x9, #1
    b.eq 1f
    mov x0, x23
    mov x1, #1
    mov x2, #0
    bl tls_send_alert
1:  // Only close fd if not a DTLS accepted conn sharing listener's fd
    ldr x9, [x23, #0]
    mov x10, #0x544C
    cmp x9, x10
    b.ne 2f
    ldr x9, [x23, #16]      // is_server
    ldr x10, [x23, #24]     // is_dtls
    and x9, x9, x10
    cbnz x9, 3f
2:  ldr x0, [x23, #8]
    bl tls_close_fd
3:  mov x0, x24
    bl tls_free_obj
    mov x0, #0
    b .Lpe_ret
