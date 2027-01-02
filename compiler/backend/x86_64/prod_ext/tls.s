# compiler/backend/x86_64/prod_ext/tls.s
# 100% Pure x86_64 Assembly: 9-Version SSL/TLS/DTLS Handshake Engine & Ops 32..46
# Versions: SSL 2.0, SSL 3.0, TLS 1.0, TLS 1.1, TLS 1.2, TLS 1.3, DTLS 1.0, DTLS 1.2, DTLS 1.3

# ============================================================================
# 1. Version Ranking & Handshake Message Framing
# ============================================================================
# xtls_ver_rank(rdi=ver) -> rax=1..9 (0=invalid)
xtls_ver_rank:
    cmp edi, 0x0002; je 1f
    cmp edi, 0x0300; je 2f
    cmp edi, 0x0301; je 3f
    cmp edi, 0x0302; je 4f
    cmp edi, 0x0303; je 5f
    cmp edi, 0x0304; je 6f
    cmp edi, 0xFEFF; je 7f
    cmp edi, 0xFEFD; je 8f
    cmp edi, 0xFEFC; je 9f
    xor eax, eax; ret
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
3:  cmp qword ptr [rbx+24], 0; je 4f
    mov rdi, rbx; mov esi, 0x16; mov rdx, qword ptr [rbx+80]
    mov rcx, qword ptr [rbx+96]; and ecx, 1
    mov r8, r12; mov r9, qword ptr [rsp+32]
    call xdtls_flight_add
4:  mov rdi, rbx; mov esi, 0x16; mov rdx, r12; mov rcx, qword ptr [rsp+32]
    call xtls_send_record
    add rsp, 48; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 1b. DTLS Flight, Reassembly, Retransmission & Timeout Layer (RFC 6347)
#     dtls_st pointer at conn+152 (2048B arena-allocated on first DTLS op):
#       +0   : rx_next_seq       +8  : flight_cnt        +16 : flight_dir
#       +24  : flight_rx_started +32 : in_handshake      +40 : poll_timeout_ms
#       +48  : fin_rtx_cnt       +56 : flight_has_key    +64 : epoch_wseq[4]
#       +96  : flight_key[32]    +128: flight_iv[16]     +144: flight_mac[32]
#       +192 : flight_items[16 x 40B] ({rtype, epoch, enc_flag, len, data_ptr})
#       +832 : reasm_slots[8 x 48B]   ({in_use, mseq, hs_type, mlen, have_bytes, buf_ptr})
#     Retransmission schedule: 250ms, 500ms, 1000ms, 2000ms, 4000ms (total ~7.75s)
# ============================================================================
# xdtls_ensure_state(rdi=conn) -> rax=dtls_st
xdtls_ensure_state:
    mov rax, qword ptr [rdi+152]
    test rax, rax; jnz 9f
    push rbp; mov rbp, rsp
    push rbx; push r12
    mov rbx, rdi
    mov edi, 2048; call r13
    mov r12, rax
    test r12, r12; jz 8f
    mov rdi, r12; xor esi, esi; mov edx, 2048; call xpe_memset
    mov qword ptr [r12+32], 1       # in_handshake = 1
    mov qword ptr [rbx+152], r12
8:  mov rax, r12
    pop r12; pop rbx; pop rbp
9:  ret

# xdtls_handshake_done(rdi=conn)
xdtls_handshake_done:
    cmp qword ptr [rdi+24], 0; je 1f
    mov rax, qword ptr [rdi+152]
    test rax, rax; jz 1f
    mov qword ptr [rax+32], 0       # in_handshake = 0
    mov qword ptr [rax+16], 0       # flight_dir = 0
    mov qword ptr [rax+24], 0       # flight_rx_started = 0
    mov qword ptr [rax+48], 0       # fin_rtx_cnt = 0
1:  ret

# xdtls_flight_add(rdi=conn, rsi=rtype, rdx=epoch, rcx=enc_flag, r8=payload, r9=len)
xdtls_flight_add:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 64
    mov rbx, rdi
    mov qword ptr [rsp+0],  rsi     # rtype
    mov qword ptr [rsp+8],  rdx     # epoch
    mov qword ptr [rsp+16], rcx     # enc_flag
    mov qword ptr [rsp+24], r8      # payload
    mov qword ptr [rsp+32], r9      # len
    call xdtls_ensure_state
    mov r12, rax                    # st
    test r12, r12; jz 9f
    cmp qword ptr [r12+16], 0; jne 1f
    mov qword ptr [r12+8],  0       # flight_cnt = 0
    mov qword ptr [r12+16], 1       # flight_dir = 1
    mov qword ptr [r12+56], 0       # flight_has_key = 0
    mov qword ptr [r12+48], 0       # fin_rtx_cnt = 0
1:  mov rax, qword ptr [r12+8]
    cmp rax, 16; jae 9f
    mov rdi, qword ptr [rsp+32]; add rdi, 16; call r13
    test rax, rax; jz 9f
    mov qword ptr [rsp+40], rax     # copy
    mov rdi, rax; mov rsi, qword ptr [rsp+24]; mov rdx, qword ptr [rsp+32]; call xpe_memcpy
    mov rax, qword ptr [r12+8]      # cnt
    imul rcx, rax, 40
    lea rcx, [r12 + rcx + 192]      # item ptr
    mov rdx, qword ptr [rsp+0];  mov qword ptr [rcx+0],  rdx
    mov rdx, qword ptr [rsp+8];  mov qword ptr [rcx+8],  rdx
    mov rdx, qword ptr [rsp+16]; mov qword ptr [rcx+16], rdx
    mov rdx, qword ptr [rsp+32]; mov qword ptr [rcx+24], rdx
    mov rdx, qword ptr [rsp+40]; mov qword ptr [rcx+32], rdx
    inc qword ptr [r12+8]
    cmp qword ptr [rsp+16], 0; je 9f
    cmp qword ptr [r12+56], 0; jne 9f
    mov qword ptr [r12+56], 1
    lea rdi, [r12+96];  lea rsi, [rbx+224]; mov edx, 32; call xpe_memcpy
    lea rdi, [r12+128]; lea rsi, [rbx+288]; mov edx, 16; call xpe_memcpy
    lea rdi, [r12+144]; lea rsi, [rbx+320]; mov edx, 32; call xpe_memcpy
9:  add rsp, 64; pop r12; pop rbx; pop rbp; ret

# xdtls_retransmit_flight(rdi=conn) -> rax=0|-1
xdtls_retransmit_flight:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 160
    # [rsp+0..31]: saved_key, [rsp+32..47]: saved_iv, [rsp+48..79]: saved_mac
    # [rsp+80]: saved_enc, [rsp+88]: saved_wep, [rsp+96]: has_key, [rsp+104]: i, [rsp+112]: cnt, [rsp+120]: status
    mov rbx, rdi
    call xdtls_ensure_state
    mov r12, rax
    test r12, r12; jz .Lxdrf_ok
    mov rax, qword ptr [r12+8]
    test rax, rax; jz .Lxdrf_ok
    mov qword ptr [rsp+112], rax
    mov rax, qword ptr [rbx+96]; mov qword ptr [rsp+80], rax
    mov rax, qword ptr [rbx+80]; mov qword ptr [rsp+88], rax
    mov rax, qword ptr [r12+56]; mov qword ptr [rsp+96], rax
    test rax, rax; jz 1f
    lea rdi, [rsp+0];  lea rsi, [rbx+224]; mov edx, 32; call xpe_memcpy
    lea rdi, [rsp+32]; lea rsi, [rbx+288]; mov edx, 16; call xpe_memcpy
    lea rdi, [rsp+48]; lea rsi, [rbx+320]; mov edx, 32; call xpe_memcpy
1:  mov qword ptr [rsp+104], 0
2:  mov rax, qword ptr [rsp+104]
    cmp rax, qword ptr [rsp+112]; jae 4f
    imul rcx, rax, 40
    lea rcx, [r12 + rcx + 192]
    mov rdx, qword ptr [rcx+8];  mov qword ptr [rbx+80], rdx
    mov r8,  qword ptr [rcx+16]
    mov rdx, qword ptr [rsp+80]; and rdx, -2
    mov r9, r8; and r9d, 1; or rdx, r9
    mov qword ptr [rbx+96], rdx
    test r8, r8; jz 3f
    cmp qword ptr [rsp+96], 0; je 3f
    lea rdi, [rbx+224]; lea rsi, [r12+96];  mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+288]; lea rsi, [r12+128]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+320]; lea rsi, [r12+144]; mov edx, 32; call xpe_memcpy
3:  mov rax, qword ptr [rsp+104]
    imul rcx, rax, 40
    lea rcx, [r12 + rcx + 192]
    mov rdi, rbx
    mov rsi, qword ptr [rcx+0]
    mov rdx, qword ptr [rcx+32]
    mov rcx, qword ptr [rcx+24]
    call xtls_send_record
    test rax, rax; js 5f
    inc qword ptr [rsp+104]
    jmp 2b
