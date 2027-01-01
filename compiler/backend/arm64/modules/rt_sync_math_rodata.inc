# compiler/backend/arm64/modules/rt_sync_math_rodata.inc — Runtime: sync, math & rodata/SIMD blobs
# --- Linux ARM64 Zero-Libc Concurrency Helper ("sync": clone/futex Threads, LL/SC Atomics, Mutex, MPMC Channel) ---
# HELPER_SYNC_OP(x0=op, x1=a1, x2=a2, x3=a3) -> x0
a64_emit_sync_op:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne 1f
    jmp a64_win_emit_sync_op
1:  push rbp
    mov rbp, rsp
    sub rsp, 128                            # [rbp-4..-72]=17 dispatch patches, [rbp-80]=mlock_off, [rbp-84]=munlock_off
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_SYNC_OP * 8], rax

    # Dispatch on x0 = 0..16
    xor ebx, ebx
.Laso_disp:
    cmp ebx, 17; jae .Laso_disp_def
    mov edi, ebx; shl edi, 10; or edi, 0xF100001F; call a64_emit32 # cmp x0, #ebx
    xor edi, edi; call a64_emit_bcond_ph    # b.eq op_k
    lea rcx, [rbp - 4]
    mov rdx, rbx; neg rdx
    mov dword ptr [rcx + rdx * 4], eax
    inc ebx; jmp .Laso_disp
.Laso_disp_def:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 0: spawn(x1=fn_ptr, x2=arg) -> x0=handle (1 MiB mmap TCB + stack)
    mov edi, dword ptr [rbp - 4]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BE53F3; call a64_emit32    # stp x19, x20, [sp, #-32]!
    mov edi, 0xA9017BF5; call a64_emit32    # stp x21, x30, [sp, #16]
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (fn_ptr)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (arg)
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64
    call a64_emit_mmap_anon
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r12, rax # b.le sp_fail
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (TCB)
    mov edi, 0x52800029; call a64_emit32    # mov w9, #1
    mov edi, 0xB9000269; call a64_emit32    # str w9, [x19, #0] (running / cleartid = 1)
    mov edi, 0xF9000674; call a64_emit32    # str x20, [x19, #8] (fn_ptr)
    mov edi, 0xF9000A75; call a64_emit32    # str x21, [x19, #16] (arg)
    mov edi, 0xF9000E7F; call a64_emit32    # str xzr, [x19, #24] (ret_val)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Laso_sp_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je .Laso_sp_fbsd
    mov edi, 1; mov esi, 0x100000 - 16; call a64_mov_imm64
    mov edi, 0x8B010261; call a64_emit32    # add x1, x19, x1 (child_stack)
    mov edi, 0xF9000033; call a64_emit32    # str x19, [x1, #0] (TCB on child stack)
    xor edi, edi; mov esi, CLONE_PAR_FLAGS | 0x40000; call a64_mov_imm64 # x0 = flags (+ CLONE_SYSVSEM for Linux/QEMU)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0 (ptid)
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (tls — ARM64 CONFIG_CLONE_BACKWARDS!)
    mov edi, 0xAA1303E4; call a64_emit32    # mov x4, x19 (ctid = &tcb.cleartid)
    mov edi, 220; xor esi, esi; call a64_emit_syscall  # SYS_clone
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax   # cbz x0, .child
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r14, rax  # b.lt sp_unmap
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19 (handle)
    mov edi, 0xA9417BF5; call a64_emit32    # ldp x21, x30, [sp, #16]
    mov edi, 0xA8C253F3; call a64_emit32    # ldp x19, x20, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # .child:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF94003F3; call a64_emit32    # ldr x19, [sp, #0] (TCB)
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, 0xF9400A60; call a64_emit32    # ldr x0, [x19, #16] (arg)
    mov edi, 0xF9400669; call a64_emit32    # ldr x9, [x19, #8] (fn_ptr)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    mov edi, 0xF9000E60; call a64_emit32    # str x0, [x19, #24] (ret_val)
    mov edi, 0xD5033BBF; call a64_emit32    # dmb ish
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 93; xor esi, esi; call a64_emit_syscall   # SYS_exit (thread only!)
    jmp .Laso_sp_common_fail
.Laso_sp_fbsd:
    # FreeBSD ARM64: thr_new(&thr_param, 104) (455) + thr_exit(&tcb.done_state) (431)
    mov edi, 0xB900027F; call a64_emit32    # str wzr, [x19, #0] (done_state = 0; thr_exit sets 1)
    mov edi, 0xD101C3FF; call a64_emit32    # sub sp, sp, #112 (struct thr_param = 104B)
    mov edi, 0xA9007FFF; call a64_emit32    # stp xzr, xzr, [sp, #0]
    mov edi, 0xA9017FFF; call a64_emit32    # stp xzr, xzr, [sp, #16]
    mov edi, 0xA9027FFF; call a64_emit32    # stp xzr, xzr, [sp, #32]
    mov edi, 0xA9037FFF; call a64_emit32    # stp xzr, xzr, [sp, #48]
    mov edi, 0xA9047FFF; call a64_emit32    # stp xzr, xzr, [sp, #64]
    mov edi, 0xA9057FFF; call a64_emit32    # stp xzr, xzr, [sp, #80]
    mov edi, 0xF90033FF; call a64_emit32    # str xzr, [sp, #96]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x10000009; call a64_emit32    # adr x9, .fbsd_child (patched below)
    mov edi, 0xF90003E9; call a64_emit32    # str x9, [sp, #0] (start_func)
    mov edi, 0xF90007F3; call a64_emit32    # str x19, [sp, #8] (arg = tcb)
    mov edi, 0x91400669; call a64_emit32    # add x9, x19, #4096 (stack_base)
    mov edi, 0xF9000BE9; call a64_emit32    # str x9, [sp, #16]
    mov edi, 10; mov esi, 0x100000 - 4096; call a64_mov_imm64
    mov edi, 0xF9000FEA; call a64_emit32    # str x10, [sp, #24] (stack_size)
    mov edi, 0x91008269; call a64_emit32    # add x9, x19, #32 (child_tid)
    mov edi, 0xF9001BE9; call a64_emit32    # str x9, [sp, #48]
    mov edi, 0x9100A269; call a64_emit32    # add x9, x19, #40 (parent_tid)
    mov edi, 0xF9001FE9; call a64_emit32    # str x9, [sp, #56]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xD2800D01; call a64_emit32    # mov x1, #104
    xor edi, edi; mov esi, 455; call a64_emit_syscall_checked # FreeBSD SYS_thr_new
    mov edi, 0x9101C3FF; call a64_emit32    # add sp, sp, #112
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r14, rax # b.lt sp_unmap
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19 (handle)
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    # .fbsd_child(x0=tcb): patch adr x9 above
    mov rdx, qword ptr [rip + g_code_len]
    sub edx, r13d
    push r14
    mov r14, qword ptr [rip + g_code_buf]
    mov eax, edx
    and eax, 3; shl eax, 29
    mov ecx, edx
    shr ecx, 2; and ecx, 0x7FFFF; shl ecx, 5
    or eax, ecx; or eax, 0x10000009
    mov dword ptr [r14 + r13], eax
    pop r14
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (tcb)
    mov edi, 0xF9400A60; call a64_emit32    # ldr x0, [x19, #16] (arg)
    mov edi, 0xF9400669; call a64_emit32    # ldr x9, [x19, #8] (fn_ptr)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    mov edi, 0xF9000E60; call a64_emit32    # str x0, [x19, #24] (ret_val)
    mov edi, 0xD5033BBF; call a64_emit32    # dmb ish
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19 (&done_state)
    xor edi, edi; mov esi, 431; call a64_emit_syscall # FreeBSD SYS_thr_exit
    jmp .Laso_sp_common_fail
