# compiler/backend/arm64/modules/builtins_fs_os_netio.inc — Builtins: fs, os & net raw byte/UDP I/O
# --- Built-in "fs" and "os" call emitters (ARM64) ---
.Lac_fs_read_file:
    mov r14d, HELPER_FS_READ_FILE; jmp .Lac_fo_1arg_sret
.Lac_fs_remove:
    mov r14d, HELPER_FS_REMOVE;    jmp .Lac_fo_1arg_sret
.Lac_fs_read_line:
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &out_opt
    mov edi, HELPER_FS_READ_LINE; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret
.Lac_vec_new:
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &temp_slot
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &temp_slot
    jmp .Lae_ret
.Lac_vec_zeroed:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr # x0 = len
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A80B3E0; call a64_emit32    # csel x0, xzr, x0, lt (clamp < 0 to 0)
    call a64_push_x0                        # save len on stack
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, 1; call a64_pop                # x1 = len
    mov edi, 1; call a64_emit_cbz_ph; mov r13, rax # cbz x1, done
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &temp_slot
    mov edi, 0xF9000401; call a64_emit32    # str x1, [x0, #8] (sets len AND signals zero-fill if vcache hit)
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_vec_elem
    mov r14d, eax
    mov edi, r14d; call ty_agg_size
    test eax, eax
    jnz 1f
    mov edi, r14d; call ty_elem_stride
1:  mov esi, eax
    mov edi, 2; call a64_mov_imm64          # x2 = elem_size
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &temp_slot
    jmp .Lae_ret
.Lac_os_arg:
    mov r14d, HELPER_OS_ARG;       jmp .Lac_fo_1arg_sret
.Lac_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 0xD10043FF; call a64_emit32    # sub sp, sp, #16
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, HELPER_OS_ARG; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp, #0]
    mov edi, 0xF94007E0; call a64_emit32    # ldr x0, [sp, #8]
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, 9; call a64_emit_cbnz_ph; mov r13, rax
    lea rdi, [rip + .La64_empty_s]; xor esi, esi; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    jmp .Lae_ret

.Lac_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr        # x0 = path / fd
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0 (preserved by .Lac_load_u8buf_x0_x1!)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lac_load_u8buf_x0_x1              # x0 = ptr, x1 = cap (zero stack pushes/pops!)
    mov edi, 0xAA0103E2; call a64_emit32    # mov x2, x1 (cap)
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (ptr)
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3 (path / fd)
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_RECV_BYTES
    je .Lac_net_recv_bytes
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lac_fs_read_win
    # Direct inline open+read+close fast path on macOS/FreeBSD/Linux ARM64
    mov edi, 0xAA0103EB; call a64_emit32    # mov x11, x1 (buf)
    mov edi, 0xAA0203EC; call a64_emit32    # mov x12, x2 (cap)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 100f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 10f
100:
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (O_RDONLY)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 56; mov esi, 5; call a64_emit_syscall # BSD open / Darwin open_nocancel
    mov edi, 2; call a64_emit_bcond_ph; push rax # [1] b.cs err
    jmp 11f
10: mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (path)
    mov edi, 0x92800C60; call a64_emit32    # mov x0, #-100 (AT_FDCWD)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0 (O_RDONLY)
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800708; call a64_emit32    # mov x8, #56 (openat)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; push rax # [1] b.lt err
11: mov edi, 0xAA0003ED; call a64_emit32    # mov x13, x0 (fd)
    mov edi, 0xD280000E; call a64_emit32    # mov x14, #0 (total)
    mov edi, 12; call a64_emit_cbz_ph; mov r14, rax # cbz x12, close
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xAA0D03E0; call a64_emit32    # mov x0, x13 (fd)
    mov edi, 0x8B0E0161; call a64_emit32    # add x1, x11, x14
    mov edi, 0xCB0E0182; call a64_emit32    # sub x2, x12, x14
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A8EB00E; call a64_emit32    # csel x14, x0, x14, lt (return -errno or total)
    mov edi, 13; call a64_emit_bcond_ph; mov r15, rax # b.le close
    mov edi, 0x8B0001CE; call a64_emit32    # add x14, x14, x0
    mov edi, 0xEB0C01DF; call a64_emit32    # cmp x14, x12
    mov edi, 3; call a64_emit_bcond_ph      # b.lo rd_loop (not taken on single-shot read!)
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0D03E0; call a64_emit32    # mov x0, x13 (fd)
    mov edi, 57; mov esi, 6; call a64_emit_syscall # close / close_nocancel
16: mov edi, 0xAA0E03E0; call a64_emit32    # mov x0, x14 (return total)
    mov edi, 0x14000002; call a64_emit32    # b +8 (skip mov x0, #-1)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    jmp .Lae_ret
.Lac_fs_read_win:
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (read)
    mov edi, HELPER_FS_RAW_IO; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_net_recv_bytes:
    mov edi, 0xB5000062; call a64_emit32    # cbnz x2, check_fd
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 for empty buffers
    call a64_emit_b_ph; mov r13, rax
    mov edi, 0xD35FFC09; call a64_emit32    # lsr x9, x0, #31
    mov edi, 0xB4000069; call a64_emit32    # cbz x9, receive
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1 for invalid descriptors
    call a64_emit_b_ph; mov r14, rax
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked  # Linux read / BSD read (macOS upgrades to 396)
    mov rdi, r13; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov rdi, r14; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lac_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    # Fast zero-stack path when req_len is a compile-time integer literal!
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne 2f
    push qword ptr [rax + NODE_OFF_A]       # save const req_len
    mov rdi, r13; call a64_emit_expr        # x0 = path / fd
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov rdi, r14; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap
    pop rsi
    test rsi, rsi
    jns 3f
    xor esi, esi
3:  mov edi, 2; call a64_mov_imm64          # x2 = max(0, req_len)
    mov edi, 0xEB01005F; call a64_emit32    # cmp x2, x1
    mov edi, 0x9A813042; call a64_emit32    # csel x2, x2, x1, lo
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (ptr)
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3 (path / fd)
    jmp 4f
2:  mov rdi, r13; call a64_emit_expr; call a64_push_x0
    mov rdi, rbx; call a64_emit_expr        # x0 = req_len
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9FA000; call a64_emit32    # csel x0, x0, xzr, ge
    mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (preserved by .Lac_load_u8buf_x0_x1!)
    mov rdi, r14; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap
    mov edi, 0xEB01005F; call a64_emit32    # cmp x2, x1
    mov edi, 0x9A813042; call a64_emit32    # csel x2, x2, x1, lo
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (ptr)
    xor edi, edi; call a64_pop              # x0 = path / fd
4:  cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_SEND_BYTES
    je .Lac_net_send_bytes
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lac_fs_write_win
    # Direct inline open+write+close fast path on macOS/FreeBSD/Linux ARM64
    mov edi, 0xAA0103EB; call a64_emit32    # mov x11, x1 (buf)
    mov edi, 0xAA0203EC; call a64_emit32    # mov x12, x2 (len)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 200f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 20f
200:
    mov edi, 1; mov esi, 0x601; call a64_mov_imm64 # O_WRONLY|O_CREAT|O_TRUNC
    mov edi, 2; mov esi, r15d; call a64_mov_imm64  # mode (0644 or 0755)
    mov edi, 56; mov esi, 5; call a64_emit_syscall # BSD open / Darwin open_nocancel
    mov edi, 2; call a64_emit_bcond_ph; push rax # [1] b.cs err
    jmp 21f
20: mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (path)
    mov edi, 0x92800C60; call a64_emit32    # mov x0, #-100 (AT_FDCWD)
    mov edi, 2; mov esi, 0x241; call a64_mov_imm64
    mov edi, 3; mov esi, r15d; call a64_mov_imm64
    mov edi, 0xD2800708; call a64_emit32    # mov x8, #56 (openat)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; push rax # [1] b.lt err
21: mov edi, 0xAA0003ED; call a64_emit32    # mov x13, x0 (fd)
    mov edi, 0xD280000E; call a64_emit32    # mov x14, #0 (total)
    mov edi, 12; call a64_emit_cbz_ph; mov r14, rax # cbz x12, wr_close
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xAA0D03E0; call a64_emit32    # mov x0, x13 (fd)
    mov edi, 0x8B0E0161; call a64_emit32    # add x1, x11, x14
    mov edi, 0xCB0E0182; call a64_emit32    # sub x2, x12, x14
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 220f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 22f
220:
    mov edi, 64; mov esi, 4; call a64_emit_syscall # BSD write / Darwin write_nocancel
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax # b.cs wr_err
    jmp 23f
22: mov edi, 0xD2800808; call a64_emit32    # mov x8, #64 (write)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r15, rax # b.lt wr_err
23: mov edi, 0x8B0001CE; call a64_emit32    # add x14, x14, x0
    mov edi, 0xEB0C01DF; call a64_emit32    # cmp x14, x12
    mov edi, 3; call a64_emit_bcond_ph      # b.lo wr_loop
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0D03E0; call a64_emit32    # mov x0, x13 (fd)
    mov edi, 57; mov esi, 6; call a64_emit_syscall # close / close_nocancel
25: mov edi, 0xAA0E03E0; call a64_emit32    # mov x0, x14
    call a64_emit_b_ph; push rax            # [2] b done
    # wr_err: close fd then return -1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0D03E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall
27: pop r14                                 # [2] done b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1] open err
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret
.Lac_fs_write_win:
    mov edi, 3; mov esi, r15d; call a64_mov_imm64
    mov edi, HELPER_FS_RAW_IO; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_net_send_bytes:
    mov edi, 0xB5000062; call a64_emit32    # cbnz x2, check_fd
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 for empty write
    call a64_emit_b_ph; mov r13, rax
    mov edi, 0xD35FFC09; call a64_emit32    # lsr x9, x0, #31
    mov edi, 0xB4000069; call a64_emit32    # cbz x9, send
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1 for invalid fd
    call a64_emit_b_ph; mov r14, rax
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 10f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
    mov edi, 3; mov esi, 0x20000; call a64_mov_imm64 # FreeBSD MSG_NOSIGNAL
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
    mov edi, 206; mov esi, 133; call a64_emit_syscall_checked # FreeBSD sendto
    jmp 2f
10: mov edi, 3; mov esi, 0x4000; call a64_mov_imm64 # Linux MSG_NOSIGNAL
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
1:  mov edi, 206; mov esi, 4; call a64_emit_syscall_checked # Linux sendto / macOS write_nocancel
2:  mov rdi, r13; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov rdi, r14; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_copy_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # push dst_ptr, dst_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push dstOff
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push src_ptr, src_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = len
    mov edi, 0xAA0003E5; call a64_emit32    # mov x5, x0
    mov edi, 4; call a64_pop                # x4 = src_cap
    mov edi, 3; call a64_pop                # x3 = src_ptr
    mov edi, 2; call a64_pop                # x2 = dstOff
    mov edi, 1; call a64_pop                # x1 = dst_cap
    xor edi, edi; call a64_pop              # x0 = dst_ptr
    mov edi, HELPER_NET_COPY_BYTES; mov esi, HBIT2_NET_COPY_BYTES; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_net_find_hdr:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push start
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = limit
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov edi, 2; call a64_pop                # x2 = start
    mov edi, 1; call a64_pop                # x1 = buf_cap
    xor edi, edi; call a64_pop              # x0 = buf_ptr
    mov edi, HELPER_NET_FIND_HDR; mov esi, HBIT2_NET_FIND_HDR; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_net_udp_recv_from:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lac_push_u8buf                    # push peer_ptr, peer_cap
    mov edi, 5; call a64_pop                # x5 = peer_cap
    mov edi, 4; call a64_pop                # x4 = peer_ptr
    mov edi, 2; call a64_pop                # x2 = buf_cap
    mov edi, 1; call a64_pop                # x1 = buf_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    mov edi, 0xF10040BF; call a64_emit32    # cmp x5, #16
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs ok
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    call a64_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD10043FF; call a64_emit32    # sub sp, sp, #16
    mov edi, 0xD2800209; call a64_emit32    # mov x9, #16
    mov edi, 0xB90003E9; call a64_emit32    # str w9, [sp]
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (flags)
    mov edi, 0x910003E5; call a64_emit32    # mov x5, sp (&addrlen)
    mov edi, 207; mov esi, 29; call a64_emit_syscall_checked # recvfrom
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_udp_send_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push req_len
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lac_push_u8buf                    # push peer_ptr, peer_cap
    mov edi, 5; call a64_pop                # x5 = peer_cap
    mov edi, 4; call a64_pop                # x4 = peer_ptr
    mov edi, 3; call a64_pop                # x3 = req_len
    mov edi, 2; call a64_pop                # x2 = buf_cap
    mov edi, 1; call a64_pop                # x1 = buf_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    mov edi, 0xF10040BF; call a64_emit32    # cmp x5, #16
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs ok
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    call a64_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100007F; call a64_emit32    # cmp x3, #0
    mov edi, 0x9A9FA063; call a64_emit32    # csel x3, x3, xzr, ge
    mov edi, 0xEB02007F; call a64_emit32    # cmp x3, x2
    mov edi, 0x9A823062; call a64_emit32    # csel x2, x3, x2, lo (clamped len)
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 10f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
    mov edi, 3; mov esi, 0x20000; call a64_mov_imm64 # FreeBSD MSG_NOSIGNAL
    jmp 2f
