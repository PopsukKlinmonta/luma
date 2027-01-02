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
    leave
    ret

# sys_open(rdi=path, rsi=flags, rdx=mode) -> rax (translates Linux O_WCT -> Darwin O_WCT)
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
    leave
    ret

# sys_close(rdi=fd) -> rax
.global sys_close
sys_close:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _close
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

# sys_mprotect_none(rdi=addr, rsi=len) -> rax
.global sys_mprotect_none
sys_mprotect_none:
    push rbp
    mov rbp, rsp
    and rsp, -16
    xor edx, edx                        # PROT_NONE
    call _mprotect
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

# sys_mkdir(rdi=path, rsi=mode) -> rax
.global sys_mkdir
sys_mkdir:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _mkdir
    leave
    ret

# sys_chmod(rdi=path, rsi=mode) -> rax
.global sys_chmod
sys_chmod:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _chmod
    leave
    ret

# sys_unlink(rdi=path) -> rax
.global sys_unlink
sys_unlink:
    push rbp
    mov rbp, rsp
    and rsp, -16
    call _unlink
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

# write_cstr(rdi=fd, rsi=cstr) -> rax
.global write_cstr
write_cstr:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov rdi, rsi
    call cstr_len
    mov rdi, rbx
    mov rsi, r12
    mov rdx, rax
    call sys_write
    add rsp, 8
    pop r12
    pop rbx
    ret

# write_u64(rdi=fd, rsi=value)
.global write_u64
write_u64:
    push rbp
    mov rbp, rsp
    sub rsp, 48
    mov r8, rdi
    mov rax, rsi
    lea rcx, [rbp - 1]
    mov byte ptr [rcx], 0
    test rax, rax
    jnz .Ldwu_loop
    dec rcx
    mov byte ptr [rcx], '0'
    jmp .Ldwu_emit
.Ldwu_loop:
    xor edx, edx
    mov r9, 10
    div r9
    add dl, '0'
    dec rcx
    mov byte ptr [rcx], dl
    test rax, rax
    jnz .Ldwu_loop
.Ldwu_emit:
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
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 192
    and rsp, -16

    mov r12, rsi
    mov r13, rdx

    xor esi, esi                        # O_RDONLY
    xor edx, edx
    call sys_open
    test eax, eax
    js .Ldref_err
    mov ebx, eax

    mov edi, ebx
    lea rsi, [rbp - 192]
    call _fstat$INODE64
    test eax, eax
    js .Ldref_close_err

    mov r14, qword ptr [rbp - 192 + DARWIN_STAT_SIZE_OFF]
    cmp r14, r13
    jae .Ldref_close_err

    xor r13d, r13d
.Ldref_loop:
    cmp r13, r14
    jae .Ldref_done
    mov edi, ebx
    lea rsi, [r12 + r13]
    mov rdx, r14
    sub rdx, r13
    call sys_read
    test rax, rax
    jle .Ldref_close_err    # file ended before the size reported by fstat
    add r13, rax
    jmp .Ldref_loop

.Ldref_done:
    mov byte ptr [r12 + r13], 0
    mov edi, ebx
    call sys_close
    mov rax, r13
    jmp .Ldref_ret

.Ldref_close_err:
    mov edi, ebx
    call sys_close
.Ldref_err:
    mov rax, -1
.Ldref_ret:
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# write_entire_file(rdi=path, rsi=buf, rdx=len, rcx=mode) -> rax (0 ok, -1 err)
.global write_entire_file
write_entire_file:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    mov r12, rsi
    mov r13, rdx
    mov rbx, rdi
    mov r14, rcx
    # macOS keeps the signature of an executable that has run. New contents
    # in the same file would be killed at launch, so start a new file.
    test ecx, 0111
    jz 1f
    call sys_replace_mode
    test eax, eax
    js 1f
    mov rdi, rbx
    call sys_unlink
1:  mov rdi, rbx
    mov rdx, r14
    mov esi, O_WCT
    call sys_open
    test eax, eax
    js .Ldwef_err
    mov ebx, eax

    xor r14d, r14d
.Ldwef_loop:
    cmp r14, r13
    jae .Ldwef_done
    mov edi, ebx
    lea rsi, [r12 + r14]
    mov rdx, r13
    sub rdx, r14
    call sys_write
    test rax, rax
    jle .Ldwef_close_err
    add r14, rax
    jmp .Ldwef_loop

.Ldwef_done:
    mov edi, ebx
    call sys_close
    xor eax, eax
    jmp .Ldwef_ret

.Ldwef_close_err:
    mov edi, ebx
    call sys_close
.Ldwef_err:
    mov rax, -1