.Laso_sp_mac:
    # Darwin ARM64: zero-libc Mach thread_create_running (msgh_id=3412) via mach_msg2_trap (-47)
    # TCB[0]=running, [4]=thr_port, [8]=fn_ptr, [16]=arg, [24]=ret_val, [32..344]=312B Mach msg
    mov edi, 0x92800370; call a64_emit32    # movn x16, #27 (-28 = mach_task_self_trap)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 0xAA0003F4; call a64_emit32    # mov x20, x0 (task)
    mov edi, 0x92800330; call a64_emit32    # movn x16, #25 (-26 = mach_reply_port_trap)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (reply)
    # Fill 312B thread_create_running request at [x19 + 32] (zeroed by mmap MAP_ANON)
    mov edi, 0x91008260; call a64_emit32    # add x0, x19, #32 (buf)
    mov edi, 9; mov esi, 0x1513; call a64_mov_imm64
    mov edi, 0xB9000009; call a64_emit32    # w[0] = 0x1513
    mov edi, 9; mov esi, 312; call a64_mov_imm64
    mov edi, 0xB9000409; call a64_emit32    # w[1] = 312
    mov edi, 0xB9000814; call a64_emit32    # w[2] = task
    mov edi, 0xB9000C15; call a64_emit32    # w[3] = reply
    mov edi, 9; mov esi, 3412; call a64_mov_imm64
    mov edi, 0xB9001409; call a64_emit32    # w[5] = 3412
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xB9001C09; call a64_emit32    # w[7] = 1 (NDR)
    mov edi, 0xD28000C9; call a64_emit32    # mov x9, #6 (ARM_THREAD_STATE64)
    mov edi, 0xB9002009; call a64_emit32    # w[8] = 6
    mov edi, 0xD2800889; call a64_emit32    # mov x9, #68 (ARM_THREAD_STATE64_COUNT)
    mov edi, 0xB9002409; call a64_emit32    # w[9] = 68
    # arm_thread_state64 at buf + 40: st[0]=tcb, st[31]=stack_top, st[32]=child_pc
    mov edi, 0xF9001413; call a64_emit32    # [buf+40] st[0] (x0) = x19 (tcb)
    mov edi, 9; mov esi, 0x100000 - 16; call a64_mov_imm64
    mov edi, 0x8B090269; call a64_emit32    # add x9, x19, x9 (stack_top)
    mov edi, 0xF9009009; call a64_emit32    # [buf+40+248=288] st[31] (sp) = x9
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x10000009; call a64_emit32    # adr x9, .mac_child (patched below)
    mov edi, 0xF9009409; call a64_emit32    # [buf+40+256=296] st[32] (pc) = x9
    # mach_msg2_trap(x0=buf, x1=0x200000003, x2=0x13800001513, x3=(reply<<32)|task, x4=0xD5400000000, x5=reply<<32, x6=48, x7=0)
    mov edi, 1; movabs rsi, 0x200000003; call a64_mov_imm64
    mov edi, 2; movabs rsi, 0x13800001513; call a64_mov_imm64
    mov edi, 0xAA158283; call a64_emit32    # orr x3, x20, x21, lsl #32
    mov edi, 4; movabs rsi, 0xD5400000000; call a64_mov_imm64
    mov edi, 0xD3607EA5; call a64_emit32    # lsl x5, x21, #32
    mov edi, 0xD2800606; call a64_emit32    # mov x6, #48
    mov edi, 0xD2800007; call a64_emit32    # mov x7, #0
    mov edi, 0x928005D0; call a64_emit32    # movn x16, #46 (-47 = mach_msg2_trap)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 0xB9000660; call a64_emit32    # str w0, [x19, #4] (stash kr across deallocate)
    # Deallocate reply port: mach_port_deallocate(task, reply)
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0xAA1503E1; call a64_emit32    # mov x1, x21
    mov edi, 0x92800230; call a64_emit32    # movn x16, #17 (-18 = mach_port_deallocate_trap)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 0xB9400669; call a64_emit32    # ldr w9, [x19, #4] (reload kr)
    mov edi, 9; call a64_emit_cbnz_ph; mov r14, rax # cbnz x9, sp_unmap
    # Save returned thr_port from [x19 + 32 + 28 = x19 + 60] into [x19 + 4]
    mov edi, 0xB9403E69; call a64_emit32    # ldr w9, [x19, #60]
    mov edi, 0xB9000669; call a64_emit32    # str w9, [x19, #4]
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19 (handle)
    mov edi, 0xA9417BF5; call a64_emit32    # ldp x21, x30, [sp, #16]
    mov edi, 0xA8C253F3; call a64_emit32    # ldp x19, x20, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # .mac_child(x0=tcb): patch adr x9 above!
    mov rdx, qword ptr [rip + g_code_len]
    sub edx, r13d                           # byte delta
    push r14
    mov r14, qword ptr [rip + g_code_buf]
    mov eax, edx
    and eax, 3; shl eax, 29                 # immlo
    mov ecx, edx
    shr ecx, 2; and ecx, 0x7FFFF; shl ecx, 5 # immhi
    or eax, ecx; or eax, 0x10000009         # adr x9, .mac_child
    mov dword ptr [r14 + r13], eax
    pop r14
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (tcb)
    mov edi, 0xF9400A60; call a64_emit32    # ldr x0, [x19, #16] (arg)
    mov edi, 0xF9400669; call a64_emit32    # ldr x9, [x19, #8] (fn_ptr)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    mov edi, 0xF9000E60; call a64_emit32    # str x0, [x19, #24] (ret_val)
    mov edi, 0x889FFE7F; call a64_emit32    # stlr wzr, [x19, #0] (running = 0)
    # ulock_wake(UL_COMPARE_AND_WAIT | ULF_NO_ERRNO | ULF_WAKE_ALL, x19, 0)
    xor edi, edi; mov esi, 0x01000101; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2804090; call a64_emit32    # movz x16, #516 (SYS_ulock_wake)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    # Park in ulock_wait(x19, 0) until parent join() terminates this thread cleanly
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; mov esi, 0x01000001; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2804070; call a64_emit32    # movz x16, #515 (SYS_ulock_wait)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, r15d; call a64_emit_b_to
.Laso_sp_common_fail:
    # .sp_unmap:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64
    mov edi, 215; mov esi, 73; call a64_emit_syscall  # SYS_munmap
    # .sp_fail:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 1: join(x1=handle) -> x0=ret_val
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1
    mov rbx, qword ptr [rip + g_code_len]   # .jloop:
    mov edi, 0x88DFFE62; call a64_emit32    # ldar w2, [x19]
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    mov edi, 2; call a64_emit_cbz_ph; mov r13, rax     # cbz x2, .jdone (Linux/macOS: 1->0)
    jmp 2f
