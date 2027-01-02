# compiler/project/lsp.s - Luma language server (LSP 3.17)
# JSON-RPC 2.0 over stdio: initialize, didOpen/didChange/didSave/didClose,
# publishDiagnostics, hover, definition, references, formatting, documentSymbol, completion, shutdown/exit.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ LSP_IN_CAP,        524288          # 512 KiB max incoming JSON-RPC message
.equ LSP_DOC_CAP,       524288          # 512 KiB open document source buffer
.equ LSP_OUT_CAP,       2 * LSP_DOC_CAP + 4096  # escaped formatting edit plus JSON envelope
.equ LSP_RBUF_CAP,      4096            # 4 KiB stdin read buffer
.equ LSP_CACHE_CAP,     8388608         # 8 MiB for open URIs and source text
.equ LSP_URI_CAP,       2048
.equ LSP_SC_SLOTS,      16
.equ LSP_SC_SLOT_SZ,    65536
.equ LSP_SC_ENT_OFF,    2064
.equ LSP_SC_ENT_SZ,     80
.equ LSP_SC_MAX_FNS,    700
.equ LSP_SC_CAP,        LSP_SC_SLOTS * LSP_SC_SLOT_SZ

SEC_BSS
.p2align 3
lsp_rbuf:       .quad 0
lsp_rpos:       .quad 0
lsp_rlen:       .quad 0

lsp_in_buf:     .quad 0
lsp_in_len:     .quad 0
lsp_out_desc:
lsp_out_buf:    .quad 0
lsp_out_len:    .quad 0
lsp_out_cap:    .quad 0
lsp_out_overflow:.quad 0

lsp_doc_uri:    .space LSP_URI_CAP
lsp_doc_uri_len:.quad 0
lsp_saved_uri:  .space LSP_URI_CAP
lsp_saved_uri_len:.quad 0
lsp_doc_path:   .space LSP_URI_CAP
lsp_doc_buf:    .quad 0
lsp_doc_len:    .quad 0
lsp_fmt_buf:    .quad 0
lsp_sym_cache:  .quad 0
lsp_manifest_tmp:.space LSP_URI_CAP + 16
lsp_seen_toks:  .space 256 * 8
lsp_seen_cnt:   .quad 0
lsp_cmp_line:   .quad 0
lsp_cmp_col:    .quad 0

lsp_hdr_line:   .space 256
lsp_id_ptr:     .quad 0
lsp_id_len:     .quad 0
lsp_method_buf: .space 128
lsp_method_len: .quad 0
lsp_tmp_str:    .space 2048
lsp_hover_buf:  .space 8192
lsp_hv_desc:
lsp_hv_ptr:     .quad 0
lsp_hover_len:  .quad 0
lsp_hv_cap:     .quad 0
lsp_hv_overflow:.quad 0
lsp_state:      .quad 0                    # 0=new, 1=initialized, 2=shut down (#585)
lsp_shutdown:   .quad 0
lsp_docs:       .quad 0
lsp_used:       .quad 0
lsp_active:     .quad 0
lsp_analyzed_ok:.quad 0                    # sema ran for the active document

.equ LBUF_PTR,  0
.equ LBUF_LEN,  8
.equ LBUF_CAP,  16
.equ LBUF_OVF,  24

SEC_TEXT

lsp_ensure_bufs:
    cmp qword ptr [rip + lsp_rbuf], 0
    jne .Lleb_done
    mov rdi, LSP_RBUF_CAP + LSP_IN_CAP + LSP_OUT_CAP + LSP_DOC_CAP + LSP_DOC_CAP + LSP_CACHE_CAP + LSP_SC_CAP
    call sys_mmap_anon
    test rax, rax
    jg 2f
    jmp fatal_arena_oom                     # #796: fail cleanly on allocation failure
2:  mov qword ptr [rip + lsp_rbuf], rax
    add rax, LSP_RBUF_CAP
    mov qword ptr [rip + lsp_in_buf], rax
    add rax, LSP_IN_CAP
    mov qword ptr [rip + lsp_out_buf], rax
    mov qword ptr [rip + lsp_out_cap], LSP_OUT_CAP - 1
    add rax, LSP_OUT_CAP
    mov qword ptr [rip + lsp_doc_buf], rax
    add rax, LSP_DOC_CAP
    mov qword ptr [rip + lsp_fmt_buf], rax
    add rax, LSP_DOC_CAP
    mov qword ptr [rip + lsp_docs], rax
    add rax, LSP_CACHE_CAP
    mov qword ptr [rip + lsp_sym_cache], rax
    lea rax, [rip + lsp_hover_buf]
    mov qword ptr [rip + lsp_hv_ptr], rax
    mov qword ptr [rip + lsp_hv_cap], 8190
.Lleb_done:
    ret

# ==============================================================================
# Entrypoint: lsp_run() -> eax (0 if shutdown received, 1 otherwise)
# ==============================================================================
.global lsp_run
lsp_run:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    call lsp_ensure_bufs
    mov qword ptr [rip + lsp_rpos], 0
    mov qword ptr [rip + lsp_rlen], 0
    mov qword ptr [rip + lsp_state], 0
    mov qword ptr [rip + lsp_shutdown], 0
    mov qword ptr [rip + lsp_used], 0
    mov qword ptr [rip + lsp_active], 0
    mov qword ptr [rip + g_lsp_mode], 1

.Llsp_main_loop:
    call lsp_read_msg
    test rax, rax
    jle .Llsp_eof
    mov qword ptr [rip + lsp_in_len], rax
    mov qword ptr [rip + lsp_id_ptr], 0
    mov qword ptr [rip + lsp_id_len], 0

    # Validate JSON syntax (#585)
    mov rdi, qword ptr [rip + lsp_in_buf]
    mov rsi, rdi
    add rsi, qword ptr [rip + lsp_in_len]
    call json_validate
    test eax, eax
    jnz .Llsp_json_ok
    call lsp_out_reset
    lea rdi, [rip + .Lr_err_parse]; call lsp_out_cstr
    call lsp_send_buf
    jmp .Llsp_main_loop

.Llsp_json_ok:
    # Top-level JSON-RPC message must be an object (#585)
    mov rdi, qword ptr [rip + lsp_in_buf]
    mov rsi, rdi
    add rsi, qword ptr [rip + lsp_in_len]
1:  cmp rdi, rsi; jae .Llsp_bad_req_null
    movzx eax, byte ptr [rdi]
    cmp al, ' '; je 2f; cmp al, 9; je 2f; cmp al, 10; je 2f; cmp al, 13; je 2f
    cmp al, '{'; jne .Llsp_bad_req_null
    jmp 3f
2:  inc rdi; jmp 1b
3:
    # Extract optional "id" as an in-place slice in lsp_in_buf (#587)
    mov rdi, qword ptr [rip + lsp_in_buf]
    mov rsi, rdi
    add rsi, qword ptr [rip + lsp_in_len]
    lea rdx, [rip + .Ls_k_id]
    call json_find_obj_key
    test rax, rax
    jz .Llsp_get_method
    mov r12, rax
    mov rdi, rax
    mov rsi, qword ptr [rip + lsp_in_buf]
    add rsi, qword ptr [rip + lsp_in_len]
    call json_raw_span
    test rax, rax
    jz .Llsp_get_method
    mov qword ptr [rip + lsp_id_ptr], r12
    mov qword ptr [rip + lsp_id_len], rax

.Llsp_get_method:
    # Extract top-level "method"
    mov rdi, qword ptr [rip + lsp_in_buf]
    mov rsi, rdi
    add rsi, qword ptr [rip + lsp_in_len]
    lea rdx, [rip + .Ls_k_method]
    call json_find_obj_key
    test rax, rax
    jz .Llsp_no_method
    mov rdi, rax
    lea rsi, [rip + lsp_method_buf]
    mov edx, 127
    call json_extract_str
    test rax, rax; js .Llsp_no_method
    mov qword ptr [rip + lsp_method_len], rax

    # `exit` is valid in every lifecycle state (#585)
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_exit];          call cstr_eq; test eax, eax; jnz .Lh_exit

    # Lifecycle check: before `initialize` (#585)
    cmp qword ptr [rip + lsp_state], 0
    jne .Llsp_chk_shutdown
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_initialize];    call cstr_eq; test eax, eax; jnz .Lh_initialize_req
    cmp qword ptr [rip + lsp_id_len], 0
    je .Llsp_main_loop                      # ignore notifications before initialize
    lea rdi, [rip + .Lr_err_noinit]
    call lsp_begin_reply
    call lsp_send_buf
    jmp .Llsp_main_loop

.Llsp_chk_shutdown:
    # Lifecycle check: after `shutdown` (#585)
    cmp qword ptr [rip + lsp_state], 2
    jne .Llsp_dispatch
    cmp qword ptr [rip + lsp_id_len], 0
    je .Llsp_main_loop                      # ignore notifications after shutdown
    lea rdi, [rip + .Lr_err_inval]
    call lsp_begin_reply
    call lsp_send_buf
    jmp .Llsp_main_loop

.Llsp_no_method:
    cmp qword ptr [rip + lsp_id_len], 0
    je .Llsp_bad_req_null
    lea rdi, [rip + .Lr_err_inval]
    call lsp_begin_reply
    call lsp_send_buf
    jmp .Llsp_main_loop

.Llsp_bad_req_null:
    call lsp_out_reset
    lea rdi, [rip + .Lr_err_inval_null]; call lsp_out_cstr
    call lsp_send_buf
    jmp .Llsp_main_loop

.Llsp_dispatch:
    # Notifications (no id required)
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_initialized];   call cstr_eq; test eax, eax; jnz .Llsp_main_loop
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_didOpen];       call cstr_eq; test eax, eax; jnz .Lh_did_open
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_didChange];     call cstr_eq; test eax, eax; jnz .Lh_did_change
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_didSave];       call cstr_eq; test eax, eax; jnz .Lh_did_save
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_didClose];      call cstr_eq; test eax, eax; jnz .Lh_did_close

    # All remaining methods are requests: ignore if missing "id" (#587)
    cmp qword ptr [rip + lsp_id_len], 0
    je .Llsp_main_loop

    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_initialize];    call cstr_eq; test eax, eax; jnz .Lh_initialize
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_shutdown];      call cstr_eq; test eax, eax; jnz .Lh_shutdown
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_hover];         call cstr_eq; test eax, eax; jnz .Lh_hover
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_definition];    call cstr_eq; test eax, eax; jnz .Lh_definition
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_references];    call cstr_eq; test eax, eax; jnz .Lh_references
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_formatting];    call cstr_eq; test eax, eax; jnz .Lh_formatting
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_docSymbol];     call cstr_eq; test eax, eax; jnz .Lh_doc_symbol
    lea rdi, [rip + lsp_method_buf]
    lea rsi, [rip + .Lm_completion];    call cstr_eq; test eax, eax; jnz .Lh_completion

    # Unknown method with an "id": send MethodNotFound (-32601)
    lea rdi, [rip + .Lr_err_nofn]
    call lsp_begin_reply
    call lsp_send_buf
    jmp .Llsp_main_loop

.Lh_exit:
.Llsp_eof:
    mov qword ptr [rip + g_lsp_mode], 0
    mov eax, 1
    cmp qword ptr [rip + lsp_shutdown], 0
    je 1f
    xor eax, eax
1:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# ==============================================================================
# Handlers
# ==============================================================================

.Lh_initialize_req:
    cmp qword ptr [rip + lsp_id_len], 0
    je .Llsp_main_loop                      # ignore initialize without id (#587)
    mov qword ptr [rip + lsp_state], 1
.Lh_initialize:
    lea rdi, [rip + .Lr_init_pre]; call lsp_begin_reply
    lea rdi, [rip + g_luma_version_str]; call cstr_len
    lea rdi, [rip + g_luma_version_str]; mov rsi, rax; call lsp_out_json_str
    lea rdi, [rip + .Lr_init_post]; call lsp_out_cstr
    call lsp_send_buf
    jmp .Llsp_main_loop

.Lh_shutdown:
    mov qword ptr [rip + lsp_shutdown], 1
    mov qword ptr [rip + lsp_state], 2
    call lsp_send_null_result
    jmp .Llsp_main_loop

# Each entry contains a header, NUL-terminated source and the exact URI.
# The lexer can borrow imported text until the next cache edit.
.equ LD_URI,    0
.equ LD_TEXT,   8
.equ LD_DEV,    16
.equ LD_INO,    24
.equ LD_FLAGS,  32                         # bit 0 = unusable (bad edit, #307)
.equ LD_DHASH,  40                         # 64-bit diagnostic hash (#170)
.equ LD_DATA,   48
.equ LD_FIXED,  LD_DATA + 1                 # header and text terminator

# lsp_lookup() -> rax=record or zero, rdx=textDocument or zero for invalid URI.
lsp_lookup:
    push rbx
    push r12
    push r13
    call lsp_get_params
    test rax, rax; jz .Llookup_invalid
    mov r12, qword ptr [rip + lsp_in_buf]
    add r12, qword ptr [rip + lsp_in_len]
    mov rdi, rax; mov rsi, r12; lea rdx, [rip + .Ls_k_textDoc]
    call json_find_obj_key
    test rax, rax; jz .Llookup_invalid
    mov r13, rax
    mov rdi, rax; mov rsi, r12; lea rdx, [rip + .Ls_k_uri]
    call json_find_obj_key
    test rax, rax; jz .Llookup_invalid
    mov rdi, rax; lea rsi, [rip + lsp_doc_uri]; mov edx, LSP_URI_CAP - 1
    call json_extract_str
    test rax, rax; jle .Llookup_invalid
    mov qword ptr [rip + lsp_doc_uri_len], rax
    mov rbx, qword ptr [rip + lsp_docs]
    mov r12, rbx
    add r12, qword ptr [rip + lsp_used]
.Llookup_loop:
    cmp rbx, r12; jae .Llookup_absent
    mov rcx, qword ptr [rbx + LD_URI]
    cmp rcx, qword ptr [rip + lsp_doc_uri_len]; jne .Llookup_next
    lea rdi, [rip + lsp_doc_uri]
    mov rsi, qword ptr [rbx + LD_TEXT]
    lea rsi, [rbx + rsi + LD_FIXED]
    repe cmpsb
    je .Llookup_found
.Llookup_next:
    mov rax, qword ptr [rbx + LD_URI]
    add rax, qword ptr [rbx + LD_TEXT]
    lea rbx, [rbx + rax + LD_FIXED]
    jmp .Llookup_loop
.Llookup_found:
    mov rax, rbx
    jmp .Llookup_ret
.Llookup_invalid:
    xor r13d, r13d
.Llookup_absent:
    xor eax, eax
.Llookup_ret:
    mov rdx, r13
    pop r13
    pop r12
    pop rbx
    ret

# lsp_open_source(rdi=path, rsi=device/inode or NULL) -> rax=source or NULL, rdx=length.
# Prefer the requested path. A hard link or symlink may also name an open file.
.global lsp_open_source
lsp_open_source:
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov r14, rsi
    xor r15d, r15d
    mov rbx, qword ptr [rip + lsp_docs]
    mov r13, rbx; add r13, qword ptr [rip + lsp_used]
1:  cmp rbx, r13; jae 4f
    test qword ptr [rbx + LD_FLAGS], 1; jnz 3f   # skip unusable doc (#307)
    mov rcx, qword ptr [rbx + LD_URI]
    mov rsi, qword ptr [rbx + LD_TEXT]
    lea rsi, [rbx + rsi + LD_FIXED]
    lea rdi, [rip + lsp_tmp_str]
    call lsp_decode_path
    lea rdi, [rip + lsp_tmp_str]
    mov rsi, r12
    call cstr_eq
    test eax, eax; jnz 5f
    test r14, r14; jz 3f
    mov rax, qword ptr [r14]
    cmp rax, qword ptr [rbx + LD_DEV]; jne 3f
    mov rax, qword ptr [r14 + 8]
    cmp rax, qword ptr [rbx + LD_INO]; cmove r15, rbx
3:  mov rax, qword ptr [rbx + LD_URI]
    add rax, qword ptr [rbx + LD_TEXT]
    lea rbx, [rbx + rax + LD_FIXED]
    jmp 1b
4:  xor eax, eax
    mov rbx, r15
    test rbx, rbx; jz 6f
5:  lea rax, [rbx + LD_DATA]
    mov rdx, qword ptr [rbx + LD_TEXT]
6:  pop r15; pop r14; pop r13; pop r12; pop rbx; ret

# lsp_remove(rdi=record or 0): compact the cache, invalidating moved pointers.
lsp_remove:
    mov qword ptr [rip + lsp_active], 0
    test rdi, rdi; jz 1f
    mov rax, qword ptr [rdi + LD_URI]
    add rax, qword ptr [rdi + LD_TEXT]
    add rax, LD_FIXED
    lea rsi, [rdi + rax]
    mov rcx, qword ptr [rip + lsp_docs]
    add rcx, qword ptr [rip + lsp_used]
    sub rcx, rsi
    sub qword ptr [rip + lsp_used], rax
    rep movsb
1:  ret

# lsp_request_doc() -> 1 if the request names an open usable document, else 0.
lsp_request_doc:
    sub rsp, 8
    call lsp_lookup
    test rax, rax; jz 2f
    test qword ptr [rax + LD_FLAGS], 1; jnz 3f
    cmp rax, qword ptr [rip + lsp_active]; je 1f
    call lsp_activate
1:  mov eax, 1
    jmp 2f
3:  xor eax, eax
2:  add rsp, 8
    ret

# lsp_activate(rax=record): the analysis arenas hold one document at a time.
lsp_activate:
    mov qword ptr [rip + lsp_active], rax
    mov rcx, qword ptr [rax + LD_TEXT]
    mov qword ptr [rip + lsp_doc_len], rcx
    lea rsi, [rax + LD_DATA]
    mov rdi, qword ptr [rip + lsp_doc_buf]
    rep movsb
    mov byte ptr [rdi], 0
    call lsp_uri_to_path
    mov rsi, qword ptr [rip + lsp_active]
    mov qword ptr [rsi + LD_DEV], -1
    add rsi, LD_DEV
    lea rdi, [rip + lsp_doc_path]
    call sys_stat_dev_ino
    jmp lsp_analyze_doc

.Lh_did_open:
    call lsp_lookup
    test rdx, rdx; jz .Llsp_main_loop
    mov r14, rax
    mov rdi, rdx
    jmp .Lupdate_text

.Lh_did_change:
    call lsp_lookup
    test rax, rax; jz .Llsp_main_loop
    mov r14, rax
    call lsp_get_params
    mov r13, qword ptr [rip + lsp_in_buf]
    add r13, qword ptr [rip + lsp_in_len]
    mov rdi, rax; mov rsi, r13; lea rdx, [rip + .Ls_k_changes]
    call json_find_obj_key
    test rax, rax; jz .Llsp_main_loop
    mov rdi, rax; mov rsi, r13
    call json_last_change
    test rax, rax; jz .Llsp_main_loop
    # Full synchronization: never treat an incremental edit as an entire file.
    mov r12, rax
    mov rdi, rax; mov rsi, r13; lea rdx, [rip + .Ls_k_range]
    call json_find_obj_key
    test rax, rax; jnz .Lupdate_drop
    mov rdi, r12
.Lupdate_text:
    mov rsi, qword ptr [rip + lsp_in_buf]
    add rsi, qword ptr [rip + lsp_in_len]
    lea rdx, [rip + .Ls_k_text]
    call json_find_obj_key
    test rax, rax; jz .Lupdate_drop
.Lupdate_store:
    mov rdi, rax
    mov rsi, qword ptr [rip + lsp_fmt_buf]
    mov edx, LSP_DOC_CAP - 1
    call json_extract_str
    test rax, rax; js .Lupdate_drop
    mov r12, rax
    # The lexer counts LF. Map lone CR to LF without moving any byte offsets.
    mov rdi, qword ptr [rip + lsp_fmt_buf]
    mov rcx, r12
    mov al, 13
1:  jrcxz 2f
    repne scasb
    jne 2f
    cmp byte ptr [rdi], 10; je 1b
    mov byte ptr [rdi - 1], 10; jmp 1b
2:
    mov rdi, r14
    call lsp_remove
    mov rax, qword ptr [rip + lsp_used]
    mov rdi, qword ptr [rip + lsp_docs]
    add rdi, rax
    mov rcx, qword ptr [rip + lsp_doc_uri_len]
    add rax, rcx
    lea rax, [rax + r12 + LD_FIXED]
    cmp rax, LSP_CACHE_CAP; ja .Lupdate_clear
    mov qword ptr [rip + lsp_used], rax
    mov rax, rdi
    mov qword ptr [rdi + LD_URI], rcx
    mov qword ptr [rdi + LD_TEXT], r12
    mov qword ptr [rdi + LD_FLAGS], 0
    mov qword ptr [rdi + LD_DHASH], 0
    add rdi, LD_DATA
    lea rcx, [r12 + 1]                     # include the terminator
    mov rsi, qword ptr [rip + lsp_fmt_buf]
    rep movsb
    mov rcx, qword ptr [rip + lsp_doc_uri_len]
    lea rsi, [rip + lsp_doc_uri]
    rep movsb
.Lupdate_analyze:
    call lsp_activate
    call lsp_publish_diagnostics
    mov edi, 1                              # reactivate current doc after refreshing others (#170)
    call lsp_refresh_others
    jmp .Llsp_main_loop

.Lh_did_save:
    call lsp_lookup
    test rax, rax; jz .Llsp_main_loop
    mov r14, rax
    call lsp_get_params
    mov rdi, rax
    mov rsi, qword ptr [rip + lsp_in_buf]
    add rsi, qword ptr [rip + lsp_in_len]
    lea rdx, [rip + .Ls_k_text]
    call json_find_obj_key
    test rax, rax; jnz .Lupdate_store
    test qword ptr [r14 + LD_FLAGS], 1; jnz .Llsp_main_loop
    mov rax, r14
    jmp .Lupdate_analyze

.Lh_did_close:
    call lsp_lookup
    test rax, rax; jz .Llsp_main_loop
    mov rdi, rax
    call lsp_remove
    call lsp_sc_clear
    mov qword ptr [rip + g_lsp_diag_cnt], 0
    call lsp_publish_diagnostics
    xor edi, edi                            # closed doc is gone; refresh open importers (#170)
    call lsp_refresh_others
    jmp .Llsp_main_loop

# Keep URI slot marked unusable so subsequent valid didChange recovers without didOpen (#307).
.Lupdate_drop:
    mov rdi, r14
    call lsp_remove
    mov rax, qword ptr [rip + lsp_used]
    mov rdi, qword ptr [rip + lsp_docs]
    add rdi, rax
    mov rcx, qword ptr [rip + lsp_doc_uri_len]
    add rax, rcx
    add rax, LD_FIXED
    cmp rax, LSP_CACHE_CAP; ja .Lupdate_clear
    mov qword ptr [rip + lsp_used], rax
    mov qword ptr [rdi + LD_URI], rcx
    mov qword ptr [rdi + LD_TEXT], 0
    mov qword ptr [rdi + LD_DEV], -1
    mov qword ptr [rdi + LD_INO], 0
    mov qword ptr [rdi + LD_FLAGS], 1       # unusable until next valid full-text didChange
    mov qword ptr [rdi + LD_DHASH], 0
    mov byte ptr [rdi + LD_DATA], 0
    add rdi, LD_FIXED
    lea rsi, [rip + lsp_doc_uri]
    rep movsb
.Lupdate_clear:
    mov qword ptr [rip + g_lsp_diag_cnt], 0
    call lsp_publish_diagnostics
    jmp .Llsp_main_loop

# --- textDocument/formatting ---
.Lh_formatting:
    call lsp_request_doc
    test eax, eax
    je .Lh_fmt_empty
    mov rdi, qword ptr [rip + lsp_doc_buf]
    mov rsi, qword ptr [rip + lsp_doc_len]
    mov rdx, qword ptr [rip + lsp_fmt_buf]
    mov ecx, LSP_DOC_CAP - 1
    call luma_format_source
    test rax, rax
    js .Lh_fmt_empty
    mov r12, rax                            # formatted length

    # Compute end (line, character) of original lsp_doc_buf
    xor ebx, ebx                            # end_line
    xor r13d, r13d                          # end_col
    xor ecx, ecx
    mov r8, qword ptr [rip + lsp_doc_buf]
    mov r9, qword ptr [rip + lsp_doc_len]
1:  cmp rcx, r9; jae 2f
    cmp byte ptr [r8 + rcx], 10
    jne 3f
    inc ebx; xor r13d, r13d; jmp 4f
3:  inc r13d
4:  inc rcx; jmp 1b
2:  mov edi, ebx
    mov esi, r13d
    call lsp_doc_column
    mov r13d, eax
    lea rdi, [rip + .Lr_fmt_pre]; call lsp_begin_reply
    mov rdi, rbx; call lsp_out_u64
    lea rdi, [rip + .Lr_fmt_mid]; call lsp_out_cstr
    mov rdi, r13; call lsp_out_u64
    lea rdi, [rip + .Lr_fmt_txt]; call lsp_out_cstr
    mov rdi, qword ptr [rip + lsp_fmt_buf]; mov rsi, r12; call lsp_out_json_str
    lea rdi, [rip + .Lr_fmt_post]; call lsp_out_cstr
    cmp qword ptr [rip + lsp_out_overflow], 0
    jne .Lh_fmt_empty
    call lsp_send_buf
    jmp .Llsp_main_loop
.Lh_fmt_empty:
    lea rdi, [rip + .Lr_empty_arr]; call lsp_begin_reply
    call lsp_send_buf
    jmp .Llsp_main_loop

# --- textDocument/hover ---
.Lh_hover:
    call lsp_cursor_tok
    cmp rax, -1; je .Lh_null_reply
    mov r12, rax                            # tok_idx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r13, qword ptr [rax + TOK_OFF_PTR]
    mov r14d, dword ptr [rax + TOK_OFF_LEN]
    mov qword ptr [rip + lsp_hover_len], 0

    # Check if cursor token immediately follows '.' (#308: never match unrelated fn/param)
    test r12, r12; jz .Lhv_not_dot
    mov rax, r12; dec rax; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_DOT; jne .Lhv_not_dot
    # 1. Exact binding (e.g. struct method call or namespace function call)
    mov rax, r12
    call lsp_binding
    cmp eax, -1; je .Lhv_dot_member
    mov edi, eax
    call lsp_hover_by_def_tok
    jmp .Lhv_send
.Lhv_dot_member:
    # 2. Look up field or method via receiver type; return null if not found
    mov rdi, r12; dec rdi
    call lsp_dot_member_lookup              # eax=1 field(rdx=sfield_ptr), eax=2 fn(rdx=fn_idx), 0=none
    cmp eax, 1; je .Lhv_dot_field
    cmp eax, 2; jne .Lh_null_reply
    mov rdi, rdx
    call lsp_fmt_fn_hover
    jmp .Lhv_send
.Lhv_dot_field:
    mov rdi, rdx
    call lsp_fmt_field_hover
    jmp .Lhv_send

.Lhv_not_dot:
    # 1. Exact scoped binding when analysis succeeded (#308)
    mov rax, r12
    call lsp_binding
    cmp eax, -1; je .Lhv_try_local
    mov edi, eax
    call lsp_hover_by_def_tok
    cmp qword ptr [rip + lsp_hover_len], 0
    jne .Lhv_send

