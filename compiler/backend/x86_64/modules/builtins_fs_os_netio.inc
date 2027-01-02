# compiler/backend/x86_64/modules/builtins_fs_os_netio.inc — Builtins: fs, os & net raw byte/UDP I/O
# --- Built-in "fs" and "os" call emitters ---
.Lcc_fs_read_file:
    mov r14d, HELPER_FS_READ_FILE
    jmp .Lcc_fo_1arg_sret
.Lcc_fs_remove:
    mov r14d, HELPER_FS_REMOVE
    jmp .Lcc_fo_1arg_sret
.Lcc_fs_read_line:
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rdi  # rdi = &out_opt
    mov edi, HELPER_FS_READ_LINE; call cg_helper_direct
    jmp .Lce_ret
.Lcc_vec_new:
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov r13d, eax
    mov esi, r13d; mov edi, 7; call cg_emit_lea_rbp # rdi = &temp_slot
    mov edi, HELPER_VEC_FREE; call cg_helper_direct
    mov esi, r13d; xor edi, edi; call cg_emit_lea_rbp # rax = &temp_slot
    jmp .Lce_ret
.Lcc_vec_zeroed:
    call cg_expr_a # rax = len
    # clamp < 0 to 0: xor ecx, ecx; test rax, rax; cmovs rax, rcx
    movabs rdi, 0x480F48C08548C931; call emit_u64; mov edi, 0x50C1; call emit_u16  # push rax (len)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov r13d, eax
    mov esi, r13d; mov edi, 7; call cg_emit_lea_rbp # rdi = &temp_slot
    mov edi, HELPER_VEC_FREE; call cg_helper_direct
    mov edi, 0xF685485E; call emit_u32; call emit_je_op  # pop rsi (len) ; test rsi, rsi ; jz done
    mov r14, qword ptr [rip + g_code_len]; call emit_zero32
    mov esi, r13d; mov edi, 7; call cg_emit_lea_rbp # rdi = &temp_slot
    mov edi, 0x8778948; call emit_u32  # mov [rdi+8], rsi
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_vec_elem
    mov r15d, eax
    mov edi, r15d; call ty_agg_size
    test eax, eax
    jnz 1f
    mov edi, r15d; call ty_elem_stride
1:  mov r15d, eax; call emit_mov_edx_op; mov edi, r15d; call emit_u32 # mov edx, elem_size
    mov edi, HELPER_VEC_GROW; call cg_helper_direct
    mov rax, qword ptr [rip + g_code_len]; sub rax, r14; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]; mov dword ptr [rcx + r14], eax
    mov esi, r13d; xor edi, edi; call cg_emit_lea_rbp # rax = &temp_slot
    jmp .Lce_ret
.Lcc_os_arg:
    mov r14d, HELPER_OS_ARG
    jmp .Lcc_fo_1arg_sret
.Lcc_os_arg_str:
    call cg_expr_a
    movabs rdi, 0x4810EC8348C78948; call emit_u64; mov edi, 0xE689; call emit_u16
    mov edi, HELPER_OS_ARG; call cg_helper_direct
    movabs rdi, 0x3C83480824448B48; call emit_u64; mov edi, 0x7750024; call emit_u32
    lea rdi, [rip + .Lcg_empty_cstr]; xor esi, esi; call add_rodata_cstr
    mov r13d, eax
    mov edi, 0x58D48; call emit_u32; xor edi, edi; call emit_u24
    mov rdi, qword ptr [rip + g_code_len]; sub rdi, 4
    mov esi, PATCH_RODATA; mov edx, r13d; call patch_add_plain
    mov edi, 0x10C48348; call emit_u32
    jmp .Lce_ret

# Persistent Linux file descriptors. Templates have only local branches;
# copying them inline needs no relocation or runtime allocation.
.Lcc_stream_open:
    call cg_expr_a_to_rdi  # mov rdi, rax
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcc_so_fbsd
    mov r14d, 0x80000                       # Linux O_RDONLY | O_CLOEXEC
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_OPEN_READ; je 1f
    mov r14d, 0x80241                       # Linux O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_OPEN_WRITE; je 1f
    mov r14d, 0x80441                       # Linux O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC
1:  mov edi, 0xBE; call emit_op_r14 # mov esi, flags
    lea rdi, [rip + .Lstream_open]; mov esi, .Lstream_open_end - .Lstream_open
    call emit_bytes
    jmp .Lce_ret
.Lcc_so_fbsd:
    mov r14d, 0x100000                      # FreeBSD O_RDONLY | O_CLOEXEC
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_OPEN_READ; je 2f
    mov r14d, 0x100601                      # FreeBSD O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_OPEN_WRITE; je 2f
    mov r14d, 0x100209                      # FreeBSD O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC
2:  mov edi, 0xBE; call emit_op_r14
    lea rdi, [rip + .Lfbsd_stream_open]; mov esi, .Lfbsd_stream_open_end - .Lfbsd_stream_open
    call emit_bytes
    jmp .Lce_ret

.Lcc_stream_close:
    call cg_expr_a
    lea rdi, [rip + .Lstream_close]; mov esi, .Lstream_close_end - .Lstream_close
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 1f
    lea rdi, [rip + .Lfbsd_stream_close]; mov esi, .Lfbsd_stream_close_end - .Lfbsd_stream_close
1:  call emit_bytes
    jmp .Lce_ret

.Lcc_stream_io:
    call cg_first_arg_push  # push fd
    call .Lcc_next_arg_r13
    mov r14, r13                            # named buffer
    call .Lcc_next_arg_r13
    call cg_expr_r13_push  # push offset
    call .Lcc_next_arg_r13
    mov rdi, r13; call cg_expr_push # count ; push count
    # Scalar argument calls can resize a Vec. Load its current storage only
    # after those calls, so bounds and pointer describe the same live buffer.
    mov rdi, r14; call .Lcc_push_u8buf      # push ptr, capacity
    mov edi, 0xB841; call emit_u16  # mov r8d, syscall
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcc_sio_fbsd
    xor edi, edi
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_READ; je 1f
    mov edi, 1
1:  call emit_u32
    lea rdi, [rip + .Lstream_io]; mov esi, .Lstream_io_end - .Lstream_io
    call emit_bytes
    jmp .Lce_ret
.Lcc_sio_fbsd:
    mov edi, 3                              # FreeBSD SYS_read
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_READ; je 2f
    mov edi, 4                              # FreeBSD SYS_write
2:  call emit_u32
    lea rdi, [rip + .Lfbsd_stream_io]; mov esi, .Lfbsd_stream_io_end - .Lfbsd_stream_io
    call emit_bytes
    jmp .Lce_ret

.Lcc_fs_read_bytes:
    call cg_first_arg_push
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf
    mov edi, 0x5F5E5A; call emit_u24
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_RECV_BYTES
    je .Lcc_net_recv_bytes
    mov edi, 0xC931; call emit_u16
    mov edi, HELPER_FS_RAW_IO; call cg_helper_direct
    jmp .Lce_ret

# Receive into the caller's mutable buffer. No trailing NUL or ring slot.
.Lcc_net_recv_bytes:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcc_win_socket_bytes
    lea rdi, [rip + .Llin_rvb]
    mov esi, .Llin_rvb_end - .Llin_rvb
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 21f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 2f
    lea rdi, [rip + .Lfbsd_rvb]
    mov esi, .Lfbsd_rvb_end - .Lfbsd_rvb
    jmp 2f
21: lea rdi, [rip + .Lmac_rvb]
    mov esi, .Lmac_rvb_end - .Lmac_rvb
2:  call emit_bytes
    jmp .Lce_ret
# WinSock send and recv share the buffer, length and flags ABI.
.Lcc_win_socket_bytes:
    or qword ptr [rip + g_used_helpers2], HBIT2_NET_RECV_BYTES
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lwin_rvb]
    mov esi, .Lwin_rvb_end - .Lwin_rvb
    call emit_bytes
    lea edi, [r13 + .Lwin_rvb_recv - .Lwin_rvb - 4]
    mov edx, WIN_IAT_RECV
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_SEND_BYTES
    jne 1f
    mov edx, WIN_IAT_SEND
1:  mov esi, PATCH_IAT; call patch_add_plain
    jmp .Lce_ret

.Lcc_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lcc_fs_write_exec:
    mov r15d, 0755
1:  call cg_first_arg_push
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf
    call .Lcc_next_arg_r13
    mov rdi, r13; call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_REPLACE_BYTES
    jne 1f
    mov edi, 0x58C28948; call emit_u32  # mov rdx, rax (count); pop rax (capacity)
    mov edi, 0x5F5E; call emit_u16      # pop rsi (buffer); pop rdi (path)
    lea rdi, [rip + .Lstream_replace]
    mov esi, .Lstream_replace_end - .Lstream_replace
    call emit_bytes
    jmp .Lce_ret
1:  movabs rdi, 0x5AC0310279C08548; call emit_u64
    movabs rdi, 0x5ED0420F48D03948; call emit_u64
    mov edi, 7; call emit_pop_hw
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_SEND_BYTES
    je .Lcc_net_send_bytes
    call emit_mov_ecx_op; mov edi, r15d; call emit_u32
    mov edi, HELPER_FS_RAW_IO; call cg_helper_direct
    jmp .Lce_ret

.Lcc_net_send_bytes:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcc_win_socket_bytes
    lea rdi, [rip + .Llin_snb]
    mov esi, .Llin_snb_end - .Llin_snb
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 21f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 2f
    lea rdi, [rip + .Lfbsd_snb]
    mov esi, .Lfbsd_snb_end - .Lfbsd_snb
    jmp 2f
21: lea rdi, [rip + .Lmac_snb]
    mov esi, .Lmac_snb_end - .Lmac_snb
2:  call emit_bytes
    jmp .Lce_ret

.Lcc_net_copy_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf      # push dst_ptr, dst_cap
    call .Lcc_next_arg_r13
    call cg_expr_r13_push  # push dstOff
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push src_ptr, src_cap
    call .Lcc_next_arg_r13
    mov rdi, r13; call cg_emit_expr
    movabs rdi, 0x5E5A595841C18949; call emit_u64  # mov r9, rax (len) ; pop r8 (src_cap) ; pop rcx (src_ptr) ; pop rdx (dstOff) ; pop rsi (dst_cap)
    mov edi, 7; call emit_pop_hw                                                          # pop rdi (dst_ptr)
    mov edi, HELPER_NET_COPY_BYTES; mov esi, HBIT2_NET_COPY_BYTES; call emit_call_helper2
    jmp .Lce_ret

.Lcc_net_copy_range:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf      # push dst_ptr, dst_cap
    call .Lcc_next_arg_r13
    call cg_expr_r13_push                   # push dstOff
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push src_ptr, src_cap
    call .Lcc_next_arg_r13
    call cg_expr_r13_push                   # push srcOff
    call .Lcc_next_arg_r13
    mov rdi, r13; call cg_emit_expr         # rax = len
    lea rdi, [rip + .Lx64_net_cr]
    mov esi, .Lx64_net_cr_end - .Lx64_net_cr
    call emit_bytes
    mov rdi, r12; call cg_set_loc
    mov edi, 0x75; mov esi, TRAP_INDEX; call cg_emit_skip_trap  # jnz ok; else trap
    mov edi, HELPER_NET_COPY_BYTES; mov esi, HBIT2_NET_COPY_BYTES; call emit_call_helper2
    jmp .Lce_ret

.Lcc_net_find_hdr:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf      # push buf_ptr, buf_cap
    call .Lcc_next_arg_r13
    call cg_expr_r13_push  # push start
    call .Lcc_next_arg_r13
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x5AC18948; call emit_u32; mov edi, 0x5F5E; call emit_u16  # mov rcx, rax (limit) ; pop rdx (start) ; pop rsi (buf_cap) ; pop rdi (buf_ptr)
    mov edi, HELPER_NET_FIND_HDR; mov esi, HBIT2_NET_FIND_HDR; call emit_call_helper2
    jmp .Lce_ret

