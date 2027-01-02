# compiler/backend/x86_64/prod_ext/tls_kdf.s
# 100% Pure x86_64 Assembly: MD5, HMAC-SHA1, HMAC-MD5, AES-NI CBC, RC4,
# RFC 8446 HKDF-Expand-Label, RFC 5246 TLS 1.2 PRF, RFC 2246 TLS 1.0/1.1 PRF,
# RFC 6101 SSL 3.0 PRF, Ed25519 pub/sign, PEM decoder, RFC 5280 Ed25519 X.509 builder.
# Note: preserves r13 (alloc_fn), r14 (bss_ptr), r15 (os_flag) everywhere!

# ============================================================================
# 1. RFC 1321 MD5: xpe_md5_raw(rdi=in, rsi=len, rdx=out16)
# ============================================================================
xpe_md5_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 128
    # [rsp+0..15]: H[4], [rsp+16..79]: tail64, [rsp+80]: out16, [rsp+88]: total_len
    mov rbx, rdi; mov r12, rsi
    mov qword ptr [rsp+80], rdx
    mov qword ptr [rsp+88], rsi
    movups xmm0, xmmword ptr [rip + .Lxmd5_iv]
    movups xmmword ptr [rsp+0], xmm0
1:  cmp r12, 64; jb 2f
    mov rdi, rbx; mov rsi, rsp; call .Lxmd5_comp
    add rbx, 64; sub r12, 64; jmp 1b
2:  lea rdi, [rsp+16]; xor esi, esi; mov edx, 64; call xpe_memset
    lea rdi, [rsp+16]; mov rsi, rbx; mov rdx, r12; call xpe_memcpy
    mov byte ptr [rsp+16+r12], 0x80
    cmp r12, 56; jb 3f
    lea rdi, [rsp+16]; mov rsi, rsp; call .Lxmd5_comp
    lea rdi, [rsp+16]; xor esi, esi; mov edx, 64; call xpe_memset
3:  mov rax, qword ptr [rsp+88]; shl rax, 3
    mov qword ptr [rsp+72], rax
    lea rdi, [rsp+16]; mov rsi, rsp; call .Lxmd5_comp
    movups xmm0, xmmword ptr [rsp+0]
    mov rax, qword ptr [rsp+80]
    movups xmmword ptr [rax], xmm0
    mov rdi, rsp; xor esi, esi; mov edx, 80; call xpe_memset
    add rsp, 128; pop r12; pop rbx; pop rbp; ret

# .Lxmd5_comp(rdi=blk64, rsi=H[4])
.Lxmd5_comp:
    push rbx; push r12
    mov eax, dword ptr [rsi+0]
    mov ebx, dword ptr [rsi+4]
    mov r8d, dword ptr [rsi+8]
    mov r9d, dword ptr [rsi+12]
    lea r10, [rip + .Lxmd5_k]
    lea r11, [rip + .Lxmd5_s]
    xor r12d, r12d
1:  cmp r12d, 16; jae 2f
    mov edx, ebx; and edx, r8d
    mov ecx, ebx; not ecx; and ecx, r9d; or edx, ecx
    mov ecx, r12d; jmp 5f
2:  cmp r12d, 32; jae 3f
    mov edx, r9d; and edx, ebx
    mov ecx, r9d; not ecx; and ecx, r8d; or edx, ecx
    lea ecx, [r12d + r12d*4 + 1]; and ecx, 15; jmp 5f
3:  cmp r12d, 48; jae 4f
    mov edx, ebx; xor edx, r8d; xor edx, r9d
    lea ecx, [r12d + r12d*2 + 5]; and ecx, 15; jmp 5f
4:  mov edx, r9d; not edx; or edx, ebx; xor edx, r8d
    imul ecx, r12d, 7; and ecx, 15
5:  add edx, eax
    add edx, dword ptr [rdi + rcx*4]
    add edx, dword ptr [r10 + r12*4]
    movzx ecx, byte ptr [r11 + r12]
    rol edx, cl
    add edx, ebx
    mov eax, r9d; mov r9d, r8d; mov r8d, ebx; mov ebx, edx
    inc r12d; cmp r12d, 64; jb 1b
    add dword ptr [rsi+0], eax
    add dword ptr [rsi+4], ebx
    add dword ptr [rsi+8], r8d
    add dword ptr [rsi+12], r9d
    pop r12; pop rbx; ret

.p2align 4
.Lxmd5_iv: .long 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476
.Lxmd5_k:
    .long 0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee
    .long 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501
    .long 0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be
    .long 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821
    .long 0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa
    .long 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8
    .long 0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed
    .long 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a
    .long 0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c
    .long 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70
    .long 0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05
    .long 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665
    .long 0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039
    .long 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1
    .long 0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1
    .long 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
.Lxmd5_s:
    .byte 7,12,17,22, 7,12,17,22, 7,12,17,22, 7,12,17,22
    .byte 5, 9,14,20, 5, 9,14,20, 5, 9,14,20, 5, 9,14,20
    .byte 4,11,16,23, 4,11,16,23, 4,11,16,23, 4,11,16,23
    .byte 6,10,15,21, 6,10,15,21, 6,10,15,21, 6,10,15,21

# ============================================================================
# 2. HMAC-SHA1 & HMAC-MD5
# ============================================================================
# xpe_hmac_sha1_raw(rdi=key, rsi=klen, rdx=data, rcx=dlen, r8=out20)
xpe_hmac_sha1_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 320
    # [rsp+0..63]: kblk, [rsp+64..127]: ipad, [rsp+128..223]: opad+inner(84B)
    # [rsp+224]: data, [rsp+232]: dlen, [rsp+240]: out20
    mov qword ptr [rsp+224], rdx
    mov qword ptr [rsp+232], rcx
    mov qword ptr [rsp+240], r8
    mov rbx, rdi; mov r12, rsi
    mov rdi, rsp; xor esi, esi; mov edx, 64; call xpe_memset
    cmp r12, 64; jbe 1f
    mov rdi, rbx; mov rsi, r12; mov rdx, rsp; call xpe_sha1_raw; jmp 2f
1:  mov rdi, rsp; mov rsi, rbx; mov rdx, r12; call xpe_memcpy
2:  xor ecx, ecx
3:  mov al, byte ptr [rsp+rcx]
    mov dl, al; xor dl, 0x36; mov byte ptr [rsp+64+rcx], dl
    xor al, 0x5c; mov byte ptr [rsp+128+rcx], al
    inc rcx; cmp rcx, 64; jb 3b
    mov rdi, qword ptr [rsp+232]; add rdi, 64; call r13; mov rbx, rax
    mov rdi, rbx; lea rsi, [rsp+64]; mov edx, 64; call xpe_memcpy
    lea rdi, [rbx+64]; mov rsi, qword ptr [rsp+224]; mov rdx, qword ptr [rsp+232]; call xpe_memcpy
    mov rdi, rbx; mov rsi, qword ptr [rsp+232]; add rsi, 64; lea rdx, [rsp+192]; call xpe_sha1_raw
    lea rdi, [rsp+128]; mov esi, 84; mov rdx, qword ptr [rsp+240]; call xpe_sha1_raw
    mov rdi, rbx; xor esi, esi; mov rdx, qword ptr [rsp+232]; add rdx, 64; call xpe_memset
    mov rdi, rsp; xor esi, esi; mov edx, 224; call xpe_memset
    add rsp, 320; pop r12; pop rbx; pop rbp; ret

# xpe_hmac_md5_raw(rdi=key, rsi=klen, rdx=data, rcx=dlen, r8=out16)
xpe_hmac_md5_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 320
    mov qword ptr [rsp+224], rdx
    mov qword ptr [rsp+232], rcx
    mov qword ptr [rsp+240], r8
    mov rbx, rdi; mov r12, rsi
    mov rdi, rsp; xor esi, esi; mov edx, 64; call xpe_memset
    cmp r12, 64; jbe 1f
    mov rdi, rbx; mov rsi, r12; mov rdx, rsp; call xpe_md5_raw; jmp 2f
1:  mov rdi, rsp; mov rsi, rbx; mov rdx, r12; call xpe_memcpy
2:  xor ecx, ecx
3:  mov al, byte ptr [rsp+rcx]
    mov dl, al; xor dl, 0x36; mov byte ptr [rsp+64+rcx], dl
    xor al, 0x5c; mov byte ptr [rsp+128+rcx], al
    inc rcx; cmp rcx, 64; jb 3b
    mov rdi, qword ptr [rsp+232]; add rdi, 64; call r13; mov rbx, rax
    mov rdi, rbx; lea rsi, [rsp+64]; mov edx, 64; call xpe_memcpy
    lea rdi, [rbx+64]; mov rsi, qword ptr [rsp+224]; mov rdx, qword ptr [rsp+232]; call xpe_memcpy
    mov rdi, rbx; mov rsi, qword ptr [rsp+232]; add rsi, 64; lea rdx, [rsp+192]; call xpe_md5_raw
    lea rdi, [rsp+128]; mov esi, 80; mov rdx, qword ptr [rsp+240]; call xpe_md5_raw
    mov rdi, rbx; xor esi, esi; mov rdx, qword ptr [rsp+232]; add rdx, 64; call xpe_memset
    mov rdi, rsp; xor esi, esi; mov edx, 224; call xpe_memset
    add rsp, 320; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 3. Hardware AES-NI CBC & RC4-128
# ============================================================================
# xpe_aes_cbc(rdi=key, rsi=is256, rdx=iv16, rcx=in, r8=out, r9=len, [rsp+8]=is_dec)
xpe_aes_cbc:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 304
    # [rsp+0..239]: rk(240B), [rsp+240]: iv, [rsp+248]: in, [rsp+256]: out, [rsp+264]: len, [rsp+272]: rounds
    mov qword ptr [rsp+240], rdx
    mov qword ptr [rsp+248], rcx
    mov qword ptr [rsp+256], r8
    mov qword ptr [rsp+264], r9
    mov eax, 10; mov r10d, 14; test rsi, rsi; cmovnz eax, r10d
    mov qword ptr [rsp+272], rax
    mov rdx, rsi; mov rsi, rsp; call xpe_aes_keyexp
    mov rax, qword ptr [rsp+240]
    movups xmm15, xmmword ptr [rax]     # prev = iv
    mov rbx, qword ptr [rsp+248]        # in
    mov r12, qword ptr [rsp+256]        # out
    mov r9,  qword ptr [rsp+264]        # len
    mov r10, qword ptr [rbp+16]         # is_dec
    test r10, r10; jnz .Lxcbc_dec

.Lxcbc_enc:
    cmp r9, 16; jb .Lxcbc_done
    movups xmm0, xmmword ptr [rbx]; add rbx, 16
    pxor xmm0, xmm15
    mov rdi, rsp; mov rsi, qword ptr [rsp+272]; call xpe_aes_enc1
    movups xmmword ptr [r12], xmm0; add r12, 16
    movaps xmm15, xmm0
    sub r9, 16; jmp .Lxcbc_enc

.Lxcbc_dec:
    cmp r9, 16; jb .Lxcbc_done
    movups xmm14, xmmword ptr [rbx]; add rbx, 16    # ct
    movaps xmm0, xmm14
    mov rcx, qword ptr [rsp+272]
    mov rax, rcx; shl rax, 4; lea rdx, [rsp + rax]  # &rk[rounds]
    movups xmm1, xmmword ptr [rdx]; pxor xmm0, xmm1
    dec rcx
1:  sub rdx, 16
    movups xmm1, xmmword ptr [rdx]
    aesimc xmm1, xmm1
    aesdec xmm0, xmm1
    dec rcx; jnz 1b
    movups xmm1, xmmword ptr [rsp]
    aesdeclast xmm0, xmm1
    pxor xmm0, xmm15
    movups xmmword ptr [r12], xmm0; add r12, 16
    movaps xmm15, xmm14
    sub r9, 16; jmp .Lxcbc_dec

.Lxcbc_done:
    mov rax, qword ptr [rsp+240]
    movups xmmword ptr [rax], xmm15
    mov rdi, rsp; xor esi, esi; mov edx, 240; call xpe_memset
    add rsp, 304; pop r12; pop rbx; pop rbp; ret

# xpe_rc4_init(rdi=ctx260, rsi=key, rdx=klen)
xpe_rc4_init:
    xor ecx, ecx
1:  mov byte ptr [rdi+rcx], cl; inc rcx; cmp rcx, 256; jb 1b
    xor ecx, ecx; xor r8d, r8d; xor r9d, r9d        # i=rcx, j=r8, ki=r9
2:  movzx eax, byte ptr [rdi+rcx]
    movzx r10d, byte ptr [rsi+r9]
    add r8d, eax; add r8d, r10d; and r8d, 255
    mov r11b, byte ptr [rdi+r8]
    mov byte ptr [rdi+rcx], r11b
    mov byte ptr [rdi+r8], al
    inc r9; cmp r9, rdx; jb 3f; xor r9d, r9d
3:  inc rcx; cmp rcx, 256; jb 2b
    mov word ptr [rdi+256], 0
    ret

# xpe_rc4_crypt(rdi=ctx260, rsi=in, rdx=out, rcx=len)
xpe_rc4_crypt:
    movzx r8d, byte ptr [rdi+256]                   # i
    movzx r9d, byte ptr [rdi+257]                   # j
    xor r10d, r10d
1:  cmp r10, rcx; jae 2f
    inc r8d; and r8d, 255
    movzx eax, byte ptr [rdi+r8]
    add r9d, eax; and r9d, 255
    movzx r11d, byte ptr [rdi+r9]
    mov byte ptr [rdi+r8], r11b
    mov byte ptr [rdi+r9], al
    add eax, r11d; and eax, 255
    mov al, byte ptr [rdi+rax]
    xor al, byte ptr [rsi+r10]
    mov byte ptr [rdx+r10], al
    inc r10; jmp 1b
2:  mov byte ptr [rdi+256], r8b
    mov byte ptr [rdi+257], r9b
    ret

# ============================================================================
# 4. HKDF-Expand-Label (RFC 8446), TLS 1.2 PRF, TLS 1.0/1.1 PRF, SSL 3.0 PRF
# ============================================================================
# xpe_hkdf_expand_label(rdi=secret32, rsi=label_cstr, rdx=ctx, rcx=ctx_len, r8=out, r9=out_len)
xpe_hkdf_expand_label:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 192
    mov qword ptr [rsp+128], rdi
    mov qword ptr [rsp+136], rsi
    mov qword ptr [rsp+144], rdx
    mov qword ptr [rsp+152], rcx
    mov qword ptr [rsp+160], r8
    mov qword ptr [rsp+168], r9
    mov rdi, rsi; call xpe_strlen; mov rbx, rax     # label_len
    mov rax, qword ptr [rsp+168]
    mov byte ptr [rsp+0], ah
    mov byte ptr [rsp+1], al
    lea eax, [rbx + 6]; mov byte ptr [rsp+2], al
    mov byte ptr [rsp+3], 't'; mov byte ptr [rsp+4], 'l'; mov byte ptr [rsp+5], 's'
    mov byte ptr [rsp+6], '1'; mov byte ptr [rsp+7], '3'; mov byte ptr [rsp+8], ' '
    lea rdi, [rsp+9]; mov rsi, qword ptr [rsp+136]; mov rdx, rbx; call xpe_memcpy
    lea r12, [rbx + 9]
    mov rcx, qword ptr [rsp+152]
    mov byte ptr [rsp+r12], cl; inc r12
    test rcx, rcx; jz 1f
    lea rdi, [rsp+r12]; mov rsi, qword ptr [rsp+144]; mov rdx, rcx; call xpe_memcpy
    add r12, qword ptr [rsp+152]
1:  mov rdi, qword ptr [rsp+128]
    mov rsi, rsp; mov rdx, r12
    mov rcx, qword ptr [rsp+160]; mov r8, qword ptr [rsp+168]
    call xpe_hkdf_expand_raw
    add rsp, 192; pop r12; pop rbx; pop rbp; ret

# xpe_tls12_prf(rdi=secret, rsi=slen, rdx=label_cstr, rcx=seed, r8=seed_len, r9=out, [rsp+8]=out_len)
xpe_tls12_prf:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 416
    # [rsp+0..31]: tmpA, [rsp+32..63]: blk, [rsp+64..95]: A(i), [rsp+96..319]: full_seed
    # [rsp+320]: secret, [rsp+328]: slen, [rsp+336]: out, [rsp+344]: out_len, [rsp+352]: full_seed_len
    mov qword ptr [rsp+320], rdi; mov qword ptr [rsp+328], rsi
    mov qword ptr [rsp+336], r9
    mov rax, qword ptr [rbp+16]; mov qword ptr [rsp+344], rax
    mov qword ptr [rsp+360], rdx; mov qword ptr [rsp+368], rcx; mov qword ptr [rsp+376], r8
    mov rdi, rdx; call xpe_strlen; mov rbx, rax
    lea rdi, [rsp+96]; mov rsi, qword ptr [rsp+360]; mov rdx, rbx; call xpe_memcpy
    lea rdi, [rsp+96+rbx]; mov rsi, qword ptr [rsp+368]; mov rdx, qword ptr [rsp+376]; call xpe_memcpy
    add rbx, qword ptr [rsp+376]; mov qword ptr [rsp+352], rbx
    # A(1) = HMAC-SHA256(secret, full_seed) -> [rsp+64..95]
    mov rdi, qword ptr [rsp+320]; mov rsi, qword ptr [rsp+328]
    lea rdx, [rsp+96]; mov rcx, rbx; lea r8, [rsp+64]; call xpe_hmac_sha256_raw
    xor r12d, r12d
1:  cmp r12, qword ptr [rsp+344]; jae 9f
    mov rdi, qword ptr [rsp+320]; mov rsi, qword ptr [rsp+328]
    lea rdx, [rsp+64]; mov rcx, qword ptr [rsp+352]; add rcx, 32
    lea r8, [rsp+32]; call xpe_hmac_sha256_raw
    mov rbx, qword ptr [rsp+344]; sub rbx, r12
    cmp rbx, 32; jbe 2f; mov ebx, 32
2:  mov rdi, qword ptr [rsp+336]; add rdi, r12
    lea rsi, [rsp+32]; mov rdx, rbx; call xpe_memcpy
    add r12, rbx
    cmp r12, qword ptr [rsp+344]; jae 9f
    mov rdi, rsp; lea rsi, [rsp+64]; mov edx, 32; call xpe_memcpy
    mov rdi, qword ptr [rsp+320]; mov rsi, qword ptr [rsp+328]
    mov rdx, rsp; mov ecx, 32; lea r8, [rsp+64]; call xpe_hmac_sha256_raw
    jmp 1b
9:  mov rdi, rsp; xor esi, esi; mov edx, 320; call xpe_memset
    add rsp, 416; pop r12; pop rbx; pop rbp; ret

# xpe_tls10_prf(rdi=secret, rsi=slen, rdx=label_cstr, rcx=seed, r8=seed_len, r9=out, [rsp+8]=out_len)
xpe_tls10_prf:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 448
    # [rsp+0..31]: tmpA, [rsp+32..63]: blk, [rsp+64..95]: A slot (md5 at +80, sha1 at +76), [rsp+96..319]: full_seed
    mov qword ptr [rsp+320], rdi; mov qword ptr [rsp+328], rsi
    mov qword ptr [rsp+336], r9
    mov rax, qword ptr [rbp+16]; mov qword ptr [rsp+344], rax
    mov qword ptr [rsp+360], rdx; mov qword ptr [rsp+368], rcx; mov qword ptr [rsp+376], r8
    mov rdi, rdx; call xpe_strlen; mov rbx, rax
    lea rdi, [rsp+96]; mov rsi, qword ptr [rsp+360]; mov rdx, rbx; call xpe_memcpy
    lea rdi, [rsp+96+rbx]; mov rsi, qword ptr [rsp+368]; mov rdx, qword ptr [rsp+376]; call xpe_memcpy
    add rbx, qword ptr [rsp+376]; mov qword ptr [rsp+352], rbx
    mov rax, qword ptr [rsp+328]; inc rax; shr rax, 1
    mov qword ptr [rsp+384], rax                    # half
    # P_MD5(S1) -> out
    mov rdi, qword ptr [rsp+320]; mov rsi, rax
    lea rdx, [rsp+96]; mov rcx, rbx; lea r8, [rsp+80]; call xpe_hmac_md5_raw
    xor r12d, r12d
1:  cmp r12, qword ptr [rsp+344]; jae 3f
    mov rdi, qword ptr [rsp+320]; mov rsi, qword ptr [rsp+384]
    lea rdx, [rsp+80]; mov rcx, qword ptr [rsp+352]; add rcx, 16
    lea r8, [rsp+32]; call xpe_hmac_md5_raw
    mov rbx, qword ptr [rsp+344]; sub rbx, r12
    cmp rbx, 16; jbe 2f; mov ebx, 16
2:  mov rdi, qword ptr [rsp+336]; add rdi, r12
    lea rsi, [rsp+32]; mov rdx, rbx; call xpe_memcpy
    add r12, rbx
    cmp r12, qword ptr [rsp+344]; jae 3f
    mov rdi, rsp; lea rsi, [rsp+80]; mov edx, 16; call xpe_memcpy
    mov rdi, qword ptr [rsp+320]; mov rsi, qword ptr [rsp+384]
    mov rdx, rsp; mov ecx, 16; lea r8, [rsp+80]; call xpe_hmac_md5_raw
    jmp 1b
3:  # P_SHA1(S2) XOR out
    mov rax, qword ptr [rsp+328]; sub rax, qword ptr [rsp+384]
    add rax, qword ptr [rsp+320]; mov qword ptr [rsp+392], rax  # S2
    mov rdi, rax; mov rsi, qword ptr [rsp+384]
    lea rdx, [rsp+96]; mov rcx, qword ptr [rsp+352]; lea r8, [rsp+76]; call xpe_hmac_sha1_raw
    xor r12d, r12d
4:  cmp r12, qword ptr [rsp+344]; jae 9f
    mov rdi, qword ptr [rsp+392]; mov rsi, qword ptr [rsp+384]
    lea rdx, [rsp+76]; mov rcx, qword ptr [rsp+352]; add rcx, 20
    lea r8, [rsp+32]; call xpe_hmac_sha1_raw
    mov rbx, qword ptr [rsp+344]; sub rbx, r12
    cmp rbx, 20; jbe 5f; mov ebx, 20
5:  mov rdi, qword ptr [rsp+336]; add rdi, r12
    xor ecx, ecx
6:  cmp rcx, rbx; jae 7f
    mov al, byte ptr [rsp+32+rcx]; xor byte ptr [rdi+rcx], al
    inc rcx; jmp 6b
7:  add r12, rbx
    cmp r12, qword ptr [rsp+344]; jae 9f
    mov rdi, rsp; lea rsi, [rsp+76]; mov edx, 20; call xpe_memcpy
    mov rdi, qword ptr [rsp+392]; mov rsi, qword ptr [rsp+384]
    mov rdx, rsp; mov ecx, 20; lea r8, [rsp+76]; call xpe_hmac_sha1_raw
    jmp 4b
9:  mov rdi, rsp; xor esi, esi; mov edx, 320; call xpe_memset
    add rsp, 448; pop r12; pop rbx; pop rbp; ret

# xpe_ssl3_prf(rdi=secret, rsi=slen, rdx=seed, rcx=seed_len, r8=out, r9=out_len)
xpe_ssl3_prf:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 384
    # [rsp+0..255]: scratch, [rsp+256..275]: sha1, [rsp+288..303]: md5
    mov qword ptr [rsp+320], rdi; mov qword ptr [rsp+328], rsi
    mov qword ptr [rsp+336], rdx; mov qword ptr [rsp+344], rcx
    mov qword ptr [rsp+352], r8;  mov qword ptr [rsp+360], r9
    xor r12d, r12d; mov ebx, 1                      # pos=r12, k=rbx
1:  cmp r12, qword ptr [rsp+360]; jae 9f
    mov rdi, rsp; lea esi, [rbx + 64]; mov rdx, rbx; call xpe_memset
    lea rdi, [rsp+rbx]; mov rsi, qword ptr [rsp+320]; mov rdx, qword ptr [rsp+328]; call xpe_memcpy
    mov rax, rbx; add rax, qword ptr [rsp+328]
    lea rdi, [rsp+rax]; mov rsi, qword ptr [rsp+336]; mov rdx, qword ptr [rsp+344]; call xpe_memcpy
    mov rdi, rsp; mov rsi, rbx; add rsi, qword ptr [rsp+328]; add rsi, qword ptr [rsp+344]
    lea rdx, [rsp+256]; call xpe_sha1_raw
    mov rdi, rsp; mov rsi, qword ptr [rsp+320]; mov rdx, qword ptr [rsp+328]; call xpe_memcpy
    mov rax, qword ptr [rsp+328]
    lea rdi, [rsp+rax]; lea rsi, [rsp+256]; mov edx, 20; call xpe_memcpy
    mov rdi, rsp; mov rsi, qword ptr [rsp+328]; add rsi, 20
    lea rdx, [rsp+288]; call xpe_md5_raw
    mov rcx, qword ptr [rsp+360]; sub rcx, r12
    cmp rcx, 16; jbe 2f; mov ecx, 16
2:  mov rdi, qword ptr [rsp+352]; add rdi, r12
    lea rsi, [rsp+288]; mov rdx, rcx; push rcx; call xpe_memcpy; pop rcx
    add r12, rcx; inc rbx; jmp 1b
9:  mov rdi, rsp; xor esi, esi; mov edx, 304; call xpe_memset
    add rsp, 384; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 5. Ed25519 Raw Wrappers + PEM Decoder + RFC 5280 Self-Signed X.509 Cert Builder
# ============================================================================
# xpe_ed25519_pub_raw(rdi=seed32, rsi=pub32)
xpe_ed25519_pub_raw:
    push rbp; mov rbp, rsp
    push rbx
    sub rsp, 328
    mov rbx, rsi
    mov esi, 32; mov rdx, rsp; xor ecx, ecx; call xpe_sha512_raw
    and byte ptr [rsp+0], 248; and byte ptr [rsp+31], 63; or byte ptr [rsp+31], 64
    lea rdi, [rsp+64];  call xed_base_pt
    lea rdi, [rsp+192]; lea rsi, [rsp+64]; mov rdx, rsp; call xed_scalarmult
    mov rdi, rbx; lea rsi, [rsp+192]; call xed_encode
    mov rdi, rsp; xor esi, esi; mov edx, 64; call xpe_memset
    add rsp, 328; pop rbx; pop rbp; ret

# xpe_ed25519_sign_raw(rdi=seed32, rsi=msg, rdx=mlen, rcx=sig64)
xpe_ed25519_sign_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 544
    mov qword ptr [rsp+512], rsi    # msg
    mov qword ptr [rsp+520], rdx    # mlen
    mov qword ptr [rsp+528], rcx    # sig64
    mov esi, 32; mov rdx, rsp; xor ecx, ecx; call xpe_sha512_raw
    and byte ptr [rsp+0], 248; and byte ptr [rsp+31], 63; or byte ptr [rsp+31], 64
    lea rdi, [rsp+224]; call xed_base_pt
    lea rdi, [rsp+352]; lea rsi, [rsp+224]; mov rdx, rsp; call xed_scalarmult
    lea rdi, [rsp+64];  lea rsi, [rsp+352]; call xed_encode
    mov rdi, qword ptr [rsp+520]; add rdi, 64; call r13; mov rbx, rax
    mov rdi, rbx; lea rsi, [rsp+32]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+32]; mov rsi, qword ptr [rsp+512]; mov rdx, qword ptr [rsp+520]; call xpe_memcpy
    mov rdi, rbx; mov rsi, qword ptr [rsp+520]; add rsi, 32; lea rdx, [rsp+96]; xor ecx, ecx; call xpe_sha512_raw
    lea rdi, [rsp+160]; lea rsi, [rsp+96]; call xed_sc_reduce
    lea rdi, [rsp+352]; lea rsi, [rsp+224]; lea rdx, [rsp+160]; call xed_scalarmult
    mov rdi, qword ptr [rsp+528]; lea rsi, [rsp+352]; call xed_encode
    mov rdi, rbx; mov rsi, qword ptr [rsp+528]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+32]; lea rsi, [rsp+64]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+64]; mov rsi, qword ptr [rsp+512]; mov rdx, qword ptr [rsp+520]; call xpe_memcpy
    mov rdi, rbx; mov rsi, qword ptr [rsp+520]; add rsi, 64; lea rdx, [rsp+96]; xor ecx, ecx; call xpe_sha512_raw
    lea rdi, [rsp+192]; lea rsi, [rsp+96]; call xed_sc_reduce
    mov rdi, qword ptr [rsp+528]; add rdi, 32; lea rsi, [rsp+192]; mov rdx, rsp; lea rcx, [rsp+160]; call xed_sc_muladd
    mov rdi, rsp; xor esi, esi; mov edx, 224; call xpe_memset
    add rsp, 544; pop r12; pop rbx; pop rbp; ret

# xpe_pem_decode(rdi=pem_cstr, rsi=out, rdx=max_len) -> rax=decoded_len
xpe_pem_decode:
    test rdi, rdi; jz .Lxpm_z
    movzx eax, byte ptr [rdi]; test al, al; jz .Lxpm_z
    cmp al, '-'; jne .Lxpm_b64
1:  movzx eax, byte ptr [rdi]; inc rdi
    test al, al; jz .Lxpm_z
    cmp al, 10; jne 1b
.Lxpm_b64:
    xor r8d, r8d; xor r9d, r9d; xor ecx, ecx        # out_len=r8, bitbuf=r9, nbits=ecx
2:  movzx eax, byte ptr [rdi]; inc rdi
    test al, al; jz .Lxpm_done
    cmp al, '-'; je .Lxpm_done
    cmp al, '='; je .Lxpm_done
    cmp al, 'A'; jb 3f; cmp al, 'Z'; ja 3f; sub eax, 'A'; jmp 7f
3:  cmp al, 'a'; jb 4f; cmp al, 'z'; ja 4f; sub eax, 71; jmp 7f
4:  cmp al, '0'; jb 5f; cmp al, '9'; ja 5f; add eax, 4; jmp 7f
5:  cmp al, '+'; jne 6f; mov eax, 62; jmp 7f
6:  cmp al, '/'; jne 2b; mov eax, 63
7:  shl r9d, 6; or r9d, eax; add ecx, 6
    cmp ecx, 8; jb 2b
    sub ecx, 8
    mov eax, r9d; shr eax, cl
    cmp r8, rdx; jae .Lxpm_done
    mov byte ptr [rsi+r8], al; inc r8; jmp 2b
.Lxpm_done:
    mov rax, r8; ret
.Lxpm_z:
    xor eax, eax; ret

# xpe_tls_setup_cert(rdi=conn, rsi=certPem, rdx=keyPem)
xpe_tls_setup_cert:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 160
    mov rbx, rdi; mov r12, rsi                      # rbx=conn, r12=certPem
    mov rdi, rdx; mov rsi, rsp; mov edx, 128; call xpe_pem_decode
    cmp rax, 32; jb 1f
    sub rax, 32
    lea rdi, [rbx+1040]; lea rsi, [rsp+rax]; mov edx, 32; call xpe_memcpy; jmp 2f
1:  lea rdi, [rbx+1040]; mov esi, 32; call xpe_getrandom
2:  lea rdi, [rbx+1040]; lea rsi, [rbx+1072]; call xpe_ed25519_pub_raw
    mov rdi, r12; lea rsi, [rbx+1112]; mov edx, 1024; call xpe_pem_decode
    test rax, rax; jz 3f
    mov qword ptr [rbx+1104], rax; jmp 9f
3:  lea r12, [rbx+1112]
    mov byte ptr [r12+0], 0x30; mov byte ptr [r12+1], 0x82
    mov byte ptr [r12+2], 0x01; mov byte ptr [r12+3], 0x11
    lea rdi, [r12+4]; lea rsi, [rip + .Lx509_tbs_tmpl]; mov edx, 199; call xpe_memcpy
    lea rdi, [r12+119]; lea rsi, [rbx+1072]; mov edx, 32; call xpe_memcpy
    lea rdi, [r12+203]; lea rsi, [rip + .Lx509_sig_hdr]; mov edx, 10; call xpe_memcpy
    lea rdi, [rbx+1040]; lea rsi, [r12+4]; mov edx, 199; lea rcx, [r12+213]; call xpe_ed25519_sign_raw
    mov qword ptr [rbx+1104], 277
9:  mov rdi, rsp; xor esi, esi; mov edx, 128; call xpe_memset
    add rsp, 160; pop r12; pop rbx; pop rbp; ret

.Lx509_tbs_tmpl:
    .byte 0x30,0x81,0xc4,0xa0,0x03,0x02,0x01,0x02,0x02,0x14,0x3b,0xb6,0x7f,0xd8,0x19,0xea
    .byte 0x25,0x48,0x69,0x38,0x15,0x87,0x57,0x51,0xa4,0x7e,0x4b,0x26,0x42,0x42,0x30,0x05
    .byte 0x06,0x03,0x2b,0x65,0x70,0x30,0x0f,0x31,0x0d,0x30,0x0b,0x06,0x03,0x55,0x04,0x03
    .byte 0x0c,0x04,0x6c,0x75,0x6d,0x61,0x30,0x1e,0x17,0x0d,0x32,0x30,0x30,0x31,0x30,0x31
    .byte 0x30,0x30,0x30,0x30,0x30,0x30,0x5a,0x17,0x0d,0x34,0x39,0x31,0x32,0x33,0x31,0x32
    .byte 0x33,0x35,0x39,0x35,0x39,0x5a,0x30,0x0f,0x31,0x0d,0x30,0x0b,0x06,0x03,0x55,0x04
    .byte 0x03,0x0c,0x04,0x6c,0x75,0x6d,0x61,0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70
    .byte 0x03,0x21,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0xa3,0x32,0x30,0x30,0x30,0x1d,0x06,0x03,0x55,0x1d,0x0e,0x04,0x16
    .byte 0x04,0x14,0x46,0xf5,0x1f,0xe6,0x7e,0x50,0x8f,0x80,0xfd,0x8f,0xb6,0x82,0x22,0x7a
    .byte 0xd0,0xf7,0x5e,0xe3,0xca,0x9f,0x30,0x0f,0x06,0x03,0x55,0x1d,0x13,0x01,0x01,0xff
    .byte 0x04,0x05,0x30,0x03,0x01,0x01,0xff
.Lx509_sig_hdr:
    .byte 0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x41,0x00
.p2align 4
