# compiler/backend/x86_64/modules/rt_fs_os.inc — Runtime: Linux/macOS/Windows fs & os
# --- Pure-ASM "fs" & "os" Runtime Helpers (Linux x86_64, macOS x86_64, Windows x86_64) ---
# Inlined into both independently emitted Linux helpers.
# rsi=path, r10=mode, r8=data, r9=len -> rax=len or -errno.
.macro X64_LINUX_WRITE_FILE
    mov edi, -100                           # AT_FDCWD
    mov edx, 0x41                           # O_WRONLY | O_CREAT
    test r9, r9
    jnz 10f
    or edx, 0x200                           # O_TRUNC for empty output
10: mov eax, 257                            # openat
    syscall
    cmp rax, -4                             # EINTR
    je 10b
    test rax, rax
    js 19f
    mov rdi, rax
    test r9, r9
    jz 16f
    xor r10d, r10d                          # no old suffix unless we keep the allocation

    # Keep the file offset at zero and never truncate devices or pipes.
    sub rsp, 144                            # Linux x86_64 struct stat
    mov rsi, rsp
11: mov eax, 5                              # fstat
    syscall
    cmp rax, -4
    je 11b
    test rax, rax
    js 20f
    mov edx, [rsp + 24]                     # st_mode
    mov rsi, [rsp + 48]                     # st_size
20:
    add rsp, 144
    test rax, rax
    js 17f
    and edx, 0xf000
    cmp edx, 0x8000                         # S_IFREG
    jne 13f
    test rsi, rsi                           # new or already empty
    jz 13f
    cmp rsi, r9                             # overwrite same-size files in place
    jne 21f
    mov r10d, 1
    jmp 13f
21:
    xor esi, esi
12: mov eax, 77                             # ftruncate(fd, 0)
    syscall
    cmp rax, -4
    je 12b
    test rax, rax
    js 17f

13: mov rsi, r8
    mov rdx, r9
14: mov eax, 1                              # write
    syscall
    test rax, rax
    jle 15f
    add rsi, rax
    sub rdx, rax
    jnz 14b
    jmp 16f
15: cmp rax, -4
    je 14b
    test rax, rax
    jnz 22f
    mov rax, -5                             # EIO: no progress
22: test r10d, r10d
    jz 17f
    # A failed replacement must not leave an old tail after the new prefix.
    # Best effort, preserving the original write error.
    mov r8, rax
    mov rsi, r9
    sub rsi, rdx
23: mov eax, 77
    syscall
    cmp rax, -4; je 23b
    jmp 18f
16: mov rax, r9
17: mov r8, rax
18: mov eax, 3                              # close once, preserve earlier errors
    syscall
    test rax, rax
    cmovns rax, r8
    test r8, r8
    cmovs rax, r8
19:
.endm

# r13 = size, r14 = optional local Vec<u8>. Its length stays zero, so a
# resize never copies stale file contents. Escaping strings use the arena.
.macro X64_FILE_BUFFER after_alloc, after_grow
    lea rdi, [r13 + 1]
    test r14, r14
    jz 31f
    cmp qword ptr [r14 + 16], rdi
    jae 32f
    mov rsi, rdi
    mov rdi, r14
    mov edx, 1
    .byte 0xE8; .long 0                      # HELPER_VEC_GROW
\after_grow:
32: mov r14, qword ptr [r14]
    jmp 33f
31: .byte 0xE8; .long 0                      # HELPER_STR_ALLOC
\after_alloc:
    mov r14, rax
33:
.endm

.macro X64_FS_HELPERS pfx, is_mac
# fs.readFile(rdi=path, rsi=out_res, rdx=scratch or NULL) -> rax=out_res
\pfx\()_fs_rf_start:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi                            # out_res
    mov r14, rdx
    .if \is_mac
        xor esi, esi                        # O_RDONLY
        xor edx, edx
    10: mov eax, 0x02000005                 # open(path, 0, 0)
        syscall
        jnc 1f
        neg rax
    1:
    .else
        mov rsi, rdi                        # path
        mov edi, -100                       # AT_FDCWD
        xor edx, edx                        # O_RDONLY
        xor r10d, r10d
    10: mov eax, 257                        # openat
        syscall
    .endif
    cmp rax, -4; je 10b                     # EINTR
    test rax, rax
    js 8f                                   # open error
    mov rbx, rax                            # fd
    # Linux can read at an explicit offset after SEEK_END, saving a rewind.
    mov rdi, rbx
    xor esi, esi
    mov edx, 2                              # SEEK_END
    .if \is_mac
        mov eax, 0x020000C7                 # lseek
        syscall
        jnc 2f
        mov rax, -1
    2:
    .else
    11: mov eax, 8                          # lseek
        syscall
        cmp rax, -4; je 11b
        mov r15d, 17                        # pread64
    .endif
    test rax, rax
    jns 3f
    mov r13d, 4096                          # pipe/proc fallback cap
    xor r15d, r15d                          # read on a non-seekable descriptor
    jmp 4f
3:  mov r13, rax                            # file size
    .if \is_mac
        mov rdi, rbx
        xor esi, esi
        xor edx, edx                        # SEEK_SET
        mov eax, 0x020000C7
        syscall
        jnc 12f
        neg rax
        jmp 7f
    12:
    .endif
    cmp r13, 0xFF00
    jbe 4f
    mov rax, -27                            # EFBIG
    jmp 7f
4:  X64_FILE_BUFFER \pfx\()_fs_rf_pa, \pfx\()_fs_rf_grow
    .if !\is_mac
        mov r9d, r15d
    .endif
    xor r15d, r15d                          # total read
5:  cmp r15, r13
    jae 6f
    mov rdi, rbx
    lea rsi, [r14 + r15]
    mov rdx, r13
    sub rdx, r15
    .if \is_mac
        mov eax, 0x02000003                 # read
        syscall
        jnc 51f
        neg rax
    51:
    .else
        mov r10, r15                        # file offset, ignored by read
        mov eax, r9d
        syscall
    .endif
    cmp rax, -4; je 5b
    test rax, rax
    js 7f
    jz 6f
    add r15, rax
    jmp 5b
6:  mov byte ptr [r14 + r15], 0
    xor eax, eax
7:  mov r15, rax                            # preserve the first error
    mov rdi, rbx
    .if \is_mac
        mov eax, 0x02000006                 # close
    .else
        mov eax, 3                          # close
    .endif
    syscall
    .if \is_mac
        jnc 71f
        neg rax
    71:
    .endif
    test r15, r15
    cmovs rax, r15
    test rax, rax
    js 8f
    mov qword ptr [r12], 0                  # ok
    mov qword ptr [r12 + 8], r14
    jmp 9f
8:  neg rax
    mov qword ptr [r12], 1                  # err(errno)
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
\pfx\()_fs_rf_end:

# fs.writeFile(rdi=path, rsi=data, rdx=out_res, rcx=len) -> rax=out_res
\pfx\()_fs_wf_start:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx                            # out_res
    mov r13, rdi                            # path
    mov r14, rsi                            # data
    mov r15, rcx                            # len
    .if \is_mac
        mov rdi, r13
        mov esi, 0x601                      # O_WRONLY | O_CREAT | O_TRUNC
        mov edx, 0644
    10: mov eax, 0x02000005                 # open
        syscall
        jnc 1f
        cmp eax, 4; je 10b
        neg rax
    1:
        test rax, rax
        js 8f
        mov rbx, rax                        # fd
        xor r8d, r8d                        # written
    2:  cmp r8, r15
        jae 4f
        push r8
        mov rdi, rbx
        lea rsi, [r14 + r8]
        mov rdx, r15
        sub rdx, r8
        mov eax, 0x02000004                 # write
        syscall
        jnc 3f
        neg rax
    3:
        pop r8
        cmp rax, -4; je 2b
        test rax, rax
        js 7f
        jz 6f
        add r8, rax
        jmp 2b
    4:  mov rdi, rbx
        mov eax, 0x02000006
        syscall
        jc 81f
    .else
        mov rsi, r13
        mov r10d, 0644
        mov r8, r14
        mov r9, r15
        X64_LINUX_WRITE_FILE
        test rax, rax
        js 8f
    .endif
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], r15
    jmp 9f
    .if \is_mac
    6:  mov rax, -5                         # EIO: no progress
    7:  push rax
        mov rdi, rbx
        mov eax, 0x02000006
        syscall
        pop rax
    .endif
8:  neg rax
81: mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
\pfx\()_fs_wf_end:

# fs.exists(rdi=path) -> rax=0/1
\pfx\()_fs_ex_start:
    .if \is_mac
        xor esi, esi
        mov eax, 0x02000021                 # access(path, F_OK)
        syscall
        jc 1f
        test rax, rax
        jnz 1f
        mov eax, 1
        ret
    1:  xor eax, eax
        ret
    .else
        mov rsi, rdi
        mov edi, -100                       # AT_FDCWD
        xor edx, edx                        # F_OK
        xor r10d, r10d
        mov eax, 269                        # faccessat
        syscall
        test rax, rax
        sete al
        movzx eax, al
        ret
    .endif
\pfx\()_fs_ex_end:

# fs.remove(rdi=path, rsi=out_res) -> rax=out_res (Result<i64, i64>)
\pfx\()_fs_rm_start:
    push r12
    mov r12, rsi
    .if \is_mac
        mov eax, 0x0200000A                 # unlink(path)
        syscall
        jnc 1f
        neg rax
    1:
    .else
        mov rsi, rdi
        mov edi, -100                       # AT_FDCWD
        xor edx, edx
        mov eax, 263                        # unlinkat
        syscall
    .endif
    test rax, rax
    js 2f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 3f
2:  neg rax
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
3:  mov rax, r12
    pop r12
    ret
\pfx\()_fs_rm_end:

# os.nowMs() -> rax=ms
\pfx\()_os_nm_start:
    .if \is_mac
        # Darwin gettimeofday writes a 64-bit tv_sec and 32-bit tv_usec.
        sub rsp, 24
        xor esi, esi
        xor edx, edx
        mov qword ptr [rsp], rsi
        mov qword ptr [rsp + 8], rsi
        mov rdi, rsp
        mov eax, 0x02000074
        syscall
        imul rcx, qword ptr [rsp], 1000
        mov eax, dword ptr [rsp + 8]
        add rsp, 24
        xor edx, edx
        mov r8d, 1000
        div r8
        add rax, rcx
        ret
    .else
        sub rsp, 24
        xor edi, edi                        # CLOCK_REALTIME
        mov rsi, rsp
        mov eax, 228                        # clock_gettime
        syscall
        mov rcx, qword ptr [rsp]
        imul rcx, rcx, 1000
        mov rax, qword ptr [rsp + 8]
        xor edx, edx
        mov r8d, 1000000
        div r8
        add rax, rcx
        add rsp, 24
        ret
    .endif
\pfx\()_os_nm_end:

# os.exit(rdi=code)
\pfx\()_os_ex_start:
    .if \is_mac
        mov eax, 0x02000001
    .else
        mov eax, 231
    .endif
    syscall
\pfx\()_os_ex_end:
.endm

X64_FS_HELPERS .Llin, 0
X64_FS_HELPERS .Lmac, 1

# POSIX os.argc / os.arg / os.env (shared between Linux x86_64 and macOS x86_64)
.Lpos_os_ac_start:
.Lpoac_bss:
    lea rax, [rip + 0]
    mov rax, qword ptr [rax]
    ret
.Lpos_os_ac_end:

.Lpos_os_ag_start:
.Lpoag_bss:
    lea rax, [rip + 0]
    test rdi, rdi
    js 1f
    cmp rdi, qword ptr [rax]
    jge 1f
    mov rcx, qword ptr [rax + 8]
    mov rcx, qword ptr [rcx + rdi * 8]
    mov qword ptr [rsi], 1
    mov qword ptr [rsi + 8], rcx
    mov rax, rsi
    ret
1:  mov qword ptr [rsi], 0
    mov qword ptr [rsi + 8], 0
    mov rax, rsi
    ret
.Lpos_os_ag_end:

.Lpos_os_ev_start:
.Lpoev_bss:
    lea rax, [rip + 0]
    mov r8, qword ptr [rax + 16]            # envp
    test r8, r8
    jz 4f
1:  mov r9, qword ptr [r8]                  # envp[i]
    test r9, r9
    jz 4f
    xor ecx, ecx
2:  mov al, byte ptr [rdi + rcx]
    test al, al
    jz 3f
    cmp byte ptr [r9 + rcx], al
    jne 5f
    inc rcx
    jmp 2b
3:  cmp byte ptr [r9 + rcx], '='
    jne 5f
    lea rax, [r9 + rcx + 1]
    mov qword ptr [rsi], 1
    mov qword ptr [rsi + 8], rax
    mov rax, rsi
    ret
5:  add r8, 8
    jmp 1b
4:  mov qword ptr [rsi], 0
    mov qword ptr [rsi + 8], 0
    mov rax, rsi
    ret
.Lpos_os_ev_end:

# --- Windows x86_64 "fs" & "os" Helpers (kernel32.dll IAT) ---
# Reserve 32768 UTF-16 code units, touching each guard page. The caller
# reserves the Win64 home area and stack arguments below this buffer.
.macro WIN_PATH_SPACE
    mov eax, 16
91: sub rsp, 4096
    test byte ptr [rsp], 0
    dec eax
    jnz 91b
.endm

# Convert a complete UTF-8 path. Reject malformed input or a path that
# won't fit, preserving the Win32 error code for the caller.
.macro WIN_PATH src, pos, cap, patch
    mov r8, \src
    mov r9d, -1
    mov ecx, 65001                          # CP_UTF8
    mov edx, 8                              # MB_ERR_INVALID_CHARS
    lea rax, [rsp + \pos]
    mov qword ptr [rsp + 32], rax
    mov qword ptr [rsp + 40], \cap
    .byte 0xFF, 0x15; .long 0
\patch:
    test eax, eax
.endm

# Convert a terminated UTF-16 name to the supplied UTF-8 buffer.
.macro WIN_NAME patch
    mov ecx, 65001
    mov edx, 0x80                           # WC_ERR_INVALID_CHARS
    mov r9d, -1
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    .byte 0xFF, 0x15; .long 0
\patch:
    test eax, eax
.endm

# fs.readFile(rdi=path, rsi=out_res, rdx=scratch or NULL) -> rax=out_res
.Lwin_fs_rf_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    mov r12, rsi                            # out_res
    mov r14, rdx
    and rsp, -16
    WIN_PATH_SPACE
    sub rsp, 64
    mov rbx, -1
    WIN_PATH rdi, 64, 32768, .Lwfrf_p_wide
    jz 7f
    lea rcx, [rsp + 64]
    mov edx, 0x80000000                     # GENERIC_READ
    mov r8d, .Lwin_read_share
    xor r9d, r9d                            # lpSecurityAttributes = NULL
    mov qword ptr [rsp + 32], 3             # OPEN_EXISTING
    mov qword ptr [rsp + 40], 0x80          # FILE_ATTRIBUTE_NORMAL
    mov qword ptr [rsp + 48], 0             # hTemplateFile = NULL
    .byte 0xFF, 0x15
    .long 0
.Lwfrf_p_cf:
    mov rbx, rax
    cmp rbx, -1; je 7f
    mov rcx, rbx
    lea rdx, [rsp + 56]
    .byte 0xFF, 0x15
    .long 0
.Lwfrf_p_gfs:
    mov r13d, eax
    cmp eax, -1; jne 1f
    .byte 0xFF, 0x15; .long 0
.Lwfrf_p_size_err:
    test eax, eax; jnz 8f                  # 0xffffffff can be a valid size
1:  mov eax, 27
    cmp dword ptr [rsp + 56], 0; jne 8f
    cmp r13d, 0xFF00; ja 8f
    X64_FILE_BUFFER .Lwfrf_p_al, .Lwfrf_p_grow
    mov rdi, r14                            # cursor (nonvolatile on Win64)
    test r13d, r13d; jz 3f
2:  mov rcx, rbx
    mov rdx, rdi
    mov r8d, r13d
    lea r9, [rsp + 56]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lwfrf_p_rf:
    test eax, eax; jz 7f
    mov eax, dword ptr [rsp + 56]
    test eax, eax; jz 5f
    add rdi, rax
    sub r13d, eax; jnz 2b
3:  mov byte ptr [rdi], 0
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], r14
    jmp 6f
5:  mov eax, 38                             # ERROR_HANDLE_EOF before expected size
    jmp 8f
7:  .byte 0xFF, 0x15; .long 0
.Lwfrf_p_gle:
8:  mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    cmp rbx, -1; je 9f
6:  mov rcx, rbx
    mov rbx, -1
    .byte 0xFF, 0x15; .long 0
.Lwfrf_p_ch:
    test eax, eax; jz 7b
9:  mov rax, r12
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_fs_rf_end:

# fs.writeFile(rdi=path, rsi=data, rdx=out_res, rcx=len) -> rax=out_res
.Lwin_fs_wf_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx                            # out_res
    mov r14, rsi                            # data
    mov r15, rcx                            # len
    and rsp, -16
    WIN_PATH_SPACE
    sub rsp, 64
    mov rbx, -1
    WIN_PATH rdi, 64, 32768, .Lwfwf_p_wide
    jz 7f
    lea rcx, [rsp + 64]
    mov edx, 0x40000000                     # GENERIC_WRITE
    xor r8d, r8d
    xor r9d, r9d
    mov qword ptr [rsp + 32], 2             # CREATE_ALWAYS
    mov qword ptr [rsp + 40], 0x80          # FILE_ATTRIBUTE_NORMAL
    mov qword ptr [rsp + 48], 0
    .byte 0xFF, 0x15
    .long 0
.Lwfwf_p_cf:
    mov rbx, rax
    cmp rbx, -1; je 7f
    mov r13, r15                            # remaining
    test r13, r13; jz 2f
1:  mov rcx, rbx
    mov rdx, r14
    mov r8d, 0x7fffffff
    cmp r13, r8; cmovb r8, r13
    lea r9, [rsp + 56]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lwfwf_p_wf:
    test eax, eax; jz 7f
    mov eax, dword ptr [rsp + 56]
    test eax, eax; jz 5f
    add r14, rax
    sub r13, rax; jnz 1b
2:  mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], r15
    jmp 6f
5:  mov eax, 29                             # ERROR_WRITE_FAULT: no progress
    jmp 8f
7:  .byte 0xFF, 0x15; .long 0
.Lwfwf_p_gle:
8:  mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    cmp rbx, -1; je 9f
6:  mov rcx, rbx
    mov rbx, -1
    .byte 0xFF, 0x15; .long 0
.Lwfwf_p_ch:
    test eax, eax; jz 7b
9:  mov rax, r12
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_fs_wf_end:

.Llin_fs_raw_start:
    mov r8, rsi                             # caller's byte buffer
    mov r9, rdx                             # capacity or requested byte count
    test rcx, rcx; jnz 5f
    xor esi, esi
1:  mov eax, 2; syscall                     # open(path, O_RDONLY)
    cmp rax, -4; je 1b
    test rax, rax; js 8f
    mov rdi, rax
    mov rsi, r8
    test rdx, rdx; jz 3f
2:  xor eax, eax; syscall                   # read(fd, cursor, remaining)
    cmp rax, -4; je 2b
    test rax, rax; js 4f
    jz 3f
    add rsi, rax
    sub rdx, rax
    jnz 2b
3:  mov eax, 3; syscall
    test rax, rax; js 8f
    mov rax, r9; sub rax, rdx
    ret
4:  mov eax, 3; syscall
    jmp 8f
5:  mov rsi, rdi
    mov r10, rcx
    X64_LINUX_WRITE_FILE
    test rax, rax; jns 9f
8:  mov rax, -1
9:  ret
.Llin_fs_raw_end:

.Lmac_fs_raw_start:
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    test r14, r14; jnz 5f
    mov eax, 0x2000005; xor esi, esi; xor edx, edx; syscall
    jc 8f
    mov rbx, rax; xor r14d, r14d
1:  cmp r14, r13; jae 2f
    mov eax, 0x2000003; mov rdi, rbx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14; syscall
    jnc 11f
    cmp eax, 4; je 1b
    jmp 71f
11:
    test rax, rax; jz 2f
    add r14, rax; jmp 1b
2:  mov eax, 0x2000006; mov rdi, rbx; syscall
    jc 8f
    mov rax, r14; jmp 9f
5:  mov eax, 0x2000005; mov esi, 0x601; mov rdx, r14; syscall
    jc 8f
    mov rbx, rax; xor r14d, r14d
6:  cmp r14, r13; jae 7f
    mov eax, 0x2000004; mov rdi, rbx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14; syscall
    jnc 61f
    cmp eax, 4; je 6b
    jmp 71f
61: test rax, rax; jz 71f
    add r14, rax; jmp 6b
7:  mov eax, 0x2000006; mov rdi, rbx; syscall
    jc 8f
    mov rax, r14; jmp 9f
71: mov eax, 0x2000006; mov rdi, rbx; syscall
8:  mov rax, -1
9:  pop r14; pop r13; pop r12; pop rbx; ret
.Lmac_fs_raw_end:

.Lwin_fs_raw_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    and rsp, -16
    test r13, r13; js 8f
    WIN_PATH_SPACE
    sub rsp, 64
    WIN_PATH rdi, 64, 32768, .Lwfraw_p_wide
    jz 8f
    lea rcx, [rsp + 64]
    xor r9d, r9d
    test r14, r14; jnz 1f
    mov edx, 0x80000000; mov r8d, .Lwin_read_share
    mov qword ptr [rsp + 32], 3; jmp 2f
1:  mov edx, 0x40000000; xor r8d, r8d
    mov qword ptr [rsp + 32], 2
2:  mov qword ptr [rsp + 40], 0x80; mov qword ptr [rsp + 48], 0
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_cf:
    cmp rax, -1; je 8f
    mov rbx, rax; xor edi, edi              # total transferred
    test r13, r13; jz 7f
3:  mov rcx, rbx; lea rdx, [r12 + rdi]
    mov r8d, 0x7fffffff
    cmp r13, r8; cmovb r8, r13
    lea r9, [rsp + 56]; mov qword ptr [rsp + 32], 0
    test r14, r14; jnz 4f
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_rf:
    test eax, eax; jnz 5f
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_gle:
    cmp eax, 109; je 7f                     # ERROR_BROKEN_PIPE is EOF
    jmp 6f
4:  .byte 0xFF, 0x15; .long 0
.Lwfraw_p_wf:
5:  test eax, eax; jz 6f
    mov eax, dword ptr [rsp + 56]
    test eax, eax; jnz 51f
    test r14, r14; jz 7f                    # EOF; a stalled write fails
6:  mov rdi, -1; jmp 7f
51: add rdi, rax
    sub r13, rax; jnz 3b
7:  mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_ch:
    test eax, eax; jz 8f
    mov rax, rdi; jmp 9f
8:  mov rax, -1
9:  lea rsp, [rbp - 32]
    pop r14; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_fs_raw_end:

# fs.exists(rdi=path) -> rax=0/1
.Lwin_fs_ex_start:
    push rbp
    mov rbp, rsp
    and rsp, -16
    WIN_PATH_SPACE
    sub rsp, 64
    WIN_PATH rdi, 64, 32768, .Lwfex_p_wide
    jz 9f
    lea rcx, [rsp + 64]
    .byte 0xFF, 0x15
    .long 0
.Lwfex_p_gfa:
    cmp eax, -1
    setne al
    movzx eax, al
9:  mov rsp, rbp
    pop rbp
    ret
.Lwin_fs_ex_end:

# fs.remove(rdi=path, rsi=out_res) -> rax=out_res
.Lwin_fs_rm_start:
    push rbp
    mov rbp, rsp
    push r12
    mov r12, rsi
    and rsp, -16
    WIN_PATH_SPACE
    sub rsp, 64
    WIN_PATH rdi, 64, 32768, .Lwfrm_p_wide
    jz 1f
    lea rcx, [rsp + 64]
    .byte 0xFF, 0x15
    .long 0
.Lwfrm_p_df:
    test eax, eax
    jz 1f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 9f
1:  .byte 0xFF, 0x15
    .long 0
.Lwfrm_p_gle:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    lea rsp, [rbp - 8]
    pop r12
    pop rbp
    ret
.Lwin_fs_rm_end:

# Windows startup uses the same UTF-8 argv layout as the POSIX helpers.
# The command line has at most 32767 UTF-16 units plus its terminator.
.Lwin_save_begin:
    sub rsp, 64
.Lwin_argv_base:
    lea rbx, [rip + 0]
    .byte 0xff, 0x15
    .long 0
.Lwin_get_cmd:
    mov r8, rax
    mov ecx, 65001
    xor edx, edx
    mov r9d, -1
    lea rdi, [rbx + WIN_ARGS_TEXT]
    mov qword ptr [rsp + 32], rdi
    mov qword ptr [rsp + 40], WIN_ARGS_BYTES
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    .byte 0xff, 0x15
    .long 0
.Lwin_utf8_cmd:
    add rsp, 64
    test eax, eax; jz .Lwin_save_end
    mov rsi, rdi
    lea r8, [rbx + 64]
    mov qword ptr [rbx + 8], r8
    xor r9d, r9d
    call .Lwin_split
    mov qword ptr [rbx], rax
    jmp .Lwin_save_end

# Shared by the compiler host and generated x64 programs. rsi = command
# line, rdi = decoded buffer (may alias rsi), r8 = argument pointers,
# r9 = optional original token starts. Return the number of arguments.
# Only backslashes immediately before a quote are special. Pairs yield
# literal slashes, and a remaining odd slash escapes the quote.
.global win64_split_args
win64_split_args:
.Lwin_split:
    xor r10d, r10d
.Lwa_skip:
    mov al, byte ptr [rsi]
    test al, al; jz .Lwa_done
    cmp al, 32; je 1f
    cmp al, 9; jne .Lwa_start
1:  inc rsi; jmp .Lwa_skip
.Lwa_start:
    mov qword ptr [r8 + r10 * 8], rdi
    test r9, r9; jz 1f
    mov qword ptr [r9 + r10 * 8], rsi
1:  inc r10d
    xor edx, edx
.Lwa_next:
    mov al, byte ptr [rsi]
    test al, al; jz .Lwa_last
    cmp al, 92; je .Lwa_slashes
    cmp al, 34; je .Lwa_quote
    test edx, edx; jnz .Lwa_copy
    cmp al, 32; je .Lwa_end
    cmp al, 9; je .Lwa_end
.Lwa_copy:
    movsb
    jmp .Lwa_next
.Lwa_slashes:
    mov rcx, rsi
1:  inc rsi
    cmp byte ptr [rsi], 92; je 1b
    sub rcx, rsi
    neg rcx
    cmp byte ptr [rsi], 34; jne 2f
    shr rcx, 1
    rep stosb
    jc .Lwa_copy
    jmp .Lwa_quote
2:  rep stosb
    jmp .Lwa_next
.Lwa_quote:
    inc rsi
    test edx, edx; jz 1f
    cmp byte ptr [rsi], 34; je .Lwa_copy
1:  xor edx, 1
    jmp .Lwa_next
.Lwa_end:
    inc rsi
    xor eax, eax
    stosb
    jmp .Lwa_skip
.Lwa_last:
    mov byte ptr [rdi], 0
.Lwa_done:
    mov qword ptr [r8 + r10 * 8], 0
    mov eax, r10d
    ret
.Lwin_save_end:

# os.env(rdi=name, rsi=out_opt) on Windows: GetEnvironmentVariableA
.Lwin_os_ev_start:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                            # name
    mov r13, rsi                            # out_opt
    and rsp, -16
    sub rsp, 32
    mov rcx, r12
    xor edx, edx
    xor r8d, r8d
    .byte 0xFF, 0x15
    .long 0
.Lwoev_p_ge1:
    test eax, eax
    jz 8f
    mov r14d, eax                           # needed size incl NUL
    mov edi, eax
    .byte 0xE8
    .long 0
.Lwoev_p_al:
    mov r15, rax                            # save buf across GetEnvironmentVariableA
    mov rcx, r12
    mov rdx, r15
    mov r8d, r14d
    .byte 0xFF, 0x15
    .long 0
.Lwoev_p_ge2:
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], r15
    jmp 9f
8:  mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], 0
9:  mov rax, r13
    lea rsp, [rbp - 32]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret
.Lwin_os_ev_end:

# FILETIME is in 100 ns ticks since 1601. Use the space above the
# 32-byte Windows home area for the eight-byte result.
.Lwin_os_nm_start:
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 48
    lea rcx, [rsp + 32]
    .byte 0xFF, 0x15
    .long 0
.Lwonm_p_time:
    mov rax, qword ptr [rsp + 32]
    xor edx, edx
    mov ecx, 10000
    div rcx
    mov rcx, 11644473600000
    sub rax, rcx
    mov rsp, rbp
    pop rbp
    ret
.Lwin_os_nm_end:

# os.exit(rdi=code) on Windows: ExitProcess(ecx)
.Lwin_os_ex_start:
    and rsp, -16
    sub rsp, 32
    mov ecx, edi
    .byte 0xFF, 0x15
    .long 0
.Lwoex_p_ep:
.Lwin_os_ex_end:

# --- Extended "fs" & "os" Runtime Helpers (v0.8: dirs, stat, pid, sleepMs, cwd, chdir, exec, execOutput) ---

# HELPER_FS_PATH_OP(rdi=p1, rsi=p2, rdx=out_res, ecx=op: 0=mkdir, 1=rmdir, 2=rename, 3=chdir) -> rax=out_res
.Llin_fs_path_start:
    mov r8, rdx
    cmp ecx, 0; je 0f
    cmp ecx, 1; je 1f
    cmp ecx, 2; je 2f
    mov eax, 80                             # SYS_chdir
    jmp 4f
0:  mov esi, 0755
    mov eax, 83                             # SYS_mkdir
    jmp 4f
1:  mov eax, 84                             # SYS_rmdir
    jmp 4f
2:  mov eax, 82                             # SYS_rename
4:  syscall
    test rax, rax
    js 5f
    mov qword ptr [r8], 0
    mov qword ptr [r8 + 8], 0
    mov rax, r8
    ret
5:  neg rax
    mov qword ptr [r8], 1
    mov qword ptr [r8 + 8], rax
    mov rax, r8
    ret
.Llin_fs_path_end:

.Lmac_fs_path_start:
    mov r8, rdx
    cmp ecx, 0; je 0f
    cmp ecx, 1; je 1f
    cmp ecx, 2; je 2f
    mov eax, 0x0200000C                     # macOS chdir
    jmp 4f
0:  mov esi, 0755
    mov eax, 0x02000088                     # macOS mkdir
    jmp 4f
1:  mov eax, 0x02000089                     # macOS rmdir
    jmp 4f
2:  mov eax, 0x02000080                     # macOS rename
4:  syscall
    jc 5f
    mov qword ptr [r8], 0
    mov qword ptr [r8 + 8], 0
    mov rax, r8
    ret
5:  mov qword ptr [r8], 1
    mov qword ptr [r8 + 8], rax
    mov rax, r8
    ret
.Lmac_fs_path_end:

.Lwin_fs_path_start:
    push rbp
    mov rbp, rsp
    push r12
    mov r12, rdx
    and rsp, -16
    WIN_PATH_SPACE
    sub rsp, 64
    mov dword ptr [rsp + 56], ecx
    WIN_PATH rdi, 64, 32768, .Lwfpo_p_wide
    jz 5f
    lea rcx, [rsp + 64]
    mov eax, dword ptr [rsp + 56]
    cmp eax, 0; je 0f
    cmp eax, 1; je 1f
    cmp eax, 2; je 2f
    .byte 0xFF, 0x15; .long 0
.Lwfpo_p_cd:
    jmp 4f
0:  xor edx, edx
    .byte 0xFF, 0x15; .long 0
.Lwfpo_p_mk:
    jmp 4f
1:  .byte 0xFF, 0x15; .long 0
.Lwfpo_p_rm:
    jmp 4f
2:  WIN_PATH_SPACE
    WIN_PATH rsi, 64, 32768, .Lwfpo_p_wide2
    jz 5f
    lea rcx, [rsp + 65536 + 64]
    lea rdx, [rsp + 64]
    .byte 0xFF, 0x15; .long 0
.Lwfpo_p_mv:
4:  test eax, eax
    jz 5f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 9f
5:  .byte 0xFF, 0x15; .long 0
.Lwfpo_p_gle:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    lea rsp, [rbp - 8]
    pop r12
    pop rbp
    ret
.Lwin_fs_path_end:

# HELPER_FS_STAT_OP(rdi=path, rsi=out_res, edx=op: 0=isDir, 1=isFile, 2=fileSize) -> rax
.Llin_fs_stat_start:
    push r12
    push r13
    sub rsp, 152                            # struct stat (144B) + align
    mov r12, rsi
    mov r13d, edx
    mov rsi, rsp
    mov eax, 4                              # SYS_stat
    syscall
    test rax, rax
    js 8f
    cmp r13d, 2; je 2f
    mov eax, dword ptr [rsp + 24]           # st_mode
    and eax, 0xF000
    cmp r13d, 0; je 0f
    cmp eax, 0x8000                         # S_IFREG
    sete al
    movzx eax, al
    jmp 9f
0:  cmp eax, 0x4000                         # S_IFDIR
    sete al
    movzx eax, al
    jmp 9f
2:  mov rax, qword ptr [rsp + 48]           # st_size
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
8:  cmp r13d, 2; jne 81f
    neg rax
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
81: xor eax, eax
9:  add rsp, 152
    pop r13
    pop r12
    ret
.Llin_fs_stat_end:

.Lmac_fs_stat_start:
    push r12
    push r13
    sub rsp, 152
    mov r12, rsi
    mov r13d, edx
    mov rsi, rsp
    mov eax, 0x02000152                     # macOS stat64
    syscall
    jc 8f
    cmp r13d, 2; je 2f
    movzx eax, word ptr [rsp + 4]           # st_mode
    and eax, 0xF000
    cmp r13d, 0; je 0f
    cmp eax, 0x8000
    sete al
    movzx eax, al
    jmp 9f
0:  cmp eax, 0x4000
    sete al
    movzx eax, al
    jmp 9f
2:  mov rax, qword ptr [rsp + 96]           # st_size
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
8:  cmp r13d, 2; jne 81f
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
81: xor eax, eax
9:  add rsp, 152
    pop r13
    pop r12
    ret
.Lmac_fs_stat_end:

.Lwin_fs_stat_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    mov r12, rsi
    mov r13d, edx
    and rsp, -16
    WIN_PATH_SPACE
    sub rsp, 64
    WIN_PATH rdi, 64, 32768, .Lwfso_p_wide
    jnz 3f
    cmp r13d, 2; je 8f
    jmp 81f
3:  lea rcx, [rsp + 64]
    cmp r13d, 2; je 2f
    .byte 0xFF, 0x15; .long 0
.Lwfso_p_gfa:
    cmp eax, -1; je 81f
    and eax, 0x10                           # FILE_ATTRIBUTE_DIRECTORY
    cmp r13d, 0; je 0f
    test eax, eax
    setz al
    movzx eax, al
    jmp 9f
0:  test eax, eax
    setnz al
    movzx eax, al
    jmp 9f
2:  mov edx, 0x80000000                     # GENERIC_READ
    mov r8d, .Lwin_read_share
    xor r9d, r9d
    mov qword ptr [rsp + 32], 3             # OPEN_EXISTING
    mov qword ptr [rsp + 40], 0x80
    mov qword ptr [rsp + 48], 0
    .byte 0xFF, 0x15; .long 0
.Lwfso_p_cf:
    cmp rax, -1; je 8f
    mov rbx, rax
    mov dword ptr [rsp + 56], 0
    mov rcx, rbx
    lea rdx, [rsp + 56]
    .byte 0xFF, 0x15; .long 0
.Lwfso_p_gfs:
    mov r13d, eax
    mov eax, dword ptr [rsp + 56]
    shl rax, 32
    or r13, rax
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwfso_p_ch:
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], r13
    mov rax, r12
    jmp 9f
8:  .byte 0xFF, 0x15; .long 0
.Lwfso_p_gle:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
81: xor eax, eax
9:  lea rsp, [rbp - 24]
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_fs_stat_end:

# HELPER_FS_LIST_DIR(rdi=path, rsi=out_vec) -> rax=out_vec (Vec<str>)
.Llin_fs_ld_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 4104                           # 4096B dirent buf + 8B align
    mov r12, rsi
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    mov qword ptr [r12 + 16], 0
    mov esi, 0x10000                        # O_RDONLY | O_DIRECTORY
    xor edx, edx
    mov eax, 2                              # SYS_open
    syscall
    test rax, rax
    js .Llfld_done
    mov rbx, rax
.Llfld_read:
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 4096
    mov eax, 217                            # SYS_getdents64
    syscall
    test rax, rax
    jle .Llfld_close
    mov r13, rax
    xor r14d, r14d
.Llfld_ent:
    cmp r14, r13
    jae .Llfld_read
    movzx eax, word ptr [rsp + r14 + 16]    # d_reclen
    test eax, eax
    jz .Llfld_read
    lea r15, [rsp + r14 + 19]               # d_name
    add r14, rax
    cmp byte ptr [r15], '.'
    jne .Llfld_add
    cmp byte ptr [r15 + 1], 0
    je .Llfld_ent
    cmp byte ptr [r15 + 1], '.'
    jne .Llfld_add
    cmp byte ptr [r15 + 2], 0
    je .Llfld_ent
.Llfld_add:
    xor ecx, ecx
1:  cmp byte ptr [r15 + rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Llfld_p_sa:
    pop rcx
    inc rcx
    mov rdi, rax
    mov rsi, r15
    push rax
    rep movsb
    pop rsi                                 # entry str
    mov rdi, r12
    mov edx, 8
    .byte 0xE8; .long 0
.Llfld_p_vp:
    jmp .Llfld_ent
.Llfld_close:
    mov rdi, rbx
    mov eax, 3                              # SYS_close
    syscall
.Llfld_done:
    mov rax, r12
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Llin_fs_ld_end:

.Lmac_fs_ld_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 4120                           # [rsp..4095]=buf, [rsp+4096]=basep
    mov r12, rsi
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    mov qword ptr [r12 + 16], 0
    mov esi, 0x100000                       # macOS O_RDONLY | O_DIRECTORY
    xor edx, edx
    mov eax, 0x02000005                     # macOS open
    syscall
    jc .Lmfld_done
    mov rbx, rax
    mov qword ptr [rsp + 4096], 0
.Lmfld_read:
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 4096
    lea r10, [rsp + 4096]
    mov eax, 0x02000158                     # macOS getdirentries64
    syscall
    jc .Lmfld_close
    test rax, rax
    jle .Lmfld_close
    mov r13, rax
    xor r14d, r14d
.Lmfld_ent:
    cmp r14, r13
    jae .Lmfld_read
    movzx eax, word ptr [rsp + r14 + 16]    # d_reclen
    test eax, eax
    jz .Lmfld_read
    lea r15, [rsp + r14 + 21]               # d_name (macOS 64-bit dirent)
    add r14, rax
    cmp byte ptr [r15], '.'
    jne .Lmfld_add
    cmp byte ptr [r15 + 1], 0
    je .Lmfld_ent
    cmp byte ptr [r15 + 1], '.'
    jne .Lmfld_add
    cmp byte ptr [r15 + 2], 0
    je .Lmfld_ent
.Lmfld_add:
    xor ecx, ecx
1:  cmp byte ptr [r15 + rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Lmfld_p_sa:
    pop rcx
    inc rcx
    mov rdi, rax
    mov rsi, r15
    push rax
    rep movsb
    pop rsi
    mov rdi, r12
    mov edx, 8
    .byte 0xE8; .long 0
.Lmfld_p_vp:
    jmp .Lmfld_ent
.Lmfld_close:
    mov rdi, rbx
    mov eax, 0x02000006                     # macOS close
    syscall
.Lmfld_done:
    mov rax, r12
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lmac_fs_ld_end:

.Lwin_fs_ld_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    WIN_PATH_SPACE
    sub rsp, 656                            # 64 argument bytes + WIN32_FIND_DATAW
    mov r12, rsi
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    mov qword ptr [r12 + 16], 0
    WIN_PATH rdi, 656, 32766, .Lwfld_p_wide
    jz .Lwfld_done
    lea rcx, [rsp + 656]
    mov word ptr [rcx + rax * 2 - 2], 92
    mov dword ptr [rcx + rax * 2], '*'
    lea rdx, [rsp + 64]
    .byte 0xFF, 0x15; .long 0
.Lwfld_p_ff:
    cmp rax, -1
    je .Lwfld_done
    mov rbx, rax
.Lwfld_ent:
    lea r8, [rsp + 64 + 44]                 # cFileName
    cmp word ptr [r8], '.'
    jne .Lwfld_add
    cmp word ptr [r8 + 2], 0
    je .Lwfld_next
    cmp word ptr [r8 + 2], '.'
    jne .Lwfld_add
    cmp word ptr [r8 + 4], 0
    je .Lwfld_next
.Lwfld_add:
    # Reuse the search pattern buffer after FindFirstFileW.
    lea r14, [rsp + 656]
    mov qword ptr [rsp + 32], r14
    mov qword ptr [rsp + 40], 780           # 260 UTF-16 units
    WIN_NAME .Lwfld_p_utf8
    jz .Lwfld_next
    mov r15d, eax
    mov edi, eax
    .byte 0xE8; .long 0
.Lwfld_p_sa2:
    mov rcx, r15
    mov rdi, rax
    mov rsi, r14
    rep movsb
    mov rsi, rax
    mov rdi, r12
    mov edx, 8
    .byte 0xE8; .long 0
.Lwfld_p_vp:
.Lwfld_next:
    mov rcx, rbx
    lea rdx, [rsp + 64]
    .byte 0xFF, 0x15; .long 0
.Lwfld_p_fn:
    test eax, eax
    jnz .Lwfld_ent
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwfld_p_fc:
.Lwfld_done:
    mov rax, r12
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_fs_ld_end:

# HELPER_OS_MISC(rdi=arg0, esi=op: 0=pid, 1=sleepMs, 2=cwd) -> rax
.Llin_os_misc_start:
    cmp esi, 0; je 0f
    cmp esi, 1; je 1f
    # op == 2: cwd()
    push rbp
    mov rbp, rsp
    sub rsp, 4096
    mov rdi, rsp
    mov esi, 4096
    mov eax, 79                             # SYS_getcwd
    syscall
    test rax, rax
    jle 21f
    xor ecx, ecx
20: cmp byte ptr [rsp + rcx], 0
    je 22f
    inc rcx
    jmp 20b
21: xor ecx, ecx
22: lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Llom_p_sa:
    pop rcx
    mov rdi, rax
    lea rsi, [rsp]
    push rax
    rep movsb
    mov byte ptr [rdi], 0
    pop rax
    leave
    ret
0:  mov eax, 39                             # SYS_getpid
    syscall
    ret
1:  test rdi, rdi
    jle 19f
    sub rsp, 24
    mov rax, rdi
    xor edx, edx
    mov ecx, 1000
    div rcx
    imul rdx, rdx, 1000000
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    # Reuse the timespec for the remaining interval after an interruption.
.Llom_sleep_retry:
    mov rdi, rsp
    mov rsi, rsp
    mov eax, 35                             # SYS_nanosleep
    syscall
    cmp rax, -4                             # -EINTR
    je .Llom_sleep_retry
    add rsp, 24
19: ret
.Llin_os_misc_end:

.Lmac_os_misc_start:
    cmp esi, 0; je 0f
    cmp esi, 1; je 1f
    # op == 2: cwd() via open(".") + fcntl(fd, F_GETPATH=50, buf)
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 1048
    lea rdi, [rip + .Lmom_dot]
    xor esi, esi
    xor edx, edx
    mov eax, 0x02000005                     # macOS open
    syscall
    jc 21f
    mov rbx, rax
    mov rdi, rbx
    mov esi, 50                             # F_GETPATH
    mov rdx, rsp
    mov eax, 0x0200005C                     # macOS fcntl
    syscall
    pushfq
    mov rdi, rbx
    mov eax, 0x02000006                     # macOS close
    syscall
    popfq
    jc 21f
    xor ecx, ecx
20: cmp byte ptr [rsp + rcx], 0
    je 22f
    inc rcx
    jmp 20b
21: xor ecx, ecx
22: lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Lmom_p_sa:
    pop rcx
    mov rdi, rax
    mov rsi, rsp
    push rax
    rep movsb
    mov byte ptr [rdi], 0
    pop rax
    lea rsp, [rbp - 8]
    pop rbx
    pop rbp
    ret
0:  mov eax, 0x02000014                     # macOS getpid
    syscall
    ret
1:  test rdi, rdi
    jle 19f
    sub rsp, 24
    mov rax, rdi
    xor edx, edx
    mov ecx, 1000
    div rcx
    imul edx, edx, 1000
    mov qword ptr [rsp], rax
    mov dword ptr [rsp + 8], edx
    mov dword ptr [rsp + 12], 0
    xor edi, edi
    xor esi, esi
    xor edx, edx
    xor r10d, r10d
    mov r8, rsp
    mov eax, 0x0200005D                     # macOS select
    syscall
    add rsp, 24
19: ret
.Lmom_dot: .asciz "."
.Lmac_os_misc_end:

.Lwin_os_misc_start:
    cmp esi, 0; je 0f
    cmp esi, 1; je 1f
    push rbp
    mov rbp, rsp
    and rsp, -16
    WIN_PATH_SPACE
    sub rsp, 64
    mov ecx, 32768
    lea rdx, [rsp + 64]
    .byte 0xFF, 0x15; .long 0
.Lwom_p_cwd:
    cmp eax, 32768
    jb 2f
    xor eax, eax
2:  test eax, eax
    jnz 3f
    mov word ptr [rsp + 64], 0
3:  lea edi, [rax + rax * 2 + 1]
    mov qword ptr [rsp + 40], rdi
    .byte 0xE8; .long 0
.Lwom_p_sa:
    mov rdi, rax
    mov qword ptr [rsp + 32], rax
    lea r8, [rsp + 64]
    WIN_NAME .Lwom_p_utf8
    jnz 4f
    mov byte ptr [rdi], 0
4:  mov rax, rdi
    leave
    ret
0:  push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    .byte 0xFF, 0x15; .long 0
.Lwom_p_pid:
    leave
    ret
1:  test rdi, rdi
    jle 19f
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    mov ecx, edi
    .byte 0xFF, 0x15; .long 0
.Lwom_p_slp:
    leave
19: ret
.Lwin_os_misc_end:

# HELPER_OS_EXEC(rdi=cmd, rsi=out_res, edx=op: 0=exec, 1=execOutput) -> rax
.Llin_os_exec_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 4216                           # 5*8+4216=4256 (rsp%16==0)
    # [rbp-48]=pipe_fds[2], [rbp-56]=wstatus, [rbp-88..rbp-65]=sb(24B), [rbp-120..rbp-89]=argv[4], [rsp..rsp+4096]=chunk
    mov r12, rdi                            # cmd
    mov r13, rsi                            # out_res
    mov r14d, edx                           # op
    test r14d, r14d
    jz .Lloe_fork
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 80], 0
    mov qword ptr [rbp - 72], 0
    lea rdi, [rbp - 48]
    mov eax, 22                             # SYS_pipe
    syscall
    test rax, rax
    js .Lloe_err
.Lloe_fork:
    mov eax, 57                             # SYS_fork
    syscall
    test rax, rax
    js .Lloe_fork_fail
    jnz .Lloe_parent
    # Child: redirect stdout if op==1, then execve("/bin/sh", ["/bin/sh", "-c", cmd, NULL], envp)
    test r14d, r14d
    jz 1f
    mov edi, dword ptr [rbp - 48]           # rd_fd
    mov eax, 3                              # SYS_close
    syscall
    mov edi, dword ptr [rbp - 44]           # wr_fd
    mov esi, 1                              # stdout
    mov eax, 33                             # SYS_dup2
    syscall
    mov edi, dword ptr [rbp - 44]
    mov eax, 3                              # SYS_close
    syscall
1:  lea rdi, [rip + .Lloe_sh]
    lea rax, [rip + .Lloe_c]
    mov qword ptr [rbp - 120], rdi
    mov qword ptr [rbp - 112], rax
    mov qword ptr [rbp - 104], r12
    mov qword ptr [rbp - 96], 0
    lea rsi, [rbp - 120]
.Lloe_bss:
    lea rax, [rip + 0]                      # patched to bss
    mov rdx, qword ptr [rax + 16]           # saved envp
    mov eax, 59                             # SYS_execve
    syscall
    mov edi, 127
    mov eax, 231                            # SYS_exit_group
    syscall
.Lloe_parent:
    mov rbx, rax                            # child pid
    test r14d, r14d
    jz .Lloe_wait
    mov edi, dword ptr [rbp - 44]           # close wr_fd
    mov eax, 3
    syscall
.Lloe_rd:
    mov edi, dword ptr [rbp - 48]           # rd_fd
    mov rsi, rsp
    mov edx, 4096
    xor eax, eax                            # SYS_read
    syscall
    test rax, rax
    jle .Lloe_rd_done
    mov byte ptr [rsp + rax], 0
    lea rdi, [rbp - 88]                     # &sb
    mov rsi, rsp
    .byte 0xE8; .long 0
.Lloe_p_sba:
    jmp .Lloe_rd
.Lloe_rd_done:
    mov edi, dword ptr [rbp - 48]           # close rd_fd
    mov eax, 3
    syscall
.Lloe_wait:
    mov rdi, rbx
    lea rsi, [rbp - 56]
    xor edx, edx
    xor r10d, r10d
    mov eax, 61                             # SYS_wait4
    syscall
    mov eax, dword ptr [rbp - 56]
    mov ecx, eax
    and ecx, 0x7F
    jnz 2f
    shr eax, 8
    and eax, 0xFF
    jmp 3f
2:  lea eax, [rcx + 128]
3:  test r14d, r14d
    jz .Lloe_done
    mov r15, rax                            # exit code
    test r15, r15
    jnz .Lloe_out_err
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lloe_p_sbt:
    mov r12, rax
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lloe_p_vf1:
    mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], r12
    mov rax, r13
    jmp .Lloe_done
.Lloe_out_err:
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lloe_p_vf2:
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], r15
    mov rax, r13
    jmp .Lloe_done
.Lloe_fork_fail:
    test r14d, r14d
    jz .Lloe_err
    mov edi, dword ptr [rbp - 48]; mov eax, 3; syscall
    mov edi, dword ptr [rbp - 44]; mov eax, 3; syscall
.Lloe_err:
    mov rax, -1
    test r14d, r14d
    jz .Lloe_done
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], rax
    mov rax, r13
.Lloe_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lloe_sh: .asciz "/bin/sh"
.Lloe_c:  .asciz "-c"
.Llin_os_exec_end:

.Lmac_os_exec_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 4216
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    test r14d, r14d
    jz .Lmoe_fork
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 80], 0
    mov qword ptr [rbp - 72], 0
    mov eax, 0x0200002A                     # macOS pipe() -> eax=rd, edx=wr
    syscall
    jc .Lmoe_err
    mov dword ptr [rbp - 48], eax
    mov dword ptr [rbp - 44], edx
.Lmoe_fork:
    mov eax, 0x02000002                     # macOS fork() -> child has edx!=0
    syscall
    jc .Lmoe_fork_fail
    test edx, edx
    jz .Lmoe_parent
    test r14d, r14d
    jz 1f
    mov edi, dword ptr [rbp - 48]; mov eax, 0x02000006; syscall
    mov edi, dword ptr [rbp - 44]; mov esi, 1; mov eax, 0x0200005A; syscall
    mov edi, dword ptr [rbp - 44]; mov eax, 0x02000006; syscall
1:  lea rdi, [rip + .Lmoe_sh]
    lea rax, [rip + .Lmoe_c]
    mov qword ptr [rbp - 120], rdi
    mov qword ptr [rbp - 112], rax
    mov qword ptr [rbp - 104], r12
    mov qword ptr [rbp - 96], 0
    lea rsi, [rbp - 120]
.Lmoe_bss:
    lea rax, [rip + 0]
    mov rdx, qword ptr [rax + 16]
    mov eax, 0x0200003B                     # macOS execve
    syscall
    mov edi, 127
    mov eax, 0x02000001                     # macOS _exit
    syscall
.Lmoe_parent:
    mov rbx, rax
    test r14d, r14d
    jz .Lmoe_wait
    mov edi, dword ptr [rbp - 44]; mov eax, 0x02000006; syscall
.Lmoe_rd:
    mov edi, dword ptr [rbp - 48]
    mov rsi, rsp
    mov edx, 4096
    mov eax, 0x02000003                     # macOS read
    syscall
    jc .Lmoe_rd_done
    test rax, rax
    jle .Lmoe_rd_done
    mov byte ptr [rsp + rax], 0
    lea rdi, [rbp - 88]
    mov rsi, rsp
    .byte 0xE8; .long 0
.Lmoe_p_sba:
    jmp .Lmoe_rd
.Lmoe_rd_done:
    mov edi, dword ptr [rbp - 48]; mov eax, 0x02000006; syscall
.Lmoe_wait:
    mov rdi, rbx
    lea rsi, [rbp - 56]
    xor edx, edx
    xor r10d, r10d
    mov eax, 0x02000007                     # macOS wait4
    syscall
    mov eax, dword ptr [rbp - 56]
    mov ecx, eax
    and ecx, 0x7F
    jnz 2f
    shr eax, 8
    and eax, 0xFF
    jmp 3f
2:  lea eax, [rcx + 128]
3:  test r14d, r14d
    jz .Lmoe_done
    mov r15, rax
    test r15, r15
    jnz .Lmoe_out_err
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lmoe_p_sbt:
    mov r12, rax
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lmoe_p_vf1:
    mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], r12
    mov rax, r13
    jmp .Lmoe_done
.Lmoe_out_err:
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lmoe_p_vf2:
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], r15
    mov rax, r13
    jmp .Lmoe_done
.Lmoe_fork_fail:
    test r14d, r14d
    jz .Lmoe_err
    mov edi, dword ptr [rbp - 48]; mov eax, 0x02000006; syscall
    mov edi, dword ptr [rbp - 44]; mov eax, 0x02000006; syscall
.Lmoe_err:
    mov rax, -1
    test r14d, r14d
    jz .Lmoe_done
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], rax
    mov rax, r13
.Lmoe_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lmoe_sh: .asciz "/bin/sh"
.Lmoe_c:  .asciz "-c"
.Lmac_os_exec_end:

.Llinux_fork:
    mov eax, SYS_FORK
    syscall
.Llinux_fork_end:

.Lmac_fork:
    mov eax, 0x02000002
    syscall
    jnc 1f
    neg rax                                 # Darwin reports positive errno with carry set.
    jmp 2f
1:  test edx, edx                           # Only the child has a nonzero second result.
    jz 2f
    xor eax, eax
2:
.Lmac_fork_end:

.Lwin_os_exec_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 1376
    and rsp, -16                            # rsp%16==0, < 4KB, disjoint from [rbp-1280]
    # [rbp-64..41]=sb(24B), [rbp-88..65]=pi(24B), [rbp-192..89]=si(104B), [rbp-216..193]=sa(24B)
    # [rbp-224]=hRd, [rbp-232]=hWr, [rbp-240]=exitCode/nRead, [rbp-1280..256]=chunk(1024B)
    mov r12, rdi                            # cmd
    mov r13, rsi                            # out_res
    mov r14d, edx                           # op
    # Build "cmd.exe /c " + cmd via HELPER_STR_ALLOC
    xor ecx, ecx
1:  cmp byte ptr [r12 + rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  lea rdi, [rcx + 12]
    push rcx
    .byte 0xE8; .long 0
.Lwoe_p_sa:
    pop rcx
    mov r15, rax                            # full cmdline
    mov rdi, rax
    lea rsi, [rip + .Lwoe_pfx]
    push rcx
    mov ecx, 11
    rep movsb
    pop rcx
    mov rsi, r12
    inc rcx
    rep movsb
    # Zero si (104B), pi (24B), sb (24B)
    lea rdi, [rbp - 192]
    xor eax, eax
    mov ecx, 19                             # 152 bytes = 19 qwords
    rep stosq
    mov dword ptr [rbp - 192], 104          # si.cb = 104
    test r14d, r14d
    jz .Lwoe_spawn
    mov dword ptr [rbp - 216], 24           # sa.nLength
    mov qword ptr [rbp - 208], 0
    mov dword ptr [rbp - 200], 1            # sa.bInheritHandle = TRUE
    lea rcx, [rbp - 224]                    # &hRd
    lea rdx, [rbp - 232]                    # &hWr
    lea r8, [rbp - 216]                     # &sa
    xor r9d, r9d
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_cp:
    test eax, eax
    jz .Lwoe_err
    mov rcx, qword ptr [rbp - 224]
    mov edx, 1                              # HANDLE_FLAG_INHERIT
    xor r8d, r8d
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_shi:
    mov dword ptr [rbp - 192 + 60], 0x100   # STARTF_USESTDHANDLES
    mov ecx, -10                            # STD_INPUT_HANDLE
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_gsh1:
    mov qword ptr [rbp - 192 + 80], rax
    mov rax, qword ptr [rbp - 232]
    mov qword ptr [rbp - 192 + 88], rax     # hStdOutput = hWr
    mov ecx, -12                            # STD_ERROR_HANDLE
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_gsh2:
    mov qword ptr [rbp - 192 + 96], rax
.Lwoe_spawn:
    xor ecx, ecx
    mov rdx, r15                            # lpCommandLine
    xor r8d, r8d
    xor r9d, r9d
    mov qword ptr [rsp + 0x20], r14         # bInheritHandles = op
    mov qword ptr [rsp + 0x28], 0
    mov qword ptr [rsp + 0x30], 0
    mov qword ptr [rsp + 0x38], 0
    lea rax, [rbp - 192]
    mov qword ptr [rsp + 0x40], rax         # &si
    lea rax, [rbp - 88]
    mov qword ptr [rsp + 0x48], rax         # &pi
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_cpr:
    test eax, eax
    jz .Lwoe_cpr_fail
    test r14d, r14d
    jz .Lwoe_wait
    mov rcx, qword ptr [rbp - 232]          # CloseHandle(hWr)
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch3:
.Lwoe_rd:
    mov dword ptr [rbp - 240], 0
    mov rcx, qword ptr [rbp - 224]          # hRd
    lea rdx, [rbp - 1280]
    mov r8d, 1023
    lea r9, [rbp - 240]
    mov qword ptr [rsp + 0x20], 0
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_rf:
    test eax, eax
    jz .Lwoe_rd_done
    mov eax, dword ptr [rbp - 240]
    test eax, eax
    jz .Lwoe_rd_done
    mov byte ptr [rbp - 1280 + rax], 0
    lea rdi, [rbp - 64]                     # &sb
    lea rsi, [rbp - 1280]
    .byte 0xE8; .long 0
.Lwoe_p_sba:
    jmp .Lwoe_rd
.Lwoe_rd_done:
    mov rcx, qword ptr [rbp - 224]          # CloseHandle(hRd)
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch4:
.Lwoe_wait:
    mov rcx, qword ptr [rbp - 88]           # pi.hProcess
    mov edx, 0xFFFFFFFF                     # INFINITE
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_wso:
    mov dword ptr [rbp - 240], 0
    mov rcx, qword ptr [rbp - 88]
    lea rdx, [rbp - 240]
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_gec:
    mov rcx, qword ptr [rbp - 88]
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch5:
    mov rcx, qword ptr [rbp - 80]           # pi.hThread
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch6:
    mov eax, dword ptr [rbp - 240]
    test r14d, r14d
    jz .Lwoe_done
    mov r15d, eax
    test r15d, r15d
    jnz .Lwoe_out_err
    lea rdi, [rbp - 64]
    .byte 0xE8; .long 0
.Lwoe_p_sbt:
    mov r12, rax
    lea rdi, [rbp - 64]
    .byte 0xE8; .long 0
.Lwoe_p_vf1:
    mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], r12
    mov rax, r13
    jmp .Lwoe_done
.Lwoe_out_err:
    lea rdi, [rbp - 64]
    .byte 0xE8; .long 0
.Lwoe_p_vf2:
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], r15
    mov rax, r13
    jmp .Lwoe_done
.Lwoe_cpr_fail:
    test r14d, r14d
    jz .Lwoe_err
    mov rcx, qword ptr [rbp - 224]; .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch1:
    mov rcx, qword ptr [rbp - 232]; .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch2:
.Lwoe_err:
    mov rax, -1
    test r14d, r14d
    jz .Lwoe_done
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], rax
    mov rax, r13
.Lwoe_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwoe_pfx: .asciz "cmd.exe /c "
.Lwin_os_exec_end:

