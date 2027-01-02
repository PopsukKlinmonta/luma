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
    jg 3f
    mov r13d, 0xFF01                        # pipe/proc/zero-size fallback cap (+1 to detect >0xFF00, #197)
    xor r15d, r15d                          # read on a non-seekable or zero-size descriptor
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
    # Directories on Linux tmpfs/ext4 return LONG_MAX from lseek(SEEK_END);
    # probe with a 1-byte read/pread so directories report EISDIR instead of EFBIG.
    sub rsp, 16
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 1
    .if \is_mac
    35: mov eax, 0x02000003                 # read
        syscall
        jnc 36f
        neg rax
    36:
    .else
    35: xor r10d, r10d                      # offset 0
        mov eax, r15d                       # pread64
        syscall
    .endif
    cmp rax, -4; je 35b
    add rsp, 16
    test rax, rax
    js 7f                                   # preserve read error (e.g. -EISDIR)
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
6:  cmp r15, 0xFF00
    jbe 61f
    mov rax, -27                            # EFBIG (#197)
    jmp 7f
61: mov byte ptr [r14 + r15], 0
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
        mov eax, 0x7ffff000
        cmp rdx, rax
        cmova rdx, rax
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
# long_mode: 1 = prepend \\?\ or \\?\UNC\ for canonical absolute paths >= 248 chars (#730),
#            2 = same unless dword ptr [rsp + 56] == 3 (leave os.chdir out),
#            0 = convert only (no long-path prefixing).
.macro WIN_PATH src, pos, cap, patch, long_mode=1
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
.if \long_mode
    jz 99f
    .if \long_mode == 2
        cmp dword ptr [rsp + 56], 3         # leave os.chdir out (#730)
        je 99f
    .endif
    cmp eax, 249                            # >= 248 UTF-16 code units + NUL (#730)
    jb 99f
    lea rcx, [rsp + \pos]
    # Already has \\?\ or \\.\ device prefix -> leave unchanged
    cmp word ptr [rcx + 0], 92; jne 92f
    cmp word ptr [rcx + 2], 92; jne 92f
    cmp word ptr [rcx + 6], 92; jne 91f
    cmp word ptr [rcx + 4], 63; je 99f      # \\?\
    cmp word ptr [rcx + 4], 46; je 99f      # \\.\
91: # UNC path \\server\... -> \\?\UNC\server\... (+6 wchars, replace leading \\)
    cmp eax, \cap - 6
    ja 99f
    mov edx, eax
911: dec edx
    cmp edx, 2
    jb 912f
    movzx r8d, word ptr [rcx + rdx * 2]
    cmp r8w, 47                             # '/' -> '\'
    jne 913f
    mov r8d, 92
913: mov word ptr [rcx + rdx * 2 + 12], r8w
    jmp 911b
912: mov word ptr [rcx + 0],  92            # '\'
    mov word ptr [rcx + 2],  92             # '\'
    mov word ptr [rcx + 4],  63             # '?'
    mov word ptr [rcx + 6],  92             # '\'
    mov word ptr [rcx + 8],  85             # 'U'
    mov word ptr [rcx + 10], 78             # 'N'
    mov word ptr [rcx + 12], 67             # 'C'
    mov word ptr [rcx + 14], 92             # '\'
    add eax, 6
    jmp 99f
92: # Drive absolute path X:\... or X:/... -> \\?\X:\... (+4 wchars)
    cmp word ptr [rcx + 2], 58              # ':'
    jne 99f
    movzx r8d, word ptr [rcx + 4]
    cmp r8w, 92; je 921f                    # '\'
    cmp r8w, 47; jne 99f                    # '/'
921: cmp eax, \cap - 4
    ja 99f
    mov edx, eax
922: dec edx
    js 924f
    movzx r8d, word ptr [rcx + rdx * 2]
    cmp r8w, 47                             # '/' -> '\'
    jne 923f
    mov r8d, 92
923: mov word ptr [rcx + rdx * 2 + 8], r8w
    jmp 922b
924: mov word ptr [rcx + 0], 92             # '\'
    mov word ptr [rcx + 2], 92              # '\'
    mov word ptr [rcx + 4], 63              # '?'
    mov word ptr [rcx + 6], 92              # '\'
    add eax, 4
