# compiler/backend/x86_64/modules/driver_runtime_emit.inc — x86_64_codegen driver & helper dispatcher
cg_ensure_bufs:
    cmp qword ptr [rip + cg_brk_offs], 0
    jne 1f
    mov rdi, (JUMPS_MAX * 4) * 4 + (FN_VAR_MAX * 4) + (CG_TRAP_CAP * 32) + (CG_MAX_VARS * 16) + (CG_FACT_CAP * 24) + (CG_JS_CAP * 20)
    call sys_mmap_anon
    test rax, rax
    jns 9f
    jmp fatal_arena_oom
9:
    mov qword ptr [rip + cg_brk_offs], rax
    add rax, JUMPS_MAX * 4
    mov qword ptr [rip + cg_brk_depths], rax
    add rax, JUMPS_MAX * 4
    mov qword ptr [rip + cg_cnt_offs], rax
    add rax, JUMPS_MAX * 4
    mov qword ptr [rip + cg_cnt_depths], rax
    add rax, JUMPS_MAX * 4
    mov qword ptr [rip + cg_var_loc], rax
    add rax, FN_VAR_MAX * 4
    mov qword ptr [rip + cg_trap_tab], rax
    add rax, CG_TRAP_CAP * 32
    mov qword ptr [rip + cg_fact_lo], rax
    add rax, CG_MAX_VARS * 8
    mov qword ptr [rip + cg_fact_hi], rax
    add rax, CG_MAX_VARS * 8
    mov qword ptr [rip + cg_fact_log], rax
    add rax, CG_FACT_CAP * 24
    mov qword ptr [rip + cg_js_var], rax
    add rax, CG_JS_CAP * 4
    mov qword ptr [rip + cg_js_lo], rax
    add rax, CG_JS_CAP * 8
    mov qword ptr [rip + cg_js_hi], rax
1:  ret

# x86_64_codegen() -> rax (0 ok, -1 err)
.global x86_64_codegen
x86_64_codegen:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    call cg_ensure_bufs
    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + cg_avx2_bss_off], -1
    mov qword ptr [rip + cg_se_bss_off], -1
    mov qword ptr [rip + cg_obj_need_os_init], 0
    mov qword ptr [rip + cg_os_proc_init_off], -1
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + g_stdlib_ops], 0
    mov qword ptr [rip + g_prod_ops], 0
    mov qword ptr [rip + cg_loop_depth], 0
    mov qword ptr [rip + cg_sw_depth], 0
    mov qword ptr [rip + cg_brk_cnt], 0
    mov qword ptr [rip + cg_cnt_cnt], 0
    mov qword ptr [rip + cg_trap_cnt], 0
    lea rdi, [rip + cg_mod_trap]
    mov esi, MOD_MAX * 4
    call mem_zero
    lea rdi, [rip + g_helper_offs]
    mov esi, 1024
    call mem_zero
    call cg_detect_prog_mt

    # Relocatable object targets (--obj / --target linux-kernel) emit no _start and don't require main()
    cmp qword ptr [rip + g_target], TARGET_OBJ
    jne 1f
    cmp qword ptr [rip + g_os_used], 0
    je .Lcg_emit_fns
    mov qword ptr [rip + g_bss_size], 64
    # In --lib or --obj without a defined Luma main(), lazily populate argc/argv/envp from /proc/self (#222)
    lea rdi, [rip + .Lcg_main]
    mov esi, 4
    call sema_find_fn
    cmp rax, -1
    je 2f
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Lcg_emit_fns
2:  mov qword ptr [rip + cg_obj_need_os_init], 1
    jmp .Lcg_emit_fns
1:
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lcg_emit_fns

    mov rax, qword ptr [rip + g_test_fn_idx]
    cmp rax, -1
    jne .Lcg_has_main
    lea rdi, [rip + .Lcg_main]
    mov esi, 4
    call sema_find_fn
    cmp rax, -1
    jne .Lcg_has_main

    mov edi, TEXT_ERR_NO_MAIN
    call text_err
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .Lcg_ret

.Lcg_has_main:
    mov r12, rax

    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_uefi_entry
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_win64_entry

    # If os.argc/arg/env is used, reserve [bss+0..64) and capture argc/argv/envp at entry
    cmp qword ptr [rip + g_os_used], 0
    je .Lcg_skip_os_save
    mov qword ptr [rip + g_bss_size], 64
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_os_save_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_os_save_fbsd
    # Linux x86_64 _start stack: [rsp]=argc, rsp+8=argv, argv+argc*8+8=envp
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_os_save_lin_start]
    mov esi, .Lrt_os_save_lin_end - .Lrt_os_save_lin_start
    call emit_bytes
    lea edi, [r13 + .Losl_bss - .Lrt_os_save_lin_start + 3]
    mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    jmp .Lcg_skip_os_save
.Lcg_os_save_fbsd:
    # FreeBSD amd64 _start: rdi=&argc, rdi+8=argv, argv+argc*8+8=envp
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_os_save_fbsd_start]
    mov esi, .Lrt_os_save_fbsd_end - .Lrt_os_save_fbsd_start
    call emit_bytes
    lea edi, [r13 + .Losf_bss - .Lrt_os_save_fbsd_start + 3]
    mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    jmp .Lcg_skip_os_save
.Lcg_os_save_mac:
    call cg_save_main_args
.Lcg_skip_os_save:
    call cg_lx_startup

    # macOS LC_MAIN & FreeBSD amd64 _start enter with rsp % 16 == 8; align stack before calling main
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 10f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 1f
10: mov edi, 0xF0E48348; call emit_u32
1:
    # Linux/macOS _start: call main -> sys_exit
    mov edi, 0xE8; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, r12d
    call patch_add_plain

    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    je .Lcg_exit_zero

    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_exit_rax_start]
    mov esi, .Lrt_exit_rax_end - .Lrt_exit_rax_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_exit_rax_sys - .Lrt_exit_rax_start)]
    mov esi, 0x02000001
    call cg_patch_darwin_sys
    jmp .Lcg_emit_fns

.Lcg_exit_zero:
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_exit0_start]
    mov esi, .Lrt_exit0_end - .Lrt_exit0_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_exit0_sys - .Lrt_exit0_start)]
    mov esi, 0x02000001
    call cg_patch_darwin_sys
    jmp .Lcg_emit_fns

.Lcg_uefi_entry:
    # UEFI efi_main(rcx=ImageHandle, rdx=SystemTable) -> EFI_STATUS in rax
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_uefi_entry_start]
    mov esi, .Lrt_uefi_entry_end - .Lrt_uefi_entry_start
    call emit_bytes
    lea edi, [r13 + (.Lue_p_imgh - .Lrt_uefi_entry_start - 4)]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_IMGH; call patch_add_plain
    lea edi, [r13 + (.Lue_p_systab - .Lrt_uefi_entry_start - 4)]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
    lea edi, [r13 + (.Lue_p_conout - .Lrt_uefi_entry_start - 4)]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_CONOUT; call patch_add_plain
    lea edi, [r13 + (.Lue_p_rsp - .Lrt_uefi_entry_start - 4)]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_RSP; call patch_add_plain

    # call main
    mov edi, 0xE8; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, r12d
    call patch_add_plain

    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    jne .Lcg_uefi_epilogue
    # void main -> return EFI_SUCCESS (0): xor eax, eax (31 C0)
    mov edi, 0xC031; call emit_u16

.Lcg_uefi_epilogue:
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_uefi_exit_start]
    mov esi, .Lrt_uefi_exit_end - .Lrt_uefi_exit_start
    call emit_bytes
    lea edi, [r13 + .Luex_p_data - .Lrt_uefi_exit_start - 4]
    mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    jmp .Lcg_emit_fns

.Lcg_win64_entry:
    # Windows x64 entry: sub rsp, 40 (16B align + 32B shadow) -> SetConsoleOutputCP(65001) -> call main -> ExitProcess(rc)
    mov edi, 0x28EC8348; call emit_u32
    # Enable UTF-8 console output on hosted Windows startup (#214; harmless no-op on redirected handles)
    mov edi, 0xB9; call emit_u8             # mov ecx, 65001
    mov edi, 65001; call emit_u32
    mov edi, 0x15FF; call emit_u16          # call qword ptr [rip + IAT_SET_CONSOLE_CP]
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, ebx; mov esi, PATCH_IAT; mov edx, WIN_IAT_SET_CONSOLE_CP; call patch_add_plain
    test qword ptr [rip + g_os_used], 2
    jz .Lcg_win_call
    mov qword ptr [rip + g_bss_size], WIN_ARGS_TEXT + WIN_ARGS_BYTES
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lwin_save_begin]; mov esi, .Lwin_save_end - .Lwin_save_begin; call emit_bytes
    lea edi, [r13 + .Lwin_argv_base - .Lwin_save_begin + 3]; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    lea edi, [r13 + .Lwin_get_cmd - .Lwin_save_begin - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_CMD_LINE_W; call patch_add_plain
    lea edi, [r13 + .Lwin_utf8_cmd - .Lwin_save_begin - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WIDE_TO_UTF8; call patch_add_plain
.Lcg_win_call:
    mov edi, 0xE8; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, ebx; mov esi, PATCH_CALL_FN; mov edx, r12d; call patch_add_plain
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    jne 1f
    mov edi, 0xC931; call emit_u16  # xor ecx, ecx
    jmp 2f
1:  mov edi, 0xC189; call emit_u16  # mov ecx, eax
2:  mov edi, 0x15FF; call emit_u16  # call qword ptr [rip + IAT_EXIT_PROCESS]
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, ebx; mov esi, PATCH_IAT; mov edx, WIN_IAT_EXIT_PROCESS; call patch_add_plain

.Lcg_emit_fns:
    xor r12d, r12d
.Lcg_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lcg_emit_helpers
    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lcg_fn_next
    mov rdi, r12
    call cg_emit_fn
.Lcg_fn_next:
    inc r12
    jmp .Lcg_fn_loop

.Lcg_emit_helpers:
    mov rbx, qword ptr [rip + g_used_helpers]
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    jz 1f
    or rbx, HBIT_TRAP
    mov qword ptr [rip + g_used_helpers], rbx
1:  lea r12, [rip + g_helper_offs]

    bt qword ptr [rip + g_used_helpers2], SUM_PREFIX_BIT
    jnc .Lcg_sum_done
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SUM_PREFIX * 8], r13
    lea rdi, [rip + .Lsum_prefix]; mov esi, .Lsum_avx2_bss - .Lsum_prefix; call emit_bytes
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne .Lcg_sum_sse
    lea rdi, [rip + .Lsum_avx2_bss]; mov esi, .Lsum_sse - .Lsum_avx2_bss; call emit_bytes
    call cg_get_avx2_bss_off
    mov rdx, rax
    lea edi, [r13 + .Lsum_avx2_bss - .Lsum_prefix + 3]
    mov esi, PATCH_BSS; call patch_add_plain
.Lcg_sum_sse:
    lea rdi, [rip + .Lsum_sse]; mov esi, .Lsum_prefix_end - .Lsum_sse; call emit_bytes
.Lcg_sum_done:

    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lcg_emit_helpers_kernel
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_emit_helpers_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_emit_helpers_win64

    # Emit shared POSIX stdout write-all helper into unused HELPER_WIN_WRITE slot (#171, #172)
    test rbx, HBIT_PRINT_STR | HBIT_PRINT_NL | HBIT_PRINT_I64 | HBIT_PRINT_BOOL | HBIT_PRINT_U64 | HBIT_PRINT_F64
    jz .Lcg_h0
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_WIN_WRITE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_pw_bsd
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_pw_bsd
    lea rdi, [rip + .Lrt_posix_wr_lin_start]
    mov esi, .Lrt_posix_wr_lin_end - .Lrt_posix_wr_lin_start
    call emit_bytes
    jmp .Lcg_h0
.Lcg_pw_bsd:
    lea rdi, [rip + .Lrt_posix_wr_bsd_start]
    mov esi, .Lrt_posix_wr_bsd_end - .Lrt_posix_wr_bsd_start
    call emit_bytes
    lea rdi, [r13 + (.Lpw_bsd_sys_w - .Lrt_posix_wr_bsd_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
    lea rdi, [r13 + (.Lpw_bsd_sys_e - .Lrt_posix_wr_bsd_start)]
    mov esi, 0x02000001
    call cg_patch_darwin_sys
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne .Lcg_h0
    mov rax, qword ptr [rip + g_code_buf]
    mov dword ptr [rax + r13 + (.Lpw_bsd_sys_p - .Lrt_posix_wr_bsd_start) + 1], 209

.Lcg_h0:
    test rbx, HBIT_PRINT_STR
    jz .Lcg_h1
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_STR * 8], r13
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_h0_bsd
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_h0_bsd
    lea rdi, [rip + .Lrt_print_cstr_lin_start]
    mov esi, .Lrt_print_cstr_lin_end - .Lrt_print_cstr_lin_start
    call emit_bytes
    lea edi, [r13 + (.Lpcl_p_wr1 - .Lrt_print_cstr_lin_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
    lea edi, [r13 + (.Lpcl_p_wr2 - .Lrt_print_cstr_lin_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
    jmp .Lcg_h1
.Lcg_h0_bsd:
    lea rdi, [rip + .Lrt_print_cstr_bsd_start]
    mov esi, .Lrt_print_cstr_bsd_end - .Lrt_print_cstr_bsd_start
    call emit_bytes
    lea edi, [r13 + (.Lpcb_p_wr1 - .Lrt_print_cstr_bsd_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
    lea edi, [r13 + (.Lpcb_p_wr2 - .Lrt_print_cstr_bsd_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
    lea rdi, [r13 + (.Lpcb_sys_wv - .Lrt_print_cstr_bsd_start)]
    mov esi, 0x02000079
    call cg_patch_darwin_sys
    lea rdi, [r13 + (.Lpcb_sys_e - .Lrt_print_cstr_bsd_start)]
    mov esi, 0x02000001
    call cg_patch_darwin_sys
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne .Lcg_h1
    mov rax, qword ptr [rip + g_code_buf]
    mov dword ptr [rax + r13 + (.Lpcb_sys_p - .Lrt_print_cstr_bsd_start) + 1], 209
.Lcg_h1:
    test rbx, HBIT_PRINT_NL
    jz .Lcg_h2
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_NL * 8], r13
    lea rdi, [rip + .Lrt_print_nl_start]
    mov esi, .Lrt_print_nl_end - .Lrt_print_nl_start
    call emit_bytes
    lea edi, [r13 + (.Lrt_print_nl_wr - .Lrt_print_nl_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_h2:
    test rbx, HBIT_PRINT_I64
    jz .Lcg_h5
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_I64 * 8], r13
    lea rdi, [rip + .Lrt_print_i64_start]
    mov esi, .Lrt_print_i64_end - .Lrt_print_i64_start
    call emit_bytes
    lea edi, [r13 + (.Lrt_print_i64_wr - .Lrt_print_i64_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_h5:
    test rbx, HBIT_PAR_FOR
    jz .Lcg_h6
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 63
    and rax, -64
    push rax
    add rax, 0x1200
    mov qword ptr [rip + g_bss_size], rax
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PAR_FOR * 8], r13
    lea rdi, [rip + .Lrt_par_for_start]
    mov esi, .Lrt_par_for_end - .Lrt_par_for_start
    call emit_bytes
    lea edi, [r13 + .Lpf_bss - .Lrt_par_for_start + 3]
    mov esi, PATCH_BSS
    pop rdx
    call patch_add_plain
    lea edi, [r13 + .Lpf_tls - .Lrt_par_for_start - 4]
    lea esi, [r13 + .Lpf_tls - .Lrt_par_for_start]
    lea rdx, [rip + .Lrt_tls_rsi]
    call cg_lx_thread
.Lcg_h6:
    test rbx, HBIT_PAR_BINREC
    jz .Lcg_h6b
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PAR_BINREC * 8], rax
    lea rdi, [rip + .Lrt_par_binrec_start]
    mov esi, .Lrt_par_binrec_end - .Lrt_par_binrec_start
    call emit_bytes
.Lcg_h6b:
    test rbx, HBIT_PAR_SLICE_DC
    jz .Lcg_h6c
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PAR_SLICE_DC * 8], r13
    lea rdi, [rip + .Lrt_par_slice_dc_start]
    mov esi, .Lrt_par_slice_dc_end - .Lrt_par_slice_dc_start
    call emit_bytes
    lea edi, [r13 + .Lsdc_c1 - .Lrt_par_slice_dc_start + 1]
    mov esi, PATCH_HELPER; mov edx, HELPER_PAR_FOR; call patch_add_plain
    lea edi, [r13 + .Lsdc_c2 - .Lrt_par_slice_dc_start + 1]
    mov esi, PATCH_HELPER; mov edx, HELPER_PAR_FOR; call patch_add_plain
.Lcg_h6c:
    test rbx, HBIT_PAR_ACCEPT
    jz .Lcg_h7
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PAR_ACCEPT * 8], rax
    lea rdi, [rip + .Lrt_par_accept_start]
    mov esi, .Lrt_par_accept_end - .Lrt_par_accept_start
    call emit_bytes
    mov rax, qword ptr [r12 + HELPER_PAR_ACCEPT * 8]
    lea edi, [rax + .Lpa_tls - .Lrt_par_accept_start - 4]
    lea esi, [rax + .Lpa_tls - .Lrt_par_accept_start]
    lea rdx, [rip + .Lrt_tls_rsi]
    call cg_lx_thread
.Lcg_h7:
    test rbx, HBIT_PRINT_BOOL
    jz .Lcg_h8
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], r13
    lea rdi, [rip + .Lrt_print_bool_start]
    mov esi, .Lrt_print_bool_end - .Lrt_print_bool_start
    call emit_bytes
    lea edi, [r13 + (.Lrt_print_bool_wr - .Lrt_print_bool_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_h8:
    test rbx, HBIT_PRINT_U64
    jz .Lcg_h9
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_U64 * 8], r13
    lea rdi, [rip + .Lrt_print_u64_start]
    mov esi, .Lrt_print_u64_end - .Lrt_print_u64_start
    call emit_bytes
    lea edi, [r13 + (.Lrt_print_u64_wr - .Lrt_print_u64_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_h9:
    test rbx, HBIT_PRINT_F64
    jz .Lcg_h9p
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_F64 * 8], r13
    lea rdi, [rip + .Lrt_print_f64_start]
    mov esi, .Lrt_print_f64_end - .Lrt_print_f64_start
    call emit_bytes
    lea edi, [r13 + (.Lrt_print_f64_wr - .Lrt_print_f64_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_h9p:
    test rbx, HBIT_PANIC
    jz .Lcg_h9b
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov r13, rax
    lea rdi, [rip + .Lrt_panic_start]
    mov esi, .Lrt_panic_end - .Lrt_panic_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_panic_sys_w - .Lrt_panic_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
    lea rdi, [r13 + (.Lrt_panic_sys_e - .Lrt_panic_start)]
    mov esi, 0x02000001
    call cg_patch_darwin_sys
.Lcg_h9b:
    test rbx, HBIT_TRAP
    jz .Lcg_emit_common_helpers
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_TRAP * 8], rax
    mov r13, rax
    lea rdi, [rip + .Lrt_trap721_start]
    mov esi, .Lrt_trap721_end - .Lrt_trap721_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_trap721_sys_w - .Lrt_trap721_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
    lea rdi, [r13 + (.Lrt_trap721_sys_e - .Lrt_trap721_start)]
    mov esi, 0x02000001
    call cg_patch_darwin_sys
    mov rdi, r13
    mov esi, .Ltr721_path - .Lrt_trap721_start
    call cg_emit_trap_mods
    jmp .Lcg_emit_common_helpers

.Lcg_emit_helpers_kernel:
    test rbx, HBIT_PRINT_STR | HBIT_PRINT_NL | HBIT_PRINT_I64 | HBIT_PRINT_BOOL | HBIT_PRINT_U64 | HBIT_PRINT_F64
    jz .Lcg_kh3
    mov edi, TEXT_ERR_KERNEL_PRINT
    call text_err
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .Lcg_ret
.Lcg_kh3:
    test rbx, HBIT_PANIC
    jz .Lcg_kh4
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov edi, 0xB0F; call emit_u16
.Lcg_kh4:
    test rbx, HBIT_TRAP
    jz .Lcg_emit_common_helpers
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_TRAP * 8], rax
    # Point all per-module trap entries (multi-file builds) to the same ud2
    lea rcx, [rip + cg_mod_trap]
    lea edx, [eax + 1]
    xor r8d, r8d
1:  cmp r8, qword ptr [rip + g_mod_count]
    jae 2f
    mov dword ptr [rcx + r8 * 4], edx
    inc r8
    jmp 1b
2:  # Freestanding kernel trap: ud2 (0F 0B), zero syscalls
    mov edi, 0xB0F; call emit_u16
    jmp .Lcg_emit_common_helpers

.Lcg_emit_helpers_uefi:
    test rbx, HBIT_PRINT_STR | HBIT_PRINT_NL | HBIT_PRINT_I64 | HBIT_PRINT_BOOL | HBIT_PRINT_U64 | HBIT_PRINT_F64 | HBIT_TRAP | HBIT_PANIC
    jz 2f
    or rbx, HBIT_UEFI_WRITE
2:  mov qword ptr [rip + g_used_helpers], rbx
.Lcg_uh0:
    test rbx, HBIT_PRINT_STR
    jz .Lcg_uh1
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_STR * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_cstr_start]
    mov esi, .Lrt_uefi_print_cstr_end - .Lrt_uefi_print_cstr_start
    call emit_bytes
    lea edi, [r13 + (.Lupc_p_write - .Lrt_uefi_print_cstr_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
    lea edi, [r13 + (.Lupc_p_write2 - .Lrt_uefi_print_cstr_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
    lea edi, [r13 + (.Lupc_p_write3 - .Lrt_uefi_print_cstr_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
    lea edi, [r13 + (.Lupc_p_write4 - .Lrt_uefi_print_cstr_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
.Lcg_uh1:
    test rbx, HBIT_PRINT_NL
    jz .Lcg_uh2
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_NL * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_nl_start]
    mov esi, .Lrt_uefi_print_nl_end - .Lrt_uefi_print_nl_start
    call emit_bytes
    lea edi, [r13 + (.Lupnl_p_write - .Lrt_uefi_print_nl_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
.Lcg_uh2:
    test rbx, HBIT_PRINT_I64
    jz .Lcg_uh5
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_I64 * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_i64_start]
    mov esi, .Lrt_uefi_print_i64_end - .Lrt_uefi_print_i64_start
    call emit_bytes
    lea edi, [r13 + (.Lupi_p_write - .Lrt_uefi_print_i64_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
.Lcg_uh5:
    test rbx, HBIT_PRINT_BOOL
    jz .Lcg_uh6
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_bool_start]
    mov esi, .Lrt_uefi_print_bool_end - .Lrt_uefi_print_bool_start
    call emit_bytes
    lea edi, [r13 + (.Lupb_p_write - .Lrt_uefi_print_bool_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
.Lcg_uh6:
    test rbx, HBIT_PRINT_U64
    jz .Lcg_uh6f
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_U64 * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_u64_start]
    mov esi, .Lrt_uefi_print_u64_end - .Lrt_uefi_print_u64_start
    call emit_bytes
    lea edi, [r13 + (.Lupu_p_write - .Lrt_uefi_print_u64_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
.Lcg_uh6f:
    test rbx, HBIT_PRINT_F64
    jz .Lcg_uh7
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_F64 * 8], r13
    lea rdi, [rip + .Lrt_print_f64_start]
    mov esi, .Lrt_print_f64_end - .Lrt_print_f64_start
    call emit_bytes
    lea edi, [r13 + (.Lrt_print_f64_wr - .Lrt_print_f64_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
.Lcg_uh7:
    test rbx, HBIT_TRAP
    jz .Lcg_uh8
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_TRAP * 8], r13
    lea rdi, [rip + .Lrt_uefi_trap721_start]
    mov esi, .Lrt_uefi_trap721_end - .Lrt_uefi_trap721_start
    call emit_bytes
    lea edi, [r13 + (.Lutr721_p_write - .Lrt_uefi_trap721_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
    lea edi, [r13 + (.Lutr721_p_data - .Lrt_uefi_trap721_start - 4)]
    mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov rdi, r13
    mov esi, .Lutr721_path_end - .Lrt_uefi_trap721_start - 7
    call cg_emit_trap_mods
.Lcg_uh8:
    test rbx, HBIT_PANIC
    jz .Lcg_uh9
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PANIC * 8], r13
    lea rdi, [rip + .Lrt_uefi_panic_start]
    mov esi, .Lrt_uefi_panic_end - .Lrt_uefi_panic_start
    call emit_bytes
    lea edi, [r13 + (.Lupn_p_write - .Lrt_uefi_panic_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; call patch_add_plain
    lea edi, [r13 + (.Lupn_p_data - .Lrt_uefi_panic_start - 4)]
    mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
.Lcg_uh9:
    test rbx, HBIT_UEFI_WRITE
    jz .Lcg_uh10
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_WRITE * 8], r13
    lea rdi, [rip + .Lrt_uefi_write_start]
    mov esi, .Lrt_uefi_write_end - .Lrt_uefi_write_start
    call emit_bytes
    lea edi, [r13 + .Luw_p_conout - .Lrt_uefi_write_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_CONOUT; call patch_add_plain
.Lcg_uh10:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_VENDOR
    jz .Lcg_uh11
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_VENDOR * 8], r13
    lea rdi, [rip + .Lrt_uefi_vendor_start]
    mov esi, .Lrt_uefi_vendor_end - .Lrt_uefi_vendor_start
    call emit_bytes
    lea edi, [r13 + .Luv_p_buf - .Lrt_uefi_vendor_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_VENDOR; call patch_add_plain
    lea edi, [r13 + .Luv_p_systab - .Lrt_uefi_vendor_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
.Lcg_uh11:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_MEM
    jz .Lcg_uh12
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_MEM * 8], r13
    lea rdi, [rip + .Lrt_uefi_mem_start]
    mov esi, .Lrt_uefi_mem_end - .Lrt_uefi_mem_start
    call emit_bytes
    lea edi, [r13 + .Lum_p_systab - .Lrt_uefi_mem_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
.Lcg_uh12:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_CONCTL
    jz .Lcg_uh13
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_CONCTL * 8], r13
    lea rdi, [rip + .Lrt_uefi_conctl_start]
    mov esi, .Lrt_uefi_conctl_end - .Lrt_uefi_conctl_start
    call emit_bytes
    lea edi, [r13 + .Lucc_p_conout - .Lrt_uefi_conctl_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_CONOUT; call patch_add_plain
.Lcg_uh13:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_KEY
    jz .Lcg_uh14
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_KEY * 8], r13
    lea rdi, [rip + .Lrt_uefi_key_start]
    mov esi, .Lrt_uefi_key_end - .Lrt_uefi_key_start
    call emit_bytes
    lea edi, [r13 + .Luk_p_systab - .Lrt_uefi_key_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
.Lcg_uh14:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_STALL
    jz .Lcg_uh15
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_STALL * 8], r13
    lea rdi, [rip + .Lrt_uefi_stall_start]
    mov esi, .Lrt_uefi_stall_end - .Lrt_uefi_stall_start
    call emit_bytes
    lea edi, [r13 + .Lus_p_systab - .Lrt_uefi_stall_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
.Lcg_uh15:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_RESET
    jz .Lcg_uh16
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_RESET * 8], r13
    lea rdi, [rip + .Lrt_uefi_reset_start]
    mov esi, .Lrt_uefi_reset_end - .Lrt_uefi_reset_start
    call emit_bytes
    lea edi, [r13 + .Lur_p_systab - .Lrt_uefi_reset_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
.Lcg_uh16:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_FS
    jz .Lcg_uh17
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_FS * 8], r13
    lea rdi, [rip + .Lrt_uefi_fs_start]
    mov esi, .Lrt_uefi_fs_end - .Lrt_uefi_fs_start
    call emit_bytes
    lea edi, [r13 + .Lufs_p_imgh - .Lrt_uefi_fs_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_IMGH; call patch_add_plain
    lea edi, [r13 + .Lufs_p_systab - .Lrt_uefi_fs_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
    lea edi, [r13 + .Lufs_p_talloc1 - .Lrt_uefi_fs_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_TRY_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lufs_p_talloc2 - .Lrt_uefi_fs_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_TRY_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lufs_p_empty - .Lrt_uefi_fs_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SIZE - 1; call patch_add_plain
.Lcg_uh17:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_BOOT
    jz .Lcg_uh18
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_BOOT * 8], r13
    lea rdi, [rip + .Lrt_uefi_boot_start]
    mov esi, .Lrt_uefi_boot_end - .Lrt_uefi_boot_start
    call emit_bytes
    lea edi, [r13 + .Lub_p_imgh - .Lrt_uefi_boot_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_IMGH; call patch_add_plain
    lea edi, [r13 + .Lub_p_systab - .Lrt_uefi_boot_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
.Lcg_uh18:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_GOP
    jz .Lcg_uh19
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_GOP * 8], r13
    lea rdi, [rip + .Lrt_uefi_gop_start]
    mov esi, .Lrt_uefi_gop_end - .Lrt_uefi_gop_start
    call emit_bytes
    lea edi, [r13 + .Lug_p_data - .Lrt_uefi_gop_start - 4]
    mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
.Lcg_uh19:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_SYS
    jz .Lcg_uh20
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_SYS * 8], r13
    lea rdi, [rip + .Lrt_uefi_sys_start]
    mov esi, .Lrt_uefi_sys_end - .Lrt_uefi_sys_start
    call emit_bytes
    lea edi, [r13 + .Lusy_p_data - .Lrt_uefi_sys_start - 4]
    mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
.Lcg_uh20:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_TIME
    jz .Lcg_uh21
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_TIME * 8], r13
    lea rdi, [rip + .Lrt_uefi_time_start]
    mov esi, .Lrt_uefi_time_end - .Lrt_uefi_time_start
    call emit_bytes
    lea edi, [r13 + .Lut_p_systab - .Lrt_uefi_time_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
.Lcg_uh21:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_BLT
    jz .Lcg_uh22
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_BLT * 8], r13
    lea rdi, [rip + .Lrt_uefi_blt_start]
    mov esi, .Lrt_uefi_blt_end - .Lrt_uefi_blt_start
    call emit_bytes
    lea edi, [r13 + .Lublt_p_data - .Lrt_uefi_blt_start - 4]
    mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
.Lcg_uh22:
    bt qword ptr [rip + g_used_helpers2], UEFI_FS_RW_BIT
    jnc .Lcg_uh23
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_FS_RW * 8], r13
    lea rdi, [rip + .Lrt_uefi_fs_rw_start]
    mov esi, .Lrt_uefi_fs_rw_end - .Lrt_uefi_fs_rw_start
    call emit_bytes
    lea edi, [r13 + .Lufsrw_p_vfree - .Lrt_uefi_fs_rw_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; call patch_add_plain
    lea edi, [r13 + .Lufsrw_p_imgh - .Lrt_uefi_fs_rw_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_IMGH; call patch_add_plain
    lea edi, [r13 + .Lufsrw_p_systab - .Lrt_uefi_fs_rw_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
    lea edi, [r13 + .Lufsrw_p_salloc - .Lrt_uefi_fs_rw_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lufsrw_p_vpush - .Lrt_uefi_fs_rw_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; call patch_add_plain
.Lcg_uh23:
    bt qword ptr [rip + g_used_helpers2], UEFI_VAR_BIT
    jnc .Lcg_emit_common_helpers
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_VAR * 8], r13
    lea rdi, [rip + .Lrt_uefi_var_start]
    mov esi, .Lrt_uefi_var_end - .Lrt_uefi_var_start
    call emit_bytes
    lea edi, [r13 + .Luvr_p_systab - .Lrt_uefi_var_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; call patch_add_plain
    lea edi, [r13 + .Luvr_p_talloc - .Lrt_uefi_var_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_TRY_ALLOC; call patch_add_plain
    jmp .Lcg_emit_common_helpers

# --- Windows x86_64 PE32+ Console Runtime Helpers (kernel32.dll IAT, zero libc) ---
.Lcg_emit_helpers_win64:
    test rbx, HBIT_PRINT_STR | HBIT_PRINT_NL | HBIT_PRINT_I64 | HBIT_PRINT_BOOL | HBIT_PRINT_U64 | HBIT_PRINT_F64
    jz 2f
    bts rbx, HELPER_WIN_WRITE
2:  mov qword ptr [rip + g_used_helpers], rbx

    test rbx, HBIT_PRINT_STR
    jz .Lcg_wh1
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_STR * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_cstr_start]
    mov esi, .Lrt_uefi_print_cstr_end - .Lrt_uefi_print_cstr_start
    call emit_bytes
    lea edi, [r13 + .Lupc_p_write - .Lrt_uefi_print_cstr_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
    lea edi, [r13 + .Lupc_p_write2 - .Lrt_uefi_print_cstr_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
    lea edi, [r13 + .Lupc_p_write3 - .Lrt_uefi_print_cstr_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
    lea edi, [r13 + .Lupc_p_write4 - .Lrt_uefi_print_cstr_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_wh1:
    test rbx, HBIT_PRINT_NL
    jz .Lcg_wh2
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_NL * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_nl_start]
    mov esi, .Lrt_uefi_print_nl_end - .Lrt_uefi_print_nl_start
    call emit_bytes
    lea edi, [r13 + .Lupnl_p_write - .Lrt_uefi_print_nl_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_wh2:
    test rbx, HBIT_PRINT_I64
    jz .Lcg_wh5
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_I64 * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_i64_start]
    mov esi, .Lrt_uefi_print_i64_end - .Lrt_uefi_print_i64_start
    call emit_bytes
    lea edi, [r13 + .Lupi_p_write - .Lrt_uefi_print_i64_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_wh5:
    test rbx, HBIT_PRINT_BOOL
    jz .Lcg_wh6
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_bool_start]
    mov esi, .Lrt_uefi_print_bool_end - .Lrt_uefi_print_bool_start
    call emit_bytes
    lea edi, [r13 + .Lupb_p_write - .Lrt_uefi_print_bool_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_wh6:
    test rbx, HBIT_PRINT_U64
    jz .Lcg_wh6f
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_U64 * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_u64_start]
    mov esi, .Lrt_uefi_print_u64_end - .Lrt_uefi_print_u64_start
    call emit_bytes
    lea edi, [r13 + .Lupu_p_write - .Lrt_uefi_print_u64_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_wh6f:
    test rbx, HBIT_PRINT_F64
    jz .Lcg_wh7
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_F64 * 8], r13
    lea rdi, [rip + .Lrt_print_f64_start]
    mov esi, .Lrt_print_f64_end - .Lrt_print_f64_start
    call emit_bytes
    lea edi, [r13 + (.Lrt_print_f64_wr - .Lrt_print_f64_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; call patch_add_plain
.Lcg_wh7:
    test rbx, HBIT_TRAP
    jz .Lcg_wh8
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_TRAP * 8], r13
    lea rdi, [rip + .Lrt_win_trap721_start]
    mov esi, .Lrt_win_trap721_end - .Lrt_win_trap721_start
    call emit_bytes
    lea edi, [r13 + .Lwtr721_p_gsh - .Lrt_win_trap721_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_STD_HANDLE; call patch_add_plain
    lea edi, [r13 + .Lwtr721_p_wf - .Lrt_win_trap721_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; call patch_add_plain
    lea edi, [r13 + .Lwtr721_p_exit - .Lrt_win_trap721_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_EXIT_PROCESS; call patch_add_plain
    mov rdi, r13
    mov esi, .Lwtr721_path_end - .Lrt_win_trap721_start - 7
    call cg_emit_trap_mods
.Lcg_wh8:
    test rbx, HBIT_PANIC
    jz .Lcg_wh9
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PANIC * 8], r13
    lea rdi, [rip + .Lrt_win_panic_start]
    mov esi, .Lrt_win_panic_end - .Lrt_win_panic_start
    call emit_bytes
    lea edi, [r13 + .Lwpn_p_gsh - .Lrt_win_panic_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_STD_HANDLE; call patch_add_plain
    lea edi, [r13 + .Lwpn_p_wf - .Lrt_win_panic_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; call patch_add_plain
    lea edi, [r13 + .Lwpn_p_exit - .Lrt_win_panic_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_EXIT_PROCESS; call patch_add_plain
.Lcg_wh9:
    bt rbx, HELPER_WIN_WRITE
    jnc .Lcg_emit_common_helpers
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_WIN_WRITE * 8], r13
    lea rdi, [rip + .Lrt_win_write_start]
    mov esi, .Lrt_win_write_end - .Lrt_win_write_start
    call emit_bytes
    lea edi, [r13 + .Lww_p_gsh - .Lrt_win_write_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_STD_HANDLE; call patch_add_plain
    lea edi, [r13 + .Lww_p_wf - .Lrt_win_write_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; call patch_add_plain

.Lcg_emit_common_helpers:
    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # strEq & string runtime helpers (zero syscalls; work on every hosted target)
    bt rbx, HELPER_MAP_SET;    jc 20f
    bt rbx, HELPER_MAP_GET;    jc 20f
    bt rbx, HELPER_MAP_REMOVE; jnc 21f
20: bts rbx, HELPER_STR_EQ
21: test rbx, HBIT_STR_EQ
    jz .Lcg_ch_str
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    lea rdi, [rip + .Lrt_str_eq_start]
    mov esi, .Lrt_str_eq_end - .Lrt_str_eq_start
    call emit_bytes

.Lcg_ch_str:
    # Transitive dependencies from extended helpers (g_used_helpers2)
    mov r13, qword ptr [rip + g_used_helpers2]
    test r13, HBIT2_FS_LIST_DIR
    jz 81f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
    bts rbx, HELPER_VEC_FREE
81: test r13, HBIT2_OS_MISC
    jz 82f
    bts rbx, HELPER_STR_ALLOC
82: test r13, HBIT2_OS_EXEC
    jz 83f
    bts rbx, HELPER_SB_APPEND
    bts rbx, HELPER_SB_TO_STR
    bts rbx, HELPER_VEC_FREE
    bts rbx, HELPER_STR_ALLOC
83: test r13, HBIT2_STR_EXT
    jz 84f
    bts rbx, HELPER_STR_ALLOC
84: test r13, HBIT2_JSON_OP
    jz 85f
    bts rbx, HELPER_STR_ALLOC
85: test r13, HBIT2_REGEX_OP
    jz 851f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
851: bt r13, STDLIB_EXT_BIT
    jnc 852f
    bts rbx, HELPER_STR_ALLOC
852: bt r13, UEFI_FS_RW_BIT
    jnc 86f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
    bts rbx, HELPER_VEC_FREE
86:
    # Transitive dependencies for Map/Set, Vec<T>, StringBuilder, str.split/trim/replace/case, fs.readLine, and strings
    bt rbx, HELPER_MAP_SET; jnc 9f
    bts rbx, HELPER_VEC_GROW
    bts rbx, HELPER_VEC_FREE
9:  bt rbx, HELPER_STR_TRIM;    jc 91f
    bt rbx, HELPER_STR_REPLACE; jc 91f
    bt rbx, HELPER_STR_CASE;    jnc 92f
91: bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
92: bt rbx, HELPER_FS_READ_LINE; jnc 10f
    bts rbx, HELPER_SB_APPEND_BYTE
    bts rbx, HELPER_SB_TO_STR
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_FREE
10: bt rbx, HELPER_STR_SPLIT; jnc 11f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
    bts rbx, HELPER_VEC_FREE
11: bt rbx, HELPER_SB_APPEND_INT; jnc 12f
    bts rbx, HELPER_VEC_GROW
12: bt rbx, HELPER_SB_APPEND; jnc 13f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_VEC_GROW
13: bt rbx, HELPER_SB_APPEND_BYTE; jc 14f
    bt rbx, HELPER_VEC_PUSH;       jc 14f
    bt rbx, HELPER_VEC_CLONE;      jnc 15f
14: bts rbx, HELPER_VEC_GROW
15: bt rbx, HELPER_SB_TO_STR; jnc 16f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_GROW
16: bt rbx, HELPER_STR_CONCAT;   jc 1f
    bt rbx, HELPER_STR_SLICE;    jc 1f
    bt rbx, HELPER_I64_TO_STR;   jc 1f
    bt rbx, HELPER_U64_TO_STR;   jc 1f
    bt rbx, HELPER_F64_TO_STR;   jc 1f
    bt rbx, HELPER_FS_READ_FILE; jc 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne 2f
    bt rbx, HELPER_OS_ENV;       jnc 2f
1:  bts rbx, HELPER_STR_ALLOC
2:  bt rbx, HELPER_STR_SLICE;    jc 3f
    bt rbx, HELPER_STR_ENDS;     jnc 4f
3:  bts rbx, HELPER_STR_LEN
4:  test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    jz 40f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_FREE
40: cmp qword ptr [rip + g_target], TARGET_UEFI
    jne 41f
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_FS
    jnz 401f
    bt qword ptr [rip + g_used_helpers2], UEFI_VAR_BIT
    jnc 41f
401: bts rbx, HELPER_STR_ALLOC
41: mov qword ptr [rip + g_used_helpers], rbx

    bt rbx, HELPER_STR_ALLOC
    jnc .Lcg_ch_slen
    bts rbx, HELPER_VEC_GROW
    bts qword ptr [rip + g_used_helpers], HELPER_VEC_GROW
    mov rax, qword ptr [rip + g_bss_size]
    cmp qword ptr [rip + g_target], TARGET_UEFI
    jne 5f
    cmp rax, UEFI_DATA_SIZE
    jae 5f
    mov eax, UEFI_DATA_SIZE
5:  add rax, 63
    and rax, -64
    mov qword ptr [rip + cg_str_arena_bss_off], rax
    push rax
    add rax, 0x100000
    mov qword ptr [rip + g_bss_size], rax
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ALLOC * 8], r13
    lea rdi, [rip + .Lrt_str_alloc_start]
    mov esi, .Lrt_str_alloc_end - .Lrt_str_alloc_start
    call emit_bytes
    lea edi, [r13 + .Lsa_bss - .Lrt_str_alloc_start + 3]
    mov esi, PATCH_BSS; pop rdx; call patch_add_plain
    lea edi, [r13 + .Lsa_grow - .Lrt_str_alloc_start - 4]
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je 61f
    cmp qword ptr [rip + g_target], TARGET_UEFI
    jne 6f
    # Route UEFI slab refill through .Luefi_slab to record &arena_hdr in UEFI_DATA_ARENA_HEAD.
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, .Lrt_str_alloc_end - .Lsa_grow
    mov dword ptr [rax + rdi], ecx
    mov r14, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Luefi_slab]
    mov esi, .Luefi_slab_end - .Luefi_slab; call emit_bytes
    lea edi, [r14 + .Lus_p_ahead - .Luefi_slab - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_ARENA_HEAD; call patch_add_plain
    mov edi, dword ptr [rip + g_code_len]; sub edi, 4
    jmp 6f
61: # Route the slab allocation through the Linux refill path below.
    # Its final jump shares the existing Vec allocation fallback.
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, .Lrt_str_alloc_end - .Lsa_grow
    mov dword ptr [rax + rdi], ecx
    lea rdi, [rip + .Llin_slab]
    mov esi, .Llin_slab_end - .Llin_slab; call emit_bytes
    mov edi, dword ptr [rip + g_code_len]; sub edi, 4
6:
    mov esi, PATCH_HELPER
    mov edx, HELPER_VEC_GROW
    call patch_add_plain
    # Emit fallible UEFI string-arena allocator when UEFI_FS or UEFI_VAR is used
    cmp qword ptr [rip + g_target], TARGET_UEFI
    jne .Lcg_ch_slen
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_FS
    jnz 62f
    bt qword ptr [rip + g_used_helpers2], UEFI_VAR_BIT
    jnc .Lcg_ch_slen
62: mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_TRY_ALLOC * 8], r13
    lea rdi, [rip + .Lrt_uefi_try_alloc_start]
    mov esi, .Lrt_uefi_try_alloc_end - .Lrt_uefi_try_alloc_start
    call emit_bytes
    lea edi, [r13 + .Luta_p_bss - .Lrt_uefi_try_alloc_start - 4]
    mov esi, PATCH_BSS; mov rdx, qword ptr [rip + cg_str_arena_bss_off]; call patch_add_plain
    lea edi, [r13 + .Luta_p_data - .Lrt_uefi_try_alloc_start - 4]
    mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain

.Lcg_ch_slen:
    bt rbx, HELPER_STR_LEN
    jnc .Lcg_ch_scat
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_LEN * 8], r13
    cmp qword ptr [rip + cg_str_reset_shared], 0
    jne .Lcg_ch_slen_body
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc .Lcg_ch_slen_body
    lea rdi, [rip + .Lx64_slen_cache_start]
    mov esi, .Lx64_slen_cache_end - .Lx64_slen_cache_start
    call emit_bytes
    call cg_get_se_bss_off
    mov rdx, rax
    lea edi, [r13 + .Lxsc_bss - .Lx64_slen_cache_start + 3]
    mov esi, PATCH_BSS; call patch_add_plain
    mov r13, qword ptr [rip + g_code_len]
.Lcg_ch_slen_body:
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je 10f
    lea rdi, [rip + .Lrt_str_len_start]
    mov esi, .Lrt_str_len_end - .Lrt_str_len_start
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 2f
1:  lea rdi, [rip + .Lhost_str_len]
    mov esi, .Lhost_str_len_end - .Lhost_str_len
2:  call emit_bytes
    jmp .Lcg_ch_scat
10: lea rdi, [rip + .Llin_str_len_avx2]
    mov esi, .Llin_str_len_avx2_end - .Llin_str_len_avx2
    call emit_bytes
    call cg_get_avx2_bss_off
    mov rdx, rax
    lea edi, [r13 + .Llsl_avx2_bss - .Llin_str_len_avx2 + 3]
    mov esi, PATCH_BSS; call patch_add_plain

.Lcg_ch_scat:
    bt rbx, HELPER_STR_CONCAT
    jnc .Lcg_ch_sslice
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_CONCAT * 8], r13
    lea rdi, [rip + .Lrt_str_concat_start]
    mov esi, .Lrt_str_concat_end - .Lrt_str_concat_start
    call emit_bytes
    lea edi, [r13 + .Lsc_p_alloc - .Lrt_str_concat_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain

.Lcg_ch_sslice:
    bt rbx, HELPER_STR_SLICE
    jnc .Lcg_ch_sstarts
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SLICE * 8], r13
    lea rdi, [rip + .Lrt_str_slice_start]
    mov esi, .Lrt_str_slice_end - .Lrt_str_slice_start
    call emit_bytes
    lea edi, [r13 + .Lss_p_len - .Lrt_str_slice_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; call patch_add_plain
    lea edi, [r13 + .Lss_p_alloc - .Lrt_str_slice_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain

.Lcg_ch_sstarts:
    bt rbx, HELPER_STR_STARTS
    jnc .Lcg_ch_sends
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_STARTS * 8], rax
    lea rdi, [rip + .Lrt_str_starts_start]
    mov esi, .Lrt_str_starts_end - .Lrt_str_starts_start
    call emit_bytes

.Lcg_ch_sends:
    bt rbx, HELPER_STR_ENDS
    jnc .Lcg_ch_sidx
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ENDS * 8], r13
    lea rdi, [rip + .Lrt_str_ends_start]
    mov esi, .Lrt_str_ends_end - .Lrt_str_ends_start
    call emit_bytes
    lea edi, [r13 + .Lse_p_len1 - .Lrt_str_ends_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; call patch_add_plain
    lea edi, [r13 + .Lse_p_len2 - .Lrt_str_ends_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; call patch_add_plain

.Lcg_ch_sidx:
    # Emitted via SIMD simd_str_blob below (16B SSE2 indexOf + str_ext + O(n) MSB Radix Sort)

.Lcg_ch_i2s:
    bt rbx, HELPER_I64_TO_STR
    jnc .Lcg_ch_u2s
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_I64_TO_STR * 8], r13
    lea rdi, [rip + .Lrt_i64_to_str_start]
    mov esi, .Lrt_i64_to_str_end - .Lrt_i64_to_str_start
    call emit_bytes
    lea edi, [r13 + .Li2s_p_alloc - .Lrt_i64_to_str_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain

.Lcg_ch_u2s:
    bt rbx, HELPER_U64_TO_STR
    jnc .Lcg_ch_f2s
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_U64_TO_STR * 8], r13
    lea rdi, [rip + .Lrt_u64_to_str_start]
    mov esi, .Lrt_u64_to_str_end - .Lrt_u64_to_str_start
    call emit_bytes
    lea edi, [r13 + .Lu2s_p_alloc - .Lrt_u64_to_str_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain

.Lcg_ch_f2s:
    bt rbx, HELPER_F64_TO_STR
    jnc .Lcg_ch_pi
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_F64_TO_STR * 8], r13
    lea rdi, [rip + .Lrt_f64_to_str_start]
    mov esi, .Lrt_f64_to_str_end - .Lrt_f64_to_str_start
    call emit_bytes
    lea edi, [r13 + .Lf2s_p_alloc - .Lrt_f64_to_str_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain

.Lcg_ch_pi:
    bt rbx, HELPER_STR_PARSE_INT
    jnc .Lcg_ch_fs_os
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_PARSE_INT * 8], rax
    lea rdi, [rip + .Lrt_str_parse_int_start]
    mov esi, .Lrt_str_parse_int_end - .Lrt_str_parse_int_start
    call emit_bytes

.Lcg_ch_fs_os:
    bt rbx, HELPER_FS_READ_FILE
    jnc .Lcg_fo_wf
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_FILE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_rf_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_rf_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_fo_rf_fbsd
    lea rdi, [rip + .Llin_fs_rf_start]; mov esi, .Llin_fs_rf_end - .Llin_fs_rf_start; call emit_bytes
    lea edi, [r13 + .Llin_fs_rf_pa - .Llin_fs_rf_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Llin_fs_rf_grow - .Llin_fs_rf_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; call patch_add_plain
    jmp .Lcg_fo_wf
.Lcg_fo_rf_fbsd:
    lea rdi, [rip + .Lfbsd_fs_rf_start]; mov esi, .Lfbsd_fs_rf_end - .Lfbsd_fs_rf_start; call emit_bytes
    lea edi, [r13 + .Lfbsd_fs_rf_pa - .Lfbsd_fs_rf_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lfbsd_fs_rf_grow - .Lfbsd_fs_rf_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; call patch_add_plain
    jmp .Lcg_fo_wf
.Lcg_fo_rf_mac:
    lea rdi, [rip + .Lmac_fs_rf_start]; mov esi, .Lmac_fs_rf_end - .Lmac_fs_rf_start; call emit_bytes
    lea edi, [r13 + .Lmac_fs_rf_pa - .Lmac_fs_rf_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lmac_fs_rf_grow - .Lmac_fs_rf_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; call patch_add_plain
    jmp .Lcg_fo_wf
.Lcg_fo_rf_win:
    lea rdi, [rip + .Lwin_fs_rf_start]; mov esi, .Lwin_fs_rf_end - .Lwin_fs_rf_start; call emit_bytes
    lea edi, [r13 + .Lwfrf_p_wide - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_UTF8_TO_WIDE; call patch_add_plain
    lea edi, [r13 + .Lwfrf_p_cf - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_FILE_W; call patch_add_plain
    lea edi, [r13 + .Lwfrf_p_gle - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR; call patch_add_plain
    lea edi, [r13 + .Lwfrf_p_gfs - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_FILE_SIZE; call patch_add_plain
    lea edi, [r13 + .Lwfrf_p_al - .Lwin_fs_rf_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lwfrf_p_grow - .Lwin_fs_rf_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; call patch_add_plain
    lea edi, [r13 + .Lwfrf_p_rf - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_READ_FILE; call patch_add_plain
    lea edi, [r13 + .Lwfrf_p_size_err - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR; call patch_add_plain
    lea edi, [r13 + .Lwfrf_p_ch - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE; call patch_add_plain

.Lcg_fo_wf:
    bt rbx, HELPER_FS_WRITE_FILE
    jnc .Lcg_fo_ex
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_WRITE_FILE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_wf_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_wf_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_fo_wf_fbsd
    lea rdi, [rip + .Llin_fs_wf_start]; mov esi, .Llin_fs_wf_end - .Llin_fs_wf_start; call emit_bytes
    jmp .Lcg_fo_ex
.Lcg_fo_wf_fbsd:
    lea rdi, [rip + .Lfbsd_fs_wf_start]; mov esi, .Lfbsd_fs_wf_end - .Lfbsd_fs_wf_start; call emit_bytes
    jmp .Lcg_fo_ex
.Lcg_fo_wf_mac:
    lea rdi, [rip + .Lmac_fs_wf_start]; mov esi, .Lmac_fs_wf_end - .Lmac_fs_wf_start; call emit_bytes
    jmp .Lcg_fo_ex
.Lcg_fo_wf_win:
    lea rdi, [rip + .Lwin_fs_wf_start]; mov esi, .Lwin_fs_wf_end - .Lwin_fs_wf_start; call emit_bytes
    lea edi, [r13 + .Lwfwf_p_wide - .Lwin_fs_wf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_UTF8_TO_WIDE; call patch_add_plain
    lea edi, [r13 + .Lwfwf_p_cf - .Lwin_fs_wf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_FILE_W; call patch_add_plain
    lea edi, [r13 + .Lwfwf_p_gle - .Lwin_fs_wf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR; call patch_add_plain
    lea edi, [r13 + .Lwfwf_p_wf - .Lwin_fs_wf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; call patch_add_plain
    lea edi, [r13 + .Lwfwf_p_ch - .Lwin_fs_wf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE; call patch_add_plain

.Lcg_fo_ex:
    bt rbx, HELPER_FS_EXISTS
    jnc .Lcg_fo_rm
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_EXISTS * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_ex_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_ex_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_fo_ex_fbsd
    lea rdi, [rip + .Llin_fs_ex_start]; mov esi, .Llin_fs_ex_end - .Llin_fs_ex_start; call emit_bytes
    jmp .Lcg_fo_rm
.Lcg_fo_ex_fbsd:
    lea rdi, [rip + .Lfbsd_fs_ex_start]; mov esi, .Lfbsd_fs_ex_end - .Lfbsd_fs_ex_start; call emit_bytes
    jmp .Lcg_fo_rm
.Lcg_fo_ex_mac:
    lea rdi, [rip + .Lmac_fs_ex_start]; mov esi, .Lmac_fs_ex_end - .Lmac_fs_ex_start; call emit_bytes
    jmp .Lcg_fo_rm
.Lcg_fo_ex_win:
    lea rdi, [rip + .Lwin_fs_ex_start]; mov esi, .Lwin_fs_ex_end - .Lwin_fs_ex_start; call emit_bytes
    lea edi, [r13 + .Lwfex_p_wide - .Lwin_fs_ex_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_UTF8_TO_WIDE; call patch_add_plain
    lea edi, [r13 + .Lwfex_p_gfa - .Lwin_fs_ex_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_FILE_ATTR_W; call patch_add_plain

.Lcg_fo_rm:
    bt rbx, HELPER_FS_REMOVE
    jnc .Lcg_fo_ac
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_REMOVE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_rm_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_rm_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_fo_rm_fbsd
    lea rdi, [rip + .Llin_fs_rm_start]; mov esi, .Llin_fs_rm_end - .Llin_fs_rm_start; call emit_bytes
    jmp .Lcg_fo_ac
.Lcg_fo_rm_fbsd:
    lea rdi, [rip + .Lfbsd_fs_rm_start]; mov esi, .Lfbsd_fs_rm_end - .Lfbsd_fs_rm_start; call emit_bytes
    jmp .Lcg_fo_ac
.Lcg_fo_rm_mac:
    lea rdi, [rip + .Lmac_fs_rm_start]; mov esi, .Lmac_fs_rm_end - .Lmac_fs_rm_start; call emit_bytes
    jmp .Lcg_fo_ac
.Lcg_fo_rm_win:
    lea rdi, [rip + .Lwin_fs_rm_start]; mov esi, .Lwin_fs_rm_end - .Lwin_fs_rm_start; call emit_bytes
    lea edi, [r13 + .Lwfrm_p_wide - .Lwin_fs_rm_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_UTF8_TO_WIDE; call patch_add_plain
    lea edi, [r13 + .Lwfrm_p_df - .Lwin_fs_rm_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_DELETE_FILE_W; call patch_add_plain
    lea edi, [r13 + .Lwfrm_p_gle - .Lwin_fs_rm_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR; call patch_add_plain

.Lcg_fo_ac:
    bt rbx, HELPER_OS_ARGC
    jnc .Lcg_fo_ag
    call cg_emit_obj_os_init_pre
    mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    call cg_emit_obj_os_init_chk
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lpos_os_ac_start]; mov esi, .Lpos_os_ac_end - .Lpos_os_ac_start; call emit_bytes
    lea edi, [r13 + .Lpoac_bss - .Lpos_os_ac_start + 3]; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain

.Lcg_fo_ag:
    bt rbx, HELPER_OS_ARG
    jnc .Lcg_fo_ev
    call cg_emit_obj_os_init_pre
    mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    call cg_emit_obj_os_init_chk
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lpos_os_ag_start]; mov esi, .Lpos_os_ag_end - .Lpos_os_ag_start; call emit_bytes
    lea edi, [r13 + .Lpoag_bss - .Lpos_os_ag_start + 3]; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain

.Lcg_fo_ev:
    bt rbx, HELPER_OS_ENV
    jnc .Lcg_fo_nm
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_ev_win
    call cg_emit_obj_os_init_pre
    mov qword ptr [r12 + HELPER_OS_ENV * 8], rax
    call cg_emit_obj_os_init_chk
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lpos_os_ev_start]; mov esi, .Lpos_os_ev_end - .Lpos_os_ev_start; call emit_bytes
    lea edi, [r13 + .Lpoev_bss - .Lpos_os_ev_start + 3]; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    jmp .Lcg_fo_nm
.Lcg_fo_ev_win:
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ENV * 8], r13
    lea rdi, [rip + .Lwin_os_ev_start]; mov esi, .Lwin_os_ev_end - .Lwin_os_ev_start; call emit_bytes
    lea edi, [r13 + .Lwoev_p_wide - .Lwin_os_ev_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_UTF8_TO_WIDE; call patch_add_plain
    lea edi, [r13 + .Lwoev_p_ge1 - .Lwin_os_ev_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_ENV_VAR_W; call patch_add_plain
    lea edi, [r13 + .Lwoev_p_al - .Lwin_os_ev_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lwoev_p_ge2 - .Lwin_os_ev_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_ENV_VAR_W; call patch_add_plain
    lea edi, [r13 + .Lwoev_p_utf8 - .Lwin_os_ev_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WIDE_TO_UTF8; call patch_add_plain

.Lcg_fo_nm:
    bt rbx, HELPER_OS_NOW_MS
    jnc .Lcg_fo_ex2
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_nm_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_nm_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_fo_nm_fbsd
    lea rdi, [rip + .Llin_os_nm_start]; mov esi, .Llin_os_nm_end - .Llin_os_nm_start; call emit_bytes
    jmp .Lcg_fo_ex2
.Lcg_fo_nm_fbsd:
    lea rdi, [rip + .Lfbsd_os_nm_start]; mov esi, .Lfbsd_os_nm_end - .Lfbsd_os_nm_start; call emit_bytes
    jmp .Lcg_fo_ex2
.Lcg_fo_nm_mac:
    lea rdi, [rip + .Lmac_os_nm_start]; mov esi, .Lmac_os_nm_end - .Lmac_os_nm_start; call emit_bytes
    jmp .Lcg_fo_ex2
.Lcg_fo_nm_win:
    lea rdi, [rip + .Lwin_os_nm_start]; mov esi, .Lwin_os_nm_end - .Lwin_os_nm_start; call emit_bytes
    lea edi, [r13 + .Lwonm_p_gtc - .Lwin_os_nm_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_TICK_CNT64; call patch_add_plain

.Lcg_fo_ex2:
    bt rbx, HELPER_OS_EXIT
    jnc .Lcg_ch_vec
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXIT * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_ex2_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_ex2_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_fo_ex2_fbsd
    lea rdi, [rip + .Llin_os_ex_start]; mov esi, .Llin_os_ex_end - .Llin_os_ex_start; call emit_bytes
    jmp .Lcg_ch_vec
.Lcg_fo_ex2_fbsd:
    lea rdi, [rip + .Lfbsd_os_ex_start]; mov esi, .Lfbsd_os_ex_end - .Lfbsd_os_ex_start; call emit_bytes
    jmp .Lcg_ch_vec
.Lcg_fo_ex2_mac:
    lea rdi, [rip + .Lmac_os_ex_start]; mov esi, .Lmac_os_ex_end - .Lmac_os_ex_start; call emit_bytes
    jmp .Lcg_ch_vec
.Lcg_fo_ex2_win:
    lea rdi, [rip + .Lwin_os_ex_start]; mov esi, .Lwin_os_ex_end - .Lwin_os_ex_start; call emit_bytes
    lea edi, [r13 + .Lwoex_p_ep - .Lwin_os_ex_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_EXIT_PROCESS; call patch_add_plain

.Lcg_ch_vec:
    mov qword ptr [rip + cg_vcache_bss_off], -1
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_cv_grow_chk
    bt rbx, HELPER_VEC_GROW; jc 1f
    bt rbx, HELPER_VEC_FREE; jnc .Lcg_cv_grow_chk
1:  mov rax, qword ptr [rip + g_bss_size]
    add rax, 63
    and rax, -64
    mov qword ptr [rip + cg_vcache_bss_off], rax
    add rax, 128
    mov qword ptr [rip + g_bss_size], rax
.Lcg_cv_grow_chk:
    bt rbx, HELPER_VEC_GROW
    jnc .Lcg_cv_free
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_GROW * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_cv_grow_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_cv_grow_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_cv_grow_fbsd
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_cv_grow_uefi
    lea rdi, [rip + .Llin_vec_grow_start]; mov esi, .Llin_vec_grow_end - .Llin_vec_grow_start; call emit_bytes
    lea edi, [r13 + .Lvg_vcache - .Llin_vec_grow_start + 3]
    mov esi, PATCH_BSS; mov rdx, qword ptr [rip + cg_vcache_bss_off]; call patch_add_plain
    jmp .Lcg_cv_free
.Lcg_cv_grow_fbsd:
    lea rdi, [rip + .Lfbsd_vec_grow_start]; mov esi, .Lfbsd_vec_grow_end - .Lfbsd_vec_grow_start; call emit_bytes
    lea edi, [r13 + .Lfvg_vcache - .Lfbsd_vec_grow_start + 3]
    mov esi, PATCH_BSS; mov rdx, qword ptr [rip + cg_vcache_bss_off]; call patch_add_plain
    jmp .Lcg_cv_free
.Lcg_cv_grow_mac:
    lea rdi, [rip + .Lmac_vec_grow_start]; mov esi, .Lmac_vec_grow_end - .Lmac_vec_grow_start; call emit_bytes
    lea edi, [r13 + .Lmvg_vcache - .Lmac_vec_grow_start + 3]
    mov esi, PATCH_BSS; mov rdx, qword ptr [rip + cg_vcache_bss_off]; call patch_add_plain
    jmp .Lcg_cv_free
.Lcg_cv_grow_uefi:
    lea rdi, [rip + .Luefi_vec_grow_start]; mov esi, .Luefi_vec_grow_end - .Luefi_vec_grow_start; call emit_bytes
    lea edi, [r13 + .Luvg_p_data - .Luefi_vec_grow_start - 4]; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    jmp .Lcg_cv_free
.Lcg_cv_grow_win:
    lea rdi, [rip + .Lwin_vec_grow_start]; mov esi, .Lwin_vec_grow_end - .Lwin_vec_grow_start; call emit_bytes
    lea edi, [r13 + .Lwvg_vcache - .Lwin_vec_grow_start + 3]
    mov esi, PATCH_BSS; mov rdx, qword ptr [rip + cg_vcache_bss_off]; call patch_add_plain
    lea edi, [r13 + .Lwvg_p_va - .Lwin_vec_grow_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lwvg_p_vf - .Lwin_vec_grow_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_FREE; call patch_add_plain

.Lcg_cv_free:
    bt rbx, HELPER_VEC_FREE
    jnc .Lcg_cv_push
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_FREE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_cv_free_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_cv_free_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_cv_free_fbsd
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_cv_free_uefi
    lea rdi, [rip + .Llin_vec_free_start]; mov esi, .Llin_vec_free_end - .Llin_vec_free_start; call emit_bytes
    lea edi, [r13 + .Lvf_vcache - .Llin_vec_free_start + 3]
    mov esi, PATCH_BSS; mov rdx, qword ptr [rip + cg_vcache_bss_off]; call patch_add_plain
    jmp .Lcg_cv_push
.Lcg_cv_free_fbsd:
    lea rdi, [rip + .Lfbsd_vec_free_start]; mov esi, .Lfbsd_vec_free_end - .Lfbsd_vec_free_start; call emit_bytes
    lea edi, [r13 + .Lfvf_vcache - .Lfbsd_vec_free_start + 3]
    mov esi, PATCH_BSS; mov rdx, qword ptr [rip + cg_vcache_bss_off]; call patch_add_plain
    jmp .Lcg_cv_push
.Lcg_cv_free_mac:
    lea rdi, [rip + .Lmac_vec_free_start]; mov esi, .Lmac_vec_free_end - .Lmac_vec_free_start; call emit_bytes
    lea edi, [r13 + .Lmvf_vcache - .Lmac_vec_free_start + 3]
    mov esi, PATCH_BSS; mov rdx, qword ptr [rip + cg_vcache_bss_off]; call patch_add_plain
    jmp .Lcg_cv_push
.Lcg_cv_free_uefi:
    lea rdi, [rip + .Luefi_vec_free_start]; mov esi, .Luefi_vec_free_end - .Luefi_vec_free_start; call emit_bytes
    lea edi, [r13 + .Luvf_p_data - .Luefi_vec_free_start - 4]; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    jmp .Lcg_cv_push
.Lcg_cv_free_win:
    lea rdi, [rip + .Lwin_vec_free_start]; mov esi, .Lwin_vec_free_end - .Lwin_vec_free_start; call emit_bytes
    lea edi, [r13 + .Lwvf_vcache - .Lwin_vec_free_start + 3]
    mov esi, PATCH_BSS; mov rdx, qword ptr [rip + cg_vcache_bss_off]; call patch_add_plain
    lea edi, [r13 + .Lwvf_p_vf - .Lwin_vec_free_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_FREE; call patch_add_plain

.Lcg_cv_push:
    bt rbx, HELPER_VEC_PUSH
    jnc .Lcg_cv_pop
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_PUSH * 8], r13
    lea rdi, [rip + .Lrt_vec_push_start]; mov esi, .Lrt_vec_push_end - .Lrt_vec_push_start; call emit_bytes
    lea edi, [r13 + .Lvp_p_grow - .Lrt_vec_push_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; call patch_add_plain

.Lcg_cv_pop:
    bt rbx, HELPER_VEC_POP
    jnc .Lcg_cv_sba
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_POP * 8], rax
    lea rdi, [rip + .Lrt_vec_pop_start]; mov esi, .Lrt_vec_pop_end - .Lrt_vec_pop_start; call emit_bytes

.Lcg_cv_sba:
    bt rbx, HELPER_SB_APPEND
    jnc .Lcg_cv_sbb
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND * 8], r13
    lea rdi, [rip + .Lrt_sb_append_start]; mov esi, .Lrt_sb_append_end - .Lrt_sb_append_start; call emit_bytes
    lea edi, [r13 + .Lsba_p_len - .Lrt_sb_append_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; call patch_add_plain
    lea edi, [r13 + .Lsba_p_grow - .Lrt_sb_append_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; call patch_add_plain

.Lcg_cv_sbb:
    bt rbx, HELPER_SB_APPEND_BYTE
    jnc .Lcg_cv_sbi
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND_BYTE * 8], r13
    lea rdi, [rip + .Lrt_sb_app_byte_start]; mov esi, .Lrt_sb_app_byte_end - .Lrt_sb_app_byte_start; call emit_bytes
    lea edi, [r13 + .Lsbb_p_grow - .Lrt_sb_app_byte_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; call patch_add_plain

.Lcg_cv_sbi:
    bt rbx, HELPER_SB_APPEND_INT
    jnc .Lcg_cv_sbt
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND_INT * 8], r13
    lea rdi, [rip + .Lrt_sb_app_int_start]; mov esi, .Lrt_sb_app_int_end - .Lrt_sb_app_int_start; call emit_bytes
    lea edi, [r13 + .Lsbi_p_grow - .Lrt_sb_app_int_start - 4]
    mov esi, PATCH_HELPER
    mov edx, HELPER_VEC_GROW
    call patch_add_plain

.Lcg_cv_sbt:
    bt rbx, HELPER_SB_TO_STR
    jnc .Lcg_cv_spl
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_TO_STR * 8], r13
    lea rdi, [rip + .Lrt_sb_to_str_start]; mov esi, .Lrt_sb_to_str_end - .Lrt_sb_to_str_start; call emit_bytes
    lea edi, [r13 + .Lsbt_p_sa - .Lrt_sb_to_str_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain

.Lcg_cv_spl:
    bt rbx, HELPER_STR_SPLIT
    jnc .Lcg_cv_rl
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SPLIT * 8], r13
    lea rdi, [rip + .Lrt_str_split_start]; mov esi, .Lrt_str_split_end - .Lrt_str_split_start; call emit_bytes
    lea edi, [r13 + .Lspl_p_free - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; call patch_add_plain
    lea edi, [r13 + .Lspl_p_l1 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; call patch_add_plain
    lea edi, [r13 + .Lspl_p_l2 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; call patch_add_plain
    lea edi, [r13 + .Lspl_p_sa1 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lspl_p_vp1 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; call patch_add_plain
    lea edi, [r13 + .Lspl_p_sa2 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lspl_p_vp2 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; call patch_add_plain
    lea edi, [r13 + .Lspl_p_sa3 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lspl_p_vp3 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; call patch_add_plain

.Lcg_cv_rl:
    bt rbx, HELPER_FS_READ_LINE
    jnc .Lcg_cv_cln
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_LINE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_cv_rl_win
    # Linux, macOS, and FreeBSD x86_64: 4 KiB BSS stdin read buffer (pos, end, 4096B buf)
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 7
    and rax, -8
    push rax
    add rax, 4112
    mov qword ptr [rip + g_bss_size], rax
    lea rdi, [rip + .Llin_fs_rl_start]; mov esi, .Llin_fs_rl_end - .Llin_fs_rl_start; call emit_bytes
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    jne 10f
    mov rax, qword ptr [rip + g_code_buf]
    mov dword ptr [rax + r13 + (.Llrl_sys - .Llin_fs_rl_start) + 1], 0x02000003
    jmp 11f
10: cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 11f
    mov rax, qword ptr [rip + g_code_buf]
    mov dword ptr [rax + r13 + (.Llrl_sys - .Llin_fs_rl_start) + 1], 3
11: lea edi, [r13 + .Llrl_bss - .Llin_fs_rl_start + 3]; mov esi, PATCH_BSS; pop rdx; call patch_add_plain
    lea edi, [r13 + .Llrl_p_sbb0 - .Llin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND_BYTE; call patch_add_plain
    lea edi, [r13 + .Llrl_p_sbb - .Llin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND_BYTE; call patch_add_plain
    lea edi, [r13 + .Llrl_p_sa - .Llin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Llrl_p_sbt - .Llin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR; call patch_add_plain
    lea edi, [r13 + .Llrl_p_free - .Llin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; call patch_add_plain
    jmp .Lcg_cv_cln
.Lcg_cv_rl_win:
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 7
    and rax, -8
    push rax
    add rax, 4112
    mov qword ptr [rip + g_bss_size], rax
    lea rdi, [rip + .Lwin_fs_rl_start]; mov esi, .Lwin_fs_rl_end - .Lwin_fs_rl_start; call emit_bytes
    lea edi, [r13 + .Lwrl_bss - .Lwin_fs_rl_start + 3]; mov esi, PATCH_BSS; pop rdx; call patch_add_plain
    lea edi, [r13 + .Lwrl_p_gsh - .Lwin_fs_rl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_STD_HANDLE; call patch_add_plain
    lea edi, [r13 + .Lwrl_p_rf - .Lwin_fs_rl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_READ_FILE; call patch_add_plain
    lea edi, [r13 + .Lwrl_p_sbb - .Lwin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND_BYTE; call patch_add_plain
    lea edi, [r13 + .Lwrl_p_sbt - .Lwin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR; call patch_add_plain
    lea edi, [r13 + .Lwrl_p_free - .Lwin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; call patch_add_plain

.Lcg_cv_cln:
    bt rbx, HELPER_VEC_CLONE
    jnc .Lcg_cm_set
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_CLONE * 8], r13
    lea rdi, [rip + .Lrt_vec_clone_start]; mov esi, .Lrt_vec_clone_end - .Lrt_vec_clone_start; call emit_bytes
    lea edi, [r13 + .Lvcl_p_grow - .Lrt_vec_clone_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; call patch_add_plain

.Lcg_cm_set:
    bt rbx, HELPER_MAP_SET
    jnc .Lcg_cm_get
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_SET * 8], r13
    lea rdi, [rip + .Lrt_map_set_start]; mov esi, .Lrt_map_set_end - .Lrt_map_set_start; call emit_bytes
    lea edi, [r13 + .Lms_p_grow - .Lrt_map_set_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; call patch_add_plain
    lea edi, [r13 + .Lms_p_free - .Lrt_map_set_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; call patch_add_plain
    lea edi, [r13 + .Lms_p_seq  - .Lrt_map_set_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_EQ;   call patch_add_plain

.Lcg_cm_get:
    bt rbx, HELPER_MAP_GET
    jnc .Lcg_cm_rem
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_GET * 8], r13
    lea rdi, [rip + .Lrt_map_get_start]; mov esi, .Lrt_map_get_end - .Lrt_map_get_start; call emit_bytes
    lea edi, [r13 + .Lmg_p_seq - .Lrt_map_get_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_EQ; call patch_add_plain

.Lcg_cm_rem:
    bt rbx, HELPER_MAP_REMOVE
    jnc .Lcg_cs_trim
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_REMOVE * 8], r13
    lea rdi, [rip + .Lrt_map_rem_start]; mov esi, .Lrt_map_rem_end - .Lrt_map_rem_start; call emit_bytes
    lea edi, [r13 + .Lmr_p_seq - .Lrt_map_rem_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_EQ; call patch_add_plain

.Lcg_cs_trim:
    bt rbx, HELPER_STR_TRIM
    jnc .Lcg_cs_rep
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_TRIM * 8], r13
    lea rdi, [rip + .Lrt_str_trim_start]; mov esi, .Lrt_str_trim_end - .Lrt_str_trim_start; call emit_bytes
    lea edi, [r13 + .Ltrm_p_len - .Lrt_str_trim_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   call patch_add_plain
    lea edi, [r13 + .Ltrm_p_sa  - .Lrt_str_trim_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain

.Lcg_cs_rep:
    bt rbx, HELPER_STR_REPLACE
    jnc .Lcg_cs_case
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_REPLACE * 8], r13
    lea rdi, [rip + .Lrt_str_rep_start]; mov esi, .Lrt_str_rep_end - .Lrt_str_rep_start; call emit_bytes
    lea edi, [r13 + .Lrep_p_l1 - .Lrt_str_rep_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   call patch_add_plain
    lea edi, [r13 + .Lrep_p_l2 - .Lrt_str_rep_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   call patch_add_plain
    lea edi, [r13 + .Lrep_p_l3 - .Lrt_str_rep_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   call patch_add_plain
    lea edi, [r13 + .Lrep_p_sa - .Lrt_str_rep_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain

.Lcg_cs_case:
    bt rbx, HELPER_STR_CASE
    jnc .Lcg_fs_raw_io
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_CASE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne .Lcg_cs_case_body
    # Reserve 65600B 64-byte-aligned BSS scratch for single-pass non-escaping toLower/toUpper
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 63
    and rax, -64
    push rax
    add rax, 65600
    mov qword ptr [rip + g_bss_size], rax
    lea rdi, [rip + .Llin_str_case_fast]
    mov esi, .Llin_str_case_fast_end - .Llin_str_case_fast
    call emit_bytes
    lea edi, [r13 + .Llscf_bss - .Llin_str_case_fast + 3]
    mov esi, PATCH_BSS; pop rdx; call patch_add_plain
    mov r13, qword ptr [rip + g_code_len]
.Lcg_cs_case_body:
    lea rdi, [rip + .Lrt_str_case_start]
    mov esi, .Lcas_vec - .Lrt_str_case_start
    call emit_bytes
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je 10f
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je 10f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 10f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 10f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne 2f
    lea rdi, [rip + .Lcas_vec]
    mov esi, .Lcas_vec_end - .Lcas_vec
    call emit_bytes
    jmp 2f
10: lea rdi, [rip + .Lcas_vec64]
    mov esi, .Lcas_vec64_end - .Lcas_vec64
    call emit_bytes
2:  lea rdi, [rip + .Lcas_tail]
    mov esi, .Lrt_str_case_end - .Lcas_tail
    call emit_bytes
    lea edi, [r13 + .Lcas_p_len  - .Lrt_str_case_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   call patch_add_plain
    lea edi, [r13 + .Lcas_p_sa   - .Lrt_str_case_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lcas_p_grow - .Lrt_str_case_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW;  call patch_add_plain

.Lcg_fs_raw_io:
    bt rbx, HELPER_FS_RAW_IO
    jnc .Lcg_fs_path_op
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fs_raw_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fs_raw_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_fs_raw_fbsd
    lea rdi, [rip + .Llin_fs_raw_start]; mov esi, .Llin_fs_raw_end - .Llin_fs_raw_start; call emit_bytes
    jmp .Lcg_fs_path_op
.Lcg_fs_raw_fbsd:
    lea rdi, [rip + .Lfbsd_fs_raw_start]; mov esi, .Lfbsd_fs_raw_end - .Lfbsd_fs_raw_start; call emit_bytes
    jmp .Lcg_fs_path_op
.Lcg_fs_raw_mac:
    lea rdi, [rip + .Lmac_fs_raw_start]; mov esi, .Lmac_fs_raw_end - .Lmac_fs_raw_start; call emit_bytes
    jmp .Lcg_fs_path_op
.Lcg_fs_raw_win:
    lea rdi, [rip + .Lwin_fs_raw_start]; mov esi, .Lwin_fs_raw_end - .Lwin_fs_raw_start; call emit_bytes
    lea edi, [r13 + .Lwfraw_p_wide - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_UTF8_TO_WIDE; call patch_add_plain
    lea edi, [r13 + .Lwfraw_p_cf  - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_FILE_W; call patch_add_plain
    lea edi, [r13 + .Lwfraw_p_rf  - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_READ_FILE;     call patch_add_plain
    lea edi, [r13 + .Lwfraw_p_gle - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR;call patch_add_plain
    lea edi, [r13 + .Lwfraw_p_wf  - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE;    call patch_add_plain
    lea edi, [r13 + .Lwfraw_p_ch  - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE;  call patch_add_plain

.Lcg_fs_path_op:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP
    jz .Lcg_fs_stat_op
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_PATH_OP * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fpo_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fpo_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_fpo_fbsd
    lea rdi, [rip + .Llin_fs_path_start]; mov esi, .Llin_fs_path_end - .Llin_fs_path_start; call emit_bytes
    jmp .Lcg_fs_stat_op
.Lcg_fpo_fbsd:
    lea rdi, [rip + .Lfbsd_fs_path_start]; mov esi, .Lfbsd_fs_path_end - .Lfbsd_fs_path_start; call emit_bytes
    jmp .Lcg_fs_stat_op
.Lcg_fpo_mac:
    lea rdi, [rip + .Lmac_fs_path_start]; mov esi, .Lmac_fs_path_end - .Lmac_fs_path_start; call emit_bytes
    jmp .Lcg_fs_stat_op
.Lcg_fpo_win:
    lea rdi, [rip + .Lwin_fs_path_start]; mov esi, .Lwin_fs_path_end - .Lwin_fs_path_start; call emit_bytes
    lea edi, [r13 + .Lwfpo_p_wide2 - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_UTF8_TO_WIDE; call patch_add_plain
    lea edi, [r13 + .Lwfpo_p_wide - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_UTF8_TO_WIDE; call patch_add_plain
    lea edi, [r13 + .Lwfpo_p_mk  - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_DIR_W;  call patch_add_plain
    lea edi, [r13 + .Lwfpo_p_rm  - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_REMOVE_DIR_W;  call patch_add_plain
    lea edi, [r13 + .Lwfpo_p_mv  - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_MOVE_FILE_W;   call patch_add_plain
    lea edi, [r13 + .Lwfpo_p_cd  - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SET_CUR_DIR_W; call patch_add_plain
    lea edi, [r13 + .Lwfpo_p_gle - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR;call patch_add_plain

.Lcg_fs_stat_op:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP
    jz .Lcg_fs_list_dir
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_STAT_OP * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fso_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fso_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_fso_fbsd
    lea rdi, [rip + .Llin_fs_stat_start]; mov esi, .Llin_fs_stat_end - .Llin_fs_stat_start; call emit_bytes
    jmp .Lcg_fs_list_dir
.Lcg_fso_fbsd:
    lea rdi, [rip + .Lfbsd_fs_stat_start]; mov esi, .Lfbsd_fs_stat_end - .Lfbsd_fs_stat_start; call emit_bytes
    jmp .Lcg_fs_list_dir
.Lcg_fso_mac:
    lea rdi, [rip + .Lmac_fs_stat_start]; mov esi, .Lmac_fs_stat_end - .Lmac_fs_stat_start; call emit_bytes
    jmp .Lcg_fs_list_dir
.Lcg_fso_win:
    lea rdi, [rip + .Lwin_fs_stat_start]; mov esi, .Lwin_fs_stat_end - .Lwin_fs_stat_start; call emit_bytes
    lea edi, [r13 + .Lwfso_p_wide - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_UTF8_TO_WIDE; call patch_add_plain
    lea edi, [r13 + .Lwfso_p_gfa - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_FILE_ATTR_W; call patch_add_plain
    lea edi, [r13 + .Lwfso_p_cf  - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_FILE_W; call patch_add_plain
    lea edi, [r13 + .Lwfso_p_gle - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR;call patch_add_plain
    lea edi, [r13 + .Lwfso_p_gfs - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_FILE_SIZE; call patch_add_plain
    lea edi, [r13 + .Lwfso_p_ch  - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE;  call patch_add_plain

.Lcg_fs_list_dir:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_LIST_DIR
    jz .Lcg_os_misc
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_LIST_DIR * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fld_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fld_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_fld_fbsd
    lea rdi, [rip + .Llin_fs_ld_start]; mov esi, .Llin_fs_ld_end - .Llin_fs_ld_start; call emit_bytes
    lea edi, [r13 + .Llfld_p_sa  - .Llin_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Llfld_p_vp  - .Llin_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH;  call patch_add_plain
    jmp .Lcg_os_misc
.Lcg_fld_fbsd:
    lea rdi, [rip + .Lfbsd_fs_ld_start]; mov esi, .Lfbsd_fs_ld_end - .Lfbsd_fs_ld_start; call emit_bytes
    lea edi, [r13 + .Lffld_p_sa  - .Lfbsd_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lffld_p_vp  - .Lfbsd_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH;  call patch_add_plain
    jmp .Lcg_os_misc
.Lcg_fld_mac:
    lea rdi, [rip + .Lmac_fs_ld_start]; mov esi, .Lmac_fs_ld_end - .Lmac_fs_ld_start; call emit_bytes
    lea edi, [r13 + .Lmfld_p_sa  - .Lmac_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lmfld_p_vp  - .Lmac_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH;  call patch_add_plain
    jmp .Lcg_os_misc
.Lcg_fld_win:
    lea rdi, [rip + .Lwin_fs_ld_start]; mov esi, .Lwin_fs_ld_end - .Lwin_fs_ld_start; call emit_bytes
    lea edi, [r13 + .Lwfld_p_utf8 - .Lwin_fs_ld_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WIDE_TO_UTF8; call patch_add_plain
    lea edi, [r13 + .Lwfld_p_wide - .Lwin_fs_ld_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_UTF8_TO_WIDE; call patch_add_plain
    lea edi, [r13 + .Lwfld_p_ff  - .Lwin_fs_ld_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_FIND_FIRST_W; call patch_add_plain
    lea edi, [r13 + .Lwfld_p_sa2 - .Lwin_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    lea edi, [r13 + .Lwfld_p_vp  - .Lwin_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH;  call patch_add_plain
    lea edi, [r13 + .Lwfld_p_fn  - .Lwin_fs_ld_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_FIND_NEXT_W; call patch_add_plain
    lea edi, [r13 + .Lwfld_p_fc  - .Lwin_fs_ld_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_FIND_CLOSE; call patch_add_plain

.Lcg_os_misc:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC
    jz .Lcg_os_exec
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_MISC * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_om_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_om_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_om_fbsd
    lea rdi, [rip + .Llin_os_misc_start]; mov esi, .Llin_os_misc_end - .Llin_os_misc_start; call emit_bytes
    lea edi, [r13 + .Llom_p_sa - .Llin_os_misc_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    jmp .Lcg_os_exec
.Lcg_om_fbsd:
    lea rdi, [rip + .Lfbsd_os_misc_start]; mov esi, .Lfbsd_os_misc_end - .Lfbsd_os_misc_start; call emit_bytes
    lea edi, [r13 + .Lfom_p_sa - .Lfbsd_os_misc_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    jmp .Lcg_os_exec
.Lcg_om_mac:
    lea rdi, [rip + .Lmac_os_misc_start]; mov esi, .Lmac_os_misc_end - .Lmac_os_misc_start; call emit_bytes
    lea edi, [r13 + .Lmom_p_sa - .Lmac_os_misc_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    jmp .Lcg_os_exec
.Lcg_om_win:
    lea rdi, [rip + .Lwin_os_misc_start]; mov esi, .Lwin_os_misc_end - .Lwin_os_misc_start; call emit_bytes
    lea edi, [r13 + .Lwom_p_utf8 - .Lwin_os_misc_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WIDE_TO_UTF8; call patch_add_plain
    lea edi, [r13 + .Lwom_p_pid - .Lwin_os_misc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_GET_CUR_PID;  call patch_add_plain
    lea edi, [r13 + .Lwom_p_slp - .Lwin_os_misc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_SLEEP;        call patch_add_plain
    lea edi, [r13 + .Lwom_p_cwd - .Lwin_os_misc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_GET_CUR_DIR_W;call patch_add_plain
    lea edi, [r13 + .Lwom_p_sa  - .Lwin_os_misc_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC;     call patch_add_plain

.Lcg_os_exec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC
    jz .Lcg_ch_net
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_oe_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_oe_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_oe_fbsd
    call cg_emit_obj_os_init_pre
    mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    call cg_emit_obj_os_init_chk
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Llin_os_exec_start]; mov esi, .Llin_os_exec_end - .Llin_os_exec_start; call emit_bytes
    lea edi, [r13 + .Lloe_bss   - .Llin_os_exec_start + 3]; mov esi, PATCH_BSS;    xor edx, edx; call patch_add_plain
    lea edi, [r13 + .Lloe_p_sba - .Llin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND; call patch_add_plain
    lea edi, [r13 + .Lloe_p_sbt - .Llin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR; call patch_add_plain
    lea edi, [r13 + .Lloe_p_vf1 - .Llin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;  call patch_add_plain
    lea edi, [r13 + .Lloe_p_vf2 - .Llin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;  call patch_add_plain
    jmp .Lcg_ch_net
.Lcg_oe_fbsd:
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXEC * 8], r13
    lea rdi, [rip + .Lfbsd_os_exec_start]; mov esi, .Lfbsd_os_exec_end - .Lfbsd_os_exec_start; call emit_bytes
    lea edi, [r13 + .Lfoe_bss   - .Lfbsd_os_exec_start + 3]; mov esi, PATCH_BSS;    xor edx, edx; call patch_add_plain
    lea edi, [r13 + .Lfoe_p_sba - .Lfbsd_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND; call patch_add_plain
    lea edi, [r13 + .Lfoe_p_sbt - .Lfbsd_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR; call patch_add_plain
    lea edi, [r13 + .Lfoe_p_vf1 - .Lfbsd_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;  call patch_add_plain
    lea edi, [r13 + .Lfoe_p_vf2 - .Lfbsd_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;  call patch_add_plain
    jmp .Lcg_ch_net
.Lcg_oe_mac:
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXEC * 8], r13
    lea rdi, [rip + .Lmac_os_exec_start]; mov esi, .Lmac_os_exec_end - .Lmac_os_exec_start; call emit_bytes
    lea edi, [r13 + .Lmoe_bss   - .Lmac_os_exec_start + 3]; mov esi, PATCH_BSS;    xor edx, edx; call patch_add_plain
    lea edi, [r13 + .Lmoe_p_sba - .Lmac_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND; call patch_add_plain
    lea edi, [r13 + .Lmoe_p_sbt - .Lmac_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR; call patch_add_plain
    lea edi, [r13 + .Lmoe_p_vf1 - .Lmac_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;  call patch_add_plain
    lea edi, [r13 + .Lmoe_p_vf2 - .Lmac_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;  call patch_add_plain
    jmp .Lcg_ch_net
.Lcg_oe_win:
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXEC * 8], r13
    lea rdi, [rip + .Lwin_os_exec_start]; mov esi, .Lwin_os_exec_end - .Lwin_os_exec_start; call emit_bytes
    lea edi, [r13 + .Lwoe_p_wide - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_UTF8_TO_WIDE;  call patch_add_plain
    lea edi, [r13 + .Lwoe_p_cp  - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CREATE_PIPE;   call patch_add_plain
    lea edi, [r13 + .Lwoe_p_shi - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_SET_HANDLE_INF;call patch_add_plain
    lea edi, [r13 + .Lwoe_p_gsh1- .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_GET_STD_HANDLE;call patch_add_plain
    lea edi, [r13 + .Lwoe_p_gsh2- .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_GET_STD_HANDLE;call patch_add_plain
    lea edi, [r13 + .Lwoe_p_cpr - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CREATE_PROC_W; call patch_add_plain
    lea edi, [r13 + .Lwoe_p_ch1 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  call patch_add_plain
    lea edi, [r13 + .Lwoe_p_ch2 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  call patch_add_plain
    lea edi, [r13 + .Lwoe_p_ch3 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  call patch_add_plain
    lea edi, [r13 + .Lwoe_p_rf  - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_READ_FILE;     call patch_add_plain
    lea edi, [r13 + .Lwoe_p_sba - .Lwin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND;      call patch_add_plain
    lea edi, [r13 + .Lwoe_p_ch4 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  call patch_add_plain
    lea edi, [r13 + .Lwoe_p_wso - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_WAIT_SINGLE;   call patch_add_plain
    lea edi, [r13 + .Lwoe_p_gec - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_GET_EXIT_CODE; call patch_add_plain
    lea edi, [r13 + .Lwoe_p_ch5 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  call patch_add_plain
    lea edi, [r13 + .Lwoe_p_ch6 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  call patch_add_plain
    lea edi, [r13 + .Lwoe_p_sbt - .Lwin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR;      call patch_add_plain
    lea edi, [r13 + .Lwoe_p_vf1 - .Lwin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;       call patch_add_plain
    lea edi, [r13 + .Lwoe_p_vf2 - .Lwin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;       call patch_add_plain

.Lcg_ch_net:
    test rbx, HBIT_NET_PARSE_IPV4 | HBIT_NET_TCP_LISTEN | HBIT_NET_TCP_ACCEPT | HBIT_NET_TCP_CONNECT | HBIT_NET_SEND | HBIT_NET_RECV | HBIT_NET_CLOSE | HBIT_NET_UDP_BIND | HBIT_NET_UDP_SENDTO
    jz .Lcg_patch
    # Native Linux links go through a hosted ELF object before invoking cc.
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je .Lcg_net_ok
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lcg_net_ok
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_net_ok
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je .Lcg_net_ok
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_net_ok
    mov edi, TEXT_ERR_NET_TARGET
    call text_err
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .Lcg_ret

.Lcg_net_ok:
    # tcpConnect and udpSendTo call parse_ipv4 internally
    test rbx, HBIT_NET_TCP_CONNECT | HBIT_NET_UDP_SENDTO
    jz 1f
    or rbx, HBIT_NET_PARSE_IPV4
1:  test rbx, HBIT_NET_PARSE_IPV4
    jz .Lcg_nh_tl
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_PARSE_IPV4 * 8], rax
    lea rdi, [rip + .Lrt_net_parse_ipv4_start]
    mov esi, .Lrt_net_parse_ipv4_end - .Lrt_net_parse_ipv4_start
    call emit_bytes

.Lcg_nh_tl:
    test rbx, HBIT_NET_TCP_LISTEN
    jz .Lcg_nh_ta
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_LISTEN * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_tl_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 11f
    lea rdi, [rip + .Llin_tl_start]; mov esi, .Llin_tl_end - .Llin_tl_start; jmp 2f
11: lea rdi, [rip + .Lfbsd_tl_start]; mov esi, .Lfbsd_tl_end - .Lfbsd_tl_start; jmp 2f
1:  lea rdi, [rip + .Lmac_tl_start]; mov esi, .Lmac_tl_end - .Lmac_tl_start
2:  call emit_bytes
    jmp .Lcg_nh_ta
.Lcg_nh_tl_win:
    lea rdi, [rip + .Lwin_tl_start]; mov esi, .Lwin_tl_end - .Lwin_tl_start; call emit_bytes
    lea edi, [r13 + .Lwtl_p_wsa - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WSA_STARTUP; call patch_add_plain
    lea edi, [r13 + .Lwtl_p_sck - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SOCKET;      call patch_add_plain
    lea edi, [r13 + .Lwtl_p_opt - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SETSOCKOPT;  call patch_add_plain
    lea edi, [r13 + .Lwtl_p_bnd - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_BIND;        call patch_add_plain
    lea edi, [r13 + .Lwtl_p_lst - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_LISTEN;      call patch_add_plain
    lea edi, [r13 + .Lwtl_p_cls - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSESOCKET; call patch_add_plain

.Lcg_nh_ta:
    test rbx, HBIT_NET_TCP_ACCEPT
    jz .Lcg_nh_tc
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_ACCEPT * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_ta_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 11f
    lea rdi, [rip + .Llin_ta_start]; mov esi, .Llin_ta_end - .Llin_ta_start; jmp 2f
11: lea rdi, [rip + .Lfbsd_ta_start]; mov esi, .Lfbsd_ta_end - .Lfbsd_ta_start; jmp 2f
1:  lea rdi, [rip + .Lmac_ta_start]; mov esi, .Lmac_ta_end - .Lmac_ta_start
2:  call emit_bytes
    jmp .Lcg_nh_tc
.Lcg_nh_ta_win:
    lea rdi, [rip + .Lwin_ta_start]; mov esi, .Lwin_ta_end - .Lwin_ta_start; call emit_bytes
    lea edi, [r13 + .Lwta_p_acc - .Lwin_ta_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_ACCEPT; call patch_add_plain

.Lcg_nh_tc:
    test rbx, HBIT_NET_TCP_CONNECT
    jz .Lcg_nh_sn
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_CONNECT * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_tc_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 11f
    lea rdi, [rip + .Llin_tc_start]; mov esi, .Llin_tc_end - .Llin_tc_start; call emit_bytes
    lea edi, [r13 + .Llin_tc_p4 - .Llin_tc_start + 1]; jmp 2f
11: lea rdi, [rip + .Lfbsd_tc_start]; mov esi, .Lfbsd_tc_end - .Lfbsd_tc_start; call emit_bytes
    lea edi, [r13 + .Lfbsd_tc_p4 - .Lfbsd_tc_start + 1]; jmp 2f
1:  lea rdi, [rip + .Lmac_tc_start]; mov esi, .Lmac_tc_end - .Lmac_tc_start; call emit_bytes
    lea edi, [r13 + .Lmac_tc_p4 - .Lmac_tc_start + 1]
2:  mov esi, PATCH_HELPER; mov edx, HELPER_NET_PARSE_IPV4; call patch_add_plain
    jmp .Lcg_nh_sn
.Lcg_nh_tc_win:
    lea rdi, [rip + .Lwin_tc_start]; mov esi, .Lwin_tc_end - .Lwin_tc_start; call emit_bytes
    lea edi, [r13 + .Lwtc_p_p4  - .Lwin_tc_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_NET_PARSE_IPV4; call patch_add_plain
    lea edi, [r13 + .Lwtc_p_wsa - .Lwin_tc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_WSA_STARTUP;   call patch_add_plain
    lea edi, [r13 + .Lwtc_p_sck - .Lwin_tc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_SOCKET;        call patch_add_plain
    lea edi, [r13 + .Lwtc_p_con - .Lwin_tc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CONNECT;       call patch_add_plain
    lea edi, [r13 + .Lwtc_p_cls - .Lwin_tc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSESOCKET;   call patch_add_plain

.Lcg_nh_sn:
    test rbx, HBIT_NET_SEND
    jz .Lcg_nh_rv
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_SEND * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_sn_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 11f
    lea rdi, [rip + .Llin_sn_start]; mov esi, .Llin_sn_end - .Llin_sn_start; jmp 2f
11: lea rdi, [rip + .Lfbsd_sn_start]; mov esi, .Lfbsd_sn_end - .Lfbsd_sn_start; jmp 2f
1:  lea rdi, [rip + .Lmac_sn_start]; mov esi, .Lmac_sn_end - .Lmac_sn_start
2:  call emit_bytes
    jmp .Lcg_nh_rv
.Lcg_nh_sn_win:
    lea rdi, [rip + .Lwin_sn_start]; mov esi, .Lwin_sn_end - .Lwin_sn_start; call emit_bytes
    lea edi, [r13 + .Lwsn_p_snd - .Lwin_sn_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SEND; call patch_add_plain

.Lcg_nh_rv:
    test rbx, HBIT_NET_RECV
    jz .Lcg_nh_cl
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 63
    and rax, -64
    push rax
    add rax, 0x100000
    mov qword ptr [rip + g_bss_size], rax
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_RECV * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_rv_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 11f
    lea rdi, [rip + .Llin_rv_start]; mov esi, .Llin_rv_end - .Llin_rv_start; call emit_bytes
    mov edi, .Llin_rv_end - .Llin_rv_read; call cg_patch_tcp_read
    lea edi, [r13 + .Llin_rv_bss - .Llin_rv_start + 3]; jmp 2f
11: lea rdi, [rip + .Lfbsd_rv_start]; mov esi, .Lfbsd_rv_end - .Lfbsd_rv_start; call emit_bytes
    lea edi, [r13 + .Lfbsd_rv_bss - .Lfbsd_rv_start + 3]; jmp 2f
1:  lea rdi, [rip + .Lmac_rv_start]; mov esi, .Lmac_rv_end - .Lmac_rv_start; call emit_bytes
    lea edi, [r13 + .Lmac_rv_bss - .Lmac_rv_start + 3]
2:  mov esi, PATCH_BSS; pop rdx; call patch_add_plain
    jmp .Lcg_nh_cl
.Lcg_nh_rv_win:
    lea rdi, [rip + .Lwin_rv_start]; mov esi, .Lwin_rv_end - .Lwin_rv_start; call emit_bytes
    lea edi, [r13 + .Lwrv_p_bss - .Lwin_rv_start - 4]; mov esi, PATCH_BSS; pop rdx; call patch_add_plain
    lea edi, [r13 + .Lwrv_p_rcv - .Lwin_rv_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_RECV; call patch_add_plain

.Lcg_nh_cl:
    test rbx, HBIT_NET_CLOSE
    jz .Lcg_nh_ub
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_CLOSE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_cl_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 11f
    lea rdi, [rip + .Llin_cl_start]; mov esi, .Llin_cl_end - .Llin_cl_start; jmp 2f
11: lea rdi, [rip + .Lfbsd_cl_start]; mov esi, .Lfbsd_cl_end - .Lfbsd_cl_start; jmp 2f
1:  lea rdi, [rip + .Lmac_cl_start]; mov esi, .Lmac_cl_end - .Lmac_cl_start
2:  call emit_bytes
    jmp .Lcg_nh_ub
.Lcg_nh_cl_win:
    lea rdi, [rip + .Lwin_cl_start]; mov esi, .Lwin_cl_end - .Lwin_cl_start; call emit_bytes
    lea edi, [r13 + .Lwcl_p_cls - .Lwin_cl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSESOCKET; call patch_add_plain

.Lcg_nh_ub:
    test rbx, HBIT_NET_UDP_BIND
    jz .Lcg_nh_us
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_UDP_BIND * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_ub_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 11f
    lea rdi, [rip + .Llin_ub_start]; mov esi, .Llin_ub_end - .Llin_ub_start; jmp 2f
11: lea rdi, [rip + .Lfbsd_ub_start]; mov esi, .Lfbsd_ub_end - .Lfbsd_ub_start; jmp 2f
1:  lea rdi, [rip + .Lmac_ub_start]; mov esi, .Lmac_ub_end - .Lmac_ub_start
2:  call emit_bytes
    jmp .Lcg_nh_us
.Lcg_nh_ub_win:
    lea rdi, [rip + .Lwin_ub_start]; mov esi, .Lwin_ub_end - .Lwin_ub_start; call emit_bytes
    lea edi, [r13 + .Lwub_p_wsa - .Lwin_ub_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WSA_STARTUP; call patch_add_plain
    lea edi, [r13 + .Lwub_p_sck - .Lwin_ub_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SOCKET;      call patch_add_plain
    lea edi, [r13 + .Lwub_p_opt - .Lwin_ub_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SETSOCKOPT;  call patch_add_plain
    lea edi, [r13 + .Lwub_p_bnd - .Lwin_ub_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_BIND;        call patch_add_plain
    lea edi, [r13 + .Lwub_p_cls - .Lwin_ub_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSESOCKET; call patch_add_plain

.Lcg_nh_us:
    test rbx, HBIT_NET_UDP_SENDTO
    jz .Lcg_patch
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_UDP_SENDTO * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_us_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 11f
    lea rdi, [rip + .Llin_us_start]; mov esi, .Llin_us_end - .Llin_us_start; call emit_bytes
    lea edi, [r13 + .Llin_us_p4 - .Llin_us_start + 1]; jmp 2f
11: lea rdi, [rip + .Lfbsd_us_start]; mov esi, .Lfbsd_us_end - .Lfbsd_us_start; call emit_bytes
    lea edi, [r13 + .Lfbsd_us_p4 - .Lfbsd_us_start + 1]; jmp 2f
1:  lea rdi, [rip + .Lmac_us_start]; mov esi, .Lmac_us_end - .Lmac_us_start; call emit_bytes
    lea edi, [r13 + .Lmac_us_p4 - .Lmac_us_start + 1]
2:  mov esi, PATCH_HELPER; mov edx, HELPER_NET_PARSE_IPV4; call patch_add_plain
    jmp .Lcg_patch
.Lcg_nh_us_win:
    lea rdi, [rip + .Lwin_us_start]; mov esi, .Lwin_us_end - .Lwin_us_start; call emit_bytes
    lea edi, [r13 + .Lwus_p_p4  - .Lwin_us_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_NET_PARSE_IPV4; call patch_add_plain
    lea edi, [r13 + .Lwus_p_snd - .Lwin_us_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_SENDTO;        call patch_add_plain

.Lcg_patch:
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_WAIT
    jz .Lcg_poll_done
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_WAIT * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne .Lcg_poll_posix
    lea rdi, [rip + .Lwin_poll]
    mov esi, .Lwin_poll_end - .Lwin_poll
    call emit_bytes
    lea edi, [r13 + .Lwpoll_call - .Lwin_poll - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_WSA_POLL; call patch_add_plain
    jmp .Lcg_poll_done
.Lcg_poll_posix:
    lea rdi, [rip + .Llin_poll]
    mov esi, .Llin_poll_end - .Llin_poll
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 11f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 1f
    lea rdi, [rip + .Lfbsd_poll]
    mov esi, .Lfbsd_poll_end - .Lfbsd_poll
    jmp 1f
11: lea rdi, [rip + .Lmac_poll]
    mov esi, .Lmac_poll_end - .Lmac_poll
1:  call emit_bytes
.Lcg_poll_done:
    test qword ptr [rip + g_used_helpers2], HBIT2_TCP_READ
    jz 2f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_TCP_READ * 8], rax
    cmp qword ptr [rip + g_tcp_spin], -1
    jne 1f
    # One aligned timestamp per low-numbered descriptor, only in auto mode.
    mov r13, rax
    lea rdi, [rip + .Ltcp_auto]
    mov esi, .Ltcp_auto_end - .Ltcp_auto
    call emit_bytes
    mov rdx, qword ptr [rip + g_bss_size]
    add rdx, 7
    and rdx, -8
    lea rax, [rdx + TCP_AUTO_SLOTS * 8]
    mov qword ptr [rip + g_bss_size], rax
    lea edi, [r13 + .Ltcp_auto_table - .Ltcp_auto + 3]
    mov esi, PATCH_BSS; call patch_add_plain
    jmp 2f
1:  lea rdi, [rip + .Ltcp_read]
    mov esi, .Ltcp_read_end - .Ltcp_read
    call emit_bytes
2:
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    jz 21f
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STR_SCOPE * 8], r13
    lea rdi, [rip + .Lx64_sscope_chk_start]
    mov esi, .Lx64_sscope_chk_end - .Lx64_sscope_chk_start
    call emit_bytes
    mov rdi, qword ptr [rip + g_src_path]
    call cstr_len
    mov rsi, rax
    mov rdi, qword ptr [rip + g_src_path]
    call add_rodata_cstr
    mov rdx, rax
    lea edi, [r13 + .Lxss_path - .Lx64_sscope_chk_start + 3]
    mov esi, PATCH_RODATA; call patch_add_plain
    lea edi, [r13 + .Lxss_trap - .Lx64_sscope_chk_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_TRAP; call patch_add_plain
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc 201f
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lx64_sscope_clr_start]
    mov esi, .Lx64_sscope_clr_end - .Lx64_sscope_clr_start
    call emit_bytes
    call cg_get_se_bss_off
    mov rdx, rax
    lea edi, [r13 + .Lxssr_se - .Lx64_sscope_clr_start + 3]
    mov esi, PATCH_BSS; call patch_add_plain
    lea edi, [r13 + .Lxssr_ar - .Lx64_sscope_clr_start + 3]
    mov esi, PATCH_BSS; mov rdx, qword ptr [rip + cg_str_arena_bss_off]; call patch_add_plain
201:
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_str_scope_start]
    mov esi, .Lrt_str_scope_end - .Lrt_str_scope_start
    call emit_bytes
    lea edi, [r13 + .Lss_bss - .Lrt_str_scope_start + 3]
    mov esi, PATCH_BSS
    mov rdx, qword ptr [rip + cg_str_arena_bss_off]
    call patch_add_plain
    lea edi, [r13 + .Lss_free - .Lrt_str_scope_start - 4]
    mov esi, PATCH_HELPER
    mov edx, HELPER_VEC_FREE
    call patch_add_plain
21:
    test qword ptr [rip + g_used_helpers2], HBIT2_SYNC_OP
    jz 22f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 211f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je 212f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 213f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_SYNC_OP * 8], rax
    lea rdi, [rip + .Lrt_sync_op_start]
    mov esi, .Lrt_sync_op_end - .Lrt_sync_op_start
    call emit_bytes
    mov rax, qword ptr [rip + g_helper_offs + HELPER_SYNC_OP * 8]
    lea edi, [rax + .Lso_tls - .Lrt_sync_op_start - 4]
    lea esi, [rax + .Lso_tls - .Lrt_sync_op_start]
    lea rdx, [rip + .Lrt_tls_rbx]
    call cg_lx_thread
    jmp 22f
213:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_SYNC_OP * 8], rax
    lea rdi, [rip + .Lrt_sync_fbsd_start]
    mov esi, .Lrt_sync_fbsd_end - .Lrt_sync_fbsd_start
    call emit_bytes
    jmp 22f
211:
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 15
    and rax, -16
    mov qword ptr [rip + g_macho_pthread_bss_off], rax
    mov r14, rax
    add rax, 16
    mov qword ptr [rip + g_bss_size], rax
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_SYNC_OP * 8], r13
    lea rdi, [rip + .Lrt_sync_mac_start]
    mov esi, .Lrt_sync_mac_end - .Lrt_sync_mac_start
    call emit_bytes
    lea edi, [r13 + .Lms_pcreate_end - .Lrt_sync_mac_start - 4]
    mov esi, PATCH_BSS; mov rdx, r14; call patch_add_plain
    lea edi, [r13 + .Lms_pjoin_end - .Lrt_sync_mac_start - 4]
    mov esi, PATCH_BSS; lea rdx, [r14 + 8]; call patch_add_plain
    jmp 22f
212:
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_SYNC_OP * 8], r13
    lea rdi, [rip + .Lrt_sync_win_start]
    mov esi, .Lrt_sync_win_end - .Lrt_sync_win_start
    call emit_bytes
    lea edi, [r13 + .Lws_p_va1 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_ALLOC;  call patch_add_plain
    lea edi, [r13 + .Lws_p_ct  - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_THREAD;  call patch_add_plain
    lea edi, [r13 + .Lws_p_vf1 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_FREE;   call patch_add_plain
    lea edi, [r13 + .Lws_p_wf1 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WAIT_SINGLE;    call patch_add_plain
    lea edi, [r13 + .Lws_p_ch1 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE;   call patch_add_plain
    lea edi, [r13 + .Lws_p_vf2 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_FREE;   call patch_add_plain
    lea edi, [r13 + .Lws_p_va2 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_ALLOC;  call patch_add_plain
    lea edi, [r13 + .Lws_p_vf3 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_FREE;   call patch_add_plain
    lea edi, [r13 + .Lws_p_va3 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_ALLOC;  call patch_add_plain
    lea edi, [r13 + .Lws_p_ce1 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_EVENT_A; call patch_add_plain
    lea edi, [r13 + .Lws_p_wf2 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WAIT_SINGLE;    call patch_add_plain
    lea edi, [r13 + .Lws_p_se1 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SET_EVENT;      call patch_add_plain
    lea edi, [r13 + .Lws_p_ch2 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE;   call patch_add_plain
    lea edi, [r13 + .Lws_p_vf4 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_FREE;   call patch_add_plain
    lea edi, [r13 + .Lws_p_va4 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_ALLOC;  call patch_add_plain
    lea edi, [r13 + .Lws_p_ce2 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_EVENT_A; call patch_add_plain
    lea edi, [r13 + .Lws_p_ce3 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_EVENT_A; call patch_add_plain
    lea edi, [r13 + .Lws_p_ce4 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_EVENT_A; call patch_add_plain
    lea edi, [r13 + .Lws_p_se2 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SET_EVENT;      call patch_add_plain
    lea edi, [r13 + .Lws_p_re1 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_RESET_EVENT;    call patch_add_plain
    lea edi, [r13 + .Lws_p_wf3 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WAIT_SINGLE;    call patch_add_plain
    lea edi, [r13 + .Lws_p_se3 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SET_EVENT;      call patch_add_plain
    lea edi, [r13 + .Lws_p_re2 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_RESET_EVENT;    call patch_add_plain
    lea edi, [r13 + .Lws_p_wf4 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WAIT_SINGLE;    call patch_add_plain
    lea edi, [r13 + .Lws_p_se4 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SET_EVENT;      call patch_add_plain
    lea edi, [r13 + .Lws_p_se5 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SET_EVENT;      call patch_add_plain
    lea edi, [r13 + .Lws_p_ch3 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE;   call patch_add_plain
    lea edi, [r13 + .Lws_p_ch4 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE;   call patch_add_plain
    lea edi, [r13 + .Lws_p_ch5 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE;   call patch_add_plain
    lea edi, [r13 + .Lws_p_vf5 - .Lrt_sync_win_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_FREE;   call patch_add_plain
22:
    test qword ptr [rip + g_used_helpers2], HBIT2_MATH_OP
    jz 220f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_MATH_OP * 8], rax
    lea rdi, [rip + .Lrt_math_op_start]
    mov esi, .Lrt_math_op_end - .Lrt_math_op_start
    call emit_bytes
220:
    bt qword ptr [rip + g_used_helpers], HELPER_STR_INDEX_OF
    jc 2201f
    test dword ptr [rip + g_used_helpers2], HBIT2_STR_EXT | HBIT2_VEC_SORT
    jz 2202f
2201:
    test dword ptr [rip + g_used_helpers2], HBIT2_STR_EXT
    jz 22011f
    # Trampoline: jmp HELPER_STR_ALLOC (5B), then HELPER_STR_EXT: lea r8, [rip - 12]; jmp +5
    call emit_jmp_op
    mov r13, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, r13d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STR_EXT * 8], rax
    lea rdi, [rip + .Lx64_tramp_strext]
    mov esi, 9
    call emit_bytes
22011:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STR_INDEX_OF * 8], rax
    add rax, 10
    mov qword ptr [rip + g_helper_offs + HELPER_VEC_SORT * 8], rax
    lea rdi, [rip + .Lx64_simd_str_blob]
    mov esi, .Lx64_simd_str_blob_end - .Lx64_simd_str_blob
    call emit_lz_code
2202:
    test qword ptr [rip + g_used_helpers2], HBIT2_JSON_OP
    jz 2203f
    call emit_jmp_op
    mov r13, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, r13d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_JSON_OP * 8], rax
    lea rdi, [rip + .Lx64_tramp_json]
    mov esi, 7
    call emit_bytes
    lea rdi, [rip + .Lx64_json_blob]
    mov esi, .Lx64_json_blob_end - .Lx64_json_blob
    call emit_lz_code
2203:
    test qword ptr [rip + g_used_helpers2], HBIT2_REGEX_OP
    jz 2204f
    call emit_jmp_op
    mov r13, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, r13d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    call emit_jmp_op
    mov r13, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, r13d; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; call patch_add_plain
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_REGEX_OP * 8], rax
    lea rdi, [rip + .Lx64_tramp_regex]
    mov esi, 14
    call emit_bytes
    lea rdi, [rip + .Lx64_regex_blob]
    mov esi, .Lx64_regex_blob_end - .Lx64_regex_blob
    call emit_lz_code
2204:
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc 2205f
    call cg_get_se_bss_off
    mov r14, rax
    # Align the payload for movdqa after the trampoline and wrapper.
22040:
    mov rax, qword ptr [rip + g_code_len]
    add rax, 25
    cmp qword ptr [rip + cg_str_reset_shared], 0
    je 1f
    add rax, .Lx64_path_reset_end - .Lx64_path_reset_start
1:
    test rax, 15
    jz 22042f
    mov edi, 0x90; call emit_u8
    jmp 22040b
22042:
    call emit_jmp_op
    mov r13, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, r13d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STDLIB_EXT * 8], rax
    lea rdi, [rip + .Lx64_tramp_json]       # lea r9, [rip - 12] (&tramp_alloc)
    mov esi, 7; call emit_bytes
    mov edi, 0x158D4C; call emit_u24        # lea r10, [rip + 0] (rand BSS state)
    mov r13, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, r13d; mov esi, PATCH_BSS; mov rdx, r14; call patch_add_plain
    mov edi, 0xBB41; call emit_u16          # mov r11d, os_flag
    xor edi, edi
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 22043f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 22044f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je 22045f
    cmp qword ptr [rip + g_target], TARGET_UEFI
    jne 22041f
22045: mov edi, 3                           # Windows / UEFI: no POSIX syscalls
    jmp 22041f
22044: mov edi, 2                           # FreeBSD
    jmp 22041f
22043: mov edi, 1                           # macOS
22041: call emit_u32
    cmp qword ptr [rip + cg_str_reset_shared], 0
    je 1f
    lea rdi, [rip + .Lx64_path_reset_start]
    mov esi, .Lx64_path_reset_end - .Lx64_path_reset_start
    call emit_bytes
1:
    lea rdi, [rip + .Lx64_stdlib_ext_blob]
    mov esi, .Lx64_stdlib_ext_blob_end - .Lx64_stdlib_ext_blob
    lea rdx, [rip + g_stdlib_ops]
    xor ecx, ecx
    call ext_link
2205:
    call cg_lx_emit
    bt qword ptr [rip + g_used_helpers2], PROD_EXT_BIT
    jnc 2206f
    # Allocate 4096B 64-byte aligned BSS block for prod_ext state (TLS conns, etc.)
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 63; and rax, -64
    mov r14, rax
    add rax, 4096
    mov qword ptr [rip + g_bss_size], rax
    # Trampoline `jmp HELPER_STR_ALLOC` (5B) right before entry
    call emit_jmp_op
    mov r13, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, r13d; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_PROD_EXT * 8], rax
    lea rdi, [rip + .Lx64_tramp_json]       # lea r9, [rip - 12] (&tramp_alloc)
    mov esi, 7; call emit_bytes
    mov edi, 0x158D4C; call emit_u24        # lea r10, [rip + 0] (bss_ptr)
    mov r13, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, r13d; mov esi, PATCH_BSS; mov rdx, r14; call patch_add_plain
    mov edi, 0xBB41; call emit_u16          # mov r11d, os_flag
    xor edi, edi
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 22050f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 22052f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je 22053f
    cmp qword ptr [rip + g_target], TARGET_UEFI
    jne 22051f
22053: mov edi, 3                           # Windows / UEFI: no POSIX syscalls
    jmp 22051f
22052: mov edi, 2                           # FreeBSD
    jmp 22051f
22050: mov edi, 1                           # macOS
22051: call emit_u32
    lea rdi, [rip + .Lx64_prod_ext_blob]
    mov esi, .Lx64_prod_ext_blob_end - .Lx64_prod_ext_blob
    lea rdx, [rip + g_prod_ops]
    xor ecx, ecx
    call ext_link
2206:
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_EPOLL
    jz 221f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_EPOLL * 8], rax
    lea rdi, [rip + .Lrt_net_epoll_start]
    mov esi, .Lrt_net_epoll_end - .Lrt_net_epoll_start
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 22061f
    lea rdi, [rip + .Lrt_net_epoll_fbsd_start]
    mov esi, .Lrt_net_epoll_fbsd_end - .Lrt_net_epoll_fbsd_start
22061: call emit_bytes
221:
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_COPY_BYTES
    jz 222f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_COPY_BYTES * 8], rax
    lea rdi, [rip + .Lrt_net_copy_start]
    mov esi, .Lrt_net_copy_end - .Lrt_net_copy_start
    call emit_bytes
222:
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_FIND_HDR
    jz 223f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_FIND_HDR * 8], rax
    lea rdi, [rip + .Lrt_net_fhdr_start]
    mov esi, .Lrt_net_fhdr_end - .Lrt_net_fhdr_start
    call emit_bytes
223:
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_EQ_BYTES
    jz 224f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_EQ_BYTES * 8], rax
    lea rdi, [rip + .Lrt_net_eqb_start]
    mov esi, .Lrt_net_eqb_end - .Lrt_net_eqb_start
    call emit_bytes
224:
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_UDP_BATCH
    jz 23f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_NET_UDP_BATCH * 8], rax
    lea rdi, [rip + .Lrt_net_ubatch_lin_start]
    mov esi, .Lrt_net_ubatch_lin_end - .Lrt_net_ubatch_lin_start
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 2251f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 225f
    lea rdi, [rip + .Lrt_net_ubatch_fbsd_start]
    mov esi, .Lrt_net_ubatch_fbsd_end - .Lrt_net_ubatch_fbsd_start
    jmp 225f
2251:
    lea rdi, [rip + .Lrt_net_ubatch_mac_start]
    mov esi, .Lrt_net_ubatch_mac_end - .Lrt_net_ubatch_mac_start
225:
    call emit_bytes
23:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne 1f
    call pe64_plan_imports
    test eax, eax
    js .Lcg_ret
1:
    xor r12d, r12d
    mov r13, qword ptr [rip + g_patch_count]
    mov r14, qword ptr [rip + g_code_buf]
    mov r15, qword ptr [rip + g_code_len]
.Lcg_p_loop:
    cmp r12, r13
    jae .Lcg_done
    mov rax, r12
    shl rax, PATCH_SHIFT
    add rax, qword ptr [rip + g_patches]
    mov ecx, dword ptr [rax + PATCH_OFF_CODE]
    mov edx, dword ptr [rax + PATCH_OFF_KIND]
    mov r8d, dword ptr [rax + PATCH_OFF_TARGET]

    cmp edx, PATCH_CALL_FN; je .Lcg_p_fn
    cmp edx, PATCH_RODATA;  je .Lcg_p_rodata
    cmp edx, PATCH_HELPER;  je .Lcg_p_helper
    cmp edx, PATCH_TRAP_MOD; je .Lcg_p_trap
    cmp edx, PATCH_EXTERN;  je .Lcg_p_extern
    cmp edx, PATCH_DATA;    je .Lcg_p_data
    cmp edx, PATCH_BSS;     je .Lcg_p_bss
    cmp edx, PATCH_IAT;     je .Lcg_p_iat
    jmp .Lcg_p_next
.Lcg_p_trap:
    lea r9, [rip + cg_mod_trap]
    mov eax, dword ptr [r9 + r8 * 4]
    dec eax
    jmp .Lcg_p_apply
.Lcg_p_fn:
    mov rax, r8; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_CODE_OFF]; jmp .Lcg_p_apply
.Lcg_p_rodata:
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lcg_p_next
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lcg_p_next
    lea rax, [r15 + r8]; jmp .Lcg_p_apply
.Lcg_p_helper:
    lea r9, [rip + g_helper_offs]
    mov rax, qword ptr [r9 + r8 * 8]
    test rax, rax
    jz .Lcg_missing_helper
    jmp .Lcg_p_apply
.Lcg_p_extern:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne 1f
    shl r8, FN_SHIFT
    add r8, qword ptr [rip + g_fns]
    mov r8d, dword ptr [r8 + FN_OFF_CODE_OFF]   # import address table slot
    jmp .Lcg_p_iat
1:
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lcg_p_next
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lcg_p_next
    # Report extern "C" call at its source call site with target-appropriate help (#532)
    mov rax, r8
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov r9d, dword ptr [rax + FN_OFF_DEF_TOK]
    mov edi, r9d                                # fallback: extern declaration token
    inc r9d                                     # def_tok_plus1
    xor ecx, ecx
    mov r10, qword ptr [rip + g_nodes]
    mov r11, qword ptr [rip + g_node_count]
2:  cmp rcx, r11
    jae 3f
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_CALL
    jne 4f
    cmp dword ptr [r10 + NODE_OFF_SYM], r8d
    jne 4f
    mov edi, dword ptr [r10 + NODE_OFF_TOK]
    jmp 3f
4:  add r10, NODE_SIZE
    inc rcx
    jmp 2b
3:  lea rsi, [rip + .Lcg_e_ext_code]
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je 5f
    lea rdx, [rip + .Lcg_e_ext_t_mac]
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 6f
    lea rdx, [rip + .Lcg_e_ext_t_fbsd]
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 6f
    lea rdx, [rip + .Lcg_e_ext_t_uefi]
6:  lea rcx, [rip + .Lcg_e_ext_c_other]
    lea r8,  [rip + .Lcg_e_ext_h_other]
    jmp 7f
5:  lea rdx, [rip + .Lcg_e_ext_t_lin]
    lea rcx, [rip + .Lcg_e_ext_c_lin]
    lea r8,  [rip + .Lcg_e_ext_h_lin]
7:  push 0                                      # used_fn_tok_plus1 = 0
    call diag_report_tok
    add rsp, 8
    mov rax, -1
    jmp .Lcg_ret
.Lcg_p_data:
    mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    test rax, rax
    jnz 1f
    mov eax, 1
1:  add rax, 0xFFF
    and rax, -0x1000
    add rax, r8
    jmp .Lcg_p_apply
.Lcg_p_bss:
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lcg_p_next
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lcg_p_next
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_p_data
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_p_data
    # bss_off = align_up_4k(code_hdr_off + code_len + rodata_len) - code_hdr_off + r8
    mov edx, 176                            # ELF64 with 2 phdrs: 64 + 2*56 = 176
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    jne 1f
    mov edx, 0x2C0                          # Mach-O x86_64 with __DATA: code_off = 0x2C0
1:  mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    add rax, rdx
    add rax, 0xFFF
    and rax, -0x1000
    sub rax, rdx
    add rax, r8
    jmp .Lcg_p_apply
.Lcg_p_iat:
    # idata_rva - PE_TEXT_RVA = align_up(max(1, code_len+rodata_len), 0x1000) + data_vsize + slot*8
    mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    test rax, rax
    jnz 1f
    mov eax, 1
1:  add rax, 0xFFF
    and rax, -0x1000
    mov r9, qword ptr [rip + g_bss_size]
    add r9, 64 + 0xFFF
    and r9, -0x1000
    cmp r9, 0x1000
    jae 2f
    mov r9d, 0x1000
2:  add rax, r9
    shl r8, 3
    add rax, r8
.Lcg_p_apply:
    lea r9, [rcx + 4]
    sub rax, r9
    mov dword ptr [r14 + rcx], eax
.Lcg_p_next:
    inc r12
    jmp .Lcg_p_loop

.Lcg_done:
    xor eax, eax
    cmp qword ptr [rip + g_err_count], 0
    je .Lcg_ret
    mov rax, -1
.Lcg_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lcg_missing_helper:
    lea rsi, [rip + .Lcg_err_missing_helper]
    call fatal_error

# cg_emit_obj_os_init_pre() -> rax = helper entry offset.
# When building --lib or --obj without a defined Luma main(), emits __rt_os_proc_init once
# before the first os.argc/arg/env/exec helper so it can lazily load /proc/self/cmdline & environ (#222).
cg_emit_obj_os_init_pre:
    cmp qword ptr [rip + cg_obj_need_os_init], 0
    je 1f
    cmp qword ptr [rip + cg_os_proc_init_off], -1
    jne 1f
    push r13
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_os_proc_init_off], r13
    lea rdi, [rip + .Lrt_os_proc_init_start]
    mov esi, .Lrt_os_proc_init_end - .Lrt_os_proc_init_start
    call emit_bytes
    lea edi, [r13 + .Lopi_bss - .Lrt_os_proc_init_start + 3]
    mov esi, PATCH_BSS
    xor edx, edx
    call patch_add_plain
    pop r13
1:  mov rax, qword ptr [rip + g_code_len]
    ret

# cg_emit_obj_os_init_chk(): emits one-time lazy init check calling __rt_os_proc_init (#222)
cg_emit_obj_os_init_chk:
    cmp qword ptr [rip + cg_obj_need_os_init], 0
    je 9f
    push r13
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_os_init_chk_start]
    mov esi, .Lrt_os_init_chk_end - .Lrt_os_init_chk_start
    call emit_bytes
    lea edi, [r13 + .Loic_bss - .Lrt_os_init_chk_start + 3]
    mov esi, PATCH_BSS
    xor edx, edx
    call patch_add_plain
    mov rax, qword ptr [rip + cg_os_proc_init_off]
    mov rcx, qword ptr [rip + g_code_len]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + rcx - 4], eax
    pop r13
9:  ret

# Lazy Linux /proc/self/cmdline + /proc/self/environ loader for --lib / --obj without Luma main() (#222)
.Lrt_os_init_chk_start:
.Loic_bss:
    lea rax, [rip + 0]
    cmp qword ptr [rax + 24], 0
    jne .Lrt_os_init_chk_end
    .byte 0xE8; .long 0
.Lrt_os_init_chk_end:

.Lrt_os_proc_init_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rdi
    push rsi
    push rdx
    push rcx
    push r8
    push r9
    push r10
    push r11
.Lopi_bss:
    lea rbx, [rip + 0]
1:  lock bts dword ptr [rbx + 32], 0
    jnc 2f
    pause
    jmp 1b
2:  cmp qword ptr [rbx + 24], 0
    jne .Lopi_unlock
    # Allocate 1 MiB anonymous RW region (256K cmdline, 256K environ, 256K argv[], 256K envp[])
    xor edi, edi
    mov esi, 0x100000
    mov edx, 3                              # PROT_READ | PROT_WRITE
    mov r10d, 0x22                          # MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    mov eax, 9                              # SYS_mmap
    syscall
    cmp rax, -4096
    jae .Lopi_mark
    mov r12, rax
    # Read /proc/self/cmdline -> argv[]
    mov edi, -100                           # AT_FDCWD
    lea rsi, [rip + .Lopi_p_cmd]
    xor edx, edx                            # O_RDONLY
    xor r10d, r10d
    mov eax, 257                            # SYS_openat
    syscall
    test rax, rax
    js .Lopi_env
    mov r13, rax
    mov r14, r12
    mov r15d, 0x3FFFF
3:  mov rdi, r13
    mov rsi, r14
    mov rdx, r15
    xor eax, eax                            # SYS_read
    syscall
    test rax, rax
    jle 4f
    add r14, rax
    sub r15, rax
    jnz 3b
4:  mov rdi, r13
    mov eax, 3                              # SYS_close
    syscall
    mov rsi, r12
    lea r15, [r12 + 0x80000]
    xor ecx, ecx
5:  cmp rsi, r14
    jae 6f
    cmp ecx, 32767
    jae 6f
    mov qword ptr [r15 + rcx * 8], rsi
    inc rcx
7:  cmp rsi, r14
    jae 6f
    cmp byte ptr [rsi], 0
    lea rsi, [rsi + 1]
    jne 7b
    jmp 5b
6:  mov qword ptr [rbx + 0], rcx
    mov qword ptr [rbx + 8], r15
.Lopi_env:
    # Read /proc/self/environ -> envp[]
    mov edi, -100                           # AT_FDCWD
    lea rsi, [rip + .Lopi_p_env]
    xor edx, edx
    xor r10d, r10d
    mov eax, 257                            # SYS_openat
    syscall
    test rax, rax
    js .Lopi_mark
    mov r13, rax
    lea r14, [r12 + 0x40000]
    mov r15d, 0x3FFFF
8:  mov rdi, r13
    mov rsi, r14
    mov rdx, r15
    xor eax, eax                            # SYS_read
    syscall
    test rax, rax
    jle 9f
    add r14, rax
    sub r15, rax
    jnz 8b
9:  mov rdi, r13
    mov eax, 3                              # SYS_close
    syscall
    lea rsi, [r12 + 0x40000]
    lea r15, [r12 + 0xC0000]
    xor ecx, ecx
10: cmp rsi, r14
    jae 12f
    cmp byte ptr [rsi], 0
    jne 13f
    inc rsi
    jmp 10b
13: cmp ecx, 32767
    jae 12f
    mov qword ptr [r15 + rcx * 8], rsi
    inc rcx
11: cmp rsi, r14
    jae 12f
    cmp byte ptr [rsi], 0
    lea rsi, [rsi + 1]
    jne 11b
    jmp 10b
12: mov qword ptr [rbx + 16], r15
.Lopi_mark:
    mov qword ptr [rbx + 24], 1
.Lopi_unlock:
    mov dword ptr [rbx + 32], 0
    pop r11
    pop r10
    pop r9
    pop r8
    pop rcx
    pop rdx
    pop rsi
    pop rdi
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lopi_p_cmd: .asciz "/proc/self/cmdline"
.Lopi_p_env: .asciz "/proc/self/environ"
.Lrt_os_proc_init_end:

# Shared runtime trap formatting body with saturation notice (" or later") when
# line == TRAP_LINE_MAX (131071) or debug col == 4095 (#721).
.macro X64_TRAP_FMT pfx, path_lbl_style
    mov r12d, edi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov rdi, rsp
    lea rsi, [rip + .\pfx\()_s_err]
    call .\pfx\()_cat
    mov ecx, r12d
    shr ecx, TRAP_KIND_SHIFT
    jz 2f
1:  lodsb
    test al, al
    jnz 1b
    loop 1b
2:  call .\pfx\()_cat
    mov eax, r12d
    shr eax, TRAP_KIND_SHIFT
    cmp eax, TRAP_INDEX - 1
    jne 3f
    lea rsi, [rip + .\pfx\()_s_ix1]
    call .\pfx\()_cat
    mov rax, r14
    call .\pfx\()_num
    call .\pfx\()_cat
    mov rax, r15
    call .\pfx\()_num
    call .\pfx\()_cat
3:  lea rsi, [rip + .\pfx\()_s_at]
    test r12d, TRAP_REL_FLAG
    jz 4f
    lea rsi, [rip + .\pfx\()_s_fn]
    call .\pfx\()_cat
    mov rsi, rbx
    call .\pfx\()_cat
    lea rsi, [rip + .\pfx\()_s_def]
4:  call .\pfx\()_cat
    .if \path_lbl_style == 0
.\pfx\()_path:
    lea rsi, [rip + .\pfx\()_path]
    .else
    lea rsi, [rip + .\pfx\()_path_end]
.\pfx\()_path_end:
    .endif
    call .\pfx\()_cat
    mov al, ':'
    stosb
    mov eax, r12d
    shr eax, 12
    and eax, TRAP_LINE_MAX
    xor ebx, ebx
    cmp eax, TRAP_LINE_MAX
    sete bl
    call .\pfx\()_num
    test r12d, TRAP_REL_FLAG
    jnz 5f
    mov al, ':'
    stosb
    mov eax, r12d
    and eax, 4095
    cmp eax, 4095
    jne 50f
    mov bl, 1
50: call .\pfx\()_num
    test bl, bl
    jz 6f
    lea rsi, [rip + .\pfx\()_s_later]
    call .\pfx\()_cat
    jmp 6f
5:  test bl, bl
    jz 51f
    lea rsi, [rip + .\pfx\()_s_later]
    call .\pfx\()_cat
51: mov al, ')'
    stosb
6:  mov al, 10
    stosb
.endm

.macro X64_TRAP_HELPERS pfx
.\pfx\()_cat:
    lodsb
    test al, al
    jz 9f
    stosb
    jmp .\pfx\()_cat
.\pfx\()_num:
    test rax, rax
    jns 7f
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax
7:  xor ecx, ecx
    mov r8d, 10
8:  xor edx, edx
    div r8
    push rdx
    inc ecx
    test rax, rax
    jnz 8b
1:  pop rax
    add al, '0'
    stosb
    loop 1b
9:  ret
.\pfx\()_s_err:   .asciz "error: "
                  .asciz "integer overflow"
                  .asciz "index out of bounds"
                  .asciz "division by zero"
                  .asciz "shift amount out of range"
.\pfx\()_s_ix1:   .asciz " (index "
                  .asciz ", length "
                  .asciz ")"
.\pfx\()_s_at:    .asciz " at "
.\pfx\()_s_fn:    .asciz " in function '"
.\pfx\()_s_def:   .asciz "' (defined at "
.\pfx\()_s_later: .asciz " or later"
.endm

.Lrt_trap721_start:
    and rsp, -16
    sub rsp, 0x1100
    X64_TRAP_FMT Ltr721, 0
    mov rdx, rdi
    mov rsi, rsp
    sub rdx, rsi
    mov edi, 2
.Lrt_trap721_sys_w:
    mov eax, 1
    syscall
    mov edi, 101
.Lrt_trap721_sys_e:
    mov eax, 231
    syscall
    X64_TRAP_HELPERS Ltr721
.Lrt_trap721_end:

.Lrt_uefi_trap721_start:
    cld
    and rsp, -16
    sub rsp, 0x1100
    X64_TRAP_FMT Lutr721, 1
    mov rdx, rdi
    mov rsi, rsp
    sub rdx, rsi
    .byte 0xE8; .long 0
.Lutr721_p_write:
    lea r9, [rip + .Lutr721_p_data]
.Lutr721_p_data:
    cmp qword ptr [r9 + UEFI_DATA_EXITED], 0
    jne .Lutr721_post_ebs
    mov rsp, qword ptr [r9 + UEFI_DATA_RSP]
    mov r13, qword ptr [r9 + UEFI_DATA_ARENA_HEAD]
    test r13, r13
    jz .Lutr721_no_free
    mov rax, qword ptr [r9 + UEFI_DATA_SYSTAB]
    test rax, rax
    jz .Lutr721_no_free
    mov rbx, qword ptr [rax + 0x60]         # SystemTable->BootServices
    test rbx, rbx
    jz .Lutr721_no_free
    mov r14, qword ptr [r13 + 32]           # overflow slab linked list head
    mov qword ptr [r13 + 32], 0
    mov qword ptr [r13 + 24], 0
    mov r15, rsp
    and rsp, -16
    sub rsp, 32
.Lutr721_free_lp:
    test r14, r14
    jz .Lutr721_free_done
    mov r12, qword ptr [r14]                # next slab
    lea rcx, [r14 - 16]                     # raw AllocatePool pointer
    call qword ptr [rbx + 0x48]             # BootServices->FreePool
    mov r14, r12
    jmp .Lutr721_free_lp
.Lutr721_free_done:
    mov rsp, r15
.Lutr721_no_free:
    mov rax, 0x8000000000000015             # EFI_ABORTED
    movups xmm6, xmmword ptr [rsp + 0]
    movups xmm7, xmmword ptr [rsp + 16]
    movups xmm8, xmmword ptr [rsp + 32]
    movups xmm9, xmmword ptr [rsp + 48]
    movups xmm10, xmmword ptr [rsp + 64]
    movups xmm11, xmmword ptr [rsp + 80]
    movups xmm12, xmmword ptr [rsp + 96]
    movups xmm13, xmmword ptr [rsp + 112]
    movups xmm14, xmmword ptr [rsp + 128]
    movups xmm15, xmmword ptr [rsp + 144]
    add rsp, 168
    pop r15
    pop r14
    pop r13
    pop r12
    pop rsi
    pop rdi
    pop rbp
    pop rbx
    ret
.Lutr721_post_ebs:
    and rsp, -16
    sub rsp, 32
    mov rax, qword ptr [r9 + UEFI_DATA_SYSTAB]
    test rax, rax
    jz .Lutr721_halt
    mov rax, qword ptr [rax + 0x58]         # RuntimeServices
    test rax, rax
    jz .Lutr721_halt
    mov ecx, 2                              # EfiResetShutdown
    mov rdx, 0x8000000000000015             # EFI_ABORTED
    xor r8d, r8d
    xor r9d, r9d
    call qword ptr [rax + 0x68]             # ResetSystem
.Lutr721_halt:
    cli
    hlt
    jmp .Lutr721_halt
    X64_TRAP_HELPERS Lutr721
.Lrt_uefi_trap721_end:

.Lrt_win_trap721_start:
    cld
    and rsp, -16
    sub rsp, 0xF00
    X64_TRAP_FMT Lwtr721, 1
    mov r13, rdi
    sub r13, rsp
    mov r14, rsp
    sub rsp, 48
    mov ecx, -12
    .byte 0xFF, 0x15; .long 0
.Lwtr721_p_gsh:
    mov rcx, rax
    mov rdx, r14
    mov r8, r13
    lea r9, [rsp + 40]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15; .long 0
.Lwtr721_p_wf:
    mov ecx, 101
    .byte 0xFF, 0x15; .long 0
.Lwtr721_p_exit:
    X64_TRAP_HELPERS Lwtr721
.Lrt_win_trap721_end:

# cg_emit_trap_mods(rdi=trap_off, rsi=path_insn_off): patch single-file trap source path
# or emit one per-module trap entry jumping back to trap_off (POSIX, UEFI, Windows).
cg_emit_trap_mods:
    push rbx
    push r12
    push r13
    mov r13, rdi
    mov r12, rsi
    cmp qword ptr [rip + g_mod_count], 1
    jbe .Lctm_one
    # Multi-file build: path arrives in r9 from the file's trap entry
    mov rax, qword ptr [rip + g_code_buf]
    add rax, r13
    add rax, r12
    mov dword ptr [rax], 0x00CE894C         # mov rsi, r9
    mov dword ptr [rax + 3], 0x00401F0F     # nop dword ptr [rax]
    xor ebx, ebx
.Lctm_loop:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Lctm_done
    lea rax, [rip + cg_mod_trap]
    cmp dword ptr [rax + rbx * 4], 0
    je .Lctm_next
    mov rcx, qword ptr [rip + g_code_len]
    lea ecx, [ecx + 1]
    mov dword ptr [rax + rbx * 4], ecx
    mov edi, 0xD8D4C; call emit_u24         # lea r9, [rip + path]
    push qword ptr [rip + g_code_len]
    call emit_zero32
    mov rax, rbx
    shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov rdi, qword ptr [rcx + rax + MOD_OFF_DISP]
    push rdi
    call cstr_len
    mov rsi, rax
    pop rdi
    call add_rodata_cstr
    pop rdi
    mov esi, PATCH_RODATA
    mov edx, eax
    call patch_add_plain
    mov rdi, r13
    call cg_emit_jmp_back
.Lctm_next:
    inc rbx
    jmp .Lctm_loop
.Lctm_one:
    mov rdi, qword ptr [rip + g_src_path]
    call cstr_len
    mov rsi, rax
    mov rdi, qword ptr [rip + g_src_path]
    call add_rodata_cstr
    mov rdi, r13
    add rdi, r12
    add rdi, 3
    mov esi, PATCH_RODATA
    mov edx, eax
    call patch_add_plain
.Lctm_done:
    pop r13
    pop r12
    pop rbx
    ret

SEC_BSS
.p2align 3
cg_obj_need_os_init:    .quad 0
cg_os_proc_init_off:    .quad 0

SEC_RODATA
.Lcg_keep_legacy_trap_blobs:
    .quad .Lrt_trap_end - .Lrt_trap_start
    .quad .Lrt_uefi_trap_end - .Lrt_uefi_trap_start
    .quad .Lrt_win_trap_end - .Lrt_win_trap_start
.Lcg_err_missing_helper:
    .asciz "internal compiler error: missing x86_64 runtime helper\n"
.Lcg_e_ext_code:
    .asciz "E0501"
.Lcg_e_ext_t_lin:
    .asciz "extern \"C\" call requires object output or native linking on x86_64"
.Lcg_e_ext_c_lin:
    .asciz "standalone ELF64 executables do not link external C symbols directly"
.Lcg_e_ext_h_lin:
    .asciz "build with '--obj', '--lib', '--link <file>' or '-l<lib>', or use '--target linux-kernel'"
.Lcg_e_ext_t_mac:
    .asciz "extern \"C\" calls are not supported on macos-x86_64"
.Lcg_e_ext_t_fbsd:
    .asciz "extern \"C\" calls are not supported on freebsd-x86_64"
.Lcg_e_ext_t_uefi:
    .asciz "extern \"C\" calls are not supported on uefi"
.Lcg_e_ext_c_other:
    .asciz "this target emits a standalone binary without external C symbol linking"
.Lcg_e_ext_h_other:
    .asciz "extern \"C\" calls are supported on Linux x86_64 (object or native link), linux-kernel, and windows-x86_64 (named DLL imports)"
SEC_TEXT

