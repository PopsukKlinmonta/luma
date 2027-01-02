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
lx_tpl_lines:   .space 64   # 16 x u32 opening backtick line for each active template
lx_tpl_cols:    .space 64   # 16 x u32 opening backtick col for each active template

SEC_TEXT

# emit_tok(edi=kind, esi=line, edx=col, rcx=ptr, r8d=len, r9=ival)
emit_tok:
    mov rax, qword ptr [rip + g_tok_count]
    mov r10, rax
    inc r10
    cmp r10, TOK_MAX - 1024                 # the later passes add names of their own
    ja 1f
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
1:  jmp fatal_too_large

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

    # Skip optional UTF-8 BOM (EF BB BF) at byte offset 0, keeping line 1, col 1.
    cmp r13, 3
    jb .Llex_loop
    movzx eax, byte ptr [r12]
    cmp eax, 0xEF
    jne .Llex_loop
    movzx eax, byte ptr [r12 + 1]
    cmp eax, 0xBB
    jne .Llex_loop
    movzx eax, byte ptr [r12 + 2]
    cmp eax, 0xBF
    jne .Llex_loop
    mov r14d, 3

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
    push r15
    push rbx
    add r14, 2
    add ebx, 2
.Lbc_loop:
    cmp r14, r13
    jae .Lbc_unterm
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
    jae .Lbc_unterm
    cmp byte ptr [r12 + rcx], '/'
    jne .Lbc_next
    add rsp, 16
    add r14, 2
    add ebx, 2
    jmp .Llex_loop
.Lbc_next:
    inc r14
    inc ebx
    jmp .Lbc_loop
.Lbc_unterm:
    pop rsi                             # saved col
    pop rdi                             # saved line
    mov edx, 2
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_bc_title]
    lea r9, [rip + .Lerr_bc_cause]
    push 0
    push 0
    lea rax, [rip + .Lerr_bc_help]
    push rax
    call diag_report_loc
    add rsp, 24
    jmp .Llex_eof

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

    # Unknown character -> E0001 (group a run of non-ASCII bytes into one error)
    mov r8, r14             # start pos
    mov r9d, ebx            # start col
    inc r14
    inc ebx
    cmp eax, 0x80
    jb .Lunk_report
.Lunk_nonascii:
    cmp r14, r13
    jae .Lunk_report
    movzx eax, byte ptr [r12 + r14]
    cmp eax, 0x80
    jb .Lunk_report
    inc r14
    inc ebx
    jmp .Lunk_nonascii
.Lunk_report:
    mov edi, r15d
    mov esi, r9d
    mov rdx, r14
    sub rdx, r8
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_lex_title]
    lea r9, [rip + .Lerr_lex_cause]
    push 0                  # def_tok = 0
    push 0                  # used_fn_tok = 0
    lea rax, [rip + .Lerr_lex_help]
    push rax
    call diag_report_loc
    add rsp, 24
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
    xor r9d, r9d            # exp_val = 0 (for fast-path clamp check when no 'e'/'E')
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
    xor edx, edx            # has_exp_digit = 0
    cmp r14, r13
    jae .Lnf_exp_bad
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
    mov edx, 1              # saw at least one exponent digit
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
    test edx, edx
    jz .Lnf_exp_bad
    test r8d, r8d
    jz 1f
    sub rcx, r9
    jmp .Lnf_exp_done
1:  add rcx, r9
    jmp .Lnf_exp_done
.Lnf_exp_bad:
    pop r9                  # start col
    pop r8                  # start pos
    lea r10, [rip + .Lerr_exp_title]
    lea r11, [rip + .Lerr_exp_cause]
    lea rax, [rip + .Lerr_exp_help]
    jmp .Lnum_bad_tail

.Lnf_exp_done:
    # Fast path (Clinger): <= 15 sig digits & -15 <= e10 <= 15 & no clamped exp -> single exact op!
    test r10, r10
    jz .Lnf_zero
    cmp r11d, 15
    ja .Lnf_exact
    cmp r9d, 500
    jae .Lnf_exact
    cmp rcx, 15
    jg .Lnf_exact
    cmp rcx, -15
    jl .Lnf_exact
    cvtsi2sd xmm0, r10
    test rcx, rcx
    jz .Lnf_pack
    js .Lnf_fast_neg
    lea r8, [rip + .Lpow10_lo]
    mulsd xmm0, qword ptr [r8 + rcx * 8]
    jmp .Lnf_pack
.Lnf_fast_neg:
    neg rcx
    lea r8, [rip + .Lpow10_lo]
    divsd xmm0, qword ptr [r8 + rcx * 8]
    jmp .Lnf_pack
.Lnf_zero:
    xor r10d, r10d
    jmp .Lnf_pack_bits
.Lnf_exact:
    mov rax, qword ptr [rsp + 8]    # start pos
    lea rdi, [r12 + rax]
    mov rsi, r14
    sub rsi, rax
    call lex_parse_f64_exact
    mov r10, rax
    movabs rcx, 0x7FF0000000000000
    cmp r10, rcx
    jne .Lnf_pack_bits
    mov r8, qword ptr [rsp + 8]     # start pos
    mov r9, qword ptr [rsp + 0]     # start col
    mov edi, r15d
    mov esi, r9d
    mov rdx, r14
    sub rdx, r8
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_fbig_title]
    lea r9, [rip + .Lerr_fbig_cause]
    push 0
    push 0
    lea rax, [rip + .Lerr_fbig_help]
    push rax
    call diag_report_loc
    add rsp, 24
    xor r10d, r10d
    jmp .Lnf_pack_bits
.Lnf_pack:
    movq r10, xmm0
.Lnf_pack_bits:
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
    mov r10d, r15d          # start line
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
    lea rcx, [r14 + 1]
    cmp rcx, r13
    jae .Lstr_unterm
    cmp byte ptr [r12 + rcx], 10        # escaped newline
    jne 11f
    add r14, 2
    inc r15d
    mov ebx, 1
    jmp .Lstr_loop
11: add r14, 2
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
    mov esi, r10d
    mov edx, r9d
    lea rcx, [r12 + r8]
    mov rax, r14
    sub rax, r8
    mov r8d, eax
    xor r9d, r9d
    call emit_tok
    jmp .Llex_loop

.Lstr_unterm:
    mov edi, r10d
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
    jae .Ltpl_unterm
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
    jae .Ltpl_unterm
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
    jae .Ltpl_too_deep
    lea rcx, [rip + lx_tpl_braces]
    mov dword ptr [rcx + rax * 4], 0
    lea rcx, [rip + lx_tpl_lines]
    mov dword ptr [rcx + rax * 4], r10d
    lea rcx, [rip + lx_tpl_cols]
    mov dword ptr [rcx + rax * 4], r9d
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
.Ltpl_unterm:
    mov edi, r10d
    mov esi, r9d
    test r11d, r11d
    jz 1f
    mov eax, dword ptr [rip + lx_tpl_depth]
    test eax, eax
    jz 1f
    dec eax
    lea rcx, [rip + lx_tpl_lines]
    mov edi, dword ptr [rcx + rax * 4]
    lea rcx, [rip + lx_tpl_cols]
    mov esi, dword ptr [rcx + rax * 4]
1:  mov edx, 1
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_tpl_title]
    lea r9, [rip + .Lerr_tpl_cause]
    push 0
    push 0
    lea rax, [rip + .Lerr_tpl_help]
    push rax
    call diag_report_loc
    add rsp, 24
    jmp .Llex_eof
.Ltpl_too_deep:
    mov edi, r10d
    mov esi, r9d
    mov edx, 1
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_tpl_deep_title]
    lea r9, [rip + .Lerr_tpl_deep_cause]
    push 0
    push 0
    lea rax, [rip + .Lerr_tpl_deep_help]
    push rax
    call diag_report_loc
    add rsp, 24
    jmp .Llex_eof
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
    jmp .Lp_emit3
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

.Llex_eof:
    mov eax, dword ptr [rip + lx_tpl_depth]
    test eax, eax
    jz .Llex_eof_emit
    dec eax
    mov dword ptr [rip + lx_tpl_depth], 0
    lea rcx, [rip + lx_tpl_lines]
    mov edi, dword ptr [rcx + rax * 4]
    lea rcx, [rip + lx_tpl_cols]
    mov esi, dword ptr [rcx + rax * 4]
    mov edx, 1
    lea rcx, [rip + .Lerr_lex_code]
    lea r8, [rip + .Lerr_tpl_title]
    lea r9, [rip + .Lerr_tpl_cause]
    push 0
    push 0
    lea rax, [rip + .Lerr_tpl_help]
    push rax
    call diag_report_loc
    add rsp, 24
