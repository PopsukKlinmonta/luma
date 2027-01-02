# compiler/backend/x86_64/modules/opt_arith_scope.inc — Arith, switch/try, str-scope & bounds opt
# 0x40/0x80/0xC0 = lea rax, [rax + rax * 2/4/8] (c = 3/5/9), 0x100 | k = shift,
# 0x200 | k = shift minus input, 0x300 = c = 10 (`lea rax,[rax+rax*4]; add rax,rax`)
cg_mul_form:
    mov eax, 0x40
    cmp rdi, 3; je 9f
    mov eax, 0x80
    cmp rdi, 5; je 9f
    mov eax, 0xC0
    cmp rdi, 9; je 9f
    mov eax, 0x300
    cmp rdi, 10; je 9f
    cmp rdi, 7; jl 1f
    lea rcx, [rdi + 1]
    test rcx, rdi; jnz 1f
    bsf rax, rcx
    or eax, 0x200
    ret
1:
    xor eax, eax
    cmp rdi, 1; jle 9f
    lea rcx, [rdi - 1]
    test rcx, rdi
    jnz 9f
    bsf rax, rdi
    or eax, 0x100
9:  ret

# cg_mul_bound_check(r12=binary node, r13=lhs, r14=c > 1): when lhs (in rax) is known to stay on one
# side of the range where `lhs * c` overflows, check it with one compare against the bound:
# lhs > MAX / c, or lhs < -(2^63 / c). eax = 1 when emitted (rdx is clobbered)
cg_mul_bound_check:
    push rbx
    mov rdi, r13
    call cg_expr_range
    mov rbx, rax                            # lo
    mov r8, rdx                             # hi
    mov rax, 0x7FFFFFFFFFFFFFFF
    xor edx, edx
    div r14
    mov rcx, rax                            # MAX / c
    mov rax, 0x8000000000000000
    xor edx, edx
    div r14
    neg rax                                 # -(2^63 / c): the smallest lhs that does not overflow
    mov esi, 0x7E                           # jle skips the trap of `lhs > MAX / c`
    cmp rbx, rax
    jge 1f
    mov esi, 0x7D                           # jge skips the trap of `lhs < -(2^63 / c)`
    cmp r8, rcx
    mov rcx, rax
    mov eax, 0
    jg 9f                                   # both sides can overflow
1:  push rsi
    movsxd rax, ecx
    cmp rax, rcx
    jne 2f
    push rcx
    mov edi, 0x3D48; call emit_u16  # cmp rax, imm32
    pop rdi
    call emit_u32
    jmp 3f
2:  push rcx
    mov edi, 0xBA48; call emit_u16  # movabs rdx, bound; cmp rax, rdx
    pop rdi
    call emit_u64
    mov edi, 0xD03948; call emit_u24
3:  mov rdi, r12
    call cg_set_loc
    pop rdi
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap
    mov eax, 1
9:  pop rbx
    ret

# cg_emit_mul_form(edi=cg_mul_form result)
cg_emit_mul_form:
    push rbx
    mov ebx, edi
    cmp ebx, 0x300
    jne 3f
    mov edi, 0x80048D48; call emit_u32; mov edi, 0xC00148; call emit_u24  # lea rax, [rax + rax*4] ; add rax, rax
    pop rbx
    ret
3:  test ebx, 0x200
    jz 2f
    # For 2^k - 1 the shift may wrap even when the final product fits.
    # The checked path above tests the original product independently.
    mov edi, 0x48C18948; call emit_u32; mov edi, 0xE0C1; call emit_u16  # mov rcx, rax / shl rax, k
    movzx edi, bl; call emit_u8
    mov edi, 0xC82948; call emit_u24  # sub rax, rcx
    pop rbx
    ret
2:
    mov edi, 0x48; call emit_u8
    test ebx, 0x100
    jnz 1f
    mov edi, 0x48D; call emit_u16
    mov edi, ebx; call emit_u8
    pop rbx
    ret
1:  mov edi, 0xE0C1; call emit_u16
    movzx edi, bl; call emit_u8
    pop rbx
    ret

# cg_emit_norm_check(edi=type): for narrow types, trap unless rax is already in range
cg_emit_norm_check:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne cg_emit_wrap
    cmp edi, TY_I8
    jb 9f
    cmp edi, TY_U32
    ja 9f
    push rbx
    mov ebx, edi
    lea rax, [rip + .Lnorm_rcx]
    lea rdi, [rax + rbx * 4 - TY_I8 * 4]
    lea rax, [rip + .Lnorm_len]
    movzx esi, byte ptr [rax + rbx - TY_I8]
    call emit_bytes
    mov edi, 0xC13948; call emit_u24
    mov edi, 0x74
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap
    pop rbx
9:  ret

# cg_emit_wrap(edi=type): truncate rax to a narrow type (sign- or zero-extend)
cg_emit_wrap:
    cmp edi, TY_I8
    jb 9f
    cmp edi, TY_U32
    ja 9f
    mov ecx, edi
    lea rax, [rip + .Lnorm_rax]
    lea rdi, [rax + rcx * 4 - TY_I8 * 4]
    lea rax, [rip + .Lnorm_len]
    movzx esi, byte ptr [rax + rcx - TY_I8]
    jmp emit_bytes
9:  ret

# cg_emit_arith_check(edi=type, esi=opclass) right after an add/sub (0), mul (1) or other op (2)
cg_emit_arith_check:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    je .Leac_checked
    jmp cg_emit_wrap
.Leac_checked:
    cmp edi, TY_I64
    jne 1f
    cmp esi, 2
    je 9f
    mov edi, 0x71               # jno
    mov esi, TRAP_OVERFLOW
    jmp cg_emit_skip_trap
1:  cmp edi, TY_U64
    jne 2f
    cmp esi, 2
    je 9f
    mov edi, 0x73               # jnc
    mov esi, TRAP_OVERFLOW
    jmp cg_emit_skip_trap
2:  jmp cg_emit_norm_check
9:  ret

# cg_emit_clamp(edi=type): clamp rax to [MIN, MAX] of a narrow type
cg_emit_clamp:
    push rbx
    mov ebx, edi
    mov edi, 0xBA48; call emit_u16
    lea rax, [rip + g_ty_max]
    mov rdi, qword ptr [rax + rbx * 8]
    call emit_u64
    movabs rdi, 0x48C24F0F48D03948; call emit_u64
    call emit_mov_edx_op
    lea rax, [rip + g_ty_min]
    mov rdi, qword ptr [rax + rbx * 8]
    call emit_u64
    mov edi, 0x48D03948; call emit_u32; mov edi, 0xC24C0F; call emit_u24
    pop rbx
    ret

# emit_test_rr(edi=reg_id): test reg, reg
emit_test_rr:
    push rbx
    mov ebx, edi
    lea rcx, [rip + .Lreg_hi]
    movzx edx, byte ptr [rcx + rbx]
    mov edi, edx
    shl edi, 2
    or edi, edx
    or edi, 0x48
    call emit_u8
    mov edi, 0x85
    call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx edx, byte ptr [rcx + rbx]
    mov edi, edx
    shl edi, 3
    or edi, edx
    or edi, 0xC0
    call emit_u8
    pop rbx
    ret

# IDIV faults on i64.MIN / -1 even when only the remainder is wanted.
# For a divisor of -1, the remainder is zero and the quotient is -x.
# NEG sets OF exactly for MIN, and yields MIN in wrapping mode. Leave
# the following five-byte CQO / IDIV untouched for all other divisors.
# edi = operator, esi = register id (-1 for rcx).
cg_emit_div_minus_one:
    push rdi
    cmp edi, TOK_PERCENT; jne 4f
    push rsi
    mov edi, 0xD231; call emit_u16  # default zero remainder
    pop rsi
4:  cmp esi, -1
    je 1f
    mov edi, 0x83; mov edx, 7; call emit_rex_op_rm
    mov edi, 0xFF; call emit_u8             # cmp rhs, -1
    jmp 2f
1:  mov edi, 0xFFF98348; call emit_u32      # cmp rcx, -1
2:  pop rdi
    cmp edi, TOK_PERCENT; jne 3f
    mov edi, 0x74; call emit_u8             # je past cqo / idiv
    mov edi, 5; jmp emit_u8
3:  mov edi, 0x75; call emit_u8             # jne normal
    push qword ptr [rip + g_code_len]
    mov edi, 0x48D23100; call emit_u32; mov edi, 0xD8F7; call emit_u16  # xor edx, edx ; neg rax
    call cg_jno_trap
    mov edi, 0x5EB; call emit_u16  # skip cqo / idiv
    pop rcx
.Ldiv_patch_short:
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rcx
    dec rax
    add rcx, qword ptr [rip + g_code_buf]
    mov byte ptr [rcx], al
    ret

cg_emit_div0_rcx:
    mov edi, 0xC98548; call emit_u24  # test rcx, rcx
    mov edi, 0x75
    mov esi, TRAP_DIV0
    jmp cg_emit_skip_trap

# edi = operator, esi = type. Dividend in rax, nonzero divisor in rcx.
# Both results are live when the caller has fused a quotient/remainder pair.
cg_emit_div_rcx:
    cmp esi, TY_U8; jb 0f
    cmp esi, TY_U32; ja 0f
    mov edi, 0xF7D231; call emit_u24  # xor edx, edx
    mov edi, 0xF1; jmp emit_u8              # div ecx (32-bit unsigned, ~12 cycles!)
0:  cmp esi, TY_U64
    jne 1f
    mov edi, 0xF748D231; call emit_u32
    mov edi, 0xF1; jmp emit_u8              # div rcx
1:  cmp esi, TY_I64; jne 2f
    mov esi, -1
    call cg_emit_div_minus_one
2:  mov edi, 0xF7489948; call emit_u32
    mov edi, 0xF9; jmp emit_u8              # idiv rcx

# cg_emit_binop_rc(edi=operator token, esi=operand type): rax = rax <op> rcx with the
# runtime checks for that type (cg_trap_loc must already be set). Arithmetic and bitwise only.
cg_emit_binop_rc:
    push rbx
    push r15
    mov ebx, edi
    mov r15d, esi
    cmp r15d, TY_F32;        je .Lg_float
    cmp r15d, TY_F64;        je .Lg_float
    cmp ebx, TOK_PLUS;       je .Lg_add
    cmp ebx, TOK_MINUS;      je .Lg_sub
    cmp ebx, TOK_STAR;       je .Lg_mul
    cmp ebx, TOK_SLASH;      je .Lg_div
    cmp ebx, TOK_PERCENT;    je .Lg_div
    cmp ebx, TOK_AMP;        je .Lg_and
    cmp ebx, TOK_PIPE;       je .Lg_or
    cmp ebx, TOK_CARET;      je .Lg_xor
    cmp ebx, TOK_SHL;        je .Lg_shift
    cmp ebx, TOK_SHR;        je .Lg_shift
    cmp ebx, TOK_PLUS_WRAP;  je .Lg_addw
    cmp ebx, TOK_MINUS_WRAP; je .Lg_subw
    cmp ebx, TOK_STAR_WRAP;  je .Lg_mulw
    cmp ebx, TOK_PLUS_SAT;   je .Lg_adds
    cmp ebx, TOK_MINUS_SAT;  je .Lg_subs
    cmp ebx, TOK_STAR_SAT;   je .Lg_muls
    jmp .Lbo_ret
.Lg_add:
    mov edi, 0xC80148; call emit_u24
    mov edi, r15d; xor esi, esi; call cg_emit_arith_check
    jmp .Lbo_ret
.Lg_sub:
    mov edi, 0xC82948; call emit_u24
    mov edi, r15d; xor esi, esi; call cg_emit_arith_check
    jmp .Lbo_ret
.Lg_mul:
    cmp r15d, TY_U64
    jne .Lg_imul
    mov edi, 0xE1F748; call emit_u24
    jmp .Lg_mul_chk
.Lg_imul:
    mov edi, 0xC1AF0F48; call emit_u32
.Lg_mul_chk:
    mov edi, r15d; mov esi, 1; call cg_emit_arith_check
    jmp .Lbo_ret
.Lg_div:
    call cg_emit_div0_rcx
    mov edi, ebx
    mov esi, r15d
    call cg_emit_div_rcx
    cmp ebx, TOK_PERCENT
    je .Lg_mod_res
    cmp r15d, TY_U8; jb 1f
    cmp r15d, TY_U32; jbe .Lbo_ret          # unsigned narrow quotient always fits
1:  mov edi, r15d
    call cg_emit_norm_check
    jmp .Lbo_ret
.Lg_mod_res:
    mov edi, 2
    call cg_rax_from_hw                     # mov rax, rdx
    jmp .Lbo_ret
.Lg_and:
    mov edi, 0xC82148; call emit_u24
    jmp .Lbo_ret
.Lg_or:
    mov edi, 0xC80948; call emit_u24
    jmp .Lbo_ret
.Lg_xor:
    mov edi, 0xC83148; call emit_u24
    jmp .Lbo_ret
.Lg_shift:
    # Trap unless 0 <= count < bit width
    mov edi, 0xF98348; call emit_u24
    lea rax, [rip + g_ty_width]
    movzx edi, byte ptr [rax + r15]
    call emit_u8
    mov edi, 0x72
    mov esi, TRAP_SHIFT
    call cg_emit_skip_trap
    cmp ebx, TOK_SHR
    je .Lg_shr
    mov edi, 0xE0D348; call emit_u24
    mov edi, r15d
    call cg_emit_wrap
    jmp .Lbo_ret
.Lg_shr:
    lea rax, [rip + g_ty_unsigned]
    cmp byte ptr [rax + r15], 0
    jne .Lg_shr_logical
    mov edi, 0xF8D348; call emit_u24
    jmp .Lbo_ret
.Lg_shr_logical:
    mov edi, 0xE8D348; call emit_u24
    jmp .Lbo_ret
.Lg_addw:
    mov edi, 0xC80148; call emit_u24
    jmp .Lg_wrap
.Lg_subw:
    mov edi, 0xC82948; call emit_u24
    jmp .Lg_wrap
.Lg_mulw:
    mov edi, 0xC1AF0F48; call emit_u32
.Lg_wrap:
    mov edi, r15d
    call cg_emit_wrap
    jmp .Lbo_ret

.Lg_adds:
    mov edi, 0xC80148; call emit_u24
    cmp r15d, TY_U64
    je .Lg_sat_u64_max
    cmp r15d, TY_I64
    jne .Lg_sat_clamp
    # i64: on overflow the result is MAX if rhs >= 0, else MIN
    movabs rdi, 0xF8C148C889481471; call emit_u64
    mov edi, 0xBA483F; call emit_u24
    mov rdi, 0x7FFFFFFFFFFFFFFF
    call emit_u64
    mov edi, 0xD03148; call emit_u24
    jmp .Lbo_ret
.Lg_subs:
    mov edi, 0xC82948; call emit_u24
    cmp r15d, TY_U64
    jne .Lg_subs_signed
    mov edi, 0xC0310273; call emit_u32
    jmp .Lbo_ret
.Lg_subs_signed:
    cmp r15d, TY_I64
    jne .Lg_sat_clamp
    # i64: on overflow the result is MAX if rhs < 0, else MIN
    movabs rdi, 0xF8C148C889481771; call emit_u64
    mov edi, 0xD0F7483F; call emit_u32; mov edi, 0xBA48; call emit_u16
    mov rdi, 0x7FFFFFFFFFFFFFFF
    call emit_u64
    mov edi, 0xD03148; call emit_u24
    jmp .Lbo_ret
.Lg_muls:
    cmp r15d, TY_U64
    jne .Lg_muls_signed
    mov edi, 0xE1F748; call emit_u24
.Lg_sat_u64_max:
    movabs rdi, 0xFFFFFFC0C7480773; call emit_u64
    mov edi, 0xFF; call emit_u8
    jmp .Lbo_ret
.Lg_muls_signed:
    cmp r15d, TY_I64
    jne .Lg_muls_narrow
    # i64: MAX if operand signs match, else MIN
    movabs rdi, 0x71C1AF0F48C28948; call emit_u64
    movabs rdi, 0x3FFAC148CA314814; call emit_u64
    mov edi, 0xB848; call emit_u16
    mov rdi, 0x7FFFFFFFFFFFFFFF
    call emit_u64
    mov edi, 0xD03148; call emit_u24
    jmp .Lbo_ret
.Lg_muls_narrow:
    # Only u32 * u32 can overflow 64 bits here, and then the result is positive
    movabs rdi, 0xB8480A71C1AF0F48; call emit_u64
    lea rax, [rip + g_ty_max]
    mov rdi, qword ptr [rax + r15 * 8]
    call emit_u64
.Lg_sat_clamp:
    mov edi, r15d
    call cg_emit_clamp
    jmp .Lbo_ret
.Lbo_ret:
    pop r15
    pop rbx
    ret

.Lg_float:
    cmp r15d, TY_F32
    je .Lg_f32
    lea rdi, [rip + .Lmb_f64_in]; mov esi, 10; call emit_bytes
    mov edi, 0xFF2; call emit_u16
    mov edi, 0x58                           # addsd
    cmp ebx, TOK_PLUS;  je 1f
    mov edi, 0x5C                           # subsd
    cmp ebx, TOK_MINUS; je 1f
    mov edi, 0x59                           # mulsd
    cmp ebx, TOK_STAR;  je 1f
    mov edi, 0x5E                           # divsd
1:  call emit_u8
    mov edi, 0xC1; call emit_u8
    lea rdi, [rip + .Lmb_f64_out]; mov esi, 5; call emit_bytes
    jmp .Lbo_ret
.Lg_f32:
    lea rdi, [rip + .Lmb_f32_in]; mov esi, 8; call emit_bytes
    mov edi, 0xFF3; call emit_u16
    mov edi, 0x58                           # addss
    cmp ebx, TOK_PLUS;  je 2f
    mov edi, 0x5C                           # subss
    cmp ebx, TOK_MINUS; je 2f
    mov edi, 0x59                           # mulss
    cmp ebx, TOK_STAR;  je 2f
    mov edi, 0x5E                           # divss
2:  call emit_u8
    mov edi, 0xC1; call emit_u8
    lea rdi, [rip + .Lmb_f32_out]; mov esi, 4; call emit_bytes
    jmp .Lbo_ret

# cg_var_type(edi=var_id) -> eax (type recorded by sema)
cg_var_type:
    mov rax, qword ptr [rip + cg_cur_vmeta]
    mov eax, dword ptr [rax + rdi * 4]
    ret

# cg_emit_rep_movsq(edi=byte_size multiple of 8): copies [rsi] -> [rdi]
cg_emit_rep_movsq:
    # Up to four qwords, MOVSQ per word fits in the same byte budget as
    # mov ecx, count + rep movsq. Keep forward order for overlapping values.
    shr edi, 3
    cmp edi, 4; ja .Lmovsq_large
    test edi, edi; jz .Lmovsq_done
.Lmovsq_small:
    push rdi
    mov edi, 0xA548; call emit_u16
    pop rdi
    dec edi; jnz .Lmovsq_small
.Lmovsq_done:
    ret
.Lmovsq_large:
    push rdi
    call emit_mov_ecx_op
    pop rdi;       call emit_u32
    mov edi, 0xA548F3; call emit_u24
    ret

# cg_emit_rep_movsb(edi=exact_byte_size): copies [rsi] -> [rdi] exact bytes
cg_emit_rep_movsb:
    push rdi
    call emit_mov_ecx_op
    pop rdi;       call emit_u32
    mov edi, 0xA4F3; call emit_u16
    ret

# cg_emit_add_rax_imm32(edi=offset): add rax, offset (no-op if 0)
cg_emit_add_rax_imm32:
    test edi, edi
    jz 1f
    push rdi
    mov edi, 0x548; call emit_u16
    pop rdi;       call emit_u32
1:  ret

# cg_emit_switch(rdi=NODE_SWITCH ptr)
# Emits an O(1) PC-relative jump table for dense switches/matches (4..1024 span),
# or a register-cached comparison chain for sparse/small switches.
cg_emit_switch:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    # Probe Windows 4 KiB stack guard page in <4 KiB steps (2048 + 2136 = 4184)
    sub rsp, 2048
    mov qword ptr [rsp], 0
    sub rsp, 2136
    mov qword ptr [rsp], 0
    # [rbp-48]=end_cnt, [rbp-56]=is_tagged_enum, [rbp-64]=saved cg_fact_n, [rbp-72]=skip_off,
    # [rbp-80]=jt_tbl_off (-1 if linear), [rbp-88]=jt_min, [rbp-96]=jt_span, [rbp-104]=jt_def_ph
    # [rsp+0..4095]=u32 end_jmp_offs[1024]
    mov r12, rdi
    mov qword ptr [rbp - 48], 0
    mov qword ptr [rbp - 80], -1

    call cg_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_store_var_rax

    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    xor ecx, ecx
    test eax, eax
    setnz cl
    mov qword ptr [rbp - 56], rcx

    mov rax, qword ptr [rip + cg_fact_n]
    mov qword ptr [rbp - 64], rax

    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SWITCH
    jne 10f
    inc qword ptr [rip + cg_sw_depth]
    mov rcx, qword ptr [rip + cg_sw_depth]
    cmp rcx, 64
    jae 10f
    mov rax, qword ptr [rip + cg_loop_depth]
    lea rdx, [rip + cg_sw_lstack]
    mov qword ptr [rdx + rcx * 8], rax
10:
    # Load scrutinee (or tagged enum tag) ONCE into rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
    cmp qword ptr [rbp - 56], 0
    je 100f
    mov edi, 0x8B48; call emit_u24          # mov rax, qword ptr [rax]
100:
    # Scan cases to decide whether an O(1) PC-relative jump table applies
    xor r9d, r9d                            # num_cases
    mov r10, 0x7FFFFFFFFFFFFFFF             # min_val
    movabs r11, -0x8000000000000000         # max_val
    mov r14, qword ptr [r12 + NODE_OFF_B]
.Lcsw_scan:
    cmp r14, -1
    je .Lcsw_scan_done
    mov r15, r14
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]
    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz 101f
    mov rax, qword ptr [r15 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lcsw_linear_start
    mov rcx, qword ptr [rax + NODE_OFF_A]
    jmp 102f
101: movsxd rcx, dword ptr [r15 + NODE_OFF_EXTRA]
102: cmp rcx, r10
    jge 103f
    mov r10, rcx
103: cmp rcx, r11
    jle 104f
    mov r11, rcx
104: inc r9d
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lcsw_scan
.Lcsw_scan_done:
    cmp r9d, 4
    jb .Lcsw_linear_start
    mov rax, r11
    sub rax, r10
    jo .Lcsw_linear_start
    cmp rax, 1023
    ja .Lcsw_linear_start
    inc rax                                 # span <= 1024
    lea rcx, [r9 + r9 + 16]
    cmp rax, rcx
    ja .Lcsw_linear_start
    # Emit O(1) PC-relative jump table dispatch!
    mov qword ptr [rbp - 88], r10           # jt_min
    mov qword ptr [rbp - 96], rax           # jt_span
    test r10, r10
    jz 106f
    movsxd rcx, r10d
    cmp rcx, r10
    jne 105f
    mov edi, 0x2D48; call emit_u16          # sub rax, imm32
    mov edi, r10d;   call emit_u32
    jmp 106f
105: mov edi, 0xB948; call emit_u16         # mov rcx, imm64
    mov edi, r10d;   call emit_u32
    mov rax, r10; shr rax, 32
    mov edi, eax;    call emit_u32
    mov edi, 0xC82948; call emit_u24        # sub rax, rcx
106: mov edi, 0x3D48; call emit_u16         # cmp rax, span32
    mov edi, dword ptr [rbp - 96]; call emit_u32
    mov edi, 0x830F; call emit_u16          # jae default
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 104], rax
    call emit_zero32
    # lea rcx, [rip + 9] (48 8D 0D 09 00 00 00) ; movsxd rdx, [rcx+rax*4] (48 63 14 81) ; add rcx, rdx (48 01 D1) ; jmp rcx (FF E1)
    movabs rdi, 0x48000000090D8D48; call emit_u64
    movabs rdi, 0xE1FFD10148811463; call emit_u64
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 80], rax           # jt_tbl_off
    mov rbx, qword ptr [rbp - 96]
107: call emit_zero32
    dec rbx
    jnz 107b

.Lcsw_linear_start:
    mov r14, qword ptr [r12 + NODE_OFF_B]
.Lcsw_loop:
    cmp r14, -1
    je .Lcsw_default
    mov r15, r14
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]      # NODE_CASE ptr

    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz .Lcsw_tag_const
    mov rax, qword ptr [r15 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]
    jmp .Lcsw_cmp
.Lcsw_tag_const:
    movsxd rbx, dword ptr [r15 + NODE_OFF_EXTRA]
.Lcsw_cmp:
    cmp qword ptr [rbp - 80], -1
    je .Lcsw_linear_cmp
    # Jump table mode: record arm_off - jt_tbl_off in table[val - jt_min] (first match wins)
    sub rbx, qword ptr [rbp - 88]
    mov rdx, qword ptr [rbp - 80]
    mov rcx, qword ptr [rip + g_code_buf]
    lea r8, [rdx + rbx * 4]
    cmp dword ptr [rcx + r8], 0
    jne .Lcsw_bind_start
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rdx
    mov dword ptr [rcx + r8], eax
    jmp .Lcsw_bind_start
.Lcsw_linear_cmp:
    movsxd rax, ebx
    cmp rax, rbx
    jne .Lcsw_cmp64
    # cmp rax, imm32 (48 3D <imm32>)
    mov edi, 0x3D48; call emit_u16
    mov edi, ebx;  call emit_u32
    jmp .Lcsw_jne
.Lcsw_cmp64:
    # mov rcx, imm64 (48 B9 <lo32> <hi32>); cmp rax, rcx (48 39 C8)
    mov edi, 0xB948; call emit_u16
    mov edi, ebx;  call emit_u32
    mov rax, rbx;  shr rax, 32
    mov edi, eax;  call emit_u32
    mov edi, 0xC83948; call emit_u24
.Lcsw_jne:
    # jne next_case (0F 85 <rel32>)
    mov edi, 0x850F; call emit_u16
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 72], rax
    call emit_zero32

.Lcsw_bind_start:
    # Payload destructuring for tagged enums
    cmp qword ptr [rbp - 56], 0
    je .Lcsw_body
    mov rbx, qword ptr [r15 + NODE_OFF_B]
    mov r13d, 8
.Lcsw_bind_loop:
    cmp rbx, -1
    je .Lcsw_body
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, -1
    je .Lcsw_bind_next
    mov edi, dword ptr [rax + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lcsw_bind_agg
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, -0x1000000
    je .Lcsw_bind_next
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
    # mov rax, qword ptr [rax + disp8] (48 8B 40 <disp8>)
    mov edi, 0x408B48; call emit_u24
    mov edi, r13d; call emit_u8
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_store_var_rax
    jmp .Lcsw_bind_next
.Lcsw_bind_agg:
    push rax                                # agg_size
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax                    # rax = scrut_ptr
    # lea rsi, [rax + disp8] (48 8D 70 <disp8>)
    mov edi, 0x708D48; call emit_u24
    mov edi, r13d; call emit_u8
    mov rax, qword ptr [rsp + 8]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_lea_var_rdi  # rdi = &dst_var
    pop rdi                                 # agg_size
    call cg_emit_rep_movsq
.Lcsw_bind_next:
    pop rax
    add r13d, 8
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcsw_bind_loop

.Lcsw_body:
    call cg_bchk_clear
    mov rdi, qword ptr [rbp - 64]
    call cg_fact_undo
    mov rdi, qword ptr [r15 + NODE_OFF_C]
    call .Lcsw_emit_arm
    call cg_bchk_clear

    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SWITCH
    jne .Lcsw_emit_end_jmp
    mov rdi, qword ptr [r15 + NODE_OFF_C]
    call cg_block_ends_in_exit
    test eax, eax
    jnz .Lcsw_after_end_jmp
.Lcsw_emit_end_jmp:
    # jmp switch_end (E9 <rel32>)
    call emit_jmp_op
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rbp - 48]
    cmp rcx, 1024
    jae 1f
    mov dword ptr [rsp + rcx * 4], eax
    inc qword ptr [rbp - 48]
1:  call emit_zero32
.Lcsw_after_end_jmp:

    cmp qword ptr [rbp - 80], -1
    jne 2f
    # Patch jne skip_off -> here
    mov rax, qword ptr [rip + g_code_len]
    mov rdx, qword ptr [rbp - 72]
    sub rax, rdx
    sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdx], eax
2:  movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lcsw_loop

.Lcsw_default:
    cmp qword ptr [rbp - 80], -1
    je 109f
    # Patch jae default + all unfilled jump-table slots to def_off
    mov r13, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov rdx, qword ptr [rbp - 104]
    mov rax, r13
    sub rax, rdx
    sub rax, 4
    mov dword ptr [rcx + rdx], eax
    mov rdx, qword ptr [rbp - 80]
    sub r13, rdx                            # def_off - jt_tbl_off
    add rcx, rdx
    mov rbx, qword ptr [rbp - 96]
1090: cmp dword ptr [rcx], 0
    jne 1091f
    mov dword ptr [rcx], r13d
1091: add rcx, 4
    dec rbx
    jnz 1090b
109: mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lcsw_patch_ends
    call cg_bchk_clear
    mov rdi, qword ptr [rbp - 64]
    call cg_fact_undo
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call .Lcsw_emit_arm
    call cg_bchk_clear

.Lcsw_patch_ends:
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_code_buf]
    xor rbx, rbx
.Lcsw_pe_loop:
    cmp rbx, qword ptr [rbp - 48]
    jae .Lcsw_done
    mov edx, dword ptr [rsp + rbx * 4]
    mov rax, r13
    sub rax, rdx
    sub rax, 4
    mov dword ptr [r14 + rdx], eax
    inc rbx
    jmp .Lcsw_pe_loop

.Lcsw_done:
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SWITCH
    jne 11f
    mov rcx, qword ptr [rip + cg_sw_depth]
    push qword ptr [rip + cg_loop_depth]
    or ecx, 0x40000000
    mov qword ptr [rip + cg_loop_depth], rcx
    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_brk_offs]
    mov rdx, qword ptr [rip + cg_brk_depths]
    lea rcx, [rip + cg_brk_cnt]
    call cg_patch_loop_jumps
    pop qword ptr [rip + cg_loop_depth]
    dec qword ptr [rip + cg_sw_depth]
11: mov rdi, qword ptr [rbp - 64]
    call cg_fact_undo
    mov rax, qword ptr [rip + cg_js_top]
    push rax
    mov rdi, r12
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    mov rsi, rax
    call cg_collect_asg
    pop rbx
    mov r13, qword ptr [rip + cg_js_top]
    mov qword ptr [rip + cg_js_top], rbx
2:  cmp rbx, r13
    jae 3f
    mov rcx, qword ptr [rip + cg_js_var]
    mov edi, dword ptr [rcx + rbx * 4]
    call cg_fact_kill
    inc rbx
    jmp 2b
3:  call cg_bchk_clear
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_MATCH
    jne 4f
    # All arms join in rax. A caller cannot retarget just the last arm's move.
    mov qword ptr [rip + cg_rax_end], -1
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jz 4f
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax
    xor edi, edi
    call cg_emit_lea_rbp                    # rax = &result_slot
4:  add rsp, 4184
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lcsw_emit_arm:
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_MATCH
    jne cg_emit_block
    call cg_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jz 1f
    push rax
    call emit_mov_rsi_rax  # mov rsi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_lea_var_rdi  # rdi = &dst
    pop rdi
    call cg_emit_rep_movsq
1:  ret

# cg_block_ends_in_exit(rdi=node_idx) -> eax=1 if block terminates (return/break/continue, #147)
cg_block_ends_in_exit:
    mov rdx, qword ptr [rip + g_nodes]
.Lcbe_top:
    cmp rdi, -1; je .Lcbe_no
    shl rdi, NODE_SHIFT; add rdi, rdx
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_RETURN; je .Lcbe_yes
    cmp eax, NODE_BREAK; je .Lcbe_yes
    cmp eax, NODE_CONTINUE; je .Lcbe_yes
    cmp eax, NODE_BLOCK; jne .Lcbe_no
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    cmp rcx, -1; je .Lcbe_no
.Lcbe_last:
    mov rax, rcx; shl rax, NODE_SHIFT; add rax, rdx
    movsxd r8, dword ptr [rax + NODE_OFF_NEXT]
    cmp r8, -1; je 1f
    mov rcx, r8; jmp .Lcbe_last
1:  mov rdi, rcx; jmp .Lcbe_top
.Lcbe_yes:
    mov eax, 1; ret
.Lcbe_no:
    xor eax, eax; ret

# cg_emit_try(rdi=NODE_TRY ptr)
cg_emit_try:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    # Frame at rsp:
    #   [rsp+0]  = prev cg_try_frame
    #   [rsp+8]  = err_var_id (-1 if _)
    #   [rsp+16] = err_ty
    #   [rsp+24] = head of pending catch rel32 offsets (zero ends the chain)
    #   [rsp+32] = saved cg_fact_n
    #   [rsp+40] = end_jmp_off
    mov r12, rdi
    mov rax, qword ptr [rip + cg_try_frame]
    mov qword ptr [rsp + 0], rax
    movsxd rax, dword ptr [r12 + NODE_OFF_SYM]
    mov qword ptr [rsp + 8], rax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp + 24], 0
    mov rax, qword ptr [rip + cg_fact_n]
    mov qword ptr [rsp + 32], rax
    mov qword ptr [rip + cg_try_frame], rsp

    call cg_bchk_clear
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_block
    call cg_bchk_clear

    # Restore outer try handler BEFORE emitting catch block
    mov rax, qword ptr [rsp + 0]
    mov qword ptr [rip + cg_try_frame], rax

    # jmp try_end (E9 <rel32>)
    call emit_jmp_op
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 40], rax
    call emit_zero32

    mov edi, dword ptr [rsp + 24]
    test edi, edi
    jz 2f
    call cg_patch_guard
    # A failing `?` can skip pops for earlier operands. The error payload
    # and all enclosing loop string marks live in the fixed frame.
    mov edi, 4                              # lea rsp, [rbp - frame_bytes]
    mov esi, dword ptr [rip + cg_frame_bytes]
    neg esi
    call cg_emit_lea_rbp
2:  mov rdi, qword ptr [rsp + 32]
    call cg_fact_undo
    call cg_bchk_clear
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_block
    call cg_bchk_clear

    # Patch try_end jmp
    mov rax, qword ptr [rip + g_code_len]
    mov rdx, qword ptr [rsp + 40]
    sub rax, rdx
    sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdx], eax

    # Undo/kill facts for variables assigned in try or catch
    mov rdi, qword ptr [rsp + 32]
    call cg_fact_undo
    mov rax, qword ptr [rip + cg_js_top]
    push rax
    mov rdi, r12
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    mov rsi, rax
    call cg_collect_asg
    pop rbx
    mov r13, qword ptr [rip + cg_js_top]
    mov qword ptr [rip + cg_js_top], rbx
3:  cmp rbx, r13
    jae 4f
    mov rcx, qword ptr [rip + cg_js_var]
    mov edi, dword ptr [rcx + rbx * 4]
    call cg_fact_kill
    inc rbx
    jmp 3b
4:  call cg_bchk_clear
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# cg_emit_str_length() emits rax = len(rdi). Two per-invocation entries keep
# repeated indexing of two strings linear without changing C string layout.
# The leaf length helper preserves rsi and rdi. No bounds check is removed.
cg_emit_str_length:
    mov esi, dword ptr [rip + cg_str_cache_off]
    test esi, esi
    jz .Lstrlen_uncached
    push rbx
    mov edi, 6                              # lea rsi, [rbp + cache_off]
    call cg_emit_lea_rbp
    lea rdi, [rip + .Lstrlen_probe2]
    mov esi, .Lstrlen_probe2_end - .Lstrlen_probe2
    call emit_bytes
    mov edi, HELPER_STR_LEN
    call cg_helper_direct
    mov edi, 0x08468948; call emit_u32      # mov [rsi + 8], rax
    pop rbx
    ret
cg_emit_str_length_at:
    test esi, esi
    jz .Lstrlen_uncached
    push rbx
    mov edi, 6                              # lea rsi, [rbp + cache_off]
    call cg_emit_lea_rbp
    lea rdi, [rip + .Lstrlen_probe]
    mov esi, .Lstrlen_end - .Lstrlen_probe
    call emit_bytes
    mov edi, HELPER_STR_LEN
    call cg_helper_direct
    mov edi, 0x08468948; call emit_u32      # mov [rsi + 8], rax
    pop rbx
    ret
.Lstrlen_uncached:
    mov edi, HELPER_STR_LEN
    xor esi, esi
    jmp emit_call_helper
.Lstrlen_probe:
    mov rax, qword ptr [rsi + 8]
    cmp rdi, qword ptr [rsi]
    je .Lstrlen_end + 9                     # skip call and store on a hit
    mov qword ptr [rsi], rdi
.Lstrlen_end:
.Lstrlen_probe2:
    mov rax, qword ptr [rsi + 8]
    cmp rdi, qword ptr [rsi]
    je .Lstrlen_probe2_end + 9              # slot 0 hit
    mov rax, qword ptr [rsi + 24]
    cmp rdi, qword ptr [rsi + 16]
    je .Lstrlen_probe2_end + 9              # slot 1 hit
    mov rax, qword ptr [rsi]
    mov qword ptr [rsi + 16], rax
    mov rax, qword ptr [rsi + 8]
    mov qword ptr [rsi + 24], rax
    mov qword ptr [rsi], rdi
.Lstrlen_probe2_end:

# Emit mov qword ptr [rbp + disp32], 0 for a single (pointer, length) slot.
cg_clear_length_cache:
    push rdi
    mov edi, 0x85C748; call emit_u24
    pop rdi; call emit_u32
    xor edi, edi; jmp emit_u32

# Clear both entries of the per-function 2-slot string length cache (if active).
cg_clear_str_cache:
    mov edi, dword ptr [rip + cg_str_cache_off]
    test edi, edi
    jz 9f
    push rdi
    call cg_clear_length_cache
    pop rdi
    add edi, 16
    jmp cg_clear_length_cache
9:  ret

# --- Scoped String Arena Reclamation & Program Property Scan ---
# Scans the whole program for all backends (x86_64, arm64, x86_32, arm32, riscv) to populate:
#   cg_prog_is_mt, cg_prog_has_unsafe, cg_str_may_change, cg_str_reset_shared, cg_str_arena_bss_off.
.global cg_scan_prog_props
.global cg_detect_prog_mt
cg_scan_prog_props:
cg_detect_prog_mt:
    # Network receives reuse buffers. A write through an alias can also
    # change the first NUL without changing any of the string bindings.
    mov rax, qword ptr [rip + g_recv_used]
    mov qword ptr [rip + cg_str_may_change], rax
    # Untracked mutations (receives, extern calls, unsafe blocks, raw memory
    # writes, asm, pointer-to-string views) invalidate the shared caches on
    # every helper call. An explicit arena rewind already clears them at the
    # rewind site, so it only marks the program as string-mutable.
    mov qword ptr [rip + cg_str_reset_shared], rax
    mov qword ptr [rip + cg_prog_is_mt], 0
    mov qword ptr [rip + cg_prog_has_unsafe], 0
    mov qword ptr [rip + cg_str_arena_bss_off], -1
    mov rcx, qword ptr [rip + g_fn_count]
    mov rax, qword ptr [rip + g_fns]
    xor edx, edx
1:  cmp rdx, rcx; jae 2f
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Ldmt_check_export
    mov qword ptr [rip + cg_str_may_change], 1
    mov qword ptr [rip + cg_str_reset_shared], 1
.Ldmt_check_export:
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXPORT_C | FLAG_FN_ASYNC
    jnz .Ldmt_fn_mt
    cmp qword ptr [rip + g_single_core], 0
    jne 11f
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_PAR_SLICE_DC
    jz 11f
.Ldmt_fn_mt:
    mov qword ptr [rip + cg_prog_is_mt], 1
11: add rax, FN_SIZE; inc rdx; jmp 1b
2:  mov rcx, qword ptr [rip + g_node_count]
    mov rax, qword ptr [rip + g_nodes]
    xor edx, edx
3:  cmp rdx, rcx; jae .Ldmt_ret
    mov r8d, dword ptr [rax + NODE_OFF_KIND]
    cmp r8d, NODE_BLOCK; jne 31f
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_UNSAFE
    jz 5f
    mov qword ptr [rip + cg_prog_has_unsafe], 1
    mov qword ptr [rip + cg_str_may_change], 1
    mov qword ptr [rip + cg_str_reset_shared], 1
    jmp 5f
31: cmp r8d, NODE_CALL; jne 32f
    mov r9d, dword ptr [rax + NODE_OFF_SYM]
    cmp r9d, BUILTIN_MEM_WRITE; je .Ldmt_write
    cmp r9d, BUILTIN_ASM; je .Ldmt_write
    cmp r9d, BUILTIN_OS_PTR_TO_STR; je .Ldmt_write
    cmp r9d, BUILTIN_OS_STR_REWIND; je .Ldmt_rewind
    cmp r9d, BUILTIN_SYNC_SPAWN; je .Ldmt_spawn
    sub r9d, BUILTIN_MEM_WRITE8
    cmp r9d, BUILTIN_MEM_WRITE32 - BUILTIN_MEM_WRITE8
    ja 5f
.Ldmt_write:
    mov qword ptr [rip + cg_str_may_change], 1
    mov qword ptr [rip + cg_str_reset_shared], 1
    jmp 5f
.Ldmt_rewind:
    mov qword ptr [rip + cg_str_may_change], 1
    jmp 5f
.Ldmt_spawn:
    mov qword ptr [rip + cg_prog_is_mt], 1
    jmp 5f
32: cmp qword ptr [rip + g_single_core], 0
    jne 5f
    cmp r8d, NODE_FOR_RANGE; jne 4f
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jz 5f
    mov qword ptr [rip + cg_prog_is_mt], 1
    jmp 5f
4:  cmp r8d, NODE_WHILE; jne 5f
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_PAR_ACCEPT
    jz 5f
    mov qword ptr [rip + cg_prog_is_mt], 1
5:  add rax, NODE_SIZE; inc rdx; jmp 3b
.Ldmt_ret:
    # A native caller can refill the same input array between exported
    # calls. Only the shared keys outlive the current stack frame.
    # Backends that clear shared string caches at every arena rewind site
    # need per-call resets only on untracked mutations; x86-64 stays
    # conservative and resets whenever cg_str_may_change is set.
    mov rdx, qword ptr [rip + g_target]
    cmp edx, TARGET_KERNEL;      jbe .Ldmt_x64_reset
    cmp edx, TARGET_OBJ;         je .Ldmt_x64_reset
    cmp edx, TARGET_MACOS_X64;   je .Ldmt_x64_reset
    cmp edx, TARGET_WINDOWS_X64; je .Ldmt_x64_reset
    cmp edx, TARGET_FREEBSD_X64; jne .Ldmt_done
.Ldmt_x64_reset:
    mov rax, qword ptr [rip + cg_str_may_change]
    or qword ptr [rip + cg_str_reset_shared], rax
.Ldmt_done:
    xor eax, eax
    cmp edx, TARGET_OBJ
    sete al
    or rax, qword ptr [rip + cg_prog_is_mt]
    or rax, qword ptr [rip + cg_str_reset_shared]
    mov qword ptr [rip + cg_str_reset_shared], rax
    ret

