# compiler/common/sys_freebsd.s - Pure FreeBSD x86_64 (amd64) Syscall Layer (Zero libc)
# Uses FreeBSD 12+ (ino64) direct syscalls (CF=1 -> rax=positive errno; r8/r9/r10 zeroed by kernel).
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ FBSD_SYS_EXIT,         1
.equ FBSD_SYS_FORK,         2
.equ FBSD_SYS_READ,         3
.equ FBSD_SYS_WRITE,        4
.equ FBSD_SYS_OPEN,         5
.equ FBSD_SYS_CLOSE,        6
.equ FBSD_SYS_WAIT4,        7
.equ FBSD_SYS_UNLINK,       10
.equ FBSD_SYS_CHMOD,        15
.equ FBSD_SYS_GETPID,       20
.equ FBSD_SYS_KILL,         37
.equ FBSD_SYS_EXECVE,       59
.equ FBSD_SYS_MADVISE,      75
.equ FBSD_SYS_RENAME,       128
.equ FBSD_SYS_MKDIR,        136
.equ FBSD_SYS_SYSCTL,       202
.equ FBSD_SYS_NANOSLEEP,    240
.equ FBSD_SYS_SIGACTION,    416
.equ FBSD_SYS_MMAP,         477
.equ FBSD_SYS_FSTAT,        551
.equ FBSD_SYS_FSTATAT,      552

.equ FBSD_AT_FDCWD,         -100
.equ FBSD_AT_SYMLINK_NOFOL, 0x200
.equ FBSD_O_WCT,            0x601       # O_WRONLY (1) | O_CREAT (0x200) | O_TRUNC (0x400)
.equ FBSD_O_WCX,            0xA01       # O_WRONLY (1) | O_CREAT (0x200) | O_EXCL (0x800)
.equ FBSD_MAP_PRIV_ANON,    0x1002      # MAP_PRIVATE (0x0002) | MAP_ANON (0x1000)
.equ FBSD_STAT_SIZE_OFF,    112         # offsetof(struct stat, st_size) on FreeBSD 12+ ino64

SEC_TEXT

# FreeBSD amd64 process entrypoint: kernel passes rdi = ap (&argc); argv = rdi+8; envp = argv+argc*8+8
.global _start
_start:
    mov rcx, rdi
    mov rdi, qword ptr [rcx]
    lea rsi, [rcx + 8]
    lea rdx, [rsi + rdi * 8 + 8]
    and rsp, -16
    jmp luma_entry

# sys_default_target() -> rax (default host target on FreeBSD amd64)
.global sys_default_target
sys_default_target:
    mov eax, TARGET_FREEBSD_X64
    ret

# sys_is_runnable_target(rdi=target) -> eax (1 if executable directly on this host)
.global sys_is_runnable_target
sys_is_runnable_target:
    xor eax, eax
    cmp rdi, TARGET_FREEBSD_X64
    sete al
    ret

# sys_stat_dev_ino(rdi=path, rsi=out_16B) -> rax (file size or negative error)
# Writes 64-bit st_dev at [rsi+0] and 64-bit st_ino at [rsi+8].
.global sys_stat_dev_ino
sys_stat_dev_ino:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 232                        # sizeof(struct stat) = 224 + align
    mov rbx, rsi
    mov rsi, rdi                        # path
    mov edi, FBSD_AT_FDCWD
    mov rdx, rsp                        # &sb
    xor r10d, r10d                      # flag = 0
    mov eax, FBSD_SYS_FSTATAT
    syscall
    jc 1f
    mov rcx, qword ptr [rsp + 0]        # st_dev (uint64_t at +0)
    mov qword ptr [rbx], rcx
    mov rcx, qword ptr [rsp + 8]        # st_ino (uint64_t at +8)
    mov qword ptr [rbx + 8], rcx
    mov rax, qword ptr [rsp + FBSD_STAT_SIZE_OFF]
    jmp 2f
