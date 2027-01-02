# compiler/project/packages.s - Project manifests and named source imports
.intel_syntax noprefix
.include "compiler/common/defs.inc"

# Each manifest owns its strings and a contiguous range of dependency records.
# Keep these separate from the application's build settings and native flags.
.equ PK_DEV,       0
.equ PK_INO,       8
.equ PK_FILE,     16
.equ PK_ENTRY,    24
.equ PK_FIRST,    32
.equ PK_END,      40
.equ PK_NAME,     48
.equ PK_INSERT,   56
.equ PK_REMOTE,   64
.equ PK_VERSION,  72
.equ PK_DIR_DEV,  80
.equ PK_DIR_INO,  88
.equ PK_SIZE,     96
.equ DEP_NAME,     0
.equ DEP_PATH,     8
.equ DEP_URL,     16
.equ DEP_REV,     24
.equ DEP_SUB,     32
.equ DEP_SIZE,    40
.equ PK_CAP,      4096
.equ PK_DEPS,     2048
.equ SEC_PACKAGE, 1
.equ SEC_LIB,     2
.equ SEC_DEPS,    3
.equ SEC_ROOT,    4
.equ SEC_BUILD,   5

SEC_BSS
.p2align 3
pk_tab:         .quad 0
pk_deps:        .quad 0
pk_storage:     .quad 0
pk_filename:    .space PK_CAP
pk_dir_buf:     .space PK_CAP
pk_err_path:    .space PK_CAP + 128
pk_stat:        .space 16
pk_dir_stat:    .space 16
pk_count:       .quad 0
pk_used:        .quad 0
pk_root:        .quad 0
pk_err_line:    .quad 0
pk_err_key_ptr: .quad 0
pk_err_key_len: .quad 0
pk_seen_min:    .quad 0
pk_seen_target: .quad 0
pk_seen_edition:.quad 0
pk_install_rec: .quad 0
.global g_pkg_error
g_pkg_error:    .quad 0

SEC_TEXT

# pkg_reset(): discard the previous document's paths and declarations.
.global pkg_reset
pkg_reset:
    xor eax, eax
    mov qword ptr [rip + pk_count], rax
    mov qword ptr [rip + pk_used], rax
    mov qword ptr [rip + pk_root], rax
    mov qword ptr [rip + pk_err_line], rax
    mov qword ptr [rip + pk_err_key_len], rax
    mov qword ptr [rip + g_pkg_error], rax
    ret

# pkg_find_identity(rdi=dev/ino pair) -> existing manifest or zero.
.global pkg_find_identity
pkg_find_identity:
    mov rax, qword ptr [rip + pk_tab]
    mov rcx, qword ptr [rip + pk_count]
    mov r8, qword ptr [rdi]
    mov r9, qword ptr [rdi + 8]
1:  test rcx, rcx
    jz 3f
    cmp qword ptr [rax + PK_DEV], r8
    jne 2f
    cmp qword ptr [rax + PK_INO], r9
    je 4f
2:  add rax, PK_SIZE
    dec rcx
    jmp 1b
3:  xor eax, eax
4:  ret

# pkg_find_dir_identity(rdi=dir dev/ino pair) -> existing manifest or zero (#291).
pkg_find_dir_identity:
    mov rax, qword ptr [rip + pk_tab]
    mov rcx, qword ptr [rip + pk_count]
    mov r8, qword ptr [rdi]
    mov r9, qword ptr [rdi + 8]
1:  test rcx, rcx
    jz 3f
    cmp qword ptr [rax + PK_DIR_DEV], r8
    jne 2f
    cmp qword ptr [rax + PK_DIR_INO], r9
    je 4f
2:  add rax, PK_SIZE
    dec rcx
    jmp 1b
3:  xor eax, eax
4:  ret

# pkg_dir_of(rdi=manifest path, rsi=dst buf): extract parent directory path (#291).
pkg_dir_of:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    call cstr_len
    mov rcx, rax
1:  test rcx, rcx; jz 3f
    dec rcx
    mov al, byte ptr [rbx + rcx]
    cmp al, '/'; je 2f
    cmp al, 92; jne 1b
2:  cmp rcx, 1; jbe 4f
    mov al, byte ptr [rbx + rcx - 1]
    cmp al, '/'; je 7f
    cmp al, 92; jne 4f
7:  cmp rcx, 3; jne 8f
    cmp byte ptr [rbx + 1], ':'; je 4f
8:  dec rcx
    jmp 2b
4:  test rcx, rcx; jnz 9f
    mov rcx, 1                              # "/luma.toml" -> "/"
    jmp 5f
9:  cmp rcx, 2; jne 5f
    cmp byte ptr [rbx + 1], ':'; jne 5f
    mov rcx, 3                              # "C:/luma.toml" -> "C:/"
5:  mov rdi, r12
    mov rsi, rbx
    rep movsb
    mov byte ptr [rdi], 0
    jmp 6f
3:  mov byte ptr [r12], '.'                 # "luma.toml" -> "."
    mov byte ptr [r12 + 1], 0
6:  add rsp, 8
    pop r12
    pop rbx
    ret

# pk_format_err_path(rdi=path, rsi=line): format "<path>:<line>" (plus " (<key>)"
# when a field key is active) into pk_err_path (#590).
pk_format_err_path:
    push rbx
    push r12
    mov r12, rsi                            # line number (> 0)
    mov rsi, rdi
    lea rdi, [rip + pk_err_path]
    mov ecx, PK_CAP - 1
1:  mov al, byte ptr [rsi]
    test al, al; jz 2f
    mov byte ptr [rdi], al
    inc rsi
    inc rdi
    dec ecx
    jnz 1b
2:  mov byte ptr [rdi], ':'
    inc rdi
    mov rbx, rdi                            # start of digits
    mov rax, r12
    mov r8, 10
3:  xor edx, edx
    div r8
    add dl, '0'
    mov byte ptr [rdi], dl
    inc rdi
    test rax, rax; jnz 3b
    mov r12, rdi                            # end of digits
    dec rdi
4:  cmp rbx, rdi; jae 5f
    mov al, byte ptr [rbx]
    mov dl, byte ptr [rdi]
    mov byte ptr [rbx], dl
    mov byte ptr [rdi], al
    inc rbx
    dec rdi
    jmp 4b
5:  mov rdi, r12
    mov rcx, qword ptr [rip + pk_err_key_len]
    test rcx, rcx; jz 7f
    cmp rcx, 64; jbe 6f
    mov ecx, 64
6:  mov byte ptr [rdi], ' '
    mov byte ptr [rdi + 1], '('
    add rdi, 2
    mov rsi, qword ptr [rip + pk_err_key_ptr]
    rep movsb
    mov byte ptr [rdi], ')'
    inc rdi
7:  mov byte ptr [rdi], 0
    lea rax, [rip + pk_err_path]
    mov qword ptr [rip + g_mod_last_path], rax
    pop r12
    pop rbx
    ret

# pkg_open(rdi=manifest path) -> record, 0 if absent, -1 if invalid.
# Callers supply a NUL-terminated path shorter than PK_CAP.
pkg_open:
    call pkg_ensure_bufs
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov qword ptr [rip + g_mod_last_path], rdi
    lea rsi, [rip + pk_stat]
    call sys_stat_dev_ino
    test rax, rax
    js .Lpko_missing
    # Deduplicate by containing directory identity (#291) so hard-linked or
    # symlinked manifests in distinct folders remain separate packages, while
    # keeping manifest file identity in PK_DEV/PK_INO for check_build_output.
    mov rdi, r12
    lea rsi, [rip + pk_dir_buf]
    call pkg_dir_of
    lea rdi, [rip + pk_dir_buf]
    lea rsi, [rip + pk_dir_stat]
    call sys_stat_dev_ino
    test rax, rax
    jns 4f
    mov rax, qword ptr [rip + pk_stat]
    mov qword ptr [rip + pk_dir_stat], rax
    mov rax, qword ptr [rip + pk_stat + 8]
    mov qword ptr [rip + pk_dir_stat + 8], rax
4:  lea rdi, [rip + pk_dir_stat]
    call pkg_find_dir_identity
    test rax, rax
    jnz .Lpko_done
    mov rax, qword ptr [rip + pk_count]
    cmp rax, PK_MAX
    jae .Lpko_limit
    imul rcx, rax, PK_SIZE
    mov rbx, qword ptr [rip + pk_tab]
    add rbx, rcx
    imul rax, rax, PK_CAP * 2
    mov r13, qword ptr [rip + pk_storage]
    add r13, rax
    mov rdi, rbx
    mov esi, PK_SIZE
    call mem_zero
    mov rax, qword ptr [rip + pk_stat]
    mov qword ptr [rbx + PK_DEV], rax
    mov rax, qword ptr [rip + pk_stat + 8]
    mov qword ptr [rbx + PK_INO], rax
    mov rax, qword ptr [rip + pk_dir_stat]
    mov qword ptr [rbx + PK_DIR_DEV], rax
    mov rax, qword ptr [rip + pk_dir_stat + 8]
    mov qword ptr [rbx + PK_DIR_INO], rax
    mov qword ptr [rbx + PK_FILE], r13
    mov rdi, r12
    call cstr_len
    lea rcx, [rax + 1]
    mov rdi, r13
    mov rsi, r12
    rep movsb
    mov rdi, r13
    add r13, PK_CAP
    # Use the same root manifest bytes as the build and native flag parser.
    lea rcx, [rip + g_manifest_path]
    cmp r12, rcx
    jne .Lpko_disk
    mov rax, qword ptr [rip + pk_original_len]
    mov rdi, r13
    lea rsi, [rip + p_toml_buf]
    cmp qword ptr [rip + pg_pending], 0
    je 3f
    lea rsi, [rip + pk_edited]
    mov rax, qword ptr [rip + pg_pending]
3:  lea rcx, [rax + 1]
    rep movsb
    jmp 1f
.Lpko_disk:
    mov rsi, r13
    mov edx, PK_CAP - 1
    call read_entire_file
    test rax, rax
    js .Lpko_read
1:  mov rcx, rax
    mov rdi, r13
    xor eax, eax
    test rcx, rcx; jz 2f
    repne scasb
    je .Lpko_read
2:  mov rdi, rbx
    mov rsi, r13
    call pkg_parse
    test rax, rax
    jnz .Lpko_parse_bad
    inc qword ptr [rip + pk_count]
    mov rax, rbx
    jmp .Lpko_done
.Lpko_parse_bad:
    mov rbx, rax
    mov rsi, qword ptr [rip + pk_err_line]
    test rsi, rsi; jz 5f
    mov rdi, r12
    call pk_format_err_path
5:  mov rax, rbx
    jmp .Lpko_bad
.Lpko_missing:
    xor eax, eax
    jmp .Lpko_done
.Lpko_limit:
    lea rax, [rip + .Lpk_limit]
    jmp .Lpko_bad
.Lpko_read:
    lea rax, [rip + .Lpk_read]
.Lpko_bad:
    mov qword ptr [rip + g_pkg_error], rax
    mov rax, -1
.Lpko_done:
    pop r13
    pop r12
    pop rbx
    ret

# pk_space(rdi=cursor) -> skip horizontal whitespace, leaving rdi at next token.
pk_space:
    mov al, byte ptr [rdi]
    cmp al, ' '; je 1f
    cmp al, 9; je 1f
    cmp al, 13; jne 2f
1:  inc rdi
    jmp pk_space
2:  ret

# pk_key(rdi=cursor) -> rax=first character, rsi=length, rdi=end.
pk_key:
    mov rax, rdi
1:  movzx ecx, byte ptr [rdi]
    cmp cl, '_'; je 2f
    cmp cl, '-'; je 2f
    lea edx, [rcx - 48]
    cmp edx, 9; jbe 2f
    or ecx, 32
    sub ecx, 'a'
    cmp ecx, 25; ja 3f
2:  inc rdi
    jmp 1b
3:  mov rsi, rdi
    sub rsi, rax
    ret

# pk_toml_key(rdi=cursor) -> rax=first character, rsi=length, rdi=end (#600).
# Accepts bare keys (via pk_key) and single/double-quoted TOML keys.
pk_toml_key:
    mov al, byte ptr [rdi]
    cmp al, '"'; je 1f
    cmp al, 39; jne pk_key
1:  mov cl, al
    inc rdi
    mov rax, rdi
2:  mov dl, byte ptr [rdi]
    cmp dl, 32; jb 3f
    cmp dl, cl; je 4f
    inc rdi
    jmp 2b
3:  xor esi, esi
    ret
4:  mov rsi, rdi
    sub rsi, rax
    inc rdi
    ret

# pk_value(rdi=cursor after key) -> rax=nonempty string or 0, rdi=next token.
# Paths use literal slashes, including Windows directory separators.
pk_value:
    sub rsp, 8
    call pk_space
    cmp al, '='; jne 3f
    inc rdi
    call pk_space
    cmp al, '"'; je 1f
    cmp al, 39; jne 3f
1:  mov cl, al
    inc rdi
    mov rdx, rdi
2:  mov al, byte ptr [rdi]
    cmp al, 32; jb 3f
    cmp al, cl; je 4f
    inc rdi
    jmp 2b
3:  xor eax, eax
    add rsp, 8
    ret
4:  cmp rdi, rdx; je 3b
    mov byte ptr [rdi], 0
    inc rdi
    call pk_space
    mov rax, rdx
    add rsp, 8
    ret

# pkg_lookup(rdi=manifest, rsi=import name, rdx=length) -> path and record (rdx), or zero.
pkg_lookup:
    sub rsp, 8
    push rbx
    push r12
    push r13
    push r14
    mov rbx, qword ptr [rdi + PK_FIRST]
    mov r12, qword ptr [rdi + PK_END]
    mov r13, rsi
    mov r14, rdx
1:  cmp rbx, r12; jae 2f
    mov rdi, r13
    mov rsi, r14
    mov rdx, qword ptr [rbx + DEP_NAME]
    call slice_eq_cstr
    test eax, eax; jnz 3f
    add rbx, DEP_SIZE
    jmp 1b
2:  xor eax, eax
    jmp 4f
3:  mov rdx, rbx
    mov rax, qword ptr [rbx + DEP_PATH]
4:  pop r14
    pop r13
    pop r12
    pop rbx
    add rsp, 8
    ret

# pkg_reserved(rdi=name C string) -> 1 for a built-in module name.
pkg_reserved:
    sub rsp, 8
    push rbx
    push r12
    mov r12, rdi
    lea rbx, [rip + .Lpk_reserved]
1:  mov rdi, r12
    mov rsi, rbx
    call cstr_eq
    test eax, eax; jnz 3f
2:  inc rbx
    cmp byte ptr [rbx - 1], 0; jne 2b
    cmp byte ptr [rbx], 0; jne 1b
3:  pop r12
    pop rbx
    add rsp, 8
    ret

# pkg_parse(rdi=record, rsi=writable manifest) -> 0 or diagnostic string.
# Parse one line at a time. Dependencies use inline tables.
pkg_parse:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    # Skip an optional UTF-8 byte order mark (EF BB BF) (#589).
    cmp byte ptr [r12], 0xef; jne 1f
    cmp byte ptr [r12 + 1], 0xbb; jne 1f
    cmp byte ptr [r12 + 2], 0xbf; jne 1f
    add r12, 3
1:  mov r13d, SEC_ROOT
    xor eax, eax
    mov qword ptr [rip + pk_err_line], rax
    mov qword ptr [rip + pk_err_key_len], rax
    mov qword ptr [rip + pk_seen_min], rax
    mov qword ptr [rip + pk_seen_target], rax
    mov qword ptr [rip + pk_seen_edition], rax
    mov rax, qword ptr [rip + pk_deps]
    add rax, qword ptr [rip + pk_used]
    mov qword ptr [rbx + PK_FIRST], rax
    mov qword ptr [rbx + PK_END], rax
.Lpk_line:
    mov rdi, r12
    cmp byte ptr [rdi], 0
    je .Lpk_ok
    inc qword ptr [rip + pk_err_line]
    mov qword ptr [rip + pk_err_key_len], 0
1:  cmp byte ptr [r12], 0; je 3f
    cmp byte ptr [r12], 10; je 2f
    inc r12
    jmp 1b
2:  mov byte ptr [r12], 0
    inc r12
3:  call pk_space
    test al, al; jz .Lpk_line
    cmp al, '#'; je .Lpk_line
    cmp al, '['; jne .Lpk_field
    xor r13d, r13d
    inc rdi
    call pk_space
    call pk_toml_key
    test rsi, rsi; jz .Lpk_format
    mov r14, rdi
    mov rdi, rax
    lea rdx, [rip + .Lpk_deps]
    call slice_eq_cstr
    test eax, eax; jnz .Lpk_section_deps
    lea rdx, [rip + .Lpk_lib]
    call slice_eq_cstr
    test eax, eax; jnz .Lpk_section_lib
    lea rdx, [rip + .Lpk_package]
    call slice_eq_cstr
    test eax, eax; jnz .Lpk_section_pkg
    lea rdx, [rip + .Lpk_build]
    call slice_eq_cstr
    test eax, eax; jz .Lpk_line
    mov r13d, SEC_BUILD
    jmp .Lpk_section_end
.Lpk_section_pkg:
    mov r13d, SEC_PACKAGE
    jmp .Lpk_section_end
.Lpk_section_lib:
    mov r13d, SEC_LIB
    jmp .Lpk_section_end
.Lpk_section_deps:
    mov rdi, r14
    call pk_space
    cmp al, '.'; jne 1f
    inc rdi
    call pk_space
    call pk_toml_key
    mov r14, rdi
    mov rdi, rax
    lea rdx, [rip + .Lpk_native]
    call slice_eq_cstr
    test eax, eax; jz .Lpk_format              # reject [dependencies.<other>] (#313)
    jmp .Lpk_section_end                       # skip [dependencies.native]
1:  cmp qword ptr [rbx + PK_INSERT], 0; jne .Lpk_dup
    mov qword ptr [rbx + PK_INSERT], r12
    mov r13d, SEC_DEPS
.Lpk_section_end:
    mov rdi, r14
    call pk_space
    cmp al, ']'; jne .Lpk_format
    inc rdi
    jmp .Lpk_trail
.Lpk_field:
    test r13d, r13d; jz .Lpk_line
    call pk_toml_key
    mov r14, rax
    mov r15, rdi
    mov qword ptr [rip + pk_err_key_ptr], rax
    mov qword ptr [rip + pk_err_key_len], rsi
    cmp r13d, SEC_DEPS; je .Lpk_dep
    mov rdi, r14
    cmp r13d, SEC_LIB; je .Lpk_entry
    cmp r13d, SEC_BUILD; je .Lpk_build_field
    lea rdx, [rip + .Lpk_name]
    call slice_eq_cstr
    test eax, eax; jnz .Lpk_project_name
    lea rdx, [rip + .Lpk_version]
    call slice_eq_cstr
    test eax, eax; jnz .Lpk_project_version
    lea rdx, [rip + .Lpk_min]
    call slice_eq_cstr
    test eax, eax; jnz .Lpk_project_min
    lea rdx, [rip + .Lpk_edition]
    call slice_eq_cstr
    test eax, eax; jnz .Lpk_project_edition
    cmp r13d, SEC_ROOT; jne .Lpk_line
.Lpk_build_field:
    lea rdx, [rip + .Lpk_target]
    call slice_eq_cstr
    test eax, eax; jz .Lpk_line
    cmp qword ptr [rip + pk_seen_target], 0; jne .Lpk_dup
    mov qword ptr [rip + pk_seen_target], 1
    mov rdi, r15
    call pk_value
    test rax, rax; jz .Lpk_format
    jmp .Lpk_trail
.Lpk_project_min:
    cmp qword ptr [rip + pk_seen_min], 0; jne .Lpk_dup
    mov qword ptr [rip + pk_seen_min], 1
    mov rdi, r15
    call pk_value
    test rax, rax; jz .Lpk_format
    push rdi
    sub rsp, 8
    mov rdi, rax
    call cstr_len
    mov rsi, rax
    call version_check_min
    add rsp, 8
    pop rdi
    test eax, eax; jnz .Lpk_old
    jmp .Lpk_trail
.Lpk_project_edition:
    cmp qword ptr [rip + pk_seen_edition], 0; jne .Lpk_dup
    mov qword ptr [rip + pk_seen_edition], 1
    mov rdi, r15
    call pk_value
    test rax, rax; jz .Lpk_bad_edition
    push rdi
    push rax
    mov rdi, rax
    lea rsi, [rip + .Lpk_ed_2026]
    call cstr_eq
    test eax, eax; jnz 1f
    mov rdi, qword ptr [rsp]
    lea rsi, [rip + .Lpk_ed_2027]
    call cstr_eq
    test eax, eax; jz 2f
1:  pop rax
    pop rdi
    jmp .Lpk_trail
2:  pop rax
    pop rdi
.Lpk_bad_edition:
    lea rax, [rip + .Lpk_unsupported_ed]
    jmp .Lpk_ret
.Lpk_project_version:
    # Only a named install needs the selected library's version.
    cmp qword ptr [rip + ps_spec], 0; je .Lpk_line
    cmp qword ptr [rip + pk_count], 0; je .Lpk_line
    cmp qword ptr [rbx + PK_VERSION], 0; jne .Lpk_dup
    mov rdi, r15
    call pk_value
    test rax, rax; jz .Lpk_format
    mov qword ptr [rbx + PK_VERSION], rax
    jmp .Lpk_trail
.Lpk_project_name:
    cmp qword ptr [rbx + PK_NAME], 0; jne .Lpk_dup
    mov rdi, r15
    call pk_value
    test rax, rax; jz .Lpk_format
    mov qword ptr [rbx + PK_NAME], rax
    jmp .Lpk_trail
.Lpk_entry:
    lea rdx, [rip + .Lpk_entry_key]
    call slice_eq_cstr
    test eax, eax; jz .Lpk_line
    cmp qword ptr [rbx + PK_ENTRY], 0; jne .Lpk_dup
    mov rdi, r15
    call pk_value
    test rax, rax; jz .Lpk_format
    mov qword ptr [rbx + PK_ENTRY], rax
    jmp .Lpk_trail
.Lpk_dep:
    test rsi, rsi; jz .Lpk_format
    lea r15, [r14 + rsi]
    call pk_space
    cmp al, '='; jne .Lpk_format
    inc rdi
    call pk_space
    cmp al, '{'; jne .Lpk_format
    inc rdi
    call pk_space
    cmp qword ptr [rip + pk_used], PK_DEPS * DEP_SIZE
    jae .Lpk_full
    mov rsi, qword ptr [rbx + PK_END]
    call pg_parse_source
    test rax, rax; jz .Lpk_format
    cmp byte ptr [rdi], '}'; jne .Lpk_format
    inc rdi
    mov byte ptr [r15], 0
    sub r15, r14
    push rdi
    push rax
    mov rdi, r14
    call pkg_reserved
    test eax, eax; jnz .Lpk_reserved_name
    mov rdi, rbx
    mov rsi, r14
    mov rdx, r15
    call pkg_lookup
    test rax, rax; jnz .Lpk_dep_dup
    pop rax
    pop rdi
    cmp rax, -1
    jne 1f
    push rdi
    mov rcx, qword ptr [rbx + PK_END]
    mov rsi, qword ptr [rcx + DEP_SUB]
    # Keep version string in DEP_SUB (with DEP_URL == 0) so luma install can note it (#580).
    mov rdi, r14
    call pg_resolve_version
    pop rdi
    test rax, rax; jz .Lpk_format
1:  mov rcx, qword ptr [rbx + PK_END]
    mov qword ptr [rcx + DEP_NAME], r14
    mov qword ptr [rcx + DEP_PATH], rax
    add qword ptr [rbx + PK_END], DEP_SIZE
    add qword ptr [rip + pk_used], DEP_SIZE
.Lpk_trail:
    call pk_space
    test al, al; jz .Lpk_line
    cmp al, '#'; je .Lpk_line
.Lpk_format:
    cmp r13d, SEC_DEPS; je .Lpk_dep_format
    lea rax, [rip + .Lpk_bad_format]
    jmp .Lpk_ret
.Lpk_dep_format:
    lea rax, [rip + .Lpk_bad_dep]
    jmp .Lpk_ret
.Lpk_dep_dup:
    add rsp, 16
.Lpk_dup:
    lea rax, [rip + .Lpk_duplicate]
    jmp .Lpk_ret
.Lpk_reserved_name:
    add rsp, 16
    lea rax, [rip + .Lpk_builtin]
    jmp .Lpk_ret
.Lpk_old:
    lea rax, [rip + .Lpk_too_old]
    jmp .Lpk_ret
.Lpk_full:
    lea rax, [rip + .Lpk_limit]
    jmp .Lpk_ret
.Lpk_ok:
    mov qword ptr [rip + pk_err_line], 0
    mov qword ptr [rip + pk_err_key_len], 0
    cmp qword ptr [rbx + PK_ENTRY], 0
    jne 1f
    lea rax, [rip + .Lpk_default]
    mov qword ptr [rbx + PK_ENTRY], rax
1:  xor eax, eax
.Lpk_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# pkg_project(rdi=length of p_toml_buf): validate the current project.
.global pkg_project
pkg_project:
    call pkg_ensure_bufs
    sub rsp, 8
    mov qword ptr [rip + pk_original_len], rdi
    call pkg_reset
    lea rdi, [rip + g_manifest_path]
    call pkg_open
    test rax, rax
    jle 1f
    mov qword ptr [rip + pk_root], rax
    xor eax, eax
    add rsp, 8
    ret
1:  call pkg_report
    mov rax, -2
    add rsp, 8
    ret

# pkg_report(): manifest errors outside the source parser.
pkg_report:
    sub rsp, 8
    mov edi, STDERR_FD; lea rsi, [rip + .Lpk_err]; call write_cstr
    mov edi, STDERR_FD; mov rsi, qword ptr [rip + g_mod_last_path]; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lpk_sep]; call write_cstr
    mov rsi, qword ptr [rip + g_pkg_error]
    test rsi, rsi; jnz 1f
    lea rsi, [rip + .Lpk_missing]
1:  mov edi, STDERR_FD; call write_cstr
    mov edi, STDERR_FD; lea rsi, [rip + .Lpk_nl]; call write_cstr
    add rsp, 8
    ret

# pkg_discover(): explicit source files and editor buffers use the nearest
# manifest from the entry file's directory up to the start of its path.
pkg_discover:
    push rbx
    push r12
    push r13
    mov rbx, qword ptr [rip + g_mod_tab + MOD_OFF_KEY]
    mov rdi, rbx
    call cstr_len
    mov r12, rax
    lea r13, [rip + pk_filename]
.Lpd_parent:
    test r12, r12; jz .Lpd_try
    cmp byte ptr [rbx + r12 - 1], '/'; je .Lpd_try
    dec r12
    jmp .Lpd_parent
.Lpd_try:
    cmp r12, PK_CAP - 10; ja .Lpd_next
    mov rdi, r13
    mov rsi, rbx
    mov rcx, r12
    rep movsb
    lea rsi, [rip + g_manifest_path]
    mov ecx, 10
    rep movsb
    mov rdi, r13
    call pkg_open
    test rax, rax
    jnz .Lpd_done
.Lpd_next:
    cmp r12, 1
    jbe .Lpd_absent
    cmp r12, 3; jne 1f
    cmp byte ptr [rbx + 1], ':'; je .Lpd_absent
1:  # Stop after a prefix whose last component is ".." so "../other/main.lm"
    # does not walk into the current working directory (#550).
    cmp r12, 3; jb 2f
    lea rcx, [rbx + r12]
    cmp byte ptr [rcx - 1], '/'; jne 2f
    cmp byte ptr [rcx - 2], '.'; jne 2f
    cmp byte ptr [rcx - 3], '.'; jne 2f
    cmp r12, 3; je .Lpd_absent
    cmp byte ptr [rcx - 4], '/'; je .Lpd_absent
2:  dec r12
    jmp .Lpd_parent
.Lpd_absent:
    xor eax, eax
.Lpd_done:
    pop r13
    pop r12
    pop rbx
    ret

# pkg_child(rdi=owner manifest, rsi=dependency directory) -> record or -1.
# Only import source code. Do not inherit a dependency's target or linker flags.
pkg_child:
    push rbx
    push r12
    push r13
    mov r12, rsi
    mov r13, qword ptr [rdi + PK_FILE]
    xor ebx, ebx
    cmp byte ptr [r12], '/'; je .Lpc_path
    cmp byte ptr [r12], 92; je .Lpc_path
    cmp byte ptr [r12 + 1], ':'; je .Lpc_path
    mov rdi, r13
    call cstr_len
    lea rbx, [rax - 9]                    # prefix before luma.toml
.Lpc_path:
    mov rdi, r12
    call cstr_len
    lea rcx, [rax + rbx]
    cmp rcx, PK_CAP - 11
    ja .Lpc_long
    lea rdi, [rip + pk_filename]
    mov rsi, r13
    mov rcx, rbx
    rep movsb
    mov rsi, r12
    mov rcx, rax
    rep movsb
    mov byte ptr [rdi], '/'
    inc rdi
    lea rsi, [rip + g_manifest_path]
    mov ecx, 10
    rep movsb
    lea rdi, [rip + pk_filename]
    call pkg_open
    test rax, rax; jnz .Lpc_ret
    lea rax, [rip + .Lpk_missing]
    jmp .Lpc_error
.Lpc_long:
    mov qword ptr [rip + g_mod_last_path], r13
    lea rax, [rip + .Lpk_long]
.Lpc_error:
    mov qword ptr [rip + g_pkg_error], rax
    mov rax, -1
.Lpc_ret:
    pop r13
    pop r12
    pop rbx
    ret

# pkg_entry_path(rdi=manifest) -> entry resolved relative to its manifest.
pkg_entry_path:
    push rbx
    mov rbx, rdi
    mov rdi, qword ptr [rbx + PK_ENTRY]
    call cstr_len
    mov rdx, rax
    mov rsi, qword ptr [rbx + PK_ENTRY]
    mov rdi, qword ptr [rbx + PK_FILE]
    pop rbx
    jmp mod_resolve

# pkg_owner(rdi=importer record) -> rax=manifest record, -1 if absent, 0 on error (#797).
pkg_owner:
    mov rax, qword ptr [rdi + MOD_OFF_PKG]
    test rax, rax; jnz 2f
    mov rax, qword ptr [rip + pk_root]
    test rax, rax; jnz 2f
    sub rsp, 8
    call pkg_discover
    add rsp, 8
    test rax, rax; js 3f
    jnz 1f
    mov rax, -1                            # no manifest in this compilation
1:  mov qword ptr [rip + pk_root], rax
2:  ret
3:  xor eax, eax
    ret

# pkg_has_dep(rdi=importer mod id, rsi=name, rdx=len) -> eax=1 if declared in project [dependencies]
# Lets projects that explicitly depend on a package named "json" or "regex" in luma.toml
# resolve bare imports to that dependency instead of the built-in virtual module.
.global pkg_has_dep
pkg_has_dep:
    call pkg_ensure_bufs
    push rbx
    push r12
    push r13
    mov r12, rsi
    mov r13, rdx
    shl rdi, MOD_SHIFT
    lea rax, [rip + g_mod_tab]
    add rdi, rax
    call pkg_owner
    test rax, rax; jz .Lphd_err
    cmp rax, -1; je .Lphd_no
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    call pkg_lookup
    test rax, rax
    setne al
    movzx eax, al
    jmp .Lphd_ret
.Lphd_err:
    mov eax, 1                              # let normal pkg_import report the manifest error
    jmp .Lphd_ret
.Lphd_no:
    xor eax, eax
.Lphd_ret:
    pop r13
    pop r12
    pop rbx
    ret

# pkg_import(rdi=importer record, rsi=name, rdx=len, rcx=local candidate)
# -> rax=resolved path or 0 on error, rdx=owning manifest (0 for scripts).
.global pkg_import
pkg_import:
    call pkg_ensure_bufs
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r15, rdi
    mov rbx, qword ptr [rdi + MOD_OFF_PKG]
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    xor ecx, ecx
.Lpki_name:
    cmp rcx, r13; jae .Lpki_bare
    mov al, byte ptr [r12 + rcx]
    cmp al, '/'; je .Lpki_local
    cmp al, 92; je .Lpki_local
    cmp al, '.'; je .Lpki_local
    inc rcx
    jmp .Lpki_name
.Lpki_bare:
    mov rdi, r15
    call pkg_owner
    test rax, rax; jz .Lpki_fail
    mov rbx, rax
    cmp rbx, -1; je .Lpki_local
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call pkg_lookup
    test rax, rax
    jz .Lpki_local
    mov r12, rax
    cmp qword ptr [rdx + DEP_URL], 0
    je 1f
    mov rbx, qword ptr [rip + pk_root]     # Git cache belongs to the application
1:  mov rdi, r14
    lea rsi, [rip + pk_stat]
    call sys_stat_dev_ino
    test rax, rax
    jns .Lpki_conflict
    mov rdi, rbx
    mov rsi, r12
    call pkg_child
    test rax, rax; js .Lpki_fail
    mov rbx, rax
    mov rdi, rbx
    call pkg_entry_path
    test rax, rax; jnz .Lpki_ret
    lea rax, [rip + .Lpk_long]
    jmp .Lpki_error
.Lpki_conflict:
    mov qword ptr [rip + g_mod_last_path], r14
    lea rax, [rip + .Lpk_conflict]
.Lpki_error:
    mov qword ptr [rip + g_pkg_error], rax
.Lpki_fail:
    xor eax, eax
    jmp .Lpki_ret
.Lpki_local:
    mov rax, r14
.Lpki_ret:
    mov rdx, rbx
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

SEC_RODATA
.Lpk_deps:       .asciz "dependencies"
.Lpk_native:     .asciz "native"
.Lpk_package:    .asciz "package"
.Lpk_build:      .asciz "build"
.Lpk_lib:        .asciz "lib"
.Lpk_entry_key:  .asciz "entry"
.Lpk_name:       .asciz "name"
.Lpk_target:     .asciz "target"
.Lpk_version:    .asciz "version"
.Lpk_min:        .asciz "luma_version"
.Lpk_edition:    .asciz "edition"
.Lpk_ed_2026:    .asciz "2026"
.Lpk_ed_2027:    .asciz "2027"
.Lpk_default:    .asciz "src/main.lm"
.Lpk_reserved:   .asciz "math\0net\0sync\0fs\0os\0uefi\0time\0crypto\0rand\0path\0gzip\0tls\0encoding\0"
.Lpk_err:        .asciz "error[E0305]: "
.Lpk_sep:        .asciz ": "
.Lpk_nl:         .asciz "\n"
.Lpk_missing:    .asciz "cannot read luma.toml, check the package directory or run luma install"
.Lpk_long:       .asciz "package path too long"
.Lpk_read:       .asciz "cannot read manifest (maximum 4094 bytes, no NUL characters)"
.Lpk_bad_format: .asciz "invalid manifest, use [lib] entry = \"src/lib.lm\" or a valid path or pinned Git dependency"
.Lpk_bad_dep:    .asciz "invalid manifest dependency, use name = { path = \"../pkg\" } or name = { git = \"https://...\", rev = \"<40-hex>\" }"
.Lpk_duplicate:  .asciz "duplicate key, dependency, section or library entry"
.Lpk_builtin:    .asciz "dependency name is reserved for a built-in module, use a different name"
.Lpk_too_old:    .asciz "package requires a newer compiler, check luma_version"
.Lpk_unsupported_ed: .asciz "unsupported edition (supported editions: 2026, 2027)"
.Lpk_limit:      .asciz "too many local packages or dependencies"
.Lpk_conflict:   .asciz "ambiguous import, use ./ for the local file or rename the dependency"

# pkg_install(rdi=path) -> command exit status. Never execute package code.
SEC_TEXT
.global pkg_install
pkg_install:
    call pkg_ensure_bufs
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    test r12, r12; jz .Lpin_load
    call cstr_len
    test rax, rax; jz .Lpin_path
    cmp rax, PK_CAP - 11; ja .Lpin_path
    mov rcx, rax
1:  dec rcx
    mov al, byte ptr [r12 + rcx]
    cmp al, 32; jb .Lpin_path
    cmp al, '"'; je .Lpin_path
    cmp al, 92; jne 2f
    .if HOST_WIN64
        mov byte ptr [r12 + rcx], '/'
    .else
        jmp .Lpin_path
    .endif
2:  test rcx, rcx; jnz 1b
.Lpin_load:
    lea rdi, [rip + g_manifest_path]
    mov qword ptr [rip + g_mod_last_path], rdi
    lea rsi, [rip + p_toml_buf]
    mov edx, PK_CAP - 1
    call read_entire_file
    test rax, rax; js .Lpin_report
    mov rdi, rax
    call pkg_project
    test eax, eax; jnz .Lpin_failure
    mov rbx, qword ptr [rip + pk_root]
    cmp qword ptr [rip + ps_ref], 0; je .Lpin_direct
    call ps_select
    test rax, rax; jnz .Lpin_error
    lea r12, [rip + pg_new_path]
.Lpin_direct:
    test r12, r12; jz .Lpin_restore
    cmp qword ptr [rip + pg_request + DEP_URL], 0
    je 1f
    lea rdi, [rip + pg_request]
    call pg_materialize
    test rax, rax; jnz .Lpin_error
1:  mov rdi, rbx
    mov rsi, r12
    call pkg_child
    test rax, rax; js .Lpin_report
    cmp rax, rbx; je .Lpin_self
    mov r13, rax
    mov qword ptr [rip + pk_install_rec], r13
    mov r14, qword ptr [r13 + PK_NAME]
    test r14, r14; jz .Lpin_name
    mov rdi, r14
    call pk_key
    test rsi, rsi; jz .Lpin_name
    cmp byte ptr [rdi], 0; jne .Lpin_name
    mov r15, rsi
    cmp qword ptr [rip + ps_spec], 0; je 1f
    mov rdi, r14
    lea rsi, [rip + ps_name]
    call cstr_eq
    test eax, eax; jz .Lpin_identity
    mov rdi, qword ptr [r13 + PK_VERSION]
    test rdi, rdi; jz .Lpin_identity
    mov rsi, qword ptr [rip + ps_version]
    call cstr_eq
    test eax, eax; jz .Lpin_identity
    mov qword ptr [rip + ps_spec], 0
1:  mov rdi, r14
    call pkg_reserved
    test eax, eax; jnz .Lpin_reserved
    cmp qword ptr [rip + pg_request + DEP_URL], 0
    je 1f
    mov rdi, qword ptr [r13 + PK_ENTRY]
    call pg_relative
    test eax, eax; jz .Lpin_lib_entry
1:  mov rdi, r13
    call pkg_entry_path
    test rax, rax; jz .Lpin_lib_entry
    mov qword ptr [rip + g_mod_last_path], rax
    mov rdi, rax
    mov rsi, qword ptr [rip + g_src_buf]
    mov edx, SRC_BUF_CAP
    call read_entire_file
    test rax, rax; js .Lpin_entry
    mov rdi, rbx
    mov rsi, r14
    mov rdx, r15
    call pkg_lookup
    test rax, rax; jz .Lpin_add
    mov r13, rdx
    mov rdi, qword ptr [r13 + DEP_URL]
    mov rsi, qword ptr [rip + pg_request + DEP_URL]
    test rdi, rdi; jz .Lpin_local
    test rsi, rsi; jz .Lpin_duplicate
    call cstr_eq
    test eax, eax; jz .Lpin_duplicate
    mov rdi, qword ptr [r13 + DEP_SUB]
    mov rsi, qword ptr [rip + pg_request + DEP_SUB]
    cmp rdi, rsi; je 1f
    test rdi, rdi; jz .Lpin_duplicate
    test rsi, rsi; jz .Lpin_duplicate
    call cstr_eq
    test eax, eax; jz .Lpin_duplicate
1:  mov rdi, qword ptr [r13 + DEP_REV]
    mov rsi, qword ptr [rip + pg_request + DEP_REV]
    call cstr_eq
    test eax, eax; jnz .Lpin_restore
    mov rax, qword ptr [r13 + DEP_REV]
    mov qword ptr [rip + ps_replace], rax
    mov r14, qword ptr [r13 + DEP_NAME]
    jmp .Lpin_add
.Lpin_local:
    test rsi, rsi; jnz .Lpin_duplicate
    cmp qword ptr [r13 + DEP_SUB], 0; jne .Lpin_duplicate
    mov rdi, rax
    mov rsi, r12
    call cstr_eq
    test eax, eax; jnz .Lpin_local_same
    # Compare resolved package directory records so trailing slashes, relative
    # spellings, and symlinks to the same folder are recognized (#591).
    mov rdi, rbx
    mov rsi, qword ptr [r13 + DEP_PATH]
    call pkg_child
    cmp rax, qword ptr [rip + pk_install_rec]
    jne .Lpin_duplicate
.Lpin_local_same:
    lea rsi, [rip + .Lpin_already]
    jmp .Lpin_print
.Lpin_add:
    lea rdi, [rip + .Lpin_main]
    mov rsi, r14
    mov rdx, r15
    call mod_resolve
    test rax, rax; jz .Lpin_path
    mov rdi, rax
    lea rsi, [rip + pk_stat]
    call sys_stat_dev_ino
    test rax, rax; js 1f
    lea rax, [rip + .Lpk_conflict]
    jmp .Lpin_error
1:  mov rdi, rbx
    mov rsi, r12
    mov rdx, r14
    call pkg_edit
    test rax, rax; jnz .Lpin_error
    lea rsi, [rip + .Lpin_added]
    cmp qword ptr [rip + pg_request + DEP_URL], 0
    je .Lpin_print_local
    lea rsi, [rip + .Lpg_added]
    cmp qword ptr [rip + ps_replace], 0; je .Lpin_print
    lea rsi, [rip + .Lps_updated]
.Lpin_print:
    mov edi, STDOUT_FD; call write_cstr
    mov edi, STDOUT_FD; mov rsi, r14; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpk_nl]; call write_cstr
    xor eax, eax
    jmp .Lpin_ret
.Lpin_print_local:
    mov edi, STDOUT_FD; call write_cstr
    mov edi, STDOUT_FD; mov rsi, r14; call write_cstr
    mov edi, STDOUT_FD; lea rsi, [rip + .Lpk_nl]; call write_cstr
    call pkg_note_local_git
    xor eax, eax
    jmp .Lpin_ret
.Lpin_restore:
    call pg_resolve
    test rax, rax; jnz .Lpin_error
    call pg_commit
    test rax, rax; jnz .Lpin_error
    cmp qword ptr [rip + pg_locked], 0
    jne 1f
    call pg_note_unpinned
1:  mov edi, STDOUT_FD
    lea rsi, [rip + .Lpg_ready]
    call write_cstr
    xor eax, eax
    jmp .Lpin_ret
.Lpin_entry:
    lea rax, [rip + .Lpin_missing]
    mov qword ptr [rip + g_pkg_error], rax
.Lpin_report:
    call pkg_report
    jmp .Lpin_failure
.Lpin_name:
    lea rax, [rip + .Lpin_bad_name]
    jmp .Lpin_lib_error
.Lpin_lib_entry:
    lea rax, [rip + .Lpin_bad_entry]
    jmp .Lpin_lib_error
.Lpin_reserved:
    lea rax, [rip + .Lpk_builtin]
    jmp .Lpin_lib_error
.Lpin_identity:
    lea rax, [rip + .Lps_identity]
.Lpin_lib_error:
    mov qword ptr [rip + g_pkg_error], rax
    mov rax, qword ptr [r13 + PK_FILE]
    mov qword ptr [rip + g_mod_last_path], rax
    jmp .Lpin_report
.Lpin_path:
    lea rax, [rip + .Lpin_bad_path]
    jmp .Lpin_error
.Lpin_self:
    lea rax, [rip + .Lpin_bad_self]
    jmp .Lpin_error
.Lpin_duplicate:
    lea rax, [rip + .Lpin_taken]
.Lpin_error:
    mov qword ptr [rip + g_pkg_error], rax
    lea rax, [rip + g_manifest_path]
    mov qword ptr [rip + g_mod_last_path], rax
    jmp .Lpin_report
.Lpin_failure:
    mov eax, 1
.Lpin_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# pkg_note_local_git(): walk the newly added local library (pk_tab[1..]) and
# local libraries below it; advise running `luma install` if any uses Git (#588).
pkg_note_local_git:
    push rbx
    push r12
    push r13
    mov r13, 1
.Lpnlg_manifest:
    cmp r13, qword ptr [rip + pk_count]; jae .Lpnlg_done
    imul rax, r13, PK_SIZE
    mov rbx, qword ptr [rip + pk_tab]
    add rbx, rax
    inc r13
    mov r12, qword ptr [rbx + PK_FIRST]
.Lpnlg_dep:
    cmp r12, qword ptr [rbx + PK_END]; jae .Lpnlg_manifest
    cmp qword ptr [r12 + DEP_URL], 0; jne .Lpnlg_found
    mov rdi, rbx
    mov rsi, qword ptr [r12 + DEP_PATH]
    call pkg_child
    add r12, DEP_SIZE
    jmp .Lpnlg_dep
.Lpnlg_found:
    mov edi, STDOUT_FD
    lea rsi, [rip + .Lpin_git_note]
    call write_cstr
.Lpnlg_done:
    pop r13
    pop r12
    pop rbx
    ret

# pk_append(rdi=output cursor, rsi=string) -> advance cursor past copied bytes.
pk_append:
    mov al, byte ptr [rsi]
    test al, al; jz 1f
    movsb
    jmp pk_append
1:  ret

# pkg_edit(rdi=root, rsi=path, rdx=name) -> zero or diagnostic.
# Preserve comments and unrelated tables by splicing into the original bytes.
pkg_edit:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    lea r14, [rip + p_toml_buf]
    lea r15, [rip + pk_edited]
    mov rdi, r15
    mov rsi, r14
    mov rdx, qword ptr [rip + ps_replace]
    test rdx, rdx; jz .Lpe_append
    # Both pins are 40 bytes. Leave the user's TOML layout intact.
    mov rcx, qword ptr [rip + pk_original_len]
    rep movsb
    sub rdx, qword ptr [rbx + PK_FILE]
    lea rdi, [r15 + rdx - PK_CAP]
    mov rsi, qword ptr [rip + pg_request + DEP_REV]
    mov ecx, 40
    rep movsb
    mov rdi, qword ptr [rip + pk_original_len]
    jmp .Lpe_validate
.Lpe_append:
    mov rcx, qword ptr [rbx + PK_INSERT]
    test rcx, rcx; jz .Lpe_new
    sub rcx, qword ptr [rbx + PK_FILE]
    sub rcx, PK_CAP
    rep movsb
    cmp byte ptr [rdi - 1], 10; je .Lpe_insert
    mov byte ptr [rdi], 10
    inc rdi
    jmp .Lpe_insert
.Lpe_new:
    call pk_append
    lea rsi, [rip + .Lpin_section]
    call pk_append
.Lpe_insert:
    mov rsi, r13
    call pk_append
    cmp qword ptr [rip + pg_request + DEP_URL], 0
    je 2f
    lea rsi, [rip + pg_request]
    call pg_write_source
    jmp 3f
2:  lea rsi, [rip + .Lpin_prefix]
    call pk_append
    mov rsi, r12
    call pk_append
    lea rsi, [rip + .Lpin_suffix]
    call pk_append
3:  mov rsi, qword ptr [rbx + PK_INSERT]
    test rsi, rsi; jz 1f
    sub rsi, qword ptr [rbx + PK_FILE]
    sub rsi, PK_CAP
    add rsi, r14
    call pk_append
1:  sub rdi, r15
.Lpe_validate:
    cmp rdi, PK_CAP - 1; jae .Lpe_full
    mov r13, rdi
    cmp qword ptr [rip + pg_request + DEP_URL], 0
    je 1f
    # Validate the proposed manifest and stage its lock before changing either file.
    mov byte ptr [r15 + r13], 0
    mov qword ptr [rip + pg_pending], r13
    mov rdi, qword ptr [rip + pk_original_len]
    call pkg_project
    test eax, eax; jnz .Lpe_error
    call pg_resolve
    test rax, rax; jnz .Lpe_ret
1:
    # Create our temporary file exclusively and check the original again
    # before replacing it. A stale temporary file is never truncated.
    lea rdi, [rip + g_manifest_path]
    call sys_replace_mode
    test eax, eax; js .Lpe_error
    mov edx, eax
    lea rdi, [rip + .Lpin_tmp]
    mov esi, O_WCX
    call sys_open
    test eax, eax; js .Lpe_error
    mov r12, rax
    mov rdi, r12
    mov rsi, r15
    mov rdx, r13
    call sys_write
    mov rbx, rax
    mov rdi, r12
    call sys_close
    test eax, eax; jnz .Lpe_remove
    cmp rbx, r13; jne .Lpe_remove
    lea rdi, [rip + g_manifest_path]
    mov rsi, qword ptr [rip + g_src_buf]
    mov edx, PK_CAP - 1
    call read_entire_file
    cmp rax, qword ptr [rip + pk_original_len]
    jne .Lpe_remove
    mov rdi, r14
    mov rsi, qword ptr [rip + g_src_buf]
    mov rcx, rax
    repe cmpsb
    jne .Lpe_remove
    lea rdi, [rip + .Lpin_tmp]
    lea rsi, [rip + g_manifest_path]
    call sys_rename
    test eax, eax; jnz .Lpe_remove
    call pg_commit
    jmp .Lpe_ret
.Lpe_remove:
    lea rdi, [rip + .Lpin_tmp]
    call sys_unlink
.Lpe_error:
    call pg_abort
    lea rax, [rip + .Lpin_write]
    jmp .Lpe_ret
.Lpe_full:
    lea rax, [rip + .Lpin_full]
.Lpe_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

SEC_BSS
.p2align 3
pk_original_len: .quad 0
pk_edited:       .space PK_CAP * 3 + 64   # original + name + path + TOML punctuation

SEC_RODATA
.Lpin_main:      .asciz "src/main.lm"
.Lpin_section:   .asciz "\n[dependencies]\n"
.Lpin_prefix:    .asciz " = { path = \""
.Lpin_suffix:    .asciz "\" }\n"
.Lpin_tmp:       .asciz ".luma.toml.tmp"
.Lpin_added:     .asciz "Added local package "
.Lpin_git_note:  .asciz "run luma install to fetch its Git packages\n"
.Lpin_already:   .asciz "Already installed: "
.Lpin_bad_self:  .asciz "a package cannot install itself"
.Lpin_bad_name:  .asciz "expected a package name using letters, digits, underscores or hyphens"
.Lpin_bad_path:  .asciz "invalid local package path, use a directory with forward slashes"
.Lpin_bad_entry: .asciz "invalid [lib] entry path, use a relative path with forward slashes"
.Lpin_missing:   .asciz "cannot read library entry, check [lib] entry in the dependency"
.Lpin_taken:     .asciz "dependency name already in use, choose a different name in [dependencies]"
.Lpin_full:      .asciz "adding this dependency would exceed the 4094-byte manifest limit"
.Lpin_write:     .asciz "cannot update manifest, check permissions, concurrent edits and .luma.toml.tmp"

.include "compiler/project/git.inc"

.include "compiler/project/selectors.inc"

SEC_TEXT
# pkg_ensure_bufs(): lazily allocate package/git/selector slab once on demand.
pkg_ensure_bufs:
    cmp qword ptr [rip + pk_tab], 0
    jne .Lpeb_done
    push rdi; push rsi; push rdx; push rcx; push r8; push r9
    mov rdi, (PK_MAX * PK_SIZE) + (PK_DEPS * DEP_SIZE) + (PK_MAX * (PK_CAP * 2)) + (PK_DEPS * PG_PATH_CAP) + PG_LOCK_CAP + PG_LOCK_CAP + PS_CAP
    call sys_mmap_anon
    test rax, rax
    jg 2f
    jmp fatal_arena_oom                     # #796: fail cleanly on allocation failure
2:  mov qword ptr [rip + pk_tab], rax
    add rax, PK_MAX * PK_SIZE
    mov qword ptr [rip + pk_deps], rax
    add rax, PK_DEPS * DEP_SIZE
    mov qword ptr [rip + pk_storage], rax
    add rax, PK_MAX * (PK_CAP * 2)
    mov qword ptr [rip + pg_paths], rax
    add rax, PK_DEPS * PG_PATH_CAP
    mov qword ptr [rip + pg_lock], rax
    add rax, PG_LOCK_CAP
    mov qword ptr [rip + pg_expected], rax
    add rax, PG_LOCK_CAP
    mov qword ptr [rip + ps_catalog], rax
    pop r9; pop r8; pop rcx; pop rdx; pop rsi; pop rdi
.Lpeb_done:
    ret
