# compiler/backend/x86_64/prod_ext/aead.s
# 100% Pure x86_64 Assembly:
#   - Hardware AES-NI + PCLMULQDQ 4-block pipelined AES-128 & AES-256-GCM!
#   - Hardware AES-NI AES-CBC
#   - SSE2/SSSE3 ChaCha20 + 64-bit mul Poly1305 (RFC 8439)
#   - RC4-128 (opt-in legacy SSL)

# ============================================================================
# 1. Hardware AES-NI Key Schedule (aeskeygenassist!)
# ============================================================================
# xpe_aes_keyexp(rdi=key_ptr, rsi=rk_out[240B], rdx=is256)
xpe_aes_keyexp:
    test rdx, rdx; jnz .Lxak_256
    # AES-128 (10 rounds)
    movups xmm0, xmmword ptr [rdi]
    movups xmmword ptr [rsi], xmm0
    .macro AES128_EXP rc, off
        aeskeygenassist xmm1, xmm0, \rc
        pshufd xmm1, xmm1, 0xff
        movaps xmm2, xmm0; pslldq xmm2, 4; pxor xmm0, xmm2
        movaps xmm2, xmm0; pslldq xmm2, 4; pxor xmm0, xmm2
        movaps xmm2, xmm0; pslldq xmm2, 4; pxor xmm0, xmm2
        pxor xmm0, xmm1
        movups xmmword ptr [rsi + \off], xmm0
    .endm
    AES128_EXP 0x01, 16
    AES128_EXP 0x02, 32
    AES128_EXP 0x04, 48
    AES128_EXP 0x08, 64
    AES128_EXP 0x10, 80
    AES128_EXP 0x20, 96
    AES128_EXP 0x40, 112
    AES128_EXP 0x80, 128
    AES128_EXP 0x1b, 144
    AES128_EXP 0x36, 160
    ret

.Lxak_256:
    movups xmm0, xmmword ptr [rdi]
    movups xmm1, xmmword ptr [rdi + 16]
    movups xmmword ptr [rsi], xmm0
    movups xmmword ptr [rsi + 16], xmm1
    .macro AES256_EXP_A rc, off
        aeskeygenassist xmm2, xmm1, \rc
        pshufd xmm2, xmm2, 0xff
        movaps xmm3, xmm0; pslldq xmm3, 4; pxor xmm0, xmm3
        movaps xmm3, xmm0; pslldq xmm3, 4; pxor xmm0, xmm3
        movaps xmm3, xmm0; pslldq xmm3, 4; pxor xmm0, xmm3
        pxor xmm0, xmm2
        movups xmmword ptr [rsi + \off], xmm0
    .endm
    .macro AES256_EXP_B off
        aeskeygenassist xmm2, xmm0, 0x00
        pshufd xmm2, xmm2, 0xaa
        movaps xmm3, xmm1; pslldq xmm3, 4; pxor xmm1, xmm3
        movaps xmm3, xmm1; pslldq xmm3, 4; pxor xmm1, xmm3
        movaps xmm3, xmm1; pslldq xmm3, 4; pxor xmm1, xmm3
        pxor xmm1, xmm2
        movups xmmword ptr [rsi + \off], xmm1
    .endm
    AES256_EXP_A 0x01, 32;  AES256_EXP_B 48
    AES256_EXP_A 0x02, 64;  AES256_EXP_B 80
    AES256_EXP_A 0x04, 96;  AES256_EXP_B 112
    AES256_EXP_A 0x08, 128; AES256_EXP_B 144
    AES256_EXP_A 0x10, 160; AES256_EXP_B 176
    AES256_EXP_A 0x20, 192; AES256_EXP_B 208
    AES256_EXP_A 0x40, 224
    ret

# xpe_aes_enc1(xmm0=blk, rdi=rk, rsi=rounds) -> xmm0
xpe_aes_enc1:
    movups xmm1, xmmword ptr [rdi]
    pxor xmm0, xmm1
    lea rax, [rdi + 16]
    lea rcx, [rsi - 1]
1:  movups xmm1, xmmword ptr [rax]
    aesenc xmm0, xmm1
    add rax, 16
    dec rcx; jnz 1b
    movups xmm1, xmmword ptr [rax]
    aesenclast xmm0, xmm1
    ret

# xpe_aes_enc4(xmm0..xmm3=4 blks, rdi=rk, rsi=rounds) -> xmm0..xmm3
xpe_aes_enc4:
    movups xmm4, xmmword ptr [rdi]
    pxor xmm0, xmm4; pxor xmm1, xmm4; pxor xmm2, xmm4; pxor xmm3, xmm4
    lea rax, [rdi + 16]
    lea rcx, [rsi - 1]
1:  movups xmm4, xmmword ptr [rax]
    aesenc xmm0, xmm4; aesenc xmm1, xmm4; aesenc xmm2, xmm4; aesenc xmm3, xmm4
    add rax, 16
    dec rcx; jnz 1b
    movups xmm4, xmmword ptr [rax]
    aesenclast xmm0, xmm4; aesenclast xmm1, xmm4; aesenclast xmm2, xmm4; aesenclast xmm3, xmm4
    ret

# ============================================================================
# 2. Hardware PCLMULQDQ GHASH (1-block & 4-block aggregated!)
# ============================================================================
.p2align 4
.Lx_bswap16: .byte 15,14,13,12,11,10,9,8,7,6,5,4,3,2,1,0

# xpe_ghash_reduce(xmm4=lo, xmm5=hi) -> xmm4 = GF(2^128) reduced
xpe_ghash_reduce:
    # Shift 256-bit [xmm5:xmm4] left by 1 bit
    movaps xmm6, xmm4; psrlq xmm6, 63
    movaps xmm7, xmm5; psrlq xmm7, 63
    psllq xmm4, 1; psllq xmm5, 1
    movaps xmm8, xmm6; pslldq xmm8, 8; por xmm4, xmm8
    pslldq xmm7, 8; psrldq xmm6, 8; por xmm5, xmm7; por xmm5, xmm6
    # Exact reflected reduction mod x^128 + x^127 + x^126 + x^121 + 1:
    # r1' = r1 ^ (r0 << 57) ^ (r0 << 62) ^ (r0 << 63)
    movaps xmm6, xmm4; psllq xmm6, 57
    movaps xmm7, xmm4; psllq xmm7, 62
    movaps xmm8, xmm4; psllq xmm8, 63
    pxor xmm6, xmm7; pxor xmm6, xmm8
    pslldq xmm6, 8                                  # [r0<<57^62^63 : 0]
    pxor xmm4, xmm6                                 # xmm4 = [r1' : r0]
    # [r3'':r2''] = [r3:r2] ^ [r1':r0] ^ [r1'>>1^2^7 : r0>>1^2^7] ^ [0 : r1'<<57^62^63]
    pxor xmm5, xmm4
    movaps xmm6, xmm4; psrlq xmm6, 1
    movaps xmm7, xmm4; psrlq xmm7, 2
    movaps xmm8, xmm4; psrlq xmm8, 7
    pxor xmm6, xmm7; pxor xmm6, xmm8                # [r1'>>1^2^7 : r0>>1^2^7]
    pxor xmm5, xmm6
    movaps xmm6, xmm4; psllq xmm6, 57
    movaps xmm7, xmm4; psllq xmm7, 62
    movaps xmm8, xmm4; psllq xmm8, 63
    pxor xmm6, xmm7; pxor xmm6, xmm8
    psrldq xmm6, 8                                  # [0 : r1'<<57^62^63]
    pxor xmm5, xmm6
    movaps xmm4, xmm5
    ret

# xpe_ghash_mul(xmm0=a, xmm1=b) -> xmm0 = a * b
xpe_ghash_mul:
    movaps xmm4, xmm0; pclmulqdq xmm4, xmm1, 0x00   # lo
    movaps xmm5, xmm0; pclmulqdq xmm5, xmm1, 0x11   # hi
    movaps xmm6, xmm0; pclmulqdq xmm6, xmm1, 0x01
    movaps xmm7, xmm0; pclmulqdq xmm7, xmm1, 0x10
    pxor xmm6, xmm7
    movaps xmm7, xmm6; pslldq xmm7, 8; pxor xmm4, xmm7
    psrldq xmm6, 8; pxor xmm5, xmm6
    call xpe_ghash_reduce
    movaps xmm0, xmm4
    ret

# xpe_aes_gcm_raw(rdi=key, rsi=is256, rdx=iv12, rcx=aad, r8=aad_len,
#                 [rsp+8]=in, [rsp+16]=in_len, [rsp+24]=out, [rsp+32]=tag16, [rsp+40]=is_dec) -> rax
xpe_aes_gcm_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 448
    # Caller args at [rbp+16]=in, [rbp+24]=in_len, [rbp+32]=out, [rbp+40]=tag16, [rbp+48]=is_dec
    # Stack (16B aligned since rbp%16==0, 5 pushes=40B -> sub 448+8 = 456! Let's use 456):
    sub rsp, 8
    # [rsp+0..239]:   rk(240B)
    # [rsp+240..255]: J0/ctr(16B)
    # [rsp+256..271]: tag_mask(16B)
    # [rsp+272..335]: H1, H2, H3, H4 (64B)
    # [rsp+336..351]: g_acc(16B)
    # [rsp+352..367]: tmp16(16B)
    # [rsp+368]:      rounds, [rsp+376]: aad_len, [rsp+384]: iv_ptr
    mov eax, 10; mov r9d, 14; test rsi, rsi; cmovnz eax, r9d
    mov qword ptr [rsp + 368], rax
    mov qword ptr [rsp + 376], r8
    mov qword ptr [rsp + 384], rdx
    mov rbx, rcx; mov r12, r8                       # rbx=aad, r12=aad_len

    # 1. Key schedule
    mov rdx, rsi; mov rsi, rsp; call xpe_aes_keyexp

    # 2. H1..H4
    movups xmm15, xmmword ptr [rip + .Lx_bswap16]
    pxor xmm0, xmm0; mov rdi, rsp; mov rsi, qword ptr [rsp + 368]; call xpe_aes_enc1
    pshufb xmm0, xmm15; movups xmmword ptr [rsp + 272], xmm0
    movaps xmm1, xmm0; call xpe_ghash_mul; movups xmmword ptr [rsp + 288], xmm0
    movups xmm1, xmmword ptr [rsp + 272]; call xpe_ghash_mul; movups xmmword ptr [rsp + 304], xmm0
    movups xmm1, xmmword ptr [rsp + 272]; call xpe_ghash_mul; movups xmmword ptr [rsp + 320], xmm0

    # 3. J0 = IV12 || 0x00000001; tag_mask = AES(J0)
    mov rax, qword ptr [rsp + 384]
    mov rcx, qword ptr [rax]; mov edx, dword ptr [rax + 8]
    mov qword ptr [rsp + 240], rcx; mov dword ptr [rsp + 248], edx
    mov dword ptr [rsp + 252], 0x01000000
    movups xmm0, xmmword ptr [rsp + 240]
    mov rdi, rsp; mov rsi, qword ptr [rsp + 368]; call xpe_aes_enc1
    movups xmmword ptr [rsp + 256], xmm0

    # 4. GHASH AAD
    pxor xmm0, xmm0; movups xmmword ptr [rsp + 336], xmm0
1:  cmp r12, 16; jb 2f
    movups xmm0, xmmword ptr [rbx]; pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp + 336]; pxor xmm0, xmm1
    movups xmm1, xmmword ptr [rsp + 272]; call xpe_ghash_mul
    movups xmmword ptr [rsp + 336], xmm0
    add rbx, 16; sub r12, 16; jmp 1b
2:  test r12, r12; jz 3f
    lea rdi, [rsp + 352]; xor esi, esi; mov edx, 16; call xpe_memset
    lea rdi, [rsp + 352]; mov rsi, rbx; mov rdx, r12; call xpe_memcpy
    movups xmm0, xmmword ptr [rsp + 352]; pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp + 336]; pxor xmm0, xmm1
    movups xmm1, xmmword ptr [rsp + 272]; call xpe_ghash_mul
    movups xmmword ptr [rsp + 336], xmm0

3:  # 5. 4-block pipelined CTR + 4-block aggregated PCLMULQDQ GHASH!
    mov rbx, qword ptr [rbp + 16]                   # in
    mov r12, qword ptr [rbp + 24]                   # rem
    mov r13, qword ptr [rbp + 32]                   # out
    mov r14, qword ptr [rbp + 48]                   # is_dec
    mov r15d, 2                                     # ctr = 2
    movups xmm14, xmmword ptr [rsp + 336]           # g_acc

.Lxgcm_4blk:
    cmp r12, 64; jb .Lxgcm_1blk
    movups xmm0, xmmword ptr [rsp + 240]
    movaps xmm1, xmm0; movaps xmm2, xmm0; movaps xmm3, xmm0
    mov eax, r15d; bswap eax; pinsrd xmm0, eax, 3
    lea eax, [r15d + 1]; bswap eax; pinsrd xmm1, eax, 3
    lea eax, [r15d + 2]; bswap eax; pinsrd xmm2, eax, 3
    lea eax, [r15d + 3]; bswap eax; pinsrd xmm3, eax, 3
    add r15d, 4
    mov rdi, rsp; mov rsi, qword ptr [rsp + 368]; call xpe_aes_enc4
    movups xmm10, xmmword ptr [rbx]
    movups xmm11, xmmword ptr [rbx + 16]
    movups xmm12, xmmword ptr [rbx + 32]
    movups xmm13, xmmword ptr [rbx + 48]
    add rbx, 64
    pxor xmm0, xmm10; pxor xmm1, xmm11; pxor xmm2, xmm12; pxor xmm3, xmm13
    movups xmmword ptr [r13], xmm0
    movups xmmword ptr [r13 + 16], xmm1
    movups xmmword ptr [r13 + 32], xmm2
    movups xmmword ptr [r13 + 48], xmm3
    add r13, 64
    test r14, r14; jnz 4f
    movaps xmm10, xmm0; movaps xmm11, xmm1; movaps xmm12, xmm2; movaps xmm13, xmm3
