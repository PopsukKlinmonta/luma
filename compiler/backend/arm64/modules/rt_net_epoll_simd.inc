# compiler/backend/arm64/modules/rt_net_epoll_simd.inc — Runtime: epoll/kqueue, NEON copy/hdr & UDP
# --- Linux ARM64 Non-Blocking epoll Helper ---
# HELPER_NET_EPOLL(x0=op, x1=a1, x2=a2, x3=a3, x4=a4[, x5=a5]) -> x0
# op: 0=setNonBlocking(fd), 1=epollCreate(), 2=epollAdd(ep,fd,ev), 3=epollMod(ep,fd,ev),
#     4=epollDel(ep,fd), 5=epollWait(ep,outFds,len,timeout), 6=epollWaitEvents(ep,outFds,len,timeout,outEv)
# Note: ARM64 Linux struct epoll_event is 16 bytes (NOT packed): [0..3]=u32 events, [8..15]=u64 data!
a64_emit_net_epoll:
    push rbp
    mov rbp, rsp
    sub rsp, 64                             # [rbp-8..-52] dispatch & kqueue fast-path patch offsets
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_EPOLL * 8], rax

    # Dispatch on x0 = 0..6
    mov edi, 0xF100001F; call a64_word_b_eq; mov dword ptr [rbp - 8], eax   # cmp x0, #0 ; b.eq op0
    mov edi, 0xF100041F; call a64_word_b_eq; mov dword ptr [rbp - 12], eax  # cmp x0, #1 ; b.eq op1
    mov edi, 0xF100081F; call a64_word_b_eq; mov dword ptr [rbp - 16], eax  # cmp x0, #2 ; b.eq op2
    mov edi, 0xF1000C1F; call a64_word_b_eq; mov dword ptr [rbp - 20], eax  # cmp x0, #3 ; b.eq op3
    mov edi, 0xF100101F; call a64_word_b_eq; mov dword ptr [rbp - 24], eax  # cmp x0, #4 ; b.eq op4
    mov edi, 0xF100141F; call a64_word_b_eq; mov dword ptr [rbp - 28], eax  # cmp x0, #5 ; b.eq op5
    mov edi, 0xF100181F; call a64_word_b_eq; mov dword ptr [rbp - 32], eax  # cmp x0, #6 ; b.eq op6 (#654)
    WORD_PAIR 0x92800000, 0xD65F03C0  # mov x0, #-1 ; ret

    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Lne_a64_kqueue
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je .Lne_a64_kqueue

    # op 0: setNonBlocking(x1=fd)
    mov edi, dword ptr [rbp - 8]; call a64_patch_b19_here
    WORDS
    .long 0xA9BF7FF3         # stp x19, xzr, [sp, #-16]!
    .long 0xAA0103F3         # mov x19, x1 (fd)
    .long 0xAA1303E0         # mov x0, x19
    .long 0xD2800061         # mov x1, #3 (F_GETFL)
    .long 0xD2800002         # mov x2, #0
    WORDS_END
    mov edi, 25; xor esi, esi; call a64_emit_syscall
    mov edi, 0xF100001F; call a64_word_b_lt    # cmp x0, #0
    mov r12, rax # b.lt done
    mov edi, 9; mov esi, 0x800; call a64_mov_imm64 # x9 = O_NONBLOCK
    WORD_PAIR 0xAA090002, 0xAA1303E0  # orr x2, x0, x9 ; mov x0, x19
    mov edi, 0xD2800081; call a64_emit32  # mov x1, #4 (F_SETFL)
    mov edi, 25; xor esi, esi; call a64_emit_syscall
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xA8C17FF3, 0xD65F03C0  # ldp x19, xzr, [sp], #16 ; ret

    # op 1: epollCreate()
    mov edi, dword ptr [rbp - 12]; call a64_patch_b19_here
    xor edi, edi; mov esi, 0x80000; call a64_mov_imm64 # EPOLL_CLOEXEC
    mov edi, 20; xor esi, esi; call a64_emit_syscall   # SYS_epoll_create1
    call a64_ret    # ret

    # op 2: epollAdd / op 3: epollMod (x1=epfd, x2=fd, x3=ev)
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19_here
    mov edi, 0xD2800029; call a64_word_b    # mov x9, #1 (EPOLL_CTL_ADD)
    mov r12, rax
    mov edi, dword ptr [rbp - 20]; call a64_patch_b19_here
    mov edi, 0xD2800069; call a64_emit32    # mov x9, #3 (EPOLL_CTL_MOD)
    mov edi, r12d; call a64_patch_b26_here
    mov edi, 0xD10043FF; call a64_emit32    # sub sp, sp, #16 (16B ARM64 struct epoll_event)
    mov edi, 3; call a64_emit_cbnz_ph; mov r12, rax
    mov edi, 0xD2800023; call a64_emit32    # mov x3, #1 (default EPOLLIN)
    mov edi, r12d; call a64_patch_b19_here
    WORDS
    .long 0xF90003FF         # str xzr, [sp, #0]
    .long 0xB90003E3         # str w3, [sp, #0] (events)
    .long 0xF90007E2         # str x2, [sp, #8] (data.u64 = fd)
    .long 0xAA0103E0         # mov x0, x1 (epfd)
    .long 0xAA0903E1         # mov x1, x9 (op)
    .long 0x910003E3         # mov x3, sp (&ev)
    WORDS_END
    mov edi, 21; xor esi, esi; call a64_emit_syscall   # SYS_epoll_ctl
    WORD_PAIR 0x910043FF, 0xD65F03C0  # add sp, sp, #16 ; ret

    # op 4: epollDel(x1=epfd, x2=fd)
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19_here
    WORD_PAIR 0xAA0103E0, 0xD2800041  # mov x0, x1 ; mov x1, #2 (EPOLL_CTL_DEL)
    mov edi, 0xD2800003; call a64_emit32  # mov x3, #0
    mov edi, 21; xor esi, esi; call a64_emit_syscall
    call a64_ret    # ret

    # op 5: epollWait(x1=epfd, x2=out_fds_ptr, x3=out_len, x4=timeout_ms)
    # op 6: epollWaitEvents(x1=epfd, x2=out_fds_ptr, x3=out_len, x4=timeout_ms, x5=out_events_ptr) (#654)
    mov edi, dword ptr [rbp - 28]; call a64_patch_b19_here
    mov edi, 0xD2800005; call a64_emit32       # mov x5, #0 (NULL out_events for op 5)
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19_here
    WORDS
    .long 0xA9BD53F3         # stp x19, x20, [sp, #-48]!
    .long 0xA9015BF5         # stp x21, x22, [sp, #16]
    .long 0xA90263F7         # stp x23, x24, [sp, #32]
    .long 0xD14007FF         # sub sp, sp, #4096 (256 * 16B epoll_event)
    .long 0xD10043FF         # sub sp, sp, #16 (struct timespec for CLOCK_MONOTONIC)
    .long 0xAA0103F3         # mov x19, x1 (epfd)
    .long 0xAA0203F4         # mov x20, x2 (out_fds_ptr)
    .long 0xAA0303F5         # mov x21, x3 (out_len)
    .long 0xAA0403F6         # mov x22, x4 (timeout_ms)
    .long 0xAA0503F8         # mov x24, x5 (out_events_ptr or NULL)
    .long 0xF10002BF         # cmp x21, #0
    WORDS_END
    call a64_b_le; mov r12, rax # b.le w_zero
    mov edi, 0xF10402BF; call a64_word_b_ls    # cmp x21, #256 ; b.ls 1f
    mov r13, rax
    mov edi, 0xD2802015; call a64_emit32       # mov x21, #256
    mov edi, r13d; call a64_patch_b19_here
    # Clamp timeout_ms to signed 32-bit range [-1, 0x7fffffff] for SYS_epoll_pwait (#657)
    WORDS
    .long 0xF10002DF         # cmp x22, #0
    .long 0x5400004A         # b.ge +8
    .long 0x92800016         # mov x22, #-1
    .long 0x12B00009         # mov w9, #0x7fffffff
    .long 0xEB0902DF         # cmp x22, x9
    .long 0x9A89D2D6         # csel x22, x22, x9, le
    WORDS_END
    # If timeout_ms > 0, record CLOCK_MONOTONIC deadline_ms in x23 (#657)
    mov edi, 0xF10002DF; call a64_word_b_le    # cmp x22, #0 ; b.le no_deadline
    mov r13, rax
    WORD_PAIR 0xD2800020, 0x910003E1           # mov x0, #1 (CLOCK_MONOTONIC) ; mov x1, sp
    mov edi, 113; xor esi, esi; call a64_emit_syscall # SYS_clock_gettime
    WORDS
    .long 0xF94003E9         # ldr x9, [sp, #0] (tv_sec)
    .long 0xF94007EA         # ldr x10, [sp, #8] (tv_nsec)
    .long 0xD2807D0B         # mov x11, #1000
    .long 0x9B0B7D29         # mul x9, x9, x11
    WORDS_END
    mov edi, 12; mov esi, 1000000; call a64_mov_imm64 # x12 = 1000000
    WORDS
    .long 0x9ACC094A         # udiv x10, x10, x12
    .long 0x8B0A0129         # add x9, x9, x10 (now_ms)
    .long 0x8B160137         # add x23, x9, x22 (deadline_ms = now_ms + timeout_ms)
    WORDS_END
    mov edi, r13d; call a64_patch_b19_here
    mov rbx, qword ptr [rip + g_code_len]   # .retry:
    WORDS
    .long 0xAA1303E0         # mov x0, x19 (epfd)
    .long 0x910043E1         # add x1, sp, #16 (&events)
    .long 0xAA1503E2         # mov x2, x21 (maxevents)
    .long 0xAA1603E3         # mov x3, x22 (timeout_ms)
    .long 0xD2800004         # mov x4, #0 (sigmask=NULL)
    .long 0xD2800105         # mov x5, #8 (sigsetsize)
    WORDS_END
    mov edi, 22; xor esi, esi; call a64_emit_syscall   # SYS_epoll_pwait
    mov edi, 0xB100101F; call a64_word_b_ne    # cmn x0, #4 (-EINTR?) ; b.ne after_wait
    mov r13, rax
    # EINTR: keep timeout <= 0 as-is; otherwise subtract elapsed monotonic ms (#657)
    mov edi, 0xF10002DF; call a64_word_b_le    # cmp x22, #0 ; b.le .retry
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    WORD_PAIR 0xD2800020, 0x910003E1           # mov x0, #1 (CLOCK_MONOTONIC) ; mov x1, sp
    mov edi, 113; xor esi, esi; call a64_emit_syscall # SYS_clock_gettime
    WORDS
    .long 0xF94003E9         # ldr x9, [sp, #0] (tv_sec)
    .long 0xF94007EA         # ldr x10, [sp, #8] (tv_nsec)
    .long 0xD2807D0B         # mov x11, #1000
    .long 0x9B0B7D29         # mul x9, x9, x11
    WORDS_END
    mov edi, 12; mov esi, 1000000; call a64_mov_imm64 # x12 = 1000000
    WORDS
    .long 0x9ACC094A         # udiv x10, x10, x12
    .long 0x8B0A0129         # add x9, x9, x10 (now_ms)
    .long 0xEB0902F6         # subs x22, x23, x9 (rem = deadline_ms - now_ms)
    .long 0x9A9FC2D6         # csel x22, x22, xzr, gt (clamp expired timeout to 0)
    WORDS_END
    mov edi, ebx; call a64_emit_b_to           # b .retry
    # after_wait:
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0xF100001F; call a64_word_b_le    # cmp x0, #0 ; b.le w_ret
    mov r13, rax
    WORD_PAIR 0xD2800009, 0x910043EB  # mov x9, #0 (i) ; add x11, sp, #16 (&events)
    mov r14, qword ptr [rip + g_code_len]   # .loop:
    mov edi, 0xEB00013F; call a64_word_b_hs    # cmp x9, x0 ; b.hs w_ret
    mov r15, rax
    WORDS
    .long 0x8B09116A         # add x10, x11, x9, lsl #4 (&events[i])
    .long 0xF940054C         # ldr x12, [x10, #8] (events[i].data)
    .long 0xF8297A8C         # str x12, [x20, x9, lsl #3] (out_fds[i])
    .long 0xB4000078         # cbz x24, +12 (skip out_events when NULL)
    .long 0xB940014C         # ldr w12, [x10, #0] (events[i].events)
    .long 0xF8297B0C         # str x12, [x24, x9, lsl #3] (out_events[i])
    .long 0x91000529         # add x9, x9, #1
    WORDS_END
    mov edi, r14d; call a64_emit_b_to
    # w_zero:
    mov edi, r12d; call a64_patch_b19_here
    call a64_zero_x0    # mov x0, #0
    # w_ret:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    WORDS
    .long 0x910043FF         # add sp, sp, #16
    .long 0x914007FF         # add sp, sp, #4096
    .long 0xA94263F7         # ldp x23, x24, [sp, #32]
    .long 0xA9415BF5         # ldp x21, x22, [sp, #16]
    .long 0xA8C353F3         # ldp x19, x20, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END
    jmp .Lne_a64_done

    # --- Unified macOS ARM64 & FreeBSD ARM64 kqueue implementation of HELPER_NET_EPOLL ---
    # macOS: struct kevent = 32B (lsl #5), SYS_kevent = 363, 128 events = 4096B
    # FreeBSD: struct kevent = 64B (lsl #6), SYS_kevent = 560, 64 events = 4096B
    # Both share identical first 32B layout (+0 ident, +8 filter, +10 flags, +12 fflags, +16 data, +24 udata).
