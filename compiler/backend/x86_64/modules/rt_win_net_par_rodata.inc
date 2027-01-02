# compiler/backend/x86_64/modules/rt_win_net_par_rodata.inc — Runtime: WinSock2 net, parallel & rodata
# --- Windows x86_64 WinSock2 ("net") runtime helpers (MS x64 ABI -> ws2_32.dll IAT) ---
# __win_tcp_listen(rdi=port, rsi=ip_net) -> rax=fd or -1
.Lwin_tl_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    and rsp, -16
    sub rsp, 512                            # [rsp+64..512)=WSAData (448B >= 408B), [rsp+48..64)=sockaddr_in, [rsp+40]=one
    mov r12, rdi; mov r13, rsi
    mov ecx, 0x0202
    lea rdx, [rsp + 64]
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_wsa:
    mov ecx, 2; mov edx, 1; xor r8d, r8d    # AF_INET, SOCK_STREAM, 0
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_sck:
    mov rbx, rax
    cmp rbx, -1; je .Lwtl_fail
    mov dword ptr [rsp + 40], 1
    mov rcx, rbx; mov edx, 0xFFFF; mov r8d, 4 # SOL_SOCKET, SO_REUSEADDR
    lea r9, [rsp + 40]; mov dword ptr [rsp + 32], 4
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_opt:
    mov word ptr [rsp + 48], 2
    mov eax, r12d; xchg al, ah; mov word ptr [rsp + 50], ax
    mov dword ptr [rsp + 52], r13d
    mov qword ptr [rsp + 56], 0
    mov rcx, rbx; lea rdx, [rsp + 48]; mov r8d, 16
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_bnd:
    test eax, eax; jnz .Lwtl_cls
    mov rcx, rbx; mov edx, 128
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_lst:
    test eax, eax; jnz .Lwtl_cls
    mov rax, rbx; jmp .Lwtl_done
.Lwtl_cls:
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_cls:
.Lwtl_fail:
    mov rax, -1
.Lwtl_done:
    lea rsp, [rbp - 24]; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_tl_end:

.Lwin_ta_start:
    push rbp; mov rbp, rsp
    and rsp, -16; sub rsp, 32
    mov rcx, rdi; xor edx, edx; xor r8d, r8d
    .byte 0xFF, 0x15; .long 0
.Lwta_p_acc:
    mov rsp, rbp; pop rbp; ret
.Lwin_ta_end:

.Lwin_tc_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    and rsp, -16
    sub rsp, 512
    mov r12, rsi
    .byte 0xE8; .long 0
.Lwtc_p_p4:
    mov r13, rax
    mov ecx, 0x0202; lea rdx, [rsp + 64]
    .byte 0xFF, 0x15; .long 0
.Lwtc_p_wsa:
    mov ecx, 2; mov edx, 1; xor r8d, r8d
    .byte 0xFF, 0x15; .long 0
.Lwtc_p_sck:
    mov rbx, rax
    cmp rbx, -1; je .Lwtc_fail
    mov word ptr [rsp + 48], 2
    mov eax, r12d; xchg al, ah; mov word ptr [rsp + 50], ax
    mov dword ptr [rsp + 52], r13d
    mov qword ptr [rsp + 56], 0
    mov rcx, rbx; lea rdx, [rsp + 48]; mov r8d, 16
    .byte 0xFF, 0x15; .long 0
.Lwtc_p_con:
    test eax, eax; jnz .Lwtc_cls
    mov rax, rbx; jmp .Lwtc_done
.Lwtc_cls:
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwtc_p_cls:
.Lwtc_fail:
    mov rax, -1
.Lwtc_done:
    lea rsp, [rbp - 24]; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_tc_end:

.Lwin_sn_start:
    push rbp; mov rbp, rsp
    and rsp, -16; sub rsp, 32
    mov r8d, edx
    cmp edx, -1; jne 2f
    xor r8d, r8d
1:  cmp byte ptr [rsi + r8], 0; je 2f
    inc r8; jmp 1b
2:  mov rcx, rdi; mov rdx, rsi; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0
.Lwsn_p_snd:
    movsxd rax, eax
    mov rsp, rbp; pop rbp; ret
.Lwin_sn_end:

.Lwin_rv_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    and rsp, -16; sub rsp, 32
    mov r12, rdi                            # fd (SOCKET)
    mov r13, rsi                            # maxBytes
    test r13, r13; jg 10f
    xor r13d, r13d                          # maxBytes <= 0 -> empty string without recv (#735)
    jmp 1f
10: cmp r13, 65535; jbe 1f
    mov r13d, 65535
1:  .byte 0x48, 0x8D, 0x05; .long 0
.Lwrv_p_bss:
    mov r8, rax
    # Use the same size-based reservation as Linux and macOS. Even at
    # offset 0x3fff0 the last NUL fits in the 64 KiB tail.
    lea rdx, [r13 + 16]
    and rdx, -16
    lock xadd qword ptr [r8], rdx
    and edx, 0x3FFFF
    lea rbx, [r8 + rdx + 16]
    .byte 0x4C, 0x8D, 0x35; .long 0         # lea r14, [rip + IAT[WIN_IAT_RECV]]
.Lwrv_p_rcv:
    test r13, r13; jz 4f                    # maxBytes <= 0 -> skip recv (#735)
    mov r15d, 16                            # bounded WSAECONNRESET retries (UDP ICMP)
11: mov rcx, r12; mov rdx, rbx; mov r8d, r13d; xor r9d, r9d
    call qword ptr [r14]                    # ws2_32!recv(fd, buf, maxBytes, 0)
    movsxd rax, eax
    test rax, rax; jge 2f                   # >= 0: received bytes or clean EOF
    # SOCKET_ERROR (-1): GetLastError() reads the same TEB.LastErrorValue as WSAGetLastError (#228)
    call qword ptr [r14 + (WIN_IAT_GET_LAST_ERROR - WIN_IAT_RECV) * 8]
    cmp eax, 10040                          # WSAEMSGSIZE: UDP datagram truncated, buffer filled
    jne 3f
    mov eax, r13d
    jmp 2f
3:  cmp eax, 10054                          # WSAECONNRESET: retry on UDP ICMP port unreachable
    jne 4f
    dec r15d
    jnz 11b
4:  xor eax, eax
2:  mov byte ptr [rbx + rax], 0
    mov rax, rbx
    lea rsp, [rbp - 40]; pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_rv_end:

.Lwin_cl_start:
    push rbp; mov rbp, rsp
    and rsp, -16; sub rsp, 32
    mov rcx, rdi
    .byte 0xFF, 0x15; .long 0
.Lwcl_p_cls:
    movsxd rax, eax
    mov rsp, rbp; pop rbp; ret
.Lwin_cl_end:

.Lwin_ub_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    and rsp, -16
    sub rsp, 512
    mov r12, rdi; mov r13, rsi
    mov ecx, 0x0202; lea rdx, [rsp + 64]
    .byte 0xFF, 0x15; .long 0
.Lwub_p_wsa:
    mov ecx, 2; mov edx, 2; xor r8d, r8d    # AF_INET, SOCK_DGRAM, 0
    .byte 0xFF, 0x15; .long 0
.Lwub_p_sck:
    mov rbx, rax
    cmp rbx, -1; je .Lwub_fail
    mov dword ptr [rsp + 40], 1
    mov rcx, rbx; mov edx, 0xFFFF; mov r8d, 4
    lea r9, [rsp + 40]; mov dword ptr [rsp + 32], 4
    .byte 0xFF, 0x15; .long 0
.Lwub_p_opt:
    mov word ptr [rsp + 48], 2
    mov eax, r12d; xchg al, ah; mov word ptr [rsp + 50], ax
    mov dword ptr [rsp + 52], r13d
    mov qword ptr [rsp + 56], 0
    mov rcx, rbx; lea rdx, [rsp + 48]; mov r8d, 16
    .byte 0xFF, 0x15; .long 0
.Lwub_p_bnd:
    test eax, eax; jnz .Lwub_cls
    mov rax, rbx; jmp .Lwub_done
.Lwub_cls:
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwub_p_cls:
.Lwub_fail:
    mov rax, -1
.Lwub_done:
    lea rsp, [rbp - 24]; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_ub_end:

.Lwin_us_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    and rsp, -16
    sub rsp, 80
    mov rbx, rdi; mov r12, rdx; mov r13, rcx
    mov rdi, rsi
    .byte 0xE8; .long 0
.Lwus_p_p4:
    mov word ptr [rsp + 48], 2
    mov ecx, r12d; xchg cl, ch; mov word ptr [rsp + 50], cx
    mov dword ptr [rsp + 52], eax
    mov qword ptr [rsp + 56], 0
    xor r8d, r8d
1:  cmp byte ptr [r13 + r8], 0; je 2f
    inc r8; jmp 1b
2:  mov rcx, rbx; mov rdx, r13; xor r9d, r9d
    lea rax, [rsp + 48]; mov qword ptr [rsp + 32], rax
    mov dword ptr [rsp + 40], 16
    .byte 0xFF, 0x15; .long 0
.Lwus_p_snd:
    movsxd rax, eax
    lea rsp, [rbp - 24]; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_us_end:

.Lrt_net_parse_ipv4_start:
    xor r8d, r8d
    xor r9d, r9d
    xor ecx, ecx
1:  movzx eax, byte ptr [rdi]
    test eax, eax
    jz 4f
    inc rdi
    cmp eax, '.'
    jne 2f
    and r9d, 0xFF
    shl r9d, cl
    or r8d, r9d
    add cl, 8
    xor r9d, r9d
    jmp 1b
2:  sub eax, '0'
    cmp eax, 9
    ja 1b
    imul r9d, r9d, 10
    add r9d, eax
    jmp 1b
4:  and r9d, 0xFF
    shl r9d, cl
    or r8d, r9d
    mov eax, r8d
    ret
.Lrt_net_parse_ipv4_end:

.macro X64_NET_SYS is_mac, lin_n, mac_n
    .if \is_mac == 1
        mov eax, 0x02000000 + \mac_n
        syscall
        jnc 99f
        neg rax
    99:
    .elseif \is_mac == 2
        mov eax, \mac_n
        syscall
        jnc 99f
        neg rax
    99:
    .else
        mov eax, \lin_n
        syscall
    .endif
.endm

.macro X64_RECV_BYTES prefix, mac
.L\prefix\()_rvb:
    xor eax, eax
    test rdx, rdx; jz 1f
    dec rax
    cmp rdi, 0x7fffffff; ja 1f
    xor r10d, r10d
    xor r8d, r8d
    xor r9d, r9d
    X64_NET_SYS \mac, 45, 29                # recvfrom(fd, ptr, len, 0, NULL, NULL)
1:
.L\prefix\()_rvb_end:
.endm
X64_RECV_BYTES lin, 0
X64_RECV_BYTES mac, 1
X64_RECV_BYTES fbsd, 2

.macro X64_SEND_BYTES prefix, mac
.L\prefix\()_snb:
    xor eax, eax
    test rdx, rdx; jz 1f
    dec rax
    cmp rdi, 0x7fffffff; ja 1f
    .if \mac == 1
        X64_NET_SYS 1, 4, 4                 # Darwin write(fd, ptr, len)
    .elseif \mac == 2
        mov r10d, 0x20000                   # FreeBSD MSG_NOSIGNAL
        xor r8d, r8d
        xor r9d, r9d
        X64_NET_SYS 2, 44, 133              # FreeBSD sendto(fd, ptr, len, MSG_NOSIGNAL, NULL, 0)
    .else
        mov r10d, 0x4000                    # Linux MSG_NOSIGNAL
        xor r8d, r8d
        xor r9d, r9d
        X64_NET_SYS 0, 44, 4                # Linux sendto(fd, ptr, len, MSG_NOSIGNAL, NULL, 0)
    .endif
1:
.L\prefix\()_snb_end:
.endm
X64_SEND_BYTES lin, 0
X64_SEND_BYTES mac, 1
X64_SEND_BYTES fbsd, 2

.macro X64_UDP_RAW prefix, mac
.L\prefix\()_urf:
    mov rax, -1
    cmp rdi, 0x7fffffff; ja 1f
    cmp r9, 16; jb 1f
    sub rsp, 16
    mov dword ptr [rsp], 16
    xor r10d, r10d
    mov r9, rsp
    X64_NET_SYS \mac, 45, 29
    add rsp, 16
1:
.L\prefix\()_urf_end:

.L\prefix\()_usb:
    cmp rdi, 0x7fffffff; ja 1f
    cmp r9, 16; jae 2f
1:  mov rax, -1
    jmp 3f
2:  test rax, rax; jns 4f
    xor eax, eax
4:  cmp rax, rdx; cmovb rdx, rax
    .if \mac == 1
        xor r10d, r10d
    .elseif \mac == 2
        mov r10d, 0x20000
    .else
        mov r10d, 0x4000
    .endif
    mov r9d, 16
    X64_NET_SYS \mac, 44, 133
3:
.L\prefix\()_usb_end:
.endm
X64_UDP_RAW lin, 0
X64_UDP_RAW mac, 1
X64_UDP_RAW fbsd, 2

.Lx64_ru32be:
    mov rax, -1
    cmp rsi, 4; jb 1f
    lea r9, [rsi - 4]
    cmp rdx, r9; ja 1f
    mov eax, dword ptr [rdi + rdx]
    bswap eax
1:
.Lx64_ru32be_end:

.Lx64_wu32be:
    cmp rsi, 4; jb 1f
    lea r9, [rsi - 4]
    cmp rdx, r9; ja 1f
    bswap ecx
    mov dword ptr [rdi + rdx], ecx
1:
.Lx64_wu32be_end:

.Lx64_ru64be:
    mov rax, -1
    cmp rsi, 8; jb 1f
    lea r9, [rsi - 8]
    cmp rdx, r9; ja 1f
    mov rax, qword ptr [rdi + rdx]
    bswap rax
1:
.Lx64_ru64be_end:

.Lx64_wu64be:
    cmp rsi, 8; jb 1f
    lea r9, [rsi - 8]
    cmp rdx, r9; ja 1f
    bswap rcx
    mov qword ptr [rdi + rdx], rcx
1:
.Lx64_wu64be_end:

.Lx64_net_cr:
    mov r9, rax
    pop r10
    pop r8
    pop rcx
    pop rdx
    pop rsi
    pop rdi
    xor eax, eax
    cmp r9, 0
    jl .Lx64_net_cr_bad
    cmp rdx, rsi
    ja .Lx64_net_cr_bad
    mov r11, rsi
    sub r11, rdx
    cmp r9, r11
    ja .Lx64_net_cr_bad
    cmp r10, r8
    ja .Lx64_net_cr_bad
    mov r11, r8
    sub r11, r10
    cmp r9, r11
    ja .Lx64_net_cr_bad
    add rdi, rdx
    sub rsi, rdx
    xor edx, edx
    add rcx, r10
    sub r8, r10
    mov eax, 1
.Lx64_net_cr_bad:
    test eax, eax
.Lx64_net_cr_end:

.Lx64_ru32le:
    mov rax, -1
    cmp rsi, 4; jb 1f
    lea r9, [rsi - 4]
    cmp rdx, r9; ja 1f
    mov eax, dword ptr [rdi + rdx]
1:
.Lx64_ru32le_end:

.Lx64_wu32le:
    cmp rsi, 4; jb 1f
    lea r9, [rsi - 4]
    cmp rdx, r9; ja 1f
    mov dword ptr [rdi + rdx], ecx
1:
.Lx64_wu32le_end:

.Lx64_ru64le:
    mov rax, -1
    cmp rsi, 8; jb 1f
    lea r9, [rsi - 8]
    cmp rdx, r9; ja 1f
    mov rax, qword ptr [rdi + rdx]
1:
.Lx64_ru64le_end:

.Lx64_wu64le:
    cmp rsi, 8; jb 1f
    lea r9, [rsi - 8]
    cmp rdx, r9; ja 1f
    mov qword ptr [rdi + rdx], rcx
1:
.Lx64_wu64le_end:

.Lx64_ru16le:
    mov rax, -1
    cmp rsi, 2; jb 1f
    lea r9, [rsi - 2]
    cmp rdx, r9; ja 1f
    movzx eax, word ptr [rdi + rdx]
1:
.Lx64_ru16le_end:

.Lx64_wu16le:
    cmp rsi, 2; jb 1f
    lea r9, [rsi - 2]
    cmp rdx, r9; ja 1f
    mov word ptr [rdi + rdx], cx
1:
.Lx64_wu16le_end:

.Lx64_ru16be:
    mov rax, -1
    cmp rsi, 2; jb 1f
    lea r9, [rsi - 2]
    cmp rdx, r9; ja 1f
    movzx eax, word ptr [rdi + rdx]
    rol ax, 8
1:
.Lx64_ru16be_end:

.Lx64_wu16be:
    cmp rsi, 2; jb 1f
    lea r9, [rsi - 2]
    cmp rdx, r9; ja 1f
    rol cx, 8
    mov word ptr [rdi + rdx], cx
1:
.Lx64_wu16be_end:

.Lwin_rvb:
    xor eax, eax
    test rdx, rdx; jz 1f
    dec rax
    cmp rdx, 0x7fffffff; ja 1f              # WinSock takes a signed int length
    push rbp; mov rbp, rsp
    and rsp, -16; sub rsp, 32
    mov rcx, rdi; mov r8d, edx; mov rdx, rsi; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0
.Lwin_rvb_recv:
    movsxd rax, eax
    leave
1:
.Lwin_rvb_end:

# net.waitReadable(fd, timeoutMs) returns a readiness count or a negative
# error. Reject values that would truncate to another fd or an infinite wait.
.macro X64_POLL prefix, mac
.L\prefix\()_poll:
    mov rax, rdi
    or rax, rsi
    shr rax, 31
    jnz 1f
    push rdi
    mov dword ptr [rsp + 4], 1              # POLLIN, revents = 0
    mov rdi, rsp
    mov edx, esi
    mov esi, 1
    .if \mac == 2
        X64_NET_SYS 2, 7, 209               # FreeBSD SYS_poll = 209
    .else
        X64_NET_SYS \mac, 7, 230
    .endif
    pop rcx
    bt rcx, 53                              # POLLNVAL (bit 5 of revents)
    jnc 2f
1:  mov rax, -1
2:  ret
.L\prefix\()_poll_end:
.endm
X64_POLL lin, 0
X64_POLL mac, 1
X64_POLL fbsd, 2

.Lwin_poll:
    test rdi, rdi
    js 1f
    cmp rsi, 0x7fffffff
    ja 1f
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 48
    mov qword ptr [rsp + 32], rdi           # SOCKET is pointer-sized
    mov dword ptr [rsp + 40], 0x100         # POLLRDNORM
    lea rcx, [rsp + 32]
    mov edx, 1
    mov r8d, esi
    .byte 0xFF, 0x15; .long 0
.Lwpoll_call:
    movsxd rax, eax
    test word ptr [rsp + 42], 4             # POLLNVAL
    leave
    jz 2f
1:  mov rax, -1
2:  ret
.Lwin_poll_end:

.macro X64_PACK_SA is_mac
    .if \is_mac
        mov word ptr [rsp], 0x0210
    .else
        mov word ptr [rsp], 0x0002
    .endif
    mov eax, r13d
    xchg al, ah
    mov word ptr [rsp + 2], ax
    mov dword ptr [rsp + 4], r14d
    mov qword ptr [rsp + 8], 0
.endm

# Linux read(fd, stack, size) and the optional probe helper preserve rdx.
.Llin_read_drop:
    cmp rdi, 0x7fffffff; ja 1f
    mov edx, esi
    sub rsp, rdx
    mov rsi, rsp
.Llin_read_drop_sys:
    xor rax, rax
    syscall
    add rsp, rdx
1:
.Llin_read_drop_end:

# --tcp-spin auto. A queued read needs only one syscall. On EAGAIN
# check how recently this descriptor had to wait. An aligned timestamp
# is only a hint. Sharing or recycling a descriptor can affect the probe
# count, never the data, byte limit or blocking fallback.
.Ltcp_auto:
    cmp rdi, 0x7fffffff
    jbe 9f
    mov rax, -9
    ret
9:  test r10d, r10d
    jz .Lauto_block                         # UDP
    cmp rdi, TCP_AUTO_SLOTS
    jae .Lauto_block
    mov r10d, 0x40                         # MSG_DONTWAIT
    xor r8d, r8d
    xor r9d, r9d
    mov eax, 45
    syscall
    cmp rax, -11
    jne .Lauto_result
    push rdi; push rsi
    sub rsp, 16
    mov edi, 1                              # CLOCK_MONOTONIC
    mov rsi, rsp
    mov eax, 228                            # clock_gettime
    syscall
    test rax, rax
    js 1f
    imul rax, qword ptr [rsp], 1000000000
    add rax, qword ptr [rsp + 8]
    add rsp, 16
    pop rsi; pop rdi
.Ltcp_auto_table:
    .byte 0x4C, 0x8D, 0x05; .long 0        # lea r8, [rip + timestamps]
    lea r8, [r8 + rdi * 8]
    # Use the low bit of the last timestamp for an exhausted budget.
    # A slow peer must still qualify for a new burst after the backoff.
    and al, -2
    mov rcx, rax
    sub rcx, qword ptr [r8]
    test cl, 1
    jnz .Lauto_backoff
    mov qword ptr [r8], rax
    cmp rcx, TCP_AUTO_INTERVAL_NS
    jae .Lauto_block
    push r8; push rbx
    mov ebx, TCP_AUTO_PROBES - 1            # first attempt already spent
    xor r8d, r8d
2:  pause
    mov eax, 45
    syscall
    cmp rax, -11
    jne 3f
    dec ebx
    jnz 2b
    pop rbx; pop r8
    or qword ptr [r8], 1
    jmp .Lauto_block
.Lauto_backoff:
    # Elapsed nanoseconds minus the flag bit. Once the interval ends,
    # record a fresh timestamp and wait for a second closely spaced read.
    cmp rcx, TCP_AUTO_BACKOFF_NS - 1
    jb .Lauto_block
    mov qword ptr [r8], rax
    jmp .Lauto_block