4:  pshufb xmm10, xmm15; pxor xmm10, xmm14
    pshufb xmm11, xmm15; pshufb xmm12, xmm15; pshufb xmm13, xmm15
    # Aggregated 4-block Karatsuba PCLMULQDQ: xmm10*H4 ^ xmm11*H3 ^ xmm12*H2 ^ xmm13*H1
    movups xmm0, xmmword ptr [rsp + 320]            # H4
    movaps xmm4, xmm10; pclmulqdq xmm4, xmm0, 0x00
    movaps xmm5, xmm10; pclmulqdq xmm5, xmm0, 0x11
    movaps xmm6, xmm10; pclmulqdq xmm6, xmm0, 0x01
    movaps xmm7, xmm10; pclmulqdq xmm7, xmm0, 0x10; pxor xmm6, xmm7

    movups xmm0, xmmword ptr [rsp + 304]            # H3
    movaps xmm7, xmm11; pclmulqdq xmm7, xmm0, 0x00; pxor xmm4, xmm7
    movaps xmm7, xmm11; pclmulqdq xmm7, xmm0, 0x11; pxor xmm5, xmm7
    movaps xmm7, xmm11; pclmulqdq xmm7, xmm0, 0x01; pxor xmm6, xmm7
    movaps xmm7, xmm11; pclmulqdq xmm7, xmm0, 0x10; pxor xmm6, xmm7

    movups xmm0, xmmword ptr [rsp + 288]            # H2
    movaps xmm7, xmm12; pclmulqdq xmm7, xmm0, 0x00; pxor xmm4, xmm7
    movaps xmm7, xmm12; pclmulqdq xmm7, xmm0, 0x11; pxor xmm5, xmm7
    movaps xmm7, xmm12; pclmulqdq xmm7, xmm0, 0x01; pxor xmm6, xmm7
    movaps xmm7, xmm12; pclmulqdq xmm7, xmm0, 0x10; pxor xmm6, xmm7

    movups xmm0, xmmword ptr [rsp + 272]            # H1
    movaps xmm7, xmm13; pclmulqdq xmm7, xmm0, 0x00; pxor xmm4, xmm7
    movaps xmm7, xmm13; pclmulqdq xmm7, xmm0, 0x11; pxor xmm5, xmm7
    movaps xmm7, xmm13; pclmulqdq xmm7, xmm0, 0x01; pxor xmm6, xmm7
    movaps xmm7, xmm13; pclmulqdq xmm7, xmm0, 0x10; pxor xmm6, xmm7

    movaps xmm7, xmm6; pslldq xmm7, 8; pxor xmm4, xmm7
    psrldq xmm6, 8; pxor xmm5, xmm6
    call xpe_ghash_reduce
    movaps xmm14, xmm4
    sub r12, 64; jmp .Lxgcm_4blk

.Lxgcm_1blk:
    movups xmmword ptr [rsp + 336], xmm14
5:  cmp r12, 16; jb .Lxgcm_rem
    movups xmm0, xmmword ptr [rsp + 240]
    mov eax, r15d; inc r15d; bswap eax; pinsrd xmm0, eax, 3
    mov rdi, rsp; mov rsi, qword ptr [rsp + 368]; call xpe_aes_enc1
    movups xmm10, xmmword ptr [rbx]; add rbx, 16
    pxor xmm0, xmm10; movups xmmword ptr [r13], xmm0; add r13, 16
    test r14, r14; jz 51f; movaps xmm0, xmm10
51: pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp + 336]; pxor xmm0, xmm1
    movups xmm1, xmmword ptr [rsp + 272]; call xpe_ghash_mul
    movups xmmword ptr [rsp + 336], xmm0
    sub r12, 16; jmp 5b

.Lxgcm_rem:
    test r12, r12; jz .Lxgcm_fin
    movups xmm0, xmmword ptr [rsp + 240]
    mov eax, r15d; bswap eax; pinsrd xmm0, eax, 3
    mov rdi, rsp; mov rsi, qword ptr [rsp + 368]; call xpe_aes_enc1
    movups xmmword ptr [rsp + 240], xmm0
    lea rdi, [rsp + 352]; xor esi, esi; mov edx, 16; call xpe_memset
    xor ecx, ecx
