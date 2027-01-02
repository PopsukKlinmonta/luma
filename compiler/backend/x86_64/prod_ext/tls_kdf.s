# compiler/backend/x86_64/prod_ext/tls_kdf.s
# 100% Pure x86_64 Assembly: Connection Object Layout (.equ), MD5, HMAC-SHA1/MD5/SHA384,
# AES-NI CBC, RC4, RFC 8446 HKDF-Expand-Label (SHA-256 & SHA-384), RFC 5246 TLS 1.2 PRF
# (SHA-256 & SHA-384), RFC 2246 TLS 1.0/1.1 PRF, RFC 6101 SSL 3.0 PRF, Ed25519 pub/sign,
# ECDSA P-256 DER sign, PEM decoder, RFC 5280 Ed25519 X.509 builder.
# Note: preserves r13 (alloc_fn), r14 (bss_ptr), r15 (os_flag) everywhere!

# ============================================================================
# 0. Connection / Listener Object Field Offsets (73728B allocation, #685, #683)
#    Shared across tls_kdf.s, tls_record.s, and tls.s (included in that order).
# ============================================================================
.equ XTLS_OBJ_SIZE,        73728
.equ XTLS_MAGIC,           0        # 8B: 0x544C (conn) or 0x544D (listener)
.equ XTLS_FD,              8        # 8B: socket fd
.equ XTLS_IS_SERVER,       16       # 8B: 0=client, 1=server
.equ XTLS_IS_DTLS,         24       # 8B: 0=TCP/TLS, 1=UDP/DTLS
.equ XTLS_MIN_VER,         32       # 8B: min allowed protocol version
.equ XTLS_MAX_VER,         40       # 8B: max allowed protocol version
.equ XTLS_NEG_VER,         48       # 8B: negotiated protocol version
.equ XTLS_CIPHER,          56       # 8B: negotiated cipher suite
.equ XTLS_WRITE_SEQ,       64       # 8B: write record sequence number
.equ XTLS_READ_SEQ,        72       # 8B: read record sequence number
.equ XTLS_WRITE_EPOCH,     80       # 8B: DTLS write epoch
.equ XTLS_READ_EPOCH,      88       # 8B: DTLS read epoch
.equ XTLS_ENC_ACTIVE,      96       # 8B: bit0=write enc, bit1=read enc
.equ XTLS_DTLS_MSG_SEQ,    104      # 8B: DTLS handshake message sequence
.equ XTLS_PEER_SA,         112      # 32B: peer sockaddr
.equ XTLS_PEER_SALEN,      144      # 8B: peer sockaddr length
.equ XTLS_FLAGS,           152      # 8B: bit0=SHARED_FD(#539), bit1=EMS(#683), bit2=HAS_RI(#153)
.equ XTLS_CLIENT_RANDOM,   160      # 32B: client_random
.equ XTLS_SERVER_RANDOM,   192      # 32B: server_random
.equ XTLS_WRITE_KEY,       224      # 32B: write symmetric key (16B or 32B)
.equ XTLS_READ_KEY,        256      # 32B: read symmetric key (16B or 32B)
.equ XTLS_WRITE_IV,        288      # 16B: write IV (4B/12B/16B)
.equ XTLS_READ_IV,         304      # 16B: read IV (4B/12B/16B)
.equ XTLS_WRITE_MAC,       320      # 32B: write MAC key (SSL3/CBC)
.equ XTLS_READ_MAC,        352      # 32B: read MAC key (SSL3/CBC)
.equ XTLS_RC4_W,           384      # 272B: RC4 write state
.equ XTLS_RC4_R,           656      # 272B: RC4 read state
.equ XTLS_MASTER_SECRET,   928      # 48B: master_secret (TLS<=1.2) / c_hs_secret (TLS 1.3, 32B)
.equ XTLS_HS_SECRET,       976      # 32B: TLS 1.3 handshake_secret (SHA-256)
.equ XTLS_S_HS_SECRET,     1008     # 32B: TLS 1.3 s_hs_secret (SHA-256)
.equ XTLS_KEY_PRIV,        1040     # 32B: Ed25519 seed or ECDSA P-256 private scalar BE
.equ XTLS_ED_PUB,          1072     # 32B: Ed25519 public key
.equ XTLS_CERT_LEN,        1104     # 8B: inline leaf cert DER len (<=1024)
.equ XTLS_CERT_DER,        1112     # 1024B: inline leaf cert DER (1112..2135)
.equ XTLS_TR_LEN,          2144     # 8B: transcript length
.equ XTLS_TR_PTR,          2152     # 8B: transcript buffer ptr
.equ XTLS_TR_CAP,          2160     # 8B: transcript buffer cap
.equ XTLS_TR_INLINE,       2168     # 8176B: inline transcript buffer (2168..10343)
.equ XTLS_RX_LEN,          10344    # 8B: decrypted/hs rx buffer len
.equ XTLS_RX_POS,          10352    # 8B: decrypted/hs rx buffer pos
.equ XTLS_RX_BUF,          10360    # 18432B: rx buffer (10360..28791)
.equ XTLS_UDP_LEN,         28792    # 8B: DTLS datagram buffer len
.equ XTLS_UDP_POS,         28800    # 8B: DTLS datagram buffer pos
.equ XTLS_UDP_BUF,         28808    # 4088B: DTLS datagram buffer (28808..32895)
.equ XTLS_C_AP_SECRET,     32896    # 32B: TLS 1.3 client app traffic secret (SHA-256)
.equ XTLS_S_AP_SECRET,     32928    # 32B: TLS 1.3 server app traffic secret (SHA-256)
.equ XTLS_KEY_TYPE,        32960    # 8B: 0=Ed25519, 1=ECDSA P-256 (#89)
.equ XTLS_CHAIN_PTR,       32968    # 8B: multi-cert DER chain buffer (#89)
.equ XTLS_CHAIN_CNT,       32976    # 8B: multi-cert DER chain count (#89)
.equ XTLS_LAST_ERR,        32984    # 8B: last error / peer alert desc (#557)
.equ XTLS_NB_RX_STATE,     32992    # 8B: resumable TCP rx state (0=idle,1=hdr,2=body, #156)
.equ XTLS_NB_RX_GOT,       33000    # 8B: bytes received in current rx phase
.equ XTLS_NB_RX_NEED,      33008    # 8B: bytes needed in current rx phase
.equ XTLS_NB_RX_HDR_LEN,   33016    # 8B: header length (2 or 5)
.equ XTLS_NB_RX_RTYPE,     33024    # 8B: record type
.equ XTLS_NB_RX_HDR,       33032    # 16B: header bytes
.equ XTLS_NB_TX_PTR,       33048    # 8B: pending partial write buffer ptr (#156)
.equ XTLS_NB_TX_PENDING,   33056    # 8B: pending partial write bytes left
.equ XTLS_NB_TX_OFF,       33064    # 8B: pending partial write offset
.equ XTLS_NB_TX_LEN,       33072    # 8B: pending partial write total wire len
.equ XTLS_NB_TX_APP_LEN,   33080    # 8B: app payload bytes of pending frame
.equ XTLS_WRITE_AES_CTX,   33088    # 384B: cached write AES-GCM/CBC key schedule (#538)
.equ XTLS_READ_AES_CTX,    33472    # 384B: cached read AES-GCM/CBC key schedule (#538)
.equ XTLS_NB_RX_BODY,      33856    # 18432B: inline rx record body buffer (33856..52287)
.equ XTLS_NB_TX_BUF,       52288    # 20480B: inline tx record frame buffer (52288..72767)
.equ XTLS_ALPN_LEN,        72768    # 8B: negotiated ALPN protocol length (#683)
.equ XTLS_ALPN_BUF,        72776    # 32B: negotiated ALPN protocol bytes (#683)
.equ XTLS_HS_SEC48,        72808    # 48B: TLS 1.3 handshake_secret (SHA-384, #683)
.equ XTLS_C_HS_SEC48,      72856    # 48B: TLS 1.3 c_hs_secret (SHA-384, #683)
.equ XTLS_S_HS_SEC48,      72904    # 48B: TLS 1.3 s_hs_secret (SHA-384, #683)
.equ XTLS_C_AP_SEC48,      72952    # 48B: TLS 1.3 c_ap_secret (SHA-384, #683)
.equ XTLS_S_AP_SEC48,      73000    # 48B: TLS 1.3 s_ap_secret (SHA-384, #683)
.equ XTLS_DTLS_REPLAY_EPOCH, 73048  # 8B: DTLS anti-replay window epoch (H10)
.equ XTLS_DTLS_REPLAY_MAX,   73056  # 8B: DTLS anti-replay max_seq + 1 (0=empty)
.equ XTLS_DTLS_REPLAY_MASK,  73064  # 8B: DTLS 64-bit sliding anti-replay bitmap

# AES cached context internal offsets (#538)
.equ XTLS_AES_CTX_KEY,     304      # 32B: cached key bytes
.equ XTLS_AES_CTX_FLAGS,   336      # 8B: bit0=valid, bit2=is256

# Connection flags (XTLS_FLAGS)
.equ XTLS_FLAG_SHARED_FD,  1        # bit 0: DTLS conn shares listener fd (#539)
.equ XTLS_FLAG_EMS,        2        # bit 1: RFC 7627 Extended Master Secret (#683)
.equ XTLS_FLAG_HAS_RI,     4        # bit 2: RFC 5746 renegotiation_info (#153)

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
# xpe_aes_cbc_cached(..., [rsp+16]=ctx_ptr or 0): caches expanded round keys in ctx[0..239] (#538)
xpe_aes_cbc:
    xor r10d, r10d
    jmp .Lxpe_aes_cbc_go
xpe_aes_cbc_cached:
    mov r10, qword ptr [rsp+16]
.Lxpe_aes_cbc_go:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 304
    # [rsp+0..239]: rk(240B) fallback, [rsp+240]: iv, [rsp+248]: in, [rsp+256]: out,
    # [rsp+264]: len, [rsp+272]: rounds, [rsp+280]: ctx_ptr, [rsp+288]: rk_ptr
    mov qword ptr [rsp+240], rdx
    mov qword ptr [rsp+248], rcx
    mov qword ptr [rsp+256], r8
    mov qword ptr [rsp+264], r9
    mov qword ptr [rsp+280], r10
    mov eax, 10; mov r11d, 14; test rsi, rsi; cmovnz eax, r11d
    mov qword ptr [rsp+272], rax

    # Check AES round-key cache in ctx_ptr (r10) (#538)
    test r10, r10; jz .Lxcbc_nocache
    mov r11, qword ptr [r10+XTLS_AES_CTX_FLAGS]
    and r11, 5
    mov eax, 1; mov ecx, 5; test rsi, rsi; cmovnz eax, ecx
    cmp r11, rax; jne .Lxcbc_cmiss
    mov rax, qword ptr [rdi+0]; xor rax, qword ptr [r10+XTLS_AES_CTX_KEY+0]
    mov rcx, qword ptr [rdi+8]; xor rcx, qword ptr [r10+XTLS_AES_CTX_KEY+8]
    or rax, rcx; jnz .Lxcbc_cmiss
    test rsi, rsi; jz .Lxcbc_chit
    mov rax, qword ptr [rdi+16]; xor rax, qword ptr [r10+XTLS_AES_CTX_KEY+16]
    mov rcx, qword ptr [rdi+24]; xor rcx, qword ptr [r10+XTLS_AES_CTX_KEY+24]
    or rax, rcx; jnz .Lxcbc_cmiss
.Lxcbc_chit:
    mov qword ptr [rsp+288], r10
    jmp .Lxcbc_rk_ok

.Lxcbc_cmiss:
    mov rax, qword ptr [rdi+0]; mov qword ptr [r10+XTLS_AES_CTX_KEY+0], rax
    mov rax, qword ptr [rdi+8]; mov qword ptr [r10+XTLS_AES_CTX_KEY+8], rax
    test rsi, rsi; jz 1f
    mov rax, qword ptr [rdi+16]; mov qword ptr [r10+XTLS_AES_CTX_KEY+16], rax
    mov rax, qword ptr [rdi+24]; mov qword ptr [r10+XTLS_AES_CTX_KEY+24], rax
1:  mov eax, 1; mov ecx, 5; test rsi, rsi; cmovnz eax, ecx
    mov qword ptr [r10+XTLS_AES_CTX_FLAGS], rax
    mov rdx, rsi; mov rsi, r10; call xpe_aes_keyexp
    mov rax, qword ptr [rsp+280]; mov qword ptr [rsp+288], rax
    jmp .Lxcbc_rk_ok

.Lxcbc_nocache:
    mov rdx, rsi; mov rsi, rsp; call xpe_aes_keyexp
    mov qword ptr [rsp+288], rsp

.Lxcbc_rk_ok:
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
    mov rdi, qword ptr [rsp+288]; mov rsi, qword ptr [rsp+272]; call xpe_aes_enc1
    movups xmmword ptr [r12], xmm0; add r12, 16
    movaps xmm15, xmm0
    sub r9, 16; jmp .Lxcbc_enc

.Lxcbc_dec:
    cmp r9, 16; jb .Lxcbc_done
    movups xmm14, xmmword ptr [rbx]; add rbx, 16    # ct
    movaps xmm0, xmm14
    mov rcx, qword ptr [rsp+272]
    mov r11, qword ptr [rsp+288]
    mov rax, rcx; shl rax, 4; lea rdx, [r11 + rax]  # &rk[rounds]
    movups xmm1, xmmword ptr [rdx]; pxor xmm0, xmm1
    dec rcx
1:  sub rdx, 16
    movups xmm1, xmmword ptr [rdx]
    aesimc xmm1, xmm1
    aesdec xmm0, xmm1
    dec rcx; jnz 1b
    movups xmm1, xmmword ptr [r11]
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
# 4. HKDF-Expand-Label (RFC 8446, SHA-256 & SHA-384), TLS 1.2 PRF (SHA-256 & SHA-384),
#    TLS 1.0/1.1 PRF, SSL 3.0 PRF
# ============================================================================
# xpe_hmac_sha384_tls(rdi=key, rsi=klen, rdx=data, rcx=dlen, r8=out48) (#683)
xpe_hmac_sha384_tls:
    mov r9d, 1
    jmp xpe_hmac_sha512_raw

# xpe_hkdf_expand_raw384(rdi=prk48, rsi=info, rdx=ilen, rcx=out, r8=olen) (#683)
xpe_hkdf_expand_raw384:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 624
    # [rsp+0..47]: T(48B), [rsp+48..559]: msg(512B)
    # [rsp+560]: prk48, [rsp+568]: info, [rsp+576]: ilen,
    # [rsp+584]: out, [rsp+592]: olen, [rsp+600]: pos, [rsp+608]: chunk
    mov qword ptr [rsp+560], rdi
    mov qword ptr [rsp+568], rsi
    mov qword ptr [rsp+576], rdx
    mov qword ptr [rsp+584], rcx
    mov qword ptr [rsp+592], r8
    mov qword ptr [rsp+600], 0
    xor ebx, ebx                    # tlen = 0 (0 or 48)
    mov r12d, 1                     # ctr = 1
1:  mov rax, qword ptr [rsp+600]
    cmp rax, qword ptr [rsp+592]; jae 9f
    test rbx, rbx; jz 2f
    lea rdi, [rsp+48]; mov rsi, rsp; mov edx, 48; call xpe_memcpy
2:  lea rdi, [rsp+48+rbx]
    mov rsi, qword ptr [rsp+568]
    mov rdx, qword ptr [rsp+576]
    call xpe_memcpy
    mov rcx, rbx; add rcx, qword ptr [rsp+576]
    mov byte ptr [rsp+48+rcx], r12b
    inc rcx
    mov rdi, qword ptr [rsp+560]
    mov esi, 48
    lea rdx, [rsp+48]
    mov r8, rsp
    mov r9d, 1
    call xpe_hmac_sha512_raw
    mov ebx, 48
    inc r12d
    mov rax, qword ptr [rsp+592]; sub rax, qword ptr [rsp+600]
    cmp rax, 48; jbe 3f; mov eax, 48
3:  mov qword ptr [rsp+608], rax
    mov rdi, qword ptr [rsp+584]; add rdi, qword ptr [rsp+600]
    mov rsi, rsp; mov rdx, rax; call xpe_memcpy
    mov rax, qword ptr [rsp+608]
    add qword ptr [rsp+600], rax
    jmp 1b
9:  add rsp, 624; pop r12; pop rbx; pop rbp; ret

# xpe_hkdf_expand_label(rdi=secret32, rsi=label_cstr, rdx=ctx, rcx=ctx_len, r8=out, r9=out_len)
# xpe_hkdf_expand_label_ex(..., [rsp+8]=is384) (#683)
xpe_hkdf_expand_label:
    xor r10d, r10d
    jmp .Lxhkel_go
xpe_hkdf_expand_label_ex:
    mov r10, qword ptr [rsp+8]
.Lxhkel_go:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 192
    mov qword ptr [rsp+128], rdi
    mov qword ptr [rsp+136], rsi
    mov qword ptr [rsp+144], rdx
    mov qword ptr [rsp+152], rcx
    mov qword ptr [rsp+160], r8
    mov qword ptr [rsp+168], r9
    mov qword ptr [rsp+176], r10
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
    cmp qword ptr [rsp+176], 0; jne 2f
    call xpe_hkdf_expand_raw
    jmp 3f
2:  call xpe_hkdf_expand_raw384
3:  add rsp, 192; pop r12; pop rbx; pop rbp; ret

# xpe_tls12_prf(rdi=secret, rsi=slen, rdx=label_cstr, rcx=seed, r8=seed_len, r9=out, [rsp+8]=out_len)
# xpe_tls12_prf_ex(..., [rsp+16]=is384) (#683: SHA-256 when is384=0, SHA-384 when is384!=0)
xpe_tls12_prf:
    xor r10d, r10d
    jmp .Lxt12prf_go
xpe_tls12_prf_ex:
    mov r10, qword ptr [rsp+16]
.Lxt12prf_go:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 480
    # [rsp+0..47]: tmpA(48B), [rsp+48..95]: blk(48B),
    # [rsp+96..143]: A(i) contiguous before full_seed (+112 SHA-256, +96 SHA-384),
    # [rsp+144..367]: full_seed(224B)
    # [rsp+368]: secret, [rsp+376]: slen, [rsp+384]: out, [rsp+392]: out_len,
    # [rsp+400]: full_seed_len, [rsp+408]: label, [rsp+416]: seed, [rsp+424]: seed_len,
    # [rsp+432]: is384, [rsp+440]: dsize(32 or 48), [rsp+448]: a_ptr
    mov qword ptr [rsp+368], rdi; mov qword ptr [rsp+376], rsi
    mov qword ptr [rsp+384], r9
    mov rax, qword ptr [rbp+16]; mov qword ptr [rsp+392], rax
    mov qword ptr [rsp+408], rdx; mov qword ptr [rsp+416], rcx; mov qword ptr [rsp+424], r8
    mov qword ptr [rsp+432], r10
    mov eax, 32; mov ecx, 48; test r10, r10; cmovnz eax, ecx
    mov qword ptr [rsp+440], rax
    lea rcx, [rsp+144]; sub rcx, rax
    mov qword ptr [rsp+448], rcx
    mov rdi, rdx; call xpe_strlen; mov rbx, rax
    lea rdi, [rsp+144]; mov rsi, qword ptr [rsp+408]; mov rdx, rbx; call xpe_memcpy
    lea rdi, [rsp+144+rbx]; mov rsi, qword ptr [rsp+416]; mov rdx, qword ptr [rsp+424]; call xpe_memcpy
    add rbx, qword ptr [rsp+424]; mov qword ptr [rsp+400], rbx
    # A(1) = HMAC(secret, full_seed) -> a_ptr
    mov rdi, qword ptr [rsp+368]; mov rsi, qword ptr [rsp+376]
    lea rdx, [rsp+144]; mov rcx, rbx; mov r8, qword ptr [rsp+448]
    cmp qword ptr [rsp+432], 0; jne 10f
    call xpe_hmac_sha256_raw; jmp 11f
10: mov r9d, 1; call xpe_hmac_sha512_raw
11: xor r12d, r12d
1:  cmp r12, qword ptr [rsp+392]; jae 9f
    mov rdi, qword ptr [rsp+368]; mov rsi, qword ptr [rsp+376]
    mov rdx, qword ptr [rsp+448]
    mov rcx, qword ptr [rsp+400]; add rcx, qword ptr [rsp+440]
    lea r8, [rsp+48]
    cmp qword ptr [rsp+432], 0; jne 12f
    call xpe_hmac_sha256_raw; jmp 13f
12: mov r9d, 1; call xpe_hmac_sha512_raw
13: mov rbx, qword ptr [rsp+392]; sub rbx, r12
    mov rax, qword ptr [rsp+440]
    cmp rbx, rax; jbe 2f; mov rbx, rax
2:  mov rdi, qword ptr [rsp+384]; add rdi, r12
    lea rsi, [rsp+48]; mov rdx, rbx; call xpe_memcpy
    add r12, rbx
    cmp r12, qword ptr [rsp+392]; jae 9f
    mov rdi, rsp; mov rsi, qword ptr [rsp+448]; mov rdx, qword ptr [rsp+440]; call xpe_memcpy
    mov rdi, qword ptr [rsp+368]; mov rsi, qword ptr [rsp+376]
    mov rdx, rsp; mov rcx, qword ptr [rsp+440]; mov r8, qword ptr [rsp+448]
    cmp qword ptr [rsp+432], 0; jne 14f
    call xpe_hmac_sha256_raw; jmp 1b
14: mov r9d, 1; call xpe_hmac_sha512_raw
    jmp 1b
9:  add rsp, 480; pop r12; pop rbx; pop rbp; ret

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

# ============================================================================
# 5b. ECDSA P-256 (secp256r1) SHA-256 DER Signing (#89)
# ============================================================================
.p2align 4
.Lxp256_n:
    .quad 0xf3b9cac2fc632551, 0xbce6faada7179e84, 0xffffffffffffffff, 0xffffffff00000000
.Lxp256_n_m2:
    .quad 0xf3b9cac2fc63254f, 0xbce6faada7179e84, 0xffffffffffffffff, 0xffffffff00000000
.Lxp256_base_g:
    .quad 0xf4a13945d898c296, 0x77037d812deb33a0, 0xf8bce6e563a440f2, 0x6b17d1f2e12c4247
    .quad 0xcbb6406837bf51f5, 0x2bce33576b315ece, 0x8ee7eb4a7c0f9e16, 0x4fe342e2fe1a7f9b
.p2align 4

# .Lxp256_add_n(rdi=out, rsi=a, rdx=b) — (a + b) mod P256_N
.Lxp256_add_n:
    mov r8,  qword ptr [rsi+0];  mov r9,  qword ptr [rsi+8]
    mov r10, qword ptr [rsi+16]; mov r11, qword ptr [rsi+24]
    add r8,  qword ptr [rdx+0];  adc r9,  qword ptr [rdx+8]
    adc r10, qword ptr [rdx+16]; adc r11, qword ptr [rdx+24]
    mov ecx, 0; adc rcx, 0
    mov qword ptr [rdi+0],  r8;  mov qword ptr [rdi+8],  r9
    mov qword ptr [rdi+16], r10; mov qword ptr [rdi+24], r11
    lea rax, [rip + .Lxp256_n]
    sub r8,  qword ptr [rax+0];  sbb r9,  qword ptr [rax+8]
    sbb r10, qword ptr [rax+16]; sbb r11, qword ptr [rax+24]
    sbb rcx, 0
    jc 1f
    mov qword ptr [rdi+0],  r8;  mov qword ptr [rdi+8],  r9
    mov qword ptr [rdi+16], r10; mov qword ptr [rdi+24], r11
1:  ret

# .Lxp256_mul_n(rdi=out, rsi=a, rdx=b) — (a * b) mod P256_N
.Lxp256_mul_n:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 80
    mov qword ptr [rsp+64], rdi
    mov rdi, rsp; call xmul_4x4
    mov r8,  qword ptr [rsp+32]; mov r9,  qword ptr [rsp+40]
    mov r10, qword ptr [rsp+48]; mov r11, qword ptr [rsp+56]
    lea rbx, [rip + .Lxp256_n]
    mov rax, r8; mov rcx, r9; mov rdx, r10; mov r12, r11
    sub rax, qword ptr [rbx+0];  sbb rcx, qword ptr [rbx+8]
    sbb rdx, qword ptr [rbx+16]; sbb r12, qword ptr [rbx+24]
    jc 1f
    mov r8, rax; mov r9, rcx; mov r10, rdx; mov r11, r12
1:  mov edi, 255
2:  mov eax, edi; shr eax, 6
    mov rcx, qword ptr [rsp + rax*8]
    bt  rcx, rdi
    adc r8,  r8
    adc r9,  r9
    adc r10, r10
    adc r11, r11
    mov esi, 0; adc rsi, 0
    mov rax, r8; mov rcx, r9; mov rdx, r10; mov r12, r11
    sub rax, qword ptr [rbx+0];  sbb rcx, qword ptr [rbx+8]
    sbb rdx, qword ptr [rbx+16]; sbb r12, qword ptr [rbx+24]
    sbb rsi, 0
    jc 3f
    mov r8, rax; mov r9, rcx; mov r10, rdx; mov r11, r12
3:  dec edi; jns 2b
    mov rdi, qword ptr [rsp+64]
    mov qword ptr [rdi+0],  r8;  mov qword ptr [rdi+8],  r9
    mov qword ptr [rdi+16], r10; mov qword ptr [rdi+24], r11
    add rsp, 80; pop r12; pop rbx; pop rbp; ret

# .Lxp256_inv_n(rdi=out, rsi=a) — a^(P256_N - 2) mod P256_N
.Lxp256_inv_n:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 64
    # [rsp+0..31]: res, [rsp+32..63]: base
    mov r12, rdi
    lea rdi, [rsp+32]; mov edx, 32; call xpe_memcpy
    mov qword ptr [rsp+0], 1; mov qword ptr [rsp+8], 0
    mov qword ptr [rsp+16], 0; mov qword ptr [rsp+24], 0
    xor ebx, ebx
1:  mov eax, ebx; shr eax, 6
    lea rcx, [rip + .Lxp256_n_m2]
    mov rcx, qword ptr [rcx + rax*8]
    bt  rcx, rbx; jnc 2f
    mov rdi, rsp; mov rsi, rsp; lea rdx, [rsp+32]; call .Lxp256_mul_n
2:  lea rdi, [rsp+32]; lea rsi, [rsp+32]; lea rdx, [rsp+32]; call .Lxp256_mul_n
    inc ebx; cmp ebx, 256; jb 1b
    mov rdi, r12; mov rsi, rsp; mov edx, 32; call xpe_memcpy
    add rsp, 64; pop r12; pop rbx; pop rbp; ret

# xpe_ecdsa_p256_sign_der(rdi=priv_be32, rsi=msg, rdx=mlen, rcx=der_out) -> rax=der_len | -1
xpe_ecdsa_p256_sign_der:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 496
    # [rsp+0..31]:   z_le,   [rsp+32..63]:  d_le,   [rsp+64..95]:  k_be
    # [rsp+96..127]: k_le,   [rsp+128..159]: r_le,  [rsp+160..191]: s_le
    # [rsp+192..223]: tmp32, [rsp+224..255]: zero32
    # [rsp+256..327]: G(72B), [rsp+336..407]: R(72B)
    # [rsp+416..447]: r_be,  [rsp+448..479]: s_be,  [rsp+480]: retries
    mov rbx, rdi                    # priv_be32
    mov r12, rcx                    # der_out
    mov rdi, rsi; mov rsi, rdx; lea rdx, [rsp+192]; call xpe_sha256_raw
    mov rdi, rsp; lea rsi, [rsp+192]; call xp256_swap32
    lea rdi, [rsp+224]; xor esi, esi; mov edx, 32; call xpe_memset
    mov rdi, rsp; mov rsi, rsp; lea rdx, [rsp+224]; call .Lxp256_add_n
    lea rdi, [rsp+32]; mov rsi, rbx; call xp256_swap32
    lea rdi, [rsp+256]; lea rsi, [rip + .Lxp256_base_g]; mov edx, 64; call xpe_memcpy
    mov qword ptr [rsp+320], 0
    mov qword ptr [rsp+480], 64     # max rejection-sampling attempts (C8)

.Lxecdsa_retry:
    # Unbiased rejection sampling in [1, n-1] (C8: no bit masking/forcing, verify CSPRNG!)
    cmp qword ptr [rsp+480], 0; je .Lxecdsa_fail
    dec qword ptr [rsp+480]
    lea rdi, [rsp+64]; mov esi, 32; call xpe_getrandom
    test rax, rax; jnz .Lxecdsa_fail
    lea rdi, [rsp+96]; lea rsi, [rsp+64]; call xp256_swap32
    mov rax, qword ptr [rsp+96];  or rax, qword ptr [rsp+104]
    or  rax, qword ptr [rsp+112]; or rax, qword ptr [rsp+120]
    test rax, rax; jz .Lxecdsa_retry        # reject k == 0
    mov rax, qword ptr [rsp+96];  sub rax, qword ptr [rip + .Lxp256_n + 0]
    mov rax, qword ptr [rsp+104]; sbb rax, qword ptr [rip + .Lxp256_n + 8]
    mov rax, qword ptr [rsp+112]; sbb rax, qword ptr [rip + .Lxp256_n + 16]
    mov rax, qword ptr [rsp+120]; sbb rax, qword ptr [rip + .Lxp256_n + 24]
    jae .Lxecdsa_retry                      # reject k >= n
    lea rdi, [rsp+336]; lea rsi, [rsp+256]; lea rdx, [rsp+64]; call xp256_scalarmult
    cmp qword ptr [rsp+400], 0; jne .Lxecdsa_retry
    lea rdi, [rsp+128]; lea rsi, [rsp+336]; lea rdx, [rsp+224]; call .Lxp256_add_n
    mov rax, qword ptr [rsp+128]; or rax, qword ptr [rsp+136]
    or  rax, qword ptr [rsp+144]; or rax, qword ptr [rsp+152]
    test rax, rax; jz .Lxecdsa_retry
    lea rdi, [rsp+160]; lea rsi, [rsp+96];  call .Lxp256_inv_n
    lea rdi, [rsp+192]; lea rsi, [rsp+128]; lea rdx, [rsp+32];  call .Lxp256_mul_n
    lea rdi, [rsp+192]; mov rsi, rsp;       lea rdx, [rsp+192]; call .Lxp256_add_n
    lea rdi, [rsp+160]; lea rsi, [rsp+160]; lea rdx, [rsp+192]; call .Lxp256_mul_n
    mov rax, qword ptr [rsp+160]; or rax, qword ptr [rsp+168]
    or  rax, qword ptr [rsp+176]; or rax, qword ptr [rsp+184]
    test rax, rax; jz .Lxecdsa_retry
    lea rdi, [rsp+416]; lea rsi, [rsp+128]; call xp256_swap32
    lea rdi, [rsp+448]; lea rsi, [rsp+160]; call xp256_swap32

    # DER encode: 30 <seq_len> 02 <rlen> [00?] <r> 02 <slen> [00?] <s>
    mov ecx, 2                      # pos inside der_out
    lea rsi, [rsp+416]
    xor r8d, r8d                    # 0=r, 1=s
.Lxecdsa_der_int:
    xor edx, edx
1:  cmp edx, 31; jae 2f
    cmp byte ptr [rsi + rdx], 0; jne 2f
    inc edx; jmp 1b
2:  mov eax, 32; sub eax, edx       # raw_len
    movzx r9d, byte ptr [rsi + rdx]
    shr r9d, 7                      # need_zero (0 or 1)
    mov byte ptr [r12 + rcx], 0x02; inc rcx
    lea r10d, [eax + r9d]
    mov byte ptr [r12 + rcx], r10b; inc rcx
    test r9d, r9d; jz 3f
    mov byte ptr [r12 + rcx], 0; inc rcx
3:  test eax, eax; jz 4f
    mov r10b, byte ptr [rsi + rdx]
    mov byte ptr [r12 + rcx], r10b
    inc rdx; inc rcx; dec eax; jmp 3b
4:  inc r8d; cmp r8d, 2; jae 5f
    lea rsi, [rsp+448]; jmp .Lxecdsa_der_int
5:  mov byte ptr [r12 + 0], 0x30
    lea eax, [ecx - 2]
    mov byte ptr [r12 + 1], al
    mov rax, rcx
    jmp .Lxecdsa_exit
.Lxecdsa_fail:
    mov rax, -1
.Lxecdsa_exit:
    add rsp, 496; pop r12; pop rbx; pop rbp; ret

# xpe_ecdsa_p256_verify_der(rdi=pub65, rsi=msg, rdx=mlen, rcx=der, r8=dlen) -> rax=1 ok, 0 fail (C7)
xpe_ecdsa_p256_verify_der:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14
    sub rsp, 648
    # [0..31]: z_le, [32..63]: r_le, [64..95]: s_le, [96..127]: w_le,
    # [128..159]: u1_le, [160..191]: u2_le, [192..223]: u1_be, [224..255]: u2_be,
    # [256..287]: tmp32/zero32, [288..359]: Q(72), [368..439]: P1(72),
    # [448..519]: P2(72), [528..599]: G(72), [608]: msg, [616]: mlen, [624]: der, [632]: dlen
    mov rbx, rdi                    # pub65
    mov qword ptr [rsp+608], rsi
    mov qword ptr [rsp+616], rdx
    mov r12, rcx                    # der
    mov r14, r8                     # dlen

    # 1. Validate uncompressed P-256 public key Q on curve
    cmp byte ptr [rbx], 4; jne .Lxev_fail
    lea rdi, [rsp+288]; lea rsi, [rbx+1];  call xp256_swap32
    lea rdi, [rsp+320]; lea rsi, [rbx+33]; call xp256_swap32
    mov qword ptr [rsp+352], 0
    lea rdi, [rsp+288]; call xp256_point_valid
    test eax, eax; jz .Lxev_fail

    # 2. Strictly parse DER SEQUENCE { INTEGER r, INTEGER s }
    cmp r14, 8; jb .Lxev_fail
    cmp byte ptr [r12+0], 0x30; jne .Lxev_fail
    movzx eax, byte ptr [r12+1]; add eax, 2
    cmp rax, r14; jne .Lxev_fail
    mov ebx, 2                      # pos in der
    xor r8d, r8d                    # 0=r, 1=s
.Lxev_int_lp:
    lea rax, [rbx + 2]; cmp rax, r14; ja .Lxev_fail
    cmp byte ptr [r12 + rbx], 0x02; jne .Lxev_fail
    inc rbx
    movzx ecx, byte ptr [r12 + rbx]; inc rbx
    test ecx, ecx; jz .Lxev_fail
    lea rax, [rbx + rcx]; cmp rax, r14; ja .Lxev_fail
    movzx edx, byte ptr [r12 + rbx]
    test edx, 0x80; jnz .Lxev_fail  # reject negative ASN.1 integer
    test edx, edx; jnz 1f
    cmp ecx, 1; jbe 1f
    inc rbx; dec ecx
1:  cmp ecx, 32; ja .Lxev_fail
    push rcx; push r8
    lea rdi, [rsp+16+256]; xor esi, esi; mov edx, 32; call xpe_memset
    mov rcx, qword ptr [rsp+8]
    mov eax, 32; sub eax, ecx
    lea rdi, [rsp+16+256+rax]; lea rsi, [r12 + rbx]; mov rdx, rcx; call xpe_memcpy
    pop r8; pop rcx
    add rbx, rcx
    lea rdi, [rsp+32]; lea rax, [rsp+64]; test r8d, r8d; cmovnz rdi, rax
    lea rsi, [rsp+256]
    push r8; call xp256_swap32; pop r8
    test r8d, r8d; jnz 2f
    mov r8d, 1; jmp .Lxev_int_lp
2:  cmp rbx, r14; jne .Lxev_fail

    # 3. Validate 1 <= r_le < n and 1 <= s_le < n
    mov rax, qword ptr [rsp+32]; or rax, qword ptr [rsp+40]
    or  rax, qword ptr [rsp+48]; or rax, qword ptr [rsp+56]
    test rax, rax; jz .Lxev_fail
    mov rax, qword ptr [rsp+32]; sub rax, qword ptr [rip + .Lxp256_n + 0]
    mov rax, qword ptr [rsp+40]; sbb rax, qword ptr [rip + .Lxp256_n + 8]
    mov rax, qword ptr [rsp+48]; sbb rax, qword ptr [rip + .Lxp256_n + 16]
    mov rax, qword ptr [rsp+56]; sbb rax, qword ptr [rip + .Lxp256_n + 24]
    jae .Lxev_fail
    mov rax, qword ptr [rsp+64]; or rax, qword ptr [rsp+72]
    or  rax, qword ptr [rsp+80]; or rax, qword ptr [rsp+88]
    test rax, rax; jz .Lxev_fail
    mov rax, qword ptr [rsp+64]; sub rax, qword ptr [rip + .Lxp256_n + 0]
    mov rax, qword ptr [rsp+72]; sbb rax, qword ptr [rip + .Lxp256_n + 8]
    mov rax, qword ptr [rsp+80]; sbb rax, qword ptr [rip + .Lxp256_n + 16]
    mov rax, qword ptr [rsp+88]; sbb rax, qword ptr [rip + .Lxp256_n + 24]
    jae .Lxev_fail

    # 4. z_le = swap32(SHA256(msg, mlen)) mod n
    mov rdi, qword ptr [rsp+608]; mov rsi, qword ptr [rsp+616]
    lea rdx, [rsp+256]; call xpe_sha256_raw
    mov rdi, rsp; lea rsi, [rsp+256]; call xp256_swap32
    lea rdi, [rsp+256]; xor esi, esi; mov edx, 32; call xpe_memset
    mov rdi, rsp; mov rsi, rsp; lea rdx, [rsp+256]; call .Lxp256_add_n

    # 5. w = s^-1 mod n, u1 = z*w mod n, u2 = r*w mod n
    lea rdi, [rsp+96];  lea rsi, [rsp+64]; call .Lxp256_inv_n
    lea rdi, [rsp+128]; mov rsi, rsp;      lea rdx, [rsp+96]; call .Lxp256_mul_n
    lea rdi, [rsp+160]; lea rsi, [rsp+32]; lea rdx, [rsp+96]; call .Lxp256_mul_n
    lea rdi, [rsp+192]; lea rsi, [rsp+128]; call xp256_swap32
    lea rdi, [rsp+224]; lea rsi, [rsp+160]; call xp256_swap32

    # 6. R = u1*G + u2*Q
    lea rdi, [rsp+528]; lea rsi, [rip + .Lxp256_base_g]; mov edx, 64; call xpe_memcpy
    mov qword ptr [rsp+592], 0
    lea rdi, [rsp+368]; lea rsi, [rsp+528]; lea rdx, [rsp+192]; call xp256_scalarmult
    lea rdi, [rsp+448]; lea rsi, [rsp+288]; lea rdx, [rsp+224]; call xp256_scalarmult
    lea rdi, [rsp+368]; lea rsi, [rsp+368]; lea rdx, [rsp+448]; call xp256_pt_add
    cmp qword ptr [rsp+432], 0; jne .Lxev_fail

    # 7. v = R.x mod n; valid iff v == r_le
    lea rdi, [rsp+256]; xor esi, esi; mov edx, 32; call xpe_memset
    lea rdi, [rsp+256]; lea rsi, [rsp+368]; lea rdx, [rsp+256]; call .Lxp256_add_n
    lea rdi, [rsp+256]; lea rsi, [rsp+32]; mov edx, 32; call xpe_ct_memcmp
    test eax, eax; sete al; movzx eax, al; jmp .Lxev_ret
.Lxev_fail:
    xor eax, eax
.Lxev_ret:
    add rsp, 648; pop r14; pop r12; pop rbx; pop rbp; ret

# xpe_pem_decode_next(rdi=pem_cstr, rsi=out, rdx=max_len) -> rax=decoded_len, rdx=next_pem_ptr (#89)
# xpe_pem_decode(rdi=pem_cstr, rsi=out, rdx=max_len) -> rax=decoded_len
xpe_pem_decode:
xpe_pem_decode_next:
    test rdi, rdi; jz .Lxpm_z
0:  movzx eax, byte ptr [rdi]
    test al, al; jz .Lxpm_z
    cmp al, ' '; je 01f
    cmp al, 10; je 01f
    cmp al, 13; je 01f
    cmp al, 9; jne 02f
01: inc rdi; jmp 0b
02: cmp al, '-'; jne .Lxpm_b64
1:  movzx eax, byte ptr [rdi]; inc rdi
    test al, al; jz .Lxpm_z
    cmp al, 10; jne 1b
.Lxpm_b64:
    xor r8d, r8d; xor r9d, r9d; xor ecx, ecx        # out_len=r8, bitbuf=r9, nbits=ecx
2:  movzx eax, byte ptr [rdi]; inc rdi
    test al, al; jz .Lxpm_eof
    cmp al, '-'; je .Lxpm_endline
    cmp al, '='; je .Lxpm_skip_end
    cmp al, 'A'; jb 3f; cmp al, 'Z'; ja 3f; sub eax, 'A'; jmp 7f
3:  cmp al, 'a'; jb 4f; cmp al, 'z'; ja 4f; sub eax, 71; jmp 7f
4:  cmp al, '0'; jb 5f; cmp al, '9'; ja 5f; add eax, 4; jmp 7f
5:  cmp al, '+'; jne 6f; mov eax, 62; jmp 7f
6:  cmp al, '/'; jne 2b; mov eax, 63
7:  shl r9d, 6; or r9d, eax; add ecx, 6
    cmp ecx, 8; jb 2b
    sub ecx, 8
    mov eax, r9d; shr eax, cl
    cmp r8, rdx; jae .Lxpm_skip_end
    mov byte ptr [rsi+r8], al; inc r8; jmp 2b
.Lxpm_skip_end:
8:  movzx eax, byte ptr [rdi]
    test al, al; jz .Lxpm_done
    inc rdi
    cmp al, '-'; jne 8b
.Lxpm_endline:
81: movzx eax, byte ptr [rdi]
    test al, al; jz .Lxpm_done
    inc rdi
    cmp al, 10; jne 81b
    jmp .Lxpm_done
.Lxpm_eof:
    dec rdi
.Lxpm_done:
    mov rax, r8; mov rdx, rdi; ret
.Lxpm_z:
    xor eax, eax; xor edx, edx; ret

# .Lxmemfind(rdi=hay, rsi=hlen, rdx=ndl, rcx=nlen) -> rax=offset or -1
.Lxmemfind:
    cmp rsi, rcx; jb 8f
    sub rsi, rcx                    # max_off
    xor r8d, r8d                    # i
1:  cmp r8, rsi; ja 8f
    xor r9d, r9d                    # j
2:  cmp r9, rcx; jae 7f
    lea r10, [r8 + r9]
    mov al, byte ptr [rdi + r10]
    cmp al, byte ptr [rdx + r9]; jne 3f
    inc r9; jmp 2b
3:  inc r8; jmp 1b
7:  mov rax, r8; ret
8:  mov rax, -1; ret

# xpe_tls_setup_cert(rdi=conn, rsi=certPem, rdx=keyPem) -> rax=0 ok, -1 unsupported key
# Supports Ed25519 (key_type=0) & ECDSA P-256 (key_type=1) + multi-cert PEM chains (#89)
# Auto-generates unique RFC 5280 Ed25519 self-signed dev cert with random serial, SHA-1 SKI, CA=FALSE, SAN (#686)
xpe_tls_setup_cert:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 288
    # [rsp+0..223]: key_der(224B), [rsp+224]: certPem, [rsp+232]: keyPem,
    # [rsp+240]: kder_len, [rsp+248]: chain_buf, [rsp+256]: chain_off, [rsp+264]: chain_cnt
    mov rbx, rdi
    mov qword ptr [rsp+224], rsi
    mov qword ptr [rsp+232], rdx

    mov qword ptr [rbx+XTLS_KEY_TYPE], 0    # key_type = 0 (Ed25519)
    mov qword ptr [rbx+XTLS_CHAIN_PTR], 0   # chain_ptr = 0
    mov qword ptr [rbx+XTLS_CHAIN_CNT], 0   # chain_cnt = 0

    # 1. Setup private key (Ed25519 or ECDSA P-256 from PEM, else random Ed25519 seed)
    test rdx, rdx; jz .Lxsc_rand_ed
    cmp byte ptr [rdx], 0; je .Lxsc_rand_ed
    mov rdi, rdx; mov rsi, rsp; mov edx, 224; call xpe_pem_decode
    mov qword ptr [rsp+240], rax
    cmp rax, 32; jb .Lxsc_err
    # Check Ed25519 OID: 06 03 2b 65 70
    mov rdi, rsp; mov rsi, rax; lea rdx, [rip + .Lxoid_ed25519]; mov ecx, 5; call .Lxmemfind
    test rax, rax; js .Lxsc_chk_p256
    mov rax, qword ptr [rsp+240]; sub rax, 32
    lea rdi, [rbx+XTLS_KEY_PRIV]; lea rsi, [rsp+rax]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+XTLS_KEY_PRIV]; lea rsi, [rbx+XTLS_ED_PUB]; call xpe_ed25519_pub_raw
    jmp .Lxsc_certs

.Lxsc_chk_p256:
    # Check P-256 OID (06 08 2a 86 48 ce 3d 03 01 07) + SEC1 prefix (02 01 01 04 20)
    mov rdi, rsp; mov rsi, qword ptr [rsp+240]; lea rdx, [rip + .Lxoid_p256]; mov ecx, 10; call .Lxmemfind
    test rax, rax; js .Lxsc_err
    mov rdi, rsp; mov rsi, qword ptr [rsp+240]; lea rdx, [rip + .Lxsec1_ec_hdr]; mov ecx, 5; call .Lxmemfind
    test rax, rax; js .Lxsc_err
    add rax, 5
    lea rcx, [rax + 32]
    cmp rcx, qword ptr [rsp+240]; ja .Lxsc_err
    lea rdi, [rbx+XTLS_KEY_PRIV]; lea rsi, [rsp+rax]; mov edx, 32; call xpe_memcpy
    mov qword ptr [rbx+XTLS_KEY_TYPE], 1    # key_type = 1 (ECDSA P-256)
    jmp .Lxsc_certs

