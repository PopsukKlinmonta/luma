# compiler/common/sys_darwin.s - Pure x86_64 ASM macOS Host Layer (calls libSystem directly, zero C)
# Runs natively on Intel Macs and transparently via Rosetta 2 on Apple Silicon Macs.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ DARWIN_O_WCT,          0x601       # O_WRONLY (1) | O_CREAT (0x200) | O_TRUNC (0x400)
.equ DARWIN_MAP_PRIV_ANON,  0x1002      # MAP_PRIVATE (0x0002) | MAP_ANON (0x1000)
.equ DARWIN_STAT_SIZE_OFF,  96          # offsetof(struct stat64, st_size) on macOS x86_64

SEC_DATA
.p2align 3
s_darwin_def_tgt: .quad -1

SEC_TEXT

# macOS entrypoint (dyld invokes _main(edi=argc, rsi=argv, rdx=envp) with rsp % 16 == 8)
.global _main
_main:
    push rbp
    mov rbp, rsp
    mov edi, edi                        # zero-extend argc
    jmp luma_entry

# sys_default_target() -> TARGET_MACOS_ARM64 on Apple Silicon (Rosetta 2), TARGET_MACOS_X64 on Intel
.global sys_default_target
sys_default_target:
    mov rax, qword ptr [rip + s_darwin_def_tgt]
    cmp rax, -1
    jne .Lsdt_cached
    push rbp
    mov rbp, rsp
    sub rsp, 32
    and rsp, -16
    mov dword ptr [rbp - 8], 0
    mov qword ptr [rbp - 16], 4
    lea rdi, [rip + .Lsc_arm64]
    lea rsi, [rbp - 8]
    lea rdx, [rbp - 16]
    xor ecx, ecx
    xor r8d, r8d
    call _sysctlbyname
    test eax, eax
    jnz .Lsdt_x64
    cmp dword ptr [rbp - 8], 0
    je .Lsdt_x64
    mov eax, TARGET_MACOS_ARM64
    mov qword ptr [rip + s_darwin_def_tgt], rax
    leave
    ret
.Lsdt_x64:
    mov eax, TARGET_MACOS_X64
    mov qword ptr [rip + s_darwin_def_tgt], rax
    leave
.Lsdt_cached:
    ret

# sys_is_runnable_target(rdi=target) -> eax (1 if executable directly on this Mac)
.global sys_is_runnable_target
sys_is_runnable_target:
    push rbp
    mov rbp, rsp
    and rsp, -16
    cmp rdi, TARGET_MACOS_X64
    je .Lsirt_yes
    cmp rdi, TARGET_MACOS_ARM64
    jne .Lsirt_no
    call sys_default_target
    cmp eax, TARGET_MACOS_ARM64
    sete al
    movzx eax, al
    leave
    ret
.Lsirt_yes:
    mov eax, 1
    leave
    ret
.Lsirt_no:
    xor eax, eax
    leave
    ret

# sys_write(rdi=fd, rsi=buf, rdx=len) -> rax
.global sys_write
sys_write:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _write
    leave
    ret

# sys_read(rdi=fd, rsi=buf, rdx=len) -> rax
.global sys_read
sys_read:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _read
    leave
    ret

# sys_replace_mode(rdi=path) -> permissions of a writable, unaliased regular file.
.global sys_replace_mode
sys_replace_mode:
    push rbp
    mov rbp, rsp
    sub rsp, 160
    and rsp, -16
    mov rsi, rsp
    call _lstat$INODE64
    test eax, eax; js 1f
    cmp word ptr [rsp + 6], 1; jne 1f
    movzx eax, word ptr [rsp + 4]
    mov edx, eax
    and edx, 0xf000
    cmp edx, 0x8000; jne 1f
    and eax, 0777
    test eax, 0222; jnz 2f
1:  mov eax, -1
2:  leave
    ret

# sys_rename(rdi=temporary path, rsi=destination) -> 0 or negative error.
.global sys_rename
sys_rename:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _rename
    cdqe
    leave
    ret

# sys_open(rdi=path, rsi=flags, rdx=mode) -> rax (translates Linux O_WCT/O_WCX; returns -errno on error)
.global sys_open
sys_open:
    push rbp
    mov rbp, rsp
    and rsp, -16
    cmp esi, O_WCX
    jne 2f
    mov esi, 0xa01                       # O_WRONLY | O_CREAT | O_EXCL
    jmp 1f
