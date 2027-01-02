# compiler/frontend/modules.s - Source files of one program: the main file and the files it imports
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ MD_RAW_CAP,            16384
.equ MD_PATH_CAP,           0x400000
.equ MD_DEPTH_MAX,          4096

SEC_BSS
.global g_mod_count
g_mod_count:    .quad 0
.global g_cur_mod
g_cur_mod:      .quad 0         # module whose names are visible to sema_find_fn
.global g_src_text
g_src_text:     .quad 0         # text of the module being lexed or reported on
.global g_imp_count
g_imp_count:    .quad 0
# Module m owns the half-open interval [g_mod_imp_start[m], g_mod_imp_end[m]).
.global g_mod_imp_start
g_mod_imp_start: .space (MOD_MAX + 2) * 4     # one more than needed: keeps 8-byte alignment
.global g_mod_imp_end
g_mod_imp_end:  .space (MOD_MAX + 2) * 4
md_src_used:    .quad 0
md_tok_mod:     .quad 0         # the last answer of mod_of_tok
md_path_len:    .quad 0
md_dep_count:   .quad 0
md_deps:        .quad 0
md_lex_tok_end: .quad 0
md_parsing_mod: .quad 0
md_parsed:      .space MOD_MAX
md_dep_start:   .space MOD_MAX * 4
md_dep_end:     .space MOD_MAX * 4
md_lex_tok1:    .space MOD_MAX * 4
md_synth_tok0:  .space MOD_MAX * 4
md_synth_tok1:  .space MOD_MAX * 4
.global g_mod_tab
g_mod_tab:      .space MOD_MAX << MOD_SHIFT
.global g_imp_tab
g_imp_tab:      .quad 0
.global g_mod_last_path
g_mod_last_path:.quad 0         # resolved path of the last import, for "not found" messages
.global g_mod_error
g_mod_error:    .quad 0         # specific module loader error (e.g. file too large), 0 = default
md_stat:        .space 144
md_raw:         .space MD_RAW_CAP
md_paths:       .quad 0
md_starts:      .space MD_DEPTH_MAX * 4
md_dotdot:      .space MD_DEPTH_MAX

SEC_TEXT

mod_ensure_bufs:
    cmp qword ptr [rip + g_imp_tab], 0
    jne 1f
    push rdi; push rsi; push rdx; push rcx
    mov rdi, (IMP_MAX << IMP_SHIFT) + MD_PATH_CAP + (IMP_MAX * 4)
    call sys_mmap_anon
    test rax, rax
    jns 2f
    jmp fatal_arena_oom
2:  mov qword ptr [rip + g_imp_tab], rax
    add rax, IMP_MAX << IMP_SHIFT
    mov qword ptr [rip + md_paths], rax
    add rax, MD_PATH_CAP
    mov qword ptr [rip + md_deps], rax
    pop rcx; pop rdx; pop rsi; pop rdi
1:  ret

# modules_load(rdi=main file path) -> rax: 0 ok, -1 compile error (reported), -2 main file unreadable
# Loads the main file, then lexes and parses each module in turn; parsing an `import` adds the
# imported file to the end of the module list.
.global modules_load
modules_load:
    call mod_ensure_bufs
    push rbx
    push r12
    mov r12, rdi
    xor eax, eax
    mov qword ptr [rip + g_mod_count], rax
    mov qword ptr [rip + g_imp_count], rax
    mov qword ptr [rip + md_src_used], rax
    mov qword ptr [rip + md_path_len], rax
    mov qword ptr [rip + g_cur_mod], rax
    call cstr_len
    mov rdx, rax
    lea rdi, [rip + .Lmd_empty]
    mov rsi, r12
    call mod_resolve
    test rax, rax
    jz .Lml_open_err
    mov rsi, rax
    mov rdi, r12
    call mod_add
    test rax, rax
    js .Lml_open_err
.Lml_run_parser:
    xor eax, eax
    mov qword ptr [rip + md_dep_count], rax
    mov qword ptr [rip + md_lex_tok_end], rax
    mov qword ptr [rip + md_parsing_mod], rax
    mov qword ptr [rip + md_tok_mod], rax
    mov dword ptr [rip + g_mod_imp_start], 0
    mov dword ptr [rip + g_mod_imp_end], 0
    call parser_begin
    # Phase 1: BFS lexing and import path discovery.
    # Keeps [MOD_OFF_TOK0, MOD_OFF_TOK1) ascending across modules for mod_of_tok.
    xor ebx, ebx
.Lml_lex_loop:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Lml_lex_done
    mov edi, ebx
    call mod_set
    lea rcx, [rip + md_parsed]
    mov byte ptr [rcx + rbx], 0
    lea rcx, [rip + g_mod_imp_start]
    mov dword ptr [rcx + rbx * 4], 0
    lea rcx, [rip + g_mod_imp_end]
    mov dword ptr [rcx + rbx * 4], 0
    lea rcx, [rip + md_synth_tok0]
    mov dword ptr [rcx + rbx * 4], 0
    lea rcx, [rip + md_synth_tok1]
    mov dword ptr [rcx + rbx * 4], 0
    mov rcx, rbx
    shl rcx, MOD_SHIFT
    lea rdx, [rip + g_mod_tab]
    add rcx, rdx
    mov rax, qword ptr [rip + g_tok_count]
    mov dword ptr [rcx + MOD_OFF_TOK0], eax
    call lexer_run
    test rax, rax
    jnz .Lml_err
    mov rcx, rbx
    shl rcx, MOD_SHIFT
    lea rdx, [rip + g_mod_tab]
    add rcx, rdx
    mov rax, qword ptr [rip + g_tok_count]
    mov dword ptr [rcx + MOD_OFF_TOK1], eax
    lea rdx, [rip + md_lex_tok1]
    mov dword ptr [rdx + rbx * 4], eax
    mov qword ptr [rip + md_lex_tok_end], rax
    mov edi, ebx
    call mod_scan_imports
    inc rbx
    jmp .Lml_lex_loop
.Lml_lex_done:
    # Phase 2: DFS post-order parsing so imported packages register exported
    # structs and enums before importing modules parse their type annotations.
    xor edi, edi
    call mod_parse_dfs
    test eax, eax
    jnz .Lml_err
    xor ebx, ebx
.Lml_dfs_rest:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Lml_parsed
    lea rcx, [rip + md_parsed]
    cmp byte ptr [rcx + rbx], 0
    jne 1f
    mov edi, ebx
    call mod_parse_dfs
    test eax, eax
    jnz .Lml_err
1:  inc rbx
    jmp .Lml_dfs_rest
.Lml_parsed:
    xor edi, edi
    call mod_set
    call parser_finish
    test rax, rax
    jnz .Lml_err
    xor eax, eax
    jmp .Lml_ret
.Lml_open_err:
    mov rax, -2
    jmp .Lml_ret
.Lml_err:
    mov rax, -1
.Lml_ret:
    pop r12
    pop rbx
    ret

# modules_load_mem(rdi=display path, rsi=src_ptr, rdx=src_len) -> rax: 0 ok, -1 err
# Loads module 0 from an in-memory buffer (for `luma lsp`) while resolving relative imports normally.
.global modules_load_mem
modules_load_mem:
    call mod_ensure_bufs
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi                            # disp path
    mov r13, rsi                            # src_ptr
    mov r14, rdx                            # src_len
    call pkg_reset
    xor eax, eax
    mov qword ptr [rip + g_mod_count], rax
    mov qword ptr [rip + g_imp_count], rax
    mov qword ptr [rip + md_src_used], rax
    mov qword ptr [rip + md_path_len], rax
    mov qword ptr [rip + g_cur_mod], rax
    cmp r14, SRC_BUF_CAP - 1
    jae .Lmlm_err
    mov rdi, r12
    call cstr_len
    mov rdx, rax
    lea rdi, [rip + .Lmd_empty]
    mov rsi, r12
    call mod_resolve
    test rax, rax
    jnz 1f
    mov rax, r12
1:  mov rbx, rax                            # normalized key path
    # Copy src_ptr[0..src_len] into g_src_buf with NUL terminator
    mov rdi, qword ptr [rip + g_src_buf]
    mov rsi, r13
    mov rcx, r14
    rep movsb
    mov byte ptr [rdi], 0
    lea rax, [r14 + 1]
    mov qword ptr [rip + md_src_used], rax
    # Register module 0
    lea rcx, [rip + g_mod_tab]
    mov qword ptr [rcx + MOD_OFF_DISP], r12
    mov qword ptr [rcx + MOD_OFF_KEY], rbx
    mov rax, qword ptr [rip + g_src_buf]
    mov qword ptr [rcx + MOD_OFF_TEXT], rax
    mov qword ptr [rcx + MOD_OFF_LEN], r14
    mov dword ptr [rcx + MOD_OFF_TOK0], 0
    mov dword ptr [rcx + MOD_OFF_TOK1], 0
    # In-memory modules use the open buffer as identity, including cycles.
    mov qword ptr [rcx + MOD_OFF_DEV], -1
    mov qword ptr [rcx + MOD_OFF_INO], r13
    mov qword ptr [rcx + MOD_OFF_PKG], 0
    mov qword ptr [rip + g_mod_count], 1
    pop r14
    pop r13
    jmp .Lml_run_parser
.Lmlm_err:
    pop r14
    pop r13
    mov rax, -1
    pop r12
    pop rbx
    ret

# mod_find_identity(rdi=dev/ino pair) -> module id or g_mod_count if absent.
# Imports and build outputs must agree on which paths name the same file.
.global mod_find_identity
mod_find_identity:
    mov r8, qword ptr [rdi]
    mov r9, qword ptr [rdi + 8]
    xor eax, eax
    lea rcx, [rip + g_mod_tab]
1:  cmp rax, qword ptr [rip + g_mod_count]
    jae 3f
    cmp r8, qword ptr [rcx + MOD_OFF_DEV]
    jne 2f
    cmp r9, qword ptr [rcx + MOD_OFF_INO]
    je 3f
2:  inc rax
    add rcx, 1 << MOD_SHIFT
    jmp 1b
3:  ret

# mod_add(rdi=display path, rsi=normalized path) -> rax = module id; each file is read once, however
# it is reached. -1 when it cannot be read or there are too many files.
.global mod_add
mod_add:
    push rbx
    push r12
    push r13
    mov qword ptr [rip + g_mod_error], 0
    mov r12, rdi
    mov r13, rsi
    lea rsi, [rip + md_stat]
    call sys_stat_dev_ino
    cmp qword ptr [rip + g_lsp_mode], 0; je .Lma_disk
    push rax
    lea rsi, [rip + md_stat]
    test rax, rax; jns 1f
    xor esi, esi                            # an unsaved file may not exist yet
1:
    mov rdi, r13
    call lsp_open_source
    pop rcx
    test rax, rax; jnz 1f
    mov rax, rcx
    jmp .Lma_disk
1:
    mov qword ptr [rip + md_stat], -1
    mov qword ptr [rip + md_stat + 8], rax
    mov rax, rdx
    jmp .Lma_identity
.Lma_disk:
    test rax, rax
    js .Lma_fail
.Lma_identity:
    push rax
    lea rdi, [rip + md_stat]
    call mod_find_identity
    pop rdi                                 # file size
    mov rbx, rax
    cmp rbx, qword ptr [rip + g_mod_count]
    jb .Lma_found
    cmp rbx, MOD_MAX
    jae .Lma_fail
    cmp qword ptr [rip + md_stat], -1; jne .Lma_allocate
    mov rsi, qword ptr [rip + md_stat + 8]
    mov rax, rdi
    jmp .Lma_register
.Lma_allocate:
    # Keep the size limit per file. Existing tokens point into the shared
    # arena, so an import that won't fit needs its own stable allocation.
    cmp rdi, SRC_BUF_CAP
    jae .Lma_too_large
    mov edx, SRC_BUF_CAP
    sub rdx, qword ptr [rip + md_src_used]
    cmp rdi, rdx
    jb .Lma_shared
    inc rdi                                 # reserve the terminator
    push rdi
    call sys_mmap_anon
    pop rdx
    test rax, rax
    js .Lma_fail
    mov rsi, rax
    push 0
    jmp .Lma_read
.Lma_shared:
    mov rsi, qword ptr [rip + g_src_buf]
    add rsi, qword ptr [rip + md_src_used]
    push 1
.Lma_read:
    push rsi
    mov rdi, r12
    call read_entire_file
    pop rsi
    pop rcx
    test rax, rax
    js .Lma_fail
    test ecx, ecx
    jz .Lma_register
    lea rdx, [rax + 1]
    add qword ptr [rip + md_src_used], rdx
.Lma_register:
    mov rcx, rbx
    shl rcx, MOD_SHIFT
    lea rdx, [rip + g_mod_tab]
    add rcx, rdx
    mov qword ptr [rcx + MOD_OFF_DISP], r12
    mov qword ptr [rcx + MOD_OFF_KEY], r13
    mov qword ptr [rcx + MOD_OFF_TEXT], rsi
    mov qword ptr [rcx + MOD_OFF_LEN], rax
    mov qword ptr [rcx + MOD_OFF_TOK0], 0
    mov rdx, qword ptr [rip + md_stat]
    mov qword ptr [rcx + MOD_OFF_DEV], rdx
    mov rdx, qword ptr [rip + md_stat + 8]
    mov qword ptr [rcx + MOD_OFF_INO], rdx
    mov qword ptr [rcx + MOD_OFF_PKG], 0
    inc qword ptr [rip + g_mod_count]
.Lma_found:
    mov rax, rbx
    jmp .Lma_ret
.Lma_too_large:
    lea rax, [rip + .Lmd_err_too_large]
    mov qword ptr [rip + g_mod_error], rax
.Lma_fail:
    mov rax, -1
.Lma_ret:
    pop r13
    pop r12
    pop rbx
    ret

# mod_import(rdi=importing module, rsi=path ptr, rdx=path len) -> rax = module id, or -1 when the
# file cannot be read (g_mod_last_path holds the path that was tried)
.global mod_import
mod_import:
    push rbx
    push r12
    # Built-in virtual modules: "net", "fs", "os" (+ "std/*" / "luma/*" aliases)
    push rdi
    push rsi
    push rdx
    mov rdi, rsi
    mov rsi, rdx
    lea rdx, [rip + .Lmd_net1]; call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_net
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_net2]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_net
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_net3]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_net
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_fs1];  call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_fs
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_fs2];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_fs
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_fs3];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_fs
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_os1];  call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_os
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_os2];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_os
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_os3];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_os
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_math1]; call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_math
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_math2]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_math
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_math3]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_math
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_uefi1];call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_uefi
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_uefi2];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_uefi
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_uefi3];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_uefi
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_sync1];call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_sync
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_sync2];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_sync
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_sync3];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_sync
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_json2];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_json
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_json3];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_json
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_regex2];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_regex
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_regex3];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_regex
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_crypto1];call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_crypto
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_crypto2];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_crypto
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_crypto3];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_crypto
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_enc1];   call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_enc
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_enc2];   call slice_eq_cstr; test eax, eax; jnz .Lmi_is_enc
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_enc3];   call slice_eq_cstr; test eax, eax; jnz .Lmi_is_enc
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_time1];  call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_time
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_time2];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_time
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_time3];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_time
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_rand1];  call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_rand
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_rand2];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_rand
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_rand3];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_rand
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_path1];  call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_path
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_path2];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_path
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_path3];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_path
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_gzip1];  call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_gzip
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_gzip2];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_gzip
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_gzip3];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_gzip
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_tls1];   call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_tls
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_tls2];   call slice_eq_cstr; test eax, eax; jnz .Lmi_is_tls
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_tls3];   call slice_eq_cstr; test eax, eax; jnz .Lmi_is_tls
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_uuid1]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_uuid
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_uuid2]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_uuid
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_uuid3]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_uuid
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_bits1]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_bits
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_bits2]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_bits
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_bits3]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_bits
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_bytes1];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_bytes
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_bytes2];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_bytes
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_bytes3];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_bytes
    # Bare "json" / "regex": honor explicit [dependencies] in luma.toml before falling back to builtin
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_json1];call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_json
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_regex1];call slice_eq_cstr; test eax, eax; jnz .Lmi_chk_regex
.Lmi_pkg_path:
    mov qword ptr [rip + g_pkg_error], 0
    mov rbx, qword ptr [rip + md_path_len]
    mov rdi, qword ptr [rsp + 16]
    mov rsi, qword ptr [rsp + 8]
    mov rdx, qword ptr [rsp]
    shl rdi, MOD_SHIFT
    lea rax, [rip + g_mod_tab]
    add rdi, rax
    mov qword ptr [rsp + 16], rdi
    mov rdi, qword ptr [rdi + MOD_OFF_KEY]
    call mod_resolve
    pop rdx
    pop rsi
    pop rdi
    test rax, rax
    jz .Lmi_fail
    mov rcx, rax
    call pkg_import
    test rax, rax
    jz .Lmi_pkg_fail
    mov qword ptr [rip + g_mod_last_path], rax
    mov r12, qword ptr [rip + g_mod_count]
    mov rdi, rax
    mov rsi, rax
    push rdx
    call mod_add
    pop rdx
    test rax, rax
    js .Lmi_ret
    cmp rax, r12
    jb .Lmi_seen
    shl r12, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov qword ptr [rcx + r12 + MOD_OFF_PKG], rdx
    jmp .Lmi_ret
.Lmi_seen:
    mov qword ptr [rip + md_path_len], rbx  # already loaded: drop the new copy of its path
    jmp .Lmi_ret
.Lmi_chk_net:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_net:
    add rsp, 24
    mov eax, MOD_BUILTIN_NET
    jmp .Lmi_ret
.Lmi_chk_fs:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_fs:
    add rsp, 24
    mov eax, MOD_BUILTIN_FS
    jmp .Lmi_ret
.Lmi_chk_os:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_os:
    add rsp, 24
    mov eax, MOD_BUILTIN_OS
    jmp .Lmi_ret
.Lmi_chk_math:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_math:
    add rsp, 24
    mov eax, MOD_BUILTIN_MATH
    jmp .Lmi_ret
.Lmi_chk_uefi:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_uefi:
    add rsp, 24
    mov eax, MOD_BUILTIN_UEFI
    jmp .Lmi_ret
.Lmi_chk_sync:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_sync:
    add rsp, 24
    mov eax, MOD_BUILTIN_SYNC
    jmp .Lmi_ret
.Lmi_chk_json:
    mov rdi, qword ptr [rsp + 16]
    mov rsi, qword ptr [rsp + 8]
    mov rdx, qword ptr [rsp]
    call pkg_has_dep
    test eax, eax
    jnz .Lmi_pkg_path
.Lmi_is_json:
    add rsp, 24
    mov eax, MOD_BUILTIN_JSON
    jmp .Lmi_ret
.Lmi_chk_regex:
    mov rdi, qword ptr [rsp + 16]
    mov rsi, qword ptr [rsp + 8]
    mov rdx, qword ptr [rsp]
    call pkg_has_dep
    test eax, eax
    jnz .Lmi_pkg_path
.Lmi_is_regex:
    add rsp, 24
    mov eax, MOD_BUILTIN_REGEX
    jmp .Lmi_ret
.Lmi_chk_crypto:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_crypto:
    add rsp, 24
    mov eax, MOD_BUILTIN_CRYPTO
    jmp .Lmi_ret
.Lmi_chk_enc:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_enc:
    add rsp, 24
    mov eax, MOD_BUILTIN_ENCODING
    jmp .Lmi_ret
.Lmi_chk_time:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_time:
    add rsp, 24
    mov eax, MOD_BUILTIN_TIME
    jmp .Lmi_ret
.Lmi_chk_rand:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_rand:
    add rsp, 24
    mov eax, MOD_BUILTIN_RAND
    jmp .Lmi_ret
.Lmi_chk_path:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_path:
    add rsp, 24
    mov eax, MOD_BUILTIN_PATH
    jmp .Lmi_ret
.Lmi_chk_gzip:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_gzip:
    add rsp, 24
    mov eax, MOD_BUILTIN_GZIP
    jmp .Lmi_ret
.Lmi_chk_tls:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rsp + 8]; mov rdx, qword ptr [rsp]
    call pkg_has_dep; test eax, eax; jnz .Lmi_pkg_path
.Lmi_is_tls:
    add rsp, 24
    mov eax, MOD_BUILTIN_TLS
    jmp .Lmi_ret
.Lmi_is_uuid:
    add rsp, 24
    mov eax, MOD_BUILTIN_UUID
    jmp .Lmi_ret
.Lmi_is_bits:
    add rsp, 24
    mov eax, MOD_BUILTIN_BITS
    jmp .Lmi_ret
.Lmi_is_bytes:
    add rsp, 24
    mov eax, MOD_BUILTIN_BYTES
    jmp .Lmi_ret
.Lmi_fail:
    lea rax, [rip + .Lmd_empty]
    mov qword ptr [rip + g_mod_last_path], rax
.Lmi_pkg_fail:
    mov rax, -1
.Lmi_ret:
    pop r12
    pop rbx
    ret

# mod_set(edi=module id): names of this module become visible, and messages point into its file
.global mod_set
mod_set:
    mov eax, edi
    mov qword ptr [rip + g_cur_mod], rax
# mod_view(edi=module id): messages point into this module's file
.global mod_view
mod_view:
    mov eax, edi
    shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    add rax, rcx
    mov rcx, qword ptr [rax + MOD_OFF_DISP]
    mov qword ptr [rip + g_src_path], rcx
    mov rcx, qword ptr [rax + MOD_OFF_TEXT]
    mov qword ptr [rip + g_src_text], rcx
    mov rcx, qword ptr [rax + MOD_OFF_LEN]
    mov qword ptr [rip + g_src_len], rcx
    ret

# mod_scan_imports(edi=mod_id): discover top-level `import ... from "<path>"` targets
# during Phase 1 BFS lexing, calling mod_import and recording user-module dependency edges.
mod_scan_imports:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12d, edi                           # r12 = mod_id
    mov eax, dword ptr [rip + md_dep_count]
    lea rcx, [rip + md_dep_start]
    mov dword ptr [rcx + r12 * 4], eax
    mov rax, r12
    shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov ebx, dword ptr [rcx + rax + MOD_OFF_TOK0]
    mov r13d, dword ptr [rcx + rax + MOD_OFF_TOK1]
    xor r14d, r14d                          # brace depth
.Lmsi_loop:
    cmp rbx, r13
    jae .Lmsi_done
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edx, dword ptr [rax + TOK_OFF_KIND]
    cmp edx, TOK_LBRACE
    jne 1f
    inc r14d
    jmp .Lmsi_next
1:  cmp edx, TOK_RBRACE
    jne 2f
    test r14d, r14d
    jz .Lmsi_next
    dec r14d
    jmp .Lmsi_next
2:  cmp edx, TOK_IMPORT
    jne .Lmsi_next
    test r14d, r14d
    jnz .Lmsi_next
    lea r15, [rbx + 1]
.Lmsi_imp_scan:
    cmp r15, r13
    jae .Lmsi_next
    mov rax, r15
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edx, dword ptr [rax + TOK_OFF_KIND]
    cmp edx, TOK_SEMI;   je .Lmsi_next
    cmp edx, TOK_EOF;    je .Lmsi_next
    cmp edx, TOK_IMPORT; je .Lmsi_next
    cmp edx, TOK_FN;     je .Lmsi_next
    cmp edx, TOK_STRUCT; je .Lmsi_next
    cmp edx, TOK_ENUM;   je .Lmsi_next
    cmp edx, TOK_IDENT
    jne .Lmsi_imp_inc
    cmp dword ptr [rax + TOK_OFF_LEN], 4
    jne .Lmsi_imp_inc
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, 4
    lea rdx, [rip + .Lmd_from]
    call slice_eq_cstr
    test eax, eax
    jz .Lmsi_imp_inc
    lea rcx, [r15 + 1]
    cmp rcx, r13
    jae .Lmsi_next
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    cmp dword ptr [rcx + TOK_OFF_KIND], TOK_STRING
    jne .Lmsi_imp_inc
    mov edx, dword ptr [rcx + TOK_OFF_LEN]
    cmp edx, 2
    jb .Lmsi_next
    mov rsi, qword ptr [rcx + TOK_OFF_PTR]
    inc rsi
    sub edx, 2
    mov edi, r12d
    call mod_import
    test rax, rax
    js .Lmsi_next
    cmp rax, MOD_MAX
    jae .Lmsi_next
    mov rcx, qword ptr [rip + md_dep_count]
    cmp rcx, IMP_MAX
    jae .Lmsi_next
    mov rdx, qword ptr [rip + md_deps]
    mov dword ptr [rdx + rcx * 4], eax
    inc rcx
    mov qword ptr [rip + md_dep_count], rcx
    jmp .Lmsi_next
.Lmsi_imp_inc:
    inc r15
    jmp .Lmsi_imp_scan
.Lmsi_next:
    inc rbx
    jmp .Lmsi_loop
.Lmsi_done:
    mov eax, dword ptr [rip + md_dep_count]
    lea rcx, [rip + md_dep_end]
    mov dword ptr [rcx + r12 * 4], eax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# mod_parse_dfs(edi=mod_id) -> eax (0 ok, -1 err)
# Post-order DFS parsing: dependencies are parsed before the importing module.
mod_parse_dfs:
    push rbx
    push r12
    push r13
    mov r12d, edi                           # r12 = mod_id
    lea rax, [rip + md_parsed]
    cmp byte ptr [rax + r12], 0
    jne .Lmpd_ok
    mov byte ptr [rax + r12], 1             # mark visited before recursing to break cycles
    lea rcx, [rip + md_dep_start]
    mov ebx, dword ptr [rcx + r12 * 4]
    lea rcx, [rip + md_dep_end]
    mov r13d, dword ptr [rcx + r12 * 4]
.Lmpd_deps:
    cmp rbx, r13
    jae .Lmpd_self
    mov rax, qword ptr [rip + md_deps]
    mov edi, dword ptr [rax + rbx * 4]
    lea rcx, [rip + md_parsed]
    cmp byte ptr [rcx + rdi], 0
    jne .Lmpd_dep_next
    call mod_parse_dfs
    test eax, eax
    jnz .Lmpd_err
.Lmpd_dep_next:
    inc rbx
    jmp .Lmpd_deps
.Lmpd_self:
    mov edi, r12d
    call mod_set
    mov eax, dword ptr [rip + g_imp_count]
    lea rcx, [rip + g_mod_imp_start]
    mov dword ptr [rcx + r12 * 4], eax
    mov eax, dword ptr [rip + g_tok_count]
    lea rcx, [rip + md_synth_tok0]
    mov dword ptr [rcx + r12 * 4], eax
    mov qword ptr [rip + md_parsing_mod], r12
    mov rcx, r12
    shl rcx, MOD_SHIFT
    lea rdx, [rip + g_mod_tab]
    mov edi, dword ptr [rdx + rcx + MOD_OFF_TOK0]
    mov esi, r12d
    call parser_module
    mov qword ptr [rip + md_parsing_mod], 0
    mov eax, dword ptr [rip + g_tok_count]
    lea rcx, [rip + md_synth_tok1]
    mov dword ptr [rcx + r12 * 4], eax
    # Restore lexed TOK1 so [MOD_OFF_TOK0, MOD_OFF_TOK1) stays monotone and disjoint
    lea rcx, [rip + md_lex_tok1]
    mov eax, dword ptr [rcx + r12 * 4]
    mov rcx, r12
    shl rcx, MOD_SHIFT
    lea rdx, [rip + g_mod_tab]
    mov dword ptr [rdx + rcx + MOD_OFF_TOK1], eax
    mov eax, dword ptr [rip + g_imp_count]
    lea rcx, [rip + g_mod_imp_end]
    mov dword ptr [rcx + r12 * 4], eax
    cmp qword ptr [rip + g_err_count], 0
    jne .Lmpd_err
.Lmpd_ok:
    xor eax, eax
    jmp .Lmpd_ret
.Lmpd_err:
    mov eax, -1
.Lmpd_ret:
    pop r13
    pop r12
    pop rbx
    ret

# mod_of_tok(edi=token idx) -> eax = module the token belongs to (0 for synthesized tokens).
# Modules own ascending token ranges, and most questions come in order: start at the last answer.
.global mod_of_tok
mod_of_tok:
    mov rcx, qword ptr [rip + g_mod_count]
    cmp edi, dword ptr [rip + md_lex_tok_end]
    jae .Lmot_synth
    lea rdx, [rip + g_mod_tab]
    lea r8, [rip + md_lex_tok1]
    mov eax, dword ptr [rip + md_tok_mod]
    cmp rax, rcx
    jae 3f
    shl rax, MOD_SHIFT
    add rdx, rax
    shr rax, MOD_SHIFT
    cmp edi, dword ptr [rdx + MOD_OFF_TOK0]
    jae 1f
    lea rdx, [rip + g_mod_tab]
3:  xor eax, eax
1:  cmp rax, rcx
    jae 8f
    cmp edi, dword ptr [rdx + MOD_OFF_TOK0]
    jb 2f
    cmp edi, dword ptr [r8 + rax * 4]
    jb 9f
2:  inc eax
    add rdx, 1 << MOD_SHIFT
    jmp 1b
8:  xor eax, eax
    ret
9:  mov dword ptr [rip + md_tok_mod], eax
    ret
.Lmot_synth:
    lea rdx, [rip + md_synth_tok0]
    lea r8, [rip + md_synth_tok1]
    xor eax, eax
1:  cmp rax, rcx
    jae 2f
    cmp edi, dword ptr [rdx + rax * 4]
    jb 3f
    cmp edi, dword ptr [r8 + rax * 4]
    jb 4f
3:  inc eax
    jmp 1b
2:  mov eax, dword ptr [rip + md_parsing_mod]
4:  ret

# mod_resolve(rdi=importing file's path, rsi=import path ptr, rdx=len) -> rax = normalized path
# (stored in md_paths) of the import relative to the importing file's directory, with `.lm` added
# when missing; 0 when the path is empty or too long
.global mod_resolve
mod_resolve:
    call mod_ensure_bufs
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    mov r13, rdx
    lea r14, [rip + md_raw]
    xor r15d, r15d
    test r13, r13
    jz .Lmr_fail
    cmp byte ptr [r12], '/'
    je .Lmr_spec
    cmp byte ptr [r12], 92                  # '\\'
    je .Lmr_spec
    cmp r13, 2
    jb .Lmr_rel
    cmp byte ptr [r12 + 1], ':'             # Windows drive path e.g. C:\...
    je .Lmr_spec
.Lmr_rel:
    mov rbx, rdi
    call cstr_len
.Lmr_dir:
    test rax, rax
    jz .Lmr_spec
    cmp byte ptr [rbx + rax - 1], '/'
    je .Lmr_dir_copy
    cmp byte ptr [rbx + rax - 1], 92        # '\\'
    je .Lmr_dir_copy
    dec rax
    jmp .Lmr_dir
.Lmr_dir_copy:
    cmp rax, MD_RAW_CAP / 2
    ja .Lmr_fail
    mov r15, rax
    mov rdi, r14
    mov rsi, rbx
    mov rdx, rax
    call mem_copy
.Lmr_spec:
    lea rax, [r15 + r13]
    cmp rax, MD_RAW_CAP - 8
    ja .Lmr_fail
    lea rdi, [r14 + r15]
    mov rsi, r12
    mov rdx, r13
    call mem_copy
    add r15, r13
    cmp r13, 3
    jb .Lmr_ext
    cmp word ptr [r14 + r15 - 3], 0x6C2E    # ".l"
    jne .Lmr_ext
    cmp byte ptr [r14 + r15 - 1], 'm'
    je .Lmr_norm
.Lmr_ext:
    mov byte ptr [r14 + r15], '.'
    mov byte ptr [r14 + r15 + 1], 'l'
    mov byte ptr [r14 + r15 + 2], 'm'
    add r15, 3
.Lmr_norm:
    mov byte ptr [r14 + r15], 0
    # Normalize Windows backslashes '\\' to '/' before path component cleanup
    xor ecx, ecx
.Lmr_bs:
    cmp rcx, r15
    jae .Lmr_bs_done
    cmp byte ptr [r14 + rcx], 92
    jne 1f
    mov byte ptr [r14 + rcx], '/'
1:  inc rcx
    jmp .Lmr_bs
.Lmr_bs_done:
    mov rax, qword ptr [rip + md_path_len]
    cmp rax, MD_PATH_CAP - MD_RAW_CAP - 8
    ja .Lmr_fail
    mov rbx, qword ptr [rip + md_paths]
    add rbx, rax                            # output
    xor ecx, ecx                            # output length
    xor r8d, r8d                            # components kept
    xor esi, esi                            # input position
    cmp byte ptr [r14], '/'
    jne .Lmr_loop
    mov byte ptr [rbx], '/'
    mov ecx, 1
.Lmr_loop:
    cmp byte ptr [r14 + rsi], '/'
    jne .Lmr_comp
    inc rsi
    jmp .Lmr_loop
.Lmr_comp:
    cmp byte ptr [r14 + rsi], 0
    je .Lmr_end
    mov rdi, rsi
.Lmr_scan:
    mov al, byte ptr [r14 + rdi]
    test al, al
    jz .Lmr_have
    cmp al, '/'
    je .Lmr_have
    inc rdi
    jmp .Lmr_scan
.Lmr_have:
    mov rdx, rdi
    sub rdx, rsi
    cmp rdx, 1
    jne .Lmr_chk_up
    cmp byte ptr [r14 + rsi], '.'
    je .Lmr_next
.Lmr_chk_up:
    xor r10d, r10d
    cmp rdx, 2
    jne .Lmr_push
    cmp word ptr [r14 + rsi], 0x2E2E        # ".."
    jne .Lmr_push
    mov r10d, 1
    test r8, r8
    jz .Lmr_up_top
    lea r9, [rip + md_dotdot]
    cmp byte ptr [r9 + r8 - 1], 0
    jne .Lmr_push
    # Only collapse P/.. -> Q when P/.. and Q resolve to the same directory
    # (or P/.. does not exist on disk yet, e.g. unsaved LSP paths) (#692).
    mov r12, rcx                            # save output len (len of P)
    mov r13, r8                             # save component count
    push rsi                                # save input component start
    push rdi                                # save input component end
    sub rsp, 48                             # [rsp+0..15]=stat(P/..), [rsp+16..31]=stat(Q), [rsp+32..35]=drv, [rsp+40]=saved byte
    lea rax, [rbx + r12]
    mov byte ptr [rax], '/'
    mov byte ptr [rax + 1], '.'
    mov byte ptr [rax + 2], '.'
    mov byte ptr [rax + 3], 0
    mov rdi, rbx
    mov rsi, rsp
    call sys_stat_dev_ino
    test rax, rax
    js .Lmr_up_collapse                     # P/.. not on disk: fall back to textual collapse

    lea r9, [rip + md_starts]
    mov r15d, dword ptr [r9 + r13 * 4 - 4]  # prev_len = len(Q)
    test r15d, r15d
    jnz .Lmr_up_nonempty
    lea rdi, [rip + .Lmd_dot]               # Q is empty -> "."
    lea rsi, [rsp + 16]
    call sys_stat_dev_ino
    jmp .Lmr_up_cmp
.Lmr_up_nonempty:
    cmp r15d, 2
    jne .Lmr_up_trunc
    cmp byte ptr [rbx + 1], ':'
    jne .Lmr_up_trunc
    mov al, byte ptr [rbx]                  # Windows drive root "X:/"
    mov byte ptr [rsp + 32], al
    mov byte ptr [rsp + 33], ':'
    mov byte ptr [rsp + 34], '/'
    mov byte ptr [rsp + 35], 0
    lea rdi, [rsp + 32]
    lea rsi, [rsp + 16]
    call sys_stat_dev_ino
    jmp .Lmr_up_cmp
.Lmr_up_trunc:
    movzx eax, byte ptr [rbx + r15]
    mov byte ptr [rsp + 40], al
    mov byte ptr [rbx + r15], 0
    mov rdi, rbx
    lea rsi, [rsp + 16]
    call sys_stat_dev_ino
    movzx ecx, byte ptr [rsp + 40]
    mov byte ptr [rbx + r15], cl
.Lmr_up_cmp:
    test rax, rax
    js .Lmr_up_keep                         # P/.. exists but Q does not -> keep ".."
    mov rax, qword ptr [rsp]
    cmp rax, qword ptr [rsp + 16]           # st_dev match?
    jne .Lmr_up_keep
    mov rax, qword ptr [rsp + 8]
    cmp rax, qword ptr [rsp + 24]           # st_ino match?
    jne .Lmr_up_keep
.Lmr_up_collapse:
    add rsp, 48
    pop rdi
    pop rsi
    lea r9, [rip + md_starts]
    mov ecx, dword ptr [r9 + r13 * 4 - 4]
    lea r8, [r13 - 1]
    jmp .Lmr_next
.Lmr_up_keep:
    add rsp, 48
    pop rdi
    pop rsi
    mov rcx, r12
    mov r8, r13
    mov r10d, 1
    jmp .Lmr_push
.Lmr_up_top:
    cmp byte ptr [r14], '/'
    je .Lmr_next
.Lmr_push:
    cmp r8, MD_DEPTH_MAX
    jae .Lmr_fail
    lea r9, [rip + md_starts]
    mov dword ptr [r9 + r8 * 4], ecx
    lea r9, [rip + md_dotdot]
    mov byte ptr [r9 + r8], r10b
    inc r8
    test rcx, rcx
    jz .Lmr_copy
    cmp byte ptr [rbx + rcx - 1], '/'
    je .Lmr_copy
    mov byte ptr [rbx + rcx], '/'
    inc rcx
.Lmr_copy:
    mov r11, rsi
.Lmr_copy_loop:
    cmp r11, rdi
    jae .Lmr_next
    mov al, byte ptr [r14 + r11]
    mov byte ptr [rbx + rcx], al
    inc rcx
    inc r11
    jmp .Lmr_copy_loop
.Lmr_next:
    mov rsi, rdi
    jmp .Lmr_loop
.Lmr_end:
    mov byte ptr [rbx + rcx], 0
    inc rcx
    add qword ptr [rip + md_path_len], rcx
    mov rax, rbx
    jmp .Lmr_ret
.Lmr_fail:
    xor eax, eax
.Lmr_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

SEC_RODATA
.Lmd_empty:     .asciz ""
.Lmd_dot:       .asciz "."
.Lmd_from:      .asciz "from"
.Lmd_net1:      .asciz "net"
.Lmd_net2:      .asciz "std/net"
.Lmd_net3:      .asciz "luma/net"
.Lmd_fs1:       .asciz "fs"
.Lmd_fs2:       .asciz "std/fs"
.Lmd_fs3:       .asciz "luma/fs"
.Lmd_os1:       .asciz "os"
.Lmd_os2:       .asciz "std/os"
.Lmd_os3:       .asciz "luma/os"
.Lmd_math1:     .asciz "math"
.Lmd_math2:     .asciz "std/math"
.Lmd_math3:     .asciz "luma/math"
.Lmd_uefi1:     .asciz "uefi"
.Lmd_uefi2:     .asciz "std/uefi"
.Lmd_uefi3:     .asciz "luma/uefi"
.Lmd_sync1:     .asciz "sync"
.Lmd_sync2:     .asciz "std/sync"
.Lmd_sync3:     .asciz "luma/sync"
.Lmd_json1:     .asciz "json"
.Lmd_json2:     .asciz "std/json"
.Lmd_json3:     .asciz "luma/json"
.Lmd_regex1:    .asciz "regex"
.Lmd_regex2:    .asciz "std/regex"
.Lmd_regex3:    .asciz "luma/regex"
.Lmd_crypto1:   .asciz "crypto"
.Lmd_crypto2:   .asciz "std/crypto"
.Lmd_crypto3:   .asciz "luma/crypto"
.Lmd_enc1:      .asciz "encoding"
.Lmd_enc2:      .asciz "std/encoding"
.Lmd_enc3:      .asciz "luma/encoding"
.Lmd_time1:     .asciz "time"
.Lmd_time2:     .asciz "std/time"
.Lmd_time3:     .asciz "luma/time"
.Lmd_rand1:     .asciz "rand"
.Lmd_rand2:     .asciz "std/rand"
.Lmd_rand3:     .asciz "luma/rand"
.Lmd_path1:     .asciz "path"
.Lmd_path2:     .asciz "std/path"
.Lmd_path3:     .asciz "luma/path"
.Lmd_gzip1:     .asciz "gzip"
.Lmd_gzip2:     .asciz "std/gzip"
.Lmd_gzip3:     .asciz "luma/gzip"
.Lmd_tls1:      .asciz "tls"
.Lmd_tls2:      .asciz "std/tls"
.Lmd_tls3:      .asciz "luma/tls"
.Lmd_uuid1:    .asciz "uuid"
.Lmd_uuid2:    .asciz "std/uuid"
.Lmd_uuid3:    .asciz "luma/uuid"
.Lmd_bits1:    .asciz "bits"
.Lmd_bits2:    .asciz "std/bits"
.Lmd_bits3:    .asciz "luma/bits"
.Lmd_bytes1:   .asciz "bytes"
.Lmd_bytes2:   .asciz "std/bytes"
.Lmd_bytes3:   .asciz "luma/bytes"
.Lmd_err_too_large: .asciz "source file exceeds the 256 MiB size limit"
