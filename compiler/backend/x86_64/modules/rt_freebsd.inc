# compiler/backend/x86_64/modules/rt_freebsd.inc — FreeBSD x86_64 (amd64) Zero-Libc Runtime Helpers
# Uses FreeBSD 12+ (ino64) direct syscalls (CF=1 -> rax=positive errno):
#   exit=1, fork=2, read=3, write=4, open=5, close=6, wait4=7, unlink=10,
#   chdir=12, getpid=20, recvfrom=29, accept=30, getpeername=31, access=33,
#   kill=37, execve=59, munmap=73, dup2=90, fcntl=92, socket=97, connect=98,
#   bind=104, setsockopt=105, listen=106, rename=128, sendto=133, shutdown=134,
#   mkdir=136, rmdir=137, poll=209, clock_gettime=232, nanosleep=240,
#   __getcwd=326, kqueue=362, thr_exit=431, _umtx_op=454, thr_new=455,
#   mmap=477, lseek=478, pipe2=542, fstatat=552, getdirentries=554, kevent=560

# FreeBSD amd64 _start passes rdi = ap (&argc); argv = rdi+8; envp = argv+argc*8+8
.Lrt_os_save_fbsd_start:
.Losf_bss:
    lea rax, [rip + 0]
    mov rcx, qword ptr [rdi]
    mov qword ptr [rax], rcx
    lea rdx, [rdi + 8]
    mov qword ptr [rax + 8], rdx
    lea rdx, [rdx + rcx * 8 + 8]
    mov qword ptr [rax + 16], rdx
.Lrt_os_save_fbsd_end:

# fs.readFile(rdi=path, rsi=out_res, rdx=scratch or NULL) -> rax=out_res
.Lfbsd_fs_rf_start:
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rsi                            # out_res
    mov r14, rdx                            # optional scratch Vec
    xor esi, esi                            # O_RDONLY
    xor edx, edx
10: mov eax, 5                              # FreeBSD SYS_open
    syscall
    jnc 1f
    neg rax
1:  cmp rax, -4; je 10b                     # EINTR
    test rax, rax
    js 8f
    mov rbx, rax                            # fd
    mov rdi, rbx
    xor esi, esi
    mov edx, 2                              # SEEK_END
    mov eax, 478                            # FreeBSD SYS_lseek
    syscall
    jnc 2f
    mov rax, -1
2:  test rax, rax
    jns 3f
    mov r13d, 4096                          # pipe/non-seekable fallback cap
    jmp 4f
3:  mov r13, rax                            # file size
    mov rdi, rbx
    xor esi, esi
    xor edx, edx                            # SEEK_SET
    mov eax, 478                            # FreeBSD SYS_lseek
    syscall
    jnc 12f
    neg rax
    jmp 7f
12: cmp r13, 0xFF00
    jbe 4f
    mov rax, -27                            # EFBIG
    jmp 7f
4:  X64_FILE_BUFFER .Lfbsd_fs_rf_pa, .Lfbsd_fs_rf_grow
    xor r15d, r15d
5:  cmp r15, r13
    jae 6f
    mov rdi, rbx
    lea rsi, [r14 + r15]
    mov rdx, r13
    sub rdx, r15
    mov eax, 3                              # FreeBSD SYS_read
    syscall
    jnc 51f
    neg rax
51: cmp rax, -4; je 5b
    test rax, rax
    js 7f
    jz 6f
    add r15, rax
    jmp 5b
6:  mov byte ptr [r14 + r15], 0
    xor eax, eax
7:  mov r15, rax
    mov rdi, rbx
    mov eax, 6                              # FreeBSD SYS_close
    syscall
    jnc 71f
    neg rax
71: test r15, r15
    cmovs rax, r15
    test rax, rax
    js 8f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], r14
    jmp 9f
8:  neg rax
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
.Lfbsd_fs_rf_end:

# fs.writeFile(rdi=path, rsi=data, rdx=out_res, rcx=len) -> rax=out_res
.Lfbsd_fs_wf_start:
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdx
    mov r13, rdi
    mov r14, rsi
    mov r15, rcx
    mov rdi, r13
    mov esi, 0x601                          # O_WRONLY | O_CREAT | O_TRUNC
    mov edx, 0644
10: mov eax, 5                              # FreeBSD SYS_open
    syscall
    jnc 1f
    cmp eax, 4; je 10b
    neg rax
1:  test rax, rax
    js 8f
    mov rbx, rax
    xor r8d, r8d
2:  cmp r8, r15
    jae 4f
    push r8
    mov rdi, rbx
    lea rsi, [r14 + r8]
    mov rdx, r15
    sub rdx, r8
    mov eax, 4                              # FreeBSD SYS_write
    syscall
    jnc 3f
    neg rax
3:  pop r8
    cmp rax, -4; je 2b
    test rax, rax
    js 7f
    jz 6f
    add r8, rax
    jmp 2b
4:  mov rdi, rbx
    mov eax, 6                              # FreeBSD SYS_close
    syscall
    jc 81f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], r15
    jmp 9f
6:  mov rax, -5                             # EIO
7:  push rax
    mov rdi, rbx
    mov eax, 6
    syscall
    pop rax
8:  neg rax
81: mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
.Lfbsd_fs_wf_end:

# fs.exists(rdi=path) -> rax=0/1
.Lfbsd_fs_ex_start:
    xor esi, esi                            # F_OK
    mov eax, 33                             # FreeBSD SYS_access
    syscall
    jc 1f
    test rax, rax
    jnz 1f
    mov eax, 1
    ret
1:  xor eax, eax
    ret
.Lfbsd_fs_ex_end:

# fs.remove(rdi=path, rsi=out_res) -> rax=out_res
.Lfbsd_fs_rm_start:
    push r12
    mov r12, rsi
    mov eax, 10                             # FreeBSD SYS_unlink
    syscall
    jc 2f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 3f
2:  mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
3:  mov rax, r12
    pop r12
    ret
.Lfbsd_fs_rm_end:

# os.nowMs() -> rax=ms
.Lfbsd_os_nm_start:
    sub rsp, 24
    xor edi, edi                            # CLOCK_REALTIME = 0
    mov rsi, rsp
    mov eax, 232                            # FreeBSD SYS_clock_gettime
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
.Lfbsd_os_nm_end:

# os.exit(rdi=code)
.Lfbsd_os_ex_start:
    mov eax, 1                              # FreeBSD SYS_exit
    syscall
.Lfbsd_os_ex_end:

# __rt_vec_grow(rdi=&vec, rsi=min_cap, rdx=elem_size) on FreeBSD x86_64
.Lfbsd_vec_grow_start:
    cmp qword ptr [rdi + 16], rsi
    jae 9f
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov r13, rdx
    mov rax, qword ptr [r12 + 16]
    shl rax, 1
    jc 8f
    cmp rax, rsi
    cmovb rax, rsi
    test rax, rax
    jnz 1f
    mov eax, 1
1:  test rax, rax
    js 8f
    imul rax, r13
    jo 8f
    add rax, 4111
    jo 8f
    and rax, -4096
    mov r14, rax
    cmp r14, 262144
    ja .Lfvg_alloc
.Lfvg_vcache:
    lea r8, [rip + 0]
.Lfvg_lock:
    lock bts dword ptr [r8], 0
    jnc .Lfvg_have
    pause
    jmp .Lfvg_lock
.Lfvg_have:
    xor ebx, ebx
    mov r9, -1
    lea rcx, [r8 + 16]
    mov edx, 4
.Lfvg_scan:
    mov rax, qword ptr [rcx]
    test rax, rax
    jz .Lfvg_snext
    mov rsi, qword ptr [rcx + 8]
    cmp rsi, r14
    jb .Lfvg_snext
    cmp rsi, r9
    jae .Lfvg_snext
    mov rbx, rcx
    mov r9, rsi
.Lfvg_snext:
    add rcx, 16
    dec edx
    jnz .Lfvg_scan
    test rbx, rbx
    jz .Lfvg_miss
    mov rax, qword ptr [rbx]
    mov qword ptr [rbx], 0
    mov qword ptr [rbx + 8], 0
    sub qword ptr [r8 + 8], r9
    mov dword ptr [r8], 0
    mov r14, r9
    cmp qword ptr [r12], 0
    jne .Lfvg_have_mem
    mov rcx, qword ptr [r12 + 8]
    test rcx, rcx
    jz .Lfvg_have_mem
    push rax
    lea rdi, [rax + 16]
    imul rcx, r13
    xor eax, eax
    rep stosb
    pop rax
    jmp .Lfvg_have_mem
.Lfvg_miss:
    mov dword ptr [r8], 0
.Lfvg_alloc:
    xor edi, edi
    mov rsi, r14
    mov edx, 3                              # PROT_READ | PROT_WRITE
    mov r10d, 0x1002                        # MAP_PRIVATE | MAP_ANON
    mov r8, -1
    xor r9d, r9d
    mov eax, 477                            # FreeBSD SYS_mmap
    syscall
    jc 8f
    test rax, rax
    jle 8f
.Lfvg_have_mem:
    mov qword ptr [rax], r14
    mov qword ptr [rax + 8], 0
    lea r15, [rax + 16]
    mov rsi, qword ptr [r12]
    test rsi, rsi
    jz 2f
    mov rcx, qword ptr [r12 + 8]
    imul rcx, r13
    mov rdi, r15
    rep movsb
    mov rdi, qword ptr [r12]
    sub rdi, 16
    mov rsi, qword ptr [rdi]
    mov eax, 73                             # FreeBSD SYS_munmap
    syscall
2:  lea rax, [r14 - 16]
    xor edx, edx
    div r13
    mov qword ptr [r12], r15
    mov qword ptr [r12 + 16], rax
    pop r15; pop r14; pop r13; pop r12; pop rbx
9:  ret
8:  ud2
.Lfbsd_vec_grow_end:

# __rt_vec_free(rdi=&vec) on FreeBSD x86_64 — preserves rax!
.Lfbsd_vec_free_start:
    mov rsi, qword ptr [rdi]
    test rsi, rsi
    jz 1f
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    push rax
    lea rdi, [rsi - 16]
    mov rsi, qword ptr [rdi]
    cmp rsi, 262144
    ja .Lfvf_unmap
.Lfvf_vcache:
    lea r8, [rip + 0]
.Lfvf_lock:
    lock bts dword ptr [r8], 0
    jnc .Lfvf_have
    pause
    jmp .Lfvf_lock
.Lfvf_have:
    mov rdx, qword ptr [r8 + 8]
    add rdx, rsi
    cmp rdx, 524288
    ja .Lfvf_unlock_unmap
    lea rcx, [r8 + 16]
    lea r9, [r8 + 80]
.Lfvf_scan:
    cmp qword ptr [rcx], 0
    je .Lfvf_store
    add rcx, 16
    cmp rcx, r9
    jb .Lfvf_scan
.Lfvf_unlock_unmap:
    mov dword ptr [r8], 0
.Lfvf_unmap:
    mov eax, 73                             # FreeBSD SYS_munmap
    syscall
    pop rax
1:  ret
.Lfvf_store:
    mov qword ptr [rcx], rdi
    mov qword ptr [rcx + 8], rsi
    mov qword ptr [r8 + 8], rdx
    mov dword ptr [r8], 0
    pop rax
    ret
.Lfbsd_vec_free_end:

# HELPER_FS_RAW_IO(rdi=path, rsi=buf, rdx=len, rcx=0(read)|mode(write)) -> rax=bytes|-1
.Lfbsd_fs_raw_start:
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    test r14, r14; jnz 5f
    mov eax, 5; xor esi, esi; xor edx, edx; syscall
    jc 8f
    mov rbx, rax; xor r14d, r14d
1:  cmp r14, r13; jae 2f
    mov eax, 3; mov rdi, rbx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14; syscall
    jnc 11f
    cmp eax, 4; je 1b
    jmp 71f
11: test rax, rax; jz 2f
    add r14, rax; jmp 1b
2:  mov eax, 6; mov rdi, rbx; syscall
    jc 8f
    mov rax, r14; jmp 9f
5:  mov eax, 5; mov esi, 0x601; mov rdx, r14; syscall
    jc 8f
    mov rbx, rax; xor r14d, r14d
6:  cmp r14, r13; jae 7f
    mov eax, 4; mov rdi, rbx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14; syscall
    jnc 61f
    cmp eax, 4; je 6b
    jmp 71f
61: test rax, rax; jz 71f
    add r14, rax; jmp 6b
7:  mov eax, 6; mov rdi, rbx; syscall
    jc 8f
    mov rax, r14; jmp 9f
71: mov eax, 6; mov rdi, rbx; syscall
8:  mov rax, -1
9:  pop r14; pop r13; pop r12; pop rbx; ret
.Lfbsd_fs_raw_end:

# HELPER_FS_PATH_OP(rdi=path, rsi=arg2, rdx=out_res, ecx=op: 0=mkdir,1=rmdir,2=rename,3=chdir)
.Lfbsd_fs_path_start:
    push rbx
    mov rbx, rdx
    cmp ecx, 0; je 0f
    cmp ecx, 1; je 1f
    cmp ecx, 2; je 2f
    mov eax, 12                             # FreeBSD SYS_chdir
    jmp 4f
0:  mov esi, 0755
    mov eax, 136                            # FreeBSD SYS_mkdir
    jmp 4f
1:  mov eax, 137                            # FreeBSD SYS_rmdir
    jmp 4f
2:  mov eax, 128                            # FreeBSD SYS_rename
4:  syscall
    jc 5f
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
.Lfbsd_fs_path_end:

# HELPER_FS_STAT_OP(rdi=path, rsi=out_res, edx=op: 0=isDir, 1=isFile, 2=fileSize)
.Lfbsd_fs_stat_start:
    push r12; push r13
    sub rsp, 232                            # sizeof(struct stat) = 224 + align
    mov r12, rsi
    mov r13d, edx
    mov rsi, rdi                            # path
    mov edi, -100                           # AT_FDCWD
    mov rdx, rsp                            # &sb
    xor r10d, r10d                          # flag = 0
    mov eax, 552                            # FreeBSD SYS_fstatat
    syscall
    jc 8f
    cmp r13d, 2; je 2f
    movzx eax, word ptr [rsp + 24]          # st_mode (u16 @ +24)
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
2:  mov rax, qword ptr [rsp + 112]          # st_size (i64 @ +112)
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
9:  add rsp, 232
    pop r13; pop r12
    ret
.Lfbsd_fs_stat_end:

# HELPER_FS_LIST_DIR(rdi=path, rsi=&out_vec) -> rax=&out_vec
.Lfbsd_fs_ld_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 4120                           # [rsp..4095]=buf, [rsp+4096]=basep
    mov r12, rsi
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    mov qword ptr [r12 + 16], 0
    mov esi, 0x20000                        # FreeBSD O_RDONLY | O_DIRECTORY
    xor edx, edx
    mov eax, 5                              # FreeBSD SYS_open
    syscall
    jc .Lffld_done
    mov rbx, rax
    mov qword ptr [rsp + 4096], 0
.Lffld_read:
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 4096
    lea r10, [rsp + 4096]
    mov eax, 554                            # FreeBSD SYS_getdirentries
    syscall
    jc .Lffld_close
    test rax, rax
    jle .Lffld_close
    mov r13, rax
    xor r14d, r14d
.Lffld_ent:
    cmp r14, r13
    jae .Lffld_read
    movzx eax, word ptr [rsp + r14 + 16]    # d_reclen
    test eax, eax
    jz .Lffld_read
    lea r15, [rsp + r14 + 24]               # d_name (FreeBSD ino64 dirent @ +24)
    add r14, rax
    cmp byte ptr [r15], '.'
    jne .Lffld_add
    cmp byte ptr [r15 + 1], 0
    je .Lffld_ent
    cmp byte ptr [r15 + 1], '.'
    jne .Lffld_add
    cmp byte ptr [r15 + 2], 0
    je .Lffld_ent
.Lffld_add:
    xor ecx, ecx
1:  cmp byte ptr [r15 + rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Lffld_p_sa:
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
.Lffld_p_vp:
    jmp .Lffld_ent
.Lffld_close:
    mov rdi, rbx
    mov eax, 6                              # FreeBSD SYS_close
    syscall
.Lffld_done:
    mov rax, r12
    lea rsp, [rbp - 40]
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret
.Lfbsd_fs_ld_end:

# HELPER_OS_MISC(rdi=arg, esi=op: 0=pid, 1=sleepMs, 2=cwd)
.Lfbsd_os_misc_start:
    cmp esi, 0; je 0f
    cmp esi, 1; je 1f
    # op == 2: cwd() via SYS___getcwd(buf, 1024)
    push rbp; mov rbp, rsp
    sub rsp, 1040
    mov rdi, rsp
    mov esi, 1024
    mov eax, 326                            # FreeBSD SYS___getcwd
    syscall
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
.Lfom_p_sa:
    pop rcx
    mov rdi, rax
    mov rsi, rsp
    push rax
    rep movsb
    mov byte ptr [rdi], 0
    pop rax
    leave
    ret
0:  mov eax, 20                             # FreeBSD SYS_getpid
    syscall
    ret
1:  test rdi, rdi
    jle 19f
    sub rsp, 40                             # [rsp]=req, [rsp+16]=rem
    mov rax, rdi
    xor edx, edx
    mov ecx, 1000
    div rcx
    imul rdx, rdx, 1000000
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
11: mov rdi, rsp
    lea rsi, [rsp + 16]
    mov eax, 240                            # FreeBSD SYS_nanosleep
    syscall
    jnc 12f
    cmp eax, 4                              # EINTR -> resume with rem
    jne 12f
    mov rax, qword ptr [rsp + 16]
    mov rdx, qword ptr [rsp + 24]
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    jmp 11b
12: add rsp, 40
19: ret
.Lfbsd_os_misc_end:

# HELPER_OS_EXEC(rdi=cmd, rsi=out_res, edx=capture_flag)
.Lfbsd_os_exec_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 4216
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    test r14d, r14d
    jz .Lfoe_fork
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 80], 0
    mov qword ptr [rbp - 72], 0
    lea rdi, [rbp - 48]
    xor esi, esi
    mov eax, 542                            # FreeBSD SYS_pipe2
    syscall
    jc .Lfoe_err
