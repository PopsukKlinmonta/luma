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
9:  add rsp, 416; pop r12; pop rbx; pop rbp; ret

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
9:  add rsp, 448; pop r12; pop rbx; pop rbp; ret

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
9:  add rsp, 384; pop r12; pop rbx; pop rbp; ret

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
    add rsp, 544; pop r12; pop rbx; pop rbp; ret

# xpe_memeq(rdi=a, rsi=b, rdx=len) -> rax=0 if equal, nonzero otherwise
xpe_memeq:
    xor eax, eax
1:  test rdx, rdx; jz 2f
    movzx ecx, byte ptr [rdi]; inc rdi
    movzx r8d, byte ptr [rsi]; inc rsi
    xor ecx, r8d; or eax, ecx
    dec rdx; jmp 1b
2:  ret

# xpe_der_tlv(rdi=ptr, rsi=end) -> rax=tag (0..255, or -1 on error), rdx=val_ptr, rcx=val_len, r8=next_ptr
xpe_der_tlv:
    cmp rdi, rsi; jae .Lxdtlv_err
    movzx eax, byte ptr [rdi]; inc rdi              # tag
    cmp rdi, rsi; jae .Lxdtlv_err
    movzx ecx, byte ptr [rdi]; inc rdi              # len byte
    cmp ecx, 0x80; jb .Lxdtlv_ok
    cmp ecx, 0x81; jne 1f
    cmp rdi, rsi; jae .Lxdtlv_err
    movzx ecx, byte ptr [rdi]; inc rdi
    cmp ecx, 0x80; jb .Lxdtlv_err
    jmp .Lxdtlv_ok
1:  cmp ecx, 0x82; jne .Lxdtlv_err
    mov r9, rsi; sub r9, rdi
    cmp r9, 2; jb .Lxdtlv_err
    movzx ecx, byte ptr [rdi]
    movzx r9d, byte ptr [rdi+1]
    add rdi, 2
    shl ecx, 8; or ecx, r9d
    cmp ecx, 0x100; jb .Lxdtlv_err
.Lxdtlv_ok:
    mov r9, rsi; sub r9, rdi                        # remaining = end - ptr
    cmp rcx, r9; ja .Lxdtlv_err
    mov rdx, rdi                                    # val_ptr
    lea r8, [rdi+rcx]                               # next_ptr
    ret
.Lxdtlv_err:
    mov rax, -1; ret

# xpe_pem_decode(rdi=pem_cstr, rsi=out, rdx=max_len, rcx=begin_hdr, r8=end_hdr) -> rax=decoded_len (>0) or -1
xpe_pem_decode:
    push rbx
    test rdi, rdi; jz .Lxpm_err
.Lxpm_find:
    movzx eax, byte ptr [rdi]; test al, al; jz .Lxpm_err
    mov r9, rdi
    mov r10, rcx
1:  movzx eax, byte ptr [r10]; inc r10
    test al, al; jz 2f
    movzx ebx, byte ptr [r9]; inc r9
    cmp al, bl; je 1b
    jmp .Lxpm_next_line
2:  movzx eax, byte ptr [r9]; inc r9
    cmp al, ' '; je 2b
    cmp al, 9;   je 2b
    cmp al, 13;  je 2b
    cmp al, 10;  jne .Lxpm_next_line
    mov rdi, r9
    jmp .Lxpm_b64
.Lxpm_next_line:
    movzx eax, byte ptr [rdi]; inc rdi
    test al, al; jz .Lxpm_err
    cmp al, 10; jne .Lxpm_next_line
    jmp .Lxpm_find

.Lxpm_b64:
    xor r9d, r9d                                    # out_len
    xor r10d, r10d                                  # bitbuf
    xor ecx, ecx                                    # nbits
    xor r11d, r11d                                  # qcnt (total base64 + '=' chars)
    mov ebx, 0x0100                                 # bl=pad (0), bh=at_bol (1)
.Lxpm_loop:
    movzx eax, byte ptr [rdi]
    test al, al; jz .Lxpm_err                       # EOF without END line
    cmp al, 10; jne 1f
    inc rdi; mov bh, 1; jmp .Lxpm_loop
1:  cmp al, ' '; je 2f
    cmp al, 9;   je 2f
    cmp al, 13;  jne 3f
2:  inc rdi; mov bh, 0; jmp .Lxpm_loop
3:  cmp al, '-'; jne 4f
    test bh, bh; jz .Lxpm_err                       # '-' not at start of line
.Lxpm_end_cmp:
    movzx eax, byte ptr [r8]; inc r8
    test al, al; jz .Lxpm_end_ws
    movzx ebx, byte ptr [rdi]; inc rdi
    cmp al, bl; jne .Lxpm_err
    jmp .Lxpm_end_cmp
.Lxpm_end_ws:
    movzx eax, byte ptr [rdi]; inc rdi
    cmp al, ' '; je .Lxpm_end_ws
    cmp al, 9;   je .Lxpm_end_ws
    cmp al, 13;  je .Lxpm_end_ws
    test al, al; jz .Lxpm_finish
    cmp al, 10;  je .Lxpm_finish
    jmp .Lxpm_err
4:  inc rdi; mov bh, 0
    cmp al, '='; jne 5f
    inc bl; cmp bl, 2; ja .Lxpm_err
    inc r11d; jmp .Lxpm_loop
5:  test bl, bl; jnz .Lxpm_err                      # base64 char after '='
    cmp al, 'A'; jb 6f; cmp al, 'Z'; ja 6f; sub eax, 'A'; jmp 9f
6:  cmp al, 'a'; jb 7f; cmp al, 'z'; ja 7f; sub eax, 71; jmp 9f
7:  cmp al, '0'; jb 8f; cmp al, '9'; ja 8f; add eax, 4; jmp 9f
8:  cmp al, '+'; jne .Lxpm_slash; mov eax, 62; jmp 9f
.Lxpm_slash:
    cmp al, '/'; jne .Lxpm_err; mov eax, 63
9:  inc r11d
    shl r10d, 6; or r10d, eax; add ecx, 6
    cmp ecx, 8; jb .Lxpm_loop
    sub ecx, 8
    mov eax, r10d; shr eax, cl
    cmp r9, rdx; jae .Lxpm_err                      # overflow (> max_len)
    mov byte ptr [rsi+r9], al; inc r9; jmp .Lxpm_loop

.Lxpm_finish:
    test r9, r9; jz .Lxpm_err                       # empty body
    test r11d, 3; jnz .Lxpm_err                     # not multiple of 4 base64 chars
    mov eax, 1; shl eax, cl; dec eax
    test r10d, eax; jnz .Lxpm_err                   # non-zero padding bits
    mov rax, r9
    pop rbx; ret
.Lxpm_err:
    mov rax, -1
    pop rbx; ret

# xpe_tls_setup_cert(rdi=conn, rsi=certPem, rdx=keyPem) -> rax=0 (ok) or -1 (err)
xpe_tls_setup_cert:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 176
    mov rbx, rdi                                    # rbx=conn
    mov r12, rsi                                    # r12=certPem
    mov qword ptr [rsp+128], rdx                    # [rsp+128]=keyPem

    # 0. Use built-in self-signed cert only when both strings are empty
    xor eax, eax
    test r12, r12; jz 1f
    movzx eax, byte ptr [r12]
1:  xor ecx, ecx
    test rdx, rdx; jz 2f
    movzx ecx, byte ptr [rdx]
2:  mov edx, eax; or edx, ecx
    jz .Lxsc_auto
    test eax, eax; jz .Lxsc_fail
    test ecx, ecx; jz .Lxsc_fail

    # 1. Decode PKCS#8 Ed25519 private key PEM into [rsp+0..127]
    mov rdi, qword ptr [rsp+128]
    mov rsi, rsp
    mov edx, 128
    lea rcx, [rip + .Lpem_hdr_key]
    lea r8,  [rip + .Lpem_end_key]
    call xpe_pem_decode
    test rax, rax; js .Lxsc_fail

    # 2. Validate PKCS#8 DER: SEQUENCE { version(0|1), alg(Ed25519), OCTET STRING(04 20 <seed32>), [0]?, [1]? }
    mov rdi, rsp
    lea rsi, [rsp+rax]
    mov qword ptr [rsp+136], rsi
    call xpe_der_tlv
    cmp rax, 0x30; jne .Lxsc_fail
    cmp r8, qword ptr [rsp+136]; jne .Lxsc_fail
    mov qword ptr [rsp+152], rdx                    # cur
    lea rsi, [rdx+rcx]
    mov qword ptr [rsp+136], rsi                    # seq_end

    # 2a. version: INTEGER 0 or 1
    mov rdi, qword ptr [rsp+152]
    call xpe_der_tlv
    cmp rax, 0x02; jne .Lxsc_fail
    cmp rcx, 1; jne .Lxsc_fail
    movzx eax, byte ptr [rdx]
    cmp eax, 1; ja .Lxsc_fail
    mov qword ptr [rsp+144], rax                    # ver (0 or 1)
    mov qword ptr [rsp+152], r8

    # 2b. privateKeyAlgorithm: SEQUENCE { OID 1.3.101.112 } (exact 5 bytes: 06 03 2b 65 70)
    mov rdi, qword ptr [rsp+152]
    mov rsi, qword ptr [rsp+136]
    call xpe_der_tlv
    cmp rax, 0x30; jne .Lxsc_fail
    cmp rcx, 5; jne .Lxsc_fail
    mov qword ptr [rsp+152], r8
    mov rdi, rdx
    lea rsi, [rip + .Led25519_spki_hdr]; add rsi, 2
    mov edx, 5
    call xpe_memeq
    test rax, rax; jnz .Lxsc_fail

    # 2c. privateKey: OCTET STRING(34) { 04 20 <32-byte seed> }
    mov rdi, qword ptr [rsp+152]
    mov rsi, qword ptr [rsp+136]
    call xpe_der_tlv
    cmp rax, 0x04; jne .Lxsc_fail
    cmp rcx, 34; jne .Lxsc_fail
    cmp byte ptr [rdx+0], 0x04; jne .Lxsc_fail
    cmp byte ptr [rdx+1], 0x20; jne .Lxsc_fail
    mov qword ptr [rsp+152], r8
    lea rdi, [rbx+1040]; lea rsi, [rdx+2]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+1040]; lea rsi, [rbx+1072]; call xpe_ed25519_pub_raw

    # 2d. Optional attributes [0] (0xA0) and v2 publicKey [1] (0x81)
    mov rdi, qword ptr [rsp+152]
    mov rsi, qword ptr [rsp+136]
    cmp rdi, rsi; je .Lxsc_key_ok
    call xpe_der_tlv
    cmp rax, 0xA0; jne .Lxsc_chk_pub
    mov rdi, r8
    cmp rdi, rsi; je .Lxsc_key_ok
    call xpe_der_tlv
.Lxsc_chk_pub:
    cmp qword ptr [rsp+144], 1; jne .Lxsc_fail
    cmp rax, 0x81; jne .Lxsc_fail
    cmp rcx, 33; jne .Lxsc_fail
    cmp byte ptr [rdx], 0; jne .Lxsc_fail
    cmp r8, qword ptr [rsp+136]; jne .Lxsc_fail
    lea rdi, [rdx+1]; lea rsi, [rbx+1072]; mov edx, 32; call xpe_memeq
    test rax, rax; jnz .Lxsc_fail

.Lxsc_key_ok:
    # 3. Decode X.509 DER cert PEM into conn+1112 (max 1024 bytes)
    mov rdi, r12
    lea rsi, [rbx+1112]
    mov edx, 1024
    lea rcx, [rip + .Lpem_hdr_cert]
    lea r8,  [rip + .Lpem_end_cert]
    call xpe_pem_decode
    test rax, rax; js .Lxsc_fail
    mov qword ptr [rsp+144], rax                    # cert_der_len

    # 4. Parse X.509 DER and verify Ed25519 SubjectPublicKeyInfo matches conn+1072
    lea rdi, [rbx+1112]
    lea rsi, [rdi+rax]                              # cert_end
    mov qword ptr [rsp+152], rsi
    call xpe_der_tlv                                # outer Certificate SEQUENCE
    cmp rax, 0x30; jne .Lxsc_fail
    cmp r8, qword ptr [rsp+152]; jne .Lxsc_fail
    lea rsi, [rdx+rcx]                              # c_end
    mov qword ptr [rsp+152], rsi
    mov rdi, rdx
    call xpe_der_tlv                                # tbsCertificate SEQUENCE
    cmp rax, 0x30; jne .Lxsc_fail
    mov qword ptr [rsp+128], rdx                    # tbs_val
    lea rax, [rdx+rcx]
    mov qword ptr [rsp+136], rax                    # tbs_end
    mov rdi, r8
    mov rsi, qword ptr [rsp+152]
    call xpe_der_tlv                                # signatureAlgorithm SEQUENCE
    cmp rax, 0x30; jne .Lxsc_fail
    mov rdi, r8
    call xpe_der_tlv                                # signatureValue BIT STRING
    cmp rax, 0x03; jne .Lxsc_fail
    cmp r8, rsi; jne .Lxsc_fail
    test rcx, rcx; jz .Lxsc_fail                    # BIT STRING must have >= 1 byte
    movzx eax, byte ptr [rdx]
    cmp eax, 7; ja .Lxsc_fail                       # unused-bits must be 0..7
    cmp rcx, 1; jne 5f
    test eax, eax; jnz .Lxsc_fail                   # 1-byte BIT STRING must have 0 unused bits

    # Walk TBSCertificate: optional [0] version, serialNumber (0x02), 4x SEQUENCE, SPKI (0x30), optional [1]/[2]/[3]
5:  mov rdi, qword ptr [rsp+128]
    mov rsi, qword ptr [rsp+136]
    call xpe_der_tlv
    cmp rax, 0xA0; jne 3f
    mov qword ptr [rsp+152], r8                     # save next_ptr after [0]
    mov rdi, rdx
    lea rsi, [rdx+rcx]                              # end of [0]
    call xpe_der_tlv                                # EXPLICIT INTEGER version (0..2)
    cmp rax, 0x02; jne .Lxsc_fail
    cmp rcx, 1; jne .Lxsc_fail
    cmp r8, rsi; jne .Lxsc_fail
    cmp byte ptr [rdx], 2; ja .Lxsc_fail
    mov rdi, qword ptr [rsp+152]
    mov rsi, qword ptr [rsp+136]
    call xpe_der_tlv
3:  cmp rax, 0x02; jne .Lxsc_fail
    test rcx, rcx; jz .Lxsc_fail                    # serialNumber INTEGER cannot be empty
    mov rdi, r8
    mov dword ptr [rsp+160], 4
4:  call xpe_der_tlv
    cmp rax, 0x30; jne .Lxsc_fail
    mov rdi, r8
    dec dword ptr [rsp+160]
    jnz 4b
    call xpe_der_tlv                                # subjectPublicKeyInfo SEQUENCE
    cmp rax, 0x30; jne .Lxsc_fail
    cmp rcx, 42; jne .Lxsc_fail
    mov qword ptr [rsp+160], rdx                    # spki_val
    mov qword ptr [rsp+128], r8                     # spki_next
    mov rdi, rdx
    lea rsi, [rip + .Led25519_spki_hdr]
    mov edx, 10
    call xpe_memeq
    test rax, rax; jnz .Lxsc_fail
    mov rdi, qword ptr [rsp+160]; add rdi, 10
    lea rsi, [rbx+1072]
    mov edx, 32
    call xpe_memeq
    test rax, rax; jnz .Lxsc_fail

    # Validate optional trailing TBSCertificate fields ([1]=0x81, [2]=0x82, [3]=0xA3) in order up to tbs_end
    mov rdi, qword ptr [rsp+128]
    mov rsi, qword ptr [rsp+136]
    mov qword ptr [rsp+160], 0                      # last_tag
6:  cmp rdi, rsi; je 7f
    call xpe_der_tlv
    cmp rax, qword ptr [rsp+160]; jle .Lxsc_fail    # also rejects rax == -1
    cmp rax, 0x81; je 8f
    cmp rax, 0x82; je 8f
    cmp rax, 0xA3; jne .Lxsc_fail
8:  mov qword ptr [rsp+160], rax
    mov rdi, r8
    jmp 6b
7:
    mov rax, qword ptr [rsp+144]
    mov qword ptr [rbx+1104], rax
    xor eax, eax; jmp .Lxsc_ret

.Lxsc_auto:
    lea rdi, [rbx+1040]; mov esi, 32; call xpe_getrandom
    lea rdi, [rbx+1040]; lea rsi, [rbx+1072]; call xpe_ed25519_pub_raw
    lea r12, [rbx+1112]
    mov byte ptr [r12+0], 0x30; mov byte ptr [r12+1], 0x82
    mov byte ptr [r12+2], 0x01; mov byte ptr [r12+3], 0x11
    lea rdi, [r12+4]; lea rsi, [rip + .Lx509_tbs_tmpl]; mov edx, 199; call xpe_memcpy
    lea rdi, [r12+119]; lea rsi, [rbx+1072]; mov edx, 32; call xpe_memcpy
    lea rdi, [r12+203]; lea rsi, [rip + .Lx509_sig_hdr]; mov edx, 10; call xpe_memcpy
    lea rdi, [rbx+1040]; lea rsi, [r12+4]; mov edx, 199; lea rcx, [r12+213]; call xpe_ed25519_sign_raw
    mov qword ptr [rbx+1104], 277
    xor eax, eax; jmp .Lxsc_ret

.Lxsc_fail:
    test rbx, rbx; jz 9f
    lea rdi, [rbx+1040]; xor esi, esi; mov edx, 1096; call xpe_memset
9:  mov rax, -1
.Lxsc_ret:
    mov r12, rax                                    # preserve return value across xpe_memset
    mov rdi, rsp; xor esi, esi; mov edx, 128; call xpe_memset
    mov rax, r12
    add rsp, 176; pop r12; pop rbx; pop rbp; ret

.Lpem_hdr_cert:
    .asciz "-----BEGIN CERTIFICATE-----"
.Lpem_end_cert:
    .asciz "-----END CERTIFICATE-----"
.Lpem_hdr_key:
    .asciz "-----BEGIN PRIVATE KEY-----"
.Lpem_end_key:
    .asciz "-----END PRIVATE KEY-----"
.Led25519_spki_hdr:
    .byte 0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00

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
