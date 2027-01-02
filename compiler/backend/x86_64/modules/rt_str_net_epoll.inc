# compiler/backend/x86_64/modules/rt_str_net_epoll.inc — Runtime: str arena, epoll, SSE2 hdr & UDP
# --- Pure-ASM String Equality & POSIX Network Runtime Helpers (Linux x86_64 & macOS x86_64) ---
.Lrt_str_eq_start:
    cmp rdi, rsi
    je .Lstreq_one
    pxor xmm2, xmm2
.Lstreq_page:
    mov r8d, edi
    and r8d, 0xFFF
    mov r9d, esi
    and r9d, 0xFFF
    cmp r8d, r9d
    cmovb r8d, r9d
    mov ecx, 0x1000
    sub ecx, r8d
    shr ecx, 4
    jz .Lstreq_byte
.Lstreq_vec:
    movups xmm0, xmmword ptr [rdi]
    movups xmm1, xmmword ptr [rsi]
    pcmpeqb xmm1, xmm0
    pcmpeqb xmm0, xmm2
    pandn xmm0, xmm1
    pmovmskb eax, xmm0
    cmp eax, 0xFFFF
    jne .Lstreq_tail
    add rdi, 16
    add rsi, 16
    dec ecx
    jnz .Lstreq_vec
    jmp .Lstreq_page
.Lstreq_byte:
    mov al, byte ptr [rdi]
    cmp al, byte ptr [rsi]
    jne .Lstreq_zero
    test al, al
    jz .Lstreq_one
    inc rdi
    inc rsi
    jmp .Lstreq_page
.Lstreq_tail:
    not eax
    bsf ecx, eax
    mov al, byte ptr [rdi + rcx]
    cmp al, byte ptr [rsi + rcx]
    sete al
    movzx eax, al
    ret
.Lstreq_zero:
    xor eax, eax
    ret
.Lstreq_one:
    mov eax, 1
    ret
.Lrt_str_eq_end:

# __rt_str_alloc(rdi=size) -> rax=start, rdi=end (exclusive), clobbers r8
# (on Windows/UEFI, slab refill via VirtualAlloc/AllocatePool may clobber xmm0..xmm5).
# Immutable strings can escape through containers, returns and slices.
# Never relocate or recycle live storage.
# +0 lock, +8 cursor, +16 remaining, +24 live overflow slab count, +32 slab list head.
# The first slab uses demand-zero BSS.
.Lrt_str_alloc_start:
    test rdi, rdi
    js .Lsa_bad
    jnz 1f
    inc rdi                                 # size 0 -> 1 (returns valid 16B-aligned pointer, #742)
1:  add rdi, 15
    jo .Lsa_bad
    and rdi, -16
    jle .Lsa_bad
.Lsa_bss:
    lea r8, [rip + 0]
.Lsa_lock:
    lock bts dword ptr [r8], 0
    jnc .Lsa_have
.Lsa_spin:
    pause
    cmp dword ptr [r8], 0
    jne .Lsa_spin
    jmp .Lsa_lock
.Lsa_have:
    mov rax, qword ptr [r8 + 8]
    test rax, rax
    jnz .Lsa_space
    lea rax, [r8 + 64]
    mov qword ptr [r8 + 16], 0x100000 - 64
.Lsa_space:
    cmp rdi, qword ptr [r8 + 16]
    jbe .Lsa_claim
    # Use a fresh byte vector for the next slab. Preserve the helper's
    # narrower GPR clobber set even on the OS allocation path (on Windows/UEFI
    # VirtualAlloc/AllocatePool may clobber volatile xmm0..xmm5).
    push rdi
    push r8
    push rsi
    push rdx
    push rcx
    push r9
    push r10
    push r11
    push 0                                  # cap
    push 0                                  # len
    push 0                                  # data
    mov esi, 65536 - 16
    cmp rsi, rdi
    cmovb rsi, rdi
    add rsi, 16                              # link to previous slab, keep 16-byte alignment
    jo .Lsa_bad
    mov rdi, rsp
    mov edx, 1
    .byte 0xE8; .long 0
.Lsa_grow:
    pop rax
    add rsp, 8
    pop rdi                                 # actual capacity
    pop r11
    pop r10
    pop r9
    pop rcx
    pop rdx
    pop rsi
    pop r8
    sub rdi, 16
    mov qword ptr [r8 + 16], rdi
    inc qword ptr [r8 + 24]                 # live overflow slab count
    mov rdi, qword ptr [r8 + 32]
    mov qword ptr [rax], rdi
    mov qword ptr [r8 + 32], rax
    add rax, 16
    pop rdi
.Lsa_claim:
    sub qword ptr [r8 + 16], rdi
    add rdi, rax
    mov qword ptr [r8 + 8], rdi
    mov dword ptr [r8], 0
    ret
.Lsa_bad:
    ud2
.Lrt_str_alloc_end:

# O(1) 4-slot strlen cache prefix for x86_64 HELPER_STR_LEN (preserves rdi; clobbers rax, rcx)
.Lx64_slen_cache_start:
.Lxsc_bss:
    lea rcx, [rip + 0]                      # patched -> cg_se_bss_off
    cmp rdi, qword ptr [rcx + 0x40]; je 1f
    cmp rdi, qword ptr [rcx + 0x50]; je 2f
    cmp rdi, qword ptr [rcx + 0x60]; je 3f
    cmp rdi, qword ptr [rcx + 0x70]; je 4f
    jmp .Lx64_slen_cache_end
1:  mov rax, qword ptr [rcx + 0x48]; ret
2:  mov rax, qword ptr [rcx + 0x58]; ret
3:  mov rax, qword ptr [rcx + 0x68]; ret
4:  mov rax, qword ptr [rcx + 0x78]; ret
.Lx64_slen_cache_end:

# Discard the string and path keys before entering a helper that could
# see modified bytes. Keep the allocator and random state at r10 intact.
.Lx64_path_reset_start:
    xor eax, eax
    .irp offset, 0x40, 0x50, 0x60, 0x70, 0x80, 0x90, 0xA0
    mov qword ptr [r10 + \offset], rax
    .endr
.Lx64_path_reset_end:

# Bounds check prefix for x86_64 HELPER_STR_SCOPE:
# User calls (os.strMark / os.strRewind) pass esi=0/1 and rcx=element_len.
# Compiler-internal calls (cg_emit_str_scope_op) pass esi=2/3 (guaranteed 24B stack slot).
.Lx64_sscope_chk_start:
    test esi, 2
    jnz .Lx64_sscope_chk_end
    cmp rcx, 4
    jae .Lx64_sscope_chk_end
    mov edi, (TRAP_INDEX - 1) << TRAP_KIND_SHIFT
    mov edx, 3
.Lxss_path:
    lea r9, [rip + 0]                       # patched -> rodata src path (safe for g_mod_count > 1)
    .byte 0xE8; .long 0                     # call HELPER_TRAP
.Lxss_trap:
.Lx64_sscope_chk_end:

# Invalidate stdlib_ext str-len/path caches on x86_64 strRewind (esi & 1 != 0; preserves ALL regs!)
.Lx64_sscope_clr_start:
    test esi, 1
    jz .Lx64_sscope_clr_end
    push rax; push rcx; push rdx; push r8
.Lxssr_se:
    lea r8, [rip + 0]                       # patched -> cg_se_bss_off
    xor eax, eax
    mov qword ptr [r8 + 0x40], rax
    mov qword ptr [r8 + 0x50], rax
    mov qword ptr [r8 + 0x60], rax
    mov qword ptr [r8 + 0x70], rax
    mov qword ptr [r8 + 0xA0], rax
.Lxssr_ar:
    lea rcx, [rip + 0]                      # patched -> cg_str_arena_bss_off
    mov rdx, qword ptr [rcx + 32]           # cur slab
    cmp rdx, qword ptr [rdi + 16]           # saved slab
    jne 1f
    mov rcx, qword ptr [rdi]                # saved cur
    mov rdx, qword ptr [rdi + 8]            # saved rem
    mov rax, qword ptr [r8 + 0x80]; sub rax, rcx; cmp rax, rdx; jae 2f
    mov qword ptr [r8 + 0x80], 0
2:  mov rax, qword ptr [r8 + 0x90]; sub rax, rcx; cmp rax, rdx; jae 3f
    mov qword ptr [r8 + 0x90], 0
    jmp 3f
1:  mov qword ptr [r8 + 0x80], rax
    mov qword ptr [r8 + 0x90], rax
3:  pop r8; pop rdx; pop rcx; pop rax
.Lx64_sscope_clr_end:

# __rt_str_scope(rdi=&mark_24b, esi=op: bit0 0=mark/1=rewind, bit1 1=internal trusted slot)
# Preserves all GPRs and xmm0 (on Windows/UEFI, slab free via VirtualFree/FreePool may clobber xmm1..xmm5).
.Lrt_str_scope_start:
    push rax
    push rcx
    push r8
.Lss_bss:
    lea r8, [rip + 0]
1:  lock bts dword ptr [r8], 0
    jnc 2f
11: pause
    cmp dword ptr [r8], 0
    jne 11b
    jmp 1b
2:  mov rax, qword ptr [r8 + 8]
    test rax, rax
    jnz 3f
    lea rax, [r8 + 64]
    mov qword ptr [r8 + 8], rax
    mov qword ptr [r8 + 16], 0x100000 - 64
3:  test esi, 1
    jnz 4f
    mov qword ptr [rdi], rax
    mov rcx, qword ptr [r8 + 16]
    mov qword ptr [rdi + 8], rcx
    mov rcx, qword ptr [r8 + 32]
    mov qword ptr [rdi + 16], rcx
    jmp 6f
4:  mov rcx, qword ptr [r8 + 32]
    cmp rcx, qword ptr [rdi + 16]
    je 5f
    # Unlink before releasing the slab. The mark can point into the
    # original BSS arena or an older slab containing live outer strings.
    mov rax, qword ptr [rcx]
    mov qword ptr [r8 + 32], rax
    dec qword ptr [r8 + 24]
    sub rsp, 16
    movups xmmword ptr [rsp], xmm0          # preserve f64 return across VirtualFree
    push rdi
    push rsi
    push rdx
    push r9
    push r10
    push r11
    push r8
    push 0
    push 0
    push rcx                                # temporary Vec { data, len, cap }
    mov rdi, rsp
    .byte 0xE8; .long 0
.Lss_free:
    add rsp, 24
    pop r8
    pop r11
    pop r10
    pop r9
    pop rdx
    pop rsi
    pop rdi
    movups xmm0, xmmword ptr [rsp]
    add rsp, 16
    jmp 4b
5:  mov rax, qword ptr [rdi]
    mov qword ptr [r8 + 8], rax
    mov rcx, qword ptr [rdi + 8]
    mov qword ptr [r8 + 16], rcx
6:  mov dword ptr [r8], 0
    pop r8
    pop rcx
    pop rax
    ret
.Lrt_str_scope_end:

# --- Linux x86_64 Non-Blocking & Epoll Networking Helper ---
# HELPER_NET_EPOLL(edi=op, rsi=a1, rdx=a2, rcx=a3, r8=a4) -> rax
# op: 0=setNonBlocking(fd), 1=epollCreate(), 2=epollAdd(ep,fd,ev),
#     3=epollMod(ep,fd,ev), 4=epollDel(ep,fd), 5=epollWait(ep,ptr,len,timeout)
.Lrt_net_epoll_start:
    cmp edi, 0; je .Lne_snb
    cmp edi, 1; je .Lne_create
    cmp edi, 2; je .Lne_add
    cmp edi, 3; je .Lne_mod
    cmp edi, 4; je .Lne_del
    cmp edi, 5; je .Lne_wait
    mov rax, -1
    ret
.Lne_snb:
    push rbx
    mov rbx, rsi                            # fd
    mov rdi, rbx; mov esi, 3; xor edx, edx; mov eax, 72; syscall # fcntl(F_GETFL)
    test rax, rax; js 1f
    or rax, 0x800                           # O_NONBLOCK
    mov rdi, rbx; mov esi, 4; mov rdx, rax; mov eax, 72; syscall # fcntl(F_SETFL)
1:  pop rbx
    ret
.Lne_create:
    mov edi, 0x80000                        # EPOLL_CLOEXEC
    mov eax, 291                            # SYS_epoll_create1
    syscall
    ret
.Lne_add:
    mov r9d, 1                              # EPOLL_CTL_ADD
    jmp .Lne_ctl
.Lne_mod:
    mov r9d, 3                              # EPOLL_CTL_MOD
.Lne_ctl:
    sub rsp, 16                             # Linux x86_64 packed epoll_event: [0..3]=u32 events, [4..11]=u64 data
    test ecx, ecx
    jnz 2f
    mov ecx, 1                              # default EPOLLIN
2:  mov dword ptr [rsp], ecx
    mov qword ptr [rsp + 4], rdx            # data.u64 = fd
    mov rdi, rsi                            # epfd
    mov esi, r9d                            # op
    # rdx already = fd
    mov r10, rsp                            # &ev
    mov eax, 233                            # SYS_epoll_ctl
    syscall
    add rsp, 16
    ret
.Lne_del:
    mov rdi, rsi                            # epfd
    mov esi, 2                              # EPOLL_CTL_DEL
    xor r10d, r10d
    mov eax, 233                            # SYS_epoll_ctl
    syscall
    ret
.Lne_wait:
    # rsi=epfd, rdx=out_fds_ptr, rcx=out_len, r8=timeout_ms
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 3088                           # [rsp+0..3071]=events[256*12], [rsp+3072..3087]=timespec
    mov r14, rsi                            # epfd
    mov r12, rdx                            # out_fds_ptr
    cmp rcx, 0; jle .Lne_w_zero
    cmp rcx, 256; jbe 3f
    mov ecx, 256
3:  mov rbx, rcx                            # maxevents
    mov r13, r8                             # timeout_ms
    test r13, r13
    jns 31f
    mov r13, -1
    jmp 4f
31: mov eax, 0x7FFFFFFF
    cmp r13, rax
    cmovg r13, rax
    test r13, r13
    jz 4f                                   # timeout_ms == 0: no deadline needed
    # Record CLOCK_MONOTONIC deadline_ms in r15 (#657)
    mov edi, 1                              # CLOCK_MONOTONIC
    lea rsi, [rsp + 3072]                   # &ts
    mov eax, 228                            # SYS_clock_gettime
    syscall
    imul r15, qword ptr [rsp + 3072], 1000  # tv_sec * 1000
    mov rax, qword ptr [rsp + 3080]         # tv_nsec
    xor edx, edx
    mov ecx, 1000000
    div rcx                                 # rax = tv_nsec / 1000000
    add r15, rax                            # now_ms
    add r15, r13                            # deadline_ms = now_ms + timeout_ms
4:  mov rdi, r14                            # epfd
    mov rsi, rsp                            # &events[0]
    mov rdx, rbx                            # maxevents
    mov r10, r13                            # timeout_ms
    mov eax, 232                            # SYS_epoll_wait
    syscall
    cmp rax, -4; jne 42f                    # not -EINTR
    test r13, r13
    jle 4b                                  # timeout <= 0: keep as-is and retry
    # Recompute remaining timeout_ms = max(deadline_ms - now_ms, 0) (#657)
    mov edi, 1                              # CLOCK_MONOTONIC
    lea rsi, [rsp + 3072]                   # &ts
    mov eax, 228                            # SYS_clock_gettime
    syscall
    imul r8, qword ptr [rsp + 3072], 1000   # tv_sec * 1000
    mov rax, qword ptr [rsp + 3080]         # tv_nsec
    xor edx, edx
    mov ecx, 1000000
    div rcx                                 # rax = tv_nsec / 1000000
    add r8, rax                             # now_ms
    mov r13, r15
    sub r13, r8                             # rem = deadline_ms - now_ms
    xor eax, eax
    test r13, r13
    cmovs r13, rax                          # clamp expired timeout to 0
    jmp 4b
42: test rax, rax; jle .Lne_w_ret
    xor ecx, ecx
5:  cmp rcx, rax; jae .Lne_w_ret
    imul r9, rcx, 12
    mov r10, qword ptr [rsp + r9 + 4]       # packed epoll_event.data.u64
    mov qword ptr [r12 + rcx * 8], r10
    inc rcx
    jmp 5b
.Lne_w_zero:
    xor eax, eax
.Lne_w_ret:
    add rsp, 3088
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lrt_net_epoll_end:

# --- x86_64 Safe Fast Byte Copy ---
# HELPER_NET_COPY_BYTES(rdi=dst_ptr, rsi=dst_cap, rdx=dstOff, rcx=src_ptr, r8=src_cap, r9=len) -> rax=dstOff+copied
.Lrt_net_copy_start:
    mov rax, rdx
    test rdx, rdx; js 9f
    cmp rdx, rsi; jge 9f
    test r9, r9; jle 9f
    sub rsi, rdx                            # avail = dst_cap - dstOff
    cmp r9, rsi; cmova r9, rsi
    cmp r9, r8; cmova r9, r8
    add rax, r9                             # ret_val = dstOff + len
    add rdi, rdx                            # dst += dstOff
    mov rsi, rcx                            # src
    mov rcx, r9                             # count
    mov r10, rdi
    sub r10, rsi                            # unsigned dst - src (#141 overlap check)
    test r10, r10; jz 9f                    # dst == src -> no-op
    cmp r10, rcx; jae 1f                    # no backward overlap
    lea rsi, [rsi + rcx - 1]
    lea rdi, [rdi + rcx - 1]
    std
    rep movsb
    cld
    ret
1:  cld
    rep movsb
9:  ret
.Lrt_net_copy_end:

# --- x86_64 SSE2 16-Byte SIMD "\r\n\r\n" Scanner ---
# HELPER_NET_FIND_HDR(rdi=buf_ptr, rsi=buf_cap, rdx=start, rcx=limit) -> rax=end_idx or 0
.Lrt_net_fhdr_start:
    xor r8d, r8d
    test rdx, rdx; cmovs rdx, r8
    test rcx, rcx; cmovs rcx, r8
    cmp rcx, rsi; cmova rcx, rsi
    mov r9, rcx; sub r9, rdx
    cmp r9, 4; jl .Lfh_none
    lea r8, [rdi + rcx]                     # end
    lea r9, [rdi + rdx + 3]                 # p = buf + start + 3
    mov eax, 0x0A0A0A0A
    movd xmm2, eax
    pshufd xmm2, xmm2, 0
    mov r10d, 0x0A0D0A0D
.Lfh_vec:
    lea r11, [r9 + 16]
    cmp r11, r8; ja .Lfh_sc
    movups xmm0, xmmword ptr [r9]
    pcmpeqb xmm0, xmm2
    pmovmskb eax, xmm0
    test eax, eax; jz .Lfh_n16
.Lfh_hit:
    bsf ecx, eax
    cmp dword ptr [r9 + rcx - 3], r10d
    je .Lfh_found_v
    btr eax, ecx
    test eax, eax                           # btr leaves ZF unchanged. Stop at an empty mask.
    jnz .Lfh_hit
.Lfh_n16:
    add r9, 16
    jmp .Lfh_vec
.Lfh_sc:
    cmp r9, r8; jae .Lfh_none
    cmp byte ptr [r9], 10; jne .Lfh_sc_n
    cmp dword ptr [r9 - 3], r10d; je .Lfh_found_s
.Lfh_sc_n:
    inc r9
    jmp .Lfh_sc
.Lfh_found_v:
    lea rax, [r9 + rcx + 1]
    sub rax, rdi
    ret
.Lfh_found_s:
    lea rax, [r9 + 1]
    sub rax, rdi
    ret
.Lfh_none:
    xor eax, eax
    ret
.Lrt_net_fhdr_end:

# --- x86_64 Safe Fast Byte-Range Equality ---
# HELPER_NET_EQ_BYTES(rdi=ptr, rsi=cap, rdx=offA, rcx=offB, r8=len) -> rax=1/0
.Lrt_net_eqb_start:
    xor eax, eax
    test r8, r8; js 9f
    jz 8f
    test rdx, rdx; js 9f
    test rcx, rcx; js 9f
    lea r9, [rdx + r8]; cmp r9, rsi; ja 9f
    lea r9, [rcx + r8]; cmp r9, rsi; ja 9f
    lea rsi, [rdi + rcx]
    add rdi, rdx
    cmp r8, 16
    jb 4f
    # End on the last full vector, overlapping the previous one if needed.
    # Both unaligned loads stay entirely inside their checked ranges.
    sub r8, 16
    xor ecx, ecx
1:  movups xmm0, [rdi + rcx]
    movups xmm1, [rsi + rcx]
    pcmpeqb xmm0, xmm1
    pmovmskb edx, xmm0
    cmp edx, 0xffff
    jne 9f
    cmp rcx, r8
    je 8f
    add rcx, 16
    cmp rcx, r8
    cmova rcx, r8
    jmp 1b
4:  mov rcx, r8
    cld
    repe cmpsb
    jne 9f
8:  mov eax, 1
9:  ret
.Lrt_net_eqb_end:

# Inline call-site clampers for x86_64 udpRecvBatch / udpSendBatch -> (rdi=fd|flag, rsi=bufs, rdx=peers, rcx=lens, r8=cnt, r9=stride)
.Lx64_urb_pre:
    mov r9, rax                             # r9 = stride
    pop r8                                  # r8 = lens_cap
    pop rcx                                 # rcx = lens_ptr
    pop r10                                 # r10 = peers_cap
    pop rdx                                 # rdx = peers_ptr
    pop rax                                 # rax = bufs_cap
    pop rsi                                 # rsi = bufs_ptr
    pop rdi                                 # rdi = fd
    test r9, r9
    jle 1f
    push rdx
    xor edx, edx
    div r9                                  # rax = bufs_cap / stride
    pop rdx
    cmp r8, rax
    cmova r8, rax
    shr r10, 4
    cmp r8, r10
    cmova r8, r10
    mov eax, 32
    cmp r8, rax
    cmova r8, rax
    jmp 2f
1:  xor r8d, r8d
2:
.Lx64_urb_pre_end:

.Lx64_usb_pre:
    mov r9, rax                             # r9 = stride
    pop r11                                 # r11 = req_count
    pop r8                                  # r8 = lens_cap
    pop rcx                                 # rcx = lens_ptr
    pop r10                                 # r10 = peers_cap
    pop rdx                                 # rdx = peers_ptr
    pop rax                                 # rax = bufs_cap
    pop rsi                                 # rsi = bufs_ptr
    pop rdi                                 # rdi = fd
    test r9, r9
    jle 1f
    test r11, r11
    jle 1f
    cmp r8, r11
    cmova r8, r11
    push rdx
    xor edx, edx
    div r9
    pop rdx
    cmp r8, rax
    cmova r8, rax
    shr r10, 4
    cmp r8, r10
    cmova r8, r10
    mov eax, 32
    cmp r8, rax
    cmova r8, rax
    mov rax, 0x100000000
    or rdi, rax
    jmp 2f
1:  xor r8d, r8d
2:
.Lx64_usb_pre_end:

# Linux x86_64 Batch UDP Helper: recvmmsg (299) / sendmmsg (307)
.Lrt_net_ubatch_lin_start:
    test r8, r8
    jle 90f
    mov eax, edi
    test eax, eax
    js 91f
    push rbx; push rbp; push r12; push r13; push r14; push r15
    sub rsp, 2568                           # 2048B mmsghdr[32] + 512B iovec[32] + align
    mov r12, rdi                            # fd | (isSend << 32)
    mov r13, rsi                            # bufs_ptr
    mov r14, rdx                            # peers_ptr
    mov r15, rcx                            # lens_ptr
    mov rbx, r8                             # count
    mov rbp, r9                             # stride
    xor ecx, ecx                            # i = 0
10: cmp rcx, rbx
    jae 20f
    mov rax, rcx; shl rax, 6; lea rdx, [rsp + rax]        # &msgs[i] (64B)
    mov rax, rcx; shl rax, 4; lea r8, [rsp + 2048 + rax]  # &iovs[i]
    lea r9, [r14 + rax]                                   # &peers[i*16]
    mov rax, rcx; imul rax, rbp; add rax, r13             # &bufs[i*stride]
    mov qword ptr [r8], rax
    mov rax, r12; shr rax, 32
    test eax, eax
    jnz 11f
    mov qword ptr [r8 + 8], rbp
    jmp 12f
11: mov rax, qword ptr [r15 + rcx * 8]
    test rax, rax
    jns 111f
    xor eax, eax
111: cmp rax, rbp
    cmova rax, rbp
    mov qword ptr [r8 + 8], rax
12: mov qword ptr [rdx], r9
    mov qword ptr [rdx + 8], 16
    mov qword ptr [rdx + 16], r8
    mov qword ptr [rdx + 24], 1
    mov qword ptr [rdx + 32], 0
    mov qword ptr [rdx + 40], 0
    mov qword ptr [rdx + 48], 0
    mov qword ptr [rdx + 56], 0
    inc rcx
    jmp 10b
20: mov edi, r12d
    mov rsi, rsp
    mov rdx, rbx
    mov rax, r12; shr rax, 32
    test eax, eax
    jnz 30f
    mov r10d, 0x40                          # MSG_DONTWAIT
    xor r8d, r8d                            # timeout = NULL
    mov eax, 299                            # SYS_recvmmsg
    syscall
    test rax, rax
    jle 40f
    xor ecx, ecx
21: cmp rcx, rax
    jae 40f
    mov rdx, rcx; shl rdx, 6
    mov r8d, dword ptr [rsp + rdx + 56]
    test dword ptr [rsp + rdx + 48], 0x20   # Linux MSG_TRUNC
    jz 22f
    neg r8
22: mov qword ptr [r15 + rcx * 8], r8
    inc rcx
    jmp 21b
30: mov r10d, 0x4000                        # MSG_NOSIGNAL
    mov eax, 307                            # SYS_sendmmsg
    syscall
40: add rsp, 2568
    pop r15; pop r14; pop r13; pop r12; pop rbp; pop rbx
    ret
90: xor eax, eax
    ret
91: mov rax, -1
    ret
.Lrt_net_ubatch_lin_end:

# macOS x86_64 Batch UDP Helper: recvmsg_x (0x20001E0) / sendmsg_x (0x20001E1)
.Lrt_net_ubatch_mac_start:
    test r8, r8
    jle 90f
    mov eax, edi
    test eax, eax
    js 91f
    push rbx; push rbp; push r12; push r13; push r14; push r15
    sub rsp, 2568
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov rbp, r9
    xor ecx, ecx
10: cmp rcx, rbx
    jae 20f
    imul rdx, rcx, 56; add rdx, rsp
    mov rax, rcx; shl rax, 4; lea r8, [rsp + 2048 + rax]
    lea r9, [r14 + rax]
    mov rax, rcx; imul rax, rbp; add rax, r13
    mov qword ptr [r8], rax
    mov rax, r12; shr rax, 32
    test eax, eax
    jnz 11f
    mov qword ptr [r8 + 8], rbp
    jmp 12f
11: mov rax, qword ptr [r15 + rcx * 8]
    test rax, rax
    jns 111f
    xor eax, eax
111: cmp rax, rbp
    cmova rax, rbp
    mov qword ptr [r8 + 8], rax
12: mov qword ptr [rdx], r9
    mov qword ptr [rdx + 8], 16
    mov qword ptr [rdx + 16], r8
    mov qword ptr [rdx + 24], 1
    mov qword ptr [rdx + 32], 0
    mov qword ptr [rdx + 40], 0
    mov qword ptr [rdx + 48], 0
    inc rcx
    jmp 10b
20: mov edi, r12d
    mov rsi, rsp
    mov rdx, rbx
    mov rax, r12; shr rax, 32
    test eax, eax
    jnz 30f
    mov r10d, 0x80                          # Darwin MSG_DONTWAIT
    mov eax, 0x20001E0                      # SYS_recvmsg_x
    syscall
    jnc 205f
    neg rax
    jmp 40f
205: test rax, rax
    jle 40f
    xor ecx, ecx
21: cmp rcx, rax
    jae 40f
    imul rdx, rcx, 56
    mov r8, qword ptr [rsp + rdx + 48]
    test dword ptr [rsp + rdx + 44], 0x10   # Darwin MSG_TRUNC
    jz 22f
    neg r8
22: mov qword ptr [r15 + rcx * 8], r8
    inc rcx
    jmp 21b
30: xor r10d, r10d
    mov eax, 0x20001E1                      # SYS_sendmsg_x
    syscall
    jnc 40f
    neg rax
40: add rsp, 2568
    pop r15; pop r14; pop r13; pop r12; pop rbp; pop rbx
    ret
90: xor eax, eax
    ret
91: mov rax, -1
    ret
.Lrt_net_ubatch_mac_end:

