# compiler/backend/x86_64/prod_ext/tls_record.s
# 100% Pure x86_64 Assembly: Handle Table, Raw Socket I/O, Transcript Helper,
# and Unified 9-Version SSL/TLS/DTLS Record Layer (preserves r13=alloc, r14=bss, r15=os)

# ============================================================================
# 1. Handle Table (r14[0..2047] = 256 slots x 8B, handles 1..255)
# ============================================================================
# xtls_alloc_obj(rdi=magic) -> rax=handle(1..255 or -1), rdx=obj_ptr(73728B zeroed)
xtls_alloc_obj:
    push rbp; mov rbp, rsp
    push rbx; push r12
    mov r12, rdi
    mov ebx, 1
1:  cmp rbx, 256; jae 8f
    cmp qword ptr [r14 + rbx*8], 0; je 2f
    inc rbx; jmp 1b
2:  mov edi, 73728; call r13
    test rax, rax; jz 8f
    push rax
    mov rdi, rax; xor esi, esi; mov edx, 73728; call xpe_memset
    pop rdx
    mov qword ptr [rdx + 0], r12
    mov qword ptr [r14 + rbx*8], rdx
    mov rax, rbx; jmp 9f
8:  mov rax, -1; xor edx, edx
9:  pop r12; pop rbx; pop rbp; ret

# xtls_get_obj(rdi=handle) -> rax=ptr or 0
xtls_get_obj:
    cmp rdi, 1; jl 1f
    cmp rdi, 255; ja 1f
    mov rax, qword ptr [r14 + rdi*8]; ret
1:  xor eax, eax; ret

# xtls_free_obj(rdi=handle)
xtls_free_obj:
    cmp rdi, 1; jl 1f
    cmp rdi, 255; ja 1f
    mov qword ptr [r14 + rdi*8], 0
1:  ret

# ============================================================================
# 2. Transcript Append & Exact Socket I/O (TCP + UDP/DTLS)
# ============================================================================
# xtls_tr_data(rdi=conn) -> rax=tr_ptr, rdx=tr_len
xtls_tr_data:
    mov rax, qword ptr [rdi + 2152]
    lea rcx, [rdi + 2168]
    test rax, rax; cmovz rax, rcx
    mov rdx, qword ptr [rdi + 2144]
    ret

# xtls_tr_append(rdi=conn, rsi=buf, rdx=len) -> rax=0|-1
# Dynamically grows transcript buffer up to 131072 bytes (128 KiB), returning -1 on overflow/OOM.
xtls_tr_append:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 48
    # [rsp+0]=buf, [rsp+8]=len, [rsp+16]=tr_len, [rsp+24]=new_len, [rsp+32]=new_cap
    mov rbx, rdi
    mov qword ptr [rsp+0], rsi
    mov qword ptr [rsp+8], rdx
    test rdx, rdx; jz .Lxtra_ok
    cmp rdx, 131072; ja .Lxtra_err
    mov rax, qword ptr [rbx + 2144]         # tr_len
    mov qword ptr [rsp+16], rax
    lea rcx, [rax + rdx]                    # new_len
    cmp rcx, 131072; ja .Lxtra_err
    mov qword ptr [rsp+24], rcx
    mov r12, qword ptr [rbx + 2152]         # tr_ptr
    mov r8,  qword ptr [rbx + 2160]         # tr_cap
    test r12, r12; jnz 1f
    lea r12, [rbx + 2168]
    mov r8d, 8176
    mov qword ptr [rbx + 2152], r12
    mov qword ptr [rbx + 2160], r8
1:  cmp rcx, r8; jbe 3f
    shl r8, 1
    cmp r8, 16384; jae 2f; mov r8d, 16384
2:  cmp r8, rcx; jae 21f
    shl r8, 1; jmp 2b
21: cmp r8, 131072; jbe 22f; mov r8d, 131072
22: mov qword ptr [rsp+32], r8
    mov rdi, r8; call r13
    test rax, rax; jz .Lxtra_err
    mov qword ptr [rsp+40], rax             # new_ptr
    mov rdx, qword ptr [rsp+16]             # tr_len
    test rdx, rdx; jz 23f
    mov rdi, rax; mov rsi, r12; call xpe_memcpy
23: mov r12, qword ptr [rsp+40]
    mov r8,  qword ptr [rsp+32]
    mov qword ptr [rbx + 2152], r12
    mov qword ptr [rbx + 2160], r8
3:  mov rax, qword ptr [rsp+16]
    lea rdi, [r12 + rax]
    mov rsi, qword ptr [rsp+0]
    mov rdx, qword ptr [rsp+8]
    call xpe_memcpy
    mov rcx, qword ptr [rsp+24]
    mov qword ptr [rbx + 2144], rcx
.Lxtra_ok:
    xor eax, eax; jmp .Lxtra_ret
.Lxtra_err:
    mov rax, -1
.Lxtra_ret:
    add rsp, 48; pop r12; pop rbx; pop rbp; ret

# xtls_close_fd(rdi=fd)
xtls_close_fd:
    test rdi, rdi; js 1f
    mov eax, 3; mov ecx, 6; jmp xpe_syscall6
1:  ret

# xtls_sock_make_addr(rdi=host_cstr, rsi=port, rdx=sa_out32) -> rax=family(-1 err), rdx=salen
xtls_sock_make_addr:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 64
    mov qword ptr [rsp+32], rdi     # host
    mov qword ptr [rsp+40], rsi     # port
    mov rbx, rdx                    # sa_out32
    mov rdi, rbx; xor esi, esi; mov edx, 32; call xpe_memset
    mov r12, qword ptr [rsp+32]
    test r12, r12; jz .Lxsa_any4
    cmp byte ptr [r12], 0; je .Lxsa_any4
    mov rdi, r12; mov rsi, rsp; call xpe_parse_ipv4
    test rax, rax; jnz .Lxsa_v4
    mov rdi, r12; mov rsi, rsp; call xpe_parse_ipv6
    test rax, rax; jnz .Lxsa_v6
    mov rdi, r12; mov esi, 1; mov rdx, rsp; call xpe_dns_query
    test eax, eax; jnz .Lxsa_v4
    mov rdi, r12; mov esi, 28; mov rdx, rsp; call xpe_dns_query
    test eax, eax; jnz .Lxsa_v6
    mov rax, -1; xor edx, edx; jmp 9f
.Lxsa_any4:
    mov dword ptr [rsp], 0
.Lxsa_v4:
    test r15, r15; jz 1f
    mov byte ptr [rbx+0], 16; mov byte ptr [rbx+1], 2; jmp 2f
1:  mov word ptr [rbx+0], 2
2:  mov eax, dword ptr [rsp+40]; xchg al, ah; mov word ptr [rbx+2], ax
    mov eax, dword ptr [rsp]; mov dword ptr [rbx+4], eax
    mov eax, 2; mov edx, 16; jmp 9f
.Lxsa_v6:
    mov rdi, rbx; mov rsi, rsp; mov rdx, qword ptr [rsp+40]; call xpe_make_sa6
    mov eax, 10; mov ecx, 30; test r15, r15; cmovnz eax, ecx
    mov ecx, 28; cmp r15, 2; cmove eax, ecx
    mov edx, 28
9:  add rsp, 64; pop r12; pop rbx; pop rbp; ret

# xtls_sock_connect(rdi=host, rsi=port, rdx=is_udp, rcx=sa_out32, r8=salen_out) -> rax=fd|-1
xtls_sock_connect:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 48
    mov qword ptr [rsp+0],  rdx     # is_udp
    mov qword ptr [rsp+8],  rcx     # sa_out
    mov qword ptr [rsp+16], r8      # salen_out
    mov rdx, rcx; call xtls_sock_make_addr
    test rax, rax; js 8f
    mov r8, qword ptr [rsp+16]; mov qword ptr [r8], rdx
    mov r12, rdx                    # salen
    mov rdi, rax                    # family
    mov esi, 1; mov ecx, 2; cmp qword ptr [rsp+0], 0; cmovne esi, ecx
    xor edx, edx
    mov eax, 41; mov ecx, 97; call xpe_syscall6
    test rax, rax; js 8f
    mov rbx, rax                    # fd
    cmp qword ptr [rsp+0], 0; jne 6f # UDP skips connect() to avoid Darwin EISCONN!
    mov rdi, rbx; mov rsi, qword ptr [rsp+8]; mov rdx, r12
    mov eax, 42; mov ecx, 98; call xpe_syscall6
    test rax, rax; js 7f
6:  mov rax, rbx; jmp 9f
7:  mov rdi, rbx; call xtls_close_fd
8:  mov rax, -1
9:  add rsp, 48; pop r12; pop rbx; pop rbp; ret

# xtls_sock_listen(rdi=addr, rsi=port, rdx=is_udp) -> rax=fd|-1
xtls_sock_listen:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 64
    # [rsp+0..31]: sa, [rsp+32]: one, [rsp+40]: is_udp
    mov qword ptr [rsp+40], rdx
    mov rdx, rsp; call xtls_sock_make_addr
    test rax, rax; js 8f
    mov r12, rdx                    # salen
    mov rdi, rax
    mov esi, 1; mov ecx, 2; cmp qword ptr [rsp+40], 0; cmovne esi, ecx
    xor edx, edx
    mov eax, 41; mov ecx, 97; call xpe_syscall6
    test rax, rax; js 8f
    mov rbx, rax                    # fd
    mov dword ptr [rsp+32], 1
    mov rdi, rbx
    mov esi, 1; mov edx, 2
    test r15, r15; jz 1f
    mov esi, 0xFFFF; mov edx, 4
1:  lea r10, [rsp+32]; mov r8d, 4
    mov eax, 54; mov ecx, 105; call xpe_syscall6
    mov rdi, rbx; mov rsi, rsp; mov rdx, r12
    mov eax, 49; mov ecx, 104; call xpe_syscall6
    test rax, rax; js 7f
    cmp qword ptr [rsp+40], 0; jne 6f
    mov rdi, rbx; mov esi, 128
    mov eax, 50; mov ecx, 106; call xpe_syscall6
    test rax, rax; js 7f
6:  mov rax, rbx; jmp 9f
7:  mov rdi, rbx; call xtls_close_fd
8:  mov rax, -1
9:  add rsp, 64; pop r12; pop rbx; pop rbp; ret

# xtls_io_flush_tx(rdi=conn) -> rax=0 | -11 (EAGAIN) | -1 (err)
# Flushes buffered partial wire frame from [conn+33048] (nb_tx_ptr) (#156)
xtls_io_flush_tx:
    push rbp; mov rbp, rsp
    push rbx; push r12
    mov rbx, rdi
    cmp qword ptr [rbx+24], 0; jne .Lxft_udp
1:  mov rdx, qword ptr [rbx+33056]          # nb_tx_pending
    test rdx, rdx; jz .Lxft_ok
    mov rdi, qword ptr [rbx+8]
    mov rsi, qword ptr [rbx+33048]          # nb_tx_ptr
    add rsi, qword ptr [rbx+33064]          # + nb_tx_off
    mov eax, 1; mov ecx, 4; call xpe_syscall6
    cmp rax, -4; je 1b                      # EINTR -> retry immediately
    mov r8, -11; mov r9, -35; test r15, r15; cmovnz r8, r9
    cmp rax, r8; je .Lxft_eagain
    test rax, rax; jle .Lxft_err
    add qword ptr [rbx+33064], rax
    sub qword ptr [rbx+33056], rax
    jmp 1b
.Lxft_udp:
    mov rdx, qword ptr [rbx+33056]
    test rdx, rdx; jz .Lxft_ok
2:  mov rdi, qword ptr [rbx+8]
    mov rsi, qword ptr [rbx+33048]
    add rsi, qword ptr [rbx+33064]
    mov rdx, qword ptr [rbx+33056]
    xor r10d, r10d
    mov r9, qword ptr [rbx+144]
    lea r8, [rbx+112]
    test r9, r9; jnz 3f; xor r8d, r8d
3:  mov eax, 44; mov ecx, 133; call xpe_syscall6
    cmp rax, -4; je 2b                      # EINTR -> retry
    mov r8, -11; mov r9, -35; test r15, r15; cmovnz r8, r9
    cmp rax, r8; je .Lxft_eagain
    test rax, rax; js .Lxft_err
    mov qword ptr [rbx+33056], 0
.Lxft_ok:
    xor eax, eax; jmp 9f
.Lxft_eagain:
    mov rax, -11; jmp 9f
.Lxft_err:
    mov qword ptr [rbx+33056], 0
    mov rax, -1
9:  pop r12; pop rbx; pop rbp; ret

# xtls_io_write_all(rdi=conn, rsi=buf, rdx=len) -> rax=len | -11 (EAGAIN) | -1 (err)
xtls_io_write_all:
    push rbp; mov rbp, rsp
    push rbx; push r12
    mov rbx, rdi; mov r12, rdx
    mov qword ptr [rbx+33048], rsi          # nb_tx_ptr
    mov qword ptr [rbx+33064], 0            # nb_tx_off = 0
    mov qword ptr [rbx+33072], rdx          # nb_tx_len = len
    mov qword ptr [rbx+33056], rdx          # nb_tx_pending = len
    call xtls_io_flush_tx
    test rax, rax; js 9f
    mov rax, r12
9:  pop r12; pop rbx; pop rbp; ret

# xtls_tcp_ensure(rdi=conn, rsi=need) -> rax=0 (ready) | -11 (EAGAIN) | -1 (err) (#156, #687)
# Reads as much as available into reusable 32KB conn->raw_rx_buf (+32992/+33000/+33008)
# in a single read() syscall, preserving partial bytes across non-blocking EAGAIN returns.
xtls_tcp_ensure:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 16
    mov rbx, rdi                            # conn
    mov qword ptr [rsp+0], rsi              # need (<= 32768)
    cmp rsi, 32768; ja .Lxte_err
    mov r12, qword ptr [rbx+32992]          # raw_rx_ptr
    test r12, r12; jnz 0f
    mov edi, 32768; call r13
    test rax, rax; jz .Lxte_err
    mov r12, rax
    mov qword ptr [rbx+32992], r12
    mov qword ptr [rbx+33000], 0            # raw_rx_len = 0
    mov qword ptr [rbx+33008], 0            # raw_rx_pos = 0
0:  mov r8, qword ptr [rbx+33000]           # len
    mov r9, qword ptr [rbx+33008]           # pos
    mov r10, r8; sub r10, r9                # avail = len - pos
    cmp r10, qword ptr [rsp+0]; jae .Lxte_ok
    # Compact buffer if pos > 0 and remaining capacity from pos < need
    test r9, r9; jz 1f
    test r10, r10; jnz 05f
    mov qword ptr [rbx+33000], 0
    mov qword ptr [rbx+33008], 0
    jmp 1f
05: mov eax, 32768; sub rax, r9             # capacity from pos
    cmp rax, qword ptr [rsp+0]; jae 1f
    mov rdi, r12; lea rsi, [r12+r9]; mov rdx, r10
    mov qword ptr [rsp+8], r10
    call xpe_memcpy
    mov r10, qword ptr [rsp+8]
    mov qword ptr [rbx+33000], r10          # raw_rx_len = avail
    mov qword ptr [rbx+33008], 0            # raw_rx_pos = 0
1:  mov r8, qword ptr [rbx+33000]           # len
    mov r9, qword ptr [rbx+33008]           # pos
    mov r10, r8; sub r10, r9                # avail
    cmp r10, qword ptr [rsp+0]; jae .Lxte_ok
    mov edx, 32768; sub rdx, r8             # free space = 32768 - len
    test rdx, rdx; jz .Lxte_err
    mov rdi, qword ptr [rbx+8]              # fd
    lea rsi, [r12+r8]                       # raw_rx_buf + len
    xor eax, eax; mov ecx, 3; call xpe_syscall6
    cmp rax, -4; je 1b                      # EINTR -> retry immediately
    mov r8, -11; mov r9, -35; test r15, r15; cmovnz r8, r9
    cmp rax, r8; je .Lxte_eagain
    test rax, rax; jle .Lxte_err            # EOF (0) or error (<0)
    add qword ptr [rbx+33000], rax
    jmp 1b
.Lxte_ok:
    xor eax, eax; jmp 9f
.Lxte_eagain:
    mov rax, -11; jmp 9f
.Lxte_err:
    mov rax, -1
9:  add rsp, 16; pop r12; pop rbx; pop rbp; ret

# xtls_io_read_exact(rdi=conn, rsi=buf, rdx=len) -> rax=len | -11 (EAGAIN) | -1 (err)
xtls_io_read_exact:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 16
    mov rbx, rdi; mov qword ptr [rsp+0], rsi; mov r12, rdx
    test r12, r12; jz 2f
    mov rsi, r12; call xtls_tcp_ensure
    test rax, rax; js 9f
    mov r8, qword ptr [rbx+32992]           # raw_rx_ptr
    mov r9, qword ptr [rbx+33008]           # raw_rx_pos
    mov rdi, qword ptr [rsp+0]; lea rsi, [r8+r9]; mov rdx, r12; call xpe_memcpy
    mov r9, qword ptr [rbx+33008]; add r9, r12
    cmp r9, qword ptr [rbx+33000]; jb 1f
    mov qword ptr [rbx+33000], 0
    mov qword ptr [rbx+33008], 0
    jmp 2f
1:  mov qword ptr [rbx+33008], r9
2:  mov rax, r12
9:  add rsp, 16; pop r12; pop rbx; pop rbp; ret

# xtls_io_udp_recv(rdi=conn, rsi=buf, rdx=max_len) -> rax=nread | -11 (EAGAIN) | -1 (err)
xtls_io_udp_recv:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 64
    mov rbx, rdi; mov qword ptr [rsp+48], rsi; mov qword ptr [rsp+56], rdx
0:  mov dword ptr [rsp+0], 32
    mov rdi, qword ptr [rbx+8]
    mov rsi, qword ptr [rsp+48]; mov rdx, qword ptr [rsp+56]
    xor r10d, r10d
    lea r8, [rbx+112]; lea r9, [rsp+0]
    cmp qword ptr [rbx+144], 0; je 1f
    lea r8, [rsp+8]; mov dword ptr [rsp+0], 28
1:  mov eax, 45; mov ecx, 29; call xpe_syscall6
    cmp rax, -4; je 0b                      # EINTR -> retry immediately
    mov r8, -11; mov r9, -35; test r15, r15; cmovnz r8, r9
    cmp rax, r8; je 7f
    test rax, rax; jle 8f
    cmp qword ptr [rbx+144], 0; jne 9f
    mov ecx, dword ptr [rsp+0]; mov qword ptr [rbx+144], rcx; jmp 9f
7:  mov rax, -11; jmp 9f
8:  mov rax, -1
9:  add rsp, 64; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 2b. Cached AES-NI + PCLMULQDQ AES-GCM for TLS Record Layer (#538)
#     xtls_aes_gcm_cached(rdi=key, rsi=is256, rdx=iv12, rcx=aad, r8=aad_len, r9=ctx_ptr[384B],
#                         [rsp+8]=in, [rsp+16]=in_len, [rsp+24]=out, [rsp+32]=tag16, [rsp+40]=is_dec) -> rax
#     ctx layout: +0..239 rk, +240..303 H1..H4, +304..335 key, +336 valid_flags (bits 0..2: rk|H|is256)
# ============================================================================
xtls_aes_gcm_cached:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 168
    # Caller args: [rbp+16]=in, [rbp+24]=in_len, [rbp+32]=out, [rbp+40]=tag16, [rbp+48]=is_dec
    # [rsp+0..15]:  J0/ctr, [rsp+16..31]: tag_mask, [rsp+32..47]: g_acc, [rsp+48..63]: tmp16
    # [rsp+64]: rounds, [rsp+72]: aad_len, [rsp+80]: iv_ptr, [rsp+88]: ctx_ptr, [rsp+96]: is256
    mov eax, 10; mov r10d, 14; test rsi, rsi; cmovnz eax, r10d
    mov qword ptr [rsp+64], rax
    mov qword ptr [rsp+72], r8
    mov qword ptr [rsp+80], rdx
    mov qword ptr [rsp+88], r9
    mov qword ptr [rsp+96], rsi
    mov rbx, rcx; mov r12, r8                       # rbx=aad, r12=aad_len
    movups xmm15, xmmword ptr [rip + .Lx_bswap16]

    # Check key + H1..H4 cache in ctx_ptr (r9)
    mov r10, qword ptr [r9+336]
    and r10, 7
    mov eax, 3; mov ecx, 7; test rsi, rsi; cmovnz eax, ecx
    cmp r10, rax; jne .Lxag_miss
    mov r10, qword ptr [rdi+0]; xor r10, qword ptr [r9+304]
    mov r11, qword ptr [rdi+8]; xor r11, qword ptr [r9+312]
    or  r10, r11; jnz .Lxag_miss
    test rsi, rsi; jz .Lxag_ready
    mov r10, qword ptr [rdi+16]; xor r10, qword ptr [r9+320]
    mov r11, qword ptr [rdi+24]; xor r11, qword ptr [r9+328]
    or  r10, r11; jz .Lxag_ready

.Lxag_miss:
    mov r10, qword ptr [rdi+0]; mov qword ptr [r9+304], r10
    mov r10, qword ptr [rdi+8]; mov qword ptr [r9+312], r10
    test rsi, rsi; jz 1f
    mov r10, qword ptr [rdi+16]; mov qword ptr [r9+320], r10
    mov r10, qword ptr [rdi+24]; mov qword ptr [r9+328], r10
1:  mov rdx, rsi; mov rsi, r9; call xpe_aes_keyexp
    mov r9, qword ptr [rsp+88]
    pxor xmm0, xmm0; mov rdi, r9; mov rsi, qword ptr [rsp+64]; call xpe_aes_enc1
    pshufb xmm0, xmm15; movups xmmword ptr [r9+240], xmm0
    movaps xmm1, xmm0; call xpe_ghash_mul; movups xmmword ptr [r9+256], xmm0
    movups xmm1, xmmword ptr [r9+240]; call xpe_ghash_mul; movups xmmword ptr [r9+272], xmm0
    movups xmm1, xmmword ptr [r9+240]; call xpe_ghash_mul; movups xmmword ptr [r9+288], xmm0
    mov eax, 3; mov ecx, 7; cmp qword ptr [rsp+96], 0; cmovne eax, ecx
    mov qword ptr [r9+336], rax

.Lxag_ready:
    mov r9, qword ptr [rsp+88]
    # J0 = IV12 || 0x00000001; tag_mask = AES(J0)
    mov rax, qword ptr [rsp+80]
    mov rcx, qword ptr [rax]; mov edx, dword ptr [rax+8]
    mov qword ptr [rsp+0], rcx; mov dword ptr [rsp+8], edx
    mov dword ptr [rsp+12], 0x01000000
    movups xmm0, xmmword ptr [rsp+0]
    mov rdi, r9; mov rsi, qword ptr [rsp+64]; call xpe_aes_enc1
    movups xmmword ptr [rsp+16], xmm0

    # GHASH AAD
    pxor xmm0, xmm0; movups xmmword ptr [rsp+32], xmm0
1:  cmp r12, 16; jb 2f
    mov r9, qword ptr [rsp+88]
    movups xmm0, xmmword ptr [rbx]; pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp+32]; pxor xmm0, xmm1
    movups xmm1, xmmword ptr [r9+240]; call xpe_ghash_mul
    movups xmmword ptr [rsp+32], xmm0
    add rbx, 16; sub r12, 16; jmp 1b
2:  test r12, r12; jz 3f
    lea rdi, [rsp+48]; xor esi, esi; mov edx, 16; call xpe_memset
    lea rdi, [rsp+48]; mov rsi, rbx; mov rdx, r12; call xpe_memcpy
    mov r9, qword ptr [rsp+88]
    movups xmm0, xmmword ptr [rsp+48]; pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp+32]; pxor xmm0, xmm1
    movups xmm1, xmmword ptr [r9+240]; call xpe_ghash_mul
    movups xmmword ptr [rsp+32], xmm0

3:  # 4-block pipelined CTR + 4-block aggregated PCLMULQDQ GHASH
    mov rbx, qword ptr [rbp+16]                     # in
    mov r12, qword ptr [rbp+24]                     # rem
    mov r13, qword ptr [rbp+32]                     # out
    mov r14, qword ptr [rbp+48]                     # is_dec
    mov r15d, 2                                     # ctr = 2
    movups xmm14, xmmword ptr [rsp+32]              # g_acc

.Lxag_4blk:
    cmp r12, 64; jb .Lxag_1blk
    movups xmm0, xmmword ptr [rsp+0]
    movaps xmm1, xmm0; movaps xmm2, xmm0; movaps xmm3, xmm0
    mov eax, r15d; bswap eax; pinsrd xmm0, eax, 3
    lea eax, [r15d+1]; bswap eax; pinsrd xmm1, eax, 3
    lea eax, [r15d+2]; bswap eax; pinsrd xmm2, eax, 3
    lea eax, [r15d+3]; bswap eax; pinsrd xmm3, eax, 3
    add r15d, 4
    mov rdi, qword ptr [rsp+88]; mov rsi, qword ptr [rsp+64]; call xpe_aes_enc4
    movups xmm10, xmmword ptr [rbx]
    movups xmm11, xmmword ptr [rbx+16]
    movups xmm12, xmmword ptr [rbx+32]
    movups xmm13, xmmword ptr [rbx+48]
    add rbx, 64
    pxor xmm0, xmm10; pxor xmm1, xmm11; pxor xmm2, xmm12; pxor xmm3, xmm13
    movups xmmword ptr [r13], xmm0
    movups xmmword ptr [r13+16], xmm1
    movups xmmword ptr [r13+32], xmm2
    movups xmmword ptr [r13+48], xmm3
    add r13, 64
    test r14, r14; jnz 4f
    movaps xmm10, xmm0; movaps xmm11, xmm1; movaps xmm12, xmm2; movaps xmm13, xmm3
4:  pshufb xmm10, xmm15; pxor xmm10, xmm14
    pshufb xmm11, xmm15; pshufb xmm12, xmm15; pshufb xmm13, xmm15
    mov r9, qword ptr [rsp+88]
    movups xmm0, xmmword ptr [r9+288]               # H4
    movaps xmm4, xmm10; pclmulqdq xmm4, xmm0, 0x00
    movaps xmm5, xmm10; pclmulqdq xmm5, xmm0, 0x11
    movaps xmm6, xmm10; pclmulqdq xmm6, xmm0, 0x01
    movaps xmm7, xmm10; pclmulqdq xmm7, xmm0, 0x10; pxor xmm6, xmm7

    movups xmm0, xmmword ptr [r9+272]               # H3
    movaps xmm7, xmm11; pclmulqdq xmm7, xmm0, 0x00; pxor xmm4, xmm7
    movaps xmm7, xmm11; pclmulqdq xmm7, xmm0, 0x11; pxor xmm5, xmm7
    movaps xmm7, xmm11; pclmulqdq xmm7, xmm0, 0x01; pxor xmm6, xmm7
    movaps xmm7, xmm11; pclmulqdq xmm7, xmm0, 0x10; pxor xmm6, xmm7

    movups xmm0, xmmword ptr [r9+256]               # H2
    movaps xmm7, xmm12; pclmulqdq xmm7, xmm0, 0x00; pxor xmm4, xmm7
    movaps xmm7, xmm12; pclmulqdq xmm7, xmm0, 0x11; pxor xmm5, xmm7
    movaps xmm7, xmm12; pclmulqdq xmm7, xmm0, 0x01; pxor xmm6, xmm7
    movaps xmm7, xmm12; pclmulqdq xmm7, xmm0, 0x10; pxor xmm6, xmm7

    movups xmm0, xmmword ptr [r9+240]               # H1
    movaps xmm7, xmm13; pclmulqdq xmm7, xmm0, 0x00; pxor xmm4, xmm7
    movaps xmm7, xmm13; pclmulqdq xmm7, xmm0, 0x11; pxor xmm5, xmm7
    movaps xmm7, xmm13; pclmulqdq xmm7, xmm0, 0x01; pxor xmm6, xmm7
    movaps xmm7, xmm13; pclmulqdq xmm7, xmm0, 0x10; pxor xmm6, xmm7

    movaps xmm7, xmm6; pslldq xmm7, 8; pxor xmm4, xmm7
    psrldq xmm6, 8; pxor xmm5, xmm6
    call xpe_ghash_reduce
    movaps xmm14, xmm4
    sub r12, 64; jmp .Lxag_4blk

.Lxag_1blk:
    movups xmmword ptr [rsp+32], xmm14
5:  cmp r12, 16; jb .Lxag_rem
    movups xmm0, xmmword ptr [rsp+0]
    mov eax, r15d; inc r15d; bswap eax; pinsrd xmm0, eax, 3
    mov rdi, qword ptr [rsp+88]; mov rsi, qword ptr [rsp+64]; call xpe_aes_enc1
    movups xmm10, xmmword ptr [rbx]; add rbx, 16
    pxor xmm0, xmm10; movups xmmword ptr [r13], xmm0; add r13, 16
    test r14, r14; jz 51f; movaps xmm0, xmm10
51: pshufb xmm0, xmm15
    mov r9, qword ptr [rsp+88]
    movups xmm1, xmmword ptr [rsp+32]; pxor xmm0, xmm1
    movups xmm1, xmmword ptr [r9+240]; call xpe_ghash_mul
    movups xmmword ptr [rsp+32], xmm0
    sub r12, 16; jmp 5b

.Lxag_rem:
    test r12, r12; jz .Lxag_fin
    movups xmm0, xmmword ptr [rsp+0]
    mov eax, r15d; bswap eax; pinsrd xmm0, eax, 3
    mov rdi, qword ptr [rsp+88]; mov rsi, qword ptr [rsp+64]; call xpe_aes_enc1
    movups xmmword ptr [rsp+0], xmm0
    lea rdi, [rsp+48]; xor esi, esi; mov edx, 16; call xpe_memset
    xor ecx, ecx
6:  cmp rcx, r12; jae 7f
    mov al, byte ptr [rbx+rcx]
    mov dl, al; xor dl, byte ptr [rsp+0+rcx]
    mov byte ptr [r13+rcx], dl
    test r14, r14; jnz 61f; mov al, dl
61: mov byte ptr [rsp+48+rcx], al
    inc rcx; jmp 6b
7:  mov r9, qword ptr [rsp+88]
    movups xmm0, xmmword ptr [rsp+48]; pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp+32]; pxor xmm0, xmm1
    movups xmm1, xmmword ptr [r9+240]; call xpe_ghash_mul
    movups xmmword ptr [rsp+32], xmm0

.Lxag_fin:
    mov rax, qword ptr [rsp+72]; shl rax, 3; bswap rax; mov qword ptr [rsp+48], rax
    mov rax, qword ptr [rbp+24]; shl rax, 3; bswap rax; mov qword ptr [rsp+56], rax
    mov r9, qword ptr [rsp+88]
    movups xmm0, xmmword ptr [rsp+48]; pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp+32]; pxor xmm0, xmm1
    movups xmm1, xmmword ptr [r9+240]; call xpe_ghash_mul
    pshufb xmm0, xmm15
    movups xmm1, xmmword ptr [rsp+16]; pxor xmm0, xmm1
    movups xmmword ptr [rsp+48], xmm0
    mov rax, qword ptr [rbp+40]                     # tag_ptr
    test r14, r14; jnz .Lxag_ver
    movups xmmword ptr [rax], xmm0
    mov rax, qword ptr [rbp+24]; jmp .Lxag_done
.Lxag_ver:
    lea rdi, [rsp+48]; mov rsi, rax; mov edx, 16; call xpe_ct_memcmp
    test eax, eax; jz 8f
    mov rdi, qword ptr [rbp+32]; xor esi, esi; mov rdx, qword ptr [rbp+24]; call xpe_memset
    mov rax, -1; jmp .Lxag_done
8:  mov rax, qword ptr [rbp+24]
.Lxag_done:
    add rsp, 168
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 3. SSLv3 MAC & TLS 1.0/1.1/DTLS 1.0 HMAC-SHA1 Helpers
# ============================================================================
# xtls_ssl3_mac(rdi=mac_key20, rsi=seq64, rdx=rtype, rcx=payload, r8=plen, r9=out20)
xtls_ssl3_mac:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 192
    # [rsp+0..19]: inner20, [rsp+32..111]: outer80, [rsp+128..]: locals
    mov qword ptr [rsp+128], rdi; mov qword ptr [rsp+136], rsi
    mov qword ptr [rsp+144], rdx; mov qword ptr [rsp+152], rcx
    mov qword ptr [rsp+160], r8;  mov qword ptr [rsp+168], r9
    lea rdi, [r8 + 80]; call r13; mov rbx, rax
    mov rdi, rbx; mov rsi, qword ptr [rsp+128]; mov edx, 20; call xpe_memcpy
    lea rdi, [rbx+20]; mov esi, 0x36; mov edx, 40; call xpe_memset
    mov rax, qword ptr [rsp+136]; bswap rax; mov qword ptr [rbx+60], rax
    mov al, byte ptr [rsp+144]; mov byte ptr [rbx+68], al
    mov ax, word ptr [rsp+160]; xchg al, ah; mov word ptr [rbx+69], ax
    lea rdi, [rbx+71]; mov rsi, qword ptr [rsp+152]; mov rdx, qword ptr [rsp+160]; call xpe_memcpy
    mov rdi, rbx; mov rsi, qword ptr [rsp+160]; add rsi, 71; mov rdx, rsp; call xpe_sha1_raw
    lea rdi, [rsp+32]; mov rsi, qword ptr [rsp+128]; mov edx, 20; call xpe_memcpy
    lea rdi, [rsp+52]; mov esi, 0x5c; mov edx, 40; call xpe_memset
    lea rdi, [rsp+92]; mov rsi, rsp; mov edx, 20; call xpe_memcpy
    lea rdi, [rsp+32]; mov esi, 80; mov rdx, qword ptr [rsp+168]; call xpe_sha1_raw
    add rsp, 192; pop r12; pop rbx; pop rbp; ret

# xtls_cbc_mac(rdi=mac_key20, rsi=seq64, rdx=rtype, rcx=ver16, r8=payload, r9=plen, [rsp+8]=out20)
xtls_cbc_mac:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 64
    mov qword ptr [rsp+0],  rdi; mov qword ptr [rsp+8],  rsi
    mov qword ptr [rsp+16], rdx; mov qword ptr [rsp+24], rcx
    mov qword ptr [rsp+32], r8;  mov qword ptr [rsp+40], r9
    lea rdi, [r9 + 16]; call r13; mov rbx, rax
    mov rax, qword ptr [rsp+8]; bswap rax; mov qword ptr [rbx+0], rax
    mov al, byte ptr [rsp+16]; mov byte ptr [rbx+8], al
    mov ax, word ptr [rsp+24]; xchg al, ah; mov word ptr [rbx+9], ax
    mov ax, word ptr [rsp+40]; xchg al, ah; mov word ptr [rbx+11], ax
    lea rdi, [rbx+13]; mov rsi, qword ptr [rsp+32]; mov rdx, qword ptr [rsp+40]; call xpe_memcpy
    mov rdi, qword ptr [rsp+0]; mov esi, 20; mov rdx, rbx
    mov rcx, qword ptr [rsp+40]; add rcx, 13
    mov r8, qword ptr [rbp+16]; call xpe_hmac_sha1_raw
    add rsp, 64; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 4. Unified 9-Version Record Sender:
#    xtls_send_record(rdi=conn, rsi=rtype, rdx=payload, rcx=plen) -> rax=0|-11|-1
# ============================================================================
# xtls_check_write_seq(rdi=conn) -> rax=0 ok, -1 wrap (H10)
xtls_check_write_seq:
    mov rax, qword ptr [rdi + XTLS_WRITE_SEQ]
    cmp qword ptr [rdi + XTLS_IS_DTLS], 0; jne 1f
    cmp rax, -1; je 8f
    xor eax, eax; ret
1:  mov rcx, 0xFFFFFFFFFFFF
    cmp rax, rcx; jae 8f
    xor eax, eax; ret
8:  mov rax, -1; ret

# xtls_dtls_replay_check(rdi=conn, rsi=epoch_seq64) -> rax=1 ok, 0 reject (H10: RFC 6347 §4.1.2.6)
xtls_dtls_replay_check:
    mov r8, rsi; shr r8, 48                         # epoch
    mov r9, 0xFFFFFFFFFFFF
    mov r10, rsi; and r10, r9                       # seq48
    cmp r10, r9; jae 8f                             # reject 48-bit wrap
    cmp r8, qword ptr [rdi + XTLS_READ_EPOCH]; jne 8f
    mov rax, qword ptr [rdi + XTLS_DTLS_REPLAY_MAX]
    test rax, rax; jz 7f
    cmp r8, qword ptr [rdi + XTLS_DTLS_REPLAY_EPOCH]; jne 7f
    dec rax                                         # max_seq
    cmp r10, rax; ja 7f
    sub rax, r10                                    # diff = max_seq - seq48
    cmp rax, 64; jae 8f
    mov rcx, rax
    mov rdx, qword ptr [rdi + XTLS_DTLS_REPLAY_MASK]
    shr rdx, cl
    test rdx, 1; jnz 8f
7:  mov eax, 1; ret
8:  xor eax, eax; ret

# xtls_dtls_replay_update(rdi=conn, rsi=epoch_seq64) — call ONLY after AEAD/MAC verification!
xtls_dtls_replay_update:
    mov r8, rsi; shr r8, 48                         # epoch
    mov r9, 0xFFFFFFFFFFFF
    mov r10, rsi; and r10, r9                       # seq48
    mov rax, qword ptr [rdi + XTLS_DTLS_REPLAY_MAX]
    test rax, rax; jz 1f
    cmp r8, qword ptr [rdi + XTLS_DTLS_REPLAY_EPOCH]; jne 1f
    dec rax                                         # max_seq
    cmp r10, rax; ja 2f
    sub rax, r10                                    # diff (< 64)
    mov rcx, rax; mov edx, 1; shl rdx, cl
    or qword ptr [rdi + XTLS_DTLS_REPLAY_MASK], rdx
    ret
2:  mov rcx, r10; sub rcx, rax                      # shift = seq48 - max_seq
    mov edx, 1
    cmp rcx, 64; jae 3f
    mov rdx, qword ptr [rdi + XTLS_DTLS_REPLAY_MASK]
    shl rdx, cl; or rdx, 1
3:  lea rax, [r10 + 1]
    mov qword ptr [rdi + XTLS_DTLS_REPLAY_MAX], rax
    mov qword ptr [rdi + XTLS_DTLS_REPLAY_MASK], rdx
    ret
1:  mov qword ptr [rdi + XTLS_DTLS_REPLAY_EPOCH], r8
    lea rax, [r10 + 1]
    mov qword ptr [rdi + XTLS_DTLS_REPLAY_MAX], rax
    mov qword ptr [rdi + XTLS_DTLS_REPLAY_MASK], 1
    ret

xtls_send_record:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 192
    # [rsp+0..15]: nonce12/iv16, [rsp+16..31]: aad13, [rsp+32..63]: mac/tag
    # [rsp+64]: rtype, [rsp+72]: payload, [rsp+80]: plen, [rsp+88..]: scratch
    mov rbx, rdi
    mov qword ptr [rsp+64], rsi
    mov qword ptr [rsp+72], rdx
    mov qword ptr [rsp+80], rcx
    # Flush any previously buffered partial non-blocking wire frame first (#156)
    cmp qword ptr [rbx+33056], 0; je 0f
    mov rdi, rbx; call xtls_io_flush_tx
    test rax, rax; js 9f
0:  mov rcx, qword ptr [rsp+80]
    lea rdi, [rcx + 128]
    cmp rdi, 18432; ja 01f
    lea r12, [rbx + 52288]; jmp 02f         # inline nb_tx_buf (zero alloc!)
01: call r13; test rax, rax; jz .Lxsr_err; mov r12, rax
02: mov rax, qword ptr [rbx+48]                     # neg_ver
    test qword ptr [rbx+96], 1; jnz .Lxsr_enc

    # --- PLAINTEXT ---
    cmp rax, 0x0002; je .Lxsr_plain_ssl2
    cmp qword ptr [rbx+24], 0; jne .Lxsr_plain_dtls
    mov ecx, 0x0303
    cmp eax, 0x0300; je 1f; cmp eax, 0x0301; je 1f; cmp eax, 0x0302; je 1f; jmp 2f
1:  mov ecx, eax
2:  mov dl, byte ptr [rsp+64]; mov byte ptr [r12+0], dl
    xchg cl, ch; mov word ptr [r12+1], cx; xchg cl, ch
    mov rdx, qword ptr [rsp+80]; xchg dl, dh; mov word ptr [r12+3], dx; xchg dl, dh
    lea rdi, [r12+5]; mov rsi, qword ptr [rsp+72]; mov rdx, qword ptr [rsp+80]; call xpe_memcpy
    mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+80]; add rdx, 5
    call xtls_io_write_all; test rax, rax; js 9f; jmp .Lxsr_ok

.Lxsr_plain_ssl2:
    mov rdx, qword ptr [rsp+80]; or edx, 0x8000
    xchg dl, dh; mov word ptr [r12+0], dx; xchg dl, dh
    lea rdi, [r12+2]; mov rsi, qword ptr [rsp+72]; mov rdx, qword ptr [rsp+80]; call xpe_memcpy
    mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+80]; add rdx, 2
    call xtls_io_write_all; test rax, rax; js 9f; jmp .Lxsr_ok

.Lxsr_plain_dtls:
    mov rdi, rbx; call xtls_check_write_seq; test rax, rax; js .Lxsr_err
    mov rax, qword ptr [rbx+48]
    mov ecx, 0xFEFD
    test eax, eax; cmovz eax, ecx
    cmp eax, 0xFEFC; cmove eax, ecx
    mov dl, byte ptr [rsp+64]; mov byte ptr [r12+0], dl
    xchg al, ah; mov word ptr [r12+1], ax; xchg al, ah
    mov rcx, qword ptr [rbx+80]; shl rcx, 48
    mov rax, qword ptr [rbx+64]; inc qword ptr [rbx+64]
    or rax, rcx; bswap rax; mov qword ptr [r12+3], rax
    mov rdx, qword ptr [rsp+80]; xchg dl, dh; mov word ptr [r12+11], dx; xchg dl, dh
    lea rdi, [r12+13]; mov rsi, qword ptr [rsp+72]; mov rdx, qword ptr [rsp+80]; call xpe_memcpy
    mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+80]; add rdx, 13
    call xtls_io_write_all; test rax, rax; js 9f; jmp .Lxsr_ok

    # --- ENCRYPTED (ALL 9 VERSIONS!) ---
.Lxsr_enc:
    mov rdi, rbx; call xtls_check_write_seq; test rax, rax; js .Lxsr_err
    mov rax, qword ptr [rbx+48]
    cmp eax, 0x0304; je .Lxsr_enc_tls13
    cmp eax, 0xFEFC; je .Lxsr_enc_tls13
    cmp eax, 0x0303; je .Lxsr_enc_tls12
    cmp eax, 0xFEFD; je .Lxsr_enc_tls12
    cmp eax, 0x0300; je .Lxsr_enc_ssl3
    cmp eax, 0x0002; je .Lxsr_enc_ssl2
    jmp .Lxsr_enc_cbc

.Lxsr_enc_tls13:
    mov rcx, qword ptr [rsp+80]                     # plen
    inc rcx; mov qword ptr [rsp+96], rcx            # inner_len = plen+1
    lea rdx, [rcx + 16]; mov qword ptr [rsp+104], rdx # ct_with_tag
    mov rax, qword ptr [rbx+64]; inc qword ptr [rbx+64]
    cmp qword ptr [rbx+24], 0; je 1f
    mov r8, qword ptr [rbx+80]; shl r8, 48; or rax, r8
1:  mov r8, qword ptr [rbx+288]
    mov qword ptr [rsp+0], r8; mov r8d, dword ptr [rbx+296]; mov dword ptr [rsp+8], r8d
    bswap rax; xor qword ptr [rsp+4], rax           # nonce12 at [rsp+0..11]
    cmp qword ptr [rbx+24], 0; jne 2f
    mov byte ptr [r12+0], 0x17; mov byte ptr [r12+1], 0x03; mov byte ptr [r12+2], 0x03
    xchg dl, dh; mov word ptr [r12+3], dx; xchg dl, dh
    mov qword ptr [rsp+112], 5; jmp 3f
2:  mov byte ptr [r12+0], 0x17; mov byte ptr [r12+1], 0xFE; mov byte ptr [r12+2], 0xFC
    mov qword ptr [r12+3], rax
    xchg dl, dh; mov word ptr [r12+11], dx; xchg dl, dh
    mov qword ptr [rsp+112], 13
3:  # Copy payload + 1-byte inner content type directly into [r12 + hdr_len] and encrypt in place (#687)
    mov r9, qword ptr [rsp+112]                     # hdr_len
    lea rdi, [r12 + r9]                             # in_out = frame + hdr_len
    mov rsi, qword ptr [rsp+72]                     # payload
    mov rdx, qword ptr [rsp+80]                     # plen
    call xpe_memcpy
    mov r9, qword ptr [rsp+112]                     # hdr_len
    lea r10, [r12 + r9]                             # in_out = frame + hdr_len
    mov rcx, qword ptr [rsp+80]                     # plen
    mov al, byte ptr [rsp+64]; mov byte ptr [r10 + rcx], al # append inner content type
    mov r11, qword ptr [rsp+96]                     # inner_len = plen+1
    lea rax, [r10 + r11]                            # tag16
    mov rdx, rsp                                    # nonce12
    sub rsp, 48
    mov qword ptr [rsp+0],  r10                     # in  = frame + hdr_len (in-place!)
    mov qword ptr [rsp+8],  r11                     # in_len
    mov qword ptr [rsp+16], r10                     # out = frame + hdr_len (in-place!)
    mov qword ptr [rsp+24], rax                     # tag16
    mov qword ptr [rsp+32], 0                       # is_dec = 0
    cmp qword ptr [rbx+56], 0x1303; je 4f
    lea rdi, [rbx+224]; xor esi, esi; mov rcx, r12; mov r8, r9
    lea r9, [rbx+33088]                             # write_aes_ctx (#538)
    call xtls_aes_gcm_cached; jmp 5f
4:  lea rdi, [rbx+224]; mov rsi, rdx; mov rdx, r12; mov rcx, r9
    call xpe_chacha_poly_raw
5:  add rsp, 48
    test rax, rax; js .Lxsr_err
    mov rdi, rbx; mov rsi, r12
    mov rdx, qword ptr [rsp+112]; add rdx, qword ptr [rsp+104]
    call xtls_io_write_all; test rax, rax; js 9f; jmp .Lxsr_ok

.Lxsr_enc_tls12:
    mov rax, qword ptr [rbx+64]; inc qword ptr [rbx+64]
    cmp qword ptr [rbx+24], 0; je 1f
    mov r8, qword ptr [rbx+80]; shl r8, 48; or rax, r8
1:  bswap rax                                       # seq64BE
    mov r8d, dword ptr [rbx+288]; mov dword ptr [rsp+0], r8d
    mov qword ptr [rsp+4], rax                      # nonce12 at [rsp+0..11]
    mov qword ptr [rsp+16], rax                     # AAD13 at [rsp+16..28]
    mov dl, byte ptr [rsp+64]; mov byte ptr [rsp+24], dl
    mov r8, qword ptr [rbx+48]
    mov eax, r8d; xchg al, ah; mov word ptr [rsp+25], ax; xchg al, ah
    mov rdx, qword ptr [rsp+80]; xchg dl, dh; mov word ptr [rsp+27], dx; xchg dl, dh
    mov rax, qword ptr [rsp+4]                      # explicit_nonce8
    lea r9, [rdx + 24]                              # rec_len = plen+24
    cmp qword ptr [rbx+24], 0; jne 2f
    mov cl, byte ptr [rsp+64]; mov byte ptr [r12+0], cl
    mov byte ptr [r12+1], 0x03; mov byte ptr [r12+2], 0x03
    mov eax, r9d; xchg al, ah; mov word ptr [r12+3], ax; xchg al, ah
    mov qword ptr [rsp+112], 5; jmp 3f
2:  mov cl, byte ptr [rsp+64]; mov byte ptr [r12+0], cl
    mov byte ptr [r12+1], 0xFE; mov byte ptr [r12+2], 0xFD
    mov qword ptr [r12+3], rax
    mov eax, r9d; xchg al, ah; mov word ptr [r12+11], ax; xchg al, ah
    mov qword ptr [rsp+112], 13
3:  mov r9, qword ptr [rsp+112]
    mov rax, qword ptr [rsp+4]; mov qword ptr [r12+r9], rax
    lea r10, [r12 + r9 + 8]                         # out
    mov r11, qword ptr [rsp+80]                     # plen
    lea rax, [r10 + r11]                            # tag16
    mov rdx, rsp; lea rcx, [rsp+16]
    sub rsp, 48
    mov r8, qword ptr [rsp+48+72]; mov qword ptr [rsp+0], r8
    mov qword ptr [rsp+8], r11
    mov qword ptr [rsp+16], r10
    mov qword ptr [rsp+24], rax
    mov qword ptr [rsp+32], 0
    lea rdi, [rbx+224]; xor esi, esi; mov r8d, 13
    lea r9, [rbx+33088]                             # write_aes_ctx (#538)
    call xtls_aes_gcm_cached
    add rsp, 48
    test rax, rax; js .Lxsr_err
    mov rdi, rbx; mov rsi, r12
    mov rdx, qword ptr [rsp+112]; add rdx, qword ptr [rsp+80]; add rdx, 24
    call xtls_io_write_all; test rax, rax; js 9f; jmp .Lxsr_ok

.Lxsr_enc_cbc:
    mov rax, qword ptr [rbx+64]; inc qword ptr [rbx+64]
    cmp qword ptr [rbx+24], 0; je 1f
    mov r8, qword ptr [rbx+80]; shl r8, 48; or rax, r8
1:  mov qword ptr [rsp+88], rax                     # seq64
    lea rdi, [rbx+320]; mov rsi, rax; mov rdx, qword ptr [rsp+64]
    mov rcx, qword ptr [rbx+48]; mov r8, qword ptr [rsp+72]; mov r9, qword ptr [rsp+80]
    lea rax, [rsp+32]; push rax; call xtls_cbc_mac; add rsp, 8
    mov rax, qword ptr [rsp+80]; add rax, 20
    mov rcx, rax; and rcx, 15; mov edx, 16; sub rdx, rcx # pad_bytes = 1..16
    add rax, rdx
    mov qword ptr [rsp+96],  rax                    # cbc_len
    mov qword ptr [rsp+104], rdx                    # pad_bytes
    lea rdi, [rax + 32]; call r13; mov qword ptr [rsp+112], rax # pt_pad
    mov rdi, rax; mov rsi, qword ptr [rsp+72]; mov rdx, qword ptr [rsp+80]; call xpe_memcpy
    mov rdi, qword ptr [rsp+112]; add rdi, qword ptr [rsp+80]
    lea rsi, [rsp+32]; mov edx, 20; call xpe_memcpy
    mov rdi, qword ptr [rsp+112]; add rdi, qword ptr [rsp+80]; add rdi, 20
    mov rdx, qword ptr [rsp+104]; lea esi, [rdx - 1]; call xpe_memset
    cmp qword ptr [rbx+48], 0x0301; je 2f
    mov rdi, rsp; mov esi, 16; call xpe_getrandom
    test rax, rax; jnz .Lxsr_err
    mov qword ptr [rsp+120], 16; jmp 3f
2:  mov qword ptr [rsp+120], 0
3:  mov r9, qword ptr [rsp+96]; add r9, qword ptr [rsp+120] # rec_body_len
    cmp qword ptr [rbx+24], 0; jne 4f
    mov cl, byte ptr [rsp+64]; mov byte ptr [r12+0], cl
    mov rax, qword ptr [rbx+48]; xchg al, ah; mov word ptr [r12+1], ax; xchg al, ah
    mov eax, r9d; xchg al, ah; mov word ptr [r12+3], ax; xchg al, ah
    mov qword ptr [rsp+128], 5; jmp 5f
4:  mov cl, byte ptr [rsp+64]; mov byte ptr [r12+0], cl
    mov byte ptr [r12+1], 0xFE; mov byte ptr [r12+2], 0xFF
    mov rax, qword ptr [rsp+88]; bswap rax; mov qword ptr [r12+3], rax
    mov eax, r9d; xchg al, ah; mov word ptr [r12+11], ax; xchg al, ah
    mov qword ptr [rsp+128], 13
5:  cmp qword ptr [rsp+120], 0; je 6f
    mov rdi, r12; add rdi, qword ptr [rsp+128]; mov rsi, rsp; mov edx, 16; call xpe_memcpy
    mov rdx, rsp; jmp 7f
6:  lea rdx, [rbx+288]
7:  mov r8, r12; add r8, qword ptr [rsp+128]; add r8, qword ptr [rsp+120]
    lea rdi, [rbx+224]; xor esi, esi
    mov rcx, qword ptr [rsp+112]; mov r9, qword ptr [rsp+96]
    lea rax, [rbx+33088]; push rax; push 0; call xpe_aes_cbc_cached; add rsp, 16
    mov rdi, rbx; mov rsi, r12
    mov rdx, qword ptr [rsp+128]; add rdx, qword ptr [rsp+120]; add rdx, qword ptr [rsp+96]
    call xtls_io_write_all; test rax, rax; js 9f; jmp .Lxsr_ok

.Lxsr_enc_ssl3:
    mov rax, qword ptr [rbx+64]; inc qword ptr [rbx+64]
    lea rdi, [rbx+320]; mov rsi, rax; mov rdx, qword ptr [rsp+64]
    mov rcx, qword ptr [rsp+72]; mov r8, qword ptr [rsp+80]; lea r9, [rsp+32]
    call xtls_ssl3_mac
    mov r9, qword ptr [rsp+80]; add r9, 20
    mov cl, byte ptr [rsp+64]; mov byte ptr [r12+0], cl
    mov byte ptr [r12+1], 0x03; mov byte ptr [r12+2], 0x00
    mov eax, r9d; xchg al, ah; mov word ptr [r12+3], ax; xchg al, ah
    lea rdi, [r12+5]; mov rsi, qword ptr [rsp+72]; mov rdx, qword ptr [rsp+80]; call xpe_memcpy
    lea rdi, [r12+5]; add rdi, qword ptr [rsp+80]; lea rsi, [rsp+32]; mov edx, 20; call xpe_memcpy
    lea rdi, [rbx+384]; lea rsi, [r12+5]; mov rdx, rsi
    mov rcx, qword ptr [rsp+80]; add rcx, 20; call xpe_rc4_crypt
    mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+80]; add rdx, 25
    call xtls_io_write_all; test rax, rax; js 9f; jmp .Lxsr_ok

.Lxsr_enc_ssl2:
    mov rax, qword ptr [rbx+64]; inc qword ptr [rbx+64]; mov qword ptr [rsp+88], rax
    mov rdi, qword ptr [rsp+80]; add rdi, 32; call r13; mov qword ptr [rsp+96], rax
    mov rdi, rax; lea rsi, [rbx+224]; mov edx, 16; call xpe_memcpy
    mov rdi, qword ptr [rsp+96]; add rdi, 16; mov rsi, qword ptr [rsp+72]; mov rdx, qword ptr [rsp+80]; call xpe_memcpy
    mov eax, dword ptr [rsp+88]; bswap eax
    mov rcx, qword ptr [rsp+96]; add rcx, 16; add rcx, qword ptr [rsp+80]
    mov dword ptr [rcx], eax
    mov rdi, qword ptr [rsp+96]; mov rsi, qword ptr [rsp+80]; add rsi, 20; lea rdx, [rsp+32]; call xpe_md5_raw
    mov rax, qword ptr [rsp+80]; add eax, 16; or eax, 0x8000
    xchg al, ah; mov word ptr [r12+0], ax; xchg al, ah
    lea rdi, [r12+2]; lea rsi, [rsp+32]; mov edx, 16; call xpe_memcpy
    lea rdi, [r12+18]; mov rsi, qword ptr [rsp+72]; mov rdx, qword ptr [rsp+80]; call xpe_memcpy
    lea rdi, [rbx+384]; lea rsi, [r12+2]; mov rdx, rsi
    mov rcx, qword ptr [rsp+80]; add rcx, 16; call xpe_rc4_crypt
    mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+80]; add rdx, 18
    call xtls_io_write_all; test rax, rax; js 9f

.Lxsr_ok:
    xor eax, eax; jmp 9f
.Lxsr_err:
    mov rax, -1
9:  add rsp, 192; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 5. Unified 9-Version Record Receiver (Resumable Non-Blocking TCP + DTLS, #156/#538/#557):
#    xtls_recv_record(rdi=conn, rsi=out_buf, rdx=max_len) -> rax=plen|-11|-222|-220|-1, rdx=rtype
# ============================================================================
xtls_recv_record:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 224
    # [rsp+0..15]: nonce12/iv16, [rsp+16..31]: hdr13, [rsp+32..63]: mac/tag
    # [rsp+64..79]: aad13, [rsp+80]: out_buf, [rsp+88]: max_len, [rsp+96]: rtype
    # [rsp+104]: rec_len, [rsp+112]: hdr_len, [rsp+120..]: scratch
    mov rbx, rdi
    mov qword ptr [rsp+80], rsi
    mov qword ptr [rsp+88], rdx
    mov qword ptr [rsp+144], 0                      # ccs_cnt = 0 (H10: bound CCS loop)

.Lxrr_again:
    cmp qword ptr [rbx+24], 0; jne .Lxrr_read_dtls
    cmp qword ptr [rbx+48], 0x0002; je .Lxrr_read_ssl2

    # Single-read buffered TCP record reader (#156, #687):
    # Ensure 5-byte TLS/SSL3 header is buffered without advancing pos yet.
    mov rdi, rbx; mov esi, 5; call xtls_tcp_ensure
    cmp rax, -11; je .Lxrr_eagain
    test rax, rax; js .Lxrr_err
    mov r8, qword ptr [rbx+32992]           # raw_rx_ptr
    mov r9, qword ptr [rbx+33008]           # raw_rx_pos
    lea r10, [r8+r9]
    movzx eax, byte ptr [r10+0]
    mov qword ptr [rsp+96], rax             # rtype
    movzx eax, byte ptr [r10+3]; shl eax, 8
    movzx ecx, byte ptr [r10+4]; or eax, ecx
    cmp eax, 18432; ja .Lxrr_ovf
    mov qword ptr [rsp+104], rax            # rec_len
    # Ensure full (5 + rec_len) bytes are buffered (0 syscalls if already arrived!)
    mov rdi, rbx; lea rsi, [rax+5]; call xtls_tcp_ensure
    cmp rax, -11; je .Lxrr_eagain
    test rax, rax; js .Lxrr_err
    # Re-fetch raw_rx_ptr/pos/len (xtls_tcp_ensure may have compacted raw_rx_buf!)
    mov r8, qword ptr [rbx+32992]
    mov r9, qword ptr [rbx+33008]
    mov r10, qword ptr [rbx+33000]          # raw_rx_len
    lea r11, [r8+r9]
    mov eax, dword ptr [r11+0]; mov dword ptr [rsp+16], eax
    mov al, byte ptr [r11+4];   mov byte ptr [rsp+20], al
    lea r12, [r11+5]                        # raw body in raw_rx_buf (zero copy!)
    mov rax, qword ptr [rsp+104]
    lea r9, [r9+rax+5]
    cmp r9, r10; jb 1f
    mov qword ptr [rbx+33000], 0
    mov qword ptr [rbx+33008], 0
    jmp 2f
1:  mov qword ptr [rbx+33008], r9
2:  mov qword ptr [rsp+112], 5              # hdr_len = 5
    jmp .Lxrr_have

.Lxrr_read_ssl2:
    mov rdi, rbx; mov esi, 2; call xtls_tcp_ensure
    cmp rax, -11; je .Lxrr_eagain
    test rax, rax; js .Lxrr_err
    mov r8, qword ptr [rbx+32992]
    mov r9, qword ptr [rbx+33008]
    lea r10, [r8+r9]
    movzx eax, byte ptr [r10+0]; and eax, 0x7F; shl eax, 8
    movzx ecx, byte ptr [r10+1]; or eax, ecx
    cmp eax, 16384; ja .Lxrr_ovf
    mov qword ptr [rsp+104], rax            # rec_len
    mov rdi, rbx; lea rsi, [rax+2]; call xtls_tcp_ensure
    cmp rax, -11; je .Lxrr_eagain
    test rax, rax; js .Lxrr_err
    mov r8, qword ptr [rbx+32992]
    mov r9, qword ptr [rbx+33008]
    mov r10, qword ptr [rbx+33000]
    lea r12, [r8+r9+2]
    mov rax, qword ptr [rsp+104]
    lea r9, [r9+rax+2]
    cmp r9, r10; jb 3f
    mov qword ptr [rbx+33000], 0
    mov qword ptr [rbx+33008], 0
    jmp 4f
3:  mov qword ptr [rbx+33008], r9
4:  mov qword ptr [rsp+96], 0x17            # rtype = app_data
    mov qword ptr [rsp+112], 2              # hdr_len = 2
    jmp .Lxrr_have

.Lxrr_eagain:
    mov rax, -11; xor edx, edx; jmp 9f

.Lxrr_read_dtls:
    # Multi-record UDP datagram reader using conn+28792 (udp_len), +28800 (udp_pos), +28808 (udp_buf[4080B])
    mov rax, qword ptr [rbx+28792]; mov rcx, qword ptr [rbx+28800]
    mov rdx, rax; sub rdx, rcx
    cmp rdx, 13; jae 1f
    mov rdi, rbx; lea rsi, [rbx+28808]; mov edx, 4080; call xtls_io_udp_recv
    cmp rax, -11; je .Lxrr_eagain
    cmp rax, 13; jl .Lxrr_err
    mov qword ptr [rbx+28792], rax; mov qword ptr [rbx+28800], 0
    xor ecx, ecx
1:  lea r12, [rbx+28808+rcx]
    push rax; push rcx
    lea rdi, [rsp+16+16]; mov rsi, r12; mov edx, 13; call xpe_memcpy
    pop rcx; pop rax
    movzx edx, byte ptr [rsp+16]; mov qword ptr [rsp+96], rdx
    movzx edx, byte ptr [rsp+27]; shl edx, 8
    movzx r8d, byte ptr [rsp+28]; or edx, r8d
    cmp edx, 18432; ja .Lxrr_ovf
    mov qword ptr [rsp+104], rdx
    lea r8, [rcx + rdx + 13]
    cmp r8, rax; ja .Lxrr_err
    cmp r8, rax; jb 2f
    mov qword ptr [rbx+28792], 0; mov qword ptr [rbx+28800], 0; jmp 3f
2:  mov qword ptr [rbx+28800], r8
3:  lea rdi, [rbx+33856]; lea rsi, [r12+13]; mov rdx, qword ptr [rsp+104]; call xpe_memcpy
    lea r12, [rbx+33856]
    mov qword ptr [rsp+112], 13

.Lxrr_have:
    test qword ptr [rbx+96], 2; jnz .Lxrr_dec
    mov rdx, qword ptr [rsp+104]; cmp rdx, qword ptr [rsp+88]; ja .Lxrr_ovf
    mov rdi, qword ptr [rsp+80]; mov rsi, r12; call xpe_memcpy
    mov rax, qword ptr [rsp+104]; mov rdx, qword ptr [rsp+96]; jmp 9f

.Lxrr_dec:
    mov rax, qword ptr [rbx+48]
    cmp eax, 0x0304; je 1f; cmp eax, 0xFEFC; jne 2f
1:  cmp qword ptr [rsp+96], 0x14; jne .Lxrr_dec_tls13
    inc qword ptr [rsp+144]
    cmp qword ptr [rsp+144], 2; ja .Lxrr_unexp
    jmp .Lxrr_again
2:  cmp eax, 0x0303; je .Lxrr_dec_tls12
    cmp eax, 0xFEFD; je .Lxrr_dec_tls12
    cmp eax, 0x0300; je .Lxrr_dec_ssl3
    cmp eax, 0x0002; je .Lxrr_dec_ssl2
    jmp .Lxrr_dec_cbc

.Lxrr_dec_tls13:
    mov r11, qword ptr [rsp+104]; cmp r11, 17; jb .Lxrr_mac_err
    sub r11, 16; cmp r11, qword ptr [rsp+88]; ja .Lxrr_ovf
    cmp qword ptr [rbx+24], 0; jne 10f
    mov rax, qword ptr [rbx+72]
    cmp rax, -1; je .Lxrr_mac_err                   # guard 64-bit seq wrap (H10)
    inc qword ptr [rbx+72]; jmp 1f
10: mov rax, qword ptr [rsp+19]; bswap rax
    mov qword ptr [rsp+152], rax
    mov rdi, rbx; mov rsi, rax; call xtls_dtls_replay_check
    test eax, eax; jz .Lxrr_mac_err
    mov rax, qword ptr [rsp+152]
    mov r11, qword ptr [rsp+104]; sub r11, 16
1:  mov r8, qword ptr [rbx+304]; mov qword ptr [rsp+0], r8
    mov r8d, dword ptr [rbx+312]; mov dword ptr [rsp+8], r8d
    bswap rax; xor qword ptr [rsp+4], rax
    lea rax, [r12 + r11]                            # tag16
    mov r9, qword ptr [rsp+112]                     # hdr_len
    mov rdx, rsp; lea rcx, [rsp+16]
    sub rsp, 48
    mov qword ptr [rsp+0],  r12
    mov qword ptr [rsp+8],  r11
    mov r8, qword ptr [rsp+48+80]; mov qword ptr [rsp+16], r8
    mov qword ptr [rsp+24], rax
    mov qword ptr [rsp+32], 1
    cmp qword ptr [rbx+56], 0x1303; je 2f
    lea rdi, [rbx+256]; xor esi, esi; mov r8, r9
    lea r9, [rbx+33472]                             # read_aes_ctx (#538)
    call xtls_aes_gcm_cached; jmp 3f
2:  lea rdi, [rbx+256]; mov rsi, rdx; mov rdx, rcx; mov rcx, r9
    call xpe_chacha_poly_raw
3:  add rsp, 48
    test rax, rax; js .Lxrr_mac_err
    cmp qword ptr [rbx+24], 0; je 40f
    mov qword ptr [rsp+160], rax
    mov rdi, rbx; mov rsi, qword ptr [rsp+152]; call xtls_dtls_replay_update
    mov rax, qword ptr [rsp+160]
40: mov rcx, qword ptr [rsp+80]
4:  test rax, rax; jz 41f
    dec rax
    movzx edx, byte ptr [rcx+rax]
    test edx, edx; jz 4b
    jmp 9f
41: mov rdi, qword ptr [rsp+80]; xor esi, esi
    mov rdx, qword ptr [rsp+104]; sub rdx, 16; call xpe_memset
    jmp .Lxrr_mac_err

.Lxrr_dec_tls12:
    mov r11, qword ptr [rsp+104]; cmp r11, 24; jb .Lxrr_mac_err
    sub r11, 24; cmp r11, qword ptr [rsp+88]; ja .Lxrr_ovf
    cmp qword ptr [rbx+24], 0; jne 10f
    mov rax, qword ptr [rbx+72]
    cmp rax, -1; je .Lxrr_mac_err                   # guard 64-bit seq wrap (H10)
    inc qword ptr [rbx+72]; jmp 1f
10: mov rax, qword ptr [rsp+19]; bswap rax
    mov qword ptr [rsp+152], rax
    mov rdi, rbx; mov rsi, rax; call xtls_dtls_replay_check
    test eax, eax; jz .Lxrr_mac_err
    mov rax, qword ptr [rsp+152]
    mov r11, qword ptr [rsp+104]; sub r11, 24
1:  mov r8d, dword ptr [rbx+304]; mov dword ptr [rsp+0], r8d
    mov r8, qword ptr [r12+0]; mov qword ptr [rsp+4], r8
    bswap rax; mov qword ptr [rsp+64], rax          # AAD13 at [rsp+64..76]
    mov cl, byte ptr [rsp+96]; mov byte ptr [rsp+72], cl
    mov rax, qword ptr [rbx+48]; xchg al, ah; mov word ptr [rsp+73], ax; xchg al, ah
    mov eax, r11d; xchg al, ah; mov word ptr [rsp+75], ax; xchg al, ah
    lea r9, [r12+8]; lea rax, [r9 + r11]            # ct, tag16
    mov rdx, rsp; lea rcx, [rsp+64]
    sub rsp, 48
    mov qword ptr [rsp+0],  r9
    mov qword ptr [rsp+8],  r11
    mov r8, qword ptr [rsp+48+80]; mov qword ptr [rsp+16], r8
    mov qword ptr [rsp+24], rax
    mov qword ptr [rsp+32], 1
    lea rdi, [rbx+256]; xor esi, esi; mov r8d, 13
    lea r9, [rbx+33472]                             # read_aes_ctx (#538)
    call xtls_aes_gcm_cached
    add rsp, 48
    test rax, rax; js .Lxrr_mac_err
    cmp qword ptr [rbx+24], 0; je 11f
    mov qword ptr [rsp+160], rax
    mov rdi, rbx; mov rsi, qword ptr [rsp+152]; call xtls_dtls_replay_update
    mov rax, qword ptr [rsp+160]
11: mov rdx, qword ptr [rsp+96]; jmp 9f

.Lxrr_dec_cbc:
    cmp qword ptr [rbx+24], 0; jne 10f
    mov rax, qword ptr [rbx+72]
    cmp rax, -1; je .Lxrr_mac_err                   # guard 64-bit seq wrap (H10)
    inc qword ptr [rbx+72]; jmp 1f
10: mov rax, qword ptr [rsp+19]; bswap rax
    mov qword ptr [rsp+152], rax
    mov rdi, rbx; mov rsi, rax; call xtls_dtls_replay_check
    test eax, eax; jz .Lxrr_mac_err
    mov rax, qword ptr [rsp+152]
1:  mov qword ptr [rsp+120], rax                    # seq64
    cmp qword ptr [rbx+48], 0x0301; je 2f
    cmp qword ptr [rsp+104], 48; jb .Lxrr_mac_err
    mov rdi, rsp; mov rsi, r12; mov edx, 16; call xpe_memcpy
    add r12, 16; sub qword ptr [rsp+104], 16
    mov rdx, rsp; jmp 3f
2:  cmp qword ptr [rsp+104], 32; jb .Lxrr_mac_err
    lea rdx, [rbx+304]
3:  mov r9, qword ptr [rsp+104]
    test r9, 15; jnz .Lxrr_mac_err
    cmp r9, qword ptr [rsp+88]; ja .Lxrr_ovf
    mov qword ptr [rsp+168], r9                     # save cbc_total_len for zero-on-fail (H7)
    lea rdi, [rbx+256]; xor esi, esi
    mov rcx, r12; mov r8, qword ptr [rsp+80]
    lea rax, [rbx+33472]; push rax; push 1; call xpe_aes_cbc_cached; add rsp, 16
    # H7: Constant-time full padding validation + unconditional HMAC + zero output on fail
    mov r9, qword ptr [rsp+168]                     # cbc_len (>= 32)
    mov r10, qword ptr [rsp+80]                     # out_buf
    movzx eax, byte ptr [r10 + r9 - 1]              # pad_val (0..255)
    lea rcx, [rax + 21]                             # pad_val + 1 + 20
    xor r8d, r8d
    cmp rcx, r9; seta r8b                           # pad_err = (pad_val + 21 > cbc_len) ? 1 : 0
    mov rdx, r9; sub rdx, rcx
    xor esi, esi
    cmp rcx, r9; cmova rdx, rsi                     # eff_pt_len = valid ? (cbc_len - pad_val - 21) : 0
    mov qword ptr [rsp+176], rdx
    # Constant-time scan over min(256, cbc_len) trailing bytes
    mov r11d, 256
    cmp r9, r11; cmovb r11, r9                      # scan_len = min(256, cbc_len)
    xor ecx, ecx                                    # k = 0..scan_len-1
.Lxcbc_pad_lp:
    cmp rcx, r11; jae .Lxcbc_pad_done
    mov rdx, r9; dec rdx; sub rdx, rcx              # idx = cbc_len - 1 - k
    movzx esi, byte ptr [r10 + rdx]
    xor esi, eax                                    # b ^ pad_val
    cmp rcx, rax; setbe dl; neg dl; movzx edx, dl   # mask = (k <= pad_val) ? 0xFF : 0
    and esi, edx
    or r8d, esi
    inc rcx; jmp .Lxcbc_pad_lp
.Lxcbc_pad_done:
    mov qword ptr [rsp+160], r8                     # save pad_err
    # Always compute HMAC over clamped eff_pt_len (never branch before HMAC!)
    lea rdi, [rbx+352]; mov rsi, qword ptr [rsp+120]; mov rdx, qword ptr [rsp+96]
    mov rcx, qword ptr [rbx+48]; mov r8, r10; mov r9, qword ptr [rsp+176]
    lea rax, [rsp+32]; push rax; call xtls_cbc_mac; add rsp, 8
    lea rdi, [rsp+32]; mov rsi, qword ptr [rsp+80]; add rsi, qword ptr [rsp+176]
    mov edx, 20; call xpe_ct_memcmp
    or rax, qword ptr [rsp+160]
    test rax, rax; jnz .Lxcbc_fail_zero
    cmp qword ptr [rbx+24], 0; je 12f
    mov rdi, rbx; mov rsi, qword ptr [rsp+152]; call xtls_dtls_replay_update
12: mov rax, qword ptr [rsp+176]; mov rdx, qword ptr [rsp+96]; jmp 9f
.Lxcbc_fail_zero:
    mov rdi, qword ptr [rsp+80]; xor esi, esi; mov rdx, qword ptr [rsp+168]
    call xpe_memset
    jmp .Lxrr_mac_err

.Lxrr_dec_ssl3:
    mov r11, qword ptr [rsp+104]; cmp r11, 20; jb .Lxrr_mac_err
    sub r11, 20; cmp r11, qword ptr [rsp+88]; ja .Lxrr_ovf
    mov qword ptr [rsp+120], r11
    lea rdi, [rbx+656]; mov rsi, r12; mov rdx, r12; mov rcx, qword ptr [rsp+104]; call xpe_rc4_crypt
    mov rax, qword ptr [rbx+72]; inc qword ptr [rbx+72]
    lea rdi, [rbx+352]; mov rsi, rax; mov rdx, qword ptr [rsp+96]
    mov rcx, r12; mov r8, qword ptr [rsp+120]; lea r9, [rsp+32]; call xtls_ssl3_mac
    lea rdi, [rsp+32]; mov rsi, r12; add rsi, qword ptr [rsp+120]; mov edx, 20; call xpe_ct_memcmp
    test eax, eax; jnz .Lxrr_mac_err
    mov rdi, qword ptr [rsp+80]; mov rsi, r12; mov rdx, qword ptr [rsp+120]; call xpe_memcpy
    mov rax, qword ptr [rsp+120]; mov rdx, qword ptr [rsp+96]; jmp 9f

.Lxrr_dec_ssl2:
    mov r11, qword ptr [rsp+104]; cmp r11, 16; jb .Lxrr_mac_err
    sub r11, 16; cmp r11, qword ptr [rsp+88]; ja .Lxrr_ovf
    mov qword ptr [rsp+120], r11
    lea rdi, [rbx+656]; mov rsi, r12; mov rdx, r12; mov rcx, qword ptr [rsp+104]; call xpe_rc4_crypt
    mov rax, qword ptr [rbx+72]; inc qword ptr [rbx+72]; mov qword ptr [rsp+128], rax
    mov rdi, qword ptr [rsp+120]; add rdi, 32; call r13; mov qword ptr [rsp+136], rax
    mov rdi, rax; lea rsi, [rbx+256]; mov edx, 16; call xpe_memcpy
    mov rdi, qword ptr [rsp+136]; add rdi, 16; lea rsi, [r12+16]; mov rdx, qword ptr [rsp+120]; call xpe_memcpy
    mov eax, dword ptr [rsp+128]; bswap eax
    mov rcx, qword ptr [rsp+136]; add rcx, 16; add rcx, qword ptr [rsp+120]
    mov dword ptr [rcx], eax
    mov rdi, qword ptr [rsp+136]; mov rsi, qword ptr [rsp+120]; add rsi, 20; lea rdx, [rsp+32]; call xpe_md5_raw
    lea rdi, [rsp+32]; mov rsi, r12; mov edx, 16; call xpe_ct_memcmp
    test eax, eax; jnz .Lxrr_mac_err
    mov rdi, qword ptr [rsp+80]; lea rsi, [r12+16]; mov rdx, qword ptr [rsp+120]; call xpe_memcpy
    mov rax, qword ptr [rsp+120]; mov edx, 0x17; jmp 9f

.Lxrr_ovf:
    mov rax, -222; xor edx, edx; jmp 9f
.Lxrr_unexp:
    mov rax, -210; xor edx, edx; jmp 9f
.Lxrr_mac_err:
    mov rax, -220; xor edx, edx; jmp 9f
.Lxrr_err:
    mov rax, -1; xor edx, edx
9:  add rsp, 224; pop r12; pop rbx; pop rbp; ret