.Lhv_try_local:
    # 2. Nearest visible local/param in scope BEFORE global functions (#308)
    mov r9, r12
    call lsp_receiver_binding
    test rdx, rdx; jz .Lhv_try_fn
    mov rdi, rdx
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    call lsp_fmt_var_hover
    jmp .Lhv_send

.Lhv_try_fn:
    # 3. Search functions in g_fns
    mov rdi, r13; mov rsi, r14
    call lsp_find_fn
    cmp rax, -1; je .Lhv_try_struct
    mov rdi, rax
    call lsp_fmt_fn_hover
    jmp .Lhv_send

.Lhv_try_struct:
    mov rdi, r13; mov rsi, r14
    call struct_find
    cmp eax, -1; je .Lhv_try_enum
    mov edi, eax
    call lsp_fmt_struct_hover
    jmp .Lhv_send

.Lhv_try_enum:
    mov rdi, r13; mov rsi, r14
    call enum_find
    cmp eax, -1; je .Lhv_try_builtin
    mov edi, eax
    call lsp_fmt_enum_hover
    jmp .Lhv_send

.Lhv_try_builtin:
    mov rdi, r13; mov rsi, r14
    call lsp_find_builtin_doc
    test rax, rax; jz .Lh_null_reply
    mov rdi, rax; call lsp_hv_cstr

.Lhv_send:
    cmp qword ptr [rip + lsp_hover_len], 0
    je .Lh_null_reply
    lea rdi, [rip + .Lr_hov_pre]; call lsp_begin_reply
    lea rdi, [rip + lsp_hover_buf]; mov rsi, qword ptr [rip + lsp_hover_len]; call lsp_out_json_str
    lea rdi, [rip + .Lr_hov_post]; call lsp_out_cstr
    call lsp_send_buf
    jmp .Llsp_main_loop

# --- textDocument/definition ---
.Lh_definition:
    call lsp_cursor_tok
    cmp rax, -1; je .Lh_null_reply
    mov r12, rax                            # cursor tok_idx
    call lsp_binding
    cmp eax, -1; je .Ldef_chk_dot
    mov edi, eax
    jmp .Ldef_emit_tok

.Ldef_chk_dot:
    # Name after '.' must resolve via receiver field/method, never global fn/param (#308)
    test r12, r12; jz .Ldef_try_local
    mov rax, r12; dec rax; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_DOT; jne .Ldef_try_local
    mov rdi, r12; dec rdi
    call lsp_dot_member_lookup
    cmp eax, 1; je .Ldef_dot_field
    cmp eax, 2; jne .Lh_null_reply
    mov rax, rdx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov edi, dword ptr [rax + FN_OFF_DEF_TOK]
    jmp .Ldef_emit_tok
.Ldef_dot_field:
    mov edi, dword ptr [rdx + SFIELD_OFF_DEF_TOK]
    jmp .Ldef_emit_tok

.Ldef_try_local:
    # Visible local variable / parameter in scope BEFORE global functions (#308)
    mov r9, r12
    call lsp_receiver_binding
    test rdx, rdx; jz .Ldef_lookup
    mov edi, dword ptr [rdx + NODE_OFF_TOK]
    jmp .Ldef_emit_tok

.Ldef_lookup:
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r13, qword ptr [rax + TOK_OFF_PTR]
    mov r14d, dword ptr [rax + TOK_OFF_LEN]

    # 1. Functions
    mov rdi, r13; mov rsi, r14; call lsp_find_fn
    cmp rax, -1; je .Ldef_try_struct
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov edi, dword ptr [rax + FN_OFF_DEF_TOK]
    jmp .Ldef_emit_tok

.Ldef_try_struct:
    mov rdi, r13; mov rsi, r14; call struct_find
    cmp eax, -1; je .Ldef_try_enum
    shl rax, STRUCT_SHIFT; lea rcx, [rip + g_structs]
    mov edi, dword ptr [rcx + rax + STRUCT_OFF_DEF_TOK]
    jmp .Ldef_emit_tok

.Ldef_try_enum:
    mov rdi, r13; mov rsi, r14; call enum_find
    cmp eax, -1; je .Lh_null_reply
    shl rax, ENUM_SHIFT; lea rcx, [rip + g_enums]
    mov edi, dword ptr [rcx + rax + ENUM_OFF_DEF_TOK]

.Ldef_emit_tok:
    cmp edi, dword ptr [rip + g_tok_count]
    jae .Lh_null_reply
    mov r15d, edi
    call lsp_tok_has_valid_uri              # #586: never emit relative file:// URIs
    test eax, eax; jz .Lh_null_reply
    lea rdi, [rip + .Lr_def_pre]; call lsp_begin_reply
    mov edi, r15d; call lsp_emit_location
    mov edi, '}'; call lsp_out_ch
    call lsp_send_buf
    jmp .Llsp_main_loop

# --- textDocument/references ---
.Lh_references:
    call lsp_cursor_tok
    cmp rax, -1; je .Lh_null_reply
    call lsp_binding
    cmp eax, -1; je .Lh_null_reply
    mov r14d, eax                           # declaration to skip
    lea r12d, [eax + 1]                     # binding key

    call lsp_get_params
    mov r13, qword ptr [rip + lsp_in_buf]
    add r13, qword ptr [rip + lsp_in_len]
    mov rdi, rax; mov rsi, r13; lea rdx, [rip + .Ls_k_context]
    call json_find_obj_key
    test rax, rax; jz .Lrefs_start
    mov rdi, rax; mov rsi, r13; lea rdx, [rip + .Ls_k_include]
    call json_find_obj_key
    test rax, rax; jz .Lrefs_start
    cmp byte ptr [rax], 't'; jne .Lrefs_start
    mov r14d, -1

.Lrefs_start:
    lea rdi, [rip + .Lr_arr_pre]; call lsp_begin_reply
    xor r15d, r15d
    # Only scan source tokens. Synthesized identifiers are outside each
    # module's lexical range. Each use appears once even after AST cloning.
    xor ebx, ebx
.Lrefs_module:
    cmp rbx, qword ptr [rip + g_mod_count]; jae .Larray_done
    mov rax, rbx; shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    add rcx, rax
    mov r13d, dword ptr [rcx + MOD_OFF_TOK0]
.Lrefs_token:
    cmp r13d, dword ptr [rcx + MOD_OFF_TOK1]; jae .Lrefs_next_module
    cmp r13d, r14d; je .Lrefs_next
    mov rax, r13; shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_IDENT; jne .Lrefs_next
    cmp dword ptr [rax + TOK_OFF_BINDING], r12d; jne .Lrefs_next
    push rcx
    mov edi, r13d; call lsp_tok_has_valid_uri
    test eax, eax; jz 2f
    test r15d, r15d; jz 1f
    mov edi, ','; call lsp_out_ch
1:  mov edi, r13d; call lsp_emit_location
    pop rcx
    # Return null if the complete JSON array would exceed the output buffer.
    cmp qword ptr [rip + lsp_out_len], LSP_OUT_CAP - 3; ja .Lh_null_reply
    inc r15d
    jmp .Lrefs_next
2:  pop rcx
.Lrefs_next:
    inc r13d
    jmp .Lrefs_token
.Lrefs_next_module:
    inc ebx
    jmp .Lrefs_module

# lsp_emit_location(edi=source token) appends one LSP Location.
lsp_emit_location:
    push rbx; push r12; push r13; push r14; push r15
    call lsp_resolve_source_tok             # #108: map mangled method tok -> real source tok
    mov r15d, eax
    mov edi, eax
    # Resolve module of def_tok -> URI (module 0 uses open lsp_doc_uri; imported modules use file://<path>)
    call mod_of_tok
    mov ebx, eax                            # mod_id
    mov rax, r15
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r12d, dword ptr [rax + TOK_OFF_LINE]
    dec r12d
    test r12d, r12d; jns 1f; xor r12d, r12d
1:  mov r13d, dword ptr [rax + TOK_OFF_COL]
    dec r13d
    test r13d, r13d; jns 2f; xor r13d, r13d
2:  mov r14d, dword ptr [rax + TOK_OFF_LEN]
    mov edi, ebx
    call lsp_tok_range

    lea rdi, [rip + .Lr_loc_pre]; call lsp_out_cstr
    test ebx, ebx
    jnz .Ldef_ext_uri
    lea rdi, [rip + lsp_doc_uri]; mov rsi, qword ptr [rip + lsp_doc_uri_len]; call lsp_out_json_str
    jmp .Ldef_range
.Ldef_ext_uri:
    mov rax, rbx; shl rax, MOD_SHIFT; lea rcx, [rip + g_mod_tab]
    add rax, rcx
    cmp qword ptr [rax + MOD_OFF_DEV], -1; jne 3f
    # Keep the client's exact URI spelling for open modules.
    mov rax, qword ptr [rax + MOD_OFF_INO]
    sub rax, LD_DATA
    mov rsi, qword ptr [rax + LD_URI]
    mov rdi, qword ptr [rax + LD_TEXT]
    lea rdi, [rax + rdi + LD_FIXED]
    call lsp_out_json_str
    jmp .Ldef_range
3:  mov rdi, qword ptr [rax + MOD_OFF_KEY]
    call lsp_out_file_uri
.Ldef_range:
    lea rdi, [rip + .Lr_def_rng]; call lsp_out_cstr
    mov rdi, r12; call lsp_out_u64
    lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov rdi, r13; call lsp_out_u64
    lea rdi, [rip + .Lr_end_k]; call lsp_out_cstr
    mov rdi, r12; call lsp_out_u64
    lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov rdi, r14; call lsp_out_u64
    lea rdi, [rip + .Lr_loc_post]; call lsp_out_cstr
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# --- textDocument/documentSymbol ---
.Lh_doc_symbol:
    call lsp_request_doc
    test eax, eax; jz .Lh_fmt_empty
    lea rdi, [rip + .Lr_arr_pre]; call lsp_begin_reply
    xor r15d, r15d                          # emitted count

    # Top-level functions in module 0 (fall back to cached symbols / NODE_FN on syntax error, #137, #583)
    cmp qword ptr [rip + g_fn_count], 0
    jne .Lds_fn_init
    call lsp_sc_emit_doc_syms
    jmp .Lds_structs
.Lds_fn_init:
    xor ebx, ebx
.Lds_fn_loop:
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lds_gfn_init
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp word ptr [rax + FN_OFF_MOD], 0; jne .Lds_fn_next
    mov rdi, rax
    call lsp_is_compiler_fn
    test eax, eax; jnz .Lds_fn_next
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov rdi, qword ptr [rax + FN_OFF_NAME_PTR]
    mov esi, dword ptr [rax + FN_OFF_NAME_LEN]
    mov edx, 12                             # SymbolKind.Function
    mov ecx, dword ptr [rax + FN_OFF_DEF_TOK]
    call lsp_emit_doc_sym
    inc r15d
.Lds_fn_next:
    inc rbx; jmp .Lds_fn_loop

.Lds_gfn_init:
    # Generic function templates in module 0 (listed once by source name, #583)
    mov rbx, qword ptr [rip + g_root_node]
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lds_structs
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rbx + NODE_OFF_A]
.Lds_gfn_loop:
    cmp rbx, -1; je .Lds_structs
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lds_structs
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r12, dword ptr [rax + NODE_OFF_NEXT]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FN; jne .Lds_gfn_next
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_GENERIC; jz .Lds_gfn_next
    mov ecx, dword ptr [rax + NODE_OFF_TOK]
    lea r8, [rip + g_mod_tab]
    cmp ecx, dword ptr [r8 + MOD_OFF_TOK0]; jb .Lds_gfn_next
    cmp ecx, dword ptr [r8 + MOD_OFF_TOK1]; jae .Lds_gfn_next
    mov rdx, rcx; shl rdx, TOK_SHIFT; add rdx, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rdx + TOK_OFF_PTR]
    mov esi, dword ptr [rdx + TOK_OFF_LEN]
    push rcx; push rdi; push rsi
    call lsp_has_dollar
    pop rsi; pop rdi; pop rcx
    test eax, eax; jnz .Lds_gfn_next
    mov edx, 12                             # SymbolKind.Function
    call lsp_emit_doc_sym
    inc r15d
.Lds_gfn_next:
    mov rbx, r12
    jmp .Lds_gfn_loop

.Lds_structs:
    xor ebx, ebx
.Lds_st_loop:
    cmp rbx, qword ptr [rip + g_struct_count]
    jae .Lds_enums
    mov rdi, rbx
    call lsp_struct_display
    test rax, rax; jz .Lds_st_next
    mov r12, rbx; shl r12, STRUCT_SHIFT; lea r9, [rip + g_structs]; add r12, r9
    push rax
    mov rdi, rax
    mov esi, edx
    mov edx, 23                             # SymbolKind.Struct
    call lsp_emit_doc_sym_open
    pop rax
    xor r14d, r14d                          # child_count
    cmp rax, qword ptr [r12 + STRUCT_OFF_NAME_PTR]
    jne .Lds_sm_done
    # Emit methods of this struct as `children` with SymbolKind.Method (6) (#583)
    xor r13d, r13d                          # fn_idx
.Lds_sm_loop:
    cmp r13, qword ptr [rip + g_fn_count]; jae .Lds_sm_done
    mov rax, r13; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp word ptr [rax + FN_OFF_MOD], 0; jne .Lds_sm_next
    mov ecx, dword ptr [r12 + STRUCT_OFF_NAME_LEN]
    mov edx, dword ptr [rax + FN_OFF_NAME_LEN]
    sub edx, ecx; jbe .Lds_sm_next
    dec edx; jz .Lds_sm_next
    mov rsi, qword ptr [r12 + STRUCT_OFF_NAME_PTR]
    mov rdi, qword ptr [rax + FN_OFF_NAME_PTR]
    repe cmpsb; jne .Lds_sm_next
    cmp byte ptr [rdi], '$'; jne .Lds_sm_next
    inc rdi                                 # unmangled method name ptr, edx = len
    push rdi; push rdx; push rax
    mov esi, edx
    call lsp_has_dollar                     # skip generic method instances with extra '$'
    test eax, eax; pop rax; pop rdx; pop rdi; jnz .Lds_sm_next
    test r14d, r14d; jnz 1f
    push rdi; push rdx; push rax
    lea rdi, [rip + .Lr_sym_chld]; call lsp_out_cstr
    pop rax; pop rdx; pop rdi
1:  push r15
    mov r15d, r14d                          # child comma separator count
    mov esi, edx
    mov edx, 6                              # SymbolKind.Method
    mov ecx, dword ptr [rax + FN_OFF_DEF_TOK]
    call lsp_emit_doc_sym
    pop r15
    inc r14d
.Lds_sm_next:
    inc r13; jmp .Lds_sm_loop
.Lds_sm_done:
    test r14d, r14d; jz 2f
    mov edi, ']'; call lsp_out_ch
2:  mov edi, '}'; call lsp_out_ch
    inc r15d
.Lds_st_next:
    inc rbx; jmp .Lds_st_loop

.Lds_enums:
    xor ebx, ebx
.Lds_en_loop:
    cmp rbx, qword ptr [rip + g_enum_count]
    jae .Larray_done
    mov rax, rbx; shl rax, ENUM_SHIFT; lea rcx, [rip + g_enums]; add rax, rcx
    cmp dword ptr [rax + ENUM_OFF_MOD], 0; jne .Lds_en_next
    mov rdi, qword ptr [rax + ENUM_OFF_NAME_PTR]
    mov esi, dword ptr [rax + ENUM_OFF_NAME_LEN]
    mov edx, 10                             # SymbolKind.Enum
    mov ecx, dword ptr [rax + ENUM_OFF_DEF_TOK]
    call lsp_emit_doc_sym
    inc r15d
.Lds_en_next:
    inc rbx; jmp .Lds_en_loop

.Larray_done:
    lea rdi, [rip + .Lr_arr_post]; call lsp_out_cstr
    call lsp_send_buf
    jmp .Llsp_main_loop

# --- textDocument/completion ---
.Lh_completion:
    call lsp_request_doc
    test eax, eax; jz .Lh_fmt_empty
    lea rdi, [rip + .Lr_arr_pre]; call lsp_begin_reply
    xor r15d, r15d                          # item count

    # Check if cursor immediately follows '.' in lsp_doc_buf
    call lsp_get_position                   # eax=line0, edx=col0
    mov qword ptr [rip + lsp_cmp_line], rax
    mov qword ptr [rip + lsp_cmp_col], rdx
    test eax, eax; js .Lcmp_general
    mov edi, eax; mov esi, edx
    call lsp_is_after_dot
    test eax, eax; jz .Lcmp_general

    call lsp_receiver_type
    cmp eax, -1; je .Lcmp_namespace
    cmp eax, -2; je .Lcmp_enum_vars
    cmp eax, -3; je .Lcmp_static_tab
    test eax, TY_FUTURE_FLAG; jnz .Larray_done  # #582: Future<T> has no dot members until awaited
    # Compound types encode the element type or array length in the high bits.
    movzx eax, al
    lea rbx, [rip + .Ldm_str_tab]
    cmp eax, TY_STR; je .Lcmp_dm_loop
    test eax, eax; jz .Larray_done
    cmp eax, TY_PTR; je .Larray_done
    lea rbx, [rip + .Ldm_scalar_tab]
    cmp eax, TY_F64; jbe .Lcmp_dm_loop
    lea rbx, [rip + .Ldm_sb_tab]
    cmp eax, TY_SB; je .Lcmp_owned
    jb .Larray_done
    lea rbx, [rip + .Ldm_vec_tab]
    cmp eax, TY_MAP; jb .Lcmp_owned
    lea rbx, [rip + .Ldm_map_tab]
    je .Lcmp_owned
    lea rbx, [rip + .Ldm_set_tab]
    cmp eax, TY_SET; je .Lcmp_owned
    lea rbx, [rip + .Ldm_collection_tab]
    cmp eax, TY_OPT_BASE; jb .Lcmp_dm_loop
    lea rbx, [rip + .Ldm_opt_tab]
    cmp eax, TY_RES_BASE; jb .Lcmp_dm_loop

    mov r14d, eax
    sub eax, TY_STRUCT_BASE
    cmp rax, qword ptr [rip + g_struct_count]; jae .Larray_done
    shl rax, STRUCT_SHIFT; lea rcx, [rip + g_structs]; add rax, rcx
    mov r13, rax
    mov ebx, dword ptr [rax + STRUCT_OFF_FSTART]
    mov r12d, dword ptr [rax + STRUCT_OFF_FCOUNT]
    add r12, rbx
.Lcmp_sf_loop:
    cmp rbx, r12; jae .Lcmp_struct_methods
    cmp rbx, qword ptr [rip + g_sfield_count]; jae .Larray_done
    mov rax, rbx; shl rax, SFIELD_SHIFT; lea rcx, [rip + g_sfields]; add rax, rcx
    mov rdi, qword ptr [rax + SFIELD_OFF_NAME_PTR]
    mov esi, dword ptr [rax + SFIELD_OFF_NAME_LEN]
    mov edx, 5                              # CompletionItemKind.Field
    lea rcx, [rip + .Ld_field]
    call lsp_emit_comp_item
    inc r15d
    inc rbx; jmp .Lcmp_sf_loop

.Lcmp_struct_methods:
    # sema accepts Struct$method in the defining module with Struct as param 0.
    xor ebx, ebx
.Lcmp_sm_loop:
    cmp rbx, qword ptr [rip + g_fn_count]; jae .Larray_done
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    inc rbx
    cmp dword ptr [rax + FN_OFF_NPARAMS], 0; je .Lcmp_sm_loop
    cmp byte ptr [rax + FN_OFF_PTYPES], r14b; jne .Lcmp_sm_loop
    movzx edx, word ptr [r13 + STRUCT_OFF_FLAGS + 2]
    cmp word ptr [rax + FN_OFF_MOD], dx; jne .Lcmp_sm_loop
    mov ecx, dword ptr [r13 + STRUCT_OFF_NAME_LEN]
    mov edx, dword ptr [rax + FN_OFF_NAME_LEN]
    sub edx, ecx; jbe .Lcmp_sm_loop
    dec edx; jz .Lcmp_sm_loop
    mov rsi, qword ptr [r13 + STRUCT_OFF_NAME_PTR]
    mov rdi, qword ptr [rax + FN_OFF_NAME_PTR]
    repe cmpsb; jne .Lcmp_sm_loop
    cmp byte ptr [rdi], '$'; jne .Lcmp_sm_loop
    inc rdi; mov esi, edx; mov edx, 2
    lea rcx, [rip + .Ld_fn]
    call lsp_emit_comp_item
    inc r15d; jmp .Lcmp_sm_loop

.Lcmp_namespace:
    mov rbx, rdx
.Lcmp_ns_next:                              # BUILTIN_NAME entries: id, length, name
    cmp word ptr [rbx], 0; je .Larray_done
    movzx esi, byte ptr [rbx + 2]
    lea rdi, [rbx + 3]
    lea rbx, [rdi + rsi]
    mov edx, 3                              # CompletionItemKind.Function
    lea rcx, [rip + .Ld_fn]
    call lsp_emit_comp_item
    inc r15d
    jmp .Lcmp_ns_next

.Lcmp_enum_vars:
    # Enum variants after `EnumName.` (#310); edx = enum_idx
    mov eax, edx
    cmp rax, qword ptr [rip + g_enum_count]; jae .Larray_done
    shl rax, ENUM_SHIFT; lea rcx, [rip + g_enums]; add rax, rcx
    mov ebx, dword ptr [rax + ENUM_OFF_VSTART]
    mov r12d, dword ptr [rax + ENUM_OFF_VCOUNT]
    add r12, rbx
.Lcmp_ev_loop:
    cmp rbx, r12; jae .Larray_done
    cmp rbx, qword ptr [rip + g_evar_count]; jae .Larray_done
    mov rax, rbx; shl rax, EVAR_SHIFT; lea rcx, [rip + g_evars]; add rax, rcx
    mov rdi, qword ptr [rax + EVAR_OFF_NAME_PTR]
    mov esi, dword ptr [rax + EVAR_OFF_NAME_LEN]
    mov edx, 20                             # CompletionItemKind.EnumMember
    lea rcx, [rip + .Ld_evar]
    call lsp_emit_comp_item
    inc r15d
    inc rbx; jmp .Lcmp_ev_loop

.Lcmp_static_tab:
    # Built-in type static methods/constants after `StringBuilder.`, `Vec<T>.`, `i64.` (#310)
    mov rbx, rdx
.Lcmp_st_tab_loop:
    mov rdi, qword ptr [rbx]
    test rdi, rdi; jz .Larray_done
    push rdi; call cstr_len; mov rsi, rax; pop rdi
    mov edx, 3                              # CompletionItemKind.Function
    mov rcx, qword ptr [rbx + 8]
    call lsp_emit_comp_item
    inc r15d
    add rbx, 16; jmp .Lcmp_st_tab_loop

.Lcmp_owned:
    # Each owned collection table points past its mutating methods.
    call lsp_receiver_binding
    test rdx, rdx; jz .Lcmp_readonly
    test dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; jz .Lcmp_readonly
    add rbx, 8; jmp .Lcmp_dm_loop
.Lcmp_readonly:
    mov rbx, qword ptr [rbx]
.Lcmp_dm_loop:
    mov rdi, qword ptr [rbx]
    test rdi, rdi; jz .Larray_done
    push rdi; call cstr_len; mov rsi, rax; pop rdi
    mov edx, 2                              # CompletionItemKind.Method
    mov rcx, qword ptr [rbx + 8]
    call lsp_emit_comp_item
    inc r15d
    add rbx, 16; jmp .Lcmp_dm_loop

.Lcmp_general:
    # 0. Visible local variables, parameters, and loop variables at cursor (#106)
    call lsp_cmp_emit_locals

    # 1. Module-0 functions only (fall back to cached symbols on syntax error, #106, #137, #583)
    cmp qword ptr [rip + g_fn_count], 0
    jne .Lcmp_fn_init
    call lsp_sc_emit_comp_fns
    jmp .Lcmp_imports
.Lcmp_fn_init:
    xor ebx, ebx
.Lcmp_fn_loop:
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lcmp_gfn_init
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp word ptr [rax + FN_OFF_MOD], 0; jne .Lcmp_fn_next
    mov rdi, rax
    call lsp_is_compiler_fn
    test eax, eax; jnz .Lcmp_fn_next
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov rdi, qword ptr [rax + FN_OFF_NAME_PTR]
    mov esi, dword ptr [rax + FN_OFF_NAME_LEN]
    mov edx, 3                              # CompletionItemKind.Function
    lea rcx, [rip + .Ld_fn]
    call lsp_emit_comp_item
    inc r15d
.Lcmp_fn_next:
    inc rbx; jmp .Lcmp_fn_loop

.Lcmp_gfn_init:
    # 1a. Generic function templates in module 0 (#583)
    mov rbx, qword ptr [rip + g_root_node]
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lcmp_imports
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rbx + NODE_OFF_A]
.Lcmp_gfn_loop:
    cmp rbx, -1; je .Lcmp_imports
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lcmp_imports
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r12, dword ptr [rax + NODE_OFF_NEXT]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FN; jne .Lcmp_gfn_next
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_GENERIC; jz .Lcmp_gfn_next
    mov ecx, dword ptr [rax + NODE_OFF_TOK]
    lea r8, [rip + g_mod_tab]
    cmp ecx, dword ptr [r8 + MOD_OFF_TOK0]; jb .Lcmp_gfn_next
    cmp ecx, dword ptr [r8 + MOD_OFF_TOK1]; jae .Lcmp_gfn_next
    mov rdx, rcx; shl rdx, TOK_SHIFT; add rdx, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rdx + TOK_OFF_PTR]
    mov esi, dword ptr [rdx + TOK_OFF_LEN]
    push rdi; push rsi
    call lsp_has_dollar
    pop rsi; pop rdi
    test eax, eax; jnz .Lcmp_gfn_next
    mov edx, 3                              # CompletionItemKind.Function
    lea rcx, [rip + .Ld_fn]
    call lsp_emit_comp_item
    inc r15d
.Lcmp_gfn_next:
    mov rbx, r12
    jmp .Lcmp_gfn_loop

.Lcmp_imports:
    # 1b. Imports in module 0 under their local names / aliases (#106)
    xor ebx, ebx
    mov r12, qword ptr [rip + g_imp_tab]
.Lcmp_imp_loop:
    cmp rbx, qword ptr [rip + g_imp_count]
    jae .Lcmp_structs
    cmp dword ptr [r12 + IMP_OFF_MOD], 0; jne .Lcmp_imp_next
    mov eax, dword ptr [r12 + IMP_OFF_LOCAL]
    cmp rax, qword ptr [rip + g_tok_count]; jae .Lcmp_imp_next
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    mov edx, 3                              # CompletionItemKind.Function
    lea rcx, [rip + .Ld_imp]
    call lsp_emit_comp_item
    inc r15d
.Lcmp_imp_next:
    add r12, 1 << IMP_SHIFT
    inc rbx; jmp .Lcmp_imp_loop

.Lcmp_structs:
    xor ebx, ebx
.Lcmp_st_loop:
    cmp rbx, qword ptr [rip + g_struct_count]
    jae .Lcmp_enums
    mov rdi, rbx
    call lsp_struct_display
    test rax, rax; jz .Lcmp_st_next
    mov rdi, rax
    mov esi, edx
    mov edx, 22                             # CompletionItemKind.Struct
    lea rcx, [rip + .Ld_struct]
    call lsp_emit_comp_item
    inc r15d