.Lne_a64_kqueue:
    # op 0: setNonBlocking(x1=fd)
    mov edi, dword ptr [rbp - 8]; call a64_patch_b19_here
    WORDS
    .long 0xA9BF7FF3         # stp x19, xzr, [sp, #-16]!
    .long 0xAA0103F3         # mov x19, x1
    .long 0xAA1303E0         # mov x0, x19
    .long 0xD2800061         # mov x1, #3 (F_GETFL)
    .long 0xD2800002         # mov x2, #0
    WORDS_END
    xor edi, edi; mov esi, 92; call a64_syscall_or
    mov r12, rax
    WORD_PAIR 0xB27E0002, 0xAA1303E0  # orr x2, x0, #0x4 (BSD/Darwin O_NONBLOCK)
    mov edi, 0xD2800081; call a64_emit32  # mov x1, #4 (F_SETFL)
    xor edi, edi; mov esi, 92; call a64_emit_syscall_checked
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xA8C17FF3, 0xD65F03C0  # ldp x19, xzr, [sp], #16 ; ret

    # op 1: epollCreate() -> kqueue()
    mov edi, dword ptr [rbp - 12]; call a64_patch_b19_here
    xor edi, edi; mov esi, 362; call a64_emit_syscall_checked
    call a64_ret

    # op 2/3/4: epollAdd / epollMod / epollDel (#179, #216).
    # Each kqueue filter (EVFILT_READ=-1, EVFILT_WRITE=-2) is updated independently.
    # For epollMod/epollDel (op != 2), always EV_DELETE first (ignoring ENOENT) before
    # EV_ADD so switching between level-triggered and edge-triggered (EV_CLEAR) takes effect.
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19_here
    mov edi, dword ptr [rbp - 20]; call a64_patch_b19_here
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19_here
    WORDS
    .long 0xA9BA53F3         # stp x19, x20, [sp, #-96]!
    .long 0xA9015BF5         # stp x21, x22, [sp, #16]
    .long 0xAA0103F3         # mov x19, x1               kq
    .long 0x2A0003F4         # mov w20, w0               op (2=add, 3=mod, 4=del)
    .long 0x7100007F         # cmp w3, #0
    .long 0x1A9F1475         # csinc w21, w3, wzr, ne    zero mask defaults to EPOLLIN (1)
    .long 0x7100129F         # cmp w20, #4
    .long 0x1A9503F5         # csel w21, wzr, w21, eq    epollDel clears both filters
    .long 0x52800036         # mov w22, #1               EPOLLIN (1), then EPOLLOUT (4)
    .long 0xF90013E2         # str x2, [sp, #32]         ident = fd
    .long 0xB9002FFF         # str wzr, [sp, #44]        fflags = 0
    .long 0xA9037FFF         # stp xzr, xzr, [sp, #48]   data, udata = 0
    .long 0xA9047FFF         # stp xzr, xzr, [sp, #64]   FreeBSD ext[0..1] = 0
    .long 0xA9057FFF         # stp xzr, xzr, [sp, #80]   FreeBSD ext[2..3] = 0
    WORDS_END
    mov rbx, qword ptr [rip + g_code_len]   # filter loop:
    WORDS
    .long 0x710006DF         # cmp w22, #1
    .long 0x1A9F07E9         # cset w9, ne
    .long 0x2A2903E9         # mvn w9, w9                EVFILT_READ (-1) or EVFILT_WRITE (-2)
    .long 0x790053E9         # strh w9, [sp, #40]
    WORDS_END
    # Delete phase: skip if op == 2 (epollAdd)
    mov edi, 0x71000A9F; call a64_word_b_eq # cmp w20, #2 ; b.eq skip_del
    mov r12, rax
    WORDS
    .long 0x52800049         # mov w9, #2                EV_DELETE
    .long 0x790057E9         # strh w9, [sp, #42]
    .long 0xAA1303E0         # mov x0, x19
    .long 0x910083E1         # add x1, sp, #32
    .long 0xD2800022         # mov x2, #1
    .long 0xD2800003         # mov x3, #0
    .long 0xD2800004         # mov x4, #0
    .long 0xD2800005         # mov x5, #0
    WORDS_END
    mov esi, 363
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov esi, 560
1:  xor edi, edi; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_word_b_eq # cmp x0, #0 ; b.eq skip_del
    mov r13, rax
    mov edi, 0xB100081F; call a64_word_b_ne # cmn x0, #2 (-ENOENT) ; b.ne done
    push rax                                # [del_err]
    # skip_del:
    mov edi, r12d; call a64_patch_b19_here
    mov edi, r13d; call a64_patch_b19_here
    # Add phase: only if (w21 & w22) != 0
    mov edi, 0x6A1602BF; call a64_word_b_eq # tst w21, w22 ; b.eq next_filt
    mov r14, rax
    WORDS
    .long 0x528000A9         # mov w9, #5                EV_ADD | EV_ENABLE
    .long 0x528004AA         # mov w10, #37              EV_ADD | EV_ENABLE | EV_CLEAR (EPOLLET)
    .long 0x710002BF         # cmp w21, #0
    .long 0x1A89B149         # csel w9, w10, w9, lt
    .long 0x790057E9         # strh w9, [sp, #42]
    .long 0xAA1303E0         # mov x0, x19
    .long 0x910083E1         # add x1, sp, #32
    .long 0xD2800022         # mov x2, #1
    .long 0xD2800003         # mov x3, #0
    .long 0xD2800004         # mov x4, #0
    .long 0xD2800005         # mov x5, #0
    WORDS_END
    mov esi, 363
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 2f
    mov esi, 560
2:  xor edi, edi; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_word_b_ne # cmp x0, #0 ; b.ne done
    mov r15, rax
    # next_filt:
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0x710012DF, 0x52800096  # cmp w22, #4 ; mov w22, #4
    call a64_b_ne                           # b.ne filter loop
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    call a64_zero_x0                        # mov x0, #0
    # done:
    pop rdi; call a64_patch_b19_here        # [del_err]
    mov edi, r15d; call a64_patch_b19_here
    WORD_PAIR 0xA9415BF5, 0xA8C653F3        # ldp x21, x22, [sp, #16] ; ldp x19, x20, [sp], #96
    call a64_ret

    # op 5: epollWait -> kevent (4096B eventlist + 16B timespec) with fd deduplication (#179, #527)
    # op 6: epollWaitEvents -> same with Linux-compatible event masks in x5 (#654)
    mov edi, dword ptr [rbp - 28]; call a64_patch_b19_here
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0 (NULL out_events for op 5)
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19_here
    WORDS
    .long 0xA9BD53F3         # stp x19, x20, [sp, #-48]!
    .long 0xA9015BF5         # stp x21, x22, [sp, #16]
    .long 0xA90263F7         # stp x23, x24, [sp, #32]
    .long 0xD14007FF         # sub sp, sp, #4096
    .long 0xD10043FF         # sub sp, sp, #16
    .long 0xAA0103F3         # mov x19, x1 (kq)
    .long 0xAA0203F4         # mov x20, x2 (out_fds)
    .long 0xAA0303F5         # mov x21, x3 (out_len)
    .long 0xAA0403F6         # mov x22, x4 (timeout_ms)
    .long 0xAA0503F7         # mov x23, x5 (out_events or NULL)
    .long 0xF10002BF         # cmp x21, #0
    WORDS_END
    call a64_b_le; mov r12, rax             # b.le w_zero
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 3f
    mov edi, 0xF10202BF; call a64_word_b_ls # cmp x21, #128 (128 * 32B = 4096B)
    mov r13, rax
    mov edi, 0xD2801015; call a64_emit32    # mov x21, #128
    jmp 4f
3:  mov edi, 0xF10102BF; call a64_word_b_ls # cmp x21, #64 (64 * 64B = 4096B)
    mov r13, rax
    mov edi, 0xD2800815; call a64_emit32    # mov x21, #64
4:  mov edi, r13d; call a64_patch_b19_here
    mov edi, 0xF10002DF; call a64_word_b_lt # cmp x22, #0 ; b.lt inf_timeout
    mov r13, rax
    WORD_PAIR 0xD2807D09, 0x9AC90ACA        # mov x9, #1000 ; udiv x10, x22, x9
    mov edi, 0x9B09D94B; call a64_emit32    # msub x11, x10, x9, x22
    mov edi, 12; mov esi, 1000000; call a64_mov_imm64
    WORD_PAIR 0x9B0C7D6B, 0xF90003EA        # mul x11, x11, x12 ; str x10, [sp, #0]
    WORD_PAIR 0xF90007EB, 0x910003F6        # str x11, [sp, #8] ; mov x22, sp
    call a64_emit_b_ph; mov r14, rax
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0xD2800016; call a64_emit32    # mov x22, #0 (NULL timeout)
    mov edi, r14d; call a64_patch_b26_here
    mov rbx, qword ptr [rip + g_code_len]   # retry:
    WORDS
    .long 0xAA1303E0         # mov x0, x19 (kq)
    .long 0xD2800001         # mov x1, #0 (changelist = NULL)
    .long 0xD2800002         # mov x2, #0 (nchanges = 0)
    .long 0x910043E3         # add x3, sp, #16 (eventlist)
    .long 0xAA1503E4         # mov x4, x21 (nevents)
    .long 0xAA1603E5         # mov x5, x22 (timeout)
    WORDS_END
    mov esi, 363
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 5f
    mov esi, 560
5:  xor edi, edi; call a64_emit_syscall_checked
    mov edi, 0xB100101F; call a64_word_b_eq # cmn x0, #4 (-EINTR) ; b.eq retry
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, 0xF100001F; call a64_word_b_le # cmp x0, #0 ; b.le w_ret
    mov r13, rax
    # O(N) fast path when all returned kevents have filter == EVFILT_READ (-1)
    # (kqueue guarantees unique ident per filter); splits on out_events == NULL (op 5)
    # to skip bitmask translation, falling back to O(N^2) dedup only if another filter is seen.
    WORD_PAIR 0xD2800009, 0x910043EA        # mov x9, #0 (i) ; add x10, sp, #16 (&eventlist[0])
    mov edi, 23; call a64_emit_cbnz_ph      # cbnz x23, fast_ev_loop
    mov r14, rax

    # fast_null_loop (op 5: out_events == NULL, O(N) EVFILT_READ fast path):
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xEB00013F; call a64_word_b_hs # cmp x9, x0 ; b.hs w_ret (x0 already == N)
    mov dword ptr [rbp - 36], eax
    mov edi, 0xA8C23D4E                     # ldp x14, x15, [x10], #32 (macOS 32B: ident + filter/flags)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 7f
    mov edi, 0xA8C43D4E                     # ldp x14, x15, [x10], #64 (FreeBSD 64B: ident + filter/flags)
7:  call a64_emit32
    WORDS
    .long 0x13003DEF         # sxth w15, w15 (kevent.filter)
    .long 0x310005FF         # cmn w15, #1 (EVFILT_READ == -1?)
    WORDS_END
    call a64_b_ne; mov dword ptr [rbp - 40], eax # b.ne slow_enter
    WORD_PAIR 0xF8297A8E, 0x91000529        # str x14, [x20, x9, lsl #3] ; add x9, x9, #1
    mov edi, ebx; call a64_emit_b_to        # b fast_null_loop

    # fast_ev_loop (op 6: out_events != NULL, O(N) EVFILT_READ fast path):
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1 (hoisted EPOLLIN base mask)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xEB00013F; call a64_word_b_hs # cmp x9, x0 ; b.hs w_ret (x0 already == N)
    mov dword ptr [rbp - 44], eax
    mov edi, 0xA8C23D4E                     # ldp x14, x15, [x10], #32 (macOS 32B: ident + filter/flags)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 8f
    mov edi, 0xA8C43D4E                     # ldp x14, x15, [x10], #64 (FreeBSD 64B: ident + filter/flags)
8:  call a64_emit32
    WORDS
    .long 0x13003DF0         # sxth w16, w15 (kevent.filter)
    .long 0x3100061F         # cmn w16, #1 (EVFILT_READ == -1?)
    WORDS_END
    call a64_b_ne; mov dword ptr [rbp - 48], eax # b.ne slow_enter
    WORDS
    .long 0x120101F0         # and w16, w15, #0x80000000 (EV_EOF in flags bit 15 -> w15 bit 31)
    .long 0x120201EF         # and w15, w15, #0x40000000 (EV_ERROR in flags bit 14 -> w15 bit 30)
    .long 0x2A504971         # orr w17, w11, w16, lsr #18 (EPOLLIN | EPOLLRDHUP=0x2000)
    .long 0x2A4F6E31         # orr w17, w17, w15, lsr #27 (| EPOLLERR=0x8, zero-extends x17)
    .long 0xF8297A8E         # str x14, [x20, x9, lsl #3] (out_fds[i])
    .long 0xF8297AF1         # str x17, [x23, x9, lsl #3] (out_events[i])
    .long 0x91000529         # add x9, x9, #1
    WORDS_END
    mov edi, ebx; call a64_emit_b_to        # b fast_ev_loop

    # slow_enter: fallback to O(N^2) dedup starting at i = x9, stored = x9 (#179, #527, #654)
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19_here
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19_here
    WORD_PAIR 0xAA0903EC, 0x910043EB        # mov x12, x9 (stored = i) ; add x11, sp, #16
    mov r14, qword ptr [rip + g_code_len]   # outer:
    mov edi, 0xEB00013F; call a64_word_b_hs # cmp x9, x0 ; b.hs dedup_done
    mov r15, rax
    mov edi, 0x8B09156A                     # add x10, x11, x9, lsl #5 (macOS 32B)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 6f
    mov edi, 0x8B09196A                     # add x10, x11, x9, lsl #6 (FreeBSD 64B)
6:  call a64_emit32
    # Skip filter/flag-to-EPOLL translation when out_events == NULL (op 5)
    mov edi, 23; call a64_emit_cbz_ph       # cbz x23, skip_xlat
    mov dword ptr [rbp - 52], eax
    # Translate kevent.filter (+8) & flags (+10) -> Linux mask in x15 (EPOLLIN=1, EPOLLOUT=4, EPOLLERR=8, EPOLLRDHUP=8192)
    WORDS
    .long 0x79C0114F         # ldrsh w15, [x10, #8] (kevent.filter)
    .long 0x79401550         # ldrh w16, [x10, #10] (kevent.flags)
    .long 0xD2800011         # mov x17, #0
    .long 0x310005FF         # cmn w15, #1 (EVFILT_READ == -1)
    .long 0x5280002E         # mov w14, #1 (EPOLLIN)
    .long 0x9A9101D1         # csel x17, x14, x17, eq
    .long 0x310009FF         # cmn w15, #2 (EVFILT_WRITE == -2)
    .long 0x5280008E         # mov w14, #4 (EPOLLOUT)
    .long 0x9A9101D1         # csel x17, x14, x17, eq
    .long 0x7211021F         # tst w16, #0x8000 (EV_EOF)
    .long 0xB273022E         # orr x14, x17, #0x2000 (EPOLLRDHUP)
    .long 0x9A9111D1         # csel x17, x14, x17, ne
    .long 0x7212021F         # tst w16, #0x4000 (EV_ERROR)
    .long 0xB27D022E         # orr x14, x17, #0x8 (EPOLLERR)
    .long 0x9A9111CF         # csel x15, x14, x17, ne
    WORDS_END
    # skip_xlat:
    mov edi, dword ptr [rbp - 52]; call a64_patch_b19_here
    WORD_PAIR 0xF940014A, 0xD280000D        # ldr x10, [x10, #0] (kevent.ident) ; mov x13, #0 (j)
    mov rbx, qword ptr [rip + g_code_len]   # inner:
    mov edi, 0xEB0C01BF; call a64_word_b_hs # cmp x13, x12 ; b.hs do_store
    push rax                                # [to_store]
    mov edi, 0xF86D7A8E; call a64_emit32    # ldr x14, [x20, x13, lsl #3]
    mov edi, 0xEB0A01DF; call a64_word_b_ne # cmp x14, x10 ; b.ne next_j
    push rax                                # [next_j]
    # Duplicate fd at index x13: OR translated event mask into out_events[x13] if non-NULL
    WORDS
    .long 0xB4000097         # cbz x23, +16 (skip merge when NULL)
    .long 0xF86D7AEE         # ldr x14, [x23, x13, lsl #3]
    .long 0xAA0F01CE         # orr x14, x14, x15
    .long 0xF82D7AEE         # str x14, [x23, x13, lsl #3]
    WORDS_END
    call a64_emit_b_ph; push rax            # [to_next] b skip_dup
    # next_j:
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here # [next_j]
    mov edi, 0x910005AD; call a64_emit32    # add x13, x13, #1
    mov edi, ebx; call a64_emit_b_to        # b inner
    # do_store:
    pop rbx                                 # rbx = [to_next] (b26)
    pop rax                                 # discard [next_j]
    pop rdi; call a64_patch_b19_here        # [to_store]
    WORDS
    .long 0xF82C7A8A         # str x10, [x20, x12, lsl #3]
    .long 0xB4000057         # cbz x23, +8 (skip out_events when NULL)
    .long 0xF82C7AEF         # str x15, [x23, x12, lsl #3]
    .long 0x9100058C         # add x12, x12, #1
    WORDS_END
    # skip_dup:
    mov edi, ebx; call a64_patch_b26_here   # [to_next]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, r14d; call a64_emit_b_to       # b outer
    # dedup_done:
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 0xAA0C03E0; call a64_emit32    # mov x0, x12
    call a64_emit_b_ph; mov r14, rax        # b w_ret
    # w_zero:
    mov edi, r12d; call a64_patch_b19_here
    call a64_zero_x0
    # w_ret:
    mov edi, r13d; call a64_patch_b19_here
    mov edi, r14d; call a64_patch_b26_here
    mov edi, dword ptr [rbp - 36]; call a64_patch_b19_here
    mov edi, dword ptr [rbp - 44]; call a64_patch_b19_here
    WORDS
    .long 0x910043FF         # add sp, sp, #16
    .long 0x914007FF         # add sp, sp, #4096
    .long 0xA94263F7         # ldp x23, x24, [sp, #32]
    .long 0xA9415BF5         # ldp x21, x22, [sp, #16]
    .long 0xA8C353F3         # ldp x19, x20, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END