# cg_ty_may_hold_str(edi=type_id) -> eax=1 if value of this type could hold/retain a `str` pointer
cg_ty_may_hold_str:
    mov eax, edi
    and eax, 0xFF
    cmp eax, TY_VOID; je .Ltmhs_no
    cmp eax, TY_I64; je .Ltmhs_no
    cmp eax, TY_BOOL; je .Ltmhs_no
    cmp eax, TY_STR; je .Ltmhs_yes
    cmp eax, TY_I8; jb .Ltmhs_yes
    cmp eax, TY_F64; jbe .Ltmhs_no
    cmp eax, TY_SB; je .Ltmhs_no
    cmp eax, TY_MAP; je .Ltmhs_yes
    cmp eax, TY_SET; je .Ltmhs_yes
    cmp eax, TY_VEC_AGG; je .Ltmhs_yes
    cmp eax, TY_OPT_AGG; je .Ltmhs_yes
    cmp eax, TY_RES_BASE; jb .Ltmhs_elem
    sub eax, TY_RES_BASE
    cmp rax, qword ptr [rip + g_result_count]; jae .Ltmhs_yes
    cmp eax, TY_STRUCT_BASE - TY_RES_BASE; jae .Ltmhs_yes
    # A Result holds what its two types hold. Callers keep rcx and rdx.
    imul eax, eax, RES_SIZE
    push rcx
    lea rcx, [rip + g_results]
    add rcx, rax
    mov edi, dword ptr [rcx + RES_OFF_OK_TY]
    call cg_ty_may_hold_str
    test eax, eax; jnz 1f
    mov edi, dword ptr [rcx + RES_OFF_ERR_TY]
    call cg_ty_may_hold_str
1:  pop rcx
    ret
.Ltmhs_yes:
    mov eax, 1
    ret
.Ltmhs_elem:
    and eax, 15
    cmp eax, TY_STR; je .Ltmhs_yes
    cmp eax, TY_PTR; je .Ltmhs_yes
.Ltmhs_no:
    xor eax, eax
    ret

cg_lstr_walk:
    cmp rdi, -1; je .Llsw_ret
    cmp qword ptr [rip + cg_lstr_ok], 0; je .Llsw_ret
    push rbx
    push r12
    push r13
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov r13d, esi
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp r13d, 3
    je .Llsw_overwrite
    cmp r13d, 1
    je .Llsw_p2
    # Pass 2 follows scalar-returning helpers for allocations only. Their
    # variable IDs belong to a different frame, so never record them here.
    cmp r13d, 2
    je 2f
    cmp eax, NODE_LET; jne 1f
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Llsw_kids
    lea rcx, [rip + cg_lstr_local]
    mov byte ptr [rcx + rdx], 1
    jmp .Llsw_kids
1:  cmp eax, NODE_FOR_RANGE; je 11f
    cmp eax, NODE_FOR_EACH; je 11f
    cmp eax, NODE_TRY; jne 2f
11: mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Llsw_kids
    lea rcx, [rip + cg_lstr_local]
    mov byte ptr [rcx + rdx], 1
    jmp .Llsw_kids
2:  cmp eax, NODE_BINARY; jne 3f
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_PLUS; jne .Llsw_kids
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; jne .Llsw_kids
    mov qword ptr [rip + cg_lstr_has_alloc], 1
    jmp .Llsw_kids
3:  cmp eax, NODE_METHOD; jne 4f
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    SWITCH_BUILTIN edx
    CASE edx, BUILTIN_STR_SLICE, 31f
    CASE edx, BUILTIN_STR_TRIM, 31f
    CASE edx, BUILTIN_STR_REPLACE, 31f
    CASE edx, BUILTIN_STR_UPPER, 31f
    CASE edx, BUILTIN_STR_LOWER, 31f
    CASE edx, BUILTIN_STR_SPLIT, 31f
    CASE edx, BUILTIN_TO_STRING, 31f
    CASE edx, BUILTIN_SB_TO_STR, 31f
    SWITCH_END
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_STR; jne .Llsw_kids # repeat and the rest
31: mov qword ptr [rip + cg_lstr_has_alloc], 1
    jmp .Llsw_kids
4:  cmp eax, NODE_CLOSURE; jne 40f
    cmp dword ptr [r12 + NODE_OFF_AUX], 0; je .Llsw_kids
    mov qword ptr [rip + cg_lstr_has_alloc], 1
    mov qword ptr [rip + cg_lstr_no_evac], 1
    jmp .Llsw_kids
40: cmp eax, NODE_CALL_IND; jne 401f
    mov qword ptr [rip + cg_lstr_has_alloc], 1
    jmp .Llsw_kids
401: cmp eax, NODE_CALL; jne .Llsw_kids
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, BUILTIN_FS_READ_FILE; je 41f
    cmp edx, BUILTIN_FS_READ_LINE; je 41f
    cmp edx, BUILTIN_OS_EXEC_OUT; je 41f
    cmp edx, BUILTIN_FS_LIST_DIR; je 41f
    cmp edx, BUILTIN_OS_CWD; je 41f
    cmp edx, BUILTIN_TO_STRING; je 41f
    cmp edx, 0x10000; jb 402f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jnz 41f
    jmp .Llsw_kids
402: cmp rdx, qword ptr [rip + g_fn_count]; jae .Llsw_kids
    mov rcx, rdx; shl rcx, FN_SHIFT; add rcx, qword ptr [rip + g_fns]
    mov edi, dword ptr [rcx + FN_OFF_RET_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jnz 41f
    cmp qword ptr [rip + cg_lstr_has_alloc], 0; jne .Llsw_kids
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Llsw_kids
    # A helper can consume a string and return only its length. Follow
    # each callee once. Bound the search even for deeply recursive code.
    lea rdi, [rip + cg_lstr_seen]
    xor eax, eax
42: cmp rax, qword ptr [rip + cg_lstr_seen_n]; jae 43f
    cmp dword ptr [rdi + rax * 4], edx; je .Llsw_kids
    inc eax
    jmp 42b
43: cmp eax, 64; jae 41f
    mov dword ptr [rdi + rax * 4], edx
    inc qword ptr [rip + cg_lstr_seen_n]
    mov eax, dword ptr [rcx + FN_OFF_NODE]
    cmp rax, qword ptr [rip + g_node_count]; jae 41f
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    mov esi, 2
    call cg_lstr_walk
    jmp .Llsw_kids
41: mov qword ptr [rip + cg_lstr_has_alloc], 1
    jmp .Llsw_kids

# A straight-line loop can keep its final iteration and discard all
# earlier ones if the outer string is always replaced and never read.
# Whitelist scalar expressions only. Reject branches, partial stores,
# calls, aliases and control transfers that could skip the replacement.
.Llsw_overwrite:
    cmp eax, NODE_BLOCK; je .Llsw_kids
    cmp eax, NODE_LET; je .Llsw_local_store
    cmp eax, NODE_ASSIGN; je .Llsw_local_store
    cmp eax, NODE_BINARY; je .Llsw_kids
    cmp eax, NODE_CAST; je .Llsw_kids
    cmp eax, NODE_UNARY; je .Llsw_kids
    cmp eax, NODE_INT; je .Llsw_done
    cmp eax, NODE_STR; je .Llsw_done
    cmp eax, NODE_BOOL; je .Llsw_done
    cmp eax, NODE_METHOD; je .Llsw_simple_method
    cmp eax, NODE_LEN; je .Llsw_scalar_read
    cmp eax, NODE_IDENT; jne .Llsw_bad
.Llsw_scalar_read:
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, dword ptr [rip + cg_lstr_evac_vars]; je .Llsw_bad
    jmp .Llsw_scalar
.Llsw_simple_method:
    cmp qword ptr [r12 + NODE_OFF_B], -1; jne .Llsw_bad
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, BUILTIN_STR_LEN; je .Llsw_kids
    cmp edx, BUILTIN_TO_STRING; je .Llsw_kids
    jmp .Llsw_bad
.Llsw_local_store:
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
.Llsw_scalar:
    cmp edx, CG_MAX_VARS; jae .Llsw_bad
    mov rcx, qword ptr [rip + cg_lstr_vmeta]
    cmp dword ptr [rcx + rdx * 4], TY_F64; ja .Llsw_bad
    jmp .Llsw_kids

.Llsw_p2:
    cmp eax, NODE_BLOCK; jne 20f
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_UNSAFE; jnz .Llsw_bad
    jmp .Llsw_kids
20: cmp eax, NODE_RETURN; je 201f
    cmp eax, NODE_TRY_OP; jne 21f
    cmp dword ptr [r12 + NODE_OFF_SYM], 0; jne .Llsw_kids
201:
    mov rcx, qword ptr [rip + cg_lstr_fn]
    shl rcx, FN_SHIFT; add rcx, qword ptr [rip + g_fns]
    mov edi, dword ptr [rcx + FN_OFF_RET_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jnz .Llsw_bad
    jmp .Llsw_kids
21: cmp eax, NODE_ASSIGN; jne 22f
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Llsw_bad
    lea rcx, [rip + cg_lstr_local]
    cmp byte ptr [rcx + rdx], 0; jne .Llsw_kids
    mov rcx, qword ptr [rip + cg_lstr_vmeta]
    mov edi, dword ptr [rcx + rdx * 4]
    call cg_ty_may_hold_str
    test eax, eax; jz .Llsw_kids
    mov rcx, qword ptr [rip + cg_lstr_vmeta]
    cmp dword ptr [rcx + rdx * 4], TY_STR
    jne .Llsw_bad
    lea r8, [rip + cg_lstr_evac_vars]
    mov r9, qword ptr [rip + cg_lstr_evac_cnt]
    xor eax, eax
211: cmp rax, r9; jae 212f
    cmp dword ptr [r8 + rax * 4], edx; je .Llsw_kids
    inc eax; jmp 211b
212: cmp r9, 4; jae .Llsw_bad
    mov dword ptr [r8 + r9 * 4], edx
    inc r9
    mov qword ptr [rip + cg_lstr_evac_cnt], r9
    jmp .Llsw_kids
22: cmp eax, NODE_INDEX_ASSIGN; jne 23f
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Llsw_bad
    lea rcx, [rip + cg_lstr_local]
    cmp byte ptr [rcx + rdx], 0; jne .Llsw_kids
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_ty_may_hold_str
    test eax, eax; jnz .Llsw_bad
    jmp .Llsw_kids
23: cmp eax, NODE_FIELD_ASSIGN; jne 24f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jz .Llsw_kids
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    cmp rcx, -1; je .Llsw_bad
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Llsw_bad
    mov edx, dword ptr [rcx + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Llsw_bad
    lea rcx, [rip + cg_lstr_local]
    cmp byte ptr [rcx + rdx], 0; je .Llsw_bad
    jmp .Llsw_kids
24: cmp eax, NODE_METHOD; jne 25f
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, BUILTIN_VEC_PUSH; je 241f
    cmp edx, BUILTIN_MAP_SET; je 241f
    cmp edx, BUILTIN_SET_ADD; jne .Llsw_kids
241:
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    cmp rcx, -1; je .Llsw_bad
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rcx + NODE_OFF_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jz .Llsw_kids
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Llsw_bad
    mov edx, dword ptr [rcx + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Llsw_bad
    lea rcx, [rip + cg_lstr_local]
    cmp byte ptr [rcx + rdx], 0; je .Llsw_bad
    jmp .Llsw_kids
25: cmp eax, NODE_CALL_IND; jne 250f
    cmp qword ptr [rip + cg_prog_has_unsafe], 0; jne .Llsw_bad
    jmp .Llsw_kids
250: cmp eax, NODE_CALL; jne .Llsw_kids
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, 0x10000; jb 251f
    cmp edx, BUILTIN_ADDR_OF; je .Llsw_bad
    cmp edx, BUILTIN_FN_PTR; je .Llsw_bad
    cmp edx, BUILTIN_ASM; je .Llsw_bad
    cmp edx, BUILTIN_MEM_WRITE; je .Llsw_bad
    cmp edx, BUILTIN_MEM_WRITE8; je .Llsw_bad
    cmp edx, BUILTIN_MEM_WRITE16; je .Llsw_bad
    cmp edx, BUILTIN_MEM_WRITE32; je .Llsw_bad
    jmp .Llsw_kids
251:
    cmp qword ptr [rip + cg_prog_has_unsafe], 0; jne .Llsw_bad
    cmp rdx, qword ptr [rip + g_fn_count]; jae .Llsw_bad
    shl rdx, FN_SHIFT; add rdx, qword ptr [rip + g_fns]
    test dword ptr [rdx + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE | FLAG_EXPORT_C | (0xFF << FN_MUT_SHIFT)
    jnz .Llsw_bad
    mov ecx, dword ptr [rdx + FN_OFF_NPARAMS]
    xor ebx, ebx
252: cmp ebx, ecx; jae .Llsw_kids
    movzx edi, byte ptr [rdx + FN_OFF_PTYPES + rbx]
    cmp edi, TY_PTR; je .Llsw_bad
    cmp edi, TY_F64; jbe 253f
    cmp edi, TY_SLICE_BASE; jb .Llsw_bad
    cmp edi, TY_MSLICE_BASE; jae .Llsw_bad
253: inc ebx; jmp 252b

.Llsw_kids:
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK; je .Llsw_list_a
    cmp eax, NODE_ARRAY_LIT; je .Llsw_list_a
    cmp eax, NODE_STRUCT_LIT; je .Llsw_list_a
    cmp eax, NODE_ENUM_VAL; je .Llsw_list_a
    cmp eax, NODE_CALL; je .Llsw_list_a
    cmp eax, NODE_METHOD; je .Llsw_meth
    cmp eax, NODE_CALL_IND; je .Llsw_meth
    cmp eax, NODE_SWITCH; je .Llsw_sw
    cmp eax, NODE_MATCH;  je .Llsw_sw
    cmp eax, NODE_IF; je .Llsw_abc
    cmp eax, NODE_SLICE_EXPR; je .Llsw_abc
    cmp eax, NODE_FOR; je .Llsw_abcd
    cmp eax, NODE_FOR_RANGE; je .Llsw_abc
    cmp eax, NODE_FOR_EACH; je .Llsw_ac
    cmp eax, NODE_WHILE; je .Llsw_ab
    cmp eax, NODE_TRY; je .Llsw_ab
    cmp eax, NODE_BINARY; je .Llsw_ab
    cmp eax, NODE_COALESCE; je .Llsw_ab
    cmp eax, NODE_INDEX_ASSIGN; je .Llsw_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Llsw_ab
    cmp eax, NODE_LET; je .Llsw_a
    cmp eax, NODE_ASSIGN; je .Llsw_a
    cmp eax, NODE_RETURN; je .Llsw_a
    cmp eax, NODE_EXPR_STMT; je .Llsw_a
    cmp eax, NODE_UNARY; je .Llsw_a
    cmp eax, NODE_CAST; je .Llsw_a
    cmp eax, NODE_INDEX; je .Llsw_a
    cmp eax, NODE_FIELD; je .Llsw_a
    cmp eax, NODE_FIELD_INIT; je .Llsw_a
    cmp eax, NODE_OPT_WRAP; je .Llsw_a
    cmp eax, NODE_RES_OK; je .Llsw_a
    cmp eax, NODE_RES_ERR; je .Llsw_a
    cmp eax, NODE_TRY_OP; je .Llsw_a
    cmp eax, NODE_AWAIT; je .Llsw_a
    jmp .Llsw_done
.Llsw_meth:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_lstr_walk
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    jmp .Llsw_list_loop
.Llsw_sw:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_lstr_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_lstr_walk
    mov rbx, qword ptr [r12 + NODE_OFF_B]
.Llsw_sw_loop:
    cmp rbx, -1; je .Llsw_done
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_C]; mov esi, r13d; call cg_lstr_walk
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Llsw_sw_loop
.Llsw_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Llsw_list_loop:
    cmp rbx, -1; je .Llsw_done
    mov rdi, rbx; mov esi, r13d; call cg_lstr_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Llsw_list_loop
.Llsw_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov esi, r13d; call cg_lstr_walk
.Llsw_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_lstr_walk
.Llsw_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_lstr_walk
.Llsw_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_lstr_walk
    jmp .Llsw_done
.Llsw_ac:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_lstr_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_lstr_walk
    jmp .Llsw_done
.Llsw_bad:
    mov qword ptr [rip + cg_lstr_ok], 0
.Llsw_done:
    pop r13
    pop r12
    pop rbx
.Llsw_ret:
    ret

cg_loop_str_reclaim_ok:
    cmp qword ptr [rip + g_target], TARGET_X86_64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_OBJ; jne .Llsr_no
1:  cmp qword ptr [rip + cg_inl_active], 0; jne .Llsr_no
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Llsr_no
    cmp qword ptr [rip + cg_guard], 0; jne .Llsr_no
    mov rsi, qword ptr [rip + cg_cur_fn_idx]
    mov rdx, qword ptr [rip + cg_cur_vmeta]
    push rdi
    call cg_check_str_loop
    pop rdi
    cmp eax, 2
    jne .Llsr_done
    cmp qword ptr [rip + cg_lstr_evac_cnt], 1; jne .Llsr_no
    cmp qword ptr [rip + cg_prog_has_unsafe], 0; jne .Llsr_no
    cmp qword ptr [rip + cg_str_may_change], 0; jne .Llsr_no
    push r12
    mov r12, rdi
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_WHILE; je .Llsr_while
    cmp eax, NODE_FOR_RANGE; je .Llsr_range
    cmp eax, NODE_FOR_EACH; je .Llsr_range
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov esi, 3; call cg_lstr_walk
    jmp .Llsr_cond
.Llsr_while:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, 3; call cg_lstr_walk
.Llsr_cond:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, 3; call cg_lstr_walk
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_WHILE; je .Llsr_result
.Llsr_range:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, 3; call cg_lstr_walk
.Llsr_result:
    pop r12
    mov eax, dword ptr [rip + cg_lstr_ok]
    add eax, eax                            # 2 = rewind only on body entry
.Llsr_done:
    ret

# cg_check_str_loop(rdi=loop, rsi=function index, rdx=variable types)
# Returns: 0 = cannot reclaim, 1 = plain rewind, 2 = evacuating rewind (cg_lstr_evac_cnt in 1..4)
# Caller limits: ARM64 evacuates 1..4 strings; x86-64 evacuates at most 1 (straight-line overwrite
# via cg_loop_str_reclaim_ok); x86-32, ARM32, RV32 and RV64 accept only plain rewind (1, 0 moved).
.global cg_check_str_loop
cg_check_str_loop:
    cmp qword ptr [rip + cg_prog_is_mt], 0; jne .Llsr_no
    mov qword ptr [rip + cg_lstr_fn], rsi
    mov qword ptr [rip + cg_lstr_vmeta], rdx
    push rbx
    push r12
    mov r12, rdi
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_WHILE; je 2f
    cmp eax, NODE_FOR; je 3f
    cmp eax, NODE_FOR_EACH; je 31f
    cmp eax, NODE_FOR_RANGE; jne .Llsr_pop_no
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP; jnz .Llsr_pop_no
31: mov rbx, qword ptr [r12 + NODE_OFF_C]
    jmp 4f
2:  test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_ACCEPT; jnz .Llsr_pop_no
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    jmp 4f
3:  mov rbx, qword ptr [r12 + NODE_OFF_D]
4:  cmp rbx, -1; je .Llsr_pop_no
    mov rax, qword ptr [rip + cg_lstr_fn]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    movzx esi, word ptr [rax + FN_OFF_NVARS]
    cmp esi, CG_MAX_VARS; jbe 40f
    mov esi, CG_MAX_VARS
40: lea rdi, [rip + cg_lstr_local]
    call mem_zero
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_FOR_EACH
    jne 41f
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 41f
    lea rdi, [rip + cg_lstr_local]
    mov byte ptr [rdi + rax], 1
41: mov qword ptr [rip + cg_lstr_seen_n], 0
    mov qword ptr [rip + cg_lstr_has_alloc], 0
    mov qword ptr [rip + cg_lstr_evac_cnt], 0
    mov qword ptr [rip + cg_lstr_no_evac], 0
    mov qword ptr [rip + cg_lstr_ok], 1
    mov rdi, rbx; xor esi, esi; call cg_lstr_walk
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_WHILE; jne 50f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; xor esi, esi; call cg_lstr_walk
    jmp 5f
50: cmp dword ptr [r12 + NODE_OFF_KIND], NODE_FOR; jne 5f
    mov rdi, qword ptr [r12 + NODE_OFF_B]; xor esi, esi; call cg_lstr_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; xor esi, esi; call cg_lstr_walk
5:  cmp qword ptr [rip + cg_lstr_has_alloc], 0; je .Llsr_pop_no
    mov rdi, rbx; mov esi, 1; call cg_lstr_walk
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_WHILE; jne 60f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, 1; call cg_lstr_walk
    jmp 6f
60: cmp dword ptr [r12 + NODE_OFF_KIND], NODE_FOR; jne 6f
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, 1; call cg_lstr_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, 1; call cg_lstr_walk
6:  mov rax, qword ptr [rip + cg_lstr_ok]
    test eax, eax; jz 69f
    cmp qword ptr [rip + cg_lstr_evac_cnt], 0; je 69f
    cmp qword ptr [rip + cg_lstr_no_evac], 0; jne 68f
    mov eax, 2
    jmp 69f
68: xor eax, eax
69: pop r12
    pop rbx
    ret
.Llsr_pop_no:
    pop r12
    pop rbx
.Llsr_no:
    xor eax, eax
    ret

# cg_check_str_fn(rdi=fn_idx, rsi=vmeta) -> eax (1 if safe to rewind string arena on every return)
.global cg_check_str_fn
cg_check_str_fn:
    cmp qword ptr [rip + cg_prog_is_mt], 0; jne .Llsr_no
    cmp qword ptr [rip + cg_prog_has_unsafe], 0; jne .Llsr_no
    push rbx
    push r12
    mov qword ptr [rip + cg_lstr_fn], rdi
    mov qword ptr [rip + cg_lstr_vmeta], rsi
    mov r12, rdi
    shl r12, FN_SHIFT; add r12, qword ptr [rip + g_fns]
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE | FLAG_EXPORT_C | FLAG_FN_SRET | (0xFF << FN_MUT_SHIFT)
    jnz .Llsr_pop_no
    mov edi, dword ptr [r12 + FN_OFF_RET_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jnz .Llsr_pop_no
    # Reject functions taking mutable/pointer/aggregate parameters that could receive a string
    mov ecx, dword ptr [r12 + FN_OFF_NPARAMS]
    cmp ecx, 8; ja .Llsr_pop_no
    xor ebx, ebx
.Lcsf_pchk:
    cmp ebx, ecx; jae .Lcsf_pok
    movzx edi, byte ptr [r12 + FN_OFF_PTYPES + rbx]
    cmp edi, TY_PTR; je .Llsr_pop_no
    cmp edi, TY_F64; jbe 1f
    cmp edi, TY_SLICE_BASE; jb .Llsr_pop_no
    cmp edi, TY_MSLICE_BASE; jae .Llsr_pop_no
1:  inc ebx; jmp .Lcsf_pchk
.Lcsf_pok:
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    cmp rax, qword ptr [rip + g_node_count]; jae .Llsr_pop_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_B]   # body block
    cmp rbx, -1; je .Llsr_pop_no
    # Treat all function vars [0..nvars) as local to the function
    movzx ecx, word ptr [r12 + FN_OFF_NVARS]
    cmp ecx, CG_MAX_VARS; jae .Llsr_pop_no
    lea rdi, [rip + cg_lstr_local]
    xor eax, eax
2:  cmp eax, ecx; jae 3f
    mov byte ptr [rdi + rax], 1
    inc eax; jmp 2b
3:  mov qword ptr [rip + cg_lstr_seen_n], 0
    mov qword ptr [rip + cg_lstr_has_alloc], 0
    mov qword ptr [rip + cg_lstr_evac_cnt], 0
    mov qword ptr [rip + cg_lstr_no_evac], 0
    mov qword ptr [rip + cg_lstr_ok], 1
    mov rdi, rbx; mov esi, 2; call cg_lstr_walk
    cmp qword ptr [rip + cg_lstr_has_alloc], 0; je .Llsr_pop_no
    mov rdi, rbx; mov esi, 1; call cg_lstr_walk
    mov rax, qword ptr [rip + cg_lstr_ok]
    pop r12
    pop rbx
    ret

cg_fn_scan_str_scope:
    cmp rdi, -1; je .Lfss_ret
    push rbx
    push r12
    push qword ptr [rip + cg_str_active]
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_WHILE; je .Lfss_loop
    cmp eax, NODE_FOR; je .Lfss_loop
    cmp eax, NODE_FOR_RANGE; je .Lfss_loop
    cmp eax, NODE_FOR_EACH; jne .Lfss_desc
.Lfss_loop:
    mov rdi, r12
    call cg_loop_str_reclaim_ok
    test eax, eax; jz .Lfss_desc
    inc qword ptr [rip + cg_str_active]
    mov rax, qword ptr [rip + cg_str_active]
    cmp rax, qword ptr [rip + cg_str_mark_slots]
    jbe .Lfss_desc
    mov qword ptr [rip + cg_str_mark_slots], rax
.Lfss_desc:
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK; je .Lfss_blk
    cmp eax, NODE_IF; je .Lfss_if
    cmp eax, NODE_WHILE; je .Lfss_b
    cmp eax, NODE_FOR; je .Lfss_d
    cmp eax, NODE_FOR_RANGE; je .Lfss_c
    cmp eax, NODE_FOR_EACH; je .Lfss_c
    cmp eax, NODE_TRY; je .Lfss_try
    cmp eax, NODE_SWITCH; je .Lfss_sw
    cmp eax, NODE_MATCH;  je .Lfss_sw
    jmp .Lfss_done
.Lfss_blk:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je .Lfss_done
    mov rdi, rbx; call cg_fn_scan_str_scope
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lfss_if:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_fn_scan_str_scope
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call cg_fn_scan_str_scope
    jmp .Lfss_done
.Lfss_try:
    mov qword ptr [rip + cg_has_frame], 1
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_fn_scan_str_scope
.Lfss_b:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_fn_scan_str_scope
    jmp .Lfss_done
.Lfss_c:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call cg_fn_scan_str_scope
    jmp .Lfss_done
.Lfss_d:
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call cg_fn_scan_str_scope
    jmp .Lfss_done
.Lfss_sw:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call cg_fn_scan_str_scope
    mov rbx, qword ptr [r12 + NODE_OFF_B]
2:  cmp rbx, -1; je .Lfss_done
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_C]; call cg_fn_scan_str_scope
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
.Lfss_done:
    pop qword ptr [rip + cg_str_active]
    pop r12
    pop rbx
.Lfss_ret:
    ret

# Return whether this loop owns a mark. Sibling loops reuse the same slot.
cg_begin_str_scope:
    mov rax, qword ptr [rip + cg_str_active]
    cmp rax, qword ptr [rip + cg_str_mark_slots]
    jae 1f
    call cg_loop_str_reclaim_ok
    test eax, eax
    jz 1f
    inc qword ptr [rip + cg_str_active]
    push rax
    xor edi, edi
    call cg_emit_str_scope_op
    pop rax
    ret
1:  xor eax, eax
    ret

# edi=0 mark, 1 rewind innermost, 2 rewind outermost on function return
cg_emit_str_scope_op:
    push rbx
    mov ebx, edi
    mov edi, 7
    mov esi, dword ptr [rip + cg_str_mark_off]
    cmp ebx, 2
    je 4f
    mov eax, dword ptr [rip + cg_str_active]
    dec eax
    imul eax, eax, 24
    sub esi, eax
4:  call cg_emit_lea_rbp
    test ebx, ebx
    jnz 1f
    mov edi, 0xF631; call emit_u16
    jmp 2f
1:  mov edi, 0xBE; call emit_u8; mov edi, 1; call emit_u32
2:  mov edi, HELPER_STR_SCOPE
    mov esi, HBIT2_STR_SCOPE
    call emit_call_helper2
    test ebx, ebx
    jz 3f
    call cg_clear_str_cache
3:  pop rbx
    ret

# cg_emit_lea_rbp(edi=register field (0=rax, 6=rsi, 7=rdi), esi=disp32): lea reg, [rbp + disp8/disp32]
cg_emit_lea_rbp:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    mov edi, 0x48
    cmp ebx, 8
    jb 1f
    or edi, 4
1:  call emit_u8
    mov edi, 0x8D; call emit_u8
    movsx eax, r12b
    cmp eax, r12d
    jne 2f
    mov edi, ebx
    and edi, 7
    shl edi, 3
    or edi, 0x45                            # mod=01 (disp8), rm=5 (rbp)
    call emit_u8
    mov edi, r12d
    call emit_u8
    jmp 3f
2:  mov edi, ebx
    and edi, 7
    shl edi, 3
    or edi, 0x85                            # mod=10 (disp32), rm=5 (rbp)
    call emit_u8
    mov edi, r12d
    call emit_u32
3:  pop r12
    pop rbx
    ret

# cg_emit_load_rsi(edi=element type): rax = [rsi] (sign- or zero-extended)
cg_emit_load_rsi:
    mov ecx, edi
    lea rax, [rip + .Lld_rsi]
    lea rdi, [rax + rcx * 4]
    lea rax, [rip + .Lld_rsi_len]
    movzx esi, byte ptr [rax + rcx]
    jmp emit_bytes

# cg_emit_store_rsi(edi=element type): [rsi] = rax (element-sized store)
cg_emit_store_rsi:
    mov ecx, edi
    lea rax, [rip + .Lst_rsi]
    lea rdi, [rax + rcx * 4]
    lea rax, [rip + .Lst_rsi_len]
    movzx esi, byte ptr [rax + rcx]
    jmp emit_bytes

# emit_mem_sib(edi=op|flags, esi=reg_hw, edx=base_hw, ecx=idx_hw, r8d=disp8)
# Shared REX + opcode + ModRM + SIB + optional disp8 encoder for base + index*scale addressing:
#   edi bits 0..15  = opcode (1 byte if <= 0xFF, else 2-byte LE e.g. 0xB60F)
#   edi bit 16      = 1 to force REX.W (0x48), 0 to emit REX only if R/X/B != 0
#   edi bits 17..18 = SIB scale (0=*1, 1=*2, 2=*4, 3=*8)
emit_mem_sib:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov ebx, edi                            # op | flags
    mov r12d, esi                           # reg_hw (0..15)
    mov r13d, edx                           # base_hw (0..15)
    mov r14d, ecx                           # idx_hw (0..15, != 4)
    mov r15d, r8d                           # disp8
    mov eax, r12d; shr eax, 3; shl eax, 2   # REX.R
    mov ecx, r14d; shr ecx, 3; shl ecx, 1   # REX.X
    or eax, ecx
    mov ecx, r13d; shr ecx, 3               # REX.B
    or eax, ecx
    test ebx, 0x10000
    jnz 1f
    test eax, eax
    jz 2f
    or eax, 0x40
    jmp 11f
1:  or eax, 0x48
11: mov edi, eax; call emit_u8
2:  movzx edi, bx
    cmp edi, 0xFF
    ja 3f
    call emit_u8
    jmp 4f
3:  call emit_u16
4:  mov eax, r12d; and eax, 7; shl eax, 3
    or eax, 0x04                            # rm=4 (SIB)
    mov ecx, r13d; and ecx, 7
    test r15d, r15d
    jnz 5f
    cmp ecx, 5                              # rbp/r13 base requires mod=01 + disp8=0
    jne 6f
5:  or eax, 0x40                            # mod=01 (disp8)
6:  mov edi, eax; call emit_u8
    mov eax, ebx; shr eax, 17; and eax, 3; shl eax, 6
    mov ecx, r14d; and ecx, 7; shl ecx, 3
    or eax, ecx
    mov ecx, r13d; and ecx, 7
    or eax, ecx
    mov edi, eax; call emit_u8              # SIB
    test r15d, r15d
    jnz 7f
    mov ecx, r13d; and ecx, 7
    cmp ecx, 5
    jne 8f
7:  mov edi, r15d; call emit_u8             # disp8
8:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# emit_sib8_op(edi=opcode, esi=reg_hw, edx=base_hw, ecx=idx_hw)
# Emits 64-bit [base + idx*8] memory instruction (0x8B mov load, 0x89 mov store, 0x39 cmp mem,reg)
emit_sib8_op:
    or edi, 0x70000                         # REX.W | scale=8 (3 << 17)
    xor r8d, r8d
    jmp emit_mem_sib

# cg_try_slice8_info(rdi=NODE_INDEX / NODE_INDEX_ASSIGN ptr)
# Returns eax=1, ecx=ptr_reg_id, edx=len_reg_id if 8-byte slice with ptr & len in regs; else eax=0
cg_try_slice8_info:
    push rbx
    push r12
    mov r12, rdi
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lts8_no
    cmp ecx, TY_ARRAY_BASE
    jae .Lts8_no
    and ecx, 15
    lea rdx, [rip + g_ty_size]
    cmp byte ptr [rdx + rcx], 8
    jne .Lts8_no
    call cg_sym_loc
    cmp eax, 0
    jl .Lts8_no
    mov ebx, eax                            # ptr_reg_id
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    inc edi
    call cg_get_var_loc
    cmp eax, 0
    jl .Lts8_no
    mov edx, eax                            # len_reg_id
    mov ecx, ebx                            # ptr_reg_id
    mov eax, 1
    pop r12
    pop rbx
    ret
.Lts8_no:
    xor eax, eax
    pop r12
    pop rbx
    ret

# cg_try_slice1_info(rdi=NODE_INDEX / NODE_INDEX_ASSIGN ptr)
# Returns eax=1, ecx=ptr_reg_id, edx=len_reg_id, r8d=elem_ty if 1-byte slice in regs; else eax=0
cg_try_slice1_info:
    push rbx
    push r12
    mov r12, rdi
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jb .Lts1_no
    cmp ecx, TY_ARRAY_BASE; jae .Lts1_no
    and ecx, 15
    lea rdx, [rip + g_ty_size]
    cmp byte ptr [rdx + rcx], 1
    jne .Lts1_no
    push rcx
    call cg_sym_loc
    cmp eax, 0; jl 1f
    mov ebx, eax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    inc edi
    call cg_get_var_loc
    cmp eax, 0; jl 1f
    pop r8                                  # elem_ty
    mov edx, eax                            # len_reg_id
    mov ecx, ebx                            # ptr_reg_id
    mov eax, 1
    pop r12
    pop rbx
    ret
1:  pop rcx
.Lts1_no:
    xor eax, eax
    pop r12
    pop rbx
    ret

# cg_str_record_index(rdi=index node) -> eax=disp8, rsi=base expression,
# edi=base variable id (-1 for an inline product). Return eax=-1 on failure.
# For 0 <= i < s.len()/w and 0 <= k < w, i*w+k is in [0, s.len()).
# Check identities and address-taking after the full variable walk.
cg_str_record_index:
    cmp qword ptr [rip + cg_guard], 0; jne .Lsri_no
    cmp qword ptr [rip + cg_inl_active], 0; jne .Lsri_no
    mov r9d, dword ptr [rdi + NODE_OFF_SYM]
    mov r10, qword ptr [rip + cg_var_addr]
    cmp byte ptr [r10 + r9], 0; jne .Lsri_no
    xor r8d, r8d
    mov rsi, qword ptr [rdi + NODE_OFF_A]
    mov rax, rsi
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lsri_base
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lsri_base
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lsri_no
    mov rcx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lsri_no
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lsri_no
    mov r8, qword ptr [rcx + NODE_OFF_A]
    cmp r8, 127; ja .Lsri_no
    mov rsi, qword ptr [rax + NODE_OFF_A]
    mov rax, rsi
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
.Lsri_base:
    mov edi, -1
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; je .Lsri_mul
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsri_no
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_I64; jne .Lsri_no
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, CG_MAX_VARS; jae .Lsri_no
    cmp byte ptr [r10 + rdi], 0; jne .Lsri_no
    mov rcx, qword ptr [rip + cg_var_init]
    mov rax, qword ptr [rcx + rdi * 8]
    test rax, rax; jz .Lsri_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lsri_no
.Lsri_mul:
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_STAR; jne .Lsri_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lsri_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lsri_no
    mov ecx, dword ptr [rcx + NODE_OFF_SYM]
    cmp ecx, CG_MAX_VARS; jae .Lsri_no
    cmp byte ptr [r10 + rcx], 0; jne .Lsri_no
    mov rdx, qword ptr [rip + cg_str_range]
    inc r9d
    cmp dword ptr [rdx + rcx * 4], r9d; jne .Lsri_no
    mov rdx, qword ptr [rip + cg_str_stride]
    mov edx, dword ptr [rdx + rcx * 4]
    cmp r8d, edx; jae .Lsri_no
    mov rax, qword ptr [rax + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lsri_no
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lsri_no
    cmp qword ptr [rax + NODE_OFF_A], rdx; jne .Lsri_no
    mov eax, r8d
    ret
.Lsri_no:
    mov eax, -1
    ret

# emit_sib1_op(edi=kind(0=mov imm8, 1=cmp imm8, 2=movzx eax, 3=store al), esi=imm8 or load disp8, edx=base_hw, ecx=idx_hw)
emit_sib1_op:
    push rbx
    push r12
    mov ebx, edi                            # kind
    mov r12d, esi                           # imm8 (kinds 0,1) or disp8 (kind 2)
    xor r8d, r8d                            # disp8 = 0
    xor esi, esi                            # reg = /0
    cmp ebx, 0; je 1f
    cmp ebx, 1; je 2f
    cmp ebx, 3; je 3f
    mov edi, 0xB60F                         # movzx eax, byte [base + idx + disp8]
    mov r8d, r12d
    jmp 4f
1:  mov edi, 0xC6; jmp 4f                   # mov byte [base + idx], imm8
2:  mov edi, 0x80; mov esi, 7; jmp 4f       # cmp byte [base + idx], imm8
3:  mov edi, 0x88                           # mov byte [base + idx], al
4:  call emit_mem_sib
    cmp ebx, 2; jae 5f
    mov edi, r12d; call emit_u8             # imm8
5:  pop r12
    pop rbx
    ret

# emit_lea_sum_rax(edi=base_hw, esi=idx_hw): lea rax, [base_hw + idx_hw] (1 instruction)
emit_lea_sum_rax:
    mov eax, edi; and eax, 7
    cmp eax, 5; jne 1f
    mov eax, esi; and eax, 7
    cmp eax, 5; je 1f
    xchg edi, esi                           # avoid disp8=0 when only one reg is r13/rbp
1:  mov edx, edi                            # base_hw
    mov ecx, esi                            # idx_hw
    mov edi, 0x1008D                        # REX.W | opcode 0x8D (scale=1)
    xor esi, esi                            # reg = rax (0)
    xor r8d, r8d                            # disp8 = 0
    jmp emit_mem_sib

# A slice parameter has a fixed length. In an exclusive range ending
# at that length, 0 <= offset <= start <= i proves 0 <= i - offset < len.
# Use the symbol IDs because sibling ranges can share a register.
# edx = counter id, ecx = slice parameter id, r11 = offset in xs[i - offset].
# Clobbers rax and r8-r10.
cg_slice_counter_safe:
    xor eax, eax
    cmp qword ptr [rip + cg_guard], 0; jne 9f
    cmp qword ptr [rip + cg_inl_active], 0; jne 9f
    cmp qword ptr [rip + cg_par_acc_id], -1; jne 9f
    cmp edx, CG_MAX_VARS; jae 9f
    cmp ecx, CG_MAX_VARS; jae 9f
    mov r8, qword ptr [rip + cg_range_head]
    test r8, r8; jz 9f
    mov r9, qword ptr [rip + cg_loop_depth]
    cmp qword ptr [r8 + 8], r9; jne 9f
    mov r8, qword ptr [r8 + 24]
    cmp dword ptr [r8 + NODE_OFF_SYM], edx; jne 9f
    test dword ptr [r8 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz 9f
    test dword ptr [r8 + NODE_OFF_EXTRA], 1; jnz 9f
    mov r9, qword ptr [rip + cg_var_addr]
    cmp byte ptr [r9 + rdx], 0; jne 9f
    cmp byte ptr [r9 + rcx], 0; jne 9f
    mov r9, qword ptr [rip + cg_var_is_param]
    cmp byte ptr [r9 + rcx], 0; je 9f
    mov r9, qword ptr [r8 + NODE_OFF_B]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_LEN; jne 9f
    cmp dword ptr [r9 + NODE_OFF_SYM], ecx; jne 9f
    movzx r10d, byte ptr [r9 + NODE_OFF_AUX]
    cmp r10d, TY_SLICE_BASE; jb 9f
    cmp r10d, TY_ARRAY_BASE; jae 9f
    mov r9, qword ptr [r8 + NODE_OFF_A]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne 9f
    test dword ptr [r9 + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz 9f
    test r11, r11; js 9f
    cmp qword ptr [r9 + NODE_OFF_A], r11; setge al
9:  ret

# cg_emit_slice_bchk_var(edi=idx_reg, esi=len_reg, edx=idx_sym, ecx=base_sym)
# Emits bounds check unless idx_sym is already proven < base_sym.len; records fact on check.
cg_emit_slice_bchk_var:
    xor r11d, r11d
    call cg_slice_counter_safe
    test eax, eax; jz 1f
    ret
1:
    cmp qword ptr [rip + cg_guard], 0
    jne cg_emit_slice_bchk_reg
    cmp edx, CG_MAX_VARS
    jae cg_emit_slice_bchk_reg
    lea r8, [rip + cg_bchk_base]
    lea r9d, [ecx + 1]
    cmp dword ptr [r8 + rdx * 4], r9d
    jne 1f
    ret
1:  push rdx
    push r9
    call cg_emit_slice_bchk_reg
    pop r9
    pop rdx
    lea r8, [rip + cg_bchk_base]
    mov r10, qword ptr [rip + cg_bchk_n]
    cmp r10, 256
    jae 2f
    lea r11, [rip + cg_bchk_log]
    mov dword ptr [r11 + r10 * 8], edx
    mov eax, dword ptr [r8 + rdx * 4]
    mov dword ptr [r11 + r10 * 8 + 4], eax
    inc r10
    mov qword ptr [rip + cg_bchk_n], r10
2:  mov dword ptr [r8 + rdx * 4], r9d
    # Bounds check passed: idx_sym is proven in [0, 2^60 - 2]
    mov edi, edx
    xor esi, esi
    mov rdx, 0x0FFFFFFFFFFFFFFE
    jmp cg_fact_narrow

# emit_mov_abi_from_reg(edi=abi_idx 0..5, esi=reg_id 4..8): mov abi_reg, reg_id
emit_mov_abi_from_reg:
    push rbx
    push r12
    mov ebx, edi                            # abi_idx (dst)
    mov r12d, esi                           # reg_id (src)
    lea rcx, [rip + .Lreg_hi]
    movzx eax, byte ptr [rcx + r12]         # src_hi -> REX.R (opcode 0x89: mov r/m, r)
    shl eax, 2
    lea rcx, [rip + .Labi_hi]
    movzx edx, byte ptr [rcx + rbx]         # dst_hi -> REX.B
    or eax, edx
    or eax, 0x48
    mov edi, eax; call emit_u8
    mov edi, 0x89; call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx eax, byte ptr [rcx + r12]         # src_r3 -> reg field
    shl eax, 3
    lea rcx, [rip + .Labi_r3]
    movzx edx, byte ptr [rcx + rbx]         # dst_r3 -> rm field
    or eax, edx
    or eax, 0xC0
    mov edi, eax; call emit_u8
    pop r12
    pop rbx
    ret

# cg_emit_slice_bchk_reg(edi=idx_reg_id, esi=len_reg_id): bounds-check idx < len in regs
cg_emit_slice_bchk_reg:
    push rbx
    push r12
    push r13
    mov ebx, edi                            # idx_reg_id
    mov r12d, esi                           # len_reg_id
    call emit_cmp_rr                        # cmp idx_reg, len_reg
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x8B
    mov esi, ebx
    mov edx, 2
    call emit_rex_op_rm                     # mov rdx, idx_reg
    mov edi, 0x8B
    mov esi, r12d
    mov edx, 1
    call emit_rex_op_rm                     # mov rcx, len_reg
    mov edi, 0x72
    mov esi, TRAP_INDEX
    mov rdx, r13
    call cg_emit_skip_trap_px
    pop r13
    pop r12
    pop rbx
    ret

# cg_node_has_call(rdi=node_idx) -> eax (1 if the subtree can clobber caller registers)
cg_node_has_call:
    cmp rdi, -1
    jne 1f
    xor eax, eax
    ret
1:  push rbx
    push r12
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_CALL
    jne 20f
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ecx, BUILTIN_MEM_READ;   je .Lnhc_list_a
    cmp ecx, BUILTIN_MEM_READ8;  je .Lnhc_list_a
    cmp ecx, BUILTIN_MEM_READ16; je .Lnhc_list_a
    cmp ecx, BUILTIN_MEM_READ32; je .Lnhc_list_a
    jmp .Lnhc_yes
20: cmp eax, NODE_FOR_RANGE
    jne 2f
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jnz .Lnhc_yes
2:  cmp eax, NODE_BLOCK
    je .Lnhc_list_a
    cmp eax, NODE_ARRAY_LIT
    je .Lnhc_list_a
    cmp eax, NODE_STRUCT_LIT
    je .Lnhc_list_a
    cmp eax, NODE_ENUM_VAL
    je .Lnhc_list_a
    cmp eax, NODE_SWITCH
    je .Lnhc_switch
    cmp eax, NODE_MATCH
    je .Lnhc_switch
    cmp eax, NODE_CASE
    je .Lnhc_case
    cmp eax, NODE_IF
    je .Lnhc_abc
    cmp eax, NODE_SLICE_EXPR
    je .Lnhc_abc
    cmp eax, NODE_FOR_RANGE
    je .Lnhc_abc
    cmp eax, NODE_FOR
    je .Lnhc_abcd
    cmp eax, NODE_WHILE
    je .Lnhc_ab
    cmp eax, NODE_FOR_EACH
    je .Lnhc_abc
    cmp eax, NODE_INDEX_ASSIGN
    je .Lnhc_ab
    cmp eax, NODE_FIELD_ASSIGN
    je .Lnhc_ab
    cmp eax, NODE_TRY
    je .Lnhc_ab
    cmp eax, NODE_COALESCE
    je .Lnhc_ab
    cmp eax, NODE_METHOD
    je .Lnhc_yes
    cmp eax, NODE_CALL_IND
    je .Lnhc_yes
    cmp eax, NODE_AWAIT
    je .Lnhc_yes
    cmp eax, NODE_CLOSURE
    jne 201f
    cmp dword ptr [r12 + NODE_OFF_AUX], 0
    jne .Lnhc_yes
    xor eax, eax
    jmp .Lnhc_ret
201:
    cmp eax, NODE_BINARY
    jne 21f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lnhc_yes
    jmp .Lnhc_ab
21: cmp eax, NODE_INDEX
    jne 22f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lnhc_yes
    jmp .Lnhc_a
22: cmp eax, NODE_LEN
    jne 23f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lnhc_yes
    xor eax, eax
    jmp .Lnhc_ret
23: cmp eax, NODE_LET
    je .Lnhc_binding
    cmp eax, NODE_ASSIGN
    je .Lnhc_binding
    cmp eax, NODE_RETURN
    je .Lnhc_a
    cmp eax, NODE_EXPR_STMT
    je .Lnhc_a
    cmp eax, NODE_UNARY
    je .Lnhc_a
    cmp eax, NODE_CAST
    je .Lnhc_a
    cmp eax, NODE_FIELD
    je .Lnhc_a
    cmp eax, NODE_FIELD_INIT
    je .Lnhc_a
    cmp eax, NODE_OPT_WRAP
    je .Lnhc_a
    cmp eax, NODE_RES_OK
    je .Lnhc_a
    cmp eax, NODE_RES_ERR
    je .Lnhc_a
    cmp eax, NODE_TRY_OP
    je .Lnhc_a
    cmp eax, NODE_INT;        je .Lnhc_no
    cmp eax, NODE_STR;        je .Lnhc_no
    cmp eax, NODE_BOOL;       je .Lnhc_no
    cmp eax, NODE_IDENT;      je .Lnhc_no
    cmp eax, NODE_FLOAT;      je .Lnhc_no
    cmp eax, NODE_NULL;       je .Lnhc_no
    cmp eax, NODE_BREAK;      je .Lnhc_no
    cmp eax, NODE_CONTINUE;   je .Lnhc_no
    cmp eax, NODE_OPT_UNWRAP; je .Lnhc_no
    cmp eax, NODE_CAP_LOAD;   je .Lnhc_no
    mov edi, eax
    call cg_ice_unknown_node
.Lnhc_binding:
    # Copying a borrowed container can call a helper for an identifier RHS.
    movzx eax, byte ptr [r12 + NODE_OFF_TYPE]
    sub eax, TY_SB
    cmp eax, TY_SLICE_BASE - TY_SB
    jb .Lnhc_yes
    jmp .Lnhc_a
.Lnhc_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lnhc_ll:
    cmp rbx, -1
    je .Lnhc_no
    mov rdi, rbx
    call cg_node_has_call
    test eax, eax
    jnz .Lnhc_yes
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lnhc_ll
.Lnhc_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_node_has_call
    test eax, eax
    jnz .Lnhc_yes
.Lnhc_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_node_has_call
    test eax, eax
    jnz .Lnhc_yes
.Lnhc_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_node_has_call
    test eax, eax
    jnz .Lnhc_yes
.Lnhc_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_node_has_call
    jmp .Lnhc_ret
.Lnhc_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_node_has_call
    test eax, eax; jnz .Lnhc_yes
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call cg_node_has_call
    test eax, eax; jnz .Lnhc_yes
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_node_has_call
    jmp .Lnhc_ret
.Lnhc_case:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_node_has_call
    jmp .Lnhc_ret
.Lnhc_no:
    xor eax, eax
    jmp .Lnhc_ret
.Lnhc_yes:
    mov eax, 1
.Lnhc_ret:
    pop r12
    pop rbx
    ret

# cg_expr_rdi_safe(rdi=node_idx) -> eax (1 if cg_emit_expr is guaranteed never to write rdi
# when cg_rdi_busy > 0; allows integer arithmetic + memRead* subtrees, zero calls/strings/indices)
cg_expr_rdi_safe:
    mov esi, -1
    mov edx, 1
    jmp cg_expr_pure_int

# cg_expr_pure_int_no_var(rdi=node_idx, esi=forbidden_var_id) -> eax (1 if pure int scalar
# whose emitted code preserves rsi/rdi; this compile-time routine clobbers rdi/rsi/rdx)
cg_expr_pure_int_no_var:
    xor edx, edx
# cg_expr_pure_int(rdi=node_idx, esi=forbidden_var_id or -1, edx=allow_mem_read) -> eax (0 or 1)
cg_expr_pure_int:
    cmp rdi, -1; je .Lepi_no
    push rbx
    push r12
    push r13
    mov ebx, esi
    mov r13d, edx
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_INT;    je .Lepi_yes
    cmp eax, NODE_BOOL;   je .Lepi_yes
    cmp eax, NODE_IDENT;  je .Lepi_ident
    cmp eax, NODE_UNARY;  je .Lepi_unary
    cmp eax, NODE_CAST;   je .Lepi_cast
    cmp eax, NODE_BINARY; je .Lepi_bin
    cmp eax, NODE_CALL;   je .Lepi_call
    jmp .Lepi_no_pop
.Lepi_ident:
    cmp dword ptr [r12 + NODE_OFF_FLAGS], 0; jne .Lepi_no_pop
    cmp ebx, -1; je 1f
    cmp dword ptr [r12 + NODE_OFF_SYM], ebx; je .Lepi_no_pop
1:  mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I64;  je .Lepi_yes
    cmp eax, TY_BOOL; je .Lepi_yes
    cmp eax, TY_I8;   jb .Lepi_no_pop
    cmp eax, TY_U64;  jbe .Lepi_yes
    jmp .Lepi_no_pop
.Lepi_unary:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I64;  je 1f
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I8;   jb .Lepi_no_pop
    cmp eax, TY_U64;  ja .Lepi_no_pop
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    mov edx, r13d
    call cg_expr_pure_int
    jmp .Lepi_ret
.Lepi_cast:
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TY_I64; je 1f
    cmp eax, TY_I8;  jb .Lepi_no_pop
    cmp eax, TY_U64; ja .Lepi_no_pop
1:  mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 2f
    cmp eax, TY_I8;  jb .Lepi_no_pop
    cmp eax, TY_U64; ja .Lepi_no_pop
2:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    mov edx, r13d
    call cg_expr_pure_int
    jmp .Lepi_ret
.Lepi_call:
    test r13d, r13d; jz .Lepi_no_pop
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, BUILTIN_MEM_READ;   je 1f
    cmp eax, BUILTIN_MEM_READ8;  je 1f
    cmp eax, BUILTIN_MEM_READ16; je 1f
    cmp eax, BUILTIN_MEM_READ32; jne .Lepi_no_pop
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    mov edx, r13d
    call cg_expr_pure_int
    jmp .Lepi_ret
.Lepi_bin:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64;  je 1f
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I8;   jb .Lepi_no_pop
    cmp eax, TY_U64;  ja .Lepi_no_pop
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    mov edx, r13d
    call cg_expr_pure_int
    test eax, eax; jz .Lepi_ret
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, ebx
    mov edx, r13d
    call cg_expr_pure_int
    jmp .Lepi_ret
.Lepi_yes:
    mov eax, 1
    jmp .Lepi_ret
.Lepi_no_pop:
    xor eax, eax
.Lepi_ret:
    pop r13
    pop r12
    pop rbx
    ret
.Lepi_no:
    xor eax, eax
    ret

# cg_mark_var_cl(edi=var_id): mark var (and slice len partner) as live across calls (unless 2=call-free inner local)
cg_mark_var_cl:
    cmp edi, 0
    jl 9f
    cmp edi, CG_MAX_VARS
    jae 9f
    mov rcx, qword ptr [rip + cg_var_call_live]
    cmp byte ptr [rcx + rdi], 2
    je 9f
    mov byte ptr [rcx + rdi], 1
    mov rdx, qword ptr [rip + cg_cur_vmeta]
    movzx eax, byte ptr [rdx + rdi * 4]
    cmp eax, TY_SLICE_BASE
    jb 9f
    cmp eax, TY_ARRAY_BASE
    jae 9f
    inc edi
    cmp edi, CG_MAX_VARS
    jae 9f
    mov byte ptr [rcx + rdi], 1
9:  ret

# cg_mark_local_decls_cf(rdi=node_idx): mark declarations inside a call-free inner loop as 2 (caller-saved eligible)
cg_mark_local_decls_cf:
    cmp rdi, -1
    je 9f
    push rbx
    push r12
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_LET
    je .Lmcf_let
    cmp eax, NODE_FOR_RANGE
    je .Lmcf_loop
    cmp eax, NODE_FOR_EACH
    je .Lmcf_loop
    cmp eax, NODE_BLOCK
    je .Lmcf_list
    cmp eax, NODE_IF
    je .Lmcf_if
    cmp eax, NODE_WHILE
    je .Lmcf_b
    jmp .Lmcf_ret
.Lmcf_let:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, 0; jl .Lmcf_ret
    cmp eax, CG_MAX_VARS; jae .Lmcf_ret
    mov rcx, qword ptr [rip + cg_var_call_live]
    cmp byte ptr [rcx + rax], 0; jne .Lmcf_ret
    mov byte ptr [rcx + rax], 2
    jmp .Lmcf_ret
.Lmcf_loop:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, 0; jl 1f
    cmp eax, CG_MAX_VARS; jae 1f
    mov rcx, qword ptr [rip + cg_var_call_live]
    cmp byte ptr [rcx + rax], 0; jne 1f
    mov byte ptr [rcx + rax], 2
1:  mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    cmp eax, CG_MAX_VARS; jae 2f
    mov rcx, qword ptr [rip + cg_var_call_live]
    cmp byte ptr [rcx + rax], 0; jne 2f
    mov byte ptr [rcx + rax], 2
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_mark_local_decls_cf
    jmp .Lmcf_ret
.Lmcf_list:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
3:  cmp rbx, -1; je .Lmcf_ret
    mov rdi, rbx
    call cg_mark_local_decls_cf
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 3b
.Lmcf_if:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_mark_local_decls_cf
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_mark_local_decls_cf
    jmp .Lmcf_ret
.Lmcf_b:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_mark_local_decls_cf
.Lmcf_ret:
    pop r12
    pop rbx
9:  ret

# cg_scalar_tail(rdi=node_idx) -> eax=1 if the subtree contains only
# scalar code and raw memory loads/stores that leave the register pool
# intact. Unknown nodes, aggregate operations and calls end the suffix.
cg_scalar_tail:
    cmp rdi, -1; je .Lstail_yes
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_INT; je .Lstail_yes
    cmp eax, NODE_IDENT; je .Lstail_bind
    cmp eax, NODE_LET; je .Lstail_bind
    cmp eax, NODE_ASSIGN; je .Lstail_bind
    cmp eax, NODE_IF; je .Lstail_if
    cmp eax, NODE_BLOCK; je .Lstail_list
    cmp eax, NODE_EXPR_STMT; je .Lstail_a
    cmp eax, NODE_UNARY; je .Lstail_a
    cmp eax, NODE_BINARY; jne 1f
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64; je .Lstail_b
    jmp .Lstail_no
1:  cmp eax, NODE_CALL; jne .Lstail_no
    mov eax, dword ptr [rdi + NODE_OFF_SYM]
    cmp eax, BUILTIN_MEM_READ; jb .Lstail_no
    cmp eax, BUILTIN_MEM_WRITE32; ja .Lstail_no
.Lstail_list:
    mov rdi, qword ptr [rdi + NODE_OFF_A]
1:  cmp rdi, -1; je .Lstail_yes
    push rdi
    call cg_scalar_tail
    pop rdi
    test eax, eax; jz .Lstail_no
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rdi + NODE_OFF_NEXT]
    jmp 1b
.Lstail_if:
    push rdi
    mov rdi, qword ptr [rdi + NODE_OFF_C]
    call cg_scalar_tail
    pop rdi
    test eax, eax; jz .Lstail_no
.Lstail_b:
    push rdi
    mov rdi, qword ptr [rdi + NODE_OFF_B]
    call cg_scalar_tail
    pop rdi
    test eax, eax; jz .Lstail_no
.Lstail_a:
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    jmp cg_scalar_tail
.Lstail_bind:
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp ecx, CG_MAX_VARS; jae .Lstail_no
    mov rdx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rdx + rcx * 4], TY_I64; jne .Lstail_no
    cmp eax, NODE_IDENT; jne .Lstail_a
.Lstail_yes:
    mov eax, 1
    ret
.Lstail_no:
    xor eax, eax
    ret

# cg_mark_scalar_tail(r12=NODE_FOR_RANGE ptr):
# A local declared after the final call in its lexical block cannot
# live across another call, even if an enclosing loop calls again on
# the next iteration. The final call's result also starts life here.
cg_mark_scalar_tail:
    cmp qword ptr [rip + cg_cur_fn_has_drop], 0; jne 9f
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je 9f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BLOCK; jne 9f
    push rbx
    push r13
    mov rbx, qword ptr [rdi + NODE_OFF_A]
    mov r13, -1
1:  cmp rbx, -1; je 3f
    mov rdi, rbx
    call cg_scalar_tail
    mov rcx, rbx
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    test eax, eax; jnz 2f
    mov r13, -1
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_LET; jne 4f
    mov eax, dword ptr [rcx + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 4f
    mov rdx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rdx + rax * 4], TY_I64; jne 4f
2:  cmp r13, -1; cmove r13, rbx
4:  movsxd rbx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 1b
3:  cmp r13, -1; je 8f
    mov rdi, r13
    call cg_mark_local_decls_cf
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    jmp 3b
8:  pop r13
    pop rbx
9:  ret

# cg_mark_subtree_cl(rdi=node_idx): mark every variable referenced in subtree as call-live
cg_mark_subtree_cl:
    cmp rdi, -1
    je 9f
    push rbx
    push r12
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_IDENT
    je .Lmsc_sym_only
    cmp eax, NODE_OPT_UNWRAP
    je .Lmsc_sym_only
    cmp eax, NODE_CAP_LOAD
    je .Lmsc_sym_only
    cmp eax, NODE_LEN
    je .Lmsc_sym_only
    cmp eax, NODE_LET
    je .Lmsc_sym_a
    cmp eax, NODE_ASSIGN
    je .Lmsc_sym_a
    cmp eax, NODE_INDEX
    je .Lmsc_sym_a
    cmp eax, NODE_INDEX_ASSIGN
    je .Lmsc_sym_ab
    cmp eax, NODE_FOR_RANGE
    je .Lmsc_sym_abc
    cmp eax, NODE_FOR_EACH
    je .Lmsc_foreach
    cmp eax, NODE_CALL
    je .Lmsc_list_a
    cmp eax, NODE_BLOCK
    je .Lmsc_list_a
    cmp eax, NODE_ARRAY_LIT
    je .Lmsc_list_a
    cmp eax, NODE_STRUCT_LIT
    je .Lmsc_list_a
    cmp eax, NODE_ENUM_VAL
    je .Lmsc_list_a
    cmp eax, NODE_SWITCH
    je .Lmsc_switch
    cmp eax, NODE_MATCH
    je .Lmsc_switch
    cmp eax, NODE_CASE
    je .Lmsc_case
    cmp eax, NODE_IF
    je .Lmsc_abc
    cmp eax, NODE_SLICE_EXPR
    je .Lmsc_abc
    cmp eax, NODE_FOR
    je .Lmsc_abcd
    cmp eax, NODE_WHILE
    je .Lmsc_ab
    cmp eax, NODE_BINARY
    je .Lmsc_ab
    cmp eax, NODE_FIELD_ASSIGN
    je .Lmsc_ab
    cmp eax, NODE_TRY
    je .Lmsc_sym_ab
    cmp eax, NODE_COALESCE
    je .Lmsc_sym_ab
    cmp eax, NODE_METHOD
    je .Lmsc_method
    cmp eax, NODE_CALL_IND
    je .Lmsc_method
    cmp eax, NODE_CLOSURE
    je .Lmsc_closure
    cmp eax, NODE_RETURN
    je .Lmsc_a
    cmp eax, NODE_EXPR_STMT
    je .Lmsc_a
    cmp eax, NODE_UNARY
    je .Lmsc_a
    cmp eax, NODE_CAST
    je .Lmsc_a
    cmp eax, NODE_FIELD
    je .Lmsc_a
    cmp eax, NODE_FIELD_INIT
    je .Lmsc_a
    cmp eax, NODE_OPT_WRAP
    je .Lmsc_a
    cmp eax, NODE_RES_OK
    je .Lmsc_a
    cmp eax, NODE_RES_ERR
    je .Lmsc_a
    cmp eax, NODE_TRY_OP
    je .Lmsc_a
    cmp eax, NODE_AWAIT
    je .Lmsc_a
    cmp eax, NODE_INT;      je .Lmsc_ret
    cmp eax, NODE_STR;      je .Lmsc_ret
    cmp eax, NODE_BOOL;     je .Lmsc_ret
    cmp eax, NODE_FLOAT;    je .Lmsc_ret
    cmp eax, NODE_NULL;     je .Lmsc_ret
    cmp eax, NODE_BREAK;    je .Lmsc_ret
    cmp eax, NODE_CONTINUE; je .Lmsc_ret
    mov edi, eax
    call cg_ice_unknown_node
.Lmsc_sym_only:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_mark_var_cl
    jmp .Lmsc_ret
.Lmsc_closure:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    test eax, eax
    jz .Lmsc_ret
    dec eax
    imul rbx, rax, CAP_ENTRY_SIZE
    lea rcx, [rip + g_captures]
    add rbx, rcx
    xor r12d, r12d
1:  cmp r12d, dword ptr [rbx + 0]
    jae .Lmsc_ret
    mov edi, dword ptr [rbx + 16 + r12 * 4]
    call cg_mark_var_cl
    inc r12d
    jmp 1b
.Lmsc_sym_a:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_mark_var_cl
    jmp .Lmsc_a
.Lmsc_sym_ab:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_mark_var_cl
    jmp .Lmsc_ab
.Lmsc_sym_abc:
    # If this inner for-range loop contains no calls, its own local declarations never cross a call
    mov rdi, r12
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    call cg_node_has_call
    test eax, eax
    jz 2f
    call cg_mark_scalar_tail
    jmp 1f
2:  mov rdi, r12
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    call cg_mark_local_decls_cf
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_mark_var_cl
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    call cg_mark_var_cl
    jmp .Lmsc_abc
.Lmsc_foreach:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_mark_var_cl
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    call cg_mark_var_cl
    jmp .Lmsc_abc
.Lmsc_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lmsc_ll:
    cmp rbx, -1
    je .Lmsc_ret
    mov rdi, rbx
    call cg_mark_subtree_cl
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lmsc_ll
.Lmsc_method:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_mark_subtree_cl
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    jmp .Lmsc_ll
.Lmsc_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_mark_subtree_cl
.Lmsc_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_mark_subtree_cl
.Lmsc_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_mark_subtree_cl
.Lmsc_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_mark_subtree_cl
    jmp .Lmsc_ret
.Lmsc_switch:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_mark_var_cl
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_mark_subtree_cl
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call cg_mark_subtree_cl
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_mark_subtree_cl
    jmp .Lmsc_ret
.Lmsc_case:
    mov rbx, qword ptr [r12 + NODE_OFF_B]
3:  cmp rbx, -1; je 4f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_mark_var_cl
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 3b
4:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_mark_subtree_cl
.Lmsc_ret:
    pop r12
    pop rbx
9:  ret

# cg_walk_call_live(rdi=stmt_idx, esi=seen_call) -> eax (new seen_call)
# Walks statement list; any var referenced inside or after a call (or inside a loop with a call) is marked call-live.
cg_walk_call_live:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
    mov r13d, esi                           # seen_call
.Lwcl_loop:
    cmp rbx, -1
    je .Lwcl_done
    mov r12, rbx
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    test r13d, r13d
    jnz .Lwcl_mark_all
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK
    je .Lwcl_block
    cmp eax, NODE_IF
    je .Lwcl_if
    mov rdi, rbx
    call cg_node_has_call
    test eax, eax
    jz .Lwcl_next
    mov r13d, 1
.Lwcl_mark_all:
    mov rdi, rbx
    call cg_mark_subtree_cl
    jmp .Lwcl_next
.Lwcl_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call cg_walk_call_live
    mov r13d, eax
    jmp .Lwcl_next
.Lwcl_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_node_has_call
    test eax, eax
    jz 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_mark_subtree_cl
    mov r13d, 1
1:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call cg_walk_call_live
    mov r14d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, r13d
    call cg_walk_call_live
    or eax, r14d
    mov r13d, eax
.Lwcl_next:
    movsxd rbx, dword ptr [r12 + NODE_OFF_NEXT]
    jmp .Lwcl_loop
.Lwcl_done:
    mov eax, r13d
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_match_read_wrapper(edi=fn_idx) -> rax = panic NODE_STR idx, or -1
# Recognizes `function f(p: str): str { try { return fs.readFile(p)?; } catch (e) { panic("msg"); } [return ...;] }`
cg_match_read_wrapper:
    mov rax, -1
    mov edi, edi
    cmp rdi, qword ptr [rip + g_fn_count]; jae .Lmrw_ret
    mov rcx, rdi; shl rcx, FN_SHIFT; add rcx, qword ptr [rip + g_fns]
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Lmrw_ret
    cmp dword ptr [rcx + FN_OFF_RET_TYPE], TY_STR; jne .Lmrw_ret
    cmp dword ptr [rcx + FN_OFF_NPARAMS], 1; jne .Lmrw_ret
    cmp byte ptr [rcx + FN_OFF_PTYPES], TY_STR; jne .Lmrw_ret
    mov r9, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rcx + FN_OFF_NODE]
    shl rcx, NODE_SHIFT; add rcx, r9        # NODE_FN
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    cmp rdx, -1; je .Lmrw_ret
    shl rdx, NODE_SHIFT; add rdx, r9
    mov r8d, dword ptr [rdx + NODE_OFF_SYM] # p0 sym
    mov rcx, qword ptr [rcx + NODE_OFF_B]
    cmp rcx, -1; je .Lmrw_ret
    shl rcx, NODE_SHIFT; add rcx, r9
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BLOCK; jne .Lmrw_ret
    mov rcx, qword ptr [rcx + NODE_OFF_A]   # stmt0
    cmp rcx, -1; je .Lmrw_ret
    shl rcx, NODE_SHIFT; add rcx, r9
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_TRY; jne .Lmrw_ret
    # Allow either no trailing stmt or a single unreachable return after try/catch
    movsxd rdx, dword ptr [rcx + NODE_OFF_NEXT]
    cmp rdx, -1; je 1f
    shl rdx, NODE_SHIFT; add rdx, r9
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_RETURN; jne .Lmrw_ret
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1; jne .Lmrw_ret
1:  # Try block: single `return fs.readFile(p0)?;`
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    cmp rdx, -1; je .Lmrw_ret
    shl rdx, NODE_SHIFT; add rdx, r9
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BLOCK; jne .Lmrw_ret
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, -1; je .Lmrw_ret
    shl rdx, NODE_SHIFT; add rdx, r9
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1; jne .Lmrw_ret
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_RETURN; jne .Lmrw_ret
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, -1; je .Lmrw_ret
    shl rdx, NODE_SHIFT; add rdx, r9
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_TRY_OP; jne .Lmrw_ret
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, -1; je .Lmrw_ret
    shl rdx, NODE_SHIFT; add rdx, r9
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_CALL; jne .Lmrw_ret
    cmp dword ptr [rdx + NODE_OFF_SYM], BUILTIN_FS_READ_FILE; jne .Lmrw_ret
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, -1; je .Lmrw_ret
    shl rdx, NODE_SHIFT; add rdx, r9
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1; jne .Lmrw_ret
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lmrw_ret
    cmp dword ptr [rdx + NODE_OFF_SYM], r8d; jne .Lmrw_ret
    # Catch block: single `panic("literal");`
    mov rdx, qword ptr [rcx + NODE_OFF_B]
    cmp rdx, -1; je .Lmrw_ret
    shl rdx, NODE_SHIFT; add rdx, r9
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BLOCK; jne .Lmrw_ret
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, -1; je .Lmrw_ret
    shl rdx, NODE_SHIFT; add rdx, r9
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1; jne .Lmrw_ret
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_EXPR_STMT; jne .Lmrw_ret
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, -1; je .Lmrw_ret
    shl rdx, NODE_SHIFT; add rdx, r9
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_CALL; jne .Lmrw_ret
    cmp dword ptr [rdx + NODE_OFF_SYM], BUILTIN_PANIC; jne .Lmrw_ret
    mov r10, qword ptr [rdx + NODE_OFF_A]
    cmp r10, -1; je .Lmrw_ret
    mov rdx, r10; shl rdx, NODE_SHIFT; add rdx, r9
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1; jne .Lmrw_ret
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_STR; jne .Lmrw_ret
    mov rax, r10
.Lmrw_ret:
    ret

# .Lmvr_add_w(eax=var_id, r13d=weight): saturating add weight to cg_var_weight[var_id]
.Lmvr_add_w:
    cmp eax, CG_MAX_VARS; jae 9f
    mov r8, qword ptr [rip + cg_var_weight]
    mov edx, dword ptr [r8 + rax * 4]
    add edx, r13d
    cmp edx, 0x70000000; jbe 8f
    mov edx, 0x70000000
8:  mov dword ptr [r8 + rax * 4], edx
9:  ret

# Check a direct helper's entire body. The first parameter (esi) can
# occur only as the implicit base of LEN or INDEX, never as a value.
# No calls (including recursion, addrOf and FFI) except one-arg assert.
# The callee's string index cache is cleared in .Lcf_params on every call.
cg_read_scalar_body:
    cmp rdi, -1; je .Lrs_no
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_INT; je .Lrs_yes
    cmp eax, NODE_LEN; je .Lrs_read
    cmp eax, NODE_INDEX; je .Lrs_read
    cmp eax, NODE_CAST; je .Lrs_a
    cmp eax, NODE_UNARY; je .Lrs_a
    cmp eax, NODE_RETURN; je .Lrs_a
    cmp eax, NODE_EXPR_STMT; je .Lrs_a
    cmp eax, NODE_BINARY; je .Lrs_binary
    cmp eax, NODE_BLOCK; je .Lrs_block
    cmp eax, NODE_LET; je .Lrs_let
    cmp eax, NODE_IDENT; je .Lrs_ident
    cmp eax, NODE_CALL; jne .Lrs_no
    cmp dword ptr [rdi + NODE_OFF_SYM], BUILTIN_ASSERT; jne .Lrs_no
    cmp dword ptr [rdi + NODE_OFF_EXTRA], 1; jne .Lrs_no
    jmp .Lrs_a
.Lrs_ident:
    cmp dword ptr [rdi + NODE_OFF_SYM], esi; je .Lrs_no
    cmp dword ptr [rdi + NODE_OFF_TYPE], TY_I64; je .Lrs_yes
.Lrs_no:
    xor eax, eax
    ret
.Lrs_read:
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_STR; jne .Lrs_no
    cmp dword ptr [rdi + NODE_OFF_SYM], esi; jne .Lrs_no
    cmp eax, NODE_LEN; je .Lrs_yes
    jmp .Lrs_a                              # an index can itself contain calls
.Lrs_let:
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_MUT; jnz .Lrs_no
.Lrs_a:
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    jmp cg_read_scalar_body
.Lrs_binary:
    push qword ptr [rdi + NODE_OFF_B]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call cg_read_scalar_body
    pop rdi
    test eax, eax; jnz cg_read_scalar_body
    ret
.Lrs_block:
    mov rdi, qword ptr [rdi + NODE_OFF_A]
1:  cmp rdi, -1; je .Lrs_yes
    push rdi
    call cg_read_scalar_body
    pop rdi
    test eax, eax; jz .Lrs_no
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rdi + NODE_OFF_NEXT]
    jmp 1b
.Lrs_yes:
    mov eax, 1
    ret

# cg_mark_var_reads(rdi=node_idx, esi=weight) - marks cg_var_read[v]=1 and accumulates loop-depth weight
cg_mark_var_reads:
    push rbx
    push r12
    push r13
    push r14
    cmp rdi, -1; je .Lmvr_ret
    mov r13d, esi                           # current loop-depth weight
    mov r14d, esi
    shl r14d, 3
    cmp r14d, 0x04000000; jbe 1f
    mov r14d, 0x04000000
1:  mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_IDENT;        je .Lmvr_sym
    cmp eax, NODE_OPT_UNWRAP;   je .Lmvr_sym
    cmp eax, NODE_CAP_LOAD;     je .Lmvr_sym
    cmp eax, NODE_LEN;          je .Lmvr_sym2
    cmp eax, NODE_INDEX;        je .Lmvr_idx
    cmp eax, NODE_INDEX_ASSIGN; je .Lmvr_idxa
    cmp eax, NODE_FOR_RANGE;    je .Lmvr_fr
    cmp eax, NODE_FOR_EACH;     je .Lmvr_fe
    cmp eax, NODE_WHILE;        je .Lmvr_while
    cmp eax, NODE_FOR;          je .Lmvr_for
    cmp eax, NODE_BLOCK;        je .Lmvr_list
    cmp eax, NODE_ARRAY_LIT;    je .Lmvr_list
    cmp eax, NODE_STRUCT_LIT;   je .Lmvr_list
    cmp eax, NODE_CALL;         je .Lmvr_call
    cmp eax, NODE_ENUM_VAL;     je .Lmvr_list
    cmp eax, NODE_SWITCH;       je .Lmvr_switch
    cmp eax, NODE_MATCH;        je .Lmvr_switch
    cmp eax, NODE_CASE;         je .Lmvr_case
    cmp eax, NODE_LET;          je .Lmvr_write
    cmp eax, NODE_ASSIGN;       je .Lmvr_write
    cmp eax, NODE_RETURN;       je .Lmvr_a
    cmp eax, NODE_EXPR_STMT;    je .Lmvr_a
    cmp eax, NODE_UNARY;        je .Lmvr_a
    cmp eax, NODE_CAST;         je .Lmvr_a
    cmp eax, NODE_FIELD;        je .Lmvr_a
    cmp eax, NODE_FIELD_INIT;   je .Lmvr_a
    cmp eax, NODE_OPT_WRAP;     je .Lmvr_a
    cmp eax, NODE_RES_OK;       je .Lmvr_a
    cmp eax, NODE_RES_ERR;      je .Lmvr_a
    cmp eax, NODE_TRY_OP;       je .Lmvr_a
    cmp eax, NODE_AWAIT;        je .Lmvr_await
    cmp eax, NODE_BINARY;       je .Lmvr_binary
    cmp eax, NODE_FIELD_ASSIGN; je .Lmvr_ab
    cmp eax, NODE_TRY;          je .Lmvr_ab
    cmp eax, NODE_COALESCE;     je .Lmvr_coalesce
    cmp eax, NODE_METHOD;       je .Lmvr_method
    cmp eax, NODE_CALL_IND;     je .Lmvr_method
    cmp eax, NODE_CLOSURE;      je .Lmvr_closure
    cmp eax, NODE_IF;           je .Lmvr_abc
    cmp eax, NODE_SLICE_EXPR;   je .Lmvr_abc
    cmp eax, NODE_INT;          je .Lmvr_ret
    cmp eax, NODE_STR;          je .Lmvr_ret
    cmp eax, NODE_BOOL;         je .Lmvr_ret
    cmp eax, NODE_FLOAT;        je .Lmvr_ret
    cmp eax, NODE_NULL;         je .Lmvr_ret
    cmp eax, NODE_BREAK;        je .Lmvr_ret
    cmp eax, NODE_CONTINUE;     je .Lmvr_ret
    mov edi, eax
    call cg_ice_unknown_node
.Lmvr_binary:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; jne .Lmvr_ab
    inc qword ptr [rip + cg_body_calls]     # string comparison/concatenation helper
    jmp .Lmvr_ab
.Lmvr_closure:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    test eax, eax
    jz .Lmvr_ret
    inc qword ptr [rip + cg_body_calls]     # HELPER_STR_ALLOC call
    dec eax
    imul rbx, rax, CAP_ENTRY_SIZE
    lea rcx, [rip + g_captures]
    add rbx, rcx
    xor r12d, r12d
1:  cmp r12d, dword ptr [rbx + 0]
    jae .Lmvr_ret
    mov eax, dword ptr [rbx + 16 + r12 * 4]
    cmp eax, CG_MAX_VARS; jae 2f
    mov rcx, qword ptr [rip + cg_read_buf]; mov dword ptr [rcx + rax * 4], 0
    mov rcx, qword ptr [rip + cg_wrap_buf]; mov dword ptr [rcx + rax * 4], 0
    mov rcx, qword ptr [rip + cg_case_buf]; mov dword ptr [rcx + rax * 4], 0
    mov rcx, qword ptr [rip + cg_var_read]; mov byte ptr [rcx + rax], 1
    call .Lmvr_add_w
2:  inc r12d
    jmp 1b
.Lmvr_sym:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lmvr_ret
    # NODE_LEN and NODE_INDEX consume bytes locally. Any use of the string
    # value itself (copy, argument, return, capture) rules out reuse.
    mov rcx, qword ptr [rip + cg_read_buf]
    mov dword ptr [rcx + rax * 4], 0
    mov rcx, qword ptr [rip + cg_wrap_buf]
    mov dword ptr [rcx + rax * 4], 0
    mov rcx, qword ptr [rip + cg_case_buf]
    mov dword ptr [rcx + rax * 4], 0
    mov rcx, qword ptr [rip + cg_var_read]; mov byte ptr [rcx + rax], 1
    call .Lmvr_add_w
    mov rdx, qword ptr [rip + cg_cur_vmeta]
    movzx edx, byte ptr [rdx + rax * 4]
    cmp edx, TY_SLICE_BASE; jb .Lmvr_ret
    cmp edx, TY_ARRAY_BASE; jae .Lmvr_ret
    inc eax
    cmp eax, CG_MAX_VARS; jae .Lmvr_ret
    mov rcx, qword ptr [rip + cg_var_read]; mov byte ptr [rcx + rax], 1
    call .Lmvr_add_w
    jmp .Lmvr_ret
.Lmvr_sym2:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov rcx, qword ptr [rip + cg_var_read]
    cmp eax, CG_MAX_VARS; jae .Lmvr_ret
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_SLICE_BASE; jb .Lmvr_ret
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_ARRAY_BASE; jae .Lmvr_ret
    inc eax; cmp eax, CG_MAX_VARS; jae .Lmvr_ret
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    jmp .Lmvr_ret
.Lmvr_idx:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov rcx, qword ptr [rip + cg_var_read]
    cmp eax, CG_MAX_VARS; jae .Lmvr_a
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    # Repeated reads of a local const can share the writeFile cache.
    # The allocation pass filters address-taken variables after the walk.
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; jne 1f
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_INDEX; jne .Lmvr_a
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lmvr_a
    cmp r13d, 1; jbe .Lmvr_a
    cmp qword ptr [rip + cg_str_may_change], 0; jne .Lmvr_a
    mov rcx, qword ptr [rip + cg_var_init]
    cmp qword ptr [rcx + rax * 8], 0; je .Lmvr_a
    mov rcx, qword ptr [rip + cg_local_len]
    mov dword ptr [rcx + rax * 4], 1
    jmp .Lmvr_a
1:
    # Only a slice has a second variable for the length.
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_SLICE_BASE; jb .Lmvr_a
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_ARRAY_BASE; jae .Lmvr_a
    inc eax; cmp eax, CG_MAX_VARS; jae .Lmvr_a
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    jmp .Lmvr_a
.Lmvr_idxa:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov rcx, qword ptr [rip + cg_var_read]
    cmp eax, CG_MAX_VARS; jae .Lmvr_ab
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_SLICE_BASE; jb .Lmvr_ab
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_ARRAY_BASE; jae .Lmvr_ab
    inc eax; cmp eax, CG_MAX_VARS; jae .Lmvr_ab
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    jmp .Lmvr_ab
.Lmvr_write:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lmvr_a
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET
    jne .Lmvr_weight
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT
    jnz .Lmvr_weight
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    cmp rcx, -1; je .Lmvr_weight
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rip + cg_var_init]
    mov qword ptr [rdx + rax * 8], rcx
    # Non-escaping `const s = fs.readFile(path)?` or thin readFile-wrapper can own scratch.
    # Variable IDs are unique and the declaration precedes all its uses.
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_TRY_OP; jne .Lmvr_chk_rwrap
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne .Lmvr_weight
    cmp dword ptr [rcx + NODE_OFF_SYM], BUILTIN_FS_READ_FILE; jne .Lmvr_weight
    mov ecx, dword ptr [rcx + NODE_OFF_D]   # hidden Result slot
    cmp ecx, CG_MAX_VARS; jae .Lmvr_weight
    inc ecx
    mov rdx, qword ptr [rip + cg_read_buf]
    mov dword ptr [rdx + rax * 4], ecx
    jmp .Lmvr_weight
.Lmvr_chk_rwrap:
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_METHOD; je .Lmvr_chk_case
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne .Lmvr_weight
    push rax
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    call cg_match_read_wrapper
    mov rcx, rax
    pop rax
    cmp rcx, -1; je .Lmvr_weight
    mov rdx, qword ptr [rip + cg_wrap_buf]
    mov dword ptr [rdx + rax * 4], 1
    jmp .Lmvr_weight
.Lmvr_chk_case:
    mov edx, dword ptr [rcx + NODE_OFF_SYM]
    cmp edx, BUILTIN_STR_LOWER; je 1f
    cmp edx, BUILTIN_STR_UPPER; jne .Lmvr_weight
1:  mov rdx, qword ptr [rip + cg_case_buf]
    mov dword ptr [rdx + rax * 4], 1
.Lmvr_weight:
    mov rdx, qword ptr [rip + cg_cur_vmeta]
    test dword ptr [rdx + rax * 4], VMETA_BYREF
    jz 1f
    # Assignment through an aggregate parameter can call free and clone
    # even in a function with no owned locals or explicit calls.
    inc qword ptr [rip + cg_body_calls]
    mov rcx, qword ptr [rip + cg_var_read]
    mov byte ptr [rcx + rax], 1
1:  call .Lmvr_add_w                        # weight only; dead 0-read non-byref vars stay cg_var_read=0
    jmp .Lmvr_a
.Lmvr_await:
    inc qword ptr [rip + cg_body_calls]
    jmp .Lmvr_a
.Lmvr_call:
    inc qword ptr [rip + cg_body_calls]
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + g_fn_count]; jae .Lmvr_builtin
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    cmp rbx, -1; je .Lmvr_ret
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IDENT; jne .Lmvr_list
    mov ecx, dword ptr [rbx + NODE_OFF_SYM]
    cmp ecx, CG_MAX_VARS; jae .Lmvr_list
    mov rdx, qword ptr [rip + cg_read_buf]
    cmp dword ptr [rdx + rcx * 4], 0; jg .Lmvr_call_rb
    mov rdx, qword ptr [rip + cg_wrap_buf]
    cmp dword ptr [rdx + rcx * 4], 0; jle .Lmvr_list