1:  add rsp, 16
    pop rsi; pop rdi
    jmp .Lauto_block
3:  pop rbx; pop r8
.Lauto_result:
    cmp rax, -88                            # ENOTSOCK
    jne 4f
.Lauto_block:
    xor eax, eax
    syscall
4:  ret
.Ltcp_auto_end:

# rdi = fd, rsi = buffer, rdx = limit, r10d = max probes. MSG_DONTWAIT
# applies to a single receive, leaving the socket's blocking mode intact.
.Ltcp_read:
    cmp rdi, 0x7fffffff
    jbe 9f
    mov rax, -9
    ret
9:  test r10d, r10d
    jz 3f
    push rbx
    mov ebx, r10d
    mov r10d, 0x40                         # MSG_DONTWAIT
    xor r8d, r8d
    xor r9d, r9d
1:  mov eax, 45                            # SYS_recvfrom
    syscall
    cmp rax, -11                           # EAGAIN
    jne 2f
    pause
    dec ebx
    jnz 1b
    pop rbx
    jmp 3f
2:  pop rbx
    cmp rax, -88                           # ENOTSOCK: keep read() semantics
    jne 4f
3:
    xor eax, eax
    syscall
4:  ret
.Ltcp_read_end:

# Keep the socket or negative error in rax. Darwin otherwise raises
# SIGPIPE when net.send writes to a disconnected stream.
.macro MAC_NO_SIGPIPE is_mac
    test rax, rax
    js 98f
    push rax
    push 1
    mov rdi, rax
    mov esi, 0xffff
    .if \is_mac == 2
        mov edx, 0x800                      # FreeBSD SO_NOSIGPIPE
    .else
        mov edx, 0x1022                     # Darwin SO_NOSIGPIPE
    .endif
    mov r10, rsp
    mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    add rsp, 8
    pop rax
98:
.endm

.macro DEF_X64_NET_HELPERS pfx, is_mac
.L\pfx\()_tl_start:
    cmp rdi, 65535
    jbe 96f
    mov rax, -22
    ret
96: push rbx; push r12; push r13; push r14; sub rsp, 32
    mov r13d, edi; mov r14d, esi; mov ebx, edx
    mov edi, 2; mov esi, 1; xor edx, edx
    X64_NET_SYS \is_mac, 41, 97
    test rax, rax; js 8f
    mov r12, rax
    mov dword ptr [rsp + 16], 1
    mov rdi, r12
    .if \is_mac
        mov esi, 0xFFFF; mov edx, 4
    .else
        mov esi, 1; mov edx, 2
    .endif
    lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    test ebx, ebx
    jz 97f
    mov rdi, r12
    .if \is_mac
        mov esi, 0xFFFF; mov edx, 0x200
    .else
        mov esi, 1; mov edx, 15
    .endif
    lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
97:
    # Set TCP_NODELAY once on listening socket (inherited by accepted sockets -> saves 1 syscall/conn)
    mov rdi, r12; mov esi, 6; mov edx, 1; lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    X64_PACK_SA \is_mac
    mov rdi, r12; mov rsi, rsp; mov edx, 16
    X64_NET_SYS \is_mac, 49, 104
    test rax, rax; js 7f
    mov rdi, r12; mov esi, 4096
    X64_NET_SYS \is_mac, 50, 106
    test rax, rax; js 7f
    mov rax, r12; jmp 8f
7:  mov rbx, rax; mov rdi, r12
    X64_NET_SYS \is_mac, 3, 6
    mov rax, rbx
8:  add rsp, 32; pop r14; pop r13; pop r12; pop rbx; ret
.L\pfx\()_tl_end:

.L\pfx\()_ta_start:
    mov rax, -1
    cmp rdi, 0x7fffffff; ja 95f
    xor esi, esi; xor edx, edx
    X64_NET_SYS \is_mac, 43, 30
    .if \is_mac
        MAC_NO_SIGPIPE \is_mac
    .endif
95: ret
.L\pfx\()_ta_end:

.L\pfx\()_tc_start:
    cmp rsi, 65535
    jbe 96f
    mov rax, -22
    ret
96: push rbx; push r12; push r13; push r14; sub rsp, 32
    mov r13d, esi
.L\pfx\()_tc_p4:
    .byte 0xE8; .long 0
    mov r14d, eax
    mov edi, 2; mov esi, 1; xor edx, edx
    X64_NET_SYS \is_mac, 41, 97
    test rax, rax; js 8f
    mov r12, rax
    X64_PACK_SA \is_mac
    mov rdi, r12; mov rsi, rsp; mov edx, 16
    X64_NET_SYS \is_mac, 42, 98
    test rax, rax; js 7f
    mov dword ptr [rsp + 16], 1
    mov rdi, r12; mov esi, 6; mov edx, 1; lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    mov rax, r12
    .if \is_mac
        MAC_NO_SIGPIPE \is_mac
    .endif
    jmp 8f
7:  mov rbx, rax; mov rdi, r12
    X64_NET_SYS \is_mac, 3, 6
    mov rax, rbx
8:  add rsp, 32; pop r14; pop r13; pop r12; pop rbx; ret
.L\pfx\()_tc_end:

.L\pfx\()_sn_start:
    cmp rdi, 0x7fffffff; jbe 95f
    mov rax, -1
    ret
95:
    .if \is_mac
    cmp edx, -1; jne 2f
    mov r8, rdi; mov rdi, rsi; xor eax, eax; mov rcx, -1
    repne scasb
    not rcx; dec rcx; mov rdx, rcx
    mov rdi, r8
2:
    .endif
    xor eax, eax
    test rdx, rdx; jz 6f
    .if \is_mac
        push r12; mov r12, rdx              # Darwin can return a second result in rdx
        push rsi
    .else
        # Linux sends the whole payload in one call in the common case.
        # Keep r10d (MSG_NOSIGNAL and possibly MSG_MORE) on every retry.
        xor r8d, r8d; xor r9d, r9d
1:      mov eax, 44
        syscall
        cmp rax, rdx; je 6f
        cmp rax, -4; je 1b
        test rax, rax; jle 6f
        push rsi
        jmp 5f
    .endif
3:  .if \is_mac
        mov rdx, r12
    .endif
    X64_NET_SYS \is_mac, 44, 4             # Linux sendto, Darwin write
    cmp rax, -4; je 3b                     # EINTR
    test rax, rax; jle 4f
5:  add rsi, rax
    .if \is_mac
        sub r12, rax
    .else
        sub rdx, rax
    .endif
    jnz 3b
4:  pop rcx
    sub rsi, rcx
    cmovnz rax, rsi                         # preserve initial error or partial byte count
    .if \is_mac
        pop r12
    .endif
6:  ret
.L\pfx\()_sn_end:

.L\pfx\()_rv_start:
    mov rdx, rsi
    cmp rdx, 65500; jle 1f; mov edx, 65500
1:  test rdx, rdx; jg 2f; xor edx, edx
2:
.L\pfx\()_rv_bss:
    .byte 0x4C, 0x8D, 0x05; .long 0         # lea r8, [rip + bss]
    lea rax, [rdx + 16]                     # align(maxBytes + 1, 16) including the NUL
    and rax, -16
    lock xadd qword ptr [r8], rax
    and eax, 0x3FFFF
    lea rsi, [r8 + rax + 16]                # 256 KiB ring + 64 KiB tail
    test rdx, rdx; jz 3f                    # maxBytes <= 0 -> empty string without syscall (#735)
    cmp rdi, 0x7fffffff; ja 3f
.L\pfx\()_rv_read:
    .if \is_mac
        X64_NET_SYS \is_mac, 0, 3
    .else
        xor rax, rax
        syscall
    .endif
    test rax, rax; jns 4f
3:  xor eax, eax
4:  mov byte ptr [rsi + rax], 0
    mov rax, rsi
    ret
.L\pfx\()_rv_end:

.L\pfx\()_cl_start:
    mov rax, -1
    cmp rdi, 0x7fffffff; ja 95f
    X64_NET_SYS \is_mac, 3, 6
95: ret
.L\pfx\()_cl_end:

.L\pfx\()_ub_start:
    cmp rdi, 65535
    jbe 96f
    mov rax, -22
    ret
96: push rbx; push r12; push r13; push r14; sub rsp, 32
    mov r13d, edi; mov r14d, esi
    mov edi, 2; mov esi, 2; xor edx, edx
    X64_NET_SYS \is_mac, 41, 97
    test rax, rax; js 8f
    mov r12, rax
    mov dword ptr [rsp + 16], 1
    mov rdi, r12
    .if \is_mac
        mov esi, 0xFFFF; mov edx, 4
    .else
        mov esi, 1; mov edx, 2
    .endif
    lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    # Raise UDP SO_RCVBUF (2 MiB) & SO_SNDBUF (1 MiB) to match ARM64 (#661)
    mov dword ptr [rsp + 16], 2097152
    mov rdi, r12
    .if \is_mac
        mov esi, 0xFFFF; mov edx, 0x1002
    .else
        mov esi, 1; mov edx, 8
    .endif
    lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    mov dword ptr [rsp + 16], 1048576
    mov rdi, r12
    .if \is_mac
        mov esi, 0xFFFF; mov edx, 0x1001
    .else
        mov esi, 1; mov edx, 7
    .endif
    lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    X64_PACK_SA \is_mac
    mov rdi, r12; mov rsi, rsp; mov edx, 16
    X64_NET_SYS \is_mac, 49, 104
    test rax, rax; js 7f
    mov rax, r12; jmp 8f
7:  mov rbx, rax; mov rdi, r12
    X64_NET_SYS \is_mac, 3, 6
    mov rax, rbx
8:  add rsp, 32; pop r14; pop r13; pop r12; pop rbx; ret
.L\pfx\()_ub_end:

.L\pfx\()_us_start:
    cmp rdi, 0x7fffffff; jbe 95f
    mov rax, -1
    ret
95: push rbx; push r12; push r13; push r14; sub rsp, 32
    mov rbx, rdi; mov r13d, edx; mov r12, rcx
    mov rdi, rsi
.L\pfx\()_us_p4:
    .byte 0xE8; .long 0
    mov r14d, eax
    X64_PACK_SA \is_mac
    xor edx, edx
1:  cmp byte ptr [r12 + rdx], 0; je 2f; inc rdx; jmp 1b
2:  mov rdi, rbx; mov rsi, r12; xor r10d, r10d; mov r8, rsp; mov r9d, 16
    X64_NET_SYS \is_mac, 44, 133
    add rsp, 32; pop r14; pop r13; pop r12; pop rbx; ret
.L\pfx\()_us_end:
.endm

DEF_X64_NET_HELPERS lin, 0
DEF_X64_NET_HELPERS mac, 1
DEF_X64_NET_HELPERS fbsd, 2

# Multi-Core Work-Stealing Parallel `for..of` Runtime

# Emitted fragment. Parallel workers can only set mode 1. A replay
# runs alone with mode -1 and must leave that value intact.
.Lpm_retry:
    .byte 0x48, 0x8B, 0x8D                  # mov rcx, [rbp - snap_off]
