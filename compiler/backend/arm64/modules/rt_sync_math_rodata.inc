# compiler/backend/arm64/modules/rt_sync_math_rodata.inc — Runtime: sync, math & rodata/SIMD blobs
# Shared OS-independent ARM64 sync emitters (#628): reused by POSIX & Windows ARM64 sync runtimes.
# a64_emit_sync_dispatch(rdi=patch_slots_top): emits O(1) 17-entry jump table, storing b-placeholder offsets at [rdi - k*4].
.global a64_emit_sync_dispatch
a64_emit_sync_dispatch:
    push rbx; push r12
    mov r12, rdi
    WORDS
    .long 0xF100401F         # cmp x0, #16
    .long 0x54000069         # b.ls +12 (in range -> .jtab_go)
    .long 0xD2800000         # mov x0, #0
    .long 0xD65F03C0         # ret
    .long 0x10000069         # adr x9, +12 (.jtab)
    .long 0x8B000929         # add x9, x9, x0, lsl #2
    .long 0xD61F0120         # br x9
    WORDS_END
    xor ebx, ebx
.Lasd_loop:
    cmp ebx, 17; jae .Lasd_done
    call a64_emit_b_ph                      # b op_k (patched via a64_patch_b26)
    mov rdx, rbx; neg rdx
    mov dword ptr [r12 + rdx * 4], eax
    inc ebx; jmp .Lasd_loop
.Lasd_done:
    pop r12; pop rbx
    ret

# Shared OS-independent ARM64 atomic operations (ops 3..6) (#628)
.global a64_emit_sync_atomic_load
a64_emit_sync_atomic_load:
    WORD_PAIR 0xD5033BBF, 0xC8DFFC20        # dmb ish ; ldar x0, [x1]
    call a64_ret
    ret

.global a64_emit_sync_atomic_store
a64_emit_sync_atomic_store:
    WORD_PAIR 0xC89FFC22, 0xD5033BBF        # stlr x2, [x1] ; dmb ish
    call a64_ret
    ret

.global a64_emit_sync_atomic_add
a64_emit_sync_atomic_add:
    WORDS
    .long 0xC85FFC20         # ldaxr x0, [x1]
    .long 0x8B02000B         # add x11, x0, x2
    .long 0xC80AFC2B         # stlxr w10, x11, [x1]
    .long 0x35FFFFAA         # cbnz w10, -12
    .long 0xD65F03C0         # ret
    WORDS_END
    ret

.global a64_emit_sync_atomic_cas
a64_emit_sync_atomic_cas:
    WORDS
    .long 0xC85FFC29         # ldaxr x9, [x1]
    .long 0xEB02013F         # cmp x9, x2
    .long 0x540000A1         # b.ne +20 (fail -> clrex)
    .long 0xC80AFC23         # stlxr w10, x3, [x1]
    .long 0x35FFFF8A         # cbnz w10, -16
    .long 0xD2800020         # mov x0, #1
    .long 0xD65F03C0         # ret
    .long 0xD5033F5F         # clrex
    .long 0xD2800000         # mov x0, #0
    .long 0xD65F03C0         # ret
    WORDS_END
    ret

# a64_emit_sync_chan_ring_push(edi=ring_off): emits chanSend ring[tail]=val, wrap tail, len++ (#628)
# Expects x19=ch, x20=val; ring_off is 64 on POSIX, 72 on Windows.
.global a64_emit_sync_chan_ring_push
a64_emit_sync_chan_ring_push:
    push rbx; push r12
    mov ebx, edi
    mov edi, 0xF9401669; call a64_emit32    # ldr x9, [x19, #40] (tail)
    mov edi, ebx; shl edi, 10; or edi, 0x9100026A; call a64_emit32 # add x10, x19, #ring_off (&ring[0])
    WORDS
    .long 0xF8297954         # str x20, [x10, x9, lsl #3]
    .long 0x91000529         # add x9, x9, #1
    .long 0xF9400A6A         # ldr x10, [x19, #16] (cap)
    .long 0xEB0A013F         # cmp x9, x10
    WORDS_END
    call a64_b_lo; mov r12, rax             # b.lo 1f
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov edi, r12d; call a64_patch_b19_here
    WORDS
    .long 0xF9001669         # str x9, [x19, #40] (tail)
    .long 0xF9400E69         # ldr x9, [x19, #24] (len)
    .long 0x91000529         # add x9, x9, #1
    .long 0xF9000E69         # str x9, [x19, #24] (len)
    WORDS_END
    pop r12; pop rbx
    ret

# a64_emit_sync_chan_ring_pop(edi=ring_off): emits chanRecv val=ring[head], wrap head, len-- (#628)
# Expects x19=ch, outputs x21=val; ring_off is 64 on POSIX, 72 on Windows.
.global a64_emit_sync_chan_ring_pop
a64_emit_sync_chan_ring_pop:
    push rbx; push r12
    mov ebx, edi
    mov edi, 0xF9401269; call a64_emit32    # ldr x9, [x19, #32] (head)
    mov edi, ebx; shl edi, 10; or edi, 0x9100026A; call a64_emit32 # add x10, x19, #ring_off (&ring[0])
    WORDS
    .long 0xF8697955         # ldr x21, [x10, x9, lsl #3] (val)
    .long 0x91000529         # add x9, x9, #1
    .long 0xF9400A6A         # ldr x10, [x19, #16] (cap)
    .long 0xEB0A013F         # cmp x9, x10
    WORDS_END
    call a64_b_lo; mov r12, rax             # b.lo 1f
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov edi, r12d; call a64_patch_b19_here
    WORDS
    .long 0xF9001269         # str x9, [x19, #32] (head)
    .long 0xF9400E69         # ldr x9, [x19, #24] (len)
    .long 0xD1000529         # sub x9, x9, #1
    .long 0xF9000E69         # str x9, [x19, #24] (len)
    WORDS_END
    pop r12; pop rbx
    ret

# --- Linux ARM64 Zero-Libc Concurrency Helper ("sync": clone/futex Threads, LL/SC Atomics, Mutex, MPMC Channel) ---
# HELPER_SYNC_OP(x0=op, x1=a1, x2=a2, x3=a3) -> x0
a64_emit_sync_op:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne 1f
    jmp a64_win_emit_sync_op
1:  push rbp
    mov rbp, rsp
    sub rsp, 128                            # [rbp-4..-68]=17 dispatch patches, [rbp-80]=mlock_off, [rbp-84]=munlock_off, [rbp-88]=slab_alloc, [rbp-92]=slab_free
    push rbx; push r12; push r13; push r14; push r15

    # Reserve bss+0x61080..0x6109F for thread-safe 64-byte atomic/mutex/inline-task slab (#665, #248)
    cmp qword ptr [rip + g_bss_size], 0x62000
    jae 2f
    mov qword ptr [rip + g_bss_size], 0x62000
2:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_SYNC_OP * 8], rax

    # O(1) jump-table dispatch on x0 = 0..16 (#664, #628): every op retires identical dispatch instructions
    lea rdi, [rbp - 4]
    call a64_emit_sync_dispatch

    # Shared thread-safe 64B cache-line slab allocator at bss+0x61080 (#665, reused by #248)
    # Layout at bss+0x61080: [+0]=spinlock(u32), [+8]=free_head, [+16]=slab_cur, [+24]=slab_end
    # .Laso_slab_alloc() -> x0 = 64B slot (first 8B zeroed) or 0 on OOM; preserves x19..x30!
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 88], eax
    mov edi, dword ptr [rbp - 36]; mov rsi, rax; call a64_patch_b26 # op 8: mutexNew -> tail-call slab_alloc!
    mov r13, qword ptr [rip + g_code_len]
    call a64_adrp_x8                        # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORDS
    .long 0x91418508         # add x8, x8, #0x61, lsl #12
    .long 0x91020108         # add x8, x8, #0x80 (bss+0x61080)
    .long 0x5280002B         # mov w11, #1
    # .sa_lock:
    .long 0x885FFD09         # ldaxr w9, [x8]
    .long 0x35000069         # cbnz w9, +12 (.sa_yield)
    .long 0x880AFD0B         # stlxr w10, w11, [x8]
    .long 0x3400006A         # cbz w10, +12 (.sa_locked)
    # .sa_yield:
    .long 0xD503203F         # yield
    .long 0x17FFFFFB         # b -20 (.sa_lock)
    # .sa_locked:
    .long 0xF9400500         # ldr x0, [x8, #8] (free_head)
    .long 0xB40000C0         # cbz x0, +24 (.sa_bump)
    .long 0xF9400009         # ldr x9, [x0, #0] (next)
    .long 0xF9000509         # str x9, [x8, #8] (free_head = next)
    .long 0x889FFD1F         # stlr wzr, [x8] (unlock)
    .long 0xF900001F         # str xzr, [x0, #0] (zero state)
    .long 0xD65F03C0         # ret
    # .sa_bump:
    .long 0xA9412900         # ldp x0, x10, [x8, #16] (slab_cur, slab_end)
    .long 0xEB0A001F         # cmp x0, x10
    .long 0x540000A2         # b.hs +20 (.sa_refill)
    .long 0x91010009         # add x9, x0, #64
    .long 0xF9000909         # str x9, [x8, #16] (slab_cur += 64)
    .long 0x889FFD1F         # stlr wzr, [x8] (unlock)
    .long 0xD65F03C0         # ret
    # .sa_refill: unlock before mmap(16384 = 256 x 64B slots)
    .long 0x889FFD1F         # stlr wzr, [x8]
    .long 0xD2880001         # mov x1, #16384
    WORDS_END
    call a64_emit_mmap_anon
    mov edi, 0xF100001F; call a64_word_b_le # cmp x0, #0 ; b.le .sa_oom
    mov r12, rax
    mov r13, qword ptr [rip + g_code_len]
    call a64_adrp_x8                        # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORDS
    .long 0x91418508         # add x8, x8, #0x61, lsl #12
    .long 0x91020108         # add x8, x8, #0x80
    .long 0x5280002B         # mov w11, #1
    # .sa_lock2:
    .long 0x885FFD09         # ldaxr w9, [x8]
    .long 0x35000069         # cbnz w9, +12
    .long 0x880AFD0B         # stlxr w10, w11, [x8]
    .long 0x3400006A         # cbz w10, +12
    .long 0xD503203F         # yield
    .long 0x17FFFFFB         # b -20
    # Install new slab unless another thread won the refill race
    .long 0xA9412909         # ldp x9, x10, [x8, #16]
    .long 0xEB0A013F         # cmp x9, x10
    .long 0x540000C3         # b.lo +24 (.sa_race)
    .long 0x91010009         # add x9, x0, #64
    .long 0x9140100A         # add x10, x0, #16384
    .long 0xA9012909         # stp x9, x10, [x8, #16]
    .long 0x889FFD1F         # stlr wzr, [x8]
    .long 0xD65F03C0         # ret
    # .sa_race: lost refill race -> release redundant 16 KiB slab and retry
    .long 0x889FFD1F         # stlr wzr, [x8]
    .long 0xD2880001         # mov x1, #16384
    WORDS_END
    mov edi, 215; mov esi, 73; call a64_emit_syscall # SYS_munmap(x0, 16384)
    mov edi, dword ptr [rbp - 88]; call a64_emit_b_to # b .Laso_slab_alloc
    # .sa_oom:
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xD2800000, 0xD65F03C0        # mov x0, #0 ; ret

    # .Laso_slab_free(x1=ptr) -> x0 = 0; preserves x19..x30!
    # Also directly handles op 7 (atomicFree) and op 11 (mutexFree) (#664, #665).
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 92], eax
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26_here # op 7: atomicFree
    mov edi, dword ptr [rbp - 48]; call a64_patch_b26_here # op 11: mutexFree
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    mov r13, qword ptr [rip + g_code_len]
    call a64_adrp_x8                        # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORDS
    .long 0x91418508         # add x8, x8, #0x61, lsl #12
    .long 0x91020108         # add x8, x8, #0x80
    .long 0x5280002B         # mov w11, #1
    .long 0x885FFD09         # ldaxr w9, [x8]
    .long 0x35000069         # cbnz w9, +12
    .long 0x880AFD0B         # stlxr w10, w11, [x8]
    .long 0x3400006A         # cbz w10, +12
    .long 0xD503203F         # yield
    .long 0x17FFFFFB         # b -20
    .long 0xF9400509         # ldr x9, [x8, #8] (old free_head)
    .long 0xF9000029         # str x9, [x1, #0] (slot->next = old)
    .long 0xF9000501         # str x1, [x8, #8] (free_head = slot)
    .long 0x889FFD1F         # stlr wzr, [x8] (unlock)
    WORDS_END
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xD2800000, 0xD65F03C0        # mov x0, #0 ; ret

    # op 0: spawn(x1=fn_ptr, x2=arg, x3=extra_args_ptr_or_0) -> x0=handle (1 MiB mmap TCB + stack)
    # On thread-create or mmap failure (#248), runs fn synchronously on current thread and
    # returns a tagged 64B slab slot (slot | 1) holding ret_val so join/await gets the real result.
    mov edi, dword ptr [rbp - 4]; call a64_patch_b26_here
    WORDS
    .long 0xA9BD53F3         # stp x19, x20, [sp, #-48]!
    .long 0xA9015BF5         # stp x21, x22, [sp, #16]
    .long 0xA9027BFD         # stp x29, x30, [sp, #32]
    .long 0xAA0103F4         # mov x20, x1 (fn_ptr)
    .long 0xAA0203F5         # mov x21, x2 (arg)
    .long 0xAA0303F6         # mov x22, x3 (extra_args_ptr or 0)
    WORDS_END
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64
    call a64_emit_mmap_anon
    mov edi, 0xF100001F; call a64_word_b_le    # cmp x0, #0
    mov r12, rax # b.le sp_fail
    WORDS
    .long 0xAA0003F3         # mov x19, x0 (TCB)
    .long 0x52800029         # mov w9, #1
    .long 0xB9000269         # str w9, [x19, #0] (running / cleartid = 1)
    .long 0xF9000674         # str x20, [x19, #8] (fn_ptr)
    .long 0xF9000A75         # str x21, [x19, #16] (arg)
    .long 0xF9000E7F         # str xzr, [x19, #24] (ret_val)
    # Copy multi-arg async buffer [x22+0..40] into [x19+352..392] if x22 != 0
    .long 0xB4000136         # cbz x22, +36 (skip multi-arg copy)
    .long 0xD2800029         # mov x9, #1
    .long 0xF900AE69         # str x9, [x19, #344]
    .long 0xA9402AC9         # ldp x9, x10, [x22, #0]
    .long 0xA9162A69         # stp x9, x10, [x19, #352]
    .long 0xA9412AC9         # ldp x9, x10, [x22, #16]
    .long 0xA9172A69         # stp x9, x10, [x19, #368]
    .long 0xA9422AC9         # ldp x9, x10, [x22, #32]
    .long 0xA9182A69         # stp x9, x10, [x19, #384]
    WORDS_END
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Laso_sp_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je .Laso_sp_fbsd
    mov edi, 1; mov esi, 0x100000 - 16; call a64_mov_imm64
    WORD_PAIR 0x8B010261, 0xF9000033  # add x1, x19, x1 (child_stack) ; str x19, [x1, #0] (TCB on child stack)
    xor edi, edi; mov esi, CLONE_PAR_FLAGS | 0x40000; call a64_mov_imm64 # x0 = flags (+ CLONE_SYSVSEM for Linux/QEMU)
    WORD_PAIR 0xD2800002, 0xD2800003  # mov x2, #0 (ptid) ; mov x3, #0 (tls — ARM64 CONFIG_CLONE_BACKWARDS!)
    mov edi, 0xAA1303E4; call a64_emit32  # mov x4, x19 (ctid = &tcb.cleartid)
    mov edi, 220; xor esi, esi; call a64_emit_syscall  # SYS_clone
    call a64_cbz_x0; mov r13, rax   # cbz x0, .child
    mov edi, 0xF100001F; call a64_word_b_lt    # cmp x0, #0
    mov r14, rax  # b.lt sp_unmap
    WORDS
    .long 0xAA1303E0         # mov x0, x19 (handle)
    .long 0xA9427BFD         # ldp x29, x30, [sp, #32]
    .long 0xA9415BF5         # ldp x21, x22, [sp, #16]
    .long 0xA8C353F3         # ldp x19, x20, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END
    # .child:
    mov edi, r13d; call a64_patch_b19_here
    WORDS
    .long 0xF94003F3         # ldr x19, [sp, #0] (TCB)
    .long 0x910043FF         # add sp, sp, #16
    .long 0xF9400A60         # ldr x0, [x19, #16] (arg)
    .long 0xF9400669         # ldr x9, [x19, #8] (fn_ptr)
    .long 0xF940AE6A         # ldr x10, [x19, #344]
    .long 0xB400008A         # cbz x10, +16
    .long 0xA9560660         # ldp x0, x1, [x19, #352]
    .long 0xA9570E62         # ldp x2, x3, [x19, #368]
    .long 0xA9581664         # ldp x4, x5, [x19, #384]
    .long 0xD63F0120         # blr x9
    .long 0xF9000E60         # str x0, [x19, #24] (ret_val)
    .long 0xD5033BBF         # dmb ish
    .long 0xD2800000         # mov x0, #0
    WORDS_END
    mov edi, 93; xor esi, esi; call a64_emit_syscall   # SYS_exit (thread only!)
    jmp .Laso_sp_common_fail
.Laso_sp_fbsd:
    # FreeBSD ARM64: thr_new(&thr_param, 104) (455) + thr_exit(&tcb.done_state) (431)
    WORDS
    .long 0xB900027F         # str wzr, [x19, #0] (done_state = 0; thr_exit sets 1)
    .long 0xD101C3FF         # sub sp, sp, #112 (struct thr_param = 104B)
    .long 0xA9007FFF         # stp xzr, xzr, [sp, #0]
    .long 0xA9017FFF         # stp xzr, xzr, [sp, #16]
    .long 0xA9027FFF         # stp xzr, xzr, [sp, #32]
    .long 0xA9037FFF         # stp xzr, xzr, [sp, #48]
    .long 0xA9047FFF         # stp xzr, xzr, [sp, #64]
    .long 0xA9057FFF         # stp xzr, xzr, [sp, #80]
    .long 0xF90033FF         # str xzr, [sp, #96]
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0x10000009         # adr x9, .fbsd_child (patched below)
    .long 0xF90003E9         # str x9, [sp, #0] (start_func)
    .long 0xF90007F3         # str x19, [sp, #8] (arg = tcb)
    .long 0x91400669         # add x9, x19, #4096 (stack_base)
    .long 0xF9000BE9         # str x9, [sp, #16]
    WORDS_END
    mov edi, 10; mov esi, 0x100000 - 4096; call a64_mov_imm64
    WORDS
    .long 0xF9000FEA         # str x10, [sp, #24] (stack_size)
    .long 0x91008269         # add x9, x19, #32 (child_tid)
    .long 0xF9001BE9         # str x9, [sp, #48]
    .long 0x9100A269         # add x9, x19, #40 (parent_tid)
    .long 0xF9001FE9         # str x9, [sp, #56]
    .long 0x910003E0         # mov x0, sp
    .long 0xD2800D01         # mov x1, #104
    WORDS_END
    xor edi, edi; mov esi, 455; call a64_emit_syscall_checked # FreeBSD SYS_thr_new
    WORD_PAIR 0x9101C3FF, 0xF100001F  # add sp, sp, #112 ; cmp x0, #0
    call a64_b_lt; mov r14, rax # b.lt sp_unmap
    WORDS
    .long 0xAA1303E0         # mov x0, x19 (handle)
    .long 0xA9427BFD         # ldp x29, x30, [sp, #32]
    .long 0xA9415BF5         # ldp x21, x22, [sp, #16]
    .long 0xA8C353F3         # ldp x19, x20, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END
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
    WORDS
    .long 0xAA0003F3         # mov x19, x0 (tcb)
    .long 0xF9400A60         # ldr x0, [x19, #16] (arg)
    .long 0xF9400669         # ldr x9, [x19, #8] (fn_ptr)
    .long 0xF940AE6A         # ldr x10, [x19, #344]
    .long 0xB400008A         # cbz x10, +16
    .long 0xA9560660         # ldp x0, x1, [x19, #352]
    .long 0xA9570E62         # ldp x2, x3, [x19, #368]
    .long 0xA9581664         # ldp x4, x5, [x19, #384]
    .long 0xD63F0120         # blr x9
    .long 0xF9000E60         # str x0, [x19, #24] (ret_val)
    .long 0xD5033BBF         # dmb ish
    .long 0xAA1303E0         # mov x0, x19 (&done_state)
    WORDS_END
    xor edi, edi; mov esi, 431; call a64_emit_syscall # FreeBSD SYS_thr_exit
    jmp .Laso_sp_common_fail
.Laso_sp_mac:
    # Darwin ARM64: zero-libc Mach thread_create_running (msgh_id=3412) via mach_msg2_trap (-47)
    # TCB[0]=running, [4]=thr_port, [8]=fn_ptr, [16]=arg, [24]=ret_val, [32..344]=312B Mach msg
    WORDS
    .long 0x92800370         # movn x16, #27 (-28 = mach_task_self_trap)
    .long 0xD4001001         # svc #0x80
    .long 0xAA0003F4         # mov x20, x0 (task)
    .long 0x92800330         # movn x16, #25 (-26 = mach_reply_port_trap)
    .long 0xD4001001         # svc #0x80
    .long 0xAA0003F5         # mov x21, x0 (reply)
    # Fill 312B thread_create_running request at [x19 + 32] (zeroed by mmap MAP_ANON)
    .long 0x91008260         # add x0, x19, #32 (buf)
    WORDS_END
    mov edi, 9; mov esi, 0x1513; call a64_mov_imm64
    mov edi, 0xB9000009; call a64_emit32    # w[0] = 0x1513
    mov edi, 9; mov esi, 312; call a64_mov_imm64
    WORD_PAIR 0xB9000409, 0xB9000814  # w[1] = 312 ; w[2] = task
    mov edi, 0xB9000C15; call a64_emit32  # w[3] = reply
    mov edi, 9; mov esi, 3412; call a64_mov_imm64
    WORDS
    .long 0xB9001409         # w[5] = 3412
    .long 0xD2800029         # mov x9, #1
    .long 0xB9001C09         # w[7] = 1 (NDR)
    .long 0xD28000C9         # mov x9, #6 (ARM_THREAD_STATE64)
    .long 0xB9002009         # w[8] = 6
    .long 0xD2800889         # mov x9, #68 (ARM_THREAD_STATE64_COUNT)
    .long 0xB9002409         # w[9] = 68
    # arm_thread_state64 at buf + 40: st[0]=tcb, st[31]=stack_top, st[32]=child_pc
    .long 0xF9001413         # [buf+40] st[0] (x0) = x19 (tcb)
    WORDS_END
    mov edi, 9; mov esi, 0x100000 - 16; call a64_mov_imm64
    WORD_PAIR 0x8B090269, 0xF9009009  # add x9, x19, x9 (stack_top) ; [buf+40+248=288] st[31] (sp) = x9
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0x10000009, 0xF9009409  # adr x9, .mac_child (patched below) ; [buf+40+256=296] st[32] (pc) = x9
    # mach_msg2_trap(x0=buf, x1=0x200000003, x2=0x13800001513, x3=(reply<<32)|task, x4=0xD5400000000, x5=reply<<32, x6=48, x7=0)
    mov edi, 1; movabs rsi, 0x200000003; call a64_mov_imm64
    mov edi, 2; movabs rsi, 0x13800001513; call a64_mov_imm64
    mov edi, 0xAA158283; call a64_emit32    # orr x3, x20, x21, lsl #32
    mov edi, 4; movabs rsi, 0xD5400000000; call a64_mov_imm64
    WORDS
    .long 0xD3607EA5         # lsl x5, x21, #32
    .long 0xD2800606         # mov x6, #48
    .long 0xD2800007         # mov x7, #0
    .long 0x928005D0         # movn x16, #46 (-47 = mach_msg2_trap)
    .long 0xD4001001         # svc #0x80
    .long 0xB9000660         # str w0, [x19, #4] (stash kr across deallocate)
    # Destroy reply port receive right: mach_port_mod_refs(task, reply, MACH_PORT_RIGHT_RECEIVE=1, -1) (#88)
    .long 0xAA1403E0         # mov x0, x20 (task)
    .long 0xAA1503E1         # mov x1, x21 (reply)
    .long 0xD2800022         # mov x2, #1 (MACH_PORT_RIGHT_RECEIVE)
    .long 0x92800003         # mov x3, #-1
    .long 0x92800250         # movn x16, #18 (-19 = _kernelrpc_mach_port_mod_refs_trap)
    .long 0xD4001001         # svc #0x80
    .long 0xB9400669         # ldr w9, [x19, #4] (reload kr)
    .long 0xB940226A         # ldr w10, [x19, #32] (reply msgh_bits: bit 31 = COMPLEX)
    .long 0x531F7D4A         # lsr w10, w10, #31
    .long 0x5200014A         # eor w10, w10, #1 (0 iff complex reply)
    .long 0x2A0A0129         # orr w9, w9, w10
    .long 0xB9403A6A         # ldr w10, [x19, #56] (msgh_descriptor_count)
    .long 0x5100054A         # sub w10, w10, #1 (0 iff count == 1)
    .long 0x2A0A0129         # orr w9, w9, w10
    WORDS_END
    call a64_cbnz_x9; mov r14, rax # cbnz x9, sp_unmap
    # Save returned thr_port from [x19 + 32 + 28 = x19 + 60] into [x19 + 4]
    WORDS
    .long 0xB9403E69         # ldr w9, [x19, #60]
    .long 0xB9000669         # str w9, [x19, #4]
    .long 0xAA1303E0         # mov x0, x19 (handle)
    .long 0xA9427BFD         # ldp x29, x30, [sp, #32]
    .long 0xA9415BF5         # ldp x21, x22, [sp, #16]
    .long 0xA8C353F3         # ldp x19, x20, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END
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
    WORDS
    .long 0xAA0003F3         # mov x19, x0 (tcb)
    .long 0xF9400A60         # ldr x0, [x19, #16] (arg)
    .long 0xF9400669         # ldr x9, [x19, #8] (fn_ptr)
    .long 0xF940AE6A         # ldr x10, [x19, #344]
    .long 0xB400008A         # cbz x10, +16
    .long 0xA9560660         # ldp x0, x1, [x19, #352]
    .long 0xA9570E62         # ldp x2, x3, [x19, #368]
    .long 0xA9581664         # ldp x4, x5, [x19, #384]
    .long 0xD63F0120         # blr x9
    .long 0xF9000E60         # str x0, [x19, #24] (ret_val)
    .long 0x889FFE7F         # stlr wzr, [x19, #0] (running = 0)
    WORDS_END
    # ulock_wake(UL_COMPARE_AND_WAIT | ULF_NO_ERRNO | ULF_WAKE_ALL, x19, 0)
    xor edi, edi; mov esi, 0x01000101; call a64_mov_imm64
    WORD_PAIR 0xAA1303E1, 0xD2800002  # mov x1, x19 ; mov x2, #0
    WORD_PAIR 0xD2804090, 0xD4001001  # movz x16, #516 (SYS_ulock_wake) ; svc #0x80
    # Park in ulock_wait(x19, 0) until parent join() terminates this thread cleanly
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; mov esi, 0x01000001; call a64_mov_imm64
    WORDS
    .long 0xAA1303E1
    .long 0xD2800002         # mov x2, #0
    .long 0xD2800003         # mov x3, #0
    .long 0xD2804070         # movz x16, #515 (SYS_ulock_wait)
    .long 0xD4001001         # svc #0x80
    WORDS_END
    mov edi, r15d; call a64_emit_b_to
.Laso_sp_common_fail:
    # .sp_unmap: reload fn_ptr/arg from TCB (macOS reused x20/x21 for task/reply) and release 1 MiB stack
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xF9400674, 0xF9400A75        # ldr x20, [x19, #8] ; ldr x21, [x19, #16]
    call a64_mov_x0_x19                     # mov x0, x19
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64
    mov edi, 215; mov esi, 73; call a64_emit_syscall  # SYS_munmap
    # .sp_fail (#248): run synchronously on current thread and store ret_val in tagged 64B slab slot (slot | 1)
    mov edi, r12d; call a64_patch_b19_here
    WORDS
    .long 0xB40000B6         # cbz x22, +20 (.sp_1arg)
    .long 0xA94006C0         # ldp x0, x1, [x22, #0]
    .long 0xA9410EC2         # ldp x2, x3, [x22, #16]
    .long 0xA94216C4         # ldp x4, x5, [x22, #32]
    .long 0x14000002         # b +8 (.sp_call)
    # .sp_1arg:
    .long 0xAA1503E0         # mov x0, x21
    # .sp_call:
    .long 0xD63F0280         # blr x20
    .long 0xAA0003F4         # mov x20, x0 (save ret_val)
    WORDS_END
    mov edi, dword ptr [rbp - 88]; call a64_emit_bl_to # bl .Laso_slab_alloc
    WORDS
    .long 0xB4000060         # cbz x0, +12 (.sp_oom)
    .long 0xF9000014         # str x20, [x0, #0]
    .long 0xB2400000         # orr x0, x0, #1 (inline-completed handle tag)
    # .sp_oom:
    .long 0xA9427BFD         # ldp x29, x30, [sp, #32]
    .long 0xA9415BF5         # ldp x21, x22, [sp, #16]
    .long 0xA8C353F3         # ldp x19, x20, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END

    # op 1: join(x1=handle) -> x0=ret_val
    mov edi, dword ptr [rbp - 8]; call a64_patch_b26_here
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xF240003F; call a64_word_b_ne # tst x1, #1 ; b.ne .join_inline (#248)
    mov r15, rax
    WORD_PAIR 0xA9BF53F3, 0xAA0103F3  # stp x19, x20, [sp, #-16]! ; mov x19, x1
    mov rbx, qword ptr [rip + g_code_len]   # .jloop:
    mov edi, 0x88DFFE62; call a64_emit32    # ldar w2, [x19]
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    mov edi, 2; call a64_emit_cbz_ph; mov r13, rax     # cbz x2, .jdone (Linux/macOS: 1->0)
    jmp 2f
1:  mov edi, 2; call a64_emit_cbnz_ph; mov r13, rax    # cbnz x2, .jdone (FreeBSD thr_exit: 0->1)
2:
    WORD_PAIR 0xAA1303E0, 0xD2800001  # mov x0, x19 ; mov x1, #0 (WAIT)
    call a64_emit_futex_sys
    mov edi, ebx; call a64_emit_b_to
    # .jdone:
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0xF9400E74; call a64_emit32    # ldr x20, [x19, #24] (ret_val)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne .Laso_jn_unmap
    # Darwin ARM64: thread_terminate(thr_port) BEFORE munmap so child is completely off stack!
    WORDS
    .long 0xA9BF5BF5         # stp x21, x22, [sp, #-16]!
    .long 0xB9400676         # ldr w22, [x19, #4] (thr_port)
    .long 0x92800330         # movn x16, #25 (-26 = mach_reply_port)
    .long 0xD4001001         # svc #0x80
    .long 0xAA0003F5         # mov x21, x0 (reply)
    # Build 24B thread_terminate msg at [x19 + 32] (zero first 48B)
    .long 0x91008260         # add x0, x19, #32
    .long 0xA9007C1F         # stp xzr, xzr, [x0, #0]
    .long 0xA9017C1F         # stp xzr, xzr, [x0, #16]
    .long 0xA9027C1F         # stp xzr, xzr, [x0, #32]
    WORDS_END
    mov edi, 9; mov esi, 0x1511; call a64_mov_imm64
    WORDS
    .long 0xB9000009         # w[0] = 0x1511
    .long 0xD2800309         # mov x9, #24
    .long 0xB9000409         # w[1] = 24
    .long 0xB9000816         # w[2] = thr_port
    .long 0xB9000C15         # w[3] = reply
    WORDS_END
    mov edi, 9; mov esi, 3600; call a64_mov_imm64
    mov edi, 0xB9001409; call a64_emit32    # w[5] = 3600 (thread_terminate)
    mov edi, 1; movabs rsi, 0x200000003; call a64_mov_imm64
    mov edi, 2; movabs rsi, 0x1800001511; call a64_mov_imm64
    mov edi, 0xAA1582C3; call a64_emit32    # orr x3, x22, x21, lsl #32
    mov edi, 4; movabs rsi, 0xE1000000000; call a64_mov_imm64
    WORDS
    .long 0xD3607EA5         # lsl x5, x21, #32
    .long 0xD2800586         # mov x6, #44
    .long 0xD2800007         # mov x7, #0
    .long 0x928005D0         # movn x16, #46 (-47 = mach_msg2_trap)
    .long 0xD4001001         # svc #0x80
    # Destroy reply port receive right + deallocate thr_port send right (#88)
    .long 0x92800370         # movn x16, #27 (-28 = mach_task_self)
    .long 0xD4001001
    .long 0xAA0003E9         # mov x9, x0 (task)
    .long 0xAA1503E1         # mov x1, x21 (reply)
    .long 0xD2800022         # mov x2, #1 (MACH_PORT_RIGHT_RECEIVE)
    .long 0x92800003         # mov x3, #-1
    .long 0x92800250         # movn x16, #18 (-19 = _kernelrpc_mach_port_mod_refs_trap)
    .long 0xD4001001
    .long 0x92800370         # mach_task_self
    .long 0xD4001001
    .long 0xAA1603E1         # mov x1, x22 (thr_port)
    .long 0x92800230         # mach_port_deallocate
    .long 0xD4001001
    .long 0xA8C15BF5         # ldp x21, x22, [sp], #16
    WORDS_END
.Laso_jn_unmap:
    call a64_mov_x0_x19    # mov x0, x19
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64
    mov edi, 215; mov esi, 73; call a64_emit_syscall  # SYS_munmap
    WORD_PAIR 0xAA1403E0, 0xA8C153F3  # mov x0, x20 ; ldp x19, x20, [sp], #16
    call a64_ret  # ret
    # .join_inline (#248): untag 64B slot, read ret_val, return slot to slab free list
    mov edi, r15d; call a64_patch_b19_here
    WORDS
    .long 0xA9BF7BF3         # stp x19, x30, [sp, #-16]!
    .long 0x927FF821         # and x1, x1, #-2 (clear bit 0)
    .long 0xF9400033         # ldr x19, [x1, #0] (ret_val)
    WORDS_END
    mov edi, dword ptr [rbp - 92]; call a64_emit_bl_to # bl .Laso_slab_free
    WORDS
    .long 0xAA1303E0         # mov x0, x19
    .long 0xA8C17BF3         # ldp x19, x30, [sp], #16
    .long 0xD65F03C0         # ret
    WORDS_END
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xD2800000, 0xD65F03C0

    # op 2: atomicNew(x1=init) — 64B slab slot (#665)
    mov edi, dword ptr [rbp - 12]; call a64_patch_b26_here
    WORD_PAIR 0xA9BF7BF3, 0xAA0103F3        # stp x19, x30, [sp, #-16]! ; mov x19, x1
    mov edi, dword ptr [rbp - 88]; call a64_emit_bl_to # bl .Laso_slab_alloc
    WORDS
    .long 0xB4000040         # cbz x0, +8
    .long 0xF9000013         # str x19, [x0, #0]
    .long 0xA8C17BF3         # ldp x19, x30, [sp], #16
    .long 0xD65F03C0         # ret
    WORDS_END

    # op 3: atomicLoad(x1=a)
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26_here
    call a64_emit_sync_atomic_load

    # op 4: atomicStore(x1=a, x2=val)
    mov edi, dword ptr [rbp - 20]; call a64_patch_b26_here
    call a64_emit_sync_atomic_store

    # op 5: atomicAdd(x1=a, x2=delta) -> old_val
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26_here
    call a64_emit_sync_atomic_add

    # op 6: atomicCas(x1=a, x2=exp, x3=des) -> bool
    mov edi, dword ptr [rbp - 28]; call a64_patch_b26_here
    call a64_emit_sync_atomic_cas

    # op 7 & 11 (atomicFree/mutexFree) patched directly to .Laso_slab_free above (#665)
    # op 8 (mutexNew) patched directly to .Laso_slab_alloc above (#665)

    # op 9: mutexLock(x1=m) — Drepper 3-state futex mutex (saved at [rbp-80] for channel bl!)
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 80], eax
    mov edi, dword ptr [rbp - 40]; mov rsi, rax; call a64_patch_b26
    mov edi, 0x885FFC29; call a64_word_cbnz_x9    # ldaxr w9, [x1]
    mov r12, rax # cbnz x9, slow
    WORD_PAIR 0x5280002B, 0x880AFC2B  # mov w11, #1 ; stlxr w10, w11, [x1]
    WORD_PAIR 0x35FFFF8A, 0xD65F03C0  # cbnz w10, -16 ; ret
    # slow path:
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xD5033F5F, 0xA9BF7FF3  # clrex ; stp x19, xzr, [sp, #-16]!
    WORD_PAIR 0xAA0103F3, 0x7100093F  # mov x19, x1 ; cmp w9, #2
    call a64_b_eq; mov r13, rax # b.eq fwait
    mov rbx, qword ptr [rip + g_code_len]   # .xchg:
    WORD_PAIR 0x885FFE69, 0x5280004B  # ldaxr w9, [x19] ; mov w11, #2
    WORD_PAIR 0x880AFE6B, 0x35FFFFAA  # stlxr w10, w11, [x19] ; cbnz w10, -12
    call a64_cbz_x9; mov r14, rax     # cbz x9, got_lock
    # .fwait:
    mov edi, r13d; call a64_patch_b19_here
    WORD_PAIR 0xAA1303E0, 0xD2800001  # mov x0, x19 ; mov x1, #0 (FUTEX_WAIT)
    mov edi, 0xD2800042; call a64_emit32  # mov x2, #2
    call a64_emit_futex_sys
    mov edi, ebx; call a64_emit_b_to
    # .got_lock:
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xA8C17FF3, 0xD65F03C0

    # op 10: mutexUnlock(x1=m) (saved at [rbp-84] for channel bl!)
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 84], eax
    mov edi, dword ptr [rbp - 44]; mov rsi, rax; call a64_patch_b26
    WORDS
    .long 0x885FFC29         # ldaxr w9, [x1]
    .long 0x5100052B         # sub w11, w9, #1
    .long 0x880AFC2B         # stlxr w10, w11, [x1]
    .long 0x35FFFFAA         # cbnz w10, -12
    .long 0x7100053F         # cmp w9, #1
    WORDS_END
    call a64_b_eq; mov r12, rax # b.eq fast_ret
    WORD_PAIR 0x889FFC3F, 0xAA0103E0  # stlr wzr, [x1] ; mov x0, x1
    WORD_PAIR 0xD2800021, 0xD2800022  # mov x1, #1 (FUTEX_WAKE) ; mov x2, #1
    call a64_emit_futex_sys
    mov edi, r12d; call a64_patch_b19_here
    call a64_ret

    # op 12: chanNew(x1=cap)
    mov edi, dword ptr [rbp - 52]; call a64_patch_b26_here
    WORD_PAIR 0xA9BF53F3, 0xF100043F  # stp x19, x20, [sp, #-16]! ; cmp x1, #1
    call a64_b_ge; mov r12, rax  # b.ge 1f
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1 (cap)
    # Reject capacities too large to map before multiplying or rounding.
    mov edi, 0xD37CFC29; call a64_emit32    # lsr x9, x1, #60
    mov edi, 9; call a64_emit_cbnz_ph; mov r13, rax
    # mapped = (cap * 8 + 64 + 4095) & -4096
    mov edi, 0xD37DF021; call a64_emit32    # lsl x1, x1, #3 (cap * 8)
    mov edi, 9; mov esi, 64 + 4095; call a64_mov_imm64
    mov edi, 0x8B090021; call a64_emit32    # add x1, x1, x9
    mov edi, 9; mov rsi, -4096; call a64_mov_imm64
    WORD_PAIR 0x8A090021, 0xAA0103F4  # and x1, x1, x9 ; mov x20, x1 (mapped)
    call a64_emit_mmap_anon
    mov edi, 0xF100001F; call a64_word_b_le    # cmp x0, #0
    mov r12, rax
    WORD_PAIR 0xF9000813, 0xF9001814  # str x19, [x0, #16] (cap) ; str x20, [x0, #48] (mapped)
    WORD_PAIR 0xA8C153F3, 0xD65F03C0
    mov edi, r12d; call a64_patch_b19_here
    mov edi, r13d; call a64_patch_b19_here
    WORD_PAIR 0xD2800000, 0xA8C153F3
    call a64_ret

    # op 13: chanSend(x1=ch, x2=val) -> x0=1(sent)|0(closed)
    # Waiter counts in unused header slots: [ch+56]=ne_waiters (u32), [ch+60]=nf_waiters (u32)
    mov edi, dword ptr [rbp - 56]; call a64_patch_b26_here
    WORD_PAIR 0xA9BE53F3, 0xA9017BF5  # stp x19, x20, [sp, #-32]! ; stp x21, x30, [sp, #16]
    WORD_PAIR 0xAA0103F3, 0xAA0203F4  # mov x19, x1 (ch) ; mov x20, x2 (val)
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    mov rbx, qword ptr [rip + g_code_len]   # .cs_locked:
    mov edi, 0xB9400669; call a64_word_cbnz_x9    # ldr w9, [x19, #4] (closed)
    mov r12, rax    # cbnz x9, cs_closed
    WORD_PAIR 0xF9400E69, 0xF9400A6A  # ldr x9, [x19, #24] (len) ; ldr x10, [x19, #16] (cap)
    mov edi, 0xEB0A013F; call a64_word_b_hs  # cmp x9, x10
    mov r13, rax   # b.hs cs_full
    mov edi, 64; call a64_emit_sync_chan_ring_push
    WORDS
    .long 0xB9400A69         # ldr w9, [x19, #8] (ne_seq)
    .long 0x11000529         # add w9, w9, #1
    .long 0xB9000A69         # str w9, [x19, #8]
    .long 0xB9403A75         # ldr w21, [x19, #56] (ne_waiters)
    .long 0xAA1303E1         # mov x1, x19
    WORDS_END
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    call a64_cbz_x21; mov r15, rax          # skip wake syscall when no receiver waits!
    WORD_PAIR 0x91002260, 0xD2800021  # add x0, x19, #8 (&ne_seq) ; mov x1, #1 (FUTEX_WAKE)
    mov edi, 0xD2800022; call a64_emit32  # mov x2, #1
    call a64_emit_futex_sys
    mov edi, r15d; call a64_patch_b19_here
    WORD_PAIR 0xD2800020, 0xA9417BF5  # mov x0, #1
    WORD_PAIR 0xA8C253F3, 0xD65F03C0
    # .cs_full:
    mov edi, r13d; call a64_patch_b19_here
    WORDS
    .long 0xB9400E75         # ldr w21, [x19, #12] (nf_seq)
    .long 0xB9403E69         # ldr w9, [x19, #60] (nf_waiters)
    .long 0x11000529         # add w9, w9, #1
    .long 0xB9003E69         # str w9, [x19, #60]
    .long 0xAA1303E1         # mov x1, x19
    WORDS_END
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    WORD_PAIR 0x91003260, 0xD2800001  # add x0, x19, #12 (&nf_seq) ; mov x1, #0 (FUTEX_WAIT)
    mov edi, 0xAA1503E2; call a64_emit32  # mov x2, x21
    call a64_emit_futex_sys
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    WORDS
    .long 0xB9403E69         # ldr w9, [x19, #60] (nf_waiters--)
    .long 0x51000529         # sub w9, w9, #1
    .long 0xB9003E69         # str w9, [x19, #60]
    WORDS_END
    mov edi, ebx; call a64_emit_b_to
    # .cs_closed:
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    WORD_PAIR 0xD2800000, 0xA9417BF5  # mov x0, #0
    WORD_PAIR 0xA8C253F3, 0xD65F03C0

    # op 14: chanRecv(x1=ch, x2=&out_opt) -> x0=&out_opt
    mov edi, dword ptr [rbp - 60]; call a64_patch_b26_here
    WORDS
    .long 0xA9BD53F3         # stp x19, x20, [sp, #-48]!
    .long 0xA9015BF5         # stp x21, x22, [sp, #16]
    .long 0xF90013FE         # str x30, [sp, #32]
    .long 0xAA0103F3         # mov x19, x1 (ch)
    .long 0xAA0203F4         # mov x20, x2 (&out_opt)
    .long 0xAA1303E1         # mov x1, x19
    WORDS_END
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    mov rbx, qword ptr [rip + g_code_len]   # .cr_locked:
    mov edi, 0xF9400E69; call a64_word_cbz_x9    # ldr x9, [x19, #24] (len)
    mov r12, rax     # cbz x9, cr_empty
    mov edi, 64; call a64_emit_sync_chan_ring_pop
    WORDS
    .long 0xB9400E69         # ldr w9, [x19, #12] (nf_seq)
    .long 0x11000529         # add w9, w9, #1
    .long 0xB9000E69         # str w9, [x19, #12]
    .long 0xB9403E76         # ldr w22, [x19, #60] (nf_waiters)
    .long 0xAA1303E1
    WORDS_END
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    mov edi, 22; call a64_emit_cbz_ph; mov r15, rax # skip wake syscall when no sender waits!
    WORD_PAIR 0x91003260, 0xD2800021  # add x0, x19, #12 (&nf_seq) ; mov x1, #1 (FUTEX_WAKE)
    mov edi, 0xD2800022; call a64_emit32  # mov x2, #1
    call a64_emit_futex_sys
    mov edi, r15d; call a64_patch_b19_here
    WORDS
    .long 0xD2800029         # mov x9, #1
    .long 0xF9000289         # str x9, [x20, #0] (tag=1)
    .long 0xF9000695         # str x21, [x20, #8] (val)
    .long 0xAA1403E0         # mov x0, x20
    .long 0xF94013FE         # ldr x30, [sp, #32]
    .long 0xA9415BF5         # ldp x21, x22, [sp, #16]
    .long 0xA8C353F3         # ldp x19, x20, [sp], #48
    .long 0xD65F03C0
    WORDS_END
    # .cr_empty:
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xB9400669; call a64_word_cbnz_x9    # ldr w9, [x19, #4] (closed)
    mov r14, rax    # cbnz x9, cr_closed
    WORDS
    .long 0xB9400A75         # ldr w21, [x19, #8] (ne_seq)
    .long 0xB9403A69         # ldr w9, [x19, #56] (ne_waiters++)
    .long 0x11000529
    .long 0xB9003A69
    .long 0xAA1303E1
    WORDS_END
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    WORD_PAIR 0x91002260, 0xD2800001  # add x0, x19, #8 (&ne_seq) ; mov x1, #0 (FUTEX_WAIT)
    mov edi, 0xAA1503E2; call a64_emit32  # mov x2, x21
    call a64_emit_futex_sys
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    WORDS
    .long 0xB9403A69         # ldr w9, [x19, #56] (ne_waiters--)
    .long 0x51000529
    .long 0xB9003A69
    WORDS_END
    mov edi, ebx; call a64_emit_b_to
    # .cr_closed:
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    WORDS
    .long 0xF900029F         # str xzr, [x20, #0]
    .long 0xF900069F         # str xzr, [x20, #8]
    .long 0xAA1403E0         # mov x0, x20
    .long 0xF94013FE
    .long 0xA9415BF5
    .long 0xA8C353F3
    .long 0xD65F03C0
    WORDS_END

    # op 15: chanClose(x1=ch)
    mov edi, dword ptr [rbp - 64]; call a64_patch_b26_here
    WORD_PAIR 0xA9BE53F3, 0xA9017BF5  # stp x19, x20, [sp, #-32]! ; stp x21, x30, [sp, #16]
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    WORDS
    .long 0x52800029         # mov w9, #1
    .long 0xB9000669         # str w9, [x19, #4] (closed = 1)
    .long 0xB9400A69         # ldr w9, [x19, #8]
    .long 0x11000529         # add w9, w9, #1
    .long 0xB9000A69         # str w9, [x19, #8]
    .long 0xB9400E69         # ldr w9, [x19, #12]
    .long 0x11000529         # add w9, w9, #1
    .long 0xB9000E69         # str w9, [x19, #12]
    .long 0xB9403A74         # ldr w20, [x19, #56] (ne_waiters)
    .long 0xB9403E75         # ldr w21, [x19, #60] (nf_waiters)
    .long 0xAA1303E1
    WORDS_END
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    mov edi, 20; call a64_emit_cbz_ph; mov r12, rax
    WORD_PAIR 0x91002260, 0xD2800021  # add x0, x19, #8 (&ne_seq) ; mov x1, #1 (FUTEX_WAKE)
    mov edi, 2; mov esi, 0x7FFFFFFF; call a64_mov_imm64
    call a64_emit_futex_sys
    mov edi, r12d; call a64_patch_b19_here
    call a64_cbz_x21; mov r12, rax
    WORD_PAIR 0x91003260, 0xD2800021  # add x0, x19, #12 (&nf_seq)
    mov edi, 2; mov esi, 0x7FFFFFFF; call a64_mov_imm64
    call a64_emit_futex_sys
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xA9417BF5, 0xA8C253F3
    call a64_ret

    # op 16: chanFree(x1=ch)
    mov edi, dword ptr [rbp - 68]; call a64_patch_b26_here
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    WORD_PAIR 0xAA0103E0, 0xF9401821  # mov x0, x1 ; ldr x1, [x1, #48] (mapped)
    mov edi, 215; mov esi, 73; call a64_emit_syscall
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xD2800000, 0xD65F03C0

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_map_hash(): emits key hash (x0=key, x1=is_str) -> x9=hash; clobbers x10..x16
a64_emit_map_hash:
    push rbx; push r12
    mov edi, 1; call a64_emit_cbnz_ph; mov rbx, rax # is_str -> 8-byte SWAR hash
    # Integer SplitMix64
    WORD_PAIR 0xAA0003E9, 0xCA497929  # mov x9, x0 ; eor x9, x9, x9, lsr #30
    mov edi, 10; movabs rsi, 0xBF58476D1CE4E5B9; call a64_mov_imm64
    WORD_PAIR 0x9B0A7D29, 0xCA496D29  # mul x9, x9, x10 ; eor x9, x9, x9, lsr #27
    mov edi, 10; movabs rsi, 0x94D049BB133111EB; call a64_mov_imm64
    WORD_PAIR 0x9B0A7D29, 0xCA497D29  # mul x9, x9, x10 ; eor x9, x9, x9, lsr #31
    call a64_emit_b_ph; mov r12, rax
    mov edi, ebx; call a64_patch_b19_here
    # String page-safe 8-byte SWAR word hash + avalanche mix (#666)
    mov edi, 9;  movabs rsi, 0xCBF29CE484222325; call a64_mov_imm64
    mov edi, 10; movabs rsi, 0xBF58476D1CE4E5B9; call a64_mov_imm64
    WORDS
    .long 0xB200C3ED         # mov x13, #0x0101010101010101
    .long 0xB201C3EE         # mov x14, #0x8080808080808080
    .long 0xAA0003EC         # mov x12, x0
    # .word_loop:
    .long 0x92402D8F         # and x15, x12, #4095
    .long 0xF13FE1FF         # cmp x15, #4088
    .long 0x54000148         # b.hi .page_safe (+40)
    .long 0xF940018B         # ldr x11, [x12]
    .long 0xCB0D016F         # sub x15, x11, x13
    .long 0x8A2B01EF         # bic x15, x15, x11
    .long 0xEA0E01FF         # tst x15, x14
    .long 0x540001E1         # b.ne .tail (+60)
    # .mix_word:
    .long 0xCA0B0129         # eor x9, x9, x11
    .long 0x9B0A7D29         # mul x9, x9, x10
    .long 0x9100218C         # add x12, x12, #8
    .long 0x17FFFFF5         # b .word_loop (-44)
    # .page_safe: pack 8 bytes safely across 4 KiB page boundary for alignment-invariant hash
    .long 0xD280000B         # mov x11, #0
    .long 0xD280000F         # mov x15, #0
    # .ps_loop:
    .long 0x386F6990         # ldrb w16, [x12, x15]
    .long 0x340000F0         # cbz w16, .tail (+28)
    .long 0xD348FD6B         # lsr x11, x11, #8
    .long 0xAA10E16B         # orr x11, x11, x16, lsl #56
    .long 0x910005EF         # add x15, x15, #1
    .long 0xF10021FF         # cmp x15, #8
    .long 0x54FFFF43         # b.lo .ps_loop (-24)
    .long 0x17FFFFF3         # b .mix_word (-52)
    # .tail:
    .long 0x3840158B         # ldrb w11, [x12], #1
    .long 0x3400008B         # cbz w11, .finish (+16)
    .long 0xCA0B0129         # eor x9, x9, x11
    .long 0x9B0A7D29         # mul x9, x9, x10
    .long 0x17FFFFFC         # b .tail (-16)
    # .finish:
    .long 0xCA498529         # eor x9, x9, x9, lsr #33
    .long 0x9B0A7D29         # mul x9, x9, x10
    .long 0xCA498529         # eor x9, x9, x9, lsr #33
    WORDS_END
    mov edi, r12d; call a64_patch_b26_here
    pop r12; pop rbx
    ret

# a64_emit_memcpy_x0_x1_x2(): emits byte copy [x1..x1+x2] -> [x0..x0+x2], advancing x0, x1
# Uses 32-byte NEON ldp/stp q0,q1 loop + 16/8/4/2/1 tail (#667); clobbers only x0..x3, q0..q1.
.global a64_emit_memcpy_x0_x1_x2
a64_emit_memcpy_x0_x1_x2:
    WORDS
    .long 0xF1008042         # subs x2, x2, #32
    .long 0x540000A3         # b.lo .lt32 (+20)
    # .vec32:
    .long 0xACC10420         # ldp q0, q1, [x1], #32
    .long 0xAC810400         # stp q0, q1, [x0], #32
    .long 0xF1008042         # subs x2, x2, #32
    .long 0x54FFFFA2         # b.hs .vec32 (-12)
    # .lt32:
    .long 0xB1008042         # adds x2, x2, #32
    .long 0x36200062         # tbz w2, #4, +12
    .long 0x3CC10420         # ldr q0, [x1], #16
    .long 0x3C810400         # str q0, [x0], #16
    .long 0x36180062         # tbz w2, #3, +12
    .long 0xF8408423         # ldr x3, [x1], #8
    .long 0xF8008403         # str x3, [x0], #8
    .long 0x36100062         # tbz w2, #2, +12
    .long 0xB8404423         # ldr w3, [x1], #4
    .long 0xB8004403         # str w3, [x0], #4
    .long 0x36080062         # tbz w2, #1, +12
    .long 0x78402423         # ldrh w3, [x1], #2
    .long 0x78002403         # strh w3, [x0], #2
    .long 0x36000062         # tbz w2, #0, +12
    .long 0x38401423         # ldrb w3, [x1], #1
    .long 0x38001403         # strb w3, [x0], #1
    .long 0xD2800002         # mov x2, #0
    WORDS_END
    ret

SEC_RODATA
.La64_size_log: .byte 0, 3, 0, 3, 3, 0, 1, 2, 0, 1, 2, 3, 2, 3
.La64_main:     .asciz "main"
.La64_dot:      .asciz "."
.La64_sh:       .asciz "/bin/sh"
.La64_dashc:    .asciz "-c"
.La64_empty_s:  .asciz ""
.La64_no_main:  .asciz "error: no 'main' function found in program\n"
.La64_ext_err:  .asciz "error[E0501]: extern \"C\" calls require '--obj' (x86_64 relocatable .o) for now\n"
.La64_hlp_err:  .asciz "error[E0501]: runtime helper is not supported on this ARM64 target\n"
.La64_s_true:    .ascii "true"
.La64_s_true_nl: .ascii "true\n"
.La64_s_aarch64: .ascii "aarch64"
.La64_s_false:   .ascii "false"
.La64_s_false_nl: .ascii "false\n"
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
.La64_asm_part: .asciz "error[E0501]: inline asm `.byte` values must form whole 4-byte instructions on ARM64\n"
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
.include "compiler/backend/arm64/math_blob.inc"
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
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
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
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; call patch_add_plain
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_VEC_FREE
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; call patch_add_plain
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_VEC_SORT * 8], rax
    WORD_PAIR 0x10FFFFC3, 0x10FFFFC4  # adr x3, -8 (&tramp_vgrow) ; adr x4, -8 (&tramp_vfree)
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
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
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
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x14000000; call a64_emit32    # b HELPER_VEC_PUSH (+4)
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; call patch_add_plain
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_REGEX_OP * 8], rax
    WORD_PAIR 0x10FFFFC4, 0x10FFFFC5  # adr x4, -8 (&tramp_alloc) ; adr x5, -8 (&tramp_vpush) -> falls into regex_blob
    lea rdi, [rip + .La64_regex_blob]
    mov esi, .La64_regex_blob_end - .La64_regex_blob
    call emit_lz_code
    pop r12; pop rbx
    ret

# Symbolic stdlib_ext BSS cache key offsets relative to bss+0x60100 (#688)
.equ A64_SE_STR_OUT0,   0x40
.equ A64_SE_STR_OUT1,   0x50
.equ A64_SE_STR_OUT2,   0x60
.equ A64_SE_STR_OUT3,   0x70
.equ A64_SE_STR_IN0,    0x80
.equ A64_SE_STR_IN1,    0x90
.equ A64_SE_PATH_SLASH, 0xA0
.equ A64_SE_PATH_EXT,   0xB0

.macro a64_emit_clear_se_cache_keys
    .irp offset, A64_SE_STR_OUT0, A64_SE_STR_OUT1, A64_SE_STR_OUT2, A64_SE_STR_OUT3, A64_SE_STR_IN0, A64_SE_STR_IN1, A64_SE_PATH_SLASH, A64_SE_PATH_EXT
    mov edi, 0xF90000DF | (\offset << 7)    # str xzr, [x6, #offset]
    call a64_emit32
    .endr
.endm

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
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STDLIB_EXT * 8], rax
    mov edi, 0x10FFFFE5; call a64_emit32    # adr x5, -4 (&tramp_alloc)
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000006; call a64_emit32    # adrp x6, bss_page
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORD_PAIR 0x914180C6, 0x910400C6  # add x6, x6, #0x60, lsl #12 ; add x6, x6, #0x100 (rand BSS state)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 4f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 41f
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je 42f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je 42f
    mov edi, 0xD2800007; jmp 5f             # mov x7, #0 (Linux)
41: mov edi, 0xD2800047; jmp 5f             # mov x7, #2 (FreeBSD)
42: mov edi, 0xD2800067; jmp 5f             # mov x7, #3 (UEFI / Windows: no POSIX syscalls or auxv svc)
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
    a64_emit_clear_se_cache_keys
10:
    lea rdi, [rip + .La64_stdlib_ext_blob]
    mov esi, .La64_stdlib_ext_blob_end - .La64_stdlib_ext_blob
    lea rdx, [rip + g_stdlib_ops]
    mov ecx, 1
    call ext_link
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
    mov edi, r8d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_PROD_EXT * 8], rax
    mov edi, 0x10FFFFE5; call a64_emit32    # adr x5, -4 (&tramp_alloc)
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000006; call a64_emit32    # adrp x6, bss_page
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    mov edi, 0x9145C0C6; call a64_emit32    # add x6, x6, #0x170, lsl #12 (bss + 0x170000)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 4f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 41f
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je 42f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je 42f
    mov edi, 0xD2800007; jmp 5f             # mov x7, #0 (Linux)
41: mov edi, 0xD2800047; jmp 5f             # mov x7, #2 (FreeBSD)
42: mov edi, 0xD2800067; jmp 5f             # mov x7, #3 (UEFI / Windows: no POSIX syscalls or auxv svc)
4:  mov edi, 0xD2800027                     # mov x7, #1 (macOS)
5:  call a64_emit32
    lea rdi, [rip + .La64_prod_ext_blob]
    mov esi, .La64_prod_ext_blob_end - .La64_prod_ext_blob
    lea rdx, [rip + g_prod_ops]
    mov ecx, 1
    call ext_link
    pop r12; pop rbx
    ret

SEC_RODATA
.La64_s_darwin:  .asciz "darwin"
.La64_s_linux:   .asciz "linux"
.La64_s_windows: .asciz "windows"
.La64_s_freebsd: .asciz "freebsd"
.La64_s_arm64:   .asciz "arm64"
.La64_s_tmp:     .asciz "/tmp"
.La64_s_tmpdir:  .asciz "TMPDIR"
.La64_s_wtmp:    .asciz "TMP"
.La64_s_wtemp:   .asciz "TEMP"
.La64_s_wuprof:  .asciz "USERPROFILE"
.La64_s_wdef:    .asciz "C:\\Windows\\Temp"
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
