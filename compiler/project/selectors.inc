# Resolve a catalog entry or a Git ref only during an explicit add/update.
# Restore, check and build continue to consume ordinary pinned Git sources.
.equ PS_CAP, 65536
SEC_BSS
.p2align 3
ps_spec:     .quad 0
ps_tag:      .quad 0
ps_branch:   .quad 0
ps_ref:      .quad 0
ps_version:  .quad 0
ps_replace:  .quad 0
ps_name:     .space 128
ps_fullref:  .space 272
ps_oid:      .space 64
ps_path:     .space 192
ps_catalog:  .quad 0
ps_err:      .quad 0

SEC_RODATA
.Lps_tag:        .asciz "--tag"
.Lps_branch:     .asciz "--branch"
.Lps_tags:       .asciz "refs/tags/"
.Lps_heads:      .asciz "refs/heads/"
.Lps_library:    .asciz "https://github.com/luma-lang/library.git"
.Lps_main:       .asciz "refs/heads/main"
.Lps_dir:        .asciz ".luma/resolve"
.Lps_lock:       .asciz ".luma/resolve.lock"
.Lps_local:      .asciz "../resolve"
.Lps_head:       .asciz ".luma/resolve/.git/HEAD"
.Lps_relative:   .asciz "catalog/"
.Lps_ext:        .asciz ".toml"
.Lps_latest:     .asciz "latest"
.Lps_check:      .asciz "check-ref-format"
.Lps_update:     .asciz "update-ref"
.Lps_noderef:    .asciz "--no-deref"
.Lps_dest:       .asciz "HEAD"
.Lps_commit:     .asciz "FETCH_HEAD^{commit}"
.Lps_fetch:      .asciz "FETCH_HEAD"
.Lps_online:     .asciz "error: names, tags and branches need a lookup, use luma install --locked --offline to restore cached pins\n"
.Lps_identity:   .asciz "package name or version differs from the catalog"
.Lps_updated:    .asciz "Updated Git package "
.Lps_busy:       .asciz "cannot create .luma/resolve.lock, check permissions or another running install (if no install is running, delete .luma/resolve.lock)"
.Lps_failed:     .asciz "cannot resolve Git reference, check the URL, tag or branch"
.Lps_missing:    .asciz "package not found in the Luma library catalog"
.Lps_unlisted:   .asciz "version not found in the Luma library catalog"
.Lps_invalid:    .asciz "invalid Luma library catalog entry"
.Lps_err_mix:    .asciz "error: do not combine a package name with --git, --rev, --tag, --branch or --subdir\n"
.Lps_err_name:   .asciz "error: invalid package name, use up to 127 ASCII letters, digits, underscores or hyphens\n"
.Lps_err_ver:    .asciz "error: invalid version, use three decimal numbers like 1.2.3 without leading zeros\n"
.Lps_err_rev:    .asciz "error: choose only one of --rev, --tag or --branch\n"
.Lps_err_both:   .asciz "error: choose only one of --tag or --branch\n"
.Lps_err_url:    .asciz "error: invalid --git URL or --subdir, use https:// or file:/// and a relative subdirectory\n"
.Lps_err_ref:    .asciz "error: invalid --tag or --branch name, use a relative ref name without leading hyphens\n"
.Lps_err_locked: .asciz "error: --locked cannot be combined with a package name, --tag or --branch\n"

SEC_RELRO
.p2align 3
.Lps_check_args:
    .quad .Lps_check, 2, 0
.Lps_peel_args:
    .quad .Lps_update, .Lps_noderef, .Lps_dest, .Lps_commit, 0
.Lps_file_args:
    .quad .Lga_checkout, .Lga_quiet, .Lga_nosub, .Lps_fetch, .Lga_end, 2, 0

