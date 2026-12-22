# compiler/entry/main.s - Pure-ASM Luma CLI Entrypoint (_start, Zero libc)
# Supports both workflows:
#   1. Direct script mode (Python/Node style):  luma <file.lm> [--single-core]
#   2. Cargo-style project mode:                luma new | build | run | check
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.section .data
.align 8
m_cli_target:   .quad -1        # -1 = not overridden on CLI

.section .bss
.align 8
m_argc:         .quad 0
m_argv:         .quad 0
m_in_file:      .quad 0
m_out_file:     .quad 0
m_template:     .quad 0

.section .text

.global _start
_start:
    # Linux x86_64 initial stack: [rsp] = argc, [rsp+8] = argv[0], ...
    mov r12, qword ptr [rsp]                # argc
    lea r13, [rsp + 8]                      # argv
    lea r14, [r13 + r12 * 8 + 8]            # envp
    mov qword ptr [rip + m_argc], r12
    mov qword ptr [rip + m_argv], r13
    mov qword ptr [rip + g_envp], r14

    # Align stack to 16 bytes
    and rsp, -16

    # Initialize arenas and detect multi-core CPU topology (enabled by default)
    call arena_init
    test rax, rax
    js .Lfatal_oom
    call multicore_detect

    cmp r12, 2
    jb .Lshow_help_exit0

    # Check argv[1]
    mov rbx, qword ptr [r13 + 8]            # argv[1]

    mov rdi, rbx; lea rsi, [rip + .Lf_help];    call cstr_eq; test eax, eax; jnz .Lshow_help_exit0
    mov rdi, rbx; lea rsi, [rip + .Lf_h];       call cstr_eq; test eax, eax; jnz .Lshow_help_exit0
    mov rdi, rbx; lea rsi, [rip + .Lf_ver];     call cstr_eq; test eax, eax; jnz .Lshow_version
    mov rdi, rbx; lea rsi, [rip + .Lf_v];       call cstr_eq; test eax, eax; jnz .Lshow_version
    mov rdi, rbx; lea rsi, [rip + .Lc_new];     call cstr_eq; test eax, eax; jnz .Lcmd_new
    mov rdi, rbx; lea rsi, [rip + .Lc_build];   call cstr_eq; test eax, eax; jnz .Lcmd_build
    mov rdi, rbx; lea rsi, [rip + .Lc_run];     call cstr_eq; test eax, eax; jnz .Lcmd_run
    mov rdi, rbx; lea rsi, [rip + .Lc_check];   call cstr_eq; test eax, eax; jnz .Lcmd_check

    # Direct Python/Node-style execution: `luma <file.lm> [flags]`
    mov edi, 1
    call parse_common_flags
    cmp qword ptr [rip + m_in_file], 0
    je .Lshow_help_exit1
    call do_run_mode
    mov edi, eax
    call sys_exit

# --- `luma --help` ---
.Lshow_help_exit0:
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lhelp_text]
    call write_cstr
    xor edi, edi
    call sys_exit

.Lshow_help_exit1:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lhelp_text]
    call write_cstr
    mov edi, 1
    call sys_exit

# --- `luma --version` ---
.Lshow_version:
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lver_p0]
    call write_cstr
    mov edi, STDOUT_FD
    lea rsi, [rip + g_luma_version_str]
    call write_cstr
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lver_pe]
    call write_cstr
    mov edi, STDOUT_FD
    lea rsi, [rip + g_luma_edition_str]
    call write_cstr
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lver_p1]
    call write_cstr
    mov edi, STDOUT_FD
    mov rsi, qword ptr [rip + g_cpu_count]
    call write_u64
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lver_p2]
    call write_cstr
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
    call compile_pipeline
    test eax, eax
    jnz .Lexit_fail

    # Determine output file mode (0755 for ELF, 0644 for flat MBR)
    mov ecx, 0755
    cmp qword ptr [rip + g_target], TARGET_MBR
    jne .Lcb_write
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

.Lpcf_loop:
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_done
    mov rbx, qword ptr [r13 + r12 * 8]

    mov rdi, rbx; lea rsi, [rip + .Lf_release]; call cstr_eq; test eax, eax; jnz .Lpcf_rel
    mov rdi, rbx; lea rsi, [rip + .Lf_sc];      call cstr_eq; test eax, eax; jnz .Lpcf_sc
    mov rdi, rbx; lea rsi, [rip + .Lf_target];  call cstr_eq; test eax, eax; jnz .Lpcf_target
    mov rdi, rbx; lea rsi, [rip + .Lf_out];     call cstr_eq; test eax, eax; jnz .Lpcf_out
    mov rdi, rbx; lea rsi, [rip + .Lf_j];       call cstr_eq; test eax, eax; jnz .Lpcf_j

    # Positional input file
    mov qword ptr [rip + m_in_file], rbx
    jmp .Lpcf_next

.Lpcf_rel:
    mov qword ptr [rip + g_release], 1
    jmp .Lpcf_next
.Lpcf_sc:
    mov qword ptr [rip + g_single_core], 1
    jmp .Lpcf_next
.Lpcf_j:
    inc r12
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_done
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
    jae .Lpcf_done
    mov rdi, qword ptr [r13 + r12 * 8]
    call target_parse_cstr
    mov qword ptr [rip + m_cli_target], rax
    jmp .Lpcf_next
.Lpcf_out:
    inc r12
    cmp r12, qword ptr [rip + m_argc]
    jae .Lpcf_done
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

# resolve_input_only() -> sets m_in_file (from luma.toml project if omitted)
resolve_input_only:
    cmp qword ptr [rip + m_in_file], 0
    jne .Lrio_ok
    call project_load_manifest
    cmp rax, -2
    je .Lrio_ver_err
    test eax, eax
    js .Lrio_no_proj
    lea rax, [rip + .Ldef_main_lm]
    mov qword ptr [rip + m_in_file], rax
.Lrio_ok:
    xor eax, eax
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
    mov qword ptr [rip + g_src_path], rdi
    mov rsi, qword ptr [rip + g_src_buf]
    mov edx, SRC_BUF_CAP - 1
    call read_entire_file
    test rax, rax
    js .Lrfs_open_err
    mov qword ptr [rip + g_src_len], rax

    call lexer_run
    test rax, rax
    jnz .Lrfs_err

    call parser_run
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
    call compile_pipeline
    test eax, eax
    jnz .Ldrm_err
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je .Ldrm_exec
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
.Ldrm_err:
    mov eax, 1
    ret

.section .rodata
.Lf_help:       .asciz "--help"
.Lf_h:          .asciz "-h"
.Lf_ver:        .asciz "--version"
.Lf_v:          .asciz "-V"
.Lf_release:    .asciz "--release"
.Lf_sc:         .asciz "--single-core"
.Lf_target:     .asciz "--target"
.Lf_out:        .asciz "-o"
.Lf_j:          .asciz "-j"
.Lf_template:   .asciz "--template"
.Ls_one:        .asciz "1"

.Lc_new:        .asciz "new"
.Lc_build:      .asciz "build"
.Lc_run:        .asciz "run"
.Lc_check:      .asciz "check"

.Ldef_main_lm:  .asciz "src/main.lm"
.Ldef_out:      .asciz "a.out"

.Lver_p0:       .asciz "luma "
.Lver_pe:       .asciz " (edition "
.Lver_p1:       .asciz ", pure x86_64 ASM compiler, zero libc, default multi-core: "
.Lver_p2:       .asciz " logical CPUs)\n"

.Lhelp_text:
    .asciz "Luma — Low-level, pure-ASM, memory-safe programming language (run `luma --version` for the version)\n\nUSAGE:\n  luma <file.lm> [--single-core]                         Run a Luma file directly (Python/Node style)\n  luma new <name> [--template app|lib|mbr|uefi|kernel|embedded]\n                                                         Create a Cargo-style project\n  luma build [--release] [--target T] [--single-core] [-o OUT] [FILE]\n                                                         Compile project or file to native binary\n  luma run [--release] [--single-core] [FILE]            Compile and execute immediately\n  luma check [FILE]                                      Run type & memory-safety verification only\n  luma --version | --help                                Show version or help\n\nTARGETS:\n  x86_64 (default Linux ELF64), mbr (512-byte 16-bit Real Mode),\n  uefi, linux-kernel, arm-cortex-m (pico), riscv32, riscv64, xtensa (esp32)\n"

.Lerr_new_usage:.asciz "error: missing project name\n  usage: luma new <project-name> [--template app|lib|mbr|uefi|kernel|embedded]\n"
.Lerr_no_input: .asciz "error: no input file provided and no 'luma.toml' found in current directory\n  help / what you can do: pass a .lm file ('luma file.lm') or run inside a project created with 'luma new <name>'\n"
.Lerr_open1:    .asciz "error: could not open source file '"
.Lerr_open2:    .asciz "'\n  help / what you can do: verify the file path exists and is readable\n"
.Lerr_wout:     .asciz "error: failed to write output binary file\n"
.Lerr_oom:      .asciz "fatal: mmap arena allocation failed\n"
.Lerr_run_nonhost: .asciz "error[E0501]: cannot directly execute non-host bare-metal target on Linux\n  caused by: target produces bare-metal machine code (e.g. 16-bit MBR) rather than a Linux ELF64 binary\n  help / what you can do: use 'luma build --target mbr -o boot.bin' and boot it with QEMU\n"

.Lb_ok1:        .asciz "Compiled -> "
.Lb_ok2:        .asciz " ("
.Lb_ok3:        .asciz " bytes, "
.Lb_mc:         .asciz "multi-core default: "
.Lb_mc_end:     .asciz " CPUs)\n"
.Lb_sc:         .asciz "single-core mode)\n"
.Lchk_ok:       .asciz "OK: memory safety and type checks passed (0 errors)\n"
