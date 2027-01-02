# compiler/frontend/parser/expr.inc — Expressions, precedence, primary & lambdas
# Parse all left-associative operators in one loop. An argument on the
# right consumes only operators that bind more tightly than its parent.
parse_expr:
    xor edi, edi
parse_binary:                   # edi = precedence of the enclosing operator
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14d, edi
    call parse_unary
    mov r12, rax
.Lbinary_loop:
    call peek_kind
    cmp eax, TOK_AS
    je .Lbinary_cast
    mov r13d, eax
    sub eax, TOK_PLUS
    cmp eax, TOK_PIPE_GT - TOK_PLUS
    ja .Lbinary_done
    lea rcx, [rip + .Lbinary_precedence]
    movzx r15d, byte ptr [rcx + rax]
    cmp r15d, r14d
    jbe .Lbinary_done
    call advance
    mov rbx, rax
    mov rax, qword ptr [rip + p_pos]
    push rax                        # save rhs start token index (for .Lbinary_pipe)
    mov edi, r15d
    call parse_binary
    pop rcx                         # rcx = rhs start token index
    cmp r13d, TOK_PIPE_GT
    je .Lbinary_pipe
    mov r15, rax
    mov edi, NODE_BINARY
    cmp r13d, TOK_QQ
    jne 1f
    mov edi, NODE_COALESCE
    xor r13d, r13d
1:  mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], r13d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r15
    mov r12, rax
    jmp .Lbinary_loop
.Lbinary_done:
    mov rax, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# Casts bind above every binary operator and take a type as their RHS.
.Lbinary_cast:
    call advance
    mov rbx, rax
    call parse_type_name
    mov r13d, eax
    mov edi, NODE_CAST
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r13d
    mov r12, rax
    jmp .Lbinary_loop

# Pipe expressions prepend the left operand to the call/method on the right.
.Lbinary_pipe:
    cmp rax, -1; je .Lbinary_done
    mov r15, rax                    # preserve rhs node
    xor r8d, r8d                    # rhs_paren: 1 = `(rhs)`, 2 = `(inner)?`
    mov rdx, qword ptr [rip + p_pos]
    cmp rcx, rdx
    jae 1f
    mov rax, rcx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_LPAREN
    jne 1f
    call p_find_close
    cmp rcx, -1
    je 1f
    mov rdx, qword ptr [rip + p_pos]
    dec rdx
    cmp rcx, rdx
    jne 2f
    mov r8d, 1
    jmp 1f
2:  dec rdx
    cmp rcx, rdx
    jne 1f
    lea rax, [rdx + 1]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_QUESTION
    jne 1f
    mov r8d, 2
1:  mov rdi, r12
    mov rsi, r15
    mov edx, ebx
    mov ecx, r8d
    call p_pipe_apply
    mov r12, rax
    jmp .Lbinary_loop

# p_pipe_apply(rdi=lhs_node, rsi=rhs_node, edx=pipe_tok, ecx=rhs_paren) -> rax=piped_node
p_pipe_apply:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov rax, rsi
    mov ebx, edx
    mov r13d, ecx                   # rhs_paren (0 = bare, 1 = outer `(...)`, 2 = `(...)?`)
    cmp r12, -1; je .Lppa_ret_lhs
    cmp rax, -1; je .Lppa_ret_lhs
    mov rcx, rax
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rcx + NODE_OFF_KIND]
    cmp edx, NODE_IDENT
    je .Lppa_ident
    cmp r13d, 1
    je .Lppa_ind
    cmp edx, NODE_TRY_OP
    je .Lppa_try
    test r13d, r13d
    jnz .Lppa_ind
    cmp edx, NODE_CALL
    je .Lppa_call
    cmp edx, NODE_METHOD
    je .Lppa_method
.Lppa_ind:
    # General callee expression (e.g. lambda, `lib.dbl`, `makeFn(3)(4)`, `(scaler(10))`): NODE_CALL_IND(rhs, [lhs])
    push rax
    mov edi, NODE_CALL_IND
    mov esi, ebx
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    jmp .Lppa_ret
.Lppa_ident:
    # Desugar `x |> name` into `NODE_CALL(name, [x])`
    mov esi, dword ptr [rcx + NODE_OFF_TOK]
    mov edi, NODE_CALL
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov qword ptr [rdx + NODE_OFF_C], 0
    mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    jmp .Lppa_ret
.Lppa_call:
    # Fixed-arity parser-tagged builtins cannot accept an extra piped argument (#703).
    mov edx, dword ptr [rcx + NODE_OFF_SYM]
    cmp edx, BUILTIN_INT_PARSE;       je .Lppa_arity_err
    cmp edx, BUILTIN_FLOAT_FROM_BITS; je .Lppa_arity_err
    cmp edx, BUILTIN_VEC_NEW;         je .Lppa_arity_err
    cmp edx, BUILTIN_VEC_ZEROED;      je .Lppa_arity_err
    cmp edx, BUILTIN_SB_NEW;          je .Lppa_arity_err
    # Desugar `x |> f(a, b)` into `f(x, a, b)`
    mov r8, qword ptr [rcx + NODE_OFF_A]
    mov r9, r12
    shl r9, NODE_SHIFT
    add r9, qword ptr [rip + g_nodes]
    mov dword ptr [r9 + NODE_OFF_NEXT], r8d
    mov qword ptr [rcx + NODE_OFF_A], r12
    inc dword ptr [rcx + NODE_OFF_EXTRA]
    jmp .Lppa_ret
.Lppa_arity_err:
    mov r13, rax
    mov edi, dword ptr [rcx + NODE_OFF_TOK]
    lea rsi, [rip + .Lerr_pipe_arity_code]
    lea rdx, [rip + .Lerr_pipe_arity_title]
    lea rcx, [rip + .Lerr_pipe_arity_cause]
    lea r8, [rip + .Lerr_pipe_arity_help]
    call diag_report
    mov rax, r13
    jmp .Lppa_ret
.Lppa_method:
    # Desugar `x |> obj.f(a, b)` into `obj.f(x, a, b)`
    mov r8, qword ptr [rcx + NODE_OFF_B]
    mov r9, r12
    shl r9, NODE_SHIFT
    add r9, qword ptr [rip + g_nodes]
    mov dword ptr [r9 + NODE_OFF_NEXT], r8d
    mov qword ptr [rcx + NODE_OFF_B], r12
    inc dword ptr [rcx + NODE_OFF_EXTRA]
    jmp .Lppa_ret
.Lppa_try:
    # Desugar `x |> f()?` into `(x |> f())?` and `x |> (f(a))?` into `(x |> (f(a)))?`
    mov r8d, r13d
    shr r8d, 1
    mov r13, rax
    mov rdi, r12
    mov rsi, qword ptr [rcx + NODE_OFF_A]
    mov edx, ebx
    mov ecx, r8d
    call p_pipe_apply
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov qword ptr [rcx + NODE_OFF_A], rax
    mov rax, r13
    jmp .Lppa_ret
.Lppa_ret_lhs:
    mov rax, r12
.Lppa_ret:
    pop r13
    pop r12
    pop rbx
    ret

# parse_unary: (- | ! | ~) unary | primary. `-` applied to an integer literal is folded
# into the literal so that e.g. `-128` is a valid i8 literal.
parse_unary:
    cmp rsp, qword ptr [rip + g_parse_floor]
    jb .Lp_too_deep
    call peek_kind
    cmp eax, TOK_MINUS
    je .Lpu_op
    cmp eax, TOK_BANG
    je .Lpu_op
    cmp eax, TOK_TILDE
    je .Lpu_op
    cmp eax, TOK_IDENT
    jne parse_primary
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    cmp esi, 5
    jne 2f
    lea rdx, [rip + .Lstr_await]
    call slice_eq_cstr
    test eax, eax
    jz 2f
    mov edi, 1
    call peek_kind_n
    # Parse await[i] as indexing. Resolve await(x) after name lookup.
    cmp eax, TOK_IDENT;    je .Lpu_await
    cmp eax, TOK_INT;      je .Lpu_await
    cmp eax, TOK_FLOAT;    je .Lpu_await
    cmp eax, TOK_STRING;   je .Lpu_await
    cmp eax, TOK_TPL_STR;  je .Lpu_await
    cmp eax, TOK_TPL_HEAD; je .Lpu_await
    cmp eax, TOK_TRUE;     je .Lpu_await
    cmp eax, TOK_FALSE;    je .Lpu_await
    cmp eax, TOK_BANG;     je .Lpu_await
    cmp eax, TOK_TILDE;    je .Lpu_await
2:  mov eax, TOK_IDENT
    jmp parse_primary
.Lpu_await:
    push rbx
    push r12
    call advance
    mov rbx, rax
    call parse_unary
    cmp rax, -1
    je .Lpu_ret
    push rax
    mov edi, NODE_AWAIT
    mov esi, ebx
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    jmp .Lpu_ret
.Lpu_op:
    push rbx
    push r12
    mov r12d, eax
    call advance
    mov rbx, rax
    call parse_unary
    cmp rax, -1
    je .Lpu_ret
    cmp r12d, TOK_MINUS
    jne .Lpu_make
    mov rcx, rax
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_FLOAT
    jne 1f
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lpu_make
    btc qword ptr [rcx + NODE_OFF_A], 63
    jmp .Lpu_ret
1:  cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne .Lpu_make
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lpu_make
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG
    jz .Lpu_neg_plain
    mov rdx, 0x8000000000000000
    cmp qword ptr [rcx + NODE_OFF_A], rdx
    jne .Lpu_negbig
    and dword ptr [rcx + NODE_OFF_FLAGS], ~FLAG_LIT_BIG     # -9223372036854775808 == i64.MIN
    jmp .Lpu_ret
.Lpu_negbig:
    or dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_NEGBIG
    jmp .Lpu_ret
.Lpu_neg_plain:
    neg qword ptr [rcx + NODE_OFF_A]
    # NEG leaves i64.MIN unchanged on overflow. Keep the outer minus for runtime checks.
    jo .Lpu_make
    jmp .Lpu_ret
.Lpu_make:
    push rax
    mov edi, NODE_UNARY
    mov esi, ebx
    call node_alloc
    pop rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], r12d
    mov qword ptr [rdx + NODE_OFF_A], rcx
.Lpu_ret:
    pop r12
    pop rbx
    ret

parse_primary:                 # eax = current token kind
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor r15d, r15d          # namespace tok + 1 for qualified calls (0 = bare call)

    cmp eax, TOK_IDENT
    je .Lpp_ident
    cmp eax, TOK_INT
    je .Lpp_int
    cmp eax, TOK_FLOAT
    je .Lpp_float
    cmp eax, TOK_STRING
    je .Lpp_str
    cmp eax, TOK_TPL_STR
    je .Lpp_str
    cmp eax, TOK_TPL_HEAD
    je .Lpp_tpl
    cmp eax, TOK_TRUE
    je .Lpp_true
    cmp eax, TOK_FALSE
    je .Lpp_false
    cmp eax, TOK_NULL
    je .Lpp_null
    cmp eax, TOK_LPAREN
    je .Lpp_paren
    cmp eax, TOK_LBRACKET
    je .Lpp_array

    # Unexpected expression token -> E0002
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_expr]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_expr_help]
    call diag_report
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
    mov ecx, FLAG_LIT
    test r13, r13
    jns .Lpp_int_flags
    or ecx, FLAG_LIT_BIG        # >= 2^63: only fits u64
.Lpp_int_flags:
    mov dword ptr [rdx + NODE_OFF_FLAGS], ecx
    jmp .Lpp_postfix

.Lpp_float:
    call advance
    mov rbx, rax
    mov r12, rax
    shl r12, TOK_SHIFT
    add r12, qword ptr [rip + g_toks]
    mov r13, qword ptr [r12 + TOK_OFF_IVAL]
    mov edi, NODE_FLOAT
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_F64
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    jmp .Lpp_postfix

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
    jmp .Lpp_postfix

.Lpp_tpl:
    # Desugar `a${e1}b${e2}c` -> left-associated str + e.toString() chain
    call advance
    mov rbx, rax                            # head tok
    mov rdi, rbx
    call decode_string_tok                  # rax=ptr, rdx=len
    mov r14, -1                             # acc node (-1 if empty prefix)
    test rdx, rdx
    jz .Lpp_tpl_loop
    mov r12, rax
    mov r13, rdx
    mov edi, NODE_STR
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov r14, rax
.Lpp_tpl_loop:
    mov r15, qword ptr [rip + p_pos]        # expr start tok
    call parse_expr
    cmp rax, -1
    je .Lpp_ret
    mov r12, rax                            # expr node
    # Wrap expr in synthetic NODE_METHOD(BUILTIN_TO_STRING)
    mov edi, NODE_METHOD
    mov esi, r15d
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], -1
    mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_TO_STRING
    mov r12, rax
    cmp r14, -1
    jne 1f
    mov r14, r12
    jmp 2f
1:  mov edi, NODE_BINARY
    mov esi, r15d
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov qword ptr [rdx + NODE_OFF_A], r14
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov r14, rax
2:  call peek_kind
    cmp eax, TOK_TPL_MID;  je 3f
    cmp eax, TOK_TPL_TAIL; je 3f
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_expr]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_expr_help]
    call diag_report
    mov rax, -1
    jmp .Lpp_ret
3:  mov r15d, eax                           # kind (MID or TAIL)
    call advance
    mov rbx, rax
    mov rdi, rbx
    call decode_string_tok                  # rax=ptr, rdx=len
    test rdx, rdx
    jz 4f
    mov r12, rax
    mov r13, rdx
    mov edi, NODE_STR
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r13
    mov r12, rax
    mov edi, NODE_BINARY
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov qword ptr [rdx + NODE_OFF_A], r14
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov r14, rax
4:  cmp r15d, TOK_TPL_MID
    je .Lpp_tpl_loop
    mov rax, r14
    jmp .Lpp_postfix

.Lpp_true:
    call advance
    mov edi, NODE_BOOL
    mov esi, eax
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL
    mov qword ptr [rdx + NODE_OFF_A], 1
    jmp .Lpp_postfix

.Lpp_false:
    call advance
    mov edi, NODE_BOOL
    mov esi, eax
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL
    mov qword ptr [rdx + NODE_OFF_A], 0
    jmp .Lpp_postfix

.Lpp_null:
    call advance
    mov edi, NODE_NULL
    mov esi, eax
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_NULL
    mov dword ptr [rdx + NODE_OFF_SYM], -1
    jmp .Lpp_ret

.Lpp_match:
    call parse_match_expr
    jmp .Lpp_postfix

.Lpp_ident:
    xor edi, edi
    call p_match_head
    test eax, eax
    jg .Lpp_match
    jz .Lpp_ident_plain
    # `match - x` and `match (x) op y` are ordinary expressions unless they own a block of arms.
    # Each nested match consumes its own block before the outer one can start.
    mov ebx, 1
    xor r12d, r12d                          # delimiter depth
    xor r13d, r13d                          # pending nested matches
1:  mov edi, ebx
    call peek_kind_n
    cmp eax, TOK_EOF; je .Lpp_ident_plain
    cmp eax, TOK_LPAREN; je 2f
    cmp eax, TOK_LBRACKET; je 2f
    cmp eax, TOK_RPAREN; je 3f
    cmp eax, TOK_RBRACKET; je 3f
    cmp eax, TOK_RBRACE; je 3f
    cmp eax, TOK_LBRACE; je 5f
    test r12d, r12d; jnz 4f
    cmp eax, TOK_SEMI; je .Lpp_ident_plain
    cmp eax, TOK_COMMA; je .Lpp_ident_plain
    cmp eax, TOK_FAT_ARROW; je .Lpp_ident_plain
    cmp eax, TOK_IDENT; jne 4f
    mov edi, ebx
    call p_match_head
    test eax, eax; jz 4f
    inc r13d
    jmp 4f
5:  test r12d, r12d; jnz 2f
    test r13d, r13d; jz .Lpp_match
    dec r13d
2:  inc r12d
    jmp 4f
3:  test r12d, r12d; jz .Lpp_ident_plain
    dec r12d
4:  inc rbx
    jmp 1b
.Lpp_ident_plain:
    call advance
    mov rbx, rax            # ident tok idx
    call peek_kind
    cmp eax, TOK_LPAREN
    je .Lpp_call
    cmp eax, TOK_LBRACKET
    je .Lpp_index
    cmp eax, TOK_LBRACE
    je .Lpp_try_struct_lit
    cmp eax, TOK_LT
    je .Lpp_try_vec_ctor
    cmp eax, TOK_DOT
    jne .Lpp_plain_ident
    # `StringBuilder.new()`, `Vec.new()`, `T.MIN`/`T.MAX`/`T.parse`, `Struct.SIZE`, or `Enum.Variant`
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_vec]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpp_vec_inferred_ctor
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_map]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpp_vec_inferred_ctor
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_set]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpp_vec_inferred_ctor
    call type_from_slice
    cmp eax, -1
    je .Lpp_dot_prop
    cmp eax, TY_SB
    je .Lpp_sb_ctor
    cmp eax, TY_ENUM_BASE
    jae .Lpp_enum_val
    cmp eax, TY_STRUCT_BASE
    jae .Lpp_struct_size
    cmp eax, TY_I64
    je .Lpp_limit
    cmp eax, TY_I8
    jb .Lpp_dot_prop
    cmp eax, TY_F64
    ja .Lpp_dot_prop
.Lpp_limit:
    mov r14d, eax           # type
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Lpp_dot_prop
    mov rax, qword ptr [rip + p_pos]
    inc rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r12, rax
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_max]
    call slice_eq_cstr
    lea r13, [rip + g_ty_max]
    test eax, eax
    jnz .Lpp_limit_consume
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_min]
    call slice_eq_cstr
    lea r13, [rip + g_ty_min]
    test eax, eax
    jnz .Lpp_limit_consume
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_parse]
    call slice_eq_cstr
    test eax, eax
    jz .Lpp_limit_chk_fb
    cmp r14d, TY_F32
    je .Lpp_dot_prop
    cmp r14d, TY_F64
    je .Lpp_dot_prop
    mov edi, 2
    call peek_kind_n
    cmp eax, TOK_LPAREN
    jne .Lpp_dot_prop
    call advance            # consume '.'
    call advance            # consume 'parse'
    jmp .Lpp_int_parse
.Lpp_limit_chk_fb:
    cmp r14d, TY_F32
    je 1f
    cmp r14d, TY_F64
    jne .Lpp_dot_prop
1:  mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_from_bits]
    call slice_eq_cstr
    test eax, eax
    jz .Lpp_dot_prop
    mov edi, 2
    call peek_kind_n
    cmp eax, TOK_LPAREN
    jne .Lpp_dot_prop
    call advance            # consume '.'
    call advance            # consume 'fromBits'
    jmp .Lpp_float_from_bits
.Lpp_limit_consume:
    call advance            # consume '.'
    call advance            # consume 'MIN'/'MAX'
.Lpp_limit_make:
    mov r13, qword ptr [r13 + r14 * 8]
    mov edi, NODE_INT
    cmp r14d, TY_F32
    jb 1f
    mov edi, NODE_FLOAT
1:  mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], r13
    jmp .Lpp_postfix

# `i64.parse(s)` / `u16.parse(s)` -> NODE_CALL with SYM=BUILTIN_INT_PARSE, AUX=target int type
.Lpp_int_parse:
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    call parse_expr
    mov r12, rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_CALL
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_INT_PARSE
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    jmp .Lpp_postfix

# `f64.fromBits(bits)` / `f32.fromBits(bits)` -> NODE_CALL with SYM=BUILTIN_FLOAT_FROM_BITS, AUX=TY_F64/TY_F32
.Lpp_float_from_bits:
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    call parse_expr
    mov r12, rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_CALL
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_FLOAT_FROM_BITS
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    jmp .Lpp_postfix

# `Vec<T>.new()`, `Map<K, V>.new()`, `Set<T>.new()` -> NODE_CALL(SYM=BUILTIN_VEC_NEW, AUX=type)
.Lpp_try_vec_ctor:
    mov rax, rbx; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    lea rdx, [rip + .Lstr_vec]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax
    jnz .Lpp_do_vec_ctor
    push rdi; push rsi
    lea rdx, [rip + .Lstr_map]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax
    jnz .Lpp_do_map_ctor
    push rdi; push rsi
    lea rdx, [rip + .Lstr_set]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax
    jnz .Lpp_do_set_ctor
    # Generic struct literal: `Pair<i64, str> { first: 1, second: "ok" }`
    push rdi; push rsi
    call gstruct_find
    pop rsi; pop rdi
    cmp eax, -1
    jne .Lpp_do_gstruct_lit
    # Explicit generic function call: `maxOf<i64>(a, b)`
    call p_check_generic_call
    test eax, eax
    jnz .Lpp_do_gfn_call
    jmp .Lpp_plain_ident
.Lpp_do_gstruct_lit:
    mov r14d, eax                           # gsid
    sub rsp, 32
    call advance                            # consume '<'
    xor r12d, r12d
1:  cmp r12d, 4; jae 2f
    call parse_type_name
    mov dword ptr [rsp + r12 * 4], eax
    inc r12d
    call peek_kind
    cmp eax, TOK_COMMA; jne 2f
    call advance; jmp 1b
2:  call expect_gt
    call peek_kind
    cmp eax, TOK_DOT
    je .Lpp_gstruct_dot
    mov edi, r14d
    mov rsi, rsp
    mov edx, r12d
    call gstruct_instantiate
    add rsp, 32
    cmp eax, -1; je .Lpp_ev_err
    mov r14d, eax                           # concrete TY_STRUCT_BASE + sid
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1; je .Lpp_ev_err
    jmp .Lpp_sl_body
.Lpp_gstruct_dot:
    # `Pair<i64, i64>.SIZE` (#838)
    xor ecx, ecx
3:  cmp ecx, r12d
    jae 4f
    test dword ptr [rsp + rcx * 4], TY_TPARAM_FLAG
    jnz .Lpp_gstruct_tparam_size
    inc ecx
    jmp 3b
4:  mov edi, r14d
    mov rsi, rsp
    mov edx, r12d
    call gstruct_instantiate
    add rsp, 32
    cmp eax, -1; je .Lpp_ev_err
    mov r14d, eax                           # concrete TY_STRUCT_BASE + sid
    call advance                            # consume '.'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lpp_ev_err
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_size]
    call slice_eq_cstr
    test eax, eax
    jz .Lpp_prop_bad
    jmp .Lpp_struct_size_emit
.Lpp_gstruct_tparam_size:
    add rsp, 32
    call advance                            # consume '.'
    call peek_kind
    cmp eax, TOK_IDENT
    jne 5f
    call advance
5:  mov rdi, rbx
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_gstruct_tsize]
    lea rcx, [rip + .Lerr_gstruct_tsize_cause]
    lea r8, [rip + .Lerr_gstruct_tsize_help]
    call diag_report
    mov rax, -1
    jmp .Lpp_ret
.Lpp_do_gfn_call:
    call advance                            # consume '<'
    mov rax, qword ptr [rip + g_call_targ_cnt]
    cmp rax, CALL_TARG_MAX; jb 88f
    lea rdx, [rip + .Lerr_targs_full]
    jmp .Lp_fatal
88:
    inc qword ptr [rip + g_call_targ_cnt]
    push rax                                # [rsp] = targ_slot_idx
    imul r12, rax, 24
    lea rax, [rip + g_call_targs]
    add r12, rax
    xor r13d, r13d
1:  cmp r13d, 4; jae 2f
    call parse_type_name
    mov dword ptr [r12 + 4 + r13 * 4], eax
    inc r13d
    call peek_kind
    cmp eax, TOK_COMMA; jne 2f
    call advance; jmp 1b
2:  mov dword ptr [r12 + 0], r13d           # ntargs
    call expect_gt
    pop rax
    inc rax                                 # slot_idx + 1 (0 = no explicit targs)
    push rax
    jmp .Lpp_call_args
.Lpp_do_vec_ctor:
    call advance            # consume '<'
    call parse_type_name
    push rbx                # preserve ident tok idx
    mov ebx, eax
    call pt_check_vec_elem
    mov r14d, ebx
    pop rbx
    call expect_gt
    test r14d, TY_TPARAM_FLAG
    jz 1f
    add r14d, 0x100         # Vec<T> generic placeholder
    jmp 2f
1:  mov edi, r14d
    call ty_make_vec
    mov r14d, eax
2:  mov edi, TOK_DOT
    lea rsi, [rip + .Lerr_exp_dot]
    call expect
    jmp .Lpp_vec_new_finish
.Lpp_do_map_ctor:
    call advance            # consume '<'
    call parse_type_name
    push rbx
    mov ebx, eax
    call pt_check_elem
    mov r14d, ebx           # K
    mov edi, TOK_COMMA
    lea rsi, [rip + .Lerr_exp_comma]
    call expect
    call parse_type_name
    mov ebx, eax
    call pt_check_elem      # V in ebx
    shl r14d, 16
    shl ebx, 24
    or r14d, ebx
    or r14d, TY_MAP
    pop rbx
    mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    call expect
    mov edi, TOK_DOT
    lea rsi, [rip + .Lerr_exp_dot]
    call expect
    jmp .Lpp_vec_new_finish
.Lpp_do_set_ctor:
    call advance            # consume '<'
    call parse_type_name
    push rbx
    mov ebx, eax
    call pt_check_elem
    mov r14d, ebx
    shl r14d, 16
    or r14d, TY_SET
    pop rbx
    mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    call expect
    mov edi, TOK_DOT
    lea rsi, [rip + .Lerr_exp_dot]
    call expect
    jmp .Lpp_vec_new_finish

.Lpp_vec_inferred_ctor:
    mov r14d, TY_UNKNOWN    # inferred from `let v: Vec<T> = Vec.new();`
    jmp .Lpp_try_unparam_ctor

.Lpp_sb_ctor:
    mov r14d, TY_SB
.Lpp_try_unparam_ctor:
    # Only treat unparameterized `Vec/Map/Set/StringBuilder.m(...)` as a constructor when `m` is valid
    # (`new`, or `zeroed` for `Vec`) and followed by `(`. Otherwise fall back to `.Lpp_dot_prop`
    # so variables named `Set`/`Map`/`Vec` allow field/method access and bad names fail at `m` in sema.
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Lpp_dot_prop
    mov edi, 2
    call peek_kind_n
    cmp eax, TOK_LPAREN
    jne .Lpp_dot_prop
    mov rax, qword ptr [rip + p_pos]
    inc rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r12, rax
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_new]
    call slice_eq_cstr
    test eax, eax
    jnz 1f
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_zeroed]
    call slice_eq_cstr
    test eax, eax
    jz .Lpp_dot_prop
    # `zeroed` is only valid on `Vec`
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_vec]
    call slice_eq_cstr
    test eax, eax
    jz .Lpp_dot_prop
1:  call advance            # consume '.'
.Lpp_vec_new_finish:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    mov r15d, eax           # save method name tok
    cmp r15d, -1
    je .Lpp_ctor_err
    mov rax, r15
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_new]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpp_vec_new_is_new
    lea rdx, [rip + .Lstr_zeroed]
    call slice_eq_cstr
    test eax, eax
    jz .Lpp_ctor_bad
    # `zeroed` is only valid on `Vec` (not `Map`, `Set`, or `StringBuilder`)
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_vec]
    call slice_eq_cstr
    test eax, eax
    jz .Lpp_ctor_bad
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    call parse_expr
    mov r15, rax            # length expr
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_CALL
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_ZEROED
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    jmp .Lpp_postfix
.Lpp_vec_new_is_new:
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
.Lpp_vec_new_plain:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_CALL
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], -1
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov ecx, BUILTIN_VEC_NEW
    cmp r14d, TY_SB
    jne 1f
    mov ecx, BUILTIN_SB_NEW
1:  mov dword ptr [rdx + NODE_OFF_SYM], ecx
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    jmp .Lpp_postfix
.Lpp_ctor_bad:
    mov rdi, r15
    lea rsi, [rip + .Lerr_ctor_code]
    lea rdx, [rip + .Lerr_ctor_title]
    lea rcx, [rip + .Lerr_ctor_cause]
    lea r8, [rip + .Lerr_ctor_help]
    call diag_report
    # Skip optional `(...)` argument list to avoid cascading syntax errors
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpp_ctor_err
    call advance
    mov ecx, 1
1:  test ecx, ecx; jz .Lpp_ctor_err
    call peek_kind
    cmp eax, TOK_EOF; je .Lpp_ctor_err
    cmp eax, TOK_LPAREN; jne 2f
    inc ecx; jmp 3f
2:  cmp eax, TOK_RPAREN; jne 3f
    dec ecx
3:  push rcx; call advance; pop rcx
    jmp 1b
.Lpp_ctor_err:
    mov rax, -1
    jmp .Lpp_ret

# `EnumName.Variant` or `EnumName.Variant(arg0, arg1, ...)`
.Lpp_enum_val:
    mov r14d, eax           # TY_ENUM_BASE + eid
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Lpp_dot_prop
    mov rax, qword ptr [rip + p_pos]
    inc rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r14d
    sub edi, TY_ENUM_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call enum_find_variant
    cmp eax, -1
    je .Lpp_dot_prop
    mov r15d, eax           # ev_idx
    call advance            # consume '.'
    call advance            # consume variant ident
    mov rbx, rax            # variant name tok
    mov r12, -1             # arg head
    xor r8d, r8d            # argc
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpp_ev_make
    call advance            # consume '('
    call parse_arg_list
    mov r12, rax
    mov r8d, edx
.Lpp_ev_make:
    push r8
    mov edi, NODE_ENUM_VAL
    mov esi, ebx
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_D], r8
    mov rcx, r15
    shl rcx, EVAR_SHIFT
    lea r9, [rip + g_evars]
    mov ecx, dword ptr [r9 + rcx + EVAR_OFF_TAG]
    mov dword ptr [rdx + NODE_OFF_EXTRA], ecx
    mov dword ptr [rdx + NODE_OFF_AUX], r15d
    jmp .Lpp_ret
.Lpp_ev_err:
    mov rax, -1
    jmp .Lpp_ret

# `StructName.SIZE` -> compile-time byte size (i64 literal), or fall back to `.Lpp_dot_prop`
.Lpp_struct_size:
    mov r14d, eax           # TY_STRUCT_BASE + sid
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Lpp_dot_prop
    mov rax, qword ptr [rip + p_pos]
    inc rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_size]
    call slice_eq_cstr
    test eax, eax
    jz .Lpp_dot_prop
    call advance            # consume '.'
    call advance            # consume 'SIZE'
.Lpp_struct_size_emit:
    sub r14d, TY_STRUCT_BASE
    shl r14, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov r13d, dword ptr [rcx + r14 + STRUCT_OFF_SIZE]
    mov edi, NODE_INT
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], r13
    jmp .Lpp_postfix

# `StructName { field: expr, ... }` (only when ident is a declared struct type name)
.Lpp_try_struct_lit:
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    mov edx, dword ptr [rip + p_mod]
    call struct_find_mod
    cmp eax, -1
    je .Lpp_plain_ident
    add eax, TY_STRUCT_BASE
    mov r14d, eax           # TY_STRUCT_BASE + sid
    call advance            # consume '{'
.Lpp_sl_body:
    mov r12, -1             # field init head
    mov r13, -1             # field init tail
    xor ecx, ecx
    push rcx                # [rsp] = init count
.Lpp_sl_loop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpp_sl_close
    cmp eax, TOK_EOF
    je .Lpp_sl_close
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpp_sl_close
    push rax                # field name tok
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    call parse_expr
    mov r8, rax             # val expr
    pop rsi                 # field name tok
    push r8
    mov edi, NODE_FIELD_INIT
    call node_alloc
    pop r8
    mov qword ptr [rdx + NODE_OFF_A], r8
    inc qword ptr [rsp]
    cmp r12, -1
    jne .Lpp_sl_tail
    mov r12, rax
    mov r13, rax
    jmp .Lpp_sl_next
.Lpp_sl_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
.Lpp_sl_next:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpp_sl_close
    call advance
    jmp .Lpp_sl_loop
.Lpp_sl_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    pop r8                  # init count
    push r8
    mov edi, NODE_STRUCT_LIT
    mov esi, ebx
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_D], r8
    jmp .Lpp_postfix

# `xs[index]` or `xs[start..end]`
.Lpp_index:
    call advance            # '['
    call parse_expr
    mov r12, rax
    call peek_kind
    cmp eax, TOK_DOTDOT
    je .Lpp_index_slice
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov edi, NODE_INDEX
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lpp_postfix
.Lpp_index_slice:
    call advance            # consume '..'
    call parse_expr
    mov r13, rax            # end expr
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    mov r14, rax            # base_node
    mov edi, NODE_SLICE_EXPR
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r14
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov qword ptr [rdx + NODE_OFF_C], r13
    jmp .Lpp_postfix

# `xs.len()`, `ns.method(args...)`, or `ident.field[.field2...]`
.Lpp_dot_prop:
    call advance            # '.'
    call peek_kind
    cmp eax, TOK_IDENT
    jne .Lpp_prop_err
    call advance
    mov r14, rax            # member ident tok idx
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpp_field_from_ident
    # Has '(' -> `xs.len()` only when immediately followed by `)`, else `ns.method(args...)`
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_RPAREN
    jne .Lpp_qual_call
    mov rax, r14
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_len]
    call slice_eq_cstr
    test eax, eax
    jnz .Lpp_len_ok
.Lpp_qual_call:
    # Qualified namespace/method call: `ns.method(args...)`
    lea r15, [rbx + 1]      # ns_tok + 1
    mov rbx, r14            # method tok idx
    jmp .Lpp_call
.Lpp_field_from_ident:
    # Qualified namespace struct literal `ns.Struct { ... }`, enum value `ns.Enum.Variant`, or `ns.Struct.SIZE` (#69)
    cmp eax, TOK_LBRACE
    je .Lpp_ns_try_type
    cmp eax, TOK_DOT
    jne .Lpp_field_plain
.Lpp_ns_try_type:
    mov r12d, eax                           # save next token kind (TOK_LBRACE or TOK_DOT)
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    mov edx, dword ptr [rip + p_mod]
    call imp_find_ns_target
    test eax, eax
    js .Lpp_field_plain
    mov r13d, eax                           # target_mod
    mov rax, r14
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    mov edx, r13d
    cmp r12d, TOK_LBRACE
    je .Lpp_ns_struct_lit
    # TOK_DOT: check enum in target_mod, then struct.SIZE
    push rdi
    push rsi
    call enum_find_in_mod
    pop rsi
    pop rdi
    cmp eax, -1
    jne .Lpp_ns_enum_hit
    mov edx, r13d
    call struct_find_in_mod
    cmp eax, -1
    je .Lpp_field_plain
    mov r12d, eax                           # sid
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Lpp_field_plain
    mov rax, qword ptr [rip + p_pos]
    inc rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_size]
    call slice_eq_cstr
    test eax, eax
    jz .Lpp_field_plain
    lea rcx, [rip + g_struct_exported]
    cmp byte ptr [rcx + r12], 0
    jne 1f
    mov rdi, r14
    call .Lpp_report_priv_type
1:  mov rbx, r14
    lea eax, [r12d + TY_STRUCT_BASE]
    jmp .Lpp_struct_size
.Lpp_ns_enum_hit:
    mov r12d, eax                           # eid
    lea rcx, [rip + g_enum_exported]
    cmp byte ptr [rcx + r12], 0
    jne 1f
    mov rdi, r14
    call .Lpp_report_priv_type
1:  mov rbx, r14
    lea eax, [r12d + TY_ENUM_BASE]
    jmp .Lpp_enum_val
.Lpp_ns_struct_lit:
    call struct_find_in_mod
    cmp eax, -1
    je .Lpp_field_plain
    mov r12d, eax                           # sid
    lea rcx, [rip + g_struct_exported]
    cmp byte ptr [rcx + r12], 0
    jne 1f
    mov rdi, r14
    call .Lpp_report_priv_type
1:  mov rbx, r14
    lea r14d, [r12d + TY_STRUCT_BASE]
    call advance                            # consume '{'
    jmp .Lpp_sl_body
.Lpp_report_priv_type:
    lea rsi, [rip + .Lerr_priv_type_code]
    lea rdx, [rip + .Lerr_priv_type_title]
    lea rcx, [rip + .Lerr_priv_type_cause]
    lea r8, [rip + .Lerr_priv_type_help]
    jmp diag_report
.Lpp_field_plain:
    # Build NODE_FIELD(NODE_IDENT(rbx), field_tok=r14), then allow chained `.field`
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    push rax
    mov edi, NODE_FIELD
    mov esi, r14d
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], rcx
    jmp .Lpp_postfix
.Lpp_prop_bad:
    dec qword ptr [rip + p_pos]
.Lpp_prop_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_prop]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_prop_help]
    call diag_report
    mov rax, -1
    jmp .Lpp_ret
.Lpp_len_ok:
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov edi, NODE_LEN
    mov esi, ebx
    call node_alloc
    jmp .Lpp_postfix

# `[a, b, c]` or `[value; count]`
.Lpp_array:
    call advance
    mov rbx, rax
    call peek_kind
    cmp eax, TOK_RBRACKET
    je .Lpp_arr_empty
    call parse_expr
    mov r12, rax            # head
    mov r13, rax            # tail
    mov r14d, 1             # count
    call peek_kind
    cmp eax, TOK_SEMI
    je .Lpp_arr_repeat
.Lpp_arr_loop:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpp_arr_close
    call advance
    call peek_kind
    cmp eax, TOK_RBRACKET   # trailing comma
    je .Lpp_arr_close
    call parse_expr
    cmp rax, -1
    je .Lpp_arr_close
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
    inc r14d
    jmp .Lpp_arr_loop
.Lpp_arr_close:
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov edi, NODE_ARRAY_LIT
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    jmp .Lpp_postfix
.Lpp_arr_repeat:
    call advance            # ';'
    call peek_kind
    cmp eax, TOK_INT
    jne .Lpp_arr_len_err
    call advance
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_IVAL]
    cmp r14, 1
    jb .Lpp_arr_len_err_prev
    cmp r14, 65535
    ja .Lpp_arr_len_err_prev
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov edi, NODE_ARRAY_LIT
    mov esi, ebx
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_ARR_REPEAT
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    jmp .Lpp_postfix
.Lpp_arr_len_err_prev:
    dec qword ptr [rip + p_pos]
.Lpp_arr_len_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_arr_len]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_arr_len_help]
    call diag_report
    mov rax, -1
    jmp .Lpp_ret
.Lpp_arr_empty:
    mov rdi, rbx
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_arr_empty]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_arr_len_help]
    call diag_report
    call advance
    mov rax, -1
    jmp .Lpp_ret

.Lpp_plain_ident:
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    jmp .Lpp_postfix

.Lpp_call:
    push 0                  # [rsp] = explicit generic call_targs slot + 1 (0 = none)
.Lpp_call_args:
    call advance            # consume '('
    call parse_arg_list
    mov r12, rax
    mov r14d, edx
    mov edi, NODE_CALL
    mov esi, ebx
    call node_alloc
    pop rcx
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r15
    mov qword ptr [rdx + NODE_OFF_C], rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    jmp .Lpp_postfix

# p_match_head(rdi=identifier offset): 1 for a match, 0 for an ordinary
# name, -1 for the ambiguous `match -` or `match (...)` prefix. Leave p_pos unchanged.
p_match_head:
    mov rax, qword ptr [rip + p_pos]
    add rax, rdi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    cmp esi, 5; jne 8f
    push rdi
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    lea rdx, [rip + .Lstr_match]
    call slice_eq_cstr
    pop rdi
    test eax, eax; jz 8f
    inc rdi
    call peek_kind_n
    cmp eax, TOK_MINUS; je 7f
    cmp eax, TOK_BANG; je 6f
    cmp eax, TOK_TILDE; je 6f
    cmp eax, TOK_IDENT; je 6f
    cmp eax, TOK_INT; je 6f
    cmp eax, TOK_FLOAT; je 6f
    cmp eax, TOK_STRING; je 6f
    cmp eax, TOK_TRUE; je 6f
    cmp eax, TOK_FALSE; je 6f
    cmp eax, TOK_LPAREN; jne 8f
    # `match(...)` followed immediately by `{` is definitely a match;
    # otherwise scan for an own `{` (e.g. `match (a + 1) * 2 { ... }`).
    mov rcx, qword ptr [rip + p_pos]
    add rcx, rdi
    call p_find_close
    cmp rcx, -1; je 8f
    mov rdi, rcx
    sub rdi, qword ptr [rip + p_pos]
    inc rdi
    call peek_kind_n
    # A closing delimiter or terminator cannot start a match arm block.
    # Avoid a second scan of the entire suffix for nested calls named match.
    cmp eax, TOK_RPAREN; je 8f
    cmp eax, TOK_RBRACKET; je 8f
    cmp eax, TOK_RBRACE; je 8f
    cmp eax, TOK_COMMA; je 8f
    cmp eax, TOK_SEMI; je 8f
    cmp eax, TOK_EOF; je 8f
    cmp eax, TOK_LBRACE; jne 7f
6:  mov eax, 1
    ret
7:  mov eax, -1
    ret
8:  xor eax, eax
    ret

# p_find_close(rcx=token of an opening '(') -> rcx (token of its ')', or -1). Keeps the other
# registers except rax and rdx. The first long search records every pair up to the end, so that
# deeply nested parentheses are not searched again and again.
p_find_close:
    push r8
    push r9
    mov r8, qword ptr [rip + g_tok_count]
    cmp r8, qword ptr [rip + p_close_end]; jne 1f
    mov r9, rcx
    sub r9, qword ptr [rip + p_close_base]; jae 7f
1:  mov r9, rcx
    mov edx, 1                              # depth
2:  inc r9
    cmp r9, r8; jae 8f
    mov rax, r9
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_LPAREN; jne 3f
    inc edx
    jmp 4f
3:  cmp eax, TOK_RPAREN; jne 4f
    dec edx
    jz 6f
4:  mov rax, r9
    sub rax, rcx
    cmp rax, 4096; jb 2b
    call p_pair_parens
    xor r9d, r9d
7:  mov rcx, qword ptr [rip + p_close_tab]
    movsxd r9, dword ptr [rcx + r9 * 4]
    cmp r9, -1; je 8f
    add r9, qword ptr [rip + p_close_base]
6:  mov rcx, r9
    jmp 9f
8:  mov rcx, -1
9:  pop r9
    pop r8
    ret

# p_pair_parens(rcx=first token, r8=token count): fill p_close_tab. An entry of an open '(' holds
# the one around it until its ')' is found.
p_pair_parens:
    push rbx
    push rsi
    push rdi
    push rcx
    push r8
    push r10
    push r11
    mov rbx, r8
    sub rbx, rcx                            # tokens to cover
    mov qword ptr [rip + p_close_base], rcx
    mov qword ptr [rip + p_close_end], r8
    cmp rbx, qword ptr [rip + p_close_cap]; jbe 1f
    lea rdi, [rbx * 4]
    call sys_mmap_anon
    mov qword ptr [rip + p_close_tab], rax
    mov qword ptr [rip + p_close_cap], rbx
1:  mov rdi, qword ptr [rip + p_close_tab]
    mov rsi, qword ptr [rip + p_close_base]
    shl rsi, TOK_SHIFT
    add rsi, qword ptr [rip + g_toks]
    mov edx, -1                             # innermost open '('
    xor ecx, ecx
2:  cmp rcx, rbx; jae 5f
    mov eax, dword ptr [rsi + TOK_OFF_KIND]
    cmp eax, TOK_LPAREN; jne 3f
    mov dword ptr [rdi + rcx * 4], edx
    mov edx, ecx
    jmp 4f
3:  cmp eax, TOK_RPAREN; jne 4f
    cmp edx, -1; je 4f
    mov eax, edx
    mov edx, dword ptr [rdi + rax * 4]
    mov dword ptr [rdi + rax * 4], ecx
4:  inc rcx
    add rsi, TOK_SIZE
    jmp 2b
5:  cmp edx, -1; je 6f                      # the rest are never closed
    mov eax, edx
    mov edx, dword ptr [rdi + rax * 4]
    mov dword ptr [rdi + rax * 4], -1
    jmp 5b
6:  pop r11
    pop r10
    pop r8
    pop rcx
    pop rdi
    pop rsi
    pop rbx
    ret

# p_is_lambda() -> eax (1 if `(...) =>` or `(...): T =>` starts at p_pos == '('; zero side effects)
p_is_lambda:
    mov rcx, qword ptr [rip + p_pos]
    call p_find_close
    cmp rcx, -1; je 9f
    inc rcx                                 # token immediately after matching ')'
    cmp rcx, qword ptr [rip + g_tok_count]
    jae 9f
    mov rax, rcx; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_FAT_ARROW; je 7f
    cmp eax, TOK_COLON; jne 9f
    # Optional explicit return type `: Type =>`: scan ahead for `=>` before `;`/`{`/`}`/EOF
4:  inc rcx
    cmp rcx, qword ptr [rip + g_tok_count]; jae 9f
    mov rax, rcx; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_FAT_ARROW; je 7f
    cmp eax, TOK_SEMI; je 9f
    cmp eax, TOK_LBRACE; je 9f
    cmp eax, TOK_RBRACE; je 9f
    cmp eax, TOK_EOF; je 9f
    jmp 4b
7:  mov eax, 1
    ret
9:  xor eax, eax
    ret

.Lpp_paren:
    call p_is_lambda
    test eax, eax
    jnz .Lpp_lambda
    call advance            # consume '('
    call parse_expr
    mov rbx, rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov rax, rbx
    jmp .Lpp_postfix

.Lpp_lambda:
    # Arrow lambda: `(x[: T], ...)[: R] => expr | { ... }`
    call advance                            # consume '('
    mov rbx, rax                            # start tok
    mov r12, -1                             # param head
    mov r13, -1                             # param tail
    xor r14d, r14d                          # nparams
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpp_lam_endp
.Lpp_lam_ploop:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lpp_lam_endp
    push rax                                # param name tok
    mov r8d, TY_UNKNOWN
    call peek_kind
    cmp eax, TOK_COLON
    jne 1f
    call advance
    call parse_type_name
    mov r8d, eax
1:  pop rsi                                 # param name tok
    push r8
    mov edi, NODE_PARAM
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    inc r14d
    cmp r12, -1
    jne 2f
    mov r12, rax
    mov r13, rax
    jmp 3f
2:  mov rcx, r13; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
3:  call peek_kind
    cmp eax, TOK_COMMA; jne .Lpp_lam_endp
    call advance
    call peek_kind
    cmp eax, TOK_RPAREN; je .Lpp_lam_endp
    cmp r14d, 4; jb .Lpp_lam_ploop
    # 5th parameter after 4: report one clear error and skip to matching ')' (#617)
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_lam_maxp]
    lea rcx, [rip + .Lerr_lam_maxp_cause]
    lea r8, [rip + .Lerr_lam_maxp_help]
    call diag_report
    mov ecx, 1
.Lpp_lam_skip:
    call peek_kind
    cmp eax, TOK_EOF; je .Lpp_lam_endp
    cmp eax, TOK_LPAREN; jne 31f
    inc ecx; jmp 33f
31: cmp eax, TOK_RPAREN; jne 32f
    dec ecx
    jz .Lpp_lam_endp
    jmp 33f
32: cmp ecx, 1; jne 33f
    cmp eax, TOK_SEMI; je .Lpp_lam_endp
    cmp eax, TOK_RBRACE; je .Lpp_lam_endp
33: push rcx; call advance; pop rcx
    jmp .Lpp_lam_skip
.Lpp_lam_endp:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov r15d, TY_UNKNOWN                    # optional explicit return type
    call peek_kind
    cmp eax, TOK_COLON
    jne 4f
    call advance
    call parse_type_name
    mov r15d, eax
4:  mov edi, TOK_FAT_ARROW
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    # Body: either `{ block }` or single expression (a closure has its own control-flow boundary)
    mov rax, qword ptr [rip + p_in_defer]
    push rax
    mov qword ptr [rip + p_in_defer], 0
    call peek_kind
    cmp eax, TOK_LBRACE
    je .Lpp_lam_block
    call parse_expr
    mov r8, rax                             # expr body
    mov r9d, FLAG_CLOSURE_EXPR
    jmp .Lpp_lam_make
.Lpp_lam_block:
    xor edi, edi
    call parse_block
    mov r8, rax                             # block body
    xor r9d, r9d
.Lpp_lam_make:
    pop rax
    mov qword ptr [rip + p_in_defer], rax
    push r8
    push r9
    mov edi, NODE_CLOSURE
    mov esi, ebx
    call node_alloc
    pop r9
    pop r8
    mov dword ptr [rdx + NODE_OFF_FLAGS], r9d
    mov qword ptr [rdx + NODE_OFF_A], r12
    mov qword ptr [rdx + NODE_OFF_B], r8
    mov qword ptr [rdx + NODE_OFF_C], r15
    mov dword ptr [rdx + NODE_OFF_EXTRA], r14d
    jmp .Lpp_postfix

# Postfix `.field`, `[index]`, `(args)`, and `?` chaining on expressions
.Lpp_postfix:
    mov rbx, rax
.Lpp_pf_loop:
    call peek_kind
    cmp eax, TOK_DOT
    je .Lpp_pf_dot
    cmp eax, TOK_LBRACKET
    je .Lpp_pf_index
    cmp eax, TOK_LPAREN
    je .Lpp_pf_call
    cmp eax, TOK_QUESTION
    jne .Lpp_pf_done
    call parse_check_defer_control
    call advance            # consume '?'
    mov esi, eax
    mov edi, NODE_TRY_OP
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lpp_pf_loop
.Lpp_pf_index:
    call advance            # consume '['
    mov r14, rax            # '[' tok
    call parse_expr
    mov r12, rax            # index / start expr
    call peek_kind
    cmp eax, TOK_DOTDOT
    je .Lpp_pf_slice
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov edi, NODE_INDEX
    mov esi, r14d
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    lea rcx, [rbx + 1]
    mov qword ptr [rdx + NODE_OFF_B], rcx   # base_expr + 1 (0 = plain ident in TOK)
    mov rbx, rax
    jmp .Lpp_pf_loop
.Lpp_pf_slice:
    call advance            # consume '..'
    call parse_expr
    mov r13, rax            # end expr
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov edi, NODE_SLICE_EXPR
    mov esi, r14d
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov qword ptr [rdx + NODE_OFF_C], r13
    mov rbx, rax
    jmp .Lpp_pf_loop
.Lpp_pf_call:
    # Indirect call chaining: `makeAdder(10)(5)`, `((x: i64) => x + 1)(5)`, `obj.cb(42)`
    call advance            # consume '('
    push rax                # lparen tok
    call parse_arg_list
    mov r12, rax
    mov r15d, edx
    pop rsi                 # lparen tok
    mov edi, NODE_CALL_IND
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r15d
    mov rbx, rax
    jmp .Lpp_pf_loop
.Lpp_pf_dot:
    call advance            # consume '.'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpp_pf_done
    mov r14, rax            # member tok idx
    call peek_kind
    cmp eax, TOK_LPAREN
    je .Lpp_pf_method
    mov esi, r14d
    mov edi, NODE_FIELD
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lpp_pf_loop
.Lpp_pf_method:
    call advance            # consume '('
    call parse_arg_list
    mov r12, rax
    mov r15d, edx
    mov edi, NODE_METHOD
    mov esi, r14d
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov qword ptr [rdx + NODE_OFF_B], r12
    mov dword ptr [rdx + NODE_OFF_EXTRA], r15d
    mov rbx, rax
    jmp .Lpp_pf_loop
.Lpp_pf_done:
    mov rax, rbx

.Lpp_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_arg_list() -> rax (arg list head node idx, or -1), edx (arg count)
# Assumes opening '(' was already consumed; consumes matching ')' and accepts a trailing comma.
parse_arg_list:
    push r12
    push r13
    push r14
    mov r12, -1                     # head
    mov r13, -1                     # tail
    xor r14d, r14d                  # argc
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpal_close
.Lpal_loop:
    call parse_expr
    cmp rax, -1
    je .Lpal_close
    inc r14d
    cmp r12, -1
    jne .Lpal_tail
    mov r12, rax
    mov r13, rax
    jmp .Lpal_next
.Lpal_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
.Lpal_next:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpal_close
    call advance
    call peek_kind
    cmp eax, TOK_RPAREN             # trailing comma: `f(a, b,)` (#705)
    je .Lpal_close
    jmp .Lpal_loop
.Lpal_close:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov rax, r12
    mov edx, r14d
    pop r14
    pop r13
    pop r12
    ret

# p_check_generic_call() -> eax (1 if `<type, ...>(` starts at p_pos, 0 otherwise; no side effects)
# Rejects multi-argument `<a, b>(` when no token inside `<...>` is a known type or active type param (#710).
p_check_generic_call:
    call p_is_generic_call
    test eax, eax
    jz .Lpgc_ret0
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, qword ptr [rip + p_pos]
    xor r13d, r13d                  # angle depth
    xor r14d, r14d                  # has_comma
    xor r15d, r15d                  # has_known_type
.Lpgc_loop:
    cmp r12, qword ptr [rip + g_tok_count]
    jae .Lpgc_done
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rbx, rax
    mov eax, dword ptr [rbx + TOK_OFF_KIND]
    cmp eax, TOK_LT
    jne 1f
    inc r13d
    jmp .Lpgc_next
1:  cmp eax, TOK_GT
    jne 2f
    dec r13d
    jle .Lpgc_done
    jmp .Lpgc_next
2:  cmp eax, TOK_SHR
    jne 3f
    sub r13d, 2
    jle .Lpgc_done
    jmp .Lpgc_next
3:  cmp eax, TOK_COMMA
    jne 4f
    cmp r13d, 1
    jne .Lpgc_next
    mov r14d, 1
    jmp .Lpgc_next
4:  cmp eax, TOK_READONLY
    jne 5f
    mov r15d, 1
    jmp .Lpgc_next
5:  cmp eax, TOK_IDENT
    jne .Lpgc_next
    test r15d, r15d
    jnz .Lpgc_next
    mov rdi, qword ptr [rbx + TOK_OFF_PTR]
    mov esi, dword ptr [rbx + TOK_OFF_LEN]
    call type_from_slice
    cmp eax, -1
    jne .Lpgc_is_type
    mov rdi, qword ptr [rbx + TOK_OFF_PTR]
    mov esi, dword ptr [rbx + TOK_OFF_LEN]
    call gstruct_find
    cmp eax, -1
    jne .Lpgc_is_type
    mov rdi, qword ptr [rbx + TOK_OFF_PTR]
    mov esi, dword ptr [rbx + TOK_OFF_LEN]
    call p_tparam_find
    cmp eax, -1
    jne .Lpgc_is_type
    mov rdi, qword ptr [rbx + TOK_OFF_PTR]
    mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_vec]
    call slice_eq_cstr
    test eax, eax
    jnz .Lpgc_is_type
    mov rdi, qword ptr [rbx + TOK_OFF_PTR]
    mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_map]
    call slice_eq_cstr
    test eax, eax
    jnz .Lpgc_is_type
    mov rdi, qword ptr [rbx + TOK_OFF_PTR]
    mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_set]
    call slice_eq_cstr
    test eax, eax
    jnz .Lpgc_is_type
    mov rdi, qword ptr [rbx + TOK_OFF_PTR]
    mov esi, dword ptr [rbx + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_result]
    call slice_eq_cstr
    test eax, eax
    jz .Lpgc_next
.Lpgc_is_type:
    mov r15d, 1
.Lpgc_next:
    inc r12
    jmp .Lpgc_loop
.Lpgc_done:
    mov eax, 1
    test r14d, r14d
    jz .Lpgc_pop
    mov eax, r15d
.Lpgc_pop:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lpgc_ret0:
    xor eax, eax
    ret

SEC_RODATA
.Lerr_pipe_arity_code:     .asciz "E0303"
.Lerr_pipe_arity_title:    .asciz "wrong number of arguments in function call"
.Lerr_pipe_arity_cause:    .asciz "the argument count passed here does not match the function parameter list"
.Lerr_pipe_arity_help:     .asciz "this constructor or parser takes a fixed argument list and cannot accept an extra piped value"
.Lerr_lam_maxp:            .asciz "closure can have at most 4 parameters"
.Lerr_lam_maxp_cause:      .asciz "closures in this compiler accept at most 4 parameters"
.Lerr_lam_maxp_help:       .asciz "reduce the number of parameters or group related values into a struct"
.Lerr_gstruct_tsize:       .asciz "cannot read SIZE of a generic struct with a type parameter"
.Lerr_gstruct_tsize_cause: .asciz "the byte size of a generic struct depends on concrete type arguments"
.Lerr_gstruct_tsize_help:  .asciz "use concrete types such as Pair<i64, i64>.SIZE"
SEC_TEXT

# parse_case_body() -> rax (NODE_BLOCK idx)