.Lpm_disp:
    .long 0
    cmp qword ptr [rcx + 40], 0
    jne 1f
    mov qword ptr [rcx + 40], 1
1:
.Lpm_retry_end:

.Lpar_snap_save_start:
    sub rsp, 48
    mov qword ptr [rsp + 0], rbx
    mov qword ptr [rsp + 8], r12
    mov qword ptr [rsp + 16], r13
    mov qword ptr [rsp + 24], r14
    mov qword ptr [rsp + 32], r15
.Lpar_snap_save_end:

.Lpar_snap_save_mod_start:
    sub rsp, 64
    mov qword ptr [rsp + 0], rbx
    mov qword ptr [rsp + 8], r12
    mov qword ptr [rsp + 16], r13
    mov qword ptr [rsp + 24], r14
    mov qword ptr [rsp + 32], r15
    mov qword ptr [rsp + 40], 0
.Lpar_snap_save_mod_end:

.Lpar_wpro_start:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, qword ptr [rdx + 0]
    mov r12, qword ptr [rdx + 8]
    mov r13, qword ptr [rdx + 16]
    mov r14, qword ptr [rdx + 24]
    mov r15, qword ptr [rdx + 32]
.Lpar_wpro_end:

.Lpar_wepi_start:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lpar_wepi_end:

# Position-independent multi-core work-stealing parallel `for..of` runtime helper
# __rt_par_for(rdi=start, rsi=end_excl, rdx=worker_fn, rcx=mod_const, r8=reg_snap) -> rax
# If mod_const == -1: task-pool mode (mod=0, min_parallel=2, chunk_size=1).
# Persistent lock-free 32-slot ring pool with per-chunk completion (main never waits for idle threads).
.Lrt_par_for_start:
    cmp rsi, rdi                # signed empty check before unsigned diff (#218)
    jg 1f
    xor eax, eax
    xor edx, edx
    ret
1:
    mov rax, rsi
    sub rax, rdi                # unsigned N = end_excl - start (1 .. 2^64-1)
    cmp rcx, -1
    je 11f
    cmp rax, 128                # tiny loops run inline with zero overhead
    jae 2f
    jmp 12f
11:
    cmp rax, 2                  # task-pool mode: parallelize if >= 2 tasks
    jae 2f
12:
    mov rax, rdx
    mov rdx, r8
    sub rsp, 8
    call rax
    add rsp, 8
    xor edx, edx
    ret
2:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56                 # 6 pushes + 56B -> rsp % 16 == 0

.Lpf_bss:
    .byte 0x4C, 0x8D, 0x25; .long 0     # lea r12, [rip + pool_bss]

    # Re-entrancy guard: nested parallel calls execute inline (zero deadlock)
    lock bts dword ptr [r12 + 8], 0
    jnc 20f
    mov rax, rdx
    mov rdx, r8
    call rax
    xor edx, edx
    jmp 99f

20:
    mov qword ptr [rsp + 0], rdi        # start
    mov qword ptr [rsp + 8], rsi        # end_excl
    mov qword ptr [rsp + 16], rdx       # worker_fn
    mov qword ptr [rsp + 24], rcx       # mod_const
    mov qword ptr [rsp + 32], r8        # reg_snap
    mov qword ptr [rsp + 40], rax       # N

    # One-time lazy persistent thread pool initialization (up to 32 HW threads)
    cmp qword ptr [r12 + 0], 0
    jne 40f

    xor edi, edi
    mov esi, 128
    lea rdx, [r12 + 128]
    mov eax, SYS_SCHED_GETAFFINITY
    syscall
    mov r14d, 1
    test rax, rax
    jle 25f
    xor r14d, r14d
    xor ecx, ecx
22:
    cmp rcx, rax
    jae 25f
    movzx edx, byte ptr [r12 + 128 + rcx]
23:
    test edx, edx
    jz 24f
    mov r10d, edx
    and r10d, 1
    add r14, r10
    shr edx, 1
    jmp 23b
24:
    inc rcx
    jmp 22b
25:
    cmp r14, 32
    jbe 26f
    mov r14d, 32
26:
    cmp r14, 1
    jg 27f
    mov qword ptr [r12 + 0], 1
    jmp 40f

27:
    # Reserve (T - 1) x 8 MiB lazily-committed stacks with PROT_NONE guard pages ONCE
    lea rsi, [r14 - 1]
    shl rsi, 23                         # * 8 MiB
    xor edi, edi
    mov edx, 3                          # PROT_READ | PROT_WRITE
    mov r10d, 0x4022                    # MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE
    mov r8, -1
    xor r9d, r9d
    mov eax, SYS_MMAP
    syscall
    test rax, rax
    jns 28f
    mov qword ptr [r12 + 0], 1
    jmp 40f

28:
    mov r15, rax                        # stacks_base
    mov r13d, 1                         # tid = 1 .. T - 1
29:
    cmp r13, r14
    jae 31f
    lea rdi, [r13 - 1]
    shl rdi, 23
    add rdi, r15
    mov esi, 4096
    xor edx, edx                        # PROT_NONE guard page
    mov eax, SYS_MPROTECT
    syscall
    mov rsi, r13
    shl rsi, 23
    add rsi, r15                        # stack top
    mov qword ptr [rsi - 24], r12       # pool_ptr
    mov qword ptr [rsi - 32], r13       # tid
    sub rsi, 32                         # child rsp (16B aligned), 16 bytes for tls

    xor edx, edx
    xor r10d, r10d
    mov edi, CLONE_THREAD_FLAGS         # CLONE_VM|FS|FILES|SIGHAND|THREAD
.Lpf_tls:                               # the flags must come right before
    xor r8d, r8d                        # tls = 0, or .Lrt_tls_rsi
    .byte 0x0F, 0x1F, 0x80, 0, 0, 0, 0
    mov eax, SYS_CLONE
    syscall
    test rax, rax
    jz 80f                              # child worker enters persistent loop
    jns 30f
    mov r14, r13                        # clone failed -> keep threads spawned so far
    jmp 31f
30:
    inc r13
    jmp 29b
31:
    mov qword ptr [r12 + 0], r14        # pool_T

40:
    cmp qword ptr [r12 + 0], 1
    jg 41f
    # Single CPU fallback
    mov rdi, qword ptr [rsp + 0]
    mov rsi, qword ptr [rsp + 8]
    mov rdx, qword ptr [rsp + 32]
    call qword ptr [rsp + 16]
    mov dword ptr [r12 + 8], 0          # release pool_busy
    xor edx, edx
    jmp 99f

41:
    # Claim next 128-byte slot in the 32-slot ring (slots at r12 + 512 + (new_epoch & 31) * 128)
    mov eax, dword ptr [r12 + 64]       # current job_epoch
    inc eax
    jnz 410f
    inc eax                             # skip 0 (initial sentinel)
410:
    mov r13d, eax                       # r13d = new_epoch
    and eax, 31
    shl eax, 7
    lea r14, [r12 + 512 + rax]          # r14 = slot ptr
    # Wait if any straggler from 32 jobs ago still holds this slot (almost always 0)
411:
    cmp dword ptr [r14 + 76], 0
    je 412f
    pause
    jmp 411b
412:
    mov dword ptr [r14 + 48], 0         # invalidate slot.epoch while populating
    mov qword ptr [r14 + 0], 0          # next_chunk_idx = 0 (never wraps near i64.MAX, #218)
    mov rax, qword ptr [rsp + 0]
    mov qword ptr [r14 + 56], rax       # start (cache line 0)
    mov rax, qword ptr [rsp + 8]
    mov qword ptr [r14 + 8], rax        # end_excl
    mov rax, qword ptr [rsp + 16]
    mov qword ptr [r14 + 24], rax       # worker_fn
    mov rax, qword ptr [rsp + 32]
    mov qword ptr [r14 + 32], rax       # reg_snap
    mov qword ptr [r14 + 64], 0         # result_acc = 0 (cache line 1)
    mov dword ptr [r14 + 80], 0         # main_sleep = 0
    mov byte ptr [r14 + 84], 0          # ovf_flag = 0
    mov dword ptr [r14 + 88], 0         # acc_lock = 0

    mov rcx, qword ptr [rsp + 24]       # mod_const
    cmp rcx, -1
    jne 42f
    mov qword ptr [r14 + 40], 0         # mod_const = 0
    mov rbx, 1                          # chunk_size = 1
    mov rax, qword ptr [rsp + 40]       # total_chunks = N
    jmp 45f
42:
    mov qword ptr [r14 + 40], rcx       # mod_const
    # Dynamic fine chunking: clamp(N / 256, 1, 512)
    mov rbx, qword ptr [rsp + 40]
    shr rbx, 8
    test rbx, rbx
    jnz 43f
    mov ebx, 1
43:
    cmp rbx, 512
    jbe 44f
    mov ebx, 512
44:
    # total_chunks = (N - 1) / chunk_size + 1 (overflow-safe even for N == 2^64-1, #218)
    mov rax, qword ptr [rsp + 40]
    dec rax
    xor edx, edx
    div rbx
    inc rax
45:
    mov qword ptr [r14 + 16], rbx       # chunk_size
    mov qword ptr [r14 + 96], rax       # total_chunks (u64)
    mov dword ptr [r14 + 72], eax       # tasks_left = total_chunks
    mov r15d, eax                       # save total_chunks
    mov dword ptr [r14 + 48], r13d      # publish slot.epoch = new_epoch (x86 release)
    # Full fence: publish job_epoch, then wake ONLY min(total_chunks - 1, sleeping) workers
    mov eax, r13d
    xchg dword ptr [r12 + 64], eax
    cmp dword ptr [r12 + 68], 0         # sleep_cnt == 0 -> skip futex syscall!
    je 46f
    lea edx, [r15d - 1]                 # wake at most total_chunks - 1 workers
    test edx, edx
    jle 46f
    lea rdi, [r12 + 64]
    mov esi, 129                        # FUTEX_WAKE_PRIVATE
    mov eax, SYS_FUTEX
    syscall
46:
    # Main thread steals chunks directly from slot r14 (r13d = 0 marks main thread)
    xor r13d, r13d
    jmp 89f

80:
    # Persistent worker entry: rsp % 16 == 0 after two pops
    pop r13                             # tid (1..31)
    pop r12                             # pool_ptr
    xor ebp, ebp                        # my_epoch = 0
81:
    # Short spin (~25 us) across back-to-back stages without hogging CPUs
    mov ecx, 2000
82:
    mov eax, dword ptr [r12 + 64]
    cmp eax, ebp
    jne 85f
    pause
    dec ecx
    jnz 82b
    # Dekker-ordered sleep: increment sleep_cnt BEFORE re-checking job_epoch
    lock add dword ptr [r12 + 68], 1
    mov eax, dword ptr [r12 + 64]
    cmp eax, ebp
    jne 84f
    lea rdi, [r12 + 64]
    mov esi, 128                        # FUTEX_WAIT_PRIVATE
    mov edx, ebp
    xor r10d, r10d
    xor r8d, r8d
    xor r9d, r9d
    mov eax, SYS_FUTEX
    syscall
84:
    lock sub dword ptr [r12 + 68], 1
    jmp 81b
