# compiler/common/sys.s - Pure Linux x86_64 Syscall Wrappers (Zero libc)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT

# Linux x86_64 process entrypoint: [rsp]=argc, [rsp+8]=argv, envp follows argv's NULL
.global _start
_start:
    mov rdi, qword ptr [rsp]
    lea rsi, [rsp + 8]
    lea rdx, [rsi + rdi * 8 + 8]
    and rsp, -16
    jmp luma_entry

# sys_default_target() -> rax (default host target on Linux x86_64)
.global sys_default_target
sys_default_target:
    mov eax, TARGET_X86_64
    ret

# sys_is_runnable_target(rdi=target) -> eax (1 if runnable directly on this host)
.global sys_is_runnable_target
sys_is_runnable_target:
    xor eax, eax
    cmp rdi, TARGET_X86_64
    sete al
    ret

# sys_stat_dev_ino(rdi=path, rsi=out_16B) -> rax (0 ok, <0 err)
# Writes 64-bit st_dev at [rsi+0] and 64-bit st_ino at [rsi+8].
.global sys_stat_dev_ino
sys_stat_dev_ino:
    push rbp
    mov rbp, rsp
    sub rsp, 160
    push rbx
    mov rbx, rsi
    lea rsi, [rbp - 160]
    mov eax, 4                  # SYS_STAT
    syscall
    test rax, rax
    js 1f
    mov rcx, qword ptr [rbp - 160]
    mov qword ptr [rbx], rcx
    mov rcx, qword ptr [rbp - 160 + 8]
    mov qword ptr [rbx + 8], rcx
    xor eax, eax
1:  pop rbx
    leave
    ret

# sys_write(rdi=fd, rsi=buf, rdx=len) -> rax
.global sys_write
sys_write:
    mov eax, SYS_WRITE
    syscall
    ret

# sys_read(rdi=fd, rsi=buf, rdx=len) -> rax
.global sys_read
sys_read:
    mov eax, SYS_READ
    syscall
    ret

# sys_open(rdi=path, rsi=flags, rdx=mode) -> rax (fd or -errno)
.global sys_open
sys_open:
    mov eax, SYS_OPEN
    syscall
    ret

# sys_close(rdi=fd) -> rax
.global sys_close
sys_close:
    mov eax, SYS_CLOSE
    syscall
    ret

# sys_fstat(rdi=fd, rsi=stat_buf) -> rax
.global sys_fstat
sys_fstat:
    mov eax, SYS_FSTAT
    syscall
    ret

# sys_mmap_anon(rdi=size) -> rax (ptr or negative)
.global sys_mmap_anon
sys_mmap_anon:
    mov rsi, rdi
    xor edi, edi
    mov edx, PROT_RW
    mov r10d, MAP_PRIV_ANON
    mov r8, -1
    xor r9d, r9d
    mov eax, SYS_MMAP
    syscall
    ret

# sys_mkdir(rdi=path, rsi=mode) -> rax
.global sys_mkdir
sys_mkdir:
    mov eax, SYS_MKDIR
    syscall
    ret

# sys_chmod(rdi=path, rsi=mode) -> rax
.global sys_chmod
sys_chmod:
    mov eax, SYS_CHMOD
    syscall
    ret

# sys_unlink(rdi=path) -> rax
.global sys_unlink
sys_unlink:
    mov eax, SYS_UNLINK
    syscall
    ret

# sys_exit(rdi=code) -> noreturn (exit_group so worker threads cannot override exit status)
.global sys_exit
sys_exit:
    mov eax, SYS_EXIT_GROUP
    syscall
    ud2

# write_cstr(rdi=fd, rsi=cstr) -> rax
.global write_cstr
write_cstr:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov rdi, rsi
    call cstr_len
    mov rdi, rbx
    mov rsi, r12
    mov rdx, rax
    call sys_write
    pop r12
    pop rbx
    ret

# write_u64(rdi=fd, rsi=value) -> writes decimal representation to fd
.global write_u64
write_u64:
    push rbp
    mov rbp, rsp
    sub rsp, 48
    mov r8, rdi             # fd
    mov rax, rsi            # value
    lea rcx, [rbp - 1]
    mov byte ptr [rcx], 0
    test rax, rax
    jnz .Lwu_loop
    dec rcx
    mov byte ptr [rcx], '0'
    jmp .Lwu_emit
.Lwu_loop:
    xor edx, edx
    mov r9, 10
    div r9
    add dl, '0'
    dec rcx
    mov byte ptr [rcx], dl
    test rax, rax
    jnz .Lwu_loop
.Lwu_emit:
    lea rdx, [rbp - 1]
    sub rdx, rcx
    mov rdi, r8
    mov rsi, rcx
    call sys_write
    leave
    ret

# read_entire_file(rdi=path, rsi=dst_buf, rdx=max_cap) -> rax (bytes read or -1)
.global read_entire_file
read_entire_file:
    push rbp
    mov rbp, rsp
    sub rsp, 192            # stat_buf(144) + locals
    push rbx
    push r12
    push r13
    push r14

    mov r12, rsi            # dst_buf
    mov r13, rdx            # max_cap

    xor esi, esi            # O_RDONLY
    xor edx, edx
    call sys_open
    test rax, rax
    js .Lref_err
    mov rbx, rax            # fd

    mov rdi, rbx
    lea rsi, [rbp - 160]    # struct stat
    call sys_fstat
    test rax, rax
    js .Lref_close_err

    mov r14, qword ptr [rbp - 160 + 48]  # st_size
    cmp r14, r13
    jae .Lref_close_err     # too large (keep 1 byte for NUL)

    xor r13d, r13d          # total read
.Lref_loop:
    cmp r13, r14
    jae .Lref_done
    mov rdi, rbx
    lea rsi, [r12 + r13]
    mov rdx, r14
    sub rdx, r13
    call sys_read
    test rax, rax
    jle .Lref_done
    add r13, rax
    jmp .Lref_loop

.Lref_done:
    mov byte ptr [r12 + r13], 0
    mov rdi, rbx
    call sys_close
    mov rax, r13
    jmp .Lref_ret

.Lref_close_err:
    mov rdi, rbx
    call sys_close
.Lref_err:
    mov rax, -1
.Lref_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# write_entire_file(rdi=path, rsi=buf, rdx=len, rcx=mode) -> rax (0 ok, -1 err)
.global write_entire_file
write_entire_file:
    push rbx
    push r12
    push r13
    mov r12, rsi            # buf
    mov r13, rdx            # len
    mov rdx, rcx            # mode
    mov esi, O_WCT
    call sys_open
    test rax, rax
    js .Lwef_err
    mov rbx, rax            # fd

    xor r10d, r10d          # offset
.Lwef_loop:
    cmp r10, r13
    jae .Lwef_done
    push r10
    mov rdi, rbx
    lea rsi, [r12 + r10]
    mov rdx, r13
    sub rdx, r10
    call sys_write
    pop r10
    test rax, rax
    jle .Lwef_close_err
    add r10, rax
    jmp .Lwef_loop

.Lwef_done:
    mov rdi, rbx
    call sys_close
    xor eax, eax
    jmp .Lwef_ret

.Lwef_close_err:
    mov rdi, rbx
    call sys_close
.Lwef_err:
    mov rax, -1
.Lwef_ret:
    pop r13
    pop r12
    pop rbx
    ret

# run_elf_in_memory(rdi=elf_buf, rsi=elf_len) -> rax (child exit code or -1)
# Uses memfd_create + fork + execveat (zero temp files on disk)
.global run_elf_in_memory
run_elf_in_memory:
    push rbp
    mov rbp, rsp
    sub rsp, 64             # status(4), argv[2](16), path_empty(8)
    push rbx
    push r12
    push r13

    mov r12, rdi            # elf_buf
    mov r13, rsi            # elf_len

    lea rdi, [rip + .Lmemfd_name]
    xor esi, esi            # flags = 0
    mov eax, SYS_MEMFD_CREATE
    syscall
    test rax, rax
    js .Lrem_err
    mov rbx, rax            # memfd

    # Write entire ELF into memfd
    xor r10d, r10d
.Lrem_wloop:
    cmp r10, r13
    jae .Lrem_wdone
    push r10
    mov rdi, rbx
    lea rsi, [r12 + r10]
    mov rdx, r13
    sub rdx, r10
    call sys_write
    pop r10
    test rax, rax
    jle .Lrem_close_err
    add r10, rax
    jmp .Lrem_wloop

.Lrem_wdone:
    mov eax, SYS_FORK
    syscall
    test rax, rax
    js .Lrem_close_err
    jnz .Lrem_parent

    # --- Child process ---
    lea rdi, [rip + .Lmemfd_name]
    mov qword ptr [rbp - 32], rdi
    mov qword ptr [rbp - 24], 0

    mov rdi, rbx            # dirfd = memfd
    lea rsi, [rip + .Lempty_str]
    lea rdx, [rbp - 32]     # argv
    mov r10, qword ptr [rip + g_envp]
    mov r8d, AT_EMPTY_PATH
    mov eax, SYS_EXECVEAT
    syscall
    # If execveat failed, exit 127
    mov edi, 127
    call sys_exit

.Lrem_parent:
    mov r12, rax            # child pid
    mov rdi, rbx
    call sys_close

    mov dword ptr [rbp - 8], 0
    mov rdi, r12            # pid
    lea rsi, [rbp - 8]      # &status
    xor edx, edx            # options
    xor r10d, r10d          # rusage
    mov eax, SYS_WAIT4
    syscall
    test rax, rax
    js .Lrem_err

    mov eax, dword ptr [rbp - 8]
    mov ecx, eax
    and ecx, 0x7F
    jz .Lrem_exited

    # Child was killed by a signal: report it and return 128 + signal (shell convention)
    mov r12d, ecx
    mov edi, STDERR_FD
    lea rsi, [rip + .Lsig_msg]
    call write_cstr
    mov edi, STDERR_FD
    mov esi, r12d
    call write_u64
    lea rsi, [rip + .Lsig_other]
    cmp r12d, 4
    jne 1f
    lea rsi, [rip + .Lsig_ill]
1:  cmp r12d, 6
    jne 2f
    lea rsi, [rip + .Lsig_abrt]
2:  cmp r12d, 7
    jne 3f
    lea rsi, [rip + .Lsig_bus]
3:  cmp r12d, 8
    jne 4f
    lea rsi, [rip + .Lsig_fpe]
4:  cmp r12d, 11
    jne 5f
    lea rsi, [rip + .Lsig_segv]
5:  mov edi, STDERR_FD
    call write_cstr
    lea eax, [r12d + 128]
    jmp .Lrem_ret

.Lrem_exited:
    shr eax, 8
    and eax, 0xFF
    jmp .Lrem_ret

.Lrem_close_err:
    mov rdi, rbx
    call sys_close
.Lrem_err:
    mov rax, -1
.Lrem_ret:
    pop r13
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Lmemfd_name:
    .asciz "luma_run"
.Lempty_str:
    .asciz ""
.Lsig_msg:
    .asciz "error: program terminated by signal "
.Lsig_ill:
    .asciz " (SIGILL: illegal instruction)\n"
.Lsig_abrt:
    .asciz " (SIGABRT: aborted)\n"
.Lsig_bus:
    .asciz " (SIGBUS: bus error)\n"
.Lsig_fpe:
    .asciz " (SIGFPE: integer division by zero or overflow)\n"
.Lsig_segv:
    .asciz " (SIGSEGV: invalid memory access or stack overflow)\n"
.Lsig_other:
    .asciz "\n"