10: mov edi, 3; mov esi, 0x4000; call a64_mov_imm64 # Linux MSG_NOSIGNAL
    jmp 2f
1:  mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
2:  mov edi, 0xD2800205; call a64_emit32    # mov x5, #16 (addrlen)
    mov edi, 206; mov esi, 133; call a64_emit_syscall_checked # sendto
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_udp_recv_batch:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push bufs_ptr, bufs_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push peers_ptr, peers_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push lens_ptr, lens_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = stride
    mov edi, 0xAA0003E5; call a64_emit32    # mov x5, x0 (stride)
    mov edi, 4; call a64_pop                # x4 = lens_cap
    mov edi, 3; call a64_pop                # x3 = lens_ptr
    mov edi, 10; call a64_pop               # x10 = peers_cap
    mov edi, 2; call a64_pop                # x2 = peers_ptr
    mov edi, 9; call a64_pop                # x9 = bufs_cap
    mov edi, 1; call a64_pop                # x1 = bufs_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    # Validate fd >= 0, stride > 0, clamp x4 = min(lens_cap, bufs_cap/stride, peers_cap>>4, 32)
    mov edi, 0xD35FFC0B; call a64_emit32    # lsr x11, x0, #31
    mov edi, 11; call a64_emit_cbnz_ph; mov r13, rax # cbnz x11, bad_fd
    mov edi, 0xF10000BF; call a64_emit32    # cmp x5, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r14, rax # b.le ret_zero
    mov edi, 0x9AC50929; call a64_emit32    # udiv x9, x9, x5 (bufs_cap / stride)
    mov edi, 0xD344FD4A; call a64_emit32    # lsr x10, x10, #4 (peers_cap / 16)
    mov edi, 0xEB09009F; call a64_emit32    # cmp x4, x9
    mov edi, 0x9A893084; call a64_emit32    # csel x4, x4, x9, lo
    mov edi, 0xEB0A009F; call a64_emit32    # cmp x4, x10
    mov edi, 0x9A8A3084; call a64_emit32    # csel x4, x4, x10, lo
    mov edi, 0xD280040B; call a64_emit32    # mov x11, #32
    mov edi, 0xF100809F; call a64_emit32    # cmp x4, #32
    mov edi, 0x9A8B3084; call a64_emit32    # csel x4, x4, x11, lo
    mov edi, 4; call a64_emit_cbz_ph; mov r15, rax # cbz x4, ret_zero
    mov edi, HELPER_NET_UDP_BATCH; mov esi, HBIT2_NET_UDP_BATCH; call a64_emit_bl_helper2
    call a64_emit_b_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    call a64_emit_b_ph; push rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    pop rax; mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop rax; mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_udp_send_batch:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push bufs_ptr, bufs_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push peers_ptr, peers_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call .Lac_push_u8buf      # push lens_ptr, lens_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push req_count
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = stride
    mov edi, 0xAA0003E5; call a64_emit32    # mov x5, x0 (stride)
    mov edi, 12; call a64_pop               # x12 = req_count
    mov edi, 4; call a64_pop                # x4 = lens_cap
    mov edi, 3; call a64_pop                # x3 = lens_ptr
    mov edi, 10; call a64_pop               # x10 = peers_cap
    mov edi, 2; call a64_pop                # x2 = peers_ptr
    mov edi, 9; call a64_pop                # x9 = bufs_cap
    mov edi, 1; call a64_pop                # x1 = bufs_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    mov edi, 0xD35FFC0B; call a64_emit32    # lsr x11, x0, #31
    mov edi, 11; call a64_emit_cbnz_ph; mov r13, rax # cbnz x11, bad_fd
    mov edi, 0xF10000BF; call a64_emit32    # cmp x5, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r14, rax # b.le ret_zero
    mov edi, 0xF100019F; call a64_emit32    # cmp x12, #0
    mov edi, 13; call a64_emit_bcond_ph; push rax # b.le ret_zero
    mov edi, 0xEB0C009F; call a64_emit32    # cmp x4, x12
    mov edi, 0x9A8C3084; call a64_emit32    # csel x4, x4, x12, lo
    mov edi, 0x9AC50929; call a64_emit32    # udiv x9, x9, x5
    mov edi, 0xD344FD4A; call a64_emit32    # lsr x10, x10, #4
    mov edi, 0xEB09009F; call a64_emit32    # cmp x4, x9
    mov edi, 0x9A893084; call a64_emit32    # csel x4, x4, x9, lo
    mov edi, 0xEB0A009F; call a64_emit32    # cmp x4, x10
    mov edi, 0x9A8A3084; call a64_emit32    # csel x4, x4, x10, lo
    mov edi, 0xD280040B; call a64_emit32    # mov x11, #32
    mov edi, 0xF100809F; call a64_emit32    # cmp x4, #32
    mov edi, 0x9A8B3084; call a64_emit32    # csel x4, x4, x11, lo
    mov edi, 4; call a64_emit_cbz_ph; mov r15, rax # cbz x4, ret_zero
    mov edi, 0xB2600000; call a64_emit32    # orr x0, x0, #0x100000000 (send flag)
    mov edi, HELPER_NET_UDP_BATCH; mov esi, HBIT2_NET_UDP_BATCH; call a64_emit_bl_helper2
    call a64_emit_b_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    call a64_emit_b_ph; push rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov rax, qword ptr [rsp + 16]; mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    pop rax; mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop rax; mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    add rsp, 8
    jmp .Lae_ret

.Lac_net_read_u32be:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 2f
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl 1f
    shl eax, 5; mov edi, 0xB8606800; or edi, eax; call a64_emit32 # ldr w0, [xRn, x0] (0 movs!)
    mov edi, 0x5AC00800; call a64_emit32    # rev w0, w0
    jmp .Lae_ret
1:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xB8626800; call a64_emit32    # ldr w0, [x0, x2]
    mov edi, 0x5AC00800; call a64_emit32    # rev w0, w0
    jmp .Lae_ret
2:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1 # x0 = buf_ptr, x1 = buf_cap (0 pushes!)
    mov edi, 0xF1001029; call a64_emit32    # subs x9, x1, #4
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax # b.lo oob
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax # b.hi oob
    mov edi, 0xB8626800; call a64_emit32    # ldr w0, [x0, x2]
    mov edi, 0x5AC00800; call a64_emit32    # rev w0, w0
    call a64_emit_b_ph; mov r15, rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_write_u32be:
    mov r13, qword ptr [r12 + NODE_OFF_A]   # buf node
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # off node
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT] # val node
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lac_wu32_dyn
    # Constant val: compile-time bswap32 + 0 stack pushes!
    mov rdi, r14; call a64_emit_expr        # x0 = off
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_A]
    bswap esi
    mov edi, 3; call a64_mov_imm64          # x3 = bswap32(val)
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 2f
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl 1f
    shl eax, 5; mov edi, 0xB8206803; or edi, eax; call a64_emit32 # str w3, [xRn, x0] (0 movs!)
    jmp .Lae_ret
1:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xB8226803; call a64_emit32    # str w3, [x0, x2]
    jmp .Lae_ret
2:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov edi, 0xF1001029; call a64_emit32    # subs x9, x1, #4
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xB8226803; call a64_emit32    # str w3, [x0, x2]
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    jmp .Lae_ret
.Lac_wu32_dyn:
    mov rdi, r14; call a64_emit_expr; call a64_push_x0 # push off
    mov rdi, r15; call a64_emit_expr        # x0 = val
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov edi, 2; call a64_pop                # x2 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 1f
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0x5AC00863; call a64_emit32    # rev w3, w3
    mov edi, 0xB8226803; call a64_emit32    # str w3, [x0, x2]
    jmp .Lae_ret
1:  mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov edi, 0xF1001029; call a64_emit32    # subs x9, x1, #4
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x5AC00863; call a64_emit32    # rev w3, w3
    mov edi, 0xB8226803; call a64_emit32    # str w3, [x0, x2]
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    jmp .Lae_ret

.Lac_net_read_u64be:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 2f
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl 1f
    shl eax, 5; mov edi, 0xF8606800; or edi, eax; call a64_emit32 # ldr x0, [xRn, x0] (0 movs!)
    mov edi, 0xDAC00C00; call a64_emit32    # rev x0, x0
    jmp .Lae_ret
1:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xF8626800; call a64_emit32    # ldr x0, [x0, x2]
    mov edi, 0xDAC00C00; call a64_emit32    # rev x0, x0
    jmp .Lae_ret
2:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap (0 pushes!)
    mov edi, 0xF1002029; call a64_emit32    # subs x9, x1, #8
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax # b.lo oob
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax # b.hi oob
    mov edi, 0xF8626800; call a64_emit32    # ldr x0, [x0, x2]
    mov edi, 0xDAC00C00; call a64_emit32    # rev x0, x0
    call a64_emit_b_ph; mov r15, rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    jmp .Lae_ret

.Lac_net_write_u64be:
    mov r13, qword ptr [r12 + NODE_OFF_A]   # buf node
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # off node
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT] # val node
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lac_wu64_dyn
    # Constant val: compile-time bswap64 + 0 stack pushes!
    mov rdi, r14; call a64_emit_expr        # x0 = off
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [rax + NODE_OFF_A]
    bswap rsi
    mov edi, 3; call a64_mov_imm64          # x3 = bswap64(val)
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 2f
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl 1f
    shl eax, 5; mov edi, 0xF8206803; or edi, eax; call a64_emit32 # str x3, [xRn, x0] (0 movs!)
    jmp .Lae_ret
1:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xF8226803; call a64_emit32    # str x3, [x0, x2]
    jmp .Lae_ret
2:  mov edi, 0xAA0003E2; call a64_emit32    # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov edi, 0xF1002029; call a64_emit32    # subs x9, x1, #8
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xF8226803; call a64_emit32    # str x3, [x0, x2]
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    jmp .Lae_ret
.Lac_wu64_dyn:
    mov rdi, r14; call a64_emit_expr; call a64_push_x0 # push off
    mov rdi, r15; call a64_emit_expr        # x0 = val
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov edi, 2; call a64_pop                # x2 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 1f
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, 0xDAC00C63; call a64_emit32    # rev x3, x3
    mov edi, 0xF8226803; call a64_emit32    # str x3, [x0, x2]
    jmp .Lae_ret
1:  mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov edi, 0xF1002029; call a64_emit32    # subs x9, x1, #8
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xEB09005F; call a64_emit32    # cmp x2, x9
    mov edi, 8; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xDAC00C63; call a64_emit32    # rev x3, x3
    mov edi, 0xF8226803; call a64_emit32    # str x3, [x0, x2]
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    jmp .Lae_ret

.Lac_net_eq_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push offA
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0 # push offB
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = len
    mov edi, 0xAA0003E4; call a64_emit32    # mov x4, x0 (len)
    mov edi, 3; call a64_pop                # x3 = offB
    mov edi, 2; call a64_pop                # x2 = offA
    mov edi, 1; call a64_pop                # x1 = buf_cap
    xor edi, edi; call a64_pop              # x0 = buf_ptr
    mov edi, HELPER_NET_EQ_BYTES; mov esi, HBIT2_NET_EQ_BYTES; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_ARRAY_BASE; jae .Lapub_arr
    cmp edx, TY_SLICE_BASE; jae .Lapub_slice
    # Vec<u8>
    mov edi, ebx; call a64_var_type
    test eax, VMETA_BYREF; jnz 1f
    mov edi, ebx; xor esi, esi; call a64_lea_var; jmp 2f
1:  mov edi, ebx; xor esi, esi; call a64_load_var
2:  mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0
    mov edi, 0xF9400120; call a64_emit32; call a64_push_x0 # [x9+0]
    mov edi, 0xF9400520; call a64_emit32; call a64_push_x0 # [x9+8]
    pop r12; pop rbx; ret

# Zero-push buffer loader: loads buf_ptr -> x0 and buf_cap -> x1 without clobbering x2/x3!
.Lac_load_u8buf_x0_x1:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_ARRAY_BASE; jae .Lalub_arr
    cmp edx, TY_SLICE_BASE; jae .Lalub_slice
    # Vec<u8>
    mov edi, ebx; call a64_var_type
    test eax, VMETA_BYREF; jnz 1f
    mov edi, ebx; mov esi, 9; call a64_lea_var; jmp 2f
1:  mov edi, ebx; mov esi, 9; call a64_load_var
2:  mov edi, 0xF9400120; call a64_emit32    # ldr x0, [x9, #0]
    mov edi, 0xF9400521; call a64_emit32    # ldr x1, [x9, #8]
    pop r12; pop rbx; ret
.Lalub_arr:
    push rcx
    mov edi, ebx; xor esi, esi; call a64_lea_var # x0 = &arr
    pop rcx; shr ecx, 16
    mov edi, 1; mov esi, ecx; call a64_mov_imm64 # x1 = cap
    pop r12; pop rbx; ret
.Lalub_slice:
    mov edi, ebx; xor esi, esi; call a64_load_var # x0 = ptr
    lea edi, [ebx + 1]; mov esi, 1; call a64_load_var # x1 = len
    pop r12; pop rbx; ret

# Return slice base register (1..30) if buf is a register-allocated slice, else -1
.Lac_try_slice_reg:
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_SLICE_BASE; jb 9f
    cmp edx, TY_ARRAY_BASE; jae 9f
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp edx, A64_MAX_VARS; jae 9f
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rdx * 4]
    cmp eax, 1; jl 9f
    cmp eax, 31; jge 9f
    ret
9:  mov eax, -1
    ret

# Load ONLY buf_ptr -> x0 (for --fast unchecked paths; skips unused cap load!)
.Lac_load_u8buf_ptr_x0:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_ARRAY_BASE; jae 3f
    cmp edx, TY_SLICE_BASE; jae 4f
    mov edi, ebx; call a64_var_type
    test eax, VMETA_BYREF; jnz 1f
    mov edi, ebx; mov esi, 9; call a64_lea_var; jmp 2f
1:  mov edi, ebx; mov esi, 9; call a64_load_var
2:  mov edi, 0xF9400120; call a64_emit32    # ldr x0, [x9, #0]
    pop r12; pop rbx; ret
3:  mov edi, ebx; xor esi, esi; call a64_lea_var
    pop r12; pop rbx; ret
4:  mov edi, ebx; xor esi, esi; call a64_load_var
    pop r12; pop rbx; ret
.Lapub_arr:
    push rcx
    mov edi, ebx; xor esi, esi; call a64_lea_var; call a64_push_x0
    pop rcx; shr ecx, 16
    xor edi, edi; mov esi, ecx; call a64_mov_imm64; call a64_push_x0
    pop r12; pop rbx; ret
.Lapub_slice:
    mov edi, ebx; xor esi, esi; call a64_load_var; call a64_push_x0
    lea edi, [ebx + 1]; xor esi, esi; call a64_load_var; call a64_push_x0
    pop r12; pop rbx; ret
.Lac_os_env:
    mov r14d, HELPER_OS_ENV
.Lac_fo_1arg_sret:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a64_lea_var   # x1 = &out_slot
    mov edi, r14d; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_fs_write_file:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr; call a64_push_x0                    # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32                                  # mov x1, x0 (data)
    xor edi, edi; call a64_pop                                            # pop x0 (path)
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call a64_lea_var   # x2 = &out_slot
    mov edi, HELPER_FS_WRITE_FILE; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_fs_exists:
    mov r14d, HELPER_FS_EXISTS; jmp .Lac_fo_1arg_plain
.Lac_os_exit:
    mov r14d, HELPER_OS_EXIT
.Lac_fo_1arg_plain:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, r14d; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_os_argc:
    mov edi, HELPER_OS_ARGC; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_os_now_ms:
    mov edi, HELPER_OS_NOW_MS; xor esi, esi; call a64_emit_bl_helper
    jmp .Lae_ret

