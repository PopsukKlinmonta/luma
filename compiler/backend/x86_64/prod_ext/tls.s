# compiler/backend/x86_64/prod_ext/tls.s
# 100% Pure x86_64 Assembly: 9-Version SSL/TLS/DTLS Handshake Engine & Ops 32..46
# Versions: SSL 2.0, SSL 3.0, TLS 1.0, TLS 1.1, TLS 1.2, TLS 1.3, DTLS 1.0, DTLS 1.2, DTLS 1.3

# ============================================================================
# 1. Version Ranking & Handshake Message Framing
# ============================================================================
# xtls_ver_rank(rdi=ver) -> rax=1..9 (0=invalid)
xtls_ver_rank:
    cmp rdi, 0xFFFF; ja 0f
    cmp edi, 0x0002; je 1f
    cmp edi, 0x0300; je 2f
    cmp edi, 0x0301; je 3f
    cmp edi, 0x0302; je 4f
    cmp edi, 0x0303; je 5f
    cmp edi, 0x0304; je 6f
    cmp edi, 0xFEFF; je 7f
    cmp edi, 0xFEFD; je 8f
    cmp edi, 0xFEFC; je 9f
0:  xor eax, eax; ret
1:  mov eax, 1; ret
2:  mov eax, 2; ret
3:  mov eax, 3; ret
4:  mov eax, 4; ret
5:  mov eax, 5; ret
6:  mov eax, 6; ret
7:  mov eax, 7; ret
8:  mov eax, 8; ret
9:  mov eax, 9; ret

# xtls_ver_allowed(rdi=min_ver, rsi=max_ver, rdx=ver) -> rax=1|0
xtls_ver_allowed:
    call xtls_ver_rank; mov r8, rax
    mov rdi, rsi; call xtls_ver_rank; mov r9, rax
    mov rdi, rdx; call xtls_ver_rank
    test r8, r8; jz 8f
    test r9, r9; jz 8f
    test rax, rax; jz 8f
    cmp rax, r8; jb 8f
    cmp rax, r9; ja 8f
    mov eax, 1; ret
8:  xor eax, eax; ret

# xtls_validate_ver_range(rdi=min_ver, rsi=max_ver, rdx=is_dtls)
#   -> rax=0 (ok) | -9 (invalid), r8=resolved_min, r9=resolved_max (#684, #539)
xtls_validate_ver_range:
    mov r8, rdi
    mov r9, rsi
    test rdx, rdx; jnz 1f
    test r8, r8; jnz 21f; mov r8d, 0x0303
21: test r9, r9; jnz 22f; mov r9d, 0x0304
22: mov rdi, r8; call xtls_ver_rank; mov r10, rax
    mov rdi, r9; call xtls_ver_rank; mov r11, rax
    test r10, r10; jz 8f
    cmp r10, 6; ja 8f
    test r11, r11; jz 8f
    cmp r11, 6; ja 8f
    cmp r10, r11; ja 8f
    xor eax, eax; ret
1:  test r8, r8; jnz 11f; mov r8d, 0xFEFD
11: test r9, r9; jnz 12f; mov r9d, 0xFEFC
12: mov rdi, r8; call xtls_ver_rank; mov r10, rax
    mov rdi, r9; call xtls_ver_rank; mov r11, rax
    cmp r10, 7; jb 8f
    cmp r10, 9; ja 8f
    cmp r11, 7; jb 8f
    cmp r11, 9; ja 8f
    cmp r10, r11; ja 8f
    xor eax, eax; ret
8:  mov rax, -9; xor r8d, r8d; xor r9d, r9d; ret

# xtls_send_hs(rdi=conn, rsi=hs_type, rdx=body, rcx=blen, r8=add_tr) -> rax=0|-1
xtls_send_hs:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 48
    mov rbx, rdi
    mov qword ptr [rsp+0],  rsi     # hs_type
    mov qword ptr [rsp+8],  rdx     # body
    mov qword ptr [rsp+16], rcx     # blen
    mov qword ptr [rsp+24], r8      # add_tr
    lea rdi, [rcx + 32]; call r13; mov r12, rax
    mov rcx, qword ptr [rsp+16]
    mov al, byte ptr [rsp+0]; mov byte ptr [r12+0], al
    mov eax, ecx; shr eax, 16; mov byte ptr [r12+1], al
    xchg cl, ch; mov word ptr [r12+2], cx; xchg cl, ch
    cmp qword ptr [rbx+24], 0; jne 1f
    lea rdi, [r12+4]; mov rsi, qword ptr [rsp+8]; mov rdx, rcx; call xpe_memcpy
    mov rcx, qword ptr [rsp+16]; add rcx, 4; jmp 2f
1:  mov rax, qword ptr [rbx+104]; inc qword ptr [rbx+104]
    xchg al, ah; mov word ptr [r12+4], ax; xchg al, ah
    mov byte ptr [r12+6], 0; mov byte ptr [r12+7], 0; mov byte ptr [r12+8], 0
    mov eax, ecx; shr eax, 16; mov byte ptr [r12+9], al
    xchg cl, ch; mov word ptr [r12+10], cx; xchg cl, ch
    lea rdi, [r12+12]; mov rsi, qword ptr [rsp+8]; mov rdx, rcx; call xpe_memcpy
    mov rcx, qword ptr [rsp+16]; add rcx, 12
2:  mov qword ptr [rsp+32], rcx
    cmp qword ptr [rsp+24], 0; je 3f
    mov rdi, rbx; mov rsi, r12; mov rdx, rcx; call xtls_tr_append
    test rax, rax; js 9f
3:  mov rdi, rbx; mov esi, 0x16; mov rdx, r12; mov rcx, qword ptr [rsp+32]
    call xtls_send_record
9:  add rsp, 48; pop r12; pop rbx; pop rbp; ret

# xtls_recv_hs(rdi=conn, rsi=body_out, rdx=max_len, rcx=add_tr) -> rax=blen|neg_err, rdx=hs_type
# Streams coalesced AND multi-record handshake messages up to 64 KiB!
# Preserves peer alert codes as -(1000 + alert_desc) and local overflow/unexpected codes (#557).
xtls_recv_hs:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 80
    # [rsp+0]=body_out, [rsp+8]=max_len, [rsp+16]=add_tr, [rsp+24]=hdr_sz,
    # [rsp+32]=hs_type, [rsp+40]=blen, [rsp+48]=copied, [rsp+56]=chunk/rx_off, [rsp+64]=src
    mov rbx, rdi
    mov qword ptr [rsp+0],  rsi
    mov qword ptr [rsp+8],  rdx
    mov qword ptr [rsp+16], rcx
    mov eax, 4; mov ecx, 12; cmp qword ptr [rbx+24], 0; cmovne eax, ecx
    mov qword ptr [rsp+24], rax
    mov qword ptr [rsp+72], 0       # consecutive CCS counter (H10: max 2)

.Lxrhs_hdr_loop:
    mov r8, qword ptr [rbx+10344]   # rx_len
    mov r9, qword ptr [rbx+10352]   # rx_pos
    mov r10, r8; sub r10, r9        # avail
    cmp r10, qword ptr [rsp+24]; jae .Lxrhs_have_hdr
    test r10, r10; jz 1f
    mov qword ptr [rsp+56], r10
    lea rdi, [rbx+10360]; lea rsi, [rbx+10360+r9]; mov rdx, r10; call xpe_memcpy
    mov r10, qword ptr [rsp+56]
1:  mov qword ptr [rbx+10352], 0; mov qword ptr [rbx+10344], r10
2:  mov rdi, rbx; mov r10, qword ptr [rbx+10344]
    mov qword ptr [rsp+56], r10
    lea rsi, [rbx+10360+r10]; mov edx, 18432; sub rdx, r10
    call xtls_recv_record
    test rax, rax; js .Lxrhs_err_code
    cmp rdx, 0x14; jne 21f
    inc qword ptr [rsp+72]
    cmp qword ptr [rsp+72], 2; ja .Lxrhs_unexp
    jmp 2b
21: mov qword ptr [rsp+72], 0
    cmp rdx, 0x15; je .Lxrhs_peer_alert
    cmp rdx, 0x16; jne .Lxrhs_unexp
    add qword ptr [rbx+10344], rax; jmp .Lxrhs_hdr_loop

.Lxrhs_have_hdr:
    lea r12, [rbx+10360+r9]
    movzx eax, byte ptr [r12+0]; mov qword ptr [rsp+32], rax
    movzx eax, byte ptr [r12+1]; shl eax, 16
    movzx ecx, byte ptr [r12+2]; shl ecx, 8; or eax, ecx
    movzx ecx, byte ptr [r12+3]; or eax, ecx
    cmp rax, qword ptr [rsp+8]; ja .Lxrhs_ovf
    cmp rax, 65536; ja .Lxrhs_ovf
    mov qword ptr [rsp+40], rax     # blen
    mov qword ptr [rsp+48], 0       # copied = 0
    cmp qword ptr [rsp+16], 0; je 3f
    cmp qword ptr [rbx+24], 0; je 29f
    # DTLS (RFC 6347 §4.2.6): hash reassembled header with frag_off=0, frag_len=total_len
    mov byte ptr [r12+6], 0; mov byte ptr [r12+7], 0; mov byte ptr [r12+8], 0
    mov al, byte ptr [r12+1]; mov byte ptr [r12+9], al
    mov al, byte ptr [r12+2]; mov byte ptr [r12+10], al
    mov al, byte ptr [r12+3]; mov byte ptr [r12+11], al
29: mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+24]; call xtls_tr_append
    test rax, rax; js .Lxrhs_ovf
3:  mov r9, qword ptr [rbx+10352]; add r9, qword ptr [rsp+24]
    cmp r9, qword ptr [rbx+10344]; jb 31f
    mov qword ptr [rbx+10344], 0; mov qword ptr [rbx+10352], 0; jmp .Lxrhs_body_loop
31: mov qword ptr [rbx+10352], r9

.Lxrhs_body_loop:
    mov rax, qword ptr [rsp+48]     # copied
    cmp rax, qword ptr [rsp+40]; jae .Lxrhs_done
    mov r8, qword ptr [rbx+10344]
    mov r9, qword ptr [rbx+10352]
    mov r10, r8; sub r10, r9        # avail
    test r10, r10; jnz 4f
    mov qword ptr [rsp+56], 0
    mov rdi, rbx; lea rsi, [rbx+10360]; mov edx, 18432; call xtls_recv_record
    test rax, rax; js .Lxrhs_err_code
    jz .Lxrhs_err
    cmp rdx, 0x15; je .Lxrhs_peer_alert
    cmp rdx, 0x16; jne .Lxrhs_unexp
    mov qword ptr [rbx+10344], rax
    xor r9d, r9d
    cmp qword ptr [rbx+24], 0; je 39f
    cmp rax, 12; jb .Lxrhs_err
    mov r9d, 12                     # skip 12B DTLS continuation fragment header
39: mov qword ptr [rbx+10352], r9
    mov r8, rax; mov r10, rax; sub r10, r9
4:  mov rcx, qword ptr [rsp+40]; sub rcx, qword ptr [rsp+48] # rem
    cmp r10, rcx; cmova r10, rcx    # chunk = min(avail, rem)
    lea r12, [rbx+10360+r9]
    mov qword ptr [rsp+56], r10
    mov qword ptr [rsp+64], r12
    cmp qword ptr [rsp+16], 0; je 41f
    mov rdi, rbx; mov rsi, r12; mov rdx, r10; call xtls_tr_append
    test rax, rax; js .Lxrhs_ovf
41: mov rdi, qword ptr [rsp+0]; test rdi, rdi; jz 42f
    add rdi, qword ptr [rsp+48]
    mov rsi, qword ptr [rsp+64]
    mov rdx, qword ptr [rsp+56]
    call xpe_memcpy
42: mov r10, qword ptr [rsp+56]
    add qword ptr [rsp+48], r10
    mov r9, qword ptr [rbx+10352]; add r9, r10
    cmp r9, qword ptr [rbx+10344]; jb 43f
    mov qword ptr [rbx+10344], 0; mov qword ptr [rbx+10352], 0; jmp .Lxrhs_body_loop
43: mov qword ptr [rbx+10352], r9; jmp .Lxrhs_body_loop

.Lxrhs_done:
    mov rax, qword ptr [rsp+40]; mov rdx, qword ptr [rsp+32]; jmp 9f
.Lxrhs_peer_alert:
    xor ecx, ecx
    cmp rax, 2; jb 81f
    mov r10, qword ptr [rsp+56]
    movzx ecx, byte ptr [rbx+10360+r10+1]
81: mov qword ptr [rbx+32984], rcx
    mov rax, -1000; sub rax, rcx; xor edx, edx; jmp 9f
.Lxrhs_ovf:
    mov rax, -222; xor edx, edx; jmp 9f
.Lxrhs_unexp:
    mov rax, -210; xor edx, edx; jmp 9f
.Lxrhs_err_code:
    xor edx, edx; jmp 9f
.Lxrhs_err:
    mov rax, -1; xor edx, edx
9:  add rsp, 80; pop r12; pop rbx; pop rbp; ret

xtls_send_ccs:
    sub rsp, 24; mov byte ptr [rsp], 1
    mov esi, 0x14; mov rdx, rsp; mov ecx, 1; call xtls_send_record
    add rsp, 24; ret

xtls_send_alert:
    sub rsp, 24; mov byte ptr [rsp], sil; mov byte ptr [rsp+1], dl
    mov esi, 0x15; mov rdx, rsp; mov ecx, 2; call xtls_send_record
    add rsp, 24; ret

# ============================================================================
# 2. TLS 1.3 / DTLS 1.3 Key Schedule (RFC 8446)
# ============================================================================
.Lxstr_derived:  .asciz "derived"
.Lxstr_chs:      .asciz "c hs traffic"
.Lxstr_shs:      .asciz "s hs traffic"
.Lxstr_cap:      .asciz "c ap traffic"
.Lxstr_sap:      .asciz "s ap traffic"
.Lxstr_key:      .asciz "key"
.Lxstr_iv:       .asciz "iv"
.Lxstr_finished: .asciz "finished"
.Lxstr_cv_srv:   .asciz "TLS 1.3, server CertificateVerify"
.Lxstr_ms:       .asciz "master secret"
.Lxstr_ke:       .asciz "key expansion"
.Lxstr_cfin:     .asciz "client finished"
.Lxstr_sfin:     .asciz "server finished"
.Lxstr_trupd:    .asciz "traffic upd"
.Lxsv_tls:       .word 0x0304, 0x0303, 0x0302, 0x0301
.Lxsv_dtls:      .word 0xFEFC, 0xFEFD, 0xFEFF
.Lxtls_hrr_magic:
    .byte 0xCF,0x21,0xAD,0x74,0xE5,0x9A,0x61,0x11,0xBE,0x1D,0x8C,0x02,0x1E,0x65,0xB8,0x91
    .byte 0xC2,0xA2,0x11,0x16,0x7A,0xBB,0x8C,0x5E,0x07,0x9E,0x09,0xE2,0xC8,0xA8,0x33,0x9C
.Lx_x25519_g9:   .byte 9,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0
.Lxext_groups:   .byte 0x00,0x0A, 0x00,0x06, 0x00,0x04, 0x00,0x1D, 0x00,0x17
.Lxext_sigalgs:  .byte 0x00,0x0D, 0x00,0x0A, 0x00,0x08, 0x08,0x07, 0x04,0x03, 0x08,0x04, 0x04,0x01
.Lxext_ecpf:     .byte 0x00,0x0B, 0x00,0x02, 0x01,0x00
.p2align 4
.Lxtls_p256_g:
    .quad 0xf4a13945d898c296, 0x77037d812deb33a0, 0xf8bce6e563a440f2, 0x6b17d1f2e12c4247
    .quad 0xcbb6406837bf51f5, 0x2bce33576b315ece, 0x8ee7eb4a7c0f9e16, 0x4fe342e2fe1a7f9b
.p2align 4

# xtls_p256_pub(rdi=priv_be32, rsi=out_pub65) -> rax=0|-1
xtls_p256_pub:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 160
    mov rbx, rdi; mov r12, rsi
    mov rdi, rsp; lea rsi, [rip+.Lxtls_p256_g]; mov edx, 64; call xpe_memcpy
    mov qword ptr [rsp+64], 0
    lea rdi, [rsp+80]; mov rsi, rsp; mov rdx, rbx; call xp256_scalarmult
    cmp qword ptr [rsp+144], 0; jne 1f
    mov byte ptr [r12], 4
    lea rdi, [r12+1];  lea rsi, [rsp+80];  call xp256_swap32
    lea rdi, [r12+33]; lea rsi, [rsp+112]; call xp256_swap32
    xor eax, eax; jmp 2f
1:  mov rax, -1
2:  add rsp, 160; pop r12; pop rbx; pop rbp; ret

# xtls_p256_shared(rdi=priv_be32, rsi=peer_pub65, rdx=out_shared32) -> rax=0|-1
xtls_p256_shared:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 176
    mov rbx, rdi; mov r12, rsi; mov qword ptr [rsp+160], rdx
    cmp byte ptr [r12], 4; jne 1f
    mov rdi, rsp;      lea rsi, [r12+1];  call xp256_swap32
    lea rdi, [rsp+32]; lea rsi, [r12+33]; call xp256_swap32
    mov qword ptr [rsp+64], 0
    mov rdi, rsp; call xp256_point_valid            # H8: reject invalid-curve P-256 points!
    test eax, eax; jz 1f
    lea rdi, [rsp+80]; mov rsi, rsp; mov rdx, rbx; call xp256_scalarmult
    cmp qword ptr [rsp+144], 0; jne 1f
    mov rdi, qword ptr [rsp+160]; lea rsi, [rsp+80]; call xp256_swap32
    xor eax, eax; jmp 2f
1:  mov rax, -1
2:  add rsp, 176; pop r12; pop rbx; pop rbp; ret

# xtls13_set_keys(rdi=conn, rsi=c_sec32, rdx=s_sec32)
xtls13_set_keys:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 32
    mov rbx, rdi
    cmp qword ptr [rbx+16], 0; je 1f
    xchg rsi, rdx
1:  mov qword ptr [rsp+0], rsi; mov qword ptr [rsp+8], rdx
    mov r12d, 16; mov eax, 32; cmp qword ptr [rbx+56], 0x1303; cmove r12d, eax
    mov rdi, qword ptr [rsp+0]; lea rsi, [rip+.Lxstr_key]; xor edx, edx; xor ecx, ecx
    lea r8, [rbx+224]; mov r9, r12; call xpe_hkdf_expand_label
    mov rdi, qword ptr [rsp+0]; lea rsi, [rip+.Lxstr_iv]; xor edx, edx; xor ecx, ecx
    lea r8, [rbx+288]; mov r9d, 12; call xpe_hkdf_expand_label
    mov rdi, qword ptr [rsp+8]; lea rsi, [rip+.Lxstr_key]; xor edx, edx; xor ecx, ecx
    lea r8, [rbx+256]; mov r9, r12; call xpe_hkdf_expand_label
    mov rdi, qword ptr [rsp+8]; lea rsi, [rip+.Lxstr_iv]; xor edx, edx; xor ecx, ecx
    lea r8, [rbx+304]; mov r9d, 12; call xpe_hkdf_expand_label
    mov qword ptr [rbx+64], 0; mov qword ptr [rbx+72], 0
    mov qword ptr [rbx+33088+336], 0                # invalidate write AES cache (#538)
    mov qword ptr [rbx+33472+336], 0                # invalidate read AES cache (#538)
    add rsp, 32; pop r12; pop rbx; pop rbp; ret

# xtls13_update_key(rdi=conn, rsi=is_write) — RFC 8446 §7.2 KeyUpdate (#155)
xtls13_update_key:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 48
    # [rsp+0..31]: next_sec, [rsp+32]: is_write, [rsp+40]: klen
    mov rbx, rdi; mov qword ptr [rsp+32], rsi
    # client(0) write(1) -> c_ap(+32896); client(0) read(0) -> s_ap(+32928)
    # server(1) write(1) -> s_ap(+32928); server(1) read(0) -> c_ap(+32896)
    mov rax, qword ptr [rbx+16]; xor rax, rsi
    lea r12, [rbx+32928]; lea rcx, [rbx+32896]; test rax, 1; cmovnz r12, rcx
    mov rdi, r12; lea rsi, [rip+.Lxstr_trupd]; xor edx, edx; xor ecx, ecx
    mov r8, rsp; mov r9d, 32; call xpe_hkdf_expand_label
    mov rdi, r12; mov rsi, rsp; mov edx, 32; call xpe_memcpy
    mov eax, 16; mov ecx, 32; cmp qword ptr [rbx+56], 0x1303; cmove eax, ecx
    mov qword ptr [rsp+40], rax
    cmp qword ptr [rsp+32], 0; je 1f
    mov rdi, r12; lea rsi, [rip+.Lxstr_key]; xor edx, edx; xor ecx, ecx
    lea r8, [rbx+224]; mov r9, qword ptr [rsp+40]; call xpe_hkdf_expand_label
    mov rdi, r12; lea rsi, [rip+.Lxstr_iv]; xor edx, edx; xor ecx, ecx
    lea r8, [rbx+288]; mov r9d, 12; call xpe_hkdf_expand_label
    mov qword ptr [rbx+64], 0
    mov qword ptr [rbx+33088+336], 0
    jmp 2f
1:  mov rdi, r12; lea rsi, [rip+.Lxstr_key]; xor edx, edx; xor ecx, ecx
    lea r8, [rbx+256]; mov r9, qword ptr [rsp+40]; call xpe_hkdf_expand_label
    mov rdi, r12; lea rsi, [rip+.Lxstr_iv]; xor edx, edx; xor ecx, ecx
    lea r8, [rbx+304]; mov r9d, 12; call xpe_hkdf_expand_label
    mov qword ptr [rbx+72], 0
    mov qword ptr [rbx+33472+336], 0
2:  add rsp, 48; pop r12; pop rbx; pop rbp; ret

# xtls13_hs_schedule(rdi=conn, rsi=shared32)
xtls13_hs_schedule:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 192
    # [rsp+0..31]: z32, [rsp+32..63]: eh, [rsp+64..95]: es, [rsp+96..127]: der, [rsp+128..159]: trh
    mov rbx, rdi; mov r12, rsi
    mov rdi, rsp; xor esi, esi; mov edx, 32; call xpe_memset
    mov rdi, rsp; xor esi, esi; lea rdx, [rsp+32]; call xpe_sha256_raw
    mov rdi, rsp; mov esi, 32; mov rdx, rsp; mov ecx, 32; lea r8, [rsp+64]; call xpe_hmac_sha256_raw
    lea rdi, [rsp+64]; lea rsi, [rip+.Lxstr_derived]; lea rdx, [rsp+32]; mov ecx, 32
    lea r8, [rsp+96]; mov r9d, 32; call xpe_hkdf_expand_label
    lea rdi, [rsp+96]; mov esi, 32; mov rdx, r12; mov ecx, 32; lea r8, [rbx+976]; call xpe_hmac_sha256_raw
    mov rdi, rbx; call xtls_tr_data; mov rdi, rax; mov rsi, rdx; lea rdx, [rsp+128]; call xpe_sha256_raw
    lea rdi, [rbx+976]; lea rsi, [rip+.Lxstr_chs]; lea rdx, [rsp+128]; mov ecx, 32
    lea r8, [rbx+928]; mov r9d, 32; call xpe_hkdf_expand_label
    lea rdi, [rbx+976]; lea rsi, [rip+.Lxstr_shs]; lea rdx, [rsp+128]; mov ecx, 32
    lea r8, [rbx+1008]; mov r9d, 32; call xpe_hkdf_expand_label
    mov rdi, rbx; lea rsi, [rbx+928]; lea rdx, [rbx+1008]; call xtls13_set_keys
    add rsp, 192; pop r12; pop rbx; pop rbp; ret

# xtls13_finished_mac(rdi=conn, rsi=base_sec32, rdx=out32)
xtls13_finished_mac:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 96
    mov rbx, rdi; mov r12, rdx
    mov rdi, rsi; lea rsi, [rip+.Lxstr_finished]; xor edx, edx; xor ecx, ecx
    mov r8, rsp; mov r9d, 32; call xpe_hkdf_expand_label
    mov rdi, rbx; call xtls_tr_data; mov rdi, rax; mov rsi, rdx; lea rdx, [rsp+32]; call xpe_sha256_raw
    mov rdi, rsp; mov esi, 32; lea rdx, [rsp+32]; mov ecx, 32; mov r8, r12; call xpe_hmac_sha256_raw
    add rsp, 96; pop r12; pop rbx; pop rbp; ret

# xtls13_app_schedule(rdi=conn, rsi=c_ap32, rdx=s_ap32)
xtls13_app_schedule:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 192
    mov rbx, rdi; mov qword ptr [rsp+160], rsi; mov qword ptr [rsp+168], rdx
    mov rdi, rsp; xor esi, esi; mov edx, 32; call xpe_memset
    mov rdi, rsp; xor esi, esi; lea rdx, [rsp+32]; call xpe_sha256_raw
    lea rdi, [rbx+976]; lea rsi, [rip+.Lxstr_derived]; lea rdx, [rsp+32]; mov ecx, 32
    lea r8, [rsp+64]; mov r9d, 32; call xpe_hkdf_expand_label
    lea rdi, [rsp+64]; mov esi, 32; mov rdx, rsp; mov ecx, 32; lea r8, [rsp+96]; call xpe_hmac_sha256_raw
    mov rdi, rbx; call xtls_tr_data; mov rdi, rax; mov rsi, rdx; lea rdx, [rsp+128]; call xpe_sha256_raw
    lea rdi, [rsp+96]; lea rsi, [rip+.Lxstr_cap]; lea rdx, [rsp+128]; mov ecx, 32
    mov r8, qword ptr [rsp+160]; mov r9d, 32; call xpe_hkdf_expand_label
    lea rdi, [rsp+96]; lea rsi, [rip+.Lxstr_sap]; lea rdx, [rsp+128]; mov ecx, 32
    mov r8, qword ptr [rsp+168]; mov r9d, 32; call xpe_hkdf_expand_label
    add rsp, 192; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 3. Legacy Key Block & Finished (TLS 1.2 / DTLS 1.2 / TLS 1.1 / TLS 1.0 / DTLS 1.0 / SSL 3.0)
# ============================================================================
# xtls_legacy_derive(rdi=conn, rsi=pms, rdx=pms_len)
xtls_legacy_derive:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 224
    # [rsp+0..63]: seed64, [rsp+64..191]: kb(128B)
    mov rbx, rdi; mov qword ptr [rsp+192], rsi; mov qword ptr [rsp+200], rdx
    mov rdi, rsp; lea rsi, [rbx+160]; mov edx, 64; call xpe_memcpy
    mov rax, qword ptr [rbx+48]
    cmp eax, 0x0303; je .Lxld_12
    cmp eax, 0xFEFD; je .Lxld_12
    cmp eax, 0x0300; je .Lxld_ssl3
    # TLS 1.0/1.1/DTLS 1.0
    mov rdi, qword ptr [rsp+192]; mov rsi, qword ptr [rsp+200]
    lea rdx, [rip+.Lxstr_ms]; mov rcx, rsp; mov r8d, 64; lea r9, [rbx+928]
    push 48; call xpe_tls10_prf; add rsp, 8
    mov rdi, rsp; lea rsi, [rbx+192]; mov edx, 32; call xpe_memcpy
    lea rdi, [rsp+32]; lea rsi, [rbx+160]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+928]; mov esi, 48; lea rdx, [rip+.Lxstr_ke]
    mov rcx, rsp; mov r8d, 64; lea r9, [rsp+64]
    push 104; call xpe_tls10_prf; add rsp, 8
    cmp qword ptr [rbx+16], 0; jne 1f
    lea rdi, [rbx+320]; lea rsi, [rsp+64];  mov edx, 20; call xpe_memcpy
    lea rdi, [rbx+352]; lea rsi, [rsp+84];  mov edx, 20; call xpe_memcpy
    lea rdi, [rbx+224]; lea rsi, [rsp+104]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+256]; lea rsi, [rsp+120]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+288]; lea rsi, [rsp+136]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+304]; lea rsi, [rsp+152]; mov edx, 16; call xpe_memcpy; jmp 9f
1:  lea rdi, [rbx+352]; lea rsi, [rsp+64];  mov edx, 20; call xpe_memcpy
    lea rdi, [rbx+320]; lea rsi, [rsp+84];  mov edx, 20; call xpe_memcpy
    lea rdi, [rbx+256]; lea rsi, [rsp+104]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+224]; lea rsi, [rsp+120]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+304]; lea rsi, [rsp+136]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+288]; lea rsi, [rsp+152]; mov edx, 16; call xpe_memcpy; jmp 9f

.Lxld_ssl3:
    mov rdi, qword ptr [rsp+192]; mov rsi, qword ptr [rsp+200]
    mov rdx, rsp; mov ecx, 64; lea r8, [rbx+928]; mov r9d, 48; call xpe_ssl3_prf
    mov rdi, rsp; lea rsi, [rbx+192]; mov edx, 32; call xpe_memcpy
    lea rdi, [rsp+32]; lea rsi, [rbx+160]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+928]; mov esi, 48; mov rdx, rsp; mov ecx, 64; lea r8, [rsp+64]; mov r9d, 72
    call xpe_ssl3_prf
    cmp qword ptr [rbx+16], 0; jne 2f
    lea rdi, [rbx+320]; lea rsi, [rsp+64];  mov edx, 20; call xpe_memcpy
    lea rdi, [rbx+352]; lea rsi, [rsp+84];  mov edx, 20; call xpe_memcpy
    lea rdi, [rbx+224]; lea rsi, [rsp+104]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+256]; lea rsi, [rsp+120]; mov edx, 16; call xpe_memcpy; jmp 3f
2:  lea rdi, [rbx+352]; lea rsi, [rsp+64];  mov edx, 20; call xpe_memcpy
    lea rdi, [rbx+320]; lea rsi, [rsp+84];  mov edx, 20; call xpe_memcpy
    lea rdi, [rbx+256]; lea rsi, [rsp+104]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+224]; lea rsi, [rsp+120]; mov edx, 16; call xpe_memcpy
3:  lea rdi, [rbx+384]; lea rsi, [rbx+224]; mov edx, 16; call xpe_rc4_init
    lea rdi, [rbx+656]; lea rsi, [rbx+256]; mov edx, 16; call xpe_rc4_init; jmp 9f

.Lxld_12:
    mov rdi, qword ptr [rsp+192]; mov rsi, qword ptr [rsp+200]
    lea rdx, [rip+.Lxstr_ms]; mov rcx, rsp; mov r8d, 64; lea r9, [rbx+928]
    push 48; call xpe_tls12_prf; add rsp, 8
    mov rdi, rsp; lea rsi, [rbx+192]; mov edx, 32; call xpe_memcpy
    lea rdi, [rsp+32]; lea rsi, [rbx+160]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+928]; mov esi, 48; lea rdx, [rip+.Lxstr_ke]
    mov rcx, rsp; mov r8d, 64; lea r9, [rsp+64]
    push 40; call xpe_tls12_prf; add rsp, 8
    cmp qword ptr [rbx+16], 0; jne 4f
    lea rdi, [rbx+224]; lea rsi, [rsp+64]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+256]; lea rsi, [rsp+80]; mov edx, 16; call xpe_memcpy
    mov eax, dword ptr [rsp+96];  mov dword ptr [rbx+288], eax
    mov eax, dword ptr [rsp+100]; mov dword ptr [rbx+304], eax; jmp 9f
4:  lea rdi, [rbx+256]; lea rsi, [rsp+64]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+224]; lea rsi, [rsp+80]; mov edx, 16; call xpe_memcpy
    mov eax, dword ptr [rsp+96];  mov dword ptr [rbx+304], eax
    mov eax, dword ptr [rsp+100]; mov dword ptr [rbx+288], eax
9:  mov qword ptr [rbx+33088+336], 0                # invalidate write AES cache (#538)
    mov qword ptr [rbx+33472+336], 0                # invalidate read AES cache (#538)
    add rsp, 224; pop r12; pop rbx; pop rbp; ret

# xtls_legacy_fin_data(rdi=conn, rsi=is_srv, rdx=out36) -> rax=fin_len(12|36)
xtls_legacy_fin_data:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 64
    mov rbx, rdi; mov qword ptr [rsp+48], rsi; mov r12, rdx
    mov rax, qword ptr [rbx+48]
    cmp eax, 0x0303; je 1f; cmp eax, 0xFEFD; je 1f
    mov rdi, rbx; call xtls_tr_data; mov rdi, rax; mov rsi, rdx; mov rdx, rsp; call xpe_md5_raw
    mov rdi, rbx; call xtls_tr_data; mov rdi, rax; mov rsi, rdx; lea rdx, [rsp+16]; call xpe_sha1_raw
    cmp qword ptr [rbx+48], 0x0300; je 2f
    lea rdx, [rip+.Lxstr_cfin]; lea rax, [rip+.Lxstr_sfin]
    cmp qword ptr [rsp+48], 0; cmovne rdx, rax
    lea rdi, [rbx+928]; mov esi, 48; mov rcx, rsp; mov r8d, 36; mov r9, r12
    push 12; call xpe_tls10_prf; add rsp, 8
    mov eax, 12; jmp 9f
2:  lea rdi, [rbx+928]; mov esi, 48; mov rdx, rsp; mov ecx, 36; mov r8, r12; mov r9d, 36
    call xpe_ssl3_prf
    cmp qword ptr [rsp+48], 0; je 21f
    xor qword ptr [r12], 0x5352
21: mov eax, 36; jmp 9f
1:  mov rdi, rbx; call xtls_tr_data; mov rdi, rax; mov rsi, rdx; mov rdx, rsp; call xpe_sha256_raw
    lea rdx, [rip+.Lxstr_cfin]; lea rax, [rip+.Lxstr_sfin]
    cmp qword ptr [rsp+48], 0; cmovne rdx, rax
    lea rdi, [rbx+928]; mov esi, 48; mov rcx, rsp; mov r8d, 32; mov r9, r12
    push 12; call xpe_tls12_prf; add rsp, 8
    mov eax, 12
9:  add rsp, 64; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 4. SSL 2.0 Client & Server Handshakes (0x0002, Opt-In Only!)
# ============================================================================
xtls_hs_ssl2_client:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 224
    # [rsp+0..15]: chal, [rsp+16..31]: conn_id, [rsp+32..47]: mk, [rsp+48..191]: scratch
    mov rbx, rdi; mov qword ptr [rbx+48], 0x0002
    mov rdi, rsp; mov esi, 16; call xpe_getrandom
    test rax, rax; jnz 8f
    lea r12, [rsp+48]
    mov byte ptr [r12+0], 1; mov byte ptr [r12+1], 0; mov byte ptr [r12+2], 2
    mov byte ptr [r12+3], 0; mov byte ptr [r12+4], 3; mov word ptr [r12+5], 0
    mov byte ptr [r12+7], 0; mov byte ptr [r12+8], 16
    mov byte ptr [r12+9], 1; mov byte ptr [r12+10], 0; mov byte ptr [r12+11], 0x80
    lea rdi, [r12+12]; mov rsi, rsp; mov edx, 16; call xpe_memcpy
    mov rdi, rbx; mov esi, 0x16; mov rdx, r12; mov ecx, 28; call xtls_send_record
    test rax, rax; js 8f
    mov edi, 2048; call r13; mov r12, rax
    mov rdi, rbx; mov rsi, r12; mov edx, 2048; call xtls_recv_record
    cmp rax, 27; jl 8f
    cmp byte ptr [r12+0], 4; jne 8f
    lea rdi, [rsp+16]; lea rsi, [r12+rax-16]; mov edx, 16; call xpe_memcpy
    lea rdi, [rsp+32]; mov esi, 16; call xpe_getrandom
    test rax, rax; jnz 8f
    lea r12, [rsp+48]
    mov byte ptr [r12+0], 2; mov byte ptr [r12+1], 1; mov byte ptr [r12+2], 0; mov byte ptr [r12+3], 0x80
    mov byte ptr [r12+4], 0; mov byte ptr [r12+5], 16; mov dword ptr [r12+6], 0
    lea rdi, [r12+10]; lea rsi, [rsp+32]; mov edx, 16; call xpe_memcpy
    mov rdi, rbx; mov esi, 0x16; mov rdx, r12; mov ecx, 26; call xtls_send_record
    test rax, rax; js 8f
    lea rdi, [rsp+48]; lea rsi, [rsp+32]; mov edx, 16; call xpe_memcpy
    mov byte ptr [rsp+64], '0'
    lea rdi, [rsp+65]; mov rsi, rsp; mov edx, 16; call xpe_memcpy
    lea rdi, [rsp+81]; lea rsi, [rsp+16]; mov edx, 16; call xpe_memcpy
    lea rdi, [rsp+48]; mov esi, 49; lea rdx, [rbx+256]; call xpe_md5_raw
    mov byte ptr [rsp+64], '1'
    lea rdi, [rsp+48]; mov esi, 49; lea rdx, [rbx+224]; call xpe_md5_raw
    lea rdi, [rbx+384]; lea rsi, [rbx+224]; mov edx, 16; call xpe_rc4_init
    lea rdi, [rbx+656]; lea rsi, [rbx+256]; mov edx, 16; call xpe_rc4_init
    mov qword ptr [rbx+96], 3; mov qword ptr [rbx+64], 0; mov qword ptr [rbx+72], 0
    mov byte ptr [rsp+48], 3
    lea rdi, [rsp+49]; lea rsi, [rsp+16]; mov edx, 16; call xpe_memcpy
    mov rdi, rbx; mov esi, 0x16; lea rdx, [rsp+48]; mov ecx, 17; call xtls_send_record
    test rax, rax; js 8f
    mov rdi, rbx; lea rsi, [rsp+48]; mov edx, 64; call xtls_recv_record
    cmp rax, 17; jne 8f; cmp byte ptr [rsp+48], 5; jne 8f
    lea rdi, [rsp+49]; mov rsi, rsp; mov edx, 16; call xpe_ct_memcmp; test eax, eax; jnz 8f
    mov rdi, rbx; lea rsi, [rsp+48]; mov edx, 64; call xtls_recv_record
    cmp rax, 17; jne 8f; cmp byte ptr [rsp+48], 6; jne 8f
    xor eax, eax; jmp 9f
8:  mov rax, -1
9:  add rsp, 224; pop r12; pop rbx; pop rbp; ret

xtls_hs_ssl2_server:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 224
    mov rbx, rdi
    cmp rdx, 16; jb 8f
    mov rdi, rsp; lea rsi, [rsi+rdx-16]; mov edx, 16; call xpe_memcpy
    lea rdi, [rsp+16]; mov esi, 16; call xpe_getrandom
    test rax, rax; jnz 8f
    mov r12, qword ptr [rbx+1104]                   # cert_der_len
    lea rdi, [r12+64]; call r13; mov qword ptr [rsp+200], rax
    mov byte ptr [rax+0], 4; mov byte ptr [rax+1], 0; mov byte ptr [rax+2], 1
    mov byte ptr [rax+3], 0; mov byte ptr [rax+4], 2
    mov edx, r12d; xchg dl, dh; mov word ptr [rax+5], dx; xchg dl, dh
    mov byte ptr [rax+7], 0; mov byte ptr [rax+8], 3
    mov byte ptr [rax+9], 0; mov byte ptr [rax+10], 16
    lea rdi, [rax+11]; lea rsi, [rbx+1112]; mov rdx, r12; call xpe_memcpy
    mov rax, qword ptr [rsp+200]; lea rax, [rax+11+r12]
    mov byte ptr [rax+0], 1; mov byte ptr [rax+1], 0; mov byte ptr [rax+2], 0x80
    lea rdi, [rax+3]; lea rsi, [rsp+16]; mov edx, 16; call xpe_memcpy
    mov rdi, rbx; mov esi, 0x16; mov rdx, qword ptr [rsp+200]; lea rcx, [r12+30]
    call xtls_send_record; test rax, rax; js 8f
    mov rdi, rbx; lea rsi, [rsp+48]; mov edx, 128; call xtls_recv_record
    cmp rax, 26; jl 8f; cmp byte ptr [rsp+48], 2; jne 8f
    lea rdi, [rsp+32]; lea rsi, [rsp+58]; mov edx, 16; call xpe_memcpy
    lea rdi, [rsp+48]; lea rsi, [rsp+32]; mov edx, 16; call xpe_memcpy
    mov byte ptr [rsp+64], '0'
    lea rdi, [rsp+65]; mov rsi, rsp; mov edx, 16; call xpe_memcpy
    lea rdi, [rsp+81]; lea rsi, [rsp+16]; mov edx, 16; call xpe_memcpy
    lea rdi, [rsp+48]; mov esi, 49; lea rdx, [rbx+224]; call xpe_md5_raw
    mov byte ptr [rsp+64], '1'
    lea rdi, [rsp+48]; mov esi, 49; lea rdx, [rbx+256]; call xpe_md5_raw
    lea rdi, [rbx+384]; lea rsi, [rbx+224]; mov edx, 16; call xpe_rc4_init
    lea rdi, [rbx+656]; lea rsi, [rbx+256]; mov edx, 16; call xpe_rc4_init
    mov qword ptr [rbx+96], 3; mov qword ptr [rbx+64], 0; mov qword ptr [rbx+72], 0
    mov rdi, rbx; lea rsi, [rsp+48]; mov edx, 64; call xtls_recv_record
    cmp rax, 17; jne 8f; cmp byte ptr [rsp+48], 3; jne 8f
    lea rdi, [rsp+49]; lea rsi, [rsp+16]; mov edx, 16; call xpe_ct_memcmp; test eax, eax; jnz 8f
    mov byte ptr [rsp+48], 5; lea rdi, [rsp+49]; mov rsi, rsp; mov edx, 16; call xpe_memcpy
    mov rdi, rbx; mov esi, 0x16; lea rdx, [rsp+48]; mov ecx, 17; call xtls_send_record; test rax, rax; js 8f
    mov byte ptr [rsp+48], 6; lea rdi, [rsp+49]; lea rsi, [rsp+16]; mov edx, 16; call xpe_memcpy
    mov rdi, rbx; mov esi, 0x16; lea rdx, [rsp+48]; mov ecx, 17; call xtls_send_record; test rax, rax; js 8f
    xor eax, eax; jmp 9f
8:  mov rax, -1
9:  add rsp, 224; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 4b. X.509 Leaf Cert Parser, SAN/CN Hostname Matcher, Server Sig Verify,
#     Cipher Suite & RFC 8446 §4.1.3 Downgrade Sentinel Validator (C7, H10)
# ============================================================================
.Lxoid_ed25519_3:  .byte 0x2B,0x65,0x70
.Lxoid_ecpubkey_7: .byte 0x2A,0x86,0x48,0xCE,0x3D,0x02,0x01
.Lxoid_p256_8:     .byte 0x2A,0x86,0x48,0xCE,0x3D,0x03,0x01,0x07
.Lxoid_san_3:      .byte 0x55,0x1D,0x11
.Lxoid_cn_3:       .byte 0x55,0x04,0x03
.p2align 3
.Lxtls_dg_12:      .byte 0x44,0x4F,0x57,0x4E,0x47,0x52,0x44,0x01  # "DOWNGRD\x01"
.Lxtls_dg_11:      .byte 0x44,0x4F,0x57,0x4E,0x47,0x52,0x44,0x00  # "DOWNGRD\x00"

# xtls_der_tlv(rdi=ptr, rsi=end) -> rax=tag (or -1), rcx=val_ptr, rdx=val_len, r8=next_ptr
xtls_der_tlv:
    cmp rdi, rsi; jae 8f
    movzx r9d, byte ptr [rdi]; inc rdi              # tag
    cmp rdi, rsi; jae 8f
    movzx r10d, byte ptr [rdi]; inc rdi             # len byte
    test r10d, 0x80; jnz 1f
    mov rdx, r10; jmp 3f
1:  and r10d, 0x7F
    test r10d, r10d; jz 8f
    cmp r10d, 3; ja 8f
    lea r11, [rdi + r10]; cmp r11, rsi; ja 8f
    xor edx, edx
2:  shl rdx, 8
    movzx eax, byte ptr [rdi]; inc rdi
    or rdx, rax
    dec r10d; jnz 2b
3:  mov r11, rsi; sub r11, rdi                      # remaining
    cmp rdx, r11; ja 8f
    mov rcx, rdi                                    # val_ptr
    lea r8, [rdi + rdx]                             # next_ptr
    mov rax, r9                                     # tag
    ret
8:  mov rax, -1; xor ecx, ecx; xor edx, edx; xor r8d, r8d; ret

# xtls_dns_match(rdi=pat, rsi=plen, rdx=host, rcx=hlen) -> rax=1 match, 0 no match
xtls_dns_match:
    test rsi, rsi; jz 8f
    test rcx, rcx; jz 8f
    cmp rsi, rcx; jne 2f
    xor r8d, r8d
1:  cmp r8, rsi; jae 7f
    movzx eax, byte ptr [rdi + r8]
    movzx r9d, byte ptr [rdx + r8]
    lea r10d, [eax - 'A']; cmp r10d, 25; ja 11f; or eax, 0x20
11: lea r10d, [r9d - 'A']; cmp r10d, 25; ja 12f; or r9d, 0x20
12: cmp eax, r9d; jne 8f
    inc r8; jmp 1b
2:  cmp rsi, 3; jb 8f
    cmp byte ptr [rdi+0], '*'; jne 8f
    cmp byte ptr [rdi+1], '.'; jne 8f
    xor r8d, r8d
3:  cmp r8, rcx; jae 8f
    cmp byte ptr [rdx + r8], '.'; je 4f
    inc r8; jmp 3b
4:  test r8, r8; jz 8f
    mov r9, rcx; sub r9, r8                         # host suffix len
    lea r10, [rsi - 1]                              # pat suffix len
    cmp r9, r10; jne 8f
    xor r11d, r11d
5:  cmp r11, r10; jae 7f
    movzx eax, byte ptr [rdi + r11 + 1]
    lea r9, [r8 + r11]
    movzx r9d, byte ptr [rdx + r9]
    push rcx
    lea ecx, [eax - 'A']; cmp ecx, 25; ja 51f; or eax, 0x20
51: lea ecx, [r9d - 'A']; cmp ecx, 25; ja 52f; or r9d, 0x20
52: pop rcx
    cmp eax, r9d; jne 8f
    inc r11; jmp 5b
7:  mov eax, 1; ret
8:  xor eax, eax; ret

# xtls_parse_verify_leaf_cert(rdi=der, rsi=dlen, rdx=host, rcx=hlen, r8=out_pub65)
#   -> rax=1 (Ed25519), 2 (P-256), or -1 (fail)
xtls_parse_verify_leaf_cert:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14
    sub rsp, 120
    # [0]=host, [8]=hlen, [16]=out_pub65, [24]=subj_ptr, [32]=subj_end,
    # [40]=san_ptr, [48]=san_end, [56]=key_type, [64]=tbs_cur, [72]=tbs_end,
    # [80]=spki_end, [88]=spki_after_alg, [96]=alg_end, [104]=scratch1, [112]=scratch2
    mov qword ptr [rsp+0],  rdx
    mov qword ptr [rsp+8],  rcx
    mov qword ptr [rsp+16], r8
    mov qword ptr [rsp+40], 0
    mov qword ptr [rsp+48], 0
    mov qword ptr [rsp+56], 0

    # 1. Certificate SEQUENCE (0x30)
    add rsi, rdi
    call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_fail
    # 2. tbsCertificate SEQUENCE (0x30)
    mov rdi, rcx; lea rsi, [rcx + rdx]; call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_fail
    mov rbx, rcx                                    # tbs_cur
    lea r12, [rcx + rdx]                            # tbs_end
    mov qword ptr [rsp+72], r12

    # Optional [0] version
    mov rdi, rbx; mov rsi, r12; call xtls_der_tlv
    test rax, rax; js .Lxplc_fail
    cmp rax, 0xA0; jne 1f
    mov rdi, r8; mov rsi, r12; call xtls_der_tlv
1:  cmp rax, 0x02; jne .Lxplc_fail                  # serialNumber
    mov rdi, r8; mov rsi, r12; call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_fail                  # signature
    mov rdi, r8; mov rsi, r12; call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_fail                  # issuer
    mov rdi, r8; mov rsi, r12; call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_fail                  # validity
    mov rdi, r8; mov rsi, r12; call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_fail                  # subject
    mov qword ptr [rsp+24], rcx
    lea rax, [rcx + rdx]; mov qword ptr [rsp+32], rax
    mov rdi, r8; mov rsi, r12; call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_fail                  # subjectPublicKeyInfo
    mov qword ptr [rsp+64], r8                      # tbs_cur after SPKI
    mov rdi, rcx; lea rsi, [rcx + rdx]
    mov qword ptr [rsp+80], rsi                     # spki_end
    call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_fail                  # algorithm SEQUENCE
    mov qword ptr [rsp+88], r8                      # spki_after_alg
    mov rdi, rcx; lea rsi, [rcx + rdx]
    mov qword ptr [rsp+96], rsi                     # alg_end
    call xtls_der_tlv
    cmp rax, 0x06; jne .Lxplc_fail                  # alg_oid
    # Check Ed25519 OID (3B)
    cmp rdx, 3; jne .Lxplc_chk_ec
    mov rdi, rcx; lea rsi, [rip + .Lxoid_ed25519_3]; mov edx, 3; call xpe_ct_memcmp
    test eax, eax; jnz .Lxplc_fail
    mov rdi, qword ptr [rsp+88]; mov rsi, qword ptr [rsp+80]; call xtls_der_tlv
    cmp rax, 0x03; jne .Lxplc_fail
    cmp rdx, 33; jne .Lxplc_fail
    cmp byte ptr [rcx], 0; jne .Lxplc_fail
    mov rdi, qword ptr [rsp+16]; lea rsi, [rcx+1]; mov edx, 32; call xpe_memcpy
    mov qword ptr [rsp+56], 1
    jmp .Lxplc_spki_ok

.Lxplc_chk_ec:
    cmp rdx, 7; jne .Lxplc_fail
    mov qword ptr [rsp+104], r8                     # alg_next (param OID)
    mov rdi, rcx; lea rsi, [rip + .Lxoid_ecpubkey_7]; mov edx, 7; call xpe_ct_memcmp
    test eax, eax; jnz .Lxplc_fail
    mov rdi, qword ptr [rsp+104]; mov rsi, qword ptr [rsp+96]; call xtls_der_tlv
    cmp rax, 0x06; jne .Lxplc_fail
    cmp rdx, 8; jne .Lxplc_fail
    mov rdi, rcx; lea rsi, [rip + .Lxoid_p256_8]; mov edx, 8; call xpe_ct_memcmp
    test eax, eax; jnz .Lxplc_fail
    mov rdi, qword ptr [rsp+88]; mov rsi, qword ptr [rsp+80]; call xtls_der_tlv
    cmp rax, 0x03; jne .Lxplc_fail
    cmp rdx, 66; jne .Lxplc_fail
    cmp byte ptr [rcx], 0; jne .Lxplc_fail
    cmp byte ptr [rcx+1], 4; jne .Lxplc_fail
    mov rdi, qword ptr [rsp+16]; lea rsi, [rcx+1]; mov edx, 65; call xpe_memcpy
    mov qword ptr [rsp+56], 2

.Lxplc_spki_ok:
    cmp qword ptr [rsp+8], 0; je .Lxplc_ok          # hlen == 0 (IP/empty) -> ok

    # Scan remaining TBS fields for [3] extensions (0xA3)
    mov rbx, qword ptr [rsp+64]
    mov r12, qword ptr [rsp+72]
.Lxplc_ext_scan:
    cmp rbx, r12; jae .Lxplc_chk_host
    mov rdi, rbx; mov rsi, r12; call xtls_der_tlv
    test rax, rax; js .Lxplc_chk_host
    mov rbx, r8
    cmp rax, 0xA3; jne .Lxplc_ext_scan
    mov rdi, rcx; lea rsi, [rcx + rdx]; call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_chk_host
    mov rbx, rcx; lea r12, [rcx + rdx]
.Lxplc_ext_lp:
    cmp rbx, r12; jae .Lxplc_chk_host
    mov rdi, rbx; mov rsi, r12; call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_chk_host
    mov rbx, r8
    mov rdi, rcx; lea r14, [rcx + rdx]; mov rsi, r14; call xtls_der_tlv
    cmp rax, 0x06; jne .Lxplc_ext_lp
    cmp rdx, 3; jne .Lxplc_ext_lp
    mov qword ptr [rsp+104], r8
    mov rdi, rcx; lea rsi, [rip + .Lxoid_san_3]; mov edx, 3; call xpe_ct_memcmp
    test eax, eax; jnz .Lxplc_ext_lp
    mov rdi, qword ptr [rsp+104]; mov rsi, r14; call xtls_der_tlv
    cmp rax, 0x01; jne 2f
    mov rdi, r8; mov rsi, r14; call xtls_der_tlv
2:  cmp rax, 0x04; jne .Lxplc_chk_host
    mov qword ptr [rsp+40], rcx
    lea rax, [rcx + rdx]; mov qword ptr [rsp+48], rax

.Lxplc_chk_host:
    mov rdi, qword ptr [rsp+40]
    test rdi, rdi; jz .Lxplc_chk_cn
    mov rsi, qword ptr [rsp+48]; call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_chk_cn
    mov rbx, rcx; lea r12, [rcx + rdx]
    xor r14d, r14d                                  # has_dns_san
.Lxplc_san_lp:
    cmp rbx, r12; jae .Lxplc_san_done
    mov rdi, rbx; mov rsi, r12; call xtls_der_tlv
    test rax, rax; js .Lxplc_san_done
    mov rbx, r8
    cmp rax, 0x82; jne .Lxplc_san_lp                # dNSName
    mov r14d, 1
    mov rdi, rcx; mov rsi, rdx; mov rdx, qword ptr [rsp+0]; mov rcx, qword ptr [rsp+8]
    call xtls_dns_match
    test eax, eax; jnz .Lxplc_ok
    jmp .Lxplc_san_lp
.Lxplc_san_done:
    test r14d, r14d; jnz .Lxplc_fail

.Lxplc_chk_cn:
    mov rbx, qword ptr [rsp+24]
    mov r12, qword ptr [rsp+32]
.Lxplc_rdn_lp:
    cmp rbx, r12; jae .Lxplc_fail
    mov rdi, rbx; mov rsi, r12; call xtls_der_tlv
    cmp rax, 0x31; jne .Lxplc_fail
    mov rbx, r8
    mov qword ptr [rsp+104], rcx
    lea rax, [rcx + rdx]; mov qword ptr [rsp+112], rax
.Lxplc_atv_lp:
    mov rdi, qword ptr [rsp+104]; mov rsi, qword ptr [rsp+112]
    cmp rdi, rsi; jae .Lxplc_rdn_lp
    call xtls_der_tlv
    cmp rax, 0x30; jne .Lxplc_rdn_lp
    mov qword ptr [rsp+104], r8
    mov rdi, rcx; lea r14, [rcx + rdx]; mov rsi, r14; call xtls_der_tlv
    cmp rax, 0x06; jne .Lxplc_atv_lp
    cmp rdx, 3; jne .Lxplc_atv_lp
    push r8
    mov rdi, rcx; lea rsi, [rip + .Lxoid_cn_3]; mov edx, 3; call xpe_ct_memcmp
    pop rdi
    test eax, eax; jnz .Lxplc_atv_lp
    mov rsi, r14; call xtls_der_tlv
    test rax, rax; js .Lxplc_atv_lp
    mov rdi, rcx; mov rsi, rdx; mov rdx, qword ptr [rsp+0]; mov rcx, qword ptr [rsp+8]
    call xtls_dns_match
    test eax, eax; jnz .Lxplc_ok
    jmp .Lxplc_atv_lp

.Lxplc_ok:
    mov rax, qword ptr [rsp+56]; jmp .Lxplc_ret
.Lxplc_fail:
    mov rax, -1
.Lxplc_ret:
    add rsp, 120; pop r14; pop r12; pop rbx; pop rbp; ret

# xtls_verify_server_sig(rdi=key_type, rsi=pub65, rdx=msg, rcx=mlen, r8=scheme, r9=sig, [rsp+8]=sig_len) -> rax=1|0
xtls_verify_server_sig:
    mov r10, qword ptr [rsp+8]                      # sig_len
    cmp rdi, 1; je 1f
    cmp rdi, 2; je 2f
    xor eax, eax; ret
1:  cmp r8d, 0x0807; jne 8f
    cmp r10, 64; jne 8f
    mov rdi, rsi; mov rsi, rdx; mov rdx, rcx; mov rcx, r9
    jmp xpe_ed25519_verify_raw
2:  cmp r8d, 0x0403; jne 8f
    cmp r10, 8; jb 8f
    cmp r10, 80; ja 8f
    mov rdi, rsi; mov rsi, rdx; mov rdx, rcx; mov rcx, r9; mov r8, r10
    jmp xpe_ecdsa_p256_verify_der
8:  xor eax, eax; ret

# xtls_check_client_sh(rdi=conn, rsi=neg_ver) -> rax=0 ok, -1 reject (H10: cipher + downgrade sentinel)
xtls_check_client_sh:
    mov r8, qword ptr [rdi + XTLS_CIPHER]
    cmp esi, 0x0304; je 1f
    cmp esi, 0xFEFC; je 1f
    cmp esi, 0x0303; je 2f
    cmp esi, 0xFEFD; je 2f
    cmp esi, 0x0300; je 3f
    cmp r8d, 0x002F; jne 8f
    jmp 4f
1:  cmp r8d, 0x1301; je 4f
    cmp r8d, 0x1303; jne 8f
    jmp 4f
2:  cmp r8d, 0xC02B; je 4f
    cmp r8d, 0xC02F; jne 8f
    jmp 4f
3:  cmp r8d, 0x0005; jne 8f
4:  mov r9, qword ptr [rdi + XTLS_MAX_VER]
    mov r10, qword ptr [rdi + XTLS_SERVER_RANDOM + 24]
    mov r11, qword ptr [rip + .Lxtls_dg_12]
    mov rcx, qword ptr [rip + .Lxtls_dg_11]
    cmp r9d, 0x0304; je 5f
    cmp r9d, 0xFEFC; jne 6f
5:  cmp esi, 0x0304; je 7f
    cmp esi, 0xFEFC; je 7f
    cmp r10, r11; je 8f
    cmp r10, rcx; je 8f
    jmp 7f
6:  cmp r9d, 0x0303; je 61f
    cmp r9d, 0xFEFD; jne 7f
61: cmp esi, 0x0303; je 7f
    cmp esi, 0xFEFD; je 7f
    cmp r10, rcx; je 8f
7:  xor eax, eax; ret
8:  mov rax, -1; ret

# ============================================================================
# 5. Client Handshake (ALL 9 VERSIONS!)
# ============================================================================
# xtls_handshake_client(rdi=conn, rsi=host_cstr) -> rax=0|-1
xtls_handshake_client:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 864
    # [rsp+0..31]:   cli_x25519_priv, [rsp+32..63]: cli_x25519_pub
    # [rsp+64..135]: peer_pub[72] (32B X25519 or 65B P-256)
    # [rsp+136..167]: shared/c_ap, [rsp+168..199]: s_ap/sid
    # [rsp+200..231]: cookie (DTLS HVR), [rsp+232]: cookie_len
    # [rsp+240]: msg_buf (65536B), [rsp+248]: pos/len_off, [rsp+256]: neg_ver
    # [rsp+264]: peer_ks_group / ske_group, [rsp+272]: sh_len, [rsp+280]: pre_tr_len/ch1_tr_len
    # [rsp+288]: fin_len, [rsp+296]: host_cstr, [rsp+304]: sni_len
    # [rsp+312]: ks_group (0x001D / 0x0017), [rsp+320]: hrr_done, [rsp+328]: hrr_group
    # [rsp+336]: hrr_cookie_ptr, [rsp+344]: hrr_cookie_len
    # [rsp+352..383]: cli_p256_priv[32], [rsp+384..455]: cli_p256_pub[65]
    # [rsp+464..503]: tmp40 (IP parse / 36B message_hash)
    # [rsp+512]: start_off, [rsp+520]: scratch1, [rsp+528]: scratch2, [rsp+536]: scratch3
    mov rbx, rdi
    mov qword ptr [rsp+296], rsi
    cmp qword ptr [rbx+40], 0x0002; jne 1f
    call xtls_hs_ssl2_client; jmp .Lxhc_ret

1:  # Validate SNI hostname (issue #280): omit if empty or IPv4/IPv6, error if > 255B
    mov qword ptr [rsp+304], 0
    mov rax, qword ptr [rsp+296]
    test rax, rax; jz 102f
    cmp byte ptr [rax], 0; je 102f
    mov rdi, rax; lea rsi, [rsp+464]; call xpe_parse_ipv4
    test rax, rax; jnz 102f
    mov rdi, qword ptr [rsp+296]; lea rsi, [rsp+464]; call xpe_parse_ipv6
    test rax, rax; jnz 102f
    mov rdi, qword ptr [rsp+296]; call xpe_strlen
    cmp rax, 255; ja .Lxhc_sni_err
    mov qword ptr [rsp+304], rax

102: lea rdi, [rbx+160]; mov esi, 32; call xpe_getrandom
    test rax, rax; jnz .Lxhc_err
    lea rdi, [rsp+168]; mov esi, 32; call xpe_getrandom
    test rax, rax; jnz .Lxhc_err
    mov rdi, rsp; mov esi, 32; call xpe_getrandom
    test rax, rax; jnz .Lxhc_err
    lea rdi, [rsp+32]; mov rsi, rsp; lea rdx, [rip+.Lx_x25519_g9]; call xpe_x25519_raw
    test rax, rax; js .Lxhc_err
    mov qword ptr [rsp+232], 0
    mov qword ptr [rsp+312], 0x001D
    mov qword ptr [rsp+320], 0
    mov qword ptr [rsp+328], 0
    mov qword ptr [rsp+336], 0
    mov qword ptr [rsp+344], 0
    mov edi, 65536; call r13
    test rax, rax; jz .Lxhc_err
    mov r12, rax; mov qword ptr [rsp+240], rax

.Lxhc_send_ch:
    cmp qword ptr [rsp+320], 0; jne 103f
    mov qword ptr [rbx+2144], 0
103: mov rax, qword ptr [rbx+40]
    cmp qword ptr [rbx+24], 0; jne 10f
    mov ecx, 0x0303; cmp eax, 0x0304; cmove eax, ecx; jmp 11f
10: mov ecx, 0xFEFD; cmp eax, 0xFEFC; cmove eax, ecx
11: mov qword ptr [rbx+48], rax
    xchg al, ah; mov word ptr [r12+0], ax; xchg al, ah
    lea rdi, [r12+2]; lea rsi, [rbx+160]; mov edx, 32; call xpe_memcpy
    mov ecx, 34
    cmp qword ptr [rbx+24], 0; jne 12f
    mov byte ptr [r12+rcx], 32; inc rcx
    mov qword ptr [rsp+520], rcx
    lea rdi, [r12+rcx]; lea rsi, [rsp+168]; mov edx, 32; call xpe_memcpy
    mov rcx, qword ptr [rsp+520]; add rcx, 32; jmp 13f
12: mov byte ptr [r12+rcx], 0; inc rcx
    mov rax, qword ptr [rsp+232]; mov byte ptr [r12+rcx], al; inc rcx
    test rax, rax; jz 13f
    mov qword ptr [rsp+520], rcx; mov qword ptr [rsp+528], rax
    lea rdi, [r12+rcx]; lea rsi, [rsp+200]; mov rdx, rax; call xpe_memcpy
    mov rcx, qword ptr [rsp+520]; add rcx, qword ptr [rsp+528]

13: # Cipher suites gated by version range (#525 + #152/#556):
    #   TLS 1.3 / DTLS 1.3 in range -> 0x1301, 0x1303
    #   TLS 1.2 / DTLS 1.2 in range -> 0xC02B, 0xC02F
    #   TLS 1.0/1.1 or DTLS 1.0 in range -> 0x002F (never emitted for 1.2+ only ranges!)
    #   SSL 3.0 in range -> 0x0005
    mov qword ptr [rsp+248], rcx; add rcx, 2
    mov qword ptr [rsp+512], rcx
    mov rax, qword ptr [rbx+40]                     # max_ver
    cmp eax, 0x0304; je 131f
    cmp eax, 0xFEFC; jne 132f
131: mov byte ptr [r12+rcx], 0x13; mov byte ptr [r12+rcx+1], 0x01
    mov byte ptr [r12+rcx+2], 0x13; mov byte ptr [r12+rcx+3], 0x03
    add rcx, 4
132: mov qword ptr [rsp+520], rcx
    mov rdi, qword ptr [rbx+32]; mov rsi, qword ptr [rbx+40]
    mov edx, 0x0303; mov eax, 0xFEFD; cmp qword ptr [rbx+24], 0; cmovne edx, eax
    call xtls_ver_allowed
    mov rcx, qword ptr [rsp+520]
    test rax, rax; jz 134f
    mov byte ptr [r12+rcx], 0xC0; mov byte ptr [r12+rcx+1], 0x2B
    mov byte ptr [r12+rcx+2], 0xC0; mov byte ptr [r12+rcx+3], 0x2F
    add rcx, 4
134: mov rax, qword ptr [rbx+32]                    # min_ver
    cmp qword ptr [rbx+40], 0x0300; je 135f
    cmp eax, 0x0302; je 1341f
    cmp eax, 0x0301; je 1341f
    cmp eax, 0x0300; je 1341f
    cmp eax, 0xFEFF; jne 135f
1341: mov byte ptr [r12+rcx], 0x00; mov byte ptr [r12+rcx+1], 0x2F
    add rcx, 2
135: cmp qword ptr [rbx+32], 0x0300; jne 136f
    mov byte ptr [r12+rcx], 0x00; mov byte ptr [r12+rcx+1], 0x05
    add rcx, 2
136: mov rdx, rcx; sub rdx, qword ptr [rsp+512]
    mov r8, qword ptr [rsp+248]
    xchg dl, dh; mov word ptr [r12+r8], dx; xchg dl, dh

    mov byte ptr [r12+rcx], 1; inc rcx; mov byte ptr [r12+rcx], 0; inc rcx
    cmp qword ptr [rbx+40], 0x0300; je .Lxhc_ch_go
    mov qword ptr [rsp+248], rcx; add rcx, 2
    mov qword ptr [rsp+512], rcx                    # ext_start

    # Ext 0x0000: server_name (SNI, issue #280)
    mov rax, qword ptr [rsp+304]                    # sni_len
    test rax, rax; jz 138f
    mov word ptr [r12+rcx], 0; add rcx, 2           # ext_type = 0x0000
    lea edx, [eax + 5]; xchg dl, dh; mov word ptr [r12+rcx], dx; add rcx, 2
    lea edx, [eax + 3]; xchg dl, dh; mov word ptr [r12+rcx], dx; add rcx, 2
    mov byte ptr [r12+rcx], 0; inc rcx              # name_type = 0
    mov edx, eax; xchg dl, dh; mov word ptr [r12+rcx], dx; add rcx, 2
    mov qword ptr [rsp+520], rcx
    lea rdi, [r12+rcx]; mov rsi, qword ptr [rsp+296]; mov rdx, rax; call xpe_memcpy
    mov rcx, qword ptr [rsp+520]; add rcx, qword ptr [rsp+304]

138: mov qword ptr [rsp+520], rcx; lea rdi, [r12+rcx]; lea rsi, [rip+.Lxext_groups]; mov edx, 10; call xpe_memcpy
    mov rcx, qword ptr [rsp+520]; add rcx, 10
    mov qword ptr [rsp+520], rcx; lea rdi, [r12+rcx]; lea rsi, [rip+.Lxext_sigalgs]; mov edx, 14; call xpe_memcpy
    mov rcx, qword ptr [rsp+520]; add rcx, 14
    mov qword ptr [rsp+520], rcx; lea rdi, [r12+rcx]; lea rsi, [rip+.Lxext_ecpf]; mov edx, 6; call xpe_memcpy
    mov rcx, qword ptr [rsp+520]; add rcx, 6
    mov rax, qword ptr [rbx+40]
    cmp eax, 0x0304; je 14f; cmp eax, 0xFEFC; jne 16f
14: # Ext 0x002B: supported_versions — full descending range [max_ver..min_ver] (#152)
    mov qword ptr [rsp+520], rcx                    # sv_off
    mov byte ptr [r12+rcx], 0; mov byte ptr [r12+rcx+1], 0x2B
    add rcx, 5                                      # reserve ext_len(2) + list_len(1)
    lea r8, [rip + .Lxsv_tls]; mov r9d, 4
    cmp qword ptr [rbx+24], 0; je 141f
    lea r8, [rip + .Lxsv_dtls]; mov r9d, 3
141: mov qword ptr [rsp+528], r8                    # tbl_ptr
    mov qword ptr [rsp+536], r9                     # count
142: cmp qword ptr [rsp+536], 0; je 144f
    mov r8, qword ptr [rsp+528]
    movzx edx, word ptr [r8]
    push rcx; push rdx
    mov rdi, qword ptr [rbx+32]; mov rsi, qword ptr [rbx+40]
    call xtls_ver_allowed
    pop rdx; pop rcx
    test rax, rax; jz 143f
    xchg dl, dh; mov word ptr [r12+rcx], dx; xchg dl, dh
    add rcx, 2
143: add qword ptr [rsp+528], 2
    dec qword ptr [rsp+536]; jmp 142b
144: mov r8, qword ptr [rsp+520]                    # sv_off
    mov rdx, rcx; sub rdx, r8; sub rdx, 5           # list_len
    mov byte ptr [r12+r8+4], dl
    inc rdx                                         # ext_len = list_len + 1
    xchg dl, dh; mov word ptr [r12+r8+2], dx; xchg dl, dh
15: cmp qword ptr [rsp+312], 0x0017; je 151f
    # X25519 key_share (42B)
    mov byte ptr [r12+rcx], 0; mov byte ptr [r12+rcx+1], 0x33
    mov byte ptr [r12+rcx+2], 0; mov byte ptr [r12+rcx+3], 0x26
    mov byte ptr [r12+rcx+4], 0; mov byte ptr [r12+rcx+5], 0x24
    mov byte ptr [r12+rcx+6], 0; mov byte ptr [r12+rcx+7], 0x1D
    mov byte ptr [r12+rcx+8], 0; mov byte ptr [r12+rcx+9], 0x20; add rcx, 10
    mov qword ptr [rsp+520], rcx; lea rdi, [r12+rcx]; lea rsi, [rsp+32]; mov edx, 32; call xpe_memcpy
    mov rcx, qword ptr [rsp+520]; add rcx, 32; jmp 152f
151: # P-256 key_share (75B, CH2 after HRR)
    mov byte ptr [r12+rcx], 0; mov byte ptr [r12+rcx+1], 0x33
    mov byte ptr [r12+rcx+2], 0; mov byte ptr [r12+rcx+3], 0x47
    mov byte ptr [r12+rcx+4], 0; mov byte ptr [r12+rcx+5], 0x45
    mov byte ptr [r12+rcx+6], 0; mov byte ptr [r12+rcx+7], 0x17
    mov byte ptr [r12+rcx+8], 0; mov byte ptr [r12+rcx+9], 0x41; add rcx, 10
    mov qword ptr [rsp+520], rcx; lea rdi, [r12+rcx]; lea rsi, [rsp+384]; mov edx, 65; call xpe_memcpy
    mov rcx, qword ptr [rsp+520]; add rcx, 65
152: mov rax, qword ptr [rsp+344]                   # hrr_cookie_len
    test rax, rax; jz 16f
    mov byte ptr [r12+rcx], 0; mov byte ptr [r12+rcx+1], 0x2C; add rcx, 2
    lea edx, [eax + 2]; xchg dl, dh; mov word ptr [r12+rcx], dx; add rcx, 2
    mov edx, eax; xchg dl, dh; mov word ptr [r12+rcx], dx; add rcx, 2
    mov qword ptr [rsp+520], rcx
    lea rdi, [r12+rcx]; mov rsi, qword ptr [rsp+336]; mov rdx, rax; call xpe_memcpy
    mov rcx, qword ptr [rsp+520]; add rcx, qword ptr [rsp+344]
16: mov rdx, rcx; sub rdx, qword ptr [rsp+512]
    mov r8, qword ptr [rsp+248]
    xchg dl, dh; mov word ptr [r12+r8], dx; xchg dl, dh

.Lxhc_ch_go:
    mov rdi, rbx; mov esi, 1; mov rdx, r12; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhc_err

.Lxhc_wait_sh:
    mov rax, qword ptr [rbx+2144]; mov qword ptr [rsp+280], rax
    mov rdi, rbx; mov rsi, r12; mov edx, 65536; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhc_alert
    cmp rdx, 3; jne .Lxhc_got_sh                    # HelloVerifyRequest!
    movzx ecx, byte ptr [r12+2]; cmp ecx, 32; ja .Lxhc_dec_err
    mov qword ptr [rsp+232], rcx
    lea rdi, [rsp+200]; lea rsi, [r12+3]; mov rdx, rcx; call xpe_memcpy
    jmp .Lxhc_send_ch

.Lxhc_got_sh:
    cmp rdx, 2; jne .Lxhc_unexp
    cmp rax, 38; jb .Lxhc_dec_err
    mov qword ptr [rsp+272], rax                    # sh_len
    movzx eax, byte ptr [r12+0]; shl eax, 8; movzx ecx, byte ptr [r12+1]; or eax, ecx
    mov qword ptr [rsp+256], rax                    # neg_ver
    lea rdi, [rbx+192]; lea rsi, [r12+2]; mov edx, 32; call xpe_memcpy
    movzx r8d, byte ptr [r12+34]
    lea rax, [r8+38]; cmp rax, qword ptr [rsp+272]; ja .Lxhc_dec_err
    add r8, 35
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    mov qword ptr [rbx+56], rax                     # cipher
    add r8, 3
    mov qword ptr [rsp+264], 0                      # peer_ks_group = 0
    mov qword ptr [rsp+328], 0                      # hrr_group = 0
    lea rax, [r8+2]; cmp rax, qword ptr [rsp+272]; ja .Lxhc_sh_done
    add r8, 2
.Lxhc_ext_lp:
    lea rax, [r8+4]; cmp rax, qword ptr [rsp+272]; ja .Lxhc_sh_done
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    movzx edx, byte ptr [r12+r8+2]; shl edx, 8; movzx ecx, byte ptr [r12+r8+3]; or edx, ecx
    add r8, 4
    lea r9, [r8+rdx]; cmp r9, qword ptr [rsp+272]; ja .Lxhc_sh_done
    cmp eax, 0x002B; jne 20f
    cmp edx, 2; jb 21f
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    mov qword ptr [rsp+256], rax; jmp 21f
20: cmp eax, 0x002C; jne 205f                       # HRR cookie
    cmp edx, 2; jb 21f
    movzx ecx, byte ptr [r12+r8]; shl ecx, 8; movzx eax, byte ptr [r12+r8+1]; or ecx, eax
    test ecx, ecx; jz 21f
    lea rax, [rcx+2]; cmp rax, rdx; ja 21f
    mov qword ptr [rsp+520], r8; mov qword ptr [rsp+528], rdx; mov qword ptr [rsp+536], rcx
    mov rdi, rcx; call r13
    test rax, rax; jz 204f
    mov qword ptr [rsp+336], rax
    mov rcx, qword ptr [rsp+536]; mov qword ptr [rsp+344], rcx
    mov r8, qword ptr [rsp+520]
    mov rdi, rax; lea rsi, [r12+r8+2]; mov rdx, rcx; call xpe_memcpy
204: mov r8, qword ptr [rsp+520]; mov rdx, qword ptr [rsp+528]; jmp 21f
205: cmp eax, 0x0033; jne 21f
    cmp edx, 2; jb 21f
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    cmp edx, 2; jne 206f
    mov qword ptr [rsp+328], rax; jmp 21f
206: cmp edx, 4; jb 21f
    movzx ecx, byte ptr [r12+r8+2]; shl ecx, 8; movzx r9d, byte ptr [r12+r8+3]; or ecx, r9d
    cmp eax, 0x001D; jne 207f
    cmp ecx, 32; jne 21f; cmp edx, 36; jb 21f
    mov qword ptr [rsp+520], r8; mov qword ptr [rsp+528], rdx
    lea rdi, [rsp+64]; lea rsi, [r12+r8+4]; mov edx, 32; call xpe_memcpy
    mov r8, qword ptr [rsp+520]; mov rdx, qword ptr [rsp+528]
    mov qword ptr [rsp+264], 0x001D; jmp 21f
207: cmp eax, 0x0017; jne 21f
    cmp ecx, 65; jne 21f; cmp edx, 69; jb 21f
    cmp byte ptr [r12+r8+4], 4; jne 21f
    mov qword ptr [rsp+520], r8; mov qword ptr [rsp+528], rdx
    lea rdi, [rsp+64]; lea rsi, [r12+r8+4]; mov edx, 65; call xpe_memcpy
    mov r8, qword ptr [rsp+520]; mov rdx, qword ptr [rsp+528]
    mov qword ptr [rsp+264], 0x0017
21: add r8, rdx; jmp .Lxhc_ext_lp

.Lxhc_sh_done:
    mov rdi, qword ptr [rbx+32]; mov rsi, qword ptr [rbx+40]; mov rdx, qword ptr [rsp+256]
    call xtls_ver_allowed; test rax, rax; jz .Lxhc_ver_err
    mov rax, qword ptr [rsp+256]; mov qword ptr [rbx+48], rax
    # H10: validate ServerHello cipher suite & RFC 8446 §4.1.3 downgrade sentinels
    mov rdi, rbx; mov rsi, rax; call xtls_check_client_sh
    test rax, rax; js .Lxhc_ill_err

    # Check RFC 8446 HelloRetryRequest (server_random == HRR_MAGIC)
    lea rdi, [rbx+192]; lea rsi, [rip+.Lxtls_hrr_magic]; mov edx, 32; call xpe_ct_memcmp
    test eax, eax; jnz .Lxhc_not_hrr
    mov rax, qword ptr [rsp+256]
    cmp eax, 0x0304; je 22f; cmp eax, 0xFEFC; jne .Lxhc_ill_err
22: cmp qword ptr [rsp+320], 0; jne .Lxhc_ill_err
    cmp qword ptr [rsp+328], 0x0017; jne .Lxhc_ill_err
    # RFC 8446 §4.4.1 transcript replacement: [0xFE,0,0,32,SHA256(CH1)] || HRR
    mov rdi, rbx; call xtls_tr_data
    mov qword ptr [rsp+520], rax                    # old tr_ptr
    mov rcx, qword ptr [rsp+280]                    # ch1_tr_len
    cmp rdx, rcx; jb .Lxhc_err
    sub rdx, rcx; mov qword ptr [rsp+528], rdx      # hrr_len
    mov byte ptr [rsp+464], 0xFE; mov byte ptr [rsp+465], 0
    mov byte ptr [rsp+466], 0; mov byte ptr [rsp+467], 32
    mov rdi, rax; mov rsi, rcx; lea rdx, [rsp+468]; call xpe_sha256_raw
    mov rdi, qword ptr [rsp+528]; call r13
    test rax, rax; jz .Lxhc_err
    mov qword ptr [rsp+536], rax                    # hrr_copy
    mov rdi, rax; mov rsi, qword ptr [rsp+520]; add rsi, qword ptr [rsp+280]
    mov rdx, qword ptr [rsp+528]; call xpe_memcpy
    mov qword ptr [rbx+2144], 0
    mov rdi, rbx; lea rsi, [rsp+464]; mov edx, 36; call xtls_tr_append
    test rax, rax; js .Lxhc_err
    mov rdi, rbx; mov rsi, qword ptr [rsp+536]; mov rdx, qword ptr [rsp+528]; call xtls_tr_append
    test rax, rax; js .Lxhc_err
    # Generate ephemeral P-256 keypair for CH2 (unbiased CSPRNG)
    lea rdi, [rsp+352]; mov esi, 32; call xpe_getrandom
    test rax, rax; jnz .Lxhc_err
    lea rdi, [rsp+352]; lea rsi, [rsp+384]; call xtls_p256_pub
    test rax, rax; js .Lxhc_err
    mov qword ptr [rsp+312], 0x0017
    mov qword ptr [rsp+320], 1
    jmp .Lxhc_send_ch

.Lxhc_not_hrr:
    mov rax, qword ptr [rsp+256]
    cmp eax, 0x0304; je .Lxhc_tls13
    cmp eax, 0xFEFC; je .Lxhc_tls13
    jmp .Lxhc_legacy

.Lxhc_tls13:
    mov rax, qword ptr [rsp+264]
    test rax, rax; jz .Lxhc_ill_err
    cmp rax, qword ptr [rsp+312]; jne .Lxhc_ill_err
    cmp eax, 0x0017; je 29f
    lea rdi, [rsp+136]; mov rsi, rsp; lea rdx, [rsp+64]; call xpe_x25519_raw
    test rax, rax; js .Lxhc_ill_err                 # H8: reject all-zero X25519 secret!
    jmp 295f
29: lea rdi, [rsp+352]; lea rsi, [rsp+64]; lea rdx, [rsp+136]; call xtls_p256_shared
    test rax, rax; js .Lxhc_ill_err
295: mov rdi, rbx; lea rsi, [rsp+136]; call xtls13_hs_schedule
    mov qword ptr [rbx+96], 3
    cmp qword ptr [rbx+24], 0; je 30f
    mov qword ptr [rbx+80], 2; mov qword ptr [rbx+88], 2
30: # C7: Strict TLS 1.3 state machine: EE(8) -> Cert(11) -> CertVerify(15) -> Finished(20)
    mov qword ptr [rsp+616], 0                      # leaf_key_type = 0
    mov qword ptr [rsp+624], 0                      # hs_state = 0
300: mov rax, qword ptr [rbx+2144]; mov qword ptr [rsp+280], rax
    mov rdi, rbx; mov rsi, r12; mov edx, 65536; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhc_alert
    mov rcx, qword ptr [rsp+624]
    test rcx, rcx; jz 301f
    cmp rcx, 1; je 302f
    cmp rcx, 2; je 303f
    cmp rdx, 20; jne .Lxhc_unexp
    jmp 304f
301: cmp rdx, 8; jne .Lxhc_unexp                    # EncryptedExtensions
    mov qword ptr [rsp+624], 1; jmp 300b
302: cmp rdx, 11; jne .Lxhc_unexp                   # Certificate
    cmp rax, 8; jb .Lxhc_dec_err
    cmp byte ptr [r12+0], 0; jne .Lxhc_ill_err      # ctx_len must be 0
    movzx ecx, byte ptr [r12+1]; shl ecx, 16
    movzx r8d, byte ptr [r12+2]; shl r8d, 8; or ecx, r8d
    movzx r8d, byte ptr [r12+3]; or ecx, r8d        # list_len
    lea r9, [rcx + 4]; cmp r9, rax; ja .Lxhc_dec_err
    cmp rcx, 5; jb .Lxhc_dec_err
    movzx edx, byte ptr [r12+4]; shl edx, 16
    movzx r8d, byte ptr [r12+5]; shl r8d, 8; or edx, r8d
    movzx r8d, byte ptr [r12+6]; or edx, r8d        # leaf_cert_len
    test edx, edx; jz .Lxhc_dec_err
    lea r9, [rdx + 5]; cmp r9, rcx; ja .Lxhc_dec_err
    lea rdi, [r12+7]; mov rsi, rdx
    mov rdx, qword ptr [rsp+296]; mov rcx, qword ptr [rsp+304]
    lea r8, [rsp+544]
    call xtls_parse_verify_leaf_cert
    cmp rax, 1; jl .Lxhc_cert_err
    mov qword ptr [rsp+616], rax                    # leaf_key_type
    mov qword ptr [rsp+624], 2; jmp 300b
303: cmp rdx, 15; jne .Lxhc_unexp                   # CertificateVerify
    cmp rax, 4; jb .Lxhc_dec_err
    movzx r8d, byte ptr [r12+0]; shl r8d, 8
    movzx ecx, byte ptr [r12+1]; or r8d, ecx        # scheme
    movzx r9d, byte ptr [r12+2]; shl r9d, 8
    movzx ecx, byte ptr [r12+3]; or r9d, ecx        # sig_len
    lea rcx, [r9 + 4]; cmp rcx, rax; jne .Lxhc_dec_err
    mov qword ptr [rsp+520], r8; mov qword ptr [rsp+528], r9
    mov rax, qword ptr [rbx+2144]; mov qword ptr [rsp+288], rax
    mov rax, qword ptr [rsp+280]; mov qword ptr [rbx+2144], rax
    lea rdi, [rsp+640]; mov esi, 0x20; mov edx, 64; call xpe_memset
    lea rdi, [rsp+704]; lea rsi, [rip + .Lxstr_cv_srv]; mov edx, 34; call xpe_memcpy
    mov rdi, rbx; call xtls_tr_data
    mov rdi, rax; mov rsi, rdx; lea rdx, [rsp+738]; call xpe_sha256_raw
    mov rax, qword ptr [rsp+288]; mov qword ptr [rbx+2144], rax
    mov rdi, qword ptr [rsp+616]
    lea rsi, [rsp+544]; lea rdx, [rsp+640]; mov ecx, 130
    mov r8, qword ptr [rsp+520]; lea r9, [r12+4]
    push qword ptr [rsp+528]; call xtls_verify_server_sig; add rsp, 8
    test eax, eax; jz .Lxhc_fin_err                 # invalid CertificateVerify -> decrypt_error!
    mov qword ptr [rsp+624], 3; jmp 300b
304: cmp rax, 32; jne .Lxhc_dec_err
    mov rax, qword ptr [rbx+2144]; mov qword ptr [rsp+288], rax
    mov rax, qword ptr [rsp+280]; mov qword ptr [rbx+2144], rax
    mov rdi, rbx; lea rsi, [rbx+1008]; lea rdx, [rsp+136]; call xtls13_finished_mac
    mov rax, qword ptr [rsp+288]; mov qword ptr [rbx+2144], rax
    mov rdi, r12; lea rsi, [rsp+136]; mov edx, 32; call xpe_ct_memcmp; test eax, eax; jnz .Lxhc_fin_err
    # Keep application traffic secrets in conn+32896 / conn+32928 for KeyUpdate (#155)
    mov rdi, rbx; lea rsi, [rbx+32896]; lea rdx, [rbx+32928]; call xtls13_app_schedule
    cmp qword ptr [rbx+24], 0; jne 31f
    mov qword ptr [rbx+96], 0; mov rdi, rbx; call xtls_send_ccs; mov qword ptr [rbx+96], 3
31: mov rdi, rbx; lea rsi, [rbx+928]; lea rdx, [rsp+200]; call xtls13_finished_mac
    mov rdi, rbx; mov esi, 20; lea rdx, [rsp+200]; mov ecx, 32; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhc_err
    mov rdi, rbx; lea rsi, [rbx+32896]; lea rdx, [rbx+32928]; call xtls13_set_keys
    cmp qword ptr [rbx+24], 0; je 32f
    mov qword ptr [rbx+80], 3; mov qword ptr [rbx+88], 3
32: xor eax, eax; jmp .Lxhc_ret

.Lxhc_legacy:
    # C7: Strict TLS <=1.2 state machine: Cert(11) -> SKE(12) -> SHD(14)
    mov qword ptr [rsp+264], 0
    mov qword ptr [rsp+616], 0                      # leaf_key_type = 0
    mov qword ptr [rsp+624], 0                      # leg_state = 0
.Lxhc_leg_rx:
    mov rdi, rbx; mov rsi, r12; mov edx, 65536; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhc_alert
    mov rcx, qword ptr [rsp+624]
    test rcx, rcx; jz .Lxhc_leg_cert
    cmp rcx, 1; je .Lxhc_leg_ske
    cmp rdx, 14; jne .Lxhc_unexp                    # ServerHelloDone
    test rax, rax; jnz .Lxhc_dec_err
    jmp .Lxhc_leg_cke

.Lxhc_leg_cert:
    cmp rdx, 11; jne .Lxhc_unexp                    # Certificate
    cmp rax, 7; jb .Lxhc_dec_err
    movzx ecx, byte ptr [r12+0]; shl ecx, 16
    movzx r8d, byte ptr [r12+1]; shl r8d, 8; or ecx, r8d
    movzx r8d, byte ptr [r12+2]; or ecx, r8d        # list_len
    lea r9, [rcx + 3]; cmp r9, rax; ja .Lxhc_dec_err
    cmp rcx, 4; jb .Lxhc_dec_err
    movzx edx, byte ptr [r12+3]; shl edx, 16
    movzx r8d, byte ptr [r12+4]; shl r8d, 8; or edx, r8d
    movzx r8d, byte ptr [r12+5]; or edx, r8d        # leaf_cert_len
    test edx, edx; jz .Lxhc_dec_err
    lea r9, [rdx + 3]; cmp r9, rcx; ja .Lxhc_dec_err
    lea rdi, [r12+6]; mov rsi, rdx
    mov rdx, qword ptr [rsp+296]; mov rcx, qword ptr [rsp+304]
    lea r8, [rsp+544]
    call xtls_parse_verify_leaf_cert
    cmp rax, 1; jl .Lxhc_cert_err
    mov qword ptr [rsp+616], rax
    mov qword ptr [rsp+624], 1; jmp .Lxhc_leg_rx

.Lxhc_leg_ske:
    cmp rdx, 12; jne .Lxhc_unexp                    # ServerKeyExchange
    cmp rax, 4; jb .Lxhc_dec_err
    mov qword ptr [rsp+800], rax                    # saved_blen
    cmp byte ptr [r12+0], 3; jne .Lxhc_ill_err
    movzx ecx, byte ptr [r12+1]; shl ecx, 8; movzx r8d, byte ptr [r12+2]; or ecx, r8d
    movzx r9d, byte ptr [r12+3]
    cmp ecx, 0x001D; jne 35f
    cmp r9d, 32; jne .Lxhc_dec_err; cmp rax, 40; jb .Lxhc_dec_err
    lea rdi, [rsp+64]; lea rsi, [r12+4]; mov edx, 32; call xpe_memcpy
    mov qword ptr [rsp+264], 0x001D
    mov qword ptr [rsp+808], 36; jmp 355f
35: cmp ecx, 0x0017; jne .Lxhc_ill_err
    cmp r9d, 65; jne .Lxhc_dec_err; cmp rax, 73; jb .Lxhc_dec_err
    cmp byte ptr [r12+4], 4; jne .Lxhc_dec_err
    lea rdi, [rsp+64]; lea rsi, [r12+4]; mov edx, 65; call xpe_memcpy
    mov qword ptr [rsp+264], 0x0017
    mov qword ptr [rsp+808], 69
355: mov r10, qword ptr [rsp+808]                   # params_len
    movzx r8d, byte ptr [r12+r10]; shl r8d, 8
    movzx ecx, byte ptr [r12+r10+1]; or r8d, ecx    # scheme
    movzx r9d, byte ptr [r12+r10+2]; shl r9d, 8
    movzx ecx, byte ptr [r12+r10+3]; or r9d, ecx    # sig_len
    lea rcx, [r10 + r9 + 4]
    cmp rcx, qword ptr [rsp+800]; jne .Lxhc_dec_err
    mov qword ptr [rsp+520], r8; mov qword ptr [rsp+528], r9
    lea rdi, [rsp+640]; lea rsi, [rbx+160]; mov edx, 64; call xpe_memcpy
    lea rdi, [rsp+704]; mov rsi, r12; mov rdx, qword ptr [rsp+808]; call xpe_memcpy
    mov r10, qword ptr [rsp+808]
    mov rdi, qword ptr [rsp+616]
    lea rsi, [rsp+544]; lea rdx, [rsp+640]; lea rcx, [r10 + 64]
    mov r8, qword ptr [rsp+520]; lea r9, [r12 + r10 + 4]
    push qword ptr [rsp+528]; call xtls_verify_server_sig; add rsp, 8
    test eax, eax; jz .Lxhc_fin_err                 # invalid SKE sig -> decrypt_error!
    mov qword ptr [rsp+624], 2; jmp .Lxhc_leg_rx

.Lxhc_leg_cke:
    mov rax, qword ptr [rsp+264]
    test rax, rax; jz .Lxhc_ill_err
    cmp eax, 0x0017; je 36f
    mov byte ptr [r12+0], 32
    lea rdi, [r12+1]; lea rsi, [rsp+32]; mov edx, 32; call xpe_memcpy
    mov rdi, rbx; mov esi, 16; mov rdx, r12; mov ecx, 33; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhc_err
    lea rdi, [rsp+136]; mov rsi, rsp; lea rdx, [rsp+64]; call xpe_x25519_raw
    test rax, rax; js .Lxhc_ill_err                 # H8: reject all-zero X25519 secret!
    jmp 37f
36: lea rdi, [rsp+352]; mov esi, 32; call xpe_getrandom
    test rax, rax; jnz .Lxhc_err
    lea rdi, [rsp+352]; lea rsi, [rsp+384]; call xtls_p256_pub
    test rax, rax; js .Lxhc_err
    mov byte ptr [r12+0], 65
    lea rdi, [r12+1]; lea rsi, [rsp+384]; mov edx, 65; call xpe_memcpy
    mov rdi, rbx; mov esi, 16; mov rdx, r12; mov ecx, 66; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhc_err
    lea rdi, [rsp+352]; lea rsi, [rsp+64]; lea rdx, [rsp+136]; call xtls_p256_shared
    test rax, rax; js .Lxhc_ill_err
37: mov rdi, rbx; lea rsi, [rsp+136]; mov edx, 32; call xtls_legacy_derive
    mov rdi, rbx; call xtls_send_ccs; test rax, rax; js .Lxhc_err
    or qword ptr [rbx+96], 1; mov qword ptr [rbx+64], 0
    cmp qword ptr [rbx+24], 0; je 40f
    mov qword ptr [rbx+80], 1
40: mov rdi, rbx; xor esi, esi; lea rdx, [rsp+136]; call xtls_legacy_fin_data
    mov rdi, rbx; mov esi, 20; lea rdx, [rsp+136]; mov rcx, rax; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhc_err
    mov rdi, rbx; mov rsi, r12; mov edx, 64; call xtls_recv_record
    test rax, rax; js .Lxhc_alert
    cmp rdx, 0x15; je 401f
    cmp rax, 1; jl .Lxhc_dec_err; cmp rdx, 0x14; jne .Lxhc_unexp
    or qword ptr [rbx+96], 2; mov qword ptr [rbx+72], 0
    cmp qword ptr [rbx+24], 0; je 41f
    mov qword ptr [rbx+88], 1
41: mov rdi, rbx; mov esi, 1; lea rdx, [rsp+136]; call xtls_legacy_fin_data
    mov qword ptr [rsp+288], rax
    mov rdi, rbx; mov rsi, r12; mov edx, 128; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhc_alert
    cmp rdx, 20; jne .Lxhc_unexp
    cmp rax, qword ptr [rsp+288]; jne .Lxhc_dec_err
    mov rdi, r12; lea rsi, [rsp+136]; mov rdx, qword ptr [rsp+288]; call xpe_ct_memcmp
    test eax, eax; jnz .Lxhc_fin_err
    xor eax, eax; jmp .Lxhc_ret

401: xor ecx, ecx; cmp rax, 2; jb 402f; movzx ecx, byte ptr [r12+1]
402: mov rax, -1000; sub rax, rcx; jmp .Lxhc_ret
.Lxhc_sni_err:  mov rax, -247; jmp .Lxhc_ret
.Lxhc_cert_err: mov rax, -242; jmp .Lxhc_alert
.Lxhc_unexp:    mov rax, -210; jmp .Lxhc_alert
.Lxhc_ill_err: mov rax, -247; jmp .Lxhc_alert
.Lxhc_dec_err: mov rax, -250; jmp .Lxhc_alert
.Lxhc_fin_err: mov rax, -251; jmp .Lxhc_alert
.Lxhc_ver_err: mov rax, -270; jmp .Lxhc_alert
.Lxhc_err:     mov rax, -1
.Lxhc_alert:
    # Send fatal alert once for local error codes -(200+alert) in [-455..-200] (#557)
    cmp rax, -200; jg .Lxhc_ret
    cmp rax, -455; jl .Lxhc_ret
    mov qword ptr [rsp+520], rax
    cmp qword ptr [rbx+48], 0x0002; je 99f
    cmp qword ptr [rbx+48], 0; jne 98f
    mov ecx, 0x0303; mov edx, 0xFEFD; cmp qword ptr [rbx+24], 0; cmovne ecx, edx
    mov qword ptr [rbx+48], rcx
98: mov rdx, rax; neg rdx; sub rdx, 200
    mov rdi, rbx; mov esi, 2; call xtls_send_alert
99: mov rax, qword ptr [rsp+520]
.Lxhc_ret:
    add rsp, 864; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 6. Server Handshake (ALL 9 VERSIONS!)
#    Supports multi-cert chains & ECDSA P-256 (#89), cipher negotiation &
#    renegotiation_info gating (#153), TLS 1.3 HRR (#154), KeyUpdate secrets (#155),
#    RFC 8446/5246 version negotiation (#556), fatal alerts + distinct error codes (#557/#747).
# ============================================================================
xtls_handshake_server:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 512
    # [rsp+0..31]: srv_priv, [rsp+32..63]: srv_pub, [rsp+64..95]: cli_pub
    # [rsp+96..127]: shared, [rsp+128..159]: cli_sid, [rsp+160..175]: cookie16
    # [rsp+176]: cli_sid_len, [rsp+184]: has_ks, [rsp+192]: best_ver, [rsp+200]: best_rank
    # [rsp+208]: ch_len, [rsp+216]: leg_ver, [rsp+224..367]: cv_msg/ske_msg/hdr_peek/msg_hash
    # [rsp+368]: cs_mask (b0=1301, b1=1303, b2=C02B, b3=C02F, b4=002F, b5=0005, b6=00FF/FF01)
    # [rsp+376]: has_sv, [rsp+384]: has_x25519_grp, [rsp+392]: srv_hrr_sent
    # [rsp+400..432]: scratch1..4, ext_end
    mov rbx, rdi
    mov qword ptr [rsp+392], 0                      # srv_hrr_sent = 0
    mov edi, 32768; call r13
    test rax, rax; jz .Lxhs_err
    mov r12, rax
    lea rdi, [rbx+192]; mov esi, 32; call xpe_getrandom
    test rax, rax; jnz .Lxhs_err
    mov rdi, rsp; mov esi, 32; call xpe_getrandom
    test rax, rax; jnz .Lxhs_err
    lea rdi, [rsp+32]; mov rsi, rsp; lea rdx, [rip+.Lx_x25519_g9]; call xpe_x25519_raw
    test rax, rax; js .Lxhs_err
    lea rdi, [rsp+160]; mov esi, 16; call xpe_getrandom
    test rax, rax; jnz .Lxhs_err

    cmp qword ptr [rbx+24], 0; jne .Lxhs_read_ch
    mov rdi, rbx; lea rsi, [rsp+224]; mov edx, 2; call xtls_io_read_exact
    cmp rax, 2; jne .Lxhs_err
    test byte ptr [rsp+224], 0x80; jz .Lxhs_tcp_tls
    # SSL 2.0 detected: enforce opt-in security boundary!
    mov rdi, qword ptr [rbx+32]; mov rsi, qword ptr [rbx+40]; mov edx, 0x0002
    call xtls_ver_allowed; test rax, rax; jz .Lxhs_ver_err
    mov qword ptr [rbx+48], 0x0002
    movzx eax, byte ptr [rsp+224]; and eax, 0x7F; shl eax, 8
    movzx ecx, byte ptr [rsp+225]; or eax, ecx
    cmp eax, 4096; ja .Lxhs_ovf_err
    mov qword ptr [rsp+208], rax
    mov rdi, rbx; mov rsi, r12; mov rdx, rax; call xtls_io_read_exact
    cmp rax, qword ptr [rsp+208]; jne .Lxhs_err
    mov rdi, rbx; mov rsi, r12; mov rdx, rax; call xtls_hs_ssl2_server; jmp .Lxhs_ret

.Lxhs_tcp_tls:
    mov rdi, rbx; lea rsi, [rsp+226]; mov edx, 3; call xtls_io_read_exact
    cmp rax, 3; jne .Lxhs_err
    cmp byte ptr [rsp+224], 0x16; jne .Lxhs_unexp
    movzx eax, byte ptr [rsp+227]; shl eax, 8; movzx ecx, byte ptr [rsp+228]; or eax, ecx
    cmp eax, 16384; ja .Lxhs_ovf_err
    mov qword ptr [rsp+208], rax
    mov rdi, rbx; lea rsi, [rbx+10360]; mov rdx, rax; call xtls_io_read_exact
    cmp rax, qword ptr [rsp+208]; jne .Lxhs_err
    mov qword ptr [rbx+10344], rax; mov qword ptr [rbx+10352], 0

.Lxhs_read_ch:
    mov qword ptr [rbx+2144], 0
.Lxhs_read_ch2:
    mov rdi, rbx; mov rsi, r12; mov edx, 16384; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhs_alert
    cmp rdx, 1; jne .Lxhs_unexp
    cmp rax, 38; jb .Lxhs_dec_err
    mov qword ptr [rsp+208], rax
    movzx eax, byte ptr [r12+0]; shl eax, 8; movzx ecx, byte ptr [r12+1]; or eax, ecx
    mov qword ptr [rsp+216], rax                    # leg_ver
    lea rdi, [rbx+160]; lea rsi, [r12+2]; mov edx, 32; call xpe_memcpy
    movzx ecx, byte ptr [r12+34]; cmp ecx, 32; ja .Lxhs_dec_err
    mov qword ptr [rsp+176], rcx
    test ecx, ecx; jz 1f
    mov qword ptr [rsp+400], rcx
    lea rdi, [rsp+128]; lea rsi, [r12+35]; mov rdx, rcx; call xpe_memcpy
    mov rcx, qword ptr [rsp+400]
1:  lea r8, [rcx + 35]
    cmp qword ptr [rbx+24], 0; je 2f
    cmp r8, qword ptr [rsp+208]; jae .Lxhs_dec_err
    movzx ecx, byte ptr [r12+r8]; inc r8
    test ecx, ecx; jnz 15f
    mov rax, qword ptr [rsp+216]; mov qword ptr [rbx+48], rax
    xchg al, ah; mov word ptr [rsp+224], ax; xchg al, ah; mov byte ptr [rsp+226], 16
    lea rdi, [rsp+227]; lea rsi, [rsp+160]; mov edx, 16; call xpe_memcpy
    mov rdi, rbx; mov esi, 3; lea rdx, [rsp+224]; mov ecx, 19; xor r8d, r8d; call xtls_send_hs
    test rax, rax; js .Lxhs_err; jmp .Lxhs_read_ch
15: add r8, rcx

2:  # Scan cipher_suites into cs_mask bitmask (#153)
    lea rax, [r8+2]; cmp rax, qword ptr [rsp+208]; ja .Lxhs_dec_err
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    add r8, 2
    test eax, 1; jnz .Lxhs_dec_err
    lea rdx, [r8 + rax]; cmp rdx, qword ptr [rsp+208]; ja .Lxhs_dec_err
    xor r10d, r10d                                  # cs_mask
    lea r11, [r12+r8]
    xor r9d, r9d
201: cmp r9, rax; jae 208f
    movzx ecx, byte ptr [r11+r9]; shl ecx, 8
    movzx edx, byte ptr [r11+r9+1]; or ecx, edx
    cmp ecx, 0x1301; jne 202f; or r10d, 1;  jmp 207f
202: cmp ecx, 0x1303; jne 203f; or r10d, 2;  jmp 207f
203: cmp ecx, 0xC02B; jne 204f; or r10d, 4;  jmp 207f
204: cmp ecx, 0xC02F; jne 205f; or r10d, 8;  jmp 207f
205: cmp ecx, 0x002F; jne 206f; or r10d, 16; jmp 207f
206: cmp ecx, 0x0005; jne 2065f; or r10d, 32; jmp 207f
2065: cmp ecx, 0x00FF; jne 207f; or r10d, 64        # TLS_EMPTY_RENEGOTIATION_INFO_SCSV
207: add r9, 2; jmp 201b
208: mov qword ptr [rsp+368], r10
    add r8, rax
    # Reset per-CH negotiation state (#556, #154)
    mov qword ptr [rsp+184], 0                      # has_ks = 0
    mov qword ptr [rsp+192], 0                      # best_ver = 0
    mov qword ptr [rsp+200], 0                      # best_rank = 0
    mov qword ptr [rsp+376], 0                      # has_sv = 0
    mov qword ptr [rsp+384], 0                      # has_x25519_grp = 0

    cmp r8, qword ptr [rsp+208]; jae .Lxhs_ch_done
    movzx eax, byte ptr [r12+r8]; inc r8; add r8, rax
    lea rax, [r8+2]; cmp rax, qword ptr [rsp+208]; ja .Lxhs_ch_done
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    add r8, 2
    lea rcx, [r8 + rax]
    cmp rcx, qword ptr [rsp+208]; jbe 21f
    mov rcx, qword ptr [rsp+208]
21: mov qword ptr [rsp+432], rcx                    # ext_end

.Lxhs_ext_lp:
    lea rax, [r8+4]; cmp rax, qword ptr [rsp+432]; ja .Lxhs_ch_done
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    movzx edx, byte ptr [r12+r8+2]; shl edx, 8; movzx ecx, byte ptr [r12+r8+3]; or edx, ecx
    add r8, 4
    lea r9, [r8+rdx]; cmp r9, qword ptr [rsp+432]; ja .Lxhs_ch_done

    # Ext 0x002B: supported_versions (#556: MUST ignore legacy_version when present!)
    cmp eax, 0x002B; jne 24f
    mov qword ptr [rsp+376], 1                      # has_sv = 1
    mov qword ptr [rsp+192], 0                      # clear best_ver
    mov qword ptr [rsp+200], 0                      # clear best_rank
    test edx, edx; jz 28f
    movzx r10d, byte ptr [r12+r8]; inc r10          # 1 + list_len
    cmp r10, rdx; jbe 220f; mov r10, rdx
220: mov r9d, 1
22: lea rax, [r9+2]; cmp rax, r10; ja 28f
    lea r11, [r12+r8]; movzx eax, byte ptr [r11+r9]; shl eax, 8
    movzx ecx, byte ptr [r11+r9+1]; or eax, ecx
    # Enforce protocol family match (DTLS >= 0xFE00 vs TLS < 0xFE00)
    cmp qword ptr [rbx+24], 0; je 221f
    cmp eax, 0xFE00; jb 231f; jmp 222f
221: cmp eax, 0xFE00; jae 231f
222: mov qword ptr [rsp+400], r8; mov qword ptr [rsp+408], rdx
    mov qword ptr [rsp+416], r9; mov qword ptr [rsp+424], rax
    push r10
    mov rdi, qword ptr [rbx+32]; mov rsi, qword ptr [rbx+40]; mov rdx, rax
    call xtls_ver_allowed; test rax, rax; jz 23f
    mov rdi, qword ptr [rsp+8+424]; call xtls_ver_rank
    cmp rax, qword ptr [rsp+8+200]; jbe 23f
    mov qword ptr [rsp+8+200], rax
    mov rcx, qword ptr [rsp+8+424]; mov qword ptr [rsp+8+192], rcx
23: pop r10
    mov r8, qword ptr [rsp+400]; mov rdx, qword ptr [rsp+408]; mov r9, qword ptr [rsp+416]
231: add r9, 2; jmp 22b

24: # Ext 0x000A: supported_groups (#154: check if client supports X25519 = 0x001D)
    cmp eax, 0x000A; jne 25f
    cmp edx, 2; jb 28f
    movzx r10d, byte ptr [r12+r8]; shl r10d, 8; movzx ecx, byte ptr [r12+r8+1]; or r10d, ecx
    add r10, 2; cmp r10, rdx; jbe 241f; mov r10, rdx
241: lea r11, [r12+r8]
    mov r9d, 2
242: lea rax, [r9+2]; cmp rax, r10; ja 28f
    movzx ecx, byte ptr [r11+r9]; shl ecx, 8; movzx eax, byte ptr [r11+r9+1]; or ecx, eax
    cmp ecx, 0x001D; jne 243f
    mov qword ptr [rsp+384], 1; jmp 28f
243: add r9, 2; jmp 242b

25: # Ext 0x0033: key_share (find X25519 32B entry)
    cmp eax, 0x0033; jne 275f
    cmp edx, 6; jb 28f
    mov r9d, 2
26: lea rax, [r9+4]; cmp rax, rdx; ja 28f
    lea r11, [r12+r8]; movzx eax, byte ptr [r11+r9]; shl eax, 8; movzx ecx, byte ptr [r11+r9+1]; or eax, ecx
    movzx r10d, byte ptr [r11+r9+2]; shl r10d, 8; movzx ecx, byte ptr [r11+r9+3]; or r10d, ecx
    add r9, 4
    lea rcx, [r9 + r10]; cmp rcx, rdx; ja 28f
    cmp eax, 0x001D; jne 27f; cmp r10d, 32; jne 27f
    mov qword ptr [rsp+400], r8; mov qword ptr [rsp+408], rdx
    lea rdi, [rsp+64]; lea rsi, [r11+r9]; mov edx, 32; call xpe_memcpy
    mov r8, qword ptr [rsp+400]; mov rdx, qword ptr [rsp+408]
    mov qword ptr [rsp+184], 1; jmp 28f
27: add r9, r10; jmp 26b

275: # Ext 0xFF01: renegotiation_info (#153)
    cmp eax, 0xFF01; jne 28f
    or qword ptr [rsp+368], 64
28: add r8, rdx; jmp .Lxhs_ext_lp

.Lxhs_ch_done:
    # RFC 8446 §4.2.1 & RFC 5246 Appendix E.1 (#556):
    # Apply legacy_version rule ONLY when supported_versions was absent!
    cmp qword ptr [rsp+376], 0; jne 289f
    cmp qword ptr [rbx+24], 0; jne 285f
    # TLS legacy_version: cap at 0x0303 (TLS 1.2), cap server max_ver at rank 5, require >= min_ver
    mov rax, qword ptr [rsp+216]
    cmp rax, 0x0300; jb 289f
    mov ecx, 0x0303; cmp rax, rcx; cmova rax, rcx
    mov rdi, rax; call xtls_ver_rank; mov r8, rax   # r_eff (2..5)
    test r8, r8; jz 289f
    mov rdi, qword ptr [rbx+32]; call xtls_ver_rank; mov r9, rax   # r_min
    mov rdi, qword ptr [rbx+40]; call xtls_ver_rank; mov r10, rax  # r_max
    test r9, r9; jz 289f; test r10, r10; jz 289f
    cmp r10, 5; jbe 281f; mov r10d, 5               # cap server max at TLS 1.2
281: cmp r8, r10; cmova r8, r10                     # chosen = min(r_eff, min(r_max, 5))
    cmp r8, r9; jb 289f
    cmp r8, 2; jb 289f
    # Map rank 2..5 -> 0x0300..0x0303
    lea eax, [r8d + 0x02FE]                         # 2->0x0300, 3->0x0301, 4->0x0302, 5->0x0303
    mov qword ptr [rsp+192], rax; jmp 289f

285: # DTLS legacy_version: 0xFEFF -> rank 7 (1.0), <= 0xFEFD -> rank 8 (1.2 cap)
    mov rax, qword ptr [rsp+216]
    cmp rax, 0xFE00; jb 289f; cmp rax, 0xFEFF; ja 289f
    mov r8d, 7
    cmp rax, 0xFEFF; je 286f
    cmp rax, 0xFEFD; ja 289f
    mov r8d, 8
286: mov rdi, qword ptr [rbx+32]; call xtls_ver_rank; mov r9, rax
    mov rdi, qword ptr [rbx+40]; call xtls_ver_rank; mov r10, rax
    test r9, r9; jz 289f; test r10, r10; jz 289f
    cmp r10, 8; jbe 287f; mov r10d, 8               # cap server max at DTLS 1.2
287: cmp r8, r10; cmova r8, r10
    cmp r8, r9; jb 289f
    cmp r8, 7; jb 289f
    mov eax, 0xFEFF; mov ecx, 0xFEFD; cmp r8, 8; cmove eax, ecx
    mov qword ptr [rsp+192], rax

289: mov rax, qword ptr [rsp+192]
    test rax, rax; jnz 29f
    mov qword ptr [rbx+48], 0
    jmp .Lxhs_ver_err                               # sends alert 70 with TLS 0x0303 or DTLS 0xFEFD (#747/#557)
29: mov qword ptr [rbx+48], rax
    cmp eax, 0x0304; je .Lxhs_srv_tls13
    cmp eax, 0xFEFC; je .Lxhs_srv_tls13
    jmp .Lxhs_srv_legacy

.Lxhs_srv_tls13:
    # Select TLS 1.3 cipher suite from client's offered list (#153)
    mov r10, qword ptr [rsp+368]
    test r10d, 1; jnz 301f
    test r10d, 2; jnz 302f
    jmp .Lxhs_hs_fail                               # no common cipher -> alert 40
301: mov qword ptr [rbx+56], 0x1301; jmp 303f
302: mov qword ptr [rbx+56], 0x1303
303: # Check X25519 key share; send HelloRetryRequest if client supports X25519 (#154)
    cmp qword ptr [rsp+184], 0; jne 309f
    cmp qword ptr [rsp+392], 0; jne .Lxhs_ill_err   # CH2 still missing X25519 -> fatal alert, no loop!
    cmp qword ptr [rsp+384], 0; je .Lxhs_hs_fail    # client does not support X25519 -> alert 40
    # RFC 8446 §4.4.1 transcript replacement: [0xFE, 0, 0, 32, SHA256(CH1)]
    mov rdi, rbx; call xtls_tr_data
    mov rdi, rax; mov rsi, rdx; lea rdx, [rsp+228]; call xpe_sha256_raw
    mov byte ptr [rsp+224], 0xFE; mov byte ptr [rsp+225], 0
    mov byte ptr [rsp+226], 0;    mov byte ptr [rsp+227], 32
    mov qword ptr [rbx+2144], 0
    mov rdi, rbx; lea rsi, [rsp+224]; mov edx, 36; call xtls_tr_append
    test rax, rax; js .Lxhs_err
    # Build HelloRetryRequest ServerHello in r12
    mov eax, 0x0303; mov ecx, 0xFEFD; cmp qword ptr [rbx+24], 0; cmovne eax, ecx
    xchg al, ah; mov word ptr [r12+0], ax; xchg al, ah
    lea rdi, [r12+2]; lea rsi, [rip+.Lxtls_hrr_magic]; mov edx, 32; call xpe_memcpy
    mov rcx, qword ptr [rsp+176]; mov byte ptr [r12+34], cl
    mov r8d, 35
    test rcx, rcx; jz 304f
    mov qword ptr [rsp+400], rcx
    lea rdi, [r12+35]; lea rsi, [rsp+128]; mov rdx, rcx; call xpe_memcpy
    mov rcx, qword ptr [rsp+400]; add r8, rcx
304: mov rax, qword ptr [rbx+56]; xchg al, ah; mov word ptr [r12+r8], ax; xchg al, ah
    mov byte ptr [r12+r8+2], 0
    mov byte ptr [r12+r8+3], 0; mov byte ptr [r12+r8+4], 12      # ext_len = 12
    mov byte ptr [r12+r8+5], 0; mov byte ptr [r12+r8+6], 0x2B
    mov byte ptr [r12+r8+7], 0; mov byte ptr [r12+r8+8], 2
    mov rax, qword ptr [rsp+192]; xchg al, ah; mov word ptr [r12+r8+9], ax; xchg al, ah
    mov byte ptr [r12+r8+11], 0; mov byte ptr [r12+r8+12], 0x33
    mov byte ptr [r12+r8+13], 0; mov byte ptr [r12+r8+14], 2
    mov byte ptr [r12+r8+15], 0; mov byte ptr [r12+r8+16], 0x1D # selected_group = X25519
    add r8, 17
    mov rdi, rbx; mov esi, 2; mov rdx, r12; mov rcx, r8; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    cmp qword ptr [rbx+24], 0; jne 305f
    mov rdi, rbx; call xtls_send_ccs
    test rax, rax; js .Lxhs_err
305: mov qword ptr [rsp+392], 1                     # srv_hrr_sent = 1
    jmp .Lxhs_read_ch2

309: # Real TLS 1.3 ServerHello
    mov eax, 0x0303; mov ecx, 0xFEFD; cmp qword ptr [rbx+24], 0; cmovne eax, ecx
    xchg al, ah; mov word ptr [r12+0], ax; xchg al, ah
    lea rdi, [r12+2]; lea rsi, [rbx+192]; mov edx, 32; call xpe_memcpy
    mov rcx, qword ptr [rsp+176]; mov byte ptr [r12+34], cl
    mov r8d, 35
    test rcx, rcx; jz 31f
    mov qword ptr [rsp+400], rcx
    lea rdi, [r12+35]; lea rsi, [rsp+128]; mov rdx, rcx; call xpe_memcpy
    mov rcx, qword ptr [rsp+400]; add r8, rcx
31: mov rax, qword ptr [rbx+56]; xchg al, ah; mov word ptr [r12+r8], ax; xchg al, ah
    mov byte ptr [r12+r8+2], 0
    mov byte ptr [r12+r8+3], 0; mov byte ptr [r12+r8+4], 46
    mov byte ptr [r12+r8+5], 0; mov byte ptr [r12+r8+6], 0x2B
    mov byte ptr [r12+r8+7], 0; mov byte ptr [r12+r8+8], 2
    mov rax, qword ptr [rsp+192]
    xchg al, ah; mov word ptr [r12+r8+9], ax; xchg al, ah
    mov byte ptr [r12+r8+11], 0; mov byte ptr [r12+r8+12], 0x33
    mov byte ptr [r12+r8+13], 0; mov byte ptr [r12+r8+14], 0x24
    mov byte ptr [r12+r8+15], 0; mov byte ptr [r12+r8+16], 0x1D
    mov byte ptr [r12+r8+17], 0; mov byte ptr [r12+r8+18], 0x20
    add r8, 19
    mov qword ptr [rsp+400], r8
    lea rdi, [r12+r8]; lea rsi, [rsp+32]; mov edx, 32; call xpe_memcpy
    mov r8, qword ptr [rsp+400]; add r8, 32
    mov rdi, rbx; mov esi, 2; mov rdx, r12; mov rcx, r8; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    cmp qword ptr [rbx+24], 0; jne 32f
    cmp qword ptr [rsp+392], 0; jne 32f             # already sent CCS after HRR
    mov rdi, rbx; call xtls_send_ccs
32: lea rdi, [rsp+96]; mov rsi, rsp; lea rdx, [rsp+64]; call xpe_x25519_raw
    test rax, rax; js .Lxhs_ill_err                 # H8: reject all-zero X25519 secret!
    mov rdi, rbx; lea rsi, [rsp+96]; call xtls13_hs_schedule
    mov qword ptr [rbx+96], 3
    cmp qword ptr [rbx+24], 0; je 33f
    mov qword ptr [rbx+80], 2; mov qword ptr [rbx+88], 2
33: mov word ptr [r12], 0
    mov rdi, rbx; mov esi, 8; mov rdx, r12; mov ecx, 2; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err

    # Certificate (type 11) — sends full PEM certificate chain (#89)
    mov byte ptr [r12+0], 0                         # request_context_len = 0
    mov rcx, 4                                      # pos in r12
    mov r9, qword ptr [rbx+32976]                   # chain_cnt
    test r9, r9; jz 332f
    mov r8, qword ptr [rbx+32968]                   # chain_ptr
331: mov eax, dword ptr [r8]; add r8, 4             # clen
    lea rdx, [rcx + rax + 5]; cmp rdx, 32768; ja .Lxhs_err
    mov edx, eax; shr edx, 16; mov byte ptr [r12+rcx], dl
    mov edx, eax; xchg dl, dh; mov word ptr [r12+rcx+1], dx
    add rcx, 3
    mov qword ptr [rsp+400], r8; mov qword ptr [rsp+408], r9
    mov qword ptr [rsp+416], rcx; mov qword ptr [rsp+424], rax
    lea rdi, [r12+rcx]; mov rsi, r8; mov rdx, rax; call xpe_memcpy
    mov r8, qword ptr [rsp+400]; mov r9, qword ptr [rsp+408]
    mov rcx, qword ptr [rsp+416]; mov rax, qword ptr [rsp+424]
    add r8, rax; add rcx, rax
    mov word ptr [r12+rcx], 0; add rcx, 2           # extensions_len = 0
    dec r9; jnz 331b
    jmp 333f
332: mov rax, qword ptr [rbx+1104]
    mov edx, eax; shr edx, 16; mov byte ptr [r12+rcx], dl
    mov edx, eax; xchg dl, dh; mov word ptr [r12+rcx+1], dx
    add rcx, 3
    mov qword ptr [rsp+416], rcx; mov qword ptr [rsp+424], rax
    lea rdi, [r12+rcx]; lea rsi, [rbx+1112]; mov rdx, rax; call xpe_memcpy
    mov rcx, qword ptr [rsp+416]; add rcx, qword ptr [rsp+424]
    mov word ptr [r12+rcx], 0; add rcx, 2
333: lea rax, [rcx - 4]                             # cert_list_len
    mov edx, eax; shr edx, 16; mov byte ptr [r12+1], dl
    xchg al, ah; mov word ptr [r12+2], ax; xchg al, ah
    mov rdi, rbx; mov esi, 11; mov rdx, r12; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err

    # CertificateVerify (type 15): Ed25519 (0x0807) or ECDSA P-256 (0x0403) (#89)
    lea rdi, [rsp+224]; mov esi, 0x20; mov edx, 64; call xpe_memset
    lea rdi, [rsp+288]; lea rsi, [rip+.Lxstr_cv_srv]; mov edx, 34; call xpe_memcpy
    mov rdi, rbx; call xtls_tr_data; mov rdi, rax; mov rsi, rdx; lea rdx, [rsp+322]; call xpe_sha256_raw
    cmp qword ptr [rbx+32960], 1; je 335f
    mov byte ptr [r12+0], 0x08; mov byte ptr [r12+1], 0x07; mov byte ptr [r12+2], 0; mov byte ptr [r12+3], 0x40
    lea rdi, [rbx+1040]; lea rsi, [rsp+224]; mov edx, 130; lea rcx, [r12+4]; call xpe_ed25519_sign_raw
    mov ecx, 68; jmp 336f
335: lea rdi, [rbx+1040]; lea rsi, [rsp+224]; mov edx, 130; lea rcx, [r12+4]; call xpe_ecdsa_p256_sign_der
    test rax, rax; jle .Lxhs_err
    mov byte ptr [r12+0], 0x04; mov byte ptr [r12+1], 0x03; mov byte ptr [r12+2], 0; mov byte ptr [r12+3], al
    lea rcx, [rax + 4]
336: mov rdi, rbx; mov esi, 15; mov rdx, r12; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err

    # Server Finished
    mov rdi, rbx; lea rsi, [rbx+1008]; mov rdx, r12; call xtls13_finished_mac
    mov rdi, rbx; mov esi, 20; mov rdx, r12; mov ecx, 32; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    # Keep application traffic secrets in conn+32896 / conn+32928 for KeyUpdate (#155)
    mov rdi, rbx; lea rsi, [rbx+32896]; lea rdx, [rbx+32928]; call xtls13_app_schedule
    mov rdi, rbx; lea rsi, [rbx+928]; lea rdx, [rsp+224]; call xtls13_finished_mac
    mov rdi, rbx; mov rsi, r12; mov edx, 256; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhs_alert
    cmp rdx, 20; jne .Lxhs_unexp
    cmp rax, 32; jne .Lxhs_dec_err
    mov rdi, r12; lea rsi, [rsp+224]; mov edx, 32; call xpe_ct_memcmp; test eax, eax; jnz .Lxhs_fin_err
    mov rdi, rbx; lea rsi, [rbx+32896]; lea rdx, [rbx+32928]; call xtls13_set_keys
    cmp qword ptr [rbx+24], 0; je 34f
    mov qword ptr [rbx+80], 3; mov qword ptr [rbx+88], 3
34: xor eax, eax; jmp .Lxhs_ret

.Lxhs_srv_legacy:
    # Select legacy cipher suite ONLY if offered by client (#153)
    mov rax, qword ptr [rsp+192]
    mov r10, qword ptr [rsp+368]
    cmp eax, 0x0303; je 4001f
    cmp eax, 0xFEFD; je 4001f
    cmp eax, 0x0300; je 4002f
    # TLS 1.0 / 1.1 / DTLS 1.0 -> 0x002F (bit 4)
    test r10d, 16; jz .Lxhs_hs_fail
    mov ecx, 0x002F; jmp 40f
4001: test r10d, 4; jz .Lxhs_hs_fail
    mov ecx, 0xC02B; jmp 40f
4002: test r10d, 32; jz .Lxhs_hs_fail
    mov ecx, 0x0005
40: mov qword ptr [rbx+56], rcx
    xchg al, ah; mov word ptr [r12+0], ax; xchg al, ah
    lea rdi, [r12+2]; lea rsi, [rbx+192]; mov edx, 32; call xpe_memcpy
    mov byte ptr [r12+34], 0
    mov rcx, qword ptr [rbx+56]; xchg cl, ch; mov word ptr [r12+35], cx; xchg cl, ch
    mov byte ptr [r12+37], 0
    mov ecx, 38
    cmp qword ptr [rsp+192], 0x0300; je 401f
    # RFC 5746 renegotiation_info ONLY when client sent SCSV 0x00FF or ext 0xFF01 (#153)
    test qword ptr [rsp+368], 64; jz 401f
    mov byte ptr [r12+38], 0; mov byte ptr [r12+39], 5
    mov byte ptr [r12+40], 0xFF; mov byte ptr [r12+41], 1
    mov byte ptr [r12+42], 0; mov byte ptr [r12+43], 1; mov byte ptr [r12+44], 0
    mov ecx, 45
401: mov rdi, rbx; mov esi, 2; mov rdx, r12; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err

    # Certificate (type 11) — sends full PEM certificate chain (#89)
    mov rcx, 3
    mov r9, qword ptr [rbx+32976]
    test r9, r9; jz 403f
    mov r8, qword ptr [rbx+32968]
402: mov eax, dword ptr [r8]; add r8, 4
    lea rdx, [rcx + rax + 3]; cmp rdx, 32768; ja .Lxhs_err
    mov edx, eax; shr edx, 16; mov byte ptr [r12+rcx], dl
    mov edx, eax; xchg dl, dh; mov word ptr [r12+rcx+1], dx
    add rcx, 3
    mov qword ptr [rsp+400], r8; mov qword ptr [rsp+408], r9
    mov qword ptr [rsp+416], rcx; mov qword ptr [rsp+424], rax
    lea rdi, [r12+rcx]; mov rsi, r8; mov rdx, rax; call xpe_memcpy
    mov r8, qword ptr [rsp+400]; mov r9, qword ptr [rsp+408]
    mov rcx, qword ptr [rsp+416]; mov rax, qword ptr [rsp+424]
    add r8, rax; add rcx, rax
    dec r9; jnz 402b
    jmp 404f
403: mov rax, qword ptr [rbx+1104]
    mov edx, eax; shr edx, 16; mov byte ptr [r12+rcx], dl
    mov edx, eax; xchg dl, dh; mov word ptr [r12+rcx+1], dx
    add rcx, 3
    mov qword ptr [rsp+416], rcx; mov qword ptr [rsp+424], rax
    lea rdi, [r12+rcx]; lea rsi, [rbx+1112]; mov rdx, rax; call xpe_memcpy
    mov rcx, qword ptr [rsp+416]; add rcx, qword ptr [rsp+424]
404: lea rax, [rcx - 3]
    mov edx, eax; shr edx, 16; mov byte ptr [r12+0], dl
    xchg al, ah; mov word ptr [r12+1], ax; xchg al, ah
    mov rdi, rbx; mov esi, 11; mov rdx, r12; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err

    # ServerKeyExchange (type 12): Ed25519 (0x0807) or ECDSA P-256 (0x0403) (#89)
    mov byte ptr [r12+0], 3; mov byte ptr [r12+1], 0; mov byte ptr [r12+2], 0x1D; mov byte ptr [r12+3], 32
    lea rdi, [r12+4]; lea rsi, [rsp+32]; mov edx, 32; call xpe_memcpy
    lea rdi, [rsp+224]; lea rsi, [rbx+160]; mov edx, 64; call xpe_memcpy
    lea rdi, [rsp+288]; mov rsi, r12; mov edx, 36; call xpe_memcpy
    cmp qword ptr [rbx+32960], 1; je 405f
    mov byte ptr [r12+36], 0x08; mov byte ptr [r12+37], 0x07; mov byte ptr [r12+38], 0; mov byte ptr [r12+39], 64
    lea rdi, [rbx+1040]; lea rsi, [rsp+224]; mov edx, 100; lea rcx, [r12+40]; call xpe_ed25519_sign_raw
    mov ecx, 104; jmp 406f
405: lea rdi, [rbx+1040]; lea rsi, [rsp+224]; mov edx, 100; lea rcx, [r12+40]; call xpe_ecdsa_p256_sign_der
    test rax, rax; jle .Lxhs_err
    mov byte ptr [r12+36], 0x04; mov byte ptr [r12+37], 0x03; mov byte ptr [r12+38], 0; mov byte ptr [r12+39], al
    lea rcx, [rax + 40]
406: mov rdi, rbx; mov esi, 12; mov rdx, r12; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err

    # ServerHelloDone (type 14)
    mov rdi, rbx; mov esi, 14; mov rdx, r12; xor ecx, ecx; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    # Recv ClientKeyExchange (type 16)
    mov rdi, rbx; mov rsi, r12; mov edx, 512; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhs_alert
    cmp rdx, 16; jne .Lxhs_unexp
    cmp rax, 33; jb .Lxhs_dec_err; cmp byte ptr [r12+0], 32; jne .Lxhs_dec_err
    lea rdi, [rsp+96]; mov rsi, rsp; lea rdx, [r12+1]; call xpe_x25519_raw
    test rax, rax; js .Lxhs_ill_err                 # H8: reject all-zero X25519 secret!
    mov rdi, rbx; lea rsi, [rsp+96]; mov edx, 32; call xtls_legacy_derive
    # Recv client ChangeCipherSpec
    mov rdi, rbx; mov rsi, r12; mov edx, 64; call xtls_recv_record
    test rax, rax; js .Lxhs_alert
    cmp rdx, 0x15; je 407f
    cmp rax, 1; jl .Lxhs_dec_err; cmp rdx, 0x14; jne .Lxhs_unexp
    or qword ptr [rbx+96], 2; mov qword ptr [rbx+72], 0
    cmp qword ptr [rbx+24], 0; je 41f
    mov qword ptr [rbx+88], 1
41: mov rdi, rbx; xor esi, esi; lea rdx, [rsp+96]; call xtls_legacy_fin_data
    mov qword ptr [rsp+208], rax
    mov rdi, rbx; mov rsi, r12; mov edx, 128; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhs_alert
    cmp rdx, 20; jne .Lxhs_unexp
    cmp rax, qword ptr [rsp+208]; jne .Lxhs_dec_err
    mov rdi, r12; lea rsi, [rsp+96]; mov rdx, qword ptr [rsp+208]; call xpe_ct_memcmp
    test eax, eax; jnz .Lxhs_fin_err
    # Send server CCS + Finished
    mov rdi, rbx; call xtls_send_ccs; test rax, rax; js .Lxhs_err
    or qword ptr [rbx+96], 1; mov qword ptr [rbx+64], 0
    cmp qword ptr [rbx+24], 0; je 42f
    mov qword ptr [rbx+80], 1
42: mov rdi, rbx; mov esi, 1; lea rdx, [rsp+96]; call xtls_legacy_fin_data
    mov rdi, rbx; mov esi, 20; lea rdx, [rsp+96]; mov rcx, rax; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    xor eax, eax; jmp .Lxhs_ret

407: xor ecx, ecx; cmp rax, 2; jb 408f; movzx ecx, byte ptr [r12+1]
408: mov rax, -1000; sub rax, rcx; jmp .Lxhs_ret
.Lxhs_unexp:   mov rax, -210; jmp .Lxhs_alert
.Lxhs_ovf_err: mov rax, -222; jmp .Lxhs_alert
.Lxhs_hs_fail: mov rax, -240; jmp .Lxhs_alert
.Lxhs_ill_err: mov rax, -247; jmp .Lxhs_alert
.Lxhs_dec_err: mov rax, -250; jmp .Lxhs_alert
.Lxhs_fin_err: mov rax, -251; jmp .Lxhs_alert
.Lxhs_ver_err: mov rax, -270; jmp .Lxhs_alert
.Lxhs_err:     mov rax, -1
.Lxhs_alert:
    # Send fatal alert once for local error codes -(200+alert) in [-455..-200] (#557/#747)
    cmp rax, -200; jg .Lxhs_ret
    cmp rax, -455; jl .Lxhs_ret
    mov qword ptr [rsp+400], rax
    cmp qword ptr [rbx+48], 0x0002; je 99f
    cmp qword ptr [rbx+48], 0; jne 98f
    mov ecx, 0x0303; mov edx, 0xFEFD; cmp qword ptr [rbx+24], 0; cmovne ecx, edx
    mov qword ptr [rbx+48], rcx
98: mov rdx, rax; neg rdx; sub rdx, 200
    mov rdi, rbx; mov esi, 2; call xtls_send_alert
99: mov rax, qword ptr [rsp+400]
.Lxhs_ret:
    add rsp, 512; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 7. Application Data Helpers (xtls_app_send, xtls_app_recv)
#    Non-blocking partial TX/RX (#156), TLS 1.3 KeyUpdate (#155), SSL 2.0 16368B limit (#748).
# ============================================================================
xtls_app_send:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 32
    mov rbx, rdi; mov qword ptr [rsp+0], rsi; mov qword ptr [rsp+8], rdx
    # Flush any previously buffered partial wire frame first (#156)
    cmp qword ptr [rbx+33056], 0; je 0f
    mov rdi, rbx; call xtls_io_flush_tx
    test rax, rax; js 9f                            # returns -11 (EAGAIN) or -1
    mov rax, qword ptr [rbx+33080]                  # nb_tx_app_len
    mov qword ptr [rbx+33080], 0
    test rax, rax; jnz 9f                           # pending record finished sending!
0:  xor r12d, r12d
1:  cmp r12, qword ptr [rsp+8]; jae 2f
    mov rcx, qword ptr [rsp+8]; sub rcx, r12
    mov eax, 16384; mov edx, 16368
    cmp qword ptr [rbx+48], 0x0002; cmove eax, edx  # SSL 2.0 max plaintext = 16368 (#748)
    cmp rcx, rax; jbe 11f; mov rcx, rax
11: mov qword ptr [rsp+16], rcx
    mov rdi, rbx; mov esi, 0x17; mov rdx, qword ptr [rsp+0]; add rdx, r12
    call xtls_send_record
    cmp rax, -11; je 7f
    test rax, rax; js 8f
    add r12, qword ptr [rsp+16]; jmp 1b
2:  mov rax, r12; jmp 9f
7:  # Record encrypted & buffered in nb_tx_buf; report chunk size once flushed
    mov rcx, qword ptr [rsp+16]; mov qword ptr [rbx+33080], rcx
    test r12, r12; jnz 2b
    mov rax, -11; jmp 9f
8:  test r12, r12; jnz 2b
    mov rax, -1
9:  add rsp, 32; pop r12; pop rbx; pop rbp; ret

xtls_app_recv:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 64
    # [rsp+0]=out, [rsp+8]=max_len, [rsp+16]=rec_len, [rsp+24]=pos, [rsp+32]=hdr_sz,
    # [rsp+40]=mlen, [rsp+48]=req_upd, [rsp+56]=ku_zero
    mov rbx, rdi; mov qword ptr [rsp+0], rsi; mov qword ptr [rsp+8], rdx
1:  mov r8, qword ptr [rbx+10344]; mov r9, qword ptr [rbx+10352]
    mov r10, r8; sub r10, r9; test r10, r10; jz 2f
    cmp r10, qword ptr [rsp+8]; jbe 11f; mov r10, qword ptr [rsp+8]
11: mov r12, r10
    mov rdi, qword ptr [rsp+0]; lea rsi, [rbx+10360+r9]; mov rdx, r12; call xpe_memcpy
    mov r9, qword ptr [rbx+10352]; add r9, r12
    cmp r9, qword ptr [rbx+10344]; jb 12f
    mov qword ptr [rbx+10344], 0; mov qword ptr [rbx+10352], 0; jmp 13f
12: mov qword ptr [rbx+10352], r9
13: mov rax, r12; jmp 9f
2:  mov qword ptr [rsp+48], 0                       # consecutive CCS counter (H10: max 2)
20: mov rdi, rbx; lea rsi, [rbx+10360]; mov edx, 18432; call xtls_recv_record
    test rax, rax; js 9f                            # propagates -11 (EAGAIN), -220, -222, -1 (#156)
    cmp rdx, 0x14; jne 21f
    inc qword ptr [rsp+48]
    cmp qword ptr [rsp+48], 2; ja 39f
    jmp 20b
21: mov qword ptr [rsp+48], 0
    cmp rdx, 0x15; je 7f
    cmp rdx, 0x16; je 3f
    cmp rdx, 0x17; jne 8f
    test rax, rax; jz 2b
    mov qword ptr [rbx+10344], rax; mov qword ptr [rbx+10352], 0; jmp 1b

3:  # Post-handshake record (0x16): handle TLS 1.3 NewSessionTicket(4) & KeyUpdate(24) (#155)
    mov rcx, qword ptr [rbx+48]
    cmp ecx, 0x0304; je 30f
    cmp ecx, 0xFEFC; jne 2b
30: mov qword ptr [rsp+16], rax                     # rec_len
    mov qword ptr [rsp+24], 0                       # pos = 0
    mov eax, 4; mov ecx, 12; cmp qword ptr [rbx+24], 0; cmovne eax, ecx
    mov qword ptr [rsp+32], rax                     # hdr_sz
31: mov r8, qword ptr [rsp+24]                      # pos
    cmp r8, qword ptr [rsp+16]; jae 2b
    mov r9, r8; add r9, qword ptr [rsp+32]          # pos + hdr_sz
    cmp r9, qword ptr [rsp+16]; ja 38f              # decode_error
    movzx eax, byte ptr [rbx+10360+r8]              # hs_type
    movzx ecx, byte ptr [rbx+10360+r8+1]; shl ecx, 16
    movzx edx, byte ptr [rbx+10360+r8+2]; shl edx, 8; or ecx, edx
    movzx edx, byte ptr [rbx+10360+r8+3]; or ecx, edx # mlen
    mov qword ptr [rsp+40], rcx
    lea r10, [r9 + rcx]                             # next_pos
    cmp r10, qword ptr [rsp+16]; ja 38f
    cmp eax, 4; je 34f                              # NewSessionTicket -> skip
    cmp eax, 24; jne 39f                            # unknown post-HS -> alert 10 + error!
    # KeyUpdate (RFC 8446 §4.6.3): mlen MUST be 1, request_update MUST be 0 or 1
    cmp rcx, 1; jne 37f
    movzx edx, byte ptr [rbx+10360+r9]              # request_update
    cmp edx, 1; ja 37f
    mov qword ptr [rsp+48], rdx
    mov qword ptr [rsp+24], r10                     # advance pos before calls
    mov rdi, rbx; xor esi, esi; call xtls13_update_key  # update read key + reset read_seq!
    cmp qword ptr [rsp+48], 0; je 31b
    mov byte ptr [rsp+56], 0                        # update_not_requested
    mov rdi, rbx; mov esi, 24; lea rdx, [rsp+56]; mov ecx, 1; xor r8d, r8d; call xtls_send_hs
    cmp rax, -11; je 33f
    test rax, rax; js 8f
33: mov rdi, rbx; mov esi, 1; call xtls13_update_key    # update write key + reset write_seq!
    jmp 31b
34: mov qword ptr [rsp+24], r10; jmp 31b

37: mov rdi, rbx; mov esi, 2; mov edx, 47; call xtls_send_alert
    mov rax, -247; jmp 9f
38: mov rdi, rbx; mov esi, 2; mov edx, 50; call xtls_send_alert
    mov rax, -250; jmp 9f
39: mov rdi, rbx; mov esi, 2; mov edx, 10; call xtls_send_alert
    mov rax, -210; jmp 9f

7:  cmp rax, 2; jb 71f
    movzx ecx, byte ptr [rbx+10361]                 # alert description
    test ecx, ecx; jz 71f                           # close_notify -> EOF (0)
    mov rax, -1000; sub rax, rcx; jmp 9f
71: xor eax, eax; jmp 9f
8:  mov rax, -1
9:  add rsp, 64; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 8. Dispatch Handlers for Ops 32..46 (tls.*)
# ============================================================================
.Lxpe_op_tls_connect:
    mov r8d, 0x0303; mov r9d, 0x0304; xor ebx, ebx; jmp .Lxpe_tls_conn_go
.Lxpe_op_tls_connect_ver:
    mov rdi, qword ptr [r12+32]; mov rsi, qword ptr [r12+48]; xor edx, edx
    call xtls_validate_ver_range
    test rax, rax; js .Lxpe_ret
    xor ebx, ebx; jmp .Lxpe_tls_conn_go
.Lxpe_op_dtls_connect:
    mov rdi, qword ptr [r12+32]; mov rsi, qword ptr [r12+48]; mov edx, 1
    call xtls_validate_ver_range
    test rax, rax; js .Lxpe_ret
    mov ebx, 1

.Lxpe_tls_conn_go:
    cmp qword ptr [r12+16], 65535; ja .Lxpe_ret_neg1
    push r8; push r9; push rbx
    mov edi, 0x544C; call xtls_alloc_obj
    pop rbx; pop r9; pop r8
    test rax, rax; js .Lxpe_ret_neg1
    push rax; push rdx                              # [rsp+8]=handle, [rsp+0]=conn
    mov qword ptr [rdx+16], 0
    mov qword ptr [rdx+24], rbx
    mov qword ptr [rdx+32], r8
    mov qword ptr [rdx+40], r9
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+16]; mov rdx, rbx
    mov rax, qword ptr [rsp]; lea rcx, [rax+112]; lea r8, [rax+144]
    call xtls_sock_connect
    test rax, rax; js .Lxpe_tc_fail
    mov rdx, qword ptr [rsp]; mov qword ptr [rdx+8], rax
    mov rdi, rdx; mov rsi, qword ptr [r12+0]; call xtls_handshake_client
    test rax, rax; js .Lxpe_tc_fail_fd
    pop rdx; pop rax; jmp .Lxpe_ret
.Lxpe_tc_fail_fd:
    mov rbx, rax
    mov rdx, qword ptr [rsp]; mov rdi, qword ptr [rdx+8]; call xtls_close_fd
    jmp .Lxpe_tc_fail_code
.Lxpe_tc_fail:
    mov rbx, rax
.Lxpe_tc_fail_code:
    pop rdx; pop rdi; call xtls_free_obj
    mov rax, rbx; jmp .Lxpe_ret

.Lxpe_op_tls_listen:
    mov r8d, 0x0303; mov r9d, 0x0304; xor ebx, ebx; jmp .Lxpe_tls_lstn_go
.Lxpe_op_tls_listen_ver:
    mov rdi, qword ptr [r12+64]; mov rsi, qword ptr [r12+80]; xor edx, edx
    call xtls_validate_ver_range
    test rax, rax; js .Lxpe_ret
    xor ebx, ebx; jmp .Lxpe_tls_lstn_go
.Lxpe_op_dtls_listen:
    mov rdi, qword ptr [r12+64]; mov rsi, qword ptr [r12+80]; mov edx, 1
    call xtls_validate_ver_range
    test rax, rax; js .Lxpe_ret
    mov ebx, 1

.Lxpe_tls_lstn_go:
    cmp qword ptr [r12+16], 65535; ja .Lxpe_ret_neg1
    push r8; push r9; push rbx
    mov edi, 0x544D; call xtls_alloc_obj
    pop rbx; pop r9; pop r8
    test rax, rax; js .Lxpe_ret_neg1
    push rax; push rdx
    mov qword ptr [rdx+16], 1
    mov qword ptr [rdx+24], rbx
    mov qword ptr [rdx+32], r8
    mov qword ptr [rdx+40], r9
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+16]; mov rdx, rbx
    call xtls_sock_listen
    test rax, rax; js .Lxpe_tc_fail
    mov rdx, qword ptr [rsp]; mov qword ptr [rdx+8], rax
    mov rdi, rdx; mov rsi, qword ptr [r12+32]; mov rdx, qword ptr [r12+48]
    call xpe_tls_setup_cert
    test rax, rax; js .Lxpe_tc_fail_fd
    pop rdx; pop rax; jmp .Lxpe_ret

.Lxpe_op_tls_accept:
    mov rdi, qword ptr [r12+0]; call xtls_get_obj
    test rax, rax; jz .Lxpe_ret_neg1
    mov rbx, rax                                    # srv
    mov rdi, qword ptr [rbx+8]; xor esi, esi; xor edx, edx
    mov eax, 43; mov ecx, 30; call xpe_syscall6
    test rax, rax; js .Lxpe_ret_neg1
    push rax                                        # cli_fd
    mov edi, 0x544C; call xtls_alloc_obj
    pop rcx                                         # cli_fd
    test rax, rax; jns 1f
    mov rdi, rcx; call xtls_close_fd; jmp .Lxpe_ret_neg1
1:  push rax; push rdx
    mov qword ptr [rdx+8], rcx
    mov qword ptr [rdx+16], 1; mov qword ptr [rdx+24], 0
    mov rax, qword ptr [rbx+32]; mov qword ptr [rdx+32], rax
    mov rax, qword ptr [rbx+40]; mov qword ptr [rdx+40], rax
    mov rax, qword ptr [rbx+32960]; mov qword ptr [rdx+32960], rax  # key_type (#89)
    mov rax, qword ptr [rbx+32968]; mov qword ptr [rdx+32968], rax  # chain_ptr (#89)
    mov rax, qword ptr [rbx+32976]; mov qword ptr [rdx+32976], rax  # chain_cnt (#89)
    lea rdi, [rdx+1040]; lea rsi, [rbx+1040]; mov edx, 1096; call xpe_memcpy
    mov rdi, qword ptr [rsp]; call xtls_handshake_server
    test rax, rax; js .Lxpe_tc_fail_fd
    pop rdx; pop rax; jmp .Lxpe_ret

.Lxpe_op_dtls_accept:
    mov rdi, qword ptr [r12+0]; call xtls_get_obj
    test rax, rax; jz .Lxpe_ret_neg1
    mov rbx, rax
    mov edi, 0x544C; call xtls_alloc_obj
    test rax, rax; js .Lxpe_ret_neg1
    push rax; push rdx
    mov rax, qword ptr [rbx+8]; mov qword ptr [rdx+8], rax
    mov qword ptr [rdx+16], 1; mov qword ptr [rdx+24], 1
    mov qword ptr [rdx+152], 1                                      # shared_fd = 1 (#539)
    mov rax, qword ptr [rbx+32]; mov qword ptr [rdx+32], rax
    mov rax, qword ptr [rbx+40]; mov qword ptr [rdx+40], rax
    mov rax, qword ptr [rbx+32960]; mov qword ptr [rdx+32960], rax  # key_type (#89)
    mov rax, qword ptr [rbx+32968]; mov qword ptr [rdx+32968], rax  # chain_ptr (#89)
    mov rax, qword ptr [rbx+32976]; mov qword ptr [rdx+32976], rax  # chain_cnt (#89)
    lea rdi, [rdx+1040]; lea rsi, [rbx+1040]; mov edx, 1096; call xpe_memcpy
    mov rdi, qword ptr [rsp]; call xtls_handshake_server
    test rax, rax; js .Lxpe_tc_fail
    pop rdx; pop rax; jmp .Lxpe_ret

.Lxpe_op_tls_wrap_fd:
    # Detect DTLS BEFORE applying default min/max versions (#539, #684)
    mov rdi, qword ptr [r12+64]
    mov rsi, qword ptr [r12+80]
    xor edx, edx; cmp rdi, 0xFE00; setnb dl
    xor ecx, ecx; cmp rsi, 0xFE00; setnb cl
    or  edx, ecx                                    # is_dtls
    push rdx
    call xtls_validate_ver_range
    pop rcx                                         # is_dtls
    test rax, rax; js .Lxpe_ret
    push r8; push r9; push rcx
    mov edi, 0x544C; call xtls_alloc_obj
    pop rcx; pop r9; pop r8
    test rax, rax; js .Lxpe_ret_neg1
    push rax; push rdx
    mov rax, qword ptr [r12+0];  mov qword ptr [rdx+8], rax
    mov rbx, qword ptr [r12+16]; mov qword ptr [rdx+16], rbx
    mov qword ptr [rdx+24], rcx                     # is_dtls
    mov qword ptr [rdx+32], r8; mov qword ptr [rdx+40], r9
    test rbx, rbx; jnz 3f
    mov rdi, rdx; mov rsi, qword ptr [r12+32]; call xtls_handshake_client; jmp 4f
3:  mov rdi, rdx; mov rsi, qword ptr [r12+32]; mov rdx, qword ptr [r12+48]; call xpe_tls_setup_cert
    test rax, rax; js .Lxpe_tc_fail
    mov rdi, qword ptr [rsp]; call xtls_handshake_server
4:  test rax, rax; js .Lxpe_tc_fail
    pop rdx; pop rax; jmp .Lxpe_ret

.Lxpe_op_tls_send:
    mov rdi, qword ptr [r12+0]; call xtls_get_obj; test rax, rax; jz .Lxpe_ret_neg1
    mov rbx, rax
    mov rdi, qword ptr [r12+16]; call xpe_strlen
    mov rdi, rbx; mov rsi, qword ptr [r12+16]; mov rdx, rax; call xtls_app_send; jmp .Lxpe_ret

.Lxpe_op_tls_send_bytes:
    mov rdi, qword ptr [r12+0]; call xtls_get_obj; test rax, rax; jz .Lxpe_ret_neg1
    mov rdx, qword ptr [r12+32]; mov rcx, qword ptr [r12+24]; cmp rdx, rcx; cmova rdx, rcx
    mov rdi, rax; mov rsi, qword ptr [r12+16]; call xtls_app_send; jmp .Lxpe_ret

.Lxpe_op_tls_recv:
    mov rdi, qword ptr [r12+0]; call xtls_get_obj; test rax, rax; jz .Lxpe_tls_empty
    mov rbx, rax
    mov r8, qword ptr [r12+16]; cmp r8, 1; jge 1f; mov r8d, 1
1:  push r8; lea rdi, [r8+1]; call r13; pop r8
    test rax, rax; jz .Lxpe_tls_empty
    push rax
    mov rdi, rbx; mov rsi, rax; mov rdx, r8; call xtls_app_recv
    pop rcx
    test rax, rax; jle .Lxpe_tls_empty
    mov byte ptr [rcx+rax], 0; mov rax, rcx; jmp .Lxpe_ret
.Lxpe_tls_empty:
    mov edi, 1; call r13; mov byte ptr [rax], 0; jmp .Lxpe_ret

.Lxpe_op_tls_recv_bytes:
    mov rdi, qword ptr [r12+0]; call xtls_get_obj; test rax, rax; jz .Lxpe_ret_neg1
    mov rdi, rax; mov rsi, qword ptr [r12+16]; mov rdx, qword ptr [r12+24]
    call xtls_app_recv; jmp .Lxpe_ret

.Lxpe_op_tls_version:
    mov rdi, qword ptr [r12+0]; call xtls_get_obj; test rax, rax; jz .Lxpe_ret_neg1
    mov rax, qword ptr [rax+48]; jmp .Lxpe_ret

.Lxpe_op_tls_close:
    mov rdi, qword ptr [r12+0]; call xtls_get_obj; test rax, rax; jz .Lxpe_ret_neg1
    mov rbx, rax
    cmp qword ptr [rbx+0], 0x544C; jne 1f
    cmp qword ptr [rbx+48], 0x0002; je 1f
    test qword ptr [rbx+96], 1; jz 1f
    mov rdi, rbx; mov esi, 1; xor edx, edx; call xtls_send_alert
1:  cmp qword ptr [rbx+0], 0x544C; jne 2f
    cmp qword ptr [rbx+152], 0; jne 3f              # skip close ONLY for shared_fd (dtlsAccept, #539)
2:  mov rdi, qword ptr [rbx+8]; call xtls_close_fd
3:  mov rdi, qword ptr [r12+0]; call xtls_free_obj
    xor eax, eax; jmp .Lxpe_ret