1:  mov edi, 2; call a64_emit_cbnz_ph; mov r13, rax    # cbnz x2, .jdone (FreeBSD thr_exit: 0->1)
2:  mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (WAIT)
    call a64_emit_futex_sys
    mov edi, ebx; call a64_emit_b_to
    # .jdone:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9400E74; call a64_emit32    # ldr x20, [x19, #24] (ret_val)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne .Laso_jn_unmap
    # Darwin ARM64: thread_terminate(thr_port) BEFORE munmap so child is completely off stack!
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]!
    mov edi, 0xB9400676; call a64_emit32    # ldr w22, [x19, #4] (thr_port)
    mov edi, 0x92800330; call a64_emit32    # movn x16, #25 (-26 = mach_reply_port)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (reply)
    # Build 24B thread_terminate msg at [x19 + 32] (zero first 48B)
    mov edi, 0x91008260; call a64_emit32    # add x0, x19, #32
    mov edi, 0xA9007C1F; call a64_emit32    # stp xzr, xzr, [x0, #0]
    mov edi, 0xA9017C1F; call a64_emit32    # stp xzr, xzr, [x0, #16]
    mov edi, 0xA9027C1F; call a64_emit32    # stp xzr, xzr, [x0, #32]
    mov edi, 9; mov esi, 0x1511; call a64_mov_imm64
    mov edi, 0xB9000009; call a64_emit32    # w[0] = 0x1511
    mov edi, 0xD2800309; call a64_emit32    # mov x9, #24
    mov edi, 0xB9000409; call a64_emit32    # w[1] = 24
    mov edi, 0xB9000816; call a64_emit32    # w[2] = thr_port
    mov edi, 0xB9000C15; call a64_emit32    # w[3] = reply
    mov edi, 9; mov esi, 3600; call a64_mov_imm64
    mov edi, 0xB9001409; call a64_emit32    # w[5] = 3600 (thread_terminate)
    mov edi, 1; movabs rsi, 0x200000003; call a64_mov_imm64
    mov edi, 2; movabs rsi, 0x1800001511; call a64_mov_imm64
    mov edi, 0xAA1582C3; call a64_emit32    # orr x3, x22, x21, lsl #32
    mov edi, 4; movabs rsi, 0xE1000000000; call a64_mov_imm64
    mov edi, 0xD3607EA5; call a64_emit32    # lsl x5, x21, #32
    mov edi, 0xD2800586; call a64_emit32    # mov x6, #44
    mov edi, 0xD2800007; call a64_emit32    # mov x7, #0
    mov edi, 0x928005D0; call a64_emit32    # movn x16, #46 (-47 = mach_msg2_trap)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    # Deallocate reply + thr_port
    mov edi, 0x92800370; call a64_emit32    # movn x16, #27 (-28 = mach_task_self)
    mov edi, 0xD4001001; call a64_emit32
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0 (task)
    mov edi, 0xAA1503E1; call a64_emit32    # mov x1, x21 (reply)
    mov edi, 0x92800230; call a64_emit32    # movn x16, #17 (-18 = mach_port_deallocate)
    mov edi, 0xD4001001; call a64_emit32
    mov edi, 0x92800370; call a64_emit32    # mach_task_self
    mov edi, 0xD4001001; call a64_emit32
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22 (thr_port)
    mov edi, 0x92800230; call a64_emit32    # mach_port_deallocate
    mov edi, 0xD4001001; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32    # ldp x21, x22, [sp], #16
