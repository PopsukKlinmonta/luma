// compiler/common/sys_darwin_arm64.s - Specially-crafted Native Apple Silicon (ARM64) macOS Host Layer
// Direct XNU *_nocancel syscalls (svc #0x80), zero startup sysctl overhead, zero Rosetta 2.
//
// Compiler internal register ABI (matching tools/x64_to_arm64.py):
//   Args: x1=rdi, x2=rsi, x3=rdx, x4=rcx, x5=r8, x6=r9
//   Ret:  x0=rax
//   Callee-saved: x19..x23, x28 (software stack), x29 (fp), x30 (lr)
//   Hardware sp: 16-byte aligned below x28 for libSystem fork/exec/waitpid calls.

.equ TARGET_MACOS_X64,     9
.equ TARGET_MACOS_ARM64,   10
.equ STDERR_FD,            2
.equ O_WCX,                0xC1
.equ O_WCT,                0x241
.equ DARWIN_O_WCX,         0xA01      // O_WRONLY | O_CREAT | O_EXCL
.equ DARWIN_O_WCT,         0x601      // O_WRONLY | O_CREAT | O_TRUNC
.equ PROT_RW,              3          // PROT_READ | PROT_WRITE
.equ DARWIN_MAP_PRIV_ANON, 0x1002     // MAP_PRIVATE | MAP_ANON
.equ DARWIN_STAT_SIZE_OFF, 96         // offsetof(struct stat, st_size) on macOS arm64

.section __TEXT,__text,regular,pure_instructions
.p2align 2

// Native Apple Silicon macOS entrypoint: dyld passes (w0=argc, x1=argv, x2=envp)
.global _main
_main:
    mov x28, sp
    sub sp, sp, #0x400000             // 4 MiB software stack for compiler, aligned real sp below
    mov x3, x2                        // rdx = envp
    mov x2, x1                        // rsi = argv
    mov w1, w0                        // rdi = zero-extended argc
    mov x29, #0
    b luma_entry

// sys_default_target() -> TARGET_MACOS_ARM64 (0 syscalls, 2 instructions!)
.global sys_default_target
sys_default_target:
    mov w0, #TARGET_MACOS_ARM64
    ret

// sys_is_runnable_target(x1=target) -> w0 (1 for macos-arm64 or macos-x86_64, 0 otherwise)
.global sys_is_runnable_target
sys_is_runnable_target:
    cmp x1, #TARGET_MACOS_ARM64
    ccmp x1, #TARGET_MACOS_X64, #4, ne
    cset w0, eq
    ret

// multicore_detect() -> stores 1 in g_cpu_count (0 syscalls; macOS host runs single-core inline)
.global multicore_detect
multicore_detect:
    adrp x9, g_cpu_count@PAGE
    add x9, x9, g_cpu_count@PAGEOFF
    mov x10, #1
    str x10, [x9]
    ret

// sys_write(x1=fd, x2=buf, x3=len) -> x0 (direct XNU write_nocancel #397)
// Every Apple chip has the SHA-2 instructions.
.global sys_sha256_blocks
sys_sha256_blocks:
.include "compiler/common/sha256_arm64.inc"

.global sys_write
sys_write:
    mov x0, x1
    mov x1, x2
    mov x2, x3
    movz x16, #397
    svc #0x80
    b.cc 1f
    neg x0, x0
1:  ret

// sys_read(x1=fd, x2=buf, x3=len) -> x0 (direct XNU read_nocancel #396)
.global sys_read
sys_read:
    mov x0, x1
    mov x1, x2
    mov x2, x3
    movz x16, #396
    svc #0x80
    b.cc 1f
    neg x0, x0
1:  ret

// sys_open(x1=path, x2=flags, x3=mode) -> x0 (direct XNU open_nocancel #398)
.global sys_open
sys_open:
    mov x0, x1
    mov x1, x2
    mov x2, x3
    cmp w1, #O_WCX
    b.ne 2f
    movz w1, #DARWIN_O_WCX
    b 1f
2:  cmp w1, #O_WCT
    b.ne 1f
    movz w1, #DARWIN_O_WCT
