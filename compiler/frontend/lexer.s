# compiler/frontend/lexer.s - Zero-Copy Single-Pass Luma Lexer (Pure ASM)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

# PEEK n: al = source byte at pos + n, or 0 past the end (uses rax, r11)
.macro PEEK n
    xor eax, eax
    lea r11, [r14 + \n]
    cmp r11, r13
    jae 77f
    movzx eax, byte ptr [r12 + r11]
77:
.endm

SEC_BSS
lx_num_ovf:     .byte 0

SEC_TEXT

# emit_tok(edi=kind, esi=line, edx=col, rcx=ptr, r8d=len, r9=ival)
emit_tok:
    mov rax, qword ptr [rip + g_tok_count]
    mov r10, rax
    inc r10
    mov qword ptr [rip + g_tok_count], r10
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov dword ptr [rax + TOK_OFF_KIND], edi
    mov dword ptr [rax + TOK_OFF_LINE], esi
    mov dword ptr [rax + TOK_OFF_COL], edx
    mov dword ptr [rax + TOK_OFF_LEN], r8d
    mov qword ptr [rax + TOK_OFF_PTR], rcx
    mov qword ptr [rax + TOK_OFF_IVAL], r9
    ret

# lex_keyword(rdi=ptr, rsi=len) -> eax (TOK_LET..TOK_EXPORT or TOK_IDENT)
lex_keyword:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi

    lea rdx, [rip + .Lkw_let]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_let

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_const]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_const

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_function]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_fn

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_fn]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_fn

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_readonly]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_readonly

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_return]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_return

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_if]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_if

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_else]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_else

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_while]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_while

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_unsafe]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_unsafe

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_true]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_true

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_false]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_false

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_extern]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_extern

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_export]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_export

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_for]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_for

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_break]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_break

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_continue]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_continue

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_as]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_as

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_import]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_import

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_enum]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_enum

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_switch]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_switch

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_case]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_case

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_default]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_default

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_struct]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_struct

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_null]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_null

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_try]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_try

    mov rdi, rbx
    mov rsi, r12
    lea rdx, [rip + .Lkw_catch]
    call slice_eq_cstr
    test eax, eax
    jnz .Lret_catch

    mov eax, TOK_IDENT
    jmp .Lkw_done
.Lret_null:     mov eax, TOK_NULL;     jmp .Lkw_done
.Lret_try:      mov eax, TOK_TRY;      jmp .Lkw_done
.Lret_catch:    mov eax, TOK_CATCH;    jmp .Lkw_done
.Lret_enum:     mov eax, TOK_ENUM;     jmp .Lkw_done
.Lret_switch:   mov eax, TOK_SWITCH;   jmp .Lkw_done
.Lret_case:     mov eax, TOK_CASE;     jmp .Lkw_done
.Lret_default:  mov eax, TOK_DEFAULT;  jmp .Lkw_done
.Lret_struct:   mov eax, TOK_STRUCT;   jmp .Lkw_done
.Lret_let:      mov eax, TOK_LET;      jmp .Lkw_done
.Lret_const:    mov eax, TOK_CONST;    jmp .Lkw_done
.Lret_fn:       mov eax, TOK_FN;       jmp .Lkw_done
.Lret_readonly: mov eax, TOK_READONLY; jmp .Lkw_done
.Lret_return:   mov eax, TOK_RETURN;   jmp .Lkw_done
.Lret_if:       mov eax, TOK_IF;       jmp .Lkw_done
.Lret_else:     mov eax, TOK_ELSE;     jmp .Lkw_done
.Lret_while:    mov eax, TOK_WHILE;    jmp .Lkw_done
.Lret_unsafe:   mov eax, TOK_UNSAFE;   jmp .Lkw_done
.Lret_true:     mov eax, TOK_TRUE;     jmp .Lkw_done
.Lret_false:    mov eax, TOK_FALSE;    jmp .Lkw_done
.Lret_extern:   mov eax, TOK_EXTERN;   jmp .Lkw_done
.Lret_export:   mov eax, TOK_EXPORT;   jmp .Lkw_done
.Lret_for:      mov eax, TOK_FOR;      jmp .Lkw_done
.Lret_break:    mov eax, TOK_BREAK;    jmp .Lkw_done
.Lret_continue: mov eax, TOK_CONTINUE; jmp .Lkw_done
.Lret_as:       mov eax, TOK_AS;       jmp .Lkw_done
.Lret_import:   mov eax, TOK_IMPORT
.Lkw_done:
    pop r12
    pop rbx
    ret

# lexer_run() -> rax (0 ok, -1 on error)
# Registers:
#   r12 = src base
#   r13 = src len
#   r14 = pos
#   r15d = line (1-based)
#   ebx = col (1-based)
.global lexer_run
lexer_run:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, qword ptr [rip + g_src_text]
    mov r13, qword ptr [rip + g_src_len]
    xor r14d, r14d
    mov r15d, 1
    mov ebx, 1

.Llex_loop:
    cmp r14, r13
    jae .Llex_eof

    movzx eax, byte ptr [r12 + r14]

    # Whitespace
    cmp al, ' '
    je .Lws_space
    cmp al, 9                           # '\t'
    je .Lws_space
    cmp al, 13                          # '\r'
    je .Lws_space
    cmp al, 10                          # '\n'
    je .Lws_nl

    # Comments: // or /*
    cmp al, '/'
    jne .Lnot_comment
    lea rcx, [r14 + 1]
    cmp rcx, r13
    jae .Lnot_comment
    movzx edx, byte ptr [r12 + rcx]
    cmp dl, '/'
    je .Lline_comment
    cmp dl, '*'
    je .Lblock_comment
    jmp .Lnot_comment

.Lws_space:
    inc r14
    inc ebx
    jmp .Llex_loop

.Lws_nl:
    inc r14
    inc r15d
    mov ebx, 1
    jmp .Llex_loop

.Lline_comment:
    add r14, 2
    add ebx, 2
.Llc_loop:
    cmp r14, r13
    jae .Llex_eof
    cmp byte ptr [r12 + r14], 10        # '\n'
    je .Llex_loop
    inc r14
    inc ebx
    jmp .Llc_loop

.Lblock_comment:
    add r14, 2
    add ebx, 2
.Lbc_loop:
    cmp r14, r13
    jae .Llex_eof
    movzx eax, byte ptr [r12 + r14]
    cmp al, 10                          # '\n'
    jne .Lbc_not_nl
    inc r14
    inc r15d
    mov ebx, 1
    jmp .Lbc_loop
.Lbc_not_nl:
    cmp al, '*'
    jne .Lbc_next
    lea rcx, [r14 + 1]
    cmp rcx, r13
    jae .Llex_eof
    cmp byte ptr [r12 + rcx], '/'
    jne .Lbc_next
    add r14, 2
    add ebx, 2
    jmp .Llex_loop
.Lbc_next:
    inc r14
    inc ebx
    jmp .Lbc_loop

.Lnot_comment:
    # Identifier: [a-zA-Z_]
    cmp al, '_'
    je .Llex_ident
    cmp al, 'a'
    jb .Lchk_upper
    cmp al, 'z'
    jbe .Llex_ident
.Lchk_upper:
    cmp al, 'A'
    jb .Lchk_digit
    cmp al, 'Z'
    jbe .Llex_ident

.Lchk_digit:
    cmp al, '0'
    jb .Lchk_str
    cmp al, '9'
    jbe .Llex_num

.Lchk_str:
    cmp al, '"'
    je .Llex_str

    # Punctuation & operators
    lea rcx, [r12 + r14]    # start ptr
    mov esi, r15d           # line
    mov edx, ebx            # col

    cmp al, '('; je .Lp_lparen
    cmp al, ')'; je .Lp_rparen
    cmp al, '{'; je .Lp_lbrace
    cmp al, '}'; je .Lp_rbrace
    cmp al, '['; je .Lp_lbrack
    cmp al, ']'; je .Lp_rbrack
    cmp al, ';'; je .Lp_semi
    cmp al, ':'; je .Lp_colon
    cmp al, ','; je .Lp_comma
    cmp al, '.'; je .Lp_dot
    cmp al, '@'; je .Lp_at
    cmp al, '+'; je .Lp_plus
    cmp al, '-'; je .Lp_minus
    cmp al, '*'; je .Lp_star
    cmp al, '/'; je .Lp_slash
    cmp al, '%'; je .Lp_percent
    cmp al, '='; je .Lp_eq_or_assign
    cmp al, '!'; je .Lp_neq_or_bang
    cmp al, '<'; je .Lp_le_or_lt
    cmp al, '>'; je .Lp_ge_or_gt
    cmp al, '&'; je .Lp_and
    cmp al, '|'; je .Lp_or
    cmp al, '^'; je .Lp_caret
    cmp al, '~'; je .Lp_tilde
    cmp al, '?'; je .Lp_question

    # Unknown character -> E0001
    mov edi, r15d
    mov esi, ebx
    mov edx, 1
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_lex_title]
    lea r9, [rip + .Lerr_lex_cause]
    push 0                  # def_tok = 0
    push 0                  # used_fn_tok = 0
    lea rax, [rip + .Lerr_lex_help]
    push rax
    call diag_report_loc
    add rsp, 24
    inc r14
    inc ebx
    jmp .Llex_loop

# --- Identifiers & Keywords ---
.Llex_ident:
    mov r8, r14             # start pos
    mov r9d, ebx            # start col
.Lid_loop:
    cmp r14, r13
    jae .Lid_done
    movzx eax, byte ptr [r12 + r14]
    cmp al, '_'
    je .Lid_ok
    cmp al, 'a'
    jb .Lid_c2
    cmp al, 'z'
    jbe .Lid_ok
.Lid_c2:
    cmp al, 'A'
    jb .Lid_c3
    cmp al, 'Z'
    jbe .Lid_ok
.Lid_c3:
    cmp al, '0'
    jb .Lid_done
    cmp al, '9'
    ja .Lid_done
.Lid_ok:
    inc r14
    inc ebx
    jmp .Lid_loop
.Lid_done:
    lea rdi, [r12 + r8]
    mov rsi, r14
    sub rsi, r8
    push r8
    push r9
    push rsi
    call lex_keyword
    pop r8                  # len
    pop rdx                 # start col
    pop rcx                 # start pos
    add rcx, r12            # ptr
    mov edi, eax            # kind
    mov esi, r15d           # line
    xor r9d, r9d
    call emit_tok
    jmp .Llex_loop

# --- Integer Literals (Decimal & 0x Hex) ---
.Llex_num:
    mov r8, r14             # start pos
    mov r9d, ebx            # start col
    xor r10d, r10d          # accumulator
    mov byte ptr [rip + lx_num_ovf], 0

    # Check 0x / 0X prefix
    cmp byte ptr [r12 + r14], '0'
    jne .Lnum_dec
    lea rax, [r14 + 1]
    cmp rax, r13
    jae .Lnum_dec
    movzx eax, byte ptr [r12 + rax]
    cmp al, 'x'
    je .Lnum_hex_start
    cmp al, 'X'
    je .Lnum_hex_start
    jmp .Lnum_dec

.Lnum_hex_start:
    add r14, 2
    add ebx, 2
.Lnum_hex_loop:
    cmp r14, r13
    jae .Lnum_done
    movzx eax, byte ptr [r12 + r14]
    cmp al, '_'
    je .Lnum_hex_skip
    cmp al, '0'
    jb .Lnum_done
    cmp al, '9'
    jbe .Lnum_h_dig
    cmp al, 'a'
    jb .Lnum_h_up
    cmp al, 'f'
    jbe .Lnum_h_low
    jmp .Lnum_done
.Lnum_h_up:
    cmp al, 'A'
    jb .Lnum_done
    cmp al, 'F'
    ja .Lnum_done
    sub eax, 'A' - 10
    jmp .Lnum_h_acc
.Lnum_h_low:
    sub eax, 'a' - 10
    jmp .Lnum_h_acc
.Lnum_h_dig:
    sub eax, '0'
.Lnum_h_acc:
    mov r11, r10
    shr r11, 60
    jz .Lnum_h_shift
    mov byte ptr [rip + lx_num_ovf], 1
.Lnum_h_shift:
    shl r10, 4
    add r10, rax
.Lnum_hex_skip:
    inc r14
    inc ebx
    jmp .Lnum_hex_loop

.Lnum_dec:
.Lnum_dec_loop:
    cmp r14, r13
    jae .Lnum_dec_after
    movzx eax, byte ptr [r12 + r14]
    cmp al, '_'
    je .Lnum_dec_skip
    cmp al, '0'
    jb .Lnum_dec_after
    cmp al, '9'
    ja .Lnum_dec_after
    sub eax, '0'
    mov r11, rax            # digit
    mov rax, r10
    mov edx, 10
    mul rdx                 # rdx:rax = acc * 10
    jc .Lnum_dec_ovf
    add rax, r11
    jnc .Lnum_dec_store
.Lnum_dec_ovf:
    mov byte ptr [rip + lx_num_ovf], 1
.Lnum_dec_store:
    mov r10, rax
.Lnum_dec_skip:
    inc r14
    inc ebx
    jmp .Lnum_dec_loop

.Lnum_dec_after:
    cmp r14, r13
    jae .Lnum_done
    movzx eax, byte ptr [r12 + r14]
    cmp al, '.'
    jne .Lnum_chk_exp
    lea rcx, [r14 + 1]
    cmp rcx, r13
    jae .Lnum_done
    movzx eax, byte ptr [r12 + rcx]
    cmp al, '0'
    jb .Lnum_done
    cmp al, '9'
    jbe .Lnum_float
    jmp .Lnum_done
.Lnum_chk_exp:
    cmp al, 'e'
    je .Lnum_float
    cmp al, 'E'
    je .Lnum_float
    jmp .Lnum_done

# --- Float Literals (decimal + optional exponent -> IEEE-754 f64 bits in r10) ---
.Lnum_float:
    mov r14, r8             # rewind to start pos
    mov ebx, r9d            # rewind start col
    push r8                 # [rsp + 8] = start pos
    push r9                 # [rsp + 0] = start col
    xor r10d, r10d          # mantissa (up to 18 decimal digits)
    xor r11d, r11d          # sig_digits count
    xor ecx, ecx            # exp_adj (signed)
    xor edx, edx            # in_frac (0/1)
.Lnf_loop:
    cmp r14, r13
    jae .Lnf_exp_done
    movzx eax, byte ptr [r12 + r14]
    cmp al, '_'
    je .Lnf_skip
    cmp al, '.'
    jne .Lnf_not_dot
    test edx, edx
    jnz .Lnf_exp_done
    lea r8, [r14 + 1]
    cmp r8, r13
    jae .Lnf_exp_done
    movzx r9d, byte ptr [r12 + r8]
    cmp r9b, '0'
    jb .Lnf_exp_done
    cmp r9b, '9'
    ja .Lnf_exp_done
    mov edx, 1
    jmp .Lnf_skip
.Lnf_not_dot:
    cmp al, 'e'
    je .Lnf_exp
    cmp al, 'E'
    je .Lnf_exp
    cmp al, '0'
    jb .Lnf_exp_done
    cmp al, '9'
    ja .Lnf_exp_done
    sub eax, '0'
    test r11d, r11d
    jnz .Lnf_nonzero
    test eax, eax
    jnz .Lnf_nonzero
    # Leading zero
    test edx, edx
    jz .Lnf_skip
    dec rcx
    jmp .Lnf_skip
.Lnf_nonzero:
    cmp r11d, 18
    jae .Lnf_extra_dig
    imul r10, r10, 10
    add r10, rax
    inc r11d
    test edx, edx
    jz .Lnf_skip
    dec rcx
    jmp .Lnf_skip
.Lnf_extra_dig:
    test edx, edx
    jnz .Lnf_skip
    inc rcx
.Lnf_skip:
    inc r14
    inc ebx
    jmp .Lnf_loop

.Lnf_exp:
    inc r14
    inc ebx
    xor r8d, r8d            # exp_neg
    xor r9d, r9d            # exp_val
    cmp r14, r13
    jae .Lnf_exp_done
    movzx eax, byte ptr [r12 + r14]
    cmp al, '+'
    je .Lnf_exp_sign
    cmp al, '-'
    jne .Lnf_exp_loop
    mov r8d, 1
.Lnf_exp_sign:
    inc r14
    inc ebx
.Lnf_exp_loop:
    cmp r14, r13
    jae .Lnf_exp_apply
    movzx eax, byte ptr [r12 + r14]
    cmp al, '_'
    je .Lnf_exp_next
    cmp al, '0'
    jb .Lnf_exp_apply
    cmp al, '9'
    ja .Lnf_exp_apply
    sub eax, '0'
    cmp r9d, 500
    jae .Lnf_exp_next
    imul r9d, r9d, 10
    add r9d, eax
.Lnf_exp_next:
    inc r14
    inc ebx
    jmp .Lnf_exp_loop
.Lnf_exp_apply:
    test r8d, r8d
    jz 1f
    sub rcx, r9
    jmp .Lnf_exp_done
1:  add rcx, r9

.Lnf_exp_done:
    cvtsi2sd xmm0, r10
    test r10, r10
    jz .Lnf_pack
    test rcx, rcx
    jz .Lnf_pack
    js .Lnf_neg_exp
    # Positive exponent: multiply by 10^rcx
    cmp rcx, 308
    jle 2f
    mov rax, 0x7FF0000000000000
    movq xmm0, rax
    jmp .Lnf_pack
2:  mov rax, rcx
    and eax, 15
    lea r8, [rip + .Lpow10_lo]
    mulsd xmm0, qword ptr [r8 + rax * 8]
    shr rcx, 4
    lea r8, [rip + .Lpow10_hi]
    xor eax, eax
3:  test rcx, rcx
    jz .Lnf_pack
    test ecx, 1
    jz 4f
    mulsd xmm0, qword ptr [r8 + rax * 8]
4:  shr rcx, 1
    inc eax
    jmp 3b
.Lnf_neg_exp:
    neg rcx
    cmp rcx, 325
    jle 5f
    xorpd xmm0, xmm0
    jmp .Lnf_pack
5:  cmp rcx, 300
    jle 6f
    lea r8, [rip + .Lpow10_300]
    divsd xmm0, qword ptr [r8]
    sub rcx, 300
6:  mov rax, rcx
    and eax, 15
    lea r8, [rip + .Lpow10_lo]
    divsd xmm0, qword ptr [r8 + rax * 8]
    shr rcx, 4
    lea r8, [rip + .Lpow10_hi]
    xor eax, eax
7:  test rcx, rcx
    jz .Lnf_pack
    test ecx, 1
    jz 8f
    divsd xmm0, qword ptr [r8 + rax * 8]
8:  shr rcx, 1
    inc eax
    jmp 7b
.Lnf_pack:
    movq r10, xmm0
    pop r9                  # start col
    pop r8                  # start pos
    mov edi, TOK_FLOAT
    mov esi, r15d
    mov edx, r9d
    lea rcx, [r12 + r8]
    mov rax, r14
    sub rax, r8
    mov r8d, eax
    mov r9, r10
    call emit_tok
    jmp .Llex_loop

.Lnum_done:
    cmp byte ptr [rip + lx_num_ovf], 0
    je .Lnum_emit
    # Literal does not fit in 64 bits -> E0001
    push r8
    push r9
    mov edi, r15d
    mov esi, r9d
    mov edx, r14d
    sub edx, r8d
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_big_title]
    lea r9, [rip + .Lerr_big_cause]
    push 0
    push 0
    lea rax, [rip + .Lerr_big_help]
    push rax
    call diag_report_loc
    add rsp, 24
    pop r9
    pop r8
    xor r10d, r10d
.Lnum_emit:
    mov edi, TOK_INT
    mov esi, r15d
    mov edx, r9d
    lea rcx, [r12 + r8]
    mov r8d, r14d
    sub r8d, ecx            # careful: r8 was start pos, let's recompute cleanly
    mov r8, rcx
    sub r8, r12             # start pos
    mov rax, r14
    sub rax, r8             # len
    mov r8d, eax
    mov r9, r10             # int_val
    call emit_tok
    jmp .Llex_loop

# --- String Literals ---
.Llex_str:
    mov r8, r14             # start pos (at opening ")
    mov r9d, ebx            # start col
    inc r14
    inc ebx
.Lstr_loop:
    cmp r14, r13
    jae .Lstr_unterm
    movzx eax, byte ptr [r12 + r14]
    cmp al, 10                          # '\n'
    je .Lstr_unterm
    cmp al, 92                          # '\\'
    jne .Lstr_chk_end
    add r14, 2
    add ebx, 2
    jmp .Lstr_loop
.Lstr_chk_end:
    cmp al, '"'
    je .Lstr_closed
    inc r14
    inc ebx
    jmp .Lstr_loop
.Lstr_closed:
    inc r14
    inc ebx
    mov edi, TOK_STRING
    mov esi, r15d
    mov edx, r9d
    lea rcx, [r12 + r8]
    mov rax, r14
    sub rax, r8
    mov r8d, eax
    xor r9d, r9d
    call emit_tok
    jmp .Llex_loop

.Lstr_unterm:
    mov edi, r15d
    mov esi, r9d
    mov edx, 1
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_str_title]
    lea r9, [rip + .Lerr_str_cause]
    push 0
    push 0
    lea rax, [rip + .Lerr_str_help]
    push rax
    call diag_report_loc
    add rsp, 24
    jmp .Llex_eof

# --- Punctuation helpers ---
.Lp_lparen:  mov edi, TOK_LPAREN;   jmp .Lp_emit1
.Lp_rparen:  mov edi, TOK_RPAREN;   jmp .Lp_emit1
.Lp_lbrace:  mov edi, TOK_LBRACE;   jmp .Lp_emit1
.Lp_rbrace:  mov edi, TOK_RBRACE;   jmp .Lp_emit1
.Lp_lbrack:  mov edi, TOK_LBRACKET; jmp .Lp_emit1
.Lp_rbrack:  mov edi, TOK_RBRACKET; jmp .Lp_emit1
.Lp_semi:    mov edi, TOK_SEMI;     jmp .Lp_emit1
.Lp_colon:   mov edi, TOK_COLON;    jmp .Lp_emit1
.Lp_comma:   mov edi, TOK_COMMA;    jmp .Lp_emit1
.Lp_dot:
    lea rax, [r14 + 1]
    cmp rax, r13
    jae .Lp_is_dot
    cmp byte ptr [r12 + rax], '.'
    jne .Lp_is_dot
    lea rax, [r14 + 2]
    cmp rax, r13
    jae .Lp_is_dotdot
    cmp byte ptr [r12 + rax], '='
    jne .Lp_is_dotdot
    mov edi, TOK_DOTDOTEQ
    mov r8d, 3
    xor r9d, r9d
    call emit_tok
    add r14, 3
    add ebx, 3
    jmp .Llex_loop
.Lp_is_dotdot:
    mov edi, TOK_DOTDOT
    jmp .Lp_emit2
.Lp_is_dot:
    mov edi, TOK_DOT
    jmp .Lp_emit1
.Lp_at:      mov edi, TOK_AT;       jmp .Lp_emit1
.Lp_plus:
    PEEK 1
    cmp al, '+'; je .Lp_is_pp
    cmp al, '='; je .Lp_is_peq
    cmp al, '%'; je .Lp_is_pwrap
    cmp al, '|'; je .Lp_is_psat
    mov edi, TOK_PLUS
    jmp .Lp_emit1
.Lp_is_pp:
    mov edi, TOK_PLUSPLUS
    jmp .Lp_emit2
.Lp_is_peq:
    mov edi, TOK_PLUSEQ
    jmp .Lp_emit2
.Lp_is_pwrap:
    mov edi, TOK_PLUS_WRAP
    jmp .Lp_emit2
.Lp_is_psat:
    mov edi, TOK_PLUS_SAT
    jmp .Lp_emit2
.Lp_minus:
    PEEK 1
    cmp al, '-'; je .Lp_is_mm
    cmp al, '='; je .Lp_is_meq
    cmp al, '%'; je .Lp_is_mwrap
    cmp al, '|'; je .Lp_is_msat
    mov edi, TOK_MINUS
    jmp .Lp_emit1
.Lp_is_mm:
    mov edi, TOK_MINUSMINUS
    jmp .Lp_emit2
.Lp_is_meq:
    mov edi, TOK_MINUSEQ
    jmp .Lp_emit2
.Lp_is_mwrap:
    mov edi, TOK_MINUS_WRAP
    jmp .Lp_emit2
.Lp_is_msat:
    mov edi, TOK_MINUS_SAT
    jmp .Lp_emit2
.Lp_star:
    PEEK 1
    cmp al, '='; je .Lp_is_steq
    cmp al, '%'; je .Lp_is_swrap
    cmp al, '|'; je .Lp_is_ssat
    mov edi, TOK_STAR
    jmp .Lp_emit1
.Lp_is_steq:
    mov edi, TOK_STAREQ
    jmp .Lp_emit2
.Lp_is_swrap:
    mov edi, TOK_STAR_WRAP
    jmp .Lp_emit2
.Lp_is_ssat:
    mov edi, TOK_STAR_SAT
    jmp .Lp_emit2
.Lp_slash:
    PEEK 1
    cmp al, '='
    jne .Lp_is_slash
    mov edi, TOK_SLASHEQ
    jmp .Lp_emit2
.Lp_is_slash:
    mov edi, TOK_SLASH
    jmp .Lp_emit1
.Lp_percent:
    PEEK 1
    cmp al, '='
    jne .Lp_is_pct
    mov edi, TOK_PERCENTEQ
    jmp .Lp_emit2
.Lp_is_pct:
    mov edi, TOK_PERCENT
    jmp .Lp_emit1
.Lp_caret:
    PEEK 1
    cmp al, '='
    jne .Lp_is_caret
    mov edi, TOK_CARETEQ
    jmp .Lp_emit2
.Lp_is_caret:
    mov edi, TOK_CARET
    jmp .Lp_emit1
.Lp_tilde:
    mov edi, TOK_TILDE
    jmp .Lp_emit1

.Lp_emit3:
    mov r8d, 3
    xor r9d, r9d
    call emit_tok
    add r14, 3
    add ebx, 3
    jmp .Llex_loop

.Lp_emit1:
    mov r8d, 1
    xor r9d, r9d
    call emit_tok
    inc r14
    inc ebx
    jmp .Llex_loop

.Lp_emit2:
    mov r8d, 2
    xor r9d, r9d
    call emit_tok
    add r14, 2
    add ebx, 2
    jmp .Llex_loop

.Lp_eq_or_assign:
    lea rax, [r14 + 1]
    cmp rax, r13
    jae .Lp_is_assign
    cmp byte ptr [r12 + rax], '='
    jne .Lp_is_assign
    mov edi, TOK_EQ
    jmp .Lp_emit2
.Lp_is_assign:
    mov edi, TOK_ASSIGN
    jmp .Lp_emit1

.Lp_neq_or_bang:
    lea rax, [r14 + 1]
    cmp rax, r13
    jae .Lp_is_bang
    cmp byte ptr [r12 + rax], '='
    jne .Lp_is_bang
    mov edi, TOK_NEQ
    jmp .Lp_emit2
.Lp_is_bang:
    mov edi, TOK_BANG
    jmp .Lp_emit1

.Lp_le_or_lt:
    PEEK 1
    cmp al, '<'; je .Lp_is_shl
    cmp al, '='; je .Lp_is_le
    mov edi, TOK_LT
    jmp .Lp_emit1
.Lp_is_le:
    mov edi, TOK_LE
    jmp .Lp_emit2
.Lp_is_shl:
    PEEK 2
    cmp al, '='
    jne .Lp_is_shl2
    mov edi, TOK_SHLEQ
    jmp .Lp_emit3
.Lp_is_shl2:
    mov edi, TOK_SHL
    jmp .Lp_emit2

.Lp_ge_or_gt:
    PEEK 1
    cmp al, '>'; je .Lp_is_shr
    cmp al, '='; je .Lp_is_ge
    mov edi, TOK_GT
    jmp .Lp_emit1
.Lp_is_ge:
    mov edi, TOK_GE
    jmp .Lp_emit2
.Lp_is_shr:
    PEEK 2
    cmp al, '='
    jne .Lp_is_shr2
    mov edi, TOK_SHREQ
    jmp .Lp_emit3
.Lp_is_shr2:
    mov edi, TOK_SHR
    jmp .Lp_emit2

.Lp_and:
    PEEK 1
    cmp al, '&'; je .Lp_is_land
    cmp al, '='; je .Lp_is_ampeq
    mov edi, TOK_AMP
    jmp .Lp_emit1
.Lp_is_land:
    mov edi, TOK_AND
    jmp .Lp_emit2
.Lp_is_ampeq:
    mov edi, TOK_AMPEQ
    jmp .Lp_emit2

.Lp_or:
    PEEK 1
    cmp al, '|'; je .Lp_is_lor
    cmp al, '='; je .Lp_is_pipeeq
    mov edi, TOK_PIPE
    jmp .Lp_emit1
.Lp_is_lor:
    mov edi, TOK_OR
    jmp .Lp_emit2
.Lp_is_pipeeq:
    mov edi, TOK_PIPEEQ
    jmp .Lp_emit2

.Lp_question:
    PEEK 1
    cmp al, '?'
    je .Lp_is_qq
    mov edi, TOK_QUESTION
    jmp .Lp_emit1
.Lp_is_qq:
    mov edi, TOK_QQ
    jmp .Lp_emit2

.Lp_bad_op:
    mov edi, r15d
    mov esi, ebx
    mov edx, 1
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_lex_title]
    lea r9, [rip + .Lerr_lex_cause]
    push 0
    push 0
    lea rax, [rip + .Lerr_lex_help]
    push rax
    call diag_report_loc
    add rsp, 24
    inc r14
    inc ebx
    jmp .Llex_loop

.Llex_eof:
    mov edi, TOK_EOF
    mov esi, r15d
    mov edx, ebx
    lea rcx, [r12 + r14]
    xor r8d, r8d
    xor r9d, r9d
    call emit_tok

    cmp qword ptr [rip + g_err_count], 0
    jne .Llex_fail
    xor eax, eax
    jmp .Llex_ret
.Llex_fail:
    mov rax, -1
.Llex_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.p2align 3
.Lpow10_lo:
    .double 1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7
    .double 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15
.Lpow10_hi:
    .double 1e16, 1e32, 1e64, 1e128, 1e256
.Lpow10_300:
    .double 1e300
.Lkw_let:      .asciz "let"
.Lkw_const:    .asciz "const"
.Lkw_function: .asciz "function"
.Lkw_fn:       .asciz "fn"
.Lkw_readonly: .asciz "readonly"
.Lkw_return: .asciz "return"
.Lkw_if:     .asciz "if"
.Lkw_else:   .asciz "else"
.Lkw_while:  .asciz "while"
.Lkw_unsafe: .asciz "unsafe"
.Lkw_true:   .asciz "true"
.Lkw_false:  .asciz "false"
.Lkw_extern:   .asciz "extern"
.Lkw_export:   .asciz "export"
.Lkw_for:      .asciz "for"
.Lkw_break:    .asciz "break"
.Lkw_continue: .asciz "continue"
.Lkw_as:       .asciz "as"
.Lkw_import:   .asciz "import"
.Lkw_enum:     .asciz "enum"
.Lkw_switch:   .asciz "switch"
.Lkw_case:     .asciz "case"
.Lkw_default:  .asciz "default"
.Lkw_struct:   .asciz "struct"
.Lkw_null:     .asciz "null"
.Lkw_try:      .asciz "try"
.Lkw_catch:    .asciz "catch"
.Lerr_big_title: .asciz "integer literal is too large"
.Lerr_big_cause: .asciz "the literal does not fit in 64 bits (largest is u64.MAX = 18446744073709551615)"
.Lerr_big_help:  .asciz "use a smaller value"

.Lerr_lex_code:  .asciz "E0001"
.Lerr_lex_title: .asciz "unexpected character in source file"
.Lerr_lex_cause: .asciz "the lexer encountered a character that is not valid Luma syntax"
.Lerr_lex_help:  .asciz "remove or replace this character; check docs/ai/grammar.ebnf for valid tokens"
.Lerr_str_title: .asciz "unterminated string literal"
.Lerr_str_cause: .asciz "reached end of line or file before closing '\"'"
.Lerr_str_help:  .asciz "add a closing double quote '\"' to terminate the string"