.Llex_eof_emit:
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

# ============================================================================
# Exact IEEE-754 Round-to-Nearest-Even Decimal-to-f64 Converter (#121)
# lex_parse_f64_exact(rdi=src_ptr, rsi=len) -> rax=ieee754_u64_bits
# Uses two 128-limb (4096-bit) stack big-ints N and M (zero heap, zero tables).
# ============================================================================
# Helper: .Lbf_mul_add(rdi=arr, rsi=len, rdx=mul_u32, rcx=add_u32) -> rax=new_len
.Lbf_mul_add:
    xor r8d, r8d                    # i = 0
    mov r9, rcx                     # carry = add_u32
1:  cmp r8, rsi
    jae 2f
    mov eax, dword ptr [rdi + r8 * 4]
    imul rax, rdx
    add rax, r9
    mov dword ptr [rdi + r8 * 4], eax
    shr rax, 32
    mov r9, rax
    inc r8
    jmp 1b
2:  test r9, r9
    jz 3f
    cmp rsi, 128
    jae 3f
    mov dword ptr [rdi + rsi * 4], r9d
    inc rsi
3:  mov rax, rsi
    ret

# Helper: .Lbf_shl(rdi=arr, rsi=len, rdx=bits) -> rax=new_len
.Lbf_shl:
    test rsi, rsi
    jz 9f
    test rdx, rdx
    jz 9f
    mov r8, rdx
    shr r8, 5                       # word_shift
    and edx, 31                     # bit_shift (0..31)
    test r8, r8
    jz 3f
    mov r9, rsi
    dec r9                          # i = len - 1
1:  mov r10, r9
    add r10, r8
    cmp r10, 128
    jae 2f
    mov eax, dword ptr [rdi + r9 * 4]
    mov dword ptr [rdi + r10 * 4], eax
2:  dec r9
    jns 1b
    xor r9d, r9d
21: cmp r9, r8
    jae 22f
    cmp r9, 128
    jae 22f
    mov dword ptr [rdi + r9 * 4], 0
    inc r9
    jmp 21b
22: add rsi, r8
    cmp rsi, 128
    jbe 3f
    mov rsi, 128
3:  test edx, edx
    jz 9f
    xor r8d, r8d                    # i = 0
    xor r9d, r9d                    # carry = 0
    mov ecx, edx
4:  cmp r8, rsi
    jae 5f
    mov eax, dword ptr [rdi + r8 * 4]
    shl rax, cl
    or rax, r9
    mov dword ptr [rdi + r8 * 4], eax
    shr rax, 32
    mov r9, rax
    inc r8
    jmp 4b
5:  test r9, r9
    jz 9f
    cmp rsi, 128
    jae 9f
    mov dword ptr [rdi + rsi * 4], r9d
    inc rsi
9:  mov rax, rsi
    ret

# Helper: .Lbf_cmp(rdi=A, rsi=alen, rdx=B, rcx=blen) -> eax (-1, 0, +1)
.Lbf_cmp:
    cmp rsi, rcx
    ja 1f
    jb 2f
    test rsi, rsi
    jz 3f
    mov r8, rsi
    dec r8
4:  mov eax, dword ptr [rdi + r8 * 4]
    mov r9d, dword ptr [rdx + r8 * 4]
    cmp eax, r9d
    ja 1f
    jb 2f
    dec r8
    jns 4b
3:  xor eax, eax
    ret
1:  mov eax, 1
    ret
2:  mov eax, -1
    ret

# Helper: .Lbf_cmp_2n_m(rdi=N, rsi=nlen, rdx=M, rcx=mlen) -> eax (-1, 0, +1) for (2*N) vs M
.Lbf_cmp_2n_m:
    mov r8, rsi                     # nlen2 = nlen
    test rsi, rsi
    jz 10f
    mov eax, dword ptr [rdi + rsi * 4 - 4]
    shr eax, 31
    add r8, rax
10: cmp r8, rcx
    ja 1f
    jb 2f
    test rcx, rcx
    jz 3f
    mov r9, rcx
    dec r9                          # i = mlen - 1
4:  xor eax, eax
    cmp r9, rsi
    jae 5f
    mov eax, dword ptr [rdi + r9 * 4]
    shl eax, 1
5:  test r9, r9
    jz 6f
    mov r10d, dword ptr [rdi + r9 * 4 - 4]
    shr r10d, 31
    or eax, r10d
6:  mov r11d, dword ptr [rdx + r9 * 4]
    cmp eax, r11d
    ja 1f
    jb 2f
    dec r9
    jns 4b
3:  xor eax, eax
    ret
1:  mov eax, 1
    ret
2:  mov eax, -1
    ret

# Helper: .Lbf_sub(rdi=A, rsi=alen, rdx=B, rcx=blen) -> rax=new_alen (assumes A >= B)
.Lbf_sub:
    xor r8d, r8d                    # i = 0
    xor r9d, r9d                    # borrow = 0
1:  cmp r8, rsi
    jae 3f
    mov eax, dword ptr [rdi + r8 * 4]
    xor r10d, r10d
    cmp r8, rcx
    jae 2f
    mov r10d, dword ptr [rdx + r8 * 4]
2:  sub rax, r10
    sub rax, r9
    mov dword ptr [rdi + r8 * 4], eax
    shr rax, 63
    mov r9, rax
    inc r8
    jmp 1b
3:  test rsi, rsi
    jz 4f
    cmp dword ptr [rdi + rsi * 4 - 4], 0
    jne 4f
    dec rsi
    jmp 3b
4:  mov rax, rsi
    ret

# Helper: .Lbf_bitlen(rdi=A, rsi=alen) -> rax=bitlen
.Lbf_bitlen:
    test rsi, rsi
    jz 1f
    mov eax, dword ptr [rdi + rsi * 4 - 4]
    bsr eax, eax
    inc eax
    lea rcx, [rsi - 1]
    shl rcx, 5
    add rax, rcx
    ret
1:  xor eax, eax
    ret

# Helper: .Lbf_mul_pow10(rdi=arr, rsi=len, rdx=exp>=0) -> rax=new_len
.Lbf_mul_pow10:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov rbx, rsi
    mov r13, rdx
1:  cmp r13, 9
    jb 2f
    mov rdi, r12
    mov rsi, rbx
    mov edx, 1000000000
    xor ecx, ecx
    call .Lbf_mul_add
    mov rbx, rax
    sub r13, 9
    jmp 1b
2:  test r13, r13
    jz 3f
    mov rdi, r12
    mov rsi, rbx
    mov edx, 10
    xor ecx, ecx
    call .Lbf_mul_add
    mov rbx, rax
    dec r13
    jmp 2b
3:  mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

lex_parse_f64_exact:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 1080                   # [rbp-552..-41]=N[128], [rbp-1064..-553]=M[128], locals at [rbp-1080..-1065]
    # [rbp-1072] = nlen, [rbp-1080] = mlen, [rbp-1088] = e2_hi (make rsp 16B aligned: 5*8 + 1096 = 1136)
    sub rsp, 16
    mov r12, rdi                    # src ptr
    mov r13, rsi                    # len
    xor ebx, ebx                    # idx = 0
    xor r14d, r14d                  # sig_count = 0
    xor r15d, r15d                  # e10 = 0 (signed)
    mov qword ptr [rbp - 1072], 0   # nlen = 0
    mov dword ptr [rbp - 1092], 0   # in_frac = 0
    mov dword ptr [rbp - 1096], 0   # trunc_sticky = 0

.Lfe_scan:
    cmp rbx, r13
    jae .Lfe_after_exp
    movzx eax, byte ptr [r12 + rbx]
    cmp al, '_'
    je .Lfe_scan_nx
    cmp al, '.'
    jne 1f
    mov dword ptr [rbp - 1092], 1
    jmp .Lfe_scan_nx
1:  cmp al, 'e'
    je .Lfe_exp
    cmp al, 'E'
    je .Lfe_exp
    cmp al, '0'
    jb .Lfe_after_exp
    cmp al, '9'
    ja .Lfe_after_exp
    sub eax, '0'
    test r14d, r14d
    jnz 2f
    test eax, eax
    jnz 2f
    # Leading zero
    cmp dword ptr [rbp - 1092], 0
    je .Lfe_scan_nx
    dec r15
    jmp .Lfe_scan_nx
2:  cmp r14d, 768
    jae 3f
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    mov edx, 10
    mov ecx, eax
    call .Lbf_mul_add
    mov qword ptr [rbp - 1072], rax
    inc r14d
    cmp dword ptr [rbp - 1092], 0
    je .Lfe_scan_nx
    dec r15
    jmp .Lfe_scan_nx
3:  cmp dword ptr [rbp - 1092], 0
    jne 4f
    inc r15
4:  test eax, eax
    jz .Lfe_scan_nx
    mov dword ptr [rbp - 1096], 1
.Lfe_scan_nx:
    inc rbx
    jmp .Lfe_scan

.Lfe_exp:
    inc rbx
    xor ecx, ecx                    # exp_neg
    xor edx, edx                    # exp_mag
    cmp rbx, r13
    jae .Lfe_after_exp
    movzx eax, byte ptr [r12 + rbx]
    cmp al, '+'
    je 1f
    cmp al, '-'
    jne 2f
    mov ecx, 1
1:  inc rbx
2:  cmp rbx, r13
    jae 3f
    movzx eax, byte ptr [r12 + rbx]
    cmp al, '_'
    je 21f
    cmp al, '0'
    jb 3f
    cmp al, '9'
    ja 3f
    sub eax, '0'
    cmp edx, 100000
    jae 21f
    imul edx, edx, 10
    add edx, eax
21: inc rbx
    jmp 2b
3:  test ecx, ecx
    jz 4f
    sub r15, rdx
    jmp .Lfe_after_exp
4:  add r15, rdx

.Lfe_after_exp:
    test r14d, r14d
    jz .Lfe_ret_zero
    cmp dword ptr [rbp - 1096], 0
    je 1f
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    mov edx, 10
    mov ecx, 1
    call .Lbf_mul_add
    mov qword ptr [rbp - 1072], rax
    dec r15
    inc r14d
1:  # e_sci = e10 + sig_count - 1
    lea rax, [r15 + r14 - 1]
    cmp rax, 309
    jg .Lfe_ret_inf
    cmp rax, -325
    jl .Lfe_ret_zero

    # M = 1
    mov dword ptr [rbp - 1064], 1
    mov qword ptr [rbp - 1080], 1

    # Apply 10^e10 to N (if e10 > 0) or M (if e10 < 0)
    test r15, r15
    jz .Lfe_scale2
    js 2f
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    mov rdx, r15
    call .Lbf_mul_pow10
    mov qword ptr [rbp - 1072], rax
    jmp .Lfe_scale2
2:  neg r15
    lea rdi, [rbp - 1064]
    mov rsi, qword ptr [rbp - 1080]
    mov rdx, r15
    call .Lbf_mul_pow10
    mov qword ptr [rbp - 1080], rax

.Lfe_scale2:
    # e2_hi = bitlen(N) - bitlen(M), clamped to >= -1021
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    call .Lbf_bitlen
    mov rbx, rax
    lea rdi, [rbp - 1064]
    mov rsi, qword ptr [rbp - 1080]
    call .Lbf_bitlen
    sub rbx, rax                    # rbx = e2_hi
    cmp rbx, -1021
    jge 1f
    mov rbx, -1021
1:  test rbx, rbx
    jz .Lfe_norm1
    js 2f
    lea rdi, [rbp - 1064]
    mov rsi, qword ptr [rbp - 1080]
    mov rdx, rbx
    call .Lbf_shl
    mov qword ptr [rbp - 1080], rax
    jmp .Lfe_norm1
2:  lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    mov rdx, rbx
    neg rdx
    call .Lbf_shl
    mov qword ptr [rbp - 1072], rax

.Lfe_norm1:
    # While N >= M: M <<= 1; e2_hi++
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    lea rdx, [rbp - 1064]
    mov rcx, qword ptr [rbp - 1080]
    call .Lbf_cmp
    test eax, eax
    js .Lfe_norm2
    lea rdi, [rbp - 1064]
    mov rsi, qword ptr [rbp - 1080]
    mov edx, 1
    call .Lbf_shl
    mov qword ptr [rbp - 1080], rax
    inc rbx
    jmp .Lfe_norm1

.Lfe_norm2:
    # While e2_hi > -1021 and 2*N < M: N <<= 1; e2_hi--
    cmp rbx, -1021
    jle .Lfe_div
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    lea rdx, [rbp - 1064]
    mov rcx, qword ptr [rbp - 1080]
    call .Lbf_cmp_2n_m
    test eax, eax
    jns .Lfe_div
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    mov edx, 1
    call .Lbf_shl
    mov qword ptr [rbp - 1072], rax
    dec rbx
    jmp .Lfe_norm2

.Lfe_div:
    # Extract 53 bits of quotient q in r14
    xor r14d, r14d
    mov r15d, 53
.Lfe_div_lp:
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    mov edx, 1
    call .Lbf_shl
    mov qword ptr [rbp - 1072], rax
    shl r14, 1
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    lea rdx, [rbp - 1064]
    mov rcx, qword ptr [rbp - 1080]
    call .Lbf_cmp
    test eax, eax
    js 1f
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    lea rdx, [rbp - 1064]
    mov rcx, qword ptr [rbp - 1080]
    call .Lbf_sub
    mov qword ptr [rbp - 1072], rax
    or r14, 1
1:  dec r15d
    jnz .Lfe_div_lp

    # Round to nearest, ties to even: compare 2*rem with M
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    mov edx, 1
    call .Lbf_shl
    mov qword ptr [rbp - 1072], rax
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 1072]
    lea rdx, [rbp - 1064]
    mov rcx, qword ptr [rbp - 1080]
    call .Lbf_cmp
    test eax, eax
    js .Lfe_pack_ieee
    jg 2f
    test r14, 1
    jz .Lfe_pack_ieee
2:  inc r14
    mov rax, 1
    shl rax, 53
    cmp r14, rax
    jne .Lfe_pack_ieee
    shr r14, 1
    inc rbx

.Lfe_pack_ieee:
    mov rax, 1
    shl rax, 52
    cmp r14, rax
    jae 1f
    # Subnormal (biased exp = 0)
    mov rax, r14
    jmp .Lfe_ret
1:  add rbx, 1022                   # biased exp
    cmp rbx, 2047
    jge .Lfe_ret_inf
    shl rbx, 52
    mov rax, 0x000FFFFFFFFFFFFF
    and r14, rax
    or r14, rbx
    mov rax, r14
    jmp .Lfe_ret

.Lfe_ret_zero:
    xor eax, eax
    jmp .Lfe_ret
.Lfe_ret_inf:
    movabs rax, 0x7FF0000000000000
.Lfe_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

SEC_RODATA
.p2align 3
.Lpow10_lo:
    .double 1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7
    .double 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15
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
.Lerr_str_title: .asciz "unterminated string literal"
.Lerr_str_cause: .asciz "reached end of line or file before closing '\"'"
.Lerr_str_help:  .asciz "add a closing double quote '\"' to terminate the string"
.Lerr_tpl_title: .asciz "unterminated template string"
.Lerr_tpl_cause: .asciz "reached end of file before closing '`'"
.Lerr_tpl_help:  .asciz "add a closing backtick '`' to terminate the template string"
.Lerr_tpl_deep_title: .asciz "template string nesting limit exceeded (maximum is 16 levels)"
.Lerr_tpl_deep_cause: .asciz "template strings with '${...}' interpolations can be nested at most 16 levels deep"
.Lerr_tpl_deep_help:  .asciz "extract inner template strings into variables before interpolating"
.Lerr_exp_title: .asciz "missing exponent digits in float literal"
.Lerr_exp_cause: .asciz "a float exponent ('e' or 'E') must be followed by at least one decimal digit"
.Lerr_exp_help:  .asciz "write digits after the exponent, e.g. 1e3 or 2.5e-4"
.Lerr_fbig_title: .asciz "float literal is too large"
.Lerr_fbig_cause: .asciz "the literal overflows IEEE-754 f64 (largest finite value is 1.7976931348623157e308)"
.Lerr_fbig_help:  .asciz "use a smaller value or f64.MAX"
.Lerr_bc_title:  .asciz "unterminated block comment"
.Lerr_bc_cause:  .asciz "reached end of file before closing '*/'"
.Lerr_bc_help:   .asciz "add a closing '*/' to terminate the block comment"
