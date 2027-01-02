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

# sys_sleep_ns(rdi=ns) -> sleeps for rdi nanoseconds (< 1e9) (#599)
.global sys_sleep_ns
sys_sleep_ns:
    push rdi
    push 0
    mov rdi, rsp
    xor esi, esi
    mov eax, SYS_NANOSLEEP
    syscall
    add rsp, 16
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

# arena_init() -> rax (0 ok, -1 err)
# Group the reservations on Linux x86-64. Add one buffer size at a
# time so the total may exceed the signed 32-bit displacement limit.
.global arena_init
arena_init:
    .equ ARENA_FRONT, SRC_BUF_CAP + TOK_BUF_CAP + NODE_BUF_CAP + FN_BUF_CAP + 65536 + VAR_BUF_CAP
    .equ ARENA_BACK, CODE_BUF_CAP + RODATA_BUF_CAP + OUT_BUF_CAP + STR_POOL_CAP + PATCH_BUF_CAP
    mov rdi, ARENA_FRONT + ARENA_BACK + VMETA_CAP * 2
    call sys_mmap_anon
    test rax, rax; js arena_init_independent
    mov qword ptr [rip + g_src_buf], rax
    add rax, SRC_BUF_CAP
    mov qword ptr [rip + g_toks], rax
    add rax, TOK_BUF_CAP
    mov qword ptr [rip + g_nodes], rax
    add rax, NODE_BUF_CAP
    mov qword ptr [rip + g_fns_raw], rax
    mov qword ptr [rip + g_fns], rax
    add rax, FN_BUF_CAP + 65536
    mov qword ptr [rip + g_vars], rax
    add rax, VAR_BUF_CAP
    mov qword ptr [rip + g_code_buf], rax
    add rax, CODE_BUF_CAP
    mov qword ptr [rip + g_rodata_buf], rax
    add rax, RODATA_BUF_CAP
    mov qword ptr [rip + g_out_buf], rax
    add rax, OUT_BUF_CAP
    mov qword ptr [rip + g_str_pool], rax
    add rax, STR_POOL_CAP
    mov qword ptr [rip + g_patches], rax
    add rax, PATCH_BUF_CAP
    mov qword ptr [rip + g_var_meta], rax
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

# run_elf_in_memory(rdi=elf_buf, rsi=elf_len) -> rax (child exit code or -1)
# Uses memfd_create + fork + prctl(PR_SET_PDEATHSIG) + execveat (#97, #298).
.global run_elf_in_memory
run_elf_in_memory:
    push rbp
    mov rbp, rsp
    sub rsp, 64             # status(4), argv[2](16), parent_pid(8)
    push rbx
    push r12
    push r13

    mov r12, rdi            # elf_buf
    mov r13, rsi            # elf_len

    lea rdi, [rip + .Lmemfd_name]
    mov esi, MFD_CLOEXEC | MFD_EXEC     # close on exec & allow execution (#570)
    mov eax, SYS_MEMFD_CREATE
    syscall
    cmp rax, -22                        # -EINVAL on kernels < 6.3 without MFD_EXEC
    jne 1f
    lea rdi, [rip + .Lmemfd_name]
    mov esi, MFD_CLOEXEC
    mov eax, SYS_MEMFD_CREATE
    syscall
1:  test rax, rax
    js .Lrem_memfd_err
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
    cmp rax, -4
    je .Lrem_wloop
    test rax, rax
    jle .Lrem_write_err
    add r10, rax
    jmp .Lrem_wloop

.Lrem_wdone:
    call sys_getpid
    mov qword ptr [rbp - 40], rax   # parent pid before fork

    mov eax, SYS_FORK
    syscall
    test rax, rax
    js .Lrem_fork_err
    jnz .Lrem_parent

    # --- Child process ---
    # End child automatically if luma parent dies from SIGTERM/SIGINT/SIGHUP (#97)
    mov edi, 1              # PR_SET_PDEATHSIG
    mov esi, 15             # SIGTERM
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    mov eax, SYS_PRCTL
    syscall
    mov eax, SYS_GETPPID
    syscall
    cmp rax, qword ptr [rbp - 40]
    je 0f
    mov edi, 143
    call sys_exit
0:  lea rdi, [rip + .Lmemfd_name]
    mov qword ptr [rbp - 32], rdi
    mov qword ptr [rbp - 24], 0

    mov r12, qword ptr [rip + g_run_argv]
    test r12, r12; jnz 1f
    lea r12, [rbp - 32]     # isolated test runner
1:
    mov rdi, rbx            # dirfd = memfd
    lea rsi, [rip + .Lempty_str]
    mov rdx, r12
    mov r10, qword ptr [rip + g_envp]
    mov r8d, AT_EMPTY_PATH
    mov eax, SYS_EXECVEAT
    syscall
    cmp rax, -2             # -ENOENT under QEMU/Rosetta with FD_CLOEXEC (#570)
    jne 2f
    mov rdi, rbx
    mov esi, 2              # F_SETFD
    xor edx, edx            # clear FD_CLOEXEC
    mov eax, SYS_FCNTL
    syscall
    mov rdi, rbx
    lea rsi, [rip + .Lempty_str]
    mov rdx, r12
    mov r10, qword ptr [rip + g_envp]
    mov r8d, AT_EMPTY_PATH
    mov eax, SYS_EXECVEAT
    syscall
2:  # Report execveat failure before exiting 127 (#298)
    neg rax
    mov r12, rax
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_start1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, r12; call write_u64
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_paren_nl]; call write_cstr
    mov edi, 127
    call sys_exit

.Lrem_parent:
    mov r12, rax            # child pid
    mov rdi, rbx
    call sys_close

    mov dword ptr [rbp - 8], 0
.Lrem_wait:
    mov rdi, r12            # pid
    lea rsi, [rbp - 8]      # &status
    xor edx, edx            # options
    xor r10d, r10d          # rusage
    mov eax, SYS_WAIT4
    syscall
    cmp rax, -4             # EINTR
    je .Lrem_wait
    test rax, rax
    js .Lrem_wait_err

    mov eax, dword ptr [rbp - 8]
    mov ecx, eax
    and ecx, 0x7F
    jz .Lrem_exited

    mov edi, ecx
    call report_child_signal
    jmp .Lrem_ret

.Lrem_exited:
    shr eax, 8
    and eax, 0xFF
    jmp .Lrem_ret

.Lrem_memfd_err:
    neg rax
    mov r12, rax
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_memfd]; call write_cstr
    mov edi, STDERR_FD; mov rsi, r12; call write_u64
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_paren_nl]; call write_cstr
    jmp .Lrem_err
.Lrem_write_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_memfd_wr]; call write_cstr
    jmp .Lrem_close_err
.Lrem_fork_err:
    neg rax
    mov r12, rax
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_fork]; call write_cstr
    mov edi, STDERR_FD; mov rsi, r12; call write_u64
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_paren_nl]; call write_cstr
    jmp .Lrem_close_err
.Lrem_wait_err:
    neg rax
    mov r12, rax
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_wait]; call write_cstr
    mov edi, STDERR_FD; mov rsi, r12; call write_u64
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_paren_nl]; call write_cstr
    jmp .Lrem_err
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
# sys_spawn_git strips ambient Git hook env vars (#160) and forces files ref format (#165).
.global sys_spawn_git
sys_spawn_git:
    mov eax, 1
    jmp .Lscc_common
.global sys_spawn_tar
sys_spawn_tar:
.global sys_spawn_cc
sys_spawn_cc:
    xor eax, eax
.Lscc_common:
    push rbp
    mov rbp, rsp
    sub rsp, 544                        # [rbp-528]: path buf (512B), [rbp-536]: status
    push rbx
    push r12
    push r13
    mov r12, rdi                        # argv
    mov ebx, eax                        # 1 for git, 0 for tar/cc

    mov eax, SYS_FORK
    syscall
    test rax, rax
    js .Lscc_err
    jnz .Lscc_parent

    # Child: sanitize environment and scan envp for "PATH="
    mov r13, qword ptr [rip + g_envp]
    test ebx, ebx
    jz .Lscc_not_git
    # Build a filtered child envp with ambient Git repo overrides removed (#160)
    # and GIT_DEFAULT_REF_FORMAT=files appended (#165).
    xor ecx, ecx
    test r13, r13
    jz .Lscc_git_alloc
.Lscc_git_cnt:
    cmp qword ptr [r13 + rcx * 8], 0
    je .Lscc_git_alloc
    inc rcx
    jmp .Lscc_git_cnt
.Lscc_git_alloc:
    lea rdi, [rcx * 8 + 16]             # space for kept entries + GIT_DEFAULT_REF_FORMAT=files + NULL
    call sys_mmap_anon
    test rax, rax
    js .Lscc_missing
    mov r10, rax                        # new envp base
    mov r9, rax                         # write cursor
    test r13, r13
    jz .Lscc_git_append
    mov r8, r13                         # read cursor
.Lscc_git_loop:
    mov rax, qword ptr [r8]
    add r8, 8
    test rax, rax
    jz .Lscc_git_append
    lea rdi, [rip + .Lgit_strip_env]
.Lscc_git_chk_pref:
    cmp byte ptr [rdi], 0
    je .Lscc_git_keep
    mov rsi, rax
.Lscc_git_cmp_ch:
    mov dl, byte ptr [rdi]
    test dl, dl
    jz .Lscc_git_loop                   # matched a stripped prefix -> skip entry
    cmp dl, byte ptr [rsi]
    jne .Lscc_git_skip_pref
    inc rdi
    inc rsi
    jmp .Lscc_git_cmp_ch
.Lscc_git_skip_pref:
    inc rdi
    cmp byte ptr [rdi - 1], 0
    jne .Lscc_git_skip_pref
    jmp .Lscc_git_chk_pref
.Lscc_git_keep:
    mov qword ptr [r9], rax
    add r9, 8
    jmp .Lscc_git_loop
.Lscc_git_append:
    lea rax, [rip + .Lgit_ref_files]
    mov qword ptr [r9], rax
    mov qword ptr [r9 + 8], 0
    mov qword ptr [rip + g_envp], r10
    mov r13, r10
    jmp .Lscc_env_loop

.Lscc_not_git:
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
    call sys_getpid
    mov qword ptr [rbp - 16], rax   # parent pid before fork
    mov eax, SYS_FORK
    syscall
    test rax, rax
    js .Lsp_err
    jnz .Lsp_parent
    mov edi, 1              # PR_SET_PDEATHSIG
    mov esi, 15             # SIGTERM
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    mov eax, SYS_PRCTL
    syscall
    mov eax, SYS_GETPPID
    syscall
    cmp rax, qword ptr [rbp - 16]
    je 1f
    mov edi, 143
    call sys_exit
1:  mov rdi, r12
    mov rsi, qword ptr [rip + g_run_argv]
    mov rdx, qword ptr [rip + g_envp]
    mov eax, SYS_EXECVE
    syscall
    neg rax
    mov r12, rax
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_start1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, r12; call write_u64
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_paren_nl]; call write_cstr
    mov edi, 127
    call sys_exit
.Lsp_parent:
    mov rbx, rax
    mov dword ptr [rbp - 8], 0
.Lsp_wait:
    mov rdi, rbx
    lea rsi, [rbp - 8]
    xor edx, edx
    xor r10d, r10d
    mov eax, SYS_WAIT4
    syscall
    cmp rax, -4             # EINTR
    je .Lsp_wait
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
.Lgit_strip_env:
    .asciz "GIT_INDEX_FILE="
    .asciz "GIT_OBJECT_DIRECTORY="
    .asciz "GIT_ALTERNATE_OBJECT_DIRECTORIES="
    .asciz "GIT_COMMON_DIR="
    .asciz "GIT_DEFAULT_REF_FORMAT="
    .byte 0
.Lgit_ref_files:
    .asciz "GIT_DEFAULT_REF_FORMAT=files"
.Lcc_fb1:
    .asciz "/usr/bin/cc"
.Lcc_fb2:
    .asciz "/run/current-system/sw/bin/cc"
.Lmemfd_name:
    .asciz "luma_run"
.Lempty_str:
    .asciz ""
.Lerr_memfd:
    .asciz "error: failed to create in-memory executable (memfd_create errno "
.Lerr_memfd_wr:
    .asciz "error: failed to write in-memory executable\n"
.Lerr_fork:
    .asciz "error: failed to fork process (errno "
.Lerr_wait:
    .asciz "error: failed waiting for program (errno "
.Lerr_start1:
    .asciz "error: could not start the program (errno "
.Lerr_paren_nl:
    .asciz ")\n"

.include "compiler/common/sha256_x64.inc"
