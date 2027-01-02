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

# BitWriter in struct [rdi]: [0]=dst, [8]=pos, [16]=cap, [24]=bitbuf, [32]=bits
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
# 64KB 4-way hash table (4096 x 4 slots) + 3-byte hash + interior inserts + stored-block fallback (#184)
xpe_deflate_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    # Probe 65600 bytes on stack 4096B at a time (Windows _chkstk safe)
    mov eax, 16
0:  sub rsp, 4096
    mov qword ptr [rsp], 0
    dec eax
    jnz 0b
    sub rsp, 64
    # [rsp+0..39]: bw, [rsp+40]: best_len, [rsp+48]: best_dist, [rsp+64..65599]: htab[4096 * 4]
    mov r12, rdi; mov r13, rsi                      # src, slen
    mov qword ptr [rsp+0], rdx; mov qword ptr [rsp+8], 0; mov qword ptr [rsp+16], rcx
    mov qword ptr [rsp+24], 0;  mov dword ptr [rsp+32], 0
    lea rdi, [rsp+64]; mov esi, 0xff; mov edx, 65536; call xpe_memset
    mov rdi, rsp; mov esi, 3; mov edx, 3; call .Lxbw_put
    xor rbx, rbx                                    # i = 0
1:  cmp rbx, r13; jae .Lxdf_eob
    lea rax, [rbx + 4]; cmp rax, r13; ja .Lxdf_lit
    mov eax, dword ptr [r12 + rbx]
    and eax, 0x00ffffff
    mov r11d, eax                                   # cur3
    imul eax, eax, -1640531535                      # 0x9e3779b1
    shr eax, 20                                     # 0..4095
    shl rax, 4
    lea r10, [rsp + 64 + rax]                       # bucket ptr

    mov rcx, r13; sub rcx, rbx; cmp rcx, 258; jbe 15f; mov ecx, 258
15: mov qword ptr [rsp + 40], 0                     # best_len = 0
    mov qword ptr [rsp + 48], 0                     # best_dist = 0
    xor edi, edi                                    # slot = 0..3
.Lxdf_cand:
    movsxd r14, dword ptr [r10 + rdi * 4]
    test r14, r14; js .Lxdf_cand_end
    mov r15, rbx; sub r15, r14                      # dist
    test r15, r15; jz .Lxdf_cand_nx
    cmp r15, 32768; ja .Lxdf_cand_end
    mov eax, dword ptr [r12 + r14]
    and eax, 0x00ffffff
    cmp eax, r11d; jne .Lxdf_cand_nx
    lea r8, [r12 + r14]
    lea r9, [r12 + rbx]
    mov rax, qword ptr [rsp + 40]                   # cur best_len
    test rax, rax; jz 2f
    cmp rax, rcx; jae .Lxdf_cand_end
    mov dl, byte ptr [r8 + rax]
    cmp dl, byte ptr [r9 + rax]; jne .Lxdf_cand_nx
2:  mov edx, 3
3:  cmp rdx, rcx; jae 4f
    mov al, byte ptr [r8 + rdx]
    cmp al, byte ptr [r9 + rdx]; jne 4f
    inc rdx; jmp 3b
4:  cmp rdx, qword ptr [rsp + 40]; jbe .Lxdf_cand_nx
    mov qword ptr [rsp + 40], rdx
    mov qword ptr [rsp + 48], r15
    cmp rdx, 64; jae .Lxdf_cand_end
.Lxdf_cand_nx:
    inc edi; cmp edi, 4; jb .Lxdf_cand
.Lxdf_cand_end:
    # Insert ebx at front of 4-slot bucket
    mov rax, qword ptr [r10 + 0]
    mov edx, dword ptr [r10 + 8]
    mov dword ptr [r10 + 0], ebx
    mov qword ptr [r10 + 4], rax
    mov dword ptr [r10 + 12], edx

    mov r14, qword ptr [rsp + 40]                   # best_len
    mov r15, qword ptr [rsp + 48]                   # best_dist
    cmp r14, 3; jb .Lxdf_lit
    ja 45f
    cmp r15, 4096; ja .Lxdf_lit
45: lea r8, [rip + .Lxgz_len_base]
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
10: # Insert up to 8 interior match positions into hash table
    lea rcx, [rbx + 1]
    lea r9, [rbx + r14]
    lea r8, [rbx + 8]
    cmp r9, r8; cmova r9, r8
    lea r8, [r13 - 3]
    cmp r9, r8; cmova r9, r8
101:
    cmp rcx, r9; jae 102f
    mov eax, dword ptr [r12 + rcx]
    and eax, 0x00ffffff
    imul eax, eax, -1640531535
    shr eax, 20
    shl rax, 4
    lea r10, [rsp + 64 + rax]
    mov rax, qword ptr [r10 + 0]
    mov edx, dword ptr [r10 + 8]
    mov dword ptr [r10 + 0], ecx
    mov qword ptr [r10 + 4], rax
    mov dword ptr [r10 + 12], edx
    inc rcx
    jmp 101b
102:
    add rbx, r14; jmp 1b
.Lxdf_lit:
    mov rdi, rsp; movzx esi, byte ptr [r12 + rbx]; call .Lxbw_emit_lit
    inc rbx; jmp 1b
.Lxdf_eob:
    mov rdi, rsp; mov esi, 256; call .Lxbw_emit_lit
    cmp dword ptr [rsp+32], 0; je 11f
    mov r8, qword ptr [rsp+8]; cmp r8, qword ptr [rsp+16]; jae 12f
    mov r9, qword ptr [rsp+0]; mov al, byte ptr [rsp+24]; mov byte ptr [r9 + r8], al
12: inc qword ptr [rsp+8]
11: mov rax, qword ptr [rsp+8]                      # fixed_len
    # Stored-block fallback (#184): if fixed Huffman expanded data past stored_len, emit stored blocks!
    test r13, r13; jz 130f
    lea r8, [r13 + 65534]
    xor edx, edx
    mov ecx, 65535
    mov r9, rax                                     # save fixed_len
    mov rax, r8
    div rcx                                         # rax = nblocks
    lea r10, [rax + rax * 4]
    add r10, r13                                    # r10 = stored_len = slen + 5 * nblocks
    cmp r9, r10; jbe 129f
    cmp r10, qword ptr [rsp + 16]; ja 131f          # stored_len > dcap -> -1
    mov r14, qword ptr [rsp + 0]                    # dst
    xor ebx, ebx                                    # src off
    xor r15d, r15d                                  # dst off
125:
    mov r8, r13; sub r8, rbx                        # rem
    cmp r8, 65535; jbe 126f; mov r8d, 65535
126:
    lea rax, [rbx + r8]
    xor ecx, ecx; cmp rax, r13; sete cl             # BFINAL
    mov byte ptr [r14 + r15], cl
    mov word ptr [r14 + r15 + 1], r8w               # LEN (LE)
    mov eax, r8d; not eax
    mov word ptr [r14 + r15 + 3], ax                # ~LEN (LE)
    add r15, 5
    lea rdi, [r14 + r15]
    lea rsi, [r12 + rbx]
    mov rdx, r8
    push r8; push r10
    call xpe_memcpy
    pop r10; pop r8
    add rbx, r8
    add r15, r8
    cmp rbx, r13; jb 125b
    mov rax, r10
    jmp 13f
129:
    mov rax, r9
130:
    cmp rax, qword ptr [rsp+16]; jbe 13f
131:
    mov rax, -1
13: add rsp, 65600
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
    cmp ecx, esi; jae 2f
    mov qword ptr [rdi + 24], r8
    mov dword ptr [rdi + 32], ecx
    mov rax, -1
    ret
2:  mov eax, 1; mov edx, ecx; mov ecx, esi; shl rax, cl; dec rax
    and rax, r8
    shr r8, cl; sub edx, esi
    mov qword ptr [rdi + 24], r8; mov dword ptr [rdi + 32], edx
    ret

# .Lxhuff_build(rdi=htab, rsi=lens_u8, edx=nsym, ecx=mode) -> eax=0 ok, -1 invalid (#680)
# mode: 0=code-length (complete only), 1=lit/len (complete or single 1-bit), 2=dist (complete/empty/single 1-bit)
.Lxhuff_build:
    sub rsp, 40
    mov r10d, ecx
    xor ecx, ecx
1:  mov word ptr [rdi + rcx * 2], 0; inc rcx; cmp rcx, 16; jb 1b
    xor ecx, ecx
2:  cmp ecx, edx; jae 3f
    movzx eax, byte ptr [rsi + rcx]; cmp eax, 16; jae 4f
    inc word ptr [rdi + rax * 2]
4:  inc ecx; jmp 2b
3:  mov word ptr [rdi], 0
    # Validate Kraft inequality: left = 1; for len=1..15: left = left*2 - count[len] (#680)
    mov r8d, 1                                      # left
    xor r9d, r9d                                    # max_len
    mov ecx, 1
20: movzx eax, word ptr [rdi + rcx * 2]
    test eax, eax; jz 21f
    mov r9d, ecx
21: shl r8d, 1
    sub r8d, eax
    js .Lxhb_err                                    # oversubscribed
    inc ecx; cmp ecx, 16; jb 20b
    test r8d, r8d; jz 25f                           # complete code (left == 0)
    # Incomplete code (left > 0):
    test r10d, r10d; jz .Lxhb_err                   # mode 0 (code-length): must be complete
    cmp r10d, 1; jne 22f
    cmp r9d, 1; jne .Lxhb_err                       # mode 1 (lit/len): only single 1-bit code allowed
    jmp 25f
22: cmp r9d, 1; ja .Lxhb_err                        # mode 2 (dist): empty (max_len=0) or single 1-bit code
25: mov word ptr [rsp + 2], 0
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
8:  xor eax, eax
    add rsp, 40; ret
.Lxhb_err:
    mov eax, -1
    add rsp, 40; ret

.Lxhuff_dec:
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; mov r13, rsi
    xor ebx, ebx; xor r14d, r14d; xor r15d, r15d    # code, first, idx
    mov r8d, 1
1:  push r8; mov rdi, r12; mov esi, 1; call .Lxbr_get; pop r8
    test eax, eax; js 4f
    or ebx, eax
    movzx r9d, word ptr [r13 + r8 * 2]
    mov eax, ebx; sub eax, r9d; cmp eax, r14d; jl 2f
    add r15d, r9d; add r14d, r9d; shl r14d, 1; shl ebx, 1
    inc r8d; cmp r8d, 16; jb 1b
4:  mov eax, -1; jmp 3f
2:  sub ebx, r14d; add ebx, r15d
    movzx eax, word ptr [r13 + 32 + rbx * 2]
3:  pop r15; pop r14; pop r13; pop r12; pop rbx; ret

# xpe_inflate_raw(rdi=src, rsi=slen, rdx=dst, rcx=dcap) -> rax=out_len or -1, rdx=in_consumed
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
    mov rdi, rsp; mov esi, 1; call .Lxbr_get; test eax, eax; js .Lxinf_err; mov qword ptr [rsp+2408], rax
    mov rdi, rsp; mov esi, 2; call .Lxbr_get
    test eax, eax; jz .Lxinf_stored
    cmp eax, 1; je .Lxinf_fixed
    cmp eax, 2; je .Lxinf_dyn
    jmp .Lxinf_err
.Lxinf_stored:
    mov esi, dword ptr [rsp+32]; and esi, 7; jz 1f
    mov rdi, rsp; call .Lxbr_get
1:  mov rdi, rsp; mov esi, 16; call .Lxbr_get; test eax, eax; js .Lxinf_err; mov rbx, rax
    mov rdi, rsp; mov esi, 16; call .Lxbr_get; test eax, eax; js .Lxinf_err
    xor eax, ebx; and eax, 0xffff; cmp eax, 0xffff; jne .Lxinf_err
    lea rax, [r14 + rbx]; cmp rax, r13; ja .Lxinf_err
    # Give buffered whole bytes back to br.pos, verify remaining input, then bulk copy (#679)
    mov ecx, dword ptr [rsp+32]; shr ecx, 3         # buffered whole bytes
    mov rsi, qword ptr [rsp+8];  sub rsi, rcx       # true byte offset in src
    mov rax, qword ptr [rsp+16]; sub rax, rsi       # remaining input bytes
    cmp rbx, rax; ja .Lxinf_err
    lea rax, [rsi + rbx]
    mov qword ptr [rsp+8], rax                      # advance br.pos past stored payload
    mov qword ptr [rsp+24], 0                       # clear bitbuf
    mov dword ptr [rsp+32], 0                       # clear bits
    test rbx, rbx; jz .Lxinf_next
    add rsi, qword ptr [rsp+0]                      # src + true_pos
    lea rdi, [r12 + r14]                            # dst + out_pos
    mov rdx, rbx
    call xpe_memcpy
    add r14, rbx
    jmp .Lxinf_next
.Lxinf_fixed:
    xor ecx, ecx
1:  mov al, 8
    cmp ecx, 144; jb 2f; mov al, 9
    cmp ecx, 256; jb 2f; mov al, 7
    cmp ecx, 280; jb 2f; mov al, 8
2:  mov byte ptr [rsp + 2064 + rcx], al; inc ecx; cmp ecx, 288; jb 1b
    lea rdi, [rsp+48]; lea rsi, [rsp+2064]; mov edx, 288; mov ecx, 1; call .Lxhuff_build
    lea rdi, [rsp+2064]; mov esi, 5; mov edx, 32; call xpe_memset
    lea rdi, [rsp+720]; lea rsi, [rsp+2064]; mov edx, 32; mov ecx, 2; call .Lxhuff_build
    jmp .Lxinf_huff
.Lxinf_dyn:
    mov rdi, rsp; mov esi, 5; call .Lxbr_get; test eax, eax; js .Lxinf_err; add eax, 257
    cmp eax, 286; ja .Lxinf_err                     # RFC 1951: HLIT <= 286 (#680)
    mov qword ptr [rsp+2416], rax
    mov rdi, rsp; mov esi, 5; call .Lxbr_get; test eax, eax; js .Lxinf_err; add eax, 1
    cmp eax, 30; ja .Lxinf_err                      # RFC 1951: HDIST <= 30 (#680)
    mov qword ptr [rsp+2424], rax
    mov rdi, rsp; mov esi, 4; call .Lxbr_get; test eax, eax; js .Lxinf_err; add eax, 4;   mov rbx, rax
    lea rdi, [rsp+2384]; xor esi, esi; mov edx, 24; call xpe_memset
    xor r15d, r15d
1:  cmp r15, rbx; jae 2f
    mov rdi, rsp; mov esi, 3; call .Lxbr_get; test eax, eax; js .Lxinf_err
    lea r8, [rip + .Lxgz_cl_ord]; movzx ecx, byte ptr [r8 + r15]
    mov byte ptr [rsp + 2384 + rcx], al; inc r15; jmp 1b
2:  lea rdi, [rsp+1392]; lea rsi, [rsp+2384]; mov edx, 19; xor ecx, ecx; call .Lxhuff_build
    test eax, eax; js .Lxinf_err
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
    push r8; mov rdi, rsp; add rdi, 8; mov esi, 2; call .Lxbr_get; pop r8; test eax, eax; js .Lxinf_err; add eax, 3; jmp 6f
5:  cmp eax, 17; jne 51f
    push r8; mov rdi, rsp; add rdi, 8; mov esi, 3; call .Lxbr_get; pop r8; test eax, eax; js .Lxinf_err; add eax, 3; jmp 6f
51: push r8; mov rdi, rsp; add rdi, 8; mov esi, 7; call .Lxbr_get; pop r8; test eax, eax; js .Lxinf_err; add eax, 11
6:  lea rcx, [r15 + rax]; cmp rcx, rbx; ja .Lxinf_err
61: test eax, eax; jz 3b
    mov byte ptr [rsp + 2064 + r15], r8b; inc r15; dec eax; jmp 61b
7:  cmp byte ptr [rsp + 2064 + 256], 0; je .Lxinf_err # EOB symbol 256 must have non-zero length (#680)
    lea rdi, [rsp+48];  lea rsi, [rsp+2064]; mov edx, dword ptr [rsp+2416]; mov ecx, 1; call .Lxhuff_build
    test eax, eax; js .Lxinf_err
    lea rdi, [rsp+720]; mov rax, qword ptr [rsp+2416]; lea rsi, [rsp + 2064 + rax]; mov edx, dword ptr [rsp+2424]; mov ecx, 2; call .Lxhuff_build
    test eax, eax; js .Lxinf_err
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
    mov rdi, rsp; call .Lxbr_get; test eax, eax; js .Lxinf_err; add ebx, eax
2:  mov rdi, rsp; lea rsi, [rsp+720]; call .Lxhuff_dec
    test eax, eax; js .Lxinf_err; cmp eax, 30; jae .Lxinf_err
    lea r8, [rip + .Lxgz_dist_base]; movzx r15d, word ptr [r8 + rax * 2]
    lea r8, [rip + .Lxgz_dist_ext];  movzx esi, byte ptr [r8 + rax]
    test esi, esi; jz 3f
    mov rdi, rsp; call .Lxbr_get; test eax, eax; js .Lxinf_err; add r15d, eax
3:  test r15, r15; jz .Lxinf_err; cmp r15, r14; ja .Lxinf_err
    lea rax, [r14 + rbx]; cmp rax, r13; ja .Lxinf_err
4:  test rbx, rbx; jz .Lxinf_huff
    mov rcx, r14; sub rcx, r15
    mov al, byte ptr [r12 + rcx]; mov byte ptr [r12 + r14], al
    inc r14; dec rbx; jmp 4b
.Lxinf_next:
    cmp qword ptr [rsp+2408], 0; je .Lxinf_blk
    mov rax, r14
    mov rdx, qword ptr [rsp+8]
    mov ecx, dword ptr [rsp+32]
    shr ecx, 3
    sub rdx, rcx
    jmp .Lxinf_done
.Lxinf_err:
    mov rax, -1
    xor edx, edx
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
    sub rsp, 40
    mov rax, qword ptr [r12+0]          # cur_src
    mov rcx, qword ptr [r12+8]          # slen
    mov qword ptr [rsp+0], rax
    add rcx, rax                        # src_end
    mov qword ptr [rsp+8], rcx
    mov rax, qword ptr [r12+16]         # cur_dst
    mov qword ptr [rsp+16], rax
    mov rax, qword ptr [r12+24]         # rem_dcap
    mov qword ptr [rsp+24], rax
.Lxgz_dec_member:
    mov rbx, qword ptr [rsp+0]          # cur_src
    mov r8,  qword ptr [rsp+8]
    sub r8,  rbx                        # rem_src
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
    lea rbx, [rbx+rcx]                  # deflate_src = cur_src + off
    mov rdi, rbx
    mov rsi, r8; sub rsi, rcx; sub rsi, 8
    mov rdx, qword ptr [rsp+16]         # cur_dst
    mov rcx, qword ptr [rsp+24]         # rem_dcap
    call xpe_inflate_raw                # -> rax = member_out_len, rdx = in_consumed
    test rax, rax; js .Lxpe_ret
    add rbx, rdx                        # trailer_ptr = deflate_src + in_consumed
    cmp eax, dword ptr [rbx+4]; jne .Lxpe_ret_neg1
    mov qword ptr [rsp+32], rax
    mov rdi, qword ptr [rsp+16]
    mov rsi, rax
    call xpe_crc32_raw
    cmp eax, dword ptr [rbx+0]; jne .Lxpe_ret_neg1
    lea rax, [rbx+8]                    # next cur_src
    mov qword ptr [rsp+0], rax
    mov rcx, qword ptr [rsp+32]
    add qword ptr [rsp+16], rcx         # cur_dst += member_out_len
    sub qword ptr [rsp+24], rcx         # rem_dcap -= member_out_len
    mov rdx, qword ptr [rsp+8]          # src_end
.Lxgz_dec_pad:
    cmp rax, rdx; jae .Lxgz_dec_done
    cmp byte ptr [rax], 0; jne 5f
    inc rax; jmp .Lxgz_dec_pad
5:  mov qword ptr [rsp+0], rax
    jmp .Lxgz_dec_member
.Lxgz_dec_done:
    mov rax, qword ptr [rsp+16]
    sub rax, qword ptr [r12+16]         # total_out
    jmp .Lxpe_ret

# ============================================================================
# 3. Zero-Libc DNS Resolver & IPv6 Sockets (Linux + macOS + FreeBSD)
# ============================================================================
# xpe_parse_ipv4(rdi=str, rsi=out4) -> eax=1 ok, 0 fail (decimal octets; rejects leading zeros, #676)
xpe_parse_ipv4:
    test rdi, rdi; jz 8f
    xor ecx, ecx; xor r8d, r8d; xor r9d, r9d
1:  movzx eax, byte ptr [rdi]; inc rdi
    lea edx, [eax - '0']; cmp edx, 9; ja 2f
    test r9d, r9d; jz 11f
    test r8d, r8d; jz 8f                            # reject leading zero (e.g. "01")
11: imul r8d, r8d, 10; add r8d, edx; cmp r8d, 255; ja 8f; inc r9d; jmp 1b
2:  cmp eax, '.'; je 3f; test eax, eax; jnz 8f
3:  test r9d, r9d; jz 8f; cmp ecx, 4; jae 8f
    mov byte ptr [rsi + rcx], r8b; inc ecx; xor r8d, r8d; xor r9d, r9d
    test eax, eax; jnz 1b
    cmp ecx, 4; sete al; movzx eax, al; ret
8:  xor eax, eax; ret

# xpe_parse_ipv6(rdi=str, rsi=out16) -> eax=1 ok, 0 fail (handles ::, ::1, full/compressed, embedded IPv4 #676)
xpe_parse_ipv6:
    sub rsp, 88
    # [rsp+0..15]: head[8], [rsp+16..31]: tail[8], [rsp+32..35]: ip4, [rsp+40..71]: saved regs, [rsp+72]: grp_start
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
    mov qword ptr [rsp+72], rdi                     # group start ptr (for embedded IPv4 fallback)
    xor r10d, r10d; xor r11d, r11d                  # val, digits
1:  movzx eax, byte ptr [rdi]; test eax, eax; jz 2f; cmp eax, ':'; je 2f
    cmp eax, '.'; je .Lxp6_v4
    lea edx, [eax - '0']; cmp edx, 9; jbe 11f
    or eax, 0x20; lea edx, [eax - 'a']; cmp edx, 5; ja .Lxp6_f; add edx, 10
11: cmp r11d, 4; jae .Lxp6_f
    shl r10d, 4; or r10d, edx; inc r11d; inc rdi; jmp 1b
.Lxp6_v4:
    # Embedded IPv4 tail (RFC 4291 §2.2, #676): parse group start as IPv4 into [rsp+32..35]
    mov qword ptr [rsp+40], rsi
    mov qword ptr [rsp+48], rcx
    mov qword ptr [rsp+56], r8
    mov qword ptr [rsp+64], r9
    mov rdi, qword ptr [rsp+72]
    lea rsi, [rsp+32]
    call xpe_parse_ipv4
    mov rsi, qword ptr [rsp+40]
    mov rcx, qword ptr [rsp+48]
    mov r8,  qword ptr [rsp+56]
    mov r9,  qword ptr [rsp+64]
    test eax, eax; jz .Lxp6_f
    movzx r10d, word ptr [rsp+32]; rol r10w, 8      # high 16-bit group
    movzx r11d, word ptr [rsp+34]; rol r11w, 8      # low 16-bit group
    test r9d, r9d; jnz 12f
    cmp ecx, 6; ja .Lxp6_f
    mov word ptr [rsp + rcx * 2], r10w; inc ecx
    mov word ptr [rsp + rcx * 2], r11w; inc ecx
    jmp .Lxp6_b
12: cmp r8d, 6; ja .Lxp6_f
    mov word ptr [rsp + 16 + r8 * 2], r10w; inc r8d
    mov word ptr [rsp + 16 + r8 * 2], r11w; inc r8d
    jmp .Lxp6_b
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
.Lxp6_r: add rsp, 88; ret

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
.Lxdns_conf: .asciz "/etc/resolv.conf"
.Lxdns_ns: .ascii "nameserver"

# xpe_nameservers(rdi=three 32-byte slots) -> eax=count
# Each slot contains a sockaddr followed by its length at +28. Keep the
# configuration local to this lookup so concurrent queries share no state.
xpe_nameservers:
    push rbx; push r12; push r13; push r14
    sub rsp, 4136                         # file [0..4096], IP [4112..4127], token [4128..4135]
    mov r14, rdi
    xor ebx, ebx
    lea rdi, [rip + .Lxdns_conf]
    xor esi, esi; xor edx, edx
    mov eax, 2; mov ecx, 5; call xpe_syscall6  # open(O_RDONLY)
    test rax, rax; js .Lxns_done
    mov r12, rax
    xor r13d, r13d
.Lxns_read:
    mov rdi, r12; lea rsi, [rsp + r13]
    mov edx, 4097; sub rdx, r13
    xor eax, eax; mov ecx, 3; call xpe_syscall6
    cmp rax, -4; je .Lxns_read            # EINTR
    test rax, rax; jz .Lxns_close
    js .Lxns_error
    add r13, rax
    cmp r13, 4097; jb .Lxns_read
    jmp .Lxns_close
.Lxns_error:
    xor r13d, r13d                        # discard partial input on read failure
.Lxns_close:
    mov rdi, r12; mov eax, 3; mov ecx, 6; call xpe_syscall6
    # Accept a final line without a newline only at EOF. Never parse a
    # truncated address at the end of the 4096-byte window.
    cmp r13, 4096; ja .Lxns_truncated
    mov byte ptr [rsp + r13], 10
    inc r13
    jmp .Lxns_start
.Lxns_truncated:
    mov r13d, 4096
.Lxns_start:
    mov r12, rsp
    add r13, rsp
.Lxns_line:
    mov rdi, r12
1:  cmp r12, r13; jae .Lxns_done
    inc r12
    cmp byte ptr [r12 - 1], 10; jne 1b
    mov byte ptr [r12 - 1], 0
    call .Lxns_skip_space
    lea rsi, [rip + .Lxdns_ns]
    mov ecx, 10
    repe cmpsb
    jne .Lxns_line
    mov rdx, rdi
    call .Lxns_skip_space
    cmp rdi, rdx; je .Lxns_line           # require a separator after the keyword
    mov qword ptr [rsp + 4128], rdi
.Lxns_token:
    mov al, byte ptr [rdi]
    cmp al, 32; jbe .Lxns_tail
    cmp al, '#'; je .Lxns_tail
    cmp al, ';'; je .Lxns_tail
    inc rdi; jmp .Lxns_token
.Lxns_tail:
    mov rdx, rdi
    call .Lxns_skip_space
    cmp byte ptr [rdi], '#'; je .Lxns_address
    cmp byte ptr [rdi], ';'; je .Lxns_address
    lea rax, [r12 - 1]
    cmp rdi, rax; jne .Lxns_line          # trailing junk
.Lxns_address:
    mov byte ptr [rdx], 0
    mov rdi, qword ptr [rsp + 4128]
    lea rsi, [r14 + 4]
    call xpe_parse_ipv4
    test eax, eax; jz .Lxns_v6
    mov word ptr [r14], 2                # Linux AF_INET
    test r15, r15; jz 1f
    mov word ptr [r14], 0x0210           # BSD sin_len, sin_family
1:  mov word ptr [r14 + 2], 0x3500
    mov qword ptr [r14 + 8], 0
    mov dword ptr [r14 + 28], 16
    jmp .Lxns_add
.Lxns_v6:
    mov rdi, qword ptr [rsp + 4128]
    lea rsi, [rsp + 4112]
    call xpe_parse_ipv6
    test eax, eax; jz .Lxns_line
    mov rdi, r14; lea rsi, [rsp + 4112]; mov edx, 53
    call xpe_make_sa6
    mov dword ptr [r14 + 28], 28
.Lxns_add:
    add r14, 32
    inc ebx
    cmp ebx, 3; jb .Lxns_line
.Lxns_done:
    mov eax, ebx
    add rsp, 4136
    pop r14; pop r13; pop r12; pop rbx
    ret

.Lxns_skip_space:
    mov al, byte ptr [rdi]
    cmp al, 32; je 1f
    cmp al, 9; je 1f
    cmp al, 13; jne 2f
1:  inc rdi; jmp .Lxns_skip_space
2:  ret

# xpe_dns_query(rdi=host, esi=qtype, rdx=out_ip) -> eax=1 ok, 0 fail
# Use only configured nameservers, with up to three 1-second attempts (#64, #150).
xpe_dns_query:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    sub rsp, 1168
    # [rsp+0..511]: pkt(512B), [rsp+512..1023]: resp(512B)
    # [rsp+1024]: fd, [rsp+1032]: pkt_len, [rsp+1040]: attempt
    # [rsp+1048]: end pointer, [rsp+1056..1151]: three sockaddr slots
    mov r12, rdi; mov r13d, esi; mov r14, rdx
    # 1. Literal IP fast path (never send IP literals or IPv6 zones to DNS, #676)
    cmp r13d, 1; jne 1f
    mov rdi, r12; mov rsi, r14; call xpe_parse_ipv4; test eax, eax; jnz .Lxdns_ok
    mov rdi, r12; mov rsi, rsp; call xpe_parse_ipv6; test eax, eax; jnz .Lxdns_fail
    jmp 15f
1:  mov rdi, r12; mov rsi, r14; call xpe_parse_ipv6; test eax, eax; jnz .Lxdns_ok
    mov rdi, r12; mov rsi, rsp; call xpe_parse_ipv4; test eax, eax; jnz .Lxdns_fail
15: # Reject text containing ':' or '%' (IPv6 zone / malformed IPv6) without DNS (#676)
    test r12, r12; jz .Lxdns_fail
    mov r8, r12
16: movzx eax, byte ptr [r8]; inc r8
    test eax, eax; jz 2f
    cmp eax, '%'; je .Lxdns_fail
    cmp eax, ':'; je .Lxdns_fail
    jmp 16b
2:  # 2. "localhost" / "localhost." fast path
    lea rsi, [rip + .Lxdns_loc]; xor ecx, ecx
3:  movzx eax, byte ptr [r12 + rcx]; movzx edx, byte ptr [rsi + rcx]
    test edx, edx; jz 31f
    test eax, eax; jz 4f
    or eax, 0x20; cmp eax, edx; jne 4f; inc ecx; jmp 3b
31: test eax, eax; jz 315f
    cmp eax, '.'; jne 4f
    cmp byte ptr [r12 + rcx + 1], 0; jne 4f
315: cmp r13d, 1; jne 32f
    mov dword ptr [r14], 0x0100007f; jmp .Lxdns_ok
32: mov qword ptr [r14], 0; mov qword ptr [r14+8], 0; mov byte ptr [r14+15], 1; jmp .Lxdns_ok
4:  mov rdi, rsp; xor esi, esi; mov edx, 512; call xpe_memset
    mov rdi, rsp; mov esi, 2; call xpe_getrandom
    test rax, rax; jnz .Lxdns_fail
    mov byte ptr [rsp+2], 1; mov byte ptr [rsp+5], 1
    mov ebx, 12; mov r8, r12
    cmp byte ptr [r8], 0; je .Lxdns_fail
5:  cmp byte ptr [r8], 0; je 6f
    mov r9, r8
51: mov al, byte ptr [r9]; test al, al; jz 52f; cmp al, '.'; je 52f; inc r9; jmp 51b
52: mov r10, r9; sub r10, r8; test r10, r10; jz .Lxdns_fail; cmp r10, 63; ja .Lxdns_fail
    lea rax, [rbx + r10 + 2]                    # size including length and root octets
    cmp rax, 12 + 255; ja .Lxdns_fail
    mov byte ptr [rsp + rbx], r10b; inc rbx
    lea rdi, [rsp + rbx]; mov rsi, r8; mov rdx, r10; push r9; push r10; call xpe_memcpy; pop r10; pop r9
    add rbx, r10; mov r8, r9; cmp byte ptr [r8], 0; je 6f; inc r8; jmp 5b
6:  mov byte ptr [rsp + rbx], 0; inc rbx
    mov eax, r13d; xchg al, ah; mov word ptr [rsp + rbx], ax; add rbx, 2
    mov word ptr [rsp + rbx], 0x0100; add rbx, 2
    mov qword ptr [rsp + 1032], rbx             # pkt_len
    lea r12, [rsp + 1056]
    mov rdi, r12
    call xpe_nameservers
    test eax, eax; jz .Lxdns_fail
    shl eax, 5; add rax, r12
    mov qword ptr [rsp + 1048], rax
    mov qword ptr [rsp + 1040], 3
.Lxdns_try:
    movzx edi, byte ptr [r12]
    test r15, r15; jz 7f
    movzx edi, byte ptr [r12 + 1]              # Darwin/FreeBSD family follows length
7:  mov esi, 2; xor edx, edx; mov eax, 41; mov ecx, 97; call xpe_syscall6
    test rax, rax; js .Lxdns_advance
    mov qword ptr [rsp + 1024], rax
.Lxdns_connect:
    mov rdi, qword ptr [rsp + 1024]; mov rsi, r12; mov edx, dword ptr [r12 + 28]
    mov eax, 42; mov ecx, 98; call xpe_syscall6 # connect UDP socket to nameserver
    cmp rax, -4; je .Lxdns_connect              # retry on EINTR
    test rax, rax; js .Lxdns_next_try
.Lxdns_send:
    mov rdi, qword ptr [rsp + 1024]; mov rsi, rsp; mov rdx, qword ptr [rsp + 1032]; xor r10d, r10d
    xor r8d, r8d; xor r9d, r9d; mov eax, 44; mov ecx, 133; call xpe_syscall6
    cmp rax, -4; je .Lxdns_send                 # retry on EINTR
    cmp rax, qword ptr [rsp + 1032]; jne .Lxdns_next_try
.Lxdns_poll:
    mov eax, dword ptr [rsp + 1024]; mov dword ptr [rsp + 512], eax
    mov word ptr [rsp + 516], 1; mov word ptr [rsp + 518], 0
    lea rdi, [rsp + 512]; mov esi, 1; mov edx, 1000; mov eax, 7; mov ecx, 230; call xpe_syscall6
    cmp rax, -4; je .Lxdns_poll                 # retry on EINTR
    test rax, rax; jle .Lxdns_next_try
    test word ptr [rsp + 518], 1; jz .Lxdns_next_try
.Lxdns_recv:
    mov rdi, qword ptr [rsp + 1024]; lea rsi, [rsp + 512]; mov edx, 512
    xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 45; mov ecx, 29; call xpe_syscall6
    cmp rax, -4; je .Lxdns_recv                 # retry on EINTR
    cmp rax, 12; jl .Lxdns_next_try
    mov rbx, rax
    mov ax, word ptr [rsp]; cmp ax, word ptr [rsp + 512]; jne .Lxdns_next_try
    # Validate QR == 1 (response) and TC == 0 (not truncated)
    mov al, byte ptr [rsp + 514]; and al, 0x82; cmp al, 0x80; jne .Lxdns_next_try
    mov rdi, qword ptr [rsp + 1024]; mov eax, 3; mov ecx, 6; call xpe_syscall6
    mov al, byte ptr [rsp + 515]; and al, 15
    cmp al, 2; je .Lxdns_advance                # SERVFAIL
    cmp al, 5; je .Lxdns_advance                # REFUSED
    test al, al; jnz .Lxdns_fail               # e.g. NXDOMAIN
    jmp .Lxdns_parse
.Lxdns_next_try:
    mov rdi, qword ptr [rsp + 1024]; mov eax, 3; mov ecx, 6; call xpe_syscall6
.Lxdns_advance:
    dec qword ptr [rsp + 1040]; jz .Lxdns_fail
    add r12, 32
    cmp r12, qword ptr [rsp + 1048]; jb .Lxdns_try
    lea r12, [rsp + 1056]
    jmp .Lxdns_try

.Lxdns_parse:
    lea r8, [rsp + 512]
    movzx r9d, word ptr [r8 + 4]; rol r9w, 8    # qdcount
    test r9d, r9d; jz .Lxdns_fail               # QDCOUNT must be >= 1
    movzx r10d, word ptr [r8 + 6]; rol r10w, 8  # ancount
    # Verify question echo matches query[12..pkt_len) (case-insensitive QNAME + exact QTYPE/QCLASS)
    mov rsi, qword ptr [rsp + 1032]             # pkt_len
    cmp rbx, rsi; jb .Lxdns_fail
    lea rdi, [rsi - 4]                          # qname_end
    mov ecx, 12
85: cmp rcx, rdi; jae 88f
    movzx eax, byte ptr [rsp + rcx]
    movzx edx, byte ptr [r8 + rcx]
    lea r11d, [eax - 'A']; cmp r11d, 25; ja 86f; or eax, 0x20
86: lea r11d, [edx - 'A']; cmp r11d, 25; ja 87f; or edx, 0x20
87: cmp eax, edx; jne .Lxdns_fail
    inc rcx; jmp 85b
88: cmp rcx, rsi; jae 89f
    mov al, byte ptr [rsp + rcx]
    cmp al, byte ptr [r8 + rcx]; jne .Lxdns_fail
    inc rcx; jmp 88b
89: dec r9d
9:  test r9d, r9d; jz 10f
    call .Lxdns_skip_name
    test rcx, rcx; js .Lxdns_fail
    add rcx, 4
    cmp rcx, rbx; ja .Lxdns_fail
    dec r9d; jmp 9b
10: test r10d, r10d; jz .Lxdns_fail
    call .Lxdns_skip_name
    test rcx, rcx; js .Lxdns_fail
    lea rax, [rcx + 10]; cmp rax, rbx; ja .Lxdns_fail
    movzx eax, word ptr [r8 + rcx];     rol ax, 8   # rtype
    movzx esi, word ptr [r8 + rcx + 2]; rol si, 8   # rclass
    movzx edx, word ptr [r8 + rcx + 8]; rol dx, 8   # rdlen
    add rcx, 10
    lea r9, [rcx + rdx]; cmp r9, rbx; ja .Lxdns_fail
    cmp esi, 1; jne 103f                            # CLASS == IN (1)
    cmp eax, r13d; jne 103f
    mov esi, 4; mov edi, 16; cmp r13d, 1; cmovne esi, edi
    cmp edx, esi; jne 103f
    mov rdi, r14; lea rsi, [r8 + rcx]; call xpe_memcpy; jmp .Lxdns_ok
103: add rcx, rdx; dec r10d; jmp 10b
.Lxdns_fail: xor eax, eax; jmp 99f
.Lxdns_ok:   mov eax, 1
99: add rsp, 1168
    pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# Local helper: skip RFC 1035 domain name (r8=resp, rcx=rpos, rbx=rn) -> rcx=new_rpos or -1
.Lxdns_skip_name:
110: cmp rcx, rbx; jae 113f
    movzx eax, byte ptr [r8 + rcx]
    test eax, eax; jz 111f                      # root label (0x00)
    mov edx, eax; and edx, 0xc0
    jz 112f                                     # normal label (00xxxxxx)
    cmp edx, 0xc0; jne 113f                     # reserved label bits (01/10) -> error
    add rcx, 2                                  # compression pointer (11xxxxxx)
    cmp rcx, rbx; ja 113f
    ret
111: inc rcx
    ret
112: lea rcx, [rcx + rax + 1]
    cmp rcx, rbx; ja 113f
    jmp 110b
113: mov rcx, -1
    ret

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

# xpe_fmt_ipv6_alloc(rdi=ip16) -> rax=str (RFC 5952 §4.2 shortest form, #677)
xpe_fmt_ipv6_alloc:
    push rbx; push r12; push r14
    mov rbx, rdi
    mov edi, 48; call r13; mov r12, rax
    # Pre-scan 8 16-bit groups for longest run of >= 2 zero groups (first wins ties)
    mov r11d, 8                                     # best_start (8 = none)
    xor r14d, r14d                                  # best_len
    xor r9d, r9d                                    # cur_start
    xor r10d, r10d                                  # cur_len
    xor ecx, ecx                                    # i = 0..7
0:  cmp word ptr [rbx + rcx * 2], 0; jne 01f
    test r10d, r10d; jnz 02f
    mov r9d, ecx
02: inc r10d
    cmp r10d, r14d; jbe 03f
    mov r14d, r10d
    mov r11d, r9d
    jmp 03f
01: xor r10d, r10d
03: inc ecx; cmp ecx, 8; jb 0b
    cmp r14d, 2; jae 1f
    mov r11d, 8                                     # require >= 2 zero groups to compress
    xor r14d, r14d
1:  lea esi, [r11d + r14d]                          # best_end = best_start + best_len
    mov rdi, r12; lea r8, [rip + .Lxpe_hex_tbl]; xor ecx, ecx
2:  cmp ecx, 8; jae 8f
    cmp ecx, r11d; jne 21f
    mov byte ptr [rdi], ':'; mov byte ptr [rdi+1], ':'; add rdi, 2
    add ecx, r14d
    jmp 2b
21: test ecx, ecx; jz 3f
    cmp ecx, esi; je 3f
    mov byte ptr [rdi], ':'; inc rdi
3:  movzx eax, word ptr [rbx + rcx * 2]; rol ax, 8
    mov edx, 12; xor r9d, r9d
4:  mov r10d, eax; push rcx; mov ecx, edx; shr r10d, cl; pop rcx; and r10d, 15
    test r10d, r10d; jnz 5f; test r9d, r9d; jnz 5f; test edx, edx; jnz 6f
5:  mov r10b, byte ptr [r8 + r10]; mov byte ptr [rdi], r10b; inc rdi; mov r9d, 1
6:  sub edx, 4; jns 4b
    inc ecx; jmp 2b
8:  mov byte ptr [rdi], 0
    mov rax, r12; pop r14; pop r12; pop rbx; ret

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

# xpe_socket6(esi=sock_type) -> rax=fd or <0 (uses r15=os_flag: 0=Linux, 1=Darwin, 2=FreeBSD)
xpe_socket6:
    mov edi, 10; mov edx, 30; test r15, r15; cmovnz edi, edx
    mov edx, 28; cmp r15, 2; cmove edi, edx
    xor edx, edx; mov eax, 41; mov ecx, 97; jmp xpe_syscall6

# xpe_bind6(rdi=ip_str, esi=sock_type, edx=port) -> rax=fd or -errno / -1 (#678)
xpe_bind6:
    push rbx; push r12; push r13
    sub rsp, 64
    mov r12d, esi; mov r13d, edx
    mov rsi, rsp; call xpe_parse_ipv6; test eax, eax; jz 9f
    mov esi, r12d; call xpe_socket6
    test rax, rax; js 91f; mov rbx, rax
    mov dword ptr [rsp + 48], 1
    mov rdi, rbx
    mov esi, 1; mov edx, 0xffff; test r15, r15; cmovnz esi, edx
    mov edx, 2; mov r8d, 4;      test r15, r15; cmovnz edx, r8d
    lea r10, [rsp + 48]; mov r8d, 4; mov eax, 54; mov ecx, 105; call xpe_syscall6
    lea rdi, [rsp + 16]; mov rsi, rsp; mov edx, r13d; call xpe_make_sa6
    mov rdi, rbx; lea rsi, [rsp + 16]; mov edx, 28; mov eax, 49; mov ecx, 104; call xpe_syscall6
    test rax, rax; js 8f
    mov rax, rbx; jmp 91f
8:  mov r12, rax                                    # preserve -errno across close (#678)
    mov rdi, rbx; mov eax, 3; mov ecx, 6; call xpe_syscall6
    mov rax, r12
91: add rsp, 64; pop r13; pop r12; pop rbx; ret
9:  mov rax, -1; jmp 91b

.Lxpe_op_net_listen6:
    sub rsp, 16
    mov rdi, qword ptr [r12+0]; mov esi, 1; mov edx, dword ptr [r12+16]; call xpe_bind6
    test rax, rax; js 91f; mov rbx, rax
    mov dword ptr [rsp], 1
    mov rdi, rbx; mov esi, 6; mov edx, 1; mov r10, rsp; mov r8d, 4; mov eax, 54; mov ecx, 105; call xpe_syscall6
    mov rdi, rbx; mov esi, 4096; mov eax, 50; mov ecx, 106; call xpe_syscall6
    test rax, rax; js 8f
    mov rax, rbx; jmp 91f
8:  mov qword ptr [rsp+8], rax                      # preserve -errno across close (#678)
    mov rdi, rbx; mov eax, 3; mov ecx, 6; call xpe_syscall6
    mov rax, qword ptr [rsp+8]
91: add rsp, 16; jmp .Lxpe_ret

.Lxpe_op_net_connect6:
    sub rsp, 64
    mov rdi, qword ptr [r12+0]; mov esi, 28; mov rdx, rsp; call xpe_dns_query; test eax, eax; jz 9f
    mov esi, 1; call xpe_socket6
    test rax, rax; js 91f; mov rbx, rax
    lea rdi, [rsp+16]; mov rsi, rsp; mov edx, dword ptr [r12+16]; call xpe_make_sa6
    mov rdi, rbx; lea rsi, [rsp+16]; mov edx, 28; mov eax, 42; mov ecx, 98; call xpe_syscall6
    test rax, rax; js 8f
    mov dword ptr [rsp+48], 1
    mov rdi, rbx; mov esi, 6; mov edx, 1; lea r10, [rsp+48]; mov r8d, 4; mov eax, 54; mov ecx, 105; call xpe_syscall6
    mov rax, rbx; jmp 91f
8:  mov qword ptr [rsp+56], rax                     # preserve -errno across close (#678)
    mov rdi, rbx; mov eax, 3; mov ecx, 6; call xpe_syscall6
    mov rax, qword ptr [rsp+56]
91: add rsp, 64; jmp .Lxpe_ret
9:  add rsp, 64; jmp .Lxpe_ret_neg1

.Lxpe_op_net_udp_bind6:
    mov rdi, qword ptr [r12+0]; mov esi, 2; mov edx, dword ptr [r12+16]; call xpe_bind6
    jmp .Lxpe_ret

.Lxpe_op_net_udp_send6:
    sub rsp, 48
    mov rdi, qword ptr [r12+48]; mov esi, 28; mov rdx, rsp; call xpe_dns_query; test eax, eax; jz 9f
    lea rdi, [rsp+16]; mov rsi, rsp; mov edx, dword ptr [r12+64]; call xpe_make_sa6
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+16]; mov rdx, qword ptr [r12+32]
    xor r10d, r10d; lea r8, [rsp+16]; mov r9d, 28; mov eax, 44; mov ecx, 133; call xpe_syscall6
    add rsp, 48; jmp .Lxpe_ret
9:  add rsp, 48; jmp .Lxpe_ret_neg1

.Lxpe_op_net_udp_recv6:
    mov r8, qword ptr [r12+32]
    cmp r8, -1; je 1f
    test r8, r8; jz 9f
    cmp qword ptr [r12+40], 28; jb 9f
1:  sub rsp, 48
    mov qword ptr [rsp+0], 0
    mov qword ptr [rsp+8], 0
    mov qword ptr [rsp+16], 0
    mov qword ptr [rsp+24], 0
    mov dword ptr [rsp+32], 28
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+16]; mov rdx, qword ptr [r12+24]
    xor r10d, r10d; mov r8, rsp; lea r9, [rsp+32]; mov eax, 45; mov ecx, 29; call xpe_syscall6
    test rax, rax; js 2f
    mov r8, qword ptr [r12+32]
    cmp r8, -1; je 2f
    mov rcx, qword ptr [rsp+0];  mov qword ptr [r8+0], rcx
    mov rcx, qword ptr [rsp+8];  mov qword ptr [r8+8], rcx
    mov rcx, qword ptr [rsp+16]; mov qword ptr [r8+16], rcx
    mov ecx, dword ptr [rsp+24]; mov dword ptr [r8+24], ecx
2:  add rsp, 48; jmp .Lxpe_ret
9:  jmp .Lxpe_ret_neg1

.Lxpe_op_net_udp_send_bytes6:
    mov rdi, qword ptr [r12+0]
    cmp rdi, 0x7fffffff; ja 9f
    mov r8, qword ptr [r12+48]
    test r8, r8; jz 9f
    cmp qword ptr [r12+56], 28; jb 9f
    mov rsi, qword ptr [r12+16]
    mov rdx, qword ptr [r12+24]
    mov rax, qword ptr [r12+32]
    xor ecx, ecx
    test rax, rax; cmovs rax, rcx
    cmp rax, rdx; cmovb rdx, rax
    xor r10d, r10d
    mov ecx, 0x4000
    test r15, r15; cmovz r10d, ecx
    mov ecx, 0x20000
    cmp r15, 2; cmove r10d, ecx
    mov r9d, 28
    mov eax, 44; mov ecx, 133; call xpe_syscall6
    jmp .Lxpe_ret
9:  jmp .Lxpe_ret_neg1
