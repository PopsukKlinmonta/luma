# compiler/project/project.s - Cargo-Style Project Scaffolding & luma.toml
# Implements:
#   luma new <name> [--template app|http|lib|mbr|uefi|kernel|embedded]
#   project_read_manifest() -> extracts project name and target from luma.toml
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_BSS
.p2align 3
.global g_proj_name
g_proj_name:    .space 256
.global g_proj_outpath
g_proj_outpath: .space 512
.global g_proj_link_count
g_proj_link_count: .quad 0
.global g_proj_link_args
g_proj_link_args:  .space LINK_ARG_CAP * 8
p_link_pool:    .space 32768
p_link_pool_len:.quad 0
.global g_proj_desktops
g_proj_desktops: .quad 0
p_path_tmp:     .space 512
.global p_toml_buf
p_toml_buf:     .space 65536

SEC_TEXT

# make_subpath_dir(rdi=base, rsi=suffix)
make_subpath_dir:
    push rbx
    lea rbx, [rip + p_path_tmp]
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, rbx
    call cstr_concat
    mov rdi, rbx
    mov esi, 0755
    call sys_mkdir
    pop rbx
    ret

# write_subpath_file(rdi=base, rsi=suffix, rdx=content_cstr)
write_subpath_file:
    push rbx
    push r12
    mov r12, rdx            # content
    lea rbx, [rip + p_path_tmp]
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, rbx
    call cstr_concat
    mov rdi, r12
    call cstr_len
    mov rdi, rbx
    mov rsi, r12
    mov rdx, rax
    mov ecx, 0644
    call write_entire_file
    pop r12
    pop rbx
    ret

# toml_append(rsi=a_cstr, rdx=b_cstr): appends a + b to p_toml_buf
toml_append:
    push rsi
    push rdx
    lea rdi, [rip + p_toml_buf]
    call cstr_len
    pop rdx
    pop rsi
    lea rdi, [rip + p_toml_buf]
    add rdi, rax
    jmp cstr_concat

# project_new(rdi=directory, rsi=template or NULL) -> 0 ok, 1 I/O error, 2 usage
.global project_new
project_new:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov r12, rdi            # project directory
    mov r13, rsi            # template name (may be NULL -> "app")
    test r13, r13
    jnz .Lpn_template
    lea r13, [rip + .Ltpl_app]

.Lpn_template:
    # Select the template before creating anything.
    mov rdi, r13; lea rsi, [rip + .Ltpl_mbr];      call cstr_eq; test eax, eax; jnz .Lpn_t_mbr
    mov rdi, r13; lea rsi, [rip + .Ltpl_uefi];     call cstr_eq; test eax, eax; jnz .Lpn_t_uefi
    mov rdi, r13; lea rsi, [rip + .Ltpl_kernel];   call cstr_eq; test eax, eax; jnz .Lpn_t_kernel
    mov rdi, r13; lea rsi, [rip + .Ltpl_embedded]; call cstr_eq; test eax, eax; jnz .Lpn_t_emb
    mov rdi, r13; lea rsi, [rip + .Ltpl_http];     call cstr_eq; test eax, eax; jnz .Lpn_t_http
    mov rdi, r13; lea rsi, [rip + .Ltpl_lib];      call cstr_eq; test eax, eax; jnz .Lpn_t_lib
    mov rdi, r13; lea rsi, [rip + .Ltpl_app];      call cstr_eq; test eax, eax; jz .Lpn_bad_template

    lea r14, [rip + .Lsrc_app]
    jmp .Lpn_host
.Lpn_t_http:
    lea r14, [rip + .Lsrc_http]
    jmp .Lpn_host

.Lpn_t_mbr:
    lea r14, [rip + .Lsrc_mbr]
    lea rbx, [rip + .Ltn_mbr]
    jmp .Lpn_write_files
.Lpn_t_uefi:
    lea r14, [rip + .Lsrc_uefi]
    lea rbx, [rip + .Ltn_uefi]
    jmp .Lpn_write_files
.Lpn_t_kernel:
    lea r14, [rip + .Lsrc_kernel]
    lea rbx, [rip + .Ltn_kernel]
    jmp .Lpn_write_files
.Lpn_t_emb:
    lea r14, [rip + .Lsrc_emb]
    lea rbx, [rip + .Ltn_arm]
    jmp .Lpn_write_files
.Lpn_t_lib:
    lea r14, [rip + .Lsrc_lib]
.Lpn_host:
    call project_host_target_str
    test rax, rax
    jz .Lpn_bad_host
    mov rbx, rax

.Lpn_write_files:
    # Use only the final directory component in the manifest and output name.
    mov rdi, r12
    call cstr_len
    cmp rax, 512 - 16                       # p_path_tmp minus "/libs/README.md" and NUL
    ja .Lpn_bad_path
    lea rsi, [r12 + rax]
1:  cmp rsi, r12
    je .Lpn_bad_path
    cmp byte ptr [rsi - 1], '/'; je 2f
    .if HOST_WIN64
        cmp byte ptr [rsi - 1], 92; je 2f
    .endif
    jmp 3f
2:  dec rsi
    jmp 1b
3:  mov rdx, rsi
4:  cmp rsi, r12; je 5f
    mov al, byte ptr [rsi - 1]
    cmp al, '/'; je 5f
    .if HOST_WIN64
        cmp al, 92; je 5f
    .else
        cmp al, 92; je .Lpn_bad_path
    .endif
    cmp al, '"'; je .Lpn_bad_path
    cmp al, 32; jb .Lpn_bad_path
    dec rsi
    jmp 4b
5:  sub rdx, rsi
    cmp rdx, 240; ja .Lpn_bad_path          # same limit as project_load_manifest
    lea rdi, [rip + g_proj_name]
    mov byte ptr [rdi + rdx], 0
    call mem_copy

    # An existing destination must never reach the truncating file writes.
    mov rdi, r12
    mov esi, 0755
    call sys_mkdir
    test eax, eax; jnz .Lpn_root_error

    mov rdi, r12; lea rsi, [rip + .Ld_src];     call make_subpath_dir
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Ld_libs];    call make_subpath_dir
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Ld_tests];   call make_subpath_dir
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Ld_build];   call make_subpath_dir
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Ld_debug];   call make_subpath_dir
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Ld_release]; call make_subpath_dir
    test eax, eax; jnz .Lpn_sub_error

    # Build luma.toml content dynamically in p_toml_buf with project name & target
    lea rdi, [rip + p_toml_buf]
    lea rsi, [rip + .Ltoml_p1]
    lea rdx, [rip + g_proj_name]
    call cstr_concat

    lea rsi, [rip + .Ltoml_p2a]
    lea rdx, [rip + g_luma_edition_str]
    call toml_append
    lea rsi, [rip + .Ltoml_p2b]
    lea rdx, [rip + g_luma_version_str]
    call toml_append
    lea rsi, [rip + .Ltoml_p2c]
    mov rdx, rbx
    call toml_append
    lea rsi, [rip + .Ltoml_p3]
    lea rdx, [rip + .Lempty_t]
    call toml_append

    lea rax, [rip + .Lsrc_http]
    cmp r14, rax
    lea rsi, [rip + .Ltoml_http]
    je 2f
    lea rax, [rip + .Lsrc_lib]
    cmp r14, rax
    jne 1f
    lea rsi, [rip + .Ltoml_lib]
2:  lea rdx, [rip + .Lempty_t]
    call toml_append
1:  mov rdi, r12; lea rsi, [rip + .Lf_toml];   lea rdx, [rip + p_toml_buf]; call write_subpath_file
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Lf_main];   mov rdx, r14;                call write_subpath_file
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Lf_ignore]; lea rdx, [rip + .Lgi_body];  call write_subpath_file
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Lf_libs_r]; lea rdx, [rip + .Llibs_body];call write_subpath_file
    test eax, eax; jnz .Lpn_sub_error
    lea rax, [rip + .Lsrc_http]
    cmp r14, rax
    lea rdx, [rip + .Ltest_body]
    lea rax, [rip + .Ltest_http]
    cmove rdx, rax
    mov rdi, r12; lea rsi, [rip + .Lf_test]; call write_subpath_file
    test eax, eax; jnz .Lpn_sub_error

    # Print friendly summary
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_ok1]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, r12;              call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_ok2]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, r13;              call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_ok3]; call write_cstr
    lea rax, [rip + .Lsrc_http]
    cmp r14, rax
    jne 1f
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_http]; call write_cstr
1:

    xor eax, eax
.Lpn_return:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
.Lpn_bad_host:
    lea rsi, [rip + .Lpn_host_err]
    jmp .Lpn_usage
.Lpn_bad_template:
    lea rsi, [rip + .Lpn_template_err]
    jmp .Lpn_usage
.Lpn_bad_path:
    lea rsi, [rip + .Lpn_path_err]
.Lpn_usage:
    mov edi, STDERR_FD; call write_cstr
    mov eax, 2
    jmp .Lpn_return
.Lpn_root_error:
    mov edi, STDERR_FD; lea rsi, [rip + .Lpn_create_err]; call write_cstr
    mov rsi, r12
    jmp .Lpn_io_error
.Lpn_sub_error:
    mov edi, STDERR_FD; lea rsi, [rip + .Lpn_partial_err]; call write_cstr
    lea rsi, [rip + p_path_tmp]
.Lpn_io_error:
    mov edi, STDERR_FD; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lpn_nl]; call write_cstr
    mov eax, 1
    jmp .Lpn_return

# project_load_manifest() -> reads ./luma.toml, populates g_proj_name (default "app")
# and updates g_target if target = "..." is set. Returns 0 on success, -1 for
# an unreadable manifest and -2 after printing a diagnostic.
.equ PLM_ROOT,    0
.equ PLM_PACKAGE, 1
.equ PLM_BUILD,   2
.equ PLM_NATIVE,  3
.equ PLM_OTHER,   4
.global project_load_manifest
project_load_manifest:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    # Default name "app"
    mov qword ptr [rip + g_proj_link_count], 0
    mov qword ptr [rip + p_link_pool_len], 0
    mov r14d, PLM_ROOT
    mov qword ptr [rip + g_proj_desktops], 0
    lea rdi, [rip + g_proj_name]
    lea rsi, [rip + .Ltpl_app]
    lea rdx, [rip + .Lempty_t]
    call cstr_concat

    lea rdi, [rip + g_manifest_path]
    lea rsi, [rip + p_toml_buf]
    mov edx, 65535
    call read_entire_file
    test rax, rax
    js .Lplm_err
    mov r12, rax            # len
    lea rbx, [rip + p_toml_buf]
    xor r13d, r13d          # scan offset

.Lplm_scan:
    call .Lplm_space
    cmp r13, r12; jae .Lplm_ok
    cmp al, '['; je .Lplm_section
    cmp r14d, PLM_OTHER; je .Lplm_skip_line
    call .Lplm_key
    jc .Lplm_skip_line
    cmp r14d, PLM_NATIVE; je .Lplm_native
    cmp r14d, PLM_BUILD; je .Lplm_build
    # Accept the original top-level scalars as well as the generated
    # [package] and [build] tables. Ignore identically named tool settings.
    lea rdx, [rip + .Lk_name]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_parse_name
    lea rdx, [rip + .Lk_luma_ver]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_parse_luma_ver
    cmp r14d, PLM_ROOT; jne .Lplm_skip_line
.Lplm_build:
    lea rdx, [rip + .Lk_target]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_parse_target
    cmp r14d, PLM_BUILD; jne .Lplm_skip_line
    lea rdx, [rip + .Lk_desktops]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_build_key
    jmp .Lplm_skip_line

.Lplm_section:
    mov r14d, PLM_OTHER
    inc r13
    call .Lplm_space
    call .Lplm_key
    jc .Lplm_skip_line
    lea rdx, [rip + .Lk_sec_build]
    call slice_eq_cstr
    mov r14d, PLM_BUILD
    test eax, eax; jnz .Lplm_section_end
    lea rdx, [rip + .Lk_sec_package]
    call slice_eq_cstr
    mov r14d, PLM_PACKAGE
    test eax, eax; jnz .Lplm_section_end
    lea rdx, [rip + .Lk_sec_native]
    call slice_eq_cstr
    mov r14d, PLM_NATIVE
    test eax, eax; jnz .Lplm_section_end
    mov r14d, PLM_OTHER
    jmp .Lplm_skip_line
.Lplm_section_end:
    call .Lplm_space
    cmp al, ']'; jne .Lplm_bad_field
    inc r13
    jmp .Lplm_trailing

.Lplm_native:
    lea rdx, [rip + .Lk_libs]
    call slice_eq_cstr
    test eax, eax; jz 1f
    mov edi, 108                            # 'l' -> "-l<name>"
    jmp 2f
1:  lea rdx, [rip + .Lk_paths]
    call slice_eq_cstr
    test eax, eax; jz .Lplm_skip_line
    mov edi, 76                             # 'L' -> "-L<dir>"
2:  call .Lplm_space
    cmp al, '='; jne .Lplm_bad_field
    call .Lplm_parse_str_list
    test eax, eax; js .Lplm_link_error
    jmp .Lplm_skip_line

# [build] targets = ["x86_64", "linux-arm64", ...]. Parse the full
# line before any child can start. The single-target default stays intact.
.Lplm_build_key:
    call .Lplm_space
    cmp al, '='; jne .Lplm_bad_targets
    cmp qword ptr [rip + g_proj_desktops], 0; jne .Lplm_bad_targets
    inc r13
    call .Lplm_space
    cmp al, '['; jne .Lplm_bad_targets
.Lplm_next_target:
    inc r13
    call .Lplm_space
    cmp al, ']'; je .Lplm_end_targets
    call .Lplm_string
    jc .Lplm_bad_targets
    call target_parse_slice
    lea rdx, [rip + project_targets]
2:  cmp qword ptr [rdx + 8], 0; je .Lplm_bad_targets
    cmp rax, qword ptr [rdx]; je 3f
    add rdx, 16
    jmp 2b
3:  bts qword ptr [rip + g_proj_desktops], rax
    jc .Lplm_bad_targets
    call .Lplm_space
    cmp al, ','; je .Lplm_next_target
    cmp al, ']'; jne .Lplm_bad_targets
.Lplm_end_targets:
    cmp qword ptr [rip + g_proj_desktops], 0; je .Lplm_bad_targets
    inc r13
    call .Lplm_space
    cmp r13, r12; jae .Lplm_ok
    cmp al, 10; je .Lplm_skip_line
    cmp al, '#'; je .Lplm_skip_line
.Lplm_bad_targets:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lbad_desktops]
    jmp .Lplm_error
.Lplm_bad_field:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lbad_field]
.Lplm_error:
    call write_cstr
    mov rax, -2
    jmp .Lplm_ret

.Lplm_space:
    xor eax, eax
1:  cmp r13, r12; jae 3f
    mov al, byte ptr [rbx + r13]
    cmp al, ' '; je 2f
    cmp al, 9; je 2f
    cmp al, 13; jne 3f
2:  inc r13
    jmp 1b
3:  ret

.Lplm_skip_line:
    cmp r13, r12
    jae .Lplm_ok
    cmp byte ptr [rbx + r13], 10        # '\n'
    je .Lplm_nl
    inc r13
    jmp .Lplm_skip_line
.Lplm_nl:
    inc r13
    jmp .Lplm_scan

# Read a bare or quoted key. Use whole slices so that target, targets
# and targets_extra remain separate keys. A dot is part of a table path.
# The string and key readers return (rdi, rsi) and advance r13, or set CF.
.Lplm_key:
    cmp r13, r12; jae .Lplm_no_value
    mov al, byte ptr [rbx + r13]
    cmp al, '"'; je .Lplm_string
    cmp al, 39; je .Lplm_string
    lea rdi, [rbx + r13]
1:  cmp r13, r12; jae 3f
    movzx eax, byte ptr [rbx + r13]
    cmp al, '.'; je 2f
    cmp al, '_'; je 2f
    cmp al, '-'; je 2f
    lea edx, [rax - '0']
    cmp edx, 9; jbe 2f
    or al, 32
    sub al, 'a'
    cmp al, 25; ja 3f
2:  inc r13
    jmp 1b
3:  lea rsi, [rbx + r13]
    sub rsi, rdi
    test rsi, rsi; jz .Lplm_no_value
    ret

.Lplm_scalar:
    call .Lplm_space
    cmp al, '='; jne .Lplm_no_value
    inc r13
    call .Lplm_space
.Lplm_string:
    cmp al, '"'; je 1f
    cmp al, 39; jne .Lplm_no_value
1:  mov cl, al
    inc r13
    lea rdi, [rbx + r13]
2:  cmp r13, r12; jae .Lplm_no_value
    mov al, byte ptr [rbx + r13]
    cmp al, 32; jb .Lplm_no_value       # includes LF and embedded NULs
    cmp al, cl; je 3f
    inc r13
    jmp 2b
3:  lea rsi, [rbx + r13]
    sub rsi, rdi
    inc r13
    ret
.Lplm_no_value:
    stc
    ret

.Lplm_parse_name:
    call .Lplm_scalar
    jc .Lplm_bad_field
    cmp rsi, 240; ja .Lplm_bad_field
    mov rcx, rsi
    mov rsi, rdi
    lea rdi, [rip + g_proj_name]
    rep movsb
    mov byte ptr [rdi], 0
    jmp .Lplm_trailing

.Lplm_parse_target:
    call .Lplm_scalar
    jc .Lplm_bad_field
    call target_parse_slice
    cmp eax, -1; je .Lplm_skip_line
    mov qword ptr [rip + g_target], rax
.Lplm_trailing:
    call .Lplm_space
    cmp r13, r12; jae .Lplm_ok
    cmp al, 10; je .Lplm_skip_line
    cmp al, '#'; je .Lplm_skip_line
    jmp .Lplm_bad_field

.Lplm_parse_luma_ver:
    call .Lplm_scalar
    jc .Lplm_bad_field
    push rdi
    push rsi
    call version_check_min
    pop rsi
    pop rdi
    test eax, eax
    jz .Lplm_trailing
    # Compiler too old for luma.toml requirement -> E0502
    push rdi
    push rsi
    mov edi, STDERR_FD; lea rsi, [rip + .Lver_err1]; call write_cstr
    pop rdx
    pop rsi
    mov edi, STDERR_FD; call sys_write
    mov edi, STDERR_FD; lea rsi, [rip + .Lver_err2]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + g_luma_version_str]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lver_err3]; call write_cstr
    mov rax, -2
    jmp .Lplm_ret

.Lplm_link_error:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lnative_overflow]
    call write_cstr
    mov rax, -2
    jmp .Lplm_ret
.Lplm_ok:
    mov rdi, r12
    call pkg_project
    jmp .Lplm_ret
.Lplm_err:
    mov rax, -1
.Lplm_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# .Lplm_parse_str_list(edi=flag_char 'l' or 'L'): scans ["a", "b"] on current line in rbx+r13..r12
.Lplm_parse_str_list:
    push r14
    push r15
    mov r14d, edi                           # flag char ('l' or 'L')
1:  cmp r13, r12; jae 9f
    movzx eax, byte ptr [rbx + r13]
    cmp eax, 10; je 9f                      # '\n'
    cmp eax, 91; je 2f                      # '['
    inc r13
    jmp 1b
2:  inc r13                                 # past '['
3:  cmp r13, r12; jae 9f
    movzx eax, byte ptr [rbx + r13]
    cmp eax, 10; je 9f
    cmp eax, 93; je 9f                      # ']'
    cmp eax, 34; je 4f                      # '"'
    inc r13
    jmp 3b
4:  inc r13                                 # start of quoted item
    mov r15, r13
5:  cmp r13, r12; jae 9f
    movzx eax, byte ptr [rbx + r13]
    cmp eax, 10; je 9f
    cmp eax, 34; je 6f                      # closing '"'
    inc r13
    jmp 5b
6:  mov rcx, r13
    sub rcx, r15                            # item len
    inc r13                                 # past closing '"'
    test rcx, rcx; jz 3b
    mov rax, qword ptr [rip + g_proj_link_count]
    cmp rax, LINK_ARG_CAP; jae 8f
    mov rdx, qword ptr [rip + p_link_pool_len]
    lea r8, [rdx + rcx + 3]                 # "-l" or "-L" plus NUL
    cmp r8, 32768; ja 8f
    lea r9, [rip + p_link_pool]
    add r9, rdx
    mov byte ptr [r9], 45                   # '-'
    mov byte ptr [r9 + 1], r14b             # 'l' or 'L'
    push rcx; push rax; push r9; push rdx
    lea rdi, [r9 + 2]
    lea rsi, [rbx + r15]
    mov rdx, rcx
    call mem_copy
    pop rdx; pop r9; pop rax; pop rcx
    mov byte ptr [r9 + rcx + 2], 0
    lea r8, [rdx + rcx + 3]
    mov qword ptr [rip + p_link_pool_len], r8
    lea r8, [rip + g_proj_link_args]
    mov qword ptr [r8 + rax * 8], r9
    inc rax
    mov qword ptr [rip + g_proj_link_count], rax
    jmp 3b
8:  mov eax, -1
    jmp 10f
9:  xor eax, eax
10: pop r15
    pop r14
    ret

# project_prepare_outpath(edi=build shared library) -> ensures build/debug or build/release exists,
# writes output binary path into g_proj_outpath, returns ptr in rax.
.global project_prepare_outpath
project_prepare_outpath:
    push rdi
    lea rdi, [rip + .Ldir_build]
    mov esi, 0755
    call sys_mkdir

    cmp qword ptr [rip + g_release], 0
    jne .Lppo_rel
    lea rdi, [rip + .Ldir_b_dbg]
    mov esi, 0755
    call sys_mkdir
    lea rdi, [rip + g_proj_outpath]
    lea rsi, [rip + .Lpref_dbg]
    lea rdx, [rip + g_proj_name]
    call cstr_concat
    jmp .Lppo_ext

.Lppo_rel:
    lea rdi, [rip + .Ldir_b_rel]
    mov esi, 0755
    call sys_mkdir
    lea rdi, [rip + g_proj_outpath]
    lea rsi, [rip + .Lpref_rel]
    lea rdx, [rip + g_proj_name]
    call cstr_concat

.Lppo_ext:
    pop rax
    test eax, eax
    jnz .Lppo_so
    cmp qword ptr [rip + g_target], TARGET_MBR
    je .Lppo_bin
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lppo_efi
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lppo_efi
    call target_is_windows
    test eax, eax
    jnz .Lppo_exe
    cmp qword ptr [rip + g_target], TARGET_ARM_CM
    je .Lppo_uf2
    cmp qword ptr [rip + g_target], TARGET_ESP32S3_C
    je .Lppo_c
    cmp qword ptr [rip + g_target], TARGET_KERNEL_C
    je .Lppo_c
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lppo_obj
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lppo_obj
    jmp .Lppo_ret
.Lppo_bin:
    lea rsi, [rip + .Lext_bin]
    jmp .Lppo_append_ext
.Lppo_efi:
    lea rsi, [rip + .Lext_efi]
    jmp .Lppo_append_ext
.Lppo_exe:
    lea rsi, [rip + .Lext_exe]
    jmp .Lppo_append_ext
.Lppo_uf2:
    lea rsi, [rip + .Lext_uf2]
    jmp .Lppo_append_ext
.Lppo_so:
    lea rsi, [rip + .Lext_so]
    jmp .Lppo_append_ext
.Lppo_c:
    lea rsi, [rip + .Lext_c]
    jmp .Lppo_append_ext
.Lppo_obj:
    lea rsi, [rip + .Lext_obj]
.Lppo_append_ext:
    push rsi
    lea rdi, [rip + g_proj_outpath]
    call cstr_len
    lea rdi, [rip + g_proj_outpath]
    add rdi, rax
    pop rsi
    lea rdx, [rip + .Lempty_t]
    call cstr_concat

.Lppo_ret:
    lea rax, [rip + g_proj_outpath]
    ret

# project_host_target_str() -> rax (cstr target name for current host)
project_host_target_str:
    call sys_default_target
    cmp eax, TARGET_MACOS_ARM64
    je 1f
    cmp eax, TARGET_MACOS_X64
    je 2f
    cmp eax, TARGET_WINDOWS_X64
    je 3f
    cmp eax, TARGET_FREEBSD_X64
    je 4f
    cmp eax, TARGET_FREEBSD_ARM64
    je 5f
    cmp eax, TARGET_LINUX_ARM64
    je 6f
    cmp eax, TARGET_X86_64
    je 7f
    xor eax, eax
    ret
6:  lea rax, [rip + .Ltn_linux_arm64]
    ret
7:  lea rax, [rip + .Ltn_x64]
    ret
1:  lea rax, [rip + .Ltn_mac_arm]
    ret
2:  lea rax, [rip + .Ltn_mac_x64]
    ret
3:  lea rax, [rip + .Ltn_win_x64]
    ret
4:  lea rax, [rip + .Ltn_fbsd_x64]
    ret
5:  lea rax, [rip + .Ltn_fbsd_arm]
    ret

SEC_RODATA
.Ltpl_app:      .asciz "app"
.Ltpl_http:     .asciz "http"
.Ltpl_lib:      .asciz "lib"
.Ltpl_mbr:      .asciz "mbr"
.Ltpl_uefi:     .asciz "uefi"
.Ltpl_kernel:   .asciz "kernel"
.Ltpl_embedded: .asciz "embedded"

.Ltn_linux_arm64: .asciz "linux-arm64"
.Ltn_x64:       .asciz "x86_64"
.Ltn_win_x64:   .asciz "windows-x86_64"
.Ltn_mac_x64:   .asciz "macos-x86_64"
.Ltn_mac_arm:   .asciz "macos-arm64"
.Ltn_fbsd_x64:  .asciz "freebsd-x86_64"
.Ltn_fbsd_arm:  .asciz "freebsd-arm64"
.Ltn_mbr:       .asciz "mbr"
.Ltn_uefi:      .asciz "uefi"
.Ltn_kernel:    .asciz "linux-kernel"
.Ltn_arm:       .asciz "arm-cortex-m"

.Ld_src:        .asciz "/src"
.Ld_libs:       .asciz "/libs"
.Ld_tests:      .asciz "/tests"
.Ld_build:      .asciz "/build"
.Ld_debug:      .asciz "/build/debug"
.Ld_release:    .asciz "/build/release"

.Lf_toml:       .asciz "/luma.toml"
.Lf_main:       .asciz "/src/main.lm"
.Lf_ignore:     .asciz "/.gitignore"
.Lf_libs_r:     .asciz "/libs/README.md"
.Lf_test:       .asciz "/tests/basic.lm"

.global g_manifest_path
g_manifest_path: .asciz "luma.toml"
.Lk_name:       .asciz "name"
.Lk_target:     .asciz "target"
.Lk_luma_ver:   .asciz "luma_version"
.Lk_sec_package: .asciz "package"
.Lk_sec_build:  .asciz "build"
.Lbad_field:    .asciz "error: invalid project field in luma.toml (expected a table or a quoted value, name up to 240 bytes)\n"
.Lk_desktops: .asciz "targets"
.Lbad_desktops: .asciz "error: [build] targets must be a nonempty list of distinct Linux, Windows or macOS targets on one line\n"
.Lk_sec_native: .asciz "dependencies.native"
.Lnative_overflow: .asciz "error: too many native linker arguments in luma.toml (maximum 4096)\n"
.Lk_libs:       .asciz "libs"
.Lk_paths:      .asciz "paths"
.Lver_err1:     .asciz "error[E0502]: luma.toml requires a newer Luma compiler (>= "
.Lver_err2:     .asciz "), but installed compiler is "
.Lver_err3:     .asciz "\n  caused by: 'luma_version' in luma.toml exceeds the current compiler version\n  help / what you can do: upgrade Luma or lower 'luma_version' in luma.toml if compatible\n"
.Ldir_build:    .asciz "build"
.Ldir_b_dbg:    .asciz "build/debug"
.Ldir_b_rel:    .asciz "build/release"
.Lpref_dbg:     .asciz "build/debug/"
.Lpref_rel:     .asciz "build/release/"
.Lext_bin:      .asciz ".bin"
.Lext_efi:      .asciz ".efi"
.Lext_exe:      .asciz ".exe"
.Lext_so:       .asciz ".so"
.Lext_uf2:      .asciz ".uf2"
.Lext_c:        .asciz ".c"
.Lext_obj:      .asciz ".o"
.Lempty_t:      .asciz ""

.Ltoml_p1:      .asciz "[package]\nname = \""
.Ltoml_p2a:     .asciz "\"\nversion = \"0.1.0\"\nedition = \""
.Ltoml_p2b:     .asciz "\"\nluma_version = \""
.Ltoml_p2c:     .asciz "\"\n\n[build]\ntarget = \""
.Ltoml_http:
    .ascii "\n"
    .ascii "[dependencies]\n"
    .asciz "http = { git = \"https://github.com/luma-lang/library.git\", rev = \"c477367ec1f24f26df2045b4d1c638a113005454\", subdir = \"network/http\" }\n"
.Ltoml_lib:     .asciz "\n[lib]\nentry = \"src/main.lm\"\n"
.Ltoml_p3:      .asciz "\"\nmulticore = true\n\n# [dependencies.native]\n# libs = [\"m\"]\n# paths = [\"./libs\"]\n"

.Lgi_body:      .asciz "build/\n.luma/\n*.o\n*.bin\n*.efi\n*.uf2\n"
.Llibs_body:    .asciz "# Native & Luma Libraries\nPlace C/Rust shared or static libraries (.so, .dll, .a) or local Luma modules here.\n"
.Ltest_body:    .asciz "@test\nfunction test_basic() {\n    const expected = 42;\n    assert(expected == 20 + 22);\n}\n"

.Lsrc_http:
    .ascii "import { serve, text, json, notFound } from \"http\";\n"
    .ascii "import * as os from \"os\";\n"
    .ascii "\n"
    .ascii "const code = serve(8080, (req) => {\n"
    .ascii "    if (req.path == \"/\") { return text(\"Hello, Luma!\\n\"); }\n"
    .ascii "    if (req.path == \"/health\") { return json(\"{\\\"ok\\\":true}\\n\"); }\n"
    .ascii "    if (req.method == \"POST\" && req.path == \"/echo\") { return text(req.body); }\n"
    .ascii "    return notFound();\n"
    .ascii "});\n"
    .ascii "println(\"Could not serve on 127.0.0.1:8080. Check the port and try again.\");\n"
    .asciz "os.exit(code);\n"

.Ltest_http:
    .ascii "import { serve, text } from \"http\";\n"
    .ascii "\n"
    .ascii "@test\n"
    .ascii "function test_invalid_port() {\n"
    .ascii "    assert(serve(0, (req) => text(req.path)) == 2);\n"
    .asciz "}\n"

.Lsrc_app:      .asciz "// Safe & fast Luma application (multi-core enabled by default)\nfunction add(a: i64, b: i64): i64 {\n    return a + b;\n}\n\nfunction main() {\n    const result = add(20, 22);\n    println(\"Hello from Luma!\");\n    println(result);\n}\n"
.Lsrc_lib:      .asciz "// Luma library template (C ABI exportable)\nexport \"C\" function lumaAdd(a: i64, b: i64): i64 {\n    return a + b;\n}\n\nfunction main() {\n    println(lumaAdd(10, 32));\n}\n"
.Lsrc_mbr:      .asciz "@target(\"mbr\")\n@singleCore\n\n// 512-byte 16-bit Real Mode BIOS Master Boot Record\nfunction main() {\n    println(\"Booted Luma MBR!\");\n}\n"
.Lsrc_uefi:     .asciz "@target(\"uefi\")\n@singleCore\n\n// UEFI PE32+ Application Skeleton\nfunction main() {\n    println(\"Hello UEFI from Luma!\");\n}\n"
.Lsrc_kernel:   .asciz "@target(\"linux-kernel\")\n@singleCore\n\n// Freestanding OS / Linux Kernel Module Skeleton\nfunction main() {\n    const ok = 1;\n}\n"
.Lsrc_emb:      .asciz "@target(\"arm-cortex-m\")\n@singleCore\n\n// Cortex-M3 UART demo for QEMU lm3s6965evb. Do not flash to a Pico.\nfunction main() {\n    println(\"Hello ARM Cortex-M from Luma!\");\n}\n"

.Lpn_http:
    .ascii "In the new directory, run luma install and then luma run.\n"
    .asciz "Try curl http://127.0.0.1:8080/health in another terminal.\n"
.Lpn_ok1:       .asciz "Created Luma project '"
.Lpn_host_err: .asciz "error: no default project target for this host\n"
.Lpn_template_err: .asciz "error: unknown template; choose app, http, lib, mbr, uefi, kernel or embedded\n"
.Lpn_path_err: .asciz "error: invalid project directory or project name too long\n"
.Lpn_create_err: .asciz "error: cannot create project directory (choose a new path under an existing directory): "
.Lpn_partial_err: .asciz "error: incomplete project; could not create: "
.Lpn_nl:       .asciz "\n"
.Lpn_ok2:       .asciz "' (template: "
.Lpn_ok3:       .asciz ")\n  src/main.lm\n  luma.toml\n  libs/\n  tests/\n  build/{debug,release}/\n"
