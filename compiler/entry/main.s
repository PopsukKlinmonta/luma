# SPDX-License-Identifier: GPL-3.0-or-later
# Luma compiler. See NOTICE for retained MIT rights and ADDITIONAL_TERMS.md for covered additions.
# Supports both workflows:
#   1. Direct script mode (Python/Node style):  luma <file.lm> [flags] [--] [args...]
#   2. Cargo-style project mode:                luma new | build | run | check
.intel_syntax noprefix
.include "compiler/common/defs.inc"

# Only the Linux x86-64 host has the GNU tar launcher.
.if (HOST_DARWIN == 0) && (HOST_WIN64 == 0) && (HOST_ARM64 == 0) && (HOST_FREEBSD == 0)
.equ .Lcan_package, 1
.else
.equ .Lcan_package, 0
.endif

SEC_DATA
.p2align 3
m_cli_target:   .quad -1        # -1 = not overridden on CLI

SEC_BSS
.p2align 3
m_argc:         .quad 0
m_argv:         .quad 0
m_in_file:      .quad 0
m_is_run:       .quad 0
.global g_run_argv
g_run_argv:     .quad 0      # borrowed tail of m_argv, starting with the source path
m_out_file:     .quad 0
m_link_count:   .quad 0
.global g_native_link
g_native_link:  .quad 0         # build/run needs an intermediate ELF object for cc
m_link_args:    .space LINK_ARG_CAP * 8
m_cc_argv:      .space (LINK_ARG_CAP + 7) * 8    # cc, object, -o, output, args, -lssl, -lcrypto, NULL
m_tmp_obj_dir:  .space 96
m_tmp_obj_path: .space 128
m_tmp_exe_dir:  .space 96
m_tmp_exe_path: .space 128
m_tmp_ld_seq:   .quad 0
m_tmp_argv:     .space 8 * 8
m_test_list_buf:.space 65536
m_test_list_dir:.space 64
m_test_list_path:.space 80
m_test_list_seq:.quad 0
m_proj_path_buf:.space 320
m_test_base_tgt:.quad 0
m_test_base_sc: .quad 0
m_test_has_ext: .quad 0
m_test_pass_tot:.quad 0
m_test_fail_tot:.quad 0
m_warned_nobc:  .quad 0
m_err_parent:   .space 512
m_norm_path:    .space 4096
m_probe_path:   .space 4112
m_norm_dd:      .space 512
m_rm_orig:      .space 4096     # original luma.toml snapshot for `luma remove` rollback
m_test_fns:     .space 256 * 8  # discovered test fn indices for `luma test`
m_test_count:   .quad 0
m_build_lib:    .quad 0
m_build_obj:    .quad 0
m_is_build:     .quad 0
m_is_check:     .quad 0
m_all_targets:  .quad 0
m_package:      .quad 0
m_archive_path: .space 512
m_archive_dir:  .space 64
m_archive_tmp:  .space 96
m_libc:         .quad 0         # 0 default, 1 glibc, 2 musl
m_static:       .quad 0

SEC_TEXT

.global luma_entry
luma_entry:
    # Entry from sys.s (_start) or sys_darwin.s (_main): rdi=argc, rsi=argv, rdx=envp
    mov r12, rdi
    mov r13, rsi
    mov qword ptr [rip + m_argc], r12
    mov qword ptr [rip + m_argv], r13
    mov qword ptr [rip + g_envp], rdx

    cmp r12, 2
    jb .Lusage_exit2

    # Check argv[1] for fast-exit flags before arena/sysctl init!
    mov rbx, qword ptr [r13 + 8]            # argv[1]

    mov rdi, rbx; lea rsi, [rip + .Lf_help];    call cstr_eq; test eax, eax; jnz .Lshow_help_exit0
    mov rdi, rbx; lea rsi, [rip + .Lf_h];       call cstr_eq; test eax, eax; jnz .Lshow_help_exit0
    mov rdi, rbx; lea rsi, [rip + .Lf_ver];     call cstr_eq; test eax, eax; jnz .Lshow_version
    mov rdi, rbx; lea rsi, [rip + .Lf_v];       call cstr_eq; test eax, eax; jnz .Lshow_version
    mov rdi, rbx; lea rsi, [rip + .Lf_vv1];     call cstr_eq; test eax, eax; jnz .Lshow_version_verbose
    mov rdi, rbx; lea rsi, [rip + .Lf_vv2];     call cstr_eq; test eax, eax; jnz .Lshow_version_verbose
    mov rdi, rbx; lea rsi, [rip + .Lc_help];    call cstr_eq; test eax, eax; jnz .Lcmd_help
    mov rdi, rbx; lea rsi, [rip + .Lc_version]; call cstr_eq; test eax, eax; jnz .Lcmd_version

    # Initialize single contiguous arena, default host target, and CPU count
    call arena_init
    test rax, rax
    js fatal_arena_oom
.if HOST_WIN64
    lea rax, [rsp - PARSE_STACK_SMALL]      # Windows checks the stack bounds of a thread
    mov rcx, rax
.else
    mov edi, STACK_CAP
    call sys_mmap_anon
    test rax, rax
    js 1f
    add rax, STACK_CAP - 4096               # keep a mapped top guard page above initial rsp for libSystem/Rosetta unwinders
    mov rsp, rax
    sub rax, PARSE_STACK
    lea rcx, [rax + PARSE_STACK - BLOCK_STACK]
    jmp 2f
1:  lea rax, [rsp - PARSE_STACK_SMALL]
    mov rcx, rax
2:
.endif
    mov qword ptr [rip + g_parse_floor], rax
    mov qword ptr [rip + g_block_floor], rcx
    call sys_default_target
    mov qword ptr [rip + g_target], rax
    call multicore_detect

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
2:  mov edi, dword ptr [r14 + 8]
    jmp .Lprint_cmd_help_exit0

.Lrun_file:
    # Detect unknown subcommands like `luma biuld` (#305):
    # if argv[1] does not start with '-', does not exist, has no slash, and does not end in .lm -> unknown command (exit 2)
    cmp byte ptr [rbx], '-'
    je .Lrf_parse
    sub rsp, 16
    mov rdi, rbx
    mov rsi, rsp
    call sys_stat_dev_ino
    add rsp, 16
    test rax, rax
    jns .Lrf_parse
    # Scan for path separator
    mov rdi, rbx
.Lrf_scan_sep:
    movzx eax, byte ptr [rdi]
    test al, al
    jz .Lrf_chk_ext
    cmp al, '/'
    je .Lrf_parse
.if HOST_WIN64
    cmp al, 92
    je .Lrf_parse
.endif
    inc rdi
    jmp .Lrf_scan_sep
.Lrf_chk_ext:
    mov rax, rdi
    sub rax, rbx
    cmp rax, 3
    jb .Lrf_unknown_cmd
    cmp byte ptr [rdi - 3], '.'
    jne .Lrf_unknown_cmd
    cmp byte ptr [rdi - 2], 'l'
    jne .Lrf_unknown_cmd
    cmp byte ptr [rdi - 1], 'm'
    je .Lrf_parse
.Lrf_unknown_cmd:
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_unk_cmd1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx;                    call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_unk_cmd2]; call write_cstr
    mov edi, 2
    call sys_exit
.Lrf_parse:
    mov qword ptr [rip + m_is_run], 1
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
    mov edi, TEXT_HELP
    call text_get
    mov rsi, rax
    mov edi, STDOUT_FD
    call write_cstr
    xor edi, edi
    call sys_exit

.Lusage_exit2:
    mov edi, TEXT_HELP
    call text_get
    mov rsi, rax
    mov edi, STDERR_FD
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
    mov edi, dword ptr [r14 + 8]
.Lprint_cmd_help_exit0:
    mov r15d, edi
    cmp r15d, -1
    je .Lpche_comp
    cmp r15d, -2
    je .Lpche_remove
    cmp r15d, -3
    je .Lpche_init
    call text_get
    mov rsi, rax
    mov edi, STDOUT_FD
    call write_cstr
    mov edi, r15d
    call print_extra_help
    xor edi, edi
    call sys_exit
.Lpche_comp:
    lea rsi, [rip + .Lhelp_completions]
    jmp .Lpche_raw
.Lpche_remove:
    lea rsi, [rip + .Lhelp_remove]
    jmp .Lpche_raw
.Lpche_init:
    lea rsi, [rip + .Lhelp_init]
.Lpche_raw:
    mov edi, STDOUT_FD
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

.Lcmd_targets:
    cmp r12, 3
    jne .Ltargets_usage
    mov rdi, qword ptr [r13 + 16]
    lea rsi, [rip + .Lc_list]
    call cstr_eq
    test eax, eax
    jz .Ltargets_usage
    mov edi, TEXT_TARGETS
    call text_get
    mov rsi, rax
    mov edi, STDOUT_FD
    call write_cstr
    xor edi, edi
    call sys_exit
.Ltargets_usage:
    mov edi, TEXT_HELP_TARGETS
    call text_get
    mov rsi, rax
    mov edi, STDERR_FD
    call write_cstr
    mov edi, 2
    call sys_exit

# --- `luma completions <bash|zsh|fish>` (#792) ---
.Lcmd_completions:
    cmp r12, 3
    jne .Lcomp_usage
    mov rbx, qword ptr [r13 + 16]
    mov rdi, rbx; lea rsi, [rip + .Lc_bash]; call cstr_eq; test eax, eax; jnz .Lcomp_print_bash
    mov rdi, rbx; lea rsi, [rip + .Lc_zsh];  call cstr_eq; test eax, eax; jnz .Lcomp_print_zsh
    mov rdi, rbx; lea rsi, [rip + .Lc_fish]; call cstr_eq; test eax, eax; jnz .Lcomp_print_fish
.Lcomp_usage:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lhelp_completions]
    call write_cstr
    mov edi, 2
    call sys_exit
.Lcomp_print_bash:
    lea rsi, [rip + .Lcomp_bash]
    jmp .Lcomp_emit
.Lcomp_print_zsh:
    lea rsi, [rip + .Lcomp_zsh]
    jmp .Lcomp_emit
.Lcomp_print_fish:
    lea rsi, [rip + .Lcomp_fish]
.Lcomp_emit:
    mov edi, STDOUT_FD
    call write_cstr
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
    call multicore_detect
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

# Keep editable local installs independent of Git.
.Lcmd_install:
    cmp r12, 4
    jne .Lci_remote
    mov rdi, qword ptr [r13 + 16]
    lea rsi, [rip + .Lf_path]
    call cstr_eq
    test eax, eax
    jz .Lci_remote
    mov rdi, qword ptr [r13 + 24]
    call pkg_install
    jmp .Lci_exit
.Lci_remote:
    lea rdi, [r12 - 2]
    lea rsi, [r13 + 16]
    call pkg_git_cli
    cmp eax, 2
    je .Lci_usage
.Lci_exit:
    mov edi, eax
    call sys_exit
.Lci_usage:
    mov edi, TEXT_HELP_INSTALL
    call text_get
    mov rsi, rax
    mov edi, STDERR_FD
    call write_cstr
    mov edi, 2
    call sys_exit

# --- `luma remove <name>` (#577) ---
# Removes <name> from [dependencies] in luma.toml and regenerates luma.lock via pkg_install(0).
.Lcmd_remove:
    cmp r12, 3
    jne .Lrm_usage
    mov rbx, qword ptr [r13 + 16]           # package name
    cmp byte ptr [rbx], 0
    je .Lrm_usage
    cmp byte ptr [rbx], '-'
    je .Lrm_usage
    mov rdi, rbx
    call cstr_len
    mov r14, rax                            # name_len

    lea rdi, [rip + g_manifest_path]
    lea rsi, [rip + m_rm_orig]
    mov edx, 4095
    call read_entire_file
    test rax, rax
    js .Lrm_read_err
    mov r15, rax                            # orig_len

    xor r12d, r12d                          # pos = 0
    xor r13d, r13d                          # in_deps = 0
    lea r8, [rip + m_rm_orig]
.Lrm_line:
    cmp r12, r15
    jae .Lrm_not_found
    mov r9, r12                             # line_start
    mov r10, r12
.Lrm_find_eol:
    cmp r10, r15
    jae .Lrm_got_eol
    cmp byte ptr [r8 + r10], 10
    je .Lrm_inc_eol
    inc r10
    jmp .Lrm_find_eol
.Lrm_inc_eol:
    inc r10                                 # include trailing '\n'
.Lrm_got_eol:
    mov rcx, r9
.Lrm_skip_ws:
    cmp rcx, r10
    jae .Lrm_next_line
    movzx eax, byte ptr [r8 + rcx]
    cmp al, ' '; je 1f
    cmp al, 9;   jne 2f
1:  inc rcx
    jmp .Lrm_skip_ws
2:  cmp al, 10;  je .Lrm_next_line
    cmp al, 13;  je .Lrm_next_line
    cmp al, '#'; je .Lrm_next_line
    cmp al, '['; je .Lrm_section
    test r13d, r13d
    jz .Lrm_next_line

    # Inside [dependencies]: match bare or quoted key followed by optional space and '='
    xor edx, edx                            # quote char (0 = bare)
    cmp al, '"'
    je .Lrm_quoted
    cmp al, 39                              # '\''
    jne .Lrm_cmp_key
.Lrm_quoted:
    mov edx, eax
    inc rcx
.Lrm_cmp_key:
    lea rax, [rcx + r14]
    cmp rax, r10
    ja .Lrm_next_line
    xor r11d, r11d
.Lrm_cmp_loop:
    cmp r11, r14
    jae .Lrm_cmp_end
    movzx eax, byte ptr [r8 + rcx]
    movzx edi, byte ptr [rbx + r11]
    cmp eax, edi
    jne .Lrm_next_line
    inc rcx
    inc r11
    jmp .Lrm_cmp_loop
.Lrm_cmp_end:
    test edx, edx
    jz .Lrm_eq_ws
    cmp rcx, r10
    jae .Lrm_next_line
    movzx eax, byte ptr [r8 + rcx]
    cmp eax, edx
    jne .Lrm_next_line
    inc rcx
.Lrm_eq_ws:
    cmp rcx, r10
    jae .Lrm_next_line
    movzx eax, byte ptr [r8 + rcx]
    cmp al, ' '; je 3f
    cmp al, 9;   jne 4f
3:  inc rcx
    jmp .Lrm_eq_ws
4:  cmp al, '='
    je .Lrm_found
    jmp .Lrm_next_line

.Lrm_section:
    xor r13d, r13d
    inc rcx                                 # past '['
.Lrm_sec_ws1:
    cmp rcx, r10
    jae .Lrm_next_line
    movzx eax, byte ptr [r8 + rcx]
    cmp al, ' '; je 5f
    cmp al, 9;   jne 6f
5:  inc rcx
    jmp .Lrm_sec_ws1
6:  lea rax, [rcx + 12]
    cmp rax, r10
    ja .Lrm_next_line
    lea rsi, [rip + .Lrm_deps_key]
    xor r11d, r11d
.Lrm_sec_cmp:
    cmp r11, 12
    jae .Lrm_sec_ws2
    movzx eax, byte ptr [r8 + rcx]
    movzx edi, byte ptr [rsi + r11]
    cmp eax, edi
    jne .Lrm_next_line
    inc rcx
    inc r11
    jmp .Lrm_sec_cmp
.Lrm_sec_ws2:
    cmp rcx, r10
    jae .Lrm_next_line
    movzx eax, byte ptr [r8 + rcx]
    cmp al, ' '; je 7f
    cmp al, 9;   jne 8f
7:  inc rcx
    jmp .Lrm_sec_ws2
8:  cmp al, ']'
    jne .Lrm_next_line
    inc rcx
.Lrm_sec_tail:
    cmp rcx, r10
    jae .Lrm_sec_ok
    movzx eax, byte ptr [r8 + rcx]
    cmp al, ' '; je 9f
    cmp al, 9;   je 9f
    cmp al, 13;  je 9f
    cmp al, 10;  je .Lrm_sec_ok
    cmp al, '#'; je .Lrm_sec_ok
    jmp .Lrm_next_line
9:  inc rcx
    jmp .Lrm_sec_tail
.Lrm_sec_ok:
    mov r13d, 1
.Lrm_next_line:
    mov r12, r10
    jmp .Lrm_line

.Lrm_found:
    # Splice [0..r9) + [r10..r15) into g_out_buf and atomically write luma.toml
    mov r12, r9                             # prefix_len
    mov r13, r15
    sub r13, r10                            # suffix_len
    mov r14, r10                            # suffix_off
    test r12, r12
    jz 1f
    mov rdi, qword ptr [rip + g_out_buf]
    lea rsi, [rip + m_rm_orig]
    mov rdx, r12
    call mem_copy
1:  test r13, r13
    jz 2f
    mov rdi, qword ptr [rip + g_out_buf]
    add rdi, r12
    lea rsi, [rip + m_rm_orig]
    add rsi, r14
    mov rdx, r13
    call mem_copy
2:  lea rdi, [rip + g_manifest_path]
    mov rsi, qword ptr [rip + g_out_buf]
    lea rdx, [r12 + r13]
    mov ecx, 0644
    call write_entire_file
    test rax, rax
    js .Lrm_write_err

    # Regenerate luma.lock for the remaining dependencies; rollback luma.toml on failure.
    xor edi, edi
    call pkg_install
    test eax, eax
    jnz .Lrm_rollback
    mov edi, STDOUT_FD; lea rsi, [rip + .Lrm_ok]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, rbx;             call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Ls_nl];  call write_cstr
    xor edi, edi
    call sys_exit
.Lrm_rollback:
    mov r12d, eax
    lea rdi, [rip + g_manifest_path]
    lea rsi, [rip + m_rm_orig]
    mov rdx, r15
    mov ecx, 0644
    call write_entire_file
    mov edi, r12d
    call sys_exit
.Lrm_not_found:
    mov edi, STDERR_FD; lea rsi, [rip + .Lrm_err_nf1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx;                  call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lrm_err_nf2]; call write_cstr
    jmp .Lexit_fail
.Lrm_read_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lrm_err_rd];  call write_cstr
    jmp .Lexit_fail
.Lrm_write_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lrm_err_wr];  call write_cstr
    jmp .Lexit_fail
.Lrm_usage:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lhelp_remove]
    call write_cstr
    mov edi, 2
    call sys_exit

# --- `luma new <name> [--template T]` ---
.Lcmd_new:
    cmp r12, 3
    jb .Lnew_missing
    mov rbx, qword ptr [r13 + 16]           # destination directory
    cmp byte ptr [rbx], '-'; je .Lnew_missing
    cmp byte ptr [rbx], 0; je .Lnew_missing
    xor esi, esi
    cmp r12, 3
    je .Lnew_exec
    cmp r12, 5
    jne .Lnew_missing
    mov rdi, qword ptr [r13 + 24]
    lea rsi, [rip + .Lf_template]
    call cstr_eq
    test eax, eax
    jz .Lnew_missing
    mov rsi, qword ptr [r13 + 32]
.Lnew_exec:
    mov rdi, rbx
    call project_new
    mov edi, eax
    call sys_exit

.Lnew_missing:
    lea rsi, [rip + .Lerr_new_usage]
    jmp .Lusage_error

# --- `luma init [--template T]` ---
.Lcmd_init:
    xor edi, edi
    cmp r12, 2
    je .Linit_exec
    cmp r12, 4
    jne .Linit_usage
    mov rdi, qword ptr [r13 + 16]
    lea rsi, [rip + .Lf_template]
    call cstr_eq
    test eax, eax
    jz .Linit_usage
    mov rdi, qword ptr [r13 + 24]
.Linit_exec:
    call project_init
    mov edi, eax
    call sys_exit

.Linit_usage:
    lea rsi, [rip + .Lerr_init_usage]
    jmp .Lusage_error

# Package only the executable produced by this invocation. Never scan
# a project tree or include previous builds, .env files or dependencies.
.Lcmd_package:
.if .Lcan_package
    mov qword ptr [rip + m_package], 1
.else
    jmp .Lpackage_host
.endif

# --- `luma build [flags] [file.lm]` ---
.Lcmd_build:
    mov qword ptr [rip + m_is_build], 1
    mov edi, 2
    call parse_common_flags
    mov r12, qword ptr [rip + m_in_file]    # NULL for a project build
    call resolve_input_only
    test eax, eax
    jnz .Lexit_fail
    cmp qword ptr [rip + m_package], 0
    je .Lbuild_flags
    mov qword ptr [rip + g_release], 1
    mov rax, qword ptr [rip + m_out_file]
    or rax, qword ptr [rip + m_build_lib]
    or rax, qword ptr [rip + m_build_obj]
    or rax, r12
    jnz .Lpackage_invalid
    # Require one portable filename. The full suffix is appended later.
    lea rdi, [rip + g_proj_name]
    cmp byte ptr [rdi], '.'; je .Lpackage_invalid
    cmp byte ptr [rdi], '-'; je .Lpackage_invalid
    cmp byte ptr [rdi], 0; je .Lpackage_invalid
1:  movzx eax, byte ptr [rdi]
    inc rdi
    test al, al; jz .Lbuild_flags
    cmp al, '-'; je 1b
    cmp al, '_'; je 1b
    cmp al, '.'; je 1b
    lea edx, [rax - '0']
    cmp edx, 9; jbe 1b
    or al, 32
    sub al, 'a'
    cmp al, 25; jbe 1b
    jmp .Lpackage_invalid
.Lbuild_flags:
    cmp qword ptr [rip + m_static], 0
    je 1f
    cmp qword ptr [rip + m_build_lib], 0
    jne .Llibc_usage
    cmp qword ptr [rip + m_link_count], 0
    je 1f
    mov rax, qword ptr [rip + m_link_count]
    cmp rax, LINK_ARG_CAP
    jae .Lpcf_too_many_links
    lea rdi, [rip + m_link_args]
    lea rsi, [rip + .Lcc_static]
    mov qword ptr [rdi + rax * 8], rsi
    inc qword ptr [rip + m_link_count]
1:  mov rax, qword ptr [rip + m_libc]
    or rax, qword ptr [rip + m_static]
    jz 2f
    cmp qword ptr [rip + m_cli_target], TARGET_OBJ
    je .Llibc_usage
2:  cmp qword ptr [rip + m_all_targets], 0
    jne .Lbuild_desktops
.Lbuild_one:
    call compile_pipeline
    test eax, eax
    jnz .Lexit_fail
    cmp qword ptr [rip + m_all_targets], 0
    je 1f
    mov rax, qword ptr [rip + m_cli_target]
    cmp rax, qword ptr [rip + g_target]
    jne .Lall_invalid
1:
    cmp qword ptr [rip + m_package], 0
    je .Lbuild_resolve
    cmp qword ptr [rip + g_native_link], 0
    jne .Lbuild_resolve
    lea rdi, [rip + project_targets]
    mov rax, qword ptr [rip + g_target]
1:  cmp qword ptr [rdi + 8], 0
    je .Lpackage_invalid
    cmp rax, qword ptr [rdi]
    je .Lbuild_resolve
    add rdi, 16
    jmp 1b
.Lbuild_resolve:
    # Resolve the final extension after processing any source @target.
    mov rdi, r12
    call resolve_output
    call check_build_output
    cmp qword ptr [rip + g_native_link], 0
    je .Lcb_direct
.if .Lcan_package
    call link_with_cc
    test eax, eax
    jnz .Lexit_fail
    jmp .Lcb_done
.else
    jmp .Lexit_fail
.endif

.Lcb_direct:
.if (HOST_DARWIN == 0) && (HOST_WIN64 == 0)
    .equ BUILD_ETXTBSY, 26
    .equ BUILD_RETRY_NS, 10000000
    mov ebx, 20
.Lcb_attempt:
.endif
    # Determine output file mode (0755 for executables, 0644 for MBR/UEFI/.o images)
    mov ecx, 0755
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_X86_64
    je .Lcb_write
    cmp rax, TARGET_MACOS_X64
    je .Lcb_write
    cmp rax, TARGET_MACOS_ARM64
    je .Lcb_write
    cmp rax, TARGET_FREEBSD_X64
    je .Lcb_write
    cmp rax, TARGET_FREEBSD_ARM64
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
    # write_entire_file in compiler/common/str.s atomically writes a temp file in the
    # same directory and renames it over regular writable targets (#594, #297, #299),
    # assigning a fresh inode on macOS while keeping /dev/null and old files on failure safe.
    mov rdi, qword ptr [rip + m_out_file]
    mov rsi, qword ptr [rip + g_out_buf]
    mov rdx, qword ptr [rip + g_out_len]
    call write_entire_file
.if (HOST_DARWIN == 0) && (HOST_WIN64 == 0)
    # Linux/FreeBSD can keep the old executable busy briefly after a multicore run.
    # Recheck the destination after each wait. Never unlink a running binary.
    cmp rax, -BUILD_ETXTBSY
    jne .Lcb_result
    dec ebx
    js .Lerr_write_out
    mov edi, BUILD_RETRY_NS
    call sys_sleep_ns
    call check_build_output
    jmp .Lcb_attempt
.Lcb_result:
.endif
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
    cmp qword ptr [rip + m_package], 0
    je .Lpackage_ok
.if .Lcan_package
    # Stage a private archive on the destination filesystem. If tar or
    # rename fails, leave any earlier package untouched.
    lea rdi, [rip + m_archive_path]
    mov rsi, qword ptr [rip + m_out_file]
    lea rdx, [rip + .Lpkg_ext]
    call cstr_concat
    call sys_getpid
    lea rdi, [rip + m_archive_dir]
    lea rsi, [rip + .Lpkg_stage]
    mov edx, .Lpkg_stage_end - .Lpkg_stage
    push rax
    call mem_copy
    pop rax
    lea rdi, [rip + m_archive_dir + (.Lpkg_stage_end - .Lpkg_stage)]
    mov ecx, 10
1:  xor edx, edx
    div ecx
    add dl, '0'
    mov byte ptr [rdi], dl
    inc rdi
    test eax, eax
    jnz 1b
    mov byte ptr [rdi], 0
    lea rdi, [rip + m_archive_dir]
    mov esi, 0700
    call sys_mkdir
    test rax, rax; js .Lpackage_failed
    lea rdi, [rip + m_archive_tmp]
    lea rsi, [rip + m_archive_dir]
    lea rdx, [rip + .Lpkg_tmp]
    call cstr_concat
    lea rdi, [rip + .Lpkg_argv]
    call sys_spawn_tar
    test eax, eax; jnz .Lpackage_cleanup
    lea rdi, [rip + m_archive_tmp]
    lea rsi, [rip + m_archive_path]
    call sys_rename
    test rax, rax; js .Lpackage_cleanup
    call .Lpackage_rmdir
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpkg_ok]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + m_archive_path]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Ls_nl]; call write_cstr
    jmp .Lpackage_ok
.Lpackage_rmdir:
    lea rdi, [rip + m_archive_dir]
    mov eax, SYS_RMDIR
    syscall
    ret
.Lpackage_cleanup:
    lea rdi, [rip + m_archive_tmp]
    call sys_unlink
    call .Lpackage_rmdir
.Lpackage_failed:
    lea rsi, [rip + .Lerr_package]
    jmp .Lall_error
.endif
.Lpackage_ok:
    xor edi, edi
    call sys_exit
.Lpackage_invalid:
    lea rsi, [rip + .Lerr_package_usage]
    jmp .Lall_error
.Lpackage_host:
    lea rsi, [rip + .Lerr_package_host]
    jmp .Lall_error

# Each child inherits the parsed project and flags. Run the ordinary build
# in isolation so backend state and output buffers never span two targets.
.Lbuild_desktops:
.if HOST_DARWIN
    jmp .Lall_host
.elseif HOST_WIN64
    jmp .Lall_host
.elseif HOST_FREEBSD
    jmp .Lall_host
.else
    test r12, r12
    jnz .Lall_invalid
    cmp qword ptr [rip + m_cli_target], -1
    jne .Lall_invalid
    cmp qword ptr [rip + m_out_file], 0
    jne .Lall_invalid
    cmp qword ptr [rip + m_link_count], 0
    jne .Lall_invalid
    cmp qword ptr [rip + m_build_lib], 0
    jne .Lall_invalid
    lea rdi, [rip + g_proj_name]
    call cstr_len
    test rax, rax
    jz .Lall_invalid
    cmp rax, 230
    ja .Lall_invalid
    mov r15, rax
    lea r14, [rip + project_targets]
.Lall_next:
    mov rax, qword ptr [rip + g_proj_desktops]
    test rax, rax; jnz 2f
    # Existing projects without a list build the original six platforms.
    lea rcx, [rip + .Loptional_targets]
    cmp r14, rcx
    je .Lall_done
    jmp 1f
2:
    mov rcx, qword ptr [r14]
    bt rax, rcx
    jnc .Lall_skip
1:  mov eax, SYS_FORK
    syscall
    test rax, rax
    js .Lall_process_error
    jz .Lall_child
    mov rdi, rax
    sub rsp, 16
.Lall_wait:
    mov rsi, rsp
    xor edx, edx
    xor r10d, r10d
    mov eax, SYS_WAIT4
    syscall
    cmp rax, -4                         # EINTR
    je .Lall_wait
    mov edx, dword ptr [rsp]
    add rsp, 16
    test rax, rax
    js .Lall_process_error
    test edx, edx
    jnz .Lexit_fail
.Lall_skip:
    add r14, 16
    cmp qword ptr [r14 + 8], 0
    jne .Lall_next
.Lall_done:
    xor edi, edi
    call sys_exit
.Lall_child:
    mov rax, qword ptr [r14]
    mov qword ptr [rip + m_cli_target], rax
    mov qword ptr [rip + g_target], rax
    lea rdi, [rip + g_proj_name]
    add rdi, r15
    mov rsi, qword ptr [r14 + 8]
    lea rdx, [rip + .Lall_empty]
    call cstr_concat
    jmp .Lbuild_one
.endif
.Lall_process_error:
    lea rsi, [rip + .Lerr_all_process]
    jmp .Lall_error
.Lall_host:
    lea rsi, [rip + .Lerr_all_host]
    jmp .Lall_error
.Lall_invalid:
    lea rsi, [rip + .Lerr_all]
.Lall_error:
    mov edi, STDERR_FD
    call write_cstr
    jmp .Lexit_fail

# --- `luma run [flags] [file.lm]` ---
.Lcmd_run:
    mov qword ptr [rip + m_is_run], 1
    mov edi, 2
    call parse_common_flags
    call do_run_mode
    mov edi, eax
    call sys_exit

# --- `luma check [flags] [file.lm]` ---
.Lcmd_check:
    mov qword ptr [rip + m_is_check], 1
    mov edi, 2
    call parse_common_flags
    call resolve_input_only
    test eax, eax
    jnz .Lexit_fail
    call run_frontend_and_sema
    test eax, eax
    jnz .Lexit_fail
    # Validate the portable subset for check without writing any output.
    cmp qword ptr [rip + g_target], TARGET_ESP32S3_C
    je .Lcheck_component
    cmp qword ptr [rip + g_target], TARGET_KERNEL_C
    jne 1f
.Lcheck_component:
    call kernel_c_emit
    test rax, rax
    jnz .Lexit_fail
1:  mov edi, STDOUT_FD
    lea rsi, [rip + .Lchk_ok]
    call write_cstr
    xor edi, edi
    call sys_exit

# --- `luma test [flags] [file.lm | dir]` ---
.Lcmd_test:
    mov edi, 2
    call parse_common_flags
    cmp qword ptr [rip + m_build_lib], 0
    jne .Llib_not_runnable
    mov qword ptr [rip + m_test_pass_tot], 0
    mov qword ptr [rip + m_test_fail_tot], 0
    mov rax, qword ptr [rip + g_single_core]
    mov qword ptr [rip + m_test_base_sc], rax
    cmp qword ptr [rip + m_in_file], 0
    jne .Lct_explicit_arg

    # Project mode: load luma.toml, discover all .lm files in tests/, else fallback to [lib] entry / src/main.lm (#294, #304)
    call project_load_manifest
    cmp rax, -2
    je .Lexit_fail
    test eax, eax
    js .Lct_no_proj
    call merge_proj_link_args
    mov rax, qword ptr [rip + m_cli_target]
    cmp rax, -1
    je 1f
    mov qword ptr [rip + g_target], rax
    jmp 2f
1:  call test_fallback_host_target
2:  mov rax, qword ptr [rip + g_target]
    mov qword ptr [rip + m_test_base_tgt], rax

    lea rbx, [rip + .Ldef_tests_dir]
    cmp byte ptr [rip + g_proj_root_prefix], 0
    je .Lct_have_tests_dir
    lea rdi, [rip + m_proj_path_buf]
    lea rsi, [rip + g_proj_root_prefix]
    lea rdx, [rip + .Ldef_tests_dir]
    call cstr_concat
    lea rbx, [rip + m_proj_path_buf]
.Lct_have_tests_dir:
    mov rdi, rbx
    call is_dir_path
    test eax, eax
    jz .Lct_fallback_entry
    mov rdi, rbx
    call list_dir_lm_files
    test rax, rax
    jg .Lct_run_list
.Lct_fallback_entry:
    call project_default_entry
    mov qword ptr [rip + m_in_file], rax
    call run_one_test_file
    test eax, eax
    jnz .Lexit_fail
    jmp .Lct_summary

.Lct_explicit_arg:
    # Load luma.toml only if CWD is an actual ancestor of the explicit path (#303, #550)
    mov rdi, qword ptr [rip + m_in_file]
    call input_in_cwd_tree
    test eax, eax
    jz 1f
    call project_load_manifest
    cmp rax, -2
    je .Lexit_fail
    test eax, eax
    js 1f
    call merge_proj_link_args
1:  mov rax, qword ptr [rip + m_cli_target]
    cmp rax, -1
    je 2f
    mov qword ptr [rip + g_target], rax
    jmp 3f
2:  call test_fallback_host_target
3:  mov rax, qword ptr [rip + g_target]
    mov qword ptr [rip + m_test_base_tgt], rax

    # Accept a directory argument like `luma test tests` (#294)
    mov rdi, qword ptr [rip + m_in_file]
    call is_dir_path
    test eax, eax
    jz .Lct_run_single
    mov rdi, qword ptr [rip + m_in_file]
    call list_dir_lm_files
    test rax, rax
    jg .Lct_run_list
    jmp .Lct_summary

.Lct_run_single:
    call run_one_test_file
    test eax, eax
    jnz .Lexit_fail
    jmp .Lct_summary

.Lct_run_list:
    # Iterate newline-separated paths in m_test_list_buf[0..rax)
    lea r15, [rip + m_test_list_buf]
    lea rbx, [r15 + rax]
.Lct_list_loop:
    cmp r15, rbx
    jae .Lct_summary
    cmp byte ptr [r15], 0
    je .Lct_summary
    mov rdi, r15
1:  cmp r15, rbx
    jae 2f
    cmp byte ptr [r15], 10
    je 2f
    inc r15
    jmp 1b
2:  mov byte ptr [r15], 0
    inc r15
    cmp byte ptr [rdi], 0
    je .Lct_list_loop
    mov qword ptr [rip + m_in_file], rdi
    mov rax, qword ptr [rip + m_test_base_tgt]
    mov qword ptr [rip + g_target], rax
    mov rax, qword ptr [rip + m_test_base_sc]
    mov qword ptr [rip + g_single_core], rax
    push rbx
    push r15
    call run_one_test_file
    pop r15
    pop rbx
    test eax, eax
    jnz .Lexit_fail
    jmp .Lct_list_loop
.Lct_no_proj:
    mov edi, TEXT_ERR_NO_INPUT
    call text_err
    jmp .Lexit_fail

# run_one_test_file() -> eax (0 ok, 1 fatal compile/target error); updates m_test_pass_tot / m_test_fail_tot
run_one_test_file:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rip + g_native_link], 0
    call prepare_codegen
    test eax, eax
    jnz .Lrotf_err

    # Check if any function in g_fns is extern "C" or if g_libc_ssl != 0 (#201)
    mov qword ptr [rip + m_test_has_ext], 0
    cmp qword ptr [rip + g_libc_ssl], 0
    jne .Lrotf_ext_found
    xor ecx, ecx
.Lrotf_ext_scan:
    cmp rcx, qword ptr [rip + g_fn_count]
    jae .Lrotf_ext_done
    mov rax, rcx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Lrotf_ext_next
    # Skip named Windows DLL externs (NODE_OFF_D != 0); those do not use cc (#201)
    mov edx, dword ptr [rax + FN_OFF_NODE]
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    cmp qword ptr [rdx + NODE_OFF_D], 0
    je .Lrotf_ext_found
.Lrotf_ext_next:
    inc rcx
    jmp .Lrotf_ext_scan
.Lrotf_ext_found:
    mov qword ptr [rip + m_test_has_ext], 1
    # Restore g_target from TARGET_OBJ only if g_libc_ssl flipped it inside run_frontend_and_sema
    cmp qword ptr [rip + g_native_link], 0
    je .Lrotf_ext_done
    cmp qword ptr [rip + g_target], TARGET_OBJ
    jne .Lrotf_ext_done
    mov qword ptr [rip + g_target], TARGET_X86_64
.Lrotf_ext_done:
    call require_runnable_target

    # Pass 1: count module-0 functions marked @test or named test_* (0 params)
    mov qword ptr [rip + m_test_count], 0
    xor r12d, r12d
.Lct_scan:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lct_scan_done
    mov rdi, r12
    shl rdi, FN_SHIFT
    add rdi, qword ptr [rip + g_fns]
    call main_is_test_fn
    test eax, eax
    jz .Lct_scan_next
    inc qword ptr [rip + m_test_count]
.Lct_scan_next:
    inc r12
    jmp .Lct_scan

.Lct_scan_done:
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_run1]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + m_test_count]; call write_u64
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_run2a]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + m_in_file]; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_run2b]; call write_cstr

    cmp qword ptr [rip + m_test_count], 0
    je .Lrotf_ok

    # If file uses extern "C" / native SSL, require Linux x86_64 for linked tests (#201)
    cmp qword ptr [rip + m_test_has_ext], 0
    je .Lrotf_exec_init
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je .Lrotf_exec_init
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_test_native]
    call write_cstr
    jmp .Lrotf_err

.Lrotf_exec_init:
    # Pass 2: walk g_fns directly so >256 tests all run
    xor r12d, r12d                          # fn_idx
    xor r13d, r13d                          # pass count
    xor r14d, r14d                          # fail count
.Lct_exec_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lrotf_finish
    mov rdi, r12
    shl rdi, FN_SHIFT
    add rdi, qword ptr [rip + g_fns]
    push rdi
    call main_is_test_fn
    pop rbx
    test eax, eax
    jz .Lct_exec_next
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_item]; call write_cstr
    mov edi, STDOUT_FD
    mov rsi, qword ptr [rbx + FN_OFF_NAME_PTR]
    mov edx, dword ptr [rbx + FN_OFF_NAME_LEN]
    call sys_write
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_dots]; call write_cstr

    cmp qword ptr [rip + m_test_has_ext], 0
    jne .Lct_exec_native

    mov qword ptr [rip + g_test_fn_idx], r12
    call backend_emit_for_target
    mov qword ptr [rip + g_test_fn_idx], -1
    test rax, rax
    jnz .Lct_one_fail
    mov rdi, qword ptr [rip + g_out_buf]
    mov rsi, qword ptr [rip + g_out_len]
    call run_elf_in_memory
    cmp rax, -1
    je .Lct_start_err
    test eax, eax
    jnz .Lct_one_fail_code
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_ok]; call write_cstr
    inc r13
    jmp .Lct_exec_next

.Lct_exec_native:
.if .Lcan_package
    # Linked test runner for extern "C" / native libraries on Linux x86_64 (#201):
    # Temporarily rename existing main -> __luma_orig_main and this test fn -> main,
    # emit ELF64 .o with g_native_link=1, link via cc, run and unlink.
    xor r15d, r15d                          # saved existing main fn_ptr (0 if none)
    xor ecx, ecx
.Lctn_find_main:
    cmp rcx, qword ptr [rip + g_fn_count]
    jae .Lctn_swap
    mov rdi, rcx
    shl rdi, FN_SHIFT
    add rdi, qword ptr [rip + g_fns]
    cmp rdi, rbx
    je .Lctn_fm_next
    cmp dword ptr [rdi + FN_OFF_NAME_LEN], 4
    jne .Lctn_fm_next
    mov rax, qword ptr [rdi + FN_OFF_NAME_PTR]
    cmp dword ptr [rax], 0x6E69616D         # "main"
    jne .Lctn_fm_next
    mov r15, rdi
    jmp .Lctn_swap
.Lctn_fm_next:
    inc rcx
    jmp .Lctn_find_main
.Lctn_swap:
    test r15, r15
    jz 1f
    push qword ptr [r15 + FN_OFF_NAME_PTR]
    mov eax, dword ptr [r15 + FN_OFF_NAME_LEN]
    push rax
    lea rax, [rip + .Ls_orig_main]
    mov qword ptr [r15 + FN_OFF_NAME_PTR], rax
    mov dword ptr [r15 + FN_OFF_NAME_LEN], 16
1:  push qword ptr [rbx + FN_OFF_NAME_PTR]
    mov eax, dword ptr [rbx + FN_OFF_NAME_LEN]
    push rax
    lea rax, [rip + .Ls_main_name]
    mov qword ptr [rbx + FN_OFF_NAME_PTR], rax
    mov dword ptr [rbx + FN_OFF_NAME_LEN], 4

    mov qword ptr [rip + g_native_link], 1
    mov qword ptr [rip + g_target], TARGET_OBJ
    call backend_emit_for_target
    mov rdx, rax                            # save emit status
    mov qword ptr [rip + g_target], TARGET_X86_64
    mov qword ptr [rip + g_native_link], 0

    pop rax
    mov dword ptr [rbx + FN_OFF_NAME_LEN], eax
    pop qword ptr [rbx + FN_OFF_NAME_PTR]
    test r15, r15
    jz 2f
    pop rax
    mov dword ptr [r15 + FN_OFF_NAME_LEN], eax
    pop qword ptr [r15 + FN_OFF_NAME_PTR]
2:  test rdx, rdx
    jnz .Lct_one_fail

    # Build private /tmp/luma_ld_<pid>_<seq>/run, link quietly, spawn, cleanup
    call build_tmp_exe_path
    test eax, eax
    jnz .Lct_one_fail
    lea rax, [rip + m_tmp_exe_path]
    mov qword ptr [rip + m_out_file], rax
    call link_with_cc_quiet
    test eax, eax
    jz 3f
    call cleanup_tmp_exe_dir
    jmp .Lct_one_fail
3:  lea rdi, [rip + m_tmp_argv]
    lea rax, [rip + m_tmp_exe_path]
    mov qword ptr [rdi], rax
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rip + g_run_argv], rdi
    lea rdi, [rip + m_tmp_exe_path]
    call sys_spawn_path
    sub rsp, 16
    mov qword ptr [rsp], rax
    call cleanup_tmp_exe_dir
    mov rax, qword ptr [rsp]
    add rsp, 16
    cmp eax, -1
    je .Lct_start_err
    test eax, eax
    jnz .Lct_one_fail_code
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_ok]; call write_cstr
    inc r13
    jmp .Lct_exec_next
.else
    jmp .Lct_one_fail
.endif
.Lct_start_err:
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_start_err]; call write_cstr
    jmp .Lrotf_err
.Lct_one_fail:
    mov eax, 1
.Lct_one_fail_code:
    cmp rax, -1
    je .Lct_start_err
    push rax
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_fail1]; call write_cstr
    pop rsi
    mov edi, STDOUT_FD; call write_u64
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_fail2]; call write_cstr
    inc r14
.Lct_exec_next:
    inc r12
    jmp .Lct_exec_loop

.Lrotf_finish:
    add qword ptr [rip + m_test_pass_tot], r13
    add qword ptr [rip + m_test_fail_tot], r14
.Lrotf_ok:
    xor eax, eax
    jmp .Lrotf_ret
.Lrotf_err:
    mov eax, 1
.Lrotf_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lct_summary:
    mov r13, qword ptr [rip + m_test_pass_tot]
    mov r14, qword ptr [rip + m_test_fail_tot]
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

# --- `luma lsp` ---
.Lcmd_lsp:
    call lsp_run
    mov edi, eax
    call sys_exit

# --- `luma fmt [--check | --stdout] [file.lm ...]` / `luma fmt --stdin` ---
.equ FMT_CHECK,  1
.equ FMT_STDOUT, 2
.equ FMT_STDIN,  3
.Lcmd_fmt:
    # Accept --help / -h at any position without modifying files (#866).
    mov r12d, 2
.Lcf_help_scan:
    cmp r12, qword ptr [rip + m_argc]
    jae .Lcf_help_done
    mov rbx, qword ptr [r13 + r12 * 8]
    inc r12
    mov rdi, rbx; lea rsi, [rip + .Lf_help]; call cstr_eq; test eax, eax; jnz .Lcf_help
    mov rdi, rbx; lea rsi, [rip + .Lf_h];    call cstr_eq; test eax, eax; jnz .Lcf_help
    jmp .Lcf_help_scan
.Lcf_help_done:
    # A mode flag can follow a filename. Validate all arguments before writing.
    xor r14d, r14d                          # default: format in place
    xor r15d, r15d                          # saw a file argument
    mov r12d, 2
.Lcf_arg_loop:
    cmp r12, qword ptr [rip + m_argc]
    jae .Lcf_after_args
    mov rbx, qword ptr [r13 + r12 * 8]
    inc r12
    cmp byte ptr [rbx], '-'
    je .Lcf_flag
    mov r15d, 1
    jmp .Lcf_arg_loop
.Lcf_flag:
    mov rdi, rbx; lea rsi, [rip + .Lf_help];   call cstr_eq; test eax, eax; jnz .Lcf_help
    mov rdi, rbx; lea rsi, [rip + .Lf_h];      call cstr_eq; test eax, eax; jnz .Lcf_help
    mov rdi, rbx; lea rsi, [rip + .Lf_check];  call cstr_eq; test eax, eax; jnz .Lcf_set_chk
    mov rdi, rbx; lea rsi, [rip + .Lf_stdout]; call cstr_eq; test eax, eax; jnz .Lcf_set_out
    mov rdi, rbx; lea rsi, [rip + .Lf_stdin];  call cstr_eq; test eax, eax; jnz .Lcf_set_in
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_flag1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx; call write_cstr
    lea rsi, [rip + .Lfmt_bad_flag]
    jmp .Lcf_usage_err
.Lcf_help:
    mov edi, TEXT_HELP_FMT
    jmp .Lprint_cmd_help_exit0
.Lcf_set_chk:
    mov eax, FMT_CHECK
    jmp .Lcf_set_mode
.Lcf_set_out:
    mov eax, FMT_STDOUT
    jmp .Lcf_set_mode
.Lcf_set_in:
    mov eax, FMT_STDIN
.Lcf_set_mode:
    test r14d, r14d
    jz 1f
    cmp r14d, eax
    je .Lcf_arg_loop
    lea rsi, [rip + .Lfmt_bad_mode]
.Lcf_usage_err:
    mov edi, STDERR_FD
    call write_cstr
    mov edi, 2
    call sys_exit
1:  mov r14d, eax
    jmp .Lcf_arg_loop

.Lcf_after_args:
    cmp r14d, FMT_STDIN
    je .Lcf_stdin
    test r15d, r15d
    jnz .Lcf_files
    # With no explicit files, r12 is already at argc: process the default once.
    call project_load_manifest
    cmp rax, -2
    je .Lexit_fail
    test eax, eax
    js .Lct_no_proj
    call project_default_entry
    mov rbx, rax
    jmp .Lcf_file
.Lcf_files:
    xor r15d, r15d                          # accumulated failures
    mov r12d, 2
.Lcf_next_file:
    cmp r12, qword ptr [rip + m_argc]
    jae .Lcf_done
    mov rbx, qword ptr [r13 + r12 * 8]
    inc r12
    cmp byte ptr [rbx], '-'
    je .Lcf_next_file
.Lcf_file:
    mov rdi, rbx
    mov rsi, qword ptr [rip + g_src_buf]
    mov edx, SRC_BUF_CAP
    call read_entire_file
    test rax, rax
    js .Lcf_open_err
.Lcf_format:
    mov rdi, qword ptr [rip + g_src_buf]
    mov rsi, rax
    push rax
    mov rdx, qword ptr [rip + g_out_buf]
    mov ecx, OUT_BUF_CAP - 1
    call luma_format_source
    pop r8                                  # orig_len
    test rax, rax
    js .Lcf_overflow
    mov r9, rax                             # new_len
    cmp r14d, FMT_STDOUT
    jb .Lcf_chk_diff
    # Both --stdout and --stdin may need several writes to drain a pipe.
    mov rbx, qword ptr [rip + g_out_buf]
    mov rdx, r9
.Lcf_stdout:
    test rdx, rdx
    jz .Lcf_next_file
    mov edi, STDOUT_FD
    mov rsi, rbx
    push rdx
    call sys_write
    pop rdx
    cmp rax, -4                             # EINTR
    je .Lcf_stdout
    test rax, rax
    jle .Lcf_stdout_err
    add rbx, rax
    sub rdx, rax
    jmp .Lcf_stdout
.Lcf_chk_diff:
    mov rdi, qword ptr [rip + g_src_buf]
    mov rsi, r8
    mov rdx, qword ptr [rip + g_out_buf]
    mov rcx, r9
    push r9
    call slice_eq
    pop r9
    test eax, eax
    jnz .Lcf_next_file
    cmp r14d, FMT_CHECK
    jne .Lcf_write_back
    inc r15
    mov edi, STDERR_FD; lea rsi, [rip + .Lfmt_need]; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Ls_nl]; call write_cstr
    jmp .Lcf_next_file
.Lcf_write_back:
    cmp r9, SRC_BUF_CAP
    jae .Lcf_source_large
    mov rdi, rbx
    mov rsi, qword ptr [rip + g_out_buf]
    mov rdx, r9
    mov ecx, 0644
    call write_entire_file
    test rax, rax
    jns .Lcf_next_file
    lea rsi, [rip + .Lfmt_write_err]
    jmp .Lcf_file_err
.Lcf_source_large:
    lea rsi, [rip + .Lfmt_source_large]
    jmp .Lcf_file_err
.Lcf_overflow:
    lea rsi, [rip + .Lfmt_output_large]
    jmp .Lcf_file_err
.Lcf_open_err:
    # Distinguish files >= 256 MiB from unreadable/missing files (#866).
    cmp rax, -2
    je .Lcf_file_too_large
    sub rsp, 16
    mov rdi, rbx
    mov rsi, rsp
    call sys_stat_dev_ino
    add rsp, 16
    test rax, rax
    js .Lcf_read_failed
    cmp rax, SRC_BUF_CAP
    jae .Lcf_file_too_large
.Lcf_read_failed:
    lea rsi, [rip + .Lfmt_read_err]
    jmp .Lcf_file_err
.Lcf_file_too_large:
    lea rsi, [rip + .Lfmt_file_large]
.Lcf_file_err:
    inc r15
    mov edi, STDERR_FD; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Ls_nl]; call write_cstr
    jmp .Lcf_next_file
.Lcf_done:
    xor edi, edi
    test r15, r15
    setnz dil
    call sys_exit

.Lcf_stdin:
    lea rsi, [rip + .Lfmt_stdin_files]
    test r15d, r15d
    jnz .Lcf_usage_err
    # The last byte distinguishes an exact fit followed by EOF from overflow.
    lea rbx, [rip + .Lf_stdin]
    xor r12d, r12d
.Lcf_sin_loop:
    mov edx, SRC_BUF_CAP
    sub rdx, r12
    jz .Lcf_stdin_large
    xor edi, edi                            # STDIN_FD
    mov rsi, qword ptr [rip + g_src_buf]
    add rsi, r12
    call sys_read
    cmp rax, -4                             # EINTR
    je .Lcf_sin_loop
    test rax, rax
    js .Lcf_stdin_err
    jz .Lcf_sin_done
    add r12, rax
    jmp .Lcf_sin_loop
.Lcf_sin_done:
    mov rax, r12
    mov r12, qword ptr [rip + m_argc]
    jmp .Lcf_format
.Lcf_stdin_large:
    lea rsi, [rip + .Lfmt_input_large]
    jmp .Lcf_stream_err
.Lcf_stdin_err:
    lea rsi, [rip + .Lfmt_stdin_err]
    jmp .Lcf_stream_err
.Lcf_stdout_err:
    lea rsi, [rip + .Lfmt_stdout_err]
.Lcf_stream_err:
    mov edi, STDERR_FD
    call write_cstr
    jmp .Lexit_fail

.Lerr_write_out:
    # Name the output file and diagnose why write_entire_file failed (#301)
    mov r12, rax                            # return code (-errno on Linux, -1 on macOS/FreeBSD/Windows)
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_wout1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, qword ptr [rip + m_out_file]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_wout2]; call write_cstr
    # Check Linux -errno first
    cmp r12, -2;  je .Lewo_enoent
    cmp r12, -13; je .Lewo_eacces
    cmp r12, -20; je .Lewo_enotdir
    cmp r12, -21; je .Lewo_eisdir
    cmp r12, -26; je .Lewo_etxtbsy
    cmp r12, -28; je .Lewo_enospc
    cmp r12, -30; je .Lewo_erofs
    # Portable fallback diagnosis when write_entire_file returns -1
    mov rdi, qword ptr [rip + m_out_file]
    call is_dir_path
    test eax, eax
    jnz .Lewo_eisdir
    # Extract parent directory (before last '/') and test if it exists
    mov rsi, qword ptr [rip + m_out_file]
    mov rdi, rsi
    call cstr_len
    mov rcx, rax
.Lewo_find_slash:
    test rcx, rcx
    jz .Lewo_eacces
    dec rcx
    cmp byte ptr [rsi + rcx], '/'
    jne .Lewo_find_slash
    test rcx, rcx
    jz .Lewo_eacces
    cmp rcx, 511
    jae .Lewo_eacces
    lea rdi, [rip + m_err_parent]
    push rcx
    mov rdx, rcx
    call mem_copy
    pop rcx
    lea rdi, [rip + m_err_parent]
    mov byte ptr [rdi + rcx], 0
    sub rsp, 16
    mov rsi, rsp
    call sys_stat_dev_ino
    add rsp, 16
    test rax, rax
    js .Lewo_enoent
    lea rdi, [rip + m_err_parent]
    call is_dir_path
    test eax, eax
    jz .Lewo_enotdir
    jmp .Lewo_eacces
.Lewo_enoent:
    lea rsi, [rip + .Lewo_r_enoent]; jmp .Lewo_print_reason
.Lewo_eacces:
    lea rsi, [rip + .Lewo_r_eacces]; jmp .Lewo_print_reason
.Lewo_enotdir:
    lea rsi, [rip + .Lewo_r_enotdir]; jmp .Lewo_print_reason
.Lewo_eisdir:
    lea rsi, [rip + .Lewo_r_eisdir]; jmp .Lewo_print_reason
.Lewo_etxtbsy:
    lea rsi, [rip + .Lewo_r_etxtbsy]; jmp .Lewo_print_reason
.Lewo_enospc:
    lea rsi, [rip + .Lewo_r_enospc]; jmp .Lewo_print_reason
.Lewo_erofs:
    lea rsi, [rip + .Lewo_r_erofs]
.Lewo_print_reason:
    mov edi, STDERR_FD; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_wout3]; call write_cstr
.Lexit_fail:
    mov edi, 1
    call sys_exit

.global fatal_arena_oom
fatal_arena_oom:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_oom]
    call write_cstr
    mov edi, 1
    call sys_exit

# Shared Driver Subroutines

# main_is_test_fn(rdi=fn_ptr) -> eax = 1 if module-0 0-param non-extern @test or test_*
main_is_test_fn:
    xor eax, eax
    cmp word ptr [rdi + FN_OFF_MOD], 0
    jne 9f
    cmp dword ptr [rdi + FN_OFF_NPARAMS], 0
    jne 9f
    test dword ptr [rdi + FN_OFF_FLAGS], FLAG_EXTERN
    jnz 9f
    test dword ptr [rdi + FN_OFF_FLAGS], FLAG_TEST
    jnz 8f
    cmp dword ptr [rdi + FN_OFF_NAME_LEN], 5
    jb 9f
    mov rcx, qword ptr [rdi + FN_OFF_NAME_PTR]
    cmp dword ptr [rcx], 0x74736574         # "test"
    jne 9f
    cmp byte ptr [rcx + 4], 95              # '_'
    jne 9f
8:  mov eax, 1
9:  ret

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
    mov qword ptr [rip + g_no_bounds_checks], 0
    mov qword ptr [rip + g_no_kernels], 0
    mov qword ptr [rip + g_tcp_spin], 0
    mov qword ptr [rip + m_link_count], 0
    mov qword ptr [rip + m_build_lib], 0
    mov qword ptr [rip + m_build_obj], 0

.Lpcf_loop:
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_done
    mov rbx, qword ptr [r13 + r12 * 8]

    cmp qword ptr [rip + m_is_run], 0; je 1f
    cmp byte ptr [rbx], 45; jne 1f
    cmp byte ptr [rbx + 1], 45; jne 1f
    cmp byte ptr [rbx + 2], 0; jne 1f
    inc r12                                # explicit end of compiler options
    jmp .Lpcf_done
1:  mov rdi, rbx; lea rsi, [rip + .Lf_release]; call cstr_eq; test eax, eax; jnz .Lpcf_rel
    mov rdi, rbx; lea rsi, [rip + .Lf_sc];      call cstr_eq; test eax, eax; jnz .Lpcf_sc
    mov rdi, rbx; lea rsi, [rip + .Lf_mc];      call cstr_eq; test eax, eax; jnz .Lpcf_mc
    mov rdi, rbx; lea rsi, [rip + .Lf_cores];   call cstr_eq; test eax, eax; jnz .Lpcf_j
    mov rdi, rbx; lea rsi, [rip + .Lf_tcp_spin]; call cstr_eq; test eax, eax; jnz .Lpcf_tcp_spin
    mov rdi, rbx; lea rsi, [rip + .Lf_no_ovf];  call cstr_eq; test eax, eax; jnz .Lpcf_no_ovf
    mov rdi, rbx; lea rsi, [rip + .Lf_no_bnd];  call cstr_eq; test eax, eax; jnz .Lpcf_no_bnd
    mov rdi, rbx; lea rsi, [rip + .Lf_no_kernels]; call cstr_eq; test eax, eax; jnz .Lpcf_no_kernels
    mov rdi, rbx; lea rsi, [rip + .Lf_fast];    call cstr_eq; test eax, eax; jnz .Lpcf_fast
    cmp qword ptr [rip + m_is_build], 0
    je 2f
    mov rdi, rbx; lea rsi, [rip + .Lf_obj];     call cstr_eq; test eax, eax; jnz .Lpcf_obj
    mov rdi, rbx; lea rsi, [rip + .Lf_c];       call cstr_eq; test eax, eax; jnz .Lpcf_obj
    mov rdi, rbx; lea rsi, [rip + .Lf_out];     call cstr_eq; test eax, eax; jnz .Lpcf_out
    mov rdi, rbx; lea rsi, [rip + .Lf_libc];    call cstr_eq; test eax, eax; jnz .Lpcf_libc
    mov rdi, rbx; lea rsi, [rip + .Lf_static];  call cstr_eq; test eax, eax; jnz .Lpcf_static
    mov rdi, rbx; lea rsi, [rip + .Lf_root]
    mov ecx, 10
    repe cmpsb
    je .Lpcf_root
    mov rdi, rbx; lea rsi, [rip + .Lf_all_targets]; call cstr_eq; test eax, eax; jnz .Lpcf_all
2:  mov rdi, rbx; lea rsi, [rip + .Lf_target];  call cstr_eq; test eax, eax; jnz .Lpcf_target
    mov rdi, rbx; lea rsi, [rip + .Lf_j];       call cstr_eq; test eax, eax; jnz .Lpcf_j
    # `luma check` does not produce an output or invoke the native linker (#573).
    cmp qword ptr [rip + m_is_check], 0
    jne 3f
    mov rdi, rbx; lea rsi, [rip + .Lf_lib];     call cstr_eq; test eax, eax; jnz .Lpcf_lib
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
    je .Lpcf_link_options
    jmp 2f
3:  cmp byte ptr [rbx], '-'
    jne 1f
2:  cmp byte ptr [rbx + 1], 0
    je 1f
    cmp qword ptr [rip + m_in_file], 0; je .Lpcf_bad_flag
    cmp qword ptr [rip + m_is_run], 0; je .Lpcf_bad_flag
    jmp .Lpcf_done
1:  cmp qword ptr [rip + m_in_file], 0
    je 2f
    cmp qword ptr [rip + m_is_run], 0; je .Lpcf_two_files
    jmp .Lpcf_done
2:
    mov qword ptr [rip + m_in_file], rbx
    jmp .Lpcf_next

# A second output option would let the linker replace a different file from
# the one checked by check_build_output. Inspect each comma-separated option (#574).
.Lpcf_link_options:
    lea rdi, [rbx + 4]
.Lpcf_link_item:
    cmp byte ptr [rdi], '@'; je .Lpcf_link_redirect
    cmp byte ptr [rdi], '-'; jne .Lpcf_link_scan
    cmp byte ptr [rdi + 1], 'o'; je .Lpcf_link_redirect
    # Normalize optional second '-' into rsi to inspect --ou*, -Map/--Map, -depend*/--depend*
    lea rsi, [rdi + 1]
    cmp byte ptr [rsi], '-'
    jne 1f
    inc rsi
    # Reject --ou* (covers --ou, --out, --outp, --outpu, --output, --out-implib; keeps --oformat)
    cmp byte ptr [rsi], 'o'
    jne 1f
    cmp byte ptr [rsi + 1], 'u'
    je .Lpcf_link_redirect
1:  # Reject -Map / --Map (and short form -Ma / --Ma)
    cmp byte ptr [rsi], 'M'
    jne 2f
    cmp byte ptr [rsi + 1], 'a'
    je .Lpcf_link_redirect
2:  # Reject -dependency-file / --dependency-file (and unique prefix depend)
    lea rdx, [rip + .Lld_depend]
    xor ecx, ecx
3:  mov al, byte ptr [rdx + rcx]
    test al, al
    jz .Lpcf_link_redirect
    cmp al, byte ptr [rsi + rcx]
    jne .Lpcf_link_scan
    inc rcx
    jmp 3b
.Lpcf_link_scan:
    mov al, byte ptr [rdi]
    test al, al; jz .Lpcf_link_push
    inc rdi
    cmp al, ','; je .Lpcf_link_item
    jmp .Lpcf_link_scan

.Lpcf_link_flag:
    cmp byte ptr [rbx + 2], 0
    jne .Lpcf_link_push
    # Two-token form: -l <name> or -L <dir>
    mov rax, qword ptr [rip + m_link_count]
    cmp rax, LINK_ARG_CAP - 2; ja .Lpcf_too_many_links
    lea rcx, [rip + m_link_args]
    mov qword ptr [rcx + rax * 8], rbx
    inc rax
    mov qword ptr [rip + m_link_count], rax
.Lpcf_link_file:
    inc r12
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_no_value
    mov rbx, qword ptr [r13 + r12 * 8]
    cmp byte ptr [rbx], '-'; je .Lpcf_link_redirect
    cmp byte ptr [rbx], '@'; je .Lpcf_link_redirect
.Lpcf_link_push:
    mov rax, qword ptr [rip + m_link_count]
    cmp rax, LINK_ARG_CAP; jae .Lpcf_too_many_links
    lea rcx, [rip + m_link_args]
    mov qword ptr [rcx + rax * 8], rbx
    inc rax
    mov qword ptr [rip + m_link_count], rax
    jmp .Lpcf_next

.Lpcf_rel:
    mov qword ptr [rip + g_release], 1
    jmp .Lpcf_next
.Lpcf_sc:
    mov qword ptr [rip + g_single_core], 1
    jmp .Lpcf_next
.Lpcf_mc:
    mov qword ptr [rip + g_single_core], 0
    jmp .Lpcf_next
.Lpcf_no_ovf:
    mov qword ptr [rip + g_no_ovf_checks], 1
    jmp .Lpcf_next
.Lpcf_no_bnd:
    mov qword ptr [rip + g_no_bounds_checks], 1
    jmp .Lpcf_next
.Lpcf_no_kernels:
    mov qword ptr [rip + g_no_kernels], 1
    jmp .Lpcf_next
.Lpcf_fast:
    mov qword ptr [rip + g_release], 1
    mov qword ptr [rip + g_no_ovf_checks], 1
    mov qword ptr [rip + g_no_bounds_checks], 1
    jmp .Lpcf_next
.Lpcf_tcp_spin:
    inc r12
    cmp r12, qword ptr [rip + m_argc]; jae .Lpcf_no_value
    mov rdi, qword ptr [r13 + r12 * 8]
    lea rsi, [rip + .Lf_tcp_auto]
    call cstr_eq
    test eax, eax; jz 2f
    mov qword ptr [rip + g_tcp_spin], -1
    jmp .Lpcf_next
2:
    mov rdi, qword ptr [r13 + r12 * 8]
    xor eax, eax
1:  movzx edx, byte ptr [rdi]
    sub edx, '0'
    cmp edx, 9; ja .Lpcf_bad_spin
    imul eax, eax, 10
    add eax, edx
    cmp eax, 128; ja .Lpcf_bad_spin
    inc rdi
    cmp byte ptr [rdi], 0; jne 1b
    mov qword ptr [rip + g_tcp_spin], rax
    jmp .Lpcf_next
.Lpcf_bad_spin:
    lea rsi, [rip + .Lerr_tcp_spin]
    jmp .Lusage_error
.Lpcf_obj:
    mov qword ptr [rip + m_build_obj], 1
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
    cmp byte ptr [rdi], 0; je .Lpcf_bad_cores
    xor eax, eax
1:  movzx edx, byte ptr [rdi]
    sub edx, '0'
    cmp edx, 9; ja .Lpcf_bad_cores
    imul eax, eax, 10
    add eax, edx
    cmp eax, 256; ja .Lpcf_bad_cores
    inc rdi
    cmp byte ptr [rdi], 0; jne 1b
    test eax, eax; jz .Lpcf_bad_cores
    cmp eax, 1; jne .Lpcf_cores_gt1         # #102: reject --cores / -j N > 1
    mov qword ptr [rip + g_cpu_count], 1
    mov qword ptr [rip + g_single_core], 1
    jmp .Lpcf_next
.Lpcf_cores_gt1:
    lea rsi, [rip + .Lerr_cores_gt1]
    jmp .Lusage_error
.Lpcf_bad_cores:
    lea rsi, [rip + .Lerr_cores]
    jmp .Lusage_error
# Static mode by itself leaves the standalone backend unchanged.
.Lpcf_static:
    mov qword ptr [rip + m_static], 1
    jmp .Lpcf_next
.Lpcf_root:
    cmp byte ptr [rbx + 10], 0
    je .Lpcf_bad_flag
    jmp .Lpcf_link_push
.Lpcf_libc:
    cmp qword ptr [rip + m_libc], 0
    jne .Llibc_usage
    inc r12
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_no_value
    mov rdi, qword ptr [r13 + r12 * 8]
    lea rsi, [rip + .Lglibc]
    call cstr_eq
    test eax, eax
    jz 1f
    mov qword ptr [rip + m_libc], 1
    lea rbx, [rip + .Lcc_glibc]
    jmp .Lpcf_link_push
1:  mov rdi, qword ptr [r13 + r12 * 8]
    lea rsi, [rip + .Lmusl]
    call cstr_eq
    test eax, eax
    jz .Llibc_usage
    mov qword ptr [rip + m_libc], 2
    lea rbx, [rip + .Lcc_libc]
    jmp .Lpcf_link_push
.Llibc_usage:
    lea rsi, [rip + .Lerr_libc]
    jmp .Lusage_error
.Lpcf_all:
    mov qword ptr [rip + m_all_targets], 1
    jmp .Lpcf_next
.Lpcf_target:
    inc r12
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_no_value
    mov rdi, qword ptr [r13 + r12 * 8]
    call target_parse_cstr
    test rax, rax
    js .Lpcf_bad_target
    cmp rax, TARGET_OBJ; je .Lpcf_obj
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
    # The slot before the program arguments is no longer needed by the CLI.
    # Keep the original NULL terminator, including when no arguments follow.
    cmp qword ptr [rip + m_is_run], 0; je 3f
    lea rax, [r13 + r12 * 8 - 8]
    mov qword ptr [rip + g_run_argv], rax
3:
    cmp qword ptr [rip + m_build_obj], 0
    je 1f
    cmp qword ptr [rip + m_build_lib], 0
    jne .Lpcf_lib_obj
    mov rax, qword ptr [rip + m_cli_target]
    cmp rax, -1; je 2f
    cmp rax, TARGET_X86_64; jne .Lpcf_obj_target
2:  mov qword ptr [rip + m_cli_target], TARGET_OBJ
1:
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
.Lpcf_too_many_links:
    lea rsi, [rip + .Lerr_link_count]
    jmp .Lusage_error
.Lpcf_link_redirect:
    lea rsi, [rip + .Lerr_link_redirect]
    jmp .Lusage_error
.Lpcf_obj_target:
    lea rsi, [rip + .Lerr_obj_target]
    jmp .Lusage_error
.Lpcf_lib_obj:
    lea rsi, [rip + .Lerr_lib_obj]
    jmp .Lusage_error
.Llib_not_runnable:
    lea rsi, [rip + .Lerr_lib_run]
.Lusage_error:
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
    cmp rax, LINK_ARG_CAP
    jae .Lpcf_too_many_links
    mov rdx, qword ptr [r8 + rcx * 8]
    mov qword ptr [r9 + rax * 8], rdx
    inc rax
    mov qword ptr [rip + m_link_count], rax
    inc rcx
    jmp 1b
2:  ret

# project_default_entry() -> rax: g_proj_lib_entry if set in [lib], else "src/main.lm" (#304)
project_default_entry:
    lea rax, [rip + g_proj_lib_entry]
    cmp byte ptr [rax], 0
    jne 1f
    lea rax, [rip + .Ldef_main_lm]
1:  ret

# input_in_cwd_tree(rdi=input_path) -> eax (1 if CWD is an ancestor of input_path with no closer luma.toml, else 0) (#550)
input_in_cwd_tree:
    test rdi, rdi
    jz .Liict_zero
    cmp byte ptr [rdi], 0
    je .Liict_zero
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40                             # [rsp+0..15]: stat("."), [rsp+16..31]: scratch stat

    mov r12, rdi
    lea rdi, [rip + .Ldot_cwd]
    mov rsi, rsp
    call sys_stat_dev_ino
    test rax, rax
    js .Liict_no

    lea rbx, [rip + m_norm_path]
    xor r13d, r13d                          # output length
    xor r14d, r14d                          # component count
    xor r15d, r15d                          # root_len (0=rel, 1="/", 3="X:/")

    mov al, byte ptr [r12]
    cmp al, '/'
    je .Liict_abs_slash
    cmp al, 92
    je .Liict_abs_slash
    cmp byte ptr [r12 + 1], ':'
    jne .Liict_seg_loop
    mov dl, byte ptr [r12 + 2]
    cmp dl, '/'
    je .Liict_abs_drive
    cmp dl, 92
    jne .Liict_seg_loop
.Liict_abs_drive:
    mov byte ptr [rbx], al
    mov byte ptr [rbx + 1], ':'
    mov byte ptr [rbx + 2], '/'
    mov r13d, 3
    mov r15d, 3
    add r12, 3
    jmp .Liict_seg_loop
.Liict_abs_slash:
    mov byte ptr [rbx], '/'
    mov r13d, 1
    mov r15d, 1
    inc r12

.Liict_seg_loop:
    mov al, byte ptr [r12]
    test al, al
    jz .Liict_norm_done
    cmp al, '/'
    je 1f
    cmp al, 92
    jne 2f
1:  inc r12
    jmp .Liict_seg_loop
2:  mov rsi, r12
.Liict_scan:
    mov al, byte ptr [rsi]
    test al, al
    jz .Liict_have_seg
    cmp al, '/'
    je .Liict_have_seg
    cmp al, 92
    je .Liict_have_seg
    inc rsi
    jmp .Liict_scan
.Liict_have_seg:
    mov rdx, rsi
    sub rdx, r12
    cmp rdx, 1
    jne .Liict_chk_dd
    cmp byte ptr [r12], '.'
    je .Liict_next_seg
.Liict_chk_dd:
    xor ecx, ecx
    cmp rdx, 2
    jne .Liict_push_seg
    cmp byte ptr [r12], '.'
    jne .Liict_push_seg
    cmp byte ptr [r12 + 1], '.'
    jne .Liict_push_seg
    mov ecx, 1
    test r14, r14
    jz .Liict_dd_empty
    lea rax, [rip + m_norm_dd]
    cmp byte ptr [rax + r14 - 1], 0
    jne .Liict_push_seg
    dec r14
.Liict_pop:
    cmp r13, r15
    jbe .Liict_next_seg
    dec r13
    cmp byte ptr [rbx + r13], '/'
    jne .Liict_pop
    jmp .Liict_next_seg
.Liict_dd_empty:
    test r15, r15
    jnz .Liict_next_seg
.Liict_push_seg:
    cmp r14, 512
    jae .Liict_no
    lea rax, [r13 + rdx + 2]
    cmp rax, 4096
    jae .Liict_no
    cmp r13, r15
    jbe 3f
    mov byte ptr [rbx + r13], '/'
    inc r13
3:  push rcx
    push rsi
    lea rdi, [rbx + r13]
    mov rsi, r12
    mov rcx, rdx
    add r13, rdx
    rep movsb
    pop rsi
    pop rcx
    lea rax, [rip + m_norm_dd]
    mov byte ptr [rax + r14], cl
    inc r14
.Liict_next_seg:
    mov r12, rsi
    jmp .Liict_seg_loop

.Liict_norm_done:
    mov byte ptr [rbx + r13], 0
    test r13, r13
    jz .Liict_yes
    test r14, r14
    jz .Liict_walk_start
    lea rax, [rip + m_norm_dd]
    cmp byte ptr [rax + r14 - 1], 0
    jne .Liict_no

.Liict_walk_start:
    # For directory inputs (e.g. `luma test subproj` or `luma test "$PWD"`), probe the
    # directory itself for CWD identity and nested `luma.toml` before walking parents.
    mov rdi, rbx
    call is_dir_path
    test eax, eax
    jz .Liict_walk_parents
    mov rdi, rbx
    lea rsi, [rsp + 16]
    call sys_stat_dev_ino
    test rax, rax
    js .Liict_self_manifest
    mov rax, qword ptr [rsp + 16]
    cmp rax, qword ptr [rsp]
    jne .Liict_self_manifest
    mov rax, qword ptr [rsp + 24]
    cmp rax, qword ptr [rsp + 8]
    je .Liict_yes
.Liict_self_manifest:
    lea rdi, [rip + m_probe_path]
    mov rsi, rbx
    mov rcx, r13
    rep movsb
    cmp byte ptr [rbx + r13 - 1], '/'
    je 8f
    mov byte ptr [rdi], '/'
    inc rdi
8:  lea rsi, [rip + g_manifest_path]
    mov ecx, 10
    rep movsb
    lea rdi, [rip + m_probe_path]
    lea rsi, [rsp + 16]
    call sys_stat_dev_ino
    test rax, rax
    jns .Liict_no
.Liict_walk_parents:
    mov r12, r13
.Liict_parent:
    test r12, r12
    jz .Liict_yes
    cmp byte ptr [rbx + r12 - 1], '/'
    je .Liict_chk_dir
    dec r12
    jmp .Liict_parent

.Liict_chk_dir:
    mov rcx, r12
    cmp rcx, 1
    jbe 4f
    cmp rcx, 3
    jne 5f
    cmp byte ptr [rbx + 1], ':'
    je 4f
5:  dec rcx
4:  lea rdi, [rip + m_probe_path]
    mov rsi, rbx
    rep movsb
    mov byte ptr [rdi], 0
    lea rdi, [rip + m_probe_path]
    lea rsi, [rsp + 16]
    call sys_stat_dev_ino
    test rax, rax
    js .Liict_chk_manifest
    mov rax, qword ptr [rsp + 16]
    cmp rax, qword ptr [rsp]
    jne .Liict_chk_manifest
    mov rax, qword ptr [rsp + 24]
    cmp rax, qword ptr [rsp + 8]
    je .Liict_yes

.Liict_chk_manifest:
    lea rdi, [rip + m_probe_path]
    mov rsi, rbx
    mov rcx, r12
    rep movsb
    lea rsi, [rip + g_manifest_path]
    mov ecx, 10
    rep movsb
    lea rdi, [rip + m_probe_path]
    lea rsi, [rsp + 16]
    call sys_stat_dev_ino
    test rax, rax
    jns .Liict_no

    cmp r12, 1
    jbe .Liict_no
    cmp r12, 3
    jne 6f
    cmp byte ptr [rbx + 1], ':'
    je .Liict_no
6:  cmp r12, 3
    jb 7f
    lea rcx, [rbx + r12]
    cmp byte ptr [rcx - 1], '/'
    jne 7f
    cmp byte ptr [rcx - 2], '.'
    jne 7f
    cmp byte ptr [rcx - 3], '.'
    jne 7f
    cmp r12, 3
    je .Liict_no
    cmp byte ptr [rcx - 4], '/'
    je .Liict_no
7:  dec r12
    jmp .Liict_parent

.Liict_yes:
    mov eax, 1
    jmp .Liict_ret
.Liict_no:
    xor eax, eax
.Liict_ret:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
.Liict_zero:
    xor eax, eax
    ret

# resolve_input_only() -> sets m_in_file (from luma.toml project if omitted)
# Loads CWD/ancestor luma.toml for named files only when CWD is an actual ancestor (#303, #304, #550)
resolve_input_only:
    mov rdi, qword ptr [rip + m_in_file]
    test rdi, rdi
    jz .Lrio_load
    call input_in_cwd_tree
    test eax, eax
    jz .Lrio_ok
.Lrio_load:
    call project_load_manifest
    cmp rax, -2
    je .Lrio_ver_err
    test eax, eax
    js .Lrio_no_manifest
    call merge_proj_link_args
    cmp qword ptr [rip + m_in_file], 0
    jne .Lrio_ok
    call project_default_entry
    mov qword ptr [rip + m_in_file], rax
    jmp .Lrio_ok
.Lrio_no_manifest:
    cmp qword ptr [rip + m_in_file], 0
    je .Lrio_no_proj
.Lrio_ok:
    mov rax, qword ptr [rip + m_cli_target]
    cmp rax, -1
    je 1f
    mov qword ptr [rip + g_target], rax
1:  xor eax, eax
    ret
.Lrio_no_proj:
    mov edi, TEXT_ERR_NO_INPUT
    call text_err
.Lrio_ver_err:
    mov eax, 1
    ret

# resolve_output(rdi=explicit input path or NULL for project mode)
resolve_output:
    cmp qword ptr [rip + m_out_file], 0
    jne .Lro_done
    test rdi, rdi
    jnz .Lro_standalone
    mov edi, dword ptr [rip + m_build_lib]
    call project_prepare_outpath
    jmp .Lro_set
.Lro_standalone:
    lea rax, [rip + .Ldef_out_so]
    cmp qword ptr [rip + m_build_lib], 0
    jne .Lro_set
    lea rax, [rip + .Ldef_out_efi]
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lro_set
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lro_set
    lea rax, [rip + .Ldef_out_bin]
    cmp qword ptr [rip + g_target], TARGET_MBR
    je .Lro_set
    lea rax, [rip + .Ldef_out_uf2]
    cmp qword ptr [rip + g_target], TARGET_ARM_CM
    je .Lro_set
    lea rax, [rip + .Ldef_out_c]
    cmp qword ptr [rip + g_target], TARGET_ESP32S3_C
    je .Lro_set
    cmp qword ptr [rip + g_target], TARGET_KERNEL_C
    je .Lro_set
    lea rax, [rip + .Ldef_out_o]
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lro_set
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lro_set
    call target_is_windows
    test eax, eax
    lea rax, [rip + .Ldef_out_exe]
    jnz .Lro_set
    lea rax, [rip + .Ldef_out]
.Lro_set:
    mov qword ptr [rip + m_out_file], rax
.Lro_done:
    ret

# Check existing destinations after all imports have been loaded and before
# either the compiler or the native linker can truncate a build input.
check_build_output:
    sub rsp, 40
    mov rdi, qword ptr [rip + m_out_file]
    mov rsi, rsp
    call sys_stat_dev_ino
    test rax, rax
    js .Lout_ok
    mov rdi, rsp
    call mod_find_identity
    cmp rax, qword ptr [rip + g_mod_count]
    jb .Lout_collision
    mov rdi, rsp
    call pkg_find_identity
    test rax, rax
    jnz .Lout_collision
    lea rdi, [rip + g_manifest_path]
    cmp byte ptr [rip + g_proj_root_prefix], 0
    je 1f
    lea rdi, [rip + m_proj_path_buf]
    lea rsi, [rip + g_proj_root_prefix]
    lea rdx, [rip + g_manifest_path]
    call cstr_concat
    lea rdi, [rip + m_proj_path_buf]
1:  lea rsi, [rsp + 16]
    call sys_stat_dev_ino
    test rax, rax
    js .Lout_ok
    mov rax, qword ptr [rsp]
    cmp rax, qword ptr [rsp + 16]
    jne .Lout_ok
    mov rax, qword ptr [rsp + 8]
    cmp rax, qword ptr [rsp + 24]
    je .Lout_collision
.Lout_ok:
    add rsp, 40
    ret
.Lout_collision:
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_collision1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, qword ptr [rip + m_out_file]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_collision2]; call write_cstr
    jmp .Lexit_fail

# Builds and tests consume the optimized tree. A check only needs the
# frontend and target validation. Kernel C keeps its checked expressions.
prepare_codegen:
    call run_frontend_and_sema
    test eax, eax
    jnz 1f
    cmp qword ptr [rip + g_target], TARGET_ESP32S3_C
    je 1f
    cmp qword ptr [rip + g_target], TARGET_KERNEL_C
    je 1f
    call opt_run
    xor eax, eax
1:  ret

# The stages depend on each other. Run them on the caller's stack instead
# of handing the parsed tree to a worker and immediately joining it.
run_frontend_and_sema:
    push rbx
    mov rdi, qword ptr [rip + g_target]
    mov rsi, qword ptr [rip + g_single_core]
    call analysis_begin
    mov rdi, qword ptr [rip + m_in_file]
    call modules_load
    cmp rax, -2
    je .Lrfs_open_err
    test rax, rax
    jnz .Lrfs_err
    mov rdi, qword ptr [rip + m_cli_target]
    call sema_run
    test rax, rax
    jnz .Lrfs_err
    call check_test_fn_sigs
    test eax, eax
    jnz .Lrfs_err
    call arena_release_after_sema

    # Validate --no-bounds-checks / --fast against final resolved target (#293, #302)
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je .Lrfs_chk_ssl
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_MACOS_ARM64;   je .Lrfs_nobc_arm64
    cmp rax, TARGET_LINUX_ARM64;   je .Lrfs_nobc_arm64
    cmp rax, TARGET_WINDOWS_ARM64; je .Lrfs_nobc_arm64
    cmp rax, TARGET_FREEBSD_ARM64; je .Lrfs_nobc_arm64
    cmp rax, TARGET_UEFI_ARM64;    je .Lrfs_nobc_arm64
    lea rsi, [rip + .Lerr_nobc_target]
    jmp .Lrfs_target_err
.Lrfs_nobc_arm64:
    cmp qword ptr [rip + m_warned_nobc], 0
    jne .Lrfs_chk_ssl
    mov qword ptr [rip + m_warned_nobc], 1
    mov edi, STDERR_FD
    lea rsi, [rip + .Lwarn_nobc]
    call write_cstr

.Lrfs_chk_ssl:
    # Directives and CLI overrides have now selected the final platform.
    # Only the optimizer and backend need the intermediate object target.
    # TLS builtins come from OpenSSL. An explicit --obj leaves the linking to
    # the caller.
    cmp qword ptr [rip + g_libc_ssl], 0
    je 1f
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne 1f
    mov qword ptr [rip + g_native_link], 1
1:
    cmp qword ptr [rip + g_native_link], 0
    je .Lrfs_spin
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne .Lrfs_bad_link
    mov edi, TARGET_X86_64
    call sys_is_runnable_target
    test eax, eax
    jz .Lrfs_bad_link
    mov qword ptr [rip + g_target], TARGET_OBJ
.Lrfs_spin:
    cmp qword ptr [rip + g_tcp_spin], 0; je .Lrfs_ok
    cmp qword ptr [rip + m_link_count], 0; jne .Lrfs_bad_spin
    cmp qword ptr [rip + g_target], TARGET_X86_64; jne .Lrfs_bad_spin
.Lrfs_ok:
    xor eax, eax
    pop rbx
    ret

.Lrfs_bad_spin:
    lea rsi, [rip + .Lerr_spin_target]
    jmp .Lrfs_target_err
.Lrfs_bad_link:
    lea rsi, [rip + .Lerr_link_target]
.Lrfs_target_err:
    inc qword ptr [rip + g_err_count]
    mov edi, STDERR_FD
    call write_cstr
    jmp .Lrfs_err
.Lrfs_open_err:
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_open1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, qword ptr [rip + m_in_file]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_open2]; call write_cstr
.Lrfs_err:
    mov eax, 1
    pop rbx
    ret

# check_test_fn_sigs() -> eax (0 ok, 1 if any @test function has params or type params) (#131)
check_test_fn_sigs:
    push rbx
    push r12
    push r13
    xor r13d, r13d                          # found_bad = 0
    xor r12d, r12d
.Lctfs_loop:
    cmp r12, qword ptr [rip + g_node_count]
    jae .Lctfs_done
    mov rbx, r12
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_FN
    jne .Lctfs_next
    mov eax, dword ptr [rbx + NODE_OFF_FLAGS]
    test eax, FLAG_TEST
    jz .Lctfs_next
    test eax, FLAG_GENERIC
    jnz .Lctfs_bad
    cmp dword ptr [rbx + NODE_OFF_EXTRA], 0
    je .Lctfs_next
.Lctfs_bad:
    mov r13d, 1
    inc qword ptr [rip + g_err_count]
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    push rax
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_test_sig1]; call write_cstr
    pop rax
    mov edi, STDERR_FD
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call sys_write
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_test_sig2]; call write_cstr
.Lctfs_next:
    inc r12
    jmp .Lctfs_loop
.Lctfs_done:
    mov eax, r13d
    pop r13
    pop r12
    pop rbx
    ret

# test_fallback_host_target(): if luma.toml target is not runnable on this host
# (e.g. mbr, uefi, kernel, embedded), switch to host default target and print a note (#603)
test_fallback_host_target:
    mov rdi, qword ptr [rip + g_target]
    call sys_is_runnable_target
    test eax, eax
    jnz .Ltfht_done
    call sys_default_target
    mov qword ptr [rip + g_target], rax
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_host1]; call write_cstr
    call project_host_target_str
    mov rsi, rax; mov edi, STDOUT_FD; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_host2]; call write_cstr
.Ltfht_done:
    ret

# print_extra_help(edi=text_id): supplements built-in help texts (#293, #302, #573, #575, #577)
print_extra_help:
    cmp edi, TEXT_HELP_BUILD
    je .Lpeh_build
    cmp edi, TEXT_HELP_RUN
    je .Lpeh_run
    cmp edi, TEXT_HELP_CHECK
    je .Lpeh_check
    cmp edi, TEXT_HELP_TEST
    je .Lpeh_test
    cmp edi, TEXT_HELP_INSTALL
    je .Lpeh_install
    ret
.Lpeh_build:
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lhelp_nobc_note]
    call write_cstr
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lhelp_build_ext]
    jmp write_cstr
.Lpeh_run:
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lhelp_nobc_note]
    jmp write_cstr
.Lpeh_check:
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lhelp_check_opts]
    jmp write_cstr
.Lpeh_test:
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lhelp_test_opts]
    jmp write_cstr
.Lpeh_install:
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lhelp_install_rm]
    jmp write_cstr

# is_dir_path(rdi=path) -> eax=1 if path is an existing directory, else 0
is_dir_path:
.if HOST_WIN64
    jmp win64_is_dir
.else
    push rbx
    mov esi, O_RDONLY
    xor edx, edx
    call sys_open
    test rax, rax
    js .Lidp_no
    mov rbx, rax
    sub rsp, 16
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 1
    call sys_read
    add rsp, 16
    push rax
    mov rdi, rbx
    call sys_close
    pop rax
    test rax, rax
    js .Lidp_yes
.Lidp_no:
    xor eax, eax
    pop rbx
    ret
.Lidp_yes:
    mov eax, 1
    pop rbx
    ret
.endif

# list_dir_lm_files(rdi=dir_path) -> rax=byte length in m_test_list_buf (0 if none) (#294)
list_dir_lm_files:
.if HOST_WIN64 == 0
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 32
    mov r12, rdi
    call sys_getpid
    mov r14d, eax
    xor r13d, r13d                          # mkdir retry counter (0..63)

.Lldlf_mkdir:
    # Create private 0700 temp directory /tmp/luma_td_<pid>_<seq> (atomic, no symlink follow)
    lea rdi, [rip + m_test_list_dir]
    lea rsi, [rip + .Ltmp_tdir_pref]
    mov edx, 13
    call mem_copy
    lea rcx, [rip + m_test_list_dir + 13]
    lea r8, [rsp + 31]
    mov eax, r14d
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
    mov byte ptr [rcx], '_'
    inc rcx
    mov rax, qword ptr [rip + m_test_list_seq]
    inc qword ptr [rip + m_test_list_seq]
    lea r8, [rsp + 31]
    xor r9d, r9d
    mov r10, 10
3:  xor edx, edx
    div r10
    add dl, '0'
    dec r8
    mov byte ptr [r8], dl
    inc r9d
    test rax, rax
    jnz 3b
4:  mov al, byte ptr [r8]
    mov byte ptr [rcx], al
    inc r8
    inc rcx
    dec r9d
    jnz 4b
    mov byte ptr [rcx], 0

    lea rdi, [rip + m_test_list_dir]
    mov esi, 0700
    call sys_mkdir
    test rax, rax
    jz .Lldlf_dir_ok
    cmp rax, -17                            # -EEXIST
    jne .Lldlf_fail
    inc r13d
    cmp r13d, 64
    jb .Lldlf_mkdir
    jmp .Lldlf_fail

.Lldlf_dir_ok:
    lea rdi, [rip + m_test_list_path]
    lea rsi, [rip + m_test_list_dir]
    lea rdx, [rip + .Ltmp_tlist_sub]
    call cstr_concat

    mov rbx, qword ptr [rip + g_run_argv]
    lea rdi, [rip + m_tmp_argv]
    lea rax, [rip + .Lsh_exe];          mov qword ptr [rdi + 0],  rax
    lea rax, [rip + .Lsh_c];            mov qword ptr [rdi + 8],  rax
    lea rax, [rip + .Lsh_listlm];       mov qword ptr [rdi + 16], rax
    lea rax, [rip + .Lsh_under];        mov qword ptr [rdi + 24], rax
    mov qword ptr [rdi + 32], r12
    lea rax, [rip + m_test_list_path];  mov qword ptr [rdi + 40], rax
    mov qword ptr [rdi + 48], 0
    mov qword ptr [rip + g_run_argv], rdi
    lea rdi, [rip + .Lsh_exe]
    call sys_spawn_path
    mov qword ptr [rip + g_run_argv], rbx
    test eax, eax
    jnz .Lldlf_fail_cleanup

    lea rdi, [rip + m_test_list_path]
    lea rsi, [rip + m_test_list_buf]
    mov edx, 65535
    call read_entire_file
    mov r13, rax
    lea rdi, [rip + m_test_list_path]
    call sys_unlink
    call .Lldlf_rmdir
    test r13, r13
    js .Lldlf_fail
    mov rax, r13
    lea rcx, [rip + m_test_list_buf]
    mov byte ptr [rcx + rax], 0
    add rsp, 32
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lldlf_rmdir:
    lea rdi, [rip + m_test_list_dir]
.if HOST_DARWIN
    jmp sys_rmdir
.elseif HOST_FREEBSD
    mov eax, 137                            # FreeBSD SYS_rmdir
    syscall
    ret
.else
    mov eax, SYS_RMDIR                      # Linux x86_64/ARM64 SYS_rmdir
    syscall
    ret
.endif

.Lldlf_fail_cleanup:
    lea rdi, [rip + m_test_list_path]
    call sys_unlink
    call .Lldlf_rmdir
.Lldlf_fail:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_test_enum]
    call write_cstr
    jmp .Lexit_fail
.else
    lea rsi, [rip + m_test_list_buf]
    call win64_list_lm_files
    test rax, rax
    jns 1f
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_test_enum]
    call write_cstr
    jmp .Lexit_fail
1:  ret
.endif

.if .Lcan_package
# create_private_tmp_dir(rdi=out_buf) -> eax (0 ok, -1 err)
# Creates an atomic 0700 directory "/tmp/luma_ld_<pid>_<seq>", retrying on -EEXIST.
create_private_tmp_dir:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 32
    mov r12, rdi
    call sys_getpid
    mov r14d, eax
    xor r13d, r13d                          # mkdir retry counter (0..63)
.Lcptd_try:
    mov rdi, r12
    lea rsi, [rip + .Ltmp_ld_pref]
    mov edx, 13
    call mem_copy
    lea rcx, [r12 + 13]
    lea r8, [rsp + 31]
    mov eax, r14d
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
    mov byte ptr [rcx], '_'
    inc rcx
    mov rax, qword ptr [rip + m_tmp_ld_seq]
    inc qword ptr [rip + m_tmp_ld_seq]
    lea r8, [rsp + 31]
    xor r9d, r9d
    mov r10, 10
3:  xor edx, edx
    div r10
    add dl, '0'
    dec r8
    mov byte ptr [r8], dl
    inc r9d
    test rax, rax
    jnz 3b
4:  mov al, byte ptr [r8]
    mov byte ptr [rcx], al
    inc r8
    inc rcx
    dec r9d
    jnz 4b
    mov byte ptr [rcx], 0

    mov rdi, r12
    mov esi, 0700
    call sys_mkdir
    test rax, rax
    jz .Lcptd_ok
    cmp rax, -17                            # -EEXIST
    jne .Lcptd_err
    inc r13d
    cmp r13d, 64
    jb .Lcptd_try
.Lcptd_err:
    mov eax, -1
    jmp .Lcptd_ret
.Lcptd_ok:
    xor eax, eax
.Lcptd_ret:
    add rsp, 32
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# build_tmp_exe_path() -> eax (0 ok, -1 err): creates private 0700 dir and populates m_tmp_exe_path
build_tmp_exe_path:
    push rbp
    mov rbp, rsp
    lea rdi, [rip + m_tmp_exe_dir]
    call create_private_tmp_dir
    test eax, eax
    jnz 1f
    lea rdi, [rip + m_tmp_exe_path]
    lea rsi, [rip + m_tmp_exe_dir]
    lea rdx, [rip + .Ltmp_exe_sub]
    call cstr_concat
    xor eax, eax
1:  leave
    ret

# cleanup_tmp_exe_dir(): unlinks m_tmp_exe_path and removes private m_tmp_exe_dir
cleanup_tmp_exe_dir:
    push rbp
    mov rbp, rsp
    lea rdi, [rip + m_tmp_exe_path]
    call sys_unlink
    lea rdi, [rip + m_tmp_exe_dir]
    mov eax, SYS_RMDIR
    syscall
    leave
    ret
.endif

# compile_pipeline() -> runs full frontend + sema + opt + target backend
compile_pipeline:
    mov qword ptr [rip + g_native_link], 0
    # Explicit --obj stops before linking, even with project dependencies.
    cmp qword ptr [rip + m_cli_target], TARGET_OBJ
    je 1f
    cmp qword ptr [rip + m_link_count], 0
    je 1f
    mov qword ptr [rip + g_native_link], 1
1:
    call prepare_codegen
    test eax, eax
    jnz .Lcp_err
    call backend_emit_for_target
    test rax, rax
    jnz .Lcp_err
    cmp qword ptr [rip + g_native_link], 0
    je 2f
    mov qword ptr [rip + g_target], TARGET_X86_64
2:
    xor eax, eax
    ret
.Lcp_err:
    mov eax, 1
    ret

# Check the resolved target before executing a program or starting a test.
require_runnable_target:
    mov rdi, qword ptr [rip + g_target]
    call sys_is_runnable_target
    test eax, eax
    jnz 1f
    mov edi, TEXT_ERR_RUN_TARGET
    call text_err
    jmp .Lexit_fail
1:  ret

# do_run_mode() -> compile and run a host executable
do_run_mode:
    cmp qword ptr [rip + m_build_lib], 0
    jne .Llib_not_runnable
    call resolve_input_only
    test eax, eax
    jnz .Ldrm_err
    call compile_pipeline
    test eax, eax
    jnz .Ldrm_err
    call require_runnable_target
    mov rax, qword ptr [rip + g_run_argv]
    mov rcx, qword ptr [rip + m_in_file]
    mov qword ptr [rax], rcx
    cmp qword ptr [rip + g_native_link], 0
    jne .Ldrm_linked
    mov rdi, qword ptr [rip + g_out_buf]
    mov rsi, qword ptr [rip + g_out_len]
    call run_elf_in_memory
    cmp rax, -1
    jne 1f
    mov eax, 1
1:  ret
.Ldrm_linked:
.if .Lcan_package
    call build_tmp_exe_path
    test eax, eax
    jnz .Ldrm_err
    lea rax, [rip + m_tmp_exe_path]
    mov qword ptr [rip + m_out_file], rax
    call link_with_cc_quiet
    test eax, eax
    jz 2f
    call cleanup_tmp_exe_dir
    jmp .Ldrm_err
2:  lea rdi, [rip + m_tmp_exe_path]
    call sys_spawn_path
    sub rsp, 16
    mov qword ptr [rsp], rax
    call cleanup_tmp_exe_dir
    mov rax, qword ptr [rsp]
    add rsp, 16
    cmp eax, -1
    jne 1f
    mov eax, 1
1:  ret
.endif
.Ldrm_err:
    mov eax, 1
    ret

.if .Lcan_package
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

    # Create private 0700 temp directory "/tmp/luma_ld_<pid>_<seq>" and place "link.o" inside
    lea rdi, [rip + m_tmp_obj_dir]
    call create_private_tmp_dir
    test eax, eax
    jnz .Llwc_err
    lea rdi, [rip + m_tmp_obj_path]
    lea rsi, [rip + m_tmp_obj_dir]
    lea rdx, [rip + .Ltmp_obj_sub]
    call cstr_concat

    # Write ELF64 .o into private temp file (mode 0600)
    lea rdi, [rip + m_tmp_obj_path]
    mov rsi, qword ptr [rip + g_out_buf]
    mov rdx, qword ptr [rip + g_out_len]
    mov ecx, 0600
    call write_entire_file
    test rax, rax
    js .Llwc_write_err

    # Build argv: ["cc", tmp_obj, "-o", m_out_file, m_link_args..., NULL]
    lea rbx, [rip + m_cc_argv]
    lea rax, [rip + .Lcc_arg0]
    cmp qword ptr [rip + m_libc], 2
    jne 1f
    lea rax, [rip + .Lcc_musl]
1:  mov qword ptr [rbx + 0], rax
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
4:  cmp qword ptr [rip + g_libc_ssl], 0
    je 4f
    lea rax, [rip + .Llnk_ssl];       mov qword ptr [rbx + r13 * 8], rax
    lea rax, [rip + .Llnk_crypto];    mov qword ptr [rbx + r13 * 8 + 8], rax
    add r13d, 2
4:  mov qword ptr [rbx + r13 * 8], 0

    mov rdi, rbx
    call sys_spawn_cc
    mov r12d, eax
    lea rdi, [rip + m_tmp_obj_path]
    call sys_unlink
    lea rdi, [rip + m_tmp_obj_dir]
    mov eax, SYS_RMDIR
    syscall
    test r12d, r12d
    jnz .Llwc_cc_fail

    pop rax
    test eax, eax
    jnz 5f
    mov edi, STDOUT_FD; lea rsi, [rip + .Llnk_ok1]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + m_out_file]; call write_cstr
    mov edi, STDOUT_FD
    lea rsi, [rip + .Llnk_ok2]
    cmp qword ptr [rip + m_libc], 2
    jne 1f
    lea rsi, [rip + .Llnk_musl]
1:  call write_cstr
5:  xor eax, eax
    jmp .Llwc_ret
.Llwc_cc_fail:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_cc_fail]
    cmp qword ptr [rip + m_libc], 2
    jne 1f
    lea rsi, [rip + .Lerr_musl]
    jmp 2f
1:  cmp r12d, 127
    jne 2f
    lea rsi, [rip + .Lerr_cc_missing]
2:  call write_cstr
    cmp qword ptr [rip + g_libc_ssl], 0
    je .Llwc_err
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_cc_ssl]
    call write_cstr
    jmp .Llwc_err
.Llwc_write_err:
    lea rdi, [rip + m_tmp_obj_path]
    call sys_unlink
    lea rdi, [rip + m_tmp_obj_dir]
    mov eax, SYS_RMDIR
    syscall
.Llwc_err:
    pop rax
    mov eax, 1
.Llwc_ret:
    pop r13
    pop r12
    pop rbx
    leave
    ret
.endif

SEC_RODATA
.Lf_help:       .asciz "--help"
.Lf_h:          .asciz "-h"
.Lf_ver:        .asciz "--version"
.Lf_v:          .asciz "-V"
.Lf_release:    .asciz "--release"
.Lf_sc:         .asciz "--single-core"
.Lf_mc:         .asciz "--multi-core"
.Lf_cores:      .asciz "--cores"
.Lf_tcp_spin:   .asciz "--tcp-spin"
.Lf_tcp_auto:   .asciz "auto"
.Lf_no_ovf:     .asciz "--no-overflow-checks"
.Lf_no_bnd:     .asciz "--no-bounds-checks"
.Lf_no_kernels: .asciz "--no-kernels"
.Lf_fast:       .asciz "--fast"
.Lf_target:     .asciz "--target"
.Lf_out:        .asciz "-o"
.Lf_obj:        .asciz "--obj"
.Lf_c:          .asciz "-c"
.Lf_lib:        .asciz "--lib"
.Lcc_shared:    .asciz "-shared"
.Lld_depend:    .asciz "dep"
.Ldef_out_so:   .asciz "libluma.so"
.Ldef_out_uf2:  .asciz "a.uf2"
.Lf_j:          .asciz "-j"
.Lf_link:       .asciz "--link"
.Lf_template:   .asciz "--template"
.Lf_check:      .asciz "--check"
.Lf_stdout:     .asciz "--stdout"
.Lf_stdin:      .asciz "--stdin"
.Ltmp_ld_pref:  .asciz "/tmp/luma_ld_"
.Ltmp_obj_sub:  .asciz "/link.o"
.Ltmp_exe_sub:  .asciz "/run"
.Ltmp_tdir_pref:.asciz "/tmp/luma_td_"
.Ltmp_tlist_sub:.asciz "/list"
.Lsh_exe:       .asciz "/bin/sh"
.Lsh_c:         .asciz "-c"
.Lsh_under:     .asciz "_"
.Lsh_listlm:    .asciz "for f in \"$1\"/*.lm; do if [ -f \"$f\" ]; then printf \"%s\\n\" \"$f\" || exit 1; fi; done > \"$2\""
.Ldef_tests_dir:.asciz "tests"
.Ls_main_name:  .asciz "main"
.Ls_orig_main:  .asciz "__luma_orig_main"
.Ldef_test_lm:  .asciz "tests/basic.lm"
.Ltst_run1:     .asciz "running "
.Ltst_run2a:    .asciz " tests ("
.Ltst_run2b:    .asciz ")\n"
.Ltst_item:     .asciz "  test "
.Ltst_dots:     .asciz " ... "
.Ltst_ok:       .asciz "ok\n"
.Ltst_start_err:.asciz "ERROR (could not start test)\n"
.Ltst_fail1:    .asciz "FAILED (exit "
.Ltst_fail2:    .asciz ")\n"
.Ltst_res:      .asciz "\ntest result: "
.Ltst_res_ok:   .asciz "ok. "
.Ltst_res_fl:   .asciz "FAILED. "
.Ltst_p:        .asciz " passed; "
.Ltst_f:        .asciz " failed\n"
.Lfmt_need:     .asciz "needs formatting: "
.Lfmt_bad_flag: .asciz "'\n  Run 'luma help fmt' for the list of flags.\n"
.Lfmt_bad_mode: .asciz "error: choose only one of --check, --stdout or --stdin\n"
.Lfmt_stdin_files: .asciz "error: luma fmt --stdin does not accept file arguments\n"
.Lfmt_read_err: .asciz "error: could not read source file: "
.Lfmt_file_large: .asciz "error: source file too large (input must be smaller than 256 MiB): "
.Lfmt_write_err: .asciz "error: could not write formatted source: "
.Lfmt_source_large: .asciz "error: formatted source too large to write (must be smaller than 256 MiB): "
.Lfmt_output_large: .asciz "error: formatted output too large for: "
.Lfmt_input_large: .asciz "error: stdin too large (input must be smaller than 256 MiB)\n"
.Lfmt_stdin_err: .asciz "error: could not read stdin\n"
.Lfmt_stdout_err: .asciz "error: could not write stdout\n"
.Lcc_arg0:      .asciz "cc"
.Llnk_ok1:      .asciz "Linked -> "
.Llnk_musl:     .asciz " (native C/FFI via musl-gcc)\n"
.Llnk_ok2:      .asciz " (native C/FFI via cc)\n"
.Lerr_cc_fail:  .asciz "error: native linker (cc) failed\n"
.Lerr_cc_missing: .asciz "error: native linker (cc) failed: could not run cc. Install a C compiler such as gcc or clang and check PATH.\n"
.Lerr_link_target: .asciz "error[E0501]: native linking requires a Linux x86_64 host and target\n  help / what you can do: omit linker flags for cross-builds; use named DLL imports on windows-x86_64\n"
.Lerr_cc_ssl: .asciz "  note: SSL_* and TLS_* builtins link with OpenSSL 1.1 or later; install its development package (libssl-dev, openssl-devel)\n"
.Llnk_ssl:      .asciz "-lssl"
.Llnk_crypto:   .asciz "-lcrypto"
.Lerr_link_count: .asciz "error: too many native linker arguments (maximum 4096)\n"
.Lerr_link_redirect: .asciz "error: invalid linker argument; use -o to select output and --link for file paths only\n"
.Lerr_obj_target: .asciz "error: --obj requires the x86_64 object target\n"
.Lerr_tcp_spin: .asciz "error: --tcp-spin expects auto or an integer from 0 to 128\n"
.Lerr_cores:    .asciz "error: --cores / -j expects an integer between 1 and 256\n"
.Lerr_cores_gt1:.asciz "error: --cores / -j N with N > 1 is not supported (thread count is determined at runtime by CPU affinity); use --single-core / --cores 1 for single-core mode, --multi-core for all CPUs, or taskset to limit cores\n"
.Lerr_nobc_target: .asciz "error[E0501]: --no-bounds-checks and --fast are only supported on ARM64 targets (linux-arm64, macos-arm64, windows-arm64, freebsd-arm64)\n  help / what you can do: use --release --no-overflow-checks on this target\n"
.Lwarn_nobc:    .asciz "warning: --no-bounds-checks / --fast disables array bounds checks on ARM64 targets; out-of-bounds accesses are unchecked\n"
.Lhelp_nobc_note: .asciz "  --no-bounds-checks       Disable array bounds checks (ARM64 targets only; unsafe)\n  --fast                   Shorthand for --release --no-overflow-checks --no-bounds-checks (ARM64 targets only; unsafe)\n"
.Lhelp_build_ext: .asciz "  Default single-file outputs: a.efi (uefi, uefi-arm64), a.bin (mbr), a.uf2 (arm-cortex-m, pico), a.c (esp32s3-c, linux-kernel-c)\n"
.Lhelp_check_opts: .asciz "\nOptions:\n    --target <target>    target platform to validate against\n    --release            check with release mode settings\n    --no-overflow-checks disable integer overflow traps\n    --no-bounds-checks   disable array bounds checks (ARM64 targets only; unsafe)\n    --fast               shorthand for --release --no-overflow-checks --no-bounds-checks (ARM64 only)\n    --single-core        single-core mode\n    --multi-core         multi-core mode\n    --cores 1, -j 1      single-core mode\n    --tcp-spin N|auto    TCP poll setting (standalone Linux x86_64)\n"
.Lhelp_test_opts: .asciz "\nOptions:\n    --target <target>    target platform (must be runnable on host)\n    --release            compile tests in release mode\n    --no-overflow-checks disable integer overflow traps\n    --no-bounds-checks   disable array bounds checks (ARM64 targets only; unsafe)\n    --fast               shorthand for --release --no-overflow-checks --no-bounds-checks (ARM64 only)\n    --single-core        run tests in single-core mode\n    --multi-core         run tests in multi-core mode\n    --cores 1, -j 1      single-core mode\n    --tcp-spin N|auto    TCP poll setting (standalone Linux x86_64)\n    -l<lib>, -L<dir>, -Wl,<arg>, --link <file>  native linker flags (Linux x86_64)\n"
.Lhelp_install_rm: .asciz "To remove a package, run 'luma remove <name>' (or delete its entry under [dependencies] in luma.toml and run 'luma install').\n"
.Lerr_test_enum: .asciz "error: cannot enumerate test files or the file list exceeds 65535 bytes\n"
.Lerr_test_sig1:.asciz "error[E0104]: @test function '"
.Lerr_test_sig2:.asciz "' cannot take parameters or type parameters\n  help / what you can do: remove parameters from '@test' functions, or remove '@test' from helper functions\n"
.Lerr_test_native: .asciz "error[E0501]: luma test with extern \"C\" or native libraries requires a Linux x86_64 host and target\n"
.Lerr_unk_cmd1: .asciz "error: unknown command '"
.Lerr_unk_cmd2: .asciz "'\n  help / what you can do: run 'luma help' to see available commands\n"
.Lerr_spin_target: .asciz "error[E0501]: --tcp-spin requires a standalone Linux x86_64 executable without native linking\n"
.Lerr_lib_obj: .asciz "error: --lib cannot be combined with --obj, -c or --target obj\n"
.Lerr_lib_run: .asciz "error: --lib builds a shared library; use 'luma build --lib' instead\n"
.Ls_one:        .asciz "1"

.Lc_install:    .asciz "install"
.Lc_remove:     .asciz "remove"
.Lrm_deps_key:  .asciz "dependencies"
.Lrm_ok:        .asciz "Removed package "
.Lrm_err_nf1:   .asciz "error: package '"
.Lrm_err_nf2:   .asciz "' is not in [dependencies] in luma.toml\n"
.Lrm_err_rd:    .asciz "error: could not read luma.toml\n"
.Lrm_err_wr:    .asciz "error: could not update luma.toml\n"
.Lhelp_remove:
    .ascii "Usage: luma remove <name>\n\n"
    .asciz "Remove a dependency from [dependencies] in luma.toml and update luma.lock.\n"
.Lf_path:       .asciz "--path"
.Lc_new:        .asciz "new"
.Lc_init:       .asciz "init"
.Lhelp_init:
    .ascii "Usage: luma init [--template app|http|lib|mbr|uefi|kernel|embedded]\n\n"
    .asciz "Initialize a Luma project in the current directory.\n"
.Lc_build:      .asciz "build"
.Lc_run:        .asciz "run"
.Lc_check:      .asciz "check"
.Lc_test:       .asciz "test"
.Lc_fmt:        .asciz "fmt"

.Ldef_main_lm:  .asciz "src/main.lm"
.Ldot_cwd:      .asciz "."
.Ldef_out:      .asciz "a.out"
.Ldef_out_exe:  .asciz "a.exe"
.Ldef_out_efi:  .asciz "a.efi"
.Ldef_out_bin:  .asciz "a.bin"
.Ldef_out_c:    .asciz "a.c"
.Ldef_out_o:    .asciz "a.o"
.Ltst_host1:    .asciz "note: running tests on host target ("
.Ltst_host2:    .asciz ")\n"

.Lf_vv1:        .asciz "-vV"
.Lf_vv2:        .asciz "-Vv"
.Lf_verbose_s:  .asciz "-v"
.Lf_verbose:    .asciz "--verbose"
.Lc_help:       .asciz "help"
.Lc_version:    .asciz "version"
.Lc_targets:    .asciz "targets"
.Lc_list:       .asciz "list"
.Lc_lsp:        .asciz "lsp"
.Lc_completions:.asciz "completions"
.Lc_bash:       .asciz "bash"
.Lc_zsh:        .asciz "zsh"
.Lc_fish:       .asciz "fish"
.Lhelp_completions:
    .ascii "Usage: luma completions <bash|zsh|fish>\n\n"
    .asciz "Print a shell completion script for bash, zsh, or fish.\n"
.Lcomp_bash:
    .ascii "_luma_completions() {\n"
    .ascii "    local cur prev cmd\n"
    .ascii "    cur=\"${COMP_WORDS[COMP_CWORD]}\"\n"
    .ascii "    prev=\"${COMP_WORDS[COMP_CWORD-1]}\"\n"
    .ascii "    cmd=\"${COMP_WORDS[1]}\"\n"
    .ascii "    local cmds=\"install remove new init build package run check test fmt lsp targets version help completions\"\n"
    .ascii "    local targets=\"x86_64 linux-arm64 linux-x86 linux-arm32 riscv64 riscv32 windows-x86_64 windows-arm64 windows-x86 windows-arm32 macos-x86_64 macos-arm64 freebsd-x86_64 freebsd-arm64 obj esp32s3-c linux-kernel-c linux-kernel mbr uefi uefi-arm64 arm-cortex-m pico\"\n"
    .ascii "    if [[ $COMP_CWORD -eq 1 ]]; then\n"
    .ascii "        COMPREPLY=( $(compgen -W \"$cmds --help -h --version -V -vV\" -- \"$cur\") )\n"
    .ascii "        return\n"
    .ascii "    fi\n"
    .ascii "    case \"$prev\" in\n"
    .ascii "        --target) COMPREPLY=( $(compgen -W \"$targets\" -- \"$cur\") ); return ;;\n"
    .ascii "        --template) COMPREPLY=( $(compgen -W \"app http lib mbr uefi kernel embedded\" -- \"$cur\") ); return ;;\n"
    .ascii "        --libc) COMPREPLY=( $(compgen -W \"glibc musl\" -- \"$cur\") ); return ;;\n"
    .ascii "        --tcp-spin) COMPREPLY=( $(compgen -W \"auto 0 16 32 64 128\" -- \"$cur\") ); return ;;\n"
    .ascii "    esac\n"
    .ascii "    case \"$cmd\" in\n"
    .ascii "        build) COMPREPLY=( $(compgen -W \"-o --obj -c --lib --release --no-overflow-checks --no-bounds-checks --fast --libc --static --sysroot= --all-targets --target --single-core --multi-core --cores -j --tcp-spin --link --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        run) COMPREPLY=( $(compgen -W \"--release --no-overflow-checks --no-bounds-checks --fast --target --single-core --multi-core --cores -j --tcp-spin --link --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        check) COMPREPLY=( $(compgen -W \"--release --no-overflow-checks --no-bounds-checks --fast --target --single-core --multi-core --cores -j --tcp-spin --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        test) COMPREPLY=( $(compgen -W \"--release --no-overflow-checks --no-bounds-checks --fast --target --single-core --multi-core --cores -j --tcp-spin --link --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        new) COMPREPLY=( $(compgen -W \"--template --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        init) COMPREPLY=( $(compgen -W \"--template --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        install) COMPREPLY=( $(compgen -W \"--path --git --tag --branch --rev --subdir --locked --offline --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        remove) COMPREPLY=( $(compgen -W \"--help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        fmt) COMPREPLY=( $(compgen -W \"--check --stdout --stdin --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        package) COMPREPLY=( $(compgen -W \"--all-targets --target --single-core --multi-core --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        targets) COMPREPLY=( $(compgen -W \"list --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        version) COMPREPLY=( $(compgen -W \"-v --verbose --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "        help) COMPREPLY=( $(compgen -W \"$cmds\" -- \"$cur\") ) ;;\n"
    .ascii "        completions) COMPREPLY=( $(compgen -W \"bash zsh fish --help -h\" -- \"$cur\") ) ;;\n"
    .ascii "    esac\n"
    .ascii "}\n"
    .asciz "complete -o default -F _luma_completions luma\n"
.Lcomp_zsh:
    .ascii "#compdef luma\n"
    .ascii "_luma() {\n"
    .ascii "    local -a cmds targets templates\n"
    .ascii "    cmds=(\n"
    .ascii "        'install:Install or restore project packages'\n"
    .ascii "        'remove:Remove a package from luma.toml and luma.lock'\n"
    .ascii "        'new:Create a new Luma project'\n"
    .ascii "        'init:Initialize a Luma project in the current directory'\n"
    .ascii "        'build:Compile a file or project'\n"
    .ascii "        'package:Archive a release executable'\n"
    .ascii "        'run:Compile and run a file or project'\n"
    .ascii "        'check:Type and memory-safety check'\n"
    .ascii "        'test:Run unit tests'\n"
    .ascii "        'fmt:Format Luma source files'\n"
    .ascii "        'lsp:Start the language server'\n"
    .ascii "        'targets:List compilation targets'\n"
    .ascii "        'version:Print compiler version'\n"
    .ascii "        'help:Show command help'\n"
    .ascii "        'completions:Print shell completion script'\n"
    .ascii "    )\n"
    .ascii "    targets=(x86_64 linux-arm64 linux-x86 linux-arm32 riscv64 riscv32 windows-x86_64 windows-arm64 windows-x86 windows-arm32 macos-x86_64 macos-arm64 freebsd-x86_64 freebsd-arm64 obj esp32s3-c linux-kernel-c linux-kernel mbr uefi uefi-arm64 arm-cortex-m pico)\n"
    .ascii "    templates=(app http lib mbr uefi kernel embedded)\n"
    .ascii "    if (( CURRENT == 2 )); then\n"
    .ascii "        _describe -t commands 'luma command' cmds\n"
    .ascii "        _files -g '*.lm'\n"
    .ascii "        return\n"
    .ascii "    fi\n"
    .ascii "    case \"${words[CURRENT-1]}\" in\n"
    .ascii "        --target) _values 'target' $targets; return ;;\n"
    .ascii "        --template) _values 'template' $templates; return ;;\n"
    .ascii "        --libc) _values 'libc' glibc musl; return ;;\n"
    .ascii "        --tcp-spin) _values 'spin' auto 0 16 32 64 128; return ;;\n"
    .ascii "    esac\n"
    .ascii "    case \"${words[2]}\" in\n"
    .ascii "        build) _values 'option' -o --obj -c --lib --release --no-overflow-checks --no-bounds-checks --fast --libc --static --sysroot= --all-targets --target --single-core --multi-core --cores -j --tcp-spin --link --help -h ;;\n"
    .ascii "        run|test) _values 'option' --release --no-overflow-checks --no-bounds-checks --fast --target --single-core --multi-core --cores -j --tcp-spin --link --help -h ;;\n"
    .ascii "        check) _values 'option' --release --no-overflow-checks --no-bounds-checks --fast --target --single-core --multi-core --cores -j --tcp-spin --help -h ;;\n"
    .ascii "        new|init) _values 'option' --template --help -h ;;\n"
    .ascii "        install) _values 'option' --path --git --tag --branch --rev --subdir --locked --offline --help -h ;;\n"
    .ascii "        remove) _values 'option' --help -h ;;\n"
    .ascii "        fmt) _values 'option' --check --stdout --stdin --help -h ;;\n"
    .ascii "        package) _values 'option' --all-targets --target --single-core --multi-core --help -h ;;\n"
    .ascii "        targets) _values 'subcommand' list ;;\n"
    .ascii "        version) _values 'option' -v --verbose ;;\n"
    .ascii "        help) _describe -t commands 'luma command' cmds ;;\n"
    .ascii "        completions) _values 'shell' bash zsh fish ;;\n"
    .ascii "    esac\n"
    .ascii "    _files\n"
    .ascii "}\n"
    .asciz "(( $+functions[compdef] )) && compdef _luma luma\n"
.Lcomp_fish:
    .ascii "set -l luma_cmds install remove new init build package run check test fmt lsp targets version help completions\n"
    .ascii "set -l luma_targets x86_64 linux-arm64 linux-x86 linux-arm32 riscv64 riscv32 windows-x86_64 windows-arm64 windows-x86 windows-arm32 macos-x86_64 macos-arm64 freebsd-x86_64 freebsd-arm64 obj esp32s3-c linux-kernel-c linux-kernel mbr uefi uefi-arm64 arm-cortex-m pico\n"
    .ascii "complete -c luma -n \"not __fish_seen_subcommand_from $luma_cmds\" -a \"$luma_cmds\"\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build run check test package\" -l target -xa \"$luma_targets\"\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build\" -s o -r\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build\" -s c -l obj\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build\" -l lib\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build\" -l static\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build package\" -l all-targets\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build\" -l libc -xa \"glibc musl\"\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build run check test\" -l release\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build run check test\" -l no-overflow-checks\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build run check test\" -l no-bounds-checks\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build run check test\" -l fast\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build run check test package\" -l single-core\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build run check test package\" -l multi-core\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build run check test\" -s j -l cores -r\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build run check test\" -l tcp-spin -xa \"auto 0 16 32 64 128\"\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from build run test\" -l link -r\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from new init\" -l template -xa \"app http lib mbr uefi kernel embedded\"\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from install\" -l path -r\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from install\" -l git -r\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from install\" -l tag -r\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from install\" -l branch -r\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from install\" -l rev -r\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from install\" -l subdir -r\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from install\" -l locked\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from install\" -l offline\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from fmt\" -l check\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from fmt\" -l stdout\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from fmt\" -l stdin\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from targets\" -a \"list\"\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from version\" -s v -l verbose\n"
    .ascii "complete -c luma -n \"__fish_seen_subcommand_from help\" -a \"$luma_cmds\"\n"
    .asciz "complete -c luma -n \"__fish_seen_subcommand_from completions\" -a \"bash zsh fish\"\n"

.Ls_nl:         .asciz "\n"
.Ls_space:      .asciz " "
.Ls_lparen:     .asciz " ("
.Ls_rparen:     .asciz ")"
.Lver_luma:     .asciz "luma "
.Lver_go:       .asciz "luma version "
.if HOST_DARWIN
.if HOST_ARM64
.Lver_os:       .asciz " darwin/arm64\n"
.else
.Lver_os:       .asciz " darwin/x86_64\n"
.endif
.elseif HOST_WIN64
.Lver_os:       .asciz " windows/x86_64\n"
.elseif HOST_FREEBSD
.Lver_os:       .asciz " freebsd/x86_64\n"
.elseif HOST_ARM64
.Lver_os:       .asciz " linux/arm64\n"
.else
.Lver_os:       .asciz " linux/x86_64\n"
.endif
.Lvv_hash:      .asciz "\nbinary: luma\ncommit-hash: "
.Lvv_unknown:   .asciz "unknown"
.Lvv_date:      .asciz "\nbuild-date: "
.Lvv_rel:       .asciz "\nrelease: "
.Lvv_ed:        .asciz "\nedition: "
.if HOST_DARWIN
.if HOST_ARM64
.Lvv_host:      .asciz "\nhost: aarch64-apple-darwin\ncpus: "
.else
.Lvv_host:      .asciz "\nhost: x86_64-apple-darwin\ncpus: "
.endif
.elseif HOST_WIN64
.Lvv_host:      .asciz "\nhost: x86_64-pc-windows\ncpus: "
.elseif HOST_FREEBSD
.Lvv_host:      .asciz "\nhost: x86_64-unknown-freebsd\ncpus: "
.elseif HOST_ARM64
.Lvv_host:      .asciz "\nhost: aarch64-unknown-linux\ncpus: "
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
.Lerr_target2:  .asciz "'\n  help / what you can do: use one of x86_64, linux-arm64, linux-arm32, linux-x86, freebsd-x86_64, freebsd-arm64, riscv64, riscv32, arm-cortex-m, pico, macos-arm64, macos-x86_64, windows-x86_64, windows-x86, windows-arm64, windows-arm32, obj, linux-kernel, linux-kernel-c, esp32s3-c, uefi, uefi-arm64, mbr\n"
.Lerr_two1:     .asciz "error: more than one input file ('"
.Lerr_two2:     .asciz "')\n  help / what you can do: pass a single .lm file\n"




.Lf_libc:       .asciz "--libc"
.Lf_static:     .asciz "--static"
.Lf_root:       .asciz "--sysroot="
.Lglibc:        .asciz "glibc"
.Lmusl:         .asciz "musl"
.Lcc_musl:      .asciz "musl-gcc"
.Lcc_static:    .asciz "-static"
.Lcc_glibc:     .asciz "-Wl,--require-defined=gnu_get_libc_version"
.Lcc_libc:      .asciz "-lc"
.Lerr_libc:     .asciz "error: use --libc glibc or --libc musl once per native link. --static requires an executable and cannot be used with --lib or --obj.\n"
.Lerr_musl:     .asciz "error: could not link with musl-gcc. Check PATH, the musl sysroot and native dependencies.\n"
.Lf_all_targets: .asciz "--all-targets"
.Lall_empty:     .asciz ""
.Lall_linux:     .asciz "-linux-x86_64"
.Lall_arm:       .asciz "-linux-arm64"
.Lall_win:       .asciz "-windows-x86_64"
.Lall_win_arm:   .asciz "-windows-arm64"
.Lall_mac:       .asciz "-macos-x86_64"
.Lall_mac_arm:   .asciz "-macos-arm64"
.Lall_fbsd_x64:  .asciz "-freebsd-x86_64"
.Lall_fbsd_arm:  .asciz "-freebsd-arm64"
.Lall_x86:       .asciz "-linux-x86"
.Lall_arm32:     .asciz "-linux-arm32"
.Lall_rv32:      .asciz "-linux-riscv32"
.Lall_rv64:      .asciz "-linux-riscv64"
.Lall_win_x86:   .asciz "-windows-x86"
.Lall_win_arm32: .asciz "-windows-arm32"
.Lerr_all:       .asciz "error: --all-targets requires a standalone desktop project without explicit file, target, output or native dependencies\n"
.Lerr_all_host:  .asciz "error: --all-targets requires the full Linux x86-64 compiler\n"
.Lerr_all_process: .asciz "error: could not start or wait for a target build\n"
.Lc_package:      .asciz "package"
.Lerr_package_host: .asciz "error: luma package requires the full Linux x86-64 compiler\n"
.Lerr_package_usage: .asciz "error: luma package needs a desktop project with a portable name, without a file, -o, --obj or --lib\n"
.Lerr_package:    .asciz "error: could not create the package. Check GNU tar on PATH and write access to build/release\n"
.Lpkg_stage:      .ascii "build/release/.package-"
.Lpkg_stage_end:
.Lpkg_ext:        .asciz ".tar"
.Lpkg_tmp:        .asciz "/binary.tar"
.Lpkg_tar:        .asciz "tar"
.Lpkg_format:     .asciz "--format=gnu"
.Lpkg_time:       .asciz "--mtime=@0"
.Lpkg_owner:      .asciz "--owner=0"
.Lpkg_group:      .asciz "--group=0"
.Lpkg_numeric:    .asciz "--numeric-owner"
.Lpkg_mode:       .asciz "--mode=0755"
.Lpkg_follow:     .asciz "--dereference"
.Lpkg_cf:         .asciz "-cf"
.Lpkg_C:          .asciz "-C"
.Lpkg_dir:        .asciz "build/release"
.Lpkg_end:        .asciz "--"
.Lpkg_ok:         .asciz "Packaged -> "








SEC_RELRO
.p2align 3
# The manifest parser, multi-target builder and packager share this list.
.global project_targets
project_targets:
    .quad TARGET_X86_64, .Lall_linux
    .quad TARGET_LINUX_ARM64, .Lall_arm
    .quad TARGET_WINDOWS_X64, .Lall_win
    .quad TARGET_WINDOWS_ARM64, .Lall_win_arm
    .quad TARGET_MACOS_X64, .Lall_mac
    .quad TARGET_MACOS_ARM64, .Lall_mac_arm
.Loptional_targets:
    .quad TARGET_LINUX_X86, .Lall_x86
    .quad TARGET_LINUX_ARM32, .Lall_arm32
    .quad TARGET_RISCV32, .Lall_rv32
    .quad TARGET_RISCV64, .Lall_rv64
    .quad TARGET_WINDOWS_X86, .Lall_win_x86
    .quad TARGET_WINDOWS_ARM32, .Lall_win_arm32
    .quad TARGET_FREEBSD_X64, .Lall_fbsd_x64
    .quad TARGET_FREEBSD_ARM64, .Lall_fbsd_arm
    .quad 0, 0

# g_proj_outpath is always build/release/NAME for a package.
.if .Lcan_package
.Lpkg_argv:
    .quad .Lpkg_tar, .Lpkg_format, .Lpkg_time, .Lpkg_owner, .Lpkg_group, .Lpkg_numeric
    .quad .Lpkg_mode, .Lpkg_follow, .Lpkg_cf, m_archive_tmp, .Lpkg_C, .Lpkg_dir, .Lpkg_end, g_proj_outpath + 14, 0
.endif

# name, help text, handler
.Lcmd_tab:
    .quad .Lc_install,     TEXT_HELP_INSTALL, .Lcmd_install
    .quad .Lc_remove,      -2,                .Lcmd_remove
    .quad .Lc_new,         TEXT_HELP_NEW,     .Lcmd_new
    .quad .Lc_init,        -3,                .Lcmd_init
    .quad .Lc_build,   TEXT_HELP_BUILD,   .Lcmd_build
    .quad .Lc_package, TEXT_HELP_PACKAGE, .Lcmd_package
    .quad .Lc_run,     TEXT_HELP_RUN,     .Lcmd_run
    .quad .Lc_check,   TEXT_HELP_CHECK,   .Lcmd_check
    .quad .Lc_test,    TEXT_HELP_TEST,    .Lcmd_test
    .quad .Lc_fmt,     TEXT_HELP_FMT,     .Lcmd_fmt
    .quad .Lc_lsp,     TEXT_HELP_LSP,     .Lcmd_lsp
    .quad .Lc_targets,     TEXT_HELP_TARGETS, .Lcmd_targets
    .quad .Lc_version,     TEXT_HELP_VERSION, .Lcmd_version
    .quad .Lc_help,        TEXT_HELP_HELP,    .Lcmd_help
    .quad .Lc_completions, -1,                .Lcmd_completions
    .quad 0

SEC_RODATA
.Lerr_new_usage:.asciz "error: expected a project directory and an optional template\n  usage: luma new <directory> [--template app|http|lib|mbr|uefi|kernel|embedded]\n"
.Lerr_init_usage:.asciz "error: unexpected arguments for luma init\n  usage: luma init [--template app|http|lib|mbr|uefi|kernel|embedded]\n"
.Lerr_open1:    .asciz "error: could not open source file '"
.Lerr_open2:    .asciz "'\n  help / what you can do: verify the file path exists and is readable\n"
.Lerr_wout1:    .asciz "error: failed to write output binary file '"
.Lerr_wout2:    .asciz "': "
.Lerr_wout3:    .asciz "\n  help / what you can do: verify the output directory exists and is writable, or choose another path with -o\n"
.Lewo_r_enoent: .asciz "parent directory does not exist"
.Lewo_r_eacces: .asciz "permission denied or unwritable destination"
.Lewo_r_enotdir:.asciz "a path component is not a directory"
.Lewo_r_eisdir: .asciz "output path is a directory"
.Lewo_r_etxtbsy:.asciz "file is currently being executed (text file busy)"
.Lewo_r_enospc: .asciz "no space left on device"
.Lewo_r_erofs:  .asciz "read-only file system"
.Lerr_collision1: .asciz "error: refusing to overwrite build input '"
.Lerr_collision2: .asciz "'\n  help / what you can do: choose a different output path with -o\n"
.Lerr_oom:      .asciz "fatal: mmap arena allocation failed\n"

.Lb_ok1:        .asciz "Compiled -> "
.Lb_ok2:        .asciz " ("
.Lb_ok3:        .asciz " bytes, "
.Lb_mc:         .asciz "multi-core default: "
.Lb_mc_end:     .asciz " CPUs)\n"
.Lb_sc:         .asciz "single-core mode)\n"
.Lchk_ok:       .asciz "OK: memory safety and type checks passed (0 errors)\n"