1:  neg rax
2:  add rsp, 232
    pop rbx
    leave
    ret

# sys_write(rdi=fd, rsi=buf, rdx=len) -> rax
.global sys_write
sys_write:
    mov eax, FBSD_SYS_WRITE
    syscall
    jnc 1f
    neg rax
1:  ret

# sys_read(rdi=fd, rsi=buf, rdx=len) -> rax
.global sys_read
sys_read:
    mov eax, FBSD_SYS_READ
    syscall
    jnc 1f
    neg rax
1:  ret

# sys_replace_mode(rdi=path) -> permissions of a writable, unaliased regular file.
.global sys_replace_mode
sys_replace_mode:
    sub rsp, 232
    mov rsi, rdi                        # path
    mov edi, FBSD_AT_FDCWD
    mov rdx, rsp                        # &sb
    mov r10d, FBSD_AT_SYMLINK_NOFOL
    mov eax, FBSD_SYS_FSTATAT
    syscall
    jc 1f
    cmp qword ptr [rsp + 16], 1; jne 1f # st_nlink == 1
    movzx eax, word ptr [rsp + 24]      # st_mode (uint16_t at +24)
    mov edx, eax
    and edx, 0xF000
    cmp edx, 0x8000; jne 1f             # S_IFREG
    and eax, 0777
    test eax, 0222; jnz 2f
1:  mov eax, -1
2:  add rsp, 232
    ret

# sys_rename(rdi=temporary path, rsi=destination) -> 0 or negative error.
.global sys_rename
sys_rename:
    mov eax, FBSD_SYS_RENAME
    syscall
    jnc 1f
    neg rax
1:  ret

# sys_open(rdi=path, rsi=flags, rdx=mode) -> rax (translates Linux O_WCT/O_WCX -> FreeBSD flags)
.global sys_open
sys_open:
    cmp esi, O_WCX
    jne 2f
    mov esi, FBSD_O_WCX
    jmp 1f
2:  cmp esi, O_WCT
    jne 1f
    mov esi, FBSD_O_WCT
1:  mov eax, FBSD_SYS_OPEN
    syscall
    jnc 3f
    neg rax
3:  ret

# sys_close(rdi=fd) -> rax
.global sys_close
sys_close:
    mov eax, FBSD_SYS_CLOSE
    syscall
    jnc 1f
    neg rax
1:  ret

# sys_sleep_ns(rdi=ns) -> sleeps for rdi nanoseconds (< 1e9) (#599)
.global sys_sleep_ns
sys_sleep_ns:
    push rdi
    push 0
    mov rdi, rsp
    xor esi, esi
    mov eax, FBSD_SYS_NANOSLEEP
    syscall
    add rsp, 16
    ret

# sys_mmap_anon(rdi=size) -> rax (ptr or negative)
.global sys_mmap_anon
sys_mmap_anon:
    mov rsi, rdi
    xor edi, edi
    mov edx, PROT_RW
    mov r10d, FBSD_MAP_PRIV_ANON
    mov r8, -1
    xor r9d, r9d
    mov eax, FBSD_SYS_MMAP
    syscall
    jnc 1f
    neg rax
1:  ret

# sys_release_mem(rdi=ptr, rsi=len) -> FreeBSD madvise(MADV_FREE=5)
.global sys_release_mem
sys_release_mem:
    test rdi, rdi; jz 1f
    test rsi, rsi; jz 1f
    add rsi, 4095
    and rsi, -4096
    mov edx, 5                              # FreeBSD MADV_FREE
    mov eax, FBSD_SYS_MADVISE
    syscall
1:  xor eax, eax
    ret

# sys_mkdir(rdi=path, rsi=mode) -> rax
.global sys_mkdir
sys_mkdir:
    mov eax, FBSD_SYS_MKDIR
    syscall
    jnc 1f
    neg rax
1:  ret

