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
// Maps a dedicated 4 MiB software stack (+ 16 KiB guard page) for x28 and leaves
// hardware sp untouched so libSystem calls work under ulimit -s <= 4 MiB (#551).
.global _main
_main:
    mov w19, w0                       // save zero-extended argc
    mov x20, x1                       // save argv
    mov x21, x2                       // save envp
    movz x22, #0x4000                 // 16 KiB guard page
    movk x22, #0x40, lsl #16          // + 4 MiB software stack = 0x404000
    mov x0, #0
    mov x1, x22
    movz x2, #PROT_RW
    movz x3, #DARWIN_MAP_PRIV_ANON
    mov x4, #-1
    mov x5, #0
    movz x16, #197                    // direct XNU mmap
    svc #0x80
    b.cc 1f
    mov x0, #1
    movz x16, #1                      // direct XNU exit
    svc #0x80
    brk #1
1:  mov x23, x0                       // save mapping base
    movz x1, #0x4000                  // bottom 16 KiB page
    mov x2, #0                        // PROT_NONE guard page
    movz x16, #74                     // direct XNU mprotect
    svc #0x80
    add x28, x23, x22                 // top of 4 MiB software stack (16B aligned)
    mov x1, x19                       // rdi = zero-extended argc
    mov x2, x20                       // rsi = argv
    mov x3, x21                       // rdx = envp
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

// multicore_detect() -> stores logical CPU count via sysctlbyname("hw.logicalcpu") (#552)
.global multicore_detect
multicore_detect:
    str x30, [x28, #-8]!
    sub x28, x28, #16
    mov w9, #1
    str w9, [x28]                     // ncpu = 1 (fallback)
    mov x9, #4
    str x9, [x28, #8]                 // len = 4
    adrp x0, .Lsc_ncpu@PAGE
    add x0, x0, .Lsc_ncpu@PAGEOFF
    mov x1, x28                       // &ncpu
    add x2, x28, #8                   // &len
    mov x3, #0
    mov x4, #0
    bl _sysctlbyname
    ldrsw x10, [x28]
    cmp w0, #0
    b.ne 1f
    cmp x10, #1
    b.ge 2f
1:  mov x10, #1
2:  adrp x9, g_cpu_count@PAGE
    add x9, x9, g_cpu_count@PAGEOFF
    str x10, [x9]
    add x28, x28, #16
    ldr x30, [x28], #8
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
    neg x0, x0
3:  ret

// sys_close(x1=fd) -> x0 (direct XNU close_nocancel #399)
.global sys_close
sys_close:
    mov x0, x1
    movz x16, #399
    svc #0x80
    b.cc 1f
    neg x0, x0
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

// sys_rmdir(x1=path) -> x0 (direct XNU rmdir #137)
.global sys_rmdir
sys_rmdir:
    mov x0, x1
    movz x16, #137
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

// write_cstr, write_u64, read_entire_file, write_entire_file, report_child_signal
// are provided by compiler/common/str.s (shared across all 6 hosts).

// C-ABI signal handler (invoked on hardware sp): forwards SIGINT/SIGTERM/SIGHUP to child (#97)
.section __DATA,__bss
.p2align 3
g_dar_run_seq:   .quad 0
g_dar_child_pid: .long 0
g_dar_got_sig:   .long 0

.section __TEXT,__text,regular,pure_instructions
.p2align 2
darwin_fwd_sig:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    adrp x9, g_dar_got_sig@PAGE
    str w0, [x9, g_dar_got_sig@PAGEOFF]
    adrp x9, g_dar_child_pid@PAGE
    ldr w9, [x9, g_dar_child_pid@PAGEOFF]
    cbz w9, 1f
    mov w1, w0                        // sig
    mov w0, w9                        // child pid
    movz x16, #37                     // direct XNU kill(pid, sig) #37 (async-signal-safe)
    svc #0x80
1:  ldp x29, x30, [sp], #16
    ret

// run_elf_in_memory(x1=bin_buf, x2=bin_len) -> x0 (child exit code or -1)
// Creates a private O_CREAT|O_EXCL 0700 Mach-O in /tmp/luma_run_<pid>_<seq>, installs
// signal forwarding, forks/execs, waits across EINTR, and always unlinks it (#97, #297, #298).
.global run_elf_in_memory
run_elf_in_memory:
    stp x19, x20, [x28, #-16]!
    stp x21, x22, [x28, #-16]!
    str x30, [x28, #-8]!
    // Frame on x28 (192 bytes):
    //   +0..63:    path "/tmp/luma_run_<pid>_<seq>"
    //   +64..79:   argv[2]
    //   +80..83:   status
    //   +88..103:  new struct sigaction (16B)
    //   +104..119: old SIGINT sigaction (16B)
    //   +120..135: old SIGTERM sigaction (16B)
    //   +136..151: old SIGHUP sigaction (16B)
    //   +160..191: decimal digits scratch
    sub x28, x28, #192
    mov x20, x1                       // bin_buf
    mov x21, x2                       // bin_len

    movz x16, #20                     // getpid
    svc #0x80
    mov w22, w0
    mov w19, #0                       // attempt counter (0..63)

.Lrem_mktemp:
    // Copy "/tmp/luma_run_" (14 bytes) into [x28]
    adrp x9, .Ldtmp_pref@PAGE
    add x9, x9, .Ldtmp_pref@PAGEOFF
    ldr x10, [x9]
    str x10, [x28]
    ldr x10, [x9, #6]
    str x10, [x28, #6]

    // Format pid decimal into [x28+14..]
    add x9, x28, #191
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
    mov w14, #'_'
    strb w14, [x13], #1

    // Format monotonic seq into [x13..]
    adrp x9, g_dar_run_seq@PAGE
    add x9, x9, g_dar_run_seq@PAGEOFF
    ldr x10, [x9]
    add x14, x10, #1
    str x14, [x9]
    add x9, x28, #191
    mov x11, #10
    mov w12, #0
4:  udiv x15, x10, x11
    msub x14, x15, x11, x10
    add w14, w14, #'0'
    strb w14, [x9, #-1]!
    add w12, w12, #1
    mov x10, x15
    cbnz x10, 4b
5:  ldrb w14, [x9], #1
    strb w14, [x13], #1
    subs w12, w12, #1
    b.ne 5b
    strb wzr, [x13]

    // Create exclusively with O_WRONLY|O_CREAT|O_EXCL mode 0700 (no symlink following, fresh vnode)
    mov x0, x28
    movz w1, #DARWIN_O_WCX
    movz w2, #0700
    movz x16, #398                    // open_nocancel
    svc #0x80
    b.cc .Lrem_opened
    cmp x0, #17                       // EEXIST
    b.ne .Lrem_open_err
    add w19, w19, #1
    cmp w19, #64
    b.lo .Lrem_mktemp
    b .Lrem_open_err

.Lrem_opened:
    mov w22, w0                       // fd
    mov x19, #0                       // bytes written
.Lrem_wloop:
    cmp x19, x21
    b.hs .Lrem_wclose
    mov w0, w22
    add x1, x20, x19
    sub x2, x21, x19
    movz x16, #397                    // write_nocancel
    svc #0x80
    b.cc 6f
    cmp x0, #4                        // EINTR
    b.eq .Lrem_wloop
    b .Lrem_wclose_err
6:  cbz x0, .Lrem_wclose_err
    add x19, x19, x0
    b .Lrem_wloop
.Lrem_wclose_err:
    mov w0, w22
    movz x16, #399                    // close_nocancel
    svc #0x80
    b .Lrem_write_err
.Lrem_wclose:
    mov w0, w22
    movz x16, #399                    // close_nocancel
    svc #0x80
    b.cs .Lrem_write_err

    // Reset signal-forwarding state and install handlers for SIGINT(2), SIGTERM(15), SIGHUP(1)
    adrp x9, g_dar_child_pid@PAGE
    str wzr, [x9, g_dar_child_pid@PAGEOFF]
    adrp x9, g_dar_got_sig@PAGE
    str wzr, [x9, g_dar_got_sig@PAGEOFF]

    adrp x9, darwin_fwd_sig@PAGE
    add x9, x9, darwin_fwd_sig@PAGEOFF
    str x9, [x28, #88]
    str xzr, [x28, #96]               // sa_mask = 0, sa_flags = 0 (no SA_RESTART)

    mov w0, #2                        // SIGINT
    add x1, x28, #88
    add x2, x28, #104
    bl _sigaction
    mov w0, #15                       // SIGTERM
    add x1, x28, #88
    add x2, x28, #120
    bl _sigaction
    mov w0, #1                        // SIGHUP
    add x1, x28, #88
    add x2, x28, #136
    bl _sigaction

    // If signal arrived before fork, skip spawning and clean up immediately
    adrp x9, g_dar_got_sig@PAGE
    ldr w20, [x9, g_dar_got_sig@PAGEOFF]
    cbnz w20, .Lrem_sig_abort

    bl _fork
    cmp w0, #0
    b.lt .Lrem_fork_err
    b.ne .Lrem_parent

    // Child process: restore default signal handlers before execve
    str xzr, [x28, #88]               // SIG_DFL = 0
    str xzr, [x28, #96]
    mov w0, #2
    add x1, x28, #88
    mov x2, #0
    bl _sigaction
    mov w0, #15
    add x1, x28, #88
    mov x2, #0
    bl _sigaction
    mov w0, #1
    add x1, x28, #88
    mov x2, #0
    bl _sigaction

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
    mov x1, #STDERR_FD
    adrp x2, .Lderr_exec@PAGE
    add x2, x2, .Lderr_exec@PAGEOFF
    bl write_cstr
    mov x0, #127
    movz x16, #1
    svc #0x80
    brk #1

.Lrem_parent:
    mov w19, w0                       // child pid
    adrp x9, g_dar_child_pid@PAGE
    str w19, [x9, g_dar_child_pid@PAGEOFF]
    // Close race window: if signal arrived right after fork, forward it now
    adrp x9, g_dar_got_sig@PAGE
    ldr w20, [x9, g_dar_got_sig@PAGEOFF]
    cbz w20, .Lrem_wait_loop
    mov w0, w19
    mov w1, w20
    movz x16, #37                     // kill(child, sig)
    svc #0x80

.Lrem_wait_loop:
    str wzr, [x28, #80]
    mov w0, w19
    add x1, x28, #80
    mov w2, #0
    mov x3, #0
    movz x16, #7                      // direct XNU wait4(pid, &status, 0, NULL)
    svc #0x80
    b.cc .Lrem_wait_done
    cmp w0, #4                        // EINTR
    b.eq .Lrem_wait_loop
    mov w19, #-1
    b .Lrem_cleanup
.Lrem_wait_done:
    mov w19, w0

.Lrem_cleanup:
    adrp x9, g_dar_child_pid@PAGE
    str wzr, [x9, g_dar_child_pid@PAGEOFF]
    // Restore original signal handlers
    mov w0, #2
    add x1, x28, #104
    mov x2, #0
    bl _sigaction
    mov w0, #15
    add x1, x28, #120
    mov x2, #0
    bl _sigaction
    mov w0, #1
    add x1, x28, #136
    mov x2, #0
    bl _sigaction
    // Always unlink temp binary
    mov x0, x28
    movz x16, #10
    svc #0x80

    // If parent received SIGINT/SIGTERM/SIGHUP, re-raise cleanly now that child & temp file are gone
    adrp x9, g_dar_got_sig@PAGE
    ldr w20, [x9, g_dar_got_sig@PAGEOFF]
    cbz w20, .Lrem_chk_wait
    movz x16, #20                     // getpid
    svc #0x80
    mov w1, w20
    movz x16, #37                     // kill(self, sig)
    svc #0x80
    add w0, w20, #128
    b .Lrem_ret

.Lrem_chk_wait:
    cmp w19, #0
    b.lt .Lrem_wait_err

    ldr w0, [x28, #80]
    and w9, w0, #0x7F
    cbz w9, .Lrem_exited

    mov w1, w9
    bl report_child_signal
    b .Lrem_ret

.Lrem_exited:
    ubfx w0, w0, #8, #8
    b .Lrem_ret

.Lrem_sig_abort:
    mov w0, #2
    add x1, x28, #104
    mov x2, #0
    bl _sigaction
    mov w0, #15
    add x1, x28, #120
    mov x2, #0
    bl _sigaction
    mov w0, #1
    add x1, x28, #136
    mov x2, #0
    bl _sigaction
    mov x0, x28
    movz x16, #10
    svc #0x80
    movz x16, #20
    svc #0x80
    mov w1, w20
    movz x16, #37
    svc #0x80
    add w0, w20, #128
    b .Lrem_ret

.Lrem_write_err:
    // Remove any partial file we created, then report error (#297, #298)
    mov x0, x28
    movz x16, #10
    svc #0x80
.Lrem_open_err:
    mov x1, #STDERR_FD
    adrp x2, .Lderr_write@PAGE
    add x2, x2, .Lderr_write@PAGEOFF
    bl write_cstr
    mov x1, #STDERR_FD
    mov x2, x28
    bl write_cstr
    mov x1, #STDERR_FD
    adrp x2, .Lderr_nl@PAGE
    add x2, x2, .Lderr_nl@PAGEOFF
    bl write_cstr
    b .Lrem_err

.Lrem_fork_err:
    mov w0, #2
    add x1, x28, #104
    mov x2, #0
    bl _sigaction
    mov w0, #15
    add x1, x28, #120
    mov x2, #0
    bl _sigaction
    mov w0, #1
    add x1, x28, #136
    mov x2, #0
    bl _sigaction
    mov x0, x28
    movz x16, #10
    svc #0x80
    mov x1, #STDERR_FD
    adrp x2, .Lderr_fork@PAGE
    add x2, x2, .Lderr_fork@PAGEOFF
    bl write_cstr
    b .Lrem_err

.Lrem_wait_err:
    mov x1, #STDERR_FD
    adrp x2, .Lderr_wait@PAGE
    add x2, x2, .Lderr_wait@PAGEOFF
    bl write_cstr
.Lrem_err:
    mov x0, #-1
.Lrem_ret:
    add x28, x28, #192
    ldr x30, [x28], #8
    ldp x21, x22, [x28], #16
    ldp x19, x20, [x28], #16
    ret

// sys_spawn_git(x1=argv) -> w0 (strips ambient Git hook env vars & forces files ref format, issues #160/#165)
.global sys_spawn_git
sys_spawn_git:
    mov x9, #1
    b .Lspawn_common
// sys_spawn_cc(x1=argv) -> w0 (exit code or -1)
.global sys_spawn_cc
sys_spawn_cc:
    mov x9, #0
.Lspawn_common:
    stp x19, x20, [x28, #-16]!
    stp x21, x30, [x28, #-16]!
    sub x28, x28, #16
    mov x20, x1
    mov x21, x9
    bl _fork
    cmp w0, #0
    b.lt 8f
    b.ne 1f
    cbz x21, 0f
    adrp x0, .Lenv_git_idx@PAGE
    add x0, x0, .Lenv_git_idx@PAGEOFF
    bl _unsetenv
    adrp x0, .Lenv_git_obj@PAGE
    add x0, x0, .Lenv_git_obj@PAGEOFF
    bl _unsetenv
    adrp x0, .Lenv_git_alt@PAGE
    add x0, x0, .Lenv_git_alt@PAGEOFF
    bl _unsetenv
    adrp x0, .Lenv_git_com@PAGE
    add x0, x0, .Lenv_git_com@PAGEOFF
    bl _unsetenv
    adrp x0, .Lenv_git_ref@PAGE
    add x0, x0, .Lenv_git_ref@PAGEOFF
    adrp x1, .Lenv_files@PAGE
    add x1, x1, .Lenv_files@PAGEOFF
    mov w2, #1
    bl _setenv
0:  ldr x0, [x20]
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
    ldp x21, x30, [x28], #16
    ldp x19, x20, [x28], #16
    ret
.section __TEXT,__const
.Lenv_git_idx: .asciz "GIT_INDEX_FILE"
.Lenv_git_obj: .asciz "GIT_OBJECT_DIRECTORY"
.Lenv_git_alt: .asciz "GIT_ALTERNATE_OBJECT_DIRECTORIES"
.Lenv_git_com: .asciz "GIT_COMMON_DIR"
.Lenv_git_ref: .asciz "GIT_DEFAULT_REF_FORMAT"
.Lenv_files:   .asciz "files"
.section __TEXT,__text,regular,pure_instructions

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
    mov x1, #STDERR_FD
    adrp x2, .Lderr_exec@PAGE
    add x2, x2, .Lderr_exec@PAGEOFF
    bl write_cstr
    mov x0, #127
    movz x16, #1
    svc #0x80
    brk #1
1:  mov w19, w0
10: mov w0, w19
    mov x1, x28
    mov w2, #0
    mov x3, #0
    movz x16, #7                      // wait4
    svc #0x80
    b.cc 11f
    cmp w0, #4                        // EINTR
    b.eq 10b
    b 8f
11: ldr w0, [x28]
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
.Lsc_ncpu:    .asciz "hw.logicalcpu"
.Ldtmp_pref:  .asciz "/tmp/luma_run_"
.Lderr_write: .asciz "error: failed to write temporary program "
.Lderr_fork:  .asciz "error: failed to fork process\n"
.Lderr_wait:  .asciz "error: failed waiting for program\n"
.Lderr_exec:  .asciz "error: could not start the program\n"
.Lderr_nl:    .asciz "\n"