.Lmvr_call_rb:
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    # Only direct scalar readers: str followed by zero or more i64s.
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE | FLAG_EXPORT_C
    jnz .Lmvr_list
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_I64; jne .Lmvr_list
    mov edx, dword ptr [rax + FN_OFF_NPARAMS]
    test edx, edx; jz .Lmvr_list
    cmp edx, dword ptr [r12 + NODE_OFF_EXTRA]; jne .Lmvr_list
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [rax + NODE_OFF_A]
    cmp rsi, -1; je .Lmvr_list
    shl rsi, NODE_SHIFT; add rsi, qword ptr [rip + g_nodes]
    cmp dword ptr [rsi + NODE_OFF_TYPE], TY_STR; jne .Lmvr_list
    movsxd rdx, dword ptr [rsi + NODE_OFF_NEXT]
1:  cmp rdx, -1; je 2f
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_TYPE], TY_I64; jne .Lmvr_list
    movsxd rdx, dword ptr [rdx + NODE_OFF_NEXT]
    jmp 1b
2:  mov esi, dword ptr [rsi + NODE_OFF_SYM]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_read_scalar_body
    test eax, eax; jz .Lmvr_list
    # Keep the ordinary argument walk for all remaining arguments.
    mov eax, dword ptr [rbx + NODE_OFF_SYM]
    mov rcx, qword ptr [rip + cg_var_read]
    mov byte ptr [rcx + rax], 1
    call .Lmvr_add_w
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp .Lmvr_list_next
.Lmvr_builtin:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FS_WRITE_FILE
    je .Lmvr_write_file
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ADDR_OF
    jne .Lmvr_list
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lmvr_list
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX
    jne 1f
    mov eax, dword ptr [rax + NODE_OFF_SYM]  # addrOf(s[i]) exposes the buffer
    cmp eax, CG_MAX_VARS; jae .Lmvr_list
    mov rcx, qword ptr [rip + cg_read_buf]
    mov dword ptr [rcx + rax * 4], 0
    mov rcx, qword ptr [rip + cg_wrap_buf]
    mov dword ptr [rcx + rax * 4], 0
    mov rcx, qword ptr [rip + cg_case_buf]
    mov dword ptr [rcx + rax * 4], 0
    jmp .Lmvr_list
1:
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lmvr_list
    mov eax, dword ptr [rax + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lmvr_list
    mov qword ptr [rip + cg_has_addr], 1
    mov rcx, qword ptr [rip + cg_var_addr]
    mov byte ptr [rcx + rax], 1
    mov rcx, qword ptr [rip + cg_var_read]
    mov byte ptr [rcx + rax], 1
    jmp .Lmvr_list
.Lmvr_write_file:
    # The synchronous writer never retains a direct string argument. Other
    # expressions still undergo the normal walk, including any nested calls.
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    mov rdi, rbx; mov esi, r13d; call cg_mark_var_reads
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    mov rcx, rdi; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne 1f
    mov eax, dword ptr [rcx + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lmvr_ret
    mov rcx, qword ptr [rip + cg_var_read]
    mov byte ptr [rcx + rax], 1
    call .Lmvr_add_w
    cmp r13d, 1; jbe .Lmvr_ret
    cmp qword ptr [rip + cg_str_may_change], 0; jne .Lmvr_ret
    mov rcx, qword ptr [rip + cg_var_init]
    mov rcx, qword ptr [rcx + rax * 8]
    test rcx, rcx; jz .Lmvr_ret
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_STR; je .Lmvr_ret
    mov rcx, qword ptr [rip + cg_local_len]
    mov dword ptr [rcx + rax * 4], 1
    jmp .Lmvr_ret
1:  mov esi, r13d; call cg_mark_var_reads
    jmp .Lmvr_ret
.Lmvr_switch:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 1f
    mov rcx, qword ptr [rip + cg_var_read]; mov byte ptr [rcx + rax], 1
    call .Lmvr_add_w
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_mark_var_reads
    mov rbx, qword ptr [r12 + NODE_OFF_B]
2:  cmp rbx, -1; je 3f
    mov rdi, rbx; mov esi, r13d; call cg_mark_var_reads
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 2b
3:  mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_mark_var_reads
    jmp .Lmvr_ret
.Lmvr_case:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_mark_var_reads
    jmp .Lmvr_ret
.Lmvr_coalesce:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lmvr_ab
    mov rcx, qword ptr [rip + cg_var_read]; mov byte ptr [rcx + rax], 1
    call .Lmvr_add_w
    jmp .Lmvr_ab
.Lmvr_method:
    inc qword ptr [rip + cg_body_calls]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_mark_var_reads
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Lmvr_ret
    mov rdi, rbx; mov esi, r13d; call cg_mark_var_reads
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lmvr_fr:
    # Fast `rep stos` zero-fill loop needs neither `i` nor `end_var` registers
    mov rdi, r12
    call cg_fr_is_zero_fill
    test eax, eax; jz .Lmvr_fr_norm
    mov eax, dword ptr [rdx + NODE_OFF_SYM]
    movzx esi, byte ptr [rdx + NODE_OFF_AUX]
    mov rcx, qword ptr [rip + cg_var_read]
    cmp eax, CG_MAX_VARS; jae 10f
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    cmp esi, TY_SLICE_BASE; jb 10f
    cmp esi, TY_ARRAY_BASE; jae 10f
    inc eax; cmp eax, CG_MAX_VARS; jae 10f
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
10: mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_mark_var_reads
    jmp .Lmvr_ret
.Lmvr_fr_norm:
    inc qword ptr [rip + cg_range_depth]
    push r13
    mov r13d, r14d                          # loop vars get inner-loop weight
    mov rcx, qword ptr [rip + cg_var_read]
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 1f
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    call .Lmvr_add_w                        # back-edge compare and increment
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP
    jnz 1f
    # Only share registers at depths representable in cg_range_level.
    mov rdx, qword ptr [rip + cg_range_depth]
    cmp rdx, 256; jae 1f
    mov rcx, qword ptr [rip + cg_range_level]
    mov byte ptr [rcx + rax], dl
1:  mov rdi, r12; call cg_fr_const_end
    test eax, eax; jnz 2f                   # const imm32 bound needs no end_var register
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    cmp eax, CG_MAX_VARS; jae 2f
    mov rcx, qword ptr [rip + cg_var_read]; mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
2:  test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jz 21f
    inc qword ptr [rip + cg_body_calls]
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, CG_MAX_VARS; jae 21f
    mov rcx, qword ptr [rip + cg_var_read]; mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
21: pop r13
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_mark_var_reads
    push qword ptr [rip + cg_body_calls]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r14d; call cg_mark_var_reads
    pop rcx
    dec qword ptr [rip + cg_range_depth]
    # In `for (const i of k..s.len())`, the loop test proves s[i] safe
    # for k >= 0 if neither binding nor the backing bytes can change.
    # An unsafe call, even through an alias, could shorten the string.
    cmp rcx, qword ptr [rip + cg_body_calls]; jne .Lmvr_ret
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lmvr_ret
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lmvr_ret
    xor r8d, r8d
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LEN; je .Lmvr_fr_len
    # Accept s.len()/w directly or through an immutable i64. A saved
    # count may predate a write to the string through an unsafe alias.
    cmp qword ptr [rip + cg_prog_has_unsafe], 0; jne .Lmvr_ret
    cmp qword ptr [rip + cg_prog_is_mt], 0; jne .Lmvr_ret
    mov rcx, qword ptr [rip + cg_cur_fn_node]
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_UNSAFE; jnz .Lmvr_ret
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lmvr_fr_div
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_I64; jne .Lmvr_ret
    mov eax, dword ptr [rax + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lmvr_ret
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rax], 0; jne .Lmvr_ret
    mov rcx, qword ptr [rip + cg_var_init]
    mov rax, qword ptr [rcx + rax * 8]
    test rax, rax; jz .Lmvr_ret
.Lmvr_fr_div:
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lmvr_ret
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_SLASH; jne .Lmvr_ret
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lmvr_ret
    mov rcx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lmvr_ret
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lmvr_ret
    mov r8, qword ptr [rcx + NODE_OFF_A]
    test r8, r8; jle .Lmvr_ret
    cmp r8, 0x7FFFFFFF; ja .Lmvr_ret
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LEN; jne .Lmvr_ret
.Lmvr_fr_len:
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Lmvr_ret
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Lmvr_ret
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lmvr_ret
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lmvr_ret
    cmp qword ptr [rax + NODE_OFF_A], 0; jl .Lmvr_ret
    mov rcx, qword ptr [rip + cg_var_is_param]
    cmp byte ptr [rcx + rdx], 0; jne 3f
    mov rcx, qword ptr [rip + cg_var_init]
    cmp qword ptr [rcx + rdx * 8], 0; je .Lmvr_ret
3:  mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lmvr_ret
    mov rcx, qword ptr [rip + cg_str_stride]
    mov dword ptr [rcx + rax * 4], r8d
    mov rcx, qword ptr [rip + cg_str_range]
    inc edx
    mov dword ptr [rcx + rax * 4], edx
    # The counter and hidden end are private to this range. The length
    # helpers preserve the entire register pool. Exclude implicit drops.
    cmp qword ptr [rip + cg_cur_fn_has_drop], 0; jne .Lmvr_ret
    mov rdx, qword ptr [r12 + NODE_OFF_D]
    shr rdx, 32
    cmp edx, CG_MAX_VARS; jae .Lmvr_ret
    mov rcx, qword ptr [rip + cg_var_call_live]
    mov byte ptr [rcx + rax], 2
    mov byte ptr [rcx + rdx], 2
    jmp .Lmvr_ret
.Lmvr_fe:
    push r13
    mov r13d, r14d
    mov rcx, qword ptr [rip + cg_var_read]
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 3f
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
3:  mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    cmp eax, CG_MAX_VARS; jae 4f
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
4:  pop r13
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r14d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r14d; call cg_mark_var_reads
    jmp .Lmvr_ret
.Lmvr_while:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r14d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call cg_mark_var_reads
    jmp .Lmvr_ret
.Lmvr_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r14d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov esi, r14d; call cg_mark_var_reads
    jmp .Lmvr_ret
.Lmvr_list:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lmvr_list_next:
5:  cmp rbx, -1; je .Lmvr_ret
    mov rdi, rbx; mov esi, r13d; call cg_mark_var_reads
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 5b
.Lmvr_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_mark_var_reads; jmp .Lmvr_ret
.Lmvr_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_mark_var_reads; jmp .Lmvr_ret
.Lmvr_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_mark_var_reads
.Lmvr_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_try_emit_void_sw(rdi=FnSym ptr): emit a 6-byte zero-push early return before prologue
# when first stmt is `if (paramA <cmp> paramB) { return; }` (mode 1), OR when the entire void
# body is a single wrapping `if (paramA <cmp> paramB) { stmts... }` with no else (mode 2).
cg_try_emit_void_sw:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    cmp dword ptr [r12 + FN_OFF_RET_TYPE], TY_VOID
    jne .Lvsw_ret
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15, rax                            # NODE_FN ptr
    mov rax, qword ptr [r15 + NODE_OFF_B]   # body block
    cmp rax, -1; je .Lvsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]   # first stmt
    cmp rax, -1; je .Lvsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IF
    jne .Lvsw_ret
    cmp qword ptr [rax + NODE_OFF_C], -1
    jne .Lvsw_ret
    mov rcx, qword ptr [rax + NODE_OFF_B]
    cmp rcx, -1; je .Lvsw_ret
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1; je .Lvsw_ret
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    # Mode 1: then-block is single void `return;`
    mov r10d, 1
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_RETURN
    jne .Lvsw_try_wrap
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1
    jne .Lvsw_try_wrap
    cmp qword ptr [rcx + NODE_OFF_A], -1
    je .Lvsw_chk_cond
.Lvsw_try_wrap:
    # Mode 2: single wrapping `if (paramA <cmp> paramB) { stmts... }` (entire function body)
    cmp dword ptr [rax + NODE_OFF_NEXT], -1
    jne .Lvsw_ret
    mov r10d, 2
.Lvsw_chk_cond:
    # Check condition: signed i64 binary cmp between two param idents
    mov r13, qword ptr [rax + NODE_OFF_A]
    cmp r13, -1; je .Lvsw_ret
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY
    jne .Lvsw_ret
    cmp dword ptr [r13 + NODE_OFF_AUX], TY_I64
    jne .Lvsw_ret
    mov ebx, dword ptr [r13 + NODE_OFF_EXTRA]
    cmp ebx, TOK_EQ; jb .Lvsw_ret
    cmp ebx, TOK_GE; ja .Lvsw_ret
    # In mode 2, early-return op is the logical inverse of the wrapping `if` condition
    cmp r10d, 2; jne .Lvsw_op_ok
    cmp ebx, TOK_EQ;  jne 1f; mov ebx, TOK_NEQ; jmp .Lvsw_op_ok
1:  cmp ebx, TOK_NEQ; jne 2f; mov ebx, TOK_EQ;  jmp .Lvsw_op_ok
2:  cmp ebx, TOK_LT;  jne 3f; mov ebx, TOK_GE;  jmp .Lvsw_op_ok
3:  cmp ebx, TOK_LE;  jne 4f; mov ebx, TOK_GT;  jmp .Lvsw_op_ok
4:  cmp ebx, TOK_GT;  jne 5f; mov ebx, TOK_LE;  jmp .Lvsw_op_ok
5:  mov ebx, TOK_LT
.Lvsw_op_ok:
    mov rcx, qword ptr [r13 + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne .Lvsw_ret
    mov r14d, dword ptr [rcx + NODE_OFF_SYM] # symA
    mov rcx, qword ptr [r13 + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne .Lvsw_ret
    mov r13d, dword ptr [rcx + NODE_OFF_SYM] # symB
    # Map symA and symB to incoming ABI reg indices (0..5)
    mov rax, qword ptr [r15 + NODE_OFF_A]   # param list
    xor ecx, ecx                            # abi_idx
    mov r8d, -1                             # abiA
    mov r9d, -1                             # abiB
.Lvsw_pl:
    cmp rax, -1; je .Lvsw_pd
    cmp ecx, 6; jae .Lvsw_pd
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp edx, r14d; jne 1f; mov r8d, ecx
1:  cmp edx, r13d; jne 2f; mov r9d, ecx
2:  inc ecx
    movzx edx, byte ptr [rax + NODE_OFF_TYPE]
    cmp edx, TY_SLICE_BASE; jb 3f
    cmp edx, TY_ARRAY_BASE; jae 3f
    inc ecx
3:  movsxd rax, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lvsw_pl
.Lvsw_pd:
    cmp r8d, 0; jl .Lvsw_ret
    cmp r9d, 0; jl .Lvsw_ret
    # Emit: cmp abiA, abiB (opcode 0x39: cmp r/m64(abiA), r64(abiB))
    push r10
    lea rcx, [rip + .Labi_hi]
    movzx eax, byte ptr [rcx + r9]
    shl eax, 2
    movzx edx, byte ptr [rcx + r8]
    or eax, edx
    or eax, 0x48
    push r8
    push r9
    mov edi, eax; call emit_u8
    mov edi, 0x39; call emit_u8
    pop r9
    pop r8
    lea rcx, [rip + .Labi_r3]
    movzx eax, byte ptr [rcx + r9]
    shl eax, 3
    movzx edx, byte ptr [rcx + r8]
    or eax, edx
    or eax, 0xC0
    mov edi, eax; call emit_u8
    # Emit inverted short jcc +1 (skip 1-byte ret)
    cmp ebx, TOK_EQ;  je 11f
    cmp ebx, TOK_NEQ; je 12f
    cmp ebx, TOK_LT;  je 13f
    cmp ebx, TOK_LE;  je 14f
    cmp ebx, TOK_GT;  je 15f
    mov edi, 0x7C; jmp 16f                  # >= -> jl
11: mov edi, 0x75; jmp 16f                  # == -> jne
12: mov edi, 0x74; jmp 16f                  # != -> je
13: mov edi, 0x7D; jmp 16f                  # <  -> jge
14: mov edi, 0x7F; jmp 16f                  # <= -> jg
15: mov edi, 0x7E                           # >  -> jle
16: call emit_u8
    mov edi, 0xC301; call emit_u16  # ret
    pop r10
    mov qword ptr [rip + cg_void_sw_done], r10
    mov qword ptr [rip + cg_void_sw_op], rbx
    mov qword ptr [rip + cg_void_sw_a], r14
    mov qword ptr [rip + cg_void_sw_b], r13
.Lvsw_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_collect_void_tail_stmts(rdi=block_or_if_node_idx): appends every void tail self-call
# NODE_EXPR_STMT to cg_tail_void_set (descends through trailing blocks and if/else/else-if, #622).
cg_collect_void_tail_stmts:
    cmp rdi, -1; je .Lcvts_ret
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_IF; je .Lcvts_if
    cmp ecx, NODE_BLOCK; jne .Lcvts_ret
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jnz .Lcvts_ret
    mov rdi, qword ptr [rax + NODE_OFF_A]   # first stmt
    cmp rdi, -1; je .Lcvts_ret
1:  mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rax + NODE_OFF_NEXT]
    cmp rcx, -1; je 2f
    mov rdi, rcx
    jmp 1b
2:  mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_EXPR_STMT; je 3f
    cmp ecx, NODE_BLOCK; je cg_collect_void_tail_stmts
    cmp ecx, NODE_IF; jne .Lcvts_ret
.Lcvts_if:
    push rbx
    mov rbx, rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call cg_collect_void_tail_stmts
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call cg_collect_void_tail_stmts
    pop rbx
    ret
3:  mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, -1; je .Lcvts_ret
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne .Lcvts_ret
    mov ecx, dword ptr [rcx + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + cg_cur_fn_idx]; jne .Lcvts_ret
    mov rcx, qword ptr [rip + cg_tail_void_cnt]
    cmp rcx, 32; jae .Lcvts_ret
    lea rdx, [rip + cg_tail_void_set]
    mov dword ptr [rdx + rcx * 4], edi
    inc rcx
    mov qword ptr [rip + cg_tail_void_cnt], rcx
.Lcvts_ret:
    ret

# cg_find_void_tail_stmt(rdi=FnSym ptr) -> rax (first void tail self-call stmt_idx, or -1)
# Collects all trailing void self-calls across if/else/else-if branches (#562, #622).
cg_find_void_tail_stmt:
    mov qword ptr [rip + cg_tail_void_cnt], 0
    mov rax, -1
    cmp dword ptr [rdi + FN_OFF_RET_TYPE], TY_VOID
    jne 9f
    mov ecx, dword ptr [rdi + FN_OFF_NODE]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rcx + NODE_OFF_B]   # body block
    call cg_collect_void_tail_stmts
    mov rax, -1
    cmp qword ptr [rip + cg_tail_void_cnt], 0
    je 9f
    mov eax, dword ptr [rip + cg_tail_void_set]
9:  ret

# #205: cg_tre2_same_sign(rdi=FnSym ptr) -> eax (1 if additive TRE is guaranteed same-sign, else 0)
# Checks that all base returns are provably >= 0 (or guarded param <= 1) and all additive TRE lhs
# operands are provably >= 0 (non-neg int, self call, or param guarded by `if (p <= C / p < C)` with C >= 0).
cg_tre2_same_sign:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_B]   # body block idx
    cmp r13, -1; je .Ltss_no
    # Collect bitmask r14d of params (0..3) proven >= 0 after top-level early-return guards
    xor r14d, r14d
    mov r15, qword ptr [rip + cg_cur_fn_idx]
    mov rcx, r13; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rcx + NODE_OFF_A]
.Ltss_top:
    cmp rbx, -1; je .Ltss_ok
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_KIND]
    cmp edx, NODE_RETURN; je .Ltss_chk_ret
    cmp edx, NODE_IF; jne .Ltss_no
    # Verify all returns in then/else branches of this if
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_B]
    mov esi, r14d
    mov rdx, r15
    call cg_tre2_chk_block
    pop rax
    test eax, eax; jz .Ltss_no
    mov rdi, qword ptr [rax + NODE_OFF_C]
    cmp rdi, -1; je 1f
    push rax
    mov esi, r14d
    mov rdx, r15
    call cg_tre2_chk_block
    pop rax
    test eax, eax; jz .Ltss_no
    jmp .Ltss_next
1:  # If `if (p <= C || p < C) { return ...; }` (no else, ends in return), mark p >= 0!
    mov r8, qword ptr [rax + NODE_OFF_B]
    cmp r8, -1; je .Ltss_next
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]
    cmp r8, -1; je .Ltss_next
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_RETURN; jne .Ltss_next
    mov r9, qword ptr [rax + NODE_OFF_A]
    cmp r9, -1; je .Ltss_next
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Ltss_next
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov r11, qword ptr [r9 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Ltss_next
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Ltss_next
    mov ecx, dword ptr [r10 + NODE_OFF_SYM]
    cmp ecx, 4; jae .Ltss_next
    mov edx, dword ptr [r9 + NODE_OFF_EXTRA]
    cmp edx, TOK_LE; jne 2f
    cmp qword ptr [r11 + NODE_OFF_A], -1; jl .Ltss_next # p <= -1 -> after if p >= 0; p <= 0 -> p >= 1
    bts r14d, ecx
    jmp .Ltss_next
2:  cmp edx, TOK_LT; jne .Ltss_next
    cmp qword ptr [r11 + NODE_OFF_A], 0; jl .Ltss_next  # p < 0 -> after if p >= 0; p < 1 -> p >= 1
    bts r14d, ecx
    jmp .Ltss_next
.Ltss_chk_ret:
    push rax
    mov rdi, rax
    mov esi, r14d
    mov rdx, r15
    call cg_tre2_chk_ret
    pop rax
    test eax, eax; jz .Ltss_no
.Ltss_next:
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Ltss_top
.Ltss_ok:
    mov eax, 1
    pop r15; pop r14; pop r13; pop r12; pop rbx; leave; ret
.Ltss_no:
    xor eax, eax
    pop r15; pop r14; pop r13; pop r12; pop rbx; leave; ret

# Helper: cg_tre2_chk_block(rdi=block_idx, esi=nonneg_mask, rdx=self_fn_idx) -> eax
cg_tre2_chk_block:
    push rbx; push r12; push r13; push r14
    mov r12d, esi; mov r13, rdx
    mov rbx, rdi
    cmp rbx, -1; je 8f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_BLOCK; jne 2f
    mov rbx, qword ptr [rbx + NODE_OFF_A]
1:  cmp rbx, -1; je 8f
    mov r14, rbx; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_KIND]
    cmp eax, NODE_RETURN; jne 3f
    mov rdi, r14; mov esi, r12d; mov rdx, r13; call cg_tre2_chk_ret
    test eax, eax; jz 9f
    jmp 4f
3:  cmp eax, NODE_IF; jne 9f
    mov rdi, qword ptr [r14 + NODE_OFF_B]; mov esi, r12d; mov rdx, r13; call cg_tre2_chk_block
    test eax, eax; jz 9f
    mov rdi, qword ptr [r14 + NODE_OFF_C]; cmp rdi, -1; je 4f
    mov esi, r12d; mov rdx, r13; call cg_tre2_chk_block
    test eax, eax; jz 9f
4:  movsxd rbx, dword ptr [r14 + NODE_OFF_NEXT]
    jmp 1b
