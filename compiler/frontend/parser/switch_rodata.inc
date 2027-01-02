# compiler/frontend/parser/switch_rodata.inc — Switch statement & parser rodata
# Parses statements inside a `case:` or `default:` arm until the next `case`, `default`, or `}`.
# Supports both braced `{ ... }` and unbraced statement lists; a trailing `break;` ends the case.
parse_case_body:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov rbx, qword ptr [rip + p_pos]
    call peek_kind
    cmp eax, TOK_LBRACE
    jne .Lpcb_stmts
    xor edi, edi
    call parse_block
    mov r12, rax
    # Allow optional trailing `break;` right after `{ ... }`
    call peek_kind
    cmp eax, TOK_BREAK
    jne .Lpcb_chk_inner_brk
    call advance
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
.Lpcb_chk_inner_brk:
    mov rax, r12
    jmp .Lpcb_ret

.Lpcb_stmts:
    mov r12, -1             # head
    mov r13, -1             # tail
.Lpcb_loop:
    call peek_kind
    cmp eax, TOK_CASE
    je .Lpcb_done
    cmp eax, TOK_DEFAULT
    je .Lpcb_done
    cmp eax, TOK_RBRACE
    je .Lpcb_done
    cmp eax, TOK_EOF
    je .Lpcb_done
    cmp eax, TOK_BREAK
    jne .Lpcb_one
    # Top-level `break;` exits this switch arm (does not break an enclosing loop)
    call advance
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    jmp .Lpcb_done
.Lpcb_one:
    call parse_stmt
    cmp rax, -1
    je .Lpcb_sync
    cmp r12, -1
    jne .Lpcb_tail
    mov r12, rax
    mov r13, rax
    jmp .Lpcb_loop
.Lpcb_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
    jmp .Lpcb_loop
.Lpcb_sync:
    call advance
    jmp .Lpcb_loop

.Lpcb_done:
    mov edi, NODE_BLOCK
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
.Lpcb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_switch() -> rax (NODE_SWITCH idx or -1)
parse_switch:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    # [rsp+0]  = switch tok
    # [rsp+8]  = scrutinee expr node idx
    # [rsp+16] = case head (-1)
    # [rsp+24] = case tail (-1)
    # [rsp+32] = default block idx (-1)

    call advance            # consume 'switch'
    mov qword ptr [rsp + 0], rax
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    call parse_expr
    mov qword ptr [rsp + 8], rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpsw_err

    mov qword ptr [rsp + 16], -1
    mov qword ptr [rsp + 24], -1
    mov qword ptr [rsp + 32], -1

.Lpsw_loop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpsw_close
    cmp eax, TOK_EOF
    je .Lpsw_close
    cmp eax, TOK_CASE
    je .Lpsw_case
    cmp eax, TOK_DEFAULT
    je .Lpsw_default
    # Unexpected token inside switch
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_case]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_case_help]
    call diag_report
    call advance
    jmp .Lpsw_loop

.Lpsw_default:
    call advance            # consume 'default'
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon_case]
    call expect
    call parse_case_body
    mov qword ptr [rsp + 32], rax
    jmp .Lpsw_loop

.Lpsw_case:
    call advance            # consume 'case'
    # Pattern can be:
    #   - int literal or -int literal
    #   - true / false
    #   - EnumName.Variant[(b0, b1, ...)]
    #   - Variant[(b0, b1, ...)]
    call peek_kind
    cmp eax, TOK_INT
    je .Lpsw_lit
    cmp eax, TOK_MINUS
    je .Lpsw_lit
    cmp eax, TOK_TRUE
    je .Lpsw_lit
    cmp eax, TOK_FALSE
    je .Lpsw_lit
    cmp eax, TOK_IDENT
    je .Lpsw_enum_pat
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_case_pat]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_case_help]
    call diag_report
    call advance
    jmp .Lpsw_loop

.Lpsw_lit:
    mov rbx, qword ptr [rip + p_pos]
    call parse_unary        # parses int, -int, true, false
    mov r12, rax            # literal expr node
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon_case]
    call expect
    call parse_case_body
    mov r13, rax            # body block
    mov edi, NODE_CASE
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], 0
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], -1
    mov qword ptr [rdx + NODE_OFF_C], r13
    mov qword ptr [rdx + NODE_OFF_D], -1
    jmp .Lpsw_append

.Lpsw_enum_pat:
    call advance
    mov rbx, rax            # first ident tok (either Variant or EnumName)
    mov r14, -1             # qual enum tok (-1 if shorthand)
    call peek_kind
    cmp eax, TOK_DOT
    jne .Lpsw_ep_args
    mov r14, rbx            # qualified: EnumName.Variant
    call advance            # consume '.'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpsw_err
    mov rbx, rax            # variant tok
.Lpsw_ep_args:
    mov r12, -1             # binding head
    mov r13, -1             # binding tail
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpsw_ep_colon
    call advance            # consume '('
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpsw_ep_rparen
.Lpsw_ep_bloop:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpsw_ep_rparen
    mov esi, eax
    mov edi, NODE_IDENT
    call node_alloc
    cmp r12, -1
    jne .Lpsw_ep_btail
    mov r12, rax
    mov r13, rax
    jmp .Lpsw_ep_bnext
.Lpsw_ep_btail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
.Lpsw_ep_bnext:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpsw_ep_rparen
    call advance
    jmp .Lpsw_ep_bloop
.Lpsw_ep_rparen:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
.Lpsw_ep_colon:
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon_case]
    call expect
    call parse_case_body
    mov r15, rax            # body block
    mov edi, NODE_CASE
    mov esi, ebx            # variant tok
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    mov qword ptr [rdx + NODE_OFF_A], -1
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov qword ptr [rdx + NODE_OFF_C], r15
    mov qword ptr [rdx + NODE_OFF_D], r14

.Lpsw_append:
    cmp qword ptr [rsp + 16], -1
    jne .Lpsw_app_tail
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp + 24], rax
    jmp .Lpsw_loop
.Lpsw_app_tail:
    mov rcx, qword ptr [rsp + 24]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov qword ptr [rsp + 24], rax
    jmp .Lpsw_loop

.Lpsw_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    mov edi, NODE_SWITCH
    mov esi, dword ptr [rsp + 0]
    call node_alloc
    mov rax, qword ptr [rsp + 8]
    mov qword ptr [rdx + NODE_OFF_A], rax
    mov rax, qword ptr [rsp + 16]
    mov qword ptr [rdx + NODE_OFF_B], rax
    mov rax, qword ptr [rsp + 32]
    mov qword ptr [rdx + NODE_OFF_C], rax
    # Return node idx of NODE_SWITCH
    sub rdx, qword ptr [rip + g_nodes]
    shr rdx, NODE_SHIFT
    mov rax, rdx
    jmp .Lpsw_ret

.Lpsw_err:
    mov rax, -1
.Lpsw_ret:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_match_expr() -> rax (NODE_MATCH idx or -1)
# Syntax: match (scrut) { Pat => expr, ... , _ => expr }  (parentheses around scrut are optional)
parse_match_expr:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    # [rsp+0]  = match tok
    # [rsp+8]  = scrutinee expr node idx
    # [rsp+16] = case head (-1)
    # [rsp+24] = case tail (-1)
    # [rsp+32] = default expr idx (-1)

    call advance                            # consume 'match'
    mov qword ptr [rsp + 0], rax
    call parse_expr
    mov qword ptr [rsp + 8], rax
.Lpm_lbrace:
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpm_err

    mov qword ptr [rsp + 16], -1
    mov qword ptr [rsp + 24], -1
    mov qword ptr [rsp + 32], -1

.Lpm_loop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpm_close
    cmp eax, TOK_EOF
    je .Lpm_close
    cmp eax, TOK_DEFAULT
    je .Lpm_default
    # Check wildcard `_` followed by `=>`
    cmp eax, TOK_IDENT
    jne .Lpm_chk_lit
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_LEN], 1
    jne .Lpm_enum_pat
    mov rcx, qword ptr [rax + TOK_OFF_PTR]
    cmp byte ptr [rcx], 95                  # '_'
    je .Lpm_default
    jmp .Lpm_enum_pat

.Lpm_default:
    call advance                            # consume '_' or 'default'
    mov edi, TOK_FAT_ARROW
    lea rsi, [rip + .Lerr_exp_arrow]
    call expect
    call parse_expr
    mov qword ptr [rsp + 32], rax
    call peek_kind
    cmp eax, TOK_COMMA
    je 1f
    cmp eax, TOK_SEMI
    jne .Lpm_loop
1:  call advance
    jmp .Lpm_loop

.Lpm_chk_lit:
    cmp eax, TOK_INT
    je .Lpm_lit
    cmp eax, TOK_MINUS
    je .Lpm_lit
    cmp eax, TOK_TRUE
    je .Lpm_lit
    cmp eax, TOK_FALSE
    je .Lpm_lit
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_case_pat]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_case_help]
    call diag_report
    call advance
    jmp .Lpm_loop

.Lpm_lit:
    mov rbx, qword ptr [rip + p_pos]
    call parse_unary
    mov r12, rax
    mov edi, TOK_FAT_ARROW
    lea rsi, [rip + .Lerr_exp_arrow]
    call expect
    call parse_expr
    mov r13, rax
    mov edi, NODE_CASE
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], 0
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], -1
    mov qword ptr [rdx + NODE_OFF_C], r13
    mov qword ptr [rdx + NODE_OFF_D], -1
    jmp .Lpm_append

.Lpm_enum_pat:
    call advance
    mov rbx, rax
    mov r14, -1
    call peek_kind
    cmp eax, TOK_DOT
    jne .Lpm_ep_args
    mov r14, rbx
    call advance
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpm_err
    mov rbx, rax
.Lpm_ep_args:
    mov r12, -1
    mov r13, -1
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpm_ep_arrow
    call advance
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpm_ep_rparen
.Lpm_ep_bloop:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpm_ep_rparen
    mov esi, eax
    mov edi, NODE_IDENT
    call node_alloc
    cmp r12, -1
    jne .Lpm_ep_btail
    mov r12, rax
    mov r13, rax
    jmp .Lpm_ep_bnext
.Lpm_ep_btail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
.Lpm_ep_bnext:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpm_ep_rparen
    call advance
    jmp .Lpm_ep_bloop
.Lpm_ep_rparen:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
.Lpm_ep_arrow:
    mov edi, TOK_FAT_ARROW
    lea rsi, [rip + .Lerr_exp_arrow]
    call expect
    call parse_expr
    mov r15, rax
    mov edi, NODE_CASE
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    mov qword ptr [rdx + NODE_OFF_A], -1
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov qword ptr [rdx + NODE_OFF_C], r15
    mov qword ptr [rdx + NODE_OFF_D], r14

.Lpm_append:
    cmp qword ptr [rsp + 16], -1
    jne .Lpm_app_tail
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp + 24], rax
    jmp .Lpm_opt_comma
.Lpm_app_tail:
    mov rcx, qword ptr [rsp + 24]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov qword ptr [rsp + 24], rax
.Lpm_opt_comma:
    call peek_kind
    cmp eax, TOK_COMMA
    je 1f
    cmp eax, TOK_SEMI
    jne .Lpm_loop
1:  call advance
    jmp .Lpm_loop

.Lpm_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    mov edi, NODE_MATCH
    mov esi, dword ptr [rsp + 0]
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_UNKNOWN
    mov rax, qword ptr [rsp + 8]
    mov qword ptr [rdx + NODE_OFF_A], rax
    mov rax, qword ptr [rsp + 16]
    mov qword ptr [rdx + NODE_OFF_B], rax
    mov rax, qword ptr [rsp + 32]
    mov qword ptr [rdx + NODE_OFF_C], rax
    mov qword ptr [rdx + NODE_OFF_D], -1
    sub rdx, qword ptr [rip + g_nodes]
    shr rdx, NODE_SHIFT
    mov rax, rdx
    jmp .Lpm_ret

.Lpm_err:
    mov rax, -1
.Lpm_ret:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Lstr_main:     .asciz "main"
.Lstr_from:     .asciz "from"
.Lstr_max:      .asciz "MAX"
.Lstr_len:      .asciz "len"
.Lstr_min:      .asciz "MIN"
.Lstr_size:     .asciz "SIZE"
.Lstr_impl:     .asciz "impl"
.Lstr_trait:    .asciz "trait"
.Lstr_match:    .asciz "match"
.Lstr_async:    .asciz "async"
.Lstr_await:    .asciz "await"
.Lstr_self:     .asciz "self"
.Lstr_packed:   .asciz "packed"
.Lstr_test:     .asciz "test"
.Lstr_result:   .asciz "Result"
.Lstr_vec:      .asciz "Vec"
.Lstr_parse:    .asciz "parse"
.Lstr_from_bits:.asciz "fromBits"
.Lty_sb:        .asciz "StringBuilder"
.Lerr_exp_dot:  .asciz "expected '.' after Vec<T>"
.Lty_isize:     .asciz "isize"
.Lty_usize:     .asciz "usize"

SEC_RELRO
.p2align 3
.Lty_tab:
    .quad .Lty_i64,   TY_I64
    .quad .Lty_i32,   TY_I32
    .quad .Lty_i16,   TY_I16
    .quad .Lty_i8,    TY_I8
    .quad .Lty_u64,   TY_U64
    .quad .Lty_u32,   TY_U32
    .quad .Lty_u16,   TY_U16
    .quad .Lty_u8,    TY_U8
    .quad .Lty_f32,   TY_F32
    .quad .Lty_f64,   TY_F64
    .quad .Lty_sb,    TY_SB
    .quad .Lty_isize, TY_I64
    .quad .Lty_usize, TY_U64
    .quad .Lty_ptr,   TY_I64
    .quad .Lty_bool,  TY_BOOL
    .quad .Lty_str,   TY_STR
    .quad .Lty_void,  TY_VOID
    .quad 0, 0

SEC_RODATA

# Indexed by token kind minus TOK_PLUS. Zero stops binary parsing.
.Lbinary_precedence:
    .byte 11, 11, 12, 12, 12     # + - * / %
    .byte 5, 5, 6, 6, 6, 6       # == != < <= > >=
    .byte 4, 3                   # && ||
    .space TOK_AMP - TOK_BANG
    .byte 9, 7, 8, 0, 10, 10    # & | ^ ~ << >>
    .space TOK_PLUS_WRAP - TOK_PERCENTEQ
    .byte 11, 11, 12, 11, 11, 12 # +% -% *% +| -| *|
    .space TOK_QQ - TOK_SWITCH
    .byte 2                      # ??
    .space TOK_PIPE_GT - TOK_TPL_STR
    .byte 1                      # |>

.Lcompound_tab:
    .byte TOK_PLUSEQ, TOK_PLUS, TOK_MINUSEQ, TOK_MINUS, TOK_STAREQ, TOK_STAR, TOK_SLASHEQ, TOK_SLASH
    .byte TOK_PERCENTEQ, TOK_PERCENT, TOK_AMPEQ, TOK_AMP, TOK_PIPEEQ, TOK_PIPE, TOK_CARETEQ, TOK_CARET
    .byte TOK_SHLEQ, TOK_SHL, TOK_SHREQ, TOK_SHR, 0, 0
.Lkw_of:        .asciz "of"
.Lkw_mut_old:   .asciz "mut"
.Lty_i64:       .asciz "i64"
.Lty_i32:       .asciz "i32"
.Lty_i16:       .asciz "i16"
.Lty_i8:        .asciz "i8"
.Lty_u64:       .asciz "u64"
.Lty_u32:       .asciz "u32"
.Lty_u16:       .asciz "u16"
.Lty_u8:        .asciz "u8"
.Lty_f32:       .asciz "f32"
.Lty_f64:       .asciz "f64"
.Lty_bool:      .asciz "bool"
.Lty_str:       .asciz "str"
.Lty_void:      .asciz "void"
.Lty_ptr:       .asciz "ptr"

.Lkw_defer:            .asciz "defer"
.Lerr_defer:           .asciz "Invalid defer statement"
.Lerr_defer_control:   .asciz "A cleanup cannot contain return, break, continue, ? or another defer."
.Lerr_defer_expr:      .asciz "Expected a call or a block after defer."
.Lerr_defer_help:      .asciz "Use defer cleanup(); or defer { ... } with a body that falls through."
.Lerr_p_code:           .asciz "E0002"
.Lerr_default_order:    .asciz "required parameter follows a default parameter"
.Lerr_default_context:  .asciz "defaults are unavailable on mut parameters, generic functions and C ABI declarations"
.Lerr_default_literal:  .asciz "parameter default must be a literal"
.Lerr_default_help:     .asciz "use trailing literal defaults such as (name: str, count: i32 = 1) in a Luma function"
.Lerr_p_cause:          .asciz "syntax did not match the expected Luma grammar rule"
.Lerr_p_help:           .asciz "insert or fix the missing punctuation or keyword at the highlighted position"
.Lerr_exp_ident:        .asciz "expected an identifier"
.Lerr_exp_as:           .asciz "expected 'as' after '*' in namespace import"
.Lerr_exp_from:         .asciz "expected 'from' after the imported names"
.Lerr_imp_max:          .asciz "too many imported names in one program (the limit is 65536)"
.Lerr_exp_path:         .asciz "expected a file path in double quotes"
.Lerr_lib_stmt:         .asciz "statement outside a function in an imported file"
.Lerr_lib_stmt_cause:   .asciz "only the main file may have top-level statements"
.Lerr_lib_stmt_help:    .asciz "move this code into a function; an imported file holds functions, imports and directives"
.Lerr_mod_code:         .asciz "E0305"
.Lerr_pkg_title:        .asciz "cannot resolve local package"
.Lerr_mod_title:        .asciz "cannot find the imported file"
.Lerr_files_full:       .asciz "too many source files in one program (the limit is 16384)"
.Lerr_mod_cause:        .asciz "could not read "
.Lerr_mod_help:         .asciz "import paths are relative to the importing file, e.g. import { f } from \"./util.lm\";"
.Lerr_exp_fn:           .asciz "expected 'function' (or 'fn') keyword"
.Lerr_exp_lparen:       .asciz "expected '('"
.Lerr_exp_rparen:       .asciz "expected ')'"
.Lerr_exp_lbrace:       .asciz "expected '{'"
.Lerr_exp_rbrace:       .asciz "expected '}'"
.Lerr_exp_colon:        .asciz "expected ':' before type annotation"
.Lerr_exp_assign:       .asciz "expected '=' in variable declaration"
.Lerr_exp_semi:         .asciz "expected ';' at end of statement"
.Lerr_exp_type:         .asciz "expected a valid type name"
.Lerr_type_help:        .asciz "use a built-in type (i8..u64, isize, usize, bool, str, void) or TypeScript array/slice syntax: T[N], T[], readonly T[]"
.Lerr_exp_limit:        .asciz "expected MIN or MAX after an integer type name"
.Lerr_exp_lbrack:       .asciz "expected '['"
.Lerr_exp_rbrack:       .asciz "expected ']'"
.Lerr_arr_elem:         .asciz "array and slice elements must be integers, bool or str"
.Lerr_arr_elem_help:    .asciz "use an element type such as i64, u8, bool or str (nested arrays are not supported yet)"
.Lerr_arr_generic:      .asciz "a fixed array requires a concrete element type"
.Lerr_arr_generic_help: .asciz "use a type such as i64[2] or pass a generic slice parameter T[]"
.Lerr_arr_len:          .asciz "expected an array length between 1 and 65535"
.Lerr_arr_len_help:     .asciz "write a fixed size, e.g. i64[8] or [0; 8]"
.Lerr_arr_empty:        .asciz "array literals need at least one element"
.Lerr_prop:             .asciz "unknown property"
.Lerr_prop_help:        .asciz "arrays and slices support .len(); integer types support .MIN and .MAX"
.Lerr_bad_target:       .asciz "can only assign to a variable or an array element"
.Lerr_bad_target_help:  .asciz "write `name = value;` or `name[index] = value;`"
.Lerr_limit_help:       .asciz "write e.g. i32.MAX or u8.MIN"
.Lerr_exp_unsafe_body:  .asciz "expected '{', 'const', or 'let' after 'unsafe'"
.Lerr_unsafe_help:      .asciz "write 'unsafe { ... }' for an unsafe block, or 'unsafe const/let x = ...;' for an unsafe binding"
.Lerr_old_mut:          .asciz "'let mut' is no longer used in Luma"
.Lerr_old_mut_cause:    .asciz "Luma uses TypeScript mutability: 'let' is mutable and 'const' is immutable"
.Lerr_old_mut_help:     .asciz "remove 'mut' (use 'let x = ...;' for mutable variables or 'const x = ...;' for immutable ones)"
.Lerr_deep:             .asciz "this code is nested too deeply"
.Lerr_deep_cause:       .asciz "the compiler ran out of room for nested expressions, blocks or types"
.Lerr_deep_help:        .asciz "move the inner parts into variables or functions of their own"
.Lerr_full_cause:       .asciz "the compiler keeps these in a table with a fixed size"
.Lerr_full_help:        .asciz "combine some of them, or split the program into several executables"
.Lerr_structs_full:     .asciz "too many struct types (the limit is 64, counting each generic instance)"
.Lerr_enums_full:       .asciz "too many enum types (the limit is 32)"
.Lerr_evars_full:       .asciz "too many enum variants in one program (the limit is 16384)"
.Lerr_sfields_full:     .asciz "too many struct fields in one program (the limit is 16384)"
.Lerr_gstructs_full:    .asciz "too many generic structs (the limit is 256)"
.Lerr_gfields_full:     .asciz "too many fields in a generic struct (the limit is 120)"
.Lerr_traits_full:      .asciz "too many traits (the limit is 64)"
.Lerr_tmeths_full:      .asciz "too many trait methods in one program (the limit is 4096)"
.Lerr_bounds_full:      .asciz "too many generic functions with trait bounds (the limit is 16384)"
.Lerr_targs_full:       .asciz "too many calls with explicit type arguments (the limit is 65536)"
.Lerr_exp_expr:         .asciz "expected an expression"
.Lerr_expr_help:        .asciz "provide a literal, variable name, function call, or parenthesized expression"
.Lerr_exp_range:        .asciz "expected '..' or '..=' in range for-loop"
.Lerr_range_help:       .asciz "write 'for (const i of 0..10)' (exclusive) or 'for (const i of 0..=10)' (inclusive)"
.Lerr_dup_type:         .asciz "duplicate type name"
.Lerr_dup_type_cause:   .asciz "a struct or enum with this name is already declared in this file"
.Lerr_dup_type_help:    .asciz "choose a different name for this type or remove the duplicate declaration"
.Lerr_dup_var:          .asciz "duplicate enum variant name"
.Lerr_dup_var_cause:    .asciz "this enum already declares a variant with the same name"
.Lerr_dup_var_help:     .asciz "rename or remove the duplicate variant"
.Lerr_enum_empty:       .asciz "enum must declare at least one variant"
.Lerr_enum_empty_cause: .asciz "an enum declaration cannot have an empty body"
.Lerr_enum_empty_help:  .asciz "add at least one variant, e.g. enum Color { Red, Green }"
.Lerr_enum_field:       .asciz "enum payload field must be a scalar type (integer, float, bool, str, or unit enum)"
.Lerr_enum_maxf:        .asciz "enum variant can have at most 4 payload fields"
.Lerr_enum_maxf_cause:  .asciz "each enum variant payload holds at most 4 fields"
.Lerr_enum_maxf_help:   .asciz "reduce the number of payload fields or group related values into a struct"
.Lerr_enum_field_help:  .asciz "use scalar types such as i64, f64, bool, or str (up to 4 fields per variant)"
.Lerr_enum_var:         .asciz "unknown variant on enum"
.Lerr_enum_var_help:    .asciz "check the spelling against the variants declared in the enum definition"
.Lerr_exp_case:         .asciz "expected 'case' or 'default' inside switch block"
.Lerr_exp_case_pat:     .asciz "expected a literal or enum variant pattern after 'case'"
.Lerr_exp_colon_case:   .asciz "expected ':' after switch case pattern"
.Lerr_case_help:        .asciz "write 'case 1: ...' or 'case Shape.Circle(r): ...' or 'default: ...'"
.Lerr_exp_struct:       .asciz "expected 'struct' keyword"
.Lerr_dup_field:        .asciz "duplicate field name in struct"
.Lerr_dup_field_cause:  .asciz "this struct already declares a field with the same name"
.Lerr_dup_field_help:   .asciz "rename or remove the duplicate field"
.Lerr_struct_empty:     .asciz "struct must declare at least one field"
.Lerr_struct_empty_cause:.asciz "a struct declaration cannot have zero fields"
.Lerr_struct_empty_help:.asciz "add at least one field, e.g. struct Point { x: i64 }"
.Lerr_struct_field:     .asciz "struct field must be a scalar, enum, or previously declared struct type"
.Lerr_struct_field_help:.asciz "use a numeric, bool, str, enum, or struct type for struct fields"
.Lerr_dir_arg:          .asciz "invalid directive argument"
.Lerr_dir_arg_cause:    .asciz "a directive argument must be a string literal, identifier, or integer"
.Lerr_dir_arg_help:     .asciz "write e.g. @target(\"linux-kernel\") or @luma(\"0.12.0\")"
.Lerr_trait_sig:        .asciz "impl method signature does not match trait definition"
.Lerr_trait_sig_cause:  .asciz "parameter count, mutability, parameter types, and return type must match the trait"
.Lerr_trait_sig_help:   .asciz "update the method signature in the impl block to match the trait declaration"
.Lerr_exp_lt:           .asciz "expected '<' after 'Result'"
.Lerr_exp_gt:           .asciz "expected '>' to close Result<T, E>"
.Lerr_exp_comma:        .asciz "expected ',' between Result ok and error types"
.Lerr_exp_catch:        .asciz "expected 'catch' after 'try { ... }' block"
.Lstr_map:              .asciz "Map"
.Lstr_set:              .asciz "Set"
.Lstr_new:              .asciz "new"
.Lstr_zeroed:           .asciz "zeroed"
.Lerr_ctor_code:        .asciz "E0302"
.Lerr_ctor_title:       .asciz "unknown constructor method on collection"
.Lerr_ctor_cause:       .asciz "only 'new()' is supported on Map, Set, and StringBuilder; Vec supports 'new()' and 'zeroed(n)'"
.Lerr_ctor_help:        .asciz "use '.new()' (or 'Vec<T>.zeroed(n)' for a zero-initialized Vec)"
.Lerr_exp_arrow:        .asciz "expected '=>' after match arm pattern"
.Lerr_trait_code:       .asciz "E0405"
.Lerr_trait_undef:      .asciz "unknown trait name"
.Lerr_trait_miss:       .asciz "missing required trait method in impl block"
.Lerr_trait_help:       .asciz "declare the trait first with 'trait Name { ... }' and implement every required method"
.Lerr_priv_type_code:   .asciz "E0103"
.Lerr_priv_type_title:  .asciz "imported type is not exported"
.Lerr_priv_type_cause:  .asciz "structs and enums are private to their module unless declared with 'export'"
.Lerr_priv_type_help:   .asciz "add 'export' before the struct or enum declaration in the imported file"
