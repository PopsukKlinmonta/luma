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
.equ L64_GETPID,         172
.equ L64_CLONE,          220
.equ L64_EXECVE,         221
.equ L64_MMAP,           222
.equ L64_MPROTECT,       226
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

.global multicore_detect
multicore_detect:
    adrp x9, g_cpu_count
    add x9, x9, :lo12:g_cpu_count
    mov x10, #1
    str x10, [x9]
    ret

// Bridge for the inline x86_64 system calls in compiler/entry/main.s.
//   x0=35 (SYS_NANOSLEEP) sleeps for the requested interval in x1.
//   x0=84 (SYS_RMDIR): unlinkat(AT_FDCWD, x1=path, AT_REMOVEDIR)
//   x0=57 (SYS_FORK):  clone(SIGCHLD, 0, 0, 0, 0)
//   x0=61 (SYS_WAIT4): wait4(x1=pid, x2=status, x3=opts, x7=rusage)
.global sys_linux_x64_syscall_shim
sys_linux_x64_syscall_shim:
    cmp x0, #84
    b.eq 1f
    cmp x0, #57
    b.eq 2f
    cmp x0, #61
    b.eq 3f
    cmp x0, #35                       // x86-64 nanosleep
    b.eq 4f
    mov x0, #-38                      // -ENOSYS
    ret
1:  mov x0, #AT_FDCWD
    // x1 = path
    mov x2, #AT_REMOVEDIR
    mov x8, #L64_UNLINKAT
    svc #0
    ret
2:  mov x0, #SIGCHLD
    mov x1, #0
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x8, #L64_CLONE
    svc #0
    ret
3:  mov x0, x1
    mov x1, x2
    mov x2, x3
    mov x3, x7                        // r10 -> x7
    mov x8, #L64_WAIT4
    svc #0
    ret
4:  mov x0, x1
    mov x1, x2
    mov x8, #L64_NANOSLEEP
    svc #0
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

.global sys_fstat
sys_fstat:
    mov x0, x1
    mov x1, x2
    mov x8, #L64_FSTAT
    svc #0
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

.global sys_mprotect_none
sys_mprotect_none:
    mov x0, x1
    mov x1, x2
    mov x2, #0
    mov x8, #L64_MPROTECT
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

.global write_cstr
write_cstr:
    mov x0, x1
    mov x1, x2
    mov x9, x2
1:  ldrb w10, [x9], #1
    cbnz w10, 1b
    sub x2, x9, x1
    sub x2, x2, #1
    mov x8, #L64_WRITE
    svc #0
    ret

.global write_u64
write_u64:
    sub x28, x28, #32
    add x9, x28, #31
    mov x10, x9
    mov x11, x2
    mov x12, #10
    cbnz x11, 1f
    mov w13, #'0'
    strb w13, [x10, #-1]!
    b 2f
1:  udiv x13, x11, x12
    msub x14, x13, x12, x11
    add w14, w14, #'0'
    strb w14, [x10, #-1]!
    mov x11, x13
    cbnz x11, 1b
2:  mov x0, x1
    mov x1, x10
    sub x2, x9, x10
    mov x8, #L64_WRITE
    svc #0
    add x28, x28, #32
    ret

.global read_entire_file
read_entire_file:
    stp x19, x20, [x28, #-16]!
    stp x21, x22, [x28, #-16]!
    sub x28, x28, #144
    mov x20, x2
    mov x21, x3
    mov x0, #AT_FDCWD
    mov x2, #O_RDONLY
    mov x3, #0
    mov x8, #L64_OPENAT
    svc #0
    cmp x0, #0
    b.lt .Llref_err
    mov w19, w0
    mov w0, w19
    mov x1, x28
    mov x8, #L64_FSTAT
    svc #0
    cmp x0, #0
    b.lt .Llref_close_err
    ldr x22, [x28, #L64_STAT_SIZE_OFF]
    cmp x22, x21
    b.hs .Llref_close_err
    mov x21, #0
.Llref_loop:
    cmp x21, x22
    b.hs .Llref_done
    mov w0, w19
    add x1, x20, x21
    sub x2, x22, x21
    mov x8, #L64_READ
    svc #0
    cmp x0, #0
    b.le .Llref_close_err
    add x21, x21, x0
    b .Llref_loop
.Llref_done:
    strb wzr, [x20, x21]
    mov w0, w19
    mov x8, #L64_CLOSE
    svc #0
    mov x0, x21
    b .Llref_ret
.Llref_close_err:
    mov w0, w19
    mov x8, #L64_CLOSE
    svc #0
.Llref_err:
    mov x0, #-1
.Llref_ret:
    add x28, x28, #144
    ldp x21, x22, [x28], #16
    ldp x19, x20, [x28], #16
    ret

.global write_entire_file
write_entire_file:
    stp x19, x20, [x28, #-16]!
    stp x21, x22, [x28, #-16]!
    mov x20, x2
    mov x21, x3
    mov x0, #AT_FDCWD
    mov x2, #O_WCT
    mov x3, x4
    mov x8, #L64_OPENAT
    svc #0
    cmp x0, #0
    b.lt .Llwef_ret                // preserve -errno for the build command
    mov w19, w0
    mov x22, #0
.Llwef_loop:
    cmp x22, x21
    b.hs .Llwef_done
    mov w0, w19
    add x1, x20, x22
    sub x2, x21, x22
    mov x8, #L64_WRITE
    svc #0
    cmp x0, #0
    b.le .Llwef_close_err
    add x22, x22, x0
    b .Llwef_loop
.Llwef_done:
    mov w0, w19
    mov x8, #L64_CLOSE
    svc #0
    mov x0, #0
    b .Llwef_ret
.Llwef_close_err:
    mov w0, w19
    mov x8, #L64_CLOSE
    svc #0
    mov x0, #-1
.Llwef_ret:
    ldp x21, x22, [x28], #16
    ldp x19, x20, [x28], #16
    ret

// run_elf_in_memory(x1=bin_buf, x2=bin_len) -> x0 (exit code or -1) via memfd_create + execveat
.global run_elf_in_memory
run_elf_in_memory:
    stp x19, x20, [x28, #-16]!
    stp x21, x22, [x28, #-16]!
    str x30, [x28, #-8]!
    sub x28, x28, #32
    mov x20, x1
    mov x21, x2
    adrp x0, .Lmemfd_name
    add x0, x0, :lo12:.Lmemfd_name
    mov x1, #0
    mov x8, #L64_MEMFD_CREATE
    svc #0
    cmp x0, #0
    b.lt .Llrem_err
    mov w19, w0
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    mov w0, w19
    add x1, x20, x22
    sub x2, x21, x22
    mov x8, #L64_WRITE
    svc #0
    cmp x0, #0
    b.le .Llrem_close_err
    add x22, x22, x0
    b 1b
2:  mov x0, #SIGCHLD
    mov x1, #0; mov x2, #0; mov x3, #0; mov x4, #0
    mov x8, #L64_CLONE
    svc #0
    cmp x0, #0
    b.lt .Llrem_close_err
    b.ne .Llrem_parent
    // Child
    adrp x9, .Lempty_str
    add x9, x9, :lo12:.Lempty_str
    str x9, [x28]
    str xzr, [x28, #8]
    adrp x10, g_run_argv
    add x10, x10, :lo12:g_run_argv
    ldr x2, [x10]
    cbnz x2, 3f
    mov x2, x28
3:  adrp x10, g_envp
    add x10, x10, :lo12:g_envp
    ldr x3, [x10]
    mov w0, w19
    mov x1, x9
    mov x4, #AT_EMPTY_PATH
    mov x8, #L64_EXECVEAT
    svc #0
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
    b.lt .Llrem_err
    ldr w0, [x28, #16]
    and w9, w0, #0x7F
    cbz w9, 5f
    add w0, w9, #128
    b .Llrem_ret
5:  ubfx w0, w0, #8, #8
    b .Llrem_ret
.Llrem_close_err:
    mov w0, w19
    mov x8, #L64_CLOSE
    svc #0
.Llrem_err:
    mov x0, #-1
.Llrem_ret:
    add x28, x28, #32
    ldr x30, [x28], #8
    ldp x21, x22, [x28], #16
    ldp x19, x20, [x28], #16
    ret

// sys_spawn_tar / sys_spawn_git / sys_spawn_cc / sys_spawn_path
.global sys_spawn_tar
sys_spawn_tar:
.global sys_spawn_git
sys_spawn_git:
.global sys_spawn_cc
sys_spawn_cc:
    stp x19, x20, [x28, #-16]!
    str x30, [x28, #-8]!
    sub x28, x28, #16
    mov x20, x1
    mov x0, #SIGCHLD
    mov x1, #0; mov x2, #0; mov x3, #0; mov x4, #0
    mov x8, #L64_CLONE
    svc #0
    cmp x0, #0
    b.lt 8f
    b.ne 1f
    ldr x0, [x20]
    mov x1, x20
    adrp x9, g_envp
    add x9, x9, :lo12:g_envp
    ldr x2, [x9]
    mov x8, #L64_EXECVE
    svc #0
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
    tst w0, #0x7F
    b.ne 8f
    ubfx w0, w0, #8, #8
    b 9f
8:  mov w0, #-1
9:  add x28, x28, #16
    ldr x30, [x28], #8
    ldp x19, x20, [x28], #16
    ret

.global sys_spawn_path
sys_spawn_path:
    stp x19, x20, [x28, #-16]!
    str x30, [x28, #-8]!
    sub x28, x28, #16
    mov x20, x1
    mov x0, #SIGCHLD
    mov x1, #0; mov x2, #0; mov x3, #0; mov x4, #0
    mov x8, #L64_CLONE
    svc #0
    cmp x0, #0
    b.lt 8f
    b.ne 1f
    mov x0, x20
    adrp x9, g_run_argv
    add x9, x9, :lo12:g_run_argv
    ldr x1, [x9]
    adrp x9, g_envp
    add x9, x9, :lo12:g_envp
    ldr x2, [x9]
    mov x8, #L64_EXECVE
    svc #0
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
9:  add x28, x28, #16
    ldr x30, [x28], #8
    ldp x19, x20, [x28], #16
    ret

.section .rodata
.Lmemfd_name: .asciz "luma_run"
.Lempty_str:  .asciz ""
