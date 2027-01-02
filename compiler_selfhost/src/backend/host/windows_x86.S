// SPDX-License-Identifier: GPL-3.0-or-later
// Win32 and Win64 kernel32 services. Slots match emitWindowsPE.
// Win64 passes (operation, path/index, size/shift, IAT) in r10, rdi, rsi, r11.
// Win32 passes (operation, path/index, buffer, count, IAT) in eax, ebx, ecx, edx, edi.
.intel_syntax noprefix
.text
#ifdef __x86_64__
#define BASE rbx
#define SRC rsi
#define DST rdi
#define IDX rcx
#define WORD 8
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push rsi
    push rdi
    and rsp, -16
    sub rsp, 224
    mov rbx, r11
    mov r12, rdi
    mov r13d, r10d
    cmp r10d, 49
    je .Lline
    cmp r10d, 64
    je .Lfree
    cmp r10d, 78
    je .Lzero
    cmp r10d, 100
    je .Lalloc
    cmp r10d, 73
    jb .Largs
    mov rcx, rdi
    je .Lexists
    cmp r10d, 77
    je .Lexec
    xor edx, edx
    call [rbx+r10*8-65*8]
    cmp eax, 1
    sbb rax, rax
    jmp .Ldone
.Lexists:
    call [rbx+8*8]
    cmp eax, -1
    setne al
    movzx eax, al
    jmp .Ldone
.Lalloc:
    xor esi, esi
.Lzero:
    xor eax, eax
    xor edx, edx
    test rdi, rdi
    jle .Ldone
    mov ecx, esi
    mov rdx, rdi
    shl rdx, cl
    mov rax, rdx
    shr rax, cl
    cmp rax, rdi
    jne .Loom
    xor ecx, ecx
    mov r8d, 0x3000
    mov r9d, 4
    call [rbx+15*8]                       // VirtualAlloc
    test rax, rax
    jz .Loom
    mov rdx, r12
    jmp .Ldone
.Loom:
    mov ecx, -12                          // STD_ERROR_HANDLE
    call [rbx+8]                          // GetStdHandle(STD_ERROR_HANDLE)
    test rax, rax
    jz .Loom_exit
    cmp rax, -1
    je .Loom_exit
    mov rcx, rax
    lea rdx, [rip + .Loom_msg]
    mov r8d, 21
    lea r9, [rsp+208]
    mov qword ptr [rsp+32], 0
    call [rbx+2*8]                        // WriteFile
.Loom_exit:
    mov ecx, 101
    call [rbx]                            // ExitProcess(101)
.Loom_msg:
    .ascii "error: out of memory\n"
.Lfree:
    test rdi, rdi
    jz .Ldone
    mov rcx, rdi
    xor edx, edx
    mov r8d, 0x8000
    call [rbx+16*8]                       // VirtualFree
    jmp .Ldone
.Lline:
    mov ecx, -10
    call [rbx+8]                          // GetStdHandle(STD_INPUT_HANDLE)
    mov r12, rax
    lea rdi, [rbx+0x1000]
    xor esi, esi
.Lread:
    mov rcx, r12
    lea rdx, [rdi+rsi]
    mov r8d, 1
    lea r9, [rsp+208]
    mov qword ptr [rsp+32], 0
    call [rbx+4*8]
    test eax, eax
    jz .Leof
    cmp dword ptr [rsp+208], 0
    je .Leof
    cmp byte ptr [rdi+rsi], 10
    je .Lnl
    inc esi
    cmp esi, 4095
    jb .Lread
    jmp .Lendline
.Lnl:
    test esi, esi
    jz .Lendline
    cmp byte ptr [rdi+rsi-1], 13
    jne .Lendline
    dec esi
.Lendline:
    mov byte ptr [rdi+rsi], 0
    mov rax, rdi
    jmp .Ldone
.Leof:
    xor eax, eax
    test esi, esi
    jnz .Lendline
    jmp .Ldone
.Ldone:
    lea rsp, [rbp-40]
    pop rdi
    pop rsi
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
#else
#define BASE ebx
#define SRC esi
#define DST edi
#define IDX ecx
#define WORD 4
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    sub esp, 128
    mov [ebp-16], eax
    mov [ebp-20], ebx
    mov [ebp-24], ecx
    mov [ebp-28], edx
    mov ebx, edi
    cmp eax, 46
    jb .Largs
    je .Lfile
    cmp eax, 47
    je .Lfile
    cmp eax, 49
    je .Lline
    cmp eax, 77
    je .Lexec
    cmp eax, 73
    je .Lexists
    cmp eax, 74
    jne .Lpath
    push 0
.Lpath:
    push dword ptr [ebp-20]
    call [ebx+eax*4-65*4]
    cmp eax, 1
    sbb eax, eax
    jmp .Ldone
.Lexists:
    push dword ptr [ebp-20]
    call [ebx+8*4]
    cmp eax, -1
    setne al
    movzx eax, al
    jmp .Ldone
.Lline:
    push -10
    call [ebx+4]
    mov edi, eax
    xor esi, esi
.Lread:
    push 0
    lea eax, [ebp-32]
    push eax
    push 1
    lea eax, [ebx+esi+0x1000]
    push eax
    push edi
    call [ebx+4*4]
    test eax, eax
    jz .Leof
    cmp dword ptr [ebp-32], 0
    je .Leof
    cmp byte ptr [ebx+esi+0x1000], 10
    je .Lnl
    inc esi
    cmp esi, 4095
    jb .Lread
    jmp .Lendline
.Lnl:
    test esi, esi
    jz .Lendline
    cmp byte ptr [ebx+esi+0x0fff], 13
    jne .Lendline
    dec esi
.Lendline:
    mov byte ptr [ebx+esi+0x1000], 0
    lea eax, [ebx+0x1000]
    jmp .Ldone
.Leof:
    xor eax, eax
    test esi, esi
    jnz .Lendline
    jmp .Ldone
.Lfile:
    push 0
    push 128
    cmp eax, 46
    je .Lreader
    push 2
    push 0
    push 0
    push 0x40000000
    mov esi, 2
    jmp .Lopen
.Lreader:
    push 3
    push 0
    push 5
    push 0x80000000
    mov esi, 4
.Lopen:
    push dword ptr [ebp-20]
    call [ebx+3*4]                        // CreateFileA
    cmp eax, -1
    je .Ldone
    mov edi, eax
    mov dword ptr [ebp-32], 0
    push 0
    lea ecx, [ebp-32]
    push ecx
    push dword ptr [ebp-28]
    push dword ptr [ebp-24]
    push edi
    call [ebx+esi*4]
    test eax, eax
    jnz .Lclose
    cmp esi, 4
    jne .Lfailed
    call [ebx+6*4]
    cmp eax, 109
    je .Lclose
.Lfailed:
    mov dword ptr [ebp-32], -1
.Lclose:
    push edi
    call [ebx+5*4]
    test eax, eax
    jz .Lerror
    mov eax, [ebp-32]
.Ldone:
    lea esp, [ebp-12]
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret
#endif

// Parse once into private storage. A run of 2n backslashes before a
// quote emits n slashes and toggles quoting, 2n+1 emits a literal quote.
.Largs:
    cmp dword ptr [BASE+0x400], 0
    jne .Lready
    call [BASE+7*WORD]                    // GetCommandLineA
#ifdef __x86_64__
    mov SRC, rax
#else
    mov SRC, eax
#endif
    lea DST, [BASE+0x30000]
    xor ecx, ecx
.Lskip:
    lodsb
    test al, al
    jz .Lparsed
    cmp al, 32
    je .Lskip
    cmp al, 9
    je .Lskip
    cmp ecx, 16384
    jae .Lerror
    mov [BASE+IDX*WORD+0x10000], DST
    inc ecx
    xor edx, edx
.Lchar:
    test al, al
    jz .Llast
    cmp al, 92
    je .Lslash
    cmp al, 34
    je .Lquote
    and edx, 1
    jnz .Lcopy
    cmp al, 32
    je .Lend
    cmp al, 9
    je .Lend
.Lcopy:
    stosb
.Lnext:
    lodsb
    jmp .Lchar
.Lslash:
    add edx, 2
    jmp .Lcopy
.Lquote:
    test edx, 2
    jnz .Lliteral
    xor edx, 1
    mov ah, dl
    shr edx, 2
#ifdef __x86_64__
    sub rdi, rdx
#else
    sub edi, edx
#endif
    movzx edx, ah
    and edx, 1
    jmp .Lnext
.Lliteral:
    mov ah, dl
    shr edx, 2
    inc edx
#ifdef __x86_64__
    sub rdi, rdx
#else
    sub edi, edx
#endif
    movzx edx, ah
    and edx, 1
    jmp .Lcopy
.Lend:
    xor eax, eax
    stosb
    jmp .Lskip
.Llast:
    stosb
.Lparsed:
    mov [BASE+0x400], ecx
.Lready:
    mov eax, [BASE+0x400]
#ifdef __x86_64__
    cmp r13d, 44
    je .Ldone
    cmp r12, rax
    lea rax, [rbx+0x408]
    jae .Ldone
    mov rax, [rbx+r12*8+0x10000]
#else
    cmp dword ptr [ebp-16], 44
    je .Ldone
    mov edx, [ebp-20]
    cmp edx, eax
    lea eax, [ebx+0x408]
    jae .Ldone
    mov eax, [ebx+edx*4+0x10000]
#endif
    jmp .Ldone

// CreateProcessA requires a writable command line. The caller owns its
// input and the system directory supplies cmd.exe regardless of cwd.
.Lexec:
    lea DST, [BASE+0x40000]
#ifdef __x86_64__
    mov rcx, rdi
    mov edx, 32767
#else
    push 32767
    push edi
#endif
    call [BASE+17*WORD]                   // GetSystemDirectoryA
    test eax, eax
    jz .Lerror
    cmp eax, 32732
    ja .Lerror
#ifdef __x86_64__
    add rdi, rax
    mov rsi, r12
#else
    add edi, eax
    mov esi, [ebp-20]
#endif
    mov dword ptr [DST], 0x646d635c
    mov dword ptr [DST+4], 0x6578652e
    mov dword ptr [DST+8], 0x20442f20
    mov dword ptr [DST+12], 0x0020432f
    add DST, 15
    mov ecx, 32767-15
    sub ecx, eax
.Lcmd:
    lodsb
    stosb
    test al, al
    jz .Lspawn
    dec ecx
    jnz .Lcmd
.Lerror:
#ifdef __x86_64__
    mov rax, -1
#else
    mov eax, -1
#endif
    jmp .Ldone
.Lspawn:
#ifdef __x86_64__
    lea rdi, [rsp+32]
    xor eax, eax
    mov ecx, 24
    rep stosq
    lea rax, [rsp+80]
    mov [rsp+64], rax
    mov dword ptr [rax], 104
    lea rax, [rsp+184]
    mov [rsp+72], rax
    lea rdx, [rbx+0x40000]
    xor ecx, ecx
    xor r8d, r8d
    xor r9d, r9d
    call [rbx+12*8]                      // CreateProcessA
    test eax, eax
    jz .Lerror
    mov rcx, [rsp+192]
    call [rbx+5*8]
    mov rcx, [rsp+184]
    mov edx, -1
    call [rbx+13*8]
    mov rcx, [rsp+184]
    lea rdx, [rsp+208]
    call [rbx+14*8]
    test eax, eax
    jnz .Lfinish
    mov dword ptr [rsp+208], -1
.Lfinish:
    mov rcx, [rsp+184]
    call [rbx+5*8]
    movsxd rax, dword ptr [rsp+208]
#else
    mov edi, esp
    xor eax, eax
    mov ecx, 24
    rep stosd
    lea eax, [esp+68]
    mov edx, esp
    mov dword ptr [edx], 68
    push eax
    push edx
    .rept 6
    push 0
    .endr
    lea eax, [ebx+0x40000]
    push eax
    push 0
    call [ebx+12*4]
    test eax, eax
    jz .Lerror
    push dword ptr [esp+72]
    call [ebx+5*4]
    mov esi, [esp+68]
    push -1
    push esi
    call [ebx+13*4]
    lea eax, [esp+84]
    push eax
    push esi
    call [ebx+14*4]
    test eax, eax
    jnz .Lfinish
    mov dword ptr [esp+84], -1
.Lfinish:
    push esi
    call [ebx+5*4]
    mov eax, [esp+84]
#endif
    jmp .Ldone
