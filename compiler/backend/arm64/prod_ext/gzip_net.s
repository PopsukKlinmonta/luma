// compiler/backend/arm64/prod_ext/gzip_net.s
// 100% Pure ARM64 Assembly:
//   - Hardware ARMv8 CRC32 (crc32x + PMULL polynomial fold, with optional FEAT_SHA3 EOR3)
//   - RFC 1951 DEFLATE (inline 64-bit BitWriter + 4-way hash table + stored-block fallback)
//   - RFC 1951 INFLATE (64-bit BitReader + 9-bit flat Huffman LUT + bulk stored copy)
//   - RFC 1952 GZIP wrapper (multi-member + zero-padding support)
//   - RFC 1035 UDP DNS Resolver (IPv4 A + IPv6 AAAA via configured IPv4/IPv6 nameservers, retries, plus localhost)
//   - IPv6 TCP/UDP Sockets (AF_INET6, Linux + macOS + FreeBSD direct syscalls)

// ============================================================================
// 1. 8-Lane 128-Byte NEON PMULL + HW CRC-32 (IEEE 802.3): pe_crc32_raw(x0=data, x1=len) -> w0=crc32
//    Requires ARMv8 CRC32 + PMULL; uses FEAT_SHA3 EOR3 when selected by caller.
// ============================================================================
pe_crc32_raw:
    mov w2, #0xffffffff
    cmp x1, #256
    b.lo .Lcrc_tail32

    // Load initial 128 bytes into v0..v7, XOR initial CRC (0xffffffff) into v0.s[0]
    ldp q0, q1, [x0], #32
    ldp q2, q3, [x0], #32
    ldp q4, q5, [x0], #32
    ldp q6, q7, [x0], #32
    sub x1, x1, #128
    movi v16.16b, #0
    ins v16.s[0], w2
    eor v0.16b, v0.16b, v16.16b

    adr x17, .Lcrc_k1024
    ldr q31, [x17]              // q31 = (K_1024_lo, K_1024_hi)
    mov x15, x30
    add x8, x21, #PE_HWCAP
    bl pe_hwcap
    mov x30, x15
    tbnz x9, #HWCAP_BIT_SHA3, .Lcrc_128_eor3

.Lcrc_128_loop:
    cmp x1, #128
    b.lo .Lcrc_fold_done
    ldp q16, q17, [x0], #32
    ldp q18, q19, [x0], #32
    pmull  v20.1q, v0.1d, v31.1d
    pmull2 v21.1q, v0.2d, v31.2d
    pmull  v22.1q, v1.1d, v31.1d
    pmull2 v23.1q, v1.2d, v31.2d
    pmull  v24.1q, v2.1d, v31.1d
    pmull2 v25.1q, v2.2d, v31.2d
    pmull  v26.1q, v3.1d, v31.1d
    pmull2 v27.1q, v3.2d, v31.2d
    eor v0.16b, v20.16b, v21.16b
    eor v1.16b, v22.16b, v23.16b
    eor v2.16b, v24.16b, v25.16b
    eor v3.16b, v26.16b, v27.16b
    eor v0.16b, v0.16b, v16.16b
    eor v1.16b, v1.16b, v17.16b
    eor v2.16b, v2.16b, v18.16b
    eor v3.16b, v3.16b, v19.16b

    ldp q16, q17, [x0], #32
    ldp q18, q19, [x0], #32
    pmull  v20.1q, v4.1d, v31.1d
    pmull2 v21.1q, v4.2d, v31.2d
    pmull  v22.1q, v5.1d, v31.1d
    pmull2 v23.1q, v5.2d, v31.2d
    pmull  v24.1q, v6.1d, v31.1d
    pmull2 v25.1q, v6.2d, v31.2d
    pmull  v26.1q, v7.1d, v31.1d
    pmull2 v27.1q, v7.2d, v31.2d
    eor v4.16b, v20.16b, v21.16b
    eor v5.16b, v22.16b, v23.16b
    eor v6.16b, v24.16b, v25.16b
    eor v7.16b, v26.16b, v27.16b
    eor v4.16b, v4.16b, v16.16b
    eor v5.16b, v5.16b, v17.16b
    eor v6.16b, v6.16b, v18.16b
    eor v7.16b, v7.16b, v19.16b

    sub x1, x1, #128
    b .Lcrc_128_loop

// Apple Silicon / ARMv8.2 FEAT_SHA3 fast path: 8-lane PMULL + EOR3 (3 ops/16B)
.p2align 4
.Lcrc_128_eor3:
    cmp x1, #128
    b.lo .Lcrc_fold_done
    ldp q16, q17, [x0], #32
    ldp q18, q19, [x0], #32
    pmull  v20.1q, v0.1d, v31.1d
    pmull2 v21.1q, v0.2d, v31.2d
    pmull  v22.1q, v1.1d, v31.1d
    pmull2 v23.1q, v1.2d, v31.2d
    pmull  v24.1q, v2.1d, v31.1d
    pmull2 v25.1q, v2.2d, v31.2d
    pmull  v26.1q, v3.1d, v31.1d
    pmull2 v27.1q, v3.2d, v31.2d
    eor3 v0.16b, v20.16b, v21.16b, v16.16b
    eor3 v1.16b, v22.16b, v23.16b, v17.16b
    eor3 v2.16b, v24.16b, v25.16b, v18.16b
    eor3 v3.16b, v26.16b, v27.16b, v19.16b

    ldp q16, q17, [x0], #32
    ldp q18, q19, [x0], #32
    pmull  v20.1q, v4.1d, v31.1d
    pmull2 v21.1q, v4.2d, v31.2d
    pmull  v22.1q, v5.1d, v31.1d
    pmull2 v23.1q, v5.2d, v31.2d
    pmull  v24.1q, v6.1d, v31.1d
    pmull2 v25.1q, v6.2d, v31.2d
    pmull  v26.1q, v7.1d, v31.1d
    pmull2 v27.1q, v7.2d, v31.2d
    eor3 v4.16b, v20.16b, v21.16b, v16.16b
    eor3 v5.16b, v22.16b, v23.16b, v17.16b
    eor3 v6.16b, v24.16b, v25.16b, v18.16b
    eor3 v7.16b, v26.16b, v27.16b, v19.16b

    sub x1, x1, #128
    b .Lcrc_128_eor3

.Lcrc_fold_done:
    // Feed remaining 128 bytes (v0..v7) straight through hardware crc32x!
    mov w2, #0
    fmov x3, d0
    umov x4, v0.d[1]
    crc32x w2, w2, x3
    crc32x w2, w2, x4
    fmov x3, d1
    umov x4, v1.d[1]
    crc32x w2, w2, x3
    crc32x w2, w2, x4
    fmov x3, d2
    umov x4, v2.d[1]
    crc32x w2, w2, x3
    crc32x w2, w2, x4
    fmov x3, d3
    umov x4, v3.d[1]
    crc32x w2, w2, x3
    crc32x w2, w2, x4
    fmov x3, d4
    umov x4, v4.d[1]
    crc32x w2, w2, x3
    crc32x w2, w2, x4
    fmov x3, d5
    umov x4, v5.d[1]
    crc32x w2, w2, x3
    crc32x w2, w2, x4
    fmov x3, d6
    umov x4, v6.d[1]
    crc32x w2, w2, x3
    crc32x w2, w2, x4
    fmov x3, d7
    umov x4, v7.d[1]
    crc32x w2, w2, x3
    crc32x w2, w2, x4

.Lcrc_tail32:
    cmp x1, #32
    b.lo .Lcrc_tail8
    ldp x3, x4, [x0], #16
    ldp x5, x6, [x0], #16
    crc32x w2, w2, x3
    crc32x w2, w2, x4
    crc32x w2, w2, x5
    crc32x w2, w2, x6
    sub x1, x1, #32
    b .Lcrc_tail32
.Lcrc_tail8:
    cmp x1, #8
    b.lo 2f
    ldr x3, [x0], #8
    crc32x w2, w2, x3
    sub x1, x1, #8
    b .Lcrc_tail8
2:  cmp x1, #4
    b.lo 3f
    ldr w3, [x0], #4
    crc32w w2, w2, w3
    sub x1, x1, #4
    b 2b
3:  cbz x1, 4f
    ldrb w3, [x0], #1
    crc32b w2, w2, w3
    sub x1, x1, #1
    b 3b
4:  mvn w0, w2
    ret

.p2align 4
.Lcrc_k1024:
    .quad 0x00000001e88ef372, 0x000000014a7fe880

// ============================================================================
// 2. Ultra-Fast RFC 1951 DEFLATE & INFLATE + RFC 1952 GZIP
// ============================================================================
.p2align 2
.Lgz_len_base:
    .short 3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258
.Lgz_len_ext:
    .byte 0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0
.p2align 2
.Lgz_dist_base:
    .short 1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769
    .short 1025,1537,2049,3073,4097,6145,8193,12289,16385,24577
.Lgz_dist_ext:
    .byte 0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13
.Lgz_cl_ord:
    .byte 16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15
.p2align 2
.Lgz_lit_code:
    .long 0x0008000c, 0x0008008c, 0x0008004c, 0x000800cc, 0x0008002c, 0x000800ac, 0x0008006c, 0x000800ec
    .long 0x0008001c, 0x0008009c, 0x0008005c, 0x000800dc, 0x0008003c, 0x000800bc, 0x0008007c, 0x000800fc
    .long 0x00080002, 0x00080082, 0x00080042, 0x000800c2, 0x00080022, 0x000800a2, 0x00080062, 0x000800e2
    .long 0x00080012, 0x00080092, 0x00080052, 0x000800d2, 0x00080032, 0x000800b2, 0x00080072, 0x000800f2
    .long 0x0008000a, 0x0008008a, 0x0008004a, 0x000800ca, 0x0008002a, 0x000800aa, 0x0008006a, 0x000800ea
    .long 0x0008001a, 0x0008009a, 0x0008005a, 0x000800da, 0x0008003a, 0x000800ba, 0x0008007a, 0x000800fa
    .long 0x00080006, 0x00080086, 0x00080046, 0x000800c6, 0x00080026, 0x000800a6, 0x00080066, 0x000800e6
    .long 0x00080016, 0x00080096, 0x00080056, 0x000800d6, 0x00080036, 0x000800b6, 0x00080076, 0x000800f6
    .long 0x0008000e, 0x0008008e, 0x0008004e, 0x000800ce, 0x0008002e, 0x000800ae, 0x0008006e, 0x000800ee
    .long 0x0008001e, 0x0008009e, 0x0008005e, 0x000800de, 0x0008003e, 0x000800be, 0x0008007e, 0x000800fe
    .long 0x00080001, 0x00080081, 0x00080041, 0x000800c1, 0x00080021, 0x000800a1, 0x00080061, 0x000800e1
    .long 0x00080011, 0x00080091, 0x00080051, 0x000800d1, 0x00080031, 0x000800b1, 0x00080071, 0x000800f1
    .long 0x00080009, 0x00080089, 0x00080049, 0x000800c9, 0x00080029, 0x000800a9, 0x00080069, 0x000800e9
    .long 0x00080019, 0x00080099, 0x00080059, 0x000800d9, 0x00080039, 0x000800b9, 0x00080079, 0x000800f9
    .long 0x00080005, 0x00080085, 0x00080045, 0x000800c5, 0x00080025, 0x000800a5, 0x00080065, 0x000800e5
    .long 0x00080015, 0x00080095, 0x00080055, 0x000800d5, 0x00080035, 0x000800b5, 0x00080075, 0x000800f5
    .long 0x0008000d, 0x0008008d, 0x0008004d, 0x000800cd, 0x0008002d, 0x000800ad, 0x0008006d, 0x000800ed
    .long 0x0008001d, 0x0008009d, 0x0008005d, 0x000800dd, 0x0008003d, 0x000800bd, 0x0008007d, 0x000800fd
    .long 0x00090013, 0x00090113, 0x00090093, 0x00090193, 0x00090053, 0x00090153, 0x000900d3, 0x000901d3
    .long 0x00090033, 0x00090133, 0x000900b3, 0x000901b3, 0x00090073, 0x00090173, 0x000900f3, 0x000901f3
    .long 0x0009000b, 0x0009010b, 0x0009008b, 0x0009018b, 0x0009004b, 0x0009014b, 0x000900cb, 0x000901cb
    .long 0x0009002b, 0x0009012b, 0x000900ab, 0x000901ab, 0x0009006b, 0x0009016b, 0x000900eb, 0x000901eb
    .long 0x0009001b, 0x0009011b, 0x0009009b, 0x0009019b, 0x0009005b, 0x0009015b, 0x000900db, 0x000901db
    .long 0x0009003b, 0x0009013b, 0x000900bb, 0x000901bb, 0x0009007b, 0x0009017b, 0x000900fb, 0x000901fb
    .long 0x00090007, 0x00090107, 0x00090087, 0x00090187, 0x00090047, 0x00090147, 0x000900c7, 0x000901c7
    .long 0x00090027, 0x00090127, 0x000900a7, 0x000901a7, 0x00090067, 0x00090167, 0x000900e7, 0x000901e7
    .long 0x00090017, 0x00090117, 0x00090097, 0x00090197, 0x00090057, 0x00090157, 0x000900d7, 0x000901d7
    .long 0x00090037, 0x00090137, 0x000900b7, 0x000901b7, 0x00090077, 0x00090177, 0x000900f7, 0x000901f7
    .long 0x0009000f, 0x0009010f, 0x0009008f, 0x0009018f, 0x0009004f, 0x0009014f, 0x000900cf, 0x000901cf
    .long 0x0009002f, 0x0009012f, 0x000900af, 0x000901af, 0x0009006f, 0x0009016f, 0x000900ef, 0x000901ef
    .long 0x0009001f, 0x0009011f, 0x0009009f, 0x0009019f, 0x0009005f, 0x0009015f, 0x000900df, 0x000901df
    .long 0x0009003f, 0x0009013f, 0x000900bf, 0x000901bf, 0x0009007f, 0x0009017f, 0x000900ff, 0x000901ff
    .long 0x00070000, 0x00070040, 0x00070020, 0x00070060, 0x00070010, 0x00070050, 0x00070030, 0x00070070
    .long 0x00070008, 0x00070048, 0x00070028, 0x00070068, 0x00070018, 0x00070058, 0x00070038, 0x00070078
    .long 0x00070004, 0x00070044, 0x00070024, 0x00070064, 0x00070014, 0x00070054, 0x00070034, 0x00070074
    .long 0x00080003, 0x00080083, 0x00080043, 0x000800c3, 0x00080023, 0x000800a3, 0x00080063, 0x000800e3
.p2align 2
.Lgz_len_tbl:
    .long 0x00000000, 0x00000000, 0x00000000, 0x00070040, 0x00070020, 0x00070060, 0x00070010, 0x00070050
    .long 0x00070030, 0x00070070, 0x00070008, 0x00080048, 0x000800c8, 0x00080028, 0x000800a8, 0x00080068
    .long 0x000800e8, 0x00080018, 0x00080098, 0x00090058, 0x000900d8, 0x00090158, 0x000901d8, 0x00090038
    .long 0x000900b8, 0x00090138, 0x000901b8, 0x00090078, 0x000900f8, 0x00090178, 0x000901f8, 0x00090004
    .long 0x00090084, 0x00090104, 0x00090184, 0x000a0044, 0x000a00c4, 0x000a0144, 0x000a01c4, 0x000a0244
    .long 0x000a02c4, 0x000a0344, 0x000a03c4, 0x000a0024, 0x000a00a4, 0x000a0124, 0x000a01a4, 0x000a0224
    .long 0x000a02a4, 0x000a0324, 0x000a03a4, 0x000a0064, 0x000a00e4, 0x000a0164, 0x000a01e4, 0x000a0264
    .long 0x000a02e4, 0x000a0364, 0x000a03e4, 0x000a0014, 0x000a0094, 0x000a0114, 0x000a0194, 0x000a0214
    .long 0x000a0294, 0x000a0314, 0x000a0394, 0x000b0054, 0x000b00d4, 0x000b0154, 0x000b01d4, 0x000b0254
    .long 0x000b02d4, 0x000b0354, 0x000b03d4, 0x000b0454, 0x000b04d4, 0x000b0554, 0x000b05d4, 0x000b0654
    .long 0x000b06d4, 0x000b0754, 0x000b07d4, 0x000b0034, 0x000b00b4, 0x000b0134, 0x000b01b4, 0x000b0234
    .long 0x000b02b4, 0x000b0334, 0x000b03b4, 0x000b0434, 0x000b04b4, 0x000b0534, 0x000b05b4, 0x000b0634
    .long 0x000b06b4, 0x000b0734, 0x000b07b4, 0x000b0074, 0x000b00f4, 0x000b0174, 0x000b01f4, 0x000b0274
    .long 0x000b02f4, 0x000b0374, 0x000b03f4, 0x000b0474, 0x000b04f4, 0x000b0574, 0x000b05f4, 0x000b0674
    .long 0x000b06f4, 0x000b0774, 0x000b07f4, 0x000c0003, 0x000c0103, 0x000c0203, 0x000c0303, 0x000c0403
    .long 0x000c0503, 0x000c0603, 0x000c0703, 0x000c0803, 0x000c0903, 0x000c0a03, 0x000c0b03, 0x000c0c03
    .long 0x000c0d03, 0x000c0e03, 0x000c0f03, 0x000d0083, 0x000d0183, 0x000d0283, 0x000d0383, 0x000d0483
    .long 0x000d0583, 0x000d0683, 0x000d0783, 0x000d0883, 0x000d0983, 0x000d0a83, 0x000d0b83, 0x000d0c83
    .long 0x000d0d83, 0x000d0e83, 0x000d0f83, 0x000d1083, 0x000d1183, 0x000d1283, 0x000d1383, 0x000d1483
    .long 0x000d1583, 0x000d1683, 0x000d1783, 0x000d1883, 0x000d1983, 0x000d1a83, 0x000d1b83, 0x000d1c83
    .long 0x000d1d83, 0x000d1e83, 0x000d1f83, 0x000d0043, 0x000d0143, 0x000d0243, 0x000d0343, 0x000d0443
    .long 0x000d0543, 0x000d0643, 0x000d0743, 0x000d0843, 0x000d0943, 0x000d0a43, 0x000d0b43, 0x000d0c43
    .long 0x000d0d43, 0x000d0e43, 0x000d0f43, 0x000d1043, 0x000d1143, 0x000d1243, 0x000d1343, 0x000d1443
    .long 0x000d1543, 0x000d1643, 0x000d1743, 0x000d1843, 0x000d1943, 0x000d1a43, 0x000d1b43, 0x000d1c43
    .long 0x000d1d43, 0x000d1e43, 0x000d1f43, 0x000d00c3, 0x000d01c3, 0x000d02c3, 0x000d03c3, 0x000d04c3
    .long 0x000d05c3, 0x000d06c3, 0x000d07c3, 0x000d08c3, 0x000d09c3, 0x000d0ac3, 0x000d0bc3, 0x000d0cc3
    .long 0x000d0dc3, 0x000d0ec3, 0x000d0fc3, 0x000d10c3, 0x000d11c3, 0x000d12c3, 0x000d13c3, 0x000d14c3
    .long 0x000d15c3, 0x000d16c3, 0x000d17c3, 0x000d18c3, 0x000d19c3, 0x000d1ac3, 0x000d1bc3, 0x000d1cc3
    .long 0x000d1dc3, 0x000d1ec3, 0x000d1fc3, 0x000d0023, 0x000d0123, 0x000d0223, 0x000d0323, 0x000d0423
    .long 0x000d0523, 0x000d0623, 0x000d0723, 0x000d0823, 0x000d0923, 0x000d0a23, 0x000d0b23, 0x000d0c23
    .long 0x000d0d23, 0x000d0e23, 0x000d0f23, 0x000d1023, 0x000d1123, 0x000d1223, 0x000d1323, 0x000d1423
    .long 0x000d1523, 0x000d1623, 0x000d1723, 0x000d1823, 0x000d1923, 0x000d1a23, 0x000d1b23, 0x000d1c23
    .long 0x000d1d23, 0x000d1e23, 0x000800a3
.p2align 2
.Lgz_dist256_tbl:
    .long 0x00000000, 0x00050000, 0x00050010, 0x00050008, 0x00050018, 0x00060004, 0x00060024, 0x00060014
    .long 0x00060034, 0x0007000c, 0x0007002c, 0x0007004c, 0x0007006c, 0x0007001c, 0x0007003c, 0x0007005c
    .long 0x0007007c, 0x00080002, 0x00080022, 0x00080042, 0x00080062, 0x00080082, 0x000800a2, 0x000800c2
    .long 0x000800e2, 0x00080012, 0x00080032, 0x00080052, 0x00080072, 0x00080092, 0x000800b2, 0x000800d2
    .long 0x000800f2, 0x0009000a, 0x0009002a, 0x0009004a, 0x0009006a, 0x0009008a, 0x000900aa, 0x000900ca
    .long 0x000900ea, 0x0009010a, 0x0009012a, 0x0009014a, 0x0009016a, 0x0009018a, 0x000901aa, 0x000901ca
    .long 0x000901ea, 0x0009001a, 0x0009003a, 0x0009005a, 0x0009007a, 0x0009009a, 0x000900ba, 0x000900da
    .long 0x000900fa, 0x0009011a, 0x0009013a, 0x0009015a, 0x0009017a, 0x0009019a, 0x000901ba, 0x000901da
    .long 0x000901fa, 0x000a0006, 0x000a0026, 0x000a0046, 0x000a0066, 0x000a0086, 0x000a00a6, 0x000a00c6
    .long 0x000a00e6, 0x000a0106, 0x000a0126, 0x000a0146, 0x000a0166, 0x000a0186, 0x000a01a6, 0x000a01c6
    .long 0x000a01e6, 0x000a0206, 0x000a0226, 0x000a0246, 0x000a0266, 0x000a0286, 0x000a02a6, 0x000a02c6
    .long 0x000a02e6, 0x000a0306, 0x000a0326, 0x000a0346, 0x000a0366, 0x000a0386, 0x000a03a6, 0x000a03c6
    .long 0x000a03e6, 0x000a0016, 0x000a0036, 0x000a0056, 0x000a0076, 0x000a0096, 0x000a00b6, 0x000a00d6
    .long 0x000a00f6, 0x000a0116, 0x000a0136, 0x000a0156, 0x000a0176, 0x000a0196, 0x000a01b6, 0x000a01d6
    .long 0x000a01f6, 0x000a0216, 0x000a0236, 0x000a0256, 0x000a0276, 0x000a0296, 0x000a02b6, 0x000a02d6
    .long 0x000a02f6, 0x000a0316, 0x000a0336, 0x000a0356, 0x000a0376, 0x000a0396, 0x000a03b6, 0x000a03d6
    .long 0x000a03f6, 0x000b000e, 0x000b002e, 0x000b004e, 0x000b006e, 0x000b008e, 0x000b00ae, 0x000b00ce
    .long 0x000b00ee, 0x000b010e, 0x000b012e, 0x000b014e, 0x000b016e, 0x000b018e, 0x000b01ae, 0x000b01ce
    .long 0x000b01ee, 0x000b020e, 0x000b022e, 0x000b024e, 0x000b026e, 0x000b028e, 0x000b02ae, 0x000b02ce
    .long 0x000b02ee, 0x000b030e, 0x000b032e, 0x000b034e, 0x000b036e, 0x000b038e, 0x000b03ae, 0x000b03ce
    .long 0x000b03ee, 0x000b040e, 0x000b042e, 0x000b044e, 0x000b046e, 0x000b048e, 0x000b04ae, 0x000b04ce
    .long 0x000b04ee, 0x000b050e, 0x000b052e, 0x000b054e, 0x000b056e, 0x000b058e, 0x000b05ae, 0x000b05ce
    .long 0x000b05ee, 0x000b060e, 0x000b062e, 0x000b064e, 0x000b066e, 0x000b068e, 0x000b06ae, 0x000b06ce
    .long 0x000b06ee, 0x000b070e, 0x000b072e, 0x000b074e, 0x000b076e, 0x000b078e, 0x000b07ae, 0x000b07ce
    .long 0x000b07ee, 0x000b001e, 0x000b003e, 0x000b005e, 0x000b007e, 0x000b009e, 0x000b00be, 0x000b00de
    .long 0x000b00fe, 0x000b011e, 0x000b013e, 0x000b015e, 0x000b017e, 0x000b019e, 0x000b01be, 0x000b01de
    .long 0x000b01fe, 0x000b021e, 0x000b023e, 0x000b025e, 0x000b027e, 0x000b029e, 0x000b02be, 0x000b02de
    .long 0x000b02fe, 0x000b031e, 0x000b033e, 0x000b035e, 0x000b037e, 0x000b039e, 0x000b03be, 0x000b03de
    .long 0x000b03fe, 0x000b041e, 0x000b043e, 0x000b045e, 0x000b047e, 0x000b049e, 0x000b04be, 0x000b04de
    .long 0x000b04fe, 0x000b051e, 0x000b053e, 0x000b055e, 0x000b057e, 0x000b059e, 0x000b05be, 0x000b05de
    .long 0x000b05fe, 0x000b061e, 0x000b063e, 0x000b065e, 0x000b067e, 0x000b069e, 0x000b06be, 0x000b06de
    .long 0x000b06fe, 0x000b071e, 0x000b073e, 0x000b075e, 0x000b077e, 0x000b079e, 0x000b07be, 0x000b07de
    .long 0x000b07fe
.p2align 2

// pe_deflate_raw(x0=src, x1=slen, x2=dst, x3=dcap) -> x0=out_len or -1
// Inline 64-bit BitWriter + O(1) LUTs + CLZ fast match + 64KB 4-way hash table + stored-block fallback (#184)
pe_deflate_raw:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x28, [sp, #64]
    stp x19, x20, [sp, #80]
    mov x23, x0                 // src
    mov x24, x1                 // slen
    mov x25, x2                 // dst
    mov x26, x3                 // dcap

    // 4096 buckets x 4 i32 slots = 65536-byte hash table on stack (page-probed for Windows), NEON cleared to -1
    mov x10, #16
0:  sub sp, sp, #4096
    str xzr, [sp]
    subs x10, x10, #1
    b.ne 0b
    mov x16, sp
    movi v0.16b, #0xff
    mov x9, x16
    mov x10, #2048
1:  stp q0, q0, [x9], #32
    subs x10, x10, #1
    b.ne 1b

    adr x21, .Lgz_lit_code
    adr x22, .Lgz_len_tbl
    adr x15, .Lgz_dist256_tbl

    mov x27, #0                 // out_pos = 0
    mov x28, #3                 // bitbuf = 0b011 (BFINAL=1, BTYPE=01 fixed Huffman)
    mov w17, #3                 // bits = 3

    // Hash multiplier in w14 = 0x9e3779b1
    mov w14, #0x79b1
    movk w14, #0x9e37, lsl #16
    mov x10, #0                 // i = 0

.Ldf_loop:
    cmp x10, x24
    b.hs .Ldf_eob
    add x9, x10, #4
    cmp x9, x24
    b.hi .Ldf_lit
    // 3-byte Knuth hash -> 12-bit bucket index (0..4095), 16B per bucket (4 candidates)
    ldr w9, [x23, x10]
    and w9, w9, #0x00ffffff
    mul w13, w9, w14
    lsr w13, w13, #20
    add x12, x16, x13, lsl #4   // bucket ptr

    // Max match length = min(258, slen - i)
    sub x7, x24, x10
    mov x8, #258
    cmp x7, x8
    csel x7, x8, x7, hi         // max_len
    add x5, x23, x10            // cur ptr

    mov x19, #0                 // best_len = 0
    mov x20, #0                 // best_dist = 0
    mov x1, #0                  // slot_idx = 0..3
.Ldf_cand:
    ldrsw x11, [x12, x1, lsl #2]
    cmp x11, #0
    b.lt .Ldf_cand_end
    sub x13, x10, x11           // dist
    cbz x13, .Ldf_cand_next
    cmp x13, #32768
    b.hi .Ldf_cand_end
    // Quick tail-byte reject if we already have a match
    cbz x19, 15f
    cmp x19, x7
    b.hs .Ldf_cand_end
    ldrb w2, [x23, x11]
    ldrb w3, [x5, #0]
    cmp w2, w3
    b.ne .Ldf_cand_next
    add x4, x23, x11
    ldrb w2, [x4, x19]
    ldrb w3, [x5, x19]
    cmp w2, w3
    b.ne .Ldf_cand_next
15: // Check 3-byte prefix
    add x4, x23, x11            // prev ptr
    ldr w8, [x4]
    and w8, w8, #0x00ffffff
    cmp w8, w9
    b.ne .Ldf_cand_next

    // Match length from offset 3 up to x7 using 8-byte XOR + RBIT + CLZ
    mov x6, #3
2:  add x8, x6, #8
    cmp x8, x7
    b.hi 3f
    ldr x2, [x4, x6]
    ldr x3, [x5, x6]
    eor x2, x2, x3
    cbnz x2, 25f
    add x6, x6, #8
    b 2b
25: rbit x2, x2
    clz x2, x2
    add x6, x6, x2, lsr #3
    b 35f
3:  cmp x6, x7
    b.hs 35f
    ldrb w2, [x4, x6]
    ldrb w3, [x5, x6]
    cmp w2, w3
    b.ne 35f
    add x6, x6, #1
    b 3b
35: cmp x6, x19
    b.ls .Ldf_cand_next
    mov x19, x6
    mov x20, x13
    cmp x19, #64
    b.hs .Ldf_cand_end
.Ldf_cand_next:
    add x1, x1, #1
    cmp x1, #4
    b.lo .Ldf_cand
.Ldf_cand_end:
    // Insert current position i at front of 4-slot bucket
    ldr x0, [x12, #0]
    ldr w1, [x12, #8]
    str w10, [x12, #0]
    str x0, [x12, #4]
    str w1, [x12, #12]

    // Require len >= 4, or (len == 3 && dist <= 4096)
    cmp x19, #3
    b.lo .Ldf_lit
    b.hi 4f
    cmp x20, #4096
    b.hi .Ldf_lit

4:  mov x6, x19                 // len (3..258)
    mov x13, x20                // dist (1..32768)
    // Emit length code + extra bits in 1 table lookup!
    ldr w0, [x22, x6, lsl #2]
    and w1, w0, #0xffff
    lsr w2, w0, #16
    lsl x1, x1, x17
    orr x28, x28, x1
    add w17, w17, w2

    // Emit distance code + extra bits in O(1)!
    cmp x13, #256
    b.hi 5f
    ldr w0, [x15, x13, lsl #2]
    and w1, w0, #0xffff
    lsr w2, w0, #16
    lsl x1, x1, x17
    orr x28, x28, x1
    add w17, w17, w2
    b 6f
5:  sub w3, w13, #1
    clz w4, w3
    mov w5, #31
    sub w5, w5, w4              // msb (8..14)
    sub w4, w5, #1              // eb = msb - 1 (extra bits = 7..13)
    lsr w8, w3, w4
    and w8, w8, #1
    add w9, w8, w5, lsl #1      // dist_code (16..29)
    rbit w0, w9
    lsr w0, w0, #27             // 5-bit reversed code
    mov w8, #1
    lsl w8, w8, w4
    sub w8, w8, #1
    and w3, w3, w8              // extra val
    orr w0, w0, w3, lsl #5
    uxtw x1, w0
    lsl x1, x1, x17
    orr x28, x28, x1
    add w2, w4, #5
    add w17, w17, w2

6:  // Flush 32 bits if w17 >= 32
    cmp w17, #32
    b.lo 7f
    add x9, x27, #4
    cmp x9, x26
    b.hi 65f
    str w28, [x25, x27]
    add x27, x27, #4
    lsr x28, x28, #32
    sub w17, w17, #32
    b 7f
65: cmp x27, x26
    b.hs 66f
    strb w28, [x25, x27]
66: add x27, x27, #1
    lsr x28, x28, #8
    sub w17, w17, #8
    cmp w17, #8
    b.hs 65b

7:  // Insert up to 8 interior match positions into hash table for much better compression
    add x1, x10, #1             // j = i + 1
    add x2, x10, x6             // i + len
    add x3, x10, #8             // i + 8
    cmp x2, x3
    csel x2, x3, x2, hi         // min(i+len, i+8)
    sub x3, x24, #3             // slen - 3 (requires j+4 <= slen, i.e., j < slen - 3)
    cmp x2, x3
    csel x2, x3, x2, hi
71: cmp x1, x2
    b.hs 72f
    ldr w9, [x23, x1]
    and w9, w9, #0x00ffffff
    mul w13, w9, w14
    lsr w13, w13, #20
    add x12, x16, x13, lsl #4
    ldr x0, [x12, #0]
    ldr w3, [x12, #8]
    str w1, [x12, #0]
    str x0, [x12, #4]
    str w3, [x12, #12]
    add x1, x1, #1
    b 71b
72: add x10, x10, x6
    b .Ldf_loop

.Ldf_lit:
    ldrb w0, [x23, x10]
    ldr w0, [x21, x0, lsl #2]
    and w1, w0, #0xffff
    lsr w2, w0, #16
    lsl x1, x1, x17
    orr x28, x28, x1
    add w17, w17, w2
    cmp w17, #32
    b.lo 8f
    add x9, x27, #4
    cmp x9, x26
    b.hi 85f
    str w28, [x25, x27]
    add x27, x27, #4
    lsr x28, x28, #32
    sub w17, w17, #32
    b 8f
85: cmp x27, x26
    b.hs 86f
    strb w28, [x25, x27]
86: add x27, x27, #1
    lsr x28, x28, #8
    sub w17, w17, #8
    cmp w17, #8
    b.hs 85b
8:  add x10, x10, #1
    b .Ldf_loop

.Ldf_eob:
    // Emit EOB symbol 256 (7 bits = 0)
    add w17, w17, #7
9:  cmp w17, #8
    b.lo 95f
    cmp x27, x26
    b.hs 91f
    strb w28, [x25, x27]
91: add x27, x27, #1
    lsr x28, x28, #8
    sub w17, w17, #8
    b 9b
95: cbz w17, 97f
    cmp x27, x26
    b.hs 96f
    strb w28, [x25, x27]
96: add x27, x27, #1
97: // Stored-block fallback (#184): if fixed Huffman expanded data past stored_len, emit stored blocks!
    cbz x24, 99f
    mov x22, #65535
    sub x10, x22, #1
    add x10, x24, x10
    udiv x10, x10, x22          // nblocks = ceil(slen / 65535)
    add x21, x10, x10, lsl #2   // 5 * nblocks
    add x21, x24, x21           // x21 = stored_len = slen + 5 * nblocks
    cmp x27, x21
    b.ls 99f
    cmp x21, x26
    b.hi 98f                    // even stored blocks don't fit in dcap -> return -1
    mov x19, #0                 // src off (callee-saved across pe_memcpy)
    mov x20, #0                 // dst off (callee-saved across pe_memcpy)
971:
    sub x28, x24, x19           // rem (callee-saved across pe_memcpy)
    cmp x28, x22
    csel x28, x22, x28, hi      // blk = min(rem, 65535)
    add x0, x19, x28
    cmp x0, x24
    cset w0, eq                 // BFINAL = (off + blk == slen) ? 1 : 0, BTYPE = 00
    strb w0, [x25, x20]
    add x20, x20, #1
    strb w28, [x25, x20]
    add x20, x20, #1
    lsr w0, w28, #8
    strb w0, [x25, x20]
    add x20, x20, #1
    mvn w0, w28
    strb w0, [x25, x20]
    add x20, x20, #1
    lsr w0, w0, #8
    strb w0, [x25, x20]
    add x20, x20, #1
    add x0, x25, x20
    add x1, x23, x19
    mov x2, x28
    bl pe_memcpy
    add x19, x19, x28
    add x20, x20, x28
    cmp x19, x24
    b.lo 971b
    mov x27, x21
    b 99f
98: mov x0, #-1
    b 991f
99: mov x0, x27
    cmp x27, x26
    mov x9, #-1
    csel x0, x9, x0, hi
991:
    mov x10, #16
992:
    add sp, sp, #4096
    subs x10, x10, #1
    b.ne 992b
    ldp x19, x20, [sp, #80]
    ldp x27, x28, [sp, #64]
    ldp x25, x26, [sp, #48]
    ldp x23, x24, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// --- RFC 1951 INFLATE (Stored + Fixed + Dynamic Huffman, 9-bit Flat LUT + 16B NEON Copy!) ---
// BitReader struct (40 bytes): [0]=in, [8]=pos, [16]=len, [24]=bitbuf, [32]=bits
.Lbr_get:
    ldr x2, [x0, #24]
    ldr w3, [x0, #32]
    cmp w3, w1
    b.hs 2f
    ldr x4, [x0, #0]
    ldr x5, [x0, #8]
    ldr x6, [x0, #16]
1:  cmp w3, #56
    b.hi 3f
    cmp x5, x6
    b.hs 3f
    ldrb w7, [x4, x5]
    add x5, x5, #1
    lsl x7, x7, x3
    orr x2, x2, x7
    add w3, w3, #8
    b 1b
3:  str x5, [x0, #8]
    cmp w3, w1
    b.hs 2f
    str x2, [x0, #24]
    str w3, [x0, #32]
    mov x0, #-1
    ret
2:  mov x7, #1
    lsl x7, x7, x1
    sub x7, x7, #1
    and x8, x2, x7
    lsr x2, x2, x1
    sub w3, w3, w1
    str x2, [x0, #24]
    str w3, [x0, #32]
    mov x0, x8
    ret

// Huffman table (672 bytes): count[16] (32B at +0), sym[320] (640B at +32)
// .Lhuff_build(x0=htab, x1=lens_u8, w2=nsym, w3=mode) -> w0=0 ok, -1 invalid
//   mode 0 = code-length table (must be complete)
//   mode 1 = lit/len table (complete or single 1-bit code)
//   mode 2 = dist table (complete, empty, or single 1-bit code)
.Lhuff_build:
    sub sp, sp, #32
    mov w10, w3                 // save mode
    mov x3, #0
1:  strh wzr, [x0, x3, lsl #1]
    add x3, x3, #1
    cmp x3, #16
    b.lo 1b
    mov x3, #0
2:  cmp w3, w2
    b.hs 3f
    ldrb w4, [x1, x3]
    cmp w4, #16
    b.hs 4f
    ldrh w5, [x0, x4, lsl #1]
    add w5, w5, #1
    strh w5, [x0, x4, lsl #1]
4:  add x3, x3, #1
    b 2b
3:  strh wzr, [x0, #0]
    // Validate Kraft inequality: left = 1; for len=1..15: left = left*2 - count[len] (#680)
    mov w8, #1                  // left
    mov w9, #0                  // max_len
    mov x3, #1
20: ldrh w4, [x0, x3, lsl #1]
    cbz w4, 21f
    mov w9, w3
21: lsl w8, w8, #1
    subs w8, w8, w4
    b.lt .Lhb_err               // oversubscribed
    add x3, x3, #1
    cmp x3, #16
    b.lo 20b
    cbz w8, 25f                 // complete code (left == 0)
    // Incomplete code (left > 0):
    cbz w10, .Lhb_err           // mode 0 (code-length): must be complete
    cmp w10, #1
    b.ne 22f
    cmp w9, #1                  // mode 1 (lit/len): only single 1-bit code allowed
    b.ne .Lhb_err
    b 25f
22: cmp w9, #1                  // mode 2 (dist): empty (max_len=0) or single 1-bit code (max_len=1)
    b.hi .Lhb_err
25: strh wzr, [sp, #2]
    mov x3, #1
5:  cmp x3, #15
    b.hs 6f
    ldrh w4, [sp, x3, lsl #1]
    ldrh w5, [x0, x3, lsl #1]
    add w4, w4, w5
    add x6, x3, #1
    strh w4, [sp, x6, lsl #1]
    add x3, x3, #1
    b 5b
6:  add x7, x0, #32
    mov x3, #0
7:  cmp w3, w2
    b.hs 8f
    ldrb w4, [x1, x3]
    cbz w4, 9f
    ldrh w5, [sp, x4, lsl #1]
    strh w3, [x7, x5, lsl #1]
    add w5, w5, #1
    strh w5, [sp, x4, lsl #1]
9:  add x3, x3, #1
    b 7b
8:  mov w0, #0
    add sp, sp, #32
    ret
.Lhb_err:
    mov w0, #-1
    add sp, sp, #32
    ret

// .Lhuff_build_lut(x0=htab, x1=lens_u8, w2=nsym, x3=lut512_u32, w4=mode) -> w0=0|-1
// Builds canonical htab AND 512-entry 9-bit flat lookup table!
// Entry format: bit31=1 -> slow path; bit31=0 -> (sym << 8) | nbits
.Lhuff_build_lut:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x21, x22, [sp, #16]
    mov x21, x0                 // htab
    mov x22, x3                 // lut512
    mov w3, w4                  // mode
    bl .Lhuff_build
    tbnz w0, #31, .Lhbl_ret

    // Fill lut512 with 0x80000000 (slow-path marker) using NEON (64 * 32B = 2048B)
    mov w4, #0x80000000
    dup v0.4s, w4
    mov x5, x22
    mov x6, #64
1:  stp q0, q0, [x5], #32
    subs x6, x6, #1
    b.ne 1b

    // Populate entries for len = 1..9
    mov w4, #0                  // code = 0
    mov x5, #0                  // sym_idx = 0
    add x6, x21, #32            // sym[]
    mov w7, #1                  // L = 1..9
2:  ldrh w8, [x21, x7, lsl #1]  // cnt = count[L]
    mov w9, #1
    lsl w9, w9, w7              // step = 1 << L
    mov w10, #32
    sub w10, w10, w7            // 32 - L
3:  cbz w8, 4f
    ldrh w11, [x6, x5, lsl #1]  // sym
    orr w12, w7, w11, lsl #8    // entry = (sym << 8) | L
    rbit w13, w4
    lsr w13, w13, w10           // rev = revbits(code, L)
35: str w12, [x22, x13, lsl #2]
    add w13, w13, w9
    cmp w13, #512
    b.lo 35b
    add w4, w4, #1
    add x5, x5, #1
    sub w8, w8, #1
    b 3b
4:  lsl w4, w4, #1
    add w7, w7, #1
    cmp w7, #10
    b.lo 2b
    mov w0, #0

.Lhbl_ret:
    ldp x21, x22, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// .Lhuff_decode(x0=br, x1=htab) -> w0=sym or -1 (slow path for codes > 9 bits)
.Lhuff_decode:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0
    mov x24, x1
    mov w25, #0
    mov w26, #0
    mov w14, #0
    mov x15, #1
1:  mov x0, x23                 // .Lbr_get clobbers only x0..x8 (#834)
    mov w1, #1
    bl .Lbr_get
    tbnz w0, #31, 4f
    orr w25, w25, w0
    ldrh w9, [x24, x15, lsl #1]
    sub w10, w25, w9
    cmp w10, w26
    b.lt 2f
    add w14, w14, w9
    add w26, w26, w9
    lsl w26, w26, #1
    lsl w25, w25, #1
    add x15, x15, #1
    cmp x15, #16
    b.lo 1b
4:  mov w0, #-1
    b 3f
2:  sub w10, w25, w26
    add w10, w14, w10
    add x11, x24, #32
    ldrh w0, [x11, x10, lsl #1]
3:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// pe_inflate_raw(x0=src, x1=slen, x2=dst, x3=dcap) -> x0=out_len or -1, x1=in_consumed
pe_inflate_raw:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x28, [sp, #64]
    // Stack layout (6528 bytes):
    //   [sp+0..39]:       br (40B)
    //   [sp+48..719]:     lh (672B)
    //   [sp+720..1391]:   dh (672B)
    //   [sp+1392..2063]:  ch (672B)
    //   [sp+2064..2383]:  lens[320]
    //   [sp+2384..2407]:  cl[24]
    //   [sp+2408]:        bfinal, [sp+2416]: hlit, [sp+2424]: hdist
    //   [sp+2432..4479]:  lh_lut[512] (2048B)
    //   [sp+4480..6527]:  dh_lut[512] (2048B)
    sub sp, sp, #4096
    sub sp, sp, #2432
    str x0, [sp, #0]
    str xzr, [sp, #8]
    str x1, [sp, #16]
    str xzr, [sp, #24]
    str wzr, [sp, #32]
    mov x23, x2                 // dst
    mov x24, x3                 // dcap
    mov x25, #0                 // out_pos

.Linf_blk:
    mov x0, sp
    mov w1, #1
    bl .Lbr_get
    tbnz w0, #31, .Linf_err
    str x0, [sp, #2408]         // bfinal
    mov x0, sp
    mov w1, #2
    bl .Lbr_get
    cmp w0, #0
    b.eq .Linf_stored
    cmp w0, #1
    b.eq .Linf_fixed
    cmp w0, #2
    b.eq .Linf_dyn
    b .Linf_err

.Linf_stored:
    ldr w1, [sp, #32]
    and w1, w1, #7
    cbz w1, 1f
    mov x0, sp
    bl .Lbr_get
1:  mov x0, sp
    mov w1, #16
    bl .Lbr_get
    tbnz w0, #31, .Linf_err
    mov x26, x0
    mov x0, sp
    mov w1, #16
    bl .Lbr_get
    tbnz w0, #31, .Linf_err
    eor w9, w26, w0
    and w9, w9, #0xffff
    mov w10, #0xffff
    cmp w9, w10
    b.ne .Linf_err
    add x9, x25, x26
    cmp x9, x24
    b.hi .Linf_err
    // Give buffered whole bytes back to br.pos, verify remaining input, then bulk copy (#679)
    ldr x10, [sp, #8]           // br.pos
    ldr w11, [sp, #32]          // br.bits (multiple of 8)
    sub x10, x10, x11, lsr #3   // true byte offset in src
    ldr x9, [sp, #16]           // br.len
    sub x9, x9, x10             // remaining input bytes
    cmp x26, x9
    b.hi .Linf_err
    add x9, x10, x26
    str x9, [sp, #8]            // advance br.pos past stored payload
    str xzr, [sp, #24]          // clear bitbuf
    str wzr, [sp, #32]          // clear bits
    cbz x26, .Linf_blk_next
    ldr x1, [sp, #0]            // br.in
    add x1, x1, x10             // src + true_pos
    add x0, x23, x25            // dst + out_pos
    mov x2, x26
    bl pe_memcpy
    add x25, x25, x26
    b .Linf_blk_next

.Linf_fixed:
    add x9, sp, #2064
    mov x10, #0
1:  mov w11, #8
    cmp x10, #144
    b.lo 2f
    mov w11, #9
    cmp x10, #256
    b.lo 2f
    mov w11, #7
    cmp x10, #280
    b.lo 2f
    mov w11, #8
2:  strb w11, [x9, x10]
    add x10, x10, #1
    cmp x10, #288
    b.lo 1b
    add x0, sp, #48
    add x1, sp, #2064
    mov w2, #288
    add x3, sp, #2432
    mov w4, #1
    bl .Lhuff_build_lut
    add x9, sp, #2064
    mov x10, #0
    mov w11, #5
3:  strb w11, [x9, x10]
    add x10, x10, #1
    cmp x10, #32
    b.lo 3b
    add x0, sp, #720
    add x1, sp, #2064
    mov w2, #32
    add x3, sp, #4096
    add x3, x3, #384            // sp + 4480
    mov w4, #2
    bl .Lhuff_build_lut
    b .Linf_huff_enter

.Linf_dyn:
    mov x0, sp
    mov w1, #5
    bl .Lbr_get
    tbnz w0, #31, .Linf_err
    add x0, x0, #257
    cmp x0, #286                // RFC 1951: HLIT <= 286 (#680)
    b.hi .Linf_err
    str x0, [sp, #2416]
    mov x0, sp
    mov w1, #5
    bl .Lbr_get
    tbnz w0, #31, .Linf_err
    add x0, x0, #1
    cmp x0, #30                 // RFC 1951: HDIST <= 30 (#680)
    b.hi .Linf_err
    str x0, [sp, #2424]
    mov x0, sp
    mov w1, #4
    bl .Lbr_get
    tbnz w0, #31, .Linf_err
    add x26, x0, #4
    add x0, sp, #2384
    mov w1, #0
    mov x2, #24
    bl pe_memset
    mov x27, #0
1:  cmp x27, x26
    b.hs 2f
    mov x0, sp
    mov w1, #3
    bl .Lbr_get
    tbnz w0, #31, .Linf_err
    adr x9, .Lgz_cl_ord
    ldrb w10, [x9, x27]
    add x11, sp, #2384
    strb w0, [x11, x10]
    add x27, x27, #1
    b 1b
2:  add x0, sp, #1392
    add x1, sp, #2384
    mov w2, #19
    mov w3, #0                  // code-length table must be complete (#680)
    bl .Lhuff_build
    tbnz w0, #31, .Linf_err
    ldr x9, [sp, #2416]
    ldr x10, [sp, #2424]
    add x26, x9, x10
    cmp x26, #320
    b.hi .Linf_err
    mov x27, #0
3:  cmp x27, x26
    b.hs 7f
    mov x0, sp
    add x1, sp, #1392
    bl .Lhuff_decode
    cmp w0, #0
    b.lt .Linf_err
    cmp w0, #16
    b.hs 4f
    add x9, sp, #2064
    strb w0, [x9, x27]
    add x27, x27, #1
    b 3b
4:  mov w28, #0
    cmp w0, #16
    b.ne 5f
    cbz x27, .Linf_err
    add x9, sp, #2064
    sub x10, x27, #1
    ldrb w28, [x9, x10]
    mov x0, sp
    mov w1, #2
    bl .Lbr_get
    tbnz w0, #31, .Linf_err
    add x9, x0, #3
    b 6f
5:  cmp w0, #17
    b.ne 51f
    mov x0, sp
    mov w1, #3
    bl .Lbr_get
    tbnz w0, #31, .Linf_err
    add x9, x0, #3
    b 6f
51: mov x0, sp
    mov w1, #7
    bl .Lbr_get
    tbnz w0, #31, .Linf_err
    add x9, x0, #11
6:  add x10, x27, x9
    cmp x10, x26
    b.hi .Linf_err
    add x11, sp, #2064
61: cbz x9, 3b
    strb w28, [x11, x27]
    add x27, x27, #1
    sub x9, x9, #1
    b 61b
7:  // End-of-block symbol (256) must have non-zero code length
    add x9, sp, #2064
    ldrb w10, [x9, #256]
    cbz w10, .Linf_err
    add x0, sp, #48
    add x1, sp, #2064
    ldr w2, [sp, #2416]
    add x3, sp, #2432
    mov w4, #1
    bl .Lhuff_build_lut
    tbnz w0, #31, .Linf_err
    add x0, sp, #720
    add x1, sp, #2064
    ldr x9, [sp, #2416]
    add x1, x1, x9
    ldr w2, [sp, #2424]
    add x3, sp, #4096
    add x3, x3, #384
    mov w4, #2
    bl .Lhuff_build_lut
    tbnz w0, #31, .Linf_err

.Linf_huff_enter:
    // Load hot BitReader state into registers!
    // x21 = in_cur, x22 = in_end, x26 = bitbuf, w27 = bits, x28 = lh_lut (dh_lut = x28 + 2048)
    ldr x9, [sp, #0]            // in_base
    ldr x10, [sp, #8]           // pos
    ldr x11, [sp, #16]          // len
    add x21, x9, x10            // in_cur
    add x22, x9, x11            // in_end
    ldr x26, [sp, #24]          // bitbuf
    ldr w27, [sp, #32]          // bits
    add x28, sp, #2432          // lh_lut

.Linf_huff_loop:
    // Inline 64-bit BitReader refill (ensures bits >= 56 whenever >= 8 bytes remain!)
    cmp w27, #32
    b.hs .Linf_got_bits
    add x9, x21, #8
    cmp x9, x22
    b.hi .Linf_refill_tail
    ldr x0, [x21]
    lsl x0, x0, x27
    orr x26, x26, x0
    mov w1, #63
    sub w1, w1, w27
    lsr w1, w1, #3              // bytes = (63 - bits) >> 3
    add x21, x21, x1
    add w27, w27, w1, lsl #3
    b .Linf_got_bits
.Linf_refill_tail:
    cmp w27, #56
    b.hi .Linf_got_bits
    cmp x21, x22
    b.hs .Linf_got_bits
    ldrb w0, [x21], #1
    lsl x0, x0, x27
    orr x26, x26, x0
    add w27, w27, #8
    b .Linf_refill_tail

.Linf_got_bits:
    // 1-lookup 9-bit flat Huffman decode for literal/length!
    and w0, w26, #511
    ldr w1, [x28, x0, lsl #2]
    tbnz w1, #31, .Linf_slow_lit
    and w2, w1, #0xff
    subs w27, w27, w2
    b.lo .Linf_err
    lsr x26, x26, x2
    lsr w0, w1, #8              // sym
.Linf_lit_dec:
    cmp w0, #256
    b.eq .Linf_blk_sync_next
    b.hi .Linf_match
    cmp x25, x24
    b.hs .Linf_err
    strb w0, [x23, x25]
    add x25, x25, #1
    b .Linf_huff_loop

.Linf_slow_lit:
    ldr x9, [sp, #0]
    sub x10, x21, x9
    str x10, [sp, #8]
    str x26, [sp, #24]
    str w27, [sp, #32]
    mov x0, sp
    add x1, sp, #48
    bl .Lhuff_decode
    ldr x9, [sp, #0]
    ldr x10, [sp, #8]
    add x21, x9, x10
    ldr x26, [sp, #24]
    ldr w27, [sp, #32]
    cmp w0, #0
    b.lt .Linf_err
    b .Linf_lit_dec

.Linf_match:
    sub w12, w0, #257
    cmp w12, #29
    b.hs .Linf_err
    adr x9, .Lgz_len_base
    ldrh w13, [x9, x12, lsl #1] // mlen base
    adr x9, .Lgz_len_ext
    ldrb w1, [x9, x12]          // len extra bits (0..5)
    cbz w1, 2f
    subs w27, w27, w1
    b.lo .Linf_err
    mov x2, #1
    lsl x2, x2, x1
    sub x2, x2, #1
    and x3, x26, x2
    lsr x26, x26, x1
    add w13, w13, w3            // mlen
2:  // Ensure >= 28 bits for dist huff (<=15) + dist extra (<=13)!
    cmp w27, #28
    b.hs 25f
    add x9, x21, #8
    cmp x9, x22
    b.hi 22f
    ldr x0, [x21]
    lsl x0, x0, x27
    orr x26, x26, x0
    mov w1, #63
    sub w1, w1, w27
    lsr w1, w1, #3
    add x21, x21, x1
    add w27, w27, w1, lsl #3
    b 25f
22: cmp w27, #56
    b.hi 25f
    cmp x21, x22
    b.hs 25f
    ldrb w0, [x21], #1
    lsl x0, x0, x27
    orr x26, x26, x0
    add w27, w27, #8
    b 22b
25: // 1-lookup 9-bit flat Huffman decode for distance!
    add x14, x28, #2048         // dh_lut
    and w0, w26, #511
    ldr w1, [x14, x0, lsl #2]
    tbnz w1, #31, .Linf_slow_dist
    and w2, w1, #0xff
    subs w27, w27, w2
    b.lo .Linf_err
    lsr x26, x26, x2
    lsr w0, w1, #8
.Linf_dist_dec:
    cmp w0, #30
    b.hs .Linf_err
    adr x9, .Lgz_dist_base
    ldrh w14, [x9, x0, lsl #1]  // dist base
    adr x9, .Lgz_dist_ext
    ldrb w1, [x9, x0]           // dist extra bits (0..13)
    cbz w1, 3f
    subs w27, w27, w1
    b.lo .Linf_err
    mov x2, #1
    lsl x2, x2, x1
    sub x2, x2, #1
    and x3, x26, x2
    lsr x26, x26, x1
    add w14, w14, w3            // dist
3:  cbz w14, .Linf_err
    cmp x14, x25
    b.hi .Linf_err
    add x9, x25, x13
    cmp x9, x24
    b.hi .Linf_err

    // ULTRA-FAST 16-byte NEON Match Copy (when dist >= 16 and 16B slack available)!
    add x10, x23, x25           // dst_ptr
    sub x11, x10, x14           // src_ptr
    add x9, x9, #16
    cmp x9, x24
    b.hi .Linf_copy_byte
    cmp x14, #16
    b.lo .Linf_copy_small_dist
    // Fast 16B overshoot loop (libdeflate technique)
    mov x12, x13                // rem
    add x25, x25, x13
4:  ldr q0, [x11], #16
    str q0, [x10], #16
    subs x12, x12, #16
    b.gt 4b
    b .Linf_huff_loop

.Linf_copy_small_dist:
    cmp x14, #1
    b.ne .Linf_copy_byte
    ldrb w0, [x11]
    dup v0.16b, w0
    mov x12, x13
    add x25, x25, x13
45: str q0, [x10], #16
    subs x12, x12, #16
    b.gt 45b
    b .Linf_huff_loop

.Linf_copy_byte:
    cbz w13, .Linf_huff_loop
    ldrb w0, [x11], #1
    strb w0, [x10], #1
    add x25, x25, #1
    sub w13, w13, #1
    b .Linf_copy_byte

.Linf_slow_dist:
    stp x13, xzr, [sp, #-16]!
    ldr x9, [sp, #16]           // br.in (shifted by 16!)
    sub x10, x21, x9
    str x10, [sp, #24]
    str x26, [sp, #40]
    str w27, [sp, #48]
    add x0, sp, #16
    add x1, sp, #736            // dh at sp_orig + 720 (sp + 736) (#834)
    bl .Lhuff_decode
    ldr x9, [sp, #16]
    ldr x10, [sp, #24]
    add x21, x9, x10
    ldr x26, [sp, #40]
    ldr w27, [sp, #48]
    ldp x13, xzr, [sp], #16
    cmp w0, #0
    b.lt .Linf_err
    b .Linf_dist_dec

.Linf_blk_sync_next:
    ldr x9, [sp, #0]
    sub x10, x21, x9
    str x10, [sp, #8]
    str x26, [sp, #24]
    str w27, [sp, #32]
.Linf_blk_next:
    ldr x9, [sp, #2408]
    cbz x9, .Linf_blk
    mov x0, x25
    ldr x1, [sp, #8]            // br.pos
    ldr w9, [sp, #32]           // br.bits
    sub x1, x1, x9, lsr #3      // in_consumed = pos - (bits >> 3)
    b .Linf_done
.Linf_err:
    mov x0, #-1
    mov x1, #0
.Linf_done:
    add sp, sp, #4096
    add sp, sp, #2432
    ldp x27, x28, [sp, #64]
    ldp x25, x26, [sp, #48]
    ldp x23, x24, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// Dispatch Handlers for Ops 20..24 (gzip.*)
// ============================================================================
.Lpe_op_gzip_crc32:
    ldr x0, [x19, #0]
    ldr x1, [x19, #8]
    bl pe_crc32_raw
    uxtw x0, w0
    b .Lpe_ret

.Lpe_op_gzip_deflate:
    ldr x0, [x19, #0]
    ldr x1, [x19, #8]
    ldr x2, [x19, #16]
    ldr x3, [x19, #24]
    bl pe_deflate_raw
    b .Lpe_ret

.Lpe_op_gzip_inflate:
    ldr x0, [x19, #0]
    ldr x1, [x19, #8]
    ldr x2, [x19, #16]
    ldr x3, [x19, #24]
    bl pe_inflate_raw
    b .Lpe_ret

.Lpe_op_gzip_comp:
    ldr x23, [x19, #0]          // src
    ldr x24, [x19, #8]          // slen
    ldr x25, [x19, #16]         // dst
    ldr x26, [x19, #24]         // dcap
    cmp x26, #18
    b.lo .Lpe_ret_neg1
    // RFC 1952 header: 1f 8b 08 00 00 00 00 00 00 ff
    mov w9, #0x8b1f
    strh w9, [x25, #0]
    mov w9, #0x0008
    strh w9, [x25, #2]
    str wzr, [x25, #4]
    mov w9, #0xff00
    strh w9, [x25, #8]
    mov x0, x23
    mov x1, x24
    add x2, x25, #10
    sub x3, x26, #18
    bl pe_deflate_raw
    cmp x0, #0
    b.lt .Lpe_ret
    mov x27, x0                 // dlen
    mov x0, x23
    mov x1, x24
    bl pe_crc32_raw
    add x9, x25, #10
    add x9, x9, x27
    str w0, [x9, #0]
    str w24, [x9, #4]
    add x0, x27, #18
    b .Lpe_ret

.Lpe_op_gzip_decomp:
    ldr x23, [x19, #0]          // cur_src
    ldr x9,  [x19, #8]          // slen
    add x24, x23, x9            // src_end
    ldr x25, [x19, #16]         // cur_dst
    ldr x26, [x19, #24]         // rem_dcap
.Lgz_dec_member:
    sub x11, x24, x23           // rem_src
    cmp x11, #18
    b.lo .Lpe_ret_neg1
    ldrb w9, [x23, #0]
    cmp w9, #0x1f
    b.ne .Lpe_ret_neg1
    ldrb w9, [x23, #1]
    cmp w9, #0x8b
    b.ne .Lpe_ret_neg1
    ldrb w9, [x23, #2]
    cmp w9, #0x08
    b.ne .Lpe_ret_neg1
    ldrb w27, [x23, #3]         // flags
    mov x28, #10                // off
    tbz w27, #2, 1f             // FEXTRA
    add x9, x28, #2
    cmp x9, x11
    b.hi .Lpe_ret_neg1
    ldrh w10, [x23, x28]
    add x28, x28, #2
    add x28, x28, x10
1:  tbz w27, #3, 2f             // FNAME
    11: cmp x28, x11
    b.hs .Lpe_ret_neg1
    ldrb w9, [x23, x28]
    add x28, x28, #1
    cbnz w9, 11b
2:  tbz w27, #4, 3f             // FCOMMENT
    21: cmp x28, x11
    b.hs .Lpe_ret_neg1
    ldrb w9, [x23, x28]
    add x28, x28, #1
    cbnz w9, 21b
3:  tbz w27, #1, 4f             // FHCRC
    add x28, x28, #2
4:  add x9, x28, #8
    cmp x9, x11
    b.hi .Lpe_ret_neg1
    add x0, x23, x28
    sub x1, x11, x28
    sub x1, x1, #8
    mov x2, x25
    mov x3, x26
    bl pe_inflate_raw           // -> x0 = member_out_len, x1 = in_consumed
    cmp x0, #0
    b.lt .Lpe_ret
    mov x27, x0                 // member_out_len
    add x28, x23, x28
    add x28, x28, x1            // trailer_ptr = cur_src + off + in_consumed
    ldr w10, [x28, #4]          // exp_sz
    cmp w10, w27
    b.ne .Lpe_ret_neg1
    mov x0, x25
    mov x1, x27
    bl pe_crc32_raw
    ldr w10, [x28, #0]          // exp_crc
    cmp w0, w10
    b.ne .Lpe_ret_neg1
    add x23, x28, #8            // cur_src = trailer_ptr + 8
    add x25, x25, x27           // cur_dst += member_out_len
    sub x26, x26, x27           // rem_dcap -= member_out_len
.Lgz_dec_pad:
    cmp x23, x24
    b.hs .Lgz_dec_done
    ldrb w9, [x23]
    cbnz w9, .Lgz_dec_member
    add x23, x23, #1
    b .Lgz_dec_pad
.Lgz_dec_done:
    ldr x9, [x19, #16]
    sub x0, x25, x9             // total_out
    b .Lpe_ret

// ============================================================================
// 3. Zero-Libc DNS Resolver (RFC 1035) & IPv6 TCP/UDP Sockets (AF_INET6)
// ============================================================================
// pe_parse_ipv4(x0=str, x1=out4) -> x0=1 ok, 0 fail (decimal octets; rejects leading zeros, #676)
pe_parse_ipv4:
    cbz x0, 8f
    mov x2, #0                  // part 0..3
    mov w3, #0                  // val
    mov w4, #0                  // digits
1:  ldrb w5, [x0], #1
    sub w6, w5, #'0'
    cmp w6, #9
    b.hi 2f
    cbz w4, 11f
    cbz w3, 8f                  // reject leading zero (e.g. "01")
11: mov w7, #10
    mul w3, w3, w7
    add w3, w3, w6
    cmp w3, #255
    b.hi 8f
    add w4, w4, #1
    b 1b
2:  cmp w5, #'.'
    b.eq 3f
    cbnz w5, 8f
3:  cbz w4, 8f
    cmp x2, #4
    b.hs 8f
    strb w3, [x1, x2]
    add x2, x2, #1
    mov w3, #0
    mov w4, #0
    cbnz w5, 1b
    cmp x2, #4
    cset x0, eq
    ret
8:  mov x0, #0
    ret

// pe_parse_ipv6(x0=str, x1=out16) -> x0=1 ok, 0 fail (handles ::, ::1, full/compressed, embedded IPv4 #676)
pe_parse_ipv6:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    // [sp+16..31]: head[8], [sp+32..47]: tail[8], [sp+48..51]: ip4, [sp+56..87]: saved x1..x4
    cbz x0, .Lp6_fail
    ldrb w9, [x0]
    cbz w9, .Lp6_fail
    mov x2, #0                  // nh
    mov x3, #0                  // nt
    mov x4, #0                  // has_dcolon
    cmp w9, #':'
    b.ne .Lp6_loop
    ldrb w10, [x0, #1]
    cmp w10, #':'
    b.ne .Lp6_fail
    mov x4, #1
    add x0, x0, #2
    ldrb w9, [x0]
    cbnz w9, .Lp6_loop
    stp xzr, xzr, [x1]
    mov x0, #1
    b .Lp6_ret
.Lp6_loop:
    ldrb w9, [x0]
    cbz w9, .Lp6_build
    cmp w9, #':'
    b.eq .Lp6_fail
    mov x7, x0                  // start of current group (for embedded IPv4 fallback)
    mov w5, #0                  // val
    mov w6, #0                  // digits
1:  ldrb w9, [x0]
    cbz w9, 2f
    cmp w9, #':'
    b.eq 2f
    cmp w9, #'.'
    b.eq .Lp6_ipv4
    mov w10, w9
    sub w11, w10, #'0'
    cmp w11, #9
    b.ls 11f
    orr w11, w10, #0x20
    sub w11, w11, #'a'
    cmp w11, #5
    b.hi .Lp6_fail
    add w11, w11, #10
11: cmp w6, #4
    b.hs .Lp6_fail
    lsl w5, w5, #4
    orr w5, w5, w11
    add w6, w6, #1
    add x0, x0, #1
    b 1b
.Lp6_ipv4:
    // Embedded IPv4 tail (RFC 4291 §2.2, #676): parse x7 as IPv4 into [sp+48..51]
    stp x1, x2, [sp, #56]
    stp x3, x4, [sp, #72]
    mov x0, x7
    add x1, sp, #48
    bl pe_parse_ipv4
    mov x14, x0
    ldp x1, x2, [sp, #56]
    ldp x3, x4, [sp, #72]
    cbz x14, .Lp6_fail
    ldrb w9,  [sp, #48]
    ldrb w10, [sp, #49]
    orr w5, w10, w9, lsl #8     // high 16-bit group
    ldrb w9,  [sp, #50]
    ldrb w10, [sp, #51]
    orr w6, w10, w9, lsl #8     // low 16-bit group
    cbnz x4, 12f
    cmp x2, #6
    b.hi .Lp6_fail
    add x12, sp, #16
    strh w5, [x12, x2, lsl #1]
    add x2, x2, #1
    strh w6, [x12, x2, lsl #1]
    add x2, x2, #1
    b .Lp6_build
12: cmp x3, #6
    b.hi .Lp6_fail
    add x12, sp, #32
    strh w5, [x12, x3, lsl #1]
    add x3, x3, #1
    strh w6, [x12, x3, lsl #1]
    add x3, x3, #1
    b .Lp6_build
2:  cbz w6, .Lp6_fail
    cbnz x4, 3f
    cmp x2, #8
    b.hs .Lp6_fail
    add x12, sp, #16
    strh w5, [x12, x2, lsl #1]
    add x2, x2, #1
    b 4f
3:  cmp x3, #8
    b.hs .Lp6_fail
    add x12, sp, #32
    strh w5, [x12, x3, lsl #1]
    add x3, x3, #1
4:  ldrb w9, [x0]
    cmp w9, #':'
    b.ne .Lp6_loop
    add x0, x0, #1
    ldrb w9, [x0]
    cbz w9, .Lp6_fail
    cmp w9, #':'
    b.ne .Lp6_loop
    cbnz x4, .Lp6_fail
    mov x4, #1
    add x0, x0, #1
    b .Lp6_loop
.Lp6_build:
    cbnz x4, 5f
    cmp x2, #8
    b.ne .Lp6_fail
    b 6f
5:  add x9, x2, x3
    cmp x9, #7
    b.hi .Lp6_fail
6:  stp xzr, xzr, [x1]
    add x12, sp, #16
    mov x9, #0
7:  cmp x9, x2
    b.hs 8f
    ldrh w10, [x12, x9, lsl #1]
    rev16 w10, w10
    strh w10, [x1, x9, lsl #1]
    add x9, x9, #1
    b 7b
8:  add x12, sp, #32
    mov x9, #0
    mov x11, #8
    sub x11, x11, x3
9:  cmp x9, x3
    b.hs 10f
    ldrh w10, [x12, x9, lsl #1]
    rev16 w10, w10
    add x13, x11, x9
    strh w10, [x1, x13, lsl #1]
    add x9, x9, #1
    b 9b
10: mov x0, #1
    b .Lp6_ret
.Lp6_fail:
    mov x0, #0
.Lp6_ret:
    ldp x29, x30, [sp], #96
    ret

// pe_make_sa6(x0=sa28, x1=ip16, w2=port) — builds Darwin/FreeBSD or Linux sockaddr_in6
pe_make_sa6:
    stp xzr, xzr, [x0, #0]
    str xzr, [x0, #16]
    str wzr, [x0, #24]
    cbz x22, 1f
    mov w9, #28
    strb w9, [x0, #0]
    mov w9, #30                 // Darwin AF_INET6
    mov w10, #28                // FreeBSD AF_INET6
    cmp x22, #2
    csel w9, w10, w9, eq
    strb w9, [x0, #1]
    b 2f
1:  mov w9, #10                 // Linux AF_INET6
    strh w9, [x0, #0]
2:  rev16 w9, w2
    strh w9, [x0, #2]
    ldr x10, [x1, #0]
    ldr x11, [x1, #8]
    str x10, [x0, #8]
    str x11, [x0, #16]
    ret

// pe_load_env_dns(x0=out_ip4_ptr, x1=out_port_u16_ptr) -> x0=1 if valid LUMA_DNS_SERVER found, 0 otherwise (#64)
// Reads the process environment directly via OS syscalls (Linux /proc/self/environ, Darwin KERN_PROCARGS2,
// FreeBSD KERN_PROC_ENV) and parses LUMA_DNS_SERVER=<ipv4>[:<port>] (default port 53).
pe_load_env_dns:
    sub sp, sp, #160
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..79]: mib[4], [sp+80..87]: sz, [sp+104..107]: tmp_ip4, [sp+112..143]: tok[32]
    mov x23, x0                 // out_ip4_ptr
    mov x24, x1                 // out_port_u16_ptr
    mov x25, #0                 // buf
    mov x28, #0                 // alloc_sz

    cmp x22, #3
    b.hs .Lenv_ret0
    cbnz x22, .Lenv_bsd

    // Linux (x22 == 0): openat(AT_FDCWD, "/proc/self/environ", O_RDONLY, 0)
    mov x0, #-100
    adr x1, .Ldns_proc_environ
    mov x2, #0
    mov x3, #0
    mov x8, #56                 // Linux openat
    svc #0
    cmp x0, #0
    b.lt .Lenv_ret0
    mov x26, x0                 // fd

    // mmap(0, 131072, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS, -1, 0)
    mov x28, #0x20000
    mov x0, #0
    mov x1, x28
    mov x2, #3
    mov x3, #0x22
    mov x4, #-1
    mov x5, #0
    mov x8, #222                // Linux mmap
    svc #0
    cmn x0, #4095
    b.hs .Lenv_lin_close_fail
    cbz x0, .Lenv_lin_close_fail
    mov x25, x0                 // buf

    mov x27, #0                 // total_read = 0
.Lenv_lin_rd:
    sub x2, x28, x27
    cbz x2, .Lenv_lin_rd_done
    mov x0, x26                 // fd
    add x1, x25, x27
    mov x8, #63                 // Linux read
    svc #0
    cmn x0, #4                  // EINTR?
    b.eq .Lenv_lin_rd
    cmp x0, #0
    b.le .Lenv_lin_rd_done
    add x27, x27, x0
    b .Lenv_lin_rd
.Lenv_lin_rd_done:
    mov x0, x26
    mov x8, #57                 // Linux close
    svc #0
    cbz x27, .Lenv_unmap_fail
    mov x26, x25                // p = buf
    add x27, x25, x27           // end = buf + total_read
    b .Lenv_scan

.Lenv_lin_close_fail:
    mov x0, x26
    mov x8, #57                 // Linux close
    svc #0
    b .Lenv_ret0

.Lenv_bsd:
    // Darwin (x22 == 1) / FreeBSD (x22 == 2): getpid() -> sysctl
    mov x16, #20                // Darwin/FreeBSD getpid
    bl pe_syscall6
    cmp x0, #0
    b.le .Lenv_ret0
    mov w9, w0                  // pid

    mov w10, #1                 // CTL_KERN
    str w10, [sp, #64]
    cmp x22, #2
    b.eq .Lenv_fbsd_mib
    mov w10, #49                // Darwin KERN_PROCARGS2
    str w10, [sp, #68]
    str w9, [sp, #72]           // pid
    b .Lenv_bsd_qsz
.Lenv_fbsd_mib:
    mov w10, #14                // FreeBSD KERN_PROC
    str w10, [sp, #68]
    mov w10, #35                // FreeBSD KERN_PROC_ENV
    str w10, [sp, #72]
    str w9, [sp, #76]           // pid

.Lenv_bsd_qsz:
    str xzr, [sp, #80]          // sz = 0
    add x0, sp, #64             // mib
    mov x1, #3
    mov x9, #4
    cmp x22, #2
    csel x1, x9, x1, eq         // namelen = 3 (Darwin) or 4 (FreeBSD)
    mov x2, #0                  // oldp = NULL
    add x3, sp, #80             // oldlenp = &sz
    mov x4, #0                  // newp = NULL
    mov x5, #0                  // newlen = 0
    mov x16, #202               // Darwin/FreeBSD __sysctl
    bl pe_syscall6
    cmp x0, #0
    b.lt .Lenv_ret0
    ldr x28, [sp, #80]          // sz
    cbz x28, .Lenv_ret0
    add x28, x28, #4096         // headroom
    mov x9, #16383
    add x28, x28, x9
    bic x28, x28, x9            // align up to 16 KiB
    mov x9, #0x200000           // 2 MiB safety cap
    cmp x28, x9
    b.hi .Lenv_ret0

    // mmap(0, alloc_sz, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANON, -1, 0)
    mov x0, #0
    mov x1, x28
    mov x2, #3
    mov x3, #0x1002
    mov x4, #-1
    mov x5, #0
    mov x16, #197               // Darwin mmap
    mov x9, #477                // FreeBSD mmap
    cmp x22, #2
    csel x16, x9, x16, eq
    bl pe_syscall6
    cmp x0, #0
    b.le .Lenv_ret0
    mov x25, x0                 // buf

    str x28, [sp, #80]          // sz = alloc_sz
    add x0, sp, #64
    mov x1, #3
    mov x9, #4
    cmp x22, #2
    csel x1, x9, x1, eq
    mov x2, x25                 // oldp = buf
    add x3, sp, #80             // oldlenp = &sz
    mov x4, #0
    mov x5, #0
    mov x16, #202               // Darwin/FreeBSD __sysctl
    bl pe_syscall6
    cmp x0, #0
    b.lt .Lenv_unmap_fail
    ldr x9, [sp, #80]           // actual bytes written
    cbz x9, .Lenv_unmap_fail
    cmp x9, x28
    csel x9, x28, x9, hi
    add x27, x25, x9            // end = buf + actual_len
    cmp x22, #2
    b.ne .Lenv_darwin_skip
    mov x26, x25                // FreeBSD KERN_PROC_ENV is directly KEY=VAL\0...
    b .Lenv_scan

.Lenv_darwin_skip:
    // KERN_PROCARGS2 layout: int32_t argc, exec_path\0, \0..., argv[0..argc-1]\0, env[0..]\0
    sub x9, x27, x25
    cmp x9, #8
    b.lo .Lenv_unmap_fail
    ldrsw x10, [x25]            // argc
    cmp x10, #0
    b.lt .Lenv_unmap_fail
    add x26, x25, #4            // p = buf + 4
.Lenv_ds_exec:
    cmp x26, x27
    b.hs .Lenv_unmap_fail
    ldrb w9, [x26]
    cbz w9, .Lenv_ds_pad
    add x26, x26, #1
    b .Lenv_ds_exec
.Lenv_ds_pad:
    cmp x26, x27
    b.hs .Lenv_unmap_fail
    ldrb w9, [x26]
    cbnz w9, .Lenv_ds_args
    add x26, x26, #1
    b .Lenv_ds_pad
.Lenv_ds_args:
    cbz x10, .Lenv_scan
.Lenv_ds_arg_ch:
    cmp x26, x27
    b.hs .Lenv_unmap_fail
    ldrb w9, [x26], #1
    cbnz w9, .Lenv_ds_arg_ch
    sub x10, x10, #1
    b .Lenv_ds_args

.Lenv_scan:
    cmp x26, x27
    b.hs .Lenv_unmap_fail
    ldrb w9, [x26]
    cbz w9, .Lenv_skip_nul
    sub x10, x27, x26
    cmp x10, #16
    b.lo .Lenv_skip_entry
    adr x11, .Ldns_env_key
    mov x12, #0
.Lenv_cmp:
    cmp x12, #16
    b.eq .Lenv_found
    ldrb w13, [x26, x12]
    ldrb w14, [x11, x12]
    cmp w13, w14
    b.ne .Lenv_skip_entry
    add x12, x12, #1
    b .Lenv_cmp
.Lenv_skip_nul:
    add x26, x26, #1
    b .Lenv_scan
.Lenv_skip_entry:
    cmp x26, x27
    b.hs .Lenv_unmap_fail
    ldrb w9, [x26], #1
    cbnz w9, .Lenv_skip_entry
    b .Lenv_scan

.Lenv_found:
    add x26, x26, #16           // skip "LUMA_DNS_SERVER="
.Lenv_val_lws:
    cmp x26, x27
    b.hs .Lenv_unmap_fail
    ldrb w9, [x26]
    cmp w9, #' '
    b.eq .Lenv_val_lws_adv
    cmp w9, #'\t'
    b.ne .Lenv_ip_start
.Lenv_val_lws_adv:
    add x26, x26, #1
    b .Lenv_val_lws

.Lenv_ip_start:
    add x9, sp, #112            // tok[32]
    mov x10, #0
.Lenv_ip_lp:
    cmp x26, x27
    b.hs .Lenv_ip_end
    ldrb w11, [x26]
    cbz w11, .Lenv_ip_end
    cmp w11, #':'
    b.eq .Lenv_ip_end
    cmp w11, #' '
    b.eq .Lenv_ip_end
    cmp w11, #'\t'
    b.eq .Lenv_ip_end
    cmp x10, #16
    b.hs .Lenv_unmap_fail
    strb w11, [x9, x10]
    add x10, x10, #1
    add x26, x26, #1
    b .Lenv_ip_lp

.Lenv_ip_end:
    cbz x10, .Lenv_unmap_fail
    strb wzr, [x9, x10]
    add x0, sp, #112
    add x1, sp, #104            // tmp_ip4
    bl pe_parse_ipv4
    cbz x0, .Lenv_unmap_fail

    mov w12, #53                // default DNS port
    cmp x26, x27
    b.hs .Lenv_val_ok
    ldrb w11, [x26]
    cmp w11, #':'
    b.ne .Lenv_val_trail
    add x26, x26, #1
    mov w12, #0
    mov w13, #0
.Lenv_port_lp:
    cmp x26, x27
    b.hs .Lenv_port_end
    ldrb w11, [x26]
    cbz w11, .Lenv_port_end
    cmp w11, #' '
    b.eq .Lenv_port_end
    cmp w11, #'\t'
    b.eq .Lenv_port_end
    sub w14, w11, #'0'
    cmp w14, #9
    b.hi .Lenv_unmap_fail
    mov w15, #10
    mul w12, w12, w15
    add w12, w12, w14
    mov w15, #65535
    cmp w12, w15
    b.hi .Lenv_unmap_fail
    add w13, w13, #1
    add x26, x26, #1
    b .Lenv_port_lp
.Lenv_port_end:
    cbz w13, .Lenv_unmap_fail
    cbz w12, .Lenv_unmap_fail

.Lenv_val_trail:
    cmp x26, x27
    b.hs .Lenv_val_ok
    ldrb w11, [x26]
    cbz w11, .Lenv_val_ok
    cmp w11, #' '
    b.eq .Lenv_val_trail_adv
    cmp w11, #'\t'
    b.ne .Lenv_unmap_fail
.Lenv_val_trail_adv:
    add x26, x26, #1
    b .Lenv_val_trail

.Lenv_val_ok:
    ldr w9, [sp, #104]
    str w9, [x23]
    cbz x24, .Lenv_unmap_ok
    strh w12, [x24]
.Lenv_unmap_ok:
    mov x0, x25
    mov x1, x28
    mov x8, #215                // Linux munmap
    mov x16, #73                // Darwin/FreeBSD munmap
    bl pe_syscall6
    mov x0, #1
    b .Lenv_done

.Lenv_unmap_fail:
    mov x0, x25
    mov x1, x28
    mov x8, #215                // Linux munmap
    mov x16, #73                // Darwin/FreeBSD munmap
    bl pe_syscall6
.Lenv_ret0:
    mov x0, #0
.Lenv_done:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #160
    ret

.Ldns_proc_environ:
    .asciz "/proc/self/environ"
.Ldns_env_key:
    .ascii "LUMA_DNS_SERVER="
.p2align 2

// pe_dns_servers(x0=three 32-byte slots) -> x0=past the last configured server.
// Each slot holds a native sockaddr and its length at +28. Read per lookup so
// changes to the host resolver configuration take effect without a restart.
pe_dns_servers:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    sub sp, sp, #4096
    sub sp, sp, #32             // extra byte for EOF check, IP scratch at fp-16
    mov x23, x0
    add x24, x0, #96

    // A valid explicit IPv4 override is the only server in this case.
    add x0, x23, #4
    sub x1, x29, #16
    bl pe_load_env_dns
    cbz x0, .Ldns_conf_file
    mov w9, #2
    mov w10, #0x0210
    cmp x22, #0
    csel w9, w9, w10, eq
    strh w9, [x23]
    ldurh w9, [x29, #-16]
    rev16 w9, w9
    strh w9, [x23, #2]
    str xzr, [x23, #8]
    mov w9, #16
    str w9, [x23, #28]
    add x23, x23, #32
    b .Ldns_conf_done
.Ldns_conf_file:
    adr x0, .Ldns_resolv_path
    mov x1, #0
    mov x2, #0
    mov x16, #5                 // Darwin/FreeBSD open(path, O_RDONLY, 0)
    cbnz x22, 1f
    mov x1, x0
    mov x0, #-100               // AT_FDCWD
    mov x3, #0
    mov x8, #56                 // Linux openat
1:  bl pe_syscall6
    cmp x0, #0
    b.lt .Ldns_conf_done
    mov x25, x0                 // fd
    mov x26, #0                 // bytes read
    mov x27, #4097
.Ldns_conf_read:
    mov x0, x25
    add x1, sp, x26
    sub x2, x27, x26
    mov x8, #63
    mov x16, #3
    bl pe_syscall6
    cmn x0, #4                  // EINTR
    b.eq .Ldns_conf_read
    cmp x0, #0
    b.lt .Ldns_conf_error
    b.eq .Ldns_conf_eof
    add x26, x26, x0
    cmp x26, x27
    b.lo .Ldns_conf_read
    // File exceeds the limit. Only consider complete lines in the first 4 KiB.
    mov x26, #4096
    b .Ldns_conf_close
.Ldns_conf_error:
    mov x26, #0
    b .Ldns_conf_close
.Ldns_conf_eof:
    mov w9, #10                 // include a final line without a newline
    strb w9, [sp, x26]
    add x26, x26, #1
.Ldns_conf_close:
    mov x0, x25
    mov x8, #57
    mov x16, #6
    bl pe_syscall6
    mov x25, sp                 // cursor
    add x26, sp, x26            // end of input

.Ldns_conf_line:
    mov x27, x25                // line start
    mov x28, x25                // end excluding comments and trailing whitespace
.Ldns_conf_char:
    cmp x25, x26
    b.hs .Ldns_conf_done
    ldrb w9, [x25], #1
    cmp w9, #10
    b.eq .Ldns_conf_parse
    cmp w9, #'#'
    b.eq .Ldns_conf_comment
    cmp w9, #';'
    b.eq .Ldns_conf_comment
    cbz w9, .Ldns_conf_invalid
    cmp w9, #' '
    b.eq .Ldns_conf_char
    cmp w9, #9
    b.eq .Ldns_conf_char
    cmp w9, #13
    b.eq .Ldns_conf_char
    mov x28, x25
    b .Ldns_conf_char
.Ldns_conf_invalid:
    mov x28, x27                // discard line with embedded NUL
.Ldns_conf_comment:
    cmp x25, x26
    b.hs .Ldns_conf_done
    ldrb w9, [x25], #1
    cmp w9, #10
    b.ne .Ldns_conf_comment
.Ldns_conf_parse:
    strb wzr, [x28]
    bl .Ldns_conf_spaces
    adr x10, .Ldns_nameserver
1:  ldrb w11, [x10], #1
    cbz w11, 2f
    cmp w9, w11
    b.ne .Ldns_conf_line
    ldrb w9, [x27, #1]!
    b 1b
2:  mov x28, x27
    bl .Ldns_conf_spaces
    cmp x27, x28
    b.eq .Ldns_conf_line        // require whitespace after "nameserver"

    // Parse the entire remaining string to reject extra tokens.
    mov x0, x27
    sub x1, x29, #16
    bl pe_parse_ipv4
    cbz x0, .Ldns_conf_ipv6
    mov w9, #2                  // Linux AF_INET
    mov w10, #0x0210            // Darwin/FreeBSD sin_len, sin_family
    cmp x22, #0
    csel w9, w9, w10, eq
    movk w9, #0x3500, lsl #16   // port 53, network byte order
    str w9, [x23]
    ldur w9, [x29, #-16]
    str w9, [x23, #4]
    str xzr, [x23, #8]
    mov w9, #16
    b .Ldns_conf_append
.Ldns_conf_ipv6:
    mov x0, x27
    sub x1, x29, #16
    bl pe_parse_ipv6
    cbz x0, .Ldns_conf_line
    mov x0, x23
    sub x1, x29, #16
    mov w2, #53
    bl pe_make_sa6
    mov w9, #28
.Ldns_conf_append:
    str w9, [x23, #28]
    add x23, x23, #32
    cmp x23, x24
    b.lo .Ldns_conf_line
.Ldns_conf_done:
    mov x0, x23
    mov sp, x29
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

.Ldns_conf_spaces:
    ldrb w9, [x27]
    cmp w9, #' '
    b.eq 1f
    cmp w9, #9
    b.eq 1f
    cmp w9, #13
    b.ne 2f
1:  add x27, x27, #1
    b .Ldns_conf_spaces
2:  ret

.Ldns_resolv_path:
    .asciz "/etc/resolv.conf"
.Ldns_nameserver:
    .asciz "nameserver"
.p2align 2

// pe_dns_query(x0=host, w1=qtype(1=A,28=AAAA), x2=out_ip) -> x0=1 ok, 0 fail
pe_dns_query:
    sub sp, sp, #1200
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..575]: pkt(512B), [sp+576..1087]: resp(512B)
    // [sp+1088..1183]: three sockaddr slots, [sp+1184]: attempts left
    mov x23, x0                 // host
    mov w24, w1                 // qtype
    mov x25, x2                 // out_ip

    // 1. Literal IP fast path (never send IP literals or IPv6 zones to DNS, #676)
    cmp w24, #1
    b.ne 1f
    mov x0, x23
    mov x1, x25
    bl pe_parse_ipv4
    cbnz x0, .Ldns_ok
    mov x0, x23
    add x1, sp, #64
    bl pe_parse_ipv6
    cbnz x0, .Ldns_fail
    b 15f
1:  mov x0, x23
    mov x1, x25
    bl pe_parse_ipv6
    cbnz x0, .Ldns_ok
    mov x0, x23
    add x1, sp, #64
    bl pe_parse_ipv4
    cbnz x0, .Ldns_fail
15: // Reject text containing ':' or '%' (IPv6 zone / malformed IPv6) without DNS (#676)
    mov x9, x23
16: ldrb w10, [x9], #1
    cbz w10, 2f
    cmp w10, #'%'
    b.eq .Ldns_fail
    cmp w10, #':'
    b.eq .Ldns_fail
    b 16b
2:  // 2. "localhost" / "localhost." fast path
    adr x1, .Ldns_localhost
    mov x0, x23
    mov x9, #0
3:  ldrb w10, [x0, x9]
    ldrb w11, [x1, x9]
    cbz w11, 31f
    cbz w10, 4f
    orr w12, w10, #0x20
    cmp w12, w11
    b.ne 4f
    add x9, x9, #1
    b 3b
31: cbz w10, 315f
    cmp w10, #'.'
    b.ne 4f
    add x12, x9, #1
    ldrb w10, [x0, x12]
    cbnz w10, 4f
315: cmp w24, #1
    b.ne 32f
    mov w9, #0x007f
    movk w9, #0x0100, lsl #16   // 127.0.0.1
    str w9, [x25]
    b .Ldns_ok
32: stp xzr, xzr, [x25]
    mov w9, #1
    strb w9, [x25, #15]         // ::1
    b .Ldns_ok

4:  // 3. Build RFC 1035 UDP DNS query packet in [sp+64]
    add x0, sp, #64
    mov w1, #0
    mov x2, #512
    bl pe_memset
    add x0, sp, #64
    mov x1, #2
    bl pe_getrandom  // random txid
    cbnz x0, .Ldns_fail
    mov w9, #1
    strb w9, [sp, #66]          // RD=1
    strb w9, [sp, #69]          // QDCOUNT=1
    mov x26, #12                // pos
    mov x9, x23                 // s
    ldrb w10, [x9]
    cbz w10, .Ldns_fail
5:  ldrb w10, [x9]
    cbz w10, 6f
    mov x11, x9
51: ldrb w12, [x11]
    cbz w12, 52f
    cmp w12, #'.'
    b.eq 52f
    add x11, x11, #1
    b 51b
52: sub x13, x11, x9            // label len
    cbz x13, .Ldns_fail
    cmp x13, #63
    b.hi .Ldns_fail
    add x14, x26, x13
    cmp x14, #(12 + 255 - 2)   // include length and root octets
    b.hi .Ldns_fail
    add x14, sp, #64
    strb w13, [x14, x26]
    add x26, x26, #1
    add x0, x14, x26
    mov x1, x9
    mov x2, x13
    bl pe_memcpy
    add x26, x26, x13
    mov x9, x11
    ldrb w12, [x9]
    cbz w12, 6f
    add x9, x9, #1
    b 5b
6:  add x14, sp, #64
    strb wzr, [x14, x26]
    add x26, x26, #1
    rev16 w9, w24
    strh w9, [x14, x26]
    add x26, x26, #2
    mov w9, #0x0100             // CLASS IN (be16 1)
    strh w9, [x14, x26]
    add x26, x26, #2

    add x23, sp, #1088
    mov x0, x23
    bl pe_dns_servers
    mov x28, x0                 // exclusive end
    cmp x23, x28
    b.hs .Ldns_fail
    mov w9, #3
    str w9, [sp, #1184]
.Ldns_try:
    ldrb w0, [x23]
    cbz x22, 7f
    ldrb w0, [x23, #1]          // Darwin/FreeBSD family follows length
7:  mov x1, #2                  // SOCK_DGRAM
    mov x2, #0
    mov x8, #198
    mov x16, #97
    bl pe_syscall6
    cmp x0, #0
    b.lt .Ldns_advance
    mov x27, x0
.Ldns_connect:
    mov x0, x27
    mov x1, x23
    ldr w2, [x23, #28]
    mov x8, #203                // Linux connect
    mov x16, #98                // Darwin/FreeBSD connect
    bl pe_syscall6
    cmn x0, #4                  // EINTR?
    b.eq .Ldns_connect
    cmp x0, #0
    b.lt .Ldns_next_try
.Ldns_send:
    mov x0, x27
    add x1, sp, #64
    mov x2, x26
    mov x3, #0
    mov x4, #0                  // connected UDP socket (avoid Darwin EISCONN)
    mov x5, #0
    mov x8, #206                // Linux sendto
    mov x16, #133               // Darwin sendto
    bl pe_syscall6
    cmn x0, #4                  // EINTR?
    b.eq .Ldns_send
    cmp x0, x26
    b.ne .Ldns_next_try

.Ldns_poll:
    // Poll with 1000ms timeout (retry on EINTR = -4)
    str w27, [sp, #576]         // pollfd.fd
    mov w9, #1
    strh w9, [sp, #580]         // POLLIN
    strh wzr, [sp, #582]
    cbz x22, 8f
    add x0, sp, #576
    mov x1, #1
    mov x2, #1000
    mov x16, #230
    bl pe_syscall6
    b 81f
8:  mov x9, #1
    str x9, [sp, #592]
    str xzr, [sp, #600]         // timespec {1, 0}
    add x0, sp, #576
    mov x1, #1
    add x2, sp, #592
    mov x3, #0
    mov x4, #8
    mov x8, #73
    bl pe_syscall6
81: cmn x0, #4                  // EINTR?
    b.eq .Ldns_poll
    cmp x0, #0
    b.le .Ldns_next_try
    ldrh w9, [sp, #582]
    tbz w9, #0, .Ldns_next_try

.Ldns_recv:
    mov x0, x27
    add x1, sp, #576
    mov x2, #512
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #207                // Linux recvfrom
    mov x16, #29                // Darwin recvfrom
    bl pe_syscall6
    cmn x0, #4                  // EINTR?
    b.eq .Ldns_recv
    cmp x0, #12
    b.lt .Ldns_next_try
    ldrh w9, [sp, #64]
    ldrh w10, [sp, #576]
    cmp w9, w10
    b.ne .Ldns_next_try
    // Validate QR == 1 (response, bit 7) and TC == 0 (not truncated, bit 1)
    ldrb w9, [sp, #578]
    tbz w9, #7, .Ldns_next_try
    tbnz w9, #1, .Ldns_next_try
    ldrb w9, [sp, #579]
    and w9, w9, #15
    cmp w9, #2                  // SERVFAIL
    b.eq .Ldns_next_try
    cmp w9, #5                  // REFUSED
    b.eq .Ldns_next_try
    cbnz w9, .Ldns_close_fail   // e.g. NXDOMAIN
    mov x28, x0                 // response length
    mov x0, x27
    mov x8, #57
    mov x16, #6
    bl pe_syscall6
    b .Ldns_parse

.Ldns_next_try:
    mov x0, x27
    mov x8, #57
    mov x16, #6
    bl pe_syscall6
.Ldns_advance:
    ldr w9, [sp, #1184]
    subs w9, w9, #1
    b.eq .Ldns_fail
    str w9, [sp, #1184]
    add x23, x23, #32
    cmp x23, x28
    b.lo .Ldns_try
    add x23, sp, #1088
    b .Ldns_try

.Ldns_parse:
    add x14, sp, #576
    ldrh w9, [x14, #4]
    rev16 w9, w9                // qdcount
    cbz w9, .Ldns_fail          // QDCOUNT must be >= 1
    ldrh w10, [x14, #6]
    rev16 w10, w10              // ancount
    // Verify question echo matches query[12..x26) (case-insensitive QNAME + exact QTYPE/QCLASS)
    cmp x28, x26
    b.lo .Ldns_fail
    add x15, sp, #64            // pkt
    sub x16, x26, #4            // qname_end
    mov x11, #12
85: cmp x11, x16
    b.hs 88f
    ldrb w12, [x15, x11]
    ldrb w13, [x14, x11]
    sub w0, w12, #'A'
    cmp w0, #25
    b.hi 86f
    orr w12, w12, #0x20
86: sub w0, w13, #'A'
    cmp w0, #25
    b.hi 87f
    orr w13, w13, #0x20
87: cmp w12, w13
    b.ne .Ldns_fail
    add x11, x11, #1
    b 85b
88: cmp x11, x26
    b.hs 89f
    ldrb w12, [x15, x11]
    ldrb w13, [x14, x11]
    cmp w12, w13
    b.ne .Ldns_fail
    add x11, x11, #1
    b 88b
89: sub w9, w9, #1
    // Skip any additional questions using shared name-skip helper (#151)
9:  cbz w9, 10f
    bl .Ldns_skip_name
    cmp x11, #0
    b.lt .Ldns_fail
    add x11, x11, #4
    cmp x11, x28
    b.hi .Ldns_fail
    sub w9, w9, #1
    b 9b

10: // Parse answers (handles labels followed by compression pointer, #151)
    cbz w10, .Ldns_fail
    bl .Ldns_skip_name
    cmp x11, #0
    b.lt .Ldns_fail
    add x12, x11, #10
    cmp x12, x28
    b.hi .Ldns_fail
    ldrh w12, [x14, x11]
    rev16 w12, w12              // rtype
    add x13, x11, #2
    ldrh w15, [x14, x13]
    rev16 w15, w15              // rclass
    add x13, x11, #8
    ldrh w13, [x14, x13]
    rev16 w13, w13              // rdlen
    add x11, x11, #10
    add x16, x11, x13
    cmp x16, x28
    b.hi .Ldns_fail
    cmp w15, #1                 // CLASS == IN (1)
    b.ne 103f
    cmp w12, w24
    b.ne 103f
    mov w16, #4
    mov w17, #16
    cmp w24, #1
    csel w16, w16, w17, eq
    cmp w13, w16
    b.ne 103f
    mov x0, x25
    add x1, x14, x11
    mov x2, x13
    bl pe_memcpy
    b .Ldns_ok
103: add x11, x11, x13
    sub w10, w10, #1
    b 10b

// Local helper: skip RFC 1035 domain name (x14=resp, x11=rpos, x28=rn) -> x11=new_rpos or -1
.Ldns_skip_name:
110: cmp x11, x28
    b.hs 113f
    ldrb w12, [x14, x11]
    cbz w12, 111f               // root label (0x00)
    and w13, w12, #0xc0
    cbz w13, 112f               // normal label (00xxxxxx)
    cmp w13, #0xc0
    b.ne 113f                   // reserved label bits (01/10) -> error
    add x11, x11, #2            // compression pointer (11xxxxxx)
    cmp x11, x28
    b.hi 113f
    ret
111: add x11, x11, #1
    ret
112: add x11, x11, #1
    add x11, x11, x12
    cmp x11, x28
    b.hi 113f
    b 110b
113: mov x11, #-1
    ret

.Ldns_close_fail:
    mov x0, x27
    mov x8, #57
    mov x16, #6
    bl pe_syscall6
.Ldns_fail:
    mov x0, #0
    b .Ldns_ret
.Ldns_ok:
    mov x0, #1
.Ldns_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #1200
    ret

.Ldns_localhost:
    .asciz "localhost"
.p2align 2

// Format IPv4 -> allocated string (x0=ip4) -> x0=str
pe_fmt_ipv4_alloc:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    mov x0, #20
    blr x20
    mov x24, x0
    mov x1, x0
    mov x2, #0
1:  cbz x2, 2f
    mov w3, #'.'
    strb w3, [x1], #1
2:  ldrb w3, [x23, x2]
    mov w4, #100
    udiv w5, w3, w4
    cbz w5, 3f
    add w6, w5, #'0'
    strb w6, [x1], #1
    msub w3, w5, w4, w3
    mov w4, #10
    udiv w5, w3, w4
    add w6, w5, #'0'
    strb w6, [x1], #1
    msub w3, w5, w4, w3
    b 4f
3:  mov w4, #10
    udiv w5, w3, w4
    cbz w5, 4f
    add w6, w5, #'0'
    strb w6, [x1], #1
    msub w3, w5, w4, w3
4:  add w3, w3, #'0'
    strb w3, [x1], #1
    add x2, x2, #1
    cmp x2, #4
    b.lo 1b
    strb wzr, [x1]
    mov x0, x24
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// Format IPv6 -> allocated string (x0=ip16) -> x0=str (RFC 5952 §4.2 shortest form, #677)
pe_fmt_ipv6_alloc:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    mov x0, #48
    blr x20
    mov x24, x0
    // Find longest run of consecutive zero 16-bit groups (length >= 2, first wins ties)
    mov x9, #8                  // best_start (8 = none)
    mov x10, #0                 // best_len
    mov x11, #0                 // cur_start
    mov x12, #0                 // cur_len
    mov x2, #0                  // i = 0..7
0:  ldrh w3, [x23, x2, lsl #1]
    cbnz w3, 01f
    cbnz x12, 02f
    mov x11, x2
02: add x12, x12, #1
    cmp x12, x10
    b.ls 03f
    mov x10, x12
    mov x9, x11
    b 03f
01: mov x12, #0
03: add x2, x2, #1
    cmp x2, #8
    b.lo 0b
    cmp x10, #2
    b.hs 1f
    mov x9, #8                  // require at least 2 zero groups to compress
    mov x10, #0
1:  add x13, x9, x10            // best_end = best_start + best_len
    mov x1, x24
    adr x7, .Lpe_hex_tbl
    mov x2, #0
2:  cmp x2, #8
    b.hs 8f
    cmp x2, x9
    b.ne 21f
    mov w3, #':'
    strb w3, [x1], #1
    strb w3, [x1], #1
    add x2, x2, x10
    b 2b
21: cbz x2, 3f
    cmp x2, x13
    b.eq 3f
    mov w3, #':'
    strb w3, [x1], #1
3:  ldrh w3, [x23, x2, lsl #1]
    rev16 w3, w3
    mov w4, #12
    mov w5, #0
4:  lsr w6, w3, w4
    and w6, w6, #15
    cbnz w6, 5f
    cbnz w5, 5f
    cbnz w4, 6f
5:  ldrb w8, [x7, x6]
    strb w8, [x1], #1
    mov w5, #1
6:  subs w4, w4, #4
    b.ge 4b
    add x2, x2, #1
    b 2b
8:  strb wzr, [x1]
    mov x0, x24
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Dispatch Handlers for Ops 25..31 (DNS & IPv6)
// ============================================================================
.Lpe_op_net_resolve:
    sub sp, sp, #16
    ldr x0, [x19, #0]
    mov w1, #1
    mov x2, sp
    bl pe_dns_query
    cbnz x0, 1f
    add sp, sp, #16
    mov x0, #1
    blr x20
    strb wzr, [x0]
    b .Lpe_ret
    1:  mov x0, sp
    bl pe_fmt_ipv4_alloc
    add sp, sp, #16
    b .Lpe_ret

.Lpe_op_net_resolve6:
    sub sp, sp, #16
    ldr x0, [x19, #0]
    mov w1, #28
    mov x2, sp
    bl pe_dns_query
    cbnz x0, 1f
    add sp, sp, #16
    mov x0, #1
    blr x20
    strb wzr, [x0]
    b .Lpe_ret
    1:  mov x0, sp
    bl pe_fmt_ipv6_alloc
    add sp, sp, #16
    b .Lpe_ret

.Lpe_op_net_listen6:
    sub sp, sp, #64
    // [sp+0..15]: ip16, [sp+16..47]: sa28, [sp+48]: one
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_parse_ipv6
    cbz x0, 9f
    mov x0, #10
    mov x9, #30
    cmp x22, #0
    csel x0, x9, x0, ne
    mov x9, #28
    cmp x22, #2
    csel x0, x9, x0, eq
    mov x1, #1
    mov x2, #0
    mov x8, #198
    mov x16, #97
    bl pe_syscall6
    cmp x0, #0
    b.lt 91f
    mov x23, x0
    mov w9, #1
    str w9, [sp, #48]
    mov x0, x23
    mov x1, #1
    mov x9, #0xffff
    cmp x22, #0
    csel x1, x9, x1, ne
    mov x2, #2
    mov x9, #4
    cmp x22, #0
    csel x2, x9, x2, ne
    add x3, sp, #48
    mov x4, #4
    mov x8, #208
    mov x16, #105
    bl pe_syscall6
    mov x0, x23
    mov x1, #6
    mov x2, #1
    add x3, sp, #48
    mov x4, #4
    mov x8, #208
    mov x16, #105
    bl pe_syscall6
    add x0, sp, #16
    mov x1, sp
    ldr w2, [x19, #16]
    bl pe_make_sa6
    mov x0, x23
    add x1, sp, #16
    mov x2, #28
    mov x8, #200
    mov x16, #104
    bl pe_syscall6
    cmp x0, #0
    b.lt 8f
    mov x0, x23
    mov x1, #4096
    mov x8, #201
    mov x16, #106
    bl pe_syscall6
    cmp x0, #0
    b.lt 8f
    mov x0, x23
    add sp, sp, #64
    b .Lpe_ret
8:  mov x24, x0                 // preserve -errno across close (#678)
    mov x0, x23
    mov x8, #57
    mov x16, #6
    bl pe_syscall6
    mov x0, x24
91: add sp, sp, #64
    b .Lpe_ret
9:  add sp, sp, #64
    b .Lpe_ret_neg1

.Lpe_op_net_connect6:
    sub sp, sp, #64
    ldr x0, [x19, #0]
    mov w1, #28
    mov x2, sp
    bl pe_dns_query
    cbz x0, 9f
    mov x0, #10
    mov x9, #30
    cmp x22, #0
    csel x0, x9, x0, ne
    mov x9, #28
    cmp x22, #2
    csel x0, x9, x0, eq
    mov x1, #1
    mov x2, #0
    mov x8, #198
    mov x16, #97
    bl pe_syscall6
    cmp x0, #0
    b.lt 91f
    mov x23, x0
    add x0, sp, #16
    mov x1, sp
    ldr w2, [x19, #16]
    bl pe_make_sa6
    mov x0, x23
    add x1, sp, #16
    mov x2, #28
    mov x8, #203
    mov x16, #98
    bl pe_syscall6
    cmp x0, #0
    b.lt 8f
    mov w9, #1
    str w9, [sp, #48]
    mov x0, x23
    mov x1, #6
    mov x2, #1
    add x3, sp, #48
    mov x4, #4
    mov x8, #208
    mov x16, #105
    bl pe_syscall6
    mov x0, x23
    add sp, sp, #64
    b .Lpe_ret
8:  mov x24, x0                 // preserve -errno across close (#678)
    mov x0, x23
    mov x8, #57
    mov x16, #6
    bl pe_syscall6
    mov x0, x24
91: add sp, sp, #64
    b .Lpe_ret
9:  add sp, sp, #64
    b .Lpe_ret_neg1

.Lpe_op_net_udp_bind6:
    sub sp, sp, #64
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_parse_ipv6
    cbz x0, 9f
    mov x0, #10
    mov x9, #30
    cmp x22, #0
    csel x0, x9, x0, ne
    mov x9, #28
    cmp x22, #2
    csel x0, x9, x0, eq
    mov x1, #2
    mov x2, #0
    mov x8, #198
    mov x16, #97
    bl pe_syscall6
    cmp x0, #0
    b.lt 91f
    mov x23, x0
    mov w9, #1
    str w9, [sp, #48]
    mov x0, x23
    mov x1, #1
    mov x9, #0xffff
    cmp x22, #0
    csel x1, x9, x1, ne
    mov x2, #2
    mov x9, #4
    cmp x22, #0
    csel x2, x9, x2, ne
    add x3, sp, #48
    mov x4, #4
    mov x8, #208
    mov x16, #105
    bl pe_syscall6
    add x0, sp, #16
    mov x1, sp
    ldr w2, [x19, #16]
    bl pe_make_sa6
    mov x0, x23
    add x1, sp, #16
    mov x2, #28
    mov x8, #200
    mov x16, #104
    bl pe_syscall6
    cmp x0, #0
    b.lt 8f
    mov x0, x23
    add sp, sp, #64
    b .Lpe_ret
8:  mov x24, x0                 // preserve -errno across close (#678)
    mov x0, x23
    mov x8, #57
    mov x16, #6
    bl pe_syscall6
    mov x0, x24
91: add sp, sp, #64
    b .Lpe_ret
9:  add sp, sp, #64
    b .Lpe_ret_neg1

.Lpe_op_net_udp_send6:
    // args: [0]=fd, [16]=buf, [32]=len, [48]=host, [64]=port
    sub sp, sp, #48
    ldr x0, [x19, #48]
    mov w1, #28
    mov x2, sp
    bl pe_dns_query
    cbz x0, 9f
    add x0, sp, #16
    mov x1, sp
    ldr w2, [x19, #64]
    bl pe_make_sa6
    ldr x0, [x19, #0]
    ldr x1, [x19, #16]
    ldr x2, [x19, #32]
    mov x3, #0
    add x4, sp, #16
    mov x5, #28
    mov x8, #206
    mov x16, #133
    bl pe_syscall6
    add sp, sp, #48
    b .Lpe_ret
9:  add sp, sp, #48
    b .Lpe_ret_neg1

.Lpe_op_net_udp_recv6:
    // args: [0]=fd, [16]=buf, [24]=cap, [32]=peer (-1 if 2-arg call), [40]=peer_cap
    ldp x9, x10, [x19, #32]
    cmn x9, #1
    b.eq 1f
    cbz x9, 9f
    cmp x10, #28
    b.lo 9f
1:  sub sp, sp, #48
    stp xzr, xzr, [sp, #0]
    stp xzr, xzr, [sp, #16]
    mov w9, #28
    str w9, [sp, #32]
    ldr x0, [x19, #0]
    ldr x1, [x19, #16]
    ldr x2, [x19, #24]
    mov x3, #0
    mov x4, sp
    add x5, sp, #32
    mov x8, #207
    mov x16, #29
    bl pe_syscall6
    cmp x0, #0
    b.lt 2f
    ldr x9, [x19, #32]
    cmn x9, #1
    b.eq 2f
    ldp x10, x11, [sp, #0]
    stp x10, x11, [x9, #0]
    ldr x10, [sp, #16]
    str x10, [x9, #16]
    ldr w10, [sp, #24]
    str w10, [x9, #24]
2:  add sp, sp, #48
    b .Lpe_ret
9:  b .Lpe_ret_neg1

.Lpe_op_net_udp_send_bytes6:
    // args: [0]=fd, [16]=buf, [24]=buf_cap, [32]=len, [48]=peer, [56]=peer_cap
    ldr x0, [x19, #0]
    mov x9, #0x7fffffff
    cmp x0, x9
    b.hi 9f
    ldp x4, x5, [x19, #48]
    cbz x4, 9f
    cmp x5, #28
    b.lo 9f
    ldp x1, x2, [x19, #16]
    ldr x3, [x19, #32]
    cmp x3, #0
    csel x3, x3, xzr, ge
    cmp x3, x2
    csel x2, x3, x2, lo
    mov x3, #0
    mov x9, #0x4000
    cmp x22, #0
    csel x3, x9, x3, eq
    mov x9, #0x20000
    cmp x22, #2
    csel x3, x9, x3, eq
    mov x5, #28
    mov x8, #206
    mov x16, #133
    bl pe_syscall6
    b .Lpe_ret
9:  b .Lpe_ret_neg1