4:  mov qword ptr [rsp+120], 0; jmp 6f
5:  mov qword ptr [rsp+120], -1
6:  mov rax, qword ptr [rsp+80]; mov qword ptr [rbx+96], rax
    mov rax, qword ptr [rsp+88]; mov qword ptr [rbx+80], rax
    cmp qword ptr [rsp+96], 0; je 7f
    lea rdi, [rbx+224]; lea rsi, [rsp+0];  mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+288]; lea rsi, [rsp+32]; mov edx, 16; call xpe_memcpy
    lea rdi, [rbx+320]; lea rsi, [rsp+48]; mov edx, 32; call xpe_memcpy
7:  mov rax, qword ptr [rsp+120]; jmp 9f
.Lxdrf_ok:
    xor eax, eax
9:  add rsp, 160; pop r12; pop rbx; pop rbp; ret

# xdtls_reasm_feed(rdi=conn, rsi=rec_buf, rdx=rec_len) -> rax=0(dup/ign)|1(progress)|2(rtx_prev_flight)
xdtls_reasm_feed:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 112
    # [rsp+0]: rec_buf, [rsp+8]: rec_len, [rsp+16]: pos, [rsp+24]: result
    # [rsp+32]: hs_type, [rsp+40]: mlen, [rsp+48]: mseq, [rsp+56]: foff, [rsp+64]: flen, [rsp+72]: frag_data
    mov rbx, rdi
    mov qword ptr [rsp+0], rsi
    mov qword ptr [rsp+8], rdx
    call xdtls_ensure_state
    mov r12, rax                    # st
    test r12, r12; jz .Lxdrf2_zero
    mov qword ptr [rsp+16], 0       # pos
    mov qword ptr [rsp+24], 0       # result
.Lxdrf2_lp:
    mov rcx, qword ptr [rsp+16]
    lea rax, [rcx + 12]
    cmp rax, qword ptr [rsp+8]; ja .Lxdrf2_ret
    mov r8, qword ptr [rsp+0]; add r8, rcx          # p
    movzx eax, byte ptr [r8+0]; mov qword ptr [rsp+32], rax # hs_type
    movzx eax, byte ptr [r8+1]; shl eax, 16
    movzx edx, byte ptr [r8+2]; shl edx, 8; or eax, edx
    movzx edx, byte ptr [r8+3]; or eax, edx
    mov qword ptr [rsp+40], rax                     # mlen
    movzx eax, byte ptr [r8+4]; shl eax, 8
    movzx edx, byte ptr [r8+5]; or eax, edx
    mov qword ptr [rsp+48], rax                     # mseq
    movzx eax, byte ptr [r8+6]; shl eax, 16
    movzx edx, byte ptr [r8+7]; shl edx, 8; or eax, edx
    movzx edx, byte ptr [r8+8]; or eax, edx
    mov qword ptr [rsp+56], rax                     # foff
    movzx eax, byte ptr [r8+9]; shl eax, 16
    movzx edx, byte ptr [r8+10]; shl edx, 8; or eax, edx
    movzx edx, byte ptr [r8+11]; or eax, edx
    mov qword ptr [rsp+64], rax                     # flen
    lea r9, [rcx + 12]; add r9, rax
    cmp r9, qword ptr [rsp+8]; ja .Lxdrf2_ret       # truncated fragment
    lea r10, [r8 + 12]; mov qword ptr [rsp+72], r10 # frag_data
    mov qword ptr [rsp+16], r9                      # advance pos

    mov r9,  qword ptr [r12+0]                      # next_seq
    mov r10, qword ptr [rsp+48]                     # mseq
    cmp r10, r9; jae .Lxdrf2_cur
    # Old message (mseq < next_seq)
    cmp qword ptr [r12+24], 0; jne .Lxdrf2_lp       # flight_rx_started
    lea rax, [r10 + 1]; cmp rax, r9; jne .Lxdrf2_lp
    mov rax, qword ptr [rsp+56]; add rax, qword ptr [rsp+64]
    cmp rax, qword ptr [rsp+40]; jne .Lxdrf2_lp
    cmp qword ptr [rsp+24], 0; jne .Lxdrf2_lp
    mov qword ptr [rsp+24], 2
    jmp .Lxdrf2_lp

.Lxdrf2_cur:
    mov rax, r10; sub rax, r9
    cmp rax, 8; jae .Lxdrf2_lp
    mov r11, qword ptr [rsp+40]                     # mlen
    cmp r11, 8192; ja .Lxdrf2_lp
    mov rcx, qword ptr [rsp+56]                     # foff
    cmp rcx, r11; ja .Lxdrf2_lp
    mov rdx, r11; sub rdx, rcx
    cmp qword ptr [rsp+64], rdx; ja .Lxdrf2_lp      # flen <= mlen - foff
    test r11, r11; jz 10f                           # zero-length message valid
    cmp qword ptr [rsp+64], 0; je .Lxdrf2_lp        # reject empty frag for non-zero mlen
10:

    # slot ptr = st + 832 + (mseq & 7) * 48
    mov rax, r10; and eax, 7; imul rax, rax, 48
    lea r8, [r12 + rax + 832]
    cmp qword ptr [r8+0], 0; jne .Lxdrf2_exist
    mov qword ptr [r8+0], 1
    mov qword ptr [r8+8], r10
    mov rax, qword ptr [rsp+32]; mov qword ptr [r8+16], rax
    mov qword ptr [r8+24], r11
    mov qword ptr [r8+32], 0
    mov qword ptr [r8+40], 0
    test r11, r11; jnz 1f
    mov qword ptr [rsp+24], 1
    jmp .Lxdrf2_lp
1:  lea rdi, [r11 * 2 + 16]; call r13
    mov r10, qword ptr [rsp+48]; and r10d, 7; imul r10, r10, 48
    lea r8, [r12 + r10 + 832]
    test rax, rax; jnz 2f
    mov qword ptr [r8+0], 0; jmp .Lxdrf2_lp
2:  mov qword ptr [r8+40], rax
    mov r11, qword ptr [rsp+40]
    lea rdi, [rax + r11]; xor esi, esi; mov rdx, r11; call xpe_memset
    mov r10, qword ptr [rsp+48]; and r10d, 7; imul r10, r10, 48
    lea r8, [r12 + r10 + 832]
    mov r11, qword ptr [rsp+40]
    jmp .Lxdrf2_copy

.Lxdrf2_exist:
    cmp qword ptr [r8+8], r10; jne .Lxdrf2_lp
    mov rax, qword ptr [rsp+32]; cmp qword ptr [r8+16], rax; jne .Lxdrf2_lp
    cmp qword ptr [r8+24], r11; jne .Lxdrf2_lp

.Lxdrf2_copy:
    mov rcx, qword ptr [rsp+64]                     # flen
    test rcx, rcx; jz .Lxdrf2_lp
    mov r9, qword ptr [r8+40]                       # body
    test r9, r9; jz .Lxdrf2_lp
    lea r10, [r9 + r11]                             # seen = body + mlen
    mov rdx, qword ptr [r8+32]                      # have_bytes
    mov rsi, qword ptr [rsp+72]                     # frag_data
    mov rdi, qword ptr [rsp+56]                     # foff
    xor eax, eax                                    # k = 0
3:  cmp rax, rcx; jae 4f
    lea r11, [rdi + rax]
    cmp byte ptr [r10 + r11], 0; jne 35f
    mov byte ptr [r10 + r11], 1
    mov r11b, byte ptr [rsi + rax]
    push rcx; lea rcx, [rdi + rax]; mov byte ptr [r9 + rcx], r11b; pop rcx
    inc rdx
    mov qword ptr [rsp+24], 1
35: inc rax; jmp 3b
4:  mov qword ptr [r8+32], rdx
    jmp .Lxdrf2_lp

.Lxdrf2_zero:
    xor eax, eax; jmp 9f
.Lxdrf2_ret:
    mov rax, qword ptr [rsp+24]
9:  add rsp, 112; pop r12; pop rbx; pop rbp; ret

# xdtls_recv_hs(rdi=conn, rsi=body_out, rdx=max_len, rcx=add_tr) -> rax=blen|-1, rdx=hs_type
xdtls_recv_hs:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 112
    # [rsp+0]: body_out, [rsp+8]: max_len, [rsp+16]: add_tr, [rsp+24]: cur_timeout_ms
    # [rsp+32]: retry_cnt, [rsp+40]: bad_cnt/body_ptr, [rsp+48]: mlen, [rsp+56]: hs_type
    # [rsp+64..75]: canon_hdr12, [rsp+80]: rx_cnt
    mov rbx, rdi
    mov qword ptr [rsp+0],  rsi
    mov qword ptr [rsp+8],  rdx
    mov qword ptr [rsp+16], rcx
    call xdtls_ensure_state
    mov r12, rax                    # st
    test r12, r12; jz .Lxdrh_err
    cmp qword ptr [r12+16], 0; je 1f
    mov qword ptr [r12+16], 0       # flight_dir = 0
    mov qword ptr [r12+24], 0       # flight_rx_started = 0
