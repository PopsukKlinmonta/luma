// compiler/backend/arm64/simd_str_blob.s
// Pure-Assembly ARM64 NEON String SIMD + TypeScript String Ext + O(n) In-Place MSB Radix Sort
// Zero libc, zero syscalls, 100% position-independent (0 relocations).
//
// Dispatch header (fixed 4-instruction jump table at offset 0):
//   +0:  b _luma_a64_simd_indexof   (x0=hay, x1=needle) -> x0=idx or -1
//   +4:  b _luma_a64_str_ext        (x0=op, x1=s, x2=arg1, x3=arg2, x4=alloc_fn) -> x0=res
//   +8:  b _luma_a64_vec_ops        (x0=&vec, x1=arg1, x2=op_and_sz, x3=vgrow_fn, x4=vfree_fn) -> void
.text
.p2align 2
.globl _luma_a64_simd_str_start
_luma_a64_simd_str_start:
    b .Lsimd_indexof
    b .Lstr_ext
    b .Lvec_ops

// ============================================================================
// Helper: .Lstrlen_neon(x0=s) -> x0=len (preserves x1..x7, clobbers x8..x11, v0)
// ============================================================================
.Lstrlen_neon:
    mov x8, x0
.Lsl_align:
    tst x8, #15
    b.eq .Lsl_vec
    ldrb w9, [x8]
    cbz w9, .Lsl_done
    add x8, x8, #1
    b .Lsl_align
.Lsl_vec:
    ldr q0, [x8]
    cmeq v0.16b, v0.16b, #0
    shrn v0.8b, v0.8h, #4
    fmov x9, d0
    cbnz x9, .Lsl_hit
    add x8, x8, #16
    b .Lsl_vec
.Lsl_hit:
    rbit x9, x9
    clz x9, x9
    add x8, x8, x9, lsr #2
.Lsl_done:
    sub x0, x8, x0
    ret

// ============================================================================
// Helper: .Lmemcpy_fast(x0=dst, x1=src, x2=n) (clobbers x0..x3, v0)
// ============================================================================
.Lmemcpy_fast:
    cmp x2, #16
    b.lo .Lmc_8
.Lmc_16:
    ldr q0, [x1], #16
    str q0, [x0], #16
    sub x2, x2, #16
    cmp x2, #16
    b.hs .Lmc_16
.Lmc_8:
    cmp x2, #8
    b.lo .Lmc_1
    ldr x3, [x1], #8
    str x3, [x0], #8
    sub x2, x2, #8
.Lmc_1:
    cbz x2, .Lmc_ret
.Lmc_b:
    ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne .Lmc_b
.Lmc_ret:
    ret

// ============================================================================
// 1. SIMD indexOf(x0=hay, x1=needle) -> x0=idx or -1
//    - nlen==1: 16B NEON cmeq + shrn/rbit/clz (~25 GB/s on Apple Silicon)
//    - nlen>=2: 16B NEON 2-byte (first + last) prefilter + 8B word middle verify
// ============================================================================
.Lsimd_indexof:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x12, x0                     // x12 = hay
    mov x13, x1                     // x13 = needle

    // nlen = strlen(needle)
    mov x0, x13
    bl .Lstrlen_neon
    mov x14, x0                     // x14 = nlen
    cbnz x14, .Lio_nonempty
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret

.Lio_nonempty:
    // hlen = strlen(hay)
    mov x0, x12
    bl .Lstrlen_neon
    mov x15, x0                     // x15 = hlen
    cmp x14, x15
    b.hi .Lio_notfound

    ldrb w2, [x13]                  // w2 = first byte
    dup v1.16b, w2                  // v1 = splat(first)

    cmp x14, #1
    b.ne .Lio_multi

    // --- Fast 1-byte NEON memchr ---
    mov x3, x12                     // cursor
    add x4, x12, x15                // end = hay + hlen
    sub x5, x4, #16
.Lio1_vec:
    cmp x3, x5
    b.hi .Lio1_tail
    ldr q0, [x3]
    cmeq v0.16b, v0.16b, v1.16b
    shrn v0.8b, v0.8h, #4
    fmov x6, d0
    cbnz x6, .Lio1_hit
    add x3, x3, #16
    b .Lio1_vec
.Lio1_hit:
    rbit x6, x6
    clz x6, x6
    add x3, x3, x6, lsr #2
    sub x0, x3, x12
    ldp x29, x30, [sp], #16
    ret
.Lio1_tail:
    cmp x3, x4
    b.hs .Lio_notfound
    ldrb w6, [x3]
    cmp w6, w2
    b.eq .Lio1_found
    add x3, x3, #1
    b .Lio1_tail
.Lio1_found:
    sub x0, x3, x12
    ldp x29, x30, [sp], #16
    ret

    // --- Fast multi-byte NEON 2-byte (first + last) prefilter ---
.Lio_multi:
    sub x7, x14, #1                 // x7 = nlen - 1
    ldrb w3, [x13, x7]              // w3 = last byte
    dup v2.16b, w3                  // v2 = splat(last)

    mov x4, x12                     // p = hay
    sub x5, x15, x14
    add x5, x5, #1
    add x5, x12, x5                 // limit = hay + hlen - nlen + 1
    cmp x5, #16
    b.lo .Lio_scalar
    sub x8, x5, #16                 // vec_limit = limit - 16

.Liom_vec:
    cmp x4, x8
    b.hi .Lio_scalar
    ldr q0, [x4]
    ldr q3, [x4, x7]
    cmeq v0.16b, v0.16b, v1.16b
    cmeq v3.16b, v3.16b, v2.16b
    and v0.16b, v0.16b, v3.16b
    shrn v0.8b, v0.8h, #4
    fmov x6, d0
    cbz x6, .Liom_next

    // Verify each matching nibble in x6
.Liom_cand:
    rbit x9, x6
    clz x9, x9
    lsr x10, x9, #2                 // lane = 0..15
    add x11, x4, x10                // cand = p + lane
    // Compare middle bytes 1 .. nlen-2
    mov x0, #1
.Liom_cmp8:
    add x1, x0, #8
    cmp x1, x7
    b.hi .Liom_cmp1
    ldr x16, [x11, x0]
    ldr x17, [x13, x0]
    cmp x16, x17
    b.ne .Liom_miss
    add x0, x0, #8
    b .Liom_cmp8
.Liom_cmp1:
    cmp x0, x7
    b.hs .Liom_found
    ldrb w16, [x11, x0]
    ldrb w17, [x13, x0]
    cmp w16, w17
    b.ne .Liom_miss
    add x0, x0, #1
    b .Liom_cmp1
.Liom_found:
    sub x0, x11, x12
    ldp x29, x30, [sp], #16
    ret
.Liom_miss:
    // Clear the 4-bit nibble at lane x10 in x6
    lsl x10, x10, #2
    mov x11, #15
    lsl x11, x11, x10
    bic x6, x6, x11
    cbnz x6, .Liom_cand
.Liom_next:
    add x4, x4, #16
    b .Liom_vec

.Lio_scalar:
    cmp x4, x5
    b.hs .Lio_notfound
    ldrb w6, [x4]
    cmp w6, w2
    b.ne .Lios_next
    ldrb w6, [x4, x7]
    cmp w6, w3
    b.ne .Lios_next
    mov x0, #1
.Lios_cmp:
    cmp x0, x7
    b.hs .Lios_found
    ldrb w16, [x4, x0]
    ldrb w17, [x13, x0]
    cmp w16, w17
    b.ne .Lios_next
    add x0, x0, #1
    b .Lios_cmp
.Lios_found:
    sub x0, x4, x12
    ldp x29, x30, [sp], #16
    ret
.Lios_next:
    add x4, x4, #1
    b .Lio_scalar

.Lio_notfound:
    mov x0, #-1
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// 2. TypeScript String Extended Operations
//    _luma_a64_str_ext(x0=op, x1=s, x2=arg1, x3=arg2, x4=alloc_fn) -> x0
//    op: 0=trimStart, 1=trimEnd, 2=repeat, 3=padStart, 4=padEnd,
//        5=lastIndexOf, 6=charAt, 7=charCodeAt
// ============================================================================
.Lstr_ext:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0                     // op
    mov x20, x1                     // s
    mov x21, x2                     // arg1
    mov x22, x3                     // arg2
    mov x23, x4                     // alloc_fn

    mov x0, x20
    bl .Lstrlen_neon
    mov x24, x0                     // x24 = slen

    cmp x19, #0
    b.eq .Lse_trim_start
    cmp x19, #1
    b.eq .Lse_trim_end
    cmp x19, #2
    b.eq .Lse_repeat
    cmp x19, #3
    b.eq .Lse_pad_start
    cmp x19, #4
    b.eq .Lse_pad_end
    cmp x19, #5
    b.eq .Lse_last_indexof
    cmp x19, #6
    b.eq .Lse_char_at
    // op 7: charCodeAt(s, idx)
    cmp x21, #0
    b.lt .Lse_neg1
    cmp x21, x24
    b.ge .Lse_neg1
    ldrb w0, [x20, x21]
    b .Lse_ret
.Lse_neg1:
    mov x0, #-1
    b .Lse_ret

.Lse_char_at:
    cmp x21, #0
    b.lt .Lse_empty_str
    cmp x21, x24
    b.ge .Lse_empty_str
    mov x0, #2
    blr x23
    ldrb w1, [x20, x21]
    strb w1, [x0]
    strb wzr, [x0, #1]
    b .Lse_ret

.Lse_empty_str:
    mov x0, #1
    blr x23
    strb wzr, [x0]
    b .Lse_ret

.Lse_trim_start:
    mov x1, #0
.Lts_loop:
    cmp x1, x24
    b.hs .Lts_copy
    ldrb w2, [x20, x1]
    cmp w2, #32
    b.eq .Lts_adv
    sub w3, w2, #9
    cmp w3, #4
    b.ls .Lts_adv
    b .Lts_copy
.Lts_adv:
    add x1, x1, #1
    b .Lts_loop
.Lts_copy:
    sub x25, x24, x1                // new_len
    add x26, x20, x1                // src
    add x0, x25, #1
    blr x23
    mov x19, x0                     // dst
    mov x1, x26
    mov x2, x25
    bl .Lmemcpy_fast
    strb wzr, [x19, x25]
    mov x0, x19
    b .Lse_ret

.Lse_trim_end:
    mov x25, x24
.Lte_loop:
    cbz x25, .Lte_copy
    sub x1, x25, #1
    ldrb w2, [x20, x1]
    cmp w2, #32
    b.eq .Lte_dec
    sub w3, w2, #9
    cmp w3, #4
    b.ls .Lte_dec
    b .Lte_copy
.Lte_dec:
    mov x25, x1
    b .Lte_loop
.Lte_copy:
    add x0, x25, #1
    blr x23
    mov x19, x0
    mov x1, x20
    mov x2, x25
    bl .Lmemcpy_fast
    strb wzr, [x19, x25]
    mov x0, x19
    b .Lse_ret

.Lse_repeat:
    cmp x21, #0
    b.le .Lse_empty_str
    cbz x24, .Lse_empty_str
    mul x25, x24, x21               // total = slen * n
    add x0, x25, #1
    blr x23
    mov x19, x0                     // dst
    // Copy first chunk
    mov x1, x20
    mov x2, x24
    bl .Lmemcpy_fast
    // O(log n) doubling copy!
    mov x26, x24                    // filled = slen
.Lrep_loop:
    cmp x26, x25
    b.hs .Lrep_done
    sub x2, x25, x26                // rem = total - filled
    cmp x2, x26
    csel x2, x26, x2, hi            // chunk = min(filled, rem)
    add x0, x19, x26
    mov x1, x19
    mov x21, x2
    bl .Lmemcpy_fast
    add x26, x26, x21
    b .Lrep_loop
.Lrep_done:
    strb wzr, [x19, x25]
    mov x0, x19
    b .Lse_ret

.Lse_pad_start:
    cmp x24, x21
    b.ge .Lse_ret_orig
    mov x0, x22
    bl .Lstrlen_neon
    mov x25, x0                     // fill_len
    cbz x25, .Lse_ret_orig
    add x0, x21, #1
    blr x23
    mov x19, x0                     // dst
    sub x26, x21, x24               // pad_bytes = targetLen - slen
    mov x5, #0                      // pos
.Lps_fill:
    cmp x5, x26
    b.hs .Lps_tail
    sub x2, x26, x5
    cmp x2, x25
    csel x2, x25, x2, hi
    add x0, x19, x5
    mov x1, x22
    mov x6, x2
    bl .Lmemcpy_fast
    add x5, x5, x6
    b .Lps_fill
.Lps_tail:
    add x0, x19, x26
    mov x1, x20
    mov x2, x24
    bl .Lmemcpy_fast
    strb wzr, [x19, x21]
    mov x0, x19
    b .Lse_ret

.Lse_pad_end:
    cmp x24, x21
    b.ge .Lse_ret_orig
    mov x0, x22
    bl .Lstrlen_neon
    mov x25, x0                     // fill_len
    cbz x25, .Lse_ret_orig
    add x0, x21, #1
    blr x23
    mov x19, x0                     // dst
    mov x1, x20
    mov x2, x24
    bl .Lmemcpy_fast
    mov x5, x24                     // pos = slen
.Lpe_fill:
    cmp x5, x21
    b.hs .Lpe_done
    sub x2, x21, x5
    cmp x2, x25
    csel x2, x25, x2, hi
    add x0, x19, x5
    mov x1, x22
    mov x6, x2
    bl .Lmemcpy_fast
    add x5, x5, x6
    b .Lpe_fill
.Lpe_done:
    strb wzr, [x19, x21]
    mov x0, x19
    b .Lse_ret

.Lse_ret_orig:
    mov x0, x20
    b .Lse_ret

.Lse_last_indexof:
    mov x0, x21
    bl .Lstrlen_neon
    mov x25, x0                     // nlen
    cbnz x25, .Llio_nonempty
    mov x0, x24                     // empty needle -> slen (JS/TS semantics!)
    b .Lse_ret
.Llio_nonempty:
    cmp x25, x24
    b.hi .Lse_neg1
    sub x1, x24, x25                // i = slen - nlen
    ldrb w2, [x21]                  // first byte
.Llio_loop:
    ldrb w3, [x20, x1]
    cmp w3, w2
    b.ne .Llio_next
    mov x4, #1
.Llio_cmp:
    cmp x4, x25
    b.hs .Llio_hit
    add x5, x1, x4
    ldrb w6, [x20, x5]
    ldrb w7, [x21, x4]
    cmp w6, w7
    b.ne .Llio_next
    add x4, x4, #1
    b .Llio_cmp
.Llio_hit:
    mov x0, x1
    b .Lse_ret
.Llio_next:
    cbz x1, .Lse_neg1
    sub x1, x1, #1
    b .Llio_loop

.Lse_ret:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// 3. Vector Native Operations (O(n) In-Place MSB American Flag Radix Sort, Reverse, Fill)
//    _luma_a64_vec_ops(x0=&vec, x1=arg1, x2=op_and_sz)
//    x2 & 0xFF: 0=sort (arg1: 0=i64, 1=u64, 2=f64), 1=reverse (arg1=elem_sz), 2=fill (arg1=val, x2>>8=elem_sz)
// ============================================================================
.Lvec_ops:
    and x6, x2, #255
    ldr x7, [x0]                    // data_ptr
    ldr x5, [x0, #8]                // len
    cmp x6, #1
    b.eq .Lvo_reverse_pre
    cmp x6, #2
    b.eq .Lvo_fill_pre
    cmp x6, #3
    b.eq .Lvo_sum_pre

    // --- op 0: O(n) Hybrid Radix Sort (v-min fused 11-bit LSD for n>8192, L1 LSD <=8192, insertion <=48) ---
    cmp x5, #1
    b.le .Lvo_done

    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    mov x19, x7                     // data
    mov x20, x5                     // len
    mov x21, x1                     // kind (0=i64, 1=u64, 2=f64)
    mov x23, x3                     // vgrow_fn (0 = none)
    mov x24, x4                     // vfree_fn

    // Fast path for n > 8192 && vgrow_fn != 0 && vfree_fn != 0:
    // Use v-min fused 11+11+11 (<=33b) or 11+11+11+11+11+9 (>33b) LSD Radix Sort!
    cmp x20, #8192
    b.ls .Lvs_inplace_path
    cbz x23, .Lvs_inplace_path
    cbz x24, .Lvs_inplace_path

    // For f64 (kind==2), branchless bijection to sortable u64 first
    cmp x21, #2
    b.ne .Lvs_f11_mm
    mov x6, #0
    mov x7, #0x8000000000000000
.Lvs_f11_pf:
    ldr x8, [x19, x6, lsl #3]
    asr x9, x8, #63
    orr x9, x9, x7
    eor x8, x8, x9
    str x8, [x19, x6, lsl #3]
    add x6, x6, #1
    cmp x6, x20
    b.lo .Lvs_f11_pf

.Lvs_f11_mm:
    // Compute min (x25) and max (x26) in ONE pass (signed for i64, unsigned for u64/f64-mapped)
    ldr x25, [x19]
    mov x26, x25
    mov x9, x19
    add x9, x9, #8
    sub x10, x20, #1
    cbnz x21, .Lvs_mm_u
    // i64 signed min/max (2x unrolled!)
.Lvs_mm_i2:
    cmp x10, #2
    b.lo .Lvs_mm_i1
    ldp x8, x11, [x9], #16
    cmp x8, x25
    csel x25, x8, x25, lt
    cmp x8, x26
    csel x26, x8, x26, gt
    cmp x11, x25
    csel x25, x11, x25, lt
    cmp x11, x26
    csel x26, x11, x26, gt
    sub x10, x10, #2
    b .Lvs_mm_i2
.Lvs_mm_i1:
    cbz x10, .Lvs_f11_go
    ldr x8, [x9]
    cmp x8, x25
    csel x25, x8, x25, lt
    cmp x8, x26
    csel x26, x8, x26, gt
    b .Lvs_f11_go
.Lvs_mm_u:
.Lvs_mm_u2:
    cmp x10, #2
    b.lo .Lvs_mm_u1
    ldp x8, x11, [x9], #16
    cmp x8, x25
    csel x25, x8, x25, lo
    cmp x8, x26
    csel x26, x8, x26, hi
    cmp x11, x25
    csel x25, x11, x25, lo
    cmp x11, x26
    csel x26, x11, x26, hi
    sub x10, x10, #2
    b .Lvs_mm_u2
.Lvs_mm_u1:
    cbz x10, .Lvs_f11_go
    ldr x8, [x9]
    cmp x8, x25
    csel x25, x8, x25, lo
    cmp x8, x26
    csel x26, x8, x26, hi

.Lvs_f11_go:
    sub x26, x26, x25               // span = max - min (unsigned exact for ALL i64/u64!)
    cbz x26, .Lvs_f11_post          // all identical -> done!

    clz x8, x26
    mov x9, #64
    sub x8, x9, x8                  // bit_len = 64 - clz(span) (1..64)

    // L1D-cache-blocked MSB(7/8) + 2-pass L1D LSD(12, 12) for n >= 65536 && 23 <= bit_len <= 32!
    // Single alloc (n + max_bucket_cnt), ONLY ONE 8MB scatter, ZERO 8MB copyback!
    cmp x20, #65536
    b.lo .Lvs_f11_std
    cmp x8, #23
    b.lo .Lvs_f11_std
    cmp x8, #32
    b.hi .Lvs_f11_std
    b .Lvs_msb_l1d

.Lvs_f11_std:
    // Allocate tmp buffer via vgrow_fn(&tmp_vec, n, 8)
    sub sp, sp, #32                 // tmp_vec header at [sp] (24B + 8 pad)
    stp xzr, xzr, [sp]
    str xzr, [sp, #16]
    mov x0, sp
    mov x1, x20
    mov x2, #8
    blr x23
    ldr x22, [sp]                   // x22 = tmp ptr

    // Reserve histogram stack: 3 * 2048 * 4 = 24576 bytes (6 pages = 24KB, fits in L1D!)
    // Actually if span >= 2^33 we use 6 passes (do 2 batches of 3 passes) — SAME 24KB stack!
    mov x8, #6
1:  sub sp, sp, #4096
    str xzr, [sp]
    subs x8, x8, #1
    b.ne 1b

    clz x8, x26
    mov x9, #64
    sub x8, x9, x8                  // bit_len = 64 - clz(span) (1..64)
    cmp x8, #33
    b.hi .Lvs_f11_6pass

    // ---- 1..3-pass Fused 11-bit LSD Radix Sort (bits 0..32, covers ALL i32 ranges!) ----
    // Decide pass count: <=11 -> 1 pass, <=22 -> 2 passes, <=33 -> 3 passes
    mov x16, #3
    cmp x8, #22
    b.hi 2f
    mov x16, #2
    cmp x8, #11
    b.hi 2f
    mov x16, #1
2:  // Zero 24KB (c0[2048] at sp+0, c1[2048] at sp+8192, c2[2048] at sp+16384)
    movi v0.16b, #0
    mov x3, sp
    mov x4, #384                    // 384 * 64B = 24576B
3:  stp q0, q0, [x3], #32
    stp q0, q0, [x3], #32
    subs x4, x4, #1
    b.ne 3b

    // Single fused histogram pass for k = v - min!
    mov x12, sp                     // c0
    add x13, sp, #8192              // c1
    add x14, sp, #16384             // c2
    mov x9, x19
    mov x4, x20
    cmp x16, #3
    b.eq .Lf11_h3
    cmp x16, #2
    b.eq .Lf11_h2
.Lf11_h1:
    ldr x5, [x9], #8
    sub x5, x5, x25
    and x6, x5, #2047
    ldr w7, [x12, x6, lsl #2]
    add w7, w7, #1
    str w7, [x12, x6, lsl #2]
    subs x4, x4, #1
    b.ne .Lf11_h1
    b .Lf11_pref
.Lf11_h2:
    ldr x5, [x9], #8
    sub x5, x5, x25
    and x6, x5, #2047
    ubfx x7, x5, #11, #11
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    subs x4, x4, #1
    b.ne .Lf11_h2
    b .Lf11_pref
    // x16 holds the number of passes across the entire histogram loop.
.Lf11_h3:
    cmp x4, #4
    b.lo .Lf11_h3_2
    ldp x5, x11, [x9], #16
    ldp x15, x17, [x9], #16
    sub x5, x5, x25
    sub x11, x11, x25
    sub x15, x15, x25
    sub x17, x17, x25
    and x6, x5, #2047
    ubfx x7, x5, #11, #11
    ubfx x10, x5, #22, #11
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    ldr w8, [x14, x10, lsl #2]
    add w8, w8, #1
    str w8, [x14, x10, lsl #2]
    and x6, x11, #2047
    ubfx x7, x11, #11, #11
    ubfx x10, x11, #22, #11
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    ldr w8, [x14, x10, lsl #2]
    add w8, w8, #1
    str w8, [x14, x10, lsl #2]
    and x6, x15, #2047
    ubfx x7, x15, #11, #11
    ubfx x10, x15, #22, #11
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    ldr w8, [x14, x10, lsl #2]
    add w8, w8, #1
    str w8, [x14, x10, lsl #2]
    and x6, x17, #2047
    ubfx x7, x17, #11, #11
    ubfx x10, x17, #22, #11
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    ldr w8, [x14, x10, lsl #2]
    add w8, w8, #1
    str w8, [x14, x10, lsl #2]
    sub x4, x4, #4
    b .Lf11_h3
.Lf11_h3_2:
    cmp x4, #2
    b.lo .Lf11_h3t
    ldp x5, x11, [x9], #16
    sub x5, x5, x25
    sub x11, x11, x25
    and x6, x5, #2047
    ubfx x7, x5, #11, #11
    ubfx x10, x5, #22, #11
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    ldr w8, [x14, x10, lsl #2]
    add w8, w8, #1
    str w8, [x14, x10, lsl #2]
    and x6, x11, #2047
    ubfx x7, x11, #11, #11
    ubfx x10, x11, #22, #11
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    ldr w8, [x14, x10, lsl #2]
    add w8, w8, #1
    str w8, [x14, x10, lsl #2]
    sub x4, x4, #2
    b .Lf11_h3_2
.Lf11_h3t:
    cbz x4, .Lf11_pref
    ldr x5, [x9]
    sub x5, x5, x25
    and x6, x5, #2047
    ubfx x7, x5, #11, #11
    ubfx x10, x5, #22, #11
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    ldr w8, [x14, x10, lsl #2]
    add w8, w8, #1
    str w8, [x14, x10, lsl #2]

.Lf11_pref:
    mov w4, #0
    mov w5, #0
    mov w6, #0
    mov x7, #0
.Lf11_pl:
    ldr w8, [x12, x7, lsl #2]
    str w4, [x12, x7, lsl #2]
    add w4, w4, w8
    ldr w9, [x13, x7, lsl #2]
    str w5, [x13, x7, lsl #2]
    add w5, w5, w9
    ldr w10, [x14, x7, lsl #2]
    str w6, [x14, x7, lsl #2]
    add w6, w6, w10
    add x7, x7, #1
    cmp x7, #2048
    b.lo .Lf11_pl

    // Pass 0: arr -> tmp (bits 0..10, 4x unrolled!)
    mov x9, x19
    mov x4, x20
.Lf11_s0:
    cmp x4, #4
    b.lo .Lf11_s0_2
    ldp x5, x11, [x9], #16
    ldp x15, x17, [x9], #16
    sub x6, x5, x25
    and x6, x6, #2047
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x5, [x22, x7, lsl #3]
    sub x6, x11, x25
    and x6, x6, #2047
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x11, [x22, x7, lsl #3]
    sub x6, x15, x25
    and x6, x6, #2047
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x15, [x22, x7, lsl #3]
    sub x6, x17, x25
    and x6, x6, #2047
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x17, [x22, x7, lsl #3]
    sub x4, x4, #4
    b .Lf11_s0
.Lf11_s0_2:
    cmp x4, #2
    b.lo .Lf11_s0t
    ldp x5, x11, [x9], #16
    sub x6, x5, x25
    and x6, x6, #2047
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x5, [x22, x7, lsl #3]
    sub x6, x11, x25
    and x6, x6, #2047
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x11, [x22, x7, lsl #3]
    sub x4, x4, #2
    b .Lf11_s0_2
.Lf11_s0t:
    cbz x4, .Lf11_p0d
    ldr x5, [x9]
    sub x6, x5, x25
    and x6, x6, #2047
    ldr w7, [x12, x6, lsl #2]
    str x5, [x22, x7, lsl #3]
.Lf11_p0d:
    cmp x16, #1
    b.eq .Lf11_cb

    // Pass 1: tmp -> arr (bits 11..21, 4x unrolled!)
    mov x9, x22
    mov x4, x20
.Lf11_s1:
    cmp x4, #4
    b.lo .Lf11_s1_2
    ldp x5, x11, [x9], #16
    ldp x15, x17, [x9], #16
    sub x6, x5, x25
    ubfx x6, x6, #11, #11
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x5, [x19, x7, lsl #3]
    sub x6, x11, x25
    ubfx x6, x6, #11, #11
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x11, [x19, x7, lsl #3]
    sub x6, x15, x25
    ubfx x6, x6, #11, #11
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x15, [x19, x7, lsl #3]
    sub x6, x17, x25
    ubfx x6, x6, #11, #11
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x17, [x19, x7, lsl #3]
    sub x4, x4, #4
    b .Lf11_s1
.Lf11_s1_2:
    cmp x4, #2
    b.lo .Lf11_s1t
    ldp x5, x11, [x9], #16
    sub x6, x5, x25
    ubfx x6, x6, #11, #11
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x5, [x19, x7, lsl #3]
    sub x6, x11, x25
    ubfx x6, x6, #11, #11
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x11, [x19, x7, lsl #3]
    sub x4, x4, #2
    b .Lf11_s1_2
.Lf11_s1t:
    cbz x4, .Lf11_p1d
    ldr x5, [x9]
    sub x6, x5, x25
    ubfx x6, x6, #11, #11
    ldr w7, [x13, x6, lsl #2]
    str x5, [x19, x7, lsl #3]
.Lf11_p1d:
    cmp x16, #2
    b.eq .Lf11_free

    // Pass 2: arr -> tmp (bits 22..32, 4x unrolled!)
    mov x9, x19
    mov x4, x20
.Lf11_s2:
    cmp x4, #4
    b.lo .Lf11_s2_2
    ldp x5, x11, [x9], #16
    ldp x15, x17, [x9], #16
    sub x6, x5, x25
    ubfx x6, x6, #22, #11
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x5, [x22, x7, lsl #3]
    sub x6, x11, x25
    ubfx x6, x6, #22, #11
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x11, [x22, x7, lsl #3]
    sub x6, x15, x25
    ubfx x6, x6, #22, #11
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x15, [x22, x7, lsl #3]
    sub x6, x17, x25
    ubfx x6, x6, #22, #11
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x17, [x22, x7, lsl #3]
    sub x4, x4, #4
    b .Lf11_s2
.Lf11_s2_2:
    cmp x4, #2
    b.lo .Lf11_s2t
    ldp x5, x11, [x9], #16
    sub x6, x5, x25
    ubfx x6, x6, #22, #11
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x5, [x22, x7, lsl #3]
    sub x6, x11, x25
    ubfx x6, x6, #22, #11
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x11, [x22, x7, lsl #3]
    sub x4, x4, #2
    b .Lf11_s2_2
.Lf11_s2t:
    cbz x4, .Lf11_cb
    ldr x5, [x9]
    sub x6, x5, x25
    ubfx x6, x6, #22, #11
    ldr w7, [x14, x6, lsl #2]
    str x5, [x22, x7, lsl #3]

.Lf11_cb:
    // 128B NEON copyback tmp -> arr with prefetch!
    mov x8, x19
    mov x9, x22
    mov x10, x20
.Lf11_cbv128:
    cmp x10, #16
    b.lo .Lf11_cbv
    prfm pldl1keep, [x9, #512]
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    ldp q4, q5, [x9, #64]
    ldp q6, q7, [x9, #96]
    stp q0, q1, [x8]
    stp q2, q3, [x8, #32]
    stp q4, q5, [x8, #64]
    stp q6, q7, [x8, #96]
    add x9, x9, #128
    add x8, x8, #128
    sub x10, x10, #16
    b .Lf11_cbv128
.Lf11_cbv:
    cmp x10, #8
    b.lo .Lf11_cbs
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    stp q0, q1, [x8]
    stp q2, q3, [x8, #32]
    add x9, x9, #64
    add x8, x8, #64
    sub x10, x10, #8
    b .Lf11_cbv
.Lf11_cbs:
    cbz x10, .Lf11_free
    ldr x11, [x9], #8
    str x11, [x8], #8
    sub x10, x10, #1
    b .Lf11_cbs

.Lvs_f11_6pass:
    // Full 64-bit: 2 batches of 3x11-bit passes (0,11,22 then 33,44,55) = 6 even passes, ZERO copyback!
    mov x15, #0                     // base_shift (0 then 33)
.Lf11_6b:
    movi v0.16b, #0
    mov x3, sp
    mov x4, #384
4:  stp q0, q0, [x3], #32
    stp q0, q0, [x3], #32
    subs x4, x4, #1
    b.ne 4b
    mov x12, sp
    add x13, sp, #8192
    add x14, sp, #16384
    mov x9, x19
    mov x4, x20
.Lf11_6h:
    ldr x5, [x9], #8
    sub x5, x5, x25
    lsr x5, x5, x15
    and x6, x5, #2047
    ubfx x7, x5, #11, #11
    ubfx x10, x5, #22, #11
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    ldr w8, [x14, x10, lsl #2]
    add w8, w8, #1
    str w8, [x14, x10, lsl #2]
    subs x4, x4, #1
    b.ne .Lf11_6h
    mov w4, #0
    mov w5, #0
    mov w6, #0
    mov x7, #0
.Lf11_6p:
    ldr w8, [x12, x7, lsl #2]
    str w4, [x12, x7, lsl #2]
    add w4, w4, w8
    ldr w9, [x13, x7, lsl #2]
    str w5, [x13, x7, lsl #2]
    add w5, w5, w9
    ldr w10, [x14, x7, lsl #2]
    str w6, [x14, x7, lsl #2]
    add w6, w6, w10
    add x7, x7, #1
    cmp x7, #2048
    b.lo .Lf11_6p
    // Check direction: batch 0 (x15==0): arr->tmp->arr->tmp; batch 1 (x15==33): tmp->arr->tmp->arr
    cbnz x15, .Lf11_6b1
    mov x9, x19
    mov x4, x20
5:  ldr x5, [x9], #8
    sub x6, x5, x25
    and x6, x6, #2047
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x5, [x22, x7, lsl #3]
    subs x4, x4, #1
    b.ne 5b
    mov x9, x22
    mov x4, x20
6:  ldr x5, [x9], #8
    sub x6, x5, x25
    ubfx x6, x6, #11, #11
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x5, [x19, x7, lsl #3]
    subs x4, x4, #1
    b.ne 6b
    mov x9, x19
    mov x4, x20
7:  ldr x5, [x9], #8
    sub x6, x5, x25
    ubfx x6, x6, #22, #11
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x5, [x22, x7, lsl #3]
    subs x4, x4, #1
    b.ne 7b
    mov x15, #33
    b .Lf11_6b
.Lf11_6b1:
    mov x9, x22
    mov x4, x20
8:  ldr x5, [x9], #8
    sub x6, x5, x25
    lsr x6, x6, #33
    and x6, x6, #2047
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x5, [x19, x7, lsl #3]
    subs x4, x4, #1
    b.ne 8b
    mov x9, x19
    mov x4, x20
9:  ldr x5, [x9], #8
    sub x6, x5, x25
    lsr x6, x6, #44
    and x6, x6, #2047
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x5, [x22, x7, lsl #3]
    subs x4, x4, #1
    b.ne 9b
    mov x9, x22
    mov x4, x20
10: ldr x5, [x9], #8
    sub x6, x5, x25
    lsr x6, x6, #55
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x5, [x19, x7, lsl #3]
    subs x4, x4, #1
    b.ne 10b

.Lf11_free:
    add sp, sp, #24576
    mov x0, sp
    blr x24                         // vfree_fn(&tmp_vec)
    add sp, sp, #32

.Lvs_f11_post:
    cmp x21, #2
    b.ne .Lvs_ret
    mov x6, #0
    mov x7, #0x8000000000000000
.Lvs_f11_pof:
    ldr x8, [x19, x6, lsl #3]
    asr x9, x8, #63
    mvn x9, x9
    orr x9, x9, x7
    eor x8, x8, x9
    str x8, [x19, x6, lsl #3]
    add x6, x6, #1
    cmp x6, x20
    b.lo .Lvs_f11_pof
    b .Lvs_ret

// ---- L1D-Cache-Blocked MSB(7/8) + 2-Pass L1D LSD(12, 12) for 23 <= bit_len <= 32 ----
// Top shift = 24 -> nb = 128 (<=31b) or 256 (32b).
// Single vgrow(n + max_bucket_cnt): tmp = buf[0..n), lbuf = buf[n..n+max_cnt).
// Stack layout (36864 bytes = 9 pages):
//   sp + 0:     c0[4096] (16384B)
//   sp + 16384: c1[4096] (16384B)
//   sp + 32768: cnt[256] (1024B)
//   sp + 33792: off[256] (1024B)
//   sp + 34816: cur[256] (1024B)
//   sp + 35840: tmp_vec header (32B) + saved x27/x28 (16B) + nb (8B)
.Lvs_msb_l1d:
    // x8 = bit_len (23..32); compute nb = 128 if <=31 else 256
    mov x15, #128
    cmp x8, #31
    b.ls 1f
    mov x15, #256
1:  // Touch & reserve 9 pages = 36864 bytes safely
    mov x8, #9
2:  sub sp, sp, #4096
    str xzr, [sp]
    subs x8, x8, #1
    b.ne 2b
    add x16, sp, #32768
    add x16, x16, #3072
    stp x27, x28, [x16, #32]
    str x15, [x16, #48]             // nb (128 or 256)
    mov x27, x15                    // x27 = nb

    // Zero cnt[256] (1024B at sp + 32768)
    movi v0.16b, #0
    add x3, sp, #32768
    mov x4, #16
3:  stp q0, q0, [x3], #32
    stp q0, q0, [x3], #32
    subs x4, x4, #1
    b.ne 3b

    // Pass 0a: 4x unrolled top-bucket histogram (bits 24..31)
    add x12, sp, #32768             // cnt
    mov x9, x19
    mov x4, x20
.Lml_h0:
    cmp x4, #4
    b.lo .Lml_h0s
    ldp x5, x11, [x9], #16
    ldp x15, x17, [x9], #16
    sub x5, x5, x25
    sub x11, x11, x25
    sub x15, x15, x25
    sub x17, x17, x25
    lsr x6, x5, #24
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    lsr x6, x11, #24
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    lsr x6, x15, #24
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    lsr x6, x17, #24
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    sub x4, x4, #4
    b .Lml_h0
.Lml_h0s:
    cbz x4, .Lml_p0
    ldr x5, [x9], #8
    sub x5, x5, x25
    lsr x6, x5, #24
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    sub x4, x4, #1
    b .Lml_h0s

.Lml_p0:
    // Prefix sum cnt -> off & cur, and track max_cnt (x10)
    add x13, x12, #1024             // off
    add x14, x12, #2048             // cur
    mov w4, #0                      // sum
    mov x10, #0                     // max_cnt
    mov x7, #0
.Lml_p0l:
    ldr w8, [x12, x7, lsl #2]
    str w4, [x13, x7, lsl #2]
    str w4, [x14, x7, lsl #2]
    add w4, w4, w8
    cmp x8, x10
    csel x10, x8, x10, hi
    add x7, x7, #1
    cmp x7, x27
    b.lo .Lml_p0l

    // Single allocation: tmp_vec of (n + max_cnt) * 8 bytes!
    add x16, sp, #32768
    add x16, x16, #3072
    stp xzr, xzr, [x16]
    str xzr, [x16, #16]
    mov x0, x16
    add x1, x20, x10
    mov x2, #8
    blr x23
    add x16, sp, #32768
    add x16, x16, #3072
    ldr x22, [x16]                  // x22 = tmp ptr
    add x28, x22, x20, lsl #3       // x28 = lbuf ptr (buf + n*8)!

    // Pass 0b: 4x unrolled single global scatter arr -> tmp (only 128/256 write streams!)
    add x14, sp, #32768
    add x14, x14, #2048             // cur
    mov x9, x19
    mov x4, x20
.Lml_s0:
    cmp x4, #4
    b.lo .Lml_s0s
    ldp x5, x11, [x9], #16
    ldp x15, x17, [x9], #16
    sub x6, x5, x25
    lsr x6, x6, #24
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x5, [x22, x7, lsl #3]
    sub x6, x11, x25
    lsr x6, x6, #24
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x11, [x22, x7, lsl #3]
    sub x6, x15, x25
    lsr x6, x6, #24
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x15, [x22, x7, lsl #3]
    sub x6, x17, x25
    lsr x6, x6, #24
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x17, [x22, x7, lsl #3]
    sub x4, x4, #4
    b .Lml_s0
.Lml_s0s:
    cbz x4, .Lml_bk_init
    ldr x5, [x9], #8
    sub x6, x5, x25
    lsr x6, x6, #24
    ldr w7, [x14, x6, lsl #2]
    add w8, w7, #1
    str w8, [x14, x6, lsl #2]
    str x5, [x22, x7, lsl #3]
    sub x4, x4, #1
    b .Lml_s0s

    // Per-bucket L1D-resident 2-pass LSD(12, 12): tmp[off..off+m) -> lbuf -> arr[off..off+m)
.Lml_bk_init:
    mov x12, sp                     // c0[4096]
    add x13, sp, #16384             // c1[4096]
    mov x0, #0                      // b = 0..nb-1
.Lml_bk_loop:
    cmp x0, x27
    b.hs .Lml_done
    add x1, sp, #32768              // cnt
    ldr w2, [x1, x0, lsl #2]        // m = cnt[b]
    cbz x2, .Lml_bk_next
    add x1, x1, #1024               // off
    ldr w3, [x1, x0, lsl #2]        // base_off
    add x14, x22, x3, lsl #3        // src = tmp + off[b]
    add x16, x19, x3, lsl #3        // dst = arr + off[b]
    cmp x2, #1
    b.ne .Lml_bk_sort
    ldr x5, [x14]
    str x5, [x16]
    b .Lml_bk_next

.Lml_bk_sort:
    // Zero c0[4096] + c1[4096] (32KB in L1D!)
    movi v0.16b, #0
    mov x3, x12
    mov x4, #512                    // 512 * 64B = 32768B
4:  stp q0, q0, [x3], #32
    stp q0, q0, [x3], #32
    subs x4, x4, #1
    b.ne 4b

    // Fused 2x12-bit histogram on src (4x unrolled!)
    mov x9, x14
    mov x4, x2
.Lml_bh:
    cmp x4, #4
    b.lo .Lml_bhs
    ldp x5, x11, [x9], #16
    ldp x15, x17, [x9], #16
    sub x5, x5, x25
    sub x11, x11, x25
    sub x15, x15, x25
    sub x17, x17, x25
    and x6, x5, #4095
    ubfx x7, x5, #12, #12
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    and x6, x11, #4095
    ubfx x7, x11, #12, #12
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    and x6, x15, #4095
    ubfx x7, x15, #12, #12
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    and x6, x17, #4095
    ubfx x7, x17, #12, #12
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    sub x4, x4, #4
    b .Lml_bh
.Lml_bhs:
    cbz x4, .Lml_bp
    ldr x5, [x9], #8
    sub x5, x5, x25
    and x6, x5, #4095
    ubfx x7, x5, #12, #12
    ldr w8, [x12, x6, lsl #2]
    add w8, w8, #1
    str w8, [x12, x6, lsl #2]
    ldr w8, [x13, x7, lsl #2]
    add w8, w8, #1
    str w8, [x13, x7, lsl #2]
    sub x4, x4, #1
    b .Lml_bhs

.Lml_bp:
    mov w4, #0
    mov w5, #0
    mov x7, #0
.Lml_bpl:
    ldr w8, [x12, x7, lsl #2]
    str w4, [x12, x7, lsl #2]
    add w4, w4, w8
    ldr w9, [x13, x7, lsl #2]
    str w5, [x13, x7, lsl #2]
    add w5, w5, w9
    add x7, x7, #1
    cmp x7, #4096
    b.lo .Lml_bpl

    // L1D Pass 1: src -> lbuf (bits 0..11, 4x unrolled!)
    mov x9, x14
    mov x4, x2
.Lml_bs1:
    cmp x4, #4
    b.lo .Lml_bs1s
    ldp x5, x11, [x9], #16
    ldp x15, x17, [x9], #16
    sub x6, x5, x25
    and x6, x6, #4095
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x5, [x28, x7, lsl #3]
    sub x6, x11, x25
    and x6, x6, #4095
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x11, [x28, x7, lsl #3]
    sub x6, x15, x25
    and x6, x6, #4095
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x15, [x28, x7, lsl #3]
    sub x6, x17, x25
    and x6, x6, #4095
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x17, [x28, x7, lsl #3]
    sub x4, x4, #4
    b .Lml_bs1
.Lml_bs1s:
    cbz x4, .Lml_bs2_init
    ldr x5, [x9], #8
    sub x6, x5, x25
    and x6, x6, #4095
    ldr w7, [x12, x6, lsl #2]
    add w8, w7, #1
    str w8, [x12, x6, lsl #2]
    str x5, [x28, x7, lsl #3]
    sub x4, x4, #1
    b .Lml_bs1s

.Lml_bs2_init:
    // L1D Pass 2: lbuf -> dst (bits 12..23, 4x unrolled! Lands directly in arr!)
    mov x9, x28
    mov x4, x2
.Lml_bs2:
    cmp x4, #4
    b.lo .Lml_bs2s
    ldp x5, x11, [x9], #16
    ldp x15, x17, [x9], #16
    sub x6, x5, x25
    ubfx x6, x6, #12, #12
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x5, [x16, x7, lsl #3]
    sub x6, x11, x25
    ubfx x6, x6, #12, #12
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x11, [x16, x7, lsl #3]
    sub x6, x15, x25
    ubfx x6, x6, #12, #12
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x15, [x16, x7, lsl #3]
    sub x6, x17, x25
    ubfx x6, x6, #12, #12
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x17, [x16, x7, lsl #3]
    sub x4, x4, #4
    b .Lml_bs2
.Lml_bs2s:
    cbz x4, .Lml_bk_next
    ldr x5, [x9], #8
    sub x6, x5, x25
    ubfx x6, x6, #12, #12
    ldr w7, [x13, x6, lsl #2]
    add w8, w7, #1
    str w8, [x13, x6, lsl #2]
    str x5, [x16, x7, lsl #3]
    sub x4, x4, #1
    b .Lml_bs2s

.Lml_bk_next:
    add x0, x0, #1
    b .Lml_bk_loop

.Lml_done:
    add x0, sp, #32768
    add x0, x0, #3072
    blr x24                         // vfree_fn(&tmp_vec)
    add x16, sp, #32768
    add x16, x16, #3072
    ldp x27, x28, [x16, #32]
    add sp, sp, #36864
    b .Lvs_f11_post

.Lvs_inplace_path:

    // Pre-transform keys to unsigned ascending order AND compute diff_mask (x22) in ONE NEON pass!
    mov x22, #0
    cmp x21, #1
    b.eq .Lvs_diff_u64
    mov x7, #0x8000000000000000
    cmp x21, #0
    b.ne .Lvs_pre_f64
    // i64: 16B NEON sign-bit flip + diff_mask accumulation
    ldr x8, [x19]
    eor x8, x8, x7                  // first_transformed
    dup v2.2d, x7                   // sign_mask
    dup v3.2d, x8                   // first_vec
    movi v4.16b, #0                 // diff_vec
    mov x9, x19
    mov x10, x20
.Lvs_pi_v:
    cmp x10, #4
    b.lo .Lvs_pi_t
    ldp q0, q1, [x9]
    eor v0.16b, v0.16b, v2.16b
    eor v1.16b, v1.16b, v2.16b
    stp q0, q1, [x9], #32
    eor v5.16b, v0.16b, v3.16b
    eor v6.16b, v1.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
    orr v4.16b, v4.16b, v6.16b
    sub x10, x10, #4
    b .Lvs_pi_v
.Lvs_pi_t:
    umov x11, v4.d[0]
    umov x12, v4.d[1]
    orr x22, x11, x12
.Lvs_pi_s:
    cbz x10, .Lvs_go
    ldr x11, [x9]
    eor x11, x11, x7
    str x11, [x9], #8
    eor x12, x11, x8
    orr x22, x22, x12
    sub x10, x10, #1
    b .Lvs_pi_s

.Lvs_diff_u64:
    ldr x8, [x19]
    dup v3.2d, x8
    movi v4.16b, #0
    mov x9, x19
    mov x10, x20
.Lvs_du_v:
    cmp x10, #4
    b.lo .Lvs_du_t
    ldp q0, q1, [x9], #32
    eor v5.16b, v0.16b, v3.16b
    eor v6.16b, v1.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
    orr v4.16b, v4.16b, v6.16b
    sub x10, x10, #4
    b .Lvs_du_v
.Lvs_du_t:
    umov x11, v4.d[0]
    umov x12, v4.d[1]
    orr x22, x11, x12
.Lvs_du_s:
    cbz x10, .Lvs_go
    ldr x11, [x9], #8
    eor x12, x11, x8
    orr x22, x22, x12
    sub x10, x10, #1
    b .Lvs_du_s

.Lvs_pre_f64:
    mov x6, #0
    ldr x8, [x19]
    asr x9, x8, #63
    orr x9, x9, x7
    eor x12, x8, x9                 // first_transformed
.Lvs_pf_l:
    ldr x8, [x19, x6, lsl #3]
    asr x9, x8, #63
    orr x9, x9, x7
    eor x8, x8, x9
    str x8, [x19, x6, lsl #3]
    eor x10, x8, x12
    orr x22, x22, x10
    add x6, x6, #1
    cmp x6, x20
    b.lo .Lvs_pf_l

.Lvs_go:
    cbz x22, .Lvs_post              // all elements identical!
    clz x8, x22
    mov x9, #63
    sub x8, x9, x8                  // highest differing bit 0..63
    and x2, x8, #56                 // start directly at highest active byte
    mov x0, x19
    mov x1, x20
    mov x3, x22                     // x3 = global diff_mask (skip all constant bytes at EVERY level!)
    bl .Lmsb_radix

.Lvs_post:
    // Post-transform keys back (16B NEON for i64!)
    cmp x21, #1
    b.eq .Lvs_ret
    mov x7, #0x8000000000000000
    cmp x21, #0
    b.ne .Lvs_post_f64
    dup v2.2d, x7
    mov x9, x19
    mov x10, x20
.Lvs_po_v:
    cmp x10, #4
    b.lo .Lvs_po_s
    ldp q0, q1, [x9]
    eor v0.16b, v0.16b, v2.16b
    eor v1.16b, v1.16b, v2.16b
    stp q0, q1, [x9], #32
    sub x10, x10, #4
    b .Lvs_po_v
.Lvs_po_s:
    cbz x10, .Lvs_ret
    ldr x8, [x9]
    eor x8, x8, x7
    str x8, [x9], #8
    sub x10, x10, #1
    b .Lvs_po_s
.Lvs_post_f64:
    mov x6, #0
.Lvs_pof_l:
    ldr x8, [x19, x6, lsl #3]
    asr x9, x8, #63
    mvn x9, x9
    orr x9, x9, x7
    eor x8, x8, x9
    str x8, [x19, x6, lsl #3]
    add x6, x6, #1
    cmp x6, x20
    b.lo .Lvs_pof_l

.Lvs_ret:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Llsd_l1_24(x0=arr, x1=n) — Fused 2-pass 12-bit+12-bit L1-cached LSD Radix Sort for 24-bit buckets (n <= 8192)!
// Zero copy-back (2 even passes), single fused histogram pass, 100% branchless scatter inside 128KB L1D!
// Stack: 98304 bytes ([sp+0..16383]=h0[4096], [sp+16384..32767]=h1[4096], [sp+32768..98303]=tmp[8192])
.Llsd_l1_24:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x8, #24
1:  sub sp, sp, #4096
    str xzr, [sp]
    subs x8, x8, #1
    b.ne 1b

    mov x19, x0                     // arr
    mov x20, x1                     // n
    mov x21, sp                     // h0[4096]
    add x22, sp, #16384             // h1[4096]

    // Zero h0 + h1 (32768B = 512 * 64B NEON stores)
    movi v0.16b, #0
    mov x3, x21
    mov x4, #512
.L24_z:
    stp q0, q0, [x3], #32
    stp q0, q0, [x3], #32
    subs x4, x4, #1
    b.ne .L24_z

    // Single fused histogram pass for BOTH 12-bit digits (bits 0..11 and bits 12..23)!
    mov x9, x19
    mov x4, x20
.L24_h:
    ldr x5, [x9], #8
    and x6, x5, #4095
    ubfx x7, x5, #12, #12
    ldr w8, [x21, x6, lsl #2]
    add w8, w8, #1
    str w8, [x21, x6, lsl #2]
    ldr w10, [x22, x7, lsl #2]
    add w10, w10, #1
    str w10, [x22, x7, lsl #2]
    subs x4, x4, #1
    b.ne .L24_h

    // Fused prefix sum for h0 and h1 simultaneously!
    mov w4, #0                      // sum0
    mov w5, #0                      // sum1
    mov x6, #0
.L24_p:
    ldr w7, [x21, x6, lsl #2]
    ldr w8, [x22, x6, lsl #2]
    str w4, [x21, x6, lsl #2]
    str w5, [x22, x6, lsl #2]
    add w4, w4, w7
    add w5, w5, w8
    add x6, x6, #1
    cmp x6, #4096
    b.lo .L24_p

    // Pass 1: 2x-unrolled branchless scatter arr -> tmp by bits 0..11
    add x3, sp, #32768              // tmp
    mov x9, x19
    mov x4, x20
.L24_s1:
    cmp x4, #2
    b.lo .L24_s1_t
    ldp x5, x11, [x9], #16
    and x6, x5, #4095
    and x12, x11, #4095
    ldr w7, [x21, x6, lsl #2]
    add w8, w7, #1
    str w8, [x21, x6, lsl #2]
    str x5, [x3, x7, lsl #3]
    ldr w13, [x21, x12, lsl #2]
    add w14, w13, #1
    str w14, [x21, x12, lsl #2]
    str x11, [x3, x13, lsl #3]
    sub x4, x4, #2
    b .L24_s1
.L24_s1_t:
    cbz x4, .L24_s2_i
    ldr x5, [x9]
    and x6, x5, #4095
    ldr w7, [x21, x6, lsl #2]
    add w8, w7, #1
    str w8, [x21, x6, lsl #2]
    str x5, [x3, x7, lsl #3]

    // Pass 2: 2x-unrolled branchless scatter tmp -> arr by bits 12..23 (ZERO copy-back!)
.L24_s2_i:
    mov x9, x3
    mov x4, x20
.L24_s2:
    cmp x4, #2
    b.lo .L24_s2_t
    ldp x5, x11, [x9], #16
    ubfx x6, x5, #12, #12
    ubfx x12, x11, #12, #12
    ldr w7, [x22, x6, lsl #2]
    add w8, w7, #1
    str w8, [x22, x6, lsl #2]
    str x5, [x19, x7, lsl #3]
    ldr w13, [x22, x12, lsl #2]
    add w14, w13, #1
    str w14, [x22, x12, lsl #2]
    str x11, [x19, x13, lsl #3]
    sub x4, x4, #2
    b .L24_s2
.L24_s2_t:
    cbz x4, .L24_done
    ldr x5, [x9]
    ubfx x6, x5, #12, #12
    ldr w7, [x22, x6, lsl #2]
    add w8, w7, #1
    str w8, [x22, x6, lsl #2]
    str x5, [x19, x7, lsl #3]
.L24_done:

    add sp, sp, #32768
    add sp, sp, #32768
    add sp, sp, #32768
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Llsd_l1(x0=arr, x1=n, x2=max_shift) — L1-cache-resident branchless LSD Radix Sort for 49 <= n <= 8192!
.Llsd_l1:
    cmp x2, #16
    b.eq .Llsd_l1_24
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    // Probe stack in 4KB steps (16 * 4096 = 65536 + 1024 = 66560 bytes -> 8192 u64 tmp in 128KB L1D!)
    mov x8, #16
1:  sub sp, sp, #4096
    str xzr, [sp]
    subs x8, x8, #1
    b.ne 1b
    sub sp, sp, #1024
    str xzr, [sp]

    mov x19, x0                     // arr
    mov x20, x1                     // n
    mov x21, x2                     // max_shift

    // Compute diff_mask of arr[0..n-1] to skip any constant bytes
    ldr x8, [x19]
    mov x22, #0                     // diff
    mov x9, #1
.Llsd_df:
    cmp x9, x20
    b.hs .Llsd_df_d
    ldr x10, [x19, x9, lsl #3]
    eor x10, x10, x8
    orr x22, x22, x10
    add x9, x9, #1
    b .Llsd_df
.Llsd_df_d:
    cbz x22, .Llsd_done

    mov x23, x19                    // src = arr
    add x24, sp, #1024              // dst = tmp
    mov x14, #0                     // sh = 0
.Llsd_pass:
    cmp x14, x21
    b.gt .Llsd_copyback
    lsr x8, x22, x14
    tst x8, #255
    b.eq .Llsd_next_sh

    // Zero cnt[256] (1024B = 32 * stp q0, q0)
    movi v0.16b, #0
    mov x3, sp
    mov x4, #32
.Llsd_z:
    stp q0, q0, [x3], #32
    subs x4, x4, #1
    b.ne .Llsd_z

    // Histogram pass (2x unrolled with post-index ldp!)
    mov x3, sp
    mov x9, x23
    mov x4, x20
.Llsd_h2:
    cmp x4, #2
    b.lo .Llsd_h1
    ldp x5, x6, [x9], #16
    lsr x5, x5, x14
    and x5, x5, #255
    lsr x6, x6, x14
    and x6, x6, #255
    ldr w7, [x3, x5, lsl #2]
    add w7, w7, #1
    str w7, [x3, x5, lsl #2]
    ldr w8, [x3, x6, lsl #2]
    add w8, w8, #1
    str w8, [x3, x6, lsl #2]
    sub x4, x4, #2
    b .Llsd_h2
.Llsd_h1:
    cbz x4, .Llsd_pref
    ldr x5, [x9]
    lsr x5, x5, x14
    and x5, x5, #255
    ldr w7, [x3, x5, lsl #2]
    add w7, w7, #1
    str w7, [x3, x5, lsl #2]

    // Prefix sum in-place: cnt[b] -> starting offset
.Llsd_pref:
    mov w4, #0                      // sum = 0
    mov x5, #0
.Llsd_pl:
    ldr w6, [x3, x5, lsl #2]
    str w4, [x3, x5, lsl #2]
    add w4, w4, w6
    add x5, x5, #1
    cmp x5, #256
    b.lo .Llsd_pl

    // Branchless sequential scatter: src[0..n-1] -> dst[cnt[byte]++]
    mov x4, #0
.Llsd_sc:
    cmp x4, x20
    b.hs .Llsd_swap
    ldr x5, [x23, x4, lsl #3]
    lsr x6, x5, x14
    and x6, x6, #255
    ldr w7, [x3, x6, lsl #2]
    add w8, w7, #1
    str w8, [x3, x6, lsl #2]
    str x5, [x24, x7, lsl #3]
    add x4, x4, #1
    b .Llsd_sc

.Llsd_swap:
    mov x8, x23
    mov x23, x24
    mov x24, x8
.Llsd_next_sh:
    add x14, x14, #8
    b .Llsd_pass

.Llsd_copyback:
    cmp x23, x19
    b.eq .Llsd_done
    mov x8, x19
    mov x9, x23
    mov x10, x20
.Llsd_cbv:
    cmp x10, #4
    b.lo .Llsd_cbs
    ldp q0, q1, [x9], #32
    stp q0, q1, [x8], #32
    sub x10, x10, #4
    b .Llsd_cbv
.Llsd_cbs:
    cbz x10, .Llsd_done
    ldr x11, [x9], #8
    str x11, [x8], #8
    sub x10, x10, #1
    b .Llsd_cbs

.Llsd_done:
    add sp, sp, #32768
    add sp, sp, #32768
    add sp, sp, #1024
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lmsb_radix(x0=arr, x1=n, x2=shift, x3=diff_mask) — in-place O(n) MSB -> L1 Branchless LSD Radix Sort
// Stack frame per level: 2048B (cur[256] u32 = 1024B, end[256] u32 = 1024B) + 80B saved
.Lmsb_radix:
    cmp x1, #48
    b.ls .Lmr_ins
    cmp x1, #8192
    b.ls .Llsd_l1                   // L1-cache-resident branchless LSD sort!
    b .Lmr_big
.Lmr_ins:
    // Insertion sort for n <= 32 (unsigned u64)
    mov x3, #1
.Lins_outer:
    cmp x3, x1
    b.hs .Lins_done
    ldr x4, [x0, x3, lsl #3]        // key
    mov x5, x3
.Lins_inner:
    cbz x5, .Lins_put
    sub x6, x5, #1
    ldr x7, [x0, x6, lsl #3]
    cmp x7, x4
    b.ls .Lins_put
    str x7, [x0, x5, lsl #3]
    mov x5, x6
    b .Lins_inner
.Lins_put:
    str x4, [x0, x5, lsl #3]
    add x3, x3, #1
    b .Lins_outer
.Lins_done:
    ret

.Lmr_big:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    sub sp, sp, #2048               // [sp+0..1023]=cur[256] u32, [sp+1024..2047]=end[256] u32

    mov x19, x0                     // arr
    mov x20, x1                     // n
    mov x21, x2                     // shift
    mov x25, x3                     // global diff_mask

.Lmr_tail_loop:
    // Fast global diff_mask skip — NEVER read array for constant upper/middle bytes!
    lsr x8, x25, x21
    tst x8, #255
    b.ne .Lmr_chk_1bit
    cbz x21, .Lmr_exit
    sub x21, x21, #8
    b .Lmr_tail_loop

.Lmr_chk_1bit:
    // If current byte differs in ONLY ONE bit (e.g. byte 7 sign bit in i64 arrays),
    // run fast 2-pointer Hoare partition with ZERO histogram/prefix/cyclic chain latency!
    and x8, x8, #255
    sub x9, x8, #1
    tst x8, x9
    b.ne .Lmr_do_hist
    // Single differing bit = (x8 << x21)
    lsl x8, x8, x21                 // mask bit
    mov x4, x19                     // left ptr
    add x5, x19, x20, lsl #3
    sub x5, x5, #8                  // right ptr
.Lmr_h_loop:
    cmp x4, x5
    b.hs .Lmr_h_done
.Lmr_h_l:
    ldr x6, [x4]
    tst x6, x8
    b.ne .Lmr_h_r
    add x4, x4, #8
    cmp x4, x5
    b.lo .Lmr_h_l
    b .Lmr_h_done
.Lmr_h_r:
    ldr x7, [x5]
    tst x7, x8
    b.eq .Lmr_h_sw
    sub x5, x5, #8
    cmp x4, x5
    b.lo .Lmr_h_r
    b .Lmr_h_done
.Lmr_h_sw:
    str x7, [x4]
    str x6, [x5]
    add x4, x4, #8
    sub x5, x5, #8
    b .Lmr_h_loop
.Lmr_h_done:
    cbz x21, .Lmr_exit
    // Find split point: x23 = count of elements with bit==0
    ldr x6, [x4]
    tst x6, x8
    b.ne 1f
    add x4, x4, #8
1:  sub x23, x4, x19
    lsr x23, x23, #3                // left_len
    sub x22, x21, #8                // next_shift
    // Recurse left [0..left_len)
    cmp x23, #1
    b.ls 2f
    mov x0, x19
    mov x1, x23
    mov x2, x22
    mov x3, x25
    bl .Lmsb_radix
2:  // Tail-recurse right [left_len..n)
    sub x24, x20, x23
    cmp x24, #1
    b.ls .Lmr_exit
    add x19, x19, x23, lsl #3
    mov x20, x24
    mov x21, x22
    b .Lmr_tail_loop

.Lmr_do_hist:
    // Zero counts (end[0..255] at sp+1024) using 16B NEON stores
    movi v0.16b, #0
    add x3, sp, #1024
    mov x4, #32
.Lmr_z:
    stp q0, q0, [x3], #32
    subs x4, x4, #1
    b.ne .Lmr_z

    // Histogram pass (2x unrolled!)
    add x3, sp, #1024
    mov x9, x19
    mov x4, x20
    ldr x5, [x19]
    lsr x5, x5, x21
    and x22, x5, #255               // first_bucket
.Lmr_hist2:
    cmp x4, #2
    b.lo .Lmr_hist1
    ldp x5, x7, [x9], #16
    lsr x5, x5, x21
    and x5, x5, #255
    lsr x7, x7, x21
    and x7, x7, #255
    ldr w6, [x3, x5, lsl #2]
    add w6, w6, #1
    str w6, [x3, x5, lsl #2]
    ldr w8, [x3, x7, lsl #2]
    add w8, w8, #1
    str w8, [x3, x7, lsl #2]
    sub x4, x4, #2
    b .Lmr_hist2
.Lmr_hist1:
    cbz x4, .Lmr_hist_done
    ldr x5, [x9]
    lsr x5, x5, x21
    and x5, x5, #255
    ldr w6, [x3, x5, lsl #2]
    add w6, w6, #1
    str w6, [x3, x5, lsl #2]
.Lmr_hist_done:

    // Trivial-byte skip! If all elements share the same byte, skip directly to shift - 8!
    ldr w6, [x3, x22, lsl #2]
    cmp x6, x20
    b.ne .Lmr_prefix
    cbz x21, .Lmr_exit              // all elements identical!
    sub x21, x21, #8
    b .Lmr_tail_loop

.Lmr_prefix:
    // Compute cur[b] = start[b], end[b] = start[b] + count[b]
    mov x4, #0                      // sum
    mov x5, #0                      // b
    mov x2, sp                      // cur
    add x3, sp, #1024               // end
.Lmr_pref_l:
    ldr w6, [x3, x5, lsl #2]        // cnt
    str w4, [x2, x5, lsl #2]        // cur[b] = sum
    add w4, w4, w6
    str w4, [x3, x5, lsl #2]        // end[b] = sum + cnt
    add x5, x5, #1
    cmp x5, #256
    b.lo .Lmr_pref_l

    // In-place cyclic American Flag permutation!
    mov x5, #0                      // b = 0..255
.Lmr_perm_b:
    ldr w6, [x2, x5, lsl #2]        // i = cur[b]
    ldr w7, [x3, x5, lsl #2]        // limit = end[b]
.Lmr_perm_i:
    cmp w6, w7
    b.hs .Lmr_perm_nextb
    ldr x8, [x19, x6, lsl #3]       // val = arr[i]
    lsr x9, x8, x21
    and x9, x9, #255                // dest_b
    cmp x9, x5
    b.eq .Lmr_perm_stay
.Lmr_cycle:
    ldr w10, [x2, x9, lsl #2]       // dst_idx = cur[dest_b]
    add w11, w10, #1
    str w11, [x2, x9, lsl #2]       // cur[dest_b]++
    ldr x12, [x19, x10, lsl #3]     // tmp = arr[dst_idx]
    str x8, [x19, x10, lsl #3]      // arr[dst_idx] = val
    mov x8, x12                     // val = tmp
    lsr x9, x8, x21
    and x9, x9, #255
    cmp x9, x5
    b.ne .Lmr_cycle
    str x8, [x19, x6, lsl #3]       // arr[i] = val (belongs to bucket b!)
.Lmr_perm_stay:
    add w6, w6, #1
    b .Lmr_perm_i
.Lmr_perm_nextb:
    str w6, [x2, x5, lsl #2]
    add x5, x5, #1
    cmp x5, #256
    b.lo .Lmr_perm_b

    // Recurse on sub-buckets if shift > 0
    cbz x21, .Lmr_exit
    sub x22, x21, #8                // next_shift
    mov x23, #0                     // prev_end = 0
    mov x24, #0                     // b = 0..255
.Lmr_rec_b:
    add x3, sp, #1024
    ldr w6, [x3, x24, lsl #2]       // bucket_end
    sub x1, x6, x23                 // bucket_sz = bucket_end - prev_end
    cmp x1, #1
    b.ls .Lmr_rec_next
    add x0, x19, x23, lsl #3
    mov x2, x22
    mov x3, x25
    mov x23, x6
    bl .Lmsb_radix
    b .Lmr_rec_adv
.Lmr_rec_next:
    mov x23, x6
.Lmr_rec_adv:
    add x24, x24, #1
    cmp x24, #256
    b.lo .Lmr_rec_b

.Lmr_exit:
    add sp, sp, #2048
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

    // --- op 1: In-place reverse(data=x4, len=x5, elem_sz=x1) ---
.Lvo_reverse_pre:
    mov x4, x7
.Lvo_reverse:
    cmp x5, #1
    b.le .Lvo_done
    mov x6, #0                      // l = 0
    sub x7, x5, #1                  // r = len - 1
    cmp x1, #8
    b.eq .Lvr_8
    cmp x1, #4
    b.eq .Lvr_4
    cmp x1, #2
    b.eq .Lvr_2
.Lvr_1:
    cmp x6, x7
    b.hs .Lvo_done
    ldrb w8, [x4, x6]
    ldrb w9, [x4, x7]
    strb w9, [x4, x6]
    strb w8, [x4, x7]
    add x6, x6, #1
    sub x7, x7, #1
    b .Lvr_1
.Lvr_2:
    cmp x6, x7
    b.hs .Lvo_done
    ldrh w8, [x4, x6, lsl #1]
    ldrh w9, [x4, x7, lsl #1]
    strh w9, [x4, x6, lsl #1]
    strh w8, [x4, x7, lsl #1]
    add x6, x6, #1
    sub x7, x7, #1
    b .Lvr_2
.Lvr_4:
    cmp x6, x7
    b.hs .Lvo_done
    ldr w8, [x4, x6, lsl #2]
    ldr w9, [x4, x7, lsl #2]
    str w9, [x4, x6, lsl #2]
    str w8, [x4, x7, lsl #2]
    add x6, x6, #1
    sub x7, x7, #1
    b .Lvr_4
.Lvr_8:
    // NEON 128B/side/iter swap with prefetch (lane-reverse via ext #8!)
    add x8, x4, x5, lsl #3          // end_ptr
    mov x9, x4                      // left_ptr
.Lvr_8v128:
    sub x10, x8, x9
    cmp x10, #256
    b.lo .Lvr_8v
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    ldp q4, q5, [x8, #-32]
    ldp q6, q7, [x8, #-64]
    ldp q16, q17, [x9, #64]
    ldp q18, q19, [x9, #96]
    ldp q20, q21, [x8, #-96]
    ldp q22, q23, [x8, #-128]
    ext v0.16b, v0.16b, v0.16b, #8
    ext v1.16b, v1.16b, v1.16b, #8
    ext v2.16b, v2.16b, v2.16b, #8
    ext v3.16b, v3.16b, v3.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    ext v5.16b, v5.16b, v5.16b, #8
    ext v6.16b, v6.16b, v6.16b, #8
    ext v7.16b, v7.16b, v7.16b, #8
    ext v16.16b, v16.16b, v16.16b, #8
    ext v17.16b, v17.16b, v17.16b, #8
    ext v18.16b, v18.16b, v18.16b, #8
    ext v19.16b, v19.16b, v19.16b, #8
    ext v20.16b, v20.16b, v20.16b, #8
    ext v21.16b, v21.16b, v21.16b, #8
    ext v22.16b, v22.16b, v22.16b, #8
    ext v23.16b, v23.16b, v23.16b, #8
    stp q5, q4, [x9]
    stp q7, q6, [x9, #32]
    stp q21, q20, [x9, #64]
    stp q23, q22, [x9, #96]
    stp q1, q0, [x8, #-32]
    stp q3, q2, [x8, #-64]
    stp q17, q16, [x8, #-96]
    stp q19, q18, [x8, #-128]
    add x9, x9, #128
    sub x8, x8, #128
    b .Lvr_8v128
.Lvr_8v:
    sub x10, x8, x9
    cmp x10, #128
    b.lo .Lvr_8v32
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    ldp q4, q5, [x8, #-32]
    ldp q6, q7, [x8, #-64]
    ext v0.16b, v0.16b, v0.16b, #8
    ext v1.16b, v1.16b, v1.16b, #8
    ext v2.16b, v2.16b, v2.16b, #8
    ext v3.16b, v3.16b, v3.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    ext v5.16b, v5.16b, v5.16b, #8
    ext v6.16b, v6.16b, v6.16b, #8
    ext v7.16b, v7.16b, v7.16b, #8
    stp q5, q4, [x9]
    stp q7, q6, [x9, #32]
    add x9, x9, #64
    stp q1, q0, [x8, #-32]
    stp q3, q2, [x8, #-64]
    sub x8, x8, #64
    b .Lvr_8v
.Lvr_8v32:
    sub x10, x8, x9
    cmp x10, #64
    b.lo .Lvr_8s_init
    ldp q0, q1, [x9]
    ldp q2, q3, [x8, #-32]
    ext v0.16b, v0.16b, v0.16b, #8
    ext v1.16b, v1.16b, v1.16b, #8
    ext v2.16b, v2.16b, v2.16b, #8
    ext v3.16b, v3.16b, v3.16b, #8
    stp q3, q2, [x9], #32
    stp q1, q0, [x8, #-32]!
    b .Lvr_8v32
.Lvr_8s_init:
    sub x8, x8, #8
.Lvr_8s:
    cmp x9, x8
    b.hs .Lvo_done
    ldr x10, [x9]
    ldr x11, [x8]
    str x11, [x9], #8
    str x10, [x8], #-8
    b .Lvr_8s

    // --- op 2: In-place fill(data=x4, len=x5, val=x1, elem_sz=x2>>8) ---
.Lvo_fill_pre:
    mov x4, x7
.Lvo_fill:
    cbz x5, .Lvo_done
    lsr x6, x2, #8
    mov x7, #0
    cmp x6, #8
    b.eq .Lvf_8
    cmp x6, #4
    b.eq .Lvf_4
    cmp x6, #2
    b.eq .Lvf_2
.Lvf_1:
    strb w1, [x4, x7]
    add x7, x7, #1
    cmp x7, x5
    b.lo .Lvf_1
    ret
.Lvf_2:
    strh w1, [x4, x7, lsl #1]
    add x7, x7, #1
    cmp x7, x5
    b.lo .Lvf_2
    ret
.Lvf_4:
    str w1, [x4, x7, lsl #2]
    add x7, x7, #1
    cmp x7, x5
    b.lo .Lvf_4
    ret
.Lvf_8:
    // 2x unrolled 16B NEON store!
    dup v0.2d, x1
    mov x8, x4
    mov x9, x5
.Lvf_8v:
    cmp x9, #2
    b.lo .Lvf_8t
    str q0, [x8], #16
    sub x9, x9, #2
    b .Lvf_8v
.Lvf_8t:
    cbz x9, .Lvo_done
    str x1, [x8]
.Lvo_done:
    ret

    // --- op 3: 8x-unrolled NEON 128B/iter vector sum (data=x4, len=x5) -> x0=sum ---
.Lvo_sum_pre:
    mov x4, x7
.Lvo_sum:
    movi v0.16b, #0
    movi v1.16b, #0
    movi v2.16b, #0
    movi v3.16b, #0
    movi v4.16b, #0
    movi v5.16b, #0
    movi v6.16b, #0
    movi v7.16b, #0
    mov x8, x4
    mov x9, x5
.Lvs_16v:
    cmp x9, #16
    b.lo .Lvs_8v
    ldp q16, q17, [x8]
    ldp q18, q19, [x8, #32]
    ldp q20, q21, [x8, #64]
    ldp q22, q23, [x8, #96]
    add v0.2d, v0.2d, v16.2d
    add v1.2d, v1.2d, v17.2d
    add v2.2d, v2.2d, v18.2d
    add v3.2d, v3.2d, v19.2d
    add v4.2d, v4.2d, v20.2d
    add v5.2d, v5.2d, v21.2d
    add v6.2d, v6.2d, v22.2d
    add v7.2d, v7.2d, v23.2d
    add x8, x8, #128
    sub x9, x9, #16
    b .Lvs_16v
.Lvs_8v:
    cmp x9, #8
    b.lo .Lvs_8t
    ldp q16, q17, [x8]
    ldp q18, q19, [x8, #32]
    add v0.2d, v0.2d, v16.2d
    add v1.2d, v1.2d, v17.2d
    add v2.2d, v2.2d, v18.2d
    add v3.2d, v3.2d, v19.2d
    add x8, x8, #64
    sub x9, x9, #8
    b .Lvs_8v
.Lvs_8t:
    add v0.2d, v0.2d, v4.2d
    add v1.2d, v1.2d, v5.2d
    add v2.2d, v2.2d, v6.2d
    add v3.2d, v3.2d, v7.2d
    add v0.2d, v0.2d, v1.2d
    add v2.2d, v2.2d, v3.2d
    add v0.2d, v0.2d, v2.2d
    addp d0, v0.2d
    fmov x0, d0
.Lvs_1s:
    cbz x9, .Lvs_sret
    ldr x10, [x8], #8
    add x0, x0, x10
    sub x9, x9, #1
    b .Lvs_1s
.Lvs_sret:
    ret
