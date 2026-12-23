# compiler/diag/diagnostics.s - Rich Compiler Diagnostic Engine (Pure ASM)
# Reports exact file:line:col, highlighted source snippet, caused by,
# defined at, used by, and actionable help / what you can do.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT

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

    # Print "   |\n "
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

    # Print exact source line
    pop rcx                 # line end
    pop r8                  # line start
    mov rdx, rcx
    sub rdx, r8
    mov edi, STDERR_FD
    lea rsi, [rbx + r8]
    call sys_write

    # Print "\n   | "
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_gutter_mid]
    call write_cstr

    # Print (col - 1) spaces
    mov ebx, r13d
    dec ebx
    cmp ebx, 0
    jle .Lpsl_carets
.Lpsl_sp_loop:
    mov edi, STDERR_FD
    lea rsi, [rip + .Ld_space]
    mov edx, 1
    call sys_write
    dec ebx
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
    call sys_write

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
    call sys_write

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
.Ld_err_hdr:     .asciz "error["
.Ld_err_mid:     .asciz "]: "
.Ld_arrow:       .asciz "\n  --> "
.Ld_unknown_file:.asciz "<input>"
.Ld_colon:       .asciz ":"
.Ld_nl:          .asciz "\n"
.Ld_nl2:         .asciz "\n\n"
.Ld_gutter_top:  .asciz "   |\n "
.Ld_pipe_sp:     .asciz " | "
.Ld_gutter_mid:  .asciz "\n   | "
.Ld_space:       .asciz " "
.Ld_caret:       .asciz "^"
.Ld_caused_by:   .asciz "  caused by: "
.Ld_defined_at:  .asciz "  defined at: "
.Ld_sym_open:    .asciz " ('"
.Ld_sym_close:   .asciz "')\n"
.Ld_used_by:     .asciz "  used by: function '"
.Ld_quote_nl:    .asciz "'\n"
.Ld_help:        .asciz "  help / what you can do: "