1:  movz x16, #398
    svc #0x80
    b.cc 3f
    mov x0, #-1
3:  ret

// sys_close(x1=fd) -> x0 (direct XNU close_nocancel #399)
.global sys_close
sys_close:
    mov x0, x1
    movz x16, #399
    svc #0x80
    b.cc 1f
    mov x0, #-1
1:  ret

// sys_mmap_anon(x1=size) -> x0 (direct XNU mmap #197)
.global sys_mmap_anon
sys_mmap_anon:
    mov x0, #0
    // x1 already holds size
    movz x2, #PROT_RW
    movz x3, #DARWIN_MAP_PRIV_ANON
    mov x4, #-1
    mov x5, #0
    movz x16, #197
    svc #0x80
    b.cc 1f
    mov x0, #-1
1:  ret

// sys_mprotect_none(x1=addr, x2=len) -> x0 (direct XNU mprotect #74)
.global sys_mprotect_none
sys_mprotect_none:
    mov x0, x1
    mov x1, x2
    mov x2, #0
    movz x16, #74
    svc #0x80
    b.cc 1f
    neg x0, x0
1:  ret

// sys_release_mem(x1=ptr, x2=len) -> x0 (direct XNU madvise #75, MADV_FREE_REUSABLE=7)
.global sys_release_mem
sys_release_mem:
    cbz x1, 1f
    cbz x2, 1f
    mov x0, x1
    movz x9, #16383
    add x1, x2, x9
    bic x1, x1, x9
    movz x2, #7
    movz x16, #75
    svc #0x80
1:  mov x0, #0
    ret

// sys_mkdir(x1=path, x2=mode) -> x0 (direct XNU mkdir #136)
.global sys_mkdir
sys_mkdir:
    mov x0, x1
    mov x1, x2
    movz x16, #136
    svc #0x80
    b.cc 1f
    neg x0, x0
1:  ret

// sys_chmod(x1=path, x2=mode) -> x0 (direct XNU chmod #15)
.global sys_chmod
sys_chmod:
    mov x0, x1
    mov x1, x2
    movz x16, #15
    svc #0x80
    b.cc 1f
    neg x0, x0
1:  ret

// sys_unlink(x1=path) -> x0 (direct XNU unlink #10)
.global sys_unlink
sys_unlink:
    mov x0, x1
    movz x16, #10
    svc #0x80
    b.cc 1f
    neg x0, x0
1:  ret

// sys_rename(x1=old, x2=new) -> x0 (direct XNU rename #128)
.global sys_rename
sys_rename:
    mov x0, x1
    mov x1, x2
    movz x16, #128
    svc #0x80
    b.cc 1f
    neg x0, x0
1:  ret

// sys_getpid() -> x0 (direct XNU getpid #20)
.global sys_getpid
sys_getpid:
    movz x16, #20
    svc #0x80
    ret

// sys_exit(x1=code) -> noreturn (direct XNU exit #1)
.global sys_exit
sys_exit:
    mov x0, x1
    movz x16, #1
    svc #0x80
    brk #1

// sys_replace_mode(x1=path) -> permissions of a writable, unaliased regular file, or -1
.global sys_replace_mode
sys_replace_mode:
    sub x28, x28, #160
    mov x0, x1
    mov x1, x28
    movz x16, #340                    // lstat64
    svc #0x80
    b.cs 1f
    ldrh w9, [x28, #6]                // st_nlink
    cmp w9, #1
    b.ne 1f
    ldrh w0, [x28, #4]                // st_mode
    and w9, w0, #0xf000
    cmp w9, #0x8000                   // S_IFREG
    b.ne 1f
    and w0, w0, #0777
    mov w9, #0222
    tst w0, w9
    b.ne 2f
1:  mov w0, #-1
2:  add x28, x28, #160
    ret

// sys_stat_dev_ino(x1=path, x2=out_16B) -> x0 (file size or -1)
.global sys_stat_dev_ino
sys_stat_dev_ino:
    sub x28, x28, #160
    mov x9, x2                        // out_16B
    mov x0, x1
    mov x1, x28
    movz x16, #338                    // stat64
    svc #0x80
    b.cs 1f
    ldr w10, [x28]                    // st_dev (int32_t at +0)
    str x10, [x9]
    ldr x11, [x28, #8]                // st_ino (uint64_t at +8)
    str x11, [x9, #8]
    ldr x0, [x28, #DARWIN_STAT_SIZE_OFF]
    add x28, x28, #160
    ret
1:  mov x0, #-1
    add x28, x28, #160
    ret

// write_cstr(x1=fd, x2=cstr) -> x0
.global write_cstr
write_cstr:
    mov x0, x1                        // fd
    mov x1, x2                        // cstr
    mov x9, x2
1:  ldrb w10, [x9], #1
    cbnz w10, 1b
    sub x2, x9, x1
    sub x2, x2, #1                    // len
    movz x16, #397
    svc #0x80
    b.cc 2f
    neg x0, x0
2:  ret

// write_u64(x1=fd, x2=value) -> x0
.global write_u64
write_u64:
    sub x28, x28, #32
    add x9, x28, #31                  // end ptr
    mov x10, x9
    mov x11, x2                       // val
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
2:  mov x0, x1                        // fd
    mov x1, x10                       // buf
    sub x2, x9, x10                   // len
    movz x16, #397                    // write_nocancel
    svc #0x80
    add x28, x28, #32
    ret

// read_entire_file(x1=path, x2=dst_buf, x3=max_cap) -> x0 (bytes read or -1)
.global read_entire_file
read_entire_file:
    stp x19, x20, [x28, #-16]!
    stp x21, x22, [x28, #-16]!
    sub x28, x28, #160                // struct stat
    mov x20, x2                       // dst_buf
    mov x21, x3                       // max_cap

    mov x0, x1
    mov x1, #0                        // O_RDONLY
    mov x2, #0
    movz x16, #398                    // open_nocancel
    svc #0x80
    b.cs .Lref_err
    mov w19, w0                       // fd

    mov w0, w19
    mov x1, x28
    movz x16, #339                    // fstat64
    svc #0x80
    b.cs .Lref_close_err

    ldr x22, [x28, #DARWIN_STAT_SIZE_OFF]
    cmp x22, x21
    b.hs .Lref_close_err              // must leave room for NUL terminator

    mov x21, #0                       // total read
.Lref_loop:
    cmp x21, x22
    b.hs .Lref_done
    mov w0, w19
    add x1, x20, x21
    sub x2, x22, x21
    movz x16, #396                    // read_nocancel
    svc #0x80
    b.cs .Lref_close_err
    cmp x0, #0
    b.le .Lref_close_err
    add x21, x21, x0
    b .Lref_loop

.Lref_done:
    strb wzr, [x20, x21]
    mov w0, w19
    movz x16, #399                    // close_nocancel
    svc #0x80
    mov x0, x21
    b .Lref_ret

.Lref_close_err:
    mov w0, w19
    movz x16, #399
    svc #0x80
.Lref_err:
    mov x0, #-1
.Lref_ret:
    add x28, x28, #160
    ldp x21, x22, [x28], #16
    ldp x19, x20, [x28], #16
    ret

// write_entire_file(x1=path, x2=buf, x3=len, x4=mode) -> x0 (0 ok, -1 err)
.global write_entire_file
write_entire_file:
    stp x19, x20, [x28, #-16]!
    stp x21, x22, [x28, #-16]!
    mov x20, x2                       // buf
    mov x21, x3                       // len

    // macOS keeps the signature of an executable that has run. New contents
    // in the same file would be killed at launch, so start a new file.
    mov w9, #0111
    tst w4, w9
    b.eq 1f
    stp x30, x4, [x28, #-16]!
    mov x19, x1
    bl sys_replace_mode               // ordinary file with a single name?
    tbnz w0, #31, 2f
    mov x1, x19
    bl sys_unlink
2:  mov x1, x19
    ldp x30, x4, [x28], #16
1:
    mov x0, x1
    movz x1, #DARWIN_O_WCT
    mov x2, x4                        // mode
    movz x16, #398                    // open_nocancel
    svc #0x80
    b.cs .Lwef_err
    mov w19, w0                       // fd

    mov x22, #0
.Lwef_loop:
    cmp x22, x21
    b.hs .Lwef_done
    mov w0, w19
    add x1, x20, x22
    sub x2, x21, x22
    movz x16, #397                    // write_nocancel
    svc #0x80
    b.cs .Lwef_close_err
    cmp x0, #0
    b.le .Lwef_close_err
    add x22, x22, x0
    b .Lwef_loop

.Lwef_done:
    mov w0, w19
    movz x16, #399                    // close_nocancel
    svc #0x80
    mov x0, #0
    b .Lwef_ret

.Lwef_close_err:
    mov w0, w19
    movz x16, #399
    svc #0x80
.Lwef_err:
    mov x0, #-1
.Lwef_ret:
    ldp x21, x22, [x28], #16
    ldp x19, x20, [x28], #16
    ret

// run_elf_in_memory(x1=bin_buf, x2=bin_len) -> x0 (child exit code or -1)
// Writes ad-hoc signed Mach-O to /tmp/luma_run_<pid>, forks/execs, unlinks.
.global run_elf_in_memory
run_elf_in_memory:
    stp x19, x20, [x28, #-16]!
    stp x21, x22, [x28, #-16]!
    str x30, [x28, #-8]!
    sub x28, x28, #128                // [x28+0..63]: path, [x28+64..79]: argv[2], [x28+80]: status, [x28+96..127]: digits
    mov x20, x1                       // bin_buf
    mov x21, x2                       // bin_len

    movz x16, #20                     // getpid
    svc #0x80
    mov w22, w0

    // Copy "/tmp/luma_run_" (14 bytes) into [x28]
    adrp x9, .Ldtmp_pref@PAGE
    add x9, x9, .Ldtmp_pref@PAGEOFF
    ldr x10, [x9]
    str x10, [x28]
    ldr x10, [x9, #6]
    str x10, [x28, #6]

    // Format pid decimal into [x28+14..]
    add x9, x28, #127
    mov w10, w22
    mov w11, #10
    mov w12, #0
1:  udiv w13, w10, w11
    msub w14, w13, w11, w10
    add w14, w14, #'0'
    strb w14, [x9, #-1]!
    add w12, w12, #1
    mov w10, w13
    cbnz w10, 1b
    add x13, x28, #14
2:  ldrb w14, [x9], #1
    strb w14, [x13], #1
    subs w12, w12, #1
    b.ne 2b
    strb wzr, [x13]

    // Unlink any stale file (macOS caches code signature per vnode)
    mov x0, x28
    movz x16, #10
    svc #0x80

    // write_entire_file(path, bin_buf, bin_len, 0755)
    mov x1, x28
    mov x2, x20
    mov x3, x21
    movz x4, #0755
    bl write_entire_file
    cmp x0, #0
    b.lt .Lrem_err

    bl _fork
    cmp w0, #0
    b.lt .Lrem_unlink_err
    b.ne .Lrem_parent

    // Child process: execve(path, g_run_argv ? g_run_argv : {path, NULL}, g_envp)
    str x28, [x28, #64]
    str xzr, [x28, #72]
    adrp x9, g_run_argv@PAGE
    add x9, x9, g_run_argv@PAGEOFF
    ldr x1, [x9]
    cbnz x1, 3f
    add x1, x28, #64
3:  adrp x9, g_envp@PAGE
    add x9, x9, g_envp@PAGEOFF
    ldr x2, [x9]
    mov x0, x28
    bl _execve
    mov x0, #127
    movz x16, #1
    svc #0x80
    brk #1

.Lrem_parent:
    mov w19, w0                       // child pid
    str wzr, [x28, #80]
    mov w0, w19
    add x1, x28, #80
    mov w2, #0
    bl _waitpid
    mov w19, w0
    // Unlink temp binary
    mov x0, x28
    movz x16, #10
    svc #0x80
    cmp w19, #0
    b.lt .Lrem_err

    ldr w0, [x28, #80]
    and w9, w0, #0x7F
    cbz w9, .Lrem_exited

    // Signal termination report
    mov w20, w9
    mov x1, #STDERR_FD
    adrp x2, .Ldsig_msg@PAGE
    add x2, x2, .Ldsig_msg@PAGEOFF
    bl write_cstr
    mov x1, #STDERR_FD
    mov w2, w20
    bl write_u64
    adrp x2, .Ldsig_other@PAGE
    add x2, x2, .Ldsig_other@PAGEOFF
    cmp w20, #4
    b.ne 1f
    adrp x2, .Ldsig_ill@PAGE
    add x2, x2, .Ldsig_ill@PAGEOFF
1:  cmp w20, #6
    b.ne 2f
    adrp x2, .Ldsig_abrt@PAGE
    add x2, x2, .Ldsig_abrt@PAGEOFF
2:  cmp w20, #10
    b.ne 3f
    adrp x2, .Ldsig_bus@PAGE
    add x2, x2, .Ldsig_bus@PAGEOFF
3:  cmp w20, #8
    b.ne 4f
    adrp x2, .Ldsig_fpe@PAGE
    add x2, x2, .Ldsig_fpe@PAGEOFF
4:  cmp w20, #11
    b.ne 5f
    adrp x2, .Ldsig_segv@PAGE
    add x2, x2, .Ldsig_segv@PAGEOFF
5:  mov x1, #STDERR_FD
    bl write_cstr
    add w0, w20, #128
    b .Lrem_ret

.Lrem_exited:
    ubfx w0, w0, #8, #8
    b .Lrem_ret

.Lrem_unlink_err:
    mov x0, x28
    movz x16, #10
    svc #0x80
.Lrem_err:
    mov x0, #-1
.Lrem_ret:
    add x28, x28, #128
    ldr x30, [x28], #8
    ldp x21, x22, [x28], #16
    ldp x19, x20, [x28], #16
    ret

// sys_spawn_git(x1=argv) / sys_spawn_cc(x1=argv) -> w0 (exit code or -1)
.global sys_spawn_git
sys_spawn_git:
.global sys_spawn_cc
sys_spawn_cc:
    stp x19, x20, [x28, #-16]!
    str x30, [x28, #-8]!
    sub x28, x28, #16
    mov x20, x1
    bl _fork
    cmp w0, #0
    b.lt 8f
    b.ne 1f
    ldr x0, [x20]
    mov x1, x20
    bl _execvp
    mov x0, #127
    movz x16, #1
    svc #0x80
    brk #1
1:  mov x1, x28
    mov w2, #0
    bl _waitpid
    cmp w0, #0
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

// sys_spawn_path(x1=path) -> w0 (exit code or 128+sig or -1)
.global sys_spawn_path
sys_spawn_path:
    stp x19, x20, [x28, #-16]!
    str x30, [x28, #-8]!
    sub x28, x28, #16
    mov x20, x1
    bl _fork
    cmp w0, #0
    b.lt 8f
    b.ne 1f
    mov x0, x20
    adrp x9, g_run_argv@PAGE
    add x9, x9, g_run_argv@PAGEOFF
    ldr x1, [x9]
    bl _execvp
    mov x0, #127
    movz x16, #1
    svc #0x80
    brk #1
1:  mov x1, x28
    mov w2, #0
    bl _waitpid
    cmp w0, #0
    b.lt 8f
    ldr w0, [x28]
    and w9, w0, #0x7F
    cbz w9, 2f
    add w0, w9, #128
    b 9f
2:  ubfx w0, w0, #8, #8
    b 9f
8:  mov w0, #-1
9:  add x28, x28, #16
    ldr x30, [x28], #8
    ldp x19, x20, [x28], #16
    ret

.section __TEXT,__const
.Ldtmp_pref:  .asciz "/tmp/luma_run_"
.Ldsig_msg:   .asciz "error: program terminated by signal "
.Ldsig_ill:   .asciz " (SIGILL: illegal instruction)\n"
.Ldsig_abrt:  .asciz " (SIGABRT: aborted)\n"
.Ldsig_bus:   .asciz " (SIGBUS: bus error)\n"
.Ldsig_fpe:   .asciz " (SIGFPE: integer division by zero or overflow)\n"
.Ldsig_segv:  .asciz " (SIGSEGV: invalid memory access or stack overflow)\n"
.Ldsig_other: .asciz "\n"