2:  cmp esi, O_WCT
    jne 1f
    mov esi, DARWIN_O_WCT
1:  xor eax, eax                        # variadic ABI: 0 XMM args
    call _open
    cdqe                                # sign-extend the 32-bit file descriptor or -1
    test rax, rax
    jns 3f
    call ___error
    movsxd rax, dword ptr [rax]
    neg rax
    test rax, rax
    js 3f
    mov rax, -1
3:  leave
    ret

# sys_close(rdi=fd) -> rax
.global sys_close
sys_close:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _close
    cdqe
    leave
    ret

# sys_mmap_anon(rdi=size) -> rax (ptr or -1)
.global sys_mmap_anon
sys_mmap_anon:
    push rbp
    mov rbp, rsp
    and rsp, -16
    mov rsi, rdi
    xor edi, edi
    mov edx, PROT_RW
    mov ecx, DARWIN_MAP_PRIV_ANON
    mov r8, -1
    xor r9d, r9d
    call _mmap
    leave
    ret

# sys_release_mem(rdi=ptr, rsi=len)
.global sys_release_mem
sys_release_mem:
    test rdi, rdi; jz 1f
    test rsi, rsi; jz 1f
    push rbp; mov rbp, rsp; and rsp, -16
    add rsi, 4095
    and rsi, -4096
    mov edx, 7                              # MADV_FREE_REUSABLE
    call _madvise
    leave
1:  xor eax, eax
    ret

# sys_mkdir(rdi=path, rsi=mode) -> rax (0 or -errno)
.global sys_mkdir
sys_mkdir:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _mkdir
    cdqe
    test rax, rax
    jns 1f
    call ___error
    movsxd rax, dword ptr [rax]
    neg rax
    test rax, rax
    js 1f
    mov rax, -1
1:  leave
    ret

# sys_rmdir(rdi=path) -> rax
.global sys_rmdir
sys_rmdir:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _rmdir
    cdqe
    leave
    ret

# sys_chmod(rdi=path, rsi=mode) -> rax
.global sys_chmod
sys_chmod:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _chmod
    cdqe
    leave
    ret

# sys_unlink(rdi=path) -> rax
.global sys_unlink
sys_unlink:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _unlink
    cdqe
    leave
    ret

# sys_exit(rdi=code) -> noreturn
.global sys_exit
sys_exit:
    and rsp, -16
    call __exit
    ud2

# sys_stat_dev_ino(rdi=path, rsi=out_16B) -> rax (file size or negative error)
.global sys_stat_dev_ino
sys_stat_dev_ino:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 168
    and rsp, -16
    mov rbx, rsi
    lea rsi, [rbp - 168]
    call _stat$INODE64
    test eax, eax
    js 1f
    mov eax, dword ptr [rbp - 168]      # st_dev (int32_t at +0)
    mov qword ptr [rbx], rax
    mov rcx, qword ptr [rbp - 168 + 8]  # st_ino (uint64_t at +8)
    mov qword ptr [rbx + 8], rcx
    mov rax, qword ptr [rbp - 168 + DARWIN_STAT_SIZE_OFF]
    jmp 2f
1:  mov rax, -1
2:  lea rsp, [rbp - 8]
    pop rbx
    leave
    ret

# multicore_detect() -> stores logical CPU count via sysctlbyname("hw.logicalcpu")
.global multicore_detect
multicore_detect:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    and rsp, -16
    mov dword ptr [rbp - 8], 1
    mov qword ptr [rbp - 16], 4
    lea rdi, [rip + .Lsc_ncpu]
    lea rsi, [rbp - 8]
    lea rdx, [rbp - 16]
    xor ecx, ecx
    xor r8d, r8d
    call _sysctlbyname
    mov eax, dword ptr [rbp - 8]
    cmp eax, 1
    jge 1f
    mov eax, 1
1:  mov qword ptr [rip + g_cpu_count], rax
    leave
    ret

SEC_BSS
.p2align 3
g_dar_run_seq:   .quad 0
g_dar_child_pid: .long 0
g_dar_got_sig:   .long 0

SEC_TEXT
# C-ABI signal handler: forwards SIGINT/SIGTERM/SIGHUP to running child (#97)
darwin_fwd_sig:
    push rbp
    mov rbp, rsp
    and rsp, -16
    mov dword ptr [rip + g_dar_got_sig], edi
    mov eax, dword ptr [rip + g_dar_child_pid]
    test eax, eax
    jz 1f
    mov esi, edi
    mov edi, eax
    call _kill