.Lcmp_st_next:
    inc rbx; jmp .Lcmp_st_loop

.Lcmp_enums:
    xor ebx, ebx
.Lcmp_en_loop:
    cmp rbx, qword ptr [rip + g_enum_count]
    jae .Lcmp_kw
    mov rax, rbx; shl rax, ENUM_SHIFT; lea rcx, [rip + g_enums]; add rax, rcx
    cmp dword ptr [rax + ENUM_OFF_MOD], 0; jne .Lcmp_en_next   # module-0 enums only (#106)
    mov rdi, qword ptr [rax + ENUM_OFF_NAME_PTR]
    mov esi, dword ptr [rax + ENUM_OFF_NAME_LEN]
    mov edx, 13                             # CompletionItemKind.Enum
    lea rcx, [rip + .Ld_enum]
    call lsp_emit_comp_item
    inc r15d
.Lcmp_en_next:
    inc rbx; jmp .Lcmp_en_loop

.Lcmp_kw:
    lea rbx, [rip + .Lkw_comp_tab]
.Lcmp_kw_loop:
    mov rdi, qword ptr [rbx]
    test rdi, rdi; jz .Larray_done
    push rdi; call cstr_len; mov rsi, rax; pop rdi
    mov edx, 14                             # CompletionItemKind.Keyword
    mov rcx, qword ptr [rbx + 8]
    call lsp_emit_comp_item
    inc r15d
    add rbx, 16; jmp .Lcmp_kw_loop

.Lh_null_reply:
    call lsp_send_null_result
    jmp .Llsp_main_loop

# ==============================================================================
# Analysis & Diagnostic Publisher
# ==============================================================================

lsp_analyze_doc:
    push rbx; push r12
    mov qword ptr [rip + lsp_analyzed_ok], 0
    mov qword ptr [rip + g_lsp_mode], 1
    mov qword ptr [rip + g_lsp_diag_cnt], 0
    call arena_reset
    # Reset target to host default, then check nearest luma.toml above open document (#110)
    call sys_default_target
    mov qword ptr [rip + g_target], rax
    call lsp_uri_is_file
    mov r12d, eax                           # 1 = file:// URI, 0 = unsaved/non-file URI (#586)
    test r12d, r12d; jz 11f
    call lsp_load_manifest_target
    lea rdi, [rip + lsp_doc_path]
    cmp byte ptr [rdi], 0
    jne 1f
    lea rdi, [rip + .Ls_default_path]
    jmp 1f
11: # Unsaved document: never resolve relative imports against CWD (#586)
    lea rdi, [rip + .Ls_unsaved_path]
1:  # Use the same buffer identity if an import refers back to module 0.
    mov rsi, qword ptr [rip + lsp_active]
    add rsi, LD_DATA
    mov rdx, qword ptr [rip + lsp_doc_len]
    call modules_load_mem
    test r12d, r12d; jnz 12f
    push rax
    call lsp_rewrite_unsaved_import_diags   # #586: tell user to save before relative import
    pop rax
12: test rax, rax
    jnz 2f
    mov rdi, -1
    call sema_run
    mov qword ptr [rip + lsp_analyzed_ok], 1
    test rax, rax
    jnz 15f
    # Validate freestanding C component targets just like `luma check` (#605)
    cmp qword ptr [rip + g_target], TARGET_ESP32S3_C
    je 14f
    cmp qword ptr [rip + g_target], TARGET_KERNEL_C
    jne 15f
14: call kernel_c_emit
15: call lsp_fixup_method_bindings          # #108: rewrite mangled method def_tok & bindings to source tok
    call lsp_sc_save                        # #137: cache error-free module-0 symbols for syntax-error recovery
2:  pop r12; pop rbx
    ret

lsp_publish_diagnostics:
    push rbx; push r12; push r13; push r14
    call lsp_out_reset
    lea rdi, [rip + .Lr_pub_pre]; call lsp_out_cstr
    lea rdi, [rip + lsp_doc_uri]; mov rsi, qword ptr [rip + lsp_doc_uri_len]; call lsp_out_json_str
    lea rdi, [rip + .Lr_pub_diags]; call lsp_out_cstr
    xor ebx, ebx
.Lpd_loop:
    cmp rbx, qword ptr [rip + g_lsp_diag_cnt]
    jae .Lpd_done
    test rbx, rbx; jz 1f
    mov edi, ','; call lsp_out_ch
1:  imul rax, rbx, 40
    lea r12, [rip + g_lsp_diags]
    add r12, rax
    mov r13d, dword ptr [r12 + 0]           # line (1-based)
    dec r13d; test r13d, r13d; jns 2f; xor r13d, r13d
2:  mov r14d, dword ptr [r12 + 4]           # col (1-based)
    dec r14d; test r14d, r14d; jns 3f; xor r14d, r14d
3:  lea rdi, [rip + .Lr_diag_pre]; call lsp_out_cstr
    mov rdi, r13; call lsp_out_u64
    lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov edi, r13d
    mov esi, r14d
    call lsp_doc_column
    mov rdi, rax; call lsp_out_u64
    lea rdi, [rip + .Lr_end_k]; call lsp_out_cstr
    mov rdi, r13; call lsp_out_u64
    lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov edi, r13d
    mov esi, dword ptr [r12 + 8]
    add esi, r14d
    call lsp_doc_column
    mov rdi, rax; call lsp_out_u64
    lea rdi, [rip + .Lr_diag_mid]; call lsp_out_cstr
    mov rdi, qword ptr [r12 + 16]           # code_cstr
    test rdi, rdi; jnz 4f; lea rdi, [rip + .Ls_e0000]
4:  push rdi; call cstr_len; mov rsi, rax; pop rdi
    call lsp_out_json_str
    lea rdi, [rip + .Lr_diag_msg]; call lsp_out_cstr
    # Build message = "<title>" (+ ": <cause>" if present) in lsp_hover_buf
    mov qword ptr [rip + lsp_hover_len], 0
    mov rdi, qword ptr [r12 + 24]
    test rdi, rdi; jz 5f
    call lsp_hv_cstr
5:  mov rdi, qword ptr [r12 + 32]
    test rdi, rdi; jz 6f
    lea rdi, [rip + .Ls_colon_sp]; call lsp_hv_cstr
    mov rdi, qword ptr [r12 + 32]; call lsp_hv_cstr
6:  lea rdi, [rip + lsp_hover_buf]; mov rsi, qword ptr [rip + lsp_hover_len]
    call lsp_out_json_str
    mov edi, '}'; call lsp_out_ch
    inc rbx
    jmp .Lpd_loop
.Lpd_done:
    lea rdi, [rip + .Lr_pub_post]; call lsp_out_cstr
    call lsp_send_buf
    mov rax, qword ptr [rip + lsp_active]
    test rax, rax; jz 9f
    push rax
    call lsp_diag_hash
    pop rcx
    mov qword ptr [rcx + LD_DHASH], rax
9:  pop r14; pop r13; pop r12; pop rbx
    ret

# ==============================================================================
# Hover & Type Formatting Helpers
# ==============================================================================

# Thin buffer-descriptor wrappers sharing one writer implementation (#795)
lsp_hv_ch:
    lea rsi, [rip + lsp_hv_desc]
    jmp lsp_buf_ch

lsp_hv_bytes:
    lea rdx, [rip + lsp_hv_desc]
    jmp lsp_buf_bytes

lsp_hv_cstr:
    lea rsi, [rip + lsp_hv_desc]
    jmp lsp_buf_cstr

lsp_hv_u64:
    lea rsi, [rip + lsp_hv_desc]
    jmp lsp_buf_u64

# lsp_hv_type(edi=type_id): formats any Luma type into lsp_hover_buf (#582)
lsp_hv_type:
    push rbx; push r12; push r13
    mov r12d, edi
    # Future<T> (#582)
    test r12d, TY_FUTURE_FLAG
    jz .Lhvt_not_fut
    lea rdi, [rip + .Lt_fut_l]; call lsp_hv_cstr
    mov edi, r12d
    and edi, ~TY_FUTURE_FLAG
    call lsp_hv_type
    mov edi, '>'; call lsp_hv_ch
    jmp .Lhvt_ret
.Lhvt_not_fut:
    # Optional T?
    mov edi, r12d; call ty_opt_inner
    test eax, eax; jz 1f
    mov edi, eax; call lsp_hv_type
    mov edi, '?'; call lsp_hv_ch
    jmp .Lhvt_ret
1:  # Vec<T>
    mov edi, r12d; call ty_vec_elem
    test eax, eax; jz 2f
    push rax
    lea rdi, [rip + .Lt_vec_l]; call lsp_hv_cstr
    pop rdi; call lsp_hv_type
    mov edi, '>'; call lsp_hv_ch
    jmp .Lhvt_ret
2:  movzx eax, r12b
    cmp eax, TY_SB; jne 3f
    lea rdi, [rip + .Lt_sb]; call lsp_hv_cstr; jmp .Lhvt_ret
3:  cmp eax, TY_MAP; jne 4f
    mov ebx, r12d; shr ebx, 16; and ebx, 255        # K (#582)
    mov r13d, r12d; shr r13d, 24; and r13d, 255     # V
    test ebx, ebx; jnz 31f
    test r13d, r13d; jnz 31f
    lea rdi, [rip + .Lt_map]; call lsp_hv_cstr; jmp .Lhvt_ret
31: lea rdi, [rip + .Lt_map_l]; call lsp_hv_cstr
    mov edi, ebx; call lsp_hv_type
    lea rdi, [rip + .Ls_comma_sp]; call lsp_hv_cstr
    mov edi, r13d; call lsp_hv_type
    mov edi, '>'; call lsp_hv_ch; jmp .Lhvt_ret
4:  cmp eax, TY_SET; jne 5f
    mov ebx, r12d; shr ebx, 16; and ebx, 255        # T (#582)
    test ebx, ebx; jnz 41f
    lea rdi, [rip + .Lt_set]; call lsp_hv_cstr; jmp .Lhvt_ret
41: lea rdi, [rip + .Lt_set_l]; call lsp_hv_cstr
    mov edi, ebx; call lsp_hv_type
    mov edi, '>'; call lsp_hv_ch; jmp .Lhvt_ret
5:  cmp eax, TY_SLICE_BASE; jb .Lhvt_prim
    cmp eax, TY_MSLICE_BASE; jae 6f
    lea rdi, [rip + .Lt_ro]; call lsp_hv_cstr
    mov edi, r12d; and edi, 15; call lsp_hv_type
    lea rdi, [rip + .Lt_br]; call lsp_hv_cstr; jmp .Lhvt_ret
6:  cmp eax, TY_ARRAY_BASE; jae 7f
    mov edi, r12d; and edi, 15; call lsp_hv_type
    lea rdi, [rip + .Lt_br]; call lsp_hv_cstr; jmp .Lhvt_ret
7:  cmp eax, TY_OPT_BASE; jae 8f
    mov edi, r12d; and edi, 15; call lsp_hv_type
    mov edi, '['; call lsp_hv_ch
    mov edi, r12d; shr edi, 16; call lsp_hv_u64
    mov edi, ']'; call lsp_hv_ch; jmp .Lhvt_ret
8:  cmp eax, TY_STRUCT_BASE; jae 9f
    # Result<T, E>
    sub eax, TY_RES_BASE; shl rax, RES_SHIFT; lea rcx, [rip + g_results]; add rax, rcx
    push rax
    lea rdi, [rip + .Lt_res_l]; call lsp_hv_cstr
    mov rax, qword ptr [rsp]; mov edi, dword ptr [rax + RES_OFF_OK_TY]; call lsp_hv_type
    lea rdi, [rip + .Ls_comma_sp]; call lsp_hv_cstr
    pop rax; mov edi, dword ptr [rax + RES_OFF_ERR_TY]; call lsp_hv_type
    mov edi, '>'; call lsp_hv_ch; jmp .Lhvt_ret
9:  cmp eax, TY_ENUM_BASE; jae 10f
    sub eax, TY_STRUCT_BASE; cmp rax, qword ptr [rip + g_struct_count]; jae .Lhvt_unk
    shl rax, STRUCT_SHIFT; lea rcx, [rip + g_structs]
    mov rdi, qword ptr [rcx + rax + STRUCT_OFF_NAME_PTR]
    mov esi, dword ptr [rcx + rax + STRUCT_OFF_NAME_LEN]
    call lsp_hv_bytes; jmp .Lhvt_ret
10: cmp eax, TY_FN_BASE; jae 11f
    sub eax, TY_ENUM_BASE; cmp rax, qword ptr [rip + g_enum_count]; jae .Lhvt_unk
    shl rax, ENUM_SHIFT; lea rcx, [rip + g_enums]
    mov rdi, qword ptr [rcx + rax + ENUM_OFF_NAME_PTR]
    mov esi, dword ptr [rcx + rax + ENUM_OFF_NAME_LEN]
    call lsp_hv_bytes; jmp .Lhvt_ret
11: cmp eax, TY_NULL; jae .Lhvt_unk
    # Closure (P0, P1) => Ret
    sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea rcx, [rip + g_fntypes]; add rax, rcx
    mov r13, rax
    mov edi, '('; call lsp_hv_ch
    xor ebx, ebx
12: cmp ebx, dword ptr [r13 + FNTYPE_OFF_NPARAMS]; jae 13f
    test ebx, ebx; jz 14f
    lea rdi, [rip + .Ls_comma_sp]; call lsp_hv_cstr
14: mov edi, dword ptr [r13 + FNTYPE_OFF_PTYPES + rbx * 4]; call lsp_hv_type
    inc ebx; jmp 12b
13: lea rdi, [rip + .Lt_arrow]; call lsp_hv_cstr
    mov edi, dword ptr [r13 + FNTYPE_OFF_RET]; call lsp_hv_type
    jmp .Lhvt_ret
.Lhvt_prim:
    cmp eax, 14; jae .Lhvt_unk
    lea rcx, [rip + .Lprim_names]
    mov rdi, qword ptr [rcx + rax * 8]
    call lsp_hv_cstr; jmp .Lhvt_ret
.Lhvt_unk:
    lea rdi, [rip + .Lt_unk]; call lsp_hv_cstr
.Lhvt_ret:
    pop r13; pop r12; pop rbx
    ret

# lsp_fmt_fn_hover(rdi=fn_idx)
lsp_fmt_fn_hover:
    push rbx; push r12; push r13
    shl rdi, FN_SHIFT; add rdi, qword ptr [rip + g_fns]
    mov r12, rdi
    lea rdi, [rip + .Lh_code_open]; call lsp_hv_cstr
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_ASYNC
    jz 10f
    lea rdi, [rip + .Lh_async_kw]; call lsp_hv_cstr  # #582: show `async` prefix
10: lea rdi, [rip + .Lh_fn_kw]; call lsp_hv_cstr
    mov rdi, qword ptr [r12 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r12 + FN_OFF_NAME_LEN]
    call lsp_hv_bytes
    mov edi, '('; call lsp_hv_ch
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    cmp eax, -1; je .Lffh_close
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]   # first NODE_PARAM
    xor r13d, r13d
.Lffh_ploop:
    cmp rbx, -1; je .Lffh_close
    test r13d, r13d; jz 1f
    lea rdi, [rip + .Ls_comma_sp]; call lsp_hv_cstr
1:  mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edx, dword ptr [rax + NODE_OFF_TOK]
    shl rdx, TOK_SHIFT; add rdx, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rdx + TOK_OFF_PTR]
    mov esi, dword ptr [rdx + TOK_OFF_LEN]
    call lsp_hv_bytes
    lea rdi, [rip + .Ls_colon_sp]; call lsp_hv_cstr
    pop rax
    push rax
    mov edi, dword ptr [rax + NODE_OFF_TYPE]
    call lsp_hv_type
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    inc r13d; jmp .Lffh_ploop
.Lffh_close:
    lea rdi, [rip + .Lh_rp_col]; call lsp_hv_cstr
    mov edi, dword ptr [r12 + FN_OFF_RET_TYPE]
    call lsp_hv_type
    lea rdi, [rip + .Lh_code_close]; call lsp_hv_cstr
    pop r13; pop r12; pop rbx
    ret

lsp_fmt_struct_hover:
    push rbx; push r12; push r13; push r14
    shl rdi, STRUCT_SHIFT; lea rcx, [rip + g_structs]; add rdi, rcx
    mov r12, rdi
    lea rdi, [rip + .Lh_code_open]; call lsp_hv_cstr
    lea rdi, [rip + .Lh_st_kw]; call lsp_hv_cstr
    mov rdi, qword ptr [r12 + STRUCT_OFF_NAME_PTR]
    mov esi, dword ptr [r12 + STRUCT_OFF_NAME_LEN]
    call lsp_hv_bytes
    lea rdi, [rip + .Lh_lbrace_nl]; call lsp_hv_cstr
    mov ebx, dword ptr [r12 + STRUCT_OFF_FSTART]
    mov r13d, dword ptr [r12 + STRUCT_OFF_FCOUNT]
    add r13d, ebx
1:  cmp ebx, r13d; jae 2f
    mov r14, qword ptr [rip + lsp_hover_len]        # checkpoint before field (#794)
    lea rdi, [rip + .Ls_ind4]; call lsp_hv_cstr
    mov rax, rbx; shl rax, SFIELD_SHIFT; lea rcx, [rip + g_sfields]; add rax, rcx
    push rax
    mov rdi, qword ptr [rax + SFIELD_OFF_NAME_PTR]
    mov esi, dword ptr [rax + SFIELD_OFF_NAME_LEN]
    call lsp_hv_bytes
    lea rdi, [rip + .Ls_colon_sp]; call lsp_hv_cstr
    pop rax
    mov edi, dword ptr [rax + SFIELD_OFF_TYPE]; call lsp_hv_type
    lea rdi, [rip + .Ls_semi_nl]; call lsp_hv_cstr
    cmp qword ptr [rip + lsp_hover_len], 8126; ja 3f
    inc ebx; jmp 1b
3:  # Roll back partial/overflowing field and append omission count + closing fence (#794)
    mov qword ptr [rip + lsp_hover_len], r14
    lea rdi, [rip + .Lh_trunc_st_pre]; call lsp_hv_cstr
    mov eax, r13d; sub eax, ebx
    mov edi, eax; call lsp_hv_u64
    lea rdi, [rip + .Lh_trunc_st_post]; call lsp_hv_cstr
2:  lea rdi, [rip + .Lh_rbrace_close]; call lsp_hv_cstr
    pop r14; pop r13; pop r12; pop rbx
    ret

lsp_fmt_enum_hover:
    push rbx; push r12; push r13; push r14; push r15
    shl rdi, ENUM_SHIFT; lea rcx, [rip + g_enums]; add rdi, rcx
    mov r12, rdi
    lea rdi, [rip + .Lh_code_open]; call lsp_hv_cstr
    lea rdi, [rip + .Lh_en_kw]; call lsp_hv_cstr
    mov rdi, qword ptr [r12 + ENUM_OFF_NAME_PTR]
    mov esi, dword ptr [r12 + ENUM_OFF_NAME_LEN]
    call lsp_hv_bytes
    lea rdi, [rip + .Lh_lbrace_sp]; call lsp_hv_cstr
    mov ebx, dword ptr [r12 + ENUM_OFF_VSTART]
    mov r13d, dword ptr [r12 + ENUM_OFF_VCOUNT]
    add r13d, ebx
    mov r15d, ebx                           # vstart
1:  cmp ebx, r13d; jae 2f
    mov r14, qword ptr [rip + lsp_hover_len]        # checkpoint before variant (#794)
    cmp ebx, r15d; je 3f
    lea rdi, [rip + .Ls_comma_sp]; call lsp_hv_cstr
3:  mov rax, rbx; shl rax, EVAR_SHIFT; lea rcx, [rip + g_evars]; add rax, rcx
    push rax
    mov rdi, qword ptr [rax + EVAR_OFF_NAME_PTR]
    mov esi, dword ptr [rax + EVAR_OFF_NAME_LEN]
    call lsp_hv_bytes
    pop rax
    # Emit payload field types `(T1, T2)` if variant has fields (#582)
    mov ecx, dword ptr [rax + EVAR_OFF_NFIELDS]
    test ecx, ecx; jz 5f
    cmp ecx, 4; jbe 41f; mov ecx, 4
41: push rcx; push rax
    mov edi, '('; call lsp_hv_ch
    xor edx, edx
42: mov rax, qword ptr [rsp]
    cmp edx, dword ptr [rsp + 8]; jae 43f
    test edx, edx; jz 44f
    push rdx
    lea rdi, [rip + .Ls_comma_sp]; call lsp_hv_cstr
    pop rdx
    mov rax, qword ptr [rsp]
44: push rdx
    movzx edi, byte ptr [rax + EVAR_OFF_FTYPES + rdx]
    call lsp_hv_type
    pop rdx
    inc edx; jmp 42b
43: mov edi, ')'; call lsp_hv_ch
    add rsp, 16
5:  cmp qword ptr [rip + lsp_hover_len], 8126; ja 6f
    inc ebx; jmp 1b
6:  # Roll back partial/overflowing variant and append omission count + closing fence (#794)
    mov qword ptr [rip + lsp_hover_len], r14
    cmp ebx, r15d; je 61f
    lea rdi, [rip + .Ls_comma_sp]; call lsp_hv_cstr
61: lea rdi, [rip + .Lh_trunc_en_pre]; call lsp_hv_cstr
    mov eax, r13d; sub eax, ebx
    mov edi, eax; call lsp_hv_u64
    lea rdi, [rip + .Lh_trunc_en_post]; call lsp_hv_cstr
2:  lea rdi, [rip + .Lh_sp_rbrace_close]; call lsp_hv_cstr
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

lsp_fmt_var_hover:
    push rbx; push r12
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov r12, rdi
    lea rdi, [rip + .Lh_code_open]; call lsp_hv_cstr
    lea rdi, [rip + .Lh_const_kw]
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT; jz 1f
    lea rdi, [rip + .Lh_let_kw]
1:  cmp dword ptr [r12 + NODE_OFF_KIND], NODE_PARAM; jne 2f
    lea rdi, [rip + .Lh_param_kw]
2:  call lsp_hv_cstr
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call lsp_hv_bytes
    lea rdi, [rip + .Ls_colon_sp]; call lsp_hv_cstr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_UNKNOWN; jne 3f
    # Infer simple literal initializer type when analysis had an error (#308)
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET; jne 3f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, qword ptr [rip + g_node_count]; jae 3f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_INT; jne 31f; mov edi, TY_I64; jmp 3f
31: cmp ecx, NODE_BOOL; jne 32f; mov edi, TY_BOOL; jmp 3f
32: cmp ecx, NODE_FLOAT; jne 33f; mov edi, TY_F64; jmp 3f
33: cmp ecx, NODE_STR; jne 34f; mov edi, TY_STR; jmp 3f
34: cmp ecx, NODE_STRUCT_LIT; jne 3f; mov edi, dword ptr [rax + NODE_OFF_TYPE]
3:  call lsp_hv_type
    lea rdi, [rip + .Lh_code_close]; call lsp_hv_cstr
    pop r12; pop rbx
    ret

# lsp_fmt_field_hover(rdi=sfield_ptr) (#308)
lsp_fmt_field_hover:
    push r12
    mov r12, rdi
    lea rdi, [rip + .Lh_code_open]; call lsp_hv_cstr
    lea rdi, [rip + .Lh_field_kw]; call lsp_hv_cstr
    mov rdi, qword ptr [r12 + SFIELD_OFF_NAME_PTR]
    mov esi, dword ptr [r12 + SFIELD_OFF_NAME_LEN]
    call lsp_hv_bytes
    lea rdi, [rip + .Ls_colon_sp]; call lsp_hv_cstr
    mov edi, dword ptr [r12 + SFIELD_OFF_TYPE]
    call lsp_hv_type
    lea rdi, [rip + .Lh_code_close]; call lsp_hv_cstr
    pop r12
    ret

# lsp_hover_by_def_tok(edi=def_tok) formats hover for the exact bound declaration (#308)
lsp_hover_by_def_tok:
    push rbx; push r12
    mov r12d, edi
    # 1. Functions
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_fn_count]; jae 2f
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_DEF_TOK], r12d; jne 11f
    mov rdi, rbx; call lsp_fmt_fn_hover; jmp 9f
11: inc rbx; jmp 1b
2:  # 2. Structs
    xor ebx, ebx
21: cmp rbx, qword ptr [rip + g_struct_count]; jae 3f
    mov rax, rbx; shl rax, STRUCT_SHIFT; lea rcx, [rip + g_structs]; add rax, rcx
    cmp dword ptr [rax + STRUCT_OFF_DEF_TOK], r12d; jne 22f
    mov edi, ebx; call lsp_fmt_struct_hover; jmp 9f
22: inc rbx; jmp 21b
3:  # 3. Enums
    xor ebx, ebx
31: cmp rbx, qword ptr [rip + g_enum_count]; jae 4f
    mov rax, rbx; shl rax, ENUM_SHIFT; lea rcx, [rip + g_enums]; add rax, rcx
    cmp dword ptr [rax + ENUM_OFF_DEF_TOK], r12d; jne 32f
    mov edi, ebx; call lsp_fmt_enum_hover; jmp 9f
32: inc rbx; jmp 31b
4:  # 4. Local/Param/Loop variable node
    xor ebx, ebx
41: cmp rbx, qword ptr [rip + g_node_count]; jae 9f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_TOK], r12d; jne 42f
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_LET; je 43f
    cmp ecx, NODE_PARAM; je 43f
    cmp ecx, NODE_FOR_RANGE; je 43f
    cmp ecx, NODE_FOR_EACH; jne 42f
43: mov rdi, rbx; call lsp_fmt_var_hover; jmp 9f
42: inc rbx; jmp 41b
9:  pop r12; pop rbx
    ret

# lsp_dot_member_lookup(rdi=dot_tok_idx) -> eax=1 field (rdx=sfield_ptr), eax=2 method (rdx=fn_idx), 0=none (#308)
# Expects member name in r13 (ptr), r14d (len).
lsp_dot_member_lookup:
    push rbx; push r12; push r15
    mov rax, rdi; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov edi, dword ptr [rax + TOK_OFF_LINE]
    mov esi, dword ptr [rax + TOK_OFF_COL]
    call lsp_receiver_type
    cmp eax, 0; jl .Ldml_none
    test eax, TY_FUTURE_FLAG; jnz .Ldml_none
    movzx eax, al
    cmp eax, TY_STRUCT_BASE; jb .Ldml_none
    cmp eax, TY_ENUM_BASE; jae .Ldml_none
    mov r15d, eax
    sub eax, TY_STRUCT_BASE
    cmp rax, qword ptr [rip + g_struct_count]; jae .Ldml_none
    shl rax, STRUCT_SHIFT; lea rcx, [rip + g_structs]; add rax, rcx
    mov r12, rax                            # struct_ptr
    # Search fields of this struct
    mov ebx, dword ptr [r12 + STRUCT_OFF_FSTART]
    mov ecx, dword ptr [r12 + STRUCT_OFF_FCOUNT]
    add rcx, rbx
.Ldml_floop:
    cmp rbx, rcx; jae .Ldml_methods
    cmp rbx, qword ptr [rip + g_sfield_count]; jae .Ldml_methods
    mov rax, rbx; shl rax, SFIELD_SHIFT; lea rdx, [rip + g_sfields]; add rax, rdx
    push rcx; push rax
    mov rdi, r13; mov rsi, r14
    mov rdx, qword ptr [rax + SFIELD_OFF_NAME_PTR]
    mov ecx, dword ptr [rax + SFIELD_OFF_NAME_LEN]
    call slice_eq
    pop rdx; pop rcx
    test eax, eax; jnz .Ldml_got_field
    inc rbx; jmp .Ldml_floop
.Ldml_got_field:
    mov eax, 1
    jmp .Ldml_ret
.Ldml_methods:
    xor ebx, ebx
.Ldml_mloop:
    cmp rbx, qword ptr [rip + g_fn_count]; jae .Ldml_none
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_NPARAMS], 0; je .Ldml_mnext
    cmp byte ptr [rax + FN_OFF_PTYPES], r15b; jne .Ldml_mnext
    mov ecx, dword ptr [r12 + STRUCT_OFF_NAME_LEN]
    mov edx, dword ptr [rax + FN_OFF_NAME_LEN]
    sub edx, ecx; jbe .Ldml_mnext
    dec edx; cmp edx, r14d; jne .Ldml_mnext
    mov rsi, qword ptr [r12 + STRUCT_OFF_NAME_PTR]
    mov rdi, qword ptr [rax + FN_OFF_NAME_PTR]
    repe cmpsb; jne .Ldml_mnext
    cmp byte ptr [rdi], '$'; jne .Ldml_mnext
    inc rdi
    mov rsi, r13; mov ecx, r14d
    repe cmpsb; jne .Ldml_mnext
    mov rdx, rbx
    mov eax, 2
    jmp .Ldml_ret
.Ldml_mnext:
    inc rbx; jmp .Ldml_mloop
.Ldml_none:
    xor eax, eax; xor edx, edx
.Ldml_ret:
    pop r15; pop r12; pop rbx
    ret

# ==============================================================================
# Symbol & Token Lookup Helpers
# ==============================================================================

# lsp_cursor_tok() -> token in the requested open document, or -1.
# Also accepts caret right after the last letter of an identifier (#306).
lsp_cursor_tok:
    push rbx; push r12; push r13
    call lsp_request_doc
    test eax, eax; jz .Lct_none
    call lsp_get_position
    test eax, eax; js .Lct_none
    lea r12d, [eax + 1]                     # line1
    lea r13d, [edx + 1]                     # col1
    mov edi, r12d; mov esi, r13d
    call lsp_tok_at_pos
    mov rbx, rax
    cmp rax, -1; je .Lct_try_prev
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_IDENT; je .Lct_ret_rbx
.Lct_try_prev:
    cmp r13d, 1; jbe .Lct_ret_rbx
    mov edi, r12d; lea esi, [r13d - 1]
    call lsp_tok_at_pos
    cmp rax, -1; je .Lct_ret_rbx
    mov rcx, rax; shl rcx, TOK_SHIFT; add rcx, qword ptr [rip + g_toks]
    cmp dword ptr [rcx + TOK_OFF_KIND], TOK_IDENT; jne .Lct_ret_rbx
    jmp .Lct_done
.Lct_ret_rbx:
    mov rax, rbx
    jmp .Lct_done
.Lct_none:
    mov rax, -1
.Lct_done:
    pop r13; pop r12; pop rbx
    ret

# lsp_binding(rax=cursor token) -> eax=unique declaration token, or -1.
# Do not use spelling as a fallback for references. Compiler-generated
# declarations and incomplete or erroneous analyses cannot establish identity.
lsp_binding:
    cmp qword ptr [rip + lsp_analyzed_ok], 0; je .Ltap_none
    cmp qword ptr [rip + g_err_count], 0; jne .Ltap_none
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_IDENT; jne .Ltap_none
    mov edi, dword ptr [rax + TOK_OFF_BINDING]
    dec edi
    cmp edi, dword ptr [rip + g_tok_count]; jae .Ltap_none
    call mod_of_tok
    shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    cmp edi, dword ptr [rcx + rax + MOD_OFF_TOK1]; jae .Ltap_none
    mov eax, edi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_BINDING]
    dec ecx
    cmp ecx, edi; jne .Ltap_none
    mov eax, edi
    ret

# lsp_tok_at_pos(edi=line_1based, esi=col_1based) -> rax (tok_idx in module 0, or -1)
lsp_tok_at_pos:
    cmp qword ptr [rip + g_mod_count], 0; je .Ltap_none
    lea r8, [rip + g_mod_tab]
    mov ecx, dword ptr [r8 + MOD_OFF_TOK0]
    mov r9d, dword ptr [r8 + MOD_OFF_TOK1]
    mov r10, qword ptr [rip + g_toks]
1:  cmp ecx, r9d; jae .Ltap_none
    mov rax, rcx; shl rax, TOK_SHIFT; add rax, r10
    cmp dword ptr [rax + TOK_OFF_LINE], edi; jne 2f
    mov edx, dword ptr [rax + TOK_OFF_COL]
    cmp esi, edx; jb 2f
    add edx, dword ptr [rax + TOK_OFF_LEN]
    cmp esi, edx; jae 2f
    mov eax, ecx
    ret
2:  inc ecx; jmp 1b
.Ltap_none:
    mov rax, -1
    ret

# lsp_find_fn(rdi=ptr, rsi=len) -> rax (fn_idx or -1)
lsp_find_fn:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, rsi; xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_fn_count]; jae 2f
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov rdi, r12; mov rsi, r13
    mov rdx, qword ptr [rax + FN_OFF_NAME_PTR]
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    call slice_eq
    test eax, eax; jnz 3f
    inc rbx; jmp 1b
3:  mov rax, rbx; pop r13; pop r12; pop rbx; ret
2:  mov rax, -1; pop r13; pop r12; pop rbx; ret

# lsp_find_var_node(rdi=name_ptr, rsi=name_len, rdx=cursor_tok) -> rax (node_idx or -1)
# Finds latest NODE_LET / NODE_PARAM whose token <= cursor_tok with matching name!
lsp_find_var_node:
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; mov r13, rsi; mov r14, rdx
    mov r15, -1                             # best node idx
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_node_count]; jae 9f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_LET; je 2f
    cmp ecx, NODE_PARAM; jne 3f
2:  mov edx, dword ptr [rax + NODE_OFF_TOK]
    cmp rdx, r14; ja 3f
    cmp rdx, qword ptr [rip + g_tok_count]; jae 3f
    shl rdx, TOK_SHIFT; add rdx, qword ptr [rip + g_toks]
    mov rdi, r12; mov rsi, r13
    mov rcx, qword ptr [rdx + TOK_OFF_PTR]
    mov r8d, dword ptr [rdx + TOK_OFF_LEN]
    mov rdx, rcx; mov ecx, r8d
    call slice_eq
    test eax, eax; jz 3f
    mov r15, rbx
3:  inc rbx; jmp 1b
9:  mov rax, r15
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

lsp_find_builtin_doc:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, rsi
    lea rbx, [rip + .Lbuiltin_docs_tab]
1:  mov rdx, qword ptr [rbx]
    test rdx, rdx; jz 2f
    mov rdi, r12; mov rsi, r13
    call slice_eq_cstr
    test eax, eax; jnz 3f
    add rbx, 16; jmp 1b
3:  mov rax, qword ptr [rbx + 8]
    pop r13; pop r12; pop rbx; ret
2:  xor eax, eax
    pop r13; pop r12; pop rbx; ret

# lsp_has_dollar(rdi=ptr, esi=len) -> eax (1 if name is empty or contains '$', else 0) (#583)
lsp_has_dollar:
    test esi, esi; jz 1f
    xor ecx, ecx
2:  cmp ecx, esi; jae 3f
    cmp byte ptr [rdi + rcx], '$'; je 1f
    inc ecx; jmp 2b
3:  xor eax, eax; ret
1:  mov eax, 1; ret

# lsp_struct_display(rdi=struct_idx) -> rax=name_ptr (0 to skip), edx=name_len, ecx=def_tok (#583)
# Hides foreign-module structs and deduplicates `$`-mangled generic struct instantiations to source name.
lsp_struct_display:
    mov r10, rdi
    mov r11, r10; shl r11, STRUCT_SHIFT; lea r9, [rip + g_structs]; add r11, r9
    mov eax, dword ptr [r11 + STRUCT_OFF_FLAGS]; shr eax, 16
    test eax, eax; jnz .Lstd_skip
    mov rdi, qword ptr [r11 + STRUCT_OFF_NAME_PTR]
    mov esi, dword ptr [r11 + STRUCT_OFF_NAME_LEN]
    call lsp_has_dollar
    mov ecx, dword ptr [r11 + STRUCT_OFF_DEF_TOK]
    test eax, eax; jnz .Lstd_generic
    mov rax, qword ptr [r11 + STRUCT_OFF_NAME_PTR]
    mov edx, dword ptr [r11 + STRUCT_OFF_NAME_LEN]
    ret
.Lstd_generic:
    xor r8d, r8d
    lea r9, [rip + g_structs]
1:  cmp r8, r10; jae 2f
    cmp dword ptr [r9 + STRUCT_OFF_DEF_TOK], ecx; je .Lstd_skip
    add r9, STRUCT_SIZE
    inc r8; jmp 1b
2:  lea r9, [rip + g_mod_tab]
    cmp ecx, dword ptr [r9 + MOD_OFF_TOK0]; jb .Lstd_skip
    cmp ecx, dword ptr [r9 + MOD_OFF_TOK1]; jae .Lstd_skip
    mov r8, rcx; shl r8, TOK_SHIFT; add r8, qword ptr [rip + g_toks]
    mov rdi, qword ptr [r8 + TOK_OFF_PTR]
    mov esi, dword ptr [r8 + TOK_OFF_LEN]
    push rcx; push rdi; push rsi
    call lsp_has_dollar
    pop rsi; pop rdi; pop rcx
    test eax, eax; jnz .Lstd_skip
    mov rax, rdi
    mov edx, esi
    ret
.Lstd_skip:
    xor eax, eax
    ret

# lsp_is_compiler_fn(rdi=FnSym ptr) -> eax (1 if compiler-synthesized/mangled, 0 if user top-level fn) (#583)
# Hides names with '$' (methods, generic instances, lambdas, thunks, combinators),
# libc_ext synthetic externs, and implicit script `main` (synthesized def_tok outside module 0).
# Preserves user functions whose names start with "__" such as `__init`.
lsp_is_compiler_fn:
    push rbx
    mov rbx, rdi
    mov rdi, qword ptr [rbx + FN_OFF_NAME_PTR]
    mov esi, dword ptr [rbx + FN_OFF_NAME_LEN]
    call lsp_has_dollar
    test eax, eax; jnz .Licf_yes
    # Hide libc_ext synthetic externs (FLAG_EXTERN with FN_OFF_FRAME != 0)
    test dword ptr [rbx + FN_OFF_FLAGS], FLAG_EXTERN
    jz 1f
    cmp dword ptr [rbx + FN_OFF_FRAME], 0
    jne .Licf_yes
1:  # Hide implicit script `main` and any fn whose def_tok is outside module 0's lexed source tokens
    mov eax, dword ptr [rbx + FN_OFF_DEF_TOK]
    lea rcx, [rip + g_mod_tab]
    cmp eax, dword ptr [rcx + MOD_OFF_TOK0]; jb .Licf_yes
    cmp eax, dword ptr [rcx + MOD_OFF_TOK1]; jae .Licf_yes
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    mov r8, qword ptr [rcx + MOD_OFF_TEXT]
    cmp rdx, r8; jb .Licf_yes
    add r8, qword ptr [rcx + MOD_OFF_LEN]
    cmp rdx, r8; jae .Licf_yes
    xor eax, eax
    pop rbx; ret
.Licf_yes:
    mov eax, 1
    pop rbx; ret

# lsp_is_after_dot(line0, byte_col0) -> eax=1 and edi/esi=1-based dot position
lsp_is_after_dot:
    mov r8, qword ptr [rip + lsp_doc_buf]
    mov r9, qword ptr [rip + lsp_doc_len]
    xor ecx, ecx                            # byte pos
    xor r10d, r10d                          # cur line
1:  cmp r10d, edi; je 2f
    cmp rcx, r9; jae 9f
    cmp byte ptr [r8 + rcx], 10; jne 11f
    inc r10d
11: inc rcx; jmp 1b
2:  mov r11, rcx                            # line start
    add rcx, rsi                            # cursor byte offset
    cmp rcx, r9; jbe 3f; mov rcx, r9
3:  # Walk backward over identifier chars to check for '.'
    cmp rcx, r11; jbe 9f
    dec rcx
    movzx eax, byte ptr [r8 + rcx]
    cmp al, '.'; je 8f
    cmp al, '_'; je 3b
    cmp al, '0'; jb 9f
    cmp al, '9'; jbe 3b
    cmp al, 'A'; jb 9f
    cmp al, 'Z'; jbe 3b
    cmp al, 'a'; jb 9f
    cmp al, 'z'; jbe 3b
9:  xor eax, eax; ret
8:  # Do not treat range operator `..` as member access (#584)
    cmp rcx, r11; jbe 81f
    cmp byte ptr [r8 + rcx - 1], '.'; je 9b
81: inc edi
    sub rcx, r11
    lea esi, [rcx + 1]
    mov eax, 1; ret

# lsp_receiver_binding(r9=receiver token) -> rdx=visible let/param/for node or null (#309).
# Walk back over closed blocks, closed for(...) headers, and closed call/closure (...) lists.
lsp_receiver_binding:
    mov r10, r9
    shl r10, TOK_SHIFT; add r10, qword ptr [rip + g_toks]
    mov r11, r10
    xor r8d, r8d                            # closed brace depth
.Lbind_prev:
    cmp r10, qword ptr [rip + g_toks]; jbe .Lbind_none
    sub r10, TOK_SIZE
    mov eax, dword ptr [r10 + TOK_OFF_KIND]
    cmp eax, TOK_FN; je .Lbind_none
    cmp eax, TOK_RBRACE; jne 1f
    inc r8d; jmp .Lbind_prev
1:  test r8d, r8d; jz 15f
    cmp eax, TOK_LBRACE; jne .Lbind_prev
    dec r8d
    jnz .Lbind_prev
    # Just exited a closed `{ ... }` block: if preceded by `for (...)`, skip its header too (#309)
    cmp r10, qword ptr [rip + g_toks]; jbe .Lbind_prev
    cmp dword ptr [r10 - TOK_SIZE + TOK_OFF_KIND], TOK_RPAREN; jne .Lbind_prev
    mov rcx, r10
    sub rcx, TOK_SIZE
    mov edx, 1                              # paren depth
11: cmp rcx, qword ptr [rip + g_toks]; jbe .Lbind_prev
    sub rcx, TOK_SIZE
    mov eax, dword ptr [rcx + TOK_OFF_KIND]
    cmp eax, TOK_RPAREN; jne 12f
    inc edx; jmp 11b
12: cmp eax, TOK_LPAREN; jne 11b
    dec edx; jnz 11b
    cmp rcx, qword ptr [rip + g_toks]; jbe .Lbind_prev
    cmp dword ptr [rcx - TOK_SIZE + TOK_OFF_KIND], TOK_FOR; jne .Lbind_prev
    lea r10, [rcx - TOK_SIZE]
    jmp .Lbind_prev
15: # At r8d == 0: if we see ')' whose next token is NOT '{', ':', or '=>', skip the closed (...) group (#309)
    cmp eax, TOK_RPAREN; jne 2f
    mov edx, dword ptr [r10 + TOK_SIZE + TOK_OFF_KIND]
    cmp edx, TOK_LBRACE; je .Lbind_prev
    cmp edx, TOK_COLON; je .Lbind_prev
    cmp edx, TOK_FAT_ARROW; je .Lbind_prev
    mov edx, 1
16: cmp r10, qword ptr [rip + g_toks]; jbe .Lbind_none
    sub r10, TOK_SIZE
    mov eax, dword ptr [r10 + TOK_OFF_KIND]
    cmp eax, TOK_RPAREN; jne 17f
    inc edx; jmp 16b
17: cmp eax, TOK_LPAREN; jne 16b
    dec edx; jnz 16b
    jmp .Lbind_prev
2:  cmp eax, TOK_IDENT; jne .Lbind_prev
    # Accept typed params (':'), untyped params/self (',' or ')'), and let/const declarations (#309)
    mov eax, dword ptr [r10 + TOK_SIZE + TOK_OFF_KIND]
    cmp eax, TOK_COLON; je 5f
    cmp eax, TOK_COMMA; je 5f
    cmp eax, TOK_RPAREN; je 5f
    cmp r10, qword ptr [rip + g_toks]; je .Lbind_none
    mov eax, dword ptr [r10 - TOK_SIZE + TOK_OFF_KIND]
    cmp eax, TOK_LET; je 5f
    cmp eax, TOK_CONST; jne .Lbind_prev
5:
    mov ecx, dword ptr [r11 + TOK_OFF_LEN]
    cmp ecx, dword ptr [r10 + TOK_OFF_LEN]; jne .Lbind_prev
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]
    mov rsi, qword ptr [r10 + TOK_OFF_PTR]
    repe cmpsb
    jne .Lbind_prev
    # Ignore uses of the same name. Only declaration tokens own a binding.
    mov rax, r10; sub rax, qword ptr [rip + g_toks]; shr rax, TOK_SHIFT
    mov rdx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rip + g_node_count]
.Lbind_node:
    test rcx, rcx; jz .Lbind_prev
    cmp dword ptr [rdx + NODE_OFF_TOK], eax; jne 3f
    mov edi, dword ptr [rdx + NODE_OFF_KIND]
    cmp edi, NODE_LET; je 4f
    cmp edi, NODE_PARAM; je 4f
    cmp edi, NODE_FOR_RANGE; je 4f
    cmp edi, NODE_FOR_EACH; je 4f
3:  add rdx, NODE_SIZE
    dec rcx; jmp .Lbind_node
.Lbind_none:
    xor edx, edx
4:  ret

# lsp_receiver_type(dot_line, dot_col) -> eax=type or TY_UNKNOWN, r9=receiver token.
# Special return codes: -1 = builtin namespace (rdx=table), -2 = enum (edx=enum_idx), -3 = static type (rdx=table) (#310).
# Match the actual use, so shadowing and optional narrowing follow sema.
lsp_receiver_type:
    call lsp_tok_at_pos
    cmp rax, -1; je .Lrecv_unknown
    test eax, eax; jz .Lrecv_unknown
    mov rcx, rax; shl rcx, TOK_SHIFT; add rcx, qword ptr [rip + g_toks]
    cmp dword ptr [rcx + TOK_OFF_KIND], TOK_DOT; jne .Lrecv_unknown
    dec eax
    mov r9d, eax
    sub rcx, TOK_SIZE
    mov edx, dword ptr [rcx + TOK_OFF_KIND]
    cmp edx, TOK_STRING; je .Lrecv_str
    cmp edx, TOK_RBRACKET; je .Lrecv_index  # xs[0]. (#310)
    cmp edx, TOK_RPAREN; je .Lrecv_call     # word()., "ab".trim(). (#310)
    cmp edx, TOK_GT; je .Lrecv_generic_ty   # Vec<i64>. (#310)
    cmp edx, TOK_IDENT; jne .Lrecv_unknown
    cmp qword ptr [rip + lsp_analyzed_ok], 0; je .Lrecv_decl
    mov rdx, qword ptr [rip + g_nodes]
    mov r8, qword ptr [rip + g_node_count]
.Lrecv_scan:
    test r8, r8; jz .Lrecv_decl
    cmp dword ptr [rdx + NODE_OFF_TOK], eax; jne .Lrecv_next
    mov ecx, dword ptr [rdx + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je .Lrecv_type
    cmp ecx, NODE_OPT_UNWRAP; je .Lrecv_type
    cmp ecx, NODE_FIELD; je .Lrecv_checked
    cmp ecx, NODE_LEN; je .Lrecv_aux       # xs.len() has no separate receiver node
.Lrecv_next:
    add rdx, NODE_SIZE
    dec r8; jmp .Lrecv_scan

.Lrecv_index:
    # Match [...] backwards to find receiver token before '[' (#310)
    mov r10, rcx
    mov edx, 1
1:  cmp r10, qword ptr [rip + g_toks]; jbe .Lrecv_unknown
    sub r10, TOK_SIZE
    mov edi, dword ptr [r10 + TOK_OFF_KIND]
    cmp edi, TOK_RBRACKET; jne 2f
    inc edx; jmp 1b
2:  cmp edi, TOK_LBRACKET; jne 1b
    dec edx; jnz 1b
    cmp r10, qword ptr [rip + g_toks]; jbe .Lrecv_unknown
    sub r10, TOK_SIZE
    sub r10, qword ptr [rip + g_toks]; shr r10, TOK_SHIFT
    mov rdx, qword ptr [rip + g_nodes]
    mov r8, qword ptr [rip + g_node_count]
3:  test r8, r8; jz .Lrecv_unknown
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INDEX; jne 4f
    cmp dword ptr [rdx + NODE_OFF_TOK], r10d; jne 4f
    mov eax, dword ptr [rdx + NODE_OFF_TYPE]
    cmp eax, TY_UNKNOWN; jne .Lrecv_ret
4:  add rdx, NODE_SIZE; dec r8; jmp 3b

.Lrecv_call:
    # Match (...) backwards to find call/method token before '(' (#310)
    mov r10, rcx
    mov edx, 1
1:  cmp r10, qword ptr [rip + g_toks]; jbe .Lrecv_unknown
    sub r10, TOK_SIZE
    mov edi, dword ptr [r10 + TOK_OFF_KIND]
    cmp edi, TOK_RPAREN; jne 2f
    inc edx; jmp 1b
2:  cmp edi, TOK_LPAREN; jne 1b
    dec edx; jnz 1b
    cmp r10, qword ptr [rip + g_toks]; jbe .Lrecv_unknown
    sub r10, TOK_SIZE
    mov r11, r10
    sub r10, qword ptr [rip + g_toks]; shr r10, TOK_SHIFT
    mov rdx, qword ptr [rip + g_nodes]
    mov r8, qword ptr [rip + g_node_count]
3:  test r8, r8; jz 5f
    cmp dword ptr [rdx + NODE_OFF_TOK], r10d; jne 4f
    mov ecx, dword ptr [rdx + NODE_OFF_KIND]
    cmp ecx, NODE_CALL; je 31f
    cmp ecx, NODE_METHOD; je 31f
    cmp ecx, NODE_LEN; jne 4f
    mov eax, TY_I64; ret
31: mov eax, dword ptr [rdx + NODE_OFF_TYPE]
    cmp eax, TY_UNKNOWN; jne .Lrecv_ret
4:  add rdx, NODE_SIZE; dec r8; jmp 3b
5:  # Fallback: look up function name in g_fns
    cmp dword ptr [r11 + TOK_OFF_KIND], TOK_IDENT; jne .Lrecv_unknown
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]
    mov esi, dword ptr [r11 + TOK_OFF_LEN]
    call lsp_find_fn
    cmp rax, -1; je .Lrecv_unknown
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov ecx, dword ptr [rax + FN_OFF_FLAGS]
    mov eax, dword ptr [rax + FN_OFF_RET_TYPE]
    test ecx, FLAG_FN_ASYNC; jz .Lrecv_ret
    or eax, TY_FUTURE_FLAG
    ret

.Lrecv_generic_ty:
    # Match <...> backwards to find built-in generic type name like Vec<i64>. (#310)
    mov r10, rcx
    mov edx, 1
1:  cmp r10, qword ptr [rip + g_toks]; jbe .Lrecv_unknown
    sub r10, TOK_SIZE
    mov edi, dword ptr [r10 + TOK_OFF_KIND]
    cmp edi, TOK_GT; jne 2f
    inc edx; jmp 1b
2:  cmp edi, TOK_LT; jne 1b
    dec edx; jnz 1b
    cmp r10, qword ptr [rip + g_toks]; jbe .Lrecv_unknown
    sub r10, TOK_SIZE
    cmp dword ptr [r10 + TOK_OFF_KIND], TOK_IDENT; jne .Lrecv_unknown
    mov r11, r10
    jmp .Lrecv_chk_static

.Lrecv_decl:
    # A missing member name stops the parser before sema. Recover explicit
    # types and simple initializers from declarations already parsed.
    test r9, r9; jz 1f
    mov rcx, r9; shl rcx, TOK_SHIFT; add rcx, qword ptr [rip + g_toks]
    cmp dword ptr [rcx - TOK_SIZE + TOK_OFF_KIND], TOK_DOT; je .Lrecv_unknown
1:  call lsp_receiver_binding
    test rdx, rdx; jz .Lrecv_namespace
    cmp dword ptr [rdx + NODE_OFF_TYPE], TY_UNKNOWN; jne .Lrecv_checked
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_LET; jne .Lrecv_unknown
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, qword ptr [rip + g_node_count]; jae .Lrecv_unknown
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov eax, TY_I64
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; je .Lrecv_ret
    mov eax, TY_BOOL
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BOOL; je .Lrecv_ret
    mov eax, TY_F64
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_FLOAT; je .Lrecv_ret
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_STR; je .Lrecv_str
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_STRUCT_LIT; je .Lrecv_type
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_CALL; jne .Lrecv_unknown
    cmp dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW; je .Lrecv_aux
    cmp dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_ZEROED; je .Lrecv_aux
    cmp dword ptr [rdx + NODE_OFF_SYM], BUILTIN_SB_NEW; jne .Lrecv_unknown
.Lrecv_aux:
    mov eax, dword ptr [rdx + NODE_OFF_AUX]; ret
.Lrecv_checked:
    # Unknown fields and invalid annotations recover as i64. Suppress the
    # synthetic type only when the diagnostic points at this field/type.
    cmp dword ptr [rdx + NODE_OFF_TYPE], TY_I64; jne .Lrecv_type
    mov eax, dword ptr [rdx + NODE_OFF_TOK]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_FIELD; je 1f
    add eax, 2                             # name ':' type
1:  cmp rax, qword ptr [rip + g_tok_count]; jae .Lrecv_unknown
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rax, qword ptr [rax + TOK_OFF_LINE] # packed line and column
    lea rcx, [rip + g_lsp_diags]
    mov r8, qword ptr [rip + g_lsp_diag_cnt]
2:  test r8, r8; jz .Lrecv_type
    cmp rax, qword ptr [rcx]; je .Lrecv_unknown
    add rcx, 40; dec r8; jmp 2b
.Lrecv_type:
    mov eax, dword ptr [rdx + NODE_OFF_TYPE]
.Lrecv_ret:
    ret
.Lrecv_str:
    mov eax, TY_STR; ret
.Lrecv_namespace:
    # The parser records namespace aliases before sema resolves imports.
    # Only consider the active document and never match a named import.
    mov r11, r9; shl r11, TOK_SHIFT; add r11, qword ptr [rip + g_toks]
    xor r8d, r8d
    mov r10, qword ptr [rip + g_imp_tab]
.Lrecv_import:
    cmp r8, qword ptr [rip + g_imp_count]; jae .Lrecv_chk_enum
    cmp dword ptr [r10 + IMP_OFF_MOD], 0; jne .Lrecv_skip
    cmp dword ptr [r10 + IMP_OFF_REMOTE], -1; jne .Lrecv_skip
    mov eax, dword ptr [r10 + IMP_OFF_LOCAL]
    cmp rax, qword ptr [rip + g_tok_count]; jae .Lrecv_skip
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [r11 + TOK_OFF_LEN]
    cmp ecx, dword ptr [rax + TOK_OFF_LEN]; jne .Lrecv_skip
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    repe cmpsb; jne .Lrecv_skip
    mov eax, dword ptr [r10 + IMP_OFF_TARGET]
    call sema_builtin_module
    test rdx, rdx; jz .Lrecv_unknown
    mov eax, -1; ret
.Lrecv_skip:
    add r10, 1 << IMP_SHIFT
    inc r8; jmp .Lrecv_import
.Lrecv_chk_enum:
    # Check enum name -> return -2 with edx = enum_idx (#310)
    push r11
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]
    mov esi, dword ptr [r11 + TOK_OFF_LEN]
    call enum_find
    pop r11
    cmp eax, -1; je .Lrecv_chk_static
    mov edx, eax
    mov eax, -2
    ret
.Lrecv_chk_static:
    # Check built-in type names: StringBuilder, Vec, Map, Set, integers, floats (#310)
    push r11
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]
    mov esi, dword ptr [r11 + TOK_OFF_LEN]
    lea rdx, [rip + .Lkw_vec]; call slice_eq_cstr
    test eax, eax; jnz .Lrs_vec
    mov r11, qword ptr [rsp]
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]; mov esi, dword ptr [r11 + TOK_OFF_LEN]
    lea rdx, [rip + .Lkw_sb]; call slice_eq_cstr
    test eax, eax; jnz .Lrs_new
    mov r11, qword ptr [rsp]
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]; mov esi, dword ptr [r11 + TOK_OFF_LEN]
    lea rdx, [rip + .Lkw_map]; call slice_eq_cstr
    test eax, eax; jnz .Lrs_new
    mov r11, qword ptr [rsp]
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]; mov esi, dword ptr [r11 + TOK_OFF_LEN]
    lea rdx, [rip + .Lkw_set]; call slice_eq_cstr
    test eax, eax; jnz .Lrs_new
    # Integer types: i8/i16/i32/i64/u8/u16/u32/u64/isize/usize -> parse, MIN, MAX
    lea rcx, [rip + .Lstatic_int_names]
1:  mov rdx, qword ptr [rcx]
    test rdx, rdx; jz 2f
    push rcx
    mov r11, qword ptr [rsp + 8]
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]; mov esi, dword ptr [r11 + TOK_OFF_LEN]
    call slice_eq_cstr
    pop rcx
    test eax, eax; jnz .Lrs_int
    add rcx, 8; jmp 1b
2:  # Float types: f32/f64 -> parse
    mov r11, qword ptr [rsp]
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]; mov esi, dword ptr [r11 + TOK_OFF_LEN]
    lea rdx, [rip + .Lp_f64]; call slice_eq_cstr
    test eax, eax; jnz .Lrs_flt
    mov r11, qword ptr [rsp]
    mov rdi, qword ptr [r11 + TOK_OFF_PTR]; mov esi, dword ptr [r11 + TOK_OFF_LEN]
    lea rdx, [rip + .Lp_f32]; call slice_eq_cstr
    test eax, eax; jnz .Lrs_flt
    pop r11
    jmp .Lrecv_unknown
.Lrs_vec:
    pop r11; lea rdx, [rip + .Lstatic_vec_tab]; mov eax, -3; ret
.Lrs_new:
    pop r11; lea rdx, [rip + .Lstatic_new_tab]; mov eax, -3; ret
.Lrs_int:
    pop r11; lea rdx, [rip + .Lstatic_int_tab]; mov eax, -3; ret
.Lrs_flt:
    pop r11; lea rdx, [rip + .Lstatic_flt_tab]; mov eax, -3; ret
.Lrecv_unknown:
    mov eax, TY_UNKNOWN; ret

# lsp_decl_bounds(edi=name_tok in mod 0) -> eax=start_tok, edx=end_tok (#583)
# Finds the enclosing declaration span (keyword..matching '}' or ';') for documentSymbol `range`.
lsp_decl_bounds:
    mov eax, edi
    mov edx, edi
    cmp qword ptr [rip + g_mod_count], 0; je .Ldb_ret
    lea r8, [rip + g_mod_tab]
    mov r9d, dword ptr [r8 + MOD_OFF_TOK0]
    mov r10d, dword ptr [r8 + MOD_OFF_TOK1]
    cmp edi, r9d; jb .Ldb_ret
    cmp edi, r10d; jae .Ldb_ret
    mov r11, qword ptr [rip + g_toks]
    # Walk backwards over declaration keyword + modifiers (function/struct/enum, async/unsafe/extern/export)
    mov ecx, edi
    cmp ecx, r9d; jbe .Ldb_fwd
    mov eax, ecx; dec eax; shl rax, TOK_SHIFT; add rax, r11
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_FN; je 1f
    cmp eax, TOK_STRUCT; je 1f
    cmp eax, TOK_ENUM; jne .Ldb_fwd
1:  dec ecx
2:  cmp ecx, r9d; jbe .Ldb_fwd
    mov eax, ecx; dec eax; shl rax, TOK_SHIFT; add rax, r11
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_ASYNC; je 3f
    cmp eax, TOK_UNSAFE; je 3f
    cmp eax, TOK_EXPORT; je 3f
    cmp eax, TOK_EXTERN; je 3f
    cmp eax, TOK_STRING; jne .Ldb_fwd
    # `extern "C"` or `export "C"`: only step back if preceded by extern/export
    lea eax, [ecx - 2]
    cmp eax, r9d; jb .Ldb_fwd
    shl rax, TOK_SHIFT; add rax, r11
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_EXTERN; je 3f
    cmp eax, TOK_EXPORT; jne .Ldb_fwd
3:  dec ecx; jmp 2b
.Ldb_fwd:
    mov eax, ecx                            # start_tok
    # Walk forwards from name_tok + 1 to find matching '{ ... }' or ';'
    lea ecx, [edi + 1]
    mov edx, edi                            # fallback end_tok = name_tok
4:  cmp ecx, r10d; jae .Ldb_ret
    mov r8, rcx; shl r8, TOK_SHIFT; add r8, r11
    mov r8d, dword ptr [r8 + TOK_OFF_KIND]
    cmp r8d, TOK_SEMI; jne 5f
    mov edx, ecx; jmp .Ldb_ret
5:  cmp r8d, TOK_LBRACE; je 6f
    inc ecx; jmp 4b
6:  mov r9d, 1                              # brace depth
    inc ecx
7:  cmp ecx, r10d; jae .Ldb_ret
    mov r8, rcx; shl r8, TOK_SHIFT; add r8, r11
    mov r8d, dword ptr [r8 + TOK_OFF_KIND]
    cmp r8d, TOK_LBRACE; jne 8f
    inc r9d; jmp 9f
8:  cmp r8d, TOK_RBRACE; jne 9f
    dec r9d; jnz 9f
    mov edx, ecx; jmp .Ldb_ret
9:  inc ecx; jmp 7b
.Ldb_ret:
    ret

# lsp_emit_doc_sym_open(rdi=name_ptr, esi=name_len, edx=kind, ecx=def_tok_idx) (r15d = emitted count)
# Emits `{"name":...,"kind":...,"range":{...},"selectionRange":{...}` WITHOUT closing '}' (#583).
lsp_emit_doc_sym_open:
    push rbx; push r12; push r13; push r14
    sub rsp, 32                             # [rsp+0]=sline,[4]=scol,[8]=eline,[12]=ecol,[16]=start_tok,[20]=end_tok
    mov r12, rdi; mov r13d, esi; mov r14d, edx
    mov edi, ecx
    call lsp_resolve_source_tok             # #108: resolve mangled method tok to source tok
    mov ebx, eax
    test r15d, r15d; jz 1f
    mov edi, ','; call lsp_out_ch
1:  lea rdi, [rip + .Lr_sym_pre]; call lsp_out_cstr
    mov rdi, r12; mov rsi, r13; call lsp_out_json_str
    lea rdi, [rip + .Lr_sym_knd]; call lsp_out_cstr
    mov rdi, r14; call lsp_out_u64

    # Default selectionRange = (0,0)-(0,1)
    mov dword ptr [rsp + 0], 0
    mov dword ptr [rsp + 4], 0
    mov dword ptr [rsp + 8], 0
    mov dword ptr [rsp + 12], 1
    cmp rbx, qword ptr [rip + g_tok_count]; jae .Leds_emit_ranges
    # Compute selectionRange from name token ebx
    mov rax, rbx; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov r12d, dword ptr [rax + TOK_OFF_LINE]; dec r12d; test r12d, r12d; jns 21f; xor r12d, r12d
21: mov r13d, dword ptr [rax + TOK_OFF_COL];  dec r13d; test r13d, r13d; jns 22f; xor r13d, r13d
22: mov r14d, dword ptr [rax + TOK_OFF_LEN]
    xor edi, edi
    call lsp_tok_range                      # r13d=sel_start_u16, r14d=sel_end_u16
    mov dword ptr [rsp + 0], r12d
    mov dword ptr [rsp + 4], r13d
    mov dword ptr [rsp + 8], r12d
    mov dword ptr [rsp + 12], r14d

    # Compute enclosing `range` from lsp_decl_bounds(ebx) (#583)
    mov edi, ebx
    call lsp_decl_bounds
    mov dword ptr [rsp + 16], eax           # start_tok
    mov dword ptr [rsp + 20], edx           # end_tok
    # Start of range (from start_tok)
    mov eax, dword ptr [rsp + 16]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov r12d, dword ptr [rax + TOK_OFF_LINE]; dec r12d; test r12d, r12d; jns 31f; xor r12d, r12d
31: mov r13d, dword ptr [rax + TOK_OFF_COL];  dec r13d; test r13d, r13d; jns 32f; xor r13d, r13d
32: mov r14d, dword ptr [rax + TOK_OFF_LEN]
    xor edi, edi
    call lsp_tok_range                      # r13d = range_start_u16
    mov dword ptr [rsp + 24], r12d          # range_start_line
    mov dword ptr [rsp + 28], r13d          # range_start_col
    # End of range (from end_tok)
    mov eax, dword ptr [rsp + 20]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov r12d, dword ptr [rax + TOK_OFF_LINE]; dec r12d; test r12d, r12d; jns 41f; xor r12d, r12d
41: mov r13d, dword ptr [rax + TOK_OFF_COL];  dec r13d; test r13d, r13d; jns 42f; xor r13d, r13d
42: mov r14d, dword ptr [rax + TOK_OFF_LEN]
    xor edi, edi
    call lsp_tok_range                      # r14d = range_end_u16
    jmp .Leds_write

.Leds_emit_ranges:
    mov dword ptr [rsp + 24], 0
    mov dword ptr [rsp + 28], 0
    xor r12d, r12d
    mov r14d, 1

.Leds_write:
    lea rdi, [rip + .Lr_sym_rng]; call lsp_out_cstr
    mov edi, dword ptr [rsp + 24]; call lsp_out_u64
    lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov edi, dword ptr [rsp + 28]; call lsp_out_u64
    lea rdi, [rip + .Lr_end_k]; call lsp_out_cstr
    mov edi, r12d; call lsp_out_u64
    lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov edi, r14d; call lsp_out_u64
    lea rdi, [rip + .Lr_sym_srng]; call lsp_out_cstr
    mov edi, dword ptr [rsp + 0]; call lsp_out_u64
    lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov edi, dword ptr [rsp + 4]; call lsp_out_u64
    lea rdi, [rip + .Lr_end_k]; call lsp_out_cstr
    mov edi, dword ptr [rsp + 8]; call lsp_out_u64
    lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov edi, dword ptr [rsp + 12]; call lsp_out_u64
    lea rdi, [rip + .Lr_sym_endrng]; call lsp_out_cstr
    add rsp, 32
    pop r14; pop r13; pop r12; pop rbx
    ret

# lsp_emit_doc_sym(rdi=name_ptr, esi=name_len, edx=kind, ecx=def_tok_idx) (r15d = emitted count)
lsp_emit_doc_sym:
    call lsp_emit_doc_sym_open
    mov edi, '}'; call lsp_out_ch
    ret

# lsp_emit_comp_item(rdi=label_ptr, esi=label_len, edx=kind, rcx=detail_cstr) (r15d = count)
lsp_emit_comp_item:
    push rbx; push r12; push r13; push r14
    mov r12, rdi; mov r13d, esi; mov r14d, edx; mov rbx, rcx
    test r15d, r15d; jz 1f
    mov edi, ','; call lsp_out_ch
1:  lea rdi, [rip + .Lr_cmp_pre]; call lsp_out_cstr
    mov rdi, r12; mov rsi, r13; call lsp_out_json_str
    lea rdi, [rip + .Lr_sym_knd]; call lsp_out_cstr
    mov rdi, r14; call lsp_out_u64
    lea rdi, [rip + .Lr_cmp_det]; call lsp_out_cstr
    mov rdi, rbx; call cstr_len; mov rsi, rax; mov rdi, rbx
    call lsp_out_json_str
    mov edi, '}'; call lsp_out_ch
    pop r14; pop r13; pop r12; pop rbx
    ret

# ==============================================================================
# Request Param & URI Helpers
# ==============================================================================

lsp_get_params:
    mov rdi, qword ptr [rip + lsp_in_buf]
    mov rsi, rdi; add rsi, qword ptr [rip + lsp_in_len]
    lea rdx, [rip + .Ls_k_params]
    jmp json_find_obj_key

# lsp_column(rdi=UTF-8 text, rsi=length, edx=line0, ecx=column, r8d=direction)
# Convert an editor column to a byte offset (1), or bytes to UTF-16 units (0).
# Count the leading byte of each character, twice for a supplementary scalar.
lsp_column:
    add rsi, rdi
1:  test edx, edx; jz .Lcolumn_start
    cmp rdi, rsi; jae .Lcolumn_missing
    inc rdi
    cmp byte ptr [rdi - 1], 10; jne 1b
    dec edx
    jmp 1b
.Lcolumn_start:
    xor eax, eax                            # byte column
    xor edx, edx                            # UTF-16 column
.Lcolumn_next:
    cmp rdi, rsi; jae .Lcolumn_done
    movzx r9d, byte ptr [rdi]
    cmp r9b, 10; je .Lcolumn_done
    cmp r9b, 13; je .Lcolumn_done
    test r8d, r8d; jnz 1f
    cmp eax, ecx; jae .Lcolumn_done
1:  cmp r9b, 0x80; jb 2f
    cmp r9b, 0xc0; jb .Lcolumn_byte
2:  test r8d, r8d; jz 3f
    cmp edx, ecx; jae .Lcolumn_done
3:  inc edx
    cmp r9b, 0xf0; jb .Lcolumn_byte
    inc edx
.Lcolumn_byte:
    inc eax
    inc rdi
    jmp .Lcolumn_next
.Lcolumn_done:
    test r8d, r8d
    cmovz eax, edx
    ret
.Lcolumn_missing:
    xor eax, eax
    ret

# lsp_doc_column(edi=line0, esi=byte column) -> UTF-16 column in active file.
lsp_doc_column:
    mov edx, edi
    mov ecx, esi
    mov rdi, qword ptr [rip + lsp_doc_buf]
    mov rsi, qword ptr [rip + lsp_doc_len]
    xor r8d, r8d
    jmp lsp_column

# lsp_tok_range(rax=token, edi=module, r13d=byte column, r14d=byte length)
# -> r13d=start, r14d=end in UTF-16. The lexer keeps pointers into module text.
lsp_tok_range:
    push rbx
    mov rbx, qword ptr [rax + TOK_OFF_PTR]
    # Synthetic tokens may have no corresponding line in the module.
    shl rdi, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    add rcx, rdi
    mov rdx, qword ptr [rcx + MOD_OFF_TEXT]
    mov rdi, rbx
    sub rdi, r13
    cmp rdi, rdx; jb 1f
    add rdx, qword ptr [rcx + MOD_OFF_LEN]
    lea rax, [rbx + r14]
    cmp rax, rdx; ja 1f
    mov rsi, r13
    mov ecx, r13d
    xor edx, edx
    xor r8d, r8d
    call lsp_column
    mov r13d, eax
    mov rdi, rbx
    mov rsi, r14
    mov ecx, r14d
    xor edx, edx
    xor r8d, r8d
    call lsp_column
    mov r14d, eax
1:  add r14d, r13d
    pop rbx
    ret

# lsp_get_position() -> eax=line0, edx=byte column (or eax=-1)
lsp_get_position:
    push rbx; push r12
    call lsp_get_params
    test rax, rax; jz .Lgp_none
    mov r12, qword ptr [rip + lsp_in_buf]; add r12, qword ptr [rip + lsp_in_len]
    mov rdi, rax; mov rsi, r12; lea rdx, [rip + .Ls_k_pos]
    call json_find_obj_key
    test rax, rax; jz .Lgp_none
    mov rbx, rax                            # position obj
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Ls_k_line]
    call json_find_obj_key
    test rax, rax; jz .Lgp_none
    mov rdi, rax; call json_extract_int
    push rax
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Ls_k_char]
    call json_find_obj_key
    test rax, rax; jz 1f
    mov rdi, rax; call json_extract_int
    mov rcx, rax
    pop rbx
    mov eax, 0x7fffffff
    cmp rcx, rax; ja .Lgp_none
    cmp rbx, rax; ja .Lgp_none
    mov edx, ebx
    mov rdi, qword ptr [rip + lsp_doc_buf]
    mov rsi, qword ptr [rip + lsp_doc_len]
    mov r8d, 1
    call lsp_column
    mov edx, eax
    mov eax, ebx
    pop r12; pop rbx; ret
1:  pop rax
.Lgp_none:
    mov eax, -1; xor edx, edx
    pop r12; pop rbx; ret

# Emit a complete URI. Escape UTF-8 bytes so e.g. '#' in a directory name
# cannot turn the rest of the imported path into a fragment.
lsp_out_file_uri:
    push rbx; push r12; push r13
    mov rbx, rdi
    lea r13, [rip + .Ls_hex_digits]
    mov edi, '"'; call lsp_out_ch
    lea rdi, [rip + .Ls_file_pfx]; mov esi, 7; call lsp_out_bytes
.if HOST_WIN64
    cmp byte ptr [rbx + 1], ':'; jne 1f
    mov edi, '/'; call lsp_out_ch
.endif
1:  movzx r12d, byte ptr [rbx]
    test r12d, r12d; jz 4f
    inc rbx
    mov edi, r12d
    cmp dil, '/'; je 3f
.if HOST_WIN64
    cmp dil, ':'; je 3f
.endif
    cmp dil, '-'; je 3f
    cmp dil, '.'; je 3f
    cmp dil, '_'; je 3f
    cmp dil, '~'; je 3f
    lea eax, [rdi - '0']; cmp eax, 9; jbe 3f
    mov eax, edi; or eax, 32; sub eax, 'a'; cmp eax, 25; jbe 3f
    mov edi, '%'; call lsp_out_ch
    mov eax, r12d; shr eax, 4
    movzx edi, byte ptr [r13 + rax]; call lsp_out_ch
    and r12d, 15
    movzx edi, byte ptr [r13 + r12]
3:  call lsp_out_ch
    jmp 1b
4:  mov edi, '"'; call lsp_out_ch
    pop r13; pop r12; pop rbx; ret

lsp_uri_to_path:
    lea rdi, [rip + lsp_doc_path]
    lea rsi, [rip + lsp_doc_uri]
    mov rcx, qword ptr [rip + lsp_doc_uri_len]
# lsp_decode_path(rdi=destination, rsi=URI, rcx=length)
lsp_decode_path:
    cmp rcx, 7; jb 1f
    # Check "file://"
    cmp dword ptr [rsi], 0x656C6966; jne 1f # "file"
    cmp word ptr [rsi + 4], 0x2F3A; jne 1f  # ":/"
    cmp byte ptr [rsi + 6], '/'; jne 1f
    add rsi, 7; sub rcx, 7
1:  xor r8d, r8d                            # src idx
    xor r9d, r9d                            # dst idx
2:  cmp r8, rcx; jae 9f
    cmp r9, LSP_URI_CAP - 1; jae 9f
    movzx eax, byte ptr [rsi + r8]
    cmp al, '%'; jne 3f
    lea r10, [r8 + 2]
    cmp r10, rcx; jae 3f
    movzx edx, byte ptr [rsi + r8 + 1]; call lsp_hex_nib; shl eax, 4; mov r10d, eax
    movzx edx, byte ptr [rsi + r8 + 2]; call lsp_hex_nib; or eax, r10d
    add r8, 2
3:  mov byte ptr [rdi + r9], al
    inc r8; inc r9; jmp 2b
9:  mov byte ptr [rdi + r9], 0
.if HOST_WIN64
    # file:///C:/... and file:///c%3A/... both name drive paths.
    cmp r9, 4; jb 4f
    cmp byte ptr [rdi], '/'; jne 4f
    cmp word ptr [rdi + 2], 0x2f3a; jne 4f
    movzx eax, byte ptr [rdi + 1]
    or eax, 32; sub eax, 'a'; cmp eax, 25; ja 4f
    lea rsi, [rdi + 1]
    mov rcx, r9; rep movsb                  # include NUL
4:
.endif
    ret

lsp_hex_nib:
    mov eax, edx
    sub eax, '0'; cmp eax, 9; jbe 1f
    mov eax, edx
    or eax, 0x20
    sub eax, 'a'; cmp eax, 5; ja 2f
    add eax, 10; ret
1:  ret
2:  xor eax, eax; ret

# ==============================================================================
# Minimal Spec-Compliant JSON Scanner & Extractor
# ==============================================================================

# json_find_obj_key(rdi=obj_ptr, rsi=end_ptr, rdx=key_cstr) -> rax (value start ptr, or 0)
json_find_obj_key:
    push rbx; push r12; push r13; push r14
    mov r12, rdi; mov r13, rsi; mov r14, rdx
    # Skip whitespace to '{'
1:  cmp r12, r13; jae .Ljf_none
    movzx eax, byte ptr [r12]
    cmp al, '{'; je 2f
    cmp al, ' '; je 11f; cmp al, 9; je 11f; cmp al, 10; je 11f; cmp al, 13; je 11f
    jmp .Ljf_none
11: inc r12; jmp 1b
2:  inc r12                                 # enter depth 1
    mov ebx, 1                              # depth

.Ljf_loop:
    cmp r12, r13; jae .Ljf_none
    movzx eax, byte ptr [r12]
    cmp al, ' '; je .Ljf_adv; cmp al, 9; je .Ljf_adv; cmp al, 10; je .Ljf_adv
    cmp al, 13; je .Ljf_adv; cmp al, ','; je .Ljf_adv
    cmp al, '{'; je .Ljf_inc
    cmp al, '['; je .Ljf_inc
    cmp al, '}'; je .Ljf_dec
    cmp al, ']'; je .Ljf_dec
    cmp al, '"'; jne .Ljf_adv

    # Parse string literal [r8 .. r9)
    inc r12
    mov r8, r12                             # str start
.Ljf_str:
    cmp r12, r13; jae .Ljf_none
    movzx eax, byte ptr [r12]
    cmp al, '\\'; jne 3f
    add r12, 2; jmp .Ljf_str
3:  cmp al, '"'; je 4f
    inc r12; jmp .Ljf_str
4:  mov r9, r12                             # str end
    inc r12                                 # past closing '"'
    cmp ebx, 1; jne .Ljf_loop               # only match keys at depth 1!
    # Check if followed by ':' (it is a key, not a string value)
    mov r10, r12
5:  cmp r10, r13; jae .Ljf_none
    movzx eax, byte ptr [r10]
    cmp al, ' '; je 51f; cmp al, 9; je 51f; cmp al, 10; je 51f; cmp al, 13; je 51f
    cmp al, ':'; jne .Ljf_loop
    inc r10
6:  cmp r10, r13; jae .Ljf_none
    movzx eax, byte ptr [r10]
    cmp al, ' '; je 61f; cmp al, 9; je 61f; cmp al, 10; je 61f; cmp al, 13; je 61f
    jmp 7f
51: inc r10; jmp 5b
61: inc r10; jmp 6b
7:  # Compare [r8..r9) with key_cstr (r14)
    push r10
    mov rdi, r8; mov rsi, r9; sub rsi, r8; mov rdx, r14
    call slice_eq_cstr
    pop r10
    test eax, eax; jnz .Ljf_found
    mov r12, r10                            # skip to value and keep scanning
    jmp .Ljf_loop
.Ljf_found:
    mov rax, r10
    pop r14; pop r13; pop r12; pop rbx; ret
.Ljf_inc:
    inc ebx; inc r12; jmp .Ljf_loop
.Ljf_dec:
    dec ebx; jz .Ljf_none
    inc r12; jmp .Ljf_loop
.Ljf_adv:
    inc r12; jmp .Ljf_loop
.Ljf_none:
    xor eax, eax
    pop r14; pop r13; pop r12; pop rbx; ret

# json_last_change(rdi=contentChanges, rsi=end) -> final change object or 0.
# Each full change supersedes all earlier ones, including in a single message.
json_last_change:
    xor eax, eax
    cmp rdi, rsi; jae 9f
    cmp byte ptr [rdi], '['; jne 9f
    mov ecx, 1
1:  inc rdi
    cmp rdi, rsi; jae 8f
    mov dl, byte ptr [rdi]
    cmp dl, '"'; je 5f
    cmp dl, '{'; jne 2f
    cmp ecx, 1; cmove rax, rdi
    jmp 3f
2:  cmp dl, '['; jne 4f
3:  inc ecx
    jmp 1b
4:  cmp dl, '}'; je 6f
    cmp dl, ']'; jne 1b
6:  dec ecx; jnz 1b
    ret
5:  inc rdi
    cmp rdi, rsi; jae 8f
    cmp byte ptr [rdi], '"'; je 1b
    cmp byte ptr [rdi], 92; jne 5b
    inc rdi; jmp 5b
8:  xor eax, eax
9:  ret

# json_hex4(r12=last byte before four hex digits) -> eax=code unit or -1.
json_hex4:
    xor r8d, r8d
    mov r9d, 4
1:  inc r12
    movzx eax, byte ptr [r12]
    sub eax, '0'
    cmp eax, 9; jbe 2f
    or eax, 32
    sub eax, 'a' - '0'
    cmp eax, 5; ja 3f
    add eax, 10
2:  shl r8d, 4
    or r8d, eax
    dec r9d; jnz 1b
    mov eax, r8d
    ret
3:  mov eax, -1
    ret

# json_extract_str(rdi=value, rsi=destination, rdx=capacity without terminator)
# -> UTF-8 byte length or -1. Reject partial strings and unpaired surrogates.
json_extract_str:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, rsi; mov rbx, rdx
    xor ecx, ecx
    cmp byte ptr [r12], '"'; jne .Ljes_bad
    inc r12
.Ljes_loop:
    movzx eax, byte ptr [r12]
    cmp al, 32; jb .Ljes_bad
    cmp al, '"'; je .Ljes_done
    cmp al, 92; jne .Ljes_emit
    inc r12
    movzx eax, byte ptr [r12]
    cmp al, 92; je .Ljes_emit
    cmp al, '"'; je .Ljes_emit
    cmp al, '/'; je .Ljes_emit
    cmp al, 'n'; jne 1f; mov al, 10; jmp .Ljes_emit
1:  cmp al, 'r'; jne 2f; mov al, 13; jmp .Ljes_emit
2:  cmp al, 't'; jne 3f; mov al, 9;  jmp .Ljes_emit
3:  cmp al, 'b'; jne 4f; mov al, 8;  jmp .Ljes_emit
4:  cmp al, 'f'; jne 5f; mov al, 12; jmp .Ljes_emit
5:  cmp al, 'u'; jne .Ljes_bad
    call json_hex4
    test eax, eax; jle .Ljes_bad
    cmp eax, 0x80; jb .Ljes_emit
    cmp eax, 0xd800; jb .Ljes_utf8
    cmp eax, 0xe000; jae .Ljes_utf8
    cmp eax, 0xdc00; jae .Ljes_bad
    cmp byte ptr [r12 + 1], 92; jne .Ljes_bad
    cmp byte ptr [r12 + 2], 'u'; jne .Ljes_bad
    add r12, 2
    sub eax, 0xd800
    shl eax, 10
    mov r10d, eax
    call json_hex4
    sub eax, 0xdc00
    cmp eax, 0x3ff; ja .Ljes_bad
    lea eax, [rax + r10 + 0x10000]
.Ljes_utf8:
    mov edx, 2
    mov r8d, 0xc0
    cmp eax, 0x800; jb 1f
    inc edx
    mov r8d, 0xe0
    cmp eax, 0x10000; jb 1f
    inc edx
    mov r8d, 0xf0
1:  lea r9, [rcx + rdx]
    cmp r9, rbx; ja .Ljes_bad
    lea rdi, [r13 + rcx]
    mov rcx, r9
2:  mov r9d, eax
    and r9d, 63
    or r9d, 0x80
    dec edx
    mov byte ptr [rdi + rdx], r9b
    shr eax, 6
    cmp edx, 1; ja 2b
    or eax, r8d
    mov byte ptr [rdi], al
    jmp .Ljes_next
.Ljes_emit:
    cmp rcx, rbx; jae .Ljes_bad
    mov byte ptr [r13 + rcx], al
    inc rcx
.Ljes_next:
    inc r12
    jmp .Ljes_loop
.Ljes_bad:
    mov byte ptr [r13], 0
    mov rax, -1
    jmp .Ljes_ret
.Ljes_done:
    mov byte ptr [r13 + rcx], 0
    mov rax, rcx
.Ljes_ret:
    pop r13; pop r12; pop rbx; ret

# json_raw_span(rdi=val_ptr, rsi=end_ptr) -> rax (byte length of string/number/null id, or 0) (#587)
json_raw_span:
    xor eax, eax
    cmp rdi, rsi; jae .Ljrs_ret
    movzx edx, byte ptr [rdi]
    cmp dl, '"'; je .Ljrs_str
    cmp dl, '{'; je .Ljrs_ret
    cmp dl, '['; je .Ljrs_ret
    xor ecx, ecx
1:  lea r8, [rdi + rcx]
    cmp r8, rsi; jae 2f
    movzx edx, byte ptr [r8]
    cmp dl, ' '; jbe 2f; cmp dl, ','; je 2f; cmp dl, '}'; je 2f; cmp dl, ']'; je 2f
    inc rcx; jmp 1b
2:  mov rax, rcx
    ret
.Ljrs_str:
    mov ecx, 1
3:  lea r8, [rdi + rcx]
    cmp r8, rsi; jae .Ljrs_ret
    movzx edx, byte ptr [r8]
    cmp dl, '\\'; jne 4f
    add rcx, 2; jmp 3b
4:  inc rcx
    cmp dl, '"'; jne 3b
    mov rax, rcx
.Ljrs_ret:
    ret

# json_validate(rdi=buf, rsi=end) -> eax (1 if valid RFC 8259 JSON, 0 otherwise) (#585)
json_validate:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, rsi
    xor ebx, ebx                            # nesting depth
    call .Ljv_val
    test eax, eax; jz .Ljv_done
    call .Ljv_ws
    cmp r12, r13; je 1f
    xor eax, eax; jmp .Ljv_done
1:  mov eax, 1
.Ljv_done:
    pop r13; pop r12; pop rbx
    ret

.Ljv_ws:
1:  cmp r12, r13; jae 2f
    movzx eax, byte ptr [r12]
    cmp al, ' '; je 3f; cmp al, 9; je 3f; cmp al, 10; je 3f; cmp al, 13; je 3f
2:  ret
3:  inc r12; jmp 1b

.Ljv_str:
    cmp r12, r13; jae .Ljv_bad
    cmp byte ptr [r12], '"'; jne .Ljv_bad
    inc r12
1:  cmp r12, r13; jae .Ljv_bad
    movzx eax, byte ptr [r12]
    cmp al, '"'; je .Ljv_str_ok
    cmp al, 0x20; jb .Ljv_bad
    cmp al, '\\'; jne 2f
    inc r12
    cmp r12, r13; jae .Ljv_bad
    movzx eax, byte ptr [r12]
    cmp al, '"'; je 2f; cmp al, '\\'; je 2f; cmp al, '/'; je 2f
    cmp al, 'b'; je 2f; cmp al, 'f'; je 2f; cmp al, 'n'; je 2f
    cmp al, 'r'; je 2f; cmp al, 't'; je 2f
    cmp al, 'u'; jne .Ljv_bad
    inc r12
    mov ecx, 4
3:  cmp r12, r13; jae .Ljv_bad
    movzx eax, byte ptr [r12]
    sub eax, '0'; cmp eax, 9; jbe 4f
    movzx eax, byte ptr [r12]
    or eax, 32; sub eax, 'a'; cmp eax, 5; ja .Ljv_bad
4:  inc r12; dec ecx; jnz 3b
    jmp 1b
2:  inc r12; jmp 1b
.Ljv_str_ok:
    inc r12
    mov eax, 1; ret

.Ljv_val:
    call .Ljv_ws
    cmp r12, r13; jae .Ljv_bad
    movzx eax, byte ptr [r12]
    cmp al, '{'; je .Ljv_obj
    cmp al, '['; je .Ljv_arr
    cmp al, '"'; je .Ljv_str
    cmp al, 't'; je .Ljv_true
    cmp al, 'f'; je .Ljv_false
    cmp al, 'n'; je .Ljv_null
    cmp al, '-'; je .Ljv_num
    sub eax, '0'; cmp eax, 9; jbe .Ljv_num
.Ljv_bad:
    xor eax, eax; ret

.Ljv_true:
    mov rax, r13; sub rax, r12; cmp rax, 4; jb .Ljv_bad
    cmp dword ptr [r12], 0x65757274; jne .Ljv_bad
    add r12, 4; mov eax, 1; ret

.Ljv_false:
    mov rax, r13; sub rax, r12; cmp rax, 5; jb .Ljv_bad
    cmp dword ptr [r12], 0x736c6166; jne .Ljv_bad
    cmp byte ptr [r12 + 4], 'e'; jne .Ljv_bad
    add r12, 5; mov eax, 1; ret

.Ljv_null:
    mov rax, r13; sub rax, r12; cmp rax, 4; jb .Ljv_bad
    cmp dword ptr [r12], 0x6c6c756e; jne .Ljv_bad
    add r12, 4; mov eax, 1; ret

.Ljv_num:
    cmp byte ptr [r12], '-'; jne 1f
    inc r12
    cmp r12, r13; jae .Ljv_bad
1:  movzx eax, byte ptr [r12]
    cmp al, '0'; jne 2f
    inc r12; jmp 4f
2:  sub eax, '1'; cmp eax, 8; ja .Ljv_bad
    inc r12
3:  cmp r12, r13; jae 4f
    movzx eax, byte ptr [r12]
    sub eax, '0'; cmp eax, 9; ja 4f
    inc r12; jmp 3b
4:  cmp r12, r13; jae 7f
    cmp byte ptr [r12], '.'; jne 6f
    inc r12
    cmp r12, r13; jae .Ljv_bad
    movzx eax, byte ptr [r12]
    sub eax, '0'; cmp eax, 9; ja .Ljv_bad
    inc r12
5:  cmp r12, r13; jae 7f
    movzx eax, byte ptr [r12]
    sub eax, '0'; cmp eax, 9; ja 6f
    inc r12; jmp 5b
6:  cmp r12, r13; jae 7f
    movzx eax, byte ptr [r12]
    cmp al, 'e'; je 61f; cmp al, 'E'; jne 7f
61: inc r12
    cmp r12, r13; jae .Ljv_bad
    movzx eax, byte ptr [r12]
    cmp al, '+'; je 62f; cmp al, '-'; jne 63f
62: inc r12
    cmp r12, r13; jae .Ljv_bad
63: movzx eax, byte ptr [r12]
    sub eax, '0'; cmp eax, 9; ja .Ljv_bad
    inc r12
64: cmp r12, r13; jae 7f
    movzx eax, byte ptr [r12]
    sub eax, '0'; cmp eax, 9; ja 7f
    inc r12; jmp 64b
7:  mov eax, 1; ret

.Ljv_obj:
    cmp ebx, 64; jae .Ljv_bad
    inc ebx; inc r12
    call .Ljv_ws
    cmp r12, r13; jae .Ljv_nest_bad
    cmp byte ptr [r12], '}'; jne 1f
    inc r12; dec ebx; mov eax, 1; ret
1:  call .Ljv_str
    test eax, eax; jz .Ljv_nest_bad
    call .Ljv_ws
    cmp r12, r13; jae .Ljv_nest_bad
    cmp byte ptr [r12], ':'; jne .Ljv_nest_bad
    inc r12
    call .Ljv_val
    test eax, eax; jz .Ljv_nest_bad
    call .Ljv_ws
    cmp r12, r13; jae .Ljv_nest_bad
    movzx eax, byte ptr [r12]
    cmp al, '}'; jne 2f
    inc r12; dec ebx; mov eax, 1; ret
2:  cmp al, ','; jne .Ljv_nest_bad
    inc r12
    call .Ljv_ws
    jmp 1b

.Ljv_arr:
    cmp ebx, 64; jae .Ljv_bad
    inc ebx; inc r12
    call .Ljv_ws
    cmp r12, r13; jae .Ljv_nest_bad
    cmp byte ptr [r12], ']'; jne 1f
    inc r12; dec ebx; mov eax, 1; ret
1:  call .Ljv_val
    test eax, eax; jz .Ljv_nest_bad
    call .Ljv_ws
    cmp r12, r13; jae .Ljv_nest_bad
    movzx eax, byte ptr [r12]
    cmp al, ']'; jne 2f
    inc r12; dec ebx; mov eax, 1; ret
2:  cmp al, ','; jne .Ljv_nest_bad
    inc r12
    jmp 1b

.Ljv_nest_bad:
    dec ebx
    xor eax, eax; ret

# json_extract_int(rdi=val_ptr) -> rax
json_extract_int:
    xor eax, eax; xor r8d, r8d
    cmp byte ptr [rdi], '-'; jne 1f
    mov r8d, 1; inc rdi
1:  movzx ecx, byte ptr [rdi]
    sub ecx, '0'; cmp ecx, 9; ja 2f
    imul rax, rax, 10; add rax, rcx
    inc rdi; jmp 1b
2:  test r8d, r8d; jz 3f
    neg rax
3:  ret

# ==============================================================================
# Stdio Transport & Output Builder
# ==============================================================================

# lsp_getc() -> eax (byte 0..255, or -1 on EOF)
lsp_getc:
    mov rax, qword ptr [rip + lsp_rpos]
    cmp rax, qword ptr [rip + lsp_rlen]
    jb .Lgc_hit
    mov edi, STDIN_FD
    mov rsi, qword ptr [rip + lsp_rbuf]
    mov edx, LSP_RBUF_CAP
    call sys_read
    test rax, rax; jle .Lgc_eof
    mov qword ptr [rip + lsp_rlen], rax
    mov qword ptr [rip + lsp_rpos], 0
    xor eax, eax
.Lgc_hit:
    mov rcx, qword ptr [rip + lsp_rbuf]
    movzx edx, byte ptr [rcx + rax]
    inc rax
    mov qword ptr [rip + lsp_rpos], rax
    mov eax, edx
    ret
.Lgc_eof:
    mov eax, -1
    ret

# lsp_read_msg() -> rax (body bytes read into lsp_in_buf, or 0 on EOF)
lsp_read_msg:
    push rbx; push r12; push r13
    xor r12d, r12d                          # content_length
.Lrm_hdr_line:
    xor ebx, ebx
.Lrm_hl_ch:
    call lsp_getc
    cmp eax, -1; je .Lrm_eof
    cmp eax, 10; je .Lrm_hl_end             # '\n'
    cmp eax, 13; je .Lrm_hl_ch              # skip '\r'
    cmp ebx, 254; jae .Lrm_hl_ch
    lea rcx, [rip + lsp_hdr_line]
    mov byte ptr [rcx + rbx], al
    inc ebx; jmp .Lrm_hl_ch
.Lrm_hl_end:
    test ebx, ebx; jz .Lrm_read_body        # empty line ends headers!
    lea rcx, [rip + lsp_hdr_line]
    mov byte ptr [rcx + rbx], 0
    # Case-insensitive prefix match "content-length:" (15 bytes)
    cmp ebx, 15; jb .Lrm_hdr_line
    xor edx, edx
    lea r8, [rip + .Ls_cl_lower]
1:  cmp edx, 15; je 2f
    movzx eax, byte ptr [rcx + rdx]
    cmp al, 'A'; jb 11f; cmp al, 'Z'; ja 11f; or al, 0x20
11: cmp al, byte ptr [r8 + rdx]; jne .Lrm_hdr_line
    inc edx; jmp 1b
2:  lea rdi, [rcx + 15]
3:  cmp byte ptr [rdi], ' '; jne 4f; inc rdi; jmp 3b
4:  call json_extract_int
    mov r12, rax
    jmp .Lrm_hdr_line

.Lrm_read_body:
    test r12, r12; jle .Lrm_hdr_line
    cmp r12, LSP_IN_CAP; jb 5f
    # Discard oversized message body (>= 512 KiB), notify client, and keep serving (#109)
    xor r13d, r13d
.Lrm_skip_big:
    cmp r13, r12; jae .Lrm_big_done
    call lsp_getc
    cmp eax, -1; je .Lrm_eof
    inc r13; jmp .Lrm_skip_big
.Lrm_big_done:
    call lsp_out_reset
    lea rdi, [rip + .Lr_msg_toobig]; call lsp_out_cstr
    call lsp_send_buf
    xor r12d, r12d
    jmp .Lrm_hdr_line
5:  xor r13d, r13d
    mov rbx, qword ptr [rip + lsp_in_buf]
6:  cmp r13, r12; jae 7f
    call lsp_getc
    cmp eax, -1; je .Lrm_eof
    mov byte ptr [rbx + r13], al
    inc r13; jmp 6b
7:  mov byte ptr [rbx + r13], 0
    mov rax, r13
    pop r13; pop r12; pop rbx; ret
.Lrm_eof:
    xor eax, eax
    pop r13; pop r12; pop rbx; ret

lsp_out_reset:
    mov qword ptr [rip + lsp_out_len], 0
    mov qword ptr [rip + lsp_out_overflow], 0
    ret

# Unified text writers for lsp_out_desc and lsp_hv_desc (#795)
lsp_buf_ch:
    mov rax, qword ptr [rsi + LBUF_LEN]
    cmp rax, qword ptr [rsi + LBUF_CAP]; jae 1f
    mov rcx, qword ptr [rsi + LBUF_PTR]
    mov byte ptr [rcx + rax], dil
    inc rax
    mov qword ptr [rsi + LBUF_LEN], rax
    ret
1:  mov qword ptr [rsi + LBUF_OVF], 1
    ret

lsp_buf_bytes:
    push rbx; push r12; push r13; push r14
    mov r12, rdi; mov r13, rsi; mov r14, rdx; xor ebx, ebx
1:  cmp rbx, r13; jae 2f
    movzx edi, byte ptr [r12 + rbx]
    mov rsi, r14
    call lsp_buf_ch
    inc rbx; jmp 1b
2:  pop r14; pop r13; pop r12; pop rbx
    ret

lsp_buf_cstr:
    push rdi; push rsi
    call cstr_len
    mov rsi, rax
    pop rdx
    pop rdi
    jmp lsp_buf_bytes

lsp_buf_u64:
    push r12
    sub rsp, 32
    mov r12, rsi
    mov rax, rdi; xor ecx, ecx; mov r8d, 10
    test rax, rax; jnz 1f
    mov edi, '0'; mov rsi, r12; call lsp_buf_ch
    add rsp, 32; pop r12; ret
1:  test rax, rax; jz 2f
    xor edx, edx; div r8; add dl, '0'
    mov byte ptr [rsp + rcx], dl; inc rcx; jmp 1b
2:  dec rcx; movzx edi, byte ptr [rsp + rcx]
    push rcx; mov rsi, r12; call lsp_buf_ch; pop rcx
    test rcx, rcx; jnz 2b
    add rsp, 32; pop r12; ret

lsp_out_ch:
    lea rsi, [rip + lsp_out_desc]
    jmp lsp_buf_ch

lsp_out_bytes:
    lea rdx, [rip + lsp_out_desc]
    jmp lsp_buf_bytes

lsp_out_cstr:
    lea rsi, [rip + lsp_out_desc]
    jmp lsp_buf_cstr

lsp_out_u64:
    lea rsi, [rip + lsp_out_desc]
    jmp lsp_buf_u64

# lsp_begin_reply(rdi=suffix_cstr or 0): reset output, write JSON-RPC header + id + suffix (#795, #587)
lsp_begin_reply:
    push rbx
    mov rbx, rdi
    call lsp_out_reset
    lea rdi, [rip + .Lr_hdr_id]; call lsp_out_cstr
    mov rdi, qword ptr [rip + lsp_id_ptr]
    mov rsi, qword ptr [rip + lsp_id_len]
    call lsp_out_bytes
    test rbx, rbx; jz 1f
    mov rdi, rbx; call lsp_out_cstr
1:  pop rbx
    ret

# lsp_out_json_str(rdi=ptr, rsi=len): emits "..." with JSON escaping
lsp_out_json_str:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, rsi
    mov edi, '"'; call lsp_out_ch
    xor ebx, ebx
1:  cmp rbx, r13; jae 9f
    movzx eax, byte ptr [r12 + rbx]
    cmp al, '"';  je 2f
    cmp al, '\\'; je 2f
    cmp al, 10;   je 3f
    cmp al, 13;   je 4f
    cmp al, 9;    je 5f
    cmp al, 0x20; jb 6f
    mov edi, eax; call lsp_out_ch; jmp 8f
2:  push rax; mov edi, '\\'; call lsp_out_ch; pop rdi; call lsp_out_ch; jmp 8f
3:  mov edi, '\\'; call lsp_out_ch; mov edi, 'n'; call lsp_out_ch; jmp 8f
4:  mov edi, '\\'; call lsp_out_ch; mov edi, 'r'; call lsp_out_ch; jmp 8f
5:  mov edi, '\\'; call lsp_out_ch; mov edi, 't'; call lsp_out_ch; jmp 8f
6:  # Control char -> \u00XX (#311)
    push rax
    lea rdi, [rip + .Ls_u00]; mov esi, 4; call lsp_out_bytes
    pop rax
    lea rcx, [rip + .Ls_hex_digits]
    mov edx, eax; shr edx, 4; and edx, 15
    push rax; push rcx
    movzx edi, byte ptr [rcx + rdx]; call lsp_out_ch
    pop rcx; pop rax
    and eax, 15
    movzx edi, byte ptr [rcx + rax]; call lsp_out_ch
8:  inc rbx; jmp 1b
9:  mov edi, '"'; call lsp_out_ch
    pop r13; pop r12; pop rbx; ret

lsp_write_all:
    # rdi=ptr, rsi=len -> writes all bytes to STDOUT_FD
    push rbx; push r12
    mov rbx, rdi; mov r12, rsi
1:  test r12, r12; jle 2f
    mov edi, STDOUT_FD; mov rsi, rbx; mov rdx, r12
    call sys_write
    test rax, rax; jle 2f
    add rbx, rax; sub r12, rax; jmp 1b
2:  pop r12; pop rbx; ret

lsp_send_buf:
    # If output overflowed LSP_OUT_CAP, never send truncated JSON (#132)
    cmp qword ptr [rip + lsp_out_overflow], 0
    je .Lsb_write
    mov qword ptr [rip + lsp_out_overflow], 0
    cmp qword ptr [rip + lsp_id_len], 0
    je .Lsb_skip
    lea rdi, [rip + .Lr_err_ovf]
    call lsp_begin_reply
.Lsb_write:
    # Write "Content-Length: <len>\r\n\r\n" + lsp_out_buf[0..len]
    sub rsp, 64
    lea rdi, [rsp]
    lea rsi, [rip + .Ls_cl_hdr]; mov ecx, 16; rep movsb # "Content-Length: "
    mov rax, qword ptr [rip + lsp_out_len]
    lea r9, [rsp + 32]; xor ecx, ecx; mov r8d, 10
    test rax, rax; jnz 1f
    mov byte ptr [r9], '0'; mov ecx, 1; jmp 2f
1:  test rax, rax; jz 2f
    xor edx, edx; div r8; add dl, '0'; mov byte ptr [r9 + rcx], dl; inc rcx; jmp 1b
2:  mov r10d, 16
3:  dec rcx
    mov al, byte ptr [r9 + rcx]; mov byte ptr [rsp + r10], al; inc r10d
    test rcx, rcx; jnz 3b
    mov dword ptr [rsp + r10], 0x0A0D0A0D   # "\r\n\r\n"
    add r10d, 4
    lea rdi, [rsp]; mov rsi, r10; call lsp_write_all
    mov rdi, qword ptr [rip + lsp_out_buf]; mov rsi, qword ptr [rip + lsp_out_len]
    call lsp_write_all
    add rsp, 64
.Lsb_skip:
    ret

# ==============================================================================
# P2/P3 Helpers: #106, #108, #110, #137, #170, #583, #586
# ==============================================================================

# lsp_uri_is_file() -> eax (1 if lsp_doc_uri starts with "file:///", else 0) (#586)
lsp_uri_is_file:
    cmp qword ptr [rip + lsp_doc_uri_len], 8; jb 1f
    lea rcx, [rip + lsp_doc_uri]
    cmp dword ptr [rcx], 0x656C6966; jne 1f # "file"
    cmp dword ptr [rcx + 4], 0x2F2F2F3A; jne 1f # ":///"
    mov eax, 1; ret
1:  xor eax, eax; ret

# lsp_tok_has_valid_uri(edi=tok_idx) -> eax (1 if emitting Location will never produce a relative file:// URI) (#586)
lsp_tok_has_valid_uri:
    push rbx
    call lsp_resolve_source_tok
    mov edi, eax
    call mod_of_tok
    test eax, eax; jz 1f                    # module 0 uses client's own lsp_doc_uri
    shl rax, MOD_SHIFT; lea rcx, [rip + g_mod_tab]; add rax, rcx
    cmp qword ptr [rax + MOD_OFF_DEV], -1; je 1f # open module uses client's own URI
    mov rdx, qword ptr [rax + MOD_OFF_KEY]
    test rdx, rdx; jz 2f
    cmp byte ptr [rdx], '/'; je 1f
.if HOST_WIN64
    cmp byte ptr [rdx], 0; je 2f
    cmp byte ptr [rdx + 1], ':'; je 1f
.endif
2:  xor eax, eax; pop rbx; ret
1:  mov eax, 1; pop rbx; ret

# lsp_rewrite_unsaved_import_diags(): for unsaved non-file:// docs, rewrite relative import diagnostics
# to explain that the document must be saved first (#586).
lsp_rewrite_unsaved_import_diags:
    push rbx; push r12
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_lsp_diag_cnt]; jae 9f
    imul r12, rbx, 40
    lea rcx, [rip + g_lsp_diags]
    add r12, rcx
    mov edi, dword ptr [r12 + 0]            # line1
    mov esi, dword ptr [r12 + 4]            # col1
    call lsp_tok_at_pos
    cmp rax, -1; je 2f
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_STRING; jne 2f
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    cmp ecx, 4; jb 2f
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    cmp byte ptr [rdx + 1], '.'; jne 2f
    cmp byte ptr [rdx + 2], '/'; je 3f
    cmp ecx, 5; jb 2f
    cmp byte ptr [rdx + 2], '.'; jne 2f
    cmp byte ptr [rdx + 3], '/'; jne 2f
3:  lea rcx, [rip + .Ls_unsaved_imp_title]
    mov qword ptr [r12 + 24], rcx
    lea rcx, [rip + .Ls_unsaved_imp_cause]
    mov qword ptr [r12 + 32], rcx
2:  inc rbx; jmp 1b
9:  pop r12; pop rbx
    ret

# lsp_load_manifest_target(): walk up from lsp_doc_path to find nearest luma.toml,
# read its [build] target quietly via project_read_manifest_target, and update g_target (#110).
lsp_load_manifest_target:
    push rbx; push r12; push r13
    lea rbx, [rip + lsp_doc_path]
    cmp byte ptr [rbx], 0; je .Llmt_done
    mov rdi, rbx
    call cstr_len
    mov r12, rax
    lea r13, [rip + lsp_manifest_tmp]
.Llmt_parent:
    test r12, r12; jz .Llmt_try
    cmp byte ptr [rbx + r12 - 1], '/'; je .Llmt_try
    dec r12
    jmp .Llmt_parent
.Llmt_try:
    cmp r12, LSP_URI_CAP - 10; ja .Llmt_next
    mov rdi, r13
    mov rsi, rbx
    mov rcx, r12
    rep movsb
    lea rsi, [rip + g_manifest_path]
    mov ecx, 10
    rep movsb
    sub rsp, 16
    mov rdi, r13
    mov rsi, rsp
    call sys_stat_dev_ino
    add rsp, 16
    test rax, rax; js .Llmt_next
    # Found nearest luma.toml: read its [build] target (if any) and stop walking
    mov rdi, r13
    call project_read_manifest_target
    cmp rax, -1; je .Llmt_done
    mov qword ptr [rip + g_target], rax
    jmp .Llmt_done
.Llmt_next:
    cmp r12, 1; jbe .Llmt_done
    dec r12
    jmp .Llmt_parent
.Llmt_done:
    pop r13; pop r12; pop rbx
    ret

# lsp_resolve_source_tok(edi=tok_idx) -> eax=real source tok_idx (#108)
lsp_resolve_source_tok:
    push rbx
    mov ebx, edi
    cmp rbx, qword ptr [rip + g_tok_count]; jae 1f
    call mod_of_tok
    mov esi, eax
    mov edi, ebx
    pop rbx
    jmp lsp_resolve_source_tok_in_mod
1:  mov eax, ebx
    pop rbx
    ret

# lsp_resolve_source_tok_in_mod(edi=tok_idx, esi=mod_id) -> eax=real source tok_idx (#108)
# If tok_idx is a mangled method token (e.g. C$count), find the source TOK_IDENT at the same line/col in mod_id.
lsp_resolve_source_tok_in_mod:
    push rbx; push r12; push r13; push r14
    mov ebx, edi
    mov r12d, esi
    cmp rbx, qword ptr [rip + g_tok_count]; jae .Lrst_same
    cmp r12, qword ptr [rip + g_mod_count]; jae .Lrst_same
    mov rax, rbx; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    mov rcx, r12; shl rcx, MOD_SHIFT; lea r8, [rip + g_mod_tab]; add rcx, r8
    mov r9, qword ptr [rcx + MOD_OFF_TEXT]
    cmp rdx, r9; jb .Lrst_search
    add r9, qword ptr [rcx + MOD_OFF_LEN]
    cmp rdx, r9; jb .Lrst_same              # already points into module source text
.Lrst_search:
    mov r13d, dword ptr [rax + TOK_OFF_LINE]
    mov r14d, dword ptr [rax + TOK_OFF_COL]
    mov edi, dword ptr [rcx + MOD_OFF_TOK0]
    mov esi, dword ptr [rcx + MOD_OFF_TOK1]
    mov r10, qword ptr [rip + g_toks]
1:  cmp edi, esi; jae .Lrst_same
    mov rdx, rdi; shl rdx, TOK_SHIFT; add rdx, r10
    cmp dword ptr [rdx + TOK_OFF_KIND], TOK_IDENT; jne 2f
    cmp dword ptr [rdx + TOK_OFF_LINE], r13d; jne 2f
    cmp dword ptr [rdx + TOK_OFF_COL], r14d; jne 2f
    mov eax, edi
    jmp .Lrst_ret
2:  inc edi; jmp 1b
.Lrst_same:
    mov eax, ebx
.Lrst_ret:
    pop r14; pop r13; pop r12; pop rbx
    ret

# lsp_fixup_method_bindings(): rewrite mangled method def_toks & call bindings to real source tokens (#108)
lsp_fixup_method_bindings:
    push rbx; push r12; push r13; push r14; push r15
    xor ebx, ebx
.Lfmb_fn:
    cmp rbx, qword ptr [rip + g_fn_count]; jae .Lfmb_done
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    # Only fix up mangled struct methods (`Struct$method`, '$' at index > 0); never touch synthetic `main`!
    mov rdx, qword ptr [rax + FN_OFF_NAME_PTR]
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    cmp ecx, 3; jb .Lfmb_next
    cmp byte ptr [rdx], '$'; je .Lfmb_next
    mov edi, 1
10: cmp edi, ecx; jae .Lfmb_next
    cmp byte ptr [rdx + rdi], '$'; je 11f
    inc edi; jmp 10b
11: mov r12d, dword ptr [rax + FN_OFF_DEF_TOK]
    movzx esi, word ptr [rax + FN_OFF_MOD]
    mov edi, r12d
    call lsp_resolve_source_tok_in_mod
    cmp eax, r12d; je .Lfmb_next
    mov r13d, eax                           # real source tok
    # Update fn def_tok -> real source tok
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov dword ptr [rax + FN_OFF_DEF_TOK], r13d
    # Bind real source tok to itself (r13d + 1)
    lea r14d, [r13d + 1]
    mov rax, r13; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov dword ptr [rax + TOK_OFF_BINDING], r14d
    # Clear mangled token's own binding so it is never emitted as a duplicate reference (#108)
    mov rax, r12; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov dword ptr [rax + TOK_OFF_BINDING], 0
    # Rewrite every source token bound to (mangled_tok + 1) -> (src_tok + 1)
    lea r15d, [r12d + 1]
    xor ecx, ecx
.Lfmb_mod:
    cmp rcx, qword ptr [rip + g_mod_count]; jae .Lfmb_next
    mov rdx, rcx; shl rdx, MOD_SHIFT; lea r8, [rip + g_mod_tab]; add rdx, r8
    mov edi, dword ptr [rdx + MOD_OFF_TOK0]
    mov esi, dword ptr [rdx + MOD_OFF_TOK1]
    mov r9, qword ptr [rip + g_toks]
1:  cmp edi, esi; jae 3f
    cmp edi, r12d; je 2f
    mov rax, rdi; shl rax, TOK_SHIFT; add rax, r9
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_IDENT; jne 2f
    cmp dword ptr [rax + TOK_OFF_BINDING], r15d; jne 2f
    mov dword ptr [rax + TOK_OFF_BINDING], r14d
2:  inc edi; jmp 1b
3:  inc rcx; jmp .Lfmb_mod
.Lfmb_next:
    inc rbx; jmp .Lfmb_fn
.Lfmb_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# lsp_diag_hash() -> rax: 64-bit hash of current g_lsp_diags (0 when g_lsp_diag_cnt == 0) (#170)
lsp_diag_hash:
    mov rcx, qword ptr [rip + g_lsp_diag_cnt]
    test rcx, rcx; jnz 1f
    xor eax, eax; ret
1:  movabs rax, 14695981039346656037
    movabs r8, 1099511628211
    xor rax, rcx
    imul rax, r8
    xor edx, edx
    lea r9, [rip + g_lsp_diags]
2:  cmp rdx, rcx; jae 9f
    imul r10, rdx, 40
    add r10, r9
    mov r11, qword ptr [r10 + 0]            # line + col
    xor rax, r11; imul rax, r8
    mov r11d, dword ptr [r10 + 8]           # len
    xor rax, r11; imul rax, r8
    mov r11, qword ptr [r10 + 16]           # code_cstr ptr
    test r11, r11; jz 3f
    movzx r11d, word ptr [r11 + 2]          # code digits
    xor rax, r11; imul rax, r8
3:  mov r11, qword ptr [r10 + 24]           # title ptr
    xor rax, r11; imul rax, r8
    inc rdx; jmp 2b
9:  test rax, rax; jnz 10f
    mov eax, 1                              # non-zero when diagnostics exist
10: ret

# lsp_refresh_others(edi=reactivate_current): re-analyze other open docs and publish only if diagnostics changed (#170)
lsp_refresh_others:
    push rbx; push r12; push r13; push r14; push r15
    mov r15d, edi                           # reactivate_current flag
    # Save current URI in lsp_saved_uri
    mov rcx, qword ptr [rip + lsp_doc_uri_len]
    mov qword ptr [rip + lsp_saved_uri_len], rcx
    lea rdi, [rip + lsp_saved_uri]
    lea rsi, [rip + lsp_doc_uri]
    rep movsb
    xor r14d, r14d                          # did_activate_other = 0

    mov rbx, qword ptr [rip + lsp_docs]
    mov r12, rbx; add r12, qword ptr [rip + lsp_used]
.Lro_loop:
    cmp rbx, r12; jae .Lro_restore
    test qword ptr [rbx + LD_FLAGS], 1; jnz .Lro_next
    # Skip if URI matches saved URI
    mov rcx, qword ptr [rbx + LD_URI]
    cmp rcx, qword ptr [rip + lsp_saved_uri_len]; jne .Lro_check
    lea rdi, [rip + lsp_saved_uri]
    mov rsi, qword ptr [rbx + LD_TEXT]
    lea rsi, [rbx + rsi + LD_FIXED]
    repe cmpsb
    je .Lro_next
.Lro_check:
    # Copy this doc's URI into lsp_doc_uri and analyze it
    mov rcx, qword ptr [rbx + LD_URI]
    mov qword ptr [rip + lsp_doc_uri_len], rcx
    lea rdi, [rip + lsp_doc_uri]
    mov rsi, qword ptr [rbx + LD_TEXT]
    lea rsi, [rbx + rsi + LD_FIXED]
    rep movsb
    mov byte ptr [rdi], 0
    mov r13, qword ptr [rbx + LD_DHASH]     # previous diagnostic hash
    mov rax, rbx
    call lsp_activate
    mov r14d, 1
    call lsp_diag_hash
    cmp rax, r13; je .Lro_next
    # Diagnostics changed! Update hash and publish
    mov qword ptr [rbx + LD_DHASH], rax
    call lsp_publish_diagnostics
.Lro_next:
    mov rax, qword ptr [rbx + LD_URI]
    add rax, qword ptr [rbx + LD_TEXT]
    lea rbx, [rbx + rax + LD_FIXED]
    jmp .Lro_loop

.Lro_restore:
    # Restore saved URI and reactivate original doc if we switched away
    mov rcx, qword ptr [rip + lsp_saved_uri_len]
    mov qword ptr [rip + lsp_doc_uri_len], rcx
    lea rdi, [rip + lsp_doc_uri]
    lea rsi, [rip + lsp_saved_uri]
    rep movsb
    mov byte ptr [rdi], 0
    test r15d, r15d; jz .Lro_done
    test r14d, r14d; jz .Lro_done
    # Find original doc by URI in lsp_docs and reactivate it
    mov rbx, qword ptr [rip + lsp_docs]
    mov r12, rbx; add r12, qword ptr [rip + lsp_used]
1:  cmp rbx, r12; jae .Lro_done
    mov rcx, qword ptr [rbx + LD_URI]
    cmp rcx, qword ptr [rip + lsp_doc_uri_len]; jne 2f
    lea rdi, [rip + lsp_doc_uri]
    mov rsi, qword ptr [rbx + LD_TEXT]
    lea rsi, [rbx + rsi + LD_FIXED]
    repe cmpsb
    jne 2f
    mov rax, rbx
    call lsp_activate
    jmp .Lro_done
2:  mov rax, qword ptr [rbx + LD_URI]
    add rax, qword ptr [rbx + LD_TEXT]
    lea rbx, [rbx + rax + LD_FIXED]
    jmp 1b
.Lro_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# lsp_sc_find(edi=create) -> rax=slot_ptr or 0 (#137 per-document symbol cache)
lsp_sc_find:
    push rbx; push r12; push r13
    mov r12d, edi                           # create flag
    mov rbx, qword ptr [rip + lsp_sym_cache]
    xor r13d, r13d                          # first free slot
    xor edx, edx
1:  cmp edx, LSP_SC_SLOTS; jae 3f
    mov rax, qword ptr [rbx + 0]            # uri_len
    test rax, rax; jnz 2f
    test r13, r13; jnz 21f
    mov r13, rbx
    jmp 21f
2:  cmp rax, qword ptr [rip + lsp_doc_uri_len]; jne 21f
    mov rcx, rax
    lea rdi, [rip + lsp_doc_uri]
    lea rsi, [rbx + 16]
    repe cmpsb
    je .Lscf_hit
21: add rbx, LSP_SC_SLOT_SZ
    inc edx; jmp 1b
3:  test r12d, r12d; jz .Lscf_none
    mov rbx, r13
    test rbx, rbx; jnz 4f
    mov rbx, qword ptr [rip + lsp_sym_cache] # evict slot 0
4:  mov rcx, qword ptr [rip + lsp_doc_uri_len]
    mov qword ptr [rbx + 0], rcx
    mov qword ptr [rbx + 8], 0
    lea rdi, [rbx + 16]
    lea rsi, [rip + lsp_doc_uri]
    rep movsb
.Lscf_hit:
    mov rax, rbx
    jmp .Lscf_ret
.Lscf_none:
    xor eax, eax
.Lscf_ret:
    pop r13; pop r12; pop rbx
    ret

lsp_sc_clear:
    xor edi, edi
    call lsp_sc_find
    test rax, rax; jz 1f
    mov qword ptr [rax + 0], 0
    mov qword ptr [rax + 8], 0
1:  ret

# lsp_sc_save(): snapshot module-0 functions (and generic templates) into cache slot (#137, #583)
lsp_sc_save:
    push rbx; push r12; push r13; push r14; push r15
    mov edi, 1
    call lsp_sc_find
    test rax, rax; jz .Lscs_done
    mov r15, rax                            # slot_ptr
    mov qword ptr [r15 + 8], 0
    xor ebx, ebx
.Lscs_loop:
    cmp rbx, qword ptr [rip + g_fn_count]; jae .Lscs_gfn
    mov rdx, qword ptr [r15 + 8]
    cmp rdx, LSP_SC_MAX_FNS; jae .Lscs_done
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp word ptr [rax + FN_OFF_MOD], 0; jne .Lscs_next
    mov rdi, rax
    call lsp_is_compiler_fn
    test eax, eax; jnz .Lscs_next
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov r12d, dword ptr [rax + FN_OFF_DEF_TOK]
    push rax
    xor r13d, r13d; xor r14d, r14d; mov ecx, 1
    cmp r12, qword ptr [rip + g_tok_count]; jae 2f
    mov rax, r12; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov r12d, dword ptr [rax + TOK_OFF_LINE]; dec r12d; test r12d, r12d; jns 11f; xor r12d, r12d
11: mov r13d, dword ptr [rax + TOK_OFF_COL];  dec r13d; test r13d, r13d; jns 12f; xor r13d, r13d
12: mov r14d, dword ptr [rax + TOK_OFF_LEN]
    xor edi, edi
    call lsp_tok_range                      # r13d=start_utf16, r14d=end_utf16
    jmp 3f
2:  xor r12d, r12d; xor r13d, r13d; mov r14d, 1
3:  pop rax
    mov rdx, qword ptr [r15 + 8]
    imul rdi, rdx, LSP_SC_ENT_SZ
    lea rdi, [r15 + rdi + LSP_SC_ENT_OFF]
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    cmp ecx, 63; jbe 4f; mov ecx, 63
4:  mov dword ptr [rdi + 0], ecx
    mov dword ptr [rdi + 4], r12d
    mov dword ptr [rdi + 8], r13d
    mov dword ptr [rdi + 12], r14d
    mov rsi, qword ptr [rax + FN_OFF_NAME_PTR]
    add rdi, 16
    rep movsb
    inc qword ptr [r15 + 8]
.Lscs_next:
    inc rbx; jmp .Lscs_loop
.Lscs_gfn:
    # Also cache module-0 generic function templates (#583)
    mov rbx, qword ptr [rip + g_root_node]
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lscs_done
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rbx + NODE_OFF_A]
.Lscs_gfn_loop:
    cmp rbx, -1; je .Lscs_done
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lscs_done
    mov rdx, qword ptr [r15 + 8]
    cmp rdx, LSP_SC_MAX_FNS; jae .Lscs_done
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r12, dword ptr [rax + NODE_OFF_NEXT]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FN; jne .Lscs_gfn_next
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_GENERIC; jz .Lscs_gfn_next
    mov ecx, dword ptr [rax + NODE_OFF_TOK]
    lea r8, [rip + g_mod_tab]
    cmp ecx, dword ptr [r8 + MOD_OFF_TOK0]; jb .Lscs_gfn_next
    cmp ecx, dword ptr [r8 + MOD_OFF_TOK1]; jae .Lscs_gfn_next
    mov rax, rcx; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    push r12; push rax
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call lsp_has_dollar
    pop rax; pop r12
    test eax, eax; jnz .Lscs_gfn_next
    push r12; push rax
    mov r12d, dword ptr [rax + TOK_OFF_LINE]; dec r12d; test r12d, r12d; jns 51f; xor r12d, r12d
51: mov r13d, dword ptr [rax + TOK_OFF_COL];  dec r13d; test r13d, r13d; jns 52f; xor r13d, r13d
52: mov r14d, dword ptr [rax + TOK_OFF_LEN]
    xor edi, edi
    call lsp_tok_range
    pop rax
    mov rdx, qword ptr [r15 + 8]
    imul rdi, rdx, LSP_SC_ENT_SZ
    lea rdi, [r15 + rdi + LSP_SC_ENT_OFF]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    cmp ecx, 63; jbe 53f; mov ecx, 63
53: mov dword ptr [rdi + 0], ecx
    mov dword ptr [rdi + 4], r12d
    mov dword ptr [rdi + 8], r13d
    mov dword ptr [rdi + 12], r14d
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    add rdi, 16
    rep movsb
    inc qword ptr [r15 + 8]
    pop r12
.Lscs_gfn_next:
    mov rbx, r12
    jmp .Lscs_gfn_loop
.Lscs_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# lsp_sc_emit_doc_syms(): emit cached functions (or NODE_FN fallback) when syntax error cleared g_fns (#137)
lsp_sc_emit_doc_syms:
    push rbx; push r12; push r13; push r14
    xor edi, edi
    call lsp_sc_find
    test rax, rax; jz .Lscds_nodes
    mov r12, rax
    mov r13, qword ptr [r12 + 8]
    test r13, r13; jz .Lscds_nodes
    xor ebx, ebx
.Lscds_loop:
    cmp rbx, r13; jae .Lscds_done
    imul r14, rbx, LSP_SC_ENT_SZ
    lea r14, [r12 + r14 + LSP_SC_ENT_OFF]
    test r15d, r15d; jz 1f
    mov edi, ','; call lsp_out_ch
1:  lea rdi, [rip + .Lr_sym_pre]; call lsp_out_cstr
    lea rdi, [r14 + 16]; mov esi, dword ptr [r14 + 0]; call lsp_out_json_str
    lea rdi, [rip + .Lr_sym_knd]; call lsp_out_cstr
    mov edi, 12; call lsp_out_u64
    lea rdi, [rip + .Lr_sym_rng]; call lsp_out_cstr
    mov edi, dword ptr [r14 + 4]; call lsp_out_u64; lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov edi, dword ptr [r14 + 8]; call lsp_out_u64; lea rdi, [rip + .Lr_end_k]; call lsp_out_cstr
    mov edi, dword ptr [r14 + 4]; call lsp_out_u64; lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov edi, dword ptr [r14 + 12]; call lsp_out_u64
    lea rdi, [rip + .Lr_sym_srng]; call lsp_out_cstr
    mov edi, dword ptr [r14 + 4]; call lsp_out_u64; lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov edi, dword ptr [r14 + 8]; call lsp_out_u64; lea rdi, [rip + .Lr_end_k]; call lsp_out_cstr
    mov edi, dword ptr [r14 + 4]; call lsp_out_u64; lea rdi, [rip + .Lr_col_k]; call lsp_out_cstr
    mov edi, dword ptr [r14 + 12]; call lsp_out_u64
    lea rdi, [rip + .Lr_sym_post]; call lsp_out_cstr
    inc r15d
    inc rbx; jmp .Lscds_loop
.Lscds_nodes:
    # Fallback: scan parsed module-0 NODE_FN nodes in g_nodes (skip synthetic/mangled, #583)
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_node_count]; jae .Lscds_done
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FN; jne 2f
    mov ecx, dword ptr [rax + NODE_OFF_TOK]
    lea r8, [rip + g_mod_tab]
    cmp ecx, dword ptr [r8 + MOD_OFF_TOK0]; jb 2f
    cmp ecx, dword ptr [r8 + MOD_OFF_TOK1]; jae 2f
    mov rdx, rcx; shl rdx, TOK_SHIFT; add rdx, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rdx + TOK_OFF_PTR]
    mov esi, dword ptr [rdx + TOK_OFF_LEN]
    push rcx; push rdi; push rsi
    call lsp_has_dollar
    pop rsi; pop rdi; pop rcx
    test eax, eax; jnz 2f
    mov edx, 12
    call lsp_emit_doc_sym
    inc r15d
2:  inc rbx; jmp 1b
.Lscds_done:
    pop r14; pop r13; pop r12; pop rbx
    ret

# lsp_sc_emit_comp_fns(): emit cached module-0 functions for completion on syntax error (#137)
lsp_sc_emit_comp_fns:
    push rbx; push r12; push r13; push r14
    xor edi, edi
    call lsp_sc_find
    test rax, rax; jz .Lsccf_nodes
    mov r12, rax
    mov r13, qword ptr [r12 + 8]
    test r13, r13; jz .Lsccf_nodes
    xor ebx, ebx
1:  cmp rbx, r13; jae .Lsccf_done
    imul r14, rbx, LSP_SC_ENT_SZ
    lea r14, [r12 + r14 + LSP_SC_ENT_OFF]
    lea rdi, [r14 + 16]
    mov esi, dword ptr [r14 + 0]
    mov edx, 3
    lea rcx, [rip + .Ld_fn]
    call lsp_emit_comp_item
    inc r15d
    inc rbx; jmp 1b
.Lsccf_nodes:
    xor ebx, ebx
2:  cmp rbx, qword ptr [rip + g_node_count]; jae .Lsccf_done
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FN; jne 3f
    mov ecx, dword ptr [rax + NODE_OFF_TOK]
    lea r8, [rip + g_mod_tab]
    cmp ecx, dword ptr [r8 + MOD_OFF_TOK0]; jb 3f
    cmp ecx, dword ptr [r8 + MOD_OFF_TOK1]; jae 3f
    mov rdx, rcx; shl rdx, TOK_SHIFT; add rdx, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rdx + TOK_OFF_PTR]
    mov esi, dword ptr [rdx + TOK_OFF_LEN]
    push rdi; push rsi
    call lsp_has_dollar
    pop rsi; pop rdi
    test eax, eax; jnz 3f
    mov edx, 3
    lea rcx, [rip + .Ld_fn]
    call lsp_emit_comp_item
    inc r15d
3:  inc rbx; jmp 2b
.Lsccf_done:
    pop r14; pop r13; pop r12; pop rbx
    ret

# lsp_cmp_emit_locals(): emit visible local variables, parameters, and loop vars at cursor (#106)
lsp_cmp_emit_locals:
    push rbx; push r12; push r13; push r14
    cmp qword ptr [rip + g_mod_count], 0; je .Lcel_done
    mov qword ptr [rip + lsp_seen_cnt], 0
    mov rax, qword ptr [rip + lsp_cmp_line]
    test eax, eax; js .Lcel_done
    lea edi, [eax + 1]                      # line1
    mov rax, qword ptr [rip + lsp_cmp_col]
    lea esi, [eax + 1]                      # col1
    # Find last token in module 0 at or before (line1, col1)
    lea r8, [rip + g_mod_tab]
    mov ecx, dword ptr [r8 + MOD_OFF_TOK0]
    mov r9d, dword ptr [r8 + MOD_OFF_TOK1]
    mov r10, qword ptr [rip + g_toks]
    mov ebx, -1
1:  cmp ecx, r9d; jae 2f
    mov rax, rcx; shl rax, TOK_SHIFT; add rax, r10
    mov edx, dword ptr [rax + TOK_OFF_LINE]
    cmp edx, edi; ja 2f
    jb 11f
    cmp dword ptr [rax + TOK_OFF_COL], esi; ja 2f
11: mov ebx, ecx
    inc ecx; jmp 1b
2:  cmp ebx, -1; je .Lcel_done
    # Walk backwards from token ebx to start of enclosing function, skipping closed blocks & loop headers
    mov r12, rbx; shl r12, TOK_SHIFT; add r12, qword ptr [rip + g_toks]
    xor r13d, r13d                          # closed brace depth
.Lcel_prev:
    cmp r12, qword ptr [rip + g_toks]; jbe .Lcel_done
    sub r12, TOK_SIZE
    mov eax, dword ptr [r12 + TOK_OFF_KIND]
    cmp eax, TOK_FN; je .Lcel_done
    cmp eax, TOK_RBRACE; jne 3f
    inc r13d; jmp .Lcel_prev
3:  test r13d, r13d; jz 35f
    cmp eax, TOK_LBRACE; jne .Lcel_prev
    dec r13d
    jnz .Lcel_prev
    # Skip closed `for (...)` header before `{`
    cmp r12, qword ptr [rip + g_toks]; jbe .Lcel_prev
    cmp dword ptr [r12 - TOK_SIZE + TOK_OFF_KIND], TOK_RPAREN; jne .Lcel_prev
    mov rcx, r12; sub rcx, TOK_SIZE; mov edx, 1
31: cmp rcx, qword ptr [rip + g_toks]; jbe .Lcel_prev
    sub rcx, TOK_SIZE
    mov eax, dword ptr [rcx + TOK_OFF_KIND]
    cmp eax, TOK_RPAREN; jne 32f
    inc edx; jmp 31b
32: cmp eax, TOK_LPAREN; jne 31b
    dec edx; jnz 31b
    cmp rcx, qword ptr [rip + g_toks]; jbe .Lcel_prev
    cmp dword ptr [rcx - TOK_SIZE + TOK_OFF_KIND], TOK_FOR; jne .Lcel_prev
    lea r12, [rcx - TOK_SIZE]
    jmp .Lcel_prev
35: # At r13d == 0: skip closed (...) groups (calls/finished closures) not followed by '{', ':', or '=>'
    cmp eax, TOK_RPAREN; jne 4f
    mov edx, dword ptr [r12 + TOK_SIZE + TOK_OFF_KIND]
    cmp edx, TOK_LBRACE; je .Lcel_prev
    cmp edx, TOK_COLON; je .Lcel_prev
    cmp edx, TOK_FAT_ARROW; je .Lcel_prev
    mov edx, 1
36: cmp r12, qword ptr [rip + g_toks]; jbe .Lcel_done
    sub r12, TOK_SIZE
    mov eax, dword ptr [r12 + TOK_OFF_KIND]
    cmp eax, TOK_RPAREN; jne 37f
    inc edx; jmp 36b
37: cmp eax, TOK_LPAREN; jne 36b
    dec edx; jnz 36b
    jmp .Lcel_prev
4:  cmp eax, TOK_IDENT; jne .Lcel_prev
    # Pre-check if token can be a declaration (colon, comma, rparen, or after let/const)
    mov eax, dword ptr [r12 + TOK_SIZE + TOK_OFF_KIND]
    cmp eax, TOK_COLON; je 5f
    cmp eax, TOK_COMMA; je 5f
    cmp eax, TOK_RPAREN; je 5f
    cmp r12, qword ptr [rip + g_toks]; je .Lcel_done
    mov eax, dword ptr [r12 - TOK_SIZE + TOK_OFF_KIND]
    cmp eax, TOK_LET; je 5f
    cmp eax, TOK_CONST; jne .Lcel_prev
5:  # Verify token owns a NODE_LET / NODE_PARAM / NODE_FOR_RANGE / NODE_FOR_EACH
    mov r14, r12; sub r14, qword ptr [rip + g_toks]; shr r14, TOK_SHIFT
    mov rdx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rip + g_node_count]
51: test rcx, rcx; jz .Lcel_prev
    cmp dword ptr [rdx + NODE_OFF_TOK], r14d; jne 52f
    mov eax, dword ptr [rdx + NODE_OFF_KIND]
    cmp eax, NODE_LET; je 6f
    cmp eax, NODE_PARAM; je 6f
    cmp eax, NODE_FOR_RANGE; je 6f
    cmp eax, NODE_FOR_EACH; je 6f
52: add rdx, NODE_SIZE; dec rcx; jmp 51b
6:  # Deduplicate by name against lsp_seen_toks
    xor ebx, ebx
61: cmp rbx, qword ptr [rip + lsp_seen_cnt]; jae 62f
    lea rcx, [rip + lsp_seen_toks]
    mov rax, qword ptr [rcx + rbx * 8]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    call slice_eq
    test eax, eax; jnz .Lcel_prev
    inc rbx; jmp 61b
62: mov rbx, qword ptr [rip + lsp_seen_cnt]
    cmp rbx, 256; jae 63f
    lea rcx, [rip + lsp_seen_toks]
    mov qword ptr [rcx + rbx * 8], r14
    inc qword ptr [rip + lsp_seen_cnt]
63: mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    mov edx, 6                              # CompletionItemKind.Variable
    lea rcx, [rip + .Ld_var]
    call lsp_emit_comp_item
    inc r15d
    jmp .Lcel_prev
.Lcel_done:
    pop r14; pop r13; pop r12; pop rbx
    ret

lsp_send_null_result:
    lea rdi, [rip + .Lr_null_res]
    call lsp_begin_reply
    jmp lsp_send_buf

# ==============================================================================
# Read-only Strings & Completion/Doc Tables
# ==============================================================================
SEC_RODATA
.Ls_cl_lower:   .ascii "content-length:"
.Ls_cl_hdr:     .ascii "Content-Length: "
.Ls_file_pfx:   .ascii "file://"
.Ls_hex_digits: .ascii "0123456789ABCDEF"
.Ls_u00:        .ascii "\\u00"
.Ls_default_path:.asciz "<lsp>.lm"
.Ls_unsaved_path:.byte 47, 1
                 .asciz "luma_unsaved/untitled.lm"
.Ls_unsaved_imp_title:.asciz "cannot resolve relative import in an unsaved document"
.Ls_unsaved_imp_cause:.asciz "the document must be saved first"
.Ls_e0000:      .asciz "E0000"
.Ls_colon_sp:   .asciz ": "
.Ls_comma_sp:   .asciz ", "
.Ls_ind4:       .asciz "    "
.Ls_semi_nl:    .asciz ";\n"

.Ls_k_id:       .asciz "id"
.Ls_k_method:   .asciz "method"
.Ls_k_params:   .asciz "params"
.Ls_k_textDoc:  .asciz "textDocument"
.Ls_k_uri:      .asciz "uri"
.Ls_k_text:     .asciz "text"
.Ls_k_range:    .asciz "range"
.Ls_k_changes:  .asciz "contentChanges"
.Ls_k_pos:      .asciz "position"
.Ls_k_line:     .asciz "line"
.Ls_k_char:     .asciz "character"

.Lm_initialize: .asciz "initialize"
.Lm_initialized:.asciz "initialized"
.Lm_shutdown:   .asciz "shutdown"
.Lm_exit:       .asciz "exit"
.Lm_didOpen:    .asciz "textDocument/didOpen"
.Lm_didChange:  .asciz "textDocument/didChange"
.Lm_didSave:    .asciz "textDocument/didSave"
.Lm_didClose:   .asciz "textDocument/didClose"
.Lm_hover:      .asciz "textDocument/hover"
.Lm_definition: .asciz "textDocument/definition"
.Lm_references: .asciz "textDocument/references"
.Ls_k_context:  .asciz "context"
.Ls_k_include:  .asciz "includeDeclaration"
.Lm_formatting: .asciz "textDocument/formatting"
.Lm_docSymbol:  .asciz "textDocument/documentSymbol"
.Lm_completion: .asciz "textDocument/completion"

.Lr_hdr_id:     .asciz "{\"jsonrpc\":\"2.0\",\"id\":"
.Lr_null_res:   .asciz ",\"result\":null}"
.Lr_empty_arr:  .asciz ",\"result\":[]}"
.Lr_arr_pre:    .asciz ",\"result\":["
.Lr_arr_post:   .asciz "]}"
.Lr_err_nofn:   .asciz ",\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}"
.Lr_err_inval:  .asciz ",\"error\":{\"code\":-32600,\"message\":\"Invalid Request\"}}"
.Lr_err_noinit: .asciz ",\"error\":{\"code\":-32002,\"message\":\"Server not initialized\"}}"
.Lr_err_parse:  .asciz "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}"
.Lr_err_inval_null:.asciz "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Invalid Request\"}}"
.Lr_err_ovf:    .asciz ",\"error\":{\"code\":-32603,\"message\":\"LSP response exceeded 1 MiB output buffer limit\"}}"
.Lr_msg_toobig: .asciz "{\"jsonrpc\":\"2.0\",\"method\":\"window/showMessage\",\"params\":{\"type\":2,\"message\":\"Luma LSP: skipped message exceeding 512 KiB limit\"}}"
.Lr_init_pre:   .asciz ",\"result\":{\"capabilities\":{\"positionEncoding\":\"utf-16\",\"textDocumentSync\":1,\"hoverProvider\":true,\"definitionProvider\":true,\"referencesProvider\":true,\"documentFormattingProvider\":true,\"documentSymbolProvider\":true,\"completionProvider\":{\"triggerCharacters\":[\".\"]}},\"serverInfo\":{\"name\":\"luma-lsp\",\"version\":"
.Lr_init_post:  .asciz "}}}"

.Lr_pub_pre:    .asciz "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":"
.Lr_pub_diags:  .asciz ",\"diagnostics\":["
.Lr_pub_post:   .asciz "]}}"
.Lr_diag_pre:   .asciz "{\"range\":{\"start\":{\"line\":"
.Lr_col_k:      .asciz ",\"character\":"
.Lr_end_k:      .asciz "},\"end\":{\"line\":"
.Lr_diag_mid:   .asciz "}},\"severity\":1,\"source\":\"luma\",\"code\":"
.Lr_diag_msg:   .asciz ",\"message\":"

.Lr_fmt_pre:    .asciz ",\"result\":[{\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":"
.Lr_fmt_mid:    .asciz ",\"character\":"
.Lr_fmt_txt:    .asciz "}},\"newText\":"
.Lr_fmt_post:   .asciz "}]}"

.Lr_hov_pre:    .asciz ",\"result\":{\"contents\":{\"kind\":\"markdown\",\"value\":"
.Lr_hov_post:   .asciz "}}}"

.Lr_def_pre:    .asciz ",\"result\":"
.Lr_loc_pre:    .asciz "{\"uri\":"
.Lr_def_rng:    .asciz ",\"range\":{\"start\":{\"line\":"
.Lr_loc_post:   .asciz "}}}"

.Lr_sym_pre:    .asciz "{\"name\":"
.Lr_sym_knd:    .asciz ",\"kind\":"
.Lr_sym_rng:    .asciz ",\"range\":{\"start\":{\"line\":"
.Lr_sym_srng:   .asciz "}},\"selectionRange\":{\"start\":{\"line\":"
.Lr_sym_endrng: .asciz "}}"
.Lr_sym_chld:   .asciz ",\"children\":["
.Lr_sym_post:   .asciz "}}}"

.Lr_cmp_pre:    .asciz "{\"label\":"
.Lr_cmp_det:    .asciz ",\"detail\":"

.Lh_code_open:  .asciz "```luma\n"
.Lh_code_close: .asciz "\n```"
.Lh_async_kw:   .asciz "async "
.Lh_fn_kw:      .asciz "function "
.Lh_rp_col:     .asciz "): "
.Lh_st_kw:      .asciz "struct "
.Lh_en_kw:      .asciz "enum "
.Lh_const_kw:   .asciz "const "
.Lh_let_kw:     .asciz "let "
.Lh_param_kw:   .asciz "(parameter) "
.Lh_field_kw:   .asciz "(field) "
.Lh_lbrace_nl:  .asciz " {\n"
.Lh_lbrace_sp:  .asciz " { "
.Lh_rbrace_close:.asciz "}\n```"
.Lh_sp_rbrace_close:.asciz " }\n```"
.Lh_trunc_st_pre:.asciz "    // ... "
.Lh_trunc_st_post:.asciz " more fields\n"
.Lh_trunc_en_pre:.asciz "... ("
.Lh_trunc_en_post:.asciz " more variants)"

.Lt_vec_l:      .asciz "Vec<"
.Lt_fut_l:      .asciz "Future<"
.Lt_map_l:      .asciz "Map<"
.Lt_set_l:      .asciz "Set<"
.Lt_res_l:      .asciz "Result<"
.Lt_sb:         .asciz "StringBuilder"
.Lt_map:        .asciz "Map<K, V>"
.Lt_set:        .asciz "Set<T>"
.Lt_ro:         .asciz "readonly "
.Lt_br:         .asciz "[]"
.Lt_arrow:      .asciz ") => "
.Lt_unk:        .asciz "unknown"

.Lp_void:       .asciz "void"
.Lp_i64:        .asciz "i64"
.Lp_bool:       .asciz "bool"
.Lp_str:        .asciz "str"
.Lp_ptr:        .asciz "ptr"
.Lp_i8:         .asciz "i8"
.Lp_i16:        .asciz "i16"
.Lp_i32:        .asciz "i32"
.Lp_u8:         .asciz "u8"
.Lp_u16:        .asciz "u16"
.Lp_u32:        .asciz "u32"
.Lp_u64:        .asciz "u64"
.Lp_f32:        .asciz "f32"
.Lp_f64:        .asciz "f64"

.Ld_fn:         .asciz "function"
.Ld_struct:     .asciz "struct"
.Ld_enum:       .asciz "enum"
.Ld_evar:       .asciz "enum variant"
.Ld_field:      .asciz "field"
.Ld_var:        .asciz "variable"
.Ld_imp:        .asciz "import"
.Ld_kw:         .asciz "keyword"
.Ld_ty:         .asciz "type"

.Ldm_trimstart: .asciz "trimStart"
.Ldm_trimstart_d:.asciz "trimStart(): str"
.Ldm_trimend:   .asciz "trimEnd"
.Ldm_trimend_d: .asciz "trimEnd(): str"
.Ldm_repall:    .asciz "replaceAll"
.Ldm_repall_d:  .asciz "replaceAll(from: str, to: str): str"
.Ldm_toupper:   .asciz "toUpperCase"
.Ldm_toupper_d: .asciz "toUpperCase(): str"
.Ldm_tolower:   .asciz "toLowerCase"
.Ldm_tolower_d: .asciz "toLowerCase(): str"
.Ldm_repeat:    .asciz "repeat"
.Ldm_repeat_d:  .asciz "repeat(count: i64): str"
.Ldm_padstart:  .asciz "padStart"
.Ldm_padstart_d:.asciz "padStart(len: i64, fill: str): str"
.Ldm_padend:    .asciz "padEnd"
.Ldm_padend_d:  .asciz "padEnd(len: i64, fill: str): str"
.Ldm_charat:    .asciz "charAt"
.Ldm_charat_d:  .asciz "charAt(index: i64): str"
.Ldm_charcode:  .asciz "charCodeAt"
.Ldm_charcode_d:.asciz "charCodeAt(index: i64): i64"
.Ldm_includes:  .asciz "includes"
.Ldm_includes_d:.asciz "includes(item): bool"
.Ldm_lastidx:   .asciz "lastIndexOf"
.Ldm_lastidx_d: .asciz "lastIndexOf(item): i64?"
.Ldm_sort:      .asciz "sort"
.Ldm_sort_d:    .asciz "sort(): void"
.Ldm_reverse:   .asciz "reverse"
.Ldm_reverse_d: .asciz "reverse(): void"
.Ldm_fill:      .asciz "fill"
.Ldm_fill_d:    .asciz "fill(value: T): void"
.Ldm_sum:       .asciz "sum"
.Ldm_sum_d:     .asciz "sum(): T"
.Ldm_join:      .asciz "join"
.Ldm_join_d:    .asciz "join(sep: str): str"
.Ldm_some:      .asciz "some"
.Ldm_some_d:    .asciz "some(pred: (T) => bool): bool"
.Ldm_every:     .asciz "every"
.Ldm_every_d:   .asciz "every(pred: (T) => bool): bool"
.Ldm_torev:     .asciz "toReversed"
.Ldm_torev_d:   .asciz "toReversed(): Vec<T>"
.Ldm_concat:    .asciz "concat"
.Ldm_concat_d:  .asciz "concat(other: Vec<T>): Vec<T>"
.Ldm_flatmap:   .asciz "flatMap"
.Ldm_flatmap_d: .asciz "flatMap(fn: (T) => Vec<U>): Vec<U>"
.Ldm_findidx:   .asciz "findIndex"
.Ldm_findidx_d: .asciz "findIndex(pred: (T) => bool): i64?"
.Ldm_new:       .asciz "new"
.Ldm_new_d:     .asciz "new()"
.Ldm_zeroed:    .asciz "zeroed"
.Ldm_zeroed_d:  .asciz "zeroed(len: i64): Vec<T>"
.Ldm_parse:     .asciz "parse"
.Ldm_parse_d:   .asciz "parse(s: str): T?"
.Ldm_min:       .asciz "MIN"
.Ldm_min_d:     .asciz "minimum value"
.Ldm_max:       .asciz "MAX"
.Ldm_max_d:     .asciz "maximum value"

.Lkw_match:     .asciz "match"
.Lkw_async:     .asciz "async"
.Lkw_await:     .asciz "await"
.Lkw_break:     .asciz "break"
.Lkw_continue:  .asciz "continue"
.Lkw_try:       .asciz "try"
.Lkw_catch:     .asciz "catch"
.Lkw_case:      .asciz "case"
.Lkw_default:   .asciz "default"
.Lkw_readonly:  .asciz "readonly"
.Lkw_extern:    .asciz "extern"
.Lkw_null:      .asciz "null"
.Lkw_true:      .asciz "true"
.Lkw_false:     .asciz "false"
.Lkw_as:        .asciz "as"
.Lkw_impl:      .asciz "impl"
.Lkw_defer:     .asciz "defer"
.Lp_isize:      .asciz "isize"
.Lp_usize:      .asciz "usize"

.Ldm_push:      .asciz "push"
.Ldm_push_d:    .asciz "push(value: T): void"
.Ldm_pop:       .asciz "pop"
.Ldm_pop_d:     .asciz "pop(): T?"
.Ldm_len:       .asciz "len"
.Ldm_len_d:     .asciz "len(): i64"
.Ldm_cap:       .asciz "cap"
.Ldm_cap_d:     .asciz "cap(): i64"
.Ldm_isempty:   .asciz "isEmpty"
.Ldm_isempty_d: .asciz "isEmpty(): bool"
.Ldm_clear:     .asciz "clear"
.Ldm_clear_d:   .asciz "clear(): void"
.Ldm_map:       .asciz "map"
.Ldm_map_d:     .asciz "map(fn: (T) => U): Vec<U>"
.Ldm_opt_map_d: .asciz "map(fn: (T) => U): U?"
.Ldm_filter:    .asciz "filter"
.Ldm_filter_d:  .asciz "filter(pred: (T) => bool): Vec<T>"
.Ldm_reduce:    .asciz "reduce"
.Ldm_reduce_d:  .asciz "reduce(init: U, fn: (U, T) => U): U"
.Ldm_fold:      .asciz "fold"
.Ldm_fold_d:    .asciz "fold(init: U, fn: (U, T) => U): U"
.Ldm_foreach:   .asciz "forEach"
.Ldm_foreach_d: .asciz "forEach(fn: (T) => void): void"
.Ldm_any:       .asciz "any"
.Ldm_any_d:     .asciz "any(pred: (T) => bool): bool"
.Ldm_all:       .asciz "all"
.Ldm_all_d:     .asciz "all(pred: (T) => bool): bool"
.Ldm_find:      .asciz "find"
.Ldm_find_d:    .asciz "find(pred: (T) => bool): T?"
.Ldm_unwrapor:  .asciz "unwrapOr"
.Ldm_unwrapor_d:.asciz "unwrapOr(fallback: T): T"
.Ldm_trim:      .asciz "trim"
.Ldm_trim_d:    .asciz "trim(): str"
.Ldm_split:     .asciz "split"
.Ldm_split_d:   .asciz "split(delim: str): Vec<str>"
.Ldm_replace:   .asciz "replace"
.Ldm_replace_d: .asciz "replace(from: str, to: str): str"
.Ldm_upper:     .asciz "toUpper"
.Ldm_upper_d:   .asciz "toUpper(): str"
.Ldm_lower:     .asciz "toLower"
.Ldm_lower_d:   .asciz "toLower(): str"
.Ldm_contains:  .asciz "contains"
.Ldm_contains_d:.asciz "contains(sub: str): bool"
.Ldm_starts:    .asciz "startsWith"
.Ldm_starts_d:  .asciz "startsWith(pfx: str): bool"
.Ldm_ends:      .asciz "endsWith"
.Ldm_ends_d:    .asciz "endsWith(sfx: str): bool"
.Ldm_slice:     .asciz "slice"
.Ldm_slice_d:   .asciz "slice(start: i64, end: i64): str"
.Ldm_indexof:   .asciz "indexOf"
.Ldm_indexof_d: .asciz "indexOf(sub: str): i64?"
.Ldm_tostr:     .asciz "toString"
.Ldm_tostr_d:   .asciz "toString(): str"
.Ldm_append:    .asciz "append"
.Ldm_append_d:  .asciz "append(value: str): void"
.Ldm_byte:      .asciz "appendByte"
.Ldm_byte_d:    .asciz "appendByte(value: u8): void"
.Ldm_int:       .asciz "appendInt"
.Ldm_int_d:     .asciz "appendInt(value: i64): void"
.Ldm_set:       .asciz "set"
.Ldm_set_d:     .asciz "set(key: K, value: V): void"
.Ldm_get:       .asciz "get"
.Ldm_get_d:     .asciz "get(key: K): V?"
.Ldm_add:       .asciz "add"
.Ldm_add_d:     .asciz "add(value: T): bool"
.Ldm_has:       .asciz "has"
.Ldm_has_d:     .asciz "has(key: K): bool"
.Ldm_remove:    .asciz "remove"
.Ldm_remove_d:  .asciz "remove(key: K): bool"

.Lkw_fn:        .asciz "function"
.Lkw_const:     .asciz "const"
.Lkw_let:       .asciz "let"
.Lkw_struct:    .asciz "struct"
.Lkw_enum:      .asciz "enum"
.Lkw_return:    .asciz "return"
.Lkw_if:        .asciz "if"
.Lkw_else:      .asciz "else"
.Lkw_while:     .asciz "while"
.Lkw_for:       .asciz "for"
.Lkw_switch:    .asciz "switch"
.Lkw_import:    .asciz "import"
.Lkw_export:    .asciz "export"
.Lkw_unsafe:    .asciz "unsafe"
.Lkw_println:   .asciz "println"
.Lkw_print:     .asciz "print"
.Lkw_vec:       .asciz "Vec"
.Lkw_map:       .asciz "Map"
.Lkw_set:       .asciz "Set"
.Lkw_sb:        .asciz "StringBuilder"
.Lkw_result:    .asciz "Result"

.Ldoc_println:  .asciz "```luma\nprintln(value: any): void\n```\nPrint a formatted value followed by a newline to stdout."
.Ldoc_print:    .asciz "```luma\nprint(value: any): void\n```\nPrint a formatted value to stdout without a trailing newline."
.Ldoc_vec:      .asciz "```luma\nVec<T>.new(): Vec<T>\n```\nGrowable, bounds-checked, deterministically auto-freed heap vector (supports scalars, str, structs, enums, and closures)."
.Ldoc_map:      .asciz "```luma\nMap<K, V>.new(): Map<K, V>\n```\nOpen-addressed hash map with deterministic scope-exit cleanup."
.Ldoc_set:      .asciz "```luma\nSet<T>.new(): Set<T>\n```\nHash set with deterministic scope-exit cleanup."
.Ldoc_sb:       .asciz "```luma\nStringBuilder.new(): StringBuilder\n```\nMutable string builder with `.append()`, `.toString()`, and automatic cleanup."

SEC_RELRO
.p2align 3
.Lprim_names:
    .quad .Lp_void, .Lp_i64, .Lp_bool, .Lp_str, .Lp_ptr
    .quad .Lp_i8, .Lp_i16, .Lp_i32, .Lp_u8, .Lp_u16, .Lp_u32, .Lp_u64, .Lp_f32, .Lp_f64

.Ldm_vec_tab:
    .quad .Ldm_vec_ro
    .quad .Ldm_push, .Ldm_push_d
    .quad .Ldm_pop, .Ldm_pop_d
    .quad .Ldm_clear, .Ldm_clear_d
    .quad .Ldm_sort, .Ldm_sort_d
    .quad .Ldm_reverse, .Ldm_reverse_d
    .quad .Ldm_fill, .Ldm_fill_d
.Ldm_vec_ro:
    .quad .Ldm_cap, .Ldm_cap_d
    .quad .Ldm_isempty, .Ldm_isempty_d
    .quad .Ldm_sum, .Ldm_sum_d
    .quad .Ldm_includes, .Ldm_includes_d
    .quad .Ldm_indexof, .Ldm_indexof_d
    .quad .Ldm_lastidx, .Ldm_lastidx_d
    .quad .Ldm_join, .Ldm_join_d
    .quad .Ldm_some, .Ldm_some_d
    .quad .Ldm_every, .Ldm_every_d
    .quad .Ldm_torev, .Ldm_torev_d
    .quad .Ldm_concat, .Ldm_concat_d
    .quad .Ldm_slice, .Ldm_slice_d
    .quad .Ldm_flatmap, .Ldm_flatmap_d
    .quad .Ldm_findidx, .Ldm_findidx_d
.Ldm_collection_tab:
    .quad .Ldm_len, .Ldm_len_d
    .quad .Ldm_map, .Ldm_map_d
    .quad .Ldm_filter, .Ldm_filter_d
    .quad .Ldm_reduce, .Ldm_reduce_d
    .quad .Ldm_fold, .Ldm_fold_d
    .quad .Ldm_foreach, .Ldm_foreach_d
    .quad .Ldm_any, .Ldm_any_d
    .quad .Ldm_all, .Ldm_all_d
    .quad .Ldm_find, .Ldm_find_d
    .quad 0, 0
.Ldm_opt_tab:
    .quad .Ldm_map, .Ldm_opt_map_d
    .quad .Ldm_unwrapor, .Ldm_unwrapor_d
    .quad 0, 0
.Ldm_map_tab:
    .quad .Ldm_map_ro
    .quad .Ldm_set, .Ldm_set_d
    .quad .Ldm_remove, .Ldm_remove_d
    .quad .Ldm_clear, .Ldm_clear_d
.Ldm_map_ro:
    .quad .Ldm_get, .Ldm_get_d
    .quad .Ldm_has, .Ldm_has_d
    .quad .Ldm_len, .Ldm_len_d
    .quad .Ldm_isempty, .Ldm_isempty_d
    .quad 0, 0
.Ldm_set_tab:
    .quad .Ldm_set_ro
    .quad .Ldm_add, .Ldm_add_d
    .quad .Ldm_remove, .Ldm_remove_d
    .quad .Ldm_clear, .Ldm_clear_d
.Ldm_set_ro:
    .quad .Ldm_has, .Ldm_has_d
    .quad .Ldm_len, .Ldm_len_d
    .quad .Ldm_isempty, .Ldm_isempty_d
    .quad 0, 0
.Ldm_sb_tab:
    .quad .Ldm_sb_ro
    .quad .Ldm_append, .Ldm_append_d
    .quad .Ldm_byte, .Ldm_byte_d
    .quad .Ldm_int, .Ldm_int_d
    .quad .Ldm_clear, .Ldm_clear_d
.Ldm_sb_ro:
    .quad .Ldm_len, .Ldm_len_d
    .quad .Ldm_isempty, .Ldm_isempty_d
    .quad .Ldm_tostr, .Ldm_tostr_d
    .quad 0, 0
.Ldm_str_tab:
    .quad .Ldm_len, .Ldm_len_d
    .quad .Ldm_slice, .Ldm_slice_d
    .quad .Ldm_indexof, .Ldm_indexof_d
    .quad .Ldm_lastidx, .Ldm_lastidx_d
    .quad .Ldm_trim, .Ldm_trim_d
    .quad .Ldm_trimstart, .Ldm_trimstart_d
    .quad .Ldm_trimend, .Ldm_trimend_d
    .quad .Ldm_split, .Ldm_split_d
    .quad .Ldm_replace, .Ldm_replace_d
    .quad .Ldm_repall, .Ldm_repall_d
    .quad .Ldm_upper, .Ldm_upper_d
    .quad .Ldm_lower, .Ldm_lower_d
    .quad .Ldm_toupper, .Ldm_toupper_d
    .quad .Ldm_tolower, .Ldm_tolower_d
    .quad .Ldm_repeat, .Ldm_repeat_d
    .quad .Ldm_padstart, .Ldm_padstart_d
    .quad .Ldm_padend, .Ldm_padend_d
    .quad .Ldm_charat, .Ldm_charat_d
    .quad .Ldm_charcode, .Ldm_charcode_d
    .quad .Ldm_contains, .Ldm_contains_d
    .quad .Ldm_includes, .Ldm_includes_d
    .quad .Ldm_starts, .Ldm_starts_d
    .quad .Ldm_ends, .Ldm_ends_d
.Ldm_scalar_tab:
    .quad .Ldm_tostr, .Ldm_tostr_d
    .quad 0, 0

.Lstatic_vec_tab:
    .quad .Ldm_new, .Ldm_new_d
    .quad .Ldm_zeroed, .Ldm_zeroed_d
    .quad 0, 0
.Lstatic_new_tab:
    .quad .Ldm_new, .Ldm_new_d
    .quad 0, 0
.Lstatic_int_tab:
    .quad .Ldm_parse, .Ldm_parse_d
    .quad .Ldm_min, .Ldm_min_d
    .quad .Ldm_max, .Ldm_max_d
    .quad 0, 0
.Lstatic_flt_tab:
    .quad .Ldm_parse, .Ldm_parse_d
    .quad 0, 0
.Lstatic_int_names:
    .quad .Lp_i8, .Lp_i16, .Lp_i32, .Lp_i64, .Lp_u8, .Lp_u16, .Lp_u32, .Lp_u64, .Lp_isize, .Lp_usize, 0

.Lkw_comp_tab:
    .quad .Lkw_fn, .Ld_kw
    .quad .Lkw_const, .Ld_kw
    .quad .Lkw_let, .Ld_kw
    .quad .Lkw_struct, .Ld_kw
    .quad .Lkw_enum, .Ld_kw
    .quad .Lkw_return, .Ld_kw
    .quad .Lkw_if, .Ld_kw
    .quad .Lkw_else, .Ld_kw
    .quad .Lkw_while, .Ld_kw
    .quad .Lkw_for, .Ld_kw
    .quad .Lkw_switch, .Ld_kw
    .quad .Lkw_match, .Ld_kw
    .quad .Lkw_async, .Ld_kw
    .quad .Lkw_await, .Ld_kw
    .quad .Lkw_break, .Ld_kw
    .quad .Lkw_continue, .Ld_kw
    .quad .Lkw_try, .Ld_kw
    .quad .Lkw_catch, .Ld_kw
    .quad .Lkw_case, .Ld_kw
    .quad .Lkw_default, .Ld_kw
    .quad .Lkw_readonly, .Ld_kw
    .quad .Lkw_extern, .Ld_kw
    .quad .Lkw_null, .Ld_kw
    .quad .Lkw_true, .Ld_kw
    .quad .Lkw_false, .Ld_kw
    .quad .Lkw_as, .Ld_kw
    .quad .Lkw_impl, .Ld_kw
    .quad .Lkw_defer, .Ld_kw
    .quad .Lkw_import, .Ld_kw
    .quad .Lkw_export, .Ld_kw
    .quad .Lkw_unsafe, .Ld_kw
    .quad .Lkw_println, .Ld_fn
    .quad .Lkw_print, .Ld_fn
    .quad .Lkw_vec, .Ld_ty
    .quad .Lkw_map, .Ld_ty
    .quad .Lkw_set, .Ld_ty
    .quad .Lkw_sb, .Ld_ty
    .quad .Lkw_result, .Ld_ty
    .quad .Lp_i8, .Ld_ty
    .quad .Lp_i16, .Ld_ty
    .quad .Lp_i32, .Ld_ty
    .quad .Lp_i64, .Ld_ty
    .quad .Lp_u8, .Ld_ty
    .quad .Lp_u16, .Ld_ty
    .quad .Lp_u32, .Ld_ty
    .quad .Lp_u64, .Ld_ty
    .quad .Lp_isize, .Ld_ty
    .quad .Lp_usize, .Ld_ty
    .quad .Lp_f32, .Ld_ty
    .quad .Lp_f64, .Ld_ty
    .quad .Lp_bool, .Ld_ty
    .quad .Lp_str, .Ld_ty
    .quad .Lp_ptr, .Ld_ty
    .quad .Lp_void, .Ld_ty
    .quad 0, 0

.Lbuiltin_docs_tab:
    .quad .Lkw_println, .Ldoc_println
    .quad .Lkw_print, .Ldoc_print
    .quad .Lkw_vec, .Ldoc_vec
    .quad .Lkw_map, .Ldoc_map
    .quad .Lkw_set, .Ldoc_set
    .quad .Lkw_sb, .Ldoc_sb
    .quad 0, 0
