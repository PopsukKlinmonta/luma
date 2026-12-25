# compiler/entry/main.s - Pure-ASM Luma CLI Entrypoint (_start, Zero libc)
# Supports both workflows:
#   1. Direct script mode (Python/Node style):  luma <file.lm> [--single-core]
#   2. Cargo-style project mode:                luma new | build | run | check
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_DATA
.p2align 3
m_cli_target:   .quad -1        # -1 = not overridden on CLI

SEC_BSS
.p2align 3
m_argc:         .quad 0
m_argv:         .quad 0
m_in_file:      .quad 0
m_out_file:     .quad 0
m_template:     .quad 0
m_link_count:   .quad 0
m_link_args:    .space 64 * 8   # native linker flags/files (-l*, -L*, -Wl,*, --link <file>)
m_cc_argv:      .space 72 * 8
m_tmp_obj_path: .space 128
m_tmp_exe_path: .space 128
m_test_fns:     .space 256 * 8  # discovered test fn indices for `luma test`
m_test_count:   .quad 0
m_fmt_check:    .quad 0
m_fmt_stdout:   .quad 0
m_fmt_stdin:    .quad 0
m_build_lib:    .quad 0

SEC_TEXT

.global luma_entry
luma_entry:
    # Entry from sys.s (_start) or sys_darwin.s (_main): rdi=argc, rsi=argv, rdx=envp
    mov r12, rdi
    mov r13, rsi
    mov qword ptr [rip + m_argc], r12
    mov qword ptr [rip + m_argv], r13
    mov qword ptr [rip + g_envp], rdx

    # Initialize arenas, default host target, and CPU count
    call arena_init
    test rax, rax
    js .Lfatal_oom
    call sys_default_target
    mov qword ptr [rip + g_target], rax
    call multicore_detect

    cmp r12, 2
    jb .Lusage_exit2

    # Check argv[1]
    mov rbx, qword ptr [r13 + 8]            # argv[1]

    mov rdi, rbx; lea rsi, [rip + .Lf_help];    call cstr_eq; test eax, eax; jnz .Lshow_help_exit0
    mov rdi, rbx; lea rsi, [rip + .Lf_h];       call cstr_eq; test eax, eax; jnz .Lshow_help_exit0
    mov rdi, rbx; lea rsi, [rip + .Lf_ver];     call cstr_eq; test eax, eax; jnz .Lshow_version
    mov rdi, rbx; lea rsi, [rip + .Lf_v];       call cstr_eq; test eax, eax; jnz .Lshow_version
    mov rdi, rbx; lea rsi, [rip + .Lf_vv1];     call cstr_eq; test eax, eax; jnz .Lshow_version_verbose
    mov rdi, rbx; lea rsi, [rip + .Lf_vv2];     call cstr_eq; test eax, eax; jnz .Lshow_version_verbose
    mov rdi, rbx; lea rsi, [rip + .Lc_help];    call cstr_eq; test eax, eax; jnz .Lcmd_help
    mov rdi, rbx; lea rsi, [rip + .Lc_version]; call cstr_eq; test eax, eax; jnz .Lcmd_version

    lea r14, [rip + .Lcmd_tab]
.Lcmd_find:
    mov rsi, qword ptr [r14]
    test rsi, rsi
    jz .Lrun_file
    mov rdi, rbx
    call cstr_eq
    test eax, eax
    jnz .Lcmd_found
    add r14, 24
    jmp .Lcmd_find
.Lcmd_found:
    # `luma <command> -h | --help` prints that command's help
    cmp r12, 3
    jb 1f
    mov r15, qword ptr [r13 + 16]
    mov rdi, r15; lea rsi, [rip + .Lf_help]; call cstr_eq; test eax, eax; jnz 2f
    mov rdi, r15; lea rsi, [rip + .Lf_h];    call cstr_eq; test eax, eax; jnz 2f
1:  jmp qword ptr [r14 + 16]
2:  mov edi, STDOUT_FD
    mov rsi, qword ptr [r14 + 8]
    call write_cstr
    xor edi, edi
    call sys_exit

.Lrun_file:
    # Direct Python/Node-style execution: `luma <file.lm> [flags]`
    mov edi, 1
    call parse_common_flags
    cmp qword ptr [rip + m_in_file], 0
    je .Lusage_exit2
    call do_run_mode
    mov edi, eax
    call sys_exit

# --- `luma --help`, `luma help [command]` ---
.Lshow_help_exit0:
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lhelp_text]
    call write_cstr
    xor edi, edi
    call sys_exit

.Lusage_exit2:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lhelp_text]
    call write_cstr
    mov edi, 2
    call sys_exit

.Lcmd_help:
    cmp r12, 3
    jb .Lshow_help_exit0
    mov rbx, qword ptr [r13 + 16]
    lea r14, [rip + .Lcmd_tab]
.Lch_find:
    mov rsi, qword ptr [r14]
    test rsi, rsi
    jz .Lch_unknown
    mov rdi, rbx
    call cstr_eq
    test eax, eax
    jnz .Lch_found
    add r14, 24
    jmp .Lch_find
.Lch_found:
    mov edi, STDOUT_FD
    mov rsi, qword ptr [r14 + 8]
    call write_cstr
    xor edi, edi
    call sys_exit
.Lch_unknown:
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_topic1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx;                  call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_topic2]; call write_cstr
    mov edi, 2
    call sys_exit

# --- `luma --version`, `luma -vV`, `luma version [-v]` ---
.Lshow_version:
    call version_verbose_flag
    test eax, eax
    jnz .Lshow_version_verbose
    lea rdi, [rip + .Lver_luma]
    call print_version_line
    mov edi, STDOUT_FD; lea rsi, [rip + .Ls_nl]; call write_cstr
    xor edi, edi
    call sys_exit

.Lcmd_version:
    call version_verbose_flag
    test eax, eax
    jnz .Lshow_version_verbose
    lea rdi, [rip + .Lver_go]
    call print_version_line
    mov edi, STDOUT_FD; lea rsi, [rip + .Lver_os]; call write_cstr
    xor edi, edi
    call sys_exit

.Lshow_version_verbose:
    lea rdi, [rip + .Lver_luma]
    call print_version_line
    mov edi, STDOUT_FD; lea rsi, [rip + .Lvv_hash];  call write_cstr
    lea rsi, [rip + g_luma_commit_full_str]
    cmp byte ptr [rsi], 0
    jne 1f
    lea rsi, [rip + .Lvv_unknown]
1:  mov edi, STDOUT_FD;                              call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lvv_date];  call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + g_luma_build_date_str]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lvv_rel];   call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + g_luma_version_str]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lvv_ed];    call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + g_luma_edition_str]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lvv_host];  call write_cstr
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + g_cpu_count]; call write_u64
    mov edi, STDOUT_FD; lea rsi, [rip + .Ls_nl];     call write_cstr
    xor edi, edi
    call sys_exit

# --- `luma new <name> [--template T]` ---
.Lcmd_new:
    cmp r12, 3
    jb .Lnew_missing
    mov rbx, qword ptr [r13 + 16]           # project name
    mov qword ptr [rip + m_template], 0
    mov ecx, 3
.Lnew_arg_loop:
    cmp rcx, r12
    jae .Lnew_exec
    mov rdi, qword ptr [r13 + rcx * 8]
    push rcx
    lea rsi, [rip + .Lf_template]
    call cstr_eq
    pop rcx
    test eax, eax
    jz .Lnew_next
    inc rcx
    cmp rcx, r12
    jae .Lnew_exec
    mov rax, qword ptr [r13 + rcx * 8]
    mov qword ptr [rip + m_template], rax
.Lnew_next:
    inc rcx
    jmp .Lnew_arg_loop
.Lnew_exec:
    mov rdi, rbx
    mov rsi, qword ptr [rip + m_template]
    call project_new
    mov edi, eax
    call sys_exit

.Lnew_missing:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_new_usage]
    call write_cstr
    mov edi, 1
    call sys_exit

# --- `luma build [flags] [file.lm]` ---
.Lcmd_build:
    mov edi, 2
    call parse_common_flags
    call resolve_input_and_output
    test eax, eax
    jnz .Lexit_fail
    # Native linking mode (-l / -L / --link): compile to ELF64 .o then invoke host `cc`
    cmp qword ptr [rip + m_link_count], 0
    je .Lcb_direct
    cmp qword ptr [rip + m_cli_target], TARGET_OBJ
    je .Lcb_direct
    mov qword ptr [rip + g_target], TARGET_OBJ
    call compile_pipeline
    test eax, eax
    jnz .Lexit_fail
    call link_with_cc
    test eax, eax
    jnz .Lexit_fail
    xor edi, edi
    call sys_exit

.Lcb_direct:
    call compile_pipeline
    test eax, eax
    jnz .Lexit_fail

    # Determine output file mode (0755 for executables, 0644 for MBR/UEFI/.o images)
    mov ecx, 0755
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_X86_64
    je .Lcb_write
    cmp rax, TARGET_MACOS_X64
    je .Lcb_write
    cmp rax, TARGET_MACOS_ARM64
    je .Lcb_write
    cmp rax, TARGET_LINUX_ARM64
    je .Lcb_write
    cmp rax, TARGET_RISCV64
    je .Lcb_write
    cmp rax, TARGET_RISCV32
    je .Lcb_write
    cmp rax, TARGET_WINDOWS_X64
    je .Lcb_write
    cmp rax, TARGET_WINDOWS_ARM64
    je .Lcb_write
    cmp rax, TARGET_WINDOWS_ARM32
    je .Lcb_write
    cmp rax, TARGET_LINUX_X86
    je .Lcb_write
    cmp rax, TARGET_WINDOWS_X86
    je .Lcb_write
    cmp rax, TARGET_LINUX_ARM32
    je .Lcb_write
    mov ecx, 0644
.Lcb_write:
    mov rdi, qword ptr [rip + m_out_file]
    mov rsi, qword ptr [rip + g_out_buf]
    mov rdx, qword ptr [rip + g_out_len]
    call write_entire_file
    test rax, rax
    js .Lerr_write_out

    # Print build summary (size + mode)
    mov edi, STDOUT_FD; lea rsi, [rip + .Lb_ok1]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + m_out_file]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lb_ok2]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + g_out_len]; call write_u64
    mov edi, STDOUT_FD; lea rsi, [rip + .Lb_ok3]; call write_cstr
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne .Lcb_sc_msg
    cmp qword ptr [rip + g_single_core], 0
    jne .Lcb_sc_msg
    mov edi, STDOUT_FD; lea rsi, [rip + .Lb_mc]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + g_cpu_count]; call write_u64
    mov edi, STDOUT_FD; lea rsi, [rip + .Lb_mc_end]; call write_cstr
    jmp .Lcb_done
.Lcb_sc_msg:
    mov edi, STDOUT_FD; lea rsi, [rip + .Lb_sc]; call write_cstr
.Lcb_done:
    xor edi, edi
    call sys_exit

# --- `luma run [flags] [file.lm]` ---
.Lcmd_run:
    mov edi, 2
    call parse_common_flags
    call do_run_mode
    mov edi, eax
    call sys_exit

# --- `luma check [flags] [file.lm]` ---
.Lcmd_check:
    mov edi, 2
    call parse_common_flags
    call resolve_input_only
    test eax, eax
    jnz .Lexit_fail
    call run_frontend_and_sema
    test eax, eax
    jnz .Lexit_fail
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lchk_ok]
    call write_cstr
    xor edi, edi
    call sys_exit

# --- `luma test [flags] [file.lm]` ---
.Lcmd_test:
    mov edi, 2
    call parse_common_flags
    cmp qword ptr [rip + m_in_file], 0
    jne .Lct_run_file
    # Project mode: try src/main.lm (or tests/basic.lm if src/main.lm has 0 tests)
    call project_load_manifest
    cmp rax, -2
    je .Lexit_fail
    test eax, eax
    js .Lct_no_proj
    call merge_proj_link_args
    lea rax, [rip + .Ldef_test_lm]
    mov rdi, rax
    mov rsi, qword ptr [rip + g_src_buf]
    mov edx, 64
    call read_entire_file
    test rax, rax
    js 1f
    lea rax, [rip + .Ldef_test_lm]
    mov qword ptr [rip + m_in_file], rax
    jmp .Lct_run_file
1:  lea rax, [rip + .Ldef_main_lm]
    mov qword ptr [rip + m_in_file], rax
    jmp .Lct_run_file
.Lct_no_proj:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_no_input]
    call write_cstr
    jmp .Lexit_fail

.Lct_run_file:
    call run_frontend_and_sema
    test eax, eax
    jnz .Lexit_fail

    # Discover module-0 functions marked @test or named test_* (0 params)
    mov qword ptr [rip + m_test_count], 0
    xor r12d, r12d
.Lct_scan:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lct_scan_done
    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    cmp byte ptr [rax + FN_OFF_MOD], 0
    jne .Lct_scan_next
    cmp dword ptr [rax + FN_OFF_NPARAMS], 0
    jne .Lct_scan_next
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lct_scan_next
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_TEST
    jnz .Lct_add_test
    # Check "test_" prefix (len >= 5)
    cmp dword ptr [rax + FN_OFF_NAME_LEN], 5
    jb .Lct_scan_next
    mov rcx, qword ptr [rax + FN_OFF_NAME_PTR]
    cmp dword ptr [rcx], 0x74736574         # "test"
    jne .Lct_scan_next
    cmp byte ptr [rcx + 4], 95              # '_'
    jne .Lct_scan_next
.Lct_add_test:
    mov rcx, qword ptr [rip + m_test_count]
    cmp rcx, 256
    jae .Lct_scan_next
    lea rdx, [rip + m_test_fns]
    mov qword ptr [rdx + rcx * 8], r12
    inc rcx
    mov qword ptr [rip + m_test_count], rcx
.Lct_scan_next:
    inc r12
    jmp .Lct_scan

.Lct_scan_done:
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_run1]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + m_test_count]; call write_u64
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_run2]; call write_cstr

    xor r12d, r12d                          # idx
    xor r13d, r13d                          # pass count
    xor r14d, r14d                          # fail count
.Lct_exec_loop:
    cmp r12, qword ptr [rip + m_test_count]
    jae .Lct_summary
    lea rcx, [rip + m_test_fns]
    mov rbx, qword ptr [rcx + r12 * 8]      # fn_idx
    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    push rax
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_item]; call write_cstr
    pop rax
    mov edi, STDOUT_FD
    mov rsi, qword ptr [rax + FN_OFF_NAME_PTR]
    mov edx, dword ptr [rax + FN_OFF_NAME_LEN]
    call sys_write
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_dots]; call write_cstr

    mov qword ptr [rip + g_test_fn_idx], rbx
    call backend_emit_for_target
    mov qword ptr [rip + g_test_fn_idx], -1
    test rax, rax
    jnz .Lct_one_fail
    mov rdi, qword ptr [rip + g_out_buf]
    mov rsi, qword ptr [rip + g_out_len]
    call run_elf_in_memory
    test eax, eax
    jnz .Lct_one_fail_code
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_ok]; call write_cstr
    inc r13
    jmp .Lct_exec_next
.Lct_one_fail:
    mov eax, 1
.Lct_one_fail_code:
    push rax
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_fail1]; call write_cstr
    pop rsi
    mov edi, STDOUT_FD; call write_u64
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_fail2]; call write_cstr
    inc r14
.Lct_exec_next:
    inc r12
    jmp .Lct_exec_loop

.Lct_summary:
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_res]; call write_cstr
    test r14, r14
    jnz 1f
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_res_ok]; call write_cstr
    jmp 2f
1:  mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_res_fl]; call write_cstr
2:  mov edi, STDOUT_FD; mov rsi, r13; call write_u64
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_p]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, r14; call write_u64
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_f]; call write_cstr
    xor edi, edi
    test r14, r14
    setnz dil
    call sys_exit

# --- `luma fmt [--check | --stdout | --stdin] [file.lm ...]` ---
.Lcmd_fmt:
    mov qword ptr [rip + m_fmt_check], 0
    mov qword ptr [rip + m_fmt_stdout], 0
    mov qword ptr [rip + m_fmt_stdin], 0
    xor r14d, r14d                          # files processed
    xor r15d, r15d                          # any needs-formatting / error count
    mov r12d, 2
.Lcf_arg_loop:
    cmp r12, qword ptr [rip + m_argc]
    jae .Lcf_after_args
    mov rcx, qword ptr [rip + m_argv]
    mov rbx, qword ptr [rcx + r12 * 8]
    mov rdi, rbx; lea rsi, [rip + .Lf_check];  call cstr_eq; test eax, eax; jnz .Lcf_set_chk
    mov rdi, rbx; lea rsi, [rip + .Lf_stdout]; call cstr_eq; test eax, eax; jnz .Lcf_set_out
    mov rdi, rbx; lea rsi, [rip + .Lf_stdin];  call cstr_eq; test eax, eax; jnz .Lcf_set_in
    cmp byte ptr [rbx], 45                  # '-'
    je .Lcf_bad_flag
    # Format file rbx
    inc r14
    mov rdi, rbx
    mov rsi, qword ptr [rip + g_src_buf]
    mov edx, SRC_BUF_CAP - 1
    call read_entire_file
    test rax, rax
    js .Lcf_open_err
    mov rdi, qword ptr [rip + g_src_buf]
    mov rsi, rax
    push rax
    mov rdx, qword ptr [rip + g_out_buf]
    mov ecx, OUT_BUF_CAP - 1
    call luma_format_source
    pop r8                                  # orig_len
    test rax, rax
    js .Lcf_open_err
    mov r9, rax                             # new_len
    cmp qword ptr [rip + m_fmt_stdout], 0
    je .Lcf_chk_diff
    mov edi, STDOUT_FD
    mov rsi, qword ptr [rip + g_out_buf]
    mov rdx, r9
    call sys_write
    jmp .Lcf_next_arg
.Lcf_chk_diff:
    cmp r8, r9
    jne .Lcf_changed
    # Bytewise compare g_src_buf and g_out_buf
    mov rdi, qword ptr [rip + g_src_buf]
    mov rsi, qword ptr [rip + g_out_buf]
    xor ecx, ecx
1:  cmp rcx, r8
    jae .Lcf_next_arg                       # identical -> no rewrite needed
    mov dl, byte ptr [rdi + rcx]
    cmp dl, byte ptr [rsi + rcx]
    jne .Lcf_changed
    inc rcx
    jmp 1b
.Lcf_changed:
    cmp qword ptr [rip + m_fmt_check], 0
    je .Lcf_write_back
    inc r15
    mov edi, STDERR_FD; lea rsi, [rip + .Lfmt_need]; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Ls_nl]; call write_cstr
    jmp .Lcf_next_arg
.Lcf_write_back:
    mov rdi, rbx
    mov rsi, qword ptr [rip + g_out_buf]
    mov rdx, r9
    mov ecx, 0644
    call write_entire_file
    test rax, rax
    jns .Lcf_next_arg
.Lcf_open_err:
    inc r15
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_open1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_open2]; call write_cstr
    jmp .Lcf_next_arg
.Lcf_set_chk:
    mov qword ptr [rip + m_fmt_check], 1
    jmp .Lcf_next_arg
.Lcf_set_out:
    mov qword ptr [rip + m_fmt_stdout], 1
    jmp .Lcf_next_arg
.Lcf_set_in:
    mov qword ptr [rip + m_fmt_stdin], 1
    jmp .Lcf_next_arg
.Lcf_bad_flag:
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_flag1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_flag2]; call write_cstr
    mov edi, 2
    call sys_exit
.Lcf_next_arg:
    inc r12
    jmp .Lcf_arg_loop