SEC_TEXT
# ps_prepare() -> fully qualified ref or zero (sets ps_err on error, #793).
# Never pass a raw refspec to Git.
ps_prepare:
    push rbx
    mov qword ptr [rip + ps_err], 0
    mov rdi, qword ptr [rip + ps_spec]
    test rdi, rdi; jz .Lps_git
    mov rax, qword ptr [rip + pg_request + DEP_URL]
    or rax, qword ptr [rip + pg_request + DEP_REV]
    or rax, qword ptr [rip + pg_request + DEP_SUB]
    or rax, qword ptr [rip + ps_branch]
    or rax, qword ptr [rip + ps_tag]
    jnz .Lps_bad_mix
    call pk_key
    test rsi, rsi; jz .Lps_bad_name
    cmp rsi, 127; ja .Lps_bad_name
    mov rbx, rdi
    mov rcx, rsi
    mov rsi, rax
    lea rdi, [rip + ps_name]
    rep movsb
    mov byte ptr [rdi], 0
    cmp byte ptr [rbx], 0; je 1f
    cmp byte ptr [rbx], '@'; jne .Lps_bad_name
    lea rdi, [rbx + 1]
    mov qword ptr [rip + ps_version], rdi
    call ps_exact
    test eax, eax; jz .Lps_bad_ver
1:  lea rax, [rip + .Lps_library]
    mov qword ptr [rip + pg_request + DEP_URL], rax
    lea rax, [rip + .Lps_main]
    pop rbx
    ret
.Lps_git:
    cmp qword ptr [rip + pg_request + DEP_REV], 0; jne .Lps_bad_rev
    mov rbx, qword ptr [rip + ps_tag]
    test rbx, rbx; jz 1f
    cmp qword ptr [rip + ps_branch], 0; jne .Lps_bad_both
    jmp 2f
1:  mov rbx, qword ptr [rip + ps_branch]
2:  lea rdi, [rip + pg_request]
    xor esi, esi
    call pg_path
    test rax, rax; jz .Lps_bad_url
    cmp byte ptr [rbx], '-'; je .Lps_bad_ref
    mov rdi, rbx
    call cstr_len
    cmp rax, 255; ja .Lps_bad_ref
    mov rdi, rbx
    call pg_relative
    test eax, eax; jz .Lps_bad_ref
    lea rsi, [rip + .Lps_tags]
    cmp qword ptr [rip + ps_tag], 0; jne 3f
    lea rsi, [rip + .Lps_heads]
3:  lea rdi, [rip + ps_fullref]
    mov rdx, rbx
    call cstr_concat
    lea rax, [rip + ps_fullref]
    pop rbx
    ret
.Lps_bad_mix:
    lea rax, [rip + .Lps_err_mix]
    jmp .Lps_bad
.Lps_bad_name:
    lea rax, [rip + .Lps_err_name]
    jmp .Lps_bad
.Lps_bad_ver:
    lea rax, [rip + .Lps_err_ver]
    jmp .Lps_bad
.Lps_bad_rev:
    lea rax, [rip + .Lps_err_rev]
    jmp .Lps_bad
.Lps_bad_both:
    lea rax, [rip + .Lps_err_both]
    jmp .Lps_bad
.Lps_bad_url:
    lea rax, [rip + .Lps_err_url]
    jmp .Lps_bad
.Lps_bad_ref:
    lea rax, [rip + .Lps_err_ref]
.Lps_bad:
    mov qword ptr [rip + ps_err], rax
    xor eax, eax
    pop rbx
    ret

# ps_exact(rdi=version) -> 1 for three decimal components, no leading zeros.
ps_exact:
    mov ecx, 3
1:  movzx eax, byte ptr [rdi]
    sub eax, '0'
    cmp eax, 9; ja 4f
    inc rdi
    test eax, eax; jz 3f
2:  movzx eax, byte ptr [rdi]
    sub eax, '0'
    cmp eax, 9; ja 3f
    inc rdi
    jmp 2b
3:  dec ecx; jz 5f
    cmp byte ptr [rdi], '.'; jne 4f
    inc rdi
    jmp 1b
4:  xor eax, eax
    ret
5:  cmp byte ptr [rdi], 0
    sete al
    movzx eax, al
    ret

# Use a private Git directory for lookups. Serialize FETCH_HEAD and the index
# until the pin has been copied out. No branch is tracked in the install cache.
ps_select:
    push rbx
    push r12
    push r13
    lea rdi, [rip + .Lpg_dir]
    mov esi, 0700
    call sys_mkdir
    lea rdi, [rip + .Lps_lock]
    mov esi, O_WCX
    mov edx, 0600
    call sys_open
    test rax, rax; js .Lps_busy_ret
    mov rdi, rax
    call sys_close
    lea rdi, [rip + .Lps_dir]
    mov esi, 0700
    call sys_mkdir
    lea rbx, [rip + pg_request]
    mov rax, qword ptr [rip + ps_ref]
    mov qword ptr [rbx + DEP_REV], rax
    lea rdi, [rip + .Lpg_init_args]
    call ps_git
    test eax, eax; jnz .Lps_fail
    lea rdi, [rip + .Lps_check_args]
    call ps_git
    test eax, eax; jnz .Lps_fail
    lea rdi, [rip + .Lpg_fetch_args]
    call ps_git
    test eax, eax; jnz .Lps_fail
    cmp qword ptr [rip + ps_spec], 0; jne .Lps_read
    # Peel annotated tags and reject objects that do not resolve to a commit.
    lea rdi, [rip + .Lps_peel_args]
    call ps_git
    test eax, eax; jnz .Lps_fail
    lea rdi, [rip + .Lps_head]
    lea rsi, [rip + ps_oid]
    mov edx, 64
    call read_entire_file
    cmp rax, 41; jne .Lps_fail
    cmp byte ptr [rip + ps_oid + 40], 10; jne .Lps_fail
    mov byte ptr [rip + ps_oid + 40], 0
    lea rax, [rip + ps_oid]
    mov qword ptr [rbx + DEP_REV], rax
    mov rdi, rbx
    lea rsi, [rip + pg_new_path]
    call pg_path
    test rax, rax; jz .Lps_fail
    # Reuse the objects just fetched, even if the remote ref moves immediately.
    mov r12, qword ptr [rbx + DEP_URL]
    lea rax, [rip + .Lps_local]
    mov qword ptr [rbx + DEP_URL], rax
    mov rdi, rbx
    call pg_materialize
    mov qword ptr [rbx + DEP_URL], r12
    jmp .Lps_unlock
.Lps_read:
    lea rdi, [rip + ps_path]
    lea rsi, [rip + .Lps_dir]
    call pk_append
    mov byte ptr [rdi], '/'
    inc rdi
    # Git runs inside the resolver directory and needs only the suffix.
    mov qword ptr [rbx + DEP_REV], rdi
    lea rsi, [rip + .Lps_relative]
    call pk_append
    lea rsi, [rip + ps_name]
    call pk_append
    lea rsi, [rip + .Lps_ext]
    call pk_append
    mov byte ptr [rdi], 0
    lea rdi, [rip + .Lps_file_args]
    call ps_git
    test eax, eax; jnz .Lps_missing_ret
    lea rdi, [rip + ps_path]
    mov rsi, qword ptr [rip + ps_catalog]
    mov edx, PS_CAP
    call read_entire_file
    test rax, rax; jle .Lps_invalid_ret
    mov rcx, rax
    mov rdi, qword ptr [rip + ps_catalog]
    xor eax, eax
    repne scasb
    je .Lps_invalid_ret
    call ps_parse
    jmp .Lps_unlock
.Lps_invalid_ret:
    lea rax, [rip + .Lps_invalid]
    jmp .Lps_unlock
.Lps_missing_ret:
    lea rax, [rip + .Lps_missing]
    jmp .Lps_unlock
.Lps_fail:
    lea rax, [rip + .Lps_failed]
.Lps_unlock:
    mov r13, rax
    lea rdi, [rip + .Lps_lock]
    call sys_unlink
    mov rax, r13
    jmp .Lps_ret
.Lps_busy_ret:
    lea rax, [rip + .Lps_busy]
.Lps_ret:
    pop r13
    pop r12
    pop rbx
    ret

ps_git:
    lea rsi, [rip + .Lps_dir]
    lea rdx, [rip + pg_request]
    jmp pg_git

# catalog/NAME.toml starts with latest = "X.Y.Z", followed by quoted
# version keys and the same inline Git sources used by project manifests.
ps_parse:
    push rbx
    push r12
    push r13
    mov r12, qword ptr [rip + ps_catalog]
    xor ebx, ebx                   # selected source, if found
    xor r13d, r13d                 # latest version
.Lpsc_line:
    mov rdi, r12
    cmp byte ptr [rdi], 0; je .Lpsc_end
1:  cmp byte ptr [r12], 0; je 3f
    cmp byte ptr [r12], 10; je 2f
    inc r12
    jmp 1b
2:  mov byte ptr [r12], 0
    inc r12
3:  call pk_space
    test al, al; jz .Lpsc_line
    cmp al, '#'; je .Lpsc_line
    test r13, r13; jnz .Lpsc_version
    call pk_key
    mov r13, rdi
    mov rdi, rax
    lea rdx, [rip + .Lps_latest]
    call slice_eq_cstr
    test eax, eax; jz .Lpsc_bad
    mov rdi, r13
    call pk_value
    test rax, rax; jz .Lpsc_bad
    mov r13, rax
    cmp byte ptr [rdi], '#'; je 1f
    cmp byte ptr [rdi], 0; jne .Lpsc_bad
1:  mov rdi, r13
    call ps_exact
    test eax, eax; jz .Lpsc_bad
    cmp qword ptr [rip + ps_version], 0; jne .Lpsc_line
    mov qword ptr [rip + ps_version], r13
    jmp .Lpsc_line
.Lpsc_version:
    cmp al, '"'; jne .Lpsc_bad
    inc rdi
    mov rdx, rdi
1:  cmp byte ptr [rdi], 0; je .Lpsc_bad
    cmp byte ptr [rdi], '"'; je 2f
    inc rdi
    jmp 1b
2:  mov byte ptr [rdi], 0
    mov rdi, rdx
    call ps_exact
    test eax, eax; jz .Lpsc_bad
    mov rdi, rdx
    mov rsi, qword ptr [rip + ps_version]
    call cstr_eq
    test eax, eax; jz .Lpsc_line
    test rbx, rbx; jnz .Lpsc_bad
    inc rdi
    call pk_space
    cmp al, '='; jne .Lpsc_bad
    inc rdi
    call pk_space
    cmp al, '{'; jne .Lpsc_bad
    lea rbx, [rdi + 1]
    jmp .Lpsc_line
.Lpsc_end:
    test r13, r13; jz .Lpsc_bad
    test rbx, rbx; jz .Lpsc_missing
    mov rdi, rbx
    lea rsi, [rip + pg_request]
    call pg_parse_source
    test rax, rax; jz .Lpsc_bad
    cmp byte ptr [rdi], '}'; jne .Lpsc_bad
    inc rdi
    call pk_space
    test al, al; jz 1f
    cmp al, '#'; jne .Lpsc_bad
1:  mov rdi, qword ptr [rip + pg_request + DEP_URL]
    test rdi, rdi; jz .Lpsc_bad
    cmp byte ptr [rdi], 'h'; jne .Lpsc_bad
    xor eax, eax
    jmp .Lpsc_ret
.Lpsc_missing:
    lea rax, [rip + .Lps_unlisted]
    jmp .Lpsc_ret
.Lpsc_bad:
    lea rax, [rip + .Lps_invalid]
.Lpsc_ret:
    pop r13
    pop r12
    pop rbx
    ret
