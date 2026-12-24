# compiler/project/project.s - Cargo-Style Project Scaffolding & luma.toml
# Implements:
#   luma new <name> [--template app|lib|mbr|uefi|kernel|embedded]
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
g_proj_link_args:  .space 32 * 8
p_link_pool:    .space 2048
p_link_pool_len:.quad 0
p_in_native:    .quad 0
p_path_tmp:     .space 512
p_toml_buf:     .space 4096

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

# project_new(rdi=name_cstr, rsi=template_cstr_or_null) -> rax (0 ok, -1 err)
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
.global project_new
project_new:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov r12, rdi            # project name
    mov r13, rsi            # template name (may be NULL -> "app")
    test r13, r13
    jnz .Lpn_mkroot
    lea r13, [rip + .Ltpl_app]

.Lpn_mkroot:
    # Create root dir & Cargo-style subdirs
    mov rdi, r12
    mov esi, 0755
    call sys_mkdir

    mov rdi, r12; lea rsi, [rip + .Ld_src];     call make_subpath_dir
    mov rdi, r12; lea rsi, [rip + .Ld_libs];    call make_subpath_dir
    mov rdi, r12; lea rsi, [rip + .Ld_tests];   call make_subpath_dir
    mov rdi, r12; lea rsi, [rip + .Ld_build];   call make_subpath_dir
    mov rdi, r12; lea rsi, [rip + .Ld_debug];   call make_subpath_dir
    mov rdi, r12; lea rsi, [rip + .Ld_release]; call make_subpath_dir

    # Select template main.lm and target name
    mov rdi, r13; lea rsi, [rip + .Ltpl_mbr];      call cstr_eq; test eax, eax; jnz .Lpn_t_mbr
    mov rdi, r13; lea rsi, [rip + .Ltpl_uefi];     call cstr_eq; test eax, eax; jnz .Lpn_t_uefi
    mov rdi, r13; lea rsi, [rip + .Ltpl_kernel];   call cstr_eq; test eax, eax; jnz .Lpn_t_kernel
    mov rdi, r13; lea rsi, [rip + .Ltpl_embedded]; call cstr_eq; test eax, eax; jnz .Lpn_t_emb
    mov rdi, r13; lea rsi, [rip + .Ltpl_lib];      call cstr_eq; test eax, eax; jnz .Lpn_t_lib

    lea r14, [rip + .Lsrc_app]
    call project_host_target_str
    mov rbx, rax
    jmp .Lpn_write_files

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
    call project_host_target_str
    mov rbx, rax

.Lpn_write_files:
    # Build luma.toml content dynamically in p_toml_buf with project name & target
    lea rdi, [rip + p_toml_buf]
    lea rsi, [rip + .Ltoml_p1]
    mov rdx, r12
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

    mov rdi, r12; lea rsi, [rip + .Lf_toml];   lea rdx, [rip + p_toml_buf]; call write_subpath_file
    mov rdi, r12; lea rsi, [rip + .Lf_main];   mov rdx, r14;                call write_subpath_file
    mov rdi, r12; lea rsi, [rip + .Lf_ignore]; lea rdx, [rip + .Lgi_body];  call write_subpath_file
    mov rdi, r12; lea rsi, [rip + .Lf_libs_r]; lea rdx, [rip + .Llibs_body];call write_subpath_file
    mov rdi, r12; lea rsi, [rip + .Lf_test];   lea rdx, [rip + .Ltest_body];call write_subpath_file

    # Print friendly summary
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_ok1]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, r12;              call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_ok2]; call write_cstr
    mov edi, STDOUT_FD; mov rsi, r13;              call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpn_ok3]; call write_cstr

    xor eax, eax
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# project_load_manifest() -> reads ./luma.toml, populates g_proj_name (default "app")
# and updates g_target if target = "..." is set. Returns 0 if luma.toml exists, -1 otherwise.
.global project_load_manifest
project_load_manifest:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13

    # Default name "app"
    mov qword ptr [rip + g_proj_link_count], 0
    mov qword ptr [rip + p_link_pool_len], 0
    mov qword ptr [rip + p_in_native], 0
    lea rdi, [rip + g_proj_name]
    lea rsi, [rip + .Ltpl_app]
    lea rdx, [rip + .Lempty_t]
    call cstr_concat

    lea rdi, [rip + .Ltoml_file]
    lea rsi, [rip + p_toml_buf]
    mov edx, 4095
    call read_entire_file
    test rax, rax
    js .Lplm_err
    mov r12, rax            # len
    lea rbx, [rip + p_toml_buf]
    xor r13d, r13d          # scan offset

.Lplm_scan:
    cmp r13, r12
    jae .Lplm_ok
    # Look for "name = \"" at line start
    lea rdi, [rbx + r13]
    lea rsi, [rip + .Lk_name]
    mov edx, 8
    call starts_with_n
    test eax, eax
    jnz .Lplm_parse_name

    lea rdi, [rbx + r13]
    lea rsi, [rip + .Lk_target]
    mov edx, 10
    call starts_with_n
    test eax, eax
    jnz .Lplm_parse_target

    lea rdi, [rbx + r13]
    lea rsi, [rip + .Lk_luma_ver]
    mov edx, 16
    call starts_with_n
    test eax, eax
    jnz .Lplm_parse_luma_ver

    # Track [dependencies.native] section for libs = [...] and paths = [...]
    cmp byte ptr [rbx + r13], 91            # '['
    jne .Lplm_chk_nat_keys
    lea rdi, [rbx + r13]
    lea rsi, [rip + .Lk_sec_native]
    mov edx, 21
    call starts_with_n
    mov qword ptr [rip + p_in_native], rax
    jmp .Lplm_skip_line

.Lplm_chk_nat_keys:
    cmp qword ptr [rip + p_in_native], 0
    je .Lplm_skip_line
    lea rdi, [rbx + r13]
    lea rsi, [rip + .Lk_libs]
    mov edx, 4
    call starts_with_n
    test eax, eax
    jz 1f
    add r13, 4
    mov edi, 108                            # 'l' -> "-l<name>"
    call .Lplm_parse_str_list
    jmp .Lplm_skip_line
1:  lea rdi, [rbx + r13]
    lea rsi, [rip + .Lk_paths]
    mov edx, 5
    call starts_with_n
    test eax, eax
    jz .Lplm_skip_line
    add r13, 5
    mov edi, 76                             # 'L' -> "-L<dir>"
    call .Lplm_parse_str_list
    jmp .Lplm_skip_line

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

.Lplm_parse_name:
    add r13, 8
    lea rdi, [rip + g_proj_name]
    xor ecx, ecx
.Lplm_pn_loop:
    cmp r13, r12
    jae .Lplm_pn_end
    mov al, byte ptr [rbx + r13]
    cmp al, '"'
    je .Lplm_pn_end
    cmp al, 10                          # '\n'
    je .Lplm_pn_end
    cmp ecx, 240
    jae .Lplm_pn_end
    mov byte ptr [rdi + rcx], al
    inc r13
    inc ecx
    jmp .Lplm_pn_loop
.Lplm_pn_end:
    mov byte ptr [rdi + rcx], 0
    jmp .Lplm_skip_line

.Lplm_parse_target:
    add r13, 10
    lea rdi, [rbx + r13]
    xor ecx, ecx
.Lplm_pt_loop:
    lea rax, [r13 + rcx]
    cmp rax, r12
    jae .Lplm_pt_end
    mov al, byte ptr [rbx + rax]
    cmp al, '"'
    je .Lplm_pt_end
    cmp al, 10                          # '\n'
    je .Lplm_pt_end
    inc ecx
    jmp .Lplm_pt_loop
.Lplm_pt_end:
    mov rsi, rcx
    call target_parse_slice
    cmp eax, -1
    je .Lplm_skip_line
    mov qword ptr [rip + g_target], rax
    jmp .Lplm_skip_line

.Lplm_parse_luma_ver:
    add r13, 16
    lea rdi, [rbx + r13]
    xor ecx, ecx
.Lplm_lv_loop:
    lea rax, [r13 + rcx]
    cmp rax, r12
    jae .Lplm_lv_end
    mov al, byte ptr [rbx + rax]
    cmp al, '"'
    je .Lplm_lv_end
    cmp al, 10                          # '\n'
    je .Lplm_lv_end
    inc ecx
    jmp .Lplm_lv_loop
.Lplm_lv_end:
    mov rsi, rcx
    push rdi
    push rsi
    call version_check_min
    pop rsi
    pop rdi
    test eax, eax
    jz .Lplm_skip_line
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

.Lplm_ok:
    xor eax, eax
    jmp .Lplm_ret
.Lplm_err:
    mov rax, -1
.Lplm_ret:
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
    cmp rax, 32; jae 3b
    mov rdx, qword ptr [rip + p_link_pool_len]
    lea r8, [rdx + rcx + 4]
    cmp r8, 2048; jae 3b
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
9:  pop r15
    pop r14
    ret

# starts_with_n(rdi=buf, rsi=prefix, edx=n) -> eax (1/0)
starts_with_n:
    xor ecx, ecx
.Lswn_loop:
    cmp ecx, edx
    jae .Lswn_yes
    mov al, byte ptr [rdi + rcx]
    cmp al, byte ptr [rsi + rcx]
    jne .Lswn_no
    inc ecx
    jmp .Lswn_loop
.Lswn_yes:
    mov eax, 1
    ret
.Lswn_no:
    xor eax, eax
    ret

# project_prepare_outpath() -> ensures build/debug or build/release exists,
# writes output binary path into g_proj_outpath, returns ptr in rax.
.global project_prepare_outpath
project_prepare_outpath:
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
    cmp qword ptr [rip + g_target], TARGET_MBR
    je .Lppo_bin
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lppo_efi
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lppo_efi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lppo_exe
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lppo_exe
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM32
    je .Lppo_exe
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86
    je .Lppo_exe
    cmp qword ptr [rip + g_target], TARGET_ARM_CM
    je .Lppo_uf2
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
    lea rax, [rip + .Ltn_x64]
    ret
1:  lea rax, [rip + .Ltn_mac_arm]
    ret
2:  lea rax, [rip + .Ltn_mac_x64]
    ret

SEC_RODATA
.Ltpl_app:      .asciz "app"
.Ltpl_lib:      .asciz "lib"
.Ltpl_mbr:      .asciz "mbr"
.Ltpl_uefi:     .asciz "uefi"
.Ltpl_kernel:   .asciz "kernel"
.Ltpl_embedded: .asciz "embedded"

.Ltn_x64:       .asciz "x86_64"
.Ltn_mac_x64:   .asciz "macos-x86_64"
.Ltn_mac_arm:   .asciz "macos-arm64"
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

.Ltoml_file:    .asciz "luma.toml"
.Lk_name:       .asciz "name = \""
.Lk_target:     .asciz "target = \""
.Lk_luma_ver:   .asciz "luma_version = \""
.Lk_sec_native: .asciz "[dependencies.native]"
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
.Lext_uf2:      .asciz ".uf2"
.Lext_obj:      .asciz ".o"
.Lempty_t:      .asciz ""

.Ltoml_p1:      .asciz "[package]\nname = \""
.Ltoml_p2a:     .asciz "\"\nversion = \"0.1.0\"\nedition = \""
.Ltoml_p2b:     .asciz "\"\nluma_version = \""
.Ltoml_p2c:     .asciz "\"\n\n[build]\ntarget = \""
.Ltoml_p3:      .asciz "\"\nmulticore = true\n\n# [dependencies.native]\n# libs = [\"m\"]\n# paths = [\"./libs\"]\n"

.Lgi_body:      .asciz "build/\n*.o\n*.bin\n*.efi\n*.uf2\n"
.Llibs_body:    .asciz "# Native & Luma Libraries\nPlace C/Rust shared or static libraries (.so, .dll, .a) or local Luma modules here.\n"
.Ltest_body:    .asciz "@test\nfunction test_basic() {\n    const expected = 42;\n    assert(expected == 20 + 22);\n}\n"

.Lsrc_app:      .asciz "// Safe & fast Luma application (multi-core enabled by default)\nfunction add(a: i64, b: i64): i64 {\n    return a + b;\n}\n\nfunction main() {\n    const result = add(20, 22);\n    println(\"Hello from Luma!\");\n    println(result);\n}\n"
.Lsrc_lib:      .asciz "// Luma library template (C ABI exportable)\nexport function lumaAdd(a: i64, b: i64): i64 {\n    return a + b;\n}\n\nfunction main() {\n    println(lumaAdd(10, 32));\n}\n"
.Lsrc_mbr:      .asciz "@target(\"mbr\")\n@singleCore\n\n// 512-byte 16-bit Real Mode BIOS Master Boot Record\nfunction main() {\n    println(\"Booted Luma MBR!\");\n}\n"
.Lsrc_uefi:     .asciz "@target(\"uefi\")\n@singleCore\n\n// UEFI PE32+ Application Skeleton\nfunction main() {\n    println(\"Hello UEFI from Luma!\");\n}\n"
.Lsrc_kernel:   .asciz "@target(\"linux-kernel\")\n@singleCore\n\n// Freestanding OS / Linux Kernel Module Skeleton\nfunction main() {\n    const ok = 1;\n}\n"
.Lsrc_emb:      .asciz "@target(\"arm-cortex-m\")\n@singleCore\n\n// ARM Cortex-M / Raspberry Pi Pico (RP2040) UF2 Firmware\nfunction main() {\n    const ledPin = 25;\n    println(\"Hello ARM Cortex-M from Luma!\");\n    println(ledPin);\n}\n"

.Lpn_ok1:       .asciz "Created Luma project '"
.Lpn_ok2:       .asciz "' (template: "
.Lpn_ok3:       .asciz ")\n  src/main.lm\n  luma.toml\n  libs/\n  tests/\n  build/{debug,release}/\n"
