# compiler/frontend/parser.s - Recursive-Descent Luma Parser (Pure x86_64 ASM)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.section .bss
.align 8
p_pos:      .quad 0         # current token index

.section .text

# peek_kind() -> eax (kind of token at p_pos)
peek_kind:
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    ret

# peek_kind_n(rdi=offset) -> eax
peek_kind_n:
    mov rax, qword ptr [rip + p_pos]
    add rax, rdi
    cmp rax, qword ptr [rip + g_tok_count]
    jae .Lpkn_eof
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    ret
.Lpkn_eof:
    xor eax, eax
    ret

# advance() -> eax (previous token index)
advance:
    mov rax, qword ptr [rip + p_pos]
    mov rcx, rax
    inc rcx
    cmp rcx, qword ptr [rip + g_tok_count]
    jae .Ladv_ret
    mov qword ptr [rip + p_pos], rcx
.Ladv_ret:
    ret

# expect(edi=kind, rsi=expected_msg_cstr) -> eax (tok_idx or -1)
expect:
    push rbx
    push r12
    mov ebx, edi
    mov r12, rsi
    call peek_kind
    cmp eax, ebx
    je .Lexp_ok
    # Emit rich E0002 diagnostic
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    mov rdx, r12
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    xor r9d, r9d            # def_tok = 0
    push 0                  # used_fn = 0
    call diag_report_tok
    add rsp, 8
    mov eax, -1
    jmp .Lexp_ret
.Lexp_ok:
    call advance
.Lexp_ret:
    pop r12
    pop rbx
    ret

# parse_type_name() -> eax (TY_I64, TY_BOOL, TY_STR, TY_VOID, TY_PTR)
parse_type_name:
    push rbx
    push r12
    call peek_kind
    cmp eax, TOK_IDENT
    jne .Lpt_err
    call advance
    mov rbx, rax
    shl rbx, TOK_SHIFT
    add rbx, qword ptr [rip + g_toks]
    mov r12, qword ptr [rbx + TOK_OFF_PTR]
    mov esi, dword ptr [rbx + TOK_OFF_LEN]

    mov rdi, r12
    lea rdx, [rip + .Lty_i64]; call slice_eq_cstr; test eax, eax; jnz .Lpt_i64
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_i32]; call slice_eq_cstr; test eax, eax; jnz .Lpt_i64
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_i16]; call slice_eq_cstr; test eax, eax; jnz .Lpt_i64
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_i8];  call slice_eq_cstr; test eax, eax; jnz .Lpt_i64
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_u64]; call slice_eq_cstr; test eax, eax; jnz .Lpt_i64
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_u32]; call slice_eq_cstr; test eax, eax; jnz .Lpt_i64
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_u16]; call slice_eq_cstr; test eax, eax; jnz .Lpt_i64
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_u8];  call slice_eq_cstr; test eax, eax; jnz .Lpt_i64
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_bool]; call slice_eq_cstr; test eax, eax; jnz .Lpt_bool
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_str]; call slice_eq_cstr; test eax, eax; jnz .Lpt_str
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_void]; call slice_eq_cstr; test eax, eax; jnz .Lpt_void
    mov rdi, r12; mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lty_ptr]; call slice_eq_cstr; test eax, eax; jnz .Lpt_ptr
    jmp .Lpt_err

.Lpt_i64:  mov eax, TY_I64;  jmp .Lpt_ret
.Lpt_bool: mov eax, TY_BOOL; jmp .Lpt_ret
.Lpt_str:  mov eax, TY_STR;  jmp .Lpt_ret
.Lpt_void: mov eax, TY_VOID; jmp .Lpt_ret
.Lpt_ptr:  mov eax, TY_PTR;  jmp .Lpt_ret
.Lpt_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_type]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_type_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
.Lpt_ret:
    pop r12
    pop rbx
    ret

# decode_string_tok(rdi=tok_idx) -> rax=decoded_ptr, rdx=decoded_len
decode_string_tok:
    push rbx
    push r12
    push r13
    push r14

    mov rbx, rdi
    shl rbx, TOK_SHIFT
    add rbx, qword ptr [rip + g_toks]
    mov r12, qword ptr [rbx + TOK_OFF_PTR]
    mov r13d, dword ptr [rbx + TOK_OFF_LEN]
    inc r12                 # skip opening "
    sub r13, 2              # exclude both quotes

    mov rdi, r13
    call str_pool_alloc
    mov r14, rax            # dst ptr

    xor ecx, ecx            # src idx
    xor edx, edx            # dst idx
.Lds_loop:
    cmp rcx, r13
    jae .Lds_done
    movzx eax, byte ptr [r12 + rcx]
    cmp al, '\\'
    jne .Lds_store
    inc rcx
    cmp rcx, r13
    jae .Lds_done
    movzx eax, byte ptr [r12 + rcx]
    cmp al, 'n';  je .Lds_n
    cmp al, 'r';  je .Lds_r
    cmp al, 't';  je .Lds_t
    cmp al, '0';  je .Lds_0
    jmp .Lds_store
.Lds_n: mov al, 10; jmp .Lds_store
.Lds_r: mov al, 13; jmp .Lds_store
.Lds_t: mov al, 9;  jmp .Lds_store
.Lds_0: xor al, al
.Lds_store:
    mov byte ptr [r14 + rdx], al
    inc rcx
    inc rdx
    jmp .Lds_loop
.Lds_done:
    mov byte ptr [r14 + rdx], 0
    mov rax, r14
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# parser_run() -> rax (0 ok, -1 err), sets g_root_node
.global parser_run
parser_run:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rip + p_pos], 0

    # Allocate root NODE_PROGRAM
    mov edi, NODE_PROGRAM
    xor esi, esi
    call node_alloc
    mov qword ptr [rip + g_root_node], rax

    # Maintain two linked lists:
    #   r12 = head of top-level items (directives + functions) (-1 if empty)
    #   r13 = tail of top-level items
    #   r14 = head of top-level script statements (-1 if empty)
    #   r15 = tail of top-level script statements
    mov r12, -1
    mov r13, -1
    mov r14, -1
    mov r15, -1

.Ltop_loop:
    call peek_kind
    cmp eax, TOK_EOF
    je .Ltop_done

    # Directive: @name or @name(arg)
    cmp eax, TOK_AT
    je .Ltop_directive

    # Function: [export] [unsafe] fn ...
    cmp eax, TOK_FN
    je .Ltop_fn
    cmp eax, TOK_EXPORT
    je .Ltop_fn
    cmp eax, TOK_UNSAFE
    jne .Ltop_stmt
    # Check if next token is TOK_FN (otherwise unsafe let / unsafe { } script stmt)
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_FN
    je .Ltop_fn
    jmp .Ltop_stmt

.Ltop_directive:
    call parse_directive
    jmp .Ltop_append_item

.Ltop_fn:
    call parse_fn
    jmp .Ltop_append_item

.Ltop_append_item:
    cmp rax, -1
    je .Ltop_sync
    cmp r12, -1
    jne .Ltop_ai_tail
    mov r12, rax
    mov r13, rax
    jmp .Ltop_loop
.Ltop_ai_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
    jmp .Ltop_loop

.Ltop_stmt:
    call parse_stmt
    cmp rax, -1
    je .Ltop_sync
    cmp r14, -1
    jne .Ltop_as_tail
    mov r14, rax
    mov r15, rax
    jmp .Ltop_loop
.Ltop_as_tail:
    mov rcx, r15
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r15, rax
    jmp .Ltop_loop

.Ltop_sync:
    # Advance at least one token on error to guarantee termination
    call peek_kind
    cmp eax, TOK_EOF
    je .Ltop_done
    call advance
    jmp .Ltop_loop

.Ltop_done:
    # If there were top-level script statements (r14 != -1), synthesize an implicit fn main()
    cmp r14, -1
    je .Ltop_finish

    # Synthesize a fake token for "main" at end of g_toks
    mov rbx, qword ptr [rip + g_tok_count]
    mov rcx, rbx
    inc rcx
    mov qword ptr [rip + g_tok_count], rcx
    mov rdx, rbx
    shl rdx, TOK_SHIFT
    add rdx, qword ptr [rip + g_toks]
    mov dword ptr [rdx + TOK_OFF_KIND], TOK_IDENT
    mov dword ptr [rdx + TOK_OFF_LINE], 1
    mov dword ptr [rdx + TOK_OFF_COL], 1
    mov dword ptr [rdx + TOK_OFF_LEN], 4
    lea rax, [rip + .Lstr_main]
    mov qword ptr [rdx + TOK_OFF_PTR], rax
    mov qword ptr [rdx + TOK_OFF_IVAL], 0

    # Create NODE_BLOCK holding r14
    mov edi, NODE_BLOCK
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r14
    mov r15, rax            # body block idx

    # Create NODE_FN for implicit main()
    mov edi, NODE_FN
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], -1      # no params
    mov qword ptr [rdx + NODE_OFF_B], r15     # body block
    mov qword ptr [rdx + NODE_OFF_C], TY_VOID # ret type
    mov dword ptr [rdx + NODE_OFF_EXTRA], 0   # 0 params

    # Append synthetic main to top-level list
    cmp r12, -1
    jne .Ltop_add_main
    mov r12, rax
    jmp .Ltop_finish
.Ltop_add_main:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax

.Ltop_finish:
    mov rax, qword ptr [rip + g_root_node]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov qword ptr [rax + NODE_OFF_A], r12

    cmp qword ptr [rip + g_err_count], 0
    jne .Lpar_fail
    xor eax, eax
    jmp .Lpar_ret
.Lpar_fail:
    mov rax, -1
.Lpar_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_directive() -> rax (node idx)
parse_directive:
    push rbx
    push r12
    push r13
    call advance            # consume '@'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpd_err
    mov rbx, rax            # directive name tok idx
    mov r12, -1             # optional arg tok idx

    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpd_make
    call advance            # consume '('
    call advance            # consume arg token (string or ident)
    mov r12, rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect

.Lpd_make:
    mov edi, NODE_DIRECTIVE
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lpd_ret
.Lpd_err:
    mov rax, -1
.Lpd_ret:
    pop r13
    pop r12
    pop rbx
    ret

# parse_fn() -> rax (node idx)
parse_fn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    xor r12d, r12d          # flags
    call peek_kind
    cmp eax, TOK_EXPORT
    jne .Lpfn_chk_unsafe
    or r12d, FLAG_EXPORT
    call advance
    call peek_kind
.Lpfn_chk_unsafe:
    cmp eax, TOK_UNSAFE
    jne .Lpfn_kw
    or r12d, FLAG_UNSAFE
    call advance
.Lpfn_kw:
    mov edi, TOK_FN
    lea rsi, [rip + .Lerr_exp_fn]
    call expect
    cmp eax, -1
    je .Lpfn_err

    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpfn_err
    mov rbx, rax            # fn name tok idx

    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect

    # Parse parameter list: name: type, ...
    mov r13, -1             # param head
    mov r14, -1             # param tail
    xor r15d, r15d          # param count
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpfn_end_params

.Lpfn_param_loop:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpfn_end_params
    push rax                # param name tok
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    call parse_type_name
    mov r8d, eax            # type_id
    pop rsi                 # param name tok
    push r8
    mov edi, NODE_PARAM
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    inc r15d
    cmp r13, -1
    jne .Lpfn_ptail
    mov r13, rax
    mov r14, rax
    jmp .Lpfn_pnext
.Lpfn_ptail:
    mov rcx, r14
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r14, rax
.Lpfn_pnext:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpfn_end_params
    call advance
    jmp .Lpfn_param_loop

.Lpfn_end_params:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect

    # Optional return type ': type'
    mov r14d, TY_VOID
    call peek_kind
    cmp eax, TOK_COLON
    jne .Lpfn_body
    call advance
    call parse_type_name
    mov r14d, eax

.Lpfn_body:
    push r14                # save ret type
    xor edi, edi            # block flags = 0
    call parse_block
    pop r14
    cmp rax, -1
    je .Lpfn_err
    mov r8, rax             # body block idx

    push r8
    mov edi, NODE_FN
    mov esi, ebx
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_FLAGS], r12d
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov qword ptr [rdx + NODE_OFF_B], r8
    mov qword ptr [rdx + NODE_OFF_C], r14
    mov dword ptr [rdx + NODE_OFF_EXTRA], r15d
    jmp .Lpfn_ret

.Lpfn_err:
    mov rax, -1
.Lpfn_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_block(edi=flags) -> rax (NODE_BLOCK idx)
parse_block:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov r12d, edi           # block flags (e.g., FLAG_UNSAFE)
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpb_err
    mov rbx, rax            # '{' tok idx

    mov r13, -1             # head
    mov r14, -1             # tail

.Lpb_loop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpb_close
    cmp eax, TOK_EOF
    je .Lpb_close

    call parse_stmt
    cmp rax, -1
    je .Lpb_sync
    cmp r13, -1
    jne .Lpb_tail
    mov r13, rax
    mov r14, rax
    jmp .Lpb_loop
.Lpb_tail:
    mov rcx, r14
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r14, rax
    jmp .Lpb_loop
.Lpb_sync:
    call advance
    jmp .Lpb_loop

.Lpb_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect

    mov edi, NODE_BLOCK
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], r12d
    mov qword ptr [rdx + NODE_OFF_A], r13
    jmp .Lpb_ret
.Lpb_err:
    mov rax, -1
.Lpb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# peek_tok_is_of(rdi=offset) -> eax (1 if token at p_pos+offset is IDENT "of")
peek_tok_is_of:
    mov rax, qword ptr [rip + p_pos]
    add rax, rdi
    cmp rax, qword ptr [rip + g_tok_count]
    jae .Lptio_no
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_IDENT
    jne .Lptio_no
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lkw_of]
    jmp slice_eq_cstr
.Lptio_no:
    xor eax, eax
    ret

# is_assign_op(edi=tok_kind) -> eax (1 if =, +=, -=, *=, /=, ++, --)
is_assign_op:
    cmp edi, TOK_ASSIGN;     je .Liao_yes
    cmp edi, TOK_PLUSEQ;     je .Liao_yes
    cmp edi, TOK_MINUSEQ;    je .Liao_yes
    cmp edi, TOK_STAREQ;     je .Liao_yes
    cmp edi, TOK_SLASHEQ;    je .Liao_yes
    cmp edi, TOK_PLUSPLUS;   je .Liao_yes
    cmp edi, TOK_MINUSMINUS; je .Liao_yes
    xor eax, eax
    ret
.Liao_yes:
    mov eax, 1
    ret

# parse_assign_or_update(edi=expect_semi) -> rax (NODE_ASSIGN idx)
# Handles: x = e, x += e, x -= e, x *= e, x /= e, x++, x--
parse_assign_or_update:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov r14d, edi           # expect_semi flag
    call advance
    mov rbx, rax            # target ident tok idx
    call peek_kind
    mov r13d, eax           # op kind
    call advance            # consume op (=, +=, -=, *=, /=, ++, --)
    mov r12, rax            # op tok idx

    cmp r13d, TOK_ASSIGN
    je .Lpau_plain
    cmp r13d, TOK_PLUSPLUS
    je .Lpau_pp
    cmp r13d, TOK_MINUSMINUS
    je .Lpau_mm

    # Compound assignment (+=, -=, *=, /=): desugar to ident = ident <op> rhs
    call parse_expr
    cmp rax, -1
    je .Lpau_err
    push rax                # rhs node
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    mov rcx, rax            # lhs NODE_IDENT
    pop r8                  # rhs node

    mov r9d, TOK_PLUS
    cmp r13d, TOK_MINUSEQ; jne .Lpau_c2; mov r9d, TOK_MINUS; jmp .Lpau_mkbin
.Lpau_c2:
    cmp r13d, TOK_STAREQ;  jne .Lpau_c3; mov r9d, TOK_STAR;  jmp .Lpau_mkbin
.Lpau_c3:
    cmp r13d, TOK_SLASHEQ; jne .Lpau_mkbin; mov r9d, TOK_SLASH
.Lpau_mkbin:
    push rcx
    push r8
    push r9
    mov edi, NODE_BINARY
    mov esi, r12d
    call node_alloc
    pop r9
    pop r8
    pop rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], r9d
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], r8
    mov r12, rax            # final rhs
    jmp .Lpau_finish

.Lpau_pp:
    mov r13d, TOK_PLUS
    jmp .Lpau_incdec
.Lpau_mm:
    mov r13d, TOK_MINUS
.Lpau_incdec:
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    push rax                # lhs ident node
    mov edi, NODE_INT
    mov esi, r12d
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], 1
    push rax                # rhs 1 node
    mov edi, NODE_BINARY
    mov esi, r12d
    call node_alloc
    pop r8                  # 1
    pop rcx                 # ident
    mov dword ptr [rdx + NODE_OFF_EXTRA], r13d
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], r8
    mov r12, rax
    jmp .Lpau_finish

.Lpau_plain:
    call parse_expr
    cmp rax, -1
    je .Lpau_err
    mov r12, rax

.Lpau_finish:
    test r14d, r14d
    jz .Lpau_alloc
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
.Lpau_alloc:
    mov edi, NODE_ASSIGN
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lpau_ret
.Lpau_err:
    mov rax, -1
.Lpau_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_stmt() -> rax (node idx or -1)
parse_stmt:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    call peek_kind
    cmp eax, TOK_LET
    je .Lps_let
    cmp eax, TOK_CONST
    je .Lps_const
    cmp eax, TOK_UNSAFE
    je .Lps_unsafe
    cmp eax, TOK_RETURN
    je .Lps_return
    cmp eax, TOK_IF
    je .Lps_if
    cmp eax, TOK_WHILE
    je .Lps_while
    cmp eax, TOK_FOR
    je .Lps_for
    cmp eax, TOK_BREAK
    je .Lps_break
    cmp eax, TOK_CONTINUE
    je .Lps_continue
    cmp eax, TOK_LBRACE
    je .Lps_block

    # Assignment / compound update: IDENT (= | += | -= | *= | /= | ++ | --)
    cmp eax, TOK_IDENT
    jne .Lps_expr
    mov edi, 1
    call peek_kind_n
    mov edi, eax
    call is_assign_op
    test eax, eax
    jnz .Lps_assign
    jmp .Lps_expr

# --- unsafe { ... } OR unsafe let ... ---
.Lps_unsafe:
    call advance            # consume 'unsafe'
    call peek_kind
    cmp eax, TOK_LBRACE
    je .Lps_unsafe_block
    cmp eax, TOK_LET
    je .Lps_unsafe_let
    # Unexpected after unsafe
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_unsafe_body]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_unsafe_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov rax, -1
    jmp .Lps_ret

.Lps_unsafe_block:
    mov edi, FLAG_UNSAFE
    call parse_block
    jmp .Lps_ret

.Lps_unsafe_let:
    mov r12d, FLAG_UNSAFE
    jmp .Lps_let_common

.Lps_const:
    call advance            # consume 'const'
    mov r12d, FLAG_CONST
    jmp .Lps_let_after_kw

.Lps_let:
    xor r12d, r12d
.Lps_let_common:
    call advance            # consume 'let'
    call peek_kind
    cmp eax, TOK_MUT
    jne .Lps_let_after_kw
    or r12d, FLAG_MUT
    call advance
.Lps_let_after_kw:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lps_err
    mov rbx, rax            # var name tok

    # Optional ': type'
    mov r13d, TY_UNKNOWN
    call peek_kind
    cmp eax, TOK_COLON
    jne .Lps_let_eq
    call advance
    call parse_type_name
    mov r13d, eax
.Lps_let_eq:
    mov edi, TOK_ASSIGN
    lea rsi, [rip + .Lerr_exp_assign]
    call expect
    call parse_expr
    cmp rax, -1
    je .Lps_err
    mov r14, rax            # init expr node
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect

    mov edi, NODE_LET
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], r12d
    mov dword ptr [rdx + NODE_OFF_TYPE], r13d
    mov qword ptr [rdx + NODE_OFF_A], r14
    jmp .Lps_ret

# --- Assignment / Compound Update ---
.Lps_assign:
    mov edi, 1              # expect trailing ';'
    call parse_assign_or_update
    jmp .Lps_ret

# --- Return ---
.Lps_return:
    call advance
    mov rbx, rax            # 'return' tok
    mov r12, -1
    call peek_kind
    cmp eax, TOK_SEMI
    je .Lps_ret_semi
    call parse_expr
    mov r12, rax
.Lps_ret_semi:
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    mov edi, NODE_RETURN
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lps_ret

# --- If / Else ---
.Lps_if:
    call advance
    mov rbx, rax            # 'if' tok
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    call parse_expr
    mov r12, rax            # cond
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    xor edi, edi
    call parse_block
    mov r13, rax            # then block
    mov r14, -1             # else node
    call peek_kind
    cmp eax, TOK_ELSE
    jne .Lps_if_make
    call advance            # consume 'else'
    call peek_kind
    cmp eax, TOK_IF
    je .Lps_else_if
    xor edi, edi
    call parse_block
    mov r14, rax
    jmp .Lps_if_make
.Lps_else_if:
    call parse_stmt
    mov r14, rax
.Lps_if_make:
    mov edi, NODE_IF
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov qword ptr [rdx + NODE_OFF_C], r14
    jmp .Lps_ret

# --- While ---
.Lps_while:
    call advance
    mov rbx, rax            # 'while' tok
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    call parse_expr
    mov r12, rax            # cond
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    xor edi, edi
    call parse_block
    mov r13, rax            # body
    mov edi, NODE_WHILE
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    jmp .Lps_ret

# --- For Loop: both `for (let i of start..[=]end)` AND `for (init; cond; step)` ---
.Lps_for:
    call advance
    mov rbx, rax            # 'for' tok
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect

    # Detect safe range form: `let [mut] ident of ...`
    call peek_kind
    cmp eax, TOK_LET
    jne .Lpf_classic
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Lpf_chk_mut_of
    mov edi, 2
    call peek_tok_is_of
    test eax, eax
    jnz .Lpf_range
    jmp .Lpf_classic
.Lpf_chk_mut_of:
    cmp eax, TOK_MUT
    jne .Lpf_classic
    mov edi, 2
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Lpf_classic
    mov edi, 3
    call peek_tok_is_of
    test eax, eax
    jnz .Lpf_range

# Classic TS `for (init; cond; step) { ... }`
.Lpf_classic:
    # 1. Init (optional)
    mov r12, -1
    call peek_kind
    cmp eax, TOK_SEMI
    jne .Lpf_c_init
    call advance            # consume ';'
    jmp .Lpf_c_cond
.Lpf_c_init:
    call parse_stmt         # handles `let mut i = 0;` or `i = 0;` (consumes ';')
    mov r12, rax

.Lpf_c_cond:
    # 2. Condition (optional)
    mov r13, -1
    call peek_kind
    cmp eax, TOK_SEMI
    je .Lpf_c_cond_semi
    call parse_expr
    mov r13, rax
.Lpf_c_cond_semi:
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect

    # 3. Step (optional, NO trailing semicolon)
    mov r14, -1
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpf_c_rparen
    cmp eax, TOK_IDENT
    jne .Lpf_c_step_expr
    mov edi, 1
    call peek_kind_n
    mov edi, eax
    call is_assign_op
    test eax, eax
    jz .Lpf_c_step_expr
    xor edi, edi            # expect_semi = 0
    call parse_assign_or_update
    mov r14, rax
    jmp .Lpf_c_rparen
.Lpf_c_step_expr:
    mov rax, qword ptr [rip + p_pos]
    push rax
    call parse_expr
    pop rsi
    push rax
    mov edi, NODE_EXPR_STMT
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov r14, rax

.Lpf_c_rparen:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    xor edi, edi
    call parse_block
    push rax                # body block
    mov edi, NODE_FOR
    mov esi, ebx
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov qword ptr [rdx + NODE_OFF_C], r14
    mov qword ptr [rdx + NODE_OFF_D], rcx
    jmp .Lps_ret

# Safe range `for (let [mut] i of start..[=]end) { ... }`
.Lpf_range:
    call advance            # consume 'let'
    xor r12d, r12d          # var flags (0 = safe immutable by default)
    call peek_kind
    cmp eax, TOK_MUT
    jne .Lpf_r_ident
    or r12d, FLAG_MUT
    call advance
.Lpf_r_ident:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    mov rbx, rax            # loop variable ident tok idx
    call advance            # consume contextual 'of'

    call parse_expr
    mov r13, rax            # start expr

    xor r14d, r14d          # 0 = exclusive (..), 1 = inclusive (..=)
    call peek_kind
    cmp eax, TOK_DOTDOT
    je .Lpf_r_range_ok
    cmp eax, TOK_DOTDOTEQ
    jne .Lpf_r_range_err
    mov r14d, 1
.Lpf_r_range_ok:
    call advance            # consume '..' or '..='
    jmp .Lpf_r_end_expr
.Lpf_r_range_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_range]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_range_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Lpf_r_end_expr:
    call parse_expr
    push rax                # end expr
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    xor edi, edi
    call parse_block
    push rax                # body block

    mov edi, NODE_FOR_RANGE
    mov esi, ebx            # var ident tok
    call node_alloc
    pop r8                  # body
    pop r9                  # end
    mov dword ptr [rdx + NODE_OFF_FLAGS], r12d
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov qword ptr [rdx + NODE_OFF_B], r9
    mov qword ptr [rdx + NODE_OFF_C], r8
    jmp .Lps_ret

# --- Break / Continue ---
.Lps_break:
    call advance
    mov rbx, rax
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    mov edi, NODE_BREAK
    mov esi, ebx
    call node_alloc
    jmp .Lps_ret

.Lps_continue:
    call advance
    mov rbx, rax
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    mov edi, NODE_CONTINUE
    mov esi, ebx
    call node_alloc
    jmp .Lps_ret

.Lps_block:
    xor edi, edi
    call parse_block
    jmp .Lps_ret

# --- Expression Statement ---
.Lps_expr:
    mov rbx, qword ptr [rip + p_pos]
    call parse_expr
    cmp rax, -1
    je .Lps_err
    mov r12, rax
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    mov edi, NODE_EXPR_STMT
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lps_ret

.Lps_err:
    mov rax, -1
.Lps_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Expression Precedence Hierarchy
parse_expr:
    jmp parse_or

parse_or:
    push rbx
    push r12
    push r13
    call parse_and
    mov r12, rax
.Lpo_loop:
    call peek_kind
    cmp eax, TOK_OR
    jne .Lpo_done
    call advance
    mov rbx, rax            # op tok
    call parse_and
    mov r13, rax
    mov edi, NODE_BINARY
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_OR
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov r12, rax
    jmp .Lpo_loop
.Lpo_done:
    mov rax, r12
    pop r13
    pop r12
    pop rbx
    ret

parse_and:
    push rbx
    push r12
    push r13
    call parse_equality
    mov r12, rax
.Lpa_loop:
    call peek_kind
    cmp eax, TOK_AND
    jne .Lpa_done
    call advance
    mov rbx, rax
    call parse_equality
    mov r13, rax
    mov edi, NODE_BINARY
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_AND
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov r12, rax
    jmp .Lpa_loop
.Lpa_done:
    mov rax, r12
    pop r13
    pop r12
    pop rbx
    ret

parse_equality:
    push rbx
    push r12
    push r13
    push r14
    call parse_comparison
    mov r12, rax
.Lpeq_loop:
    call peek_kind
    cmp eax, TOK_EQ
    je .Lpeq_op
    cmp eax, TOK_NEQ
    jne .Lpeq_done
.Lpeq_op:
    mov r14d, eax
    call advance
    mov rbx, rax
    call parse_comparison
    mov r13, rax
    mov edi, NODE_BINARY
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov r12, rax
    jmp .Lpeq_loop
.Lpeq_done:
    mov rax, r12
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

parse_comparison:
    push rbx
    push r12
    push r13
    push r14
    call parse_term
    mov r12, rax
.Lpcmp_loop:
    call peek_kind
    cmp eax, TOK_LT
    je .Lpcmp_op
    cmp eax, TOK_LE
    je .Lpcmp_op
    cmp eax, TOK_GT
    je .Lpcmp_op
    cmp eax, TOK_GE
    jne .Lpcmp_done
.Lpcmp_op:
    mov r14d, eax
    call advance
    mov rbx, rax
    call parse_term
    mov r13, rax
    mov edi, NODE_BINARY
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov r12, rax
    jmp .Lpcmp_loop
.Lpcmp_done:
    mov rax, r12
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

parse_term:
    push rbx
    push r12
    push r13
    push r14
    call parse_factor
    mov r12, rax
.Lptm_loop:
    call peek_kind
    cmp eax, TOK_PLUS
    je .Lptm_op
    cmp eax, TOK_MINUS
    jne .Lptm_done
.Lptm_op:
    mov r14d, eax
    call advance
    mov rbx, rax
    call parse_factor
    mov r13, rax
    mov edi, NODE_BINARY
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov r12, rax
    jmp .Lptm_loop
.Lptm_done:
    mov rax, r12
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

parse_factor:
    push rbx
    push r12
    push r13
    push r14
    call parse_unary
    mov r12, rax
.Lpf_loop:
    call peek_kind
    cmp eax, TOK_STAR
    je .Lpf_op
    cmp eax, TOK_SLASH
    je .Lpf_op
    cmp eax, TOK_PERCENT
    jne .Lpf_done
.Lpf_op:
    mov r14d, eax
    call advance
    mov rbx, rax
    call parse_unary
    mov r13, rax
    mov edi, NODE_BINARY
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov r12, rax
    jmp .Lpf_loop
.Lpf_done:
    mov rax, r12
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

parse_unary:
    push rbx
    push r12
    call peek_kind
    cmp eax, TOK_MINUS
    je .Lpu_op
    cmp eax, TOK_BANG
    jne .Lpu_prim
.Lpu_op:
    mov r12d, eax
    call advance
    mov rbx, rax
    call parse_unary
    push rax
    mov edi, NODE_UNARY
    mov esi, ebx
    call node_alloc
    pop rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], r12d
    mov qword ptr [rdx + NODE_OFF_A], rcx
    pop r12
    pop rbx
    ret
.Lpu_prim:
    pop r12
    pop rbx
    jmp parse_primary

parse_primary:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    call peek_kind
    cmp eax, TOK_INT
    je .Lpp_int
    cmp eax, TOK_STRING
    je .Lpp_str
    cmp eax, TOK_TRUE
    je .Lpp_true
    cmp eax, TOK_FALSE
    je .Lpp_false
    cmp eax, TOK_IDENT
    je .Lpp_ident
    cmp eax, TOK_LPAREN
    je .Lpp_paren

    # Unexpected expression token -> E0002
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_expr]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_expr_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    mov rax, -1
    jmp .Lpp_ret

.Lpp_int:
    call advance
    mov rbx, rax
    mov r12, rax
    shl r12, TOK_SHIFT
    add r12, qword ptr [rip + g_toks]
    mov r13, qword ptr [r12 + TOK_OFF_IVAL]
    mov edi, NODE_INT
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], r13
    jmp .Lpp_ret

.Lpp_str:
    call advance
    mov rbx, rax
    mov rdi, rbx
    call decode_string_tok
    mov r12, rax            # decoded ptr
    mov r13, rdx            # decoded len
    mov edi, NODE_STR
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    jmp .Lpp_ret

.Lpp_true:
    call advance
    mov edi, NODE_BOOL
    mov esi, eax
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL
    mov qword ptr [rdx + NODE_OFF_A], 1
    jmp .Lpp_ret

.Lpp_false:
    call advance
    mov edi, NODE_BOOL
    mov esi, eax
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL
    mov qword ptr [rdx + NODE_OFF_A], 0
    jmp .Lpp_ret

.Lpp_ident:
    call advance
    mov rbx, rax            # ident tok idx
    call peek_kind
    cmp eax, TOK_LPAREN
    je .Lpp_call
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    jmp .Lpp_ret

.Lpp_call:
    call advance            # consume '('
    mov r12, -1             # arg head
    mov r13, -1             # arg tail
    xor r14d, r14d          # arg count
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpp_call_end
.Lpp_arg_loop:
    call parse_expr
    cmp rax, -1
    je .Lpp_call_end
    inc r14d
    cmp r12, -1
    jne .Lpp_arg_tail
    mov r12, rax
    mov r13, rax
    jmp .Lpp_arg_next
.Lpp_arg_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
.Lpp_arg_next:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpp_call_end
    call advance
    jmp .Lpp_arg_loop
.Lpp_call_end:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_CALL
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    jmp .Lpp_ret

.Lpp_paren:
    call advance            # consume '('
    call parse_expr
    mov rbx, rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov rax, rbx

.Lpp_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.section .rodata
.Lstr_main:     .asciz "main"
.Lkw_of:        .asciz "of"
.Lty_i64:       .asciz "i64"
.Lty_i32:       .asciz "i32"
.Lty_i16:       .asciz "i16"
.Lty_i8:        .asciz "i8"
.Lty_u64:       .asciz "u64"
.Lty_u32:       .asciz "u32"
.Lty_u16:       .asciz "u16"
.Lty_u8:        .asciz "u8"
.Lty_bool:      .asciz "bool"
.Lty_str:       .asciz "str"
.Lty_void:      .asciz "void"
.Lty_ptr:       .asciz "ptr"

.Lerr_p_code:           .asciz "E0002"
.Lerr_p_cause:          .asciz "syntax did not match the expected Luma grammar rule"
.Lerr_p_help:           .asciz "insert or fix the missing punctuation or keyword at the highlighted position"
.Lerr_exp_ident:        .asciz "expected an identifier"
.Lerr_exp_fn:           .asciz "expected 'fn' keyword"
.Lerr_exp_lparen:       .asciz "expected '('"
.Lerr_exp_rparen:       .asciz "expected ')'"
.Lerr_exp_lbrace:       .asciz "expected '{'"
.Lerr_exp_rbrace:       .asciz "expected '}'"
.Lerr_exp_colon:        .asciz "expected ':' before type annotation"
.Lerr_exp_assign:       .asciz "expected '=' in variable declaration"
.Lerr_exp_semi:         .asciz "expected ';' at end of statement"
.Lerr_exp_type:         .asciz "expected a valid type name (i64, u64, bool, str, void, ptr)"
.Lerr_type_help:        .asciz "use a built-in Luma type such as i64, i32, u64, bool, str, ptr, or void"
.Lerr_exp_unsafe_body:  .asciz "expected '{' or 'let' after 'unsafe'"
.Lerr_unsafe_help:      .asciz "write 'unsafe { ... }' for an unsafe block or 'unsafe let x = ...;' for an unsafe binding"
.Lerr_exp_expr:         .asciz "expected an expression"
.Lerr_expr_help:        .asciz "provide a literal, variable name, function call, or parenthesized expression"
.Lerr_exp_range:        .asciz "expected '..' or '..=' in range for-loop"
.Lerr_range_help:       .asciz "write 'for (let i of 0..10)' (exclusive) or 'for (let i of 0..=10)' (inclusive)"