.Laso_jn_unmap:
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64
    mov edi, 215; mov esi, 73; call a64_emit_syscall  # SYS_munmap
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0xA8C153F3; call a64_emit32    # ldp x19, x20, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 2: atomicNew(x1=init)
    mov edi, dword ptr [rbp - 12]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BF7FF3; call a64_emit32    # stp x19, xzr, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1
    mov edi, 1; mov esi, 4096; call a64_mov_imm64
    call a64_emit_mmap_anon
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF9000013; call a64_emit32    # str x19, [x0]
    mov edi, 0xA8C17FF3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xA8C17FF3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 3: atomicLoad(x1=a)
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD5033BBF; call a64_emit32    # dmb ish
    mov edi, 0xC8DFFC20; call a64_emit32    # ldar x0, [x1]
    mov edi, 0xD65F03C0; call a64_emit32

    # op 4: atomicStore(x1=a, x2=val)
    mov edi, dword ptr [rbp - 20]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xC89FFC22; call a64_emit32    # stlr x2, [x1]
    mov edi, 0xD5033BBF; call a64_emit32    # dmb ish
    mov edi, 0xD65F03C0; call a64_emit32

    # op 5: atomicAdd(x1=a, x2=delta) -> old_val
    mov edi, dword ptr [rbp - 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xC85FFC20; call a64_emit32    # ldaxr x0, [x1]
    mov edi, 0x8B02000B; call a64_emit32    # add x11, x0, x2
    mov edi, 0xC80AFC2B; call a64_emit32    # stlxr w10, x11, [x1]
    mov edi, 0x35FFFFAA; call a64_emit32    # cbnz w10, -12
    mov edi, 0xD65F03C0; call a64_emit32

    # op 6: atomicCas(x1=a, x2=exp, x3=des) -> bool
    mov edi, dword ptr [rbp - 28]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xC85FFC29; call a64_emit32    # ldaxr x9, [x1]
    mov edi, 0xEB02013F; call a64_emit32    # cmp x9, x2
    mov edi, 0x540000A1; call a64_emit32    # b.ne +20 (fail -> clrex)
    mov edi, 0xC80AFC23; call a64_emit32    # stlxr w10, x3, [x1]
    mov edi, 0x35FFFF8A; call a64_emit32    # cbnz w10, -16
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, 0xD5033F5F; call a64_emit32    # clrex
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 7 & 11: atomicFree / mutexFree(x1=ptr)
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 1; mov esi, 4096; call a64_mov_imm64
    mov edi, 215; mov esi, 73; call a64_emit_syscall
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 8: mutexNew()
    mov edi, dword ptr [rbp - 36]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; mov esi, 4096; call a64_mov_imm64
    call a64_emit_mmap_anon
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9FC000; call a64_emit32    # csel x0, x0, xzr, gt (zero on allocation failure)
    mov edi, 0xD65F03C0; call a64_emit32

    # op 9: mutexLock(x1=m) — Drepper 3-state futex mutex (saved at [rbp-80] for channel bl!)
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 80], eax
    mov edi, dword ptr [rbp - 40]; mov rsi, rax; call a64_patch_b19
    mov edi, 0x885FFC29; call a64_emit32    # ldaxr w9, [x1]
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax # cbnz x9, slow
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1
    mov edi, 0x880AFC2B; call a64_emit32    # stlxr w10, w11, [x1]
    mov edi, 0x35FFFF8A; call a64_emit32    # cbnz w10, -16
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # slow path:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD5033F5F; call a64_emit32    # clrex
    mov edi, 0xA9BF7FF3; call a64_emit32    # stp x19, xzr, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1
    mov edi, 0x7100093F; call a64_emit32    # cmp w9, #2
    xor edi, edi; call a64_emit_bcond_ph; mov r13, rax # b.eq fwait
    mov rbx, qword ptr [rip + g_code_len]   # .xchg:
    mov edi, 0x885FFE69; call a64_emit32    # ldaxr w9, [x19]
    mov edi, 0x5280004B; call a64_emit32    # mov w11, #2
    mov edi, 0x880AFE6B; call a64_emit32    # stlxr w10, w11, [x19]
    mov edi, 0x35FFFFAA; call a64_emit32    # cbnz w10, -12
    mov edi, 9; call a64_emit_cbz_ph; mov r14, rax     # cbz x9, got_lock
    # .fwait:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (FUTEX_WAIT)
    mov edi, 0xD2800042; call a64_emit32    # mov x2, #2
    call a64_emit_futex_sys
    mov edi, ebx; call a64_emit_b_to
    # .got_lock:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA8C17FF3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 10: mutexUnlock(x1=m) (saved at [rbp-84] for channel bl!)
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 84], eax
    mov edi, dword ptr [rbp - 44]; mov rsi, rax; call a64_patch_b19
    mov edi, 0x885FFC29; call a64_emit32    # ldaxr w9, [x1]
    mov edi, 0x5100052B; call a64_emit32    # sub w11, w9, #1
    mov edi, 0x880AFC2B; call a64_emit32    # stlxr w10, w11, [x1]
    mov edi, 0x35FFFFAA; call a64_emit32    # cbnz w10, -12
    mov edi, 0x7100053F; call a64_emit32    # cmp w9, #1
    xor edi, edi; call a64_emit_bcond_ph; mov r12, rax # b.eq fast_ret
    mov edi, 0x889FFC3F; call a64_emit32    # stlr wzr, [x1]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1 (FUTEX_WAKE)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    call a64_emit_futex_sys
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32

    # op 12: chanNew(x1=cap)
    mov edi, dword ptr [rbp - 52]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!
    mov edi, 0xF100043F; call a64_emit32    # cmp x1, #1
    mov edi, 10; call a64_emit_bcond_ph; mov r12, rax  # b.ge 1f
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1 (cap)
    # Reject capacities too large to map before multiplying or rounding.
    mov edi, 0xD37CFC29; call a64_emit32    # lsr x9, x1, #60
    mov edi, 9; call a64_emit_cbnz_ph; mov r13, rax
    # mapped = (cap * 8 + 64 + 4095) & -4096
    mov edi, 0xD37DF021; call a64_emit32    # lsl x1, x1, #3 (cap * 8)
    mov edi, 9; mov esi, 64 + 4095; call a64_mov_imm64
    mov edi, 0x8B090021; call a64_emit32    # add x1, x1, x9
    mov edi, 9; mov rsi, -4096; call a64_mov_imm64
    mov edi, 0x8A090021; call a64_emit32    # and x1, x1, x9
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (mapped)
    call a64_emit_mmap_anon
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF9000813; call a64_emit32    # str x19, [x0, #16] (cap)
    mov edi, 0xF9001814; call a64_emit32    # str x20, [x0, #48] (mapped)
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 13: chanSend(x1=ch, x2=val) -> x0=1(sent)|0(closed)
    mov edi, dword ptr [rbp - 56]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BE53F3; call a64_emit32    # stp x19, x20, [sp, #-32]!
    mov edi, 0xA9017BF5; call a64_emit32    # stp x21, x30, [sp, #16]
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1 (ch)
    mov edi, 0xAA0203F4; call a64_emit32    # mov x20, x2 (val)
    mov rbx, qword ptr [rip + g_code_len]   # .cs_loop:
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    mov edi, 0xB9400669; call a64_emit32    # ldr w9, [x19, #4] (closed)
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax    # cbnz x9, cs_closed
    mov edi, 0xF9400E69; call a64_emit32    # ldr x9, [x19, #24] (len)
    mov edi, 0xF9400A6A; call a64_emit32    # ldr x10, [x19, #16] (cap)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax   # b.hs cs_full
    mov edi, 0xF9401669; call a64_emit32    # ldr x9, [x19, #40] (tail)
    mov edi, 0x9101026A; call a64_emit32    # add x10, x19, #64 (&ring[0])
    mov edi, 0xF8297954; call a64_emit32    # str x20, [x10, x9, lsl #3]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9400A6A; call a64_emit32    # ldr x10, [x19, #16] (cap)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph; mov r14, rax   # b.lo 1f
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9001669; call a64_emit32    # str x9, [x19, #40] (tail)
    mov edi, 0xF9400E69; call a64_emit32    # ldr x9, [x19, #24] (len)
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000E69; call a64_emit32    # str x9, [x19, #24]
    mov edi, 0xB9400A69; call a64_emit32    # ldr w9, [x19, #8] (ne_seq)
    mov edi, 0x11000529; call a64_emit32    # add w9, w9, #1
    mov edi, 0xB9000A69; call a64_emit32    # str w9, [x19, #8]
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    mov edi, 0x91002260; call a64_emit32    # add x0, x19, #8 (&ne_seq)
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1 (FUTEX_WAKE)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    call a64_emit_futex_sys
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    # .cs_full:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB9400E75; call a64_emit32    # ldr w21, [x19, #12] (nf_seq)
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    mov edi, 0x91003260; call a64_emit32    # add x0, x19, #12 (&nf_seq)
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (FUTEX_WAIT)
    mov edi, 0xAA1503E2; call a64_emit32    # mov x2, x21
    call a64_emit_futex_sys
    mov edi, ebx; call a64_emit_b_to
    # .cs_closed:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 14: chanRecv(x1=ch, x2=&out_opt) -> x0=&out_opt
    mov edi, dword ptr [rbp - 60]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BE53F3; call a64_emit32    # stp x19, x20, [sp, #-32]!
    mov edi, 0xA9017BF5; call a64_emit32    # stp x21, x30, [sp, #16]
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1 (ch)
    mov edi, 0xAA0203F4; call a64_emit32    # mov x20, x2 (&out_opt)
    mov rbx, qword ptr [rip + g_code_len]   # .cr_loop:
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    mov edi, 0xF9400E69; call a64_emit32    # ldr x9, [x19, #24] (len)
    mov edi, 9; call a64_emit_cbz_ph; mov r12, rax     # cbz x9, cr_empty
    mov edi, 0xF9401269; call a64_emit32    # ldr x9, [x19, #32] (head)
    mov edi, 0x9101026A; call a64_emit32    # add x10, x19, #64 (&ring[0])
    mov edi, 0xF8697955; call a64_emit32    # ldr x21, [x10, x9, lsl #3] (val)
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9400A6A; call a64_emit32    # ldr x10, [x19, #16] (cap)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax   # b.lo 1f
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9001269; call a64_emit32    # str x9, [x19, #32] (head)
    mov edi, 0xF9400E69; call a64_emit32    # ldr x9, [x19, #24] (len)
    mov edi, 0xD1000529; call a64_emit32    # sub x9, x9, #1
    mov edi, 0xF9000E69; call a64_emit32    # str x9, [x19, #24]
    mov edi, 0xB9400E69; call a64_emit32    # ldr w9, [x19, #12] (nf_seq)
    mov edi, 0x11000529; call a64_emit32    # add w9, w9, #1
    mov edi, 0xB9000E69; call a64_emit32    # str w9, [x19, #12]
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    mov edi, 0x91003260; call a64_emit32    # add x0, x19, #12 (&nf_seq)
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1 (FUTEX_WAKE)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    call a64_emit_futex_sys
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000289; call a64_emit32    # str x9, [x20, #0] (tag=1)
    mov edi, 0xF9000695; call a64_emit32    # str x21, [x20, #8] (val)
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    # .cr_empty:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB9400669; call a64_emit32    # ldr w9, [x19, #4] (closed)
    mov edi, 9; call a64_emit_cbnz_ph; mov r14, rax    # cbnz x9, cr_closed
    mov edi, 0xB9400A75; call a64_emit32    # ldr w21, [x19, #8] (ne_seq)
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    mov edi, 0x91002260; call a64_emit32    # add x0, x19, #8 (&ne_seq)
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (FUTEX_WAIT)
    mov edi, 0xAA1503E2; call a64_emit32    # mov x2, x21
    call a64_emit_futex_sys
    mov edi, ebx; call a64_emit_b_to
    # .cr_closed:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    mov edi, 0xF900029F; call a64_emit32    # str xzr, [x20, #0]
    mov edi, 0xF900069F; call a64_emit32    # str xzr, [x20, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0xA9417BF5; call a64_emit32
    mov edi, 0xA8C253F3; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # op 15: chanClose(x1=ch)
    mov edi, dword ptr [rbp - 64]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BF7BF3; call a64_emit32    # stp x19, x30, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    mov edi, 0x52800029; call a64_emit32    # mov w9, #1
    mov edi, 0xB9000669; call a64_emit32    # str w9, [x19, #4] (closed = 1)
    mov edi, 0xB9400A69; call a64_emit32    # ldr w9, [x19, #8]
    mov edi, 0x11000529; call a64_emit32    # add w9, w9, #1
    mov edi, 0xB9000A69; call a64_emit32    # str w9, [x19, #8]
    mov edi, 0xB9400E69; call a64_emit32    # ldr w9, [x19, #12]
    mov edi, 0x11000529; call a64_emit32    # add w9, w9, #1
    mov edi, 0xB9000E69; call a64_emit32    # str w9, [x19, #12]
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    mov edi, 0x91002260; call a64_emit32    # add x0, x19, #8 (&ne_seq)
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1 (FUTEX_WAKE)
    mov edi, 2; mov esi, 0x7FFFFFFF; call a64_mov_imm64
    call a64_emit_futex_sys
    mov edi, 0x91003260; call a64_emit32    # add x0, x19, #12 (&nf_seq)
    mov edi, 0xD2800021; call a64_emit32
    mov edi, 2; mov esi, 0x7FFFFFFF; call a64_mov_imm64
    call a64_emit_futex_sys
    mov edi, 0xA8C17BF3; call a64_emit32    # ldp x19, x30, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32

    # op 16: chanFree(x1=ch)
    mov edi, dword ptr [rbp - 68]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xF9401821; call a64_emit32    # ldr x1, [x1, #48] (mapped)
    mov edi, 215; mov esi, 73; call a64_emit_syscall
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_map_hash(): emits key hash (x0=key, x1=is_str) -> x9=hash; clobbers x10, x11, x12
a64_emit_map_hash:
    push rbx; push r12
    mov edi, 1; call a64_emit_cbnz_ph; mov rbx, rax # is_str -> FNV-1a
    # Integer SplitMix64
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0
    mov edi, 0xCA497929; call a64_emit32    # eor x9, x9, x9, lsr #30
    mov edi, 10; movabs rsi, 0xBF58476D1CE4E5B9; call a64_mov_imm64
    mov edi, 0x9B0A7D29; call a64_emit32    # mul x9, x9, x10
    mov edi, 0xCA496D29; call a64_emit32    # eor x9, x9, x9, lsr #27
    mov edi, 10; movabs rsi, 0x94D049BB133111EB; call a64_mov_imm64
    mov edi, 0x9B0A7D29; call a64_emit32
    mov edi, 0xCA497D29; call a64_emit32    # eor x9, x9, x9, lsr #31
    call a64_emit_b_ph; mov r12, rax
    mov edi, ebx; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # String FNV-1a
    mov edi, 9;  movabs rsi, 0xCBF29CE484222325; call a64_mov_imm64
    mov edi, 10; movabs rsi, 0x100000001B3;      call a64_mov_imm64
    mov edi, 0xAA0003EC; call a64_emit32    # mov x12, x0
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x3840158B; call a64_emit32    # ldrb w11, [x12], #1
    mov edi, 11; call a64_emit_cbz_ph; push rax
    mov edi, 0xCA0B0129; call a64_emit32    # eor x9, x9, x11
    mov edi, 0x9B0A7D29; call a64_emit32    # mul x9, x9, x10
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop r12; pop rbx
    ret

# a64_emit_memcpy_x0_x1_x2(): emits byte copy [x1..x1+x2] -> [x0..x0+x2], advancing x0, x1
.global a64_emit_memcpy_x0_x1_x2
a64_emit_memcpy_x0_x1_x2:
    push rbx
    push r12
    # 8-byte word loop while x2 >= 8 (clobbers only x3, advances x0/x1, leaves x2=0, x0=dst+n)
    mov edi, 0xF100205F; call a64_emit32    # cmp x2, #8
    mov edi, 3; call a64_emit_bcond_ph; mov r12, rax # b.lo tail
    mov rbx, qword ptr [rip + g_code_len]   # word_loop:
    mov edi, 0xF8408423; call a64_emit32    # ldr x3, [x1], #8
    mov edi, 0xF8008403; call a64_emit32    # str x3, [x0], #8
    mov edi, 0xF1002042; call a64_emit32    # subs x2, x2, #8
    mov edi, 0xF100205F; call a64_emit32    # cmp x2, #8
    mov edi, 2; call a64_emit_bcond_ph      # b.hs word_loop
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # tail:
    mov edi, 2; call a64_emit_cbz_ph
    mov rbx, rax
    mov edi, 0x38401423; call a64_emit32    # ldrb w3, [x1], #1
    mov edi, 0x38001403; call a64_emit32    # strb w3, [x0], #1
    mov edi, 0xF1000442; call a64_emit32    # subs x2, x2, #1
    mov edi, 0x54FFFFA1; call a64_emit32    # b.ne -12
    mov edi, ebx
    mov rsi, qword ptr [rip + g_code_len]
    call a64_patch_b19
    pop r12
    pop rbx
    ret

SEC_RODATA
.La64_size_log: .byte 0, 3, 0, 3, 3, 0, 1, 2, 0, 1, 2, 3, 2, 3
.La64_main:     .asciz "main"
.La64_dot:      .asciz "."
.La64_sh:       .asciz "/bin/sh"
.La64_dashc:    .asciz "-c"
.La64_empty_s:  .asciz ""
.La64_no_main:  .asciz "error: no 'main' function found in program\n"
.La64_helper_err: .asciz "error[E0501]: required runtime helper is unavailable on this ARM64 target\n"
.La64_ext_err:  .asciz "error[E0501]: extern \"C\" calls require '--obj' (x86_64 relocatable .o) for now\n"
.La64_s_true:   .ascii "true"
.La64_s_aarch64:.ascii "aarch64"
.La64_s_false:  .ascii "false"
.La64_s_assert: .ascii "assertion failed"
.La64_t_err:    .ascii "error: "
.La64_t_ovf:    .ascii "integer overflow"
.La64_t_idx:    .ascii "index out of bounds"
.La64_t_div:    .ascii "division by zero"
.La64_t_shf:    .ascii "shift amount out of range"
.La64_t_ix1:    .ascii " (index "
.La64_t_ix2:    .ascii ", length "
.La64_t_at:     .ascii " at "
.La64_t_fn:     .ascii " in function '"
.La64_t_def:    .ascii "' (defined at "
.La64_t_panic:  .ascii "error: panic: "
.La64_spi_inv:  .ascii "invalid integer"
.La64_spi_ovf:  .ascii "integer overflow"
.La64_win_syscall_err: .asciz "error[E0501]: unsupported system call in Windows ARM64 code generation\n"
.La64_asm_err:  .asciz "error[E0501]: unknown or unsupported inline asm instruction for ARM64\n"
.Laa_s_nop:     .asciz "nop"
.Laa_s_wfi:     .asciz "wfi"
.Laa_s_wfe:     .asciz "wfe"
.Laa_s_sev:     .asciz "sev"
.Laa_s_yield:   .asciz "yield"
.Laa_s_isb:     .asciz "isb"
.Laa_s_dsb:     .asciz "dsb sy"
.Laa_s_dmb:     .asciz "dmb sy"
.Laa_s_brk:     .asciz "brk"
.Laa_s_ret:     .asciz "ret"
SEC_RELRO
.p2align 3
.Lasm_a64_tab:
    .quad .Laa_s_nop;   .long 0xD503201F, 0
    .quad .Laa_s_wfi;   .long 0xD503207F, 0
    .quad .Laa_s_wfe;   .long 0xD503205F, 0
    .quad .Laa_s_sev;   .long 0xD503209F, 0
    .quad .Laa_s_yield; .long 0xD503203F, 0
    .quad .Laa_s_isb;   .long 0xD5033FDF, 0
    .quad .Laa_s_dsb;   .long 0xD5033F9F, 0
    .quad .Laa_s_dmb;   .long 0xD5033FBF, 0
    .quad .Laa_s_brk;   .long 0xD4200000, 0
    .quad .Laa_s_ret;   .long 0xD65F03C0, 0
    .quad 0, 0