1:  mov qword ptr [rsp+24], 250     # cur_timeout_ms = 250
    mov qword ptr [rsp+32], 0       # retry_cnt = 0
    mov qword ptr [rsp+40], 0       # bad_cnt = 0
    mov qword ptr [rsp+80], 0       # rx_cnt = 0

.Lxdrh_check:
    mov r10, qword ptr [r12+0]      # rx_next_seq
    mov rax, r10; and eax, 7; imul rax, rax, 48
    lea r8, [r12 + rax + 832]
    cmp qword ptr [r8+0], 0; je .Lxdrh_recv
    cmp qword ptr [r8+8], r10; jne .Lxdrh_recv
    mov rax, qword ptr [r8+24]      # mlen
    cmp qword ptr [r8+32], rax; jne .Lxdrh_recv

    # Complete message ready!
    mov qword ptr [rsp+48], rax     # mlen
    mov rcx, qword ptr [r8+16]; mov qword ptr [rsp+56], rcx # hs_type
    mov rdx, qword ptr [r8+40]; mov qword ptr [rsp+40], rdx # body_ptr
    mov qword ptr [r8+0], 0         # release slot
    lea r9, [r10 + 1]; mov qword ptr [r12+0], r9 # rx_next_seq++
    mov qword ptr [r12+24], 1       # flight_rx_started = 1
    cmp rax, qword ptr [rsp+8]; ja .Lxdrh_err
    cmp qword ptr [rsp+16], 0; je 2f
    # RFC 6347 Section 4.2.6: canonical unfragmented 12-byte header for transcript
    mov cl, byte ptr [rsp+56]; mov byte ptr [rsp+64], cl
    mov ecx, eax; shr ecx, 16; mov byte ptr [rsp+65], cl
    mov ecx, eax; xchg cl, ch; mov word ptr [rsp+66], cx
    mov ecx, r10d; xchg cl, ch; mov word ptr [rsp+68], cx
    mov byte ptr [rsp+70], 0; mov byte ptr [rsp+71], 0; mov byte ptr [rsp+72], 0
    mov ecx, eax; shr ecx, 16; mov byte ptr [rsp+73], cl
    mov ecx, eax; xchg cl, ch; mov word ptr [rsp+74], cx
    mov rdi, rbx; lea rsi, [rsp+64]; mov edx, 12; call xtls_tr_append
    mov rdx, qword ptr [rsp+48]; test rdx, rdx; jz 2f
    mov rdi, rbx; mov rsi, qword ptr [rsp+40]; call xtls_tr_append
2:  mov rdx, qword ptr [rsp+48]; test rdx, rdx; jz 3f
    mov rdi, qword ptr [rsp+0]; mov rsi, qword ptr [rsp+40]; call xpe_memcpy
3:  mov rax, qword ptr [rsp+48]; mov rdx, qword ptr [rsp+56]; jmp .Lxdrh_ret

.Lxdrh_recv:
    mov rax, qword ptr [rsp+24]; mov qword ptr [r12+40], rax # poll_timeout_ms
    mov rdi, rbx; lea rsi, [rbx+10360]; mov edx, 16384; call xtls_recv_record
    cmp rax, -2; je .Lxdrh_timeout
    test rax, rax; js .Lxdrh_err
    cmp rdx, 0x15; je .Lxdrh_err
    cmp rdx, 0x16; jne .Lxdrh_bad
    mov rdi, rbx; lea rsi, [rbx+10360]; mov rdx, rax; call xdtls_reasm_feed
    cmp rax, 1; jne 5f
    inc qword ptr [rsp+80]
    cmp qword ptr [rsp+80], 128; jae .Lxdrh_err
    jmp .Lxdrh_check
5:  cmp rax, 2; jne .Lxdrh_bad
    inc qword ptr [rsp+40]
    cmp qword ptr [rsp+40], 64; jae .Lxdrh_err
    mov rdi, rbx; call xdtls_retransmit_flight
    test rax, rax; js .Lxdrh_err
    jmp .Lxdrh_check

.Lxdrh_timeout:
    inc qword ptr [rsp+32]
    cmp qword ptr [rsp+32], 5; jae .Lxdrh_err
    mov rax, qword ptr [rsp+24]; shl rax, 1
    cmp rax, 4000; jbe 4f; mov eax, 4000
4:  mov qword ptr [rsp+24], rax
    mov rdi, rbx; call xdtls_retransmit_flight
    test rax, rax; js .Lxdrh_err
    jmp .Lxdrh_check

.Lxdrh_bad:
    inc qword ptr [rsp+40]
    cmp qword ptr [rsp+40], 64; jb .Lxdrh_check

.Lxdrh_err:
    mov rax, -1; xor edx, edx
.Lxdrh_ret:
    add rsp, 112; pop r12; pop rbx; pop rbp; ret

# xtls_recv_ccs(rdi=conn) -> rax=0|-1
xtls_recv_ccs:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 112
    mov rbx, rdi
    cmp qword ptr [rbx+24], 0; jne .Lxrccs_dtls
    mov rdi, rbx; lea rsi, [rsp+32]; mov edx, 64; call xtls_recv_record
    cmp rax, 1; jl .Lxrccs_err
    cmp rdx, 0x14; jne .Lxrccs_err
    xor eax, eax; jmp .Lxrccs_ret
.Lxrccs_dtls:
    call xdtls_ensure_state
    mov r12, rax
    test r12, r12; jz .Lxrccs_err
    cmp qword ptr [r12+16], 0; je 1f
    mov qword ptr [r12+16], 0
    mov qword ptr [r12+24], 0
1:  mov qword ptr [rsp+0],  250     # cur_timeout_ms
    mov qword ptr [rsp+8],  0       # retry_cnt
    mov qword ptr [rsp+16], 0       # bad_cnt
.Lxrccs_lp:
    mov rax, qword ptr [rsp+0]; mov qword ptr [r12+40], rax
    mov rdi, rbx; lea rsi, [rbx+10360]; mov edx, 16384; call xtls_recv_record
    cmp rax, -2; je .Lxrccs_timeout
    test rax, rax; js .Lxrccs_err
    cmp rdx, 0x15; je .Lxrccs_err
    cmp rdx, 0x14; jne 2f
    cmp rax, 1; jl .Lxrccs_bad
    mov qword ptr [r12+24], 1       # flight_rx_started = 1
    xor eax, eax; jmp .Lxrccs_ret
2:  cmp rdx, 0x16; jne .Lxrccs_bad
    mov rdi, rbx; lea rsi, [rbx+10360]; mov rdx, rax; call xdtls_reasm_feed
    cmp rax, 2; jne .Lxrccs_bad
    inc qword ptr [rsp+16]
    cmp qword ptr [rsp+16], 64; jae .Lxrccs_err
    mov rdi, rbx; call xdtls_retransmit_flight
    test rax, rax; js .Lxrccs_err
    jmp .Lxrccs_lp
.Lxrccs_timeout:
    inc qword ptr [rsp+8]
    cmp qword ptr [rsp+8], 5; jae .Lxrccs_err
    mov rax, qword ptr [rsp+0]; shl rax, 1
    cmp rax, 4000; jbe 3f; mov eax, 4000
3:  mov qword ptr [rsp+0], rax
    mov rdi, rbx; call xdtls_retransmit_flight
    test rax, rax; js .Lxrccs_err
    jmp .Lxrccs_lp
.Lxrccs_bad:
    inc qword ptr [rsp+16]
    cmp qword ptr [rsp+16], 64; jb .Lxrccs_lp
.Lxrccs_err:
    mov rax, -1
.Lxrccs_ret:
    add rsp, 112; pop r12; pop rbx; pop rbp; ret

# xtls_recv_hs(rdi=conn, rsi=body_out, rdx=max_len, rcx=add_tr) -> rax=blen|-1, rdx=hs_type
xtls_recv_hs:
    cmp qword ptr [rdi+24], 0; jne xdtls_recv_hs
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 64
    mov rbx, rdi
    mov qword ptr [rsp+0],  rsi     # body_out
    mov qword ptr [rsp+8],  rdx     # max_len
    mov qword ptr [rsp+16], rcx     # add_tr
    mov eax, 4; mov ecx, 12; cmp qword ptr [rbx+24], 0; cmovne eax, ecx
    mov qword ptr [rsp+24], rax     # hdr_sz

.Lxrhs_fill:
    mov r8, qword ptr [rbx+10344]   # rx_len
    mov r9, qword ptr [rbx+10352]   # rx_pos
    mov r10, r8; sub r10, r9        # avail
    cmp r10, qword ptr [rsp+24]; jae .Lxrhs_hdr
    test r10, r10; jz 1f
    lea rdi, [rbx+10360]; lea rsi, [rbx+10360+r9]; mov rdx, r10; push r10; call xpe_memcpy; pop r10
1:  mov qword ptr [rbx+10352], 0; mov qword ptr [rbx+10344], r10
2:  mov rdi, rbx; mov r10, qword ptr [rbx+10344]
    lea rsi, [rbx+10360+r10]; mov edx, 16384; sub rdx, r10
    call xtls_recv_record
    test rax, rax; js .Lxrhs_err
    cmp rdx, 0x14; je 2b
    cmp rdx, 0x16; jne .Lxrhs_err
    add qword ptr [rbx+10344], rax; jmp .Lxrhs_fill

.Lxrhs_hdr:
    lea r12, [rbx+10360+r9]
    movzx eax, byte ptr [r12+0]; mov qword ptr [rsp+32], rax # hs_type
    movzx eax, byte ptr [r12+1]; shl eax, 16
    movzx ecx, byte ptr [r12+2]; shl ecx, 8; or eax, ecx
    movzx ecx, byte ptr [r12+3]; or eax, ecx                 # blen
    mov qword ptr [rsp+40], rax
    mov rcx, qword ptr [rsp+24]; add rcx, rax                # total_msg_len
    mov qword ptr [rsp+48], rcx
    cmp r10, rcx; jae .Lxrhs_ready
    test r9, r9; jz 3f
    lea rdi, [rbx+10360]; mov rsi, r12; mov rdx, r10; push r10; call xpe_memcpy; pop r10
    mov qword ptr [rbx+10352], 0; mov qword ptr [rbx+10344], r10
3:  mov rdi, rbx; mov r10, qword ptr [rbx+10344]
    lea rsi, [rbx+10360+r10]; mov edx, 16384; sub rdx, r10
    call xtls_recv_record
    test rax, rax; js .Lxrhs_err
    cmp rdx, 0x16; jne .Lxrhs_err
    add qword ptr [rbx+10344], rax; jmp .Lxrhs_fill

.Lxrhs_ready:
    mov rax, qword ptr [rsp+40]; cmp rax, qword ptr [rsp+8]; ja .Lxrhs_err
    add r9, qword ptr [rsp+48]
    mov qword ptr [rbx+10352], r9
    cmp r9, r8; jb 4f
    mov qword ptr [rbx+10344], 0; mov qword ptr [rbx+10352], 0
4:  cmp qword ptr [rsp+16], 0; je 5f
    mov rdi, rbx; mov rsi, r12; mov rdx, qword ptr [rsp+48]; call xtls_tr_append
5:  mov rdi, qword ptr [rsp+0]; mov rsi, r12; add rsi, qword ptr [rsp+24]
    mov rdx, qword ptr [rsp+40]; call xpe_memcpy
    mov rax, qword ptr [rsp+40]; mov rdx, qword ptr [rsp+32]; jmp 9f
.Lxrhs_err:
    mov rax, -1; xor edx, edx
9:  add rsp, 64; pop r12; pop rbx; pop rbp; ret

xtls_send_ccs:
    push rbp; mov rbp, rsp
    push rbx
    sub rsp, 24
    mov rbx, rdi
    mov byte ptr [rsp], 1
    cmp qword ptr [rbx+24], 0; je 1f
    mov rdi, rbx; mov esi, 0x14; mov rdx, qword ptr [rbx+80]
    mov rcx, qword ptr [rbx+96]; and ecx, 1
    mov r8, rsp; mov r9d, 1
    call xdtls_flight_add
1:  mov rdi, rbx; mov esi, 0x14; mov rdx, rsp; mov ecx, 1; call xtls_send_record
    add rsp, 24; pop rbx; pop rbp; ret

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
.Lxch_ciphers:   .byte 0x13,0x01, 0x13,0x03, 0xC0,0x2B, 0xC0,0x2F, 0x00,0x2F, 0x00,0x05
.Lx_x25519_g9:   .byte 9,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0
.Lxext_groups:   .byte 0x00,0x0A, 0x00,0x06, 0x00,0x04, 0x00,0x1D, 0x00,0x17
.Lxext_sigalgs:  .byte 0x00,0x0D, 0x00,0x0A, 0x00,0x08, 0x08,0x07, 0x04,0x03, 0x08,0x04, 0x04,0x01
.Lxext_ecpf:     .byte 0x00,0x0B, 0x00,0x02, 0x01,0x00
.p2align 4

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
    add rsp, 32; pop r12; pop rbx; pop rbp; ret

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
    lea rdi, [rbx+2152]; mov rsi, qword ptr [rbx+2144]; lea rdx, [rsp+128]; call xpe_sha256_raw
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
    lea rdi, [rbx+2152]; mov rsi, qword ptr [rbx+2144]; lea rdx, [rsp+32]; call xpe_sha256_raw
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
    lea rdi, [rbx+2152]; mov rsi, qword ptr [rbx+2144]; lea rdx, [rsp+128]; call xpe_sha256_raw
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
9:  add rsp, 224; pop r12; pop rbx; pop rbp; ret

# xtls_legacy_fin_data(rdi=conn, rsi=is_srv, rdx=out36) -> rax=fin_len(12|36)
xtls_legacy_fin_data:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 64
    mov rbx, rdi; mov qword ptr [rsp+48], rsi; mov r12, rdx
    mov rax, qword ptr [rbx+48]
    cmp eax, 0x0303; je 1f; cmp eax, 0xFEFD; je 1f
    lea rdi, [rbx+2152]; mov rsi, qword ptr [rbx+2144]; mov rdx, rsp; call xpe_md5_raw
    lea rdi, [rbx+2152]; mov rsi, qword ptr [rbx+2144]; lea rdx, [rsp+16]; call xpe_sha1_raw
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
1:  lea rdi, [rbx+2152]; mov rsi, qword ptr [rbx+2144]; mov rdx, rsp; call xpe_sha256_raw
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
# 5. Client Handshake (ALL 9 VERSIONS!)
# ============================================================================
# xtls_handshake_client(rdi=conn, rsi=host_cstr) -> rax=0|-1
xtls_handshake_client:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 352
    # [rsp+0..31]: cli_priv, [rsp+32..63]: cli_pub, [rsp+64..95]: peer_pub
    # [rsp+96..127]: shared/c_ap, [rsp+128..159]: s_ap/sid, [rsp+160..191]: cookie
    # [rsp+192]: cookie_len, [rsp+200]: msg_buf, [rsp+208]: pos/tmp, [rsp+216]: neg_ver
    # [rsp+224]: has_ks, [rsp+232]: sh_len, [rsp+240]: pre_tr_len, [rsp+248]: fin_len
    mov rbx, rdi
    cmp qword ptr [rbx+40], 0x0002; jne 1f
    call xtls_hs_ssl2_client; jmp .Lxhc_ret
1:  lea rdi, [rbx+160]; mov esi, 32; call xpe_getrandom
    lea rdi, [rsp+128]; mov esi, 32; call xpe_getrandom
    mov rdi, rsp; mov esi, 32; call xpe_getrandom
    lea rdi, [rsp+32]; mov rsi, rsp; lea rdx, [rip+.Lx_x25519_g9]; call xpe_x25519_raw
    mov qword ptr [rsp+192], 0
    mov edi, 4096; call r13; mov r12, rax; mov qword ptr [rsp+200], rax

.Lxhc_send_ch:
    mov qword ptr [rbx+2144], 0
    mov rax, qword ptr [rbx+40]
    cmp qword ptr [rbx+24], 0; jne 10f
    mov ecx, 0x0303; cmp eax, 0x0304; cmove eax, ecx; jmp 11f
10: mov ecx, 0xFEFD; cmp eax, 0xFEFC; cmove eax, ecx
11: mov qword ptr [rbx+48], rax
    xchg al, ah; mov word ptr [r12+0], ax; xchg al, ah
    lea rdi, [r12+2]; lea rsi, [rbx+160]; mov edx, 32; call xpe_memcpy
    mov ecx, 34
    cmp qword ptr [rbx+24], 0; jne 12f
    mov byte ptr [r12+rcx], 32; inc rcx
    push rcx; lea rdi, [r12+rcx]; lea rsi, [rsp+8+128]; mov edx, 32; call xpe_memcpy; pop rcx
    add rcx, 32; jmp 13f
12: mov byte ptr [r12+rcx], 0; inc rcx
    mov rax, qword ptr [rsp+192]; mov byte ptr [r12+rcx], al; inc rcx
    test rax, rax; jz 13f
    push rcx; push rax; lea rdi, [r12+rcx]; lea rsi, [rsp+16+160]; mov rdx, rax; call xpe_memcpy
    pop rax; pop rcx; add rcx, rax
13: mov byte ptr [r12+rcx], 0; inc rcx; mov byte ptr [r12+rcx], 12; inc rcx
    push rcx; lea rdi, [r12+rcx]; lea rsi, [rip+.Lxch_ciphers]; mov edx, 12; call xpe_memcpy; pop rcx
    add rcx, 12
    mov byte ptr [r12+rcx], 1; inc rcx; mov byte ptr [r12+rcx], 0; inc rcx
    cmp qword ptr [rbx+40], 0x0300; je .Lxhc_ch_go
    mov qword ptr [rsp+208], rcx; add rcx, 2
    push rcx                                        # ext_start on stack
    push rcx; lea rdi, [r12+rcx]; lea rsi, [rip+.Lxext_groups]; mov edx, 10; call xpe_memcpy; pop rcx; add rcx, 10
    push rcx; lea rdi, [r12+rcx]; lea rsi, [rip+.Lxext_sigalgs]; mov edx, 14; call xpe_memcpy; pop rcx; add rcx, 14
    push rcx; lea rdi, [r12+rcx]; lea rsi, [rip+.Lxext_ecpf]; mov edx, 6; call xpe_memcpy; pop rcx; add rcx, 6
    mov rax, qword ptr [rbx+40]
    cmp eax, 0x0304; je 14f; cmp eax, 0xFEFC; jne 16f
14: mov byte ptr [r12+rcx], 0; mov byte ptr [r12+rcx+1], 0x2B; add rcx, 2
    mov rdx, qword ptr [rbx+32]
    cmp rdx, rax; je 141f
    mov byte ptr [r12+rcx], 0; mov byte ptr [r12+rcx+1], 5; mov byte ptr [r12+rcx+2], 4
    xchg al, ah; mov word ptr [r12+rcx+3], ax; xchg al, ah
    xchg dl, dh; mov word ptr [r12+rcx+5], dx; xchg dl, dh; add rcx, 7; jmp 15f
141: mov byte ptr [r12+rcx], 0; mov byte ptr [r12+rcx+1], 3; mov byte ptr [r12+rcx+2], 2
    xchg al, ah; mov word ptr [r12+rcx+3], ax; xchg al, ah; add rcx, 5
15: mov byte ptr [r12+rcx], 0; mov byte ptr [r12+rcx+1], 0x33
    mov byte ptr [r12+rcx+2], 0; mov byte ptr [r12+rcx+3], 0x26
    mov byte ptr [r12+rcx+4], 0; mov byte ptr [r12+rcx+5], 0x24
    mov byte ptr [r12+rcx+6], 0; mov byte ptr [r12+rcx+7], 0x1D
    mov byte ptr [r12+rcx+8], 0; mov byte ptr [r12+rcx+9], 0x20; add rcx, 10
    push rcx; lea rdi, [r12+rcx]; lea rsi, [rsp+16+32]; mov edx, 32; call xpe_memcpy; pop rcx; add rcx, 32
16: pop rax                                         # ext_start
    mov rdx, rcx; sub rdx, rax
    mov r8, qword ptr [rsp+208]
    xchg dl, dh; mov word ptr [r12+r8], dx; xchg dl, dh

.Lxhc_ch_go:
    mov rdi, rbx; mov esi, 1; mov rdx, r12; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhc_err

.Lxhc_wait_sh:
    mov rdi, rbx; mov rsi, r12; mov edx, 4096; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhc_err
    cmp rdx, 3; jne .Lxhc_got_sh                    # HelloVerifyRequest!
    cmp rax, 3; jb .Lxhc_err
    cmp qword ptr [rbx+104], 4; jae .Lxhc_err       # cap HVR retries
    movzx ecx, byte ptr [r12+2]; cmp ecx, 32; ja .Lxhc_err
    lea r8, [rcx+3]; cmp r8, rax; ja .Lxhc_err
    mov qword ptr [rsp+192], rcx
    lea rdi, [rsp+160]; lea rsi, [r12+3]; mov rdx, rcx; call xpe_memcpy
    jmp .Lxhc_send_ch

.Lxhc_got_sh:
    cmp rdx, 2; jne .Lxhc_err
    cmp rax, 38; jb .Lxhc_err
    mov qword ptr [rsp+232], rax                    # sh_len
    movzx eax, byte ptr [r12+0]; shl eax, 8; movzx ecx, byte ptr [r12+1]; or eax, ecx
    mov qword ptr [rsp+216], rax                    # neg_ver
    lea rdi, [rbx+192]; lea rsi, [r12+2]; mov edx, 32; call xpe_memcpy
    movzx r8d, byte ptr [r12+34]; add r8, 35
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    mov qword ptr [rbx+56], rax                     # cipher
    add r8, 3; mov qword ptr [rsp+224], 0           # has_ks = 0
    lea rax, [r8+2]; cmp rax, qword ptr [rsp+232]; ja .Lxhc_sh_done
    add r8, 2
.Lxhc_ext_lp:
    lea rax, [r8+4]; cmp rax, qword ptr [rsp+232]; ja .Lxhc_sh_done
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    movzx edx, byte ptr [r12+r8+2]; shl edx, 8; movzx ecx, byte ptr [r12+r8+3]; or edx, ecx
    add r8, 4
    lea r9, [r8+rdx]; cmp r9, qword ptr [rsp+232]; ja .Lxhc_sh_done
    cmp eax, 0x002B; jne 20f
    cmp edx, 2; jb 21f
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    mov qword ptr [rsp+216], rax; jmp 21f
20: cmp eax, 0x0033; jne 21f
    cmp edx, 36; jb 21f
    push r8; push rdx
    lea rdi, [rsp+16+64]; lea rsi, [r12+r8+4]; mov edx, 32; call xpe_memcpy
    pop rdx; pop r8
    mov qword ptr [rsp+224], 1
21: add r8, rdx; jmp .Lxhc_ext_lp

.Lxhc_sh_done:
    mov rdi, qword ptr [rbx+32]; mov rsi, qword ptr [rbx+40]; mov rdx, qword ptr [rsp+216]
    call xtls_ver_allowed; test rax, rax; jz .Lxhc_err
    mov rax, qword ptr [rsp+216]; mov qword ptr [rbx+48], rax
    cmp eax, 0x0304; je .Lxhc_tls13
    cmp eax, 0xFEFC; je .Lxhc_tls13
    jmp .Lxhc_legacy

.Lxhc_tls13:
    cmp qword ptr [rsp+224], 0; je .Lxhc_err
    lea rdi, [rsp+96]; mov rsi, rsp; lea rdx, [rsp+64]; call xpe_x25519_raw
    mov rdi, rbx; lea rsi, [rsp+96]; call xtls13_hs_schedule
    mov qword ptr [rbx+96], 3
    cmp qword ptr [rbx+24], 0; je 30f
    mov qword ptr [rbx+80], 2; mov qword ptr [rbx+88], 2
30: mov rax, qword ptr [rbx+2144]; mov qword ptr [rsp+240], rax
    mov rdi, rbx; mov rsi, r12; mov edx, 4096; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhc_err
    cmp rdx, 20; jne 30b
    cmp rax, 32; jne .Lxhc_err
    mov rax, qword ptr [rbx+2144]; mov qword ptr [rsp+248], rax
    mov rax, qword ptr [rsp+240]; mov qword ptr [rbx+2144], rax
    mov rdi, rbx; lea rsi, [rbx+1008]; lea rdx, [rsp+96]; call xtls13_finished_mac
    mov rax, qword ptr [rsp+248]; mov qword ptr [rbx+2144], rax
    mov rdi, r12; lea rsi, [rsp+96]; mov edx, 32; call xpe_ct_memcmp; test eax, eax; jnz .Lxhc_err
    mov rdi, rbx; lea rsi, [rsp+96]; lea rdx, [rsp+128]; call xtls13_app_schedule
    cmp qword ptr [rbx+24], 0; jne 31f
    mov qword ptr [rbx+96], 0; mov rdi, rbx; call xtls_send_ccs; mov qword ptr [rbx+96], 3
31: mov rdi, rbx; lea rsi, [rbx+928]; lea rdx, [rsp+160]; call xtls13_finished_mac
    mov rdi, rbx; mov esi, 20; lea rdx, [rsp+160]; mov ecx, 32; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhc_err
    mov rdi, rbx; lea rsi, [rsp+96]; lea rdx, [rsp+128]; call xtls13_set_keys
    cmp qword ptr [rbx+24], 0; je 32f
    mov qword ptr [rbx+80], 3; mov qword ptr [rbx+88], 3
32: mov rdi, rbx; call xdtls_handshake_done
    xor eax, eax; jmp .Lxhc_ret

.Lxhc_legacy:
    mov qword ptr [rsp+224], 0
.Lxhc_leg_rx:
    mov rdi, rbx; mov rsi, r12; mov edx, 4096; mov ecx, 1; call xtls_recv_hs
    test rax, rax; js .Lxhc_err
    cmp rdx, 14; je .Lxhc_leg_cke
    cmp rdx, 12; jne .Lxhc_leg_rx
    cmp rax, 36; jb .Lxhc_leg_rx
    cmp byte ptr [r12+0], 3; jne .Lxhc_leg_rx
    cmp byte ptr [r12+1], 0; jne .Lxhc_leg_rx
    cmp byte ptr [r12+2], 0x1D; jne .Lxhc_leg_rx
    cmp byte ptr [r12+3], 32; jne .Lxhc_leg_rx
    lea rdi, [rsp+64]; lea rsi, [r12+4]; mov edx, 32; call xpe_memcpy
    mov qword ptr [rsp+224], 1; jmp .Lxhc_leg_rx

.Lxhc_leg_cke:
    cmp qword ptr [rsp+224], 0; je .Lxhc_err
    mov byte ptr [r12+0], 32
    lea rdi, [r12+1]; lea rsi, [rsp+32]; mov edx, 32; call xpe_memcpy
    mov rdi, rbx; mov esi, 16; mov rdx, r12; mov ecx, 33; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhc_err
    lea rdi, [rsp+96]; mov rsi, rsp; lea rdx, [rsp+64]; call xpe_x25519_raw
    mov rdi, rbx; lea rsi, [rsp+96]; mov edx, 32; call xtls_legacy_derive
    mov rdi, rbx; call xtls_send_ccs; test rax, rax; js .Lxhc_err
    or qword ptr [rbx+96], 1; mov qword ptr [rbx+64], 0
    cmp qword ptr [rbx+24], 0; je 40f
    mov qword ptr [rbx+80], 1
40: mov rdi, rbx; xor esi, esi; lea rdx, [rsp+96]; call xtls_legacy_fin_data
    mov rdi, rbx; mov esi, 20; lea rdx, [rsp+96]; mov rcx, rax; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhc_err
    mov rdi, rbx; call xtls_recv_ccs
    test rax, rax; js .Lxhc_err
    or qword ptr [rbx+96], 2; mov qword ptr [rbx+72], 0
    cmp qword ptr [rbx+24], 0; je 41f
    mov qword ptr [rbx+88], 1
41: mov rdi, rbx; mov esi, 1; lea rdx, [rsp+96]; call xtls_legacy_fin_data
    mov qword ptr [rsp+248], rax
    mov rdi, rbx; mov rsi, r12; mov edx, 128; mov ecx, 1; call xtls_recv_hs
    cmp rax, qword ptr [rsp+248]; jne .Lxhc_err; cmp rdx, 20; jne .Lxhc_err
    mov rdi, r12; lea rsi, [rsp+96]; mov rdx, qword ptr [rsp+248]; call xpe_ct_memcmp
    test eax, eax; jnz .Lxhc_err
    mov rdi, rbx; call xdtls_handshake_done
    xor eax, eax; jmp .Lxhc_ret

.Lxhc_err:
    mov rax, -1
.Lxhc_ret:
    add rsp, 352; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 6. Server Handshake (ALL 9 VERSIONS!)
# ============================================================================
xtls_handshake_server:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 448
    # [rsp+0..31]: srv_priv, [rsp+32..63]: srv_pub, [rsp+64..95]: cli_pub
    # [rsp+96..127]: shared/c_ap, [rsp+128..159]: s_ap/cli_sid, [rsp+160..175]: cookie16
    # [rsp+176]: cli_sid_len, [rsp+184]: has_ks, [rsp+192]: best_ver, [rsp+200]: best_rank
    # [rsp+208]: ch_len, [rsp+216]: leg_ver, [rsp+224..367]: cv_msg/ske_msg/hdr_peek
    mov rbx, rdi
    mov edi, 4096; call r13; mov r12, rax
    lea rdi, [rbx+192]; mov esi, 32; call xpe_getrandom
    mov rdi, rsp; mov esi, 32; call xpe_getrandom
    lea rdi, [rsp+32]; mov rsi, rsp; lea rdx, [rip+.Lx_x25519_g9]; call xpe_x25519_raw
    lea rdi, [rsp+160]; mov esi, 16; call xpe_getrandom

    cmp qword ptr [rbx+24], 0; jne .Lxhs_read_ch
    mov rdi, rbx; lea rsi, [rsp+224]; mov edx, 2; call xtls_io_read_exact
    cmp rax, 2; jne .Lxhs_err
    test byte ptr [rsp+224], 0x80; jz .Lxhs_tcp_tls
    # SSL 2.0 detected: enforce opt-in security boundary!
    mov rdi, qword ptr [rbx+32]; mov rsi, qword ptr [rbx+40]; mov edx, 0x0002
    call xtls_ver_allowed; test rax, rax; jz .Lxhs_err
    mov qword ptr [rbx+48], 0x0002
    movzx eax, byte ptr [rsp+224]; and eax, 0x7F; shl eax, 8
    movzx ecx, byte ptr [rsp+225]; or eax, ecx
    cmp eax, 4096; ja .Lxhs_err
    mov qword ptr [rsp+208], rax
    mov rdi, rbx; mov rsi, r12; mov rdx, rax; call xtls_io_read_exact
    cmp rax, qword ptr [rsp+208]; jne .Lxhs_err
    mov rdi, rbx; mov rsi, r12; mov rdx, rax; call xtls_hs_ssl2_server; jmp .Lxhs_ret

.Lxhs_tcp_tls:
    mov rdi, rbx; lea rsi, [rsp+226]; mov edx, 3; call xtls_io_read_exact
    cmp rax, 3; jne .Lxhs_err
    cmp byte ptr [rsp+224], 0x16; jne .Lxhs_err
    movzx eax, byte ptr [rsp+227]; shl eax, 8; movzx ecx, byte ptr [rsp+228]; or eax, ecx
    cmp eax, 4096; ja .Lxhs_err
    mov qword ptr [rsp+208], rax
    mov rdi, rbx; lea rsi, [rbx+10360]; mov rdx, rax; call xtls_io_read_exact
    cmp rax, qword ptr [rsp+208]; jne .Lxhs_err
    mov qword ptr [rbx+10344], rax; mov qword ptr [rbx+10352], 0

.Lxhs_read_ch:
    mov qword ptr [rbx+2144], 0
    mov rdi, rbx; mov rsi, r12; mov edx, 4096; mov ecx, 1; call xtls_recv_hs
    cmp rax, 38; jl .Lxhs_err; cmp rdx, 1; jne .Lxhs_err
    mov qword ptr [rsp+208], rax
    movzx eax, byte ptr [r12+0]; shl eax, 8; movzx ecx, byte ptr [r12+1]; or eax, ecx
    mov qword ptr [rsp+216], rax                    # leg_ver
    lea rdi, [rbx+160]; lea rsi, [r12+2]; mov edx, 32; call xpe_memcpy
    movzx ecx, byte ptr [r12+34]; cmp ecx, 32; ja .Lxhs_err
    mov qword ptr [rsp+176], rcx
    test ecx, ecx; jz 1f
    push rcx; lea rdi, [rsp+8+128]; lea rsi, [r12+35]; mov rdx, rcx; call xpe_memcpy; pop rcx
1:  lea r8, [rcx + 35]
    cmp qword ptr [rbx+24], 0; je 2f
    movzx ecx, byte ptr [r12+r8]; inc r8
    test ecx, ecx; jnz 15f
    mov rax, qword ptr [rsp+216]; mov qword ptr [rbx+48], rax
    xchg al, ah; mov word ptr [rsp+224], ax; xchg al, ah; mov byte ptr [rsp+226], 16
    lea rdi, [rsp+227]; lea rsi, [rsp+160]; mov edx, 16; call xpe_memcpy
    mov rdi, rbx; mov esi, 3; lea rdx, [rsp+224]; mov ecx, 19; xor r8d, r8d; call xtls_send_hs
    test rax, rax; js .Lxhs_err; jmp .Lxhs_read_ch
15: add r8, rcx

2:  lea rax, [r8+2]; cmp rax, qword ptr [rsp+208]; ja .Lxhs_err
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    add r8, 2; add r8, rax
    mov qword ptr [rsp+184], 0; mov qword ptr [rsp+192], 0; mov qword ptr [rsp+200], 0
    push r8
    mov rdi, qword ptr [rbx+32]; mov rsi, qword ptr [rbx+40]; mov rdx, qword ptr [rsp+8+216]
    call xtls_ver_allowed; test rax, rax; jz 21f
    mov rax, qword ptr [rsp+8+216]; mov qword ptr [rsp+8+192], rax
    mov rdi, rax; call xtls_ver_rank; mov qword ptr [rsp+8+200], rax
21: pop r8
    cmp r8, qword ptr [rsp+208]; jae .Lxhs_ch_done
    movzx eax, byte ptr [r12+r8]; inc r8; add r8, rax
    lea rax, [r8+2]; cmp rax, qword ptr [rsp+208]; ja .Lxhs_ch_done
    add r8, 2

.Lxhs_ext_lp:
    lea rax, [r8+4]; cmp rax, qword ptr [rsp+208]; ja .Lxhs_ch_done
    movzx eax, byte ptr [r12+r8]; shl eax, 8; movzx ecx, byte ptr [r12+r8+1]; or eax, ecx
    movzx edx, byte ptr [r12+r8+2]; shl edx, 8; movzx ecx, byte ptr [r12+r8+3]; or edx, ecx
    add r8, 4
    lea r9, [r8+rdx]; cmp r9, qword ptr [rsp+208]; ja .Lxhs_ch_done
    cmp eax, 0x002B; jne 25f
    test edx, edx; jz 28f
    mov r9d, 1
22: lea rax, [r9+2]; cmp rax, rdx; ja 28f
    lea r11, [r12+r8]; movzx eax, byte ptr [r11+r9]; shl eax, 8
    movzx ecx, byte ptr [r11+r9+1]; or eax, ecx
    push r8; push rdx; push r9; push rax
    mov rdi, qword ptr [rbx+32]; mov rsi, qword ptr [rbx+40]; mov rdx, rax
    call xtls_ver_allowed; test rax, rax; jz 23f
    mov rdi, qword ptr [rsp]; call xtls_ver_rank
    cmp rax, qword ptr [rsp+32+200]; jbe 23f
    mov qword ptr [rsp+32+200], rax
    mov rcx, qword ptr [rsp]; mov qword ptr [rsp+32+192], rcx
23: pop rax; pop r9; pop rdx; pop r8
    add r9, 2; jmp 22b
25: cmp eax, 0x0033; jne 28f
    cmp edx, 6; jb 28f
    mov r9d, 2
26: lea rax, [r9+4]; cmp rax, rdx; ja 28f
    lea r11, [r12+r8]; movzx eax, byte ptr [r11+r9]; shl eax, 8; movzx ecx, byte ptr [r11+r9+1]; or eax, ecx
    movzx r10d, byte ptr [r11+r9+2]; shl r10d, 8; movzx ecx, byte ptr [r11+r9+3]; or r10d, ecx
    add r9, 4
    cmp eax, 0x001D; jne 27f; cmp r10d, 32; jne 27f
    push r8; push rdx
    lea rdi, [rsp+16+64]; lea rsi, [r11+r9]; mov edx, 32; call xpe_memcpy
    pop rdx; pop r8
    mov qword ptr [rsp+184], 1; jmp 28f
27: add r9, r10; jmp 26b
28: add r8, rdx; jmp .Lxhs_ext_lp

.Lxhs_ch_done:
    mov rax, qword ptr [rsp+192]
    test rax, rax; jnz 29f
    mov qword ptr [rbx+48], 0x0303
    mov rdi, rbx; mov esi, 2; mov edx, 70; call xtls_send_alert; jmp .Lxhs_err
29: mov qword ptr [rbx+48], rax
    cmp eax, 0x0304; je .Lxhs_srv_tls13
    cmp eax, 0xFEFC; je .Lxhs_srv_tls13
    jmp .Lxhs_srv_legacy

.Lxhs_srv_tls13:
    cmp qword ptr [rsp+184], 0; je .Lxhs_err
    mov qword ptr [rbx+56], 0x1301
    mov eax, 0x0303; mov ecx, 0xFEFD; cmp qword ptr [rbx+24], 0; cmovne eax, ecx
    xchg al, ah; mov word ptr [r12+0], ax; xchg al, ah
    lea rdi, [r12+2]; lea rsi, [rbx+192]; mov edx, 32; call xpe_memcpy
    mov rcx, qword ptr [rsp+176]; mov byte ptr [r12+34], cl
    mov r8d, 35
    test rcx, rcx; jz 31f
    push rcx; lea rdi, [r12+35]; lea rsi, [rsp+8+128]; mov rdx, rcx; call xpe_memcpy; pop rcx
    add r8, rcx
31: mov byte ptr [r12+r8], 0x13; mov byte ptr [r12+r8+1], 0x01; mov byte ptr [r12+r8+2], 0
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
    push r8; lea rdi, [r12+r8]; lea rsi, [rsp+8+32]; mov edx, 32; call xpe_memcpy; pop r8
    add r8, 32
    mov rdi, rbx; mov esi, 2; mov rdx, r12; mov rcx, r8; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    cmp qword ptr [rbx+24], 0; jne 32f
    mov rdi, rbx; call xtls_send_ccs
32: lea rdi, [rsp+96]; mov rsi, rsp; lea rdx, [rsp+64]; call xpe_x25519_raw
    mov rdi, rbx; lea rsi, [rsp+96]; call xtls13_hs_schedule
    mov qword ptr [rbx+96], 3
    cmp qword ptr [rbx+24], 0; je 33f
    mov qword ptr [rbx+80], 2; mov qword ptr [rbx+88], 2
33: mov word ptr [r12], 0
    mov rdi, rbx; mov esi, 8; mov rdx, r12; mov ecx, 2; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    # Certificate (type 11)
    mov rcx, qword ptr [rbx+1104]; lea rax, [rcx+5]
    mov byte ptr [r12+0], 0
    mov edx, eax; shr edx, 16; mov byte ptr [r12+1], dl; xchg al, ah; mov word ptr [r12+2], ax; xchg al, ah
    mov edx, ecx; shr edx, 16; mov byte ptr [r12+4], dl; xchg cl, ch; mov word ptr [r12+5], cx; xchg cl, ch
    push rcx; lea rdi, [r12+7]; lea rsi, [rbx+1112]; mov rdx, rcx; call xpe_memcpy; pop rcx
    mov word ptr [r12+7+rcx], 0
    mov rdi, rbx; mov esi, 11; mov rdx, r12; add rcx, 9; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    # CertificateVerify (type 15)
    lea rdi, [rsp+224]; mov esi, 0x20; mov edx, 64; call xpe_memset
    lea rdi, [rsp+288]; lea rsi, [rip+.Lxstr_cv_srv]; mov edx, 34; call xpe_memcpy
    lea rdi, [rbx+2152]; mov rsi, qword ptr [rbx+2144]; lea rdx, [rsp+322]; call xpe_sha256_raw
    mov byte ptr [r12+0], 0x08; mov byte ptr [r12+1], 0x07; mov byte ptr [r12+2], 0; mov byte ptr [r12+3], 0x40
    lea rdi, [rbx+1040]; lea rsi, [rsp+224]; mov edx, 130; lea rcx, [r12+4]; call xpe_ed25519_sign_raw
    mov rdi, rbx; mov esi, 15; mov rdx, r12; mov ecx, 68; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    # Server Finished
    mov rdi, rbx; lea rsi, [rbx+1008]; mov rdx, r12; call xtls13_finished_mac
    mov rdi, rbx; mov esi, 20; mov rdx, r12; mov ecx, 32; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    mov rdi, rbx; lea rsi, [rsp+96]; lea rdx, [rsp+128]; call xtls13_app_schedule
    mov rdi, rbx; lea rsi, [rbx+928]; lea rdx, [rsp+224]; call xtls13_finished_mac
    mov rdi, rbx; mov rsi, r12; mov edx, 256; mov ecx, 1; call xtls_recv_hs
    cmp rax, 32; jne .Lxhs_err; cmp rdx, 20; jne .Lxhs_err
    mov rdi, r12; lea rsi, [rsp+224]; mov edx, 32; call xpe_ct_memcmp; test eax, eax; jnz .Lxhs_err
    mov rdi, rbx; lea rsi, [rsp+96]; lea rdx, [rsp+128]; call xtls13_set_keys
    cmp qword ptr [rbx+24], 0; je 34f
    mov qword ptr [rbx+80], 3; mov qword ptr [rbx+88], 3
34: mov rdi, rbx; call xdtls_handshake_done
    xor eax, eax; jmp .Lxhs_ret

.Lxhs_srv_legacy:
    mov rax, qword ptr [rsp+192]
    mov ecx, 0xC02B
    cmp eax, 0x0303; je 40f; cmp eax, 0xFEFD; je 40f
    mov ecx, 0x0005; cmp eax, 0x0300; je 40f
    mov ecx, 0x002F
40: mov qword ptr [rbx+56], rcx
    xchg al, ah; mov word ptr [r12+0], ax; xchg al, ah
    lea rdi, [r12+2]; lea rsi, [rbx+192]; mov edx, 32; call xpe_memcpy
    mov byte ptr [r12+34], 0
    mov rcx, qword ptr [rbx+56]; xchg cl, ch; mov word ptr [r12+35], cx; xchg cl, ch
    mov byte ptr [r12+37], 0
    mov ecx, 38
    cmp qword ptr [rsp+192], 0x0300; je 401f
    # RFC 5746 renegotiation_info ext (7B) for OpenSSL 4.x TLS 1.2 / DTLS 1.2 interop!
    mov byte ptr [r12+38], 0; mov byte ptr [r12+39], 5
    mov byte ptr [r12+40], 0xFF; mov byte ptr [r12+41], 1
    mov byte ptr [r12+42], 0; mov byte ptr [r12+43], 1; mov byte ptr [r12+44], 0
    mov ecx, 45
401: mov rdi, rbx; mov esi, 2; mov rdx, r12; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    # Certificate (type 11)
    mov rcx, qword ptr [rbx+1104]; lea rax, [rcx+3]
    mov edx, eax; shr edx, 16; mov byte ptr [r12+0], dl; xchg al, ah; mov word ptr [r12+1], ax; xchg al, ah
    mov edx, ecx; shr edx, 16; mov byte ptr [r12+3], dl; xchg cl, ch; mov word ptr [r12+4], cx; xchg cl, ch
    push rcx; lea rdi, [r12+6]; lea rsi, [rbx+1112]; mov rdx, rcx; call xpe_memcpy; pop rcx
    mov rdi, rbx; mov esi, 11; mov rdx, r12; add rcx, 6; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    # ServerKeyExchange (type 12)
    mov byte ptr [r12+0], 3; mov byte ptr [r12+1], 0; mov byte ptr [r12+2], 0x1D; mov byte ptr [r12+3], 32
    lea rdi, [r12+4]; lea rsi, [rsp+32]; mov edx, 32; call xpe_memcpy
    lea rdi, [rsp+224]; lea rsi, [rbx+160]; mov edx, 64; call xpe_memcpy
    lea rdi, [rsp+288]; mov rsi, r12; mov edx, 36; call xpe_memcpy
    mov byte ptr [r12+36], 0x08; mov byte ptr [r12+37], 0x07; mov byte ptr [r12+38], 0; mov byte ptr [r12+39], 64
    lea rdi, [rbx+1040]; lea rsi, [rsp+224]; mov edx, 100; lea rcx, [r12+40]; call xpe_ed25519_sign_raw
    mov rdi, rbx; mov esi, 12; mov rdx, r12; mov ecx, 104; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    # ServerHelloDone (type 14)
    mov rdi, rbx; mov esi, 14; mov rdx, r12; xor ecx, ecx; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    # Recv ClientKeyExchange (type 16)
    mov rdi, rbx; mov rsi, r12; mov edx, 512; mov ecx, 1; call xtls_recv_hs
    cmp rax, 33; jl .Lxhs_err; cmp rdx, 16; jne .Lxhs_err; cmp byte ptr [r12+0], 32; jne .Lxhs_err
    lea rdi, [rsp+96]; mov rsi, rsp; lea rdx, [r12+1]; call xpe_x25519_raw
    mov rdi, rbx; lea rsi, [rsp+96]; mov edx, 32; call xtls_legacy_derive
    # Recv client ChangeCipherSpec
    mov rdi, rbx; call xtls_recv_ccs
    test rax, rax; js .Lxhs_err
    or qword ptr [rbx+96], 2; mov qword ptr [rbx+72], 0
    cmp qword ptr [rbx+24], 0; je 41f
    mov qword ptr [rbx+88], 1
41: mov rdi, rbx; xor esi, esi; lea rdx, [rsp+96]; call xtls_legacy_fin_data
    mov qword ptr [rsp+208], rax
    mov rdi, rbx; mov rsi, r12; mov edx, 128; mov ecx, 1; call xtls_recv_hs
    cmp rax, qword ptr [rsp+208]; jne .Lxhs_err; cmp rdx, 20; jne .Lxhs_err
    mov rdi, r12; lea rsi, [rsp+96]; mov rdx, qword ptr [rsp+208]; call xpe_ct_memcmp
    test eax, eax; jnz .Lxhs_err
    # Send server CCS + Finished
    mov rdi, rbx; call xtls_send_ccs; test rax, rax; js .Lxhs_err
    or qword ptr [rbx+96], 1; mov qword ptr [rbx+64], 0
    cmp qword ptr [rbx+24], 0; je 42f
    mov qword ptr [rbx+80], 1
42: mov rdi, rbx; mov esi, 1; lea rdx, [rsp+96]; call xtls_legacy_fin_data
    mov rdi, rbx; mov esi, 20; lea rdx, [rsp+96]; mov rcx, rax; mov r8d, 1; call xtls_send_hs
    test rax, rax; js .Lxhs_err
    mov rdi, rbx; call xdtls_handshake_done
    xor eax, eax; jmp .Lxhs_ret

.Lxhs_err:
    mov rax, -1
.Lxhs_ret:
    add rsp, 448; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 7. Application Data Helpers (xtls_app_send, xtls_app_recv)
# ============================================================================
xtls_app_send:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 32
    mov rbx, rdi; mov qword ptr [rsp+0], rsi; mov qword ptr [rsp+8], rdx
    xor r12d, r12d
1:  cmp r12, qword ptr [rsp+8]; jae 2f
    mov rcx, qword ptr [rsp+8]; sub rcx, r12
    cmp rcx, 16384; jbe 11f; mov ecx, 16384
11: mov qword ptr [rsp+16], rcx
    mov rdi, rbx; mov esi, 0x17; mov rdx, qword ptr [rsp+0]; add rdx, r12
    call xtls_send_record; test rax, rax; js 8f
    add r12, qword ptr [rsp+16]; jmp 1b
2:  mov rax, r12; jmp 9f
8:  mov rax, -1
9:  add rsp, 32; pop r12; pop rbx; pop rbp; ret

xtls_app_recv:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 32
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
2:  mov rdi, rbx; lea rsi, [rbx+10360]; mov edx, 18432; call xtls_recv_record
    test rax, rax; js 8f
    cmp rdx, 0x16; jne 21f
    cmp qword ptr [rbx+24], 0; je 2b
    mov r8, qword ptr [rbx+152]; test r8, r8; jz 2b
    cmp qword ptr [r8+24], 0; jne 2b
    cmp qword ptr [r8+8], 0; je 2b
    cmp qword ptr [r8+48], 8; jae 2b
    mov rdi, rbx; lea rsi, [rbx+10360]; mov rdx, rax; call xdtls_reasm_feed
    cmp rax, 2; jne 2b
    mov r8, qword ptr [rbx+152]; inc qword ptr [r8+48]
    mov rdi, rbx; call xdtls_retransmit_flight
    jmp 2b
21: cmp rdx, 0x14; je 2b
    cmp rdx, 0x15; je 7f
    cmp rdx, 0x17; jne 8f
    test rax, rax; jz 2b
    cmp qword ptr [rbx+24], 0; je 22f
    mov r8, qword ptr [rbx+152]; test r8, r8; jz 22f
    mov qword ptr [r8+24], 1
22: mov qword ptr [rbx+10344], rax; mov qword ptr [rbx+10352], 0; jmp 1b
7:  xor eax, eax; jmp 9f
8:  mov rax, -1
9:  add rsp, 32; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 8. Dispatch Handlers for Ops 32..46 (tls.*)
# ============================================================================
.Lxpe_op_tls_connect:
    mov r8d, 0x0303; mov r9d, 0x0304; xor ebx, ebx; jmp .Lxpe_tls_conn_go
.Lxpe_op_tls_connect_ver:
    mov r8, qword ptr [r12+32]; mov r9, qword ptr [r12+48]; xor ebx, ebx; jmp .Lxpe_tls_conn_go
.Lxpe_op_dtls_connect:
    mov r8, qword ptr [r12+32]; mov r9, qword ptr [r12+48]
    test r8, r8; jnz 1f; mov r8d, 0xFEFD
1:  test r9, r9; jnz 2f; mov r9d, 0xFEFC
2:  mov ebx, 1

.Lxpe_tls_conn_go:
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
    mov rdx, qword ptr [rsp]; mov rdi, qword ptr [rdx+8]; call xtls_close_fd
.Lxpe_tc_fail:
    pop rdx; pop rdi; call xtls_free_obj; jmp .Lxpe_ret_neg1

.Lxpe_op_tls_listen:
    mov r8d, 0x0303; mov r9d, 0x0304; xor ebx, ebx; jmp .Lxpe_tls_lstn_go
.Lxpe_op_tls_listen_ver:
    mov r8, qword ptr [r12+64]; mov r9, qword ptr [r12+80]; xor ebx, ebx; jmp .Lxpe_tls_lstn_go
.Lxpe_op_dtls_listen:
    mov r8, qword ptr [r12+64]; mov r9, qword ptr [r12+80]
    test r8, r8; jnz 1f; mov r8d, 0xFEFD
1:  test r9, r9; jnz 2f; mov r9d, 0xFEFC
2:  mov ebx, 1

.Lxpe_tls_lstn_go:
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
    mov rax, qword ptr [rbx+32]; mov qword ptr [rdx+32], rax
    mov rax, qword ptr [rbx+40]; mov qword ptr [rdx+40], rax
    lea rdi, [rdx+1040]; lea rsi, [rbx+1040]; mov edx, 1096; call xpe_memcpy
    mov rdi, qword ptr [rsp]; call xtls_handshake_server
    test rax, rax; js .Lxpe_tc_fail
    pop rdx; pop rax; jmp .Lxpe_ret

.Lxpe_op_tls_wrap_fd:
    mov edi, 0x544C; call xtls_alloc_obj
    test rax, rax; js .Lxpe_ret_neg1
    push rax; push rdx
    mov rax, qword ptr [r12+0];  mov qword ptr [rdx+8], rax
    mov rbx, qword ptr [r12+16]; mov qword ptr [rdx+16], rbx
    mov r8,  qword ptr [r12+64]; test r8, r8; jnz 1f; mov r8d, 0x0303
1:  mov r9,  qword ptr [r12+80]; test r9, r9; jnz 2f; mov r9d, 0x0304
2:  mov qword ptr [rdx+32], r8; mov qword ptr [rdx+40], r9
    xor eax, eax; cmp r8, 0xFE00; setnb al; mov qword ptr [rdx+24], rax
    test rbx, rbx; jnz 3f
    mov rdi, rdx; mov rsi, qword ptr [r12+32]; call xtls_handshake_client; jmp 4f
3:  mov rdi, rdx; mov rsi, qword ptr [r12+32]; mov rdx, qword ptr [r12+48]; call xpe_tls_setup_cert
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
    mov rax, qword ptr [rbx+16]; and rax, qword ptr [rbx+24]; jnz 3f
2:  mov rdi, qword ptr [rbx+8]; call xtls_close_fd
3:  mov rdi, qword ptr [r12+0]; call xtls_free_obj
    xor eax, eax; jmp .Lxpe_ret
