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
.equ W64_MEM_COMMIT,    0x1000
.equ W64_MEM_RESERVE,   0x2000
.equ W64_MEM_COM_RES,   0x3000
.equ W64_MEM_DECOMMIT,  0x4000
.equ W64_PAGE_RW,       4
.equ W64_INFINITE,      0xFFFFFFFF
.equ W64_ERROR_BROKEN_PIPE, 109
.equ W64_RES_MAX,       64                  # reserved arena ranges for lazy demand-commit (#99)

SEC_BSS
.p2align 3
w64_res_cnt:    .quad 0                     # qword count (entries * 2, max W64_RES_MAX * 2)
w64_res_tab:    .space W64_RES_MAX * 16     # { base, end } pairs for VEH demand-commit (#99)
w64_fds:        .space W64_MAX_FDS * 8      # fd 3..63 -> Win32 HANDLE
w64_argv:       .space WIN_ARGS_SLOTS * 8
w64_original:   .space WIN_ARGS_SLOTS * 8   # token starts before unquoting
w64_app:        .space W64_WCHARS * 2       # explicit executable for CreateProcessW
w64_argbuf:     .space W64_UTF8_BYTES       # tokenized command-line strings
w64_rawargs:    .space W64_UTF8_BYTES
w64_wide:       .space W64_WCHARS * 2       # path scratch, used synchronously
w64_full:       .space (W64_WCHARS + 8) * 2 # GetFullPathNameW + \\?\UNC\ prefix (#572)
w64_con_wide:   .space 8192                 # WriteConsoleW UTF-16 scratch (#571)
w64_temp:       .space W64_UTF8_BYTES
w64_runpath:    .space W64_UTF8_BYTES  # retained UTF-8 name across sys_rename scratch use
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

    # Install Vectored Exception Handler for lazy 64 KiB page commit (#99)
    mov ecx, 1
    lea rdx, [rip + w64_commit_handler]
    call AddVectoredExceptionHandler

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
    mov edi, STDERR_FD
    lea rsi, [rip + .Lw64_err_utf16]
    call write_cstr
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

# w64_to_wide(rdi=NUL-terminated UTF-8) -> rcx=w64_wide, eax=wchar count incl NUL (0 on error).
# Preserves rsi (used by sys_open flags and sys_rename).
w64_to_wide:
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

# w64_path(rdi=NUL-terminated UTF-8) -> rcx=UTF-16 path, eax=wchar count incl NUL (0 on error).
# Resolves long paths (>= 248 chars) with GetFullPathNameW and prepends \\?\ or \\?\UNC\ (#572).
# Preserves rsi (sys_open flags and sys_rename).
w64_path:
    push rbp; mov rbp, rsp
    sub rsp, 64; and rsp, -16
    call w64_to_wide
    test eax, eax; jz .Lwp_ret
    mov dword ptr [rbp - 8], eax            # save original wchar count (incl NUL)
    # Already uses \\?\ or \\.\ device prefix -> leave unchanged
    cmp eax, 5; jb .Lwp_full
    cmp word ptr [rcx + 0], 92; jne .Lwp_full
    cmp word ptr [rcx + 2], 92; jne .Lwp_full
    cmp word ptr [rcx + 6], 92; jne .Lwp_full
    cmp word ptr [rcx + 4], 63; je .Lwp_ret
    cmp word ptr [rcx + 4], 46; je .Lwp_ret
.Lwp_full:
    # Resolve full absolute path into w64_full + 16 (8 wchars headroom for \\?\UNC\)
    # rcx already holds w64_wide
    mov edx, W64_WCHARS - 8
    lea r8, [rip + w64_full + 16]
    xor r9d, r9d
    call GetFullPathNameW
    test eax, eax; jz .Lwp_fallback
    cmp eax, W64_WCHARS - 8; jae .Lwp_fallback
    cmp eax, 248; jb .Lwp_fallback
    lea r8, [rip + w64_full + 16]
    cmp word ptr [r8 + 0], 92; jne .Lwp_drive
    cmp word ptr [r8 + 2], 92; jne .Lwp_drive
    # UNC path \\server\share -> \\?\UNC\server\share (prepend 6 wchars, overwrite first '\' with 'C')
    mov word ptr [r8 - 12], 92
    mov word ptr [r8 - 10], 92
    mov word ptr [r8 - 8],  63
    mov word ptr [r8 - 6],  92
    mov word ptr [r8 - 4],  85              # 'U'
    mov word ptr [r8 - 2],  78              # 'N'
    mov word ptr [r8 + 0],  67              # 'C'
    lea rcx, [r8 - 12]
    add eax, 7                              # +6 prefix wchars + 1 NUL
    jmp .Lwp_ret
