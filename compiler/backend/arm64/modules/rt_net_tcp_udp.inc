# compiler/backend/arm64/modules/rt_net_tcp_udp.inc — Runtime: str_eq & TCP/UDP sockets
    # --- HELPER_STR_EQ(x0=s1, x1=s2) -> x0=0/1 ---
    bt rbx, HELPER_MAP_SET;    jc 20f
    bt rbx, HELPER_MAP_GET;    jc 20f
    bt rbx, HELPER_MAP_REMOVE; jnc 21f
20: bts rbx, HELPER_STR_EQ
    mov qword ptr [rip + g_used_helpers], rbx
21: test rbx, HBIT_STR_EQ
    jz .Larh_p4
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    # Fast pointer equality + page-safe 16-byte NEON comparison (#659)
    WORDS
    .long 0xEB01001F         # cmp x0, x1
    .long 0x54000400         # b.eq ret_1 (+0x80)
    # page_check (+0x08):
    .long 0x92402C09         # and x9, x0, #0xfff
    .long 0x92402C2A         # and x10, x1, #0xfff
    .long 0xEB0A013F         # cmp x9, x10
    .long 0x9A8A8129         # csel x9, x9, x10, hi
    .long 0xD282000A         # mov x10, #0x1000
    .long 0xCB090149         # sub x9, x10, x9
    .long 0xD344FD29         # lsr x9, x9, #4
    .long 0xB40001A9         # cbz x9, byte_step (+0x34)
    # vec_loop (+0x28):
    .long 0x3DC00000         # ldr q0, [x0]
    .long 0x3DC00021         # ldr q1, [x1]
    .long 0x6E218C02         # cmeq v2.16b, v0.16b, v1.16b
    .long 0x4E201C42         # and v2.16b, v2.16b, v0.16b
    .long 0x6E31A843         # uminv b3, v2.16b
    .long 0x0E013C6A         # umov w10, v3.b[0]
    .long 0x3400018A         # cbz w10, byte_tail (+0x30)
    .long 0x91004000         # add x0, x0, #16
    .long 0x91004021         # add x1, x1, #16
    .long 0xF1000529         # subs x9, x9, #1
    .long 0x54FFFEC1         # b.ne vec_loop (-0x28)
    .long 0x17FFFFED         # b page_check (-0x4c)
    # byte_step (+0x58):
    .long 0x38401402         # ldrb w2, [x0], #1
    .long 0x38401423         # ldrb w3, [x1], #1
    .long 0x6B03005F         # cmp w2, w3
    .long 0x54000141         # b.ne ret_0 (+0x28)
    .long 0x340000E2         # cbz w2, ret_1 (+0x1c)
    .long 0x17FFFFE7         # b page_check (-0x64)
    # byte_tail (+0x70):
    .long 0x38401402         # ldrb w2, [x0], #1
    .long 0x38401423         # ldrb w3, [x1], #1
    .long 0x6B03005F         # cmp w2, w3
    .long 0x54000081         # b.ne ret_0 (+0x10)
    .long 0x35FFFF82         # cbnz w2, byte_tail (-0x10)
    # ret_1 (+0x84):
    .long 0xD2800020         # mov x0, #1
    .long 0xD65F03C0         # ret
    # ret_0 (+0x8c):
    .long 0xD2800000         # mov x0, #0
    .long 0xD65F03C0         # ret
    WORDS_END

.Larh_p4:
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_WAIT
    jz .Larh_poll_done
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_WAIT * 8], rax
    # Both arguments must fit a nonnegative signed int.
    WORD_PAIR 0xAA010009, 0xD35FFD29  # orr x9, x0, x1 ; lsr x9, x9, #31
    call a64_cbnz_x9; mov r13, rax
    WORDS
    .long 0xB81E0FE0         # str w0, [sp, #-32]!
    .long 0x52800029         # mov w9, #1
    .long 0xB90007E9         # str w9, [sp, #4]
    .long 0x910003E0         # mov x0, sp
    .long 0xAA0103E2         # mov x2, x1
    .long 0xD2800021         # mov x1, #1
    WORDS_END
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 11f
    # Linux ppoll takes a timespec in seconds and nanoseconds.
    WORDS
    .long 0xD2807D09         # mov x9, #1000
    .long 0x9AC9084A         # udiv x10, x2, x9
    .long 0x9B09894B         # msub x11, x10, x9, x2
    .long 0x9B097D6B         # mul x11, x11, x9
    .long 0x9B097D6B         # mul x11, x11, x9
    .long 0xA900AFEA         # stp x10, x11, [sp, #8]
    .long 0x910023E2         # add x2, sp, #8
    .long 0xD2800003         # mov x3, #0
    .long 0xD2800104         # mov x4, #8
    WORDS_END
1:  mov edi, 73; mov esi, 417; call a64_emit_syscall_checked # Linux ppoll / Darwin SYS_poll_nocancel
    jmp 12f
11: mov edi, 73; mov esi, 209; call a64_emit_syscall_checked # FreeBSD SYS_poll = 209
12:
    WORD_PAIR 0x79400FE9, 0x910083FF  # ldrh w9, [sp, #6] ; add sp, sp, #32
    WORD_PAIR 0x721B013F, 0x54000040  # tst w9, #0x20 ; b.eq done (no POLLNVAL)
    mov rdi, r13; call a64_patch_b19_here
    WORD_PAIR 0x92800000, 0xD65F03C0  # mov x0, #-1 ; ret
.Larh_poll_done:
    test rbx, HBIT_NET_TCP_CONNECT | HBIT_NET_UDP_SENDTO
    jz 1f
    or rbx, HBIT_NET_PARSE_IPV4
1:  test rbx, HBIT_NET_PARSE_IPV4
    jz .Larh_net_tl
    # --- HELPER_NET_PARSE_IPV4(x0=cstr) -> x0=u32_net_order ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_PARSE_IPV4 * 8], rax
    WORD_PAIR 0xD2800001, 0xD2800002  # x1 = 0 (res) ; x2 = 0 (cur)
    WORD_PAIR 0xD2800003, 0xD2800145  # x3 = 0 (shift) ; x5 = 10
    mov r13, qword ptr [rip + g_code_len]   # loop
    mov edi, 0x38401404; call a64_emit32    # ldrb w4, [x0], #1
    mov edi, 4; call a64_emit_cbz_ph        # cbz x4, done
    mov r14, rax
    mov edi, 0xF100B89F; call a64_word_b_ne    # cmp x4, #46 ('.') ; b.ne not_dot
    mov r15, rax
    WORDS
    .long 0x92401C42         # and x2, x2, #0xFF
    .long 0x9AC32042         # lsl x2, x2, x3
    .long 0xAA020021         # orr x1, x1, x2
    .long 0x91002063         # add x3, x3, #8
    .long 0xD2800002         # mov x2, #0
    WORDS_END
    call a64_emit_b_ph
    call a64_patch_b26_r13
    mov edi, r15d; call a64_patch_b19_here
    WORD_PAIR 0xD100C084, 0xF100249F  # sub x4, x4, #'0' ; cmp x4, #9
    call a64_b_hi      # b.hi loop
    call a64_patch_b19_r13
    mov edi, 0x9B051042; call a64_word_b_to_r13    # madd x2, x2, x5, x4
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0x92401C42, 0x9AC32042  # and x2, x2, #0xFF ; lsl x2, x2, x3
    WORD_PAIR 0xAA020020, 0xD65F03C0  # orr x0, x1, x2 ; ret

.Larh_net_tl:
    test rbx, HBIT_NET_TCP_LISTEN
    jz .Larh_net_ta
    # --- HELPER_NET_TCP_LISTEN(x0=port, x1=ip_net, x2=reuse) -> x0=fd ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_LISTEN * 8], rax
    WORDS
    .long 0xD29FFFE9         # mov x9, #65535
    .long 0xEB09001F         # cmp x0, x9
    .long 0x54000069         # b.ls +12 (valid port 0..65535)
    .long 0x928002A0         # mov x0, #-22 (-EINVAL)
    .long 0xD65F03C0         # ret
    WORDS_END
    call a64_emit_net_pro
    WORDS
    .long 0xAA0003F4         # mov x20, x0 (port)
    .long 0xAA0103F5         # mov x21, x1 (ip_net)
    .long 0xAA0203F6         # mov x22, x2 (reuse flag)
    .long 0xD2800040         # x0 = AF_INET (2)
    .long 0xD2800021         # x1 = SOCK_STREAM (1)
    .long 0xD2800002         # x2 = 0
    WORDS_END
    mov edi, 198; mov esi, 97; call a64_syscall_or  # cmp x0, #0 ; b.lt err1
    mov r13, rax
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (fd)
    # setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, 4)
    mov edi, 0xD2800029; call a64_emit32    # x9 = 1
    mov edi, 0xB90013E9; call a64_emit32    # str w9, [sp, #16]
    call a64_mov_x0_x19    # x0 = fd
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    WORD_PAIR 0xD2800021, 0xD2800042  # SOL_SOCKET = 1 ; SO_REUSEADDR = 2
    jmp 2f
1:  mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 0xD2800082; call a64_emit32    # SO_REUSEADDR = 4
2:
    WORD_PAIR 0x910043E3, 0xD2800084  # add x3, sp, #16 ; x4 = 4
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    # Optional SO_REUSEPORT when x22 != 0 (passed via dedicated register, #555)
    mov edi, 22; call a64_emit_cbz_ph       # cbz x22, skip_reuseport
    mov r15, rax
    call a64_mov_x0_x19    # x0 = fd
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 3f
    WORD_PAIR 0xD2800021, 0xD28001E2  # SOL_SOCKET = 1 ; SO_REUSEPORT = 15
    jmp 4f
3:  mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 0xD2804002; call a64_emit32    # SO_REUSEPORT = 0x200
4:
    WORD_PAIR 0x910043E3, 0xD2800084  # add x3, sp, #16 ; x4 = 4
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    mov edi, r15d; call a64_patch_b19_here
    # setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, 4) once on listening socket
    WORDS
    .long 0xAA1303E0         # x0 = fd
    .long 0xD28000C1         # x1 = 6 (IPPROTO_TCP)
    .long 0xD2800022         # x2 = 1 (TCP_NODELAY)
    .long 0x910043E3         # add x3, sp, #16
    .long 0xD2800084         # x4 = 4
    WORDS_END
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    # bind(fd, sp, 16)
    call a64_emit_pack_sa
    WORD_PAIR 0xAA1303E0, 0x910003E1  # mov x1, sp
    mov edi, 0xD2800202; call a64_emit32  # x2 = 16
    mov edi, 200; mov esi, 104; call a64_syscall_or  # b.lt err_close
    mov r14, rax
    # listen(fd, 4096)
    WORD_PAIR 0xAA1303E0, 0xD2820001  # x1 = 4096
    mov edi, 201; mov esi, 106; call a64_syscall_or  # b.lt err_close
    mov r15, rax
    call a64_emit_mac_ign_sigpipe     # macOS: ignore SIGPIPE once via sigaction (#46)
    call a64_mov_x0_x19    # x0 = fd
    call a64_emit_b_ph
    push rax                                # ok jump
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19_here
    WORD_PAIR 0xAA0003F6, 0xAA1303E0  # x22 = err ; x0 = fd
    call a64_close
    mov edi, 0xAA1603E0; call a64_emit32    # x0 = err
    pop rax
    mov edi, eax; call a64_patch_b26_here
    mov edi, r13d; call a64_patch_b19_here
    call a64_emit_net_epi

.Larh_net_ta:
    test rbx, HBIT_NET_TCP_ACCEPT
    jz .Larh_net_tc
    # --- HELPER_NET_TCP_ACCEPT(x0=srv) -> x0=cli (inherits TCP_NODELAY from listener) ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_ACCEPT * 8], rax
    WORD_PAIR 0xD2800001, 0xD2800002  # x1 = 0 ; x2 = 0
    mov edi, 202; mov esi, 30; call a64_emit_syscall_checked # Linux accept / Darwin accept_nocancel (#404) / FreeBSD accept
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 2f
1:  mov edi, 0xF100001F; call a64_word_b_lt     # cmp x0, #0 ; b.lt ta_done (skip post-work on EAGAIN/error)
    mov r13, rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 10f
    call a64_emit_mac_ign_sigpipe               # macOS: 0 syscalls after tcpListen / 1st accept
    jmp 11f
10: call a64_emit_no_sigpipe                    # FreeBSD: SO_NOSIGPIPE
11: # macOS and FreeBSD copy O_NONBLOCK from the listener; clear it so accepted sockets block like Linux (#633).
    # Elide fcntl completely when setNonBlocking/epoll is unused (listener is guaranteed blocking).
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_EPOLL
    jz 12f
    WORDS
    .long 0xA9BF7FE0         # stp x0, xzr, [sp, #-16]!
    .long 0xD2800061         # mov x1, #3 (F_GETFL)
    .long 0xD2800002         # mov x2, #0
    WORDS_END
    mov esi, 92
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 13f
    mov esi, 406                                # Darwin SYS_fcntl_nocancel
13: xor edi, edi; call a64_syscall_or           # fcntl(fd, F_GETFL, 0) ; cmp x0, #0 ; b.lt ta_restore
    mov r14, rax
    mov edi, 0xF27E001F; call a64_emit32        # tst x0, #4 (BSD/Darwin O_NONBLOCK)
    call a64_b_eq; mov r15, rax                 # b.eq ta_restore (already blocking)
    WORDS
    .long 0x927DF802         # and x2, x0, #~4 (clear O_NONBLOCK)
    .long 0xF94003E0         # ldr x0, [sp]
    .long 0xD2800081         # mov x1, #4 (F_SETFL)
    WORDS_END
    mov esi, 92
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 14f
    mov esi, 406                                # Darwin SYS_fcntl_nocancel
14: xor edi, edi; call a64_emit_syscall         # fcntl(fd, F_SETFL, flags & ~O_NONBLOCK); x0 restored below
    mov edi, r14d; call a64_patch_b19_here
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 0xA8C17FE0; call a64_emit32        # ldp x0, xzr, [sp], #16
12: mov edi, r13d; call a64_patch_b19_here
2:  call a64_ret    # ret

.Larh_net_tc:
    test rbx, HBIT_NET_TCP_CONNECT
    jz .Larh_net_sn
    # --- HELPER_NET_TCP_CONNECT(x0=ip_str, x1=port) -> x0=fd ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_CONNECT * 8], rax
    WORDS
    .long 0xD29FFFE9         # mov x9, #65535
    .long 0xEB09003F         # cmp x1, x9
    .long 0x54000069         # b.ls +12 (valid port 0..65535)
    .long 0x928002A0         # mov x0, #-22 (-EINVAL)
    .long 0xD65F03C0         # ret
    WORDS_END
    call a64_emit_net_pro
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (port)
    mov edi, HELPER_NET_PARSE_IPV4; mov esi, HBIT_NET_PARSE_IPV4; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F5, 0xD2800040  # mov x21, x0 (ip_net) ; AF_INET
    WORD_PAIR 0xD2800021, 0xD2800002  # SOCK_STREAM
    mov edi, 198; mov esi, 97; call a64_syscall_or  # b.lt err1
    mov r13, rax
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd
    call a64_emit_pack_sa
    WORD_PAIR 0xAA1303E0, 0x910003E1
    mov edi, 0xD2800202; call a64_emit32
    mov edi, 203; mov esi, 98
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 1f
    mov esi, 409                              # Darwin SYS_connect_nocancel
1:  call a64_syscall_or  # b.lt err_close
    mov r14, rax
    WORDS
    .long 0xD2800029
    .long 0xB90013E9
    .long 0xAA1303E0
    .long 0xD28000C1         # IPPROTO_TCP
    .long 0xD2800022         # TCP_NODELAY
    .long 0x910043E3
    .long 0xD2800084
    WORDS_END
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    call a64_mov_x0_x19
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 2f
    call a64_emit_mac_ign_sigpipe             # macOS: ignore SIGPIPE once (0 syscalls after 1st)
    jmp 3f
2:  call a64_emit_no_sigpipe
3:  call a64_emit_b_ph
    mov r15, rax
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xAA0003F6, 0xAA1303E0  # x22 = err
    call a64_close
    mov edi, 0xAA1603E0; call a64_emit32
    mov edi, r15d; call a64_patch_b26_here
    mov edi, r13d; call a64_patch_b19_here
    call a64_emit_net_epi

.Larh_net_sn:
    test rbx, HBIT_NET_SEND
    jz .Larh_net_rv
    # --- HELPER_NET_SEND(x0=fd, x1=cstr) -> x0=sent ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_SEND * 8], rax
    # Compact prologue (no unused 32B scratch frame)
    WORDS
    .long 0xA9BD7BFD         # stp x29, x30, [sp, #-48]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xAA0003F3         # x19 = fd
    .long 0xAA0103F4         # x20 = ptr
    .long 0xD2800016         # x22 = 0 (total)
    # 16-byte NEON strlen via HELPER_STR_LEN!
    .long 0xAA1403E0         # mov x0, x20
    WORDS_END
    mov edi, HELPER_STR_LEN; call a64_helper_direct
    mov edi, 0xAA0003F5; call a64_word_cbz_x21    # mov x21, x0 (len) ; if len == 0 -> ret 0
    mov r15, rax
    mov r13, qword ptr [rip + g_code_len]   # write loop
    WORD_PAIR 0xAA1303E0, 0xAA1403E1  # x0 = fd ; x1 = ptr
    mov edi, 0xAA1503E2; call a64_emit32  # x2 = rem
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 10f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
    mov edi, 3; mov esi, 0x20000; call a64_mov_imm64 # FreeBSD MSG_NOSIGNAL
    WORD_PAIR 0xD2800004, 0xD2800005  # mov x4, #0 ; mov x5, #0
    mov edi, 206; mov esi, 133; call a64_emit_syscall_checked # FreeBSD sendto
    jmp 11f
10: mov edi, 3; mov esi, 0x4000; call a64_mov_imm64 # Linux MSG_NOSIGNAL
    WORD_PAIR 0xD2800004, 0xD2800005  # mov x4, #0 ; mov x5, #0
1:  mov edi, 206; mov esi, 4; call a64_emit_syscall_checked  # Linux sendto / Darwin write
11: mov edi, 0xB100101F; call a64_emit32        # cmn x0, #4 (-EINTR, #660)
    call a64_b_eq
    call a64_patch_b19_r13                      # retry write on EINTR
    mov edi, 0xF100001F; call a64_word_b_le    # cmp x0, #0 ; b.le wr_err
    mov r14, rax
    WORD_PAIR 0x8B0002D6, 0xCB0002B5  # add x22, x22, x0 ; sub x21, x21, x0
    call a64_cbz_x21       # fast exit when full write succeeded!
    push rax
    mov edi, 0x8B000294; call a64_emit32    # add x20, x20, x0
    mov edi, r13d; call a64_emit_b_to
    pop rax
    mov edi, eax; call a64_patch_b19_here
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 0xAA1603E0; call a64_word_b    # x0 = total
    push rax
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 22; call a64_emit_cbz_ph       # if total == 0, keep err in x0
    mov r13, rax
    mov edi, 0xAA1603E0; call a64_emit32
    mov edi, r13d; call a64_patch_b19_here
    pop rax
    mov edi, eax; call a64_patch_b26_here
    WORD_PAIR 0xA9425BF5, 0xA94153F3  # ldp x21, x22, [sp, #32] ; ldp x19, x20, [sp, #16]
    WORD_PAIR 0xA8C37BFD, 0xD65F03C0  # ldp x29, x30, [sp], #48 ; ret

.Larh_net_rv:
    test rbx, HBIT_NET_RECV
    jz .Larh_net_cl
    # --- HELPER_NET_RECV(x0=fd, x1=maxBytes) -> x0=cstr (uses 64 KiB RW .bss ring, leaf+branchless) ---
    cmp qword ptr [rip + g_bss_size], 0x10000
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x10000
1:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_RECV * 8], rax
    WORDS
    .long 0xA9BE53F3         # stp x19, x20, [sp, #-32]!
    .long 0xA9015BF5         # stp x21, x22, [sp, #16]
    .long 0xAA0003F3         # x19 = fd
    .long 0xD2800029         # x9 = 1
    .long 0xF100043F         # cmp x1, #1
    .long 0x9A89A034         # csel x20, x1, x9, ge
    WORDS_END
    mov edi, 9; mov esi, 65500; call a64_mov_imm64
    WORD_PAIR 0xEB09029F, 0x9A89D294  # cmp x20, x9 ; csel x20, x20, x9, le
    # adrp x21, bss_page (patched with PATCH_BSS)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000015; call a64_emit32
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORD_PAIR 0xF94002B6, 0x8B1402C9  # ldr x22, [x21] (cursor) ; add x9, x22, x20
    mov edi, 0x91000529; call a64_emit32  # add x9, x9, #1
    mov edi, 10; mov esi, 65520; call a64_mov_imm64
    WORDS
    .long 0xEB0A013F         # cmp x9, x10
    .long 0x9A9F92D6         # csel x22, x22, xzr, ls
    .long 0xAA1303E0         # x0 = fd
    .long 0x8B1602A1         # add x1, x21, x22
    .long 0x91004021         # add x1, x1, #16
    .long 0xAA1403E2         # x2 = maxBytes
    WORDS_END
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked
    WORDS
    .long 0xF100001F         # cmp x0, #0
    .long 0x9A9FA000         # csel x0, x0, xzr, ge
    .long 0x8B1602A9         # add x9, x21, x22
    .long 0x91004129         # add x9, x9, #16 (buf)
    .long 0x3820693F         # strb wzr, [x9, x0]
    .long 0x8B0002CA         # add x10, x22, x0
    .long 0x9100214A         # add x10, x10, #8
    .long 0x927DF14A         # and x10, x10, #-8 (1-insn align!)
    .long 0xF90002AA         # str x10, [x21]
    .long 0xAA0903E0         # mov x0, x9
    .long 0xA9415BF5         # ldp x21, x22, [sp, #16]
    .long 0xA8C253F3         # ldp x19, x20, [sp], #32
    .long 0xD65F03C0         # ret
    WORDS_END

.Larh_net_cl:
    test rbx, HBIT_NET_CLOSE
    jz .Larh_net_ub
    # --- HELPER_NET_CLOSE(x0=fd) -> x0 ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_CLOSE * 8], rax
    call a64_close
    call a64_ret    # ret

.Larh_net_ub:
    test rbx, HBIT_NET_UDP_BIND
    jz .Larh_net_us
    # --- HELPER_NET_UDP_BIND(x0=port, x1=ip_net) -> x0=fd ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_UDP_BIND * 8], rax
    WORDS
    .long 0xD29FFFE9         # mov x9, #65535
    .long 0xEB09001F         # cmp x0, x9
    .long 0x54000069         # b.ls +12 (valid port 0..65535)
    .long 0x928002A0         # mov x0, #-22 (-EINVAL)
    .long 0xD65F03C0         # ret
    WORDS_END
    call a64_emit_net_pro
    WORDS
    .long 0xAA0003F4         # x20 = port
    .long 0xAA0103F5         # x21 = ip_net
    .long 0xD2800040         # AF_INET (2)
    .long 0xD2800041         # SOCK_DGRAM (2)
    .long 0xD2800002         # 0
    WORDS_END
    mov edi, 198; mov esi, 97; call a64_syscall_or  # b.lt err1
    mov r13, rax
    WORD_PAIR 0xAA0003F3, 0xD2800029  # x19 = fd
    WORD_PAIR 0xB90013E9, 0xAA1303E0
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    WORD_PAIR 0xD2800021, 0xD2800042
    jmp 2f
1:  mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 0xD2800082; call a64_emit32
2:
    WORD_PAIR 0x910043E3, 0xD2800084
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    # Raise UDP SO_RCVBUF (2 MiB) & SO_SNDBUF (1 MiB) for burst HTTP/3 batch throughput
    mov edi, 9; mov esi, 2097152; call a64_mov_imm64
    WORD_PAIR 0xB90013E9, 0xAA1303E0  # str w9, [sp, #16] ; x0 = fd
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 3f
    WORD_PAIR 0xD2800021, 0xD2800102  # SOL_SOCKET = 1 ; SO_RCVBUF = 8
    jmp 4f
3:  mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 2; mov esi, 0x1002; call a64_mov_imm64 # SO_RCVBUF = 0x1002
4:
    WORD_PAIR 0x910043E3, 0xD2800084
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    mov edi, 9; mov esi, 1048576; call a64_mov_imm64
    WORD_PAIR 0xB90013E9, 0xAA1303E0  # str w9, [sp, #16] ; x0 = fd
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 5f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 5f
    WORD_PAIR 0xD2800021, 0xD28000E2  # SOL_SOCKET = 1 ; SO_SNDBUF = 7
    jmp 6f
5:  mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov edi, 2; mov esi, 0x1001; call a64_mov_imm64 # SO_SNDBUF = 0x1001
6:
    WORD_PAIR 0x910043E3, 0xD2800084
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    call a64_emit_pack_sa
    WORD_PAIR 0xAA1303E0, 0x910003E1
    mov edi, 0xD2800202; call a64_emit32
    mov edi, 200; mov esi, 104; call a64_syscall_or  # b.lt err_close
    mov r14, rax
    call a64_mov_x0_x19
    call a64_emit_b_ph
    mov r15, rax
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xAA0003F6, 0xAA1303E0
    call a64_close
    mov edi, 0xAA1603E0; call a64_emit32
    mov edi, r15d; call a64_patch_b26_here
    mov edi, r13d; call a64_patch_b19_here
    call a64_emit_net_epi

.Larh_net_us:
    test rbx, HBIT_NET_UDP_SENDTO
    jz .Larh_net_end
    # --- HELPER_NET_UDP_SENDTO(x0=fd, x1=ip_str, x2=port, x3=msg_str) -> x0=sent ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_UDP_SENDTO * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0203F4  # x19 = fd ; x20 = port
    WORD_PAIR 0xAA0303F6, 0xAA0103E0  # x22 = msg_str ; x0 = ip_str
    mov edi, HELPER_NET_PARSE_IPV4; mov esi, HBIT_NET_PARSE_IPV4; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = ip_net
    call a64_emit_pack_sa
    # x2 = strlen(x22)
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38626AC9; call a64_word_cbz_x9    # ldrb w9, [x22, x2]
    mov r14, rax
    mov edi, 0x91000442; call a64_word_b_to_r13    # add x2, x2, #1
    mov edi, r14d; call a64_patch_b19_here
    WORDS
    .long 0xAA1303E0         # x0 = fd
    .long 0xAA1603E1         # x1 = msg_str
    .long 0xD2800003         # x3 = flags (0)
    .long 0x910003E4         # x4 = sp (&sa)
    .long 0xD2800205         # x5 = 16
    WORDS_END
    mov edi, 206; mov esi, 133; call a64_emit_syscall_checked
    call a64_emit_net_epi

.Larh_net_end:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_mac_ign_sigpipe(): macOS ARM64 — ignore SIGPIPE once per process via
# Darwin SYS_sigaction (#46), guarded by 1-byte BSS flag at [bss + 8].
# Preserves ARM64 x0 and all callee-saved registers; clobbers x9, x10 (and x1, x2, x16 on 1st call).
a64_emit_mac_ign_sigpipe:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 1f
    cmp qword ptr [rip + g_bss_size], 0x10000
    jae 2f
    mov qword ptr [rip + g_bss_size], 0x10000
2:  push rbx
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000009; call a64_emit32    # adrp x9, bss_page
    mov edi, ebx; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORDS
    .long 0x3940212A         # ldrb w10, [x9, #8]
    .long 0x350001AA         # cbnz w10, +52 (already ignored -> 0 syscalls)
    .long 0xA9BD27E0         # stp x0, x9, [sp, #-48]!
    .long 0xD280002A         # mov x10, #1 (SIG_IGN)
    .long 0xA9017FEA         # stp x10, xzr, [sp, #16] (__sa_handler=SIG_IGN, sa_tramp=0)
    .long 0xF90013FF         # str xzr, [sp, #32]      (sa_mask=0, sa_flags=0)
    .long 0xD28001A0         # mov x0, #13 (SIGPIPE)
    .long 0x910043E1         # add x1, sp, #16 (&sa)
    .long 0xD2800002         # mov x2, #0 (oact = NULL)
    .long 0xD28005D0         # movz x16, #46 (Darwin SYS_sigaction)
    .long 0xD4001001         # svc #0x80
    .long 0xA8C327E0         # ldp x0, x9, [sp], #48
    .long 0x5280002A         # mov w10, #1
    .long 0x3900212A         # strb w10, [x9, #8]
    WORDS_END
    pop rbx
1:  ret

# a64_emit_str_helpers(): emits zero-syscall UTF-8 string, parse, and toString helpers on demand
a64_emit_str_helpers:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # Transitive dependencies from extended helpers (g_used_helpers2)
    mov r13, qword ptr [rip + g_used_helpers2]
    test r13, HBIT2_FS_LIST_DIR
    jz 81f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
    bts rbx, HELPER_VEC_FREE
81: test r13, HBIT2_OS_MISC
    jz 82f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
82: test r13, HBIT2_OS_EXEC
    jz 83f
    bts rbx, HELPER_SB_APPEND
    bts rbx, HELPER_SB_TO_STR
    bts rbx, HELPER_VEC_FREE
    bts rbx, HELPER_STR_ALLOC
83: test r13, HBIT2_STR_EXT
    jz 84f
    bts rbx, HELPER_STR_ALLOC
84: test r13, HBIT2_JSON_OP
    jz 85f
    bts rbx, HELPER_STR_ALLOC
85: test r13, HBIT2_REGEX_OP
    jz 86f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
86: test r13d, HBIT2_VEC_SORT
    jz 861f
    bts rbx, HELPER_VEC_GROW
    bts rbx, HELPER_VEC_FREE
861: bt r13, STDLIB_EXT_BIT
    jc 8611f
    bt r13, PROD_EXT_BIT
    jnc 862f
8611: bts rbx, HELPER_STR_ALLOC
862: bt r13, UEFI_FS_RW_BIT
    jnc 87f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
    bts rbx, HELPER_VEC_FREE
87:
    # Transitive deps for Map/Set, Vec<T>, StringBuilder, str.split/trim/replace/case, fs.readLine, and strings
    bt rbx, HELPER_MAP_SET; jnc 9f
    bts rbx, HELPER_VEC_GROW
    bts rbx, HELPER_VEC_FREE
9:  bt rbx, HELPER_NET_SEND;    jc 90f
    bt rbx, HELPER_STR_TRIM;    jc 91f
    bt rbx, HELPER_STR_REPLACE; jc 91f
    bt rbx, HELPER_STR_CASE;    jnc 92f
91: bts rbx, HELPER_STR_ALLOC
90: bts rbx, HELPER_STR_LEN
92: bt rbx, HELPER_FS_READ_LINE; jnc 10f
    bts rbx, HELPER_SB_APPEND_BYTE
    bts rbx, HELPER_SB_TO_STR
    bts rbx, HELPER_VEC_FREE
10: bt rbx, HELPER_STR_SPLIT; jnc 11f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
    bts rbx, HELPER_VEC_FREE
11: bt rbx, HELPER_SB_APPEND_INT; jnc 12f
    bts rbx, HELPER_VEC_GROW
12: bt rbx, HELPER_SB_APPEND; jnc 13f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_VEC_GROW
13: bt rbx, HELPER_SB_APPEND_BYTE; jc 14f
    bt rbx, HELPER_VEC_PUSH;       jc 14f
    bt rbx, HELPER_VEC_CLONE;      jnc 15f
14: bts rbx, HELPER_VEC_GROW
15: bt rbx, HELPER_SB_TO_STR; jnc 16f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_GROW
16: bt rbx, HELPER_STR_CONCAT; jc 1f
    bt rbx, HELPER_STR_SLICE;  jc 1f
    bt rbx, HELPER_I64_TO_STR; jc 1f
    bt rbx, HELPER_U64_TO_STR; jc 1f
    bt rbx, HELPER_F64_TO_STR;   jc 1f
    bt rbx, HELPER_FS_READ_FILE; jc 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne 2f
    bt rbx, HELPER_OS_ARG; jc 1f
    bt rbx, HELPER_OS_ENV; jc 1f
    jmp 2f
1:  bts rbx, HELPER_STR_ALLOC
2:  bt rbx, HELPER_STR_SLICE;    jc 3f
    bt rbx, HELPER_STR_CONCAT;   jc 3f
    bt rbx, HELPER_I64_TO_STR;   jc 3f
    bt rbx, HELPER_U64_TO_STR;   jc 3f
    bt rbx, HELPER_STR_ENDS;     jc 3f
    bt rbx, HELPER_FS_WRITE_FILE;jnc 4f
3:  bts rbx, HELPER_STR_LEN
4:  cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    jne 40f
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_FS
    jnz 401f
    bt qword ptr [rip + g_used_helpers2], UEFI_VAR_BIT
    jnc 40f
401: bts rbx, HELPER_STR_ALLOC
40: mov qword ptr [rip + g_used_helpers], rbx

    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    jz .Lash_alloc
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_FREE
    bt qword ptr [rip + g_used_helpers2], STR_EVAC_BIT
    jnc 5f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_VEC_GROW
5:  mov qword ptr [rip + g_used_helpers], rbx

    # Pop slabs allocated since the mark. The first word of each Vec
    # header is its mapping size, the second links to the prior slab.
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SCOPE * 8], r13
    mov r15, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, bss_page
    mov edi, r15d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORD_PAIR 0x91404108, 0xF9400BEA  # add x8, x8, #0x10000 ; ldr x10, [sp, #16] (mark_slab)
    WORD_PAIR 0xF9400909, 0xEB0A013F  # ldr x9, [x8, #16]  (cur_slab) ; cmp x9, x10
    call a64_b_eq; mov r14, rax
    WORD_PAIR 0xF85F812A, 0xF900090A  # ldur x10, [x9, #-8] ; str x10, [x8, #16]
    # Forget the saved lengths of input strings that lie in this slab.
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc 7f
    WORD_PAIR 0xF85F012B, 0x91414110  # ldur x11, [x9, #-16] (size) ; add x16, x8, #0x50, lsl #12 (bss+0x60000)
    mov edi, 0x91040210; call a64_emit32  # add x16, x16, #0x100 (bss+0x60100)
    .irp off, 0x80, 0x90
    mov edi, 0xF940020A | (\off << 7); call a64_emit32 # ldr x10, [x16, #off]
    WORD_PAIR 0xCB09014A, 0xEB0B015F  # sub x10, x10, x9 ; cmp x10, x11
    mov edi, 0x54000042; call a64_emit32  # b.hs +8
    mov edi, 0xF900021F | (\off << 7); call a64_emit32 # str xzr, [x16, #off]
    .endr
7:
    # Keep up to 16 blocks up to 4 MiB for the next refill, so that a loop that builds
    # strings does not get the same memory from the system again and again.
    # On UEFI AArch64, return slabs immediately to BootServices->FreePool on rewind.
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je 70f
    WORDS
    .long 0xF85F012B         # ldur x11, [x9, #-16] (size)
    .long 0xF150017F         # cmp x11, #0x400, lsl #12 (4 MiB)
    .long 0x54000108         # b.hi +32
    .long 0xA942AD0A         # ldp x10, x11, [x8, #40] (first kept block, number of them)
    .long 0xF100417F         # cmp x11, #16
    .long 0x540000A2         # b.hs +20
    .long 0xF81F812A         # stur x10, [x9, #-8]
    .long 0x9100056B         # add x11, x11, #1
    .long 0xA902AD09         # stp x9, x11, [x8, #40]
    WORDS_END
    call a64_emit_b_ph
    mov rdi, rax; mov rsi, r13; call a64_patch_b26
70: WORD_PAIR 0xA9BF7BE0, 0xF81E0FE9  # stp x0, x30, [sp, #-16]! ; str x9, [sp, #-32]!
    mov edi, 0x910003E0; call a64_emit32  # mov x0, sp
    mov edi, HELPER_VEC_FREE; call a64_helper_direct
    WORD_PAIR 0x910083FF, 0xA8C17BE0  # add sp, sp, #32 ; ldp x0, x30, [sp], #16
    call a64_emit_b_ph
    mov rdi, rax; mov rsi, r13; call a64_patch_b26
    mov rdi, r14; call a64_patch_b19_here
    WORD_PAIR 0xA9402BE9, 0xA9002909  # ldp x9, x10, [sp] ; stp x9, x10, [x8]
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc 6f
    WORD_PAIR 0x91414110, 0x91040210  # add x16, x8, #0x50, lsl #12 (bss+0x60000) ; add x16, x16, #0x100 (bss+0x60100)
    .irp off, 0x40, 0x50, 0x60, 0x70, 0xA0, 0xB0
    mov edi, 0xF900021F | (\off << 7)       # str xzr, [x16, #off]
    call a64_emit32
    .endr
    # An input string keeps its length unless it lies in the memory to be reused.
    # A mark of zero comes from before the first string and says nothing about that.
    .irp off, 0x80, 0x90
    mov edi, 0xF940020B | (\off << 7); call a64_emit32 # ldr x11, [x16, #off]
    WORD_PAIR 0xCB09016B, 0xEB0A017F  # sub x11, x11, x9 ; cmp x11, x10
    WORD_PAIR 0xFA402924, 0x54000041  # ccmp x9, #0, #4, hs ; b.ne +8
    mov edi, 0xF900021F | (\off << 7); call a64_emit32 # str xzr, [x16, #off]
    .endr
6:  call a64_ret    # ret

    # --- HELPER_STR_EVAC(x0=&ptrs[0], x1=cnt(1..4), x2=&mark[32B]) ---
    # Fast-path O(1) threshold check; compacts live outer str vars & reclaims all arena garbage + slabs!
    bt qword ptr [rip + g_used_helpers2], STR_EVAC_BIT
    jnc .Lash_alloc
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_EVAC * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORD_PAIR 0x91404108, 0xF9400909  # add x8, x8, #0x10000 ; ldr x9, [x8, #16]  (cur_slab)
    WORD_PAIR 0xF940084A, 0xEB0A013F  # ldr x10, [x2, #16] (mark_slab) ; cmp x9, x10
    call a64_b_ne; push rax # [0] b.ne check_spill
    WORDS
    .long 0xF9400449         # ldr x9, [x2, #8]   (mark_rem)
    .long 0xF940050A         # ldr x10, [x8, #8]  (cur_rem)
    # If arena was empty at loop entry (mark_rem == 0) and lazy 1 MiB BSS slab is now active (#143)
    .long 0xB50000E9         # cbnz x9, +28 (have_rem)
    .long 0xF940004B         # ldr x11, [x2, #0]  (mark_cur)
    .long 0xF9400109         # ldr x9, [x8, #0]   (cur_cur)
    .long 0xEB0B013F         # cmp x9, x11
    .long 0x54000041         # b.ne +8 (cold_bss)
    .long 0xD65F03C0         # ret (nothing allocated)
    .long 0xD2A00209         # mov x9, #0x100000 (1 MiB lazy BSS slab size)
    .long 0xCB0A0129         # sub x9, x9, x10    (used)
    .long 0xF9400C4A         # ldr x10, [x2, #24] (thresh)
    .long 0xEB0A013F         # cmp x9, x10
    WORDS_END
    call a64_b_hs; push rax # [1] b.hs slow
    call a64_ret    # ret (fast path!)
    # check_spill:
    pop r15                                 # [1] slow
    pop rdi; call a64_patch_b19_here # [0] check_spill
    # If arena was empty at loop entry (mark_slab == 0) and only 1 slab exists now, check used < thresh! (#143)
    mov edi, 10; call a64_emit_cbnz_ph; push rax # [2a] cbnz x10, normal_spill
    mov edi, 9; call a64_emit_cbz_ph; push rax   # [2b] cbz x9, fast_ret
    WORDS
    .long 0xF85F812B         # ldur x11, [x9, #-8] (prev_slab)
    WORDS_END
    mov edi, 11; call a64_emit_cbnz_ph; push rax # [2c] cbnz x11, slow
    WORDS
    .long 0xF85F012B         # ldur x11, [x9, #-16] (slab_size)
    .long 0xF940050A         # ldr x10, [x8, #8] (cur_rem)
    .long 0xCB0A016B         # sub x11, x11, x10 (used)
    .long 0xF9400C4A         # ldr x10, [x2, #24] (thresh)
    .long 0xEB0A017F         # cmp x11, x10
    WORDS_END
    call a64_b_hs; push rax  # [2d] b.hs slow
    mov rdi, qword ptr [rsp + 16]; call a64_patch_b19_here # [2b] fast_ret
    call a64_ret
    # normal_spill: if thresh < 524288 -> slow; else if [cur_slab-8] != mark_slab -> slow; else ret
    mov rdi, qword ptr [rsp + 24]; call a64_patch_b19_here # [2a] normal_spill
    WORD_PAIR 0xF9400C4B, 0xD353FD6B  # ldr x11, [x2, #24] (thresh) ; lsr x11, x11, #19  (>= 524288?)
    mov edi, 11; call a64_emit_cbz_ph; push rax # [2] cbz x11, slow
    WORD_PAIR 0xF85F812B, 0xEB0A017F  # ldur x11, [x9, #-8] (prev_slab) ; cmp x11, x10
    call a64_b_ne; push rax # [3] b.ne slow
    call a64_ret    # ret (giant 1-slab fast path!)
    # slow:
    mov r14, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [3]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [2]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [2d]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [2c]
    add rsp, 16                              # discard [2b], [2a]
    mov edi, r15d; mov rsi, r14; call a64_patch_b19 # [1]
    WORDS
    .long 0xA9BF7BFD         # stp x29, x30, [sp, #-16]!
    .long 0x910003FD         # mov x29, sp
    .long 0xA9BF53F3         # stp x19, x20, [sp, #-16]!  (-16)
    .long 0xA9BF5BF5         # stp x21, x22, [sp, #-16]!  (-32)
    .long 0xA9BF63F7         # stp x23, x24, [sp, #-16]!  (-48)
    .long 0xA9BF6BF9         # stp x25, x26, [sp, #-16]!  (-64)
    .long 0xD10103FF         # sub sp, sp, #64  (-128: [x29-96..x29-65]=lens[4], [x29-128..x29-105]=tmp_vec)
    .long 0xAA0003F3         # x19 = &ptrs
    .long 0xAA0103F4         # x20 = cnt
    .long 0xAA0203F5         # x21 = &mark
    .long 0xD2800016         # x22 = total_bytes = 0
    .long 0xD2800019         # x25 = j = 0
    WORDS_END
    # Loop 1: measure all non-null strings -> lens[j] at [x29 - 96 + j*8]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB14033F; call a64_word_b_hs    # cmp x25, x20
    push rax # [L1_end] b.hs
    mov edi, 0xF8797A60; call a64_word_cbz_x0    # ldr x0, [x19, x25, lsl #3]
    push rax # [L1_null] cbz x0
    mov edi, HELPER_STR_LEN; call a64_helper_direct
    WORDS
    .long 0xD10183A9         # sub x9, x29, #96
    .long 0xF8397920         # str x0, [x9, x25, lsl #3]
    .long 0x91002009         # add x9, x0, #8 (len + 1 + 7)
    .long 0x927DF129         # and x9, x9, #-8
    .long 0x8B0902D6         # add x22, x22, x9
    WORDS_END
    pop rdi; call a64_patch_b19_here # [L1_null]
    mov edi, 0x91000739; call a64_word_b_to_r13    # add x25, x25, #1
    pop rdi; call a64_patch_b19_here # [L1_end]
    # Allocate staging buffer: x23 = stage_ptr, x24 = is_heap (0/1)
    WORD_PAIR 0xD2800017, 0xD2800018  # x23 = 0 ; x24 = 0
    mov edi, 22; call a64_emit_cbz_ph; push rax # [stage_none] cbz x22
    mov edi, 0xF14006DF; call a64_word_b_hi    # cmp x22, #4096
    push rax # [stage_heap] b.hi
    WORD_PAIR 0x91003EC9, 0x927CED29  # add x9, x22, #15 ; and x9, x9, #-16
    WORD_PAIR 0xCB2963FF, 0x910003F7  # sub sp, sp, x9 ; mov x23, sp
    call a64_emit_b_ph; push rax            # [stage_ready] b copy_in
    # stage_heap:
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here # [stage_heap]
    WORDS
    .long 0xD10203A0         # sub x0, x29, #128 (&tmp_vec)
    .long 0xA9007C1F         # stp xzr, xzr, [x0]
    .long 0xF900081F         # str xzr, [x0, #16]
    .long 0xAA1603E1         # mov x1, x22
    .long 0xD2800022         # mov x2, #1
    WORDS_END
    mov edi, HELPER_VEC_GROW; call a64_helper_direct
    WORD_PAIR 0xF85803B7, 0xD2800038  # ldur x23, [x29, #-128] (ptr) ; x24 = 1 (heap)
    # copy_in: copy all non-null strings to staging buffer (x26 = cursor)
    pop rdi; call a64_patch_b26_here # [stage_ready]
    add rsp, 8                              # discard [stage_heap]
    WORD_PAIR 0xAA1703FA, 0xD2800019  # x26 = x23 (cursor) ; x25 = 0 (j)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB14033F; call a64_word_b_hs    # cmp x25, x20
    push rax # [L2_end] b.hs
    mov edi, 0xF8797A61; call a64_emit32    # ldr x1, [x19, x25, lsl #3] (src)
    mov edi, 1; call a64_emit_cbz_ph; push rax # [L2_null] cbz x1
    WORDS
    .long 0xD10183A9         # sub x9, x29, #96
    .long 0xF8797922         # ldr x2, [x9, x25, lsl #3] (len)
    .long 0x91000442         # add x2, x2, #1 (sz)
    .long 0xAA1A03E0         # mov x0, x26 (dst)
    .long 0x91001C49         # add x9, x2, #7
    .long 0x927DF129         # and x9, x9, #-8
    .long 0x8B09035A         # add x26, x26, x9
    WORDS_END
    call a64_emit_memcpy_x0_x1_x2
    pop rdi; call a64_patch_b19_here # [L2_null]
    mov edi, 0x91000739; call a64_word_b_to_r13    # add x25, x25, #1
    pop rdi; call a64_patch_b19_here # [L2_end]
    pop rdi; call a64_patch_b19_here # [stage_none]
    # Rewind string arena to mark (x21)
    mov r13, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORD_PAIR 0x91404108, 0xF9400AAA  # add x8, x8, #0x10000 ; ldr x10, [x21, #16] (mark_slab)
    WORD_PAIR 0xF9400909, 0xEB0A013F  # ldr x9, [x8, #16]   (cur_slab) ; cmp x9, x10
    call a64_b_eq; mov r14, rax
    WORD_PAIR 0xF85F812A, 0xF900090A  # ldur x10, [x9, #-8] ; str x10, [x8, #16]
    WORD_PAIR 0xF81E0FE9, 0x910003E0  # str x9, [sp, #-32]! ; mov x0, sp
    mov edi, HELPER_VEC_FREE; call a64_helper_direct
    mov edi, 0x910083FF; call a64_word_b    # add sp, sp, #32
    mov rdi, rax; mov rsi, r13; call a64_patch_b26
    mov rdi, r14; call a64_patch_b19_here
    WORD_PAIR 0xA9402AA9, 0xA9002909  # ldp x9, x10, [x21] ; stp x9, x10, [x8]
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc 7f
    WORD_PAIR 0x91414109, 0x91040129  # add x9, x8, #0x50, lsl #12 (bss+0x60000) ; add x9, x9, #0x100 (bss+0x60100)
    .irp off, 0x40, 0x50, 0x60, 0x70, 0x80, 0x90, 0xA0, 0xB0
    mov edi, 0xF900013F | (\off << 7)       # str xzr, [x9, #off]
    call a64_emit32
    .endr
7:  # Loop 3: re-allocate & copy back from staging buffer (x26 = cursor)
    mov edi, 22; call a64_emit_cbz_ph; push rax # [copy_back_skip] cbz x22
    WORD_PAIR 0xAA1703FA, 0xD2800019  # x26 = x23 ; x25 = 0 (j)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB14033F; call a64_word_b_hs    # cmp x25, x20
    push rax # [L3_end] b.hs
    mov edi, 0xF8797A69; call a64_word_cbz_x9    # ldr x9, [x19, x25, lsl #3]
    push rax # [L3_null] cbz x9
    WORD_PAIR 0xD10183A9, 0xF8797920  # sub x9, x29, #96 ; ldr x0, [x9, x25, lsl #3] (len)
    mov edi, 0x91000400; call a64_emit32  # add x0, x0, #1 (sz)
    mov edi, HELPER_STR_ALLOC; call a64_helper_direct
    WORDS
    .long 0xF8397A60         # str x0, [x19, x25, lsl #3] (update ptr!)
    .long 0xD10183A9         # sub x9, x29, #96
    .long 0xF8797922         # ldr x2, [x9, x25, lsl #3]
    .long 0x91000442         # add x2, x2, #1 (sz)
    .long 0xAA1A03E1         # mov x1, x26 (src)
    .long 0x91001C49         # add x9, x2, #7
    .long 0x927DF129         # and x9, x9, #-8
    .long 0x8B09035A         # add x26, x26, x9
    WORDS_END
    call a64_emit_memcpy_x0_x1_x2
    pop rdi; call a64_patch_b19_here # [L3_null]
    mov edi, 0x91000739; call a64_word_b_to_r13    # add x25, x25, #1
    pop rdi; call a64_patch_b19_here # [L3_end]
    pop rdi; call a64_patch_b19_here # [copy_back_skip]
    # Free heap staging buffer if x24 != 0
    mov edi, 24; call a64_emit_cbz_ph; push rax # [no_free_stage]
    mov edi, 0xD10203A0; call a64_emit32    # sub x0, x29, #128
    mov edi, HELPER_VEC_FREE; call a64_helper_direct
    pop rdi; call a64_patch_b19_here # [no_free_stage]
    # Update [mark + 24] = max(16384, total_bytes * 2)
    WORDS
    .long 0xD37FFAC9         # lsl x9, x22, #1
    .long 0xD288000A         # movz x10, #16384
    .long 0xEB0A013F         # cmp x9, x10
    .long 0x9A8A2129         # csel x9, x9, x10, hs
    .long 0xF9000EA9         # str x9, [x21, #24]
    # Epilogue
    .long 0xD10103BF         # sub sp, x29, #64
    .long 0xA8C16BF9         # ldp x25, x26, [sp], #16
    .long 0xA8C163F7         # ldp x23, x24, [sp], #16
    .long 0xA8C15BF5         # ldp x21, x22, [sp], #16
    .long 0xA8C153F3         # ldp x19, x20, [sp], #16
    .long 0xA8C17BFD         # ldp x29, x30, [sp], #16
    .long 0xD65F03C0         # ret
    WORDS_END

