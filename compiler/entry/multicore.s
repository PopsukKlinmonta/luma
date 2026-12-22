# compiler/entry/multicore.s - Default Multi-Core Detection & Worker Threads
# Luma enables multi-core compilation and SMP execution by default unless
# disabled via `--single-core` / `-j 1` or `@single_core` in source code.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.section .text

# multicore_detect() -> stores host logical CPU count in g_cpu_count
.global multicore_detect
multicore_detect:
    push rbp
    mov rbp, rsp
    sub rsp, 128            # 128-byte cpu_set_t mask (up to 1024 CPUs)

    # Zero mask buffer
    lea rdi, [rbp - 128]
    mov esi, 128
    call mem_zero

    # sched_getaffinity(pid=0, cpusetsize=128, mask)
    xor edi, edi
    mov esi, 128
    lea rdx, [rbp - 128]
    mov eax, SYS_SCHED_GETAFFINITY
    syscall
    test rax, rax
    jle .Lmc_fallback

    # Count set bits across rax returned bytes (portable loop, no popcnt ISA req)
    xor r8d, r8d            # cpu count
    xor ecx, ecx            # byte idx
.Lmc_byte_loop:
    cmp rcx, rax
    jae .Lmc_done
    movzx edx, byte ptr [rbp - 128 + rcx]
.Lmc_bit_loop:
    test edx, edx
    jz .Lmc_next_byte
    mov r9d, edx
    and r9d, 1
    add r8, r9
    shr edx, 1
    jmp .Lmc_bit_loop
.Lmc_next_byte:
    inc rcx
    jmp .Lmc_byte_loop

.Lmc_done:
    test r8, r8
    jz .Lmc_fallback
    mov qword ptr [rip + g_cpu_count], r8
    leave
    ret

.Lmc_fallback:
    mov qword ptr [rip + g_cpu_count], 1
    leave
    ret

# multicore_spawn_and_join(rdi=fn_ptr, rsi=arg) -> runs fn(arg) on a Linux
# worker thread via clone(CLONE_VM|CLONE_FS|CLONE_FILES|CLONE_SIGHAND|CLONE_THREAD)
# and waits via futex if g_single_core == 0 and g_cpu_count > 1;
# otherwise executes inline on the calling core.
.global multicore_spawn_and_join
multicore_spawn_and_join:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13

    mov r12, rdi            # fn_ptr
    mov r13, rsi            # arg

    # Respect --single-core or @single_core or single-core host
    cmp qword ptr [rip + g_single_core], 0
    jne .Lmc_inline
    cmp qword ptr [rip + g_cpu_count], 1
    jle .Lmc_inline

    # Allocate 64 KiB thread stack via mmap
    mov rdi, 0x10000
    call sys_mmap_anon
    test rax, rax
    js .Lmc_inline
    mov rbx, rax            # stack base

    # Top of stack stores: [top-8]=futex_done(0), [top-16]=arg, [top-24]=fn_ptr
    lea rcx, [rbx + 0x10000]
    mov dword ptr [rcx - 8], 0
    mov qword ptr [rcx - 16], r13
    mov qword ptr [rcx - 24], r12
    lea rsi, [rcx - 32]     # child rsp (16-byte aligned)

    mov edi, CLONE_THREAD_FLAGS
    xor edx, edx            # ptid
    xor r10d, r10d          # ctid
    xor r8d, r8d            # tls
    mov eax, SYS_CLONE
    syscall
    test rax, rax
    js .Lmc_inline
    jnz .Lmc_wait_child

    # --- Worker thread ---
    # rsp is at rcx - 32
    mov r12, qword ptr [rsp + 8]    # fn_ptr
    mov rdi, qword ptr [rsp + 16]   # arg
    lea rbx, [rsp + 24]             # &futex_done
    call r12
    mov dword ptr [rbx], 1
    mov rdi, rbx
    mov esi, FUTEX_WAKE
    mov edx, 1
    xor r10d, r10d
    xor r8d, r8d
    xor r9d, r9d
    mov eax, SYS_FUTEX
    syscall
    # Exit only this thread (SYS_EXIT = 60 exits thread in Linux)
    xor edi, edi
    mov eax, SYS_EXIT
    syscall

.Lmc_wait_child:
    lea r12, [rbx + 0x10000 - 8]    # &futex_done
.Lmc_futex_loop:
    cmp dword ptr [r12], 0
    jne .Lmc_joined
    mov rdi, r12
    mov esi, FUTEX_WAIT
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    xor r9d, r9d
    mov eax, SYS_FUTEX
    syscall
    jmp .Lmc_futex_loop

.Lmc_joined:
    xor eax, eax
    jmp .Lmc_ret

.Lmc_inline:
    mov rdi, r13
    call r12
    xor eax, eax

.Lmc_ret:
    pop r13
    pop r12
    pop rbx
    leave
    ret