.Lwp_drive:
    cmp word ptr [r8 + 2], 58; jne .Lwp_plain_full  # ':'
    # Drive path C:\... -> \\?\C:\... (prepend 4 wchars)
    mov word ptr [r8 - 8], 92
    mov word ptr [r8 - 6], 92
    mov word ptr [r8 - 4], 63
    mov word ptr [r8 - 2], 92
    lea rcx, [r8 - 8]
    add eax, 5                              # +4 prefix wchars + 1 NUL
    jmp .Lwp_ret
.Lwp_plain_full:
    mov rcx, r8
    inc eax                                 # +1 NUL
    jmp .Lwp_ret
.Lwp_fallback:
    lea rcx, [rip + w64_wide]
    mov eax, dword ptr [rbp - 8]
.Lwp_ret:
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
# Uses WriteConsoleW on Windows console handles so UTF-8 messages display cleanly
# under any output code page (e.g. CP 437), while keeping plain UTF-8 WriteFile for pipes/files (#571).
.global sys_write
sys_write:
    test rdx, rdx; jz .Lsw_zero
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    sub rsp, 80; and rsp, -16
    mov r12, rsi                            # buf
    mov r13, rdx                            # len
    mov r14d, edi                           # fd
    call w64_fd_to_handle
    cmp rax, -1; je .Lsw_err
    mov rbx, rax                            # hFile

    cmp r14d, STDOUT_FD; je .Lsw_chk_con
    cmp r14d, STDERR_FD; jne .Lsw_file
.Lsw_chk_con:
    mov rcx, rbx
    lea rdx, [rbp - 40]                     # &mode
    call GetConsoleMode
    test eax, eax; jz .Lsw_file

    xor r14d, r14d                          # UTF-8 bytes written
.Lsw_cloop:
    cmp r14, r13; jae .Lsw_cdone
    mov rax, r13
    sub rax, r14
    lea r9, [r12 + r14]                     # chunk start
    cmp rax, 2048; jbe .Lsw_cchunk
    mov eax, 2048
    # Keep multi-byte UTF-8 sequences intact across chunk boundaries
1:  cmp eax, 1; jbe .Lsw_cchunk
    movzx ecx, byte ptr [r9 + rax]
    and ecx, 0xC0
    cmp ecx, 0x80; jne .Lsw_cchunk
    dec eax
    jmp 1b
.Lsw_cchunk:
    mov qword ptr [rbp - 48], rax           # save chunk byte len
    mov ecx, W64_CP_UTF8
    xor edx, edx
    mov r8, r9                              # lpMultiByteStr
    mov r9d, eax                            # cbMultiByte
    lea rax, [rip + w64_con_wide]
    mov qword ptr [rsp + 32], rax
    mov qword ptr [rsp + 40], 4096
    call MultiByteToWideChar
    test eax, eax; jz .Lsw_err
    mov rcx, rbx                            # hConsoleOutput
    lea rdx, [rip + w64_con_wide]           # lpBuffer
    mov r8d, eax                            # nNumberOfCharsToWrite
    lea r9, [rbp - 40]                      # lpNumberOfCharsWritten
    mov qword ptr [rsp + 32], 0             # lpReserved
    call WriteConsoleW
    test eax, eax; jz .Lsw_err
    add r14, qword ptr [rbp - 48]
    jmp .Lsw_cloop
.Lsw_cdone:
    mov rax, r14
    jmp .Lsw_ret

.Lsw_file:
    mov dword ptr [rbp - 40], 0             # written
    mov rcx, rbx                            # hFile
    mov rdx, r12                            # lpBuffer
    mov r8d, r13d                           # nNumberOfBytesToWrite
    lea r9,  [rbp - 40]                     # lpNumberOfBytesWritten
    mov qword ptr [rsp + 32], 0             # lpOverlapped
    call WriteFile
    test eax, eax; jz .Lsw_err
    mov eax, dword ptr [rbp - 40]
    jmp .Lsw_ret
.Lsw_err:
    mov rax, -1
.Lsw_ret:
    lea rsp, [rbp - 32]
    pop r14; pop r13; pop r12; pop rbx
    leave; ret
.Lsw_zero:
    xor eax, eax; ret

# sys_read(rdi=fd, rsi=buf, rdx=len) -> rax
# Caps each ReadFile chunk to 64 KiB and pre-commits that chunk if inside a
# reserved arena so kernel buffer probing never fails on lazy arenas (#99).
.global sys_read
sys_read:
    push rbp; mov rbp, rsp
    sub rsp, 64; and rsp, -16
    cmp rdx, 65536
    jbe 0f
    mov edx, 65536
0:  mov qword ptr [rbp - 8],  rsi
    mov qword ptr [rbp - 16], rdx
    mov dword ptr [rbp - 24], 0
    call w64_fd_to_handle
    cmp rax, -1; je 9f
    mov qword ptr [rbp - 32], rax
    mov rdi, qword ptr [rbp - 8]
    mov rsi, qword ptr [rbp - 16]
    call w64_ensure_committed
    test eax, eax; js 9f
    mov rcx, qword ptr [rbp - 32]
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

# Directory discovery for luma test. Opening a directory as a regular
# file is unsupported on Windows.
.global win64_is_dir
win64_is_dir:
    push rbp; mov rbp, rsp
    sub rsp, 32; and rsp, -16
    call w64_path
    test eax, eax; jz 1f
    call GetFileAttributesW
    cmp eax, -1; je 1f
    shr eax, 4; and eax, 1
    leave; ret
1:  xor eax, eax
    leave; ret

# rdi = UTF-8 directory, rsi = 64 KiB output. Return a count of UTF-8
# bytes in the path list, or -1 on error. Never run a truncated list.
.global win64_list_lm_files
win64_list_lm_files:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 640; and rsp, -16              # shadow space + WIN32_FIND_DATAW
    mov r12, rdi
    mov r13, rsi
    xor r14d, r14d
    call cstr_len
    mov r15, rax
    mov rdi, r12
    call w64_path
    test eax, eax; jz .Lwlf_error
    cmp eax, W64_WCHARS - 6; ja .Lwlf_error
    lea rdx, [rcx + rax * 2 - 2]
    cmp word ptr [rdx - 2], 92; je 1f
    cmp word ptr [rdx - 2], 47; je 1f
    mov word ptr [rdx], 92
    add rdx, 2
1:  mov dword ptr [rdx], 0x002e002a         # *.
    mov dword ptr [rdx + 4], 0x006d006c     # lm
    mov word ptr [rdx + 8], 0
    lea rdx, [rsp + 32]
    call FindFirstFileW
    cmp rax, -1; jne .Lwlf_first
    call GetLastError
    cmp eax, 2; jne .Lwlf_error             # ERROR_FILE_NOT_FOUND = no matches
    jmp .Lwlf_return
.Lwlf_first:
    mov rbx, rax
.Lwlf_item:
    test dword ptr [rsp + 32], 0x10
    jnz .Lwlf_next
    lea rdi, [rsp + 32 + 44]                # cFileName
    lea rsi, [rip + w64_temp]
    call w64_to_utf8
    test eax, eax; jz .Lwlf_close_error
    lea rsi, [rip + w64_temp]
    cmp eax, 4; jb .Lwlf_next
    cmp dword ptr [rsi + rax - 4], 0x006d6c2e
    jne .Lwlf_next
    lea rdx, [r14 + r15 + 1]
    add rdx, rax                            # directory / filename newline
    cmp rdx, 65535; ja .Lwlf_close_error
    lea rdi, [r13 + r14]
    mov r14, rdx
    mov rsi, r12
    mov rcx, r15
    rep movsb
    mov byte ptr [rdi], 47
    inc rdi
    lea rsi, [rip + w64_temp]
    lea ecx, [rax - 1]
    rep movsb
    mov byte ptr [rdi], 10
.Lwlf_next:
    mov rcx, rbx
    lea rdx, [rsp + 32]
    call FindNextFileW
    test eax, eax; jnz .Lwlf_item
    call GetLastError
    cmp eax, 18; jne .Lwlf_close_error      # ERROR_NO_MORE_FILES
    mov rcx, rbx
    call FindClose
.Lwlf_return:
    mov byte ptr [r13 + r14], 0
    mov rax, r14
    jmp .Lwlf_done
.Lwlf_close_error:
    mov rcx, rbx
    call FindClose
.Lwlf_error:
    mov rax, -1
.Lwlf_done:
    lea rsp, [rbp - 40]
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# sys_replace_mode(rdi=path) -> 0 if this is a writable, unaliased file without reparse points (#790).
.global sys_replace_mode
sys_replace_mode:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    sub rsp, 160; and rsp, -16              # [rbp-96..rbp-45]: BY_HANDLE_FILE_INFORMATION (52B)
    call w64_path
    test eax, eax; jz 1f
    mov r12, rcx                            # save wide path
    call GetFileAttributesW
    test eax, 0x411; jnz 1f                 # read-only, directory, reparse point or error
    mov rcx, r12
    mov edx, 0x80                           # FILE_READ_ATTRIBUTES
    mov r8d, 7                              # FILE_SHARE_READ|WRITE|DELETE
    xor r9d, r9d
    mov qword ptr [rsp + 32], W64_OPEN_EXISTING
    mov qword ptr [rsp + 40], 0x80          # FILE_ATTRIBUTE_NORMAL
    mov qword ptr [rsp + 48], 0
    call CreateFileW
    cmp rax, -1; je 1f
    mov rbx, rax
    mov rcx, rbx
    lea rdx, [rbp - 96]
    call GetFileInformationByHandle
    mov r13d, eax
    mov rcx, rbx
    call CloseHandle
    test r13d, r13d; jz 1f
    cmp dword ptr [rbp - 96 + 40], 1; jne 1f # nNumberOfLinks == 1
    xor eax, eax
    jmp 2f
1:  mov eax, -1
2:  lea rsp, [rbp - 24]
    pop r13; pop r12; pop rbx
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
1:  mov rax, -1
    leave; ret

# sys_open(rdi=path, rsi=flags, rdx=mode) -> rax (fd 3..63, -17 on EEXIST, or -1)
.global sys_open
sys_open:
    push rbp; mov rbp, rsp
    sub rsp, 80; and rsp, -16
    mov dword ptr [rbp - 8], esi
    call w64_path
    test eax, eax; jz 9f
    mov esi, dword ptr [rbp - 8]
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
    cmp rax, -1; je 7f
    lea rcx, [rip + w64_fds]
    mov edx, 3
3:  cmp edx, W64_MAX_FDS; jge 8f
    cmp qword ptr [rcx + rdx * 8], 0; je 4f
    inc edx; jmp 3b
4:  mov qword ptr [rcx + rdx * 8], rax
    mov eax, edx
    leave; ret
7:  cmp dword ptr [rbp - 8], O_WCX; jne 9f
    call GetLastError
    cmp eax, 80; je 6f                      # ERROR_FILE_EXISTS
    cmp eax, 183; jne 9f                    # ERROR_ALREADY_EXISTS
6:  mov rax, -17                            # -EEXIST
    leave; ret
8:  mov rcx, rax; call CloseHandle
9:  mov rax, -1; leave; ret

# sys_close(rdi=fd) -> rax (0 ok, -1 on CloseHandle error, #297)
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
    test eax, eax; jz 2f
1:  xor eax, eax; leave; ret
2:  mov rax, -1; leave; ret

# Vectored Exception Handler: commits 64 KiB chunks on first touch inside reserved arenas (#99).
# Invoked with Microsoft x64 ABI: rcx = PEXCEPTION_POINTERS.
w64_commit_handler:
    push rbp; mov rbp, rsp
    sub rsp, 48; and rsp, -16
    mov rax, qword ptr [rcx]                # ExceptionRecord
    cmp dword ptr [rax], 0xC0000005         # STATUS_ACCESS_VIOLATION
    jne .Lwch_pass
    cmp dword ptr [rax + 24], 2             # NumberParameters >= 2
    jb .Lwch_pass
    mov r10, qword ptr [rax + 40]           # ExceptionInformation[1] = faulting VA
    mov r11, qword ptr [rip + w64_res_cnt]
    lea r8, [rip + w64_res_tab]
    xor r9d, r9d
1:  cmp r9, r11; jae .Lwch_pass
    mov rcx, qword ptr [r8 + r9 * 8]        # base
    mov rdx, qword ptr [r8 + r9 * 8 + 8]    # end
    cmp r10, rcx; jb 2f
    cmp r10, rdx; jb 3f
2:  add r9, 2; jmp 1b
3:  mov rax, r10
    and rax, -65536                         # align down to 64 KiB chunk
    cmp rax, rcx; jae 4f
    mov rax, rcx
4:  sub rdx, rax
    cmp rdx, 65536; jbe 5f
    mov edx, 65536
5:  mov rcx, rax                            # lpAddress
    mov r8d, W64_MEM_COMMIT                 # MEM_COMMIT
    mov r9d, W64_PAGE_RW                    # PAGE_READWRITE
    call VirtualAlloc
    test rax, rax; jz .Lwch_oom
    mov eax, -1                             # EXCEPTION_CONTINUE_EXECUTION
    leave; ret
.Lwch_oom:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lw64_oom_msg]
    call write_cstr
    mov edi, 1
    call sys_exit
.Lwch_pass:
    xor eax, eax                            # EXCEPTION_CONTINUE_SEARCH
    leave; ret

# w64_ensure_committed(rdi=buf, rsi=len) -> eax (0 ok, -1 err)
# Commits pages overlapping [buf, buf+len) if buf lies inside a reserved arena (#99).
w64_ensure_committed:
    push rbp; mov rbp, rsp
    sub rsp, 48; and rsp, -16
    test rsi, rsi; jz 0f
    mov r10, rdi
    mov r11, qword ptr [rip + w64_res_cnt]
    lea r8, [rip + w64_res_tab]
    xor r9d, r9d
1:  cmp r9, r11; jae 0f
    mov rcx, qword ptr [r8 + r9 * 8]
    mov rdx, qword ptr [r8 + r9 * 8 + 8]
    cmp r10, rcx; jb 2f
    cmp r10, rdx; jb 3f
2:  add r9, 2; jmp 1b
3:  mov rax, r10
    and rax, -4096
    lea r10, [rdi + rsi + 4095]
    and r10, -4096
    cmp r10, rdx; jbe 4f
    mov r10, rdx
4:  sub r10, rax
    mov rcx, rax
    mov rdx, r10
    mov r8d, W64_MEM_COMMIT
    mov r9d, W64_PAGE_RW
    call VirtualAlloc
    test rax, rax; jz 9f
0:  xor eax, eax; leave; ret
9:  mov eax, -1; leave; ret

# sys_mmap_anon(rdi=size) -> rax (ptr or -1)
# Reserves virtual address space with MEM_RESERVE (0 commit charge) and commits
# 64 KiB chunks lazily via w64_commit_handler (#99).
.global sys_mmap_anon
sys_mmap_anon:
    push rbp; mov rbp, rsp
    sub rsp, 48; and rsp, -16
    mov qword ptr [rbp - 8], rdi
    xor ecx, ecx                            # lpAddress = NULL
    mov rdx, rdi                            # dwSize
    mov r8d, W64_MEM_RESERVE                # MEM_RESERVE only (lazy commit via VEH)
    mov r9d, W64_PAGE_RW                    # PAGE_READWRITE
    call VirtualAlloc
    test rax, rax; jz 9f
    mov r8, qword ptr [rip + w64_res_cnt]
    cmp r8, W64_RES_MAX * 2; jae 2f
    lea r9, [rip + w64_res_tab]
    mov qword ptr [r9 + r8 * 8], rax
    mov rdx, rax
    add rdx, qword ptr [rbp - 8]
    mov qword ptr [r9 + r8 * 8 + 8], rdx
    add r8, 2
    mov qword ptr [rip + w64_res_cnt], r8
    leave; ret
2:  # Fallback if >64 arenas: commit immediately
    mov rcx, rax
    mov rdx, qword ptr [rbp - 8]
    mov r8d, W64_MEM_COMMIT
    mov r9d, W64_PAGE_RW
    call VirtualAlloc
    test rax, rax; jnz 1f
9:  mov rax, -1
1:  leave; ret

# sys_release_mem(rdi=ptr, rsi=len) -> decommits pages while keeping reservation (#99)
.global sys_release_mem
sys_release_mem:
    test rdi, rdi; jz 1f
    cmp rsi, 4096; jbe 1f
    push rbp; mov rbp, rsp
    sub rsp, 32; and rsp, -16
    mov rcx, rdi
    mov rdx, rsi
    and rdx, -4096
    mov r8d, W64_MEM_DECOMMIT
    call VirtualFree
    leave
1:  xor eax, eax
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

# w64_exec_cmdline(rdi=UTF-8 command, rsi=wide application path or NULL, rdx=wide env block or NULL)
w64_exec_cmdline:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 288; and rsp, -16
    mov qword ptr [rbp - 192], rsi
    mov qword ptr [rbp - 200], rdx
    # STARTUPINFOW (104 bytes) at [rbp-144], PROCESS_INFORMATION (24 bytes) at [rbp-176]
    mov r12, rdi
    lea rdi, [rbp - 176]; mov esi, 160; call mem_zero
    mov dword ptr [rbp - 144], 104          # cb = sizeof(STARTUPINFOW)
    mov rdi, r12
    call w64_to_wide
    test eax, eax; jz 9f
    mov rdx, rcx                            # writable lpCommandLine
    mov rcx, qword ptr [rbp - 192]          # lpApplicationName
    xor r8d, r8d; xor r9d, r9d
    mov rax, qword ptr [rbp - 200]          # lpEnvironment
    xor r10d, r10d
    test rax, rax; jz 2f
    mov r10d, 0x400                         # CREATE_UNICODE_ENVIRONMENT
2:  mov qword ptr [rsp + 32], 1             # bInheritHandles = TRUE
    mov qword ptr [rsp + 40], r10           # dwCreationFlags
    mov qword ptr [rsp + 48], rax           # lpEnvironment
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
    test eax, eax; jz .Lwrun_temp_err
    cmp eax, W64_WCHARS - 26; ja .Lwrun_temp_err # reserve suffix, quotes and NUL
    lea rdi, [rip + w64_wide]
    lea rsi, [rip + w64_runpath]
    call w64_to_utf8
    test eax, eax; jz .Lwrun_temp_err
    lea ebx, [rax - 1]
    call GetCurrentProcessId
    mov r14d, eax
    lea rdi, [rip + w64_runpath]; add rdi, rbx
    lea rsi, [rip + .Lw64_pref]; mov edx, 9; call mem_copy
    add rbx, 9
    lea r8, [rbp - 48]; mov eax, r14d; xor r9d, r9d
1:  xor edx, edx; mov r10d, 10; div r10d
    add dl, 48; dec r8; mov byte ptr [r8], dl; inc r9d
    test eax, eax; jnz 1b
    lea rdi, [rip + w64_runpath]; add rdi, rbx
2:  mov al, byte ptr [r8]; mov byte ptr [rdi], al
    inc r8; inc rdi; dec r9d; jnz 2b
    lea rsi, [rip + .Lw64_exe]; mov edx, 5; call mem_copy # ".exe\0"

    lea rdi, [rip + w64_runpath]; mov rsi, r12; mov rdx, r13; mov ecx, 0755
    call write_entire_file
    test rax, rax; js .Lwrun_write_err
    # Give CreateProcessW the actual executable independently of argv[0].
    # Reuse the caller's raw tail to preserve quotes, spaces and empty args.
    lea rdi, [rip + w64_runpath]
    call w64_path
    test eax, eax; jz .Lwrun_start_err
    mov rsi, rcx
    mov ecx, eax
    lea rdi, [rip + w64_app]
    rep movsw
    mov rbx, qword ptr [rip + g_run_argv]
    lea rsi, [rip + w64_runpath]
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
6:  cmp rdi, rcx; jae .Lwrun_start_err
    lodsb
    test al, al; jz .Lwrun_launch
    stosb
    jmp 6b
.Lwrun_launch:
    mov byte ptr [rdi], 0
    lea rdi, [rip + w64_quoted]
    lea rsi, [rip + w64_app]
    xor edx, edx
    call w64_exec_cmdline
    cmp rax, -1; jne .Lwrun_clean
.Lwrun_start_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lw64_err_start]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + w64_runpath]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lw64_nl]; call write_cstr
    mov rax, -1
    jmp .Lwrun_clean
.Lwrun_write_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lw64_err_write]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + w64_runpath]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lw64_nl]; call write_cstr
    mov rax, -1
.Lwrun_clean:
    mov rbx, rax
    lea rdi, [rip + w64_runpath]; call sys_unlink
    mov rax, rbx; jmp 8f
.Lwrun_temp_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lw64_err_temp]; call write_cstr
    mov rax, -1
8:  lea rsp, [rbp - 32]
    pop r14; pop r13; pop r12; pop rbx
    leave; ret

# w64_build_git_env() -> rax = VirtualAlloc'd UTF-16 environment block (or 0 on failure).
# Copies the current environment with ambient Git hook override variables stripped (#160)
# and GIT_DEFAULT_REF_FORMAT=files inserted in sorted case-insensitive order (#165).
w64_build_git_env:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 48; and rsp, -16

    call GetEnvironmentStringsW
    test rax, rax; jz .Lwge_fail
    mov r12, rax                            # orig UTF-16 env block

    mov rsi, r12
.Lwge_measure:
    cmp word ptr [rsi], 0; je .Lwge_alloc
1:  add rsi, 2
    cmp word ptr [rsi - 2], 0; jne 1b
    jmp .Lwge_measure

.Lwge_alloc:
    sub rsi, r12                            # orig bytes (without final NUL)
    lea rdx, [rsi + 128]                    # + room for GIT_DEFAULT_REF_FORMAT=files\0\0
    xor ecx, ecx
    mov r8d, W64_MEM_COM_RES
    mov r9d, W64_PAGE_RW
    call VirtualAlloc
    test rax, rax; jz .Lwge_free_orig
    mov r13, rax                            # dst base
    mov rdi, rax                            # dst cursor
    mov rbx, r12                            # src cursor
    xor r14d, r14d                          # inserted flag (0 = not yet emitted)

.Lwge_entry:
    cmp word ptr [rbx], 0; je .Lwge_tail

    mov r15, rbx
1:  add r15, 2
    cmp word ptr [r15 - 2], 0; jne 1b

    lea r8, [rip + .Lw64_git_strip_env]
.Lwge_chk_pref:
    cmp byte ptr [r8], 0; je .Lwge_keep
    mov r9, rbx
.Lwge_cmp_ch:
    movzx eax, byte ptr [r8]
    test eax, eax; jz .Lwge_next            # matched stripped prefix -> skip entry
    movzx edx, word ptr [r9]
    cmp edx, 'a'; jb 2f
    cmp edx, 'z'; ja 2f
    sub edx, 32                             # ASCII fold to uppercase
2:  cmp eax, edx; jne .Lwge_skip_pref
    inc r8
    add r9, 2
    jmp .Lwge_cmp_ch
.Lwge_skip_pref:
    inc r8
    cmp byte ptr [r8 - 1], 0; jne .Lwge_skip_pref
    jmp .Lwge_chk_pref

.Lwge_keep:
    test r14d, r14d; jnz .Lwge_copy_entry
    lea r8, [rip + .Lw64_git_ref_key]
    mov r9, rbx
.Lwge_ord_cmp:
    movzx eax, byte ptr [r8]
    movzx edx, word ptr [r9]
    cmp edx, 'a'; jb 3f
    cmp edx, 'z'; ja 3f
    sub edx, 32
3:  test eax, eax; jz .Lwge_ord_key_end
    cmp edx, '='; je .Lwge_copy_entry       # entry name is shorter -> entry < target
    cmp edx, eax; jb .Lwge_copy_entry       # entry < target
    ja .Lwge_emit_before                    # entry > target -> insert target first
    inc r8
    add r9, 2
    jmp .Lwge_ord_cmp
.Lwge_ord_key_end:
    cmp edx, '='; je .Lwge_copy_entry
.Lwge_emit_before:
    lea rsi, [rip + .Lw64_git_ref_files]
4:  movzx eax, byte ptr [rsi]
    mov word ptr [rdi], ax
    add rdi, 2
    inc rsi
    test eax, eax; jnz 4b
    mov r14d, 1

.Lwge_copy_entry:
    mov rsi, rbx
    mov rcx, r15
    sub rcx, rbx
    shr rcx, 1
    rep movsw
.Lwge_next:
    mov rbx, r15
    jmp .Lwge_entry

.Lwge_tail:
    test r14d, r14d; jnz .Lwge_term
    lea rsi, [rip + .Lw64_git_ref_files]
5:  movzx eax, byte ptr [rsi]
    mov word ptr [rdi], ax
    add rdi, 2
    inc rsi
    test eax, eax; jnz 5b
.Lwge_term:
    mov word ptr [rdi], 0                   # double-NUL terminator
    mov rcx, r12
    call FreeEnvironmentStringsW
    mov rax, r13
    jmp .Lwge_ret

.Lwge_free_orig:
    mov rcx, r12
    call FreeEnvironmentStringsW
.Lwge_fail:
    xor eax, eax
.Lwge_ret:
    lea rsp, [rbp - 40]
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# sys_spawn_git(rdi=argv) -> eax (exit code or -1); sys_spawn_cc/sys_spawn_path removed (#791)
.global sys_spawn_git
sys_spawn_git:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    sub rsp, 8
    mov r12, rdi
    lea r13, [rip + w64_cmdbuf]
    # Git receives a writable command line. Keep each path in one
    # argument, including when a directory contains spaces. Quote characters
    # are invalid in Windows filenames. Reject them before spawning.
    mov dword ptr [r13], 0x00746967         # "git\0"
    add r13, 3
    mov ebx, 1                              # skip argv[0] ("git")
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
    call w64_build_git_env
    test rax, rax; jz .Lwcc_fail
    mov r12, rax
    lea rdi, [rip + w64_cmdbuf]
    xor esi, esi
    mov rdx, r12
    call w64_exec_cmdline
    mov rbx, rax
    sub rsp, 32
    mov rcx, r12
    xor edx, edx
    mov r8d, 0x8000                         # MEM_RELEASE
    call VirtualFree
    add rsp, 32
    mov rax, rbx
    jmp .Lwcc_done
.Lwcc_fail:
    mov rax, -1
.Lwcc_done:
    add rsp, 8
    pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.Lw64_git_strip_env:
    .asciz "GIT_INDEX_FILE="
    .asciz "GIT_OBJECT_DIRECTORY="
    .asciz "GIT_ALTERNATE_OBJECT_DIRECTORIES="
    .asciz "GIT_COMMON_DIR="
    .asciz "GIT_DEFAULT_REF_FORMAT="
    .byte 0
.Lw64_git_ref_key:   .asciz "GIT_DEFAULT_REF_FORMAT"
.Lw64_git_ref_files: .asciz "GIT_DEFAULT_REF_FORMAT=files"
.Lw64_pref:      .asciz "luma_run_"
.Lw64_exe:       .asciz ".exe"
.Lw64_oom_msg:   .asciz "fatal: mmap arena allocation failed\n"
.Lw64_err_utf16: .asciz "error: the command line is not valid UTF-16\n"
.Lw64_err_temp:  .asciz "error: failed to resolve temporary directory\n"
.Lw64_err_write: .asciz "error: failed to write temporary program "
.Lw64_err_start: .asciz "error: could not start the program "
.Lw64_nl:        .asciz "\n"

.include "compiler/common/sha256_x64.inc"