# sys_chmod(rdi=path, rsi=mode) -> rax
.global sys_chmod
sys_chmod:
    mov eax, FBSD_SYS_CHMOD
    syscall
    jnc 1f
    neg rax
1:  ret

# sys_unlink(rdi=path) -> rax
.global sys_unlink
sys_unlink:
    mov eax, FBSD_SYS_UNLINK
    syscall
    jnc 1f
    neg rax
1:  ret

# sys_exit(rdi=code) -> noreturn
.global sys_exit
sys_exit:
    mov eax, FBSD_SYS_EXIT
    syscall
    ud2

# multicore_detect() -> stores logical CPU count via __sysctl({CTL_HW=6, HW_NCPU=3})
.global multicore_detect
multicore_detect:
    sub rsp, 32
    mov dword ptr [rsp + 0], 6          # CTL_HW
    mov dword ptr [rsp + 4], 3          # HW_NCPU
    mov dword ptr [rsp + 8], 1          # out ncpu
    mov qword ptr [rsp + 16], 4         # outlen = 4
    mov rdi, rsp
    mov esi, 2
    lea rdx, [rsp + 8]
    lea r10, [rsp + 16]
    xor r8d, r8d
    xor r9d, r9d
    mov eax, FBSD_SYS_SYSCTL
    syscall
    mov eax, dword ptr [rsp + 8]
    cmp eax, 1
    jge 1f
    mov eax, 1
1:  mov qword ptr [rip + g_cpu_count], rax
    add rsp, 32
    ret

SEC_BSS
.p2align 3
g_fbsd_run_seq:   .quad 0
g_fbsd_child_pid: .long 0
g_fbsd_got_sig:   .long 0

SEC_TEXT
# Signal handler for SIGINT/SIGTERM/SIGHUP: forwards signal to child via kill(2) (#97)
fbsd_fwd_sig:
    mov dword ptr [rip + g_fbsd_got_sig], edi
    mov eax, dword ptr [rip + g_fbsd_child_pid]
    test eax, eax
    jz 1f
    mov esi, edi
    mov edi, eax
    mov eax, FBSD_SYS_KILL
    syscall
1:  ret

# run_elf_in_memory(rdi=bin_buf, rsi=bin_len) -> rax (child exit code or -1)
# Creates a private O_CREAT|O_EXCL 0700 ELF in /tmp/luma_run_<pid>_<seq>, installs
# signal forwarding, runs via fork+execve+wait4, and always unlinks it (#97, #296, #297, #298).
.global run_elf_in_memory
run_elf_in_memory:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    # [rbp-96..rbp-33]: tmp path (64B), [rbp-112]: argv[2], [rbp-116]: status,
    # [rbp-160]: new sigaction (32B), [rbp-192]: old SIGINT, [rbp-224]: old SIGTERM,
    # [rbp-256]: old SIGHUP, [rbp-264]: attempt/written, [rbp-296..rbp-265]: digit scratch
    sub rsp, 272

    mov r12, rdi
    mov r13, rsi

    call sys_getpid
    mov r14d, eax
    mov qword ptr [rbp - 264], 0        # attempt counter (0..63)

.Lfrem_mktemp:
    # Build "/tmp/luma_run_<pid>_<seq>"
    lea rdi, [rbp - 96]
    lea rsi, [rip + .Lftmp_pref]
    mov edx, 14
    call mem_copy
    lea rcx, [rbp - 96 + 14]
    lea r8, [rbp - 265]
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
    mov rax, qword ptr [rip + g_fbsd_run_seq]
    inc qword ptr [rip + g_fbsd_run_seq]
    lea r8, [rbp - 265]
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
    jns .Lfrem_opened
    cmp rax, -17                        # -EEXIST
    jne .Lfrem_open_err
    inc qword ptr [rbp - 264]
    cmp qword ptr [rbp - 264], 64
    jb .Lfrem_mktemp
    jmp .Lfrem_open_err