.Lcf_after_args:
    cmp qword ptr [rip + m_fmt_stdin], 0
    je .Lcf_chk_none
    # Read stdin into g_src_buf and write formatted output to stdout
    xor r12d, r12d
.Lcf_sin_loop:
    mov rdx, SRC_BUF_CAP - 1
    sub rdx, r12
    jbe .Lcf_sin_done
    xor edi, edi                            # STDIN_FD
    mov rsi, qword ptr [rip + g_src_buf]
    add rsi, r12
    call sys_read
    test rax, rax
    jle .Lcf_sin_done
    add r12, rax
    jmp .Lcf_sin_loop
.Lcf_sin_done:
    mov rdi, qword ptr [rip + g_src_buf]
    mov rsi, r12
    mov rdx, qword ptr [rip + g_out_buf]
    mov ecx, OUT_BUF_CAP - 1
    call luma_format_source
    test rax, rax
    js .Lexit_fail
    mov edi, STDOUT_FD
    mov rsi, qword ptr [rip + g_out_buf]
    mov rdx, rax
    call sys_write
    xor edi, edi
    call sys_exit
.Lcf_chk_none:
    test r14, r14
    jnz .Lcf_done
    # Default in project mode: format src/main.lm
    call project_load_manifest
    test eax, eax
    js .Lct_no_proj
    lea rbx, [rip + .Ldef_main_lm]
    mov rdi, rbx
    mov rsi, qword ptr [rip + g_src_buf]
    mov edx, SRC_BUF_CAP - 1
    call read_entire_file
    test rax, rax
    js .Lcf_open_err
    mov rdi, qword ptr [rip + g_src_buf]
    mov rsi, rax
    push rax
    mov rdx, qword ptr [rip + g_out_buf]
    mov ecx, OUT_BUF_CAP - 1
    call luma_format_source
    pop r8
    test rax, rax
    js .Lexit_fail
    mov r9, rax
    cmp qword ptr [rip + m_fmt_stdout], 0
    je 1f
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + g_out_buf]; mov rdx, r9; call sys_write
    jmp .Lcf_done
1:  cmp r8, r9
    jne 2f
    mov rdi, qword ptr [rip + g_src_buf]; mov rsi, qword ptr [rip + g_out_buf]
    xor ecx, ecx
3:  cmp rcx, r8; jae .Lcf_done
    mov dl, byte ptr [rdi + rcx]; cmp dl, byte ptr [rsi + rcx]; jne 2f
    inc rcx; jmp 3b
2:  cmp qword ptr [rip + m_fmt_check], 0
    je 4f
    inc r15
    mov edi, STDERR_FD; lea rsi, [rip + .Lfmt_need]; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Ls_nl]; call write_cstr
    jmp .Lcf_done
4:  mov rdi, rbx; mov rsi, qword ptr [rip + g_out_buf]; mov rdx, r9; mov ecx, 0644
    call write_entire_file
.Lcf_done:
    xor edi, edi
    test r15, r15
    setnz dil
    call sys_exit

.Lerr_write_out:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_wout]
    call write_cstr
.Lexit_fail:
    mov edi, 1
    call sys_exit

.Lfatal_oom:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_oom]
    call write_cstr
    mov edi, 1
    call sys_exit

# Shared Driver Subroutines

# version_verbose_flag() -> eax = 1 if argv[2] is -v or --verbose
version_verbose_flag:
    xor eax, eax
    cmp qword ptr [rip + m_argc], 3
    jb 9f
    push rbx
    mov rbx, qword ptr [rip + m_argv]
    mov rbx, qword ptr [rbx + 16]
    mov rdi, rbx; lea rsi, [rip + .Lf_verbose_s]; call cstr_eq
    test eax, eax
    jnz 1f
    mov rdi, rbx; lea rsi, [rip + .Lf_verbose];   call cstr_eq
1:  pop rbx
9:  ret

# print_version_line(rdi=prefix): "<prefix>0.2.1 (<commit> <date>)" on stdout, no newline
print_version_line:
    mov rsi, rdi
    mov edi, STDOUT_FD; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + g_luma_version_str]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Ls_lparen]; call write_cstr
    cmp byte ptr [rip + g_luma_commit_str], 0
    je 1f
    mov edi, STDOUT_FD; lea rsi, [rip + g_luma_commit_str]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Ls_space]; call write_cstr
1:  mov edi, STDOUT_FD; lea rsi, [rip + g_luma_build_date_str]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Ls_rparen]; call write_cstr
    ret

# parse_common_flags(edi=start_argv_idx)
parse_common_flags:
    push rbx
    push r12
    push r13
    mov r12d, edi
    mov r13, qword ptr [rip + m_argv]
    mov qword ptr [rip + m_in_file], 0
    mov qword ptr [rip + m_out_file], 0
    mov qword ptr [rip + m_cli_target], -1
    mov qword ptr [rip + g_release], 0
    mov qword ptr [rip + g_single_core], 0
    mov qword ptr [rip + g_no_ovf_checks], 0
    mov qword ptr [rip + m_link_count], 0
    mov qword ptr [rip + m_build_lib], 0

.Lpcf_loop:
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_done
    mov rbx, qword ptr [r13 + r12 * 8]

    mov rdi, rbx; lea rsi, [rip + .Lf_release]; call cstr_eq; test eax, eax; jnz .Lpcf_rel
    mov rdi, rbx; lea rsi, [rip + .Lf_sc];      call cstr_eq; test eax, eax; jnz .Lpcf_sc
    mov rdi, rbx; lea rsi, [rip + .Lf_no_ovf];  call cstr_eq; test eax, eax; jnz .Lpcf_no_ovf
    mov rdi, rbx; lea rsi, [rip + .Lf_target];  call cstr_eq; test eax, eax; jnz .Lpcf_target
    mov rdi, rbx; lea rsi, [rip + .Lf_out];     call cstr_eq; test eax, eax; jnz .Lpcf_out
    mov rdi, rbx; lea rsi, [rip + .Lf_obj];     call cstr_eq; test eax, eax; jnz .Lpcf_obj
    mov rdi, rbx; lea rsi, [rip + .Lf_c];       call cstr_eq; test eax, eax; jnz .Lpcf_obj
    mov rdi, rbx; lea rsi, [rip + .Lf_lib];     call cstr_eq; test eax, eax; jnz .Lpcf_lib
    mov rdi, rbx; lea rsi, [rip + .Lf_j];       call cstr_eq; test eax, eax; jnz .Lpcf_j
    mov rdi, rbx; lea rsi, [rip + .Lf_link];    call cstr_eq; test eax, eax; jnz .Lpcf_link_file

    # Pass-through native linker flags: -l<lib>, -L<dir>, -Wl,<arg>, -l <lib>, -L <dir>
    cmp byte ptr [rbx], '-'
    jne 1f
    movzx eax, byte ptr [rbx + 1]
    cmp al, 'l'; je .Lpcf_link_flag
    cmp al, 'L'; je .Lpcf_link_flag
    cmp al, 'W'
    jne 2f
    cmp byte ptr [rbx + 2], 'l'
    jne 2f
    cmp byte ptr [rbx + 3], ','
    je .Lpcf_link_push
2:  cmp byte ptr [rbx + 1], 0
    jne .Lpcf_bad_flag
1:  cmp qword ptr [rip + m_in_file], 0
    jne .Lpcf_two_files
    mov qword ptr [rip + m_in_file], rbx
    jmp .Lpcf_next

.Lpcf_link_flag:
    cmp byte ptr [rbx + 2], 0
    jne .Lpcf_link_push
    # Two-token form: -l <name> or -L <dir>
    mov rax, qword ptr [rip + m_link_count]
    cmp rax, 62; jae .Lpcf_next
    lea rcx, [rip + m_link_args]
    mov qword ptr [rcx + rax * 8], rbx
    inc rax
    mov qword ptr [rip + m_link_count], rax
    inc r12
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_no_value
    mov rbx, qword ptr [r13 + r12 * 8]
.Lpcf_link_push:
    mov rax, qword ptr [rip + m_link_count]
    cmp rax, 64; jae .Lpcf_next
    lea rcx, [rip + m_link_args]
    mov qword ptr [rcx + rax * 8], rbx
    inc rax
    mov qword ptr [rip + m_link_count], rax
    jmp .Lpcf_next
.Lpcf_link_file:
    inc r12
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_no_value
    mov rbx, qword ptr [r13 + r12 * 8]
    jmp .Lpcf_link_push

.Lpcf_rel:
    mov qword ptr [rip + g_release], 1
    jmp .Lpcf_next
.Lpcf_sc:
    mov qword ptr [rip + g_single_core], 1
    jmp .Lpcf_next
.Lpcf_no_ovf:
    mov qword ptr [rip + g_no_ovf_checks], 1
    jmp .Lpcf_next
.Lpcf_obj:
    mov qword ptr [rip + m_cli_target], TARGET_OBJ
    jmp .Lpcf_next
.Lpcf_lib:
    mov qword ptr [rip + m_build_lib], 1
    lea rbx, [rip + .Lcc_shared]
    jmp .Lpcf_link_push
.Lpcf_j:
    inc r12
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_no_value
    mov rdi, qword ptr [r13 + r12 * 8]
    lea rsi, [rip + .Ls_one]
    call cstr_eq
    test eax, eax
    jz .Lpcf_next
    mov qword ptr [rip + g_single_core], 1
    jmp .Lpcf_next
.Lpcf_target:
    inc r12
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_no_value
    mov rdi, qword ptr [r13 + r12 * 8]
    call target_parse_cstr
    test rax, rax
    js .Lpcf_bad_target
    mov qword ptr [rip + m_cli_target], rax
    jmp .Lpcf_next
.Lpcf_out:
    inc r12
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_no_value
    mov rax, qword ptr [r13 + r12 * 8]
    mov qword ptr [rip + m_out_file], rax
.Lpcf_next:
    inc r12
    jmp .Lpcf_loop
.Lpcf_done:
    pop r13
    pop r12
    pop rbx
    ret
.Lpcf_bad_flag:
    lea rsi, [rip + .Lerr_flag1]
    mov rdx, rbx
    lea rcx, [rip + .Lerr_flag2]
    jmp .Lpcf_fail
.Lpcf_no_value:
    lea rsi, [rip + .Lerr_noval1]
    mov rdx, rbx
    lea rcx, [rip + .Lerr_noval2]
    jmp .Lpcf_fail
.Lpcf_bad_target:
    lea rsi, [rip + .Lerr_target1]
    mov rdx, qword ptr [r13 + r12 * 8]
    lea rcx, [rip + .Lerr_target2]
    jmp .Lpcf_fail
.Lpcf_two_files:
    lea rsi, [rip + .Lerr_two1]
    mov rdx, rbx
    lea rcx, [rip + .Lerr_two2]
.Lpcf_fail:
    push rcx
    push rdx
    mov edi, STDERR_FD
    call write_cstr
    pop rsi
    mov edi, STDERR_FD
    call write_cstr
    pop rsi
    mov edi, STDERR_FD
    call write_cstr
    mov edi, 2
    call sys_exit

# merge_proj_link_args(): appends [dependencies.native] flags from luma.toml into m_link_args
merge_proj_link_args:
    xor ecx, ecx
    lea r8, [rip + g_proj_link_args]
    lea r9, [rip + m_link_args]
1:  cmp rcx, qword ptr [rip + g_proj_link_count]
    jae 2f
    mov rax, qword ptr [rip + m_link_count]
    cmp rax, 64
    jae 2f
    mov rdx, qword ptr [r8 + rcx * 8]
    mov qword ptr [r9 + rax * 8], rdx
    inc rax
    mov qword ptr [rip + m_link_count], rax
    inc rcx
    jmp 1b
2:  ret

# resolve_input_only() -> sets m_in_file (from luma.toml project if omitted)
resolve_input_only:
    cmp qword ptr [rip + m_in_file], 0
    jne .Lrio_ok
    call project_load_manifest
    cmp rax, -2
    je .Lrio_ver_err
    test eax, eax
    js .Lrio_no_proj
    call merge_proj_link_args
    lea rax, [rip + .Ldef_main_lm]
    mov qword ptr [rip + m_in_file], rax
.Lrio_ok:
    mov rax, qword ptr [rip + m_cli_target]
    cmp rax, -1
    je 1f
    mov qword ptr [rip + g_target], rax
1:  xor eax, eax
    ret
.Lrio_no_proj:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_no_input]
    call write_cstr
.Lrio_ver_err:
    mov eax, 1
    ret

# resolve_input_and_output() -> resolves both m_in_file and m_out_file
resolve_input_and_output:
    push rbx
    mov ebx, 0              # 1 if in project mode
    cmp qword ptr [rip + m_in_file], 0
    jne .Lriao_chk_out
    call project_load_manifest
    cmp rax, -2
    je .Lriao_ver_err
    test eax, eax
    js .Lriao_err
    call merge_proj_link_args
    mov ebx, 1
    lea rax, [rip + .Ldef_main_lm]
    mov qword ptr [rip + m_in_file], rax
.Lriao_chk_out:
    # Apply CLI target override before picking extension
    mov rax, qword ptr [rip + m_cli_target]
    cmp rax, -1
    je .Lriao_out_chk2
    mov qword ptr [rip + g_target], rax
.Lriao_out_chk2:
    cmp qword ptr [rip + m_out_file], 0
    jne .Lriao_ok
    test ebx, ebx
    jz .Lriao_def_out
    call project_prepare_outpath
    mov qword ptr [rip + m_out_file], rax
    jmp .Lriao_ok
.Lriao_def_out:
    lea rax, [rip + .Ldef_out]
    cmp qword ptr [rip + m_build_lib], 0
    jne .Lriao_def_so
    cmp qword ptr [rip + g_target], TARGET_ARM_CM
    je .Lriao_def_uf2
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lriao_def_obj
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    jne .Lriao_set_def
.Lriao_def_obj:
    lea rax, [rip + .Ldef_out_o]
    jmp .Lriao_set_def
.Lriao_def_uf2:
    lea rax, [rip + .Ldef_out_uf2]
    jmp .Lriao_set_def
.Lriao_def_so:
    lea rax, [rip + .Ldef_out_so]
.Lriao_set_def:
    mov qword ptr [rip + m_out_file], rax
.Lriao_ok:
    xor eax, eax
    pop rbx
    ret
.Lriao_err:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_no_input]
    call write_cstr
.Lriao_ver_err:
    mov eax, 1
    pop rbx
    ret

# run_frontend_and_sema() -> loads file, runs lexer, parser, sema, opt
run_frontend_and_sema:
    push rbx
    call arena_reset

    mov rdi, qword ptr [rip + m_in_file]
    call modules_load
    cmp rax, -2
    je .Lrfs_open_err
    test rax, rax
    jnz .Lrfs_err

    # Execute sema + optimizer via multicore dispatcher (runs on worker thread when
    # multi-core is enabled, or inline when --single-core / @single_core is set)
    lea rdi, [rip + sema_and_opt_worker]
    xor esi, esi
    call multicore_spawn_and_join

    cmp qword ptr [rip + g_err_count], 0
    jne .Lrfs_err

    # Re-apply explicit CLI --target override if user specified one
    mov rax, qword ptr [rip + m_cli_target]
    cmp rax, -1
    je .Lrfs_ok
    mov qword ptr [rip + g_target], rax
.Lrfs_ok:
    xor eax, eax
    pop rbx
    ret

.Lrfs_open_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_open1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, qword ptr [rip + m_in_file]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_open2]; call write_cstr
.Lrfs_err:
    mov eax, 1
    pop rbx
    ret

sema_and_opt_worker:
    call sema_run
    test rax, rax
    jnz .Lsow_done
    mov rax, qword ptr [rip + m_cli_target]
    cmp rax, -1
    je .Lsow_opt
    mov qword ptr [rip + g_target], rax
.Lsow_opt:
    call opt_run
.Lsow_done:
    ret

# compile_pipeline() -> runs full frontend + sema + opt + target backend
compile_pipeline:
    call run_frontend_and_sema
    test eax, eax
    jnz .Lcp_err
    call backend_emit_for_target
    test rax, rax
    jnz .Lcp_err
    xor eax, eax
    ret
.Lcp_err:
    mov eax, 1
    ret

# do_run_mode() -> compiles in memory and immediately runs ELF64 (Python/Node style)
do_run_mode:
    call resolve_input_only
    test eax, eax
    jnz .Ldrm_err
    # If native linker deps are present (-l/-L/--link or [dependencies.native]), link temp exe & run
    cmp qword ptr [rip + m_link_count], 0
    jne .Ldrm_linked
    call compile_pipeline
    test eax, eax
    jnz .Ldrm_err
    mov rdi, qword ptr [rip + g_target]
    call sys_is_runnable_target
    test eax, eax
    jnz .Ldrm_exec
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_run_nonhost]
    call write_cstr
    mov eax, 1
    ret
.Ldrm_exec:
    mov rdi, qword ptr [rip + g_out_buf]
    mov rsi, qword ptr [rip + g_out_len]
    call run_elf_in_memory
    ret
.Ldrm_linked:
    mov qword ptr [rip + g_target], TARGET_OBJ
    call compile_pipeline
    test eax, eax
    jnz .Ldrm_err
    call sys_getpid
    lea rdi, [rip + m_tmp_exe_path]
    lea rsi, [rip + .Ltmp_exe_pref]
    mov edx, 14
    call mem_copy
    lea rcx, [rip + m_tmp_exe_path + 14]
    sub rsp, 32
    lea r8, [rsp + 31]
    xor r9d, r9d
1:  xor edx, edx
    mov r10d, 10
    div r10d
    add dl, 48
    dec r8
    mov byte ptr [r8], dl
    inc r9d
    test eax, eax
    jnz 1b
2:  mov al, byte ptr [r8]
    mov byte ptr [rcx], al
    inc r8
    inc rcx
    dec r9d
    jnz 2b
    add rsp, 32
    mov byte ptr [rcx], 0
    lea rax, [rip + m_tmp_exe_path]
    mov qword ptr [rip + m_out_file], rax
    call link_with_cc_quiet
    test eax, eax
    jnz .Ldrm_err
    lea rdi, [rip + m_tmp_exe_path]
    call sys_spawn_path
    push rax
    lea rdi, [rip + m_tmp_exe_path]
    call sys_unlink
    pop rax
    ret
.Ldrm_err:
    mov eax, 1
    ret

# link_with_cc() -> eax (0 ok, 1 err): writes temp .o, runs host cc, removes temp .o
link_with_cc:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    xor eax, eax
    jmp .Llwc_body
link_with_cc_quiet:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    mov eax, 1
.Llwc_body:
    push rax                                # quiet flag (0=print summary, 1=quiet)

    # Build "/tmp/luma_link_<pid>.o"
    call sys_getpid
    mov r12d, eax
    lea rdi, [rip + m_tmp_obj_path]
    lea rsi, [rip + .Ltmp_obj_pref]
    mov edx, 15
    call mem_copy
    lea rcx, [rip + m_tmp_obj_path + 15]
    sub rsp, 32
    lea r8, [rsp + 31]
    mov eax, r12d
    xor r9d, r9d
1:  xor edx, edx
    mov r10d, 10
    div r10d
    add dl, '0'
    dec r8
    mov byte ptr [r8], dl
    inc r9d
    test eax, eax
    jnz 1b
2:  mov al, byte ptr [r8]
    mov byte ptr [rcx], al
    inc r8
    inc rcx
    dec r9d
    jnz 2b
    add rsp, 32
    mov byte ptr [rcx], '.'
    mov byte ptr [rcx + 1], 'o'
    mov byte ptr [rcx + 2], 0

    # Write ELF64 .o into temp file
    lea rdi, [rip + m_tmp_obj_path]
    mov rsi, qword ptr [rip + g_out_buf]
    mov rdx, qword ptr [rip + g_out_len]
    mov ecx, 0644
    call write_entire_file
    test rax, rax
    js .Llwc_err

    # Build argv: ["cc", tmp_obj, "-o", m_out_file, m_link_args..., NULL]
    lea rbx, [rip + m_cc_argv]
    lea rax, [rip + .Lcc_arg0];       mov qword ptr [rbx + 0], rax
    lea rax, [rip + m_tmp_obj_path];  mov qword ptr [rbx + 8], rax
    lea rax, [rip + .Lf_out];         mov qword ptr [rbx + 16], rax
    mov rax, qword ptr [rip + m_out_file]; mov qword ptr [rbx + 24], rax
    mov r13d, 4
    xor ecx, ecx
    lea rdx, [rip + m_link_args]
3:  cmp rcx, qword ptr [rip + m_link_count]
    jae 4f
    mov rax, qword ptr [rdx + rcx * 8]
    mov qword ptr [rbx + r13 * 8], rax
    inc r13
    inc rcx
    jmp 3b
4:  mov qword ptr [rbx + r13 * 8], 0

    mov rdi, rbx
    call sys_spawn_cc
    mov r12d, eax
    lea rdi, [rip + m_tmp_obj_path]
    call sys_unlink
    test r12d, r12d
    jnz .Llwc_cc_fail

    pop rax
    test eax, eax
    jnz 5f
    mov edi, STDOUT_FD; lea rsi, [rip + .Llnk_ok1]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + m_out_file]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Llnk_ok2]; call write_cstr
5:  xor eax, eax
    jmp .Llwc_ret
.Llwc_cc_fail:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_cc_fail]
    call write_cstr
.Llwc_err:
    pop rax
    mov eax, 1
.Llwc_ret:
    pop r13
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Lf_help:       .asciz "--help"
.Lf_h:          .asciz "-h"
.Lf_ver:        .asciz "--version"
.Lf_v:          .asciz "-V"
.Lf_release:    .asciz "--release"
.Lf_sc:         .asciz "--single-core"
.Lf_no_ovf:     .asciz "--no-overflow-checks"
.Lf_target:     .asciz "--target"
.Lf_out:        .asciz "-o"
.Lf_obj:        .asciz "--obj"
.Lf_c:          .asciz "-c"
.Lf_lib:        .asciz "--lib"
.Lcc_shared:    .asciz "-shared"
.Ldef_out_so:   .asciz "libluma.so"
.Ldef_out_uf2:  .asciz "a.uf2"
.Lf_j:          .asciz "-j"
.Lf_link:       .asciz "--link"
.Lf_template:   .asciz "--template"
.Lf_check:      .asciz "--check"
.Lf_stdout:     .asciz "--stdout"
.Lf_stdin:      .asciz "--stdin"
.Ltmp_obj_pref: .asciz "/tmp/luma_link_"
.Ltmp_exe_pref: .asciz "/tmp/luma_run_"
.Ldef_test_lm:  .asciz "tests/basic.lm"
.Ltst_run1:     .asciz "running "
.Ltst_run2:     .asciz " tests\n"
.Ltst_item:     .asciz "  test "
.Ltst_dots:     .asciz " ... "
.Ltst_ok:       .asciz "ok\n"
.Ltst_fail1:    .asciz "FAILED (exit "
.Ltst_fail2:    .asciz ")\n"
.Ltst_res:      .asciz "\ntest result: "
.Ltst_res_ok:   .asciz "ok. "
.Ltst_res_fl:   .asciz "FAILED. "
.Ltst_p:        .asciz " passed; "
.Ltst_f:        .asciz " failed\n"
.Lfmt_need:     .asciz "needs formatting: "
.Lcc_arg0:      .asciz "cc"
.Llnk_ok1:      .asciz "Linked -> "
.Llnk_ok2:      .asciz " (native C/FFI via cc)\n"
.Lerr_cc_fail:  .asciz "error: native linker (cc) failed\n"
.Ls_one:        .asciz "1"

.Lc_new:        .asciz "new"
.Lc_build:      .asciz "build"
.Lc_run:        .asciz "run"
.Lc_check:      .asciz "check"
.Lc_test:       .asciz "test"
.Lc_fmt:        .asciz "fmt"

.Ldef_main_lm:  .asciz "src/main.lm"
.Ldef_out:      .asciz "a.out"
.Ldef_out_o:    .asciz "a.o"

.Lf_vv1:        .asciz "-vV"
.Lf_vv2:        .asciz "-Vv"
.Lf_verbose_s:  .asciz "-v"
.Lf_verbose:    .asciz "--verbose"
.Lc_help:       .asciz "help"
.Lc_version:    .asciz "version"

.Ls_nl:         .asciz "\n"
.Ls_space:      .asciz " "
.Ls_lparen:     .asciz " ("
.Ls_rparen:     .asciz ")"
.Lver_luma:     .asciz "luma "
.Lver_go:       .asciz "luma version "
.if HOST_DARWIN
.Lver_os:       .asciz " darwin/x86_64\n"
.elseif HOST_WIN64
.Lver_os:       .asciz " windows/x86_64\n"
.else
.Lver_os:       .asciz " linux/x86_64\n"
.endif
.Lvv_hash:      .asciz "\nbinary: luma\ncommit-hash: "
.Lvv_unknown:   .asciz "unknown"
.Lvv_date:      .asciz "\nbuild-date: "
.Lvv_rel:       .asciz "\nrelease: "
.Lvv_ed:        .asciz "\nedition: "
.if HOST_DARWIN
.Lvv_host:      .asciz "\nhost: x86_64-apple-darwin\ncpus: "
.elseif HOST_WIN64
.Lvv_host:      .asciz "\nhost: x86_64-pc-windows\ncpus: "
.else
.Lvv_host:      .asciz "\nhost: x86_64-unknown-linux\ncpus: "
.endif

.Lerr_topic1:   .asciz "luma help "
.Lerr_topic2:   .asciz ": unknown help topic. Run 'luma help'.\n"
.Lerr_flag1:    .asciz "error: unknown flag '"
.Lerr_flag2:    .asciz "'\n  help / what you can do: run 'luma help build' for the list of flags; pass each flag as its own argument\n"
.Lerr_noval1:   .asciz "error: '"
.Lerr_noval2:   .asciz "' needs a value after it\n"
.Lerr_target1:  .asciz "error: unknown target '"
.Lerr_target2:  .asciz "'\n  help / what you can do: use one of x86_64, linux-arm64, linux-arm32, linux-x86, riscv64, riscv32, arm-cortex-m, pico, macos-arm64, macos-x86_64, windows-x86_64, windows-x86, windows-arm64, windows-arm32, obj, linux-kernel, uefi, uefi-arm64, mbr\n"
.Lerr_two1:     .asciz "error: more than one input file ('"
.Lerr_two2:     .asciz "')\n  help / what you can do: pass a single .lm file\n"

.Lhelp_text:
    .ascii "Luma is a small, memory-safe systems language with a compiler written in x86_64 assembly.\n\n"
    .ascii "Usage:\n"
    .ascii "    luma <file.lm> [--single-core]   run a file directly\n"
    .ascii "    luma <command> [arguments]\n\n"
    .ascii "Commands:\n"
    .ascii "    new        create a new project\n"
    .ascii "    build      compile a project or file\n"
    .ascii "    run        compile and run a project or file\n"
    .ascii "    check      check types and memory safety only\n"
    .ascii "    test       discover and run @test / test_* functions\n"
    .ascii "    fmt        format Luma source files\n"
    .ascii "    version    print the Luma version\n"
    .ascii "    help       show help for a command\n\n"
    .ascii "Options:\n"
    .ascii "    -h, --help       print help\n"
    .ascii "    -V, --version    print version info (-vV for more detail)\n\n"
    .asciz "Run 'luma help <command>' for more information on a command.\n"

.Lhelp_new:
    .ascii "Usage: luma new <name> [--template <template>]\n\n"
    .ascii "Create a project directory <name> with luma.toml and src/main.lm.\n\n"
    .ascii "Options:\n"
    .asciz "    --template <template>    app (default), lib, mbr, uefi, kernel, embedded\n"

.Lhelp_build:
    .ascii "Usage: luma build [options] [FILE]\n\n"
    .ascii "Compile FILE, or src/main.lm when run inside a project.\n\n"
    .ascii "Options:\n"
    .ascii "    -o <path>          output file (default: a.out, a.o with --obj, libluma.so with --lib)\n"
    .ascii "    --obj, -c          emit relocatable ELF64 .o for linking with C/system libraries\n"
    .ascii "    --lib              build a native shared library (.so) exporting 'export \"C\"' symbols\n"
    .ascii "    --release            smaller binary; runtime errors name the function, not the line\n"
    .ascii "    --no-overflow-checks disable integer overflow traps (wrapping arithmetic; bounds checks stay on)\n"
    .ascii "    --target <target>    x86_64 (default), linux-arm64, linux-arm32, linux-x86, riscv64, riscv32, arm-cortex-m, pico, macos-arm64, macos-x86_64, windows-x86_64, windows-x86, windows-arm64, windows-arm32, obj, linux-kernel, uefi, uefi-arm64, mbr\n"
    .ascii "    --single-core        do not run loops on several cores\n"
    .asciz "    -j 1                 same as --single-core\n"

.Lhelp_run:
    .ascii "Usage: luma run [options] [FILE]\n\n"
    .ascii "Compile FILE, or the project in the current directory, and run it from memory.\n"
    .ascii "`luma FILE` does the same.\n\n"
    .ascii "Options:\n"
    .ascii "    --release            same code as `luma build --release`\n"
    .ascii "    --no-overflow-checks disable integer overflow traps (wrapping arithmetic)\n"
    .asciz "    --single-core        do not run loops on several cores\n"

.Lhelp_check:
    .ascii "Usage: luma check [FILE]\n\n"
    .asciz "Check types and memory safety of FILE, or the current project, without generating code.\n"

.Lhelp_test:
    .ascii "Usage: luma test [options] [FILE]\n\n"
    .ascii "Discover and run all '@test' and 'test_*' functions in isolated processes.\n"
    .asciz "Inside a project, runs tests/basic.lm (or src/main.lm) when FILE is omitted.\n"

.Lhelp_fmt:
    .ascii "Usage: luma fmt [--check | --stdout | --stdin] [FILE...]\n\n"
    .ascii "Format Luma source files with 4-space indentation while preserving comments.\n\n"
    .ascii "Options:\n"
    .ascii "    --check     exit 1 if any file is not formatted\n"
    .ascii "    --stdout    print formatted output to stdout without modifying files\n"
    .asciz "    --stdin     read source from stdin and print formatted output to stdout\n"

.Lhelp_version:
    .ascii "Usage: luma version [-v]\n\n"
    .ascii "Print the Luma version, commit and build date.\n\n"
    .ascii "Options:\n"
    .asciz "    -v, --verbose    also print the edition, host and CPU count (same as luma -vV)\n"

.Lhelp_help:
    .ascii "Usage: luma help [command]\n\n"
    .asciz "Show help for a command, or the list of commands.\n"

SEC_RELRO
.p2align 3
# name, help text, handler
.Lcmd_tab:
    .quad .Lc_new,     .Lhelp_new,     .Lcmd_new
    .quad .Lc_build,   .Lhelp_build,   .Lcmd_build
    .quad .Lc_run,     .Lhelp_run,     .Lcmd_run
    .quad .Lc_check,   .Lhelp_check,   .Lcmd_check
    .quad .Lc_test,    .Lhelp_test,    .Lcmd_test
    .quad .Lc_fmt,     .Lhelp_fmt,     .Lcmd_fmt
    .quad .Lc_version, .Lhelp_version, .Lcmd_version
    .quad .Lc_help,    .Lhelp_help,    .Lcmd_help
    .quad 0

SEC_RODATA
.Lerr_new_usage:.asciz "error: missing project name\n  usage: luma new <project-name> [--template app|lib|mbr|uefi|kernel|embedded]\n"
.Lerr_no_input: .asciz "error: no input file provided and no 'luma.toml' found in current directory\n  help / what you can do: pass a .lm file ('luma file.lm') or run inside a project created with 'luma new <name>'\n"
.Lerr_open1:    .asciz "error: could not open source file '"
.Lerr_open2:    .asciz "'\n  help / what you can do: verify the file path exists and is readable\n"
.Lerr_wout:     .asciz "error: failed to write output binary file\n"
.Lerr_oom:      .asciz "fatal: mmap arena allocation failed\n"
.Lerr_run_nonhost: .asciz "error[E0501]: cannot directly execute non-host bare-metal target on Linux\n  caused by: target produces bare-metal/firmware machine code (e.g. MBR or UEFI .efi) rather than a Linux ELF64 binary\n  help / what you can do: use 'luma build --target mbr -o boot.bin' or '--target uefi -o app.efi' and boot it with QEMU\n"

.Lb_ok1:        .asciz "Compiled -> "
.Lb_ok2:        .asciz " ("
.Lb_ok3:        .asciz " bytes, "
.Lb_mc:         .asciz "multi-core default: "
.Lb_mc_end:     .asciz " CPUs)\n"
.Lb_sc:         .asciz "single-core mode)\n"
.Lchk_ok:       .asciz "OK: memory safety and type checks passed (0 errors)\n"