.Lne_a64_done:

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- ARM64 NEON Overlapping Safe Bulk Byte Copy ---
# HELPER_NET_COPY_BYTES(x0=dst_ptr, x1=dst_cap, x2=dstOff, x3=src_ptr, x4=src_cap, x5=len) -> x0=dstOff+copied
a64_emit_net_copy_bytes:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_COPY_BYTES * 8], rax

    mov edi, 0xF100005F; call a64_word_b_lt # cmp x2, #0 ; b.lt ret_off
    mov dword ptr [rbp - 4], eax
    mov edi, 0xEB01005F; call a64_word_b_ge # cmp x2, x1 ; b.ge ret_off
    mov dword ptr [rbp - 8], eax
    mov edi, 0xF10000BF; call a64_word_b_le # cmp x5, #0 ; b.le ret_off
    mov dword ptr [rbp - 12], eax
    WORDS
    .long 0xCB020029         # sub x9, x1, x2 (avail = dst_cap - dstOff)
    .long 0xEB0900BF         # cmp x5, x9
    .long 0x9A8930A5         # csel x5, x5, x9, lo (len = min(len, avail))
    .long 0xEB0400BF         # cmp x5, x4
    .long 0x9A8430A5         # csel x5, x5, x4, lo (len = min(len, src_cap))
    .long 0x8B050046         # add x6, x2, x5 (ret = dstOff + copied)
    .long 0x8B020000         # add x0, x0, x2 (dst = dst_ptr + dstOff)
    # Overlap check (#141): if 0 < (dst - src) < len, copy backward; if dst == src, return immediately!
    .long 0xCB030009         # sub x9, x0, x3 (dst - src)
    WORDS_END
    mov edi, 9; call a64_emit_cbz_ph; push rax # [eq] dst == src -> return x6
    mov edi, 0xEB05013F; call a64_word_b_hs # cmp x9, x5 ; b.hs fwd_path
    push rax                                # [fwd]
    WORDS
    .long 0x8B050000         # add x0, x0, x5 (dst_end)
    .long 0x8B050063         # add x3, x3, x5 (src_end)
    .long 0xF100413F         # cmp x9, #16
    WORDS_END
    call a64_b_lo; mov r12, rax             # b.lo b1 (stride < 16 -> byte backward)
    mov rbx, qword ptr [rip + g_code_len]   # b16:
    mov edi, 0xF10040BF; call a64_word_b_lo # cmp x5, #16 ; b.lo b1
    mov r13, rax
    WORDS
    .long 0x3CDF0C60         # ldr q0, [x3, #-16]!
    .long 0x3C9F0C00         # str q0, [x0, #-16]!
    .long 0xD10040A5         # sub x5, x5, #16
    WORDS_END
    mov edi, ebx; call a64_emit_b_to
    # b1:
    mov edi, r12d; call a64_patch_b19_here
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 5; call a64_emit_cbz_ph; mov r12, rax
    mov rbx, qword ptr [rip + g_code_len]   # b1l:
    WORDS
    .long 0x385FFC69         # ldrb w9, [x3, #-1]!
    .long 0x381FFC09         # strb w9, [x0, #-1]!
    .long 0xF10004A5         # subs x5, x5, #1
    WORDS_END
    call a64_b_ne; mov edi, eax; mov esi, ebx; call a64_patch_b19
    # bdone:
    mov edi, r12d; call a64_patch_b19_here
    pop rbx                                 # [fwd]
    pop rdi; call a64_patch_b19_here        # [eq]
    WORD_PAIR 0xAA0603E0, 0xD65F03C0        # mov x0, x6 ; ret
    # fwd_path:
    mov edi, ebx; call a64_patch_b19_here
    # 16..32B overlapping NEON (zero loops, zero byte tail!)
    mov edi, 0xF10040BF; call a64_emit32       # cmp x5, #16
    call a64_b_lo; mov r14, rax                # b.lo tail8
    mov edi, 0xF10080BF; call a64_word_b_hi    # cmp x5, #32 ; b.hi chk64
    mov r12, rax
    WORDS
    .long 0x3DC00060         # ldr q0, [x3]
    .long 0xD10040A9         # sub x9, x5, #16
    .long 0x3CE96861         # ldr q1, [x3, x9]
    .long 0x3D800000         # str q0, [x0]
    .long 0x3CA96801         # str q1, [x0, x9]
    .long 0xAA0603E0         # mov x0, x6
    .long 0xD65F03C0         # ret
    WORDS_END
    # 33..64B overlapping NEON (zero loops, zero byte tail!)
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xF10100BF; call a64_word_b_hi    # cmp x5, #64 ; b.hi loop64
    mov r12, rax
    WORDS
    .long 0xAD400460         # ldp q0, q1, [x3]
    .long 0xD10080A9         # sub x9, x5, #32
    .long 0x8B09006A         # add x10, x3, x9
    .long 0x8B09000B         # add x11, x0, x9
    .long 0xAD400D42         # ldp q2, q3, [x10]
    .long 0xAD000400         # stp q0, q1, [x0]
    .long 0xAD000D62         # stp q2, q3, [x11]
    .long 0xAA0603E0         # mov x0, x6
    .long 0xD65F03C0         # ret
    WORDS_END
    # 64B/iter NEON loop
    mov edi, r12d; call a64_patch_b19_here
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xF10100BF; call a64_word_b_lo    # cmp x5, #64 ; b.lo tail32
    mov r12, rax
    WORDS
    .long 0xACC10460         # ldp q0, q1, [x3], #32
    .long 0xACC10C62         # ldp q2, q3, [x3], #32
    .long 0xAC810400         # stp q0, q1, [x0], #32
    .long 0xAC810C02         # stp q2, q3, [x0], #32
    .long 0xD10100A5         # sub x5, x5, #64
    WORDS_END
    mov edi, ebx; call a64_emit_b_to
    # 32B tail
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xF10080BF; call a64_word_b_lo    # cmp x5, #32 ; b.lo tail16
    mov r12, rax
    WORD_PAIR 0xACC10460, 0xAC810400           # ldp q0, q1, [x3], #32 ; stp q0, q1, [x0], #32
    mov edi, 0xD10080A5; call a64_emit32       # sub x5, x5, #32
    # 16B tail
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xF10040BF; call a64_word_b_lo    # cmp x5, #16 ; b.lo tail8
    mov r12, rax
    WORD_PAIR 0x3CC10460, 0x3C810400           # ldr q0, [x3], #16 ; str q0, [x0], #16
    mov edi, 0xD10040A5; call a64_emit32       # sub x5, x5, #16
    # 8B tail
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0xF10020BF; call a64_word_b_lo    # cmp x5, #8 ; b.lo tail1
    mov r12, rax
    WORD_PAIR 0xF8408469, 0xF8008409           # ldr x9, [x3], #8 ; str x9, [x0], #8
    mov edi, 0xD10020A5; call a64_emit32       # sub x5, x5, #8
    # 1B tail
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 5; call a64_emit_cbz_ph; mov r13, rax # cbz x5, done
    mov rbx, qword ptr [rip + g_code_len]
    WORD_PAIR 0x38401469, 0x38001409           # ldrb w9, [x3], #1 ; strb w9, [x0], #1
    mov edi, 0xD10004A5; call a64_emit32       # sub x5, x5, #1
    mov edi, 5; call a64_emit_cbnz_ph          # cbnz x5, 1b
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19_here
    WORD_PAIR 0xAA0603E0, 0xD65F03C0           # mov x0, x6 ; ret
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 4]; call a64_patch_b19
    mov edi, dword ptr [rbp - 8]; call a64_patch_b19
    mov edi, dword ptr [rbp - 12]; call a64_patch_b19
    WORD_PAIR 0xAA0203E0, 0xD65F03C0           # mov x0, x2 ; ret

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- ARM64 NEON 16-Byte SIMD "\r\n\r\n" Scanner ---
a64_emit_net_find_hdr:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_FIND_HDR * 8], rax

    WORDS
    .long 0xF100005F         # cmp x2, #0
    .long 0x9A9FA042         # csel x2, x2, xzr, ge (clamp negative start to 0)
    .long 0xF100007F         # cmp x3, #0 (#655)
    .long 0x9A9FA063         # csel x3, x3, xzr, ge (clamp negative limit to 0)
    .long 0xEB01007F         # cmp x3, x1
    .long 0x9A813063         # csel x3, x3, x1, lo (limit = min(limit, buf_cap))
    .long 0xCB020069         # sub x9, x3, x2
    .long 0xF100113F         # cmp x9, #4
    WORDS_END
    call a64_b_lt; mov dword ptr [rbp - 4], eax # b.lt ret_zero
    WORDS
    .long 0x8B030006         # add x6, x0, x3 (end = buf + limit)
    .long 0x8B020007         # add x7, x0, x2 (p = buf + start)
    .long 0x91000CE7         # add x7, x7, #3 (p = buf + start + 3)
    .long 0x528141AC         # mov w12, #0x0a0d
    .long 0x72A141AC         # movk w12, #0x0a0d, lsl #16 ("\r\n\r\n")
    .long 0xF1004D3F         # cmp x9, #19 (3 + 16: min len for 16B NEON + overlapping tail)
    WORDS_END
    call a64_b_lt; mov r12, rax                # b.lt scalar_loop
    WORD_PAIR 0x4F00E541, 0xD10040C8           # movi.16b v1, #0x0a ('\n') ; sub x8, x6, #16 (last_p = end - 16)

    mov rbx, qword ptr [rip + g_code_len]      # vec_loop:
    WORDS
    .long 0x3DC000E0         # ldr q0, [x7]
    .long 0x3CDFE0E3         # ldur q3, [x7, #-2] (2-byte-shifted '\n' eliminates false header hits)
    .long 0x6E218C00         # cmeq.16b v0, v0, v1
    .long 0x6E218C63         # cmeq.16b v3, v3, v1
    .long 0x4E231C00         # and.16b v0, v0, v3
    .long 0x0F0C8400         # shrn.8b v0, v0, #4
    .long 0x9E660009         # fmov x9, d0
    WORDS_END
    call a64_cbz_x9; mov r13, rax              # cbz x9, next_vec
    mov r14, qword ptr [rip + g_code_len]      # inner_match:
    WORDS
    .long 0xDAC0012A         # rbit x10, x9
    .long 0xDAC0114A         # clz x10, x10
    .long 0xD342FD4A         # lsr x10, x10, #2 (lane index 0..15)
    .long 0x8B0A00EB         # add x11, x7, x10
    .long 0xB85FD16D         # ldur w13, [x11, #-3]
    .long 0x6B0C01BF         # cmp w13, w12
    WORDS_END
    call a64_b_eq; mov dword ptr [rbp - 8], eax # b.eq found_vec
    WORD_PAIR 0xD37EF54A, 0xD28001ED           # lsl x10, x10, #2 ; mov x13, #0xf
    WORD_PAIR 0x9ACA21AD, 0x8A2D0129           # lsl x13, x13, x10 ; bic x9, x9, x13
    call a64_cbnz_x9                           # cbnz x9, inner_match
    call a64_patch_b19_r14
    # next_vec:
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0xEB0800FF; call a64_word_b_eq    # cmp x7, x8 (just scanned end - 16?) ; b.eq ret_zero
    mov dword ptr [rbp - 20], eax
    WORDS
    .long 0x910040E7         # add x7, x7, #16
    .long 0xEB0800FF         # cmp x7, x8
    .long 0x9A8830E7         # csel x7, x7, x8, lo (clamp to overlapping final window end - 16)
    WORDS_END
    mov edi, ebx; call a64_emit_b_to           # b vec_loop

    # scalar_loop (only when 4 <= len < 19):
    mov edi, r12d; call a64_patch_b19_here
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xEB0600FF; call a64_word_b_hs    # cmp x7, x6 ; b.hs ret_zero
    mov dword ptr [rbp - 12], eax
    WORD_PAIR 0x394000E9, 0x7100293F           # ldrb w9, [x7] ; cmp w9, #0x0a
    call a64_b_ne; mov r13, rax                # b.ne next_byte
    WORD_PAIR 0xB85FD0ED, 0x6B0C01BF           # ldur w13, [x7, #-3] ; cmp w13, w12
    call a64_b_eq; mov dword ptr [rbp - 16], eax # b.eq found_scalar
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0x910004E7; call a64_emit32       # add x7, x7, #1
    mov edi, ebx; call a64_emit_b_to

    mov edi, dword ptr [rbp - 8]; call a64_patch_b19_here
    WORD_PAIR 0xCB000160, 0x91000400           # sub x0, x11, x0 ; add x0, x0, #1
    call a64_ret

    mov edi, dword ptr [rbp - 16]; call a64_patch_b19_here
    WORD_PAIR 0xCB0000E0, 0x91000400           # sub x0, x7, x0 ; add x0, x0, #1
    call a64_ret

    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 4]; call a64_patch_b19
    mov edi, dword ptr [rbp - 12]; call a64_patch_b19
    mov edi, dword ptr [rbp - 20]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xD65F03C0           # mov x0, #0 ; ret

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- ARM64 NEON Overlapping Safe Byte-Range Equality ---
# HELPER_NET_EQ_BYTES(x0=buf_ptr, x1=buf_cap, x2=offA, x3=offB, x4=len) -> x0=1/0
a64_emit_net_eq_bytes:
    push rbp
    mov rbp, rsp
    sub rsp, 48
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_EQ_BYTES * 8], rax

    mov edi, 0xF100009F; call a64_word_b_lt    # cmp x4, #0
    mov dword ptr [rbp - 4], eax  # b.lt ret_false
    call a64_b_eq; mov dword ptr [rbp - 8], eax # b.eq ret_true
    mov edi, 0xF100005F; call a64_word_b_lt    # cmp x2, #0
    mov dword ptr [rbp - 12], eax # b.lt ret_false
    mov edi, 0xF100007F; call a64_word_b_lt    # cmp x3, #0
    mov dword ptr [rbp - 16], eax # b.lt ret_false
    WORD_PAIR 0x8B040049, 0xEB01013F  # add x9, x2, x4 ; cmp x9, x1
    call a64_b_hi; mov dword ptr [rbp - 20], eax  # b.hi ret_false
    WORD_PAIR 0x8B040069, 0xEB01013F  # add x9, x3, x4 ; cmp x9, x1
    call a64_b_hi; mov dword ptr [rbp - 24], eax  # b.hi ret_false
    mov edi, 0x8B020006; call a64_emit32    # add x6, x0, x2 (pA)
    mov edi, 0x8B030007; call a64_emit32    # add x7, x0, x3 (pB)
    # 16..32B NEON overlapping compare
    mov edi, 0xF100409F; call a64_word_b_lo    # cmp x4, #16
    mov r14, rax # b.lo .L8
    mov edi, 0xF100809F; call a64_word_b_hi    # cmp x4, #32
    mov r12, rax # b.hi .Lchk64
    WORDS
    .long 0x3DC000C0         # ldr q0, [x6]
    .long 0x3DC000E1         # ldr q1, [x7]
    .long 0x6E211C00         # eor.16b v0, v0, v1
    .long 0xD1004089         # sub x9, x4, #16
    .long 0x3CE968C2         # ldr q2, [x6, x9]
    .long 0x3CE968E3         # ldr q3, [x7, x9]
    .long 0x6E231C42         # eor.16b v2, v2, v3
    .long 0x4EA21C00         # orr.16b v0, v0, v2
    .long 0x9E660009         # fmov x9, d0
    .long 0x4E183C0A         # mov.d x10, v0[1]
    .long 0xAA0A0129         # orr x9, x9, x10
    .long 0xF100013F         # cmp x9, #0
    .long 0x9A9F17E0         # cset x0, eq
    .long 0xD65F03C0         # ret
    WORDS_END
    # 33..64B NEON overlapping compare (covers 37..64B HTTP requests in ~2.5ns!)
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xF101009F; call a64_word_b_hi    # cmp x4, #64
    mov r12, rax # b.hi .L32loop
    WORDS
    .long 0xAD4004C0         # ldp q0, q1, [x6]
    .long 0xAD400CE2         # ldp q2, q3, [x7]
    .long 0x6E221C00         # eor.16b v0, v0, v2
    .long 0x6E231C21         # eor.16b v1, v1, v3
    .long 0x4EA11C00         # orr.16b v0, v0, v1
    .long 0xD1008089         # sub x9, x4, #32
    .long 0x8B0900CA         # add x10, x6, x9
    .long 0x8B0900EB         # add x11, x7, x9
    .long 0xAD400D42         # ldp q2, q3, [x10]
    .long 0xAD401564         # ldp q4, q5, [x11]
    .long 0x6E241C42         # eor.16b v2, v2, v4
    .long 0x6E251C63         # eor.16b v3, v3, v5
    .long 0x4EA21C00         # orr.16b v0, v0, v2
    .long 0x4EA31C00         # orr.16b v0, v0, v3
    .long 0x9E660009         # fmov x9, d0
    .long 0x4E183C0A         # mov.d x10, v0[1]
    .long 0xAA0A0129         # orr x9, x9, x10
    .long 0xF100013F         # cmp x9, #0
    .long 0x9A9F17E0         # cset x0, eq
    .long 0xD65F03C0         # ret
    WORDS_END
    # .L32loop:
    mov edi, r12d; call a64_patch_b19_here
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xF100809F; call a64_word_b_lo    # cmp x4, #32
    mov r12, rax # b.lo .L8
    WORDS
    .long 0xACC104C0         # ldp q0, q1, [x6], #32
    .long 0xACC10CE2         # ldp q2, q3, [x7], #32
    .long 0x6E221C00         # eor.16b v0, v0, v2
    .long 0x6E231C21         # eor.16b v1, v1, v3
    .long 0x4EA11C00         # orr.16b v0, v0, v1
    .long 0x9E660009         # fmov x9, d0
    .long 0x4E183C0A         # mov.d x10, v0[1]
    .long 0xAA0A0129         # orr x9, x9, x10
    WORDS_END
    call a64_cbnz_x9; mov dword ptr [rbp - 28], eax # cbnz x9, ret_false
    mov edi, 0xD1008084; call a64_emit32    # sub x4, x4, #32
    mov edi, ebx; call a64_emit_b_to
    # .L8:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xF100209F; call a64_word_b_lo    # cmp x4, #8
    mov r12, rax # b.lo .L1
    WORD_PAIR 0xF84084C9, 0xF84084EA  # ldr x9, [x6], #8 ; ldr x10, [x7], #8
    mov edi, 0xEB0A013F; call a64_word_b_ne  # cmp x9, x10
    mov dword ptr [rbp - 32], eax # b.ne ret_false
    mov edi, 0xD1002084; call a64_emit32    # sub x4, x4, #8
    mov edi, ebx; call a64_emit_b_to
    # .L1:
    mov edi, r12d; call a64_patch_b19_here
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 4; call a64_emit_cbz_ph; mov r13, rax # cbz x4, ret_true
    WORD_PAIR 0x384014C9, 0x384014EA  # ldrb w9, [x6], #1 ; ldrb w10, [x7], #1
    mov edi, 0x6B0A013F; call a64_word_b_ne  # cmp w9, w10
    mov dword ptr [rbp - 36], eax # b.ne ret_false
    mov edi, 0xD1000484; call a64_emit32    # sub x4, x4, #1
    mov edi, ebx; call a64_emit_b_to
    # ret_true:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8]; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    WORD_PAIR 0xD2800020, 0xD65F03C0  # mov x0, #1 ; ret
    # ret_false:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 4]; call a64_patch_b19
    mov edi, dword ptr [rbp - 12]; call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 20]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 28]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 36]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xD65F03C0  # mov x0, #0 ; ret

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- ARM64 Native Batch UDP Helper (macOS recvmsg_x/sendmsg_x | Linux recvmmsg/sendmmsg) ---
# HELPER_NET_UDP_BATCH(x0=fd|(isSend<<32), x1=bufs_ptr, x2=peers_ptr, x3=lens_ptr, x4=count, x5=stride) -> x0
a64_emit_net_udp_batch:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_UDP_BATCH * 8], rax

    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je .Lnub_a64_fbsd

    # Prologue: save x29,x30,x19..x24 (64B) + reserve 2560B (2048B msgs + 512B iovs)
    WORDS
    .long 0xA9BC7BFD         # stp x29, x30, [sp, #-64]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xA90363F7         # stp x23, x24, [sp, #48]
    .long 0xD12803FF         # sub sp, sp, #2560
    .long 0xAA0003F3         # mov x19, x0 (fd | (isSend << 32))
    .long 0xAA0103F4         # mov x20, x1 (bufs_ptr)
    .long 0xAA0203F5         # mov x21, x2 (peers_ptr)
    .long 0xAA0303F6         # mov x22, x3 (lens_ptr)
    .long 0xAA0403F7         # mov x23, x4 (count 1..32)
    .long 0xAA0503F8         # mov x24, x5 (stride)
    WORDS_END

    # Populate msgs[0..count-1] & iovs[0..count-1] (hoisted constants + stp paired stores!)
    WORD_PAIR 0x910003EC, 0xD280000B  # mov x12, sp (&msgs[0]) ; mov x11, #0 (i = 0)
    WORD_PAIR 0xD360FE69, 0xD2800031  # lsr x9, x19, #32 (isSend) ; mov x17, #1 (hoisted msg_iovlen = 1)
    mov rbx, qword ptr [rip + g_code_len]   # .Lsetup:
    mov edi, 0xEB17017F; call a64_word_b_hs    # cmp x11, x23
    mov r12, rax # b.hs .Ldo_sys
    # Compute msg_ptr in x10: macOS 56B (msghdr_x), Linux 64B (mmsghdr)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0x8B0B198A; call a64_emit32    # add x10, x12, x11, lsl #6 (i * 64)
    jmp 2f
1:
    WORD_PAIR 0xD2800710, 0x9B10316A  # mov x16, #56 ; madd x10, x11, x16, x12 (sp + i*56)
2:
    WORD_PAIR 0x9B18516D, 0x8B0B12AE  # madd x13, x11, x24, x20 (bufs + i*stride) ; add x14, x21, x11, lsl #4 (peers + i*16)
    WORD_PAIR 0x912003EF, 0x8B0B11EF  # add x15, sp, #2048 ; add x15, x15, x11, lsl #4 (&iovs[i])
    call a64_cbnz_x9; mov r13, rax # cbnz x9, .Lsend_len
    mov edi, 0xA90061ED; call a64_word_b    # stp x13, x24, [x15, #0] (iov_base, recv iov_len=stride)
    mov r14, rax
    mov edi, r13d; call a64_patch_b19_here
    WORDS
    .long 0xF90001ED         # str x13, [x15, #0] (iov_base)
    .long 0xF86B7AD0         # ldr x16, [x22, x11, lsl #3] (lens[i])
    .long 0xF100021F         # cmp x16, #0
    .long 0x9A9FA210         # csel x16, x16, xzr, ge
    .long 0xEB18021F         # cmp x16, x24
    .long 0x9A983210         # csel x16, x16, x24, lo
    .long 0xF90005F0         # str x16, [x15, #8] (send iov_len = clamped lens[i])
    WORDS_END
    mov edi, r14d; call a64_patch_b26_here
    WORDS
    .long 0xD2800210         # mov x16, #16 (msg_namelen)
    .long 0xA900414E         # stp x14, x16, [x10, #0]  (msg_name, msg_namelen)
    .long 0xA901454F         # stp x15, x17, [x10, #16] (msg_iov, msg_iovlen=1)
    .long 0xA9027D5F         # stp xzr, xzr, [x10, #32] (ctrl=0, ctrllen/flags=0)
    .long 0xF900195F         # str xzr, [x10, #48] (datalen/pad=0)
    WORDS_END
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    mov edi, 0xF9001D5F; call a64_emit32    # str xzr, [x10, #56] (Linux mmsghdr.msg_len=0)
3:  mov edi, 0x9100056B; call a64_emit32    # add x11, x11, #1
    mov edi, ebx; call a64_emit_b_to

    # .Ldo_sys:
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0x92407A60, 0x910003E1  # and x0, x19, #0x7fffffff (fd) ; mov x1, sp (&msgs[0])
    WORD_PAIR 0xAA1703E2, 0xD360FE69  # mov x2, x23 (count) ; lsr x9, x19, #32 (isSend)
    call a64_cbnz_x9; mov r12, rax # cbnz x9, .Ldo_send

    # --- RECV BATCH ---
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 4f
    WORD_PAIR 0xD2800803, 0xD2800004  # mov x3, #0x40 (Linux MSG_DONTWAIT) ; mov x4, #0 (timeout = NULL)
    mov edi, 243; xor esi, esi; call a64_emit_syscall_checked # SYS_recvmmsg
    jmp 5f
4:  mov edi, 0xD2801003; call a64_emit32    # mov x3, #0x80 (Darwin MSG_DONTWAIT)
    xor edi, edi; mov esi, 480; call a64_emit_syscall_checked # SYS_recvmsg_x
5:  mov edi, 0xF100001F; call a64_word_b_le    # cmp x0, #0
    mov r13, rax # b.le .Ldone
    # Copy received datagram lengths into lens[0..x0-1]
    WORD_PAIR 0x910003EC, 0xD280000B  # mov x12, sp ; mov x11, #0
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xEB00017F; call a64_word_b_hs    # cmp x11, x0
    mov r14, rax # b.hs .Ldone
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 6f
    WORDS
    .long 0x8B0B198A         # add x10, x12, x11, lsl #6
    .long 0xB9403950         # ldr w16, [x10, #56] (Linux msg_len)
    .long 0xB9403151         # ldr w17, [x10, #48] (Linux msg_flags)
    .long 0x721B023F         # tst w17, #0x20 (Linux MSG_TRUNC)
    .long 0xDA900610         # cneg x16, x16, ne (negate length on truncation, #744)
    WORDS_END
    jmp 7f
6:
    WORDS
    .long 0xD2800710         # mov x16, #56
    .long 0x9B10316A         # madd x10, x11, x16, x12
    .long 0xF9401950         # ldr x16, [x10, #48] (Darwin msg_datalen)
    .long 0xB9402D51         # ldr w17, [x10, #44] (Darwin msg_flags)
    .long 0x721C023F         # tst w17, #0x10 (Darwin MSG_TRUNC)
    .long 0xDA900610         # cneg x16, x16, ne (negate length on truncation, #744)
    WORDS_END
7:
    WORD_PAIR 0xF82B7AD0, 0x9100056B  # str x16, [x22, x11, lsl #3] ; add x11, x11, #1
    mov edi, ebx; call a64_emit_b_to

    # --- SEND BATCH ---
    mov edi, r12d; call a64_patch_b19_here
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 8f
    mov edi, 0xD2880003; call a64_emit32    # mov x3, #0x4000 (Linux MSG_NOSIGNAL)
    mov edi, 269; xor esi, esi; call a64_emit_syscall_checked # SYS_sendmmsg
    jmp 9f
8:  mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    xor edi, edi; mov esi, 481; call a64_emit_syscall_checked # SYS_sendmsg_x
9:
    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    WORDS
    .long 0x912803FF         # add sp, sp, #2560
    .long 0xA94363F7         # ldp x23, x24, [sp, #48]
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C47BFD         # ldp x29, x30, [sp], #64
    .long 0xD65F03C0         # ret
    WORDS_END
    jmp .Lnub_a64_ret

    # --- FreeBSD ARM64 Batch UDP (recvfrom/sendto loop) ---
.Lnub_a64_fbsd:
    WORDS
    .long 0xA9BB7BFD         # stp x29, x30, [sp, #-80]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xA90363F7         # stp x23, x24, [sp, #48]
    .long 0xA9046BF9         # stp x25, x26, [sp, #64]
    .long 0xD10043FF         # sub sp, sp, #16 (socklen_t)
    .long 0xAA0003F3         # x19 = fd | (isSend << 32)
    .long 0xAA0103F4         # x20 = bufs
    .long 0xAA0203F5         # x21 = peers
    .long 0xAA0303F6         # x22 = lens
    .long 0xAA0403F7         # x23 = cnt
    .long 0xAA0503F8         # x24 = stride
    .long 0xD2800019         # x25 = 0 (i)
    .long 0xD360FE7A         # lsr x26, x19, #32 (isSend)
    WORDS_END
    mov rbx, qword ptr [rip + g_code_len]   # .loop:
    mov edi, 0xEB17033F; call a64_word_b_hs    # cmp x25, x23
    mov r12, rax # b.hs done_cnt
    WORD_PAIR 0x12007A60, 0x9B185321  # and w0, w19, #0x7fffffff (fd) ; madd x1, x25, x24, x20 (buf_i)
    mov edi, 0x8B1912A4; call a64_emit32  # add x4, x21, x25, lsl #4 (peer_i)
    mov edi, 26; call a64_emit_cbnz_ph; mov r13, rax # cbnz x26, do_send
    # recvfrom(fd, buf_i, stride, MSG_DONTWAIT=0x80, peer_i, &addrlen) (#142)
    WORDS
    .long 0xD2800202         # mov x2, #16
    .long 0xB90003E2         # str w2, [sp]
    .long 0xAA1803E2         # mov x2, x24 (stride)
    .long 0xD2801003         # mov x3, #0x80 (FreeBSD MSG_DONTWAIT)
    .long 0x910003E5         # mov x5, sp (&addrlen)
    WORDS_END
    xor edi, edi; mov esi, 29; call a64_emit_syscall_checked # FreeBSD SYS_recvfrom
    call a64_emit_b_ph; mov r14, rax
    # do_send: sendto(fd, buf_i, clamped_len, MSG_NOSIGNAL=0x20000, peer_i, 16)
    mov edi, r13d; call a64_patch_b19_here
    WORDS
    .long 0xF8797AC2         # ldr x2, [x22, x25, lsl #3]
    .long 0xF100005F         # cmp x2, #0
    .long 0x9A9FA042         # csel x2, x2, xzr, ge
    .long 0xEB18005F         # cmp x2, x24
    .long 0x9A983042         # csel x2, x2, x24, lo
    WORDS_END
    mov edi, 3; mov esi, 0x20000; call a64_mov_imm64 # MSG_NOSIGNAL
    mov edi, 0xD2800205; call a64_emit32    # mov x5, #16
    xor edi, edi; mov esi, 133; call a64_emit_syscall_checked # FreeBSD SYS_sendto
    # check result
    mov edi, r14d; call a64_patch_b26_here
    mov edi, 0xF100001F; call a64_word_b_lt    # cmp x0, #0 ; b.lt err
    mov r15, rax
    mov edi, 26; call a64_emit_cbnz_ph; mov r14, rax # cbnz x26, skip_store (#656: lens is readonly on send)
    mov edi, 0xF8397AC0; call a64_emit32       # str x0, [x22, x25, lsl #3]
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0x91000739; call a64_emit32       # add x25, x25, #1
    mov edi, ebx; call a64_emit_b_to
    # err: if i > 0 return i, else keep negative errno in x0
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 25; call a64_emit_cbz_ph; mov r14, rax
    # done_cnt:
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, r14d; call a64_patch_b19_here
    WORDS
    .long 0x910043FF         # add sp, sp, #16
    .long 0xA9446BF9         # ldp x25, x26, [sp, #64]
    .long 0xA94363F7         # ldp x23, x24, [sp, #48]
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C57BFD         # ldp x29, x30, [sp], #80
    .long 0xD65F03C0         # ret
    WORDS_END
.Lnub_a64_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

