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
    mov eax, r12d
    .byte 0x86, 0xe0                        # xchg al, ah (canonical encoding)
    mov word ptr [rsp + 50], ax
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
    mov eax, r12d
    .byte 0x86, 0xe0                        # xchg al, ah (canonical encoding)
    mov word ptr [rsp + 50], ax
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
    push rbx
    and rsp, -16; sub rsp, 32
    cmp rsi, 65535; jbe 1f
    mov esi, 65535
1:  .byte 0x48, 0x8D, 0x05; .long 0
.Lwrv_p_bss:
    mov r8, rax
    # Use the same size-based reservation as Linux and macOS. Even at
    # offset 0x3fff0 the last NUL fits in the 64 KiB tail.
    lea rdx, [rsi + 16]
    and rdx, -16
    lock xadd qword ptr [r8], rdx
    and edx, 0x3FFFF
    lea rbx, [r8 + rdx + 16]
    mov rcx, rdi; mov rdx, rbx; mov r8d, esi; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0
.Lwrv_p_rcv:
    movsxd rax, eax
    test rax, rax; jg 2f
    xor eax, eax
2:  mov byte ptr [rbx + rax], 0
    mov rax, rbx
    lea rsp, [rbp - 8]; pop rbx; pop rbp; ret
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
    mov eax, r12d
    .byte 0x86, 0xe0                        # xchg al, ah (canonical encoding)
    mov word ptr [rsp + 50], ax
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
    cmp r9, 16; jae 2f
    mov rax, -1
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

.Lwin_socket_bytes:
    xor eax, eax
    test rdx, rdx; jz 1f
    dec rax
    cmp rdx, 0x7fffffff; ja 1f              # WinSock takes a signed int length
    push rbp; mov rbp, rsp
    and rsp, -16; sub rsp, 32
    mov rcx, rdi; mov r8d, edx; mov rdx, rsi; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0
.Lwin_socket_bytes_call:
    movsxd rax, eax
    leave
1:
.Lwin_socket_bytes_end:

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
    .byte 0x86, 0xe0                        # xchg al, ah (canonical encoding)
    mov word ptr [rsp + 2], ax
    mov dword ptr [rsp + 4], r14d
    mov qword ptr [rsp + 8], 0
.endm

# Linux read(fd, stack, size) and the optional probe helper preserve rdx.
.Llin_read_drop:
    mov edx, esi
    sub rsp, rdx
    mov rsi, rsp
.Llin_read_drop_sys:
    xor rax, rax
    syscall
    add rsp, rdx
.Llin_read_drop_end:

# --tcp-spin auto. A queued read needs only one syscall. On EAGAIN
# check how recently this descriptor had to wait. An aligned timestamp
# is only a hint. Sharing or recycling a descriptor can affect the probe
# count, never the data, byte limit or blocking fallback.
.Ltcp_auto:
    test r10d, r10d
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
    test r10d, r10d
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
    push rbx; push r12; push r13; push r14; sub rsp, 32
    mov r13d, edi; mov r14d, esi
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
    test r13d, 0x10000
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
    xor esi, esi; xor edx, edx
    X64_NET_SYS \is_mac, 43, 30
    .if \is_mac
        MAC_NO_SIGPIPE \is_mac
    .endif
    ret
.L\pfx\()_ta_end:

.L\pfx\()_tc_start:
    push rbx; push r12; push r13; push r14; sub rsp, 32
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
    cmp rdx, 1; jge 1f; mov edx, 1
1:  cmp rdx, 65500; jle 2f; mov edx, 65500
2:
.L\pfx\()_rv_bss:
    .byte 0x4C, 0x8D, 0x05; .long 0         # lea r8, [rip + bss]
    lea rax, [rdx + 16]                     # align(maxBytes + 1, 16) including the NUL
    and rax, -16
    lock xadd qword ptr [r8], rax
    and eax, 0x3FFFF
    lea rsi, [r8 + rax + 16]                # 256 KiB ring + 64 KiB tail
.L\pfx\()_rv_read:
    .if \is_mac
        X64_NET_SYS \is_mac, 0, 3
    .else
        xor rax, rax
        syscall
    .endif
    test rax, rax; jns 4f
    xor eax, eax
4:  mov byte ptr [rsi + rax], 0
    mov rax, rsi
    ret
.L\pfx\()_rv_end:

.L\pfx\()_cl_start:
    X64_NET_SYS \is_mac, 3, 6
    ret
.L\pfx\()_cl_end:

.L\pfx\()_ub_start:
    push rbx; push r12; push r13; push r14; sub rsp, 32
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
    push rbx; push r12; push r13; push r14; sub rsp, 32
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

# Shrink-Wrap Helper & Multi-Core Work-Stealing Parallel `for..of` Runtime
# cg_tre_shape(rdi=body block idx) -> rax = the tail return of a body shaped
# `if (c) { ... } return x + f(...);` (the if without else), else 0
cg_tre_shape:
    xor eax, eax
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    cmp rcx, -1
    je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IF
    jne 9f
    cmp qword ptr [rcx + NODE_OFF_C], -1
    jne 9f
    movsxd rdx, dword ptr [rcx + NODE_OFF_NEXT]
    cmp rdx, -1
    je 9f
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_RETURN
    jne 9f
    test dword ptr [rdx + NODE_OFF_FLAGS], FLAG_TRE_RET
    jz 9f
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1
    jne 9f
    mov rcx, qword ptr [rdx + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    mov rax, rdx
9:  ret

# cg_inl_check(rdi=body block idx): for a shrink-wrapped additive tail-recursive function of one
# variable shaped `if (c) { return base; } return f(a) + f(b);`, mark the return so that f(a)
# runs as an inlined copy of the body in r12 (the variable) and r13 (its accumulator)
cg_inl_check:
    cmp qword ptr [rip + cg_sw_done], 0
    je 9f
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne 9f
    cmp qword ptr [rip + cg_cur_nparams], 1
    jne 9f
    call cg_tre_shape
    test rax, rax
    jz 9f
    mov rdx, rax
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1
    je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL
    jne 9f
    mov esi, dword ptr [rcx + NODE_OFF_SYM]
    cmp rsi, qword ptr [rip + cg_cur_fn_idx]
    jne 9f
    cmp dword ptr [rcx + NODE_OFF_EXTRA], 1
    jne 9f
    mov qword ptr [rip + cg_inl_ret], rdx
    or qword ptr [rip + cg_used_callee_mask], 6 # r12, r13
9:  ret

# cg_emit_inl_self(rdi=self call idx) -> the call's value in rax, computed by a copy of the
# function body: m = a; acc2 = 0; if (!c(m)) { do { acc2 += f(a(m)); m = b(m); } while (!c(m)); }
# rax = base(m) + acc2. The same nodes are emitted, so every check and trap location matches.
cg_emit_inl_self:
    push rbx
    push r12
    push r13
    push r14
    push r15
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call cg_emit_expr                       # a, with the caller's variable
    mov rcx, qword ptr [rip + cg_var_loc]
    mov ebx, dword ptr [rcx]
    mov dword ptr [rcx], 5                  # the variable now lives in r12
    mov edi, 12
    call cg_rax_take
    mov edi, 6
    xor esi, esi
    call emit_mov_reg_imm64                 # acc2 = 0
    mov qword ptr [rip + cg_rax_end], -1
    mov r14, qword ptr [rip + cg_fact_n]
    xor edi, edi
    call cg_fact_kill
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    call cg_emit_branch_if_false
    mov rcx, qword ptr [rip + g_code_buf]
    xor byte ptr [rcx + rax - 1], 1         # jump to base(m) when c(m) holds
    mov r15, rax
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    mov esi, 1
    call cg_fact_cond
    push qword ptr [rip + cg_tre_rot_off]
    push qword ptr [rip + cg_tre_rot_then]
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_tre_rot_off], rax
    mov qword ptr [rip + cg_tre_rot_then], -1
    mov qword ptr [rip + cg_tre_acc], 6
    mov qword ptr [rip + cg_inl_active], 1
    mov rdi, qword ptr [rip + cg_inl_ret]
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    call cg_emit_stmt
    mov rax, qword ptr [rip + cg_tre_rot_then]
    lea rcx, [r15 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax
    mov qword ptr [rip + cg_inl_active], 0
    mov qword ptr [rip + cg_tre_acc], TRE_ACC_REG
    pop qword ptr [rip + cg_tre_rot_then]
    pop qword ptr [rip + cg_tre_rot_off]
    mov rdi, r14
    call cg_fact_undo
    mov rcx, qword ptr [rip + cg_var_loc]
    mov dword ptr [rcx], ebx
    mov qword ptr [rip + cg_rax_end], -1
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# Emit the second byte of a near jump when a leading guard is false.
# rdi points to the comparison. Its result is bool, its operands use AUX.
cg_emit_guard_jcc:
    mov ecx, dword ptr [rdi + NODE_OFF_EXTRA]
    mov eax, dword ptr [rdi + NODE_OFF_AUX]
    mov edi, 0x85                            # == -> jne
    cmp ecx, TOK_EQ; je emit_u8
    sub eax, TY_U8
    cmp eax, TY_U64 - TY_U8
    jbe .Lguard_unsigned
    mov edi, 0x8D                            # signed < -> jge
    cmp ecx, TOK_LT; je emit_u8
    mov edi, 0x8F                            # signed <= -> jg
    jmp emit_u8
.Lguard_unsigned:
    mov edi, 0x83                            # unsigned < -> jae
    cmp ecx, TOK_LT; je emit_u8
    mov edi, 0x87                            # unsigned <= -> ja
    jmp emit_u8

# cg_try_emit_shrinkwrap(rdi=body_block_idx)
# Emits a zero-push early return guard when first stmt is `if (p0 <=|<|== imm8) { return p0|imm; }`.
cg_try_emit_shrinkwrap:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    push rdi                                # [rbp - 40] body block
    cmp rdi, -1; je .Lsw_ret
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r12, qword ptr [rax + NODE_OFF_A]   # first stmt
    cmp r12, -1; je .Lsw_ret
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IF
    jne .Lsw_ret
    cmp qword ptr [r12 + NODE_OFF_C], -1    # must have no else
    jne .Lsw_ret

    # Check condition: `NODE_BINARY(NODE_IDENT(var 0), <=|<|==, NODE_INT(imm8))`
    mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1; je .Lsw_ret
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY
    jne .Lsw_ret
    mov ebx, dword ptr [r13 + NODE_OFF_EXTRA]
    cmp ebx, TOK_LE; je .Lsw_op_ok
    cmp ebx, TOK_LT; je .Lsw_op_ok
    cmp ebx, TOK_EQ; jne .Lsw_ret
.Lsw_op_ok:
    mov rax, qword ptr [r13 + NODE_OFF_A]
    cmp rax, -1; je .Lsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lsw_ret
    cmp dword ptr [rax + NODE_OFF_SYM], 0   # param 0 (in rdi)
    jne .Lsw_ret
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1; je .Lsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lsw_ret
    mov r14, qword ptr [rax + NODE_OFF_A]   # imm value
    movsx rcx, r14b
    cmp rcx, r14
    jne .Lsw_ret                            # keep simple imm8

    # Check then-block: single stmt `NODE_RETURN(NODE_IDENT(0) or NODE_INT(imm))`
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rax + NODE_OFF_A]   # first stmt in then
    cmp rcx, -1; je .Lsw_ret
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_RETURN
    jne .Lsw_ret
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1 # single stmt only
    jne .Lsw_ret
    mov r12, qword ptr [rcx + NODE_OFF_A]   # return expr idx
    cmp r12, -1; je .Lsw_ret
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov edx, dword ptr [r12 + NODE_OFF_KIND]
    cmp edx, NODE_INT; je .Lsw_emit
    cmp edx, NODE_IDENT; jne .Lsw_ret
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lsw_ret

