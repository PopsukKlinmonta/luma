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
.global g_proj_lib_entry
g_proj_lib_entry: .space 512
.global g_proj_outpath
g_proj_outpath: .space 512
.global g_proj_link_count
g_proj_link_count: .quad 0
.global g_proj_link_args
g_proj_link_args:  .space LINK_ARG_CAP * 8
p_link_pool:    .space 73728
p_link_pool_len:.quad 0
p_has_default_target: .quad 0
p_default_target: .quad 0
p_manifest_name_len: .quad 0
p_seen_fields:      .quad 0
p_last_key_ptr:     .quad 0
p_last_key_len:     .quad 0
.global g_proj_root_prefix
g_proj_root_prefix: .space 256
p_root_prefix_len:  .quad 0
p_manifest_found:   .space 272
p_stat_cur:         .space 16
p_stat_next:        .space 16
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

# ensure_subpath_dir(rdi=base, rsi=suffix) -> eax (0 ok or already exists, 1 error)
ensure_subpath_dir:
    push rbx
    lea rbx, [rip + p_path_tmp]
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, rbx
    call cstr_concat
    mov rdi, rbx
    mov esi, 0755
    call sys_mkdir
    test rax, rax
    jz 1f
    sub rsp, 16
    mov rdi, rbx
    mov rsi, rsp
    call sys_stat_dev_ino
    add rsp, 16
    test rax, rax
    js 2f
1:  xor eax, eax
    pop rbx
    ret
2:  mov eax, 1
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

# write_subpath_file_if_missing(rdi=base, rsi=suffix, rdx=content_cstr) -> rax (0 ok/exists, <0 err)
write_subpath_file_if_missing:
    push rbx
    push r12
    sub rsp, 24             # 16-byte stat buf + 8-byte alignment
    mov r12, rdx            # content
    lea rbx, [rip + p_path_tmp]
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, rbx
    call cstr_concat
    mov rdi, rbx
    mov rsi, rsp
    call sys_stat_dev_ino
    test rax, rax
    jns 1f
    mov rdi, r12
    call cstr_len
    mov rdi, rbx
    mov rsi, r12
    mov rdx, rax
    mov ecx, 0644
    call write_entire_file
    jmp 2f
1:  xor eax, eax
2:  add rsp, 24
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

# project_init(rdi=template or NULL) -> 0 ok, 1 I/O error, 2 usage
.global project_init
project_init:
    mov rsi, rdi
    lea rdi, [rip + .Ldot_dir]
    mov edx, 1
    jmp .Lpn_entry

# project_new(rdi=directory, rsi=template or NULL) -> 0 ok, 1 I/O error, 2 usage
.global project_new
project_new:
    xor edx, edx
.Lpn_entry:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    mov r12, rdi            # project directory ("." when init)
    mov r13, rsi            # template name (may be NULL -> "app")
    mov r15d, edx           # 0 = project_new, 1 = project_init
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

    mov r14d, TEXT_NEW_APP
    jmp .Lpn_host
.Lpn_t_http:
    mov r14d, TEXT_NEW_HTTP
    jmp .Lpn_host

.Lpn_t_mbr:
    mov r14d, TEXT_NEW_MBR
    lea rbx, [rip + .Ltn_mbr]
    jmp .Lpn_write_files
.Lpn_t_uefi:
    mov r14d, TEXT_NEW_UEFI
    lea rbx, [rip + .Ltn_uefi]
    jmp .Lpn_write_files
.Lpn_t_kernel:
    mov r14d, TEXT_NEW_KERNEL
    lea rbx, [rip + .Ltn_kernel]
    jmp .Lpn_write_files
.Lpn_t_emb:
    mov r14d, TEXT_NEW_EMBEDDED
    lea rbx, [rip + .Ltn_arm]
    jmp .Lpn_write_files
.Lpn_t_lib:
    mov r14d, TEXT_NEW_LIB
.Lpn_host:
    xor ebx, ebx                            # app/http/lib do not pin host target (#295)

.Lpn_write_files:
    test r15d, r15d
    jnz .Lpn_init_prep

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
    jmp .Lpn_build_toml

.Lpn_init_prep:
    # Refuse to overwrite an existing project manifest or main entry point.
    sub rsp, 16
    lea rdi, [rip + g_manifest_path]
    mov rsi, rsp
    call sys_stat_dev_ino
    test rax, rax
    js 1f
    add rsp, 16
    jmp .Lpn_init_exists
1:  lea rdi, [rip + .Ldef_entry_rel]
    mov rsi, rsp
    call sys_stat_dev_ino
    add rsp, 16
    test rax, rax
    jns .Lpn_init_exists

    lea rdi, [rip + g_proj_name]
    lea rsi, [rip + .Lpi_default_name]
    lea rdx, [rip + .Lempty_t]
    call cstr_concat

    mov rdi, r12; lea rsi, [rip + .Ld_src];     call ensure_subpath_dir
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Ld_libs];    call ensure_subpath_dir
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Ld_tests];   call ensure_subpath_dir
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Ld_build];   call ensure_subpath_dir
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Ld_debug];   call ensure_subpath_dir
    test eax, eax; jnz .Lpn_sub_error
    mov rdi, r12; lea rsi, [rip + .Ld_release]; call ensure_subpath_dir
    test eax, eax; jnz .Lpn_sub_error

.Lpn_build_toml:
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
    test rbx, rbx
    jz .Lpn_toml_host_comment
    lea rsi, [rip + .Ltoml_p2c]
    mov rdx, rbx
    call toml_append
    jmp .Lpn_toml_after_target
.Lpn_toml_host_comment:
    call project_host_target_str
    mov rdx, rax
    lea rsi, [rip + .Ltoml_p2c_host]
    call toml_append
.Lpn_toml_after_target:
    lea rsi, [rip + .Ltoml_p3]
    lea rdx, [rip + .Lempty_t]
    call toml_append

    cmp r14d, TEXT_NEW_HTTP
    lea rsi, [rip + .Ltoml_http]
    je 2f
    cmp r14d, TEXT_NEW_LIB
    jne 1f
    lea rsi, [rip + .Ltoml_lib]
2:  lea rdx, [rip + .Lempty_t]
    call toml_append
1:  mov rdi, r12; lea rsi, [rip + .Lf_toml];   lea rdx, [rip + p_toml_buf]; call write_subpath_file
    test eax, eax; jnz .Lpn_sub_error
    mov edi, r14d; call text_get; mov rdx, rax
    mov rdi, r12; lea rsi, [rip + .Lf_main];   call write_subpath_file
    test eax, eax; jnz .Lpn_sub_error
    test r15d, r15d
    jnz .Lpn_init_extras
    mov rdi, r12; lea rsi, [rip + .Lf_ignore]; lea rdx, [rip + .Lgi_body];  call write_subpath_file
    test eax, eax; jnz .Lpn_sub_error
    mov edi, TEXT_NEW_LIBS; call text_get; mov rdx, rax
    mov rdi, r12; lea rsi, [rip + .Lf_libs_r]; call write_subpath_file
    test eax, eax; jnz .Lpn_sub_error
    cmp r14d, TEXT_NEW_HTTP
    mov edi, TEXT_NEW_TEST
    mov eax, TEXT_NEW_HTTP_TEST
    cmove edi, eax
    call text_get; mov rdx, rax
    mov rdi, r12; lea rsi, [rip + .Lf_test]; call write_subpath_file
    test eax, eax; jnz .Lpn_sub_error

    # Print friendly summary
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_ok1]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, r12;              call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_ok2]; call write_cstr
    jmp .Lpn_print_tail

.Lpn_init_extras:
    mov rdi, r12; lea rsi, [rip + .Lf_ignore]; lea rdx, [rip + .Lgi_body];  call write_subpath_file_if_missing
    test eax, eax; jnz .Lpn_sub_error
    mov edi, TEXT_NEW_LIBS; call text_get; mov rdx, rax
    mov rdi, r12; lea rsi, [rip + .Lf_libs_r]; call write_subpath_file_if_missing
    test eax, eax; jnz .Lpn_sub_error
    cmp r14d, TEXT_NEW_HTTP
    mov edi, TEXT_NEW_TEST
    mov eax, TEXT_NEW_HTTP_TEST
    cmove edi, eax
    call text_get; mov rdx, rax
    mov rdi, r12; lea rsi, [rip + .Lf_test]; call write_subpath_file_if_missing
    test eax, eax; jnz .Lpn_sub_error

    mov edi, STDOUT_FD; lea rsi, [rip + .Lpi_ok1]; call write_cstr

.Lpn_print_tail:
    mov edi, STDOUT_FD; mov rsi, r13;              call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_ok3]; call write_cstr
    cmp r14d, TEXT_NEW_HTTP
    jne 1f
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_http]; call write_cstr
1:

    xor eax, eax
.Lpn_return:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
.Lpn_init_exists:
    mov edi, STDERR_FD; lea rsi, [rip + .Lpi_exists_err]; call write_cstr
    mov eax, 1
    jmp .Lpn_return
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
.equ PLM_LIB,     5
.global project_load_manifest
project_load_manifest:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    # Default name "app", empty [lib] entry
    mov qword ptr [rip + g_proj_link_count], 0
    mov qword ptr [rip + p_link_pool_len], 0
    mov qword ptr [rip + p_has_default_target], 0
    mov qword ptr [rip + p_manifest_name_len], 0
    mov qword ptr [rip + p_seen_fields], 0
    mov qword ptr [rip + p_last_key_ptr], 0
    mov qword ptr [rip + p_last_key_len], 0
    mov byte ptr [rip + g_proj_lib_entry], 0
    mov byte ptr [rip + g_proj_root_prefix], 0
    mov qword ptr [rip + p_root_prefix_len], 0
    mov r14d, PLM_ROOT
    mov qword ptr [rip + g_proj_desktops], 0
    lea rdi, [rip + g_proj_name]
    lea rsi, [rip + .Ltpl_app]
    lea rdx, [rip + .Lempty_t]
    call cstr_concat

    # Search for luma.toml in the current directory and parent directories up to root (#578).
    lea rdi, [rip + .Ldot_dir]
    lea rsi, [rip + p_stat_cur]
    call sys_stat_dev_ino
    mov r12, rax                            # >= 0 if "." stat succeeded

.Lplm_find:
    lea rdi, [rip + p_manifest_found]
    lea rsi, [rip + g_proj_root_prefix]
    lea rdx, [rip + g_manifest_path]
    call cstr_concat

    lea rdi, [rip + p_manifest_found]
    lea rsi, [rip + p_stat_next]
    call sys_stat_dev_ino
    test rax, rax
    jns .Lplm_found

    test r12, r12
    js .Lplm_err
    mov rax, qword ptr [rip + p_root_prefix_len]
    cmp rax, 192                            # max 64 parent levels * 3 ("../")
    jae .Lplm_err
    lea rdi, [rip + g_proj_root_prefix]
    add rdi, rax
    mov byte ptr [rdi], '.'
    mov byte ptr [rdi + 1], '.'
    mov byte ptr [rdi + 2], 0               # no trailing '/' for cross-platform stat
    lea rdi, [rip + g_proj_root_prefix]
    lea rsi, [rip + p_stat_next]
    call sys_stat_dev_ino
    test rax, rax
    js .Lplm_err
    mov rax, qword ptr [rip + p_stat_cur]
    cmp rax, qword ptr [rip + p_stat_next]
    jne .Lplm_step_up
    mov rax, qword ptr [rip + p_stat_cur + 8]
    cmp rax, qword ptr [rip + p_stat_next + 8]
    je .Lplm_err
.Lplm_step_up:
    mov rax, qword ptr [rip + p_stat_next]
    mov qword ptr [rip + p_stat_cur], rax
    mov rax, qword ptr [rip + p_stat_next + 8]
    mov qword ptr [rip + p_stat_cur + 8], rax
    mov rax, qword ptr [rip + p_root_prefix_len]
    lea rdi, [rip + g_proj_root_prefix]
    add rdi, rax
    mov byte ptr [rdi + 2], '/'
    mov byte ptr [rdi + 3], 0
    add rax, 3
    mov qword ptr [rip + p_root_prefix_len], rax
    jmp .Lplm_find

.Lplm_found:
    lea rdi, [rip + p_manifest_found]
    lea rsi, [rip + p_toml_buf]
    mov edx, 65535
    call read_entire_file
    test rax, rax
    js .Lplm_err
    mov r12, rax            # len
    lea rbx, [rip + p_toml_buf]
    xor r13d, r13d          # scan offset
    cmp r12, 3
    jb .Lplm_scan
    cmp byte ptr [rbx], 0xef; jne .Lplm_scan
    cmp byte ptr [rbx + 1], 0xbb; jne .Lplm_scan
    cmp byte ptr [rbx + 2], 0xbf; jne .Lplm_scan
    mov r13d, 3

.Lplm_scan:
    mov qword ptr [rip + p_last_key_len], 0
    call .Lplm_space
    cmp r13, r12; jae .Lplm_ok
    cmp al, 10; je .Lplm_nl
    cmp al, '#'; je .Lplm_skip_line
    cmp al, '['; je .Lplm_section
    cmp r14d, PLM_OTHER; je .Lplm_skip_line
    call .Lplm_key
    jc .Lplm_warn_line
    mov qword ptr [rip + p_last_key_ptr], rdi
    mov qword ptr [rip + p_last_key_len], rsi
    cmp r14d, PLM_NATIVE; je .Lplm_native
    cmp r14d, PLM_BUILD; je .Lplm_build
    cmp r14d, PLM_LIB; je .Lplm_lib
    # Accept the original top-level scalars as well as the generated
    # [package] and [build] tables. Ignore identically named tool settings.
    lea rdx, [rip + .Lk_name]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_parse_name
    lea rdx, [rip + .Lk_luma_ver]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_parse_luma_ver
    lea rdx, [rip + .Lk_edition]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_parse_edition
    lea rdx, [rip + .Lk_version]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_skip_line
    lea rdx, [rip + .Lk_license]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_skip_line
    lea rdx, [rip + .Lk_description]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_skip_line
    lea rdx, [rip + .Lk_authors]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_skip_line
    cmp r14d, PLM_ROOT; jne .Lplm_warn_key
.Lplm_build:
    lea rdx, [rip + .Lk_target]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_parse_target
    lea rdx, [rip + .Lk_multicore]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_parse_multicore
    cmp r14d, PLM_BUILD; jne .Lplm_warn_key
    lea rdx, [rip + .Lk_desktops]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_build_key
    jmp .Lplm_warn_key

.Lplm_section:
    mov r14d, PLM_OTHER
    inc r13
    call .Lplm_space
    call .Lplm_key
    jc .Lplm_bad_field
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
    lea rdx, [rip + .Lk_sec_lib]
    call slice_eq_cstr
    mov r14d, PLM_LIB
    test eax, eax; jnz .Lplm_section_end
    mov r14d, PLM_OTHER
    lea rdx, [rip + .Lk_sec_deps]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_section_end
    lea rdx, [rip + .Lk_sec_tool]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_section_end
    cmp rsi, 5; jb .Lplm_warn_table
    cmp dword ptr [rdi], 0x6C6F6F74         # "tool"
    jne .Lplm_warn_table
    cmp byte ptr [rdi + 4], '.'
    je .Lplm_section_end
.Lplm_warn_table:
    push rdi
    push rsi
    mov edi, STDERR_FD; lea rsi, [rip + .Lwarn_table1]; call write_cstr
    pop rdx
    pop rsi
    mov edi, STDERR_FD; call sys_write
    mov edi, STDERR_FD; lea rsi, [rip + .Lwarn_end]; call write_cstr
    jmp .Lplm_skip_line
.Lplm_warn_key:
    push rdi
    push rsi
    mov edi, STDERR_FD; lea rsi, [rip + .Lwarn_key1]; call write_cstr
    pop rdx
    pop rsi
    mov edi, STDERR_FD; call sys_write
    mov edi, STDERR_FD; lea rsi, [rip + .Lwarn_end]; call write_cstr
    jmp .Lplm_skip_line
.Lplm_warn_line:
    mov edi, STDERR_FD; lea rsi, [rip + .Lwarn_line]; call write_cstr
    jmp .Lplm_skip_line

.Lplm_lib:
    lea rdx, [rip + .Lk_entry]
    call slice_eq_cstr
    test eax, eax; jz .Lplm_warn_key
    mov rax, qword ptr [rip + p_seen_fields]
    test eax, 8
    jnz .Lplm_dup_key
    or eax, 8
    mov qword ptr [rip + p_seen_fields], rax
    call .Lplm_scalar
    jc .Lplm_bad_field
    test rsi, rsi; jz .Lplm_bad_field
    mov r8, rdi
    mov r9, rsi
    xor r10d, r10d
    mov rax, qword ptr [rip + p_root_prefix_len]
    test rax, rax; jz 1f
    call .Lplm_is_abs
    test eax, eax; jnz 1f
    mov r10, qword ptr [rip + p_root_prefix_len]
1:  lea rax, [r9 + r10]
    cmp rax, 511; ja .Lplm_bad_field
    lea rdi, [rip + g_proj_lib_entry]
    test r10, r10; jz 2f
    lea rsi, [rip + g_proj_root_prefix]
    mov rcx, r10
    rep movsb
2:  mov rsi, r8
    mov rcx, r9
    rep movsb
    mov byte ptr [rdi], 0
    jmp .Lplm_trailing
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
    test eax, eax; jz .Lplm_warn_key
    mov edi, 76                             # 'L' -> "-L<dir>"
2:  call .Lplm_space
    cmp al, '='; jne .Lplm_bad_field
    inc r13
    call .Lplm_parse_str_list
    cmp eax, -1; je .Lplm_link_error
    cmp eax, -2; je .Lplm_bad_list
    cmp eax, -3; je .Lplm_pool_error
    jmp .Lplm_trailing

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
    call .Lplm_print_loc
    mov edi, STDERR_FD
    lea rsi, [rip + .Lbad_desktops]
    jmp .Lplm_error
.Lplm_dup_key:
    call .Lplm_print_loc
    mov edi, STDERR_FD; lea rsi, [rip + .Ldup_key1]; call write_cstr
    mov edi, STDERR_FD
    mov rsi, qword ptr [rip + p_last_key_ptr]
    mov rdx, qword ptr [rip + p_last_key_len]
    call sys_write
    mov edi, STDERR_FD; lea rsi, [rip + .Ldup_key2]; call write_cstr
    mov rax, -2
    jmp .Lplm_ret
.Lplm_bad_field:
    call .Lplm_print_loc
    mov rax, qword ptr [rip + p_last_key_len]
    test rax, rax
    jz .Lplm_bad_field_nokey
    mov edi, STDERR_FD; lea rsi, [rip + .Lbad_field_k1]; call write_cstr
    mov edi, STDERR_FD
    mov rsi, qword ptr [rip + p_last_key_ptr]
    mov rdx, qword ptr [rip + p_last_key_len]
    call sys_write
    mov edi, STDERR_FD; lea rsi, [rip + .Lbad_field_k2]; call write_cstr
    mov rax, -2
    jmp .Lplm_ret
.Lplm_bad_field_nokey:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lbad_field]
.Lplm_error:
    call write_cstr
    mov rax, -2
    jmp .Lplm_ret
.Lplm_bad_name:
    call .Lplm_print_loc
    mov edi, STDERR_FD
    lea rsi, [rip + .Lbad_name]
    jmp .Lplm_error

# .Lplm_print_loc(): prints "error: <manifest>:<line>: " to STDERR_FD (#590).
# Uses rbx (p_toml_buf), r12 (buf len), r13 (current offset); preserves all callee-saved regs.
.Lplm_print_loc:
    push r15
    xor ecx, ecx
    mov r15d, 1
1:  cmp rcx, r13; jae 2f
    cmp rcx, r12; jae 2f
    cmp byte ptr [rbx + rcx], 10
    jne 3f
    inc r15
3:  inc rcx
    jmp 1b
2:  mov edi, STDERR_FD; lea rsi, [rip + .Lerr_pfx]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + p_manifest_found]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_colon]; call write_cstr
    mov edi, STDERR_FD; mov rsi, r15; call write_u64
    mov edi, STDERR_FD; lea rsi, [rip + .Lerr_sep]; call write_cstr
    pop r15
    ret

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
    mov rax, qword ptr [rip + p_seen_fields]
    test eax, 1
    jnz .Lplm_dup_key
    or eax, 1
    mov qword ptr [rip + p_seen_fields], rax
    call .Lplm_scalar
    jc .Lplm_bad_name
    test rsi, rsi; jz .Lplm_bad_name
    cmp rsi, 240; ja .Lplm_bad_name
    # Reject ".", "..", path separators, ':', and control characters in package name
    cmp rsi, 1
    jne 1f
    cmp byte ptr [rdi], '.'
    je .Lplm_bad_name
    jmp 2f
1:  cmp rsi, 2
    jne 2f
    cmp byte ptr [rdi], '.'
    jne 2f
    cmp byte ptr [rdi + 1], '.'
    je .Lplm_bad_name
2:  xor ecx, ecx
3:  cmp rcx, rsi
    jae 4f
    movzx eax, byte ptr [rdi + rcx]
    cmp al, 0x20
    jb .Lplm_bad_name
    cmp al, 0x7f
    je .Lplm_bad_name
    cmp al, '/'
    je .Lplm_bad_name
    cmp al, 92
    je .Lplm_bad_name
    cmp al, ':'
    je .Lplm_bad_name
    inc rcx
    jmp 3b
4:  mov rcx, rsi
    mov rsi, rdi
    lea rdi, [rip + g_proj_name]
    rep movsb
    mov byte ptr [rdi], 0
    jmp .Lplm_trailing

.Lplm_parse_target:
    mov rax, qword ptr [rip + p_seen_fields]
    test eax, 2
    jnz .Lplm_dup_key
    or eax, 2
    mov qword ptr [rip + p_seen_fields], rax
    call .Lplm_scalar
    jc .Lplm_bad_field
    push rdi
    push rsi
    call target_parse_slice
    pop rsi
    pop rdi
    cmp eax, -1; je .Lplm_bad_target
    mov qword ptr [rip + g_target], rax
.Lplm_trailing:
    call .Lplm_space
    cmp r13, r12; jae .Lplm_ok
    cmp al, 10; je .Lplm_skip_line
    cmp al, '#'; je .Lplm_skip_line
    jmp .Lplm_bad_field

.Lplm_bad_target:
    push rdi
    push rsi
    call .Lplm_print_loc
    mov edi, STDERR_FD; lea rsi, [rip + .Lbad_target1]; call write_cstr
    pop rdx
    pop rsi
    mov edi, STDERR_FD; call sys_write
    mov edi, STDERR_FD; lea rsi, [rip + .Lbad_target2]; call write_cstr
    mov rax, -2
    jmp .Lplm_ret

.Lplm_parse_edition:
    call .Lplm_scalar
    jc .Lplm_bad_edition
    lea rdx, [rip + .Led_2026]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_trailing
    lea rdx, [rip + .Led_2027]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_trailing
.Lplm_bad_edition:
    call .Lplm_print_loc
    mov edi, STDERR_FD
    lea rsi, [rip + .Lbad_edition]
    jmp .Lplm_error

.Lplm_parse_multicore:
    call .Lplm_space
    cmp al, '='; jne .Lplm_bad_field
    inc r13
    call .Lplm_space
    cmp al, '"'; je .Lplm_bad_field
    cmp al, 39; je .Lplm_bad_field
    call .Lplm_key
    jc .Lplm_bad_field
    lea rdx, [rip + .Lk_true]
    call slice_eq_cstr
    test eax, eax; jnz .Lplm_trailing
    lea rdx, [rip + .Lk_false]
    call slice_eq_cstr
    test eax, eax; jz .Lplm_bad_field
    mov qword ptr [rip + g_single_core], 1
    jmp .Lplm_trailing

.Lplm_parse_luma_ver:
    mov rax, qword ptr [rip + p_seen_fields]
    test eax, 4
    jnz .Lplm_dup_key
    or eax, 4
    mov qword ptr [rip + p_seen_fields], rax
    call .Lplm_scalar
    jc .Lplm_bad_field
    push rdi
    push rsi
    call version_check_min
    pop rsi
    pop rdi
    test eax, eax
    jz .Lplm_trailing
    cmp eax, -2
    je .Lplm_bad_luma_ver
    # Compiler too old for luma.toml requirement -> E0502
    push rdi
    push rsi
    mov edi, STDERR_FD; lea rsi, [rip + .Lver_err1]; call write_cstr
    pop rdx
    pop rsi
    mov edi, STDERR_FD; call sys_write
    mov edi, STDERR_FD; lea rsi, [rip + .Lver_err2]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + g_luma_version_str]; call write_cstr
    mov edi, TEXT_ERR_LUMA_VERSION; call text_err
    mov rax, -2
    jmp .Lplm_ret

.Lplm_bad_luma_ver:
    push rdi
    push rsi
    call .Lplm_print_loc
    mov edi, STDERR_FD; lea rsi, [rip + .Lver_bad1]; call write_cstr
    pop rdx
    pop rsi
    mov edi, STDERR_FD; call sys_write
    mov edi, STDERR_FD; lea rsi, [rip + .Lver_bad2]; call write_cstr
    mov rax, -2
    jmp .Lplm_ret

.Lplm_link_error:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lnative_overflow]
    jmp .Lplm_error
.Lplm_bad_list:
    call .Lplm_print_loc
    mov edi, STDERR_FD
    lea rsi, [rip + .Lnative_bad_list]
    jmp .Lplm_error
.Lplm_pool_error:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lnative_pool_full]
    jmp .Lplm_error
.Lplm_ok:
    mov qword ptr [rip + p_has_default_target], 1
    mov rax, qword ptr [rip + g_target]
    mov qword ptr [rip + p_default_target], rax
    lea rdi, [rip + g_proj_name]
    call cstr_len
    mov qword ptr [rip + p_manifest_name_len], rax
    cmp qword ptr [rip + p_root_prefix_len], 0
    je .Lplm_ok_cwd
    cmp byte ptr [rip + g_proj_lib_entry], 0
    jne .Lplm_ok_parent_pkg
    lea rdi, [rip + g_proj_lib_entry]
    lea rsi, [rip + g_proj_root_prefix]
    lea rdx, [rip + .Ldef_entry_rel]
    call cstr_concat
.Lplm_ok_parent_pkg:
    call pkg_reset
    xor eax, eax
    jmp .Lplm_ret
.Lplm_ok_cwd:
    mov rdi, r12
    call pkg_project
    jmp .Lplm_ret
.Lplm_err:
    mov byte ptr [rip + g_proj_root_prefix], 0
    mov qword ptr [rip + p_root_prefix_len], 0
    mov rax, -1
.Lplm_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# project_read_manifest_target(rdi=manifest_path_cstr) -> rax (target_id or -1 if none/unreadable)
# Quiet helper for LSP (#110): reads [build] or root target without side effects or stderr output.
.global project_read_manifest_target
project_read_manifest_target:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r15, -1                             # result target_id
    lea rsi, [rip + p_toml_buf]
    mov edx, 65535
    call read_entire_file
    test rax, rax
    js .Lprmt_done
    mov r12, rax
    lea rbx, [rip + p_toml_buf]
    xor r13d, r13d
    mov r14d, PLM_ROOT

.Lprmt_scan:
    call .Lplm_space
    cmp r13, r12; jae .Lprmt_done
    cmp al, '['; je .Lprmt_sec
    cmp r14d, PLM_BUILD; je .Lprmt_key
    cmp r14d, PLM_ROOT; jne .Lprmt_skip
.Lprmt_key:
    call .Lplm_key
    jc .Lprmt_skip
    lea rdx, [rip + .Lk_target]
    call slice_eq_cstr
    test eax, eax; jz .Lprmt_skip
    call .Lplm_scalar
    jc .Lprmt_skip
    call target_parse_slice
    cmp eax, -1; je .Lprmt_skip
    mov r15, rax
    jmp .Lprmt_skip
.Lprmt_sec:
    mov r14d, PLM_OTHER
    inc r13
    call .Lplm_space
    call .Lplm_key
    jc .Lprmt_skip
    lea rdx, [rip + .Lk_sec_build]
    call slice_eq_cstr
    test eax, eax; jz .Lprmt_skip
    call .Lplm_space
    cmp al, ']'; jne .Lprmt_skip
    mov r14d, PLM_BUILD
.Lprmt_skip:
    cmp r13, r12; jae .Lprmt_done
    cmp byte ptr [rbx + r13], 10
    je 1f
    inc r13
    jmp .Lprmt_skip
1:  inc r13
    jmp .Lprmt_scan
.Lprmt_done:
    mov rax, r15
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# .Lplm_is_abs(rdi=ptr, rsi=len) -> eax=1 if absolute path, 0 if relative.
# Preserves rdi, rsi, rcx, rdx, r8-r15.
.Lplm_is_abs:
    xor eax, eax
    test rsi, rsi
    jz 1f
    cmp byte ptr [rdi], '/'
    je 2f
    cmp byte ptr [rdi], 92
    je 2f
    cmp rsi, 2
    jb 1f
    cmp byte ptr [rdi + 1], ':'
    jne 1f
2:  mov eax, 1
1:  ret

# .Lplm_ws_nl: skips spaces, tabs, CR, LF, and '# ... \n' comments inside multi-line arrays.
.Lplm_ws_nl:
    xor eax, eax
1:  cmp r13, r12; jae 4f
    mov al, byte ptr [rbx + r13]
    cmp al, ' '; je 2f
    cmp al, 9; je 2f
    cmp al, 13; je 2f
    cmp al, 10; je 2f
    cmp al, '#'; jne 4f
3:  inc r13
    cmp r13, r12; jae 4f
    cmp byte ptr [rbx + r13], 10
    jne 3b
2:  inc r13
    jmp 1b
4:  ret

# .Lplm_parse_str_list(edi=flag_char 'l' or 'L'): parses a TOML string array
# (single- or multi-line, single or double quotes) starting right after '='.
# Returns 0 ok, -1 too many args, -2 malformed list, -3 text pool full.
.Lplm_parse_str_list:
    push r14
    push r15
    mov r14d, edi                           # flag char ('l' or 'L')
    call .Lplm_space
    cmp r13, r12; jae .Lpsl_bad
    cmp al, 91; jne .Lpsl_bad               # '['
    inc r13                                 # past '['
.Lpsl_next:
    call .Lplm_ws_nl
    cmp r13, r12; jae .Lpsl_bad
    cmp al, 93; je .Lpsl_end                # ']'
    call .Lplm_string                       # reads "..." or '...' -> (rdi, rsi)
    jc .Lpsl_bad
    test rsi, rsi; jz .Lpsl_after
    mov rcx, rsi                            # item len
    mov r15, rdi                            # item ptr
    xor r10d, r10d                          # optional project root prefix len for relative -L
    cmp r14d, 76                            # 'L'
    jne .Lpsl_store
    mov rax, qword ptr [rip + p_root_prefix_len]
    test rax, rax; jz .Lpsl_store
    call .Lplm_is_abs
    test eax, eax; jnz .Lpsl_store
    mov r10, qword ptr [rip + p_root_prefix_len]
.Lpsl_store:
    mov rax, qword ptr [rip + g_proj_link_count]
    cmp rax, LINK_ARG_CAP; jae .Lpsl_cap
    mov rdx, qword ptr [rip + p_link_pool_len]
    lea r8, [rdx + rcx + 3]                 # "-l" or "-L" plus NUL
    add r8, r10
    cmp r8, 73728; ja .Lpsl_pool
    lea r9, [rip + p_link_pool]
    add r9, rdx
    mov byte ptr [r9], 45                   # '-'
    mov byte ptr [r9 + 1], r14b             # 'l' or 'L'
    push rcx; push rax; push r9; push rdx; push r10
    test r10, r10; jz .Lpsl_copy_item
    lea rdi, [r9 + 2]
    lea rsi, [rip + g_proj_root_prefix]
    mov rdx, r10
    call mem_copy
    pop r10; pop rdx; pop r9; pop rax; pop rcx
    push rcx; push rax; push r9; push rdx; push r10
.Lpsl_copy_item:
    lea rdi, [r9 + 2]
    add rdi, r10
    mov rsi, r15
    mov rdx, rcx
    call mem_copy
    pop r10; pop rdx; pop r9; pop rax; pop rcx
    lea r8, [r9 + rcx + 2]
    add r8, r10
    mov byte ptr [r8], 0
    lea r8, [rdx + rcx + 3]
    add r8, r10
    mov qword ptr [rip + p_link_pool_len], r8
    lea r8, [rip + g_proj_link_args]
    mov qword ptr [r8 + rax * 8], r9
    inc rax
    mov qword ptr [rip + g_proj_link_count], rax
.Lpsl_after:
    call .Lplm_ws_nl
    cmp r13, r12; jae .Lpsl_bad
    cmp al, ','; jne 1f
    inc r13
    jmp .Lpsl_next
1:  cmp al, 93; jne .Lpsl_bad               # ']'
.Lpsl_end:
    inc r13                                 # past ']'
    xor eax, eax
    jmp .Lpsl_ret
.Lpsl_cap:
    mov eax, -1
    jmp .Lpsl_ret
.Lpsl_bad:
    mov eax, -2
    jmp .Lpsl_ret
.Lpsl_pool:
    mov eax, -3
.Lpsl_ret:
    pop r15
    pop r14
    ret

# project_prepare_outpath(edi=build shared library) -> ensures build/debug or build/release exists,
# writes output binary path into g_proj_outpath, returns ptr in rax.
.global project_prepare_outpath
project_prepare_outpath:
    push rdi
    lea rdi, [rip + g_proj_root_prefix]
    lea rsi, [rip + .Ldir_build]
    call make_subpath_dir

    cmp qword ptr [rip + g_release], 0
    jne .Lppo_rel
    lea rdi, [rip + g_proj_root_prefix]
    lea rsi, [rip + .Ldir_b_dbg]
    call make_subpath_dir
    lea rdi, [rip + p_path_tmp]
    lea rsi, [rip + g_proj_root_prefix]
    lea rdx, [rip + .Lpref_dbg]
    call cstr_concat
    lea rdi, [rip + g_proj_outpath]
    lea rsi, [rip + p_path_tmp]
    lea rdx, [rip + g_proj_name]
    call cstr_concat
    jmp .Lppo_target_suffix

.Lppo_rel:
    lea rdi, [rip + g_proj_root_prefix]
    lea rsi, [rip + .Ldir_b_rel]
    call make_subpath_dir
    lea rdi, [rip + p_path_tmp]
    lea rsi, [rip + g_proj_root_prefix]
    lea rdx, [rip + .Lpref_rel]
    call cstr_concat
    lea rdi, [rip + g_proj_outpath]
    lea rsi, [rip + p_path_tmp]
    lea rdx, [rip + g_proj_name]
    call cstr_concat

.Lppo_target_suffix:
    # Append the project_targets suffix for cross-target builds so different targets
    # do not overwrite each other (#602); --all-targets already extends g_proj_name.
    cmp qword ptr [rsp], 0
    jne .Lppo_ext
    cmp qword ptr [rip + p_has_default_target], 0
    je .Lppo_ext
    mov rax, qword ptr [rip + p_default_target]
    cmp rax, qword ptr [rip + g_target]
    je .Lppo_ext
    lea rdi, [rip + g_proj_name]
    call cstr_len
    cmp rax, qword ptr [rip + p_manifest_name_len]
    jne .Lppo_ext
    lea rcx, [rip + project_targets]
    mov rax, qword ptr [rip + g_target]
1:  mov rsi, qword ptr [rcx + 8]
    test rsi, rsi
    jz .Lppo_ext
    cmp rax, qword ptr [rcx]
    je 2f
    add rcx, 16
    jmp 1b
2:  push rsi
    lea rdi, [rip + g_proj_outpath]
    call cstr_len
    lea rdi, [rip + g_proj_outpath]
    add rdi, rax
    pop rsi
    lea rdx, [rip + .Lempty_t]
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
.global project_host_target_str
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
    lea rax, [rip + .Ltn_x64]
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
6:  lea rax, [rip + .Ltn_linux_arm]
    ret

SEC_RODATA
.Ltpl_app:      .asciz "app"
.Ltpl_http:     .asciz "http"
.Ltpl_lib:      .asciz "lib"
.Ltpl_mbr:      .asciz "mbr"
.Ltpl_uefi:     .asciz "uefi"
.Ltpl_kernel:   .asciz "kernel"
.Ltpl_embedded: .asciz "embedded"

.Ltn_x64:       .asciz "x86_64"
.Ltn_win_x64:   .asciz "windows-x86_64"
.Ltn_mac_x64:   .asciz "macos-x86_64"
.Ltn_mac_arm:   .asciz "macos-arm64"
.Ltn_fbsd_x64:  .asciz "freebsd-x86_64"
.Ltn_fbsd_arm:  .asciz "freebsd-arm64"
.Ltn_linux_arm: .asciz "linux-arm64"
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
.Ldot_dir:      .asciz "."
.Ldef_entry_rel:.asciz "src/main.lm"
.Lk_name:       .asciz "name"
.Lk_target:     .asciz "target"
.Lk_luma_ver:   .asciz "luma_version"
.Lk_edition:    .asciz "edition"
.Lk_version:    .asciz "version"
.Lk_license:    .asciz "license"
.Lk_description:.asciz "description"
.Lk_authors:    .asciz "authors"
.Lk_multicore:  .asciz "multicore"
.Lk_true:       .asciz "true"
.Lk_false:      .asciz "false"
.Led_2026:      .asciz "2026"
.Led_2027:      .asciz "2027"
.Lk_sec_package: .asciz "package"
.Lk_sec_build:  .asciz "build"
.Lk_sec_lib:    .asciz "lib"
.Lk_sec_deps:   .asciz "dependencies"
.Lk_sec_tool:   .asciz "tool"
.Lk_entry:      .asciz "entry"
.Lerr_pfx:      .asciz "error: "
.Lerr_colon:    .asciz ":"
.Lerr_sep:      .asciz ": "
.Lbad_field:    .asciz "invalid project field (expected a table or a quoted value, name up to 240 bytes)\n"
.Lbad_field_k1: .asciz "invalid project field '"
.Lbad_field_k2: .asciz "' (expected a quoted value, name up to 240 bytes)\n"
.Lbad_name:     .asciz "invalid project field 'name' (expected a quoted portable name up to 240 bytes, without '.', '..', path separators, ':', or control characters)\n"
.Ldup_key1:     .asciz "duplicate key '"
.Ldup_key2:     .asciz "'\n"
.Lbad_target1:  .asciz "unknown target '"
.Lbad_target2:  .asciz "'\n"
.Lbad_edition:  .asciz "unsupported edition (supported editions: 2026, 2027)\n"
.Lwarn_table1:  .asciz "warning: unknown table '"
.Lwarn_key1:    .asciz "warning: unknown key '"
.Lwarn_end:     .asciz "' in luma.toml\n"
.Lwarn_line:    .asciz "warning: ignoring unrecognized line in luma.toml\n"
.Lk_desktops: .asciz "targets"
.Lbad_desktops: .asciz "[build] targets must be a nonempty list of distinct Linux, Windows or macOS targets on one line\n"
.Lk_sec_native: .asciz "dependencies.native"
.Lnative_overflow: .asciz "error: too many native linker arguments in luma.toml (maximum 4096)\n"
.Lnative_bad_list: .asciz "invalid string list in [dependencies.native]\n"
.Lnative_pool_full: .asciz "error: native linker arguments in luma.toml exceed maximum total length (73728 bytes)\n"
.Lk_libs:       .asciz "libs"
.Lk_paths:      .asciz "paths"
.Lver_err1:     .asciz "error[E0502]: luma.toml requires a newer Luma compiler (>= "
.Lver_err2:     .asciz "), but installed compiler is "
.Lver_bad1:     .asciz "invalid luma_version requirement '"
.Lver_bad2:     .asciz "' (expected MAJOR[.MINOR[.PATCH]] with optional >= and/or v)\n"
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
.Ltoml_p2c_host:.asciz "\"\n\n[build]\n# target = \""
.Ltoml_http:
    .ascii "\n"
    .ascii "[dependencies]\n"
    .asciz "http = { git = \"https://github.com/luma-lang/library.git\", rev = \"c477367ec1f24f26df2045b4d1c638a113005454\", subdir = \"network/http\" }\n"
.Ltoml_lib:     .asciz "\n[lib]\nentry = \"src/main.lm\"\n"
.Ltoml_p3:      .asciz "\"\nmulticore = true\n\n# [dependencies.native]\n# libs = [\"m\"]\n# paths = [\"./libs\"]\n"

.Lgi_body:      .asciz "build/\n.luma/\n*.o\n*.bin\n*.efi\n*.uf2\n"




.Lpn_http:
    .ascii "In the new directory, run luma install and then luma run.\n"
    .asciz "Try curl http://127.0.0.1:8080/health in another terminal.\n"
.Lpn_ok1:       .asciz "Created Luma project '"
.Lpi_ok1:       .asciz "Initialized Luma project in current directory (template: "
.Lpi_default_name: .asciz "luma_app"
.Lpi_exists_err: .asciz "error: project files already exist (luma.toml or src/main.lm)\n"
.Lpn_template_err: .asciz "error: unknown template; choose app, http, lib, mbr, uefi, kernel or embedded\n"
.Lpn_path_err: .asciz "error: invalid project directory or project name too long\n"
.Lpn_create_err: .asciz "error: cannot create project directory (choose a new path under an existing directory): "
.Lpn_partial_err: .asciz "error: incomplete project; could not create: "
.Lpn_nl:       .asciz "\n"
.Lpn_ok2:       .asciz "' (template: "
.Lpn_ok3:       .asciz ")\n  src/main.lm\n  luma.toml\n  libs/\n  tests/\n  build/{debug,release}/\n"