.Lfrem_opened:
    mov rbx, rax                        # fd
    mov qword ptr [rbp - 264], 0        # bytes written
.Lfrem_wloop:
    mov rcx, qword ptr [rbp - 264]
    cmp rcx, r13
    jae .Lfrem_wclose
    mov rdi, rbx
    lea rsi, [r12 + rcx]
    mov rdx, r13
    sub rdx, rcx
    call sys_write
    cmp rax, -4                         # -EINTR
    je .Lfrem_wloop
    test rax, rax
    jle .Lfrem_wclose_err
    add qword ptr [rbp - 264], rax
    jmp .Lfrem_wloop
.Lfrem_wclose_err:
    mov rdi, rbx
    call sys_close
    jmp .Lfrem_write_err
.Lfrem_wclose:
    mov rdi, rbx
    call sys_close
    test rax, rax
    js .Lfrem_write_err

    mov dword ptr [rip + g_fbsd_child_pid], 0
    mov dword ptr [rip + g_fbsd_got_sig], 0

    lea rdi, [rbp - 160]; mov esi, 32; call mem_zero
    lea rax, [rip + fbsd_fwd_sig]
    mov qword ptr [rbp - 160], rax
    mov edi, 2;  lea rsi, [rbp - 160]; lea rdx, [rbp - 192]; mov eax, FBSD_SYS_SIGACTION; syscall
    mov edi, 15; lea rsi, [rbp - 160]; lea rdx, [rbp - 224]; mov eax, FBSD_SYS_SIGACTION; syscall
    mov edi, 1;  lea rsi, [rbp - 160]; lea rdx, [rbp - 256]; mov eax, FBSD_SYS_SIGACTION; syscall

    mov eax, dword ptr [rip + g_fbsd_got_sig]
    test eax, eax
    jnz .Lfrem_sig_abort

    mov eax, FBSD_SYS_FORK
    syscall
    jc .Lfrem_fork_err
    test edx, edx                       # FreeBSD fork: child has edx != 0
    jz .Lfrem_parent

    # --- Child process ---
    mov qword ptr [rbp - 160], 0        # SIG_DFL
    mov edi, 2;  lea rsi, [rbp - 160]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    mov edi, 15; lea rsi, [rbp - 160]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    mov edi, 1;  lea rsi, [rbp - 160]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall

    lea rdi, [rbp - 96]
    mov qword ptr [rbp - 112], rdi
    mov qword ptr [rbp - 104], 0
    mov rsi, qword ptr [rip + g_run_argv]
    test rsi, rsi; jnz 3f
    lea rsi, [rbp - 112]
3:  mov rdx, qword ptr [rip + g_envp]
    mov eax, FBSD_SYS_EXECVE
    syscall
    mov r12, rax
    mov edi, STDERR_FD; lea rsi, [rip + .Lferr_exec]; call write_cstr
    mov edi, STDERR_FD; mov rsi, r12; call write_u64
    mov edi, STDERR_FD; lea rsi, [rip + .Lferr_pnl]; call write_cstr
    mov edi, 127
    call sys_exit

.Lfrem_parent:
    mov rbx, rax
    mov dword ptr [rip + g_fbsd_child_pid], ebx
    mov esi, dword ptr [rip + g_fbsd_got_sig]
    test esi, esi
    jz 4f
    mov edi, ebx
    mov eax, FBSD_SYS_KILL
    syscall
4:  mov dword ptr [rbp - 116], 0
    mov rdi, rbx
    lea rsi, [rbp - 116]
    xor edx, edx
    xor r10d, r10d
    mov eax, FBSD_SYS_WAIT4
    syscall
    jnc 5f
    cmp eax, 4; je 4b                   # EINTR
    mov ebx, -1
    jmp 6f
5:  mov ebx, 0
6:  mov dword ptr [rip + g_fbsd_child_pid], 0
    mov edi, 2;  lea rsi, [rbp - 192]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    mov edi, 15; lea rsi, [rbp - 224]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    mov edi, 1;  lea rsi, [rbp - 256]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    lea rdi, [rbp - 96]
    call sys_unlink

    mov r12d, dword ptr [rip + g_fbsd_got_sig]
    test r12d, r12d
    jz .Lfrem_chk_wait
    call sys_getpid
    mov edi, eax
    mov esi, r12d
    mov eax, FBSD_SYS_KILL
    syscall
    lea eax, [r12 + 128]
    jmp .Lfrem_ret

.Lfrem_chk_wait:
    test ebx, ebx
    js .Lfrem_wait_err

    mov eax, dword ptr [rbp - 116]
    mov ecx, eax
    and ecx, 0x7F
    jz .Lfrem_exited

    mov edi, ecx
    call report_child_signal
    jmp .Lfrem_ret

.Lfrem_exited:
    shr eax, 8
    and eax, 0xFF
    jmp .Lfrem_ret

.Lfrem_sig_abort:
    mov r12d, eax
    mov edi, 2;  lea rsi, [rbp - 192]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    mov edi, 15; lea rsi, [rbp - 224]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    mov edi, 1;  lea rsi, [rbp - 256]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    lea rdi, [rbp - 96]
    call sys_unlink
    call sys_getpid
    mov edi, eax
    mov esi, r12d
    mov eax, FBSD_SYS_KILL
    syscall
    lea eax, [r12 + 128]
    jmp .Lfrem_ret

.Lfrem_write_err:
    lea rdi, [rbp - 96]
    call sys_unlink
.Lfrem_open_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lferr_write]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rbp - 96]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lferr_nl]; call write_cstr
    jmp .Lfrem_err

.Lfrem_fork_err:
    mov edi, 2;  lea rsi, [rbp - 192]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    mov edi, 15; lea rsi, [rbp - 224]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    mov edi, 1;  lea rsi, [rbp - 256]; xor edx, edx; mov eax, FBSD_SYS_SIGACTION; syscall
    lea rdi, [rbp - 96]
    call sys_unlink
    mov edi, STDERR_FD; lea rsi, [rip + .Lferr_fork]; call write_cstr
    jmp .Lfrem_err

.Lfrem_wait_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lferr_wait]; call write_cstr
.Lfrem_err:
    mov rax, -1
.Lfrem_ret:
    add rsp, 272
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.global sys_getpid
sys_getpid:
    mov eax, FBSD_SYS_GETPID
    syscall
    ret

# Spawn fixed host tools (git, cc) via PATH search without a shell (unused sys_spawn_tar removed, #296).
# sys_spawn_git strips ambient Git hook env vars (#160) and forces files ref format (#165).
.global sys_spawn_git
sys_spawn_git:
    mov eax, 1
    jmp .Lfscc_common
.global sys_spawn_cc
sys_spawn_cc:
    xor eax, eax
.Lfscc_common:
    push rbp
    mov rbp, rsp
    sub rsp, 544                        # [rbp-528]: path buf (512B), [rbp-536]: status
    push rbx
    push r12
    push r13
    mov r12, rdi                        # argv
    mov ebx, eax                        # 1 for git, 0 for cc

    mov eax, FBSD_SYS_FORK
    syscall
    jc .Lfscc_err
    test edx, edx
    jz .Lfscc_parent

    # Child: sanitize environment for git (#160/#165) and scan envp for "PATH="
    mov r13, qword ptr [rip + g_envp]
    test ebx, ebx
    jz .Lfscc_not_git
    xor ecx, ecx
    test r13, r13
    jz .Lfscc_git_alloc
.Lfscc_git_cnt:
    cmp qword ptr [r13 + rcx * 8], 0
    je .Lfscc_git_alloc
    inc rcx
    jmp .Lfscc_git_cnt
.Lfscc_git_alloc:
    lea rdi, [rcx * 8 + 16]             # kept entries + GIT_DEFAULT_REF_FORMAT=files + NULL
    call sys_mmap_anon
    test rax, rax
    js .Lfscc_missing
    mov r10, rax                        # new envp base
    mov r9, rax                         # write cursor
    test r13, r13
    jz .Lfscc_git_append
    mov r8, r13                         # read cursor
.Lfscc_git_loop:
    mov rax, qword ptr [r8]
    add r8, 8
    test rax, rax
    jz .Lfscc_git_append
    lea rdi, [rip + .Lfgit_strip_env]
.Lfscc_git_chk_pref:
    cmp byte ptr [rdi], 0
    je .Lfscc_git_keep
    mov rsi, rax
.Lfscc_git_cmp_ch:
    mov dl, byte ptr [rdi]
    test dl, dl
    jz .Lfscc_git_loop                  # matched a stripped prefix -> skip entry
    cmp dl, byte ptr [rsi]
    jne .Lfscc_git_skip_pref
    inc rdi
    inc rsi
    jmp .Lfscc_git_cmp_ch
.Lfscc_git_skip_pref:
    inc rdi
    cmp byte ptr [rdi - 1], 0
    jne .Lfscc_git_skip_pref
    jmp .Lfscc_git_chk_pref
.Lfscc_git_keep:
    mov qword ptr [r9], rax
    add r9, 8
    jmp .Lfscc_git_loop
.Lfscc_git_append:
    lea rax, [rip + .Lfgit_ref_files]
    mov qword ptr [r9], rax
    mov qword ptr [r9 + 8], 0
    mov qword ptr [rip + g_envp], r10
    mov r13, r10
    jmp .Lfscc_env_loop
.Lfscc_not_git:
    test r13, r13
    jz .Lfscc_fallbacks
.Lfscc_env_loop:
    mov rbx, qword ptr [r13]
    test rbx, rbx
    jz .Lfscc_fallbacks
    cmp dword ptr [rbx], 0x48544150     # "PATH"
    jne .Lfscc_env_next
    cmp byte ptr [rbx + 4], '='
    je .Lfscc_path_found
.Lfscc_env_next:
    add r13, 8
    jmp .Lfscc_env_loop

.Lfscc_path_found:
    add rbx, 5
.Lfscc_dir_loop:
    cmp byte ptr [rbx], 0
    je .Lfscc_fallbacks
    lea rdi, [rbp - 528]
    xor ecx, ecx
.Lfscc_copy_dir:
    mov al, byte ptr [rbx]
    test al, al
    jz .Lfscc_try_dir
    cmp al, ':'
    je .Lfscc_try_dir_colon
    cmp ecx, 500
    jae .Lfscc_skip_rest
    mov byte ptr [rdi + rcx], al
    inc ecx
    inc rbx
    jmp .Lfscc_copy_dir
.Lfscc_skip_rest:
    inc rbx
    mov al, byte ptr [rbx]
    test al, al
    jz .Lfscc_fallbacks
    cmp al, ':'
    jne .Lfscc_skip_rest
    inc rbx
    jmp .Lfscc_dir_loop
.Lfscc_try_dir_colon:
    inc rbx
.Lfscc_try_dir:
    test ecx, ecx
    jz .Lfscc_dir_loop
    mov byte ptr [rdi + rcx], '/'
    mov rax, qword ptr [r12]
    lea rdx, [rdi + rcx + 1]
    lea r8, [rbp - 16]
1:  cmp rdx, r8
    jae .Lfscc_missing
    mov cl, byte ptr [rax]
    mov byte ptr [rdx], cl
    inc rax
    inc rdx
    test cl, cl
    jnz 1b
    mov rsi, r12
    mov rdx, qword ptr [rip + g_envp]
    mov eax, FBSD_SYS_EXECVE
    syscall
    jmp .Lfscc_dir_loop

.Lfscc_fallbacks:
    mov rax, qword ptr [r12]
    cmp byte ptr [rax], 'c'
    jne .Lfscc_missing
    lea rdi, [rip + .Lfcc_fb1]
    mov rsi, r12
    mov rdx, qword ptr [rip + g_envp]
    mov eax, FBSD_SYS_EXECVE
    syscall
    lea rdi, [rip + .Lfcc_fb2]
    mov rsi, r12
    mov rdx, qword ptr [rip + g_envp]
    mov eax, FBSD_SYS_EXECVE
    syscall
.Lfscc_missing:
    mov edi, 127
    call sys_exit

.Lfscc_parent:
    mov rbx, rax
    mov dword ptr [rbp - 536], 0
2:  mov rdi, rbx
    lea rsi, [rbp - 536]
    xor edx, edx
    xor r10d, r10d
    mov eax, FBSD_SYS_WAIT4
    syscall
    jnc 3f
    cmp eax, 4; je 2b                   # EINTR
    jmp .Lfscc_err
3:  mov eax, dword ptr [rbp - 536]
    test eax, 0x7F
    jnz .Lfscc_err
    shr eax, 8
    and eax, 0xFF
    jmp .Lfscc_ret
.Lfscc_err:
    mov eax, -1
.Lfscc_ret:
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sys_spawn_path(rdi=exe_path) -> eax
.global sys_spawn_path
sys_spawn_path:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx
    push r12
    mov r12, rdi
    mov eax, FBSD_SYS_FORK
    syscall
    jc .Lfsp_err
    test edx, edx
    jz .Lfsp_parent
    mov rdi, r12
    mov rsi, qword ptr [rip + g_run_argv]
    mov rdx, qword ptr [rip + g_envp]
    mov eax, FBSD_SYS_EXECVE
    syscall
    mov r12, rax
    mov edi, STDERR_FD; lea rsi, [rip + .Lferr_exec]; call write_cstr
    mov edi, STDERR_FD; mov rsi, r12; call write_u64
    mov edi, STDERR_FD; lea rsi, [rip + .Lferr_pnl]; call write_cstr
    mov edi, 127
    call sys_exit
.Lfsp_parent:
    mov rbx, rax
    mov dword ptr [rbp - 8], 0
1:  mov rdi, rbx
    lea rsi, [rbp - 8]
    xor edx, edx
    xor r10d, r10d
    mov eax, FBSD_SYS_WAIT4
    syscall
    jnc 2f
    cmp eax, 4; je 1b
    jmp .Lfsp_err
2:  mov eax, dword ptr [rbp - 8]
    mov ecx, eax
    and ecx, 0x7F
    jz .Lfsp_exited
    lea eax, [rcx + 128]
    jmp .Lfsp_ret
.Lfsp_exited:
    shr eax, 8
    and eax, 0xFF
    jmp .Lfsp_ret
.Lfsp_err:
    mov eax, -1
.Lfsp_ret:
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Lfgit_strip_env:
    .asciz "GIT_INDEX_FILE="
    .asciz "GIT_OBJECT_DIRECTORY="
    .asciz "GIT_ALTERNATE_OBJECT_DIRECTORIES="
    .asciz "GIT_COMMON_DIR="
    .asciz "GIT_DEFAULT_REF_FORMAT="
    .byte 0
.Lfgit_ref_files:
    .asciz "GIT_DEFAULT_REF_FORMAT=files"
.Lfcc_fb1:      .asciz "/usr/bin/cc"
.Lfcc_fb2:      .asciz "/usr/local/bin/cc"
.Lftmp_pref:    .asciz "/tmp/luma_run_"
.Lferr_write:   .asciz "error: failed to write temporary program "
.Lferr_fork:    .asciz "error: failed to fork process\n"
.Lferr_wait:    .asciz "error: failed waiting for program\n"
.Lferr_exec:    .asciz "error: could not start the program (errno "
.Lferr_pnl:     .asciz ")\n"
.Lferr_nl:      .asciz "\n"

.include "compiler/common/sha256_x64.inc"
