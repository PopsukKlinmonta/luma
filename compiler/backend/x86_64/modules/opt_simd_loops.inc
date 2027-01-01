# compiler/backend/x86_64/modules/opt_simd_loops.inc — AVX2/SSE2 loop kernels, hashing & peeling
# can overflow. Low 32 bits suffice to compute the final residue.
# r12=range, r13=count, rbx=destination, rax=RHS.
cg_try_masked_fold:
    cmp r13, 32; jb .Lmf_no
    cmp r13, 0x7FFFFFFF; ja .Lmf_no
    test r13b, 7; jnz .Lmf_no
    cmp rbx, qword ptr [rip + cg_par_acc_id]; je .Lmf_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lmf_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lmf_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_AMP; jne .Lmf_no
    mov rcx, qword ptr [rax + NODE_OFF_B]
    call cg_fold_literal
    jc .Lmf_no
    mov r14d, ecx                           # mask
    inc ecx
    test ecx, r14d; jnz .Lmf_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lmf_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lmf_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lmf_no
    mov r8, rax                             # addition site
    mov r9, qword ptr [rax + NODE_OFF_A]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Lmf_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Lmf_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_STAR; jne .Lmf_no
    mov rcx, qword ptr [r9 + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lmf_no
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne .Lmf_no
    mov rcx, qword ptr [r9 + NODE_OFF_B]
    call cg_fold_literal
    jc .Lmf_no
    mov r15d, ecx                           # multiplier
    mov rax, qword ptr [rax + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    xor r10d, r10d                          # optional operation on edx, esi
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lmf_bin
    cmp dword ptr [rax + NODE_OFF_SYM], edx; jne .Lmf_no
    jmp .Lmf_emit
.Lmf_bin:
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lmf_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lmf_no
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    mov r10d, 0x31
    cmp ecx, TOK_CARET; je 1f
    mov r10d, 0x21
    cmp ecx, TOK_AMP; je 1f
    mov r10d, 0x09
    cmp ecx, TOK_PIPE; jne .Lmf_no
1:  mov rcx, qword ptr [rax + NODE_OFF_A]
    mov rax, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lmf_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lmf_no
    mov ecx, dword ptr [rcx + NODE_OFF_SYM]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, edx; je 2f
    xchg ecx, edi
    cmp ecx, edx; jne .Lmf_no
2:  cmp edi, edx; je .Lmf_no
    mov rcx, qword ptr [rip + cg_range_level]
    cmp byte ptr [rcx + rdi], 0; je .Lmf_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rdi], 0; jne .Lmf_no
    mov rcx, qword ptr [rip + cg_fact_lo]
    cmp qword ptr [rcx + rdi * 8], 0; jl .Lmf_no
    mov rcx, qword ptr [rip + cg_fact_hi]
    cmp qword ptr [rcx + rdi * 8], 0x7FFFFFFF; ja .Lmf_no
.Lmf_emit:
    push r8
    push r9
    mov r12d, r10d
    test r12d, r12d; jz 1f
    call cg_load_var_rax
    mov edi, 0x89; call emit_u8
    mov edi, 0xC6; call emit_u8             # mov esi, eax
1:  mov edi, ebx; call cg_load_var_rax
    mov edi, 0xFF31C931; call emit_u32      # xor ecx, ecx / xor edi, edi
    push qword ptr [rip + g_code_len]
    mov edi, 0x48; call emit_u8
    mov edi, 0x69; call emit_u8
    mov edi, 0xC0; call emit_u8
    mov edi, r15d; call emit_u32            # imul rax, rax, c
    mov rdi, qword ptr [rsp + 8]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    call .Lmf_term
    mov edi, 0x48; call emit_u8
    mov edi, 0x01; call emit_u8
    mov edi, 0xD0; call emit_u8             # add rax, rdx
    mov rdi, qword ptr [rsp + 16]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x25; call emit_u8
    mov edi, r14d; call emit_u32
    mov edi, 0x6907E283; call emit_u32      # and edx, 7 / imul edi, edi, c
    mov edi, 0xFF; call emit_u8
    mov edi, r15d; call emit_u32
    mov edi, 0xC1FFD701; call emit_u32      # add edi, edx / inc ecx
    mov edi, 0x83; call emit_u8
    mov edi, 0xF9; call emit_u8
    mov edi, 8; call emit_u8
    pop rsi
    add rsp, 16
    mov edi, 2; call cg_emit_jcc_back
    mov eax, 1
    xor edx, edx
    mov ecx, 8
2:  add edx, eax
    imul eax, r15d
    dec ecx; jnz 2b
    push rax
    push rdx
    call cg_align_loop
    mov r15, qword ptr [rip + g_code_len]
    call .Lmf_term
    mov edi, 0x69F8E283; call emit_u32      # and edx, -8 / imul edx, edx, sum
    mov edi, 0xD2; call emit_u8
    pop rdi; call emit_u32
    mov edi, 0x69; call emit_u8
    mov edi, 0xC0; call emit_u8
    pop rdi; call emit_u32                  # imul eax, eax, c^8
    lea rdi, [rip + .Lmf_update]
    mov esi, .Lmf_end - .Lmf_update; call emit_bytes
    mov edi, r13d; call emit_u32
    mov edi, 2; mov rsi, r15; call cg_emit_jcc_back
    mov edi, 0x25; call emit_u8
    mov edi, r14d; call emit_u32
    mov edi, ebx; call cg_store_var_rax
    mov edi, ebx; call cg_fact_kill
    mov eax, 1
    ret
.Lmf_no:
    xor eax, eax
    ret
.Lmf_term:
    mov edi, 0x89; call emit_u8
    mov edi, 0xCA; call emit_u8             # mov edx, ecx
    test r12d, r12d; jz 1f
    mov edi, r12d; call emit_u8
    mov edi, 0xF2; call emit_u8             # op edx, esi
1:  ret
.Lmf_update:
    add eax, edx
    add eax, edi
    add ecx, 8
    .byte 0x81, 0xF9                        # cmp ecx, count
.Lmf_end:

# rcx = literal expression index, returns a positive i32 or sets CF.
cg_fold_literal:
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne 1f
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz 1f
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    test rcx, rcx; jle 1f
    cmp rcx, 0x7FFFFFFF; ja 1f
    clc
    ret
1:  stc
    ret

# cg_try_mat_dot_j(r12=outer NODE_FOR_RANGE ptr, r13=M) -> eax=1 if vectorized across 8 columns
# Recognizes:
#   for (const j of 0..M) {
#       let dot = 0.0;
#       for (const k of 0..K) { dot += a[... + k*sA] * b[k*sB + j]; }
#       total += dot;
#   }
# Emits baseline SSE2 8-column (4 x addpd) inner k-loop with exact k=0..K-1 order per cell
# and exact j=0..M-1 accumulation order into total. Uses only rax,rcx,rdx,rsi,rdi and xmm0..5
# so it is 100% safe for leaf functions and Linux/macOS/Windows x64 ABIs.
cg_try_mat_dot_j:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 80
    # [rsp+0..15]  = dot_operand A (base_var, scale, arr_id)
    # [rsp+16..31] = dot_operand B (base_var, scale, arr_id)
    # [rsp+32]     = j_sym
    # [rsp+40]     = total_sym
    # [rsp+48]     = M (outer count)
    # [rsp+56]     = K (inner count)
    # [rsp+64]     = strideA (elements)
    # [rsp+72]     = strideB (elements)
    cmp r13, 8; jl .Lmdj_no
    cmp r13, 65535; ja .Lmdj_no
    mov qword ptr [rsp + 48], r13
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov qword ptr [rsp + 32], rax           # j_sym
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rax], 0; jne .Lmdj_no
    # Body block must have exactly 3 statements: s0 (let dot=0.0), s1 (for k of 0..K), s2 (total += dot)
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Lmdj_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lmdj_no
    mov rbx, qword ptr [rax + NODE_OFF_A]   # s0
    cmp rbx, -1; je .Lmdj_no
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_LET; jne .Lmdj_no
    mov r14d, dword ptr [rbx + NODE_OFF_SYM] # dot_sym
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r14], 0; jne .Lmdj_no
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + r14 * 4], TY_F64; jne .Lmdj_no
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1; je .Lmdj_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FLOAT; jne .Lmdj_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lmdj_no       # strictly +0.0
    # s1: for (const k of 0..K)
    movsxd r15, dword ptr [rbx + NODE_OFF_NEXT]
    cmp r15, -1; je .Lmdj_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_FOR_RANGE; jne .Lmdj_no
    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lmdj_no
    mov rdi, r15; call cg_fr_const_end
    test eax, eax; jz .Lmdj_no
    test dword ptr [r15 + NODE_OFF_EXTRA], 1; jz 1f
    inc rdx
1:  cmp rdx, 2; jl .Lmdj_no
    cmp rdx, 65535; ja .Lmdj_no
    mov qword ptr [rsp + 56], rdx           # K
    mov rax, qword ptr [r15 + NODE_OFF_A]
    cmp rax, -1; je .Lmdj_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lmdj_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lmdj_no
    # s2: total = total + dot (next == -1)
    movsxd rbx, dword ptr [r15 + NODE_OFF_NEXT]
    cmp rbx, -1; je .Lmdj_no
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_NEXT], -1; jne .Lmdj_no
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_ASSIGN; jne .Lmdj_no
    mov eax, dword ptr [rbx + NODE_OFF_SYM] # total_sym
    cmp eax, r14d; je .Lmdj_no
    mov qword ptr [rsp + 40], rax
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rax], 0; jne .Lmdj_no
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + rax * 4], TY_F64; jne .Lmdj_no
    mov rcx, qword ptr [rbx + NODE_OFF_A]
    cmp rcx, -1; je .Lmdj_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; jne .Lmdj_no
    cmp dword ptr [rcx + NODE_OFF_AUX], TY_F64; jne .Lmdj_no
    cmp dword ptr [rcx + NODE_OFF_EXTRA], TOK_PLUS; jne .Lmdj_no
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lmdj_no
    cmp dword ptr [rdx + NODE_OFF_SYM], eax; jne .Lmdj_no
    mov rdx, qword ptr [rcx + NODE_OFF_B]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lmdj_no
    cmp dword ptr [rdx + NODE_OFF_SYM], r14d; jne .Lmdj_no
    # Inspect s1 body: single `dot = dot + op1 * op2`
    mov rax, qword ptr [r15 + NODE_OFF_C]
    cmp rax, -1; je .Lmdj_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lmdj_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lmdj_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Lmdj_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Lmdj_no
    cmp dword ptr [rax + NODE_OFF_SYM], r14d; jne .Lmdj_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lmdj_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_F64; jne .Lmdj_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lmdj_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lmdj_no
    cmp dword ptr [rcx + NODE_OFF_SYM], r14d; jne .Lmdj_no
    mov rbx, qword ptr [rax + NODE_OFF_B]
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_BINARY; jne .Lmdj_no
    cmp dword ptr [rbx + NODE_OFF_AUX], TY_F64; jne .Lmdj_no
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_STAR; jne .Lmdj_no

    # Temporarily activate range fact for j in [0, M-1] so cg_dot_operand validates bounds
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rsp + 40]           # j_sym (+8)
    xor esi, esi
    mov rdx, qword ptr [rsp + 56]           # M (+8)
    dec rdx
    call cg_fact_put
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    mov esi, dword ptr [r15 + NODE_OFF_SYM] # k_sym
    mov edx, dword ptr [rsp + 64]           # K (+8)
    lea rcx, [rsp + 8]                      # opA
    call cg_dot_operand
    mov qword ptr [rsp + 72], rax           # strideA (+8)
    test eax, eax; jz .Lmdj_undo_no
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    mov esi, dword ptr [r15 + NODE_OFF_SYM]
    mov edx, dword ptr [rsp + 64]           # K (+8)
    lea rcx, [rsp + 24]                     # opB
    call cg_dot_operand
    mov qword ptr [rsp + 80], rax           # strideB (+8)
    pop rdi; call cg_fact_undo
    test eax, eax; jz .Lmdj_no

    # Verify opA is j-invariant and opB is b[k*sB + j*1] (or swap opA/opB if reversed)
    mov eax, dword ptr [rsp + 32]           # j_sym
    cmp dword ptr [rsp + 20], 1; jne .Lmdj_try_swap
    cmp dword ptr [rsp + 16], eax; jne .Lmdj_try_swap
    cmp dword ptr [rsp + 4], 0; je .Lmdj_emit
    cmp dword ptr [rsp + 0], eax; jne .Lmdj_emit
    jmp .Lmdj_no
.Lmdj_try_swap:
    cmp dword ptr [rsp + 4], 1; jne .Lmdj_no
    cmp dword ptr [rsp + 0], eax; jne .Lmdj_no
    cmp dword ptr [rsp + 20], 0; je 1f
    cmp dword ptr [rsp + 16], eax; je .Lmdj_no
1:  # Swap opA and opB (and strideA/strideB)
    mov rax, qword ptr [rsp + 0];  mov rcx, qword ptr [rsp + 16]
    mov qword ptr [rsp + 0], rcx;  mov qword ptr [rsp + 16], rax
    mov rax, qword ptr [rsp + 8];  mov rcx, qword ptr [rsp + 24]
    mov qword ptr [rsp + 8], rcx;  mov qword ptr [rsp + 24], rax
    mov rax, qword ptr [rsp + 64]; mov rcx, qword ptr [rsp + 72]
    mov qword ptr [rsp + 64], rcx; mov qword ptr [rsp + 72], rax

.Lmdj_emit:
    # Reserve 24 bytes on target stack: [rsp+0]=j_cnt, [rsp+8]=a_row_ptr, [rsp+16]=b_col_ptr
    # Keep total in rdx (preserved across k-loop; only eax/ecx/esi/edi/xmm0..5 used inside!)
    # sub rsp, 24 (48 83 EC 18)
    mov edi, 0x18EC8348; call emit_u32
    mov rdi, rsp; mov esi, 7; call cg_dot_base              # rdi = a_row_ptr
    # mov [rsp+8], rdi (48 89 7C 24 08)
    mov edi, 0x247C8948; call emit_u32; mov edi, 8; call emit_u8
    # rsi = &b[0] (b_arr_id is at [rsp+24])
    mov edi, dword ptr [rsp + 24]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp
    # mov [rsp+16], rsi (48 89 74 24 10)
    mov edi, 0x24748948; call emit_u32; mov edi, 16; call emit_u8
    # Load total -> rdx
    mov edi, dword ptr [rsp + 40]; call cg_load_var_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8 # mov rdx, rax
    # Main 8-column loop: M >> 3 iterations
    mov rax, qword ptr [rsp + 48]; shr rax, 3
    # mov qword ptr [rsp], imm32 (48 C7 04 24 <imm32>)
    push rax
    mov edi, 0x2404C748; call emit_u32; pop rdi; call emit_u32
    call cg_align_loop
    mov r14, qword ptr [rip + g_code_len]   # .Louter8
    # mov rdi, [rsp+8]; mov rsi, [rsp+16]; pxor xmm1..4; mov ecx, K
    lea rdi, [rip + .Lmdj_kinit]; mov esi, .Lmdj_kinit_end - .Lmdj_kinit; call emit_bytes
    mov edi, dword ptr [rsp + 56]; call emit_u32
    call cg_align_loop
    mov r15, qword ptr [rip + g_code_len]   # .Lkloop8
    lea rdi, [rip + .Lmdj_kbody]; mov esi, .Lmdj_kbody_end - .Lmdj_kbody; call emit_bytes
    # add rdi, strideA*8; add rsi, strideB*8; dec ecx; jne .Lkloop8
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, dword ptr [rsp + 64]; shl edi, 3; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, dword ptr [rsp + 72]; shl edi, 3; call emit_u32
    mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back
    # Reduce xmm1..xmm4 into total (rdx) in exact j..j+7 order, advance b_col_ptr by 64
    lea rdi, [rip + .Lmdj_reduce8]; mov esi, .Lmdj_reduce8_end - .Lmdj_reduce8; call emit_bytes
    mov edi, 5; mov rsi, r14; call cg_emit_jcc_back

    # Optional scalar tail for M % 8 remaining columns
    mov rax, qword ptr [rsp + 48]; and eax, 7
    jz .Lmdj_finish
    push rax
    mov edi, 0x2404C748; call emit_u32; pop rdi; call emit_u32
    mov r14, qword ptr [rip + g_code_len]   # .Louter1
    lea rdi, [rip + .Lmdj_tinit]; mov esi, .Lmdj_tinit_end - .Lmdj_tinit; call emit_bytes
    mov edi, dword ptr [rsp + 56]; call emit_u32
    mov r15, qword ptr [rip + g_code_len]   # .Lkloop1
    lea rdi, [rip + .Lmdj_tbody]; mov esi, .Lmdj_tbody_end - .Lmdj_tbody; call emit_bytes
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, dword ptr [rsp + 64]; shl edi, 3; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, dword ptr [rsp + 72]; shl edi, 3; call emit_u32
    mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back
    lea rdi, [rip + .Lmdj_reduce1]; mov esi, .Lmdj_reduce1_end - .Lmdj_reduce1; call emit_bytes
    mov edi, 5; mov rsi, r14; call cg_emit_jcc_back

.Lmdj_finish:
    # mov rax, rdx; add rsp, 24; store total
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, 0x18C48348; call emit_u32
    mov edi, dword ptr [rsp + 40]; call cg_store_var_rax
    mov edi, dword ptr [rsp + 32]; call cg_fact_kill
    mov qword ptr [rip + cg_rax_end], -1
    mov eax, 1
    jmp .Lmdj_ret
.Lmdj_undo_no:
    pop rdi; call cg_fact_undo
.Lmdj_no:
    xor eax, eax
.Lmdj_ret:
    add rsp, 80
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

.Lmdj_kinit:
    mov rdi, qword ptr [rsp + 8]
    mov rsi, qword ptr [rsp + 16]
    pxor xmm1, xmm1
    pxor xmm2, xmm2
    pxor xmm3, xmm3
    pxor xmm4, xmm4
    .byte 0xB9                              # mov ecx, K
.Lmdj_kinit_end:
.Lmdj_kbody:
    movsd xmm0, qword ptr [rdi]
    unpcklpd xmm0, xmm0
    movupd xmm5, xmmword ptr [rsi]
    mulpd xmm5, xmm0
    addpd xmm1, xmm5
    movupd xmm5, xmmword ptr [rsi + 16]
    mulpd xmm5, xmm0
    addpd xmm2, xmm5
    movupd xmm5, xmmword ptr [rsi + 32]
    mulpd xmm5, xmm0
    addpd xmm3, xmm5
    movupd xmm5, xmmword ptr [rsi + 48]
    mulpd xmm5, xmm0
    addpd xmm4, xmm5
.Lmdj_kbody_end:
.Lmdj_reduce8:
    movq xmm0, rdx
    addsd xmm0, xmm1
    unpckhpd xmm1, xmm1
    addsd xmm0, xmm1
    addsd xmm0, xmm2
    unpckhpd xmm2, xmm2
    addsd xmm0, xmm2
    addsd xmm0, xmm3
    unpckhpd xmm3, xmm3
    addsd xmm0, xmm3
    addsd xmm0, xmm4
    unpckhpd xmm4, xmm4
    addsd xmm0, xmm4
    movq rdx, xmm0
    add qword ptr [rsp + 16], 64
    dec qword ptr [rsp]
.Lmdj_reduce8_end:
.Lmdj_tinit:
    mov rdi, qword ptr [rsp + 8]
    mov rsi, qword ptr [rsp + 16]
    pxor xmm1, xmm1
    .byte 0xB9                              # mov ecx, K
.Lmdj_tinit_end:
.Lmdj_tbody:
    movsd xmm0, qword ptr [rdi]
    mulsd xmm0, qword ptr [rsi]
    addsd xmm1, xmm0
.Lmdj_tbody_end:
.Lmdj_reduce1:
    movq xmm0, rdx
    addsd xmm0, xmm1
    movq rdx, xmm0
    add qword ptr [rsp + 16], 8
    dec qword ptr [rsp]
.Lmdj_reduce1_end:

# Lower a checked i64 expression to packed low words, without emitting
# anything until the entire tree is known safe. rdi = expression, esi =
# XMM destination, r15 = local plan. Return b for [-2^b, 2^b), or zero
# on failure. r9d=1 permits an RHS leaf to return its source register in
# r8d without a move. Each node consumes one of 30 slots (at most 5 bytes).
# xmm0 = sums, xmm1 = indices, xmm2 = step, xmm3..7 = expression stack,
# xmm8..13 = loop invariants, xmm14 = ones, xmm15 = sign bits.
cg_pack_tree:
    cmp esi, 8; jae .Lpt_no
    dec dword ptr [r15]; js .Lpt_no
    cmp dword ptr [rdi + NODE_OFF_TYPE], TY_I64; jne .Lpt_no
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_IDENT; je .Lpt_ident
    cmp eax, NODE_INT; je .Lpt_literal
    cmp eax, NODE_BINARY; jne .Lpt_no
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64; jne .Lpt_no
    mov eax, dword ptr [rdi + NODE_OFF_EXTRA]
    mov edx, 0xFD                           # paddw
    cmp eax, TOK_PLUS; je .Lpt_pair
    mov edx, 0xF9                           # psubw
    cmp eax, TOK_MINUS; je .Lpt_pair
    mov edx, 0xD5                           # pmullw
    cmp eax, TOK_STAR; je .Lpt_pair
    mov edx, 0xEF                           # pxor
    cmp eax, TOK_CARET; je .Lpt_pair
    mov edx, 0xEB                           # por
    cmp eax, TOK_PIPE; je .Lpt_pair
    mov edx, 0xDB                           # pand
    cmp eax, TOK_AMP; jne .Lpt_no
.Lpt_pair:
    push rdx
    push rsi
    push qword ptr [rdi + NODE_OFF_B]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    xor r9d, r9d
    call cg_pack_tree
    pop rdi
    test eax, eax; jz .Lpt_fail
    push rax
    mov esi, dword ptr [rsp + 8]
    inc esi
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov r9d, 1
    call cg_pack_tree
    pop rcx
    test eax, eax; jz .Lpt_fail
    pop rsi
    pop rdx
    cmp dl, 0xD5; je .Lpt_mul
    cmp eax, ecx
    cmovb eax, ecx
    cmp dl, 0xF9; jb .Lpt_op               # bitwise ops preserve the wider bound
    inc eax                                 # addition/subtraction
    jmp .Lpt_op
.Lpt_mul:
    lea eax, [rax + rcx + 1]                # include (-2^a) * (-2^b)
.Lpt_op:
    cmp eax, 63; ja .Lpt_no
.Lpt_emit:
    mov rdi, qword ptr [r15 + 64]
    mov byte ptr [rdi], 0x66
    cmp r8d, 8; jb 1f
    mov byte ptr [rdi + 1], 0x41           # REX.B for xmm8..13
    inc rdi
    sub r8d, 8
1:  mov byte ptr [rdi + 1], 0x0F
    mov byte ptr [rdi + 2], dl
    lea ecx, [r8 + rsi * 8 + 0xC0]
    mov byte ptr [rdi + 3], cl
    add rdi, 4
    mov qword ptr [r15 + 64], rdi
    mov r8d, esi
    ret
.Lpt_fail:
    add rsp, 16
.Lpt_no:
    xor eax, eax
    ret
.Lpt_ident:
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp ecx, ebx; je .Lpt_no               # the only variable written in the loop
    cmp ecx, dword ptr [r12 + NODE_OFF_SYM]; je .Lpt_index
    cmp ecx, CG_MAX_VARS; jae .Lpt_no
    mov rax, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rax + rcx], 0; jne .Lpt_no
    mov rax, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rax + rcx * 4], TY_I64; jne .Lpt_no
    mov eax, 27                             # guarded before entering the vector loop
    jmp .Lpt_const
.Lpt_literal:
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz .Lpt_no
    mov rax, qword ptr [rdi + NODE_OFF_A]
    movsxd rcx, eax
    cmp rcx, rax; jne .Lpt_no
    mov eax, 31
.Lpt_const:
    mov ecx, dword ptr [r15 + 4]
    cmp ecx, 6; jae .Lpt_no
    mov qword ptr [r15 + rcx * 8 + 8], rdi
    inc dword ptr [r15 + 4]
    lea r8d, [rcx + 8]
    jmp .Lpt_leaf
.Lpt_index:
    mov eax, 16
    mov r8d, 1
.Lpt_leaf:
    test r9d, r9d; jnz 1f
    mov edx, 0x6F                          # movdqa xmmN, src
    jmp .Lpt_emit
1:  ret

# sum += expression & mask. The reduction is monotone, so checking the
# final addition detects exactly the same overflow at the same source
# operator. Every intermediate expression is checked statically or by
# the guard. Inputs outside the proof use the original checked loop.
# r12 = range, r13 = count, rbx = sum, rax = addition. Return 2 and
# rdx = fast exit fixup when the caller must also emit a scalar version.
cg_try_packed_sum:
    cmp qword ptr [rip + g_target], TARGET_X86_64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; jne .Lps_no
1:  cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lps_no
    cmp r13, 64; jb .Lps_no
    cmp r13, 65536; ja .Lps_no
    test r13b, 7; jnz .Lps_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lps_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lps_no
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne .Lps_no
    mov rdi, qword ptr [rax + NODE_OFF_B]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne .Lps_no
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_AMP; jne .Lps_no
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    call cg_fold_literal
    jc .Lps_no
    cmp ecx, 65535; ja .Lps_no
    jne 2f
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64; jne .Lps_no
    mov rdi, qword ptr [rdi + NODE_OFF_A]  # all 16 bits already retained
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
2:  # The plan stores the budget and invariant count, six invariant
    # nodes, an instruction cursor and 150 bytes of expression code.
    sub rsp, 240
    mov r15, rsp
    mov qword ptr [r15], 30
    lea rcx, [r15 + 72]
    mov qword ptr [r15 + 64], rcx
    mov qword ptr [r15 + 224], rax
    mov qword ptr [r15 + 232], -1
    mov esi, 3
    xor r9d, r9d
    call cg_pack_tree
    test eax, eax; jz .Lps_done
    cmp dword ptr [r15 + 4], 0; je .Lps_start

    mov edi, 0x31; call emit_u8
    mov edi, 0xC9; call emit_u8             # xor ecx, ecx
    xor r14d, r14d
.Lps_invariant:
    mov rax, qword ptr [r15 + r14 * 8 + 8]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; je .Lps_literal
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_load_var_rax
    lea rdi, [rip + .Lps_guard]
    mov esi, .Lps_guard_end - .Lps_guard; call emit_bytes
    mov qword ptr [r15 + 232], 0
    jmp .Lps_splat
.Lps_literal:
    mov edi, dword ptr [rax + NODE_OFF_A]
    push rdi
    mov edi, 0xB8; call emit_u8
    pop rdi; call emit_u32
.Lps_splat:
    mov edi, 0x6E0F4466; call emit_u32     # movd xmm8+k, eax
    lea edi, [r14 * 8 + 0xC0]; call emit_u8
    mov edi, 0x610F4566; call emit_u32     # punpcklwd xmm8+k, xmm8+k
    lea edi, [r14 + r14 * 8 + 0xC0]; call emit_u8
    mov edi, 0x700F4566; call emit_u32     # pshufd xmm8+k, xmm8+k, 0
    lea edi, [r14 + r14 * 8 + 0xC0]; call emit_u8
    xor edi, edi; call emit_u8
    inc r14d
    cmp r14d, dword ptr [r15 + 4]; jb .Lps_invariant

    cmp qword ptr [r15 + 232], -1; je .Lps_start
    lea rdi, [rip + .Lps_check]
    mov esi, .Lps_check_end - .Lps_check; call emit_bytes
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r15 + 232], rax
    xor edi, edi; call emit_u32
.Lps_start:
    lea rdi, [rip + .Lps_init]
    mov esi, .Lps_init_end - .Lps_init; call emit_bytes
    mov edi, r13d; shr edi, 3; call emit_u32
    mov r14, qword ptr [rip + g_code_len]
    lea rdi, [r15 + 72]
    mov rsi, qword ptr [r15 + 64]
    sub rsi, rdi
    call emit_bytes
    lea rdi, [rip + .Lps_add]
    mov esi, .Lps_add_end - .Lps_add; call emit_bytes
    mov edi, 5; mov rsi, r14; call cg_emit_jcc_back
    lea rdi, [rip + .Lps_reduce]
    mov esi, .Lps_reduce_end - .Lps_reduce; call emit_bytes
    mov edi, r13d; shl edi, 15; call emit_u32
    mov edi, ebx; call cg_load_var_rax
    mov edi, 0x48; call emit_u8
    mov edi, 0x01; call emit_u8
    mov edi, 0xD0; call emit_u8             # add rax, rdx
    mov rdi, qword ptr [r15 + 224]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, ebx; call cg_store_var_rax
    mov edi, ebx; call cg_fact_kill
    mov eax, 1
    cmp qword ptr [r15 + 232], -1; je .Lps_done
    mov edi, 0xE9; call emit_u8
    xor edi, edi; call emit_u32
    mov rdx, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [r15 + 232]
    sub rdx, 4                              # fast exit displacement
    mov rax, rdx
    sub rax, rcx
    add rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx], eax                # guard -> scalar fallback
    mov eax, 2
.Lps_done:
    add rsp, 240
    ret
.Lps_no:
    xor eax, eax
    ret

.Lps_guard:
    # (u64)(x + 2^27) < 2^28 iff x lies in the signed 28-bit range.
    # OR all adjusted inputs so a single branch checks every guard.
    lea rdx, [rax + 0x08000000]
    or rcx, rdx
.Lps_guard_end:
.Lps_check:
    shr rcx, 28
    .byte 0x0F, 0x85                        # jnz scalar
.Lps_check_end:
.Lps_init:
    jmp 2f
1:  .word 0, 1, 2, 3, 4, 5, 6, 7
2:  movdqu xmm1, xmmword ptr [rip + 1b]
    mov eax, 0x00080008
    movd xmm2, eax
    pshufd xmm2, xmm2, 0
    pxor xmm0, xmm0
    pcmpeqd xmm15, xmm15
    psllw xmm15, 15
    movdqa xmm14, xmm15
    psrlw xmm14, 15
    .byte 0xB9                              # mov ecx, N/8
.Lps_init_end:
.Lps_add:
    # Bias u16 by -32768 for signed PMADDWD with unit multipliers.
    pxor xmm3, xmm15
    pmaddwd xmm3, xmm14
    paddd xmm0, xmm3
    paddw xmm1, xmm2
    dec ecx
.Lps_add_end:
.Lps_reduce:
    # The biased sum fits i32. Restoring N * 32768 gives the exact
    # unsigned result because N * mask < 2^32.
    pshufd xmm1, xmm0, 0x4E
    paddd xmm0, xmm1
    pshufd xmm1, xmm0, 0xB1
    paddd xmm0, xmm1
    movd edx, xmm0
    .byte 0x81, 0xC2                      # add edx, N * 32768
.Lps_reduce_end:

# Recognize a single nonescaping accumulator update over 0..N. Only a
# single assignment with no other observable work can bypass the loop.
cg_try_range_fold:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32
    mov r12, rdi
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP
    jnz .Ldot_no
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ldot_no
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Ldot_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Ldot_no
    call cg_fr_const_end
    test eax, eax
    jnz .Ldot_static
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz .Ldot_no                            # runtime bounds must be exclusive
    xor r13d, r13d
    call cg_try_range_lcg
    jmp .Ldot_ret
.Ldot_static:
    mov r13, rdx
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jz 1f
    inc r13
1:  cmp r13, 4; jl .Ldot_no
    call cg_try_mat_dot_j
    test eax, eax; jnz .Ldot_ret
    call cg_try_range_lcg
    test eax, eax; jnz .Ldot_ret
    mov rax, qword ptr [r12 + NODE_OFF_C]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Ldot_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Ldot_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Ldot_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Ldot_no
    mov ebx, dword ptr [rax + NODE_OFF_SYM]
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rbx], 0; jne .Ldot_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + rbx * 4], TY_I64; jne 2f
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Ldot_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne 3f
    call cg_try_packed_sum
    jmp .Ldot_ret
3:  push rax
    call cg_try_masked_fold
    pop rdx
    test eax, eax; jnz .Ldot_ret
    mov rax, rdx
    call cg_try_range_horner
    jmp .Ldot_ret
    # The strict f64 dot product keeps each multiply and add in source
    # order. No reassociation or contraction into FMA is permitted.
2:  cmp dword ptr [rcx + rbx * 4], TY_F64; jne .Ldot_no
    cmp r13, 65535; ja .Ldot_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Ldot_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Ldot_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_F64; jne .Ldot_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Ldot_no
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne .Ldot_no
    mov r14, qword ptr [rax + NODE_OFF_B]
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_BINARY; jne .Ldot_no
    cmp dword ptr [r14 + NODE_OFF_EXTRA], TOK_STAR; jne .Ldot_no
    cmp dword ptr [r14 + NODE_OFF_AUX], TY_F64; jne .Ldot_no
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov esi, dword ptr [r12 + NODE_OFF_SYM]
    mov edx, r13d
    mov rcx, rsp
    call cg_dot_operand
    test eax, eax; jz .Ldot_no
    mov r15d, eax
    mov rdi, qword ptr [r14 + NODE_OFF_B]
    mov esi, dword ptr [r12 + NODE_OFF_SYM]
    mov edx, r13d
    lea rcx, [rsp + 16]
    call cg_dot_operand
    test eax, eax; jz .Ldot_no
    mov r14d, eax
    mov rdi, rsp; mov esi, 7; call cg_dot_base
    lea rdi, [rsp + 16]; mov esi, 6; call cg_dot_base
    mov edi, ebx; call cg_load_var_rax
    lea rdi, [rip + .Lmb_f64_in]; mov esi, 5; call emit_bytes
    # Pair consecutive dot-product steps when there is no tail. Each
    # addition keeps its original order, including rounding and NaNs.
    mov edi, 0xB9; call emit_u8
    mov edi, r13d
    test edi, 1; jnz 1f
    shr edi, 1