.Lcc_net_udp_recv_from:
    call cg_first_arg_push  # push fd
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push buf_ptr, buf_cap
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push peer_ptr, peer_cap
    mov edi, 0x58415941; call emit_u32; mov edi, 0x5F5E5A; call emit_u24  # pop r9 (peer_cap) ; pop r8 (peer_ptr) ; pop rdx (buf_cap) ; pop rsi (buf_ptr) ; pop rdi (fd)
    lea rdi, [rip + .Llin_urf]
    mov esi, .Llin_urf_end - .Llin_urf
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 21f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 2f
    lea rdi, [rip + .Lfbsd_urf]
    mov esi, .Lfbsd_urf_end - .Lfbsd_urf
    jmp 2f
21: lea rdi, [rip + .Lmac_urf]
    mov esi, .Lmac_urf_end - .Lmac_urf
2:  call emit_bytes
    jmp .Lce_ret

.Lcc_net_udp_send_bytes:
    call cg_first_arg_push  # push fd
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push buf_ptr, buf_cap
    call .Lcc_next_arg_r13
    call cg_expr_r13_push  # push req_len
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push peer_ptr, peer_cap
    movabs rdi, 0x5F5E5A5858415941; call emit_u64  # pop r9 (peer_cap) ; pop r8 (peer_ptr) ; pop rax (req_len) ; pop rdx (buf_cap) ; pop rsi (buf_ptr) ; pop rdi (fd)
    lea rdi, [rip + .Llin_usb]
    mov esi, .Llin_usb_end - .Llin_usb
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 21f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 2f
    lea rdi, [rip + .Lfbsd_usb]
    mov esi, .Lfbsd_usb_end - .Lfbsd_usb
    jmp 2f
21: lea rdi, [rip + .Lmac_usb]
    mov esi, .Lmac_usb_end - .Lmac_usb
2:  call emit_bytes
    jmp .Lce_ret

.Lcc_net_udp_recv_batch:
    call cg_first_arg_push  # push fd
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push bufs_ptr, bufs_cap
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push peers_ptr, peers_cap
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push lens_ptr, lens_cap
    call .Lcc_next_arg_r13
    mov rdi, r13; call cg_emit_expr         # rax = stride
    lea rdi, [rip + .Lx64_urb_pre]
    mov esi, .Lx64_urb_pre_end - .Lx64_urb_pre
    call emit_bytes
    mov edi, HELPER_NET_UDP_BATCH; mov esi, HBIT2_NET_UDP_BATCH; call emit_call_helper2
    jmp .Lce_ret

.Lcc_net_udp_send_batch:
    call cg_first_arg_push  # push fd
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push bufs_ptr, bufs_cap
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push peers_ptr, peers_cap
    call .Lcc_next_arg_r13
    mov rdi, r13; call .Lcc_push_u8buf      # push lens_ptr, lens_cap
    call .Lcc_next_arg_r13
    call cg_expr_r13_push  # push req_count
    call .Lcc_next_arg_r13
    mov rdi, r13; call cg_emit_expr         # rax = stride
    lea rdi, [rip + .Lx64_usb_pre]
    mov esi, .Lx64_usb_pre_end - .Lx64_usb_pre
    call emit_bytes
    mov edi, HELPER_NET_UDP_BATCH; mov esi, HBIT2_NET_UDP_BATCH; call emit_call_helper2
    jmp .Lce_ret

.Lcc_net_read_u16le:
    lea r14, [rip + .Lx64_ru16le]
    mov r15d, .Lx64_ru16le_end - .Lx64_ru16le
    jmp .Lcc_net_read_be
.Lcc_net_read_u16be:
    lea r14, [rip + .Lx64_ru16be]
    mov r15d, .Lx64_ru16be_end - .Lx64_ru16be
    jmp .Lcc_net_read_be
.Lcc_net_read_u32le:
    lea r14, [rip + .Lx64_ru32le]
    mov r15d, .Lx64_ru32le_end - .Lx64_ru32le
    jmp .Lcc_net_read_be
.Lcc_net_read_u32be:
    lea r14, [rip + .Lx64_ru32be]
    mov r15d, .Lx64_ru32be_end - .Lx64_ru32be
    jmp .Lcc_net_read_be
.Lcc_net_read_u64le:
    lea r14, [rip + .Lx64_ru64le]
    mov r15d, .Lx64_ru64le_end - .Lx64_ru64le
    jmp .Lcc_net_read_be
.Lcc_net_read_u64be:
    lea r14, [rip + .Lx64_ru64be]
    mov r15d, .Lx64_ru64be_end - .Lx64_ru64be
.Lcc_net_read_be:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf
    call .Lcc_next_arg_r13
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x5EC28948; call emit_u32; mov edi, 7; call emit_pop_hw  # mov rdx, rax (off) ; pop rsi (cap) ; pop rdi (ptr)
    mov rdi, r14; mov esi, r15d; call emit_bytes
    jmp .Lce_ret

.Lcc_net_write_u16le:
    mov r14d, 2; xor r15d, r15d
    jmp .Lcc_net_write_be
.Lcc_net_write_u16be:
    mov r14d, 2; mov r15d, 1
    jmp .Lcc_net_write_be
.Lcc_net_write_u32le:
    mov r14d, 4; xor r15d, r15d
    jmp .Lcc_net_write_be
.Lcc_net_write_u32be:
    mov r14d, 4; mov r15d, 1
    jmp .Lcc_net_write_be
.Lcc_net_write_u64le:
    mov r14d, 8; xor r15d, r15d
    jmp .Lcc_net_write_be
.Lcc_net_write_u64be:
    mov r14d, 8; mov r15d, 1
.Lcc_net_write_be:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf
    call .Lcc_next_arg_r13
    call cg_expr_r13_push  # push off
    call .Lcc_next_arg_r13
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x5AC18948; call emit_u32; mov edi, 0x5F5E; call emit_u16  # mov rcx, rax (val) ; pop rdx (off) ; pop rsi (cap) ; pop rdi (ptr)
    mov rdi, r12; call cg_set_loc
    # Trap on out-of-bounds offset instead of silently skipping the write (#734)
    mov edi, r14d; shl edi, 24; or edi, 0x00FE8348 # cmp rsi, width (2/4/8)
    call emit_u32
    push qword ptr [rip + g_code_len]
    mov edi, 0xF18948; call emit_u24        # trap prefix: mov rcx, rsi (length = cap)
    mov edi, 0x73; mov esi, TRAP_INDEX; pop rdx; call cg_emit_skip_trap_px
    mov edi, r14d; neg edi; shl edi, 24; or edi, 0x004E8D4C # lea r9, [rsi - width]
    call emit_u32
    mov edi, 0xCA394C; call emit_u24        # cmp rdx, r9
    push qword ptr [rip + g_code_len]
    mov edi, 0xF18948; call emit_u24        # trap prefix: mov rcx, rsi (length = cap)
    mov edi, 0x76; mov esi, TRAP_INDEX; pop rdx; call cg_emit_skip_trap_px
    cmp r14d, 2; je 4f
    cmp r14d, 8; je 3f
    test r15d, r15d; jz 11f
    mov edi, 0xC90F; call emit_u16          # bswap ecx
11: mov edi, 0x170C89; call emit_u24        # mov dword ptr [rdi + rdx], ecx
    jmp .Lce_ret
3:  test r15d, r15d; jz 12f
    mov edi, 0xC90F48; call emit_u24        # bswap rcx
12: mov edi, 0x170C8948; call emit_u32      # mov qword ptr [rdi + rdx], rcx
    jmp .Lce_ret
4:  test r15d, r15d; jz 13f
    mov edi, 0xCD86; call emit_u16          # xchg cl, ch
13: mov edi, 0x170C8966; call emit_u32      # mov word ptr [rdi + rdx], cx
    jmp .Lce_ret

.Lcc_next_arg_r13:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    ret

.Lcc_net_eq_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lcc_push_u8buf
    call .Lcc_next_arg_r13
    call cg_expr_r13_push  # push offA
    call .Lcc_next_arg_r13
    call cg_expr_r13_push  # push offB
    call .Lcc_next_arg_r13
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x59C08949; call emit_u32; mov edi, 0x5F5E5A; call emit_u24  # mov r8, rax (len) ; pop rcx (offB) ; pop rdx (offA) ; pop rsi (cap) ; pop rdi (ptr)
    mov edi, HELPER_NET_EQ_BYTES; mov esi, HBIT2_NET_EQ_BYTES; call emit_call_helper2
    jmp .Lce_ret

.Lcc_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SLICE_EXPR
    je .Lpub_subslice
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IDENT
    jne .Lpub_vec_expr
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_ARRAY_BASE; jae .Lpub_arr
    cmp edx, TY_SLICE_BASE; jae .Lpub_slice
    mov edi, ebx; call cg_var_type
    test eax, VMETA_BYREF; jnz 1f
    mov edi, ebx; call cg_get_var_loc; mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp 2f
1:  mov edi, ebx; call cg_load_var_rax
2:  mov edi, 0x70FF30FF; call emit_u32; mov edi, 0x8; call emit_u8
    pop r12; pop rbx; ret
.Lpub_vec_expr:
    call cg_emit_expr
    jmp 2b
.Lpub_subslice:
    call cg_emit_subslice_push
    pop r12; pop rbx; ret
.Lpub_arr:
    shr ecx, 16
    mov r12d, ecx
    mov edi, ebx; call cg_get_var_loc; mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    call emit_push_rax
    mov edi, 0xB8; call emit_u8; mov edi, r12d; call emit_u32
    call emit_push_rax
    pop r12; pop rbx; ret
.Lpub_slice:
    mov edi, ebx; call cg_load_var_rax; call emit_push_rax
    lea edi, [ebx + 1]; call cg_load_var_rax; call emit_push_rax
    pop r12; pop rbx; ret
.Lcc_os_env:
    mov r14d, HELPER_OS_ENV
.Lcc_fo_1arg_sret:
    call cg_expr_a_to_rdi  # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rsi  # rsi = &out_slot
    cmp r14d, HELPER_FS_READ_FILE
    jne 2f
    mov eax, dword ptr [r12 + NODE_OFF_D]
    cmp eax, CG_MAX_VARS; jae 1f
    mov rcx, qword ptr [rip + cg_read_buf]
    mov esi, dword ptr [rcx + rax * 4]
    test esi, esi; jns 1f
    mov edi, 2; call cg_emit_lea_rbp         # rdx = &local buffer state
    # The address can stay the same while the first NUL changes.
    call cg_clear_str_cache
    jmp 2f
1:  mov edi, 0xD231; call emit_u16  # xor edx, edx
2:
    mov edi, r14d; call cg_helper_direct
    jmp .Lce_ret

.Lcc_fs_write_file:
    call cg_first_arg_push  # push path
    call .Lcc_next_arg_r13
    mov r14, r13
    mov rdi, r14
    call cg_emit_expr
    mov rdi, r14; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    call cg_known_cstr_len
    test eax, eax
    js .Lcc_wf_scan
    mov r14d, eax
    mov edi, 0xB9C68948; call emit_u32  # mov rsi, rax (data)
    mov edi, r14d; call emit_u32                    # mov ecx, literal byte length
    jmp .Lcc_wf_ready
.Lcc_wf_scan:
    mov edi, 7; call cg_rax_take                    # mov rdi, rax
    xor esi, esi
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_IDENT; jne 1f
    mov eax, dword ptr [r14 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 1f
    mov rcx, qword ptr [rip + cg_local_len]
    mov esi, dword ptr [rcx + rax * 4]
1:  call cg_emit_str_length_at
    mov edi, 0x48C18948; call emit_u32; mov edi, 0xFE89; call emit_u16  # mov rcx, rax ; mov rsi, rdi
.Lcc_wf_ready:
    mov edi, 7; call emit_pop_hw                     # pop rdi (path)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rdx  # rdx = &out_slot
    mov edi, HELPER_FS_WRITE_FILE; call cg_helper_direct
    jmp .Lce_ret

.Lcc_fs_exists:
    mov r14d, HELPER_FS_EXISTS
    jmp .Lcc_fo_1arg_plain
.Lcc_os_exit:
    mov r14d, HELPER_OS_EXIT
.Lcc_fo_1arg_plain:
    call cg_expr_a_to_rdi  # mov rdi, rax
    mov edi, r14d; call cg_helper_direct
    jmp .Lce_ret

.Lcc_os_argc:
    mov edi, HELPER_OS_ARGC; call cg_helper_direct
    jmp .Lce_ret

.Lcc_os_now_ms:
    mov edi, HELPER_OS_NOW_MS; call cg_helper_direct
    jmp .Lce_ret

