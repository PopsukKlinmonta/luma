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
m_cc_argv:      .space (LINK_ARG_CAP + 5) * 8    # cc, object, -o, output, args, NULL
m_tmp_obj_path: .space 128
m_tmp_exe_path: .space 128
m_test_count:   .quad 0
m_build_lib:    .quad 0
m_build_obj:    .quad 0
m_is_build:     .quad 0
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
2:  mov edi, STDOUT_FD
    mov rsi, qword ptr [r14 + 8]
    call write_cstr
    xor edi, edi
    call sys_exit

.Lrun_file:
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

.Lcmd_targets:
    cmp r12, 3
    jne .Ltargets_usage
    mov rdi, qword ptr [r13 + 16]
    lea rsi, [rip + .Lc_list]
    call cstr_eq
    test eax, eax
    jz .Ltargets_usage
    mov edi, STDOUT_FD
    lea rsi, [rip + .Ltarget_list]
    call write_cstr
    xor edi, edi
    call sys_exit
.Ltargets_usage:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lhelp_targets]
    call write_cstr
    mov edi, 2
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
    mov edi, STDERR_FD
    lea rsi, [rip + .Lhelp_install]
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
    call link_with_cc
    test eax, eax
    jnz .Lexit_fail
    jmp .Lcb_done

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
    mov rdi, qword ptr [rip + m_out_file]
    mov rsi, qword ptr [rip + g_out_buf]
    mov rdx, qword ptr [rip + g_out_len]
    call write_entire_file
.if (HOST_DARWIN == 0) && (HOST_WIN64 == 0)
    # Linux can keep the old executable busy briefly after a multicore run.
    # Recheck the destination after each wait. Never unlink a running binary.
    cmp rax, -BUILD_ETXTBSY
    jne .Lcb_result
    dec ebx
    js .Lerr_write_out
    push BUILD_RETRY_NS
    push 0
    mov rdi, rsp
    xor esi, esi
    mov eax, SYS_NANOSLEEP
    syscall
    add rsp, 16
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

# --- `luma test [flags] [file.lm]` ---
.Lcmd_test:
    mov edi, 2
    call parse_common_flags
    cmp qword ptr [rip + m_build_lib], 0
    jne .Llib_not_runnable
    cmp qword ptr [rip + m_in_file], 0
    jne .Lct_run_file
    # Prefer the project's test file, falling back to src/main.lm.
    call project_load_manifest
    cmp rax, -2
    je .Lexit_fail
    test eax, eax
    js .Lct_no_proj
    call merge_proj_link_args
    lea rdi, [rip + .Ldef_test_lm]
    mov esi, O_RDONLY
    xor edx, edx
    call sys_open
    test rax, rax
    js 1f
    mov rdi, rax
    call sys_close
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
    call prepare_codegen
    test eax, eax
    jnz .Lexit_fail
    call require_runnable_target

    # Discover module-0 functions marked @test or named test_* (0 params)
    mov qword ptr [rip + m_test_count], 0
    xor r12d, r12d
.Lct_count:
    call .Lct_scan
    test rax, rax
    jz .Lct_scan_done
    inc qword ptr [rip + m_test_count]
    inc r12
    jmp .Lct_count

# Both passes walk the function table in declaration order. Advance r12
# to the next eligible function and return its record, or zero at end.
.Lct_scan_next:
    inc r12
.Lct_scan:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lct_end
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
    ret
.Lct_end:
    xor eax, eax
    ret
.Lct_scan_done:
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_run1]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, qword ptr [rip + m_test_count]; call write_u64
    mov edi, STDOUT_FD; lea rsi, [rip + .Ltst_run2]; call write_cstr

    xor r12d, r12d                          # idx
    xor r13d, r13d                          # pass count
    xor r14d, r14d                          # fail count
