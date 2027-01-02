# compiler/backend/x86_64/modules/rt_sync_math.inc — Runtime: Linux/macOS/Win sync & SSE2 math
# --- Shared x86_64 Sync Macros (#728: single dispatch, atomics, and POSIX mutex/channel bodies) ---
# HELPER_SYNC_OP(edi=op, rsi=a1, rdx=a2, rcx=a3) -> rax
# op = BUILTIN_SYNC_* - BUILTIN_SYNC_SPAWN:
#   0:spawn(fn,arg) 1:join(h) 2:atomicNew(v) 3:atomicLoad(a) 4:atomicStore(a,v)
#   5:atomicAdd(a,d) 6:atomicCas(a,exp,des) 7:atomicFree(a) 8:mutexNew()
#   9:mutexLock(m) 10:mutexUnlock(m) 11:mutexFree(m) 12:chanNew(cap)
#   13:chanSend(ch,v) 14:chanRecv(ch,&opt) 15:chanClose(ch) 16:chanFree(ch)
.macro X64_SYNC_DISPATCH pfx, afree_lbl, mfree_lbl
    cmp edi, 0;  je .L\pfx\()_spawn
    cmp edi, 1;  je .L\pfx\()_join
    cmp edi, 2;  je .L\pfx\()_anew
    cmp edi, 3;  je .L\pfx\()_aload
    cmp edi, 4;  je .L\pfx\()_astore
    cmp edi, 5;  je .L\pfx\()_aadd
    cmp edi, 6;  je .L\pfx\()_acas
    cmp edi, 7;  je .L\pfx\()_\afree_lbl
    cmp edi, 8;  je .L\pfx\()_mnew
    cmp edi, 9;  je .L\pfx\()_mlock
    cmp edi, 10; je .L\pfx\()_munlock
    cmp edi, 11; je .L\pfx\()_\mfree_lbl
    cmp edi, 12; je .L\pfx\()_cnew
    cmp edi, 13; je .L\pfx\()_csend
    cmp edi, 14; je .L\pfx\()_crecv
    cmp edi, 15; je .L\pfx\()_cclose
    cmp edi, 16; je .L\pfx\()_cfree
    cmp edi, 17; je .L\pfx\()_aspawn
    xor eax, eax
    ret
.endm

.macro X64_SYNC_ATOMICS pfx
.L\pfx\()_aload:
    mfence
    mov rax, qword ptr [rsi]
    ret
.L\pfx\()_astore:
    mov rax, rdx
    xchg qword ptr [rsi], rax
    ret
.L\pfx\()_aadd:
    mov rax, rdx
    lock xadd qword ptr [rsi], rax
    ret
.L\pfx\()_acas:
    mov rax, rdx
    lock cmpxchg qword ptr [rsi], rcx
    sete al
    movzx eax, al
    ret
.endm

.macro X64_SYNC_COPY_EXTRA base_reg, src_reg
    test \src_reg, \src_reg; jz 91f
    mov qword ptr [\base_reg + 344], 1
    mov rax, qword ptr [\src_reg + 0];  mov qword ptr [\base_reg + 352], rax
    mov rax, qword ptr [\src_reg + 8];  mov qword ptr [\base_reg + 360], rax
    mov rax, qword ptr [\src_reg + 16]; mov qword ptr [\base_reg + 368], rax
    mov rax, qword ptr [\src_reg + 24]; mov qword ptr [\base_reg + 376], rax
    mov rax, qword ptr [\src_reg + 32]; mov qword ptr [\base_reg + 384], rax
    mov rax, qword ptr [\src_reg + 40]; mov qword ptr [\base_reg + 392], rax
91:
.endm

.macro X64_SYNC_LOAD_ARGS base_reg, arg_off
    mov rdi, qword ptr [\base_reg + \arg_off]
    cmp qword ptr [\base_reg + 344], 0; je 92f
    mov rdi, qword ptr [\base_reg + 352]
    mov rsi, qword ptr [\base_reg + 360]
    mov rdx, qword ptr [\base_reg + 368]
    mov rcx, qword ptr [\base_reg + 376]
    mov r8,  qword ptr [\base_reg + 384]
    mov r9,  qword ptr [\base_reg + 392]
92:
.endm

# Shared POSIX atomics, Drepper 3-state mutex, and bounded MPMC channel (#181, #728)
# is_mac=0: Linux (mmap=9, munmap=11, futex=202), is_mac=1: macOS (mmap=0x20000C5, munmap=0x2000049, __ulock),
# is_mac=2: FreeBSD (mmap=477, munmap=73, _umtx_op=454)
.macro X64_SYNC_POSIX_BODY pfx, is_mac
.L\pfx\()_anew:
    push rsi
    xor edi, edi; mov esi, 4096; mov edx, 3
    .if \is_mac == 1
        mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
        mov eax, 0x20000C5; syscall
        pop rdx
        jc .L\pfx\()_ret0
    .elseif \is_mac == 2
        mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
        mov eax, 477; syscall
        pop rdx
        jc .L\pfx\()_ret0
        test rax, rax; jle .L\pfx\()_ret0
    .else
        mov r10d, 0x22; mov r8, -1; xor r9d, r9d
        mov eax, 9; syscall
        pop rdx
        test rax, rax; jle .L\pfx\()_ret0
    .endif
    mov qword ptr [rax], rdx
    ret
X64_SYNC_ATOMICS \pfx
.L\pfx\()_free4k:
    test rsi, rsi; jz .L\pfx\()_ret0
    mov rdi, rsi; mov esi, 4096
    .if \is_mac == 1
        mov eax, 0x2000049; syscall
    .elseif \is_mac == 2
        mov eax, 73; syscall
    .else
        mov eax, 11; syscall
    .endif
    ret

# Futex / __ulock / _umtx_op Mutex (Drepper 3-state: 0=free, 1=locked, 2=contended)
.L\pfx\()_mnew:
    xor edi, edi; mov esi, 4096; mov edx, 3
    .if \is_mac == 1
        mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
        mov eax, 0x20000C5; syscall
        jc .L\pfx\()_ret0
    .elseif \is_mac == 2
        mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
        mov eax, 477; syscall
        jc .L\pfx\()_ret0
        test rax, rax; jle .L\pfx\()_ret0
    .else
        mov r10d, 0x22; mov r8, -1; xor r9d, r9d
        mov eax, 9; syscall
        test rax, rax; jle .L\pfx\()_ret0
    .endif
    ret
.L\pfx\()_mlock:
    xor eax, eax
    mov ecx, 1
    lock cmpxchg dword ptr [rsi], ecx
    je .L\pfx\()_ret0
    push rbx
    mov rbx, rsi
    cmp eax, 2; je 2f
1:  mov eax, 2
    xchg dword ptr [rbx], eax
    test eax, eax; jz 3f
2:  .if \is_mac == 1
        mov edi, 0x01000001; mov rsi, rbx; mov edx, 2; xor r10d, r10d
        mov eax, 0x2000203; syscall         # Darwin __ulock_wait(m, 2)
    .elseif \is_mac == 2
        mov rdi, rbx; mov esi, 15; mov edx, 2; xor r10d, r10d; xor r8d, r8d
        mov eax, 454; syscall               # UMTX_OP_WAIT_UINT_PRIVATE(m, 2)
    .else
        mov rdi, rbx; xor esi, esi; mov edx, 2; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
        mov eax, 202; syscall               # FUTEX_WAIT(m, 2)
    .endif
    jmp 1b
3:  pop rbx
    ret
.L\pfx\()_munlock:
    mov eax, -1
    lock xadd dword ptr [rsi], eax
    cmp eax, 1; je .L\pfx\()_ret0
    mov dword ptr [rsi], 0
    .if \is_mac == 1
        mov edi, 0x01000001; xor edx, edx
        mov eax, 0x2000204; syscall         # Darwin __ulock_wake(m, 1)
    .elseif \is_mac == 2
        mov rdi, rsi; mov esi, 16; mov edx, 1; xor r10d, r10d; xor r8d, r8d
        mov eax, 454; syscall               # UMTX_OP_WAKE_PRIVATE(m, 1)
    .else
        mov rdi, rsi; mov esi, 1; mov edx, 1; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
        mov eax, 202; syscall               # FUTEX_WAKE(m, 1)
    .endif
    ret

# Bounded MPMC Channel:
# [0]=u32 lock, [4]=u32 closed, [8]=u32 ne_seq, [12]=u32 nf_seq,
# [16]=cap, [24]=len, [32]=head, [40]=tail, [48]=mapped,
# [56]=u32 ne_waiters, [60]=u32 nf_waiters (#181), [64..]=i64 ring[cap]
.L\pfx\()_cnew:
    cmp rsi, 1; jge 1f
    mov esi, 1
1:  mov rax, rsi
    shr rax, 60                             # cap * 8 plus rounding must fit a mapping
    jnz .L\pfx\()_ret0
    push rsi
    lea rsi, [rsi * 8 + 64 + 4095]
    and rsi, -4096
    push rsi                                # mapped
    xor edi, edi; mov edx, 3
    .if \is_mac == 1
        mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
        mov eax, 0x20000C5; syscall
        pop rdx                             # mapped
        pop rcx                             # cap
        jc .L\pfx\()_ret0
    .elseif \is_mac == 2
        mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
        mov eax, 477; syscall
        pop rdx                             # mapped
        pop rcx                             # cap
        jc .L\pfx\()_ret0
        test rax, rax; jle .L\pfx\()_ret0
    .else
        mov r10d, 0x22; mov r8, -1; xor r9d, r9d
        mov eax, 9; syscall
        pop rdx                             # mapped
        pop rcx                             # cap
        test rax, rax; jle .L\pfx\()_ret0
    .endif
    mov qword ptr [rax + 16], rcx
    mov qword ptr [rax + 48], rdx
    ret

.L\pfx\()_csend:
    # rsi=ch, rdx=val -> rax=1(sent)|0(closed)
    push rbx; push r12
    mov rbx, rsi; mov r12, rdx
    mov rsi, rbx; call .L\pfx\()_mlock
1:  cmp dword ptr [rbx + 4], 0; jne 4f      # closed -> return 0
    mov rax, qword ptr [rbx + 24]           # len
    cmp rax, qword ptr [rbx + 16]; jae 3f   # full -> wait
    mov rcx, qword ptr [rbx + 40]           # tail
    mov qword ptr [rbx + 64 + rcx * 8], r12
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 40], rcx
    inc qword ptr [rbx + 24]                # len++
    inc dword ptr [rbx + 8]                 # ne_seq++
    mov r12d, dword ptr [rbx + 56]          # ne_waiters (#181)
    mov rsi, rbx; call .L\pfx\()_munlock
    test r12d, r12d; jz 5f
    .if \is_mac == 1
        mov edi, 0x01000001; lea rsi, [rbx + 8]; xor edx, edx
        mov eax, 0x2000204; syscall
    .elseif \is_mac == 2
        lea rdi, [rbx + 8]; mov esi, 16; mov edx, 1; xor r10d, r10d; xor r8d, r8d
        mov eax, 454; syscall               # wake 1 receiver
    .else
        lea rdi, [rbx + 8]; mov esi, 1; mov edx, 1; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
        mov eax, 202; syscall               # wake 1 receiver
    .endif
5:  mov eax, 1
    pop r12; pop rbx; ret
3:  mov eax, dword ptr [rbx + 12]           # snapshot nf_seq under lock
    inc dword ptr [rbx + 60]                # nf_waiters++ (#181)
    push rax
    mov rsi, rbx; call .L\pfx\()_munlock
    pop rdx                                 # expected nf_seq
    .if \is_mac == 1
        mov edi, 0x01000001; lea rsi, [rbx + 12]; xor r10d, r10d
        mov eax, 0x2000203; syscall
    .elseif \is_mac == 2
        lea rdi, [rbx + 12]; mov esi, 15; xor r10d, r10d; xor r8d, r8d
        mov eax, 454; syscall               # UMTX_OP_WAIT_UINT_PRIVATE(&nf_seq, seq)
    .else
        lea rdi, [rbx + 12]; xor esi, esi; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
        mov eax, 202; syscall               # FUTEX_WAIT(&nf_seq, seq)
    .endif
    mov rsi, rbx; call .L\pfx\()_mlock
    dec dword ptr [rbx + 60]                # nf_waiters--
    jmp 1b
4:  mov rsi, rbx; call .L\pfx\()_munlock
    xor eax, eax
    pop r12; pop rbx; ret

.L\pfx\()_crecv:
    # rsi=ch, rdx=&out_opt -> rax=&out_opt ({tag:u64, val:i64})
    push rbx; push r12; push r13; push r14
    mov rbx, rsi; mov r12, rdx
    mov rsi, rbx; call .L\pfx\()_mlock
1:  cmp qword ptr [rbx + 24], 0; jz 3f      # empty
    mov rcx, qword ptr [rbx + 32]           # head
    mov r13, qword ptr [rbx + 64 + rcx * 8] # val
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 32], rcx
    dec qword ptr [rbx + 24]                # len--
    inc dword ptr [rbx + 12]                # nf_seq++
    mov r14d, dword ptr [rbx + 60]          # nf_waiters (#181)
    mov rsi, rbx; call .L\pfx\()_munlock
    test r14d, r14d; jz 5f
    .if \is_mac == 1
        mov edi, 0x01000001; lea rsi, [rbx + 12]; xor edx, edx
        mov eax, 0x2000204; syscall
    .elseif \is_mac == 2
        lea rdi, [rbx + 12]; mov esi, 16; mov edx, 1; xor r10d, r10d; xor r8d, r8d
        mov eax, 454; syscall               # wake 1 sender
    .else
        lea rdi, [rbx + 12]; mov esi, 1; mov edx, 1; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
        mov eax, 202; syscall               # wake 1 sender
    .endif
5:  mov qword ptr [r12 + 0], 1
    mov qword ptr [r12 + 8], r13
    mov rax, r12
    pop r14; pop r13; pop r12; pop rbx; ret
3:  cmp dword ptr [rbx + 4], 0; jne 4f      # empty & closed -> null
    mov r13d, dword ptr [rbx + 8]           # snapshot ne_seq under lock
    inc dword ptr [rbx + 56]                # ne_waiters++ (#181)
    mov rsi, rbx; call .L\pfx\()_munlock
    .if \is_mac == 1
        mov edi, 0x01000001; lea rsi, [rbx + 8]; mov edx, r13d; xor r10d, r10d
        mov eax, 0x2000203; syscall
    .elseif \is_mac == 2
        lea rdi, [rbx + 8]; mov esi, 15; mov edx, r13d; xor r10d, r10d; xor r8d, r8d
        mov eax, 454; syscall               # UMTX_OP_WAIT_UINT_PRIVATE(&ne_seq, seq)
    .else
        lea rdi, [rbx + 8]; xor esi, esi; mov edx, r13d; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
        mov eax, 202; syscall               # FUTEX_WAIT(&ne_seq, seq)
    .endif
    mov rsi, rbx; call .L\pfx\()_mlock
    dec dword ptr [rbx + 56]                # ne_waiters--
    jmp 1b
4:  mov rsi, rbx; call .L\pfx\()_munlock
    mov qword ptr [r12 + 0], 0
    mov qword ptr [r12 + 8], 0
    mov rax, r12
    pop r14; pop r13; pop r12; pop rbx; ret

.L\pfx\()_cclose:
    push rbx; push r12; push r13
    mov rbx, rsi
    mov rsi, rbx; call .L\pfx\()_mlock
    mov dword ptr [rbx + 4], 1
    inc dword ptr [rbx + 8]
    inc dword ptr [rbx + 12]
    mov r12d, dword ptr [rbx + 56]
    mov r13d, dword ptr [rbx + 60]
    mov rsi, rbx; call .L\pfx\()_munlock
    test r12d, r12d; jz 1f
    .if \is_mac == 1
        mov edi, 0x01000101; lea rsi, [rbx + 8]; xor edx, edx
        mov eax, 0x2000204; syscall
    .elseif \is_mac == 2
        lea rdi, [rbx + 8]; mov esi, 16; mov edx, 0x7FFFFFFF; xor r10d, r10d; xor r8d, r8d
        mov eax, 454; syscall
    .else
        lea rdi, [rbx + 8]; mov esi, 1; mov edx, 0x7FFFFFFF; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
        mov eax, 202; syscall
    .endif
1:  test r13d, r13d; jz 2f
    .if \is_mac == 1
        mov edi, 0x01000101; lea rsi, [rbx + 12]; xor edx, edx
        mov eax, 0x2000204; syscall
    .elseif \is_mac == 2
        lea rdi, [rbx + 12]; mov esi, 16; mov edx, 0x7FFFFFFF; xor r10d, r10d; xor r8d, r8d
        mov eax, 454; syscall
    .else
        lea rdi, [rbx + 12]; mov esi, 1; mov edx, 0x7FFFFFFF; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
        mov eax, 202; syscall
    .endif
2:  pop r13; pop r12; pop rbx
    ret

.L\pfx\()_cfree:
    test rsi, rsi; jz .L\pfx\()_ret0
    mov rdi, rsi; mov rsi, qword ptr [rsi + 48]
    .if \is_mac == 1
        mov eax, 0x2000049; syscall
    .elseif \is_mac == 2
        mov eax, 73; syscall
    .else
        mov eax, 11; syscall
    .endif
    ret
.L\pfx\()_ret0:
    xor eax, eax
    ret
.endm

# --- Linux x86_64 Zero-Libc Concurrency Helper ("sync": Threads, Atomics, Futex Mutex, Bounded MPMC Channel) ---
.Lrt_sync_op_start:
    X64_SYNC_DISPATCH so, free4k, free4k

# Thread spawn(rsi=fn_ptr, rdx=arg, rcx=extra_args_ptr_or_0) -> rax=handle (1 MiB mmap TCB + stack)
# op=0 (sync.spawn) returns 0 on mmap/clone failure; op=17 (async call) falls back to synchronous completion (#248).
.Lso_aspawn:
    push 1                                  # async call: synchronous fallback allowed (#248)
    jmp .Lso_spawn_common
.Lso_spawn:
    push 0                                  # sync.spawn: return 0 on allocation/clone failure
.Lso_spawn_common:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rsi                            # fn_ptr
    mov r13, rdx                            # arg
    mov r14, rcx                            # extra_args_ptr or 0
    xor edi, edi
    mov esi, 0x100000                       # 1 MiB stack + TCB
    mov edx, 3                              # PROT_RW
    mov r10d, 0x22                          # MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1; xor r9d, r9d
    mov eax, 9; syscall                     # SYS_mmap
    test rax, rax; jle .Lso_sp_mmap_fb
    mov rbx, rax                            # TCB base
    mov dword ptr [rbx + 0], 1              # cleartid = 1 (kernel clears to 0 + futex_wake on exit)
    mov qword ptr [rbx + 8], r12            # fn_ptr
    mov qword ptr [rbx + 16], r13           # arg
    mov qword ptr [rbx + 24], 0             # ret_val
    mov qword ptr [rbx + 32], 0x100000      # map_size (for munmap in join)
    X64_SYNC_COPY_EXTRA rbx, r14
    lea rsi, [rbx + 0x100000 - 16]          # 16B-aligned child stack
    mov qword ptr [rsi], rbx                # pass TCB base on child stack
    xor edx, edx                            # ptid = NULL
    mov r10, rbx                            # ctid = &tcb.cleartid
    mov edi, CLONE_PAR_FLAGS                # VM|FS|FILES|SIGHAND|THREAD|CHILD_CLEARTID
.Lso_tls:                                   # the flags must come right before
    xor r8d, r8d                            # tls = 0, or .Lrt_tls_rbx
    .byte 0x0F, 0x1F, 0x80, 0, 0, 0, 0
    mov eax, 56; syscall                    # SYS_clone
    test rax, rax
    jz .Lso_child
    js .Lso_sp_clone_fail
    mov rax, rbx                            # parent returns handle
    pop r14; pop r13; pop r12; pop rbx; add rsp, 8; ret
.Lso_child:
    mov r12, qword ptr [rsp]
    add rsp, 16                             # rsp % 16 == 0 before call!
    X64_SYNC_LOAD_ARGS r12, 16
    call qword ptr [r12 + 8]
    mov qword ptr [r12 + 24], rax
    mfence
    xor edi, edi
    mov eax, 60; syscall                    # SYS_exit (thread only!)
.Lso_sp_clone_fail:
    cmp qword ptr [rsp + 32], 0
    jne .Lso_sp_sync                        # async call -> execute synchronously (#248)
    mov rdi, rbx; mov esi, 0x100000; mov eax, 11; syscall # SYS_munmap
    jmp .Lso_sp_fail
.Lso_sp_mmap_fb:
    cmp qword ptr [rsp + 32], 0
    je .Lso_sp_fail                         # sync.spawn -> return 0 on allocation failure
    # 1 MiB stack mmap failed for async call -> allocate 4 KiB TCB and execute synchronously (#248)
    xor edi, edi
    mov esi, 4096
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1; xor r9d, r9d
    mov eax, 9; syscall
    test rax, rax; jle .Lso_sp_fail
    mov rbx, rax
    mov qword ptr [rbx + 8], r12
    mov qword ptr [rbx + 16], r13
    mov qword ptr [rbx + 32], 4096
    X64_SYNC_COPY_EXTRA rbx, r14
.Lso_sp_sync:
    # 5 pushes (40B) + ret addr (8B) = 48B -> rsp % 16 == 0 before call!
    X64_SYNC_LOAD_ARGS rbx, 16
    call qword ptr [rbx + 8]
    mov qword ptr [rbx + 24], rax           # ret_val
    mov dword ptr [rbx + 0], 0              # cleartid = 0 (completed; join skips futex)
    mov rax, rbx
    pop r14; pop r13; pop r12; pop rbx; add rsp, 8; ret
.Lso_sp_fail:
    xor eax, eax
    pop r14; pop r13; pop r12; pop rbx; add rsp, 8; ret

# Thread join(rsi=handle) -> rax=ret_val
.Lso_join:
    test rsi, rsi; jz .Lso_ret0
    push rbx
    mov rbx, rsi
1:  mov edx, dword ptr [rbx]
    test edx, edx; jz 2f
    mov rdi, rbx; xor esi, esi              # FUTEX_WAIT = 0
    xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 202; syscall                   # SYS_futex
    jmp 1b
2:  push qword ptr [rbx + 24]
    mov rdi, rbx; mov rsi, qword ptr [rbx + 32]; mov eax, 11; syscall # SYS_munmap
    pop rax
    pop rbx
    ret

    X64_SYNC_POSIX_BODY so, 0
.Lrt_sync_op_end:

# --- macOS x86_64 Concurrency Helper ("sync": pthread_create/join via dyld bind, __ulock_wait/wake, Atomics, Mutex, MPMC Channel) ---
.Lrt_sync_mac_start:
    X64_SYNC_DISPATCH ms, free4k, free4k

# spawn(rsi=fn_ptr, rdx=arg, rcx=extra_args_ptr_or_0) -> rax=tcb handle (TCB[0]=fn, [8]=arg, [16]=ret, [24]=pthread_t)
# On pthread_create failure, executes synchronously with pthread_t=0 (#248).
.Lms_aspawn:
.Lms_spawn:
    push rbx; push r12; push r13; push r14
    sub rsp, 8                              # SysV 16-byte stack alignment before calls
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    xor edi, edi; mov esi, 4096; mov edx, 3; mov r10d, 0x1002
    mov r8, -1; xor r9d, r9d
    mov eax, 0x20000C5; syscall             # Darwin SYS_mmap
    jc .Lms_sp_fail
    mov rbx, rax
    mov qword ptr [rbx + 0], r12
    mov qword ptr [rbx + 8], r13
    mov qword ptr [rbx + 16], 0
    mov qword ptr [rbx + 24], 0
    X64_SYNC_COPY_EXTRA rbx, r14
    lea rdi, [rbx + 24]                     # &tcb.pthread_t
    xor esi, esi                            # attr = NULL
    lea rdx, [rip + .Lms_tramp]             # start_routine
    mov rcx, rbx                            # arg = tcb
    .byte 0xFF, 0x15; .long 0               # call qword ptr [rip + _pthread_create_slot]
.Lms_pcreate_end:
    test eax, eax; jnz .Lms_sp_sync         # pthread_create failed -> execute synchronously (#248)
    mov rax, rbx
    add rsp, 8
    pop r14; pop r13; pop r12; pop rbx; ret
.Lms_tramp:
    push rbx
    mov rbx, rdi
    X64_SYNC_LOAD_ARGS rbx, 8
    call qword ptr [rbx + 0]
    mov qword ptr [rbx + 16], rax
    pop rbx
    ret
.Lms_sp_sync:
    mov qword ptr [rbx + 24], 0             # pthread_t = 0 (join skips pthread_join)
    X64_SYNC_LOAD_ARGS rbx, 8
    call qword ptr [rbx + 0]
    mov qword ptr [rbx + 16], rax
    mov rax, rbx
    add rsp, 8
    pop r14; pop r13; pop r12; pop rbx; ret
.Lms_sp_fail:
    xor eax, eax
    add rsp, 8
    pop r14; pop r13; pop r12; pop rbx; ret

# join(rsi=tcb) -> rax=ret_val
.Lms_join:
    test rsi, rsi; jz .Lms_ret0
    push rbx
    sub rsp, 16
    mov rbx, rsi
    mov rdi, qword ptr [rbx + 24]           # pthread_t (0 if executed synchronously, #248)
    test rdi, rdi; jz 1f
    mov rsi, rsp                            # &retval
    .byte 0xFF, 0x15; .long 0               # call qword ptr [rip + _pthread_join_slot]
.Lms_pjoin_end:
1:  mov rax, qword ptr [rbx + 16]
    mov qword ptr [rsp], rax
    mov rdi, rbx; mov esi, 4096; mov eax, 0x2000049; syscall # Darwin SYS_munmap
    mov rax, qword ptr [rsp]
    add rsp, 16
    pop rbx
    ret

    X64_SYNC_POSIX_BODY ms, 1
.Lrt_sync_mac_end:

# --- Windows x86_64 Concurrency Helper ("sync": CreateThread, CreateEventA, Atomics, Mutex, Bounded MPMC Channel) ---
# Internal ABI: edi=op, rsi=a1, rdx=a2, rcx=a3 -> rax. Win32 IAT calls use MS x64 (rcx,rdx,r8,r9 + 32B shadow).
.Lrt_sync_win_start:
    X64_SYNC_DISPATCH ws, afree, mfree

# spawn(rsi=fn_ptr, rdx=arg, rcx=extra_args_ptr_or_0) -> rax=tcb ([0]=fn, [8]=arg, [16]=ret, [24]=hThread)
# On CreateThread failure, executes synchronously with hThread=0 (#248).
.Lws_aspawn:
.Lws_spawn:
    push rbx; push r12; push r13; push r14
    sub rsp, 56                             # 32B shadow + 16B stack args + 8B align (rsp % 16 == 0)
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    xor ecx, ecx; mov edx, 4096; mov r8d, 0x3000; mov r9d, 4
    .byte 0xFF, 0x15; .long 0               # VirtualAlloc
.Lws_p_va1:
    test rax, rax; jz .Lws_sp_fail
    mov rbx, rax
    mov qword ptr [rbx + 0], r12
    mov qword ptr [rbx + 8], r13
    mov qword ptr [rbx + 16], 0
    mov qword ptr [rbx + 24], 0
    X64_SYNC_COPY_EXTRA rbx, r14
    xor ecx, ecx                            # lpThreadAttributes
    xor edx, edx                            # dwStackSize (default)
    lea r8, [rip + .Lws_tramp]              # lpStartAddress
    mov r9, rbx                             # lpParameter
    mov qword ptr [rsp + 32], 0             # dwCreationFlags
    mov qword ptr [rsp + 40], 0             # lpThreadId
    .byte 0xFF, 0x15; .long 0               # CreateThread
.Lws_p_ct:
    test rax, rax; jz .Lws_sp_sync          # CreateThread failed -> execute synchronously (#248)
    mov qword ptr [rbx + 24], rax
    mov rax, rbx
    add rsp, 56; pop r14; pop r13; pop r12; pop rbx; ret
.Lws_tramp:
    push rbx; push rdi; push rsi            # MS x64 callee-saved + 16B align (3 pushes = 24B -> rsp % 16 == 0)
    sub rsp, 160                            # save MS x64 nonvolatile xmm6..xmm15 (10*16B, keeps rsp % 16 == 0)
    movups xmmword ptr [rsp + 0], xmm6
    movups xmmword ptr [rsp + 16], xmm7
    movups xmmword ptr [rsp + 32], xmm8
    movups xmmword ptr [rsp + 48], xmm9
    movups xmmword ptr [rsp + 64], xmm10
    movups xmmword ptr [rsp + 80], xmm11
    movups xmmword ptr [rsp + 96], xmm12
    movups xmmword ptr [rsp + 112], xmm13
    movups xmmword ptr [rsp + 128], xmm14
    movups xmmword ptr [rsp + 144], xmm15
    mov rbx, rcx                            # MS x64 arg1 = tcb
    X64_SYNC_LOAD_ARGS rbx, 8
    call qword ptr [rbx + 0]
    mov qword ptr [rbx + 16], rax
    movups xmm6, xmmword ptr [rsp + 0]
    movups xmm7, xmmword ptr [rsp + 16]
    movups xmm8, xmmword ptr [rsp + 32]
    movups xmm9, xmmword ptr [rsp + 48]
    movups xmm10, xmmword ptr [rsp + 64]
    movups xmm11, xmmword ptr [rsp + 80]
    movups xmm12, xmmword ptr [rsp + 96]
    movups xmm13, xmmword ptr [rsp + 112]
    movups xmm14, xmmword ptr [rsp + 128]
    movups xmm15, xmmword ptr [rsp + 144]
    add rsp, 160
    pop rsi; pop rdi; pop rbx
    ret
.Lws_sp_sync:
    mov qword ptr [rbx + 24], 0             # hThread = 0 (join skips WaitForSingleObject/CloseHandle)
    X64_SYNC_LOAD_ARGS rbx, 8
    call qword ptr [rbx + 0]
    mov qword ptr [rbx + 16], rax
    mov rax, rbx
    add rsp, 56; pop r14; pop r13; pop r12; pop rbx; ret
.Lws_sp_free:                               # retained for driver_runtime_emit.inc .Lws_p_vf1 IAT patch
    mov rcx, rbx; xor edx, edx; mov r8d, 0x8000
    .byte 0xFF, 0x15; .long 0               # VirtualFree
.Lws_p_vf1:
.Lws_sp_fail:
    xor eax, eax
    add rsp, 56; pop r14; pop r13; pop r12; pop rbx; ret

# join(rsi=tcb) -> rax=ret_val
.Lws_join:
    test rsi, rsi; jz .Lws_ret0
    push rbx; sub rsp, 32
    mov rbx, rsi
    mov rcx, qword ptr [rbx + 24]
    test rcx, rcx; jz 1f                    # hThread == 0: executed synchronously (#248)
    mov edx, 0xFFFFFFFF
    .byte 0xFF, 0x15; .long 0               # WaitForSingleObject
.Lws_p_wf1:
    mov rcx, qword ptr [rbx + 24]
    .byte 0xFF, 0x15; .long 0               # CloseHandle
.Lws_p_ch1:
1:  push qword ptr [rbx + 16]
    sub rsp, 40                             # keep 16B aligned + 32B shadow
    mov rcx, rbx; xor edx, edx; mov r8d, 0x8000
    .byte 0xFF, 0x15; .long 0               # VirtualFree
.Lws_p_vf2:
    add rsp, 40
    pop rax
    add rsp, 32; pop rbx; ret

# Atomics
.Lws_anew:
    push rbx; sub rsp, 32
    mov rbx, rsi
    xor ecx, ecx; mov edx, 4096; mov r8d, 0x3000; mov r9d, 4
    .byte 0xFF, 0x15; .long 0               # VirtualAlloc
.Lws_p_va2:
    test rax, rax; jz 1f
    mov qword ptr [rax], rbx
1:  add rsp, 32; pop rbx; ret
    X64_SYNC_ATOMICS ws
.Lws_afree:
    test rsi, rsi; jz .Lws_ret0
    sub rsp, 40
    mov rcx, rsi; xor edx, edx; mov r8d, 0x8000
    .byte 0xFF, 0x15; .long 0               # VirtualFree
.Lws_p_vf3:
    add rsp, 40; xor eax, eax; ret

# Mutex: [0]=u32 state (0/1/2), [8]=hEvent (auto-reset) (#623)
.Lws_mnew:
    push rbx; sub rsp, 32
    xor ecx, ecx; mov edx, 4096; mov r8d, 0x3000; mov r9d, 4
    .byte 0xFF, 0x15; .long 0               # VirtualAlloc
.Lws_p_va3:
    test rax, rax; jz 1f
    mov rbx, rax
    xor ecx, ecx; xor edx, edx; xor r8d, r8d; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0               # CreateEventA(NULL, 0, 0, NULL)
.Lws_p_ce1:
    test rax, rax; jz .Lws_mnew_fail
    mov qword ptr [rbx + 8], rax
    mov rax, rbx
1:  add rsp, 32; pop rbx; ret
.Lws_mnew_fail:
    mov rsi, rbx
    add rsp, 32; pop rbx
    jmp .Lws_mfree
.Lws_mlock:
    xor eax, eax
    mov ecx, 1
    lock cmpxchg dword ptr [rsi], ecx
    je .Lws_ret0
    push rbx; sub rsp, 32
    mov rbx, rsi
1:  mov eax, 2
    xchg dword ptr [rbx], eax
    test eax, eax; jz 2f
    mov rcx, qword ptr [rbx + 8]; mov edx, 0xFFFFFFFF
    .byte 0xFF, 0x15; .long 0               # WaitForSingleObject
.Lws_p_wf2:
    jmp 1b
2:  add rsp, 32; pop rbx; ret
.Lws_munlock:
    mov eax, -1
    lock xadd dword ptr [rsi], eax
    cmp eax, 1; je .Lws_ret0
    mov dword ptr [rsi], 0
    sub rsp, 40
    mov rcx, qword ptr [rsi + 8]
    .byte 0xFF, 0x15; .long 0               # SetEvent
.Lws_p_se1:
    add rsp, 40; xor eax, eax; ret
.Lws_mfree:
    test rsi, rsi; jz .Lws_ret0
    push rbx; sub rsp, 32
    mov rbx, rsi
    mov rcx, qword ptr [rbx + 8]
    test rcx, rcx; jz 1f
    .byte 0xFF, 0x15; .long 0               # CloseHandle
.Lws_p_ch2:
1:  mov rcx, rbx; xor edx, edx; mov r8d, 0x8000
    .byte 0xFF, 0x15; .long 0               # VirtualFree
.Lws_p_vf4:
    add rsp, 32; pop rbx; xor eax, eax; ret

# Bounded MPMC Channel (#181, #623):
# [0]=u32 lock, [4]=u32 closed, [8]=hMutexEvt(auto), [16]=cap, [24]=len, [32]=head, [40]=tail,
# [48]=hNotEmpty(manual,0), [56]=hNotFull(manual,1), [64]=u32 ne_waiters, [68]=u32 nf_waiters, [72..]=i64 ring[cap]
.Lws_cnew:
    push rbx; push r12; sub rsp, 40
    cmp rsi, 1; jge 1f
    mov esi, 1
1:  mov rax, rsi
    shr rax, 60
    jnz .Lws_cnew_ovf
    mov r12, rsi                            # cap
    lea rdx, [rsi * 8 + 72 + 4095]
    and rdx, -4096
    xor ecx, ecx; mov r8d, 0x3000; mov r9d, 4
    .byte 0xFF, 0x15; .long 0               # VirtualAlloc
.Lws_p_va4:
    test rax, rax; jz 2f
    mov rbx, rax
    mov qword ptr [rbx + 16], r12
    xor ecx, ecx; xor edx, edx; xor r8d, r8d; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0               # CreateEventA (mutex, auto, 0)
.Lws_p_ce2:
    test rax, rax; jz .Lws_cnew_fail
    mov qword ptr [rbx + 8], rax
    xor ecx, ecx; mov edx, 1; xor r8d, r8d; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0               # CreateEventA (notEmpty, manual, 0)
.Lws_p_ce3:
    test rax, rax; jz .Lws_cnew_fail
    mov qword ptr [rbx + 48], rax
    xor ecx, ecx; mov edx, 1; mov r8d, 1; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0               # CreateEventA (notFull, manual, 1)
.Lws_p_ce4:
    test rax, rax; jz .Lws_cnew_fail
    mov qword ptr [rbx + 56], rax
    mov rax, rbx
2:  add rsp, 40; pop r12; pop rbx; ret
.Lws_cnew_ovf:
    xor eax, eax
    add rsp, 40; pop r12; pop rbx; ret
.Lws_cnew_fail:
    mov rsi, rbx
    add rsp, 40; pop r12; pop rbx
    jmp .Lws_cfree

.Lws_csend:
    push rbx; push r12; sub rsp, 40
    mov rbx, rsi; mov r12, rdx
    mov rsi, rbx; call .Lws_mlock
1:  cmp dword ptr [rbx + 4], 0; jne 4f
    mov rax, qword ptr [rbx + 24]
    cmp rax, qword ptr [rbx + 16]; jae 3f
    mov rcx, qword ptr [rbx + 40]
    mov qword ptr [rbx + 72 + rcx * 8], r12
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 40], rcx
    inc qword ptr [rbx + 24]
    cmp dword ptr [rbx + 64], 0; je 5f
    mov rcx, qword ptr [rbx + 48]
    .byte 0xFF, 0x15; .long 0               # SetEvent(notEmpty) only when a receiver waits
.Lws_p_se2:
5:  mov rsi, rbx; call .Lws_munlock
    mov eax, 1
    add rsp, 40; pop r12; pop rbx; ret
3:  inc dword ptr [rbx + 68]                # nf_waiters++
    mov rcx, qword ptr [rbx + 56]
    .byte 0xFF, 0x15; .long 0               # ResetEvent(notFull) under lock
.Lws_p_re1:
    mov rsi, rbx; call .Lws_munlock
    mov rcx, qword ptr [rbx + 56]; mov edx, 0xFFFFFFFF
    .byte 0xFF, 0x15; .long 0               # WaitForSingleObject(notFull)
.Lws_p_wf3:
    mov rsi, rbx; call .Lws_mlock
    dec dword ptr [rbx + 68]                # nf_waiters--
    jmp 1b
4:  mov rsi, rbx; call .Lws_munlock
    xor eax, eax
    add rsp, 40; pop r12; pop rbx; ret

.Lws_crecv:
    push rbx; push r12; push r13; sub rsp, 32
    mov rbx, rsi; mov r12, rdx
    mov rsi, rbx; call .Lws_mlock
1:  cmp qword ptr [rbx + 24], 0; jz 3f
    mov rcx, qword ptr [rbx + 32]
    mov r13, qword ptr [rbx + 72 + rcx * 8]
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 32], rcx
    dec qword ptr [rbx + 24]
    cmp dword ptr [rbx + 68], 0; je 5f
    mov rcx, qword ptr [rbx + 56]
    .byte 0xFF, 0x15; .long 0               # SetEvent(notFull) only when a sender waits
.Lws_p_se3:
5:  mov rsi, rbx; call .Lws_munlock
    mov qword ptr [r12 + 0], 1
    mov qword ptr [r12 + 8], r13
    mov rax, r12
    add rsp, 32; pop r13; pop r12; pop rbx; ret
3:  cmp dword ptr [rbx + 4], 0; jne 4f
    inc dword ptr [rbx + 64]                # ne_waiters++
    mov rcx, qword ptr [rbx + 48]
    .byte 0xFF, 0x15; .long 0               # ResetEvent(notEmpty) under lock
.Lws_p_re2:
    mov rsi, rbx; call .Lws_munlock
    mov rcx, qword ptr [rbx + 48]; mov edx, 0xFFFFFFFF
    .byte 0xFF, 0x15; .long 0               # WaitForSingleObject(notEmpty)
.Lws_p_wf4:
    mov rsi, rbx; call .Lws_mlock
    dec dword ptr [rbx + 64]                # ne_waiters--
    jmp 1b
4:  mov rsi, rbx; call .Lws_munlock
    mov qword ptr [r12 + 0], 0
    mov qword ptr [r12 + 8], 0
    mov rax, r12
    add rsp, 32; pop r13; pop r12; pop rbx; ret

.Lws_cclose:
    push rbx; sub rsp, 32
    mov rbx, rsi
    mov rsi, rbx; call .Lws_mlock
    mov dword ptr [rbx + 4], 1
    cmp dword ptr [rbx + 64], 0; je 1f
    mov rcx, qword ptr [rbx + 48]
    .byte 0xFF, 0x15; .long 0               # SetEvent(notEmpty)
.Lws_p_se4:
1:  cmp dword ptr [rbx + 68], 0; je 2f
    mov rcx, qword ptr [rbx + 56]
    .byte 0xFF, 0x15; .long 0               # SetEvent(notFull)
.Lws_p_se5:
2:  mov rsi, rbx; call .Lws_munlock
    add rsp, 32; pop rbx; ret

.Lws_cfree:
    test rsi, rsi; jz .Lws_ret0
    push rbx; sub rsp, 32
    mov rbx, rsi
    mov rcx, qword ptr [rbx + 8]
    test rcx, rcx; jz 1f
    .byte 0xFF, 0x15; .long 0               # CloseHandle(mutexEvt)
.Lws_p_ch3:
1:  mov rcx, qword ptr [rbx + 48]
    test rcx, rcx; jz 2f
    .byte 0xFF, 0x15; .long 0               # CloseHandle(notEmpty)
.Lws_p_ch4:
2:  mov rcx, qword ptr [rbx + 56]
    test rcx, rcx; jz 3f
    .byte 0xFF, 0x15; .long 0               # CloseHandle(notFull)
.Lws_p_ch5:
3:  mov rcx, rbx; xor edx, edx; mov r8d, 0x8000
    .byte 0xFF, 0x15; .long 0               # VirtualFree
.Lws_p_vf5:
    add rsp, 32; pop rbx; xor eax, eax; ret
.Lws_ret0:
    xor eax, eax
    ret
.Lrt_sync_win_end:

# --- Zero-Libc Pure-SSE2 Math Helper ("math": floor/ceil/round/trunc/fmod/sin/cos/tan/exp/ln/log2/log10/pow/atan/atan2/asin/acos) ---
# HELPER_MATH_OP(edi=op, rsi=a_bits, rdx=b_bits) -> rax=res_bits (full IEEE-754 double precision)
    .p2align 3                              # the constants inside must land the same way on every host
.Lrt_math_op_start:
    movq xmm0, rsi
    movq xmm1, rdx
    cmp edi, 0;  je .Lmth_floor
    cmp edi, 1;  je .Lmth_ceil
    cmp edi, 2;  je .Lmth_round
    cmp edi, 3;  je .Lmth_trunc
    cmp edi, 4;  je .Lmth_fmod
    cmp edi, 5;  je .Lmth_sin
    cmp edi, 6;  je .Lmth_cos
    cmp edi, 7;  je .Lmth_tan
    cmp edi, 8;  je .Lmth_exp
    cmp edi, 9;  je .Lmth_ln
    cmp edi, 10; je .Lmth_log2
    cmp edi, 11; je .Lmth_log10
    cmp edi, 12; je .Lmth_pow
    cmp edi, 13; je .Lmth_atan
    cmp edi, 14; je .Lmth_atan2
    cmp edi, 15; je .Lmth_asin
    cmp edi, 16; je .Lmth_acos
    movq rax, xmm0
    ret

# Internal trunc(xmm0) -> xmm0 (preserves huge/NaN/Inf, clobbers rax, xmm2, xmm3)
.Lmth_trunc_fn:
    movq rax, xmm0
    btr rax, 63
    cmp rax, qword ptr [rip + .Lmth_two52]
    jae 1f
    cvttsd2si rax, xmm0
    cvtsi2sd xmm0, rax
1:  ret
.Lmth_trunc:
    movq rcx, xmm0
    call .Lmth_trunc_fn
    movq rax, xmm0
    and rcx, qword ptr [rip + .Lmth_sign]
    or rax, rcx
    ret
.Lmth_floor:
    movq rcx, xmm0
    movapd xmm4, xmm0
    call .Lmth_trunc_fn
    ucomisd xmm0, xmm4
    jbe 1f
    subsd xmm0, qword ptr [rip + .Lmth_one]
1:  movq rax, xmm0
    and rcx, qword ptr [rip + .Lmth_sign]
    or rax, rcx
    ret
.Lmth_ceil:
    movq rcx, xmm0
    movapd xmm4, xmm0
    call .Lmth_trunc_fn
    ucomisd xmm0, xmm4
    jae 1f
    addsd xmm0, qword ptr [rip + .Lmth_one]
1:  movq rax, xmm0
    and rcx, qword ptr [rip + .Lmth_sign]
    or rax, rcx
    ret
.Lmth_round:
    movq rax, xmm0
    mov rcx, rax
    btr rcx, 63
    cmp rcx, qword ptr [rip + .Lmth_two52]
    jae 9f                                  # |x| >= 2^52 or Inf/NaN: already integral/special
    movapd xmm4, xmm0                       # save x
    cvttsd2si rdx, xmm0
    cvtsi2sd xmm0, rdx                      # t = trunc(x)
    subsd xmm4, xmm0                        # frac = x - t
    movq rcx, xmm4
    btr rcx, 63
    movq xmm4, rcx                          # |frac|
    ucomisd xmm4, qword ptr [rip + .Lmth_half]
    jb 2f
    movsd xmm2, qword ptr [rip + .Lmth_one]
    test rax, rax
    jns 1f
    movsd xmm7, qword ptr [rip + .Lmth_sign]
    xorpd xmm2, xmm7
1:  addsd xmm0, xmm2
2:  movq rcx, xmm0
    movabs rdx, 0x8000000000000000
    and rax, rdx                            # preserve sign of x (incl. -0.0)
    or rax, rcx
9:  ret
.Lmth_fmod:
    # Exact IEEE-754 binary long-division fmod(xmm0=x, xmm1=y) -> rax (bits)
    movq rax, xmm0
    movq rdx, xmm1
    movabs r9, 0x8000000000000000
    mov r8, rax
    and r8, r9                              # sign of x
    not r9                                  # 0x7FFFFFFFFFFFFFFF
    and rax, r9                             # ax = |x|
    and rdx, r9                             # ay = |y|
    movabs r10, 0x7FF0000000000000
    test rdx, rdx; jz .Lfmod_nan
    cmp rax, r10; jae .Lfmod_nan
    cmp rdx, r10; ja .Lfmod_nan
    cmp rax, rdx; jb .Lfmod_ret_x
    je .Lfmod_ret_zero
    push rbx
    # Unpack (ex=r10, mx=rax)
    movabs r11, 0x000FFFFFFFFFFFFF
    mov r10, rax; shr r10, 52
    and rax, r11
    test r10, r10; jnz 1f
    bsr rcx, rax
    mov ebx, 52; sub ebx, ecx
    mov cl, bl; shl rax, cl
    mov r10d, 1; sub r10, rbx
    jmp 2f
1:  bts rax, 52
2:  # Unpack (ey=rbx, my=rdx)
    mov rbx, rdx; shr rbx, 52
    and rdx, r11
    test rbx, rbx; jnz 3f
    bsr rcx, rdx
    mov r9d, 52; sub r9d, ecx
    mov cl, r9b; shl rdx, cl
    mov ebx, 1; sub rbx, r9
    jmp 4f
3:  bts rdx, 52
4:  sub r10, rbx                            # n = ex - ey
    jz 6f
5:  cmp rax, rdx; jb 51f
    sub rax, rdx
    jz .Lfmod_pop_zero
51: shl rax, 1
    dec r10; jnz 5b
6:  cmp rax, rdx; jb 7f
    sub rax, rdx
    jz .Lfmod_pop_zero
7:  bsr rcx, rax
    mov r9d, 52; sub r9d, ecx
    mov cl, r9b; shl rax, cl
    sub rbx, r9
    cmp rbx, 0; jle 8f
    and rax, r11
    shl rbx, 52
    or rax, rbx
    or rax, r8
    pop rbx; ret
8:  mov ecx, 1; sub rcx, rbx
    shr rax, cl
    or rax, r8
    pop rbx; ret
.Lfmod_pop_zero:
    pop rbx
.Lfmod_ret_zero:
    mov rax, r8; ret
.Lfmod_ret_x:
    movq rax, xmm0; ret
.Lfmod_nan:
    movabs rax, 0x7FF8000000000000; ret

# Internal sincos(xmm0) -> xmm0=sin, xmm1=cos (5-part exact Cody-Waite up to 1.5e12, #113)
.Lmth_sincos_fn:
    xorpd xmm2, xmm2
    ucomisd xmm0, xmm2
    jp .Lsc_nan
    jne 10f
    movsd xmm1, qword ptr [rip + .Lmth_one] # sin(+-0.0)=+-0.0, cos(+-0.0)=1.0
    ret
10: movq rax, xmm0
    btr rax, 63
    cmp rax, qword ptr [rip + .Lmth_trig_lim]
    ja .Lsc_nan
    movapd xmm2, xmm0
    mulsd xmm2, qword ptr [rip + .Lmth_inv_pi2]
    # k = round(xmm2)
    movsd xmm3, qword ptr [rip + .Lmth_half]
    movq rax, xmm2
    test rax, rax
    jns 1f
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm3, xmm7
1:  addsd xmm2, xmm3
    cvttsd2si rcx, xmm2                     # k (int64)
    cvtsi2sd xmm2, rcx                      # k (double)
    lea rax, [rip + .Lmth_pi2_p0]
    movapd xmm3, xmm2; mulsd xmm3, qword ptr [rax + 0];  subsd xmm0, xmm3
    movapd xmm3, xmm2; mulsd xmm3, qword ptr [rax + 8];  subsd xmm0, xmm3
    movapd xmm3, xmm2; mulsd xmm3, qword ptr [rax + 16]; subsd xmm0, xmm3
    movapd xmm3, xmm2; mulsd xmm3, qword ptr [rax + 24]; subsd xmm0, xmm3
    movapd xmm3, xmm2; mulsd xmm3, qword ptr [rax + 32]; subsd xmm0, xmm3
    movapd xmm2, xmm0
    mulsd xmm2, xmm0                        # r2
    # sin poly: s = 1 - r2*c*s
    movsd xmm3, qword ptr [rip + .Lmth_one] # s = 1
    lea rax, [rip + .Lmth_sin_c]
    mov edx, 8
2:  movapd xmm4, xmm2
    mulsd xmm4, qword ptr [rax]
    mulsd xmm4, xmm3
    movsd xmm3, qword ptr [rip + .Lmth_one]
    subsd xmm3, xmm4
    add rax, 8
    dec edx; jnz 2b
    mulsd xmm3, xmm0                        # s *= r
    # cos poly: c = 1 - r2*coef*c
    movsd xmm4, qword ptr [rip + .Lmth_one] # c = 1
    lea rax, [rip + .Lmth_cos_c]
    mov edx, 9
3:  movapd xmm5, xmm2
    mulsd xmm5, qword ptr [rax]
    mulsd xmm5, xmm4
    movsd xmm4, qword ptr [rip + .Lmth_one]
    subsd xmm4, xmm5
    add rax, 8
    dec edx; jnz 3b
    and ecx, 3
    cmp ecx, 0; je .Lsc_q0
    cmp ecx, 1; je .Lsc_q1
    cmp ecx, 2; je .Lsc_q2
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm4, xmm7
    movapd xmm0, xmm4; movapd xmm1, xmm3; ret
.Lsc_q0:
    movapd xmm0, xmm3; movapd xmm1, xmm4; ret
.Lsc_q1:
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm3, xmm7
    movapd xmm0, xmm4; movapd xmm1, xmm3; ret
.Lsc_q2:
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm3, xmm7
    xorpd xmm4, xmm7
    movapd xmm0, xmm3; movapd xmm1, xmm4; ret
.Lsc_nan:
    movsd xmm0, qword ptr [rip + .Lmth_qnan]
    movapd xmm1, xmm0; ret

.Lmth_sin:
    call .Lmth_sincos_fn
    movq rax, xmm0; ret
.Lmth_cos:
    call .Lmth_sincos_fn
    movq rax, xmm1; ret
.Lmth_tan:
    call .Lmth_sincos_fn
    divsd xmm0, xmm1
    movq rax, xmm0; ret

# Internal exp(xmm0) -> xmm0
.Lmth_exp_fn:
    ucomisd xmm0, qword ptr [rip + .Lmth_exp_hi]
    jp .Lexp_ret
    ja .Lexp_inf
    ucomisd xmm0, qword ptr [rip + .Lmth_exp_lo]
    jb .Lexp_zero
    movapd xmm2, xmm0
    mulsd xmm2, qword ptr [rip + .Lmth_inv_ln2]
    movsd xmm3, qword ptr [rip + .Lmth_half]
    movq rax, xmm2
    test rax, rax
    jns 1f
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm3, xmm7
1:  addsd xmm2, xmm3
    cvttsd2si rcx, xmm2                     # k
    cvtsi2sd xmm2, rcx
    movapd xmm3, xmm2
    mulsd xmm3, qword ptr [rip + .Lmth_ln2_hi]
    subsd xmm0, xmm3
    mulsd xmm2, qword ptr [rip + .Lmth_ln2_lo]
    subsd xmm0, xmm2                        # r
    movsd xmm2, qword ptr [rip + .Lmth_one] # p = 1
    lea rax, [rip + .Lmth_exp_c]
    mov edx, 13
2:  mulsd xmm2, xmm0
    mulsd xmm2, qword ptr [rax]
    addsd xmm2, qword ptr [rip + .Lmth_one]
    add rax, 8
    dec edx; jnz 2b
    cmp rcx, -1022
    jl .Lexp_dn
    cmp rcx, 1023
    jg .Lexp_hi
    add rcx, 1023
    shl rcx, 52
    movq xmm3, rcx
    mulsd xmm2, xmm3
    movapd xmm0, xmm2; ret
.Lexp_hi:
    add rcx, 1022                           # k == 1024 (#631): scale by 2^(k-1) then * 2.0
    shl rcx, 52
    movq xmm3, rcx
    mulsd xmm2, xmm3
    mulsd xmm2, qword ptr [rip + .Lmth_two]
    movapd xmm0, xmm2; ret
.Lexp_dn:
    add rcx, 1023 + 512
    shl rcx, 52
    movq xmm3, rcx
    mulsd xmm2, xmm3
    mulsd xmm2, qword ptr [rip + .Lmth_scale_dn]
    movapd xmm0, xmm2; ret
.Lexp_inf:
    movq xmm0, qword ptr [rip + .Lmth_pinf]; ret
.Lexp_zero:
    xorpd xmm0, xmm0
.Lexp_ret:
    ret
.Lmth_exp:
    call .Lmth_exp_fn
    movq rax, xmm0; ret

# Internal ln core: .Lmth_ln_core(xmm0=x) -> xmm0=ln(m) (or special), rcx=e (or 0 on special)
# Preserves xmm1, xmm6!
.Lmth_ln_core:
    xorpd xmm2, xmm2
    ucomisd xmm0, xmm2
    jp .Lln_nan
    jb .Lln_nan
    je .Lln_ninf
    movq rax, xmm0
    cmp rax, qword ptr [rip + .Lmth_pinf]
    je .Lln_pinf
    mov rcx, rax
    shr rcx, 52
    and ecx, 0x7FF
    sub rcx, 1023                           # e
    cmp rcx, -1023
    jne 1f
    mulsd xmm0, qword ptr [rip + .Lmth_two54]
    movq rax, xmm0
    mov rcx, rax
    shr rcx, 52
    and ecx, 0x7FF
    sub rcx, 1023 + 54
1:  movabs rdx, 0x000FFFFFFFFFFFFF
    and rax, rdx
    movabs rdx, 0x3FF0000000000000
    or rax, rdx
    movq xmm0, rax                          # m in [1, 2)
    ucomisd xmm0, qword ptr [rip + .Lmth_sqrt2]
    jbe 2f
    mulsd xmm0, qword ptr [rip + .Lmth_half]
    inc rcx
2:  movapd xmm2, xmm0
    subsd xmm2, qword ptr [rip + .Lmth_one] # m - 1
    addsd xmm0, qword ptr [rip + .Lmth_one] # m + 1
    divsd xmm2, xmm0                        # t
    movapd xmm3, xmm2
    mulsd xmm3, xmm2                        # t2
    xorpd xmm4, xmm4                        # p = 0
    lea rax, [rip + .Lmth_ln_c]
    mov edx, 14
3:  mulsd xmm4, xmm3
    addsd xmm4, qword ptr [rax]
    add rax, 8
    dec edx; jnz 3b
    mulsd xmm4, xmm2
    mulsd xmm4, qword ptr [rip + .Lmth_two] # 2*t*p = ln(m)
    movapd xmm0, xmm4; ret
.Lln_nan:
    movq xmm0, qword ptr [rip + .Lmth_qnan]; xor ecx, ecx; ret
.Lln_ninf:
    movq xmm0, qword ptr [rip + .Lmth_ninf]; xor ecx, ecx; ret
.Lln_pinf:
    movq xmm0, qword ptr [rip + .Lmth_pinf]; xor ecx, ecx; ret

# Internal ln(xmm0) -> xmm0 (preserves xmm1, xmm6)
.Lmth_ln_fn:
    call .Lmth_ln_core
    cvtsi2sd xmm5, rcx
    mulsd xmm5, qword ptr [rip + .Lmth_ln2]
    addsd xmm0, xmm5; ret
.Lmth_ln:
    call .Lmth_ln_fn
    movq rax, xmm0; ret
.Lmth_log2:
    call .Lmth_ln_core
    mulsd xmm0, qword ptr [rip + .Lmth_inv_ln2]
    cvtsi2sd xmm5, rcx
    addsd xmm0, xmm5
    movq rax, xmm0; ret
.Lmth_log10:
    movapd xmm6, xmm0                       # save original x
    call .Lmth_ln_fn
    mulsd xmm0, qword ptr [rip + .Lmth_inv_ln10]
    xorpd xmm2, xmm2
    ucomisd xmm0, xmm2
    jp .Llog10_done
    jb .Llog10_done
    mov eax, 23
    cvtsi2sd xmm2, eax
    ucomisd xmm0, xmm2
    jae .Llog10_done
    movapd xmm2, xmm0
    addsd xmm2, qword ptr [rip + .Lmth_half]
    cvttsd2si rcx, xmm2
    cmp rcx, 22
    ja .Llog10_done
    movsd xmm3, qword ptr [rip + .Lmth_one]
    mov eax, 10
    cvtsi2sd xmm4, eax
    mov rdx, rcx
    test rdx, rdx
    jz 2f
1:  mulsd xmm3, xmm4
    dec rdx
    jnz 1b
2:  ucomisd xmm3, xmm6
    jne .Llog10_done
    cvtsi2sd xmm0, rcx
.Llog10_done:
    movq rax, xmm0; ret

# pow(xmm0=x, xmm1=y) -> rax (C Annex F special cases, #111, #157, #632)
.Lmth_pow:
    xorpd xmm2, xmm2
    ucomisd xmm1, xmm2
    jp 1f
    jne 1f
    mov rax, qword ptr [rip + .Lmth_one]
    ret
1:  movsd xmm2, qword ptr [rip + .Lmth_one]
    ucomisd xmm0, xmm2
    jp 10f
    jne 10f
    movq rax, xmm2; ret
10: ucomisd xmm0, xmm0
    jp .Lpow_nan
    ucomisd xmm1, xmm1
    jp .Lpow_nan
    # Check if y is +-Inf
    movq r9, xmm1
    mov r10, r9
    btr r10, 63
    mov r11, qword ptr [rip + .Lmth_pinf]
    cmp r10, r11
    jne .Lpow_y_fin
    movq rax, xmm0
    btr rax, 63
    movq xmm3, rax                          # |x|
    ucomisd xmm3, xmm2                      # xmm2 == 1.0
    je .Lpow_ret_one                        # pow(-1.0, +-Inf) == 1.0
    seta cl                                 # 1 if |x| > 1.0, 0 if |x| < 1.0
    shr r9, 63                              # 1 if y == -Inf, 0 if y == +Inf
    xor cl, r9b                             # 1 -> +Inf, 0 -> +0.0
    test cl, cl
    jnz .Lpow_ret_pinf
    xor eax, eax; ret
.Lpow_ret_one:
    movq rax, xmm2; ret
.Lpow_ret_pinf:
    mov rax, r11; ret
.Lpow_y_fin:
    # Check if x is +-0.0 or +-Inf (y is finite nonzero)
    movq r9, xmm0
    mov r10, r9
    btr r10, 63
    test r10, r10
    jz .Lpow_x_zero_or_inf
    cmp r10, r11
    jne .Lpow_fin
.Lpow_x_zero_or_inf:
    xor r8d, r8d
    movq rax, xmm1
    btr rax, 63
    movabs rcx, 0x4340000000000000          # 2^53 (all doubles >= 2^53 are even)
    cmp rax, rcx
    jae 16f
    cvttsd2si rcx, xmm1
    cvtsi2sd xmm3, rcx
    ucomisd xmm3, xmm1
    jne 16f
    mov r8d, ecx
    and r8d, 1                              # 1 iff y is an odd integer
16: and r9, qword ptr [rip + .Lmth_sign]
    test r8d, r8d
    jnz 17f
    xor r9d, r9d
17: xorpd xmm3, xmm3
    ucomisd xmm1, xmm3
    setb cl                                 # 1 if y < 0, 0 if y > 0
    test r10, r10
    jz 18f                                  # x == +-0.0 -> Inf when y < 0
    xor cl, 1                               # x == +-Inf -> Inf when y > 0
18: mov rax, r9                             # +-0.0
    test cl, cl
    jz 19f
    or rax, r11                             # +-Inf
19: ret
.Lpow_fin:
    # Exact integer exponent path via repeated squaring for |y| <= 1024
    movq rax, xmm1
    btr rax, 63
    movabs rcx, 0x4090000000000000          # 1024.0
    cmp rax, rcx
    ja .Lpow_gen
    cvttsd2si rcx, xmm1                     # n in [-1024, -1] U [1, 1024]
    cvtsi2sd xmm2, rcx
    ucomisd xmm2, xmm1
    jne .Lpow_gen
    mov rdx, rcx
    test rdx, rdx
    jns 11f
    neg rdx                                 # e = |n|
11: movsd xmm2, qword ptr [rip + .Lmth_one] # res = 1.0
    movapd xmm3, xmm0                       # base = x
12: test rdx, 1
    jz 13f
    mulsd xmm2, xmm3
13: shr rdx, 1
    jz 14f
    mulsd xmm3, xmm3
    jmp 12b
14: test rcx, rcx
    jns 15f
    # Negative integer exponent: fall back to exp(y*ln(|x|)) if res is not finite
    movq rax, xmm2
    shr rax, 52
    and eax, 0x7FF
    cmp eax, 0x7FF
    je .Lpow_gen
    movsd xmm3, qword ptr [rip + .Lmth_one]
    divsd xmm3, xmm2
    movapd xmm2, xmm3
15: movq rax, xmm2; ret
.Lpow_gen:
    xorpd xmm2, xmm2
    ucomisd xmm0, xmm2
    ja .Lpow_pos
    # x < 0: check if y is integer
    movapd xmm5, xmm0                       # save x
    movapd xmm0, xmm1
    call .Lmth_trunc_fn
    ucomisd xmm0, xmm1
    jne .Lpow_nan
    xor r8d, r8d
    movq rax, xmm1
    btr rax, 63
    movabs rcx, 0x4340000000000000          # 2^53 (all doubles >= 2^53 are even)
    cmp rax, rcx
    jae 22f
    cvttsd2si r8, xmm1                      # save parity in r8
22: movapd xmm0, xmm5
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm0, xmm7
    call .Lmth_ln_fn
    mulsd xmm0, xmm1
    call .Lmth_exp_fn
    test r8b, 1
    jz 3f
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm0, xmm7
3:  movq rax, xmm0; ret
.Lpow_pos:
    call .Lmth_ln_fn
    mulsd xmm0, xmm1
    call .Lmth_exp_fn
    movq rax, xmm0; ret
.Lpow_nan:
    mov rax, qword ptr [rip + .Lmth_qnan]; ret

# Internal atan(xmm0) -> xmm0 (clobbers rax, rcx, rdx, xmm2..xmm6)
.Lmth_atan_fn:
    xor ecx, ecx                            # flags: bit0=neg, bit1=hi, bit2=red
    movq rax, xmm0
    test rax, rax
    jns 1f
    or ecx, 1
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm0, xmm7
1:  ucomisd xmm0, qword ptr [rip + .Lmth_one]
    jbe 2f
    or ecx, 2
    movsd xmm2, qword ptr [rip + .Lmth_one]
    divsd xmm2, xmm0
    movapd xmm0, xmm2
2:  ucomisd xmm0, qword ptr [rip + .Lmth_tan_pi12]
    jbe 3f
    or ecx, 4
    movapd xmm2, xmm0
    mulsd xmm2, qword ptr [rip + .Lmth_sqrt3]
    subsd xmm2, qword ptr [rip + .Lmth_one]
    addsd xmm0, qword ptr [rip + .Lmth_sqrt3]
    divsd xmm2, xmm0
    movapd xmm0, xmm2
3:  movapd xmm2, xmm0
    mulsd xmm2, xmm0                        # x2
    xorpd xmm3, xmm3                        # p = 0
    lea rax, [rip + .Lmth_atn_c]
    mov edx, 14                             # terms up to x^27/27 (#112)
4:  mulsd xmm3, xmm2
    addsd xmm3, qword ptr [rax]
    add rax, 8
    dec edx; jnz 4b
    mulsd xmm3, xmm0                        # r = x * p
    test ecx, 4; jz 5f
    addsd xmm3, qword ptr [rip + .Lmth_pi_6]
5:  test ecx, 2; jz 6f
    movsd xmm2, qword ptr [rip + .Lmth_pi_2]
    subsd xmm2, xmm3
    movapd xmm3, xmm2
6:  test ecx, 1; jz 7f
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm3, xmm7
7:  movapd xmm0, xmm3; ret
.Lmth_atan:
    call .Lmth_atan_fn
    movq rax, xmm0; ret

# atan2(xmm0=y, xmm1=x) -> xmm0 (C Annex F special cases, #111, #632)
.Lmth_atan2_fn:
    ucomisd xmm0, xmm0
    jp .Lat2_nan                            # y is NaN (#111)
    ucomisd xmm1, xmm1
    jp .Lat2_nan                            # x is NaN (#111)
    movq r9, xmm0                           # y_bits
    movq r10, xmm1                          # x_bits
    mov r11, r9;  btr r11, 63               # |y|
    mov r8,  r10; btr r8,  63               # |x|
    test r11, r11
    jz .Lat2_y_zero                         # y == +-0.0 -> +-0.0 (sx==0) or +-pi (sx==1)
    mov rax, qword ptr [rip + .Lmth_pinf]
    cmp r11, rax
    je .Lat2_y_inf
    cmp r8, rax
    je .Lat2_x_inf
    test r8, r8
    jz .Lat2_pi2                            # x == +-0.0, y != 0 -> copysign(pi/2, y)
    test r10, r10
    js .Lat2_x_neg                          # x < 0
    divsd xmm0, xmm1
    jmp .Lmth_atan_fn
.Lat2_x_neg:
    movapd xmm6, xmm0                       # save y sign
    divsd xmm0, xmm1
    call .Lmth_atan_fn
    xorpd xmm2, xmm2
    ucomisd xmm6, xmm2
    jb 1f
    addsd xmm0, qword ptr [rip + .Lmth_pi]; ret
1:  subsd xmm0, qword ptr [rip + .Lmth_pi]; ret
.Lat2_y_zero:
    test r10, r10
    js .Lat2_pi
    ret                                     # xmm0 is already +-0.0
.Lat2_x_inf:
    test r10, r10
    js .Lat2_pi
    and r9, qword ptr [rip + .Lmth_sign]
    movq xmm0, r9                           # x == +Inf -> copysign(0.0, y)
    ret
.Lat2_y_inf:
    cmp r8, rax
    jne .Lat2_pi2                           # y == +-Inf, x finite -> copysign(pi/2, y)
    test r10, r10
    js .Lat2_3pi4
    mov rax, qword ptr [rip + .Lmth_pi_4]
    jmp .Lat2_copysign
.Lat2_3pi4:
    mov rax, qword ptr [rip + .Lmth_3pi_4]
    jmp .Lat2_copysign
.Lat2_pi:
    mov rax, qword ptr [rip + .Lmth_pi]
    jmp .Lat2_copysign
.Lat2_pi2:
    mov rax, qword ptr [rip + .Lmth_pi_2]
.Lat2_copysign:
    and r9, qword ptr [rip + .Lmth_sign]
    or rax, r9
    movq xmm0, rax
    ret
.Lat2_nan:
    movsd xmm0, qword ptr [rip + .Lmth_qnan]; ret
.Lmth_atan2:
    call .Lmth_atan2_fn
    movq rax, xmm0; ret

# asin(xmm0=x) = atan2(x, sqrt((1 - x) * (1 + x))) (#112)
.Lmth_asin:
    movsd xmm2, qword ptr [rip + .Lmth_one]
    movapd xmm3, xmm2
    subsd xmm2, xmm0
    addsd xmm3, xmm0
    mulsd xmm2, xmm3
    sqrtsd xmm1, xmm2
    call .Lmth_atan2_fn
    movq rax, xmm0; ret
# acos(xmm0=x) = atan2(sqrt((1 - x) * (1 + x)), x) (#112)
.Lmth_acos:
    movapd xmm1, xmm0
    movsd xmm2, qword ptr [rip + .Lmth_one]
    movapd xmm3, xmm2
    subsd xmm2, xmm0
    addsd xmm3, xmm0
    mulsd xmm2, xmm3
    sqrtsd xmm0, xmm2
    call .Lmth_atan2_fn
    movq rax, xmm0; ret

.p2align 3
.Lmth_sign:     .quad 0x8000000000000000
.Lmth_two52:    .quad 0x4330000000000000
.Lmth_two54:    .quad 0x4350000000000000
.Lmth_half:     .quad 0x3FE0000000000000
.Lmth_one:      .quad 0x3FF0000000000000
.Lmth_two:      .quad 0x4000000000000000
.Lmth_pi:       .quad 0x400921FB54442D18
.Lmth_pi_2:     .quad 0x3FF921FB54442D18
.Lmth_pi_4:     .quad 0x3FE921FB54442D18
.Lmth_3pi_4:    .quad 0x4002D97C7F3321D2
.Lmth_pi_6:     .quad 0x3FE0C152382D7365
.Lmth_pi2_p0:   .quad 0x3FF9200000000000
                .quad 0x3F3FB40000000000
                .quad 0x3E74440000000000
                .quad 0x3D868C0000000000
                .quad 0x3C91A62633145C07
.Lmth_trig_lim: .quad 0x4275D4B650000000
.Lmth_inv_pi2:  .quad 0x3FE45F306DC9C883
.Lmth_ln2_hi:   .quad 0x3FE62E42FEFA0000
.Lmth_ln2_lo:   .quad 0x3D7CF79ABC9E3B3A
.Lmth_inv_ln2:  .quad 0x3FF71547652B82FE
.Lmth_ln2:      .quad 0x3FE62E42FEFA39EF
.Lmth_inv_ln10: .quad 0x3FDBCB7B1526E50D
.Lmth_sqrt2:    .quad 0x3FF6A09E667F3BCD
.Lmth_sqrt3:    .quad 0x3FFBB67AE8584CAA
.Lmth_tan_pi12: .quad 0x3FD126145E9ECD58
.Lmth_exp_hi:   .quad 0x40862E42FEFA39EF
.Lmth_exp_lo:   .quad 0xC0874910D52D3052
.Lmth_scale_dn: .quad 0x1FF0000000000000
.Lmth_pinf:     .quad 0x7FF0000000000000
.Lmth_ninf:     .quad 0xFFF0000000000000
.Lmth_qnan:     .quad 0x7FF8000000000000
.Lmth_sin_c:
    .quad 0x3F6E1E1E1E1E1E1E, 0x3F73813813813814
    .quad 0x3F7A41A41A41A41A, 0x3F829E4129E4129E, 0x3F8C71C71C71C71C
    .quad 0x3F98618618618618, 0x3FA999999999999A, 0x3FC5555555555555
.Lmth_cos_c:
    .quad 0x3F6AC5701AC5701B, 0x3F71111111111111
    .quad 0x3F76816816816817, 0x3F7F07C1F07C1F08, 0x3F86C16C16C16C17
    .quad 0x3F92492492492492, 0x3FA1111111111111, 0x3FB5555555555555
    .quad 0x3FE0000000000000
.Lmth_exp_c:
    .quad 0x3FB3B13B13B13B14, 0x3FB5555555555555, 0x3FB745D1745D1746
    .quad 0x3FB999999999999A, 0x3FBC71C71C71C71C, 0x3FC0000000000000
    .quad 0x3FC2492492492492, 0x3FC5555555555555, 0x3FC999999999999A
    .quad 0x3FD0000000000000, 0x3FD5555555555555, 0x3FE0000000000000
    .quad 0x3FF0000000000000
.Lmth_ln_c:
    .quad 0x3FA2F684BDA12F68, 0x3FA47AE147AE147B, 0x3FA642C8590B2164
    .quad 0x3FA8618618618618, 0x3FAAF286BCA1AF28, 0x3FAE1E1E1E1E1E1E
    .quad 0x3FB1111111111111, 0x3FB3B13B13B13B14, 0x3FB745D1745D1746
    .quad 0x3FBC71C71C71C71C, 0x3FC2492492492492, 0x3FC999999999999A
    .quad 0x3FD5555555555555, 0x3FF0000000000000
.Lmth_atn_c:
    .quad 0xBFA2F684BDA12F68, 0x3FA47AE147AE147B, 0xBFA642C8590B2164
    .quad 0x3FA8618618618618, 0xBFAAF286BCA1AF28, 0x3FAE1E1E1E1E1E1E
    .quad 0xBFB1111111111111, 0x3FB3B13B13B13B14, 0xBFB745D1745D1746
    .quad 0x3FBC71C71C71C71C, 0xBFC2492492492492, 0x3FC999999999999A
    .quad 0xBFD5555555555555, 0x3FF0000000000000
.Lrt_math_op_end:

# The caller holds the arena lock. r8 points to the arena, rdi to a
# temporary empty byte vector. After sustained allocation, use 2 MiB
# slabs to amortize mmap calls and allow transparent huge pages. Retain
# the normal Vec header so a rewind can release these mappings too.
.equ LIN_VEC_HEADER, 64
.Llin_slab:
    cmp qword ptr [r8 + 24], 4
    jb .Llin_slab_normal
    cmp rsi, 2097152 - LIN_VEC_HEADER
    ja .Llin_slab_normal
    push rdi
    push rsi
    xor edi, edi
    mov esi, 2097152
    mov edx, 3                              # PROT_READ | PROT_WRITE
    mov r10d, 0x22                          # MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    mov eax, 9                              # mmap
    syscall
    pop rsi
    pop rdi
    test rax, rax
    jle 2f
    mov qword ptr [rax], 2097152
    lea rcx, [rax + LIN_VEC_HEADER]
    mov qword ptr [rdi], rcx
    mov qword ptr [rdi + 16], 2097152 - LIN_VEC_HEADER
    mov rdi, rax
    mov esi, 2097152
    mov edx, 14                             # MADV_HUGEPAGE (optional)
    mov eax, 28                             # madvise
    syscall
    ret
2:  mov edx, 1
.Llin_slab_normal:
    .byte 0xE9
    .long 0                                 # jmp __rt_vec_grow
.Llin_slab_end:

# __rt_str_len(rdi=s) -> rax=byte length
