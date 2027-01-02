// SPDX-License-Identifier: GPL-3.0-or-later
// Windows x64 file byte I/O helper (fs.readBytes / fs.writeBytes).
// Inputs: rdi = path, rsi = buf, rdx = len, r10d = writing (0=read, 1=write), r11 = kernel32 IAT.
// Returns: rax = bytes transferred or -1 on error.
.intel_syntax noprefix
.text
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    and rsp, -16
    sub rsp, 96
    mov rbx, r11                      // kernel32 IAT
    mov r12d, r10d                    // writing flag
    mov [rbp - 24], rsi               // buf
    mov [rbp - 32], rdx               // len
    mov rcx, rdi                      // lpFileName
    test r12d, r12d
    jnz .Lw_open
    mov edx, 0x80000000               // GENERIC_READ
    mov r8d, 5                        // FILE_SHARE_READ | FILE_SHARE_DELETE
    mov qword ptr [rsp + 32], 3       // OPEN_EXISTING
    jmp .Lcreate
.Lw_open:
    mov edx, 0x40000000               // GENERIC_WRITE
    xor r8d, r8d
    mov qword ptr [rsp + 32], 2       // CREATE_ALWAYS
.Lcreate:
    xor r9d, r9d
    mov qword ptr [rsp + 40], 0x80    // FILE_ATTRIBUTE_NORMAL
    mov qword ptr [rsp + 48], 0
    call qword ptr [rbx + 3*8]        // CreateFileA
    cmp rax, -1
    je .Lopen_fail
    mov [rbp - 40], rax               // handle
    mov rcx, rax
    mov rdx, [rbp - 24]               // buf
    mov r8d, [rbp - 32]               // len
    lea r9, [rbp - 48]                // lpNumberOfBytesTransferred
    mov dword ptr [rbp - 48], 0
    mov qword ptr [rsp + 32], 0
    test r12d, r12d
    jnz .Lw_io
    call qword ptr [rbx + 4*8]        // ReadFile
    jmp .Lcheck_io
.Lw_io:
    call qword ptr [rbx + 2*8]        // WriteFile
.Lcheck_io:
    test eax, eax
    jnz .Lclose
    test r12d, r12d
    jnz .Lio_fail
    call qword ptr [rbx + 6*8]        // GetLastError
    cmp eax, 109                      // ERROR_BROKEN_PIPE is EOF
    je .Lclose
.Lio_fail:
    mov dword ptr [rbp - 48], -1
.Lclose:
    mov rcx, [rbp - 40]
    call qword ptr [rbx + 5*8]        // CloseHandle
    test eax, eax
    jz .Lopen_fail
    movsxd rax, dword ptr [rbp - 48]
    jmp .Lret
.Lopen_fail:
    mov rax, -1
.Lret:
    lea rsp, [rbp - 16]
    pop r12
    pop rbx
    pop rbp
    ret
