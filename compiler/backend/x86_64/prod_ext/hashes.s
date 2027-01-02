# compiler/backend/x86_64/prod_ext/hashes.s
# Pure x86_64 Assembly: SHA-1, SHA-256, SHA-384, SHA-512, HMAC, HKDF

# ============================================================================
# 1. SHA-1: xpe_sha1_raw(rdi=in, rsi=len, rdx=out20)
#    Runtime-dispatches to SHA-NI (if CPUID leaf 7 EBX[29] & SSSE3),
#    otherwise uses SSE2-scheduled unrolled 5-round-per-step compression.
# ============================================================================
xpe_sha1_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 168
    # [rsp+0..19]: H[5], [rsp+24]: has_shani, [rsp+32..159]: pad(128B)
    mov r12, rdi; mov r13, rsi; mov r14, rdx
    mov rax, 0xEFCDAB8967452301
    mov qword ptr [rsp], rax
    mov rax, 0x1032547698BADCFE
    mov qword ptr [rsp + 8], rax
    mov dword ptr [rsp + 16], 0xC3D2E1F0
    # Detect SSSE3 (leaf 1 ECX bit 9) + SHA-NI (leaf 7 EBX bit 29)
    xor r15d, r15d
    xor eax, eax; cpuid
    cmp eax, 7; jb 0f
    mov eax, 1; cpuid
    bt ecx, 9; jnc 0f
    mov eax, 7; xor ecx, ecx; cpuid
    bt ebx, 29; jnc 0f
    mov r15d, 1
0:  mov rdx, r13; shr rdx, 6
    jz 1f
    mov rdi, rsp; mov rsi, r12
    test r15d, r15d; jnz 10f
    call .Lxs1_sse2; jmp 1f
10: call .Lxs1_ni
1:  # Build 1 or 2 final padded blocks in [rsp+32..159]
    pxor xmm0, xmm0
    movups xmmword ptr [rsp + 32], xmm0
    movups xmmword ptr [rsp + 48], xmm0
    movups xmmword ptr [rsp + 64], xmm0
    movups xmmword ptr [rsp + 80], xmm0
    movups xmmword ptr [rsp + 96], xmm0
    movups xmmword ptr [rsp + 112], xmm0
    movups xmmword ptr [rsp + 128], xmm0
    movups xmmword ptr [rsp + 144], xmm0
    mov rcx, r13; and rcx, 63
    lea rsi, [r12 + r13]; sub rsi, rcx
    lea rdi, [rsp + 32]
    lea edx, [ecx + 8 + 64]
    rep movsb
    mov byte ptr [rdi], 0x80
    shr edx, 6                              # 1 or 2 final blocks
    mov ebx, edx
    shl edx, 6
    lea rax, [r13 * 8]; bswap rax
    mov qword ptr [rsp + rdx + 32 - 8], rax
    mov rdi, rsp; lea rsi, [rsp + 32]; mov edx, ebx
    test r15d, r15d; jnz 20f
    call .Lxs1_sse2; jmp 2f
20: call .Lxs1_ni
2:  xor ecx, ecx
4:  mov eax, dword ptr [rsp + rcx * 4]; bswap eax
    mov dword ptr [r14 + rcx * 4], eax
    inc rcx; cmp rcx, 5; jb 4b
    add rsp, 168
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# One round: e += W + K + f(b, c, d) + (a rol 5), b = b ror 2. r8 = &W, r9d = K.
.macro XS1R f, i, a, b, c, d, e
    add \e, dword ptr [r8 + \i * 4]
    add \e, r9d
    .ifc \f, choose
    mov esi, \c
    xor esi, \d
    and esi, \b
    xor esi, \d
    .endif
    .ifc \f, parity
    mov esi, \b
    xor esi, \c
    xor esi, \d
    .endif
    .ifc \f, majority
    mov esi, \b
    mov edi, \b
    xor esi, \c
    and edi, \c
    and esi, \d
    add \e, edi
    .endif
    add \e, esi
    mov edi, \a
    rol edi, 5
    add \e, edi
    ror \b, 2
.endm
.macro XS1R5 f
    XS1R \f, 0, eax, ebx, ecx, edx, ebp
    XS1R \f, 1, ebp, eax, ebx, ecx, edx
    XS1R \f, 2, edx, ebp, eax, ebx, ecx
    XS1R \f, 3, ecx, edx, ebp, eax, ebx
    XS1R \f, 4, ebx, ecx, edx, ebp, eax
    add r8, 20
    cmp r8, r12
    jb 2b
    add r12, 80
.endm
.macro XS1W
    movaps xmm1, xmmword ptr [r11 - 32]
    shufpd xmm1, xmm0, 1
    pxor xmm1, xmmword ptr [r11 - 64]
    pxor xmm1, xmmword ptr [r11 - 112]
    pxor xmm1, xmmword ptr [r11 - 128]
    movaps xmm0, xmm1
    pslld xmm0, 2
    psrld xmm1, 30
    por xmm0, xmm1
    movaps xmmword ptr [r11], xmm0
    add r11, 16
.endm

# .Lxs1_sse2(rdi=state20, rsi=data, rdx=nblocks)
.p2align 4
.Lxs1_sse2:
    push rbx; push rbp; push r12; push r13; push r14
    mov r10, rdi; mov r13, rsi; mov r14, rdx
    mov rax, rsp; and rsp, -16; sub rsp, 336
    mov qword ptr [rsp + 320], rax
1:  mov r8, rsp; lea r11, [rsp + 64]
2:  movups xmm0, xmmword ptr [r13]
    movaps xmm1, xmm0
    psllw xmm0, 8; psrlw xmm1, 8; por xmm0, xmm1
    pshuflw xmm0, xmm0, 0xB1; pshufhw xmm0, xmm0, 0xB1
    movaps xmmword ptr [r8], xmm0
    add r13, 16; add r8, 16; cmp r8, r11; jne 2b
    mov r8, rsp; lea r12, [rsp + 80]
    mov eax, dword ptr [r10]
    mov ebx, dword ptr [r10 + 4]
    mov ecx, dword ptr [r10 + 8]
    mov edx, dword ptr [r10 + 12]
    mov ebp, dword ptr [r10 + 16]
    mov r9d, 0x5A827999
2:  movaps xmm1, xmmword ptr [r11 - 64]
    movaps xmm2, xmm1
    shufpd xmm1, xmmword ptr [r11 - 48], 1
    pxor xmm2, xmm1; pxor xmm2, xmmword ptr [r11 - 32]
    psrldq xmm0, 4; pxor xmm0, xmm2
    movaps xmm1, xmm0; movaps xmm2, xmm0
    pslldq xmm2, 12; paddd xmm0, xmm0; psrld xmm1, 31
    movaps xmm3, xmm2; por xmm0, xmm1
    pslld xmm2, 2; psrld xmm3, 30; pxor xmm0, xmm2; pxor xmm0, xmm3
    movaps xmmword ptr [r11], xmm0; add r11, 16
    XS1R5 choose
    mov r9d, 0x6ED9EBA1; call 8f
    mov r9d, 0x8F1BBCDC
2:  XS1W
    XS1R5 majority
    mov r9d, 0xCA62C1D6; call 8f
    add dword ptr [r10], eax
    add dword ptr [r10 + 4], ebx
    add dword ptr [r10 + 8], ecx
    add dword ptr [r10 + 12], edx
    add dword ptr [r10 + 16], ebp
    dec r14; jnz 1b
    mov rsp, qword ptr [rsp + 320]
    pop r14; pop r13; pop r12; pop rbp; pop rbx; ret
8:
2:  XS1W
    XS1R5 parity
    ret

.macro XS1N k
    .if \k
    mov ecx, 5
    .endif
2:  sha1nexte xmm1, xmm3
3:  movaps xmm2, xmm0
    sha1rnds4 xmm0, xmm1, \k
    movaps xmm1, xmm2
    sha1msg1 xmm3, xmm4
    xorps xmm3, xmm5
    sha1msg2 xmm3, xmm6
    movaps xmm2, xmm3; movaps xmm3, xmm4; movaps xmm4, xmm5; movaps xmm5, xmm6; movaps xmm6, xmm2
    dec ecx; jnz 2b
.endm

# .Lxs1_ni(rdi=state20, rsi=data, rdx=nblocks)
.p2align 4
.Lxs1_ni:
    movups xmm0, xmmword ptr [rdi]
    pshufd xmm0, xmm0, 0x1B
    movd xmm1, dword ptr [rdi + 16]
    pslldq xmm1, 12
    movaps xmm7, xmmword ptr [rip + .Lxs1_shuf]
1:  movaps xmm8, xmm0; movaps xmm9, xmm1
    movups xmm3, xmmword ptr [rsi];      pshufb xmm3, xmm7
    movups xmm4, xmmword ptr [rsi + 16]; pshufb xmm4, xmm7
    movups xmm5, xmmword ptr [rsi + 32]; pshufb xmm5, xmm7
    movups xmm6, xmmword ptr [rsi + 48]; pshufb xmm6, xmm7
    paddd xmm1, xmm3
    mov ecx, 5; jmp 3f
    XS1N 0
    XS1N 1
    XS1N 2
    XS1N 3
    sha1nexte xmm1, xmm9
    paddd xmm0, xmm8
    add rsi, 64
    dec rdx; jnz 1b
    pshufd xmm0, xmm0, 0x1B
    movups xmmword ptr [rdi], xmm0
    psrldq xmm1, 12
    movd dword ptr [rdi + 16], xmm1
    ret

.p2align 4
.Lxs1_shuf: .quad 0x08090A0B0C0D0E0F, 0x0001020304050607

# ============================================================================
# 2. SHA-256: xpe_sha256_raw(rdi=in, rsi=len, rdx=out32)
#    Runtime-dispatches to SHA-NI (CPUID leaf 7 EBX[29] & SSSE3),
#    falling back to scalar compression on non-SHA-NI CPUs.
# ============================================================================
xpe_sha256_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 424
    # [rsp+0..31]: H[8], [rsp+32..159]: pad(128B), [rsp+160..415]: W[64](256B)
    mov r12, rdi; mov r13, rsi; mov r14, rdx
    lea rsi, [rip + .Lxs256_iv]
    mov rdi, rsp; mov edx, 32; call xpe_memcpy
    # Detect SSSE3 (leaf 1 ECX bit 9) + SHA-NI (leaf 7 EBX bit 29); cpuid clobbers eax..edx
    xor r15d, r15d
    xor eax, eax; cpuid
    cmp eax, 7; jb 0f
    mov eax, 1; cpuid
    bt ecx, 9; jnc 0f
    mov eax, 7; xor ecx, ecx; cpuid
    bt ebx, 29; jnc 0f
    mov r15d, 1
0:  mov rbx, r12; mov r12, r13
    mov rdx, r12; shr rdx, 6
    jz 2f
    test r15d, r15d; jz 1f
    mov rdi, rsp; mov rsi, rbx; call .Lxs256_ni
    mov rax, r12; and rax, -64
    add rbx, rax; and r12, 63
    jmp 2f
1:  cmp r12, 64; jb 2f
    mov rdi, rbx; mov rsi, rsp; lea rdx, [rsp + 160]; call .Lxs256_comp
    add rbx, 64; sub r12, 64; jmp 1b
2:  pxor xmm0, xmm0
    movups xmmword ptr [rsp + 32], xmm0
    movups xmmword ptr [rsp + 48], xmm0
    movups xmmword ptr [rsp + 64], xmm0
    movups xmmword ptr [rsp + 80], xmm0
    movups xmmword ptr [rsp + 96], xmm0
    movups xmmword ptr [rsp + 112], xmm0
    movups xmmword ptr [rsp + 128], xmm0
    movups xmmword ptr [rsp + 144], xmm0
    lea rdi, [rsp + 32]; mov rsi, rbx; mov rdx, r12; call xpe_memcpy
    mov byte ptr [rsp + 32 + r12], 0x80
    mov rax, r13; shl rax, 3; bswap rax
    cmp r12, 56; jae 3f
    mov qword ptr [rsp + 32 + 56], rax
    mov edx, 1; jmp 35f
3:  mov qword ptr [rsp + 32 + 120], rax
    mov edx, 2
35: test r15d, r15d; jz 36f
    mov rdi, rsp; lea rsi, [rsp + 32]; call .Lxs256_ni
    jmp 38f
36: mov r12d, edx
    lea rdi, [rsp + 32]; mov rsi, rsp; lea rdx, [rsp + 160]; call .Lxs256_comp
    cmp r12d, 1; je 38f
    lea rdi, [rsp + 96]; mov rsi, rsp; lea rdx, [rsp + 160]; call .Lxs256_comp
38: xor ecx, ecx
4:  mov eax, dword ptr [rsp + rcx * 4]; bswap eax
    mov dword ptr [r14 + rcx * 4], eax
    inc rcx; cmp rcx, 8; jb 4b
    add rsp, 424
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

.macro XS256_NI_R4 m0, m1, m2, m3, koff, do_msg
    movdqa xmm0, \m0
    paddd  xmm0, xmmword ptr [r8 + \koff]
    sha256rnds2 xmm6, xmm5
    .if \do_msg
    sha256msg1 \m0, \m1
    movdqa xmm7, \m3
    palignr xmm7, \m2, 4
    paddd \m0, xmm7
    sha256msg2 \m0, \m3
    .endif
    pshufd xmm0, xmm0, 0x0E
    sha256rnds2 xmm5, xmm6
.endm

# .Lxs256_ni(rdi=state32, rsi=data, rdx=nblocks)
.p2align 4
.Lxs256_ni:
    movdqu xmm5, xmmword ptr [rdi]
    movdqu xmm6, xmmword ptr [rdi + 16]
    pshufd xmm5, xmm5, 0x1B
    pshufd xmm6, xmm6, 0x1B
    movdqa xmm7, xmm6
    punpckhqdq xmm7, xmm5                   # STATE0 = (F, E, B, A)
    punpcklqdq xmm6, xmm5                   # STATE1 = (H, G, D, C)
    movdqa xmm5, xmm7
    movdqa xmm10, xmmword ptr [rip + .Lxs256_shuf]
1:  movdqa xmm8, xmm5; movdqa xmm9, xmm6
    movdqu xmm1, xmmword ptr [rsi];      pshufb xmm1, xmm10
    movdqu xmm2, xmmword ptr [rsi + 16]; pshufb xmm2, xmm10
    movdqu xmm3, xmmword ptr [rsi + 32]; pshufb xmm3, xmm10
    movdqu xmm4, xmmword ptr [rsi + 48]; pshufb xmm4, xmm10
    lea r8, [rip + .Lxs256_k]
    mov ecx, 3
2:  XS256_NI_R4 xmm1, xmm2, xmm3, xmm4,  0, 1
    XS256_NI_R4 xmm2, xmm3, xmm4, xmm1, 16, 1
    XS256_NI_R4 xmm3, xmm4, xmm1, xmm2, 32, 1
    XS256_NI_R4 xmm4, xmm1, xmm2, xmm3, 48, 1
    add r8, 64
    dec ecx; jnz 2b
    XS256_NI_R4 xmm1, xmm2, xmm3, xmm4,  0, 0
    XS256_NI_R4 xmm2, xmm3, xmm4, xmm1, 16, 0
    XS256_NI_R4 xmm3, xmm4, xmm1, xmm2, 32, 0
    XS256_NI_R4 xmm4, xmm1, xmm2, xmm3, 48, 0
    paddd xmm5, xmm8
    paddd xmm6, xmm9
    add rsi, 64
    dec rdx; jnz 1b
    movdqa xmm7, xmm6
    punpckhqdq xmm7, xmm5                   # (D, C, B, A)
    punpcklqdq xmm6, xmm5                   # (H, G, F, E)
    pshufd xmm7, xmm7, 0x1B                 # (A, B, C, D)
    pshufd xmm6, xmm6, 0x1B                 # (E, F, G, H)
    movdqu xmmword ptr [rdi], xmm7
    movdqu xmmword ptr [rdi + 16], xmm6
    ret
.purgem XS256_NI_R4

.p2align 4
.Lxs256_shuf: .byte 3,2,1,0, 7,6,5,4, 11,10,9,8, 15,14,13,12

.Lxs256_comp:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 48
    mov qword ptr [rsp + 0], rsi
    mov qword ptr [rsp + 8], rdx
    xor ecx, ecx
1:  mov eax, dword ptr [rdi + rcx * 4]; bswap eax
    mov dword ptr [rdx + rcx * 4], eax
    inc rcx; cmp rcx, 16; jb 1b
2:  mov eax, dword ptr [rdx + rcx * 4 - 60]
    mov ebx, eax; ror ebx, 7
    mov r8d, eax; ror r8d, 18; xor ebx, r8d
    shr eax, 3; xor ebx, eax                # s0
    mov eax, dword ptr [rdx + rcx * 4 - 8]
    mov r9d, eax; ror r9d, 17
    mov r8d, eax; ror r8d, 19; xor r9d, r8d
    shr eax, 10; xor r9d, eax               # s1
    add ebx, dword ptr [rdx + rcx * 4 - 64]
    add ebx, dword ptr [rdx + rcx * 4 - 28]
    add ebx, r9d
    mov dword ptr [rdx + rcx * 4], ebx
    inc rcx; cmp rcx, 64; jb 2b

    mov r8d,  dword ptr [rsi + 0]
    mov r9d,  dword ptr [rsi + 4]
    mov r10d, dword ptr [rsi + 8]
    mov r11d, dword ptr [rsi + 12]
    mov r12d, dword ptr [rsi + 16]
    mov r13d, dword ptr [rsi + 20]
    mov r14d, dword ptr [rsi + 24]
    mov r15d, dword ptr [rsi + 28]
    lea rdi, [rip + .Lxs256_k]
    xor ecx, ecx
3:  mov eax, r12d; ror eax, 6
    mov ebx, r12d; ror ebx, 11; xor eax, ebx
    mov ebx, r12d; ror ebx, 25; xor eax, ebx        # S1
    mov ebx, r13d; xor ebx, r14d; and ebx, r12d; xor ebx, r14d # Ch
    add eax, r15d; add eax, ebx
    add eax, dword ptr [rdi + rcx * 4]
    add eax, dword ptr [rdx + rcx * 4]              # t1 in eax
    mov ebx, r8d; ror ebx, 2
    mov esi, r8d; ror esi, 13; xor ebx, esi
    mov esi, r8d; ror esi, 22; xor ebx, esi         # S0
    mov esi, r8d; and esi, r9d
    mov dword ptr [rsp + 16], eax
    mov eax, r8d; or eax, r9d; and eax, r10d; or esi, eax # Maj
    add ebx, esi                                    # t2 in ebx
    mov eax, dword ptr [rsp + 16]                   # t1
    mov r15d, r14d; mov r14d, r13d; mov r13d, r12d
    mov r12d, r11d; add r12d, eax
    mov r11d, r10d; mov r10d, r9d; mov r9d, r8d
    lea r8d, [eax + ebx]
    inc rcx; cmp rcx, 64; jb 3b

    mov rsi, qword ptr [rsp + 0]
    add dword ptr [rsi + 0],  r8d
    add dword ptr [rsi + 4],  r9d
    add dword ptr [rsi + 8],  r10d
    add dword ptr [rsi + 12], r11d
    add dword ptr [rsi + 16], r12d
    add dword ptr [rsi + 20], r13d
    add dword ptr [rsi + 24], r14d
    add dword ptr [rsi + 28], r15d
    add rsp, 48
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

.p2align 4
.Lxs256_iv:
    .long 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    .long 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
.Lxs256_k:
    .long 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5
    .long 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174
    .long 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da
    .long 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967
    .long 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85
    .long 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070
    .long 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3
    .long 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2

# ============================================================================
# 3. SHA-384 & SHA-512: xpe_sha512_raw(rdi=in, rsi=len, rdx=out, rcx=is384)
# ============================================================================
xpe_sha512_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 864
    # [rsp+0..63]: H[8], [rsp+64..191]: pad(128B), [rsp+192..831]: W[80](640B)
    mov rbx, rdi; mov r12, rsi; mov r13, rsi; mov r14, rdx; mov r15, rcx
    lea rsi, [rip + .Lxs512_iv]
    test r15, r15; jz 0f
    lea rsi, [rip + .Lxs384_iv]
0:  mov rdi, rsp; mov edx, 64; call xpe_memcpy
1:  cmp r12, 128; jb 2f
    mov rdi, rbx; mov rsi, rsp; lea rdx, [rsp + 192]; call .Lxs512_comp
    add rbx, 128; sub r12, 128; jmp 1b
2:  lea rdi, [rsp + 64]; xor esi, esi; mov edx, 128; call xpe_memset
    lea rdi, [rsp + 64]; mov rsi, rbx; mov rdx, r12; call xpe_memcpy
    mov byte ptr [rsp + 64 + r12], 0x80
    cmp r12, 112; jb 3f
    lea rdi, [rsp + 64]; mov rsi, rsp; lea rdx, [rsp + 192]; call .Lxs512_comp
    lea rdi, [rsp + 64]; xor esi, esi; mov edx, 128; call xpe_memset
3:  mov rax, r13; shr rax, 61; bswap rax; mov qword ptr [rsp + 64 + 112], rax
    mov rax, r13; shl rax, 3;  bswap rax; mov qword ptr [rsp + 64 + 120], rax
    lea rdi, [rsp + 64]; mov rsi, rsp; lea rdx, [rsp + 192]; call .Lxs512_comp
    mov r8d, 8; test r15, r15; jz 4f; mov r8d, 6
4:  xor ecx, ecx
5:  mov rax, qword ptr [rsp + rcx * 8]; bswap rax
    mov qword ptr [r14 + rcx * 8], rax
    inc rcx; cmp rcx, r8; jb 5b
    add rsp, 864
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

.macro XS512R a, b, c, d, e, f, g, h, off
    add \h, qword ptr [rdi + \off]
    add \h, qword ptr [rdx + \off]
    mov rax, \e; ror rax, 14
    mov rbx, \e; ror rbx, 18; xor rax, rbx
    mov rbx, \e; ror rbx, 41; xor rax, rbx
    mov rsi, \f; xor rsi, \g; and rsi, \e; xor rsi, \g
    add \h, rax
    add \h, rsi
    add \d, \h
    mov rax, \a; ror rax, 28
    mov rbx, \a; ror rbx, 34; xor rax, rbx
    mov rbx, \a; ror rbx, 39; xor rax, rbx
    add \h, rax
    mov rsi, \a; mov rax, \a
    or  rsi, \b; and rax, \b
    and rsi, \c; or  rsi, rax
    add \h, rsi
.endm

.Lxs512_comp:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 24
    mov qword ptr [rsp + 0], rsi
    xor ecx, ecx
1:  mov rax, qword ptr [rdi + rcx * 8]; bswap rax
    mov qword ptr [rdx + rcx * 8], rax
    inc rcx; cmp rcx, 16; jb 1b
2:  mov rax, qword ptr [rdx + rcx * 8 - 120]
    mov rbx, rax; ror rbx, 1
    mov r8,  rax; ror r8, 8; xor rbx, r8
    shr rax, 7; xor rbx, rax
    mov rax, qword ptr [rdx + rcx * 8 - 16]
    mov r9,  rax; ror r9, 19
    mov r8,  rax; ror r8, 61; xor r9, r8
    shr rax, 6; xor r9, rax
    add rbx, qword ptr [rdx + rcx * 8 - 128]
    add rbx, qword ptr [rdx + rcx * 8 - 56]
    add rbx, r9
    mov qword ptr [rdx + rcx * 8], rbx
    inc rcx; cmp rcx, 80; jb 2b

    mov r8,  qword ptr [rsi + 0]
    mov r9,  qword ptr [rsi + 8]
    mov r10, qword ptr [rsi + 16]
    mov r11, qword ptr [rsi + 24]
    mov r12, qword ptr [rsi + 32]
    mov r13, qword ptr [rsi + 40]
    mov r14, qword ptr [rsi + 48]
    mov r15, qword ptr [rsi + 56]
    lea rdi, [rip + .Lxs512_k]
    mov ecx, 10
.p2align 4
3:  XS512R r8,  r9,  r10, r11, r12, r13, r14, r15,  0
    XS512R r15, r8,  r9,  r10, r11, r12, r13, r14,  8
    XS512R r14, r15, r8,  r9,  r10, r11, r12, r13, 16
    XS512R r13, r14, r15, r8,  r9,  r10, r11, r12, 24
    XS512R r12, r13, r14, r15, r8,  r9,  r10, r11, 32
    XS512R r11, r12, r13, r14, r15, r8,  r9,  r10, 40
    XS512R r10, r11, r12, r13, r14, r15, r8,  r9,  48
    XS512R r9,  r10, r11, r12, r13, r14, r15, r8,  56
    add rdi, 64
    add rdx, 64
    dec ecx; jnz 3b

    mov rsi, qword ptr [rsp + 0]
    add qword ptr [rsi + 0],  r8
    add qword ptr [rsi + 8],  r9
    add qword ptr [rsi + 16], r10
    add qword ptr [rsi + 24], r11
    add qword ptr [rsi + 32], r12
    add qword ptr [rsi + 40], r13
    add qword ptr [rsi + 48], r14
    add qword ptr [rsi + 56], r15
    add rsp, 24
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret
.purgem XS512R

.p2align 4
.Lxs384_iv:
    .quad 0xcbbb9d5dc1059ed8, 0x629a292a367cd507, 0x9159015a3070dd17, 0x152fecd8f70e5939
    .quad 0x67332667ffc00b31, 0x8eb44a8768581511, 0xdb0c2e0d64f98fa7, 0x47b5481dbefa4fa4
.Lxs512_iv:
    .quad 0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1
    .quad 0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179
.Lxs512_k:
    .quad 0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc
    .quad 0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118
    .quad 0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2
    .quad 0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694
    .quad 0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65
    .quad 0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5
    .quad 0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4
    .quad 0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70
    .quad 0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df
    .quad 0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b
    .quad 0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30
    .quad 0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8
    .quad 0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8
    .quad 0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3
    .quad 0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec
    .quad 0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b
    .quad 0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178
    .quad 0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b
    .quad 0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c
    .quad 0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817

# ============================================================================
# 4. HMAC-SHA256, HMAC-SHA384/512, HKDF-SHA256
# ============================================================================
# xpe_hmac_sha256_raw(rdi=key, rsi=klen, rdx=msg, rcx=mlen, r8=out32) (uses r13=alloc_fn)
xpe_hmac_sha256_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14; push r15
    sub rsp, 224
    # [rsp+0..63]: kbuf, [rsp+64..127]: opad, [rsp+128..159]: inner32, [rsp+160..199]: saved args
    mov qword ptr [rsp + 160], rdi; mov qword ptr [rsp + 168], rsi
    mov qword ptr [rsp + 176], rdx; mov qword ptr [rsp + 184], rcx; mov qword ptr [rsp + 192], r8
    mov rdi, rsp; xor esi, esi; mov edx, 64; call xpe_memset
    mov rsi, qword ptr [rsp + 168]
    cmp rsi, 64; ja 1f
    mov rdi, rsp; mov rsi, qword ptr [rsp + 160]; mov rdx, qword ptr [rsp + 168]; call xpe_memcpy
    jmp 2f
1:  mov rdi, qword ptr [rsp + 160]; mov rdx, rsp; call xpe_sha256_raw
2:  mov rdi, qword ptr [rsp + 184]; add rdi, 64; call r13
    mov rbx, rax
    xor ecx, ecx
3:  mov al, byte ptr [rsp + rcx]; xor al, 0x36; mov byte ptr [rbx + rcx], al
    inc rcx; cmp rcx, 64; jb 3b
    lea rdi, [rbx + 64]; mov rsi, qword ptr [rsp + 176]; mov rdx, qword ptr [rsp + 184]; call xpe_memcpy
    mov rdi, rbx; mov rsi, qword ptr [rsp + 184]; add rsi, 64; lea rdx, [rsp + 128]; call xpe_sha256_raw
    xor ecx, ecx
4:  mov al, byte ptr [rsp + rcx]; xor al, 0x5c; mov byte ptr [rsp + 64 + rcx], al
    inc rcx; cmp rcx, 64; jb 4b
    lea rdi, [rsp + 64]; mov esi, 96; mov rdx, qword ptr [rsp + 192]; call xpe_sha256_raw
    add rsp, 224
    pop r15; pop r14; pop r12; pop rbx; pop rbp; ret

# xpe_hmac_sha512_raw(rdi=key, rsi=klen, rdx=msg, rcx=mlen, r8=out, r9=is384)
xpe_hmac_sha512_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14; push r15
    sub rsp, 384
    # [rsp+0..127]: kbuf, [rsp+128..255]: opad, [rsp+256..319]: inner64
    mov qword ptr [rsp + 320], rdi; mov qword ptr [rsp + 328], rsi
    mov qword ptr [rsp + 336], rdx; mov qword ptr [rsp + 344], rcx
    mov qword ptr [rsp + 352], r8;  mov qword ptr [rsp + 360], r9
    mov rdi, rsp; xor esi, esi; mov edx, 128; call xpe_memset
    mov rsi, qword ptr [rsp + 328]
    cmp rsi, 128; ja 1f
    mov rdi, rsp; mov rsi, qword ptr [rsp + 320]; mov rdx, qword ptr [rsp + 328]; call xpe_memcpy
    jmp 2f
1:  mov rdi, qword ptr [rsp + 320]; mov rdx, rsp; mov rcx, qword ptr [rsp + 360]; call xpe_sha512_raw
2:  mov rdi, qword ptr [rsp + 344]; add rdi, 128; call r13
    mov rbx, rax
    xor ecx, ecx
3:  mov al, byte ptr [rsp + rcx]; xor al, 0x36; mov byte ptr [rbx + rcx], al
    inc rcx; cmp rcx, 128; jb 3b
    lea rdi, [rbx + 128]; mov rsi, qword ptr [rsp + 336]; mov rdx, qword ptr [rsp + 344]; call xpe_memcpy
    mov rdi, rbx; mov rsi, qword ptr [rsp + 344]; add rsi, 128
    lea rdx, [rsp + 256]; mov rcx, qword ptr [rsp + 360]; call xpe_sha512_raw
    xor ecx, ecx
4:  mov al, byte ptr [rsp + rcx]; xor al, 0x5c; mov byte ptr [rsp + 128 + rcx], al
    inc rcx; cmp rcx, 128; jb 4b
    lea rdi, [rsp + 128]
    mov rcx, qword ptr [rsp + 360]
    mov esi, 192; test rcx, rcx; jz 5f; mov esi, 176
5:  mov rdx, qword ptr [rsp + 352]; call xpe_sha512_raw
    add rsp, 384
    pop r15; pop r14; pop r12; pop rbx; pop rbp; ret

# xpe_hkdf_expand_raw(rdi=prk32, rsi=info, rdx=ilen, rcx=out, r8=olen)
xpe_hkdf_expand_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14; push r15
    sub rsp, 608
    # [rsp+0..31]: T, [rsp+32..543]: msg(512B), [rsp+544..599]: locals
    mov qword ptr [rsp + 544], rdi; mov qword ptr [rsp + 552], rsi
    mov qword ptr [rsp + 560], rdx; mov qword ptr [rsp + 568], rcx
    mov qword ptr [rsp + 576], r8
    mov qword ptr [rsp + 584], 0        # pos
    xor r12d, r12d                      # tlen = 0
    mov ebx, 1                          # ctr = 1
1:  mov rax, qword ptr [rsp + 584]
    cmp rax, qword ptr [rsp + 576]; jae 9f
    test r12, r12; jz 2f
    lea rdi, [rsp + 32]; mov rsi, rsp; mov edx, 32; call xpe_memcpy
2:  lea rdi, [rsp + 32 + r12]; mov rsi, qword ptr [rsp + 552]; mov rdx, qword ptr [rsp + 560]; call xpe_memcpy
    mov rax, r12; add rax, qword ptr [rsp + 560]
    mov byte ptr [rsp + 32 + rax], bl
    inc rax
    mov rdi, qword ptr [rsp + 544]; mov esi, 32
    lea rdx, [rsp + 32]; mov rcx, rax; mov r8, rsp
    call xpe_hmac_sha256_raw
    mov r12d, 32; inc ebx
    mov rax, qword ptr [rsp + 584]
    mov rcx, qword ptr [rsp + 576]; sub rcx, rax
    cmp rcx, 32; jbe 3f; mov ecx, 32
3:  mov rdi, qword ptr [rsp + 568]; add rdi, rax
    mov rsi, rsp; mov rdx, rcx; push rcx; call xpe_memcpy; pop rcx
    add qword ptr [rsp + 584], rcx
    jmp 1b
9:  add rsp, 608
    pop r15; pop r14; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# Dispatch Handlers for Ops 0..6
# ============================================================================
.Lxpe_op_sha1:
    sub rsp, 32
    mov rbx, qword ptr [r12 + 0]
    mov rdi, rbx; call xpe_strlen
    mov rdi, rbx; mov rsi, rax; mov rdx, rsp; call xpe_sha1_raw
    mov rdi, rsp; mov esi, 20; call xpe_bytes_to_hex
    add rsp, 32; jmp .Lxpe_ret

.Lxpe_op_sha384:
    sub rsp, 64
    mov rbx, qword ptr [r12 + 0]
    mov rdi, rbx; call xpe_strlen
    mov rdi, rbx; mov rsi, rax; mov rdx, rsp; mov ecx, 1; call xpe_sha512_raw
    mov rdi, rsp; mov esi, 48; call xpe_bytes_to_hex
    add rsp, 64; jmp .Lxpe_ret

.Lxpe_op_sha512:
    sub rsp, 64
    mov rbx, qword ptr [r12 + 0]
    mov rdi, rbx; call xpe_strlen
    mov rdi, rbx; mov rsi, rax; mov rdx, rsp; xor ecx, ecx; call xpe_sha512_raw
    mov rdi, rsp; mov esi, 64; call xpe_bytes_to_hex
    add rsp, 64; jmp .Lxpe_ret

.Lxpe_op_hmac384:
    sub rsp, 64
    mov rdi, qword ptr [r12 + 0]; call xpe_strlen; mov rbx, rax
    mov rdi, qword ptr [r12 + 16]; call xpe_strlen
    mov rdi, qword ptr [r12 + 0]; mov rsi, rbx
    mov rdx, qword ptr [r12 + 16]; mov rcx, rax
    mov r8, rsp; mov r9d, 1; call xpe_hmac_sha512_raw
    mov rdi, rsp; mov esi, 48; call xpe_bytes_to_hex
    add rsp, 64; jmp .Lxpe_ret

.Lxpe_op_hmac512:
    sub rsp, 64
    mov rdi, qword ptr [r12 + 0]; call xpe_strlen; mov rbx, rax
    mov rdi, qword ptr [r12 + 16]; call xpe_strlen
    mov rdi, qword ptr [r12 + 0]; mov rsi, rbx
    mov rdx, qword ptr [r12 + 16]; mov rcx, rax
    mov r8, rsp; xor r9d, r9d; call xpe_hmac_sha512_raw
    mov rdi, rsp; mov esi, 64; call xpe_bytes_to_hex
    add rsp, 64; jmp .Lxpe_ret

.Lxpe_op_hkdf_ext:
    sub rsp, 64
    mov rbx, qword ptr [r12 + 0]
    mov rdi, rbx; call xpe_strlen; mov r8, rax
    test r8, r8; jnz 1f
    lea rdi, [rsp + 32]; xor esi, esi; mov edx, 32; call xpe_memset
    lea rbx, [rsp + 32]; mov r8d, 32
1:  push r8; mov rdi, qword ptr [r12 + 16]; call xpe_strlen; pop rsi
    mov rdi, rbx; mov rdx, qword ptr [r12 + 16]; mov rcx, rax; mov r8, rsp
    call xpe_hmac_sha256_raw
    mov rdi, rsp; mov esi, 32; call xpe_bytes_to_hex
    add rsp, 64; jmp .Lxpe_ret

.Lxpe_op_hkdf_exp:
    sub rsp, 320
    mov rbx, qword ptr [r12 + 32]
    cmp rbx, 255; jbe 1f; mov ebx, 255
1:  mov rdi, qword ptr [r12 + 0]; call xpe_strlen
    mov rdi, qword ptr [r12 + 0]; mov rsi, rax; mov rdx, rsp; mov ecx, 32
    call xpe_hex_to_bytes
    mov rdi, qword ptr [r12 + 16]; call xpe_strlen
    mov rdi, rsp; mov rsi, qword ptr [r12 + 16]; mov rdx, rax
    lea rcx, [rsp + 32]; mov r8, rbx; call xpe_hkdf_expand_raw
    lea rdi, [rsp + 32]; mov rsi, rbx; call xpe_bytes_to_hex
    add rsp, 320; jmp .Lxpe_ret