99: test eax, eax
.endif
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
    mov dword ptr [rsp + 56], 0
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
1:  mov eax, 223                            # ERROR_FILE_TOO_LARGE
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
    test r9, r9; js 8f                      # negative length -> -EINVAL
    test rcx, rcx; jnz 5f
    xor esi, esi
1:  mov eax, 2; syscall                     # open(path, O_RDONLY)
    cmp rax, -4; je 1b
    test rax, rax; js 9f                    # return -errno (#732)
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
    test rax, rax; js 9f                    # return -errno (#732)
    mov rax, r9; sub rax, rdx
    ret
4:  mov r8, rax                             # preserve -errno across close (#732)
    mov eax, 3; syscall
    mov rax, r8
    ret
5:  mov rsi, rdi
    mov r10, rcx
    X64_LINUX_WRITE_FILE
    ret                                     # rax = len or -errno (#732)
8:  mov rax, -22                            # -EINVAL
9:  ret
.Llin_fs_raw_end:

.Lmac_fs_raw_start:
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    test r13, r13; jns 0f
    mov eax, 22; jmp 8f                     # -EINVAL
0:  test r14, r14; jnz 5f
41: mov eax, 0x2000005; xor esi, esi; xor edx, edx; syscall
    jnc 42f
    cmp eax, 4; je 41b
    jmp 8f
42: mov rbx, rax; xor r14d, r14d
1:  cmp r14, r13; jae 2f
    mov rdi, rbx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14
    mov eax, 0x7ffff000; cmp rdx, rax; cmova rdx, rax
    mov eax, 0x2000003; syscall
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
    jnc 51f
    cmp eax, 4; je 5b
    jmp 8f
51: mov rbx, rax; xor r14d, r14d
6:  cmp r14, r13; jae 7f
    mov rdi, rbx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14
    mov eax, 0x7ffff000; cmp rdx, rax; cmova rdx, rax
    mov eax, 0x2000004; syscall
    jnc 61f
    cmp eax, 4; je 6b
    jmp 71f
61: test rax, rax; jz 70f
    add r14, rax; jmp 6b
7:  mov eax, 0x2000006; mov rdi, rbx; syscall
    jc 8f
    mov rax, r14; jmp 9f
70: mov eax, 5                              # EIO: stalled write
71: mov r12, rax                            # preserve errno across close (#732)
    mov eax, 0x2000006; mov rdi, rbx; syscall
    mov rax, r12
8:  neg rax                                 # return -errno (#732)
9:  pop r14; pop r13; pop r12; pop rbx; ret
.Lmac_fs_raw_end:

.Lwin_fs_raw_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    mov rbx, -1
    and rsp, -16
    test r13, r13; jns 0f
    mov rax, -87; jmp 9f                    # -ERROR_INVALID_PARAMETER
0:  WIN_PATH_SPACE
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
    test eax, eax; jz 8f
    jmp 5f
4:  .byte 0xFF, 0x15; .long 0
.Lwfraw_p_wf:
    test eax, eax; jz 8f
5:  mov eax, dword ptr [rsp + 56]
    test eax, eax; jnz 51f
    test r14, r14; jz 7f                    # EOF; a stalled write fails
    mov rdi, -29; jmp 7f                    # -ERROR_WRITE_FAULT
51: add rdi, rax
    sub r13, rax; jnz 3b
7:  mov rcx, rbx
    mov rbx, -1
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_ch:
    test rdi, rdi; js 71f                   # preserve error captured before CloseHandle (#732)
    test eax, eax; jz 8f                    # CloseHandle failed -> -GetLastError()
71: mov rax, rdi; jmp 9f
8:  .byte 0xFF, 0x15; .long 0
.Lwfraw_p_gle:
    cmp rbx, -1; je 82f                     # no open handle (WIN_PATH / CreateFileW / CloseHandle)
    test r14, r14; jnz 81f                  # write mode: ERROR_BROKEN_PIPE is an error
    cmp eax, 109; je 7b                     # ERROR_BROKEN_PIPE is EOF on read
81: test eax, eax; jnz 811f
    mov eax, 1
811: neg rax
    mov rdi, rax                            # save -GetLastError() before CloseHandle (#732)
    jmp 7b
82: test eax, eax; jnz 821f
    mov eax, 1
821: neg rax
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

# os.env(rdi=name, rsi=out_opt) on Windows: UTF-8 <-> UTF-16 via GetEnvironmentVariableW (#210)
.Lwin_os_ev_start:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push r14
    push r15
    mov r13, rsi                            # out_opt
    and rsp, -16
    WIN_PATH_SPACE                          # 32768 wchars: value buffer at [rsp + 64 + 65536]
    WIN_PATH_SPACE                          # 32768 wchars: name buffer at [rsp + 64]
    sub rsp, 64
    WIN_PATH rdi, 64, 32768, .Lwoev_p_wide, 0
    jz 8f
    # Pass 1: probe existence & required UTF-16 length (incl NUL).
    # Returns 0 if unset, 1 if set to "", or len+1 otherwise.
    lea rcx, [rsp + 64]
    xor edx, edx
    xor r8d, r8d
    .byte 0xFF, 0x15
    .long 0
.Lwoev_p_ge1:
    test eax, eax
    jz 8f
    cmp eax, 32768
    ja 8f
    mov r14d, eax                           # needed wchars incl NUL (>= 1)
    # Pass 2: read UTF-16 value into [rsp + 64 + 65536]
    lea rcx, [rsp + 64]
    lea rdx, [rsp + 64 + 65536]
    mov r8d, 32768
    .byte 0xFF, 0x15
    .long 0
.Lwoev_p_ge2:
    cmp eax, 32768
    jae 8f
    test eax, eax
    jnz 1f
    cmp r14d, 1                             # empty value "" returns 0 in pass 2
    jne 8f
    mov word ptr [rsp + 64 + 65536], 0
1:  lea r14d, [rax + rax * 2 + 1]           # worst-case UTF-8 bytes incl NUL (3*wchars + 1)
    mov edi, r14d
    .byte 0xE8
    .long 0
.Lwoev_p_al:
    mov r15, rax                            # save UTF-8 buf across WideCharToMultiByte
    lea r8, [rsp + 64 + 65536]
    mov qword ptr [rsp + 32], r15
    mov qword ptr [rsp + 40], r14
    WIN_NAME .Lwoev_p_utf8
    jz 8f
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

# os.nowMs() on Windows: GetSystemTimeAsFileTime -> Unix epoch milliseconds
.Lwin_os_nm_start:
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 48
    lea rcx, [rsp + 32]
    .byte 0xFF, 0x15
    .long 0
.Lwonm_p_gtc:
    mov rax, qword ptr [rsp + 32]
    movabs rcx, 116444736000000000
    sub rax, rcx
    xor edx, edx
    mov ecx, 10000
    div rcx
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
# Shared macro for Linux (0), macOS (1), FreeBSD (2) (#381)
.macro X64_FS_PATH_HELPER pfx, os_kind
\pfx\()_fs_path_start:
    .if \os_kind == 2
        push rbx
        mov rbx, rdx                        # FreeBSD syscall zeroes r8
    .else
        mov r8, rdx
    .endif
    cmp ecx, 0; je 0f
    cmp ecx, 1; je 1f
    cmp ecx, 2; je 2f
    .if \os_kind == 0
        mov eax, 80                         # SYS_chdir
    .elseif \os_kind == 1
        mov eax, 0x0200000C                 # macOS chdir
    .else
        mov eax, 12                         # FreeBSD SYS_chdir
    .endif
    jmp 4f
0:  mov esi, 0755
    .if \os_kind == 0
        mov eax, 83                         # SYS_mkdir
    .elseif \os_kind == 1
        mov eax, 0x02000088                 # macOS mkdir
    .else
        mov eax, 136                        # FreeBSD SYS_mkdir
    .endif
    jmp 4f
1:
    .if \os_kind == 0
        mov eax, 84                         # SYS_rmdir
    .elseif \os_kind == 1
        mov eax, 0x02000089                 # macOS rmdir
    .else
        mov eax, 137                        # FreeBSD SYS_rmdir
    .endif
    jmp 4f
2:
    .if \os_kind == 0
        mov eax, 82                         # SYS_rename
    .elseif \os_kind == 1
        mov eax, 0x02000080                 # macOS rename
    .else
        mov eax, 128                        # FreeBSD SYS_rename
    .endif
4:  syscall
    .if \os_kind == 0
        test rax, rax
        js 5f
    .else
        jc 5f
    .endif
    .if \os_kind == 2
        mov qword ptr [rbx], 0
        mov qword ptr [rbx + 8], 0
        mov rax, rbx
        pop rbx
        ret
    5:  mov qword ptr [rbx], 1
        mov qword ptr [rbx + 8], rax
        mov rax, rbx
        pop rbx
        ret
    .else
        mov qword ptr [r8], 0
        mov qword ptr [r8 + 8], 0
        mov rax, r8
        ret
    5:
        .if \os_kind == 0
            neg rax
        .endif
        mov qword ptr [r8], 1
        mov qword ptr [r8 + 8], rax
        mov rax, r8
        ret
    .endif
\pfx\()_fs_path_end:
.endm

X64_FS_PATH_HELPER .Llin, 0
X64_FS_PATH_HELPER .Lmac, 1

.Lwin_fs_path_start:
    push rbp
    mov rbp, rsp
    push r12
    mov r12, rdx
    and rsp, -16
    WIN_PATH_SPACE
    sub rsp, 64
    mov dword ptr [rsp + 56], ecx
    WIN_PATH rdi, 64, 32768, .Lwfpo_p_wide, 2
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
    mov r8d, 1                              # MOVEFILE_REPLACE_EXISTING (#169)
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
# Shared macro for Linux (0), macOS (1), FreeBSD (2) (#381)
.macro X64_FS_STAT_HELPER pfx, os_kind
\pfx\()_fs_stat_start:
    push r12
    push r13
    .if \os_kind == 2
        sub rsp, 232                        # sizeof(struct stat) = 224 + align
    .else
        sub rsp, 152                        # struct stat (144B) + align
    .endif
    mov r12, rsi
    mov r13d, edx
    .if \os_kind == 0
        mov rsi, rsp
        mov eax, 4                          # SYS_stat
        syscall
        test rax, rax
        js 8f
    .elseif \os_kind == 1
        mov rsi, rsp
        mov eax, 0x02000152                 # macOS stat64
        syscall
        jc 8f
    .else
        mov rsi, rdi                        # path
        mov edi, -100                       # AT_FDCWD
        mov rdx, rsp                        # &sb
        xor r10d, r10d                      # flag = 0
        mov eax, 552                        # FreeBSD SYS_fstatat
        syscall
        jc 8f
    .endif
    cmp r13d, 2; je 2f
    .if \os_kind == 0
        mov eax, dword ptr [rsp + 24]       # st_mode
    .elseif \os_kind == 1
        movzx eax, word ptr [rsp + 4]       # st_mode
    .else
        movzx eax, word ptr [rsp + 24]      # st_mode (u16 @ +24)
    .endif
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
2:
    .if \os_kind == 0
        mov rax, qword ptr [rsp + 48]       # st_size
    .elseif \os_kind == 1
        mov rax, qword ptr [rsp + 96]       # st_size
    .else
        mov rax, qword ptr [rsp + 112]      # st_size (i64 @ +112)
    .endif
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
8:  cmp r13d, 2; jne 81f
    .if \os_kind == 0
        neg rax
    .endif
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
81: xor eax, eax
9:
    .if \os_kind == 2
        add rsp, 232
    .else
        add rsp, 152
    .endif
    pop r13
    pop r12
    ret
\pfx\()_fs_stat_end:
.endm

X64_FS_STAT_HELPER .Llin, 0
X64_FS_STAT_HELPER .Lmac, 1

.Lwin_fs_stat_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    mov r12, rsi
    mov r13d, edx
    mov rbx, -1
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
    cmp eax, -1; je 8f
4:  mov eax, dword ptr [rsp + 56]
    shl rax, 32
    or r13, rax
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], r13
5:  mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwfso_p_ch:
    mov rax, r12
    jmp 9f
8:  .byte 0xFF, 0x15; .long 0
.Lwfso_p_gle:
    cmp rbx, -1; je 82f
    test eax, eax; jz 4b                    # 0xFFFFFFFF with GetLastError()==0 is a valid size
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    jmp 5b
82: mov qword ptr [r12], 1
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
# Shared macro for Linux (0), macOS (1), FreeBSD (2) (#381)
.macro X64_FS_LD_HELPER pfx, p, os_kind
\pfx\()_fs_ld_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    .if \os_kind == 0
        sub rsp, 4104                       # 4096B dirent buf + 8B align
    .else
        sub rsp, 4120                       # [rsp..4095]=buf, [rsp+4096]=basep
    .endif
    mov r12, rsi
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    mov qword ptr [r12 + 16], 0
    .if \os_kind == 0
        mov esi, 0x10000                    # O_RDONLY | O_DIRECTORY
        xor edx, edx
        mov eax, 2                          # SYS_open
        syscall
        test rax, rax
        js \p\()fld_done
    .elseif \os_kind == 1
        mov esi, 0x100000                   # macOS O_RDONLY | O_DIRECTORY
        xor edx, edx
        mov eax, 0x02000005                 # macOS open
        syscall
        jc \p\()fld_done
    .else
        mov esi, 0x20000                    # FreeBSD O_RDONLY | O_DIRECTORY
        xor edx, edx
        mov eax, 5                          # FreeBSD SYS_open
        syscall
        jc \p\()fld_done
    .endif
    mov rbx, rax
    .if \os_kind != 0
        mov qword ptr [rsp + 4096], 0
    .endif
\p\()fld_read:
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 4096
    .if \os_kind == 0
        mov eax, 217                        # SYS_getdents64
        syscall
    .elseif \os_kind == 1
        lea r10, [rsp + 4096]
        mov eax, 0x02000158                 # macOS getdirentries64
        syscall
        jc \p\()fld_close
    .else
        lea r10, [rsp + 4096]
        mov eax, 554                        # FreeBSD SYS_getdirentries
        syscall
        jc \p\()fld_close
    .endif
    test rax, rax
    jle \p\()fld_close
    mov r13, rax
    xor r14d, r14d
\p\()fld_ent:
    cmp r14, r13
    jae \p\()fld_read
    movzx eax, word ptr [rsp + r14 + 16]    # d_reclen
    test eax, eax
    jz \p\()fld_read
    .if \os_kind == 0
        lea r15, [rsp + r14 + 19]           # d_name
    .elseif \os_kind == 1
        lea r15, [rsp + r14 + 21]           # d_name (macOS 64-bit dirent)
    .else
        lea r15, [rsp + r14 + 24]           # d_name (FreeBSD ino64 dirent @ +24)
    .endif
    add r14, rax
    cmp byte ptr [r15], '.'
    jne \p\()fld_add
    cmp byte ptr [r15 + 1], 0
    je \p\()fld_ent
    cmp byte ptr [r15 + 1], '.'
    jne \p\()fld_add
    cmp byte ptr [r15 + 2], 0
    je \p\()fld_ent
\p\()fld_add:
    xor ecx, ecx
1:  cmp byte ptr [r15 + rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
\p\()fld_p_sa:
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
\p\()fld_p_vp:
    jmp \p\()fld_ent
\p\()fld_close:
    mov rdi, rbx
    .if \os_kind == 0
        mov eax, 3                          # SYS_close
    .elseif \os_kind == 1
        mov eax, 0x02000006                 # macOS close
    .else
        mov eax, 6                          # FreeBSD SYS_close
    .endif
    syscall
\p\()fld_done:
    mov rax, r12
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
\pfx\()_fs_ld_end:
.endm

X64_FS_LD_HELPER .Llin, .Ll, 0
X64_FS_LD_HELPER .Lmac, .Lm, 1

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
    cmp byte ptr [rdi], 0                   # empty path -> empty list (#624)
    je .Lwfld_done
    WIN_PATH rdi, 656, 32766, .Lwfld_p_wide
    jz .Lwfld_done
    mov eax, eax
    lea rcx, [rsp + 656]
    cmp word ptr [rcx + rax * 2 - 4], 92    # avoid duplicate '\' when path ends with '\' or '/' (#624)
    je 1f
    cmp word ptr [rcx + rax * 2 - 4], 47
    je 1f
    mov word ptr [rcx + rax * 2 - 2], 92
    mov dword ptr [rcx + rax * 2], '*'
    jmp 2f
1:  mov dword ptr [rcx + rax * 2 - 2], '*'
2:  lea rdx, [rsp + 64]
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
    sub rsp, 40
    mov rax, rdi
    xor edx, edx
    mov ecx, 1000
    div rcx
    imul edx, edx, 1000
    mov qword ptr [rsp + 16], rax           # rem_sec
    mov qword ptr [rsp + 24], rdx           # rem_usec
    # macOS select() rejects tv_sec > 100000000; sleep in 100M-second chunks (#650)
11: mov rax, qword ptr [rsp + 16]
    mov rdx, qword ptr [rsp + 24]
    mov r9d, 100000000
    cmp rax, r9
    jb 12f
    sub rax, r9
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp], r9
    mov qword ptr [rsp + 8], 0
    jmp 13f
12: mov qword ptr [rsp], rax
    mov dword ptr [rsp + 8], edx
    mov dword ptr [rsp + 12], 0
    mov qword ptr [rsp + 16], 0
    mov qword ptr [rsp + 24], 0
13: xor edi, edi
    xor esi, esi
    xor edx, edx
    xor r10d, r10d
    mov r8, rsp
    mov eax, 0x0200005D                     # macOS select
    syscall
    mov rax, qword ptr [rsp + 16]
    or rax, qword ptr [rsp + 24]
    jnz 11b
    add rsp, 40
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
    push rbx
    mov rbx, rdi                            # 64-bit remaining ms (#625)
    and rsp, -16
    sub rsp, 32
11: mov ecx, 0x7FFFFFFF
    cmp rbx, rcx
    cmovbe rcx, rbx
    sub rbx, rcx
    .byte 0xFF, 0x15; .long 0
.Lwom_p_slp:
    test rbx, rbx
    jnz 11b
    lea rsp, [rbp - 8]
    pop rbx
    pop rbp
19: ret
.Lwin_os_misc_end:

# HELPER_OS_EXEC(rdi=cmd, rsi=out_res, edx=op: 0=exec, 1=execOutput) -> rax
# Shared macro for Linux (0), macOS (1), FreeBSD (2) (#381)
.macro X64_OS_EXEC_HELPER pfx, p, os_kind
\pfx\()_os_exec_start:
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
    jz \p\()oe_fork
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 80], 0
    mov qword ptr [rbp - 72], 0
    mov qword ptr [rbp - 64], 0             # saw_nul = 0 (#651)
    .if \os_kind == 0
        lea rdi, [rbp - 48]
        mov eax, 22                         # SYS_pipe
        syscall
        test rax, rax
        js \p\()oe_err
    .elseif \os_kind == 1
        mov eax, 0x0200002A                 # macOS pipe() -> eax=rd, edx=wr
        syscall
        jc \p\()oe_err
        mov dword ptr [rbp - 48], eax
        mov dword ptr [rbp - 44], edx
    .else
        lea rdi, [rbp - 48]
        xor esi, esi
        mov eax, 542                        # FreeBSD SYS_pipe2
        syscall
        jc \p\()oe_err
    .endif
\p\()oe_fork:
    .if \os_kind == 0
        mov eax, 57                         # SYS_fork
        syscall
        test rax, rax
        js \p\()oe_fork_fail
        jnz \p\()oe_parent
    .elseif \os_kind == 1
        mov eax, 0x02000002                 # macOS fork() -> child has edx!=0
        syscall
        jc \p\()oe_fork_fail
        test edx, edx
        jz \p\()oe_parent
    .else
        mov eax, 2                          # FreeBSD SYS_fork -> child has edx!=0
        syscall
        jc \p\()oe_fork_fail
        test edx, edx
        jz \p\()oe_parent
    .endif
    # Child: redirect stdout if op==1, then execve("/bin/sh", ["/bin/sh", "-c", cmd, NULL], envp)
    test r14d, r14d
    jz 1f
    .if \os_kind == 0
        mov edi, dword ptr [rbp - 48]; mov eax, 3; syscall
        mov edi, dword ptr [rbp - 44]; mov esi, 1; mov eax, 33; syscall
        mov edi, dword ptr [rbp - 44]; mov eax, 3; syscall
    .elseif \os_kind == 1
        mov edi, dword ptr [rbp - 48]; mov eax, 0x02000006; syscall
        mov edi, dword ptr [rbp - 44]; mov esi, 1; mov eax, 0x0200005A; syscall
        mov edi, dword ptr [rbp - 44]; mov eax, 0x02000006; syscall
    .else
        mov edi, dword ptr [rbp - 48]; mov eax, 6; syscall
        mov edi, dword ptr [rbp - 44]; mov esi, 1; mov eax, 90; syscall
        mov edi, dword ptr [rbp - 44]; mov eax, 6; syscall
    .endif
1:  lea rdi, [rip + \p\()oe_sh]
    lea rax, [rip + \p\()oe_c]
    mov qword ptr [rbp - 120], rdi
    mov qword ptr [rbp - 112], rax
    mov qword ptr [rbp - 104], r12
    mov qword ptr [rbp - 96], 0
    lea rsi, [rbp - 120]
\p\()oe_bss:
    lea rax, [rip + 0]                      # patched to bss
    mov rdx, qword ptr [rax + 16]           # saved envp
    .if \os_kind == 0
        mov eax, 59                         # SYS_execve
        syscall
        mov edi, 127
        mov eax, 231                        # SYS_exit_group
        syscall
    .elseif \os_kind == 1
        mov eax, 0x0200003B                 # macOS execve
        syscall
        mov edi, 127
        mov eax, 0x02000001                 # macOS _exit
        syscall
    .else
        mov eax, 59                         # FreeBSD SYS_execve
        syscall
        mov edi, 127
        mov eax, 1                          # FreeBSD SYS_exit
        syscall
    .endif
\p\()oe_parent:
    mov rbx, rax                            # child pid
    test r14d, r14d
    jz \p\()oe_wait
    mov edi, dword ptr [rbp - 44]           # close wr_fd
    .if \os_kind == 0
        mov eax, 3
    .elseif \os_kind == 1
        mov eax, 0x02000006
    .else
        mov eax, 6
    .endif
    syscall
\p\()oe_rd:
    mov edi, dword ptr [rbp - 48]           # rd_fd
    mov rsi, rsp
    mov edx, 4096
    .if \os_kind == 0
        xor eax, eax                        # SYS_read
        syscall
        cmp rax, -4                         # EINTR
        je \p\()oe_rd
    .elseif \os_kind == 1
        mov eax, 0x02000003                 # macOS read
        syscall
        jnc 10f
        cmp eax, 4                          # EINTR
        je \p\()oe_rd
        jmp \p\()oe_rd_done
    10:
    .else
        mov eax, 3                          # FreeBSD SYS_read
        syscall
        jnc 10f
        cmp eax, 4                          # EINTR
        je \p\()oe_rd
        jmp \p\()oe_rd_done
    10:
    .endif
    test rax, rax
    jle \p\()oe_rd_done
    mov r12, rax                            # nread (#651)
    mov r15, qword ptr [rbp - 80]           # old sb.len
    mov byte ptr [rsp + rax], 0
    lea rdi, [rbp - 88]                     # &sb
    mov rsi, rsp
    .byte 0xE8; .long 0
\p\()oe_p_sba:
    mov rax, qword ptr [rbp - 80]           # new sb.len
    sub rax, r15                            # appended bytes
    cmp rax, r12                            # appended == nread?
    je \p\()oe_rd
    mov qword ptr [rbp - 64], 1             # saw_nul = 1 (#651)
    jmp \p\()oe_rd
\p\()oe_rd_done:
    mov edi, dword ptr [rbp - 48]           # close rd_fd
    .if \os_kind == 0
        mov eax, 3
    .elseif \os_kind == 1
        mov eax, 0x02000006
    .else
        mov eax, 6
    .endif
    syscall
\p\()oe_wait:
    mov rdi, rbx
    lea rsi, [rbp - 56]
    xor edx, edx
    xor r10d, r10d
    .if \os_kind == 0
        mov eax, 61                         # SYS_wait4
        syscall
        cmp rax, -4                         # EINTR
        je \p\()oe_wait
    .elseif \os_kind == 1
        mov eax, 0x02000007                 # macOS wait4
        syscall
        jnc 11f
        cmp eax, 4                          # EINTR
        je \p\()oe_wait
    11:
    .else
        mov eax, 7                          # FreeBSD SYS_wait4
        syscall
        jnc 11f
        cmp eax, 4                          # EINTR
        je \p\()oe_wait
    11:
    .endif
    mov eax, dword ptr [rbp - 56]
    mov ecx, eax
    and ecx, 0x7F
    jnz 2f
    shr eax, 8
    and eax, 0xFF
    jmp 3f
2:  lea eax, [rcx + 128]
3:  test r14d, r14d
    jz \p\()oe_done
    mov r15, rax                            # exit code
    test r15, r15
    jnz \p\()oe_out_err
    cmp qword ptr [rbp - 64], 0             # embedded NUL -> err(22) EINVAL (#651)
    je 4f
    mov r15d, 22
    jmp \p\()oe_out_err
4:  lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
\p\()oe_p_sbt:
    mov r12, rax
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
\p\()oe_p_vf1:
    mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], r12
    mov rax, r13
    jmp \p\()oe_done
\p\()oe_out_err:
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
\p\()oe_p_vf2:
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], r15
    mov rax, r13
    jmp \p\()oe_done
\p\()oe_fork_fail:
    test r14d, r14d
    jz \p\()oe_err
    .if \os_kind == 0
        mov edi, dword ptr [rbp - 48]; mov eax, 3; syscall
        mov edi, dword ptr [rbp - 44]; mov eax, 3; syscall
    .elseif \os_kind == 1
        mov edi, dword ptr [rbp - 48]; mov eax, 0x02000006; syscall
        mov edi, dword ptr [rbp - 44]; mov eax, 0x02000006; syscall
    .else
        mov edi, dword ptr [rbp - 48]; mov eax, 6; syscall
        mov edi, dword ptr [rbp - 44]; mov eax, 6; syscall
    .endif
\p\()oe_err:
    mov rax, -1
    test r14d, r14d
    jz \p\()oe_done
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], rax
    mov rax, r13
\p\()oe_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
\p\()oe_sh: .asciz "/bin/sh"
\p\()oe_c:  .asciz "-c"
\pfx\()_os_exec_end:
.endm

X64_OS_EXEC_HELPER .Llin, .Ll, 0
X64_OS_EXEC_HELPER .Lmac, .Lm, 1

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

# Windows os.exec / os.execOutput via UTF-16 CreateProcessW (#560)
.Lwin_os_exec_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 1280                           # < 4KB; locals live in [rbp-1280..rbp-41]
    and rsp, -16                            # rsp%16==0, strictly below [rbp-1280]
    WIN_PATH_SPACE                          # 65536B (32768 wchars) writable cmdline at [rsp + 96]
    sub rsp, 96                             # [rsp+0x00..0x1f]=shadow, [rsp+0x20..0x4f]=args 5..10
    # [rbp-64..41]=sb(24B), [rbp-88..65]=pi(24B), [rbp-192..89]=si(104B, STARTUPINFOW), [rbp-216..193]=sa(24B)
    # [rbp-224]=hRd, [rbp-232]=hWr, [rbp-240]=exitCode/nRead, [rbp-1280..256]=chunk(1024B)
    mov r12, rdi                            # cmd (UTF-8)
    mov r13, rsi                            # out_res
    mov r14d, edx                           # op
    xor ebx, ebx                            # saw_nul = 0 (#651)
    # Build UTF-16 L"cmd.exe /c " + UTF-16(cmd) at [rsp + 96] (max 32768 wchars incl NUL)
    lea rdi, [rsp + 96]
    lea rsi, [rip + .Lwoe_pfx]
    mov ecx, 11
    rep movsw
    WIN_PATH r12, 118, 32757, .Lwoe_p_wide, 0
    jz .Lwoe_err
    # Zero si (104B), pi (24B), sb (24B)
    lea rdi, [rbp - 192]
    xor eax, eax
    mov ecx, 19                             # 152 bytes = 19 qwords
    rep stosq
    mov dword ptr [rbp - 192], 104          # si.cb = sizeof(STARTUPINFOW) = 104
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
    lea rdx, [rsp + 96]                     # lpCommandLine (writable UTF-16LE)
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
    mov r12d, eax                           # nread (#651)
    mov r15, qword ptr [rbp - 56]           # old sb.len
    mov byte ptr [rbp - 1280 + rax], 0
    lea rdi, [rbp - 64]                     # &sb
    lea rsi, [rbp - 1280]
    .byte 0xE8; .long 0
.Lwoe_p_sba:
    mov rax, qword ptr [rbp - 56]           # new sb.len
    sub rax, r15                            # appended bytes
    cmp rax, r12                            # appended == nread?
    je .Lwoe_rd
    mov ebx, 1                              # saw_nul = 1 (#651)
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
    test ebx, ebx                           # embedded NUL -> err(22) EINVAL (#651)
    jz 4f
    mov r15d, 22
    jmp .Lwoe_out_err
4:  lea rdi, [rbp - 64]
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
.Lwoe_pfx: .short 99, 109, 100, 46, 101, 120, 101, 32, 47, 99, 32  # L"cmd.exe /c "
.Lwin_os_exec_end:

