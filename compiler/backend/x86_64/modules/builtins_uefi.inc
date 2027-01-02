# compiler/backend/x86_64/modules/builtins_uefi.inc — Builtins: uefi (x86_64)
# --- Built-in "uefi" module calls (x86_64) ---
.Lcc_uefi_arch:
    lea rdi, [rip + .Lcg_s_x86_64]
    mov esi, 6
    call add_rodata_cstr
    push rax
    mov edi, 0x58D48; call emit_u24
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    pop rdx
    mov edi, ebx; mov esi, PATCH_RODATA; call patch_add_plain
    jmp .Lce_ret

.Lcc_uefi_vendor:
    mov edi, HELPER_UEFI_VENDOR; mov esi, HBIT2_UEFI_VENDOR; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_mem_bytes:
    mov edi, HELPER_UEFI_MEM; mov esi, HBIT2_UEFI_MEM; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_imgh:
    mov edx, UEFI_DATA_IMGH
    jmp .Lcc_uefi_load_data
.Lcc_uefi_systab:
    mov edx, UEFI_DATA_SYSTAB
.Lcc_uefi_load_data:
    push rdx
    mov edi, 0x58B48; call emit_u24
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    pop rdx
    mov edi, ebx; mov esi, PATCH_DATA; call patch_add_plain
    jmp .Lce_ret

.Lcc_uefi_spec_maj:
    mov edi, 0x58B48; call emit_u24
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, ebx; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
    # mov eax, dword ptr [rax + 8]; shr eax, 16
    mov edi, 0xC108408B; call emit_u32; mov edi, 0x10E8; call emit_u16
    jmp .Lce_ret

.Lcc_uefi_spec_min:
    mov edi, 0x58B48; call emit_u24
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, ebx; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
    # mov eax, dword ptr [rax + 8]; and eax, 0xFFFF
    movabs rdi, 0xFFFF2508408B; call emit_u64
    jmp .Lce_ret

.Lcc_uefi_fw_rev:
    mov edi, 0x58B48; call emit_u24
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, ebx; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
    # mov eax, dword ptr [rax + 0x20]
    mov edi, 0x20408B; call emit_u24
    jmp .Lce_ret

.Lcc_uefi_clear:
    mov edi, 0xFF31; call emit_u16  # xor edi, edi
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_setcolor:
    mov r14d, 1
    jmp .Lcc_uefi_conctl_2arg
.Lcc_uefi_setcursor:
    mov r14d, 2
.Lcc_uefi_conctl_2arg:
    mov edi, 2; mov esi, 1; call .Lcc_uefi_eval_args  # rsi = arg0, rdx = arg1
    call emit_mov_edi_r14  # mov edi, op
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_en_cursor:
    call cg_expr_a
    movabs rdi, 0x3BFC68948; call emit_u64  # mov rsi, rax ; mov edi, 3
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_read_key:
    mov edi, 0xFF31; call emit_u16  # xor edi, edi
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_wait_key:
    mov edi, 0xBF; call emit_u8; mov edi, 1; call emit_u32     # mov edi, 1
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_sleep_ms:
    call cg_expr_a_to_rdi  # mov rdi, rax
    mov edi, HELPER_UEFI_STALL; mov esi, HBIT2_UEFI_STALL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_reboot:
    mov edi, 0xFF31; call emit_u16  # xor edi, edi (EfiResetCold)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_shutdown:
    mov edi, 0xBF; call emit_u8; mov edi, 2; call emit_u32     # mov edi, 2 (EfiResetShutdown)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_fexists:
    mov r14d, 0
    jmp .Lcc_uefi_fs_1arg
.Lcc_uefi_fsize:
    mov r14d, 1
.Lcc_uefi_fs_1arg:
    call cg_expr_a_to_rdi  # mov rdi, rax
    call emit_mov_edx_op; mov edi, r14d; call emit_u32                             # mov edx, op
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_readfile:
    call cg_expr_a_to_rdi  # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rsi  # rsi = &out_opt
    call emit_mov_edx_op; mov edi, 2; call emit_u32                                # mov edx, 2
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_cmdline:
    call emit_mov_edx_op; mov edi, 3; call emit_u32                                # mov edx, 3
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_bootimg:
    mov edi, 2; xor esi, esi; call .Lcc_uefi_eval_args  # rdi = path, rsi = cmdline
    mov edi, HELPER_UEFI_BOOT; mov esi, HBIT2_UEFI_BOOT; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_q:
    mov r14d, ebx
    sub r14d, BUILTIN_UEFI_GOP_W                               # op = 0..5
    call emit_mov_edi_r14  # mov edi, op
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_rect:
    mov edi, 5; xor esi, esi; call .Lcc_uefi_eval_args  # rdi=x, rsi=y, rdx=w, rcx=h, r8=rgb
    mov edi, HELPER_UEFI_BLT; mov esi, HBIT2_UEFI_BLT; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_alloc_pg:
    call cg_expr_a
    mov edi, 0x31C78948; call emit_u32; mov edi, 0xD2; call emit_u8  # mov rdi, rax ; xor edx, edx (op=0)
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_free_pg:
    mov r14d, 1
    jmp .Lcc_uefi_sys_2arg
.Lcc_uefi_loc_proto:
    mov r14d, 3
.Lcc_uefi_sys_2arg:
    mov edi, 2; xor esi, esi; call .Lcc_uefi_eval_args  # rdi = arg0, rsi = arg1
    call emit_mov_edx_op; mov edi, r14d; call emit_u32  # mov edx, op
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_exit_bs:
    call emit_mov_edx_op; mov edi, 2; call emit_u32     # mov edx, 2
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_time_q:
    mov r14d, ebx
    sub r14d, BUILTIN_UEFI_TIME_Y                              # field = 0..5
    call emit_mov_edi_r14  # mov edi, field
    mov edi, HELPER_UEFI_TIME; mov esi, HBIT2_UEFI_TIME; call emit_call_helper2
    jmp .Lce_ret

.Lcc_call_uefi_fs_rw:
    bts qword ptr [rip + g_used_helpers2], UEFI_FS_RW_BIT
    mov edi, HELPER_UEFI_FS_RW; xor esi, esi
    jmp emit_call_helper2

.Lcc_call_uefi_var:
    bts qword ptr [rip + g_used_helpers2], UEFI_VAR_BIT
    mov edi, HELPER_UEFI_VAR; xor esi, esi
    jmp emit_call_helper2

.Lcc_uefi_con_cols:
    mov edi, 0xBF; call emit_u8; mov edi, 4; call emit_u32
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_con_rows:
    mov edi, 0xBF; call emit_u8; mov edi, 5; call emit_u32
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_mcnt:
    mov edi, 0xBF; call emit_u8; mov edi, 6; call emit_u32
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_mode:
    mov edi, 0xBF; call emit_u8; mov edi, 7; call emit_u32
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_mw:
    mov r14d, 8; jmp .Lcc_uefi_gop_1arg
.Lcc_uefi_gop_mh:
    mov r14d, 9; jmp .Lcc_uefi_gop_1arg
.Lcc_uefi_gop_setm:
    mov r14d, 10
.Lcc_uefi_gop_1arg:
    call cg_expr_a
    call emit_mov_rsi_rax  # mov rsi, rax
    call emit_mov_edi_r14                             # mov edi, op
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_cfgtab:
    mov r14d, 4
    jmp .Lcc_uefi_sys_2arg

.Lcc_uefi_watchdog:
    call cg_expr_a
    movabs rdi, 0x5BAC78948; call emit_u64  # mov rdi, rax ; mov edx, 5
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_writefile:
    mov edi, 2; xor esi, esi; call .Lcc_uefi_eval_args  # rdi = path, rsi = data
    mov edi, 0xC931; call emit_u16  # xor ecx, ecx (op=0)
    call .Lcc_call_uefi_fs_rw
    jmp .Lce_ret

.Lcc_uefi_removefile:
    mov r14d, 1; jmp .Lcc_uefi_fs_rw_1arg
.Lcc_uefi_mkdir:
    mov r14d, 2
.Lcc_uefi_fs_rw_1arg:
    call cg_expr_a_to_rdi  # mov rdi, path
    call emit_mov_ecx_op; mov edi, r14d; call emit_u32                             # mov ecx, op
    call .Lcc_call_uefi_fs_rw
    jmp .Lce_ret

.Lcc_uefi_listdir:
    call cg_expr_a_to_rdi  # mov rdi, path
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rsi  # rsi = &out_vec
    call emit_mov_ecx_op; mov edi, 3; call emit_u32                                # mov ecx, 3
    call .Lcc_call_uefi_fs_rw
    jmp .Lce_ret

.Lcc_uefi_read_bytes:
    call cg_first_arg_push  # push path
    call .Lcc_uefi_next_arg
    mov rdi, r13; call .Lcc_push_u8buf                         # push ptr, push cap
    movabs rdi, 0x4B95F5E5A; call emit_u64  # pop rdx (cap) ; pop rsi (ptr) ; pop rdi (path) ; mov ecx, 4
    call .Lcc_call_uefi_fs_rw
    jmp .Lce_ret

.Lcc_uefi_write_bytes:
    call cg_first_arg_push  # push path
    call .Lcc_uefi_next_arg
    mov rdi, r13; call .Lcc_push_u8buf                         # push ptr, push cap
    call .Lcc_uefi_next_arg
    call cg_expr_r13                                           # rax = req_len
    movabs rdi, 0x5AC0310279C08548; call emit_u64  # test rax, rax ; jns +2 ; xor eax, eax ; pop rdx (cap)
    movabs rdi, 0x5ED0420F48D03948; call emit_u64  # cmp rax, rdx ; cmovb rdx, rax ; pop rsi (ptr)
    mov edi, 0x5B95F; call emit_u32; xor edi, edi; call emit_u16  # pop rdi (path) ; mov ecx, 5
    call .Lcc_call_uefi_fs_rw
    jmp .Lce_ret

.Lcc_uefi_getvar:
    call cg_expr_a_to_rdi  # mov rdi, name
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rsi  # rsi = &out_opt
    mov edi, 0xD231; call emit_u16  # xor edx, edx (op=0)
    call .Lcc_call_uefi_var
    jmp .Lce_ret

.Lcc_uefi_setvar:
    mov edi, 2; xor esi, esi; call .Lcc_uefi_eval_args  # rdi = name, rsi = val
    call emit_mov_edx_op; mov edi, 1; call emit_u32     # mov edx, 1
    call .Lcc_call_uefi_var
    jmp .Lce_ret

.Lcc_uefi_delvar:
    call cg_expr_a
    movabs rdi, 0x2BAC78948; call emit_u64  # mov rdi, name ; mov edx, 2
    call .Lcc_call_uefi_var
    jmp .Lce_ret

.Lcc_uefi_secboot:
    call emit_mov_edx_op; mov edi, 3; call emit_u32     # mov edx, 3
    call .Lcc_call_uefi_var
    jmp .Lce_ret

# Advance r13 to the next argument node index.
.Lcc_uefi_next_arg:
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    ret

# Evaluate edi (1..5) arguments from [r12 + NODE_OFF_A] left-to-right and place
# them into consecutive SysV ABI registers starting at esi (0=rdi, 1=rsi).
.Lcc_uefi_eval_args:
    push rbx
    push r14
    push r15
    mov r14d, edi
    mov r15d, esi
    mov ebx, r15d
    add ebx, r14d
    dec ebx
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lcc_uefi_ea_loop:
    cmp r14d, 1
    jle .Lcc_uefi_ea_last
    call cg_expr_r13_push
    call .Lcc_uefi_next_arg
    dec r14d
    jmp .Lcc_uefi_ea_loop
.Lcc_uefi_ea_last:
    call cg_expr_r13
    mov edi, 0xC78948                       # mov rdi, rax
    cmp ebx, 1; jne 1f; mov edi, 0xC68948; jmp 5f   # mov rsi, rax
1:  cmp ebx, 2; jne 2f; mov edi, 0xC28948; jmp 5f   # mov rdx, rax
2:  cmp ebx, 3; jne 3f; mov edi, 0xC18948; jmp 5f   # mov rcx, rax
3:  cmp ebx, 4; jne 5f; mov edi, 0xC08949           # mov r8, rax
5:  call emit_u24
.Lcc_uefi_ea_pop:
    dec ebx
    cmp ebx, r15d
    jl .Lcc_uefi_ea_done
    mov edi, 0x5F                           # pop rdi
    cmp ebx, 1; jne 6f; mov edi, 0x5E; jmp 9f       # pop rsi
6:  cmp ebx, 2; jne 7f; mov edi, 0x5A; jmp 9f       # pop rdx
7:  cmp ebx, 3; jne 9f; mov edi, 0x59               # pop rcx
9:  call emit_u8
    jmp .Lcc_uefi_ea_pop
.Lcc_uefi_ea_done:
    pop r15
    pop r14
    pop rbx
    ret