.Ldwef_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# run_elf_in_memory(rdi=bin_buf, rsi=bin_len) -> rax (child exit code or -1)
# On macOS, writes a signed temp Mach-O executable to /tmp/luma_run_<pid>, runs it, and unlinks it.
.global run_elf_in_memory
run_elf_in_memory:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 128                        # [rbp-96]: tmp path, [rbp-112]: argv[2], [rbp-116]: status
    and rsp, -16

    mov r12, rdi                        # bin_buf
    mov r13, rsi                        # bin_len

    call _getpid
    mov r14d, eax                       # pid

    # Build "/tmp/luma_run_<pid>"
    lea rdi, [rbp - 96]
    lea rsi, [rip + .Ldtmp_pref]
    mov edx, 14
    call mem_copy
    lea rcx, [rbp - 96 + 14]
    lea r8, [rbp - 48]                  # reverse digit scratch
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
    mov byte ptr [rcx], 0

    # Remove any stale file first (macOS caches code signatures by vnode)
    lea rdi, [rbp - 96]
    call sys_unlink

    lea rdi, [rbp - 96]
    mov rsi, r12
    mov rdx, r13
    mov ecx, 0755
    call write_entire_file
    test rax, rax
    js .Ldrem_err

    call _fork
    test eax, eax
    js .Ldrem_unlink_err
    jnz .Ldrem_parent

    # --- Child process ---
    lea rdi, [rbp - 96]
    mov qword ptr [rbp - 112], rdi
    mov qword ptr [rbp - 104], 0
    mov rsi, qword ptr [rip + g_run_argv]
    test rsi, rsi; jnz 3f
    lea rsi, [rbp - 112]    # isolated test runner
3:  mov rdx, qword ptr [rip + g_envp]
    call _execve
    mov edi, 127
    call sys_exit

.Ldrem_parent:
    mov ebx, eax                        # child pid
    mov dword ptr [rbp - 116], 0
    mov edi, ebx
    lea rsi, [rbp - 116]
    xor edx, edx
    call _waitpid
    mov ebx, eax                        # save waitpid result
    lea rdi, [rbp - 96]
    call sys_unlink
    test ebx, ebx
    js .Ldrem_err

    mov eax, dword ptr [rbp - 116]
    mov ecx, eax
    and ecx, 0x7F
    jz .Ldrem_exited

    mov r12d, ecx
    mov edi, STDERR_FD
    lea rsi, [rip + .Ldsig_msg]
    call write_cstr
    mov edi, STDERR_FD
    mov esi, r12d
    call write_u64
    lea rsi, [rip + .Ldsig_other]
    cmp r12d, 4;  jne 1f; lea rsi, [rip + .Ldsig_ill]
1:  cmp r12d, 6;  jne 2f; lea rsi, [rip + .Ldsig_abrt]
2:  cmp r12d, 10; jne 3f; lea rsi, [rip + .Ldsig_bus]   # macOS SIGBUS = 10
3:  cmp r12d, 8;  jne 4f; lea rsi, [rip + .Ldsig_fpe]
4:  cmp r12d, 11; jne 5f; lea rsi, [rip + .Ldsig_segv]
5:  mov edi, STDERR_FD
    call write_cstr
    lea eax, [r12 + 128]
    jmp .Ldrem_ret

.Ldrem_exited:
    shr eax, 8
    and eax, 0xFF
    jmp .Ldrem_ret

.Ldrem_unlink_err:
    lea rdi, [rbp - 96]
    call sys_unlink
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
.global sys_spawn_cc
sys_spawn_cc:
    push rbp
    mov rbp, rsp
    sub rsp, 16
    push rbx
    push r12
    mov r12, rdi
    call _fork
    test eax, eax
    js 8f
    jnz 1f
    mov rdi, qword ptr [r12]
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
    mov edi, 127
    call sys_exit
1:  mov edi, eax
    lea rsi, [rbp - 8]
    xor edx, edx
    call _waitpid
    test eax, eax
    js 8f
    mov eax, dword ptr [rbp - 8]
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
.Ldsig_msg:     .asciz "error: program terminated by signal "
.Ldsig_ill:     .asciz " (SIGILL: illegal instruction)\n"
.Ldsig_abrt:    .asciz " (SIGABRT: aborted)\n"
.Ldsig_bus:     .asciz " (SIGBUS: bus error)\n"
.Ldsig_fpe:     .asciz " (SIGFPE: integer division by zero or overflow)\n"
.Ldsig_segv:    .asciz " (SIGSEGV: invalid memory access or stack overflow)\n"
.Ldsig_other:   .asciz "\n"

.include "compiler/common/sha256_x64.inc"