1:  call emit_u32
    mov r12, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Ldot_step]
    mov esi, .Ldot_step_end - .Ldot_step; call emit_bytes
    test r13d, 1; jnz .Ldot_advance
    mov edi, 0x8F100FF2; call emit_u32      # movsd xmm1, [rdi + strideA]
    lea edi, [r15 * 8]; call emit_u32
    mov edi, 0x8E590FF2; call emit_u32      # mulsd xmm1, [rsi + strideB]
    lea edi, [r14 * 8]; call emit_u32
    mov edi, 0xC1580FF2; call emit_u32      # addsd xmm0, xmm1
    shl r15d, 1
    shl r14d, 1
.Ldot_advance:
    mov edi, 0x48; call emit_u8
    mov edi, 0x81; call emit_u8
    mov edi, 0xC7; call emit_u8
    lea edi, [r15 * 8]; call emit_u32
    mov edi, 0x48; call emit_u8
    mov edi, 0x81; call emit_u8
    mov edi, 0xC6; call emit_u8
    lea edi, [r14 * 8]; call emit_u32
    mov edi, 0xFF; call emit_u8
    mov edi, 0xC9; call emit_u8             # dec ecx
    mov edi, 5; mov rsi, r12; call cg_emit_jcc_back
    lea rdi, [rip + .Lmb_f64_out]; mov esi, 5; call emit_bytes
    mov edi, ebx; call cg_store_var_rax
    mov eax, 1
    jmp .Ldot_ret
.Ldot_no:
    xor eax, eax
.Ldot_ret:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Ldot_step:
    movsd xmm1, qword ptr [rdi]
    mulsd xmm1, qword ptr [rsi]
    addsd xmm0, xmm1
.Ldot_step_end:

# r12 = range node, after the empty check for `0..v.len() { sum += v[i]; }`.
# The only write is to an unaliased i64, so the original length bounds
# every load. Keep each checked addition in order at the source operator.
# cg_get_avx2_bss_off() -> rax = 8-byte aligned BSS offset of runtime CPUID AVX2 flag (0/1/2)
cg_get_avx2_bss_off:
    mov rax, qword ptr [rip + cg_avx2_bss_off]
    test rax, rax
    jns 1f
    mov rax, qword ptr [rip + g_bss_size]
    cmp qword ptr [rip + g_target], TARGET_UEFI
    jne 2f
    cmp rax, UEFI_DATA_SIZE
    jae 2f
    mov eax, UEFI_DATA_SIZE
2:  add rax, 7
    and rax, -8
    mov qword ptr [rip + cg_avx2_bss_off], rax
    add rax, 8
    mov qword ptr [rip + g_bss_size], rax
    mov rax, qword ptr [rip + cg_avx2_bss_off]
1:  ret

# cg_get_se_bss_off() -> rax = 64-byte aligned BSS offset of 256B stdlib_ext state + O(1) str-len/path cache
cg_get_se_bss_off:
    mov rax, qword ptr [rip + cg_se_bss_off]
    test rax, rax
    jns 1f
    mov rax, qword ptr [rip + g_bss_size]
    cmp qword ptr [rip + g_target], TARGET_UEFI
    jne 2f
    cmp rax, UEFI_DATA_SIZE
    jae 2f
    mov eax, UEFI_DATA_SIZE
2:  add rax, 63
    and rax, -64
    mov qword ptr [rip + cg_se_bss_off], rax
    add rax, 256
    mov qword ptr [rip + g_bss_size], rax
    mov rax, qword ptr [rip + cg_se_bss_off]
1:  ret

cg_try_vec_sum:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lvs_no
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lvs_no
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lvs_no
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, -1; call cg_if_single_asg
    cmp rax, -1; je .Lvs_no
    mov r10, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INT; jne .Lvs_no
    test dword ptr [rsi + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lvs_no
    cmp qword ptr [rsi + NODE_OFF_A], 0; jne .Lvs_no
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_LEN; jne .Lvs_no
    mov r8d, dword ptr [rsi + NODE_OFF_SYM]
    mov r9d, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Lvs_no
    cmp r8d, CG_MAX_VARS; jae .Lvs_no
    cmp r9d, CG_MAX_VARS; jae .Lvs_no
    cmp edx, r9d; je .Lvs_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rdx], 0; jne .Lvs_no
    cmp byte ptr [rcx + r8], 0; jne .Lvs_no
    cmp byte ptr [rcx + r9], 0; jne .Lvs_no
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + rdx * 4], TY_I64; jne .Lvs_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lvs_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lvs_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lvs_no
    mov rsi, qword ptr [rax + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lvs_no
    cmp dword ptr [rsi + NODE_OFF_SYM], edx; jne .Lvs_no
    mov rsi, qword ptr [rax + NODE_OFF_B]
    shl rsi, NODE_SHIFT; add rsi, r10
    mov edi, TY_VEC_BASE + TY_I64
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_CAST; jne 1f
    cmp dword ptr [rsi + NODE_OFF_AUX], TY_I32; jne .Lvs_no
    cmp dword ptr [rsi + NODE_OFF_EXTRA], TY_I64; jne .Lvs_no
    mov rsi, qword ptr [rsi + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    mov edi, TY_VEC_BASE + TY_I32
1:  mov r11d, dword ptr [rcx + r8 * 4]
    and r11d, ~VMETA_BYREF
    cmp r11d, edi; jne .Lvs_no
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INDEX; jne .Lvs_no
    cmp dword ptr [rsi + NODE_OFF_AUX], edi; jne .Lvs_no
    cmp dword ptr [rsi + NODE_OFF_SYM], r8d; jne .Lvs_no
    mov rsi, qword ptr [rsi + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lvs_no
    cmp dword ptr [rsi + NODE_OFF_SYM], r9d; jne .Lvs_no

    push rbx
    push r13
    push r14
    push r15
    mov ebx, edx
    mov r13d, edi
    push rax
    mov edi, r8d; call cg_emit_vec_ptr_rsi
    pop rdi; call cg_set_loc
    mov edi, ebx; call cg_load_var_rax
    lea rdi, [rip + .Lvs_init]; mov esi, .Lvs_add64 - .Lvs_init; call emit_bytes
    cmp r13d, TY_VEC_BASE + TY_I64; jne .Lvs_emit32

    mov edi, TY_I64
    call cg_emit_vec_sum64
    jmp .Lvs_finish

.Lvs_emit32:
    # Vec<i32> -> i64: runtime CPUID-dispatched AVX2 16-wide path on Linux x86_64,
    # falling back cleanly to baseline SSE2 4-wide path when len in [8..2^30] and
    # sum in [-2^62, 2^62 - 1] (prefix sum deviation <= 2^30 * 2^31 = 2^61 < 2^62,
    # so no intermediate addition can overflow). Exact sequential fallback otherwise.
    cmp qword ptr [rip + g_target], TARGET_X86_64; jne 0f
    mov r14, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lvs32_avx2]; mov esi, .Lvs32_avx2_end - .Lvs32_avx2; call emit_bytes
    call cg_get_avx2_bss_off
    mov rdx, rax
    lea edi, [r14 + .Lvs32_avx2_bss - .Lvs32_avx2 + 3]
    mov esi, PATCH_BSS; xor ecx, ecx; call patch_add
    jmp 1f
0:  cmp qword ptr [rip + g_target], TARGET_OBJ; je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; jne .Lvs32_seq
1:  lea rdi, [rip + .Lvs32_sse]; mov esi, .Lvs32_sse_end - .Lvs32_sse; call emit_bytes
    lea rdi, [rip + .Lvs_tz]; mov esi, .Lvs_tz_end - .Lvs_tz; call emit_bytes
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32             # jz .Lvs_done
    mov r14, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lvs_add32]; mov esi, .Lvs_end - .Lvs_add32; call emit_bytes
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 5; mov rsi, r14; call cg_emit_jcc_back
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r15 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax
    jmp .Lvs_finish

.Lvs32_seq:
    mov r14, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lvs_add32]; mov esi, .Lvs_end - .Lvs_add32; call emit_bytes
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 5; mov rsi, r14; call cg_emit_jcc_back

.Lvs_finish:
    mov edi, ebx; call cg_store_var_rax
    pop r15
    pop r14
    pop r13
    pop rbx
    mov eax, 1
    ret
.Lvs_no:
    xor eax, eax
    ret

# cg_expr_pure_int_no_var(rdi=node_idx, esi=forbidden_var_id) -> eax (1 if pure int scalar, never clobbers rsi/rdi)
cg_expr_pure_int_no_var:
    cmp rdi, -1; je .Lepin_no
    push rbx
    push r12
    mov ebx, esi
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_INT;  je .Lepin_yes
    cmp eax, NODE_BOOL; je .Lepin_yes
    cmp eax, NODE_IDENT; je .Lepin_ident
    cmp eax, NODE_CAST;  je .Lepin_cast
    cmp eax, NODE_UNARY; je .Lepin_unary
    cmp eax, NODE_BINARY; je .Lepin_bin
    jmp .Lepin_no_pop
.Lepin_ident:
    cmp dword ptr [r12 + NODE_OFF_FLAGS], 0; jne .Lepin_no_pop
    cmp dword ptr [r12 + NODE_OFF_SYM], ebx; je .Lepin_no_pop
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I64;  je .Lepin_yes
    cmp eax, TY_BOOL; je .Lepin_yes
    cmp eax, TY_I8;   jb .Lepin_no_pop
    cmp eax, TY_U64;  jbe .Lepin_yes
    jmp .Lepin_no_pop
.Lepin_cast:
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TY_I64; je 1f
    cmp eax, TY_I8;  jb .Lepin_no_pop
    cmp eax, TY_U64; ja .Lepin_no_pop
1:  mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 2f
    cmp eax, TY_I8;  jb .Lepin_no_pop
    cmp eax, TY_U64; ja .Lepin_no_pop
2:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    call cg_expr_pure_int_no_var
    jmp .Lepin_ret
.Lepin_unary:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I64;  je 1f
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I8;   jb .Lepin_no_pop
    cmp eax, TY_U64;  ja .Lepin_no_pop
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    call cg_expr_pure_int_no_var
    jmp .Lepin_ret
.Lepin_bin:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64;  je 1f
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I8;   jb .Lepin_no_pop
    cmp eax, TY_U64;  ja .Lepin_no_pop
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    call cg_expr_pure_int_no_var
    test eax, eax; jz .Lepin_ret
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, ebx
    call cg_expr_pure_int_no_var
    jmp .Lepin_ret
.Lepin_yes:
    mov eax, 1
    jmp .Lepin_ret
.Lepin_no_pop:
    xor eax, eax
.Lepin_ret:
    pop r12
    pop rbx
    ret
.Lepin_no:
    xor eax, eax
    ret

# cg_guard_vec_sum_loop(rdi=empty_exit_fixup) -> rax (new exit fixup)
# Sound guarded tail-hoist for:
#   for (const i of start..[=]end) { v[0] = expr; acc += v.sum(); }
# If v.len in [1..2^30] and every tail element v[1..v.len-1] fits in i32,
# tail_sum = sum(v[1..v.len-1]) is computed once before the loop (with AVX2/SSE2),
# and every v0 in [-2^62, 2^62-1] guarantees ZERO intermediate overflow in
# v0 + v[1] + ... + v[len-1], so v.sum() == v0 + tail_sum exactly.
# Any guard failure (len==0, wide tail element, or |v0| >= 2^62) falls through
# directly into the unmodified scalar loop (.Lfr_body) preserving exact trap order.
cg_guard_vec_sum_loop:
    push rbp
    mov rbp, rsp
    push rbx
    push r13
    push r14
    push r15
    sub rsp, 48
    # [rbp-40] = orig_r14, [rbp-48] = v_id, [rbp-56] = expr_idx,
    # [rbp-64] = acc_reg, [rbp-72] = s2_bin_ptr, [rbp-80] = need_v0_guard
    mov qword ptr [rbp - 40], rdi

    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lgvsl_no
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lgvsl_no
    cmp qword ptr [rip + cg_guard], 0; jne .Lgvsl_no
    cmp qword ptr [rip + cg_inl_active], 0; jne .Lgvsl_no
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lgvsl_no

    # Body must be a NODE_BLOCK with exactly 2 statements: s1, s2
    mov r10, qword ptr [rip + g_nodes]
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Lgvsl_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lgvsl_no
    mov r13, qword ptr [rax + NODE_OFF_A]   # s1 idx
    cmp r13, -1; je .Lgvsl_no
    shl r13, NODE_SHIFT; add r13, r10       # s1 ptr
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]
    cmp r14, -1; je .Lgvsl_no
    shl r14, NODE_SHIFT; add r14, r10       # s2 ptr
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Lgvsl_no

    # s1: `v[0] = expr` on Vec<i64>
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lgvsl_no
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lgvsl_no
    cmp dword ptr [r13 + NODE_OFF_AUX], TY_VEC_BASE + TY_I64; jne .Lgvsl_no
    mov ebx, dword ptr [r13 + NODE_OFF_SYM] # v_id
    cmp ebx, CG_MAX_VARS; jae .Lgvsl_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rbx], 0; jne .Lgvsl_no
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    mov eax, dword ptr [rcx + rbx * 4]
    and eax, ~VMETA_BYREF
    cmp eax, TY_VEC_BASE + TY_I64; jne .Lgvsl_no

    # Index of s1 must be constant 0
    mov rax, qword ptr [r13 + NODE_OFF_A]
    cmp rax, -1; je .Lgvsl_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lgvsl_no
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lgvsl_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lgvsl_no

    # s1 RHS must be pure integer scalar not referencing v_id
    mov rax, qword ptr [r13 + NODE_OFF_B]
    mov qword ptr [rbp - 48], rbx           # v_id
    mov qword ptr [rbp - 56], rax           # expr_idx
    mov rdi, rax
    mov esi, ebx
    call cg_expr_pure_int_no_var
    test eax, eax; jz .Lgvsl_no

    # s2: `acc = acc + v.sum()` (or `acc = v.sum() + acc`)
    mov r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lgvsl_no
    mov r15d, dword ptr [r14 + NODE_OFF_SYM] # acc_id
    cmp r15d, CG_MAX_VARS; jae .Lgvsl_no
    cmp r15d, dword ptr [r12 + NODE_OFF_SYM]; je .Lgvsl_no
    cmp r15d, ebx; je .Lgvsl_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r15], 0; jne .Lgvsl_no
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + r15 * 4], TY_I64; jne .Lgvsl_no
    mov edi, r15d
    call cg_get_var_loc
    cmp eax, 0; jl .Lgvsl_no
    mov qword ptr [rbp - 64], rax           # acc_reg

    mov r10, qword ptr [rip + g_nodes]
    mov rax, qword ptr [r14 + NODE_OFF_A]
    cmp rax, -1; je .Lgvsl_no
    shl rax, NODE_SHIFT; add rax, r10       # s2_bin_ptr
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lgvsl_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lgvsl_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lgvsl_no
    mov qword ptr [rbp - 72], rax

    mov r8, qword ptr [rax + NODE_OFF_A]
    mov r9, qword ptr [rax + NODE_OFF_B]
    cmp r8, -1; je .Lgvsl_no
    cmp r9, -1; je .Lgvsl_no
    shl r8, NODE_SHIFT; add r8, r10
    shl r9, NODE_SHIFT; add r9, r10
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; je 1f
    xchg r8, r9
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lgvsl_no
1:  cmp dword ptr [r8 + NODE_OFF_SYM], r15d; jne .Lgvsl_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_METHOD; jne .Lgvsl_no
    cmp dword ptr [r9 + NODE_OFF_SYM], BUILTIN_VEC_SUM; jne .Lgvsl_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Lgvsl_no
    mov rcx, qword ptr [r9 + NODE_OFF_A]
    cmp rcx, -1; je .Lgvsl_no
    shl rcx, NODE_SHIFT; add rcx, r10
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lgvsl_no
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne .Lgvsl_no

    # --- Pattern matched! Emit pre-loop guard + ultra-fast loop ---
    # Load v_ptr -> rdi, v_len -> rcx
    mov edi, ebx
    call cg_emit_vec_ptr_rsi                # rsi = &v
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lgvsl_pre]
    mov esi, .Lgvsl_pre_end - .Lgvsl_pre
    call emit_bytes
    # Patch HELPER_SUM_PREFIX call inside .Lgvsl_pre
    bts qword ptr [rip + g_used_helpers2], SUM_PREFIX_BIT
    lea edi, [r13 + .Lgvsl_pre_call - .Lgvsl_pre]
    mov esi, PATCH_HELPER
    mov edx, HELPER_SUM_PREFIX
    xor ecx, ecx
    call patch_add
    # Record fallback jump offsets (rel32) to patch to L_scalar_body:
    #   r14 = r13 + (.Lgvsl_fb1 - .Lgvsl_pre)
    #   r15 = r13 + (.Lgvsl_fb2 - .Lgvsl_pre)
    lea r14, [r13 + .Lgvsl_fb1 - .Lgvsl_pre]
    lea r15, [r13 + .Lgvsl_fb2 - .Lgvsl_pre]

    # Activate range loop facts for expr range check & codegen
    push qword ptr [rip + cg_fact_n]
    mov rdi, r12
    call cg_range_loop_facts

    # Check if expr is proven within [-2^62, 2^62 - 1]
    mov rdi, qword ptr [rbp - 56]
    call cg_expr_range                      # rax = lo, rdx = hi
    mov qword ptr [rbp - 80], 1             # default: need runtime v0 guard
    mov rcx, 0xC000000000000000             # -2^62
    cmp rax, rcx; jl 2f
    mov rcx, 0x3FFFFFFFFFFFFFFF             # 2^62 - 1
    cmp rdx, rcx; jg 2f
    mov qword ptr [rbp - 80], 0             # proven safe: zero v0 guard needed!
2:
    call cg_align_loop
    mov rbx, qword ptr [rip + g_code_len]   # hot_head

    # Evaluate v0 = expr -> rax (rsi=tail_sum, rdi=v_ptr untouched!)
    inc qword ptr [rip + cg_rdi_busy]
    mov rdi, qword ptr [rbp - 56]
    call cg_emit_expr
    dec qword ptr [rip + cg_rdi_busy]

    # Optional runtime guard: |v0| < 2^62  <==>  `mov rcx, rax; add rcx, rcx; jo L_scalar`
    mov r13, -1                             # optional mid-loop fallback fixup
    cmp qword ptr [rbp - 80], 0
    je 3f
    mov edi, 0xC18948; call emit_u24        # mov rcx, rax
    mov edi, 0xC90148; call emit_u24        # add rcx, rcx
    mov edi, 0x800F; call emit_u16          # jo rel32
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
3:
    # Save final v0 in rdx (0-cycle reg rename; written once after loop instead of 4M stores!)
    # and add tail_sum (rsi) -> exact v.sum()
    mov edi, 0xC28948; call emit_u24        # mov rdx, rax
    mov edi, 0xF00148; call emit_u24        # add rax, rsi
    # add acc_reg, rax; jo trap (at s2_bin_ptr)
    mov edi, 0x01
    mov esi, dword ptr [rbp - 64]
    xor edx, edx
    call emit_rex_op_rm
    mov rdi, qword ptr [rbp - 72]
    call cg_set_loc
    mov edi, 0x71
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap

    # Step `i` += 1 and loop back to hot_head (rbx)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0; jl 4f
    mov edi, eax
    mov esi, 1
    call emit_add_reg_imm
    jmp 5f
4:  push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0x85; call emit_u8
    pop rdi; call emit_u32
    mov edi, 0x01; call emit_u8
5:  mov rdi, r12
    call cg_emit_range_cmp
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    mov edi, 0xC                            # jl
    jz 6f
    mov edi, 0xE                            # jle
6:  mov rsi, rbx
    call cg_emit_jcc_back

    # Store final v[0] = rdx once on normal loop exit!
    mov edi, 0x178948; call emit_u24        # mov [rdi], rdx

    # Undo loop facts before emitting exit jump & patching fallbacks
    pop rdi
    call cg_fact_undo

    # L_done_jmp: patch orig empty-loop guard here, then emit `jmp .Lcs_loop_exit`
    mov rdi, qword ptr [rbp - 40]
    call cg_patch_guard
    mov edi, 0xE9; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]   # new_r14 -> patched at .Lcs_loop_exit
    xor edi, edi; call emit_u32

    # L_scalar_body: patch all fallback jumps to here (.Lfr_body immediately follows!)
    mov rdi, r14; call cg_patch_guard
    mov rdi, r15; call cg_patch_guard
    cmp r13, -1; je 7f
    mov rdi, r13; call cg_patch_guard
7:  mov rax, rbx
    jmp .Lgvsl_ret

.Lgvsl_no:
    mov rax, qword ptr [rbp - 40]
.Lgvsl_ret:
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop rbx
    leave
    ret

.Lgvsl_pre:
    mov rcx, qword ptr [rsi + 8]
    mov rdi, qword ptr [rsi]
    dec rcx
    cmp rcx, 0x3FFFFFFF
    .byte 0x0F, 0x87
.Lgvsl_fb1:
    .long 0                                 # ja L_scalar_body
    xor eax, eax
    test rcx, rcx
    jz 4f
    push rdi
    lea rsi, [rdi + 8]
    cmp rcx, 64
    jb 1f
    mov edx, 0x80000000
    .byte 0xE8
.Lgvsl_pre_call:
    .long 0                                 # call HELPER_SUM_PREFIX
    cmp rcx, 64
    jae 3f
    test rcx, rcx
    jz 2f
1:  mov rdx, qword ptr [rsi]
    movsxd rdi, edx
    cmp rdx, rdi
    jne 3f
    add rax, rdx
    add rsi, 8
    dec rcx
    jnz 1b
2:  pop rdi
    jmp 4f
3:  pop rdi
    .byte 0xE9
.Lgvsl_fb2:
    .long 0                                 # jmp L_scalar_body
4:  mov rsi, rax                            # rsi = tail_sum, rdi = v_ptr
.Lgvsl_pre_end:

# Emit rax += sum(rsi[0..rcx]) for i64 or u64 (edi). Test each addition
# in source order so cancellation cannot hide a prefix overflow.
cg_emit_vec_sum64:
    push r13
    push r14
    push r15
    mov r13d, edi
    lea rdi, [rip + .Lvs64_chk4]; mov esi, .Lvs64_chk4_end - .Lvs64_chk4; call emit_bytes
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32             # jb .Lvs64_tail
    call cg_align_loop
    mov r14, qword ptr [rip + g_code_len]   # .Lvs64_loop4
    lea rdi, [rip + .Lvs64_u0]; mov esi, .Lvs64_u1 - .Lvs64_u0; call emit_bytes
    mov edi, r13d; xor esi, esi; call cg_emit_arith_check
    lea rdi, [rip + .Lvs64_u1]; mov esi, .Lvs64_u2 - .Lvs64_u1; call emit_bytes
    mov edi, r13d; xor esi, esi; call cg_emit_arith_check
    lea rdi, [rip + .Lvs64_u2]; mov esi, .Lvs64_u3 - .Lvs64_u2; call emit_bytes
    mov edi, r13d; xor esi, esi; call cg_emit_arith_check
    lea rdi, [rip + .Lvs64_u3]; mov esi, .Lvs64_step - .Lvs64_u3; call emit_bytes
    mov edi, r13d; xor esi, esi; call cg_emit_arith_check
    lea rdi, [rip + .Lvs64_step]; mov esi, .Lvs64_step_end - .Lvs64_step; call emit_bytes
    mov edi, 3; mov rsi, r14; call cg_emit_jcc_back # jae .Lvs64_loop4
    # Patch jb -> .Lvs64_tail
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r15 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax
    lea rdi, [rip + .Lvs_tz]; mov esi, .Lvs_tz_end - .Lvs_tz; call emit_bytes
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32             # jz .Lvs_done
    mov r14, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lvs_add64]; mov esi, .Lvs_add32 - .Lvs_add64; call emit_bytes
    mov edi, r13d; xor esi, esi; call cg_emit_arith_check
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 5; mov rsi, r14; call cg_emit_jcc_back
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r15 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax
    pop r15
    pop r14
    pop r13
    ret

.Lvs_init:
    mov rcx, qword ptr [rsi + 8]
    mov rsi, qword ptr [rsi]
.Lvs_add64:
    add rsi, 8
    add rax, qword ptr [rsi - 8]
.Lvs_add32:
    movsxd rdx, dword ptr [rsi]
    add rsi, 4
    add rax, rdx
.Lvs_end:
.Lvs64_chk4:
    cmp rcx, 4
    .byte 0x0F, 0x82                        # jb .Lvs64_tail (rel32 follows)
.Lvs64_chk4_end:
.Lvs64_u0:
    add rax, qword ptr [rsi]
.Lvs64_u1:
    add rax, qword ptr [rsi + 8]
.Lvs64_u2:
    add rax, qword ptr [rsi + 16]
.Lvs64_u3:
    add rax, qword ptr [rsi + 24]
.Lvs64_step:
    add rsi, 32
    sub rcx, 4
    cmp rcx, 4
.Lvs64_step_end:
.Lvs_tz:
    test rcx, rcx
    .byte 0x0F, 0x84                        # jz .Lvs_done (rel32 follows)
.Lvs_tz_end:

# The i32 loops and checked i64/u64 sums share a cached feature flag.
# The caller patches the first lea to cg_avx2_bss_off.
.macro X64_CHECK_AVX2 fallback
    lea rdi, [rip + 0]                      # patched -> cg_avx2_bss_off
    cmp byte ptr [rdi], 2
    je 3f
    cmp byte ptr [rdi], 1
    je \fallback
    # One-time CPUID + XGETBV probe (preserves rax, rbx, rcx, rdx, rsi, rdi)
    push rax
    push rbx
    push rcx
    push rdx
    xor eax, eax
    cpuid
    cmp eax, 7
    jb 1f
    mov eax, 1
    cpuid
    and ecx, 0x18000000
    cmp ecx, 0x18000000
    jne 1f
    xor ecx, ecx
    xgetbv
    and eax, 6
    cmp eax, 6
    jne 1f
    mov eax, 7
    xor ecx, ecx
    cpuid
    test ebx, 0x20
    jz 1f
    mov byte ptr [rdi], 2
    jmp 2f
1:  mov byte ptr [rdi], 1
2:  pop rdx
    pop rcx
    pop rbx
    pop rax
    cmp byte ptr [rdi], 2
    jne \fallback
3:
.endm

.Lsum_header:
    mov rcx, qword ptr [rax + 8]
    mov rsi, qword ptr [rax]
.Lsum_header_end:

# Share one overflow trap at the call site. Each failing add branches
# directly to the final jo/jc with its flags intact. A zero-length tail
# exits via test, which clears OF and CF. Otherwise the final add sets them.
.macro X64_SUM name, trap, bias
.Lsum_\name:
    cmp rcx, 127
    ja 7f
    cmp rcx, 4
    jne 3f
    mov rax, qword ptr [rsi]
    add rax, qword ptr [rsi + 8]
    \trap 9f
    add rax, qword ptr [rsi + 16]
    \trap 9f
    add rax, qword ptr [rsi + 24]
    jmp 9f
3:  xor eax, eax
4:  cmp rcx, 4
    jb 2f
1:
    .irp offset, 0, 8, 16, 24
    add rax, qword ptr [rsi + \offset]
    \trap 9f
    .endr
    add rsi, 32
    sub rcx, 4
    cmp rcx, 4
    jae 1b
2:  test ecx, ecx
    jz 9f
    # Enter the last one to three additions at the first remaining element.
    lea rsi, [rsi + rcx * 8]
    cmp ecx, 2
    jb 6f
    je 5f
    add rax, qword ptr [rsi - 24]
    \trap 9f
5:  add rax, qword ptr [rsi - 16]
    \trap 9f
6:  add rax, qword ptr [rsi - 8]
    jmp 9f
7:  xor eax, eax
    mov edx, \bias
    .byte 0xe8
.Lsum_call_\name:
    .long 0
    jmp 4b
9:
.endm
    X64_SUM signed, jo, 0x80000000
    X64_SUM unsigned, jc, 0
.Lsum_end:

# This helper requires a zero initial sum and at least 128 elements.
# At most 2^30 inputs of 32 bits bound
# every signed prefix to [-2^61, 2^61) and unsigned prefix to [0, 2^62).
# Adding 2^31 maps signed 32-bit values to [0, 2^32). Unsigned uses 0.
# On return rax holds the accepted sum and rsi/rcx the untouched suffix,
# including the first unproven block. The caller checks that suffix in
# order so overflow still points to the original source location.
.Lsum_prefix:
    cmp rcx, 0x40000000
    jbe 1f
    ret
1:
.Lsum_avx2_bss:
    X64_CHECK_AVX2 .Lsum_sse
    vmovd xmm0, edx
    vpbroadcastq ymm0, xmm0
    vpcmpeqd ymm5, ymm5, ymm5
    vpsllq ymm5, ymm5, 32
    vpxor ymm4, ymm4, ymm4
2:  xor edi, edi
    vpxor ymm1, ymm1, ymm1
    vpxor ymm2, ymm2, ymm2
1:
    .irp offset, 0, 32, 64, 96
    vmovdqu ymm3, ymmword ptr [rsi + rdi * 8 + \offset]
    vpaddq ymm1, ymm1, ymm3
    vpaddq ymm3, ymm3, ymm0
    vpor ymm2, ymm2, ymm3
    .endr
    add edi, 16
    cmp edi, 64
    jb 1b
    vptest ymm2, ymm5
    jnz 3f
    vpaddq ymm4, ymm4, ymm1
    add rsi, 512
    sub rcx, 64
    cmp rcx, 64
    jae 2b
3:  vextracti128 xmm3, ymm4, 1
    vpaddq xmm4, xmm4, xmm3
    vpshufd xmm3, xmm4, 0xee
    vpaddq xmm4, xmm4, xmm3
    vmovq rax, xmm4
    vzeroupper
    ret

.Lsum_sse:
    movq xmm0, rdx
    punpcklqdq xmm0, xmm0
    pxor xmm4, xmm4
2:  xor edi, edi
    pxor xmm1, xmm1
    pxor xmm2, xmm2
1:
    .irp offset, 0, 16, 32, 48
    movdqu xmm3, xmmword ptr [rsi + rdi * 8 + \offset]
    paddq xmm1, xmm3
    paddq xmm3, xmm0
    por xmm2, xmm3
    .endr
    add edi, 8
    cmp edi, 64
    jb 1b
    pshufd xmm3, xmm2, 0xdd                 # high dwords of both lanes
    movq rdx, xmm3
    test rdx, rdx
    jnz 3f
    paddq xmm4, xmm1
    add rsi, 512
    sub rcx, 64
    cmp rcx, 64
    jae 2b
3:  pshufd xmm3, xmm4, 0xee
    paddq xmm4, xmm3
    movq rax, xmm4
    ret
.Lsum_prefix_end:

.Lvs32_avx2:
    cmp rcx, 16
    jb .Lvs32_avx2_end
    cmp rcx, 0x40000000
    ja .Lvs32_avx2_end
    mov rdx, rax
    sar rdx, 62
    inc rdx
    cmp rdx, 1
    ja .Lvs32_avx2_end
.Lvs32_avx2_bss:
    X64_CHECK_AVX2 .Lvs32_avx2_end
    vpxor ymm0, ymm0, ymm0
    vpxor ymm1, ymm1, ymm1
    vpxor ymm2, ymm2, ymm2
    vpxor ymm3, ymm3, ymm3
4:  vpmovsxdq ymm4, xmmword ptr [rsi]
    vpmovsxdq ymm5, xmmword ptr [rsi + 16]
    vpmovsxdq ymm6, xmmword ptr [rsi + 32]
    vpmovsxdq ymm7, xmmword ptr [rsi + 48]
    vpaddq ymm0, ymm0, ymm4
    vpaddq ymm1, ymm1, ymm5
    vpaddq ymm2, ymm2, ymm6
    vpaddq ymm3, ymm3, ymm7
    add rsi, 64
    sub rcx, 16
    cmp rcx, 16
    jae 4b
    vpaddq ymm0, ymm0, ymm1
    vpaddq ymm2, ymm2, ymm3
    vpaddq ymm0, ymm0, ymm2
    vextracti128 xmm1, ymm0, 1
    vpaddq xmm0, xmm0, xmm1
    vpshufd xmm1, xmm0, 0xEE
    vpaddq xmm0, xmm0, xmm1
    vmovq rdx, xmm0
    add rax, rdx
    vzeroupper
.Lvs32_avx2_end:
.Lvs32_sse:
    cmp rcx, 8
    jb .Lvs32_sse_end
    cmp rcx, 0x40000000
    ja .Lvs32_sse_end
    mov rdx, rax
    sar rdx, 62
    inc rdx
    cmp rdx, 1
    ja .Lvs32_sse_end
    pxor xmm3, xmm3
    pxor xmm4, xmm4
1:  movdqu xmm0, xmmword ptr [rsi]
    movdqa xmm1, xmm0
    psrad xmm1, 31
    movdqa xmm2, xmm0
    punpckldq xmm0, xmm1
    punpckhdq xmm2, xmm1
    paddq xmm3, xmm0
    paddq xmm4, xmm2
    add rsi, 16
    sub rcx, 4
    cmp rcx, 4
    jae 1b
    paddq xmm3, xmm4
    movdqa xmm0, xmm3
    psrldq xmm0, 8
    paddq xmm3, xmm0
    movq rdx, xmm3
    add rax, rdx
.Lvs32_sse_end:

# After the range guard, carry a local vector's header in rdi and its
# length in rsi when the entire body is one push of a scalar expression.
# cg_spec_ok allows only expressions that preserve both registers, as for
# conditional moves. In particular the item cannot observe the length.
# Return one after emitting the loop, zero to use the ordinary body.
cg_try_vec_append:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lva_no
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lva_no
    mov rdx, qword ptr [rip + g_nodes]
    mov rax, qword ptr [r12 + NODE_OFF_C]
    shl rax, NODE_SHIFT; add rax, rdx
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lva_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lva_no
    shl rax, NODE_SHIFT; add rax, rdx
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Lva_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_EXPR_STMT; jne .Lva_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, rdx
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_METHOD; jne .Lva_no
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_VEC_PUSH; jne .Lva_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, rdx
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lva_no
    mov ecx, dword ptr [rcx + NODE_OFF_SYM]
    cmp ecx, CG_MAX_VARS; jae .Lva_no
    mov r8, qword ptr [rip + cg_var_addr]
    cmp byte ptr [r8 + rcx], 0; jne .Lva_no
    mov r8, qword ptr [rip + cg_cur_vmeta]
    test dword ptr [r8 + rcx * 4], VMETA_BYREF; jnz .Lva_no
    push rbx
    push r13
    push r14
    mov rbx, rax
    mov r13d, ecx
    mov edi, dword ptr [rbx + NODE_OFF_AUX]
    call ty_is_int
    test eax, eax; jz .Lva_reject
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CAST; jne 1f
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lva_reject
    # The width-specific store already truncates an i64 to the element type.
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, dword ptr [rbx + NODE_OFF_AUX]; jne .Lva_reject
    mov rdi, qword ptr [rax + NODE_OFF_A]
1:  mov r14, rdi
    mov qword ptr [rip + cg_spec_budget], 12
    call cg_spec_ok
    test eax, eax; jz .Lva_reject

    mov edi, r13d; call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp
    mov edi, 0x08778B48; call emit_u32      # mov rsi, [rdi + 8]
    call cg_try_vec_sequence
    push rax
    push qword ptr [rip + cg_fact_n]
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, r12; call cg_range_loop_facts
    inc qword ptr [rip + cg_rdi_busy]
    mov rdi, r14; call cg_emit_expr
    dec qword ptr [rip + cg_rdi_busy]
    mov rdi, qword ptr [rsp]; call cg_fact_undo
    mov eax, dword ptr [rbx + NODE_OFF_AUX]
    lea rcx, [rip + g_ty_size]
    movzx ebx, byte ptr [rcx + rax]
    lea rdi, [rip + .Lva_check]; mov esi, .Lva_ready - .Lva_check; call emit_bytes
    mov r14, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lva_ready]; mov esi, .Lva_store - .Lva_ready; call emit_bytes
    bsf eax, ebx
    lea rdi, [rip + .Lva_store]
    lea rdi, [rdi + rax * 4]
    mov esi, 3
    and eax, 1; add esi, eax
    call emit_bytes
    mov edi, 0x48; call emit_u8
    mov edi, 0xFF; call emit_u8
    mov edi, 0xC6; call emit_u8             # inc rsi
    call .Lfr_step
    lea rdi, [rip + .Lva_publish]; mov esi, .Lva_grow - .Lva_publish; call emit_bytes
    # Only the store, step and exit separate the short branch from growth.
    mov rax, qword ptr [rip + g_code_len]
    mov r13, rax                            # start of the cold path
    sub rax, r14
    mov rdx, qword ptr [rip + g_code_buf]
    mov byte ptr [rdx + r14 - 1], al
    lea rdi, [rip + .Lva_grow]; mov esi, .Lva_size - .Lva_grow; call emit_bytes
    mov edi, ebx; call emit_u32
    # One push per iteration and an immutable counter. On the first
    # allocation reserve the literal trip count. Evaluate the first item
    # before growing and keep ordinary doubling for nonempty vectors.
    cmp qword ptr [rip + g_target], TARGET_X86_64; jne .Lva_call
    mov rdx, qword ptr [rip + g_nodes]
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, rdx
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lva_call
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, rdx
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lva_call
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    sub rcx, qword ptr [rax + NODE_OFF_A]; jo .Lva_call
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    and eax, 1
    add rcx, rax; jo .Lva_call
    cmp rcx, 4194304; ja .Lva_call
    mov eax, ebx
    imul rax, rcx
    cmp eax, 4096; jb .Lva_call
    cmp eax, 4194304; ja .Lva_call
    push rcx
    lea rdi, [rip + .Lva_hint]; mov esi, .Lva_hint_count - .Lva_hint; call emit_bytes
    pop rdi; call emit_u32
    mov rdx, qword ptr [rip + g_code_buf]
    add byte ptr [rdx + r13 - 1], .Lva_hint_end - .Lva_hint
.Lva_call:
    mov edi, HELPER_VEC_GROW; xor esi, esi; call emit_call_helper
    lea rdi, [rip + .Lva_reload]; mov esi, .Lva_restart - .Lva_reload; call emit_bytes
    lea rdi, [r14 - 4]
    sub rdi, qword ptr [rip + g_code_len]
    call emit_u32
    add rsp, 8
    pop rdi
    test rdi, rdi; jz 1f
    call cg_patch_guard
1:  mov eax, 1
    pop r14
    pop r13
    pop rbx
    ret
.Lva_reject:
    pop r14
    pop r13
    pop rbx
.Lva_no:
    xor eax, eax
    ret
.Lva_hint:
    cmp rsi, 1
    jne .Lva_hint_end
    .byte 0xBE                              # mov esi, count
.Lva_hint_count:
    .long 0
.Lva_hint_end:
.Lva_check:
    cmp rsi, qword ptr [rdi + 16]
    .byte 0x73, 0                           # jae grow
.Lva_ready:
    mov rdx, qword ptr [rdi]
.Lva_store:                                 # 4-byte slots indexed by log2(element size)
    mov byte ptr [rdx + rsi], al
    nop
    mov word ptr [rdx + rsi * 2], ax
    mov dword ptr [rdx + rsi * 4], eax
    nop
    mov qword ptr [rdx + rsi * 8], rax
.Lva_publish:
    mov qword ptr [rdi + 8], rsi
    jmp .Lva_done
.Lva_grow:
    mov qword ptr [rdi + 8], rsi           # publish length before a possible relocation
    push rdi
    push rax
    inc rsi
    .byte 0xBA                              # mov edx, element size
.Lva_size:
    .long 0
    .byte 0xE8
    .long 0
.Lva_reload:
    pop rax
    pop rdi
    mov rsi, qword ptr [rdi + 8]
    .byte 0xE9                              # jmp ready
.Lva_restart:
    .long 0
.Lva_done:

# For a fresh local Vec<i64>, fill a consecutive sequence two elements
# at a time. r12 is the range, rbx the push, r14 the value expression.
# Generated code enters with rdi = &vec, rsi = len. Return an exit fixup.
cg_try_vec_sequence:
    sub rsp, 24                             # exit patch, mask, count
    cmp qword ptr [rip + cg_inl_active], 0; jne .Lvas_no
    cmp qword ptr [rip + g_target], TARGET_X86_64; jne .Lvas_no
    cmp dword ptr [rbx + NODE_OFF_AUX], TY_I64; jne .Lvas_no
    mov rdx, qword ptr [rip + g_nodes]
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, rdx
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lvas_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lvas_no
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    call cg_fold_literal; jc .Lvas_no
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    and eax, 1
    add rcx, rax
    cmp rcx, 512; jb .Lvas_no
    cmp rcx, 524288; ja .Lvas_no
    test cl, 1; jnz .Lvas_no
    mov r8d, ecx                           # count
    mov r9d, -1                            # optional mask
    mov rax, r14
    shl rax, NODE_SHIFT; add rax, rdx
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lvas_value
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_AMP; jne .Lvas_value
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lvas_no
    mov rcx, qword ptr [rax + NODE_OFF_B]
    call cg_fold_literal; jc .Lvas_no
    mov r9d, ecx
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, rdx
.Lvas_value:
    mov edi, -1                            # optional offset variable
    mov esi, dword ptr [r12 + NODE_OFF_SYM]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; je .Lvas_counter
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lvas_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lvas_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lvas_no
    mov rcx, qword ptr [rax + NODE_OFF_B]
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, rdx
    shl rcx, NODE_SHIFT; add rcx, rdx
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lvas_no
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lvas_no
    cmp dword ptr [rcx + NODE_OFF_SYM], esi; jne 1f
    xchg rax, rcx
1:  cmp dword ptr [rcx + NODE_OFF_TYPE], TY_I64; jne .Lvas_no
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    cmp edi, esi; je .Lvas_no
    cmp edi, CG_MAX_VARS; jae .Lvas_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rdi], 0; jne .Lvas_no
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    test dword ptr [rcx + rdi * 4], VMETA_BYREF; jnz .Lvas_no
.Lvas_counter:
    cmp dword ptr [rax + NODE_OFF_SYM], esi; jne .Lvas_no
    mov dword ptr [rsp + 16], r8d
    mov dword ptr [rsp + 8], r9d
    cmp edi, -1; je 1f
    call cg_load_var_rax
    jmp 2f
1:  xor edi, edi; xor esi, esi; call emit_mov_hw_imm
2:  mov rax, qword ptr [rip + g_code_len]
    add rax, .Lvas_exit - .Lvas_begin
    mov qword ptr [rsp], rax                # rel32 to patch after the scalar loop
    lea rdi, [rip + .Lvas_begin]; mov esi, .Lvas_count - .Lvas_begin; call emit_bytes
    mov edi, dword ptr [rsp + 16]; call emit_u32
    lea rdi, [rip + .Lvas_limit]; mov esi, .Lvas_call - .Lvas_limit; call emit_bytes
    mov edi, HELPER_VEC_GROW; xor esi, esi; call emit_call_helper
    mov edi, 0xB9; call emit_u8             # mov ecx, count
    mov edi, dword ptr [rsp + 16]; call emit_u32
    lea rdi, [rip + .Lvas_init]; mov esi, .Lvas_mask - .Lvas_init; call emit_bytes
    mov edi, dword ptr [rsp + 8]; call emit_u32
    lea rdi, [rip + .Lvas_fill]; mov esi, .Lvas_slow - .Lvas_fill; call emit_bytes
    pop rax
    add rsp, 16
    ret
.Lvas_no:
    add rsp, 24
    xor eax, eax
    ret
.Lvas_begin:
    cmp qword ptr [rdi + 16], 0             # preserve ordinary growth after clear
    jnz .Lvas_slow
    .byte 0xBA                              # mov edx, count
.Lvas_count:
    .long 0
.Lvas_limit:
    # As the counter only increases from zero, the last sum proves the
    # whole range. On overflow use the original per-item checked path.
    lea ecx, [rdx - 1]
    add rcx, rax
    jo .Lvas_slow
    mov esi, edx
    push rdi
    push rax
    mov edx, 8
.Lvas_call:
    .byte 0xE8
    .long 0
    .byte 0xB9
    .long 0
.Lvas_init:
    pop rax
    pop rdi
    mov qword ptr [rdi + 8], rcx
    mov rdx, qword ptr [rdi]
    shr ecx, 1
    movq xmm0, rax
    inc rax
    movq xmm1, rax
    punpcklqdq xmm0, xmm1
    pcmpeqd xmm1, xmm1
    psrlq xmm1, 63
    paddq xmm1, xmm1
    .byte 0x48, 0xC7, 0xC0                  # mov rax, sign-extended mask
.Lvas_mask:
    .long 0
.Lvas_fill:
    movq xmm2, rax
    punpcklqdq xmm2, xmm2
.Lvas_loop:
    movdqa xmm3, xmm0
    paddq xmm0, xmm1
    pand xmm3, xmm2
    movdqu xmmword ptr [rdx], xmm3
    add rdx, 16
    dec ecx
    jnz .Lvas_loop
    .byte 0xE9
.Lvas_exit:
    .long 0
.Lvas_slow:

# r12 = range after the empty-loop guard, rdi = exit patch chain. Return
# the updated chain in rax. Leave the ordinary loop as a checked fallback.
# Match `dst[off + i] = s[i]` or `if (src[off + i] != s[i]) { return false; }`
# as the entire body of a range over 0..s.len().
cg_guard_str_bytes:
    push rbx
    mov rbx, rdi
    mov r9d, dword ptr [r12 + NODE_OFF_SYM]
    cmp r9d, CG_MAX_VARS; jae .Lscpy_no
    mov rcx, qword ptr [rip + cg_str_range]
    mov r8d, dword ptr [rcx + r9 * 4]
    dec r8d
    cmp r8d, CG_MAX_VARS; jae .Lscpy_no
    # Use the same stable string and private counter proof as s[i].
    cmp qword ptr [rip + cg_str_may_change], 0; jne .Lscpy_no
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lscpy_no
    cmp qword ptr [rip + cg_guard], 0; jne .Lscpy_no
    cmp qword ptr [rip + cg_inl_active], 0; jne .Lscpy_no
    cmp dword ptr [rip + cg_str_cache_off], 0; je .Lscpy_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r9], 0; jne .Lscpy_no
    mov r10, qword ptr [rip + g_nodes]
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, r10
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lscpy_no
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LEN; jne .Lscpy_no
    mov rax, qword ptr [r12 + NODE_OFF_C]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lscpy_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lscpy_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Lscpy_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IF; je .Lscpy_if
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lscpy_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lscpy_no
    cmp byte ptr [rax + NODE_OFF_AUX], TY_MSLICE_BASE + TY_U8; jne .Lscpy_no
    xor edi, edi
    mov rdx, qword ptr [rax + NODE_OFF_B]
    jmp .Lscpy_operands
.Lscpy_if:
    cmp qword ptr [rax + NODE_OFF_C], -1; jne .Lscpy_no
    mov rdx, qword ptr [rax + NODE_OFF_B]
    shl rdx, NODE_SHIFT; add rdx, r10
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BLOCK; jne .Lscpy_no
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, -1; je .Lscpy_no
    shl rdx, NODE_SHIFT; add rdx, r10
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1; jne .Lscpy_no
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_RETURN; jne .Lscpy_no
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, -1; je .Lscpy_no
    shl rdx, NODE_SHIFT; add rdx, r10
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BOOL; jne .Lscpy_no
    cmp qword ptr [rdx + NODE_OFF_A], 0; jne .Lscpy_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lscpy_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_NEQ; jne .Lscpy_no
    mov rdx, qword ptr [rax + NODE_OFF_B]
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX; jne .Lscpy_no
    cmp byte ptr [rax + NODE_OFF_AUX], TY_SLICE_BASE + TY_U8; jne .Lscpy_no
    mov edi, 1
.Lscpy_operands:
    mov r11d, dword ptr [rax + NODE_OFF_SYM]
    shl rdx, NODE_SHIFT; add rdx, r10
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INDEX; jne .Lscpy_no
    cmp dword ptr [rdx + NODE_OFF_AUX], TY_STR; jne .Lscpy_no
    cmp dword ptr [rdx + NODE_OFF_SYM], r8d; jne .Lscpy_no
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    shl rdx, NODE_SHIFT; add rdx, r10
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lscpy_no
    cmp dword ptr [rdx + NODE_OFF_SYM], r9d; jne .Lscpy_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lscpy_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lscpy_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lscpy_no
    mov rdx, qword ptr [rax + NODE_OFF_B]
    shl rdx, NODE_SHIFT; add rdx, r10
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lscpy_no
    cmp dword ptr [rdx + NODE_OFF_SYM], r9d; jne .Lscpy_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lscpy_no
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_I64; jne .Lscpy_no
    mov eax, dword ptr [rax + NODE_OFF_SYM]
    cmp eax, r9d; je .Lscpy_no

    # Require five stable register operands. Scratch registers are outside
    # the allocation pool, so the scalar fallback retains its initial state.
    sub rsp, 32
    mov dword ptr [rsp], eax                # offset
    mov eax, dword ptr [r12 + NODE_OFF_D + 4]
    mov dword ptr [rsp + 4], eax            # evaluated end
    lea eax, [r11 + 1]
    mov dword ptr [rsp + 8], eax            # capacity
    mov dword ptr [rsp + 12], r8d           # source
    mov dword ptr [rsp + 16], r11d          # slice base
    mov dword ptr [rsp + 20], edi           # 0 copy, 1 compare
    mov rdx, qword ptr [rip + cg_var_loc]
    xor edi, edi
.Lscpy_loc:
    mov eax, dword ptr [rsp + rdi * 4]
    cmp eax, CG_MAX_VARS; jae .Lscpy_skip
    cmp byte ptr [rcx + rax], 0; jne .Lscpy_skip
    mov eax, dword ptr [rdx + rax * 4]
    test eax, eax; js .Lscpy_skip
    mov dword ptr [rsp + rdi * 4], eax
    inc edi
    cmp edi, 5; jb .Lscpy_loc
    mov qword ptr [rsp + 24], rbx
    xor ebx, ebx
.Lscpy_mov:
    mov edi, 0x8B
    mov esi, dword ptr [rsp + rbx * 4]
    lea rdx, [rip + .Lscpy_regs]
    movzx edx, byte ptr [rdx + rbx]
    call emit_rex_op_rm
    inc ebx
    cmp ebx, 5; jb .Lscpy_mov
    cmp dword ptr [rsp + 20], 0
    jne .Lscpy_compare
    lea rdi, [rip + .Lscpy_code]
    mov esi, .Lscpy_exit - .Lscpy_code
    jmp .Lscpy_emit
.Lscpy_compare:
    lea rdi, [rip + .Lseq_code]
    mov esi, .Lseq_exit - .Lseq_code
.Lscpy_emit:
    call emit_bytes
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rsp + 24]
    call emit_u32                          # chain jump with the empty-loop exit
.Lscpy_skip:
    add rsp, 32
.Lscpy_no:
    mov rax, rbx
    pop rbx
    ret

.Lscpy_regs: .byte 0, 1, 2, 6, 7
.Lscpy_code:
    # Do not pre-trap. A short slice still receives every valid prefix byte.
    test rax, rax
    js .Lscpy_scalar
    add rdi, rax
    add rax, rcx
    jo .Lscpy_scalar
    cmp rax, rdx
    jg .Lscpy_scalar
    # Preserve forward byte order on overlap, including the source NUL.
    lea rdx, [rsi + rcx]
    cmp rdi, rdx
    ja .Lscpy_copy
    lea rdx, [rdi + rcx]
    cmp rsi, rdx
    jb .Lscpy_scalar
.Lscpy_copy:
    # Two bounded loads cover short strings even on an unaligned page end.
    cmp rcx, 16
    ja .Lscpy_rep
    cmp rcx, 8
    jb .Lscpy_small
    mov rax, qword ptr [rsi]
    mov rdx, qword ptr [rsi + rcx - 8]
    mov qword ptr [rdi], rax
    mov qword ptr [rdi + rcx - 8], rdx
    jmp .Lscpy_done
.Lscpy_small:
    cmp ecx, 4
    jb .Lscpy_rep
    mov eax, dword ptr [rsi]
    mov edx, dword ptr [rsi + rcx - 4]
    mov dword ptr [rdi], eax
    mov dword ptr [rdi + rcx - 4], edx
    jmp .Lscpy_done
.Lscpy_rep:
    rep movsb
.Lscpy_done:
    .byte 0xE9
.Lscpy_exit:
    .long 0
.Lscpy_scalar:

.Lseq_code:
    # Skip the loop only for complete equality. On any failed guard or
    # mismatch the scalar loop handles early returns and the first trap.
    test rax, rax
    js .Lseq_scalar
    add rdi, rax
    add rax, rcx
    jo .Lseq_scalar
    cmp rax, rdx
    jg .Lseq_scalar
    cmp rcx, 8
    jb .Lseq_small
    # Read complete words, then a possibly overlapping word ending
    # exactly at the boundary. Neither input needs readable padding.
    sub rcx, 8
    xor edx, edx
.Lseq_loop:
    mov rax, qword ptr [rsi + rdx]
    cmp rax, qword ptr [rdi + rdx]
    jne .Lseq_scalar
    add rdx, 8
    cmp rdx, rcx
    jb .Lseq_loop
    mov rax, qword ptr [rsi + rcx]
    cmp rax, qword ptr [rdi + rcx]
    jne .Lseq_scalar
    jmp .Lseq_done
.Lseq_small:
    cmp ecx, 4
    jb .Lseq_scalar
    mov eax, dword ptr [rsi]
    cmp eax, dword ptr [rdi]
    jne .Lseq_scalar
    mov eax, dword ptr [rsi + rcx - 4]
    cmp eax, dword ptr [rdi + rcx - 4]
    jne .Lseq_scalar
.Lseq_done:
    .byte 0xE9
.Lseq_exit:
    .long 0
.Lseq_scalar:

# r12 = range node, BEFORE .Lfr_end_done, for `for (const i of 0..s.len())`.
# Matches wrapping multiplicative byte hash loops (e.g. FNV-1a), with optional
# inline ASCII range fold `if (c >= lo && c <= hi) { c += delta; }`.
# Uses a single pass over the C string (zero separate strlen scan!): peels up to
# 8-byte alignment checking NUL, then tests 8 bytes for NUL in parallel with an
# 8x unrolled hoisted-multiplier loop.
cg_try_str_byte_hash:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lsbh_no
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lsbh_no
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lsbh_no
    cmp qword ptr [rip + cg_guard], 0; jne .Lsbh_no
    cmp qword ptr [rip + cg_inl_active], 0; jne .Lsbh_no
    cmp dword ptr [rip + cg_str_cache_off], 0; je .Lsbh_no
    mov r10, qword ptr [rip + g_nodes]
    # start == 0
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lsbh_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lsbh_no
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lsbh_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lsbh_no
    # end == s.len() and cg_str_range[iv] == s + 1
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lsbh_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LEN; jne .Lsbh_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Lsbh_no
    mov r8d, dword ptr [rax + NODE_OFF_SYM] # s_sym
    mov r9d, dword ptr [r12 + NODE_OFF_SYM] # iv_sym
    cmp r8d, CG_MAX_VARS; jae .Lsbh_no
    cmp r9d, CG_MAX_VARS; jae .Lsbh_no
    mov rcx, qword ptr [rip + cg_str_range]
    mov eax, dword ptr [rcx + r9 * 4]
    dec eax
    cmp eax, r8d; jne .Lsbh_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r8], 0; jne .Lsbh_no
    cmp byte ptr [rcx + r9], 0; jne .Lsbh_no

    push rbx
    push r13
    push r14
    push r15
    sub rsp, 64
    # [rsp+0]  = s_sym (u32), [rsp+4]  = iv_sym (u32)
    # [rsp+8]  = h_sym (u32), [rsp+12] = mode (0=plain, 1=fold)
    # [rsp+16] = comb_op (0=xor, 1=add), [rsp+20] = lo (u32)
    # [rsp+24] = span (hi - lo, u32), [rsp+28] = delta (i32)
    # [rsp+32] = K (u64), [rsp+40] = c_sym (u32)
    # [rsp+48] = patch_done1, [rsp+56] = patch_jnz_tail
    mov dword ptr [rsp + 0], r8d
    mov dword ptr [rsp + 4], r9d
    mov dword ptr [rsp + 12], 0
    mov dword ptr [rsp + 40], -1

    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Lsbh_reject
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lsbh_reject
    mov rbx, qword ptr [rax + NODE_OFF_A]   # s0
    cmp rbx, -1; je .Lsbh_reject
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_ASSIGN; je .Lsbh_try_plain
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_LET; jne .Lsbh_reject

    # Mode 1: s0 = let c = s[i] as i64; s1 = if (c >= lo && c <= hi) { c += delta; }; s2 = h = (h ^ (c as u64)) *% K
    mov r13d, dword ptr [rbx + NODE_OFF_SYM] # c_sym
    cmp r13d, CG_MAX_VARS; jae .Lsbh_reject
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r13], 0; jne .Lsbh_reject
    cmp r13d, r8d; je .Lsbh_reject
    cmp r13d, r9d; je .Lsbh_reject
    mov dword ptr [rsp + 40], r13d
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1; je .Lsbh_reject
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CAST; jne .Lsbh_reject
    cmp dword ptr [rax + NODE_OFF_AUX], TY_U8; jne .Lsbh_reject
    cmp dword ptr [rax + NODE_OFF_EXTRA], TY_I64; jne .Lsbh_reject
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lsbh_reject
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX; jne .Lsbh_reject
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Lsbh_reject
    cmp dword ptr [rax + NODE_OFF_SYM], r8d; jne .Lsbh_reject
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lsbh_reject
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsbh_reject
    cmp dword ptr [rax + NODE_OFF_SYM], r9d; jne .Lsbh_reject

    # s1: if (c >= lo && c <= hi) { c = c +/- delta; } (no else)
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    cmp rbx, -1; je .Lsbh_reject
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IF; jne .Lsbh_reject
    cmp qword ptr [rbx + NODE_OFF_C], -1; jne .Lsbh_reject
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    cmp rdi, -1; je .Lsbh_reject
    shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne .Lsbh_reject
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_AND; jne .Lsbh_reject
    call cg_local_range
    cmp rax, -1; je .Lsbh_reject
    cmp ecx, r13d; jne .Lsbh_reject
    cmp r8, 255; ja .Lsbh_reject
    cmp rdx, 255; ja .Lsbh_reject
    mov r14, r8
    mov dword ptr [rsp + 20], r14d          # lo
    sub rdx, r14
    mov dword ptr [rsp + 24], edx           # span = hi - lo
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    mov esi, r13d; call cg_if_single_asg
    cmp rax, -1; je .Lsbh_reject
    mov r10, qword ptr [rip + g_nodes]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lsbh_reject
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lsbh_reject
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS; je 1f
    cmp ecx, TOK_MINUS; jne .Lsbh_reject
1:  mov rsi, qword ptr [rax + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lsbh_reject
    cmp dword ptr [rsi + NODE_OFF_SYM], r13d; jne .Lsbh_reject
    mov rsi, qword ptr [rax + NODE_OFF_B]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INT; jne .Lsbh_reject
    test dword ptr [rsi + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lsbh_reject
    mov rdx, qword ptr [rsi + NODE_OFF_A]
    cmp ecx, TOK_MINUS; jne 2f
    neg rdx
2:  mov eax, dword ptr [rsp + 20]           # lo
    lea rsi, [rax + rdx]
    test rsi, rsi; js .Lsbh_reject
    add eax, dword ptr [rsp + 24]           # hi
    lea rsi, [rax + rdx]
    cmp rsi, 255; ja .Lsbh_reject
    mov dword ptr [rsp + 28], edx           # signed delta
    mov dword ptr [rsp + 12], 1             # mode = 1 (inline fold)
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    cmp rbx, -1; je .Lsbh_reject
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_ASSIGN; jne .Lsbh_reject

.Lsbh_try_plain:
    cmp dword ptr [rbx + NODE_OFF_NEXT], -1; jne .Lsbh_reject
    mov r14d, dword ptr [rbx + NODE_OFF_SYM] # h_sym
    cmp r14d, CG_MAX_VARS; jae .Lsbh_reject
    cmp r14d, dword ptr [rsp + 0]; je .Lsbh_reject
    cmp r14d, dword ptr [rsp + 4]; je .Lsbh_reject
    cmp r14d, dword ptr [rsp + 40]; je .Lsbh_reject
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r14], 0; jne .Lsbh_reject
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + r14 * 4], TY_U64; jne .Lsbh_reject
    mov dword ptr [rsp + 8], r14d
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1; je .Lsbh_reject
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lsbh_reject
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_STAR_WRAP; jne .Lsbh_reject
    cmp dword ptr [rax + NODE_OFF_AUX], TY_U64; jne .Lsbh_reject
    mov rsi, qword ptr [rax + NODE_OFF_B]
    cmp rsi, -1; je .Lsbh_reject
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INT; jne .Lsbh_reject
    mov rcx, qword ptr [rsi + NODE_OFF_A]
    mov qword ptr [rsp + 32], rcx           # K
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lsbh_reject
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lsbh_reject
    cmp dword ptr [rax + NODE_OFF_AUX], TY_U64; jne .Lsbh_reject
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    mov edx, 0
    cmp ecx, TOK_CARET; je 3f
    mov edx, 1
    cmp ecx, TOK_PLUS_WRAP; jne .Lsbh_reject
3:  mov dword ptr [rsp + 16], edx           # 0=xor, 1=add
    mov rsi, qword ptr [rax + NODE_OFF_A]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    shl rsi, NODE_SHIFT; add rsi, r10
    shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne 4f
    cmp dword ptr [rsi + NODE_OFF_SYM], r14d; je 5f
4:  xchg rsi, rdi
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lsbh_reject
    cmp dword ptr [rsi + NODE_OFF_SYM], r14d; jne .Lsbh_reject
5:  cmp dword ptr [rdi + NODE_OFF_KIND], NODE_CAST; jne .Lsbh_reject
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TY_U64; jne .Lsbh_reject
    cmp dword ptr [rsp + 12], 0; jne 6f
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_U8; jne .Lsbh_reject
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_INDEX; jne .Lsbh_reject
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_STR; jne .Lsbh_reject
    mov eax, dword ptr [rsp + 0]
    cmp dword ptr [rdi + NODE_OFF_SYM], eax; jne .Lsbh_reject
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT; jne .Lsbh_reject
    mov eax, dword ptr [rsp + 4]
    cmp dword ptr [rdi + NODE_OFF_SYM], eax; jne .Lsbh_reject
    jmp .Lsbh_emit
6:  cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64; jne .Lsbh_reject
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT; jne .Lsbh_reject
    mov eax, dword ptr [rsp + 40]
    cmp dword ptr [rdi + NODE_OFF_SYM], eax; jne .Lsbh_reject

.Lsbh_emit:
    mov rdi, r12; call cg_loop_enter
    push rax                                # shifts rsp by +8!
    # Load s_ptr -> push, h -> push, then save r8, r9, r10, r11 (so live vars in r8..r11 stay intact!)
    mov edi, dword ptr [rsp + 8]; call cg_load_var_rax  # s_sym ([rsp+0]+8)
    mov edi, 0x50; call emit_u8             # push s_ptr
    mov edi, dword ptr [rsp + 16]; call cg_load_var_rax # h_sym ([rsp+8]+8)
    mov edi, 0x50; call emit_u8             # push h
    # push r8; push r9; push r10; push r11
    mov edi, 0x51415041; call emit_u32
    mov edi, 0x53415241; call emit_u32
    # If s_sym is a non-escaping cg_case_buf local, its exact length is already in [rbp+off+8]:
    # skip alignment peel and per-qword NUL tests completely!
    mov eax, dword ptr [rsp + 8]
    mov rcx, qword ptr [rip + cg_case_buf]
    mov ebx, dword ptr [rcx + rax * 4]
    test ebx, ebx
    jns .Lsbh_nul_path
    # mov rsi, [rbp + off]; mov rdx, [rbp + off + 8]; mov rax, [rsp + 32]; movabs rcx, K
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0xB5; call emit_u8
    mov edi, ebx; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x95; call emit_u8
    lea edi, [ebx + 8]; call emit_u32
    mov edi, 0x24448B48; call emit_u32; mov edi, 32; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xB9; call emit_u8
    mov rdi, qword ptr [rsp + 40]; call emit_u64        # K ([rsp+32]+8)
    # lea r11, [rsi + rdx] (4C 8D 1C 16); cmp rdx, 8 (48 83 FA 08); jb .Lcb_tail (0F 82 rel32)
    mov edi, 0x161C8D4C; call emit_u32
    mov edi, 0x08FA8348; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x82; call emit_u8
    mov r15, qword ptr [rip + g_code_len]               # patch_jb_tail
    xor edi, edi; call emit_u32
    # lea r10, [r11 - 8] (4D 8D 53 F8)
    mov edi, 0xF8538D4D; call emit_u32
    call cg_align_loop
    mov r14, qword ptr [rip + g_code_len]               # .Lcb_main8
    xor ebx, ebx
.Lsbh_cb_u8:
    mov edi, ebx
    call .Lsbh_emit_step
    inc ebx
    cmp ebx, 8; jb .Lsbh_cb_u8
    # add rsi, 8 (48 83 C6 08); cmp rsi, r10 (4C 39 D6); jbe .Lcb_main8
    mov edi, 0x08C68348; call emit_u32
    mov edi, 0x4C; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xD6; call emit_u8
    mov edi, 6; mov rsi, r14; call cg_emit_jcc_back
    # Patch jb -> .Lcb_tail
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r15 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax
    mov r14, qword ptr [rip + g_code_len]               # .Lcb_tail
    # cmp rsi, r11 (4C 39 DE); jae .Lsbh_epil (0F 83 rel32)
    mov edi, 0x4C; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xDE; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x83; call emit_u8
    mov r15, qword ptr [rip + g_code_len]               # patch_cb_done
    xor edi, edi; call emit_u32
    xor edi, edi; call .Lsbh_emit_step
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC6; call emit_u8
    mov rdi, r14; call cg_emit_jmp_back
    # Patch jae -> .Lsbh_epil
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r15 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax
    jmp .Lsbh_epil

