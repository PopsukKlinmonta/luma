# compiler/diag/diagnostics.s - Rich Compiler Diagnostic Engine (Pure ASM)
# Reports exact file:line:col, highlighted source snippet, caused by,
# defined at, used by, and actionable help / what you can do.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_BSS
.p2align 3
.global g_lsp_mode
g_lsp_mode:           .quad 0
.global g_lsp_diag_cnt
g_lsp_diag_cnt:       .quad 0
.global g_lsp_diags
g_lsp_diags:          .space 64 * 40    # 64 x { u32 line, col, span, pad; u64 code, title, cause }
.global g_lsp_diag_extra
g_lsp_diag_extra:     .space 64 * 16    # 64 x { u64 help_cstr, u64 def_tok_plus1 } (#581)
.global g_lsp_diag_truncated
g_lsp_diag_truncated: .quad 0           # 1 once diagnostic #65+ triggered truncation notice (#581)
g_lsp_diag_causes:    .space 64 * 512   # formatted cause + defined-at + help per LSP diagnostic (#581)
g_lsp_imp_cnt:        .quad 0
g_lsp_imp_mods:       .space 8 * 4      # imported module ids already reported in this LSP pass
g_lsp_imp_msgs:       .space 8 * 256    # formatted titles for broken unopened imported files

SEC_TEXT

.equ DIAG_LINE_MAX, 240      # bytes of a source line in an error message

# print_src_line(edi=line_num_1based, esi=col_1based, edx=span_len)
print_src_line:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12d, edi           # target line (1-based)
    mov r13d, esi           # col (1-based)
    mov r14d, edx           # span len
    test r14d, r14d
    jnz .Lpsl_span_ok
    mov r14d, 1
.Lpsl_span_ok:

    mov rbx, qword ptr [rip + g_src_text]
    mov r15, qword ptr [rip + g_src_len]
    xor ecx, ecx            # cur byte offset
    mov eax, 1              # cur line

.Lpsl_find:
    cmp eax, r12d
    je .Lpsl_found
    cmp rcx, r15
    jae .Lpsl_done
    cmp byte ptr [rbx + rcx], 10        # '\n'
    jne .Lpsl_fnext
    inc eax
.Lpsl_fnext:
    inc rcx
    jmp .Lpsl_find

.Lpsl_found:
    mov r8, rcx             # line start offset
.Lpsl_end:
    cmp rcx, r15
    jae .Lpsl_emit
    movzx eax, byte ptr [rbx + rcx]
    cmp al, 10                          # '\n'
    je .Lpsl_emit
    cmp al, 13                          # '\r'
    je .Lpsl_emit
    inc rcx
    jmp .Lpsl_end

.Lpsl_emit:
    push r8                 # line start
    push rcx                # line end

    # Compute gutter width = digits(line_num) + 2 so the bars align on lines >= 10
    mov eax, r12d
    mov r9d, 1
.Lpsl_dig:
    cmp eax, 10
    jb .Lpsl_dig_done
    xor edx, edx
    mov ecx, 10
    div ecx
    inc r9d
    jmp .Lpsl_dig
.Lpsl_dig_done:
    add r9d, 2              # spaces before '|' (3 for 1-digit lines, 4 for 2-digit, ...)
    push r9                 # [rsp] = gutter spaces

    # Print "<spaces>|\n "
    mov ebx, r9d
.Lpsl_top_sp:
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_space]
    mov edx, 1
    call sys_write
    dec ebx
    jnz .Lpsl_top_sp
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_gutter_top]
    call write_cstr

    # Print line number
    mov edi, STDERR_FD
    mov esi, r12d
    call write_u64

    # Print " | "
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_pipe_sp]
    call write_cstr

    # Reload g_src_text into rbx (clobbered by gutter space loop)
    mov rbx, qword ptr [rip + g_src_text]

    # Print the source line. Of a very long one, only the part around the column.
    pop r9                  # gutter spaces
    pop r12                 # line end
    pop r15                 # line start
    push r9                 # save gutter spaces on stack
    dec r13d                # byte offset before the mark
    jns 1f
    xor r13d, r13d
1:  mov rax, r12
    sub rax, r15
    push r12                # where the line really ends
    push 0                  # [rsp] = has_left_dots (0 or 1)
    cmp rax, DIAG_LINE_MAX
    jbe 5f
    cmp r13d, DIAG_LINE_MAX / 2
    jbe 3f
    lea eax, [r13d - DIAG_LINE_MAX / 2]
    add rax, r15
2:  cmp rax, r12
    jae 3f
    movzx ecx, byte ptr [rbx + rax]
    and ecx, 0xC0
    cmp ecx, 0x80           # do not start inside a UTF-8 character
    jne 22f
    inc rax
    jmp 2b
22: mov ecx, eax
    sub ecx, r15d
    sub r13d, ecx
    mov r15, rax
    mov qword ptr [rsp], 1  # remember "..." prefix was emitted
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_dots]
    call write_cstr
3:  lea rax, [r15 + DIAG_LINE_MAX]
    cmp rax, r12
    jae 5f
4:  movzx ecx, byte ptr [rbx + rax]
    and ecx, 0xC0
    cmp ecx, 0x80
    jne 44f
    dec rax
    cmp rax, r15
    ja 4b
44: mov r12, rax
5:  mov rdx, r12
    sub rdx, r15
    mov edi, STDERR_FD
    lea rsi, [rbx + r15]
    call sys_write
    pop rax                 # has_left_dots
    pop rcx                 # real line end
    push rax                # preserve has_left_dots
    cmp rcx, r12
    je 6f
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_dots]
    call write_cstr
6:

    # Print "\n<spaces>| "
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_nl]
    mov edx, 1
    call sys_write
    pop rax                 # has_left_dots
    pop r9                  # gutter spaces
    push rax                # keep has_left_dots
    push rbx                # preserve g_src_text
    mov ebx, r9d
.Lpsl_mid_sp:
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_space]
    mov edx, 1
    call sys_write
    dec ebx
    jnz .Lpsl_mid_sp
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_gutter_mid]
    call write_cstr
    pop rbx                 # restore g_src_text
    pop rax                 # has_left_dots
    test rax, rax
    jz .Lpsl_walk_col
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_three_sp]
    mov edx, 3
    call sys_write

.Lpsl_walk_col:
    # Walk source bytes from visible line start up to the error column:
    # echo '\t' for tabs, skip UTF-8 continuation bytes, print ' ' otherwise.
    test r13d, r13d
    jle .Lpsl_carets
.Lpsl_sp_loop:
    cmp r15, r12
    jae .Lpsl_emit_sp
    movzx eax, byte ptr [rbx + r15]
    inc r15
    cmp al, 9               # '\t'
    je .Lpsl_emit_tab
    and eax, 0xC0
    cmp eax, 0x80           # UTF-8 continuation byte
    je .Lpsl_sp_next
.Lpsl_emit_sp:
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_space]
    mov edx, 1
    call sys_write
    jmp .Lpsl_sp_next
.Lpsl_emit_tab:
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_tab]
    mov edx, 1
    call sys_write
.Lpsl_sp_next:
    dec r13d
    jnz .Lpsl_sp_loop

.Lpsl_carets:
    mov ebx, r14d
    cmp ebx, 40
    jbe .Lpsl_c_loop
    mov ebx, 40
.Lpsl_c_loop:
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_caret]
    mov edx, 1
    call sys_write
    dec ebx
    jnz .Lpsl_c_loop

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_nl]
    mov edx, 1
    call sys_write

.Lpsl_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# diag_report_loc(
#   edi = line (1-based)
#   esi = col (1-based)
#   edx = span_len
#   rcx = code_cstr      (e.g. "E0101")
#   r8  = title_cstr
#   r9  = cause_cstr
#   [rbp+16] = help_cstr
#   [rbp+24] = used_fn_tok_plus1 (0 = none, else tok_idx+1)
#   [rbp+32] = def_tok_plus1     (0 = none, else tok_idx+1)
# )
.global diag_report_loc
diag_report_loc:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    # Increment global error counter
    inc qword ptr [rip + g_err_count]

    # A full table shows up as some other error. Name the real reason, once.
    cmp qword ptr [rip + g_limit_msg], 0
    je 1f
    mov r8, qword ptr [rip + g_limit_msg]
    lea r9, [rip + .Ld_full_cause]
    lea rax, [rip + .Ld_full_help]
    mov qword ptr [rbp + 16], rax
    mov qword ptr [rip + g_limit_msg], 0