2:  # Single statement (e.g. else-if)
    mov eax, dword ptr [rbx + NODE_OFF_KIND]
    cmp eax, NODE_IF; jne 9f
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov esi, r12d; mov rdx, r13; call cg_tre2_chk_block
    test eax, eax; jz 9f
    mov rdi, qword ptr [rbx + NODE_OFF_C]; cmp rdi, -1; je 8f
    mov esi, r12d; mov rdx, r13; call cg_tre2_chk_block
    test eax, eax; jz 9f
8:  mov eax, 1; pop r14; pop r13; pop r12; pop rbx; ret
9:  xor eax, eax; pop r14; pop r13; pop r12; pop rbx; ret

# Helper: cg_tre2_chk_ret(rdi=NODE_RETURN ptr, esi=nonneg_mask, rdx=self_fn_idx) -> eax
cg_tre2_chk_ret:
    mov r8, qword ptr [rdi + NODE_OFF_A]
    cmp r8, -1; je 9f
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_TRE_RET
    jz .Ltcr_base
    # Direct tail call `return self(...)` has no added lhs -> always safe
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_CALL; je 8f
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne 9f
    # Additive TRE: check lhs is provably >= 0
    mov r9, qword ptr [r8 + NODE_OFF_A]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r9 + NODE_OFF_KIND]
    cmp eax, NODE_INT; jne 1f
    cmp qword ptr [r9 + NODE_OFF_A], 0; jl 9f
    jmp 8f
1:  cmp eax, NODE_IDENT; jne 2f
    mov ecx, dword ptr [r9 + NODE_OFF_SYM]
    cmp ecx, 4; jae 9f
    bt esi, ecx; jc 8f
    jmp 9f
2:  cmp eax, NODE_CALL; jne 9f
    mov ecx, dword ptr [r9 + NODE_OFF_SYM]
    cmp rcx, rdx; je 8f                     # recursive call to self (inductively >= 0)
    jmp 9f
.Ltcr_base:
    # Base return: non-neg int OR param (e.g. `if (n <= 1) return n;` when called on non-neg or acc==0)
    mov eax, dword ptr [r8 + NODE_OFF_KIND]
    cmp eax, NODE_INT; jne 3f
    cmp qword ptr [r8 + NODE_OFF_A], 0; jl 9f
    jmp 8f
3:  cmp eax, NODE_IDENT; jne 9f
    mov ecx, dword ptr [r8 + NODE_OFF_SYM]
    cmp ecx, 4; jae 9f
8:  mov eax, 1; ret
9:  xor eax, eax; ret

# cg_emit_void_tail_call(rdi=NODE_CALL idx) -> eax (1 if emitted as tail jump, 0 to fall back)
cg_emit_void_tail_call:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 128                            # [rsp+0..47] param var_ids, [rsp+64..111] arg node idxs

    mov r12, rdi
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13, qword ptr [r12 + NODE_OFF_A]   # arg list head
    mov r14, qword ptr [rip + cg_cur_fn_node]
    mov r14, qword ptr [r14 + NODE_OFF_A]   # param list head
    xor ebx, ebx                            # changed_count

.Lvtc_scan:
    cmp r13, -1; je .Lvtc_scan_done
    cmp r14, -1; je .Lvtc_fail
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdx, r14; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdx + NODE_OFF_SYM] # param var_id
    # Skip unchanged parameter (arg is NODE_IDENT referencing same param var_id)
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 1f
    cmp dword ptr [rax + NODE_OFF_SYM], ecx
    je .Lvtc_next
1:  # Changed slice or aggregate parameter (struct/optional/Result/enum) -> fall back to normal call (issue #161)
    cmp ecx, CG_MAX_VARS; jae .Lvtc_fail
    mov r8, qword ptr [rip + cg_var_addr]
    cmp byte ptr [r8 + rcx], 0; jne .Lvtc_fail
    mov r8, qword ptr [rip + cg_local_len]
    cmp dword ptr [r8 + rcx * 4], 0; jne .Lvtc_fail
    movzx r8d, byte ptr [rdx + NODE_OFF_TYPE]
    cmp r8d, TY_SLICE_BASE
    jb 11f
    cmp r8d, TY_ARRAY_BASE
    jb .Lvtc_fail
11: push rax; push rdx; push rcx
    mov edi, dword ptr [rdx + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    pop rcx; pop rdx; pop rax
    jnz .Lvtc_fail
2:  cmp ebx, 6; jae .Lvtc_fail
    mov dword ptr [rsp + rbx * 4], ecx
    mov qword ptr [rsp + 64 + rbx * 8], r13
    inc ebx
.Lvtc_next:
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    movsxd r14, dword ptr [rdx + NODE_OFF_NEXT]
    jmp .Lvtc_scan

.Lvtc_scan_done:
    cmp r14, -1; jne .Lvtc_fail
.Lvtc_apply:
    test ebx, ebx
    jz .Lvtc_jmp
    cmp ebx, 1
    jne .Lvtc_multi
    # 1 changed scalar param (e.g. lo = j + 1): direct eval + store, zero push/pop!
    mov rdi, qword ptr [rsp + 64]
    call cg_emit_expr
    mov edi, dword ptr [rsp + 0]
    call cg_get_var_loc
    cmp eax, -0x1000000; je .Lvtc_jmp
    mov edi, dword ptr [rsp + 0]
    call cg_store_var_rax
    mov edi, dword ptr [rsp + 0]
    call cg_fact_kill
    jmp .Lvtc_jmp

.Lvtc_multi:
    xor r15d, r15d
.Lvtc_mpush:
    cmp r15d, ebx; jae .Lvtc_mpop
    mov rdi, qword ptr [rsp + 64 + r15 * 8]
    call cg_expr_push  # push rax
    inc r15d
    jmp .Lvtc_mpush
.Lvtc_mpop:
    dec ebx
    js .Lvtc_jmp
    mov edi, 0x58; call emit_u8             # pop rax
    mov edi, dword ptr [rsp + rbx * 4]
    call cg_get_var_loc
    cmp eax, -0x1000000; je .Lvtc_mpop
    mov edi, dword ptr [rsp + rbx * 4]
    call cg_store_var_rax
    mov edi, dword ptr [rsp + rbx * 4]
    call cg_fact_kill
    jmp .Lvtc_mpop

.Lvtc_jmp:
    mov qword ptr [rip + cg_rax_end], -1
    mov qword ptr [rip + cg_rax_copy_end], -1
    cmp qword ptr [rip + cg_void_sw_done], 0
    je .Lvtc_uncond
    # Loop-rotated tail recursion: check inverted early-return cond and jump past base-case test
    mov edi, dword ptr [rip + cg_void_sw_a]
    call cg_get_var_loc
    mov r12d, eax
    mov edi, dword ptr [rip + cg_void_sw_b]
    call cg_get_var_loc
    mov edi, r12d
    mov esi, eax
    call emit_cmp_rr
    mov rax, qword ptr [rip + cg_void_sw_op]
    mov edi, 0xC                            # TOK_GE -> jl
    cmp eax, TOK_GE;  je 1f
    mov edi, 0x5                            # TOK_EQ -> jne
    cmp eax, TOK_EQ;  je 1f
    mov edi, 0x4                            # TOK_NEQ -> je
    cmp eax, TOK_NEQ; je 1f
    mov edi, 0xD                            # TOK_LT -> jge
    cmp eax, TOK_LT;  je 1f
    mov edi, 0xF                            # TOK_LE -> jg
    cmp eax, TOK_LE;  je 1f
    mov edi, 0xE                            # TOK_GT -> jle
1:  mov rsi, qword ptr [rip + cg_fn_tre_top]
    call cg_emit_jcc_back
    mov eax, 1
    jmp .Lvtc_ret
.Lvtc_uncond:
    mov rdi, qword ptr [rip + cg_fn_tre_top]
    call cg_emit_jmp_back
    mov eax, 1
    jmp .Lvtc_ret
.Lvtc_fail:
    xor eax, eax
.Lvtc_ret:
    add rsp, 128
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

# Load a local vector directly into rsi (data) and rcx (length). Leave
# the generated index in rax intact. Return 0 for a borrowed vector.
cg_try_load_local_vec:
    push r13
    mov r13d, edi
    call cg_var_type
    test eax, VMETA_BYREF
    jnz 8f
    mov edi, r13d; call cg_get_var_loc
    test eax, eax
    jns 8f
    mov r13d, eax
    mov edi, 0x8B; mov esi, 1; lea edx, [r13 + 8]; call emit_frame_op
    mov edi, 0x8B; mov esi, 6; mov edx, r13d; call emit_frame_op
    mov eax, 1
    pop r13
    ret
8:  xor eax, eax
    pop r13
    ret

# cg_emit_vec_ptr_rsi(edi=var_id): emits code setting rsi = &vec (without clobbering rax/rcx/rdx)
cg_emit_vec_ptr_rsi:
    push rbx
    mov ebx, edi
    call cg_var_type
    test eax, VMETA_BYREF
    jnz .Lvpr_byref
    mov edi, ebx
    call cg_lea_var_rsi  # rsi = lea [rbp + slot]
    pop rbx
    ret
.Lvpr_byref:
    mov edi, ebx
    call cg_get_var_loc
    cmp eax, 0
    jl .Lvpr_stack
    mov edi, 0x8B
    mov esi, eax
    mov edx, 6                              # mov rsi, reg
    call emit_rex_op_rm
    pop rbx
    ret
.Lvpr_stack:
    push rax
    mov edi, 0xB58B48; call emit_u24
    pop rdi
    call emit_u32                           # mov rsi, [rbp + off]
    pop rbx
    ret

# cg_masked_array(rdi=index node) -> eax=1 when a constant or a literal
# mask proves a fixed-array access safe. Only follow immutable, unaliased
# local definitions. A false result leaves the usual runtime check intact.
cg_masked_array:
    mov esi, dword ptr [rdi + NODE_OFF_AUX]
    movzx eax, sil
    sub eax, TY_ARRAY_BASE
    cmp eax, 16; jae .Lma_no
    shr esi, 16
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT
    jne .Lma_expr
    mov eax, dword ptr [rdi + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lma_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rax], 0; jne .Lma_no
    mov rcx, qword ptr [rip + cg_var_init]
    mov rdi, qword ptr [rcx + rax * 8]
    test rdi, rdi; jz .Lma_no
.Lma_expr:
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY
    jne .Lma_bound
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_AMP; jne .Lma_no
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64; jne .Lma_no
    mov rdi, qword ptr [rdi + NODE_OFF_B]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
.Lma_bound:
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_INT; jne .Lma_no
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz .Lma_no
    xor eax, eax
    cmp qword ptr [rdi + NODE_OFF_A], rsi
    setb al
    ret
.Lma_no:
    xor eax, eax
    ret

# Check a computed index in rax against a register length (esi).
# Preserve the index for addressing and report both operands on failure.
cg_emit_slice_bchk_rax:
    push r14
    mov r14d, esi
    mov edi, 0x3B
    xor edx, edx
    call emit_rex_op_rm                     # cmp rax, len_reg
    push qword ptr [rip + g_code_len]
    call emit_mov_rdx_rax
    mov edi, 0x8B
    mov esi, r14d
    mov edx, 1
    call emit_rex_op_rm                     # mov rcx, len_reg
    mov edi, 0x72
    mov esi, TRAP_INDEX
    pop rdx
    pop r14
    jmp cg_emit_skip_trap_px

# Bounds check the index in rax against a packed fixed array type in edi.
cg_array_check:
    push r12
    push r14
    mov r12d, edi
    # cmp rax, N; jae -> cold stub { mov rdx, rax; mov ecx, N; trap }
    mov edi, 0x3D48; call emit_u16
    mov edi, r12d
    shr edi, 16
    call emit_u32
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xB9C28948; call emit_u32
    mov edi, r12d
    shr edi, 16
    call emit_u32
    mov edi, 0x72
    mov esi, TRAP_INDEX
    mov rdx, r14
    call cg_emit_skip_trap_px
    pop r14
    pop r12
    ret

# A single immutable range counter, optionally offset or reversed by
# an i64 literal. Only skip the array check if the complete interval
# fits. The index expression itself retains its arithmetic checks.
cg_counter_in_bounds:
    mov r8, qword ptr [rdi + NODE_OFF_A]
    mov rax, r8; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; je 2f
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne 9f
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne 9f
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; je 1f
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_MINUS; jne 9f
1:  mov rcx, qword ptr [rax + NODE_OFF_B]
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; je 3f
    xchg rcx, rax
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne 9f
3:  test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz 9f
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 9f
2:  mov eax, dword ptr [rax + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 9f
    mov rcx, qword ptr [rip + cg_range_level]
    cmp byte ptr [rcx + rax], 0; je 9f
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rax], 0; jne 9f
    push rdi
    mov rdi, r8; call cg_expr_range
    pop rdi
    test rax, rax; js 9f
    movzx ecx, word ptr [rdi + NODE_OFF_AUX + 2]
    xor eax, eax
    cmp rdx, rcx; setb al
    ret
9:  xor eax, eax
    ret

# cg_fixed_idx_safe(rdi=index or index-assign node) -> eax=1 if index proven in [0, N-1]
cg_fixed_idx_safe:
    push rdi
    call cg_masked_array
    pop rdi
    test eax, eax; jnz 1f
    push rdi
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call cg_expr_range
    pop rdi
    test rax, rax; js 2f
    movzx ecx, word ptr [rdi + NODE_OFF_AUX + 2]
    xor eax, eax
    cmp rdx, rcx; setb al
    ret
1:  mov eax, 1
    ret
2:  xor eax, eax
    ret

# cg_check_fixed_index(rdi=index node): preserve rax for a scaled load
# or store. A failed proof uses the same trap prefix as cg_emit_elem_addr.
cg_check_fixed_index:
    push rdi
    call cg_fixed_idx_safe
    pop rdi
    test eax, eax; jnz 1f
    mov edi, dword ptr [rdi + NODE_OFF_AUX]
    jmp cg_array_check
1:  ret

# Emit an i64 operation on [rbp + index*8 + disp32]. The opcode in
# edi uses rax as its index. An immediately preceding register copy can
# be folded into REX.X and the SIB field. If the bounds check needed
# rax, cg_rax_reuse leaves the copy and the check intact.
cg_emit_fixed_i64:
    cmp qword ptr [rip + cg_rax_kind], 0; jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 1f
    call cg_rax_reuse
    test eax, eax; jz 1f
    mov eax, ecx; and eax, 8; shr eax, 2
    or edi, eax                              # REX.X
    and ecx, 7; shl ecx, 27
    or edi, ecx                              # SIB.index
1:  call emit_u32
    call cg_sym_loc
    mov edi, eax; jmp emit_u32

# r12 is the indexed assignment. A failed proof must request a check,
# regardless of the range upper bound left in rdx by cg_expr_range.
cg_emit_index_store_addr:
    mov edx, 1
    movzx eax, byte ptr [r12 + NODE_OFF_AUX]
    sub eax, TY_ARRAY_BASE
    cmp eax, 16; jae 1f
    mov rdi, r12; call cg_fixed_idx_safe
    mov edx, 1
    sub edx, eax                           # check unless proven in bounds
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    jmp cg_emit_elem_addr

# cg_emit_elem_addr(edi=base var id, esi=array/slice/vec type, edx=1 to bounds-check)
# Input: rax = index. Output: rsi = element address. Uses rcx, rdx. cg_trap_loc must be set.
cg_emit_elem_addr:
    push rbx
    push r12
    push r13
    push r14
    mov ebx, edi
    mov r12d, esi
    mov r13d, edx
    movzx eax, r12b
    cmp eax, TY_SLICE_BASE
    jb .Lea_vec
    cmp eax, TY_ARRAY_BASE
    jb .Lea_slice
    test r13d, r13d
    jz .Lea_arr_addr
    mov edi, r12d
    call cg_array_check
.Lea_arr_addr:
    mov edi, ebx
    call cg_get_var_loc
    mov r14d, eax
    mov edi, 0xB48D48; call emit_u24
    movzx eax, r12b
    and eax, 15
    lea rcx, [rip + .Lsize_log]
    movzx edi, byte ptr [rcx + rax]
    shl edi, 6
    or edi, 0x05
    call emit_op_r14                            # SIB: scale, index = rax, base = rbp
    jmp .Lea_ret
.Lea_vec:
    test r13d, r13d
    jz .Lea_vec_ref
    mov edi, ebx; call cg_try_load_local_vec
    test eax, eax
    jz .Lea_vec_ref
    mov edi, 0xC83948; call emit_u24        # cmp rax, rcx
    push qword ptr [rip + g_code_len]
    call emit_mov_rdx_rax        # trap index in rdx, length in rcx
    mov edi, 0x72; mov esi, TRAP_INDEX; pop rdx; call cg_emit_skip_trap_px
    jmp .Lea_slice_lea
.Lea_vec_ref:
    mov edi, ebx
    call cg_emit_vec_ptr_rsi                # rsi = &vec (rax = index preserved)
    test r13d, r13d
    jz .Lea_vec_ptr
    # cmp rax, qword ptr [rsi + 8] (48 3B 46 08)
    mov edi, 0x8463B48; call emit_u32
    push qword ptr [rip + g_code_len]
    # Cold trap prefix: mov rdx, rax (48 89 C2); mov rcx, [rsi + 8] (48 8B 4E 08)
    mov edi, 0x48C28948; call emit_u32; mov edi, 0x84E8B; call emit_u24
    mov edi, 0x72
    mov esi, TRAP_INDEX
    pop rdx
    call cg_emit_skip_trap_px
.Lea_vec_ptr:
    # mov rsi, qword ptr [rsi] (48 8B 36) -> data ptr
    mov edi, 0x368B48; call emit_u24
    jmp .Lea_slice_lea
.Lea_slice:
    mov edi, ebx
    inc edi
    call cg_get_var_loc                     # length variable
    mov r14d, eax
    test r13d, r13d
    jz .Lea_slice_addr
    cmp eax, 0
    jl .Lea_len_stack
    mov esi, r14d
    call cg_emit_slice_bchk_rax
    jmp .Lea_slice_addr
.Lea_len_stack:
    mov edi, 0x853B48; call emit_u24
    mov edi, r14d
    call emit_u32                           # cmp rax, [rbp + len]
    push qword ptr [rip + g_code_len]
    mov edi, 0x48C28948; call emit_u32; mov edi, 0x8D8B; call emit_u16
    mov edi, r14d
    call emit_u32                           # mov rcx, [rbp + len]
    mov edi, 0x72
    mov esi, TRAP_INDEX
    pop rdx
    call cg_emit_skip_trap_px
.Lea_slice_addr:
    mov edi, ebx
    call cg_get_var_loc                     # pointer variable
    cmp eax, 0
    jl .Lea_ptr_stack
    mov edi, 0x8B
    mov esi, eax
    mov edx, 6
    call emit_rex_op_rm                     # mov rsi, ptr_reg
    jmp .Lea_slice_lea
.Lea_ptr_stack:
    push rax
    mov edi, 0xB58B48; call emit_u24
    pop rdi
    call emit_u32                           # mov rsi, [rbp + ptr]
.Lea_slice_lea:
    cmp r12b, TY_VEC_AGG
    je .Lea_agg_mul
    mov edi, 0x348D48; call emit_u24
    movzx eax, r12b
    and eax, 15
    lea rcx, [rip + .Lsize_log]
    movzx edi, byte ptr [rcx + rax]
    shl edi, 6
    or edi, 0x06
    call emit_u8                            # lea rsi, [rsi + rax * size]
    jmp .Lea_ret
.Lea_agg_mul:
    mov edi, r12d
    call ty_vec_elem
    mov edi, eax
    call ty_elem_stride
    push rax
    # imul rax, rax, elem_sz (48 69 C0 <imm32>); add rsi, rax (48 01 C6)
    mov edi, 0xC06948; call emit_u24
    pop rdi; call emit_u32
    mov edi, 0xC60148; call emit_u24
.Lea_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_copy_abi_param(edi=var_id, esi=ABI register index 0..5)
cg_copy_abi_param:
    push rbx
    mov ebx, esi
    call cg_get_var_loc
    cmp eax, -0x1000000
    je .Lcap_ret
    cmp eax, 0
    jl .Lcap_spill
    # mov reg(eax), abi_param(ebx): 89 /r (REX.W | (abi_hi<<2) | dst_hi)
    push rax
    lea rcx, [rip + .Labi_hi]
    movzx edx, byte ptr [rcx + rbx]
    shl edx, 2
    lea rcx, [rip + .Lreg_hi]
    movzx r8d, byte ptr [rcx + rax]
    or edx, r8d
    or edx, 0x48
    mov edi, edx
    call emit_u8
    mov edi, 0x89
    call emit_u8
    pop rax
    lea rcx, [rip + .Labi_r3]
    movzx edx, byte ptr [rcx + rbx]
    shl edx, 3
    lea rcx, [rip + .Lreg_r3]
    movzx r8d, byte ptr [rcx + rax]
    or edx, r8d
    or edx, 0xC0
    mov edi, edx
    call emit_u8
    jmp .Lcap_ret
.Lcap_spill:
    push rax                # negative stack_off
    cmp ebx, 4
    jae .Lcap_hi
    mov edi, 0x48
    jmp .Lcap_rex
.Lcap_hi:
    mov edi, 0x4C
.Lcap_rex:
    call emit_u8
    mov edi, 0x89; call emit_u8
    lea rdx, [rip + .Lparam_modrm]
    movzx edi, byte ptr [rdx + rbx]
    call emit_u8
    pop rdi
    call emit_u32
.Lcap_ret:
    pop rbx
    ret

# macOS LC_MAIN and a Linux C runtime both pass argc, argv and envp
# in rdi, rsi and rdx. Zero-extend argc from the C int argument.
cg_save_main_args:
    push r13
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_os_save_mac_start]
    mov esi, .Lrt_os_save_mac_end - .Lrt_os_save_mac_start
    call emit_bytes
    lea edi, [r13 + .Losm_bss - .Lrt_os_save_mac_start + 3]
    mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    pop r13
    ret