SEC_TEXT
# --- Zero-Libc Pure ARM64 FP Math Helper ("math": IEEE-754 double precision, source in math_blob.s) ---
# HELPER_MATH_OP(x0=op, x1=a_bits, x2=b_bits) -> x0=res_bits
a64_emit_math_op:
    push rbx; push r12
    test qword ptr [rip + g_code_len], 4
    jz 1f
    mov edi, 0xD503201F
    call a64_emit32                         # real ARM64 nop for 8-byte constant alignment
1:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_MATH_OP * 8], rax
    lea rbx, [rip + .La64_math_blob]
    lea r12, [rip + .La64_math_blob_end]
2:  cmp rbx, r12; jae 3f
    mov edi, dword ptr [rbx]
    call a64_emit32
    add rbx, 4
    jmp 2b
3:  pop r12; pop rbx
    ret

SEC_RODATA
.p2align 3
.La64_math_blob:
    .long 0x9E670020, 0x9E670041, 0xF100001F, 0x54000460, 0xF100041F, 0x54000480, 0xF100081F, 0x540004A0
    .long 0xF1000C1F, 0x540004C0, 0xF100101F, 0x540004E0, 0xF100141F, 0x54000B60, 0xF100181F, 0x54000BC0
    .long 0xF1001C1F, 0x54000C20, 0xF100201F, 0x540012A0, 0xF100241F, 0x54001A60, 0xF100281F, 0x54001AC0
    .long 0xF1002C1F, 0x54001B80, 0xF100301F, 0x54001C40, 0xF100341F, 0x54002620, 0xF100381F, 0x54002AE0
    .long 0xF1003C1F, 0x54002B40, 0xF100401F, 0x54002C20, 0x9E660000, 0xD65F03C0, 0x1E654000, 0x9E660000
    .long 0xD65F03C0, 0x1E64C000, 0x9E660000, 0xD65F03C0, 0x1E664000, 0x9E660000, 0xD65F03C0, 0x1E65C000
    .long 0x9E660000, 0xD65F03C0, 0x1E611802, 0x1E65C042, 0x1F418040, 0x9E660000, 0xD65F03C0, 0x10002C29
    .long 0xFD400122, 0x1E620802, 0x1E664042, 0x9E78004A, 0x10002B09, 0xFD400123, 0x10002B09, 0xFD400124
    .long 0x1F438040, 0x1F448040, 0x1E600802, 0x1E6E1005, 0x1E6E1003, 0x10002E69, 0x528000CB, 0xFC408524
    .long 0x1E620884, 0x1F439483, 0x7100056B, 0x54FFFF81, 0x1E600863, 0x1E6E1004, 0x10002EC9, 0x528000EB
    .long 0xFC408526, 0x1E6208C6, 0x1F4494C4, 0x7100056B, 0x54FFFF81, 0x9240054A, 0xF100015F, 0x54000100
    .long 0xF100055F, 0x54000120, 0xF100095F, 0x54000140, 0x1E614080, 0x1E604061, 0xD65F03C0, 0x1E604060
    .long 0x1E604081, 0xD65F03C0, 0x1E604080, 0x1E614061, 0xD65F03C0, 0x1E614060, 0x1E614081, 0xD65F03C0
    .long 0xF81F0FFE, 0x97FFFFCE, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFC9, 0x9E660020
    .long 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFC4, 0x1E611800, 0x9E660000, 0xF84107FE, 0xD65F03C0
    .long 0x10002649, 0xFD400122, 0x1E622000, 0x5400050C, 0x10002609, 0xFD400122, 0x1E622000, 0x540004EB
    .long 0x100023C9, 0xFD400122, 0x1E620802, 0x1E664042, 0x9E78004A, 0x100022A9, 0xFD400123, 0x100022A9
    .long 0xFD400124, 0x1F438040, 0x1F448040, 0x1E6E1005, 0x1E6E1002, 0x100028A9, 0x528001AB, 0xFC408523
    .long 0x1E600842, 0x1F431442, 0x7100056B, 0x54FFFF81, 0xB10FF95F, 0x540000CB, 0x910FFD4A, 0xD34C2D4A
    .long 0x9E670143, 0x1E630840, 0xD65F03C0, 0x9117FD4A, 0xD34C2D4A, 0x9E670143, 0x1E630842, 0x10002229
    .long 0xFD400123, 0x1E630840, 0xD65F03C0, 0x100021E9, 0xFD400120, 0xD65F03C0, 0x9E6703E0, 0xD65F03C0
    .long 0xF81F0FFE, 0x97FFFFCF, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0x1E602008, 0x54000626, 0x5400060B
    .long 0x54000640, 0x9E660009, 0x1000200A, 0xF940014B, 0xEB0B013F, 0x54000600, 0xD374F92A, 0xD10FFD4A
    .long 0xB10FFD5F, 0x540000E1, 0x10001E8B, 0xFD400162, 0x1E620800, 0x9E660009, 0xD374F92A, 0xD110D54A
    .long 0xD2E7FE0B, 0x9240CD29, 0xAA0B0129, 0x9E670120, 0x10001C0B, 0xFD400162, 0x1E622000, 0x5400008D
    .long 0x1E6C1002, 0x1E620800, 0x9100054A, 0x1E6E1005, 0x1E653802, 0x1E652800, 0x1E601842, 0x1E620843
    .long 0x9E6703E4, 0x10002369, 0x528001CB, 0xFC408520, 0x1F430084, 0x7100056B, 0x54FFFFA1, 0x1E620884
    .long 0x1E601005, 0x1E650884, 0x9E620145, 0x100018A9, 0xFD400120, 0x1F4010A0, 0xD65F03C0, 0x10001AE9
    .long 0xFD400120, 0xD65F03C0, 0x10001A49, 0xFD400120, 0xD65F03C0, 0x100019A9, 0xFD400120, 0xD65F03C0
    .long 0xF81F0FFE, 0x97FFFFC4, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFBF, 0x100015E9
    .long 0xFD400122, 0x1E620800, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFB7, 0x10001569
    .long 0xFD400122, 0x1E620800, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0x1E602028, 0x54000081, 0x1E6E1000
    .long 0x9E660000, 0xD65F03C0, 0x1E602008, 0x54000101, 0x1E602028, 0x5400008C, 0x10001589, 0xF9400120
    .long 0xD65F03C0, 0xAA1F03E0, 0xD65F03C0, 0xF81F0FFE, 0x1E602008, 0x540001CC, 0x1E65C022, 0x1E612040
    .long 0x54000221, 0x9E78002C, 0x1E614000, 0x97FFFF9A, 0x1E610800, 0x97FFFF63, 0x3600004C, 0x1E614000
    .long 0x9E660000, 0xF84107FE, 0xD65F03C0, 0x97FFFF92, 0x1E610800, 0x97FFFF5B, 0x9E660000, 0xF84107FE
    .long 0xD65F03C0, 0x100012A9, 0xF9400120, 0xF84107FE, 0xD65F03C0, 0x5280000A, 0x1E602008, 0x5400006A
    .long 0x3200014A, 0x1E614000, 0x1E6E1005, 0x1E652000, 0x5400006D, 0x321F014A, 0x1E6018A0, 0x10000F29
    .long 0xFD400122, 0x1E622000, 0x5400010D, 0x321E014A, 0x10000E49, 0xFD400122, 0x1E620803, 0x1E653863
    .long 0x1E622800, 0x1E601860, 0x1E600802, 0x9E6703E3, 0x10001989, 0x5280016B, 0xFC408524, 0x1F421063
    .long 0x7100056B, 0x54FFFFA1, 0x1E630800, 0x3610008A, 0x100009C9, 0xFD400122, 0x1E622800, 0x3608008A
    .long 0x10000909, 0xFD400122, 0x1E603840, 0x3600004A, 0x1E614000, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFD6
    .long 0x9E660000, 0xF84107FE, 0xD65F03C0, 0x1E602028, 0x540003E6, 0x540000EC, 0x5400010B, 0x1E602008
    .long 0x5400028C, 0x540002CB, 0x9E6703E0, 0xD65F03C0, 0x1E611800, 0x17FFFFC8, 0xF81F0FFE, 0x1E604006
    .long 0x1E611800, 0x97FFFFC4, 0x10000589, 0xFD400122, 0x1E6020C8, 0x5400008B, 0x1E622800, 0xF84107FE
    .long 0xD65F03C0, 0x1E623800, 0xF84107FE, 0xD65F03C0, 0x10000489, 0xFD400120, 0xD65F03C0, 0x10000429
    .long 0xFD400120, 0x1E614000, 0xD65F03C0, 0x10000869, 0xFD400120, 0xD65F03C0, 0xF81F0FFE, 0x97FFFFDC
    .long 0x9E660000, 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x1E6E1005, 0x1E600802, 0x1E6238A2, 0x1E61C041
    .long 0x97FFFFD3, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0xF81F0FFE, 0x1E604001, 0x1E6E1005, 0x1E600802
    .long 0x1E6238A2, 0x1E61C040, 0x97FFFFC9, 0x9E660000, 0xF84107FE, 0xD65F03C0, 0x54442D18, 0x400921FB
    .long 0x54442D18, 0x3FF921FB, 0x382D7365, 0x3FE0C152, 0x54400000, 0x3FF921FB, 0x1A626331, 0x3DD0B461
    .long 0x6DC9C883, 0x3FE45F30, 0xFEFA0000, 0x3FE62E42, 0x00000000, 0x3D7CF780, 0x652B82FE, 0x3FF71547
    .long 0xFEFA39EF, 0x3FE62E42, 0x1526E50D, 0x3FDBCB7B, 0x667F3BCD, 0x3FF6A09E, 0xE8584CAA, 0x3FFBB67A
    .long 0x5E9ECD58, 0x3FD12614, 0xFEFA39EF, 0x40862E42, 0xD52D3052, 0xC0874910, 0x00000000, 0x43500000
    .long 0x00000000, 0x1FF00000, 0x00000000, 0x7FF00000, 0x00000000, 0xFFF00000, 0x00000000, 0x7FF80000
    .long 0x1A41A41A, 0x3F7A41A4, 0x29E4129E, 0x3F829E41, 0x1C71C71C, 0x3F8C71C7, 0x18618618, 0x3F986186
    .long 0x9999999A, 0x3FA99999, 0x55555555, 0x3FC55555, 0x16816817, 0x3F768168, 0xF07C1F08, 0x3F7F07C1
    .long 0x16C16C17, 0x3F86C16C, 0x92492492, 0x3F924924, 0x11111111, 0x3FA11111, 0x55555555, 0x3FB55555
    .long 0x00000000, 0x3FE00000, 0x13B13B14, 0x3FB3B13B, 0x55555555, 0x3FB55555, 0x745D1746, 0x3FB745D1
    .long 0x9999999A, 0x3FB99999, 0x1C71C71C, 0x3FBC71C7, 0x00000000, 0x3FC00000, 0x92492492, 0x3FC24924
    .long 0x55555555, 0x3FC55555, 0x9999999A, 0x3FC99999, 0x00000000, 0x3FD00000, 0x55555555, 0x3FD55555
    .long 0x00000000, 0x3FE00000, 0x00000000, 0x3FF00000, 0xBDA12F68, 0x3FA2F684, 0x47AE147B, 0x3FA47AE1
    .long 0x590B2164, 0x3FA642C8, 0x18618618, 0x3FA86186, 0xBCA1AF28, 0x3FAAF286, 0x1E1E1E1E, 0x3FAE1E1E
    .long 0x11111111, 0x3FB11111, 0x13B13B14, 0x3FB3B13B, 0x745D1746, 0x3FB745D1, 0x1C71C71C, 0x3FBC71C7
    .long 0x92492492, 0x3FC24924, 0x9999999A, 0x3FC99999, 0x55555555, 0x3FD55555, 0x00000000, 0x3FF00000
    .long 0x18618618, 0x3FA86186, 0xBCA1AF28, 0xBFAAF286, 0x1E1E1E1E, 0x3FAE1E1E, 0x11111111, 0xBFB11111
    .long 0x13B13B14, 0x3FB3B13B, 0x745D1746, 0xBFB745D1, 0x1C71C71C, 0x3FBC71C7, 0x92492492, 0xBFC24924
    .long 0x9999999A, 0x3FC99999, 0x55555555, 0xBFD55555, 0x00000000, 0x3FF00000
.La64_math_blob_end:

SEC_TEXT
# --- Pure ARM64 NEON SIMD String + TypeScript Str Ext + O(n) MSB Radix Sort (simd_str_blob.s) ---
a64_emit_simd_str:
    push rbx; push r12; push r13; push r14; push r15
    xor r13d, r13d                          # patch offset for wrap_strext -> blob+4 (0 if none)
    xor r14d, r14d                          # patch offset for wrap_vecsort -> blob+8 (0 if none)
    test dword ptr [rip + g_used_helpers2], HBIT2_STR_EXT
    jz 1f
    # Trampoline: b HELPER_STR_ALLOC (4B), then HELPER_STR_EXT wrapper: adr x4, -4; b blob+4
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_STR_ALLOC
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STR_EXT * 8], rax
    mov edi, 0x10FFFFE4; call a64_emit32    # adr x4, -4 (&tramp_alloc)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b blob+4 (patched below!)
1:  test dword ptr [rip + g_used_helpers2], HBIT2_VEC_SORT
    jz 15f
    # Trampolines: b HELPER_VEC_GROW (-8), b HELPER_VEC_FREE (-4)
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_VEC_GROW
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; xor ecx, ecx; call patch_add
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_VEC_FREE
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; xor ecx, ecx; call patch_add
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_VEC_SORT * 8], rax
    mov edi, 0x10FFFFC3; call a64_emit32    # adr x3, -8 (&tramp_vgrow)
    mov edi, 0x10FFFFC4; call a64_emit32    # adr x4, -8 (&tramp_vfree)
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b blob+8 (patched below!)
15: mov r15, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STR_INDEX_OF * 8], r15
    test r13, r13; jz 16f
    mov edi, r13d; lea esi, [r15d + 4]; call a64_patch_b26
16: test r14, r14; jz 17f
    mov edi, r14d; lea esi, [r15d + 8]; call a64_patch_b26
17: lea rdi, [rip + .La64_simd_str_blob]
    mov esi, .La64_simd_str_blob_end - .La64_simd_str_blob
    call emit_lz_code
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# --- Pure ARM64 NEON SIMD RFC-8259 JSON Engine (json_blob.s) ---
a64_emit_json_op:
    push rbx; push r12
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_STR_ALLOC
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_JSON_OP * 8], rax
    mov edi, 0x10FFFFE5; call a64_emit32    # adr x5, -4 (&tramp_alloc) -> falls into json_blob
    lea rdi, [rip + .La64_json_blob]
    mov esi, .La64_json_blob_end - .La64_json_blob
    call emit_lz_code
    pop r12; pop rbx
    ret

# --- Pure ARM64 NEON SIMD-Prefiltered Thompson NFA Regex Engine (regex_blob.s) ---
a64_emit_regex_op:
    push rbx; push r12
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_STR_ALLOC (+0)
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_VEC_PUSH (+4)
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; xor ecx, ecx; call patch_add
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_REGEX_OP * 8], rax
    mov edi, 0x10FFFFC4; call a64_emit32    # adr x4, -8 (&tramp_alloc)
    mov edi, 0x10FFFFC5; call a64_emit32    # adr x5, -8 (&tramp_vpush) -> falls into regex_blob
    lea rdi, [rip + .La64_regex_blob]
    mov esi, .La64_regex_blob_end - .La64_regex_blob
    call emit_lz_code
    pop r12; pop rbx
    ret

# --- Pure ARM64 Hardware-Accelerated Stdlib Engine (stdlib_ext_blob.s) ---
a64_emit_stdlib_ext:
    push rbx; push r12
    cmp qword ptr [rip + g_bss_size], 0x61000
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x61000
1:  # Align the payload after the trampoline, wrapper and optional cache reset.
8:  mov rax, qword ptr [rip + g_code_len]
    add rax, 28
    cmp qword ptr [rip + cg_str_reset_shared], 0
    je 10f
    add rax, 8 * 4
10:
    test rax, 63
    jz 9f
    mov edi, 0xD503201F; call a64_emit32    # nop (cold padding before entry!)
    jmp 8b
9:  mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_STR_ALLOC (+0)
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STDLIB_EXT * 8], rax
    mov edi, 0x10FFFFE5; call a64_emit32    # adr x5, -4 (&tramp_alloc)
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000006; call a64_emit32    # adrp x6, bss_page
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x914180C6; call a64_emit32    # add x6, x6, #0x60, lsl #12
    mov edi, 0x910400C6; call a64_emit32    # add x6, x6, #0x100 (rand BSS state)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 4f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 41f
    mov edi, 0xD2800007; jmp 5f             # mov x7, #0 (Linux)
41: mov edi, 0xD2800047; jmp 5f             # mov x7, #2 (FreeBSD)
4:  mov edi, 0xD2800027                     # mov x7, #1 (macOS Apple Silicon HW crypto)
5:  call a64_emit32
    test qword ptr [rip + g_used_helpers2], HBIT2_SYNC_OP
    jnz 6f
    mov edi, 0xD2800010; jmp 7f             # mov x16, #0 (single-threaded: direct bump alloc safe!)
6:  mov edi, 0xD2800030                     # mov x16, #1 (multi-threaded: use locked HELPER_STR_ALLOC)
7:  call a64_emit32
    # Clear only the pointer keys. Lengths and path offsets are ignored
    # on a miss, and the allocator and random state must survive the call.
    cmp qword ptr [rip + cg_str_reset_shared], 0
    je 10f
    .irp offset, 0x40, 0x50, 0x60, 0x70, 0x80, 0x90, 0xA0, 0xB0
    mov edi, 0xF90000DF | (\offset << 7)    # str xzr, [x6, #offset]
    call a64_emit32
    .endr
10:
    lea rdi, [rip + .La64_stdlib_ext_blob]
    mov esi, .La64_stdlib_ext_blob_end - .La64_stdlib_ext_blob
    call emit_lz_code
    pop r12; pop rbx
    ret

# --- Pure ARM64 Assembly Production Runtime Engine (prod_ext_blob.inc) ---
a64_emit_prod_ext:
    push rbx; push r12
    cmp qword ptr [rip + g_bss_size], 0x174000
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x174000
1:  mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_STR_ALLOC (+0)
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_PROD_EXT * 8], rax
    mov edi, 0x10FFFFE5; call a64_emit32    # adr x5, -4 (&tramp_alloc)
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000006; call a64_emit32    # adrp x6, bss_page
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x9145C0C6; call a64_emit32    # add x6, x6, #0x170, lsl #12 (bss + 0x170000)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 4f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 41f
    mov edi, 0xD2800007; jmp 5f             # mov x7, #0 (Linux)
41: mov edi, 0xD2800047; jmp 5f             # mov x7, #2 (FreeBSD)
4:  mov edi, 0xD2800027                     # mov x7, #1 (macOS)
5:  call a64_emit32
    lea rdi, [rip + .La64_prod_ext_blob]
    mov esi, .La64_prod_ext_blob_end - .La64_prod_ext_blob
    call emit_lz_code
    pop r12; pop rbx
    ret

SEC_RODATA
.La64_s_darwin:  .asciz "darwin"
.La64_s_linux:   .asciz "linux"
.La64_s_windows: .asciz "windows"
.La64_s_freebsd: .asciz "freebsd"
.La64_s_arm64:   .asciz "arm64"
.La64_s_tmp:     .asciz "/tmp"
.p2align 3
.La64_simd_str_blob:
.include "compiler/backend/arm64/simd_str_blob.lz.inc"
.La64_simd_str_blob_end:
.p2align 3
.La64_json_blob:
.include "compiler/backend/arm64/json_blob.lz.inc"
.La64_json_blob_end:
.p2align 3
.La64_regex_blob:
.include "compiler/backend/arm64/regex_blob.lz.inc"
.La64_regex_blob_end:
.p2align 3
.La64_stdlib_ext_blob:
.include "compiler/backend/arm64/stdlib_ext_blob.lz.inc"
.La64_stdlib_ext_blob_end:
.p2align 3
.La64_prod_ext_blob:
.include "compiler/backend/arm64/prod_ext_blob.lz.inc"
.La64_prod_ext_blob_end:
