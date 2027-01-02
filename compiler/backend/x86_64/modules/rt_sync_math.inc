# compiler/backend/x86_64/modules/rt_sync_math.inc — Runtime: Linux/macOS/Win sync & SSE2 math
# --- Linux x86_64 Zero-Libc Concurrency Helper ("sync": Threads, Atomics, Futex Mutex, Bounded MPMC Channel) ---
# HELPER_SYNC_OP(edi=op, rsi=a1, rdx=a2, rcx=a3) -> rax
# op = BUILTIN_SYNC_* - BUILTIN_SYNC_SPAWN:
#   0:spawn(fn,arg) 1:join(h) 2:atomicNew(v) 3:atomicLoad(a) 4:atomicStore(a,v)
#   5:atomicAdd(a,d) 6:atomicCas(a,exp,des) 7:atomicFree(a) 8:mutexNew()
#   9:mutexLock(m) 10:mutexUnlock(m) 11:mutexFree(m) 12:chanNew(cap)
#   13:chanSend(ch,v) 14:chanRecv(ch,&opt) 15:chanClose(ch) 16:chanFree(ch)
.Lrt_sync_op_start:
    cmp edi, 0;  je .Lso_spawn
    cmp edi, 1;  je .Lso_join
    cmp edi, 2;  je .Lso_anew
    cmp edi, 3;  je .Lso_aload
    cmp edi, 4;  je .Lso_astore
    cmp edi, 5;  je .Lso_aadd
    cmp edi, 6;  je .Lso_acas
    cmp edi, 7;  je .Lso_free4k
    cmp edi, 8;  je .Lso_mnew
    cmp edi, 9;  je .Lso_mlock
    cmp edi, 10; je .Lso_munlock
    cmp edi, 11; je .Lso_free4k
    cmp edi, 12; je .Lso_cnew
    cmp edi, 13; je .Lso_csend
    cmp edi, 14; je .Lso_crecv
    cmp edi, 15; je .Lso_cclose
    cmp edi, 16; je .Lso_cfree
    xor eax, eax
    ret

# Thread spawn(rsi=fn_ptr, rdx=arg) -> rax=handle (1 MiB mmap TCB + stack)
.Lso_spawn:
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
    test rax, rax; jle .Lso_sp_fail
    mov rbx, rax                            # TCB base
    mov dword ptr [rbx + 0], 1              # cleartid = 1 (kernel clears to 0 + futex_wake on exit)
    mov qword ptr [rbx + 8], r12            # fn_ptr
    mov qword ptr [rbx + 16], r13           # arg
    mov qword ptr [rbx + 24], 0             # ret_val
    test r14, r14; jz 1f
    mov qword ptr [rbx + 344], 1
    mov rax, qword ptr [r14 + 0];  mov qword ptr [rbx + 352], rax
    mov rax, qword ptr [r14 + 8];  mov qword ptr [rbx + 360], rax
    mov rax, qword ptr [r14 + 16]; mov qword ptr [rbx + 368], rax
    mov rax, qword ptr [r14 + 24]; mov qword ptr [rbx + 376], rax
    mov rax, qword ptr [r14 + 32]; mov qword ptr [rbx + 384], rax
    mov rax, qword ptr [r14 + 40]; mov qword ptr [rbx + 392], rax
1:  lea rsi, [rbx + 0x100000 - 16]          # 16B-aligned child stack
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
    js .Lso_sp_unmap
    mov rax, rbx                            # parent returns handle
    pop r14; pop r13; pop r12; pop rbx; ret
.Lso_child:
    mov r12, qword ptr [rsp]
    add rsp, 16                             # rsp % 16 == 0 before call!
    mov rdi, qword ptr [r12 + 16]
    cmp qword ptr [r12 + 344], 0; je 2f
    mov rdi, qword ptr [r12 + 352]
    mov rsi, qword ptr [r12 + 360]
    mov rdx, qword ptr [r12 + 368]
    mov rcx, qword ptr [r12 + 376]
    mov r8,  qword ptr [r12 + 384]
    mov r9,  qword ptr [r12 + 392]
2:  call qword ptr [r12 + 8]
    mov qword ptr [r12 + 24], rax
    mfence
    xor edi, edi
    mov eax, 60; syscall                    # SYS_exit (thread only!)
.Lso_sp_unmap:
    mov rdi, rbx; mov esi, 0x100000; mov eax, 11; syscall
.Lso_sp_fail:
    xor eax, eax
    pop r14; pop r13; pop r12; pop rbx; ret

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
    mov rdi, rbx; mov esi, 0x100000; mov eax, 11; syscall # SYS_munmap
    pop rax
    pop rbx
    ret

# Atomics
.Lso_anew:
    push rsi
    xor edi, edi; mov esi, 4096; mov edx, 3; mov r10d, 0x22; mov r8, -1; xor r9d, r9d
    mov eax, 9; syscall
    pop rdx
    test rax, rax; jle .Lso_ret0
    mov qword ptr [rax], rdx
    ret
.Lso_aload:
    mfence
    mov rax, qword ptr [rsi]
    ret
.Lso_astore:
    mov rax, rdx
    xchg qword ptr [rsi], rax
    ret
.Lso_aadd:
    mov rax, rdx
    lock xadd qword ptr [rsi], rax
    ret
.Lso_acas:
    mov rax, rdx
    lock cmpxchg qword ptr [rsi], rcx
    sete al
    movzx eax, al
    ret
.Lso_free4k:
    test rsi, rsi; jz .Lso_ret0
    mov rdi, rsi; mov esi, 4096; mov eax, 11; syscall
    ret

# Futex Mutex (Drepper 3-state: 0=free, 1=locked, 2=contended)
.Lso_mnew:
    xor edi, edi; mov esi, 4096; mov edx, 3; mov r10d, 0x22; mov r8, -1; xor r9d, r9d
    mov eax, 9; syscall
    test rax, rax; jle .Lso_ret0
    ret
.Lso_mlock:
    xor eax, eax
    mov ecx, 1
    lock cmpxchg dword ptr [rsi], ecx
    je .Lso_ret0
    push rbx
    mov rbx, rsi
    cmp eax, 2; je 2f
1:  mov eax, 2
    xchg dword ptr [rbx], eax
    test eax, eax; jz 3f
2:  mov rdi, rbx; xor esi, esi; mov edx, 2; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 202; syscall                   # FUTEX_WAIT(m, 2)
    jmp 1b
3:  pop rbx
    ret
.Lso_munlock:
    mov eax, -1
    lock xadd dword ptr [rsi], eax
    cmp eax, 1; je .Lso_ret0
    mov dword ptr [rsi], 0
    mov rdi, rsi; mov esi, 1; mov edx, 1; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 202; syscall                   # FUTEX_WAKE(m, 1)
    ret

# Bounded MPMC Channel:
# [0]=u32 lock, [4]=u32 closed, [8]=u32 ne_seq, [12]=u32 nf_seq,
# [16]=cap, [24]=len, [32]=head, [40]=tail, [48]=mapped, [64..]=i64 ring[cap]
.Lso_cnew:
    cmp rsi, 1; jge 1f
    mov esi, 1
1:  mov rax, rsi
    shr rax, 60                             # cap * 8 plus rounding must fit a mapping
    jnz .Lso_ret0
    push rsi
    lea rsi, [rsi * 8 + 64 + 4095]
    and rsi, -4096
    push rsi                                # mapped
    xor edi, edi; mov edx, 3; mov r10d, 0x22; mov r8, -1; xor r9d, r9d
    mov eax, 9; syscall
    pop rdx                                 # mapped
    pop rcx                                 # cap
    test rax, rax; jle .Lso_ret0
    mov qword ptr [rax + 16], rcx
    mov qword ptr [rax + 48], rdx
    ret

.Lso_csend:
    # rsi=ch, rdx=val -> rax=1(sent)|0(closed)
    push rbx; push r12
    mov rbx, rsi; mov r12, rdx
1:  mov rsi, rbx; call .Lso_mlock
    cmp dword ptr [rbx + 4], 0; jne 4f      # closed -> return 0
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
    mov rsi, rbx; call .Lso_munlock
    lea rdi, [rbx + 8]; mov esi, 1; mov edx, 1; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 202; syscall                   # wake 1 receiver
    mov eax, 1
    pop r12; pop rbx; ret
3:  mov eax, dword ptr [rbx + 12]           # snapshot nf_seq under lock
    push rax
    mov rsi, rbx; call .Lso_munlock
    pop rdx                                 # expected nf_seq
    lea rdi, [rbx + 12]; xor esi, esi; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 202; syscall                   # FUTEX_WAIT(&nf_seq, seq)
    jmp 1b
4:  mov rsi, rbx; call .Lso_munlock
    xor eax, eax
    pop r12; pop rbx; ret

.Lso_crecv:
    # rsi=ch, rdx=&out_opt -> rax=&out_opt ({tag:u64, val:i64})
    push rbx; push r12; push r13
    mov rbx, rsi; mov r12, rdx
1:  mov rsi, rbx; call .Lso_mlock
    cmp qword ptr [rbx + 24], 0; jz 3f      # empty
    mov rcx, qword ptr [rbx + 32]           # head
    mov r13, qword ptr [rbx + 64 + rcx * 8] # val
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 32], rcx
    dec qword ptr [rbx + 24]                # len--
    inc dword ptr [rbx + 12]                # nf_seq++
    mov rsi, rbx; call .Lso_munlock
    lea rdi, [rbx + 12]; mov esi, 1; mov edx, 1; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 202; syscall                   # wake 1 sender
    mov qword ptr [r12 + 0], 1
    mov qword ptr [r12 + 8], r13
    mov rax, r12
    pop r13; pop r12; pop rbx; ret
3:  cmp dword ptr [rbx + 4], 0; jne 4f      # empty & closed -> null
    mov r13d, dword ptr [rbx + 8]           # snapshot ne_seq under lock
    mov rsi, rbx; call .Lso_munlock
    lea rdi, [rbx + 8]; xor esi, esi; mov edx, r13d; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 202; syscall                   # FUTEX_WAIT(&ne_seq, seq)
    jmp 1b
4:  mov rsi, rbx; call .Lso_munlock
    mov qword ptr [r12 + 0], 0
    mov qword ptr [r12 + 8], 0
    mov rax, r12
    pop r13; pop r12; pop rbx; ret

.Lso_cclose:
    push rbx
    mov rbx, rsi
    mov rsi, rbx; call .Lso_mlock
    mov dword ptr [rbx + 4], 1
    inc dword ptr [rbx + 8]
    inc dword ptr [rbx + 12]
    mov rsi, rbx; call .Lso_munlock
    lea rdi, [rbx + 8]; mov esi, 1; mov edx, 0x7FFFFFFF; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 202; syscall
    lea rdi, [rbx + 12]; mov esi, 1; mov edx, 0x7FFFFFFF; xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 202; syscall
    pop rbx
    ret

.Lso_cfree:
    test rsi, rsi; jz .Lso_ret0
    mov rdi, rsi; mov rsi, qword ptr [rsi + 48]; mov eax, 11; syscall
    ret
.Lso_ret0:
    xor eax, eax
    ret
.Lrt_sync_op_end:

# --- macOS x86_64 Concurrency Helper ("sync": pthread_create/join via dyld bind, __ulock_wait/wake, Atomics, Mutex, MPMC Channel) ---
.Lrt_sync_mac_start:
    cmp edi, 0;  je .Lms_spawn
    cmp edi, 1;  je .Lms_join
    cmp edi, 2;  je .Lms_anew
    cmp edi, 3;  je .Lms_aload
    cmp edi, 4;  je .Lms_astore
    cmp edi, 5;  je .Lms_aadd
    cmp edi, 6;  je .Lms_acas
    cmp edi, 7;  je .Lms_free4k
    cmp edi, 8;  je .Lms_mnew
    cmp edi, 9;  je .Lms_mlock
    cmp edi, 10; je .Lms_munlock
    cmp edi, 11; je .Lms_free4k
    cmp edi, 12; je .Lms_cnew
    cmp edi, 13; je .Lms_csend
    cmp edi, 14; je .Lms_crecv
    cmp edi, 15; je .Lms_cclose
    cmp edi, 16; je .Lms_cfree
    xor eax, eax
    ret

# spawn(rsi=fn_ptr, rdx=arg, rcx=extra_args_ptr_or_0) -> rax=tcb handle (TCB[0]=fn, [8]=arg, [16]=ret, [24]=pthread_t)
.Lms_spawn:
    push rbx; push r12; push r13; push r14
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
    test r14, r14; jz 1f
    mov qword ptr [rbx + 344], 1
    mov rax, qword ptr [r14 + 0];  mov qword ptr [rbx + 352], rax
    mov rax, qword ptr [r14 + 8];  mov qword ptr [rbx + 360], rax
    mov rax, qword ptr [r14 + 16]; mov qword ptr [rbx + 368], rax
    mov rax, qword ptr [r14 + 24]; mov qword ptr [rbx + 376], rax
    mov rax, qword ptr [r14 + 32]; mov qword ptr [rbx + 384], rax
    mov rax, qword ptr [r14 + 40]; mov qword ptr [rbx + 392], rax
1:  lea rdi, [rbx + 24]                     # &tcb.pthread_t
    xor esi, esi                            # attr = NULL
    lea rdx, [rip + .Lms_tramp]             # start_routine
    mov rcx, rbx                            # arg = tcb
    .byte 0xFF, 0x15; .long 0               # call qword ptr [rip + _pthread_create_slot]
.Lms_pcreate_end:
    test eax, eax; jnz .Lms_sp_unmap
    mov rax, rbx
    pop r14; pop r13; pop r12; pop rbx; ret
.Lms_tramp:
    push rbx
    mov rbx, rdi
    mov rdi, qword ptr [rbx + 8]
    cmp qword ptr [rbx + 344], 0; je 2f
    mov rdi, qword ptr [rbx + 352]
    mov rsi, qword ptr [rbx + 360]
    mov rdx, qword ptr [rbx + 368]
    mov rcx, qword ptr [rbx + 376]
    mov r8,  qword ptr [rbx + 384]
    mov r9,  qword ptr [rbx + 392]
2:  call qword ptr [rbx + 0]
    mov qword ptr [rbx + 16], rax
    pop rbx
    ret
.Lms_sp_unmap:
    mov rdi, rbx; mov esi, 4096; mov eax, 0x2000049; syscall
.Lms_sp_fail:
    xor eax, eax
    pop r14; pop r13; pop r12; pop rbx; ret

# join(rsi=tcb) -> rax=ret_val
.Lms_join:
    test rsi, rsi; jz .Lms_ret0
    push rbx
    sub rsp, 16
    mov rbx, rsi
    mov rdi, qword ptr [rbx + 24]           # pthread_t
    mov rsi, rsp                            # &retval
    .byte 0xFF, 0x15; .long 0               # call qword ptr [rip + _pthread_join_slot]
.Lms_pjoin_end:
    mov rax, qword ptr [rbx + 16]
    mov qword ptr [rsp], rax
    mov rdi, rbx; mov esi, 4096; mov eax, 0x2000049; syscall # Darwin SYS_munmap
    mov rax, qword ptr [rsp]
    add rsp, 16
    pop rbx
    ret

# Atomics
.Lms_anew:
    push rsi
    xor edi, edi; mov esi, 4096; mov edx, 3; mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
    mov eax, 0x20000C5; syscall
    pop rdx
    jc .Lms_ret0
    mov qword ptr [rax], rdx
    ret
.Lms_aload:
    mfence
    mov rax, qword ptr [rsi]
    ret
.Lms_astore:
    mov rax, rdx
    xchg qword ptr [rsi], rax
    ret
.Lms_aadd:
    mov rax, rdx
    lock xadd qword ptr [rsi], rax
    ret
.Lms_acas:
    mov rax, rdx
    lock cmpxchg qword ptr [rsi], rcx
    sete al
    movzx eax, al
    ret
.Lms_free4k:
    test rsi, rsi; jz .Lms_ret0
    mov rdi, rsi; mov esi, 4096; mov eax, 0x2000049; syscall
    ret

# __ulock_wait / __ulock_wake Mutex (Drepper 3-state: 0=free, 1=locked, 2=contended)
.Lms_mnew:
    xor edi, edi; mov esi, 4096; mov edx, 3; mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
    mov eax, 0x20000C5; syscall
    jc .Lms_ret0
    ret
.Lms_mlock:
    xor eax, eax
    mov ecx, 1
    lock cmpxchg dword ptr [rsi], ecx
    je .Lms_ret0
    push rbx
    mov rbx, rsi
    cmp eax, 2; je 2f
1:  mov eax, 2
    xchg dword ptr [rbx], eax
    test eax, eax; jz 3f
2:  mov edi, 0x01000001; mov rsi, rbx; mov edx, 2; xor r10d, r10d
    mov eax, 0x2000203; syscall             # Darwin __ulock_wait(m, 2)
    jmp 1b
3:  pop rbx
    ret
.Lms_munlock:
    mov eax, -1
    lock xadd dword ptr [rsi], eax
    cmp eax, 1; je .Lms_ret0
    mov dword ptr [rsi], 0
    mov edi, 0x01000001; xor edx, edx
    mov eax, 0x2000204; syscall             # Darwin __ulock_wake(m, 1)
    ret

# Bounded MPMC Channel (same layout as Linux)
.Lms_cnew:
    cmp rsi, 1; jge 1f
    mov esi, 1
1:  push rsi
    lea rsi, [rsi * 8 + 64 + 4095]
    and rsi, -4096
    push rsi
    xor edi, edi; mov edx, 3; mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
    mov eax, 0x20000C5; syscall
    pop rdx
    pop rcx
    jc .Lms_ret0
    mov qword ptr [rax + 16], rcx
    mov qword ptr [rax + 48], rdx
    ret

.Lms_csend:
    push rbx; push r12
    mov rbx, rsi; mov r12, rdx
1:  mov rsi, rbx; call .Lms_mlock
    cmp dword ptr [rbx + 4], 0; jne 4f
    mov rax, qword ptr [rbx + 24]
    cmp rax, qword ptr [rbx + 16]; jae 3f
    mov rcx, qword ptr [rbx + 40]
    mov qword ptr [rbx + 64 + rcx * 8], r12
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 40], rcx
    inc qword ptr [rbx + 24]
    inc dword ptr [rbx + 8]
    mov rsi, rbx; call .Lms_munlock
    mov edi, 0x01000001; lea rsi, [rbx + 8]; xor edx, edx
    mov eax, 0x2000204; syscall
    mov eax, 1
    pop r12; pop rbx; ret
3:  mov eax, dword ptr [rbx + 12]
    push rax
    mov rsi, rbx; call .Lms_munlock
    pop rdx
    mov edi, 0x01000001; lea rsi, [rbx + 12]; xor r10d, r10d
    mov eax, 0x2000203; syscall
    jmp 1b
4:  mov rsi, rbx; call .Lms_munlock
    xor eax, eax
    pop r12; pop rbx; ret

.Lms_crecv:
    push rbx; push r12; push r13
    mov rbx, rsi; mov r12, rdx
1:  mov rsi, rbx; call .Lms_mlock
    cmp qword ptr [rbx + 24], 0; jz 3f
    mov rcx, qword ptr [rbx + 32]
    mov r13, qword ptr [rbx + 64 + rcx * 8]
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 32], rcx
    dec qword ptr [rbx + 24]
    inc dword ptr [rbx + 12]
    mov rsi, rbx; call .Lms_munlock
    mov edi, 0x01000001; lea rsi, [rbx + 12]; xor edx, edx
    mov eax, 0x2000204; syscall
    mov qword ptr [r12 + 0], 1
    mov qword ptr [r12 + 8], r13
    mov rax, r12
    pop r13; pop r12; pop rbx; ret
3:  cmp dword ptr [rbx + 4], 0; jne 4f
    mov r13d, dword ptr [rbx + 8]
    mov rsi, rbx; call .Lms_munlock
    mov edi, 0x01000001; lea rsi, [rbx + 8]; mov edx, r13d; xor r10d, r10d
    mov eax, 0x2000203; syscall
    jmp 1b
4:  mov rsi, rbx; call .Lms_munlock
    mov qword ptr [r12 + 0], 0
    mov qword ptr [r12 + 8], 0
    mov rax, r12
    pop r13; pop r12; pop rbx; ret

.Lms_cclose:
    push rbx
    mov rbx, rsi
    mov rsi, rbx; call .Lms_mlock
    mov dword ptr [rbx + 4], 1
    inc dword ptr [rbx + 8]
    inc dword ptr [rbx + 12]
    mov rsi, rbx; call .Lms_munlock
    mov edi, 0x01000101; lea rsi, [rbx + 8]; xor edx, edx
    mov eax, 0x2000204; syscall
    mov edi, 0x01000101; lea rsi, [rbx + 12]; xor edx, edx
    mov eax, 0x2000204; syscall
    pop rbx
    ret

.Lms_cfree:
    test rsi, rsi; jz .Lms_ret0
    mov rdi, rsi; mov rsi, qword ptr [rsi + 48]; mov eax, 0x2000049; syscall
    ret
.Lms_ret0:
    xor eax, eax
    ret
.Lrt_sync_mac_end:

# --- Windows x86_64 Concurrency Helper ("sync": CreateThread, CreateEventA, Atomics, Mutex, Bounded MPMC Channel) ---
# Internal ABI: edi=op, rsi=a1, rdx=a2, rcx=a3 -> rax. Win32 IAT calls use MS x64 (rcx,rdx,r8,r9 + 32B shadow).
.Lrt_sync_win_start:
    cmp edi, 0;  je .Lws_spawn
    cmp edi, 1;  je .Lws_join
    cmp edi, 2;  je .Lws_anew
    cmp edi, 3;  je .Lws_aload
    cmp edi, 4;  je .Lws_astore
    cmp edi, 5;  je .Lws_aadd
    cmp edi, 6;  je .Lws_acas
    cmp edi, 7;  je .Lws_afree
    cmp edi, 8;  je .Lws_mnew
    cmp edi, 9;  je .Lws_mlock
    cmp edi, 10; je .Lws_munlock
    cmp edi, 11; je .Lws_mfree
    cmp edi, 12; je .Lws_cnew
    cmp edi, 13; je .Lws_csend
    cmp edi, 14; je .Lws_crecv
    cmp edi, 15; je .Lws_cclose
    cmp edi, 16; je .Lws_cfree
    xor eax, eax
    ret

# spawn(rsi=fn_ptr, rdx=arg, rcx=extra_args_ptr_or_0) -> rax=tcb ([0]=fn, [8]=arg, [16]=ret, [24]=hThread)
.Lws_spawn:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    and rsp, -16
    sub rsp, 48                             # 32B shadow + 16B stack args (rsp % 16 == 0)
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
    test r14, r14; jz 1f
    mov qword ptr [rbx + 344], 1
    mov rax, qword ptr [r14 + 0];  mov qword ptr [rbx + 352], rax
    mov rax, qword ptr [r14 + 8];  mov qword ptr [rbx + 360], rax
    mov rax, qword ptr [r14 + 16]; mov qword ptr [rbx + 368], rax
    mov rax, qword ptr [r14 + 24]; mov qword ptr [rbx + 376], rax
    mov rax, qword ptr [r14 + 32]; mov qword ptr [rbx + 384], rax
    mov rax, qword ptr [r14 + 40]; mov qword ptr [rbx + 392], rax
1:  xor ecx, ecx                            # lpThreadAttributes
    xor edx, edx                            # dwStackSize (default)
    lea r8, [rip + .Lws_tramp]              # lpStartAddress
    mov r9, rbx                             # lpParameter
    mov qword ptr [rsp + 32], 0             # dwCreationFlags
    mov qword ptr [rsp + 40], 0             # lpThreadId
    .byte 0xFF, 0x15; .long 0               # CreateThread
.Lws_p_ct:
    test rax, rax; jz .Lws_sp_free
    mov qword ptr [rbx + 24], rax
    mov rax, rbx
    lea rsp, [rbp - 32]; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret
.Lws_tramp:
    push rbp; mov rbp, rsp
    push rbx; push rdi; push rsi
    and rsp, -16
    mov rbx, rcx                            # MS x64 arg1 = tcb
    mov rdi, qword ptr [rbx + 8]            # Luma internal ABI arg1 = arg
    cmp qword ptr [rbx + 344], 0; je 2f
    mov rdi, qword ptr [rbx + 352]
    mov rsi, qword ptr [rbx + 360]
    mov rdx, qword ptr [rbx + 368]
    mov rcx, qword ptr [rbx + 376]
    mov r8,  qword ptr [rbx + 384]
    mov r9,  qword ptr [rbx + 392]
2:  call qword ptr [rbx + 0]
    mov qword ptr [rbx + 16], rax
    xor eax, eax
    lea rsp, [rbp - 24]; pop rsi; pop rdi; pop rbx; pop rbp; ret
.Lws_sp_free:
    mov rcx, rbx; xor edx, edx; mov r8d, 0x8000
    .byte 0xFF, 0x15; .long 0               # VirtualFree
.Lws_p_vf1:
.Lws_sp_fail:
    xor eax, eax
    lea rsp, [rbp - 32]; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# join(rsi=tcb) -> rax=ret_val
.Lws_join:
    test rsi, rsi; jz .Lws_ret0
    push rbp; mov rbp, rsp
    push rbx; push r12
    and rsp, -16; sub rsp, 32
    mov rbx, rsi
    mov rcx, qword ptr [rbx + 24]; mov edx, 0xFFFFFFFF
    .byte 0xFF, 0x15; .long 0               # WaitForSingleObject
.Lws_p_wf1:
    mov rcx, qword ptr [rbx + 24]
    .byte 0xFF, 0x15; .long 0               # CloseHandle
.Lws_p_ch1:
    mov r12, qword ptr [rbx + 16]
    mov rcx, rbx; xor edx, edx; mov r8d, 0x8000
    .byte 0xFF, 0x15; .long 0               # VirtualFree
.Lws_p_vf2:
    mov rax, r12
    lea rsp, [rbp - 16]; pop r12; pop rbx; pop rbp; ret

# Atomics
.Lws_anew:
    push rbp; mov rbp, rsp
    push rbx; and rsp, -16; sub rsp, 32
    mov rbx, rsi
    xor ecx, ecx; mov edx, 4096; mov r8d, 0x3000; mov r9d, 4
    .byte 0xFF, 0x15; .long 0               # VirtualAlloc
.Lws_p_va2:
    test rax, rax; jz 1f
    mov qword ptr [rax], rbx
1:  lea rsp, [rbp - 8]; pop rbx; pop rbp; ret
.Lws_aload:
    mfence
    mov rax, qword ptr [rsi]
    ret
.Lws_astore:
    mov rax, rdx
    xchg qword ptr [rsi], rax
    ret
.Lws_aadd:
    mov rax, rdx
    lock xadd qword ptr [rsi], rax
    ret
.Lws_acas:
    mov rax, rdx
    lock cmpxchg qword ptr [rsi], rcx
    sete al
    movzx eax, al
    ret
.Lws_afree:
    test rsi, rsi; jz .Lws_ret0
    push rbp; mov rbp, rsp
    and rsp, -16; sub rsp, 32
    mov rcx, rsi; xor edx, edx; mov r8d, 0x8000
    .byte 0xFF, 0x15; .long 0               # VirtualFree
.Lws_p_vf3:
    mov rsp, rbp; pop rbp; xor eax, eax; ret

# Mutex: [0]=u32 state (0/1/2), [8]=hEvent (auto-reset)
.Lws_mnew:
    push rbp; mov rbp, rsp
    push rbx; and rsp, -16; sub rsp, 32
    xor ecx, ecx; mov edx, 4096; mov r8d, 0x3000; mov r9d, 4
    .byte 0xFF, 0x15; .long 0               # VirtualAlloc
.Lws_p_va3:
    test rax, rax; jz 1f
    mov rbx, rax
    xor ecx, ecx; xor edx, edx; xor r8d, r8d; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0               # CreateEventA(NULL, 0, 0, NULL)
.Lws_p_ce1:
    mov qword ptr [rbx + 8], rax
    mov rax, rbx
1:  lea rsp, [rbp - 8]; pop rbx; pop rbp; ret
.Lws_mlock:
    xor eax, eax
    mov ecx, 1
    lock cmpxchg dword ptr [rsi], ecx
    je .Lws_ret0
    push rbp; mov rbp, rsp
    push rbx; and rsp, -16; sub rsp, 32
    mov rbx, rsi
1:  mov eax, 2
    xchg dword ptr [rbx], eax
    test eax, eax; jz 2f
    mov rcx, qword ptr [rbx + 8]; mov edx, 0xFFFFFFFF
    .byte 0xFF, 0x15; .long 0               # WaitForSingleObject
.Lws_p_wf2:
    jmp 1b
2:  lea rsp, [rbp - 8]; pop rbx; pop rbp; ret
.Lws_munlock:
    mov eax, -1
    lock xadd dword ptr [rsi], eax
    cmp eax, 1; je .Lws_ret0
    mov dword ptr [rsi], 0
    push rbp; mov rbp, rsp
    and rsp, -16; sub rsp, 32
    mov rcx, qword ptr [rsi + 8]
    .byte 0xFF, 0x15; .long 0               # SetEvent
.Lws_p_se1:
    mov rsp, rbp; pop rbp; xor eax, eax; ret
.Lws_mfree:
    test rsi, rsi; jz .Lws_ret0
    push rbp; mov rbp, rsp
    push rbx; and rsp, -16; sub rsp, 32
    mov rbx, rsi
    mov rcx, qword ptr [rbx + 8]
    test rcx, rcx; jz 1f
    .byte 0xFF, 0x15; .long 0               # CloseHandle
.Lws_p_ch2:
1:  mov rcx, rbx; xor edx, edx; mov r8d, 0x8000
    .byte 0xFF, 0x15; .long 0               # VirtualFree
.Lws_p_vf4:
    lea rsp, [rbp - 8]; pop rbx; pop rbp; xor eax, eax; ret

# Bounded MPMC Channel:
# [0]=u32 lock, [4]=u32 closed, [8]=hMutexEvt(auto), [16]=cap, [24]=len, [32]=head, [40]=tail,
# [48]=hNotEmpty(manual,0), [56]=hNotFull(manual,1), [64..]=i64 ring[cap]
.Lws_cnew:
    push rbp; mov rbp, rsp
    push rbx; push r12; and rsp, -16; sub rsp, 32
    cmp rsi, 1; jge 1f
    mov esi, 1
1:  mov r12, rsi                            # cap
    lea rdx, [rsi * 8 + 64 + 4095]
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
    mov qword ptr [rbx + 8], rax
    xor ecx, ecx; mov edx, 1; xor r8d, r8d; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0               # CreateEventA (notEmpty, manual, 0)
.Lws_p_ce3:
    mov qword ptr [rbx + 48], rax
    xor ecx, ecx; mov edx, 1; mov r8d, 1; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0               # CreateEventA (notFull, manual, 1)
.Lws_p_ce4:
    mov qword ptr [rbx + 56], rax
    mov rax, rbx
2:  lea rsp, [rbp - 16]; pop r12; pop rbx; pop rbp; ret

.Lws_csend:
    push rbp; mov rbp, rsp
    push rbx; push r12; and rsp, -16; sub rsp, 32
    mov rbx, rsi; mov r12, rdx
1:  mov rsi, rbx; call .Lws_mlock
    cmp dword ptr [rbx + 4], 0; jne 4f
    mov rax, qword ptr [rbx + 24]
    cmp rax, qword ptr [rbx + 16]; jae 3f
    mov rcx, qword ptr [rbx + 40]
    mov qword ptr [rbx + 64 + rcx * 8], r12
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 40], rcx
    inc qword ptr [rbx + 24]
    mov rcx, qword ptr [rbx + 48]
    .byte 0xFF, 0x15; .long 0               # SetEvent(notEmpty) under lock
.Lws_p_se2:
    mov rsi, rbx; call .Lws_munlock
    mov eax, 1
    lea rsp, [rbp - 16]; pop r12; pop rbx; pop rbp; ret
3:  mov rcx, qword ptr [rbx + 56]
    .byte 0xFF, 0x15; .long 0               # ResetEvent(notFull) under lock
.Lws_p_re1:
    mov rsi, rbx; call .Lws_munlock
    mov rcx, qword ptr [rbx + 56]; mov edx, 0xFFFFFFFF
    .byte 0xFF, 0x15; .long 0               # WaitForSingleObject(notFull)
.Lws_p_wf3:
    jmp 1b
4:  mov rsi, rbx; call .Lws_munlock
    xor eax, eax
    lea rsp, [rbp - 16]; pop r12; pop rbx; pop rbp; ret

.Lws_crecv:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; and rsp, -16; sub rsp, 32
    mov rbx, rsi; mov r12, rdx
1:  mov rsi, rbx; call .Lws_mlock
    cmp qword ptr [rbx + 24], 0; jz 3f
    mov rcx, qword ptr [rbx + 32]
    mov r13, qword ptr [rbx + 64 + rcx * 8]
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 32], rcx
    dec qword ptr [rbx + 24]
    mov rcx, qword ptr [rbx + 56]
    .byte 0xFF, 0x15; .long 0               # SetEvent(notFull) under lock
.Lws_p_se3:
    mov rsi, rbx; call .Lws_munlock
    mov qword ptr [r12 + 0], 1
    mov qword ptr [r12 + 8], r13
    mov rax, r12
    lea rsp, [rbp - 24]; pop r13; pop r12; pop rbx; pop rbp; ret
3:  cmp dword ptr [rbx + 4], 0; jne 4f
    mov rcx, qword ptr [rbx + 48]
    .byte 0xFF, 0x15; .long 0               # ResetEvent(notEmpty) under lock
.Lws_p_re2:
    mov rsi, rbx; call .Lws_munlock
    mov rcx, qword ptr [rbx + 48]; mov edx, 0xFFFFFFFF
    .byte 0xFF, 0x15; .long 0               # WaitForSingleObject(notEmpty)
.Lws_p_wf4:
    jmp 1b
4:  mov rsi, rbx; call .Lws_munlock
    mov qword ptr [r12 + 0], 0
    mov qword ptr [r12 + 8], 0
    mov rax, r12
    lea rsp, [rbp - 24]; pop r13; pop r12; pop rbx; pop rbp; ret

.Lws_cclose:
    push rbp; mov rbp, rsp
    push rbx; and rsp, -16; sub rsp, 32
    mov rbx, rsi
    mov rsi, rbx; call .Lws_mlock
    mov dword ptr [rbx + 4], 1
    mov rcx, qword ptr [rbx + 48]
    .byte 0xFF, 0x15; .long 0               # SetEvent(notEmpty)
.Lws_p_se4:
    mov rcx, qword ptr [rbx + 56]
    .byte 0xFF, 0x15; .long 0               # SetEvent(notFull)
.Lws_p_se5:
    mov rsi, rbx; call .Lws_munlock
    lea rsp, [rbp - 8]; pop rbx; pop rbp; ret

.Lws_cfree:
    test rsi, rsi; jz .Lws_ret0
    push rbp; mov rbp, rsp
    push rbx; and rsp, -16; sub rsp, 32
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
    lea rsp, [rbp - 8]; pop rbx; pop rbp; xor eax, eax; ret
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
    call .Lmth_trunc_fn
    movq rax, xmm0
    ret
.Lmth_floor:
    movapd xmm4, xmm0
    call .Lmth_trunc_fn
    ucomisd xmm0, xmm4
    jbe 1f
    subsd xmm0, qword ptr [rip + .Lmth_one]
1:  movq rax, xmm0
    ret
.Lmth_ceil:
    movapd xmm4, xmm0
    call .Lmth_trunc_fn
    ucomisd xmm0, xmm4
    jae 1f
    addsd xmm0, qword ptr [rip + .Lmth_one]
1:  movq rax, xmm0
    ret
.Lmth_round:
    movsd xmm2, qword ptr [rip + .Lmth_half]
    movq rax, xmm0
    test rax, rax
    jns 1f
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm2, xmm7
1:  addsd xmm0, xmm2
    call .Lmth_trunc_fn
    movq rax, xmm0
    ret
.Lmth_fmod:
    movapd xmm4, xmm0
    divsd xmm0, xmm1
    call .Lmth_trunc_fn
    mulsd xmm0, xmm1
    subsd xmm4, xmm0
    movq rax, xmm4
    ret

# Internal sincos(xmm0) -> xmm0=sin, xmm1=cos (Cody-Waite, clobbers rax,rcx,rdx,xmm2..xmm6)
.Lmth_sincos_fn:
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
    movapd xmm3, xmm2
    mulsd xmm3, qword ptr [rip + .Lmth_pi2_hi]
    subsd xmm0, xmm3
    mulsd xmm2, qword ptr [rip + .Lmth_pi2_lo]
    subsd xmm0, xmm2                        # r
    movapd xmm2, xmm0
    mulsd xmm2, xmm0                        # r2
    # sin poly: s = 1 - r2*c*s
    movsd xmm3, qword ptr [rip + .Lmth_one] # s = 1
    lea rax, [rip + .Lmth_sin_c]
    mov edx, 6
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
    mov edx, 7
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
    add rcx, 1023
    shl rcx, 52
    movq xmm3, rcx
    mulsd xmm2, xmm3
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
    xorpd xmm0, xmm0; ret
.Lmth_exp:
    call .Lmth_exp_fn
    movq rax, xmm0; ret

# Internal ln(xmm0) -> xmm0
.Lmth_ln_fn:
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
    mulsd xmm4, qword ptr [rip + .Lmth_two] # 2*t*p
    cvtsi2sd xmm5, rcx
    mulsd xmm5, qword ptr [rip + .Lmth_ln2]
    addsd xmm4, xmm5
    movapd xmm0, xmm4; ret
.Lln_nan:
    movq xmm0, qword ptr [rip + .Lmth_qnan]; ret
.Lln_ninf:
    movq xmm0, qword ptr [rip + .Lmth_ninf]; ret
.Lln_pinf:
    movq xmm0, qword ptr [rip + .Lmth_pinf]; ret
.Lmth_ln:
    call .Lmth_ln_fn
    movq rax, xmm0; ret
.Lmth_log2:
    call .Lmth_ln_fn
    mulsd xmm0, qword ptr [rip + .Lmth_inv_ln2]
    movq rax, xmm0; ret
.Lmth_log10:
    call .Lmth_ln_fn
    mulsd xmm0, qword ptr [rip + .Lmth_inv_ln10]
    movq rax, xmm0; ret

# pow(xmm0=x, xmm1=y)
.Lmth_pow:
    xorpd xmm2, xmm2
    ucomisd xmm1, xmm2
    jp 1f
    jne 1f
    movsd xmm0, qword ptr [rip + .Lmth_one]
    movq rax, xmm0; ret
1:  ucomisd xmm0, xmm2
    jp 2f
    jne 2f
    ucomisd xmm1, xmm2
    ja .Lpow_zero
    mov rax, qword ptr [rip + .Lmth_pinf]; ret
.Lpow_zero:
    xor eax, eax; ret
2:  ucomisd xmm0, xmm2
    ja .Lpow_pos
    # x < 0: check if y is integer
    movapd xmm5, xmm0                       # save x
    movapd xmm0, xmm1
    call .Lmth_trunc_fn
    ucomisd xmm0, xmm1
    jne .Lpow_nan
    cvttsd2si r8, xmm1                      # save parity in r8
    movapd xmm0, xmm5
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
    mov edx, 11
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

# atan2(xmm0=y, xmm1=x)
.Lmth_atan2_fn:
    xorpd xmm2, xmm2
    ucomisd xmm1, xmm2
    jp .Lat2_nan
    ja .Lat2_x_pos
    jb .Lat2_x_neg
    ucomisd xmm0, xmm2
    ja .Lat2_pos_pi2
    jb .Lat2_neg_pi2
    xorpd xmm0, xmm0; ret
.Lat2_x_pos:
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
.Lat2_pos_pi2:
    movsd xmm0, qword ptr [rip + .Lmth_pi_2]; ret
.Lat2_neg_pi2:
    movsd xmm0, qword ptr [rip + .Lmth_pi_2]
    movsd xmm7, qword ptr [rip + .Lmth_sign]; xorpd xmm0, xmm7; ret
.Lat2_nan:
    movsd xmm0, qword ptr [rip + .Lmth_qnan]; ret
.Lmth_atan2:
    call .Lmth_atan2_fn
    movq rax, xmm0; ret

# asin(xmm0=x) = atan2(x, sqrt(1 - x*x))
.Lmth_asin:
    movapd xmm1, xmm0
    mulsd xmm1, xmm0
    movsd xmm2, qword ptr [rip + .Lmth_one]
    subsd xmm2, xmm1
    sqrtsd xmm1, xmm2
    call .Lmth_atan2_fn
    movq rax, xmm0; ret
# acos(xmm0=x) = atan2(sqrt(1 - x*x), x)
.Lmth_acos:
    movapd xmm1, xmm0
    movapd xmm2, xmm0
    mulsd xmm2, xmm0
    movsd xmm0, qword ptr [rip + .Lmth_one]
    subsd xmm0, xmm2
    sqrtsd xmm0, xmm0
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
.Lmth_pi_6:     .quad 0x3FE0C152382D7365
.Lmth_pi2_hi:   .quad 0x3FF921FB54400000
.Lmth_pi2_lo:   .quad 0x3DD0B4611A626331
.Lmth_inv_pi2:  .quad 0x3FE45F306DC9C883
.Lmth_ln2_hi:   .quad 0x3FE62E42FEFA0000
.Lmth_ln2_lo:   .quad 0x3D7CF78000000000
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
    .quad 0x3F7A41A41A41A41A, 0x3F829E4129E4129E, 0x3F8C71C71C71C71C
    .quad 0x3F98618618618618, 0x3FA999999999999A, 0x3FC5555555555555
.Lmth_cos_c:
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
