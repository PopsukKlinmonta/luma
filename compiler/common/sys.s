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

# sys_stat_dev_ino(rdi=path, rsi=out_16B) -> rax (file size or negative error)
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
    mov rax, qword ptr [rbp - 160 + 48]     # st_size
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

# sys_replace_mode(rdi=path) -> permissions of a writable, unaliased regular file.
.global sys_replace_mode
sys_replace_mode:
    sub rsp, 152
    mov rsi, rsp
    mov eax, SYS_LSTAT
    syscall
    test rax, rax; js 1f
    cmp qword ptr [rsp + 16], 1; jne 1f
    mov eax, dword ptr [rsp + 24]
    mov edx, eax
    and edx, 0xf000
    cmp edx, 0x8000; jne 1f
    and eax, 0777
    test eax, 0222; jnz 2f
1:  mov eax, -1
2:  add rsp, 152
    ret

# sys_rename(rdi=temporary path, rsi=destination) -> 0 or negative error.
.global sys_rename
sys_rename:
    mov eax, SYS_RENAME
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

# sys_mprotect_none(rdi=addr, rsi=len) -> rax
.global sys_mprotect_none
sys_mprotect_none:
    xor edx, edx                        # PROT_NONE
    mov eax, SYS_MPROTECT
    syscall
    ret

# .Lai_part(rbx=cur, rdi=cap) -> rax=buf, rbx=cur+cap+ARENA_GUARD
.Lai_part:
    push rbx
    add rbx, rdi
    mov rdi, rbx
    mov rsi, ARENA_GUARD
    call sys_mprotect_none
    add rbx, ARENA_GUARD
    pop rax
    ret

# arena_init() -> rax (0 ok, -1 err)
# Group the reservations on Linux x86-64. Add one buffer size at a
# time so the total may exceed the signed 32-bit displacement limit.
# Place an inaccessible guard page after each buffer.
.global arena_init
arena_init:
    .equ ARENA_FRONT, SRC_BUF_CAP + TOK_BUF_CAP + NODE_BUF_CAP + FN_BUF_CAP + VAR_BUF_CAP + 5 * ARENA_GUARD
    .equ ARENA_BACK, CODE_BUF_CAP + RODATA_BUF_CAP + OUT_BUF_CAP + STR_POOL_CAP + PATCH_BUF_CAP + 5 * ARENA_GUARD
    mov rdi, ARENA_FRONT + ARENA_BACK + VMETA_CAP * 2 + ARENA_GUARD
    call sys_mmap_anon
    test rax, rax; js arena_init_independent
    push rbx
    mov rbx, rax
    mov rdi, SRC_BUF_CAP;    call .Lai_part; mov qword ptr [rip + g_src_buf], rax
    mov rdi, TOK_BUF_CAP;    call .Lai_part; mov qword ptr [rip + g_toks], rax
    mov rdi, NODE_BUF_CAP;   call .Lai_part; mov qword ptr [rip + g_nodes], rax
    mov rdi, FN_BUF_CAP;     call .Lai_part; mov qword ptr [rip + g_fns], rax
    mov rdi, VAR_BUF_CAP;    call .Lai_part; mov qword ptr [rip + g_vars], rax
    mov rdi, CODE_BUF_CAP;   call .Lai_part; mov qword ptr [rip + g_code_buf], rax
    mov rdi, RODATA_BUF_CAP; call .Lai_part; mov qword ptr [rip + g_rodata_buf], rax
    mov rdi, OUT_BUF_CAP;    call .Lai_part; mov qword ptr [rip + g_out_buf], rax
    mov rdi, STR_POOL_CAP;   call .Lai_part; mov qword ptr [rip + g_str_pool], rax
    mov rdi, PATCH_BUF_CAP;  call .Lai_part; mov qword ptr [rip + g_patches], rax
    mov rdi, VMETA_CAP * 2;  call .Lai_part; mov qword ptr [rip + g_var_meta], rax
    pop rbx
    xor eax, eax
    ret

# sys_release_mem(rdi=ptr, rsi=len) -> Linux madvise(MADV_DONTNEED=4)
.global sys_release_mem
sys_release_mem:
    test rdi, rdi; jz 1f
    # Leave a single page for process exit. The arena is no longer read.
    cmp rsi, 4096; jbe 1f
    add rsi, 4095
    and rsi, -4096
    mov edx, 4
    mov eax, 28
    syscall
1:  xor eax, eax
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
    jle .Lref_close_err     # file ended before the size reported by fstat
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

# write_entire_file(rdi=path, rsi=buf, rdx=len, rcx=mode) -> rax (0 ok, negative error)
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
    js .Lwef_ret             # preserve -errno for the build command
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
    mov rdx, qword ptr [rip + g_run_argv]
    test rdx, rdx; jnz 1f
    lea rdx, [rbp - 32]     # isolated test runner
1:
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

# Spawn one of the fixed host tools without a shell.
.global sys_spawn_tar
sys_spawn_tar:
.global sys_spawn_git
sys_spawn_git:
.global sys_spawn_cc
sys_spawn_cc:
    push rbp
    mov rbp, rsp
    sub rsp, 544                        # [rbp-528]: path buf (512B), [rbp-536]: status
    push rbx
    push r12
    push r13
    mov r12, rdi                        # argv

    mov eax, SYS_FORK
    syscall
    test rax, rax
    js .Lscc_err
    jnz .Lscc_parent

    # Child: scan g_envp for "PATH="
    mov r13, qword ptr [rip + g_envp]
    test r13, r13
    jz .Lscc_fallbacks
    mov rax, qword ptr [r12]
    cmp byte ptr [rax], 't'             # only tar takes ambient TAR_OPTIONS
    jne .Lscc_env_loop
    # A user default such as --exclude can silently remove the entire
    # executable. Compact the child's environment in place before exec.
    mov r8, r13
    mov r9, r13
1:  mov rsi, qword ptr [r8]
    add r8, 8
    test rsi, rsi
    jz 2f
    lea rdi, [rip + .Ltar_options]
    mov ecx, 12
    repe cmpsb
    je 1b
    mov rax, qword ptr [r8 - 8]
    mov qword ptr [r9], rax
    add r9, 8
    jmp 1b
2:  mov qword ptr [r9], 0
.Lscc_env_loop:
    mov rbx, qword ptr [r13]
    test rbx, rbx
    jz .Lscc_fallbacks
    cmp dword ptr [rbx], 0x48544150     # "PATH"
    jne .Lscc_env_next
    cmp byte ptr [rbx + 4], '='
    je .Lscc_path_found
.Lscc_env_next:
    add r13, 8
    jmp .Lscc_env_loop

.Lscc_path_found:
    add rbx, 5                          # start of PATH value
.Lscc_dir_loop:
    cmp byte ptr [rbx], 0
    je .Lscc_fallbacks
    lea rdi, [rbp - 528]
    xor ecx, ecx
.Lscc_copy_dir:
    mov al, byte ptr [rbx]
    test al, al
    jz .Lscc_try_dir
    cmp al, ':'
    je .Lscc_try_dir_colon
    cmp ecx, 500
    jae .Lscc_skip_rest
    mov byte ptr [rdi + rcx], al
    inc ecx
    inc rbx
    jmp .Lscc_copy_dir
.Lscc_skip_rest:
    inc rbx
    mov al, byte ptr [rbx]
    test al, al
    jz .Lscc_fallbacks
    cmp al, ':'
    jne .Lscc_skip_rest
    inc rbx
    jmp .Lscc_dir_loop
.Lscc_try_dir_colon:
    inc rbx
.Lscc_try_dir:
    test ecx, ecx
    jz .Lscc_dir_loop
    mov byte ptr [rdi + rcx], '/'
    # argv[0] is the driver's fixed tool name (cc, git, tar or musl-gcc).
    # At most 500 bytes of directory plus "/" and 9 bytes including NUL.
    mov rax, qword ptr [r12]
    lea rdx, [rdi + rcx + 1]
    lea r8, [rbp - 16]
1:  cmp rdx, r8
    jae .Lscc_missing
    mov cl, byte ptr [rax]
    mov byte ptr [rdx], cl
    inc rax
    inc rdx
    test cl, cl
    jnz 1b
    mov rsi, r12
    mov rdx, qword ptr [rip + g_envp]
    mov eax, SYS_EXECVE
    syscall
    jmp .Lscc_dir_loop

.Lscc_fallbacks:
    mov rax, qword ptr [r12]
    cmp byte ptr [rax], 'c'
    jne .Lscc_missing
    lea rdi, [rip + .Lcc_fb1]
    mov rsi, r12
    mov rdx, qword ptr [rip + g_envp]
    mov eax, SYS_EXECVE
    syscall
    lea rdi, [rip + .Lcc_fb2]
    mov rsi, r12
    mov rdx, qword ptr [rip + g_envp]
    mov eax, SYS_EXECVE
    syscall
.Lscc_missing:
    mov edi, 127
    call sys_exit

.Lscc_parent:
    mov rbx, rax
    mov dword ptr [rbp - 536], 0
    mov rdi, rbx
    lea rsi, [rbp - 536]
    xor edx, edx
    xor r10d, r10d
    mov eax, SYS_WAIT4
    syscall
    test rax, rax
    js .Lscc_err
    mov eax, dword ptr [rbp - 536]
    test eax, 0x7F
    jnz .Lscc_err
    shr eax, 8
    and eax, 0xFF
    jmp .Lscc_ret
.Lscc_err:
    mov eax, -1
.Lscc_ret:
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sys_getpid() -> rax
.global sys_getpid
sys_getpid:
    mov eax, SYS_GETPID
    syscall
    ret

# sys_spawn_path(rdi=exe_path) -> eax (child exit code, 128+sig on signal, or -1 on error)
.global sys_spawn_path
sys_spawn_path:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx
    push r12
    mov r12, rdi
    mov eax, SYS_FORK
    syscall
    test rax, rax
    js .Lsp_err
    jnz .Lsp_parent
    mov rdi, r12
    mov rsi, qword ptr [rip + g_run_argv]
    mov rdx, qword ptr [rip + g_envp]
    mov eax, SYS_EXECVE
    syscall
    mov edi, 127
    call sys_exit
.Lsp_parent:
    mov rbx, rax
    mov dword ptr [rbp - 8], 0
    mov rdi, rbx
    lea rsi, [rbp - 8]
    xor edx, edx
    xor r10d, r10d
    mov eax, SYS_WAIT4
    syscall
    test rax, rax
    js .Lsp_err
    mov eax, dword ptr [rbp - 8]
    mov ecx, eax
    and ecx, 0x7F
    jz .Lsp_exited
    lea eax, [rcx + 128]
    jmp .Lsp_ret
.Lsp_exited:
    shr eax, 8
    and eax, 0xFF
    jmp .Lsp_ret
.Lsp_err:
    mov eax, -1
.Lsp_ret:
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Ltar_options: .asciz "TAR_OPTIONS="
.Lcc_fb1:
    .asciz "/usr/bin/cc"
.Lcc_fb2:
    .asciz "/run/current-system/sw/bin/cc"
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

.include "compiler/common/sha256_x64.inc"