.Lfoe_fork:
    mov eax, 2                              # FreeBSD SYS_fork -> child has edx!=0
    syscall
    jc .Lfoe_fork_fail
    test edx, edx
    jz .Lfoe_parent
    test r14d, r14d
    jz 1f
    mov edi, dword ptr [rbp - 48]; mov eax, 6; syscall
    mov edi, dword ptr [rbp - 44]; mov esi, 1; mov eax, 90; syscall # dup2
    mov edi, dword ptr [rbp - 44]; mov eax, 6; syscall
1:  lea rdi, [rip + .Lfoe_sh]
    lea rax, [rip + .Lfoe_c]
    mov qword ptr [rbp - 120], rdi
    mov qword ptr [rbp - 112], rax
    mov qword ptr [rbp - 104], r12
    mov qword ptr [rbp - 96], 0
    lea rsi, [rbp - 120]
.Lfoe_bss:
    lea rax, [rip + 0]
    mov rdx, qword ptr [rax + 16]
    mov eax, 59                             # FreeBSD SYS_execve
    syscall
    mov edi, 127
    mov eax, 1                              # FreeBSD SYS_exit
    syscall
.Lfoe_parent:
    mov rbx, rax
    test r14d, r14d
    jz .Lfoe_wait
    mov edi, dword ptr [rbp - 44]; mov eax, 6; syscall
.Lfoe_rd:
    mov edi, dword ptr [rbp - 48]
    mov rsi, rsp
    mov edx, 4096
    mov eax, 3                              # FreeBSD SYS_read
    syscall
    jnc 11f
    cmp eax, 4; je .Lfoe_rd
    jmp .Lfoe_rd_done
11: test rax, rax
    jle .Lfoe_rd_done
    mov byte ptr [rsp + rax], 0
    lea rdi, [rbp - 88]
    mov rsi, rsp
    .byte 0xE8; .long 0
.Lfoe_p_sba:
    jmp .Lfoe_rd
.Lfoe_rd_done:
    mov edi, dword ptr [rbp - 48]; mov eax, 6; syscall
.Lfoe_wait:
    mov rdi, rbx
    lea rsi, [rbp - 56]
    xor edx, edx
    xor r10d, r10d
    mov eax, 7                              # FreeBSD SYS_wait4
    syscall
    jnc 12f
    cmp eax, 4; je .Lfoe_wait
12: mov eax, dword ptr [rbp - 56]
    mov ecx, eax
    and ecx, 0x7F
    jnz 2f
    shr eax, 8
    and eax, 0xFF
    jmp 3f
2:  lea eax, [rcx + 128]
3:  test r14d, r14d
    jz .Lfoe_done
    mov r15, rax
    test r15, r15
    jnz .Lfoe_out_err
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lfoe_p_sbt:
    mov r12, rax
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lfoe_p_vf1:
    mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], r12
    mov rax, r13
    jmp .Lfoe_done
.Lfoe_out_err:
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lfoe_p_vf2:
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], r15
    mov rax, r13
    jmp .Lfoe_done
.Lfoe_fork_fail:
    test r14d, r14d
    jz .Lfoe_err
    mov edi, dword ptr [rbp - 48]; mov eax, 6; syscall
    mov edi, dword ptr [rbp - 44]; mov eax, 6; syscall
.Lfoe_err:
    mov rax, -1
    test r14d, r14d
    jz .Lfoe_done
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], rax
    mov rax, r13
.Lfoe_done:
    lea rsp, [rbp - 40]
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret
.Lfoe_sh: .asciz "/bin/sh"
.Lfoe_c:  .asciz "-c"
.Lfbsd_os_exec_end:

.Lfbsd_fork:
    mov eax, 2                              # FreeBSD SYS_fork
    syscall
    jnc 1f
    neg rax
    jmp 2f
1:  test edx, edx                           # child has edx != 0
    jz 2f
    xor eax, eax
2:
.Lfbsd_fork_end:

# FreeBSD persistent file stream inline templates
.Lfbsd_stream_open:
    mov edx, 0644
1:  mov eax, 5                              # FreeBSD SYS_open
    syscall
    jnc 2f
    cmp eax, 4; je 1b                       # EINTR
    neg rax
2:
.Lfbsd_stream_open_end:

.Lfbsd_stream_close:
    mov rdi, rax
    cmp rdi, 0x7fffffff
    ja 1f
    mov eax, 6                              # FreeBSD SYS_close
    syscall
    jnc 2f
    neg rax
    jmp 2f
1:  mov rax, -9                             # EBADF
2:
.Lfbsd_stream_close_end:

.Lfbsd_stream_io:
    pop rdx
    pop rsi
    pop rax
    pop r9
    pop rdi
    test rax, rax; js 3f
    cmp r9, rdx; ja 3f
    sub rdx, r9
    cmp rax, rdx; ja 3f
    test rax, rax; jz 4f
    cmp rdi, 0x7fffffff; ja 5f
    add rsi, r9
    mov rdx, rax
    push r8                                 # FreeBSD syscall zeroes r8; keep sysno for EINTR retry
1:  mov eax, dword ptr [rsp]                # 3=read, 4=write
    syscall
    jnc 2f
    cmp eax, 4; je 1b                       # EINTR
    neg rax
2:  add rsp, 8
    jmp 4f
3:  mov rax, -22                            # EINVAL
    jmp 4f
5:  mov rax, -9                             # EBADF
4:
.Lfbsd_stream_io_end:

# --- FreeBSD x86_64 kqueue-backed Non-Blocking & Epoll Helper ---
# HELPER_NET_EPOLL(edi=op, rsi=a1, rdx=a2, rcx=a3, r8=a4) -> rax
# op: 0=setNonBlocking(fd), 1=epollCreate(), 2=epollAdd(kq,fd,ev),
#     3=epollMod(kq,fd,ev), 4=epollDel(kq,fd), 5=epollWait(kq,ptr,len,timeout)
.Lrt_net_epoll_fbsd_start:
    cmp edi, 0; je .Lfne_snb
    cmp edi, 1; je .Lfne_create
    cmp edi, 2; je .Lfne_add
    cmp edi, 3; je .Lfne_mod
    cmp edi, 4; je .Lfne_del
    cmp edi, 5; je .Lfne_wait
    mov rax, -1
    ret
.Lfne_snb:
    push rbx
    mov rbx, rsi
    mov rdi, rbx; mov esi, 3; xor edx, edx; mov eax, 92; syscall # fcntl(F_GETFL)
    jc 1f
    or rax, 4                               # FreeBSD O_NONBLOCK = 4
    mov rdi, rbx; mov esi, 4; mov rdx, rax; mov eax, 92; syscall # fcntl(F_SETFL)
    jnc 2f
1:  neg rax
2:  pop rbx
    ret
.Lfne_create:
    mov eax, 362                            # FreeBSD SYS_kqueue
    syscall
    jnc 1f
    neg rax
1:  ret
.Lfne_add:
    xor r9d, r9d                            # add
    jmp .Lfne_ctl
.Lfne_mod:
    mov r9d, 1                              # replace both filters
    jmp .Lfne_ctl
.Lfne_del:
    mov r9d, 2                              # remove both filters
    xor ecx, ecx
.Lfne_ctl:
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 64                             # struct kevent (64B)
    mov r12, rsi                            # kq
    mov r13, rdx                            # fd
    mov r14d, ecx                           # ev mask
    mov r15d, r9d
    cmp r15d, 2
    je 2f                                   # delete never adds a filter
    test r14d, r14d
    jnz 1f
    mov r14d, 1                             # default EPOLLIN
1:  mov ebx, 5                              # EV_ADD(1) | EV_ENABLE(4)
    test r14d, 0x80000000                   # EPOLLET?
    jz 2f
    or ebx, 0x20                            # EV_CLEAR
2:  # Filter 1: EVFILT_READ (-1)
    # On mod/del (r15d != 0), always EV_DELETE first so EV_CLEAR changes take effect (#216).
    test r15d, r15d
    jz 3f
    mov qword ptr [rsp + 0], r13            # ident = fd
    mov word ptr  [rsp + 8], -1             # EVFILT_READ
    mov word ptr  [rsp + 10], 2             # EV_DELETE
    mov dword ptr [rsp + 12], 0
    mov qword ptr [rsp + 16], 0
    mov qword ptr [rsp + 24], 0
    mov qword ptr [rsp + 32], 0
    mov qword ptr [rsp + 40], 0
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    mov rdi, r12; mov rsi, rsp; mov edx, 1
    xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 560                            # FreeBSD SYS_kevent
    syscall
    jnc 3f
    cmp eax, 2                              # ignore ENOENT on EV_DELETE
    je 3f
    neg rax
    jmp 9f
3:  test r14d, 1
    jz 4f
    mov qword ptr [rsp + 0], r13            # ident = fd
    mov word ptr  [rsp + 8], -1             # EVFILT_READ
    mov word ptr  [rsp + 10], bx            # EV_ADD | EV_ENABLE [| EV_CLEAR]
    mov dword ptr [rsp + 12], 0
    mov qword ptr [rsp + 16], 0
    mov qword ptr [rsp + 24], 0
    mov qword ptr [rsp + 32], 0
    mov qword ptr [rsp + 40], 0
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    mov rdi, r12; mov rsi, rsp; mov edx, 1
    xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 560                            # FreeBSD SYS_kevent
    syscall
    jnc 4f
    neg rax
    jmp 9f
4:  # Filter 2: EVFILT_WRITE (-2)
    test r15d, r15d
    jz 5f
    mov qword ptr [rsp + 0], r13
    mov word ptr  [rsp + 8], -2             # EVFILT_WRITE
    mov word ptr  [rsp + 10], 2             # EV_DELETE
    mov dword ptr [rsp + 12], 0
    mov qword ptr [rsp + 16], 0
    mov qword ptr [rsp + 24], 0
    mov qword ptr [rsp + 32], 0
    mov qword ptr [rsp + 40], 0
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    mov rdi, r12; mov rsi, rsp; mov edx, 1
    xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 560
    syscall
    jnc 5f
    cmp eax, 2                              # ignore ENOENT on EV_DELETE
    je 5f
    neg rax
    jmp 9f
5:  test r14d, 4
    jz 8f
    mov qword ptr [rsp + 0], r13
    mov word ptr  [rsp + 8], -2             # EVFILT_WRITE
    mov word ptr  [rsp + 10], bx            # EV_ADD | EV_ENABLE [| EV_CLEAR]
    mov dword ptr [rsp + 12], 0
    mov qword ptr [rsp + 16], 0
    mov qword ptr [rsp + 24], 0
    mov qword ptr [rsp + 32], 0
    mov qword ptr [rsp + 40], 0
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    mov rdi, r12; mov rsi, rsp; mov edx, 1
    xor r10d, r10d; xor r8d, r8d; xor r9d, r9d
    mov eax, 560
    syscall
    jnc 8f
    neg rax
    jmp 9f
8:  xor eax, eax
9:  add rsp, 64
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
.Lfne_wait:
    # rsi=kq, rdx=out_fds_ptr, rcx=out_len, r8=timeout_ms
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 4120                           # [rsp..15]=timespec, [rsp+16..4111]=64*64 kevents
    mov r12, rdx                            # out_fds_ptr
    mov r14, rsi                            # kq
    cmp rcx, 0; jle .Lfne_w_zero
    cmp rcx, 64; jbe 3f
    mov ecx, 64
3:  mov rbx, rcx                            # maxevents
    xor r15d, r15d                          # timeout ptr = NULL (infinite)
    test r8, r8
    js 4f
    mov rax, r8
    xor edx, edx
    mov ecx, 1000
    div rcx
    imul rdx, rdx, 1000000
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov r15, rsp
4:  mov rdi, r14                            # kq
    xor esi, esi                            # changelist = NULL
    xor edx, edx                            # nchanges = 0
    lea r10, [rsp + 16]                     # eventlist
    mov r8, rbx                             # nevents
    mov r9, r15                             # timeout
    mov eax, 560                            # FreeBSD SYS_kevent
    syscall
    jnc 41f
    cmp eax, 4; je 4b                       # retry EINTR
    neg rax
    jmp .Lfne_w_ret
41: test rax, rax; jle .Lfne_w_ret
    xor ecx, ecx                            # i = 0
    xor r11d, r11d                          # stored = 0 (#527 deduplicate fds)
5:  cmp rcx, rax; jae 59f
    mov r9, rcx
    shl r9, 6                               # i * 64
    mov r10, qword ptr [rsp + 16 + r9]      # kevent.ident
    xor edx, edx                            # j = 0
51: cmp rdx, r11; jae 52f
    cmp qword ptr [r12 + rdx * 8], r10
    je 53f
    inc rdx
    jmp 51b
52: mov qword ptr [r12 + r11 * 8], r10
    inc r11
53: inc rcx
    jmp 5b
59: mov rax, r11
    jmp .Lfne_w_ret
.Lfne_w_zero:
    xor eax, eax
.Lfne_w_ret:
    add rsp, 4120
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
.Lrt_net_epoll_fbsd_end:

# --- FreeBSD x86_64 Batch UDP Helper (recvfrom/sendto loop) ---
# (rdi=fd | (is_send<<32), rsi=bufs, rdx=peers, rcx=lens, r8=cnt, r9=stride) -> rax=count
.Lrt_net_ubatch_fbsd_start:
    test r8, r8; jle 90f
    mov eax, edi
    test eax, eax; js 91f
    push rbx; push rbp; push r12; push r13; push r14; push r15
    sub rsp, 24
    mov r12, rdi
    mov r13, rsi                            # bufs
    mov r14, rdx                            # peers
    mov r15, rcx                            # lens
    mov rbx, r8                             # cnt
    mov rbp, r9                             # stride
    xor ecx, ecx                            # i = 0
10: cmp rcx, rbx; jae 80f
    mov rax, rcx; imul rax, rbp; add rax, r13 # buf_i
    mov rdx, rcx; shl rdx, 4; add rdx, r14    # peer_i
    mov r8, r12; shr r8, 32
    test r8d, r8d; jnz 20f
    # recvfrom(fd, buf_i, stride, MSG_DONTWAIT=0x80, peer_i, &addrlen)
    mov dword ptr [rsp], 16
    push rcx
    mov edi, r12d
    mov rsi, rax
    mov rdx, rbp
    mov r10d, 0x80                          # FreeBSD MSG_DONTWAIT
    mov r8, rcx; shl r8, 4; add r8, r14
    lea r9, [rsp + 8]
    mov eax, 29                             # FreeBSD SYS_recvfrom
    syscall
    pop rcx
    jc 70f
    mov qword ptr [r15 + rcx * 8], rax
    inc rcx
    jmp 10b
20: # sendto(fd, buf_i, len_i, MSG_NOSIGNAL=0x20000, peer_i, 16)
    mov r10, qword ptr [r15 + rcx * 8]
    test r10, r10; jns 21f; xor r10d, r10d
21: cmp r10, rbp; cmova r10, rbp
    push rcx
    mov edi, r12d
    mov rsi, rax
    mov rdx, r10
    mov r10d, 0x20000                       # MSG_NOSIGNAL
    mov r8, rcx; shl r8, 4; add r8, r14
    mov r9d, 16
    mov eax, 133                            # FreeBSD SYS_sendto
    syscall
    pop rcx
    jc 70f
    inc rcx
    jmp 10b
70: test rcx, rcx; jnz 80f                  # already transferred >= 1 packet
    neg rax
    jmp 81f
80: mov rax, rcx
81: add rsp, 24
    pop r15; pop r14; pop r13; pop r12; pop rbp; pop rbx
    ret
90: xor eax, eax; ret
91: mov rax, -9; ret
.Lrt_net_ubatch_fbsd_end:

# --- FreeBSD x86_64 Zero-Libc Concurrency Helper ("sync": thr_new/thr_exit, _umtx_op, Atomics, Mutex, MPMC Channel) ---
.Lrt_sync_fbsd_start:
    cmp edi, 0;  je .Lfso_spawn
    cmp edi, 1;  je .Lfso_join
    cmp edi, 2;  je .Lfso_anew
    cmp edi, 3;  je .Lfso_aload
    cmp edi, 4;  je .Lfso_astore
    cmp edi, 5;  je .Lfso_aadd
    cmp edi, 6;  je .Lfso_acas
    cmp edi, 7;  je .Lfso_free4k
    cmp edi, 8;  je .Lfso_mnew
    cmp edi, 9;  je .Lfso_mlock
    cmp edi, 10; je .Lfso_munlock
    cmp edi, 11; je .Lfso_free4k
    cmp edi, 12; je .Lfso_cnew
    cmp edi, 13; je .Lfso_csend
    cmp edi, 14; je .Lfso_crecv
    cmp edi, 15; je .Lfso_cclose
    cmp edi, 16; je .Lfso_cfree
    cmp edi, 17; je .Lfso_spawn
    xor eax, eax
    ret

# Thread spawn(rsi=fn_ptr, rdx=arg) -> rax=handle (1 MiB mmap: [0..4095]=TCB, [4096..1M)=stack)
.Lfso_spawn:
    push rbx; push r12; push r13
    sub rsp, 112                            # sizeof(struct thr_param)=104 + align
    mov r12, rsi                            # fn_ptr
    mov r13, rdx                            # arg
    xor edi, edi
    mov esi, 0x100000                       # 1 MiB
    mov edx, 3                              # PROT_RW
    mov r10d, 0x1002                        # MAP_PRIVATE | MAP_ANON
    mov r8, -1; xor r9d, r9d
    mov eax, 477; syscall                   # FreeBSD SYS_mmap
    jc .Lfso_sp_fail
    test rax, rax; jle .Lfso_sp_fail
    mov rbx, rax                            # TCB base
    mov qword ptr [rbx + 0], 0              # done_state = 0 (kernel thr_exit sets to 1 + umtx_wake)
    mov qword ptr [rbx + 8], r12            # fn_ptr
    mov qword ptr [rbx + 16], r13           # arg
    mov qword ptr [rbx + 24], 0             # ret_val
    # Zero struct thr_param (104B)
    xor eax, eax
    mov ecx, 13
    mov rdi, rsp
    rep stosq
    lea rax, [rip + .Lfso_tramp]
    mov qword ptr [rsp + 0], rax            # start_func
    mov qword ptr [rsp + 8], rbx            # arg = tcb
    lea rax, [rbx + 4096]
    mov qword ptr [rsp + 16], rax           # stack_base
    mov qword ptr [rsp + 24], 0x100000 - 4096 # stack_size
    lea rax, [rbx + 32]
    mov qword ptr [rsp + 48], rax           # child_tid
    lea rax, [rbx + 40]
    mov qword ptr [rsp + 56], rax           # parent_tid
    mov rdi, rsp
    mov esi, 104                            # sizeof(struct thr_param)
    mov eax, 455; syscall                   # FreeBSD SYS_thr_new
    jc .Lfso_sp_unmap
    mov rax, rbx
    add rsp, 112
    pop r13; pop r12; pop rbx
    ret
.Lfso_tramp:
    push rbp; mov rbp, rsp
    push rbx
    mov rbx, rdi                            # tcb
    and rsp, -16
    mov rdi, qword ptr [rbx + 16]           # arg
    call qword ptr [rbx + 8]                # fn_ptr(arg)
    mov qword ptr [rbx + 24], rax           # ret_val
    mfence
    mov rdi, rbx                            # state = &tcb.done_state
    mov eax, 431; syscall                   # FreeBSD SYS_thr_exit(&done_state)
    ud2
.Lfso_sp_unmap:
    mov rdi, rbx; mov esi, 0x100000; mov eax, 73; syscall
.Lfso_sp_fail:
    xor eax, eax
    add rsp, 112
    pop r13; pop r12; pop rbx
    ret

# Thread join(rsi=handle) -> rax=ret_val
.Lfso_join:
    test rsi, rsi; jz .Lfso_ret0
    push rbx
    mov rbx, rsi
1:  mov eax, dword ptr [rbx]
    test eax, eax; jnz 2f
    mov rdi, rbx
    mov esi, 15                             # UMTX_OP_WAIT_UINT_PRIVATE
    xor edx, edx                            # expected = 0
    xor r10d, r10d; xor r8d, r8d
    mov eax, 454; syscall                   # FreeBSD SYS__umtx_op
    jmp 1b
2:  push qword ptr [rbx + 24]
    mov rdi, rbx; mov esi, 0x100000; mov eax, 73; syscall # munmap
    pop rax
    pop rbx
    ret

# Atomics
.Lfso_anew:
    push rsi
    xor edi, edi; mov esi, 4096; mov edx, 3; mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
    mov eax, 477; syscall
    pop rdx
    jc .Lfso_ret0
    test rax, rax; jle .Lfso_ret0
    mov qword ptr [rax], rdx
    ret
.Lfso_aload:
    mfence
    mov rax, qword ptr [rsi]
    ret
.Lfso_astore:
    mov rax, rdx
    xchg qword ptr [rsi], rax
    ret
.Lfso_aadd:
    mov rax, rdx
    lock xadd qword ptr [rsi], rax
    ret
.Lfso_acas:
    mov rax, rdx
    lock cmpxchg qword ptr [rsi], rcx
    sete al
    movzx eax, al
    ret
.Lfso_free4k:
    test rsi, rsi; jz .Lfso_ret0
    mov rdi, rsi; mov esi, 4096; mov eax, 73; syscall
    ret

# _umtx_op Mutex (Drepper 3-state: 0=free, 1=locked, 2=contended)
.Lfso_mnew:
    xor edi, edi; mov esi, 4096; mov edx, 3; mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
    mov eax, 477; syscall
    jnc 1f
    xor eax, eax
1:  ret
.Lfso_mlock:
    xor eax, eax
    mov ecx, 1
    lock cmpxchg dword ptr [rsi], ecx
    je .Lfso_ret0
    push rbx
    mov rbx, rsi
    cmp eax, 2; je 2f
1:  mov eax, 2
    xchg dword ptr [rbx], eax
    test eax, eax; jz 3f
2:  mov rdi, rbx; mov esi, 15; mov edx, 2; xor r10d, r10d; xor r8d, r8d
    mov eax, 454; syscall                   # UMTX_OP_WAIT_UINT_PRIVATE(m, 2)
    jmp 1b
3:  pop rbx
    ret
.Lfso_munlock:
    mov eax, -1
    lock xadd dword ptr [rsi], eax
    cmp eax, 1; je .Lfso_ret0
    mov dword ptr [rsi], 0
    mov rdi, rsi; mov esi, 16; mov edx, 1; xor r10d, r10d; xor r8d, r8d
    mov eax, 454; syscall                   # UMTX_OP_WAKE_PRIVATE(m, 1)
    ret

# Bounded MPMC Channel (same layout as Linux, backed by _umtx_op)
.Lfso_cnew:
    cmp rsi, 1; jge 1f
    mov esi, 1
1:  push rsi
    lea rsi, [rsi * 8 + 64 + 4095]
    and rsi, -4096
    push rsi
    xor edi, edi; mov edx, 3; mov r10d, 0x1002; mov r8, -1; xor r9d, r9d
    mov eax, 477; syscall
    pop rdx
    pop rcx
    jc .Lfso_ret0
    test rax, rax; jle .Lfso_ret0
    mov qword ptr [rax + 16], rcx
    mov qword ptr [rax + 48], rdx
    ret

.Lfso_csend:
    push rbx; push r12
    mov rbx, rsi; mov r12, rdx
    mov rsi, rbx; call .Lfso_mlock
1:  cmp dword ptr [rbx + 4], 0; jne 4f
    mov rax, qword ptr [rbx + 24]
    cmp rax, qword ptr [rbx + 16]; jae 3f
    mov rcx, qword ptr [rbx + 40]
    mov qword ptr [rbx + 64 + rcx * 8], r12
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 40], rcx
    inc qword ptr [rbx + 24]
    inc dword ptr [rbx + 8]
    mov r12d, dword ptr [rbx + 56]
    mov rsi, rbx; call .Lfso_munlock
    test r12d, r12d; jz 5f
    lea rdi, [rbx + 8]; mov esi, 16; mov edx, 1; xor r10d, r10d; xor r8d, r8d
    mov eax, 454; syscall
5:  mov eax, 1
    pop r12; pop rbx; ret
3:  mov eax, dword ptr [rbx + 12]
    inc dword ptr [rbx + 60]
    push rax
    mov rsi, rbx; call .Lfso_munlock
    pop rdx
    lea rdi, [rbx + 12]; mov esi, 15; xor r10d, r10d; xor r8d, r8d
    mov eax, 454; syscall
    mov rsi, rbx; call .Lfso_mlock
    dec dword ptr [rbx + 60]
    jmp 1b
4:  mov rsi, rbx; call .Lfso_munlock
    xor eax, eax
    pop r12; pop rbx; ret

.Lfso_crecv:
    push rbx; push r12; push r13; push r14
    mov rbx, rsi; mov r12, rdx
    mov rsi, rbx; call .Lfso_mlock
1:  cmp qword ptr [rbx + 24], 0; jz 3f
    mov rcx, qword ptr [rbx + 32]
    mov r13, qword ptr [rbx + 64 + rcx * 8]
    inc rcx
    cmp rcx, qword ptr [rbx + 16]; jb 2f
    xor ecx, ecx
2:  mov qword ptr [rbx + 32], rcx
    dec qword ptr [rbx + 24]
    inc dword ptr [rbx + 12]
    mov r14d, dword ptr [rbx + 60]
    mov rsi, rbx; call .Lfso_munlock
    test r14d, r14d; jz 5f
    lea rdi, [rbx + 12]; mov esi, 16; mov edx, 1; xor r10d, r10d; xor r8d, r8d
    mov eax, 454; syscall
5:  mov qword ptr [r12 + 0], 1
    mov qword ptr [r12 + 8], r13
    mov rax, r12
    pop r14; pop r13; pop r12; pop rbx; ret
3:  cmp dword ptr [rbx + 4], 0; jne 4f
    mov r13d, dword ptr [rbx + 8]
    inc dword ptr [rbx + 56]
    mov rsi, rbx; call .Lfso_munlock
    lea rdi, [rbx + 8]; mov esi, 15; mov edx, r13d; xor r10d, r10d; xor r8d, r8d
    mov eax, 454; syscall
    mov rsi, rbx; call .Lfso_mlock
    dec dword ptr [rbx + 56]
    jmp 1b
4:  mov rsi, rbx; call .Lfso_munlock
    mov qword ptr [r12 + 0], 0
    mov qword ptr [r12 + 8], 0
    mov rax, r12
    pop r14; pop r13; pop r12; pop rbx; ret

.Lfso_cclose:
    push rbx; push r12; push r13
    mov rbx, rsi
    mov rsi, rbx; call .Lfso_mlock
    mov dword ptr [rbx + 4], 1
    inc dword ptr [rbx + 8]
    inc dword ptr [rbx + 12]
    mov r12d, dword ptr [rbx + 56]
    mov r13d, dword ptr [rbx + 60]
    mov rsi, rbx; call .Lfso_munlock
    test r12d, r12d; jz 1f
    lea rdi, [rbx + 8]; mov esi, 16; mov edx, 0x7FFFFFFF; xor r10d, r10d; xor r8d, r8d
    mov eax, 454; syscall
1:  test r13d, r13d; jz 2f
    lea rdi, [rbx + 12]; mov esi, 16; mov edx, 0x7FFFFFFF; xor r10d, r10d; xor r8d, r8d
    mov eax, 454; syscall
2:  pop r13; pop r12; pop rbx
    ret

.Lfso_cfree:
    test rsi, rsi; jz .Lfso_ret0
    mov rdi, rsi; mov rsi, qword ptr [rsi + 48]; mov eax, 73; syscall
    ret
.Lfso_ret0:
    xor eax, eax
    ret
.Lrt_sync_fbsd_end:
