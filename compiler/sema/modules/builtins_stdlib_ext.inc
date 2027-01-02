# compiler/sema/modules/builtins_stdlib_ext.inc — Builtins: crypto, encoding, time, rand, path & os/net extensions
.Lsbx_str_0:
    call .Lsbf_check_hosted
    cmp ebx, BUILTIN_OS_TEMP_DIR
    jne 1f
    or qword ptr [rip + g_os_used], 1
1:  mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret

.Lsbx_u64_0_hosted:
    call .Lsbf_check_hosted
    jmp .Lsbx_u64_0_go
.Lsbx_u64_0:
    call .Lsbf_check_alloc
.Lsbx_u64_0_go:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_U64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_U64; jmp .Lse_ret

.Lsbx_i64_0:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64; jmp .Lse_ret

.Lsbx_void_1i64:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID; jmp .Lse_ret

.Lsbx_i64_2:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64; jmp .Lse_ret

.Lsbx_str_2str:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret

.Lsbx_optstr_1str:
    call .Lsbf_check_alloc
    mov r15d, TY_OPT_BASE + TY_STR
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret

# crypto.sha256Bytes / md5Bytes(buf: readonly u8[], len: i64): str
.Lsbx_str_u8buf_i64:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 2; jne .Lse_arity_err_bi
    # Both native emitters load the pointer and length from a variable slot.
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr_str_r14
1:  cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; je 2f
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    call sema_err_buf_var_at
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
2:  movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr_str_r14
    mov eax, TY_STR; jmp .Lse_ret

# crypto.randomBytes(buf: u8[], len: i64): i64
.Lsbx_i64_mu8buf_i64:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov rdi, r14
    jmp .Lsbf_check_mut_bytes

# Table-driven typechecker for all 47 Phase 3 & Phase 4 Production Builtins (0x10120..0x1014E)
# Descriptor (8 bytes per op): { ret_ty, arity, arg0, arg1, arg2, arg3, arg4, arg5 }
# arg kind: 0=none, 1=str, 2=i64, 3=ro_u8_buf, 4=mut_u8_buf
.Lsbx_prod_ext:
    mov eax, ebx
    sub eax, BUILTIN_PROD_BASE
    cmp eax, 96
    je 15f
    cmp eax, 25
    jb 1f
    cmp eax, BUILTIN_NET_UDP_RECV6 - BUILTIN_PROD_BASE
    jbe 15f
    cmp eax, 46
    ja 1f
    call .Lsbf_check_net
    jmp 2f
15: call .Lsbf_check_posix
    jmp 2f
1:  mov edi, TMASK_FULL64_ALLOC & ~(1<<TARGET_WINDOWS_ARM64)
    call .Lsbf_check_mask
2:  mov eax, ebx
    sub eax, BUILTIN_PROD_BASE
    lea r15, [rip + .Lprod_sema_tab]
    lea r15, [r15 + rax * 8]
    movzx ecx, byte ptr [r15 + 0]       # ret_ty
    mov dword ptr [r12 + NODE_OFF_TYPE], ecx
    movzx edx, byte ptr [r15 + 1]       # expected arity
    cmp ebx, BUILTIN_NET_UDP_RECV6
    jne .Lsbx_pe_chk_arity
    cmp r13d, 2
    jb .Lse_arity_err_bi
    cmp r13d, 3
    ja .Lse_arity_err_bi
    mov edx, r13d
    jmp .Lsbx_pe_arity_ok
.Lsbx_pe_chk_arity:
    cmp r13d, edx
    jne .Lse_arity_err_bi
.Lsbx_pe_arity_ok:
    # Walk args r14 (linked list) for i = 0..edx-1
    push r15
    mov r15d, edx                       # actual arity to check (2..6)
    xor ebx, ebx                        # i = 0
    mov r13, r14                        # cur arg node idx
    mov r14, -1                         # prev arg node idx
.Lsbx_pe_loop:
    cmp ebx, r15d
    jae .Lsbx_pe_ok
    mov rax, qword ptr [rsp]
    movzx edx, byte ptr [rax + 2 + rbx] # arg kind
    cmp edx, 1; je .Lsbx_pe_str
    cmp edx, 2; je .Lsbx_pe_i64
    cmp edx, 3; je .Lsbx_pe_ro8
    cmp edx, 4; je .Lsbx_pe_mu8
    jmp .Lsbx_pe_next
