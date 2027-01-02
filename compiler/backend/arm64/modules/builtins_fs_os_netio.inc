# compiler/backend/arm64/modules/builtins_fs_os_netio.inc — Builtins: fs, os & net raw byte/UDP I/O
.macro A64_NEXT_ARG dst, src
    mov rax, \src
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd \dst, dword ptr [rax + NODE_OFF_NEXT]
.endm

# --- Built-in "fs" and "os" call emitters (ARM64) ---
.Lac_fs_read_file:
    mov r14d, HELPER_FS_READ_FILE; jmp .Lac_fo_1arg_sret
.Lac_fs_remove:
    mov r14d, HELPER_FS_REMOVE;    jmp .Lac_fo_1arg_sret
.Lac_fs_read_line:
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &out_opt
    mov edi, HELPER_FS_READ_LINE; call a64_helper_direct
    jmp .Lae_ret
.Lac_vec_new:
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &temp_slot
    mov edi, HELPER_VEC_FREE; call a64_helper_direct
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &temp_slot
    jmp .Lae_ret
.Lac_vec_zeroed:
    call a64_expr_a # x0 = len
    WORD_PAIR 0xF100001F, 0x9A80B3E0  # cmp x0, #0 ; csel x0, xzr, x0, lt (clamp < 0 to 0)
    call a64_push_x0                        # save len on stack
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var
    mov edi, HELPER_VEC_FREE; call a64_helper_direct
    call a64_pop_x1                # x1 = len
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
    mov edi, HELPER_VEC_GROW; call a64_helper_direct
    mov edi, r13d; call a64_patch_b19_here
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var # x0 = &temp_slot
    jmp .Lae_ret
.Lac_os_arg:
    mov r14d, HELPER_OS_ARG;       jmp .Lac_fo_1arg_sret
.Lac_os_arg_str:
    call a64_expr_a
    WORD_PAIR 0xD10043FF, 0x910003E1  # sub sp, sp, #16 ; mov x1, sp
    mov edi, HELPER_OS_ARG; call a64_helper_direct
    WORD_PAIR 0xF94003E9, 0xF94007E0  # ldr x9, [sp, #0] ; ldr x0, [sp, #8]
    mov edi, 0x910043FF; call a64_word_cbnz_x9  # add sp, sp, #16
    mov r13, rax
    lea rdi, [rip + .La64_empty_s]; xor esi, esi; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata
    mov edi, r13d; call a64_patch_b19_here
    jmp .Lae_ret

.Lac_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr        # x0 = path / fd
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0 (preserved by .Lac_load_u8buf_x0_x1!)
    A64_NEXT_ARG rdi, r13
    call .Lac_load_u8buf_x0_x1              # x0 = ptr, x1 = cap (zero stack pushes/pops!)
    WORD_PAIR 0xAA0103E2, 0xAA0003E1  # mov x2, x1 (cap) ; mov x1, x0 (ptr)
    mov edi, 0xAA0303E0; call a64_emit32  # mov x0, x3 (path / fd)
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_RECV_BYTES
    je .Lac_net_recv_bytes
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lac_fs_read_win
    # Direct inline open+read+close fast path on macOS/FreeBSD/Linux ARM64 (#732: exact -errno)
    WORDS
    .long 0xAA0003EA         # mov x10, x0 (path, preserved for EINTR retry)
    .long 0xAA0103EB         # mov x11, x1 (buf)
    .long 0xAA0203EC         # mov x12, x2 (cap)
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]   # open_retry:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 100f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 10f
100:
    WORDS
    .long 0xAA0A03E0         # mov x0, x10 (path)
    .long 0xD2800001         # mov x1, #0 (O_RDONLY)
    .long 0xD2800002         # mov x2, #0
    WORDS_END
    mov edi, 56; mov esi, 5; call a64_emit_syscall_checked # BSD open / Darwin open_nocancel -> -errno on err
    jmp 11f
10:
    WORDS
    .long 0x92800C60         # mov x0, #-100 (AT_FDCWD)
    .long 0xAA0A03E1         # mov x1, x10 (path)
    .long 0xD2800002         # mov x2, #0 (O_RDONLY)
    .long 0xD2800003         # mov x3, #0
    .long 0xD2800708         # mov x8, #56 (openat)
    .long 0xD4000001         # svc #0
    WORDS_END
11:
    mov edi, 0xB100101F; call a64_word_b_eq # cmn x0, #4 (-EINTR) ; b.eq open_retry
    call a64_patch_b19_r13
    mov edi, 0xF100001F; call a64_word_b_lt # cmp x0, #0 ; b.lt done (returns exact -errno)
    push rax                                # [1] open_err -> done
    WORD_PAIR 0xAA0003ED, 0xD280000E        # mov x13, x0 (fd) ; mov x14, #0 (total)
    call a64_cbz_x12; mov r14, rax          # cbz x12, rd_close
    mov r13, qword ptr [rip + g_code_len]   # rd_loop:
    WORD_PAIR 0xAA0D03E0, 0x8B0E0161        # mov x0, x13 (fd) ; add x1, x11, x14
    mov edi, 0xCB0E0182; call a64_emit32    # sub x2, x12, x14
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 120f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 12f
120:
    # #217: Darwin rejects read() > 0x7fffffff with EINVAL; cap each chunk to 0x7ffff000
    WORDS
    .long 0x32144BE9         # mov w9, #0x7ffff000
    .long 0xEB09005F         # cmp x2, x9
    .long 0x9A893042         # csel x2, x2, x9, lo
    WORDS_END
12:
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked # read / read_nocancel -> x0 (<0 on err)
    mov edi, 0xF100001F; call a64_word_b_gt # cmp x0, #0 ; b.gt rd_adv
    mov r15, rax
    xor edi, edi; call a64_emit_cbz_ph; push rax # [2] cbz x0, rd_close (EOF)
    mov edi, 0xB100101F; call a64_word_b_eq # cmn x0, #4 (-EINTR) ; b.eq rd_loop
    call a64_patch_b19_r13
    # Read error: preserve -errno in x14 across close(fd), then return x14 (#732)
    WORD_PAIR 0xAA0003EE, 0xAA0D03E0        # mov x14, x0 (-errno) ; mov x0, x13 (fd)
    call a64_close
    mov edi, 0xAA0E03E0; call a64_word_b    # mov x0, x14 ; b done
    push rax                                # [3] rd_err -> done
    # rd_adv:
    mov edi, r15d; call a64_patch_b19_here
    WORD_PAIR 0x8B0001CE, 0xEB0C01DF        # add x14, x14, x0 ; cmp x14, x12
    call a64_b_lo                           # b.lo rd_loop
    call a64_patch_b19_r13
    # rd_close: normal EOF or buffer full
    pop r15                                 # [3] rd_err -> done
    pop rdi; call a64_patch_b19_here        # [2] cbz x0, rd_close
    mov edi, r14d; call a64_patch_b19_here  # cbz x12, rd_close
    mov edi, 0xAA0D03E0; call a64_emit32    # mov x0, x13 (fd)
    call a64_close                          # close -> 0 or -errno
    mov edi, 0xF100001F; call a64_word_b_lt # cmp x0, #0 ; b.lt done (returns close -errno)
    mov r14, rax
    mov edi, 0xAA0E03E0; call a64_emit32    # mov x0, x14 (return total)
    # done:
    mov edi, r14d; call a64_patch_b19_here  # close_err -> done
    mov edi, r15d; call a64_patch_b26_here  # rd_err -> done
    pop rdi; call a64_patch_b19_here        # [1] open_err -> done
    jmp .Lae_ret
.Lac_fs_read_win:
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (read)
    mov edi, HELPER_FS_RAW_IO; call a64_helper_direct
    jmp .Lae_ret

.Lac_net_recv_bytes:
    WORD_PAIR 0xB5000062, 0xD2800000  # cbnz x2, check_fd ; mov x0, #0 for empty buffers
    call a64_emit_b_ph; mov r13, rax
    WORD_PAIR 0xD35FFC09, 0xB4000069  # lsr x9, x0, #31 ; cbz x9, receive
    mov edi, 0x92800000; call a64_word_b  # mov x0, #-1 for invalid descriptors
    mov r14, rax
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked  # Linux read / BSD read (macOS upgrades to 396)
    mov rdi, r13; call a64_patch_b26_here
    mov rdi, r14; call a64_patch_b26_here
    jmp .Lae_ret

.Lac_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lac_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    A64_NEXT_ARG r14, r13
    A64_NEXT_ARG rbx, r14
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
    WORD_PAIR 0xEB01005F, 0x9A813042  # cmp x2, x1 ; csel x2, x2, x1, lo
    WORD_PAIR 0xAA0003E1, 0xAA0303E0  # mov x1, x0 (ptr) ; mov x0, x3 (path / fd)
    jmp 4f
2:  call a64_expr_r13_push
    mov rdi, rbx; call a64_emit_expr        # x0 = req_len
    WORD_PAIR 0xF100001F, 0x9A9FA000  # cmp x0, #0 ; csel x0, x0, xzr, ge
    call a64_mov_x2_x0  # mov x2, x0 (preserved by .Lac_load_u8buf_x0_x1!)
    mov rdi, r14; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap
    WORD_PAIR 0xEB01005F, 0x9A813042  # cmp x2, x1 ; csel x2, x2, x1, lo
    call a64_mov_x1_x0  # mov x1, x0 (ptr)
    xor edi, edi; call a64_pop              # x0 = path / fd
4:  cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_SEND_BYTES
    je .Lac_net_send_bytes
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lac_fs_write_win
    # Direct inline open+write+close fast path on macOS/FreeBSD/Linux ARM64 (#732: exact -errno)
    WORDS
    .long 0xAA0003EA         # mov x10, x0 (path, preserved for EINTR retry)
    .long 0xAA0103EB         # mov x11, x1 (buf)
    .long 0xAA0203EC         # mov x12, x2 (len)
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]   # open_retry:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 200f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 20f
200:
    mov edi, 0xAA0A03E0; call a64_emit32    # mov x0, x10 (path)
    mov edi, 1; mov esi, 0x601; call a64_mov_imm64 # O_WRONLY|O_CREAT|O_TRUNC
    mov edi, 2; mov esi, r15d; call a64_mov_imm64  # mode (0644 or 0755)
    mov edi, 56; mov esi, 5; call a64_emit_syscall_checked # BSD open / Darwin open_nocancel -> -errno on err
    jmp 21f
20:
    WORD_PAIR 0x92800C60, 0xAA0A03E1        # mov x0, #-100 (AT_FDCWD) ; mov x1, x10 (path)
    mov edi, 2; mov esi, 0x241; call a64_mov_imm64
    mov edi, 3; mov esi, r15d; call a64_mov_imm64
    WORD_PAIR 0xD2800708, 0xD4000001        # mov x8, #56 (openat) ; svc #0
21:
    mov edi, 0xB100101F; call a64_word_b_eq # cmn x0, #4 (-EINTR) ; b.eq open_retry
    call a64_patch_b19_r13
    mov edi, 0xF100001F; call a64_word_b_lt # cmp x0, #0 ; b.lt done (returns exact -errno)
    push rax                                # [1] open_err -> done
    WORD_PAIR 0xAA0003ED, 0xD280000E        # mov x13, x0 (fd) ; mov x14, #0 (total)
    call a64_cbz_x12; mov r14, rax          # cbz x12, wr_close
    mov r13, qword ptr [rip + g_code_len]   # wr_loop:
    WORD_PAIR 0xAA0D03E0, 0x8B0E0161        # mov x0, x13 (fd) ; add x1, x11, x14
    mov edi, 0xCB0E0182; call a64_emit32    # sub x2, x12, x14
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 220f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 22f
220:
    # #217: Darwin rejects write() > 0x7fffffff with EINVAL; cap each chunk to 0x7ffff000
    WORDS
    .long 0x32144BE9         # mov w9, #0x7ffff000
    .long 0xEB09005F         # cmp x2, x9
    .long 0x9A893042         # csel x2, x2, x9, lo
    WORDS_END
22:
    mov edi, 64; mov esi, 4; call a64_emit_syscall_checked # write / write_nocancel -> x0 (<0 on err)
    # #646: retry on EINTR (-4), map 0-byte write to -EIO (-5), preserve <0 -errno (#732)
    WORDS
    .long 0xF100001F         # cmp x0, #0
    .long 0x5400008C         # b.gt +16 (wr_adv)
    .long 0xB100101F         # cmn x0, #4 (-EINTR)
    WORDS_END
    call a64_b_eq; call a64_patch_b19_r13  # retry write on EINTR
    call a64_emit_b_ph; mov r15, rax       # b wr_err (error or 0-byte write)
23:
    WORD_PAIR 0x8B0001CE, 0xEB0C01DF        # add x14, x14, x0 ; cmp x14, x12
    call a64_b_lo                           # b.lo wr_loop
    call a64_patch_b19_r13
    # wr_close: close(fd) and return close -errno if close returns < 0 (#646, #732)
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xAA0D03E0; call a64_emit32    # mov x0, x13 (fd)
    call a64_close                          # close / close_nocancel -> x0 (<0 on err)
    mov edi, 0xF100001F; call a64_word_b_lt # cmp x0, #0 ; b.lt done (returns close -errno)
    push rax                                # [2] close_err -> done
25: mov edi, 0xAA0E03E0; call a64_word_b    # mov x0, x14 ; b done
    push rax                                # [3] ok -> done
    # wr_err: map stalled 0-byte write to -EIO (-5), preserve -errno across close(fd) (#732)
    mov edi, r15d; call a64_patch_b26_here
    WORDS
    .long 0xB5000040         # cbnz x0, +8
    .long 0x92800080         # mov x0, #-5 (-EIO)
    .long 0xAA0003EE         # mov x14, x0 (save -errno)
    .long 0xAA0D03E0         # mov x0, x13 (fd)
    WORDS_END
    call a64_close
    mov edi, 0xAA0E03E0; call a64_emit32    # mov x0, x14 (return saved -errno)
27: pop rdi; call a64_patch_b26_here        # [3] ok -> done
    pop rdi; call a64_patch_b19_here        # [2] close_err -> done
    pop rdi; call a64_patch_b19_here        # [1] open_err -> done
    jmp .Lae_ret
.Lac_fs_write_win:
    mov edi, 3; mov esi, r15d; call a64_mov_imm64
    mov edi, HELPER_FS_RAW_IO; call a64_helper_direct
    jmp .Lae_ret

.Lac_net_send_bytes:
    WORD_PAIR 0xB5000062, 0xD2800000  # cbnz x2, check_fd ; mov x0, #0 for empty write
    call a64_emit_b_ph; mov r13, rax
    WORD_PAIR 0xD35FFC09, 0xB4000069  # lsr x9, x0, #31 ; cbz x9, send
    mov edi, 0x92800000; call a64_word_b  # mov x0, #-1 for invalid fd
    mov r14, rax
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 10f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
    mov edi, 3; mov esi, 0x20000; call a64_mov_imm64 # FreeBSD MSG_NOSIGNAL
    WORD_PAIR 0xD2800004, 0xD2800005  # mov x4, #0 ; mov x5, #0
    mov edi, 206; mov esi, 133; call a64_emit_syscall_checked # FreeBSD sendto
    jmp 2f
10: mov edi, 3; mov esi, 0x4000; call a64_mov_imm64 # Linux MSG_NOSIGNAL
    WORD_PAIR 0xD2800004, 0xD2800005  # mov x4, #0 ; mov x5, #0
1:  mov edi, 206; mov esi, 4; call a64_emit_syscall_checked # Linux sendto / macOS write_nocancel
2:  mov rdi, r13; call a64_patch_b26_here
    mov rdi, r14; call a64_patch_b26_here
    jmp .Lae_ret

.Lac_net_copy_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # push dst_ptr, dst_cap
    A64_NEXT_ARG r13, r13
    call a64_expr_r13_push # push dstOff
    A64_NEXT_ARG r13, r13
    mov rdi, r13; call .Lac_push_u8buf      # push src_ptr, src_cap
    A64_NEXT_ARG rdi, r13
    call a64_emit_expr                      # x0 = len
    mov edi, 0xAA0003E5; call a64_emit32    # mov x5, x0
    mov edi, 4; call a64_pop                # x4 = src_cap
    mov edi, 3; call a64_pop                # x3 = src_ptr
    call a64_pop_x2                # x2 = dstOff
    call a64_pop_x1                # x1 = dst_cap
    xor edi, edi; call a64_pop              # x0 = dst_ptr
    mov edi, HELPER_NET_COPY_BYTES; mov esi, HBIT2_NET_COPY_BYTES; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_net_copy_range:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # push dst_ptr, dst_cap
    A64_NEXT_ARG r13, r13
    call a64_expr_r13_push                  # push dstOff
    A64_NEXT_ARG r13, r13
    mov rdi, r13; call .Lac_push_u8buf      # push src_ptr, src_cap
    A64_NEXT_ARG r13, r13
    call a64_expr_r13_push                  # push srcOff
    A64_NEXT_ARG rdi, r13
    call a64_emit_expr                      # x0 = len
    mov edi, 0xAA0003E5; call a64_emit32    # mov x5, x0 (len)
    mov edi, 6; call a64_pop                # x6 = srcOff
    mov edi, 4; call a64_pop                # x4 = src_cap
    mov edi, 3; call a64_pop                # x3 = src_ptr
    call a64_pop_x2                         # x2 = dstOff
    call a64_pop_x1                         # x1 = dst_cap
    xor edi, edi; call a64_pop              # x0 = dst_ptr
    # Bounds-check len >= 0, 0 <= dstOff <= dst_cap, len <= dst_cap - dstOff,
    # 0 <= srcOff <= src_cap, len <= src_cap - srcOff; trap on OOB, else advance ptrs & zero x2 so return = copied count (#65).
    mov rdi, r12; call a64_set_loc
    WORDS
    .long 0xF10000BF         # cmp x5, #0
    .long 0x5400018B         # b.lt +48
    .long 0xEB01005F         # cmp x2, x1
    .long 0x54000148         # b.hi +40
    .long 0xCB020027         # sub x7, x1, x2
    .long 0xEB0700BF         # cmp x5, x7
    .long 0x540000E8         # b.hi +28
    .long 0xEB0400DF         # cmp x6, x4
    .long 0x540000A8         # b.hi +20
    .long 0xCB060087         # sub x7, x4, x6
    .long 0xEB0700BF         # cmp x5, x7
    .long 0x54000048         # b.hi +8
    .long 0x14000004         # b +16 (skip trap)
    .long 0xAA0503E1         # mov x1, x5
    .long 0xAA0403E2         # mov x2, x4
    WORDS_END
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xB400001F; call a64_emit32    # cbz xzr, trap_index
    mov edi, r14d; mov esi, TRAP_INDEX; call a64_record_trap
    WORDS
    .long 0x8B020000         # add x0, x0, x2 (dst_ptr += dstOff)
    .long 0xCB020021         # sub x1, x1, x2 (dst_cap -= dstOff)
    .long 0xAA1F03E2         # mov x2, xzr    (dstOff = 0 -> returns copied count)
    .long 0x8B060063         # add x3, x3, x6 (src_ptr += srcOff)
    .long 0xCB060084         # sub x4, x4, x6 (src_cap -= srcOff)
    WORDS_END
    mov edi, HELPER_NET_COPY_BYTES; mov esi, HBIT2_NET_COPY_BYTES; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_net_find_hdr:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    A64_NEXT_ARG r13, r13
    call a64_expr_r13_push # push start
    A64_NEXT_ARG rdi, r13
    call a64_emit_expr                      # x0 = limit
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    call a64_pop_x2                # x2 = start
    call a64_pop_x1                # x1 = buf_cap
    xor edi, edi; call a64_pop              # x0 = buf_ptr
    mov edi, HELPER_NET_FIND_HDR; mov esi, HBIT2_NET_FIND_HDR; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_net_udp_recv_from:
    call a64_sym_r13_push  # push fd
    A64_NEXT_ARG r13, r13
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    A64_NEXT_ARG rdi, r13
    call .Lac_push_u8buf                    # push peer_ptr, peer_cap
    mov edi, 5; call a64_pop                # x5 = peer_cap
    mov edi, 4; call a64_pop                # x4 = peer_ptr
    call a64_pop_x2                # x2 = buf_cap
    call a64_pop_x1                # x1 = buf_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    mov edi, 0xF10040BF; call a64_word_b_hs    # cmp x5, #16
    mov r13, rax # b.hs ok
    mov edi, 0x92800000; call a64_word_b    # mov x0, #-1
    mov r14, rax
    mov edi, r13d; call a64_patch_b19_here
    WORDS
    .long 0xD10043FF         # sub sp, sp, #16
    .long 0xD2800209         # mov x9, #16
    .long 0xB90003E9         # str w9, [sp]
    .long 0xD2800003         # mov x3, #0 (flags)
    .long 0x910003E5         # mov x5, sp (&addrlen)
    WORDS_END
    mov edi, 207; mov esi, 29; call a64_emit_syscall_checked # recvfrom
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, r14d; call a64_patch_b26_here
    jmp .Lae_ret

.Lac_net_udp_send_bytes:
    call a64_sym_r13_push  # push fd
    A64_NEXT_ARG r13, r13
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    A64_NEXT_ARG r13, r13
    call a64_expr_r13_push # push req_len
    A64_NEXT_ARG rdi, r13
    call .Lac_push_u8buf                    # push peer_ptr, peer_cap
    mov edi, 5; call a64_pop                # x5 = peer_cap
    mov edi, 4; call a64_pop                # x4 = peer_ptr
    mov edi, 3; call a64_pop                # x3 = req_len
    call a64_pop_x2                # x2 = buf_cap
    call a64_pop_x1                # x1 = buf_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    mov edi, 0xF10040BF; call a64_word_b_hs    # cmp x5, #16
    mov r13, rax # b.hs ok
    mov edi, 0x92800000; call a64_word_b    # mov x0, #-1
    mov r14, rax
    mov edi, r13d; call a64_patch_b19_here
    WORD_PAIR 0xF100007F, 0x9A9FA063  # cmp x3, #0 ; csel x3, x3, xzr, ge
    WORD_PAIR 0xEB02007F, 0x9A823062  # cmp x3, x2 ; csel x2, x3, x2, lo (clamped len)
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
    mov edi, r14d; call a64_patch_b26_here
    jmp .Lae_ret

.Lac_net_udp_recv_batch:
    call a64_sym_r13_push  # push fd
    A64_NEXT_ARG r13, r13
    mov rdi, r13; call .Lac_push_u8buf      # push bufs_ptr, bufs_cap
    A64_NEXT_ARG r13, r13
    mov rdi, r13; call .Lac_push_u8buf      # push peers_ptr, peers_cap
    A64_NEXT_ARG r13, r13
    mov rdi, r13; call .Lac_push_u8buf      # push lens_ptr, lens_cap
    A64_NEXT_ARG rdi, r13
    call a64_emit_expr                      # x0 = stride
    mov edi, 0xAA0003E5; call a64_emit32    # mov x5, x0 (stride)
    mov edi, 4; call a64_pop                # x4 = lens_cap
    mov edi, 3; call a64_pop                # x3 = lens_ptr
    mov edi, 10; call a64_pop               # x10 = peers_cap
    call a64_pop_x2                # x2 = peers_ptr
    mov edi, 9; call a64_pop                # x9 = bufs_cap
    call a64_pop_x1                # x1 = bufs_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    # Validate fd >= 0, stride > 0, clamp x4 = min(lens_cap, bufs_cap/stride, peers_cap>>4, 32)
    mov edi, 0xD35FFC0B; call a64_emit32    # lsr x11, x0, #31
    mov edi, 11; call a64_emit_cbnz_ph; mov r13, rax # cbnz x11, bad_fd
    mov edi, 0xF10000BF; call a64_word_b_le    # cmp x5, #0
    mov r14, rax # b.le ret_zero
    WORDS
    .long 0x9AC50929         # udiv x9, x9, x5 (bufs_cap / stride)
    .long 0xD344FD4A         # lsr x10, x10, #4 (peers_cap / 16)
    .long 0xEB09009F         # cmp x4, x9
    .long 0x9A893084         # csel x4, x4, x9, lo
    .long 0xEB0A009F         # cmp x4, x10
    .long 0x9A8A3084         # csel x4, x4, x10, lo
    .long 0xD280040B         # mov x11, #32
    .long 0xF100809F         # cmp x4, #32
    .long 0x9A8B3084         # csel x4, x4, x11, lo
    WORDS_END
    mov edi, 4; call a64_emit_cbz_ph; mov r15, rax # cbz x4, ret_zero
    mov edi, HELPER_NET_UDP_BATCH; mov esi, HBIT2_NET_UDP_BATCH; call a64_emit_bl_helper2
    call a64_emit_b_ph; push rax
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0x92800000; call a64_word_b    # mov x0, #-1
    push rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    call a64_zero_x0    # mov x0, #0
    pop rax; mov edi, eax; call a64_patch_b26_here
    pop rax; mov edi, eax; call a64_patch_b26_here
    jmp .Lae_ret

.Lac_net_udp_send_batch:
    call a64_sym_r13_push  # push fd
    A64_NEXT_ARG r13, r13
    mov rdi, r13; call .Lac_push_u8buf      # push bufs_ptr, bufs_cap
    A64_NEXT_ARG r13, r13
    mov rdi, r13; call .Lac_push_u8buf      # push peers_ptr, peers_cap
    A64_NEXT_ARG r13, r13
    mov rdi, r13; call .Lac_push_u8buf      # push lens_ptr, lens_cap
    A64_NEXT_ARG r13, r13
    call a64_expr_r13_push # push req_count
    A64_NEXT_ARG rdi, r13
    call a64_emit_expr                      # x0 = stride
    mov edi, 0xAA0003E5; call a64_emit32    # mov x5, x0 (stride)
    mov edi, 12; call a64_pop               # x12 = req_count
    mov edi, 4; call a64_pop                # x4 = lens_cap
    mov edi, 3; call a64_pop                # x3 = lens_ptr
    mov edi, 10; call a64_pop               # x10 = peers_cap
    call a64_pop_x2                # x2 = peers_ptr
    mov edi, 9; call a64_pop                # x9 = bufs_cap
    call a64_pop_x1                # x1 = bufs_ptr
    xor edi, edi; call a64_pop              # x0 = fd
    mov edi, 0xD35FFC0B; call a64_emit32    # lsr x11, x0, #31
    mov edi, 11; call a64_emit_cbnz_ph; mov r13, rax # cbnz x11, bad_fd
    mov edi, 0xF10000BF; call a64_word_b_le    # cmp x5, #0
    mov r14, rax # b.le ret_zero
    mov edi, 0xF100019F; call a64_word_b_le    # cmp x12, #0
    push rax # b.le ret_zero
    WORDS
    .long 0xEB0C009F         # cmp x4, x12
    .long 0x9A8C3084         # csel x4, x4, x12, lo
    .long 0x9AC50929         # udiv x9, x9, x5
    .long 0xD344FD4A         # lsr x10, x10, #4
    .long 0xEB09009F         # cmp x4, x9
    .long 0x9A893084         # csel x4, x4, x9, lo
    .long 0xEB0A009F         # cmp x4, x10
    .long 0x9A8A3084         # csel x4, x4, x10, lo
    .long 0xD280040B         # mov x11, #32
    .long 0xF100809F         # cmp x4, #32
    .long 0x9A8B3084         # csel x4, x4, x11, lo
    WORDS_END
    mov edi, 4; call a64_emit_cbz_ph; mov r15, rax # cbz x4, ret_zero
    mov edi, 0xB2600000; call a64_emit32    # orr x0, x0, #0x100000000 (send flag)
    mov edi, HELPER_NET_UDP_BATCH; mov esi, HBIT2_NET_UDP_BATCH; call a64_emit_bl_helper2
    call a64_emit_b_ph; push rax
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0x92800000; call a64_word_b    # mov x0, #-1
    push rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov rax, qword ptr [rsp + 16]; mov edi, eax; call a64_patch_b19_here
    call a64_zero_x0    # mov x0, #0
    pop rax; mov edi, eax; call a64_patch_b26_here
    pop rax; mov edi, eax; call a64_patch_b26_here
    add rsp, 8
    jmp .Lae_ret

.macro A64_NET_READ_BE subs_insn, ldr_reg_insn, ldr_x2_insn, rev_insn
    mov r13, qword ptr [r12 + NODE_OFF_A]
    A64_NEXT_ARG rdi, r13
    call a64_emit_expr                      # x0 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je .Lnet_rb_chk_\@
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl .Lnet_rb_ptr_\@
    shl eax, 5; mov edi, \ldr_reg_insn; or edi, eax; call a64_emit32 # ldr r0, [xRn, x0] (0 movs!)
    mov edi, \rev_insn; call a64_emit32     # rev r0, r0
    jmp .Lae_ret
.Lnet_rb_ptr_\@:
    call a64_mov_x2_x0                      # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    WORD_PAIR \ldr_x2_insn, \rev_insn       # ldr r0, [x0, x2] ; rev r0, r0
    jmp .Lae_ret
.Lnet_rb_chk_\@:
    call a64_mov_x2_x0                      # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1 # x0 = buf_ptr, x1 = buf_cap (0 pushes!)
    mov edi, \subs_insn; call a64_word_b_lo # subs x9, x1, #width
    mov r13, rax                            # b.lo oob
    mov edi, 0xEB09005F; call a64_word_b_hi # cmp x2, x9
    mov r14, rax                            # b.hi oob
    WORD_PAIR \ldr_x2_insn, \rev_insn       # ldr r0, [x0, x2] ; rev r0, r0
    call a64_emit_b_ph; mov r15, rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, r15d; call a64_patch_b26_here
    jmp .Lae_ret
.endm

.macro A64_NET_READ_LE subs_insn, ldr_reg_insn, ldr_x2_insn
    mov r13, qword ptr [r12 + NODE_OFF_A]
    A64_NEXT_ARG rdi, r13
    call a64_emit_expr                      # x0 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je .Lnet_rl_chk_\@
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl .Lnet_rl_ptr_\@
    shl eax, 5; mov edi, \ldr_reg_insn; or edi, eax; call a64_emit32 # ldr r0, [xRn, x0]
    jmp .Lae_ret
.Lnet_rl_ptr_\@:
    call a64_mov_x2_x0                      # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, \ldr_x2_insn; call a64_emit32  # ldr r0, [x0, x2]
    jmp .Lae_ret
.Lnet_rl_chk_\@:
    call a64_mov_x2_x0                      # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1 # x0 = buf_ptr, x1 = buf_cap
    mov edi, \subs_insn; call a64_word_b_lo # subs x9, x1, #width
    mov r13, rax                            # b.lo oob
    mov edi, 0xEB09005F; call a64_word_b_hi # cmp x2, x9
    mov r14, rax                            # b.hi oob
    mov edi, \ldr_x2_insn; call a64_emit32  # ldr r0, [x0, x2]
    call a64_emit_b_ph; mov r15, rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, r15d; call a64_patch_b26_here
    jmp .Lae_ret
.endm

.macro A64_NET_WRITE_LE subs_insn, str_reg_insn, str_x2_insn, bits
    mov r13, qword ptr [r12 + NODE_OFF_A]   # buf node
    A64_NEXT_ARG r14, r13                   # off node
    A64_NEXT_ARG r15, r14                   # val node
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lnet_wl_dyn_\@
    mov rdi, r14; call a64_emit_expr        # x0 = off
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    .if \bits == 16
        movzx esi, word ptr [rax + NODE_OFF_A]
    .elseif \bits == 32
        mov esi, dword ptr [rax + NODE_OFF_A]
    .else
        mov rsi, qword ptr [rax + NODE_OFF_A]
    .endif
    mov edi, 3; call a64_mov_imm64          # x3 = val
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je .Lnet_wl_chk_\@
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl .Lnet_wl_ptr_\@
    shl eax, 5; mov edi, \str_reg_insn; or edi, eax; call a64_emit32 # str r3, [xRn, x0]
    jmp .Lae_ret
.Lnet_wl_ptr_\@:
    call a64_mov_x2_x0                      # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, \str_x2_insn; call a64_emit32  # str r3, [x0, x2]
    jmp .Lae_ret
.Lnet_wl_chk_\@:
    call a64_mov_x2_x0                      # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov rdi, r12; call a64_set_loc
    mov edi, \subs_insn; call a64_word_b_lo # subs x9, x1, #width ; b.lo trap_index (#734)
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    mov edi, 0xEB09005F; call a64_word_b_hi # cmp x2, x9 ; b.hi trap_index (#734)
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    mov edi, \str_x2_insn; call a64_emit32  # str r3, [x0, x2]
    jmp .Lae_ret
.Lnet_wl_dyn_\@:
    mov rdi, r14; call a64_emit_expr; call a64_push_x0 # push off
    mov rdi, r15; call a64_emit_expr        # x0 = val
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    call a64_pop_x2                         # x2 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je .Lnet_wl_dchk_\@
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, \str_x2_insn; call a64_emit32  # str r3, [x0, x2]
    jmp .Lae_ret
.Lnet_wl_dchk_\@:
    mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov rdi, r12; call a64_set_loc
    mov edi, \subs_insn; call a64_word_b_lo # subs x9, x1, #width ; b.lo trap_index (#734)
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    mov edi, 0xEB09005F; call a64_word_b_hi # cmp x2, x9 ; b.hi trap_index (#734)
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    mov edi, \str_x2_insn; call a64_emit32  # str r3, [x0, x2]
    jmp .Lae_ret
.endm

.macro A64_NET_WRITE_BE subs_insn, str_reg_insn, str_x2_insn, rev_x3_insn, bits
    mov r13, qword ptr [r12 + NODE_OFF_A]   # buf node
    A64_NEXT_ARG r14, r13                   # off node
    A64_NEXT_ARG r15, r14                   # val node
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lnet_wb_dyn_\@
    # Constant val: compile-time bswap + 0 stack pushes!
    mov rdi, r14; call a64_emit_expr        # x0 = off
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    .if \bits == 16
        movzx esi, word ptr [rax + NODE_OFF_A]
        rol si, 8
    .elseif \bits == 32
        mov esi, dword ptr [rax + NODE_OFF_A]
        bswap esi
    .else
        mov rsi, qword ptr [rax + NODE_OFF_A]
        bswap rsi
    .endif
    mov edi, 3; call a64_mov_imm64          # x3 = bswap(val)
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je .Lnet_wb_chk_\@
    mov rdi, r13; call .Lac_try_slice_reg
    cmp eax, 0; jl .Lnet_wb_ptr_\@
    shl eax, 5; mov edi, \str_reg_insn; or edi, eax; call a64_emit32 # str r3, [xRn, x0] (0 movs!)
    jmp .Lae_ret
.Lnet_wb_ptr_\@:
    call a64_mov_x2_x0                      # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    mov edi, \str_x2_insn; call a64_emit32  # str r3, [x0, x2]
    jmp .Lae_ret
.Lnet_wb_chk_\@:
    call a64_mov_x2_x0                      # mov x2, x0 (off)
    mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov rdi, r12; call a64_set_loc
    mov edi, \subs_insn; call a64_word_b_lo # subs x9, x1, #width ; b.lo trap_index (#734)
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    mov edi, 0xEB09005F; call a64_word_b_hi # cmp x2, x9 ; b.hi trap_index (#734)
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    mov edi, \str_x2_insn; call a64_emit32  # str r3, [x0, x2]
    jmp .Lae_ret
.Lnet_wb_dyn_\@:
    mov rdi, r14; call a64_emit_expr; call a64_push_x0 # push off
    mov rdi, r15; call a64_emit_expr        # x0 = val
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    call a64_pop_x2                         # x2 = off
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je .Lnet_wb_dchk_\@
    mov rdi, r13; call .Lac_load_u8buf_ptr_x0
    WORD_PAIR \rev_x3_insn, \str_x2_insn    # rev r3, r3 ; str r3, [x0, x2]
    jmp .Lae_ret
.Lnet_wb_dchk_\@:
    mov rdi, r13; call .Lac_load_u8buf_x0_x1
    mov rdi, r12; call a64_set_loc
    mov edi, \subs_insn; call a64_word_b_lo # subs x9, x1, #width ; b.lo trap_index (#734)
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    mov edi, 0xEB09005F; call a64_word_b_hi # cmp x2, x9 ; b.hi trap_index (#734)
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    WORD_PAIR \rev_x3_insn, \str_x2_insn    # rev r3, r3 ; str r3, [x0, x2]
    jmp .Lae_ret
.endm

.Lac_net_read_u16le:
    A64_NET_READ_LE 0xF1000829, 0x78606800, 0x78626800

.Lac_net_write_u16le:
    A64_NET_WRITE_LE 0xF1000829, 0x78206803, 0x78226803, 16

.Lac_net_read_u16be:
    A64_NET_READ_BE 0xF1000829, 0x78606800, 0x78626800, 0x5AC00400

.Lac_net_write_u16be:
    A64_NET_WRITE_BE 0xF1000829, 0x78206803, 0x78226803, 0x5AC00463, 16

.Lac_net_read_u32le:
    A64_NET_READ_LE 0xF1001029, 0xB8606800, 0xB8626800

.Lac_net_write_u32le:
    A64_NET_WRITE_LE 0xF1001029, 0xB8206803, 0xB8226803, 32

.Lac_net_read_u32be:
    A64_NET_READ_BE 0xF1001029, 0xB8606800, 0xB8626800, 0x5AC00800

.Lac_net_write_u32be:
    A64_NET_WRITE_BE 0xF1001029, 0xB8206803, 0xB8226803, 0x5AC00863, 32

.Lac_net_read_u64le:
    A64_NET_READ_LE 0xF1002029, 0xF8606800, 0xF8626800

.Lac_net_write_u64le:
    A64_NET_WRITE_LE 0xF1002029, 0xF8206803, 0xF8226803, 64

.Lac_net_read_u64be:
    A64_NET_READ_BE 0xF1002029, 0xF8606800, 0xF8626800, 0xDAC00C00

.Lac_net_write_u64be:
    A64_NET_WRITE_BE 0xF1002029, 0xF8206803, 0xF8226803, 0xDAC00C63, 64

.Lac_net_eq_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # push buf_ptr, buf_cap
    A64_NEXT_ARG r13, r13
    call a64_expr_r13_push # push offA
    A64_NEXT_ARG r13, r13
    call a64_expr_r13_push # push offB
    A64_NEXT_ARG rdi, r13
    call a64_emit_expr                      # x0 = len
    mov edi, 0xAA0003E4; call a64_emit32    # mov x4, x0 (len)
    mov edi, 3; call a64_pop                # x3 = offB
    call a64_pop_x2                # x2 = offA
    call a64_pop_x1                # x1 = buf_cap
    xor edi, edi; call a64_pop              # x0 = buf_ptr
    mov edi, HELPER_NET_EQ_BYTES; mov esi, HBIT2_NET_EQ_BYTES; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SLICE_EXPR
    je .Lapub_subslice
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
.Lapub_subslice:
    xor esi, esi; mov edx, 1; call a64_emit_subslice_pair
    call a64_push_x0
    mov edi, 0xF81F0FE1; call a64_emit32    # str x1, [sp, #-16]!
    pop r12; pop rbx; ret

# Zero-push buffer loader: loads buf_ptr -> x0 and buf_cap -> x1 without clobbering x2/x3!
.Lac_load_u8buf_x0_x1:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SLICE_EXPR
    je .Lalub_subslice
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
2:
    WORD_PAIR 0xF9400120, 0xF9400521  # ldr x0, [x9, #0] ; ldr x1, [x9, #8]
    pop r12; pop rbx; ret
.Lalub_subslice:
    mov rbx, rdi
    mov edi, 0xA9BF0FE2; call a64_emit32    # stp x2, x3, [sp, #-16]!
    mov rdi, rbx; xor esi, esi; mov edx, 1; call a64_emit_subslice_pair
    mov edi, 0xA8C10FE2; call a64_emit32    # ldp x2, x3, [sp], #16
    pop r12; pop rbx; ret
.Lalub_arr:
    push rcx
    mov edi, ebx; xor esi, esi; call a64_lea_var # x0 = &arr
    pop rcx; shr ecx, 16
    mov edi, 1; mov esi, ecx; call a64_mov_imm64 # x1 = cap
    pop r12; pop rbx; ret
.Lalub_slice:
    mov edi, ebx; xor esi, esi; call a64_load_var # x0 = ptr
    lea edi, [ebx + 1]; call a64_load_var_x1 # x1 = len
    pop r12; pop rbx; ret

# Return slice base register (1..30) if buf is a register-allocated slice, else -1
.Lac_try_slice_reg:
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 9f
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
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SLICE_EXPR
    je .Lalub_subslice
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
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x1   # x1 = &out_slot
    mov edi, r14d; call a64_helper_direct
    jmp .Lae_ret

.Lac_fs_write_file:
    call a64_sym_r13_push  # push path
    A64_NEXT_ARG rdi, r13
    call a64_binary_args  # mov x1, x0 (data) ; pop x0 (path)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x2   # x2 = &out_slot
    mov edi, HELPER_FS_WRITE_FILE; call a64_helper_direct
    jmp .Lae_ret

.Lac_fs_exists:
    mov r14d, HELPER_FS_EXISTS; jmp .Lac_fo_1arg_plain
.Lac_os_exit:
    mov r14d, HELPER_OS_EXIT
.Lac_fo_1arg_plain:
    call a64_expr_a
    mov edi, r14d; call a64_helper_direct
    jmp .Lae_ret

.Lac_os_argc:
    mov edi, HELPER_OS_ARGC; call a64_helper_direct
    jmp .Lae_ret

.Lac_os_now_ms:
    mov edi, HELPER_OS_NOW_MS; call a64_helper_direct
    jmp .Lae_ret