1:  leave
    ret

# run_elf_in_memory(rdi=bin_buf, rsi=bin_len) -> rax (child exit code or -1)
# On macOS, creates a private O_CREAT|O_EXCL 0700 Mach-O in /tmp/luma_run_<pid>_<seq>,
# installs signal forwarding, runs it, waits across EINTR, and always unlinks it (#97, #297, #298).
.global run_elf_in_memory
run_elf_in_memory:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    # [rbp-96..rbp-49]: tmp path, [rbp-112]: argv[2], [rbp-116]: status,
    # [rbp-136]: new sigaction (16B), [rbp-152]: old SIGINT, [rbp-168]: old SIGTERM,
    # [rbp-184]: old SIGHUP, [rbp-192]: attempt/written, [rbp-224..rbp-193]: digit scratch
    sub rsp, 240
    and rsp, -16

    mov r12, rdi                        # bin_buf
    mov r13, rsi                        # bin_len

    call _getpid
    mov r14d, eax                       # pid
    mov qword ptr [rbp - 192], 0        # attempt counter (0..63)

.Ldrem_mktemp:
    # Build "/tmp/luma_run_<pid>_<seq>"
    lea rdi, [rbp - 96]
    lea rsi, [rip + .Ldtmp_pref]
    mov edx, 14
    call mem_copy
    lea rcx, [rbp - 96 + 14]
    lea r8, [rbp - 193]                 # reverse digit scratch
    mov eax, r14d
    xor r9d, r9d
1:  xor edx, edx
    mov r10d, 10
    div r10d
    add dl, '0'
    dec r8
    mov byte ptr [r8], dl
    inc r9d
    test eax, eax
    jnz 1b
2:  mov al, byte ptr [r8]
    mov byte ptr [rcx], al
    inc r8
    inc rcx
    dec r9d
    jnz 2b
    mov byte ptr [rcx], '_'
    inc rcx
    mov rax, qword ptr [rip + g_dar_run_seq]
    inc qword ptr [rip + g_dar_run_seq]
    lea r8, [rbp - 193]
    xor r9d, r9d
    mov r10, 10
3:  xor edx, edx
    div r10
    add dl, '0'
    dec r8
    mov byte ptr [r8], dl
    inc r9d
    test rax, rax
    jnz 3b
4:  mov al, byte ptr [r8]
    mov byte ptr [rcx], al
    inc r8
    inc rcx
    dec r9d
    jnz 4b
    mov byte ptr [rcx], 0

    # Create exclusively with O_CREAT|O_EXCL mode 0700 (never follows symlinks, fresh vnode)
    lea rdi, [rbp - 96]
    mov esi, O_WCX
    mov edx, 0700
    call sys_open
    test rax, rax
    jns .Ldrem_opened
    cmp rax, -17                        # -EEXIST
    jne .Ldrem_open_err
    inc qword ptr [rbp - 192]
    cmp qword ptr [rbp - 192], 64
    jb .Ldrem_mktemp
    jmp .Ldrem_open_err

.Ldrem_opened:
    mov rbx, rax                        # fd
    mov qword ptr [rbp - 192], 0        # bytes written
.Ldrem_wloop:
    mov rcx, qword ptr [rbp - 192]
    cmp rcx, r13
    jae .Ldrem_wclose
    mov rdi, rbx
    lea rsi, [r12 + rcx]
    mov rdx, r13
    sub rdx, rcx
    call sys_write
    test rax, rax
    jg .Ldrem_wadv
    jz .Ldrem_wclose_err
    call ___error
    cmp dword ptr [rax], 4              # EINTR
    je .Ldrem_wloop
    jmp .Ldrem_wclose_err
.Ldrem_wadv:
    add qword ptr [rbp - 192], rax
    jmp .Ldrem_wloop
.Ldrem_wclose_err:
    mov rdi, rbx
    call sys_close
    jmp .Ldrem_write_err
.Ldrem_wclose:
    mov rdi, rbx
    call sys_close
    test rax, rax
    js .Ldrem_write_err

    mov dword ptr [rip + g_dar_child_pid], 0
    mov dword ptr [rip + g_dar_got_sig], 0

    lea rax, [rip + darwin_fwd_sig]
    mov qword ptr [rbp - 136], rax
    mov qword ptr [rbp - 128], 0        # sa_mask = 0, sa_flags = 0

    mov edi, 2;  lea rsi, [rbp - 136]; lea rdx, [rbp - 152]; call _sigaction
    mov edi, 15; lea rsi, [rbp - 136]; lea rdx, [rbp - 168]; call _sigaction
    mov edi, 1;  lea rsi, [rbp - 136]; lea rdx, [rbp - 184]; call _sigaction

    mov eax, dword ptr [rip + g_dar_got_sig]
    test eax, eax
    jnz .Ldrem_sig_abort

    call _fork
    test eax, eax
    js .Ldrem_fork_err
    jnz .Ldrem_parent

    # --- Child process ---
    mov qword ptr [rbp - 136], 0        # SIG_DFL
    mov qword ptr [rbp - 128], 0
    mov edi, 2;  lea rsi, [rbp - 136]; xor edx, edx; call _sigaction
    mov edi, 15; lea rsi, [rbp - 136]; xor edx, edx; call _sigaction
    mov edi, 1;  lea rsi, [rbp - 136]; xor edx, edx; call _sigaction

    lea rdi, [rbp - 96]
    mov qword ptr [rbp - 112], rdi
    mov qword ptr [rbp - 104], 0
    mov rsi, qword ptr [rip + g_run_argv]
    test rsi, rsi; jnz 3f
    lea rsi, [rbp - 112]    # isolated test runner
3:  mov rdx, qword ptr [rip + g_envp]
    call _execve
    mov edi, STDERR_FD
    lea rsi, [rip + .Lderr_exec]
    call write_cstr
    mov edi, 127
    call sys_exit

.Ldrem_parent:
    mov ebx, eax                        # child pid
    mov dword ptr [rip + g_dar_child_pid], ebx
    mov esi, dword ptr [rip + g_dar_got_sig]
    test esi, esi
    jz .Ldrem_wait_loop
    mov edi, ebx
    call _kill

.Ldrem_wait_loop:
    mov dword ptr [rbp - 116], 0
    mov edi, ebx
    lea rsi, [rbp - 116]
    xor edx, edx
    call _waitpid
    test eax, eax
    jns .Ldrem_wait_done
    call ___error
    cmp dword ptr [rax], 4              # EINTR
    je .Ldrem_wait_loop
    mov eax, -1
.Ldrem_wait_done:
    mov ebx, eax
    mov dword ptr [rip + g_dar_child_pid], 0
    mov edi, 2;  lea rsi, [rbp - 152]; xor edx, edx; call _sigaction
    mov edi, 15; lea rsi, [rbp - 168]; xor edx, edx; call _sigaction
    mov edi, 1;  lea rsi, [rbp - 184]; xor edx, edx; call _sigaction
    lea rdi, [rbp - 96]
    call sys_unlink

    mov r12d, dword ptr [rip + g_dar_got_sig]
    test r12d, r12d
    jz .Ldrem_chk_wait
    call _getpid
    mov edi, eax
    mov esi, r12d
    call _kill
    lea eax, [r12 + 128]
    jmp .Ldrem_ret

.Ldrem_chk_wait:
    test ebx, ebx
    js .Ldrem_wait_err

    mov eax, dword ptr [rbp - 116]
    mov ecx, eax
    and ecx, 0x7F
    jz .Ldrem_exited

    mov edi, ecx
    call report_child_signal
    jmp .Ldrem_ret

.Ldrem_exited:
    shr eax, 8
    and eax, 0xFF
    jmp .Ldrem_ret

.Ldrem_sig_abort:
    mov r12d, eax
    mov edi, 2;  lea rsi, [rbp - 152]; xor edx, edx; call _sigaction
    mov edi, 15; lea rsi, [rbp - 168]; xor edx, edx; call _sigaction
    mov edi, 1;  lea rsi, [rbp - 184]; xor edx, edx; call _sigaction
    lea rdi, [rbp - 96]
    call sys_unlink
    call _getpid
    mov edi, eax
    mov esi, r12d
    call _kill
    lea eax, [r12 + 128]
    jmp .Ldrem_ret

.Ldrem_write_err:
    lea rdi, [rbp - 96]
    call sys_unlink
.Ldrem_open_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lderr_write]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rbp - 96]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lderr_nl]; call write_cstr
    jmp .Ldrem_err

.Ldrem_fork_err:
    mov edi, 2;  lea rsi, [rbp - 152]; xor edx, edx; call _sigaction
    mov edi, 15; lea rsi, [rbp - 168]; xor edx, edx; call _sigaction
    mov edi, 1;  lea rsi, [rbp - 184]; xor edx, edx; call _sigaction
    lea rdi, [rbp - 96]
    call sys_unlink
    mov edi, STDERR_FD; lea rsi, [rip + .Lderr_fork]; call write_cstr
    jmp .Ldrem_err

.Ldrem_wait_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lderr_wait]; call write_cstr
.Ldrem_err:
    mov rax, -1
.Ldrem_ret:
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.global sys_getpid
sys_getpid:
    jmp _getpid

.global sys_spawn_git
sys_spawn_git:
    mov eax, 1
    jmp .Ldar_spawn_common
.global sys_spawn_cc
sys_spawn_cc:
    xor eax, eax
.Ldar_spawn_common:
    push rbp
    mov rbp, rsp
    sub rsp, 16
    push rbx
    push r12
    mov r12, rdi
    mov ebx, eax
    call _fork
    test eax, eax
    js 8f
    jnz 1f
    test ebx, ebx
    jz 0f
    lea rdi, [rip + .Ldgit_idx]; call _unsetenv
    lea rdi, [rip + .Ldgit_obj]; call _unsetenv
    lea rdi, [rip + .Ldgit_alt]; call _unsetenv
    lea rdi, [rip + .Ldgit_com]; call _unsetenv
    lea rdi, [rip + .Ldgit_ref]; lea rsi, [rip + .Ldgit_files]; mov edx, 1; call _setenv
0:  mov rdi, qword ptr [r12]
    mov rsi, r12
    call _execvp
    mov edi, 127
    call sys_exit
1:  mov edi, eax
    lea rsi, [rbp - 8]
    xor edx, edx
    call _waitpid
    test eax, eax
    js 8f
    mov eax, dword ptr [rbp - 8]
    test eax, 0x7F
    jnz 8f
    shr eax, 8
    and eax, 0xFF
    jmp 9f
8:  mov eax, -1
9:  pop r12
    pop rbx
    leave
    ret
.section __TEXT,__const
.Ldgit_idx:   .asciz "GIT_INDEX_FILE"
.Ldgit_obj:   .asciz "GIT_OBJECT_DIRECTORY"
.Ldgit_alt:   .asciz "GIT_ALTERNATE_OBJECT_DIRECTORIES"
.Ldgit_com:   .asciz "GIT_COMMON_DIR"
.Ldgit_ref:   .asciz "GIT_DEFAULT_REF_FORMAT"
.Ldgit_files: .asciz "files"
.text

.global sys_spawn_path
sys_spawn_path:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx
    push r12
    mov r12, rdi
    call _fork
    test eax, eax
    js 8f
    jnz 1f
    mov rdi, r12
    mov rsi, qword ptr [rip + g_run_argv]
    call _execvp
    mov edi, STDERR_FD
    lea rsi, [rip + .Lderr_exec]
    call write_cstr
    mov edi, 127
    call sys_exit
1:  mov ebx, eax
10: mov edi, ebx
    lea rsi, [rbp - 8]
    xor edx, edx
    call _waitpid
    test eax, eax
    jns 11f
    call ___error
    cmp dword ptr [rax], 4
    je 10b
    jmp 8f
11: mov eax, dword ptr [rbp - 8]
    mov ecx, eax
    and ecx, 0x7F
    jz 2f
    lea eax, [rcx + 128]
    jmp 9f
2:  shr eax, 8
    and eax, 0xFF
    jmp 9f
8:  mov eax, -1
9:  pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Lsc_ncpu:      .asciz "hw.logicalcpu"
.Lsc_arm64:     .asciz "hw.optional.arm64"
.Ldtmp_pref:    .asciz "/tmp/luma_run_"
.Lderr_write:   .asciz "error: failed to write temporary program "
.Lderr_fork:    .asciz "error: failed to fork process\n"
.Lderr_wait:    .asciz "error: failed waiting for program\n"
.Lderr_exec:    .asciz "error: could not start the program\n"
.Lderr_nl:      .asciz "\n"

.include "compiler/common/sha256_x64.inc"