.Lsbx_pe_str:
    mov rdi, r13; call sema_want_str
    cmp eax, -1; je .Lsbx_pe_err
    jmp .Lsbx_pe_next
.Lsbx_pe_i64:
    mov rdi, r13; call sema_want_i64
    cmp eax, -1; je .Lsbx_pe_err
    jmp .Lsbx_pe_next
.Lsbx_pe_ro8:
    mov rdi, r13; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je .Lsbx_pe_next
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lsbx_pe_next
    cmp ecx, TY_ARRAY_BASE + TY_U8; je .Lsbx_pe_next
    cmp ecx, TY_VEC_BASE + TY_U8; je .Lsbx_pe_next
    jmp .Lsbx_pe_err
.Lsbx_pe_mu8:
    mov rdi, r13; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lsbx_pe_next
    cmp ecx, TY_ARRAY_BASE + TY_U8; je .Lsbx_pe_mu8_mut
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbx_pe_err
.Lsbx_pe_mu8_mut:
    mov rdi, r13
    call sema_check_buf_mut_arg
    jmp .Lsbx_pe_next
.Lsbx_pe_next:
    mov r14, r13
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    inc ebx
    jmp .Lsbx_pe_loop
.Lsbx_pe_ok:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_UDP_RECV6
    jne 1f
    cmp r15d, 2
    jne 1f
    # Pad 2-arg net.udpRecvFrom6(fd, buf) with synthetic arg2 = -1 (sentinel for no peer buffer)
    mov edi, NODE_INT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], -1
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov dword ptr [r12 + NODE_OFF_EXTRA], 3
1:  pop r15
    movzx eax, byte ptr [r15 + 0]
    jmp .Lse_ret
.Lsbx_pe_err:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    call sema_err_arg_at
    pop r15
    movzx eax, byte ptr [r15 + 0]
    jmp .Lse_ret

SEC_RODATA
.p2align 3
.Lprod_sema_tab:
    # 0..6: hashes & KDFs
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 0:  crypto.sha1(str) -> str
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 1:  crypto.sha384(str) -> str
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 2:  crypto.sha512(str) -> str
    .byte TY_STR,  2, 1, 1, 0, 0, 0, 0   # 3:  crypto.hmacSha384(str, str) -> str
    .byte TY_STR,  2, 1, 1, 0, 0, 0, 0   # 4:  crypto.hmacSha512(str, str) -> str
    .byte TY_STR,  2, 1, 1, 0, 0, 0, 0   # 5:  crypto.hkdfExtract(str, str) -> str
    .byte TY_STR,  3, 1, 1, 2, 0, 0, 0   # 6:  crypto.hkdfExpand(str, str, i64) -> str
    # 7..12: AEAD (key, nonce, aad, in, out)
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 7:  aes128GcmEncrypt
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 8:  aes128GcmDecrypt
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 9:  aes256GcmEncrypt
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 10: aes256GcmDecrypt
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 11: chacha20Poly1305Encrypt
    .byte TY_I64,  5, 3, 3, 3, 3, 4, 0   # 12: chacha20Poly1305Decrypt
    # 13..19: ECC (X25519, Ed25519, P-256)
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 13: x25519Public(priv, outPub)
    .byte TY_I64,  3, 3, 3, 4, 0, 0, 0   # 14: x25519Shared(priv, peer, out)
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 15: ed25519Public(seed, outPub)
    .byte TY_I64,  3, 3, 3, 4, 0, 0, 0   # 16: ed25519Sign(seed, msg, outSig)
    .byte TY_BOOL, 3, 3, 3, 3, 0, 0, 0   # 17: ed25519Verify(pub, msg, sig) -> bool
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 18: p256Public(priv, outPub)
    .byte TY_I64,  3, 3, 3, 4, 0, 0, 0   # 19: p256Shared(priv, peer, out)
    # 20..24: Gzip
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 20: gzip.compress(src, out)
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 21: gzip.decompress(src, out)
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 22: gzip.deflate(src, out)
    .byte TY_I64,  2, 3, 4, 0, 0, 0, 0   # 23: gzip.inflate(src, out)
    .byte TY_I64,  1, 3, 0, 0, 0, 0, 0   # 24: gzip.crc32(src)
    # 25..31: DNS & IPv6
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 25: net.resolve(host)
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 26: net.resolve6(host)
    .byte TY_I64,  2, 1, 2, 0, 0, 0, 0   # 27: net.tcpListen6(addr, port)
    .byte TY_I64,  2, 1, 2, 0, 0, 0, 0   # 28: net.tcpConnect6(host, port)
    .byte TY_I64,  2, 1, 2, 0, 0, 0, 0   # 29: net.udpBind6(addr, port)
    .byte TY_I64,  5, 2, 3, 2, 1, 2, 0   # 30: net.udpSendTo6(fd, buf, len, host, port)
    .byte TY_I64,  2, 2, 4, 4, 0, 0, 0   # 31: net.udpRecvFrom6(fd, buf[, peer])
    # 32..46: TLS / SSL / DTLS
    .byte TY_I64,  2, 1, 2, 0, 0, 0, 0   # 32: tls.connect(host, port)
    .byte TY_I64,  4, 1, 2, 2, 2, 0, 0   # 33: tls.connectVersion(host, port, minVer, maxVer)
    .byte TY_I64,  4, 1, 2, 1, 1, 0, 0   # 34: tls.listen(addr, port, certPem, keyPem)
    .byte TY_I64,  6, 1, 2, 1, 1, 2, 2   # 35: tls.listenVersion(addr, port, certPem, keyPem, minVer, maxVer)
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 36: tls.accept(srv)
    .byte TY_I64,  2, 2, 1, 0, 0, 0, 0   # 37: tls.send(conn, data)
    .byte TY_I64,  3, 2, 3, 2, 0, 0, 0   # 38: tls.sendBytes(conn, buf, len)
    .byte TY_STR,  2, 2, 2, 0, 0, 0, 0   # 39: tls.recv(conn, maxLen)
    .byte TY_I64,  2, 2, 4, 0, 0, 0, 0   # 40: tls.recvBytes(conn, buf)
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 41: tls.protocolVersion(conn)
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 42: tls.close(conn)
    .byte TY_I64,  4, 1, 2, 2, 2, 0, 0   # 43: tls.dtlsConnect(host, port, minVer, maxVer)
    .byte TY_I64,  6, 1, 2, 1, 1, 2, 2   # 44: tls.dtlsListen(addr, port, certPem, keyPem, minVer, maxVer)
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 45: tls.dtlsAccept(srv)
    .byte TY_I64,  6, 2, 2, 1, 1, 2, 2   # 46: tls.wrapFd(fd, isServer, hostOrCert, keyPem, minVer, maxVer)
    .byte TY_STR,  0, 0, 0, 0, 0, 0, 0   # 47: uuid.v4
    .byte TY_STR,  0, 0, 0, 0, 0, 0, 0   # 48: uuid.v7
    .byte TY_STR,  0, 0, 0, 0, 0, 0, 0   # 49: uuid.nil
    .byte TY_BOOL,  1, 1, 0, 0, 0, 0, 0   # 50: uuid.isValid
    .byte TY_I64,  1, 1, 0, 0, 0, 0, 0   # 51: uuid.version
    .byte TY_I64,  1, 1, 0, 0, 0, 0, 0   # 52: uuid.variant
    .byte TY_STR,  2, 1, 1, 0, 0, 0, 0   # 53: uuid.v3
    .byte TY_STR,  2, 1, 1, 0, 0, 0, 0   # 54: uuid.v5
    .byte TY_I64,  2, 1, 4, 0, 0, 0, 0   # 55: uuid.toBytes
    .byte TY_STR,  1, 3, 0, 0, 0, 0, 0   # 56: uuid.fromBytes
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 57: crypto.sha3_256
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 58: crypto.sha3_512
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 59: crypto.blake2b
    .byte TY_STR,  4, 1, 1, 2, 2, 0, 0   # 60: crypto.pbkdf2Sha256
    .byte TY_STR,  2, 1, 1, 0, 0, 0, 0   # 61: crypto.hmacSha1
    .byte TY_STR,  2, 1, 1, 0, 0, 0, 0   # 62: crypto.hmacMd5
    .byte TY_I64,   5, 3, 3, 3, 2, 4, 0   # 63: crypto.aes128CtrXor
    .byte TY_I64,   5, 3, 3, 3, 2, 4, 0   # 64: crypto.aes256CtrXor
    .byte TY_I64,   5, 3, 3, 3, 2, 4, 0   # 65: crypto.aes128CbcEncrypt
    .byte TY_I64,   5, 3, 3, 3, 2, 4, 0   # 66: crypto.aes128CbcDecrypt
    .byte TY_I64,   5, 3, 3, 3, 2, 4, 0   # 67: crypto.aes256CbcEncrypt
    .byte TY_I64,   5, 3, 3, 3, 2, 4, 0   # 68: crypto.aes256CbcDecrypt
    .byte TY_I64,  3, 4, 3, 2, 0, 0, 0   # 69: bytes.copy
    .byte TY_I64,  3, 4, 2, 2, 0, 0, 0   # 70: bytes.fill
    .byte TY_I64,  2, 3, 3, 0, 0, 0, 0   # 71: bytes.compare
    .byte TY_BOOL,  2, 3, 3, 0, 0, 0, 0   # 72: bytes.equal
    .byte TY_I64,  3, 3, 2, 2, 0, 0, 0   # 73: bytes.findByte
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 74: bits.popcount
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 75: bits.clz
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 76: bits.ctz
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 77: bits.width
    .byte TY_U64,  2, 2, 2, 0, 0, 0, 0   # 78: bits.rotl
    .byte TY_U64,  2, 2, 2, 0, 0, 0, 0   # 79: bits.rotr
    .byte TY_U64,  1, 2, 0, 0, 0, 0, 0   # 80: bits.bswap
    .byte TY_U64,  1, 2, 0, 0, 0, 0, 0   # 81: bits.bitReverse
    .byte TY_BOOL,  1, 2, 0, 0, 0, 0, 0   # 82: bits.isPow2
    .byte TY_STR,  1, 2, 0, 0, 0, 0, 0   # 83: time.iso8601
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 84: time.year
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 85: time.month
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 86: time.day
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 87: time.hour
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 88: time.minute
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 89: time.second
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 90: time.weekday
    .byte TY_I64,  1, 2, 0, 0, 0, 0, 0   # 91: time.yearDay
    .byte TY_I64,  3, 2, 2, 2, 0, 0, 0   # 92: time.daysFromCivil
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 93: encoding.base64UrlEncode
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 94: encoding.base32Encode
    .byte TY_STR,  1, 1, 0, 0, 0, 0, 0   # 95: encoding.urlEncode
    .byte TY_I64,  4, 2, 3, 2, 3, 0, 0   # 96: net.udpSendToBytes6(fd, buf, len, peer)
SEC_TEXT

# bits.* custom type checker: accepts any integer width for the value/count,
# returns i64 for counts, bool for isPow2, and the argument type for
# rotl/rotr/bswap/bitReverse.
.Lsbx_bits_ext:
    call .Lsbf_check_alloc
    mov ecx, 1
    cmp ebx, BUILTIN_BITS_ROTL; je .Lsbxe_two
    cmp ebx, BUILTIN_BITS_ROTR; jne .Lsbxe_chk_arity
.Lsbxe_two:
    mov ecx, 2
.Lsbxe_chk_arity:
    cmp r13d, ecx; jne .Lse_arity_err_bi
    mov rdi, r14
    call sema_expr
    movzx eax, al
    mov r15d, eax
    cmp eax, TY_I64; je .Lsbxe_t0
    cmp eax, TY_I8;  jb .Lsbn_tyerr
    cmp eax, TY_I32; jbe .Lsbxe_t0
    cmp eax, TY_U8;  jb .Lsbn_tyerr
    cmp eax, TY_U64; ja .Lsbn_tyerr
.Lsbxe_t0:
    cmp r13d, 2; jne .Lsbxe_ret
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_expr
    movzx ecx, al
    cmp ecx, TY_I64; je .Lsbxe_ret
    cmp ecx, TY_I8;  jb .Lsbn_tyerr
    cmp ecx, TY_I32; jbe .Lsbxe_ret
    cmp ecx, TY_U8;  jb .Lsbn_tyerr
    cmp ecx, TY_U64; ja .Lsbn_tyerr
.Lsbxe_ret:
    mov eax, r15d
    cmp ebx, BUILTIN_BITS_POPCOUNT; je .Lsbxe_i64
    cmp ebx, BUILTIN_BITS_CLZ;     je .Lsbxe_i64
    cmp ebx, BUILTIN_BITS_CTZ;     je .Lsbxe_i64
    cmp ebx, BUILTIN_BITS_WIDTH;   je .Lsbxe_i64
    cmp ebx, BUILTIN_BITS_IS_POW2; je .Lsbxe_bool
    jmp .Lsbxe_set
.Lsbxe_i64:
    mov eax, TY_I64
    jmp .Lsbxe_set
.Lsbxe_bool:
    mov eax, TY_BOOL
.Lsbxe_set:
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
