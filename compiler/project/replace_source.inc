# Replace a writable, single-link regular file. rdi = NUL-terminated path,
# rsi = bytes, rdx = count. Return count or -1. The caller supplies rf_call
# for the native host or for the freestanding Linux x86-64 template.
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 40
    mov r12, rsi
    mov r13, rdx
    mov qword ptr [rbp - 48], rdx
    # Touch each page for the Windows stack guard. Two PATH_MAX buffers
    # hold the resolved destination and first the link, then the new name.
    sub rsp, 4096
    mov r14, rsp
    mov byte ptr [r14], 0
    sub rsp, 4096
    mov r15, rsp
    mov byte ptr [r15], 0
    xor ecx, ecx
.Lrf_copy:
    cmp ecx, 4096; jae .Lrf_fail
    mov al, byte ptr [rdi + rcx]
    mov byte ptr [r14 + rcx], al
    inc ecx
    test al, al; jnz .Lrf_copy

    mov ebx, 40
.Lrf_resolve:
    mov rdi, r14
    rf_call replace_mode
    test eax, eax; jns .Lrf_regular
    # Only follow a final symlink. The OS resolves parent components.
    test ebx, ebx; jz .Lrf_fail
    dec ebx
    mov rdi, r14; mov rsi, r15; mov edx, 4096
    rf_call readlink
    test eax, eax; jle .Lrf_fail
    cmp eax, 4096; jae .Lrf_fail
    mov byte ptr [r15 + rax], 0
    mov r8d, eax
    xor eax, eax
    cmp byte ptr [r15], '/'; je .Lrf_link
    call .Lrf_directory
.Lrf_link:
    lea ecx, [rax + r8]
    cmp ecx, 4096; jae .Lrf_fail
    lea rdi, [r14 + rax]
    mov rsi, r15
    mov ecx, r8d; inc ecx
    rep movsb
    jmp .Lrf_resolve

.Lrf_regular:
    mov dword ptr [rbp - 56], eax
.if HOST_WIN64 == 0
    # Check write access without truncation. On Linux the kernel reports
    # ETXTBSY here for a running executable. Let the build command retry.
    mov rdi, r14; mov esi, 1; xor edx, edx
    rf_call open
    test eax, eax; js .Lrf_open_failed
    mov edi, eax
    rf_call close
    test eax, eax; jnz .Lrf_fail
.endif
    call .Lrf_directory
    cmp eax, 4096 - 18; ja .Lrf_fail
    mov ecx, eax; mov rdi, r15; mov rsi, r14
    rep movsb
    mov dword ptr [rdi], 0x6d756c2e           # .luma-fmt
    mov dword ptr [rdi + 4], 0x6d662d61
    mov byte ptr [rdi + 8], 't'
    mov byte ptr [rdi + 17], 0
    lea rbx, [rdi + 9]
    rf_call getpid
    mov ecx, 8
.Lrf_pid:
    mov edx, eax; and edx, 15
    cmp edx, 10; jb 1f
    add edx, 39
1:  add edx, '0'
    dec ecx
    mov byte ptr [rbx + rcx], dl
    shr eax, 4
    test ecx, ecx; jnz .Lrf_pid
    # Never follow or remove a pre-existing temporary path.
    mov rdi, r15; mov esi, O_WCX; mov edx, 0600
    rf_call open
    test eax, eax; js .Lrf_fail
    mov rbx, rax
.Lrf_write:
    test r13, r13; jz .Lrf_close
    mov rdi, rbx; mov rsi, r12; mov rdx, r13
    rf_call write
    test eax, eax; jle .Lrf_abort
    add r12, rax
    sub r13, rax
    jmp .Lrf_write
.Lrf_close:
    mov rdi, rbx
    rf_call close
    test eax, eax; jnz .Lrf_remove
    mov rdi, r15; mov esi, dword ptr [rbp - 56]
    rf_call chmod
    test eax, eax; jnz .Lrf_remove
    mov rdi, r15; mov rsi, r14
    rf_call rename
    test eax, eax; jnz .Lrf_remove
    mov rax, qword ptr [rbp - 48]
    jmp .Lrf_return
.Lrf_abort:
    mov rdi, rbx
    rf_call close
.Lrf_remove:
    mov rdi, r15
    rf_call unlink
.Lrf_open_failed:
    cmp eax, -26; jne .Lrf_fail
    mov rax, -26
    jmp .Lrf_return
.Lrf_fail:
    mov rax, -1
.Lrf_return:
    lea rsp, [rbp - 40]
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# Directory prefix length in bytes, including the last separator.
.Lrf_directory:
    xor eax, eax
    xor ecx, ecx
.Lrf_scan:
    mov dl, byte ptr [r14 + rcx]
    test dl, dl; jz .Lrf_end
    inc ecx
    cmp dl, '/'; je .Lrf_sep
.if HOST_WIN64
    cmp dl, 92; je .Lrf_sep
    cmp dl, ':'; je .Lrf_sep
.endif
    jmp .Lrf_scan
.Lrf_sep:
    mov eax, ecx
    jmp .Lrf_scan
.Lrf_end:
    ret