.Lct_exec_loop:
    call .Lct_scan
    test rax, rax
    jz .Lct_summary
    mov rbx, r12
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
    mov rdi, rbx; lea rsi, [rip + .Lf_check];  call cstr_eq; test eax, eax; jnz .Lcf_set_chk
    mov rdi, rbx; lea rsi, [rip + .Lf_stdout]; call cstr_eq; test eax, eax; jnz .Lcf_set_out
    mov rdi, rbx; lea rsi, [rip + .Lf_stdin];  call cstr_eq; test eax, eax; jnz .Lcf_set_in
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_flag1]; call write_cstr
    mov edi, STDERR_FD; mov rsi, rbx; call write_cstr
    lea rsi, [rip + .Lfmt_bad_flag]
    jmp .Lcf_usage_err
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
    lea rbx, [rip + .Ldef_main_lm]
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
    lea rsi, [rip + .Lfmt_read_err]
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
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_wout]
    call write_cstr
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
    mov rdi, rbx; lea rsi, [rip + .Lf_fast];    call cstr_eq; test eax, eax; jnz .Lpcf_fast
    cmp qword ptr [rip + m_is_build], 0
    je 2f
    mov rdi, rbx; lea rsi, [rip + .Lf_libc];    call cstr_eq; test eax, eax; jnz .Lpcf_libc
    mov rdi, rbx; lea rsi, [rip + .Lf_static];  call cstr_eq; test eax, eax; jnz .Lpcf_static
    mov rdi, rbx; lea rsi, [rip + .Lf_root]
    mov ecx, 10
    repe cmpsb
    je .Lpcf_root
    mov rdi, rbx; lea rsi, [rip + .Lf_all_targets]; call cstr_eq; test eax, eax; jnz .Lpcf_all
2:  mov rdi, rbx; lea rsi, [rip + .Lf_target];  call cstr_eq; test eax, eax; jnz .Lpcf_target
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
    je .Lpcf_link_options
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
# the one checked by check_build_output. Inspect each comma-separated option.
.Lpcf_link_options:
    lea rdi, [rbx + 4]
.Lpcf_link_item:
    cmp byte ptr [rdi], '@'; je .Lpcf_link_redirect
    cmp byte ptr [rdi], '-'; jne .Lpcf_link_scan
    cmp byte ptr [rdi + 1], 'o'; je .Lpcf_link_redirect
    lea rsi, [rip + .Lld_output]
    xor ecx, ecx
1:  mov al, byte ptr [rsi + rcx]
    test al, al; jz 2f
    cmp al, byte ptr [rdi + rcx]; jne .Lpcf_link_scan
    inc rcx
    jmp 1b
2:  mov al, byte ptr [rdi + rcx]
    test al, al; jz .Lpcf_link_redirect
    cmp al, ','; je .Lpcf_link_redirect
    cmp al, '='; je .Lpcf_link_redirect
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
    mov qword ptr [rip + g_cpu_count], rax
    cmp eax, 1; jne 2f
    mov qword ptr [rip + g_single_core], 1
    jmp .Lpcf_next
2:  mov qword ptr [rip + g_single_core], 0
    jmp .Lpcf_next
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
    lea rsi, [rsp + 16]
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
    call arena_reset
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
    call arena_release_after_sema

    # Directives and CLI overrides have now selected the final platform.
    # Only the optimizer and backend need the intermediate object target.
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

# compile_pipeline() -> runs full frontend + sema + opt + target backend
compile_pipeline:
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
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_run_nonhost]
    call write_cstr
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
    ret
.Ldrm_linked:
    lea rdi, [rip + m_tmp_exe_path]
    lea rsi, [rip + .Ltmp_exe_pref]
    mov edx, 14
    call mem_copy
    call sys_getpid                         # mem_copy returns the destination in rax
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
1:  call write_cstr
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
.Lf_mc:         .asciz "--multi-core"
.Lf_cores:      .asciz "--cores"
.Lf_tcp_spin:   .asciz "--tcp-spin"
.Lf_tcp_auto:   .asciz "auto"
.Lf_no_ovf:     .asciz "--no-overflow-checks"
.Lf_no_bnd:     .asciz "--no-bounds-checks"
.Lf_fast:       .asciz "--fast"
.Lf_target:     .asciz "--target"
.Lf_out:        .asciz "-o"
.Lf_obj:        .asciz "--obj"
.Lf_c:          .asciz "-c"
.Lf_lib:        .asciz "--lib"
.Lcc_shared:    .asciz "-shared"
.Lld_output:    .asciz "--output"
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
.Lfmt_bad_flag: .asciz "'\n  Run 'luma help fmt' for the list of flags.\n"
.Lfmt_bad_mode: .asciz "error: choose only one of --check, --stdout or --stdin\n"
.Lfmt_stdin_files: .asciz "error: luma fmt --stdin does not accept file arguments\n"
.Lfmt_read_err: .asciz "error: could not read source file: "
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
.Lerr_link_target: .asciz "error[E0501]: native linking requires a Linux x86_64 host and target\n  help / what you can do: omit linker flags for cross-builds; use named DLL imports on windows-x86_64\n"
.Lerr_link_count: .asciz "error: too many native linker arguments (maximum 4096)\n"
.Lerr_link_redirect: .asciz "error: invalid linker argument; use -o to select output and --link for file paths only\n"
.Lerr_obj_target: .asciz "error: --obj requires the x86_64 object target\n"
.Lerr_tcp_spin: .asciz "error: --tcp-spin expects auto or an integer from 0 to 128\n"
.Lerr_cores:    .asciz "error: --cores / -j expects an integer between 1 and 256\n"
.Lerr_spin_target: .asciz "error[E0501]: --tcp-spin requires a standalone Linux x86_64 executable without native linking\n"
.Lerr_lib_obj: .asciz "error: --lib cannot be combined with --obj, -c or --target obj\n"
.Lerr_lib_run: .asciz "error: --lib builds a shared library; use 'luma build --lib' instead\n"
.Ls_one:        .asciz "1"

.Lc_install:    .asciz "install"
.Lf_path:       .asciz "--path"
.Lc_new:        .asciz "new"
.Lc_build:      .asciz "build"
.Lc_run:        .asciz "run"
.Lc_check:      .asciz "check"
.Lc_test:       .asciz "test"
.Lc_fmt:        .asciz "fmt"

.Ldef_main_lm:  .asciz "src/main.lm"
.Ldef_out:      .asciz "a.out"
.Ldef_out_exe:  .asciz "a.exe"
.Ldef_out_c:    .asciz "a.c"
.Ldef_out_o:    .asciz "a.o"

.Lf_vv1:        .asciz "-vV"
.Lf_vv2:        .asciz "-Vv"
.Lf_verbose_s:  .asciz "-v"
.Lf_verbose:    .asciz "--verbose"
.Lc_help:       .asciz "help"
.Lc_version:    .asciz "version"
.Lc_targets:    .asciz "targets"
.Lc_list:       .asciz "list"
.Lhelp_targets: .asciz "Usage: luma targets list\n\nList build targets, output formats and uses.\n"
.Ltarget_list:
    .ascii "Target            Format    Use\n"
    .ascii "x86_64            ELF64     Linux\n"
    .ascii "linux-arm64       ELF64     Linux\n"
    .ascii "linux-x86         ELF32     Linux\n"
    .ascii "linux-arm32       ELF32     Linux\n"
    .ascii "riscv64           ELF64     Linux\n"
    .ascii "riscv32           ELF32     Linux\n"
    .ascii "windows-x86_64    PE32+     Windows\n"
    .ascii "windows-arm64     PE32+     Windows\n"
    .ascii "windows-x86       PE32      Windows\n"
    .ascii "windows-arm32     PE32      Windows\n"
    .ascii "macos-x86_64      Mach-O    macOS\n"
    .ascii "macos-arm64       Mach-O    macOS\n"
    .ascii "freebsd-x86_64    ELF64     FreeBSD\n"
    .ascii "freebsd-arm64     ELF64     FreeBSD\n"
    .ascii "obj               ELF64     x86-64 object\n"
    .ascii "esp32s3-c         GNU C     ESP32-S3 component for ESP-IDF (.c)\n"
    .ascii "linux-kernel-c    GNU C     freestanding component for Kbuild (.c)\n"
    .ascii "linux-kernel      ELF64     freestanding x86-64 object\n"
    .ascii "mbr               raw       x86 BIOS boot sector\n"
    .ascii "uefi              PE32+     x86-64 firmware\n"
    .ascii "uefi-arm64        PE32+     ARM64 firmware\n"
    .asciz "arm-cortex-m      UF2       Cortex-M3 (QEMU lm3s6965evb, pico alias)\n"
.Lc_lsp:        .asciz "lsp"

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

.Lhelp_text:
    .ascii "Luma is a small, memory-safe systems language with a compiler written in x86_64 assembly.\n\n"
    .ascii "Usage:\n"
    .ascii "    luma <file.lm> [flags] [--] [args...]   run a file directly\n"
    .ascii "    luma <command> [arguments]\n\n"
    .ascii "Commands:\n"
    .ascii "    new        create a new project\n"
    .ascii "    install    add a library or restore project dependencies\n"
    .ascii "    build      compile a project or file\n"
    .ascii "    package    archive a release executable (Linux x86-64 host)\n"
    .ascii "    run        compile and run a project or file\n"
    .ascii "    check      check types and memory safety only\n"
    .ascii "    test       discover and run @test / test_* functions\n"
    .ascii "    fmt        format Luma source files\n"
    .ascii "    lsp        start the built-in Language Server Protocol (stdio) server\n"
    .ascii "    targets    list supported build targets with 'luma targets list'\n"
    .ascii "    version    print the Luma version\n"
    .ascii "    help       show help for a command\n\n"
    .ascii "Options:\n"
    .ascii "    -h, --help       print help\n"
    .ascii "    -V, --version    print version info (-vV for more detail)\n\n"
    .asciz "Run 'luma help <command>' for more information on a command.\n"

.Lhelp_new:
    .ascii "Usage: luma new <name> [--template <template>]\n\n"
    .ascii "Create a new directory with luma.toml and src/main.lm. The destination must not exist.\n\n"
    .ascii "Options:\n"
    .asciz "    --template <template>    app (default), http, lib, mbr, uefi, kernel, embedded\n"

.Lhelp_install:
    .ascii "Usage: luma install NAME[@X.Y.Z]\n"
    .ascii "       luma install --path DIR\n"
    .ascii "       luma install --git URL (--tag TAG | --branch BRANCH) [--subdir DIR]\n"
    .ascii "       luma install --git URL --rev COMMIT [--subdir DIR] [--offline]\n"
    .ascii "       luma install [--locked] [--offline]\n\n"
    .ascii "Names use the luma-lang/library catalog. For example, luma install sqlite@0.1.0.\n"
    .ascii "Git URLs use HTTPS or file:///. Use --rev for a full 40-digit commit.\n"
    .ascii "Repeat an add command to update its pin in luma.toml and luma.lock.\n"
    .ascii "Run luma install to restore .luma/ and write luma.lock. Commit the lockfile.\n"
    .ascii "    --locked     require a matching lockfile and pinned sources\n"
    .asciz "    --offline    use existing checkouts without fetching\n"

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
.Lhelp_package:   .asciz "Usage: luma package [--all-targets | --target T] [build flags]\n\nBuild a desktop project in release mode and archive each executable in build/release. Requires GNU tar on Linux x86-64. Native dependencies stay external.\n"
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
.Lhelp_build:
    .ascii "Usage: luma build [options] [FILE]\n\n"
    .ascii "Compile FILE, or src/main.lm when run inside a project.\n\n"
    .ascii "Options:\n"
    .ascii "    -o <path>          output file (default: a.exe for Windows, a.out for Unix, a.o with --obj, libluma.so with --lib)\n"
    .ascii "    --obj, -c          emit relocatable ELF64 .o for linking with C/system libraries\n"
    .ascii "    --lib              build a native shared library (.so) exporting 'export \"C\"' symbols\n"
    .ascii "    --release            smaller binary; runtime errors name the function, not the line\n"
    .ascii "    --no-overflow-checks disable integer overflow traps (wrapping arithmetic; bounds checks stay on)\n"
    .ascii "    --libc glibc|musl    link with cc or musl-gcc on Linux x86-64\n"
    .ascii "    --static             link native dependencies statically\n"
    .ascii "    --sysroot=DIR        select the native linker's library root\n"
    .ascii "    --all-targets        build the project target list (Linux host, six by default)\n"
    .ascii "    --target <target>    x86_64, linux-arm64, linux-arm32, linux-x86, freebsd-x86_64, freebsd-arm64, riscv64, riscv32, arm-cortex-m, pico, macos-arm64, macos-x86_64, windows-x86_64, windows-x86, windows-arm64, windows-arm32, obj, linux-kernel, linux-kernel-c, esp32s3-c, uefi, uefi-arm64, mbr\n"
    .ascii "    --single-core        do not run loops on several cores\n"
    .ascii "    --multi-core         enable multi-core mode using host CPU count\n"
    .ascii "    --cores <N>, -j <N>  set CPU core count (1-256; 1 = single-core)\n"
    .ascii "    --tcp-spin N|auto    poll before blocking TCP reads (0-128 or auto for bursts, default 0, standalone Linux x86_64)\n"
    .asciz "    --fast               same as --release --no-overflow-checks --no-bounds-checks\n"

.Lhelp_run:
    .ascii "Usage: luma run [options] [FILE] [-- ARGS...]\n\n"
    .ascii "Compile FILE or the current project. Use -- to pass arguments verbatim.\nExample: luma run -- 8080\n"
    .ascii "`luma FILE` does the same.\n\n"
    .ascii "Options:\n"
    .ascii "    --release            same code as `luma build --release`\n"
    .ascii "    --tcp-spin N|auto    poll before blocking TCP reads (0-128 or auto for bursts, default 0, standalone Linux x86_64)\n"
    .ascii "    --no-overflow-checks disable integer overflow traps (wrapping arithmetic)\n"
    .ascii "    --single-core        do not run loops on several cores\n"
    .ascii "    --multi-core         enable multi-core mode using host CPU count\n"
    .asciz "    --cores <N>, -j <N>  set CPU core count (1-256; 1 = single-core)\n"

.Lhelp_check:
    .ascii "Usage: luma check [FILE]\n\n"
    .asciz "Check types and memory safety of FILE, or the current project, without generating code.\n"

.Lhelp_test:
    .ascii "Usage: luma test [options] [FILE]\n\n"
    .ascii "Discover and run all '@test' and 'test_*' functions in isolated processes.\n"
    .asciz "Inside a project, runs tests/basic.lm (or src/main.lm) when FILE is omitted.\n"

.Lhelp_fmt:
    .ascii "Usage: luma fmt [--check | --stdout] [FILE...]\n"
    .ascii "       luma fmt --stdin\n\n"
    .ascii "Format files in place using 4-space indentation and preserving comments.\n"
    .ascii "With no files, format src/main.lm in the current project.\n"
    .ascii "The mode flag applies to all files, regardless of its position.\n\n"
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

.Lhelp_lsp:
    .ascii "Usage: luma lsp\n\n"
    .ascii "Start the built-in Language Server Protocol (LSP 3.17) server over JSON-RPC stdio.\n\n"
    .ascii "Capabilities:\n"
    .ascii "    - Live type & memory-safety diagnostics (textDocument/publishDiagnostics)\n"
    .ascii "    - Type signature & doc hover (textDocument/hover)\n"
    .ascii "    - Go-to-definition across files (textDocument/definition)\n"
    .ascii "    - Find references in a file and its imports (textDocument/references)\n"
    .ascii "    - Document outline symbols (textDocument/documentSymbol)\n"
    .ascii "    - Code completion including '.' members (textDocument/completion)\n"
    .asciz "    - In-memory formatting via luma fmt (textDocument/formatting)\n"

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
    .quad .Lc_install, .Lhelp_install, .Lcmd_install
    .quad .Lc_new,     .Lhelp_new,     .Lcmd_new
    .quad .Lc_build,   .Lhelp_build,   .Lcmd_build
    .quad .Lc_package, .Lhelp_package, .Lcmd_package
    .quad .Lc_run,     .Lhelp_run,     .Lcmd_run
    .quad .Lc_check,   .Lhelp_check,   .Lcmd_check
    .quad .Lc_test,    .Lhelp_test,    .Lcmd_test
    .quad .Lc_fmt,     .Lhelp_fmt,     .Lcmd_fmt
    .quad .Lc_lsp,     .Lhelp_lsp,     .Lcmd_lsp
    .quad .Lc_targets, .Lhelp_targets, .Lcmd_targets
    .quad .Lc_version, .Lhelp_version, .Lcmd_version
    .quad .Lc_help,    .Lhelp_help,    .Lcmd_help
    .quad 0

SEC_RODATA
.Lerr_new_usage:.asciz "error: expected a project directory and an optional template\n  usage: luma new <directory> [--template app|http|lib|mbr|uefi|kernel|embedded]\n"
.Lerr_no_input: .asciz "error: no input file provided and no 'luma.toml' found in current directory\n  help / what you can do: pass a .lm file ('luma file.lm') or run inside a project created with 'luma new <name>'\n"
.Lerr_open1:    .asciz "error: could not open source file '"
.Lerr_open2:    .asciz "'\n  help / what you can do: verify the file path exists and is readable\n"
.Lerr_wout:     .asciz "error: failed to write output binary file\n"
.Lerr_collision1: .asciz "error: refusing to overwrite build input '"
.Lerr_collision2: .asciz "'\n  help / what you can do: choose a different output path with -o\n"
.Lerr_oom:      .asciz "fatal: mmap arena allocation failed\n"
.Lerr_run_nonhost: .asciz "error[E0501]: cannot run this target on the current host\n  help / what you can do: check the target in luma.toml or use 'luma build' to cross-compile\n"

.Lb_ok1:        .asciz "Compiled -> "
.Lb_ok2:        .asciz " ("
.Lb_ok3:        .asciz " bytes, "
.Lb_mc:         .asciz "multi-core default: "
.Lb_mc_end:     .asciz " CPUs)\n"
.Lb_sc:         .asciz "single-core mode)\n"
.Lchk_ok:       .asciz "OK: memory safety and type checks passed (0 errors)\n"