85:
    mov ebp, eax                        # my_epoch = current job_epoch
    and eax, 31
    shl eax, 7
    lea r14, [r12 + 512 + rax]          # slot ptr
    # Pin slot with active_readers++ (full barrier) BEFORE validating slot.epoch
    lock add dword ptr [r14 + 76], 1
    cmp dword ptr [r14 + 48], ebp
    jne 925f                            # slot already moved on -> unpin and retry

89:
    # Shared lock-free work-stealing loop (main r13d==0, workers r13d>=1, slot=r14)
90:
    mov ebx, 1
    lock xadd qword ptr [r14 + 0], rbx  # atomic steal chunk_idx (0..total_chunks-1, #218)
    cmp rbx, qword ptr [r14 + 96]       # chunk_idx >= total_chunks?
    jae 92f
    mov rax, qword ptr [r14 + 16]       # chunk_size
    imul rbx, rax                       # offset = chunk_idx * chunk_size
    add rbx, qword ptr [r14 + 56]       # my_start = start + offset
    mov r15, qword ptr [r14 + 8]        # end_excl
    mov rcx, r15
    sub rcx, rbx                        # rem = end_excl - my_start (unsigned > 0)
    cmp rcx, rax                        # rem > chunk_size?
    cmova rcx, rax                      # my_len = min_u(rem, chunk_size)
    lea rsi, [rbx + rcx]                # my_end = my_start + my_len (<= end_excl, never wraps)
    mov rdi, rbx                        # my_start
    mov rdx, qword ptr [r14 + 32]       # reg_snap
    call qword ptr [r14 + 24]           # worker_fn(my_start, my_end, snap) -> rax

    # Fold chunk result into slot.result_acc (+64)
    mov rcx, qword ptr [r14 + 40]       # mod_const
    test rcx, rcx
    jnz 910f
    test rax, rax
    jz 915f                             # void/zero task: skip atomic add on cache line 1!
    lock add qword ptr [r14 + 64], rax
    jno 915f
    mov byte ptr [r14 + 84], 1
    jmp 915f
910:
    # Spinlock-guarded `(acc + rax) % mod_const` (only for FLAG_PAR_MOD)
    lock bts dword ptr [r14 + 88], 0
    jnc 911f
    pause
    jmp 910b
911:
    add rax, qword ptr [r14 + 64]
    jno 912f
    mov byte ptr [r14 + 84], 1
912:
    cqo
    idiv rcx
    mov qword ptr [r14 + 64], rdx
    mov dword ptr [r14 + 88], 0

915:
    # Decrement tasks_left; if last chunk completed and main is sleeping, wake main
    mov eax, -1
    lock xadd dword ptr [r14 + 72], eax
    cmp eax, 1
    jne 90b
    cmp dword ptr [r14 + 80], 0
    je 90b
    lea rdi, [r14 + 72]
    mov esi, 129                        # FUTEX_WAKE_PRIVATE
    mov edx, 1
    mov eax, SYS_FUTEX
    syscall
    jmp 90b

92:
    test r13, r13
    jz 93f
925:
    # Worker unpins slot and immediately returns to wait loop
    lock sub dword ptr [r14 + 76], 1
    jmp 81b

93:
    # Main waits ONLY for tasks_left == 0 (never waits for idle/preempted workers!)
94:
    mov ecx, 4000
95:
    mov eax, dword ptr [r14 + 72]
    test eax, eax
    jz 96f
    pause
    dec ecx
    jnz 95b
    mov eax, 1
    xchg dword ptr [r14 + 80], eax      # Dekker barrier before re-checking tasks_left
    mov edx, dword ptr [r14 + 72]
    test edx, edx
    jz 96f
    lea rdi, [r14 + 72]
    mov esi, 128                        # FUTEX_WAIT_PRIVATE
    xor r10d, r10d
    xor r8d, r8d
    xor r9d, r9d
    mov eax, SYS_FUTEX
    syscall
    jmp 94b

96:
    mov rax, qword ptr [r14 + 64]       # final reduced result
    movzx edx, byte ptr [r14 + 84]      # overflow flag
    mov dword ptr [r12 + 8], 0          # release pool_busy
99:
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_par_for_end:
# Must immediately follow .Lrt_par_for_end so relative `call .Lrt_par_for_start` matches in g_code_buf
# __rt_par_binrec(rdi=x, rsi=step_fn, rdx=seq_fn) -> rax
# Expands pure binary recursion 7 levels (up to 128 tasks) and runs tasks via __rt_par_for
.Lrt_par_binrec_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 2104               # 1024B bufA + 1024B bufB + 16B pair + 24B ctx + align (40+2104=2144, %16==0)

    mov r12, rsi                # step_fn
    mov r13, rdx                # seq_fn
    lea r14, [rbp - 1064]       # cur_buf (128 qwords = 1024B)
    lea r15, [rbp - 2088]       # next_buf (128 qwords = 1024B)

    mov qword ptr [r14], rdi    # cur_buf[0] = x
    mov ebx, 1                  # cur_cnt = 1
    mov qword ptr [rbp - 2104], 0 # base_sum = 0
    mov dword ptr [rbp - 2108], 7 # 7 BFS levels -> up to 128 balanced parallel tasks
    mov dword ptr [rbp - 2112], 0 # overflow flag

1:
    xor ecx, ecx                # next_cnt = 0
    xor r8d, r8d                # i = 0
2:
    cmp r8, rbx
    jae 4f
    push rcx
    push r8
    mov rdi, qword ptr [r14 + r8 * 8]
    lea rsi, [rbp - 2128]       # &pair[2]
    call r12                    # step_fn(v, &pair) -> eax(0=base in rdx, 1=split)
    pop r8
    pop rcx
    test eax, eax
    jnz 3f
    add qword ptr [rbp - 2104], rdx
    jno 31f
    mov dword ptr [rbp - 2112], 1
    jmp 31f
3:
    mov rax, qword ptr [rbp - 2128]
    mov qword ptr [r15 + rcx * 8], rax
    mov rax, qword ptr [rbp - 2120]
    mov qword ptr [r15 + rcx * 8 + 8], rax
    add rcx, 2
31:
    inc r8
    jmp 2b
4:
    # Swap cur_buf and next_buf
    xchg r14, r15
    mov rbx, rcx                # cur_cnt = next_cnt
    test rbx, rbx
    jz 7f                       # all reached base case -> zero threads
    dec dword ptr [rbp - 2108]
    jnz 1b

    # Dispatch tasks cur_buf[0..rbx-1] via __rt_par_for(0, rbx, binrec_worker, -1, &ctx)
    mov qword ptr [rbp - 2144], r14     # ctx.tasks_ptr
    mov qword ptr [rbp - 2136], r13     # ctx.seq_fn
    mov qword ptr [rbp - 2128], 0       # ctx.overflow
    xor edi, edi                        # start = 0
    mov rsi, rbx                        # end_excl = cur_cnt
    lea rdx, [rip + 8f]                 # binrec_worker
    mov rcx, -1                         # task-pool mode (chunk_size=1, min=2)
    lea r8, [rbp - 2144]                # &ctx
    call .Lrt_par_for_start
    or dword ptr [rbp - 2112], edx      # overflow while combining task results
    movzx edx, byte ptr [rbp - 2128]    # overflow inside a task worker
    or dword ptr [rbp - 2112], edx
    add qword ptr [rbp - 2104], rax
    jno 7f
    mov dword ptr [rbp - 2112], 1

7:
    mov rax, qword ptr [rbp - 2104]
    mov edx, dword ptr [rbp - 2112]
    add rsp, 2104
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

8:  # binrec_worker(rdi=start, rsi=end_excl, rdx=ctx_ptr) -> rax
    push rbx
    push r12
    push r13
    push r14
    push r15                    # 5 pushes = 40B -> rsp % 16 == 0
    sub rsp, 16
    mov qword ptr [rsp], rdx    # ctx (ctx+16 = overflow flag)
    mov r12, rdi                # i
    mov r13, rsi                # end_excl
    mov r14, qword ptr [rdx + 0] # tasks_ptr
    mov r15, qword ptr [rdx + 8] # seq_fn
    xor ebx, ebx                # acc
81:
    cmp r12, r13
    jge 82f
    mov rdi, qword ptr [r14 + r12 * 8]
    call r15
    add rbx, rax
    jno 83f
    mov rcx, qword ptr [rsp]
    mov byte ptr [rcx + 16], 1
83:
    inc r12
    jmp 81b
82:
    mov rax, rbx
    add rsp, 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lrt_par_binrec_end:

# __rt_par_slice_dc(rdi=xs_ptr, rsi=xs_len, rdx=lo, rcx=hi, r8=part_fn, r9=seq_fn, r10d=elem_shift)
# Two-stage parallel divide-and-conquer on disjoint sub-slices via persistent __rt_par_for pool.
.Lrt_par_slice_dc_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 616                        # 8 + 48 + 616 = 672 (16B aligned)

    mov r12, rsp                        # ctx base (608 bytes)
    mov qword ptr [r12 + 0], rdi        # xs_ptr
    mov qword ptr [r12 + 8], r8         # part_fn
    mov qword ptr [r12 + 16], r9        # seq_fn
    mov qword ptr [r12 + 24], r10       # elem_shift
    mov r13, rdx                        # lo
    mov r14, rcx                        # hi

    # Stage 0 (main): partition [lo, hi] once -> 2 disjoint sub-ranges
    mov r15, r14
    sub r15, r13
    inc r15                             # sub_len = hi - lo + 1
    mov cl, byte ptr [r12 + 24]
    mov rdi, r13
    shl rdi, cl
    add rdi, qword ptr [r12 + 0]        # sub_ptr
    mov rsi, r15                        # sub_len
    xor edx, edx                        # 0
    lea rcx, [r15 - 1]                  # sub_len - 1
    call qword ptr [r12 + 8]            # part_fn -> mid_rel
    test rax, rax
    js 70f
    lea rdx, [r15 - 1]
    cmp rax, rdx
    jge 70f

    add rax, r13                        # mid = lo + mid_rel
    mov qword ptr [r12 + 32], r13       # in_ranges[0].lo
    mov qword ptr [r12 + 40], rax       # in_ranges[0].hi
    inc rax
    mov qword ptr [r12 + 48], rax       # in_ranges[1].lo
    mov qword ptr [r12 + 56], r14       # in_ranges[1].hi
    mov qword ptr [r12 + 64], 0         # out_cnt[0]
    mov qword ptr [r12 + 72], 0         # out_cnt[1]

    # Stage 1: 2 threads split both halves 3 levels in parallel -> up to 16 disjoint tasks
    xor edi, edi
    mov esi, 2
    lea rdx, [rip + 80f]
    mov rcx, -1
    mov r8, r12
.Lsdc_c1:
    .byte 0xE8; .long 0                 # call __rt_par_for (patched)

    # Pack ctx.tasks[0..7] and ctx.tasks[8..15] contiguously into ctx.flat_tasks[0..n-1]
    xor ecx, ecx                        # n_total
    xor r8d, r8d                        # i = 0
    mov r9, qword ptr [r12 + 64]
10: cmp r8, r9; jae 11f
    mov rax, r8; shl rax, 4
    mov rdx, qword ptr [r12 + 80 + rax]
    mov r10, qword ptr [r12 + 88 + rax]
    mov r11, rcx; shl r11, 4
    mov qword ptr [r12 + 336 + r11], rdx
    mov qword ptr [r12 + 344 + r11], r10
    inc rcx; inc r8; jmp 10b
11: xor r8d, r8d
    mov r9, qword ptr [r12 + 72]
12: cmp r8, r9; jae 13f
    mov rax, r8; shl rax, 4
    mov rdx, qword ptr [r12 + 208 + rax] # 80 + 8*16 = 208
    mov r10, qword ptr [r12 + 216 + rax]
    mov r11, rcx; shl r11, 4
    mov qword ptr [r12 + 336 + r11], rdx
    mov qword ptr [r12 + 344 + r11], r10
    inc rcx; inc r8; jmp 12b
13: test rcx, rcx
    jz 75f

    # Stage 2: dispatch up to 16 disjoint sub-slices to persistent worker pool
    xor edi, edi
    mov rsi, rcx
    lea rdx, [rip + 90f]
    mov rcx, -1
    mov r8, r12
.Lsdc_c2:
    .byte 0xE8; .long 0                 # call __rt_par_for (patched)
    jmp 75f

70: # Fallback if partition returned out-of-range split point
    mov cl, byte ptr [r12 + 24]
    mov rdi, r13; shl rdi, cl; add rdi, qword ptr [r12 + 0]
    mov rsi, r15; xor edx, edx; lea rcx, [r15 - 1]
    call qword ptr [r12 + 16]
75:
    add rsp, 616
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret

80: # split_worker(rdi=start, rsi=end_excl, rdx=ctx) -> 0
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 312                        # 8 + 48 + 312 = 368 (16B aligned)
    mov r12, rdx                        # ctx
    mov qword ptr [rsp + 256], rdi      # k
    mov qword ptr [rsp + 264], rsi      # end_excl
81:
    mov rbx, qword ptr [rsp + 256]
    cmp rbx, qword ptr [rsp + 264]
    jge 89f
    mov r14, rsp                        # cur_buf (bufA: 128B)
    lea r15, [rsp + 128]                # next_buf (bufB: 128B)
    mov rax, rbx; shl rax, 4
    mov rcx, qword ptr [r12 + 32 + rax]
    mov rdx, qword ptr [r12 + 40 + rax]
    mov qword ptr [r14 + 0], rcx
    mov qword ptr [r14 + 8], rdx
    mov qword ptr [rsp + 272], 1        # cur_cnt = 1
    mov qword ptr [rsp + 288], 0        # out_n = 0
    mov qword ptr [rsp + 296], 3        # levels = 3 (up to 8 tasks per half)
82:
    cmp qword ptr [rsp + 296], 0; jle 87f
    cmp qword ptr [rsp + 272], 0; jle 87f
    mov qword ptr [rsp + 280], 0        # next_cnt = 0
    mov qword ptr [rsp + 304], 0        # idx = 0
83:
    mov rax, qword ptr [rsp + 304]
    cmp rax, qword ptr [rsp + 272]
    jge 86f
    shl rax, 4
    mov r13, qword ptr [r14 + rax]      # a
    mov rbx, qword ptr [r14 + rax + 8]  # b
    cmp r13, rbx
    jge 85f
    mov rax, rbx; sub rax, r13
    cmp rax, 256
    jl 84f                              # small enough -> emit directly as leaf task
    inc rax                             # sub_len = b - a + 1
    push rax
    mov cl, byte ptr [r12 + 24]
    mov rdi, r13; shl rdi, cl; add rdi, qword ptr [r12 + 0]
    mov rsi, rax; xor edx, edx; lea rcx, [rax - 1]
    call qword ptr [r12 + 8]            # part_fn -> m_rel
    pop r8                              # sub_len
    test rax, rax; js 84f
    lea r9, [r8 - 1]
    cmp rax, r9; jge 84f
    add rax, r13                        # m = a + m_rel
    mov rcx, qword ptr [rsp + 280]
    mov rdx, rcx; shl rdx, 4
    mov qword ptr [r15 + rdx], r13
    mov qword ptr [r15 + rdx + 8], rax
    inc rax
    mov qword ptr [r15 + rdx + 16], rax
    mov qword ptr [r15 + rdx + 24], rbx
    add rcx, 2
    mov qword ptr [rsp + 280], rcx
    jmp 85f
84: # Append leaf (a, b) to ctx.tasks[k*8 + out_n++]
    mov r8, qword ptr [rsp + 256]
    shl r8, 3
    mov r9, qword ptr [rsp + 288]
    add r8, r9
    shl r8, 4
    mov qword ptr [r12 + 80 + r8], r13
    mov qword ptr [r12 + 88 + r8], rbx
    inc r9
    mov qword ptr [rsp + 288], r9
85:
    inc qword ptr [rsp + 304]
    jmp 83b
86:
    xchg r14, r15
    mov rax, qword ptr [rsp + 280]
    mov qword ptr [rsp + 272], rax
    dec qword ptr [rsp + 296]
    jmp 82b
87: # Flush remaining frontier cur_buf[0..cur_cnt-1] into ctx.tasks[k*8 + out_n++]
    xor ecx, ecx
88: cmp rcx, qword ptr [rsp + 272]; jge 885f
    mov rax, rcx; shl rax, 4
    mov r13, qword ptr [r14 + rax]
    mov rbx, qword ptr [r14 + rax + 8]
    cmp r13, rbx; jge 882f
    mov r8, qword ptr [rsp + 256]; shl r8, 3
    mov r9, qword ptr [rsp + 288]
    add r8, r9; shl r8, 4
    mov qword ptr [r12 + 80 + r8], r13
    mov qword ptr [r12 + 88 + r8], rbx
    inc r9
    mov qword ptr [rsp + 288], r9
882:
    inc rcx; jmp 88b
885:
    mov rax, qword ptr [rsp + 256]
    mov rdx, qword ptr [rsp + 288]
    mov qword ptr [r12 + 64 + rax * 8], rdx
    inc rax
    mov qword ptr [rsp + 256], rax
    jmp 81b
89:
    xor eax, eax
    add rsp, 312
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret

90: # sort_worker(rdi=start, rsi=end_excl, rdx=ctx) -> 0
    push rbx; push r12; push r13; push r14; push r15 # rsp % 16 == 0
    mov r12, rdx
    mov r13, rdi
    mov r14, rsi
91: cmp r13, r14; jge 93f
    mov rax, r13; shl rax, 4
    mov rbx, qword ptr [r12 + 336 + rax] # a
    mov r15, qword ptr [r12 + 344 + rax] # b
    cmp rbx, r15; jge 92f
    mov rsi, r15; sub rsi, rbx; inc rsi # sub_len
    mov cl, byte ptr [r12 + 24]
    mov rdi, rbx; shl rdi, cl; add rdi, qword ptr [r12 + 0]
    xor edx, edx; lea rcx, [rsi - 1]
    call qword ptr [r12 + 16]           # seq_fn
92: inc r13; jmp 91b
93: xor eax, eax
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
.Lrt_par_slice_dc_end:

# __rt_par_accept(rdi=worker_fn, rsi=snap) - spawns up to 8 accept worker threads (Linux x86_64)
.Lrt_par_accept_start:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 136                        # 8 + 48 + 136 = 192 (16B aligned)
    mov r12, rdi                        # worker_fn
    mov r13, rsi                        # snap
    xor edi, edi; mov esi, 128; mov rdx, rsp
    mov eax, SYS_SCHED_GETAFFINITY
    syscall
    mov r14d, 1
    test rax, rax; jle 25f
    xor r14d, r14d; xor ecx, ecx
22: cmp rcx, rax; jae 25f
    movzx edx, byte ptr [rsp + rcx]
23: test edx, edx; jz 24f
    mov r10d, edx; and r10d, 1; add r14, r10; shr edx, 1; jmp 23b
24: inc rcx; jmp 22b
25: cmp r14, 8; jbe 26f
    mov r14d, 8                         # cap at 8 accept workers (saturates loopback, tiny RSS)
26: cmp r14, 1; jle 40f
    lea rsi, [r14 - 1]
    shl rsi, 16                         # (W - 1) * 64 KiB lazily committed stacks
    xor edi, edi; mov edx, 3; mov r10d, 0x4022; mov r8, -1; xor r9d, r9d
    mov eax, SYS_MMAP
    syscall
    test rax, rax; js 40f
    mov r15, rax
    mov ebx, 1
29: cmp rbx, r14; jae 40f
    lea rdi, [rbx - 1]; shl rdi, 16; add rdi, r15
    mov esi, 4096; xor edx, edx
    mov eax, SYS_MPROTECT               # guard page
    syscall
    mov rsi, rbx; shl rsi, 16; add rsi, r15
    mov qword ptr [rsi - 24], r12       # worker_fn
    mov qword ptr [rsi - 32], r13       # snap
    sub rsi, 32                         # child rsp (16B aligned), 16 bytes for tls
    xor edx, edx; xor r10d, r10d
    mov edi, CLONE_THREAD_FLAGS         # CLONE_VM|FS|FILES|SIGHAND|THREAD
.Lpa_tls:                               # the flags must come right before
    xor r8d, r8d                        # tls = 0, or .Lrt_tls_rsi
    .byte 0x0F, 0x1F, 0x80, 0, 0, 0, 0
    mov eax, SYS_CLONE
    syscall
    test rax, rax; jz 50f
    js 40f
    inc rbx; jmp 29b
40: # Main thread joins accept pool
    mov rdi, r13
    call r12
    add rsp, 136
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret
50: # Child accept worker (rsp % 16 == 0)
    pop rdi                             # snap
    pop rax                             # worker_fn
    call rax
    xor edi, edi
    mov eax, SYS_EXIT                   # thread exit
    syscall
.Lrt_par_accept_end:

# SSE2 is available on all desktop x86_64 targets. The two accumulators
# cover four i64 elements per iteration and never read beyond the slice.
# rsi = data, rcx = element count, rax = initial value and result.
.macro FOLD_I64 name, vecop, scalarop
.Lfold_\name:
    cmp rcx, 4
    jl 2f
    movq xmm0, rax
    pxor xmm1, xmm1
1:  movdqu xmm2, [rsi]
    movdqu xmm3, [rsi + 16]
    \vecop xmm0, xmm2
    \vecop xmm1, xmm3
    add rsi, 32
    sub rcx, 4
    cmp rcx, 4
    jge 1b
    \vecop xmm0, xmm1
    pshufd xmm1, xmm0, 0x4E
    \vecop xmm0, xmm1
    movq rax, xmm0
2:  test rcx, rcx
    jle 4f
3:  \scalarop rax, qword ptr [rsi]
    add rsi, 8
    dec rcx
    jnz 3b
4:
.Lfold_\name\()_end:
.endm
FOLD_I64 sum, paddq, add
FOLD_I64 xor, pxor, xor

.include "compiler/backend/x86_64/modules/fn_recursion.inc"

SEC_RODATA
.Lfc_swap_tab:  .byte TOK_EQ, TOK_NEQ, TOK_GT, TOK_GE, TOK_LT, TOK_LE
.Lfc_inv_tab:   .byte TOK_NEQ, TOK_EQ, TOK_GE, TOK_GT, TOK_LE, TOK_LT
.Lcg_main:      .asciz "main"
.Lcg_s_x86_64:  .ascii "x86_64"
# Narrow-type normalization: `movsx/movzx rcx, <low part of rax>` and the same into rax,
# indexed by (type - TY_I8): i8, i16, i32, u8, u16, u32
.Lnop_tab:  .byte 0x90,0,0,0,0,0,0,0, 0x66,0x90,0,0,0,0,0,0, 0x0F,0x1F,0x00,0,0,0,0,0, 0x0F,0x1F,0x40,0x00,0,0,0,0
            .byte 0x0F,0x1F,0x44,0x00,0x00,0,0,0, 0x66,0x0F,0x1F,0x44,0x00,0x00,0,0
            .byte 0x0F,0x1F,0x80,0x00,0x00,0x00,0x00,0, 0x0F,0x1F,0x84,0x00,0x00,0x00,0x00,0x00
.Lnorm_rcx: .byte 0x48,0x0F,0xBE,0xC8, 0x48,0x0F,0xBF,0xC8, 0x48,0x63,0xC8,0, 0x0F,0xB6,0xC8,0, 0x0F,0xB7,0xC8,0, 0x89,0xC1,0,0
.Lnorm_rax: .byte 0x48,0x0F,0xBE,0xC0, 0x48,0x0F,0xBF,0xC0, 0x48,0x63,0xC0,0, 0x0F,0xB6,0xC0,0, 0x0F,0xB7,0xC0,0, 0x89,0xC0,0,0
.Lnorm_len: .byte 4, 4, 3, 3, 3, 2
# Element load `rax <- [rsi]` / store `[rsi] <- rax` per type id (void..u64, f32, f64)
.Lld_rsi:
    .byte 0x48,0x8B,0x06,0, 0x48,0x8B,0x06,0, 0x0F,0xB6,0x06,0, 0x48,0x8B,0x06,0
    .byte 0x48,0x8B,0x06,0, 0x48,0x0F,0xBE,0x06, 0x48,0x0F,0xBF,0x06, 0x48,0x63,0x06,0
    .byte 0x0F,0xB6,0x06,0, 0x0F,0xB7,0x06,0, 0x8B,0x06,0,0, 0x48,0x8B,0x06,0
    .byte 0x8B,0x06,0,0, 0x48,0x8B,0x06,0
.Lld_rsi_len: .byte 3, 3, 3, 3, 3, 4, 4, 3, 3, 3, 2, 3, 2, 3
.Lst_rsi:
    .byte 0x48,0x89,0x06,0, 0x48,0x89,0x06,0, 0x88,0x06,0,0, 0x48,0x89,0x06,0
    .byte 0x48,0x89,0x06,0, 0x88,0x06,0,0, 0x66,0x89,0x06,0, 0x89,0x06,0,0
    .byte 0x88,0x06,0,0, 0x66,0x89,0x06,0, 0x89,0x06,0,0, 0x48,0x89,0x06,0
    .byte 0x89,0x06,0,0, 0x48,0x89,0x06,0
.Lst_rsi_len: .byte 3, 3, 2, 3, 3, 2, 3, 2, 2, 3, 2, 3, 2, 3
.Lsize_log:   .byte 0, 3, 0, 3, 3, 0, 1, 2, 0, 1, 2, 3, 2, 3

# SSE2 float machine-code snippets
.Lmb_f64_in:     .byte 0x66,0x48,0x0F,0x6E,0xC0, 0x66,0x48,0x0F,0x6E,0xC9
.Lmb_f64_out:    .byte 0x66,0x48,0x0F,0x7E,0xC0
.Lmb_f32_in:     .byte 0x66,0x0F,0x6E,0xC0, 0x66,0x0F,0x6E,0xC9
.Lmb_f32_out:    .byte 0x66,0x0F,0x7E,0xC0
.Lmb_fcmp_eq:    .byte 0x0F,0x94,0xC0, 0x0F,0x9B,0xC2, 0x20,0xD0, 0x0F,0xB6,0xC0
.Lmb_fcmp_neq:   .byte 0x0F,0x95,0xC0, 0x0F,0x9A,0xC2, 0x08,0xD0, 0x0F,0xB6,0xC0
.Lmb_si_f64:     .byte 0xF2,0x48,0x0F,0x2A,0xC0, 0x66,0x48,0x0F,0x7E,0xC0
.Lmb_si_f32:     .byte 0xF3,0x48,0x0F,0x2A,0xC0, 0x66,0x0F,0x7E,0xC0
.Lmb_f64_f32:    .byte 0x66,0x48,0x0F,0x6E,0xC0, 0xF2,0x0F,0x5A,0xC0, 0x66,0x0F,0x7E,0xC0
.Lmb_f32_f64:    .byte 0x66,0x0F,0x6E,0xC0, 0xF3,0x0F,0x5A,0xC0, 0x66,0x48,0x0F,0x7E,0xC0
.Lmb_edi_f32_f64:.byte 0x66,0x0F,0x6E,0xC7, 0xF3,0x0F,0x5A,0xC0, 0x66,0x48,0x0F,0x7E,0xC7
.Lmb_f32_to_x0:  .byte 0x66,0x0F,0x6E,0xC0, 0xF3,0x0F,0x5A,0xC0
.Lmb_f64_si:     .byte 0xF2,0x48,0x0F,0x2C,0xC0
.Lmb_u64_f64:
    .byte 0x48,0x85,0xC0, 0x79,0x17
    .byte 0x48,0x89,0xC2, 0x48,0xD1,0xE8, 0x83,0xE2,0x01, 0x48,0x09,0xD0
    .byte 0xF2,0x48,0x0F,0x2A,0xC0, 0xF2,0x0F,0x58,0xC0, 0xEB,0x05
    .byte 0xF2,0x48,0x0F,0x2A,0xC0, 0x66,0x48,0x0F,0x7E,0xC0
.Lmb_u64_f64_end:
.Lmb_u64_f32:
    .byte 0x48,0x85,0xC0, 0x79,0x17
    .byte 0x48,0x89,0xC2, 0x48,0xD1,0xE8, 0x83,0xE2,0x01, 0x48,0x09,0xD0
    .byte 0xF3,0x48,0x0F,0x2A,0xC0, 0xF3,0x0F,0x58,0xC0, 0xEB,0x05
    .byte 0xF3,0x48,0x0F,0x2A,0xC0, 0x66,0x0F,0x7E,0xC0
.Lmb_u64_f32_end:
.Lmb_f64_u64:
    .byte 0x48,0xB9,0x00,0x00,0x00,0x00,0x00,0x00,0xE0,0x43
    .byte 0x66,0x48,0x0F,0x6E,0xC9, 0x66,0x0F,0x2E,0xC1, 0x72,0x10
    .byte 0xF2,0x0F,0x5C,0xC1, 0xF2,0x48,0x0F,0x2C,0xC0, 0x48,0x0F,0xBA,0xF8,0x3F, 0xEB,0x05
    .byte 0xF2,0x48,0x0F,0x2C,0xC0
.Lmb_f64_u64_end:
.Lparam_modrm:  .byte 0xBD, 0xB5, 0x95, 0x8D, 0x85, 0x8D

# Canonical reg_id table: 0=r10, 1=r11, 2=r8, 3=r9, 4=rbx, 5=r12, 6=r13, 7=r14, 8=r15
.Lreg_r3:       .byte 2, 3, 0, 1, 3, 4, 5, 6, 7
.Lreg_hi:       .byte 1, 1, 1, 1, 0, 1, 1, 1, 1
.Lreg_hw:       .byte 10, 11, 8, 9, 3, 12, 13, 14, 15
# SysV ABI incoming param regs: rdi(7,0), rsi(6,0), rdx(2,0), rcx(1,0), r8(0,1), r9(1,1)
.p2align 2
.Lnarrow_rax:    .long 0xC0BE0F48, 0xC0BF0F48, 0xC06348, 0xC0B60F, 0xC0B70F, 0xC089  # i8 .. u32
.Labi_r3:       .byte 7, 6, 2, 1, 0, 1
.Labi_hw:       .byte 7, 6, 2, 1, 8, 9
.Labi_hi:       .byte 0, 0, 0, 0, 1, 1

# Allocation pools
.Lpool_leaf9:    .byte 0, 1, 2, 3, 4, 5, 6, 7, 8
.Lpool_leaf9_hi: .byte 0, 1, 4, 5, 6, 7, 8, 2, 3
.Lpool_leaf7:    .byte 0, 1, 4, 5, 6, 7, 8
.Lpool_nonleaf5: .byte 4, 5, 6, 7, 8
.Lpool_caller4:  .byte 0, 1, 2, 3

# Save the incoming stack above the outgoing argument area. The duplicated
# word keeps the stack aligned. A single pop rsp restores the exact original
# pointer without touching the integer or floating-point return registers.
.Lsysv_call_frame:
    mov r10, rsp
    and rsp, -16
    push r10
    push r10
.Lsysv_call_frame_end:

# Nested expressions may have pushed an odd number of words. Save the exact
# stack pointer above all 16 argument slots, outside the callee's shadow space.
.Lwin_call_frame:
    mov r11, rsp
    and rsp, -16
    sub rsp, 144
    mov qword ptr [rsp + 128], r11
.Lwin_call_frame_end:
.Lwin_call_restore:
    mov rsp, qword ptr [rsp + 128]
.Lwin_call_restore_end:
.Lwin_arg_loads:                             # mov rcx/rdx/r8/r9, [rsp + disp8]
    .byte 0x48, 0x8B, 0x4C, 0x24
    .byte 0x48, 0x8B, 0x54, 0x24
    .byte 0x4C, 0x8B, 0x44, 0x24
    .byte 0x4C, 0x8B, 0x4C, 0x24
.Lext_reg_rex:   .byte 0x48, 0x48, 0x48, 0x48, 0x4C, 0x4C
.Lext_reg_mod:   .byte 0x7C, 0x74, 0x54, 0x4C, 0x44, 0x4C

.Lcg_s_true:   .asciz "true"
.Lcg_s_false:  .asciz "false"
.Lcg_s_assert: .asciz "assertion failed"
.Lasm_dotbyte: .asciz ".byte "
.Lasm_s_nop:   .asciz "nop"
.Lasm_s_cli:   .asciz "cli"
.Lasm_s_sti:   .asciz "sti"
.Lasm_s_hlt:   .asciz "hlt"
.Lasm_s_pause: .asciz "pause"
.Lasm_s_ud2:   .asciz "ud2"
.Lasm_s_ret:   .asciz "ret"
.Lasm_s_iretq: .asciz "iretq"
.Lasm_s_sysc:  .asciz "syscall"
.Lasm_s_sysr:  .asciz "sysretq"
.Lasm_s_cpuid: .asciz "cpuid"
.Lasm_s_rdtsc: .asciz "rdtsc"
.Lasm_s_mf:    .asciz "mfence"
.Lasm_s_lf:    .asciz "lfence"
.Lasm_s_sf:    .asciz "sfence"
.Lasm_s_wb:    .asciz "wbinvd"
.Lasm_s_invd:  .asciz "invd"
.Lasm_s_cld:   .asciz "cld"
.Lasm_s_std:   .asciz "std"
.Lasm_s_int3:  .asciz "int3"
.Lasm_s_rdmsr: .asciz "rdmsr"
.Lasm_s_wrmsr: .asciz "wrmsr"
.Lasm_s_swpgs: .asciz "swapgs"
.Lasm_s_leave: .asciz "leave"
.Lcg_empty_cstr: .asciz ""
SEC_RELRO
.p2align 3
.Lasm_x64_tab:
    .quad .Lasm_s_nop;   .byte 1, 0x90, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_cli;   .byte 1, 0xFA, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_sti;   .byte 1, 0xFB, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_hlt;   .byte 1, 0xF4, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_pause; .byte 2, 0xF3, 0x90, 0, 0, 0, 0, 0
    .quad .Lasm_s_ud2;   .byte 2, 0x0F, 0x0B, 0, 0, 0, 0, 0
    .quad .Lasm_s_ret;   .byte 1, 0xC3, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_iretq; .byte 2, 0x48, 0xCF, 0, 0, 0, 0, 0
    .quad .Lasm_s_sysc;  .byte 2, 0x0F, 0x05, 0, 0, 0, 0, 0
    .quad .Lasm_s_sysr;  .byte 3, 0x48, 0x0F, 0x07, 0, 0, 0, 0
    .quad .Lasm_s_cpuid; .byte 4, 0x53, 0x0F, 0xA2, 0x5B, 0, 0, 0
    .quad .Lasm_s_rdtsc; .byte 2, 0x0F, 0x31, 0, 0, 0, 0, 0
    .quad .Lasm_s_mf;    .byte 3, 0x0F, 0xAE, 0xF0, 0, 0, 0, 0
    .quad .Lasm_s_lf;    .byte 3, 0x0F, 0xAE, 0xE8, 0, 0, 0, 0
    .quad .Lasm_s_sf;    .byte 3, 0x0F, 0xAE, 0xF8, 0, 0, 0, 0
    .quad .Lasm_s_wb;    .byte 2, 0x0F, 0x09, 0, 0, 0, 0, 0
    .quad .Lasm_s_invd;  .byte 2, 0x0F, 0x08, 0, 0, 0, 0, 0
    .quad .Lasm_s_cld;   .byte 1, 0xFC, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_std;   .byte 1, 0xFD, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_int3;  .byte 1, 0xCC, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_rdmsr; .byte 2, 0x0F, 0x32, 0, 0, 0, 0, 0
    .quad .Lasm_s_wrmsr; .byte 2, 0x0F, 0x30, 0, 0, 0, 0, 0
    .quad .Lasm_s_swpgs; .byte 3, 0x0F, 0x01, 0xF8, 0, 0, 0, 0
    .quad .Lasm_s_leave; .byte 1, 0xC9, 0, 0, 0, 0, 0, 0
    .quad 0, 0

SEC_RODATA
.Lx64_tramp_strext:
    .byte 0x4C, 0x8D, 0x05, 0xF4, 0xFF, 0xFF, 0xFF, 0xEB, 0x05
.Lx64_tramp_json:
    .byte 0x4C, 0x8D, 0x0D, 0xF4, 0xFF, 0xFF, 0xFF
.Lx64_tramp_regex:
    .byte 0x4C, 0x8D, 0x05, 0xEF, 0xFF, 0xFF, 0xFF
    .byte 0x4C, 0x8D, 0x0D, 0xED, 0xFF, 0xFF, 0xFF
.p2align 3
.Lx64_simd_str_blob:
.include "compiler/backend/x86_64/simd_str_blob.lz.inc"
.Lx64_simd_str_blob_end:
.p2align 3
.Lx64_json_blob:
.include "compiler/backend/x86_64/json_blob.lz.inc"
.Lx64_json_blob_end:
.p2align 3
.Lx64_regex_blob:
.include "compiler/backend/x86_64/regex_blob.lz.inc"
.Lx64_regex_blob_end:
.p2align 3
.Lx64_stdlib_ext_blob:
.include "compiler/backend/x86_64/stdlib_ext_blob.lz.inc"
.Lx64_stdlib_ext_blob_end:
.p2align 3
.Lx64_prod_ext_blob:
.include "compiler/backend/x86_64/prod_ext_blob.lz.inc"
.Lx64_prod_ext_blob_end:
.p2align 3
.Lx64_libc_ext_blob:
.include "compiler/backend/x86_64/libc_ext_blob.lz.inc"
.Lx64_libc_ext_blob_end:
.p2align 3
.Lx64_libc_ext_tab:
.include "compiler/backend/x86_64/libc_ext_tab_blob.inc"
# Thread block for builtins' errno: lea r8, [rsi + 16] or [rbx + 512]; mov [r8], r8
.Lrt_tls_rsi: .byte 0x4C, 0x8D, 0x46, 0x10, 0x4D, 0x89, 0x00, 0x0F, 0x1F, 0x00
.Lrt_tls_rbx: .byte 0x4C, 0x8D, 0x83, 0x00, 0x02, 0x00, 0x00, 0x4D, 0x89, 0x00
.Lx64_s_darwin:  .asciz "darwin"
.Lx64_s_freebsd: .asciz "freebsd"
.Lx64_s_linux:   .asciz "linux"
.Lx64_s_windows: .asciz "windows"
.Lx64_s_x86_64:  .asciz "x86_64"
.Lx64_s_tmp:     .asciz "/tmp"
.Lx64_s_tmpdir:  .asciz "TMPDIR"
.Lx64_s_wtmp:    .asciz "TMP"
.Lx64_s_wtemp:   .asciz "TEMP"
.Lx64_s_wuprof:  .asciz "USERPROFILE"
.Lx64_s_wdef:    .asciz "C:\\Windows\\Temp"

# os.tempDir() inline templates (#531)
.Lrt_tmp_posix_start:
    sub rsp, 48
.Ltmp_p_key:
    lea rdi, [rip + 0]
    mov rsi, rsp
    .byte 0xE8; .long 0
.Ltmp_p_env:
    cmp qword ptr [rsp], 0
    je .Ltmp_p_fb
    mov r9, qword ptr [rsp + 8]
    cmp byte ptr [r9], 0
    je .Ltmp_p_fb
    xor ecx, ecx
1:  cmp byte ptr [r9 + rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  mov r10, rcx
3:  cmp rcx, 1
    jbe 4f
    cmp byte ptr [r9 + rcx - 1], '/'
    jne 4f
    dec rcx
    jmp 3b
4:  cmp rcx, r10
    jne 5f
    mov rax, r9
    jmp 9f
5:  mov qword ptr [rsp + 16], r9
    mov qword ptr [rsp + 24], rcx
    lea rdi, [rcx + 1]
    .byte 0xE8; .long 0
.Ltmp_p_alloc:
    mov r9, qword ptr [rsp + 16]
    mov rcx, qword ptr [rsp + 24]
    xor edx, edx
6:  cmp rdx, rcx
    jae 7f
    mov r8b, byte ptr [r9 + rdx]
    mov byte ptr [rax + rdx], r8b
    inc rdx
    jmp 6b
7:  mov byte ptr [rax + rcx], 0
    jmp 9f
.Ltmp_p_fb:
.Ltmp_p_def:
    lea rax, [rip + 0]
9:  add rsp, 48
.Lrt_tmp_posix_end:

.Lrt_tmp_win_start:
    sub rsp, 48
.Ltmp_w_k1:
    lea rdi, [rip + 0]
    mov rsi, rsp
    .byte 0xE8; .long 0
.Ltmp_w_e1:
    cmp qword ptr [rsp], 0
    je 10f
    mov r9, qword ptr [rsp + 8]
    cmp byte ptr [r9], 0
    jne 20f
10:
.Ltmp_w_k2:
    lea rdi, [rip + 0]
    mov rsi, rsp
    .byte 0xE8; .long 0
.Ltmp_w_e2:
    cmp qword ptr [rsp], 0
    je 11f
    mov r9, qword ptr [rsp + 8]
    cmp byte ptr [r9], 0
    jne 20f
11:
.Ltmp_w_k3:
    lea rdi, [rip + 0]
    mov rsi, rsp
    .byte 0xE8; .long 0
.Ltmp_w_e3:
    cmp qword ptr [rsp], 0
    je 19f
    mov r9, qword ptr [rsp + 8]
    cmp byte ptr [r9], 0
    jne 20f
19:
.Ltmp_w_def:
    lea rax, [rip + 0]
    jmp 29f
20: xor ecx, ecx
21: cmp byte ptr [r9 + rcx], 0
    je 22f
    inc rcx
    jmp 21b
22: mov r10, rcx
23: cmp rcx, 1
    jbe 24f
    mov al, byte ptr [r9 + rcx - 1]
    cmp al, '\\'
    je 231f
    cmp al, '/'
    jne 24f
231: dec rcx
    jmp 23b
24: cmp rcx, r10
    jne 25f
    mov rax, r9
    jmp 29f
25: mov qword ptr [rsp + 16], r9
    mov qword ptr [rsp + 24], rcx
    lea rdi, [rcx + 1]
    .byte 0xE8; .long 0
.Ltmp_w_alloc:
    mov r9, qword ptr [rsp + 16]
    mov rcx, qword ptr [rsp + 24]
    xor edx, edx
26: cmp rdx, rcx
    jae 27f
    mov r8b, byte ptr [r9 + rdx]
    mov byte ptr [rax + rdx], r8b
    inc rdx
    jmp 26b
27: mov byte ptr [rax + rcx], 0
29: add rsp, 48
.Lrt_tmp_win_end:

# NaN-propagating, signed-zero-exact min/max templates matching ARM64 fmin/fmax (#114)
.Lmm_min_f64:
    ucomisd xmm0, xmm1
    jp 1f
    je 2f
    minsd xmm0, xmm1
    jmp 3f
1:  addsd xmm0, xmm1
    jmp 3f
2:  orpd xmm0, xmm1
3:
.Lmm_min_f64_end:
.Lmm_max_f64:
    ucomisd xmm0, xmm1
    jp 1f
    je 2f
    maxsd xmm0, xmm1
    jmp 3f
1:  addsd xmm0, xmm1
    jmp 3f
2:  andpd xmm0, xmm1
3:
.Lmm_max_f64_end:
.Lmm_min_f32:
    ucomiss xmm0, xmm1
    jp 1f
    je 2f
    minss xmm0, xmm1
    jmp 3f
1:  addss xmm0, xmm1
    jmp 3f
2:  orps xmm0, xmm1
3:
.Lmm_min_f32_end:
.Lmm_max_f32:
    ucomiss xmm0, xmm1
    jp 1f
    je 2f
    maxss xmm0, xmm1
    jmp 3f
1:  addss xmm0, xmm1
    jmp 3f
2:  andps xmm0, xmm1
3:
.Lmm_max_f32_end:
