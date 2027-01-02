    sub rsp, 152
    mov rsi, rsp
    mov eax, SYS_LSTAT
    syscall
    test rax, rax; js 1f
    cmp qword ptr [rsp + 16], 1; jne 1f
    mov eax, dword ptr [rsp + 24]
    mov edx, eax
    and edx, 0xf000
    cmp edx, 0x8000; jne 1f
    and eax, 0777
    test eax, 0222; jnz 2f
1:  mov eax, -1
2:  add rsp, 152
    ret
