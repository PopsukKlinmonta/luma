# compiler/backend/x86_64/prod_ext/tls_record.s
# 100% Pure x86_64 Assembly: Handle Table, Raw Socket I/O, Transcript Helper,
# and Unified 9-Version SSL/TLS/DTLS Record Layer (preserves r13=alloc, r14=bss, r15=os)

# ============================================================================
# 1. Handle Table (r14[0..2047] = 256 slots x 8B, handles 1..255)
# ============================================================================
# xtls_alloc_obj(rdi=magic) -> rax=handle(1..255 or -1), rdx=obj_ptr(36864B zeroed)
xtls_alloc_obj:
    push rbp; mov rbp, rsp
    push rbx; push r12
    mov r12, rdi
    mov ebx, 1
1:  cmp rbx, 256; jae 8f
    cmp qword ptr [r14 + rbx*8], 0; je 2f
    inc rbx; jmp 1b
2:  mov edi, 36864; call r13
    test rax, rax; jz 8f
    push rax
    mov rdi, rax; xor esi, esi; mov edx, 36864; call xpe_memset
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
# xtls_tr_append(rdi=conn, rsi=buf, rdx=len)
xtls_tr_append:
    mov rax, qword ptr [rdi + 2144]
    lea rcx, [rax + rdx]
    cmp rcx, 8192; ja 1f
    mov qword ptr [rdi + 2144], rcx
    lea rdi, [rdi + 2152 + rax]
    jmp xpe_memcpy
1:  ret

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
    cmp rax, 4; je .Lxsa_v4
    mov rdi, r12; mov esi, 28; mov rdx, rsp; call xpe_dns_query
    cmp rax, 16; je .Lxsa_v6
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

# xtls_io_write_all(rdi=conn, rsi=buf, rdx=len) -> rax=len|-1
xtls_io_write_all:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 32
    mov rbx, rdi; mov qword ptr [rsp+0], rsi; mov qword ptr [rsp+8], rdx
    cmp qword ptr [rbx+24], 0; jne .Lxw_udp
    xor r12d, r12d
1:  cmp r12, qword ptr [rsp+8]; jae 2f
    mov rdi, qword ptr [rbx+8]
    mov rsi, qword ptr [rsp+0]; add rsi, r12
    mov rdx, qword ptr [rsp+8]; sub rdx, r12
    mov eax, 1; mov ecx, 4; call xpe_syscall6
    test rax, rax; jle 8f
    add r12, rax; jmp 1b
2:  mov rax, qword ptr [rsp+8]; jmp 9f
.Lxw_udp:
    mov rdi, qword ptr [rbx+8]
    mov rsi, qword ptr [rsp+0]; mov rdx, qword ptr [rsp+8]
    xor r10d, r10d
    mov r9, qword ptr [rbx+144]
    lea r8, [rbx+112]
    test r9, r9; jnz 3f; xor r8d, r8d
3:  mov eax, 44; mov ecx, 133; call xpe_syscall6
    test rax, rax; js 8f; jmp 9f
8:  mov rax, -1
9:  add rsp, 32; pop r12; pop rbx; pop rbp; ret

# xtls_io_read_exact(rdi=conn, rsi=buf, rdx=len) -> rax=len|-1
xtls_io_read_exact:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 32
    mov rbx, rdi; mov qword ptr [rsp+0], rsi; mov qword ptr [rsp+8], rdx
    xor r12d, r12d
1:  cmp r12, qword ptr [rsp+8]; jae 2f
    mov rdi, qword ptr [rbx+8]
    mov rsi, qword ptr [rsp+0]; add rsi, r12
    mov rdx, qword ptr [rsp+8]; sub rdx, r12
    xor eax, eax; mov ecx, 3; call xpe_syscall6
    test rax, rax; jle 8f
    add r12, rax; jmp 1b
2:  mov rax, qword ptr [rsp+8]; jmp 9f
8:  mov rax, -1
9:  add rsp, 32; pop r12; pop rbx; pop rbp; ret

# xtls_dtls_next_wseq(rdi=conn) -> rax=seq48 (preserves rcx, rdx, rsi, rdi, r10..r15)
xtls_dtls_next_wseq:
    mov r8, qword ptr [rdi+152]
    test r8, r8; jz 1f
    mov r9, qword ptr [rdi+80]
    and r9d, 3
    mov rax, qword ptr [r8 + 64 + r9*8]
    inc qword ptr [r8 + 64 + r9*8]
    ret
1:  mov rax, qword ptr [rdi+64]
    inc qword ptr [rdi+64]
    ret

# xtls_io_udp_recv(rdi=conn, rsi=buf, rdx=max_len) -> rax=nread|-1(err)|-2(timeout)
xtls_io_udp_recv:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 80
    # [rsp+0]: salen(4B), [rsp+8..39]: temp_sa(32B), [rsp+40..47]: pollfd(8B)
    # [rsp+48]: buf, [rsp+56]: max_len, [rsp+64]: timeout_ms
    mov rbx, rdi
    mov qword ptr [rsp+48], rsi
    mov qword ptr [rsp+56], rdx
    mov rax, qword ptr [rbx+152]    # dtls_st
    test rax, rax; jz .Lxiur_recv
    cmp qword ptr [rax+32], 0; je .Lxiur_recv   # in_handshake
    mov rcx, qword ptr [rax+40]                 # poll_timeout_ms
    test rcx, rcx; jle .Lxiur_recv
    mov qword ptr [rsp+64], rcx
.Lxiur_poll:
    mov eax, dword ptr [rbx+8]
    mov dword ptr [rsp+40], eax
    mov word ptr [rsp+44], 1        # POLLIN
    mov word ptr [rsp+46], 0
    lea rdi, [rsp+40]; mov esi, 1; mov rdx, qword ptr [rsp+64]
    mov eax, 7; mov ecx, 230; call xpe_syscall6
    cmp rax, -4; je .Lxiur_poll     # -EINTR
    test rax, rax; jz .Lxiur_timeout
    js .Lxiur_err
    test word ptr [rsp+46], 0x20; jnz .Lxiur_err # POLLNVAL
.Lxiur_recv:
    mov dword ptr [rsp+0], 32
    mov rdi, qword ptr [rbx+8]
    mov rsi, qword ptr [rsp+48]
    mov rdx, qword ptr [rsp+56]
    xor r10d, r10d
    lea r8, [rbx+112]; lea r9, [rsp+0]
    cmp qword ptr [rbx+144], 0; je 1f
    lea r8, [rsp+8]; mov dword ptr [rsp+0], 28
1:  mov eax, 45; mov ecx, 29; call xpe_syscall6
    cmp rax, -4; je .Lxiur_recv     # -EINTR
    test rax, rax; js .Lxiur_err
    cmp rax, 13; jl 9f              # do not latch peer_sa on 0-byte/short bogus datagrams
    cmp qword ptr [rbx+144], 0; jne 9f
    mov ecx, dword ptr [rsp+0]; mov qword ptr [rbx+144], rcx; jmp 9f
.Lxiur_timeout:
    mov rax, -2; jmp 9f
.Lxiur_err:
    mov rax, -1
9:  add rsp, 80; pop r12; pop rbx; pop rbp; ret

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
#    xtls_send_record(rdi=conn, rsi=rtype, rdx=payload, rcx=plen) -> rax=0|-1
# ============================================================================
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
    lea rdi, [rcx + 128]; call r13; mov r12, rax    # frame

    mov rax, qword ptr [rbx+48]                     # neg_ver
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
    call xtls_io_write_all; test rax, rax; js .Lxsr_err; jmp .Lxsr_ok

.Lxsr_plain_ssl2:
    mov rdx, qword ptr [rsp+80]; or edx, 0x8000
    xchg dl, dh; mov word ptr [r12+0], dx; xchg dl, dh
    lea rdi, [r12+2]; mov rsi, qword ptr [rsp+72]; mov rdx, qword ptr [rsp+80]; call xpe_memcpy
    mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+80]; add rdx, 2
    call xtls_io_write_all; test rax, rax; js .Lxsr_err; jmp .Lxsr_ok

.Lxsr_plain_dtls:
    mov ecx, 0xFEFD; cmp eax, 0xFEFC; cmove eax, ecx
    mov dl, byte ptr [rsp+64]; mov byte ptr [r12+0], dl
    xchg al, ah; mov word ptr [r12+1], ax; xchg al, ah
    mov rcx, qword ptr [rbx+80]; shl rcx, 48
    mov rdi, rbx; call xtls_dtls_next_wseq
    or rax, rcx; bswap rax; mov qword ptr [r12+3], rax
    mov rdx, qword ptr [rsp+80]; xchg dl, dh; mov word ptr [r12+11], dx; xchg dl, dh
    lea rdi, [r12+13]; mov rsi, qword ptr [rsp+72]; mov rdx, qword ptr [rsp+80]; call xpe_memcpy
    mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+80]; add rdx, 13
    call xtls_io_write_all; test rax, rax; js .Lxsr_err; jmp .Lxsr_ok

    # --- ENCRYPTED (ALL 9 VERSIONS!) ---
.Lxsr_enc:
    cmp eax, 0x0304; je .Lxsr_enc_tls13
    cmp eax, 0xFEFC; je .Lxsr_enc_tls13
    cmp eax, 0x0303; je .Lxsr_enc_tls12
    cmp eax, 0xFEFD; je .Lxsr_enc_tls12
    cmp eax, 0x0300; je .Lxsr_enc_ssl3
    cmp eax, 0x0002; je .Lxsr_enc_ssl2
    jmp .Lxsr_enc_cbc

.Lxsr_enc_tls13:
    mov rdi, qword ptr [rsp+80]; add rdi, 16; call r13; mov qword ptr [rsp+88], rax # inner_pt
    mov rdi, rax; mov rsi, qword ptr [rsp+72]; mov rdx, qword ptr [rsp+80]; call xpe_memcpy
    mov rax, qword ptr [rsp+88]; mov rcx, qword ptr [rsp+80]
    mov dl, byte ptr [rsp+64]; mov byte ptr [rax+rcx], dl
    inc rcx; mov qword ptr [rsp+96], rcx            # inner_len = plen+1
    lea rdx, [rcx + 16]; mov qword ptr [rsp+104], rdx # ct_with_tag
    cmp qword ptr [rbx+24], 0; jne 10f
    mov rax, qword ptr [rbx+64]; inc qword ptr [rbx+64]; jmp 1f
10: mov rdi, rbx; call xtls_dtls_next_wseq
    mov r8, qword ptr [rbx+80]; shl r8, 48; or rax, r8
1:  mov r8, qword ptr [rbx+288]; mov dword ptr [rsp+8], 0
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
3:  mov r9, qword ptr [rsp+112]                     # hdr_len
    lea r10, [r12 + r9]                             # out
    mov r11, qword ptr [rsp+96]                     # inner_len
    lea rax, [r10 + r11]                            # tag16
    mov rdx, rsp                                    # nonce12
    sub rsp, 48
    mov rcx, qword ptr [rsp+48+88]; mov qword ptr [rsp+0], rcx
    mov qword ptr [rsp+8], r11
    mov qword ptr [rsp+16], r10
    mov qword ptr [rsp+24], rax
    mov qword ptr [rsp+32], 0
    cmp qword ptr [rbx+56], 0x1303; je 4f
    lea rdi, [rbx+224]; xor esi, esi; mov rcx, r12; mov r8, r9
    call xpe_aes_gcm_raw; jmp 5f
4:  lea rdi, [rbx+224]; mov rsi, rdx; mov rdx, r12; mov rcx, r9
    call xpe_chacha_poly_raw
5:  add rsp, 48
    test rax, rax; js .Lxsr_err
    mov rdi, rbx; mov rsi, r12
    mov rdx, qword ptr [rsp+112]; add rdx, qword ptr [rsp+104]
    call xtls_io_write_all; test rax, rax; js .Lxsr_err; jmp .Lxsr_ok

.Lxsr_enc_tls12:
    cmp qword ptr [rbx+24], 0; jne 10f
    mov rax, qword ptr [rbx+64]; inc qword ptr [rbx+64]; jmp 1f
10: mov rdi, rbx; call xtls_dtls_next_wseq
    mov r8, qword ptr [rbx+80]; shl r8, 48; or rax, r8
1:  bswap rax                                       # seq64BE
    mov r8d, dword ptr [rbx+288]; mov dword ptr [rsp+0], r8d
    mov qword ptr [rsp+4], rax                      # nonce12 at [rsp+0..11]
    mov qword ptr [rsp+16], rax                     # AAD13 at [rsp+16..28]
    mov dl, byte ptr [rsp+64]; mov byte ptr [rsp+24], dl
    mov r8, qword ptr [rbx+48]; mov byte ptr [rsp+25], r8b; mov byte ptr [rsp+24+1], r8b # fix below
    mov eax, r8d; xchg al, ah; mov word ptr [rsp+25], ax; xchg al, ah
    mov rdx, qword ptr [rsp+80]; xchg dl, dh; mov word ptr [rsp+27], dx; xchg dl, dh
    mov rax, qword ptr [rsp+4]                      # explicit_nonce8
    lea r9, [rdx + 24]                              # rec_len = plen+24
    cmp qword ptr [rbx+24], 0; jne 2f
    mov cl, byte ptr [rsp+64]; mov byte ptr [r12+0], cl
    mov byte ptr [r12+1], 0x03; mov byte ptr [r12+2], 0x03
    mov byte ptr [r12+3], r9b; mov eax, r9d; xchg al, ah; mov word ptr [r12+3], ax; xchg al, ah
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
    call xpe_aes_gcm_raw
    add rsp, 48
    test rax, rax; js .Lxsr_err
    mov rdi, rbx; mov rsi, r12
    mov rdx, qword ptr [rsp+112]; add rdx, qword ptr [rsp+80]; add rdx, 24
    call xtls_io_write_all; test rax, rax; js .Lxsr_err; jmp .Lxsr_ok

.Lxsr_enc_cbc:
    cmp qword ptr [rbx+24], 0; jne 10f
    mov rax, qword ptr [rbx+64]; inc qword ptr [rbx+64]; jmp 1f
10: mov rdi, rbx; call xtls_dtls_next_wseq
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
    push 0; call xpe_aes_cbc; add rsp, 8
    mov rdi, rbx; mov rsi, r12
    mov rdx, qword ptr [rsp+128]; add rdx, qword ptr [rsp+120]; add rdx, qword ptr [rsp+96]
    call xtls_io_write_all; test rax, rax; js .Lxsr_err; jmp .Lxsr_ok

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
    call xtls_io_write_all; test rax, rax; js .Lxsr_err; jmp .Lxsr_ok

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
    call xtls_io_write_all; test rax, rax; js .Lxsr_err

.Lxsr_ok:
    xor eax, eax; jmp 9f
.Lxsr_err:
    mov rax, -1
9:  add rsp, 192; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 5. Unified 9-Version Record Receiver:
#    xtls_recv_record(rdi=conn, rsi=out_buf, rdx=max_len) -> rax=plen|-1, rdx=rtype
# ============================================================================
xtls_recv_record:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 224
    # [rsp+0..15]: nonce12/iv16, [rsp+16..31]: hdr13, [rsp+32..63]: mac/tag
    # [rsp+64..79]: aad13, [rsp+80]: out_buf, [rsp+88]: max_len, [rsp+96]: rtype
    # [rsp+104]: rec_len, [rsp+112]: hdr_len, [rsp+120..]: scratch, [rsp+160]: dtls skip_cnt
    mov rbx, rdi
    mov qword ptr [rsp+80], rsi
    mov qword ptr [rsp+88], rdx
    mov qword ptr [rsp+160], 0

.Lxrr_again:
    cmp qword ptr [rbx+24], 0; jne .Lxrr_read_dtls
    cmp qword ptr [rbx+48], 0x0002; je .Lxrr_read_ssl2

    mov rdi, rbx; lea rsi, [rsp+16]; mov edx, 5; call xtls_io_read_exact
    cmp rax, 5; jne .Lxrr_err
    movzx eax, byte ptr [rsp+16]; mov qword ptr [rsp+96], rax
    movzx eax, byte ptr [rsp+19]; shl eax, 8
    movzx ecx, byte ptr [rsp+20]; or eax, ecx
    cmp eax, 18432; ja .Lxrr_err
    mov qword ptr [rsp+104], rax
    lea rdi, [rax + 32]; call r13; mov r12, rax
    mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+104]; call xtls_io_read_exact
    cmp rax, qword ptr [rsp+104]; jne .Lxrr_err
    mov qword ptr [rsp+112], 5; jmp .Lxrr_have

.Lxrr_read_ssl2:
    mov rdi, rbx; lea rsi, [rsp+16]; mov edx, 2; call xtls_io_read_exact
    cmp rax, 2; jne .Lxrr_err
    movzx eax, byte ptr [rsp+16]; and eax, 0x7F; shl eax, 8
    movzx ecx, byte ptr [rsp+17]; or eax, ecx
    cmp eax, 16384; ja .Lxrr_err
    mov qword ptr [rsp+104], rax
    lea rdi, [rax + 32]; call r13; mov r12, rax
    mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+104]; call xtls_io_read_exact
    cmp rax, qword ptr [rsp+104]; jne .Lxrr_err
    mov qword ptr [rsp+96], 0x17; jmp .Lxrr_have

.Lxrr_read_dtls:
    # Multi-record UDP datagram reader using conn+28792 (udp_len), +28800 (udp_pos), +28808 (udp_buf[4080B])
    mov rax, qword ptr [rbx+28792]; mov rcx, qword ptr [rbx+28800]
    mov rdx, rax; sub rdx, rcx
    cmp rdx, 13; jae 1f
    mov rdi, rbx; lea rsi, [rbx+28808]; mov edx, 4080; call xtls_io_udp_recv
    cmp rax, -2; je .Lxrr_timeout
    test rax, rax; js .Lxrr_err
    cmp rax, 13; jl .Lxrr_dtls_skip
    mov qword ptr [rbx+28792], rax; mov qword ptr [rbx+28800], 0
    xor ecx, ecx
1:  lea r12, [rbx+28808+rcx]
    push rax; push rcx
    lea rdi, [rsp+16+16]; mov rsi, r12; mov edx, 13; call xpe_memcpy
    pop rcx; pop rax
    movzx edx, byte ptr [rsp+16]; mov qword ptr [rsp+96], rdx
    movzx edx, byte ptr [rsp+27]; shl edx, 8
    movzx r8d, byte ptr [rsp+28]; or edx, r8d
    mov qword ptr [rsp+104], rdx
    # Bounds-check record against remaining datagram bytes
    lea r8, [rdx + 13]
    mov r9, rax; sub r9, rcx
    cmp r8, r9; jbe 15f
    mov qword ptr [rbx+28792], 0; mov qword ptr [rbx+28800], 0
    jmp .Lxrr_dtls_skip
15: lea r8, [rcx + rdx + 13]
    cmp r8, rax; jb 2f
    mov qword ptr [rbx+28792], 0; mov qword ptr [rbx+28800], 0; jmp 3f
2:  mov qword ptr [rbx+28800], r8
3:  # Check DTLS record epoch against conn->read_epoch
    movzx eax, byte ptr [rsp+19]; shl eax, 8
    movzx ecx, byte ptr [rsp+20]; or eax, ecx
    cmp rax, qword ptr [rbx+88]; je 4f
    # DTLS 1.3 FINISHED-state peer flight retransmit (read_epoch=3, rec_epoch=2)
    cmp qword ptr [rbx+88], 3; jne .Lxrr_dtls_skip
    cmp eax, 2; jne .Lxrr_dtls_skip
    cmp qword ptr [rbx+48], 0xFEFC; jne .Lxrr_dtls_skip
    mov r8, qword ptr [rbx+152]; test r8, r8; jz .Lxrr_dtls_skip
    cmp qword ptr [r8+32], 0; jne .Lxrr_dtls_skip   # in_handshake
    cmp qword ptr [r8+24], 0; jne .Lxrr_dtls_skip   # flight_rx_started
    cmp qword ptr [r8+8], 0;  je  .Lxrr_dtls_skip   # flight_cnt
    cmp qword ptr [r8+48], 8; jae .Lxrr_dtls_skip   # fin_rtx_cnt
    inc qword ptr [r8+48]
    mov rdi, rbx; call xdtls_retransmit_flight
    jmp .Lxrr_dtls_skip
4:  mov rdx, qword ptr [rsp+104]
    lea rdi, [rdx + 32]; call r13
    push rax
    mov rdi, rax; lea rsi, [r12+13]; mov rdx, qword ptr [rsp+8+104]; call xpe_memcpy
    pop r12
    mov qword ptr [rsp+112], 13

.Lxrr_have:
    test qword ptr [rbx+96], 2; jnz .Lxrr_dec
    mov rdx, qword ptr [rsp+104]; cmp rdx, qword ptr [rsp+88]; ja .Lxrr_err
    mov rdi, qword ptr [rsp+80]; mov rsi, r12; call xpe_memcpy
    mov rax, qword ptr [rsp+104]; mov rdx, qword ptr [rsp+96]; jmp 9f

.Lxrr_dec:
    mov rax, qword ptr [rbx+48]
    cmp eax, 0x0304; je 1f; cmp eax, 0xFEFC; jne 2f
1:  cmp qword ptr [rsp+96], 0x14; je .Lxrr_again
    jmp .Lxrr_dec_tls13
2:  cmp eax, 0x0303; je .Lxrr_dec_tls12
    cmp eax, 0xFEFD; je .Lxrr_dec_tls12
    cmp eax, 0x0300; je .Lxrr_dec_ssl3
    cmp eax, 0x0002; je .Lxrr_dec_ssl2
    jmp .Lxrr_dec_cbc

.Lxrr_dec_tls13:
    mov r11, qword ptr [rsp+104]; cmp r11, 17; jb .Lxrr_dec_fail
    sub r11, 16; cmp r11, qword ptr [rsp+88]; ja .Lxrr_err
    mov rax, qword ptr [rbx+72]; inc qword ptr [rbx+72]
    cmp qword ptr [rbx+24], 0; je 1f
    mov rax, qword ptr [rsp+19]; bswap rax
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
    call xpe_aes_gcm_raw; jmp 3f
2:  lea rdi, [rbx+256]; mov rsi, rdx; mov rdx, rcx; mov rcx, r9
    call xpe_chacha_poly_raw
3:  add rsp, 48
    test rax, rax; js .Lxrr_dec_fail
    mov rcx, qword ptr [rsp+80]
4:  test rax, rax; jz .Lxrr_dec_fail
    dec rax
    movzx edx, byte ptr [rcx+rax]
    test edx, edx; jz 4b
    jmp 9f

.Lxrr_dec_tls12:
    mov r11, qword ptr [rsp+104]; cmp r11, 24; jb .Lxrr_dec_fail
    sub r11, 24; cmp r11, qword ptr [rsp+88]; ja .Lxrr_err
    mov rax, qword ptr [rbx+72]; inc qword ptr [rbx+72]
    cmp qword ptr [rbx+24], 0; je 1f
    mov rax, qword ptr [rsp+19]; bswap rax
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
    call xpe_aes_gcm_raw
    add rsp, 48
    test rax, rax; js .Lxrr_dec_fail
    mov rdx, qword ptr [rsp+96]; jmp 9f

.Lxrr_dec_cbc:
    mov rax, qword ptr [rbx+72]; inc qword ptr [rbx+72]
    cmp qword ptr [rbx+24], 0; je 1f
    mov rax, qword ptr [rsp+19]; bswap rax
1:  mov qword ptr [rsp+120], rax                    # seq64
    cmp qword ptr [rbx+48], 0x0301; je 2f
    cmp qword ptr [rsp+104], 48; jb .Lxrr_dec_fail
    mov rdi, rsp; mov rsi, r12; mov edx, 16; call xpe_memcpy
    add r12, 16; sub qword ptr [rsp+104], 16
    mov rdx, rsp; jmp 3f
2:  cmp qword ptr [rsp+104], 32; jb .Lxrr_err
    lea rdx, [rbx+304]
3:  mov r9, qword ptr [rsp+104]
    test r9, 15; jnz .Lxrr_dec_fail
    cmp r9, qword ptr [rsp+88]; ja .Lxrr_err
    lea rdi, [rbx+256]; xor esi, esi
    mov rcx, r12; mov r8, qword ptr [rsp+80]
    push 1; call xpe_aes_cbc; add rsp, 8
    mov r9, qword ptr [rsp+104]; mov r10, qword ptr [rsp+80]
    movzx eax, byte ptr [r10 + r9 - 1]; inc eax     # pad_bytes
    lea ecx, [eax + 20]; cmp rcx, r9; ja .Lxrr_dec_fail
    sub r9, rcx; mov qword ptr [rsp+104], r9        # pt_len
    lea rdi, [rbx+352]; mov rsi, qword ptr [rsp+120]; mov rdx, qword ptr [rsp+96]
    mov rcx, qword ptr [rbx+48]; mov r8, r10; lea rax, [rsp+32]
    push rax; call xtls_cbc_mac; add rsp, 8
    lea rdi, [rsp+32]; mov rsi, qword ptr [rsp+80]; add rsi, qword ptr [rsp+104]
    mov edx, 20; call xpe_ct_memcmp; test eax, eax; jnz .Lxrr_dec_fail
    mov rax, qword ptr [rsp+104]; mov rdx, qword ptr [rsp+96]; jmp 9f

.Lxrr_dec_ssl3:
    mov r11, qword ptr [rsp+104]; cmp r11, 20; jb .Lxrr_err
    sub r11, 20; cmp r11, qword ptr [rsp+88]; ja .Lxrr_err
    mov qword ptr [rsp+120], r11
    lea rdi, [rbx+656]; mov rsi, r12; mov rdx, r12; mov rcx, qword ptr [rsp+104]; call xpe_rc4_crypt
    mov rax, qword ptr [rbx+72]; inc qword ptr [rbx+72]
    lea rdi, [rbx+352]; mov rsi, rax; mov rdx, qword ptr [rsp+96]
    mov rcx, r12; mov r8, qword ptr [rsp+120]; lea r9, [rsp+32]; call xtls_ssl3_mac
    lea rdi, [rsp+32]; mov rsi, r12; add rsi, qword ptr [rsp+120]; mov edx, 20; call xpe_ct_memcmp
    test eax, eax; jnz .Lxrr_err
    mov rdi, qword ptr [rsp+80]; mov rsi, r12; mov rdx, qword ptr [rsp+120]; call xpe_memcpy
    mov rax, qword ptr [rsp+120]; mov rdx, qword ptr [rsp+96]; jmp 9f

.Lxrr_dec_ssl2:
    mov r11, qword ptr [rsp+104]; cmp r11, 16; jb .Lxrr_err
    sub r11, 16; cmp r11, qword ptr [rsp+88]; ja .Lxrr_err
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
    test eax, eax; jnz .Lxrr_err
    mov rdi, qword ptr [rsp+80]; lea rsi, [r12+16]; mov rdx, qword ptr [rsp+120]; call xpe_memcpy
    mov rax, qword ptr [rsp+120]; mov edx, 0x17; jmp 9f

.Lxrr_dec_fail:
    cmp qword ptr [rbx+24], 0; je .Lxrr_err
.Lxrr_dtls_skip:
    inc qword ptr [rsp+160]
    cmp qword ptr [rsp+160], 64; jb .Lxrr_again
    jmp .Lxrr_err
.Lxrr_timeout:
    mov rax, -2; xor edx, edx; jmp 9f
.Lxrr_err:
    mov rax, -1; xor edx, edx
9:  add rsp, 224; pop r12; pop rbx; pop rbp; ret