.Lxsc_rand_ed:
    lea rdi, [rbx+XTLS_KEY_PRIV]; mov esi, 32; call xpe_getrandom
    test rax, rax; jnz .Lxsc_err
    lea rdi, [rbx+XTLS_KEY_PRIV]; lea rsi, [rbx+XTLS_ED_PUB]; call xpe_ed25519_pub_raw

.Lxsc_certs:
    # 2. Decode certificate chain (1 or more PEM certificates, #89)
    mov r12, qword ptr [rsp+224]
    test r12, r12; jz .Lxsc_autogen
    cmp byte ptr [r12], 0; je .Lxsc_autogen
    mov edi, 32768; call r13
    test rax, rax; jz .Lxsc_err
    mov qword ptr [rsp+248], rax    # chain_buf
    mov qword ptr [rsp+256], 0      # chain_off
    mov qword ptr [rsp+264], 0      # chain_cnt
.Lxsc_cert_lp:
    mov rax, qword ptr [rsp+256]
    cmp rax, 32764; jae .Lxsc_cert_done
    mov rdi, r12
    mov rsi, qword ptr [rsp+248]; add rsi, rax; add rsi, 4
    mov edx, 32764; sub rdx, rax
    call xpe_pem_decode_next
    test rax, rax; jz .Lxsc_cert_done
    mov r12, rdx                    # advance pem_ptr
    mov rcx, qword ptr [rsp+248]
    mov r8,  qword ptr [rsp+256]
    mov dword ptr [rcx + r8], eax   # store u32 cert_len
    cmp qword ptr [rsp+264], 0; jne 25f
    cmp rax, 1024; ja 25f
    mov qword ptr [rbx+XTLS_CERT_LEN], rax
    mov qword ptr [rsp+272], rax
    lea rdi, [rbx+XTLS_CERT_DER]; lea rsi, [rcx + r8 + 4]; mov rdx, rax; call xpe_memcpy
    mov rax, qword ptr [rsp+272]
25: add rax, 4
    add qword ptr [rsp+256], rax
    inc qword ptr [rsp+264]
    cmp qword ptr [rsp+264], 16; jb .Lxsc_cert_lp
.Lxsc_cert_done:
    cmp qword ptr [rsp+264], 0; je .Lxsc_autogen
    mov rax, qword ptr [rsp+248]; mov qword ptr [rbx+XTLS_CHAIN_PTR], rax
    mov rax, qword ptr [rsp+264]; mov qword ptr [rbx+XTLS_CHAIN_CNT], rax
    xor eax, eax; jmp .Lxsc_ret

.Lxsc_autogen:
    cmp qword ptr [rbx+XTLS_KEY_TYPE], 0; jne .Lxsc_err
    lea r12, [rbx+XTLS_CERT_DER]
    mov byte ptr [r12+0], 0x30; mov byte ptr [r12+1], 0x82
    mov byte ptr [r12+2], 0x01; mov byte ptr [r12+3], 0x3c
    lea rdi, [r12+4]; lea rsi, [rip + .Lx509_tbs_tmpl]; mov edx, 242; call xpe_memcpy
    lea rdi, [r12+14]; mov esi, 20; call xpe_getrandom
    test rax, rax; jnz .Lxsc_err
    and byte ptr [r12+14], 0x3f; or byte ptr [r12+14], 0x40
    lea rdi, [r12+119]; lea rsi, [rbx+XTLS_ED_PUB]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+XTLS_ED_PUB]; mov esi, 32; lea rdx, [r12+166]; call xpe_sha1_raw
    lea rdi, [r12+246]; lea rsi, [rip + .Lx509_sig_hdr]; mov edx, 10; call xpe_memcpy
    lea rdi, [rbx+XTLS_KEY_PRIV]; lea rsi, [r12+4]; mov edx, 242; lea rcx, [r12+256]; call xpe_ed25519_sign_raw
    mov qword ptr [rbx+XTLS_CERT_LEN], 320
    xor eax, eax; jmp .Lxsc_ret

.Lxsc_err:
    mov rax, -1
.Lxsc_ret:
    add rsp, 288; pop r12; pop rbx; pop rbp; ret

.Lxoid_ed25519:
    .byte 0x06,0x03,0x2b,0x65,0x70
.Lxoid_p256:
    .byte 0x06,0x08,0x2a,0x86,0x48,0xce,0x3d,0x03,0x01,0x07
.Lxsec1_ec_hdr:
    .byte 0x02,0x01,0x01,0x04,0x20
.Lx509_tbs_tmpl:
    .byte 0x30,0x81,0xef,0xa0,0x03,0x02,0x01,0x02,0x02,0x14,0x41,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x30,0x05
    .byte 0x06,0x03,0x2b,0x65,0x70,0x30,0x0f,0x31,0x0d,0x30,0x0b,0x06,0x03,0x55,0x04,0x03
    .byte 0x0c,0x04,0x6c,0x75,0x6d,0x61,0x30,0x1e,0x17,0x0d,0x32,0x30,0x30,0x31,0x30,0x31
    .byte 0x30,0x30,0x30,0x30,0x30,0x30,0x5a,0x17,0x0d,0x34,0x39,0x31,0x32,0x33,0x31,0x32
    .byte 0x33,0x35,0x39,0x35,0x39,0x5a,0x30,0x0f,0x31,0x0d,0x30,0x0b,0x06,0x03,0x55,0x04
    .byte 0x03,0x0c,0x04,0x6c,0x75,0x6d,0x61,0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70
    .byte 0x03,0x21,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0xa3,0x5d,0x30,0x5b,0x30,0x1d,0x06,0x03,0x55,0x1d,0x0e,0x04,0x16
    .byte 0x04,0x14,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x30,0x0c,0x06,0x03,0x55,0x1d,0x13,0x01,0x01,0xff
    .byte 0x04,0x02,0x30,0x00,0x30,0x2c,0x06,0x03,0x55,0x1d,0x11,0x04,0x25,0x30,0x23,0x82
    .byte 0x09,0x6c,0x6f,0x63,0x61,0x6c,0x68,0x6f,0x73,0x74,0x87,0x04,0x7f,0x00,0x00,0x01
    .byte 0x87,0x10,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x01
.Lx509_sig_hdr:
    .byte 0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x41,0x00
.p2align 4