1:

    # LSP mode: capture structured diagnostic in-memory without writing ANSI text to stderr
    cmp qword ptr [rip + g_lsp_mode], 0
    je .Ldrl_cli
    cmp qword ptr [rip + g_lsp_diag_cnt], 0
    jne 10f
    mov qword ptr [rip + g_lsp_imp_cnt], 0
    mov qword ptr [rip + g_lsp_diag_truncated], 0
10:
    # publishDiagnostics is scoped to module 0. Open imported files get their
    # own diagnostics when opened or changed; unopened broken imports surface
    # a diagnostic on module 0's import line naming the broken file.
    mov rax, qword ptr [rip + g_src_text]
    cmp rax, qword ptr [rip + g_mod_tab + MOD_OFF_TEXT]
    jne .Ldrl_lsp_imported
    mov rax, qword ptr [rip + g_lsp_diag_cnt]
    cmp rax, 64
    jae .Ldrl_lsp_trunc
    mov r12, rax                            # slot index (0..63)
    imul r10, rax, 40
    lea rbx, [rip + g_lsp_diags]
    add rbx, r10
    mov dword ptr [rbx + 0], edi            # line (1-based)
    mov dword ptr [rbx + 4], esi            # col (1-based)
    test edx, edx
    jnz 1f
    mov edx, 1
1:  mov dword ptr [rbx + 8], edx            # span_len
    mov dword ptr [rbx + 12], 0
    mov qword ptr [rbx + 16], rcx           # code_cstr
    mov qword ptr [rbx + 24], r8            # title_cstr
    mov r13, r9                             # cause_cstr
    mov r14, qword ptr [rbp + 16]           # help_cstr
    mov r15, qword ptr [rbp + 32]           # def_tok_plus1
    mov r10, r12
    shl r10, 4
    lea r11, [rip + g_lsp_diag_extra]
    mov qword ptr [r11 + r10 + 0], r14      # help_cstr
    mov qword ptr [r11 + r10 + 8], r15      # def_tok_plus1
    mov rax, r14
    or rax, r15
    jnz .Ldrl_lsp_fmt_cause
    mov qword ptr [rbx + 32], r13           # plain cause_cstr (no help or defined-at)
    jmp .Ldrl_lsp_bump

.Ldrl_lsp_fmt_cause:
    # Format cause + defined-at + help into g_lsp_diag_causes[slot * 512] (#581)
    mov rdi, r12
    shl rdi, 9
    lea rax, [rip + g_lsp_diag_causes]
    add rdi, rax
    mov qword ptr [rbx + 32], rdi           # store formatted cause pointer
    mov r12, rdi                            # r12 = buf_start
    lea rdx, [rdi + 511]                    # rdx = end_ptr (reserve NUL)
    test r13, r13
    jz .Ldrl_lsp_chk_def
    mov rsi, r13
    call .Ldiag_append_cstr
.Ldrl_lsp_chk_def:
    test r15, r15
    jz .Ldrl_lsp_chk_help
    cmp rdi, r12
    je 2f
    lea rsi, [rip + .Ld_nl]
    call .Ldiag_append_cstr
2:  lea rsi, [rip + .Ld_lsp_def_at]
    call .Ldiag_append_cstr
    push rdi
    push rdx
    mov edi, r15d
    dec edi
    call mod_of_tok
    shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov rsi, qword ptr [rcx + rax + MOD_OFF_DISP]
    cmp qword ptr [rip + g_mod_count], 0
    jne 3f
    mov rsi, qword ptr [rip + g_src_path]
3:  test rsi, rsi
    jnz 4f
    lea rsi, [rip + .Ld_unknown_file]
4:  pop rdx
    pop rdi
    call .Ldiag_append_cstr
    lea rsi, [rip + .Ld_colon]
    call .Ldiag_append_cstr
    mov r8, r15
    dec r8
    shl r8, TOK_SHIFT
    add r8, qword ptr [rip + g_toks]
    mov esi, dword ptr [r8 + TOK_OFF_LINE]
    call .Ldiag_append_u64
    lea rsi, [rip + .Ld_colon]
    call .Ldiag_append_cstr
    mov esi, dword ptr [r8 + TOK_OFF_COL]
    call .Ldiag_append_u64
    lea rsi, [rip + .Ld_sym_open]
    call .Ldiag_append_cstr
    mov rsi, qword ptr [r8 + TOK_OFF_PTR]
    mov ecx, dword ptr [r8 + TOK_OFF_LEN]
    call .Ldiag_append_bytes
    lea rsi, [rip + .Ld_lsp_sym_close]
    call .Ldiag_append_cstr
.Ldrl_lsp_chk_help:
    test r14, r14
    jz .Ldrl_lsp_fmt_done
    cmp rdi, r12
    je 5f
    lea rsi, [rip + .Ld_nl]
    call .Ldiag_append_cstr
5:  lea rsi, [rip + .Ld_lsp_help]
    call .Ldiag_append_cstr
    mov rsi, r14
    call .Ldiag_append_cstr
.Ldrl_lsp_fmt_done:
    mov byte ptr [rdi], 0
.Ldrl_lsp_bump:
    inc qword ptr [rip + g_lsp_diag_cnt]
    jmp .Ldrl_end

.Ldrl_lsp_trunc:
    # Diagnostic #65+: replace the last slot once with an explicit truncation notice (#581)
    cmp qword ptr [rip + g_lsp_diag_truncated], 0
    jne .Ldrl_end
    mov qword ptr [rip + g_lsp_diag_truncated], 1
    lea r11, [rip + g_lsp_diags + 63 * 40]
    mov dword ptr [r11 + 0], edi            # line of first omitted diagnostic
    mov dword ptr [r11 + 4], esi            # col of first omitted diagnostic
    test edx, edx
    jnz 1f
    mov edx, 1
1:  mov dword ptr [r11 + 8], edx            # span_len
    mov dword ptr [r11 + 12], 0
    lea rax, [rip + .Ld_trunc_code]
    mov qword ptr [r11 + 16], rax
    lea rax, [rip + .Ld_trunc_title]
    mov qword ptr [r11 + 24], rax
    lea rax, [rip + .Ld_trunc_cause]
    mov qword ptr [r11 + 32], rax
    lea r11, [rip + g_lsp_diag_extra + 63 * 16]
    mov qword ptr [r11 + 0], 0
    mov qword ptr [r11 + 8], 0
    jmp .Ldrl_end

.Ldrl_lsp_imported:
    mov r12, rcx                            # code_cstr
    mov r13, r8                             # title_cstr
    mov r14, r9                             # cause_cstr
    # Find module index m (1..g_mod_count-1) matching g_src_text
    mov rbx, 1
    lea r15, [rip + g_mod_tab]
.Ldrl_imp_findmod:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Ldrl_end
    mov r10, rbx
    shl r10, MOD_SHIFT
    cmp rax, qword ptr [r15 + r10 + MOD_OFF_TEXT]
    je .Ldrl_imp_foundmod
    inc rbx
    jmp .Ldrl_imp_findmod
.Ldrl_imp_foundmod:
    # Open imported documents have MOD_OFF_DEV == -1 and receive their own diagnostics.
    cmp qword ptr [r15 + r10 + MOD_OFF_DEV], -1
    je .Ldrl_end
    # Deduplicate: report at most one summary diagnostic per broken unopened module.
    mov r11, qword ptr [rip + g_lsp_imp_cnt]
    cmp r11, 8
    jae .Ldrl_end
    xor ecx, ecx
    lea rdx, [rip + g_lsp_imp_mods]
.Ldrl_imp_dedup:
    cmp rcx, r11
    jae .Ldrl_imp_new
    cmp dword ptr [rdx + rcx * 4], ebx
    je .Ldrl_end
    inc rcx
    jmp .Ldrl_imp_dedup
.Ldrl_imp_new:
    mov rax, qword ptr [rip + g_lsp_diag_cnt]
    cmp rax, 64
    jb .Ldrl_imp_slot_ok
    mov edi, 1
    mov esi, 1
    mov edx, 1
    jmp .Ldrl_lsp_trunc
.Ldrl_imp_slot_ok:
    mov dword ptr [rdx + r11 * 4], ebx
    inc qword ptr [rip + g_lsp_imp_cnt]

    # Format "error in imported file <disp>: <title>" into g_lsp_imp_msgs[r11 * 256]
    mov rdi, r11
    shl rdi, 8
    lea rax, [rip + g_lsp_imp_msgs]
    add rdi, rax
    push rdi                                # [rsp] = formatted title_cstr
    lea rdx, [rdi + 255]                    # end pointer (reserve NUL)
    lea rsi, [rip + .Ld_imp_prefix]
    call .Ldiag_append_cstr
    mov rsi, qword ptr [r15 + r10 + MOD_OFF_DISP]
    test rsi, rsi
    jz 2f
    call .Ldiag_append_cstr
2:  lea rsi, [rip + .Ld_imp_sep]
    call .Ldiag_append_cstr
    mov rsi, r13
    test rsi, rsi
    jz 3f
    call .Ldiag_append_cstr
3:  mov byte ptr [rdi], 0

    # Locate the import token in module 0 leading to module ebx (up to 8 transitive hops)
    mov edi, 1                              # default line = 1
    mov esi, 1                              # default col = 1
    mov edx, 1                              # default span = 1
    mov r8d, ebx                            # cur target module
    mov r9d, 8                              # max hops
    mov r10, qword ptr [rip + g_imp_tab]
    test r10, r10
    jz .Ldrl_imp_store
.Ldrl_imp_hop:
    xor ecx, ecx
    mov r11d, -1                            # fallback parent module if not direct from mod 0
.Ldrl_imp_scan:
    cmp rcx, qword ptr [rip + g_imp_count]
    jae .Ldrl_imp_hop_next
    mov rax, rcx
    shl rax, IMP_SHIFT
    cmp dword ptr [r10 + rax + IMP_OFF_TARGET], r8d
    jne 4f
    cmp dword ptr [r10 + rax + IMP_OFF_MOD], 0
    jne 5f
    # Direct import in module 0: use its local token location
    mov eax, dword ptr [r10 + rax + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, dword ptr [rax + TOK_OFF_LINE]
    mov esi, dword ptr [rax + TOK_OFF_COL]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    jmp .Ldrl_imp_store
5:  cmp r11d, -1
    jne 4f
    mov r11d, dword ptr [r10 + rax + IMP_OFF_MOD]
4:  inc rcx
    jmp .Ldrl_imp_scan
.Ldrl_imp_hop_next:
    cmp r11d, -1
    je .Ldrl_imp_store
    mov r8d, r11d
    dec r9d
    jnz .Ldrl_imp_hop

.Ldrl_imp_store:
    pop r8                                  # formatted title_cstr
    mov rax, qword ptr [rip + g_lsp_diag_cnt]
    imul r10, rax, 40
    lea r11, [rip + g_lsp_diags]
    add r11, r10
    mov dword ptr [r11 + 0], edi
    mov dword ptr [r11 + 4], esi
    test edx, edx
    jnz 6f
    mov edx, 1
6:  mov dword ptr [r11 + 8], edx
    mov dword ptr [r11 + 12], 0
    mov qword ptr [r11 + 16], r12           # code_cstr
    mov qword ptr [r11 + 24], r8            # formatted title_cstr
    mov qword ptr [r11 + 32], r14           # cause_cstr
    mov r10, rax
    shl r10, 4
    lea r11, [rip + g_lsp_diag_extra]
    mov qword ptr [r11 + r10 + 0], 0
    mov qword ptr [r11 + r10 + 8], 0
    inc rax
    mov qword ptr [rip + g_lsp_diag_cnt], rax
    jmp .Ldrl_end

# .Ldiag_append_cstr(rdi=dst, rsi=src, rdx=end_ptr) -> rdi=new_dst (clobbers al)
.Ldiag_append_cstr:
    cmp rdi, rdx
    jae 9f
    mov al, byte ptr [rsi]
    test al, al
    jz 9f
    mov byte ptr [rdi], al
    inc rdi
    inc rsi
    jmp .Ldiag_append_cstr
9:  ret

# .Ldiag_append_bytes(rdi=dst, rsi=src, rcx=len, rdx=end_ptr) -> rdi=new_dst (clobbers al, rcx, rsi)
# Replaces '$' with '.' so mangled Struct$method displays as Struct.method (#697).
.Ldiag_append_bytes:
    test rcx, rcx
    jz 9f
    cmp rdi, rdx
    jae 9f
    mov al, byte ptr [rsi]
    cmp al, '$'
    jne 1f
    mov al, '.'
1:  mov byte ptr [rdi], al
    inc rdi
    inc rsi
    dec rcx
    jmp .Ldiag_append_bytes
9:  ret

# .Ldiag_write_sym(edi=fd, rsi=ptr, edx=len)
# Writes symbol bytes to fd, displaying mangled Struct$method as Struct.method (#697).
.Ldiag_write_sym:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 256
    mov r12d, edi
    mov r13, rsi
    mov r14d, edx
.Ldws_chunk:
    test r14d, r14d
    jz .Ldws_done
    mov ebx, r14d
    cmp ebx, 256
    jbe 1f
    mov ebx, 256
1:  mov rdi, rsp
    xor ecx, ecx
2:  cmp rcx, rbx
    jae 4f
    mov al, byte ptr [r13 + rcx]
    cmp al, '$'
    jne 3f
    mov al, '.'
3:  mov byte ptr [rdi + rcx], al
    inc rcx
    jmp 2b
4:  mov edi, r12d
    mov rsi, rsp
    mov edx, ebx
    call sys_write
    add r13, rbx
    sub r14d, ebx
    jmp .Ldws_chunk
.Ldws_done:
    add rsp, 256
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# .Ldiag_append_u64(rdi=dst, rsi=u64_val, rdx=end_ptr) -> rdi=new_dst
# Clobbers rax, rcx, rsi, r9, r10, r11. Preserves rdx, r8, rbx, r12..r15.
.Ldiag_append_u64:
    mov rax, rsi
    mov r9, rdx
    sub rsp, 24
    lea r10, [rsp + 24]
    mov r11, 10
    test rax, rax
    jnz 1f
    dec r10
    mov byte ptr [r10], '0'
    jmp 2f
1:  test rax, rax
    jz 2f
    xor edx, edx
    div r11
    add dl, '0'
    dec r10
    mov byte ptr [r10], dl
    jmp 1b
2:  lea rcx, [rsp + 24]
3:  cmp r10, rcx
    jae 4f
    cmp rdi, r9
    jae 4f
    mov al, byte ptr [r10]
    mov byte ptr [rdi], al
    inc rdi
    inc r10
    jmp 3b
4:  add rsp, 24
    mov rdx, r9
    ret
.Ldrl_cli:
    cmp qword ptr [rip + g_err_count], ERR_MAX
    jbe 1f
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_too_many]
    call write_cstr
    mov edi, 1
    call sys_exit
1:
    mov r12d, edi           # line
    mov r13d, esi           # col
    mov r14d, edx           # span_len
    mov rbx, rcx            # code_cstr
    mov r15, r8             # title_cstr
    push r9                 # save cause_cstr on stack

    # error[<code>]: <title>\n
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_err_hdr]
    call write_cstr

    mov edi, STDERR_FD
    mov rsi, rbx
    call write_cstr

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_err_mid]
    call write_cstr

    mov edi, STDERR_FD
    mov rsi, r15
    call write_cstr

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_arrow]
    call write_cstr

    # <file>:<line>:<col>\n
    mov rsi, qword ptr [rip + g_src_path]
    test rsi, rsi
    jnz .Ldrl_has_path
    lea rsi, [rip + .Ld_unknown_file]
.Ldrl_has_path:
    mov edi, STDERR_FD
    call write_cstr

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_colon]
    mov edx, 1
    call sys_write

    mov edi, STDERR_FD
    mov esi, r12d
    call write_u64

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_colon]
    mov edx, 1
    call sys_write

    mov edi, STDERR_FD
    mov esi, r13d
    call write_u64

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_nl]
    mov edx, 1
    call sys_write

    # Source snippet + caret underline
    mov edi, r12d
    mov esi, r13d
    mov edx, r14d
    call print_src_line

    # caused by: <cause>\n
    pop r9                  # cause_cstr
    test r9, r9
    jz .Ldrl_chk_def
    push r9
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_caused_by]
    call write_cstr
    pop rsi
    mov edi, STDERR_FD
    call write_cstr
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_nl]
    mov edx, 1
    call sys_write

.Ldrl_chk_def:
    # defined at: <file>:<line>:<col> ('<ident>')\n
    mov rax, qword ptr [rbp + 32]
    test rax, rax
    jz .Ldrl_chk_used
    dec rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rbx, rax            # def tok ptr

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_defined_at]
    call write_cstr

    mov rdi, qword ptr [rbp + 32]
    dec edi
    call mod_of_tok
    shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov rsi, qword ptr [rcx + rax + MOD_OFF_DISP]
    cmp qword ptr [rip + g_mod_count], 0
    jne 1f
    mov rsi, qword ptr [rip + g_src_path]
1:  test rsi, rsi
    jnz .Ldrl_dp
    lea rsi, [rip + .Ld_unknown_file]
.Ldrl_dp:
    mov edi, STDERR_FD
    call write_cstr

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_colon]
    mov edx, 1
    call sys_write

    mov edi, STDERR_FD
    mov esi, dword ptr [rbx + TOK_OFF_LINE]
    call write_u64

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_colon]
    mov edx, 1
    call sys_write

    mov edi, STDERR_FD
    mov esi, dword ptr [rbx + TOK_OFF_COL]
    call write_u64

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_sym_open]
    call write_cstr

    mov edi, STDERR_FD
    mov rsi, qword ptr [rbx + TOK_OFF_PTR]
    mov edx, dword ptr [rbx + TOK_OFF_LEN]
    call .Ldiag_write_sym

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_sym_close]
    call write_cstr

.Ldrl_chk_used:
    # used by: function '<name>'\n
    mov rax, qword ptr [rbp + 24]
    test rax, rax
    jz .Ldrl_chk_help
    dec rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rbx, rax

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_used_by]
    call write_cstr

    mov edi, STDERR_FD
    mov rsi, qword ptr [rbx + TOK_OFF_PTR]
    mov edx, dword ptr [rbx + TOK_OFF_LEN]
    call .Ldiag_write_sym

    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_quote_nl]
    call write_cstr

.Ldrl_chk_help:
    # help / what you can do: <help>\n\n
    mov rax, qword ptr [rbp + 16]
    test rax, rax
    jz .Ldrl_end
    push rax
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_help]
    call write_cstr
    pop rsi
    mov edi, STDERR_FD
    call write_cstr
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_nl2]
    mov edx, 2
    call sys_write

.Ldrl_end:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# diag_report(): diag_report_tok without a definition and a function in use (r9, stack)
.global diag_report
diag_report:
    xor r9d, r9d
    push 0
    jmp 1f
# diag_report_fn(): diag_report_tok in the function being checked
.global diag_report_fn
diag_report_fn:
    push qword ptr [rip + g_cur_fn_tok]
1:  call diag_report_tok
    pop rcx
    ret

# diag_report_tok(
#   rdi = tok_idx
#   rsi = code_cstr
#   rdx = title_cstr
#   rcx = cause_cstr
#   r8  = help_cstr
#   r9  = def_tok_plus1
#   [rbp+16] = used_fn_tok_plus1
# )
.global diag_report_tok
diag_report_tok:
    push rbp
    mov rbp, rsp
    push rbx

    push r12
    push r13
    push r14
    push r15

    mov rbx, rdi
    shl rbx, TOK_SHIFT
    add rbx, qword ptr [rip + g_toks]

    # The message points into the token's own file
    push qword ptr [rip + g_src_path]
    push qword ptr [rip + g_src_text]
    push qword ptr [rip + g_src_len]
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    push r9
    cmp qword ptr [rip + g_mod_count], 0
    je 1f
    call mod_of_tok
    mov edi, eax
    call mod_view
1:  pop r9
    mov rsi, r12
    mov rdx, r13
    mov rcx, r14
    mov r8, r15

    # Push stack args for diag_report_loc: def_tok_plus1, used_fn_tok_plus1, help_cstr
    push r9
    push qword ptr [rbp + 16]
    push r8

    mov r11, rsi            # save code_cstr before loading esi = col
    mov r8, rdx             # title_cstr
    mov r9, rcx             # cause_cstr
    mov rcx, r11            # code_cstr
    mov edi, dword ptr [rbx + TOK_OFF_LINE]
    mov esi, dword ptr [rbx + TOK_OFF_COL]
    mov edx, dword ptr [rbx + TOK_OFF_LEN]
    # Synthetic method tokens ("Struct$method") have line/col at the method name (#697)
    cmp dword ptr [rbx + TOK_OFF_KIND], TOK_IDENT
    jne .Ldrt_span_ok
    mov rax, qword ptr [rbx + TOK_OFF_PTR]
    test rax, rax
    jz .Ldrt_span_ok
    xor r10d, r10d
.Ldrt_scan_dollar:
    cmp r10d, edx
    jae .Ldrt_span_ok
    cmp byte ptr [rax + r10], '$'
    je .Ldrt_found_dollar
    inc r10
    jmp .Ldrt_scan_dollar
.Ldrt_found_dollar:
    inc r10
    mov r11, r10
.Ldrt_scan_end:
    cmp r11d, edx
    jae .Ldrt_use_sub
    cmp byte ptr [rax + r11], '$'
    je .Ldrt_use_sub
    inc r11
    jmp .Ldrt_scan_end
.Ldrt_use_sub:
    sub r11d, r10d
    jz .Ldrt_span_ok
    mov edx, r11d
.Ldrt_span_ok:
    call diag_report_loc
    add rsp, 24
    pop qword ptr [rip + g_src_len]
    pop qword ptr [rip + g_src_text]
    pop qword ptr [rip + g_src_path]

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Ld_too_many:   .asciz "error: more than 100 errors, stopping here\n"
.Ld_full_cause: .asciz "the compiler keeps these types in a table with a fixed size"
.Ld_full_help:  .asciz "use the same types in more places, or split the program into several executables"
.Ld_err_hdr:     .asciz "error["
.Ld_err_mid:     .asciz "]: "
.Ld_arrow:       .asciz "\n  --> "
.Ld_unknown_file:.asciz "<input>"
.Ld_colon:       .asciz ":"
.Ld_nl:          .asciz "\n"
.Ld_nl2:         .asciz "\n\n"
.Ld_gutter_top:  .asciz "|\n "
.Ld_pipe_sp:     .asciz " | "
.Ld_gutter_mid:  .asciz "| "
.Ld_three_sp:    .asciz "   "
.Ld_dots:       .asciz "..."
.Ld_space:       .asciz " "
.Ld_tab:         .asciz "\t"
.Ld_caret:       .asciz "^"
.Ld_imp_prefix:  .asciz "error in imported file "
.Ld_imp_sep:     .asciz ": "
.Ld_caused_by:   .asciz "  caused by: "
.Ld_defined_at:  .asciz "  defined at: "
.Ld_sym_open:    .asciz " ('"
.Ld_sym_close:   .asciz "')\n"
.Ld_used_by:     .asciz "  used by: function '"
.Ld_quote_nl:    .asciz "'\n"
.Ld_help:        .asciz "  help / what you can do: "
.Ld_lsp_def_at:  .asciz "defined at: "
.Ld_lsp_sym_close: .asciz "')"
.Ld_lsp_help:    .asciz "help: "
.Ld_trunc_code:  .asciz "E0000"
.Ld_trunc_title: .asciz "additional diagnostics omitted (limit of 64 reached)"
.Ld_trunc_cause: .asciz "fix earlier errors to see the remaining diagnostics in this file"
