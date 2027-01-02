# compiler/backend/x86_64/prod_ext/entry.s
# 100% Pure Hand-Written x86_64 Assembly Production Runtime Engine (0 C, 0 libc, 0 relocations)
# Entry ABI:
#   rdi = op (0..95)
#   rsi = args_ptr (ProdArgs on stack: pairs of {ptr_or_val, len} at +0,+16,+32,+48,+64,+80)
#   r9  = alloc_fn (Luma arena allocator: rdi=size -> rax=ptr)
#   r10 = bss_ptr  (4096-byte zero-initialized state block)
#   r11 = os_flag  (0 = Linux x86_64, 1 = macOS x86_64, 2 = FreeBSD x86_64)
# Preserves rbx, rbp, r12..r15.
.intel_syntax noprefix
.text
.p2align 4
.globl _luma_x64_prod_ext_start
_luma_x64_prod_ext_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    # Global context across handlers:
    #   r12 = args_ptr
    #   r13 = alloc_fn
    #   r14 = bss_ptr
    #   r15 = os_flag
    mov r12, rsi
    mov r13, r9
    mov r14, r10
    mov r15, r11

    cmp rdi, 96
    ja .Lxpe_ret_neg1
    # 8-byte aligned branch table (each slot = `jmp rel32` (5B) + 3 NOPs = 8B, 0 relocations!)
    lea rax, [rip + .Lxpe_btab]
    lea rax, [rax + rdi * 8]
    jmp rax

.p2align 4
.Lxpe_btab:
    .macro XPE_J tgt
        jmp \tgt
        .p2align 3
    .endm
    XPE_J .Lxpe_op_sha1
    XPE_J .Lxpe_op_sha384
    XPE_J .Lxpe_op_sha512
    XPE_J .Lxpe_op_hmac384
    XPE_J .Lxpe_op_hmac512
    XPE_J .Lxpe_op_hkdf_ext
    XPE_J .Lxpe_op_hkdf_exp
    XPE_J .Lxpe_op_aes128_gcm_enc
    XPE_J .Lxpe_op_aes128_gcm_dec
    XPE_J .Lxpe_op_aes256_gcm_enc
    XPE_J .Lxpe_op_aes256_gcm_dec
    XPE_J .Lxpe_op_chacha_enc
    XPE_J .Lxpe_op_chacha_dec
    XPE_J .Lxpe_op_x25519_pub
    XPE_J .Lxpe_op_x25519_shared
    XPE_J .Lxpe_op_ed25519_pub
    XPE_J .Lxpe_op_ed25519_sign
    XPE_J .Lxpe_op_ed25519_verify
    XPE_J .Lxpe_op_p256_pub
    XPE_J .Lxpe_op_p256_shared
    XPE_J .Lxpe_op_gzip_comp
    XPE_J .Lxpe_op_gzip_decomp
    XPE_J .Lxpe_op_gzip_deflate
    XPE_J .Lxpe_op_gzip_inflate
    XPE_J .Lxpe_op_gzip_crc32
    XPE_J .Lxpe_op_net_resolve
    XPE_J .Lxpe_op_net_resolve6
    XPE_J .Lxpe_op_net_listen6
    XPE_J .Lxpe_op_net_connect6
    XPE_J .Lxpe_op_net_udp_bind6
    XPE_J .Lxpe_op_net_udp_send6
    XPE_J .Lxpe_op_net_udp_recv6
    XPE_J .Lxpe_op_tls_connect
    XPE_J .Lxpe_op_tls_connect_ver
    XPE_J .Lxpe_op_tls_listen
    XPE_J .Lxpe_op_tls_listen_ver
    XPE_J .Lxpe_op_tls_accept
    XPE_J .Lxpe_op_tls_send
    XPE_J .Lxpe_op_tls_send_bytes
    XPE_J .Lxpe_op_tls_recv
    XPE_J .Lxpe_op_tls_recv_bytes
    XPE_J .Lxpe_op_tls_version
    XPE_J .Lxpe_op_tls_close
    XPE_J .Lxpe_op_dtls_connect
    XPE_J .Lxpe_op_dtls_listen
    XPE_J .Lxpe_op_dtls_accept
    XPE_J .Lxpe_op_tls_wrap_fd
    XPE_J .Lxpe_op_uuid_v4
    XPE_J .Lxpe_op_uuid_v7
    XPE_J .Lxpe_op_uuid_nil
    XPE_J .Lxpe_op_uuid_isvalid
    XPE_J .Lxpe_op_uuid_version
    XPE_J .Lxpe_op_uuid_variant
    XPE_J .Lxpe_op_uuid_v3
    XPE_J .Lxpe_op_uuid_v5
    XPE_J .Lxpe_op_uuid_tobytes
    XPE_J .Lxpe_op_uuid_frombytes
    XPE_J .Lxpe_op_sha3_256
    XPE_J .Lxpe_op_sha3_512
    XPE_J .Lxpe_op_blake2b
    XPE_J .Lxpe_op_pbkdf2
    XPE_J .Lxpe_op_hmac_sha1
    XPE_J .Lxpe_op_hmac_md5
    XPE_J .Lxpe_op_aes128_ctr_xor
    XPE_J .Lxpe_op_aes256_ctr_xor
    XPE_J .Lxpe_op_aes128_cbc_enc
    XPE_J .Lxpe_op_aes128_cbc_dec
    XPE_J .Lxpe_op_aes256_cbc_enc
    XPE_J .Lxpe_op_aes256_cbc_dec
    XPE_J .Lxpe_op_bytes_copy
    XPE_J .Lxpe_op_bytes_fill
    XPE_J .Lxpe_op_bytes_compare
    XPE_J .Lxpe_op_bytes_equal
    XPE_J .Lxpe_op_bytes_findbyte
    XPE_J .Lxpe_op_bits_popcount
    XPE_J .Lxpe_op_bits_clz
    XPE_J .Lxpe_op_bits_ctz
    XPE_J .Lxpe_op_bits_width
    XPE_J .Lxpe_op_bits_rotl
    XPE_J .Lxpe_op_bits_rotr
    XPE_J .Lxpe_op_bits_bswap
    XPE_J .Lxpe_op_bits_bitreverse
    XPE_J .Lxpe_op_bits_is_pow2
    XPE_J .Lxpe_op_time_iso8601
    XPE_J .Lxpe_op_time_year
    XPE_J .Lxpe_op_time_month
    XPE_J .Lxpe_op_time_day
    XPE_J .Lxpe_op_time_hour
    XPE_J .Lxpe_op_time_minute
    XPE_J .Lxpe_op_time_second
    XPE_J .Lxpe_op_time_weekday
    XPE_J .Lxpe_op_time_yearday
    XPE_J .Lxpe_op_time_days_from_civil
    XPE_J .Lxpe_op_b64u_enc
    XPE_J .Lxpe_op_base32_enc
    XPE_J .Lxpe_op_url_enc
    XPE_J .Lxpe_op_net_udp_send_bytes6

.Lxpe_ret_neg1:
    mov rax, -1
.Lxpe_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

# ============================================================================
# Common Leaf Utilities (Pure x86_64 Assembly)
# ============================================================================
# xpe_strlen(rdi=s) -> rax=len
xpe_strlen:
    xor eax, eax
    test rdi, rdi; jz 2f
1:  cmp byte ptr [rdi + rax], 0; je 2f
    inc rax; jmp 1b
2:  ret

# xpe_memcpy(rdi=dst, rsi=src, rdx=len)
xpe_memcpy:
    mov rcx, rdx
    rep movsb
    ret

# xpe_memset(rdi=dst, esi=val, rdx=len)
xpe_memset:
    mov eax, esi
    mov rcx, rdx
    rep stosb
    ret

# xpe_ct_memcmp(rdi=a, rsi=b, rdx=len) -> eax=0 if equal, 1 if different
xpe_ct_memcmp:
    xor eax, eax
    xor ecx, ecx
1:  cmp rcx, rdx; jae 2f
    mov r8b, byte ptr [rdi + rcx]
    xor r8b, byte ptr [rsi + rcx]
    or  al, r8b
    inc rcx; jmp 1b
2:  test eax, eax
    setne al
    movzx eax, al
    ret

# xpe_bytes_to_hex(rdi=in, rsi=len) -> rax=allocated hex str (uses r13=alloc_fn)
xpe_bytes_to_hex:
    push rbx; push r12; push r14
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi * 2 + 1]
    call r13
    mov r14, rax
    test rax, rax; jz 3f
    lea r8, [rip + .Lxpe_hex_tbl]
    xor ecx, ecx
1:  cmp rcx, r12; jae 2f
    movzx edx, byte ptr [rbx + rcx]
    mov r9d, edx; shr r9d, 4
    and edx, 15
    mov r9b, byte ptr [r8 + r9]
    mov dl,  byte ptr [r8 + rdx]
    mov byte ptr [rax], r9b
    mov byte ptr [rax + 1], dl
    add rax, 2
    inc rcx; jmp 1b
2:  mov byte ptr [rax], 0
    mov rax, r14
3:  pop r14; pop r12; pop rbx
    ret
.Lxpe_hex_tbl: .ascii "0123456789abcdef"

# xpe_hex_to_bytes(rdi=hex, rsi=hlen, rdx=out, rcx=cap) -> rax=nbytes
xpe_hex_to_bytes:
    shr rsi, 1
    cmp rsi, rcx; jbe 1f
    mov rsi, rcx
1:  xor r8d, r8d
2:  cmp r8, rsi; jae 9f
    movzx eax, byte ptr [rdi]; inc rdi
    call .Lxpe_hval; test eax, eax; js 8f
    shl eax, 4; mov r9d, eax
    movzx eax, byte ptr [rdi]; inc rdi
    call .Lxpe_hval; test eax, eax; js 8f
    or r9d, eax
    mov byte ptr [rdx + r8], r9b
    inc r8; jmp 2b
8:  xor eax, eax; ret
9:  mov rax, r8; ret
.Lxpe_hval:
    sub eax, '0'; cmp eax, 9; jbe 1f
    add eax, '0'; or eax, 0x20; sub eax, 'a'; cmp eax, 5; ja 2f
    add eax, 10; ret
1:  ret
2:  mov eax, -1; ret

# xpe_syscall6(rdi,rsi,rdx,r10,r8,r9 = args; eax=linux_nr, ecx=darwin_nr; uses r15=os_flag: 0=Linux, 1=Darwin, 2=FreeBSD, >=3=unsupported) -> rax
xpe_syscall6:
    cmp r15, 3; jae 9f
    test r15, r15; jnz 1f
    syscall
    ret
1:  mov eax, ecx
    cmp r15, 2; je 3f
    or  eax, 0x2000000
    jmp 4f
3:  cmp eax, 230; jne 4f        # Darwin poll(230) -> FreeBSD poll(209)
    mov eax, 209
4:  syscall
    jnc 2f
    neg rax
2:  ret
9:  mov rax, -38                # -ENOSYS on UEFI/Windows
    ret

# xpe_getrandom(rdi=buf, rsi=len) -> rax=0 on success, -1 on failure
xpe_getrandom:
    push rbx; push r12
    cmp r15, 3; jae 8f
    mov rbx, rdi
    mov r12, rsi
1:  test r12, r12; jz 7f
    mov rdi, rbx
    mov rsi, r12
    test r15, r15; jz 2f
    cmp r15, 2; je 3f
    cmp rsi, 256; jbe 11f
    mov rsi, 256
11: mov eax, 0x20001F4          # Darwin getentropy = 500
    push rsi
    syscall
    pop rsi
    jc 8f
    add rbx, rsi; sub r12, rsi; jmp 1b
3:  xor edx, edx
    mov eax, 563                # FreeBSD getrandom
    syscall
    jnc 31f
    cmp eax, 4; je 1b           # EINTR retry
    jmp 8f
31: test rax, rax; jle 8f
    add rbx, rax; sub r12, rax; jmp 1b
2:  xor edx, edx
    mov eax, 318                # Linux getrandom
    syscall
    cmp rax, -4; je 1b          # -EINTR retry
    test rax, rax; jle 8f
    add rbx, rax; sub r12, rax; jmp 1b
7:  xor eax, eax; jmp 9f
8:  mov rax, -1
9:  pop r12; pop rbx
    ret

.include "compiler/backend/x86_64/prod_ext/hashes.s"
.include "compiler/backend/x86_64/prod_ext/aead.s"
.include "compiler/backend/x86_64/prod_ext/ecc.s"
.include "compiler/backend/x86_64/prod_ext/gzip_net.s"
.include "compiler/backend/x86_64/prod_ext/tls_kdf.s"
.include "compiler/backend/x86_64/prod_ext/tls_record.s"
.include "compiler/backend/x86_64/prod_ext/tls.s"
.include "compiler/backend/x86_64/prod_ext/extras.s"
.include "compiler/backend/x86_64/prod_ext/sha3.s"
.include "compiler/backend/x86_64/prod_ext/blake2b.s"

.p2align 4
.globl _luma_x64_prod_ext_end
_luma_x64_prod_ext_end:
