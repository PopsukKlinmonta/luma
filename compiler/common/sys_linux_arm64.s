// compiler/common/sys_linux_arm64.s - Pure Static Native Linux AArch64 Host Layer (zero libc, svc #0)
//
// Compiler internal register ABI (matching tools/x64_to_arm64.py):
//   Args: x1=rdi, x2=rsi, x3=rdx, x4=rcx, x5=r8, x6=r9
//   Ret:  x0=rax
//   Callee-saved: x19..x23, x28 (software stack), x29 (fp), x30 (lr)

.equ TARGET_LINUX_ARM64, 11
.equ STDERR_FD,          2
.equ AT_FDCWD,           -100
.equ AT_SYMLINK_NOFOLLOW, 0x100
.equ AT_REMOVEDIR,       0x200
.equ AT_EMPTY_PATH,      0x1000
.equ O_RDONLY,           0
.equ O_WCT,              0x241
.equ PROT_RW,            3
.equ AT_HWCAP,           16
.equ HWCAP_SHA2_BIT,     6
.equ MAP_PRIV_ANON,      0x22
.equ SIGCHLD,            17

// Linux AArch64 syscall numbers
.equ L64_FCNTL,          25
.equ L64_MKDIRAT,        34
.equ L64_UNLINKAT,       35
.equ L64_RENAMEAT,       38
.equ L64_FCHMODAT,       53
.equ L64_OPENAT,         56
.equ L64_CLOSE,          57
.equ L64_READ,           63
.equ L64_WRITE,          64
.equ L64_NEWFSTATAT,     79
.equ L64_FSTAT,          80
.equ L64_EXIT_GROUP,     94
.equ L64_NANOSLEEP,      101
.equ L64_SCHED_GETAFF,   123
.equ L64_PRCTL,          167
.equ L64_GETPID,         172
.equ L64_GETPPID,        173
.equ L64_CLONE,          220
.equ L64_EXECVE,         221
.equ L64_MMAP,           222
.equ L64_WAIT4,          260
.equ L64_MEMFD_CREATE,   279
.equ L64_EXECVEAT,       281

// Linux AArch64 struct stat offsets
.equ L64_STAT_DEV_OFF,   0
.equ L64_STAT_INO_OFF,   8
.equ L64_STAT_MODE_OFF,  16
.equ L64_STAT_NLINK_OFF, 20
.equ L64_STAT_SIZE_OFF,  48

.arch armv8-a+sha2
.section .bss
.p2align 3
host_hwcap: .zero 8

.section .text
.p2align 2

// Static ELF64 entrypoint: kernel sets sp -> [argc, argv[0..], NULL, envp[0..]]
.global _start
_start:
    mov x28, sp
    sub sp, sp, #0x400000
    ldr x1, [x28]                     // rdi = argc
    add x2, x28, #8                   // rsi = argv
    add x3, x1, #1
    add x3, x2, x3, lsl #3            // rdx = envp
    mov x29, #0
    mov x9, x3                        // the auxiliary vector follows the environment
1:  ldr x10, [x9], #8
    cbnz x10, 1b
2:  ldp x10, x11, [x9], #16
    cbz x10, 3f
    cmp x10, #AT_HWCAP
    b.ne 2b
    adrp x9, host_hwcap
    str x11, [x9, :lo12:host_hwcap]
3:  b luma_entry

.global sys_sha256_blocks
sys_sha256_blocks:
    adrp x9, host_hwcap
    ldr x9, [x9, :lo12:host_hwcap]
    tbnz x9, #HWCAP_SHA2_BIT, sha256_rounds
    mov x0, #0
    ret
.include "compiler/common/sha256_arm64.inc"

.global sys_default_target
sys_default_target:
    mov w0, #TARGET_LINUX_ARM64
    ret

.global sys_is_runnable_target
sys_is_runnable_target:
    cmp x1, #TARGET_LINUX_ARM64
    cset w0, eq
    ret

// multicore_detect() -> stores logical CPU count via sched_getaffinity (#552)
.global multicore_detect
multicore_detect:
    sub x28, x28, #128
    mov x9, x28
    add x10, x28, #128
1:  stp xzr, xzr, [x9], #16
    cmp x9, x10
    b.lo 1b
    mov x0, #0                        // pid = 0 (self)
    mov x1, #128                      // cpusetsize = 128 bytes
    mov x2, x28                       // mask
    mov x8, #L64_SCHED_GETAFF
    svc #0
    cmp x0, #0
    b.le 4f
    cmp x0, #128
    b.le 20f
    mov x0, #128
20: mov x9, #0                        // cpu count
    mov x10, #0                       // byte index
2:  cmp x10, x0
    b.hs 3f
    ldrb w11, [x28, x10]
21: cbz w11, 22f
    and w12, w11, #1
    add x9, x9, x12
    lsr w11, w11, #1
    b 21b
22: add x10, x10, #1
    b 2b
3:  cbnz x9, 5f
4:  mov x9, #1
5:  adrp x10, g_cpu_count
    add x10, x10, :lo12:g_cpu_count
    str x9, [x10]
    add x28, x28, #128
    ret

// Bridge for the inline x86_64 system calls in compiler/entry/main.s.
// Preserves x1 (rdi), x2 (rsi), x3 (rdx), x4 (rcx) like x86-64 syscall (#782).
//   x0=35 (SYS_NANOSLEEP) sleeps for the requested interval in x1.
//   x0=84 (SYS_RMDIR): unlinkat(AT_FDCWD, x1=path, AT_REMOVEDIR)
//   x0=57 (SYS_FORK):  clone(SIGCHLD, 0, 0, 0, 0)
//   x0=61 (SYS_WAIT4): wait4(x1=pid, x2=status, x3=opts, x7=rusage)
.global sys_linux_x64_syscall_shim
sys_linux_x64_syscall_shim:
    stp x1, x2, [x28, #-16]!
    stp x3, x4, [x28, #-16]!
    cmp x0, #84
    b.eq 1f
    cmp x0, #57
    b.eq 2f
    cmp x0, #61
    b.eq 3f
    cmp x0, #35                       // x86-64 nanosleep
    b.eq 4f
    mov x0, #-38                      // -ENOSYS
    b 5f
1:  mov x0, #AT_FDCWD
    // x1 = path
    mov x2, #AT_REMOVEDIR
    mov x8, #L64_UNLINKAT
    svc #0
    b 5f
2:  mov x0, #SIGCHLD
    mov x1, #0
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x8, #L64_CLONE
    svc #0
    b 5f
3:  mov x0, x1
    mov x1, x2
    mov x2, x3
    mov x3, x7                        // r10 -> x7
    mov x8, #L64_WAIT4
    svc #0
    b 5f
4:  mov x0, x1
    mov x1, x2
    mov x8, #L64_NANOSLEEP
    svc #0
5:  ldp x3, x4, [x28], #16
    ldp x1, x2, [x28], #16
    ret

.global sys_write
sys_write:
    mov x0, x1
    mov x1, x2
    mov x2, x3
    mov x8, #L64_WRITE
    svc #0
    ret

.global sys_read
sys_read:
    mov x0, x1
    mov x1, x2
    mov x2, x3
    mov x8, #L64_READ
    svc #0
    ret

.global sys_open
sys_open:
    mov x0, #AT_FDCWD
    // x1=path, x2=flags, x3=mode
    mov x8, #L64_OPENAT
    svc #0
    ret

.global sys_close
sys_close:
    mov x0, x1
    mov x8, #L64_CLOSE
    svc #0
    ret

// sys_sleep_ns(x1=ns) -> sleeps for x1 nanoseconds (< 1e9) (#599)
.global sys_sleep_ns
sys_sleep_ns:
    stp xzr, x1, [x28, #-16]!
    mov x0, x28
    mov x1, #0
    mov x8, #L64_NANOSLEEP
    svc #0
    add x28, x28, #16
    ret

.global sys_mmap_anon
sys_mmap_anon:
    mov x0, #0
    // x1 = size
    mov x2, #PROT_RW
    mov x3, #MAP_PRIV_ANON
    mov x4, #-1
    mov x5, #0
    mov x8, #L64_MMAP
    svc #0
    ret

.global sys_release_mem
sys_release_mem:
    cbz x1, 1f
    cbz x2, 1f
    mov x0, x1
    movz x9, #4095
    add x1, x2, x9
    bic x1, x1, x9
    movz x2, #4
    movz x8, #233
    svc #0
1:  mov x0, #0
    ret

.global sys_mkdir
sys_mkdir:
    mov x0, #AT_FDCWD
    // x1=path, x2=mode
    mov x8, #L64_MKDIRAT
    svc #0
    ret

.global sys_chmod
sys_chmod:
    mov x0, #AT_FDCWD
    // x1=path, x2=mode
    mov x3, #0
    mov x8, #L64_FCHMODAT
    svc #0
    ret

.global sys_unlink
sys_unlink:
    mov x0, #AT_FDCWD
    // x1=path
    mov x2, #0
    mov x8, #L64_UNLINKAT
    svc #0
    ret

.global sys_rename
sys_rename:
    mov x0, #AT_FDCWD
    // x1=old, x2=new -> renameat(AT_FDCWD, old, AT_FDCWD, new)
    mov x3, x2
    mov x2, #AT_FDCWD
    mov x8, #L64_RENAMEAT
    svc #0
    ret

.global sys_getpid
sys_getpid:
    mov x8, #L64_GETPID
    svc #0
    ret

.global sys_exit
sys_exit:
    mov x0, x1
    mov x8, #L64_EXIT_GROUP
    svc #0
    brk #1

.global sys_replace_mode
sys_replace_mode:
    sub x28, x28, #144
    mov x0, #AT_FDCWD
    // x1=path
    mov x2, x28
    mov x3, #AT_SYMLINK_NOFOLLOW
    mov x8, #L64_NEWFSTATAT
    svc #0
    cmp x0, #0
    b.lt 1f
    ldr w9, [x28, #L64_STAT_NLINK_OFF]
    cmp w9, #1
    b.ne 1f
    ldr w0, [x28, #L64_STAT_MODE_OFF]
    and w9, w0, #0xf000
    cmp w9, #0x8000
    b.ne 1f
    and w0, w0, #0777
    mov w9, #0222
    tst w0, w9
    b.ne 2f
1:  mov w0, #-1
2:  add x28, x28, #144
    ret

.global sys_stat_dev_ino
sys_stat_dev_ino:
    sub x28, x28, #144
    mov x9, x2
    mov x0, #AT_FDCWD
    mov x2, x28
    mov x3, #0
    mov x8, #L64_NEWFSTATAT
    svc #0
    cmp x0, #0
    b.lt 1f
    ldr x10, [x28, #L64_STAT_DEV_OFF]
    str x10, [x9]
    ldr x11, [x28, #L64_STAT_INO_OFF]
    str x11, [x9, #8]
    ldr x0, [x28, #L64_STAT_SIZE_OFF]
    add x28, x28, #144
    ret
1:  mov x0, #-1
    add x28, x28, #144
    ret

// run_elf_in_memory(x1=bin_buf, x2=bin_len) -> x0 (exit code or -1) via memfd_create + execveat (#97, #296, #298)
.global run_elf_in_memory
run_elf_in_memory:
    stp x19, x20, [x28, #-16]!
    stp x21, x22, [x28, #-16]!
    str x30, [x28, #-8]!
    sub x28, x28, #48                 // +0..15: argv[2], +16: status, +24: parent_pid
    mov x20, x1
    mov x21, x2
    adrp x0, .Lmemfd_name
    add x0, x0, :lo12:.Lmemfd_name
    mov x1, #0x11                     // MFD_CLOEXEC | MFD_EXEC (#570)
    mov x8, #L64_MEMFD_CREATE
    svc #0
    cmp x0, #-22                      // -EINVAL on kernels < 6.3
    b.ne 10f
    adrp x0, .Lmemfd_name
    add x0, x0, :lo12:.Lmemfd_name
    mov x1, #1                        // MFD_CLOEXEC
    mov x8, #L64_MEMFD_CREATE
    svc #0
10: cmp x0, #0
    b.lt .Llrem_memfd_err
    mov w19, w0
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    mov w0, w19
    add x1, x20, x22
    sub x2, x21, x22
    mov x8, #L64_WRITE
    svc #0
    cmp x0, #-4
    b.eq 1b
    cmp x0, #0
    b.le .Llrem_write_err
    add x22, x22, x0
    b 1b
2:  mov x8, #L64_GETPID
    svc #0
    str x0, [x28, #24]
    mov x0, #SIGCHLD
    mov x1, #0; mov x2, #0; mov x3, #0; mov x4, #0
    mov x8, #L64_CLONE
    svc #0
    cmp x0, #0
    b.lt .Llrem_fork_err
    b.ne .Llrem_parent
    // Child: die with SIGTERM if parent terminates (#97)
    mov x0, #1                        // PR_SET_PDEATHSIG
    mov x1, #15                       // SIGTERM
    mov x2, #0; mov x3, #0; mov x4, #0
    mov x8, #L64_PRCTL
    svc #0
    mov x8, #L64_GETPPID
    svc #0
    ldr x9, [x28, #24]
    cmp x0, x9
    b.eq 20f
    mov x0, #143
    mov x8, #L64_EXIT_GROUP
    svc #0
    brk #1
20: adrp x20, .Lempty_str
    add x20, x20, :lo12:.Lempty_str
    str x20, [x28]
    str xzr, [x28, #8]
    adrp x10, g_run_argv
    add x10, x10, :lo12:g_run_argv
    ldr x21, [x10]
    cbnz x21, 3f
    mov x21, x28
3:  adrp x10, g_envp
    add x10, x10, :lo12:g_envp
    ldr x22, [x10]
    mov w0, w19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, #AT_EMPTY_PATH
    mov x8, #L64_EXECVEAT
    svc #0
    cmp x0, #-2                       // -ENOENT under QEMU/Rosetta with FD_CLOEXEC (#570)
    b.ne 30f
    mov w0, w19
    mov x1, #2                        // F_SETFD
    mov x2, #0                        // clear FD_CLOEXEC
    mov x8, #L64_FCNTL
    svc #0
    mov w0, w19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, #AT_EMPTY_PATH
    mov x8, #L64_EXECVEAT
    svc #0
30: neg x20, x0
    mov x1, #STDERR_FD; adrp x2, .Llerr_exec; add x2, x2, :lo12:.Llerr_exec; bl write_cstr
    mov x1, #STDERR_FD; mov x2, x20; bl write_u64
    mov x1, #STDERR_FD; adrp x2, .Llerr_pnl; add x2, x2, :lo12:.Llerr_pnl; bl write_cstr
    mov x0, #127
    mov x8, #L64_EXIT_GROUP
    svc #0
    brk #1
.Llrem_parent:
    mov w22, w0
    str wzr, [x28, #16]
4:  mov w0, w22
    add x1, x28, #16
    mov x2, #0
    mov x3, #0
    mov x8, #L64_WAIT4
    svc #0
    cmp x0, #-4
    b.eq 4b
    mov w20, w0
    mov w0, w19
    mov x8, #L64_CLOSE
    svc #0
    cmp w20, #0
    b.lt .Llrem_wait_err
    ldr w0, [x28, #16]
    and w9, w0, #0x7F
    cbz w9, 5f
    mov w1, w9
    bl report_child_signal
    b .Llrem_ret
5:  ubfx w0, w0, #8, #8
    b .Llrem_ret
.Llrem_memfd_err:
    neg x20, x0
    mov x1, #STDERR_FD; adrp x2, .Llerr_memfd; add x2, x2, :lo12:.Llerr_memfd; bl write_cstr
    mov x1, #STDERR_FD; mov x2, x20; bl write_u64
    mov x1, #STDERR_FD; adrp x2, .Llerr_pnl; add x2, x2, :lo12:.Llerr_pnl; bl write_cstr
    b .Llrem_err
.Llrem_write_err:
    mov x1, #STDERR_FD; adrp x2, .Llerr_mwr; add x2, x2, :lo12:.Llerr_mwr; bl write_cstr
    b .Llrem_close_err
.Llrem_fork_err:
    neg x20, x0
    mov x1, #STDERR_FD; adrp x2, .Llerr_fork; add x2, x2, :lo12:.Llerr_fork; bl write_cstr
    mov x1, #STDERR_FD; mov x2, x20; bl write_u64
    mov x1, #STDERR_FD; adrp x2, .Llerr_pnl; add x2, x2, :lo12:.Llerr_pnl; bl write_cstr
    b .Llrem_close_err
.Llrem_wait_err:
    mov x1, #STDERR_FD; adrp x2, .Llerr_wait; add x2, x2, :lo12:.Llerr_wait; bl write_cstr
    b .Llrem_err
.Llrem_close_err:
    mov w0, w19
    mov x8, #L64_CLOSE
    svc #0
.Llrem_err:
    mov x0, #-1
.Llrem_ret:
    add x28, x28, #48
    ldr x30, [x28], #8
    ldp x21, x22, [x28], #16
    ldp x19, x20, [x28], #16
    ret

// sys_spawn_git / sys_spawn_cc / sys_spawn_path (unused sys_spawn_tar removed, #296)
// Searches PATH without a shell, strips ambient Git hook env vars (#160), and forces files ref format (#165).
.global sys_spawn_git
sys_spawn_git:
    mov w9, #1
    b .Lscc_common
.global sys_spawn_cc
sys_spawn_cc:
    mov w9, #0
.Lscc_common:
    stp x19, x20, [x28, #-16]!
    stp x21, x22, [x28, #-16]!
    stp x23, x30, [x28, #-16]!
    sub x28, x28, #544                // +0..511: path buf (512B), +512: status
    mov x20, x1                       // argv
    mov w21, w9                       // 1 for git, 0 for cc

    mov x0, #SIGCHLD
    mov x1, #0; mov x2, #0; mov x3, #0; mov x4, #0
    mov x8, #L64_CLONE
    svc #0
    cmp x0, #0
    b.lt .Lscc_err
    b.ne .Lscc_parent

    // Child: sanitize environment and scan envp for "PATH="
    adrp x9, g_envp
    add x9, x9, :lo12:g_envp
    ldr x22, [x9]                     // child envp
    cbz w21, .Lscc_env_scan

    // Build a filtered child envp with ambient Git repo overrides removed (#160)
    // and GIT_DEFAULT_REF_FORMAT=files appended (#165).
    mov x9, #0
    cbz x22, .Lscc_git_alloc
.Lscc_git_cnt:
    ldr x10, [x22, x9, lsl #3]
    cbz x10, .Lscc_git_alloc
    add x9, x9, #1
    b .Lscc_git_cnt
.Lscc_git_alloc:
    lsl x1, x9, #3
    add x1, x1, #16                   // kept entries + GIT_DEFAULT_REF_FORMAT=files + NULL
    bl sys_mmap_anon
    cmp x0, #0
    b.lt .Lscc_missing
    mov x23, x0                       // new envp base
    mov x11, x0                       // write cursor
    cbz x22, .Lscc_git_append
    mov x12, x22                      // read cursor
.Lscc_git_loop:
    ldr x10, [x12], #8
    cbz x10, .Lscc_git_append
    adrp x13, .Lgit_strip_env
    add x13, x13, :lo12:.Lgit_strip_env
.Lscc_git_chk_pref:
    ldrb w14, [x13]
    cbz w14, .Lscc_git_keep
    mov x15, x10
.Lscc_git_cmp_ch:
    ldrb w14, [x13]
    cbz w14, .Lscc_git_loop           // matched a stripped prefix -> skip entry
    ldrb w16, [x15]
    cmp w14, w16
    b.ne .Lscc_git_skip_pref
    add x13, x13, #1
    add x15, x15, #1
    b .Lscc_git_cmp_ch
.Lscc_git_skip_pref:
    ldrb w14, [x13], #1
    cbnz w14, .Lscc_git_skip_pref
    b .Lscc_git_chk_pref
.Lscc_git_keep:
    str x10, [x11], #8
    b .Lscc_git_loop
.Lscc_git_append:
    adrp x10, .Lgit_ref_files
    add x10, x10, :lo12:.Lgit_ref_files
    str x10, [x11]
    str xzr, [x11, #8]
    mov x22, x23                      // use filtered envp

.Lscc_env_scan:
    cbz x22, .Lscc_fallbacks
    mov x19, x22
.Lscc_env_loop:
    ldr x9, [x19], #8
    cbz x9, .Lscc_fallbacks
    ldrb w10, [x9]
    cmp w10, #'P'
    b.ne .Lscc_env_loop
    ldrb w10, [x9, #1]
    cmp w10, #'A'
    b.ne .Lscc_env_loop
    ldrb w10, [x9, #2]
    cmp w10, #'T'
    b.ne .Lscc_env_loop
    ldrb w10, [x9, #3]
    cmp w10, #'H'
    b.ne .Lscc_env_loop
    ldrb w10, [x9, #4]
    cmp w10, #'='
    b.ne .Lscc_env_loop

    add x19, x9, #5                   // start of PATH value
.Lscc_dir_loop:
    ldrb w10, [x19]
    cbz w10, .Lscc_fallbacks
    mov x11, x28                      // path buf (512B)
    mov x12, #0                       // dir length
.Lscc_copy_dir:
    ldrb w10, [x19]
    cbz w10, .Lscc_try_dir
    cmp w10, #':'
    b.eq .Lscc_try_dir_colon
    cmp x12, #500
    b.hs .Lscc_skip_rest
    strb w10, [x11, x12]
    add x12, x12, #1
    add x19, x19, #1
    b .Lscc_copy_dir
.Lscc_skip_rest:
    add x19, x19, #1
    ldrb w10, [x19]
    cbz w10, .Lscc_fallbacks
    cmp w10, #':'
    b.ne .Lscc_skip_rest
    add x19, x19, #1
    b .Lscc_dir_loop
.Lscc_try_dir_colon:
    add x19, x19, #1
.Lscc_try_dir:
    cbz x12, .Lscc_dir_loop
    mov w10, #'/'
    strb w10, [x11, x12]
    add x13, x11, x12
    add x13, x13, #1
    add x14, x28, #512
    ldr x15, [x20]                    // argv[0]
1:  cmp x13, x14
    b.hs .Lscc_missing
    ldrb w10, [x15], #1
    strb w10, [x13], #1
    cbnz w10, 1b
    mov x0, x28
    mov x1, x20
    mov x2, x22
    mov x8, #L64_EXECVE
    svc #0
    b .Lscc_dir_loop

.Lscc_fallbacks:
    ldr x10, [x20]
    ldrb w10, [x10]
    cmp w10, #'c'
    b.ne .Lscc_missing
    adrp x0, .Lcc_fb1
    add x0, x0, :lo12:.Lcc_fb1
    mov x1, x20
    mov x2, x22
    mov x8, #L64_EXECVE
    svc #0
    adrp x0, .Lcc_fb2
    add x0, x0, :lo12:.Lcc_fb2
    mov x1, x20
    mov x2, x22
    mov x8, #L64_EXECVE
    svc #0
.Lscc_missing:
    mov x0, #127
    mov x8, #L64_EXIT_GROUP
    svc #0
    brk #1

.Lscc_parent:
    mov w19, w0
    str wzr, [x28, #512]
2:  mov w0, w19
    add x1, x28, #512
    mov x2, #0
    mov x3, #0
    mov x8, #L64_WAIT4
    svc #0
    cmp x0, #-4
    b.eq 2b
    cmp x0, #0
    b.lt .Lscc_err
    ldr w0, [x28, #512]
    tst w0, #0x7F
    b.ne .Lscc_err
    ubfx w0, w0, #8, #8
    b .Lscc_ret
.Lscc_err:
    mov w0, #-1
.Lscc_ret:
    add x28, x28, #544
    ldp x23, x30, [x28], #16
    ldp x21, x22, [x28], #16
    ldp x19, x20, [x28], #16
    ret

.global sys_spawn_path
sys_spawn_path:
    stp x19, x20, [x28, #-16]!
    str x30, [x28, #-8]!
    sub x28, x28, #32                 // +0: status, +8: parent_pid
    mov x20, x1
    mov x8, #L64_GETPID
    svc #0
    str x0, [x28, #8]
    mov x0, #SIGCHLD
    mov x1, #0; mov x2, #0; mov x3, #0; mov x4, #0
    mov x8, #L64_CLONE
    svc #0
    cmp x0, #0
    b.lt 8f
    b.ne 1f
    mov x0, #1                        // PR_SET_PDEATHSIG
    mov x1, #15                       // SIGTERM
    mov x2, #0; mov x3, #0; mov x4, #0
    mov x8, #L64_PRCTL
    svc #0
    mov x8, #L64_GETPPID
    svc #0
    ldr x9, [x28, #8]
    cmp x0, x9
    b.eq 10f
    mov x0, #143
    mov x8, #L64_EXIT_GROUP
    svc #0
    brk #1
10: mov x0, x20
    adrp x9, g_run_argv
    add x9, x9, :lo12:g_run_argv
    ldr x1, [x9]
    adrp x9, g_envp
    add x9, x9, :lo12:g_envp
    ldr x2, [x9]
    mov x8, #L64_EXECVE
    svc #0
    neg x20, x0
    mov x1, #STDERR_FD; adrp x2, .Llerr_exec; add x2, x2, :lo12:.Llerr_exec; bl write_cstr
    mov x1, #STDERR_FD; mov x2, x20; bl write_u64
    mov x1, #STDERR_FD; adrp x2, .Llerr_pnl; add x2, x2, :lo12:.Llerr_pnl; bl write_cstr
    mov x0, #127
    mov x8, #L64_EXIT_GROUP
    svc #0
    brk #1
1:  mov w19, w0
2:  mov w0, w19
    mov x1, x28
    mov x2, #0
    mov x3, #0
    mov x8, #L64_WAIT4
    svc #0
    cmp x0, #-4
    b.eq 2b
    cmp x0, #0
    b.lt 8f
    ldr w0, [x28]
    and w9, w0, #0x7F
    cbz w9, 3f
    add w0, w9, #128
    b 9f
3:  ubfx w0, w0, #8, #8
    b 9f
8:  mov w0, #-1
9:  add x28, x28, #32
    ldr x30, [x28], #8
    ldp x19, x20, [x28], #16
    ret

.section .rodata
.Lgit_strip_env:
    .asciz "GIT_INDEX_FILE="
    .asciz "GIT_OBJECT_DIRECTORY="
    .asciz "GIT_ALTERNATE_OBJECT_DIRECTORIES="
    .asciz "GIT_COMMON_DIR="
    .asciz "GIT_DEFAULT_REF_FORMAT="
    .byte 0
.Lgit_ref_files: .asciz "GIT_DEFAULT_REF_FORMAT=files"
.Lcc_fb1:        .asciz "/usr/bin/cc"
.Lcc_fb2:        .asciz "/run/current-system/sw/bin/cc"
.Lmemfd_name: .asciz "luma_run"
.Lempty_str:  .asciz ""
.Llerr_memfd: .asciz "error: failed to create in-memory executable (memfd_create errno "
.Llerr_mwr:   .asciz "error: failed to write in-memory executable\n"
.Llerr_fork:  .asciz "error: failed to fork process (errno "
.Llerr_wait:  .asciz "error: failed waiting for program\n"
.Llerr_exec:  .asciz "error: could not start the program (errno "
.Llerr_pnl:   .asciz ")\n"