6:  cmp rcx, r12; jae 7f
    mov al, byte ptr [rbx + rcx]
    mov dl, al; xor dl, byte ptr [rsp + 240 + rcx]
    mov byte ptr [r13 + rcx], dl
    test r14, r14; jnz 61f; mov al, dl
61: mov byte ptr [rsp + 352 + rcx], al
    inc rcx; jmp 6b
7:  movups xmm0, xmmword ptr [rsp + 352]; pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp + 336]; pxor xmm0, xmm1
    movups xmm1, xmmword ptr [rsp + 272]; call xpe_ghash_mul
    movups xmmword ptr [rsp + 336], xmm0

.Lxgcm_fin:
    mov rax, qword ptr [rsp + 376]; shl rax, 3; bswap rax; mov qword ptr [rsp + 352], rax
    mov rax, qword ptr [rbp + 24];  shl rax, 3; bswap rax; mov qword ptr [rsp + 360], rax
    movups xmm0, xmmword ptr [rsp + 352]; pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp + 336]; pxor xmm0, xmm1
    movups xmm1, xmmword ptr [rsp + 272]; call xpe_ghash_mul
    pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp + 256]; pxor xmm0, xmm1
    movups xmmword ptr [rsp + 352], xmm0
    mov rax, qword ptr [rbp + 40]                   # tag_ptr
    test r14, r14; jnz .Lxgcm_ver
    movups xmmword ptr [rax], xmm0
    mov rax, qword ptr [rbp + 24]; jmp .Lxgcm_done
.Lxgcm_ver:
    lea rdi, [rsp + 352]; mov rsi, rax; mov edx, 16; call xpe_ct_memcmp
    test eax, eax; jz 8f
    mov rdi, qword ptr [rbp + 32]; xor esi, esi; mov rdx, qword ptr [rbp + 24]; call xpe_memset
    mov rax, -1; jmp .Lxgcm_done
8:  mov rax, qword ptr [rbp + 24]
.Lxgcm_done:
    mov rbx, rax
    mov rdi, rsp; xor esi, esi; mov edx, 368; call xpe_memset
    mov rax, rbx
    add rsp, 456
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 3. SSE2/SSSE3 ChaCha20 + 64-bit mul Poly1305 (RFC 8439)
# ============================================================================
.p2align 4
.Lxcc_const: .long 0x61707865, 0x3320646e, 0x79622d32, 0x6b206574
.Lxcc_r16:   .byte 2,3,0,1, 6,7,4,5, 10,11,8,9, 14,15,12,13
.Lxcc_r8:    .byte 3,0,1,2, 7,4,5,6, 11,8,9,10, 15,12,13,14

# xpe_chacha20_block(rdi=key32, esi=ctr, rdx=nonce12, rcx=out64)
xpe_chacha20_block:
    movups xmm0, xmmword ptr [rip + .Lxcc_const]
    movups xmm1, xmmword ptr [rdi]
    movups xmm2, xmmword ptr [rdi + 16]
    movd xmm3, esi
    pinsrd xmm3, dword ptr [rdx], 1
    pinsrd xmm3, dword ptr [rdx + 4], 2
    pinsrd xmm3, dword ptr [rdx + 8], 3
    movaps xmm4, xmm0; movaps xmm5, xmm1; movaps xmm6, xmm2; movaps xmm7, xmm3
    movups xmm14, xmmword ptr [rip + .Lxcc_r16]
    movups xmm15, xmmword ptr [rip + .Lxcc_r8]
    mov eax, 10
1:  .macro XCC_QR
        paddd xmm0, xmm1; pxor xmm3, xmm0; pshufb xmm3, xmm14
        paddd xmm2, xmm3; pxor xmm1, xmm2; movaps xmm8, xmm1; pslld xmm8, 12; psrld xmm1, 20; por xmm1, xmm8
        paddd xmm0, xmm1; pxor xmm3, xmm0; pshufb xmm3, xmm15
        paddd xmm2, xmm3; pxor xmm1, xmm2; movaps xmm8, xmm1; pslld xmm8, 7;  psrld xmm1, 25; por xmm1, xmm8
    .endm
    XCC_QR
    pshufd xmm1, xmm1, 0x39; pshufd xmm2, xmm2, 0x4e; pshufd xmm3, xmm3, 0x93
    XCC_QR
    pshufd xmm1, xmm1, 0x93; pshufd xmm2, xmm2, 0x4e; pshufd xmm3, xmm3, 0x39
    dec eax; jnz 1b
    paddd xmm0, xmm4; paddd xmm1, xmm5; paddd xmm2, xmm6; paddd xmm3, xmm7
    movups xmmword ptr [rcx], xmm0
    movups xmmword ptr [rcx + 16], xmm1
    movups xmmword ptr [rcx + 32], xmm2
    movups xmmword ptr [rcx + 48], xmm3
    ret