.Lsbh_nul_path:
    # mov rsi, [rsp + 40]; mov rax, [rsp + 32]; movabs rcx, K; pxor xmm1, xmm1
    mov edi, 0x24748B48; call emit_u32; mov edi, 40; call emit_u8
    mov edi, 0x24448B48; call emit_u32; mov edi, 32; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xB9; call emit_u8
    mov rdi, qword ptr [rsp + 40]; call emit_u64        # K ([rsp+32]+8)
    mov edi, 0xC9EF0F66; call emit_u32                  # pxor xmm1, xmm1

    # Peel up to 16-byte alignment (never crosses a page boundary, checks NUL per byte)
    mov r14, qword ptr [rip + g_code_len]   # .Lpeel
    # test sil, 15 (40 F6 C6 0F); jz .Lmain (0F 84 rel32)
    mov edi, 0x0FC6F640; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # movzx edi, byte ptr [rsi] (0F B6 3E); test edi, edi (85 FF); jz .Ldone (0F 84 rel32)
    mov edi, 0x853EB60F; call emit_u32; mov edi, 0xFF; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 56], rax # patch_done1 ([rsp+48]+8)
    xor edi, edi; call emit_u32
    # Hash byte already in edi
    call .Lsbh_emit_body_edi
    # inc rsi (48 FF C6); jmp .Lpeel
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC6; call emit_u8
    mov rdi, r14; call cg_emit_jmp_back

    # Patch jz -> .Lmain (16-byte aligned SSE2 NUL-checked 16x unrolled loop!)
    call cg_align_loop
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r15 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax

    mov r14, qword ptr [rip + g_code_len]   # .Lmain16
    # 16-byte aligned SSE2 zero check (4 instructions per 16 bytes, zero page-boundary crossing!)
    lea rdi, [rip + .Lsbh_nul16]; mov esi, .Lsbh_nul16_end - .Lsbh_nul16; call emit_bytes
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 64], rax # patch_jnz_tail ([rsp+56]+8)
    xor edi, edi; call emit_u32
    xor ebx, ebx
.Lsbh_u16:
    mov edi, ebx
    call .Lsbh_emit_step
    inc ebx
    cmp ebx, 16; jb .Lsbh_u16
    # add rsi, 16 (48 83 C6 10); jmp .Lmain16
    mov edi, 0x10C68348; call emit_u32
    mov rdi, r14; call cg_emit_jmp_back

    # Patch jnz -> .Ltail (final < 16 bytes up to first NUL)
    mov rax, qword ptr [rip + g_code_len]
    mov r15, qword ptr [rsp + 64]
    lea rcx, [r15 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax

    mov r14, qword ptr [rip + g_code_len]   # .Ltail
    # movzx edi, byte ptr [rsi]; test edi, edi; jz .Ldone
    mov edi, 0x853EB60F; call emit_u32; mov edi, 0xFF; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    call .Lsbh_emit_body_edi
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC6; call emit_u8
    mov rdi, r14; call cg_emit_jmp_back

    # .Ldone: patch both jz exits here
    mov rax, qword ptr [rip + g_code_len]
    mov rdx, qword ptr [rip + g_code_buf]
    mov rcx, qword ptr [rsp + 56]; lea r8, [rcx + 4]; mov r9, rax; sub r9, r8; mov dword ptr [rdx + rcx], r9d
    lea r8, [r15 + 4]; mov r9, rax; sub r9, r8; mov dword ptr [rdx + r15], r9d
.Lsbh_epil:
    # Restore r11, r10, r9, r8; add rsp, 16 (drop saved h, s_ptr); store rax -> h_sym
    mov edi, 0x5A415B41; call emit_u32      # pop r11; pop r10
    mov edi, 0x58415941; call emit_u32      # pop r9; pop r8
    mov edi, 0x10C48348; call emit_u32      # add rsp, 16
    mov edi, dword ptr [rsp + 16]; call cg_store_var_rax # h_sym ([rsp+8]+8)
    mov edi, dword ptr [rsp + 16]; call cg_fact_kill
    pop rsi
    mov rdi, r12; call cg_loop_leave
    add rsp, 64
    pop r15
    pop r14
    pop r13
    pop rbx
    mov eax, 1
    ret
.Lsbh_reject:
    add rsp, 64
    pop r15
    pop r14
    pop r13
    pop rbx
.Lsbh_no:
    xor eax, eax
    ret
.Lsbh_nul16:
    movdqa xmm0, xmmword ptr [rsi]
    pcmpeqb xmm0, xmm1
    pmovmskb edx, xmm0
    test edx, edx
    .byte 0x0F, 0x85                        # jnz .Ltail (rel32 follows)
.Lsbh_nul16_end:

# Helper (internal to cg_try_str_byte_hash): edi = byte offset 0..7 from [rsi].
# Caller has pushed 1 qword on top of the 64B frame, so frame base is [rsp + 24] after push rbx!
.Lsbh_emit_step:
    push rbx
    mov ebx, edi
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8
    test ebx, ebx; jnz 1f
    mov edi, 0x3E; call emit_u8
    jmp 2f
1:  mov edi, 0x7E; call emit_u8
    mov edi, ebx; call emit_u8
2:  pop rbx
# Fall through: hash byte already zero-extended in edi (frame base = [rsp + 16])
.Lsbh_emit_body_edi:
    push rbx                                # frame base now [rsp + 24]
    cmp dword ptr [rsp + 36], 0; je 5f      # mode ([rsp+24+12])
    # lea r8d, [rdi - lo]
    mov eax, dword ptr [rsp + 44]           # lo ([rsp+24+20])
    neg eax
    movsx edx, al
    cmp edx, eax; jne 3f
    push rax
    mov edi, 0x44; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x47; call emit_u8
    pop rdi; call emit_u8
    jmp 31f
3:  push rax
    mov edi, 0x44; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x87; call emit_u8
    pop rdi; call emit_u32
31: # cmp r8d, span
    mov eax, dword ptr [rsp + 48]           # span ([rsp+24+24])
    cmp eax, 127; ja 32f
    shl eax, 24; or eax, 0xF88341
    mov edi, eax; call emit_u32
    jmp 33f
32: push rax
    mov edi, 0x41; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xF8; call emit_u8
    pop rdi; call emit_u32
33: # lea r9d, [rdi + delta]
    mov eax, dword ptr [rsp + 52]           # delta ([rsp+24+28])
    movsx edx, al
    cmp edx, eax; jne 4f
    push rax
    mov edi, 0x44; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x4F; call emit_u8
    pop rdi; call emit_u8
    jmp 41f
4:  push rax
    mov edi, 0x44; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x8F; call emit_u8
    pop rdi; call emit_u32
41: # cmovbe edi, r9d (41 0F 46 F9)
    mov edi, 0xF9460F41; call emit_u32
5:  # xor rax, rdi (48 31 F8) or add rax, rdi (48 01 F8)
    mov edi, 0x48; call emit_u8
    mov edi, 0x31
    cmp dword ptr [rsp + 40], 0; je 6f      # comb_op ([rsp+24+16])
    mov edi, 0x01
6:  call emit_u8
    mov edi, 0xF8; call emit_u8
    # imul rax, rcx (48 0F AF C1)
    mov edi, 0xC1AF0F48; call emit_u32
    pop rbx
    ret

# cg_try_signed_dec(rdi=NODE_FOR_RANGE ptr) -> eax=1 if branchless SSE2/SWAR signed
# delimited decimal accumulator emitted for `for (const i of 0..text.len())`:
#   const c = text[i] as i64;
#   if (c >= 48 && c <= 57) { val = val * 10 + (c - 48); }
#   else if (c == 45) { neg = true; }
#   else if (c == D1 || c == D2) { if (neg) { sum -= val; } else { sum += val; } val = 0; neg = false; }
# Keeps 100% exact overflow checks and exact source locations on every arithmetic op.
cg_try_signed_dec:
    cmp qword ptr [rip + g_target], TARGET_X86_64; je 1f
    cmp qword ptr [rip + g_target], TARGET_OBJ; je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; jne .Lsd_no
1:  test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lsd_no
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lsd_no
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lsd_no
    cmp qword ptr [rip + cg_guard], 0; jne .Lsd_no
    cmp qword ptr [rip + cg_inl_active], 0; jne .Lsd_no
    cmp dword ptr [rip + cg_str_cache_off], 0; je .Lsd_no
    mov r10, qword ptr [rip + g_nodes]
    # start == 0
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lsd_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lsd_no
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lsd_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lsd_no
    # end == text.len() and cg_str_range[iv] == text + 1
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lsd_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LEN; jne .Lsd_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Lsd_no
    mov r8d, dword ptr [rax + NODE_OFF_SYM] # text_sym
    mov r9d, dword ptr [r12 + NODE_OFF_SYM] # iv_sym
    cmp r8d, CG_MAX_VARS; jae .Lsd_no
    cmp r9d, CG_MAX_VARS; jae .Lsd_no
    mov rcx, qword ptr [rip + cg_str_range]
    mov eax, dword ptr [rcx + r9 * 4]
    dec eax
    cmp eax, r8d; jne .Lsd_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r8], 0; jne .Lsd_no
    cmp byte ptr [rcx + r9], 0; jne .Lsd_no

    push rbx
    push r13
    push r14
    push r15
    sub rsp, 144
    # [rsp+0]  = text_sym, [rsp+4]  = iv_sym, [rsp+8]  = c_sym
    # [rsp+12] = sum_sym,  [rsp+16] = val_sym, [rsp+20] = neg_sym
    # [rsp+24] = D1,       [rsp+28] = D2 (-1 if single)
    # [rsp+32] = mul10_node, [rsp+40] = addd_node
    # [rsp+48] = sub_sum_node, [rsp+56] = add_sum_node
    # [rsp+64..136] = patch offsets
    mov dword ptr [rsp + 0], r8d
    mov dword ptr [rsp + 4], r9d
    mov dword ptr [rsp + 28], -1

    # Body: s0 = const c = text[i] as i64; s1 = if (...) ...
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Lsd_reject
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lsd_reject
    mov rbx, qword ptr [rax + NODE_OFF_A]
    cmp rbx, -1; je .Lsd_reject
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_LET; jne .Lsd_reject
    mov r13d, dword ptr [rbx + NODE_OFF_SYM] # c_sym
    cmp r13d, CG_MAX_VARS; jae .Lsd_reject
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r13], 0; jne .Lsd_reject
    mov dword ptr [rsp + 8], r13d
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1; je .Lsd_reject
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CAST; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_AUX], TY_U8; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_EXTRA], TY_I64; jne .Lsd_reject
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_SYM], r8d; jne .Lsd_reject
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_SYM], r9d; jne .Lsd_reject

    # s1: if (c >= 48 && c <= 57) { val = val * 10 + (c - 48); } else { if (c == 45) ... }
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    cmp rbx, -1; je .Lsd_reject
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_NEXT], -1; jne .Lsd_reject
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IF; jne .Lsd_reject
    cmp qword ptr [rbx + NODE_OFF_C], -1; je .Lsd_reject
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne .Lsd_reject
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_AND; jne .Lsd_reject
    call cg_local_range
    cmp rax, -1; je .Lsd_reject
    cmp ecx, r13d; jne .Lsd_reject
    cmp r8, 48; jne .Lsd_reject
    cmp rdx, 57; jne .Lsd_reject
    # then1: val = val * 10 + (c - 48)
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    mov esi, -1; call cg_if_single_asg
    cmp rax, -1; je .Lsd_reject
    mov r14d, edx                           # val_sym
    cmp r14d, CG_MAX_VARS; jae .Lsd_reject
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r14], 0; jne .Lsd_reject
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + r14 * 4], TY_I64; jne .Lsd_reject
    mov dword ptr [rsp + 16], r14d
    mov r10, qword ptr [rip + g_nodes]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lsd_reject
    mov qword ptr [rsp + 40], rax           # addd_node
    mov rsi, qword ptr [rax + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_BINARY; jne .Lsd_reject
    cmp dword ptr [rsi + NODE_OFF_EXTRA], TOK_STAR; jne .Lsd_reject
    cmp dword ptr [rsi + NODE_OFF_AUX], TY_I64; jne .Lsd_reject
    mov qword ptr [rsp + 32], rsi           # mul10_node
    mov rdi, qword ptr [rsi + NODE_OFF_A]; shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT; jne .Lsd_reject
    cmp dword ptr [rdi + NODE_OFF_SYM], r14d; jne .Lsd_reject
    mov rdi, qword ptr [rsi + NODE_OFF_B]; shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_INT; jne .Lsd_reject
    cmp qword ptr [rdi + NODE_OFF_A], 10; jne .Lsd_reject
    mov rsi, qword ptr [rax + NODE_OFF_B]; shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_BINARY; jne .Lsd_reject
    cmp dword ptr [rsi + NODE_OFF_EXTRA], TOK_MINUS; jne .Lsd_reject
    cmp dword ptr [rsi + NODE_OFF_AUX], TY_I64; jne .Lsd_reject
    mov rdi, qword ptr [rsi + NODE_OFF_A]; shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT; jne .Lsd_reject
    cmp dword ptr [rdi + NODE_OFF_SYM], r13d; jne .Lsd_reject
    mov rdi, qword ptr [rsi + NODE_OFF_B]; shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_INT; jne .Lsd_reject
    cmp qword ptr [rdi + NODE_OFF_A], 48; jne .Lsd_reject

    # else1: NODE_IF (or block containing single NODE_IF): if (c == 45) { neg = true; } else if (c == D1 || c == D2) { ... }
    mov rbx, qword ptr [rbx + NODE_OFF_C]
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_BLOCK; jne 2f
    mov rbx, qword ptr [rbx + NODE_OFF_A]
    cmp rbx, -1; je .Lsd_reject
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_NEXT], -1; jne .Lsd_reject
2:  cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IF; jne .Lsd_reject
    cmp qword ptr [rbx + NODE_OFF_C], -1; je .Lsd_reject
    mov rax, qword ptr [rbx + NODE_OFF_A]
    mov esi, TOK_EQ; call cg_local_cmp
    cmp rax, -1; je .Lsd_reject
    cmp ecx, r13d; jne .Lsd_reject
    cmp rdx, 45; jne .Lsd_reject
    # then2: single `neg = true`
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    mov esi, -1; call cg_if_single_asg
    cmp rax, -1; je .Lsd_reject
    mov r15d, edx                           # neg_sym
    cmp r15d, CG_MAX_VARS; jae .Lsd_reject
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r15], 0; jne .Lsd_reject
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + r15 * 4], TY_BOOL; jne .Lsd_reject
    mov dword ptr [rsp + 20], r15d
    mov r10, qword ptr [rip + g_nodes]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BOOL; jne .Lsd_reject
    cmp qword ptr [rax + NODE_OFF_A], 1; jne .Lsd_reject

    # else2: if (c == D1 [|| c == D2]) { if (neg) { sum -= val; } else { sum += val; } val = 0; neg = false; } (no else)
    mov rbx, qword ptr [rbx + NODE_OFF_C]
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_BLOCK; jne 3f
    mov rbx, qword ptr [rbx + NODE_OFF_A]
    cmp rbx, -1; je .Lsd_reject
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_NEXT], -1; jne .Lsd_reject
3:  cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IF; jne .Lsd_reject
    cmp qword ptr [rbx + NODE_OFF_C], -1; jne .Lsd_reject
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne .Lsd_reject
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_OR; jne .Lsd_delim1
    mov rax, qword ptr [rdi + NODE_OFF_A]
    mov esi, TOK_EQ; call cg_local_cmp
    cmp rax, -1; je .Lsd_reject
    cmp ecx, r13d; jne .Lsd_reject
    cmp rdx, 1; jl .Lsd_reject; cmp rdx, 255; ja .Lsd_reject
    cmp rdx, 45; je .Lsd_reject
    cmp rdx, 48; jb 4f; cmp rdx, 57; jbe .Lsd_reject
4:  mov dword ptr [rsp + 24], edx           # D1
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, r10
    mov rax, qword ptr [rdi + NODE_OFF_B]
    mov esi, TOK_EQ; call cg_local_cmp
    cmp rax, -1; je .Lsd_reject
    cmp ecx, r13d; jne .Lsd_reject
    cmp rdx, 1; jl .Lsd_reject; cmp rdx, 255; ja .Lsd_reject
    cmp rdx, 45; je .Lsd_reject
    cmp rdx, 48; jb 5f; cmp rdx, 57; jbe .Lsd_reject
5:  mov dword ptr [rsp + 28], edx           # D2
    jmp .Lsd_chk_body3
.Lsd_delim1:
    mov rax, qword ptr [rbx + NODE_OFF_A]
    mov esi, TOK_EQ; call cg_local_cmp
    cmp rax, -1; je .Lsd_reject
    cmp ecx, r13d; jne .Lsd_reject
    cmp rdx, 1; jl .Lsd_reject; cmp rdx, 255; ja .Lsd_reject
    cmp rdx, 45; je .Lsd_reject
    cmp rdx, 48; jb 6f; cmp rdx, 57; jbe .Lsd_reject
6:  mov dword ptr [rsp + 24], edx           # D1

.Lsd_chk_body3:
    # then3 block: 3 stmts:
    #   b0: if (neg) { sum = sum - val; } else { sum = sum + val; }
    #   b1: val = 0;
    #   b2: neg = false;
    mov rax, qword ptr [rbx + NODE_OFF_B]
    cmp rax, -1; je .Lsd_reject
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lsd_reject
    mov rbx, qword ptr [rax + NODE_OFF_A]   # b0
    cmp rbx, -1; je .Lsd_reject
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IF; jne .Lsd_reject
    cmp qword ptr [rbx + NODE_OFF_C], -1; je .Lsd_reject
    mov rax, qword ptr [rbx + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Lsd_reject
    # b0.then: sum = sum - val
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    mov esi, -1; call cg_if_single_asg
    cmp rax, -1; je .Lsd_reject
    mov r8d, edx                            # sum_sym
    cmp r8d, CG_MAX_VARS; jae .Lsd_reject
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r8], 0; jne .Lsd_reject
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + r8 * 4], TY_I64; jne .Lsd_reject
    mov dword ptr [rsp + 12], r8d
    mov r10, qword ptr [rip + g_nodes]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_MINUS; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lsd_reject
    mov qword ptr [rsp + 48], rax           # sub_sum_node
    mov rsi, qword ptr [rax + NODE_OFF_A]; shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lsd_reject
    cmp dword ptr [rsi + NODE_OFF_SYM], r8d; jne .Lsd_reject
    mov rsi, qword ptr [rax + NODE_OFF_B]; shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lsd_reject
    cmp dword ptr [rsi + NODE_OFF_SYM], r14d; jne .Lsd_reject
    # b0.else: sum = sum + val
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    mov esi, r8d; call cg_if_single_asg
    cmp rax, -1; je .Lsd_reject
    mov r10, qword ptr [rip + g_nodes]
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lsd_reject
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lsd_reject
    mov qword ptr [rsp + 56], rax           # add_sum_node
    mov rsi, qword ptr [rax + NODE_OFF_A]; shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lsd_reject
    cmp dword ptr [rsi + NODE_OFF_SYM], r8d; jne .Lsd_reject
    mov rsi, qword ptr [rax + NODE_OFF_B]; shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lsd_reject
    cmp dword ptr [rsi + NODE_OFF_SYM], r14d; jne .Lsd_reject
    # Verify distinctness of sum, val, neg, text, iv, c
    cmp r8d, r14d; je .Lsd_reject
    cmp r8d, r15d; je .Lsd_reject
    cmp r8d, r13d; je .Lsd_reject
    cmp r8d, dword ptr [rsp + 0]; je .Lsd_reject
    cmp r8d, dword ptr [rsp + 4]; je .Lsd_reject
    cmp r14d, r15d; je .Lsd_reject
    cmp r14d, r13d; je .Lsd_reject
    cmp r14d, dword ptr [rsp + 0]; je .Lsd_reject
    cmp r14d, dword ptr [rsp + 4]; je .Lsd_reject
    # b1: val = 0; b2: neg = false; (either order!)
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    cmp rbx, -1; je .Lsd_reject
    shl rbx, NODE_SHIFT; add rbx, r10
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_ASSIGN; jne .Lsd_reject
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    cmp rdi, -1; je .Lsd_reject
    shl rdi, NODE_SHIFT; add rdi, r10
    cmp dword ptr [rdi + NODE_OFF_NEXT], -1; jne .Lsd_reject
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_ASSIGN; jne .Lsd_reject
    cmp dword ptr [rbx + NODE_OFF_SYM], r14d; je 7f
    xchg rbx, rdi
    cmp dword ptr [rbx + NODE_OFF_SYM], r14d; jne .Lsd_reject
7:  cmp dword ptr [rdi + NODE_OFF_SYM], r15d; jne .Lsd_reject
    mov rax, qword ptr [rbx + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lsd_reject
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lsd_reject
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lsd_reject
    mov rax, qword ptr [rdi + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BOOL; jne .Lsd_reject
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lsd_reject

    # --- Matched! Emit 16-byte SSE2 delimiter-bitmask + SWAR signed decimal scanner ---
    mov rdi, r12; call cg_loop_enter
    push rax                                # shifts ALL rsp offsets by +8!
    # Push text, sum, val, neg; push rbx, r8..r13; sub rsp, 24 (112B total, 16B aligned! [rsp..rsp+15]=D2 vec)
    mov edi, dword ptr [rsp + 8];  call cg_load_var_rax; mov edi, 0x50; call emit_u8 # [rsp+104] text
    mov edi, dword ptr [rsp + 20]; call cg_load_var_rax; mov edi, 0x50; call emit_u8 # [rsp+96]  sum
    mov edi, dword ptr [rsp + 24]; call cg_load_var_rax; mov edi, 0x50; call emit_u8 # [rsp+88]  val
    mov edi, dword ptr [rsp + 28]; call cg_load_var_rax; mov edi, 0x50; call emit_u8 # [rsp+80]  neg
    mov edi, 0x53; call emit_u8             # push rbx
    mov edi, 0x51415041; call emit_u32      # push r8; push r9
    mov edi, 0x53415241; call emit_u32      # push r10; push r11
    mov edi, 0x55415441; call emit_u32      # push r12; push r13
    mov edi, 0x18EC8348; call emit_u32      # sub rsp, 24
    # rdi = text; call cg_emit_str_length -> rax = len
    mov edi, 0x247C8B48; call emit_u32; mov edi, 104; call emit_u8 # mov rdi, [rsp + 104]
    call cg_emit_str_length
    # Load state regs + SSE2 constants (xmm2=0x50, xmm3=0x89, xmm4='-', xmm5=D1, xmm6/[rsp]=D2)
    lea rdi, [rip + .Lsd_setup]; mov esi, .Lsd_setup_end - .Lsd_setup; call emit_bytes
    mov eax, dword ptr [rsp + 32]; imul eax, eax, 0x01010101 # D1 * 0x01010101
    push rax; mov edi, 0xB8; call emit_u8; pop rdi; call emit_u32 # mov eax, D1*0x01010101
    lea rdi, [rip + .Lsd_set_d1]; mov esi, .Lsd_set_d1_end - .Lsd_set_d1; call emit_bytes
    cmp dword ptr [rsp + 36], -1; je 80f    # D2 ([rsp+28]+8)
    mov eax, dword ptr [rsp + 36]; imul eax, eax, 0x01010101
    push rax; mov edi, 0xB8; call emit_u8; pop rdi; call emit_u32 # mov eax, D2*0x01010101
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; je 79f
    lea rdi, [rip + .Lsd_set_d2_reg]; mov esi, .Lsd_set_d2_reg_end - .Lsd_set_d2_reg; call emit_bytes
    jmp 80f
79: lea rdi, [rip + .Lsd_set_d2]; mov esi, .Lsd_set_d2_end - .Lsd_set_d2; call emit_bytes
80:
    # .Lsd_loop_check: can enter 16B SSE2 loop iff rdx == 0 && r8 == 0
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 72], rax # loop_check_off
    lea rdi, [rip + .Lsd_fchk1]; mov esi, .Lsd_fchk1_end - .Lsd_fchk1; call emit_bytes
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 80], rax # patch_chk_scalar
    xor edi, edi; call emit_u32

    # .Lsd_fast16: guaranteed rdx == 0 && r8 == 0; check rsi + 18 <= rdi (0 OOB reads!)
    call cg_align_loop
    mov r14, qword ptr [rip + g_code_len]   # .Lsd_fast16
    lea rdi, [rip + .Lsd_f16_hdr]; mov esi, .Lsd_f16_hdr_end - .Lsd_f16_hdr; call emit_bytes
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 88], rax # patch_ja_scalar
    xor edi, edi; call emit_u32
    # Load 16B into xmm0, compute r11d=fmask (D1 [| D2]) with ONE pmovmskb on SysV!
    lea rdi, [rip + .Lsd_f16_d1a]; mov esi, .Lsd_f16_d1a_end - .Lsd_f16_d1a; call emit_bytes
    cmp dword ptr [rsp + 36], -1; je 805f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; je 804f
    lea rdi, [rip + .Lsd_f16_d2_reg]; mov esi, .Lsd_f16_d2_reg_end - .Lsd_f16_d2_reg; call emit_bytes
    jmp 805f
804: # Win64: pmovmskb D1, then [rsp] D2 -> or
    lea rdi, [rip + .Lsd_f16_pmov_d1]; mov esi, .Lsd_f16_pmov_d1_end - .Lsd_f16_pmov_d1; call emit_bytes
    lea rdi, [rip + .Lsd_f16_d2]; mov esi, .Lsd_f16_d2_end - .Lsd_f16_d2; call emit_bytes
    jmp 81f
805: lea rdi, [rip + .Lsd_f16_pmov_d1]; mov esi, .Lsd_f16_pmov_d1_end - .Lsd_f16_pmov_d1; call emit_bytes
81: # Compute eax=nmask (non-digits) keeping xmm0 intact, then check 3x 4-digit fast path (0x4210)!
    lea rdi, [rip + .Lsd_f16_nmask]; mov esi, .Lsd_f16_nmask_end - .Lsd_f16_nmask; call emit_bytes
    mov r15, qword ptr [rip + g_code_len]; dec r15 # jnz rel8 -> .Lsd_chk_gen
    # 3x 4-digit non-negative column-sum SWAR (10 instrs for 3 integers, 0 loops, 100% exact ovf!)
    lea rdi, [rip + .Lsd_f16_3x4]; mov esi, .Lsd_f16_3x4_end - .Lsd_f16_3x4; call emit_bytes
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 812f
    mov edi, 0x0F; call emit_u8; mov edi, 0x80; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 136], rax # patch_jo_3x4
    xor edi, edi; call emit_u32
812: mov edi, 0x0FC68348; call emit_u32     # add rsi, 15
    mov rdi, r14; call cg_emit_jmp_back     # jmp .Lsd_fast16
    # .Lsd_chk_gen: patch jnz rel8 here
    mov rax, qword ptr [rip + g_code_len]; sub rax, r15; dec eax
    mov rdx, qword ptr [rip + g_code_buf]; mov byte ptr [rdx + r15], al
    # Compute r12d=mmask ('-') and verify chunk eligibility
    lea rdi, [rip + .Lsd_f16_m1]; mov esi, .Lsd_f16_m1_end - .Lsd_f16_m1; call emit_bytes
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 96], rax # patch_jz_scalar (fmask==0)
    xor edi, edi; call emit_u32
    lea rdi, [rip + .Lsd_f16_m2]; mov esi, .Lsd_f16_m2_end - .Lsd_f16_m2; call emit_bytes
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 104], rax # patch_jnz1_scalar (other char)
    xor edi, edi; call emit_u32
    lea rdi, [rip + .Lsd_f16_m3]; mov esi, .Lsd_f16_m3_end - .Lsd_f16_m3; call emit_bytes
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 112], rax # patch_jnz2_scalar (mid '-')
    xor edi, edi; call emit_u32
    # xor r13d, r13d (pos = 0)
    mov edi, 0x45; call emit_u8; mov edi, 0x31; call emit_u8; mov edi, 0xED; call emit_u8

    # .Lsd_inner: walk every delimiter bit in fmask (r11d) with parallel SWAR 1..4 digit parse!
    mov r15, qword ptr [rip + g_code_len]   # r15 = .Lsd_inner
    lea rdi, [rip + .Lsd_in1]; mov esi, .Lsd_in1_end - .Lsd_in1; call emit_bytes
    push qword ptr [rip + g_code_len]       # [rsp] = patch_ja_bail (+8!)
    xor edi, edi; call emit_u32
    lea rdi, [rip + .Lsd_in2]; mov esi, .Lsd_in2_end - .Lsd_in2; call emit_bytes
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 82f
    mov edi, 0x0F; call emit_u8; mov edi, 0x80; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 128], rax # patch_jo_trap ([rsp+120]+8!)
    xor edi, edi; call emit_u32
82: # Clear lowest bit of fmask and loop back to .Lsd_inner while r11d != 0
    lea rdi, [rip + .Lsd_in3]; mov esi, .Lsd_in3_end - .Lsd_in3; call emit_bytes
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back   # jnz .Lsd_inner
    # Chunk finished! add rsi, r13; xor edx, edx; xor r8d, r8d; jmp .Lsd_fast16
    lea rdi, [rip + .Lsd_f16_done]; mov esi, .Lsd_f16_done_end - .Lsd_f16_done; call emit_bytes
    mov rdi, r14; call cg_emit_jmp_back

    # .Lsd_bail: patch ja .Lsd_bail here -> advance rsi to token `pos`, reset rdx=0, r8=0, fall into .Lsd_scalar
    pop rcx                                 # restores +8 stack frame!
    mov rax, qword ptr [rip + g_code_len]; lea r8, [rcx + 4]; sub rax, r8
    mov rdx, qword ptr [rip + g_code_buf]; mov dword ptr [rdx + rcx], eax
    lea rdi, [rip + .Lsd_f16_done]; mov esi, .Lsd_f16_done_end - .Lsd_f16_done; call emit_bytes

    # .Lsd_scalar: patch all 5 chunk-check fallbacks here
    mov r13, qword ptr [rip + g_code_len]   # .Lsd_scalar
    mov rdx, qword ptr [rip + g_code_buf]
    mov rcx, qword ptr [rsp + 80];  lea r8, [rcx + 4]; mov rax, r13; sub rax, r8; mov dword ptr [rdx + rcx], eax
    mov rcx, qword ptr [rsp + 88];  lea r8, [rcx + 4]; mov rax, r13; sub rax, r8; mov dword ptr [rdx + rcx], eax
    mov rcx, qword ptr [rsp + 96];  lea r8, [rcx + 4]; mov rax, r13; sub rax, r8; mov dword ptr [rdx + rcx], eax
    mov rcx, qword ptr [rsp + 104]; lea r8, [rcx + 4]; mov rax, r13; sub rax, r8; mov dword ptr [rdx + rcx], eax
    mov rcx, qword ptr [rsp + 112]; lea r8, [rcx + 4]; mov rax, r13; sub rax, r8; mov dword ptr [rdx + rcx], eax
    # cmp rsi, rdi; jae .Lsd_done
    lea rdi, [rip + .Lsd_top]; mov esi, .Lsd_top_end - .Lsd_top; call emit_bytes
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 128], rax # patch_jae_done
    xor edi, edi; call emit_u32
    # movzx ecx, [rsi]; lea eax, [rcx - 48]; cmp eax, 9; ja .Lsd_not_digit
    lea rdi, [rip + .Lsd_sdig]; mov esi, .Lsd_sdig_end - .Lsd_sdig; call emit_bytes
    mov r15, qword ptr [rip + g_code_len]   # ja .Lsd_not_digit (rel32)
    xor edi, edi; call emit_u32
    # Checked val = val * 10 + eax (unsigned cmp rdx, r10 handles rdx < 0 and rdx > safe_max!)
    lea rdi, [rip + .Lsd_sfast_cmp]; mov esi, .Lsd_sfast_cmp_end - .Lsd_sfast_cmp; call emit_bytes
    push qword ptr [rip + g_code_len]       # [rsp] = ja_rel8_off + 1 (shifts rsp +8!)
    lea rdi, [rip + .Lsd_sfast_body]; mov esi, .Lsd_sfast_body_end - .Lsd_sfast_body; call emit_bytes
    mov rdi, r13; call cg_emit_jmp_back     # jmp .Lsd_scalar
    # Patch ja rel8 -> .Lsd_smul10 right here!
    pop rcx; dec rcx
    mov rax, qword ptr [rip + g_code_len]; sub rax, rcx; dec eax
    mov rdx, qword ptr [rip + g_code_buf]; mov byte ptr [rdx + rcx], al
    # Slow overflow-checked digit update (when rdx < 0 or rdx > 922337203685477579)
    mov rdi, qword ptr [rsp + 40]; call cg_set_loc # mul10_node ([rsp+32]+8)
    lea rdi, [rip + .Lsd_smul10]; mov esi, .Lsd_smul10_end - .Lsd_smul10; call emit_bytes
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov rdi, qword ptr [rsp + 48]; call cg_set_loc # addd_node ([rsp+40]+8)
    lea rdi, [rip + .Lsd_saddd]; mov esi, .Lsd_saddd_end - .Lsd_saddd; call emit_bytes
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC6; call emit_u8 # inc rsi
    mov rdi, r13; call cg_emit_jmp_back

    # .Lsd_not_digit: patch ja rel32 here
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r15 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax
    # cmp ecx, 45; jne .Lsd_chk_delim; mov r8, -1; inc rsi; jmp .Lsd_scalar
    lea rdi, [rip + .Lsd_smin]; mov esi, .Lsd_smin_end - .Lsd_smin; call emit_bytes
    mov r15, qword ptr [rip + g_code_len]; dec r15
    mov edi, 0x49; call emit_u8; mov edi, 0xC7; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, -1; call emit_u32              # mov r8, -1
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC6; call emit_u8
    mov rdi, r13; call cg_emit_jmp_back     # r8=-1 -> stay in .Lsd_scalar
    mov rax, qword ptr [rip + g_code_len]; sub rax, r15; dec eax
    mov rdx, qword ptr [rip + g_code_buf]; mov byte ptr [rdx + r15], al
    # .Lsd_chk_delim: cmp cl, D1; je .Lsd_sflush [; cmp cl, D2; je .Lsd_sflush]; inc rsi; jmp .Lsd_loop_check
    mov edi, 0x80; call emit_u8; mov edi, 0xF9; call emit_u8
    mov edi, dword ptr [rsp + 32]; call emit_u8
    mov edi, 0x74; call emit_u8; xor edi, edi; call emit_u8
    push qword ptr [rip + g_code_len]       # [rsp] = D1_je+1 (shifts rsp +8!)
    cmp dword ptr [rsp + 44], -1; je 10f    # D2 ([rsp+28]+16)
    mov edi, 0x80; call emit_u8; mov edi, 0xF9; call emit_u8
    mov edi, dword ptr [rsp + 44]; call emit_u8
    mov edi, 0x74; call emit_u8; xor edi, edi; call emit_u8
    mov r15, qword ptr [rip + g_code_len]; dec r15
    jmp 11f
10: mov r15, -1
11: # Non-delimiter byte: inc rsi; jmp .Lsd_loop_check (immediately enters .Lsd_fast16 after '['!)
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC6; call emit_u8
    mov rdi, qword ptr [rsp + 80]; call cg_emit_jmp_back # loop_check_off ([rsp+72]+8)
    # .Lsd_sflush: patch D1_je and D2_je here
    mov rax, qword ptr [rip + g_code_len]
    mov rdx, qword ptr [rip + g_code_buf]
    pop rcx; dec rcx
    mov r8, rax; sub r8, rcx; dec r8d; mov byte ptr [rdx + rcx], r8b
    cmp r15, -1; je 12f
    mov r8, rax; sub r8, r15; dec r8d; mov byte ptr [rdx + r15], r8b
12: # Exact signed accumulate in scalar path: test r8, r8; jz .Lsd_sadd; sub r9, rdx; jo trap_sub; jmp .Lsd_sres
    mov edi, 0x4D; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8 # test r8, r8
    mov edi, 0x74; call emit_u8; xor edi, edi; call emit_u8
    mov r15, qword ptr [rip + g_code_len]; dec r15
    mov rdi, qword ptr [rsp + 56]; call cg_set_loc # sub_sum_node ([rsp+48]+8)
    mov edi, 0x49; call emit_u8; mov edi, 0x29; call emit_u8; mov edi, 0xD1; call emit_u8 # sub r9, rdx
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0xEB; call emit_u8; xor edi, edi; call emit_u8
    push qword ptr [rip + g_code_len]       # jmp .Lsd_sres (+8)
    # .Lsd_sadd: patch jz here
    mov rax, qword ptr [rip + g_code_len]; sub rax, r15; dec eax
    mov rdx, qword ptr [rip + g_code_buf]; mov byte ptr [rdx + r15], al
    mov rdi, qword ptr [rsp + 72]; call cg_set_loc # add_sum_node ([rsp+56]+16)
    mov edi, 0x49; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xD1; call emit_u8 # add r9, rdx
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    # .Lsd_sres: patch jmp here -> resets rdx=0, r8=0, inc rsi, jumps directly to .Lsd_fast16!
    pop rcx; dec rcx
    mov rax, qword ptr [rip + g_code_len]; sub rax, rcx; dec eax
    mov rdx, qword ptr [rip + g_code_buf]; mov byte ptr [rdx + rcx], al
    lea rdi, [rip + .Lsd_freset]; mov esi, .Lsd_freset_end - .Lsd_freset; call emit_bytes
    mov rdi, r14; call cg_emit_jmp_back

    # Cold trap handler for .Lsd_inner & 3x4 overflow (only when overflow checks are enabled)
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 13f
    mov rax, qword ptr [rip + g_code_len]
    mov rdx, qword ptr [rip + g_code_buf]
    mov rcx, qword ptr [rsp + 120]; lea r8, [rcx + 4]; mov r9, rax; sub r9, r8; mov dword ptr [rdx + rcx], r9d
    mov rcx, qword ptr [rsp + 136]; lea r8, [rcx + 4]; mov r9, rax; sub r9, r8; mov dword ptr [rdx + rcx], r9d
    mov edi, 0x4D; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8 # test r8, r8 (OF=0!)
    mov edi, 0x74; call emit_u8; xor edi, edi; call emit_u8
    mov r15, qword ptr [rip + g_code_len]; dec r15
    mov rdi, qword ptr [rsp + 56]; call cg_set_loc # sub_sum_node
    mov edi, 0x70; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap # OF=0 -> always traps!
    mov rax, qword ptr [rip + g_code_len]; sub rax, r15; dec eax
    mov rdx, qword ptr [rip + g_code_buf]; mov byte ptr [rdx + r15], al
    mov rdi, qword ptr [rsp + 64]; call cg_set_loc # add_sum_node
    mov edi, 0x70; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap # OF=0 -> always traps!
13:
    # .Lsd_done: patch jae .Lsd_done here
    mov rax, qword ptr [rip + g_code_len]
    mov rdx, qword ptr [rip + g_code_buf]
    mov rcx, qword ptr [rsp + 128]; lea r8, [rcx + 4]; mov r9, rax; sub r9, r8; mov dword ptr [rdx + rcx], r9d
    # Write r9->sum, rdx->val, (r8&1)->neg into saved slots, restore regs, store back to vars
    lea rdi, [rip + .Lsd_epil]; mov esi, .Lsd_epil_end - .Lsd_epil; call emit_bytes
    mov edi, 0x58; call emit_u8             # pop rax (neg)
    mov edi, dword ptr [rsp + 28]; call cg_store_var_rax
    mov edi, 0x58; call emit_u8             # pop rax (val)
    mov edi, dword ptr [rsp + 24]; call cg_store_var_rax
    mov edi, 0x58; call emit_u8             # pop rax (sum)
    mov edi, dword ptr [rsp + 20]; call cg_store_var_rax
    mov edi, 0x08C48348; call emit_u32      # add rsp, 8 (drop saved text)
    mov edi, dword ptr [rsp + 20]; call cg_fact_kill
    mov edi, dword ptr [rsp + 24]; call cg_fact_kill
    mov edi, dword ptr [rsp + 28]; call cg_fact_kill
    pop rsi
    mov rdi, r12; call cg_loop_leave
    add rsp, 144
    pop r15
    pop r14
    pop r13
    pop rbx
    mov eax, 1
    ret
.Lsd_reject:
    add rsp, 144
    pop r15
    pop r14
    pop r13
    pop rbx
.Lsd_no:
    xor eax, eax
    ret
.Lsd_setup:
    mov rsi, qword ptr [rsp + 104]
    lea rdi, [rsi + rax]
    mov r9,  qword ptr [rsp + 96]           # sum
    mov rdx, qword ptr [rsp + 88]           # val
    mov r8,  qword ptr [rsp + 80]           # neg -> 0 or -1
    test r8, r8
    setne r8b
    movzx r8d, r8b
    neg r8
    movabs r10, 922337203685477579          # max val where val*10+9 <= i64.MAX
    mov eax, 0x50505050                     # 128 - '0'
    movd xmm2, eax
    pshufd xmm2, xmm2, 0
    mov eax, 0x89898989                     # -119 (pcmpgtb -> 0xFF iff non-digit)
    movd xmm3, eax
    pshufd xmm3, xmm3, 0
    mov eax, 0x2D2D2D2D                     # '-'
    movd xmm4, eax
    pshufd xmm4, xmm4, 0
.Lsd_setup_end:
.Lsd_set_d1:
    movd xmm5, eax
    pshufd xmm5, xmm5, 0
.Lsd_set_d1_end:
.Lsd_set_d2_reg:
    movd xmm6, eax
    pshufd xmm6, xmm6, 0
.Lsd_set_d2_reg_end:
.Lsd_set_d2:
    movd xmm0, eax
    pshufd xmm0, xmm0, 0
    movdqu xmmword ptr [rsp], xmm0
.Lsd_set_d2_end:
.Lsd_top:
    cmp rsi, rdi
    .byte 0x0F, 0x83                        # jae .Lsd_done (rel32)
.Lsd_top_end:
.Lsd_fchk1:
    mov rax, rdx
    or rax, r8
    .byte 0x0F, 0x85                        # jnz .Lsd_scalar (rel32)
.Lsd_fchk1_end:
.Lsd_f16_hdr:
    lea rax, [rsi + 18]
    cmp rax, rdi
    .byte 0x0F, 0x87                        # ja .Lsd_scalar (rel32)
.Lsd_f16_hdr_end:
.Lsd_f16_d1a:
    movdqu xmm0, xmmword ptr [rsi]
    movdqa xmm1, xmm0
    pcmpeqb xmm1, xmm5
.Lsd_f16_d1a_end:
.Lsd_f16_d2_reg:
    movdqa xmm7, xmm0
    pcmpeqb xmm7, xmm6
    por xmm1, xmm7
.Lsd_f16_d2_reg_end:
.Lsd_f16_pmov_d1:
    pmovmskb r11d, xmm1
.Lsd_f16_pmov_d1_end:
.Lsd_f16_d2:
    movdqu xmm1, xmmword ptr [rsp]
    pcmpeqb xmm1, xmm0
    pmovmskb eax, xmm1
    or r11d, eax
.Lsd_f16_d2_end:
.Lsd_f16_nmask:
    movdqa xmm1, xmm0
    paddb xmm1, xmm2
    pcmpgtb xmm1, xmm3
    pmovmskb eax, xmm1
    mov ecx, eax
    xor ecx, 0x4210
    mov ebx, r11d
    xor ebx, 0x4210
    or ecx, ebx
    test ecx, 0x7FFF
    .byte 0x75, 0                           # jnz .Lsd_chk_gen (rel8)
.Lsd_f16_nmask_end:
.Lsd_f16_3x4:
    mov eax, dword ptr [rsi]
    mov ebx, dword ptr [rsi + 5]
    mov ecx, dword ptr [rsi + 10]
    add eax, ebx
    add eax, ecx
    sub eax, 0x90909090
    mov ebx, eax
    and eax, 0x00FF00FF
    shr ebx, 8
    and ebx, 0x00FF00FF
    lea eax, [rax + rax * 4]
    lea eax, [rbx + rax * 2]
    imul eax, eax, 0x00640001
    shr eax, 16
    add r9, rax
.Lsd_f16_3x4_end:
.Lsd_f16_m1:
    pcmpeqb xmm0, xmm4
    pmovmskb r12d, xmm0
    test r11d, r11d
    .byte 0x0F, 0x84                        # jz .Lsd_scalar (rel32)
.Lsd_f16_m1_end:
.Lsd_f16_m2:
    mov ecx, r11d
    or ecx, r12d
    not ecx
    test eax, ecx
    .byte 0x0F, 0x85                        # jnz .Lsd_scalar (rel32)
.Lsd_f16_m2_end:
.Lsd_f16_m3:
    lea ecx, [r11 + r11 + 1]
    not ecx
    test r12d, ecx
    .byte 0x0F, 0x85                        # jnz .Lsd_scalar (rel32)
.Lsd_f16_m3_end:
.Lsd_in1:
    bsf ecx, r11d
    bt r12d, r13d
    sbb r8, r8
    mov rdx, r13
    sub rdx, r8
    mov eax, ecx
    sub eax, edx
    lea ebx, [rax - 1]
    cmp ebx, 3
    .byte 0x0F, 0x87                        # ja .Lsd_bail (rel32)
.Lsd_in1_end:
.Lsd_in2:
    mov edx, dword ptr [rsi + rdx]
    xor edx, 0x30303030
    lea r13d, [rcx + 1]
    mov ecx, eax
    shl ecx, 3
    neg ecx
    shl edx, cl
    mov ebx, edx
    and edx, 0x00FF00FF
    lea edx, [rdx + rdx * 4]
    shr ebx, 8
    and ebx, 0x00FF00FF
    lea edx, [rbx + rdx * 2]
    imul edx, edx, 0x00640001
    shr edx, 16
    xor rdx, r8
    sub rdx, r8
    add r9, rdx
.Lsd_in2_end:
.Lsd_in3:
    lea eax, [r11 - 1]
    and r11d, eax
.Lsd_in3_end:
.Lsd_f16_done:
    add rsi, r13
    xor edx, edx
    xor r8d, r8d
.Lsd_f16_done_end:
.Lsd_freset:
    xor edx, edx
    xor r8d, r8d
    inc rsi
.Lsd_freset_end:
.Lsd_sdig:
    movzx ecx, byte ptr [rsi]
    lea eax, [rcx - 48]
    cmp eax, 9
    .byte 0x0F, 0x87                        # ja .Lsd_not_digit (rel32)
.Lsd_sdig_end:
.Lsd_sfast_cmp:
    cmp rdx, r10
    .byte 0x77, 0                           # ja .Lsd_smul10 (rel8, patched dynamically)
.Lsd_sfast_cmp_end:
.Lsd_sfast_body:
    lea rdx, [rdx + rdx * 4]
    lea rdx, [rax + rdx * 2]
    inc rsi
.Lsd_sfast_body_end:
.Lsd_smul10:
    imul rdx, rdx, 10
.Lsd_smul10_end:
.Lsd_saddd:
    add rdx, rax
.Lsd_saddd_end:
.Lsd_smin:
    cmp ecx, 45
    .byte 0x75, 0                           # jne .Lsd_chk_delim (rel8)
.Lsd_smin_end:
.Lsd_epil:
    mov qword ptr [rsp + 96], r9
    mov qword ptr [rsp + 88], rdx
    and r8d, 1
    mov qword ptr [rsp + 80], r8
    add rsp, 24
    pop r13
    pop r12
    pop r11
    pop r10
    pop r9
    pop r8
    pop rbx
.Lsd_epil_end:

# cg_try_range_lcg(r12=range, r13=constant count or 0 for runtime) -> eax=1 if emitted.
# Match state = (state * A + B) & M, optionally followed by arr[i] = state.
# The array case needs every value. With just the assignment, compose steps
# by squaring to reach the final state in O(log N) time.
cg_try_range_lcg:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 88
    # [rsp+0]  = state_sym
    # [rsp+8]  = arr_sym
    # [rsp+16] = M (mask)
    # [rsp+24] = A1, [rsp+28] = B1
    # [rsp+32] = A2, [rsp+36] = B2
    # [rsp+40] = A3, [rsp+44] = B3
    # [rsp+48] = A4, [rsp+52] = B4
    # [rsp+56] = mul_node_ptr
    # [rsp+64] = add_node_ptr
    mov r15d, dword ptr [r12 + NODE_OFF_SYM]  # i_sym
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Llcg_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Llcg_no
    mov rbx, qword ptr [rax + NODE_OFF_A]   # s0
    cmp rbx, -1; je .Llcg_no
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_ASSIGN; jne .Llcg_no
    movsxd r14, dword ptr [rbx + NODE_OFF_NEXT] # s1
    cmp r14, -1
    je .Llcg_match
    cmp r13, 16; jl .Llcg_no
    cmp r13, 0x7FFFFFFF; ja .Llcg_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Llcg_no
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Llcg_no
    cmp dword ptr [r14 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Llcg_no
.Llcg_match:
    # Verify s0: state = ((state * A + B) & M)
    mov eax, dword ptr [rbx + NODE_OFF_SYM]
    cmp eax, r15d; je .Llcg_no
    cmp eax, CG_MAX_VARS; jae .Llcg_no
    cmp rax, qword ptr [rip + cg_par_acc_id]; je .Llcg_no
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + rax * 4], TY_I64; jne .Llcg_no
    mov qword ptr [rsp + 0], rax            # state_sym
    mov r8, qword ptr [rbx + NODE_OFF_A]
    cmp r8, -1; je .Llcg_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Llcg_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Llcg_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_AMP; jne .Llcg_no
    mov rcx, qword ptr [r8 + NODE_OFF_B]
    call cg_fold_literal; jc .Llcg_no
    mov dword ptr [rsp + 16], ecx           # M
    lea edx, [ecx + 1]
    test edx, ecx; jnz .Llcg_no             # require M = 2^b - 1
    mov r9, qword ptr [r8 + NODE_OFF_A]     # add_node
    cmp r9, -1; je .Llcg_no
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Llcg_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Llcg_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_PLUS; jne .Llcg_no
    mov qword ptr [rsp + 64], r9
    mov rcx, qword ptr [r9 + NODE_OFF_B]
    call cg_fold_literal; jc .Llcg_no
    mov dword ptr [rsp + 28], ecx           # B1
    mov r10, qword ptr [r9 + NODE_OFF_A]    # mul_node
    cmp r10, -1; je .Llcg_no
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_BINARY; jne .Llcg_no
    cmp dword ptr [r10 + NODE_OFF_AUX], TY_I64; jne .Llcg_no
    cmp dword ptr [r10 + NODE_OFF_EXTRA], TOK_STAR; jne .Llcg_no
    mov qword ptr [rsp + 56], r10
    mov rax, qword ptr [r10 + NODE_OFF_A]
    cmp rax, -1; je .Llcg_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Llcg_no
    mov ecx, dword ptr [rsp + 0]
    cmp dword ptr [rax + NODE_OFF_SYM], ecx; jne .Llcg_no
    mov rcx, qword ptr [r10 + NODE_OFF_B]
    call cg_fold_literal; jc .Llcg_no
    mov dword ptr [rsp + 24], ecx           # A1
    mov rdi, qword ptr [rip + cg_var_addr]
    mov rax, qword ptr [rsp]
    cmp byte ptr [rdi + rax], 0; jne .Llcg_no
    cmp r14, -1
    je .Llcg_scalar
    cmp qword ptr [rip + cg_has_addr], 0
    jne .Llcg_no
    # Verify s1: arr[i] = state (fixed [i64; ARR_LEN] with N <= ARR_LEN)
    mov eax, dword ptr [r14 + NODE_OFF_AUX]
    cmp al, TY_ARRAY_BASE + TY_I64; jne .Llcg_no
    shr eax, 16
    cmp r13, rax; ja .Llcg_no
    mov eax, dword ptr [r14 + NODE_OFF_SYM]
    mov qword ptr [rsp + 8], rax            # arr_sym
    mov rax, qword ptr [r14 + NODE_OFF_A]
    cmp rax, -1; je .Llcg_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Llcg_no
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Llcg_no
    mov rax, qword ptr [r14 + NODE_OFF_B]
    cmp rax, -1; je .Llcg_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Llcg_no
    mov ecx, dword ptr [rsp + 0]
    cmp dword ptr [rax + NODE_OFF_SYM], ecx; jne .Llcg_no

    # Precompute A2..A4, B2..B4 mod 2^b (via & M)
    mov r8d, dword ptr [rsp + 16]           # M
    mov r9d, dword ptr [rsp + 24]           # A1
    mov r10d, dword ptr [rsp + 28]          # B1
    mov eax, r9d; imul eax, r9d; and eax, r8d
    mov dword ptr [rsp + 32], eax           # A2
    mov edx, r9d; imul edx, r10d; add edx, r10d; and edx, r8d
    mov dword ptr [rsp + 36], edx           # B2
    imul eax, r9d; and eax, r8d
    mov dword ptr [rsp + 40], eax           # A3
    imul edx, r9d; add edx, r10d; and edx, r8d
    mov dword ptr [rsp + 44], edx           # B3
    imul eax, r9d; and eax, r8d
    mov dword ptr [rsp + 48], eax           # A4
    imul edx, r9d; add edx, r10d; and edx, r8d
    mov dword ptr [rsp + 52], edx           # B4

    # Emit: rdi = &arr[0], rax = state
    mov edi, dword ptr [rsp + 8]; call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp
    jmp .Llcg_first

.Llcg_scalar:
    test r13, r13
    jnz .Llcg_first
    # Evaluate the bound exactly once. Empty ranges leave the seed untouched.
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_expr
    mov edi, 1                              # rcx = count
    call cg_rax_take
    lea rdi, [rip + .Llcg_check]
    mov esi, .Llcg_check_end - .Llcg_check
    call emit_bytes
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi
    call emit_u32

.Llcg_first:
    mov edi, dword ptr [rsp + 0]; call cg_load_var_rax
    # Only the incoming state is unbounded. After masking, state, A and B
    # are below 2^31, so the product and sum always fit signed i64.
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, dword ptr [rsp + 24]; call emit_u32        # imul rax, rax, A1
    mov rdi, qword ptr [rsp + 56]
    mov esi, 1
    mov edx, TY_I64
    call cg_bin_check
    mov edi, 0x48; call emit_u8; mov edi, 0x05; call emit_u8
    mov edi, dword ptr [rsp + 28]; call emit_u32        # add rax, B1
    mov rdi, qword ptr [rsp + 64]
    mov esi, 0
    mov edx, TY_I64
    call cg_bin_check
    cmp r14, -1
    je .Llcg_jump                           # only the final low bits matter
    mov edi, 0x25; call emit_u8
    mov edi, dword ptr [rsp + 16]; call emit_u32        # and eax, M
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x07; call emit_u8 # mov [rdi], rax
    mov edi, 0x08C78348; call emit_u32                  # add rdi, 8

    # 4-way loop for (N - 1) / 4 chunks
    lea r14, [r13 - 1]
    mov edi, 0xB9; call emit_u8
    mov edi, r14d; shr edi, 2; call emit_u32            # mov ecx, (N-1)/4
    call cg_align_loop
    mov r15, qword ptr [rip + g_code_len]
    # imul edx, eax, A1 (69 D0 u32); imul esi, eax, A2 (69 F0 u32)
    mov edi, 0x69; call emit_u8; mov edi, 0xD0; call emit_u8; mov edi, dword ptr [rsp + 24]; call emit_u32
    mov edi, 0x69; call emit_u8; mov edi, 0xF0; call emit_u8; mov edi, dword ptr [rsp + 32]; call emit_u32
    # add edx, B1 (81 C2 u32); add esi, B2 (81 C6 u32)
    mov edi, 0x81; call emit_u8; mov edi, 0xC2; call emit_u8; mov edi, dword ptr [rsp + 28]; call emit_u32
    mov edi, 0x81; call emit_u8; mov edi, 0xC6; call emit_u8; mov edi, dword ptr [rsp + 36]; call emit_u32
    # and edx, M (81 E2 u32); and esi, M (81 E6 u32)
    mov edi, 0x81; call emit_u8; mov edi, 0xE2; call emit_u8; mov edi, dword ptr [rsp + 16]; call emit_u32
    mov edi, 0x81; call emit_u8; mov edi, 0xE6; call emit_u8; mov edi, dword ptr [rsp + 16]; call emit_u32
    # mov [rdi], rdx (48 89 17); mov [rdi+8], rsi (48 89 77 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x17; call emit_u8
    mov edi, 0x08778948; call emit_u32
    # imul edx, eax, A3 (69 D0 u32); imul eax, eax, A4 (69 C0 u32)
    mov edi, 0x69; call emit_u8; mov edi, 0xD0; call emit_u8; mov edi, dword ptr [rsp + 40]; call emit_u32
    mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8; mov edi, dword ptr [rsp + 48]; call emit_u32
    # add edx, B3 (81 C2 u32); add eax, B4 (05 u32)
    mov edi, 0x81; call emit_u8; mov edi, 0xC2; call emit_u8; mov edi, dword ptr [rsp + 44]; call emit_u32
    mov edi, 0x05; call emit_u8; mov edi, dword ptr [rsp + 52]; call emit_u32
    # and edx, M (81 E2 u32); and eax, M (25 u32)
    mov edi, 0x81; call emit_u8; mov edi, 0xE2; call emit_u8; mov edi, dword ptr [rsp + 16]; call emit_u32
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 16]; call emit_u32
    # mov [rdi+16], rdx (48 89 57 10); mov [rdi+24], rax (48 89 47 18)
    mov edi, 0x10578948; call emit_u32
    mov edi, 0x18478948; call emit_u32
    # add rdi, 32 (48 83 C7 20); dec ecx (FF C9); jnz loop
    mov edi, 0x20C78348; call emit_u32
    mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back

    # Scalar tail for (N - 1) & 3 elements (0..3)
    and r14d, 3
    jz .Llcg_store
    mov edi, 0xBE; call emit_u8; mov edi, r14d; call emit_u32 # mov esi, rem
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8; mov edi, dword ptr [rsp + 24]; call emit_u32
    mov edi, 0x05; call emit_u8; mov edi, dword ptr [rsp + 28]; call emit_u32
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 16]; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x07; call emit_u8
    mov edi, 0x08C78348; call emit_u32
    mov edi, 0xFF; call emit_u8; mov edi, 0xCE; call emit_u8
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back

    jmp .Llcg_store

.Llcg_jump:
    test r13, r13
    jz .Llcg_dynamic
    # For a known count, recover the multiplier and addend of the
    # composed affine map from its values at one and zero.
    xor eax, eax
    call .Llcg_const
    mov ebx, eax
    mov eax, 1
    call .Llcg_const
    sub eax, ebx
    mov r12d, eax
    mov edi, 0x69
    call emit_u8
    mov edi, 0xC0
    call emit_u8
    mov edi, r12d
    call emit_u32                           # imul eax, eax, multiplier
    mov edi, 0x05
    call emit_u8
    mov edi, ebx
    call emit_u32                           # add eax, addend
    jmp .Llcg_mask

.Llcg_dynamic:
    mov edi, 0xBA
    call emit_u8
    mov edi, dword ptr [rsp + 24]
    call emit_u32                           # mov edx, A
    mov edi, 0xBE
    call emit_u8
    mov edi, dword ptr [rsp + 28]
    call emit_u32                           # mov esi, B
    lea rdi, [rip + .Llcg_pow]
    mov esi, .Llcg_pow_end - .Llcg_pow
    call emit_bytes
.Llcg_mask:
    mov edi, 0x25
    call emit_u8
    mov edi, dword ptr [rsp + 16]
    call emit_u32                           # and eax, M
    test r13, r13
    jnz .Llcg_store
    mov edi, dword ptr [rsp]
    call cg_store_var_rax
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r15
    sub rax, 4
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax          # patch empty range
    mov qword ptr [rip + cg_rax_copy_end], -1
    mov edi, dword ptr [rsp]
    call cg_fact_kill                       # an empty range has no mask bound
    mov eax, 1
    jmp .Llcg_ret

.Llcg_store:
    mov edi, dword ptr [rsp + 0]; call cg_store_var_rax
    mov edi, dword ptr [rsp + 0]; xor esi, esi
    mov edx, dword ptr [rsp + 16]; call cg_fact_put
    mov eax, 1
    jmp .Llcg_ret
.Llcg_no:
    xor eax, eax
.Llcg_ret:
    add rsp, 88
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

.Llcg_check:
    test rcx, rcx
    .byte 0x0F, 0x8E                         # jle after loop
.Llcg_check_end:

# .Llcg_const(eax=seed, r13=count) -> eax = f^(count-1)(seed) mod 2^32.
# The same instruction sequence runs in the generated program when the
# count is dynamic. Low 32 bits suffice because M is a mask of <= 31 bits.
.Llcg_const:
    mov rcx, r13
    mov edx, dword ptr [rsp + 8 + 24]
    mov esi, dword ptr [rsp + 8 + 28]
.Llcg_pow:
    dec rcx
    jz .Llcg_pow_end
.Llcg_bit:
    # The ARM64 host's logical shift does not set the x86 carry flag.
    test ecx, 1
    jz .Llcg_square
    imul eax, edx
    add eax, esi
.Llcg_square:
    shr rcx, 1
    mov edi, esi
    imul esi, edx
    add esi, edi                            # f(f(x)) = A²*x + A*B + B
    imul edx, edx
    test rcx, rcx
    jnz .Llcg_bit
.Llcg_pow_end:
    ret

# cg_try_range_horner(r12=NODE_FOR_RANGE ptr, r13=N, rbx=dest s_sym, rax=RHS ptr) -> eax=1 if emitted
# 4-way Horner rolling hash for: for (const i of 0..N) { s = ((s * C + src[i]) & M); }
# where src is fixed [i64; ARR_LEN] (N <= ARR_LEN), Vec<i64>, or i64[] slice,
# C in [1, 2^31-1], M = 2^b - 1 (1 <= b <= 31).
# 100% overflow-safe: peels iter 0 with exact checks; each 4-element chunk guards
# (hi32(x0)|hi32(x1)|hi32(x2)|hi32(x3)) == 0 before 32-bit Horner, falling back to exact
# checked 4-element scalar steps otherwise. Vec/slice checks len >= N once with exact slow fallback.
cg_try_range_horner:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 96
    # [rsp+0]  = s_sym
    # [rsp+4]  = src_sym
    # [rsp+8]  = src_kind (0=fixed, 1=vec, 2=slice)
    # [rsp+12] = M
    # [rsp+16] = C1, [rsp+20] = C2, [rsp+24] = C4
    # [rsp+32] = mul_node_ptr
    # [rsp+40] = add_node_ptr
    # [rsp+48] = idx_node_ptr
    # [rsp+56] = slow_all_jcc_off (or -1)
    # [rsp+64] = slow4_jcc_off
    # [rsp+72] = done_jmp_off
    # [rsp+80] = L4_top
    # [rsp+88] = L_after4
    cmp r13, 16; jl .Lrh_no
    cmp r13, 0x7FFFFFFF; ja .Lrh_no
    cmp rbx, qword ptr [rip + cg_par_acc_id]; je .Lrh_no
    cmp qword ptr [rip + cg_has_addr], 0
    jne .Lrh_no
    # Match ((s * C + src[i]) & M)
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lrh_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lrh_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_AMP; jne .Lrh_no
    mov rcx, qword ptr [rax + NODE_OFF_B]
    call cg_fold_literal; jc .Lrh_no
    mov dword ptr [rsp + 12], ecx           # M
    lea edx, [ecx + 1]
    test edx, ecx; jnz .Lrh_no
    mov r8, qword ptr [rax + NODE_OFF_A]    # add_node
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lrh_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Lrh_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_PLUS; jne .Lrh_no
    mov qword ptr [rsp + 40], r8
    mov r9, qword ptr [r8 + NODE_OFF_A]     # mul_node
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Lrh_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Lrh_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_STAR; jne .Lrh_no
    mov qword ptr [rsp + 32], r9
    mov rcx, qword ptr [r9 + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lrh_no
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne .Lrh_no
    mov rcx, qword ptr [r9 + NODE_OFF_B]
    call cg_fold_literal; jc .Lrh_no
    mov dword ptr [rsp + 16], ecx           # C1
    mov eax, ecx; imul eax, ecx
    mov dword ptr [rsp + 20], eax           # C2
    imul eax, eax
    mov dword ptr [rsp + 24], eax           # C4
    # Match add_node.B == src[i]
    mov r10, qword ptr [r8 + NODE_OFF_B]
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INDEX; jne .Lrh_no
    cmp dword ptr [r10 + NODE_OFF_TYPE], TY_I64; jne .Lrh_no
    mov qword ptr [rsp + 48], r10
    mov rax, qword ptr [r10 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lrh_no
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp dword ptr [rax + NODE_OFF_SYM], edx; jne .Lrh_no
    mov ecx, dword ptr [r10 + NODE_OFF_SYM]
    cmp ecx, ebx; je .Lrh_no
    cmp ecx, edx; je .Lrh_no
    mov dword ptr [rsp + 0], ebx
    mov dword ptr [rsp + 4], ecx
    mov eax, dword ptr [r10 + NODE_OFF_AUX]
    cmp al, TY_ARRAY_BASE + TY_I64; je .Lrh_fixed
    cmp al, TY_VEC_BASE + TY_I64; je .Lrh_vec
    cmp al, TY_SLICE_BASE + TY_I64; je .Lrh_slice
    cmp al, TY_MSLICE_BASE + TY_I64; jne .Lrh_no
.Lrh_slice:
    mov dword ptr [rsp + 8], 2
    jmp .Lrh_emit
.Lrh_vec:
    mov dword ptr [rsp + 8], 1
    jmp .Lrh_emit
.Lrh_fixed:
    shr eax, 16
    cmp r13, rax; ja .Lrh_no
    mov dword ptr [rsp + 8], 0

.Lrh_emit:
    mov qword ptr [rsp + 56], -1
    mov eax, dword ptr [rsp + 8]
    test eax, eax; jnz .Lrh_load_dyn
    # Fixed array: rdi = &arr[0], rax = s
    mov edi, dword ptr [rsp + 4]; call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp
    mov edi, dword ptr [rsp + 0]; call cg_load_var_rax
    jmp .Lrh_peel
.Lrh_load_dyn:
    cmp eax, 1; jne .Lrh_load_slice
    # Vec<i64>: rsi = &vec -> rdi = [rsi] (ptr), rsi = [rsi+8] (len)
    mov edi, dword ptr [rsp + 4]; call cg_emit_vec_ptr_rsi
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x3E; call emit_u8 # mov rdi, [rsi]
    mov edi, 0x08768B48; call emit_u32                  # mov rsi, [rsi + 8]
    jmp .Lrh_dyn_chk
.Lrh_load_slice:
    mov edi, dword ptr [rsp + 4]; call cg_load_var_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, dword ptr [rsp + 4]; inc edi; call cg_load_var_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax
.Lrh_dyn_chk:
    mov edi, dword ptr [rsp + 0]; call cg_load_var_rax
    # cmp rsi, N (48 81 FE u32); jb .Lslow_all (0F 82 rel32)
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xFE; call emit_u8
    mov edi, r13d; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x82; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 56], rax
    xor edi, edi; call emit_u32

.Lrh_peel:
    # Iter 0: full checked s = (s * C1 + [rdi]) & M; rdi += 8
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, dword ptr [rsp + 16]; call emit_u32        # imul rax, rax, C1
    mov rdi, qword ptr [rsp + 32]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x48; call emit_u8; mov edi, 0x03; call emit_u8; mov edi, 0x07; call emit_u8 # add rax, [rdi]
    mov rdi, qword ptr [rsp + 40]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 12]; call emit_u32 # and eax, M
    mov edi, 0x08C78348; call emit_u32                  # add rdi, 8

    # 4-way loop: ecx = (N - 1) / 4
    lea r14, [r13 - 1]
    mov edi, 0xB9; call emit_u8
    mov edi, r14d; shr edi, 2; call emit_u32            # mov ecx, chunks
    call cg_align_loop
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 80], rax
    # Guard upper 32 bits of x0..x3 all zero:
    mov edi, 0x8B; call emit_u8; mov edi, 0x57; call emit_u8; mov edi, 0x04; call emit_u8 # mov edx, [rdi+4]
    mov edi, 0x0B; call emit_u8; mov edi, 0x57; call emit_u8; mov edi, 0x0C; call emit_u8 # or edx, [rdi+12]
    mov edi, 0x0B; call emit_u8; mov edi, 0x57; call emit_u8; mov edi, 0x14; call emit_u8 # or edx, [rdi+20]
    mov edi, 0x0B; call emit_u8; mov edi, 0x57; call emit_u8; mov edi, 0x1C; call emit_u8 # or edx, [rdi+28]
    mov edi, 0x0F; call emit_u8; mov edi, 0x85; call emit_u8 # jnz .Lslow_4
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 64], rax
    xor edi, edi; call emit_u32
    # Fast 4-way 32-bit Horner:
    mov edi, 0x8B; call emit_u8; mov edi, 0x17; call emit_u8 # mov edx, [rdi]
    mov edi, 0x8B; call emit_u8; mov edi, 0x77; call emit_u8; mov edi, 0x10; call emit_u8 # mov esi, [rdi+16]
    mov edi, 0x69; call emit_u8; mov edi, 0xD2; call emit_u8; mov edi, dword ptr [rsp + 16]; call emit_u32 # imul edx, C1
    mov edi, 0x69; call emit_u8; mov edi, 0xF6; call emit_u8; mov edi, dword ptr [rsp + 16]; call emit_u32 # imul esi, C1
    mov edi, 0x03; call emit_u8; mov edi, 0x57; call emit_u8; mov edi, 0x08; call emit_u8 # add edx, [rdi+8]
    mov edi, 0x03; call emit_u8; mov edi, 0x77; call emit_u8; mov edi, 0x18; call emit_u8 # add esi, [rdi+24]
    mov edi, 0x69; call emit_u8; mov edi, 0xD2; call emit_u8; mov edi, dword ptr [rsp + 20]; call emit_u32 # imul edx, C2
    mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8; mov edi, dword ptr [rsp + 24]; call emit_u32 # imul eax, C4
    mov edi, 0x01; call emit_u8; mov edi, 0xF2; call emit_u8 # add edx, esi
    mov edi, 0x01; call emit_u8; mov edi, 0xD0; call emit_u8 # add eax, edx
    mov edi, 0x20C78348; call emit_u32                  # add rdi, 32
    mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8 # dec ecx
    mov edi, 5; mov rsi, qword ptr [rsp + 80]; call cg_emit_jcc_back

    # L_after4: mask eax, then scalar checked tail for (N - 1) & 3
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 88], rax
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 12]; call emit_u32 # and eax, M
    and r14d, 3
    jz .Lrh_skip_cold
    mov edi, 0xBE; call emit_u8; mov edi, r14d; call emit_u32 # mov esi, rem
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, dword ptr [rsp + 16]; call emit_u32
    mov rdi, qword ptr [rsp + 32]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x48; call emit_u8; mov edi, 0x03; call emit_u8; mov edi, 0x07; call emit_u8
    mov rdi, qword ptr [rsp + 40]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 12]; call emit_u32
    mov edi, 0x08C78348; call emit_u32
    mov edi, 0xFF; call emit_u8; mov edi, 0xCE; call emit_u8
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back

.Lrh_skip_cold:
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 72], rax
    xor edi, edi; call emit_u32

    # Cold .Lslow_4: patch jnz from fast loop here
    mov rax, qword ptr [rip + g_code_len]
    mov r8, qword ptr [rsp + 64]
    lea r9, [r8 + 4]; sub rax, r9
    mov r10, qword ptr [rip + g_code_buf]
    mov dword ptr [r10 + r8], eax
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 12]; call emit_u32 # and eax, M
    mov edi, 0xBE; call emit_u8; mov edi, 4; call emit_u32 # mov esi, 4
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, dword ptr [rsp + 16]; call emit_u32
    mov rdi, qword ptr [rsp + 32]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x48; call emit_u8; mov edi, 0x03; call emit_u8; mov edi, 0x07; call emit_u8
    mov rdi, qword ptr [rsp + 40]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 12]; call emit_u32
    mov edi, 0x08C78348; call emit_u32
    mov edi, 0xFF; call emit_u8; mov edi, 0xCE; call emit_u8
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back
    mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8 # dec ecx
    mov edi, 5; mov rsi, qword ptr [rsp + 80]; call cg_emit_jcc_back
    mov rdi, qword ptr [rsp + 88]; call cg_emit_jmp_back

    # Cold .Lslow_all (for Vec/Slice when len < N)
    mov r8, qword ptr [rsp + 56]
    cmp r8, -1; je .Lrh_patch_done
    mov rax, qword ptr [rip + g_code_len]
    lea r9, [r8 + 4]; sub rax, r9
    mov r10, qword ptr [rip + g_code_buf]
    mov dword ptr [r10 + r8], eax
    mov edi, 0x31; call emit_u8; mov edi, 0xC9; call emit_u8 # xor ecx, ecx
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, dword ptr [rsp + 16]; call emit_u32
    mov rdi, qword ptr [rsp + 32]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xF1; call emit_u8 # cmp rcx, rsi
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xCA; call emit_u8 # mov rdx, rcx
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xF1; call emit_u8 # mov rcx, rsi
    mov rdi, qword ptr [rsp + 48]; call cg_set_loc
    mov edi, 0x72; mov esi, TRAP_INDEX; mov rdx, r14; call cg_emit_skip_trap_px
    mov edi, 0xCF040348; call emit_u32                  # add rax, [rdi + rcx*8]
    mov rdi, qword ptr [rsp + 40]; call cg_set_loc
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 12]; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC1; call emit_u8 # inc rcx
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xF9; call emit_u8
    mov edi, r13d; call emit_u32                        # cmp rcx, N
    mov edi, 2; mov rsi, r15; call cg_emit_jcc_back

.Lrh_patch_done:
    mov rax, qword ptr [rip + g_code_len]
    mov r8, qword ptr [rsp + 72]
    lea r9, [r8 + 4]; sub rax, r9
    mov r10, qword ptr [rip + g_code_buf]
    mov dword ptr [r10 + r8], eax
    mov edi, dword ptr [rsp + 0]; call cg_store_var_rax
    mov edi, dword ptr [rsp + 0]; xor esi, esi
    mov edx, dword ptr [rsp + 12]; call cg_fact_put
    mov eax, 1
    jmp .Lrh_ret
.Lrh_no:
    xor eax, eax
.Lrh_ret:
    add rsp, 96
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

# cg_try_range_cond_swap(rdi=NODE_FOR_RANGE ptr) -> eax=1 if branchless conditional slice swap emitted
# Matches: for (const i of start..end) { if (a[i] <cmp> piv) { let t = a[i]; a[i] = a[p]; a[p] = t; p += 1; } }
# (and symmetric swap order `let t = a[p]; a[p] = a[i]; a[i] = t;`).
# Pre-guards 0 <= start < end <= a.len and 0 <= p && end - start <= a.len - p (proving all a[i], a[p]
# in bounds and p + 1 overflow-free), falling back to exact checked branchy loop otherwise.
cg_try_range_cond_swap:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 96
    # [rsp+0]  = i_sym,  [rsp+4]  = i_reg
    # [rsp+8]  = p_sym,  [rsp+12] = p_reg
    # [rsp+16] = ptr_reg,[rsp+20] = len_reg
    # [rsp+24] = piv_reg,[rsp+28] = end_reg
    # [rsp+32] = end_direct (1 if end is unmodified ident in end_reg, else 0)
    # [rsp+36] = cmov_cond_cc (0x4x), [rsp+40] = cmov_inv_cc (0x4x)
    # [rsp+48..79] = 4 guard patch offsets to .Lslow
    # [rsp+80] = done_jge_off
    # [rsp+88] = fast_done_jmp_off
    mov r12, rdi
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lrcs_no
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lrcs_no # exclusive .. only
    cmp qword ptr [rip + cg_has_addr], 0
    jne .Lrcs_no
    # i_reg must be in register
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov dword ptr [rsp + 0], eax
    mov edi, eax; call cg_get_var_loc
    test eax, eax; js .Lrcs_no
    mov dword ptr [rsp + 4], eax
    # Body must be a block with a single NODE_IF (no else)
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Lrcs_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lrcs_no
    mov rbx, qword ptr [rax + NODE_OFF_A]
    cmp rbx, -1; je .Lrcs_no
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IF; jne .Lrcs_no
    cmp dword ptr [rbx + NODE_OFF_NEXT], -1; jne .Lrcs_no
    cmp qword ptr [rbx + NODE_OFF_C], -1; jne .Lrcs_no
    # Condition: a[i] <cmp> piv (i64)
    mov r13, qword ptr [rbx + NODE_OFF_A]
    cmp r13, -1; je .Lrcs_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY; jne .Lrcs_no
    cmp dword ptr [r13 + NODE_OFF_AUX], TY_I64; jne .Lrcs_no
    mov edx, dword ptr [r13 + NODE_OFF_EXTRA]
    cmp edx, TOK_EQ; jb .Lrcs_no
    cmp edx, TOK_GE; ja .Lrcs_no
    # Map cmp op -> cmov_cond_cc & cmov_inv_cc
    mov ecx, 0x44; mov eax, 0x45; cmp edx, TOK_EQ;  je 1f
    mov ecx, 0x45; mov eax, 0x44; cmp edx, TOK_NEQ; je 1f
    mov ecx, 0x4C; mov eax, 0x4D; cmp edx, TOK_LT;  je 1f
    mov ecx, 0x4E; mov eax, 0x4F; cmp edx, TOK_LE;  je 1f
    mov ecx, 0x4F; mov eax, 0x4E; cmp edx, TOK_GT;  je 1f
    mov ecx, 0x4D; mov eax, 0x4C
1:  mov dword ptr [rsp + 36], ecx
    mov dword ptr [rsp + 40], eax
    # LHS of cmp must be a[i] where a is register-allocated i64[] slice
    mov r14, qword ptr [r13 + NODE_OFF_A]
    cmp r14, -1; je .Lrcs_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INDEX; jne .Lrcs_no
    cmp dword ptr [r14 + NODE_OFF_TYPE], TY_I64; jne .Lrcs_no
    mov rdi, r14; call cg_try_slice8_info
    test eax, eax; jz .Lrcs_no
    mov dword ptr [rsp + 16], ecx           # ptr_reg
    mov dword ptr [rsp + 20], edx           # len_reg
    mov r15d, dword ptr [r14 + NODE_OFF_SYM] # a_sym
    mov rax, qword ptr [r14 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lrcs_no
    mov ecx, dword ptr [rsp + 0]
    cmp dword ptr [rax + NODE_OFF_SYM], ecx; jne .Lrcs_no
    # RHS of cmp must be i64 ident `piv` in a register
    mov rax, qword ptr [r13 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lrcs_no
    mov r8d, dword ptr [rax + NODE_OFF_SYM] # piv_sym
    cmp r8d, ecx; je .Lrcs_no
    push r8
    mov edi, r8d; call cg_get_var_loc
    pop r8
    test eax, eax; js .Lrcs_no
    mov dword ptr [rsp + 24], eax           # piv_reg

    # Inspect then-block: exact 4 stmts s0, s1, s2, s3
    mov rax, qword ptr [rbx + NODE_OFF_B]
    cmp rax, -1; je .Lrcs_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lrcs_no
    mov r9, qword ptr [rax + NODE_OFF_A]    # s0: let tmp = a[u]
    cmp r9, -1; je .Lrcs_no
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_LET; jne .Lrcs_no
    movsxd r10, dword ptr [r9 + NODE_OFF_NEXT] # s1: a[u] = a[v]
    cmp r10, -1; je .Lrcs_no
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lrcs_no
    cmp dword ptr [r10 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lrcs_no
    cmp dword ptr [r10 + NODE_OFF_SYM], r15d; jne .Lrcs_no
    movsxd r11, dword ptr [r10 + NODE_OFF_NEXT] # s2: a[v] = tmp
    cmp r11, -1; je .Lrcs_no
    shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lrcs_no
    cmp dword ptr [r11 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lrcs_no
    cmp dword ptr [r11 + NODE_OFF_SYM], r15d; jne .Lrcs_no
    movsxd r13, dword ptr [r11 + NODE_OFF_NEXT] # s3: p = p + 1
    cmp r13, -1; je .Lrcs_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_NEXT], -1; jne .Lrcs_no
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lrcs_no
    # Verify s3: p = p + 1 (TY_I64)
    mov ecx, dword ptr [r13 + NODE_OFF_SYM] # p_sym
    cmp ecx, dword ptr [rsp + 0]; je .Lrcs_no # p != i
    cmp ecx, r8d; je .Lrcs_no               # p != piv
    mov dword ptr [rsp + 8], ecx
    mov rdx, qword ptr [r13 + NODE_OFF_A]
    cmp rdx, -1; je .Lrcs_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BINARY; jne .Lrcs_no
    cmp dword ptr [rdx + NODE_OFF_AUX], TY_I64; jne .Lrcs_no
    cmp dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS; jne .Lrcs_no
    mov rax, qword ptr [rdx + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lrcs_no
    cmp dword ptr [rax + NODE_OFF_SYM], ecx; jne .Lrcs_no
    mov rax, qword ptr [rdx + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lrcs_no
    cmp qword ptr [rax + NODE_OFF_A], 1; jne .Lrcs_no
    # Verify s0, s1, s2 form a valid swap of a[i] and a[p]:
    # s0.A = NODE_INDEX(a, u_sym), s1.A = u_sym, s1.B = NODE_INDEX(a, v_sym),
    # s2.A = v_sym, s2.B = IDENT(tmp_sym), and {u_sym, v_sym} == {i_sym, p_sym}.
    mov r14d, dword ptr [r9 + NODE_OFF_SYM] # tmp_sym
    mov rax, qword ptr [r9 + NODE_OFF_A]
    cmp rax, -1; je .Lrcs_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX; jne .Lrcs_no
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Lrcs_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lrcs_no
    mov edx, dword ptr [rax + NODE_OFF_SYM] # u_sym
    # s1.A == u_sym
    mov rax, qword ptr [r10 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lrcs_no
    cmp dword ptr [rax + NODE_OFF_SYM], edx; jne .Lrcs_no
    # s1.B == a[v_sym]
    mov rax, qword ptr [r10 + NODE_OFF_B]
    cmp rax, -1; je .Lrcs_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX; jne .Lrcs_no
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Lrcs_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lrcs_no
    mov esi, dword ptr [rax + NODE_OFF_SYM] # v_sym
    # s2.A == v_sym, s2.B == tmp_sym
    mov rax, qword ptr [r11 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lrcs_no
    cmp dword ptr [rax + NODE_OFF_SYM], esi; jne .Lrcs_no
    mov rax, qword ptr [r11 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lrcs_no
    cmp dword ptr [rax + NODE_OFF_SYM], r14d; jne .Lrcs_no
    # Check {u_sym, v_sym} == {i_sym, p_sym}
    mov eax, dword ptr [rsp + 0]            # i_sym
    cmp edx, eax; jne 2f
    cmp esi, ecx; jne .Lrcs_no
    jmp 3f
2:  cmp edx, ecx; jne .Lrcs_no
    cmp esi, eax; jne .Lrcs_no
3:  # Check p_reg in register & distinct from i/piv/ptr/len
    mov edi, ecx; call cg_get_var_loc
    test eax, eax; js .Lrcs_no
    mov dword ptr [rsp + 12], eax           # p_reg
    cmp eax, dword ptr [rsp + 4]; je .Lrcs_no
    cmp eax, dword ptr [rsp + 24]; je .Lrcs_no
    cmp eax, dword ptr [rsp + 16]; je .Lrcs_no
    cmp eax, dword ptr [rsp + 20]; je .Lrcs_no
    # Determine end_reg: direct if end is unmodified ident (not i, not p) in reg, else hidden end var
    mov dword ptr [rsp + 32], 0
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 4f
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, dword ptr [rsp + 0]; je 4f
    cmp edi, dword ptr [rsp + 8]; je 4f
    call cg_get_var_loc
    test eax, eax; js 4f
    mov dword ptr [rsp + 28], eax
    mov dword ptr [rsp + 32], 1
    jmp 5f
4:  mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax; call cg_get_var_loc
    test eax, eax; js .Lrcs_no
    mov dword ptr [rsp + 28], eax
5:  # Emit start -> i, and end -> end_var if !end_direct
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, dword ptr [rsp + 0]; call cg_store_var_rax
    cmp dword ptr [rsp + 32], 0; jne 6f
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; call cg_store_var_rax
6:  mov rdi, r12; call cg_loop_enter
    push rax
    # cmp i_reg, end_reg; jge .Ldone
    mov edi, dword ptr [rsp + 12]           # rsp+4 shifted by +8!
    mov esi, dword ptr [rsp + 36]           # rsp+28 shifted by +8!
    call emit_cmp_rr
    mov edi, 0x0F; call emit_u8; mov edi, 0x8D; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 88], rax           # [rsp+80] shifted by +8
    xor edi, edi; call emit_u32
    # Safety guard:
    # (1) test i_reg, i_reg; js .Lslow
    mov r8d, dword ptr [rsp + 12]           # i_reg
    lea rcx, [rip + .Lreg_hi]; movzx eax, byte ptr [rcx + r8]
    mov edx, eax; shl eax, 2; or eax, edx; or eax, 0x48
    mov edi, eax; call emit_u8
    mov edi, 0x85; call emit_u8
    lea rcx, [rip + .Lreg_r3]; movzx eax, byte ptr [rcx + r8]
    mov edx, eax; shl eax, 3; or eax, edx; or eax, 0xC0
    mov edi, eax; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x88; call emit_u8 # js
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 56], rax
    xor edi, edi; call emit_u32
    # (2) cmp end_reg, len_reg; ja .Lslow
    mov edi, dword ptr [rsp + 36]; mov esi, dword ptr [rsp + 28]; call emit_cmp_rr
    mov edi, 0x0F; call emit_u8; mov edi, 0x87; call emit_u8 # ja
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 64], rax
    xor edi, edi; call emit_u32
    # (3) cmp p_reg, len_reg; jae .Lslow
    mov edi, dword ptr [rsp + 20]; mov esi, dword ptr [rsp + 28]; call emit_cmp_rr
    mov edi, 0x0F; call emit_u8; mov edi, 0x83; call emit_u8 # jae
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 72], rax
    xor edi, edi; call emit_u32
    # (4) count = end - i; avail = len - p; cmp count, avail; ja .Lslow
    mov edi, 0x8B; mov esi, dword ptr [rsp + 36]; xor edx, edx; call emit_rex_op_rm # mov rax, end
    mov edi, 0x2B; mov esi, dword ptr [rsp + 12]; xor edx, edx; call emit_rex_op_rm # sub rax, i
    mov edi, 0x8B; mov esi, dword ptr [rsp + 28]; mov edx, 1;   call emit_rex_op_rm # mov rcx, len
    mov edi, 0x2B; mov esi, dword ptr [rsp + 20]; mov edx, 1;   call emit_rex_op_rm # sub rcx, p
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xC8; call emit_u8 # cmp rax, rcx
    mov edi, 0x0F; call emit_u8; mov edi, 0x87; call emit_u8 # ja
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 80], rax
    xor edi, edi; call emit_u32

    # Fast branchless CMOV loop!
    call cg_align_loop
    mov r14, qword ptr [rip + g_code_len]
    lea r8, [rip + .Lreg_hw]
    mov eax, dword ptr [rsp + 24]; movzx r15d, byte ptr [r8 + rax] # ptr_hw
    mov eax, dword ptr [rsp + 12]; movzx ebx,  byte ptr [r8 + rax] # i_hw
    mov eax, dword ptr [rsp + 20]; movzx r13d, byte ptr [r8 + rax] # p_hw
    # mov rax, [ptr + i*8]
    mov edi, 0x8B; xor esi, esi; mov edx, r15d; mov ecx, ebx; call emit_sib8_op
    # mov rdx, [ptr + p*8]
    mov edi, 0x8B; mov esi, 2; mov edx, r15d; mov ecx, r13d; call emit_sib8_op
    # mov rcx, rdx (48 89 D1); mov rsi, rax (48 89 C6)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xD1; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    # cmp rax, piv_reg
    mov edi, 0x3B; mov esi, dword ptr [rsp + 32]; xor edx, edx; call emit_rex_op_rm
    # cmov<inv> rcx, rax (48 0F <inv> C8); cmov<inv> rsi, rdx (48 0F <inv> F2)
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8
    mov edi, dword ptr [rsp + 48]; call emit_u8; mov edi, 0xC8; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8
    mov edi, dword ptr [rsp + 48]; call emit_u8; mov edi, 0xF2; call emit_u8
    # mov [ptr + i*8], rcx; mov [ptr + p*8], rsi
    mov edi, 0x89; mov esi, 1; mov edx, r15d; mov ecx, ebx;  call emit_sib8_op
    mov edi, 0x89; mov esi, 6; mov edx, r15d; mov ecx, r13d; call emit_sib8_op
    # lea rdi, [p + 1] (preserves flags!)
    mov edi, r13d; shr edi, 3; or edi, 0x48; call emit_u8
    mov edi, 0x8D; call emit_u8
    mov eax, r13d; and eax, 7
    cmp eax, 4; jne 7f
    mov edi, 0x7C; call emit_u8; mov edi, 0x24; call emit_u8; mov edi, 0x01; call emit_u8
    jmp 8f
7:  or eax, 0x78; mov edi, eax; call emit_u8; mov edi, 0x01; call emit_u8
8:  # cmov<cond> p, rdi
    mov edi, r13d; shr edi, 3; shl edi, 2; or edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, dword ptr [rsp + 44]; call emit_u8
    mov edi, r13d; and edi, 7; shl edi, 3; or edi, 0xC7; call emit_u8
    # add i_reg, 1; cmp i_reg, end_reg; jl fast_loop
    mov edi, dword ptr [rsp + 12]; mov esi, 1; call emit_add_reg_imm
    mov edi, dword ptr [rsp + 12]; mov esi, dword ptr [rsp + 36]; call emit_cmp_rr
    mov edi, 0xC; mov rsi, r14; call cg_emit_jcc_back
    # jmp .Ldone
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 96], rax           # [rsp+88] shifted by +8
    xor edi, edi; call emit_u32

    # Cold .Lslow checked fallback loop: patch all 4 guard jumps here
    mov r14, qword ptr [rip + g_code_len]
    mov r10, qword ptr [rip + g_code_buf]
    xor ecx, ecx
9:  cmp ecx, 4; jae 10f
    mov r8, qword ptr [rsp + 56 + rcx * 8]
    mov rax, r14; lea r9, [r8 + 4]; sub rax, r9
    mov dword ptr [r10 + r8], eax
    inc ecx
    jmp 9b
10: mov r15, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call cg_emit_block
    mov edi, dword ptr [rsp + 12]; mov esi, 1; call emit_add_reg_imm
    mov edi, dword ptr [rsp + 12]; mov esi, dword ptr [rsp + 36]; call emit_cmp_rr
    mov edi, 0xC; mov rsi, r15; call cg_emit_jcc_back

    # .Ldone: patch done_jge and fast_done_jmp here
    mov r14, qword ptr [rip + g_code_len]
    mov r10, qword ptr [rip + g_code_buf]
    mov r8, qword ptr [rsp + 88]
    mov rax, r14; lea r9, [r8 + 4]; sub rax, r9
    mov dword ptr [r10 + r8], eax
    mov r8, qword ptr [rsp + 96]
    mov rax, r14; lea r9, [r8 + 4]; sub rax, r9
    mov dword ptr [r10 + r8], eax
    pop rsi                                 # cg_loop_enter save
    mov rdi, r12; call cg_loop_leave
    mov edi, dword ptr [rsp + 8]; call cg_fact_kill
    mov edi, dword ptr [rsp + 0]; call cg_fact_kill
    call cg_bchk_clear
    mov eax, 1
    jmp .Lrcs_ret
.Lrcs_no:
    xor eax, eax
.Lrcs_ret:
    add rsp, 96
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

# cg_try_str_hash(rdi=NODE_FOR_RANGE ptr) -> eax=1 if SSE2 8-byte ASCII range-add + Horner hash emitted
# Matches:
#   for (const i of start..end) {
#       let c = (text[i] as i64);
#       [optional: if ((c >= LO) && (c <= HI)) { c = c +/- DELTA; }]
#       s = (((s * C) + c) & M);
#   }
# where start >= 0, end = text.len() or a constant >= start + 16,
# 1 <= C <= 32767, M = 2^b - 1 (1 <= b <= 31),
# 0 <= LO <= HI <= 255, HI - LO <= 127, 0 <= LO+DELTA, HI+DELTA <= 255.
# Hoists strlen(text) >= end once (exact checked fallback otherwise), peels iter 0 with full
# signed overflow checks, then runs 8-byte SSE2 (xmm0..xmm5) + pmaddwd Horner loop.
cg_try_str_hash:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 112
    # [rsp+0]  = start (u64), [rsp+8]  = end (u64), [rsp+16] = count N
    # [rsp+24] = text_sym, [rsp+28] = c_sym, [rsp+32] = s_sym, [rsp+36] = has_range (0/1)
    # [rsp+40] = LO, [rsp+44] = width (HI-LO), [rsp+48] = DELTA (i32), [rsp+52] = M
    # [rsp+56] = C1, [rsp+60] = C2, [rsp+64] = C4, [rsp+68] = C8
    # [rsp+72] = mul_node_ptr, [rsp+80] = add_node_ptr
    # [rsp+88] = slow or tail fixup, [rsp+96] = done fixup, [rsp+104] = store fixup
    mov r12, rdi
    cmp qword ptr [rip + g_target], TARGET_X86_64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; jne .Lsh_no
1:  test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lsh_no
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lsh_no
    cmp qword ptr [rip + cg_has_addr], 0
    jne .Lsh_no
    # A nonnegative literal start. The end may be the same string's length.
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lsh_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lsh_no
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lsh_no
    mov r14, qword ptr [rax + NODE_OFF_A]
    test r14, r14; js .Lsh_no
    cmp r14, 0x7FFFFFFF; ja .Lsh_no
    mov qword ptr [rsp + 0], r14
    mov rdi, r12; call cg_fr_const_end
    test eax, eax; jnz .Lsh_literal_end
    # cg_str_range records immutable strings indexed by this counter.
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lsh_no
    cmp qword ptr [rip + cg_guard], 0; jne .Lsh_no
    cmp qword ptr [rip + cg_inl_active], 0; jne .Lsh_no
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lsh_no
    mov rcx, qword ptr [rip + cg_str_range]
    mov edx, dword ptr [rcx + rax * 4]
    test edx, edx; je .Lsh_no
    dec edx
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lsh_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LEN; jne .Lsh_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Lsh_no
    cmp dword ptr [rax + NODE_OFF_SYM], edx; jne .Lsh_no
    mov qword ptr [rsp + 8], rdx            # expected string symbol
    mov qword ptr [rsp + 16], -1            # dynamic length
    jmp .Lsh_body
.Lsh_literal_end:
    cmp rdx, 0x7FFFFFFF; ja .Lsh_no
    mov qword ptr [rsp + 8], rdx
    sub rdx, r14
    cmp rdx, 16; jl .Lsh_no
    mov qword ptr [rsp + 16], rdx           # N = end - start
.Lsh_body:
    # Body block: s0 = let c = (text[i] as i64)
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Lsh_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lsh_no
    mov rbx, qword ptr [rax + NODE_OFF_A]
    cmp rbx, -1; je .Lsh_no
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_LET; jne .Lsh_no
    mov r15d, dword ptr [rbx + NODE_OFF_SYM] # c_sym
    mov dword ptr [rsp + 28], r15d
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1; je .Lsh_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CAST; jne .Lsh_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TY_I64; jne .Lsh_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_U8; jne .Lsh_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lsh_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX; jne .Lsh_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Lsh_no
    mov ecx, dword ptr [rax + NODE_OFF_SYM] # text_sym
    cmp qword ptr [rsp + 16], -1; jne 2f
    cmp ecx, dword ptr [rsp + 8]; jne .Lsh_no
2:  mov dword ptr [rsp + 24], ecx
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsh_no
    mov edx, dword ptr [r12 + NODE_OFF_SYM] # i_sym
    cmp dword ptr [rax + NODE_OFF_SYM], edx; jne .Lsh_no
    # Next stmt: either optional NODE_IF range-add or final NODE_ASSIGN
    mov dword ptr [rsp + 36], 0
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    cmp rbx, -1; je .Lsh_no
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IF; jne .Lsh_chk_asg
    # Match optional `if ((c >= LO) && (c <= HI)) { c = c +/- DELTA; }`
    cmp qword ptr [rbx + NODE_OFF_C], -1; jne .Lsh_no
    mov r8, qword ptr [rbx + NODE_OFF_A]
    cmp r8, -1; je .Lsh_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lsh_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_AND; jne .Lsh_no
    mov rdi, r8
    call cg_local_range
    cmp rax, -1; je .Lsh_no
    cmp ecx, r15d; jne .Lsh_no
    cmp r8, 255; ja .Lsh_no
    cmp rdx, 255; ja .Lsh_no
    mov r10, r8
    mov r11, rdx
    mov rdx, r11; sub rdx, r10
    cmp rdx, 127; ja .Lsh_no                # width <= 127 for signed pcmpgtb
    mov dword ptr [rsp + 40], r10d          # LO
    mov dword ptr [rsp + 44], edx           # width
    # Then-block: single `c = c +/- DELTA`
    mov rax, qword ptr [rbx + NODE_OFF_B]
    cmp rax, -1; je .Lsh_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lsh_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lsh_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Lsh_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Lsh_no
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Lsh_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lsh_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lsh_no
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS; je 6f
    cmp ecx, TOK_MINUS; jne .Lsh_no
6:  mov rdx, qword ptr [rax + NODE_OFF_A]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lsh_no
    cmp dword ptr [rdx + NODE_OFF_SYM], r15d; jne .Lsh_no
    mov rdx, qword ptr [rax + NODE_OFF_B]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne .Lsh_no
    test dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lsh_no
    mov rax, qword ptr [rdx + NODE_OFF_A]
    cmp ecx, TOK_MINUS; jne 7f
    neg rax
7:  # Verify 0 <= LO + DELTA && HI + DELTA <= 255 (exact u8 arithmetic!)
    mov rdx, r10; add rdx, rax
    test rdx, rdx; js .Lsh_no
    cmp rdx, 255; ja .Lsh_no
    mov rdx, r11; add rdx, rax
    test rdx, rdx; js .Lsh_no
    cmp rdx, 255; ja .Lsh_no
    mov dword ptr [rsp + 48], eax           # DELTA (signed i32)
    mov dword ptr [rsp + 36], 1
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    cmp rbx, -1; je .Lsh_no
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]

.Lsh_chk_asg:
    # Final stmt must be last stmt: s = ((s * C + c) & M)
    cmp dword ptr [rbx + NODE_OFF_NEXT], -1; jne .Lsh_no
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_ASSIGN; jne .Lsh_no
    mov r14d, dword ptr [rbx + NODE_OFF_SYM] # s_sym
    cmp r14d, r15d; je .Lsh_no
    cmp r14d, dword ptr [rsp + 24]; je .Lsh_no
    cmp r14d, dword ptr [r12 + NODE_OFF_SYM]; je .Lsh_no
    cmp r14, qword ptr [rip + cg_par_acc_id]; je .Lsh_no
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + r14 * 4], TY_I64; jne .Lsh_no
    mov dword ptr [rsp + 32], r14d
    mov rax, qword ptr [rbx + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lsh_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lsh_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_AMP; jne .Lsh_no
    mov rcx, qword ptr [rax + NODE_OFF_B]
    call cg_fold_literal; jc .Lsh_no
    mov dword ptr [rsp + 52], ecx           # M
    lea edx, [ecx + 1]
    test edx, ecx; jnz .Lsh_no
    mov r8, qword ptr [rax + NODE_OFF_A]    # add_node
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lsh_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Lsh_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_PLUS; jne .Lsh_no
    mov qword ptr [rsp + 80], r8
    mov r9, qword ptr [r8 + NODE_OFF_A]     # mul_node
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Lsh_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Lsh_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_STAR; jne .Lsh_no
    mov qword ptr [rsp + 72], r9
    mov rcx, qword ptr [r9 + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lsh_no
    cmp dword ptr [rcx + NODE_OFF_SYM], r14d; jne .Lsh_no
    mov rcx, qword ptr [r9 + NODE_OFF_B]
    call cg_fold_literal; jc .Lsh_no
    cmp ecx, 32767; ja .Lsh_no              # must fit in signed i16 for pmaddwd
    mov dword ptr [rsp + 56], ecx           # C1
    mov eax, ecx; imul eax, ecx; mov dword ptr [rsp + 60], eax # C2
    imul eax, eax; mov dword ptr [rsp + 64], eax # C4
    imul eax, eax; mov dword ptr [rsp + 68], eax # C8
    mov rcx, qword ptr [r8 + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lsh_no
    cmp dword ptr [rcx + NODE_OFF_SYM], r15d; jne .Lsh_no

    # Emit hoisted strlen check: rdi = text_ptr; rax = strlen(rdi); cmp rax, end; jb .Lslow_all
    mov rdi, r12; call cg_loop_enter
    push rax                                # shifts rsp by +8!
    mov edi, dword ptr [rsp + 32]; call cg_load_var_rax # text_sym at [rsp+24]+8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    call cg_emit_str_length                 # rax = strlen(rdi), rdi preserved
    cmp qword ptr [rsp + 24], -1; jne .Lsh_check_end
    # Skip all work for empty ranges, including seed overflow checks.
    # rcx tracks bytes after the first checked iteration, even for
    # strings longer than 4 GiB. Each load needs that many bytes left.
    lea rdi, [rip + .Lsh_count]
    mov esi, .Lsh_count_end - .Lsh_count; call emit_bytes
    mov edi, dword ptr [rsp + 8]; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x86; call emit_u8 # jbe done
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 104], rax
    xor edi, edi; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8
    jmp .Lsh_fast
.Lsh_check_end:
    mov edi, 0x48; call emit_u8; mov edi, 0x3D; call emit_u8
    mov edi, dword ptr [rsp + 16]; call emit_u32 # cmp rax, end ([rsp+8]+8)
    mov edi, 0x0F; call emit_u8; mov edi, 0x82; call emit_u8 # jb .Lslow_all
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 96], rax           # [rsp+88]+8
    xor edi, edi; call emit_u32

.Lsh_fast:
    # Fast path: rdi = text + start, rax = s
    mov eax, dword ptr [rsp + 8]            # start ([rsp+0]+8)
    test eax, eax; jz 11f
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, dword ptr [rsp + 8]; call emit_u32 # add rdi, start
11: mov edi, dword ptr [rsp + 40]; call cg_load_var_rax # s_sym ([rsp+32]+8)

    # Peel iter 0 (full checked s * C1 + c0)
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0x17; call emit_u8 # movzx edx, byte [rdi]
    cmp dword ptr [rsp + 44], 0; je 12f     # has_range ([rsp+36]+8)
    mov edi, 0x89; call emit_u8; mov edi, 0xD6; call emit_u8 # mov esi, edx
    mov edi, 0x81; call emit_u8; mov edi, 0xEE; call emit_u8; mov edi, dword ptr [rsp + 48]; call emit_u32 # sub esi, LO
    mov edi, 0x81; call emit_u8; mov edi, 0xFE; call emit_u8; mov edi, dword ptr [rsp + 52]; call emit_u32 # cmp esi, width
    mov edi, 0x8D; call emit_u8; mov edi, 0xB2; call emit_u8; mov edi, dword ptr [rsp + 56]; call emit_u32 # lea esi, [rdx+DELTA]
    mov edi, 0x0F; call emit_u8; mov edi, 0x46; call emit_u8; mov edi, 0xD6; call emit_u8 # cmovbe edx, esi
12: mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, dword ptr [rsp + 64]; call emit_u32 # imul rax, rax, C1 ([rsp+56]+8)
    mov rdi, qword ptr [rsp + 80]; call cg_set_loc # mul_node ([rsp+72]+8)
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xD0; call emit_u8 # add rax, rdx
    mov rdi, qword ptr [rsp + 88]; call cg_set_loc # add_node ([rsp+80]+8)
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 60]; call emit_u32 # and eax, M ([rsp+52]+8)
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC7; call emit_u8 # inc rdi

    # Setup SSE2 constants in xmm2..xmm5 (caller-saved on all x64 ABIs)
    # xmm4 = [C1, 1, C1, 1, C1, 1, C1, 1]
    mov edi, 0xBE; call emit_u8
    mov edi, dword ptr [rsp + 64]; or edi, 0x00010000; call emit_u32 # mov esi, (1<<16)|C1
    mov edi, 0xE66E0F66; call emit_u32      # movd xmm4, esi
    mov edi, 0xE4700F66; call emit_u32; xor edi, edi; call emit_u8 # pshufd xmm4, xmm4, 0
    cmp dword ptr [rsp + 44], 0; je 13f
    # xmm2 = splat((LO + 128) & 0xFF)
    mov edi, 0xBE; call emit_u8
    mov edi, dword ptr [rsp + 48]; add edi, 128; and edi, 0xFF; imul edi, edi, 0x01010101; call emit_u32
    mov edi, 0xD66E0F66; call emit_u32      # movd xmm2, esi
    mov edi, 0xD2700F66; call emit_u32; xor edi, edi; call emit_u8 # pshufd xmm2, xmm2, 0
    # xmm3 = splat((width - 128) & 0xFF)
    mov edi, 0xBE; call emit_u8
    mov edi, dword ptr [rsp + 52]; sub edi, 128; and edi, 0xFF; imul edi, edi, 0x01010101; call emit_u32
    mov edi, 0xDE6E0F66; call emit_u32      # movd xmm3, esi
    mov edi, 0xDB700F66; call emit_u32; xor edi, edi; call emit_u8 # pshufd xmm3, xmm3, 0
    # xmm5 = splat(DELTA & 0xFF)
    mov edi, 0xBE; call emit_u8
    mov edi, dword ptr [rsp + 56]; and edi, 0xFF; imul edi, edi, 0x01010101; call emit_u32
    mov edi, 0xEE6E0F66; call emit_u32      # movd xmm5, esi
    mov edi, 0xED700F66; call emit_u32; xor edi, edi; call emit_u8 # pshufd xmm5, xmm5, 0
    jmp 14f
13: mov edi, 0xEDEF0F66; call emit_u32      # pxor xmm5, xmm5

14: # Dynamic rcx counts bytes, static ecx counts 8-byte blocks.
    mov r14, qword ptr [rsp + 24]           # N ([rsp+16]+8)
    cmp r14, -1; jne .Lsh_static_count
    mov edi, 0x08F98348; call emit_u32      # cmp rcx, 8
    mov edi, 0x0F; call emit_u8; mov edi, 0x82; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 96], rax
    xor edi, edi; call emit_u32
    jmp .Lsh_vector
.Lsh_static_count:
    dec r14
    mov edi, 0xB9; call emit_u8
    mov edi, r14d; shr edi, 3; call emit_u32 # mov ecx, (N-1)/8
.Lsh_vector:
    call cg_align_loop
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x077E0FF3; call emit_u32      # movq xmm0, [rdi]
    cmp dword ptr [rsp + 44], 0; je 15f
    mov edi, 0xC86F0F66; call emit_u32      # movdqa xmm1, xmm0
    mov edi, 0xCAF80F66; call emit_u32      # psubb xmm1, xmm2
    mov edi, 0xCB640F66; call emit_u32      # pcmpgtb xmm1, xmm3
    mov edi, 0xCDDF0F66; call emit_u32      # pandn xmm1, xmm5
    mov edi, 0xC1FC0F66; call emit_u32      # paddb xmm0, xmm1
    mov edi, 0xC9EF0F66; call emit_u32      # pxor xmm1, xmm1
    mov edi, 0xC1600F66; call emit_u32      # punpcklbw xmm0, xmm1
    jmp 16f
15: mov edi, 0xC5600F66; call emit_u32      # punpcklbw xmm0, xmm5
16: mov edi, 0xC4F50F66; call emit_u32      # pmaddwd xmm0, xmm4
    # Fold low pair (p0, p1)
    mov edi, 0x7E0F4866; call emit_u32; mov edi, 0xC2; call emit_u8 # movq rdx, xmm0
    mov edi, 0x89; call emit_u8; mov edi, 0xD6; call emit_u8 # mov esi, edx
    mov edi, 0x20EAC148; call emit_u32      # shr rdx, 32
    mov edi, 0x69; call emit_u8; mov edi, 0xF6; call emit_u8; mov edi, dword ptr [rsp + 68]; call emit_u32 # imul esi, C2
    mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8; mov edi, dword ptr [rsp + 76]; call emit_u32 # imul eax, C8
    mov edi, 0x01; call emit_u8; mov edi, 0xD6; call emit_u8 # add esi, edx
    mov edi, 0x69; call emit_u8; mov edi, 0xF6; call emit_u8; mov edi, dword ptr [rsp + 72]; call emit_u32 # imul esi, C4
    mov edi, 0x01; call emit_u8; mov edi, 0xF0; call emit_u8 # add eax, esi
    # Fold high pair (p2, p3)
    mov edi, 0xC06D0F66; call emit_u32      # punpckhqdq xmm0, xmm0
    mov edi, 0x7E0F4866; call emit_u32; mov edi, 0xC2; call emit_u8 # movq rdx, xmm0
    mov edi, 0x89; call emit_u8; mov edi, 0xD6; call emit_u8 # mov esi, edx
    mov edi, 0x20EAC148; call emit_u32      # shr rdx, 32
    mov edi, 0x69; call emit_u8; mov edi, 0xF6; call emit_u8; mov edi, dword ptr [rsp + 68]; call emit_u32 # imul esi, C2
    mov edi, 0x01; call emit_u8; mov edi, 0xD6; call emit_u8 # add esi, edx
    mov edi, 0x01; call emit_u8; mov edi, 0xF0; call emit_u8 # add eax, esi
    mov edi, 0x08C78348; call emit_u32      # add rdi, 8
    cmp r14, -1; jne .Lsh_static_step
    mov edi, 0x08E98348; call emit_u32      # sub rcx, 8
    mov edi, 0x08F98348; call emit_u32      # cmp rcx, 8
    mov edi, 3; mov rsi, r15; call cg_emit_jcc_back # jae vector
    mov r8, qword ptr [rsp + 96]; call .Lsh_patch
    jmp .Lsh_tail
.Lsh_static_step:
    mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8 # dec ecx
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back

.Lsh_tail:
    # Mask + scalar tail for (N - 1) & 7 bytes
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 60]; call emit_u32 # and eax, M
    cmp r14, -1; jne .Lsh_static_tail
    mov edi, 0x85; call emit_u8; mov edi, 0xC9; call emit_u8 # test ecx, ecx
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 112], rax
    xor edi, edi; call emit_u32
    jmp .Lsh_byte
.Lsh_static_tail:
    and r14d, 7
    jz .Lsh_store_fast
    mov edi, 0xB9; call emit_u8; mov edi, r14d; call emit_u32 # mov ecx, rem
.Lsh_byte:
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0x17; call emit_u8 # movzx edx, byte [rdi]
    cmp dword ptr [rsp + 44], 0; je 17f
    mov edi, 0x89; call emit_u8; mov edi, 0xD6; call emit_u8
    mov edi, 0x81; call emit_u8; mov edi, 0xEE; call emit_u8; mov edi, dword ptr [rsp + 48]; call emit_u32
    mov edi, 0x81; call emit_u8; mov edi, 0xFE; call emit_u8; mov edi, dword ptr [rsp + 52]; call emit_u32
    mov edi, 0x8D; call emit_u8; mov edi, 0xB2; call emit_u8; mov edi, dword ptr [rsp + 56]; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x46; call emit_u8; mov edi, 0xD6; call emit_u8
17: mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8; mov edi, dword ptr [rsp + 64]; call emit_u32
    mov edi, 0x01; call emit_u8; mov edi, 0xD0; call emit_u8 # add eax, edx
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 60]; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC7; call emit_u8 # inc rdi
    mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8 # dec ecx
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back

    cmp r14, -1; jne .Lsh_store_fast
    mov r8, qword ptr [rsp + 112]; call .Lsh_patch
.Lsh_store_fast:
    mov edi, dword ptr [rsp + 40]; call cg_store_var_rax # s_sym
    cmp r14, -1; je .Lsh_done
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 104], rax          # [rsp+96]+8
    xor edi, edi; call emit_u32

    # Cold .Lslow_all (exact checked loop when strlen(text) < end)
    mov r8, qword ptr [rsp + 96]; call .Lsh_patch
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_store_var_rax
    mov r15, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call cg_emit_block
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_get_var_loc
    cmp eax, 0; jl 18f
    mov edi, eax; mov esi, 1; call emit_add_reg_imm
    jmp 19f
18: push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0x85; call emit_u8
    pop rdi; call emit_u32; mov edi, 0x01; call emit_u8
19: mov rdi, r12; call cg_emit_range_cmp
    mov edi, 0xC; mov rsi, r15; call cg_emit_jcc_back

    # Patch done jump
.Lsh_done:
    mov r8, qword ptr [rsp + 104]; call .Lsh_patch
    pop rsi                                 # cg_loop_enter save
    mov rdi, r12; call cg_loop_leave
    mov edi, dword ptr [rsp + 32]
    cmp qword ptr [rsp + 16], -1; jne 20f
    call cg_fact_kill                       # empty input leaves the seed unmasked
    jmp 21f
20: xor esi, esi
    mov edx, dword ptr [rsp + 52]; call cg_fact_put
21: mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_fact_kill
    call cg_bchk_clear
    mov eax, 1
    jmp .Lsh_ret
.Lsh_no:
    xor eax, eax
.Lsh_ret:
    add rsp, 112
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

.Lsh_patch:
    mov rax, qword ptr [rip + g_code_len]
    lea r9, [r8 + 4]; sub rax, r9
    mov r10, qword ptr [rip + g_code_buf]
    mov dword ptr [r10 + r8], eax
    ret
.Lsh_count:
    mov rcx, rax
    .byte 0x48, 0x81, 0xE9                  # sub rcx, start
.Lsh_count_end:

# cg_try_delim_dec(rdi=NODE_FOR_RANGE ptr) -> eax=1 if SWAR 4-digit + fast delimited decimal parser emitted
# Matches:
#   for (const i of start..end) {
#       let c = (text[i] as i64);
#       if ((c == D1) [|| (c == D2)]) { s = (((s * C) + v) & M); v = 0; }
#       else { v = (((v * 10) + c) - 48); }  # or (v * 10) + (c - 48)
#   }
# where start >= 0, end - start >= 16, D1,D2 not in '0'..'9', 1 <= C <= 2^31-1, M = 2^b - 1 (b <= 31).
# Hoists strlen(text) >= end & 0 <= s <= 2^31-1 (exact slow loop fallback otherwise). Uses exact
# borrow-free SWAR 4-byte ASCII digit check & parse when rem >= 4 && 0 <= v <= 10736, with exact
# overflow-checked slow fallbacks for any v outside [0, 0x3FFFFFFF].
cg_try_delim_dec:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 192
    # [rsp+0]  = start, [rsp+8]  = end, [rsp+16] = N (end-start)
    # [rsp+24] = text_sym, [rsp+28] = c_sym, [rsp+32] = s_sym, [rsp+36] = v_sym
    # [rsp+40] = s_reg, [rsp+44] = v_reg, [rsp+48] = D1, [rsp+52] = D2 (-1 if none)
    # [rsp+56] = C, [rsp+60] = M
    # [rsp+64] = mulC_node, [rsp+72] = addv_node
    # [rsp+80] = mul10_node, [rsp+88] = add_node, [rsp+96] = trailing sub48_node or NULL
    # Patch offsets:
    # [rsp+104] = slow_all_1 (jb), [rsp+112] = slow_all_2 (ja)
    # [rsp+120] = scalar_chk_1, [rsp+128] = scalar_chk_2, [rsp+136] = scalar_one_1
    # [rsp+144] = flush_1, [rsp+152] = flush_2, [rsp+160] = flush_3, [rsp+168] = flush_4
    # [rsp+176] = flush_5, [rsp+184] = flush_6 (all 6 patched to .Ldd_flush!)
    mov r12, rdi
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Ldd_no
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Ldd_no
    cmp qword ptr [rip + cg_has_addr], 0
    jne .Ldd_no
    # Constant start >= 0 and end with N = end - start >= 16
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Ldd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ldd_no
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Ldd_no
    mov r14, qword ptr [rax + NODE_OFF_A]
    test r14, r14; js .Ldd_no
    cmp r14, 0x7FFFFFFF; ja .Ldd_no
    mov qword ptr [rsp + 0], r14
    mov rdi, r12; call cg_fr_const_end
    test eax, eax; jz .Ldd_no
    cmp rdx, 0x7FFFFFFF; ja .Ldd_no
    mov qword ptr [rsp + 8], rdx
    sub rdx, r14
    cmp rdx, 16; jl .Ldd_no
    mov qword ptr [rsp + 16], rdx
    # Body: s0 = let c = (text[i] as i64); s1 = if (...) { ... } else { ... }
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Ldd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Ldd_no
    mov rbx, qword ptr [rax + NODE_OFF_A]
    cmp rbx, -1; je .Ldd_no
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_LET; jne .Ldd_no
    mov r15d, dword ptr [rbx + NODE_OFF_SYM] # c_sym
    mov dword ptr [rsp + 28], r15d
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1; je .Ldd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CAST; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TY_I64; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_U8; jne .Ldd_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Ldd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Ldd_no
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    mov dword ptr [rsp + 24], ecx           # text_sym
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ldd_no
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp dword ptr [rax + NODE_OFF_SYM], edx; jne .Ldd_no
    # s1: NODE_IF with else, last stmt in body
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    cmp rbx, -1; je .Ldd_no
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_NEXT], -1; jne .Ldd_no
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IF; jne .Ldd_no
    cmp qword ptr [rbx + NODE_OFF_C], -1; je .Ldd_no
    # Condition: (c == D1) or ((c == D1) || (c == D2))
    mov dword ptr [rsp + 52], -1
    mov r8, qword ptr [rbx + NODE_OFF_A]
    cmp r8, -1; je .Ldd_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Ldd_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_OR; jne .Ldd_cond1
    mov r9, qword ptr [r8 + NODE_OFF_A]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Ldd_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_EQ; jne .Ldd_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Ldd_no
    mov rax, qword ptr [r9 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Ldd_no
    mov rax, qword ptr [r9 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ldd_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    test rcx, rcx; js .Ldd_no; cmp rcx, 255; ja .Ldd_no
    cmp rcx, 48; jb 1f; cmp rcx, 57; jbe .Ldd_no
1:  mov dword ptr [rsp + 48], ecx           # D1
    mov r9, qword ptr [r8 + NODE_OFF_B]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Ldd_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_EQ; jne .Ldd_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Ldd_no
    mov rax, qword ptr [r9 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Ldd_no
    mov rax, qword ptr [r9 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ldd_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    test rcx, rcx; js .Ldd_no; cmp rcx, 255; ja .Ldd_no
    cmp rcx, 48; jb 2f; cmp rcx, 57; jbe .Ldd_no
2:  mov dword ptr [rsp + 52], ecx           # D2
    jmp .Ldd_chk_then
.Ldd_cond1:
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_EQ; jne .Ldd_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Ldd_no
    mov rax, qword ptr [r8 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Ldd_no
    mov rax, qword ptr [r8 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ldd_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    test rcx, rcx; js .Ldd_no; cmp rcx, 255; ja .Ldd_no
    cmp rcx, 48; jb 3f; cmp rcx, 57; jbe .Ldd_no
3:  mov dword ptr [rsp + 48], ecx           # D1

.Ldd_chk_then:
    # Then-block: exact 2 stmts: s = ((s * C + v) & M); v = 0;
    mov rax, qword ptr [rbx + NODE_OFF_B]
    cmp rax, -1; je .Ldd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Ldd_no
    mov r8, qword ptr [rax + NODE_OFF_A]    # t0
    cmp r8, -1; je .Ldd_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Ldd_no
    movsxd r9, dword ptr [r8 + NODE_OFF_NEXT] # t1
    cmp r9, -1; je .Ldd_no
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_NEXT], -1; jne .Ldd_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_ASSIGN; jne .Ldd_no
    # t1: v = 0
    mov r13d, dword ptr [r9 + NODE_OFF_SYM] # v_sym
    mov rax, qword ptr [r9 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ldd_no
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Ldd_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Ldd_no
    # t0: s = ((s * C + v) & M)
    mov r14d, dword ptr [r8 + NODE_OFF_SYM] # s_sym
    cmp r14d, r13d; je .Ldd_no
    cmp r14d, r15d; je .Ldd_no
    cmp r13d, r15d; je .Ldd_no
    cmp r14d, dword ptr [rsp + 24]; je .Ldd_no
    cmp r13d, dword ptr [rsp + 24]; je .Ldd_no
    cmp r14d, dword ptr [r12 + NODE_OFF_SYM]; je .Ldd_no
    cmp r13d, dword ptr [r12 + NODE_OFF_SYM]; je .Ldd_no
    cmp r14, qword ptr [rip + cg_par_acc_id]; je .Ldd_no
    cmp r13, qword ptr [rip + cg_par_acc_id]; je .Ldd_no
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + r14 * 4], TY_I64; jne .Ldd_no
    cmp dword ptr [rcx + r13 * 4], TY_I64; jne .Ldd_no
    mov dword ptr [rsp + 32], r14d
    mov dword ptr [rsp + 36], r13d
    # Both s and v must be register-allocated
    mov edi, r14d; call cg_get_var_loc; test eax, eax; js .Ldd_no
    mov dword ptr [rsp + 40], eax           # s_reg
    mov edi, r13d; call cg_get_var_loc; test eax, eax; js .Ldd_no
    mov dword ptr [rsp + 44], eax           # v_reg
    mov rax, qword ptr [r8 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_AMP; jne .Ldd_no
    mov rcx, qword ptr [rax + NODE_OFF_B]
    call cg_fold_literal; jc .Ldd_no
    mov dword ptr [rsp + 60], ecx           # M
    lea edx, [ecx + 1]; test edx, ecx; jnz .Ldd_no
    mov r10, qword ptr [rax + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_BINARY; jne .Ldd_no
    cmp dword ptr [r10 + NODE_OFF_AUX], TY_I64; jne .Ldd_no
    cmp dword ptr [r10 + NODE_OFF_EXTRA], TOK_PLUS; jne .Ldd_no
    mov qword ptr [rsp + 72], r10           # addv_node
    mov r11, qword ptr [r10 + NODE_OFF_A]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_BINARY; jne .Ldd_no
    cmp dword ptr [r11 + NODE_OFF_AUX], TY_I64; jne .Ldd_no
    cmp dword ptr [r11 + NODE_OFF_EXTRA], TOK_STAR; jne .Ldd_no
    mov qword ptr [rsp + 64], r11           # mulC_node
    mov rcx, qword ptr [r11 + NODE_OFF_A]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Ldd_no
    cmp dword ptr [rcx + NODE_OFF_SYM], r14d; jne .Ldd_no
    mov rcx, qword ptr [r11 + NODE_OFF_B]
    call cg_fold_literal; jc .Ldd_no
    mov dword ptr [rsp + 56], ecx           # C
    mov rcx, qword ptr [r10 + NODE_OFF_B]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Ldd_no
    cmp dword ptr [rcx + NODE_OFF_SYM], r13d; jne .Ldd_no

    # Else-block: single assignment. Keep the original operator nodes for traps.
    mov rax, qword ptr [rbx + NODE_OFF_C]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Ldd_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Ldd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_SYM], r13d; jne .Ldd_no
    mov r8, qword ptr [rax + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Ldd_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Ldd_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_PLUS; je .Ldd_grouped
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_MINUS; jne .Ldd_no
    mov qword ptr [rsp + 96], r8            # sub48_node
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Ldd_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Ldd_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_PLUS; jne .Ldd_no
    mov rdx, qword ptr [r9 + NODE_OFF_B]
    jmp .Ldd_digit
.Ldd_grouped:
    mov qword ptr [rsp + 96], 0
    mov r9, r8
    mov r8, qword ptr [r9 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Ldd_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Ldd_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_MINUS; jne .Ldd_no
    mov rdx, qword ptr [r8 + NODE_OFF_A]
.Ldd_digit:
    # r8 = subtraction, r9 = addition, rdx = candidate c index
    mov qword ptr [rsp + 88], r9
    mov rax, qword ptr [r8 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ldd_no
    cmp qword ptr [rax + NODE_OFF_A], 48; jne .Ldd_no
    mov rax, rdx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Ldd_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_BINARY; jne .Ldd_no
    cmp dword ptr [r10 + NODE_OFF_AUX], TY_I64; jne .Ldd_no
    cmp dword ptr [r10 + NODE_OFF_EXTRA], TOK_STAR; jne .Ldd_no
    mov qword ptr [rsp + 80], r10           # mul10_node
    mov rax, qword ptr [r10 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ldd_no
    cmp dword ptr [rax + NODE_OFF_SYM], r13d; jne .Ldd_no
    mov rax, qword ptr [r10 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ldd_no
    cmp qword ptr [rax + NODE_OFF_A], 10; jne .Ldd_no

    # --- Matched! Emit hoisted bounds + initial-s guard + SWAR 4-digit parser ---
    mov rdi, r12; call cg_loop_enter
    push rax                                # shifts ALL rsp offsets by +8!
    # rdi = text_ptr; rax = strlen(rdi); cmp rax, end; jb .Lslow_all
    mov edi, dword ptr [rsp + 32]; call cg_load_var_rax # text_sym
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    call cg_emit_str_length
    mov edi, 0x48; call emit_u8; mov edi, 0x3D; call emit_u8
    mov edi, dword ptr [rsp + 16]; call emit_u32 # end
    mov edi, 0x0F; call emit_u8; mov edi, 0x82; call emit_u8 # jb .Lslow_all
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 112], rax # [rsp+104]+8
    xor edi, edi; call emit_u32
    # Guard initial s in [0, 0x7FFFFFFF]: cmp s_reg, 0x7FFFFFFF; ja .Lslow_all
    mov edi, 0x81; mov esi, dword ptr [rsp + 48]; mov edx, 7; call emit_rex_op_rm
    mov edi, 0x7FFFFFFF; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x87; call emit_u8 # ja .Lslow_all
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 120], rax # [rsp+112]+8
    xor edi, edi; call emit_u32

    # rdi = text + start; rcx = N
    mov eax, dword ptr [rsp + 8]            # start
    test eax, eax; jz 20f
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, dword ptr [rsp + 8]; call emit_u32
20: mov edi, 0xB9; call emit_u8; mov edi, dword ptr [rsp + 24]; call emit_u32 # mov ecx, N

    # Initialize optional patch slots to -1
    mov qword ptr [rsp + 160], -1           # flush_2
    mov qword ptr [rsp + 176], -1           # flush_4
    mov qword ptr [rsp + 192], -1           # flush_6
    # Use a small extra stack buffer for done/slow patches
    sub rsp, 48                             # shifts ALL previous offsets by +48 (+56 total from orig!)
    # New slots:
    # [rsp+0]  = done_1 (jz after SWAR)
    # [rsp+8]  = done_2 (jz after b4)
    # [rsp+16] = done_3 (jz in scalar_chk)
    # [rsp+24] = done_4 (jmp after scalar_one)
    # [rsp+32] = done_5 (jmp after flush)
    # [rsp+40] = slow_digit_ja / slow_flush_ja (we store slow_digit in r13, slow_flush in r14? No, use [rsp+...])
    # Wait: use r15 = Ldd_top! Keep slow_digit_off in r13, slow_flush_off in r14!
    call cg_align_loop
    mov r15, qword ptr [rip + g_code_len]   # .Ldd_top

    # Check rem >= 4 && 0 <= v <= 10736 (0x29F0):
    mov edi, 0x04F98348; call emit_u32      # cmp rcx, 4
    mov edi, 0x0F; call emit_u8; mov edi, 0x82; call emit_u8 # jb .Ldd_scalar_chk
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 176], rax # [rsp+120]+56
    xor edi, edi; call emit_u32
    mov edi, 0x81; mov esi, dword ptr [rsp + 100]; mov edx, 7; call emit_rex_op_rm # cmp v_reg, 10736 ([rsp+44]+56)
    mov edi, 10736; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x87; call emit_u8 # ja .Ldd_scalar_chk
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 184], rax # [rsp+128]+56
    xor edi, edi; call emit_u32

    # SWAR 4-byte ASCII digit check:
    mov edi, 0x8B; call emit_u8; mov edi, 0x17; call emit_u8 # mov edx, [rdi]
    mov edi, 0x8D; call emit_u8; mov edi, 0x82; call emit_u8; mov edi, 0x06060606; call emit_u32 # lea eax, [rdx+0x06060606]
    mov edi, 0x89; call emit_u8; mov edi, 0xD6; call emit_u8 # mov esi, edx
    mov edi, 0x81; call emit_u8; mov edi, 0xF6; call emit_u8; mov edi, 0x30303030; call emit_u32 # xor esi, 0x30303030
    mov edi, 0x35; call emit_u8; mov edi, 0x30303030; call emit_u32 # xor eax, 0x30303030
    mov edi, 0x09; call emit_u8; mov edi, 0xF0; call emit_u8 # or eax, esi
    mov edi, 0xA9; call emit_u8; mov edi, 0xF0F0F0F0; call emit_u32 # test eax, 0xF0F0F0F0
    mov edi, 0x0F; call emit_u8; mov edi, 0x85; call emit_u8 # jnz .Ldd_scalar_one
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 192], rax # [rsp+136]+56
    xor edi, edi; call emit_u32

    # All 4 bytes are '0'..'9'! Compute val4 in esi:
    mov edi, 0x69; call emit_u8; mov edi, 0xF6; call emit_u8; mov edi, 2561; call emit_u32
    mov edi, 0xC1; call emit_u8; mov edi, 0xEE; call emit_u8; mov edi, 8; call emit_u8
    mov edi, 0x81; call emit_u8; mov edi, 0xE6; call emit_u8; mov edi, 0x00FF00FF; call emit_u32
    mov edi, 0x69; call emit_u8; mov edi, 0xF6; call emit_u8; mov edi, 6553601; call emit_u32
    mov edi, 0xC1; call emit_u8; mov edi, 0xEE; call emit_u8; mov edi, 16; call emit_u8
    # v_reg = v_reg * 10000 + rsi (fast skip imul when v_reg == 0 at start of number!)
    mov edi, 0x8B; mov esi, dword ptr [rsp + 100]; mov edx, 2; call emit_rex_op_rm # mov rdx, v_reg
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xD2; call emit_u8 # test rdx, rdx
    mov edi, 0x74; call emit_u8; mov edi, 10; call emit_u8                  # jz +10 (skip 7B imul + 3B add)
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xD2; call emit_u8; mov edi, 10000; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xD6; call emit_u8 # add rsi, rdx
    mov edi, 0x89; mov esi, dword ptr [rsp + 100]; mov edx, 6; call emit_rex_op_rm # mov v_reg, rsi
    mov edi, 0x04C78348; call emit_u32      # add rdi, 4
    mov edi, 0x04E98348; call emit_u32      # sub rcx, 4
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8 # jz .Ldd_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 0], rax
    xor edi, edi; call emit_u32

    # Post-SWAR byte b4: check delimiter, else parse 5th byte + check b5 delimiter!
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0x07; call emit_u8 # movzx eax, byte [rdi]
    mov edi, 0x3D; call emit_u8; mov edi, dword ptr [rsp + 104]; call emit_u32 # cmp eax, D1 ([rsp+48]+56)
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8 # je .Ldd_flush
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 200], rax # [rsp+144]+56 (flush_1)
    xor edi, edi; call emit_u32
    cmp dword ptr [rsp + 108], 0; jl 21f    # D2 ([rsp+52]+56)
    mov edi, 0x3D; call emit_u8; mov edi, dword ptr [rsp + 108]; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8 # je .Ldd_flush
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 208], rax # [rsp+152]+56 (flush_2)
    xor edi, edi; call emit_u32
21: # b4 not delimiter: v = v * 10 + b4 - 48 (v <= 107,369,999 so zero overflow!)
    mov edi, 0x8B; mov esi, dword ptr [rsp + 100]; mov edx, 2; call emit_rex_op_rm # mov rdx, v_reg
    mov edi, 0x92148D48; call emit_u32      # lea rdx, [rdx + rdx*4]
    mov edi, 0x30E88348; call emit_u32      # sub rax, 48
    mov edi, 0x50048D48; call emit_u32      # lea rax, [rax + rdx*2]
    mov edi, 0x89; mov esi, dword ptr [rsp + 100]; xor edx, edx; call emit_rex_op_rm # mov v_reg, rax
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC7; call emit_u8 # inc rdi
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8 # dec rcx
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8 # jz .Ldd_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 8], rax
    xor edi, edi; call emit_u32
    # Peek b5: if delimiter, go straight to .Ldd_flush; else loop back to .Ldd_top!
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0x07; call emit_u8 # movzx eax, byte [rdi]
    mov edi, 0x3D; call emit_u8; mov edi, dword ptr [rsp + 104]; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8 # je .Ldd_flush
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 216], rax # [rsp+160]+56 (flush_3)
    xor edi, edi; call emit_u32
    cmp dword ptr [rsp + 108], 0; jl 22f
    mov edi, 0x3D; call emit_u8; mov edi, dword ptr [rsp + 108]; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8 # je .Ldd_flush
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 224], rax # [rsp+168]+56 (flush_4)
    xor edi, edi; call emit_u32
22: mov rdi, r15; call cg_emit_jmp_back     # jmp .Ldd_top

    # .Ldd_scalar_chk: patch scalar_chk_1, scalar_chk_2 here
    mov r14, qword ptr [rip + g_code_len]
    mov r10, qword ptr [rip + g_code_buf]
    mov r8, qword ptr [rsp + 176]; mov rax, r14; lea r9, [r8+4]; sub rax, r9; mov dword ptr [r10+r8], eax
    mov r8, qword ptr [rsp + 184]; mov rax, r14; lea r9, [r8+4]; sub rax, r9; mov dword ptr [r10+r8], eax
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC9; call emit_u8 # test rcx, rcx
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8 # jz .Ldd_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 16], rax
    xor edi, edi; call emit_u32

    # .Ldd_scalar_one: patch scalar_one_1 here
    mov r14, qword ptr [rip + g_code_len]
    mov r10, qword ptr [rip + g_code_buf]
    mov r8, qword ptr [rsp + 192]; mov rax, r14; lea r9, [r8+4]; sub rax, r9; mov dword ptr [r10+r8], eax
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0x07; call emit_u8 # movzx eax, byte [rdi]
    mov edi, 0x3D; call emit_u8; mov edi, dword ptr [rsp + 104]; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8 # je .Ldd_flush
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 232], rax # [rsp+176]+56 (flush_5)
    xor edi, edi; call emit_u32
    cmp dword ptr [rsp + 108], 0; jl 23f
    mov edi, 0x3D; call emit_u8; mov edi, dword ptr [rsp + 108]; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8 # je .Ldd_flush
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 240], rax # [rsp+184]+56 (flush_6)
    xor edi, edi; call emit_u32
23: # Fast checked digit: cmp v_reg, 0x3FFFFFFF; ja .Ldd_slow_digit
    mov edi, 0x81; mov esi, dword ptr [rsp + 100]; mov edx, 7; call emit_rex_op_rm
    mov edi, 0x3FFFFFFF; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x87; call emit_u8 # ja .Ldd_slow_digit
    mov r13, qword ptr [rip + g_code_len]   # r13 = slow_digit_ja_off
    xor edi, edi; call emit_u32
    mov edi, 0x8B; mov esi, dword ptr [rsp + 100]; mov edx, 2; call emit_rex_op_rm
    mov edi, 0x92148D48; call emit_u32      # lea rdx, [rdx + rdx*4]
    mov edi, 0x30E88348; call emit_u32      # sub rax, 48
    mov edi, 0x50048D48; call emit_u32      # lea rax, [rax + rdx*2]
    mov edi, 0x89; mov esi, dword ptr [rsp + 100]; xor edx, edx; call emit_rex_op_rm
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC7; call emit_u8 # inc rdi
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8 # dec rcx
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back # jnz .Ldd_top
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 24], rax # done_4
    xor edi, edi; call emit_u32

    # .Ldd_flush: patch flush_1..flush_6 here
    mov rbx, qword ptr [rip + g_code_len]
    mov r10, qword ptr [rip + g_code_buf]
    xor ecx, ecx
24: cmp ecx, 6; jae 25f
    mov r8, qword ptr [rsp + 200 + rcx * 8]
    cmp r8, -1; je 241f
    mov rax, rbx; lea r9, [r8 + 4]; sub rax, r9
    mov dword ptr [r10 + r8], eax
241: inc ecx
    jmp 24b
25: # cmp v_reg, 0x3FFFFFFF; ja .Ldd_slow_flush
    mov edi, 0x81; mov esi, dword ptr [rsp + 100]; mov edx, 7; call emit_rex_op_rm
    mov edi, 0x3FFFFFFF; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x87; call emit_u8
    mov r14, qword ptr [rip + g_code_len]   # r14 = slow_flush_ja_off
    xor edi, edi; call emit_u32
    # Fast s = (s * C + v) & M; v = 0
    mov edi, 0x8B; mov esi, dword ptr [rsp + 96]; xor edx, edx; call emit_rex_op_rm # mov rax, s_reg ([rsp+40]+56)
    mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8; mov edi, dword ptr [rsp + 112]; call emit_u32 # imul eax, C ([rsp+56]+56)
    mov edi, 0x8B; mov esi, dword ptr [rsp + 100]; mov edx, 2; call emit_rex_op_rm # mov rdx, v_reg
    mov edi, 0x01; call emit_u8; mov edi, 0xD0; call emit_u8 # add eax, edx
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 116]; call emit_u32 # and eax, M ([rsp+60]+56)
    mov edi, 0x89; mov esi, dword ptr [rsp + 96]; xor edx, edx; call emit_rex_op_rm # mov s_reg, rax
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8 # xor edx, edx
    mov edi, 0x89; mov esi, dword ptr [rsp + 100]; mov edx, 2; call emit_rex_op_rm # mov v_reg, rdx
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC7; call emit_u8 # inc rdi
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8 # dec rcx
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back # jnz .Ldd_top
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 32], rax # done_5
    xor edi, edi; call emit_u32

    # Cold .Ldd_slow_digit: preserve checked evaluation order (rax = c).
    mov rax, qword ptr [rip + g_code_len]
    lea r9, [r13 + 4]; sub rax, r9
    mov r10, qword ptr [rip + g_code_buf]; mov dword ptr [r10 + r13], eax
    mov edi, 0x8B; mov esi, dword ptr [rsp + 100]; mov edx, 2; call emit_rex_op_rm # mov rdx, v_reg
    mov edi, 0x0AD26B48; call emit_u32      # imul rdx, rdx, 10
    mov rdi, qword ptr [rsp + 136]; call cg_set_loc # mul10 ([rsp+80]+56)
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    # c is a zero-extended byte: c - 48 always fits, but adding c before
    # subtracting 48 can overflow even when adding (c - 48) would succeed.
    cmp qword ptr [rsp + 152], 0; jne .Ldd_add
    mov edi, 0x30E88348; call emit_u32      # sub rax, 48
.Ldd_add:
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xC2; call emit_u8 # add rdx, rax
    mov rdi, qword ptr [rsp + 144]; call cg_set_loc # addc ([rsp+88]+56)
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    cmp qword ptr [rsp + 152], 0; je .Ldd_store_digit
    mov edi, 0x30EA8348; call emit_u32      # sub rdx, 48
    mov rdi, qword ptr [rsp + 152]; call cg_set_loc # sub48 ([rsp+96]+56)
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
.Ldd_store_digit:
    mov edi, 0x89; mov esi, dword ptr [rsp + 100]; mov edx, 2; call emit_rex_op_rm # mov v_reg, rdx
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC7; call emit_u8 # inc rdi
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8 # dec rcx
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 40], rax # done_6
    xor edi, edi; call emit_u32

    # Cold .Ldd_slow_flush: exact checked s = (s * C + v) & M; v = 0
    mov rax, qword ptr [rip + g_code_len]
    lea r9, [r14 + 4]; sub rax, r9
    mov r10, qword ptr [rip + g_code_buf]; mov dword ptr [r10 + r14], eax
    mov edi, 0x8B; mov esi, dword ptr [rsp + 96]; xor edx, edx; call emit_rex_op_rm # mov rax, s_reg
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, dword ptr [rsp + 112]; call emit_u32 # imul rax, rax, C
    mov rdi, qword ptr [rsp + 120]; call cg_set_loc # mulC ([rsp+64]+56)
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x03; mov esi, dword ptr [rsp + 100]; xor edx, edx; call emit_rex_op_rm # add rax, v_reg
    mov rdi, qword ptr [rsp + 128]; call cg_set_loc # addv ([rsp+72]+56)
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    mov edi, 0x25; call emit_u8; mov edi, dword ptr [rsp + 116]; call emit_u32 # and eax, M
    mov edi, 0x89; mov esi, dword ptr [rsp + 96]; xor edx, edx; call emit_rex_op_rm # mov s_reg, rax
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8
    mov edi, 0x89; mov esi, dword ptr [rsp + 100]; mov edx, 2; call emit_rex_op_rm # mov v_reg, 0
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 5; mov rsi, r15; call cg_emit_jcc_back
    mov edi, 0xE9; call emit_u8
    mov r13, qword ptr [rip + g_code_len]   # done_7
    xor edi, edi; call emit_u32

    # Cold .Lslow_all: exact original loop when strlen(text) < end or initial s outside [0, 2^31-1]
    mov rbx, qword ptr [rip + g_code_len]
    mov r10, qword ptr [rip + g_code_buf]
    mov r8, qword ptr [rsp + 160]; mov rax, rbx; lea r9, [r8+4]; sub rax, r9; mov dword ptr [r10+r8], eax
    mov r8, qword ptr [rsp + 168]; mov rax, rbx; lea r9, [r8+4]; sub rax, r9; mov dword ptr [r10+r8], eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_store_var_rax
    mov r15, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call cg_emit_block
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_get_var_loc
    cmp eax, 0; jl 26f
    mov edi, eax; mov esi, 1; call emit_add_reg_imm
    jmp 27f
26: push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0x85; call emit_u8
    pop rdi; call emit_u32; mov edi, 0x01; call emit_u8
27: mov rdi, r12; call cg_emit_range_cmp
    mov edi, 0xC; mov rsi, r15; call cg_emit_jcc_back

    # .Ldd_done: patch done_1..done_7 here
    mov rbx, qword ptr [rip + g_code_len]
    mov r10, qword ptr [rip + g_code_buf]
    xor ecx, ecx
28: cmp ecx, 6; jae 29f
    mov r8, qword ptr [rsp + rcx * 8]
    mov rax, rbx; lea r9, [r8 + 4]; sub rax, r9
    mov dword ptr [r10 + r8], eax
    inc ecx
    jmp 28b
29: mov rax, rbx; lea r9, [r13 + 4]; sub rax, r9
    mov dword ptr [r10 + r13], eax
    add rsp, 48
    pop rsi                                 # cg_loop_enter save
    mov rdi, r12; call cg_loop_leave
    mov edi, dword ptr [rsp + 32]; call cg_fact_kill
    mov edi, dword ptr [rsp + 36]; call cg_fact_kill
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_fact_kill
    call cg_bchk_clear
    mov eax, 1
    jmp .Ldd_ret
.Ldd_no:
    xor eax, eax
.Ldd_ret:
    add rsp, 192
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

# cg_try_peel_range(rdi=NODE_FOR_RANGE ptr) -> eax=1 if peeled + specialized
# For `for (const i of 0..N)` (N >= 64, call-free, break/continue-free, 1..4 stmts)
# with a single register-allocated i64 loop-carried variable `v` whose pre-loop range
# is wider than [0, 0x3FFFFFFF] but whose body preserves an inductive invariant [0, hi_inv]:
# peels iteration 0 (exact entry checks), then runs 1..N under [0, hi_inv] (with an
# unsigned range guard + slow loop if iter 0 does not statically guarantee [0, hi_inv]).
cg_try_peel_range:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48
    # [rsp+0]  = i_sym
    # [rsp+8]  = v_sym
    # [rsp+16] = hi_inv
    # [rsp+24] = N
    # [rsp+32] = body_node_idx
    # [rsp+40] = js_base
    mov r12, rdi
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lpr_no
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lpr_no
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lpr_no       # exclusive 0..N only
    # Require no address-taken variables in this function
    cmp qword ptr [rip + cg_has_addr], 0
    jne .Lpr_no
    # Require start == 0
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lpr_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lpr_no
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lpr_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lpr_no
    # Require constant end N >= 64
    mov rdi, r12; call cg_fr_const_end
    test eax, eax; jz .Lpr_no
    cmp rdx, 64; jl .Lpr_no
    mov qword ptr [rsp + 24], rdx
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov qword ptr [rsp + 0], rax
    mov r13, qword ptr [r12 + NODE_OFF_C]
    cmp r13, -1; je .Lpr_no
    mov qword ptr [rsp + 32], r13
    # Require no calls and no break/continue in body
    mov rdi, r13; call cg_node_has_call
    test eax, eax; jnz .Lpr_no
    mov rdi, r13; call cg_scan_bc
    test eax, eax; jnz .Lpr_no
    # Require small body: 1..4 top-level statements, none of which is a nested loop
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lpr_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    xor edx, edx
.Lpr_cnt:
    cmp rcx, -1; je .Lpr_cnt_ok
    inc edx
    cmp edx, 4; ja .Lpr_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rcx + NODE_OFF_KIND]
    cmp eax, NODE_WHILE; je .Lpr_no
    cmp eax, NODE_FOR; je .Lpr_no
    cmp eax, NODE_FOR_RANGE; je .Lpr_no
    cmp eax, NODE_FOR_EACH; je .Lpr_no
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp .Lpr_cnt
.Lpr_cnt_ok:
    test edx, edx; jz .Lpr_no
    # Collect assigned variables in body; find single loop-carried reg-allocated i64 `v`
    mov rbx, qword ptr [rip + cg_js_top]
    mov qword ptr [rsp + 40], rbx
    mov rdi, r13; mov rsi, rbx; call cg_collect_asg
    mov r14, -1                             # candidate v_sym
    mov r15, rbx
.Lpr_find_v:
    cmp r15, qword ptr [rip + cg_js_top]; jae .Lpr_found_v
    mov rax, qword ptr [rip + cg_js_var]
    mov edi, dword ptr [rax + r15 * 4]
    cmp rdi, qword ptr [rsp + 0]; je .Lpr_fv_next
    # Skip variables declared via NODE_LET directly inside body (not loop-carried)
    mov rcx, r13; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rcx + NODE_OFF_A]
.Lpr_chk_let:
    cmp rcx, -1; je .Lpr_is_lc
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_LET; jne 1f
    cmp dword ptr [rcx + NODE_OFF_SYM], edi; je .Lpr_fv_next
1:  movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp .Lpr_chk_let
.Lpr_is_lc:
    cmp r14, -1; jne .Lpr_abort_js          # more than 1 loop-carried var -> skip
    mov r14, rdi
.Lpr_fv_next:
    inc r15
    jmp .Lpr_find_v
.Lpr_found_v:
    cmp r14, -1; je .Lpr_abort_js
    mov rdi, r14; call cg_var_type
    cmp eax, TY_I64; jne .Lpr_abort_js
    mov rdi, r14; call cg_get_var_loc
    test eax, eax; js .Lpr_abort_js         # require reg-allocated v
    # Only peel if v is NOT already proven in [0, 0x3FFFFFFF]
    mov rcx, qword ptr [rip + cg_fact_lo]
    cmp qword ptr [rcx + r14 * 8], 0; jl .Lpr_probe
    mov rcx, qword ptr [rip + cg_fact_hi]
    cmp qword ptr [rcx + r14 * 8], 0x3FFFFFFF; jle .Lpr_abort_js
.Lpr_probe:
    mov qword ptr [rsp + 8], r14
    # Probe inductive invariant [0, hi_inv] starting from v in [0, 0], i in [1, N-1]
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rsp + 8]            # i_sym
    mov rsi, 1
    mov rdx, qword ptr [rsp + 32]           # N
    dec rdx
    call cg_fact_put
    mov rdi, r14
    xor esi, esi
    xor edx, edx
    call cg_fact_put
    xor r15d, r15d                          # round 0..3
.Lpr_pround:
    # Seed cg_js_lo/hi from current cg_fact_lo/hi
    mov rcx, qword ptr [rsp + 48]           # js_base
1:  cmp rcx, qword ptr [rip + cg_js_top]; jae 2f
    mov r8, qword ptr [rip + cg_js_var]; mov eax, dword ptr [r8 + rcx * 4]
    mov r8, qword ptr [rip + cg_fact_lo]; mov rdx, qword ptr [r8 + rax * 8]
    mov r8, qword ptr [rip + cg_js_lo]; mov qword ptr [r8 + rcx * 8], rdx
    mov r8, qword ptr [rip + cg_fact_hi]; mov rdx, qword ptr [r8 + rax * 8]
    mov r8, qword ptr [rip + cg_js_hi]; mov qword ptr [r8 + rcx * 8], rdx
    inc rcx; jmp 1b
2:  push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rsp + 48]           # body
    mov rsi, qword ptr [rsp + 56]           # js_base
    call cg_fix_walk
    pop rdi; call cg_fact_undo
    # Check updated range of v (r14) in cg_js_var[js_base..top]
    mov rcx, qword ptr [rsp + 48]
    xor r8d, r8d                            # changed
3:  cmp rcx, qword ptr [rip + cg_js_top]; jae 4f
    mov r9, qword ptr [rip + cg_js_var]; mov eax, dword ptr [r9 + rcx * 4]
    cmp rax, r14; jne 31f
    mov r9, qword ptr [rip + cg_js_lo]; mov rsi, qword ptr [r9 + rcx * 8]
    mov r9, qword ptr [rip + cg_js_hi]; mov rdx, qword ptr [r9 + rcx * 8]
    test rsi, rsi; js .Lpr_probe_fail
    cmp rdx, 0x3FFFFFFF; jg .Lpr_probe_fail
    mov r9, qword ptr [rip + cg_fact_hi]
    cmp rdx, qword ptr [r9 + r14 * 8]; je 31f
    mov qword ptr [r9 + r14 * 8], rdx
    mov r8d, 1
31: inc rcx; jmp 3b
4:  test r8d, r8d; jz .Lpr_probe_ok
    inc r15d
    cmp r15d, 4; jb .Lpr_pround
.Lpr_probe_fail:
    pop rdi; call cg_fact_undo
    jmp .Lpr_abort_js
.Lpr_probe_ok:
    mov r9, qword ptr [rip + cg_fact_hi]
    mov rax, qword ptr [r9 + r14 * 8]
    mov qword ptr [rsp + 24], rax           # hi_inv (note: +8 for pushed cg_fact_n -> [rsp+16] after pop!)
    pop rdi; call cg_fact_undo
    # Pop js frame from probe before emitting
    mov rax, qword ptr [rsp + 40]
    mov qword ptr [rip + cg_js_top], rax

    # --- Emit peeled iteration 0 ---
    xor edi, edi
    call emit_load_imm_rax
    mov edi, dword ptr [rsp + 0]
    call cg_store_var_rax
    mov edi, dword ptr [rsp + 0]
    xor esi, esi; xor edx, edx; call cg_fact_put
    mov rdi, qword ptr [rsp + 32]           # body
    call cg_emit_block
    # Inspect post-iter-0 range of v
    mov r14, qword ptr [rsp + 8]
    mov rcx, qword ptr [rip + cg_fact_lo]; mov rax, qword ptr [rcx + r14 * 8]
    mov rcx, qword ptr [rip + cg_fact_hi]; mov rdx, qword ptr [rcx + r14 * 8]
    xor r15d, r15d                          # r15d = 1 if runtime guard + slow loop needed
    test rax, rax; js 1f
    cmp rdx, qword ptr [rsp + 16]; jle 2f
1:  mov r15d, 1
2:  # Set i = 1
    mov edi, 1; call emit_load_imm_rax
    mov edi, dword ptr [rsp + 0]; call cg_store_var_rax
    call cg_bchk_clear

    # Optional guard: cmp r_v, hi_inv; ja .slow_loop
    mov rbx, -1                             # slow_ja_patch
    test r15d, r15d; jz .Lpr_emit_fast
    mov rdi, r14; call cg_get_var_loc
    mov edi, 0x81; mov esi, eax; mov edx, 7; call emit_rex_op_rm  # cmp r_v, imm32
    mov edi, dword ptr [rsp + 16]; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x87; call emit_u8      # ja rel32
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32

.Lpr_emit_fast:
    inc qword ptr [rip + cg_loop_depth]
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rsp + 8]            # i_sym
    mov rsi, 1; mov rdx, qword ptr [rsp + 32]; dec rdx
    call cg_fact_put
    mov rdi, r14; xor esi, esi; mov rdx, qword ptr [rsp + 24]     # hi_inv
    call cg_fact_put
    mov rdi, qword ptr [rsp + 40]           # body
    call cg_emit_block
    pop rdi; call cg_fact_undo
    # i += 1; cmp i, N; jl fast_top
    mov edi, dword ptr [rsp + 0]; call cg_get_var_loc
    cmp eax, 0; jl 1f
    mov edi, eax; mov esi, 1; call emit_add_reg_imm
    jmp 2f
1:  push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0x85; call emit_u8
    pop rdi; call emit_u32
    mov edi, 1; call emit_u8
2:  mov rdi, r12; call cg_emit_range_cmp
    mov edi, 0xC; mov rsi, r13; call cg_emit_jcc_back
    dec qword ptr [rip + cg_loop_depth]

    test r15d, r15d; jz .Lpr_done_fast
    # jmp .done
    mov edi, 0xE9; call emit_u8
    push qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # Patch ja -> slow_loop
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rbx + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + rbx], eax
    # Emit slow loop 1..N with unknown v facts
    call cg_bchk_clear
    inc qword ptr [rip + cg_loop_depth]
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rsp + 16]           # i_sym (+16 for 2 pushes)
    mov rsi, 1; mov rdx, qword ptr [rsp + 40]; dec rdx
    call cg_fact_put
    mov rdi, r14; call cg_fact_kill
    mov rdi, qword ptr [rsp + 48]           # body
    call cg_emit_block
    pop rdi; call cg_fact_undo
    mov edi, dword ptr [rsp + 8]; call cg_get_var_loc
    cmp eax, 0; jl 1f
    mov edi, eax; mov esi, 1; call emit_add_reg_imm
    jmp 2f
1:  push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0x85; call emit_u8
    pop rdi; call emit_u32
    mov edi, 1; call emit_u8
2:  mov rdi, r12; call cg_emit_range_cmp
    mov edi, 0xC; mov rsi, r13; call cg_emit_jcc_back
    dec qword ptr [rip + cg_loop_depth]
    # Patch jmp -> .done
    pop rbx
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rbx + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + rbx], eax
    mov rdi, r14; call cg_fact_kill
    jmp .Lpr_ret_ok

.Lpr_done_fast:
    mov rdi, r14; xor esi, esi; mov rdx, qword ptr [rsp + 16]
    call cg_fact_put
.Lpr_ret_ok:
    mov edi, dword ptr [rsp + 0]; call cg_fact_kill
    call cg_bchk_clear
    mov qword ptr [rip + cg_rax_end], -1
    mov eax, 1
    jmp .Lpr_ret
.Lpr_abort_js:
    mov rax, qword ptr [rsp + 40]
    mov qword ptr [rip + cg_js_top], rax
.Lpr_no:
    xor eax, eax
.Lpr_ret:
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

# cg_fr_is_zero_fill(rdi=NODE_FOR_RANGE ptr) -> eax = 1 if `for (i of 0..[=]end) { s[i] = 0; }`
# on a 1-byte or 8-byte slice/array (rdx = s0 ptr, ecx = elem_size 1 or 8)
cg_fr_is_zero_fill:
    xor eax, eax
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jnz 9f
    mov r8, qword ptr [rdi + NODE_OFF_A]
    cmp r8, -1; je 9f
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne 9f
    test dword ptr [r8 + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz 9f
    cmp qword ptr [r8 + NODE_OFF_A], 0; jne 9f
    mov r8, qword ptr [rdi + NODE_OFF_C]
    cmp r8, -1; je 9f
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BLOCK; jne 9f
    mov r8, qword ptr [r8 + NODE_OFF_A]
    cmp r8, -1; je 9f
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne 9f
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne 9f
    # A zero right operand does not make a compound store a fill.
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_ASSIGN; jne 9f
    mov r9, qword ptr [r8 + NODE_OFF_A]
    cmp r9, -1; je 9f
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne 9f
    mov ecx, dword ptr [r9 + NODE_OFF_SYM]
    cmp ecx, dword ptr [rdi + NODE_OFF_SYM]; jne 9f
    mov r9, qword ptr [r8 + NODE_OFF_B]
    cmp r9, -1; je 9f
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne 9f
    test dword ptr [r9 + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz 9f
    cmp qword ptr [r9 + NODE_OFF_A], 0; jne 9f
    mov ecx, dword ptr [r8 + NODE_OFF_AUX]
    movzx r9d, cl
    cmp r9d, TY_SLICE_BASE; jb 9f
    cmp r9d, TY_ARRAY_BASE + 16; jae 9f
    and r9d, 15
    lea r10, [rip + g_ty_size]
    movzx ecx, byte ptr [r10 + r9]
    cmp ecx, 1; je 8f
    cmp ecx, 8; jne 9f
8:  mov rdx, r8
    mov eax, 1
9:  ret

# cg_try_for_zero_fill(rdi=NODE_FOR_RANGE ptr) -> eax = 1 after emitting bounds-checked rep stosb/q
cg_try_for_zero_fill:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    call cg_fr_is_zero_fill
    test eax, eax; jz .Lzf_no
    mov r13, rdx                            # s0 (NODE_INDEX_ASSIGN) ptr
    mov r14d, ecx                           # elem_size (1 or 8)
    # 1. Eval end -> rcx (mov rcx, rax)
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    # 2. Skip if end <= 0 (exclusive) or end < 0 (inclusive)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 0x0F; call emit_u8
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    mov edi, 0x8E                           # jle
    jz 1f
    mov edi, 0x88                           # js
1:  call emit_u8
    mov r15, qword ptr [rip + g_code_len]   # skip_patch
    xor edi, edi; call emit_u32
    # 3. Load target length into rdx
    mov eax, dword ptr [r13 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE; jae .Lzf_len_arr
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    inc edi
    call cg_load_var_rax                    # rax = s.len (preserves rcx)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8
    jmp .Lzf_bchk
.Lzf_len_arr:
    shr eax, 16
    mov esi, eax
    mov edi, 2                              # rdx
    call emit_mov_hw_imm
.Lzf_bchk:
    # 4. cmp rcx, rdx; trap if out of bounds (rcx > rdx for .., rcx >= rdx for ..=)
    mov rdi, r13
    call cg_set_loc
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xD1; call emit_u8
    push qword ptr [rip + g_code_len]
    # Trap prefix: rdx already = len (first failing index), copy len to rcx (mov rcx, rdx)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xD1; call emit_u8
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    mov edi, 0x76                           # jbe (ok for 0..end when end <= len)
    jz 2f
    mov edi, 0x72                           # jb  (ok for 0..=end when end < len)
2:  mov esi, TRAP_INDEX
    pop rdx
    call cg_emit_skip_trap_px
    # 5. Inclusive: count = end + 1 (add rcx, 1)
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz 3f
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC1; call emit_u8; mov edi, 0x01; call emit_u8
3:  # 6. Load target pointer into rdi (preserves rcx)
    mov eax, dword ptr [r13 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE; jae .Lzf_ptr_arr
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    call cg_load_var_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    jmp .Lzf_rep
.Lzf_ptr_arr:
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax
    mov edi, 7                              # rdi
    call cg_emit_lea_rbp
.Lzf_rep:
    # xor eax, eax; rep stosb (F3 AA) or rep stosq (F3 48 AB)
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0xF3; call emit_u8
    cmp r14d, 1; je 4f
    mov edi, 0x48; call emit_u8; mov edi, 0xAB; call emit_u8
    jmp 5f
4:  mov edi, 0xAA; call emit_u8
5:  # Patch skip jump
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r15 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax
    mov qword ptr [rip + cg_rax_copy_end], -1
    mov qword ptr [rip + cg_rax_end], -1
    mov eax, 1
    jmp .Lzf_ret
.Lzf_no:
    xor eax, eax
.Lzf_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_emit_range_cmp(rdi=range-for node): emit `cmp i, end` using at most one memory operand
cg_emit_range_cmp:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov ebx, eax                            # loc_i
    mov rdi, r12
    call cg_fr_const_end
    test eax, eax
    jnz .Lrc_imm
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    call cg_get_var_loc                     # eax = loc_end
    mov r13d, eax
    lea rcx, [rip + .Lreg_hw]
    test ebx, ebx; js .Lrc_spilled_i
    test eax, eax; js .Lrc_spilled_end
    mov edi, ebx
    mov esi, eax
    call emit_cmp_rr
    jmp 9f
.Lrc_spilled_i:
    test eax, eax; js .Lrc_spilled_both
    movzx esi, byte ptr [rcx + rax]
    mov edi, 0x39                           # cmp [rbp+i], end
    mov edx, ebx
    call emit_frame_op
    jmp 9f
.Lrc_spilled_both:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
    xor esi, esi
    jmp .Lrc_cmp_frame
.Lrc_spilled_end:
    movzx esi, byte ptr [rcx + rbx]
.Lrc_cmp_frame:
    mov edi, 0x3B                           # cmp i, [rbp+end]
    mov edx, r13d
    call emit_frame_op
    jmp 9f
.Lrc_imm:
    mov r13d, edx                           # imm32
    cmp ebx, 0; jl .Lrc_imm_stk
    movsx eax, r13b
    cmp eax, r13d; jne 3f
    mov edi, 0x83; mov esi, ebx; mov edx, 7; call emit_rex_op_rm
    mov edi, r13d; call emit_u8
    jmp 9f
3:  mov edi, 0x81; mov esi, ebx; mov edx, 7; call emit_rex_op_rm
    mov edi, r13d; call emit_u32
    jmp 9f
.Lrc_imm_stk:
    movsx eax, r13b
    cmp eax, r13d; jne 4f
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xBD; call emit_u8
    mov edi, ebx; call emit_u32
    mov edi, r13d; call emit_u8
    jmp 9f
4:  mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xBD; call emit_u8
    mov edi, ebx; call emit_u32
    mov edi, r13d; call emit_u32
9:  pop r13
    pop r12
    pop rbx
    ret

# cg_emit_jcc_back(edi=condition code 0..15, rsi=target): jcc to an already emitted offset
cg_emit_jcc_back:
    push rbx
    push r12
    mov ebx, edi
    mov r12, rsi
    sub r12, qword ptr [rip + g_code_len]
    cmp r12, -126
    jl 1f
    lea edi, [rbx + 0x70]; call emit_u8
    lea edi, [r12 - 2]; call emit_u8
    jmp 2f
1:  mov edi, 0x0F; call emit_u8
    lea edi, [rbx + 0x80]; call emit_u8
    lea edi, [r12 - 6]; call emit_u32
2:  pop r12
    pop rbx
    ret

# A single comparison can still use a short loop backedge. Guard chains
# may jump past the final jcc internally, so keep its length unchanged.
cg_emit_branch_back_if_true:
    push rbx
    mov rbx, rsi
    call cg_emit_true_guard
    jmp .Lback_guard

cg_emit_branch_back_if_false:
    push rbx
    mov rbx, rsi
    call cg_emit_guard
.Lback_guard:
    test edx, edx
    jnz 1f
    mov rcx, qword ptr [rip + g_code_buf]
    movzx edi, byte ptr [rcx + rax - 1]
    and edi, 15
    sub rax, 2
    mov qword ptr [rip + g_code_len], rax
    mov rsi, rbx
    call cg_emit_jcc_back
    pop rbx
    ret
1:  mov rdi, rbx
    mov ebx, eax
    mov r10, qword ptr [rip + g_code_buf]
    call cg_patch_chain
    pop rbx
    ret

# cg_emit_reduction_retry() emits the snapshot lookup and conditional store.
cg_emit_reduction_retry:
    push rbx
    mov rbx, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lpm_retry]
    mov esi, .Lpm_retry_end - .Lpm_retry
    call emit_bytes
    add rbx, qword ptr [rip + g_code_buf]
    mov eax, dword ptr [rip + cg_par_snap_off]
    neg eax
    mov dword ptr [rbx + .Lpm_disp - .Lpm_retry], eax
    pop rbx
    ret

# cg_emit_jmp_back(rdi=target): jmp to an already emitted offset, short form when it reaches
cg_emit_jmp_back:
    push rbx
    mov rbx, rdi
    mov rax, qword ptr [rip + g_code_len]
    sub rbx, rax
    cmp rbx, -126
    jl 1f
    mov edi, 0xEB; call emit_u8
    lea edi, [rbx - 2]
    call emit_u8
    pop rbx
    ret
1:  mov edi, 0xE9; call emit_u8
    lea edi, [rbx - 5]
    call emit_u32
    pop rbx
    ret

# cg_align_loop(): pad a loop's body start to 16 bytes with at most two long NOPs.
# They run once per loop entry; the body then spans as few 64-byte fetch lines as possible.
cg_align_loop:
    mov qword ptr [rip + cg_rax_copy_end], -1
    push rbx
    xor ecx, ecx
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne 1f
    mov ecx, 8
1:  mov rax, qword ptr [rip + g_code_len]
    add eax, ecx
    neg eax
    and eax, 15
    mov ebx, eax
2:  test ebx, ebx
    jz 4f
    mov eax, ebx
    cmp eax, 8
    jbe 3f
    mov eax, 8
3:  sub ebx, eax
    lea rdi, [rip + .Lnop_tab]
    lea rdi, [rdi + rax * 8 - 8]
    mov esi, eax
    call emit_bytes
    jmp 2b
4:  pop rbx
    ret

# cg_align16(): pad with NOPs until the next instruction's load address is 16-byte aligned.
# ELF code starts right after the 120-byte headers, so its offsets are 8 bytes off.
cg_align16:
    xor ecx, ecx
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne 1f
    mov ecx, 8
1:  mov rax, qword ptr [rip + g_code_len]
    add eax, ecx
    test eax, 15
    jz 2f
    push rcx
    mov edi, 0x90
    call emit_u8
    pop rcx
    jmp 1b
2:  ret

# cg_mul_form(rdi=c) -> eax = how `rax * c` can be done without imul: 0 = it can't,
