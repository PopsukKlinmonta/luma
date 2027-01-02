# compiler/backend/x86_64/prod_ext/extras.s
# 100% Pure x86_64 Assembly: UUID generation/parsing, byte/bit helpers,
# calendar conversion and extra encodings. No libc, no relocations.
#
# All handlers receive the prod_ext ABI:
#   r12 = args_ptr (6 x {ptr_or_val, len})
#   r13 = arena allocator (rdi=size -> rax=ptr)
#   r14 = zeroed 4096-byte BSS block (bytes 0..2047 are TLS handles)
#   r15 = os_flag (0=Linux, 1=macOS, 2=FreeBSD)
# and return through .Lxpe_ret with rax = result.

# ============================================================================
# Realtime clock: xpe_realtime_ms() -> rax = milliseconds since Unix epoch
# ============================================================================
xpe_realtime_ms:
    sub rsp, 24
    cmp r15, 3
    jae .Lxrtm_fail
    test r15, r15
    jz .Lxrtm_linux
    # Darwin and FreeBSD: gettimeofday(tv, NULL) = syscall 116
    mov rdi, rsp
    xor esi, esi
    mov eax, 116
    cmp r15, 2
    je 1f
    or eax, 0x2000000
1:  syscall
    test rax, rax
    js .Lxrtm_fail
    mov r8, qword ptr [rsp]
    mov ecx, dword ptr [rsp + 8]
    imul r8, r8, 1000
    mov eax, ecx
    xor edx, edx
    mov r9d, 1000
    div r9d
    add rax, r8
    add rsp, 24
    ret
.Lxrtm_linux:
    # Linux: clock_gettime(CLOCK_REALTIME=0, &ts) = syscall 228
    xor edi, edi
    mov rsi, rsp
    mov eax, 228
    syscall
    test rax, rax
    js .Lxrtm_fail
    mov r8, qword ptr [rsp]
    mov rcx, qword ptr [rsp + 8]
    imul r8, r8, 1000
    mov rax, rcx
    xor edx, edx
    mov r9d, 1000000
    div r9
    add rax, r8
    add rsp, 24
    ret
.Lxrtm_fail:
    xor eax, eax
    add rsp, 24
    ret

# ============================================================================
# UUID helpers
# ============================================================================
# xpe_uuid_format(rdi=bytes16, rsi=dst37) -> rax=dst
xpe_uuid_format:
    mov rax, rsi
    lea r8, [rip + .Lxpe_hex_tbl]
    xor ecx, ecx
    xor edx, edx
1:  movzx r9d, byte ptr [rdi + rcx]
    mov r10d, r9d
    shr r10d, 4
    and r9d, 15
    mov r10b, byte ptr [r8 + r10]
    mov r9b, byte ptr [r8 + r9]
    mov byte ptr [rsi + rdx], r10b
    mov byte ptr [rsi + rdx + 1], r9b
    add edx, 2
    cmp ecx, 3; je 2f
    cmp ecx, 5; je 2f
    cmp ecx, 7; je 2f
    cmp ecx, 9; jne 3f
2:  mov byte ptr [rsi + rdx], '-'
    inc edx
3:  inc ecx
    cmp ecx, 16
    jb 1b
    mov byte ptr [rsi + rdx], 0
    mov rax, rsi
    ret

# xpe_uuid_parse(rdi=str, rsi=out16) -> eax=1 valid, 0 invalid
# Accepts exactly 36 characters with hyphens at 8,13,18,23 and hex elsewhere.
xpe_uuid_parse:
    test rdi, rdi
    jz .Lxup_bad
    xor ecx, ecx
1:  cmp byte ptr [rdi + rcx], 0
    je 2f
    inc ecx
    cmp ecx, 36
    ja .Lxup_bad
    jmp 1b
2:  cmp ecx, 36
    jne .Lxup_bad
    xor r8d, r8d                    # char index
    xor r9d, r9d                    # output byte index
    xor r10d, r10d                  # nibble accumulator
    xor r11d, r11d                  # nibble index
.Lxup_loop:
    cmp r8d, 36
    jae .Lxup_done
    cmp r8d, 8;  je .Lxup_hyph
    cmp r8d, 13; je .Lxup_hyph
    cmp r8d, 18; je .Lxup_hyph
    cmp r8d, 23; je .Lxup_hyph
    jmp .Lxup_nib
.Lxup_hyph:
    cmp byte ptr [rdi + r8], '-'
    jne .Lxup_bad
    inc r8d
    jmp .Lxup_loop
.Lxup_nib:
    movzx eax, byte ptr [rdi + r8]
    sub eax, '0'
    cmp eax, 9
    jbe .Lxup_have
    add eax, '0'
    or eax, 0x20
    sub eax, 'a'
    cmp eax, 5
    ja .Lxup_bad
    add eax, 10
.Lxup_have:
    test r11d, 1
    jnz .Lxup_low
    shl eax, 4
    mov r10d, eax
    jmp .Lxup_next
.Lxup_low:
    or r10d, eax
    mov byte ptr [rsi + r9], r10b
    inc r9d
.Lxup_next:
    inc r11d
    inc r8d
    jmp .Lxup_loop
.Lxup_done:
    cmp r9d, 16
    sete al
    movzx eax, al
    ret
.Lxup_bad:
    xor eax, eax
    ret

# xpe_uuid_empty() -> rax = allocated ""
xpe_uuid_empty:
    mov edi, 1
    call r13
    test rax, rax
    jz 1f
    mov byte ptr [rax], 0
1:  ret

# ============================================================================
# Op 47: uuid.v4() -> str
# ============================================================================
.Lxpe_op_uuid_v4:
    sub rsp, 32
    mov rdi, rsp
    mov esi, 16
    call xpe_getrandom
    mov al, byte ptr [rsp + 6]
    and al, 0x0F
    or al, 0x40
    mov byte ptr [rsp + 6], al
    mov al, byte ptr [rsp + 8]
    and al, 0x3F
    or al, 0x80
    mov byte ptr [rsp + 8], al
    mov edi, 37
    call r13
    test rax, rax
    jz .Lxpe_ret_neg1
    mov rsi, rax
    mov rdi, rsp
    call xpe_uuid_format
    add rsp, 32
    jmp .Lxpe_ret

# ============================================================================
# Op 48: uuid.v7() -> str (48-bit Unix ms + monotonic 12-bit sequence + random)
# ============================================================================
.Lxpe_op_uuid_v7:
    sub rsp, 32
    call xpe_realtime_ms
    mov rcx, qword ptr [r14 + 2560]
    mov rdx, qword ptr [r14 + 2568]
    cmp rax, rcx
    ja .Lxuv7_new
    mov rax, rcx
    inc rdx
    cmp rdx, 4096
    jb .Lxuv7_state
    xor edx, edx
    inc rax
    jmp .Lxuv7_state
.Lxuv7_new:
    xor edx, edx
.Lxuv7_state:
    mov qword ptr [r14 + 2560], rax
    mov qword ptr [r14 + 2568], rdx
    mov rbx, rdx
    mov r8, rax
    mov rcx, r8; shr rcx, 40; mov byte ptr [rsp + 0], cl
    mov rcx, r8; shr rcx, 32; mov byte ptr [rsp + 1], cl
    mov rcx, r8; shr rcx, 24; mov byte ptr [rsp + 2], cl
    mov rcx, r8; shr rcx, 16; mov byte ptr [rsp + 3], cl
    mov rcx, r8; shr rcx, 8;  mov byte ptr [rsp + 4], cl
    mov byte ptr [rsp + 5], r8b
    mov rcx, rbx; shr rcx, 8; and ecx, 15; or ecx, 0x70
    mov byte ptr [rsp + 6], cl
    mov byte ptr [rsp + 7], bl
    lea rdi, [rsp + 8]
    mov esi, 8
    call xpe_getrandom
    mov al, byte ptr [rsp + 8]
    and al, 0x3F
    or al, 0x80
    mov byte ptr [rsp + 8], al
    mov edi, 37
    call r13
    test rax, rax
    jz .Lxpe_ret_neg1
    mov rsi, rax
    mov rdi, rsp
    call xpe_uuid_format
    add rsp, 32
    jmp .Lxpe_ret

# ============================================================================
# Op 49: uuid.nil() -> str
# ============================================================================
.Lxpe_op_uuid_nil:
    sub rsp, 32
    mov qword ptr [rsp], 0
    mov qword ptr [rsp + 8], 0
    mov edi, 37
    call r13
    test rax, rax
    jz .Lxpe_ret_neg1
    mov rsi, rax
    mov rdi, rsp
    call xpe_uuid_format
    add rsp, 32
    jmp .Lxpe_ret

# ============================================================================
# Op 50: uuid.isValid(s) -> bool
# ============================================================================
.Lxpe_op_uuid_isvalid:
    sub rsp, 24
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_uuid_parse
    movzx eax, al
    add rsp, 24
    jmp .Lxpe_ret

# ============================================================================
# Op 51: uuid.version(s) -> i64 (1..8, or -1 when malformed)
# ============================================================================
.Lxpe_op_uuid_version:
    sub rsp, 24
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_uuid_parse
    test eax, eax
    jz 1f
    movzx eax, byte ptr [rsp + 6]
    shr eax, 4
    add rsp, 24
    jmp .Lxpe_ret
1:  mov rax, -1
    add rsp, 24
    jmp .Lxpe_ret

# ============================================================================
# Op 52: uuid.variant(s) -> i64 (0=NCS, 1=RFC 4122, 2=Microsoft, 3=future; -1 malformed)
# ============================================================================
.Lxpe_op_uuid_variant:
    sub rsp, 24
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_uuid_parse
    test eax, eax
    jz 9f
    movzx ecx, byte ptr [rsp + 8]
    test ecx, 0x80
    jz 1f
    mov eax, ecx
    and eax, 0xC0
    cmp eax, 0x80
    je 2f
    mov eax, ecx
    and eax, 0xE0
    cmp eax, 0xC0
    je 3f
    mov eax, 3
    add rsp, 24
    jmp .Lxpe_ret
1:  xor eax, eax
    add rsp, 24
    jmp .Lxpe_ret
2:  mov eax, 1
    add rsp, 24
    jmp .Lxpe_ret
3:  mov eax, 2
    add rsp, 24
    jmp .Lxpe_ret
9:  mov rax, -1
    add rsp, 24
    jmp .Lxpe_ret

# ============================================================================
# Op 53/54: uuid.v3(ns, name) [MD5] and uuid.v5(ns, name) [SHA-1]
# stack: [0..15]=namespace bytes, [24]=name len, [32]=msg ptr, [48..67]=digest
# ============================================================================
.Lxpe_op_uuid_v3:
    xor r8d, r8d
    jmp .Lxuv35_common
.Lxpe_op_uuid_v5:
    mov r8d, 1
.Lxuv35_common:
    sub rsp, 80
    mov qword ptr [rsp + 72], r8
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_uuid_parse
    test eax, eax
    jz .Lxuv35_bad
    mov rbx, qword ptr [r12 + 16]
    mov rdi, rbx
    call xpe_strlen
    mov qword ptr [rsp + 24], rax
    lea rdi, [rax + 17]
    call r13
    test rax, rax
    jz .Lxuv35_bad
    mov qword ptr [rsp + 32], rax
    mov rdi, rax
    mov rsi, rsp
    mov edx, 16
    call xpe_memcpy
    mov rdi, qword ptr [rsp + 32]
    add rdi, 16
    mov rsi, rbx
    mov rdx, qword ptr [rsp + 24]
    call xpe_memcpy
    cmp qword ptr [rsp + 72], 0
    je .Lxuv35_md5
    mov rdi, qword ptr [rsp + 32]
    mov rsi, qword ptr [rsp + 24]
    add rsi, 16
    lea rdx, [rsp + 48]
    call xpe_sha1_raw
    mov al, byte ptr [rsp + 48 + 6]
    and al, 0x0F
    or al, 0x50
    mov byte ptr [rsp + 48 + 6], al
    jmp .Lxuv35_patch
.Lxuv35_md5:
    mov rdi, qword ptr [rsp + 32]
    mov rsi, qword ptr [rsp + 24]
    add rsi, 16
    lea rdx, [rsp + 48]
    call xpe_md5_raw
    mov al, byte ptr [rsp + 48 + 6]
    and al, 0x0F
    or al, 0x30
    mov byte ptr [rsp + 48 + 6], al
.Lxuv35_patch:
    mov al, byte ptr [rsp + 48 + 8]
    and al, 0x3F
    or al, 0x80
    mov byte ptr [rsp + 48 + 8], al
    mov edi, 37
    call r13
    test rax, rax
    jz .Lxuv35_bad
    mov rsi, rax
    lea rdi, [rsp + 48]
    call xpe_uuid_format
    add rsp, 80
    jmp .Lxpe_ret
.Lxuv35_bad:
    add rsp, 80
    call xpe_uuid_empty
    jmp .Lxpe_ret

# ============================================================================
# Op 55: uuid.toBytes(s, out) -> i64 (16, -1 malformed, -2 output too short)
# ============================================================================
.Lxpe_op_uuid_tobytes:
    sub rsp, 24
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_uuid_parse
    test eax, eax
    jz .Lxuvtb_bad
    cmp qword ptr [r12 + 24], 16
    jb .Lxuvtb_small
    mov rdi, qword ptr [r12 + 16]
    mov rsi, rsp
    mov edx, 16
    call xpe_memcpy
    mov eax, 16
    add rsp, 24
    jmp .Lxpe_ret
.Lxuvtb_bad:
    mov rax, -1
    add rsp, 24
    jmp .Lxpe_ret
.Lxuvtb_small:
    mov rax, -2
    add rsp, 24
    jmp .Lxpe_ret

# ============================================================================
# Op 56: uuid.fromBytes(buf) -> str ("" when fewer than 16 bytes)
# ============================================================================
.Lxpe_op_uuid_frombytes:
    cmp qword ptr [r12 + 8], 16
    jae .Lxuvfb_ok
    call xpe_uuid_empty
    jmp .Lxpe_ret
.Lxuvfb_ok:
    sub rsp, 16
    mov edi, 37
    call r13
    test rax, rax
    jz .Lxuvfb_fail
    mov rsi, rax
    mov rdi, qword ptr [r12 + 0]
    call xpe_uuid_format
    add rsp, 16
    jmp .Lxpe_ret
.Lxuvfb_fail:
    add rsp, 16
    jmp .Lxpe_ret_neg1

# ============================================================================
# Op 61/62: crypto.hmacSha1(key, data) / crypto.hmacMd5(key, data) -> hex
# ============================================================================
.Lxpe_op_hmac_sha1:
    sub rsp, 32
    mov rdi, qword ptr [r12 + 0]; call xpe_strlen; mov rbx, rax
    mov rdi, qword ptr [r12 + 16]; call xpe_strlen
    mov rdi, qword ptr [r12 + 0]; mov rsi, rbx
    mov rdx, qword ptr [r12 + 16]; mov rcx, rax
    mov r8, rsp; call xpe_hmac_sha1_raw
    mov rdi, rsp; mov esi, 20; call xpe_bytes_to_hex
    add rsp, 32
    jmp .Lxpe_ret

.Lxpe_op_hmac_md5:
    sub rsp, 32
    mov rdi, qword ptr [r12 + 0]; call xpe_strlen; mov rbx, rax
    mov rdi, qword ptr [r12 + 16]; call xpe_strlen
    mov rdi, qword ptr [r12 + 0]; mov rsi, rbx
    mov rdx, qword ptr [r12 + 16]; mov rcx, rax
    mov r8, rsp; call xpe_hmac_md5_raw
    mov rdi, rsp; mov esi, 16; call xpe_bytes_to_hex
    add rsp, 32
    jmp .Lxpe_ret

# ============================================================================
# Op 60: crypto.pbkdf2Sha256(password, salt, iterations, dkLen) -> hex
# Returns "" when iterations < 1, dkLen < 1, dkLen > 256 or allocation fails.
# stack: [0..31]=U, [32..63]=T, [64]=pw, [72]=pwlen, [80]=salt, [88]=saltlen,
#        [96]=iters, [104]=dkLen, [112]=msg, [120]=out, [128]=produced,
#        [136]=block, [144]=j, [160..191]=U2
# ============================================================================
.Lxpe_op_pbkdf2:
    mov rax, qword ptr [r12 + 32]
    test rax, rax
    jle .Lxpb_bad0
    mov rcx, qword ptr [r12 + 48]
    test rcx, rcx
    jle .Lxpb_bad0
    cmp rcx, 256
    ja .Lxpb_bad0
    sub rsp, 224
    mov rax, qword ptr [r12 + 0]
    mov qword ptr [rsp + 64], rax
    mov rdi, rax; call xpe_strlen
    mov qword ptr [rsp + 72], rax
    mov rax, qword ptr [r12 + 16]
    mov qword ptr [rsp + 80], rax
    mov rdi, rax; call xpe_strlen
    mov qword ptr [rsp + 88], rax
    mov rax, qword ptr [r12 + 32]
    mov qword ptr [rsp + 96], rax
    mov rax, qword ptr [r12 + 48]
    mov qword ptr [rsp + 104], rax
    mov rdi, qword ptr [rsp + 88]
    add rdi, 5
    call r13
    test rax, rax
    jz .Lxpb_bad
    mov qword ptr [rsp + 112], rax
    mov rdi, rax
    mov rsi, qword ptr [rsp + 80]
    mov rdx, qword ptr [rsp + 88]
    call xpe_memcpy
    mov rdi, qword ptr [rsp + 104]
    inc rdi
    call r13
    test rax, rax
    jz .Lxpb_bad
    mov qword ptr [rsp + 120], rax
    mov qword ptr [rsp + 128], 0
    mov qword ptr [rsp + 136], 1
.Lxpb_block:
    mov rax, qword ptr [rsp + 128]
    cmp rax, qword ptr [rsp + 104]
    jae .Lxpb_done
    mov rdi, qword ptr [rsp + 112]
    add rdi, qword ptr [rsp + 88]
    mov eax, dword ptr [rsp + 136]
    bswap eax
    mov dword ptr [rdi], eax
    mov rdi, qword ptr [rsp + 64]
    mov rsi, qword ptr [rsp + 72]
    mov rdx, qword ptr [rsp + 112]
    mov rcx, qword ptr [rsp + 88]
    add rcx, 4
    lea r8, [rsp]
    call xpe_hmac_sha256_raw
    lea rdi, [rsp + 32]
    lea rsi, [rsp]
    mov edx, 32
    call xpe_memcpy
    mov qword ptr [rsp + 144], 1
.Lxpb_inner:
    mov rax, qword ptr [rsp + 144]
    cmp rax, qword ptr [rsp + 96]
    jae .Lxpb_xor_done
    mov rdi, qword ptr [rsp + 64]
    mov rsi, qword ptr [rsp + 72]
    lea rdx, [rsp]
    mov ecx, 32
    lea r8, [rsp + 160]
    call xpe_hmac_sha256_raw
    mov rax, qword ptr [rsp + 160]; xor qword ptr [rsp + 32], rax; mov qword ptr [rsp + 0], rax
    mov rax, qword ptr [rsp + 168]; xor qword ptr [rsp + 40], rax; mov qword ptr [rsp + 8], rax
    mov rax, qword ptr [rsp + 176]; xor qword ptr [rsp + 48], rax; mov qword ptr [rsp + 16], rax
    mov rax, qword ptr [rsp + 184]; xor qword ptr [rsp + 56], rax; mov qword ptr [rsp + 24], rax
    inc qword ptr [rsp + 144]
    jmp .Lxpb_inner
.Lxpb_xor_done:
    mov rax, qword ptr [rsp + 104]
    sub rax, qword ptr [rsp + 128]
    cmp rax, 32
    jbe 1f
    mov eax, 32
1:  mov rdi, qword ptr [rsp + 120]
    add rdi, qword ptr [rsp + 128]
    lea rsi, [rsp + 32]
    mov rdx, rax
    push rax
    call xpe_memcpy
    pop rax
    add qword ptr [rsp + 128], rax
    inc qword ptr [rsp + 136]
    jmp .Lxpb_block
.Lxpb_done:
    mov rdi, qword ptr [rsp + 120]
    mov rsi, qword ptr [rsp + 104]
    call xpe_bytes_to_hex
    add rsp, 224
    jmp .Lxpe_ret
.Lxpb_bad:
    add rsp, 224
.Lxpb_bad0:
    call xpe_uuid_empty
    jmp .Lxpe_ret


# ============================================================================
# Ops 63..68: AES-CTR (keystream XOR) and AES-CBC with PKCS#7 padding.
# Keys: raw bytes (16 or 32). IV/counter: 16 bytes.
# ============================================================================
# xpe_ctr_add(rdi=ctr16, esi=n): add n (0..255) to a 128-bit big-endian counter
xpe_ctr_add:
    mov ecx, 15
1:  movzx eax, byte ptr [rdi + rcx]
    add eax, esi
    mov byte ptr [rdi + rcx], al
    shr eax, 8
    jz 9f
    mov esi, eax
    dec ecx
    jns 1b
9:  ret

# xpe_aes_ctr_apply(rdi=key, rsi=is256, rdx=iv16, rcx=in, r8=out, r9=len) -> rax=len
xpe_aes_ctr_apply:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 352
    # [0..239]=rk, [240..255]=ctr, [256..303]=c1..c3, [304..319]=keystream
    mov rbx, rdi
    mov r12, rsi
    mov qword ptr [rsp + 328], rdx
    mov r13, rcx
    mov r14, r8
    mov r15, r9
    mov qword ptr [rsp + 320], r9
    mov rdi, rbx; mov rsi, rsp; mov rdx, r12
    call xpe_aes_keyexp
    lea rdi, [rsp + 240]; mov rsi, qword ptr [rsp + 328]; mov edx, 16
    call xpe_memcpy
    mov eax, 10; mov ecx, 14; test r12, r12; cmovnz eax, ecx
    mov r12, rax
.Lctr4_loop:
    cmp r15, 64
    jb .Lctr1_loop
    movups xmm0, xmmword ptr [rsp + 240]
    movups xmmword ptr [rsp + 256], xmm0
    lea rdi, [rsp + 256]; mov esi, 1; call xpe_ctr_add
    movups xmm2, xmmword ptr [rsp + 256]
    movups xmmword ptr [rsp + 272], xmm2
    lea rdi, [rsp + 272]; mov esi, 1; call xpe_ctr_add
    movups xmm3, xmmword ptr [rsp + 272]
    movups xmmword ptr [rsp + 288], xmm3
    lea rdi, [rsp + 288]; mov esi, 1; call xpe_ctr_add
    lea rdi, [rsp + 240]; mov esi, 4; call xpe_ctr_add
    movups xmm1, xmmword ptr [rsp + 256]
    movups xmm2, xmmword ptr [rsp + 272]
    movups xmm3, xmmword ptr [rsp + 288]
    mov rdi, rsp; mov rsi, r12
    call xpe_aes_enc4
    movups xmm4, xmmword ptr [r13]
    pxor xmm0, xmm4
    movups xmmword ptr [r14], xmm0
    movups xmm4, xmmword ptr [r13 + 16]
    pxor xmm1, xmm4
    movups xmmword ptr [r14 + 16], xmm1
    movups xmm4, xmmword ptr [r13 + 32]
    pxor xmm2, xmm4
    movups xmmword ptr [r14 + 32], xmm2
    movups xmm4, xmmword ptr [r13 + 48]
    pxor xmm3, xmm4
    movups xmmword ptr [r14 + 48], xmm3
    add r13, 64; add r14, 64; sub r15, 64
    jmp .Lctr4_loop
.Lctr1_loop:
    test r15, r15
    jz .Lctr_done
    movups xmm0, xmmword ptr [rsp + 240]
    mov rdi, rsp; mov rsi, r12
    call xpe_aes_enc1
    movups xmmword ptr [rsp + 304], xmm0
    mov rdx, 16
    cmp r15, 16
    cmovb rdx, r15
    xor ecx, ecx
1:  mov al, byte ptr [r13 + rcx]
    xor al, byte ptr [rsp + 304 + rcx]
    mov byte ptr [r14 + rcx], al
    inc rcx
    cmp rcx, rdx
    jb 1b
    add r13, rdx; add r14, rdx; sub r15, rdx
    cmp rdx, 16
    jne .Lctr_done
    lea rdi, [rsp + 240]; mov esi, 1; call xpe_ctr_add
    jmp .Lctr1_loop
.Lctr_done:
    mov rax, qword ptr [rsp + 320]
    add rsp, 352
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret

# xpe_aes_cbc_apply(rdi=key, rsi=is256, rdx=iv16, rcx=in, r8=out, r9=inlen,
#                   [rbp+16]=outcap, [rbp+24]=is_dec) -> rax=outlen or -1
xpe_aes_cbc_apply:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 72
    # [0..15]=ivcopy, [16..31]=padblk, [32]=inlen, [40]=outcap, [48]=outlen, [56]=full
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    mov qword ptr [rsp + 32], r9
    mov rax, qword ptr [rbp + 16]
    mov qword ptr [rsp + 40], rax
    mov rax, qword ptr [rbp + 24]
    test rax, rax
    jnz .Lcbc_do_dec
    mov r8, qword ptr [rsp + 32]
    mov rax, r8; and rax, 15
    mov rdx, 16; sub rdx, rax
    lea r9, [r8 + rdx]
    cmp qword ptr [rsp + 40], r9
    jb .Lcbc_fail
    mov qword ptr [rsp + 48], r9
    mov r9, r8; and r9, -16
    mov qword ptr [rsp + 56], r9
    test r9, r9
    jz .Lcbc_pad
    lea rdi, [rsp]; mov rsi, r13; mov edx, 16; call xpe_memcpy
    push 0
    mov rdi, rbx; mov rsi, r12; lea rdx, [rsp + 8]; mov rcx, r14; mov r8, r15
    mov r9, qword ptr [rsp + 64]
    call xpe_aes_cbc
    add rsp, 8
.Lcbc_pad:
    mov r8, qword ptr [rsp + 32]
    mov r9, qword ptr [rsp + 56]
    mov rcx, r8; sub rcx, r9
    mov rdx, 16; sub rdx, rcx
    mov al, dl
    lea rdi, [rsp + 16]
    mov ecx, 16
    rep stosb
    lea rdi, [rsp + 16]
    lea rsi, [r14 + r9]
    mov rdx, r8; sub rdx, r9
    call xpe_memcpy
    cmp qword ptr [rsp + 56], 0
    je .Lcbc_pad_iv0
    mov rsi, r15; add rsi, qword ptr [rsp + 56]; sub rsi, 16
    lea rdi, [rsp]; mov edx, 16; call xpe_memcpy
    jmp .Lcbc_pad_enc
.Lcbc_pad_iv0:
    lea rdi, [rsp]; mov rsi, r13; mov edx, 16; call xpe_memcpy
.Lcbc_pad_enc:
    push 0
    mov rdi, rbx; mov rsi, r12; lea rdx, [rsp + 8]; lea rcx, [rsp + 24]
    mov r8, r15; add r8, qword ptr [rsp + 64]
    mov r9d, 16
    call xpe_aes_cbc
    add rsp, 8
    mov rax, qword ptr [rsp + 48]
    jmp .Lcbc_ret
.Lcbc_do_dec:
    mov r8, qword ptr [rsp + 32]
    cmp r8, 16
    jb .Lcbc_fail
    test r8, 15
    jnz .Lcbc_fail
    cmp qword ptr [rsp + 40], r8
    jb .Lcbc_fail
    lea rdi, [rsp]; mov rsi, r13; mov edx, 16; call xpe_memcpy
    push 1
    mov rdi, rbx; mov rsi, r12; lea rdx, [rsp + 8]; mov rcx, r14; mov r8, r15
    mov r9, qword ptr [rsp + 32 + 8]
    call xpe_aes_cbc
    add rsp, 8
    mov r8, qword ptr [rsp + 32]
    movzx eax, byte ptr [r15 + r8 - 1]
    cmp eax, 1
    jb .Lcbc_fail
    cmp eax, 16
    ja .Lcbc_fail
    xor ecx, ecx
.Lcbc_padv:
    cmp rcx, rax
    jae .Lcbc_padok
    mov rdx, r8; sub rdx, rax; add rdx, rcx
    cmp byte ptr [r15 + rdx], al
    jne .Lcbc_fail
    inc rcx
    jmp .Lcbc_padv
.Lcbc_padok:
    sub r8, rax
    mov rax, r8
    jmp .Lcbc_ret
.Lcbc_fail:
    mov rax, -1
.Lcbc_ret:
    add rsp, 72
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret

# ---- Op handlers ----
.Lxpe_op_aes128_ctr_xor:
    xor r8d, r8d
    jmp .Lxpe_aes_ctr_common
.Lxpe_op_aes256_ctr_xor:
    mov r8d, 1
.Lxpe_aes_ctr_common:
    mov eax, 16
    test r8d, r8d
    jz 1f
    mov eax, 32
1:  cmp qword ptr [r12 + 8], rax
    jne .Lxpe_ret_neg1
    cmp qword ptr [r12 + 24], 16
    jne .Lxpe_ret_neg1
    mov r9, qword ptr [r12 + 48]
    test r9, r9
    js .Lxpe_ret_neg1
    cmp r9, qword ptr [r12 + 40]
    ja .Lxpe_ret_neg1
    cmp qword ptr [r12 + 72], r9
    jb .Lxpe_ret_neg1
    mov rsi, r8
    mov rdi, qword ptr [r12 + 0]
    mov rdx, qword ptr [r12 + 16]
    mov rcx, qword ptr [r12 + 32]
    mov r8,  qword ptr [r12 + 64]
    call xpe_aes_ctr_apply
    jmp .Lxpe_ret

.Lxpe_op_aes128_cbc_enc:
    xor r8d, r8d; xor r9d, r9d
    jmp .Lxpe_aes_cbc_common
.Lxpe_op_aes128_cbc_dec:
    xor r8d, r8d; mov r9d, 1
    jmp .Lxpe_aes_cbc_common
.Lxpe_op_aes256_cbc_enc:
    mov r8d, 1; xor r9d, r9d
    jmp .Lxpe_aes_cbc_common
.Lxpe_op_aes256_cbc_dec:
    mov r8d, 1; mov r9d, 1
.Lxpe_aes_cbc_common:
    mov eax, 16
    test r8d, r8d
    jz 1f
    mov eax, 32
1:  cmp qword ptr [r12 + 8], rax
    jne .Lxpe_ret_neg1
    cmp qword ptr [r12 + 24], 16
    jne .Lxpe_ret_neg1
    mov r10, r9
    mov r9, qword ptr [r12 + 48]
    test r9, r9
    js .Lxpe_ret_neg1
    cmp r9, qword ptr [r12 + 40]
    ja .Lxpe_ret_neg1
    push r10
    push qword ptr [r12 + 72]
    mov rdi, qword ptr [r12 + 0]
    mov rsi, r8
    mov rdx, qword ptr [r12 + 16]
    mov rcx, qword ptr [r12 + 32]
    mov r8,  qword ptr [r12 + 64]
    call xpe_aes_cbc_apply
    add rsp, 16
    jmp .Lxpe_ret

# ============================================================================
# Ops 69..73: bytes.copy / fill / compare / equal / findByte
# ============================================================================
# Luma buffers are either the same or apart, so copying forwards is always right.
.Lxpe_op_bytes_copy:
    mov rdx, qword ptr [r12 + 32]
    test rdx, rdx
    js .Lxpe_ret_neg1
    cmp rdx, qword ptr [r12 + 8]
    ja .Lxpe_ret_neg1
    cmp rdx, qword ptr [r12 + 24]
    ja .Lxpe_ret_neg1
    mov rdi, qword ptr [r12 + 0]
    mov rsi, qword ptr [r12 + 16]
    mov rcx, rdx
    cmp rdx, 2048
    jae 3f
    sub rcx, 32
    jb 2f
1:  movups xmm0, xmmword ptr [rsi]
    movups xmm1, xmmword ptr [rsi + 16]
    movups xmmword ptr [rdi], xmm0
    movups xmmword ptr [rdi + 16], xmm1
    add rsi, 32
    add rdi, 32
    sub rcx, 32
    jae 1b
2:  add rcx, 32
3:  rep movsb
    mov rax, rdx
    jmp .Lxpe_ret

.Lxpe_op_bytes_fill:
    mov rbx, qword ptr [r12 + 32]
    test rbx, rbx
    js .Lxpe_ret_neg1
    cmp rbx, qword ptr [r12 + 8]
    ja .Lxpe_ret_neg1
    mov rcx, rbx
    mov rdi, qword ptr [r12 + 0]
    mov eax, dword ptr [r12 + 16]
    rep stosb
    mov rax, rbx
    jmp .Lxpe_ret

.Lxpe_op_bytes_compare:
    mov r8, qword ptr [r12 + 8]     # alen
    mov r9, qword ptr [r12 + 24]    # blen
    mov r10, qword ptr [r12 + 0]
    mov r11, qword ptr [r12 + 16]
    mov rcx, r8
    cmp rcx, r9
    cmova rcx, r9
    xor edx, edx
1:  lea rsi, [rdx + 16]
    cmp rsi, rcx
    ja 2f
    movups xmm0, xmmword ptr [r10 + rdx]
    movups xmm1, xmmword ptr [r11 + rdx]
    pcmpeqb xmm0, xmm1
    pmovmskb eax, xmm0
    xor eax, 0xFFFF
    jnz 3f
    mov rdx, rsi
    jmp 1b
3:  bsf eax, eax
    add rdx, rax
2:  cmp rdx, rcx
    jae 5f
    movzx eax, byte ptr [r10 + rdx]
    cmp al, byte ptr [r11 + rdx]
    jne 6f
    inc rdx
    jmp 2b
5:  cmp r8, r9
6:  seta al
    setb cl
    sub al, cl
    movsx rax, al
    jmp .Lxpe_ret

# Reads both inputs to the end, so the time depends only on their length.
.Lxpe_op_bytes_equal:
    mov rdx, qword ptr [r12 + 8]
    cmp rdx, qword ptr [r12 + 24]
    jne 9f
    mov rdi, qword ptr [r12 + 0]
    mov rsi, qword ptr [r12 + 16]
    pxor xmm4, xmm4
    xor ecx, ecx
1:  sub rdx, 32
    jb 2f
    movups xmm0, xmmword ptr [rdi]
    movups xmm1, xmmword ptr [rdi + 16]
    movups xmm2, xmmword ptr [rsi]
    movups xmm3, xmmword ptr [rsi + 16]
    add rdi, 32
    add rsi, 32
    pxor xmm0, xmm2
    pxor xmm1, xmm3
    por xmm4, xmm0
    por xmm4, xmm1
    jmp 1b
2:  add rdx, 32
    jz 4f
3:  movzx eax, byte ptr [rdi]
    xor al, byte ptr [rsi]
    or cl, al
    inc rdi
    inc rsi
    dec rdx
    jnz 3b
4:  pxor xmm0, xmm0
    pcmpeqb xmm0, xmm4
    pmovmskb eax, xmm0
    xor eax, 0xFFFF
    or eax, ecx
    sete al
    movzx eax, al
    jmp .Lxpe_ret
9:  xor eax, eax
    jmp .Lxpe_ret

.Lxpe_op_bytes_findbyte:
    mov r8, qword ptr [r12 + 8]     # len
    mov rcx, qword ptr [r12 + 32]   # start
    xor eax, eax
    test rcx, rcx
    cmovs rcx, rax
    mov r10, qword ptr [r12 + 0]
    movzx r11d, byte ptr [r12 + 16]
    movd xmm4, r11d
    punpcklbw xmm4, xmm4
    pshuflw xmm4, xmm4, 0
    pshufd xmm4, xmm4, 0
1:  lea rdx, [rcx + 32]
    cmp rdx, r8
    ja 2f
    movups xmm0, xmmword ptr [r10 + rcx]
    movups xmm1, xmmword ptr [r10 + rcx + 16]
    pcmpeqb xmm0, xmm4
    pcmpeqb xmm1, xmm4
    pmovmskb eax, xmm0
    pmovmskb edx, xmm1
    shl edx, 16
    or eax, edx
    jnz 3f
    add rcx, 32
    jmp 1b
3:  bsf eax, eax
    add rax, rcx
    jmp .Lxpe_ret
2:  cmp rcx, r8
    jae 9f
    movzx eax, byte ptr [r10 + rcx]
    cmp eax, r11d
    je 4f
    inc rcx
    jmp 2b
9:  mov rax, -1
    jmp .Lxpe_ret
4:  mov rax, rcx
    jmp .Lxpe_ret

# ============================================================================
# Ops 74..82: bits.*  ProdArgs = { value(0), width(8), count(16) }
# The width is supplied by the compiler from the static integer type.
# ============================================================================
.Lxpe_op_bits_popcount:  mov eax, 0; jmp .Lxpe_bits_impl
.Lxpe_op_bits_clz:       mov eax, 1; jmp .Lxpe_bits_impl
.Lxpe_op_bits_ctz:       mov eax, 2; jmp .Lxpe_bits_impl
.Lxpe_op_bits_width:     mov eax, 3; jmp .Lxpe_bits_impl
.Lxpe_op_bits_rotl:      mov eax, 4; jmp .Lxpe_bits_impl
.Lxpe_op_bits_rotr:      mov eax, 5; jmp .Lxpe_bits_impl
.Lxpe_op_bits_bswap:     mov eax, 6; jmp .Lxpe_bits_impl
.Lxpe_op_bits_bitreverse:mov eax, 7; jmp .Lxpe_bits_impl
.Lxpe_op_bits_is_pow2:   mov eax, 8
.Lxpe_bits_impl:
    mov r11d, eax
    mov r8, qword ptr [r12 + 0]     # value
    mov r9, qword ptr [r12 + 8]     # width
    mov r10, qword ptr [r12 + 16]   # count
    mov rdi, -1
    cmp r9, 64
    je 1f
    mov ecx, r9d
    mov rdi, 1
    shl rdi, cl
    dec rdi
1:  and r8, rdi                     # value masked to declared width
    cmp r11d, 0; je .Lxb_pop
    cmp r11d, 1; je .Lxb_clz
    cmp r11d, 2; je .Lxb_ctz
    cmp r11d, 3; je .Lxb_width
    cmp r11d, 4; je .Lxb_rotl
    cmp r11d, 5; je .Lxb_rotr
    cmp r11d, 6; je .Lxb_bswap
    cmp r11d, 7; je .Lxb_bitrev
    test r8, r8
    jz .Lxb_zero
    lea rax, [r8 - 1]
    test r8, rax
    setz al
    movzx eax, al
    jmp .Lxpe_ret
.Lxb_pop:
    mov rax, r8
    mov rcx, 0x5555555555555555
    mov rsi, rax
    shr rsi, 1
    and rsi, rcx
    sub rax, rsi
    mov rcx, 0x3333333333333333
    mov rsi, rax
    shr rsi, 2
    and rsi, rcx
    and rax, rcx
    add rax, rsi
    mov rsi, rax
    shr rsi, 4
    add rax, rsi
    mov rcx, 0x0F0F0F0F0F0F0F0F
    and rax, rcx
    mov rcx, 0x0101010101010101
    imul rax, rcx
    shr rax, 56
    jmp .Lxpe_ret
.Lxb_clz:
    test r8, r8
    jz .Lxb_zero_w
    bsr rcx, r8
    mov rax, r9
    dec rax
    sub rax, rcx
    jmp .Lxpe_ret
.Lxb_zero_w:
    mov rax, r9
    jmp .Lxpe_ret
.Lxb_zero:
    xor eax, eax
    jmp .Lxpe_ret
.Lxb_ctz:
    test r8, r8
    jz .Lxb_zero_w
    bsf rax, r8
    jmp .Lxpe_ret
.Lxb_width:
    test r8, r8
    jz .Lxb_zero
    bsr rax, r8
    inc rax
    jmp .Lxpe_ret
.Lxb_rotl:
    mov rax, r10
    cqo
    mov rcx, r9
    idiv rcx
    test rdx, rdx
    jns 1f
    add rdx, r9
1:  mov rcx, rdx
    test rcx, rcx
    jz .Lxb_ret_v
    mov rax, r8
    shl rax, cl
    mov rbx, r9
    sub rbx, rcx
    mov rcx, rbx
    mov rbx, r8
    shr rbx, cl
    or rax, rbx
    and rax, rdi
    jmp .Lxpe_ret
.Lxb_rotr:
    mov rax, r10
    cqo
    mov rcx, r9
    idiv rcx
    test rdx, rdx
    jns 1f
    add rdx, r9
1:  mov rcx, rdx
    test rcx, rcx
    jz .Lxb_ret_v
    mov rax, r8
    shr rax, cl
    mov rbx, r9
    sub rbx, rcx
    mov rcx, rbx
    mov rbx, r8
    shl rbx, cl
    or rax, rbx
    and rax, rdi
    jmp .Lxpe_ret
.Lxb_ret_v:
    mov rax, r8
    jmp .Lxpe_ret
.Lxb_bswap:
    cmp r9, 8
    je .Lxb_ret_v
    cmp r9, 16
    je .Lxb_bs16
    cmp r9, 32
    je .Lxb_bs32
    mov rax, r8
    bswap rax
    jmp .Lxpe_ret
.Lxb_bs16:
    mov rax, r8
    rol ax, 8
    movzx eax, ax
    jmp .Lxpe_ret
.Lxb_bs32:
    mov eax, r8d
    bswap eax
    jmp .Lxpe_ret
.Lxb_bitrev:
    mov rax, r8
    mov rcx, 0x5555555555555555
    mov rbx, rax; shr rbx, 1; and rbx, rcx; and rax, rcx; shl rax, 1; or rax, rbx
    mov rcx, 0x3333333333333333
    mov rbx, rax; shr rbx, 2; and rbx, rcx; and rax, rcx; shl rax, 2; or rax, rbx
    mov rcx, 0x0F0F0F0F0F0F0F0F
    mov rbx, rax; shr rbx, 4; and rbx, rcx; and rax, rcx; shl rax, 4; or rax, rbx
    bswap rax
    mov rcx, 64
    sub rcx, r9
    shr rax, cl
    jmp .Lxpe_ret

# ============================================================================
# Ops 83..92: time.* calendar helpers (UTC, proleptic Gregorian)
# ============================================================================
# xpe_days_from_civil(rdi=y, rsi=m, rdx=d) -> rax = days since 1970-01-01
xpe_days_from_civil:
    mov r8, rdi
    mov r9, rsi
    mov r10, rdx
    cmp r9, 2
    jg 1f
    dec r8
1:  mov rax, r8
    test rax, rax
    jns 2f
    sub rax, 399
2:  cqo
    mov rcx, 400
    idiv rcx
    mov r11, rax
    imul rcx, rax, 400
    mov rdi, r8
    sub rdi, rcx
    mov rax, r9
    cmp rax, 2
    jle 3f
    sub rax, 3
    jmp 4f
3:  add rax, 9
4:  imul rax, rax, 153
    add rax, 2
    cqo
    mov rcx, 5
    idiv rcx
    add rax, r10
    dec rax
    mov rsi, rax
    mov rax, rdi
    imul rax, rax, 365
    mov rcx, rdi
    shr rcx, 2
    add rax, rcx
    mov r8, rax
    mov rax, rdi
    xor edx, edx
    mov ecx, 100
    div rcx
    mov rdx, r8
    sub rdx, rax
    add rdx, rsi
    imul rax, r11, 146097
    add rax, rdx
    sub rax, 719468
    ret

# xpe_civil_from_days(rdi=days, rsi=out[4]{y,m,d,doy})
xpe_civil_from_days:
    mov r8, rdi
    add r8, 719468
    mov rax, r8
    test rax, rax
    jns 1f
    sub rax, 146096
1:  cqo
    mov rcx, 146097
    idiv rcx
    mov r9, rax
    imul rcx, rax, 146097
    mov r10, r8
    sub r10, rcx
    mov rax, r10
    xor edx, edx
    mov ecx, 1460
    div rcx
    mov r11, r10
    sub r11, rax
    mov rax, r10
    xor edx, edx
    mov ecx, 36524
    div rcx
    add r11, rax
    mov rax, r10
    xor edx, edx
    mov ecx, 146096
    div rcx
    sub r11, rax
    mov rax, r11
    xor edx, edx
    mov ecx, 365
    div rcx
    mov r11, rax
    imul rax, r9, 400
    add rax, r11
    mov rdi, rax
    imul rcx, r11, 365
    mov rdx, r11
    shr rdx, 2
    add rcx, rdx
    mov rax, r11
    xor edx, edx
    mov r8d, 100
    div r8
    sub rcx, rax
    mov r8, r10
    sub r8, rcx
    mov qword ptr [rsi + 24], r8
    mov rax, r8
    imul rax, rax, 5
    add rax, 2
    xor edx, edx
    mov ecx, 153
    div rcx
    mov r9, rax
    imul rax, r9, 153
    add rax, 2
    xor edx, edx
    mov ecx, 5
    div rcx
    mov r10, r8
    sub r10, rax
    inc r10
    mov r11, r9
    cmp r11, 10
    jl 2f
    sub r11, 9
    jmp 3f
2:  add r11, 3
3:  cmp r11, 2
    jg 4f
    inc rdi
4:  mov qword ptr [rsi + 0], rdi
    mov qword ptr [rsi + 8], r11
    mov qword ptr [rsi + 16], r10
    ret

# xpe_time_parts(rdi=unixSec, rsi=out[8]{y,m,d,h,min,s,wday,yday})
xpe_time_parts:
    push rbx
    sub rsp, 72
    mov qword ptr [rsp + 48], rsi
    mov rax, rdi
    cqo
    mov rcx, 86400
    idiv rcx
    test rdx, rdx
    jns 1f
    dec rax
    add rdx, rcx
1:  mov qword ptr [rsp + 32], rax
    mov qword ptr [rsp + 40], rdx
    mov rdi, rax
    mov rsi, rsp
    call xpe_civil_from_days
    mov rbx, qword ptr [rsp + 48]
    mov rax, qword ptr [rsp + 0];  mov [rbx + 0], rax
    mov rax, qword ptr [rsp + 8];  mov [rbx + 8], rax
    mov rax, qword ptr [rsp + 16]; mov [rbx + 16], rax
    mov rdi, qword ptr [rsp + 0]
    mov esi, 1
    mov edx, 1
    call xpe_days_from_civil
    mov rcx, qword ptr [rsp + 32]
    sub rcx, rax
    mov [rbx + 56], rcx
    mov rax, qword ptr [rsp + 40]
    xor edx, edx
    mov ecx, 3600
    div rcx
    mov [rbx + 24], rax
    mov rax, rdx
    xor edx, edx
    mov ecx, 60
    div rcx
    mov [rbx + 32], rax
    mov [rbx + 40], rdx
    mov rax, qword ptr [rsp + 32]
    add rax, 4
    cqo
    mov ecx, 7
    idiv rcx
    test rdx, rdx
    jns 2f
    add rdx, 7
2:  mov [rbx + 48], rdx
    add rsp, 72
    pop rbx
    ret

.Lxpe_op_time_year:
    sub rsp, 80
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_time_parts
    mov rax, qword ptr [rsp + 0]
    add rsp, 80
    jmp .Lxpe_ret
.Lxpe_op_time_month:
    sub rsp, 80
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_time_parts
    mov rax, qword ptr [rsp + 8]
    add rsp, 80
    jmp .Lxpe_ret
.Lxpe_op_time_day:
    sub rsp, 80
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_time_parts
    mov rax, qword ptr [rsp + 16]
    add rsp, 80
    jmp .Lxpe_ret
.Lxpe_op_time_hour:
    sub rsp, 80
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_time_parts
    mov rax, qword ptr [rsp + 24]
    add rsp, 80
    jmp .Lxpe_ret
.Lxpe_op_time_minute:
    sub rsp, 80
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_time_parts
    mov rax, qword ptr [rsp + 32]
    add rsp, 80
    jmp .Lxpe_ret
.Lxpe_op_time_second:
    sub rsp, 80
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_time_parts
    mov rax, qword ptr [rsp + 40]
    add rsp, 80
    jmp .Lxpe_ret
.Lxpe_op_time_weekday:
    sub rsp, 80
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_time_parts
    mov rax, qword ptr [rsp + 48]
    add rsp, 80
    jmp .Lxpe_ret
.Lxpe_op_time_yearday:
    sub rsp, 80
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_time_parts
    mov rax, qword ptr [rsp + 56]
    add rsp, 80
    jmp .Lxpe_ret
.Lxpe_op_time_days_from_civil:
    mov rdi, qword ptr [r12 + 0]
    mov rsi, qword ptr [r12 + 16]
    mov rdx, qword ptr [r12 + 32]
    call xpe_days_from_civil
    jmp .Lxpe_ret

.Lxpe_op_time_iso8601:
    sub rsp, 80
    mov rdi, qword ptr [r12 + 0]
    mov rsi, rsp
    call xpe_time_parts
    mov rax, qword ptr [rsp + 0]
    test rax, rax
    js .Lxiso_bad
    cmp rax, 9999
    jg .Lxiso_bad
    mov edi, 21
    call r13
    test rax, rax
    jz .Lxiso_fail
    mov r10, rax
    # year 4 digits
    mov rax, qword ptr [rsp + 0]
    xor edx, edx
    mov ecx, 1000
    div rcx
    add al, '0'
    mov byte ptr [r10 + 0], al
    mov rax, rdx
    xor edx, edx
    mov ecx, 100
    div rcx
    add al, '0'
    mov byte ptr [r10 + 1], al
    mov rax, rdx
    xor edx, edx
    mov ecx, 10
    div rcx
    add al, '0'
    mov byte ptr [r10 + 2], al
    add dl, '0'
    mov byte ptr [r10 + 3], dl
    mov byte ptr [r10 + 4], '-'
    mov rax, qword ptr [rsp + 8]
    xor edx, edx
    mov ecx, 10
    div rcx
    add al, '0'
    mov byte ptr [r10 + 5], al
    add dl, '0'
    mov byte ptr [r10 + 6], dl
    mov byte ptr [r10 + 7], '-'
    mov rax, qword ptr [rsp + 16]
    xor edx, edx
    mov ecx, 10
    div rcx
    add al, '0'
    mov byte ptr [r10 + 8], al
    add dl, '0'
    mov byte ptr [r10 + 9], dl
    mov byte ptr [r10 + 10], 'T'
    mov rax, qword ptr [rsp + 24]
    xor edx, edx
    mov ecx, 10
    div rcx
    add al, '0'
    mov byte ptr [r10 + 11], al
    add dl, '0'
    mov byte ptr [r10 + 12], dl
    mov byte ptr [r10 + 13], ':'
    mov rax, qword ptr [rsp + 32]
    xor edx, edx
    mov ecx, 10
    div rcx
    add al, '0'
    mov byte ptr [r10 + 14], al
    add dl, '0'
    mov byte ptr [r10 + 15], dl
    mov byte ptr [r10 + 16], ':'
    mov rax, qword ptr [rsp + 40]
    xor edx, edx
    mov ecx, 10
    div rcx
    add al, '0'
    mov byte ptr [r10 + 17], al
    add dl, '0'
    mov byte ptr [r10 + 18], dl
    mov byte ptr [r10 + 19], 'Z'
    mov byte ptr [r10 + 20], 0
    mov rax, r10
    add rsp, 80
    jmp .Lxpe_ret
.Lxiso_bad:
    call xpe_uuid_empty
    add rsp, 80
    jmp .Lxpe_ret
.Lxiso_fail:
    mov rax, -1
    add rsp, 80
    jmp .Lxpe_ret

# ============================================================================
# Ops 93..95: encoding.base64UrlEncode / base32Encode / urlEncode
# ============================================================================
.Lxpe_op_b64u_enc:
    sub rsp, 40
    mov rdi, qword ptr [r12 + 0]
    call xpe_strlen
    mov qword ptr [rsp + 0], rax
    xor edx, edx
    mov ecx, 3
    div rcx
    lea r8, [rax*4]
    test rdx, rdx
    jz 1f
    add rdx, 1
    add r8, rdx
1:  mov qword ptr [rsp + 8], r8
    lea rdi, [r8 + 1]
    call r13
    test rax, rax
    jz .Lxb64ue_fail
    mov qword ptr [rsp + 16], rax
    lea r8, [rip + .Lxb64u_tbl]
    mov rdi, rax
    mov rsi, qword ptr [r12 + 0]
    mov rcx, qword ptr [rsp + 0]
    mov rax, rcx
    xor edx, edx
    mov ecx, 3
    div rcx
    mov r10, rax
    xor r9d, r9d
.Lxb64ue_loop:
    cmp r9, r10
    jae .Lxb64ue_tail
    mov rax, r9
    lea rax, [rax + rax * 2]
    movzx ebx, byte ptr [rsi + rax]
    movzx ecx, byte ptr [rsi + rax + 1]
    movzx edx, byte ptr [rsi + rax + 2]
    mov qword ptr [rsp + 24], rdx
    mov rax, r9
    shl rax, 2
    mov edx, ebx
    shr edx, 2
    mov dl, byte ptr [r8 + rdx]
    mov byte ptr [rdi + rax], dl
    mov edx, ebx
    and edx, 3
    shl edx, 4
    mov r11d, ecx
    shr r11d, 4
    or edx, r11d
    mov dl, byte ptr [r8 + rdx]
    mov byte ptr [rdi + rax + 1], dl
    mov edx, ecx
    and edx, 15
    shl edx, 2
    mov r11, qword ptr [rsp + 24]
    shr r11d, 6
    or edx, r11d
    mov dl, byte ptr [r8 + rdx]
    mov byte ptr [rdi + rax + 2], dl
    mov rdx, qword ptr [rsp + 24]
    and edx, 63
    mov dl, byte ptr [r8 + rdx]
    mov byte ptr [rdi + rax + 3], dl
    inc r9
    jmp .Lxb64ue_loop
.Lxb64ue_tail:
    mov rax, r10
    lea rax, [rax + rax * 2]
    mov rdx, qword ptr [rsp + 0]
    sub rdx, rax
    test rdx, rdx
    jz .Lxb64ue_done
    movzx ebx, byte ptr [rsi + rax]
    mov rax, r10
    shl rax, 2
    mov edx, ebx
    shr edx, 2
    mov dl, byte ptr [r8 + rdx]
    mov byte ptr [rdi + rax], dl
    mov rcx, r10
    lea rcx, [rcx + rcx * 2]
    mov rdx, qword ptr [rsp + 0]
    sub rdx, rcx
    cmp rdx, 1
    jne .Lxb64ue_rem2
    mov edx, ebx
    and edx, 3
    shl edx, 4
    mov dl, byte ptr [r8 + rdx]
    mov byte ptr [rdi + rax + 1], dl
    jmp .Lxb64ue_done
.Lxb64ue_rem2:
    movzx ecx, byte ptr [rsi + rcx + 1]
    mov edx, ebx
    and edx, 3
    shl edx, 4
    mov r11d, ecx
    shr r11d, 4
    or edx, r11d
    mov dl, byte ptr [r8 + rdx]
    mov byte ptr [rdi + rax + 1], dl
    mov edx, ecx
    and edx, 15
    shl edx, 2
    mov dl, byte ptr [r8 + rdx]
    mov byte ptr [rdi + rax + 2], dl
.Lxb64ue_done:
    mov rcx, qword ptr [rsp + 8]
    mov byte ptr [rdi + rcx], 0
    mov rax, rdi
    add rsp, 40
    jmp .Lxpe_ret
.Lxb64ue_fail:
    mov rax, -1
    add rsp, 40
    jmp .Lxpe_ret
.Lxb64u_tbl: .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

.Lxpe_op_base32_enc:
    sub rsp, 40
    mov rdi, qword ptr [r12 + 0]
    call xpe_strlen
    mov qword ptr [rsp + 0], rax
    add rax, 4
    xor edx, edx
    mov ecx, 5
    div rcx
    shl rax, 3
    mov qword ptr [rsp + 8], rax
    lea rdi, [rax + 1]
    call r13
    test rax, rax
    jz .Lb32e_fail
    mov qword ptr [rsp + 16], rax
    lea r9, [rip + .Lb32_tbl]
    mov rdi, rax
    mov rsi, qword ptr [r12 + 0]
    mov r10, qword ptr [rsp + 0]
    xor r11d, r11d
    xor eax, eax
    xor ecx, ecx
    xor ebx, ebx
.Lb32e_in:
    cmp rbx, r10
    jae .Lb32e_flush
    shl rax, 8
    movzx edx, byte ptr [rsi + rbx]
    or rax, rdx
    add ecx, 8
.Lb32e_emit:
    cmp ecx, 5
    jb .Lb32e_next
    sub ecx, 5
    mov rdx, rax
    shr rdx, cl
    and edx, 31
    mov dl, byte ptr [r9 + rdx]
    mov byte ptr [rdi + r11], dl
    inc r11
    jmp .Lb32e_emit
.Lb32e_next:
    inc rbx
    jmp .Lb32e_in
.Lb32e_flush:
    test ecx, ecx
    jz .Lb32e_pad
    mov edx, 5
    sub edx, ecx
    mov ecx, edx
    mov rdx, rax
    shl rdx, cl
    and edx, 31
    mov dl, byte ptr [r9 + rdx]
    mov byte ptr [rdi + r11], dl
    inc r11
.Lb32e_pad:
    mov rax, r11
    and eax, 7
    jz .Lb32e_done
    mov byte ptr [rdi + r11], '='
    inc r11
    jmp .Lb32e_pad
.Lb32e_done:
    mov byte ptr [rdi + r11], 0
    mov rax, rdi
    add rsp, 40
    jmp .Lxpe_ret
.Lb32e_fail:
    mov rax, -1
    add rsp, 40
    jmp .Lxpe_ret
.Lb32_tbl: .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
.Lurl_hex: .ascii "0123456789ABCDEF"

.Lxpe_op_url_enc:
    sub rsp, 40
    mov rdi, qword ptr [r12 + 0]
    call xpe_strlen
    mov qword ptr [rsp + 0], rax
    mov rsi, qword ptr [r12 + 0]
    xor ecx, ecx
    xor r8d, r8d
.Lurl_count:
    cmp rcx, rax
    jae .Lurl_count_done
    movzx edx, byte ptr [rsi + rcx]
    cmp dl, 65; jb 1f
    cmp dl, 90; jbe .Lurl_plain
1:  cmp dl, 97; jb 2f
    cmp dl, 122; jbe .Lurl_plain
2:  cmp dl, 48; jb 3f
    cmp dl, 57; jbe .Lurl_plain
3:  cmp dl, 45; je .Lurl_plain
    cmp dl, 95; je .Lurl_plain
    cmp dl, 46; je .Lurl_plain
    cmp dl, 126; je .Lurl_plain
    add r8, 3
    jmp .Lurl_count_next
.Lurl_plain:
    inc r8
.Lurl_count_next:
    inc rcx
    jmp .Lurl_count
.Lurl_count_done:
    mov qword ptr [rsp + 8], r8
    lea rdi, [r8 + 1]
    call r13
    test rax, rax
    jz .Lurl_fail
    mov qword ptr [rsp + 16], rax
    mov rdi, rax
    mov rsi, qword ptr [r12 + 0]
    mov r10, qword ptr [rsp + 0]
    lea r9, [rip + .Lurl_hex]
    xor ecx, ecx
    xor r11d, r11d
.Lurl_fill:
    cmp rcx, r10
    jae .Lurl_done
    movzx edx, byte ptr [rsi + rcx]
    cmp dl, 65; jb 1f
    cmp dl, 90; jbe .Lurl_out_plain
1:  cmp dl, 97; jb 2f
    cmp dl, 122; jbe .Lurl_out_plain
2:  cmp dl, 48; jb 3f
    cmp dl, 57; jbe .Lurl_out_plain
3:  cmp dl, 45; je .Lurl_out_plain
    cmp dl, 95; je .Lurl_out_plain
    cmp dl, 46; je .Lurl_out_plain
    cmp dl, 126; je .Lurl_out_plain
    mov byte ptr [rdi + r11], '%'
    mov eax, edx
    shr eax, 4
    mov al, byte ptr [r9 + rax]
    mov byte ptr [rdi + r11 + 1], al
    and edx, 15
    mov dl, byte ptr [r9 + rdx]
    mov byte ptr [rdi + r11 + 2], dl
    add r11, 3
    jmp .Lurl_fill_next
.Lurl_out_plain:
    mov byte ptr [rdi + r11], dl
    inc r11
.Lurl_fill_next:
    inc rcx
    jmp .Lurl_fill
.Lurl_done:
    mov byte ptr [rdi + r11], 0
    mov rax, rdi
    add rsp, 40
    jmp .Lxpe_ret
.Lurl_fail:
    mov rax, -1
    add rsp, 40
    jmp .Lxpe_ret