# xpe_chacha20_xor(rdi=key32, esi=ctr, rdx=nonce12, rcx=in, r8=out, r9=len)
xpe_chacha20_xor:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 88
    mov rbx, rdi; mov r12d, esi; mov r13, rdx; mov r14, rcx; mov r15, r8
    mov qword ptr [rsp + 64], r9
1:  mov r9, qword ptr [rsp + 64]; test r9, r9; jz 9f
    mov rdi, rbx; mov esi, r12d; inc r12d; mov rdx, r13; mov rcx, rsp; call xpe_chacha20_block
    mov r9, qword ptr [rsp + 64]
    cmp r9, 64; jb 2f
    movups xmm0, xmmword ptr [r14];      pxor xmm0, xmmword ptr [rsp];      movups xmmword ptr [r15], xmm0
    movups xmm1, xmmword ptr [r14 + 16]; pxor xmm1, xmmword ptr [rsp + 16]; movups xmmword ptr [r15 + 16], xmm1
    movups xmm2, xmmword ptr [r14 + 32]; pxor xmm2, xmmword ptr [rsp + 32]; movups xmmword ptr [r15 + 32], xmm2
    movups xmm3, xmmword ptr [r14 + 48]; pxor xmm3, xmmword ptr [rsp + 48]; movups xmmword ptr [r15 + 48], xmm3
    add r14, 64; add r15, 64; sub qword ptr [rsp + 64], 64; jmp 1b
2:  xor ecx, ecx
3:  cmp rcx, r9; jae 9f
    mov al, byte ptr [r14 + rcx]; xor al, byte ptr [rsp + rcx]; mov byte ptr [r15 + rcx], al
    inc rcx; jmp 3b
9:  pxor xmm0, xmm0
    movups xmmword ptr [rsp], xmm0; movups xmmword ptr [rsp + 16], xmm0
    movups xmmword ptr [rsp + 32], xmm0; movups xmmword ptr [rsp + 48], xmm0
    add rsp, 88
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# Poly1305 (64-bit mul mod 2^130-5, same exact layout as ARM64: [0]=r0,[8]=r1,[16]=h0,[24]=h1,[32]=h2,[40]=p0,[48]=p1)
xpe_poly_init:
    mov rax, 0x0ffffffc0fffffff; and rax, qword ptr [rsi];     mov qword ptr [rdi + 0], rax
    mov rax, 0x0ffffffc0ffffffc; and rax, qword ptr [rsi + 8]; mov qword ptr [rdi + 8], rax
    xor eax, eax
    mov qword ptr [rdi + 16], rax; mov qword ptr [rdi + 24], rax; mov qword ptr [rdi + 32], rax
    mov rax, qword ptr [rsi + 16]; mov qword ptr [rdi + 40], rax
    mov rax, qword ptr [rsi + 24]; mov qword ptr [rdi + 48], rax
    ret

# xpe_poly_block(rdi=st64, rsi=t0, rdx=t1, rcx=hibit)
xpe_poly_block:
    push rbx; push r12; push r13; push r14; push r15
    mov r8,  qword ptr [rdi + 16]
    mov r9,  qword ptr [rdi + 24]
    mov r10, qword ptr [rdi + 32]
    add r8,  rsi
    adc r9,  rdx
    adc r10, rcx
    mov r11, qword ptr [rdi + 0]                    # r0
    mov r12, qword ptr [rdi + 8]                    # r1
    mov r13, r12; shr r13, 2; add r13, r12          # s1 = (5/4)*r1
    # d0 = h0*r0 + h1*s1
    mov rax, r8;  mul r11; mov r14, rax; mov r15, rdx
    mov rax, r9;  mul r13; add r14, rax; adc r15, rdx # [r15:r14] = d0
    # d1 = d0_hi(r15) + h0*r1 + h1*r0 + h2*s1
    xor ebx, ebx
    mov rax, r8;  mul r12; add r15, rax; adc rdx, 0; mov rcx, rdx
    mov rax, r9;  mul r11; add r15, rax; adc rcx, rdx
    mov rax, r10; mul r13; add r15, rax; adc rcx, rdx # [rcx:r15] = d1
    # d2 = rcx + h2*r0
    mov rax, r10; mul r11; add rcx, rax
    mov r10, rcx; and r10, 3
    shr rcx, 2; lea rcx, [rcx + rcx * 4]
    add r14, rcx; adc r15, 0; adc r10, 0
    mov qword ptr [rdi + 16], r14
    mov qword ptr [rdi + 24], r15
    mov qword ptr [rdi + 32], r10
    pop r15; pop r14; pop r13; pop r12; pop rbx; ret

xpe_poly_update_padded:
    push rbx; push r12; push r13
    mov rbx, rdi; mov r12, rsi; mov r13, rdx
1:  cmp r13, 16; jb 2f
    mov rdi, rbx; mov rsi, qword ptr [r12]; mov rdx, qword ptr [r12 + 8]; mov ecx, 1
    call xpe_poly_block
    add r12, 16; sub r13, 16; jmp 1b
2:  test r13, r13; jz 9f
    sub rsp, 24
    mov qword ptr [rsp], 0; mov qword ptr [rsp + 8], 0
    mov rdi, rsp; mov rsi, r12; mov rdx, r13; call xpe_memcpy
    mov rdi, rbx; mov rsi, qword ptr [rsp]; mov rdx, qword ptr [rsp + 8]; mov ecx, 1
    call xpe_poly_block
    add rsp, 24
9:  pop r13; pop r12; pop rbx; ret

xpe_poly_final:
    mov rax, qword ptr [rdi + 16]; mov rdx, qword ptr [rdi + 24]; mov rcx, qword ptr [rdi + 32]
    mov r8, rcx; shr r8, 2; and rcx, 3; lea r8, [r8 + r8 * 4]
    add rax, r8; adc rdx, 0; adc rcx, 0
    mov r8, rax; mov r9, rdx; mov r10, rcx
    add r8, 5; adc r9, 0; adc r10, 0
    shr r10, 2; test r10, r10
    cmovnz rax, r8; cmovnz rdx, r9
    add rax, qword ptr [rdi + 40]; adc rdx, qword ptr [rdi + 48]
    mov qword ptr [rsi], rax; mov qword ptr [rsi + 8], rdx
    ret

# xpe_chacha_poly_raw(rdi=key, rsi=nonce, rdx=aad, rcx=aad_len,
#                     [rsp+8]=in, [rsp+16]=in_len, [rsp+24]=out, [rsp+32]=tag16, [rsp+40]=is_dec)
xpe_chacha_poly_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    # Direct builtin calls and TLS records can reach this helper with
    # different stack alignment. Keep the XOR block aligned for SSE2 pxor.
    sub rsp, 144
    and rsp, -16
    # [rsp+0..63]: otk64, [rsp+64..127]: poly_st64, [rsp+128..143]: ctag16
    mov rbx, rdi; mov r12, rsi; mov r13, rdx; mov r14, rcx
    xor esi, esi; mov rdx, r12; mov rcx, rsp; call xpe_chacha20_block
    lea rdi, [rsp + 64]; mov rsi, rsp; call xpe_poly_init
    lea rdi, [rsp + 64]; mov rsi, r13; mov rdx, r14; call xpe_poly_update_padded
    mov r15, qword ptr [rbp + 48]                   # is_dec
    test r15, r15; jnz 1f
    mov rdi, rbx; mov esi, 1; mov rdx, r12
    mov rcx, qword ptr [rbp + 16]; mov r8, qword ptr [rbp + 32]; mov r9, qword ptr [rbp + 24]
    call xpe_chacha20_xor
    lea rdi, [rsp + 64]; mov rsi, qword ptr [rbp + 32]; mov rdx, qword ptr [rbp + 24]
    call xpe_poly_update_padded
    jmp 2f
1:  lea rdi, [rsp + 64]; mov rsi, qword ptr [rbp + 16]; mov rdx, qword ptr [rbp + 24]
    call xpe_poly_update_padded
2:  lea rdi, [rsp + 64]; mov rsi, r14; mov rdx, qword ptr [rbp + 24]; mov ecx, 1
    call xpe_poly_block
    lea rdi, [rsp + 64]; lea rsi, [rsp + 128]; call xpe_poly_final
    mov rax, qword ptr [rbp + 40]
    test r15, r15; jnz 3f
    movups xmm0, xmmword ptr [rsp + 128]; movups xmmword ptr [rax], xmm0
    mov rax, qword ptr [rbp + 24]; jmp 9f
3:  lea rdi, [rsp + 128]; mov rsi, rax; mov edx, 16; call xpe_ct_memcmp
    test eax, eax; jz 4f
    mov rax, -1; jmp 9f
4:  mov rdi, rbx; mov esi, 1; mov rdx, r12
    mov rcx, qword ptr [rbp + 16]; mov r8, qword ptr [rbp + 32]; mov r9, qword ptr [rbp + 24]
    call xpe_chacha20_xor
    mov rax, qword ptr [rbp + 24]
9:  mov rbx, rax
    mov rdi, rsp; xor esi, esi; mov edx, 144; call xpe_memset
    mov rax, rbx
    lea rsp, [rbp - 40]
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# Dispatch Handlers for Ops 7..12 (AEAD)
# ============================================================================
.Lxpe_op_aes128_gcm_enc: xor ebx, ebx; xor r8d, r8d; jmp .Lxpe_gcm_go
.Lxpe_op_aes128_gcm_dec: xor ebx, ebx; mov r8d, 1;   jmp .Lxpe_gcm_go
.Lxpe_op_aes256_gcm_enc: mov ebx, 1;   xor r8d, r8d; jmp .Lxpe_gcm_go
.Lxpe_op_aes256_gcm_dec: mov ebx, 1;   mov r8d, 1
.Lxpe_gcm_go:
    mov eax, 16; mov ecx, 32; test ebx, ebx; cmovnz eax, ecx
    cmp qword ptr [r12 + 8], rax;  jne .Lxpe_ret_neg1
    cmp qword ptr [r12 + 24], 12;  jne .Lxpe_ret_neg1
    mov r9,  qword ptr [r12 + 56]                   # in_len
    mov r10, qword ptr [r12 + 72]                   # out_cap
    mov rdi, qword ptr [r12 + 48]                   # in_ptr
    mov rsi, qword ptr [r12 + 64]                   # out_ptr
    test r8d, r8d; jnz 1f
    lea rax, [r9 + 16]; cmp r10, rax; jb .Lxpe_ret_neg1
    lea rcx, [rsi + r9]; mov rdx, r9; jmp 2f
1:  cmp r9, 16; jb .Lxpe_ret_neg1
    lea rdx, [r9 - 16]; cmp r10, rdx; jb .Lxpe_ret_neg1
    lea rcx, [rdi + rdx]
2:  sub rsp, 48
    mov qword ptr [rsp + 0],  rdi
    mov qword ptr [rsp + 8],  rdx
    mov qword ptr [rsp + 16], rsi
    mov qword ptr [rsp + 24], rcx
    mov qword ptr [rsp + 32], r8
    mov rsi, rbx                                    # is256
    mov rbx, r8                                     # save is_dec across call
    mov rdi, qword ptr [r12 + 0]
    mov rdx, qword ptr [r12 + 16]
    mov rcx, qword ptr [r12 + 32]
    mov r8,  qword ptr [r12 + 40]
    call xpe_aes_gcm_raw
    add rsp, 48
    test rax, rax; js .Lxpe_ret
    test rbx, rbx; jnz .Lxpe_ret
    add rax, 16; jmp .Lxpe_ret

.Lxpe_op_chacha_enc: xor r8d, r8d; jmp .Lxpe_cc_go
.Lxpe_op_chacha_dec: mov r8d, 1
.Lxpe_cc_go:
    cmp qword ptr [r12 + 8],  32; jne .Lxpe_ret_neg1
    cmp qword ptr [r12 + 24], 12; jne .Lxpe_ret_neg1
    mov r9,  qword ptr [r12 + 56]
    mov r10, qword ptr [r12 + 72]
    mov rdi, qword ptr [r12 + 48]
    mov rsi, qword ptr [r12 + 64]
    test r8d, r8d; jnz 1f
    lea rax, [r9 + 16]; cmp r10, rax; jb .Lxpe_ret_neg1
    lea rcx, [rsi + r9]; mov rdx, r9; jmp 2f
1:  cmp r9, 16; jb .Lxpe_ret_neg1
    lea rdx, [r9 - 16]; cmp r10, rdx; jb .Lxpe_ret_neg1
    lea rcx, [rdi + rdx]
2:  sub rsp, 48
    mov qword ptr [rsp + 0],  rdi
    mov qword ptr [rsp + 8],  rdx
    mov qword ptr [rsp + 16], rsi
    mov qword ptr [rsp + 24], rcx
    mov qword ptr [rsp + 32], r8
    mov rbx, r8
    mov rdi, qword ptr [r12 + 0]
    mov rsi, qword ptr [r12 + 16]
    mov rdx, qword ptr [r12 + 32]
    mov rcx, qword ptr [r12 + 40]
    call xpe_chacha_poly_raw
    add rsp, 48
    test rax, rax; js .Lxpe_ret
    test rbx, rbx; jnz .Lxpe_ret
    add rax, 16; jmp .Lxpe_ret
