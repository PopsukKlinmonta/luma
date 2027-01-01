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

# Token classes with the high bit set can continue an identifier.
.equ LX_IDENT, 128
.equ LX_DIGIT, 129

SEC_BSS
lx_num_ovf:     .byte 0
.p2align 2
lx_tpl_depth:   .long 0
lx_tpl_braces:  .space 64   # 16 x u32 brace nesting count inside active ${...}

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

# lex_keyword(rdi=ptr, rsi=len) -> eax (O(1) length-dispatched packed-int lookup, 0 calls)
lex_keyword:
    cmp rsi, 2
    jb .Lkw_ident
    cmp rsi, 8
    ja .Lkw_ident
    cmp rsi, 4
    je .Lkw_len4
    jb .Lkw_len23
    cmp rsi, 6
    je .Lkw_len6
    jb .Lkw_len5
    cmp rsi, 7
    je .Lkw_len7
    # len == 8: function, readonly, continue
    mov ecx, dword ptr [rdi]
    mov edx, dword ptr [rdi + 4]
    cmp ecx, 0x636E7566         # "func"
    jne 1f
    cmp edx, 0x6E6F6974         # "tion"
    je .Lret_fn
    jmp .Lkw_ident
1:  cmp ecx, 0x64616572         # "read"
    jne 2f
    cmp edx, 0x796C6E6F         # "only"
    je .Lret_readonly
    jmp .Lkw_ident
2:  cmp ecx, 0x746E6F63         # "cont"
    jne .Lkw_ident
    cmp edx, 0x65756E69         # "inue"
    je .Lret_continue
    jmp .Lkw_ident

.Lkw_len23:
    cmp rsi, 2
    jne .Lkw_len3
    movzx ecx, word ptr [rdi]
    cmp ecx, 0x6669             # "if"
    je .Lret_if
    cmp ecx, 0x6E66             # "fn"
    je .Lret_fn
    cmp ecx, 0x7361             # "as"
    je .Lret_as
    jmp .Lkw_ident

.Lkw_len3:
    movzx ecx, word ptr [rdi]
    movzx edx, byte ptr [rdi + 2]
    shl edx, 16
    or ecx, edx
    cmp ecx, 0x0074656C         # "let"
    je .Lret_let
    cmp ecx, 0x00726F66         # "for"
    je .Lret_for
    cmp ecx, 0x00797274         # "try"
    je .Lret_try
    jmp .Lkw_ident

.Lkw_len4:
    mov ecx, dword ptr [rdi]
    cmp ecx, 0x65736C65         # "else"
    je .Lret_else
    cmp ecx, 0x65757274         # "true"
    je .Lret_true
    cmp ecx, 0x6C6C756E         # "null"
    je .Lret_null
    cmp ecx, 0x65736163         # "case"
    je .Lret_case
    cmp ecx, 0x6D756E65         # "enum"
    je .Lret_enum
    jmp .Lkw_ident

.Lkw_len5:
    mov ecx, dword ptr [rdi]
    movzx edx, byte ptr [rdi + 4]
    cmp ecx, 0x736E6F63         # "cons"
    jne 1f
    cmp edx, 't'
    je .Lret_const
    jmp .Lkw_ident
1:  cmp ecx, 0x6C696877         # "whil"
    jne 2f
    cmp edx, 'e'
    je .Lret_while
    jmp .Lkw_ident
2:  cmp ecx, 0x736C6166         # "fals"
    jne 3f
    cmp edx, 'e'
    je .Lret_false
    jmp .Lkw_ident
3:  cmp ecx, 0x61657262         # "brea"
    jne 4f
    cmp edx, 'k'
    je .Lret_break
    jmp .Lkw_ident
4:  cmp ecx, 0x63746163         # "catc"
    jne .Lkw_ident
    cmp edx, 'h'
    je .Lret_catch
    jmp .Lkw_ident

.Lkw_len6:
    mov ecx, dword ptr [rdi]
    movzx edx, word ptr [rdi + 4]
    cmp ecx, 0x75746572         # "retu"
    jne 1f
    cmp edx, 0x6E72             # "rn"
    je .Lret_return
    jmp .Lkw_ident
1:  cmp ecx, 0x61736E75         # "unsa"
    jne 2f
    cmp edx, 0x6566             # "fe"
    je .Lret_unsafe
    jmp .Lkw_ident
2:  cmp ecx, 0x6F706D69         # "impo"
    jne 3f
    cmp edx, 0x7472             # "rt"
    je .Lret_import
    jmp .Lkw_ident
3:  cmp ecx, 0x75727473         # "stru"
    jne 4f
    cmp edx, 0x7463             # "ct"
    je .Lret_struct
    jmp .Lkw_ident
4:  cmp ecx, 0x6F707865         # "expo"
    jne 5f
    cmp edx, 0x7472             # "rt"
    je .Lret_export
    jmp .Lkw_ident
5:  cmp ecx, 0x65747865         # "exte"
    jne 6f
    cmp edx, 0x6E72             # "rn"
    je .Lret_extern
    jmp .Lkw_ident
6:  cmp ecx, 0x74697773         # "swit"
    jne .Lkw_ident
    cmp edx, 0x6863             # "ch"
    je .Lret_switch
    jmp .Lkw_ident

.Lkw_len7:
    cmp dword ptr [rdi], 0x61666564     # "defa"
    jne .Lkw_ident
    cmp word ptr [rdi + 4], 0x6C75      # "ul"
    jne .Lkw_ident
    cmp byte ptr [rdi + 6], 't'
    je .Lret_default
.Lkw_ident:
    mov eax, TOK_IDENT
    ret
.Lret_null:     mov eax, TOK_NULL;     ret
.Lret_match:    mov eax, TOK_MATCH;    ret
.Lret_async:    mov eax, TOK_ASYNC;    ret
.Lret_await:    mov eax, TOK_AWAIT;    ret
.Lret_try:      mov eax, TOK_TRY;      ret
.Lret_catch:    mov eax, TOK_CATCH;    ret
.Lret_enum:     mov eax, TOK_ENUM;     ret
.Lret_switch:   mov eax, TOK_SWITCH;   ret
.Lret_case:     mov eax, TOK_CASE;     ret
.Lret_default:  mov eax, TOK_DEFAULT;  ret
.Lret_struct:   mov eax, TOK_STRUCT;   ret
.Lret_let:      mov eax, TOK_LET;      ret
.Lret_const:    mov eax, TOK_CONST;    ret
.Lret_fn:       mov eax, TOK_FN;       ret
.Lret_readonly: mov eax, TOK_READONLY; ret
.Lret_return:   mov eax, TOK_RETURN;   ret
.Lret_if:       mov eax, TOK_IF;       ret
.Lret_else:     mov eax, TOK_ELSE;     ret
.Lret_while:    mov eax, TOK_WHILE;    ret
.Lret_unsafe:   mov eax, TOK_UNSAFE;   ret
.Lret_true:     mov eax, TOK_TRUE;     ret
.Lret_false:    mov eax, TOK_FALSE;    ret
.Lret_extern:   mov eax, TOK_EXTERN;   ret
.Lret_export:   mov eax, TOK_EXPORT;   ret
.Lret_for:      mov eax, TOK_FOR;      ret
.Lret_break:    mov eax, TOK_BREAK;    ret
.Lret_continue: mov eax, TOK_CONTINUE; ret
.Lret_as:       mov eax, TOK_AS;       ret
.Lret_import:   mov eax, TOK_IMPORT;   ret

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
    mov dword ptr [rip + lx_tpl_depth], 0

.Llex_loop:
    cmp r14, r13
    jae .Llex_eof

    movzx eax, byte ptr [r12 + r14]

    cmp al, ' '
    je .Lws_space

    # Most tokens need no lookahead to identify the token class.
    lea r10, [rip + .Llex_class]
    movzx edi, byte ptr [r10 + rax]
    cmp edi, LX_IDENT
    je .Llex_ident
    ja .Llex_num
    lea rcx, [r12 + r14]
    mov esi, r15d
    mov edx, ebx
    test edi, edi
    jnz .Lp_emit1
    cmp al, 9                           # '\t'
    je .Lws_space
    cmp al, 13                          # '\r'
    je .Lws_space
    cmp al, 10                          # '\n'
    je .Lws_nl

    # Comments: // or /*
    cmp al, '/'
    jne .Lnot_comment
    lea r11, [r14 + 1]
    cmp r11, r13
    jae .Lnot_comment
    cmp byte ptr [r12 + r11], '/'
    je .Lline_comment
    cmp byte ptr [r12 + r11], '*'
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
    mov r8d, r15d                       # keep the location of /*
    mov r9d, ebx
    add r14, 2
    add ebx, 2
.Lbc_loop:
    cmp r14, r13
    jae .Lbc_unclosed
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
    jae .Lbc_unclosed
    cmp byte ptr [r12 + rcx], '/'
    jne .Lbc_next
    add r14, 2
    add ebx, 2
    jmp .Llex_loop
.Lbc_next:
    inc r14
    inc ebx
    jmp .Lbc_loop

.Lbc_unclosed:
    mov edi, r8d
    mov esi, r9d
    mov edx, 2
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_comment_title]
    lea r9, [rip + .Lerr_comment_cause]
    push 0
    push 0
    lea rax, [rip + .Lerr_comment_help]
    push rax
    call diag_report_loc
    add rsp, 24
    jmp .Llex_fail

.Lnot_comment:
    cmp al, '"'
    je .Llex_str
    cmp al, '`'
    je .Llex_tpl_start

    # Punctuation & operators
    cmp al, '{'; je .Lp_lbrace
    cmp al, '}'; je .Lp_rbrace
    cmp al, '.'; je .Lp_dot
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
    inc r14
    inc ebx
    cmp r14, r13
    jae .Lid_done
    movzx eax, byte ptr [r12 + r14]
    test byte ptr [r10 + rax], LX_IDENT
    jnz .Lid_loop
.Lid_done:
    lea rdi, [r12 + r8]
    mov rsi, r14
    sub rsi, r8
    call lex_keyword        # preserves r8, r9, r12..r15, rbx, rdi, rsi
    mov rcx, rdi            # ptr
    mov r8d, esi            # len
    mov edx, r9d            # start col
    mov edi, eax            # kind
    mov esi, r15d           # line
    xor r9d, r9d
    call emit_tok
    jmp .Llex_loop

# --- Integer literals (decimal, hexadecimal, binary and octal) ---
.Llex_num:
    mov r8, r14             # start pos
    mov r9d, ebx            # start col
    xor r10d, r10d          # accumulator
    mov byte ptr [rip + lx_num_ovf], 0

    # Prefix letters are case insensitive. Leading zero alone stays decimal.
    cmp byte ptr [r12 + r14], '0'
    jne .Lnum_dec
    lea rax, [r14 + 1]
    cmp rax, r13
    jae .Lnum_dec
    movzx eax, byte ptr [r12 + rax]
    or eax, 32
    mov ecx, 16
    cmp al, 'x'
    je .Lnum_base_start
    mov ecx, 2
    cmp al, 'b'
    je .Lnum_base_start
    mov ecx, 8
    cmp al, 'o'
    jne .Lnum_dec

.Lnum_base_start:
    add r14, 2
    add ebx, 2
    xor esi, esi            # requires a digit after the prefix or separator
.Lnum_base_loop:
    cmp r14, r13
    jae .Lnum_base_done
    movzx eax, byte ptr [r12 + r14]
    cmp al, '_'
    je .Lnum_base_sep
    cmp al, '0'
    jb .Lnum_base_done
    cmp al, '9'
    jbe .Lnum_base_digit
    or eax, 32
    cmp al, 'a'
    jb .Lnum_base_done
    cmp al, 'z'
    ja .Lnum_base_done
    sub eax, 'a' - 10
    jmp .Lnum_base_acc
.Lnum_base_digit:
    sub eax, '0'
.Lnum_base_acc:
    cmp eax, ecx
    jae .Lnum_base_bad
    mov esi, 1
    mov r11, rax
    mov rax, r10
    mul rcx
    jc .Lnum_base_big
    # The base is a power of two, so a valid digit fits the low bits.
    or rax, r11
    mov r10, rax
.Lnum_base_next:
    inc r14
    inc ebx
    jmp .Lnum_base_loop
.Lnum_base_sep:
    cmp ecx, 16             # preserve legacy hexadecimal separators
    je .Lnum_base_next
    test esi, esi
    jz .Lnum_base_bad
    xor esi, esi
    jmp .Lnum_base_next
.Lnum_base_done:
    test esi, esi
    jnz .Lnum_emit
.Lnum_base_bad:
    lea r10, [rip + .Lerr_base_title]
    lea r11, [rip + .Lerr_base_cause]
    lea rax, [rip + .Lerr_base_help]
    jmp .Lnum_bad_tail
.Lnum_base_big:
    lea r10, [rip + .Lerr_big_title]
    lea r11, [rip + .Lerr_big_cause]
    lea rax, [rip + .Lerr_big_help]
.Lnum_bad_tail:
    # Underline the complete token and resume at the next delimiter.
    lea rcx, [rip + .Llex_class]
.Lnum_bad_next:
    cmp r14, r13
    jae .Lnum_error
    movzx edx, byte ptr [r12 + r14]
    test byte ptr [rcx + rdx], LX_IDENT
    jz .Lnum_error
    inc r14
    inc ebx
    jmp .Lnum_bad_next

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
    jmp .Lnum_base_big
.Lnum_error:
    push r8
    push r9
    mov edi, r15d
    mov esi, r9d
    mov edx, r14d
    sub edx, r8d
    lea rcx, [rip + .Lerr_lex_code]
    mov r8, r10
    mov r9, r11
    push 0
    push 0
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

# --- Template Strings (`...${expr}...`) ---
.Llex_tpl_start:
    mov r8, r14             # start pos (at opening `)
    mov r9d, ebx            # start col
    mov r10d, r15d          # start line
    xor r11d, r11d          # is_cont = 0 (head/plain)
    inc r14
    inc ebx
    jmp .Ltpl_scan
.Llex_tpl_cont:
    mov r8, r14             # start pos (at closing } of ${...})
    mov r9d, ebx            # start col
    mov r10d, r15d          # start line
    mov r11d, 1             # is_cont = 1 (mid/tail)
    inc r14
    inc ebx
.Ltpl_scan:
    cmp r14, r13
    jae .Lstr_unterm
    movzx eax, byte ptr [r12 + r14]
    cmp al, 10                          # '\n' allowed inside backtick strings
    jne 1f
    inc r14
    inc r15d
    mov ebx, 1
    jmp .Ltpl_scan
1:  cmp al, 92                          # '\\'
    jne 2f
    lea rcx, [r14 + 1]
    cmp rcx, r13
    jae .Lstr_unterm
    cmp byte ptr [r12 + rcx], 10
    jne 11f
    add r14, 2
    inc r15d
    mov ebx, 1
    jmp .Ltpl_scan
11: add r14, 2
    add ebx, 2
    jmp .Ltpl_scan
2:  cmp al, '`'
    je .Ltpl_close
    cmp al, '$'
    jne 3f
    lea rcx, [r14 + 1]
    cmp rcx, r13
    jae 3f
    cmp byte ptr [r12 + rcx], '{'
    je .Ltpl_interp
3:  inc r14
    inc ebx
    jmp .Ltpl_scan
.Ltpl_interp:
    add r14, 2
    add ebx, 2
    mov edi, TOK_TPL_HEAD
    test r11d, r11d
    jz 4f
    mov edi, TOK_TPL_MID
    jmp 5f
4:  mov eax, dword ptr [rip + lx_tpl_depth]
    cmp eax, 16
    jae .Lstr_unterm
    lea rcx, [rip + lx_tpl_braces]
    mov dword ptr [rcx + rax * 4], 0
    inc eax
    mov dword ptr [rip + lx_tpl_depth], eax
5:  mov esi, r10d
    mov edx, r9d
    lea rcx, [r12 + r8]
    mov rax, r14
    sub rax, r8
    mov r8d, eax
    xor r9d, r9d
    call emit_tok
    jmp .Llex_loop
.Ltpl_close:
    inc r14
    inc ebx
    mov edi, TOK_TPL_STR
    test r11d, r11d
    jz 6f
    mov edi, TOK_TPL_TAIL
    dec dword ptr [rip + lx_tpl_depth]
6:  mov esi, r10d
    mov edx, r9d
    lea rcx, [r12 + r8]
    mov rax, r14
    sub rax, r8
    mov r8d, eax
    xor r9d, r9d
    call emit_tok
    jmp .Llex_loop

# --- Punctuation helpers ---
.Lp_lbrace:
    mov eax, dword ptr [rip + lx_tpl_depth]
    test eax, eax
    jz 1f
    lea r8, [rip + lx_tpl_braces]
    inc dword ptr [r8 + rax * 4 - 4]
1:  mov edi, TOK_LBRACE;   jmp .Lp_emit1
.Lp_rbrace:
    mov eax, dword ptr [rip + lx_tpl_depth]
    test eax, eax
    jz 1f
    lea r8, [rip + lx_tpl_braces]
    mov r9d, dword ptr [r8 + rax * 4 - 4]
    test r9d, r9d
    jz .Llex_tpl_cont
    dec r9d
    mov dword ptr [r8 + rax * 4 - 4], r9d
1:  mov edi, TOK_RBRACE;   jmp .Lp_emit1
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
    PEEK 1
    cmp al, '='; je .Lp_is_eq
    cmp al, '>'; je .Lp_is_fat_arrow
    mov edi, TOK_ASSIGN
    jmp .Lp_emit1
.Lp_is_eq:
    mov edi, TOK_EQ
    jmp .Lp_emit2
.Lp_is_fat_arrow:
    mov edi, TOK_FAT_ARROW
    jmp .Lp_emit2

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
    cmp al, '>'; je .Lp_is_pipegt
    mov edi, TOK_PIPE
    jmp .Lp_emit1
.Lp_is_lor:
    mov edi, TOK_OR
    jmp .Lp_emit2
.Lp_is_pipeeq:
    mov edi, TOK_PIPEEQ
    jmp .Lp_emit2
.Lp_is_pipegt:
    mov edi, TOK_PIPE_GT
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
# A nonzero value below LX_IDENT is a single-byte token. Zero leaves
# comments, operators, strings and braces to their normal handlers.
.Llex_class:
    .fill 40, 1, 0
    .byte TOK_LPAREN, TOK_RPAREN, 0, 0, TOK_COMMA, 0, 0, 0  # 40..47
    .fill 10, 1, LX_DIGIT                                     # 0..9
    .byte TOK_COLON, TOK_SEMI, 0, 0, 0, 0, TOK_AT           # 58..64
    .fill 26, 1, LX_IDENT                                     # A..Z
    .byte TOK_LBRACKET, 0, TOK_RBRACKET, 0, LX_IDENT, 0      # 91..96
    .fill 26, 1, LX_IDENT                                     # a..z
    .byte 0, 0, 0, TOK_TILDE                                 # 123..126
    .fill 129, 1, 0
.Lerr_base_title: .asciz "invalid prefixed integer literal"
.Lerr_base_cause: .asciz "missing digit, invalid digit or misplaced separator"
.Lerr_base_help:  .asciz "use 0b1010, 0o755 or 0xFF with optional underscores between digits"

.Lerr_big_title: .asciz "integer literal is too large"
.Lerr_big_cause: .asciz "the literal does not fit in 64 bits (largest is u64.MAX = 18446744073709551615)"
.Lerr_big_help:  .asciz "use a smaller value"

.Lerr_lex_code:  .asciz "E0001"
.Lerr_lex_title: .asciz "unexpected character in source file"
.Lerr_lex_cause: .asciz "the lexer encountered a character that is not valid Luma syntax"
.Lerr_lex_help:  .asciz "remove or replace this character; check docs/ai/grammar.ebnf for valid tokens"
.Lerr_comment_title: .asciz "unterminated block comment"
.Lerr_comment_cause: .asciz "reached end of file before the end of the comment"
.Lerr_comment_help:  .asciz "close the comment with '*/'"
.Lerr_str_title: .asciz "unterminated string literal"
.Lerr_str_cause: .asciz "reached end of line or file before closing '\"'"
.Lerr_str_help:  .asciz "add a closing double quote '\"' to terminate the string"