.Lsw_emit:
    mov qword ptr [rip + cg_sw_done], 1
    # Emit: cmp rdi, imm8 (48 83 FF <imm8>) -> j<inv_cc> .fall_to_prologue
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xFF; call emit_u8
    mov edi, r14d; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov rdi, r13; call cg_emit_guard_jcc
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32

    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_INT
    je .Lsw_ret_imm
    # mov rax, rdi (48 89 F8); ret (C3)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xF8; call emit_u8
    mov edi, 0xC3; call emit_u8
    jmp .Lsw_patch
.Lsw_ret_imm:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call emit_load_imm_rax
    mov edi, 0xC3; call emit_u8
.Lsw_patch:
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax
    cmp ebx, TOK_EQ
    je .Lsw_ret
    mov rdi, qword ptr [rbp - 40]
    mov esi, ebx
    mov rdx, r14
    mov rcx, r12
    call cg_sw_second

.Lsw_ret:
    mov r14, qword ptr [rbp - 32]
    mov r13, qword ptr [rbp - 24]
    mov r12, qword ptr [rbp - 16]
    mov rbx, qword ptr [rbp - 8]
    leave
    ret

# For pure f(n) = f(n-a) + f(n-b) above a signed threshold K, fold a
# bounded prefix into a position-independent lookup before the prologue.
# The guard already returned for n <= K. Both positive steps lead strictly
# backwards into either that base case or an earlier entry. Stop at the
# first overflow so runtime trap order and source locations stay intact.
.equ SW_PREFIX, 12                          # table + lookup fits a short jump
cg_sw_second:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx                            # K: n <= K takes the base case
    cmp esi, TOK_LT
    jne 1f
    dec r12
1:  mov r13, rcx
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne 9f
    cmp qword ptr [rip + cg_cur_nparams], 1
    jne 9f
    xor edi, edi
    call cg_var_type
    cmp eax, TY_I64
    jne 9f
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_tre_shape
    test rax, rax
    jz 9f
    mov rax, qword ptr [rax + NODE_OFF_A]   # f(n - c1) + f(n - c2)
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS
    jne 9f
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64
    jne 9f
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call cg_sw_self_minus
    mov r14, rax                            # c1
    pop rax
    test r14, r14
    jz 9f
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_sw_self_minus
    mov r15, rax                            # c2
    test r15, r15
    jz 9f
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INT
    jne 1f
    test dword ptr [r13 + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz 9f
1:  sub rsp, SW_PREFIX * 8
    xor ebx, ebx
.Lsw_fold:
    mov rax, rbx
    sub rax, r14
    call .Lsw_value
    mov rdx, rax
    mov rax, rbx
    sub rax, r15
    call .Lsw_value
    add rax, rdx
    jo .Lsw_emit_prefix
    mov qword ptr [rsp + rbx * 8], rax
    inc ebx
    cmp ebx, SW_PREFIX
    jb .Lsw_fold
.Lsw_emit_prefix:
    test ebx, ebx
    jz .Lsw_free
    mov edi, 0x48; call emit_u8
    mov edi, 0x81; call emit_u8
    mov edi, 0xFF; call emit_u8
    lea edi, [r12 + rbx]; call emit_u32    # cmp rdi, K + count
    mov edi, 0x7F; call emit_u8
    lea edi, [rbx * 8 + 12]; call emit_u8  # jg prologue
    mov edi, 0x48; call emit_u8
    mov edi, 0x8D; call emit_u8
    mov edi, 0x05; call emit_u8
    lea edi, [r12 * 8 + 3]
    neg edi; call emit_u32                 # lea rax, [rip + 5 - 8*(K+1)]
    mov edi, 0xF8048B48; call emit_u32     # mov rax, [rax + rdi*8]
    mov edi, 0xC3; call emit_u8
    mov rdi, rsp
    lea esi, [rbx * 8]
    call emit_bytes
    mov qword ptr [rip + cg_rax_end], -1
.Lsw_free:
    add rsp, SW_PREFIX * 8
    jmp 9f
.Lsw_value:
    test rax, rax
    js 1f
    mov rax, qword ptr [rsp + rax * 8 + 8] # skip return address
    ret
1:  lea rax, [rax + r12 + 1]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INT
    jne 2f
    mov rax, qword ptr [r13 + NODE_OFF_A]
2:  ret
9:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_sw_self_minus(rdi=expr idx) -> rax = c when the expression is `f(n - c)`, a call of the
# current function with its first variable minus a constant 1..64; else 0
cg_sw_self_minus:
    xor eax, eax
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_CALL
    jne 9f
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + cg_cur_fn_idx]
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], 1
    jne 9f
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_MINUS
    jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    cmp dword ptr [rcx + NODE_OFF_SYM], 0
    jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne 9f
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, 1
    jl 9f
    cmp rcx, 64
    jg 9f
    mov rax, rcx
9:  ret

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
    mov rax, rsi
    sub rax, rdi                # N = end_excl - start
    jg 1f
    xor eax, eax
    xor edx, edx
    ret
1:
    cmp rcx, -1
    je 11f
    cmp rax, 128                # tiny loops run inline with zero overhead
    jge 2f
    jmp 12f
11:
    cmp rax, 2                  # task-pool mode: parallelize if >= 2 tasks
    jge 2f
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
    mov eax, 204                        # SYS_SCHED_GETAFFINITY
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
    mov eax, 9                          # SYS_MMAP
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
    mov eax, 10                         # SYS_MPROTECT
    syscall
    mov rsi, r13
    shl rsi, 23
    add rsi, r15                        # stack top
    mov qword ptr [rsi - 8], r12        # pool_ptr
    mov qword ptr [rsi - 16], r13       # tid
    sub rsi, 16                         # child rsp (16B aligned)

    mov edi, 0x10F00                    # CLONE_VM|FS|FILES|SIGHAND|THREAD
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    mov eax, 56                         # SYS_CLONE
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
    mov rax, qword ptr [rsp + 0]
    mov qword ptr [r14 + 0], rax        # next_i = start (cache line 0)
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
    # total_chunks = (N + chunk_size - 1) / chunk_size
    mov rax, qword ptr [rsp + 40]
    lea rax, [rax + rbx - 1]
    xor edx, edx
    div rbx
45:
    mov qword ptr [r14 + 16], rbx       # chunk_size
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
    mov eax, 202                        # SYS_FUTEX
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
    mov eax, 202                        # SYS_FUTEX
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
    mov rbx, qword ptr [r14 + 16]       # chunk_size
    lock xadd qword ptr [r14 + 0], rbx  # atomic steal from cache line 0
    mov r15, qword ptr [r14 + 8]        # end_excl
    cmp rbx, r15
    jge 92f
    mov rsi, rbx
    add rsi, qword ptr [r14 + 16]       # my_end
    cmp rsi, r15
    cmovg rsi, r15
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
    mov eax, 202                        # SYS_FUTEX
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
    mov eax, 202                        # SYS_FUTEX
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

# cg_emit_par_binrec_wrapper(rdi=FnSym_ptr)
# Emits parallel entry stub + step_fn(v, &pair), then aligns and sets cg_cur_seq_off
cg_emit_par_binrec_wrapper:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, rdi                # FnSym ptr

    # Entry stub:
    #   lea rsi, [rip + step_disp32]   (48 8D 35 <disp32>)
    #   lea rdx, [rip + seq_disp32]    (48 8D 15 <disp32>)
    #   call __rt_par_binrec; ret
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x35; call emit_u8
    mov r13, qword ptr [rip + g_code_len]   # step_lea_off
    xor edi, edi; call emit_u32

    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x15; call emit_u8
    mov r14, qword ptr [rip + g_code_len]   # seq_lea_off
    xor edi, edi; call emit_u32

    mov edi, HELPER_PAR_BINREC
    mov esi, HBIT_PAR_BINREC | HBIT_PAR_FOR
    call emit_call_helper
    # rdx != 0 means a partial sum overflowed while combining results, in the + of the return
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_tre_shape
    mov rdi, rax
    call cg_set_loc
    mov edi, 0x48; call emit_u8
    mov edi, 0x85; call emit_u8
    mov edi, 0xD2; call emit_u8
    mov edi, 0x74
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap
    mov edi, 0xC3; call emit_u8             # ret

    # --- Emit step_fn(rdi=v, rsi=pair_ptr) -> eax(0=base in rdx, 1=split) ---
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r13], eax           # patch step_lea_off

    # Temporarily map var_id 0 -> rbx (reg_id 4) so cg_emit_expr evaluates e1, e2 using rbx
    mov rax, qword ptr [rip + cg_var_loc]
    mov dword ptr [rax], 4

    # push rbx (53); push r12 (41 54); mov rbx, rdi (48 89 FB); mov r12, rsi (49 89 F4)
    mov edi, 0x53; call emit_u8
    mov edi, 0x41; call emit_u8; mov edi, 0x54; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xFB; call emit_u8
    mov edi, 0x49; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xF4; call emit_u8

    # Locate stmt1 (NODE_IF) and stmt2 (NODE_RETURN)
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_B]   # body block
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15, qword ptr [rax + NODE_OFF_A]   # stmt1 idx (NODE_IF)
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]

    # Condition: cmp rbx, imm8 (48 83 FB <imm8>) -> j<inv> .split
    mov rax, qword ptr [r15 + NODE_OFF_A]   # cond binary
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, rax                            # comparison node
    mov rcx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rcx + NODE_OFF_A]   # imm8
    push rdx
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xFB; call emit_u8
    pop rdi; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov rdi, rbx; call cg_emit_guard_jcc
    mov rbx, qword ptr [rip + g_code_len]   # jcc_to_split_off
    xor edi, edi; call emit_u32

    # Base case: load base_val into rdx, return eax=0
    mov rax, qword ptr [r15 + NODE_OFF_B]   # then block
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]   # NODE_RETURN
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]   # base expr (var 0 or imm)
    call cg_emit_expr
    # mov rdx, rax (48 89 C2); xor eax, eax (31 C0); pop r12 (41 5C); pop rbx (5B); ret (C3)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x41; call emit_u8; mov edi, 0x5C; call emit_u8
    mov edi, 0x5B; call emit_u8; mov edi, 0xC3; call emit_u8

    # .split: patch jcc_to_split_off
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rbx + 4]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + rbx], eax

    # The split path only runs when the base-case condition is false
    mov r13, qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond

    # Locate stmt2's binary '+' -> LHS call arg (e1), RHS call arg (e2)
    movsxd rax, dword ptr [r15 + NODE_OFF_NEXT]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]   # NODE_BINARY '+'
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]   # call1 idx
    mov r15, qword ptr [rax + NODE_OFF_B]   # call2 idx

    # Eval e1 -> mov [r12 + 0], rax (49 89 04 24)
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0x49; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x04; call emit_u8; mov edi, 0x24; call emit_u8

    # Eval e2 -> mov [r12 + 8], rax (49 89 44 24 08)
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0x49; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x44; call emit_u8; mov edi, 0x24; call emit_u8; mov edi, 0x08; call emit_u8
    mov rdi, r13
    call cg_fact_undo

    # mov eax, 1 (B8 01 00 00 00); pop r12; pop rbx; ret
    mov edi, 0xB8; call emit_u8; mov edi, 1; call emit_u32
    mov edi, 0x41; call emit_u8; mov edi, 0x5C; call emit_u8
    mov edi, 0x5B; call emit_u8; mov edi, 0xC3; call emit_u8

    # Align sequential f_seq entry to 16 bytes & patch seq_lea_off
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_cur_seq_off], rax
    lea rcx, [r14 + 4]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r14], eax

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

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
    mov eax, 204                        # SYS_SCHED_GETAFFINITY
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
    mov eax, 9                          # SYS_MMAP
    syscall
    test rax, rax; js 40f
    mov r15, rax
    mov ebx, 1
29: cmp rbx, r14; jae 40f
    lea rdi, [rbx - 1]; shl rdi, 16; add rdi, r15
    mov esi, 4096; xor edx, edx
    mov eax, 10                         # SYS_MPROTECT guard page
    syscall
    mov rsi, rbx; shl rsi, 16; add rsi, r15
    mov qword ptr [rsi - 8], r12        # worker_fn
    mov qword ptr [rsi - 16], r13       # snap
    sub rsi, 16                         # child rsp (16B aligned)
    mov edi, 0x10F00                    # CLONE_VM|FS|FILES|SIGHAND|THREAD
    xor edx, edx; xor r10d, r10d; xor r8d, r8d
    mov eax, 56                         # SYS_CLONE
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
    mov eax, 60                         # SYS_EXIT (thread exit)
    syscall
.Lrt_par_accept_end:

# cg_emit_par_slice_dc_wrapper(rdi=FnSym ptr)
# Emits parallel entry stub + leaf part_fn, then aligns and sets cg_cur_seq_off for seq_fn.
cg_emit_par_slice_dc_wrapper:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 56                         # [rsp+0..24] j1,j2,j3,lea_part,lea_seq; +40 elem_shift

    mov r12, rdi
    # Determine elem_shift from param 0 type
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx eax, byte ptr [rax + NODE_OFF_TYPE]
    and eax, 15
    lea rcx, [rip + .Lsize_log]
    movzx eax, byte ptr [rcx + rax]
    mov qword ptr [rsp + 40], rax

    # Entry stub: if (lo < 0 || hi >= len || hi - lo < 1024) jmp seq_fn
    # test rdx, rdx (48 85 D2); js seq (0F 88 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xD2; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x88; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 0], rax
    xor edi, edi; call emit_u32
    # cmp rcx, rsi (48 39 F1); jge seq (0F 8D <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xF1; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x8D; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 8], rax
    xor edi, edi; call emit_u32
    # mov rax, rcx (48 89 C8); sub rax, rdx (48 29 D0); cmp rax, 1024 (48 3D 00 04 00 00); jl seq
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC8; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x29; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x3D; call emit_u8; mov edi, 1024; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x8C; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 16], rax
    xor edi, edi; call emit_u32
    # lea r8, [rip + part_fn] (4C 8D 05 <disp32>); lea r9, [rip + seq_fn] (4C 8D 0D <disp32>)
    mov edi, 0x4C; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 24], rax
    xor edi, edi; call emit_u32
    mov edi, 0x4C; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x0D; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 32], rax
    xor edi, edi; call emit_u32
    # mov r10d, elem_shift (41 BA <u32>); sub rsp, 8; call __rt_par_slice_dc; add rsp, 8; ret
    mov edi, 0x41; call emit_u8; mov edi, 0xBA; call emit_u8
    mov edi, dword ptr [rsp + 40]; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xEC; call emit_u8; mov edi, 8; call emit_u8
    mov edi, HELPER_PAR_SLICE_DC
    mov esi, HBIT_PAR_SLICE_DC | HBIT_PAR_FOR
    call emit_call_helper
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC4; call emit_u8; mov edi, 8; call emit_u8
    mov edi, 0xC3; call emit_u8

    # --- Emit leaf part_fn(rdi=xs_ptr, rsi=xs_len, rdx=lo, rcx=hi) -> rax=mid ---
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov r9, qword ptr [rsp + 24]
    lea rcx, [r9 + 4]; sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r9], eax

    call cg_facts_reset
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax                            # NODE_FN ptr
    mov qword ptr [rip + cg_cur_fn_node], r13
    mov qword ptr [rip + cg_cur_nparams], 3
    mov qword ptr [rip + cg_cur_tre_kind], 0
    mov qword ptr [rip + cg_tail_void_stmt], -1
    mov qword ptr [rip + cg_par_acc_id], -1
    mov qword ptr [rip + cg_void_sw_done], 0
    mov qword ptr [rip + cg_sw_done], 0
    mov qword ptr [rip + cg_inl_ret], 0
    mov qword ptr [rip + cg_tre_add_ret], 0
    mov qword ptr [rip + cg_used_callee_mask], 0
    mov qword ptr [rip + cg_has_frame], 0
    mov qword ptr [rip + cg_cur_fn_has_drop], 0
    mov qword ptr [rip + cg_pad_rsp], 0
    mov qword ptr [rip + cg_str_mark_slots], 0
    mov qword ptr [rip + cg_str_mark_off], 0
    mov qword ptr [rip + cg_str_active], 0
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    mov rcx, qword ptr [rip + g_par_sdc_split]
    mov rax, qword ptr [rcx + rax * 8]
    mov qword ptr [rip + cg_sdc_stop_stmt], rax

    # Allocate all vars in leaf9 pool (zero calls inside partition phase)
    movzx r14d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d; xor r9d, r9d; xor r11d, r11d
    lea rbx, [rip + .Lpool_leaf9]
    mov r10, qword ptr [rip + cg_var_loc]
.Lpfs_av:
    cmp r8d, r14d; jae .Lpfs_av_done
    cmp r11d, 9; jae .Lpfs_spill
    movzx eax, byte ptr [rbx + r11]
    inc r11d
    mov dword ptr [r10 + r8 * 4], eax
    cmp eax, 4; jb .Lpfs_anext
    sub eax, 4
    mov rdx, 1; mov ecx, eax; shl rdx, cl
    or qword ptr [rip + cg_used_callee_mask], rdx
    jmp .Lpfs_anext
.Lpfs_spill:
    add r9d, 8; mov eax, r9d; neg eax
    mov dword ptr [r10 + r8 * 4], eax
.Lpfs_anext:
    inc r8d; jmp .Lpfs_av
.Lpfs_av_done:
    # Push used callee-saved regs + optional frame
    xor r10d, r10d; xor ebx, ebx
.Lpfs_push:
    cmp ebx, 5; jae .Lpfs_frame
    mov rax, qword ptr [rip + cg_used_callee_mask]
    bt rax, rbx; jnc 1f
    push r9; push r10
    lea edi, [ebx + 4]; call emit_push_reg
    pop r10; pop r9
    inc r10d
1:  inc ebx; jmp .Lpfs_push
.Lpfs_frame:
    test r9d, r9d; jz .Lpfs_params
    mov qword ptr [rip + cg_has_frame], 1
    push r9; push r10
    mov edi, 0x55; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE5; call emit_u8
    pop r10; pop r9
    inc r10d
    add r9d, 15; and r9d, -16
    test r10d, 1; jnz 2f
    add r9d, 8
2:  mov qword ptr [rip + cg_frame_bytes], r9
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xEC; call emit_u8
    mov edi, r9d; call emit_u32
.Lpfs_params:
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx
.Lpfs_pl:
    cmp r14, -1; je .Lpfs_body
    cmp ebx, 6; jae .Lpfs_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, ebx
    call cg_copy_abi_param
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 3f
    cmp ecx, TY_ARRAY_BASE; jae 3f
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi; mov esi, ebx
    call cg_copy_abi_param
    inc ebx
3:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lpfs_pl
.Lpfs_body:
    # Emit partition statements S1 .. S_{k-3} (stopping at cg_sdc_stop_stmt)
    mov rax, qword ptr [r13 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]   # S0
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT] # S1
    call cg_emit_stmts
    mov qword ptr [rip + cg_sdc_stop_stmt], -1
    # Return mid_sym in RAX
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    mov rcx, qword ptr [rip + g_par_sdc_mid]
    mov edi, dword ptr [rcx + rax * 8]
    call cg_load_var_rax
    call cg_emit_epilogue
    call cg_flush_traps
    call cg_facts_reset

    # Align sequential seq_fn entry to 16 bytes & patch j1, j2, j3, lea_seq
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_cur_seq_off], rax
    mov r8, qword ptr [rip + g_code_buf]
    mov r9, qword ptr [rsp + 0];  lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rsp + 8];  lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rsp + 16]; lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rsp + 32]; lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx

    add rsp, 56
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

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

SEC_RODATA
.Lfc_swap_tab:  .byte TOK_EQ, TOK_NEQ, TOK_GT, TOK_GE, TOK_LT, TOK_LE
.Lfc_inv_tab:   .byte TOK_NEQ, TOK_EQ, TOK_GE, TOK_GT, TOK_LE, TOK_LT
.Lcg_main:      .asciz "main"
.Lcg_s_x86_64:  .ascii "x86_64"
.Lcg_no_main:   .asciz "error[E0302]: missing entry point function 'main'\n  caused by: executable targets require either 'function main()' or top-level statements\n  help / what you can do: add 'function main() { ... }' to your source file\n"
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

.Lcg_ext_err:
    .asciz "error[E0501]: extern \"C\" calls require object output (--obj or --target linux-kernel)\n  caused by: static ELF64 mode has no dynamic linker to resolve foreign symbols\n  help / what you can do: compile an object file with 'luma build --obj file.lm -o file.o' and link with 'cc file.o -l<lib>'\n"
.Lcg_kern_print_err:
    .asciz "error[E0501]: print/println cannot be used with freestanding --target linux-kernel\n  caused by: kernel object files cannot invoke Linux userspace write syscalls\n  help / what you can do: remove print/println for '--target linux-kernel', or use '--obj' for hosted Linux C linking\n"
.Lcg_net_err:
    .asciz "error[E0501]: built-in 'net' module requires a hosted OS target\n  caused by: freestanding targets cannot use OS socket calls\n  help / what you can do: build for a supported desktop OS or use --obj for hosted Linux x86-64 linking\n"
.Lcg_s_true:   .asciz "true"
.Lcg_s_false:  .asciz "false"
.Lcg_s_assert: .asciz "assertion failed"
.Lcg_asm_err:  .asciz "error[E0501]: unknown or unsupported inline asm instruction for x86_64\n  help / what you can do: use supported instructions (nop, cli, sti, hlt, pause, mfence, lfence, sfence, cpuid, rdtsc, syscall, sysretq, iretq, ud2, wbinvd, invd, cld, std, int3, rdmsr, wrmsr, swapgs, ret, or .byte 0xNN)\n"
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
    .quad .Lasm_s_cpuid; .byte 2, 0x0F, 0xA2, 0, 0, 0, 0, 0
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
.Lx64_s_darwin:  .asciz "darwin"
.Lx64_s_freebsd: .asciz "freebsd"
.Lx64_s_linux:   .asciz "linux"
.Lx64_s_windows: .asciz "windows"
.Lx64_s_x86_64:  .asciz "x86_64"
.Lx64_s_tmp:     .asciz "/tmp"
