# compiler/backend/x86_64/prod_ext/gzip_net.s
# 100% Pure x86_64 Assembly: IEEE CRC32, RFC 1951 DEFLATE/INFLATE, RFC 1952 GZIP, DNS & IPv6

# ============================================================================
# 1. IEEE CRC-32 (gzip). The SSE4.2 crc32 instruction uses a different polynomial.
# ============================================================================
.p2align 4
.Lxcrc_tbl:
    .long 0x00000000,0x1db71064,0x3b6e20c8,0x26d930ac,0x76dc4190,0x6b6b51f4,0x4db26158,0x5005713c
    .long 0xedb88320,0xf00f9344,0xd6d6a3e8,0xcb61b38c,0x9b64c2b0,0x86d3d2d4,0xa00ae278,0xbdbdf21c

# For a stride of n bits the two entries are the 33-bit reflections of
# x^(n+32) and x^(n-32) modulo the IEEE generator P = 0x104c11db7.
.Lxcrc_k1024: .quad 0x1e88ef372, 0x14a7fe880
.Lxcrc_k512: .quad 0x154442bd4, 0x1c6e41596
.Lxcrc_k256: .quad 0x0f1da05aa, 0x15a546366
.Lxcrc_k128: .quad 0x1751997d0, 0x0ccaa009e
.Lxcrc_k64:  .quad 0x163cd6124
# Reflected quotient of x^64 / P and reflected P for Barrett reduction.
.Lxcrc_reduce: .quad 0x1f7011641, 0x1db710641

# Advance one 128-bit lane by the stride in xmm7 and combine the next lane.
.macro XCRC_FOLD lane, next
    movaps xmm4, \lane
    pclmulqdq \lane, xmm7, 0x00
    pclmulqdq xmm4, xmm7, 0x11
    pxor \lane, \next
    pxor \lane, xmm4
.endm

# xpe_crc32_raw(rdi=data, rsi=len, r14=runtime BSS) -> eax=crc32
xpe_crc32_raw:
    mov eax, -1
    cmp rsi, 64
    jb .Lxcrc_tail
    # A racing first call can safely repeat detection before this byte is set.
    # The cached byte follows the TLS handle table in the 4096-byte runtime BSS.
    .equ XCRC_ISA, 2048
    movzx r8d, byte ptr [r14 + XCRC_ISA]
    test r8d, r8d
    jnz .Lxcrc_dispatch
    push rbx
    mov r8d, 1                          # Scalar fallback
    mov eax, 1
    cpuid
    test ecx, 1 << 1                    # PCLMULQDQ
    jz .Lxcrc_detected
    inc r8d                             # SSE + PCLMULQDQ
    and ecx, (1 << 27) | (1 << 28)      # OSXSAVE and AVX
    cmp ecx, (1 << 27) | (1 << 28)
    jne .Lxcrc_detected
    xor ecx, ecx
    xgetbv
    and eax, 6                          # OS saves XMM and YMM state
    cmp eax, 6
    jne .Lxcrc_detected
    xor eax, eax
    cpuid
    cmp eax, 7
    jb .Lxcrc_detected
    mov eax, 7
    xor ecx, ecx
    cpuid
    test ebx, 1 << 5                    # AVX2
    jz .Lxcrc_detected
    test ecx, 1 << 10                   # VPCLMULQDQ
    jz .Lxcrc_detected
    inc r8d                             # YMM + VPCLMULQDQ
.Lxcrc_detected:
    pop rbx
    mov eax, -1
    mov byte ptr [r14 + XCRC_ISA], r8b
.Lxcrc_dispatch:
    cmp r8d, 2
    jb .Lxcrc_tail
    je .Lxcrc_sse
    cmp rsi, 256
    jb .Lxcrc_sse

    # Four independent pairs of lanes advance by 128 bytes per iteration.
    vmovd xmm4, eax
    vpxor ymm0, ymm4, ymmword ptr [rdi]
    vmovdqu ymm1, ymmword ptr [rdi + 32]
    vmovdqu ymm2, ymmword ptr [rdi + 64]
    vmovdqu ymm3, ymmword ptr [rdi + 96]
    add rdi, 128
    sub rsi, 128
    vbroadcasti128 ymm7, xmmword ptr [rip + .Lxcrc_k1024]
.Lxcrc_eight:
    .irp n, 0, 1, 2, 3
        vpclmulqdq ymm4, ymm\n, ymm7, 0x00
        vpclmulqdq ymm\n, ymm\n, ymm7, 0x11
        vpxor ymm4, ymm4, ymmword ptr [rdi + 32 * \n]
        vpxor ymm\n, ymm\n, ymm4
    .endr
    add rdi, 128
    sub rsi, 128
    cmp rsi, 128
    jae .Lxcrc_eight
    # Fold eight lanes to four and finish with the same reduction as SSE.
    vbroadcasti128 ymm7, xmmword ptr [rip + .Lxcrc_k512]
    vpclmulqdq ymm4, ymm0, ymm7, 0x00
    vpclmulqdq ymm0, ymm0, ymm7, 0x11
    vpclmulqdq ymm5, ymm1, ymm7, 0x00
    vpclmulqdq ymm1, ymm1, ymm7, 0x11
    vpxor ymm4, ymm4, ymm2
    vpxor ymm5, ymm5, ymm3
    vpxor ymm0, ymm0, ymm4
    vpxor ymm1, ymm1, ymm5
    vextracti128 xmm3, ymm1, 1
    vmovdqa xmm2, xmm1
    vextracti128 xmm1, ymm0, 1
    vzeroupper
    cmp rsi, 64
    jae .Lxcrc_four
    jmp .Lxcrc_merge

.Lxcrc_sse:
    # The runtime is copied into generated code at arbitrary alignment.
    movd xmm4, eax
    movups xmm0, xmmword ptr [rdi]
    movups xmm1, xmmword ptr [rdi + 16]
    movups xmm2, xmmword ptr [rdi + 32]
    movups xmm3, xmmword ptr [rdi + 48]
    pxor xmm0, xmm4
    add rdi, 64
    sub rsi, 64
    cmp rsi, 64
    jb .Lxcrc_merge
    movups xmm7, xmmword ptr [rip + .Lxcrc_k512]
.Lxcrc_four:
    movups xmm5, xmmword ptr [rdi]
    XCRC_FOLD xmm0, xmm5
    movups xmm5, xmmword ptr [rdi + 16]
    XCRC_FOLD xmm1, xmm5
    movups xmm5, xmmword ptr [rdi + 32]
    XCRC_FOLD xmm2, xmm5
    movups xmm5, xmmword ptr [rdi + 48]
    XCRC_FOLD xmm3, xmm5
    add rdi, 64
    sub rsi, 64
    cmp rsi, 64
    jae .Lxcrc_four
.Lxcrc_merge:
    movups xmm7, xmmword ptr [rip + .Lxcrc_k256]
    XCRC_FOLD xmm0, xmm2
    XCRC_FOLD xmm1, xmm3
    movups xmm7, xmmword ptr [rip + .Lxcrc_k128]
    XCRC_FOLD xmm0, xmm1
    cmp rsi, 16
    jb .Lxcrc_reduce_block
.Lxcrc_one:
    movups xmm5, xmmword ptr [rdi]
    XCRC_FOLD xmm0, xmm5
    add rdi, 16
    sub rsi, 16
    cmp rsi, 16
    jae .Lxcrc_one
.Lxcrc_reduce_block:
    # Fold 128 bits to 96, then 64. Keep only the low 32 bits for each
    # reduction step. Bits 32..63 of the final XOR hold the CRC.
    movaps xmm1, xmm0
    pclmulqdq xmm0, xmm7, 0x10
    psrldq xmm1, 8
    pxor xmm0, xmm1
    movq xmm7, qword ptr [rip + .Lxcrc_k64]
    movd xmm6, eax
    movaps xmm1, xmm0
    pand xmm0, xmm6
    pclmulqdq xmm0, xmm7, 0x00
    psrldq xmm1, 4
    pxor xmm0, xmm1
    movups xmm7, xmmword ptr [rip + .Lxcrc_reduce]
    movaps xmm1, xmm0
    pand xmm0, xmm6
    pclmulqdq xmm0, xmm7, 0x00
    pand xmm0, xmm6
    pclmulqdq xmm0, xmm7, 0x10
    pxor xmm0, xmm1
    psrldq xmm0, 4
    movd eax, xmm0

.Lxcrc_tail:
    lea r8, [rip + .Lxcrc_tbl]
    xor ecx, ecx
.Lxcrc_byte:
    cmp rcx, rsi
    jae .Lxcrc_done
    xor al, byte ptr [rdi + rcx]
    .rept 2
        mov edx, eax
        and edx, 15
        shr eax, 4
        xor eax, dword ptr [r8 + rdx * 4]
    .endr
    inc rcx
    jmp .Lxcrc_byte
.Lxcrc_done:
    not eax
    ret
.purgem XCRC_FOLD

# ============================================================================
# 2. RFC 1951 DEFLATE & INFLATE + RFC 1952 GZIP
# ============================================================================
.p2align 2
.Lxgz_len_base:  .short 3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258
.Lxgz_len_ext:   .byte 0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0
.p2align 2
.Lxgz_dist_base: .short 1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577
.Lxgz_dist_ext:  .byte 0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13
.Lxgz_cl_ord:    .byte 16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15

# BitWriter in struct [r14]: [0]=dst, [8]=pos, [16]=cap, [24]=bitbuf, [32]=bits
# xbw_put(rdi=bw, esi=val, edx=nbits)
.Lxbw_put:
    mov ecx, dword ptr [rdi + 32]
    mov eax, esi
    shl rax, cl
    or  qword ptr [rdi + 24], rax
    add ecx, edx
1:  cmp ecx, 8; jb 2f
    mov r8, qword ptr [rdi + 8]
    cmp r8, qword ptr [rdi + 16]; jae 3f
    mov r9, qword ptr [rdi + 0]
    mov al, byte ptr [rdi + 24]
    mov byte ptr [r9 + r8], al
3:  inc qword ptr [rdi + 8]
    shr qword ptr [rdi + 24], 8
    sub ecx, 8; jmp 1b
2:  mov dword ptr [rdi + 32], ecx
    ret

.Lxbw_rev_put:
    # Reverse lowest edx bits of esi
    xor eax, eax; mov ecx, edx
1:  test ecx, ecx; jz 2f
    shl eax, 1; mov r8d, esi; and r8d, 1; or eax, r8d; shr esi, 1
    dec ecx; jmp 1b
2:  mov esi, eax; jmp .Lxbw_put

.Lxbw_emit_lit:
    cmp esi, 143; ja 1f; add esi, 0x30; mov edx, 8; jmp .Lxbw_rev_put
1:  cmp esi, 255; ja 2f; add esi, 0x190 - 144; mov edx, 9; jmp .Lxbw_rev_put
2:  cmp esi, 279; ja 3f; sub esi, 256; mov edx, 7; jmp .Lxbw_rev_put
3:  add esi, 0xC0 - 280; mov edx, 8; jmp .Lxbw_rev_put

# xpe_deflate_raw(rdi=src, rsi=slen, rdx=dst, rcx=dcap) -> rax=out_len or -1
xpe_deflate_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 16440
    # [rsp+0..39]: bw, [rsp+48..16431]: htab[4096]
    mov r12, rdi; mov r13, rsi                      # src, slen
    mov qword ptr [rsp+0], rdx; mov qword ptr [rsp+8], 0; mov qword ptr [rsp+16], rcx
    mov qword ptr [rsp+24], 0;  mov dword ptr [rsp+32], 0
    lea rdi, [rsp+48]; mov esi, 0xff; mov edx, 16384; call xpe_memset
    mov rdi, rsp; mov esi, 3; mov edx, 3; call .Lxbw_put
    xor rbx, rbx                                    # i = 0
1:  cmp rbx, r13; jae .Lxdf_eob
    lea rax, [rbx + 3]; cmp rax, r13; jae .Lxdf_lit
    mov eax, dword ptr [r12 + rbx]
    imul eax, eax, -1640531535                      # 2654435761
    shr eax, 20
    movsxd r14, dword ptr [rsp + 48 + rax * 4]
    mov dword ptr [rsp + 48 + rax * 4], ebx
    test r14, r14; js .Lxdf_lit
    mov r15, rbx; sub r15, r14                      # dist
    test r15, r15; jz .Lxdf_lit
    cmp r15, 32768; ja .Lxdf_lit
    mov rcx, r13; sub rcx, rbx; cmp rcx, 258; jbe 2f; mov ecx, 258
2:  xor edx, edx
    lea r8, [r12 + r14]
    lea r9, [r12 + rbx]
3:  cmp rdx, rcx; jae 4f
    mov al, byte ptr [r8 + rdx]
    cmp al, byte ptr [r9 + rdx]; jne 4f
    inc rdx; jmp 3b
4:  cmp rdx, 3; jb .Lxdf_lit
    mov r14, rdx                                    # best_len
    lea r8, [rip + .Lxgz_len_base]
    xor ecx, ecx
5:  cmp ecx, 28; jae 6f
    movzx eax, word ptr [r8 + rcx * 2 + 2]
    cmp r14, rax; jb 6f; inc ecx; jmp 5b
6:  push rcx
    mov rdi, rsp; add rdi, 8; lea esi, [ecx + 257]; call .Lxbw_emit_lit
    pop rcx
    lea r8, [rip + .Lxgz_len_ext]; movzx edx, byte ptr [r8 + rcx]
    test edx, edx; jz 7f
    lea r8, [rip + .Lxgz_len_base]; movzx eax, word ptr [r8 + rcx * 2]
    mov esi, r14d; sub esi, eax; mov rdi, rsp; call .Lxbw_put
7:  lea r8, [rip + .Lxgz_dist_base]
    xor ecx, ecx
8:  cmp ecx, 29; jae 9f
    movzx eax, word ptr [r8 + rcx * 2 + 2]
    cmp r15, rax; jb 9f; inc ecx; jmp 8b
9:  push rcx
    mov rdi, rsp; add rdi, 8; mov esi, ecx; mov edx, 5; call .Lxbw_rev_put
    pop rcx
    lea r8, [rip + .Lxgz_dist_ext]; movzx edx, byte ptr [r8 + rcx]
    test edx, edx; jz 10f
    lea r8, [rip + .Lxgz_dist_base]; movzx eax, word ptr [r8 + rcx * 2]
    mov esi, r15d; sub esi, eax; mov rdi, rsp; call .Lxbw_put
10: add rbx, r14; jmp 1b
.Lxdf_lit:
    mov rdi, rsp; movzx esi, byte ptr [r12 + rbx]; call .Lxbw_emit_lit
    inc rbx; jmp 1b
.Lxdf_eob:
    mov rdi, rsp; mov esi, 256; call .Lxbw_emit_lit
    cmp dword ptr [rsp+32], 0; je 11f
    mov r8, qword ptr [rsp+8]; cmp r8, qword ptr [rsp+16]; jae 12f
    mov r9, qword ptr [rsp+0]; mov al, byte ptr [rsp+24]; mov byte ptr [r9 + r8], al
12: inc qword ptr [rsp+8]
11: mov rax, qword ptr [rsp+8]; cmp rax, qword ptr [rsp+16]; jbe 13f; mov rax, -1
13: add rsp, 16440
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# BitReader: [0]=in, [8]=pos, [16]=len, [24]=bitbuf, [32]=bits
.Lxbr_get:
    mov r8,  qword ptr [rdi + 24]
    mov ecx, dword ptr [rdi + 32]
    cmp ecx, esi; jae 2f
    mov r9,  qword ptr [rdi + 0]
    mov r10, qword ptr [rdi + 8]
    mov r11, qword ptr [rdi + 16]
1:  cmp ecx, 56; ja 3f
    cmp r10, r11; jae 3f
    movzx rax, byte ptr [r9 + r10]; inc r10
    shl rax, cl; or r8, rax; add ecx, 8; jmp 1b
3:  mov qword ptr [rdi + 8], r10
2:  mov eax, 1; mov edx, ecx; mov ecx, esi; shl rax, cl; dec rax
    and rax, r8
    shr r8, cl; sub edx, esi
    mov qword ptr [rdi + 24], r8; mov dword ptr [rdi + 32], edx
    ret

.Lxhuff_build:
    sub rsp, 40
    xor ecx, ecx
1:  mov word ptr [rdi + rcx * 2], 0; inc rcx; cmp rcx, 16; jb 1b
    xor ecx, ecx
2:  cmp ecx, edx; jae 3f
    movzx eax, byte ptr [rsi + rcx]; cmp eax, 16; jae 4f
    inc word ptr [rdi + rax * 2]
4:  inc ecx; jmp 2b
3:  mov word ptr [rdi], 0; mov word ptr [rsp + 2], 0
    mov ecx, 1
5:  cmp ecx, 15; jae 6f
    movzx eax, word ptr [rsp + rcx * 2]; add ax, word ptr [rdi + rcx * 2]
    mov word ptr [rsp + rcx * 2 + 2], ax; inc ecx; jmp 5b
6:  xor ecx, ecx
7:  cmp ecx, edx; jae 8f
    movzx eax, byte ptr [rsi + rcx]; test eax, eax; jz 9f
    movzx r8d, word ptr [rsp + rax * 2]
    mov word ptr [rdi + 32 + r8 * 2], cx
    inc r8d; mov word ptr [rsp + rax * 2], r8w
9:  inc ecx; jmp 7b
8:  add rsp, 40; ret

.Lxhuff_dec:
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; mov r13, rsi
    xor ebx, ebx; xor r14d, r14d; xor r15d, r15d    # code, first, idx
    mov r8d, 1
1:  push r8; mov rdi, r12; mov esi, 1; call .Lxbr_get; pop r8
    or ebx, eax
    movzx r9d, word ptr [r13 + r8 * 2]
    mov eax, ebx; sub eax, r9d; cmp eax, r14d; jl 2f
    add r15d, r9d; add r14d, r9d; shl r14d, 1; shl ebx, 1
    inc r8d; cmp r8d, 16; jb 1b
    mov eax, -1; jmp 3f
2:  sub ebx, r14d; add ebx, r15d
    movzx eax, word ptr [r13 + 32 + rbx * 2]
3:  pop r15; pop r14; pop r13; pop r12; pop rbx; ret

# xpe_inflate_raw(rdi=src, rsi=slen, rdx=dst, rcx=dcap) -> rax
xpe_inflate_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 2456
    # [0..39]: br, [48..719]: lh, [720..1391]: dh, [1392..2063]: ch, [2064..2383]: lens[320], [2384..2407]: cl[24]
    # [2408]: bfinal, [2416]: hlit, [2424]: hdist
    mov qword ptr [rsp+0], rdi; mov qword ptr [rsp+8], 0; mov qword ptr [rsp+16], rsi
    mov qword ptr [rsp+24], 0;  mov dword ptr [rsp+32], 0
    mov r12, rdx; mov r13, rcx; xor r14d, r14d      # dst, dcap, out_pos
.Lxinf_blk:
    mov rdi, rsp; mov esi, 1; call .Lxbr_get; mov qword ptr [rsp+2408], rax
    mov rdi, rsp; mov esi, 2; call .Lxbr_get
    test eax, eax; jz .Lxinf_stored
    cmp eax, 1; je .Lxinf_fixed
    cmp eax, 2; je .Lxinf_dyn
    jmp .Lxinf_err
.Lxinf_stored:
    mov esi, dword ptr [rsp+32]; and esi, 7; jz 1f
    mov rdi, rsp; call .Lxbr_get
1:  mov rdi, rsp; mov esi, 16; call .Lxbr_get; mov rbx, rax
    mov rdi, rsp; mov esi, 16; call .Lxbr_get
    xor eax, ebx; and eax, 0xffff; cmp eax, 0xffff; jne .Lxinf_err
    lea rax, [r14 + rbx]; cmp rax, r13; ja .Lxinf_err
2:  test rbx, rbx; jz .Lxinf_next
    mov rdi, rsp; mov esi, 8; call .Lxbr_get
    mov byte ptr [r12 + r14], al; inc r14; dec rbx; jmp 2b
.Lxinf_fixed:
    xor ecx, ecx
1:  mov al, 8
    cmp ecx, 144; jb 2f; mov al, 9
    cmp ecx, 256; jb 2f; mov al, 7
    cmp ecx, 280; jb 2f; mov al, 8
2:  mov byte ptr [rsp + 2064 + rcx], al; inc ecx; cmp ecx, 288; jb 1b
    lea rdi, [rsp+48]; lea rsi, [rsp+2064]; mov edx, 288; call .Lxhuff_build
    lea rdi, [rsp+2064]; mov esi, 5; mov edx, 32; call xpe_memset
    lea rdi, [rsp+720]; lea rsi, [rsp+2064]; mov edx, 32; call .Lxhuff_build
    jmp .Lxinf_huff
.Lxinf_dyn:
    mov rdi, rsp; mov esi, 5; call .Lxbr_get; add eax, 257; mov qword ptr [rsp+2416], rax
    mov rdi, rsp; mov esi, 5; call .Lxbr_get; add eax, 1;   mov qword ptr [rsp+2424], rax
    mov rdi, rsp; mov esi, 4; call .Lxbr_get; add eax, 4;   mov rbx, rax
    lea rdi, [rsp+2384]; xor esi, esi; mov edx, 24; call xpe_memset
    xor r15d, r15d
1:  cmp r15, rbx; jae 2f
    mov rdi, rsp; mov esi, 3; call .Lxbr_get
    lea r8, [rip + .Lxgz_cl_ord]; movzx ecx, byte ptr [r8 + r15]
    mov byte ptr [rsp + 2384 + rcx], al; inc r15; jmp 1b
2:  lea rdi, [rsp+1392]; lea rsi, [rsp+2384]; mov edx, 19; call .Lxhuff_build
    mov rbx, qword ptr [rsp+2416]; add rbx, qword ptr [rsp+2424]
    cmp rbx, 320; ja .Lxinf_err
    xor r15d, r15d
3:  cmp r15, rbx; jae 7f
    mov rdi, rsp; lea rsi, [rsp+1392]; call .Lxhuff_dec
    test eax, eax; js .Lxinf_err
    cmp eax, 16; jae 4f
    mov byte ptr [rsp + 2064 + r15], al; inc r15; jmp 3b
4:  xor r8d, r8d
    cmp eax, 16; jne 5f
    test r15, r15; jz .Lxinf_err
    movzx r8d, byte ptr [rsp + 2064 + r15 - 1]
    push r8; mov rdi, rsp; add rdi, 8; mov esi, 2; call .Lxbr_get; pop r8; add eax, 3; jmp 6f
5:  cmp eax, 17; jne 51f
    push r8; mov rdi, rsp; add rdi, 8; mov esi, 3; call .Lxbr_get; pop r8; add eax, 3; jmp 6f
51: push r8; mov rdi, rsp; add rdi, 8; mov esi, 7; call .Lxbr_get; pop r8; add eax, 11
6:  lea rcx, [r15 + rax]; cmp rcx, rbx; ja .Lxinf_err
61: test eax, eax; jz 3b
    mov byte ptr [rsp + 2064 + r15], r8b; inc r15; dec eax; jmp 61b
7:  lea rdi, [rsp+48];  lea rsi, [rsp+2064]; mov edx, dword ptr [rsp+2416]; call .Lxhuff_build
    lea rdi, [rsp+720]; mov rax, qword ptr [rsp+2416]; lea rsi, [rsp + 2064 + rax]; mov edx, dword ptr [rsp+2424]; call .Lxhuff_build
.Lxinf_huff:
    mov rdi, rsp; lea rsi, [rsp+48]; call .Lxhuff_dec
    test eax, eax; js .Lxinf_err
    cmp eax, 256; je .Lxinf_next; ja 1f
    cmp r14, r13; jae .Lxinf_err
    mov byte ptr [r12 + r14], al; inc r14; jmp .Lxinf_huff
1:  sub eax, 257; cmp eax, 29; jae .Lxinf_err
    lea r8, [rip + .Lxgz_len_base]; movzx ebx, word ptr [r8 + rax * 2]
    lea r8, [rip + .Lxgz_len_ext];  movzx esi, byte ptr [r8 + rax]
    test esi, esi; jz 2f
    mov rdi, rsp; call .Lxbr_get; add ebx, eax
2:  mov rdi, rsp; lea rsi, [rsp+720]; call .Lxhuff_dec
    test eax, eax; js .Lxinf_err; cmp eax, 30; jae .Lxinf_err
    lea r8, [rip + .Lxgz_dist_base]; movzx r15d, word ptr [r8 + rax * 2]
    lea r8, [rip + .Lxgz_dist_ext];  movzx esi, byte ptr [r8 + rax]
    test esi, esi; jz 3f
    mov rdi, rsp; call .Lxbr_get; add r15d, eax
3:  test r15, r15; jz .Lxinf_err; cmp r15, r14; ja .Lxinf_err
    lea rax, [r14 + rbx]; cmp rax, r13; ja .Lxinf_err
4:  test rbx, rbx; jz .Lxinf_huff
    mov rcx, r14; sub rcx, r15
    mov al, byte ptr [r12 + rcx]; mov byte ptr [r12 + r14], al
    inc r14; dec rbx; jmp 4b
.Lxinf_next:
    cmp qword ptr [rsp+2408], 0; je .Lxinf_blk
    mov rax, r14; jmp .Lxinf_done
.Lxinf_err:
    mov rax, -1
.Lxinf_done:
    add rsp, 2456
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# Dispatch Handlers for Ops 20..24 (gzip.*)
# ============================================================================
.Lxpe_op_gzip_crc32:
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+8]; call xpe_crc32_raw
    mov eax, eax; jmp .Lxpe_ret
.Lxpe_op_gzip_deflate:
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+8]
    mov rdx, qword ptr [r12+16]; mov rcx, qword ptr [r12+24]
    call xpe_deflate_raw; jmp .Lxpe_ret
.Lxpe_op_gzip_inflate:
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+8]
    mov rdx, qword ptr [r12+16]; mov rcx, qword ptr [r12+24]
    call xpe_inflate_raw; jmp .Lxpe_ret
.Lxpe_op_gzip_comp:
    mov rbx, qword ptr [r12+16]; mov rcx, qword ptr [r12+24]
    cmp rcx, 18; jb .Lxpe_ret_neg1
    mov word ptr [rbx+0], 0x8b1f; mov word ptr [rbx+2], 0x0008
    mov dword ptr [rbx+4], 0;     mov word ptr [rbx+8], 0xff00
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+8]
    lea rdx, [rbx+10]; sub rcx, 18; call xpe_deflate_raw
    test rax, rax; js .Lxpe_ret
    push rax
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+8]; call xpe_crc32_raw
    pop rdx
    mov dword ptr [rbx + 10 + rdx], eax
    mov ecx, dword ptr [r12+8]; mov dword ptr [rbx + 14 + rdx], ecx
    lea rax, [rdx + 18]; jmp .Lxpe_ret
.Lxpe_op_gzip_decomp:
    mov rbx, qword ptr [r12+0]; mov r8, qword ptr [r12+8]
    cmp r8, 18; jb .Lxpe_ret_neg1
    cmp byte ptr [rbx+0], 0x1f; jne .Lxpe_ret_neg1
    cmp byte ptr [rbx+1], 0x8b; jne .Lxpe_ret_neg1
    cmp byte ptr [rbx+2], 0x08; jne .Lxpe_ret_neg1
    movzx r9d, byte ptr [rbx+3]; mov ecx, 10
    test r9d, 4; jz 1f
    lea rax, [rcx+2]; cmp rax, r8; ja .Lxpe_ret_neg1
    movzx eax, word ptr [rbx+rcx]; add rcx, 2; add rcx, rax
1:  test r9d, 8; jz 2f
11: cmp rcx, r8; jae .Lxpe_ret_neg1; mov al, byte ptr [rbx+rcx]; inc rcx; test al, al; jnz 11b
2:  test r9d, 16; jz 3f
21: cmp rcx, r8; jae .Lxpe_ret_neg1; mov al, byte ptr [rbx+rcx]; inc rcx; test al, al; jnz 21b
3:  test r9d, 2; jz 4f; add rcx, 2
4:  lea rax, [rcx+8]; cmp rax, r8; ja .Lxpe_ret_neg1
    lea rdi, [rbx+rcx]; mov rsi, r8; sub rsi, rcx; sub rsi, 8
    mov rdx, qword ptr [r12+16]; mov rcx, qword ptr [r12+24]
    call xpe_inflate_raw
    test rax, rax; js .Lxpe_ret
    mov r8, qword ptr [r12+8]
    cmp eax, dword ptr [rbx + r8 - 4]; jne .Lxpe_ret_neg1
    push rax
    mov rdi, qword ptr [r12+16]; mov rsi, rax; call xpe_crc32_raw
    pop rdx
    mov r8, qword ptr [r12+8]
    cmp eax, dword ptr [rbx + r8 - 8]; jne .Lxpe_ret_neg1
    mov rax, rdx; jmp .Lxpe_ret

# ============================================================================
# 3. Zero-Libc DNS Resolver & IPv6 Sockets (macOS + Linux)
# ============================================================================
xpe_parse_ipv4:
    test rdi, rdi; jz 8f
    xor ecx, ecx; xor r8d, r8d; xor r9d, r9d
1:  movzx eax, byte ptr [rdi]; inc rdi
    lea edx, [eax - '0']; cmp edx, 9; ja 2f
    imul r8d, r8d, 10; add r8d, edx; cmp r8d, 255; ja 8f; inc r9d; jmp 1b
2:  cmp eax, '.'; je 3f; test eax, eax; jnz 8f
3:  test r9d, r9d; jz 8f; cmp ecx, 4; jae 8f
    mov byte ptr [rsi + rcx], r8b; inc ecx; xor r8d, r8d; xor r9d, r9d
    test eax, eax; jnz 1b
    cmp ecx, 4; sete al; movzx eax, al; ret
8:  xor eax, eax; ret

xpe_parse_ipv6:
    sub rsp, 40
    test rdi, rdi; jz .Lxp6_f
    cmp byte ptr [rdi], 0; je .Lxp6_f
    xor ecx, ecx; xor r8d, r8d; xor r9d, r9d        # nh, nt, has_dc
    cmp byte ptr [rdi], ':'; jne .Lxp6_lp
    cmp byte ptr [rdi+1], ':'; jne .Lxp6_f
    mov r9d, 1; add rdi, 2
    cmp byte ptr [rdi], 0; jne .Lxp6_lp
    mov qword ptr [rsi], 0; mov qword ptr [rsi+8], 0; mov eax, 1; jmp .Lxp6_r
.Lxp6_lp:
    movzx eax, byte ptr [rdi]; test eax, eax; jz .Lxp6_b
    cmp eax, ':'; je .Lxp6_f
    xor r10d, r10d; xor r11d, r11d                  # val, digits
1:  movzx eax, byte ptr [rdi]; test eax, eax; jz 2f; cmp eax, ':'; je 2f
    lea edx, [eax - '0']; cmp edx, 9; jbe 11f
    or eax, 0x20; lea edx, [eax - 'a']; cmp edx, 5; ja .Lxp6_f; add edx, 10
11: cmp r11d, 4; jae .Lxp6_f
    shl r10d, 4; or r10d, edx; inc r11d; inc rdi; jmp 1b
2:  test r11d, r11d; jz .Lxp6_f
    test r9d, r9d; jnz 3f
    cmp ecx, 8; jae .Lxp6_f; mov word ptr [rsp + rcx * 2], r10w; inc ecx; jmp 4f
3:  cmp r8d, 8; jae .Lxp6_f; mov word ptr [rsp + 16 + r8 * 2], r10w; inc r8d
4:  cmp byte ptr [rdi], ':'; jne .Lxp6_lp
    inc rdi; cmp byte ptr [rdi], 0; je .Lxp6_f
    cmp byte ptr [rdi], ':'; jne .Lxp6_lp
    test r9d, r9d; jnz .Lxp6_f; mov r9d, 1; inc rdi; jmp .Lxp6_lp
.Lxp6_b:
    test r9d, r9d; jnz 5f; cmp ecx, 8; jne .Lxp6_f; jmp 6f
5:  lea eax, [ecx + r8d]; cmp eax, 7; ja .Lxp6_f
6:  mov qword ptr [rsi], 0; mov qword ptr [rsi+8], 0
    xor edx, edx
7:  cmp edx, ecx; jae 8f
    movzx eax, word ptr [rsp + rdx * 2]; xchg al, ah; mov word ptr [rsi + rdx * 2], ax
    inc edx; jmp 7b
8:  mov r10d, 8; sub r10d, r8d; xor edx, edx
9:  cmp edx, r8d; jae 10f
    movzx eax, word ptr [rsp + 16 + rdx * 2]; xchg al, ah
    lea r11d, [r10d + edx]; mov word ptr [rsi + r11 * 2], ax
    inc edx; jmp 9b
10: mov eax, 1; jmp .Lxp6_r
.Lxp6_f: xor eax, eax
.Lxp6_r: add rsp, 40; ret

xpe_make_sa6:
    mov qword ptr [rdi+0], 0; mov qword ptr [rdi+8], 0
    mov qword ptr [rdi+16], 0; mov dword ptr [rdi+24], 0
    test r15, r15; jz 1f
    mov eax, 30; mov ecx, 28; cmp r15, 2; cmove eax, ecx
    mov byte ptr [rdi+0], 28; mov byte ptr [rdi+1], al; jmp 2f
1:  mov word ptr [rdi+0], 10
2:  mov eax, edx; xchg al, ah; mov word ptr [rdi+2], ax
    mov rax, qword ptr [rsi+0]; mov qword ptr [rdi+8], rax
    mov rax, qword ptr [rsi+8]; mov qword ptr [rdi+16], rax
    ret

.Lxdns_loc: .asciz "localhost"

# xpe_dns_query(rdi=host, esi=qtype, rdx=out_ip) -> eax=1 ok, 0 fail
xpe_dns_query:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    sub rsp, 1056
    mov r12, rdi; mov r13d, esi; mov r14, rdx
    test r12, r12; jz .Lxdns_fail
    cmp r13d, 1; jne 1f
    mov rdi, r12; mov rsi, r14; call xpe_parse_ipv4; test eax, eax; jnz .Lxdns_ok; jmp 2f
1:  mov rdi, r12; mov rsi, r14; call xpe_parse_ipv6; test eax, eax; jnz .Lxdns_ok
2:  lea rsi, [rip + .Lxdns_loc]; xor ecx, ecx
3:  movzx eax, byte ptr [r12 + rcx]; movzx edx, byte ptr [rsi + rcx]
    test eax, eax; jz 31f; or eax, 0x20; cmp eax, edx; jne 4f; inc ecx; jmp 3b
31: test edx, edx; jnz 4f
    cmp r13d, 1; jne 32f
    mov dword ptr [r14], 0x0100007f; jmp .Lxdns_ok
32: mov qword ptr [r14], 0; mov qword ptr [r14+8], 0; mov byte ptr [r14+15], 1; jmp .Lxdns_ok
4:  mov rdi, rsp; xor esi, esi; mov edx, 512; call xpe_memset
    mov rdi, rsp; mov esi, 2; call xpe_getrandom
    mov byte ptr [rsp+2], 1; mov byte ptr [rsp+5], 1
    mov ebx, 12; mov r8, r12
5:  cmp byte ptr [r8], 0; je 6f
    mov r9, r8
51: mov al, byte ptr [r9]; test al, al; jz 52f; cmp al, '.'; je 52f; inc r9; jmp 51b
52: mov r10, r9; sub r10, r8; test r10, r10; jz .Lxdns_fail; cmp r10, 63; ja .Lxdns_fail
    lea rax, [rbx + r10 + 6]; cmp rax, 271; ja .Lxdns_fail
    mov byte ptr [rsp + rbx], r10b; inc rbx
    lea rdi, [rsp + rbx]; mov rsi, r8; mov rdx, r10; push r9; push r10; call xpe_memcpy; pop r10; pop r9
    add rbx, r10; mov r8, r9; cmp byte ptr [r8], 0; je 6f; inc r8; jmp 5b
6:  cmp rbx, 12; je .Lxdns_fail
    mov byte ptr [rsp + rbx], 0; inc rbx
    mov eax, r13d; xchg al, ah; mov word ptr [rsp + rbx], ax; add rbx, 2
    mov word ptr [rsp + rbx], 0x0100; add rbx, 2
    mov edi, 2; mov esi, 2; xor edx, edx; mov eax, 41; mov ecx, 97; call xpe_syscall6
    test rax, rax; js .Lxdns_fail; push rax        # fd at [rsp]
    mov qword ptr [rsp+520], 0; mov qword ptr [rsp+528], 0
    test r15, r15; jz 7f
    mov byte ptr [rsp+520], 16; mov byte ptr [rsp+521], 2; jmp 71f
7:  mov word ptr [rsp+520], 2
71: mov word ptr [rsp+522], 0x3500; mov dword ptr [rsp+524], 0x01010101
    mov rdi, qword ptr [rsp]; lea rsi, [rsp+8]; mov rdx, rbx; xor r10d, r10d
    lea r8, [rsp+520]; mov r9d, 16; mov eax, 44; mov ecx, 133; call xpe_syscall6
    cmp rax, rbx; jne .Lxdns_cl_f
    mov eax, dword ptr [rsp]; mov dword ptr [rsp+520], eax
    mov word ptr [rsp+524], 1; mov word ptr [rsp+526], 0
    lea rdi, [rsp+520]; mov esi, 1; mov edx, 2000; mov eax, 7; mov ecx, 230; call xpe_syscall6
    test rax, rax; jle .Lxdns_cl_f
    mov rdi, qword ptr [rsp]; lea rsi, [rsp+520]; mov edx, 512; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 45; mov ecx, 29; call xpe_syscall6
    mov rbx, rax
    pop rdi; push rbx; mov eax, 3; mov ecx, 6; call xpe_syscall6; pop rbx
    cmp rbx, 12; jl .Lxdns_fail
    mov ax, word ptr [rsp]; cmp ax, word ptr [rsp+512]; jne .Lxdns_fail
    lea r8, [rsp+512]
    movzx r9d, word ptr [r8+4];  xchg r9b, r9b; rol r9w, 8
    movzx r10d, word ptr [r8+6]; rol r10w, 8
    mov ecx, 12
9:  test r9d, r9d; jz 10f
91: cmp rcx, rbx; jae .Lxdns_fail
    movzx eax, byte ptr [r8 + rcx]; test eax, eax; jz 92f
    mov edx, eax; and edx, 0xc0; cmp edx, 0xc0; jne 93f; add rcx, 2; jmp 94f
93: inc rcx; add rcx, rax; jmp 91b
92: inc rcx
94: add rcx, 4; dec r9d; jmp 9b
10: test r10d, r10d; jz .Lxdns_fail
    lea rax, [rcx+12]; cmp rax, rbx; ja .Lxdns_fail
    movzx eax, byte ptr [r8+rcx]; and eax, 0xc0; cmp eax, 0xc0; jne 101f; add rcx, 2; jmp 102f
101: cmp rcx, rbx; jae .Lxdns_fail; movzx eax, byte ptr [r8+rcx]; inc rcx; test eax, eax; jz 102f; add rcx, rax; jmp 101b
102: lea rax, [rcx+10]; cmp rax, rbx; ja .Lxdns_fail
    movzx eax, word ptr [r8+rcx];   rol ax, 8       # rtype
    movzx edx, word ptr [r8+rcx+8]; rol dx, 8       # rdlen
    add rcx, 10
    lea r9, [rcx+rdx]; cmp r9, rbx; ja .Lxdns_fail
    cmp eax, r13d; jne 103f
    mov esi, 4; mov edi, 16; cmp r13d, 1; cmovne esi, edi
    cmp edx, esi; jne 103f
    mov rdi, r14; lea rsi, [r8+rcx]; call xpe_memcpy; jmp .Lxdns_ok
103: add rcx, rdx; dec r10d; jmp 10b
.Lxdns_cl_f: pop rdi; mov eax, 3; mov ecx, 6; call xpe_syscall6
.Lxdns_fail: xor eax, eax; jmp 99f
.Lxdns_ok:   mov eax, 1
99: add rsp, 1056
    pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

xpe_fmt_ipv4_alloc:
    push rbx; push r12; mov rbx, rdi
    mov edi, 20; call r13; mov r12, rax; mov rdi, rax
    xor ecx, ecx
1:  test ecx, ecx; jz 2f; mov byte ptr [rdi], '.'; inc rdi
2:  movzx eax, byte ptr [rbx + rcx]
    cmp eax, 100; jb 3f
    xor edx, edx; mov r8d, 100; div r8d; add al, '0'; mov byte ptr [rdi], al; inc rdi; mov eax, edx
    xor edx, edx; mov r8d, 10;  div r8d; add al, '0'; mov byte ptr [rdi], al; inc rdi; mov eax, edx; jmp 4f
3:  cmp eax, 10; jb 4f
    xor edx, edx; mov r8d, 10;  div r8d; add al, '0'; mov byte ptr [rdi], al; inc rdi; mov eax, edx
4:  add al, '0'; mov byte ptr [rdi], al; inc rdi
    inc ecx; cmp ecx, 4; jb 1b
    mov byte ptr [rdi], 0; mov rax, r12
    pop r12; pop rbx; ret

xpe_fmt_ipv6_alloc:
    push rbx; push r12; mov rbx, rdi
    mov edi, 48; call r13; mov r12, rax
    mov rax, qword ptr [rbx]; test rax, rax; jnz 1f
    mov rax, qword ptr [rbx+8]; bswap rax
    cmp rax, 1; jne 0f
    mov byte ptr [r12], ':'; mov byte ptr [r12+1], ':'; mov byte ptr [r12+2], '1'; mov byte ptr [r12+3], 0; jmp 9f
0:  test rax, rax; jnz 1f
    mov byte ptr [r12], ':'; mov byte ptr [r12+1], ':'; mov byte ptr [r12+2], 0; jmp 9f
1:  mov rdi, r12; lea r8, [rip + .Lxpe_hex_tbl]; xor ecx, ecx
2:  test ecx, ecx; jz 3f; mov byte ptr [rdi], ':'; inc rdi
3:  movzx eax, word ptr [rbx + rcx * 2]; rol ax, 8
    mov edx, 12; xor r9d, r9d
4:  mov r10d, eax; push rcx; mov ecx, edx; shr r10d, cl; pop rcx; and r10d, 15
    test r10d, r10d; jnz 5f; test r9d, r9d; jnz 5f; test edx, edx; jnz 6f
5:  mov r10b, byte ptr [r8 + r10]; mov byte ptr [rdi], r10b; inc rdi; mov r9d, 1
6:  sub edx, 4; jns 4b
    inc ecx; cmp ecx, 8; jb 2b
    mov byte ptr [rdi], 0
9:  mov rax, r12; pop r12; pop rbx; ret

# Dispatch Handlers for Ops 25..31
.Lxpe_op_net_resolve:
    sub rsp, 16
    mov rdi, qword ptr [r12+0]; mov esi, 1; mov rdx, rsp; call xpe_dns_query
    test eax, eax; jnz 1f
    add rsp, 16; mov edi, 1; call r13; mov byte ptr [rax], 0; jmp .Lxpe_ret
1:  mov rdi, rsp; call xpe_fmt_ipv4_alloc; add rsp, 16; jmp .Lxpe_ret

.Lxpe_op_net_resolve6:
    sub rsp, 16
    mov rdi, qword ptr [r12+0]; mov esi, 28; mov rdx, rsp; call xpe_dns_query
    test eax, eax; jnz 1f
    add rsp, 16; mov edi, 1; call r13; mov byte ptr [rax], 0; jmp .Lxpe_ret
1:  mov rdi, rsp; call xpe_fmt_ipv6_alloc; add rsp, 16; jmp .Lxpe_ret

.Lxpe_op_net_listen6:
    sub rsp, 64
    mov rdi, qword ptr [r12+0]; mov rsi, rsp; call xpe_parse_ipv6; test eax, eax; jz 9f
    mov edi, 10; mov edx, 30; test r15, r15; cmovnz edi, edx
    mov edx, 28; cmp r15, 2; cmove edi, edx
    mov esi, 1; xor edx, edx; mov eax, 41; mov ecx, 97; call xpe_syscall6
    test rax, rax; js 9f; mov rbx, rax
    mov dword ptr [rsp+48], 1
    mov rdi, rbx
    mov esi, 1; mov edx, 0xffff; test r15, r15; cmovnz esi, edx
    mov edx, 2; mov r8d, 4;      test r15, r15; cmovnz edx, r8d
    lea r10, [rsp+48]; mov r8d, 4; mov eax, 54; mov ecx, 105; call xpe_syscall6
    lea rdi, [rsp+16]; mov rsi, rsp; mov edx, dword ptr [r12+16]; call xpe_make_sa6
    mov rdi, rbx; lea rsi, [rsp+16]; mov edx, 28; mov eax, 49; mov ecx, 104; call xpe_syscall6
    test rax, rax; js 8f
    mov rdi, rbx; mov esi, 128; mov eax, 50; mov ecx, 106; call xpe_syscall6
    test rax, rax; js 8f
    mov rax, rbx; add rsp, 64; jmp .Lxpe_ret
8:  mov rdi, rbx; mov eax, 3; mov ecx, 6; call xpe_syscall6
9:  add rsp, 64; jmp .Lxpe_ret_neg1

.Lxpe_op_net_connect6:
    sub rsp, 48
    mov rdi, qword ptr [r12+0]; mov esi, 28; mov rdx, rsp; call xpe_dns_query; test eax, eax; jz 9f
    mov edi, 10; mov edx, 30; test r15, r15; cmovnz edi, edx
    mov edx, 28; cmp r15, 2; cmove edi, edx
    mov esi, 1; xor edx, edx; mov eax, 41; mov ecx, 97; call xpe_syscall6
    test rax, rax; js 9f; mov rbx, rax
    lea rdi, [rsp+16]; mov rsi, rsp; mov edx, dword ptr [r12+16]; call xpe_make_sa6
    mov rdi, rbx; lea rsi, [rsp+16]; mov edx, 28; mov eax, 42; mov ecx, 98; call xpe_syscall6
    test rax, rax; js 8f
    mov rax, rbx; add rsp, 48; jmp .Lxpe_ret
8:  mov rdi, rbx; mov eax, 3; mov ecx, 6; call xpe_syscall6
9:  add rsp, 48; jmp .Lxpe_ret_neg1

.Lxpe_op_net_udp_bind6:
    sub rsp, 64
    mov rdi, qword ptr [r12+0]; mov rsi, rsp; call xpe_parse_ipv6; test eax, eax; jz 9f
    mov edi, 10; mov edx, 30; test r15, r15; cmovnz edi, edx
    mov edx, 28; cmp r15, 2; cmove edi, edx
    mov esi, 2; xor edx, edx; mov eax, 41; mov ecx, 97; call xpe_syscall6
    test rax, rax; js 9f; mov rbx, rax
    mov dword ptr [rsp+48], 1
    mov rdi, rbx
    mov esi, 1; mov edx, 0xffff; test r15, r15; cmovnz esi, edx
    mov edx, 2; mov r8d, 4;      test r15, r15; cmovnz edx, r8d
    lea r10, [rsp+48]; mov r8d, 4; mov eax, 54; mov ecx, 105; call xpe_syscall6
    lea rdi, [rsp+16]; mov rsi, rsp; mov edx, dword ptr [r12+16]; call xpe_make_sa6
    mov rdi, rbx; lea rsi, [rsp+16]; mov edx, 28; mov eax, 49; mov ecx, 104; call xpe_syscall6
    test rax, rax; js 8f
    mov rax, rbx; add rsp, 64; jmp .Lxpe_ret
8:  mov rdi, rbx; mov eax, 3; mov ecx, 6; call xpe_syscall6
9:  add rsp, 64; jmp .Lxpe_ret_neg1

.Lxpe_op_net_udp_send6:
    sub rsp, 48
    mov rdi, qword ptr [r12+48]; mov esi, 28; mov rdx, rsp; call xpe_dns_query; test eax, eax; jz 9f
    lea rdi, [rsp+16]; mov rsi, rsp; mov edx, dword ptr [r12+64]; call xpe_make_sa6
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+16]; mov rdx, qword ptr [r12+32]
    xor r10d, r10d; lea r8, [rsp+16]; mov r9d, 28; mov eax, 44; mov ecx, 133; call xpe_syscall6
    add rsp, 48; jmp .Lxpe_ret
9:  add rsp, 48; jmp .Lxpe_ret_neg1

.Lxpe_op_net_udp_recv6:
    sub rsp, 48
    mov dword ptr [rsp+32], 28
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+16]; mov rdx, qword ptr [r12+24]
    xor r10d, r10d; mov r8, rsp; lea r9, [rsp+32]; mov eax, 45; mov ecx, 29; call xpe_syscall6
    add rsp, 48; jmp .Lxpe_ret
