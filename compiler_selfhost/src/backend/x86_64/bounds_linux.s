# SPDX-License-Identifier: GPL-3.0-or-later
# Linux checked operations. al = helper minus HLP_OVERFLOW, r9 = location.
# Index errors also pass rcx = signed index and rdx = length.
    sub rsp, 128
    mov r10d, 2
    cmp al, 5
    je .Lpanic
    cmp al, 4
    je .Lbounds
    lea rsi, [rip+.Loverflow]
    test al, al
    je .Lstatic
    lea rsi, [rip+.Lshift]
    cmp al, 1
    je .Lstatic
    lea rsi, [rip+.Lzero]
    cmp al, 2
    je .Lstatic
    lea rsi, [rip+.Lindex]
    jmp .Lstatic
.Lpanic:
    # The stub saved the dynamic message in r8. The suffix includes a newline.
    mov rdi, r9
    call .Lsize
    mov [rsp+32], r9
    mov [rsp+40], rdx
    mov r9, r8
    mov r10d, 3
    lea rsi, [rip+.Lpanic_text]
.Lstatic:
    mov rdi, rsi
    call .Lsize
    jmp .Lwrite
.Lbounds:
    mov r8, rcx
    mov rax, rdx
    lea rsi, [rsp+127]
    mov byte ptr [rsi], 41
    mov ecx, 10
    call .Lbounds_decimal
    lea rdi, [rip+.Lbounds_length]
    mov edx, offset .Llength_size
    call .Lbounds_prepend
    mov rax, r8
    test rax, rax
    jns 1f
    neg rax                  # unsigned magnitude, including INT64_MIN
1:  call .Lbounds_decimal
    test r8, r8
    jns 2f
    dec rsi
    mov byte ptr [rsi], '-'
2:  lea rdi, [rip+.Lbounds_prefix]
    mov edx, offset .Lprefix_size
    call .Lbounds_prepend
    lea rdx, [rsp+128]
    sub rdx, rsi
.Lwrite:
    mov [rsp], rsi
    mov [rsp+8], rdx
    mov [rsp+16], r9
    mov rdi, r9
    call .Lsize
    mov [rsp+24], rdx
    mov rsi, rsp
    mov edx, r10d
    mov edi, 2
    mov eax, 20              # writev
    syscall
    mov edi, 101
    mov eax, 231
    syscall
    ud2
.Lsize:
    xor edx, edx
1:  cmp byte ptr [rdi+rdx], 0
    je 2f
    inc rdx
    jmp 1b
2:  ret
.Lbounds_decimal:
    xor edx, edx
    div rcx
    add dl, '0'
    dec rsi
    mov [rsi], dl
    test rax, rax
    jnz .Lbounds_decimal
    ret
.Lbounds_prepend:
    dec rdx
    dec rsi
    mov al, [rdi+rdx]
    mov [rsi], al
    test rdx, rdx
    jnz .Lbounds_prepend
    ret
.Lbounds_prefix:
    .ascii "error: index out of bounds (index "
.Lbounds_length:
    .ascii ", length "
.Lbounds_end:
.set .Llength_size, .Lbounds_end-.Lbounds_length
.set .Lprefix_size, .Lbounds_length-.Lbounds_prefix
.Loverflow:
    .asciz "error: integer overflow"
.Lshift:
    .asciz "error: shift amount out of range"
.Lzero:
    .asciz "error: division by zero"
.Lindex:
    .asciz "error: index out of bounds"
.Lpanic_text:
    .asciz "error: panic: "
.Lnewline:
    .byte 10
