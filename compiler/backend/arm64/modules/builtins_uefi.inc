# compiler/backend/arm64/modules/builtins_uefi.inc — Builtins: uefi (AArch64)
# --- Built-in "uefi" module calls (AArch64) ---
.Lac_uefi_arch:
    lea rdi, [rip + .La64_s_aarch64]; mov esi, 7; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata
    jmp .Lae_ret

.Lac_uefi_vendor:
    mov edi, HELPER_UEFI_VENDOR; mov esi, HBIT2_UEFI_VENDOR; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_mem_bytes:
    mov edi, HELPER_UEFI_MEM; mov esi, HBIT2_UEFI_MEM; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_imgh:
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400100; call a64_emit32    # ldr x0, [x8, #0]
    jmp .Lae_ret

.Lac_uefi_systab:
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400500; call a64_emit32    # ldr x0, [x8, #8]
    jmp .Lae_ret

.Lac_uefi_spec_maj:
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    WORD_PAIR 0xF9400509, 0xB9400920  # ldr x9, [x8, #8] ; ldr w0, [x9, #8]
    mov edi, 0x53107C00; call a64_emit32  # lsr w0, w0, #16
    jmp .Lae_ret

.Lac_uefi_spec_min:
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    WORD_PAIR 0xF9400509, 0xB9400920  # ldr x9, [x8, #8] ; ldr w0, [x9, #8]
    mov edi, 0x12003C00; call a64_emit32  # and w0, w0, #0xFFFF
    jmp .Lae_ret

.Lac_uefi_fw_rev:
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    WORD_PAIR 0xF9400509, 0xB9402120  # ldr x9, [x8, #8] ; ldr w0, [x9, #32]
    jmp .Lae_ret

.Lac_uefi_clear:
    call a64_zero_x0    # mov x0, #0
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

# Shared argument helpers for UEFI builtins (#843)
.Lac_uefi_next_arg:
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    movsxd rax, dword ptr [rdi + NODE_OFF_NEXT]
    ret

# Evaluate edi=n args starting at [r12 + NODE_OFF_A] into AAPCS64 regs x[esi .. esi+n-1].
.Lac_uefi_eval_args:
    push rbx; push r13; push r14; push r15
    mov r14d, edi
    mov r15d, esi
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov ebx, r14d
1:  mov rdi, r13
    call a64_emit_expr
    dec ebx
    jz 2f
    call a64_push_x0
    mov rdi, r13; call .Lac_uefi_next_arg; mov r13, rax
    jmp 1b
2:  lea edi, [r15d + r14d - 1]
    test edi, edi
    jz 3f
    or edi, 0xAA0003E0                      # mov x<dst>, x0
    call a64_emit32
3:  mov ebx, r14d
    dec ebx
4:  test ebx, ebx
    jz 5f
    lea edi, [r15d + ebx - 1]
    call a64_pop                            # pop x<start + ebx - 1>
    dec ebx
    jmp 4b
5:  pop r15; pop r14; pop r13; pop rbx
    ret

.Lac_uefi_setcolor:
    mov r14d, 0xD2800020                    # mov x0, #1
    jmp .Lac_uefi_conctl_2arg
.Lac_uefi_setcursor:
    mov r14d, 0xD2800040                    # mov x0, #2
.Lac_uefi_conctl_2arg:
    mov edi, 2; mov esi, 1; call .Lac_uefi_eval_args    # x1 = arg0, x2 = arg1
    mov edi, r14d; call a64_emit32                      # mov x0, #op
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_en_cursor:
    call a64_expr_a
    WORD_PAIR 0xAA0003E1, 0xD2800060  # mov x1, x0 ; mov x0, #3
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_read_key:
    call a64_zero_x0    # mov x0, #0
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_wait_key:
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_sleep_ms:
    call a64_expr_a
    mov edi, HELPER_UEFI_STALL; mov esi, HBIT2_UEFI_STALL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_reboot:
    call a64_zero_x0    # mov x0, #0 (EfiResetCold)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_shutdown:
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (EfiResetShutdown)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_fexists:
    mov r14d, 0xD2800002                    # mov x2, #0
    jmp .Lac_uefi_fs_1arg
.Lac_uefi_fsize:
    mov r14d, 0xD2800022                    # mov x2, #1
.Lac_uefi_fs_1arg:
    call a64_expr_a
    mov edi, r14d; call a64_emit32
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_readfile:
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x1   # x1 = &out_opt
    mov edi, 0xD2800042; call a64_emit32    # mov x2, #2
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_cmdline:
    mov edi, 0xD2800062; call a64_emit32    # mov x2, #3
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_bootimg:
    mov edi, 2; xor esi, esi; call .Lac_uefi_eval_args  # x0 = path, x1 = cmdline
    mov edi, HELPER_UEFI_BOOT; mov esi, HBIT2_UEFI_BOOT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_q:
    mov esi, ebx
    sub esi, BUILTIN_UEFI_GOP_W             # op = 0..5
    xor edi, edi; call a64_mov_imm64        # mov x0, #op
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_rect:
    mov edi, 5; xor esi, esi; call .Lac_uefi_eval_args  # x0=x, x1=y, x2=w, x3=h, x4=rgb
    mov edi, HELPER_UEFI_BLT; mov esi, HBIT2_UEFI_BLT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_alloc_pg:
    call a64_expr_a
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_free_pg:
    mov r14d, 1
    jmp .Lac_uefi_sys_2arg
.Lac_uefi_loc_proto:
    mov r14d, 3
.Lac_uefi_sys_2arg:
    mov edi, 2; xor esi, esi; call .Lac_uefi_eval_args  # x0 = arg0, x1 = arg1
    mov edi, 2; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_exit_bs:
    mov edi, 0xD2800042; call a64_emit32    # mov x2, #2
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_exit_bs_map:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call .Lac_load_u8buf_x0_x1              # x0 = ptr, x1 = len
    mov edi, 0xD28000C2; call a64_emit32    # mov x2, #6
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_time_q:
    mov esi, ebx
    sub esi, BUILTIN_UEFI_TIME_Y            # field = 0..5
    xor edi, edi; call a64_mov_imm64        # mov x0, #field
    mov edi, HELPER_UEFI_TIME; mov esi, HBIT2_UEFI_TIME; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_time_all:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call .Lac_load_u8buf_x0_x1              # x0 = ptr, x1 = len
    WORDS
    .long 0xAA0103E2         # mov x2, x1 (len)
    .long 0xAA0003E1         # mov x1, x0 (ptr)
    .long 0xD28000C0         # mov x0, #6 (atomic time read)
    WORDS_END
    mov edi, HELPER_UEFI_TIME; mov esi, HBIT2_UEFI_TIME; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_bl_uefi_fs_rw:
    bts qword ptr [rip + g_used_helpers2], UEFI_FS_RW_BIT
    mov edi, HELPER_UEFI_FS_RW; xor esi, esi
    jmp a64_emit_bl_helper2

.Lac_bl_uefi_var:
    bts qword ptr [rip + g_used_helpers2], UEFI_VAR_BIT
    mov edi, HELPER_UEFI_VAR; xor esi, esi
    jmp a64_emit_bl_helper2

.Lac_uefi_con_cols:
    mov edi, 0xD2800080; call a64_emit32    # mov x0, #4
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_con_rows:
    mov edi, 0xD28000A0; call a64_emit32    # mov x0, #5
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_mcnt:
    mov edi, 0xD28000C0; call a64_emit32    # mov x0, #6
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_mode:
    mov edi, 0xD28000E0; call a64_emit32    # mov x0, #7
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_gop_mw:
    mov r14d, 8; jmp .Lac_uefi_gop_1arg
.Lac_uefi_gop_mh:
    mov r14d, 9; jmp .Lac_uefi_gop_1arg
.Lac_uefi_gop_setm:
    mov r14d, 10
.Lac_uefi_gop_1arg:
    call a64_expr_a
    call a64_mov_x1_x0    # mov x1, x0 (mode)
    xor edi, edi; mov esi, r14d; call a64_mov_imm64 # mov x0, #op
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_cfgtab:
    mov r14d, 4
    jmp .Lac_uefi_sys_2arg

.Lac_uefi_watchdog:
    call a64_expr_a
    mov edi, 0xD28000A2; call a64_emit32    # mov x2, #5
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_uefi_writefile:
    mov edi, 2; xor esi, esi; call .Lac_uefi_eval_args  # x0 = path, x1 = data
    mov edi, 0xD2800003; call a64_emit32                # mov x3, #0
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_removefile:
    mov r14d, 0xD2800023; jmp .Lac_uefi_fs_rw_1arg # mov x3, #1
.Lac_uefi_mkdir:
    mov r14d, 0xD2800043                    # mov x3, #2
.Lac_uefi_fs_rw_1arg:
    call a64_expr_a
    mov edi, r14d; call a64_emit32
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_listdir:
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x1 # x1 = &out_vec
    mov edi, 0xD2800063; call a64_emit32    # mov x3, #3
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr        # x0 = path
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0 (preserved by .Lac_load_u8buf_x0_x1)
    mov rdi, r13; call .Lac_uefi_next_arg
    mov rdi, rax; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap
    WORD_PAIR 0xAA0103E2, 0xAA0003E1  # mov x2, x1 (cap) ; mov x1, x0 (ptr)
    WORD_PAIR 0xAA0303E0, 0xD2800083  # mov x0, x3 (path) ; mov x3, #4
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_read_bytes_at:
    call a64_sym_r13_push                   # push path (arg0)
    mov rdi, r13; call .Lac_uefi_next_arg; mov r14, rax
    mov rdi, r14; call a64_emit_expr        # x0 = offset (arg1)
    mov edi, 0xAA0003E4; call a64_emit32    # mov x4, x0 (preserved by .Lac_load_u8buf_x0_x1)
    mov rdi, r14; call .Lac_uefi_next_arg
    mov rdi, rax; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap
    WORD_PAIR 0xAA0103E2, 0xAA0003E1        # mov x2, x1 (cap) ; mov x1, x0 (ptr)
    xor edi, edi; call a64_pop              # pop x0 (path)
    mov edi, 0xD28000C3; call a64_emit32    # mov x3, #6 (op)
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_write_bytes:
    call a64_sym_r13_push  # push path
    mov rdi, r13; call .Lac_uefi_next_arg; mov r14, rax
    mov rdi, r14; call .Lac_uefi_next_arg
    mov rdi, rax; call a64_emit_expr        # x0 = req_len
    WORD_PAIR 0xF100001F, 0x9A9FA000  # cmp x0, #0 ; csel x0, x0, xzr, ge
    call a64_mov_x2_x0  # mov x2, x0 (preserved by .Lac_load_u8buf_x0_x1)
    mov rdi, r14; call .Lac_load_u8buf_x0_x1 # x0 = ptr, x1 = cap
    WORD_PAIR 0xEB01005F, 0x9A813042  # cmp x2, x1 ; csel x2, x2, x1, lo
    call a64_mov_x1_x0  # mov x1, x0 (ptr)
    xor edi, edi; call a64_pop              # pop x0 (path)
    mov edi, 0xD28000A3; call a64_emit32    # mov x3, #5
    call .Lac_bl_uefi_fs_rw
    jmp .Lae_ret

.Lac_uefi_getvar:
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x1 # x1 = &out_opt
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    call .Lac_bl_uefi_var
    jmp .Lae_ret

.Lac_uefi_setvar:
    mov edi, 2; xor esi, esi; call .Lac_uefi_eval_args  # x0 = name, x1 = val
    mov edi, 0xD2800022; call a64_emit32                # mov x2, #1
    call .Lac_bl_uefi_var
    jmp .Lae_ret

.Lac_uefi_delvar:
    call a64_expr_a
    mov edi, 0xD2800042; call a64_emit32    # mov x2, #2
    call .Lac_bl_uefi_var
    jmp .Lae_ret

.Lac_uefi_secboot:
    mov edi, 0xD2800062; call a64_emit32    # mov x2, #3
    call .Lac_bl_uefi_var
    jmp .Lae_ret

