# SPDX-License-Identifier: GPL-3.0-or-later
# Linux i386. ebx = path or command, eax = IR operation, edx = &argc.
.intel_syntax noprefix
.text
    cmp eax, 49
    je .Lline
    cmp eax, 77
    je .Lexec
    cmp eax, 73
    je .Lexists
    cmp eax, 74
    je .Lmkdir
    cmp eax, 75
    mov eax, 10                     # unlink
    je .Lcall
    mov eax, 12                     # chdir
.Lcall:
    int 0x80
    ret
.Lmkdir:
    mov eax, 39
    mov ecx, 493
    jmp .Lcall
.Lexists:
    xor ecx, ecx
    mov eax, 33                     # access(path, F_OK)
    int 0x80
    test eax, eax
    sete al
    movzx eax, al
    ret

.Lline:
    lea esi, [edx+512]              # line buffer in the ELF zero-fill page
    mov ecx, esi
    xor ebx, ebx
    mov edx, 1
.Lread:
    mov eax, 3
    int 0x80
    cmp eax, -4
    je .Lread
    test eax, eax
    jle .Leof
    cmp byte ptr [ecx], 10
    je .Lnl
    inc ecx
    mov eax, ecx
    sub eax, esi
    cmp eax, 3583
    jb .Lread
    jmp .Lendline
.Lnl:
    cmp ecx, esi
    je .Lendline
    cmp byte ptr [ecx-1], 13
    jne .Lendline
    dec ecx
.Lendline:
    mov byte ptr [ecx], 0
    mov eax, esi
    ret
.Leof:
    xor eax, eax
    cmp ecx, esi
    jne .Lendline
    ret

.Lexec:
    mov eax, 2                      # fork
    int 0x80
    test eax, eax
    js .Lerror
    jz .Lchild
    mov ebx, eax
    push 0
    mov ecx, esp
    xor edx, edx
    xor esi, esi
.Lwait:
    mov eax, 114                    # wait4
    int 0x80
    cmp eax, -4
    je .Lwait
    pop ecx
    test eax, eax
    js .Lerror
    movzx eax, ch
    and ecx, 127
    jz .Ldone
    lea eax, [ecx+128]
.Ldone:
    ret
.Lerror:
    mov eax, -1
    ret
.Lchild:
    mov eax, [edx]
    mov edx, [edx+4]
    lea edx, [edx+eax*4+4]          # envp follows argv and the null sentinel
    push 0x0068732f
    push 0x6e69622f
    mov eax, esp
    push 0x632d
    mov ecx, esp
    push 0
    push ebx
    push ecx
    push eax
    mov ecx, esp
    mov ebx, eax
    mov eax, 11                     # execve("/bin/sh", argv, envp)
    int 0x80
    mov ebx, 127
    mov eax, 1
    int 0x80
