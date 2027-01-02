# compiler/common/sys_win64.s - Windows x64 host functions
# Bridges the compiler's internal System V x86_64 calls to Win32 kernel32.dll APIs
# using Microsoft x64 ABI (rcx, rdx, r8, r9, 32-byte shadow space, 16-byte stack alignment).
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ W64_WCHARS,        32768
.equ W64_UTF8_BYTES,    W64_WCHARS * 3
.equ W64_CP_UTF8,       65001
.equ W64_MAX_FDS,       64
.equ W64_STD_IN,        -10
.equ W64_STD_OUT,       -11
.equ W64_STD_ERR,       -12
.equ W64_GENERIC_READ,  0x80000000
.equ W64_GENERIC_WRITE, 0x40000000
.equ W64_OPEN_EXISTING, 3
.equ W64_CREATE_ALWAYS, 2
.equ W64_MEM_COM_RES,   0x3000
.equ W64_PAGE_RW,       4
.equ W64_INFINITE,      0xFFFFFFFF
.equ W64_ERROR_BROKEN_PIPE, 109

SEC_BSS
.p2align 3
w64_fds:        .space W64_MAX_FDS * 8      # fd 3..63 -> Win32 HANDLE
w64_argv:       .space WIN_ARGS_SLOTS * 8
w64_original:   .space WIN_ARGS_SLOTS * 8   # token starts before unquoting
w64_app:        .space W64_WCHARS * 2       # explicit executable for CreateProcessW
w64_argbuf:     .space W64_UTF8_BYTES       # tokenized command-line strings
w64_rawargs:    .space W64_UTF8_BYTES
w64_wide:       .space W64_WCHARS * 2       # path scratch, used synchronously
w64_temp:       .space W64_UTF8_BYTES
w64_quoted:     .space W64_UTF8_BYTES + 2
w64_null_env:   .quad 0
w64_cmdbuf:     .space W64_UTF8_BYTES                 # scratch command line for CreateProcessW

SEC_TEXT

# Windows x64 entry point (links cleanly with -nostdlib -Wl,-e,mainCRTStartup -lkernel32)
.global mainCRTStartup
.global main
mainCRTStartup:
main:
    push rbp
    mov rbp, rsp
    sub rsp, 48
    and rsp, -16

    # The frontend uses UTF-8. Convert at the host boundary so source names,
    # imports and output names do not depend on the active ANSI code page.
    call GetCommandLineW
    mov rdi, rax
    lea rsi, [rip + w64_rawargs]
    call w64_to_utf8
    test eax, eax; jz .Lw64_bad_args
    lea rsi, [rip + w64_rawargs]
    lea rdi, [rip + w64_argbuf]             # dst
    lea r8, [rip + w64_argv]
    lea r9, [rip + w64_original]
    call win64_split_args
    mov rdi, rax
    lea rsi, [rip + w64_argv]
    lea rdx, [rip + w64_null_env]           # envp (SysV rdx)
    jmp luma_entry
.Lw64_bad_args:
    mov edi, 2
    jmp sys_exit

# rdi = NUL-terminated UTF-16, rsi = W64_UTF8_BYTES byte destination.
# Return byte count including the terminator, or zero for invalid input.
w64_to_utf8:
    push rbp; mov rbp, rsp
    sub rsp, 64; and rsp, -16
    mov ecx, W64_CP_UTF8
    mov edx, 0x80                           # WC_ERR_INVALID_CHARS
    mov r8, rdi
    mov r9d, -1
    mov qword ptr [rsp + 32], rsi
    mov qword ptr [rsp + 40], W64_UTF8_BYTES
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    call WideCharToMultiByte
    leave; ret

# rdi = NUL-terminated UTF-8. Return a writable UTF-16 path in rcx and a
# nonzero count in eax on success. Win64 preserves rsi (sys_open flags).
w64_path:
    push rbp; mov rbp, rsp
    sub rsp, 48; and rsp, -16
    mov ecx, W64_CP_UTF8
    mov edx, 8                              # MB_ERR_INVALID_CHARS
    mov r8, rdi
    mov r9d, -1
    lea rax, [rip + w64_wide]
    mov qword ptr [rsp + 32], rax
    mov qword ptr [rsp + 40], W64_WCHARS
    call MultiByteToWideChar
    lea rcx, [rip + w64_wide]
    leave; ret

# Internal helper: w64_fd_to_handle(edi=fd) -> rax (HANDLE or -1)
w64_fd_to_handle:
    push rbp; mov rbp, rsp
    sub rsp, 32; and rsp, -16
    cmp edi, STDIN_FD;  je 1f
    cmp edi, STDOUT_FD; je 2f
    cmp edi, STDERR_FD; je 3f
    cmp edi, 3; jl 9f
    cmp edi, W64_MAX_FDS; jge 9f
    lea rcx, [rip + w64_fds]
    mov rax, qword ptr [rcx + rdi * 8]
    test rax, rax; jz 9f
    leave; ret
1:  mov ecx, W64_STD_IN;  call GetStdHandle; leave; ret
2:  mov ecx, W64_STD_OUT; call GetStdHandle; leave; ret
3:  mov ecx, W64_STD_ERR; call GetStdHandle; leave; ret
9:  mov rax, -1; leave; ret

.global sys_default_target
sys_default_target:
    mov eax, TARGET_WINDOWS_X64
    ret

.global sys_is_runnable_target
sys_is_runnable_target:
    cmp rdi, TARGET_WINDOWS_X64; je 1f
    cmp rdi, TARGET_WINDOWS_X86; je 1f
    xor eax, eax; ret
1:  mov eax, 1; ret

# sys_write(rdi=fd, rsi=buf, rdx=len) -> rax
.global sys_write
sys_write:
    push rbp; mov rbp, rsp
    sub rsp, 64; and rsp, -16
    mov qword ptr [rbp - 8],  rsi           # buf
    mov qword ptr [rbp - 16], rdx           # len
    mov dword ptr [rbp - 24], 0             # written
    call w64_fd_to_handle
    cmp rax, -1; je 9f
    mov rcx, rax                            # hFile
    mov rdx, qword ptr [rbp - 8]            # lpBuffer
    mov r8d, dword ptr [rbp - 16]           # nNumberOfBytesToWrite
    lea r9,  [rbp - 24]                     # lpNumberOfBytesWritten
    mov qword ptr [rsp + 32], 0             # lpOverlapped
    call WriteFile
    test eax, eax; jz 9f
    mov eax, dword ptr [rbp - 24]
    leave; ret
9:  mov rax, -1; leave; ret

# sys_read(rdi=fd, rsi=buf, rdx=len) -> rax
.global sys_read
sys_read:
    push rbp; mov rbp, rsp
    sub rsp, 64; and rsp, -16
    mov qword ptr [rbp - 8],  rsi
    mov qword ptr [rbp - 16], rdx
    mov dword ptr [rbp - 24], 0
    call w64_fd_to_handle
    cmp rax, -1; je 9f
    mov rcx, rax
    mov rdx, qword ptr [rbp - 8]
    mov r8d, dword ptr [rbp - 16]
    lea r9,  [rbp - 24]
    mov qword ptr [rsp + 32], 0
    call ReadFile
    test eax, eax; jnz 1f
    # A closed writer on a Windows anonymous pipe is normal EOF.
    call GetLastError
    cmp eax, W64_ERROR_BROKEN_PIPE; jne 9f
    xor eax, eax
    leave; ret
1:
    mov eax, dword ptr [rbp - 24]
    leave; ret
9:  mov rax, -1; leave; ret

# sys_replace_mode(rdi=path) -> 0 if this is a writable file without reparse points.
.global sys_replace_mode
sys_replace_mode:
    push rbp; mov rbp, rsp
    sub rsp, 32; and rsp, -16
    call w64_path
    test eax, eax; jz 1f
    call GetFileAttributesW
    test eax, 0x411; jnz 1f                # read-only, directory, reparse point or error
    xor eax, eax
    leave; ret
1:  mov eax, -1
    leave; ret

# sys_rename(rdi=temporary UTF-8 path, rsi=destination) -> 0 or negative error.
.global sys_rename
sys_rename:
    push rbp; mov rbp, rsp
    sub rsp, 48; and rsp, -16
    call w64_path
    test eax, eax; jz 1f
    mov qword ptr [rbp - 8], rsi
    mov rsi, rcx
    lea rdi, [rip + w64_temp]
    mov ecx, eax
    rep movsw
    mov rdi, qword ptr [rbp - 8]
    call w64_path
    test eax, eax; jz 1f
    mov rdx, rcx
    lea rcx, [rip + w64_temp]
    mov r8d, 1                              # MOVEFILE_REPLACE_EXISTING
    call MoveFileExW
    test eax, eax; jz 1f
    xor eax, eax
    leave; ret
1:  mov eax, -1
    leave; ret

# sys_open(rdi=path, rsi=flags, rdx=mode) -> rax (fd 3..63 or -1)
.global sys_open
sys_open:
    push rbp; mov rbp, rsp
    sub rsp, 64; and rsp, -16
    call w64_path
    test eax, eax; jz 9f
    cmp esi, O_WCT; je 1f
    cmp esi, O_WCX; je 1f
    mov edx, W64_GENERIC_READ               # dwDesiredAccess
    mov r8d, 7                              # FILE_SHARE_READ|WRITE|DELETE
    xor r9d, r9d
    mov qword ptr [rsp + 32], W64_OPEN_EXISTING
    jmp 2f
1:  mov edx, W64_GENERIC_WRITE
    xor r8d, r8d
    xor r9d, r9d
    mov qword ptr [rsp + 32], W64_CREATE_ALWAYS
    cmp esi, O_WCX; jne 2f
    mov qword ptr [rsp + 32], 1            # CREATE_NEW
2:  mov qword ptr [rsp + 40], 0x80          # FILE_ATTRIBUTE_NORMAL
    mov qword ptr [rsp + 48], 0
    call CreateFileW
    cmp rax, -1; je 9f
    lea rcx, [rip + w64_fds]
    mov edx, 3
3:  cmp edx, W64_MAX_FDS; jge 8f
    cmp qword ptr [rcx + rdx * 8], 0; je 4f
    inc edx; jmp 3b
4:  mov qword ptr [rcx + rdx * 8], rax
    mov eax, edx
    leave; ret
8:  mov rcx, rax; call CloseHandle
9:  mov rax, -1; leave; ret

# sys_close(rdi=fd) -> rax
.global sys_close
sys_close:
    push rbp; mov rbp, rsp
    sub rsp, 32; and rsp, -16
    cmp edi, 3; jl 1f
    cmp edi, W64_MAX_FDS; jge 1f
    lea rdx, [rip + w64_fds]
    mov rcx, qword ptr [rdx + rdi * 8]
    mov qword ptr [rdx + rdi * 8], 0
    test rcx, rcx; jz 1f
    call CloseHandle
1:  xor eax, eax; leave; ret

# sys_mmap_anon(rdi=size) -> rax (ptr or -1)
.global sys_mmap_anon
sys_mmap_anon:
    push rbp; mov rbp, rsp
    sub rsp, 32; and rsp, -16
    xor ecx, ecx                            # lpAddress = NULL
    mov rdx, rdi                            # dwSize
    mov r8d, W64_MEM_COM_RES                # MEM_COMMIT | MEM_RESERVE
    mov r9d, W64_PAGE_RW                    # PAGE_READWRITE
    call VirtualAlloc
    test rax, rax; jnz 1f
    mov rax, -1
1:  leave; ret

# sys_mprotect_none(rdi=addr, rsi=len) -> rax
.global sys_mprotect_none
sys_mprotect_none:
    push rbp; mov rbp, rsp
    sub rsp, 48; and rsp, -16
    mov rcx, rdi                            # lpAddress
    mov rdx, rsi                            # dwSize
    mov r8d, 1                              # PAGE_NOACCESS
    lea r9, [rbp - 8]                       # lpflOldProtect
    call VirtualProtect
    test eax, eax; jnz 1f
    mov rax, -1; leave; ret
1:  xor eax, eax; leave; ret

# sys_release_mem(rdi=ptr, rsi=len) -> no-op on Windows
.global sys_release_mem
sys_release_mem:
    xor eax, eax
    ret

# sys_mkdir(rdi=path, rsi=mode) -> rax
.global sys_mkdir
sys_mkdir:
    push rbp; mov rbp, rsp
    sub rsp, 32; and rsp, -16
    call w64_path
    test eax, eax; jz 1f
    xor edx, edx
    call CreateDirectoryW
    test eax, eax; jz 1f
    xor eax, eax; leave; ret
1:  mov rax, -1; leave; ret

# sys_chmod(rdi=path, rsi=mode) -> 0 (no-op on Windows)
.global sys_chmod
sys_chmod:
    xor eax, eax; ret

# sys_unlink(rdi=path) -> rax
.global sys_unlink
sys_unlink:
    push rbp; mov rbp, rsp
    sub rsp, 32; and rsp, -16
    call w64_path
    test eax, eax; jz 1f
    call DeleteFileW
    test eax, eax; jz 1f
    xor eax, eax; leave; ret
1:  mov rax, -1; leave; ret

# sys_exit(rdi=code) -> noreturn
.global sys_exit
sys_exit:
    and rsp, -16
    sub rsp, 32
    mov ecx, edi
    call ExitProcess
    ud2

# sys_getpid() -> rax
.global sys_getpid
sys_getpid:
    push rbp; mov rbp, rsp
    sub rsp, 32; and rsp, -16
    call GetCurrentProcessId
    leave; ret

# sys_stat_dev_ino(rdi=path, rsi=out_16B) -> rax (file size or negative error)
.global sys_stat_dev_ino
sys_stat_dev_ino:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    sub rsp, 160; and rsp, -16              # [rbp-96..rbp-45]: BY_HANDLE_FILE_INFORMATION (52B), rsp <= rbp-184
    mov r12, rsi
    call w64_path
    test eax, eax; jz 9f
    mov edx, W64_GENERIC_READ
    mov r8d, 7                              # FILE_SHARE_READ|WRITE|DELETE
    xor r9d, r9d
    mov qword ptr [rsp + 32], W64_OPEN_EXISTING
    mov qword ptr [rsp + 40], 0x02000000    # FILE_FLAG_BACKUP_SEMANTICS
    mov qword ptr [rsp + 48], 0
    call CreateFileW
    cmp rax, -1; je 9f
    mov rbx, rax
    mov rcx, rbx
    lea rdx, [rbp - 96]
    call GetFileInformationByHandle
    mov r13, rax
    mov rcx, rbx
    call CloseHandle
    test r13d, r13d; jz 9f
    mov eax, dword ptr [rbp - 96 + 28]      # dwVolumeSerialNumber
    mov qword ptr [r12 + 0], rax
    mov eax, dword ptr [rbp - 96 + 44]      # nFileIndexHigh
    shl rax, 32
    mov ecx, dword ptr [rbp - 96 + 48]      # nFileIndexLow
    or rax, rcx
    mov qword ptr [r12 + 8], rax
    mov eax, dword ptr [rbp - 96 + 32]      # nFileSizeHigh
    shl rax, 32
    mov ecx, dword ptr [rbp - 96 + 36]      # nFileSizeLow
    or rax, rcx
    jmp 1f
9:  mov rax, -1
1:  lea rsp, [rbp - 24]
    pop r13; pop r12; pop rbx
    leave; ret

# multicore_detect() -> stores logical CPU count into g_cpu_count
.global multicore_detect
multicore_detect:
    push rbp; mov rbp, rsp
    sub rsp, 112; and rsp, -16              # SYSTEM_INFO (48B) at [rbp-64], shadow [rsp+0..31]
    lea rcx, [rbp - 64]
    call GetSystemInfo
    mov eax, dword ptr [rbp - 64 + 32]      # dwNumberOfProcessors
    cmp eax, 1; jge 1f
    mov eax, 1
1:  mov qword ptr [rip + g_cpu_count], rax
    leave; ret

.global write_cstr
write_cstr:
    push rbx; push r12; sub rsp, 8
    mov rbx, rdi; mov r12, rsi
    mov rdi, rsi; call cstr_len
    mov rdi, rbx; mov rsi, r12; mov rdx, rax
    call sys_write
    add rsp, 8; pop r12; pop rbx
    ret

.global write_u64
write_u64:
    push rbp; mov rbp, rsp; sub rsp, 48
    mov r8, rdi; mov rax, rsi
    lea rcx, [rbp - 1]
    mov byte ptr [rcx], 0
    test rax, rax; jnz 1f
    dec rcx; mov byte ptr [rcx], 48; jmp 2f
1:  xor edx, edx; mov r9, 10; div r9
    add dl, 48; dec rcx; mov byte ptr [rcx], dl
    test rax, rax; jnz 1b
2:  lea rdx, [rbp - 1]; sub rdx, rcx
    mov rdi, r8; mov rsi, rcx
    call sys_write
    leave; ret

# read_entire_file(rdi=path, rsi=dst_buf, rdx=max_cap) -> rax (bytes read or -1)
.global read_entire_file
read_entire_file:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    sub rsp, 64; and rsp, -16
    mov r12, rsi; mov r13, rdx
    xor esi, esi; xor edx, edx
    call sys_open
    test eax, eax; js .Lwref_err
    mov ebx, eax
    xor r14d, r14d
.Lwref_loop:
    cmp r14, r13; jae .Lwref_close_err
    mov edi, ebx
    lea rsi, [r12 + r14]
    mov rdx, r13; sub rdx, r14              # filling the buffer fails at loop head
    call sys_read
    test rax, rax; js .Lwref_close_err
    jz .Lwref_done
    add r14, rax; jmp .Lwref_loop
.Lwref_done:
    mov byte ptr [r12 + r14], 0
    mov edi, ebx; call sys_close
    mov rax, r14; jmp .Lwref_ret
.Lwref_close_err:
    mov edi, ebx; call sys_close
.Lwref_err:
    mov rax, -1
.Lwref_ret:
    lea rsp, [rbp - 32]
    pop r14; pop r13; pop r12; pop rbx
    leave; ret

# write_entire_file(rdi=path, rsi=buf, rdx=len, rcx=mode) -> rax (0 ok, -1 err)
.global write_entire_file
write_entire_file:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx
    mov esi, O_WCT; mov rdx, rcx
    call sys_open
    test eax, eax; js .Lwwef_err
    mov ebx, eax
    xor r14d, r14d
.Lwwef_loop:
    cmp r14, r13; jae .Lwwef_done
    mov edi, ebx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14
    call sys_write
    test rax, rax; jle .Lwwef_close_err
    add r14, rax; jmp .Lwwef_loop
.Lwwef_done:
    mov edi, ebx; call sys_close
    xor eax, eax; jmp .Lwwef_ret
.Lwwef_close_err:
    mov edi, ebx; call sys_close
.Lwwef_err:
    mov rax, -1
.Lwwef_ret:
    pop r14; pop r13; pop r12; pop rbx
    leave; ret

# w64_exec_cmdline(rdi=UTF-8 command, rsi=wide application path or NULL)
w64_exec_cmdline:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 256; and rsp, -16
    mov qword ptr [rbp - 192], rsi
    # STARTUPINFOW (104 bytes) at [rbp-144], PROCESS_INFORMATION (24 bytes) at [rbp-176]
    mov r12, rdi
    lea rdi, [rbp - 176]; mov esi, 160; call mem_zero
    mov dword ptr [rbp - 144], 104          # cb = sizeof(STARTUPINFOW)
    mov rdi, r12
    call w64_path
    test eax, eax; jz 9f
    mov rdx, rcx                            # writable lpCommandLine
    mov rcx, qword ptr [rbp - 192]          # lpApplicationName
    xor r8d, r8d; xor r9d, r9d
    mov qword ptr [rsp + 32], 1             # bInheritHandles = TRUE
    mov qword ptr [rsp + 40], 0             # dwCreationFlags
    mov qword ptr [rsp + 48], 0             # lpEnvironment
    mov qword ptr [rsp + 56], 0             # lpCurrentDirectory
    lea rax, [rbp - 144]; mov qword ptr [rsp + 64], rax
    lea rax, [rbp - 176]; mov qword ptr [rsp + 72], rax
    call CreateProcessW
    test eax, eax; jz 9f
    mov rbx, qword ptr [rbp - 176]          # hProcess
    mov rcx, rbx; mov edx, W64_INFINITE; call WaitForSingleObject
    mov dword ptr [rbp - 180], 0
    mov rcx, rbx; lea rdx, [rbp - 180]; call GetExitCodeProcess
    mov rcx, rbx; call CloseHandle
    mov rcx, qword ptr [rbp - 168]; call CloseHandle # hThread
    mov eax, dword ptr [rbp - 180]
    jmp 1f
9:  mov rax, -1
1:  lea rsp, [rbp - 16]
    pop r12; pop rbx
    leave; ret

# run_elf_in_memory(rdi=bin_buf, rsi=bin_len) -> writes %TEMP%\luma_run_<pid>.exe, runs it, deletes it
.global run_elf_in_memory
run_elf_in_memory:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    sub rsp, 96; and rsp, -16
    mov r12, rdi; mov r13, rsi
    mov ecx, W64_WCHARS
    lea rdx, [rip + w64_wide]
    call GetTempPathW
    test eax, eax; jz 9f
    cmp eax, W64_WCHARS - 26; ja 9f         # reserve suffix, quotes and NUL
    lea rdi, [rip + w64_wide]
    lea rsi, [rip + w64_temp]
    call w64_to_utf8
    test eax, eax; jz 9f
    lea ebx, [rax - 1]
    call GetCurrentProcessId
    mov r14d, eax
    lea rdi, [rip + w64_temp]; add rdi, rbx
    lea rsi, [rip + .Lw64_pref]; mov edx, 9; call mem_copy
    add rbx, 9
    lea r8, [rbp - 48]; mov eax, r14d; xor r9d, r9d
1:  xor edx, edx; mov r10d, 10; div r10d
    add dl, 48; dec r8; mov byte ptr [r8], dl; inc r9d
    test eax, eax; jnz 1b
    lea rdi, [rip + w64_temp]; add rdi, rbx
2:  mov al, byte ptr [r8]; mov byte ptr [rdi], al
    inc r8; inc rdi; dec r9d; jnz 2b
    lea rsi, [rip + .Lw64_exe]; mov edx, 5; call mem_copy # ".exe\0"

    lea rdi, [rip + w64_temp]; mov rsi, r12; mov rdx, r13; mov ecx, 0755
    call write_entire_file
    test rax, rax; js 9f
    # Give CreateProcessW the actual executable independently of argv[0].
    # Reuse the caller's raw tail to preserve quotes, spaces and empty args.
    lea rdi, [rip + w64_temp]
    call w64_path
    test eax, eax; jz .Lwrun_failed
    mov rsi, rcx
    mov ecx, eax
    lea rdi, [rip + w64_app]
    rep movsw
    mov rbx, qword ptr [rip + g_run_argv]
    lea rsi, [rip + w64_temp]
    test rbx, rbx; jz 3f
    mov rsi, qword ptr [rbx]
3:  lea rdi, [rip + w64_quoted]
    mov al, 34; stosb
4:  lodsb
    test al, al; jz 5f
    stosb
    jmp 4b
5:  mov al, 34; stosb
    test rbx, rbx; jz .Lwrun_launch
    lea rcx, [rip + w64_argv]
    sub rbx, rcx
    lea rcx, [rip + w64_original]
    mov rsi, qword ptr [rcx + rbx + 8]
    test rsi, rsi; jz .Lwrun_launch
    mov al, 32; stosb
    lea rcx, [rip + w64_quoted + W64_UTF8_BYTES + 1]
6:  cmp rdi, rcx; jae .Lwrun_failed
    lodsb
    test al, al; jz .Lwrun_launch
    stosb
    jmp 6b
.Lwrun_failed:
    mov rax, -1
    jmp .Lwrun_clean
.Lwrun_launch:
    mov byte ptr [rdi], 0
    lea rdi, [rip + w64_quoted]
    lea rsi, [rip + w64_app]
    call w64_exec_cmdline
.Lwrun_clean:
    mov rbx, rax
    lea rdi, [rip + w64_temp]; call sys_unlink
    mov rax, rbx; jmp 8f
9:  mov rax, -1
8:  lea rsp, [rbp - 32]
    pop r14; pop r13; pop r12; pop rbx
    leave; ret

.global sys_spawn_path
sys_spawn_path:
    xor esi, esi
    jmp w64_exec_cmdline

.global sys_spawn_git
sys_spawn_git:
    mov eax, 0x00746967                    # git
    jmp .Lwcc_start
.global sys_spawn_cc
sys_spawn_cc:
    mov eax, 0x00636367                    # gcc
.Lwcc_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    mov r12, rdi
    lea r13, [rip + w64_cmdbuf]
    # The linker receives a writable command line. Keep each path in one
    # argument, including when a directory contains spaces. Quote characters
    # are invalid in Windows filenames. Reject them before spawning.
    mov dword ptr [r13], eax
    add r13, 3
    mov ebx, 1                              # skip argv[0] ("cc")
.Lwcc_next:
    mov rsi, qword ptr [r12 + rbx * 8]
    test rsi, rsi; jz .Lwcc_run
    mov rdi, rsi
    call cstr_len
    mov rsi, qword ptr [r12 + rbx * 8]
    lea rdx, [r13 + rax * 2 + 4]           # space, quotes, escaped suffix and NUL
    lea rcx, [rip + w64_cmdbuf + W64_UTF8_BYTES]
    cmp rdx, rcx; ja .Lwcc_fail
    mov word ptr [r13], 0x2220
    add r13, 2
    xor edx, edx
.Lwcc_char:
    mov al, byte ptr [rsi]
    test al, al; jz .Lwcc_end_arg
    cmp al, 34; je .Lwcc_fail
    inc edx
    cmp al, 92; je 1f
    xor edx, edx
1:  mov byte ptr [r13], al
    inc rsi; inc r13
    jmp .Lwcc_char
.Lwcc_end_arg:
    # Double trailing backslashes before the closing quotation mark.
    mov rdi, r13
    mov ecx, edx
    mov al, 92
    rep stosb
    mov byte ptr [rdi], 34
    lea r13, [rdi + 1]
    inc rbx
    jmp .Lwcc_next
.Lwcc_run:
    mov byte ptr [r13], 0
    lea rdi, [rip + w64_cmdbuf]
    xor esi, esi
    call w64_exec_cmdline
    jmp .Lwcc_done
.Lwcc_fail:
    mov rax, -1
.Lwcc_done:
    pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.Lw64_pref: .asciz "luma_run_"
.Lw64_exe:  .asciz ".exe"

.include "compiler/common/sha256_x64.inc"
