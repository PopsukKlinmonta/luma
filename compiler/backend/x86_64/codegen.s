# compiler/backend/x86_64/codegen.s - Optimizing Register-Allocating x86_64 Backend
# Pure-ASM direct machine-code emitter featuring:
#   - Hardware register allocation (up to 9 regs in leaf fns, 5 callee-saved in non-leaf)
#   - Zero-frame leaf prologues/epilogues (zero rbp/stack overhead)
#   - Direct reg/imm binary ops & in-place updates (eliminates push/pop stack traffic)
#   - Fused compare-and-branch (including 1-cycle `x % 2 == 0` via `test al, 1`)
#   - Strength reduction (`x / 2^k`, `x % 2^k`, `x * 2^k`, `x * 3` via `lea`)
#   - Compile-time Granlund-Montgomery 64-bit signed magic-number div/mod for constants
#   - Direct & Additive Tail-Recursion-to-Loop Elimination (TRE)
#   - Dead-helper elimination for tiny ELF64 binaries
.intel_syntax noprefix
.include "compiler/common/defs.inc"

# BIN_CHECK opclass: runtime overflow check for the binary node in r12 whose operand type is r15d
# (opclass 0 = add/sub, 1 = mul, 2 = value-range only); skipped when the operand ranges prove it
.macro BIN_CHECK opclass
    mov rdi, r12
    mov esi, \opclass
    mov edx, r15d
    call cg_bin_check
.endm

.equ CG_MAX_VARS,   256
.equ TRE_ACC_REG,   8       # r15 (canonical reg_id 8)
.equ CG_TRAP_CAP,   4096    # pending out-of-line trap stubs per function
.equ CG_FACT_CAP,   4096    # range-fact undo log entries
.equ CG_JS_CAP,     2048    # assigned-variable frame entries

SEC_BSS
.p2align 3
cg_loop_depth:       .quad 0
cg_brk_cnt:          .quad 0
cg_cnt_cnt:          .quad 0
cg_brk_offs:         .space 1024    # 256 x u32
cg_brk_depths:       .space 1024
cg_cnt_offs:         .space 1024
cg_cnt_depths:       .space 1024

# Current function register allocation & frame state
cg_var_loc:          .space CG_MAX_VARS * 4  # i32: >=0 reg_id (0..8), <0 [rbp + off]
cg_used_callee_mask: .quad 0        # bits 0..4 => rbx(4), r12(5), r13(6), r14(7), r15(8)
cg_has_frame:        .quad 0        # 1 if any variable spilled to [rbp - off]
cg_cur_fn_has_drop:  .quad 0        # 1 if current function has owned local Vec<T>/StringBuilder
cg_dest_node:        .quad 0        # root expression constructing a fresh struct
cg_dest_off:         .quad 0        # negative rbp offset, or 0 for hidden return pointer
cg_str_cache_off:    .quad 0        # negative rbp offset of (pointer, byte length), or zero
cg_frame_bytes:      .quad 0        # aligned spill bytes for current function
cg_pad_rsp:          .quad 0        # 1 if extra `sub rsp, 8` needed for 16B align
cg_cur_tre_kind:     .quad 0        # 0=none, 1=direct, 2=additive
cg_try_frame:        .quad 0        # active host-stack try/catch handler frame pointer
cg_fn_tre_top:       .quad 0        # code offset of TRE loop header
cg_tre_rot_off:      .quad 0        # code offset after a leading `if (c) { return ...; }`, or -1
cg_tre_rot_cond:     .quad 0        # its condition c
cg_tre_rot_then:     .quad 0        # code offset of that if's body
cg_if_then_off:      .quad 0        # code offset of the body of the last if emitted
cg_tre_rot_blk:      .quad 0        # that if's body block, emitted at the first loop-back site
cg_sw_done:          .quad 0        # 1 when the shrink-wrap test of the first if ran before the prologue
cg_tre_acc:          .quad 0        # register of the additive tail-recursion accumulator
cg_inl_ret:          .quad 0        # the tail return whose first self call is inlined, or 0
cg_inl_active:       .quad 0        # 1 while that inlined copy is being emitted
cg_tre_add_ret:      .quad 0        # the only additive tail return, whose + an overflow belongs to
cg_cur_nparams:      .quad 0
cg_trap_loc:         .quad 0        # packed (line << 12 | col) of the expression being emitted
cg_cur_vmeta:        .quad 0        # pointer to the current function's per-variable types
cg_arr_elem:         .quad 0        # element type while emitting an array initializer
cg_cur_fn_idx:       .quad 0
cg_cur_seq_off:      .quad 0        # -1 unless parallel binary-rec fn has separate seq entry
cg_fn_loc:           .quad 0        # packed location of the current function (release traps)

# Out-of-line trap stubs, emitted after the function body. 32-byte entries:
# +0 u32 rel32 field offset, +4 u32 packed trap code, +12 u32 stub offset, +16 u8 prefix len, +17 prefix
cg_trap_tab:         .space CG_TRAP_CAP * 32
cg_trap_cnt:         .quad 0
cg_mod_trap:         .space MOD_MAX * 4  # per file: code offset of its trap entry + 1, or 1 once a trap needs one
cg_px_buf:           .space 32
cg_spec_budget:      .quad 0
cg_guard:            .quad 0        # 0, or the jcc byte (0x8x) that skips a trap after the guard test
cg_guard_len:        .quad 0        # length of that test (cg_guard_buf), at most 8 bytes
cg_guard_buf:        .quad 0
cg_ic_cc:            .quad 0        # condition code of the if being converted, or -1 when it is in sil
cg_ic_inv:           .quad 0        # 1 when the else side is computed first (the sides are swapped)
cg_ic_cost:          .quad 0        # cg_spec_ok cost of the then side

# Known value ranges of i64 variables, scoped by an undo log of (var, old lo, old hi)
cg_fact_lo:          .space CG_MAX_VARS * 8
cg_fact_hi:          .space CG_MAX_VARS * 8
cg_fact_log:         .space CG_FACT_CAP * 24
cg_js_var:           .space CG_JS_CAP * 4
cg_js_lo:            .space CG_JS_CAP * 8
cg_js_hi:            .space CG_JS_CAP * 8
cg_js_top:           .quad 0
cg_fact_n:           .quad 0
# The last instruction that set rax to a register copy or a constant, while nothing follows it
cg_rax_start:        .quad 0
cg_rax_end:          .quad 0        # -1 when nothing is known
cg_rax_kind:         .quad 0        # 0 = copy of hardware register cg_rax_val, 1 = constant,
                                    # 2 = register cg_rax_val plus cg_rax_disp
cg_rax_val:          .quad 0
cg_rax_disp:         .quad 0
cg_rax_copy_end:     .quad 0        # g_code_len right after `mov hw, rax`, or -1
cg_rax_copy_hw:      .quad 0        # hw reg that already matches rax at cg_rax_copy_end
cg_rel_le_a:         .quad 0        # var_id a where a <= b holds, or -1
cg_rel_le_b:         .quad 0        # var_id b
cg_var_call_live:    .space CG_MAX_VARS
cg_var_read:         .space CG_MAX_VARS
cg_var_addr:         .space CG_MAX_VARS
cg_var_init:         .space CG_MAX_VARS * 8  # immutable initializer, or null
cg_var_is_param:     .space CG_MAX_VARS
cg_ext_off:          .space 16 * 4       # temp byte offsets for extern "C" call args
cg_var_weight:       .space CG_MAX_VARS * 4
cg_var_order:        .space CG_MAX_VARS * 2
cg_bchk_base:        .space CG_MAX_VARS * 4
cg_bchk_log:         .space 256 * 8
cg_bchk_n:           .quad 0
cg_tail_void_stmt:   .quad 0
cg_cur_fn_node:      .quad 0
cg_par_acc_id:   .quad 0
cg_par_snap_off: .quad 0
cg_par_fb_initial:        .quad 0
cg_par_fb_jne:       .quad 0
cg_par_fb_call:      .quad 0
cg_par_fb_skip:      .quad 0
cg_void_sw_done:     .quad 0
cg_void_sw_op:       .quad 0
cg_void_sw_a:        .quad 0
cg_void_sw_b:        .quad 0
cg_sdc_stop_stmt:    .quad 0
cg_list_stmt:        .quad 0        # current statement in a sequential block

SEC_TEXT

# Low-Level Byte & Register Encoding Primitives
emit_u8:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov byte ptr [rcx + rax], dil
    inc rax
    mov qword ptr [rip + g_code_len], rax
    ret

emit_u32:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

emit_u64:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov qword ptr [rcx + rax], rdi
    add rax, 8
    mov qword ptr [rip + g_code_len], rax
    ret

emit_bytes:
    push rbx
    mov rbx, rsi
    mov rcx, qword ptr [rip + g_code_len]
    mov rax, qword ptr [rip + g_code_buf]
    lea rdx, [rax + rcx]
    mov rsi, rdi
    mov rdi, rdx
    mov rdx, rbx
    call mem_copy
    add qword ptr [rip + g_code_len], rbx
    pop rbx
    ret

add_rodata_cstr:
    push rbx
    push r12
    mov rbx, qword ptr [rip + g_rodata_len]
    mov r12, rsi
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rdx, [rax + rbx]
    mov rsi, rdi
    mov rdi, rdx
    mov rdx, r12
    call mem_copy
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rcx, [rbx + r12]
    mov byte ptr [rax + rcx], 0
    inc rcx
    mov qword ptr [rip + g_rodata_len], rcx
    mov rax, rbx
    pop r12
    pop rbx
    ret

emit_call_helper:
    mov eax, edi
    bts qword ptr [rip + g_used_helpers], rax
    or qword ptr [rip + g_used_helpers], rsi
    push rdi
    mov edi, 0xE8
    call emit_u8
    mov r8, qword ptr [rip + g_code_len]
    xor edi, edi
    call emit_u32
    pop rdx
    mov edi, r8d
    mov esi, PATCH_HELPER
    xor ecx, ecx
    call patch_add
    ret

emit_call_helper2:
    or qword ptr [rip + g_used_helpers2], rsi
    push rbx
    push rdi
    mov edi, 0xE8
    call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi
    call emit_u32
    pop rdx
    mov edi, ebx
    mov esi, PATCH_HELPER
    xor ecx, ecx
    call patch_add
    pop rbx
    ret

# Canonical reg_id (0..8) encoding helpers:
#   0=r10, 1=r11, 2=r8, 3=r9, 4=rbx, 5=r12, 6=r13, 7=r14, 8=r15

# emit_rex_op_rm(edi=opcode, esi=reg_id, edx=modrm_reg_field) -> emits REX(0x48|hi), op, 0xC0|(reg<<3)|r3
emit_rex_op_rm:
    push rbx
    push r12
    push r13
    mov ebx, edi            # opcode
    mov r12d, esi           # reg_id
    mov r13d, edx           # reg field (0..7)
    lea rcx, [rip + .Lreg_hi]
    movzx edi, byte ptr [rcx + r12]
    or edi, 0x48
    call emit_u8
    mov edi, ebx
    call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx eax, byte ptr [rcx + r12]
    shl r13d, 3
    or eax, r13d
    or eax, 0xC0
    mov edi, eax
    call emit_u8
    pop r13
    pop r12
    pop rbx
    ret

# emit_mov_rr(edi=dst_reg_id, esi=src_reg_id) -> mov dst, src
emit_mov_rr:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    lea rcx, [rip + .Lreg_hi]
    movzx eax, byte ptr [rcx + r12]     # hi_src -> REX.R (bit 2)
    shl eax, 2
    movzx edx, byte ptr [rcx + rbx]     # hi_dst -> REX.B (bit 0)
    or eax, edx
    or eax, 0x48
    mov edi, eax
    call emit_u8
    mov edi, 0x89
    call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx eax, byte ptr [rcx + r12]     # r3_src -> reg field
    shl eax, 3
    movzx edx, byte ptr [rcx + rbx]     # r3_dst -> rm field
    or eax, edx
    or eax, 0xC0
    mov edi, eax
    call emit_u8
    pop r12
    pop rbx
    ret

# emit_cmp_rr(edi=lhs_reg_id, esi=rhs_reg_id) -> cmp lhs, rhs (39 /r: cmp r/m, r)
emit_cmp_rr:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    lea rcx, [rip + .Lreg_hi]
    movzx eax, byte ptr [rcx + r12]
    shl eax, 2
    movzx edx, byte ptr [rcx + rbx]
    or eax, edx
    or eax, 0x48
    mov edi, eax
    call emit_u8
    mov edi, 0x39
    call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx eax, byte ptr [rcx + r12]
    shl eax, 3
    movzx edx, byte ptr [rcx + rbx]
    or eax, edx
    or eax, 0xC0
    mov edi, eax
    call emit_u8
    pop r12
    pop rbx
    ret

# emit_push_reg(edi=reg_id) / emit_pop_reg(edi=reg_id)
emit_push_reg:
    push rbx
    mov ebx, edi
    lea rcx, [rip + .Lreg_hi]
    cmp byte ptr [rcx + rbx], 0
    je .Lepr_op
    mov edi, 0x41
    call emit_u8
.Lepr_op:
    lea rcx, [rip + .Lreg_r3]
    movzx edi, byte ptr [rcx + rbx]
    or edi, 0x50
    call emit_u8
    pop rbx
    ret

emit_pop_reg:
    push rbx
    mov ebx, edi
    lea rcx, [rip + .Lreg_hi]
    cmp byte ptr [rcx + rbx], 0
    je .Lepop_op
    mov edi, 0x41
    call emit_u8
.Lepop_op:
    lea rcx, [rip + .Lreg_r3]
    movzx edi, byte ptr [rcx + rbx]
    or edi, 0x58
    call emit_u8
    pop rbx
    ret

# emit_mov_reg_imm64(edi=reg_id, rsi=val)
emit_mov_reg_imm64:
    mov edi, edi
    lea rax, [rip + .Lreg_hw]
    movzx edi, byte ptr [rax + rdi]
    # fall through

# emit_mov_hw_imm(edi=hardware reg 0..15, rsi=val): the shortest mov of a constant
emit_mov_hw_imm:
    push rbx
    push r12
    mov ebx, edi
    mov r12, rsi
    test r12, r12
    jnz 1f
    # xor r32, r32
    cmp ebx, 8
    jb 2f
    mov edi, 0x45; call emit_u8
2:  mov edi, 0x31; call emit_u8
    mov eax, ebx
    and eax, 7
    lea edi, [rax * 8 + rax + 0xC0]
    call emit_u8
    jmp 9f
1:  mov eax, r12d
    cmp rax, r12
    jne 3f
    # mov r32, imm32 (zero-extends)
    cmp ebx, 8
    jb 2f
    mov edi, 0x41; call emit_u8
2:  mov edi, ebx
    and edi, 7
    or edi, 0xB8
    call emit_u8
    mov edi, r12d; call emit_u32
    jmp 9f
3:  mov edi, ebx
    shr edi, 3
    or edi, 0x48
    call emit_u8
    movsxd rax, r12d
    cmp rax, r12
    jne 4f
    # mov r64, sign_ext(imm32)
    mov edi, 0xC7; call emit_u8
    mov edi, ebx
    and edi, 7
    or edi, 0xC0
    call emit_u8
    mov edi, r12d; call emit_u32
    jmp 9f
4:  mov edi, ebx
    and edi, 7
    or edi, 0xB8
    call emit_u8
    mov rdi, r12; call emit_u64
9:  pop r12
    pop rbx
    ret

# emit_mov_hw(edi=dst hardware reg, esi=src hardware reg) -> mov dst, src
emit_mov_hw:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    mov eax, esi
    shr eax, 3
    shl eax, 2
    mov edi, ebx
    shr edi, 3
    or edi, eax
    or edi, 0x48
    call emit_u8
    mov edi, 0x89; call emit_u8
    mov eax, r12d
    and eax, 7
    mov edi, ebx
    and edi, 7
    lea edi, [rdi + rax * 8 + 0xC0]
    call emit_u8
    pop r12
    pop rbx
    ret

# cg_rax_note(rdi=start offset, esi=kind, rdx=value): rax was just set by [start, g_code_len)
cg_rax_note:
    mov qword ptr [rip + cg_rax_start], rdi
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_rax_end], rax
    mov qword ptr [rip + cg_rax_kind], rsi
    mov qword ptr [rip + cg_rax_val], rdx
    ret

# emit_lea_hw(edi=dst hardware reg, esi=base hardware reg, rdx=disp32) -> lea dst, [base + disp]
emit_lea_hw:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12d, esi
    mov r13, rdx
    mov eax, ebx
    shr eax, 3
    shl eax, 2
    mov edi, r12d
    shr edi, 3
    or edi, eax
    or edi, 0x48
    call emit_u8
    mov edi, 0x8D; call emit_u8
    mov eax, ebx
    and eax, 7
    shl eax, 3
    mov edi, r12d
    and edi, 7
    or edi, eax
    movsx rax, r13b
    cmp rax, r13
    mov eax, 0x80
    mov ecx, 0x40
    cmove eax, ecx
    or edi, eax
    call emit_u8
    mov eax, r12d
    and eax, 7
    cmp eax, 4
    jne 1f
    mov edi, 0x24; call emit_u8             # SIB for an r12 base
1:  movsx rax, r13b
    cmp rax, r13
    jne 2f
    mov edi, r13d; call emit_u8
    jmp 3f
2:  mov edi, r13d; call emit_u32
3:  pop r13
    pop r12
    pop rbx
    ret

# cg_rax_lea(edi=base hardware reg, rsi=disp32): lea rax, [base + disp]
cg_rax_lea:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12, rsi
    mov r13, qword ptr [rip + g_code_len]
    mov rdx, rsi
    mov esi, edi
    xor edi, edi
    call emit_lea_hw
    mov rdi, r13
    mov esi, 2
    mov edx, ebx
    call cg_rax_note
    mov qword ptr [rip + cg_rax_disp], r12
    pop r13
    pop r12
    pop rbx
    ret

# cg_rax_from_hw(edi=hardware reg): mov rax, reg
cg_rax_from_hw:
    mov rax, qword ptr [rip + g_code_len]
    cmp rax, qword ptr [rip + cg_rax_copy_end]
    jne 1f
    mov eax, edi
    cmp rax, qword ptr [rip + cg_rax_copy_hw]
    jne 1f
    mov qword ptr [rip + cg_rax_copy_end], -1
    mov qword ptr [rip + cg_rax_end], -1
    ret
1:  push rbx
    push r12
    mov ebx, edi
    mov r12, qword ptr [rip + g_code_len]
    xor edi, edi
    mov esi, ebx
    call emit_mov_hw
    mov rdi, r12
    xor esi, esi
    mov edx, ebx
    call cg_rax_note
    pop r12
    pop rbx
    ret

# cg_rax_reuse() -> eax = 1 after removing the instruction that set rax, which nobody else
# reads; rdx = cg_rax_kind, rcx = cg_rax_val then. eax = 0 when rax holds a computed value.
cg_rax_reuse:
    xor eax, eax
    mov rcx, qword ptr [rip + cg_rax_end]
    cmp rcx, qword ptr [rip + g_code_len]
    jne 9f
    mov qword ptr [rip + cg_rax_end], -1
    mov rcx, qword ptr [rip + cg_rax_start]
    mov qword ptr [rip + g_code_len], rcx
    mov rdx, qword ptr [rip + cg_rax_kind]
    mov rcx, qword ptr [rip + cg_rax_val]
    inc eax
9:  ret

# cg_rax_take(edi=dst hardware reg): mov dst, rax where rax is dead afterwards
cg_rax_take:
    push rbx
    mov ebx, edi
    call cg_rax_reuse
    test eax, eax
    jz 1f
    mov edi, ebx
    mov rsi, rcx
    test edx, edx
    jnz 2f
    cmp ecx, ebx
    je 9f
    call emit_mov_hw
    jmp 9f
2:  cmp edx, 2
    je 3f
    call emit_mov_hw_imm
    jmp 9f
3:  mov rdx, qword ptr [rip + cg_rax_disp]
    call emit_lea_hw
    jmp 9f
1:  mov edi, ebx
    xor esi, esi
    call emit_mov_hw
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_rax_copy_end], rax
    mov eax, ebx
    mov qword ptr [rip + cg_rax_copy_hw], rax
9:  pop rbx
    ret

# cg_arg_simple(rdi=expr idx) -> eax = 1 for a constant or a variable in a register that is not
# an argument register: moving it into an argument register needs no other register
cg_arg_simple:
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdi + NODE_OFF_KIND]
    mov eax, 1
    cmp ecx, NODE_INT
    je 9f
    cmp ecx, NODE_BOOL
    je 9f
    xor eax, eax
    cmp ecx, NODE_IDENT
    jne 9f
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    call cg_get_var_loc
    test eax, eax
    js 8f
    lea rcx, [rip + .Lreg_hw]
    movzx ecx, byte ptr [rcx + rax]
    mov eax, 1
    cmp ecx, 8
    je 8f
    cmp ecx, 9
    jne 9f
8:  xor eax, eax
9:  ret

# emit_pop_hw(edi=hardware reg) -> pop reg
emit_pop_hw:
    push rdi
    cmp edi, 8
    jb 1f
    mov edi, 0x41; call emit_u8
1:  pop rdi
    and edi, 7
    or edi, 0x58
    jmp emit_u8

# cg_rax_push(): push rax where rax is dead afterwards
cg_rax_push:
    cmp qword ptr [rip + cg_rax_kind], 2
    je 3f
    call cg_rax_reuse
    test eax, eax
    jz 3f
    test edx, edx
    jnz 2f
    push rcx
    cmp ecx, 8
    jb 1f
    mov edi, 0x41; call emit_u8
1:  pop rdi
    and edi, 7
    or edi, 0x50
    jmp emit_u8
2:  movsxd rax, ecx
    cmp rax, rcx
    jne 4f
    push rcx
    mov edi, 0x68; call emit_u8             # push imm32
    pop rdi
    jmp emit_u32
4:  mov edi, 0
    mov rsi, rcx
    call emit_mov_hw_imm
3:  mov edi, 0x50
    jmp emit_u8

# emit_add_reg_imm(edi=reg_id, rsi=imm64) / emit_sub_reg_imm(edi=reg_id, rsi=imm64)
# Only call when imm fits in signed 32-bit
emit_add_reg_imm:
    push rbx
    push r12
    mov ebx, edi
    mov r12, rsi
    movsx rax, r12b
    cmp rax, r12
    jne .Leari_32
    mov edi, 0x83
    mov esi, ebx
    xor edx, edx            # /0 = add
    call emit_rex_op_rm
    mov edi, r12d
    call emit_u8
    jmp .Leari_ret
.Leari_32:
    mov edi, 0x81
    mov esi, ebx
    xor edx, edx
    call emit_rex_op_rm
    mov edi, r12d
    call emit_u32
.Leari_ret:
    pop r12
    pop rbx
    ret

emit_sub_reg_imm:
    push rbx
    push r12
    mov ebx, edi
    mov r12, rsi
    movsx rax, r12b
    cmp rax, r12
    jne .Lesri_32
    mov edi, 0x83
    mov esi, ebx
    mov edx, 5              # /5 = sub
    call emit_rex_op_rm
    mov edi, r12d
    call emit_u8
    jmp .Lesri_ret
.Lesri_32:
    mov edi, 0x81
    mov esi, ebx
    mov edx, 5
    call emit_rex_op_rm
    mov edi, r12d
    call emit_u32
.Lesri_ret:
    pop r12
    pop rbx
    ret

# emit_load_imm_rax(rdi=val)
emit_load_imm_rax:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, qword ptr [rip + g_code_len]
    mov rsi, rdi
    xor edi, edi
    call emit_mov_hw_imm
    mov rdi, r12
    mov esi, 1
    mov rdx, rbx
    call cg_rax_note
    pop r12
    pop rbx
    ret

# cg_get_var_loc(edi=var_id) -> eax (>=0 reg_id, <0 stack_off)
cg_get_var_loc:
    lea rcx, [rip + cg_var_loc]
    mov eax, dword ptr [rcx + rdi * 4]
    ret

# cg_load_var_rax(edi=var_id) -> loads variable into RAX
cg_load_var_rax:
    call cg_get_var_loc
    cmp eax, 0
    jl .Lclv_stack
    lea rcx, [rip + .Lreg_hw]
    movzx edi, byte ptr [rcx + rax]
    jmp cg_rax_from_hw
.Lclv_stack:
    push rax
    mov edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    mov edi, 0x85; call emit_u8
    pop rdi
    jmp emit_u32

# cg_store_var_rax(edi=var_id) -> stores RAX into variable; RAX is dead afterwards
cg_store_var_rax:
    call cg_get_var_loc
    cmp eax, 0
    jl .Lcsv_stack
    lea rcx, [rip + .Lreg_hw]
    movzx edi, byte ptr [rcx + rax]
    jmp cg_rax_take
.Lcsv_stack:
    push rax
    cmp qword ptr [rip + cg_rax_kind], 2
    je 3f
    call cg_rax_reuse
    test eax, eax
    jz 3f
    test edx, edx
    jnz 2f
    # mov [rbp + off], src
    push rcx
    mov edi, ecx
    shr edi, 3
    shl edi, 2
    or edi, 0x48
    call emit_u8
    mov edi, 0x89; call emit_u8
    pop rcx
    and ecx, 7
    lea edi, [rcx * 8 + 0x85]
    call emit_u8
    pop rdi
    jmp emit_u32
2:  movsxd rax, ecx
    cmp rax, rcx
    jne 4f
    # mov qword ptr [rbp + off], imm32
    push rcx
    mov edi, 0x48; call emit_u8
    mov edi, 0xC7; call emit_u8
    mov edi, 0x85; call emit_u8
    pop rax
    pop rdi
    push rax
    call emit_u32
    pop rdi
    jmp emit_u32
4:  xor edi, edi
    mov rsi, rcx
    call emit_mov_hw_imm
3:    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0x85; call emit_u8
    pop rdi
    jmp emit_u32

# Granlund-Montgomery Signed 64-Bit Constant Magic-Number Div / Mod
# compute_magic_s64(rdi=d > 1) -> rax=M, edx=shift_s, ecx=need_add (0/1)
compute_magic_s64:
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rbx, rdi            # d
    mov r10, 1
    shl r10, 63             # two63 = 0x8000000000000000

    # anc = (two63 - 1) - (two63 % d)
    mov rax, r10
    xor edx, edx
    div rbx                 # rax = q2, rdx = r2 = two63 % d
    mov r14, rax            # q2
    mov r15, rdx            # r2

    mov r11, r10
    dec r11                 # 0x7FFFFFFFFFFFFFFF
    sub r11, rdx            # r11 = anc

    # q1, r1 = divmod(two63, anc)
    mov rax, r10
    xor edx, edx
    div r11
    mov r12, rax            # q1
    mov r13, rdx            # r1

    mov ecx, 63             # p = 63

.Lmag_loop:
    inc ecx
    shl r12, 1              # q1 <<= 1
    shl r13, 1              # r1 <<= 1
    cmp r13, r11
    jb .Lmag_c2
    inc r12
    sub r13, r11
.Lmag_c2:
    shl r14, 1              # q2 <<= 1
    shl r15, 1              # r2 <<= 1
    cmp r15, rbx
    jb .Lmag_chk
    inc r14
    sub r15, rbx
.Lmag_chk:
    mov rax, rbx
    sub rax, r15            # delta = d - r2
    cmp r12, rax
    jb .Lmag_loop
    ja .Lmag_done
    test r13, r13
    jz .Lmag_loop

.Lmag_done:
    lea rax, [r14 + 1]      # M = q2 + 1
    mov edx, ecx
    sub edx, 64             # s = p - 64
    mov rcx, rax
    shr rcx, 63             # need_add = (M >> 63) & 1

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_emit_magic_divmod(rdi=d > 1, esi=is_mod (0=/, 1=%), edx=1 if x >= 0)
# Assumes dividend x is already in RAX; emits result in RAX.
cg_emit_magic_divmod:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, rdi            # d
    lea r13d, [rsi + rdx * 2] # bit 0 = is_mod, bit 1 = nonnegative x
    call compute_magic_s64
    mov r14, rax            # M
    mov r15d, edx           # s
    mov ebx, ecx            # need_add

    # mov rcx, rax (48 89 C1) - save original x
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    # movabs rdx, M (48 BA <M>)
    mov edi, 0x48; call emit_u8; mov edi, 0xBA; call emit_u8
    mov rdi, r14;  call emit_u64
    test ebx, ebx
    jz 1f
    test r13d, 2
    jz 1f
    # x >= 0 and M >= 2^63: mul rdx (48 F7 E2) gives the high half of x * M directly
    mov edi, 0x48; call emit_u8; mov edi, 0xF7; call emit_u8; mov edi, 0xE2; call emit_u8
    jmp .Lmdm_shift
1:  # imul rdx (48 F7 EA) -> rdx = signed high 64 bits of rax * M
    mov edi, 0x48; call emit_u8; mov edi, 0xF7; call emit_u8; mov edi, 0xEA; call emit_u8

    test ebx, ebx
    jz .Lmdm_shift
    # add rdx, rcx (48 01 CA)
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xCA; call emit_u8

.Lmdm_shift:
    test r15d, r15d
    jz .Lmdm_sign
    # sar rdx, s (48 C1 FA <s>)
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xFA; call emit_u8
    mov edi, r15d; call emit_u8

.Lmdm_sign:
    test r13d, 2
    jnz .Lmdm_sign_done
    # mov rax, rcx (48 89 C8); shr rax, 63 (48 C1 E8 3F); add rdx, rax (48 01 C2)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC8; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xE8; call emit_u8; mov edi, 0x3F; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xC2; call emit_u8

.Lmdm_sign_done:
    test r13d, 1
    jnz .Lmdm_mod
    mov edi, 2
    call cg_rax_from_hw                     # quotient: mov rax, rdx
    jmp .Lmdm_ret

.Lmdm_mod:
    # Remainder = rcx - rdx * d
    movsxd rax, r12d
    cmp rax, r12
    jne .Lmdm_mod64
    # imul rdx, rdx, d32 (48 69 D2 <d32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xD2; call emit_u8
    mov edi, r12d; call emit_u32
    jmp .Lmdm_sub
.Lmdm_mod64:
    # movabs rax, d64; imul rdx, rax (48 0F AF D0)
    mov edi, 0x48; call emit_u8; mov edi, 0xB8; call emit_u8
    mov rdi, r12;  call emit_u64
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xAF; call emit_u8; mov edi, 0xD0; call emit_u8
.Lmdm_sub:
    # sub rcx, rdx (48 29 D1); mov rax, rcx
    mov edi, 0x48; call emit_u8; mov edi, 0x29; call emit_u8; mov edi, 0xD1; call emit_u8
    mov edi, 1
    call cg_rax_from_hw

.Lmdm_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# cg_patch_loop_jumps(rdi=target_off, rsi=offs_arr, rdx=depths_arr, rcx=cnt_ptr)
cg_patch_loop_jumps:
    push rbx
    push r12
    push r13
    mov r12, qword ptr [rcx]
    mov r13, qword ptr [rip + cg_loop_depth]
    mov r10, qword ptr [rip + g_code_buf]
    xor r8d, r8d
    xor r9d, r9d
.Lplj_loop:
    cmp r8, r12
    jae .Lplj_done
    mov eax, dword ptr [rdx + r8 * 4]
    cmp rax, r13
    jne .Lplj_keep
    mov ebx, dword ptr [rsi + r8 * 4]
    mov rax, rdi
    lea r11, [rbx + 4]
    sub rax, r11
    mov dword ptr [r10 + rbx], eax
    jmp .Lplj_next
.Lplj_keep:
    mov ebx, dword ptr [rsi + r8 * 4]
    mov dword ptr [rsi + r9 * 4], ebx
    mov dword ptr [rdx + r9 * 4], eax
    inc r9
.Lplj_next:
    inc r8
    jmp .Lplj_loop
.Lplj_done:
    mov qword ptr [rcx], r9
    pop r13
    pop r12
    pop rbx
    ret

# cg_set_loc(rdi=node_ptr) / cg_set_loc_tok(edi=tok_idx): remember a source position for runtime errors
cg_set_loc:
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
cg_set_loc_tok:
    mov eax, edi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_LINE]
    cmp ecx, TRAP_LINE_MAX
    jbe 2f
    mov ecx, TRAP_LINE_MAX
2:  mov edx, dword ptr [rax + TOK_OFF_COL]
    cmp edx, 4095
    jbe 1f
    mov edx, 4095
1:  shl ecx, 12
    or ecx, edx
    mov dword ptr [rip + cg_trap_loc], ecx
    ret

# cg_emit_trap(edi=kind): mov edi, loc | (kind - 1) << 30; call __rt_trap   (TRAP_STUB_LEN bytes)
cg_emit_trap:
    push rbx
    lea ebx, [edi - 1]
    shl ebx, TRAP_KIND_SHIFT
    or ebx, dword ptr [rip + cg_trap_loc]
    mov edi, 0xBF; call emit_u8
    mov edi, ebx; call emit_u32
    call cg_trap_call
    pop rbx
    ret

# cg_trap_call(): call __rt_trap. With more than one source file the call goes to the trap entry
# of the current function's file, `lea r9, [rip + path]; jmp __rt_trap`, emitted after the runtime.
cg_trap_call:
    cmp qword ptr [rip + g_mod_count], 1
    ja 1f
    mov edi, HELPER_TRAP
    mov esi, HBIT_TRAP
    jmp emit_call_helper
1:  push rbx
    or qword ptr [rip + g_used_helpers], HBIT_TRAP
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ebx, byte ptr [rax + FN_OFF_MOD]
    lea rax, [rip + cg_mod_trap]
    mov dword ptr [rax + rbx * 4], 1
    mov edi, 0xE8
    call emit_u8
    mov rdi, qword ptr [rip + g_code_len]
    push rdi
    xor edi, edi
    call emit_u32
    pop rdi
    mov esi, PATCH_TRAP_MOD
    mov edx, ebx
    xor ecx, ecx
    call patch_add
    pop rbx
    ret

# cg_emit_skip_trap(edi=short jcc opcode taken when everything is fine, esi=trap kind)
cg_emit_skip_trap:
    mov rdx, qword ptr [rip + g_code_len]
# cg_emit_skip_trap_px(edi, esi, rdx=code offset): the bytes emitted since rdx become the stub's
# prefix (run before __rt_trap). The hot path keeps only an inverted `jcc rel32` to the cold stub.
cg_emit_skip_trap_px:
    cmp esi, TRAP_OVERFLOW
    jne .Lst_go
    cmp qword ptr [rip + g_no_ovf_checks], 0
    je .Lst_go
    mov qword ptr [rip + g_code_len], rdx
    ret
.Lst_go:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov ebx, edi
    mov r12d, esi
    mov r13, rdx
    mov r14, qword ptr [rip + g_code_len]
    sub r14, r13                            # prefix length (< 16)
    mov rsi, qword ptr [rip + g_code_buf]
    add rsi, r13
    lea rdi, [rip + cg_px_buf]
    movdqu xmm0, xmmword ptr [rsi]
    movdqu xmmword ptr [rdi], xmm0
    mov qword ptr [rip + g_code_len], r13

    # A guarded trap first runs `<guard test>; jcc resume`: it only fires on its own path
    mov rax, qword ptr [rip + cg_guard]
    test eax, eax
    jz 1f
    mov rcx, qword ptr [rip + cg_guard_len]
    lea rdi, [rip + cg_px_buf]
    movdqu xmm0, xmmword ptr [rdi]
    movdqu xmmword ptr [rdi + rcx + 6], xmm0
    mov rdx, qword ptr [rip + cg_guard_buf]
    mov qword ptr [rdi], rdx
    mov byte ptr [rdi + rcx], 0x0F
    mov byte ptr [rdi + rcx + 1], al
    mov dword ptr [rdi + rcx + 2], 0
    lea r14d, [r14d + ecx + 6]
    cmp r14d, 15
    ja .Lst_inline
1:
    mov rax, qword ptr [rip + cg_trap_cnt]
    cmp rax, CG_TRAP_CAP
    jae .Lst_inline
    shl rax, 5
    lea r15, [rip + cg_trap_tab]
    add r15, rax
    pxor xmm0, xmm0
    movdqu xmmword ptr [r15], xmm0
    movdqu xmmword ptr [r15 + 16], xmm0
    lea rax, [r13 + 2]
    mov dword ptr [r15], eax
    lea eax, [r12d - 1]
    shl eax, TRAP_KIND_SHIFT
    cmp qword ptr [rip + g_release], 0
    je .Lst_dbg
    or eax, TRAP_REL_FLAG
    or eax, dword ptr [rip + cg_fn_loc]
    jmp .Lst_px
.Lst_dbg:
    or eax, dword ptr [rip + cg_trap_loc]
.Lst_px:
    mov dword ptr [r15 + 4], eax
    mov eax, r14d
    cmp qword ptr [rip + cg_guard], 0
    je 1f
    or eax, 0x80                            # guarded: never shared, resume patched at flush
    mov rcx, qword ptr [rip + cg_guard_len]
    add ecx, 2
    mov dword ptr [r15 + 8], ecx            # where the resume rel32 sits in the prefix
1:  mov byte ptr [r15 + 16], al
    lea rsi, [rip + cg_px_buf]
    mov ecx, r14d
    lea rdi, [r15 + 17]
    rep movsb
    inc qword ptr [rip + cg_trap_cnt]
    mov edi, 0x0F; call emit_u8
    mov edi, ebx
    xor edi, 0xF1                           # short ok-jcc 7x -> near trap-jcc 0F 8(x^1)
    call emit_u8
    xor edi, edi; call emit_u32
    jmp .Lst_ret
.Lst_inline:
    cmp qword ptr [rip + cg_guard], 0
    je 1f
    mov rcx, qword ptr [rip + cg_guard_len]
    lea eax, [r14d + TRAP_STUB_LEN - 6]     # the guard resumes after the inline stub
    sub eax, ecx
    lea rdx, [rip + cg_px_buf]
    mov dword ptr [rdx + rcx + 2], eax
1:  mov edi, ebx; call emit_u8
    lea edi, [r14d + TRAP_STUB_LEN]; call emit_u8
    test r14d, r14d
    jz 1f
    lea rdi, [rip + cg_px_buf]
    mov esi, r14d
    call emit_bytes
1:  mov edi, r12d
    call cg_emit_trap
.Lst_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_flush_traps(): emit the current function's pending trap stubs (identical ones are shared).
# Each stub is `[prefix] mov edi, code; call __rt_trap`. With --release the first stub falls into
# a shared `lea r8, [rip + function name]; call __rt_trap` and the others jump back to it.
cg_flush_traps:
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor ebx, ebx
    mov r15, -1                             # code offset of the shared release tail
.Lft_loop:
    cmp rbx, qword ptr [rip + cg_trap_cnt]
    jae .Lft_done
    mov r12, rbx
    shl r12, 5
    lea rax, [rip + cg_trap_tab]
    add r12, rax
    lea r8, [rip + cg_trap_tab]
    xor ecx, ecx
    test byte ptr [r12 + 16], 0x80
    jnz .Lft_new
.Lft_dup:
    cmp rcx, rbx
    jae .Lft_new
    mov rax, qword ptr [r8 + 4]
    cmp rax, qword ptr [r12 + 4]
    jne .Lft_dnext
    mov rax, qword ptr [r8 + 16]
    cmp rax, qword ptr [r12 + 16]
    jne .Lft_dnext
    mov rax, qword ptr [r8 + 24]
    cmp rax, qword ptr [r12 + 24]
    jne .Lft_dnext
    mov eax, dword ptr [r8 + 12]
    jmp .Lft_have
.Lft_dnext:
    inc rcx
    add r8, 32
    jmp .Lft_dup
.Lft_new:
    mov r13, qword ptr [rip + g_code_len]
    movzx esi, byte ptr [r12 + 16]
    and esi, 0x7F
    test esi, esi
    jz 1f
    lea rdi, [r12 + 17]
    call emit_bytes
    test byte ptr [r12 + 16], 0x80
    jz 1f
    mov eax, dword ptr [r12]
    add eax, 4                              # resume right after the hot-path jcc
    mov edx, dword ptr [r12 + 8]
    add rdx, r13
    lea rcx, [rdx + 4]
    sub eax, ecx
    add rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx], eax
1:  mov edi, 0xBF; call emit_u8
    mov edi, dword ptr [r12 + 4]; call emit_u32
    cmp qword ptr [rip + g_release], 0
    je 5f
    cmp r15, -1
    jne 2f
    mov r15, qword ptr [rip + g_code_len]   # the first release stub falls into the shared tail
    mov edi, 0x4C; call emit_u8             # lea r8, [rip + name]
    mov edi, 0x8D; call emit_u8
    mov edi, 0x05; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov rdi, qword ptr [rax + FN_OFF_NAME_PTR]
    mov esi, dword ptr [rax + FN_OFF_NAME_LEN]
    call add_rodata_cstr
    mov edi, r14d
    mov esi, PATCH_RODATA
    mov edx, eax
    xor ecx, ecx
    call patch_add
5:  call cg_trap_call
    jmp 4f
2:  mov rax, r15                            # jmp back to the shared tail (short when in range)
    sub rax, qword ptr [rip + g_code_len]
    sub rax, 2
    cmp rax, -128
    jl 3f
    push rax
    mov edi, 0xEB; call emit_u8
    pop rdi; call emit_u8
    jmp 4f
3:  sub rax, 3
    push rax
    mov edi, 0xE9; call emit_u8
    pop rdi; call emit_u32
4:  mov eax, r13d
.Lft_have:
    mov dword ptr [r12 + 12], eax
    mov ecx, dword ptr [r12]
    sub eax, ecx
    sub eax, 4
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + rcx], eax
    inc rbx
    jmp .Lft_loop
.Lft_done:
    mov qword ptr [rip + cg_trap_cnt], 0
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_facts_reset(): forget every known variable range (start of a function)
cg_facts_reset:
    lea rdi, [rip + cg_fact_lo]
    lea rsi, [rip + cg_fact_hi]
    mov rax, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    xor ecx, ecx
1:  mov qword ptr [rdi + rcx * 8], rax
    mov qword ptr [rsi + rcx * 8], rdx
    inc ecx
    cmp ecx, CG_MAX_VARS
    jb 1b
    mov qword ptr [rip + cg_fact_n], 0
    mov qword ptr [rip + cg_js_top], 0
    mov qword ptr [rip + cg_rax_end], -1
    mov qword ptr [rip + cg_rax_copy_end], -1
    mov qword ptr [rip + cg_rel_le_a], -1
    mov qword ptr [rip + cg_rel_le_b], -1
    mov qword ptr [rip + cg_bchk_n], 0
    lea rdi, [rip + cg_bchk_base]
    mov esi, CG_MAX_VARS * 4
    call mem_zero
    ret

# cg_fact_ok(edi=var_id) -> eax = 1 if var is an i64 scalar whose range is tracked
cg_fact_ok:
    xor eax, eax
    cmp edi, CG_MAX_VARS
    jae 9f
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + rdi * 4], TY_I64
    sete al
9:  ret

# cg_fact_put(edi=var_id, rsi=lo, rdx=hi): record a range (undone by cg_fact_undo)
cg_fact_put:
    mov eax, edi
    cmp rax, qword ptr [rip + cg_rel_le_a]
    je 7f
    cmp rax, qword ptr [rip + cg_rel_le_b]
    jne 6f
7:  mov qword ptr [rip + cg_rel_le_a], -1
    mov qword ptr [rip + cg_rel_le_b], -1
6:  push rsi
    push rdx
    call cg_fact_ok
    pop rdx
    pop rsi
    test eax, eax
    jz 9f
    mov rax, qword ptr [rip + cg_fact_n]
    cmp rax, CG_FACT_CAP
    jae 8f
    lea r8, [rax + rax * 2]
    lea rcx, [rip + cg_fact_log]
    lea r8, [rcx + r8 * 8]
    mov edi, edi
    mov qword ptr [r8], rdi
    lea r9, [rip + cg_fact_lo]
    mov rcx, qword ptr [r9 + rdi * 8]
    mov qword ptr [r8 + 8], rcx
    mov qword ptr [r9 + rdi * 8], rsi
    lea r9, [rip + cg_fact_hi]
    mov rcx, qword ptr [r9 + rdi * 8]
    mov qword ptr [r8 + 16], rcx
    mov qword ptr [r9 + rdi * 8], rdx
    inc rax
    mov qword ptr [rip + cg_fact_n], rax
9:  ret
8:  # Log full: forget the variable instead; an unknown range is sound in every scope
    mov edi, edi
    mov rax, 0x8000000000000000
    lea rcx, [rip + cg_fact_lo]
    mov qword ptr [rcx + rdi * 8], rax
    not rax
    lea rcx, [rip + cg_fact_hi]
    mov qword ptr [rcx + rdi * 8], rax
    ret

# cg_fact_kill(edi=var_id): the variable may now hold any value
cg_fact_kill:
    cmp edi, CG_MAX_VARS
    jae 1f
    lea rcx, [rip + cg_bchk_base]
    mov dword ptr [rcx + rdi * 4], 0
1:  mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    jmp cg_fact_put

cg_bchk_clear:
    mov qword ptr [rip + cg_rax_copy_end], -1
    mov qword ptr [rip + cg_bchk_n], 0
    lea rdi, [rip + cg_bchk_base]
    mov esi, CG_MAX_VARS * 4
    jmp mem_zero

cg_bchk_undo:
    mov rax, qword ptr [rip + cg_bchk_n]
    lea r8, [rip + cg_bchk_log]
    lea r9, [rip + cg_bchk_base]
1:  cmp rax, rdi
    jbe 2f
    dec rax
    mov ecx, dword ptr [r8 + rax * 8]
    mov edx, dword ptr [r8 + rax * 8 + 4]
    mov dword ptr [r9 + rcx * 4], edx
    jmp 1b
2:  mov qword ptr [rip + cg_bchk_n], rax
    ret

# cg_fact_narrow(edi=var_id, rsi=lo, rdx=hi): intersect the known range of var with [lo, hi]
cg_fact_narrow:
    cmp edi, CG_MAX_VARS
    jae 9f
    mov eax, edi
    lea rcx, [rip + cg_fact_lo]
    cmp rsi, qword ptr [rcx + rax * 8]
    cmovl rsi, qword ptr [rcx + rax * 8]
    lea rcx, [rip + cg_fact_hi]
    cmp rdx, qword ptr [rcx + rax * 8]
    cmovg rdx, qword ptr [rcx + rax * 8]
    jmp cg_fact_put
9:  ret

# cg_fact_undo(rdi=log mark): restore ranges recorded after the mark
cg_fact_undo:
    mov rax, qword ptr [rip + cg_fact_n]
    lea r9, [rip + cg_fact_lo]
    lea r10, [rip + cg_fact_hi]
1:  cmp rax, rdi
    jbe 2f
    dec rax
    lea r8, [rax + rax * 2]
    lea rcx, [rip + cg_fact_log]
    lea r8, [rcx + r8 * 8]
    mov rcx, qword ptr [r8]
    mov rdx, qword ptr [r8 + 8]
    mov qword ptr [r9 + rcx * 8], rdx
    mov rdx, qword ptr [r8 + 16]
    mov qword ptr [r10 + rcx * 8], rdx
    jmp 1b
2:  mov qword ptr [rip + cg_fact_n], rax
    mov qword ptr [rip + cg_rel_le_a], -1
    mov qword ptr [rip + cg_rel_le_b], -1
    ret

# Assigned-variable frames: the scalars a statement may write, with a joined range for each.
# An if statement unions the ranges at the end of each branch that falls through; a loop
# forgets them at its head, because a later iteration may see any value written by the body.

# cg_js_add(edi=var_id, rsi=frame base): add the variable to the frame [base, top) once
cg_js_add:
    push rdi
    push rsi
    call cg_fact_ok
    pop rsi
    pop rdi
    test eax, eax
    jz 9f
    mov rax, qword ptr [rip + cg_js_top]
    lea rcx, [rip + cg_js_var]
    mov rdx, rsi
1:  cmp rdx, rax
    jae 2f
    cmp dword ptr [rcx + rdx * 4], edi
    je 9f
    inc rdx
    jmp 1b
2:  cmp rax, CG_JS_CAP
    jae cg_fact_kill                        # no room: forget it before the statement instead
    mov dword ptr [rcx + rax * 4], edi
    mov rdx, 0x7FFFFFFFFFFFFFFF             # empty range until a path reaches the join
    lea rcx, [rip + cg_js_lo]
    mov qword ptr [rcx + rax * 8], rdx
    not rdx
    lea rcx, [rip + cg_js_hi]
    mov qword ptr [rcx + rax * 8], rdx
    inc rax
    mov qword ptr [rip + cg_js_top], rax
9:  ret

# cg_collect_asg(rdi=stmt idx, rsi=frame base): add every scalar the statement may assign
cg_collect_asg:
    push rbx
    push r12
    push r13
    mov r13, rsi
    cmp rdi, -1
    je 9f
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK;     je .Lca_block
    cmp eax, NODE_LET;       je .Lca_var
    cmp eax, NODE_ASSIGN;    je .Lca_var
    cmp eax, NODE_IF;        je .Lca_if
    cmp eax, NODE_WHILE;     je .Lca_b
    cmp eax, NODE_FOR;       je .Lca_for
    cmp eax, NODE_FOR_RANGE; je .Lca_loopvar
    cmp eax, NODE_FOR_EACH;  je .Lca_loopvar
    cmp eax, NODE_SWITCH;    je .Lca_switch
    cmp eax, NODE_CASE;      je .Lca_case
    cmp eax, NODE_TRY;       je .Lca_try
    jmp 9f
.Lca_block:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1
    je 9f
    mov rdi, rbx
    mov rsi, r13
    call cg_collect_asg
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
.Lca_var:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, r13
    call cg_js_add
    jmp 9f
.Lca_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    call cg_collect_asg
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    mov rsi, r13
    call cg_collect_asg
    jmp .Lca_c
.Lca_loopvar:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, r13
    call cg_js_add
    jmp .Lca_c
.Lca_if:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    call cg_collect_asg
.Lca_c:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov rsi, r13
    call cg_collect_asg
    jmp 9f
.Lca_b:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    call cg_collect_asg
    jmp 9f
.Lca_switch:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, r13
    call cg_js_add
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Lca_c
    mov rdi, rbx; mov rsi, r13; call cg_collect_asg
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
.Lca_case:
    mov rbx, qword ptr [r12 + NODE_OFF_B]
2:  cmp rbx, -1; je .Lca_c
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, -1; je 3f
    push rax; mov rsi, r13; call cg_js_add; pop rax
3:  movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
.Lca_try:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, -1; je 4f
    mov rsi, r13; call cg_js_add
4:  mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call cg_collect_asg
    jmp .Lca_b
9:  pop r13
    pop r12
    pop rbx
    ret

# cg_scan_bc(rdi=stmt idx) -> eax: bit 0 = a break, bit 1 = a continue for the enclosing loop
cg_scan_bc:
    push rbx
    push r12
    push r13
    xor r13d, r13d
    cmp rdi, -1
    je 9f
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BREAK
    jne 1f
    mov r13d, 1
    jmp 9f
1:  cmp eax, NODE_CONTINUE
    jne 2f
    mov r13d, 2
    jmp 9f
2:  cmp eax, NODE_IF
    jne 4f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_scan_bc
    or r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_scan_bc
    or r13d, eax
    jmp 9f
4:  cmp eax, NODE_SWITCH
    jne 6f
    mov rbx, qword ptr [r12 + NODE_OFF_B]
7:  cmp rbx, -1; je 8f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_C]
    call cg_scan_bc
    or r13d, eax
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 7b
8:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_scan_bc
    or r13d, eax
    jmp 9f
6:  cmp eax, NODE_TRY
    jne 10f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_scan_bc
    or r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_scan_bc
    or r13d, eax
    jmp 9f
10: cmp eax, NODE_BLOCK
    jne 9f
    mov rbx, qword ptr [r12 + NODE_OFF_A]
5:  cmp rbx, -1
    je 9f
    mov rdi, rbx
    call cg_scan_bc
    or r13d, eax
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 5b
9:  mov eax, r13d
    pop r13
    pop r12
    pop rbx
    ret

# cg_sink_pick(rdi=while node ptr) -> rax = idx of the next to last body statement `v = e` when the
# loop is a top-level statement of the function without break or continue, the last statement
# assigns another variable without reading v, e does not read that variable, the condition does
# not read v and nothing after the loop mentions v; else -1
cg_sink_pick:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r15, -1
    cmp qword ptr [rip + cg_loop_depth], 0
    jne 9f
    cmp qword ptr [rip + cg_inl_active], 0
    jne 9f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1
    je 9f
    call cg_scan_bc
    test eax, eax
    jnz 9f
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK
    jne 9f
    mov rbx, qword ptr [rax + NODE_OFF_A]   # find the last two statements
    cmp rbx, -1
    je 9f
1:  mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rax + NODE_OFF_NEXT]
    cmp rcx, -1
    je 9f
    mov rdx, rcx
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1
    je 2f
    mov rbx, rcx
    jmp 1b
2:  mov r13, rax                            # d = v = e
    mov r14, rdx                            # t
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN
    jne 9f
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN
    jne 9f
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    cmp edi, dword ptr [r14 + NODE_OFF_SYM]
    je 9f
    call cg_var_type
    cmp eax, TY_I64
    jne 9f
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov esi, dword ptr [r13 + NODE_OFF_SYM]
    call cg_mentions
    test eax, eax
    jnz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, dword ptr [r13 + NODE_OFF_SYM]
    call cg_mentions
    test eax, eax
    jnz 9f
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    mov esi, dword ptr [r14 + NODE_OFF_SYM]
    call cg_mentions
    test eax, eax
    jnz 9f
    # The loop must be a top-level statement; the ones after it must not mention v
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_B]
    cmp rax, -1
    je 9f
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]
3:  cmp r14, -1
    je 9f
    mov rax, r14
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    cmp rax, r12
    jne 3b
4:  cmp r14, -1
    je 5f
    mov rdi, r14
    mov esi, dword ptr [r13 + NODE_OFF_SYM]
    call cg_mentions
    test eax, eax
    jnz 9f
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [r14 + NODE_OFF_NEXT]
    jmp 4b
5:  mov r15, r13
    sub r15, qword ptr [rip + g_nodes]
    shr r15, NODE_SHIFT
9:  mov rax, r15
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_mentions(rdi=node idx, esi=var id) -> eax = 1 when the subtree may read or write the variable
cg_mentions:
    push rbx
    push r12
    push r13
    mov r13d, esi
    xor eax, eax
    cmp rdi, -1
    je 9f
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [r12 + NODE_OFF_KIND]
    cmp ecx, NODE_INT;          je 9f
    cmp ecx, NODE_STR;          je 9f
    cmp ecx, NODE_BOOL;         je 9f
    cmp ecx, NODE_BREAK;        je 9f
    cmp ecx, NODE_CONTINUE;     je 9f
    cmp ecx, NODE_LEN;          je 9f
    cmp ecx, NODE_IDENT;        je .Lmn_sym
    cmp ecx, NODE_BLOCK;        je .Lmn_list
    cmp ecx, NODE_CALL;         je .Lmn_list
    cmp ecx, NODE_ARRAY_LIT;    je .Lmn_list
    cmp ecx, NODE_UNARY;        je .Lmn_a
    cmp ecx, NODE_CAST;         je .Lmn_a
    cmp ecx, NODE_RETURN;       je .Lmn_a
    cmp ecx, NODE_EXPR_STMT;    je .Lmn_a
    cmp ecx, NODE_INDEX;        je .Lmn_a
    cmp ecx, NODE_BINARY;       je .Lmn_ab
    cmp ecx, NODE_INDEX_ASSIGN; je .Lmn_ab
    cmp ecx, NODE_WHILE;        je .Lmn_ab
    cmp ecx, NODE_IF;           je .Lmn_abc
    cmp ecx, NODE_FOR;          je .Lmn_abcd
    cmp ecx, NODE_LET;          je .Lmn_sym_a
    cmp ecx, NODE_ASSIGN;       je .Lmn_sym_a
    cmp ecx, NODE_FOR_RANGE;    je .Lmn_sym_abc
    cmp ecx, NODE_FOR_EACH;     je .Lmn_sym_ac
    jmp 8f
.Lmn_sym:
    cmp dword ptr [r12 + NODE_OFF_SYM], r13d
    je 8f
    jmp 9f
.Lmn_list:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1
    je 9f
    mov rdi, rbx
    mov esi, r13d
    call cg_mentions
    test eax, eax
    jnz 9f
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
.Lmn_sym_a:
    cmp dword ptr [r12 + NODE_OFF_SYM], r13d
    je 8f
.Lmn_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp 7f
.Lmn_sym_ac:
    cmp dword ptr [r12 + NODE_OFF_SYM], r13d
    je 8f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call cg_mentions
    test eax, eax
    jnz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    jmp 7f
.Lmn_sym_abc:
    cmp dword ptr [r12 + NODE_OFF_SYM], r13d
    je 8f
    jmp .Lmn_abc
.Lmn_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    mov esi, r13d
    call cg_mentions
    test eax, eax
    jnz 9f
.Lmn_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, r13d
    call cg_mentions
    test eax, eax
    jnz 9f
.Lmn_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call cg_mentions
    test eax, eax
    jnz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
7:  mov esi, r13d
    call cg_mentions
    jmp 9f
8:  mov eax, 1
9:  pop r13
    pop r12
    pop rbx
    ret

# cg_expr_safe(rdi=expr idx) -> eax = 1 when the expression can neither trap nor have an effect
# with the current facts: variables, constants, comparisons, bitwise and/or/xor, i64 + - * that
# are proven to fit, and i64 / % by a divisor that is at least 1
cg_expr_safe:
    push rbx
    push r12
    xor eax, eax
    cmp rdi, -1
    je 9f
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [r12 + NODE_OFF_KIND]
    cmp ecx, NODE_INT
    je 8f
    cmp ecx, NODE_BOOL
    je 8f
    cmp ecx, NODE_IDENT
    je .Les_ident
    cmp ecx, NODE_BINARY
    jne 9f
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_expr_safe
    test eax, eax
    jz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_expr_safe
    test eax, eax
    jz 9f
    cmp ebx, TOK_EQ
    jb 1f
    cmp ebx, TOK_GE
    jbe 8f
1:  xor eax, eax
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_I64
    jne 9f
    cmp ebx, TOK_AMP;     je 8f
    cmp ebx, TOK_PIPE;    je 8f
    cmp ebx, TOK_CARET;   je 8f
    cmp ebx, TOK_SLASH;   je 2f
    cmp ebx, TOK_PERCENT; je 2f
    cmp ebx, TOK_PLUS;    je 3f
    cmp ebx, TOK_MINUS;   je 3f
    cmp ebx, TOK_STAR;    jne 9f
3:  mov rdi, r12
    call cg_bin_range
    jmp 9f
2:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_expr_range
    cmp rax, 1
    setge al
    movzx eax, al
    jmp 9f
.Les_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_var_type
    cmp eax, TY_I64
    je 8f
    cmp eax, TY_BOOL
    je 8f
    xor eax, eax
    jmp 9f
8:  mov eax, 1
9:  pop r12
    pop rbx
    ret

# cg_js_union(rdi=frame base): widen each entry by its variable's current range
cg_js_union:
    mov rax, qword ptr [rip + cg_js_top]
    lea r8, [rip + cg_js_var]
    lea r9, [rip + cg_js_lo]
    lea r10, [rip + cg_js_hi]
    lea r11, [rip + cg_fact_lo]
    lea rsi, [rip + cg_fact_hi]
1:  cmp rdi, rax
    jae 9f
    mov ecx, dword ptr [r8 + rdi * 4]
    mov rdx, qword ptr [r11 + rcx * 8]
    cmp rdx, qword ptr [r9 + rdi * 8]
    jge 2f
    mov qword ptr [r9 + rdi * 8], rdx
2:  mov rdx, qword ptr [rsi + rcx * 8]
    cmp rdx, qword ptr [r10 + rdi * 8]
    jle 3f
    mov qword ptr [r10 + rdi * 8], rdx
3:  inc rdi
    jmp 1b
9:  ret

# cg_js_apply(rdi=frame base): give each variable its joined range, then pop the frame
cg_js_apply:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rdi
1:  cmp rbx, qword ptr [rip + cg_js_top]
    jae 3f
    lea rax, [rip + cg_js_lo]
    mov rsi, qword ptr [rax + rbx * 8]
    lea rax, [rip + cg_js_hi]
    mov rdx, qword ptr [rax + rbx * 8]
    cmp rsi, rdx
    jg 2f                                   # no path reaches the join
    lea rax, [rip + cg_js_var]
    mov edi, dword ptr [rax + rbx * 4]
    call cg_fact_put
2:  inc rbx
    jmp 1b
3:  mov qword ptr [rip + cg_js_top], r12
    pop r12
    pop rbx
    ret

# cg_js_forget(rdi=frame base): every variable in the frame may hold any value
cg_js_forget:
    push rbx
    mov rbx, rdi
1:  cmp rbx, qword ptr [rip + cg_js_top]
    jae 2f
    lea rax, [rip + cg_js_var]
    mov edi, dword ptr [rax + rbx * 4]
    call cg_fact_kill
    inc rbx
    jmp 1b
2:  pop rbx
    ret

# cg_loop_enter(rdi=loop node ptr) -> rax = frame base | cg_scan_bc bits << 32
# Pushes the loop's assigned-variable frame and sets the ranges that hold at the loop head.
cg_loop_enter:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov rbx, qword ptr [rip + cg_js_top]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_WHILE
    jne 1f
    mov r13, qword ptr [r12 + NODE_OFF_B]
    jmp 3f
1:  cmp eax, NODE_FOR
    jne 2f
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov rsi, rbx
    call cg_collect_asg
    mov r13, qword ptr [r12 + NODE_OFF_D]
    jmp 3f
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, rbx
    call cg_js_add
    mov r13, qword ptr [r12 + NODE_OFF_C]
3:  mov rdi, r13
    mov rsi, rbx
    call cg_collect_asg
    # Invalidate proven-in-bounds facts for every variable modified in this loop
    mov ecx, ebx
    lea r8, [rip + cg_js_var]
    lea r9, [rip + cg_bchk_base]
31: cmp rcx, qword ptr [rip + cg_js_top]
    jae 32f
    mov eax, dword ptr [r8 + rcx * 4]
    cmp eax, CG_MAX_VARS
    jae 33f
    mov dword ptr [r9 + rax * 4], 0
33: inc rcx
    jmp 31b
32: mov rdi, r13
    call cg_scan_bc
    shl rax, 32
    or rbx, rax
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_WHILE
    je 4f
    cmp eax, NODE_FOR
    je 5f
    # Range loops have no explicit step node. Forget the iterator and
    # find a fixed point for the loop-carried scalars in the body.
    cmp eax, NODE_FOR_RANGE; jne 8f
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP; jnz 8f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 8f
    # A call may write through a pointer that escaped from this function.
    lea rdi, [rip + cg_var_addr]
    xor eax, eax
    mov ecx, CG_MAX_VARS / 8
    repe scasq
    jne 8f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_fact_kill
    mov rdx, -1
    mov rcx, -1
    jmp 7f
8:  mov edi, ebx
    call cg_js_forget
    jmp 6f
5:  mov rdx, qword ptr [r12 + NODE_OFF_C]
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    jmp 7f
4:  mov rdx, -1
    mov rcx, qword ptr [r12 + NODE_OFF_A]
7:  mov edi, ebx
    mov rsi, r13
    call cg_loop_fix
6:  mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

# cg_loop_fix(rdi=frame base, rsi=body, rdx=step statement or -1, rcx=cond or -1): give each
# variable the loop assigns a range that holds at every iteration.
cg_loop_fix:
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rcx                                # [rsp] = loop cond node idx (-1 if none)
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rax, qword ptr [rip + cg_js_top]
    sub rax, rbx
    jz .Llf_ret
    add rax, qword ptr [rip + cg_fact_n]
    cmp rax, CG_FACT_CAP
    jae .Llf_forget
    # One undo entry per variable; later rounds write the ranges in place
    mov r14, rbx
1:  cmp r14, qword ptr [rip + cg_js_top]
    jae 2f
    lea rax, [rip + cg_js_var]
    mov edi, dword ptr [rax + r14 * 4]
    lea rax, [rip + cg_fact_lo]
    mov rsi, qword ptr [rax + rdi * 8]
    lea rax, [rip + cg_fact_hi]
    mov rdx, qword ptr [rax + rdi * 8]
    call cg_fact_put
    inc r14
    jmp 1b
2:  xor r15d, r15d                          # round
.Llf_round:
    mov r14, rbx
1:  cmp r14, qword ptr [rip + cg_js_top]
    jae 2f
    lea rax, [rip + cg_js_var]
    mov ecx, dword ptr [rax + r14 * 4]
    lea rax, [rip + cg_fact_lo]
    mov rdx, qword ptr [rax + rcx * 8]
    lea rax, [rip + cg_js_lo]
    mov qword ptr [rax + r14 * 8], rdx
    lea rax, [rip + cg_fact_hi]
    mov rdx, qword ptr [rax + rcx * 8]
    lea rax, [rip + cg_js_hi]
    mov qword ptr [rax + r14 * 8], rdx
    inc r14
    jmp 1b
2:  push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rsp + 8]            # loop cond
    cmp rdi, -1
    je 21f
    xor esi, esi
    call cg_fact_cond
21: mov rdi, r12
    mov rsi, rbx
    call cg_fix_walk
    mov rdi, r13
    mov rsi, rbx
    call cg_fix_walk
    pop rdi
    call cg_fact_undo
    xor r8d, r8d                            # changed
    mov r14, rbx
1:  cmp r14, qword ptr [rip + cg_js_top]
    jae 2f
    lea rax, [rip + cg_js_var]
    mov ecx, dword ptr [rax + r14 * 4]
    lea rax, [rip + cg_js_lo]
    mov rsi, qword ptr [rax + r14 * 8]
    lea rax, [rip + cg_js_hi]
    mov rdx, qword ptr [rax + r14 * 8]
    lea r9, [rip + cg_fact_lo]
    lea r10, [rip + cg_fact_hi]
    cmp rsi, qword ptr [r9 + rcx * 8]
    je 3f
    mov r8d, 1
    cmp r15, 2
    jb 3f
    mov rsi, 0x8000000000000000
3:  cmp rdx, qword ptr [r10 + rcx * 8]
    je 4f
    mov r8d, 1
    cmp r15, 2
    jb 4f
    mov rdx, 0x7FFFFFFFFFFFFFFF
4:  mov qword ptr [r9 + rcx * 8], rsi
    mov qword ptr [r10 + rcx * 8], rdx
    inc r14
    jmp 1b
2:  test r8d, r8d
    jz .Llf_ret
    inc r15
    cmp r15, 5
    jb .Llf_round
.Llf_forget:
    mov rdi, rbx
    call cg_js_forget
.Llf_ret:
    pop rcx
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_fix_walk(rdi=stmt idx, rsi=frame base): widen the frame's ranges (cg_js_lo/hi) by every value
# the statement may store, mirroring cg_collect_asg
cg_fix_walk:
    push rbx
    push r12
    push r13
    mov r13, rsi
    cmp rdi, -1
    je 9f
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK;     je .Lfw_block
    cmp eax, NODE_LET;       je .Lfw_var
    cmp eax, NODE_ASSIGN;    je .Lfw_var
    cmp eax, NODE_IF;        je .Lfw_if
    cmp eax, NODE_WHILE;     je .Lfw_b
    cmp eax, NODE_FOR;       je .Lfw_for
    cmp eax, NODE_FOR_RANGE; je .Lfw_loopvar
    cmp eax, NODE_FOR_EACH;  je .Lfw_loopvar
    cmp eax, NODE_SWITCH;    je .Lfw_switch
    cmp eax, NODE_CASE;      je .Lfw_case
    cmp eax, NODE_TRY;       je .Lfw_try
    jmp 9f
.Lfw_block:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1
    je 9f
    mov rdi, rbx
    mov rsi, r13
    call cg_fix_walk
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
.Lfw_var:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_expr_range
    mov rsi, rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    push rdi
    push rsi
    push rdx
    call .Lfw_join
    pop rdx
    pop rsi
    pop rdi
    # Immutable const local inside loop body: propagate its range within this round
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET
    jne 9f
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT
    jnz 9f
    call cg_fact_put
    jmp 9f
.Lfw_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    call cg_fix_walk
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    mov rsi, r13
    call cg_fix_walk
    jmp .Lfw_c
.Lfw_loopvar:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    call .Lfw_join
    jmp .Lfw_c
.Lfw_switch:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    call .Lfw_join
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Lfw_c
    mov rdi, rbx; mov rsi, r13; call cg_fix_walk
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
.Lfw_case:
    mov rbx, qword ptr [r12 + NODE_OFF_B]
2:  cmp rbx, -1; je .Lfw_c
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, -1; je 3f
    push rax
    mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    call .Lfw_join
    pop rax
3:  movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
.Lfw_try:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, -1; je 4f
    mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    call .Lfw_join
4:  mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call cg_fix_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call cg_fix_walk
    jmp 9f
    jmp .Lfw_c
.Lfw_if:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    call cg_fix_walk
.Lfw_c:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov rsi, r13
    call cg_fix_walk
    jmp 9f
.Lfw_b:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    call cg_fix_walk
9:  pop r13
    pop r12
    pop rbx
    ret
# edi = var, rsi = lo, rdx = hi, r13 = frame base: widen the var's entry
.Lfw_join:
    mov rax, qword ptr [rip + cg_js_top]
    lea rcx, [rip + cg_js_var]
    mov r8, r13
1:  cmp r8, rax
    jae 9f
    cmp dword ptr [rcx + r8 * 4], edi
    je 2f
    inc r8
    jmp 1b
2:  lea rcx, [rip + cg_js_lo]
    cmp rsi, qword ptr [rcx + r8 * 8]
    jge 3f
    mov qword ptr [rcx + r8 * 8], rsi
3:  lea rcx, [rip + cg_js_hi]
    cmp rdx, qword ptr [rcx + r8 * 8]
    jle 9f
    mov qword ptr [rcx + r8 * 8], rdx
9:  ret

# cg_loop_leave(rdi=loop node ptr, rsi=cg_loop_enter result): ranges after the loop, pop the frame
cg_loop_leave:
    push rbx
    push r12
    mov r12, rdi
    mov rbx, rsi
    bt rbx, 32
    jc 2f
    # Without a break the loop ends only when its condition fails
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp eax, NODE_WHILE
    je 1f
    cmp eax, NODE_FOR
    jne 3f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
1:  mov esi, 1
    call cg_fact_cond
    jmp 3f
2:  mov edi, ebx
    call cg_js_forget
3:  mov eax, ebx
    mov qword ptr [rip + cg_js_top], rax
    pop r12
    pop rbx
    ret

# cg_range_arith(edi=op, r8=lo1, r9=hi1, r10=lo2, r11=hi2) -> eax = 1 if `x op y` can never
# overflow i64, with the result range in rsi (lo) and rdx (hi)
cg_range_arith:
    cmp edi, TOK_PLUS
    je .Lra_add
    cmp edi, TOK_MINUS
    je .Lra_sub
    cmp edi, TOK_STAR
    je .Lra_mul
    jmp .Lra_no
.Lra_add:
    mov rsi, r8
    add rsi, r10
    jo .Lra_no
    mov rdx, r9
    add rdx, r11
    jo .Lra_no
    jmp .Lra_yes
.Lra_sub:
    mov rsi, r8
    sub rsi, r11
    jo .Lra_no
    mov rdx, r9
    sub rdx, r10
    jo .Lra_no
    jmp .Lra_yes
.Lra_mul:
    mov rsi, r8
    imul rsi, r10
    jo .Lra_no
    mov rdx, rsi
    mov rax, r8
    imul rax, r11
    jo .Lra_no
    cmp rax, rsi; cmovl rsi, rax
    cmp rax, rdx; cmovg rdx, rax
    mov rax, r9
    imul rax, r10
    jo .Lra_no
    cmp rax, rsi; cmovl rsi, rax
    cmp rax, rdx; cmovg rdx, rax
    mov rax, r9
    imul rax, r11
    jo .Lra_no
    cmp rax, rsi; cmovl rsi, rax
    cmp rax, rdx; cmovg rdx, rax
.Lra_yes:
    mov eax, 1
    ret
.Lra_no:
    xor eax, eax
    ret

# cg_expr_range(rdi=node_idx) -> rax = lo, rdx = hi (i64.MIN..i64.MAX when unknown)
cg_expr_range:
    mov rax, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdi + NODE_OFF_KIND]
    cmp ecx, NODE_INT
    je .Ler_int
    cmp ecx, NODE_IDENT
    je .Ler_ident
    cmp ecx, NODE_LEN
    je .Ler_len
    cmp ecx, NODE_BINARY
    je .Ler_bin
9:  ret
.Ler_len:
    mov eax, dword ptr [rdi + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE
    jb 1f
    shr eax, 16
    mov edx, eax
    ret
1:  xor eax, eax
    mov rdx, 0x0FFFFFFFFFFFFFFF
    ret
.Ler_int:
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz 9b
    mov rax, qword ptr [rdi + NODE_OFF_A]
    mov rdx, rax
    ret
.Ler_ident:
    push rax
    push rdx
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    push rdi
    call cg_fact_ok
    pop rdi
    pop rdx
    mov ecx, eax
    pop rax
    test ecx, ecx
    jz 9b
    lea rcx, [rip + cg_fact_lo]
    mov rax, qword ptr [rcx + rdi * 8]
    lea rcx, [rip + cg_fact_hi]
    mov rdx, qword ptr [rcx + rdi * 8]
    ret
.Ler_bin:
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64
    jne 9b
    push rdi
    call cg_bin_range
    pop rdi
    test eax, eax
    jz cg_trap_range
    mov rax, rsi
    ret

# cg_trap_range(rdi=i64 binary node ptr) -> rax = lo, rdx = hi of the value when the operation
# completes: a result outside i64 traps instead of reaching any later code
cg_trap_range:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call cg_expr_range
    mov r12, rax
    mov r13, rdx
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call cg_expr_range
    mov r14, rax
    mov r15, rdx
    mov r8, 0x8000000000000000
    mov r9, 0x7FFFFFFFFFFFFFFF
    mov ecx, dword ptr [rbx + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;    je .Ltr_add
    cmp ecx, TOK_MINUS;   je .Ltr_sub
    cmp ecx, TOK_SLASH;   je .Ltr_div
    cmp ecx, TOK_PERCENT; je .Ltr_mod
    cmp ecx, TOK_AMP;     je .Ltr_and
    cmp ecx, TOK_STAR;    je .Ltr_mul
.Ltr_sq:
    mov rdi, rbx
    call cg_is_square
    test eax, eax
    jz .Ltr_none
    xor eax, eax
    mov rdx, r9
    jmp .Ltr_ret
.Ltr_none:
    mov rax, r8
    mov rdx, r9
    jmp .Ltr_ret
.Ltr_add:
    # Saturate the bounds: an overflowing sum never completes
    mov rax, r12
    add rax, r14
    cmovo rax, r8
    mov rdx, r13
    add rdx, r15
    cmovo rdx, r9
    jmp .Ltr_ret
.Ltr_sub:
    mov rax, r12
    sub rax, r15
    cmovo rax, r8
    mov rdx, r13
    sub rdx, r14
    cmovo rdx, r9
    jmp .Ltr_ret
.Ltr_mul:
    # x * c with a constant c >= 1: a product that completes is a multiple of c inside i64
    cmp r14, r15
    jne 1f
    cmp r14, 1
    jl .Ltr_sq
    mov r10, r14
    jmp 2f
1:  cmp r12, r13
    jne .Ltr_sq
    cmp r12, 1
    jl .Ltr_sq
    mov r10, r12
    mov r12, r14
    mov r13, r15
2:  mov rax, r8; cqo; idiv r10; imul rax, r10
    mov r11, rax                            # lowest multiple of c
    mov rax, r9; cqo; idiv r10; imul rax, r10
    mov rdi, rax                            # highest multiple of c
    mov rax, r12
    imul rax, r10
    jno 3f
    mov rax, r11
    test r12, r12
    cmovns rax, rdi
3:  mov rsi, rax
    mov rdx, r13
    imul rdx, r10
    jno 4f
    mov rdx, rdi
    test r13, r13
    cmovle rdx, r11
4:  mov rax, rsi
    jmp .Ltr_ret
.Ltr_div:
    # Divisor in [lo2, hi2] with lo2 >= 1: x / y is monotonic in x and in y
    cmp r14, 1
    jl .Ltr_none
    mov rax, r12; cqo; idiv r14; mov r10, rax
    mov rax, r12; cqo; idiv r15
    cmp rax, r10; cmovg rax, r10
    mov r10, rax
    mov rax, r13; cqo; idiv r14; mov r11, rax
    mov rax, r13; cqo; idiv r15
    cmp rax, r11; cmovl rax, r11
    mov rdx, rax
    mov rax, r10
    jmp .Ltr_ret
.Ltr_mod:
    # Divisor in [lo2, hi2] with lo2 >= 1: |x % y| < hi2, with the sign of x
    cmp r14, 1
    jl .Ltr_none
    lea rdx, [r15 - 1]
    mov rax, rdx
    neg rax
    cmp r12, rax; cmovg rax, r12
    cmp r13, rdx; cmovl rdx, r13
    xor ecx, ecx
    test r12, r12; cmovns rax, rcx
    test r13, r13; cmovle rdx, rcx
    jmp .Ltr_ret
.Ltr_and:
    # A nonnegative operand bounds the result to [0, its maximum]
    test r12, r12
    js 1f
    test r14, r14
    js 2f
    cmp r13, r15; cmovg r13, r15
    jmp 2f
1:  test r14, r14
    js .Ltr_none
    mov r13, r15
2:  xor eax, eax
    mov rdx, r13
.Ltr_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_bin_range(rdi=i64 binary node ptr) -> eax = 1 if it cannot overflow; rsi/rdx = result range
cg_bin_range:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call cg_expr_range
    mov r12, rax
    mov r13, rdx
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call cg_expr_range
    mov r14, rax
    mov r15, rdx
    mov edi, dword ptr [rbx + NODE_OFF_EXTRA]
    mov r8, r12
    mov r9, r13
    mov r10, r14
    mov r11, r15
    call cg_range_arith
    test eax, eax
    jz 1f
    # If `b - a` and `a <= b` is currently proven, clamp lo >= 0
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_MINUS
    jne 2f
    mov rax, qword ptr [rbx + NODE_OFF_A]
    mov rcx, qword ptr [rbx + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 2f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 2f
    mov r8d, dword ptr [rcx + NODE_OFF_SYM]
    cmp r8, qword ptr [rip + cg_rel_le_a]; jne 2f
    mov r8d, dword ptr [rax + NODE_OFF_SYM]
    cmp r8, qword ptr [rip + cg_rel_le_b]; jne 2f
    xor ecx, ecx
    test rsi, rsi
    cmovs rsi, rcx
2:  mov rdi, rbx
    call cg_is_square
    test eax, eax
    mov eax, 1
    jz 1f
    xor ecx, ecx
    test rsi, rsi
    cmovs rsi, rcx
1:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_try_lea(rsi=disp32) -> eax = 1 after emitting `lea rax, [reg + disp]` for the i64 node in
# r12 (`reg + c` or `reg - c`) when it is proven not to overflow
cg_try_lea:
    xor eax, eax
    test rsi, rsi
    jz 9f
    movsxd rax, esi
    cmp rax, rsi
    mov eax, 0
    jne 9f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_I64
    jne 9f
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    push rbx
    push r13
    mov rbx, rsi
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax
    xor eax, eax
    test r13d, r13d
    js 8f
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 7f
    mov rdi, r12
    call cg_bin_range
    test eax, eax
    jz 8f
7:  lea rcx, [rip + .Lreg_hw]
    movzx edi, byte ptr [rcx + r13]
    mov rsi, rbx
    call cg_rax_lea
    mov eax, 1
8:  pop r13
    pop rbx
9:  ret

# cg_spec_ok(rdi=expr idx) -> eax = 1 when the expression may run on a path where it is not
# wanted: no calls, memory or division that can fault, its traps can be guarded, and it is small
cg_spec_ok:
    xor eax, eax
    cmp rdi, -1
    je 9f
    dec qword ptr [rip + cg_spec_budget]
    js 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdi + NODE_OFF_KIND]
    cmp ecx, NODE_INT
    je 8f
    cmp ecx, NODE_BOOL
    je 8f
    cmp ecx, NODE_IDENT
    je .Lso_ident
    cmp ecx, NODE_UNARY
    je .Lso_unary
    cmp ecx, NODE_BINARY
    jne 9f
    mov ecx, dword ptr [rdi + NODE_OFF_EXTRA]
    cmp ecx, TOK_SLASH
    je .Lso_div
    cmp ecx, TOK_PERCENT
    je .Lso_div
    cmp ecx, TOK_PLUS
    jb 9f
    cmp ecx, TOK_GE
    jbe .Lso_ab
    cmp ecx, TOK_AMP
    jb 9f
    cmp ecx, TOK_CARET
    jbe .Lso_ab
    cmp ecx, TOK_SHL
    je .Lso_ab
    cmp ecx, TOK_SHR
    je .Lso_ab
    cmp ecx, TOK_PLUS_WRAP
    jb 9f
    cmp ecx, TOK_STAR_SAT
    ja 9f
    jmp .Lso_ab
.Lso_div:
    mov rax, qword ptr [rdi + NODE_OFF_B]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    mov eax, 0
    jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, 1                              # a constant divisor >= 1 never faults
    jl 9f
    lea rax, [rcx - 1]
    test rax, rcx
    mov eax, 0
    jz .Lso_ab
    sub qword ptr [rip + cg_spec_budget], 3 # a multiply-and-shift division costs more
    js 9f
.Lso_ab:
    push rdi
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call cg_spec_ok
    pop rdi
    test eax, eax
    jz 9f
    mov rdi, qword ptr [rdi + NODE_OFF_B]
    jmp cg_spec_ok
.Lso_unary:
    mov ecx, dword ptr [rdi + NODE_OFF_EXTRA]
    cmp ecx, TOK_MINUS
    je 1f
    cmp ecx, TOK_BANG
    je 1f
    cmp ecx, TOK_TILDE
    jne 9f
1:  mov rdi, qword ptr [rdi + NODE_OFF_A]
    jmp cg_spec_ok
.Lso_ident:
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    call cg_var_type
    movzx ecx, al
    xor eax, eax
    cmp ecx, TY_STR
    je 9f
    cmp ecx, TY_VOID
    je 9f
    cmp ecx, TY_SLICE_BASE
    jae 9f
8:  mov eax, 1
9:  ret

# cg_cond_cheap(rdi=cond idx) -> eax = 1 for a comparison of variables and constants, or
# `x % 2 == k`: testing it again only reads registers or the stack and sets flags (and rax)
cg_cond_cheap:
    xor eax, eax
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    mov ecx, dword ptr [rdi + NODE_OFF_EXTRA]
    cmp ecx, TOK_EQ
    jb 9f
    cmp ecx, TOK_GE
    ja 9f
    mov rsi, qword ptr [rdi + NODE_OFF_B]
    shl rsi, NODE_SHIFT
    add rsi, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rsi + NODE_OFF_KIND]
    cmp edx, NODE_INT
    je 1f
    cmp edx, NODE_IDENT
    jne 9f
1:  mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_INT
    je 8f
    cmp eax, NODE_IDENT
    je 8f
    xor eax, eax
    cmp ecx, TOK_NEQ                        # x % 2 ==/!= 0
    ja 9f
    cmp edx, NODE_INT
    jne 9f
    cmp qword ptr [rsi + NODE_OFF_A], 0
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_PERCENT
    jne 9f
    mov rsi, qword ptr [rdi + NODE_OFF_B]
    shl rsi, NODE_SHIFT
    add rsi, qword ptr [rip + g_nodes]
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INT
    jne 9f
    cmp qword ptr [rsi + NODE_OFF_A], 2
    jne 9f
    mov rsi, qword ptr [rdi + NODE_OFF_A]
    shl rsi, NODE_SHIFT
    add rsi, qword ptr [rip + g_nodes]
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT
    jne 9f
8:  mov eax, 1
9:  ret

# cg_emit_cond_cc(rdi=cond idx) -> eax = condition code that holds when cond is true
cg_emit_cond_cc:
    call cg_emit_branch_if_false
    mov rcx, qword ptr [rip + g_code_buf]
    movzx edx, byte ptr [rcx + rax - 1]
    sub rax, 2
    mov qword ptr [rip + g_code_len], rax
    mov eax, edx
    and eax, 15
    xor eax, 1
    ret

# emit_cmov_hw(edi=cc, esi=dst hardware reg, edx=src hardware reg) -> cmovcc dst, src
emit_cmov_hw:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12d, esi
    mov r13d, edx
    mov eax, r12d
    shr eax, 3
    shl eax, 2
    mov edi, r13d
    shr edi, 3
    or edi, eax
    or edi, 0x48
    call emit_u8
    mov edi, 0x0F; call emit_u8
    lea edi, [rbx + 0x40]; call emit_u8
    mov eax, r12d
    and eax, 7
    mov edi, r13d
    and edi, 7
    lea edi, [rdi + rax * 8 + 0xC0]
    call emit_u8
    pop r13
    pop r12
    pop rbx
    ret

# cg_guard_take(rdi=code offset) -> eax = 1 when the code since rdx is one cmp/test that only
# reads variable registers; it becomes the guard test (cg_guard_buf) and is removed from the code
cg_guard_take:
    mov rcx, qword ptr [rip + g_code_len]
    sub rcx, rdi                            # length
    mov rsi, qword ptr [rip + g_code_buf]
    add rsi, rdi                            # bytes
    xor eax, eax
    xor edx, edx                            # REX
    xor r8d, r8d                            # position
    movzx r9d, byte ptr [rsi]
    mov r10d, r9d
    and r10d, 0xF0
    cmp r10d, 0x40
    jne 1f
    mov edx, r9d
    inc r8d
1:  movzx r9d, byte ptr [rsi + r8]          # opcode
    movzx r10d, byte ptr [rsi + r8 + 1]     # modrm
    mov r11d, r10d
    and r11d, 0xC0
    cmp r11d, 0xC0
    jne 9f
    lea r11, [r8 + 2]                       # length without an immediate
    cmp r9d, 0x39
    je 2f
    cmp r9d, 0x3B
    je 2f
    cmp r9d, 0x85
    je 2f
    cmp r9d, 0x84
    je 2f
    mov eax, r10d
    and eax, 0x38
    cmp r9d, 0xF6
    je 3f
    cmp r9d, 0x83
    jne 8f
    cmp eax, 0x38                           # 83 /7 ib: cmp r/m64, imm8
    jne 8f
    inc r11
    jmp 4f
3:  test eax, eax                           # F6 /0 ib: test r/m8, imm8
    jnz 8f
    inc r11
    jmp 4f
2:  # both fields name registers: check the reg field too
    mov eax, r10d
    shr eax, 3
    and eax, 7
    mov r9d, edx
    shl r9d, 1
    and r9d, 8                              # REX.R
    or eax, r9d
    call .Lgt_varreg
    jz 8f
4:  mov eax, r10d
    and eax, 7
    mov r9d, edx
    and r9d, 1
    shl r9d, 3                              # REX.B
    or eax, r9d
    call .Lgt_varreg
    jz 8f
    cmp r11, rcx
    jne 8f
    cmp rcx, 8
    ja 8f
    mov qword ptr [rip + cg_guard_len], rcx
    mov rax, qword ptr [rsi]
    mov qword ptr [rip + cg_guard_buf], rax
    mov qword ptr [rip + g_code_len], rdi
    mov eax, 1
    ret
8:  xor eax, eax
9:  ret
.Lgt_varreg:                                # ZF clear when hw reg eax is not rax/rcx/rdx/rsi/rdi/rsp/rbp
    cmp eax, 3
    je 1f
    cmp eax, 8
    jae 1f
    cmp eax, eax
    ret
1:  test esp, esp
    ret

# cg_if_single_asg(rdi=block idx, esi=var id or -1) -> rax = rhs idx of the block's only statement
# when it is `var = rhs` (any var when esi = -1, returned in edx), else -1
cg_if_single_asg:
    mov rax, -1
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BLOCK
    jne 9f
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_ASSIGN
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_NEXT], -1
    jne 9f
    mov edx, dword ptr [rdi + NODE_OFF_SYM]
    cmp esi, -1
    je 1f
    cmp edx, esi
    jne 9f
1:  mov rax, qword ptr [rdi + NODE_OFF_A]
9:  ret

# cg_try_ifconv(rdi=NODE_IF ptr) -> eax = 1 after emitting `if (c) { v = a; } else { v = b; }`
# (or without the else) as a conditional move: c goes to sil, a to rdi and b to v, then
# `test sil, sil; cmovnz v, rdi`. A trap in a or b fires only when its own side was chosen.
cg_try_ifconv:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32                             # [rsp] lo_a, [rsp+8] hi_a, [rsp+16] lo_b, [rsp+24] hi_b
    mov r12, rdi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, -1
    call cg_if_single_asg
    cmp rax, -1
    je .Lic_no
    mov r13, rax                            # a
    mov ebx, edx                            # v
    mov r14, -1                             # b (-1: v keeps its value)
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je 1f
    mov esi, ebx
    call cg_if_single_asg
    cmp rax, -1
    je .Lic_no
    mov r14, rax
1:  mov edi, ebx
    call cg_var_type
    cmp eax, TY_I64
    jne .Lic_no
    mov edi, ebx
    call cg_get_var_loc
    test eax, eax
    js .Lic_no
    lea rcx, [rip + .Lreg_hw]
    movzx r15d, byte ptr [rcx + rax]        # v's hardware register
    mov qword ptr [rip + cg_ic_inv], 0
    mov qword ptr [rip + cg_spec_budget], 6
    mov rdi, r13
    call cg_spec_ok
    test eax, eax
    jz .Lic_no
    mov rax, qword ptr [rip + cg_spec_budget]
    mov qword ptr [rip + cg_ic_cost], rax
    cmp r14, -1
    je 2f
    mov qword ptr [rip + cg_spec_budget], 6
    mov rdi, r14
    call cg_spec_ok
    test eax, eax
    jz .Lic_no
    mov rax, qword ptr [rip + cg_spec_budget]
    cmp rax, qword ptr [rip + cg_ic_cost]
    setl al
    movzx eax, al
    mov qword ptr [rip + cg_ic_inv], rax    # the longer side goes first
2:
    # When c is one compare of variable registers, the guards and the final move test it again;
    # otherwise c goes to sil (setcc on the negation of the jcc that skips a true branch)
    push qword ptr [rip + g_code_len]
    push qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    mov qword ptr [rip + cg_ic_cc], rax
    pop rdi
    pop rdi
    call cg_guard_take
    test eax, eax
    jnz 3f
    mov qword ptr [rip + cg_guard_len], 3
    mov qword ptr [rip + cg_guard_buf], 0xF68440 # test sil, sil
    mov edi, 0x40; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov rdi, qword ptr [rip + cg_ic_cc]
    or edi, 0x90
    call emit_u8
    mov edi, 0xC6; call emit_u8             # setcc sil
    mov qword ptr [rip + cg_ic_cc], -1
    mov qword ptr [rip + cg_ic_inv], 0
3:  cmp qword ptr [rip + cg_ic_inv], 0
    je 3f
    xchg r13, r14
3:

    # a -> rdi, with the facts of c
    push qword ptr [rip + cg_fact_n]
    push rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [rip + cg_ic_inv]
    call cg_fact_cond
    mov rdi, r13
    call cg_expr_range
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp + 24], rdx
    mov eax, 0x84                           # a's traps are skipped when c is false
    mov rcx, qword ptr [rip + cg_ic_cc]
    test rcx, rcx
    js 1f
    lea eax, [rcx + 0x80]
    xor rax, qword ptr [rip + cg_ic_inv]
    xor eax, 1
1:  mov qword ptr [rip + cg_guard], rax
    mov rdi, r13
    call cg_emit_expr
    mov qword ptr [rip + cg_guard], 0
    mov edi, 7
    call cg_rax_take
    pop rax
    pop rdi
    push rdi
    push rax
    call cg_fact_undo

    # b -> v, with the facts of !c
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    xor rsi, qword ptr [rip + cg_ic_inv]
    call cg_fact_cond
    cmp r14, -1
    jne 3f
    lea rcx, [rip + cg_fact_lo]
    mov rax, qword ptr [rcx + rbx * 8]
    lea rcx, [rip + cg_fact_hi]
    mov rdx, qword ptr [rcx + rbx * 8]
    mov qword ptr [rsp + 32], rax
    mov qword ptr [rsp + 40], rdx
    jmp 4f
3:  mov rdi, r14
    call cg_expr_range
    mov qword ptr [rsp + 32], rax
    mov qword ptr [rsp + 40], rdx
    mov eax, 0x85                           # b's traps are skipped when c is true
    mov rcx, qword ptr [rip + cg_ic_cc]
    test rcx, rcx
    js 1f
    lea eax, [rcx + 0x80]
    xor rax, qword ptr [rip + cg_ic_inv]
1:  mov qword ptr [rip + cg_guard], rax
    mov rdi, r14
    call cg_emit_expr
    mov qword ptr [rip + cg_guard], 0
    cmp qword ptr [rip + cg_ic_cc], 0
    jl 1f
    mov rax, qword ptr [rip + cg_rax_end]   # b stays in rax
    cmp rax, qword ptr [rip + g_code_len]
    jne 4f
    xor edi, edi
    call cg_rax_take
    jmp 4f
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_cond_cheap
    test eax, eax
    jz 5f
    mov edi, 2
    call cg_rax_take                        # b -> rdx
    jmp 4f
5:  mov edi, ebx
    call cg_store_var_rax
4:  pop rax
    pop rdi
    call cg_fact_undo

    mov rax, qword ptr [rip + cg_ic_cc]
    test rax, rax
    js 1f
    # test c again; cmovcc rax, rdi; mov v, rax (or cmovcc v, rdi without an else)
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    mov rdi, rax
    xor rdi, qword ptr [rip + cg_ic_inv]
    cmp r14, -1
    je 7f
    xor esi, esi
    mov edx, 7
    call emit_cmov_hw
    mov edi, r15d
    xor esi, esi
    call emit_mov_hw
    jmp .Lic_facts
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_cond_cheap
    test eax, eax
    jz 6f
    # c is cheap to test again; then the move waits only on c's operands
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    mov edi, eax
    cmp r14, -1
    je 7f
    mov esi, 2
    mov edx, 7
    call emit_cmov_hw                       # cmovcc rdx, rdi
    mov edi, r15d
    mov esi, 2
    call emit_mov_hw                        # mov v, rdx
    jmp .Lic_facts
7:  mov esi, r15d
    mov edx, 7
    call emit_cmov_hw                       # cmovcc v, rdi
    jmp .Lic_facts
6:  # test sil, sil; cmovnz v, rdi
    mov edi, 0x40; call emit_u8
    mov edi, 0x84; call emit_u8
    mov edi, 0xF6; call emit_u8
    mov edi, r15d
    shr edi, 3
    lea edi, [rdi * 4 + 0x48]
    call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, 0x45; call emit_u8
    mov edi, r15d
    and edi, 7
    lea edi, [rdi * 8 + 0xC7]
    call emit_u8
.Lic_facts:
    mov rsi, qword ptr [rsp]
    cmp rsi, qword ptr [rsp + 16]
    cmovg rsi, qword ptr [rsp + 16]
    mov rdx, qword ptr [rsp + 8]
    cmp rdx, qword ptr [rsp + 24]
    cmovl rdx, qword ptr [rsp + 24]
    mov edi, ebx
    call cg_fact_put
    mov eax, 1
    jmp .Lic_ret
.Lic_no:
    xor eax, eax
.Lic_ret:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_try_ifconv2(rdi=NODE_IF ptr) -> eax = 1 after emitting `if (c) { v1 = a; } else { v2 = b; }`
# as branchless `a -> rdi; b -> rax; cmp; cmov<cc> v1, rdi; cmov<cc^1> v2, rax`.
cg_try_ifconv2:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40                             # [rsp+0] v1, +8 v2, +16 hw1, +24 hw2, +32 saved_len
    mov r12, rdi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, -1
    call cg_if_single_asg
    cmp rax, -1; je .Lic2_no
    mov r13, rax                            # a
    mov qword ptr [rsp + 0], rdx            # v1
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je .Lic2_no
    mov esi, -1
    call cg_if_single_asg
    cmp rax, -1; je .Lic2_no
    mov r14, rax                            # b
    mov qword ptr [rsp + 8], rdx            # v2
    cmp rdx, qword ptr [rsp + 0]; je .Lic2_no
    mov edi, dword ptr [rsp + 0]; call cg_var_type
    cmp eax, TY_I64; jne .Lic2_no
    mov edi, dword ptr [rsp + 8]; call cg_var_type
    cmp eax, TY_I64; jne .Lic2_no
    mov edi, dword ptr [rsp + 0]; call cg_get_var_loc
    test eax, eax; js .Lic2_no
    lea rcx, [rip + .Lreg_hw]; movzx eax, byte ptr [rcx + rax]
    mov qword ptr [rsp + 16], rax           # hw1
    mov edi, dword ptr [rsp + 8]; call cg_get_var_loc
    test eax, eax; js .Lic2_no
    lea rcx, [rip + .Lreg_hw]; movzx eax, byte ptr [rcx + rax]
    mov qword ptr [rsp + 24], rax           # hw2
    mov qword ptr [rip + cg_spec_budget], 6
    mov rdi, r13; call cg_spec_ok
    test eax, eax; jz .Lic2_no
    mov qword ptr [rip + cg_spec_budget], 6
    mov rdi, r14; call cg_spec_ok
    test eax, eax; jz .Lic2_no

    # Probe condition: require a single-instruction register compare (cg_guard_take == 1, no traps)
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 32], rax
    push qword ptr [rip + cg_trap_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    mov r15, rax                            # cc
    pop rcx
    cmp rcx, qword ptr [rip + cg_trap_cnt]
    jne .Lic2_rewind
    mov rdi, qword ptr [rsp + 32]
    call cg_guard_take
    test eax, eax
    jz .Lic2_rewind

    # Evaluate a -> rdi (traps guarded on c == true)
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    lea eax, [r15d + 0x80]
    xor eax, 1                              # skip trap when !c
    mov qword ptr [rip + cg_guard], rax
    mov rdi, r13
    call cg_emit_expr
    mov qword ptr [rip + cg_guard], 0
    mov edi, 7
    call cg_rax_take                        # a -> rdi
    pop rdi
    call cg_fact_undo

    # Evaluate b -> rax (traps guarded on c == false)
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond
    lea eax, [r15d + 0x80]                  # skip trap when c
    mov qword ptr [rip + cg_guard], rax
    mov rdi, r14
    call cg_emit_expr
    mov qword ptr [rip + cg_guard], 0
    mov qword ptr [rip + cg_rax_end], -1
    pop rdi
    call cg_fact_undo

    # Re-emit single compare and two conditional moves (cmov preserves RFLAGS)
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    mov r15, rax
    mov edi, r15d
    mov esi, dword ptr [rsp + 16]           # hw1
    mov edx, 7                              # rdi
    call emit_cmov_hw
    mov edi, r15d
    xor edi, 1
    mov esi, dword ptr [rsp + 24]           # hw2
    xor edx, edx                            # rax
    call emit_cmov_hw

    # Invalidate facts & bounds-check cache for both updated variables
    mov edi, dword ptr [rsp + 0]
    cmp edi, CG_MAX_VARS; jae 1f
    lea rcx, [rip + cg_bchk_base]; mov dword ptr [rcx + rdi * 4], 0
1:  call cg_fact_kill
    mov edi, dword ptr [rsp + 8]
    cmp edi, CG_MAX_VARS; jae 2f
    lea rcx, [rip + cg_bchk_base]; mov dword ptr [rcx + rdi * 4], 0
2:  call cg_fact_kill
    mov qword ptr [rip + cg_rax_end], -1
    mov eax, 1
    jmp .Lic2_ret

.Lic2_rewind:
    mov rax, qword ptr [rsp + 32]
    mov qword ptr [rip + g_code_len], rax
.Lic2_no:
    xor eax, eax
.Lic2_ret:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_is_square(rdi=binary node ptr) -> eax = 1 for `x * x`, which is never negative
cg_is_square:
    xor eax, eax
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_STAR
    jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    mov r11, qword ptr [rdi + NODE_OFF_B]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    shl r11, NODE_SHIFT
    add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    mov ecx, dword ptr [rcx + NODE_OFF_SYM]
    cmp ecx, dword ptr [r11 + NODE_OFF_SYM]
    sete al
9:  ret

# cg_bin_check(rdi=binary node ptr, esi=opclass, edx=operand type): the BIN_CHECK body
cg_bin_check:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12d, esi
    mov r13d, edx
    cmp r13d, TY_I64
    jne 1f
    cmp r12d, 2
    je 1f
    call cg_bin_range
    test eax, eax
    jnz 9f
1:  mov rdi, rbx
    call cg_set_loc
    mov edi, r13d
    mov esi, r12d
    call cg_emit_arith_check
9:  pop r13
    pop r12
    pop rbx
    ret

# cg_fact_cond(rdi=cond node idx, esi=1 to record the negation): learn ranges from a condition
cg_fact_cond:
    push rbx
    push r12
    push r13
    push r14
    cmp rdi, -1
    je .Lfc_ret
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_BINARY
    jne .Lfc_ret
    mov r13d, esi
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND
    je .Lfc_and
    cmp ebx, TOK_OR
    je .Lfc_or
    cmp ebx, TOK_EQ
    jb .Lfc_ret
    cmp ebx, TOK_GE
    ja .Lfc_ret
    mov rax, qword ptr [r12 + NODE_OFF_A]
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lfc_ret
    cmp rcx, -1; je .Lfc_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lfc_swap
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    je .Lfc_have
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    je .Lfc_var_var
    jmp .Lfc_ret
.Lfc_var_var:
    # var1 <cmp> var2: narrow bounds mutually and record a <= b relational fact
    test r13d, r13d
    jz 1f
    lea rdx, [rip + .Lfc_inv_tab]
    movzx ebx, byte ptr [rdx + rbx - TOK_EQ]
1:  mov r13d, dword ptr [rax + NODE_OFF_SYM] # v1
    mov r14d, dword ptr [rcx + NODE_OFF_SYM] # v2
    cmp ebx, TOK_LE; je .Lfc_vv_le
    cmp ebx, TOK_LT; je .Lfc_vv_lt
    cmp ebx, TOK_GE; je .Lfc_vv_ge
    cmp ebx, TOK_GT; je .Lfc_vv_gt
    jmp .Lfc_ret
.Lfc_vv_ge:
    xchg r13d, r14d
    jmp .Lfc_vv_le
.Lfc_vv_gt:
    xchg r13d, r14d
    jmp .Lfc_vv_lt
.Lfc_vv_lt:
    # v1 < v2 -> v1 <= hi(v2) - 1, v2 >= lo(v1) + 1, and v1 <= v2
    mov edi, r13d; call cg_fact_ok; test eax, eax; jz .Lfc_ret
    mov edi, r14d; call cg_fact_ok; test eax, eax; jz .Lfc_ret
    lea rcx, [rip + cg_fact_hi]; mov rdx, qword ptr [rcx + r14 * 8]
    mov rsi, 0x8000000000000000
    cmp rdx, rsi; je 2f
    dec rdx
    mov edi, r13d; call cg_fact_narrow
2:  lea rcx, [rip + cg_fact_lo]; mov rsi, qword ptr [rcx + r13 * 8]
    mov rdx, 0x7FFFFFFFFFFFFFFF
    cmp rsi, rdx; je 3f
    inc rsi
    mov edi, r14d; call cg_fact_narrow
3:  mov eax, r13d; mov qword ptr [rip + cg_rel_le_a], rax
    mov eax, r14d; mov qword ptr [rip + cg_rel_le_b], rax
    jmp .Lfc_ret
.Lfc_vv_le:
    # v1 <= v2 -> v1 <= hi(v2), v2 >= lo(v1), and v1 <= v2
    mov edi, r13d; call cg_fact_ok; test eax, eax; jz .Lfc_ret
    mov edi, r14d; call cg_fact_ok; test eax, eax; jz .Lfc_ret
    lea rcx, [rip + cg_fact_hi]; mov rdx, qword ptr [rcx + r14 * 8]
    mov rsi, 0x8000000000000000
    mov edi, r13d; call cg_fact_narrow
    lea rcx, [rip + cg_fact_lo]; mov rsi, qword ptr [rcx + r13 * 8]
    mov rdx, 0x7FFFFFFFFFFFFFFF
    mov edi, r14d; call cg_fact_narrow
    mov eax, r13d; mov qword ptr [rip + cg_rel_le_a], rax
    mov eax, r14d; mov qword ptr [rip + cg_rel_le_b], rax
    jmp .Lfc_ret
.Lfc_swap:
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lfc_ret
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne .Lfc_ret
    xchg rax, rcx
    lea rdx, [rip + .Lfc_swap_tab]
    movzx ebx, byte ptr [rdx + rbx - TOK_EQ]
.Lfc_have:
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz .Lfc_ret
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov r14, qword ptr [rcx + NODE_OFF_A]   # constant
    test r13d, r13d
    jz 1f
    lea rdx, [rip + .Lfc_inv_tab]
    movzx ebx, byte ptr [rdx + rbx - TOK_EQ]
1:  mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    cmp ebx, TOK_EQ; je .Lfc_eq
    cmp ebx, TOK_LT; je .Lfc_lt
    cmp ebx, TOK_LE; je .Lfc_le
    cmp ebx, TOK_GT; je .Lfc_gt
    cmp ebx, TOK_GE; je .Lfc_ge
    jmp .Lfc_ret
.Lfc_eq:
    mov rsi, r14
    mov rdx, r14
    jmp .Lfc_apply
.Lfc_lt:
    cmp r14, rsi
    je .Lfc_ret
    lea rdx, [r14 - 1]
    jmp .Lfc_apply
.Lfc_le:
    mov rdx, r14
    jmp .Lfc_apply
.Lfc_gt:
    cmp r14, rdx
    je .Lfc_ret
    lea rsi, [r14 + 1]
    jmp .Lfc_apply
.Lfc_ge:
    mov rsi, r14
.Lfc_apply:
    call cg_fact_narrow
    jmp .Lfc_ret
.Lfc_and:
    test r13d, r13d
    jnz .Lfc_ret
    jmp .Lfc_both
.Lfc_or:
    test r13d, r13d
    jz .Lfc_ret
.Lfc_both:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call cg_fact_cond
.Lfc_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_block_exits(rdi=stmt or block idx) -> eax = 1 if it always ends in return/break/continue
cg_block_exits:
    xor eax, eax
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BLOCK
    jne 2f
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    cmp rdi, -1
    je 9f
1:  shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rdi + NODE_OFF_NEXT]
    cmp rcx, -1
    je 2f
    mov rdi, rcx
    jmp 1b
2:  mov ecx, dword ptr [rdi + NODE_OFF_KIND]
    cmp ecx, NODE_RETURN
    je 8f
    cmp ecx, NODE_BREAK
    je 8f
    cmp ecx, NODE_CONTINUE
    jne 9f
8:  mov eax, 1
9:  ret

# cg_range_loop_facts(rdi=NODE_FOR_RANGE ptr): the loop variable stays within [start, end]
cg_range_loop_facts:
    push rbx
    push r12
    push r13
    mov r12, rdi
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT
    jnz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_expr_range
    mov rbx, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_expr_range
    mov r13, rdx
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz 1f
    mov rax, 0x8000000000000000
    cmp r13, rax
    je 9f
    dec r13
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, rbx
    mov rdx, r13
    call cg_fact_put
9:  pop r13
    pop r12
    pop rbx
    ret

# cg_fr_const_end(rdi=NODE_FOR_RANGE ptr) -> eax = 1 if non-parallel & end is imm32 NODE_INT (edx=imm32)
cg_fr_const_end:
    xor eax, eax
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jnz 9f
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    cmp rcx, -1; je 9f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne 9f
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz 9f
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    movsxd rcx, edx
    cmp rcx, rdx; jne 9f
    mov eax, 1
9:  ret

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

# cg_emit_range_cmp(rdi=range-for node): emit `cmp i, end` (direct imm8/imm32 or reg-reg)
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
    cmp ebx, 0; jl 1f
    cmp eax, 0; jl 1f
    mov edi, ebx
    mov esi, eax
    call emit_cmp_rr
    jmp 9f
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
    cmp r13d, 0
    jl 2f
    mov edi, 0x3B; mov esi, r13d; xor edx, edx; call emit_rex_op_rm
    jmp 9f
2:  mov edi, 0x48; call emit_u8; mov edi, 0x3B; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r13d; call emit_u32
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

# cg_emit_branch_back_if_true(rdi=cond node, rsi=target): the loop-bottom test of a rotated loop
cg_emit_branch_back_if_true:
    push rbx
    mov rbx, rsi
    call cg_emit_branch_if_false            # ends with `0F 8x rel32`, nothing after it yet
    mov rcx, qword ptr [rip + g_code_buf]
    movzx edi, byte ptr [rcx + rax - 1]
    and edi, 15
    xor edi, 1
    sub rax, 2
    mov qword ptr [rip + g_code_len], rax
    mov rsi, rbx
    call cg_emit_jcc_back
    pop rbx
    ret

# cg_emit_branch_back_if_false(rdi=cond node, rsi=target): jump back to target when cond is false
cg_emit_branch_back_if_false:
    push rbx
    mov rbx, rsi
    call cg_emit_branch_if_false
    mov rcx, qword ptr [rip + g_code_buf]
    movzx edi, byte ptr [rcx + rax - 1]
    and edi, 15
    sub rax, 2
    mov qword ptr [rip + g_code_len], rax
    mov rsi, rbx
    call cg_emit_jcc_back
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
# 0x40/0x80/0xC0 = lea rax, [rax + rax * 2/4/8] (c = 3/5/9), 0x100 | k = shl rax, k (c = 2^k)
cg_mul_form:
    mov eax, 0x40
    cmp rdi, 3; je 9f
    mov eax, 0x80
    cmp rdi, 5; je 9f
    mov eax, 0xC0
    cmp rdi, 9; je 9f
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
    cmp qword ptr [rip + g_no_ovf_checks], 0
    je 10f
    mov eax, 1
    ret
10: push rbx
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
    mov edi, 0x48; call emit_u8             # cmp rax, imm32
    mov edi, 0x3D; call emit_u8
    pop rdi
    call emit_u32
    jmp 3f
2:  push rcx
    mov edi, 0x48; call emit_u8             # movabs rdx, bound; cmp rax, rdx
    mov edi, 0xBA; call emit_u8
    pop rdi
    call emit_u64
    mov edi, 0x48; call emit_u8
    mov edi, 0x39; call emit_u8
    mov edi, 0xD0; call emit_u8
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
    mov edi, 0x48; call emit_u8
    test ebx, 0x100
    jnz 1f
    mov edi, 0x8D; call emit_u8
    mov edi, 0x04; call emit_u8
    mov edi, ebx; call emit_u8
    pop rbx
    ret
1:  mov edi, 0xC1; call emit_u8
    mov edi, 0xE0; call emit_u8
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
    mov edi, 0x48; call emit_u8
    mov edi, 0x39; call emit_u8
    mov edi, 0xC1; call emit_u8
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
    mov edi, 0x48; call emit_u8
    mov edi, 0xBA; call emit_u8
    lea rax, [rip + g_ty_max]
    mov rdi, qword ptr [rax + rbx * 8]
    call emit_u64
    mov edi, 0x48; call emit_u8
    mov edi, 0x39; call emit_u8
    mov edi, 0xD0; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, 0x4F; call emit_u8
    mov edi, 0xC2; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xBA; call emit_u8
    lea rax, [rip + g_ty_min]
    mov rdi, qword ptr [rax + rbx * 8]
    call emit_u64
    mov edi, 0x48; call emit_u8
    mov edi, 0x39; call emit_u8
    mov edi, 0xD0; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, 0x4C; call emit_u8
    mov edi, 0xC2; call emit_u8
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
    mov edi, 0x48; call emit_u8
    mov edi, 0x01; call emit_u8
    mov edi, 0xC8; call emit_u8
    mov edi, r15d; xor esi, esi; call cg_emit_arith_check
    jmp .Lbo_ret
.Lg_sub:
    mov edi, 0x48; call emit_u8
    mov edi, 0x29; call emit_u8
    mov edi, 0xC8; call emit_u8
    mov edi, r15d; xor esi, esi; call cg_emit_arith_check
    jmp .Lbo_ret
.Lg_mul:
    cmp r15d, TY_U64
    jne .Lg_imul
    mov edi, 0x48; call emit_u8
    mov edi, 0xF7; call emit_u8
    mov edi, 0xE1; call emit_u8
    jmp .Lg_mul_chk
.Lg_imul:
    mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, 0xAF; call emit_u8
    mov edi, 0xC1; call emit_u8
.Lg_mul_chk:
    mov edi, r15d; mov esi, 1; call cg_emit_arith_check
    jmp .Lbo_ret
.Lg_div:
    mov edi, 0x48; call emit_u8
    mov edi, 0x85; call emit_u8
    mov edi, 0xC9; call emit_u8
    mov edi, 0x75
    mov esi, TRAP_DIV0
    call cg_emit_skip_trap
    cmp r15d, TY_U64
    jne .Lg_idiv
    mov edi, 0x31; call emit_u8
    mov edi, 0xD2; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xF7; call emit_u8
    mov edi, 0xF1; call emit_u8
    jmp .Lg_div_res
.Lg_idiv:
    mov edi, 0x48; call emit_u8
    mov edi, 0x99; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xF7; call emit_u8
    mov edi, 0xF9; call emit_u8
.Lg_div_res:
    cmp ebx, TOK_PERCENT
    je .Lg_mod_res
    mov edi, r15d
    call cg_emit_norm_check
    jmp .Lbo_ret
.Lg_mod_res:
    mov edi, 2
    call cg_rax_from_hw                     # mov rax, rdx
    jmp .Lbo_ret
.Lg_and:
    mov edi, 0x48; call emit_u8
    mov edi, 0x21; call emit_u8
    mov edi, 0xC8; call emit_u8
    jmp .Lbo_ret
.Lg_or:
    mov edi, 0x48; call emit_u8
    mov edi, 0x09; call emit_u8
    mov edi, 0xC8; call emit_u8
    jmp .Lbo_ret
.Lg_xor:
    mov edi, 0x48; call emit_u8
    mov edi, 0x31; call emit_u8
    mov edi, 0xC8; call emit_u8
    jmp .Lbo_ret
.Lg_shift:
    # Trap unless 0 <= count < bit width
    mov edi, 0x48; call emit_u8
    mov edi, 0x83; call emit_u8
    mov edi, 0xF9; call emit_u8
    lea rax, [rip + g_ty_width]
    movzx edi, byte ptr [rax + r15]
    call emit_u8
    mov edi, 0x72
    mov esi, TRAP_SHIFT
    call cg_emit_skip_trap
    cmp ebx, TOK_SHR
    je .Lg_shr
    mov edi, 0x48; call emit_u8
    mov edi, 0xD3; call emit_u8
    mov edi, 0xE0; call emit_u8
    mov edi, r15d
    call cg_emit_wrap
    jmp .Lbo_ret
.Lg_shr:
    lea rax, [rip + g_ty_unsigned]
    cmp byte ptr [rax + r15], 0
    jne .Lg_shr_logical
    mov edi, 0x48; call emit_u8
    mov edi, 0xD3; call emit_u8
    mov edi, 0xF8; call emit_u8
    jmp .Lbo_ret
.Lg_shr_logical:
    mov edi, 0x48; call emit_u8
    mov edi, 0xD3; call emit_u8
    mov edi, 0xE8; call emit_u8
    jmp .Lbo_ret
.Lg_addw:
    mov edi, 0x48; call emit_u8
    mov edi, 0x01; call emit_u8
    mov edi, 0xC8; call emit_u8
    jmp .Lg_wrap
.Lg_subw:
    mov edi, 0x48; call emit_u8
    mov edi, 0x29; call emit_u8
    mov edi, 0xC8; call emit_u8
    jmp .Lg_wrap
.Lg_mulw:
    mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, 0xAF; call emit_u8
    mov edi, 0xC1; call emit_u8
.Lg_wrap:
    mov edi, r15d
    call cg_emit_wrap
    jmp .Lbo_ret

.Lg_adds:
    mov edi, 0x48; call emit_u8
    mov edi, 0x01; call emit_u8
    mov edi, 0xC8; call emit_u8
    cmp r15d, TY_U64
    je .Lg_sat_u64_max
    cmp r15d, TY_I64
    jne .Lg_sat_clamp
    # i64: on overflow the result is MAX if rhs >= 0, else MIN
    mov edi, 0x71; call emit_u8
    mov edi, 0x14; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0xC8; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xC1; call emit_u8
    mov edi, 0xF8; call emit_u8
    mov edi, 0x3F; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xBA; call emit_u8
    mov rdi, 0x7FFFFFFFFFFFFFFF
    call emit_u64
    mov edi, 0x48; call emit_u8
    mov edi, 0x31; call emit_u8
    mov edi, 0xD0; call emit_u8
    jmp .Lbo_ret
.Lg_subs:
    mov edi, 0x48; call emit_u8
    mov edi, 0x29; call emit_u8
    mov edi, 0xC8; call emit_u8
    cmp r15d, TY_U64
    jne .Lg_subs_signed
    mov edi, 0x73; call emit_u8
    mov edi, 0x02; call emit_u8
    mov edi, 0x31; call emit_u8
    mov edi, 0xC0; call emit_u8
    jmp .Lbo_ret
.Lg_subs_signed:
    cmp r15d, TY_I64
    jne .Lg_sat_clamp
    # i64: on overflow the result is MAX if rhs < 0, else MIN
    mov edi, 0x71; call emit_u8
    mov edi, 0x17; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0xC8; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xC1; call emit_u8
    mov edi, 0xF8; call emit_u8
    mov edi, 0x3F; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xF7; call emit_u8
    mov edi, 0xD0; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xBA; call emit_u8
    mov rdi, 0x7FFFFFFFFFFFFFFF
    call emit_u64
    mov edi, 0x48; call emit_u8
    mov edi, 0x31; call emit_u8
    mov edi, 0xD0; call emit_u8
    jmp .Lbo_ret
.Lg_muls:
    cmp r15d, TY_U64
    jne .Lg_muls_signed
    mov edi, 0x48; call emit_u8
    mov edi, 0xF7; call emit_u8
    mov edi, 0xE1; call emit_u8
.Lg_sat_u64_max:
    mov edi, 0x73; call emit_u8
    mov edi, 0x07; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xC7; call emit_u8
    mov edi, 0xC0; call emit_u8
    mov edi, 0xFF; call emit_u8
    mov edi, 0xFF; call emit_u8
    mov edi, 0xFF; call emit_u8
    mov edi, 0xFF; call emit_u8
    jmp .Lbo_ret
.Lg_muls_signed:
    cmp r15d, TY_I64
    jne .Lg_muls_narrow
    # i64: MAX if operand signs match, else MIN
    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0xC2; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, 0xAF; call emit_u8
    mov edi, 0xC1; call emit_u8
    mov edi, 0x71; call emit_u8
    mov edi, 0x14; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0x31; call emit_u8
    mov edi, 0xCA; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xC1; call emit_u8
    mov edi, 0xFA; call emit_u8
    mov edi, 0x3F; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xB8; call emit_u8
    mov rdi, 0x7FFFFFFFFFFFFFFF
    call emit_u64
    mov edi, 0x48; call emit_u8
    mov edi, 0x31; call emit_u8
    mov edi, 0xD0; call emit_u8
    jmp .Lbo_ret
.Lg_muls_narrow:
    # Only u32 * u32 can overflow 64 bits here, and then the result is positive
    mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, 0xAF; call emit_u8
    mov edi, 0xC1; call emit_u8
    mov edi, 0x71; call emit_u8
    mov edi, 0x0A; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xB8; call emit_u8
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
    mov edi, 0xF2; call emit_u8
    mov edi, 0x0F; call emit_u8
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
    mov edi, 0xF3; call emit_u8
    mov edi, 0x0F; call emit_u8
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
    mov edi, 0x48; call emit_u8
    mov edi, 0xA5; call emit_u8
    pop rdi
    dec edi; jnz .Lmovsq_small
.Lmovsq_done:
    ret
.Lmovsq_large:
    push rdi
    mov edi, 0xB9; call emit_u8
    pop rdi;       call emit_u32
    mov edi, 0xF3; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0xA5; call emit_u8
    ret

# cg_emit_rep_movsb(edi=exact_byte_size): copies [rsi] -> [rdi] exact bytes
cg_emit_rep_movsb:
    push rdi
    mov edi, 0xB9; call emit_u8
    pop rdi;       call emit_u32
    mov edi, 0xF3; call emit_u8
    mov edi, 0xA4; call emit_u8
    ret

# cg_emit_add_rax_imm32(edi=offset): add rax, offset (no-op if 0)
cg_emit_add_rax_imm32:
    test edi, edi
    jz 1f
    push rdi
    mov edi, 0x48; call emit_u8
    mov edi, 0x05; call emit_u8
    pop rdi;       call emit_u32
1:  ret

# cg_emit_switch(rdi=NODE_SWITCH ptr)
cg_emit_switch:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 552
    # [rsp+0..511]=u32 end_jmp_offs[128], [rsp+512]=end_cnt, [rsp+520]=is_tagged_enum,
    # [rsp+528]=saved cg_fact_n, [rsp+536]=skip_off
    mov r12, rdi
    mov qword ptr [rsp + 512], 0

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_store_var_rax

    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    xor ecx, ecx
    test eax, eax
    setnz cl
    mov qword ptr [rsp + 520], rcx

    mov rax, qword ptr [rip + cg_fact_n]
    mov qword ptr [rsp + 528], rax

    mov r14, qword ptr [r12 + NODE_OFF_B]
.Lcsw_loop:
    cmp r14, -1
    je .Lcsw_default
    mov r15, r14
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]      # NODE_CASE ptr

    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
    cmp qword ptr [rsp + 520], 0
    je .Lcsw_have_val
    # mov rax, qword ptr [rax] (48 8B 00)
    mov edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    xor edi, edi;  call emit_u8
.Lcsw_have_val:
    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz .Lcsw_tag_const
    mov rax, qword ptr [r15 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]
    jmp .Lcsw_cmp
.Lcsw_tag_const:
    mov ebx, dword ptr [r15 + NODE_OFF_EXTRA]
.Lcsw_cmp:
    movsxd rax, ebx
    cmp rax, rbx
    jne .Lcsw_cmp64
    # cmp rax, imm32 (48 3D <imm32>)
    mov edi, 0x48; call emit_u8
    mov edi, 0x3D; call emit_u8
    mov edi, ebx;  call emit_u32
    jmp .Lcsw_jne
.Lcsw_cmp64:
    # mov rcx, imm64 (48 B9 <lo32> <hi32>); cmp rax, rcx (48 39 C8)
    mov edi, 0x48; call emit_u8
    mov edi, 0xB9; call emit_u8
    mov edi, ebx;  call emit_u32
    mov rax, rbx;  shr rax, 32
    mov edi, eax;  call emit_u32
    mov edi, 0x48; call emit_u8
    mov edi, 0x39; call emit_u8
    mov edi, 0xC8; call emit_u8
.Lcsw_jne:
    # jne next_case (0F 85 <rel32>)
    mov edi, 0x0F; call emit_u8
    mov edi, 0x85; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 536], rax
    xor edi, edi;  call emit_u32

    # Payload destructuring for tagged enums
    cmp qword ptr [rsp + 520], 0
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
    mov edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8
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
    mov edi, 0x48; call emit_u8
    mov edi, 0x8D; call emit_u8
    mov edi, 0x70; call emit_u8
    mov edi, r13d; call emit_u8
    mov rax, qword ptr [rsp + 8]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax
    mov edi, 7                              # rdi = &dst_var
    call cg_emit_lea_rbp
    pop rdi                                 # agg_size
    call cg_emit_rep_movsq
.Lcsw_bind_next:
    pop rax
    add r13d, 8
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcsw_bind_loop

.Lcsw_body:
    call cg_bchk_clear
    mov rdi, qword ptr [rsp + 528]
    call cg_fact_undo
    mov rdi, qword ptr [r15 + NODE_OFF_C]
    call cg_emit_block
    call cg_bchk_clear

    # jmp switch_end (E9 <rel32>)
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rsp + 512]
    cmp rcx, 128
    jae 1f
    mov dword ptr [rsp + rcx * 4], eax
    inc qword ptr [rsp + 512]
1:  xor edi, edi; call emit_u32

    # Patch jne skip_off -> here
    mov rax, qword ptr [rip + g_code_len]
    mov rdx, qword ptr [rsp + 536]
    sub rax, rdx
    sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdx], eax

    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lcsw_loop

.Lcsw_default:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lcsw_patch_ends
    call cg_bchk_clear
    mov rdi, qword ptr [rsp + 528]
    call cg_fact_undo
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_emit_block
    call cg_bchk_clear

.Lcsw_patch_ends:
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_code_buf]
    xor rbx, rbx
.Lcsw_pe_loop:
    cmp rbx, qword ptr [rsp + 512]
    jae .Lcsw_done
    mov edx, dword ptr [rsp + rbx * 4]
    mov rax, r13
    sub rax, rdx
    sub rax, 4
    mov dword ptr [r14 + rdx], eax
    inc rbx
    jmp .Lcsw_pe_loop

.Lcsw_done:
    mov rdi, qword ptr [rsp + 528]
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
    lea rcx, [rip + cg_js_var]
    mov edi, dword ptr [rcx + rbx * 4]
    call cg_fact_kill
    inc rbx
    jmp 2b
3:  call cg_bchk_clear
    add rsp, 552
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# cg_emit_try(rdi=NODE_TRY ptr)
cg_emit_try:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 312
    # Frame at rsp:
    #   [rsp+0]  = prev cg_try_frame
    #   [rsp+8]  = err_var_id (-1 if _)
    #   [rsp+16] = err_ty
    #   [rsp+24] = patch_cnt (0..64)
    #   [rsp+32..287] = u32 patch_offs[64]
    #   [rsp+288] = saved cg_fact_n
    #   [rsp+296] = end_jmp_off
    mov r12, rdi
    mov rax, qword ptr [rip + cg_try_frame]
    mov qword ptr [rsp + 0], rax
    movsxd rax, dword ptr [r12 + NODE_OFF_SYM]
    mov qword ptr [rsp + 8], rax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp + 24], 0
    mov rax, qword ptr [rip + cg_fact_n]
    mov qword ptr [rsp + 288], rax
    mov qword ptr [rip + cg_try_frame], rsp

    call cg_bchk_clear
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_block
    call cg_bchk_clear

    # Restore outer try handler BEFORE emitting catch block
    mov rax, qword ptr [rsp + 0]
    mov qword ptr [rip + cg_try_frame], rax

    # jmp try_end (E9 <rel32>)
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 296], rax
    xor edi, edi; call emit_u32

    # Patch all `?` jump offsets to catch start
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_code_buf]
    xor rbx, rbx
1:  cmp rbx, qword ptr [rsp + 24]
    jae 2f
    mov edx, dword ptr [rsp + 32 + rbx * 4]
    mov rax, r13
    sub rax, rdx
    sub rax, 4
    mov dword ptr [r14 + rdx], eax
    inc rbx
    jmp 1b
2:
    mov rdi, qword ptr [rsp + 288]
    call cg_fact_undo
    call cg_bchk_clear
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_block
    call cg_bchk_clear

    # Patch try_end jmp
    mov rax, qword ptr [rip + g_code_len]
    mov rdx, qword ptr [rsp + 296]
    sub rax, rdx
    sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdx], eax

    # Undo/kill facts for variables assigned in try or catch
    mov rdi, qword ptr [rsp + 288]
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
    lea rcx, [rip + cg_js_var]
    mov edi, dword ptr [rcx + rbx * 4]
    call cg_fact_kill
    inc rbx
    jmp 3b
4:  call cg_bchk_clear
    add rsp, 312
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# cg_emit_str_length() emits rax = len(rdi). A per-invocation entry keeps
# repeated indexing linear without changing the C string representation.
# The leaf length helper preserves rsi and rdi. No bounds check is removed.
cg_emit_str_length:
    mov esi, dword ptr [rip + cg_str_cache_off]
    test esi, esi
    jz .Lstrlen_uncached
    push rbx
    mov edi, 6                              # lea rsi, [rbp + cache_off]
    call cg_emit_lea_rbp
    lea rdi, [rip + .Lstrlen_probe]
    mov esi, .Lstrlen_end - .Lstrlen_probe
    call emit_bytes
    mov edi, HELPER_STR_LEN
    xor esi, esi
    call emit_call_helper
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

# cg_emit_lea_rbp(edi=register field (0=rax, 6=rsi, 7=rdi), esi=disp32): lea reg, [rbp + disp32]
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
    mov edi, ebx
    and edi, 7
    shl edi, 3
    or edi, 0x85
    call emit_u8
    mov edi, r12d
    call emit_u32
    pop r12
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

# emit_sib8_op(edi=opcode, esi=reg_hw, edx=base_hw, ecx=idx_hw)
# Emits 64-bit [base + idx*8] memory instruction (0x8B mov load, 0x89 mov store, 0x39 cmp mem,reg)
emit_sib8_op:
    push rbx
    push r12
    push r13
    push r14
    mov ebx, edi                            # opcode
    mov r12d, esi                           # reg_hw (0..15)
    mov r13d, edx                           # base_hw (0..15)
    mov r14d, ecx                           # idx_hw (0..15, != 4)
    mov eax, r12d
    shr eax, 3
    shl eax, 2                              # REX.R
    mov ecx, r14d
    shr ecx, 3
    shl ecx, 1                              # REX.X
    or eax, ecx
    mov ecx, r13d
    shr ecx, 3                              # REX.B
    or eax, ecx
    or eax, 0x48
    mov edi, eax
    call emit_u8
    mov edi, ebx
    call emit_u8
    mov eax, r12d
    and eax, 7
    shl eax, 3
    mov ecx, r13d
    and ecx, 7
    cmp ecx, 5                              # rbp/r13 base requires mod=01 + disp8=0
    je 1f
    or eax, 0x04                            # mod=00, rm=4 (SIB)
    mov edi, eax
    call emit_u8
    mov eax, r14d
    and eax, 7
    shl eax, 3
    mov ecx, r13d
    and ecx, 7
    or eax, ecx
    or eax, 0xC0                            # scale=8
    mov edi, eax
    call emit_u8
    jmp 2f
1:  or eax, 0x44                            # mod=01, rm=4 (SIB)
    mov edi, eax
    call emit_u8
    mov eax, r14d
    and eax, 7
    shl eax, 3
    or eax, 5
    or eax, 0xC0                            # scale=8
    mov edi, eax
    call emit_u8
    xor edi, edi                            # disp8 = 0
    call emit_u8
2:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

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
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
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
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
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

# emit_sib1_op(edi=kind(0=mov imm8, 1=cmp imm8, 2=movzx eax), esi=imm8, edx=base_hw, ecx=idx_hw)
emit_sib1_op:
    push rbx
    push r12
    push r13
    push r14
    mov ebx, edi                            # kind
    mov r12d, esi                           # imm8
    mov r13d, edx                           # base_hw
    mov r14d, ecx                           # idx_hw
    mov eax, r14d; shr eax, 3; shl eax, 1   # REX.X
    mov edx, r13d; shr edx, 3               # REX.B
    or eax, edx
    test eax, eax
    jz 1f
    or eax, 0x40
    mov edi, eax; call emit_u8
1:  cmp ebx, 0; je 2f
    cmp ebx, 1; je 3f
    mov edi, 0x0F; call emit_u8
    mov edi, 0xB6; call emit_u8
    xor eax, eax                            # /0 (eax)
    jmp 4f
2:  mov edi, 0xC6; call emit_u8
    xor eax, eax                            # /0
    jmp 4f
3:  mov edi, 0x80; call emit_u8
    mov eax, 0x38                           # /7
4:  or eax, 0x04                            # rm=4 (SIB)
    mov edx, r13d; and edx, 7
    cmp edx, 5                              # rbp/r13 base needs mod=01 + disp8=0
    jne 5f
    or eax, 0x40
5:  mov edi, eax; call emit_u8
    mov eax, r14d; and eax, 7; shl eax, 3
    mov edx, r13d; and edx, 7
    or eax, edx
    mov edi, eax; call emit_u8              # SIB (scale=0, *1)
    mov edx, r13d; and edx, 7
    cmp edx, 5
    jne 6f
    xor edi, edi; call emit_u8              # disp8 = 0
6:  cmp ebx, 2; je 7f
    mov edi, r12d; call emit_u8             # imm8
7:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# emit_lea_sum_rax(edi=base_hw, esi=idx_hw): lea rax, [base_hw + idx_hw] (1 instruction)
emit_lea_sum_rax:
    push rbx
    push r12
    mov ebx, edi                            # base_hw
    mov r12d, esi                           # idx_hw
    mov eax, ebx; and eax, 7
    cmp eax, 5; jne 1f
    mov eax, r12d; and eax, 7
    cmp eax, 5; je 1f
    xchg ebx, r12d                          # avoid disp8=0 when only one reg is r13/rbp
1:  mov eax, r12d; shr eax, 3; shl eax, 1   # REX.X
    mov edx, ebx;  shr edx, 3               # REX.B
    or eax, edx; or eax, 0x48               # REX.W
    mov edi, eax; call emit_u8
    mov edi, 0x8D; call emit_u8
    mov eax, ebx; and eax, 7
    mov edi, 0x04                           # mod=00, reg=rax, rm=SIB
    cmp eax, 5; jne 2f
    mov edi, 0x44                           # mod=01 + disp8=0 for r13/rbp base
2:  call emit_u8
    mov eax, r12d; and eax, 7; shl eax, 3
    mov edx, ebx;  and edx, 7
    or eax, edx
    mov edi, eax; call emit_u8              # SIB (scale=0)
    mov eax, ebx; and eax, 7
    cmp eax, 5; jne 3f
    xor edi, edi; call emit_u8              # disp8 = 0
3:  pop r12
    pop rbx
    ret

# cg_emit_slice_bchk_var(edi=idx_reg, esi=len_reg, edx=idx_sym, ecx=base_sym)
# Emits bounds check unless idx_sym is already proven < base_sym.len; records fact on check.
cg_emit_slice_bchk_var:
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

# cg_node_has_call(rdi=node_idx) -> eax (1 if subtree contains any NODE_CALL or FLAG_PAR_LOOP)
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
    je .Lnhc_yes
    cmp eax, NODE_FOR_RANGE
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
    cmp eax, NODE_CASE
    je .Lnhc_case
    cmp eax, NODE_IF
    je .Lnhc_abc
    cmp eax, NODE_FOR_RANGE
    je .Lnhc_abc
    cmp eax, NODE_FOR
    je .Lnhc_abcd
    cmp eax, NODE_WHILE
    je .Lnhc_ab
    cmp eax, NODE_FOR_EACH
    je .Lnhc_abc
    cmp eax, NODE_BINARY
    je .Lnhc_ab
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
    je .Lnhc_a
    cmp eax, NODE_ASSIGN
    je .Lnhc_a
    cmp eax, NODE_RETURN
    je .Lnhc_a
    cmp eax, NODE_EXPR_STMT
    je .Lnhc_a
    cmp eax, NODE_UNARY
    je .Lnhc_a
    cmp eax, NODE_CAST
    je .Lnhc_a
    cmp eax, NODE_INDEX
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
    xor eax, eax
    jmp .Lnhc_ret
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

# cg_mark_var_cl(edi=var_id): mark var (and slice len partner) as live across calls (unless 2=call-free inner local)
cg_mark_var_cl:
    cmp edi, 0
    jl 9f
    cmp edi, CG_MAX_VARS
    jae 9f
    lea rcx, [rip + cg_var_call_live]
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
    lea rcx, [rip + cg_var_call_live]
    cmp byte ptr [rcx + rax], 0; jne .Lmcf_ret
    mov byte ptr [rcx + rax], 2
    jmp .Lmcf_ret
.Lmcf_loop:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, 0; jl 1f
    cmp eax, CG_MAX_VARS; jae 1f
    lea rcx, [rip + cg_var_call_live]
    cmp byte ptr [rcx + rax], 0; jne 1f
    mov byte ptr [rcx + rax], 2
1:  mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    cmp eax, CG_MAX_VARS; jae 2f
    lea rcx, [rip + cg_var_call_live]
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
    cmp eax, NODE_CASE
    je .Lmsc_case
    cmp eax, NODE_IF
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
    jmp .Lmsc_ret
.Lmsc_sym_only:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_mark_var_cl
    jmp .Lmsc_ret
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
    jnz 1f
    mov rdi, r12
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

# cg_add_var_w(eax=var_id, r13d=weight): saturating add weight to cg_var_weight[var_id]
.Lmvr_add_w:
    cmp eax, CG_MAX_VARS; jae 9f
    lea r8, [rip + cg_var_weight]
    mov edx, dword ptr [r8 + rax * 4]
    add edx, r13d
    cmp edx, 0x70000000; jbe 8f
    mov edx, 0x70000000
8:  mov dword ptr [r8 + rax * 4], edx
9:  ret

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
    cmp eax, NODE_BINARY;       je .Lmvr_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Lmvr_ab
    cmp eax, NODE_TRY;          je .Lmvr_ab
    cmp eax, NODE_COALESCE;     je .Lmvr_coalesce
    cmp eax, NODE_METHOD;       je .Lmvr_method
    cmp eax, NODE_IF;           je .Lmvr_abc
    jmp .Lmvr_ret
.Lmvr_sym:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lmvr_ret
    lea rcx, [rip + cg_var_read]; mov byte ptr [rcx + rax], 1
    call .Lmvr_add_w
    mov rdx, qword ptr [rip + cg_cur_vmeta]
    movzx edx, byte ptr [rdx + rax * 4]
    cmp edx, TY_SLICE_BASE; jb .Lmvr_ret
    cmp edx, TY_ARRAY_BASE; jae .Lmvr_ret
    inc eax
    cmp eax, CG_MAX_VARS; jae .Lmvr_ret
    lea rcx, [rip + cg_var_read]; mov byte ptr [rcx + rax], 1
    call .Lmvr_add_w
    jmp .Lmvr_ret
.Lmvr_sym2:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lmvr_a
    lea rcx, [rip + cg_var_read]
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    inc eax
    cmp eax, CG_MAX_VARS; jae .Lmvr_a
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    jmp .Lmvr_a
.Lmvr_idx:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    lea rcx, [rip + cg_var_read]
    cmp eax, CG_MAX_VARS; jae .Lmvr_a
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    inc eax; cmp eax, CG_MAX_VARS; jae .Lmvr_a
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    jmp .Lmvr_a
.Lmvr_idxa:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    lea rcx, [rip + cg_var_read]
    cmp eax, CG_MAX_VARS; jae .Lmvr_ab
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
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
    lea rdx, [rip + cg_var_init]
    mov qword ptr [rdx + rax * 8], rcx
.Lmvr_weight:
    mov rdx, qword ptr [rip + cg_cur_vmeta]
    test dword ptr [rdx + rax * 4], VMETA_BYREF
    jz 1f
    lea rcx, [rip + cg_var_read]
    mov byte ptr [rcx + rax], 1
1:  call .Lmvr_add_w                        # weight only; dead 0-read non-byref vars stay cg_var_read=0
    jmp .Lmvr_a
.Lmvr_call:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ADDR_OF
    jne .Lmvr_list
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lmvr_list
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lmvr_list
    mov eax, dword ptr [rax + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lmvr_list
    lea rcx, [rip + cg_var_addr]
    mov byte ptr [rcx + rax], 1
    lea rcx, [rip + cg_var_read]
    mov byte ptr [rcx + rax], 1
    jmp .Lmvr_list
.Lmvr_switch:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 1f
    lea rcx, [rip + cg_var_read]; mov byte ptr [rcx + rax], 1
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
    lea rcx, [rip + cg_var_read]; mov byte ptr [rcx + rax], 1
    call .Lmvr_add_w
    jmp .Lmvr_ab
.Lmvr_method:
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
    lea rcx, [rip + cg_var_read]
    cmp eax, CG_MAX_VARS; jae 10f
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
    inc eax; cmp eax, CG_MAX_VARS; jae 10f
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
10: mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_mark_var_reads
    jmp .Lmvr_ret
.Lmvr_fr_norm:
    push r13
    mov r13d, r14d                          # loop vars get inner-loop weight
    lea rcx, [rip + cg_var_read]
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 1f
    mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
1:  mov rdi, r12; call cg_fr_const_end
    test eax, eax; jnz 2f                   # const imm32 bound needs no end_var register
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    cmp eax, CG_MAX_VARS; jae 2f
    lea rcx, [rip + cg_var_read]; mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
2:  test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jz 21f
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, CG_MAX_VARS; jae 21f
    lea rcx, [rip + cg_var_read]; mov byte ptr [rcx + rax], 1; call .Lmvr_add_w
21: pop r13
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_mark_var_reads
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r14d; call cg_mark_var_reads
    jmp .Lmvr_ret
.Lmvr_fe:
    push r13
    mov r13d, r14d
    lea rcx, [rip + cg_var_read]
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
# when first stmt is `if (paramA <cmp> paramB) { return; }` on i64 params in ABI regs 0..5.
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
    # Check then-block: single `return;` (void)
    mov rcx, qword ptr [rax + NODE_OFF_B]
    cmp rcx, -1; je .Lvsw_ret
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1; je .Lvsw_ret
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_RETURN
    jne .Lvsw_ret
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1
    jne .Lvsw_ret
    cmp qword ptr [rcx + NODE_OFF_A], -1
    jne .Lvsw_ret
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
    mov edi, 1; call emit_u8
    mov edi, 0xC3; call emit_u8             # ret
    mov qword ptr [rip + cg_void_sw_done], 1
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

# cg_find_void_tail_stmt(rdi=FnSym ptr) -> rax (stmt_idx of final self-call stmt, or -1)
cg_find_void_tail_stmt:
    mov rax, -1
    cmp dword ptr [rdi + FN_OFF_RET_TYPE], TY_VOID
    jne 9f
    mov ecx, dword ptr [rdi + FN_OFF_NODE]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rcx + NODE_OFF_B]   # body block
    cmp rcx, -1; je 9f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rcx + NODE_OFF_A]   # first stmt
    cmp rdx, -1; je 9f
1:  mov r8, rdx
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    movsxd r9, dword ptr [r8 + NODE_OFF_NEXT]
    cmp r9, -1
    je 2f
    mov rdx, r9
    jmp 1b
2:  cmp dword ptr [r8 + NODE_OFF_KIND], NODE_EXPR_STMT
    jne 9f
    mov rcx, qword ptr [r8 + NODE_OFF_A]
    cmp rcx, -1; je 9f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL
    jne 9f
    mov r9d, dword ptr [rcx + NODE_OFF_SYM]
    cmp r9, qword ptr [rip + cg_cur_fn_idx]
    jne 9f
    mov rax, rdx
9:  ret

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
    cmp r13, -1; je .Lvtc_apply
    cmp r14, -1; je .Lvtc_fail
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdx, r14; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdx + NODE_OFF_SYM] # param var_id
    # Skip unchanged parameter (arg is NODE_IDENT referencing same param var_id)
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 1f
    cmp dword ptr [rax + NODE_OFF_SYM], ecx
    je .Lvtc_next
1:  # Changed slice parameter -> fall back to normal call
    movzx r8d, byte ptr [rdx + NODE_OFF_TYPE]
    cmp r8d, TY_SLICE_BASE
    jb 2f
    cmp r8d, TY_ARRAY_BASE
    jb .Lvtc_fail
2:  cmp ebx, 6; jae .Lvtc_fail
    mov dword ptr [rsp + rbx * 4], ecx
    mov qword ptr [rsp + 64 + rbx * 8], r13
    inc ebx
.Lvtc_next:
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    movsxd r14, dword ptr [rdx + NODE_OFF_NEXT]
    jmp .Lvtc_scan

.Lvtc_apply:
    test ebx, ebx
    jz .Lvtc_jmp
    cmp ebx, 1
    jne .Lvtc_multi
    # 1 changed scalar param (e.g. lo = j + 1): direct eval + store, zero push/pop!
    mov rdi, qword ptr [rsp + 64]
    call cg_emit_expr
    mov edi, dword ptr [rsp + 0]
    call cg_store_var_rax
    jmp .Lvtc_jmp

.Lvtc_multi:
    xor r15d, r15d
.Lvtc_mpush:
    cmp r15d, ebx; jae .Lvtc_mpop
    mov rdi, qword ptr [rsp + 64 + r15 * 8]
    call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push rax
    inc r15d
    jmp .Lvtc_mpush
.Lvtc_mpop:
    dec ebx
    js .Lvtc_jmp
    mov edi, 0x58; call emit_u8             # pop rax
    mov edi, dword ptr [rsp + rbx * 4]
    call cg_store_var_rax
    jmp .Lvtc_mpop

.Lvtc_jmp:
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

# cg_emit_vec_ptr_rsi(edi=var_id): emits code setting rsi = &vec (without clobbering rax/rcx/rdx)
cg_emit_vec_ptr_rsi:
    push rbx
    mov ebx, edi
    call cg_var_type
    test eax, VMETA_BYREF
    jnz .Lvpr_byref
    mov edi, ebx
    call cg_get_var_loc
    mov esi, eax
    mov edi, 6                              # rsi = lea [rbp + slot]
    call cg_emit_lea_rbp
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
    mov edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    mov edi, 0xB5; call emit_u8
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
    lea rcx, [rip + cg_var_addr]
    cmp byte ptr [rcx + rax], 0; jne .Lma_no
    lea rcx, [rip + cg_var_init]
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
    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0xC2; call emit_u8
    mov edi, 0x8B
    mov esi, r14d
    mov edx, 1
    call emit_rex_op_rm                     # mov rcx, len_reg
    mov edi, 0x72
    mov esi, TRAP_INDEX
    pop rdx
    pop r14
    jmp cg_emit_skip_trap_px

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
    # cmp rax, N; jae -> cold stub { mov rdx, rax; mov ecx, N; trap }
    mov edi, 0x48; call emit_u8
    mov edi, 0x3D; call emit_u8
    mov edi, r12d
    shr edi, 16
    call emit_u32
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0xC2; call emit_u8
    mov edi, 0xB9; call emit_u8
    mov edi, r12d
    shr edi, 16
    call emit_u32
    mov edi, 0x72
    mov esi, TRAP_INDEX
    mov rdx, r14
    call cg_emit_skip_trap_px
.Lea_arr_addr:
    mov edi, ebx
    call cg_get_var_loc
    mov r14d, eax
    mov edi, 0x48; call emit_u8
    mov edi, 0x8D; call emit_u8
    mov edi, 0xB4; call emit_u8
    movzx eax, r12b
    and eax, 15
    lea rcx, [rip + .Lsize_log]
    movzx edi, byte ptr [rcx + rax]
    shl edi, 6
    or edi, 0x05
    call emit_u8                            # SIB: scale, index = rax, base = rbp
    mov edi, r14d
    call emit_u32
    jmp .Lea_ret
.Lea_vec:
    mov edi, ebx
    call cg_emit_vec_ptr_rsi                # rsi = &vec (rax = index preserved)
    test r13d, r13d
    jz .Lea_vec_ptr
    # cmp rax, qword ptr [rsi + 8] (48 3B 46 08)
    mov edi, 0x48; call emit_u8
    mov edi, 0x3B; call emit_u8
    mov edi, 0x46; call emit_u8
    mov edi, 0x08; call emit_u8
    push qword ptr [rip + g_code_len]
    # Cold trap prefix: mov rdx, rax (48 89 C2); mov rcx, [rsi + 8] (48 8B 4E 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x4E; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0x72
    mov esi, TRAP_INDEX
    pop rdx
    call cg_emit_skip_trap_px
.Lea_vec_ptr:
    # mov rsi, qword ptr [rsi] (48 8B 36) -> data ptr
    mov edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    mov edi, 0x36; call emit_u8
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
    mov edi, 0x48; call emit_u8
    mov edi, 0x3B; call emit_u8
    mov edi, 0x85; call emit_u8
    mov edi, r14d
    call emit_u32                           # cmp rax, [rbp + len]
    push qword ptr [rip + g_code_len]
    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0xC2; call emit_u8
    mov edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    mov edi, 0x8D; call emit_u8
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
    mov edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    mov edi, 0xB5; call emit_u8
    pop rdi
    call emit_u32                           # mov rsi, [rbp + ptr]
.Lea_slice_lea:
    mov edi, 0x48; call emit_u8
    mov edi, 0x8D; call emit_u8
    mov edi, 0x34; call emit_u8
    movzx eax, r12b
    and eax, 15
    lea rcx, [rip + .Lsize_log]
    movzx edi, byte ptr [rcx + rax]
    shl edi, 6
    or edi, 0x06
    call emit_u8                            # lea rsi, [rsi + rax * size]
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

# x86_64_codegen() -> rax (0 ok, -1 err)
.global x86_64_codegen
x86_64_codegen:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + cg_loop_depth], 0
    mov qword ptr [rip + cg_brk_cnt], 0
    mov qword ptr [rip + cg_cnt_cnt], 0
    mov qword ptr [rip + cg_trap_cnt], 0
    lea rdi, [rip + cg_mod_trap]
    mov esi, MOD_MAX * 4
    call mem_zero

    # Relocatable object targets (--obj / --target linux-kernel) emit no _start and don't require main()
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lcg_emit_fns
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lcg_emit_fns

    mov rax, qword ptr [rip + g_test_fn_idx]
    cmp rax, -1
    jne .Lcg_has_main
    lea rdi, [rip + .Lcg_main]
    mov esi, 4
    call sema_find_fn
    cmp rax, -1
    jne .Lcg_has_main

    mov edi, STDERR_FD
    lea rsi, [rip + .Lcg_no_main]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .Lcg_ret

.Lcg_has_main:
    mov r12, rax

    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_uefi_entry
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_win64_entry

    # If os.argc/arg/env is used, reserve [bss+0..64) and capture argc/argv/envp at entry
    cmp qword ptr [rip + g_os_used], 0
    je .Lcg_skip_os_save
    mov qword ptr [rip + g_bss_size], 64
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_os_save_mac
    # Linux x86_64 _start stack: [rsp]=argc, rsp+8=argv, argv+argc*8+8=envp
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_os_save_lin_start]
    mov esi, .Lrt_os_save_lin_end - .Lrt_os_save_lin_start
    call emit_bytes
    lea edi, [r13 + .Losl_bss - .Lrt_os_save_lin_start + 3]
    mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    jmp .Lcg_skip_os_save
.Lcg_os_save_mac:
    # macOS LC_MAIN passes rdi=argc, rsi=argv, rdx=envp
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_os_save_mac_start]
    mov esi, .Lrt_os_save_mac_end - .Lrt_os_save_mac_start
    call emit_bytes
    lea edi, [r13 + .Losm_bss - .Lrt_os_save_mac_start + 3]
    mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
.Lcg_skip_os_save:

    # macOS LC_MAIN enters via dyld call (rsp % 16 == 8); align stack before calling main
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    jne 1f
    mov edi, 0x48; call emit_u8
    mov edi, 0x83; call emit_u8
    mov edi, 0xE4; call emit_u8
    mov edi, 0xF0; call emit_u8
1:
    # Linux/macOS _start: call main -> sys_exit
    mov edi, 0xE8; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi;  call emit_u32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, r12d
    xor ecx, ecx
    call patch_add

    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    je .Lcg_exit_zero

    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_exit_rax_start]
    mov esi, .Lrt_exit_rax_end - .Lrt_exit_rax_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_exit_rax_sys - .Lrt_exit_rax_start)]
    mov esi, 0x02000001
    call cg_patch_darwin_sys
    jmp .Lcg_emit_fns

.Lcg_exit_zero:
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_exit0_start]
    mov esi, .Lrt_exit0_end - .Lrt_exit0_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_exit0_sys - .Lrt_exit0_start)]
    mov esi, 0x02000001
    call cg_patch_darwin_sys
    jmp .Lcg_emit_fns

.Lcg_uefi_entry:
    # UEFI efi_main(rcx=ImageHandle, rdx=SystemTable) -> EFI_STATUS in rax
    mov r13, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Lrt_uefi_entry_start]
    mov esi, .Lrt_uefi_entry_end - .Lrt_uefi_entry_start
    call emit_bytes
    lea edi, [r13 + (.Lue_p_imgh - .Lrt_uefi_entry_start - 4)]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_IMGH; xor ecx, ecx; call patch_add
    lea edi, [r13 + (.Lue_p_systab - .Lrt_uefi_entry_start - 4)]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    lea edi, [r13 + (.Lue_p_conout - .Lrt_uefi_entry_start - 4)]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_CONOUT; xor ecx, ecx; call patch_add
    lea edi, [r13 + (.Lue_p_rsp - .Lrt_uefi_entry_start - 4)]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_RSP; xor ecx, ecx; call patch_add

    # call main
    mov edi, 0xE8; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi;  call emit_u32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, r12d
    xor ecx, ecx
    call patch_add

    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    jne .Lcg_uefi_epilogue
    # void main -> return EFI_SUCCESS (0): xor eax, eax (31 C0)
    mov edi, 0x31; call emit_u8
    mov edi, 0xC0; call emit_u8

.Lcg_uefi_epilogue:
    lea rdi, [rip + .Lrt_uefi_exit_start]
    mov esi, .Lrt_uefi_exit_end - .Lrt_uefi_exit_start
    call emit_bytes
    jmp .Lcg_emit_fns

.Lcg_win64_entry:
    # Windows x64 entry: sub rsp, 40 (16B align + 32B shadow) -> call main -> ExitProcess(rc)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xEC; call emit_u8; mov edi, 40; call emit_u8
    mov edi, 0xE8; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx; mov esi, PATCH_CALL_FN; mov edx, r12d; xor ecx, ecx; call patch_add
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    jne 1f
    mov edi, 0x31; call emit_u8; mov edi, 0xC9; call emit_u8   # xor ecx, ecx
    jmp 2f
1:  mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8   # mov ecx, eax
2:  mov edi, 0xFF; call emit_u8; mov edi, 0x15; call emit_u8   # call qword ptr [rip + IAT_EXIT_PROCESS]
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx; mov esi, PATCH_IAT; mov edx, WIN_IAT_EXIT_PROCESS; xor ecx, ecx; call patch_add

.Lcg_emit_fns:
    xor r12d, r12d
.Lcg_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lcg_emit_helpers
    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lcg_fn_next
    mov rdi, r12
    call cg_emit_fn
.Lcg_fn_next:
    inc r12
    jmp .Lcg_fn_loop

.Lcg_emit_helpers:
    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lcg_emit_helpers_kernel
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_emit_helpers_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_emit_helpers_win64

    test rbx, HBIT_PRINT_STR
    jz .Lcg_h1
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_STR * 8], r13
    lea rdi, [rip + .Lrt_print_cstr_start]
    mov esi, .Lrt_print_cstr_end - .Lrt_print_cstr_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_print_cstr_sys - .Lrt_print_cstr_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
.Lcg_h1:
    test rbx, HBIT_PRINT_NL
    jz .Lcg_h2
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_NL * 8], r13
    lea rdi, [rip + .Lrt_print_nl_start]
    mov esi, .Lrt_print_nl_end - .Lrt_print_nl_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_print_nl_sys - .Lrt_print_nl_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
.Lcg_h2:
    test rbx, HBIT_PRINT_I64
    jz .Lcg_h3
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_I64 * 8], r13
    lea rdi, [rip + .Lrt_print_i64_start]
    mov esi, .Lrt_print_i64_end - .Lrt_print_i64_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_print_i64_sys - .Lrt_print_i64_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
.Lcg_h3:
    test rbx, HBIT_MEM_READ
    jz .Lcg_h4
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MEM_READ * 8], rax
    lea rdi, [rip + .Lrt_mem_read_start]
    mov esi, .Lrt_mem_read_end - .Lrt_mem_read_start
    call emit_bytes
.Lcg_h4:
    test rbx, HBIT_MEM_WRITE
    jz .Lcg_h5
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MEM_WRITE * 8], rax
    lea rdi, [rip + .Lrt_mem_write_start]
    mov esi, .Lrt_mem_write_end - .Lrt_mem_write_start
    call emit_bytes
.Lcg_h5:
    test rbx, HBIT_PAR_FOR
    jz .Lcg_h6
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 63
    and rax, -64
    push rax
    add rax, 0x1200
    mov qword ptr [rip + g_bss_size], rax
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PAR_FOR * 8], r13
    lea rdi, [rip + .Lrt_par_for_start]
    mov esi, .Lrt_par_for_end - .Lrt_par_for_start
    call emit_bytes
    lea edi, [r13 + .Lpf_bss - .Lrt_par_for_start + 3]
    mov esi, PATCH_BSS
    pop rdx
    xor ecx, ecx
    call patch_add
.Lcg_h6:
    test rbx, HBIT_PAR_BINREC
    jz .Lcg_h6b
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PAR_BINREC * 8], rax
    lea rdi, [rip + .Lrt_par_binrec_start]
    mov esi, .Lrt_par_binrec_end - .Lrt_par_binrec_start
    call emit_bytes
.Lcg_h6b:
    test rbx, HBIT_PAR_SLICE_DC
    jz .Lcg_h6c
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PAR_SLICE_DC * 8], r13
    lea rdi, [rip + .Lrt_par_slice_dc_start]
    mov esi, .Lrt_par_slice_dc_end - .Lrt_par_slice_dc_start
    call emit_bytes
    lea edi, [r13 + .Lsdc_c1 - .Lrt_par_slice_dc_start + 1]
    mov esi, PATCH_HELPER; mov edx, HELPER_PAR_FOR; xor ecx, ecx
    call patch_add
    lea edi, [r13 + .Lsdc_c2 - .Lrt_par_slice_dc_start + 1]
    mov esi, PATCH_HELPER; mov edx, HELPER_PAR_FOR; xor ecx, ecx
    call patch_add
.Lcg_h6c:
    test rbx, HBIT_PAR_ACCEPT
    jz .Lcg_h7
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PAR_ACCEPT * 8], rax
    lea rdi, [rip + .Lrt_par_accept_start]
    mov esi, .Lrt_par_accept_end - .Lrt_par_accept_start
    call emit_bytes
.Lcg_h7:
    test rbx, HBIT_PRINT_BOOL
    jz .Lcg_h8
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], r13
    lea rdi, [rip + .Lrt_print_bool_start]
    mov esi, .Lrt_print_bool_end - .Lrt_print_bool_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_print_bool_sys - .Lrt_print_bool_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
.Lcg_h8:
    test rbx, HBIT_PRINT_U64
    jz .Lcg_h9
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_U64 * 8], r13
    lea rdi, [rip + .Lrt_print_u64_start]
    mov esi, .Lrt_print_u64_end - .Lrt_print_u64_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_print_u64_sys - .Lrt_print_u64_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
.Lcg_h9:
    test rbx, HBIT_PRINT_F64
    jz .Lcg_h9p
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_F64 * 8], r13
    lea rdi, [rip + .Lrt_print_f64_start]
    mov esi, .Lrt_print_f64_end - .Lrt_print_f64_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_print_f64_sys - .Lrt_print_f64_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
.Lcg_h9p:
    test rbx, HBIT_PANIC
    jz .Lcg_h9b
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov r13, rax
    lea rdi, [rip + .Lrt_panic_start]
    mov esi, .Lrt_panic_end - .Lrt_panic_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_panic_sys_w - .Lrt_panic_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
    lea rdi, [r13 + (.Lrt_panic_sys_e - .Lrt_panic_start)]
    mov esi, 0x02000001
    call cg_patch_darwin_sys
.Lcg_h9b:
    test rbx, HBIT_TRAP
    jz .Lcg_emit_common_helpers
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_TRAP * 8], rax
    mov r13, rax
    lea rdi, [rip + .Lrt_trap_start]
    mov esi, .Lrt_trap_end - .Lrt_trap_start
    call emit_bytes
    lea rdi, [r13 + (.Lrt_trap_sys_w - .Lrt_trap_start)]
    mov esi, 0x02000004
    call cg_patch_darwin_sys
    lea rdi, [r13 + (.Lrt_trap_sys_e - .Lrt_trap_start)]
    mov esi, 0x02000001
    call cg_patch_darwin_sys
    cmp qword ptr [rip + g_mod_count], 1
    jbe .Lcg_trap_one
    # More than one file: the path comes in r9 from the file's trap entry
    mov rax, qword ptr [rip + g_code_buf]
    lea rax, [rax + r13 + (.Ltr_path - .Lrt_trap_start)]
    mov dword ptr [rax], 0x00CE894C         # mov rsi, r9
    mov dword ptr [rax + 3], 0x00401F0F     # nop dword ptr [rax]
    xor ebx, ebx
.Lcg_trap_mods:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Lcg_emit_common_helpers
    lea rax, [rip + cg_mod_trap]
    cmp dword ptr [rax + rbx * 4], 0
    je .Lcg_trap_mnext
    mov rcx, qword ptr [rip + g_code_len]
    lea ecx, [ecx + 1]
    mov dword ptr [rax + rbx * 4], ecx
    mov edi, 0x4C; call emit_u8             # lea r9, [rip + path]
    mov edi, 0x8D; call emit_u8
    mov edi, 0x0D; call emit_u8
    push qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov rax, rbx
    shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov rdi, qword ptr [rcx + rax + MOD_OFF_DISP]
    push rdi
    call cstr_len
    mov rsi, rax
    pop rdi
    call add_rodata_cstr
    pop rdi
    mov esi, PATCH_RODATA
    mov edx, eax
    xor ecx, ecx
    call patch_add
    mov rax, r13                            # jmp __rt_trap
    sub rax, qword ptr [rip + g_code_len]
    sub rax, 2
    cmp rax, -128
    jl 1f
    push rax
    mov edi, 0xEB; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcg_trap_mnext
1:  sub rax, 3
    push rax
    mov edi, 0xE9; call emit_u8
    pop rdi; call emit_u32
.Lcg_trap_mnext:
    inc rbx
    jmp .Lcg_trap_mods
.Lcg_trap_one:
    # The trap helper prints the source path: store it in rodata and patch its `lea`
    mov rdi, qword ptr [rip + g_src_path]
    call cstr_len
    mov rsi, rax
    mov rdi, qword ptr [rip + g_src_path]
    call add_rodata_cstr
    lea rdi, [r13 + (.Ltr_path - .Lrt_trap_start + 3)]
    mov esi, PATCH_RODATA
    mov edx, eax
    xor ecx, ecx
    call patch_add
    jmp .Lcg_emit_common_helpers

.Lcg_emit_helpers_kernel:
    test rbx, HBIT_PRINT_STR | HBIT_PRINT_NL | HBIT_PRINT_I64 | HBIT_PRINT_BOOL | HBIT_PRINT_U64
    jz .Lcg_kh1
    mov edi, STDERR_FD
    lea rsi, [rip + .Lcg_kern_print_err]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .Lcg_ret
.Lcg_kh1:
    test rbx, HBIT_MEM_READ
    jz .Lcg_kh2
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MEM_READ * 8], rax
    lea rdi, [rip + .Lrt_mem_read_start]
    mov esi, .Lrt_mem_read_end - .Lrt_mem_read_start
    call emit_bytes
.Lcg_kh2:
    test rbx, HBIT_MEM_WRITE
    jz .Lcg_kh3
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MEM_WRITE * 8], rax
    lea rdi, [rip + .Lrt_mem_write_start]
    mov esi, .Lrt_mem_write_end - .Lrt_mem_write_start
    call emit_bytes
.Lcg_kh3:
    test rbx, HBIT_PANIC
    jz .Lcg_kh4
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov edi, 0x0F; call emit_u8
    mov edi, 0x0B; call emit_u8
.Lcg_kh4:
    test rbx, HBIT_TRAP
    jz .Lcg_emit_common_helpers
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_TRAP * 8], rax
    # Point all per-module trap entries (multi-file builds) to the same ud2
    lea rcx, [rip + cg_mod_trap]
    lea edx, [eax + 1]
    xor r8d, r8d
1:  cmp r8, qword ptr [rip + g_mod_count]
    jae 2f
    mov dword ptr [rcx + r8 * 4], edx
    inc r8
    jmp 1b
2:  # Freestanding kernel trap: ud2 (0F 0B), zero syscalls
    mov edi, 0x0F; call emit_u8
    mov edi, 0x0B; call emit_u8
    jmp .Lcg_emit_common_helpers

.Lcg_emit_helpers_uefi:
    test rbx, HBIT_PRINT_F64
    jz 1f
    or rbx, HBIT_PRINT_STR
    bts rbx, HELPER_F64_TO_STR
1:  test rbx, HBIT_PRINT_STR | HBIT_PRINT_NL | HBIT_PRINT_I64 | HBIT_PRINT_BOOL | HBIT_PRINT_U64 | HBIT_TRAP | HBIT_PANIC
    jz 2f
    or rbx, HBIT_UEFI_WRITE
2:  mov qword ptr [rip + g_used_helpers], rbx
.Lcg_uh0:
    test rbx, HBIT_PRINT_STR
    jz .Lcg_uh1
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_STR * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_cstr_start]
    mov esi, .Lrt_uefi_print_cstr_end - .Lrt_uefi_print_cstr_start
    call emit_bytes
    lea edi, [r13 + (.Lupc_p_write - .Lrt_uefi_print_cstr_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; xor ecx, ecx; call patch_add
.Lcg_uh1:
    test rbx, HBIT_PRINT_NL
    jz .Lcg_uh2
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_NL * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_nl_start]
    mov esi, .Lrt_uefi_print_nl_end - .Lrt_uefi_print_nl_start
    call emit_bytes
    lea edi, [r13 + (.Lupnl_p_write - .Lrt_uefi_print_nl_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; xor ecx, ecx; call patch_add
.Lcg_uh2:
    test rbx, HBIT_PRINT_I64
    jz .Lcg_uh3
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_I64 * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_i64_start]
    mov esi, .Lrt_uefi_print_i64_end - .Lrt_uefi_print_i64_start
    call emit_bytes
    lea edi, [r13 + (.Lupi_p_write - .Lrt_uefi_print_i64_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; xor ecx, ecx; call patch_add
.Lcg_uh3:
    test rbx, HBIT_MEM_READ
    jz .Lcg_uh4
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MEM_READ * 8], rax
    lea rdi, [rip + .Lrt_mem_read_start]
    mov esi, .Lrt_mem_read_end - .Lrt_mem_read_start
    call emit_bytes
.Lcg_uh4:
    test rbx, HBIT_MEM_WRITE
    jz .Lcg_uh5
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MEM_WRITE * 8], rax
    lea rdi, [rip + .Lrt_mem_write_start]
    mov esi, .Lrt_mem_write_end - .Lrt_mem_write_start
    call emit_bytes
.Lcg_uh5:
    test rbx, HBIT_PRINT_BOOL
    jz .Lcg_uh6
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_bool_start]
    mov esi, .Lrt_uefi_print_bool_end - .Lrt_uefi_print_bool_start
    call emit_bytes
    lea edi, [r13 + (.Lupb_p_write - .Lrt_uefi_print_bool_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; xor ecx, ecx; call patch_add
.Lcg_uh6:
    test rbx, HBIT_PRINT_U64
    jz .Lcg_uh6f
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_U64 * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_u64_start]
    mov esi, .Lrt_uefi_print_u64_end - .Lrt_uefi_print_u64_start
    call emit_bytes
    lea edi, [r13 + (.Lupu_p_write - .Lrt_uefi_print_u64_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; xor ecx, ecx; call patch_add
.Lcg_uh6f:
    test rbx, HBIT_PRINT_F64
    jz .Lcg_uh7
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_F64 * 8], r13
    lea rdi, [rip + .Lrt_win_print_f64_start]
    mov esi, .Lrt_win_print_f64_end - .Lrt_win_print_f64_start
    call emit_bytes
    lea edi, [r13 + .Lwpf_p_f2s - .Lrt_win_print_f64_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_F64_TO_STR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwpf_p_pstr - .Lrt_win_print_f64_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_PRINT_STR; xor ecx, ecx; call patch_add
.Lcg_uh7:
    test rbx, HBIT_TRAP
    jz .Lcg_uh8
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_TRAP * 8], r13
    lea rdi, [rip + .Lrt_uefi_trap_start]
    mov esi, .Lrt_uefi_trap_end - .Lrt_uefi_trap_start
    call emit_bytes
    lea edi, [r13 + (.Lutr_p_write - .Lrt_uefi_trap_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; xor ecx, ecx; call patch_add
    lea edi, [r13 + (.Lutr_p_rsp - .Lrt_uefi_trap_start - 4)]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_RSP; xor ecx, ecx; call patch_add
    cmp qword ptr [rip + g_mod_count], 1
    jbe .Lcg_utrap_one
    # Multi-file build: path arrives in r9 from the file's trap entry
    mov rax, qword ptr [rip + g_code_buf]
    lea rax, [rax + r13 + (.Lutr_path_end - .Lrt_uefi_trap_start - 7)]
    mov dword ptr [rax], 0x00CE894C         # mov rsi, r9
    mov dword ptr [rax + 3], 0x00401F0F     # nop dword ptr [rax]
    push rbx
    xor ebx, ebx
.Lcg_utrap_mods:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Lcg_utrap_mods_done
    lea rax, [rip + cg_mod_trap]
    cmp dword ptr [rax + rbx * 4], 0
    je .Lcg_utrap_mnext
    mov rcx, qword ptr [rip + g_code_len]
    lea ecx, [ecx + 1]
    mov dword ptr [rax + rbx * 4], ecx
    mov edi, 0x4C; call emit_u8             # lea r9, [rip + path]
    mov edi, 0x8D; call emit_u8
    mov edi, 0x0D; call emit_u8
    push qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov rax, rbx
    shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov rdi, qword ptr [rcx + rax + MOD_OFF_DISP]
    push rdi
    call cstr_len
    mov rsi, rax
    pop rdi
    call add_rodata_cstr
    pop rdi
    mov esi, PATCH_RODATA
    mov edx, eax
    xor ecx, ecx
    call patch_add
    mov rax, r13                            # jmp __rt_uefi_trap
    sub rax, qword ptr [rip + g_code_len]
    sub rax, 2
    cmp rax, -128
    jl 1f
    push rax
    mov edi, 0xEB; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcg_utrap_mnext
1:  sub rax, 3
    push rax
    mov edi, 0xE9; call emit_u8
    pop rdi; call emit_u32
.Lcg_utrap_mnext:
    inc rbx
    jmp .Lcg_utrap_mods
.Lcg_utrap_mods_done:
    pop rbx
    jmp .Lcg_uh8
.Lcg_utrap_one:
    mov rdi, qword ptr [rip + g_src_path]
    call cstr_len
    mov rsi, rax
    mov rdi, qword ptr [rip + g_src_path]
    call add_rodata_cstr
    lea edi, [r13 + (.Lutr_path_end - .Lrt_uefi_trap_start - 4)]
    mov esi, PATCH_RODATA; mov edx, eax; xor ecx, ecx; call patch_add
.Lcg_uh8:
    test rbx, HBIT_PANIC
    jz .Lcg_uh9
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PANIC * 8], r13
    lea rdi, [rip + .Lrt_uefi_panic_start]
    mov esi, .Lrt_uefi_panic_end - .Lrt_uefi_panic_start
    call emit_bytes
    lea edi, [r13 + (.Lupn_p_write - .Lrt_uefi_panic_start - 4)]
    mov esi, PATCH_HELPER; mov edx, HELPER_UEFI_WRITE; xor ecx, ecx; call patch_add
    lea edi, [r13 + (.Lupn_p_rsp - .Lrt_uefi_panic_start - 4)]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_RSP; xor ecx, ecx; call patch_add
.Lcg_uh9:
    test rbx, HBIT_UEFI_WRITE
    jz .Lcg_uh10
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_WRITE * 8], r13
    lea rdi, [rip + .Lrt_uefi_write_start]
    mov esi, .Lrt_uefi_write_end - .Lrt_uefi_write_start
    call emit_bytes
    lea edi, [r13 + .Luw_p_conout - .Lrt_uefi_write_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_CONOUT; xor ecx, ecx; call patch_add
.Lcg_uh10:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_VENDOR
    jz .Lcg_uh11
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_VENDOR * 8], r13
    lea rdi, [rip + .Lrt_uefi_vendor_start]
    mov esi, .Lrt_uefi_vendor_end - .Lrt_uefi_vendor_start
    call emit_bytes
    lea edi, [r13 + .Luv_p_buf - .Lrt_uefi_vendor_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_VENDOR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Luv_p_systab - .Lrt_uefi_vendor_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
.Lcg_uh11:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_MEM
    jz .Lcg_uh12
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_MEM * 8], r13
    lea rdi, [rip + .Lrt_uefi_mem_start]
    mov esi, .Lrt_uefi_mem_end - .Lrt_uefi_mem_start
    call emit_bytes
    lea edi, [r13 + .Lum_p_systab - .Lrt_uefi_mem_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
.Lcg_uh12:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_CONCTL
    jz .Lcg_uh13
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_CONCTL * 8], r13
    lea rdi, [rip + .Lrt_uefi_conctl_start]
    mov esi, .Lrt_uefi_conctl_end - .Lrt_uefi_conctl_start
    call emit_bytes
    lea edi, [r13 + .Lucc_p_conout - .Lrt_uefi_conctl_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_CONOUT; xor ecx, ecx; call patch_add
.Lcg_uh13:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_KEY
    jz .Lcg_uh14
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_KEY * 8], r13
    lea rdi, [rip + .Lrt_uefi_key_start]
    mov esi, .Lrt_uefi_key_end - .Lrt_uefi_key_start
    call emit_bytes
    lea edi, [r13 + .Luk_p_systab - .Lrt_uefi_key_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
.Lcg_uh14:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_STALL
    jz .Lcg_uh15
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_STALL * 8], r13
    lea rdi, [rip + .Lrt_uefi_stall_start]
    mov esi, .Lrt_uefi_stall_end - .Lrt_uefi_stall_start
    call emit_bytes
    lea edi, [r13 + .Lus_p_systab - .Lrt_uefi_stall_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
.Lcg_uh15:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_RESET
    jz .Lcg_uh16
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_RESET * 8], r13
    lea rdi, [rip + .Lrt_uefi_reset_start]
    mov esi, .Lrt_uefi_reset_end - .Lrt_uefi_reset_start
    call emit_bytes
    lea edi, [r13 + .Lur_p_systab - .Lrt_uefi_reset_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
.Lcg_uh16:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_FS
    jz .Lcg_uh17
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_FS * 8], r13
    lea rdi, [rip + .Lrt_uefi_fs_start]
    mov esi, .Lrt_uefi_fs_end - .Lrt_uefi_fs_start
    call emit_bytes
    lea edi, [r13 + .Lufs_p_imgh - .Lrt_uefi_fs_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_IMGH; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lufs_p_systab - .Lrt_uefi_fs_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lufs_p_empty - .Lrt_uefi_fs_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SIZE - 1; xor ecx, ecx; call patch_add
.Lcg_uh17:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_BOOT
    jz .Lcg_uh18
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_BOOT * 8], r13
    lea rdi, [rip + .Lrt_uefi_boot_start]
    mov esi, .Lrt_uefi_boot_end - .Lrt_uefi_boot_start
    call emit_bytes
    lea edi, [r13 + .Lub_p_imgh - .Lrt_uefi_boot_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_IMGH; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lub_p_systab - .Lrt_uefi_boot_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
.Lcg_uh18:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_GOP
    jz .Lcg_uh19
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_GOP * 8], r13
    lea rdi, [rip + .Lrt_uefi_gop_start]
    mov esi, .Lrt_uefi_gop_end - .Lrt_uefi_gop_start
    call emit_bytes
    lea edi, [r13 + .Lug_p_systab - .Lrt_uefi_gop_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
.Lcg_uh19:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_SYS
    jz .Lcg_uh20
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_SYS * 8], r13
    lea rdi, [rip + .Lrt_uefi_sys_start]
    mov esi, .Lrt_uefi_sys_end - .Lrt_uefi_sys_start
    call emit_bytes
    lea edi, [r13 + .Lusy_p_imgh - .Lrt_uefi_sys_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_IMGH; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lusy_p_systab - .Lrt_uefi_sys_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
.Lcg_uh20:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_TIME
    jz .Lcg_uh21
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_TIME * 8], r13
    lea rdi, [rip + .Lrt_uefi_time_start]
    mov esi, .Lrt_uefi_time_end - .Lrt_uefi_time_start
    call emit_bytes
    lea edi, [r13 + .Lut_p_systab - .Lrt_uefi_time_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
.Lcg_uh21:
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_BLT
    jz .Lcg_emit_common_helpers
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_UEFI_BLT * 8], r13
    lea rdi, [rip + .Lrt_uefi_blt_start]
    mov esi, .Lrt_uefi_blt_end - .Lrt_uefi_blt_start
    call emit_bytes
    lea edi, [r13 + .Lublt_p_systab - .Lrt_uefi_blt_start - 4]
    mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    jmp .Lcg_emit_common_helpers

# --- Windows x86_64 PE32+ Console Runtime Helpers (kernel32.dll IAT, zero libc) ---
.Lcg_emit_helpers_win64:
    test rbx, HBIT_PRINT_F64
    jz 1f
    or rbx, HBIT_PRINT_STR
    bts rbx, HELPER_F64_TO_STR
1:  test rbx, HBIT_PRINT_STR | HBIT_PRINT_NL | HBIT_PRINT_I64 | HBIT_PRINT_BOOL | HBIT_PRINT_U64
    jz 2f
    bts rbx, HELPER_WIN_WRITE
2:  mov qword ptr [rip + g_used_helpers], rbx

    test rbx, HBIT_PRINT_STR
    jz .Lcg_wh1
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_STR * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_cstr_start]
    mov esi, .Lrt_uefi_print_cstr_end - .Lrt_uefi_print_cstr_start
    call emit_bytes
    lea edi, [r13 + .Lupc_p_write - .Lrt_uefi_print_cstr_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; xor ecx, ecx; call patch_add
.Lcg_wh1:
    test rbx, HBIT_PRINT_NL
    jz .Lcg_wh2
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_NL * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_nl_start]
    mov esi, .Lrt_uefi_print_nl_end - .Lrt_uefi_print_nl_start
    call emit_bytes
    lea edi, [r13 + .Lupnl_p_write - .Lrt_uefi_print_nl_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; xor ecx, ecx; call patch_add
.Lcg_wh2:
    test rbx, HBIT_PRINT_I64
    jz .Lcg_wh3
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_I64 * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_i64_start]
    mov esi, .Lrt_uefi_print_i64_end - .Lrt_uefi_print_i64_start
    call emit_bytes
    lea edi, [r13 + .Lupi_p_write - .Lrt_uefi_print_i64_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; xor ecx, ecx; call patch_add
.Lcg_wh3:
    test rbx, HBIT_MEM_READ
    jz .Lcg_wh4
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MEM_READ * 8], rax
    lea rdi, [rip + .Lrt_mem_read_start]
    mov esi, .Lrt_mem_read_end - .Lrt_mem_read_start
    call emit_bytes
.Lcg_wh4:
    test rbx, HBIT_MEM_WRITE
    jz .Lcg_wh5
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MEM_WRITE * 8], rax
    lea rdi, [rip + .Lrt_mem_write_start]
    mov esi, .Lrt_mem_write_end - .Lrt_mem_write_start
    call emit_bytes
.Lcg_wh5:
    test rbx, HBIT_PRINT_BOOL
    jz .Lcg_wh6
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_bool_start]
    mov esi, .Lrt_uefi_print_bool_end - .Lrt_uefi_print_bool_start
    call emit_bytes
    lea edi, [r13 + .Lupb_p_write - .Lrt_uefi_print_bool_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; xor ecx, ecx; call patch_add
.Lcg_wh6:
    test rbx, HBIT_PRINT_U64
    jz .Lcg_wh6f
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_U64 * 8], r13
    lea rdi, [rip + .Lrt_uefi_print_u64_start]
    mov esi, .Lrt_uefi_print_u64_end - .Lrt_uefi_print_u64_start
    call emit_bytes
    lea edi, [r13 + .Lupu_p_write - .Lrt_uefi_print_u64_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_WIN_WRITE; xor ecx, ecx; call patch_add
.Lcg_wh6f:
    test rbx, HBIT_PRINT_F64
    jz .Lcg_wh7
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_F64 * 8], r13
    lea rdi, [rip + .Lrt_win_print_f64_start]
    mov esi, .Lrt_win_print_f64_end - .Lrt_win_print_f64_start
    call emit_bytes
    lea edi, [r13 + .Lwpf_p_f2s - .Lrt_win_print_f64_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_F64_TO_STR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwpf_p_pstr - .Lrt_win_print_f64_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_PRINT_STR; xor ecx, ecx; call patch_add
.Lcg_wh7:
    test rbx, HBIT_TRAP
    jz .Lcg_wh8
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_TRAP * 8], r13
    lea rdi, [rip + .Lrt_win_trap_start]
    mov esi, .Lrt_win_trap_end - .Lrt_win_trap_start
    call emit_bytes
    lea edi, [r13 + .Lwtr_p_gsh - .Lrt_win_trap_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_STD_HANDLE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtr_p_wf - .Lrt_win_trap_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtr_p_exit - .Lrt_win_trap_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_EXIT_PROCESS; xor ecx, ecx; call patch_add
    cmp qword ptr [rip + g_mod_count], 1
    jbe .Lcg_wtrap_one
    mov rax, qword ptr [rip + g_code_buf]
    lea rax, [rax + r13 + .Lwtr_path_end - .Lrt_win_trap_start - 7]
    mov dword ptr [rax], 0x00CE894C         # mov rsi, r9
    mov dword ptr [rax + 3], 0x00401F0F     # nop dword ptr [rax]
    push rbx
    xor ebx, ebx
.Lcg_wtrap_mods:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Lcg_wtrap_mods_done
    lea rax, [rip + cg_mod_trap]
    cmp dword ptr [rax + rbx * 4], 0
    je .Lcg_wtrap_mnext
    mov rcx, qword ptr [rip + g_code_len]
    lea ecx, [ecx + 1]
    mov dword ptr [rax + rbx * 4], ecx
    mov edi, 0x4C; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x0D; call emit_u8
    push qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov rax, rbx; shl rax, MOD_SHIFT; lea rcx, [rip + g_mod_tab]
    mov rdi, qword ptr [rcx + rax + MOD_OFF_DISP]
    push rdi; call cstr_len; mov rsi, rax; pop rdi; call add_rodata_cstr
    pop rdi; mov esi, PATCH_RODATA; mov edx, eax; xor ecx, ecx; call patch_add
    mov rax, r13; sub rax, qword ptr [rip + g_code_len]; sub rax, 5
    push rax; mov edi, 0xE9; call emit_u8; pop rdi; call emit_u32
.Lcg_wtrap_mnext:
    inc rbx
    jmp .Lcg_wtrap_mods
.Lcg_wtrap_mods_done:
    pop rbx
    jmp .Lcg_wh8
.Lcg_wtrap_one:
    mov rdi, qword ptr [rip + g_src_path]
    call cstr_len; mov rsi, rax
    mov rdi, qword ptr [rip + g_src_path]
    call add_rodata_cstr
    lea edi, [r13 + .Lwtr_path_end - .Lrt_win_trap_start - 4]
    mov esi, PATCH_RODATA; mov edx, eax; xor ecx, ecx; call patch_add
.Lcg_wh8:
    test rbx, HBIT_PANIC
    jz .Lcg_wh9
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PANIC * 8], r13
    lea rdi, [rip + .Lrt_win_panic_start]
    mov esi, .Lrt_win_panic_end - .Lrt_win_panic_start
    call emit_bytes
    lea edi, [r13 + .Lwpn_p_gsh - .Lrt_win_panic_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_STD_HANDLE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwpn_p_wf - .Lrt_win_panic_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwpn_p_exit - .Lrt_win_panic_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_EXIT_PROCESS; xor ecx, ecx; call patch_add
.Lcg_wh9:
    bt rbx, HELPER_WIN_WRITE
    jnc .Lcg_emit_common_helpers
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_WIN_WRITE * 8], r13
    lea rdi, [rip + .Lrt_win_write_start]
    mov esi, .Lrt_win_write_end - .Lrt_win_write_start
    call emit_bytes
    lea edi, [r13 + .Lww_p_gsh - .Lrt_win_write_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_STD_HANDLE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lww_p_wf - .Lrt_win_write_start - 4]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; xor ecx, ecx; call patch_add

.Lcg_emit_common_helpers:
    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # strEq & string runtime helpers (zero syscalls; work on every hosted target)
    bt rbx, HELPER_MAP_SET;    jc 20f
    bt rbx, HELPER_MAP_GET;    jc 20f
    bt rbx, HELPER_MAP_REMOVE; jnc 21f
20: bts rbx, HELPER_STR_EQ
21: test rbx, HBIT_STR_EQ
    jz .Lcg_ch_str
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    lea rdi, [rip + .Lrt_str_eq_start]
    mov esi, .Lrt_str_eq_end - .Lrt_str_eq_start
    call emit_bytes

.Lcg_ch_str:
    # Transitive dependencies from extended helpers (g_used_helpers2)
    mov r13, qword ptr [rip + g_used_helpers2]
    test r13, HBIT2_FS_LIST_DIR
    jz 81f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
    bts rbx, HELPER_VEC_FREE
81: test r13, HBIT2_OS_MISC
    jz 82f
    bts rbx, HELPER_STR_ALLOC
82: test r13, HBIT2_OS_EXEC
    jz 83f
    bts rbx, HELPER_SB_APPEND
    bts rbx, HELPER_SB_TO_STR
    bts rbx, HELPER_VEC_FREE
    bts rbx, HELPER_STR_ALLOC
83:
    # Transitive dependencies for Map/Set, Vec<T>, StringBuilder, str.split/trim/replace/case, fs.readLine, and strings
    bt rbx, HELPER_MAP_SET; jnc 9f
    bts rbx, HELPER_VEC_GROW
    bts rbx, HELPER_VEC_FREE
9:  bt rbx, HELPER_STR_TRIM;    jc 91f
    bt rbx, HELPER_STR_REPLACE; jc 91f
    bt rbx, HELPER_STR_CASE;    jnc 92f
91: bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
92: bt rbx, HELPER_FS_READ_LINE; jnc 10f
    bts rbx, HELPER_SB_APPEND_BYTE
    bts rbx, HELPER_SB_TO_STR
    bts rbx, HELPER_VEC_FREE
10: bt rbx, HELPER_STR_SPLIT; jnc 11f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_PUSH
    bts rbx, HELPER_VEC_FREE
11: bt rbx, HELPER_SB_APPEND_INT; jnc 12f
    bts rbx, HELPER_VEC_GROW
12: bt rbx, HELPER_SB_APPEND; jnc 13f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_VEC_GROW
13: bt rbx, HELPER_SB_APPEND_BYTE; jc 14f
    bt rbx, HELPER_VEC_PUSH;       jc 14f
    bt rbx, HELPER_VEC_CLONE;      jnc 15f
14: bts rbx, HELPER_VEC_GROW
15: bt rbx, HELPER_SB_TO_STR; jnc 16f
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_GROW
16: bt rbx, HELPER_STR_CONCAT;   jc 1f
    bt rbx, HELPER_STR_SLICE;    jc 1f
    bt rbx, HELPER_I64_TO_STR;   jc 1f
    bt rbx, HELPER_U64_TO_STR;   jc 1f
    bt rbx, HELPER_F64_TO_STR;   jc 1f
    bt rbx, HELPER_FS_READ_FILE; jc 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne 2f
    bt rbx, HELPER_OS_ARG;       jc 1f
    bt rbx, HELPER_OS_ENV;       jnc 2f
1:  bts rbx, HELPER_STR_ALLOC
2:  bt rbx, HELPER_STR_SLICE;    jc 3f
    bt rbx, HELPER_STR_ENDS;     jc 3f
    bt rbx, HELPER_FS_WRITE_FILE;jnc 4f
3:  bts rbx, HELPER_STR_LEN
4:  mov qword ptr [rip + g_used_helpers], rbx

    bt rbx, HELPER_STR_ALLOC
    jnc .Lcg_ch_slen
    bts rbx, HELPER_VEC_GROW
    bts qword ptr [rip + g_used_helpers], HELPER_VEC_GROW
    mov rax, qword ptr [rip + g_bss_size]
    cmp qword ptr [rip + g_target], TARGET_UEFI
    jne 5f
    cmp rax, UEFI_DATA_SIZE
    jae 5f
    mov eax, UEFI_DATA_SIZE
5:  add rax, 63
    and rax, -64
    push rax
    add rax, 0x50000
    mov qword ptr [rip + g_bss_size], rax
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ALLOC * 8], r13
    lea rdi, [rip + .Lrt_str_alloc_start]
    mov esi, .Lrt_str_alloc_end - .Lrt_str_alloc_start
    call emit_bytes
    lea edi, [r13 + .Lsa_bss - .Lrt_str_alloc_start + 3]
    mov esi, PATCH_BSS; pop rdx; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lsa_grow - .Lrt_str_alloc_start - 4]
    mov esi, PATCH_HELPER
    mov edx, HELPER_VEC_GROW
    xor ecx, ecx
    call patch_add

.Lcg_ch_slen:
    bt rbx, HELPER_STR_LEN
    jnc .Lcg_ch_scat
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    lea rdi, [rip + .Lrt_str_len_start]
    mov esi, .Lrt_str_len_end - .Lrt_str_len_start
    call emit_bytes

.Lcg_ch_scat:
    bt rbx, HELPER_STR_CONCAT
    jnc .Lcg_ch_sslice
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_CONCAT * 8], r13
    lea rdi, [rip + .Lrt_str_concat_start]
    mov esi, .Lrt_str_concat_end - .Lrt_str_concat_start
    call emit_bytes
    lea edi, [r13 + .Lsc_p_alloc - .Lrt_str_concat_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add

.Lcg_ch_sslice:
    bt rbx, HELPER_STR_SLICE
    jnc .Lcg_ch_sstarts
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SLICE * 8], r13
    lea rdi, [rip + .Lrt_str_slice_start]
    mov esi, .Lrt_str_slice_end - .Lrt_str_slice_start
    call emit_bytes
    lea edi, [r13 + .Lss_p_len - .Lrt_str_slice_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lss_p_alloc - .Lrt_str_slice_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add

.Lcg_ch_sstarts:
    bt rbx, HELPER_STR_STARTS
    jnc .Lcg_ch_sends
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_STARTS * 8], rax
    lea rdi, [rip + .Lrt_str_starts_start]
    mov esi, .Lrt_str_starts_end - .Lrt_str_starts_start
    call emit_bytes

.Lcg_ch_sends:
    bt rbx, HELPER_STR_ENDS
    jnc .Lcg_ch_sidx
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ENDS * 8], r13
    lea rdi, [rip + .Lrt_str_ends_start]
    mov esi, .Lrt_str_ends_end - .Lrt_str_ends_start
    call emit_bytes
    lea edi, [r13 + .Lse_p_len1 - .Lrt_str_ends_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lse_p_len2 - .Lrt_str_ends_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; xor ecx, ecx; call patch_add

.Lcg_ch_sidx:
    bt rbx, HELPER_STR_INDEX_OF
    jnc .Lcg_ch_i2s
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_INDEX_OF * 8], rax
    lea rdi, [rip + .Lrt_str_indexof_start]
    mov esi, .Lrt_str_indexof_end - .Lrt_str_indexof_start
    call emit_bytes

.Lcg_ch_i2s:
    bt rbx, HELPER_I64_TO_STR
    jnc .Lcg_ch_u2s
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_I64_TO_STR * 8], r13
    lea rdi, [rip + .Lrt_i64_to_str_start]
    mov esi, .Lrt_i64_to_str_end - .Lrt_i64_to_str_start
    call emit_bytes
    lea edi, [r13 + .Li2s_p_alloc - .Lrt_i64_to_str_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add

.Lcg_ch_u2s:
    bt rbx, HELPER_U64_TO_STR
    jnc .Lcg_ch_f2s
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_U64_TO_STR * 8], r13
    lea rdi, [rip + .Lrt_u64_to_str_start]
    mov esi, .Lrt_u64_to_str_end - .Lrt_u64_to_str_start
    call emit_bytes
    lea edi, [r13 + .Lu2s_p_alloc - .Lrt_u64_to_str_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add

.Lcg_ch_f2s:
    bt rbx, HELPER_F64_TO_STR
    jnc .Lcg_ch_pi
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_F64_TO_STR * 8], r13
    lea rdi, [rip + .Lrt_f64_to_str_start]
    mov esi, .Lrt_f64_to_str_end - .Lrt_f64_to_str_start
    call emit_bytes
    lea edi, [r13 + .Lf2s_p_alloc - .Lrt_f64_to_str_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add

.Lcg_ch_pi:
    bt rbx, HELPER_STR_PARSE_INT
    jnc .Lcg_ch_fs_os
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_PARSE_INT * 8], rax
    lea rdi, [rip + .Lrt_str_parse_int_start]
    mov esi, .Lrt_str_parse_int_end - .Lrt_str_parse_int_start
    call emit_bytes

.Lcg_ch_fs_os:
    bt rbx, HELPER_FS_READ_FILE
    jnc .Lcg_fo_wf
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_FILE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_rf_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_rf_mac
    lea rdi, [rip + .Llin_fs_rf_start]; mov esi, .Llin_fs_rf_end - .Llin_fs_rf_start; call emit_bytes
    lea edi, [r13 + .Llin_fs_rf_pa - .Llin_fs_rf_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    jmp .Lcg_fo_wf
.Lcg_fo_rf_mac:
    lea rdi, [rip + .Lmac_fs_rf_start]; mov esi, .Lmac_fs_rf_end - .Lmac_fs_rf_start; call emit_bytes
    lea edi, [r13 + .Lmac_fs_rf_pa - .Lmac_fs_rf_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    jmp .Lcg_fo_wf
.Lcg_fo_rf_win:
    lea rdi, [rip + .Lwin_fs_rf_start]; mov esi, .Lwin_fs_rf_end - .Lwin_fs_rf_start; call emit_bytes
    lea edi, [r13 + .Lwfrf_p_cf - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_FILE_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfrf_p_gle - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfrf_p_gfs - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_FILE_SIZE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfrf_p_al - .Lwin_fs_rf_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfrf_p_rf - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_READ_FILE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfrf_p_ch1 - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfrf_p_ch2 - .Lwin_fs_rf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE; xor ecx, ecx; call patch_add

.Lcg_fo_wf:
    bt rbx, HELPER_FS_WRITE_FILE
    jnc .Lcg_fo_ex
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_WRITE_FILE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_wf_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_wf_mac
    lea rdi, [rip + .Llin_fs_wf_start]; mov esi, .Llin_fs_wf_end - .Llin_fs_wf_start; call emit_bytes
    lea edi, [r13 + .Llin_fs_wf_pl - .Llin_fs_wf_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; xor ecx, ecx; call patch_add
    jmp .Lcg_fo_ex
.Lcg_fo_wf_mac:
    lea rdi, [rip + .Lmac_fs_wf_start]; mov esi, .Lmac_fs_wf_end - .Lmac_fs_wf_start; call emit_bytes
    lea edi, [r13 + .Lmac_fs_wf_pl - .Lmac_fs_wf_start - 4]
    mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; xor ecx, ecx; call patch_add
    jmp .Lcg_fo_ex
.Lcg_fo_wf_win:
    lea rdi, [rip + .Lwin_fs_wf_start]; mov esi, .Lwin_fs_wf_end - .Lwin_fs_wf_start; call emit_bytes
    lea edi, [r13 + .Lwfwf_p_pl - .Lwin_fs_wf_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfwf_p_cf - .Lwin_fs_wf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_FILE_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfwf_p_gle - .Lwin_fs_wf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfwf_p_wf - .Lwin_fs_wf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfwf_p_ch - .Lwin_fs_wf_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE; xor ecx, ecx; call patch_add

.Lcg_fo_ex:
    bt rbx, HELPER_FS_EXISTS
    jnc .Lcg_fo_rm
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_EXISTS * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_ex_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_ex_mac
    lea rdi, [rip + .Llin_fs_ex_start]; mov esi, .Llin_fs_ex_end - .Llin_fs_ex_start; call emit_bytes
    jmp .Lcg_fo_rm
.Lcg_fo_ex_mac:
    lea rdi, [rip + .Lmac_fs_ex_start]; mov esi, .Lmac_fs_ex_end - .Lmac_fs_ex_start; call emit_bytes
    jmp .Lcg_fo_rm
.Lcg_fo_ex_win:
    lea rdi, [rip + .Lwin_fs_ex_start]; mov esi, .Lwin_fs_ex_end - .Lwin_fs_ex_start; call emit_bytes
    lea edi, [r13 + .Lwfex_p_gfa - .Lwin_fs_ex_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_FILE_ATTR; xor ecx, ecx; call patch_add

.Lcg_fo_rm:
    bt rbx, HELPER_FS_REMOVE
    jnc .Lcg_fo_ac
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_REMOVE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_rm_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_rm_mac
    lea rdi, [rip + .Llin_fs_rm_start]; mov esi, .Llin_fs_rm_end - .Llin_fs_rm_start; call emit_bytes
    jmp .Lcg_fo_ac
.Lcg_fo_rm_mac:
    lea rdi, [rip + .Lmac_fs_rm_start]; mov esi, .Lmac_fs_rm_end - .Lmac_fs_rm_start; call emit_bytes
    jmp .Lcg_fo_ac
.Lcg_fo_rm_win:
    lea rdi, [rip + .Lwin_fs_rm_start]; mov esi, .Lwin_fs_rm_end - .Lwin_fs_rm_start; call emit_bytes
    lea edi, [r13 + .Lwfrm_p_df - .Lwin_fs_rm_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_DELETE_FILE_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfrm_p_gle - .Lwin_fs_rm_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR; xor ecx, ecx; call patch_add

.Lcg_fo_ac:
    bt rbx, HELPER_OS_ARGC
    jnc .Lcg_fo_ag
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARGC * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_ac_win
    lea rdi, [rip + .Lpos_os_ac_start]; mov esi, .Lpos_os_ac_end - .Lpos_os_ac_start; call emit_bytes
    lea edi, [r13 + .Lpoac_bss - .Lpos_os_ac_start + 3]; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    jmp .Lcg_fo_ag
.Lcg_fo_ac_win:
    lea rdi, [rip + .Lwin_os_ac_start]; mov esi, .Lwin_os_ac_end - .Lwin_os_ac_start; call emit_bytes
    lea edi, [r13 + .Lwoac_p_gcl - .Lwin_os_ac_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_CMD_LINE_A; xor ecx, ecx; call patch_add

.Lcg_fo_ag:
    bt rbx, HELPER_OS_ARG
    jnc .Lcg_fo_ev
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARG * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_ag_win
    lea rdi, [rip + .Lpos_os_ag_start]; mov esi, .Lpos_os_ag_end - .Lpos_os_ag_start; call emit_bytes
    lea edi, [r13 + .Lpoag_bss - .Lpos_os_ag_start + 3]; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    jmp .Lcg_fo_ev
.Lcg_fo_ag_win:
    lea rdi, [rip + .Lwin_os_ag_start]; mov esi, .Lwin_os_ag_end - .Lwin_os_ag_start; call emit_bytes
    lea edi, [r13 + .Lwoag_p_gcl - .Lwin_os_ag_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_CMD_LINE_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoag_p_al - .Lwin_os_ag_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add

.Lcg_fo_ev:
    bt rbx, HELPER_OS_ENV
    jnc .Lcg_fo_nm
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ENV * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_ev_win
    lea rdi, [rip + .Lpos_os_ev_start]; mov esi, .Lpos_os_ev_end - .Lpos_os_ev_start; call emit_bytes
    lea edi, [r13 + .Lpoev_bss - .Lpos_os_ev_start + 3]; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    jmp .Lcg_fo_nm
.Lcg_fo_ev_win:
    lea rdi, [rip + .Lwin_os_ev_start]; mov esi, .Lwin_os_ev_end - .Lwin_os_ev_start; call emit_bytes
    lea edi, [r13 + .Lwoev_p_ge1 - .Lwin_os_ev_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_ENV_VAR_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoev_p_al - .Lwin_os_ev_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoev_p_ge2 - .Lwin_os_ev_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_ENV_VAR_A; xor ecx, ecx; call patch_add

.Lcg_fo_nm:
    bt rbx, HELPER_OS_NOW_MS
    jnc .Lcg_fo_ex2
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_nm_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_nm_mac
    lea rdi, [rip + .Llin_os_nm_start]; mov esi, .Llin_os_nm_end - .Llin_os_nm_start; call emit_bytes
    jmp .Lcg_fo_ex2
.Lcg_fo_nm_mac:
    lea rdi, [rip + .Lmac_os_nm_start]; mov esi, .Lmac_os_nm_end - .Lmac_os_nm_start; call emit_bytes
    jmp .Lcg_fo_ex2
.Lcg_fo_nm_win:
    lea rdi, [rip + .Lwin_os_nm_start]; mov esi, .Lwin_os_nm_end - .Lwin_os_nm_start; call emit_bytes
    lea edi, [r13 + .Lwonm_p_gtc - .Lwin_os_nm_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_TICK_CNT64; xor ecx, ecx; call patch_add

.Lcg_fo_ex2:
    bt rbx, HELPER_OS_EXIT
    jnc .Lcg_ch_vec
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXIT * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fo_ex2_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fo_ex2_mac
    lea rdi, [rip + .Llin_os_ex_start]; mov esi, .Llin_os_ex_end - .Llin_os_ex_start; call emit_bytes
    jmp .Lcg_ch_vec
.Lcg_fo_ex2_mac:
    lea rdi, [rip + .Lmac_os_ex_start]; mov esi, .Lmac_os_ex_end - .Lmac_os_ex_start; call emit_bytes
    jmp .Lcg_ch_vec
.Lcg_fo_ex2_win:
    lea rdi, [rip + .Lwin_os_ex_start]; mov esi, .Lwin_os_ex_end - .Lwin_os_ex_start; call emit_bytes
    lea edi, [r13 + .Lwoex_p_ep - .Lwin_os_ex_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_EXIT_PROCESS; xor ecx, ecx; call patch_add

.Lcg_ch_vec:
    bt rbx, HELPER_VEC_GROW
    jnc .Lcg_cv_free
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_GROW * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_cv_grow_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_cv_grow_mac
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_cv_grow_uefi
    lea rdi, [rip + .Llin_vec_grow_start]; mov esi, .Llin_vec_grow_end - .Llin_vec_grow_start; call emit_bytes
    jmp .Lcg_cv_free
.Lcg_cv_grow_mac:
    lea rdi, [rip + .Lmac_vec_grow_start]; mov esi, .Lmac_vec_grow_end - .Lmac_vec_grow_start; call emit_bytes
    jmp .Lcg_cv_free
.Lcg_cv_grow_uefi:
    lea rdi, [rip + .Luefi_vec_grow_start]; mov esi, .Luefi_vec_grow_end - .Luefi_vec_grow_start; call emit_bytes
    lea edi, [r13 + .Luvg_p_systab - .Luefi_vec_grow_start - 4]; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    jmp .Lcg_cv_free
.Lcg_cv_grow_win:
    lea rdi, [rip + .Lwin_vec_grow_start]; mov esi, .Lwin_vec_grow_end - .Lwin_vec_grow_start; call emit_bytes
    lea edi, [r13 + .Lwvg_p_va - .Lwin_vec_grow_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_ALLOC; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwvg_p_vf - .Lwin_vec_grow_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_FREE; xor ecx, ecx; call patch_add

.Lcg_cv_free:
    bt rbx, HELPER_VEC_FREE
    jnc .Lcg_cv_push
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_FREE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_cv_free_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_cv_free_mac
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_cv_free_uefi
    lea rdi, [rip + .Llin_vec_free_start]; mov esi, .Llin_vec_free_end - .Llin_vec_free_start; call emit_bytes
    jmp .Lcg_cv_push
.Lcg_cv_free_mac:
    lea rdi, [rip + .Lmac_vec_free_start]; mov esi, .Lmac_vec_free_end - .Lmac_vec_free_start; call emit_bytes
    jmp .Lcg_cv_push
.Lcg_cv_free_uefi:
    lea rdi, [rip + .Luefi_vec_free_start]; mov esi, .Luefi_vec_free_end - .Luefi_vec_free_start; call emit_bytes
    lea edi, [r13 + .Luvf_p_systab - .Luefi_vec_free_start - 4]; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    jmp .Lcg_cv_push
.Lcg_cv_free_win:
    lea rdi, [rip + .Lwin_vec_free_start]; mov esi, .Lwin_vec_free_end - .Lwin_vec_free_start; call emit_bytes
    lea edi, [r13 + .Lwvf_p_vf - .Lwin_vec_free_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_FREE; xor ecx, ecx; call patch_add

.Lcg_cv_push:
    bt rbx, HELPER_VEC_PUSH
    jnc .Lcg_cv_pop
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_PUSH * 8], r13
    lea rdi, [rip + .Lrt_vec_push_start]; mov esi, .Lrt_vec_push_end - .Lrt_vec_push_start; call emit_bytes
    lea edi, [r13 + .Lvp_p_grow - .Lrt_vec_push_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; xor ecx, ecx; call patch_add

.Lcg_cv_pop:
    bt rbx, HELPER_VEC_POP
    jnc .Lcg_cv_sba
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_POP * 8], rax
    lea rdi, [rip + .Lrt_vec_pop_start]; mov esi, .Lrt_vec_pop_end - .Lrt_vec_pop_start; call emit_bytes

.Lcg_cv_sba:
    bt rbx, HELPER_SB_APPEND
    jnc .Lcg_cv_sbb
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND * 8], r13
    lea rdi, [rip + .Lrt_sb_append_start]; mov esi, .Lrt_sb_append_end - .Lrt_sb_append_start; call emit_bytes
    lea edi, [r13 + .Lsba_p_len - .Lrt_sb_append_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lsba_p_grow - .Lrt_sb_append_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; xor ecx, ecx; call patch_add

.Lcg_cv_sbb:
    bt rbx, HELPER_SB_APPEND_BYTE
    jnc .Lcg_cv_sbi
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND_BYTE * 8], r13
    lea rdi, [rip + .Lrt_sb_app_byte_start]; mov esi, .Lrt_sb_app_byte_end - .Lrt_sb_app_byte_start; call emit_bytes
    lea edi, [r13 + .Lsbb_p_grow - .Lrt_sb_app_byte_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; xor ecx, ecx; call patch_add

.Lcg_cv_sbi:
    bt rbx, HELPER_SB_APPEND_INT
    jnc .Lcg_cv_sbt
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND_INT * 8], r13
    lea rdi, [rip + .Lrt_sb_app_int_start]; mov esi, .Lrt_sb_app_int_end - .Lrt_sb_app_int_start; call emit_bytes
    lea edi, [r13 + .Lsbi_p_grow - .Lrt_sb_app_int_start - 4]
    mov esi, PATCH_HELPER
    mov edx, HELPER_VEC_GROW
    xor ecx, ecx
    call patch_add

.Lcg_cv_sbt:
    bt rbx, HELPER_SB_TO_STR
    jnc .Lcg_cv_spl
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_TO_STR * 8], r13
    lea rdi, [rip + .Lrt_sb_to_str_start]; mov esi, .Lrt_sb_to_str_end - .Lrt_sb_to_str_start; call emit_bytes
    lea edi, [r13 + .Lsbt_p_sa - .Lrt_sb_to_str_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add

.Lcg_cv_spl:
    bt rbx, HELPER_STR_SPLIT
    jnc .Lcg_cv_rl
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SPLIT * 8], r13
    lea rdi, [rip + .Lrt_str_split_start]; mov esi, .Lrt_str_split_end - .Lrt_str_split_start; call emit_bytes
    lea edi, [r13 + .Lspl_p_free - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lspl_p_l1 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lspl_p_l2 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lspl_p_sa1 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lspl_p_vp1 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lspl_p_sa2 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lspl_p_vp2 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lspl_p_sa3 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lspl_p_vp3 - .Lrt_str_split_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH; xor ecx, ecx; call patch_add

.Lcg_cv_rl:
    bt rbx, HELPER_FS_READ_LINE
    jnc .Lcg_cv_cln
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_LINE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_cv_rl_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_cv_rl_mac
    lea rdi, [rip + .Llin_fs_rl_start]; mov esi, .Llin_fs_rl_end - .Llin_fs_rl_start; call emit_bytes
    lea edi, [r13 + .Llrl_p_sbb - .Llin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND_BYTE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Llrl_p_sbt - .Llin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Llrl_p_free - .Llin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; xor ecx, ecx; call patch_add
    jmp .Lcg_cv_cln
.Lcg_cv_rl_mac:
    lea rdi, [rip + .Lmac_fs_rl_start]; mov esi, .Lmac_fs_rl_end - .Lmac_fs_rl_start; call emit_bytes
    lea edi, [r13 + .Lmrl_p_sbb - .Lmac_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND_BYTE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lmrl_p_sbt - .Lmac_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lmrl_p_free - .Lmac_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; xor ecx, ecx; call patch_add
    jmp .Lcg_cv_cln
.Lcg_cv_rl_win:
    lea rdi, [rip + .Lwin_fs_rl_start]; mov esi, .Lwin_fs_rl_end - .Lwin_fs_rl_start; call emit_bytes
    lea edi, [r13 + .Lwrl_p_gsh - .Lwin_fs_rl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_STD_HANDLE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwrl_p_rf - .Lwin_fs_rl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_READ_FILE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwrl_p_sbb - .Lwin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND_BYTE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwrl_p_sbt - .Lwin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwrl_p_free - .Lwin_fs_rl_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; xor ecx, ecx; call patch_add

.Lcg_cv_cln:
    bt rbx, HELPER_VEC_CLONE
    jnc .Lcg_cm_set
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_CLONE * 8], r13
    lea rdi, [rip + .Lrt_vec_clone_start]; mov esi, .Lrt_vec_clone_end - .Lrt_vec_clone_start; call emit_bytes
    lea edi, [r13 + .Lvcl_p_grow - .Lrt_vec_clone_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; xor ecx, ecx; call patch_add

.Lcg_cm_set:
    bt rbx, HELPER_MAP_SET
    jnc .Lcg_cm_get
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_SET * 8], r13
    lea rdi, [rip + .Lrt_map_set_start]; mov esi, .Lrt_map_set_end - .Lrt_map_set_start; call emit_bytes
    lea edi, [r13 + .Lms_p_grow - .Lrt_map_set_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_GROW; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lms_p_free - .Lrt_map_set_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lms_p_seq  - .Lrt_map_set_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_EQ;   xor ecx, ecx; call patch_add

.Lcg_cm_get:
    bt rbx, HELPER_MAP_GET
    jnc .Lcg_cm_rem
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_GET * 8], r13
    lea rdi, [rip + .Lrt_map_get_start]; mov esi, .Lrt_map_get_end - .Lrt_map_get_start; call emit_bytes
    lea edi, [r13 + .Lmg_p_seq - .Lrt_map_get_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_EQ; xor ecx, ecx; call patch_add

.Lcg_cm_rem:
    bt rbx, HELPER_MAP_REMOVE
    jnc .Lcg_cs_trim
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_REMOVE * 8], r13
    lea rdi, [rip + .Lrt_map_rem_start]; mov esi, .Lrt_map_rem_end - .Lrt_map_rem_start; call emit_bytes
    lea edi, [r13 + .Lmr_p_seq - .Lrt_map_rem_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_EQ; xor ecx, ecx; call patch_add

.Lcg_cs_trim:
    bt rbx, HELPER_STR_TRIM
    jnc .Lcg_cs_rep
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_TRIM * 8], r13
    lea rdi, [rip + .Lrt_str_trim_start]; mov esi, .Lrt_str_trim_end - .Lrt_str_trim_start; call emit_bytes
    lea edi, [r13 + .Ltrm_p_len - .Lrt_str_trim_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   xor ecx, ecx; call patch_add
    lea edi, [r13 + .Ltrm_p_sa  - .Lrt_str_trim_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add

.Lcg_cs_rep:
    bt rbx, HELPER_STR_REPLACE
    jnc .Lcg_cs_case
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_REPLACE * 8], r13
    lea rdi, [rip + .Lrt_str_rep_start]; mov esi, .Lrt_str_rep_end - .Lrt_str_rep_start; call emit_bytes
    lea edi, [r13 + .Lrep_p_l1 - .Lrt_str_rep_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lrep_p_l2 - .Lrt_str_rep_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lrep_p_l3 - .Lrt_str_rep_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lrep_p_sa - .Lrt_str_rep_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add

.Lcg_cs_case:
    bt rbx, HELPER_STR_CASE
    jnc .Lcg_fs_raw_io
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_CASE * 8], r13
    lea rdi, [rip + .Lrt_str_case_start]; mov esi, .Lrt_str_case_end - .Lrt_str_case_start; call emit_bytes
    lea edi, [r13 + .Lcas_p_len - .Lrt_str_case_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lcas_p_sa  - .Lrt_str_case_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add

.Lcg_fs_raw_io:
    bt rbx, HELPER_FS_RAW_IO
    jnc .Lcg_fs_path_op
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fs_raw_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fs_raw_mac
    lea rdi, [rip + .Llin_fs_raw_start]; mov esi, .Llin_fs_raw_end - .Llin_fs_raw_start; call emit_bytes
    jmp .Lcg_fs_path_op
.Lcg_fs_raw_mac:
    lea rdi, [rip + .Lmac_fs_raw_start]; mov esi, .Lmac_fs_raw_end - .Lmac_fs_raw_start; call emit_bytes
    jmp .Lcg_fs_path_op
.Lcg_fs_raw_win:
    lea rdi, [rip + .Lwin_fs_raw_start]; mov esi, .Lwin_fs_raw_end - .Lwin_fs_raw_start; call emit_bytes
    lea edi, [r13 + .Lwfraw_p_cf1 - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_FILE_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfraw_p_rf  - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_READ_FILE;     xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfraw_p_ch1 - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfraw_p_cf2 - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_FILE_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfraw_p_wf  - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE;    xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfraw_p_ch2 - .Lwin_fs_raw_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE;  xor ecx, ecx; call patch_add

.Lcg_fs_path_op:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP
    jz .Lcg_fs_stat_op
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_PATH_OP * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fpo_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fpo_mac
    lea rdi, [rip + .Llin_fs_path_start]; mov esi, .Llin_fs_path_end - .Llin_fs_path_start; call emit_bytes
    jmp .Lcg_fs_stat_op
.Lcg_fpo_mac:
    lea rdi, [rip + .Lmac_fs_path_start]; mov esi, .Lmac_fs_path_end - .Lmac_fs_path_start; call emit_bytes
    jmp .Lcg_fs_stat_op
.Lcg_fpo_win:
    lea rdi, [rip + .Lwin_fs_path_start]; mov esi, .Lwin_fs_path_end - .Lwin_fs_path_start; call emit_bytes
    lea edi, [r13 + .Lwfpo_p_mk  - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_DIR_A;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfpo_p_rm  - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_REMOVE_DIR_A;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfpo_p_mv  - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_MOVE_FILE_A;   xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfpo_p_cd  - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SET_CUR_DIR_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfpo_p_gle - .Lwin_fs_path_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR;xor ecx, ecx; call patch_add

.Lcg_fs_stat_op:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP
    jz .Lcg_fs_list_dir
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_STAT_OP * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fso_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fso_mac
    lea rdi, [rip + .Llin_fs_stat_start]; mov esi, .Llin_fs_stat_end - .Llin_fs_stat_start; call emit_bytes
    jmp .Lcg_fs_list_dir
.Lcg_fso_mac:
    lea rdi, [rip + .Lmac_fs_stat_start]; mov esi, .Lmac_fs_stat_end - .Lmac_fs_stat_start; call emit_bytes
    jmp .Lcg_fs_list_dir
.Lcg_fso_win:
    lea rdi, [rip + .Lwin_fs_stat_start]; mov esi, .Lwin_fs_stat_end - .Lwin_fs_stat_start; call emit_bytes
    lea edi, [r13 + .Lwfso_p_gfa - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_FILE_ATTR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfso_p_cf  - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_FILE_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfso_p_gle - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR;xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfso_p_gfs - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_FILE_SIZE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfso_p_ch  - .Lwin_fs_stat_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE;  xor ecx, ecx; call patch_add

.Lcg_fs_list_dir:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_LIST_DIR
    jz .Lcg_os_misc
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_LIST_DIR * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_fld_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_fld_mac
    lea rdi, [rip + .Llin_fs_ld_start]; mov esi, .Llin_fs_ld_end - .Llin_fs_ld_start; call emit_bytes
    lea edi, [r13 + .Llfld_p_sa  - .Llin_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Llfld_p_vp  - .Llin_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH;  xor ecx, ecx; call patch_add
    jmp .Lcg_os_misc
.Lcg_fld_mac:
    lea rdi, [rip + .Lmac_fs_ld_start]; mov esi, .Lmac_fs_ld_end - .Lmac_fs_ld_start; call emit_bytes
    lea edi, [r13 + .Lmfld_p_sa  - .Lmac_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lmfld_p_vp  - .Lmac_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH;  xor ecx, ecx; call patch_add
    jmp .Lcg_os_misc
.Lcg_fld_win:
    lea rdi, [rip + .Lwin_fs_ld_start]; mov esi, .Lwin_fs_ld_end - .Lwin_fs_ld_start; call emit_bytes
    lea edi, [r13 + .Lwfld_p_sa1 - .Lwin_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfld_p_ff  - .Lwin_fs_ld_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_FIND_FIRST_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfld_p_sa2 - .Lwin_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfld_p_vp  - .Lwin_fs_ld_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_PUSH;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfld_p_fn  - .Lwin_fs_ld_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_FIND_NEXT_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwfld_p_fc  - .Lwin_fs_ld_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_FIND_CLOSE; xor ecx, ecx; call patch_add

.Lcg_os_misc:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC
    jz .Lcg_os_exec
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_MISC * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_om_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_om_mac
    lea rdi, [rip + .Llin_os_misc_start]; mov esi, .Llin_os_misc_end - .Llin_os_misc_start; call emit_bytes
    lea edi, [r13 + .Llom_p_sa - .Llin_os_misc_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    jmp .Lcg_os_exec
.Lcg_om_mac:
    lea rdi, [rip + .Lmac_os_misc_start]; mov esi, .Lmac_os_misc_end - .Lmac_os_misc_start; call emit_bytes
    lea edi, [r13 + .Lmom_p_sa - .Lmac_os_misc_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; xor ecx, ecx; call patch_add
    jmp .Lcg_os_exec
.Lcg_om_win:
    lea rdi, [rip + .Lwin_os_misc_start]; mov esi, .Lwin_os_misc_end - .Lwin_os_misc_start; call emit_bytes
    lea edi, [r13 + .Lwom_p_pid - .Lwin_os_misc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_GET_CUR_PID;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwom_p_slp - .Lwin_os_misc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_SLEEP;        xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwom_p_cwd - .Lwin_os_misc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_GET_CUR_DIR_A;xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwom_p_sa  - .Lwin_os_misc_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC;     xor ecx, ecx; call patch_add

.Lcg_os_exec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC
    jz .Lcg_ch_net
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXEC * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_oe_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_oe_mac
    lea rdi, [rip + .Llin_os_exec_start]; mov esi, .Llin_os_exec_end - .Llin_os_exec_start; call emit_bytes
    lea edi, [r13 + .Lloe_bss   - .Llin_os_exec_start + 3]; mov esi, PATCH_BSS;    xor edx, edx; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lloe_p_sba - .Llin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lloe_p_sbt - .Llin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lloe_p_vf1 - .Llin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lloe_p_vf2 - .Llin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;  xor ecx, ecx; call patch_add
    jmp .Lcg_ch_net
.Lcg_oe_mac:
    lea rdi, [rip + .Lmac_os_exec_start]; mov esi, .Lmac_os_exec_end - .Lmac_os_exec_start; call emit_bytes
    lea edi, [r13 + .Lmoe_bss   - .Lmac_os_exec_start + 3]; mov esi, PATCH_BSS;    xor edx, edx; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lmoe_p_sba - .Lmac_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lmoe_p_sbt - .Lmac_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lmoe_p_vf1 - .Lmac_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lmoe_p_vf2 - .Lmac_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;  xor ecx, ecx; call patch_add
    jmp .Lcg_ch_net
.Lcg_oe_win:
    lea rdi, [rip + .Lwin_os_exec_start]; mov esi, .Lwin_os_exec_end - .Lwin_os_exec_start; call emit_bytes
    lea edi, [r13 + .Lwoe_p_sa  - .Lwin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC;      xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_cp  - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CREATE_PIPE;   xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_shi - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_SET_HANDLE_INF;xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_gsh1- .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_GET_STD_HANDLE;xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_gsh2- .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_GET_STD_HANDLE;xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_cpr - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CREATE_PROC_A; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_ch1 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_ch2 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_ch3 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_rf  - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_READ_FILE;     xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_sba - .Lwin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_APPEND;      xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_ch4 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_wso - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_WAIT_SINGLE;   xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_gec - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_GET_EXIT_CODE; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_ch5 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_ch6 - .Lwin_os_exec_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSE_HANDLE;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_sbt - .Lwin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_SB_TO_STR;      xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_vf1 - .Lwin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;       xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwoe_p_vf2 - .Lwin_os_exec_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_VEC_FREE;       xor ecx, ecx; call patch_add

.Lcg_ch_net:
    test rbx, HBIT_NET_PARSE_IPV4 | HBIT_NET_TCP_LISTEN | HBIT_NET_TCP_ACCEPT | HBIT_NET_TCP_CONNECT | HBIT_NET_SEND | HBIT_NET_RECV | HBIT_NET_CLOSE | HBIT_NET_UDP_BIND | HBIT_NET_UDP_SENDTO
    jz .Lcg_patch
    # Native socket runtime requires hosted Linux, macOS, or Windows executable target
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je .Lcg_net_ok
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je .Lcg_net_ok
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_net_ok
    mov edi, STDERR_FD
    lea rsi, [rip + .Lcg_net_err]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .Lcg_ret

.Lcg_net_ok:
    # tcpConnect and udpSendTo call parse_ipv4 internally
    test rbx, HBIT_NET_TCP_CONNECT | HBIT_NET_UDP_SENDTO
    jz 1f
    or rbx, HBIT_NET_PARSE_IPV4
1:  test rbx, HBIT_NET_PARSE_IPV4
    jz .Lcg_nh_tl
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_PARSE_IPV4 * 8], rax
    lea rdi, [rip + .Lrt_net_parse_ipv4_start]
    mov esi, .Lrt_net_parse_ipv4_end - .Lrt_net_parse_ipv4_start
    call emit_bytes

.Lcg_nh_tl:
    test rbx, HBIT_NET_TCP_LISTEN
    jz .Lcg_nh_ta
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_LISTEN * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_tl_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    lea rdi, [rip + .Llin_tl_start]; mov esi, .Llin_tl_end - .Llin_tl_start; jmp 2f
1:  lea rdi, [rip + .Lmac_tl_start]; mov esi, .Lmac_tl_end - .Lmac_tl_start
2:  call emit_bytes
    jmp .Lcg_nh_ta
.Lcg_nh_tl_win:
    lea rdi, [rip + .Lwin_tl_start]; mov esi, .Lwin_tl_end - .Lwin_tl_start; call emit_bytes
    lea edi, [r13 + .Lwtl_p_wsa - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WSA_STARTUP; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtl_p_sck - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SOCKET;      xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtl_p_opt - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SETSOCKOPT;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtl_p_bnd - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_BIND;        xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtl_p_lst - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_LISTEN;      xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtl_p_cls - .Lwin_tl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSESOCKET; xor ecx, ecx; call patch_add

.Lcg_nh_ta:
    test rbx, HBIT_NET_TCP_ACCEPT
    jz .Lcg_nh_tc
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_ACCEPT * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_ta_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    lea rdi, [rip + .Llin_ta_start]; mov esi, .Llin_ta_end - .Llin_ta_start; jmp 2f
1:  lea rdi, [rip + .Lmac_ta_start]; mov esi, .Lmac_ta_end - .Lmac_ta_start
2:  call emit_bytes
    jmp .Lcg_nh_tc
.Lcg_nh_ta_win:
    lea rdi, [rip + .Lwin_ta_start]; mov esi, .Lwin_ta_end - .Lwin_ta_start; call emit_bytes
    lea edi, [r13 + .Lwta_p_acc - .Lwin_ta_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_ACCEPT; xor ecx, ecx; call patch_add

.Lcg_nh_tc:
    test rbx, HBIT_NET_TCP_CONNECT
    jz .Lcg_nh_sn
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_TCP_CONNECT * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_tc_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    lea rdi, [rip + .Llin_tc_start]; mov esi, .Llin_tc_end - .Llin_tc_start; call emit_bytes
    lea edi, [r13 + .Llin_tc_p4 - .Llin_tc_start + 1]; jmp 2f
1:  lea rdi, [rip + .Lmac_tc_start]; mov esi, .Lmac_tc_end - .Lmac_tc_start; call emit_bytes
    lea edi, [r13 + .Lmac_tc_p4 - .Lmac_tc_start + 1]
2:  mov esi, PATCH_HELPER; mov edx, HELPER_NET_PARSE_IPV4; xor ecx, ecx; call patch_add
    jmp .Lcg_nh_sn
.Lcg_nh_tc_win:
    lea rdi, [rip + .Lwin_tc_start]; mov esi, .Lwin_tc_end - .Lwin_tc_start; call emit_bytes
    lea edi, [r13 + .Lwtc_p_p4  - .Lwin_tc_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_NET_PARSE_IPV4; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtc_p_wsa - .Lwin_tc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_WSA_STARTUP;   xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtc_p_sck - .Lwin_tc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_SOCKET;        xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtc_p_con - .Lwin_tc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CONNECT;       xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwtc_p_cls - .Lwin_tc_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_CLOSESOCKET;   xor ecx, ecx; call patch_add

.Lcg_nh_sn:
    test rbx, HBIT_NET_SEND
    jz .Lcg_nh_rv
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_SEND * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_sn_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    lea rdi, [rip + .Llin_sn_start]; mov esi, .Llin_sn_end - .Llin_sn_start; jmp 2f
1:  lea rdi, [rip + .Lmac_sn_start]; mov esi, .Lmac_sn_end - .Lmac_sn_start
2:  call emit_bytes
    jmp .Lcg_nh_rv
.Lcg_nh_sn_win:
    lea rdi, [rip + .Lwin_sn_start]; mov esi, .Lwin_sn_end - .Lwin_sn_start; call emit_bytes
    lea edi, [r13 + .Lwsn_p_snd - .Lwin_sn_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SEND; xor ecx, ecx; call patch_add

.Lcg_nh_rv:
    test rbx, HBIT_NET_RECV
    jz .Lcg_nh_cl
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 63
    and rax, -64
    push rax
    add rax, 0x50000
    mov qword ptr [rip + g_bss_size], rax
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_RECV * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_rv_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    lea rdi, [rip + .Llin_rv_start]; mov esi, .Llin_rv_end - .Llin_rv_start; call emit_bytes
    lea edi, [r13 + .Llin_rv_bss - .Llin_rv_start + 3]; jmp 2f
1:  lea rdi, [rip + .Lmac_rv_start]; mov esi, .Lmac_rv_end - .Lmac_rv_start; call emit_bytes
    lea edi, [r13 + .Lmac_rv_bss - .Lmac_rv_start + 3]
2:  mov esi, PATCH_BSS; pop rdx; xor ecx, ecx; call patch_add
    jmp .Lcg_nh_cl
.Lcg_nh_rv_win:
    lea rdi, [rip + .Lwin_rv_start]; mov esi, .Lwin_rv_end - .Lwin_rv_start; call emit_bytes
    lea edi, [r13 + .Lwrv_p_bss - .Lwin_rv_start - 4]; mov esi, PATCH_BSS; pop rdx; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwrv_p_rcv - .Lwin_rv_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_RECV; xor ecx, ecx; call patch_add

.Lcg_nh_cl:
    test rbx, HBIT_NET_CLOSE
    jz .Lcg_nh_ub
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_CLOSE * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_cl_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    lea rdi, [rip + .Llin_cl_start]; mov esi, .Llin_cl_end - .Llin_cl_start; jmp 2f
1:  lea rdi, [rip + .Lmac_cl_start]; mov esi, .Lmac_cl_end - .Lmac_cl_start
2:  call emit_bytes
    jmp .Lcg_nh_ub
.Lcg_nh_cl_win:
    lea rdi, [rip + .Lwin_cl_start]; mov esi, .Lwin_cl_end - .Lwin_cl_start; call emit_bytes
    lea edi, [r13 + .Lwcl_p_cls - .Lwin_cl_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSESOCKET; xor ecx, ecx; call patch_add

.Lcg_nh_ub:
    test rbx, HBIT_NET_UDP_BIND
    jz .Lcg_nh_us
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_UDP_BIND * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_ub_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    lea rdi, [rip + .Llin_ub_start]; mov esi, .Llin_ub_end - .Llin_ub_start; jmp 2f
1:  lea rdi, [rip + .Lmac_ub_start]; mov esi, .Lmac_ub_end - .Lmac_ub_start
2:  call emit_bytes
    jmp .Lcg_nh_us
.Lcg_nh_ub_win:
    lea rdi, [rip + .Lwin_ub_start]; mov esi, .Lwin_ub_end - .Lwin_ub_start; call emit_bytes
    lea edi, [r13 + .Lwub_p_wsa - .Lwin_ub_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_WSA_STARTUP; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwub_p_sck - .Lwin_ub_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SOCKET;      xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwub_p_opt - .Lwin_ub_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_SETSOCKOPT;  xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwub_p_bnd - .Lwin_ub_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_BIND;        xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwub_p_cls - .Lwin_ub_start - 4]; mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSESOCKET; xor ecx, ecx; call patch_add

.Lcg_nh_us:
    test rbx, HBIT_NET_UDP_SENDTO
    jz .Lcg_patch
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_NET_UDP_SENDTO * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_nh_us_win
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 1f
    lea rdi, [rip + .Llin_us_start]; mov esi, .Llin_us_end - .Llin_us_start; call emit_bytes
    lea edi, [r13 + .Llin_us_p4 - .Llin_us_start + 1]; jmp 2f
1:  lea rdi, [rip + .Lmac_us_start]; mov esi, .Lmac_us_end - .Lmac_us_start; call emit_bytes
    lea edi, [r13 + .Lmac_us_p4 - .Lmac_us_start + 1]
2:  mov esi, PATCH_HELPER; mov edx, HELPER_NET_PARSE_IPV4; xor ecx, ecx; call patch_add
    jmp .Lcg_patch
.Lcg_nh_us_win:
    lea rdi, [rip + .Lwin_us_start]; mov esi, .Lwin_us_end - .Lwin_us_start; call emit_bytes
    lea edi, [r13 + .Lwus_p_p4  - .Lwin_us_start - 4]; mov esi, PATCH_HELPER; mov edx, HELPER_NET_PARSE_IPV4; xor ecx, ecx; call patch_add
    lea edi, [r13 + .Lwus_p_snd - .Lwin_us_start - 4]; mov esi, PATCH_IAT;    mov edx, WIN_IAT_SENDTO;        xor ecx, ecx; call patch_add

.Lcg_patch:
    xor r12d, r12d
    mov r13, qword ptr [rip + g_patch_count]
    mov r14, qword ptr [rip + g_code_buf]
    mov r15, qword ptr [rip + g_code_len]
.Lcg_p_loop:
    cmp r12, r13
    jae .Lcg_done
    mov rax, r12
    shl rax, PATCH_SHIFT
    add rax, qword ptr [rip + g_patches]
    mov ecx, dword ptr [rax + PATCH_OFF_CODE]
    mov edx, dword ptr [rax + PATCH_OFF_KIND]
    mov r8d, dword ptr [rax + PATCH_OFF_TARGET]

    cmp edx, PATCH_CALL_FN; je .Lcg_p_fn
    cmp edx, PATCH_RODATA;  je .Lcg_p_rodata
    cmp edx, PATCH_HELPER;  je .Lcg_p_helper
    cmp edx, PATCH_TRAP_MOD; je .Lcg_p_trap
    cmp edx, PATCH_EXTERN;  je .Lcg_p_extern
    cmp edx, PATCH_DATA;    je .Lcg_p_data
    cmp edx, PATCH_BSS;     je .Lcg_p_bss
    cmp edx, PATCH_IAT;     je .Lcg_p_iat
    jmp .Lcg_p_next
.Lcg_p_trap:
    lea r9, [rip + cg_mod_trap]
    mov eax, dword ptr [r9 + r8 * 4]
    dec eax
    jmp .Lcg_p_apply
.Lcg_p_fn:
    mov rax, r8; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_CODE_OFF]; jmp .Lcg_p_apply
.Lcg_p_rodata:
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lcg_p_next
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lcg_p_next
    lea rax, [r15 + r8]; jmp .Lcg_p_apply
.Lcg_p_helper:
    lea r9, [rip + g_helper_offs]
    mov rax, qword ptr [r9 + r8 * 8]; jmp .Lcg_p_apply
.Lcg_p_extern:
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lcg_p_next
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lcg_p_next
    mov edi, STDERR_FD
    lea rsi, [rip + .Lcg_ext_err]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .Lcg_ret
.Lcg_p_data:
    mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    test rax, rax
    jnz 1f
    mov eax, 1
1:  add rax, 0xFFF
    and rax, -0x1000
    add rax, r8
    jmp .Lcg_p_apply
.Lcg_p_bss:
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lcg_p_next
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je .Lcg_p_next
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    je .Lcg_p_data
    cmp qword ptr [rip + g_target], TARGET_UEFI
    je .Lcg_p_data
    # bss_off = align_up_4k(code_hdr_off + code_len + rodata_len) - code_hdr_off + r8
    mov edx, 176                            # ELF64 with 2 phdrs: 64 + 2*56 = 176
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    jne 1f
    mov edx, 0x2C0                          # Mach-O x86_64 with __DATA: code_off = 0x2C0
1:  mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    add rax, rdx
    add rax, 0xFFF
    and rax, -0x1000
    sub rax, rdx
    add rax, r8
    jmp .Lcg_p_apply
.Lcg_p_iat:
    # idata_rva - PE_TEXT_RVA = align_up(max(1, code_len+rodata_len), 0x1000) + data_vsize + slot*8
    mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    test rax, rax
    jnz 1f
    mov eax, 1
1:  add rax, 0xFFF
    and rax, -0x1000
    mov r9, qword ptr [rip + g_bss_size]
    add r9, 64 + 0xFFF
    and r9, -0x1000
    cmp r9, 0x1000
    jae 2f
    mov r9d, 0x1000
2:  add rax, r9
    shl r8, 3
    add rax, r8
.Lcg_p_apply:
    lea r9, [rcx + 4]
    sub rax, r9
    mov dword ptr [r14 + rcx], eax
.Lcg_p_next:
    inc r12
    jmp .Lcg_p_loop

.Lcg_done:
    xor eax, eax
    cmp qword ptr [rip + g_err_count], 0
    je .Lcg_ret
    mov rax, -1
.Lcg_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Function Prologue / Register Allocation / Epilogue
cg_emit_epilogue:
    push rbx
    cmp qword ptr [rip + cg_cur_fn_has_drop], 0
    je .Lepi_no_drop
    cmp qword ptr [rip + cg_has_frame], 0
    je .Lepi_no_drop
    push r12
    push r13
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov r12d, dword ptr [rax + FN_OFF_NVARS]
    cmp r12d, CG_MAX_VARS
    jbe 1f
    mov r12d, CG_MAX_VARS
1:  xor r13d, r13d
2:  cmp r13d, r12d
    jae 4f
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    mov eax, dword ptr [rcx + r13 * 4]
    test eax, VMETA_BYREF
    jnz 3f
    movzx eax, al
    cmp eax, TY_SB
    jb 3f
    cmp eax, TY_SLICE_BASE
    jae 3f
    mov edi, r13d
    call cg_get_var_loc
    mov esi, eax
    mov edi, 7                              # lea rdi, [rbp + slot]
    call cg_emit_lea_rbp
    mov edi, HELPER_VEC_FREE
    xor esi, esi
    call emit_call_helper
3:  inc r13d
    jmp 2b
4:  pop r13
    pop r12
.Lepi_no_drop:
    cmp qword ptr [rip + cg_has_frame], 0
    je .Lepi_chk_pad
    mov edi, 0xC9           # leave
    call emit_u8
    jmp .Lepi_pops
.Lepi_chk_pad:
    cmp qword ptr [rip + cg_pad_rsp], 0
    je .Lepi_pops
    # add rsp, 8 (48 83 C4 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC4; call emit_u8; mov edi, 0x08; call emit_u8
.Lepi_pops:
    # Pop callee-saved regs in reverse: r15(8), r14(7), r13(6), r12(5), rbx(4)
    mov ebx, 4
.Lepi_pop_loop:
    mov rax, qword ptr [rip + cg_used_callee_mask]
    bt rax, rbx
    jnc .Lepi_pop_next
    lea edi, [ebx + 4]
    call emit_pop_reg
.Lepi_pop_next:
    dec ebx
    jns .Lepi_pop_loop
    mov edi, 0xC3           # ret
    call emit_u8
    pop rbx
    ret

cg_emit_fn:
    mov qword ptr [rip + cg_str_cache_off], 0
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rip + cg_cur_fn_idx], rdi
    mov qword ptr [rip + cg_cur_seq_off], -1

    mov r12, rdi
    shl r12, FN_SHIFT
    add r12, qword ptr [rip + g_fns]

    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + cg_cur_vmeta], rdx
    call cg_facts_reset
    mov edi, dword ptr [r12 + FN_OFF_DEF_TOK]
    call cg_set_loc_tok
    mov eax, dword ptr [rip + cg_trap_loc]
    mov dword ptr [rip + cg_fn_loc], eax

    # Align function entry to 16 bytes with NOPs for optimal Zen/Intel I-cache fetch
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    # Select register pool based on is_leaf, nparams, and tre_kind
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    movzx r14d, byte ptr [r12 + FN_OFF_IS_LEAF]
    movzx r15d, byte ptr [r12 + FN_OFF_TRE_KIND]

    # If pure binary recursive (tre_kind == 3), emit parallel fork-join wrapper + step_fn,
    # then emit fast sequential additive-TRE body (`tre_kind = 2`) at cg_cur_seq_off
    cmp r15d, 3
    jne .Lcf_not_par_binrec
    mov rdi, r12
    call cg_emit_par_binrec_wrapper         # sets cg_cur_seq_off to aligned f_seq entry
    mov r15d, 2                             # f_seq runs as additive TRE
.Lcf_not_par_binrec:
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_PAR_SLICE_DC
    jz .Lcf_not_par_sdc
    mov rdi, r12
    call cg_emit_par_slice_dc_wrapper       # emits parallel entry + part_fn + sets cg_cur_seq_off
.Lcf_not_par_sdc:

    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov qword ptr [rip + cg_cur_fn_node], rax
    mov qword ptr [rip + cg_tail_void_stmt], -1
    mov qword ptr [rip + cg_par_acc_id], -1
    mov qword ptr [rip + cg_void_sw_done], 0
    mov qword ptr [rip + cg_sdc_stop_stmt], -1

    mov eax, dword ptr [r12 + FN_OFF_NPARAMS]
    mov qword ptr [rip + cg_cur_nparams], rax
    mov qword ptr [rip + cg_cur_tre_kind], r15
    mov qword ptr [rip + cg_tre_acc], TRE_ACC_REG
    mov qword ptr [rip + cg_inl_ret], 0
    mov qword ptr [rip + cg_tre_add_ret], 0
    cmp r15d, 2
    jne 1f
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_tre_shape
    mov qword ptr [rip + cg_tre_add_ret], rax
1:
    mov qword ptr [rip + cg_used_callee_mask], 0
    mov qword ptr [rip + cg_has_frame], 0
    mov qword ptr [rip + cg_cur_fn_has_drop], 0
    mov qword ptr [rip + cg_pad_rsp], 0

    # Detect owned local Vec<T>/StringBuilder vars: require auto-drop + non-leaf allocation
    mov r8, qword ptr [rip + cg_cur_vmeta]
    xor eax, eax
.Lcf_drop_scan:
    cmp eax, r13d
    jae .Lcf_drop_done
    cmp eax, CG_MAX_VARS
    jae .Lcf_drop_done
    mov ecx, dword ptr [r8 + rax * 4]
    test ecx, VMETA_BYREF
    jnz .Lcf_drop_next
    movzx ecx, cl
    cmp ecx, TY_SB
    jb .Lcf_drop_next
    cmp ecx, TY_SLICE_BASE
    jae .Lcf_drop_next
    mov qword ptr [rip + cg_cur_fn_has_drop], 1
    xor r14d, r14d
    jmp .Lcf_drop_done
.Lcf_drop_next:
    inc eax
    jmp .Lcf_drop_scan
.Lcf_drop_done:

    # Choose pool pointer (rbx) and max hardware reg count (ecx)
    # For non-leaf non-TRE functions, also allocate variables not live across calls into caller-saved regs!
    xor edx, edx                            # max caller-saved regs for non-leaf (0 unless enabled)
    test r14d, r14d
    jz .Lcf_pool_nonleaf
    # Count incoming ABI registers (slices occupy 2 regs, sret occupies 1); if > 4, r8/r9 carry params
    mov r8, qword ptr [rip + cg_cur_fn_node]
    mov r8, qword ptr [r8 + NODE_OFF_A]
    xor eax, eax
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lcf_leaf_pabi
    mov eax, 1
.Lcf_leaf_pabi:
    cmp r8, -1; je .Lcf_leaf_pabi_done
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    inc eax
    movzx ecx, byte ptr [r8 + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    inc eax
1:  movsxd r8, dword ptr [r8 + NODE_OFF_NEXT]
    jmp .Lcf_leaf_pabi
.Lcf_leaf_pabi_done:
    cmp eax, 4
    ja .Lcf_pool_leaf_hi
    lea rbx, [rip + .Lpool_leaf9]
    mov ecx, 9
    jmp .Lcf_alloc_vars
.Lcf_pool_leaf_hi:
    lea rbx, [rip + .Lpool_leaf9_hi]
    mov ecx, 9
    jmp .Lcf_alloc_vars
.Lcf_pool_nonleaf:
    lea rbx, [rip + .Lpool_nonleaf5]
    mov ecx, 5
    cmp r15d, 2             # additive TRE reserves r15 (slot 4) for acc
    jne .Lcf_nl_cl
    mov ecx, 4
    or qword ptr [rip + cg_used_callee_mask], 16 # bit 4 = r15
    jmp .Lcf_alloc_vars
.Lcf_nl_cl:
    test r15d, r15d
    jnz .Lcf_alloc_vars
    # Analyze which variables in this non-leaf function are live across calls
    push rbx
    push rcx
    lea rdi, [rip + cg_var_call_live]
    mov esi, CG_MAX_VARS
    call mem_zero
    # Count incoming ABI param regs (slices take 2, sret takes 1) and mark all param slots call-live
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rax, qword ptr [rax + NODE_OFF_A]
    xor ebx, ebx                            # abi_param_regs
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lcf_pabi
    push rax
    xor edi, edi
    call cg_mark_var_cl
    pop rax
    mov ebx, 1
.Lcf_pabi:
    cmp rax, -1; je .Lcf_pabi_done
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_mark_var_cl
    inc ebx
    pop rax
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    inc ebx
1:  movsxd rax, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcf_pabi
.Lcf_pabi_done:
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    xor esi, esi
    call cg_walk_call_live
    mov edx, 4                              # r10, r11, r8, r9 available when abi_params <= 4
    cmp ebx, 4
    jbe 2f
    mov edx, 2                              # only r10, r11 when r8/r9 carry incoming params
2:  pop rcx
    pop rbx

.Lcf_alloc_vars:
    # Mark every referenced variable and accumulate loop-depth weights; dead 0-read vars get 0 regs/stack
    push rbx; push rcx; push rdx
    lea rdi, [rip + cg_var_read]
    mov esi, CG_MAX_VARS
    call mem_zero
    lea rdi, [rip + cg_var_addr]
    mov esi, CG_MAX_VARS
    call mem_zero
    lea rdi, [rip + cg_var_init]
    mov esi, CG_MAX_VARS * 8
    call mem_zero
    lea rdi, [rip + cg_var_is_param]
    mov esi, CG_MAX_VARS
    call mem_zero
    lea rdi, [rip + cg_var_weight]
    mov esi, CG_MAX_VARS * 4
    call mem_zero
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rbx, qword ptr [rax + NODE_OFF_A]
    lea rcx, [rip + cg_var_read]
    lea r8,  [rip + cg_var_is_param]
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz 9f
    mov byte ptr [rcx], 1
    mov byte ptr [r8], 1
9:  # Keep params forced-live only for TRE / parallel-slice-DC functions; normal functions drop dead params
    xor r9d, r9d
    test r15d, r15d; jnz 10f
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_PAR_SLICE_DC; jz 1f
10: mov r9d, 1
1:  cmp rbx, -1; je 2f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rbx + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 3f
    mov byte ptr [r8 + rax], 1
    test r9d, r9d; jz 11f
    mov byte ptr [rcx + rax], 1
11: movzx edx, byte ptr [rbx + NODE_OFF_TYPE]
    cmp edx, TY_SLICE_BASE; jb 3f
    cmp edx, TY_ARRAY_BASE; jae 3f
    inc eax; cmp eax, CG_MAX_VARS; jae 3f
    mov byte ptr [r8 + rax], 1
    test r9d, r9d; jz 3f
    mov byte ptr [rcx + rax], 1
3:  movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    mov esi, 1
    call cg_mark_var_reads
    pop rdx; pop rcx; pop rbx

    # Pass 1: assign fixed arrays to stack, dead vars to -0x1000000, collect live scalars in cg_var_order
    push rdx                                # [rsp + 8] = max_caller (non-leaf caller-saved quota)
    push 0                                  # [rsp + 0] = next caller-saved reg index
    xor r8d, r8d                            # var_id
    xor r9d, r9d                            # spill_bytes
    xor r11d, r11d                          # live_cnt
    lea r10, [rip + cg_var_loc]
    mov esi, dword ptr [r12 + FN_OFF_VMETA]
    shl rsi, 2
    add rsi, qword ptr [rip + g_var_meta]
    mov qword ptr [rip + cg_cur_vmeta], rsi
.Lcf_av_scan:
    cmp r8d, r13d; jae .Lcf_av_sort
    cmp r8d, CG_MAX_VARS; jae .Lcf_av_sort
    mov eax, dword ptr [rsi + r8 * 4]
    movzx edx, al
    cmp edx, TY_SB; jb .Lcf_av_sc_chk
    cmp edx, TY_SLICE_BASE; jb .Lcf_av_agg_chk
    cmp edx, TY_ARRAY_BASE; jb .Lcf_av_sc_chk
    cmp edx, TY_ARRAY_BASE + 16; jae .Lcf_av_agg_chk
    and edx, 15
    lea rdi, [rip + g_ty_size]
    movzx edx, byte ptr [rdi + rdx]
    shr eax, 16
    imul eax, edx
    add eax, 7
    and eax, -8
    add r9d, eax
    mov eax, r9d
    neg eax
    mov dword ptr [r10 + r8 * 4], eax
    jmp .Lcf_av_sc_next
.Lcf_av_agg_chk:
    push rcx
    mov edi, eax
    call ty_agg_size
    pop rcx
    test eax, eax
    jz .Lcf_av_sc_chk
    add r9d, eax
    mov eax, r9d
    neg eax
    mov dword ptr [r10 + r8 * 4], eax
    jmp .Lcf_av_sc_next
.Lcf_av_sc_chk:
    lea rdi, [rip + cg_var_addr]
    cmp byte ptr [rdi + r8], 0
    je 3f
    add r9d, 8
    mov eax, r9d
    neg eax
    mov dword ptr [r10 + r8 * 4], eax
    jmp .Lcf_av_sc_next
3:  lea rdi, [rip + cg_var_read]
    cmp byte ptr [rdi + r8], 0
    jne 4f
    mov dword ptr [r10 + r8 * 4], -0x1000000
    jmp .Lcf_av_sc_next
4:  lea rdi, [rip + cg_var_order]
    mov word ptr [rdi + r11 * 2], r8w
    inc r11d
.Lcf_av_sc_next:
    inc r8d
    jmp .Lcf_av_scan

.Lcf_av_sort:
    # Stable insertion-sort cg_var_order[0..r11d-1] by cg_var_weight[v] descending (normal fns)
    test r15d, r15d; jnz .Lcf_av_assign
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_PAR_SLICE_DC; jnz .Lcf_av_assign
    cmp r11d, 2; jb .Lcf_av_assign
    lea rdi, [rip + cg_var_order]
    lea rsi, [rip + cg_var_weight]
    mov r8d, 1                              # i = 1
.Lcf_is_out:
    cmp r8d, r11d; jae .Lcf_av_assign
    movzx eax, word ptr [rdi + r8 * 2]      # key_var
    mov edx, dword ptr [rsi + rax * 4]      # key_w
    push r8
.Lcf_is_in:
    test r8d, r8d; jz .Lcf_is_ins
    movzx r10d, word ptr [rdi + r8 * 2 - 2] # prev_var
    cmp dword ptr [rsi + r10 * 4], edx
    jae .Lcf_is_ins                         # stable: stop when prev_w >= key_w
    mov word ptr [rdi + r8 * 2], r10w
    dec r8d
    jmp .Lcf_is_in
.Lcf_is_ins:
    mov word ptr [rdi + r8 * 2], ax
    pop r8
    inc r8d
    jmp .Lcf_is_out

.Lcf_av_assign:
    # Pass 2: assign hottest live scalars first to hardware registers
    # For .Lpool_leaf9_hi (abi_params > 4), give locals r8/r9 (slots 7..8) first so the 7
    # param-safe slots (0..6: r10,r11,rbx,r12..r15) stay available for hot slice/scalar params
    push 0                                  # [rsp + 8] = leaf_hi local-only count (0..2)
    push r11                                # [rsp + 0] = live_cnt, +16 = caller_idx, +24 = max_caller
    xor r11d, r11d                          # next primary pool reg index
    xor esi, esi                            # order_idx k = 0..live_cnt-1
    lea r10, [rip + cg_var_loc]
.Lcf_av_loop:
    cmp rsi, qword ptr [rsp + 0]
    jae .Lcf_av_done2
    lea rdi, [rip + cg_var_order]
    movzx r8d, word ptr [rdi + rsi * 2]     # var_id
    # Non-leaf caller-saved fast path: if var is NOT live across any call (0 or 2), assign r10/r11/r8/r9!
    mov rax, qword ptr [rsp + 24]           # max_caller
    test eax, eax
    jz .Lcf_av_primary
    lea rdi, [rip + cg_var_call_live]
    cmp byte ptr [rdi + r8], 1
    je .Lcf_av_primary
    mov rdx, qword ptr [rsp + 16]           # caller_idx
    cmp edx, eax
    jae .Lcf_av_primary
    lea rdi, [rip + .Lpool_caller4]
    movzx eax, byte ptr [rdi + rdx]
    inc qword ptr [rsp + 16]
    mov dword ptr [r10 + r8 * 4], eax
    jmp .Lcf_av_next
.Lcf_av_primary:
    lea rdi, [rip + .Lpool_leaf9_hi]
    cmp rbx, rdi; jne .Lcf_av_norm
    lea rdi, [rip + cg_var_is_param]
    cmp byte ptr [rdi + r8], 0; jne .Lcf_av_hi_param
    mov rax, qword ptr [rsp + 8]            # leaf_hi local-only count (0 -> r8(2), 1 -> r9(3))
    cmp eax, 2; jae .Lcf_av_hi_param
    inc qword ptr [rsp + 8]
    add eax, 2                              # reg_id 2 (r8) or 3 (r9), caller-saved
    mov dword ptr [r10 + r8 * 4], eax
    jmp .Lcf_av_next
.Lcf_av_hi_param:
    cmp r11d, 7; jae .Lcf_av_spill          # param-safe slots 0..6 only
    jmp 5f
.Lcf_av_norm:
    cmp r11d, ecx
    jae .Lcf_av_spill
5:  movzx eax, byte ptr [rbx + r11]
    inc r11d
    mov dword ptr [r10 + r8 * 4], eax
    cmp eax, 4
    jb .Lcf_av_next
    sub eax, 4
    mov rdx, 1
    push rcx
    mov ecx, eax
    shl rdx, cl
    pop rcx
    or qword ptr [rip + cg_used_callee_mask], rdx
    jmp .Lcf_av_next
.Lcf_av_spill:
    add r9d, 8
    mov eax, r9d
    neg eax
    mov dword ptr [r10 + r8 * 4], eax
.Lcf_av_next:
    inc esi
    jmp .Lcf_av_loop

.Lcf_av_done2:
    add rsp, 16
.Lcf_av_done:
    add rsp, 16
    # Shrink-wrap early base-case exit for non-leaf functions (eliminates pushes on base calls)
    mov qword ptr [rip + cg_sw_done], 0
    test r14d, r14d
    jnz .Lcf_do_pushes
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jnz .Lcf_do_pushes
    cmp qword ptr [rip + cg_cur_nparams], 1
    jb .Lcf_do_pushes
    push r9
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    push rdi
    call cg_try_emit_shrinkwrap
    pop rdi
    cmp r13d, 1
    jne 1f
    call cg_inl_check
1:  cmp qword ptr [rip + cg_sw_done], 0
    jne 2f
    test r15d, r15d
    jnz 2f
    mov rdi, r12
    call cg_try_emit_void_sw
2:  pop r9

.Lcf_do_pushes:
    # Count pushed callee-saved regs (r10d)
    xor r10d, r10d
    xor ebx, ebx
.Lcf_push_loop:
    cmp ebx, 5
    jae .Lcf_after_pushes
    mov rax, qword ptr [rip + cg_used_callee_mask]
    bt rax, rbx
    jnc .Lcf_push_next
    push r9
    push r10
    lea edi, [ebx + 4]
    call emit_push_reg
    pop r10
    pop r9
    inc r10d
.Lcf_push_next:
    inc ebx
    jmp .Lcf_push_loop

.Lcf_after_pushes:
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_STR_INDEX
    jz .Lcf_frame
    cmp qword ptr [rip + g_recv_used], 0
    jne .Lcf_frame
    add r9d, 16
    mov eax, r9d
    neg eax
    mov dword ptr [rip + cg_str_cache_off], eax
.Lcf_frame:
    # Emit stack frame only if spill_bytes (r9d) > 0
    test r9d, r9d
    jz .Lcf_no_frame
    mov qword ptr [rip + cg_has_frame], 1
    # push rbp (55); mov rbp, rsp (48 89 E5)
    push r9
    push r10
    mov edi, 0x55; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE5; call emit_u8
    pop r10
    pop r9
    inc r10d                # include push rbp in push count
    # Align sub rsp so rsp % 16 == 0 (call pushed 8, so odd pushes => already aligned)
    add r9d, 15
    and r9d, -16
    test r10d, 1
    jnz .Lcf_sub_emit
    add r9d, 8
.Lcf_sub_emit:
    mov qword ptr [rip + cg_frame_bytes], r9
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne .Lcf_sub_direct
    cmp r9d, 4096
    jb .Lcf_sub_direct
    # Windows x64 stack guard probe (touch every 4096-byte page)
    mov edi, 0xB8; call emit_u8; mov edi, r9d; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8
    mov edi, 0xEC; call emit_u8; mov edi, 4096; call emit_u32
    mov edi, 0xF6; call emit_u8; mov edi, 0x04; call emit_u8
    mov edi, 0x24; call emit_u8; xor edi, edi;  call emit_u8
    mov edi, 0x2D; call emit_u8; mov edi, 4096; call emit_u32
    mov edi, 0x3D; call emit_u8; mov edi, 4096; call emit_u32
    mov edi, 0x73; call emit_u8; mov edi, 0xE9; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x29; call emit_u8
    mov edi, 0xC4; call emit_u8
    jmp .Lcf_params
.Lcf_sub_direct:
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xEC; call emit_u8
    mov edi, r9d;  call emit_u32
    jmp .Lcf_params

.Lcf_no_frame:
    # If non-leaf and even number of pushes (rsp % 16 == 8), align stack with sub rsp, 8
    test r14d, r14d
    jnz .Lcf_params
    test r10d, 1
    jnz .Lcf_params
    mov qword ptr [rip + cg_pad_rsp], 1
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xEC; call emit_u8; mov edi, 0x08; call emit_u8

.Lcf_params:
    cmp dword ptr [rip + cg_str_cache_off], 0
    je .Lcf_copy_params
    mov edi, 0x48; call emit_u8
    mov edi, 0xC7; call emit_u8
    mov edi, 0x85; call emit_u8
    mov edi, dword ptr [rip + cg_str_cache_off]; call emit_u32
    xor edi, edi; call emit_u32             # mov qword [rbp + cache_off], 0
.Lcf_copy_params:
    # Copy incoming SysV ABI params (rdi, rsi, rdx, rcx, r8, r9) into their variables;
    # a slice parameter arrives as (pointer, length) in two consecutive registers
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r13, rax                            # NODE_FN ptr
    mov r14, qword ptr [r13 + NODE_OFF_A]   # param node idx
    xor ebx, ebx                            # int ABI register index 0..5
    xor r15d, r15d                          # xmm ABI register index 0..7 (for export "C")
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lcf_ploop
    xor edi, edi
    xor esi, esi
    call cg_copy_abi_param
    mov ebx, 1

.Lcf_ploop:
    cmp r14, -1
    je .Lcf_tre_init
    mov rax, r14
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    push rax
    # export "C" receives f32/f64 parameters in xmm0..xmm7 per System V ABI
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXPORT_C
    jz .Lcf_ploop_int
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_F32; je .Lcf_ploop_xmm
    cmp ecx, TY_F64; jne .Lcf_ploop_int
.Lcf_ploop_xmm:
    cmp r15d, 8; jae .Lcf_pnext
    # movq rax, xmm<r15d> (66 48 0F 7E <0xC0 | (r15d<<3)>)
    mov edi, 0x66; call emit_u8; mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x7E; call emit_u8
    mov edi, r15d; shl edi, 3; or edi, 0xC0; call emit_u8
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_store_var_rax
    inc r15d
    jmp .Lcf_pnext
.Lcf_ploop_int:
    cmp ebx, 6
    jae .Lcf_pnext
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, ebx
    call cg_copy_abi_param
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE
    jb .Lcf_pnext
    cmp ecx, TY_ARRAY_BASE
    jae .Lcf_pnext
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    mov esi, ebx
    call cg_copy_abi_param
    inc ebx
.Lcf_pnext:
    pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcf_ploop

.Lcf_tre_init:
    # Zero-initialize owned local Vec<T>/StringBuilder {ptr, len, cap} slots so early returns are safe
    cmp qword ptr [rip + cg_cur_fn_has_drop], 0
    je .Lcf_zvec_done
    mov edi, 0x31; call emit_u8             # xor eax, eax
    mov edi, 0xC0; call emit_u8
    mov r14d, dword ptr [r12 + FN_OFF_NVARS]
    cmp r14d, CG_MAX_VARS
    jbe 1f
    mov r14d, CG_MAX_VARS
1:  xor ebx, ebx
2:  cmp ebx, r14d
    jae .Lcf_zvec_done
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    mov eax, dword ptr [rcx + rbx * 4]
    test eax, VMETA_BYREF
    jnz 3f
    movzx eax, al
    cmp eax, TY_SB
    jb 3f
    cmp eax, TY_SLICE_BASE
    jae 3f
    mov edi, ebx
    call cg_get_var_loc
    mov r15d, eax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r15d; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r15d + 8]; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r15d + 16]; call emit_u32
3:  inc ebx
    jmp 2b
.Lcf_zvec_done:
    # If additive TRE: zero accumulator r15 (xor r15d, r15d)
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne .Lcf_tre_label
    mov edi, TRE_ACC_REG
    xor esi, esi
    call emit_mov_reg_imm64

.Lcf_tre_label:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_fn_tre_top], rax

    # Detect void self-tail-call at end of frameless void non-TRE functions (e.g. quickSort)
    cmp qword ptr [rip + cg_has_frame], 0
    jne 10f
    cmp qword ptr [rip + cg_cur_tre_kind], 0
    jne 10f
    cmp qword ptr [rip + cg_sw_done], 0
    jne 10f
    mov rdi, r12
    call cg_find_void_tail_stmt
    mov qword ptr [rip + cg_tail_void_stmt], rax
10:

    # Emit function body. A tail-recursive body that starts with `if (c) { return ...; }`
    # loops back past that test when c is false, so each iteration tests c once.
    mov qword ptr [rip + cg_tre_rot_off], -1
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    mov rax, qword ptr [rip + cg_cur_tre_kind]
    or rax, qword ptr [rip + cg_sw_done]
    jz .Lcf_body
    cmp rdi, -1
    je .Lcf_body
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rdi + NODE_OFF_A]   # first statement
    cmp rbx, -1
    je .Lcf_body_reload
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IF
    jne .Lcf_body_reload
    cmp qword ptr [rax + NODE_OFF_C], -1
    jne .Lcf_body_reload
    push rax
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_block_exits
    pop rcx
    pop rcx
    test eax, eax
    jz .Lcf_body_reload
    mov rax, qword ptr [rcx + NODE_OFF_A]
    mov qword ptr [rip + cg_tre_rot_cond], rax
    cmp qword ptr [rip + cg_sw_done], 0
    je 1f
    # c was already found false before the prologue: the loop starts right here, and the if's
    # body goes after the first loop-back test
    mov rax, qword ptr [rcx + NODE_OFF_B]
    mov qword ptr [rip + cg_tre_rot_blk], rax
    mov qword ptr [rip + cg_tre_rot_then], -1
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    mov esi, 1
    call cg_fact_cond
    cmp qword ptr [rip + cg_cur_tre_kind], 0
    je 2f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_tre_rot_off], rax
    jmp 2f
1:  mov rdi, rbx
    call cg_emit_stmt
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_tre_rot_off], rax
    mov rax, qword ptr [rip + cg_if_then_off]
    mov qword ptr [rip + cg_tre_rot_then], rax
2:    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_stmts
    jmp .Lcf_body_done
.Lcf_body_reload:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
.Lcf_body:
    cmp qword ptr [rip + cg_void_sw_done], 0
    je .Lcf_body_plain
    cmp rdi, -1; je .Lcf_body_plain
    # Base-case `if (a cmp b) return;` was already checked before prologue: skip stmt 0!
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]
    cmp rbx, -1; je .Lcf_body_plain
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_fn_tre_top], rax
    call cg_emit_stmts
    jmp .Lcf_body_done
.Lcf_body_plain:
    call cg_emit_block
.Lcf_body_done:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call cg_block_exits
    test eax, eax
    jnz .Lcf_no_fall

    # Implicit fall-through return 0 (+ acc if additive TRE)
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne .Lcf_fall_zero
    mov edi, 0x8B
    mov esi, TRE_ACC_REG
    xor edx, edx
    call emit_rex_op_rm
    jmp .Lcf_fall_epi
.Lcf_fall_zero:
    mov edi, 0x31; call emit_u8
    mov edi, 0xC0; call emit_u8
.Lcf_fall_epi:
    call cg_emit_epilogue
.Lcf_no_fall:
    call cg_flush_traps

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Block & Statement Codegen
# Blocks keep the facts learned inside them: each construct that branches undoes its own
cg_emit_block:
    cmp rdi, -1
    je 1f
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
    jmp cg_emit_stmts
1:  ret

# cg_same_step_assign(rdi=stmt1_idx, rsi=stmt2_idx) -> eax=1 if both are identical `v = v +/- imm`
cg_same_step_assign:
    cmp rdi, -1; je 9f
    cmp rsi, -1; je 9f
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, rsi; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne 9f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_ASSIGN; jne 9f
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp edx, dword ptr [rcx + NODE_OFF_SYM]; jne 9f
    mov r8, qword ptr [rax + NODE_OFF_A]
    mov r9, qword ptr [rcx + NODE_OFF_A]
    cmp r8, -1; je 9f
    cmp r9, -1; je 9f
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne 9f
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne 9f
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne 9f
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne 9f
    mov eax, dword ptr [r8 + NODE_OFF_EXTRA]
    cmp eax, dword ptr [r9 + NODE_OFF_EXTRA]; jne 9f
    cmp eax, TOK_PLUS; je 1f
    cmp eax, TOK_MINUS; jne 9f
1:  mov r10, qword ptr [r8 + NODE_OFF_A]
    mov r11, qword ptr [r9 + NODE_OFF_A]
    cmp r10, -1; je 9f
    cmp r11, -1; je 9f
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [r10 + NODE_OFF_SYM], edx; jne 9f
    cmp dword ptr [r11 + NODE_OFF_SYM], edx; jne 9f
    mov r10, qword ptr [r8 + NODE_OFF_B]
    mov r11, qword ptr [r9 + NODE_OFF_B]
    cmp r10, -1; je 9f
    cmp r11, -1; je 9f
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne 9f
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne 9f
    mov rax, qword ptr [r10 + NODE_OFF_A]
    cmp rax, qword ptr [r11 + NODE_OFF_A]; jne 9f
    mov eax, 1
    ret
9:  xor eax, eax
    ret

# cg_emit_stmts(rdi=first statement idx): a statement list linked by NODE_OFF_NEXT
cg_emit_stmts:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
.Lcb_loop:
    cmp rbx, -1
    je .Lcb_ret
    cmp rbx, qword ptr [rip + cg_sdc_stop_stmt]
    je .Lcb_ret
    # Fuse `v += c; while (cond) { v += c; }` into a single-branch do-while loop
    mov r12, rbx; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_ASSIGN
    jne .Lcb_single
    movsxd r13, dword ptr [r12 + NODE_OFF_NEXT]
    cmp r13, -1; je .Lcb_single
    mov r14, r13; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_WHILE
    jne .Lcb_single
    mov rax, qword ptr [r14 + NODE_OFF_B]
    cmp rax, -1; je .Lcb_single
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [rax + NODE_OFF_A]   # first stmt of while body
    cmp rsi, -1; je .Lcb_single
    mov rcx, rsi; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1
    jne .Lcb_single
    mov rdi, rbx
    call cg_same_step_assign
    test eax, eax
    jz .Lcb_single
    # Emit fused `do { rbx; } while (r14.cond);` — 1 copy of step, 1 branch PC, full bounds checks!
    mov rdi, r14
    call cg_loop_enter
    push rax                                # save cg_loop_enter token
    call cg_align_loop
    mov r12, qword ptr [rip + g_code_len]   # do-while loop top
    push qword ptr [rip + cg_bchk_n]
    push qword ptr [rip + cg_fact_n]
    mov rdi, rbx
    call cg_emit_stmt
    pop rdi
    call cg_fact_undo
    pop rdi
    call cg_bchk_undo
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov rsi, r12
    call cg_emit_branch_back_if_true
    pop rsi
    mov rdi, r14
    call cg_loop_leave
    movsxd rbx, dword ptr [r14 + NODE_OFF_NEXT]
    jmp .Lcb_loop
.Lcb_single:
    mov qword ptr [rip + cg_list_stmt], r12
    mov rdi, rbx
    call cg_emit_stmt
    mov qword ptr [rip + cg_list_stmt], 0
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcb_loop
.Lcb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_emit_branch_if_false(rdi=cond_node_idx) -> rax = jcc rel32 patch offset
# Fuses comparisons (and 1-cycle `x % 2 == 0` / `!= 0`) directly into conditional jumps
cg_emit_branch_if_false:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    cmp rdi, -1
    je .Lbif_fallback

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_BINARY
    jne .Lbif_fallback

    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_EQ;  jb .Lbif_fallback
    cmp ebx, TOK_GE;  ja .Lbif_fallback
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_F32; je .Lbif_fallback
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_F64; je .Lbif_fallback
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_NULL; je .Lbif_fallback
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; je .Lbif_fallback

    # Special 1-cycle fast path: `(expr % 2) == 0` or `(expr % 2) != 0`, and `== 1` / `!= 1`
    # when expr >= 0
    cmp ebx, TOK_EQ;  je .Lbif_chk_mod2
    cmp ebx, TOK_NEQ; jne .Lbif_cmp
.Lbif_chk_mod2:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov r14, qword ptr [r12 + NODE_OFF_B]
    cmp r13, -1; je .Lbif_cmp
    cmp r14, -1; je .Lbif_cmp
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INT
    jne .Lbif_cmp
    cmp qword ptr [r14 + NODE_OFF_A], 1
    ja .Lbif_cmp
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY
    jne .Lbif_cmp
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_PERCENT
    jne .Lbif_cmp
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1; je .Lbif_cmp
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lbif_cmp
    cmp qword ptr [rax + NODE_OFF_A], 2
    jne .Lbif_cmp
    cmp qword ptr [r14 + NODE_OFF_A], 0
    je 1f
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_expr_range
    test rax, rax
    js .Lbif_cmp
    xor ebx, TOK_EQ ^ TOK_NEQ               # x % 2 == 1 is x % 2 != 0
1:
    # Emit inner expr -> test al, 1 (A8 01) -> jnz (for == 0) / jz (for != 0)
    # Direct register fast path if inner expr is a reg-allocated NODE_IDENT
    mov rax, qword ptr [r13 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_m2_eval
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lbif_m2_eval
    # test reg_b, 1 (REX(0x40|hi) F6 (0xC0|r3) 01 - 4 bytes, zero mov to rax)
    push rax
    lea rcx, [rip + .Lreg_hi]; movzx edi, byte ptr [rcx + rax]; or edi, 0x40; call emit_u8
    mov edi, 0xF6; call emit_u8
    pop rax
    lea rcx, [rip + .Lreg_r3]; movzx edi, byte ptr [rcx + rax]; or edi, 0xC0; call emit_u8
    mov edi, 0x01; call emit_u8
    jmp .Lbif_m2_jcc
.Lbif_m2_eval:
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0xA8; call emit_u8
    mov edi, 0x01; call emit_u8
.Lbif_m2_jcc:
    mov edi, 0x0F; call emit_u8
    cmp ebx, TOK_EQ
    jne .Lbif_m2_neq
    mov edi, 0x85; jmp .Lbif_emit_jcc_end   # jnz
.Lbif_m2_neq:
    mov edi, 0x84; jmp .Lbif_emit_jcc_end   # jz

.Lbif_cmp:
    # Emit fused `cmp lhs, rhs` without stack push/pop when rhs is simple
    mov r13, qword ptr [r12 + NODE_OFF_A]   # lhs idx
    mov r14, qword ptr [r12 + NODE_OFF_B]   # rhs idx
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]

    # Case A: rhs is NODE_INT / NODE_BOOL fitting imm32
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    je .Lbif_rhs_imm
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BOOL
    jne .Lbif_chk_rhs_reg
.Lbif_rhs_imm:
    mov r14, qword ptr [rax + NODE_OFF_A]   # callee-saved imm
    movsxd rdx, r14d
    cmp rdx, r14
    jne .Lbif_rhs_complex

    # Fast direct reg-vs-imm compare when lhs is a reg-allocated NODE_IDENT
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_imm_eval_lhs
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lbif_imm_eval_lhs
    # Direct cmp/test on hardware register `eax` (zero mov to rax)
    test r14, r14
    jnz .Lbif_reg_cmp_nz
    # test reg, reg (85 /r with reg=rm=r3, REX = 0x48 | (hi<<2) | hi)
    push rax
    lea rcx, [rip + .Lreg_hi]; movzx edx, byte ptr [rcx + rax]
    mov edi, edx; shl edi, 2; or edi, edx; or edi, 0x48; call emit_u8
    mov edi, 0x85; call emit_u8
    pop rax
    lea rcx, [rip + .Lreg_r3]; movzx edx, byte ptr [rcx + rax]
    mov edi, edx; shl edi, 3; or edi, edx; or edi, 0xC0; call emit_u8
    jmp .Lbif_jcc_op
.Lbif_reg_cmp_nz:
    movsx rdx, r14b
    cmp rdx, r14
    jne .Lbif_reg_cmp32
    mov edi, 0x83; mov esi, eax; mov edx, 7; call emit_rex_op_rm
    mov edi, r14d; call emit_u8
    jmp .Lbif_jcc_op
.Lbif_reg_cmp32:
    mov edi, 0x81; mov esi, eax; mov edx, 7; call emit_rex_op_rm
    mov edi, r14d; call emit_u32
    jmp .Lbif_jcc_op

.Lbif_imm_eval_lhs:
    # Fast path: `comp[idx_reg] == imm8` / `!= imm8` on 1-byte u8[]/bool[] slice
    cmp ebx, TOK_EQ;  je .Lbif_chk_s1
    cmp ebx, TOK_NEQ; jne .Lbif_imm_eval_plain
.Lbif_chk_s1:
    cmp r14, 0;   jl .Lbif_imm_eval_plain
    cmp r14, 255; jg .Lbif_imm_eval_plain
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX; jne .Lbif_imm_eval_plain
    push rax
    mov rdi, rax
    call cg_try_slice1_info
    pop r9
    test eax, eax; jz .Lbif_imm_eval_plain
    cmp r8d, TY_U8;   je 1f
    cmp r8d, TY_BOOL; jne .Lbif_imm_eval_plain
1:  mov r10, qword ptr [r9 + NODE_OFF_A]
    cmp r10, -1; je .Lbif_imm_eval_plain
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lbif_imm_eval_plain
    push rcx; push rdx; push r9; push r10
    mov edi, dword ptr [r10 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r10; pop r9; pop rdx; pop rcx
    cmp eax, 0; jl .Lbif_imm_eval_plain
    push rcx; push rdx; push rax; push r9; push r10
    mov rdi, r9; call cg_set_loc
    pop r10; pop r9
    mov edi, dword ptr [rsp]
    mov esi, dword ptr [rsp + 8]
    mov edx, dword ptr [r10 + NODE_OFF_SYM]
    mov ecx, dword ptr [r9 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    pop rcx; add rsp, 8; pop rdx
    lea r8, [rip + .Lreg_hw]
    movzx edx, byte ptr [r8 + rdx]          # ptr_hw
    movzx ecx, byte ptr [r8 + rcx]          # idx_hw
    mov edi, 1                              # cmp byte [ptr+idx], imm8
    mov esi, r14d
    call emit_sib1_op
    jmp .Lbif_jcc_op
.Lbif_imm_eval_plain:
    mov rdi, r13
    call cg_emit_expr
    test r14, r14
    jnz .Lbif_cmp_imm_nz
    # test rax, rax (48 85 C0) - 3 bytes
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lbif_jcc_op
.Lbif_cmp_imm_nz:
    movsx rdx, r14b
    cmp rdx, r14
    jne .Lbif_cmp_imm32
    # cmp rax, imm8 (48 83 F8 <imm8>)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xF8; call emit_u8
    mov edi, r14d; call emit_u8
    jmp .Lbif_jcc_op
.Lbif_cmp_imm32:
    # cmp rax, imm32 (48 3D <imm32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x3D; call emit_u8
    mov edi, r14d; call emit_u32
    jmp .Lbif_jcc_op

.Lbif_chk_rhs_reg:
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_rhs_complex
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lbif_rhs_complex
    push rax                # r_rhs
    # Fast path 1: direct reg-vs-reg `cmp r_lhs, r_rhs` (zero mov to rax)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_chk_lhs_idx
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lbif_rr_eval
    pop rsi
    mov edi, eax
    call emit_cmp_rr
    jmp .Lbif_jcc_op
.Lbif_chk_lhs_idx:
    # Fast path 2: direct `cmp qword ptr [ptr + idx*8], r_rhs` on 8-byte slice (e.g. xs[i] < pivot)
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX
    jne .Lbif_rr_eval
    push rax
    mov rdi, rax
    call cg_try_slice8_info
    pop r8
    test eax, eax
    jz .Lbif_rr_eval
    mov r9, qword ptr [r8 + NODE_OFF_A]
    cmp r9, -1; je .Lbif_rr_eval
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_rr_eval
    push rcx                                # ptr_reg_id
    push rdx                                # len_reg_id
    push r8                                 # lhs node ptr
    mov edi, dword ptr [r9 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r8
    pop rdx
    pop rcx
    cmp eax, 0
    jl .Lbif_rr_eval
    # Emit bounds check directly on idx_reg (eax) vs len_reg (edx), then `cmp [ptr + idx*8], r_rhs`!
    push rcx                                # ptr_reg_id
    push rdx                                # len_reg_id (save across cg_set_loc!)
    push rax                                # idx_reg_id
    push r8                                 # lhs NODE_INDEX ptr
    push r9                                 # idx NODE_IDENT ptr
    mov rdi, r8
    call cg_set_loc
    pop r9
    pop r8
    mov edi, dword ptr [rsp]
    mov esi, dword ptr [rsp + 8]
    mov edx, dword ptr [r9 + NODE_OFF_SYM]
    mov ecx, dword ptr [r8 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    pop rcx                                 # idx_reg_id
    add rsp, 8                              # drop len_reg_id
    pop rdx                                 # ptr_reg_id
    pop rsi                                 # rhs_reg_id
    lea r8, [rip + .Lreg_hw]
    movzx esi, byte ptr [r8 + rsi]          # rhs_hw
    movzx edx, byte ptr [r8 + rdx]          # ptr_hw
    movzx ecx, byte ptr [r8 + rcx]          # idx_hw
    mov edi, 0x39                           # cmp qword ptr [ptr + idx*8], rhs
    call emit_sib8_op
    jmp .Lbif_jcc_op
.Lbif_rr_eval:
    mov rdi, r13
    call cg_emit_expr
    pop rsi                 # r_rhs
    # cmp rax, r_rhs (opcode 0x3B)
    mov edi, 0x3B
    xor edx, edx
    call emit_rex_op_rm
    jmp .Lbif_jcc_op

.Lbif_rhs_complex:
    # Fast path: `lhs <cmp> xs[idx_reg]` on 8-byte slice in regs (e.g. `xs[i - 1] > xs[i]` in isSorted)
    mov r14, qword ptr [r12 + NODE_OFF_B]
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX
    jne .Lbif_rhs_push
    push rax
    mov rdi, rax
    call cg_try_slice8_info
    pop r8
    test eax, eax
    jz .Lbif_rhs_push
    mov r9, qword ptr [r8 + NODE_OFF_A]
    cmp r9, -1; je .Lbif_rhs_push
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_rhs_push
    push rcx                                # ptr_reg
    push rdx                                # len_reg
    push r8                                 # rhs NODE_INDEX ptr
    push r9                                 # idx NODE_IDENT ptr
    mov edi, dword ptr [r9 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r9
    pop r8
    pop rdx
    pop rcx
    cmp eax, 0
    jl .Lbif_rhs_push
    push rcx                                # ptr_reg
    push rdx                                # len_reg
    push rax                                # idx_reg
    push r8
    push r9
    mov rdi, r13
    call cg_emit_expr                       # lhs -> rax
    mov rdi, qword ptr [rsp + 8]
    call cg_set_loc
    pop r9
    pop r8
    mov edi, dword ptr [rsp]
    mov esi, dword ptr [rsp + 8]
    mov edx, dword ptr [r9 + NODE_OFF_SYM]
    mov ecx, dword ptr [r8 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    pop rcx                                 # idx_reg
    add rsp, 8                              # len_reg
    pop rdx                                 # ptr_reg
    lea r8, [rip + .Lreg_hw]
    xor esi, esi                            # rax (hw 0)
    movzx edx, byte ptr [r8 + rdx]
    movzx ecx, byte ptr [r8 + rcx]
    mov edi, 0x3B                           # cmp rax, qword ptr [ptr + idx*8]
    call emit_sib8_op
    jmp .Lbif_jcc_op
.Lbif_rhs_push:
    mov r14, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push rax
    mov rdi, r14; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8 # mov rcx, rax
    mov edi, 0x58; call emit_u8             # pop rax
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xC8; call emit_u8 # cmp rax, rcx

.Lbif_jcc_op:
    # Emit inverted jcc rel32
    mov edi, 0x0F; call emit_u8
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    jne .Lbif_jcc_signed
    cmp ebx, TOK_EQ;  je .Lj_ne
    cmp ebx, TOK_NEQ; je .Lj_e
    mov edi, 0x83                           # <  -> jae
    cmp ebx, TOK_LT;  je .Lbif_emit_jcc_end
    mov edi, 0x87                           # <= -> ja
    cmp ebx, TOK_LE;  je .Lbif_emit_jcc_end
    mov edi, 0x86                           # >  -> jbe
    cmp ebx, TOK_GT;  je .Lbif_emit_jcc_end
    mov edi, 0x82                           # >= -> jb
    jmp .Lbif_emit_jcc_end
.Lbif_jcc_signed:
    cmp ebx, TOK_EQ;  je .Lj_ne
    cmp ebx, TOK_NEQ; je .Lj_e
    cmp ebx, TOK_LT;  je .Lj_ge
    cmp ebx, TOK_LE;  je .Lj_g
    cmp ebx, TOK_GT;  je .Lj_le
    mov edi, 0x8C; jmp .Lbif_emit_jcc_end   # >= -> jl
.Lj_ne: mov edi, 0x85; jmp .Lbif_emit_jcc_end
.Lj_e:  mov edi, 0x84; jmp .Lbif_emit_jcc_end
.Lj_ge: mov edi, 0x8D; jmp .Lbif_emit_jcc_end
.Lj_g:  mov edi, 0x8F; jmp .Lbif_emit_jcc_end
.Lj_le: mov edi, 0x8E
.Lbif_emit_jcc_end:
    call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    push rax
    xor edi, edi; call emit_u32
    pop rax
    jmp .Lbif_ret

.Lbif_fallback:
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    push rax
    xor edi, edi; call emit_u32
    pop rax

.Lbif_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

cg_emit_stmt:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    mov qword ptr [rip + cg_rax_end], -1    # a statement may start at a jump target

    cmp rdi, -1
    je .Lcs_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;     je .Lcs_block
    cmp eax, NODE_LET;       je .Lcs_let_or_assign
    cmp eax, NODE_ASSIGN;    je .Lcs_let_or_assign
    cmp eax, NODE_RETURN;    je .Lcs_return
    cmp eax, NODE_IF;        je .Lcs_if
    cmp eax, NODE_WHILE;     je .Lcs_while
    cmp eax, NODE_FOR;       je .Lcs_for
    cmp eax, NODE_FOR_RANGE; je .Lcs_for_range
    cmp eax, NODE_BREAK;     je .Lcs_break
    cmp eax, NODE_CONTINUE;  je .Lcs_continue
    cmp eax, NODE_INDEX_ASSIGN; je .Lcs_index_assign
    cmp eax, NODE_FIELD_ASSIGN; je .Lcs_field_assign
    cmp eax, NODE_FOR_EACH;  je .Lcs_for_each
    cmp eax, NODE_SWITCH;    je .Lcs_switch
    cmp eax, NODE_TRY;       je .Lcs_try
    cmp eax, NODE_EXPR_STMT; je .Lcs_expr
    jmp .Lcs_ret

.Lcs_switch:
    mov rdi, r12
    call cg_emit_switch
    jmp .Lcs_ret

.Lcs_try:
    mov rdi, r12
    call cg_emit_try
    jmp .Lcs_ret

.Lcs_block:
    call cg_emit_block
    jmp .Lcs_ret

# --- Optimized Let / Assignment (Direct reg moves, imm loads, in-place += / -= / ++) ---
.Lcs_let_or_assign:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_var_type
    push rax
    mov edi, eax
    call ty_agg_size
    pop rcx
    test eax, eax
    jnz .Lcs_agg_assign
    test ecx, VMETA_BYREF
    jnz .Lcs_byref_assign
    mov eax, ecx
    movzx ecx, cl
    cmp ecx, TY_ARRAY_BASE
    jb .Lcs_scalar_assign
    cmp ecx, TY_ARRAY_BASE + 16
    jb .Lcs_arr_init
.Lcs_scalar_assign:
    # The new range comes from the old facts, so take it before emitting anything
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_expr_range
    push rdx
    push rax
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # dst var_id
    mov edi, ebx
    call cg_get_var_loc
    cmp eax, -0x1000000
    je .Lcs_as_dead
    cmp eax, 0
    jl .Lcs_as_generic                      # spilled dst -> generic path
    mov r13d, eax                           # dst hardware reg_id

    mov r14, qword ptr [r12 + NODE_OFF_A]   # rhs node idx
    cmp r14, -1; je .Lcs_as_generic
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]

    # Check whether partial sums preserve the sequential result.
    cmp rbx, qword ptr [rip + cg_par_acc_id]
    je .Lcs_as_par_mod
.Lcs_as_after_pm:

    # Fast path 1: `dst = imm`
    cmp ecx, NODE_INT
    je .Lcs_as_imm
    cmp ecx, NODE_BOOL
    jne .Lcs_as_chk_ident
.Lcs_as_imm:
    mov edi, r13d
    mov rsi, qword ptr [rax + NODE_OFF_A]
    call emit_mov_reg_imm64
    jmp .Lcs_as_done

.Lcs_as_chk_ident:
    # Fast path 2: `dst = src_reg`
    cmp ecx, NODE_IDENT
    jne .Lcs_as_chk_idx
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lcs_as_generic
    cmp eax, r13d
    je .Lcs_as_done                         # no-op self-move
    mov edi, r13d
    mov esi, eax
    call emit_mov_rr
    jmp .Lcs_as_done

.Lcs_as_chk_idx:
    # Fast path 2b: `dst_reg = xs[idx_reg]` direct 1-insn load into dst_reg (zero rax)
    cmp ecx, NODE_INDEX
    jne .Lcs_as_chk_bin
    push rax
    mov rdi, rax
    call cg_try_slice8_info
    pop r8
    test eax, eax
    jz .Lcs_as_generic
    mov r9, qword ptr [r8 + NODE_OFF_A]
    cmp r9, -1; je .Lcs_as_generic
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_generic
    push rcx
    push rdx
    push r8
    mov edi, dword ptr [r9 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r8
    pop rdx
    pop rcx
    cmp eax, 0
    jl .Lcs_as_generic
    push rcx                                # ptr_reg
    push rdx                                # len_reg (save across cg_set_loc!)
    push rax                                # idx_reg
    push r8
    push r9
    mov rdi, r8
    call cg_set_loc
    pop r9
    pop r8
    mov edi, dword ptr [rsp]
    mov esi, dword ptr [rsp + 8]
    mov edx, dword ptr [r9 + NODE_OFF_SYM]
    mov ecx, dword ptr [r8 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    pop rcx                                 # idx_reg
    add rsp, 8                              # drop len_reg
    pop rdx                                 # ptr_reg
    lea r8, [rip + .Lreg_hw]
    movzx esi, byte ptr [r8 + r13]          # dst_hw
    movzx edx, byte ptr [r8 + rdx]          # ptr_hw
    movzx ecx, byte ptr [r8 + rcx]          # idx_hw
    mov edi, 0x8B                           # mov dst_hw, [ptr_hw + idx_hw*8]
    call emit_sib8_op
    jmp .Lcs_as_done

.Lcs_as_chk_bin:
    # Fast path 3: `dst = dst op rhs` (i64/u64: +%, -%, &, |, ^; i64: +, -)
    cmp ecx, NODE_BINARY
    jne .Lcs_as_generic
    mov r8d, dword ptr [rax + NODE_OFF_AUX]
    mov edx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp r8d, TY_I64
    je .Lcs_as_bin_i64
    cmp r8d, TY_U64
    jne .Lcs_as_generic
    cmp edx, TOK_PLUS_WRAP;  je .Lcs_as_bw_chk
    cmp edx, TOK_MINUS_WRAP; je .Lcs_as_bw_chk
    cmp edx, TOK_AMP;        je .Lcs_as_bw_chk
    cmp edx, TOK_PIPE;       je .Lcs_as_bw_chk
    cmp edx, TOK_CARET;      je .Lcs_as_bw_chk
    jmp .Lcs_as_generic
.Lcs_as_bin_i64:
    cmp edx, TOK_PLUS;       je .Lcs_as_inc_chk
    cmp edx, TOK_MINUS;      je .Lcs_as_inc_chk
    cmp edx, TOK_PLUS_WRAP;  je .Lcs_as_bw_chk
    cmp edx, TOK_MINUS_WRAP; je .Lcs_as_bw_chk
    cmp edx, TOK_AMP;        je .Lcs_as_bw_chk
    cmp edx, TOK_PIPE;       je .Lcs_as_bw_chk
    cmp edx, TOK_CARET;      je .Lcs_as_bw_chk
    jmp .Lcs_as_chk_scale
.Lcs_as_bw_chk:
    # In-place 1-instruction `dst = dst (+% | -% | & | | | ^) rhs_reg` (zero push/pop, no trap!)
    mov r8, qword ptr [rax + NODE_OFF_A]
    cmp r8, -1; je .Lcs_as_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_generic
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx
    jne .Lcs_as_generic
    mov r9, qword ptr [rax + NODE_OFF_B]
    cmp r9, -1; je .Lcs_as_generic
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_bw_expr
    push rdx
    mov edi, dword ptr [r10 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop rdx
    cmp eax, 0
    jl .Lcs_as_bw_expr
    # Direct `op dst_reg(r13d), src_reg(eax)` via opcode 01/29/21/09/31 (r/m64=dst, r64=src)
    mov r8d, eax                            # src_reg
    mov eax, 0x01
    cmp edx, TOK_PLUS_WRAP;  je 1f
    mov eax, 0x29
    cmp edx, TOK_MINUS_WRAP; je 1f
    mov eax, 0x21
    cmp edx, TOK_AMP;        je 1f
    mov eax, 0x09
    cmp edx, TOK_PIPE;       je 1f
    mov eax, 0x31                           # xor
1:  push rax                                # opcode
    lea rcx, [rip + .Lreg_hi]
    movzx edi, byte ptr [rcx + r8]          # src_hi -> REX.R
    shl edi, 2
    movzx esi, byte ptr [rcx + r13]         # dst_hi -> REX.B
    or edi, esi
    or edi, 0x48
    push r8
    call emit_u8
    pop r8
    pop rdi                                 # opcode
    push r8
    call emit_u8
    pop r8
    lea rcx, [rip + .Lreg_r3]
    movzx edi, byte ptr [rcx + r8]          # src_r3 -> reg
    shl edi, 3
    movzx esi, byte ptr [rcx + r13]         # dst_r3 -> rm
    or edi, esi
    or edi, 0xC0
    call emit_u8
    jmp .Lcs_as_done
.Lcs_as_bw_expr:
    push rdx
    mov rdi, r9
    call cg_emit_expr
    pop rdx
    mov edi, 0x01
    cmp edx, TOK_PLUS_WRAP;  je 2f
    mov edi, 0x29
    cmp edx, TOK_MINUS_WRAP; je 2f
    mov edi, 0x21
    cmp edx, TOK_AMP;        je 2f
    mov edi, 0x09
    cmp edx, TOK_PIPE;       je 2f
    mov edi, 0x31
2:  mov esi, r13d
    xor edx, edx
    call emit_rex_op_rm
    jmp .Lcs_as_done
.Lcs_as_inc_chk:
    mov r8, qword ptr [rax + NODE_OFF_A]
    cmp r8, -1; je .Lcs_as_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_generic
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx  # lhs == dst var_id?
    jne .Lcs_as_src_imm

    # Inspect rhs of `dst +/- rhs`
    mov r9, qword ptr [rax + NODE_OFF_B]
    cmp r9, -1; je .Lcs_as_generic
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT
    jne .Lcs_as_inplace_expr
    mov rsi, qword ptr [r10 + NODE_OFF_A]
    movsxd rcx, esi
    cmp rcx, rsi
    jne .Lcs_as_generic
    mov edi, r13d
    cmp edx, TOK_PLUS
    jne .Lcs_as_sub_imm
    call emit_add_reg_imm
    jmp .Lcs_as_inplace_chk
.Lcs_as_sub_imm:
    call emit_sub_reg_imm
.Lcs_as_inplace_chk:
    mov rdi, r14
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    push rdi
    call cg_bin_range
    pop rdi
    test eax, eax
    jnz .Lcs_as_done                        # proven in range
    call cg_set_loc
    mov edi, 0x71
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap
    jmp .Lcs_as_done

.Lcs_as_chk_scale:
    # `dst = dst * imm`, and `dst = dst / 2^k` or `dst = dst % 2^k` when dst >= 0
    mov r8, qword ptr [rax + NODE_OFF_A]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_generic
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx
    jne .Lcs_as_generic
    mov r9, qword ptr [rax + NODE_OFF_B]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT
    jne .Lcs_as_generic
    mov rsi, qword ptr [r9 + NODE_OFF_A]
    movsxd rcx, esi
    cmp rcx, rsi
    jne .Lcs_as_generic
    lea rcx, [rip + .Lreg_hw]
    movzx r13d, byte ptr [rcx + r13]        # dst hardware reg from here on
    cmp edx, TOK_STAR
    je .Lcs_as_imul
    cmp rsi, 2
    jl .Lcs_as_generic
    lea rcx, [rsi - 1]
    test rcx, rsi
    jnz .Lcs_as_generic
    cmp rsi, 0x40000000
    ja .Lcs_as_generic
    push rdx
    push rsi
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call cg_expr_range
    pop rsi
    pop rdx
    test rax, rax
    js .Lcs_as_generic
    cmp edx, TOK_SLASH
    je .Lcs_as_sar
    # and r32, 2^k - 1
    dec esi
    push rsi
    cmp r13d, 8
    jb 1f
    mov edi, 0x41; call emit_u8
1:  pop rsi
    cmp esi, 0x7F
    ja 2f
    push rsi
    mov edi, 0x83; call emit_u8
    mov edi, r13d; and edi, 7; or edi, 0xE0; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcs_as_done
2:  push rsi
    mov edi, 0x81; call emit_u8
    mov edi, r13d; and edi, 7; or edi, 0xE0; call emit_u8
    pop rdi; call emit_u32
    jmp .Lcs_as_done
.Lcs_as_sar:
    bsf rsi, rsi
    push rsi
    mov edi, r13d
    shr edi, 3
    or edi, 0x48
    call emit_u8
    pop rsi
    cmp esi, 1
    je 1f
    push rsi
    mov edi, 0xC1; call emit_u8
    mov edi, r13d; and edi, 7; or edi, 0xF8; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcs_as_done
1:  mov edi, 0xD1; call emit_u8
    mov edi, r13d; and edi, 7; or edi, 0xF8; call emit_u8
    jmp .Lcs_as_done
.Lcs_as_imul:
    # imul dst, dst, imm (REX.W R B, 6B ib / 69 id)
    push rsi
    mov edi, r13d
    shr edi, 3
    lea edi, [rdi * 4 + rdi + 0x48]
    call emit_u8
    pop rsi
    push rsi
    movsx rcx, sil
    cmp rcx, rsi
    jne 1f
    mov edi, 0x6B; call emit_u8
    mov edi, r13d; and edi, 7; lea edi, [rdi * 8 + rdi + 0xC0]; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcs_as_inplace_chk
1:  mov edi, 0x69; call emit_u8
    mov edi, r13d; and edi, 7; lea edi, [rdi * 8 + rdi + 0xC0]; call emit_u8
    pop rdi; call emit_u32
    jmp .Lcs_as_inplace_chk

.Lcs_as_inplace_expr:
    # Fast path: `dst += src_reg` / `dst -= src_reg` -> 1-instruction `add/sub r_dst, r_src`
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_ie_general
    push rdx
    mov edi, dword ptr [r10 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop rdx
    cmp eax, 0; jl .Lcs_as_ie_general
    mov r8d, eax                            # src_reg_id
    mov eax, 0x01                           # add r/m64, r64
    cmp edx, TOK_PLUS; je 1f
    mov eax, 0x29                           # sub r/m64, r64
1:  push rax
    lea rcx, [rip + .Lreg_hi]
    movzx edi, byte ptr [rcx + r8]; shl edi, 2
    movzx esi, byte ptr [rcx + r13]; or edi, esi; or edi, 0x48
    push r8; call emit_u8; pop r8
    pop rdi; push r8; call emit_u8; pop r8
    lea rcx, [rip + .Lreg_r3]
    movzx edi, byte ptr [rcx + r8]; shl edi, 3
    movzx esi, byte ptr [rcx + r13]; or edi, esi; or edi, 0xC0
    call emit_u8
    jmp .Lcs_as_inplace_chk
.Lcs_as_ie_general:
    # `dst += expr` or `dst -= expr` -> eval expr into RAX, then `add/sub r_dst, rax`!
    push rdx
    mov rdi, r9
    call cg_emit_expr
    pop rdx
    mov edi, 0x01                           # add r/m64, rax
    cmp edx, TOK_PLUS
    je .Lcs_as_ie_emit
    mov edi, 0x29                           # sub r/m64, rax
.Lcs_as_ie_emit:
    mov esi, r13d
    xor edx, edx
    call emit_rex_op_rm
    jmp .Lcs_as_inplace_chk

.Lcs_as_src_imm:
    # Fast path 3b: `dst_reg = src_reg +/- imm8` -> 1-insn `lea` (when safe/no-ovf) or `mov + add + jo`
    mov r9, qword ptr [rax + NODE_OFF_B]
    cmp r9, -1; je .Lcs_as_generic
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT
    jne .Lcs_as_generic
    mov rsi, qword ptr [r10 + NODE_OFF_A]
    cmp edx, TOK_MINUS
    jne 1f
    neg rsi
1:  cmp rsi, -127; jl .Lcs_as_generic
    cmp rsi, 127;  jg .Lcs_as_generic
    push rsi
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop rsi
    cmp eax, 0; jl .Lcs_as_generic
    mov r8d, eax                            # src_reg_id
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lcs_as_lea
    push rsi
    push r8
    mov rdi, r14
    call cg_expr_safe
    pop r8
    pop rsi
    test eax, eax
    jnz .Lcs_as_lea
    # Overflow checks ON and not proven safe: `mov dst, src; add dst, imm8; jo trap`
    push rsi
    mov edi, r13d
    mov esi, r8d
    call emit_mov_rr
    pop rsi
    mov edi, r13d
    call emit_add_reg_imm
    mov rdi, r14
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    call cg_set_loc
    mov edi, 0x71
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap
    jmp .Lcs_as_done
.Lcs_as_lea:
    # Emit 1-instruction `lea dst_hw, [src_hw + disp8]` (4 bytes, or 5 if src_hw & 7 == 4)
    push rsi
    lea rcx, [rip + .Lreg_hw]
    movzx r9d, byte ptr [rcx + r13]         # dst_hw
    movzx r10d, byte ptr [rcx + r8]         # src_hw
    mov eax, r9d; shr eax, 3; shl eax, 2
    mov edx, r10d; shr edx, 3
    or eax, edx; or eax, 0x48
    push r9
    push r10
    mov edi, eax; call emit_u8
    mov edi, 0x8D; call emit_u8
    pop r10
    pop r9
    mov eax, r9d; and eax, 7; shl eax, 3
    mov edx, r10d; and edx, 7
    or eax, edx; or eax, 0x40
    push r10
    mov edi, eax; call emit_u8
    pop r10
    and r10d, 7
    cmp r10d, 4
    jne 2f
    mov edi, 0x24; call emit_u8             # SIB for rsp/r12 base
2:  pop rdi
    call emit_u8                            # disp8
    jmp .Lcs_as_done

.Lcs_as_par_mod:
    # opt_check_par_body verified acc + term or (acc + term) % C.
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS
    jne .Lpm_modulus
    push 0
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_B]
    jmp .Lpm_term
.Lpm_modulus:
    mov r8, qword ptr [rax + NODE_OFF_B]
    shl r8, NODE_SHIFT
    add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rax + NODE_OFF_A]
    shl r9, NODE_SHIFT
    add r9, qword ptr [rip + g_nodes]
    # Save C and inner_plus node ptr; evaluate expr -> rax
    push qword ptr [r8 + NODE_OFF_A]
    push r9
    mov rdi, qword ptr [r9 + NODE_OFF_B]
.Lpm_term:
    call cg_emit_expr
    # A sum of nonnegative terms is monotone. With modulus C the
    # largest preceding residue is C-1. Replay any other case in order.
    cmp qword ptr [rsp + 8], 0
    je .Lpm_plain
    mov edi, 0x48; call emit_u8
    mov edi, 0xB9; call emit_u8             # movabs rcx, 2^63 - C
    mov rdi, 0x8000000000000000
    sub rdi, qword ptr [rsp + 8]
    call emit_u64
    mov edi, 0x48; call emit_u8
    mov edi, 0x39; call emit_u8
    mov edi, 0xC8; call emit_u8             # cmp rax, rcx
    mov edi, 0x76                           # jbe safe
    jmp .Lpm_checked
.Lpm_plain:
    mov edi, 0x48; call emit_u8
    mov edi, 0x85; call emit_u8
    mov edi, 0xC0; call emit_u8             # test rax, rax
    mov edi, 0x79                           # jns safe
.Lpm_checked:
    call emit_u8
    mov edi, .Lpm_retry_end - .Lpm_retry
    call emit_u8
    call cg_emit_reduction_retry
    pop rdi
    call cg_set_loc
    mov edi, 0x03; mov esi, r13d; xor edx, edx; call emit_rex_op_rm # add rax, acc
    # Overflow inside a chunk may be an artifact of starting at zero.
    # Only the replay (mode -1) can trap on behalf of the original loop.
    mov edi, 0x71; call emit_u8             # jno done
    push qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u8
    call cg_emit_reduction_retry
    mov edi, 0x48; call emit_u8
    mov edi, 0x83; call emit_u8
    mov edi, 0x79; call emit_u8
    mov edi, 40; call emit_u8
    mov edi, 0xff; call emit_u8             # cmp qword [rcx + 40], -1
    mov edi, 0x75
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap
    pop rcx
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rcx
    dec rax
    mov rdx, qword ptr [rip + g_code_buf]
    mov byte ptr [rdx + rcx], al
    pop rdi
    test rdi, rdi
    jz .Lpm_store
    mov esi, 1
    xor edx, edx
    call cg_emit_magic_divmod
.Lpm_store:
    mov edi, 0x89; mov esi, r13d; xor edx, edx; call emit_rex_op_rm
    jmp .Lcs_as_done

.Lcs_as_dead:
    # Dead 0-read scalar local: skip pure literals/idents, still eval side-effecting/trapping exprs
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je .Lcs_as_done
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_INT;   je .Lcs_as_done
    cmp ecx, NODE_BOOL;  je .Lcs_as_done
    cmp ecx, NODE_IDENT; je .Lcs_as_done
    cmp ecx, NODE_STR;   je .Lcs_as_done
    call cg_emit_expr
    jmp .Lcs_as_done

.Lcs_as_generic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_store_var_rax
.Lcs_as_done:
    pop rsi
    pop rdx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, CG_MAX_VARS
    jae 1f
    lea rcx, [rip + cg_bchk_base]
    mov dword ptr [rcx + rdi * 4], 0
1:  call cg_fact_put
    jmp .Lcs_ret

# --- Return (including Direct & Additive Tail-Recursion Loop Jumps) ---
.Lcs_return:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_TRE_RET
    jz .Lcs_ret_normal
    cmp qword ptr [rip + cg_cur_tre_kind], 0
    je .Lcs_ret_normal

    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY
    je .Lcs_ret_tre_add

    # Direct Tail Recursion: `return self(a0, ...)`
    mov r13, qword ptr [r12 + NODE_OFF_A]   # NODE_CALL idx
    jmp .Lcs_ret_tre_jump

.Lcs_ret_tre_add:
    # Additive Tail Recursion: `return lhs + self(a0, ...)`
    mov rax, qword ptr [r12 + NODE_OFF_A]   # NODE_BINARY '+'
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_B]   # self NODE_CALL idx
    mov rdi, qword ptr [rax + NODE_OFF_A]   # lhs expr idx
    mov rax, qword ptr [rip + cg_inl_ret]
    cmp rax, r12
    jne 1f
    cmp qword ptr [rip + cg_inl_active], 0
    jne 1f
    call cg_emit_inl_self
    jmp 2f
1:  call cg_emit_expr
2:  # add acc, rax (acc += lhs)
    mov edi, 0x01
    mov rsi, qword ptr [rip + cg_tre_acc]
    xor edx, edx
    call emit_rex_op_rm
    mov rdi, r12
    call cg_set_loc
    mov edi, 0x71
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap

.Lcs_ret_tre_jump:
    # Evaluate self_call args and store into param var_ids 0..k-1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]   # arg head
    mov ebx, dword ptr [rax + NODE_OFF_EXTRA] # arg count
    cmp ebx, 1
    jne .Lcs_tre_multi
    # 1-arg fast path (e.g., `n = n - 2`): eval directly into param 0
    mov rdi, r14
    call cg_emit_expr
    xor edi, edi
    call cg_store_var_rax
    xor edi, edi
    call cg_fact_kill
    jmp .Lcs_tre_jmp_top

.Lcs_tre_multi:
    xor ebx, ebx
.Lcs_tre_push:
    cmp r14, -1; je .Lcs_tre_pop
    mov rdi, r14; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push rax
    inc ebx
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcs_tre_push
.Lcs_tre_pop:
    dec ebx
    js .Lcs_tre_jmp_top
    mov edi, 0x58; call emit_u8             # pop rax
    mov edi, ebx;  call cg_store_var_rax
    mov edi, ebx;  call cg_fact_kill
    jmp .Lcs_tre_pop

.Lcs_tre_jmp_top:
    mov rsi, qword ptr [rip + cg_tre_rot_off]
    cmp rsi, -1
    je 1f
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    call cg_emit_branch_back_if_false
    mov rdi, qword ptr [rip + cg_tre_rot_then]
    cmp rdi, -1
    je 2f
    call cg_emit_jmp_back
    jmp .Lcs_ret
2:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_tre_rot_then], rax
    mov rbx, qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [rip + cg_tre_rot_blk]
    call cg_emit_block
    mov rdi, rbx
    call cg_fact_undo
    jmp .Lcs_ret
1:  # jmp cg_fn_tre_top (E9 <rel32>)
    mov rdi, qword ptr [rip + cg_fn_tre_top]
    call cg_emit_jmp_back
    jmp .Lcs_ret

.Lcs_ret_normal:
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jnz .Lcs_ret_sret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je .Lcs_ret_zero
    call cg_emit_expr
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne .Lcs_ret_epil
    # add rax, acc (base_val + acc): it finishes the + of a tail return
    mov edi, 0x03
    mov rsi, qword ptr [rip + cg_tre_acc]
    xor edx, edx
    call emit_rex_op_rm
    mov rdi, qword ptr [rip + cg_tre_add_ret]
    test rdi, rdi
    cmovz rdi, r12
    call cg_set_loc
    mov edi, 0x71
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap
    jmp .Lcs_ret_epil
.Lcs_ret_zero:
    mov edi, 0x31; call emit_u8
    mov edi, 0xC0; call emit_u8
.Lcs_ret_epil:
    cmp qword ptr [rip + cg_inl_active], 0
    jne .Lcs_ret                            # the inlined copy's result stays in rax
    # Exported functions returning f32/f64 also populate xmm0 for C ABI callers
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXPORT | FLAG_EXPORT_C
    jz 1f
    mov ecx, dword ptr [rax + FN_OFF_RET_TYPE]
    cmp ecx, TY_F64; je 2f
    cmp ecx, TY_F32; jne 1f
2:  # movq xmm0, rax (66 48 0F 6E C0)
    mov edi, 0x66; call emit_u8; mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x6E; call emit_u8; mov edi, 0xC0; call emit_u8
1:  call cg_emit_epilogue
    jmp .Lcs_ret

# cg_vec_elem_size(edi=vec_or_sb_or_map_ty) -> eax (byte size of one element/bucket)
cg_vec_elem_size:
    movzx eax, dil
    cmp eax, TY_SB
    jne 1f
    mov eax, 1
    ret
1:  cmp eax, TY_MAP
    jb 2f
    mov eax, 24
    ret
2:  and eax, 15
    lea rcx, [rip + g_ty_size]
    movzx eax, byte ptr [rcx + rax]
    ret

# cg_rhs_is_byref_vec(rdi=rhs_node_idx) -> eax (1 if NODE_IDENT of VMETA_BYREF param)
cg_rhs_is_byref_vec:
    cmp rdi, -1
    je 9f
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_var_type
    test eax, VMETA_BYREF
    jz 9f
    mov eax, 1
    ret
9:  xor eax, eax
    ret

# cg_emit_vec_assign_body(edi=vec_ty, rsi=rhs_node_idx)
# Emits transfer from rsi (&src) to rdi (&dst): frees old dst, clones if byref else moves + zeroes src.
cg_emit_vec_assign_body:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12, rsi
    # cmp rsi, rdi (48 39 FE); je .skip (74 <rel8>)
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xFE; call emit_u8
    mov edi, 0x74; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u8
    # push rsi (56); push rdi (57) -> 16B aligned; call HELPER_VEC_FREE(rdi); pop rdi (5F); pop rsi (5E)
    mov edi, 0x56; call emit_u8; mov edi, 0x57; call emit_u8
    mov edi, HELPER_VEC_FREE; xor esi, esi; call emit_call_helper
    mov edi, 0x5F; call emit_u8; mov edi, 0x5E; call emit_u8
    mov rdi, r12
    call cg_rhs_is_byref_vec
    test eax, eax
    jnz .Lvab_clone
    # Move 24 bytes [rsi] -> [rdi] and zero [rsi]
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x06; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x07; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x46; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x47; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x46; call emit_u8; mov edi, 0x10; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x47; call emit_u8; mov edi, 0x10; call emit_u8
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x06; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x46; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x46; call emit_u8; mov edi, 0x10; call emit_u8
    jmp .Lvab_patch
.Lvab_clone:
    # mov edx, elem_size (BA <imm32>); call HELPER_VEC_CLONE
    mov edi, ebx
    call cg_vec_elem_size
    push rax
    mov edi, 0xBA; call emit_u8
    pop rdi; call emit_u32
    mov edi, HELPER_VEC_CLONE; xor esi, esi; call emit_call_helper
.Lvab_patch:
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 1]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov byte ptr [rdx + r13], al
    pop r13
    pop r12
    pop rbx
    ret

# Direct construction is safe only for a fresh destination with the exact
# struct type. Nested expressions keep their own temps. Reassignments can
# read the old value and handles can require clone/drop, so retain their copies.
# edi = destination offset (0 for sret), r12 = statement, r14d = type.
cg_try_construct:
    cmp r14d, TY_STRUCT_BASE; jb .Lconstruct_no
    cmp r14d, TY_ENUM_BASE; jae .Lconstruct_no
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    mov rcx, rsi
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_TYPE], r14d; jne .Lconstruct_no
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_STRUCT_LIT; je .Lconstruct_ok
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne .Lconstruct_no
    mov eax, dword ptr [rcx + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + g_fn_count]; jae .Lconstruct_no
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Lconstruct_no
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jz .Lconstruct_no
.Lconstruct_ok:
    mov qword ptr [rip + cg_dest_node], rcx
    mov dword ptr [rip + cg_dest_off], edi
    mov rdi, rsi
    call cg_emit_expr
    mov qword ptr [rip + cg_dest_node], 0
    mov eax, 1
    ret
.Lconstruct_no:
    xor eax, eax
    ret

.Lcs_agg_assign:
    mov r13d, eax                           # byte size (multiple of 8)
    mov r14d, ecx                           # full dst vmeta type
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET; jne .Lcs_agg_copy
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    test eax, eax; jns .Lcs_agg_copy
    mov edi, eax
    call cg_try_construct
    test eax, eax; jnz .Lcs_ret
.Lcs_agg_copy:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # rax = src aggregate ptr
    # mov rsi, rax (48 89 C6)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax
    mov edi, 7                              # rdi = &dst_slot
    call cg_emit_lea_rbp
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_vec_assign_body
    jmp .Lcs_ret
1:  mov edi, r13d
    call cg_emit_rep_movsq
    jmp .Lcs_ret

.Lcs_byref_assign:
    # Reassigning a `mut p: Struct/Vec/StringBuilder` parameter copies or transfers into *p
    mov r14d, ecx
    mov edi, ecx
    and edi, 0x7FFFFFFF
    call ty_agg_size
    mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # rax = src aggregate ptr
    mov edi, 0x50; call emit_u8             # push rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax                    # rax = dst aggregate ptr (*p)
    # mov rdi, rax (48 89 C7); pop rsi (5E)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, 0x5E; call emit_u8
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_vec_assign_body
    jmp .Lcs_ret
1:  mov edi, r13d
    call cg_emit_rep_movsq
    jmp .Lcs_ret

.Lcs_ret_sret:
    mov r14d, dword ptr [rax + FN_OFF_RET_TYPE]
    xor edi, edi
    call cg_try_construct
    test eax, eax; jnz .Lcs_ret_epil
    mov edi, r14d
    call ty_agg_size
    mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # rax = src aggregate ptr
    # mov rsi, rax (48 89 C6)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    xor edi, edi
    call cg_load_var_rax                    # rax = sret_ptr (var_id 0)
    # mov rdi, rax (48 89 C7)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_vec_assign_body
    jmp 2f
1:  mov edi, r13d
    call cg_emit_rep_movsq
2:  xor edi, edi
    call cg_load_var_rax                    # return sret_ptr in rax
    jmp .Lcs_ret_epil

# --- If / Else (Fused Branch) ---
# Facts learned inside a branch stay there; variables assigned in it get the union of the
# ranges at the end of each branch that falls through
.Lcs_if:
    # Single-branch fast path for `if (cond) { break; }` and `if (cond) { continue; }`
    cmp qword ptr [r12 + NODE_OFF_C], -1
    jne .Lcs_if_normal
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lcs_if_normal
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, -1; je .Lcs_if_normal
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1
    jne .Lcs_if_normal
    mov edx, dword ptr [rcx + NODE_OFF_KIND]
    cmp edx, NODE_BREAK; je .Lcs_if_bc
    cmp edx, NODE_CONTINUE; jne .Lcs_if_normal
.Lcs_if_bc:
    push rdx
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_branch_if_false
    mov rcx, qword ptr [rip + g_code_buf]
    xor byte ptr [rcx + rax - 1], 1         # invert jcc -> jump directly when cond is true
    pop rdx
    cmp edx, NODE_BREAK
    jne 1f
    mov rcx, qword ptr [rip + cg_brk_cnt]
    lea r8, [rip + cg_brk_offs];   mov dword ptr [r8 + rcx * 4], eax
    lea r8, [rip + cg_brk_depths]; mov r9, qword ptr [rip + cg_loop_depth]
    mov dword ptr [r8 + rcx * 4], r9d
    inc rcx; mov qword ptr [rip + cg_brk_cnt], rcx
    jmp 2f
1:  mov rcx, qword ptr [rip + cg_cnt_cnt]
    lea r8, [rip + cg_cnt_offs];   mov dword ptr [r8 + rcx * 4], eax
    lea r8, [rip + cg_cnt_depths]; mov r9, qword ptr [rip + cg_loop_depth]
    mov dword ptr [r8 + rcx * 4], r9d
    inc rcx; mov qword ptr [rip + cg_cnt_cnt], rcx
2:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond
    jmp .Lcs_ret

.Lcs_if_normal:
    # Preserve the reduction checks on both arms of speculative worker code.
    cmp qword ptr [rip + cg_par_acc_id], -1
    jne .Lcs_if_branches
    mov rdi, r12
    call cg_try_ifconv
    test eax, eax
    jnz .Lcs_ret
    mov rdi, r12
    call cg_try_ifconv2
    test eax, eax
    jnz .Lcs_ret
.Lcs_if_branches:
    mov rax, qword ptr [rip + cg_js_top]
    push rax
    push rax                                # [rsp] = frame base
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, rax
    call cg_collect_asg
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov rsi, qword ptr [rsp]
    call cg_collect_asg
    mov rbx, qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_branch_if_false
    mov r13, rax                            # jcc_patch_off
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_if_then_off], rax

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_block
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_block_exits
    test eax, eax
    jnz 1f
    mov rdi, qword ptr [rsp]
    call cg_js_union
1:  mov rdi, rbx
    call cg_fact_undo
    call cg_bchk_clear

    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1
    je .Lcs_if_no_else

    mov edi, 0xE9; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_emit_stmt
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_block_exits
    test eax, eax
    jnz 1f
    mov rdi, qword ptr [rsp]
    call cg_js_union
1:  mov rdi, rbx
    call cg_fact_undo

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r14 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r14], eax
    jmp .Lcs_if_join

.Lcs_if_no_else:
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax
    # `if (cond) { ...; return; }`: the rest of the enclosing block runs only when !cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_block_exits
    test eax, eax
    jz 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond
1:  mov rdi, qword ptr [rsp]
    call cg_js_union
.Lcs_if_join:
    call cg_bchk_clear
    pop rdi
    pop rdi
    call cg_js_apply
    jmp .Lcs_ret

# --- While (rotated: guard once, then the condition sits at the bottom) ---
.Lcs_while:
    # Default multi-core worker pool for pure infinite `while (true) { net.tcpAccept(...); ... }`
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_ACCEPT
    jz .Lcs_while_chk_true
    cmp qword ptr [rip + cg_has_frame], 0
    jne .Lcs_while_chk_true
    # Snapshot callee-saved regs (rbx, r12..r15), dispatch up to 8 accept workers via __rt_par_accept
    lea rdi, [rip + .Lpar_snap_save_start]
    mov esi, .Lpar_snap_save_end - .Lpar_snap_save_start
    call emit_bytes
    # lea rdi, [rip + worker_disp32] (48 8D 3D <disp32>); mov rsi, rsp (48 89 E6)
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x3D; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE6; call emit_u8
    mov edi, HELPER_PAR_ACCEPT
    mov esi, HBIT_PAR_ACCEPT
    call emit_call_helper
    # add rsp, 48; jmp .after_worker
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC4; call emit_u8; mov edi, 0x30; call emit_u8
    mov edi, 0xE9; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # Outlined accept worker(rdi=snap)
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]; sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r13], eax
    # mov rdx, rdi (48 89 FA) so .Lpar_wpro_start restores rbx..r15 from snap
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xFA; call emit_u8
    lea rdi, [rip + .Lpar_wpro_start]
    mov esi, .Lpar_wpro_end - .Lpar_wpro_start
    call emit_bytes
    inc qword ptr [rip + cg_loop_depth]
    mov rdi, r12
    call cg_loop_enter
    push rax
    call cg_bchk_clear
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_block
    mov rdi, qword ptr [rip + g_code_len]
    lea rsi, [rip + cg_cnt_offs]
    lea rdx, [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps
    call cg_bchk_clear
    mov rdi, r13
    call cg_emit_jmp_back
    mov rdi, qword ptr [rip + g_code_len]
    lea rsi, [rip + cg_brk_offs]
    lea rdx, [rip + cg_brk_depths]
    lea rcx, [rip + cg_brk_cnt]
    call cg_patch_loop_jumps
    dec qword ptr [rip + cg_loop_depth]
    pop rsi
    mov rdi, r12
    call cg_loop_leave
    lea rdi, [rip + .Lpar_wepi_start]
    mov esi, .Lpar_wepi_end - .Lpar_wepi_start
    call emit_bytes
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r14 + 4]; sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r14], eax
    jmp .Lcs_ret

.Lcs_while_chk_true:
    # Zero-branch fast path for `while (true) { ... }`
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lcs_while_norm
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BOOL
    jne .Lcs_while_norm
    cmp qword ptr [rax + NODE_OFF_A], 1
    jne .Lcs_while_norm
    inc qword ptr [rip + cg_loop_depth]
    mov r14, -1
    mov rdi, r12
    call cg_loop_enter
    mov rbx, rax
    call cg_bchk_clear
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_block
    mov rdi, qword ptr [rip + g_code_len]
    lea rsi, [rip + cg_cnt_offs]
    lea rdx, [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps
    call cg_bchk_clear
    mov rdi, r13
    call cg_emit_jmp_back
    jmp .Lcs_loop_exit

.Lcs_while_norm:
    mov rdi, r12
    call cg_sink_pick
    push rax                                # statement to run at the top of the next iteration
    inc qword ptr [rip + cg_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_branch_if_false
    mov r14, rax                            # guard jcc patch off
    mov rdi, r12
    call cg_loop_enter
    mov rbx, rax
    pop rax
    cmp rax, -1
    je 1f
    push rax
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [rsp + 8]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call cg_expr_safe
    pop rdi
    push rax
    call cg_fact_undo
    pop rax
    test eax, eax
    pop rax
    jnz .Lcs_while_sink
1:  call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]   # body start

    push qword ptr [rip + cg_bchk_n]
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_block
    pop rdi
    call cg_fact_undo
    pop rdi
    call cg_bchk_undo

    mov rdi, qword ptr [rip + g_code_len]
    lea rsi, [rip + cg_cnt_offs]
    lea rdx, [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    call cg_emit_branch_back_if_true
    jmp .Lcs_loop_exit

# The body ends with `v = e; t`, e cannot trap and v is dead after the loop: v = e moves to
# the top of the next iteration, behind the loop test, so the last iteration skips it.
.Lcs_while_sink:
    push rax
    mov edi, 0xE9; call emit_u8
    push qword ptr [rip + g_code_len]       # entry jump to the rest of the body
    xor edi, edi; call emit_u32
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rsp + 24]
    call cg_emit_stmt
    pop rdi
    call cg_fact_undo                       # the rest of the body also starts from the loop head
    mov rcx, qword ptr [rsp + 8]
    mov rax, qword ptr [rip + g_code_len]
    lea rdx, [rcx + 4]
    sub rax, rdx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + rcx], eax
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
1:  cmp rdi, qword ptr [rsp + 16]
    je 2f
    push rdi
    call cg_emit_stmt
    pop rdi
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rdi + NODE_OFF_NEXT]
    jmp 1b
2:  shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rdi + NODE_OFF_NEXT]
    call cg_emit_stmt
    pop rdi
    call cg_fact_undo
    add rsp, 16
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    call cg_emit_branch_back_if_true
    jmp .Lcs_loop_exit

# --- Classic `for (init; cond; step) { body }` ---
.Lcs_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je .Lcs_for_enter
    call cg_emit_stmt
.Lcs_for_enter:
    inc qword ptr [rip + cg_loop_depth]
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1; je .Lcs_for_body
    call cg_emit_branch_if_false
    mov r14, rax
.Lcs_for_body:
    mov rdi, r12
    call cg_loop_enter
    mov rbx, rax
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_emit_block
    # A `continue` reaches the step with the head ranges, not the ones at the end of the body
    bt rbx, 33
    jnc 1f
    mov rdi, qword ptr [rsp]
    call cg_fact_undo

1:  mov rdi, qword ptr [rip + g_code_len]
    lea rsi, [rip + cg_cnt_offs]
    lea rdx, [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps

    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je .Lcs_for_back
    call cg_emit_stmt
.Lcs_for_back:
    pop rdi
    call cg_fact_undo
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    cmp rdi, -1; je .Lcs_for_inf
    call cg_emit_branch_back_if_true
    jmp .Lcs_loop_exit
.Lcs_for_inf:
    mov rdi, r13
    call cg_emit_jmp_back

# Shared loop exit: r14 = guard jcc patch offset (or -1); patch it and the breaks to here
.Lcs_loop_exit:
    mov qword ptr [rip + cg_rax_copy_end], -1
    mov rax, qword ptr [rip + g_code_len]
    cmp r14, -1; je .Lcs_for_brks
    lea rcx, [r14 + 4]
    mov r8, rax; sub r8, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r14], r8d
.Lcs_for_brks:
    push qword ptr [rip + cg_brk_cnt]
    mov rdi, rax
    lea rsi, [rip + cg_brk_offs]
    lea rdx, [rip + cg_brk_depths]
    lea rcx, [rip + cg_brk_cnt]
    call cg_patch_loop_jumps
    pop rax
    cmp rax, qword ptr [rip + cg_brk_cnt]
    jne 1f                                  # a break jumped here -> drop loop-cond bchk facts
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_WHILE
    jne 1f
    cmp r14, -1
    jne 2f                                  # normal while with 0 breaks -> keep loop-cond bchk facts!
1:  call cg_bchk_clear
2:  dec qword ptr [rip + cg_loop_depth]
    mov rdi, r12
    mov rsi, rbx
    call cg_loop_leave
    jmp .Lcs_ret

# --- Register-Allocated Safe Range `for (let i of start..[=]end) { body }` ---
.Lcs_for_range:
    # If marked FLAG_PAR_LOOP (default multi-core, provably pure reduction), emit parallel worker
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jnz .Lcs_for_range_par

    # Hardware ERMS `rep stosb`/`rep stosq` for `for (i of 0..[=]end) { s[i] = 0; }`
    mov rdi, r12
    call cg_try_for_zero_fill
    test eax, eax
    jnz .Lcs_ret

    # var_id of `i` = NODE_OFF_SYM; var_id of hidden `end` = high 32 bits of NODE_OFF_D
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_store_var_rax

    mov rdi, r12
    call cg_fr_const_end
    test eax, eax
    jnz .Lfr_end_done
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32                             # end_var_id
    mov edi, eax
    call cg_store_var_rax
.Lfr_end_done:
    mov rdi, r12
    call cg_loop_enter
    mov rbx, rax

    inc qword ptr [rip + cg_loop_depth]
    mov rdi, r12
    call cg_emit_range_cmp
    mov edi, 0x0F; call emit_u8
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    mov edi, 0x8D                           # jge
    jz 1f
    mov edi, 0x8F                           # jg
1:  call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]   # body start

    push qword ptr [rip + cg_fact_n]
    mov rdi, r12
    call cg_range_loop_facts
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_emit_block
    pop rdi
    call cg_fact_undo

    mov rdi, qword ptr [rip + g_code_len]
    lea rsi, [rip + cg_cnt_offs]
    lea rdx, [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps

    # Increment `i` by 1 (in-register `add r_i, 1` or `[rbp+off] += 1`)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lfr_inc_stack
    mov edi, eax
    mov esi, 1
    call emit_add_reg_imm
    jmp .Lfr_back
.Lfr_inc_stack:
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0x85; call emit_u8
    pop rdi; call emit_u32
    mov edi, 0x01; call emit_u8

.Lfr_back:
    mov rdi, r12
    call cg_emit_range_cmp
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    mov edi, 0xC                            # jl
    jz 1f
    mov edi, 0xE                            # jle
1:  mov rsi, r13
    call cg_emit_jcc_back
    jmp .Lcs_loop_exit

# --- Default Multi-Core Parallel `for (let i of start..[=]end)` Reduction ---
.Lcs_for_range_par:
    mov rdi, r12
    call cg_loop_enter
    push rax
    push rax
    mov qword ptr [rip + cg_par_fb_initial], -1
    mov qword ptr [rip + cg_par_fb_jne], -1
    mov qword ptr [rip + cg_par_fb_call], -1
    mov qword ptr [rip + cg_par_fb_skip], -1

    # 1. Snapshot parent's 5 callee-saved regs (rbx, r12, r13, r14, r15) on stack
    # +40 replay mode, +48 start, +56 end_excl
    lea rdi, [rip + .Lpar_snap_save_mod_start]
    mov esi, .Lpar_snap_save_mod_end - .Lpar_snap_save_mod_start
    call emit_bytes

.Lpar_eval_bounds:
    # 2. Evaluate start -> push; evaluate end (+1 if inclusive) -> rsi; pop rdi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push start
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_expr
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz .Lpar_end_ready
    # add rax, 1 (convert inclusive `..=` to exclusive end_excl)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC0; call emit_u8; mov edi, 0x01; call emit_u8
.Lpar_end_ready:
    # mov rsi, rax (48 89 C6); pop rdi (5F); mov r8, rsp (49 89 E0)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, 0x49; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE0; call emit_u8

    # Save start & end_excl into [rsp+48], [rsp+56] for exact sequential fallback if any term < 0
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x7C; call emit_u8; mov edi, 0x24; call emit_u8; mov edi, 0x30; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x74; call emit_u8; mov edi, 0x24; call emit_u8; mov edi, 0x38; call emit_u8
    # A nonzero initial value may change prefix overflow or the first residue.
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_get_var_loc
    mov edi, 0x83; mov esi, eax; mov edx, 7; call emit_rex_op_rm
    xor edi, edi; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x85; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_par_fb_initial], rax
    xor edi, edi; call emit_u32

    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_MOD
    jz .Lpar_mod_zero
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    shr eax, 16
    lea rdx, [rip + g_par_mod_vals]
    mov rdi, qword ptr [rdx + rax * 8]
    push rdi
    # movabs rcx, mod_const (48 B9 <imm64>)
    mov edi, 0x48; call emit_u8; mov edi, 0xB9; call emit_u8
    pop rdi; call emit_u64
    jmp .Lpar_lea_worker
.Lpar_mod_zero:
    # xor ecx, ecx (31 C9)
    mov edi, 0x31; call emit_u8; mov edi, 0xC9; call emit_u8

.Lpar_lea_worker:
    # 4. lea rdx, [rip + worker_disp32] (48 8D 15 <disp32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x15; call emit_u8
    mov r13, qword ptr [rip + g_code_len]   # worker_lea_patch_off
    xor edi, edi; call emit_u32

    # 5. call __rt_par_for(rdi=start, rsi=end_excl, rdx=worker, rcx=mod_const, r8=snap)
    mov edi, HELPER_PAR_FOR
    mov esi, HBIT_PAR_FOR
    call emit_call_helper

    # Replay on either a suspect term or overflow while merging chunks.
    mov edi, 0x48; call emit_u8
    mov edi, 0x0B; call emit_u8
    mov edi, 0x54; call emit_u8
    mov edi, 0x24; call emit_u8
    mov edi, 40; call emit_u8               # or rdx, [rsp + 40]
    mov edi, 0x0F; call emit_u8; mov edi, 0x85; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_par_fb_jne], rax
    xor edi, edi; call emit_u32
    # add rsp, 64 (48 83 C4 40)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC4; call emit_u8; mov edi, 0x40; call emit_u8
    # The initial value was zero and the pool already applied any modulus.
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_get_var_loc
    mov edi, 0x89; mov esi, eax; xor edx, edx; call emit_rex_op_rm
    # 8. jmp .after_worker (E9 <rel32>)
    mov edi, 0xE9; call emit_u8
    mov r14, qword ptr [rip + g_code_len]   # skip_jmp_patch_off
    xor edi, edi; call emit_u32

    # Replay with the real initial value and original iteration order.
    mov rax, qword ptr [rip + g_code_len]
    mov r8, qword ptr [rip + g_code_buf]
    mov r9, qword ptr [rip + cg_par_fb_initial]
    lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx
    mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rip + cg_par_fb_jne]
    lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx
    mov dword ptr [r8 + r9], edx
    # mov qword ptr [rsp + 40], -1 (48 C7 44 24 28 FF FF FF FF)
    mov edi, 0x48; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, 0x44; call emit_u8; mov edi, 0x24; call emit_u8; mov edi, 0x28; call emit_u8
    mov edi, -1; call emit_u32
    # mov rdi, [rsp + 48]; mov rsi, [rsp + 56]; mov rdx, rsp
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x7C; call emit_u8; mov edi, 0x24; call emit_u8; mov edi, 0x30; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x74; call emit_u8; mov edi, 0x24; call emit_u8; mov edi, 0x38; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE2; call emit_u8
    # call worker (E8 <rel32>)
    mov edi, 0xE8; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_par_fb_call], rax
    xor edi, edi; call emit_u32
    # add rsp, 64 (48 83 C4 40); mov r_acc, rax; jmp .after_worker
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC4; call emit_u8; mov edi, 0x40; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_get_var_loc
    mov edi, 0x89; mov esi, eax; xor edx, edx; call emit_rex_op_rm
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_par_fb_skip], rax
    xor edi, edi; call emit_u32

.Lpar_emit_worker:
    # --- Outlined Worker Function: worker(rdi=chunk_start, rsi=chunk_end_excl, rdx=snap) -> rax ---
    mov rax, qword ptr [rip + g_code_len]   # worker_start
    # Patch `lea rdx, [rip + disp32]` at r13 and optional fallback `call worker`
    lea rcx, [r13 + 4]
    mov rdx, rax; sub rdx, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r13], edx
    mov r9, qword ptr [rip + cg_par_fb_call]
    cmp r9, -1
    je .Lpar_w_pro
    lea rcx, [r9 + 4]
    mov rdx, rax; sub rdx, rcx
    mov dword ptr [r8 + r9], edx

.Lpar_w_pro:
    # Worker prologue: push rbx, r12..r15 (40B -> rsp % 16 == 0) + optional rbp frame
    lea rdi, [rip + .Lpar_wpro_start]
    mov esi, .Lpar_wpro_end - .Lpar_wpro_start
    call emit_bytes

    # Always establish rbp frame and save snap (rdx) at [rbp - snap_off]
    mov edi, 0x55; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE5; call emit_u8
    mov rcx, 8
    cmp qword ptr [rip + cg_has_frame], 0
    je 1f
    mov rcx, qword ptr [rip + cg_frame_bytes]
    add rcx, 8
1:  mov qword ptr [rip + cg_par_snap_off], rcx
    add rcx, 15; and rcx, -16; add rcx, 8
    push rcx
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xEC; call emit_u8
    pop rdi; call emit_u32
    # mov qword ptr [rbp - snap_off], rdx (48 89 95 <-snap_off>)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x95; call emit_u8
    mov rax, qword ptr [rip + cg_par_snap_off]
    neg rax
    mov edi, eax; call emit_u32

.Lpar_w_init:
    # Copy chunk_start (rdi) -> iv_reg, chunk_end_excl (rsi) -> end_reg, zero acc_reg
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc                     # iv_reg_id (0..8)
    push rax
    # mov iv_reg, rdi (89 /r with reg=7(rdi))
    mov edi, 0x89; mov esi, eax; mov edx, 7; call emit_rex_op_rm
    pop rbx                                 # rbx = iv_reg_id

    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    call cg_get_var_loc                     # end_reg_id
    push rax
    # mov end_reg, rsi (89 /r with reg=6(rsi))
    mov edi, 0x89; mov esi, eax; mov edx, 6; call emit_rex_op_rm
    pop r13                                 # r13 = end_reg_id

    # Zero private accumulator reg (skipped when [snap+40] == -1 sequential fallback)
    # cmp qword ptr [rdx + 40], -1 (48 83 7A 28 FF); je <disp8>
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0x7A; call emit_u8; mov edi, 0x28; call emit_u8; mov edi, 0xFF; call emit_u8
    mov edi, 0x74; call emit_u8
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_get_var_loc
    mov edi, eax
    xor esi, esi
    call emit_mov_reg_imm64
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r15 + 1]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov byte ptr [r8 + r15], al
.Lpar_w_loop:
    # Worker loop: while (iv_reg < end_reg) { body; iv_reg += 1; }
    inc qword ptr [rip + cg_loop_depth]
    mov rax, qword ptr [rip + g_code_len]
    push rax                                # save wloop_start

    mov edi, ebx
    mov esi, r13d
    call emit_cmp_rr                        # cmp iv_reg, end_reg
    # jge .wdone (0F 8D <rel32>)
    mov edi, 0x0F; call emit_u8; mov edi, 0x8D; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    push rax                                # save wloop_jge_off
    xor edi, edi; call emit_u32

    push rbx                                # preserve iv_reg_id across body
    push qword ptr [rip + cg_fact_n]
    mov rdi, r12
    call cg_range_loop_facts
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    mov qword ptr [rip + cg_par_acc_id], rax
.Lpar_w_emit_body:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_emit_block
    mov qword ptr [rip + cg_par_acc_id], -1
    pop rdi
    call cg_fact_undo
    pop rbx

    mov rdi, qword ptr [rip + g_code_len]
    lea rsi, [rip + cg_cnt_offs]
    lea rdx, [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps

    mov edi, ebx; mov esi, 1; call emit_add_reg_imm

    pop r13                                 # wloop_jge_off
    pop rax                                 # wloop_start
    # jmp wloop_start
    mov rdi, rax
    call cg_emit_jmp_back

    # Patch wloop_jge_off -> .wdone
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    mov r8, rax; sub r8, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], r8d

    mov rdi, rax
    lea rsi, [rip + cg_brk_offs]
    lea rdx, [rip + cg_brk_depths]
    lea rcx, [rip + cg_brk_cnt]
    call cg_patch_loop_jumps
    dec qword ptr [rip + cg_loop_depth]

    # Return private acc_reg in RAX
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_load_var_rax

    mov edi, 0xC9; call emit_u8             # leave
.Lpar_w_epi:
    lea rdi, [rip + .Lpar_wepi_start]
    mov esi, .Lpar_wepi_end - .Lpar_wepi_start
    call emit_bytes

    # Patch skip_jmp_patch_off (r14) and optional fallback skip -> .after_worker
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r14 + 4]
    mov r8, rax; sub r8, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r14], r8d
    mov r9, qword ptr [rip + cg_par_fb_skip]
    cmp r9, -1
    je .Lpar_done_clean
    lea rcx, [r9 + 4]
    mov r8, rax; sub r8, rcx
    mov dword ptr [rdx + r9], r8d
.Lpar_done_clean:
    pop rsi
    pop rsi
    mov rdi, r12
    call cg_loop_leave
    jmp .Lcs_ret

# --- Array variable initialization / assignment ---
.Lcs_arr_init:
    mov r13d, eax                           # array type
    mov eax, r13d
    and eax, 15
    mov qword ptr [rip + cg_arr_elem], rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r14d, eax                           # base offset from rbp
    mov rbx, qword ptr [r12 + NODE_OFF_A]   # rhs node idx
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ARRAY_LIT
    jne .Lcs_arr_copy
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_ARR_REPEAT
    jnz .Lcs_arr_fill
    # [a, b, c]: store each element in place
    mov rbx, qword ptr [rax + NODE_OFF_A]
.Lcs_arr_elem:
    cmp rbx, -1
    je .Lcs_ret
    mov rdi, rbx
    call cg_emit_expr
    mov edi, 6
    mov esi, r14d
    call cg_emit_lea_rbp                    # lea rsi, [rbp + offset]
    mov rdi, qword ptr [rip + cg_arr_elem]
    call cg_emit_store_rsi
    mov rax, qword ptr [rip + cg_arr_elem]
    lea rcx, [rip + g_ty_size]
    movzx eax, byte ptr [rcx + rax]
    add r14d, eax
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcs_arr_elem
.Lcs_arr_fill:
    # [0; N] fast zero-fill via `rep stosq` / `rep stosb`
    mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, -1; je .Lcs_arr_fill_loop
    mov rcx, rdx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rcx + NODE_OFF_KIND]
    cmp esi, NODE_INT;  je 1f
    cmp esi, NODE_BOOL; jne .Lcs_arr_fill_loop
1:  cmp qword ptr [rcx + NODE_OFF_A], 0
    jne .Lcs_arr_fill_loop
    # Zero-fill: xor eax, eax; lea rdi, [rbp + off]; mov ecx, count; rep stosq / rep stosb
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 7; mov esi, r14d; call cg_emit_lea_rbp
    mov eax, r13d; shr eax, 16              # element count N
    mov rcx, qword ptr [rip + cg_arr_elem]
    lea rdx, [rip + g_ty_size]
    movzx ecx, byte ptr [rdx + rcx]
    imul eax, ecx                           # total_bytes
    test eax, 7
    jnz 2f
    shr eax, 3
    push rax
    mov edi, 0xB9; call emit_u8; pop rdi; call emit_u32
    mov edi, 0xF3; call emit_u8; mov edi, 0x48; call emit_u8; mov edi, 0xAB; call emit_u8
    jmp .Lcs_ret
2:  push rax
    mov edi, 0xB9; call emit_u8; pop rdi; call emit_u32
    mov edi, 0xF3; call emit_u8; mov edi, 0xAA; call emit_u8
    jmp .Lcs_ret
.Lcs_arr_fill_loop:
    # [value; N]: evaluate once, then store N times
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 6
    mov esi, r14d
    call cg_emit_lea_rbp
    mov edi, 0xB9; call emit_u8             # mov ecx, N
    mov edi, r13d
    shr edi, 16
    call emit_u32
    mov rbx, qword ptr [rip + g_code_len]   # loop start
    mov rdi, qword ptr [rip + cg_arr_elem]
    call cg_emit_store_rsi
    mov edi, 0x48; call emit_u8
    mov edi, 0x83; call emit_u8
    mov edi, 0xC6; call emit_u8
    mov rax, qword ptr [rip + cg_arr_elem]
    lea rcx, [rip + g_ty_size]
    movzx edi, byte ptr [rcx + rax]
    call emit_u8                            # add rsi, element size
    mov edi, 0xFF; call emit_u8
    mov edi, 0xC9; call emit_u8
    mov edi, 0x75; call emit_u8
    mov rax, rbx
    sub rax, qword ptr [rip + g_code_len]
    sub rax, 1
    mov edi, eax
    call emit_u8                            # jnz loop start
    jmp .Lcs_ret
.Lcs_arr_copy:
    # xs = ys: copy the whole array
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax
    mov edi, 6
    call cg_emit_lea_rbp                    # lea rsi, [rbp + src]
    mov edi, 7
    mov esi, r14d
    call cg_emit_lea_rbp                    # lea rdi, [rbp + dst]
    mov edi, 0xB9; call emit_u8             # mov ecx, byte count
    mov eax, r13d
    shr eax, 16
    mov rcx, qword ptr [rip + cg_arr_elem]
    lea rdx, [rip + g_ty_size]
    movzx ecx, byte ptr [rdx + rcx]
    imul eax, ecx
    mov edi, eax
    call emit_u32
    mov edi, 0xF3; call emit_u8
    mov edi, 0xA4; call emit_u8
    jmp .Lcs_ret

# --- `xs[i] = v` / `xs[i] op= v` ---
.Lcs_index_assign:
    # Fast path 1a: `comp[idx_reg] = imm8` on 1-byte slice in regs (3 instructions)
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    jne .Lcs_ia_generic
    mov rdi, r12
    call cg_try_slice1_info
    test eax, eax
    jz .Lcs_ia_try8
    mov r8, qword ptr [r12 + NODE_OFF_A]
    cmp r8, -1; je .Lcs_ia_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lcs_ia_generic
    mov r9, qword ptr [r12 + NODE_OFF_B]
    cmp r9, -1; je .Lcs_ia_generic
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r9 + NODE_OFF_KIND]
    cmp eax, NODE_INT;  je 1f
    cmp eax, NODE_BOOL; jne .Lcs_ia_generic
1:  push rcx; push rdx; push r8; push r9
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r9; pop r8; pop rdx; pop rcx
    cmp eax, 0; jl .Lcs_ia_generic
    push rcx; push rdx; push rax; push r8; push r9
    mov rdi, r12; call cg_set_loc
    pop r9; pop r8
    mov edi, dword ptr [rsp]
    mov esi, dword ptr [rsp + 8]
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    push r9
    call cg_emit_slice_bchk_var
    pop r9
    pop rcx; add rsp, 8; pop rdx
    lea r8, [rip + .Lreg_hw]
    movzx edx, byte ptr [r8 + rdx]          # ptr_hw
    movzx ecx, byte ptr [r8 + rcx]          # idx_hw
    xor edi, edi                            # mov byte [ptr+idx], imm8
    mov esi, dword ptr [r9 + NODE_OFF_A]
    call emit_sib1_op
    jmp .Lcs_ret

.Lcs_ia_try8:
    # Fast path 1b: `xs[idx_reg] = rhs` on an 8-byte slice in regs (zero push/pop, 1-insn store)
    mov rdi, r12
    call cg_try_slice8_info
    test eax, eax
    jz .Lcs_ia_generic
    mov r8, qword ptr [r12 + NODE_OFF_A]
    cmp r8, -1; je .Lcs_ia_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_ia_try8_accum
    push rcx                                # ptr_reg
    push rdx                                # len_reg
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop rdx
    pop rcx
    cmp eax, 0
    jl .Lcs_ia_generic
    mov r13d, eax                           # idx_reg
    mov r14d, ecx                           # ptr_reg
    # Sub-case A: rhs is a reg-allocated NODE_IDENT -> direct `mov [ptr + idx*8], rhs_reg`
    mov r8, qword ptr [r12 + NODE_OFF_B]
    cmp r8, -1; je .Lcs_ia_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_ia_fast_expr
    push rdx                                # len_reg
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop rdx
    cmp eax, 0
    jl .Lcs_ia_fast_expr
    push rax                                # rhs_reg
    push rdx                                # len_reg
    mov rdi, r12
    call cg_set_loc
    mov r8, qword ptr [r12 + NODE_OFF_A]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov edi, r13d
    pop rsi                                 # len_reg
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    pop rsi                                 # rhs_reg
    lea r8, [rip + .Lreg_hw]
    movzx esi, byte ptr [r8 + rsi]
    movzx edx, byte ptr [r8 + r14]
    movzx ecx, byte ptr [r8 + r13]
    mov edi, 0x89
    call emit_sib8_op
    jmp .Lcs_ret
.Lcs_ia_fast_expr:
    # Sub-case B: rhs has no calls -> check bounds, eval rhs -> rax, `mov [ptr + idx*8], rax`
    push rdx
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_node_has_call
    pop rdx
    test eax, eax
    jnz .Lcs_ia_generic
    push rdx
    mov rdi, r12
    call cg_set_loc
    mov r8, qword ptr [r12 + NODE_OFF_A]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov edi, r13d
    pop rsi
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_expr
    lea r8, [rip + .Lreg_hw]
    xor esi, esi                            # rax = hw 0
    movzx edx, byte ptr [r8 + r14]
    movzx ecx, byte ptr [r8 + r13]
    mov edi, 0x89
    call emit_sib8_op
    jmp .Lcs_ret

.Lcs_ia_try8_accum:
    # Fast path 1c: `c[u + v] = c[u + v] +% expr` (8-byte slice in regs, call-free expr)
    # Single bounds check + `lea rdi, [ptr + idx*8]` + eval expr + `add [rdi], rax`
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lcs_ia_generic
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_PLUS;   jne .Lcs_ia_generic
    mov r9, qword ptr [r12 + NODE_OFF_B]
    cmp r9, -1; je .Lcs_ia_generic
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY;      jne .Lcs_ia_generic
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_PLUS_WRAP;   jne .Lcs_ia_generic
    mov r10, qword ptr [r9 + NODE_OFF_A]
    cmp r10, -1; je .Lcs_ia_generic
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INDEX; jne .Lcs_ia_generic
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp dword ptr [r10 + NODE_OFF_SYM], eax; jne .Lcs_ia_generic
    # Verify both index expressions are `IDENT(u) + IDENT(v)` with identical (u, v)
    mov r11, qword ptr [r10 + NODE_OFF_A]
    cmp r11, -1; je .Lcs_ia_generic
    shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_BINARY; jne .Lcs_ia_generic
    cmp dword ptr [r11 + NODE_OFF_EXTRA], TOK_PLUS;   jne .Lcs_ia_generic
    push rcx; push rdx; push r9
    mov rax, qword ptr [r8 + NODE_OFF_A];  shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [r11 + NODE_OFF_A]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 9f
    mov esi, dword ptr [rax + NODE_OFF_SYM]
    cmp dword ptr [rcx + NODE_OFF_SYM], esi; jne 9f
    mov rax, qword ptr [r8 + NODE_OFF_B];  shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [r11 + NODE_OFF_B]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 9f
    mov esi, dword ptr [rax + NODE_OFF_SYM]
    cmp dword ptr [rcx + NODE_OFF_SYM], esi; jne 9f
    mov rdi, qword ptr [r9 + NODE_OFF_B]
    call cg_node_has_call
    test eax, eax; jnz 9f
    pop r9; pop r14; pop r13                # r13 = ptr_reg, r14 = len_reg, r9 = rhs binary ptr
    push r9
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # idx -> rax
    mov rdi, r12; call cg_set_loc
    mov esi, r14d
    call cg_emit_slice_bchk_rax
    # lea rdi, [ptr_hw + rax*8]
    lea r8, [rip + .Lreg_hw]
    mov edi, 0x8D; mov esi, 7
    movzx edx, byte ptr [r8 + r13]
    xor ecx, ecx                            # rax = hw 0
    call emit_sib8_op
    pop r9
    mov rdi, qword ptr [r9 + NODE_OFF_B]
    call cg_emit_expr                       # addend -> rax (rdi preserved)
    # add qword ptr [rdi], rax (48 01 07)
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0x07; call emit_u8
    jmp .Lcs_ret
9:  pop r9; pop rdx; pop rcx

.Lcs_ia_generic:
    # Checked local histogram updates: add [rbp + rax*8 + disp32], imm8.
    # Keep the original overflow trap and never modify shared storage early.
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_PLUS; jne .Lcs_ia_mov
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_I64; jne .Lcs_ia_slow
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lcs_ia_slow
    mov r13, qword ptr [rax + NODE_OFF_A]
    movsx rcx, r13b
    cmp rcx, r13; jne .Lcs_ia_slow
    mov rdi, r12; call cg_masked_array
    test eax, eax; jz .Lcs_ia_slow
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov rdi, r12; call cg_set_loc
    mov edi, 0xC5848348; call emit_u32
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_get_var_loc
    mov edi, eax; call emit_u32
    mov edi, r13d; call emit_u8
    mov edi, 0x71; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    jmp .Lcs_ret
.Lcs_ia_mov:
    # If either slice component spilled to the stack, the address helper
    # can still store a register source without pushing it onto the stack.
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    jne .Lcs_ia_slow
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jb .Lcs_ia_slow
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lcs_ia_slow
    and ecx, 15
    lea rdx, [rip + g_ty_size]
    cmp byte ptr [rdx + rcx], 8; jne .Lcs_ia_slow
    mov r8, qword ptr [r12 + NODE_OFF_B]
    cmp r8, -1; je .Lcs_ia_slow
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_ia_slow
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0; jl .Lcs_ia_slow
    mov r13d, eax                           # rhs_reg
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # index -> rax
    mov rdi, r12
    call cg_set_loc
    # Store directly through a register slice with the computed index in rax.
    mov rdi, r12
    call cg_try_slice8_info
    test eax, eax
    jz .Lcs_ia_addr
    mov r14d, ecx
    mov esi, edx
    call cg_emit_slice_bchk_rax
    lea r8, [rip + .Lreg_hw]
    movzx esi, byte ptr [r8 + r13]
    movzx edx, byte ptr [r8 + r14]
    xor ecx, ecx
    mov edi, 0x89
    call emit_sib8_op
    jmp .Lcs_ret
.Lcs_ia_addr:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call cg_emit_elem_addr                  # bounds check + rsi = &arr[idx]
    # Direct `mov qword ptr [rsi], rhs_reg`: REX(0x48|(rhs_hi<<2)) 89 (0x06|(rhs_r3<<3))
    lea rcx, [rip + .Lreg_hi]
    movzx edi, byte ptr [rcx + r13]
    shl edi, 2; or edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx edi, byte ptr [rcx + r13]
    shl edi, 3; or edi, 0x06; call emit_u8
    jmp .Lcs_ret

.Lcs_ia_slow:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # index -> rax
    mov rdi, r12
    call cg_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call cg_emit_elem_addr                  # bounds check, rsi = &xs[i]
    mov edi, 0x56; call emit_u8             # push rsi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_expr                       # rhs -> rax
    mov edi, 0x5E; call emit_u8             # pop rsi
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    je .Lcs_ia_store
    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0xC1; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_load_rsi                   # rax = old value, rcx = rhs
    mov rdi, r12
    call cg_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_binop_rc
.Lcs_ia_store:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_store_rsi
    jmp .Lcs_ret

.Lcs_field_assign:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # rax = base struct ptr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_emit_add_rax_imm32              # rax = &base.field
    mov edi, 0x50; call emit_u8             # push field addr
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_expr                       # rax = rhs value or agg ptr
    mov edi, 0x5E; call emit_u8             # pop rsi (= &base.field)
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lcs_fa_agg
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    je .Lcs_fa_store
    # Compound assignment on scalar field: rcx = rhs, rax = old value
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_load_rsi
    mov rdi, r12
    call cg_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_binop_rc
.Lcs_fa_store:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 1f
    mov edi, TY_I64
1:  call cg_emit_store_rsi
    jmp .Lcs_ret
.Lcs_fa_agg:
    # mov rdi, rsi (48 89 F7); mov rsi, rax (48 89 C6); rep movsb
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xF7; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_exact_size
    mov edi, eax
    call cg_emit_rep_movsb
    jmp .Lcs_ret

# --- `for (let v of xs) { body }` ---
.Lcs_for_each:
    mov rdi, r12
    call cg_loop_enter
    push rax
    # Only reduce a single wrapping add or XOR on a plain i64 slice.
    # A checked sum must keep its sequential intermediate overflow checks.
    cmp qword ptr [rip + g_target], TARGET_X86_64; je .Lfe_check
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; je .Lfe_check
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; jne .Lfe_normal
.Lfe_check:
    movzx eax, byte ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_SLICE_BASE + TY_I64; je 1f
    cmp eax, TY_MSLICE_BASE + TY_I64; jne .Lfe_normal
1:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, -1; call cg_if_single_asg
    cmp rax, -1; je .Lfe_normal
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lfe_normal
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lfe_normal
    mov r14d, dword ptr [rax + NODE_OFF_EXTRA]
    cmp r14d, TOK_PLUS_WRAP; je 1f
    cmp r14d, TOK_CARET; jne .Lfe_normal
1:  mov r13d, edx
    cmp r13d, CG_MAX_VARS; jae .Lfe_normal
    lea rcx, [rip + cg_var_addr]
    cmp byte ptr [rcx + r13], 0; jne .Lfe_normal
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lfe_normal
    cmp dword ptr [rcx + NODE_OFF_SYM], r13d; jne .Lfe_normal
    mov rcx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lfe_normal
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, r13d; je .Lfe_normal
    cmp dword ptr [rcx + NODE_OFF_SYM], eax; jne .Lfe_normal
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rax + NODE_OFF_SYM]
    mov edi, ebx; call cg_load_var_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    lea edi, [rbx + 1]; call cg_load_var_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    mov edi, r13d; call cg_load_var_rax
    lea rdi, [rip + .Lfold_sum]
    mov esi, .Lfold_sum_end - .Lfold_sum
    cmp r14d, TOK_PLUS_WRAP; je 2f
    lea rdi, [rip + .Lfold_xor]
    mov esi, .Lfold_xor_end - .Lfold_xor
2:  call emit_bytes
    mov edi, r13d; call cg_store_var_rax
    pop rsi
    mov rdi, r12
    call cg_loop_leave
    jmp .Lcs_ret
.Lfe_normal:
    push qword ptr [rsp]
    # idx = 0
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov ebx, eax                            # hidden index var id
    # Fast reg-allocated path for 8-byte slice `for (const v of xs)` (zero rax/rsi churn!)
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jb .Lcs_fe_slow
    cmp ecx, TY_ARRAY_BASE; jae .Lcs_fe_slow
    and ecx, 15
    lea rdx, [rip + g_ty_size]
    cmp byte ptr [rdx + rcx], 8; jne .Lcs_fe_slow
    mov edi, ebx; call cg_get_var_loc; cmp eax, 0; jl .Lcs_fe_slow
    push rax                                # [rsp+24] idx_reg
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_get_var_loc; cmp eax, 0; jl .Lcs_fe_slow1
    push rax                                # [rsp+16] v_reg
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; push rdi; call cg_get_var_loc; pop rdi; cmp eax, 0; jl .Lcs_fe_slow2
    push rax                                # [rsp+8] ptr_reg
    inc edi; call cg_get_var_loc; cmp eax, 0; jl .Lcs_fe_slow3
    push rax                                # [rsp+0] len_reg
    # Emit: xor idx_reg, idx_reg -> loop: cmp idx, len; jge exit; mov v_reg, [ptr+idx*8]; body; add idx, 1; jmp loop
    mov edi, dword ptr [rsp + 24]
    xor esi, esi
    call emit_mov_reg_imm64
    inc qword ptr [rip + cg_loop_depth]
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rsp + 24]
    mov esi, dword ptr [rsp + 0]
    call emit_cmp_rr
    mov edi, 0x0F; call emit_u8
    mov edi, 0x8D; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    lea r8, [rip + .Lreg_hw]
    mov eax, dword ptr [rsp + 16]; movzx esi, byte ptr [r8 + rax] # v_hw
    mov eax, dword ptr [rsp + 8];  movzx edx, byte ptr [r8 + rax] # ptr_hw
    mov eax, dword ptr [rsp + 24]; movzx ecx, byte ptr [r8 + rax] # idx_hw
    mov edi, 0x8B
    call emit_sib8_op
    push rbx
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_emit_block
    pop rdi
    call cg_fact_undo
    pop rbx
    mov rdi, qword ptr [rip + g_code_len]
    lea rsi, [rip + cg_cnt_offs]
    lea rdx, [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps
    mov edi, dword ptr [rsp + 24]
    mov esi, 1
    call emit_add_reg_imm
    mov rdi, r13
    call cg_emit_jmp_back
    add rsp, 32
    jmp .Lcs_fe_exit
.Lcs_fe_slow3: add rsp, 8
.Lcs_fe_slow2: add rsp, 8
.Lcs_fe_slow1: add rsp, 8
.Lcs_fe_slow:
    mov edi, 0x31; call emit_u8
    mov edi, 0xC0; call emit_u8
    mov edi, ebx
    call cg_store_var_rax
    inc qword ptr [rip + cg_loop_depth]
    mov r13, qword ptr [rip + g_code_len]   # loop start
    mov edi, ebx
    call cg_load_var_rax
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lcs_fe_vec_len
    cmp ecx, TY_ARRAY_BASE
    jb .Lcs_fe_slice_len
    mov edi, 0x48; call emit_u8
    mov edi, 0x3D; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    shr edi, 16
    call emit_u32                           # cmp rax, N
    jmp .Lcs_fe_jcc
.Lcs_fe_vec_len:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_emit_vec_ptr_rsi                # rsi = &vec (rax = idx intact)
    mov edi, 0x48; call emit_u8
    mov edi, 0x3B; call emit_u8
    mov edi, 0x46; call emit_u8
    mov edi, 0x08; call emit_u8             # cmp rax, [rsi + 8]
    jmp .Lcs_fe_jcc
.Lcs_fe_slice_len:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    call cg_get_var_loc
    cmp eax, 0
    jl .Lcs_fe_len_stack
    mov edi, 0x3B
    mov esi, eax
    xor edx, edx
    call emit_rex_op_rm                     # cmp rax, len_reg
    jmp .Lcs_fe_jcc
.Lcs_fe_len_stack:
    push rax
    mov edi, 0x48; call emit_u8
    mov edi, 0x3B; call emit_u8
    mov edi, 0x85; call emit_u8
    pop rdi
    call emit_u32                           # cmp rax, [rbp + len]
.Lcs_fe_jcc:
    mov edi, 0x0F; call emit_u8
    mov edi, 0x8D; call emit_u8
    mov r14, qword ptr [rip + g_code_len]   # exit jump patch offset
    xor edi, edi; call emit_u32
    # element = xs[idx] (rax still holds idx; in range by construction)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    xor edx, edx
    call cg_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    and edi, 15
    call cg_emit_load_rsi
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_store_var_rax

    push rbx
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_emit_block
    pop rdi
    call cg_fact_undo
    pop rbx

    mov rdi, qword ptr [rip + g_code_len]
    lea rsi, [rip + cg_cnt_offs]
    lea rdx, [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps
    # idx += 1
    mov edi, ebx
    call cg_load_var_rax
    mov edi, 0x48; call emit_u8
    mov edi, 0x83; call emit_u8
    mov edi, 0xC0; call emit_u8
    mov edi, 0x01; call emit_u8
    mov edi, ebx
    call cg_store_var_rax
    mov rdi, r13
    call cg_emit_jmp_back
.Lcs_fe_exit:
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r14 + 4]
    mov r8, rax
    sub r8, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r14], r8d
    mov rdi, rax
    lea rsi, [rip + cg_brk_offs]
    lea rdx, [rip + cg_brk_depths]
    lea rcx, [rip + cg_brk_cnt]
    call cg_patch_loop_jumps
    dec qword ptr [rip + cg_loop_depth]
    pop rsi
    pop rsi
    mov rdi, r12
    call cg_loop_leave
    jmp .Lcs_ret

.Lcs_break:
    mov edi, 0xE9; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov rax, qword ptr [rip + cg_brk_cnt]
    lea rcx, [rip + cg_brk_offs];   mov dword ptr [rcx + rax * 4], ebx
    lea rcx, [rip + cg_brk_depths]; mov rdx, qword ptr [rip + cg_loop_depth]
    mov dword ptr [rcx + rax * 4], edx
    inc rax; mov qword ptr [rip + cg_brk_cnt], rax
    jmp .Lcs_ret

.Lcs_continue:
    mov edi, 0xE9; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov rax, qword ptr [rip + cg_cnt_cnt]
    lea rcx, [rip + cg_cnt_offs];   mov dword ptr [rcx + rax * 4], ebx
    lea rcx, [rip + cg_cnt_depths]; mov rdx, qword ptr [rip + cg_loop_depth]
    mov dword ptr [rcx + rax * 4], edx
    inc rax; mov qword ptr [rip + cg_cnt_cnt], rax
    jmp .Lcs_ret

.Lcs_expr:
    mov rax, r12
    sub rax, qword ptr [rip + g_nodes]
    shr rax, NODE_SHIFT
    cmp rax, qword ptr [rip + cg_tail_void_stmt]
    jne 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_void_tail_call
    test eax, eax
    jnz .Lcs_ret
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr

.Lcs_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# cg_fp_tree(rdi=node ptr, esi=xmm index, edx=0 validate / 1 emit) -> eax=success.
# Keep arithmetic subtrees in volatile XMM0..5. Validate before emitting so calls,
# checks, casts, and deep trees can use normal left-to-right code generation.
cg_fp_tree:
    cmp esi, 6
    jae .Lfpt_reject
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13d, esi
    mov r14d, edx
    mov r15d, dword ptr [r12 + NODE_OFF_TYPE]
    cmp r15d, TY_F64
    je .Lfpt_node
    cmp r15d, TY_F32
    jne .Lfpt_no
.Lfpt_node:
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_IDENT
    je .Lfpt_var
    cmp eax, NODE_FLOAT
    je .Lfpt_leaf
    cmp eax, NODE_FIELD
    je .Lfpt_field
    cmp eax, NODE_BINARY
    jne .Lfpt_no
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    mov ebx, 0x58                           # add
    cmp eax, TOK_PLUS
    je .Lfpt_op
    mov ebx, 0x5C                           # sub
    cmp eax, TOK_MINUS
    je .Lfpt_op
    mov ebx, 0x59                           # mul
    cmp eax, TOK_STAR
    je .Lfpt_op
    mov ebx, 0x5E                           # div
    cmp eax, TOK_SLASH
    jne .Lfpt_no
.Lfpt_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_TYPE], r15d
    jne .Lfpt_no
    call cg_fp_tree
    test eax, eax
    jz .Lfpt_no
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_TYPE], r15d
    jne .Lfpt_no
    lea esi, [r13 + 1]
    mov edx, r14d
    call cg_fp_tree
    test eax, eax
    jz .Lfpt_no
    test r14d, r14d
    jz .Lfpt_yes
    mov edi, 0xF2
    cmp r15d, TY_F64
    je 1f
    inc edi
1:  call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, ebx; call emit_u8
    imul edi, r13d, 9
    add edi, 0xC1                           # xmmN, xmmN+1
    call emit_u8
    jmp .Lfpt_yes

.Lfpt_field:
    mov rbx, r12
1:  mov rbx, qword ptr [rbx + NODE_OFF_A]
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_FIELD
    je 1b
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IDENT
    jne .Lfpt_no
.Lfpt_leaf:
    test r14d, r14d
    jz .Lfpt_yes
    mov rdi, r12
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    call cg_emit_expr
    xor ebx, ebx                            # rax
    jmp .Lfpt_transfer
.Lfpt_var:
    test r14d, r14d
    jz .Lfpt_yes
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    test eax, eax
    js .Lfpt_leaf
    lea rcx, [rip + .Lreg_hw]
    movzx ebx, byte ptr [rcx + rax]
.Lfpt_transfer:
    mov edi, 0x66; call emit_u8
    mov edi, ebx
    shr edi, 3
    cmp r15d, TY_F32
    je 1f
    or edi, 8
1:  test edi, edi
    jz 2f
    or edi, 0x40
    call emit_u8
2:  mov edi, 0x0F; call emit_u8
    mov edi, 0x6E; call emit_u8
    and ebx, 7
    lea edi, [rbx + r13 * 8 + 0xC0]         # movd/movq xmmN, reg
    call emit_u8
.Lfpt_yes:
    mov eax, 1
    jmp .Lfpt_done
.Lfpt_no:
    xor eax, eax
.Lfpt_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lfpt_reject:
    xor eax, eax
    ret

# Optimizing Expression Emitter (Result in RAX)
cg_emit_expr:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    cmp rdi, -1
    je .Lce_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_INT;    je .Lce_int
    cmp eax, NODE_FLOAT;  je .Lce_int
    cmp eax, NODE_BOOL;   je .Lce_int
    cmp eax, NODE_STR;    je .Lce_str
    cmp eax, NODE_IDENT;  je .Lce_ident
    cmp eax, NODE_UNARY;  je .Lce_unary
    cmp eax, NODE_BINARY; je .Lce_binary
    cmp eax, NODE_CALL;   je .Lce_call
    cmp eax, NODE_CAST;   je .Lce_cast
    cmp eax, NODE_INDEX;  je .Lce_index
    cmp eax, NODE_LEN;    je .Lce_len
    cmp eax, NODE_ENUM_VAL; je .Lce_enum_val
    cmp eax, NODE_STRUCT_LIT; je .Lce_struct_lit
    cmp eax, NODE_FIELD;  je .Lce_field
    cmp eax, NODE_NULL;   je .Lce_null
    cmp eax, NODE_OPT_WRAP; je .Lce_opt_wrap
    cmp eax, NODE_OPT_UNWRAP; je .Lce_opt_unwrap
    cmp eax, NODE_COALESCE; je .Lce_coalesce
    cmp eax, NODE_RES_OK; je .Lce_res_ctor
    cmp eax, NODE_RES_ERR; je .Lce_res_ctor
    cmp eax, NODE_TRY_OP; je .Lce_try_op
    cmp eax, NODE_METHOD; je .Lce_method
    jmp .Lce_ret

.Lce_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lce_idx_str
    # Fast path: 1-instruction `[ptr + idx*8]` load for 8-byte slices in registers
    mov rdi, r12
    call cg_try_slice8_info
    test eax, eax
    jz .Lce_idx_generic
    mov r13d, ecx                           # ptr_reg
    mov r14d, edx                           # len_reg
    mov r8, qword ptr [r12 + NODE_OFF_A]
    cmp r8, -1; je .Lce_idx_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lce_idx_expr_fast
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lce_idx_expr_fast
    mov r15d, eax                           # idx_reg
    push r8
    mov rdi, r12
    call cg_set_loc
    pop r8
    mov edi, r15d
    mov esi, r14d
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    lea r8, [rip + .Lreg_hw]
    xor esi, esi                            # rax = hw 0
    movzx edx, byte ptr [r8 + r13]
    movzx ecx, byte ptr [r8 + r15]
    mov edi, 0x8B
    call emit_sib8_op
    jmp .Lce_ret
.Lce_idx_expr_fast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # index -> rax
    mov rdi, r12
    call cg_set_loc
    mov edi, 0x3B
    mov esi, r14d
    xor edx, edx
    call emit_rex_op_rm                     # cmp rax, len_reg
    push qword ptr [rip + g_code_len]
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8
    mov edi, 0x8B; mov esi, r14d; mov edx, 1; call emit_rex_op_rm
    mov edi, 0x72; mov esi, TRAP_INDEX; pop rdx; call cg_emit_skip_trap_px
    lea r8, [rip + .Lreg_hw]
    xor esi, esi                            # rax
    movzx edx, byte ptr [r8 + r13]          # ptr_hw
    xor ecx, ecx                            # idx = rax (hw 0)
    mov edi, 0x8B
    call emit_sib8_op
    jmp .Lce_ret
.Lce_idx_generic:
    # Fast path: 1-instruction `movzx eax, byte ptr [ptr + idx]` on 1-byte u8[]/bool[] slice
    mov rdi, r12
    call cg_try_slice1_info
    test eax, eax; jz .Lce_idx_slow
    cmp r8d, TY_U8;   je 1f
    cmp r8d, TY_BOOL; jne .Lce_idx_slow
1:  mov r13d, ecx; mov r14d, edx
    mov r8, qword ptr [r12 + NODE_OFF_A]
    cmp r8, -1; je .Lce_idx_slow
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lce_idx_slow
    push r8
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r8
    cmp eax, 0; jl .Lce_idx_slow
    mov r15d, eax
    push r8
    mov rdi, r12; call cg_set_loc
    pop r8
    mov edi, r15d; mov esi, r14d
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    lea r8, [rip + .Lreg_hw]
    movzx edx, byte ptr [r8 + r13]
    movzx ecx, byte ptr [r8 + r15]
    mov edi, 2                              # movzx eax, byte [ptr+idx]
    xor esi, esi
    call emit_sib1_op
    jmp .Lce_ret
.Lce_idx_slow:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov rdi, r12
    call cg_set_loc
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_I64; jne 1f
    mov rdi, r12; call cg_masked_array
    test eax, eax; jz 1f
    mov edi, 0xC5848B48; call emit_u32      # mov rax, [rbp + rax*8 + disp32]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_get_var_loc
    mov edi, eax; call emit_u32
    jmp .Lce_ret
1:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call cg_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_load_rsi
    jmp .Lce_ret

.Lce_idx_str:
    # Bounds-checked UTF-8 byte indexing `s[i] -> u8`: TRAP_INDEX expects rdx=idx, rcx=len
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push rax (idx)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax                    # rax = s
    mov edi, 0x50; call emit_u8             # push rax (s)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    call cg_emit_str_length
    # mov rcx, rax (48 89 C1); pop rsi (5E = s); pop rdx (5A = idx); cmp rdx, rcx (48 39 CA)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    mov edi, 0x5E; call emit_u8
    mov edi, 0x5A; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xCA; call emit_u8
    mov rdi, r12; call cg_set_loc
    mov edi, 0x72                           # jb ok
    mov esi, TRAP_INDEX
    call cg_emit_skip_trap
    # movzx eax, byte ptr [rsi + rdx] (0F B6 04 16)
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8
    mov edi, 0x04; call emit_u8; mov edi, 0x16; call emit_u8
    jmp .Lce_ret

.Lce_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR
    je .Lce_len_str
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lce_len_vec
    cmp ecx, TY_ARRAY_BASE
    jb .Lce_len_slice
    shr eax, 16
    mov edi, eax
    call emit_load_imm_rax
    jmp .Lce_ret
.Lce_len_vec:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_emit_vec_ptr_rsi
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x46; call emit_u8; mov edi, 0x08; call emit_u8 # mov rax, [rsi + 8]
    jmp .Lce_ret
.Lce_len_str:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    call cg_emit_str_length
    jmp .Lce_ret
.Lce_len_slice:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    inc edi
    call cg_load_var_rax
    jmp .Lce_ret

.Lce_cast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]   # src type
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA] # dst type
    cmp r13d, r14d
    je .Lce_ret
    cmp r14d, TY_F32; je .Lce_cast_to_flt
    cmp r14d, TY_F64; je .Lce_cast_to_flt
    cmp r13d, TY_F32; je .Lce_cast_from_flt
    cmp r13d, TY_F64; je .Lce_cast_from_flt
    mov edi, r14d
    call cg_emit_wrap
    jmp .Lce_ret
.Lce_cast_to_flt:
    cmp r13d, TY_F64; je .Lce_f64_to_f32
    cmp r13d, TY_F32; je .Lce_f32_to_f64
    cmp r13d, TY_U64; je .Lce_u64_to_flt
    cmp r14d, TY_F32; je 1f
    lea rdi, [rip + .Lmb_si_f64]; mov esi, 10; call emit_bytes
    jmp .Lce_ret
1:  lea rdi, [rip + .Lmb_si_f32]; mov esi, 9; call emit_bytes
    jmp .Lce_ret
.Lce_u64_to_flt:
    cmp r14d, TY_F32; je 2f
    lea rdi, [rip + .Lmb_u64_f64]; mov esi, .Lmb_u64_f64_end - .Lmb_u64_f64; call emit_bytes
    jmp .Lce_ret
2:  lea rdi, [rip + .Lmb_u64_f32]; mov esi, .Lmb_u64_f32_end - .Lmb_u64_f32; call emit_bytes
    jmp .Lce_ret
.Lce_f64_to_f32:
    lea rdi, [rip + .Lmb_f64_f32]; mov esi, 13; call emit_bytes
    jmp .Lce_ret
.Lce_f32_to_f64:
    lea rdi, [rip + .Lmb_f32_f64]; mov esi, 13; call emit_bytes
    jmp .Lce_ret
.Lce_cast_from_flt:
    cmp r13d, TY_F32; je 3f
    lea rdi, [rip + .Lmb_f64_in]; mov esi, 5; call emit_bytes
    jmp 4f
3:  lea rdi, [rip + .Lmb_f32_to_x0]; mov esi, 8; call emit_bytes
4:  cmp r14d, TY_U64; je 5f
    lea rdi, [rip + .Lmb_f64_si]; mov esi, 5; call emit_bytes
    mov edi, r14d
    call cg_emit_wrap
    jmp .Lce_ret
5:  lea rdi, [rip + .Lmb_f64_u64]; mov esi, .Lmb_f64_u64_end - .Lmb_f64_u64; call emit_bytes
    jmp .Lce_ret

.Lce_int:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call emit_load_imm_rax
    jmp .Lce_ret

.Lce_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call add_rodata_cstr
    mov rbx, rax
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r13d; mov esi, PATCH_RODATA; mov edx, ebx; xor ecx, ecx
    call patch_add
    jmp .Lce_ret

.Lce_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_var_type
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz .Lce_ident_scalar
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax
    xor edi, edi
    call cg_emit_lea_rbp
    jmp .Lce_ret
.Lce_ident_scalar:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
    jmp .Lce_ret

.Lce_enum_val:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lce_ev_agg
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    call emit_load_imm_rax
    jmp .Lce_ret
.Lce_ev_agg:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax                           # temp slot disp32 from rbp
    # Store tag at [rbp + r13d]
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    call emit_load_imm_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r13d; call emit_u32
    # Evaluate and store each payload argument at [rbp + r13d + 8*(k+1)]
    mov r14, qword ptr [r12 + NODE_OFF_A]
    lea r15d, [r13d + 8]
.Lce_ev_loop:
    cmp r14, -1
    je .Lce_ev_done
    mov rdi, r14
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r15d; call emit_u32
    add r15d, 8
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lce_ev_loop
.Lce_ev_done:
    xor edi, edi
    mov esi, r13d
    call cg_emit_lea_rbp                    # return &temp_slot in rax
    jmp .Lce_ret

.Lce_struct_lit:
    mov r13d, dword ptr [rip + cg_dest_off]
    cmp r12, qword ptr [rip + cg_dest_node]
    je .Lce_sl_init
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax                           # temp slot disp32 from rbp
.Lce_sl_init:
    mov r14, qword ptr [r12 + NODE_OFF_A]   # NODE_FIELD_INIT list
.Lce_sl_loop:
    cmp r14, -1
    je .Lce_sl_done
    mov r15, r14
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    call cg_emit_expr                       # rax = field value or nested agg ptr
    mov ebx, dword ptr [r15 + NODE_OFF_TYPE]
    mov edi, ebx
    call ty_agg_size
    test eax, eax
    jnz .Lce_sl_agg
    test r13d, r13d; jnz .Lce_sl_local
    mov edi, 0x50; call emit_u8             # preserve field across sret address load
    xor edi, edi; call cg_load_var_rax
    mov edi, dword ptr [r15 + NODE_OFF_EXTRA]; call cg_emit_add_rax_imm32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x58; call emit_u8
    jmp .Lce_sl_store
.Lce_sl_local:
    mov esi, r13d
    add esi, dword ptr [r15 + NODE_OFF_EXTRA]
    mov edi, 6                              # lea rsi, [rbp + temp + foff]
    call cg_emit_lea_rbp
.Lce_sl_store:
    mov edi, ebx
    cmp edi, TY_ENUM_BASE
    jb 1f
    mov edi, TY_I64
1:  call cg_emit_store_rsi
    jmp .Lce_sl_next
.Lce_sl_agg:
    # mov rsi, rax (48 89 C6); lea rdi, [rbp + temp + foff]; rep movsb
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    test r13d, r13d; jnz .Lce_sl_agg_local
    xor edi, edi; call cg_load_var_rax
    mov edi, dword ptr [r15 + NODE_OFF_EXTRA]; call cg_emit_add_rax_imm32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    jmp .Lce_sl_copy
.Lce_sl_agg_local:
    mov esi, r13d
    add esi, dword ptr [r15 + NODE_OFF_EXTRA]
    mov edi, 7                              # rdi = dst field addr
    call cg_emit_lea_rbp
.Lce_sl_copy:
    mov edi, ebx
    call ty_exact_size
    mov edi, eax
    call cg_emit_rep_movsb
.Lce_sl_next:
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lce_sl_loop
.Lce_sl_done:
    test r13d, r13d; jnz 1f
    xor edi, edi; call cg_load_var_rax
    jmp .Lce_ret
1:
    xor edi, edi
    mov esi, r13d
    call cg_emit_lea_rbp                    # return &temp_slot in rax
    jmp .Lce_ret

.Lce_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # rax = struct ptr
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    call cg_emit_add_rax_imm32              # rax = &struct.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lce_ret                            # nested aggregate: return pointer in rax
    # mov rsi, rax (48 89 C6)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 1f
    mov edi, TY_I64
1:  call cg_emit_load_rsi
    jmp .Lce_ret

.Lce_null:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax
    # xor eax, eax (31 C0); mov [rbp+off], rax; mov [rbp+off+8], rax
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r13d; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    xor edi, edi; mov esi, r13d; call cg_emit_lea_rbp
    jmp .Lce_ret

.Lce_opt_wrap:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    # Store value at [rbp + r13d + 8], tag 1 at [rbp + r13d]
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    mov edi, 1; call emit_load_imm_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r13d; call emit_u32
    xor edi, edi; mov esi, r13d; call cg_emit_lea_rbp
    jmp .Lce_ret

.Lce_opt_unwrap:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_var_type
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
2:  # mov rax, qword ptr [rax + 8] (48 8B 40 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    jmp .Lce_ret

.Lce_coalesce:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # rax = opt_ptr
    # cmp qword ptr [rax], 0 (48 83 38 00); je .fallback (0F 84 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0x38; call emit_u8; xor edi, edi;  call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # Present path: if result is T? (chaining), keep opt_ptr in rax; else load [rax + 8]
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_OPT_BASE
    jb 1f
    cmp eax, TY_RES_BASE
    jb 2f
1:  mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
2:  # jmp .done (E9 <rel32>)
    mov edi, 0xE9; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # Patch je -> .fallback
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r13; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + r13], eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_expr
    # Patch jmp -> .done
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r14; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + r14], eax
    mov qword ptr [rip + cg_rax_end], -1
    jmp .Lce_ret

.Lce_res_ctor:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax                           # temp_off
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rcx, [rip + g_results]
    xor r14d, r14d                          # tag 0 = ok
    mov r15d, dword ptr [rcx + rax + RES_OFF_OK_TY]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_OK
    je 1f
    mov r14d, 1                             # tag 1 = err
    mov r15d, dword ptr [rcx + rax + RES_OFF_ERR_TY]
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, r15d
    call ty_agg_size
    test eax, eax
    jnz 2f
    # Scalar payload at [rbp + r13d + 8]
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    jmp 3f
2:  # Aggregate payload copied into [rbp + r13d + 8]
    push rax                                # agg_size
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    lea esi, [r13d + 8]; mov edi, 7; call cg_emit_lea_rbp
    pop rdi
    call cg_emit_rep_movsq
3:  mov edi, r14d; call emit_load_imm_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r13d; call emit_u32
    xor edi, edi; mov esi, r13d; call cg_emit_lea_rbp
    jmp .Lce_ret

.Lce_try_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # rax = res_ptr
    # cmp qword ptr [rax], 0 (48 83 38 00); je .ok (0F 84 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0x38; call emit_u8; xor edi, edi;  call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov r13, qword ptr [rip + g_code_len]   # je_off
    xor edi, edi; call emit_u32

    # --- Err path (rax holds res_ptr) ---
    mov r14d, dword ptr [r12 + NODE_OFF_AUX] # err_ty
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lce_to_catch

    # Propagate via enclosing function's hidden sret_ptr (var_id 0)
    # mov rsi, rax (48 89 C6)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    xor edi, edi; call cg_load_var_rax
    # mov rdi, rax (48 89 C7); mov qword ptr [rdi], 1 (48 C7 07 01 00 00 00)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC7; call emit_u8; mov edi, 0x07; call emit_u8
    mov edi, 1; call emit_u32
    # add rsi, 8 (48 83 C6 08); add rdi, 8 (48 83 C7 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC6; call emit_u8; mov edi, 8; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC7; call emit_u8; mov edi, 8; call emit_u8
    mov edi, r14d; call ty_agg_size
    test eax, eax
    jnz 1f
    # mov rcx, [rsi] (48 8B 0E); mov [rdi], rcx (48 89 0F)
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x0E; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x0F; call emit_u8
    jmp 2f
1:  mov edi, eax; call cg_emit_rep_movsq
2:  xor edi, edi; call cg_load_var_rax
    call cg_emit_epilogue
    jmp .Lce_to_ok

.Lce_to_catch:
    mov r15, qword ptr [rip + cg_try_frame]
    mov ebx, dword ptr [r15 + 8]            # catch err_var_id (-1 if _)
    cmp ebx, -1
    je .Lce_to_jmp
    mov edi, r14d; call ty_agg_size
    test eax, eax
    jnz 3f
    mov edi, ebx; call cg_get_var_loc
    cmp eax, -0x1000000
    je .Lce_to_jmp
    # mov rax, [rax + 8] (48 8B 40 08); store into catch err_var
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, ebx; call cg_store_var_rax
    jmp .Lce_to_jmp
3:  push rax                                # agg_size
    # lea rsi, [rax + 8] (48 8D 70 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8
    mov edi, 0x70; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, ebx; call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp
    pop rdi; call cg_emit_rep_movsq
.Lce_to_jmp:
    # jmp catch_handler (E9 <rel32>)
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [r15 + 24]
    cmp rcx, 64
    jae 4f
    mov dword ptr [r15 + 32 + rcx * 4], eax
    inc qword ptr [r15 + 24]
4:  xor edi, edi; call emit_u32

.Lce_to_ok:
    # Patch je -> .ok (rax still holds res_ptr)
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r13; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + r13], eax
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz 5f
    # mov rax, qword ptr [rax + 8] (48 8B 40 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    jmp .Lce_ret
5:  # add rax, 8 (48 83 C0 08) -> pointer to ok aggregate payload
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC0; call emit_u8; mov edi, 0x08; call emit_u8
    jmp .Lce_ret

.Lce_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_BANG
    je .Lce_un_bang
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_TILDE
    je .Lce_un_not
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    cmp ecx, TY_F64; je .Lce_un_neg_f64
    cmp ecx, TY_F32; je .Lce_un_neg_f32
    # neg rax, then overflow check (-i64.MIN, -i8(-128), ...)
    mov edi, 0x48; call emit_u8
    mov edi, 0xF7; call emit_u8
    mov edi, 0xD8; call emit_u8
    mov rdi, r12
    call cg_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    xor esi, esi
    call cg_emit_arith_check
    jmp .Lce_ret
.Lce_un_neg_f64:
    # btc rax, 63 (48 0F BA F8 3F) - flips IEEE-754 sign bit
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8
    mov edi, 0xBA; call emit_u8; mov edi, 0xF8; call emit_u8; mov edi, 0x3F; call emit_u8
    jmp .Lce_ret
.Lce_un_neg_f32:
    # xor eax, 0x80000000 (35 00 00 00 80)
    mov edi, 0x35; call emit_u8; mov edi, 0x80000000; call emit_u32
    jmp .Lce_ret
.Lce_un_not:
    mov edi, 0x48; call emit_u8
    mov edi, 0xF7; call emit_u8
    mov edi, 0xD0; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_wrap
    jmp .Lce_ret
.Lce_un_bang:
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x94; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

# --- Binary Expressions ---
# r15d = operand type (set by sema). Signed i64 and narrow types use the fast paths below,
# u64 and the newer operators use the generic path. Every arithmetic result is checked.
.Lce_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r12 + NODE_OFF_A]   # lhs idx
    mov r14, qword ptr [r12 + NODE_OFF_B]   # rhs idx
    mov r15d, dword ptr [r12 + NODE_OFF_AUX]

    cmp ebx, TOK_AND
    je .Lsc_and
    cmp ebx, TOK_OR
    je .Lsc_or
    cmp r15d, TY_NULL; je .Lb_null_cmp
    cmp r15d, TY_STR;  je .Lb_str_op
    cmp r15d, TY_F32
    je .Lb_fp_tree
    cmp r15d, TY_F64
    jne .Lb_int_tree
.Lb_fp_tree:
    mov rdi, r12
    xor esi, esi
    xor edx, edx
    call cg_fp_tree
    test eax, eax
    jz .Lb_general
    mov rdi, r12
    xor esi, esi
    mov edx, 1
    call cg_fp_tree
    lea rdi, [rip + .Lmb_f64_out]
    mov esi, 5
    cmp r15d, TY_F64
    je 1f
    lea rdi, [rip + .Lmb_f32_out]
    mov esi, 4
1:  call emit_bytes
    jmp .Lce_ret
.Lb_int_tree:
    # Zero-push fast paths for bitwise, shift, and wrapping ops on 64-bit i64/u64
    cmp ebx, TOK_AMP
    jb .Lb_not_bw
    cmp r15d, TY_I64; je .Lb_try_bw
    cmp r15d, TY_U64; jne .Lb_general
.Lb_try_bw:
    cmp ebx, TOK_AMP;        je .Lb_bw_ok
    cmp ebx, TOK_PIPE;       je .Lb_bw_ok
    cmp ebx, TOK_CARET;      je .Lb_bw_ok
    cmp ebx, TOK_SHL;        je .Lb_bw_shift
    cmp ebx, TOK_SHR;        je .Lb_bw_shift
    cmp ebx, TOK_PLUS_WRAP;  je .Lb_bw_ok
    cmp ebx, TOK_MINUS_WRAP; je .Lb_bw_ok
    cmp ebx, TOK_STAR_WRAP;  je .Lb_bw_ok
    jmp .Lb_general
.Lb_bw_shift:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lb_general
    mov r14, qword ptr [rax + NODE_OFF_A]
    cmp r14, 63; ja .Lb_general_reload      # negative or >= 64 -> fall back to runtime trap
    mov rdi, r13; call cg_emit_expr
    test r14, r14; jz .Lce_ret
    mov edi, 0x48; call emit_u8
    cmp r14, 1; jne 1f
    mov edi, 0xD1; call emit_u8
    jmp 2f
1:  mov edi, 0xC1; call emit_u8
2:  mov edi, 0xE0                           # shl rax, imm
    cmp ebx, TOK_SHL; je 3f
    mov edi, 0xE8                           # shr rax, imm (u64 logical)
    cmp r15d, TY_U64; je 3f
    mov edi, 0xF8                           # sar rax, imm (i64 arithmetic)
3:  call emit_u8
    cmp r14, 1; je .Lce_ret
    mov edi, r14d; call emit_u8
    jmp .Lce_ret
.Lb_bw_ok:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; je .Lb_bw_const
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; je .Lb_bw_reg
    # Commutative: `reg_lhs (+%, *%, &, |, ^) complex_rhs` -> eval rhs then op rax, reg_lhs
    cmp ebx, TOK_MINUS_WRAP; je .Lb_general
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lb_general
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    cmp eax, 0; jl .Lb_general
    xchg r13, r14
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
.Lb_bw_reg:
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    cmp eax, 0; jl .Lb_general
    mov r14d, eax                           # rhs reg_id
    mov rdi, r13; call cg_emit_expr         # lhs in RAX
    cmp ebx, TOK_STAR_WRAP; je .Lb_bw_reg_mul
    mov edi, 0x03                           # add rax, r_rhs
    cmp ebx, TOK_PLUS_WRAP;  je 1f
    mov edi, 0x2B                           # sub rax, r_rhs
    cmp ebx, TOK_MINUS_WRAP; je 1f
    mov edi, 0x23                           # and rax, r_rhs
    cmp ebx, TOK_AMP;        je 1f
    mov edi, 0x0B                           # or rax, r_rhs
    cmp ebx, TOK_PIPE;       je 1f
    mov edi, 0x33                           # xor rax, r_rhs
1:  mov esi, r14d; xor edx, edx; call emit_rex_op_rm
    jmp .Lce_ret
.Lb_bw_reg_mul:
    lea rcx, [rip + .Lreg_hi]; movzx edi, byte ptr [rcx + r14]; or edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0xAF; call emit_u8
    lea rcx, [rip + .Lreg_r3]; movzx edi, byte ptr [rcx + r14]; or edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lb_bw_const:
    mov r14, qword ptr [rax + NODE_OFF_A]   # constant value c (any 64-bit imm)
    mov rdi, r13; call cg_emit_expr         # lhs in RAX
    # A 32-bit AND zeroes the high half, exactly matching a u32 mask.
    cmp ebx, TOK_AMP; jne 2f
    mov eax, r14d
    cmp rax, r14; jne 2f
    cmp eax, 127; ja 3f
    mov edi, 0x83; call emit_u8
    mov edi, 0xE0; call emit_u8
    mov edi, r14d; call emit_u8
    jmp .Lce_ret
3:  mov edi, 0x25; call emit_u8
    mov edi, r14d; call emit_u32
    jmp .Lce_ret
2:
    # Fits signed imm32?
    movsxd rax, r14d; cmp rax, r14; jne .Lb_bw_imm64
    cmp ebx, TOK_STAR_WRAP; je .Lb_bw_mul32
    movsx rax, r14b; cmp rax, r14; jne .Lb_bw_imm32
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC0                           # add rax, imm8
    cmp ebx, TOK_PLUS_WRAP;  je 1f
    mov edi, 0xE8                           # sub rax, imm8
    cmp ebx, TOK_MINUS_WRAP; je 1f
    mov edi, 0xE0                           # and rax, imm8
    cmp ebx, TOK_AMP;        je 1f
    mov edi, 0xC8                           # or rax, imm8
    cmp ebx, TOK_PIPE;       je 1f
    mov edi, 0xF0                           # xor rax, imm8
1:  call emit_u8
    mov edi, r14d; call emit_u8
    jmp .Lce_ret
.Lb_bw_imm32:
    mov edi, 0x48; call emit_u8
    mov edi, 0x05                           # add rax, imm32
    cmp ebx, TOK_PLUS_WRAP;  je 1f
    mov edi, 0x2D                           # sub rax, imm32
    cmp ebx, TOK_MINUS_WRAP; je 1f
    mov edi, 0x25                           # and rax, imm32
    cmp ebx, TOK_AMP;        je 1f
    mov edi, 0x0D                           # or rax, imm32
    cmp ebx, TOK_PIPE;       je 1f
    mov edi, 0x35                           # xor rax, imm32
1:  call emit_u8
    mov edi, r14d; call emit_u32
    jmp .Lce_ret
.Lb_bw_mul32:
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, r14d; call emit_u32
    jmp .Lce_ret
.Lb_bw_imm64:
    # Full 64-bit constant: movabs rcx, imm64 (48 B9 <imm64>) + 1-insn op rax, rcx (no push/pop)
    mov edi, 0x48; call emit_u8; mov edi, 0xB9; call emit_u8
    mov rdi, r14; call emit_u64
    cmp ebx, TOK_STAR_WRAP; je 10f
    mov edi, 0x48; call emit_u8
    mov edi, 0x01                           # add rax, rcx
    cmp ebx, TOK_PLUS_WRAP;  je 11f
    mov edi, 0x29                           # sub rax, rcx
    cmp ebx, TOK_MINUS_WRAP; je 11f
    mov edi, 0x21                           # and rax, rcx
    cmp ebx, TOK_AMP;        je 11f
    mov edi, 0x09                           # or rax, rcx
    cmp ebx, TOK_PIPE;       je 11f
    mov edi, 0x31                           # xor rax, rcx
11: call emit_u8
    mov edi, 0xC8; call emit_u8
    jmp .Lce_ret
10: mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8
    mov edi, 0xAF; call emit_u8; mov edi, 0xC1; call emit_u8
    jmp .Lce_ret

.Lb_not_bw:
    cmp r15d, TY_U64
    je .Lb_general

    # Exact midpoint fusion: `a + (b - a) / 2` when `0 <= a <= b` -> `lea rax, [r_a + r_b]; shr rax, 1`
    cmp ebx, TOK_PLUS; jne .Lb_nb_after_mid
    cmp r15d, TY_I64; jne .Lb_nb_after_mid
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 10f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; je 11f
10: xchg rax, rcx
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lb_nb_after_mid
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; jne .Lb_nb_after_mid
11: cmp dword ptr [rcx + NODE_OFF_EXTRA], TOK_SLASH; jne .Lb_nb_after_mid
    cmp dword ptr [rcx + NODE_OFF_AUX], TY_I64; jne .Lb_nb_after_mid
    mov rdx, qword ptr [rcx + NODE_OFF_B]; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne .Lb_nb_after_mid
    cmp qword ptr [rdx + NODE_OFF_A], 2; jne .Lb_nb_after_mid
    mov rdx, qword ptr [rcx + NODE_OFF_A]; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BINARY; jne .Lb_nb_after_mid
    cmp dword ptr [rdx + NODE_OFF_EXTRA], TOK_MINUS; jne .Lb_nb_after_mid
    mov r8, qword ptr [rdx + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rdx + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lb_nb_after_mid
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lb_nb_after_mid
    mov ecx, dword ptr [rax + NODE_OFF_SYM] # a
    cmp ecx, dword ptr [r9 + NODE_OFF_SYM]; jne .Lb_nb_after_mid
    cmp rcx, qword ptr [rip + cg_rel_le_a]; jne .Lb_nb_after_mid
    mov edx, dword ptr [r8 + NODE_OFF_SYM]  # b
    cmp rdx, qword ptr [rip + cg_rel_le_b]; jne .Lb_nb_after_mid
    # Verify a >= 0 from known range facts (0 <= a <= b <= i64.MAX => (a+b) >>> 1 is exact)
    lea r10, [rip + cg_fact_lo]
    cmp qword ptr [r10 + rcx * 8], 0; jl .Lb_nb_after_mid
    push rdx
    mov edi, ecx; call cg_get_var_loc
    pop rdx
    cmp eax, 0; jl .Lb_nb_after_mid
    push rax
    mov edi, edx; call cg_get_var_loc
    pop rcx
    cmp eax, 0; jl .Lb_nb_after_mid
    lea r10, [rip + .Lreg_hw]
    movzx edi, byte ptr [r10 + rcx]         # hw(a)
    movzx esi, byte ptr [r10 + rax]         # hw(b)
    call emit_lea_sum_rax                   # lea rax, [r_a + r_b]
    mov edi, 0x48; call emit_u8; mov edi, 0xD1; call emit_u8; mov edi, 0xE8; call emit_u8 # shr rax, 1
    jmp .Lce_ret

.Lb_nb_after_mid:
    # 1-instruction `lea rax, [r1 + r2]` for non-overflowing reg + reg
    cmp ebx, TOK_PLUS; jne .Lb_nb_std
    cmp r15d, TY_I64; jne .Lb_nb_std
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lb_nb_std
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lb_nb_std
    push rax; push rcx
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    pop rcx; pop r8
    cmp eax, 0; jl .Lb_nb_std
    push rax
    mov edi, dword ptr [rcx + NODE_OFF_SYM]; call cg_get_var_loc
    pop r8
    cmp eax, 0; jl .Lb_nb_std
    push r8; push rax
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 12f
    mov rdi, r12; call cg_bin_range
    test eax, eax; jnz 12f
    add rsp, 16
    jmp .Lb_nb_std
12: pop rsi; pop rdi
    lea r10, [rip + .Lreg_hw]
    movzx edi, byte ptr [r10 + rdi]
    movzx esi, byte ptr [r10 + rsi]
    call emit_lea_sum_rax
    jmp .Lce_ret

.Lb_nb_std:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    je .Lb_rhs_const
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    je .Lb_chk_rhs_reg
    # Commutative fast path: `reg_lhs + complex_rhs` -> eval complex_rhs then `add rax, reg_lhs`
    cmp ebx, TOK_PLUS
    je 1f
    cmp ebx, TOK_STAR
    jne .Lb_general
1:  mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lb_general
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lb_general
    xchg r13, r14
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    jmp .Lb_chk_rhs_reg

# --- Short-circuit `&&` / `||` (rhs is evaluated only when needed) ---
.Lsc_and:
    mov rdi, r13; call cg_emit_expr
    # test rax, rax; jz .end  (rax is already 0 on that path)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    push qword ptr [rip + cg_fact_n]
    mov rdi, r14; call cg_emit_expr
    pop rdi; call cg_fact_undo
    # test rax, rax; setne al; movzx rax, al
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x95; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lsc_patch

.Lsc_or:
    mov rdi, r13; call cg_emit_expr
    # test rax, rax; jnz .true  (flags carry ZF=0 into setne)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x85; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    push qword ptr [rip + cg_fact_n]
    mov rdi, r14; call cg_emit_expr
    pop rdi; call cg_fact_undo
    call cg_bchk_clear
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    # .true: patch jnz here, then normalize to 0/1
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax
    mov edi, 0x0F; call emit_u8; mov edi, 0x95; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

.Lsc_patch:
    call cg_bchk_clear
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax
    jmp .Lce_ret

# --- Constant RHS Fast Paths ---
.Lb_rhs_const:
    mov r14, qword ptr [rax + NODE_OFF_A]   # constant value c

    cmp ebx, TOK_PLUS;    je .Lbc_add
    cmp ebx, TOK_MINUS;   je .Lbc_sub
    cmp ebx, TOK_STAR;    je .Lbc_mul
    cmp ebx, TOK_SLASH;   je .Lbc_div
    cmp ebx, TOK_PERCENT; je .Lbc_mod
    jmp .Lb_general_reload

.Lbc_add:
    movsxd rax, r14d; cmp rax, r14; jne .Lb_general_reload
    mov rsi, r14
    call cg_try_lea
    test eax, eax; jnz .Lce_ret
    mov rdi, r13; call cg_emit_expr
    test r14, r14; jz .Lce_ret
    movsx rax, r14b; cmp rax, r14; jne .Lbc_add32
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, r14d; call emit_u8; jmp .Lbc_addsub_chk
.Lbc_add32:
    mov edi, 0x48; call emit_u8; mov edi, 0x05; call emit_u8
    mov edi, r14d; call emit_u32
.Lbc_addsub_chk:
    BIN_CHECK 0
    jmp .Lce_ret

.Lbc_sub:
    movsxd rax, r14d; cmp rax, r14; jne .Lb_general_reload
    mov rsi, r14
    neg rsi
    call cg_try_lea
    test eax, eax; jnz .Lce_ret
    mov rdi, r13; call cg_emit_expr
    test r14, r14; jz .Lce_ret
    movsx rax, r14b; cmp rax, r14; jne .Lbc_sub32
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xE8; call emit_u8
    mov edi, r14d; call emit_u8; jmp .Lbc_addsub_chk
.Lbc_sub32:
    mov edi, 0x48; call emit_u8; mov edi, 0x2D; call emit_u8
    mov edi, r14d; call emit_u32
    jmp .Lbc_addsub_chk

.Lbc_mul:
    movsxd rax, r14d; cmp rax, r14; jne .Lb_general_reload
    mov rdi, r13; call cg_emit_expr
    cmp r14, 0; je .Lbc_m0
    cmp r14, 1; je .Lce_ret
    cmp r15d, TY_I64; jne .Lbc_m_narrow
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lbc_m_narrow
    mov rdi, r12; call cg_bin_range
    test eax, eax; jnz .Lbc_m_narrow       # proven in range: any form works, no check
    cmp r14, 2; je .Lbc_m2                  # add rax, rax sets an exact overflow flag
    mov rdi, r14; call cg_mul_form
    test eax, eax; jz .Lbc_m_imm
    push rax
    push rax
    call cg_mul_bound_check
    test eax, eax; jnz 3f
    # The check runs off the critical path: imul rdx, rax, c; jo; then the lea/shl form
    mov edi, 0x48; call emit_u8
    movsx rax, r14b; cmp rax, r14; jne 1f
    mov edi, 0x6B; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, r14d; call emit_u8
    jmp 2f
1:  mov edi, 0x69; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, r14d; call emit_u32
2:  BIN_CHECK 1
3:  pop rdi
    pop rax
    call cg_emit_mul_form
    jmp .Lce_ret
.Lbc_m_narrow:
    # The exact product fits in 64 bits (narrow types) or is proven in range, so cheaper forms work
    cmp r14, 2; je .Lbc_m2
    mov rdi, r14; call cg_mul_form
    test eax, eax; jz .Lbc_m_imm
    mov edi, eax
    call cg_emit_mul_form
    jmp .Lbc_m_chk
.Lbc_m0:
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8; jmp .Lce_ret
.Lbc_m2:
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lbc_m_chk
.Lbc_m_imm:
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, r14d; call emit_u32
.Lbc_m_chk:
    BIN_CHECK 1
    jmp .Lce_ret

.Lbc_div:
    cmp r14, 1; jl .Lb_general_reload
    je .Lbc_div1
    mov rdi, r13; call cg_emit_expr
    lea rax, [r14 - 1]; test rax, r14; jnz .Lbc_div_magic
    mov rdi, r13; call cg_expr_range
    test rax, rax; jns .Lbc_div_shift
    cmp r14, 2; je .Lbc_div2
    # Power-of-2 signed div: (r14 & (r14-1)) == 0
    bsf rcx, r14
    mov eax, 64; sub eax, ecx               # 64 - k
    push rcx
    push rax
    # cqo (48 99); shr rdx, 64-k (48 C1 EA <64-k>); add rax, rdx (48 01 D0); sar rax, k (48 C1 F8 <k>)
    mov edi, 0x48; call emit_u8; mov edi, 0x99; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xEA; call emit_u8
    pop rdi; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xF8; call emit_u8
    pop rdi; call emit_u8
    jmp .Lce_ret
.Lbc_div1:
    mov rdi, r13; call cg_emit_expr; jmp .Lce_ret
.Lbc_div2:
    # mov rcx, rax; shr rcx, 63; add rax, rcx; sar rax, 1
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xE9; call emit_u8; mov edi, 0x3F; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xC8; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xD1; call emit_u8; mov edi, 0xF8; call emit_u8
    jmp .Lce_ret
.Lbc_div_shift:
    # Nonnegative dividend: a plain arithmetic shift, no rounding fixup
    bsf rcx, r14
    push rcx
    mov edi, 0x48; call emit_u8
    pop rcx
    cmp ecx, 1; je 1f
    push rcx
    mov edi, 0xC1; call emit_u8; mov edi, 0xF8; call emit_u8
    pop rdi; call emit_u8
    jmp .Lce_ret
1:  mov edi, 0xD1; call emit_u8; mov edi, 0xF8; call emit_u8
    jmp .Lce_ret
.Lbc_div_magic:
    mov rdi, r13; call cg_expr_range
    xor edx, edx
    test rax, rax
    setns dl                                # nonnegative dividend: no sign fixup
    mov rdi, r14
    xor esi, esi                            # is_mod = 0
    call cg_emit_magic_divmod
    jmp .Lce_ret

.Lbc_mod:
    cmp r14, 1; jl .Lb_general_reload
    je .Lbc_mod1
    mov rdi, r13; call cg_emit_expr
    # Power-of-2 check: if power of 2 and (c-1) fits imm32 (up to 2^31 = 0x80000000), fast bitmask
    lea rax, [r14 - 1]; test rax, r14; jnz .Lbc_mod_magic
    mov eax, 0x80000000
    cmp r14, rax; ja .Lbc_mod_magic
    mov rdi, r13; call cg_expr_range
    test rax, rax; jns .Lbc_mod_mask
    cmp r14, 2; je .Lbc_mod2
    bsf rcx, r14
    mov eax, 64; sub eax, ecx
    push rax
    # cqo; shr rdx, 64-k; add rax, rdx; and rax, c-1 (48 25 <imm32>); sub rax, rdx
    mov edi, 0x48; call emit_u8; mov edi, 0x99; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xEA; call emit_u8
    pop rdi; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x25; call emit_u8
    lea edi, [r14d - 1]; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x29; call emit_u8; mov edi, 0xD0; call emit_u8
    jmp .Lce_ret
.Lbc_mod1:
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8; jmp .Lce_ret
.Lbc_mod2:
    # Exact signed x % 2: mov rcx, rax; shr rcx, 63; add rax, rcx; and rax, 1; sub rax, rcx
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xE9; call emit_u8; mov edi, 0x3F; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xC8; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xE0; call emit_u8; mov edi, 0x01; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x29; call emit_u8; mov edi, 0xC8; call emit_u8
    jmp .Lce_ret
.Lbc_mod_mask:
    # Nonnegative dividend: and eax, c-1 (zero-extends; the mask is below 2^30)
    cmp r14, 0x80; ja 1f
    mov edi, 0x83; call emit_u8; mov edi, 0xE0; call emit_u8
    lea edi, [r14d - 1]; call emit_u8
    jmp .Lce_ret
1:  mov edi, 0x25; call emit_u8
    lea edi, [r14d - 1]; call emit_u32
    jmp .Lce_ret
.Lbc_mod_magic:
    mov rdi, r13; call cg_expr_range
    xor edx, edx
    test rax, rax
    setns dl                                # nonnegative dividend: no sign fixup
    mov rdi, r14
    mov esi, 1                              # is_mod = 1
    call cg_emit_magic_divmod
    jmp .Lce_ret

# --- Direct Register RHS Fast Path (Zero push/pop) ---
.Lb_chk_rhs_reg:
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lb_general

    mov r14d, eax                           # r_rhs hardware reg_id
    mov rdi, r13
    call cg_emit_expr                       # lhs in RAX

    cmp ebx, TOK_PLUS;    je .Lbr_add
    cmp ebx, TOK_MINUS;   je .Lbr_sub
    cmp ebx, TOK_STAR;    je .Lbr_mul
    cmp ebx, TOK_SLASH;   je .Lbr_div
    cmp ebx, TOK_PERCENT; je .Lbr_div
    # Comparisons against r_rhs
    mov edi, 0x3B; mov esi, r14d; xor edx, edx; call emit_rex_op_rm
    jmp .Lb_cmp_select

.Lbr_add:
    mov edi, 0x03; mov esi, r14d; xor edx, edx; call emit_rex_op_rm
    BIN_CHECK 0
    jmp .Lce_ret
.Lbr_sub:
    mov edi, 0x2B; mov esi, r14d; xor edx, edx; call emit_rex_op_rm
    BIN_CHECK 0
    jmp .Lce_ret
.Lbr_mul:
    # imul rax, r_rhs: REX(0x48|hi) 0F AF (0xC0|r3)
    lea rcx, [rip + .Lreg_hi]; movzx edi, byte ptr [rcx + r14]; or edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0xAF; call emit_u8
    lea rcx, [rip + .Lreg_r3]; movzx edi, byte ptr [rcx + r14]; or edi, 0xC0; call emit_u8
    BIN_CHECK 1
    jmp .Lce_ret
.Lbr_div:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_expr_range
    test rax, rax; jg .Lbr_div_nz           # divisor proven nonzero
    test rdx, rdx; jl .Lbr_div_nz
    mov rdi, r12
    call cg_set_loc
    mov edi, r14d
    call emit_test_rr
    mov edi, 0x75
    mov esi, TRAP_DIV0
    call cg_emit_skip_trap
.Lbr_div_nz:
    mov edi, 0x48; call emit_u8; mov edi, 0x99; call emit_u8   # cqo
    mov edi, 0xF7; mov esi, r14d; mov edx, 7; call emit_rex_op_rm # idiv r_rhs
    cmp ebx, TOK_PERCENT
    je .Lbr_mod_res
    BIN_CHECK 2
    jmp .Lce_ret
.Lbr_mod_res:
    mov edi, 2
    call cg_rax_from_hw                     # mov rax, rdx
    jmp .Lce_ret

# --- General Binary Path: rax = lhs, rcx = rhs ---
.Lb_general_reload:
    mov r14, qword ptr [r12 + NODE_OFF_B]
.Lb_general:
    mov rdi, r13; call cg_emit_expr
    # A scalar right operand can go straight to rcx after evaluating lhs.
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lb_gen_push
    cmp r15d, TY_I64; je 1f
    cmp r15d, TY_U64; jne .Lb_gen_push
1:  mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    test eax, eax; js 2f
    mov esi, eax; mov edi, 0x8B; mov edx, 1; call emit_rex_op_rm
    jmp .Lb_gen_ready
2:  mov r14d, eax
    mov edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    mov edi, 0x8D; call emit_u8
    mov edi, r14d; call emit_u32
    jmp .Lb_gen_ready
.Lb_gen_push:
    mov edi, 0x50; call emit_u8
    mov rdi, r14; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    mov edi, 0x58; call emit_u8
.Lb_gen_ready:
    mov rdi, r12
    call cg_set_loc

    cmp ebx, TOK_EQ
    jb .Lb_gen_arith
    cmp ebx, TOK_GE
    jbe .Lb_gen_cmp
.Lb_gen_arith:
    mov edi, ebx
    mov esi, r15d
    call cg_emit_binop_rc
    jmp .Lce_ret
.Lb_gen_cmp:
    cmp r15d, TY_F32; je .Lb_fcmp
    cmp r15d, TY_F64; je .Lb_fcmp
    jmp .Lb_gen_icmp
.Lb_fcmp:
    cmp r15d, TY_F32; je 1f
    lea rdi, [rip + .Lmb_f64_in]; mov esi, 10; call emit_bytes
    jmp 2f
1:  lea rdi, [rip + .Lmb_f32_in]; mov esi, 8; call emit_bytes
2:  cmp r15d, TY_F32; je 3f
    mov edi, 0x66; call emit_u8
3:  mov edi, 0x0F; call emit_u8; mov edi, 0x2E; call emit_u8
    mov edi, 0xC1
    cmp ebx, TOK_LT; je 4f
    cmp ebx, TOK_LE; jne 5f
4:  mov edi, 0xC8
5:  call emit_u8
    cmp ebx, TOK_EQ;  je .Lb_fcmp_eq
    cmp ebx, TOK_NEQ; je .Lb_fcmp_neq
    mov edi, 0x0F; call emit_u8
    mov edi, 0x97
    cmp ebx, TOK_GT; je 6f
    cmp ebx, TOK_LT; je 6f
    mov edi, 0x93
6:  call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lb_fcmp_eq:
    lea rdi, [rip + .Lmb_fcmp_eq]; mov esi, 11; call emit_bytes
    jmp .Lce_ret
.Lb_fcmp_neq:
    lea rdi, [rip + .Lmb_fcmp_neq]; mov esi, 11; call emit_bytes
    jmp .Lce_ret
.Lb_gen_icmp:

    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xC8; call emit_u8
.Lb_cmp_select:
    cmp r15d, TY_U64
    je .Lb_cmp_unsigned
    cmp ebx, TOK_EQ;  je .Lb_eq
    cmp ebx, TOK_NEQ; je .Lb_neq
    cmp ebx, TOK_LT;  je .Lb_lt
    cmp ebx, TOK_LE;  je .Lb_le
    cmp ebx, TOK_GT;  je .Lb_gt
    mov r13d, 0x9D; jmp .Lb_setcc
.Lb_cmp_unsigned:
    cmp ebx, TOK_EQ;  je .Lb_eq
    cmp ebx, TOK_NEQ; je .Lb_neq
    mov r13d, 0x92
    cmp ebx, TOK_LT;  je .Lb_setcc
    mov r13d, 0x96
    cmp ebx, TOK_LE;  je .Lb_setcc
    mov r13d, 0x97
    cmp ebx, TOK_GT;  je .Lb_setcc
    mov r13d, 0x93
    jmp .Lb_setcc
.Lb_eq:  mov r13d, 0x94; jmp .Lb_setcc
.Lb_neq: mov r13d, 0x95; jmp .Lb_setcc
.Lb_lt:  mov r13d, 0x9C; jmp .Lb_setcc
.Lb_le:  mov r13d, 0x9E; jmp .Lb_setcc
.Lb_gt:  mov r13d, 0x9F
.Lb_setcc:
    mov edi, 0x0F; call emit_u8; mov edi, r13d; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret


.Lb_null_cmp:
    # Evaluate the non-null optional operand to opt_ptr in rax, then compare [rax] vs 0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, r13
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_NULL
    jne 1f
    mov rdi, r14
1:  call cg_emit_expr
    # cmp qword ptr [rax], 0 (48 83 38 00)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0x38; call emit_u8; xor edi, edi;  call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, 0x94                           # sete al (== null)
    cmp ebx, TOK_EQ
    je 2f
    mov edi, 0x95                           # setne al (!= null)
2:  call emit_u8
    mov edi, 0xC0; call emit_u8
    # movzx eax, al (0F B6 C0)
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

.Lb_str_op:
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push rax (s1)
    mov rdi, r14; call cg_emit_expr
    # mov rsi, rax (48 89 C6); pop rdi (5F)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    cmp ebx, TOK_PLUS
    je .Lb_str_concat
    mov edi, HELPER_STR_EQ; mov esi, HBIT_STR_EQ; call emit_call_helper
    cmp ebx, TOK_EQ
    je .Lce_ret
    # xor eax, 1 (83 F0 01)
    mov edi, 0x83; call emit_u8; mov edi, 0xF0; call emit_u8; mov edi, 1; call emit_u8
    jmp .Lce_ret
.Lb_str_concat:
    mov edi, HELPER_STR_CONCAT; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lce_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_STR_LEN;      je .Lcm_str_len
    cmp ebx, BUILTIN_STR_SLICE;    je .Lcm_str_slice
    cmp ebx, BUILTIN_STR_STARTS;   je .Lcm_str_starts
    cmp ebx, BUILTIN_STR_ENDS;     je .Lcm_str_ends
    cmp ebx, BUILTIN_STR_CONTAINS; je .Lcm_str_contains
    cmp ebx, BUILTIN_STR_INDEX_OF; je .Lcm_str_indexof
    cmp ebx, BUILTIN_TO_STRING;    je .Lcm_to_string
    cmp ebx, BUILTIN_STR_SPLIT;    je .Lcm_str_split
    cmp ebx, BUILTIN_VEC_PUSH;     je .Lcm_vec_push
    cmp ebx, BUILTIN_VEC_POP;      je .Lcm_vec_pop
    cmp ebx, BUILTIN_VEC_LEN;      je .Lcm_vec_len
    cmp ebx, BUILTIN_VEC_CAP;      je .Lcm_vec_cap
    cmp ebx, BUILTIN_VEC_IS_EMPTY; je .Lcm_vec_is_empty
    cmp ebx, BUILTIN_VEC_CLEAR;    je .Lcm_vec_clear
    cmp ebx, BUILTIN_SB_APPEND;    je .Lcm_sb_append
    cmp ebx, BUILTIN_SB_APPEND_BYTE; je .Lcm_sb_app_byte
    cmp ebx, BUILTIN_SB_APPEND_INT;  je .Lcm_sb_app_int
    cmp ebx, BUILTIN_SB_CLEAR;     je .Lcm_vec_clear
    cmp ebx, BUILTIN_SB_TO_STR;    je .Lcm_sb_to_str
    cmp ebx, BUILTIN_MAP_SET;      je .Lcm_map_set
    cmp ebx, BUILTIN_SET_ADD;      je .Lcm_set_add
    cmp ebx, BUILTIN_MAP_GET;      je .Lcm_map_get
    cmp ebx, BUILTIN_MAP_HAS;      je .Lcm_map_has
    cmp ebx, BUILTIN_MAP_REMOVE;   je .Lcm_map_rem
    cmp ebx, BUILTIN_MAP_CLEAR;    je .Lcm_map_clear
    cmp ebx, BUILTIN_STR_TRIM;     je .Lcm_str_trim
    cmp ebx, BUILTIN_STR_REPLACE;  je .Lcm_str_replace
    cmp ebx, BUILTIN_STR_UPPER;    je .Lcm_str_upper
    cmp ebx, BUILTIN_STR_LOWER;    je .Lcm_str_lower
    jmp .Lce_ret

.Lcm_map_set:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push &map
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push key
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr
    # rdx=val, rsi=key, rdi=&map, ecx=is_str
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8 # mov rdx, rax
    mov edi, 0x5E; call emit_u8             # pop rsi (key)
    mov edi, 0x5F; call emit_u8             # pop rdi (&map)
    mov edi, 0xB9; call emit_u8; mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_MAP_SET; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_set_add:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push &set
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax (key)
    mov edi, 0x5F; call emit_u8             # pop rdi (&set)
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8 # xor edx, edx (val=0)
    mov edi, 0xB9; call emit_u8; mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_MAP_SET; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_map_get:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push &map
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax (key)
    mov edi, 0x5F; call emit_u8             # pop rdi (&map)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 2; call cg_emit_lea_rbp # rdx = &out_opt
    mov edi, 0xB9; call emit_u8; mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_MAP_GET; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_map_has:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, key
    mov edi, 0x5F; call emit_u8
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8 # xor edx, edx (out_opt = 0 -> returns bool)
    mov edi, 0xB9; call emit_u8; mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_MAP_GET; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_map_rem:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, 0xBA; call emit_u8; mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_MAP_REMOVE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_map_clear:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, HELPER_VEC_FREE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_trim:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_STR_TRIM; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_upper:
    mov r14d, 1; jmp 1f
.Lcm_str_lower:
    xor r14d, r14d
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, 0xBE; call emit_u8; mov edi, r14d; call emit_u32
    mov edi, HELPER_STR_CASE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_replace:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push s
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push from
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8 # mov rdx, to
    mov edi, 0x5E; call emit_u8             # pop rsi (from)
    mov edi, 0x5F; call emit_u8             # pop rdi (s)
    mov edi, HELPER_STR_REPLACE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_vec_push:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push &vec
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    # mov rsi, rax (48 89 C6); pop rdi (5F); mov edx, elem_size (BA <imm32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    and eax, 15
    lea rcx, [rip + g_ty_size]
    movzx eax, byte ptr [rcx + rax]
    push rax
    mov edi, 0xBA; call emit_u8
    pop rdi; call emit_u32
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_vec_pop:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp  # rsi = &out_opt
    mov edi, 0xBA; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_VEC_POP; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_vec_len:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8 # mov rax, [rax + 8]
    jmp .Lce_ret

.Lcm_vec_cap:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x10; call emit_u8 # mov rax, [rax + 16]
    jmp .Lce_ret

.Lcm_vec_is_empty:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0x78; call emit_u8; mov edi, 0x08; call emit_u8; xor edi, edi; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x94; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

.Lcm_vec_clear:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    xor edi, edi; call emit_u32                             # mov qword ptr [rax + 8], 0
    jmp .Lce_ret

.Lcm_sb_append:
    mov r14d, HELPER_SB_APPEND
    jmp .Lcm_str_2arg
.Lcm_sb_app_byte:
    mov r14d, HELPER_SB_APPEND_BYTE
    jmp .Lcm_str_2arg
.Lcm_sb_app_int:
    mov r14d, HELPER_SB_APPEND_INT
    jmp .Lcm_str_2arg

.Lcm_sb_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_split:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push s
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, delim
    mov edi, 0x5F; call emit_u8             # pop rdi (s)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 2; call cg_emit_lea_rbp  # rdx = &out_vec
    mov edi, HELPER_STR_SPLIT; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_len:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    call cg_emit_str_length
    jmp .Lce_ret

.Lcm_str_slice:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push s
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push start
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr                       # rax = end
    # mov rdx, rax (48 89 C2); pop rsi (5E = start); pop rdi (5F = s)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8
    mov edi, 0x5E; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, HELPER_STR_SLICE; xor esi, esi; call emit_call_helper
    # test rax, rax (48 85 C0); jnz ok (0x75) else TRAP_INDEX (rdx=bad_idx, rcx=len already set!)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov rdi, r12; call cg_set_loc
    mov edi, 0x75; mov esi, TRAP_INDEX; call cg_emit_skip_trap
    jmp .Lce_ret

.Lcm_str_starts:
    mov r14d, HELPER_STR_STARTS
    jmp .Lcm_str_2arg
.Lcm_str_ends:
    mov r14d, HELPER_STR_ENDS
.Lcm_str_2arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, r14d; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_contains:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, HELPER_STR_INDEX_OF; xor esi, esi; call emit_call_helper
    # cmp rax, 0 (48 83 F8 00); setge al (0F 9D C0); movzx eax, al (0F B6 C0)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xF8; call emit_u8; xor edi, edi; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x9D; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

.Lcm_str_indexof:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, HELPER_STR_INDEX_OF; xor esi, esi; call emit_call_helper
    # Wrap idx in temp 16B i64? slot at NODE_OFF_D
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov r13d, eax
    # mov [rbp+off+8], rax (48 89 85 <disp32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    # xor ecx, ecx (31 C9); cmp rax, 0 (48 83 F8 00); setge cl (0F 9D C1); mov [rbp+off], rcx (48 89 8D <disp32>)
    mov edi, 0x31; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xF8; call emit_u8; xor edi, edi; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x9D; call emit_u8; mov edi, 0xC1; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x8D; call emit_u8
    mov edi, r13d; call emit_u32
    xor edi, edi; mov esi, r13d; call cg_emit_lea_rbp
    jmp .Lce_ret

.Lcm_to_string:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR;  je .Lce_ret
    cmp r13d, TY_BOOL; je .Lcm_ts_bool
    cmp r13d, TY_U64;  je .Lcm_ts_u64
    cmp r13d, TY_F32;  je .Lcm_ts_f32
    cmp r13d, TY_F64;  je .Lcm_ts_f64
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_I64_TO_STR; xor esi, esi; call emit_call_helper
    jmp .Lce_ret
.Lcm_ts_u64:
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_U64_TO_STR; xor esi, esi; call emit_call_helper
    jmp .Lce_ret
.Lcm_ts_f32:
    # movd xmm0, eax (66 0F 6E C0); cvtss2sd xmm0, xmm0 (F3 0F 5A C0); movq rdi, xmm0 (66 48 0F 7E C7)
    mov edi, 0x66; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x6E; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0xF3; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x5A; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x66; call emit_u8; mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x7E; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_F64_TO_STR; xor esi, esi; call emit_call_helper
    jmp .Lce_ret
.Lcm_ts_f64:
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_F64_TO_STR; xor esi, esi; call emit_call_helper
    jmp .Lce_ret
.Lcm_ts_bool:
    lea rdi, [rip + .Lcg_s_true];  mov esi, 4; call add_rodata_cstr; mov r14d, eax
    lea rdi, [rip + .Lcg_s_false]; mov esi, 5; call add_rodata_cstr; mov r15d, eax
    # test rax, rax (48 85 C0); lea rcx, [rip + false]; lea rax, [rip + true]; cmovz rax, rcx (48 0F 44 C1)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x0D; call emit_u8
    mov r8, qword ptr [rip + g_code_len]; xor edi, edi; call emit_u32
    mov edi, r8d; mov esi, PATCH_RODATA; mov edx, r15d; xor ecx, ecx; call patch_add
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov r8, qword ptr [rip + g_code_len]; xor edi, edi; call emit_u32
    mov edi, r8d; mov esi, PATCH_RODATA; mov edx, r14d; xor ecx, ecx; call patch_add
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x44; call emit_u8; mov edi, 0xC1; call emit_u8
    jmp .Lce_ret

# --- Function & Builtin Calls (Fast Direct Arg Loading) ---
.Lce_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_PRINT;       je .Lcc_print
    cmp ebx, BUILTIN_PRINTLN;     je .Lcc_println
    cmp ebx, BUILTIN_PANIC;       je .Lcc_panic
    cmp ebx, BUILTIN_ASSERT;      je .Lcc_assert
    cmp ebx, BUILTIN_INT_PARSE;   je .Lcc_int_parse
    cmp ebx, BUILTIN_MEM_READ;    je .Lcc_mem_read
    cmp ebx, BUILTIN_MEM_WRITE;   je .Lcc_mem_write
    cmp ebx, BUILTIN_MEM_READ8;   je .Lcc_mem_read8
    cmp ebx, BUILTIN_MEM_READ16;  je .Lcc_mem_read16
    cmp ebx, BUILTIN_MEM_READ32;  je .Lcc_mem_read32
    cmp ebx, BUILTIN_MEM_WRITE8;  je .Lcc_mem_write8
    cmp ebx, BUILTIN_MEM_WRITE16; je .Lcc_mem_write16
    cmp ebx, BUILTIN_MEM_WRITE32; je .Lcc_mem_write32
    cmp ebx, BUILTIN_STR_EQ;      je .Lcc_str_eq
    cmp ebx, BUILTIN_NET_TCP_LISTEN;  je .Lcc_net_listen
    cmp ebx, BUILTIN_NET_TCP_ACCEPT;  je .Lcc_net_accept
    cmp ebx, BUILTIN_NET_TCP_CONNECT; je .Lcc_net_connect
    cmp ebx, BUILTIN_NET_SEND;        je .Lcc_net_send
    cmp ebx, BUILTIN_NET_RECV;        je .Lcc_net_recv
    cmp ebx, BUILTIN_NET_CLOSE;       je .Lcc_net_close
    cmp ebx, BUILTIN_NET_UDP_BIND;    je .Lcc_net_udp_bind
    cmp ebx, BUILTIN_NET_UDP_SENDTO;  je .Lcc_net_udp_sendto
    cmp ebx, BUILTIN_NET_UDP_RECV;    je .Lcc_net_recv
    cmp ebx, BUILTIN_FS_READ_FILE;    je .Lcc_fs_read_file
    cmp ebx, BUILTIN_FS_WRITE_FILE;   je .Lcc_fs_write_file
    cmp ebx, BUILTIN_FS_EXISTS;       je .Lcc_fs_exists
    cmp ebx, BUILTIN_FS_REMOVE;       je .Lcc_fs_remove
    cmp ebx, BUILTIN_FS_READ_LINE;    je .Lcc_fs_read_line
    cmp ebx, BUILTIN_FS_READ_BYTES;   je .Lcc_fs_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_BYTES;  je .Lcc_fs_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;   je .Lcc_fs_write_exec
    cmp ebx, BUILTIN_VEC_NEW;         je .Lcc_vec_new
    cmp ebx, BUILTIN_SB_NEW;          je .Lcc_vec_new
    cmp ebx, BUILTIN_OS_ARGC;         je .Lcc_os_argc
    cmp ebx, BUILTIN_OS_ARG;          je .Lcc_os_arg
    cmp ebx, BUILTIN_OS_ARG_STR;      je .Lcc_os_arg_str
    cmp ebx, BUILTIN_OS_ENV;          je .Lcc_os_env
    cmp ebx, BUILTIN_OS_NOW_MS;       je .Lcc_os_now_ms
    cmp ebx, BUILTIN_OS_EXIT;         je .Lcc_os_exit
    cmp ebx, BUILTIN_UEFI_ARCH;       je .Lcc_uefi_arch
    cmp ebx, BUILTIN_UEFI_VENDOR;     je .Lcc_uefi_vendor
    cmp ebx, BUILTIN_UEFI_SPEC_MAJ;   je .Lcc_uefi_spec_maj
    cmp ebx, BUILTIN_UEFI_SPEC_MIN;   je .Lcc_uefi_spec_min
    cmp ebx, BUILTIN_UEFI_FW_REV;     je .Lcc_uefi_fw_rev
    cmp ebx, BUILTIN_UEFI_MEM_BYTES;  je .Lcc_uefi_mem_bytes
    cmp ebx, BUILTIN_UEFI_SYSTAB;     je .Lcc_uefi_systab
    cmp ebx, BUILTIN_UEFI_IMGH;       je .Lcc_uefi_imgh
    cmp ebx, BUILTIN_UEFI_CLEAR;      je .Lcc_uefi_clear
    cmp ebx, BUILTIN_UEFI_SETCOLOR;   je .Lcc_uefi_setcolor
    cmp ebx, BUILTIN_UEFI_SETCURSOR;  je .Lcc_uefi_setcursor
    cmp ebx, BUILTIN_UEFI_EN_CURSOR;  je .Lcc_uefi_en_cursor
    cmp ebx, BUILTIN_UEFI_READ_KEY;   je .Lcc_uefi_read_key
    cmp ebx, BUILTIN_UEFI_WAIT_KEY;   je .Lcc_uefi_wait_key
    cmp ebx, BUILTIN_UEFI_SLEEP_MS;   je .Lcc_uefi_sleep_ms
    cmp ebx, BUILTIN_UEFI_REBOOT;     je .Lcc_uefi_reboot
    cmp ebx, BUILTIN_UEFI_SHUTDOWN;   je .Lcc_uefi_shutdown
    cmp ebx, BUILTIN_UEFI_FEXISTS;    je .Lcc_uefi_fexists
    cmp ebx, BUILTIN_UEFI_FSIZE;      je .Lcc_uefi_fsize
    cmp ebx, BUILTIN_UEFI_READFILE;   je .Lcc_uefi_readfile
    cmp ebx, BUILTIN_UEFI_CMDLINE;    je .Lcc_uefi_cmdline
    cmp ebx, BUILTIN_UEFI_BOOTIMG;    je .Lcc_uefi_bootimg
    cmp ebx, BUILTIN_UEFI_GOP_W;      je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_H;      je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_STRIDE; je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_FMT;    je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_FB;     je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_SIZE;   je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_RECT;   je .Lcc_uefi_gop_rect
    cmp ebx, BUILTIN_UEFI_ALLOC_PG;   je .Lcc_uefi_alloc_pg
    cmp ebx, BUILTIN_UEFI_FREE_PG;    je .Lcc_uefi_free_pg
    cmp ebx, BUILTIN_UEFI_EXIT_BS;    je .Lcc_uefi_exit_bs
    cmp ebx, BUILTIN_UEFI_LOC_PROTO;  je .Lcc_uefi_loc_proto
    cmp ebx, BUILTIN_UEFI_TIME_Y;     je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_MO;    je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_D;     je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_H;     je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_MI;    je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_S;     je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_FS_MKDIR;        je .Lcc_fs_mkdir
    cmp ebx, BUILTIN_FS_RMDIR;        je .Lcc_fs_rmdir
    cmp ebx, BUILTIN_FS_IS_DIR;       je .Lcc_fs_is_dir
    cmp ebx, BUILTIN_FS_IS_FILE;      je .Lcc_fs_is_file
    cmp ebx, BUILTIN_FS_FILE_SIZE;    je .Lcc_fs_file_size
    cmp ebx, BUILTIN_FS_RENAME;       je .Lcc_fs_rename
    cmp ebx, BUILTIN_FS_LIST_DIR;     je .Lcc_fs_list_dir
    cmp ebx, BUILTIN_MATH_SQRT;       je .Lcc_sqrt
    cmp ebx, BUILTIN_MATH_ABS;        je .Lcc_abs
    cmp ebx, BUILTIN_OS_PID;          je .Lcc_os_pid
    cmp ebx, BUILTIN_OS_SLEEP_MS;     je .Lcc_os_sleep_ms
    cmp ebx, BUILTIN_OS_CWD;          je .Lcc_os_cwd
    cmp ebx, BUILTIN_OS_CHDIR;        je .Lcc_os_chdir
    cmp ebx, BUILTIN_OS_EXEC;         je .Lcc_os_exec
    cmp ebx, BUILTIN_OS_EXEC_OUT;     je .Lcc_os_exec_out
    cmp ebx, BUILTIN_ADDR_OF;         je .Lcc_addr_of
    cmp ebx, BUILTIN_FN_PTR;          je .Lcc_fn_ptr
    cmp ebx, BUILTIN_INB;             je .Lcc_inb
    cmp ebx, BUILTIN_OUTB;            je .Lcc_outb
    cmp ebx, BUILTIN_ASM;             je .Lcc_asm

    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jnz .Lcc_args_sret
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SLICE_PARAMS
    jnz .Lcc_args_slices
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lcc_extern_call
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, 0; je .Lcc_emit_call
    cmp eax, 1; je .Lcc_arg1_fast
    cmp eax, 2; je .Lcc_arg2_try
    jmp .Lcc_args_stack

# --- System V C-ABI Call for extern "C" (0..16 int/float args, rdi..r9 + xmm0..xmm7 + stack, 16B aligned) ---
.Lcc_extern_call:
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]  # N = arg count
    test r14d, r14d
    jz .Lcc_ext_do_call_0

    # Pass 1: count int_regs (<=6), flt_regs (<=8), and stack overflow args (stk_cnt)
    xor r8d, r8d                            # int_cnt
    xor r9d, r9d                            # flt_cnt
    xor r10d, r10d                          # stk_cnt
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lcc_ext_cnt_loop:
    cmp r13, -1; je .Lcc_ext_cnt_done
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_F64; je 1f
    cmp ecx, TY_F32; je 1f
    cmp r8d, 6; jae 2f
    inc r8d; jmp 3f
1:  cmp r9d, 8; jae 2f
    inc r9d; jmp 3f
2:  inc r10d
3:  movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_ext_cnt_loop
.Lcc_ext_cnt_done:
    # stk_even = (stk_cnt + 1) & ~1; total_slots = (stk_even + int_cnt + flt_cnt + 1) & ~1
    lea r15d, [r10d + 1]
    and r15d, -2                            # r15d = stk_even
    lea eax, [r15d + r8d]
    add eax, r9d
    inc eax
    and eax, -2
    shl eax, 3                              # eax = total_bytes (16B aligned)

    # Pass 2: record exact rsp-relative byte offset for each arg i in cg_ext_off[i]
    push r10                                # [rsp+24] = stk_cnt
    push r9                                 # [rsp+16] = flt_cnt
    push r8                                 # [rsp+8]  = int_cnt
    push rax                                # [rsp+0]  = total_bytes

    lea r11, [rip + cg_ext_off]
    xor ecx, ecx                            # i
    xor edx, edx                            # cur_int
    xor r10d, r10d                          # cur_flt
    xor r14d, r14d                          # cur_stk
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lcc_ext_off_loop:
    cmp r13, -1; je .Lcc_ext_off_done
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TYPE]
    cmp esi, TY_F64; je 1f
    cmp esi, TY_F32; je 1f
    cmp edx, 6; jae 2f
    lea esi, [r15d + edx]
    inc edx; jmp 3f
1:  cmp r10d, 8; jae 2f
    lea esi, [r15d + r8d]
    add esi, r10d
    inc r10d; jmp 3f
2:  mov esi, r14d
    inc r14d
3:  shl esi, 3
    mov dword ptr [r11 + rcx * 4], esi
    inc ecx
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_ext_off_loop
.Lcc_ext_off_done:
    # Emit: sub rsp, total_bytes
    mov eax, dword ptr [rsp]
    cmp eax, 128; jae .Lcc_ext_sub32
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xEC; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcc_ext_eval_init
.Lcc_ext_sub32:
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xEC; call emit_u8
    pop rdi; call emit_u32

.Lcc_ext_eval_init:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d                          # i = 0
.Lcc_ext_eval_loop:
    cmp r13, -1; je .Lcc_ext_load_regs
    push r14
    mov rdi, r13
    call cg_emit_expr
    pop r14
    lea rcx, [rip + cg_ext_off]
    mov eax, dword ptr [rcx + r14 * 4]
    cmp eax, 128; jae .Lcc_ext_st32
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x44; call emit_u8; mov edi, 0x24; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcc_ext_enext
.Lcc_ext_st32:
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x84; call emit_u8; mov edi, 0x24; call emit_u8
    pop rdi; call emit_u32
.Lcc_ext_enext:
    inc r14d
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_ext_eval_loop

.Lcc_ext_load_regs:
    pop r13                                 # total_bytes
    pop r14                                 # int_cnt (0..6)
    pop r8                                  # flt_cnt (0..8)
    pop r9                                  # stk_cnt
    push r9                                 # [rsp+16] = stk_cnt
    push r8                                 # [rsp+8]  = flt_cnt
    push r13                                # [rsp+0]  = total_bytes

    # Load int_cnt integer register args into rdi..r9
    xor ecx, ecx
.Lcc_ext_ld_loop:
    cmp ecx, r14d; jae .Lcc_ext_ld_xmm
    push rcx
    lea eax, [r15d + ecx]
    shl eax, 3
    push rax
    lea rdx, [rip + .Lext_reg_rex]
    movzx edi, byte ptr [rdx + rcx]
    call emit_u8
    mov edi, 0x8B; call emit_u8
    pop rax
    pop rcx
    push rcx
    push rax
    lea rdx, [rip + .Lext_reg_mod]
    movzx edi, byte ptr [rdx + rcx]
    cmp eax, 128; jb 1f
    add edi, 0x40
1:  call emit_u8
    mov edi, 0x24; call emit_u8
    pop rax
    cmp eax, 128; jae 2f
    mov edi, eax; call emit_u8
    jmp 3f
2:  mov edi, eax; call emit_u32
3:  pop rcx
    inc ecx
    jmp .Lcc_ext_ld_loop

    # Load flt_cnt float register args into xmm0..xmm7 via movq xmmJ, [rsp + disp]
.Lcc_ext_ld_xmm:
    mov r8, qword ptr [rsp + 8]             # flt_cnt
    xor ecx, ecx
.Lcc_ext_lx_loop:
    cmp ecx, r8d; jae .Lcc_ext_pre_call
    push rcx
    push r8
    lea eax, [r15d + r14d]
    add eax, ecx
    shl eax, 3                              # disp = (stk_even + int_cnt + j) * 8
    push rax
    mov edi, 0xF3; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x7E; call emit_u8
    mov eax, dword ptr [rsp]
    mov edi, dword ptr [rsp + 16]; shl edi, 3; or edi, 0x44
    cmp eax, 128; jb 1f
    add edi, 0x40
1:  call emit_u8
    mov edi, 0x24; call emit_u8
    pop rax
    cmp eax, 128; jae 2f
    mov edi, eax; call emit_u8
    jmp 3f
2:  mov edi, eax; call emit_u32
3:  pop r8
    pop rcx
    inc ecx
    jmp .Lcc_ext_lx_loop

.Lcc_ext_pre_call:
    pop r13                                 # total_bytes
    pop r8                                  # flt_cnt
    pop r14                                 # stk_cnt
    test r14d, r14d
    jnz .Lcc_ext_call_with_stack
    cmp r13d, 128; jae 1f
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC4; call emit_u8
    mov edi, r13d; call emit_u8
    jmp .Lcc_ext_do_call
1:  mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC4; call emit_u8
    mov edi, r13d; call emit_u32
    jmp .Lcc_ext_do_call

.Lcc_ext_call_with_stack:
    push r8
    mov edi, 0xB8; call emit_u8             # mov eax, flt_cnt (variadic ABI)
    pop rdi; call emit_u32
    mov edi, 0xE8; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r14d; mov esi, PATCH_EXTERN; mov edx, ebx; xor ecx, ecx
    call patch_add
    cmp r13d, 128; jae 1f
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC4; call emit_u8
    mov edi, r13d; call emit_u8
    jmp .Lcc_ext_ret_ext
1:  mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC4; call emit_u8
    mov edi, r13d; call emit_u32
    jmp .Lcc_ext_ret_ext

.Lcc_ext_do_call_0:
    xor r8d, r8d
.Lcc_ext_do_call:
    test r8d, r8d
    jnz 1f
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp 2f
1:  push r8
    mov edi, 0xB8; call emit_u8
    pop rdi; call emit_u32
2:  mov edi, 0xE8; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r14d; mov esi, PATCH_EXTERN; mov edx, ebx; xor ecx, ecx
    call patch_add

.Lcc_ext_ret_ext:
    # Sign/zero-extend narrow integer returns or move float return from xmm0 -> rax
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_RET_TYPE]
    cmp eax, TY_F64;  je .Lce_ret_f64
    cmp eax, TY_F32;  je .Lce_ret_f32
    cmp eax, TY_I8;   je .Lce_ret_i8
    cmp eax, TY_I16;  je .Lce_ret_i16
    cmp eax, TY_I32;  je .Lce_ret_i32
    cmp eax, TY_U8;   je .Lce_ret_u8
    cmp eax, TY_BOOL; je .Lce_ret_u8
    cmp eax, TY_U16;  je .Lce_ret_u16
    cmp eax, TY_U32;  je .Lce_ret_u32
    jmp .Lce_ret
.Lce_ret_f64:
    # movq rax, xmm0 (66 48 0F 7E C0)
    mov edi, 0x66; call emit_u8; mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x7E; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_f32:
    # movd eax, xmm0 (66 0F 7E C0)
    mov edi, 0x66; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x7E; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_i8:
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xBE; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_i16:
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xBF; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_i32:
    mov edi, 0x48; call emit_u8; mov edi, 0x63; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_u8:
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_u16:
    mov edi, 0x0F; call emit_u8; mov edi, 0xB7; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_u32:
    mov edi, 0x89; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

.Lcc_arg1_fast:
    # 1-arg zero-push call: eval arg0 -> mov rdi, rax -> call
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 7
    call cg_rax_take                        # mov rdi, rax
    jmp .Lcc_emit_call

.Lcc_arg2_try:
    # 2-arg zero-push call if arg1 is a register-allocated ident or int
    mov r13, qword ptr [r12 + NODE_OFF_A]   # arg0 idx
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # arg1 idx
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne .Lcc_args_stack
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lcc_args_stack
    push rax                                # r_arg1
    mov rdi, r13; call cg_emit_expr
    mov edi, 7
    call cg_rax_take                        # mov rdi, rax
    pop rsi                                 # r_arg1 -> mov rsi, r_arg1 (8B /r with reg=6(rsi))
    mov edi, 0x8B; mov edx, 6; call emit_rex_op_rm
    jmp .Lcc_emit_call

.Lcc_args_slices:
    # Fast zero-push path: reg-allocated slices, fixed stack arrays, callee-saved scalars, spilled
    # scalars, and integer constants moved directly into rdi..r9 without stack pushes
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
.Lcc_asf_chk:
    cmp r13, -1; je .Lcc_asf_emit
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_KIND]
    cmp edx, NODE_INT; je .Lcc_asf_chk_imm
    cmp edx, NODE_IDENT; jne .Lcc_as_slow
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_VEC_BASE + 1; jb 11f
    cmp edx, TY_SLICE_BASE; jb .Lcc_as_slow
11: cmp edx, TY_ARRAY_BASE
    jae .Lcc_asf_chk_arr
    cmp edx, TY_SLICE_BASE
    jae .Lcc_asf_chk_sl
    # Scalar ident in callee-saved reg (4..8) or stack slot (< 0, not dead)?
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r8
    cmp eax, -0x1000000; je .Lcc_as_slow
    cmp eax, 0; jl .Lcc_asf_sc_ok
    cmp eax, 4; jl .Lcc_as_slow
.Lcc_asf_sc_ok:
    inc r14d
    cmp r14d, 6; ja .Lcc_as_slow
    movsxd r13, dword ptr [r8 + NODE_OFF_NEXT]
    jmp .Lcc_asf_chk
.Lcc_asf_chk_imm:
    inc r14d
    cmp r14d, 6; ja .Lcc_as_slow
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_asf_chk
.Lcc_asf_chk_arr:
    cmp edx, TY_ARRAY_BASE + 16; jae .Lcc_as_slow
    add r14d, 2
    cmp r14d, 6; ja .Lcc_as_slow
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_asf_chk
.Lcc_asf_chk_sl:
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 4; jl 1f
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    call cg_get_var_loc
    cmp eax, 4; jl 1f
    pop r8
    add r14d, 2
    cmp r14d, 6; ja .Lcc_as_slow
    movsxd r13, dword ptr [r8 + NODE_OFF_NEXT]
    jmp .Lcc_asf_chk
1:  pop r8
    jmp .Lcc_as_slow

.Lcc_asf_emit:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
.Lcc_asf_el:
    cmp r13, -1; je .Lcc_emit_call
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lcc_asf_e_id
    lea rcx, [rip + .Labi_hw]
    movzx edi, byte ptr [rcx + r14]
    mov rsi, qword ptr [rax + NODE_OFF_A]
    call emit_mov_hw_imm
    inc r14d
    jmp 2f
.Lcc_asf_e_id:
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_VEC_BASE + 1; jb 11f
    cmp edx, TY_SLICE_BASE; jb .Lcc_as_slow
11: cmp edx, TY_ARRAY_BASE
    jae .Lcc_asf_e_arr
    cmp edx, TY_SLICE_BASE
    jae .Lcc_asf_e_sl
    # Scalar ident (reg 4..8 or stack slot [rbp + off])
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0; jl .Lcc_asf_e_stk
    mov edi, r14d
    mov esi, eax
    call emit_mov_abi_from_reg
    inc r14d
    jmp 2f
.Lcc_asf_e_stk:
    # mov abi_hw, qword ptr [rbp + off] (REX 8B ModRM(mod=10, reg=abi_r3, rm=5) disp32)
    push rax
    lea rcx, [rip + .Labi_hi]; movzx edi, byte ptr [rcx + r14]; shl edi, 2; or edi, 0x48
    call emit_u8
    mov edi, 0x8B; call emit_u8
    lea rcx, [rip + .Labi_r3]; movzx edi, byte ptr [rcx + r14]; shl edi, 3; or edi, 0x85
    call emit_u8
    pop rdi; call emit_u32
    inc r14d
    jmp 2f
.Lcc_asf_e_arr:
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax
    lea rcx, [rip + .Labi_hw]; movzx edi, byte ptr [rcx + r14]
    call cg_emit_lea_rbp
    inc r14d
    mov rax, qword ptr [rsp]
    mov esi, dword ptr [rax + NODE_OFF_TYPE]
    shr esi, 16
    lea rcx, [rip + .Labi_hw]; movzx edi, byte ptr [rcx + r14]
    call emit_mov_hw_imm
    inc r14d
    jmp 2f
.Lcc_asf_e_sl:
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    mov edi, r14d
    mov esi, eax
    call emit_mov_abi_from_reg
    inc r14d
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    call cg_get_var_loc
    mov edi, r14d
    mov esi, eax
    call emit_mov_abi_from_reg
    inc r14d
2:  pop rax
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_asf_el

.Lcc_args_sret:
    # If callee returns Vec<T>/StringBuilder/Map/Set, free any previous temp slot buffer before call
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_RET_TYPE]
    movzx eax, al
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp
    mov edi, HELPER_VEC_FREE; xor esi, esi; call emit_call_helper
1:  cmp r12, qword ptr [rip + cg_dest_node]; jne .Lcc_sret_temp
    mov esi, dword ptr [rip + cg_dest_off]
    test esi, esi; jnz .Lcc_sret_local
    xor edi, edi; call cg_load_var_rax
    jmp .Lcc_sret_push
.Lcc_sret_temp:
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax
.Lcc_sret_local:
    xor edi, edi
    call cg_emit_lea_rbp
.Lcc_sret_push:
    mov edi, 0x50; call emit_u8             # push &sret_temp as arg 0
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov r14d, 1
    xor r15d, r15d
    jmp .Lcc_as_loop

.Lcc_as_slow:
    # Arrays/Vecs passed to slice params become (ptr, len); slices forward (ptr, len)
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
    xor r15d, r15d
.Lcc_as_loop:
    cmp r13, -1
    je .Lcc_pop_args
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_VEC_BASE + 1
    jb .Lcc_as_scalar
    cmp edx, TY_SLICE_BASE
    jb .Lcc_as_chk_vec
    cmp edx, TY_ARRAY_BASE + 16
    jae .Lcc_as_scalar
    cmp edx, TY_ARRAY_BASE
    jb .Lcc_as_slice
    push rcx
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax
    xor edi, edi
    call cg_emit_lea_rbp                    # lea rax, [rbp + array]
    mov edi, 0x50; call emit_u8
    mov edi, 0xB8; call emit_u8             # mov eax, N
    pop rdi
    shr edi, 16
    call emit_u32
    mov edi, 0x50; call emit_u8
    add r14d, 2
    jmp .Lcc_as_next
.Lcc_as_chk_vec:
    cmp r15d, 8
    jae .Lcc_as_scalar
    mov r8, rbx; shl r8, FN_SHIFT; add r8, qword ptr [rip + g_fns]
    movzx r8d, byte ptr [r8 + FN_OFF_PTYPES + r15 * 4]
    cmp r8d, TY_SLICE_BASE; jb .Lcc_as_scalar
    cmp r8d, TY_ARRAY_BASE; jae .Lcc_as_scalar
    # Coerce Vec<T> -> slice (ptr, len)
    mov rdi, r13; call cg_emit_expr         # rax = &vec
    mov edi, 0xFF; call emit_u8; mov edi, 0x30; call emit_u8             # push [rax] (ptr)
    mov edi, 0xFF; call emit_u8; mov edi, 0x70; call emit_u8; mov edi, 0x08; call emit_u8 # push [rax+8] (len)
    add r14d, 2
    jmp .Lcc_as_next
.Lcc_as_slice:
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_load_var_rax
    mov edi, 0x50; call emit_u8
    pop rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    call cg_load_var_rax
    mov edi, 0x50; call emit_u8
    add r14d, 2
    jmp .Lcc_as_next
.Lcc_as_scalar:
    mov rdi, r13
    call cg_emit_expr
    mov edi, 0x50; call emit_u8
    inc r14d
.Lcc_as_next:
    inc r15d
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_as_loop

.Lcc_args_stack:
    # Arguments up to the last one that needs code are evaluated in order: all but that last
    # one are pushed, it goes straight to its register. The rest are variables in registers
    # or constants and are moved into place after the pops.
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 6
    ja .Lcc_args_push_all
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
    xor r15d, r15d                          # number of arguments up to the last complex one
1:  cmp r13, -1
    je 2f
    inc r14d
    mov rdi, r13
    call cg_arg_simple
    test eax, eax
    jnz 3f
    mov r15d, r14d
3:  shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    jmp 1b
2:  mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
4:  cmp r14d, r15d
    jae 5f
    mov rdi, r13
    call cg_emit_expr
    lea eax, [r14 + 1]
    cmp eax, r15d
    je 6f
    call cg_rax_push
    jmp 7f
6:  lea rcx, [rip + .Labi_hw]
    movzx edi, byte ptr [rcx + r14]
    call cg_rax_take
7:  inc r14d
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    jmp 4b
5:  lea r14d, [r15 - 2]
1:  test r14d, r14d
    js 2f
    lea rcx, [rip + .Labi_hw]
    movzx edi, byte ptr [rcx + r14]
    call emit_pop_hw
    dec r14d
    jmp 1b
2:  mov r14d, r15d
1:  cmp r13, -1
    je .Lcc_emit_call
    lea rcx, [rip + .Labi_hw]
    movzx edi, byte ptr [rcx + r14]
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    je 3f
    mov rsi, qword ptr [rax + NODE_OFF_A]
    call emit_mov_hw_imm
    jmp 4f
3:  push rdi
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    lea rcx, [rip + .Lreg_hw]
    movzx esi, byte ptr [rcx + rax]
    pop rdi
    call emit_mov_hw
4:  inc r14d
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    jmp 1b

.Lcc_args_push_all:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
.Lcc_push_loop:
    cmp r13, -1; je .Lcc_pop_args
    mov rdi, r13; call cg_emit_expr
    call cg_rax_push
    inc r14d
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_push_loop
.Lcc_pop_args:
    dec r14d
.Lcc_pop_loop:
    cmp r14d, 0; jl .Lcc_emit_call
    cmp r14d, 0; je .Lp_rdi
    cmp r14d, 1; je .Lp_rsi
    cmp r14d, 2; je .Lp_rdx
    cmp r14d, 3; je .Lp_rcx
    cmp r14d, 4; je .Lp_r8
    cmp r14d, 5; je .Lp_r9
    jmp .Lcc_pop_next
.Lp_rdi: mov edi, 0x5F; call emit_u8; jmp .Lcc_pop_next
.Lp_rsi: mov edi, 0x5E; call emit_u8; jmp .Lcc_pop_next
.Lp_rdx: mov edi, 0x5A; call emit_u8; jmp .Lcc_pop_next
.Lp_rcx: mov edi, 0x59; call emit_u8; jmp .Lcc_pop_next
.Lp_r8:  mov edi, 0x41; call emit_u8; mov edi, 0x58; call emit_u8; jmp .Lcc_pop_next
.Lp_r9:  mov edi, 0x41; call emit_u8; mov edi, 0x59; call emit_u8
.Lcc_pop_next:
    dec r14d
    jmp .Lcc_pop_loop

.Lcc_emit_call:
    mov edi, 0xE8; call emit_u8
    # If calling self inside a parallel binary-rec fn, jump straight to fast f_seq
    cmp rbx, qword ptr [rip + cg_cur_fn_idx]
    jne .Lcc_call_patch
    mov rax, qword ptr [rip + cg_cur_seq_off]
    cmp rax, -1
    je .Lcc_call_patch
    mov rcx, qword ptr [rip + g_code_len]
    add rcx, 4
    sub rax, rcx
    mov edi, eax
    call emit_u32
    jmp .Lce_ret
.Lcc_call_patch:
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi;  call emit_u32
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, PATCH_CALL_FN
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jz 1f
    mov esi, PATCH_EXTERN
1:  mov edi, r13d; mov edx, ebx; xor ecx, ecx
    call patch_add
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lcc_ext_ret_ext
    jmp .Lce_ret

.Lcc_print:
    xor r14d, r14d; jmp .Lcc_print_common
.Lcc_println:
    mov r14d, 1
.Lcc_print_common:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_STR
    je .Lcc_p_str
    cmp eax, TY_BOOL
    je .Lcc_p_bool
    cmp eax, TY_U64
    je .Lcc_p_u64
    cmp eax, TY_F64
    je .Lcc_p_f64
    cmp eax, TY_F32
    je .Lcc_p_f32
    mov edi, HELPER_PRINT_I64; mov esi, HBIT_PRINT_I64; call emit_call_helper
    jmp .Lcc_p_nl
.Lcc_p_f32:
    lea rdi, [rip + .Lmb_edi_f32_f64]; mov esi, 13; call emit_bytes
.Lcc_p_f64:
    mov edi, HELPER_PRINT_F64; mov esi, HBIT_PRINT_F64; call emit_call_helper
    jmp .Lcc_p_nl
.Lcc_p_bool:
    mov edi, HELPER_PRINT_BOOL; mov esi, HBIT_PRINT_BOOL; call emit_call_helper
    jmp .Lcc_p_nl
.Lcc_p_u64:
    mov edi, HELPER_PRINT_U64; mov esi, HBIT_PRINT_U64; call emit_call_helper
    jmp .Lcc_p_nl
.Lcc_p_str:
    mov edi, HELPER_PRINT_STR; mov esi, HBIT_PRINT_STR; call emit_call_helper
.Lcc_p_nl:
    test r14d, r14d; jz .Lce_ret
    mov edi, HELPER_PRINT_NL; mov esi, HBIT_PRINT_NL; call emit_call_helper
    jmp .Lce_ret

.Lcc_mem_read:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_MEM_READ; mov esi, HBIT_MEM_READ; call emit_call_helper
    jmp .Lce_ret

.Lcc_mem_write:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, HELPER_MEM_WRITE; mov esi, HBIT_MEM_WRITE; call emit_call_helper
    jmp .Lce_ret

.Lcc_mem_read8:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0x00; call emit_u8
    jmp .Lce_ret

.Lcc_mem_read16:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x0F; call emit_u8; mov edi, 0xB7; call emit_u8; mov edi, 0x00; call emit_u8
    jmp .Lce_ret

.Lcc_mem_read32:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x8B; call emit_u8; mov edi, 0x00; call emit_u8
    jmp .Lce_ret

.Lcc_mem_write8:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5F; call emit_u8
    mov edi, 0x88; call emit_u8; mov edi, 0x07; call emit_u8
    jmp .Lce_ret

.Lcc_mem_write16:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5F; call emit_u8
    mov edi, 0x66; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x07; call emit_u8
    jmp .Lce_ret

.Lcc_mem_write32:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5F; call emit_u8
    mov edi, 0x89; call emit_u8; mov edi, 0x07; call emit_u8
    jmp .Lce_ret

.Lcc_panic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    # mov rdi, rax (48 89 C7); call __rt_panic
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_PANIC
    mov esi, HBIT_PANIC
    call emit_call_helper
    jmp .Lce_ret

.Lcc_assert:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    # test rax, rax (48 85 C0); jnz .ok (0F 85 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x85; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    jmp 2f
1:  lea rdi, [rip + .Lcg_s_assert]; mov esi, 16; call add_rodata_cstr
    mov rbx, rax
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x3D; call emit_u8 # lea rdi, [rip + disp32]
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r14d; mov esi, PATCH_RODATA; mov edx, ebx; xor ecx, ecx; call patch_add
2:  mov edi, HELPER_PANIC; mov esi, HBIT_PANIC; call emit_call_helper
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax
    mov qword ptr [rip + cg_rax_end], -1
    jmp .Lce_ret

.Lcc_int_parse:
    # T.parse(s: str) -> Result<T, str> in temp slot NODE_OFF_D
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    # mov rdi, rax (48 89 C7)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov r13d, dword ptr [r12 + NODE_OFF_AUX] # target int type
    # movabs rsi, g_ty_min[r13] (48 BE <imm64>)
    mov edi, 0x48; call emit_u8; mov edi, 0xBE; call emit_u8
    lea rcx, [rip + g_ty_min]; mov rdi, qword ptr [rcx + r13 * 8]; call emit_u64
    # movabs rdx, g_ty_max[r13] (48 BA <imm64>)
    mov edi, 0x48; call emit_u8; mov edi, 0xBA; call emit_u8
    lea rcx, [rip + g_ty_max]; mov rdi, qword ptr [rcx + r13 * 8]; call emit_u64
    # mov ecx, g_ty_unsigned[r13] (B9 <imm32>)
    mov edi, 0xB9; call emit_u8
    lea rcx, [rip + g_ty_unsigned]; movzx edi, byte ptr [rcx + r13]; call emit_u32
    # lea r8, [rbp + slot_off] (4C 8D 85 <disp32>)
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    push rax
    mov edi, 0x4C; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x85; call emit_u8
    pop rdi; call emit_u32
    mov edi, HELPER_STR_PARSE_INT; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_str_eq:
    mov r14d, HELPER_STR_EQ
    mov r15d, HBIT_STR_EQ
.Lcc_net_2arg_common:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    # Only bypass the evaluation stack for two simple, register-safe operands.
    mov rdi, rax
    call cg_net_arg_reg
    js .Lcc_net_eval
    mov r13d, eax
    mov rdi, rbx; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_INT
    je .Lcc_net_imm
    call cg_net_arg_reg
    js .Lcc_net_eval
    mov esi, eax; mov edi, 1; call emit_mov_abi_from_reg
    jmp .Lcc_net_reg0
.Lcc_net_imm:
    mov rsi, qword ptr [rdi + NODE_OFF_A]
    mov eax, esi
    cmp rax, rsi
    jne .Lcc_net_eval
    mov edi, 0xBE; call emit_u8             # mov esi, imm32
    mov edi, esi; call emit_u32
.Lcc_net_reg0:
    xor edi, edi; mov esi, r13d; call emit_mov_abi_from_reg
    jmp .Lcc_net_args_ready
.Lcc_net_eval:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8                     # push rax (arg0)
    mov rdi, rbx; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax
    mov edi, 0x5F; call emit_u8                     # pop rdi (arg0)
.Lcc_net_args_ready:
    cmp r14d, HELPER_NET_SEND
    jne .Lcc_net_call
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; je 1f
    call cg_tcp_send_flags
1:  # Pass edx = byte count, or -1 for a runtime C string scan.
    mov rdi, rbx; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_STR
    je .Lcc_net_literal
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT
    jne .Lcc_net_dynamic
    mov eax, dword ptr [rdi + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae .Lcc_net_dynamic
    lea rcx, [rip + cg_var_addr]
    cmp byte ptr [rcx + rax], 0; jne .Lcc_net_dynamic
    lea rcx, [rip + cg_var_init]
    mov rdi, qword ptr [rcx + rax * 8]
    test rdi, rdi; jz .Lcc_net_dynamic
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_STR
    jne .Lcc_net_dynamic
.Lcc_net_literal:
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    mov rbx, rdi
    xor eax, eax
    test rcx, rcx
    jz 1f
    repne scasb
    jne 1f
    dec rdi                                 # first NUL ends the payload
1:  sub rdi, rbx
    mov rbx, rdi
    mov edi, 0xBA; call emit_u8             # mov edx, imm32
    mov edi, ebx; call emit_u32
    jmp .Lcc_net_call
.Lcc_net_dynamic:
    mov edi, 0x83; call emit_u8             # or edx, -1
    mov edi, 0xCA; call emit_u8
    mov edi, 0xFF; call emit_u8
.Lcc_net_call:
    cmp r14d, HELPER_NET_RECV
    jne .Lcc_net_helper
    # A discarded small read can use a private stack buffer on Linux.
    # Require the entire RHS to be this call and the binding to be dead.
    # Nested uses, variable limits and larger buffers keep the ring helper.
    cmp qword ptr [rip + g_target], TARGET_X86_64; jne .Lcc_net_helper
    mov rax, qword ptr [rip + cg_list_stmt]
    test rax, rax; jz .Lcc_net_helper
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_EXPR_STMT; je 1f
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LET; jne .Lcc_net_helper
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Lcc_net_helper
    lea rcx, [rip + cg_var_loc]
    cmp dword ptr [rcx + rdx * 4], -0x1000000; jne .Lcc_net_helper
1:  mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp rax, r12; jne .Lcc_net_helper
    mov rax, rbx
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lcc_net_helper
    mov rax, qword ptr [rax + NODE_OFF_A]
    dec rax
    cmp rax, 4095; ja .Lcc_net_helper
    lea rdi, [rip + .Llin_read_drop]
    mov esi, .Llin_read_drop_end - .Llin_read_drop
    call emit_bytes
    jmp .Lce_ret
.Lcc_net_helper:
    mov edi, r14d; mov esi, r15d; call emit_call_helper
    jmp .Lce_ret

.Lcc_net_listen:
    mov r14d, HELPER_NET_TCP_LISTEN
    mov r15d, HBIT_NET_TCP_LISTEN
    jmp .Lcc_net_lb_common
.Lcc_net_udp_bind:
    mov r14d, HELPER_NET_UDP_BIND
    mov r15d, HBIT_NET_UDP_BIND
.Lcc_net_lb_common:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    je .Lcc_net_lb_2arg
    # 1-arg: (port) -> rdi = port, rsi = 0 (0.0.0.0)
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, 0x31; call emit_u8; mov edi, 0xF6; call emit_u8                              # xor esi, esi
    mov edi, r14d; mov esi, r15d; call emit_call_helper
    jmp .Lce_ret
.Lcc_net_lb_2arg:
    # 2-arg: (ip_str, port) -> parse_ipv4(ip) -> rsi, port -> rdi
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, HELPER_NET_PARSE_IPV4; mov esi, HBIT_NET_PARSE_IPV4; call emit_call_helper
    mov edi, 0x50; call emit_u8                     # push rax (ip_net)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax (port)
    mov edi, 0x5E; call emit_u8                     # pop rsi (ip_net)
    mov edi, r14d; mov esi, r15d; call emit_call_helper
    jmp .Lce_ret

.Lcc_net_accept:
    mov r14d, HELPER_NET_TCP_ACCEPT
    mov r15d, HBIT_NET_TCP_ACCEPT
    jmp .Lcc_net_1arg_common
.Lcc_net_close:
    mov r14d, HELPER_NET_CLOSE
    mov r15d, HBIT_NET_CLOSE
.Lcc_net_1arg_common:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    call cg_net_arg_reg
    js 1f
    mov esi, eax; xor edi, edi; call emit_mov_abi_from_reg
    jmp .Lcc_net_call
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, r14d; mov esi, r15d; call emit_call_helper
    jmp .Lce_ret

.Lcc_net_connect:
    mov r14d, HELPER_NET_TCP_CONNECT
    mov r15d, HBIT_NET_TCP_CONNECT
    jmp .Lcc_net_2arg_common
.Lcc_net_send:
    mov r14d, HELPER_NET_SEND
    mov r15d, HBIT_NET_SEND
    jmp .Lcc_net_2arg_common
.Lcc_net_recv:
    mov r14d, HELPER_NET_RECV
    mov r15d, HBIT_NET_RECV
    jmp .Lcc_net_2arg_common

.Lcc_net_udp_sendto:
    # (fd, ip, port, msg) -> rdi, rsi, rdx, rcx
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                     # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                     # push ip
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                     # push port
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8 # mov rcx, rax (msg)
    mov edi, 0x5A; call emit_u8                     # pop rdx (port)
    mov edi, 0x5E; call emit_u8                     # pop rsi (ip)
    mov edi, 0x5F; call emit_u8                     # pop rdi (fd)
    mov edi, HELPER_NET_UDP_SENDTO; mov esi, HBIT_NET_UDP_SENDTO; call emit_call_helper
    jmp .Lce_ret

# --- Built-in "fs" and "os" call emitters ---
.Lcc_fs_read_file:
    mov r14d, HELPER_FS_READ_FILE
    jmp .Lcc_fo_1arg_sret
.Lcc_fs_remove:
    mov r14d, HELPER_FS_REMOVE
    jmp .Lcc_fo_1arg_sret
.Lcc_fs_read_line:
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp  # rdi = &out_opt
    mov edi, HELPER_FS_READ_LINE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret
.Lcc_vec_new:
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov r13d, eax
    mov esi, r13d; mov edi, 7; call cg_emit_lea_rbp # rdi = &temp_slot
    mov edi, HELPER_VEC_FREE; xor esi, esi; call emit_call_helper
    mov esi, r13d; xor edi, edi; call cg_emit_lea_rbp # rax = &temp_slot
    jmp .Lce_ret
.Lcc_os_arg:
    mov r14d, HELPER_OS_ARG
    jmp .Lcc_fo_1arg_sret
.Lcc_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xEC; call emit_u8; mov edi, 16; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE6; call emit_u8
    mov edi, HELPER_OS_ARG; xor esi, esi; call emit_call_helper
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x44; call emit_u8; mov edi, 0x24; call emit_u8; mov edi, 8; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0x3C; call emit_u8; mov edi, 0x24; call emit_u8; xor edi, edi; call emit_u8
    mov edi, 0x75; call emit_u8; mov edi, 7; call emit_u8
    lea rdi, [rip + .Lcg_empty_cstr]; xor esi, esi; call add_rodata_cstr
    mov r13d, eax
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    xor edi, edi; call emit_u32
    mov rdi, qword ptr [rip + g_code_len]; sub rdi, 4
    mov esi, PATCH_RODATA; mov edx, r13d; xor ecx, ecx; call patch_add
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC4; call emit_u8; mov edi, 16; call emit_u8
    jmp .Lce_ret

.Lcc_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call .Lcc_push_u8buf
    mov edi, 0x5A; call emit_u8
    mov edi, 0x5E; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, 0x31; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, HELPER_FS_RAW_IO; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lcc_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lcc_push_u8buf
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x79; call emit_u8; mov edi, 2; call emit_u8
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x5A; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x42; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, 0x5E; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, 0xB9; call emit_u8; mov edi, r15d; call emit_u32
    mov edi, HELPER_FS_RAW_IO; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_ARRAY_BASE; jae .Lpub_arr
    cmp edx, TY_SLICE_BASE; jae .Lpub_slice
    mov edi, ebx; call cg_var_type
    test eax, VMETA_BYREF; jnz 1f
    mov edi, ebx; call cg_get_var_loc; mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp 2f
1:  mov edi, ebx; call cg_load_var_rax
2:  mov edi, 0xFF; call emit_u8; mov edi, 0x30; call emit_u8
    mov edi, 0xFF; call emit_u8; mov edi, 0x70; call emit_u8; mov edi, 8; call emit_u8
    pop r12; pop rbx; ret
.Lpub_arr:
    shr ecx, 16
    mov r12d, ecx
    mov edi, ebx; call cg_get_var_loc; mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    mov edi, 0x50; call emit_u8
    mov edi, 0xB8; call emit_u8; mov edi, r12d; call emit_u32
    mov edi, 0x50; call emit_u8
    pop r12; pop rbx; ret
.Lpub_slice:
    mov edi, ebx; call cg_load_var_rax; mov edi, 0x50; call emit_u8
    lea edi, [ebx + 1]; call cg_load_var_rax; mov edi, 0x50; call emit_u8
    pop r12; pop rbx; ret
.Lcc_os_env:
    mov r14d, HELPER_OS_ENV
.Lcc_fo_1arg_sret:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp  # rsi = &out_slot
    mov edi, r14d; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_fs_write_file:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                     # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax (data)
    mov edi, 0x5F; call emit_u8                     # pop rdi (path)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 2; call cg_emit_lea_rbp  # rdx = &out_slot
    mov edi, HELPER_FS_WRITE_FILE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_fs_exists:
    mov r14d, HELPER_FS_EXISTS
    jmp .Lcc_fo_1arg_plain
.Lcc_os_exit:
    mov r14d, HELPER_OS_EXIT
.Lcc_fo_1arg_plain:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, r14d; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_os_argc:
    mov edi, HELPER_OS_ARGC; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_os_now_ms:
    mov edi, HELPER_OS_NOW_MS; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

# --- Built-in "uefi" module calls (x86_64) ---
.Lcc_uefi_arch:
    lea rdi, [rip + .Lcg_s_x86_64]
    mov esi, 6
    call add_rodata_cstr
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    pop rdx
    mov edi, ebx; mov esi, PATCH_RODATA; xor ecx, ecx; call patch_add
    jmp .Lce_ret

.Lcc_uefi_vendor:
    mov edi, HELPER_UEFI_VENDOR; mov esi, HBIT2_UEFI_VENDOR; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_mem_bytes:
    mov edi, HELPER_UEFI_MEM; mov esi, HBIT2_UEFI_MEM; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_imgh:
    mov edx, UEFI_DATA_IMGH
    jmp .Lcc_uefi_load_data
.Lcc_uefi_systab:
    mov edx, UEFI_DATA_SYSTAB
.Lcc_uefi_load_data:
    push rdx
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    pop rdx
    mov edi, ebx; mov esi, PATCH_DATA; xor ecx, ecx; call patch_add
    jmp .Lce_ret

.Lcc_uefi_spec_maj:
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    # mov eax, dword ptr [rax + 8]; shr eax, 16
    mov edi, 0x8B; call emit_u8; mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0xC1; call emit_u8; mov edi, 0xE8; call emit_u8; mov edi, 0x10; call emit_u8
    jmp .Lce_ret

.Lcc_uefi_spec_min:
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    # mov eax, dword ptr [rax + 8]; and eax, 0xFFFF
    mov edi, 0x8B; call emit_u8; mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0x25; call emit_u8; mov edi, 0xFFFF; call emit_u32
    jmp .Lce_ret

.Lcc_uefi_fw_rev:
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx; mov esi, PATCH_DATA; mov edx, UEFI_DATA_SYSTAB; xor ecx, ecx; call patch_add
    # mov eax, dword ptr [rax + 0x20]
    mov edi, 0x8B; call emit_u8; mov edi, 0x40; call emit_u8; mov edi, 0x20; call emit_u8
    jmp .Lce_ret

.Lcc_uefi_clear:
    mov edi, 0x31; call emit_u8; mov edi, 0xFF; call emit_u8   # xor edi, edi
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_setcolor:
    mov r14d, 1
    jmp .Lcc_uefi_conctl_2arg
.Lcc_uefi_setcursor:
    mov r14d, 2
.Lcc_uefi_conctl_2arg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push rax (arg0)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8 # mov rdx, rax
    mov edi, 0x5E; call emit_u8                                # pop rsi
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32  # mov edi, op
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_en_cursor:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax
    mov edi, 0xBF; call emit_u8; mov edi, 3; call emit_u32     # mov edi, 3
    mov edi, HELPER_UEFI_CONCTL; mov esi, HBIT2_UEFI_CONCTL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_read_key:
    mov edi, 0x31; call emit_u8; mov edi, 0xFF; call emit_u8   # xor edi, edi
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_wait_key:
    mov edi, 0xBF; call emit_u8; mov edi, 1; call emit_u32     # mov edi, 1
    mov edi, HELPER_UEFI_KEY; mov esi, HBIT2_UEFI_KEY; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, HELPER_UEFI_STALL; mov esi, HBIT2_UEFI_STALL; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_reboot:
    mov edi, 0x31; call emit_u8; mov edi, 0xFF; call emit_u8   # xor edi, edi (EfiResetCold)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_shutdown:
    mov edi, 0xBF; call emit_u8; mov edi, 2; call emit_u32     # mov edi, 2 (EfiResetShutdown)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_fexists:
    mov r14d, 0
    jmp .Lcc_uefi_fs_1arg
.Lcc_uefi_fsize:
    mov r14d, 1
.Lcc_uefi_fs_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, 0xBA; call emit_u8; mov edi, r14d; call emit_u32                             # mov edx, op
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_readfile:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp                                        # rsi = &out_opt
    mov edi, 0xBA; call emit_u8; mov edi, 2; call emit_u32                                # mov edx, 2
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_cmdline:
    mov edi, 0xBA; call emit_u8; mov edi, 3; call emit_u32                                # mov edx, 3
    mov edi, HELPER_UEFI_FS; mov esi, HBIT2_UEFI_FS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_bootimg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push rax (path)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax (cmdline)
    mov edi, 0x5F; call emit_u8                                # pop rdi (path)
    mov edi, HELPER_UEFI_BOOT; mov esi, HBIT2_UEFI_BOOT; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_q:
    mov r14d, ebx
    sub r14d, BUILTIN_UEFI_GOP_W                               # op = 0..5
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32  # mov edi, op
    mov edi, HELPER_UEFI_GOP; mov esi, HBIT2_UEFI_GOP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_gop_rect:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push x
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push y
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push w
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push h
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x49; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC0; call emit_u8 # mov r8, rax (rgb)
    mov edi, 0x59; call emit_u8                                # pop rcx (h)
    mov edi, 0x5A; call emit_u8                                # pop rdx (w)
    mov edi, 0x5E; call emit_u8                                # pop rsi (y)
    mov edi, 0x5F; call emit_u8                                # pop rdi (x)
    mov edi, HELPER_UEFI_BLT; mov esi, HBIT2_UEFI_BLT; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_alloc_pg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8                               # xor edx, edx (op=0)
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_free_pg:
    mov r14d, 1
    jmp .Lcc_uefi_sys_2arg
.Lcc_uefi_loc_proto:
    mov r14d, 3
.Lcc_uefi_sys_2arg:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                # push arg0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax (arg1)
    mov edi, 0x5F; call emit_u8                                # pop rdi (arg0)
    mov edi, 0xBA; call emit_u8; mov edi, r14d; call emit_u32  # mov edx, op
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_exit_bs:
    mov edi, 0xBA; call emit_u8; mov edi, 2; call emit_u32     # mov edx, 2
    mov edi, HELPER_UEFI_SYS; mov esi, HBIT2_UEFI_SYS; call emit_call_helper2
    jmp .Lce_ret

.Lcc_uefi_time_q:
    mov r14d, ebx
    sub r14d, BUILTIN_UEFI_TIME_Y                              # field = 0..5
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32  # mov edi, field
    mov edi, HELPER_UEFI_TIME; mov esi, HBIT2_UEFI_TIME; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_mkdir:
    mov r14d, 0; jmp .Lcc_fs_path_1arg
.Lcc_fs_rmdir:
    mov r14d, 1; jmp .Lcc_fs_path_1arg
.Lcc_os_chdir:
    mov r14d, 3
.Lcc_fs_path_1arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 2; call cg_emit_lea_rbp                                        # rdx = &out_res
    mov edi, 0xB9; call emit_u8; mov edi, r14d; call emit_u32                             # mov ecx, op
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_rename:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8                                                           # push from
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, to
    mov edi, 0x5F; call emit_u8                                                           # pop rdi (from)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 2; call cg_emit_lea_rbp                                        # rdx = &out_res
    mov edi, 0xB9; call emit_u8; mov edi, 2; call emit_u32                                # mov ecx, 2
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_is_dir:
    mov r14d, 0; jmp .Lcc_fs_stat_bool
.Lcc_fs_is_file:
    mov r14d, 1
.Lcc_fs_stat_bool:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, path
    mov edi, 0xBA; call emit_u8; mov edi, r14d; call emit_u32                             # mov edx, op
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_file_size:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, path
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp                                        # rsi = &out_res
    mov edi, 0xBA; call emit_u8; mov edi, 2; call emit_u32                                # mov edx, 2
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_list_dir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, path
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp                                        # rsi = &out_vec
    mov edi, HELPER_FS_LIST_DIR; mov esi, HBIT2_FS_LIST_DIR; call emit_call_helper2
    jmp .Lce_ret

.Lcc_abs:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 1f
    mov edi, 0xF0BA0F48; call emit_u32
    mov edi, 63; call emit_u8              # btr rax, 63
    jmp .Lce_ret
1:  mov edi, 0x25; call emit_u8
    mov edi, 0x7FFFFFFF; call emit_u32     # and eax, 0x7fffffff
    jmp .Lce_ret
.Lcc_sqrt:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x6E0F4866; call emit_u32
    mov edi, 0xC0; call emit_u8             # movq xmm0, rax
    mov edi, 0xC0510FF2                     # sqrtsd xmm0, xmm0
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    inc edi                                 # sqrtss xmm0, xmm0
1:  call emit_u32
    mov edi, 0x7E0F4866; call emit_u32
    mov edi, 0xC0; call emit_u8             # movq rax, xmm0
    jmp .Lce_ret

.Lcc_os_pid:
    mov edi, 0x31; call emit_u8; mov edi, 0xF6; call emit_u8                              # xor esi, esi (op=0)
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, ms
    mov edi, 0xBE; call emit_u8; mov edi, 1; call emit_u32                                # mov esi, 1
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_cwd:
    mov edi, 0xBE; call emit_u8; mov edi, 2; call emit_u32                                # mov esi, 2
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, cmd
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8                              # xor edx, edx (op=0)
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_exec_out:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, cmd
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp                                        # rsi = &out_res
    mov edi, 0xBA; call emit_u8; mov edi, 1; call emit_u32                                # mov edx, 1
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call emit_call_helper2
    jmp .Lce_ret

# addrOf(lvalue): ptr (x86_64)
.Lcc_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    cmp eax, NODE_FIELD; je .Lcc_ao_field
    cmp eax, NODE_INDEX; je .Lcc_ao_index
    # NODE_IDENT: if byref param or slice -> load ptr; else lea rax, [rbp + slot]
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    push rdi
    call cg_var_type
    pop rdi
    test eax, VMETA_BYREF
    jnz .Lcc_ao_load
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jb .Lcc_ao_lea
    cmp ecx, TY_ARRAY_BASE; jb .Lcc_ao_load
.Lcc_ao_lea:
    call cg_get_var_loc
    mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp .Lce_ret
.Lcc_ao_load:
    call cg_load_var_rax
    jmp .Lce_ret
.Lcc_ao_field:
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_emit_expr
    mov eax, dword ptr [r13 + NODE_OFF_EXTRA]
    test eax, eax; jz .Lce_ret
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x05; call emit_u8
    pop rdi; call emit_u32
    jmp .Lce_ret
.Lcc_ao_index:
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_emit_expr                       # rax = index
    mov ecx, dword ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_STR; je 1f
    and ecx, 15
    lea rdx, [rip + g_ty_size]
    movzx ecx, byte ptr [rdx + rcx]
    cmp ecx, 2; je .Lcc_aoi_s1
    cmp ecx, 4; je .Lcc_aoi_s2
    cmp ecx, 8; jne 1f
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xE0; call emit_u8; mov edi, 3; call emit_u8
    jmp 1f
.Lcc_aoi_s2:
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xE0; call emit_u8; mov edi, 2; call emit_u8
    jmp 1f
.Lcc_aoi_s1:
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xE0; call emit_u8; mov edi, 1; call emit_u8
1:  mov edi, 0x50; call emit_u8             # push scaled index
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    movzx ecx, byte ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_VEC_BASE + 1; jb .Lcc_aoi_ld
    cmp ecx, TY_SLICE_BASE; jb .Lcc_aoi_vec
    cmp ecx, TY_ARRAY_BASE; jb .Lcc_aoi_ld
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lcc_aoi_ld
    call cg_get_var_loc
    mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp 2f
.Lcc_aoi_vec:
    call cg_emit_vec_ptr_rsi
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x06; call emit_u8 # mov rax, [rsi]
    jmp 2f
.Lcc_aoi_ld:
    call cg_load_var_rax
2:  mov edi, 0x59; call emit_u8             # pop rcx
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xC8; call emit_u8 # add rax, rcx
    jmp .Lce_ret

# fnPtr(func): ptr -> lea rax, [rip + PATCH_CALL_FN(fn_idx)]
.Lcc_fn_ptr:
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    xor ecx, ecx
    call patch_add
    jmp .Lce_ret

# x86 bare-metal port I/O: inb(port: u16): u8 -> mov edx, eax; xor eax, eax; in al, dx
.Lcc_inb:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0xEC; call emit_u8
    jmp .Lce_ret

# x86 bare-metal port I/O: outb(port: u16, val: u8): void -> out dx, al
.Lcc_outb:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push port
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr                       # al = val
    mov edi, 0x5A; call emit_u8             # pop rdx (dx = port)
    mov edi, 0xEE; call emit_u8             # out dx, al
    jmp .Lce_ret

# Inline assembly: asm("cli; hlt") / asm(".byte 0x90") on x86_64
.Lcc_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]   # str ptr
    mov r15, qword ptr [r13 + NODE_OFF_B]   # str len
    xor ebx, ebx                            # pos
.Lca_loop:
    cmp rbx, r15; jae .Lce_ret
    # Skip whitespace and separators (';', '\n', '\r', ' ', '\t')
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 32; je 1f; cmp eax, 9; je 1f; cmp eax, 59; je 1f; cmp eax, 10; je 1f; cmp eax, 13; jne 2f
1:  inc rbx; jmp .Lca_loop
2:  mov r8, rbx                             # item start
3:  cmp rbx, r15; jae 4f
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 59; je 4f; cmp eax, 10; je 4f; cmp eax, 13; je 4f
    inc rbx; jmp 3b
4:  mov r9, rbx                             # item end (trim trailing spaces/tabs)
5:  cmp r9, r8; jbe .Lca_loop
    movzx eax, byte ptr [r14 + r9 - 1]
    cmp eax, 32; je 6f; cmp eax, 9; jne 7f
6:  dec r9; jmp 5b
7:  lea rdi, [r14 + r8]
    mov rsi, r9; sub rsi, r8                # slice (rdi, rsi)
    # Check ".byte 0xNN" raw hex byte escape
    cmp rsi, 6; jb .Lca_tab_scan
    push rdi; push rsi
    mov esi, 6; lea rdx, [rip + .Lasm_dotbyte]; call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax; jz .Lca_tab_scan
    add rdi, 6; sub rsi, 6
    # Skip spaces
8:  test rsi, rsi; jz .Lca_bad
    cmp byte ptr [rdi], 32; jne 9f
    inc rdi; dec rsi; jmp 8b
9:  xor ecx, ecx
    cmp rsi, 2; jb 92f
    cmp byte ptr [rdi], 48; jne 92f
    cmp byte ptr [rdi + 1], 120; je 90f     # '0x'
    cmp byte ptr [rdi + 1], 88; jne 92f     # '0X'
90: add rdi, 2; sub rsi, 2
    test rsi, rsi; jz .Lca_bad
91: test rsi, rsi; jz 93f
    movzx eax, byte ptr [rdi]
    shl ecx, 4
    cmp eax, 48; jb .Lca_bad
    cmp eax, 57; jbe 910f
    cmp eax, 65; jb .Lca_bad
    cmp eax, 70; jbe 911f
    cmp eax, 97; jb .Lca_bad
    cmp eax, 102; ja .Lca_bad
    sub eax, 87; jmp 912f
911:sub eax, 55; jmp 912f
910:sub eax, 48
912:or ecx, eax
    inc rdi; dec rsi; jmp 91b
92: # Decimal byte
    test rsi, rsi; jz 93f
    movzx eax, byte ptr [rdi]
    cmp eax, 48; jb .Lca_bad; cmp eax, 57; ja .Lca_bad
    sub eax, 48; imul ecx, ecx, 10; add ecx, eax
    inc rdi; dec rsi; jmp 92b
93: mov edi, ecx; call emit_u8
    jmp .Lca_loop
.Lca_tab_scan:
    push rdi; push rsi
    lea r13, [rip + .Lasm_x64_tab]
.Lca_tloop:
    mov rdx, qword ptr [r13]
    test rdx, rdx; jz .Lca_tmiss
    mov rdi, qword ptr [rsp + 8]
    mov rsi, qword ptr [rsp]
    call slice_eq_cstr
    test eax, eax; jnz .Lca_thit
    add r13, 16; jmp .Lca_tloop
.Lca_thit:
    add rsp, 16
    movzx ecx, byte ptr [r13 + 8]           # byte len
    lea rdi, [r13 + 9]
    mov esi, ecx
    call emit_bytes
    jmp .Lca_loop
.Lca_tmiss:
    add rsp, 16
.Lca_bad:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lcg_asm_err]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    jmp .Lce_ret

.Lce_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Linux sendto flags. MSG_MORE lets the TCP stack coalesce the last
# payload with FIN. Use it only for an entire statement followed by
# close of the same immutable TCP descriptor. In particular, a nested
# send, UDP socket or a keep-alive exchange must still flush normally.
cg_tcp_send_flags:
    mov r8d, 0x4000                         # MSG_NOSIGNAL
    mov rax, qword ptr [rip + cg_list_stmt]
    test rax, rax; jz .Lts_emit
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LET; je 1f
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_EXPR_STMT; jne .Lts_emit
1:  mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp rcx, r12; jne .Lts_emit
    movsxd rax, dword ptr [rax + NODE_OFF_NEXT]
    cmp rax, -1; je .Lts_emit
    cmp rax, qword ptr [rip + cg_sdc_stop_stmt]; je .Lts_emit
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_EXPR_STMT; jne .Lts_emit
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Lts_emit
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_NET_CLOSE; jne .Lts_emit
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lts_emit
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lts_emit
    mov edx, dword ptr [rcx + NODE_OFF_SYM]
    cmp edx, dword ptr [rax + NODE_OFF_SYM]; jne .Lts_emit
    cmp edx, CG_MAX_VARS; jae .Lts_emit
    lea rcx, [rip + cg_var_addr]
    cmp byte ptr [rcx + rdx], 0; jne .Lts_emit
    lea rcx, [rip + cg_var_init]
    mov rax, qword ptr [rcx + rdx * 8]
    test rax, rax; jz .Lts_emit
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Lts_emit
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_NET_TCP_ACCEPT; je 2f
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_NET_TCP_CONNECT; jne .Lts_emit
2:  or r8d, 0x8000                          # MSG_MORE
.Lts_emit:
    mov edi, 0x41; call emit_u8             # mov r10d, imm32
    mov edi, 0xBA; call emit_u8
    mov edi, r8d; jmp emit_u32

# cg_net_arg_reg(rdi=node) -> nonnegative callee-saved register ID or -1.
# Set SF for the caller. Spills and indirect variables use normal evaluation.
cg_net_arg_reg:
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT
    jne 1f
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    cmp edi, CG_MAX_VARS; jae 1f
    call cg_var_type
    test eax, VMETA_BYREF; jnz 1f
    call cg_get_var_loc
    cmp eax, 4
    jl 1f
    test eax, eax
    ret
1:  mov eax, -1
    test eax, eax
    ret

# cg_patch_darwin_sys(rdi=code_off of `mov eax, imm32`, esi=darwin_sysnum)
cg_patch_darwin_sys:
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    jne 1f
    mov rax, qword ptr [rip + g_code_buf]
    mov dword ptr [rax + rdi + 1], esi
1:  ret

# Position-Independent Runtime Helper Templates
.Lrt_exit0_start:
    xor edi, edi
.Lrt_exit0_sys:
    mov eax, 231
    syscall
.Lrt_exit0_end:

.Lrt_exit_rax_start:
    mov rdi, rax
.Lrt_exit_rax_sys:
    mov eax, 231
    syscall
.Lrt_exit_rax_end:

.Lrt_print_cstr_start:
    mov rsi, rdi
    xor edx, edx
1:
    cmp byte ptr [rsi + rdx], 0
    je 2f
    inc rdx
    jmp 1b
2:
.Lrt_print_cstr_sys:
    mov eax, 1
    mov edi, 1
    syscall
    ret
.Lrt_print_cstr_end:

.Lrt_print_nl_start:
    push 10
    mov rsi, rsp
.Lrt_print_nl_sys:
    mov eax, 1
    mov edi, 1
    mov edx, 1
    syscall
    pop rax
    ret
.Lrt_print_nl_end:

.Lrt_print_i64_start:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov rax, rdi
    lea rcx, [rbp - 1]
    xor r8d, r8d
    test rax, rax
    jns 1f
    mov r8d, 1
    neg rax
1:
    test rax, rax
    jnz 2f
    mov byte ptr [rcx], '0'
    dec rcx
    jmp 3f
2:
    xor edx, edx
    mov r9, 10
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 2b
3:
    test r8d, r8d
    jz 4f
    mov byte ptr [rcx], '-'
    dec rcx
4:
    inc rcx
    lea rdx, [rbp]
    sub rdx, rcx
    mov rsi, rcx
.Lrt_print_i64_sys:
    mov eax, 1
    mov edi, 1
    syscall
    leave
    ret
.Lrt_print_i64_end:

.Lrt_mem_read_start:
    mov rax, qword ptr [rdi]
    ret
.Lrt_mem_read_end:

.Lrt_mem_write_start:
    mov qword ptr [rdi], rsi
    ret
.Lrt_mem_write_end:

.Lrt_print_bool_start:
    lea rsi, [rip + 1f]
    mov edx, 4
    test rdi, rdi
    jnz 2f
    lea rsi, [rip + 3f]
    mov edx, 5
2:
.Lrt_print_bool_sys:
    mov eax, 1
    mov edi, 1
    syscall
    ret
1:  .ascii "true"
3:  .ascii "false"
.Lrt_print_bool_end:

.Lrt_print_u64_start:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov rax, rdi
    lea rcx, [rbp - 1]
    mov r9d, 10
1:
    xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 1b
    inc rcx
    lea rdx, [rbp]
    sub rdx, rcx
    mov rsi, rcx
.Lrt_print_u64_sys:
    mov eax, 1
    mov edi, 1
    syscall
    leave
    ret
.Lrt_print_u64_end:

# __rt_print_f64(rdi = IEEE-754 f64 bits): formats decimal/scientific float to stdout
.Lrt_print_f64_start:
    push rbp
    mov rbp, rsp
    sub rsp, 80
    push rbx
    push r12
    push r13
    push r14
    lea r12, [rbp - 64]
    mov rax, rdi
    mov rcx, rax
    shr rcx, 52
    and ecx, 0x7FF
    cmp ecx, 0x7FF
    jne .Lpf_finite
    mov rdx, rax
    shl rdx, 12
    test rdx, rdx
    jz .Lpf_inf
    mov dword ptr [r12], 0x004E614E
    add r12, 3
    jmp .Lpf_write
.Lpf_inf:
    test rax, rax
    jns 1f
    mov byte ptr [r12], '-'
    inc r12
1:  mov dword ptr [r12], 0x69666E49
    mov dword ptr [r12 + 4], 0x7974696E
    add r12, 8
    jmp .Lpf_write
.Lpf_finite:
    mov rcx, rax
    shl rcx, 1
    jz .Lpf_zero
    test rax, rax
    jns 2f
    mov byte ptr [r12], '-'
    inc r12
    btr rax, 63
2:  movq xmm0, rax
    xor r13d, r13d
    xor r14d, r14d
    mov rax, 0x430C6BF526340000
    movq xmm1, rax
    ucomisd xmm0, xmm1
    jae .Lpf_sci
    mov rax, 0x3F1A36E2EB1C432D
    movq xmm1, rax
    ucomisd xmm0, xmm1
    jae .Lpf_fixed
.Lpf_sci:
    mov r14d, 1
    mov rax, 0x4024000000000000
    movq xmm1, rax
    mov rax, 0x3FF0000000000000
    movq xmm2, rax
    mov rax, 0x4202A05F20000000
    movq xmm3, rax
    mov rax, 0x3DDB7CDFD9D7BDBB
    movq xmm4, rax
.Lpf_sd10:
    ucomisd xmm0, xmm3
    jb .Lpf_sd1
    divsd xmm0, xmm3
    add r13d, 10
    jmp .Lpf_sd10
.Lpf_sd1:
    ucomisd xmm0, xmm1
    jb .Lpf_su10
    divsd xmm0, xmm1
    inc r13d
    jmp .Lpf_sd1
.Lpf_su10:
    ucomisd xmm0, xmm4
    jae .Lpf_su1
    mulsd xmm0, xmm3
    sub r13d, 10
    jmp .Lpf_su10
.Lpf_su1:
    ucomisd xmm0, xmm2
    jae .Lpf_fixed
    mulsd xmm0, xmm1
    dec r13d
    jmp .Lpf_su1
.Lpf_fixed:
    cvttsd2si rbx, xmm0
    cvtsi2sd xmm1, rbx
    subsd xmm0, xmm1
    mov rax, 0x412E848000000000
    movq xmm1, rax
    mulsd xmm0, xmm1
    mov rax, 0x3FE0000000000000
    movq xmm1, rax
    addsd xmm0, xmm1
    cvttsd2si rax, xmm0
    cmp rax, 1000000
    jb 3f
    sub rax, 1000000
    inc rbx
    test r14d, r14d
    jz 3f
    cmp rbx, 10
    jb 3f
    mov ebx, 1
    xor eax, eax
    inc r13d
3:  push rax
    mov rax, rbx
    lea rcx, [rbp - 65]
    mov r9d, 10
4:  xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 4b
    inc rcx
5:  lea rdx, [rbp - 64]
    cmp rcx, rdx
    jae 6f
    mov al, byte ptr [rcx]
    mov byte ptr [r12], al
    inc rcx
    inc r12
    jmp 5b
6:  pop rax
    test rax, rax
    jz .Lpf_after_frac
    mov byte ptr [r12], '.'
    inc r12
    lea rcx, [r12 + 5]
    mov r8d, 6
    mov r9d, 10
7:  xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    dec r8d
    jnz 7b
    add r12, 6
8:  cmp byte ptr [r12 - 1], '0'
    jne .Lpf_after_frac
    dec r12
    jmp 8b
.Lpf_after_frac:
    test r14d, r14d
    jz .Lpf_write
    mov byte ptr [r12], 'e'
    inc r12
    mov byte ptr [r12], '+'
    test r13d, r13d
    jns 9f
    mov byte ptr [r12], '-'
    neg r13d
9:  inc r12
    mov eax, r13d
    cmp eax, 10
    jae 10f
    mov byte ptr [r12], '0'
    inc r12
10: lea rcx, [rbp - 65]
    mov r9d, 10
11: xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 11b
    inc rcx
12: lea rdx, [rbp - 64]
    cmp rcx, rdx
    jae .Lpf_write
    mov al, byte ptr [rcx]
    mov byte ptr [r12], al
    inc rcx
    inc r12
    jmp 12b
.Lpf_zero:
    mov byte ptr [r12], '0'
    inc r12
.Lpf_write:
    lea rsi, [rbp - 64]
    mov rdx, r12
    sub rdx, rsi
.Lrt_print_f64_sys:
    mov eax, 1
    mov edi, 1
    syscall
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
.Lrt_print_f64_end:

# __rt_trap(edi = packed trap code, rdx = index, rcx = length, r8 = function name)
# Prints "error: <what> at <file>:<line>:<col>" to stderr and exits all threads with code 101.
# With TRAP_REL_FLAG (--release): "error: <what> in function '<name>' (defined at <file>:<line>)".
.Lrt_trap_start:
    and rsp, -16
    sub rsp, 0x1100                 # the message is built here and written at once
    mov r12d, edi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov rdi, rsp
    lea rsi, [rip + .Ltr_s_err]
    call .Ltr_cat                   # rsi now points at the first kind name
    mov ecx, r12d
    shr ecx, TRAP_KIND_SHIFT
    jz 2f
1:  lodsb
    test al, al
    jnz 1b
    loop 1b
2:  call .Ltr_cat
    mov eax, r12d
    shr eax, TRAP_KIND_SHIFT
    cmp eax, TRAP_INDEX - 1
    jne 3f
    lea rsi, [rip + .Ltr_s_ix1]
    call .Ltr_cat
    mov rax, r14
    call .Ltr_num
    call .Ltr_cat
    mov rax, r15
    call .Ltr_num
    call .Ltr_cat
3:  lea rsi, [rip + .Ltr_s_at]
    test r12d, TRAP_REL_FLAG
    jz 4f
    lea rsi, [rip + .Ltr_s_fn]
    call .Ltr_cat
    mov rsi, rbx
    call .Ltr_cat
    lea rsi, [rip + .Ltr_s_def]
4:  call .Ltr_cat
.Ltr_path:
    lea rsi, [rip + .Ltr_path]      # patched to the source path string in rodata
    call .Ltr_cat
    mov al, ':'
    stosb
    mov eax, r12d
    shr eax, 12
    and eax, TRAP_LINE_MAX
    call .Ltr_num
    mov al, ')'
    test r12d, TRAP_REL_FLAG
    jnz 5f
    mov al, ':'
    stosb
    mov eax, r12d
    and eax, 4095
    call .Ltr_num
    jmp 6f
5:  stosb
6:  mov al, 10
    stosb
    mov rdx, rdi
    mov rsi, rsp
    sub rdx, rsi
    mov edi, 2
.Lrt_trap_sys_w:
    mov eax, 1
    syscall
    mov edi, 101
.Lrt_trap_sys_e:
    mov eax, 231                    # exit_group: stop every thread
    syscall
.Ltr_cat:                           # append the string at rsi; rsi ends past its NUL
    lodsb
    test al, al
    jz 9f
    stosb
    jmp .Ltr_cat
.Ltr_num:                           # append rax as a signed decimal number
    test rax, rax
    jns 7f
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax
7:  xor ecx, ecx
    mov r8d, 10
8:  xor edx, edx
    div r8
    push rdx
    inc ecx
    test rax, rax
    jnz 8b
1:  pop rax
    add al, '0'
    stosb
    loop 1b
9:  ret
.Ltr_s_err:   .asciz "error: "
              .asciz "integer overflow"
              .asciz "index out of bounds"
              .asciz "division by zero"
              .asciz "shift amount out of range"
.Ltr_s_ix1:   .asciz " (index "
              .asciz ", length "
              .asciz ")"
.Ltr_s_at:    .asciz " at "
.Ltr_s_fn:    .asciz " in function '"
.Ltr_s_def:   .asciz "' (defined at "
.Lrt_trap_end:

# Position-independent hosted panic helper: rdi = msg cstr -> stderr + exit 101
.Lrt_panic_start:
    sub rsp, 520
    mov r10, rdi
    mov rdi, rsp
    lea rsi, [rip + .Lrp_pfx]
1:  lodsb
    test al, al
    jz 2f
    stosb
    jmp 1b
2:  mov rsi, r10
    lea r9, [rsp + 500]
3:  lodsb
    test al, al
    jz 4f
    cmp rdi, r9
    jae 4f
    stosb
    jmp 3b
4:  mov byte ptr [rdi], 10
    inc rdi
    mov rdx, rdi
    sub rdx, rsp
    mov rsi, rsp
    mov edi, 2
.Lrt_panic_sys_w:
    mov eax, 1
    syscall
    mov edi, 101
.Lrt_panic_sys_e:
    mov eax, 231                    # exit_group: stop every thread
    syscall
.Lrp_pfx: .asciz "error: panic: "
.Lrt_panic_end:

.Lrt_uefi_panic_start:
    sub rsp, 520
    mov r10, rdi
    mov rdi, rsp
    lea rsi, [rip + .Lupn_pfx]
1:  lodsb
    test al, al
    jz 2f
    stosb
    jmp 1b
2:  mov rsi, r10
    lea r9, [rsp + 500]
3:  lodsb
    test al, al
    jz 4f
    cmp rdi, r9
    jae 4f
    stosb
    jmp 3b
4:  mov byte ptr [rdi], 10
    inc rdi
    mov rdx, rdi
    mov rsi, rsp
    sub rdx, rsi
    .byte 0xE8; .long 0
.Lupn_p_write:
    mov rsp, qword ptr [rip + .Lupn_p_rsp]
.Lupn_p_rsp:
    mov rax, 0x8000000000000015
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rsi
    pop rdi
    pop rbp
    pop rbx
    ret
.Lupn_pfx: .asciz "error: panic: "
.Lrt_uefi_panic_end:

# Position-Independent UEFI x86_64 Runtime Helper Templates (MS x64 ABI -> Luma SysV)
.Lrt_uefi_entry_start:
    push rbx
    push rbp
    push rdi
    push rsi
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8                      # 8 pushes + 8 bytes -> rsp % 16 == 0 before `call main`
    mov qword ptr [rip + .Lue_p_imgh], rcx
.Lue_p_imgh:
    mov qword ptr [rip + .Lue_p_systab], rdx
.Lue_p_systab:
    mov rax, qword ptr [rdx + 0x40] # SystemTable->ConOut
    mov qword ptr [rip + .Lue_p_conout], rax
.Lue_p_conout:
    mov qword ptr [rip + .Lue_p_rsp], rsp
.Lue_p_rsp:
.Lrt_uefi_entry_end:

.Lrt_uefi_exit_start:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rsi
    pop rdi
    pop rbp
    pop rbx
    ret
.Lrt_uefi_exit_end:

# __rt_uefi_write(rsi = UTF-8 ptr, rdx = byte len) -> writes to ConOut->OutputString as UTF-16LE
# Expands bare `\n` to `\r\n`, handles 1/2/3-byte UTF-8, preserves all SysV callee-saved regs.
.Lrt_uefi_write_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    and rsp, -16
    sub rsp, 288                    # [rsp+0..31] MS x64 shadow space, [rsp+32..287] CHAR16[128]
    mov r12, rsi
    lea r13, [rsi + rdx]
    xor r14d, r14d
    mov rbx, qword ptr [rip + .Luw_p_conout]
.Luw_p_conout:
    test rbx, rbx
    jz .Luw_done
.Luw_chunk:
    cmp r12, r13
    jae .Luw_done
    lea rdi, [rsp + 32]
    lea rcx, [rsp + 280]            # stop with room for \r\n + NUL
.Luw_fill:
    cmp r12, r13
    jae .Luw_flush
    cmp rdi, rcx
    jae .Luw_flush
    movzx eax, byte ptr [r12]
    inc r12
    cmp al, 10                      # '\n'
    jne .Luw_not_nl
    cmp r14b, 13                    # already preceded by '\r'?
    je .Luw_emit_lf
    mov word ptr [rdi], 13
    add rdi, 2
.Luw_emit_lf:
    mov word ptr [rdi], 10
    add rdi, 2
    mov r14d, 10
    jmp .Luw_fill
.Luw_not_nl:
    mov r14d, eax
    test al, 0x80
    jz .Luw_store
    # 2-byte UTF-8: 110xxxxx 10xxxxxx
    mov r8d, eax
    and r8d, 0xE0
    cmp r8d, 0xC0
    jne .Luw_chk_utf3
    cmp r12, r13
    jae .Luw_qmark
    and eax, 0x1F
    shl eax, 6
    movzx r8d, byte ptr [r12]
    inc r12
    and r8d, 0x3F
    or eax, r8d
    jmp .Luw_store
.Luw_chk_utf3:
    # 3-byte UTF-8: 1110xxxx 10xxxxxx 10xxxxxx
    mov r8d, eax
    and r8d, 0xF0
    cmp r8d, 0xE0
    jne .Luw_chk_utf4
    lea r9, [r12 + 1]
    cmp r9, r13
    jae .Luw_qmark
    and eax, 0x0F
    shl eax, 12
    movzx r8d, byte ptr [r12]
    and r8d, 0x3F
    shl r8d, 6
    or eax, r8d
    movzx r8d, byte ptr [r12 + 1]
    and r8d, 0x3F
    or eax, r8d
    add r12, 2
    jmp .Luw_store
.Luw_chk_utf4:
    # Skip continuation bytes of 4-byte UTF-8 and emit '?'
    and eax, 0xF8
    cmp eax, 0xF0
    jne .Luw_qmark
    lea r9, [r12 + 3]
    cmp r9, r13
    ja .Luw_qmark
    mov r12, r9
.Luw_qmark:
    mov eax, '?'
.Luw_store:
    mov word ptr [rdi], ax
    add rdi, 2
    jmp .Luw_fill
.Luw_flush:
    mov word ptr [rdi], 0
    mov rcx, rbx                    # arg1: ConOut (This)
    lea rdx, [rsp + 32]             # arg2: CHAR16 *String
    call qword ptr [rbx + 8]        # ConOut->OutputString(ConOut, buf)
    jmp .Luw_chunk
.Luw_done:
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_uefi_write_end:

# __rt_uefi_vendor() -> rax = pointer to NUL-terminated UTF-8 FirmwareVendor string in .data
.Lrt_uefi_vendor_start:
    lea rax, [rip + .Luv_p_buf]
.Luv_p_buf:
    mov rcx, qword ptr [rip + .Luv_p_systab]
.Luv_p_systab:
    mov rdi, rax
    mov byte ptr [rdi], 0
    test rcx, rcx
    jz .Luv_done
    mov rsi, qword ptr [rcx + 0x18] # SystemTable->FirmwareVendor (CHAR16*)
    test rsi, rsi
    jz .Luv_done
    lea rdx, [rax + 124]
.Luv_loop:
    movzx ecx, word ptr [rsi]
    test ecx, ecx
    jz .Luv_end
    cmp rdi, rdx
    jae .Luv_end
    add rsi, 2
    cmp ecx, 0x80
    jae .Luv_u2
    mov byte ptr [rdi], cl
    inc rdi
    jmp .Luv_loop
.Luv_u2:
    cmp ecx, 0x800
    jae .Luv_u3
    mov r8d, ecx
    shr r8d, 6
    or r8d, 0xC0
    mov byte ptr [rdi], r8b
    and ecx, 0x3F
    or ecx, 0x80
    mov byte ptr [rdi + 1], cl
    add rdi, 2
    jmp .Luv_loop
.Luv_u3:
    mov r8d, ecx
    shr r8d, 12
    or r8d, 0xE0
    mov byte ptr [rdi], r8b
    mov r8d, ecx
    shr r8d, 6
    and r8d, 0x3F
    or r8d, 0x80
    mov byte ptr [rdi + 1], r8b
    and ecx, 0x3F
    or ecx, 0x80
    mov byte ptr [rdi + 2], cl
    add rdi, 3
    jmp .Luv_loop
.Luv_end:
    mov byte ptr [rdi], 0
.Luv_done:
    ret
.Lrt_uefi_vendor_end:

# __rt_uefi_mem_bytes() -> rax = total usable physical RAM in bytes via BootServices->GetMemoryMap
.Lrt_uefi_mem_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    and rsp, -16
    sub rsp, 96                     # [rsp+0..31] shadow, [rsp+32] arg5, [rsp+48..87] locals
    xor r13d, r13d                  # totalPages = 0
    mov rax, qword ptr [rip + .Lum_p_systab]
.Lum_p_systab:
    test rax, rax
    jz .Lum_done
    mov rbx, qword ptr [rax + 0x60] # SystemTable->BootServices
    test rbx, rbx
    jz .Lum_done
    mov qword ptr [rsp + 48], 0     # mapSize
    mov qword ptr [rsp + 64], 0     # descSize
    mov qword ptr [rsp + 80], 0     # buf
    lea rcx, [rsp + 48]
    xor edx, edx
    lea r8,  [rsp + 56]
    lea r9,  [rsp + 64]
    lea rax, [rsp + 72]
    mov qword ptr [rsp + 32], rax
    call qword ptr [rbx + 0x38]     # BootServices->GetMemoryMap
    mov rdx, qword ptr [rsp + 48]
    test rdx, rdx
    jz .Lum_done
    add rdx, 4096
    mov qword ptr [rsp + 48], rdx
    mov ecx, 2                      # EfiLoaderData
    lea r8,  [rsp + 80]
    call qword ptr [rbx + 0x40]     # BootServices->AllocatePool
    test rax, rax
    jnz .Lum_done
    mov r12, qword ptr [rsp + 80]
    test r12, r12
    jz .Lum_done
    lea rcx, [rsp + 48]
    mov rdx, r12
    lea r8,  [rsp + 56]
    lea r9,  [rsp + 64]
    lea rax, [rsp + 72]
    mov qword ptr [rsp + 32], rax
    call qword ptr [rbx + 0x38]     # BootServices->GetMemoryMap
    test rax, rax
    jnz .Lum_free
    mov rcx, qword ptr [rsp + 48]   # mapSize
    mov r8,  qword ptr [rsp + 64]   # descSize
    test r8, r8
    jz .Lum_free
    xor edx, edx                    # off = 0
.Lum_loop:
    cmp rdx, rcx
    jae .Lum_free
    mov eax, dword ptr [r12 + rdx]  # Type
    cmp eax, 1
    jb .Lum_next
    cmp eax, 10
    ja .Lum_next
    cmp eax, 8
    je .Lum_next
    add r13, qword ptr [r12 + rdx + 0x18] # NumberOfPages
.Lum_next:
    add rdx, r8
    jmp .Lum_loop
.Lum_free:
    mov rcx, r12
    call qword ptr [rbx + 0x48]     # BootServices->FreePool
.Lum_done:
    mov rax, r13
    shl rax, 12
    lea rsp, [rbp - 24]
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_uefi_mem_end:

# __rt_uefi_conctl(edi=op, rsi=a1, rdx=a2): 0=ClearScreen, 1=SetAttribute, 2=SetCursorPosition, 3=EnableCursor
.Lrt_uefi_conctl_start:
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    mov rcx, qword ptr [rip + .Lucc_p_conout]
.Lucc_p_conout:
    test rcx, rcx
    jz .Lucc_done
    test edi, edi
    jnz 1f
    call qword ptr [rcx + 0x30]             # ConOut->ClearScreen(ConOut)
    jmp .Lucc_done
1:  cmp edi, 1
    jne 2f
    and esi, 15
    and edx, 7
    shl edx, 4
    or edx, esi
    call qword ptr [rcx + 0x28]             # ConOut->SetAttribute(ConOut, attr)
    jmp .Lucc_done
2:  cmp edi, 2
    jne 3f
    mov r8, rdx                             # row
    mov rdx, rsi                            # col
    call qword ptr [rcx + 0x38]             # ConOut->SetCursorPosition(ConOut, col, row)
    jmp .Lucc_done
3:  xor edx, edx
    test rsi, rsi
    setnz dl
    call qword ptr [rcx + 0x40]             # ConOut->EnableCursor(ConOut, visible)
.Lucc_done:
    mov rsp, rbp
    pop rbp
    ret
.Lrt_uefi_conctl_end:

# __rt_uefi_key(edi=blocking 0/1) -> rax = UnicodeChar or (ScanCode << 16) or -1
.Lrt_uefi_key_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    and rsp, -16
    sub rsp, 64                             # [rsp+0..31] shadow, [rsp+32] key, [rsp+40] ev, [rsp+48] idx
    mov r13d, edi
    mov rax, qword ptr [rip + .Luk_p_systab]
.Luk_p_systab:
    test rax, rax
    jz .Luk_none
    mov rbx, qword ptr [rax + 0x30]         # SystemTable->ConIn
    test rbx, rbx
    jz .Luk_none
    mov r12, qword ptr [rax + 0x60]         # SystemTable->BootServices
.Luk_retry:
    mov qword ptr [rsp + 32], 0
    mov rcx, rbx
    lea rdx, [rsp + 32]
    call qword ptr [rbx + 8]                # ConIn->ReadKeyStroke(ConIn, &key)
    test rax, rax
    jz .Luk_got
    test r13d, r13d
    jz .Luk_none
    test r12, r12
    jz .Luk_none
    mov rax, qword ptr [rbx + 16]           # ConIn->WaitForKey
    mov qword ptr [rsp + 40], rax
    mov ecx, 1
    lea rdx, [rsp + 40]
    lea r8,  [rsp + 48]
    call qword ptr [r12 + 0x60]             # BootServices->WaitForEvent
    jmp .Luk_retry
.Luk_got:
    movzx eax, word ptr [rsp + 34]          # UnicodeChar
    test eax, eax
    jnz .Luk_done
    movzx eax, word ptr [rsp + 32]          # ScanCode
    shl eax, 16
    jmp .Luk_done
.Luk_none:
    mov rax, -1
.Luk_done:
    lea rsp, [rbp - 24]
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_uefi_key_end:

# __rt_uefi_stall(rdi=ms) -> BootServices->Stall(ms * 1000)
.Lrt_uefi_stall_start:
    test rdi, rdi
    jle .Lus_ret
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    mov rax, qword ptr [rip + .Lus_p_systab]
.Lus_p_systab:
    test rax, rax
    jz .Lus_done
    mov rax, qword ptr [rax + 0x60]         # SystemTable->BootServices
    test rax, rax
    jz .Lus_done
    imul rcx, rdi, 1000
    call qword ptr [rax + 0xF8]             # BootServices->Stall
.Lus_done:
    mov rsp, rbp
    pop rbp
.Lus_ret:
    ret
.Lrt_uefi_stall_end:

# __rt_uefi_reset(edi=resetType 0=Cold/reboot, 2=Shutdown) -> RuntimeServices->ResetSystem
.Lrt_uefi_reset_start:
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    mov rax, qword ptr [rip + .Lur_p_systab]
.Lur_p_systab:
    test rax, rax
    jz .Lur_done
    mov rax, qword ptr [rax + 0x58]         # SystemTable->RuntimeServices
    test rax, rax
    jz .Lur_done
    mov ecx, edi
    xor edx, edx
    xor r8d, r8d
    xor r9d, r9d
    call qword ptr [rax + 0x68]             # RuntimeServices->ResetSystem
.Lur_done:
    mov rsp, rbp
    pop rbp
    ret
.Lrt_uefi_reset_end:

# __rt_uefi_fs(rdi=path, rsi=out_opt, edx=op):
#   op 0: fileExists(path) -> 0/1
#   op 1: fileSize(path)   -> fsize or -1
#   op 2: readFile(path)   -> fills out_opt {tag, ptr} and returns out_opt
#   op 3: cmdline()        -> UTF-8 cstr decoded from LoadedImage->LoadOptions
.Lrt_uefi_fs_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    sub rsp, 1216
    mov qword ptr [rsp + 48], rdx           # op
    mov qword ptr [rsp + 56], rsi           # out_opt
    mov qword ptr [rsp + 112], rdi          # path
    mov r12, qword ptr [rip + .Lufs_p_imgh]
.Lufs_p_imgh:
    mov rax, qword ptr [rip + .Lufs_p_systab]
.Lufs_p_systab:
    test r12, r12
    jz .Lufs_fail
    test rax, rax
    jz .Lufs_fail
    mov rbx, qword ptr [rax + 0x60]         # BootServices
    test rbx, rbx
    jz .Lufs_fail
    # HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, &li)
    mov qword ptr [rsp + 64], 0
    mov rcx, r12
    lea rdx, [rip + .Lufs_g_li]
    lea r8,  [rsp + 64]
    call qword ptr [rbx + 0x98]
    test rax, rax
    jnz .Lufs_fail
    mov r13, qword ptr [rsp + 64]           # li
    test r13, r13
    jz .Lufs_fail

    # op == 3: cmdline() from LoadedImage->LoadOptions
    cmp qword ptr [rsp + 48], 3
    jne .Lufs_open_vol
    mov eax, dword ptr [r13 + 0x30]         # LoadOptionsSize (bytes)
    shr eax, 1                              # nchars
    mov r14, rax
    mov r15, qword ptr [r13 + 0x38]         # LoadOptions (CHAR16*)
    test r14, r14
    jz .Lufs_fail
    test r15, r15
    jz .Lufs_fail
    mov qword ptr [rsp + 104], 0
    mov ecx, 2                              # EfiLoaderData
    lea rdx, [r14 + 1]
    lea r8,  [rsp + 104]
    call qword ptr [rbx + 0x40]             # AllocatePool
    test rax, rax
    jnz .Lufs_fail
    mov rax, qword ptr [rsp + 104]
    test rax, rax
    jz .Lufs_fail
    mov rdi, rax
    xor ecx, ecx
.Lufs_cmd_lp:
    cmp rcx, r14
    jae .Lufs_cmd_end
    movzx edx, word ptr [r15 + rcx * 2]
    test edx, edx
    jz .Lufs_cmd_end
    mov byte ptr [rdi], dl
    inc rdi
    inc rcx
    jmp .Lufs_cmd_lp
.Lufs_cmd_end:
    mov byte ptr [rdi], 0
    jmp .Lufs_ret

.Lufs_open_vol:
    mov rcx, qword ptr [r13 + 0x18]         # li->DeviceHandle
    test rcx, rcx
    jz .Lufs_fail
    mov qword ptr [rsp + 72], 0
    lea rdx, [rip + .Lufs_g_sfs]
    lea r8,  [rsp + 72]
    call qword ptr [rbx + 0x98]             # HandleProtocol(DeviceHandle, SFS_GUID, &sfs)
    test rax, rax
    jnz .Lufs_fail
    mov rcx, qword ptr [rsp + 72]
    test rcx, rcx
    jz .Lufs_fail
    mov qword ptr [rsp + 80], 0
    lea rdx, [rsp + 80]
    call qword ptr [rcx + 8]                # sfs->OpenVolume(sfs, &root)
    test rax, rax
    jnz .Lufs_fail
    mov r13, qword ptr [rsp + 80]           # root
    test r13, r13
    jz .Lufs_fail

    # Convert path to UTF-16LE at [rsp + 128], replacing '/' with '\'
    mov rsi, qword ptr [rsp + 112]
    lea rdi, [rsp + 128]
    lea rdx, [rsp + 638]                    # room for NUL
.Lufs_p16:
    movzx eax, byte ptr [rsi]
    test al, al
    jz .Lufs_p16_done
    cmp rdi, rdx
    jae .Lufs_p16_done
    inc rsi
    cmp al, 47                              # '/'
    jne 1f
    mov al, 92                              # '\'
1:  mov word ptr [rdi], ax
    add rdi, 2
    jmp .Lufs_p16
.Lufs_p16_done:
    mov word ptr [rdi], 0

    # root->Open(root, &file, path16, READ=1, 0)
    mov qword ptr [rsp + 88], 0
    mov rcx, r13
    lea rdx, [rsp + 88]
    lea r8,  [rsp + 128]
    mov r9d, 1
    mov qword ptr [rsp + 32], 0
    call qword ptr [r13 + 8]
    test rax, rax
    jnz .Lufs_close_root_fail
    mov r14, qword ptr [rsp + 88]           # file
    test r14, r14
    jz .Lufs_close_root_fail

    # op == 0: fileExists -> close file & root, return 1
    cmp qword ptr [rsp + 48], 0
    jne .Lufs_get_info
    mov rcx, r14; call qword ptr [r14 + 16]
    mov rcx, r13; call qword ptr [r13 + 16]
    mov eax, 1
    jmp .Lufs_ret

.Lufs_get_info:
    mov qword ptr [rsp + 96], 512
    mov rcx, r14
    lea rdx, [rip + .Lufs_g_finfo]
    lea r8,  [rsp + 96]
    lea r9,  [rsp + 640]                    # info_buf
    call qword ptr [r14 + 0x40]             # file->GetInfo
    test rax, rax
    jnz .Lufs_close_both_fail
    mov r15, qword ptr [rsp + 648]          # EFI_FILE_INFO.FileSize (+8)

    # op == 1: fileSize -> close file & root, return fsize
    cmp qword ptr [rsp + 48], 1
    jne .Lufs_read_body
    mov rcx, r14; call qword ptr [r14 + 16]
    mov rcx, r13; call qword ptr [r13 + 16]
    mov rax, r15
    jmp .Lufs_ret

.Lufs_read_body:
    # op == 2: AllocatePool(2, fsize + 1, &str_buf) & file->Read
    mov qword ptr [rsp + 104], 0
    mov ecx, 2
    lea rdx, [r15 + 1]
    lea r8,  [rsp + 104]
    call qword ptr [rbx + 0x40]             # AllocatePool
    test rax, rax
    jnz .Lufs_close_both_fail
    mov r12, qword ptr [rsp + 104]          # str_buf
    test r12, r12
    jz .Lufs_close_both_fail
    mov qword ptr [rsp + 96], r15
    test r15, r15
    jz .Lufs_read_ok
    mov rcx, r14
    lea rdx, [rsp + 96]
    mov r8, r12
    call qword ptr [r14 + 0x20]             # file->Read
    test rax, rax
    jz .Lufs_read_ok
    mov rcx, r12; call qword ptr [rbx + 0x48] # FreePool
    jmp .Lufs_close_both_fail
.Lufs_read_ok:
    mov rax, qword ptr [rsp + 96]
    mov byte ptr [r12 + rax], 0
    mov rcx, r14; call qword ptr [r14 + 16]
    mov rcx, r13; call qword ptr [r13 + 16]
    mov rax, qword ptr [rsp + 56]           # out_opt
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], r12
    jmp .Lufs_ret

.Lufs_close_both_fail:
    mov rcx, r14; call qword ptr [r14 + 16]
.Lufs_close_root_fail:
    mov rcx, r13; call qword ptr [r13 + 16]
.Lufs_fail:
    mov rdx, qword ptr [rsp + 48]
    test rdx, rdx
    jz .Lufs_f0
    cmp rdx, 1
    je .Lufs_f1
    cmp rdx, 3
    je .Lufs_f3
    mov rax, qword ptr [rsp + 56]
    mov qword ptr [rax], 0
    mov qword ptr [rax + 8], 0
    jmp .Lufs_ret
.Lufs_f0:
    xor eax, eax
    jmp .Lufs_ret
.Lufs_f1:
    mov rax, -1
    jmp .Lufs_ret
.Lufs_f3:
    lea rax, [rip + .Lufs_p_empty]
.Lufs_p_empty:
.Lufs_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lufs_g_li:
    .long 0x5B1B31A1; .word 0x9562, 0x11D2; .byte 0x8E, 0x3F, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lufs_g_sfs:
    .long 0x964E5B22; .word 0x6459, 0x11D2; .byte 0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lufs_g_finfo:
    .long 0x09576E92; .word 0x6D3F, 0x11D2; .byte 0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lrt_uefi_fs_end:

# __rt_uefi_boot(rdi=path, rsi=cmdline) -> rax = EFI_STATUS (0 = EFI_SUCCESS)
.Lrt_uefi_boot_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    sub rsp, 672
    mov qword ptr [rsp + 96], rsi           # cmdline
    mov r14, rdi                            # path
    mov r12, qword ptr [rip + .Lub_p_imgh]
.Lub_p_imgh:
    mov rax, qword ptr [rip + .Lub_p_systab]
.Lub_p_systab:
    test r12, r12
    jz .Lub_err
    test rax, rax
    jz .Lub_err
    mov rbx, qword ptr [rax + 0x60]         # BootServices
    test rbx, rbx
    jz .Lub_err

    # 1. HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, &li) -> DeviceHandle
    mov qword ptr [rsp + 48], 0
    mov rcx, r12
    lea rdx, [rip + .Lub_g_li]
    lea r8,  [rsp + 48]
    call qword ptr [rbx + 0x98]
    test rax, rax
    jnz .Lub_done
    mov rax, qword ptr [rsp + 48]
    mov rcx, qword ptr [rax + 0x18]         # DeviceHandle
    test rcx, rcx
    jz .Lub_err

    # 2. HandleProtocol(DeviceHandle, DEVPATH_GUID, &baseDp)
    mov qword ptr [rsp + 56], 0
    lea rdx, [rip + .Lub_g_dp]
    lea r8,  [rsp + 56]
    call qword ptr [rbx + 0x98]
    test rax, rax
    jnz .Lub_done
    mov r13, qword ptr [rsp + 56]           # baseDp
    test r13, r13
    jz .Lub_err

    # 3. Walk baseDp to End-of-Entire-Hardware-Device-Path (0x7F, 0xFF) -> r15 = baseLen
    xor r15d, r15d
.Lub_dp_walk:
    cmp byte ptr [r13 + r15], 0x7F
    jne 1f
    cmp byte ptr [r13 + r15 + 1], 0xFF
    je .Lub_dp_found
1:  movzx eax, word ptr [r13 + r15 + 2]
    cmp eax, 4
    jb .Lub_dp_found
    add r15, rax
    jmp .Lub_dp_walk
.Lub_dp_found:

    # 4. Convert path to UTF-16LE at [rsp + 112], '/' -> '\', compute pathBytes (with NUL)
    mov rsi, r14
    lea rdi, [rsp + 112]
    lea rdx, [rsp + 622]
.Lub_p16:
    movzx eax, byte ptr [rsi]
    test al, al
    jz .Lub_p16_done
    cmp rdi, rdx
    jae .Lub_p16_done
    inc rsi
    cmp al, 47
    jne 2f
    mov al, 92
2:  mov word ptr [rdi], ax
    add rdi, 2
    jmp .Lub_p16
.Lub_p16_done:
    mov word ptr [rdi], 0
    add rdi, 2
    lea rax, [rsp + 112]
    sub rdi, rax                            # pathBytes (incl. NUL)
    mov qword ptr [rsp + 104], rdi

    # 5. AllocatePool(2, baseLen + 4 + pathBytes + 4, &dpBuf)
    mov qword ptr [rsp + 64], 0
    lea rdx, [r15 + rdi + 8]
    mov ecx, 2
    lea r8,  [rsp + 64]
    call qword ptr [rbx + 0x40]
    test rax, rax
    jnz .Lub_done
    mov r14, qword ptr [rsp + 64]           # dpBuf
    test r14, r14
    jz .Lub_err

    # Copy baseDp[0..baseLen) + MEDIA_FILEPATH_DP node + End node
    cld
    mov rdi, r14
    mov rsi, r13
    mov rcx, r15
    rep movsb
    mov byte ptr [rdi], 4                   # MEDIA_DEVICE_PATH
    mov byte ptr [rdi + 1], 4               # MEDIA_FILEPATH_DP
    mov rcx, qword ptr [rsp + 104]          # pathBytes
    lea eax, [ecx + 4]
    mov word ptr [rdi + 2], ax
    add rdi, 4
    lea rsi, [rsp + 112]
    rep movsb
    mov byte ptr [rdi], 0x7F
    mov byte ptr [rdi + 1], 0xFF
    mov word ptr [rdi + 2], 4

    # 6. BootServices->LoadImage(0, ImageHandle, dpBuf, NULL, 0, &childHandle)
    mov qword ptr [rsp + 72], 0
    xor ecx, ecx
    mov rdx, r12
    mov r8, r14
    xor r9d, r9d
    mov qword ptr [rsp + 32], 0
    lea rax, [rsp + 72]
    mov qword ptr [rsp + 40], rax
    call qword ptr [rbx + 0xC8]             # LoadImage
    mov r15, rax                            # save LoadImage status
    mov rcx, r14
    call qword ptr [rbx + 0x48]             # FreePool(dpBuf)
    test r15, r15
    jz .Lub_loaded
    mov rax, r15
    jmp .Lub_done

.Lub_loaded:
    mov r13, qword ptr [rsp + 72]           # childHandle
    xor r14d, r14d                          # optBuf = NULL
    mov rsi, qword ptr [rsp + 96]           # cmdline
    test rsi, rsi
    jz .Lub_start
    cmp byte ptr [rsi], 0
    je .Lub_start
    # Measure cmdline length & allocate UTF-16LE LoadOptions
    xor ecx, ecx
3:  cmp byte ptr [rsi + rcx], 0
    je 4f
    inc rcx
    jmp 3b
4:  lea r15, [rcx + 1]
    shl r15, 1                              # cmdBytes (incl. NUL)
    mov qword ptr [rsp + 80], 0
    mov ecx, 2
    mov rdx, r15
    lea r8,  [rsp + 80]
    call qword ptr [rbx + 0x40]             # AllocatePool
    test rax, rax
    jnz .Lub_start
    mov r14, qword ptr [rsp + 80]           # optBuf
    test r14, r14
    jz .Lub_start
    mov rsi, qword ptr [rsp + 96]
    mov rdi, r14
5:  movzx eax, byte ptr [rsi]
    mov word ptr [rdi], ax
    add rdi, 2
    inc rsi
    test al, al
    jnz 5b
    mov qword ptr [rsp + 88], 0
    mov rcx, r13
    lea rdx, [rip + .Lub_g_li]
    lea r8,  [rsp + 88]
    call qword ptr [rbx + 0x98]             # HandleProtocol(childHandle, LOADED_IMAGE_GUID, &childLI)
    test rax, rax
    jnz .Lub_start
    mov rax, qword ptr [rsp + 88]
    test rax, rax
    jz .Lub_start
    mov dword ptr [rax + 0x30], r15d        # LoadOptionsSize
    mov qword ptr [rax + 0x38], r14         # LoadOptions

.Lub_start:
    mov rcx, r13
    xor edx, edx
    xor r8d, r8d
    call qword ptr [rbx + 0xD0]             # BootServices->StartImage
    mov r15, rax
    test r14, r14
    jz 6f
    mov rcx, r14
    call qword ptr [rbx + 0x48]             # FreePool(optBuf)
6:  mov rax, r15
    jmp .Lub_done

.Lub_err:
    mov rax, -1
.Lub_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lub_g_li:
    .long 0x5B1B31A1; .word 0x9562, 0x11D2; .byte 0x8E, 0x3F, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lub_g_dp:
    .long 0x09576E91; .word 0x6D3F, 0x11D2; .byte 0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lrt_uefi_boot_end:

# __rt_uefi_gop(edi=op: 0=w, 1=h, 2=stride, 3=fmt, 4=fb, 5=size) -> rax
.Lrt_uefi_gop_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    sub rsp, 48                             # 16B locals ([rbp-24]=gop) + 32B MS shadow; rsp%16==0
    mov r12d, edi                           # op
    .byte 0x48, 0x8B, 0x05
    .long 0                                 # mov rax, [rip + UEFI_DATA_SYSTAB]
.Lug_p_systab:
    test rax, rax
    jz .Lug_fail
    mov rbx, qword ptr [rax + 0x60]         # BootServices
    test rbx, rbx
    jz .Lug_fail
    mov qword ptr [rbp - 24], 0             # gop = NULL
    lea rcx, [rip + .Lug_guid]
    xor edx, edx
    lea r8, [rbp - 24]
    call qword ptr [rbx + 0x140]            # BootServices->LocateProtocol
    test rax, rax
    jnz .Lug_fail
    mov rax, qword ptr [rbp - 24]           # gop
    test rax, rax
    jz .Lug_fail
    mov rcx, qword ptr [rax + 0x18]         # mode = gop->Mode
    test rcx, rcx
    jz .Lug_fail
    mov rdx, qword ptr [rcx + 0x08]         # info = mode->Info
    test rdx, rdx
    jz .Lug_fail
    cmp r12d, 0; je 0f
    cmp r12d, 1; je 1f
    cmp r12d, 2; je 2f
    cmp r12d, 3; je 3f
    cmp r12d, 4; je 4f
    mov rax, qword ptr [rcx + 0x20]         # FrameBufferSize
    jmp .Lug_done
0:  mov eax, dword ptr [rdx + 0x04]         # HorizontalResolution
    jmp .Lug_done
1:  mov eax, dword ptr [rdx + 0x08]         # VerticalResolution
    jmp .Lug_done
2:  mov eax, dword ptr [rdx + 0x20]         # PixelsPerScanLine
    jmp .Lug_done
3:  mov eax, dword ptr [rdx + 0x0C]         # PixelFormat
    jmp .Lug_done
4:  mov rax, qword ptr [rcx + 0x18]         # FrameBufferBase
    jmp .Lug_done
.Lug_fail:
    xor eax, eax
    cmp r12d, 3
    jne .Lug_done
    mov rax, -1                             # -1 when no GOP for gopPixelFormat()
.Lug_done:
    lea rsp, [rbp - 16]
    pop r12
    pop rbx
    pop rbp
    ret
.Lug_guid:
    .long 0x9042A9DE; .word 0x23DC, 0x4A38; .byte 0x96, 0xFB, 0x7A, 0xDE, 0xD0, 0x80, 0x51, 0x6A
.Lrt_uefi_gop_end:

# __rt_uefi_blt(rdi=x, rsi=y, rdx=w, rcx=h, r8=rgb): safe GOP VideoFill rectangle
.Lrt_uefi_blt_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 120                            # 5*8 + 120 = 160B (rsp%16==0)
    test rdi, rdi; js .Lublt_done
    test rsi, rsi; js .Lublt_done
    test rdx, rdx; jle .Lublt_done
    test rcx, rcx; jle .Lublt_done
    mov r12, rdi                            # x
    mov r13, rsi                            # y
    mov r14, rdx                            # w
    mov r15, rcx                            # h
    and r8d, 0x00FFFFFF                     # {Blue, Green, Red, 0}
    mov dword ptr [rbp - 48], r8d           # pixel
    .byte 0x48, 0x8B, 0x05
    .long 0                                 # mov rax, [rip + UEFI_DATA_SYSTAB]
.Lublt_p_systab:
    test rax, rax
    jz .Lublt_done
    mov rbx, qword ptr [rax + 0x60]         # BootServices
    test rbx, rbx
    jz .Lublt_done
    mov qword ptr [rbp - 56], 0             # gop = NULL
    lea rcx, [rip + .Lublt_guid]
    xor edx, edx
    lea r8, [rbp - 56]
    call qword ptr [rbx + 0x140]            # LocateProtocol
    test rax, rax
    jnz .Lublt_done
    mov rcx, qword ptr [rbp - 56]           # gop
    test rcx, rcx
    jz .Lublt_done
    lea rdx, [rbp - 48]                     # &pixel
    xor r8d, r8d                            # EfiBltVideoFill = 0
    xor r9d, r9d                            # SourceX = 0
    mov qword ptr [rsp + 0x20], 0           # SourceY = 0
    mov qword ptr [rsp + 0x28], r12         # DestinationX = x
    mov qword ptr [rsp + 0x30], r13         # DestinationY = y
    mov qword ptr [rsp + 0x38], r14         # Width = w
    mov qword ptr [rsp + 0x40], r15         # Height = h
    mov qword ptr [rsp + 0x48], 0           # Delta = 0
    call qword ptr [rcx + 0x10]             # gop->Blt
.Lublt_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lublt_guid:
    .long 0x9042A9DE; .word 0x23DC, 0x4A38; .byte 0x96, 0xFB, 0x7A, 0xDE, 0xD0, 0x80, 0x51, 0x6A
.Lrt_uefi_blt_end:

# __rt_uefi_sys(rdi=arg0, rsi=arg1, edx=op):
#   0: allocatePages(pages) -> physAddr|0
#   1: freePages(addr, pages) -> 0
#   2: exitBootServices() -> EFI_STATUS (0 = OK)
#   3: locateProtocol(guidLo, guidHi) -> ptr|0
.Lrt_uefi_sys_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 120                            # 5*8 + 120 = 160B (rsp%16==0)
    mov r12, rdi                            # arg0
    mov r13, rsi                            # arg1
    mov r14d, edx                           # op
    .byte 0x48, 0x8B, 0x3D
    .long 0                                 # mov rdi, [rip + UEFI_DATA_IMGH]
.Lusy_p_imgh:
    mov r15, rdi                            # ImageHandle
    .byte 0x48, 0x8B, 0x05
    .long 0                                 # mov rax, [rip + UEFI_DATA_SYSTAB]
.Lusy_p_systab:
    test rax, rax
    jz .Lusy_zero
    mov rbx, qword ptr [rax + 0x60]         # BootServices
    test rbx, rbx
    jz .Lusy_zero

    cmp r14d, 0; je .Lusy_alloc
    cmp r14d, 1; je .Lusy_free
    cmp r14d, 2; je .Lusy_ebs

    # op == 3: locateProtocol(guidLo=r12, guidHi=r13)
    mov qword ptr [rbp - 72], r12
    mov qword ptr [rbp - 64], r13
    mov qword ptr [rbp - 48], 0             # iface = NULL
    lea rcx, [rbp - 72]                     # &guid
    xor edx, edx
    lea r8, [rbp - 48]                      # &iface
    call qword ptr [rbx + 0x140]            # LocateProtocol
    test rax, rax
    jnz .Lusy_zero
    mov rax, qword ptr [rbp - 48]
    jmp .Lusy_done

.Lusy_alloc:
    test r12, r12
    jle .Lusy_zero
    mov qword ptr [rbp - 48], 0             # physAddr = 0
    xor ecx, ecx                            # AllocateAnyPages = 0
    mov edx, 2                              # EfiLoaderData = 2
    mov r8, r12                             # pages
    lea r9, [rbp - 48]                      # &physAddr
    call qword ptr [rbx + 0x28]             # AllocatePages
    test rax, rax
    jnz .Lusy_zero
    mov rax, qword ptr [rbp - 48]
    jmp .Lusy_done

.Lusy_free:
    test r12, r12
    jz .Lusy_zero
    test r13, r13
    jle .Lusy_zero
    mov rcx, r12
    mov rdx, r13
    call qword ptr [rbx + 0x30]             # FreePages
    jmp .Lusy_zero

.Lusy_ebs:
    # Step 1: probe GetMemoryMap size
    mov qword ptr [rbp - 48], 0             # mapSize = 0
    lea rcx, [rbp - 48]
    xor edx, edx
    lea r8, [rbp - 56]                      # &mapKey
    lea r9, [rbp - 64]                      # &descSize
    lea rax, [rbp - 72]
    mov qword ptr [rsp + 0x20], rax         # &descVer
    call qword ptr [rbx + 0x38]             # GetMemoryMap
    mov r12, qword ptr [rbp - 48]
    add r12, 4096                           # headroom for allocation + growth
    mov ecx, 2                              # EfiLoaderData
    mov rdx, r12
    lea r8, [rbp - 80]                      # &mapBuf
    call qword ptr [rbx + 0x40]             # AllocatePool
    test rax, rax
    jnz .Lusy_done
    mov r13, qword ptr [rbp - 80]           # mapBuf
    mov r14d, 2                             # up to 2 ExitBootServices attempts
.Lusy_ebs_try:
    mov qword ptr [rbp - 48], r12           # mapSize = allocSize
    lea rcx, [rbp - 48]
    mov rdx, r13
    lea r8, [rbp - 56]                      # &mapKey
    lea r9, [rbp - 64]                      # &descSize
    lea rax, [rbp - 72]
    mov qword ptr [rsp + 0x20], rax         # &descVer
    call qword ptr [rbx + 0x38]             # GetMemoryMap
    test rax, rax
    jnz .Lusy_done
    mov rcx, r15                            # ImageHandle
    mov rdx, qword ptr [rbp - 56]           # mapKey
    call qword ptr [rbx + 0xE8]             # ExitBootServices
    test rax, rax
    jz .Lusy_done
    dec r14d
    jnz .Lusy_ebs_try
    jmp .Lusy_done

.Lusy_zero:
    xor eax, eax
.Lusy_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_uefi_sys_end:

# __rt_uefi_time(edi=field: 0=Y, 1=Mo, 2=D, 3=H, 4=Mi, 5=S) -> rax
.Lrt_uefi_time_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    sub rsp, 48                             # 16B EFI_TIME ([rbp-32..rbp-17]) + 32B shadow; rsp%16==0
    mov r12d, edi
    .byte 0x48, 0x8B, 0x05
    .long 0                                 # mov rax, [rip + UEFI_DATA_SYSTAB]
.Lut_p_systab:
    test rax, rax
    jz .Lut_zero
    mov rbx, qword ptr [rax + 0x58]         # RuntimeServices
    test rbx, rbx
    jz .Lut_zero
    mov qword ptr [rbp - 32], 0
    mov qword ptr [rbp - 24], 0
    lea rcx, [rbp - 32]                     # &time
    xor edx, edx                            # Capabilities = NULL
    call qword ptr [rbx + 0x18]             # RuntimeServices->GetTime
    test rax, rax
    jnz .Lut_zero
    cmp r12d, 0; je 0f
    cmp r12d, 1; je 1f
    cmp r12d, 2; je 2f
    cmp r12d, 3; je 3f
    cmp r12d, 4; je 4f
    movzx eax, byte ptr [rbp - 26]          # Second (+6)
    jmp .Lut_done
0:  movzx eax, word ptr [rbp - 32]          # Year (+0)
    jmp .Lut_done
1:  movzx eax, byte ptr [rbp - 30]          # Month (+2)
    jmp .Lut_done
2:  movzx eax, byte ptr [rbp - 29]          # Day (+3)
    jmp .Lut_done
3:  movzx eax, byte ptr [rbp - 28]          # Hour (+4)
    jmp .Lut_done
4:  movzx eax, byte ptr [rbp - 27]          # Minute (+5)
    jmp .Lut_done
.Lut_zero:
    xor eax, eax
.Lut_done:
    lea rsp, [rbp - 16]
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_uefi_time_end:

.Lrt_uefi_print_cstr_start:
    mov rsi, rdi
    xor edx, edx
1:  cmp byte ptr [rsi + rdx], 0
    je 2f
    inc rdx
    jmp 1b
2:  .byte 0xE9
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lupc_p_write:
.Lrt_uefi_print_cstr_end:

.Lrt_uefi_print_nl_start:
    lea rsi, [rip + 1f]
    mov edx, 1
    .byte 0xE9
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lupnl_p_write:
1:  .byte 10
.Lrt_uefi_print_nl_end:

.Lrt_uefi_print_i64_start:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov rax, rdi
    lea rcx, [rbp - 1]
    xor r8d, r8d
    test rax, rax
    jns 1f
    mov r8d, 1
    neg rax
1:  test rax, rax
    jnz 2f
    mov byte ptr [rcx], '0'
    dec rcx
    jmp 3f
2:  xor edx, edx
    mov r9, 10
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 2b
3:  test r8d, r8d
    jz 4f
    mov byte ptr [rcx], '-'
    dec rcx
4:  inc rcx
    lea rdx, [rbp]
    sub rdx, rcx
    mov rsi, rcx
    .byte 0xE8
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lupi_p_write:
    leave
    ret
.Lrt_uefi_print_i64_end:

.Lrt_uefi_print_bool_start:
    lea rsi, [rip + 1f]
    mov edx, 4
    test rdi, rdi
    jnz 2f
    lea rsi, [rip + 3f]
    mov edx, 5
2:  .byte 0xE9
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lupb_p_write:
1:  .ascii "true"
3:  .ascii "false"
.Lrt_uefi_print_bool_end:

.Lrt_uefi_print_u64_start:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov rax, rdi
    lea rcx, [rbp - 1]
    mov r9d, 10
1:  xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 1b
    inc rcx
    lea rdx, [rbp]
    sub rdx, rcx
    mov rsi, rcx
    .byte 0xE8
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lupu_p_write:
    leave
    ret
.Lrt_uefi_print_u64_end:

# UEFI runtime trap: prints the same located error via ConOut and returns EFI_ABORTED cleanly.
.Lrt_uefi_trap_start:
    cld
    and rsp, -16
    sub rsp, 0x1100
    mov r12d, edi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov rdi, rsp
    lea rsi, [rip + .Lutr_s_err]
    call .Lutr_cat
    mov ecx, r12d
    shr ecx, TRAP_KIND_SHIFT
    jz 2f
1:  lodsb
    test al, al
    jnz 1b
    loop 1b
2:  call .Lutr_cat
    mov eax, r12d
    shr eax, TRAP_KIND_SHIFT
    cmp eax, TRAP_INDEX - 1
    jne 3f
    lea rsi, [rip + .Lutr_s_ix1]
    call .Lutr_cat
    mov rax, r14
    call .Lutr_num
    call .Lutr_cat
    mov rax, r15
    call .Lutr_num
    call .Lutr_cat
3:  lea rsi, [rip + .Lutr_s_at]
    test r12d, TRAP_REL_FLAG
    jz 4f
    lea rsi, [rip + .Lutr_s_fn]
    call .Lutr_cat
    mov rsi, rbx
    call .Lutr_cat
    lea rsi, [rip + .Lutr_s_def]
4:  call .Lutr_cat
    lea rsi, [rip + .Lutr_path_end] # patched to the source path string in rodata
.Lutr_path_end:
    call .Lutr_cat
    mov al, ':'
    stosb
    mov eax, r12d
    shr eax, 12
    and eax, TRAP_LINE_MAX
    call .Lutr_num
    mov al, ')'
    test r12d, TRAP_REL_FLAG
    jnz 5f
    mov al, ':'
    stosb
    mov eax, r12d
    and eax, 4095
    call .Lutr_num
    jmp 6f
5:  stosb
6:  mov al, 10
    stosb
    mov rdx, rdi
    mov rsi, rsp
    sub rdx, rsi
    .byte 0xE8
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lutr_p_write:
    mov rsp, qword ptr [rip + .Lutr_p_rsp]
.Lutr_p_rsp:
    mov rax, 0x8000000000000015     # EFI_ABORTED
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rsi
    pop rdi
    pop rbp
    pop rbx
    ret
.Lutr_cat:
    lodsb
    test al, al
    jz 9f
    stosb
    jmp .Lutr_cat
.Lutr_num:
    test rax, rax
    jns 7f
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax
7:  xor ecx, ecx
    mov r8d, 10
8:  xor edx, edx
    div r8
    push rdx
    inc ecx
    test rax, rax
    jnz 8b
1:  pop rax
    add al, '0'
    stosb
    loop 1b
9:  ret
.Lutr_s_err:   .asciz "error: "
               .asciz "integer overflow"
               .asciz "index out of bounds"
               .asciz "division by zero"
               .asciz "shift amount out of range"
.Lutr_s_ix1:   .asciz " (index "
               .asciz ", length "
               .asciz ")"
.Lutr_s_at:    .asciz " at "
.Lutr_s_fn:    .asciz " in function '"
.Lutr_s_def:   .asciz "' (defined at "
.Lrt_uefi_trap_end:

# --- Startup argc/argv/envp capture (Linux & macOS x86_64) ---
.Lrt_os_save_lin_start:
.Losl_bss:
    lea rax, [rip + 0]
    mov rcx, qword ptr [rsp]
    mov qword ptr [rax], rcx
    lea rdx, [rsp + 8]
    mov qword ptr [rax + 8], rdx
    lea rdx, [rdx + rcx * 8 + 8]
    mov qword ptr [rax + 16], rdx
.Lrt_os_save_lin_end:

.Lrt_os_save_mac_start:
.Losm_bss:
    lea rax, [rip + 0]
    mov qword ptr [rax], rdi
    mov qword ptr [rax + 8], rsi
    mov qword ptr [rax + 16], rdx
.Lrt_os_save_mac_end:

# --- Windows x86_64 Console Runtime Helpers (Win64 ABI via kernel32.dll IAT) ---
# __rt_win_write(rsi=buf, rdx=len) -> writes to STD_OUTPUT_HANDLE (-11)
.Lrt_win_write_start:
    push rbp
    mov rbp, rsp
    push rsi
    push rdx
    and rsp, -16
    sub rsp, 48
    mov ecx, -11
    .byte 0xFF, 0x15
    .long 0
.Lww_p_gsh:
    mov rcx, rax
    mov rdx, qword ptr [rbp - 8]
    mov r8,  qword ptr [rbp - 16]
    lea r9, [rsp + 40]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lww_p_wf:
    mov rsp, rbp
    pop rbp
    ret
.Lrt_win_write_end:

.Lrt_win_print_f64_start:
    .byte 0xE8
    .long 0
.Lwpf_p_f2s:
    mov rdi, rax
    .byte 0xE9
    .long 0
.Lwpf_p_pstr:
.Lrt_win_print_f64_end:

# __rt_win_panic(rdi=msg_cstr): prints "error: panic: <msg>\n" to stderr (-12) and ExitProcess(101)
.Lrt_win_panic_start:
    cld
    and rsp, -16
    sub rsp, 0xF00                          # < 4096B (safe without Windows _chkstk guard probe)
    mov r12, rdi
    mov rdi, rsp
    lea rsi, [rip + .Lwpn_pref]
1:  lodsb
    test al, al
    jz 2f
    stosb
    jmp 1b
2:  mov rsi, r12
    mov ecx, 0xE80
3:  lodsb
    test al, al
    jz 4f
    stosb
    dec ecx
    jnz 3b
4:  mov al, 10
    stosb
    mov r13, rdi
    sub r13, rsp                        # len
    mov r14, rsp                        # buf
    sub rsp, 48
    mov ecx, -12                        # STD_ERROR_HANDLE
    .byte 0xFF, 0x15
    .long 0
.Lwpn_p_gsh:
    mov rcx, rax
    mov rdx, r14
    mov r8, r13
    lea r9, [rsp + 40]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lwpn_p_wf:
    mov ecx, 101
    .byte 0xFF, 0x15
    .long 0
.Lwpn_p_exit:
.Lwpn_pref: .asciz "error: panic: "
.Lrt_win_panic_end:

# __rt_win_trap(edi=packed, rdx=idx, rcx=len, r8=fn_name, r9=path): prints located trap to stderr and ExitProcess(101)
.Lrt_win_trap_start:
    cld
    and rsp, -16
    sub rsp, 0xF00                          # < 4096B (safe without Windows _chkstk guard probe)
    mov r12d, edi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov rdi, rsp
    lea rsi, [rip + .Lwtr_s_err]
    call .Lwtr_cat
    mov ecx, r12d
    shr ecx, TRAP_KIND_SHIFT
    jz 2f
1:  lodsb
    test al, al
    jnz 1b
    loop 1b
2:  call .Lwtr_cat
    mov eax, r12d
    shr eax, TRAP_KIND_SHIFT
    cmp eax, TRAP_INDEX - 1
    jne 3f
    lea rsi, [rip + .Lwtr_s_ix1]
    call .Lwtr_cat
    mov rax, r14
    call .Lwtr_num
    call .Lwtr_cat
    mov rax, r15
    call .Lwtr_num
    call .Lwtr_cat
3:  lea rsi, [rip + .Lwtr_s_at]
    test r12d, TRAP_REL_FLAG
    jz 4f
    lea rsi, [rip + .Lwtr_s_fn]
    call .Lwtr_cat
    mov rsi, rbx
    call .Lwtr_cat
    lea rsi, [rip + .Lwtr_s_def]
4:  call .Lwtr_cat
    lea rsi, [rip + .Lwtr_path_end]
.Lwtr_path_end:
    call .Lwtr_cat
    mov al, ':'
    stosb
    mov eax, r12d
    shr eax, 12
    and eax, TRAP_LINE_MAX
    call .Lwtr_num
    mov al, ')'
    test r12d, TRAP_REL_FLAG
    jnz 5f
    mov al, ':'
    stosb
    mov eax, r12d
    and eax, 4095
    call .Lwtr_num
    jmp 6f
5:  stosb
6:  mov al, 10
    stosb
    mov r13, rdi
    sub r13, rsp
    mov r14, rsp
    sub rsp, 48
    mov ecx, -12
    .byte 0xFF, 0x15
    .long 0
.Lwtr_p_gsh:
    mov rcx, rax
    mov rdx, r14
    mov r8, r13
    lea r9, [rsp + 40]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lwtr_p_wf:
    mov ecx, 101
    .byte 0xFF, 0x15
    .long 0
.Lwtr_p_exit:
.Lwtr_cat:
    lodsb
    test al, al
    jz 9f
    stosb
    jmp .Lwtr_cat
.Lwtr_num:
    test rax, rax
    jns 7f
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax
7:  xor ecx, ecx
    mov r8d, 10
8:  xor edx, edx
    div r8
    push rdx
    inc ecx
    test rax, rax
    jnz 8b
1:  pop rax
    add al, '0'
    stosb
    loop 1b
9:  ret
.Lwtr_s_err:   .asciz "error: "
               .asciz "integer overflow"
               .asciz "index out of bounds"
               .asciz "division by zero"
               .asciz "shift amount out of range"
.Lwtr_s_ix1:   .asciz " (index "
               .asciz ", length "
               .asciz ")"
.Lwtr_s_at:    .asciz " at "
.Lwtr_s_fn:    .asciz " in function '"
.Lwtr_s_def:   .asciz "' (defined at "
.Lrt_win_trap_end:

# --- Pure-ASM "fs" & "os" Runtime Helpers (Linux x86_64, macOS x86_64, Windows x86_64) ---
.macro X64_FS_HELPERS pfx, is_mac
# fs.readFile(rdi=path, rsi=out_res) -> rax=out_res (Result<str, i64>)
\pfx\()_fs_rf_start:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi                            # out_res
    .if \is_mac
        xor esi, esi                        # O_RDONLY
        xor edx, edx
        mov eax, 0x02000005                 # open(path, 0, 0)
        syscall
        jnc 1f
        neg rax
    1:
    .else
        mov rsi, rdi                        # path
        mov edi, -100                       # AT_FDCWD
        xor edx, edx                        # O_RDONLY
        xor r10d, r10d
        mov eax, 257                        # openat
        syscall
    .endif
    test rax, rax
    js 8f                                   # open error
    mov rbx, rax                            # fd
    # Determine size via lseek(fd, 0, SEEK_END)
    mov rdi, rbx
    xor esi, esi
    mov edx, 2                              # SEEK_END
    .if \is_mac
        mov eax, 0x020000C7                 # lseek
        syscall
        jnc 2f
        mov rax, -1
    2:
    .else
        mov eax, 8                          # lseek
        syscall
    .endif
    test rax, rax
    jns 3f
    mov r13d, 4096                          # pipe/proc fallback cap
    jmp 4f
3:  mov r13, rax                            # file size
    mov rdi, rbx
    xor esi, esi
    xor edx, edx                            # SEEK_SET
    .if \is_mac
        mov eax, 0x020000C7
    .else
        mov eax, 8
    .endif
    syscall
    cmp r13, 0xFF00
    jbe 4f
    mov rdi, rbx
    .if \is_mac
        mov eax, 0x02000006
    .else
        mov eax, 3
    .endif
    syscall
    mov rax, -27                            # EFBIG
    jmp 8f
4:  lea rdi, [r13 + 1]
    .byte 0xE8
    .long 0                                 # call HELPER_STR_ALLOC
\pfx\()_fs_rf_pa:
    mov r14, rax                            # buf
    xor r15d, r15d                          # total read
5:  cmp r15, r13
    jae 6f
    mov rdi, rbx
    lea rsi, [r14 + r15]
    mov rdx, r13
    sub rdx, r15
    .if \is_mac
        mov eax, 0x02000003                 # read
        syscall
        jnc 51f
        neg rax
    51:
    .else
        xor eax, eax                        # read
        syscall
    .endif
    test rax, rax
    jle 6f
    add r15, rax
    jmp 5b
6:  mov byte ptr [r14 + r15], 0
    mov rdi, rbx
    .if \is_mac
        mov eax, 0x02000006                 # close
    .else
        mov eax, 3                          # close
    .endif
    syscall
    mov qword ptr [r12], 0                  # ok
    mov qword ptr [r12 + 8], r14
    jmp 9f
8:  neg rax
    mov qword ptr [r12], 1                  # err(errno)
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
\pfx\()_fs_rf_end:

# fs.writeFile(rdi=path, rsi=data, rdx=out_res) -> rax=out_res (Result<i64, i64>)
\pfx\()_fs_wf_start:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx                            # out_res
    mov r13, rdi                            # path
    mov r14, rsi                            # data
    mov rdi, rsi
    .byte 0xE8
    .long 0                                 # call HELPER_STR_LEN
\pfx\()_fs_wf_pl:
    mov r15, rax                            # len
    .if \is_mac
        mov rdi, r13
        mov esi, 0x601                      # O_WRONLY | O_CREAT | O_TRUNC
        mov edx, 0644
        mov eax, 0x02000005                 # open
        syscall
        jnc 1f
        neg rax
    1:
    .else
        mov edi, -100                       # AT_FDCWD
        mov rsi, r13
        mov edx, 0x241                      # O_WRONLY | O_CREAT | O_TRUNC
        mov r10d, 0644
        mov eax, 257                        # openat
        syscall
    .endif
    test rax, rax
    js 8f
    mov rbx, rax                            # fd
    xor r8d, r8d                            # written
2:  cmp r8, r15
    jae 4f
    push r8
    mov rdi, rbx
    lea rsi, [r14 + r8]
    mov rdx, r15
    sub rdx, r8
    .if \is_mac
        mov eax, 0x02000004                 # write
        syscall
        jnc 3f
        neg rax
    3:
    .else
        mov eax, 1                          # write
        syscall
    .endif
    pop r8
    test rax, rax
    js 7f
    add r8, rax
    jmp 2b
4:  mov rdi, rbx
    .if \is_mac
        mov eax, 0x02000006
    .else
        mov eax, 3
    .endif
    syscall
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], r15
    jmp 9f
7:  push rax
    mov rdi, rbx
    .if \is_mac
        mov eax, 0x02000006
    .else
        mov eax, 3
    .endif
    syscall
    pop rax
8:  neg rax
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
\pfx\()_fs_wf_end:

# fs.exists(rdi=path) -> rax=0/1
\pfx\()_fs_ex_start:
    .if \is_mac
        xor esi, esi
        mov eax, 0x02000021                 # access(path, F_OK)
        syscall
        jc 1f
        test rax, rax
        jnz 1f
        mov eax, 1
        ret
    1:  xor eax, eax
        ret
    .else
        mov rsi, rdi
        mov edi, -100                       # AT_FDCWD
        xor edx, edx                        # F_OK
        xor r10d, r10d
        mov eax, 269                        # faccessat
        syscall
        test rax, rax
        sete al
        movzx eax, al
        ret
    .endif
\pfx\()_fs_ex_end:

# fs.remove(rdi=path, rsi=out_res) -> rax=out_res (Result<i64, i64>)
\pfx\()_fs_rm_start:
    push r12
    mov r12, rsi
    .if \is_mac
        mov eax, 0x0200000A                 # unlink(path)
        syscall
        jnc 1f
        neg rax
    1:
    .else
        mov rsi, rdi
        mov edi, -100                       # AT_FDCWD
        xor edx, edx
        mov eax, 263                        # unlinkat
        syscall
    .endif
    test rax, rax
    js 2f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 3f
2:  neg rax
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
3:  mov rax, r12
    pop r12
    ret
\pfx\()_fs_rm_end:

# os.nowMs() -> rax=ms
\pfx\()_os_nm_start:
    .if \is_mac
        xor edi, edi
        xor esi, esi
        xor edx, edx
        mov eax, 0x02000074                 # XNU gettimeofday(0,0,0) -> rax=tv_sec, edx=tv_usec
        syscall
        imul rax, rax, 1000
        mov rcx, rax
        mov eax, edx
        xor edx, edx
        mov r8d, 1000
        div r8
        add rax, rcx
        ret
    .else
        sub rsp, 24
        xor edi, edi                        # CLOCK_REALTIME
        mov rsi, rsp
        mov eax, 228                        # clock_gettime
        syscall
        mov rcx, qword ptr [rsp]
        imul rcx, rcx, 1000
        mov rax, qword ptr [rsp + 8]
        xor edx, edx
        mov r8d, 1000000
        div r8
        add rax, rcx
        add rsp, 24
        ret
    .endif
\pfx\()_os_nm_end:

# os.exit(rdi=code)
\pfx\()_os_ex_start:
    .if \is_mac
        mov eax, 0x02000001
    .else
        mov eax, 231
    .endif
    syscall
\pfx\()_os_ex_end:
.endm

X64_FS_HELPERS .Llin, 0
X64_FS_HELPERS .Lmac, 1

# POSIX os.argc / os.arg / os.env (shared between Linux x86_64 and macOS x86_64)
.Lpos_os_ac_start:
.Lpoac_bss:
    lea rax, [rip + 0]
    mov rax, qword ptr [rax]
    ret
.Lpos_os_ac_end:

.Lpos_os_ag_start:
.Lpoag_bss:
    lea rax, [rip + 0]
    test rdi, rdi
    js 1f
    cmp rdi, qword ptr [rax]
    jge 1f
    mov rcx, qword ptr [rax + 8]
    mov rcx, qword ptr [rcx + rdi * 8]
    mov qword ptr [rsi], 1
    mov qword ptr [rsi + 8], rcx
    mov rax, rsi
    ret
1:  mov qword ptr [rsi], 0
    mov qword ptr [rsi + 8], 0
    mov rax, rsi
    ret
.Lpos_os_ag_end:

.Lpos_os_ev_start:
.Lpoev_bss:
    lea rax, [rip + 0]
    mov r8, qword ptr [rax + 16]            # envp
    test r8, r8
    jz 4f
1:  mov r9, qword ptr [r8]                  # envp[i]
    test r9, r9
    jz 4f
    xor ecx, ecx
2:  mov al, byte ptr [rdi + rcx]
    test al, al
    jz 3f
    cmp byte ptr [r9 + rcx], al
    jne 5f
    inc rcx
    jmp 2b
3:  cmp byte ptr [r9 + rcx], '='
    jne 5f
    lea rax, [r9 + rcx + 1]
    mov qword ptr [rsi], 1
    mov qword ptr [rsi + 8], rax
    mov rax, rsi
    ret
5:  add r8, 8
    jmp 1b
4:  mov qword ptr [rsi], 0
    mov qword ptr [rsi + 8], 0
    mov rax, rsi
    ret
.Lpos_os_ev_end:

# --- Windows x86_64 "fs" & "os" Helpers (kernel32.dll IAT) ---
# fs.readFile(rdi=path, rsi=out_res) -> rax=out_res
.Lwin_fs_rf_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    mov r12, rsi                            # out_res
    and rsp, -16
    sub rsp, 64
    mov rcx, rdi                            # lpFileName
    mov edx, 0x80000000                     # GENERIC_READ
    mov r8d, 1                              # FILE_SHARE_READ
    xor r9d, r9d                            # lpSecurityAttributes = NULL
    mov qword ptr [rsp + 32], 3             # OPEN_EXISTING
    mov qword ptr [rsp + 40], 0x80          # FILE_ATTRIBUTE_NORMAL
    mov qword ptr [rsp + 48], 0             # hTemplateFile = NULL
    .byte 0xFF, 0x15
    .long 0
.Lwfrf_p_cf:
    cmp rax, -1
    jne 1f
    .byte 0xFF, 0x15
    .long 0
.Lwfrf_p_gle:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    jmp 9f
1:  mov rbx, rax                            # hFile
    mov rcx, rbx
    xor edx, edx
    .byte 0xFF, 0x15
    .long 0
.Lwfrf_p_gfs:
    mov r13d, eax                           # file size
    cmp r13, 0xFF00
    jbe 2f
    mov rcx, rbx
    .byte 0xFF, 0x15
    .long 0
.Lwfrf_p_ch1:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], 27
    jmp 9f
2:  lea rdi, [r13 + 1]
    .byte 0xE8
    .long 0
.Lwfrf_p_al:
    mov r14, rax                            # buf
    mov dword ptr [rsp + 56], 0
    mov rcx, rbx
    mov rdx, r14
    mov r8d, r13d
    lea r9, [rsp + 56]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lwfrf_p_rf:
    mov eax, dword ptr [rsp + 56]
    mov byte ptr [r14 + rax], 0
    mov rcx, rbx
    .byte 0xFF, 0x15
    .long 0
.Lwfrf_p_ch2:
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], r14
9:  mov rax, r12
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_fs_rf_end:

# fs.writeFile(rdi=path, rsi=data, rdx=out_res) -> rax=out_res
.Lwin_fs_wf_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx                            # out_res
    mov r13, rdi                            # path
    mov r14, rsi                            # data
    mov rdi, rsi
    .byte 0xE8
    .long 0
.Lwfwf_p_pl:
    mov r15, rax                            # len
    and rsp, -16
    sub rsp, 64
    mov rcx, r13
    mov edx, 0x40000000                     # GENERIC_WRITE
    xor r8d, r8d
    xor r9d, r9d
    mov qword ptr [rsp + 32], 2             # CREATE_ALWAYS
    mov qword ptr [rsp + 40], 0x80          # FILE_ATTRIBUTE_NORMAL
    mov qword ptr [rsp + 48], 0
    .byte 0xFF, 0x15
    .long 0
.Lwfwf_p_cf:
    cmp rax, -1
    jne 1f
    .byte 0xFF, 0x15
    .long 0
.Lwfwf_p_gle:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    jmp 9f
1:  mov rbx, rax
    mov dword ptr [rsp + 56], 0
    mov rcx, rbx
    mov rdx, r14
    mov r8d, r15d
    lea r9, [rsp + 56]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lwfwf_p_wf:
    mov rcx, rbx
    .byte 0xFF, 0x15
    .long 0
.Lwfwf_p_ch:
    mov eax, dword ptr [rsp + 56]
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_fs_wf_end:

.Llin_fs_raw_start:
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    test r14, r14; jnz 5f
    mov eax, 2; xor esi, esi; xor edx, edx; syscall
    test rax, rax; js 8f
    mov rbx, rax; xor r14d, r14d
1:  cmp r14, r13; jae 2f
    xor eax, eax; mov rdi, rbx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14; syscall
    test rax, rax; jle 2f
    add r14, rax; jmp 1b
2:  mov eax, 3; mov rdi, rbx; syscall
    mov rax, r14; jmp 9f
5:  mov eax, 2; mov esi, 0x241; mov rdx, r14; syscall
    test rax, rax; js 8f
    mov rbx, rax; xor r14d, r14d
6:  cmp r14, r13; jae 7f
    mov eax, 1; mov rdi, rbx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14; syscall
    test rax, rax; js 71f
    add r14, rax; jmp 6b
7:  mov eax, 3; mov rdi, rbx; syscall
    mov rax, r14; jmp 9f
71: mov eax, 3; mov rdi, rbx; syscall
8:  mov rax, -1
9:  pop r14; pop r13; pop r12; pop rbx; ret
.Llin_fs_raw_end:

.Lmac_fs_raw_start:
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    test r14, r14; jnz 5f
    mov eax, 0x2000005; xor esi, esi; xor edx, edx; syscall
    jc 8f
    mov rbx, rax; xor r14d, r14d
1:  cmp r14, r13; jae 2f
    mov eax, 0x2000003; mov rdi, rbx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14; syscall
    jc 2f
    test rax, rax; jz 2f
    add r14, rax; jmp 1b
2:  mov eax, 0x2000006; mov rdi, rbx; syscall
    mov rax, r14; jmp 9f
5:  mov eax, 0x2000005; mov esi, 0x601; mov rdx, r14; syscall
    jc 8f
    mov rbx, rax; xor r14d, r14d
6:  cmp r14, r13; jae 7f
    mov eax, 0x2000004; mov rdi, rbx; lea rsi, [r12 + r14]; mov rdx, r13; sub rdx, r14; syscall
    jc 71f
    add r14, rax; jmp 6b
7:  mov eax, 0x2000006; mov rdi, rbx; syscall
    mov rax, r14; jmp 9f
71: mov eax, 0x2000006; mov rdi, rbx; syscall
8:  mov rax, -1
9:  pop r14; pop r13; pop r12; pop rbx; ret
.Lmac_fs_raw_end:

.Lwin_fs_raw_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    and rsp, -16; sub rsp, 64
    test r14, r14; jnz 5f
    mov rcx, rdi; mov edx, 0x80000000; mov r8d, 1; xor r9d, r9d
    mov qword ptr [rsp + 32], 3; mov qword ptr [rsp + 40], 0x80; mov qword ptr [rsp + 48], 0
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_cf1:
    cmp rax, -1; je 8f
    mov rbx, rax; mov dword ptr [rsp + 56], 0
    mov rcx, rbx; mov rdx, r12; mov r8d, r13d; lea r9, [rsp + 56]; mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_rf:
    mov r14d, dword ptr [rsp + 56]
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_ch1:
    mov rax, r14; jmp 9f
5:  mov rcx, rdi; mov edx, 0x40000000; xor r8d, r8d; xor r9d, r9d
    mov qword ptr [rsp + 32], 2; mov qword ptr [rsp + 40], 0x80; mov qword ptr [rsp + 48], 0
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_cf2:
    cmp rax, -1; je 8f
    mov rbx, rax; mov dword ptr [rsp + 56], 0
    mov rcx, rbx; mov rdx, r12; mov r8d, r13d; lea r9, [rsp + 56]; mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_wf:
    mov r14d, dword ptr [rsp + 56]
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwfraw_p_ch2:
    mov rax, r14; jmp 9f
8:  mov rax, -1
9:  lea rsp, [rbp - 32]
    pop r14; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_fs_raw_end:

# fs.exists(rdi=path) -> rax=0/1
.Lwin_fs_ex_start:
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    mov rcx, rdi
    .byte 0xFF, 0x15
    .long 0
.Lwfex_p_gfa:
    cmp eax, -1
    setne al
    movzx eax, al
    mov rsp, rbp
    pop rbp
    ret
.Lwin_fs_ex_end:

# fs.remove(rdi=path, rsi=out_res) -> rax=out_res
.Lwin_fs_rm_start:
    push rbp
    mov rbp, rsp
    push r12
    mov r12, rsi
    and rsp, -16
    sub rsp, 32
    mov rcx, rdi
    .byte 0xFF, 0x15
    .long 0
.Lwfrm_p_df:
    test eax, eax
    jz 1f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 9f
1:  .byte 0xFF, 0x15
    .long 0
.Lwfrm_p_gle:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    lea rsp, [rbp - 8]
    pop r12
    pop rbp
    ret
.Lwin_fs_rm_end:

# os.argc() on Windows: count whitespace/quoted tokens in GetCommandLineA()
.Lwin_os_ac_start:
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    .byte 0xFF, 0x15
    .long 0
.Lwoac_p_gcl:
    mov rsi, rax
    xor eax, eax
1:  mov dl, byte ptr [rsi]
    test dl, dl
    jz 5f
    cmp dl, 32
    je 2f
    cmp dl, 9
    je 2f
    inc rax
    cmp dl, 34                              # '"'
    jne 3f
    inc rsi
21: mov dl, byte ptr [rsi]
    test dl, dl
    jz 5f
    inc rsi
    cmp dl, 34
    jne 21b
    jmp 1b
3:  mov dl, byte ptr [rsi]
    test dl, dl
    jz 5f
    cmp dl, 32
    je 1b
    cmp dl, 9
    je 1b
    inc rsi
    jmp 3b
2:  inc rsi
    jmp 1b
5:  mov rsp, rbp
    pop rbp
    ret
.Lwin_os_ac_end:

# os.arg(rdi=index, rsi=out_opt) on Windows: extract token index from GetCommandLineA()
.Lwin_os_ag_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi                            # target index
    mov r13, rsi                            # out_opt
    and rsp, -16
    sub rsp, 32
    test r12, r12
    js 8f
    .byte 0xFF, 0x15
    .long 0
.Lwoag_p_gcl:
    mov rbx, rax
    xor ecx, ecx                            # cur index
1:  mov dl, byte ptr [rbx]
    test dl, dl
    jz 8f
    cmp dl, 32
    je 2f
    cmp dl, 9
    je 2f
    xor r8d, r8d                            # quoted flag
    cmp dl, 34
    jne 3f
    mov r8d, 1
    inc rbx
3:  mov r14, rbx                            # token start
4:  mov dl, byte ptr [rbx]
    test dl, dl
    jz 5f
    test r8d, r8d
    jz 41f
    cmp dl, 34
    je 5f
    inc rbx
    jmp 4b
41: cmp dl, 32
    je 5f
    cmp dl, 9
    je 5f
    inc rbx
    jmp 4b
5:  cmp rcx, r12
    je 6f
    test r8d, r8d
    jz 51f
    cmp byte ptr [rbx], 34
    jne 51f
    inc rbx
51: inc rcx
    jmp 1b
2:  inc rbx
    jmp 1b
6:  mov rcx, rbx
    sub rcx, r14                            # token len
    lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8
    .long 0
.Lwoag_p_al:
    pop rcx
    mov rdi, rax
    mov rsi, r14
    push rax
    rep movsb
    mov byte ptr [rdi], 0
    pop rax
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], rax
    jmp 9f
8:  mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], 0
9:  mov rax, r13
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_os_ag_end:

# os.env(rdi=name, rsi=out_opt) on Windows: GetEnvironmentVariableA
.Lwin_os_ev_start:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                            # name
    mov r13, rsi                            # out_opt
    and rsp, -16
    sub rsp, 32
    mov rcx, r12
    xor edx, edx
    xor r8d, r8d
    .byte 0xFF, 0x15
    .long 0
.Lwoev_p_ge1:
    test eax, eax
    jz 8f
    mov r14d, eax                           # needed size incl NUL
    mov edi, eax
    .byte 0xE8
    .long 0
.Lwoev_p_al:
    mov r15, rax                            # save buf across GetEnvironmentVariableA
    mov rcx, r12
    mov rdx, r15
    mov r8d, r14d
    .byte 0xFF, 0x15
    .long 0
.Lwoev_p_ge2:
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], r15
    jmp 9f
8:  mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], 0
9:  mov rax, r13
    lea rsp, [rbp - 32]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret
.Lwin_os_ev_end:

# os.nowMs() on Windows: GetTickCount64()
.Lwin_os_nm_start:
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    .byte 0xFF, 0x15
    .long 0
.Lwonm_p_gtc:
    mov rsp, rbp
    pop rbp
    ret
.Lwin_os_nm_end:

# os.exit(rdi=code) on Windows: ExitProcess(ecx)
.Lwin_os_ex_start:
    and rsp, -16
    sub rsp, 32
    mov ecx, edi
    .byte 0xFF, 0x15
    .long 0
.Lwoex_p_ep:
.Lwin_os_ex_end:

# --- Extended "fs" & "os" Runtime Helpers (v0.8: dirs, stat, pid, sleepMs, cwd, chdir, exec, execOutput) ---

# HELPER_FS_PATH_OP(rdi=p1, rsi=p2, rdx=out_res, ecx=op: 0=mkdir, 1=rmdir, 2=rename, 3=chdir) -> rax=out_res
.Llin_fs_path_start:
    mov r8, rdx
    cmp ecx, 0; je 0f
    cmp ecx, 1; je 1f
    cmp ecx, 2; je 2f
    mov eax, 80                             # SYS_chdir
    jmp 4f
0:  mov esi, 0755
    mov eax, 83                             # SYS_mkdir
    jmp 4f
1:  mov eax, 84                             # SYS_rmdir
    jmp 4f
2:  mov eax, 82                             # SYS_rename
4:  syscall
    test rax, rax
    js 5f
    mov qword ptr [r8], 0
    mov qword ptr [r8 + 8], 0
    mov rax, r8
    ret
5:  neg rax
    mov qword ptr [r8], 1
    mov qword ptr [r8 + 8], rax
    mov rax, r8
    ret
.Llin_fs_path_end:

.Lmac_fs_path_start:
    mov r8, rdx
    cmp ecx, 0; je 0f
    cmp ecx, 1; je 1f
    cmp ecx, 2; je 2f
    mov eax, 0x0200000C                     # macOS chdir
    jmp 4f
0:  mov esi, 0755
    mov eax, 0x02000088                     # macOS mkdir
    jmp 4f
1:  mov eax, 0x02000089                     # macOS rmdir
    jmp 4f
2:  mov eax, 0x02000080                     # macOS rename
4:  syscall
    jc 5f
    mov qword ptr [r8], 0
    mov qword ptr [r8 + 8], 0
    mov rax, r8
    ret
5:  mov qword ptr [r8], 1
    mov qword ptr [r8 + 8], rax
    mov rax, r8
    ret
.Lmac_fs_path_end:

.Lwin_fs_path_start:
    push rbp
    mov rbp, rsp
    push r12
    mov r12, rdx
    and rsp, -16
    sub rsp, 32
    cmp ecx, 0; je 0f
    cmp ecx, 1; je 1f
    cmp ecx, 2; je 2f
    mov rcx, rdi
    .byte 0xFF, 0x15; .long 0
.Lwfpo_p_cd:
    jmp 4f
0:  mov rcx, rdi
    xor edx, edx
    .byte 0xFF, 0x15; .long 0
.Lwfpo_p_mk:
    jmp 4f
1:  mov rcx, rdi
    .byte 0xFF, 0x15; .long 0
.Lwfpo_p_rm:
    jmp 4f
2:  mov rcx, rdi
    mov rdx, rsi
    .byte 0xFF, 0x15; .long 0
.Lwfpo_p_mv:
4:  test eax, eax
    jz 5f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 9f
5:  .byte 0xFF, 0x15; .long 0
.Lwfpo_p_gle:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
9:  mov rax, r12
    lea rsp, [rbp - 8]
    pop r12
    pop rbp
    ret
.Lwin_fs_path_end:

# HELPER_FS_STAT_OP(rdi=path, rsi=out_res, edx=op: 0=isDir, 1=isFile, 2=fileSize) -> rax
.Llin_fs_stat_start:
    push r12
    push r13
    sub rsp, 152                            # struct stat (144B) + align
    mov r12, rsi
    mov r13d, edx
    mov rsi, rsp
    mov eax, 4                              # SYS_stat
    syscall
    test rax, rax
    js 8f
    cmp r13d, 2; je 2f
    mov eax, dword ptr [rsp + 24]           # st_mode
    and eax, 0xF000
    cmp r13d, 0; je 0f
    cmp eax, 0x8000                         # S_IFREG
    sete al
    movzx eax, al
    jmp 9f
0:  cmp eax, 0x4000                         # S_IFDIR
    sete al
    movzx eax, al
    jmp 9f
2:  mov rax, qword ptr [rsp + 48]           # st_size
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
8:  cmp r13d, 2; jne 81f
    neg rax
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
81: xor eax, eax
9:  add rsp, 152
    pop r13
    pop r12
    ret
.Llin_fs_stat_end:

.Lmac_fs_stat_start:
    push r12
    push r13
    sub rsp, 152
    mov r12, rsi
    mov r13d, edx
    mov rsi, rsp
    mov eax, 0x02000152                     # macOS stat64
    syscall
    jc 8f
    cmp r13d, 2; je 2f
    movzx eax, word ptr [rsp + 4]           # st_mode
    and eax, 0xF000
    cmp r13d, 0; je 0f
    cmp eax, 0x8000
    sete al
    movzx eax, al
    jmp 9f
0:  cmp eax, 0x4000
    sete al
    movzx eax, al
    jmp 9f
2:  mov rax, qword ptr [rsp + 96]           # st_size
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
8:  cmp r13d, 2; jne 81f
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
81: xor eax, eax
9:  add rsp, 152
    pop r13
    pop r12
    ret
.Lmac_fs_stat_end:

.Lwin_fs_stat_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    mov r12, rsi
    mov r13d, edx
    and rsp, -16
    sub rsp, 64
    cmp r13d, 2; je 2f
    mov rcx, rdi
    .byte 0xFF, 0x15; .long 0
.Lwfso_p_gfa:
    cmp eax, -1; je 81f
    and eax, 0x10                           # FILE_ATTRIBUTE_DIRECTORY
    cmp r13d, 0; je 0f
    test eax, eax
    setz al
    movzx eax, al
    jmp 9f
0:  test eax, eax
    setnz al
    movzx eax, al
    jmp 9f
2:  mov rcx, rdi
    mov edx, 0x80000000                     # GENERIC_READ
    mov r8d, 1                              # FILE_SHARE_READ
    xor r9d, r9d
    mov qword ptr [rsp + 32], 3             # OPEN_EXISTING
    mov qword ptr [rsp + 40], 0x80
    mov qword ptr [rsp + 48], 0
    .byte 0xFF, 0x15; .long 0
.Lwfso_p_cf:
    cmp rax, -1; je 8f
    mov rbx, rax
    mov dword ptr [rsp + 56], 0
    mov rcx, rbx
    lea rdx, [rsp + 56]
    .byte 0xFF, 0x15; .long 0
.Lwfso_p_gfs:
    mov r13d, eax
    mov eax, dword ptr [rsp + 56]
    shl rax, 32
    or r13, rax
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwfso_p_ch:
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], r13
    mov rax, r12
    jmp 9f
8:  .byte 0xFF, 0x15; .long 0
.Lwfso_p_gle:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    mov rax, r12
    jmp 9f
81: xor eax, eax
9:  lea rsp, [rbp - 24]
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_fs_stat_end:

# HELPER_FS_LIST_DIR(rdi=path, rsi=out_vec) -> rax=out_vec (Vec<str>)
.Llin_fs_ld_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 4104                           # 4096B dirent buf + 8B align
    mov r12, rsi
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    mov qword ptr [r12 + 16], 0
    mov esi, 0x10000                        # O_RDONLY | O_DIRECTORY
    xor edx, edx
    mov eax, 2                              # SYS_open
    syscall
    test rax, rax
    js .Llfld_done
    mov rbx, rax
.Llfld_read:
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 4096
    mov eax, 217                            # SYS_getdents64
    syscall
    test rax, rax
    jle .Llfld_close
    mov r13, rax
    xor r14d, r14d
.Llfld_ent:
    cmp r14, r13
    jae .Llfld_read
    movzx eax, word ptr [rsp + r14 + 16]    # d_reclen
    test eax, eax
    jz .Llfld_read
    lea r15, [rsp + r14 + 19]               # d_name
    add r14, rax
    cmp byte ptr [r15], '.'
    jne .Llfld_add
    cmp byte ptr [r15 + 1], 0
    je .Llfld_ent
    cmp byte ptr [r15 + 1], '.'
    jne .Llfld_add
    cmp byte ptr [r15 + 2], 0
    je .Llfld_ent
.Llfld_add:
    xor ecx, ecx
1:  cmp byte ptr [r15 + rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Llfld_p_sa:
    pop rcx
    inc rcx
    mov rdi, rax
    mov rsi, r15
    push rax
    rep movsb
    pop rsi                                 # entry str
    mov rdi, r12
    mov edx, 8
    .byte 0xE8; .long 0
.Llfld_p_vp:
    jmp .Llfld_ent
.Llfld_close:
    mov rdi, rbx
    mov eax, 3                              # SYS_close
    syscall
.Llfld_done:
    mov rax, r12
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Llin_fs_ld_end:

.Lmac_fs_ld_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 4120                           # [rsp..4095]=buf, [rsp+4096]=basep
    mov r12, rsi
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    mov qword ptr [r12 + 16], 0
    mov esi, 0x100000                       # macOS O_RDONLY | O_DIRECTORY
    xor edx, edx
    mov eax, 0x02000005                     # macOS open
    syscall
    jc .Lmfld_done
    mov rbx, rax
    mov qword ptr [rsp + 4096], 0
.Lmfld_read:
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 4096
    lea r10, [rsp + 4096]
    mov eax, 0x02000158                     # macOS getdirentries64
    syscall
    jc .Lmfld_close
    test rax, rax
    jle .Lmfld_close
    mov r13, rax
    xor r14d, r14d
.Lmfld_ent:
    cmp r14, r13
    jae .Lmfld_read
    movzx eax, word ptr [rsp + r14 + 16]    # d_reclen
    test eax, eax
    jz .Lmfld_read
    lea r15, [rsp + r14 + 21]               # d_name (macOS 64-bit dirent)
    add r14, rax
    cmp byte ptr [r15], '.'
    jne .Lmfld_add
    cmp byte ptr [r15 + 1], 0
    je .Lmfld_ent
    cmp byte ptr [r15 + 1], '.'
    jne .Lmfld_add
    cmp byte ptr [r15 + 2], 0
    je .Lmfld_ent
.Lmfld_add:
    xor ecx, ecx
1:  cmp byte ptr [r15 + rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Lmfld_p_sa:
    pop rcx
    inc rcx
    mov rdi, rax
    mov rsi, r15
    push rax
    rep movsb
    pop rsi
    mov rdi, r12
    mov edx, 8
    .byte 0xE8; .long 0
.Lmfld_p_vp:
    jmp .Lmfld_ent
.Lmfld_close:
    mov rdi, rbx
    mov eax, 0x02000006                     # macOS close
    syscall
.Lmfld_done:
    mov rax, r12
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lmac_fs_ld_end:

.Lwin_fs_ld_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 416
    and rsp, -16                            # rsp%16==0, [rsp+32..351]=WIN32_FIND_DATAA (320B)
    mov r12, rsi
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    mov qword ptr [r12 + 16], 0
    mov r14, rdi                            # path
    xor ecx, ecx
1:  cmp byte ptr [r14 + rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  lea rdi, [rcx + 3]                      # path + "\\*\0"
    push rcx
    .byte 0xE8; .long 0
.Lwfld_p_sa1:
    pop rcx
    mov r13, rax
    mov rdi, rax
    mov rsi, r14
    rep movsb
    mov byte ptr [rdi], 92                  # '\\'
    mov byte ptr [rdi + 1], '*'
    mov byte ptr [rdi + 2], 0
    mov rcx, r13
    lea rdx, [rsp + 32]
    .byte 0xFF, 0x15; .long 0
.Lwfld_p_ff:
    cmp rax, -1
    je .Lwfld_done
    mov rbx, rax
.Lwfld_ent:
    lea r15, [rsp + 32 + 44]                # cFileName
    cmp byte ptr [r15], '.'
    jne .Lwfld_add
    cmp byte ptr [r15 + 1], 0
    je .Lwfld_next
    cmp byte ptr [r15 + 1], '.'
    jne .Lwfld_add
    cmp byte ptr [r15 + 2], 0
    je .Lwfld_next
.Lwfld_add:
    xor ecx, ecx
3:  cmp byte ptr [r15 + rcx], 0
    je 4f
    inc rcx
    jmp 3b
4:  lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Lwfld_p_sa2:
    pop rcx
    inc rcx
    mov rdi, rax
    mov rsi, r15
    push rax
    rep movsb
    pop rsi
    mov rdi, r12
    mov edx, 8
    .byte 0xE8; .long 0
.Lwfld_p_vp:
.Lwfld_next:
    mov rcx, rbx
    lea rdx, [rsp + 32]
    .byte 0xFF, 0x15; .long 0
.Lwfld_p_fn:
    test eax, eax
    jnz .Lwfld_ent
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwfld_p_fc:
.Lwfld_done:
    mov rax, r12
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_fs_ld_end:

# HELPER_OS_MISC(rdi=arg0, esi=op: 0=pid, 1=sleepMs, 2=cwd) -> rax
.Llin_os_misc_start:
    cmp esi, 0; je 0f
    cmp esi, 1; je 1f
    # op == 2: cwd()
    push rbp
    mov rbp, rsp
    sub rsp, 4096
    mov rdi, rsp
    mov esi, 4096
    mov eax, 79                             # SYS_getcwd
    syscall
    test rax, rax
    jle 21f
    xor ecx, ecx
20: cmp byte ptr [rsp + rcx], 0
    je 22f
    inc rcx
    jmp 20b
21: xor ecx, ecx
22: lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Llom_p_sa:
    pop rcx
    mov rdi, rax
    lea rsi, [rsp]
    push rax
    rep movsb
    mov byte ptr [rdi], 0
    pop rax
    leave
    ret
0:  mov eax, 39                             # SYS_getpid
    syscall
    ret
1:  test rdi, rdi
    jle 19f
    sub rsp, 24
    mov rax, rdi
    xor edx, edx
    mov ecx, 1000
    div rcx
    imul rdx, rdx, 1000000
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov rdi, rsp
    xor esi, esi
    mov eax, 35                             # SYS_nanosleep
    syscall
    add rsp, 24
19: ret
.Llin_os_misc_end:

.Lmac_os_misc_start:
    cmp esi, 0; je 0f
    cmp esi, 1; je 1f
    # op == 2: cwd() via open(".") + fcntl(fd, F_GETPATH=50, buf)
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 1048
    lea rdi, [rip + .Lmom_dot]
    xor esi, esi
    xor edx, edx
    mov eax, 0x02000005                     # macOS open
    syscall
    jc 21f
    mov rbx, rax
    mov rdi, rbx
    mov esi, 50                             # F_GETPATH
    mov rdx, rsp
    mov eax, 0x0200005C                     # macOS fcntl
    syscall
    pushfq
    mov rdi, rbx
    mov eax, 0x02000006                     # macOS close
    syscall
    popfq
    jc 21f
    xor ecx, ecx
20: cmp byte ptr [rsp + rcx], 0
    je 22f
    inc rcx
    jmp 20b
21: xor ecx, ecx
22: lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Lmom_p_sa:
    pop rcx
    mov rdi, rax
    mov rsi, rsp
    push rax
    rep movsb
    mov byte ptr [rdi], 0
    pop rax
    lea rsp, [rbp - 8]
    pop rbx
    pop rbp
    ret
0:  mov eax, 0x02000014                     # macOS getpid
    syscall
    ret
1:  test rdi, rdi
    jle 19f
    sub rsp, 24
    mov rax, rdi
    xor edx, edx
    mov ecx, 1000
    div rcx
    imul edx, edx, 1000
    mov qword ptr [rsp], rax
    mov dword ptr [rsp + 8], edx
    mov dword ptr [rsp + 12], 0
    xor edi, edi
    xor esi, esi
    xor edx, edx
    xor r10d, r10d
    mov r8, rsp
    mov eax, 0x0200005D                     # macOS select
    syscall
    add rsp, 24
19: ret
.Lmom_dot: .asciz "."
.Lmac_os_misc_end:

.Lwin_os_misc_start:
    cmp esi, 0; je 0f
    cmp esi, 1; je 1f
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 2080                           # < 4KB, aligned 16
    mov ecx, 2048
    lea rdx, [rsp + 32]
    .byte 0xFF, 0x15; .long 0
.Lwom_p_cwd:
    mov ecx, eax
    lea rdi, [rcx + 1]
    push rcx
    .byte 0xE8; .long 0
.Lwom_p_sa:
    pop rcx
    mov rdi, rax
    lea rsi, [rsp + 32]
    push rax
    rep movsb
    mov byte ptr [rdi], 0
    pop rax
    leave
    ret
0:  push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    .byte 0xFF, 0x15; .long 0
.Lwom_p_pid:
    leave
    ret
1:  test rdi, rdi
    jle 19f
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    mov ecx, edi
    .byte 0xFF, 0x15; .long 0
.Lwom_p_slp:
    leave
19: ret
.Lwin_os_misc_end:

# HELPER_OS_EXEC(rdi=cmd, rsi=out_res, edx=op: 0=exec, 1=execOutput) -> rax
.Llin_os_exec_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 4216                           # 5*8+4216=4256 (rsp%16==0)
    # [rbp-48]=pipe_fds[2], [rbp-56]=wstatus, [rbp-88..rbp-65]=sb(24B), [rbp-120..rbp-89]=argv[4], [rsp..rsp+4096]=chunk
    mov r12, rdi                            # cmd
    mov r13, rsi                            # out_res
    mov r14d, edx                           # op
    test r14d, r14d
    jz .Lloe_fork
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 80], 0
    mov qword ptr [rbp - 72], 0
    lea rdi, [rbp - 48]
    mov eax, 22                             # SYS_pipe
    syscall
    test rax, rax
    js .Lloe_err
.Lloe_fork:
    mov eax, 57                             # SYS_fork
    syscall
    test rax, rax
    js .Lloe_fork_fail
    jnz .Lloe_parent
    # Child: redirect stdout if op==1, then execve("/bin/sh", ["/bin/sh", "-c", cmd, NULL], envp)
    test r14d, r14d
    jz 1f
    mov edi, dword ptr [rbp - 48]           # rd_fd
    mov eax, 3                              # SYS_close
    syscall
    mov edi, dword ptr [rbp - 44]           # wr_fd
    mov esi, 1                              # stdout
    mov eax, 33                             # SYS_dup2
    syscall
    mov edi, dword ptr [rbp - 44]
    mov eax, 3                              # SYS_close
    syscall
1:  lea rdi, [rip + .Lloe_sh]
    lea rax, [rip + .Lloe_c]
    mov qword ptr [rbp - 120], rdi
    mov qword ptr [rbp - 112], rax
    mov qword ptr [rbp - 104], r12
    mov qword ptr [rbp - 96], 0
    lea rsi, [rbp - 120]
.Lloe_bss:
    lea rax, [rip + 0]                      # patched to bss
    mov rdx, qword ptr [rax + 16]           # saved envp
    mov eax, 59                             # SYS_execve
    syscall
    mov edi, 127
    mov eax, 231                            # SYS_exit_group
    syscall
.Lloe_parent:
    mov rbx, rax                            # child pid
    test r14d, r14d
    jz .Lloe_wait
    mov edi, dword ptr [rbp - 44]           # close wr_fd
    mov eax, 3
    syscall
.Lloe_rd:
    mov edi, dword ptr [rbp - 48]           # rd_fd
    mov rsi, rsp
    mov edx, 4096
    xor eax, eax                            # SYS_read
    syscall
    test rax, rax
    jle .Lloe_rd_done
    mov byte ptr [rsp + rax], 0
    lea rdi, [rbp - 88]                     # &sb
    mov rsi, rsp
    .byte 0xE8; .long 0
.Lloe_p_sba:
    jmp .Lloe_rd
.Lloe_rd_done:
    mov edi, dword ptr [rbp - 48]           # close rd_fd
    mov eax, 3
    syscall
.Lloe_wait:
    mov rdi, rbx
    lea rsi, [rbp - 56]
    xor edx, edx
    xor r10d, r10d
    mov eax, 61                             # SYS_wait4
    syscall
    mov eax, dword ptr [rbp - 56]
    mov ecx, eax
    and ecx, 0x7F
    jnz 2f
    shr eax, 8
    and eax, 0xFF
    jmp 3f
2:  lea eax, [rcx + 128]
3:  test r14d, r14d
    jz .Lloe_done
    mov r15, rax                            # exit code
    test r15, r15
    jnz .Lloe_out_err
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lloe_p_sbt:
    mov r12, rax
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lloe_p_vf1:
    mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], r12
    mov rax, r13
    jmp .Lloe_done
.Lloe_out_err:
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lloe_p_vf2:
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], r15
    mov rax, r13
    jmp .Lloe_done
.Lloe_fork_fail:
    test r14d, r14d
    jz .Lloe_err
    mov edi, dword ptr [rbp - 48]; mov eax, 3; syscall
    mov edi, dword ptr [rbp - 44]; mov eax, 3; syscall
.Lloe_err:
    mov rax, -1
    test r14d, r14d
    jz .Lloe_done
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], rax
    mov rax, r13
.Lloe_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lloe_sh: .asciz "/bin/sh"
.Lloe_c:  .asciz "-c"
.Llin_os_exec_end:

.Lmac_os_exec_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 4216
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    test r14d, r14d
    jz .Lmoe_fork
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 80], 0
    mov qword ptr [rbp - 72], 0
    mov eax, 0x0200002A                     # macOS pipe() -> eax=rd, edx=wr
    syscall
    jc .Lmoe_err
    mov dword ptr [rbp - 48], eax
    mov dword ptr [rbp - 44], edx
.Lmoe_fork:
    mov eax, 0x02000002                     # macOS fork() -> child has edx!=0
    syscall
    jc .Lmoe_fork_fail
    test edx, edx
    jz .Lmoe_parent
    test r14d, r14d
    jz 1f
    mov edi, dword ptr [rbp - 48]; mov eax, 0x02000006; syscall
    mov edi, dword ptr [rbp - 44]; mov esi, 1; mov eax, 0x0200005A; syscall
    mov edi, dword ptr [rbp - 44]; mov eax, 0x02000006; syscall
1:  lea rdi, [rip + .Lmoe_sh]
    lea rax, [rip + .Lmoe_c]
    mov qword ptr [rbp - 120], rdi
    mov qword ptr [rbp - 112], rax
    mov qword ptr [rbp - 104], r12
    mov qword ptr [rbp - 96], 0
    lea rsi, [rbp - 120]
.Lmoe_bss:
    lea rax, [rip + 0]
    mov rdx, qword ptr [rax + 16]
    mov eax, 0x0200003B                     # macOS execve
    syscall
    mov edi, 127
    mov eax, 0x02000001                     # macOS _exit
    syscall
.Lmoe_parent:
    mov rbx, rax
    test r14d, r14d
    jz .Lmoe_wait
    mov edi, dword ptr [rbp - 44]; mov eax, 0x02000006; syscall
.Lmoe_rd:
    mov edi, dword ptr [rbp - 48]
    mov rsi, rsp
    mov edx, 4096
    mov eax, 0x02000003                     # macOS read
    syscall
    jc .Lmoe_rd_done
    test rax, rax
    jle .Lmoe_rd_done
    mov byte ptr [rsp + rax], 0
    lea rdi, [rbp - 88]
    mov rsi, rsp
    .byte 0xE8; .long 0
.Lmoe_p_sba:
    jmp .Lmoe_rd
.Lmoe_rd_done:
    mov edi, dword ptr [rbp - 48]; mov eax, 0x02000006; syscall
.Lmoe_wait:
    mov rdi, rbx
    lea rsi, [rbp - 56]
    xor edx, edx
    xor r10d, r10d
    mov eax, 0x02000007                     # macOS wait4
    syscall
    mov eax, dword ptr [rbp - 56]
    mov ecx, eax
    and ecx, 0x7F
    jnz 2f
    shr eax, 8
    and eax, 0xFF
    jmp 3f
2:  lea eax, [rcx + 128]
3:  test r14d, r14d
    jz .Lmoe_done
    mov r15, rax
    test r15, r15
    jnz .Lmoe_out_err
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lmoe_p_sbt:
    mov r12, rax
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lmoe_p_vf1:
    mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], r12
    mov rax, r13
    jmp .Lmoe_done
.Lmoe_out_err:
    lea rdi, [rbp - 88]
    .byte 0xE8; .long 0
.Lmoe_p_vf2:
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], r15
    mov rax, r13
    jmp .Lmoe_done
.Lmoe_fork_fail:
    test r14d, r14d
    jz .Lmoe_err
    mov edi, dword ptr [rbp - 48]; mov eax, 0x02000006; syscall
    mov edi, dword ptr [rbp - 44]; mov eax, 0x02000006; syscall
.Lmoe_err:
    mov rax, -1
    test r14d, r14d
    jz .Lmoe_done
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], rax
    mov rax, r13
.Lmoe_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lmoe_sh: .asciz "/bin/sh"
.Lmoe_c:  .asciz "-c"
.Lmac_os_exec_end:

.Lwin_os_exec_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 1376
    and rsp, -16                            # rsp%16==0, < 4KB, disjoint from [rbp-1280]
    # [rbp-64..41]=sb(24B), [rbp-88..65]=pi(24B), [rbp-192..89]=si(104B), [rbp-216..193]=sa(24B)
    # [rbp-224]=hRd, [rbp-232]=hWr, [rbp-240]=exitCode/nRead, [rbp-1280..256]=chunk(1024B)
    mov r12, rdi                            # cmd
    mov r13, rsi                            # out_res
    mov r14d, edx                           # op
    # Build "cmd.exe /c " + cmd via HELPER_STR_ALLOC
    xor ecx, ecx
1:  cmp byte ptr [r12 + rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  lea rdi, [rcx + 12]
    push rcx
    .byte 0xE8; .long 0
.Lwoe_p_sa:
    pop rcx
    mov r15, rax                            # full cmdline
    mov rdi, rax
    lea rsi, [rip + .Lwoe_pfx]
    push rcx
    mov ecx, 11
    rep movsb
    pop rcx
    mov rsi, r12
    inc rcx
    rep movsb
    # Zero si (104B), pi (24B), sb (24B)
    lea rdi, [rbp - 192]
    xor eax, eax
    mov ecx, 19                             # 152 bytes = 19 qwords
    rep stosq
    mov dword ptr [rbp - 192], 104          # si.cb = 104
    test r14d, r14d
    jz .Lwoe_spawn
    mov dword ptr [rbp - 216], 24           # sa.nLength
    mov qword ptr [rbp - 208], 0
    mov dword ptr [rbp - 200], 1            # sa.bInheritHandle = TRUE
    lea rcx, [rbp - 224]                    # &hRd
    lea rdx, [rbp - 232]                    # &hWr
    lea r8, [rbp - 216]                     # &sa
    xor r9d, r9d
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_cp:
    test eax, eax
    jz .Lwoe_err
    mov rcx, qword ptr [rbp - 224]
    mov edx, 1                              # HANDLE_FLAG_INHERIT
    xor r8d, r8d
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_shi:
    mov dword ptr [rbp - 192 + 60], 0x100   # STARTF_USESTDHANDLES
    mov ecx, -10                            # STD_INPUT_HANDLE
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_gsh1:
    mov qword ptr [rbp - 192 + 80], rax
    mov rax, qword ptr [rbp - 232]
    mov qword ptr [rbp - 192 + 88], rax     # hStdOutput = hWr
    mov ecx, -12                            # STD_ERROR_HANDLE
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_gsh2:
    mov qword ptr [rbp - 192 + 96], rax
.Lwoe_spawn:
    xor ecx, ecx
    mov rdx, r15                            # lpCommandLine
    xor r8d, r8d
    xor r9d, r9d
    mov qword ptr [rsp + 0x20], r14         # bInheritHandles = op
    mov qword ptr [rsp + 0x28], 0
    mov qword ptr [rsp + 0x30], 0
    mov qword ptr [rsp + 0x38], 0
    lea rax, [rbp - 192]
    mov qword ptr [rsp + 0x40], rax         # &si
    lea rax, [rbp - 88]
    mov qword ptr [rsp + 0x48], rax         # &pi
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_cpr:
    test eax, eax
    jz .Lwoe_cpr_fail
    test r14d, r14d
    jz .Lwoe_wait
    mov rcx, qword ptr [rbp - 232]          # CloseHandle(hWr)
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch3:
.Lwoe_rd:
    mov dword ptr [rbp - 240], 0
    mov rcx, qword ptr [rbp - 224]          # hRd
    lea rdx, [rbp - 1280]
    mov r8d, 1023
    lea r9, [rbp - 240]
    mov qword ptr [rsp + 0x20], 0
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_rf:
    test eax, eax
    jz .Lwoe_rd_done
    mov eax, dword ptr [rbp - 240]
    test eax, eax
    jz .Lwoe_rd_done
    mov byte ptr [rbp - 1280 + rax], 0
    lea rdi, [rbp - 64]                     # &sb
    lea rsi, [rbp - 1280]
    .byte 0xE8; .long 0
.Lwoe_p_sba:
    jmp .Lwoe_rd
.Lwoe_rd_done:
    mov rcx, qword ptr [rbp - 224]          # CloseHandle(hRd)
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch4:
.Lwoe_wait:
    mov rcx, qword ptr [rbp - 88]           # pi.hProcess
    mov edx, 0xFFFFFFFF                     # INFINITE
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_wso:
    mov dword ptr [rbp - 240], 0
    mov rcx, qword ptr [rbp - 88]
    lea rdx, [rbp - 240]
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_gec:
    mov rcx, qword ptr [rbp - 88]
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch5:
    mov rcx, qword ptr [rbp - 80]           # pi.hThread
    .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch6:
    mov eax, dword ptr [rbp - 240]
    test r14d, r14d
    jz .Lwoe_done
    mov r15d, eax
    test r15d, r15d
    jnz .Lwoe_out_err
    lea rdi, [rbp - 64]
    .byte 0xE8; .long 0
.Lwoe_p_sbt:
    mov r12, rax
    lea rdi, [rbp - 64]
    .byte 0xE8; .long 0
.Lwoe_p_vf1:
    mov qword ptr [r13], 0
    mov qword ptr [r13 + 8], r12
    mov rax, r13
    jmp .Lwoe_done
.Lwoe_out_err:
    lea rdi, [rbp - 64]
    .byte 0xE8; .long 0
.Lwoe_p_vf2:
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], r15
    mov rax, r13
    jmp .Lwoe_done
.Lwoe_cpr_fail:
    test r14d, r14d
    jz .Lwoe_err
    mov rcx, qword ptr [rbp - 224]; .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch1:
    mov rcx, qword ptr [rbp - 232]; .byte 0xFF, 0x15; .long 0
.Lwoe_p_ch2:
.Lwoe_err:
    mov rax, -1
    test r14d, r14d
    jz .Lwoe_done
    mov qword ptr [r13], 1
    mov qword ptr [r13 + 8], rax
    mov rax, r13
.Lwoe_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwoe_pfx: .asciz "cmd.exe /c "
.Lwin_os_exec_end:

# --- Pure-ASM String Equality & POSIX Network Runtime Helpers (Linux x86_64 & macOS x86_64) ---
.Lrt_str_eq_start:
1:  mov al, byte ptr [rdi]
    mov dl, byte ptr [rsi]
    cmp al, dl
    jne 2f
    test al, al
    jz 3f
    inc rdi
    inc rsi
    jmp 1b
2:  xor eax, eax
    ret
3:  mov eax, 1
    ret
.Lrt_str_eq_end:

# __rt_str_alloc(rdi=size) -> rax. Immutable strings can escape through
# containers, returns and slices. Never relocate or recycle live storage.
# +0 lock, +8 cursor, +16 remaining. The first slab uses demand-zero BSS.
.Lrt_str_alloc_start:
    add rdi, 7
    jo .Lsa_bad
    and rdi, -8
    jle .Lsa_bad
.Lsa_bss:
    lea r8, [rip + 0]
.Lsa_lock:
    lock bts dword ptr [r8], 0
    jnc .Lsa_have
    pause
    jmp .Lsa_lock
.Lsa_have:
    mov rax, qword ptr [r8 + 8]
    test rax, rax
    jnz .Lsa_space
    lea rax, [r8 + 64]
    mov qword ptr [r8 + 16], 0x50000 - 64
.Lsa_space:
    cmp rdi, qword ptr [r8 + 16]
    jbe .Lsa_claim
    # Use a fresh byte vector for the next slab. Preserve the helper's
    # narrower clobber set even on the OS allocation path.
    push rdi
    push r8
    push rsi
    push rdx
    push rcx
    push r9
    push r10
    push r11
    push 0                                  # cap
    push 0                                  # len
    push 0                                  # data
    mov esi, 65536 - 16
    cmp rsi, rdi
    cmovb rsi, rdi
    mov rdi, rsp
    mov edx, 1
    .byte 0xE8; .long 0
.Lsa_grow:
    pop rax
    add rsp, 8
    pop rdi                                 # actual capacity
    pop r11
    pop r10
    pop r9
    pop rcx
    pop rdx
    pop rsi
    pop r8
    mov qword ptr [r8 + 16], rdi
    pop rdi
.Lsa_claim:
    sub qword ptr [r8 + 16], rdi
    add rdi, rax
    mov qword ptr [r8 + 8], rdi
    mov dword ptr [r8], 0
    ret
.Lsa_bad:
    ud2
.Lrt_str_alloc_end:

# __rt_str_len(rdi=s) -> rax=byte length
.Lrt_str_len_start:
    xor eax, eax
1:  cmp byte ptr [rdi + rax], 0
    je 2f
    inc rax
    jmp 1b
2:  ret
.Lrt_str_len_end:

# __rt_str_concat(rdi=s1, rsi=s2) -> rax=new NUL-terminated str
.Lrt_str_concat_start:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
1:  cmp byte ptr [r12 + rbx], 0
    je 2f
    inc rbx
    jmp 1b
2:  xor r14d, r14d
3:  cmp byte ptr [r13 + r14], 0
    je 4f
    inc r14
    jmp 3b
4:  lea rdi, [rbx + r14 + 1]
    .byte 0xE8; .long 0
.Lsc_p_alloc:
    mov rdx, rax
    mov rdi, rax
    mov rsi, r12
    mov rcx, rbx
    rep movsb
    mov rsi, r13
    mov rcx, r14
    rep movsb
    mov byte ptr [rdi], 0
    mov rax, rdx
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lrt_str_concat_end:

# __rt_str_slice(rdi=s, rsi=start, rdx=end) -> rax=new str (or 0 with rdx=bad_idx, rcx=len on OOB)
.Lrt_str_slice_start:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    .byte 0xE8; .long 0
.Lss_p_len:
    mov rbx, rax                            # len
    cmp r13, rbx
    ja .Lss_bad_start
    cmp r14, rbx
    ja .Lss_bad_end
    cmp r13, r14
    ja .Lss_bad_start
    mov rcx, r14
    sub rcx, r13                            # slice_len
    push rcx
    lea rdi, [rcx + 1]
    .byte 0xE8; .long 0
.Lss_p_alloc:
    pop rcx
    mov rdx, rax
    mov rdi, rax
    lea rsi, [r12 + r13]
    rep movsb
    mov byte ptr [rdi], 0
    mov rax, rdx
    jmp .Lss_out
.Lss_bad_start:
    mov rdx, r13
    mov rcx, rbx
    xor eax, eax
    jmp .Lss_out
.Lss_bad_end:
    mov rdx, r14
    mov rcx, rbx
    xor eax, eax
.Lss_out:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lrt_str_slice_end:

# __rt_str_starts(rdi=s, rsi=pfx) -> rax=0/1
.Lrt_str_starts_start:
1:  mov dl, byte ptr [rsi]
    test dl, dl
    jz 2f
    cmp byte ptr [rdi], dl
    jne 3f
    inc rdi
    inc rsi
    jmp 1b
2:  mov eax, 1
    ret
3:  xor eax, eax
    ret
.Lrt_str_starts_end:

# __rt_str_ends(rdi=s, rsi=sfx) -> rax=0/1
.Lrt_str_ends_start:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    .byte 0xE8; .long 0
.Lse_p_len1:
    mov rbx, rax
    mov rdi, r13
    .byte 0xE8; .long 0
.Lse_p_len2:
    cmp rax, rbx
    ja 3f
    sub rbx, rax
    lea rdi, [r12 + rbx]
    mov rsi, r13
1:  mov dl, byte ptr [rsi]
    test dl, dl
    jz 2f
    cmp byte ptr [rdi], dl
    jne 3f
    inc rdi
    inc rsi
    jmp 1b
2:  mov eax, 1
    jmp 4f
3:  xor eax, eax
4:  pop r13
    pop r12
    pop rbx
    ret
.Lrt_str_ends_end:

# __rt_str_indexof(rdi=hay, rsi=needle) -> rax=index or -1
.Lrt_str_indexof_start:
    cmp byte ptr [rsi], 0
    jne 1f
    xor eax, eax
    ret
1:  xor ecx, ecx
2:  mov r8, rcx
    xor r9d, r9d
3:  mov al, byte ptr [rsi + r9]
    test al, al
    jz 5f
    mov dl, byte ptr [rdi + r8]
    test dl, dl
    jz 6f
    cmp dl, al
    jne 4f
    inc r8
    inc r9
    jmp 3b
4:  inc rcx
    jmp 2b
5:  mov rax, rcx
    ret
6:  mov rax, -1
    ret
.Lrt_str_indexof_end:

# __rt_i64_to_str(rdi=val) -> rax=str
.Lrt_i64_to_str_start:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx
    push r12
    mov r12, rdi
    mov edi, 24
    .byte 0xE8; .long 0
.Li2s_p_alloc:
    mov rbx, rax
    mov rdi, rax
    mov rax, r12
    test rax, rax
    jns 1f
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax
1:  lea rcx, [rbp - 1]
    mov r9d, 10
2:  xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 2b
    inc rcx
3:  cmp rcx, rbp
    jae 4f
    mov al, byte ptr [rcx]
    mov byte ptr [rdi], al
    inc rcx
    inc rdi
    jmp 3b
4:  mov byte ptr [rdi], 0
    mov rax, rbx
    pop r12
    pop rbx
    leave
    ret
.Lrt_i64_to_str_end:

# __rt_u64_to_str(rdi=val) -> rax=str
.Lrt_u64_to_str_start:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx
    push r12
    mov r12, rdi
    mov edi, 24
    .byte 0xE8; .long 0
.Lu2s_p_alloc:
    mov rbx, rax
    mov rdi, rax
    mov rax, r12
    lea rcx, [rbp - 1]
    mov r9d, 10
2:  xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 2b
    inc rcx
3:  cmp rcx, rbp
    jae 4f
    mov al, byte ptr [rcx]
    mov byte ptr [rdi], al
    inc rcx
    inc rdi
    jmp 3b
4:  mov byte ptr [rdi], 0
    mov rax, rbx
    pop r12
    pop rbx
    leave
    ret
.Lrt_u64_to_str_end:

# __rt_f64_to_str(rdi=f64_bits) -> rax=str (exact same formatting as println(f64))
.Lrt_f64_to_str_start:
    push rbp
    mov rbp, rsp
    sub rsp, 80
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r15, rdi
    mov edi, 48
    .byte 0xE8; .long 0
.Lf2s_p_alloc:
    mov qword ptr [rbp - 72], rax           # save result str base
    mov r12, rax
    mov rax, r15
    mov rcx, rax
    shr rcx, 52
    and ecx, 0x7FF
    cmp ecx, 0x7FF
    jne .Lf2s_fin
    mov rdx, rax
    shl rdx, 12
    test rdx, rdx
    jz .Lf2s_inf
    mov dword ptr [r12], 0x004E614E
    add r12, 3
    jmp .Lf2s_done
.Lf2s_inf:
    test rax, rax
    jns 1f
    mov byte ptr [r12], '-'
    inc r12
1:  mov dword ptr [r12], 0x69666E49
    mov dword ptr [r12 + 4], 0x7974696E
    add r12, 8
    jmp .Lf2s_done
.Lf2s_fin:
    mov rcx, rax
    shl rcx, 1
    jz .Lf2s_zero
    test rax, rax
    jns 2f
    mov byte ptr [r12], '-'
    inc r12
    btr rax, 63
2:  movq xmm0, rax
    xor r13d, r13d
    xor r14d, r14d
    mov rax, 0x430C6BF526340000
    movq xmm1, rax
    ucomisd xmm0, xmm1
    jae .Lf2s_sci
    mov rax, 0x3F1A36E2EB1C432D
    movq xmm1, rax
    ucomisd xmm0, xmm1
    jae .Lf2s_fix
.Lf2s_sci:
    mov r14d, 1
    mov rax, 0x4024000000000000; movq xmm1, rax
    mov rax, 0x3FF0000000000000; movq xmm2, rax
    mov rax, 0x4202A05F20000000; movq xmm3, rax
    mov rax, 0x3DDB7CDFD9D7BDBB; movq xmm4, rax
.Lf2s_sd10:
    ucomisd xmm0, xmm3; jb .Lf2s_sd1
    divsd xmm0, xmm3; add r13d, 10; jmp .Lf2s_sd10
.Lf2s_sd1:
    ucomisd xmm0, xmm1; jb .Lf2s_su10
    divsd xmm0, xmm1; inc r13d; jmp .Lf2s_sd1
.Lf2s_su10:
    ucomisd xmm0, xmm4; jae .Lf2s_su1
    mulsd xmm0, xmm3; sub r13d, 10; jmp .Lf2s_su10
.Lf2s_su1:
    ucomisd xmm0, xmm2; jae .Lf2s_fix
    mulsd xmm0, xmm1; dec r13d; jmp .Lf2s_su1
.Lf2s_fix:
    cvttsd2si rbx, xmm0
    cvtsi2sd xmm1, rbx
    subsd xmm0, xmm1
    mov rax, 0x412E848000000000; movq xmm1, rax
    mulsd xmm0, xmm1
    mov rax, 0x3FE0000000000000; movq xmm1, rax
    addsd xmm0, xmm1
    cvttsd2si rax, xmm0
    cmp rax, 1000000
    jb 3f
    sub rax, 1000000
    inc rbx
    test r14d, r14d; jz 3f
    cmp rbx, 10; jb 3f
    mov ebx, 1; xor eax, eax; inc r13d
3:  push rax
    mov rax, rbx
    lea rcx, [rbp - 1]
    mov r9d, 10
4:  xor edx, edx; div r9; add dl, '0'
    mov byte ptr [rcx], dl; dec rcx; test rax, rax; jnz 4b
    inc rcx
5:  cmp rcx, rbp; jae 6f
    mov al, byte ptr [rcx]; mov byte ptr [r12], al
    inc rcx; inc r12; jmp 5b
6:  pop rax
    test rax, rax; jz .Lf2s_exp
    mov byte ptr [r12], '.'; inc r12
    lea rcx, [r12 + 5]; mov r8d, 6; mov r9d, 10
7:  xor edx, edx; div r9; add dl, '0'
    mov byte ptr [rcx], dl; dec rcx; dec r8d; jnz 7b
    add r12, 6
8:  cmp byte ptr [r12 - 1], '0'; jne .Lf2s_exp
    dec r12; jmp 8b
.Lf2s_exp:
    test r14d, r14d; jz .Lf2s_done
    mov byte ptr [r12], 'e'; inc r12
    mov byte ptr [r12], '+'
    test r13d, r13d; jns 9f
    mov byte ptr [r12], '-'; neg r13d
9:  inc r12
    mov eax, r13d
    cmp eax, 10; jae 10f
    mov byte ptr [r12], '0'; inc r12
10: lea rcx, [rbp - 1]; mov r9d, 10
11: xor edx, edx; div r9; add dl, '0'
    mov byte ptr [rcx], dl; dec rcx; test rax, rax; jnz 11b
    inc rcx
12: cmp rcx, rbp; jae .Lf2s_done
    mov al, byte ptr [rcx]; mov byte ptr [r12], al
    inc rcx; inc r12; jmp 12b
.Lf2s_zero:
    mov byte ptr [r12], '0'; inc r12
.Lf2s_done:
    mov byte ptr [r12], 0
    mov rax, qword ptr [rbp - 72]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
.Lrt_f64_to_str_end:

# __rt_str_parse_int(rdi=s, rsi=min, rdx=max, rcx=is_u, r8=out_res) -> rax=out_res
.Lrt_str_parse_int_start:
    xor r9d, r9d                            # neg flag
    movzx eax, byte ptr [rdi]
    cmp al, '-'
    jne 1f
    test rcx, rcx
    jnz .Lspi_err_inv
    mov r9d, 1
    inc rdi
    jmp 2f
1:  cmp al, '+'
    jne 2f
    inc rdi
2:  movzx eax, byte ptr [rdi]
    sub eax, '0'
    cmp eax, 9
    ja .Lspi_err_inv
    xor r10d, r10d                          # acc (u64)
    mov r11, 1844674407370955161            # u64.MAX / 10
3:  movzx eax, byte ptr [rdi]
    test eax, eax
    jz 4f
    sub eax, '0'
    cmp eax, 9
    ja .Lspi_err_inv
    cmp r10, r11
    ja .Lspi_err_ovf
    imul r10, r10, 10
    add r10, rax
    jc .Lspi_err_ovf
    inc rdi
    jmp 3b
4:  test rcx, rcx
    jnz .Lspi_chk_u
    test r9d, r9d
    jnz .Lspi_chk_neg
    cmp r10, rdx
    ja .Lspi_err_ovf
    mov rax, r10
    jmp .Lspi_ok
.Lspi_chk_u:
    cmp r10, rdx
    ja .Lspi_err_ovf
    mov rax, r10
    jmp .Lspi_ok
.Lspi_chk_neg:
    mov r11, rsi
    neg r11                                 # unsigned |min| (works for i64.MIN too!)
    cmp r10, r11
    ja .Lspi_err_ovf
    mov rax, r10
    neg rax
.Lspi_ok:
    mov qword ptr [r8], 0
    mov qword ptr [r8 + 8], rax
    mov rax, r8
    ret
.Lspi_err_inv:
    mov qword ptr [r8], 1
    lea rax, [rip + .Lspi_s_inv]
    mov qword ptr [r8 + 8], rax
    mov rax, r8
    ret
.Lspi_err_ovf:
    mov qword ptr [r8], 1
    lea rax, [rip + .Lspi_s_ovf]
    mov qword ptr [r8 + 8], rax
    mov rax, r8
    ret
.Lspi_s_inv: .asciz "invalid integer"
.Lspi_s_ovf: .asciz "integer overflow"
.Lrt_str_parse_int_end:

# --- Zero-Libc Dynamic Heap, Vec<T>, StringBuilder, str.split, and fs.readLine Helpers ---

# __rt_vec_grow(rdi=&vec, rsi=min_cap, rdx=elem_size) on Linux x86_64
.Llin_vec_grow_start:
    cmp qword ptr [rdi + 16], rsi
    jae 9f
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rdx
    mov rax, qword ptr [r12 + 16]
    shl rax, 1
    jc 8f
    cmp rax, rsi
    cmovb rax, rsi
    test rax, rax
    jnz 1f
    mov eax, 1
1:  test rax, rax
    js 8f
    imul rax, r13
    jo 8f
    add rax, 4111
    jo 8f
    and rax, -4096
    mov r14, rax                            # mapped_bytes
    xor edi, edi
    mov rsi, r14
    mov edx, 3                              # PROT_READ | PROT_WRITE
    mov r10d, 0x22                          # MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    mov eax, 9                              # SYS_mmap
    syscall
    test rax, rax
    jle 8f
    mov qword ptr [rax], r14
    mov qword ptr [rax + 8], 0
    lea r15, [rax + 16]                     # new_ptr
    mov rsi, qword ptr [r12]
    test rsi, rsi
    jz 2f
    mov rcx, qword ptr [r12 + 8]
    imul rcx, r13
    mov rdi, r15
    rep movsb
    mov rdi, qword ptr [r12]
    sub rdi, 16
    mov rsi, qword ptr [rdi]
    mov eax, 11                             # SYS_munmap
    syscall
2:  lea rax, [r14 - 16]
    xor edx, edx
    div r13
    mov qword ptr [r12], r15
    mov qword ptr [r12 + 16], rax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
9:  ret
8:  ud2                                     # invalid capacity or allocation failure
.Llin_vec_grow_end:

# __rt_vec_grow(rdi=&vec, rsi=min_cap, rdx=elem_size) on macOS x86_64
.Lmac_vec_grow_start:
    cmp qword ptr [rdi + 16], rsi
    jae 9f
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rdx
    mov rax, qword ptr [r12 + 16]
    shl rax, 1
    jc 8f
    cmp rax, rsi
    cmovb rax, rsi
    test rax, rax
    jnz 1f
    mov eax, 1
1:  test rax, rax
    js 8f
    imul rax, r13
    jo 8f
    add rax, 4111
    jo 8f
    and rax, -4096
    mov r14, rax
    xor edi, edi
    mov rsi, r14
    mov edx, 3
    mov r10d, 0x1002                        # MAP_PRIVATE | MAP_ANON
    mov r8, -1
    xor r9d, r9d
    mov eax, 0x020000C5                     # macOS mmap
    syscall
    jc 8f
    test rax, rax
    jle 8f
    mov qword ptr [rax], r14
    mov qword ptr [rax + 8], 0
    lea r15, [rax + 16]
    mov rsi, qword ptr [r12]
    test rsi, rsi
    jz 2f
    mov rcx, qword ptr [r12 + 8]
    imul rcx, r13
    mov rdi, r15
    rep movsb
    mov rdi, qword ptr [r12]
    sub rdi, 16
    mov rsi, qword ptr [rdi]
    mov eax, 0x02000049                     # macOS munmap
    syscall
2:  lea rax, [r14 - 16]
    xor edx, edx
    div r13
    mov qword ptr [r12], r15
    mov qword ptr [r12 + 16], rax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
9:  ret
8:  ud2                                     # invalid capacity or allocation failure
.Lmac_vec_grow_end:

# __rt_vec_grow(rdi=&vec, rsi=min_cap, rdx=elem_size) on Windows x86_64
.Lwin_vec_grow_start:
    cmp qword ptr [rdi + 16], rsi
    jae 9f
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    sub rsp, 32
    mov r12, rdi
    mov r13, rdx
    mov rax, qword ptr [r12 + 16]
    shl rax, 1
    jc 8f
    cmp rax, rsi
    cmovb rax, rsi
    test rax, rax
    jnz 1f
    mov eax, 1
1:  test rax, rax
    js 8f
    imul rax, r13
    jo 8f
    add rax, 4111
    jo 8f
    and rax, -4096
    mov r14, rax
    xor ecx, ecx
    mov rdx, r14
    mov r8d, 0x3000                         # MEM_COMMIT | MEM_RESERVE
    mov r9d, 4                              # PAGE_READWRITE
    .byte 0xFF, 0x15
    .long 0
.Lwvg_p_va:
    test rax, rax
    jle 8f
    mov qword ptr [rax], r14
    mov qword ptr [rax + 8], 0
    lea r15, [rax + 16]
    mov rsi, qword ptr [r12]
    test rsi, rsi
    jz 2f
    mov rcx, qword ptr [r12 + 8]
    imul rcx, r13
    mov rdi, r15
    rep movsb
    mov rcx, qword ptr [r12]
    sub rcx, 16
    xor edx, edx
    mov r8d, 0x8000                         # MEM_RELEASE
    .byte 0xFF, 0x15
    .long 0
.Lwvg_p_vf:
2:  lea rax, [r14 - 16]
    xor edx, edx
    div r13
    mov qword ptr [r12], r15
    mov qword ptr [r12 + 16], rax
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
9:  ret
8:  ud2                                     # invalid capacity or allocation failure
.Lwin_vec_grow_end:

# __rt_vec_free(rdi=&vec) on Linux x86_64 — preserves rax!
.Llin_vec_free_start:
    mov rsi, qword ptr [rdi]
    test rsi, rsi
    jz 1f
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    push rax
    lea rdi, [rsi - 16]
    mov rsi, qword ptr [rdi]
    mov eax, 11                             # SYS_munmap
    syscall
    pop rax
1:  ret
.Llin_vec_free_end:

# __rt_vec_free(rdi=&vec) on macOS x86_64 — preserves rax!
.Lmac_vec_free_start:
    mov rsi, qword ptr [rdi]
    test rsi, rsi
    jz 1f
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    push rax
    lea rdi, [rsi - 16]
    mov rsi, qword ptr [rdi]
    mov eax, 0x02000049                     # macOS munmap
    syscall
    pop rax
1:  ret
.Lmac_vec_free_end:

# __rt_vec_free(rdi=&vec) on Windows x86_64 — preserves rax!
.Lwin_vec_free_start:
    mov rsi, qword ptr [rdi]
    test rsi, rsi
    jz 1f
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    push rbp
    mov rbp, rsp
    push rax
    and rsp, -16
    sub rsp, 32
    lea rcx, [rsi - 16]
    xor edx, edx
    mov r8d, 0x8000                         # MEM_RELEASE
    .byte 0xFF, 0x15
    .long 0
.Lwvf_p_vf:
    mov rax, qword ptr [rbp - 8]
    mov rsp, rbp
    pop rbp
1:  ret
.Lwin_vec_free_end:

# __rt_vec_grow(rdi=&vec, rsi=min_cap, rdx=elem_size) on UEFI x86_64 (BootServices->AllocatePool/FreePool)
.Luefi_vec_grow_start:
    cmp qword ptr [rdi + 16], rsi
    jae 9f
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    sub rsp, 48                             # [rsp+0..31] MS x64 shadow, [rsp+32] new_raw out
    mov r12, rdi
    mov r13, rdx
    mov rax, qword ptr [rip + .Luvg_p_systab]
.Luvg_p_systab:
    mov rbx, qword ptr [rax + 0x60]         # SystemTable->BootServices
    mov rax, qword ptr [r12 + 16]
    shl rax, 1
    jc 8f
    cmp rax, rsi
    cmovb rax, rsi
    test rax, rax
    jnz 1f
    mov eax, 1
1:  test rax, rax
    js 8f
    imul rax, r13
    jo 8f
    add rax, 4111
    jo 8f
    and rax, -4096
    mov r14, rax
    mov qword ptr [rsp + 32], 0
    mov ecx, 2                              # EfiLoaderData
    mov rdx, r14
    lea r8,  [rsp + 32]
    call qword ptr [rbx + 0x40]             # BootServices->AllocatePool
    test rax, rax
    jnz 8f
    mov rax, qword ptr [rsp + 32]
    test rax, rax
    jz 8f
    # Zero-fill newly allocated pool buffer (matches mmap/VirtualAlloc zero-init for Map/Set)
    mov rdi, rax
    mov rcx, r14
    shr rcx, 3
    push rax
    xor eax, eax
    cld
    rep stosq
    pop rax
    mov qword ptr [rax], r14
    mov qword ptr [rax + 8], 0
    lea r15, [rax + 16]
    mov rsi, qword ptr [r12]
    test rsi, rsi
    jz 2f
    mov rcx, qword ptr [r12 + 8]
    imul rcx, r13
    mov rdi, r15
    rep movsb
    mov rcx, qword ptr [r12]
    sub rcx, 16
    call qword ptr [rbx + 0x48]             # BootServices->FreePool
2:  lea rax, [r14 - 16]
    xor edx, edx
    div r13
    mov qword ptr [r12], r15
    mov qword ptr [r12 + 16], rax
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
9:  ret
8:  ud2                                     # invalid capacity or allocation failure
.Luefi_vec_grow_end:

# __rt_vec_free(rdi=&vec) on UEFI x86_64 — preserves rax!
.Luefi_vec_free_start:
    mov rsi, qword ptr [rdi]
    test rsi, rsi
    jz 1f
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    push rbp
    mov rbp, rsp
    push rax
    and rsp, -16
    sub rsp, 32
    mov rax, qword ptr [rip + .Luvf_p_systab]
.Luvf_p_systab:
    mov rax, qword ptr [rax + 0x60]         # SystemTable->BootServices
    lea rcx, [rsi - 16]
    call qword ptr [rax + 0x48]             # BootServices->FreePool
    lea rsp, [rbp - 8]
    pop rax
    pop rbp
1:  ret
.Luefi_vec_free_end:

# __rt_vec_push(rdi=&vec, rsi=val, rdx=elem_size)
.Lrt_vec_push_start:
    mov r8, qword ptr [rdi + 8]
    cmp r8, qword ptr [rdi + 16]
    jb 1f
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    lea rsi, [r8 + 1]
    .byte 0xE8; .long 0
.Lvp_p_grow:
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    mov r8, qword ptr [rdi + 8]
    pop r13
    pop r12
    pop rbx
1:  mov rcx, qword ptr [rdi]
    mov rax, r8
    imul rax, rdx
    cmp edx, 8; je 2f
    cmp edx, 4; je 3f
    cmp edx, 2; je 4f
    mov byte ptr [rcx + rax], sil
    jmp 5f
4:  mov word ptr [rcx + rax], si
    jmp 5f
3:  mov dword ptr [rcx + rax], esi
    jmp 5f
2:  mov qword ptr [rcx + rax], rsi
5:  inc qword ptr [rdi + 8]
    ret
.Lrt_vec_push_end:

# __rt_vec_pop(rdi=&vec, rsi=&out_opt, rdx=elem_ty) -> rax=&out_opt
.Lrt_vec_pop_start:
    mov r8, qword ptr [rdi + 8]
    test r8, r8
    jz .Lvpop_none
    dec r8
    mov qword ptr [rdi + 8], r8
    mov rcx, qword ptr [rdi]
    cmp edx, TY_I8;   je .Lvpop_i8
    cmp edx, TY_I16;  je .Lvpop_i16
    cmp edx, TY_I32;  je .Lvpop_i32
    cmp edx, TY_BOOL; je .Lvpop_u8
    cmp edx, TY_U8;   je .Lvpop_u8
    cmp edx, TY_U16;  je .Lvpop_u16
    cmp edx, TY_U32;  je .Lvpop_u32
    cmp edx, TY_F32;  je .Lvpop_u32
    mov rax, qword ptr [rcx + r8 * 8]
    jmp .Lvpop_some
.Lvpop_i8:
    movsx rax, byte ptr [rcx + r8]
    jmp .Lvpop_some
.Lvpop_i16:
    movsx rax, word ptr [rcx + r8 * 2]
    jmp .Lvpop_some
.Lvpop_i32:
    movsxd rax, dword ptr [rcx + r8 * 4]
    jmp .Lvpop_some
.Lvpop_u8:
    movzx eax, byte ptr [rcx + r8]
    jmp .Lvpop_some
.Lvpop_u16:
    movzx eax, word ptr [rcx + r8 * 2]
    jmp .Lvpop_some
.Lvpop_u32:
    mov eax, dword ptr [rcx + r8 * 4]
.Lvpop_some:
    mov qword ptr [rsi], 1
    mov qword ptr [rsi + 8], rax
    mov rax, rsi
    ret
.Lvpop_none:
    mov qword ptr [rsi], 0
    mov qword ptr [rsi + 8], 0
    mov rax, rsi
    ret
.Lrt_vec_pop_end:

# __rt_sb_append(rdi=&sb, rsi=str)
.Lrt_sb_append_start:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov rdi, r12
    .byte 0xE8; .long 0
.Lsba_p_len:
    test rax, rax
    jz 9f
    mov r13, rax                            # slen
    mov rdx, qword ptr [rbx + 8]
    lea rsi, [rdx + r13 + 1]
    cmp rsi, qword ptr [rbx + 16]
    jbe 1f
    mov rdi, rbx
    mov edx, 1
    .byte 0xE8; .long 0
.Lsba_p_grow:
1:  mov rdi, qword ptr [rbx]
    add rdi, qword ptr [rbx + 8]
    mov rsi, r12
    mov rcx, r13
    rep movsb
    mov byte ptr [rdi], 0
    add qword ptr [rbx + 8], r13
9:  pop r13
    pop r12
    pop rbx
    ret
.Lrt_sb_append_end:

# __rt_sb_append_byte(rdi=&sb, rsi=u8)
.Lrt_sb_app_byte_start:
    mov r8, qword ptr [rdi + 8]
    lea r9, [r8 + 2]
    cmp r9, qword ptr [rdi + 16]
    jbe 1f
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov rsi, r9
    mov edx, 1
    .byte 0xE8; .long 0
.Lsbb_p_grow:
    mov rdi, rbx
    mov rsi, r12
    mov r8, qword ptr [rdi + 8]
    add rsp, 8
    pop r12
    pop rbx
1:  mov rcx, qword ptr [rdi]
    mov byte ptr [rcx + r8], sil
    mov byte ptr [rcx + r8 + 1], 0
    inc qword ptr [rdi + 8]
    ret
.Lrt_sb_app_byte_end:

# __rt_sb_append_int(rdi=&sb, rsi=i64)
.Lrt_sb_app_int_start:
    mov rcx, qword ptr [rdi + 8]
    lea rax, [rcx + 21]                     # sign, 19 digits and NUL
    cmp rax, qword ptr [rdi + 16]
    jbe .Lsbi_format
    push rdi
    push rsi
    push rcx
    mov rsi, rax
    mov edx, 1
    .byte 0xE8; .long 0
.Lsbi_p_grow:
    pop rcx
    pop rsi
    pop rdi
.Lsbi_format:
    mov r8, rdi
    mov rdi, qword ptr [r8]
    add rdi, rcx
    mov rax, rsi
    test rax, rax
    jns .Lsbi_unsigned
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax                                 # unsigned magnitude also fits for MIN
.Lsbi_unsigned:
    cmp rax, 10
    jb .Lsbi_last
    sub rsp, 24
    lea rsi, [rsp + 24]
    mov r9, 0xCCCCCCCCCCCCCCCD
.Lsbi_digit:
    mov rcx, rax
    mul r9
    shr rdx, 3
    lea rax, [rdx + rdx*4]
    add rax, rax
    sub ecx, eax
    add cl, '0'
    dec rsi
    mov byte ptr [rsi], cl
    mov rax, rdx
    cmp rax, 10
    jae .Lsbi_digit
    add al, '0'
    mov byte ptr [rdi], al
    inc rdi
    lea rcx, [rsp + 24]
    sub rcx, rsi
    rep movsb
    add rsp, 24
    jmp .Lsbi_done
.Lsbi_last:
    add al, '0'
    mov byte ptr [rdi], al
    inc rdi
.Lsbi_done:
    mov byte ptr [rdi], 0
    sub rdi, qword ptr [r8]
    mov qword ptr [r8 + 8], rdi
    ret
.Lrt_sb_app_int_end:

# __rt_sb_to_str(rdi=&sb) -> rax=NUL-terminated str (survives after sb is freed)
.Lrt_sb_to_str_start:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, qword ptr [rbx + 8]
    lea rdi, [r12 + 1]
    .byte 0xE8; .long 0
.Lsbt_p_sa:
    mov rdx, rax
    test r12, r12
    jz 3f
    mov rdi, rax
    mov rsi, qword ptr [rbx]
    mov rcx, r12
    rep movsb
3:  mov byte ptr [rdx + r12], 0
    mov rax, rdx
    add rsp, 8
    pop r12
    pop rbx
    ret
.Lrt_sb_to_str_end:

# __rt_str_split(rdi=s, rsi=delim, rdx=&out_vec) -> rax=&out_vec
.Lrt_str_split_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    mov qword ptr [rbp - 48], rdi           # s
    mov qword ptr [rbp - 56], rsi           # delim
    mov qword ptr [rbp - 64], rdx           # out_vec
    mov rdi, rdx
    .byte 0xE8; .long 0
.Lspl_p_free:
    mov rdi, qword ptr [rbp - 48]
    .byte 0xE8; .long 0
.Lspl_p_l1:
    mov qword ptr [rbp - 72], rax           # slen
    mov rdi, qword ptr [rbp - 56]
    .byte 0xE8; .long 0
.Lspl_p_l2:
    mov qword ptr [rbp - 80], rax           # dlen
    test rax, rax
    jnz .Lspl_nonempty
    # Empty delimiter: split into 1-byte strings
    xor r12d, r12d
.Lspl_el:
    cmp r12, qword ptr [rbp - 72]
    jae .Lspl_done
    mov edi, 2
    .byte 0xE8; .long 0
.Lspl_p_sa1:
    mov rcx, qword ptr [rbp - 48]
    mov dl, byte ptr [rcx + r12]
    mov byte ptr [rax], dl
    mov byte ptr [rax + 1], 0
    mov rdi, qword ptr [rbp - 64]
    mov rsi, rax
    mov edx, 8
    .byte 0xE8; .long 0
.Lspl_p_vp1:
    inc r12
    jmp .Lspl_el
.Lspl_nonempty:
    xor r12d, r12d                          # start = 0
    xor r13d, r13d                          # pos = 0
    mov r14, qword ptr [rbp - 72]
    sub r14, qword ptr [rbp - 80]           # max_pos = slen - dlen (signed)
.Lspl_loop:
    cmp r13, r14
    jg .Lspl_final
    mov rdi, qword ptr [rbp - 48]
    add rdi, r13
    mov rsi, qword ptr [rbp - 56]
    mov rcx, qword ptr [rbp - 80]
    repe cmpsb
    jne .Lspl_next
    mov r15, r13
    sub r15, r12                            # part_len
    lea rdi, [r15 + 1]
    .byte 0xE8; .long 0
.Lspl_p_sa2:
    mov rbx, rax
    mov rdi, rbx
    mov rsi, qword ptr [rbp - 48]
    add rsi, r12
    mov rcx, r15
    rep movsb
    mov byte ptr [rbx + r15], 0
    mov rdi, qword ptr [rbp - 64]
    mov rsi, rbx
    mov edx, 8
    .byte 0xE8; .long 0
.Lspl_p_vp2:
    add r13, qword ptr [rbp - 80]
    mov r12, r13
    jmp .Lspl_loop
.Lspl_next:
    inc r13
    jmp .Lspl_loop
.Lspl_final:
    mov r15, qword ptr [rbp - 72]
    sub r15, r12
    lea rdi, [r15 + 1]
    .byte 0xE8; .long 0
.Lspl_p_sa3:
    mov rbx, rax
    mov rdi, rbx
    mov rsi, qword ptr [rbp - 48]
    add rsi, r12
    mov rcx, r15
    rep movsb
    mov byte ptr [rbx + r15], 0
    mov rdi, qword ptr [rbp - 64]
    mov rsi, rbx
    mov edx, 8
    .byte 0xE8; .long 0
.Lspl_p_vp3:
.Lspl_done:
    mov rax, qword ptr [rbp - 64]
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_str_split_end:

# __rt_fs_read_line(rdi=&out_opt) -> rax=&out_opt (str?) on Linux x86_64
.Llin_fs_rl_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    sub rsp, 56
    mov r12, rdi
    xor r13d, r13d                          # got_any = 0
    mov qword ptr [rbp - 48], 0
    mov qword ptr [rbp - 40], 0
    mov qword ptr [rbp - 32], 0
1:  xor eax, eax                            # SYS_read
    xor edi, edi                            # fd = 0 (stdin)
    lea rsi, [rbp - 56]
    mov edx, 1
    syscall
    cmp rax, 1
    jne 3f
    mov r13d, 1
    movzx esi, byte ptr [rbp - 56]
    cmp esi, 10                             # '\n'
    je 2f
    lea rdi, [rbp - 48]
    .byte 0xE8; .long 0
.Llrl_p_sbb:
    jmp 1b
2:  mov rax, qword ptr [rbp - 40]
    test rax, rax
    jz 4f
    mov rcx, qword ptr [rbp - 48]
    cmp byte ptr [rcx + rax - 1], 13        # strip trailing '\r'
    jne 4f
    dec qword ptr [rbp - 40]
    jmp 4f
3:  test r13d, r13d
    jnz 4f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 5f
4:  lea rdi, [rbp - 48]
    .byte 0xE8; .long 0
.Llrl_p_sbt:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    lea rdi, [rbp - 48]
    .byte 0xE8; .long 0
.Llrl_p_free:
5:  mov rax, r12
    lea rsp, [rbp - 24]
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Llin_fs_rl_end:

# __rt_fs_read_line(rdi=&out_opt) on macOS x86_64
.Lmac_fs_rl_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    sub rsp, 56
    mov r12, rdi
    xor r13d, r13d
    mov qword ptr [rbp - 48], 0
    mov qword ptr [rbp - 40], 0
    mov qword ptr [rbp - 32], 0
1:  mov eax, 0x02000003                     # macOS read
    xor edi, edi
    lea rsi, [rbp - 56]
    mov edx, 1
    syscall
    jc 3f
    cmp rax, 1
    jne 3f
    mov r13d, 1
    movzx esi, byte ptr [rbp - 56]
    cmp esi, 10
    je 2f
    lea rdi, [rbp - 48]
    .byte 0xE8; .long 0
.Lmrl_p_sbb:
    jmp 1b
2:  mov rax, qword ptr [rbp - 40]
    test rax, rax
    jz 4f
    mov rcx, qword ptr [rbp - 48]
    cmp byte ptr [rcx + rax - 1], 13
    jne 4f
    dec qword ptr [rbp - 40]
    jmp 4f
3:  test r13d, r13d
    jnz 4f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 5f
4:  lea rdi, [rbp - 48]
    .byte 0xE8; .long 0
.Lmrl_p_sbt:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    lea rdi, [rbp - 48]
    .byte 0xE8; .long 0
.Lmrl_p_free:
5:  mov rax, r12
    lea rsp, [rbp - 24]
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lmac_fs_rl_end:

# __rt_fs_read_line(rdi=&out_opt) on Windows x86_64
.Lwin_fs_rl_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    sub rsp, 80
    and rsp, -16
    sub rsp, 48                             # permanent shadow + 5th arg, rsp <= rbp-152
    mov r12, rdi
    xor r13d, r13d
    mov qword ptr [rbp - 48], 0
    mov qword ptr [rbp - 40], 0
    mov qword ptr [rbp - 32], 0
    mov ecx, -10                            # STD_INPUT_HANDLE
    .byte 0xFF, 0x15
    .long 0
.Lwrl_p_gsh:
    mov rbx, rax                            # hStdin
1:  mov rcx, rbx
    lea rdx, [rbp - 56]
    mov r8d, 1
    lea r9, [rbp - 60]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lwrl_p_rf:
    test eax, eax
    jz 3f
    cmp dword ptr [rbp - 60], 1
    jne 3f
    mov r13d, 1
    movzx esi, byte ptr [rbp - 56]
    cmp esi, 10
    je 2f
    lea rdi, [rbp - 48]
    .byte 0xE8; .long 0
.Lwrl_p_sbb:
    jmp 1b
2:  mov rax, qword ptr [rbp - 40]
    test rax, rax
    jz 4f
    mov rcx, qword ptr [rbp - 48]
    cmp byte ptr [rcx + rax - 1], 13
    jne 4f
    dec qword ptr [rbp - 40]
    jmp 4f
3:  test r13d, r13d
    jnz 4f
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 5f
4:  lea rdi, [rbp - 48]
    .byte 0xE8; .long 0
.Lwrl_p_sbt:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    lea rdi, [rbp - 48]
    .byte 0xE8; .long 0
.Lwrl_p_free:
5:  mov rax, r12
    lea rsp, [rbp - 24]
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_fs_rl_end:

# __rt_vec_clone(rdi=&dst, rsi=&src, rdx=elem_size)
.Lrt_vec_clone_start:
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    mov r8, qword ptr [rsi + 8]
    cmp rdx, 24
    jne 1f
    mov r8, qword ptr [rsi + 16]
1:  test r8, r8
    jz 9f
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rsi, r8
    .byte 0xE8; .long 0
.Lvcl_p_grow:
    mov rax, qword ptr [r12 + 8]
    mov qword ptr [rbx + 8], rax
    mov rcx, rax
    cmp r13, 24
    jne 2f
    mov rcx, qword ptr [r12 + 16]
    mov qword ptr [rbx + 16], rcx
2:  imul rcx, r13
    mov rdi, qword ptr [rbx]
    mov rsi, qword ptr [r12]
    rep movsb
    pop r13
    pop r12
    pop rbx
9:  ret
.Lrt_vec_clone_end:

# __rt_map_set(rdi=&map, rsi=key, rdx=val, ecx=is_str_key) -> rax (1=inserted, 0=updated)
.Lrt_map_set_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    mov qword ptr [rbp - 48], rdi
    mov qword ptr [rbp - 56], rsi
    mov qword ptr [rbp - 64], rdx
    mov qword ptr [rbp - 72], rcx
    mov r8, qword ptr [rdi + 16]
    mov r9, qword ptr [rdi + 8]
    test r8, r8
    jz .Lms_grow
    lea rax, [r9 + 1]
    shl rax, 2
    lea r10, [r8 + r8 * 2]
    cmp rax, r10
    jbe .Lms_ins
.Lms_grow:
    mov r14, r8
    shl r14, 1
    test r14, r14
    jnz 1f
    mov r14d, 16
1:  mov qword ptr [rbp - 96], 0
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 80], 0
    lea rdi, [rbp - 96]
    mov rsi, r14
    mov edx, 24
    .byte 0xE8; .long 0
.Lms_p_grow:
    mov qword ptr [rbp - 80], r14
    mov r12, qword ptr [rbp - 48]
    mov r13, qword ptr [r12]
    mov r15, qword ptr [r12 + 16]
    test r13, r13
    jz .Lms_swap
    xor ebx, ebx
.Lms_rh_lp:
    cmp rbx, r15
    jae .Lms_free_old
    lea rax, [rbx + rbx * 2]
    shl rax, 3
    cmp qword ptr [r13 + rax], 1
    jne .Lms_rh_nx
    mov rdi, qword ptr [r13 + rax + 8]
    mov rsi, qword ptr [r13 + rax + 16]
    cmp qword ptr [rbp - 72], 0
    jne 2f
    mov r8, rdi
    mov r9, r8; shr r9, 30; xor r8, r9
    movabs r9, 0xBF58476D1CE4E5B9; imul r8, r9
    mov r9, r8; shr r9, 27; xor r8, r9
    movabs r9, 0x94D049BB133111EB; imul r8, r9
    mov r9, r8; shr r9, 31; xor r8, r9
    jmp 3f
2:  movabs r8, 0xCBF29CE484222325
    movabs r9, 0x100000001B3
    mov r10, rdi
20: movzx eax, byte ptr [r10]
    test eax, eax
    jz 3f
    xor r8, rax
    imul r8, r9
    inc r10
    jmp 20b
3:  lea r9, [r14 - 1]
    and r8, r9
    mov r10, qword ptr [rbp - 96]
30: lea r11, [r8 + r8 * 2]
    shl r11, 3
    cmp qword ptr [r10 + r11], 0
    je 31f
    inc r8
    and r8, r9
    jmp 30b
31: mov qword ptr [r10 + r11], 1
    mov qword ptr [r10 + r11 + 8], rdi
    mov qword ptr [r10 + r11 + 16], rsi
    inc qword ptr [rbp - 88]
.Lms_rh_nx:
    inc rbx
    jmp .Lms_rh_lp
.Lms_free_old:
    mov rdi, qword ptr [rbp - 48]
    .byte 0xE8; .long 0
.Lms_p_free:
.Lms_swap:
    mov r12, qword ptr [rbp - 48]
    mov rax, qword ptr [rbp - 96]; mov qword ptr [r12], rax
    mov rax, qword ptr [rbp - 88]; mov qword ptr [r12 + 8], rax
    mov rax, qword ptr [rbp - 80]; mov qword ptr [r12 + 16], rax
.Lms_ins:
    mov rdi, qword ptr [rbp - 56]
    cmp qword ptr [rbp - 72], 0
    jne 4f
    mov r13, rdi
    mov r9, r13; shr r9, 30; xor r13, r9
    movabs r9, 0xBF58476D1CE4E5B9; imul r13, r9
    mov r9, r13; shr r9, 27; xor r13, r9
    movabs r9, 0x94D049BB133111EB; imul r13, r9
    mov r9, r13; shr r9, 31; xor r13, r9
    jmp 5f
4:  movabs r13, 0xCBF29CE484222325
    movabs r9, 0x100000001B3
    mov r10, rdi
40: movzx eax, byte ptr [r10]
    test eax, eax
    jz 5f
    xor r13, rax
    imul r13, r9
    inc r10
    jmp 40b
5:  mov r12, qword ptr [rbp - 48]
    mov r14, qword ptr [r12 + 16]
    lea r15, [r14 - 1]
    and r13, r15
    mov rbx, -1
.Lms_prb:
    test r14, r14
    jz .Lms_put
    mov r10, qword ptr [r12]
    lea rax, [r13 + r13 * 2]
    shl rax, 3
    mov r8, qword ptr [r10 + rax]
    test r8, r8
    jz .Lms_put
    cmp r8, 2
    jne .Lms_ceq
    cmp rbx, -1
    jne .Lms_pnx
    mov rbx, r13
    jmp .Lms_pnx
.Lms_ceq:
    mov rdi, qword ptr [r10 + rax + 8]
    mov rsi, qword ptr [rbp - 56]
    cmp qword ptr [rbp - 72], 0
    jne 6f
    cmp rdi, rsi
    je .Lms_upd
    jmp .Lms_pnx
6:  push r14
    push rax
    .byte 0xE8; .long 0
.Lms_p_seq:
    pop rdx
    pop r14
    test eax, eax
    jz .Lms_pnx
    mov rax, rdx
    mov r10, qword ptr [r12]
.Lms_upd:
    mov rdx, qword ptr [rbp - 64]
    mov qword ptr [r10 + rax + 16], rdx
    xor eax, eax
    jmp .Lms_ret
.Lms_pnx:
    inc r13
    and r13, r15
    dec r14
    jmp .Lms_prb
.Lms_put:
    cmp rbx, -1
    je 7f
    mov r13, rbx
7:  mov r10, qword ptr [r12]
    lea rax, [r13 + r13 * 2]
    shl rax, 3
    mov qword ptr [r10 + rax], 1
    mov rdx, qword ptr [rbp - 56]; mov qword ptr [r10 + rax + 8], rdx
    mov rdx, qword ptr [rbp - 64]; mov qword ptr [r10 + rax + 16], rdx
    inc qword ptr [r12 + 8]
    mov eax, 1
.Lms_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_map_set_end:

# __rt_map_get(rdi=&map, rsi=key, rdx=out_opt_or_0, ecx=is_str_key) -> rax (out_opt or 0/1)
.Lrt_map_get_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    mov r12, rdi
    mov qword ptr [rbp - 48], rsi
    mov qword ptr [rbp - 56], rdx
    mov qword ptr [rbp - 64], rcx
    mov r14, qword ptr [r12 + 16]
    test r14, r14
    jz .Lmg_miss
    cmp qword ptr [r12], 0
    je .Lmg_miss
    test ecx, ecx
    jne 1f
    mov r13, rsi
    mov r9, r13; shr r9, 30; xor r13, r9
    movabs r9, 0xBF58476D1CE4E5B9; imul r13, r9
    mov r9, r13; shr r9, 27; xor r13, r9
    movabs r9, 0x94D049BB133111EB; imul r13, r9
    mov r9, r13; shr r9, 31; xor r13, r9
    jmp 2f
1:  movabs r13, 0xCBF29CE484222325
    movabs r9, 0x100000001B3
    mov r10, rsi
10: movzx eax, byte ptr [r10]
    test eax, eax
    jz 2f
    xor r13, rax
    imul r13, r9
    inc r10
    jmp 10b
2:  lea r15, [r14 - 1]
    and r13, r15
.Lmg_prb:
    test r14, r14
    jz .Lmg_miss
    mov rbx, qword ptr [r12]
    lea rax, [r13 + r13 * 2]
    shl rax, 3
    mov r8, qword ptr [rbx + rax]
    test r8, r8
    jz .Lmg_miss
    cmp r8, 1
    jne .Lmg_pnx
    mov rdi, qword ptr [rbx + rax + 8]
    mov rsi, qword ptr [rbp - 48]
    cmp qword ptr [rbp - 64], 0
    jne 3f
    cmp rdi, rsi
    je .Lmg_hit
    jmp .Lmg_pnx
3:  push r14
    push rax
    .byte 0xE8; .long 0
.Lmg_p_seq:
    pop rdx
    pop r14
    test eax, eax
    jz .Lmg_pnx
    mov rax, rdx
    mov rbx, qword ptr [r12]
.Lmg_hit:
    mov rdx, qword ptr [rbx + rax + 16]
    mov rax, qword ptr [rbp - 56]
    test rax, rax
    jz 4f
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], rdx
    jmp .Lmg_ret
4:  mov eax, 1
    jmp .Lmg_ret
.Lmg_pnx:
    inc r13
    and r13, r15
    dec r14
    jmp .Lmg_prb
.Lmg_miss:
    mov rax, qword ptr [rbp - 56]
    test rax, rax
    jz 5f
    mov qword ptr [rax], 0
    mov qword ptr [rax + 8], 0
    jmp .Lmg_ret
5:  xor eax, eax
.Lmg_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_map_get_end:

# __rt_map_remove(rdi=&map, rsi=key, edx=is_str_key) -> rax (1=removed, 0=missing)
.Lrt_map_rem_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24
    mov r12, rdi
    mov qword ptr [rbp - 48], rsi
    mov qword ptr [rbp - 56], rdx
    mov r14, qword ptr [r12 + 16]
    test r14, r14
    jz .Lmr_miss
    cmp qword ptr [r12], 0
    je .Lmr_miss
    test edx, edx
    jne 1f
    mov r13, rsi
    mov r9, r13; shr r9, 30; xor r13, r9
    movabs r9, 0xBF58476D1CE4E5B9; imul r13, r9
    mov r9, r13; shr r9, 27; xor r13, r9
    movabs r9, 0x94D049BB133111EB; imul r13, r9
    mov r9, r13; shr r9, 31; xor r13, r9
    jmp 2f
1:  movabs r13, 0xCBF29CE484222325
    movabs r9, 0x100000001B3
    mov r10, rsi
10: movzx eax, byte ptr [r10]
    test eax, eax
    jz 2f
    xor r13, rax
    imul r13, r9
    inc r10
    jmp 10b
2:  lea r15, [r14 - 1]
    and r13, r15
.Lmr_prb:
    test r14, r14
    jz .Lmr_miss
    mov rbx, qword ptr [r12]
    lea rax, [r13 + r13 * 2]
    shl rax, 3
    mov r8, qword ptr [rbx + rax]
    test r8, r8
    jz .Lmr_miss
    cmp r8, 1
    jne .Lmr_pnx
    mov rdi, qword ptr [rbx + rax + 8]
    mov rsi, qword ptr [rbp - 48]
    cmp qword ptr [rbp - 56], 0
    jne 3f
    cmp rdi, rsi
    je .Lmr_hit
    jmp .Lmr_pnx
3:  push r14
    push rax
    .byte 0xE8; .long 0
.Lmr_p_seq:
    pop rdx
    pop r14
    test eax, eax
    jz .Lmr_pnx
    mov rax, rdx
    mov rbx, qword ptr [r12]
.Lmr_hit:
    mov qword ptr [rbx + rax], 2
    dec qword ptr [r12 + 8]
    mov eax, 1
    jmp .Lmr_ret
.Lmr_pnx:
    inc r13
    and r13, r15
    dec r14
    jmp .Lmr_prb
.Lmr_miss:
    xor eax, eax
.Lmr_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_map_rem_end:

# __rt_str_trim(rdi=s) -> rax=trimmed str
.Lrt_str_trim_start:
    push rbx
    push r12
    push r13
    mov r12, rdi
    .byte 0xE8; .long 0
.Ltrm_p_len:
    mov r13, rax
    xor ebx, ebx
1:  cmp rbx, r13
    jae 2f
    movzx eax, byte ptr [r12 + rbx]
    cmp eax, 32; je 10f
    cmp eax, 9;  je 10f
    cmp eax, 10; je 10f
    cmp eax, 13; jne 2f
10: inc rbx
    jmp 1b
2:  cmp r13, rbx
    jbe 3f
    movzx eax, byte ptr [r12 + r13 - 1]
    cmp eax, 32; je 20f
    cmp eax, 9;  je 20f
    cmp eax, 10; je 20f
    cmp eax, 13; jne 3f
20: dec r13
    jmp 2b
3:  sub r13, rbx
    lea rdi, [r13 + 1]
    .byte 0xE8; .long 0
.Ltrm_p_sa:
    mov rdi, rax
    lea rsi, [r12 + rbx]
    mov rcx, r13
    rep movsb
    mov byte ptr [rax + r13], 0
    pop r13
    pop r12
    pop rbx
    ret
.Lrt_str_trim_end:

# __rt_str_case(rdi=s, esi=mode: 0=lower, 1=upper) -> rax=new str
.Lrt_str_case_start:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov ebx, esi
    .byte 0xE8; .long 0
.Lcas_p_len:
    mov r13, rax
    lea rdi, [r13 + 1]
    .byte 0xE8; .long 0
.Lcas_p_sa:
    xor ecx, ecx
1:  cmp rcx, r13
    jae 4f
    movzx edx, byte ptr [r12 + rcx]
    test ebx, ebx
    jnz 2f
    cmp edx, 65; jb 3f
    cmp edx, 90; ja 3f
    add edx, 32
    jmp 3f
2:  cmp edx, 97; jb 3f
    cmp edx, 122; ja 3f
    sub edx, 32
3:  mov byte ptr [rax + rcx], dl
    inc rcx
    jmp 1b
4:  mov byte ptr [rax + r13], 0
    pop r13
    pop r12
    pop rbx
    ret
.Lrt_str_case_end:

# __rt_str_replace(rdi=s, rsi=from, rdx=to) -> rax=new str
.Lrt_str_rep_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    mov qword ptr [rbp - 48], rdi           # s
    mov qword ptr [rbp - 56], rsi           # from
    mov qword ptr [rbp - 64], rdx           # to
    .byte 0xE8; .long 0
.Lrep_p_l1:
    mov qword ptr [rbp - 72], rax           # s_len
    mov rdi, qword ptr [rbp - 56]
    .byte 0xE8; .long 0
.Lrep_p_l2:
    mov qword ptr [rbp - 80], rax           # f_len
    mov rdi, qword ptr [rbp - 64]
    .byte 0xE8; .long 0
.Lrep_p_l3:
    mov qword ptr [rbp - 88], rax           # t_len
    mov r14, qword ptr [rbp - 80]
    test r14, r14
    jnz 1f
    mov rax, qword ptr [rbp - 48]
    jmp .Lrep_ret
1:  # Pass 1: count non-overlapping occurrences -> r15
    xor r15d, r15d
    xor r12d, r12d
    mov r13, qword ptr [rbp - 72]
    mov rbx, qword ptr [rbp - 48]
    mov r8, qword ptr [rbp - 56]
.Lrep_c1:
    lea rax, [r12 + r14]
    cmp rax, r13
    ja .Lrep_alloc
    xor ecx, ecx
.Lrep_m1:
    cmp rcx, r14
    jae .Lrep_hit1
    movzx eax, byte ptr [rbx + r12]
    add rbx, rcx
    movzx eax, byte ptr [rbx + r12]
    sub rbx, rcx
    cmp al, byte ptr [r8 + rcx]
    jne .Lrep_nx1
    inc rcx
    jmp .Lrep_m1
.Lrep_hit1:
    inc r15
    add r12, r14
    jmp .Lrep_c1
.Lrep_nx1:
    inc r12
    jmp .Lrep_c1
.Lrep_alloc:
    # out_len = s_len - cnt * f_len + cnt * t_len
    mov rax, r15
    imul rax, qword ptr [rbp - 88]
    mov rcx, r15
    imul rcx, r14
    add rax, r13
    sub rax, rcx
    mov qword ptr [rbp - 96], rax           # out_len
    lea rdi, [rax + 1]
    .byte 0xE8; .long 0
.Lrep_p_sa:
    mov r9, rax                             # out_ptr
    mov r10, rax                            # dst cursor
    xor r12d, r12d
    mov r13, qword ptr [rbp - 72]
    mov rbx, qword ptr [rbp - 48]
    mov r8, qword ptr [rbp - 56]
.Lrep_c2:
    cmp r12, r13
    jae .Lrep_done
    lea rax, [r12 + r14]
    cmp rax, r13
    ja .Lrep_copy1
    xor ecx, ecx
.Lrep_m2:
    cmp rcx, r14
    jae .Lrep_hit2
    lea rdx, [r12 + rcx]
    movzx eax, byte ptr [rbx + rdx]
    cmp al, byte ptr [r8 + rcx]
    jne .Lrep_copy1
    inc rcx
    jmp .Lrep_m2
.Lrep_hit2:
    mov rdi, r10
    mov rsi, qword ptr [rbp - 64]
    mov rcx, qword ptr [rbp - 88]
    rep movsb
    mov r10, rdi
    add r12, r14
    jmp .Lrep_c2
.Lrep_copy1:
    movzx eax, byte ptr [rbx + r12]
    mov byte ptr [r10], al
    inc r10
    inc r12
    jmp .Lrep_c2
.Lrep_done:
    mov byte ptr [r10], 0
    mov rax, r9
.Lrep_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_str_rep_end:

# --- Windows x86_64 WinSock2 ("net") runtime helpers (MS x64 ABI -> ws2_32.dll IAT) ---
# __win_tcp_listen(rdi=port, rsi=ip_net) -> rax=fd or -1
.Lwin_tl_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    and rsp, -16
    sub rsp, 512                            # [rsp+64..512)=WSAData (448B >= 408B), [rsp+48..64)=sockaddr_in, [rsp+40]=one
    mov r12, rdi; mov r13, rsi
    mov ecx, 0x0202
    lea rdx, [rsp + 64]
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_wsa:
    mov ecx, 2; mov edx, 1; xor r8d, r8d    # AF_INET, SOCK_STREAM, 0
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_sck:
    mov rbx, rax
    cmp rbx, -1; je .Lwtl_fail
    mov dword ptr [rsp + 40], 1
    mov rcx, rbx; mov edx, 0xFFFF; mov r8d, 4 # SOL_SOCKET, SO_REUSEADDR
    lea r9, [rsp + 40]; mov dword ptr [rsp + 32], 4
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_opt:
    mov word ptr [rsp + 48], 2
    mov eax, r12d; xchg al, ah; mov word ptr [rsp + 50], ax
    mov dword ptr [rsp + 52], r13d
    mov qword ptr [rsp + 56], 0
    mov rcx, rbx; lea rdx, [rsp + 48]; mov r8d, 16
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_bnd:
    test eax, eax; jnz .Lwtl_cls
    mov rcx, rbx; mov edx, 128
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_lst:
    test eax, eax; jnz .Lwtl_cls
    mov rax, rbx; jmp .Lwtl_done
.Lwtl_cls:
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwtl_p_cls:
.Lwtl_fail:
    mov rax, -1
.Lwtl_done:
    lea rsp, [rbp - 24]; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_tl_end:

.Lwin_ta_start:
    push rbp; mov rbp, rsp
    and rsp, -16; sub rsp, 32
    mov rcx, rdi; xor edx, edx; xor r8d, r8d
    .byte 0xFF, 0x15; .long 0
.Lwta_p_acc:
    mov rsp, rbp; pop rbp; ret
.Lwin_ta_end:

.Lwin_tc_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    and rsp, -16
    sub rsp, 512
    mov r12, rsi
    .byte 0xE8; .long 0
.Lwtc_p_p4:
    mov r13, rax
    mov ecx, 0x0202; lea rdx, [rsp + 64]
    .byte 0xFF, 0x15; .long 0
.Lwtc_p_wsa:
    mov ecx, 2; mov edx, 1; xor r8d, r8d
    .byte 0xFF, 0x15; .long 0
.Lwtc_p_sck:
    mov rbx, rax
    cmp rbx, -1; je .Lwtc_fail
    mov word ptr [rsp + 48], 2
    mov eax, r12d; xchg al, ah; mov word ptr [rsp + 50], ax
    mov dword ptr [rsp + 52], r13d
    mov qword ptr [rsp + 56], 0
    mov rcx, rbx; lea rdx, [rsp + 48]; mov r8d, 16
    .byte 0xFF, 0x15; .long 0
.Lwtc_p_con:
    test eax, eax; jnz .Lwtc_cls
    mov rax, rbx; jmp .Lwtc_done
.Lwtc_cls:
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwtc_p_cls:
.Lwtc_fail:
    mov rax, -1
.Lwtc_done:
    lea rsp, [rbp - 24]; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_tc_end:

.Lwin_sn_start:
    push rbp; mov rbp, rsp
    and rsp, -16; sub rsp, 32
    mov r8d, edx
    cmp edx, -1; jne 2f
    xor r8d, r8d
1:  cmp byte ptr [rsi + r8], 0; je 2f
    inc r8; jmp 1b
2:  mov rcx, rdi; mov rdx, rsi; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0
.Lwsn_p_snd:
    movsxd rax, eax
    mov rsp, rbp; pop rbp; ret
.Lwin_sn_end:

.Lwin_rv_start:
    push rbp; mov rbp, rsp
    push rbx
    and rsp, -16; sub rsp, 32
    cmp rsi, 65535; jbe 1f
    mov esi, 65535
1:  .byte 0x48, 0x8D, 0x05; .long 0
.Lwrv_p_bss:
    mov r8, rax
    # Use the same size-based reservation as Linux and macOS. Even at
    # offset 0x3fff0 the last NUL fits in the 64 KiB tail.
    lea rdx, [rsi + 16]
    and rdx, -16
    lock xadd qword ptr [r8], rdx
    and edx, 0x3FFFF
    lea rbx, [r8 + rdx + 16]
    mov rcx, rdi; mov rdx, rbx; mov r8d, esi; xor r9d, r9d
    .byte 0xFF, 0x15; .long 0
.Lwrv_p_rcv:
    movsxd rax, eax
    test rax, rax; jg 2f
    xor eax, eax
2:  mov byte ptr [rbx + rax], 0
    mov rax, rbx
    lea rsp, [rbp - 8]; pop rbx; pop rbp; ret
.Lwin_rv_end:

.Lwin_cl_start:
    push rbp; mov rbp, rsp
    and rsp, -16; sub rsp, 32
    mov rcx, rdi
    .byte 0xFF, 0x15; .long 0
.Lwcl_p_cls:
    movsxd rax, eax
    mov rsp, rbp; pop rbp; ret
.Lwin_cl_end:

.Lwin_ub_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    and rsp, -16
    sub rsp, 512
    mov r12, rdi; mov r13, rsi
    mov ecx, 0x0202; lea rdx, [rsp + 64]
    .byte 0xFF, 0x15; .long 0
.Lwub_p_wsa:
    mov ecx, 2; mov edx, 2; xor r8d, r8d    # AF_INET, SOCK_DGRAM, 0
    .byte 0xFF, 0x15; .long 0
.Lwub_p_sck:
    mov rbx, rax
    cmp rbx, -1; je .Lwub_fail
    mov dword ptr [rsp + 40], 1
    mov rcx, rbx; mov edx, 0xFFFF; mov r8d, 4
    lea r9, [rsp + 40]; mov dword ptr [rsp + 32], 4
    .byte 0xFF, 0x15; .long 0
.Lwub_p_opt:
    mov word ptr [rsp + 48], 2
    mov eax, r12d; xchg al, ah; mov word ptr [rsp + 50], ax
    mov dword ptr [rsp + 52], r13d
    mov qword ptr [rsp + 56], 0
    mov rcx, rbx; lea rdx, [rsp + 48]; mov r8d, 16
    .byte 0xFF, 0x15; .long 0
.Lwub_p_bnd:
    test eax, eax; jnz .Lwub_cls
    mov rax, rbx; jmp .Lwub_done
.Lwub_cls:
    mov rcx, rbx
    .byte 0xFF, 0x15; .long 0
.Lwub_p_cls:
.Lwub_fail:
    mov rax, -1
.Lwub_done:
    lea rsp, [rbp - 24]; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_ub_end:

.Lwin_us_start:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    and rsp, -16
    sub rsp, 80
    mov rbx, rdi; mov r12, rdx; mov r13, rcx
    mov rdi, rsi
    .byte 0xE8; .long 0
.Lwus_p_p4:
    mov word ptr [rsp + 48], 2
    mov ecx, r12d; xchg cl, ch; mov word ptr [rsp + 50], cx
    mov dword ptr [rsp + 52], eax
    mov qword ptr [rsp + 56], 0
    xor r8d, r8d
1:  cmp byte ptr [r13 + r8], 0; je 2f
    inc r8; jmp 1b
2:  mov rcx, rbx; mov rdx, r13; xor r9d, r9d
    lea rax, [rsp + 48]; mov qword ptr [rsp + 32], rax
    mov dword ptr [rsp + 40], 16
    .byte 0xFF, 0x15; .long 0
.Lwus_p_snd:
    movsxd rax, eax
    lea rsp, [rbp - 24]; pop r13; pop r12; pop rbx; pop rbp; ret
.Lwin_us_end:

.Lrt_net_parse_ipv4_start:
    xor r8d, r8d
    xor r9d, r9d
    xor ecx, ecx
1:  movzx eax, byte ptr [rdi]
    test eax, eax
    jz 4f
    inc rdi
    cmp eax, '.'
    jne 2f
    and r9d, 0xFF
    shl r9d, cl
    or r8d, r9d
    add cl, 8
    xor r9d, r9d
    jmp 1b
2:  sub eax, '0'
    cmp eax, 9
    ja 1b
    imul r9d, r9d, 10
    add r9d, eax
    jmp 1b
4:  and r9d, 0xFF
    shl r9d, cl
    or r8d, r9d
    mov eax, r8d
    ret
.Lrt_net_parse_ipv4_end:

.macro X64_NET_SYS is_mac, lin_n, mac_n
    .if \is_mac
        mov eax, 0x02000000 + \mac_n
        syscall
        jnc 99f
        neg rax
    99:
    .else
        mov eax, \lin_n
        syscall
    .endif
.endm

.macro X64_PACK_SA is_mac
    .if \is_mac
        mov word ptr [rsp], 0x0210
    .else
        mov word ptr [rsp], 0x0002
    .endif
    mov eax, r13d
    xchg al, ah
    mov word ptr [rsp + 2], ax
    mov dword ptr [rsp + 4], r14d
    mov qword ptr [rsp + 8], 0
.endm

# Linux read(fd, stack, size) preserves rdx. No calls while rsp is adjusted.
.Llin_read_drop:
    mov edx, esi
    sub rsp, rdx
    mov rsi, rsp
    xor eax, eax
    syscall
    add rsp, rdx
.Llin_read_drop_end:

.macro DEF_X64_NET_HELPERS pfx, is_mac
.L\pfx\()_tl_start:
    push rbx; push r12; push r13; push r14; sub rsp, 32
    mov r13d, edi; mov r14d, esi
    mov edi, 2; mov esi, 1; xor edx, edx
    X64_NET_SYS \is_mac, 41, 97
    test rax, rax; js 8f
    mov r12, rax
    mov dword ptr [rsp + 16], 1
    mov rdi, r12
    .if \is_mac
        mov esi, 0xFFFF; mov edx, 4
    .else
        mov esi, 1; mov edx, 2
    .endif
    lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    # Set TCP_NODELAY once on listening socket (inherited by accepted sockets -> saves 1 syscall/conn)
    mov rdi, r12; mov esi, 6; mov edx, 1; lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    X64_PACK_SA \is_mac
    mov rdi, r12; mov rsi, rsp; mov edx, 16
    X64_NET_SYS \is_mac, 49, 104
    test rax, rax; js 7f
    mov rdi, r12; mov esi, 4096
    X64_NET_SYS \is_mac, 50, 106
    test rax, rax; js 7f
    mov rax, r12; jmp 8f
7:  mov rbx, rax; mov rdi, r12
    X64_NET_SYS \is_mac, 3, 6
    mov rax, rbx
8:  add rsp, 32; pop r14; pop r13; pop r12; pop rbx; ret
.L\pfx\()_tl_end:

.L\pfx\()_ta_start:
    xor esi, esi; xor edx, edx
    X64_NET_SYS \is_mac, 43, 30
    ret
.L\pfx\()_ta_end:

.L\pfx\()_tc_start:
    push rbx; push r12; push r13; push r14; sub rsp, 32
    mov r13d, esi
.L\pfx\()_tc_p4:
    .byte 0xE8; .long 0
    mov r14d, eax
    mov edi, 2; mov esi, 1; xor edx, edx
    X64_NET_SYS \is_mac, 41, 97
    test rax, rax; js 8f
    mov r12, rax
    X64_PACK_SA \is_mac
    mov rdi, r12; mov rsi, rsp; mov edx, 16
    X64_NET_SYS \is_mac, 42, 98
    test rax, rax; js 7f
    mov dword ptr [rsp + 16], 1
    mov rdi, r12; mov esi, 6; mov edx, 1; lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    mov rax, r12; jmp 8f
7:  mov rbx, rax; mov rdi, r12
    X64_NET_SYS \is_mac, 3, 6
    mov rax, rbx
8:  add rsp, 32; pop r14; pop r13; pop r12; pop rbx; ret
.L\pfx\()_tc_end:

.L\pfx\()_sn_start:
    cmp edx, -1; jne 2f
    mov r8, rdi; mov rdi, rsi; xor eax, eax; mov rcx, -1
    repne scasb
    not rcx; dec rcx; mov rdx, rcx
    mov rdi, r8
2:  xor eax, eax
    test rdx, rdx; jz 6f
    .if \is_mac
        push r12; mov r12, rdx              # Darwin can return a second result in rdx
    .else
        # r10d holds the send flags supplied by the call site.
        xor r8d, r8d; xor r9d, r9d
    .endif
    push rsi
3:  .if \is_mac
        mov rdx, r12
    .endif
    X64_NET_SYS \is_mac, 44, 4             # Linux sendto, Darwin write
    cmp rax, -4; je 3b                     # EINTR
    test rax, rax; jle 4f
    add rsi, rax
    .if \is_mac
        sub r12, rax
    .else
        sub rdx, rax
    .endif
    jnz 3b
4:  pop rcx
    sub rsi, rcx
    cmovnz rax, rsi                         # preserve initial error or partial byte count
    .if \is_mac
        pop r12
    .endif
6:  ret
.L\pfx\()_sn_end:

.L\pfx\()_rv_start:
    mov rdx, rsi
    cmp rdx, 1; jge 1f; mov edx, 1
1:  cmp rdx, 65500; jle 2f; mov edx, 65500
2:
.L\pfx\()_rv_bss:
    .byte 0x4C, 0x8D, 0x05; .long 0         # lea r8, [rip + bss]
    lea rax, [rdx + 16]                     # align(maxBytes + 1, 16) including the NUL
    and rax, -16
    lock xadd qword ptr [r8], rax
    and eax, 0x3FFFF
    lea rsi, [r8 + rax + 16]                # 256 KiB ring + 64 KiB tail
    X64_NET_SYS \is_mac, 0, 3
    test rax, rax; jns 4f
    xor eax, eax
4:  mov byte ptr [rsi + rax], 0
    mov rax, rsi
    ret
.L\pfx\()_rv_end:

.L\pfx\()_cl_start:
    X64_NET_SYS \is_mac, 3, 6
    ret
.L\pfx\()_cl_end:

.L\pfx\()_ub_start:
    push rbx; push r12; push r13; push r14; sub rsp, 32
    mov r13d, edi; mov r14d, esi
    mov edi, 2; mov esi, 2; xor edx, edx
    X64_NET_SYS \is_mac, 41, 97
    test rax, rax; js 8f
    mov r12, rax
    mov dword ptr [rsp + 16], 1
    mov rdi, r12
    .if \is_mac
        mov esi, 0xFFFF; mov edx, 4
    .else
        mov esi, 1; mov edx, 2
    .endif
    lea r10, [rsp + 16]; mov r8d, 4
    X64_NET_SYS \is_mac, 54, 105
    X64_PACK_SA \is_mac
    mov rdi, r12; mov rsi, rsp; mov edx, 16
    X64_NET_SYS \is_mac, 49, 104
    test rax, rax; js 7f
    mov rax, r12; jmp 8f
7:  mov rbx, rax; mov rdi, r12
    X64_NET_SYS \is_mac, 3, 6
    mov rax, rbx
8:  add rsp, 32; pop r14; pop r13; pop r12; pop rbx; ret
.L\pfx\()_ub_end:

.L\pfx\()_us_start:
    push rbx; push r12; push r13; push r14; sub rsp, 32
    mov rbx, rdi; mov r13d, edx; mov r12, rcx
    mov rdi, rsi
.L\pfx\()_us_p4:
    .byte 0xE8; .long 0
    mov r14d, eax
    X64_PACK_SA \is_mac
    xor edx, edx
1:  cmp byte ptr [r12 + rdx], 0; je 2f; inc rdx; jmp 1b
2:  mov rdi, rbx; mov rsi, r12; xor r10d, r10d; mov r8, rsp; mov r9d, 16
    X64_NET_SYS \is_mac, 44, 133
    add rsp, 32; pop r14; pop r13; pop r12; pop rbx; ret
.L\pfx\()_us_end:
.endm

DEF_X64_NET_HELPERS lin, 0
DEF_X64_NET_HELPERS mac, 1

# Shrink-Wrap Helper & Multi-Core Work-Stealing Parallel `for..of` Runtime
# cg_tre_shape(rdi=body block idx) -> rax = the tail return of a body shaped
# `if (c) { ... } return x + f(...);` (the if without else), else 0
cg_tre_shape:
    xor eax, eax
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    cmp rcx, -1
    je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IF
    jne 9f
    cmp qword ptr [rcx + NODE_OFF_C], -1
    jne 9f
    movsxd rdx, dword ptr [rcx + NODE_OFF_NEXT]
    cmp rdx, -1
    je 9f
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_RETURN
    jne 9f
    test dword ptr [rdx + NODE_OFF_FLAGS], FLAG_TRE_RET
    jz 9f
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1
    jne 9f
    mov rcx, qword ptr [rdx + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    mov rax, rdx
9:  ret

# cg_inl_check(rdi=body block idx): for a shrink-wrapped additive tail-recursive function of one
# variable shaped `if (c) { return base; } return f(a) + f(b);`, mark the return so that f(a)
# runs as an inlined copy of the body in r12 (the variable) and r13 (its accumulator)
cg_inl_check:
    cmp qword ptr [rip + cg_sw_done], 0
    je 9f
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne 9f
    cmp qword ptr [rip + cg_cur_nparams], 1
    jne 9f
    call cg_tre_shape
    test rax, rax
    jz 9f
    mov rdx, rax
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1
    je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL
    jne 9f
    mov esi, dword ptr [rcx + NODE_OFF_SYM]
    cmp rsi, qword ptr [rip + cg_cur_fn_idx]
    jne 9f
    cmp dword ptr [rcx + NODE_OFF_EXTRA], 1
    jne 9f
    mov qword ptr [rip + cg_inl_ret], rdx
    or qword ptr [rip + cg_used_callee_mask], 6 # r12, r13
9:  ret

# cg_emit_inl_self(rdi=self call idx) -> the call's value in rax, computed by a copy of the
# function body: m = a; acc2 = 0; if (!c(m)) { do { acc2 += f(a(m)); m = b(m); } while (!c(m)); }
# rax = base(m) + acc2. The same nodes are emitted, so every check and trap location matches.
cg_emit_inl_self:
    push rbx
    push r12
    push r13
    push r14
    push r15
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call cg_emit_expr                       # a, with the caller's variable
    lea rcx, [rip + cg_var_loc]
    mov ebx, dword ptr [rcx]
    mov dword ptr [rcx], 5                  # the variable now lives in r12
    mov edi, 12
    call cg_rax_take
    mov edi, 6
    xor esi, esi
    call emit_mov_reg_imm64                 # acc2 = 0
    mov qword ptr [rip + cg_rax_end], -1
    mov r14, qword ptr [rip + cg_fact_n]
    xor edi, edi
    call cg_fact_kill
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    call cg_emit_branch_if_false
    mov rcx, qword ptr [rip + g_code_buf]
    xor byte ptr [rcx + rax - 1], 1         # jump to base(m) when c(m) holds
    mov r15, rax
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    mov esi, 1
    call cg_fact_cond
    push qword ptr [rip + cg_tre_rot_off]
    push qword ptr [rip + cg_tre_rot_then]
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_tre_rot_off], rax
    mov qword ptr [rip + cg_tre_rot_then], -1
    mov qword ptr [rip + cg_tre_acc], 6
    mov qword ptr [rip + cg_inl_active], 1
    mov rdi, qword ptr [rip + cg_inl_ret]
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    call cg_emit_stmt
    mov rax, qword ptr [rip + cg_tre_rot_then]
    lea rcx, [r15 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax
    mov qword ptr [rip + cg_inl_active], 0
    mov qword ptr [rip + cg_tre_acc], TRE_ACC_REG
    pop qword ptr [rip + cg_tre_rot_then]
    pop qword ptr [rip + cg_tre_rot_off]
    mov rdi, r14
    call cg_fact_undo
    lea rcx, [rip + cg_var_loc]
    mov dword ptr [rcx], ebx
    mov qword ptr [rip + cg_rax_end], -1
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_try_emit_shrinkwrap(rdi=body_block_idx)
# Emits a zero-push early return guard when first stmt is `if (p0 <=|<|== imm8) { return p0|imm; }`.
cg_try_emit_shrinkwrap:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    push rdi                                # [rbp - 40] body block
    cmp rdi, -1; je .Lsw_ret
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r12, qword ptr [rax + NODE_OFF_A]   # first stmt
    cmp r12, -1; je .Lsw_ret
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IF
    jne .Lsw_ret
    cmp qword ptr [r12 + NODE_OFF_C], -1    # must have no else
    jne .Lsw_ret

    # Check condition: `NODE_BINARY(NODE_IDENT(var 0), <=|<|==, NODE_INT(imm8))`
    mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1; je .Lsw_ret
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY
    jne .Lsw_ret
    mov ebx, dword ptr [r13 + NODE_OFF_EXTRA]
    cmp ebx, TOK_LE; je .Lsw_op_ok
    cmp ebx, TOK_LT; je .Lsw_op_ok
    cmp ebx, TOK_EQ; jne .Lsw_ret
.Lsw_op_ok:
    mov rax, qword ptr [r13 + NODE_OFF_A]
    cmp rax, -1; je .Lsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lsw_ret
    cmp dword ptr [rax + NODE_OFF_SYM], 0   # param 0 (in rdi)
    jne .Lsw_ret
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1; je .Lsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lsw_ret
    mov r14, qword ptr [rax + NODE_OFF_A]   # imm value
    movsx rcx, r14b
    cmp rcx, r14
    jne .Lsw_ret                            # keep simple imm8

    # Check then-block: single stmt `NODE_RETURN(NODE_IDENT(0) or NODE_INT(imm))`
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rax + NODE_OFF_A]   # first stmt in then
    cmp rcx, -1; je .Lsw_ret
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_RETURN
    jne .Lsw_ret
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1 # single stmt only
    jne .Lsw_ret
    mov r12, qword ptr [rcx + NODE_OFF_A]   # return expr idx
    cmp r12, -1; je .Lsw_ret
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov edx, dword ptr [r12 + NODE_OFF_KIND]
    cmp edx, NODE_INT; je .Lsw_emit
    cmp edx, NODE_IDENT; jne .Lsw_ret
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lsw_ret

.Lsw_emit:
    mov qword ptr [rip + cg_sw_done], 1
    # Emit: cmp rdi, imm8 (48 83 FF <imm8>) -> j<inv_cc> .fall_to_prologue
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xFF; call emit_u8
    mov edi, r14d; call emit_u8
    mov edi, 0x0F; call emit_u8
    cmp ebx, TOK_LE; je .Lsw_jg
    cmp ebx, TOK_LT; je .Lsw_jge
    mov edi, 0x85; jmp .Lsw_jcc             # == -> jne
.Lsw_jg:  mov edi, 0x8F; jmp .Lsw_jcc
.Lsw_jge: mov edi, 0x8D
.Lsw_jcc:
    call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32

    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_INT
    je .Lsw_ret_imm
    # mov rax, rdi (48 89 F8); ret (C3)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xF8; call emit_u8
    mov edi, 0xC3; call emit_u8
    jmp .Lsw_patch
.Lsw_ret_imm:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call emit_load_imm_rax
    mov edi, 0xC3; call emit_u8
.Lsw_patch:
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax
    cmp ebx, TOK_EQ
    je .Lsw_ret
    mov rdi, qword ptr [rbp - 40]
    mov esi, ebx
    mov rdx, r14
    mov rcx, r12
    call cg_sw_second

.Lsw_ret:
    mov r14, qword ptr [rbp - 32]
    mov r13, qword ptr [rbp - 24]
    mov r12, qword ptr [rbp - 16]
    mov rbx, qword ptr [rbp - 8]
    leave
    ret

# cg_sw_second(rdi=body block, esi=TOK_LE/TOK_LT, rdx=k, rcx=base return expr ptr): after the
# shrink-wrap test, for `return f(n - c1) + f(n - c2);` handle the n where both calls reach the
# base case before the prologue as well: their sum is computed without a call or a push. Such n
# lie in a small range just above k, where nothing can overflow.
cg_sw_second:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx                            # K: n <= K takes the base case
    cmp esi, TOK_LT
    jne 1f
    dec r12
1:  mov r13, rcx
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne 9f
    cmp qword ptr [rip + cg_cur_nparams], 1
    jne 9f
    xor edi, edi
    call cg_var_type
    cmp eax, TY_I64
    jne 9f
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_tre_shape
    test rax, rax
    jz 9f
    mov rax, qword ptr [rax + NODE_OFF_A]   # f(n - c1) + f(n - c2)
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS
    jne 9f
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64
    jne 9f
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call cg_sw_self_minus
    mov r14, rax                            # c1
    pop rax
    test r14, r14
    jz 9f
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_sw_self_minus
    mov r15, rax                            # c2
    test r15, r15
    jz 9f
    mov rbx, r14                            # n lies in [K + 1, K + min(c1, c2)]
    cmp r15, rbx
    cmovl rbx, r15
    add rbx, r12
    cmp rbx, 127
    jg 9f
    # cmp rdi, hi; jg prologue
    mov edi, 0x48; call emit_u8
    mov edi, 0x83; call emit_u8
    mov edi, 0xFF; call emit_u8
    mov edi, ebx;  call emit_u8
    mov edi, 0x7F; call emit_u8
    push qword ptr [rip + g_code_len]
    xor edi, edi;  call emit_u8
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INT
    je 3f
    lea rcx, [r12 + 1]
    cmp rcx, rbx
    jne 2f
    lea rdi, [rcx + rcx]                    # one n: (n - c1) + (n - c2) is a constant
    sub rdi, r14
    sub rdi, r15
    call emit_load_imm_rax
    jmp 4f
2:  # lea rax, [rdi + rdi + disp8] with disp8 = -(c1 + c2)
    mov edi, 0x48; call emit_u8
    mov edi, 0x8D; call emit_u8
    mov edi, 0x44; call emit_u8
    mov edi, 0x3F; call emit_u8
    mov edi, r14d
    add edi, r15d
    neg edi
    call emit_u8
    jmp 4f
3:  mov rdi, qword ptr [r13 + NODE_OFF_A]   # base(n) is a constant: the sum is twice it
    test dword ptr [r13 + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz 5f
    add rdi, rdi
    jo 5f
    call emit_load_imm_rax
4:  mov edi, 0xC3; call emit_u8
    mov qword ptr [rip + cg_rax_end], -1
    pop rcx
    mov rax, qword ptr [rip + g_code_len]
    lea rdx, [rcx + 1]
    sub rax, rdx
    mov rdx, qword ptr [rip + g_code_buf]
    mov byte ptr [rdx + rcx], al
    jmp 9f
5:  pop rcx                                 # drop the test again
    sub rcx, 5
    mov qword ptr [rip + g_code_len], rcx
9:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_sw_self_minus(rdi=expr idx) -> rax = c when the expression is `f(n - c)`, a call of the
# current function with its first variable minus a constant 1..64; else 0
cg_sw_self_minus:
    xor eax, eax
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_CALL
    jne 9f
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + cg_cur_fn_idx]
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], 1
    jne 9f
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_MINUS
    jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    cmp dword ptr [rcx + NODE_OFF_SYM], 0
    jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne 9f
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, 1
    jl 9f
    cmp rcx, 64
    jg 9f
    mov rax, rcx
9:  ret

# Emitted fragment. Parallel workers can only set mode 1. A replay
# runs alone with mode -1 and must leave that value intact.
.Lpm_retry:
    .byte 0x48, 0x8B, 0x8D                  # mov rcx, [rbp - snap_off]
.Lpm_disp:
    .long 0
    cmp qword ptr [rcx + 40], 0
    jne 1f
    mov qword ptr [rcx + 40], 1
1:
.Lpm_retry_end:

.Lpar_snap_save_start:
    sub rsp, 48
    mov qword ptr [rsp + 0], rbx
    mov qword ptr [rsp + 8], r12
    mov qword ptr [rsp + 16], r13
    mov qword ptr [rsp + 24], r14
    mov qword ptr [rsp + 32], r15
.Lpar_snap_save_end:

.Lpar_snap_save_mod_start:
    sub rsp, 64
    mov qword ptr [rsp + 0], rbx
    mov qword ptr [rsp + 8], r12
    mov qword ptr [rsp + 16], r13
    mov qword ptr [rsp + 24], r14
    mov qword ptr [rsp + 32], r15
    mov qword ptr [rsp + 40], 0
.Lpar_snap_save_mod_end:

.Lpar_wpro_start:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, qword ptr [rdx + 0]
    mov r12, qword ptr [rdx + 8]
    mov r13, qword ptr [rdx + 16]
    mov r14, qword ptr [rdx + 24]
    mov r15, qword ptr [rdx + 32]
.Lpar_wpro_end:

.Lpar_wepi_start:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lpar_wepi_end:

# Position-independent multi-core work-stealing parallel `for..of` runtime helper
# __rt_par_for(rdi=start, rsi=end_excl, rdx=worker_fn, rcx=mod_const, r8=reg_snap) -> rax
# If mod_const == -1: task-pool mode (mod=0, min_parallel=2, chunk_size=1).
# Persistent lock-free 32-slot ring pool with per-chunk completion (main never waits for idle threads).
.Lrt_par_for_start:
    mov rax, rsi
    sub rax, rdi                # N = end_excl - start
    jg 1f
    xor eax, eax
    xor edx, edx
    ret
1:
    cmp rcx, -1
    je 11f
    cmp rax, 128                # tiny loops run inline with zero overhead
    jge 2f
    jmp 12f
11:
    cmp rax, 2                  # task-pool mode: parallelize if >= 2 tasks
    jge 2f
12:
    mov rax, rdx
    mov rdx, r8
    sub rsp, 8
    call rax
    add rsp, 8
    xor edx, edx
    ret
2:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56                 # 6 pushes + 56B -> rsp % 16 == 0

.Lpf_bss:
    .byte 0x4C, 0x8D, 0x25; .long 0     # lea r12, [rip + pool_bss]

    # Re-entrancy guard: nested parallel calls execute inline (zero deadlock)
    lock bts dword ptr [r12 + 8], 0
    jnc 20f
    mov rax, rdx
    mov rdx, r8
    call rax
    xor edx, edx
    jmp 99f

20:
    mov qword ptr [rsp + 0], rdi        # start
    mov qword ptr [rsp + 8], rsi        # end_excl
    mov qword ptr [rsp + 16], rdx       # worker_fn
    mov qword ptr [rsp + 24], rcx       # mod_const
    mov qword ptr [rsp + 32], r8        # reg_snap
    mov qword ptr [rsp + 40], rax       # N

    # One-time lazy persistent thread pool initialization (up to 32 HW threads)
    cmp qword ptr [r12 + 0], 0
    jne 40f

    xor edi, edi
    mov esi, 128
    lea rdx, [r12 + 128]
    mov eax, 204                        # SYS_SCHED_GETAFFINITY
    syscall
    mov r14d, 1
    test rax, rax
    jle 25f
    xor r14d, r14d
    xor ecx, ecx
22:
    cmp rcx, rax
    jae 25f
    movzx edx, byte ptr [r12 + 128 + rcx]
23:
    test edx, edx
    jz 24f
    mov r10d, edx
    and r10d, 1
    add r14, r10
    shr edx, 1
    jmp 23b
24:
    inc rcx
    jmp 22b
25:
    cmp r14, 32
    jbe 26f
    mov r14d, 32
26:
    cmp r14, 1
    jg 27f
    mov qword ptr [r12 + 0], 1
    jmp 40f

27:
    # Reserve (T - 1) x 8 MiB lazily-committed stacks with PROT_NONE guard pages ONCE
    lea rsi, [r14 - 1]
    shl rsi, 23                         # * 8 MiB
    xor edi, edi
    mov edx, 3                          # PROT_READ | PROT_WRITE
    mov r10d, 0x4022                    # MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE
    mov r8, -1
    xor r9d, r9d
    mov eax, 9                          # SYS_MMAP
    syscall
    test rax, rax
    jns 28f
    mov qword ptr [r12 + 0], 1
    jmp 40f

28:
    mov r15, rax                        # stacks_base
    mov r13d, 1                         # tid = 1 .. T - 1
29:
    cmp r13, r14
    jae 31f
    lea rdi, [r13 - 1]
    shl rdi, 23
    add rdi, r15
    mov esi, 4096
    xor edx, edx                        # PROT_NONE guard page
    mov eax, 10                         # SYS_MPROTECT
    syscall
    mov rsi, r13
    shl rsi, 23
    add rsi, r15                        # stack top
    mov qword ptr [rsi - 8], r12        # pool_ptr
    mov qword ptr [rsi - 16], r13       # tid
    sub rsi, 16                         # child rsp (16B aligned)

    mov edi, 0x10F00                    # CLONE_VM|FS|FILES|SIGHAND|THREAD
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    mov eax, 56                         # SYS_CLONE
    syscall
    test rax, rax
    jz 80f                              # child worker enters persistent loop
    jns 30f
    mov r14, r13                        # clone failed -> keep threads spawned so far
    jmp 31f
30:
    inc r13
    jmp 29b
31:
    mov qword ptr [r12 + 0], r14        # pool_T

40:
    cmp qword ptr [r12 + 0], 1
    jg 41f
    # Single CPU fallback
    mov rdi, qword ptr [rsp + 0]
    mov rsi, qword ptr [rsp + 8]
    mov rdx, qword ptr [rsp + 32]
    call qword ptr [rsp + 16]
    mov dword ptr [r12 + 8], 0          # release pool_busy
    xor edx, edx
    jmp 99f

41:
    # Claim next 128-byte slot in the 32-slot ring (slots at r12 + 512 + (new_epoch & 31) * 128)
    mov eax, dword ptr [r12 + 64]       # current job_epoch
    inc eax
    jnz 410f
    inc eax                             # skip 0 (initial sentinel)
410:
    mov r13d, eax                       # r13d = new_epoch
    and eax, 31
    shl eax, 7
    lea r14, [r12 + 512 + rax]          # r14 = slot ptr
    # Wait if any straggler from 32 jobs ago still holds this slot (almost always 0)
411:
    cmp dword ptr [r14 + 76], 0
    je 412f
    pause
    jmp 411b
412:
    mov dword ptr [r14 + 48], 0         # invalidate slot.epoch while populating
    mov rax, qword ptr [rsp + 0]
    mov qword ptr [r14 + 0], rax        # next_i = start (cache line 0)
    mov rax, qword ptr [rsp + 8]
    mov qword ptr [r14 + 8], rax        # end_excl
    mov rax, qword ptr [rsp + 16]
    mov qword ptr [r14 + 24], rax       # worker_fn
    mov rax, qword ptr [rsp + 32]
    mov qword ptr [r14 + 32], rax       # reg_snap
    mov qword ptr [r14 + 64], 0         # result_acc = 0 (cache line 1)
    mov dword ptr [r14 + 80], 0         # main_sleep = 0
    mov byte ptr [r14 + 84], 0          # ovf_flag = 0
    mov dword ptr [r14 + 88], 0         # acc_lock = 0

    mov rcx, qword ptr [rsp + 24]       # mod_const
    cmp rcx, -1
    jne 42f
    mov qword ptr [r14 + 40], 0         # mod_const = 0
    mov rbx, 1                          # chunk_size = 1
    mov rax, qword ptr [rsp + 40]       # total_chunks = N
    jmp 45f
42:
    mov qword ptr [r14 + 40], rcx       # mod_const
    # Dynamic fine chunking: clamp(N / 256, 1, 512)
    mov rbx, qword ptr [rsp + 40]
    shr rbx, 8
    test rbx, rbx
    jnz 43f
    mov ebx, 1
43:
    cmp rbx, 512
    jbe 44f
    mov ebx, 512
44:
    # total_chunks = (N + chunk_size - 1) / chunk_size
    mov rax, qword ptr [rsp + 40]
    lea rax, [rax + rbx - 1]
    xor edx, edx
    div rbx
45:
    mov qword ptr [r14 + 16], rbx       # chunk_size
    mov dword ptr [r14 + 72], eax       # tasks_left = total_chunks
    mov r15d, eax                       # save total_chunks
    mov dword ptr [r14 + 48], r13d      # publish slot.epoch = new_epoch (x86 release)
    # Full fence: publish job_epoch, then wake ONLY min(total_chunks - 1, sleeping) workers
    mov eax, r13d
    xchg dword ptr [r12 + 64], eax
    cmp dword ptr [r12 + 68], 0         # sleep_cnt == 0 -> skip futex syscall!
    je 46f
    lea edx, [r15d - 1]                 # wake at most total_chunks - 1 workers
    test edx, edx
    jle 46f
    lea rdi, [r12 + 64]
    mov esi, 129                        # FUTEX_WAKE_PRIVATE
    mov eax, 202                        # SYS_FUTEX
    syscall
46:
    # Main thread steals chunks directly from slot r14 (r13d = 0 marks main thread)
    xor r13d, r13d
    jmp 89f

80:
    # Persistent worker entry: rsp % 16 == 0 after two pops
    pop r13                             # tid (1..31)
    pop r12                             # pool_ptr
    xor ebp, ebp                        # my_epoch = 0
81:
    # Short spin (~25 us) across back-to-back stages without hogging CPUs
    mov ecx, 2000
82:
    mov eax, dword ptr [r12 + 64]
    cmp eax, ebp
    jne 85f
    pause
    dec ecx
    jnz 82b
    # Dekker-ordered sleep: increment sleep_cnt BEFORE re-checking job_epoch
    lock add dword ptr [r12 + 68], 1
    mov eax, dword ptr [r12 + 64]
    cmp eax, ebp
    jne 84f
    lea rdi, [r12 + 64]
    mov esi, 128                        # FUTEX_WAIT_PRIVATE
    mov edx, ebp
    xor r10d, r10d
    xor r8d, r8d
    xor r9d, r9d
    mov eax, 202                        # SYS_FUTEX
    syscall
84:
    lock sub dword ptr [r12 + 68], 1
    jmp 81b
85:
    mov ebp, eax                        # my_epoch = current job_epoch
    and eax, 31
    shl eax, 7
    lea r14, [r12 + 512 + rax]          # slot ptr
    # Pin slot with active_readers++ (full barrier) BEFORE validating slot.epoch
    lock add dword ptr [r14 + 76], 1
    cmp dword ptr [r14 + 48], ebp
    jne 925f                            # slot already moved on -> unpin and retry

89:
    # Shared lock-free work-stealing loop (main r13d==0, workers r13d>=1, slot=r14)
90:
    mov rbx, qword ptr [r14 + 16]       # chunk_size
    lock xadd qword ptr [r14 + 0], rbx  # atomic steal from cache line 0
    mov r15, qword ptr [r14 + 8]        # end_excl
    cmp rbx, r15
    jge 92f
    mov rsi, rbx
    add rsi, qword ptr [r14 + 16]       # my_end
    cmp rsi, r15
    cmovg rsi, r15
    mov rdi, rbx                        # my_start
    mov rdx, qword ptr [r14 + 32]       # reg_snap
    call qword ptr [r14 + 24]           # worker_fn(my_start, my_end, snap) -> rax

    # Fold chunk result into slot.result_acc (+64)
    mov rcx, qword ptr [r14 + 40]       # mod_const
    test rcx, rcx
    jnz 910f
    test rax, rax
    jz 915f                             # void/zero task: skip atomic add on cache line 1!
    lock add qword ptr [r14 + 64], rax
    jno 915f
    mov byte ptr [r14 + 84], 1
    jmp 915f
910:
    # Spinlock-guarded `(acc + rax) % mod_const` (only for FLAG_PAR_MOD)
    lock bts dword ptr [r14 + 88], 0
    jnc 911f
    pause
    jmp 910b
911:
    add rax, qword ptr [r14 + 64]
    jno 912f
    mov byte ptr [r14 + 84], 1
912:
    cqo
    idiv rcx
    mov qword ptr [r14 + 64], rdx
    mov dword ptr [r14 + 88], 0

915:
    # Decrement tasks_left; if last chunk completed and main is sleeping, wake main
    mov eax, -1
    lock xadd dword ptr [r14 + 72], eax
    cmp eax, 1
    jne 90b
    cmp dword ptr [r14 + 80], 0
    je 90b
    lea rdi, [r14 + 72]
    mov esi, 129                        # FUTEX_WAKE_PRIVATE
    mov edx, 1
    mov eax, 202                        # SYS_FUTEX
    syscall
    jmp 90b

92:
    test r13, r13
    jz 93f
925:
    # Worker unpins slot and immediately returns to wait loop
    lock sub dword ptr [r14 + 76], 1
    jmp 81b

93:
    # Main waits ONLY for tasks_left == 0 (never waits for idle/preempted workers!)
94:
    mov ecx, 4000
95:
    mov eax, dword ptr [r14 + 72]
    test eax, eax
    jz 96f
    pause
    dec ecx
    jnz 95b
    mov eax, 1
    xchg dword ptr [r14 + 80], eax      # Dekker barrier before re-checking tasks_left
    mov edx, dword ptr [r14 + 72]
    test edx, edx
    jz 96f
    lea rdi, [r14 + 72]
    mov esi, 128                        # FUTEX_WAIT_PRIVATE
    xor r10d, r10d
    xor r8d, r8d
    xor r9d, r9d
    mov eax, 202                        # SYS_FUTEX
    syscall
    jmp 94b

96:
    mov rax, qword ptr [r14 + 64]       # final reduced result
    movzx edx, byte ptr [r14 + 84]      # overflow flag
    mov dword ptr [r12 + 8], 0          # release pool_busy
99:
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_par_for_end:
# Must immediately follow .Lrt_par_for_end so relative `call .Lrt_par_for_start` matches in g_code_buf
# __rt_par_binrec(rdi=x, rsi=step_fn, rdx=seq_fn) -> rax
# Expands pure binary recursion 7 levels (up to 128 tasks) and runs tasks via __rt_par_for
.Lrt_par_binrec_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 2104               # 1024B bufA + 1024B bufB + 16B pair + 24B ctx + align (40+2104=2144, %16==0)

    mov r12, rsi                # step_fn
    mov r13, rdx                # seq_fn
    lea r14, [rbp - 1064]       # cur_buf (128 qwords = 1024B)
    lea r15, [rbp - 2088]       # next_buf (128 qwords = 1024B)

    mov qword ptr [r14], rdi    # cur_buf[0] = x
    mov ebx, 1                  # cur_cnt = 1
    mov qword ptr [rbp - 2104], 0 # base_sum = 0
    mov dword ptr [rbp - 2108], 7 # 7 BFS levels -> up to 128 balanced parallel tasks
    mov dword ptr [rbp - 2112], 0 # overflow flag

1:
    xor ecx, ecx                # next_cnt = 0
    xor r8d, r8d                # i = 0
2:
    cmp r8, rbx
    jae 4f
    push rcx
    push r8
    mov rdi, qword ptr [r14 + r8 * 8]
    lea rsi, [rbp - 2128]       # &pair[2]
    call r12                    # step_fn(v, &pair) -> eax(0=base in rdx, 1=split)
    pop r8
    pop rcx
    test eax, eax
    jnz 3f
    add qword ptr [rbp - 2104], rdx
    jno 31f
    mov dword ptr [rbp - 2112], 1
    jmp 31f
3:
    mov rax, qword ptr [rbp - 2128]
    mov qword ptr [r15 + rcx * 8], rax
    mov rax, qword ptr [rbp - 2120]
    mov qword ptr [r15 + rcx * 8 + 8], rax
    add rcx, 2
31:
    inc r8
    jmp 2b
4:
    # Swap cur_buf and next_buf
    xchg r14, r15
    mov rbx, rcx                # cur_cnt = next_cnt
    test rbx, rbx
    jz 7f                       # all reached base case -> zero threads
    dec dword ptr [rbp - 2108]
    jnz 1b

    # Dispatch tasks cur_buf[0..rbx-1] via __rt_par_for(0, rbx, binrec_worker, -1, &ctx)
    mov qword ptr [rbp - 2144], r14     # ctx.tasks_ptr
    mov qword ptr [rbp - 2136], r13     # ctx.seq_fn
    mov qword ptr [rbp - 2128], 0       # ctx.overflow
    xor edi, edi                        # start = 0
    mov rsi, rbx                        # end_excl = cur_cnt
    lea rdx, [rip + 8f]                 # binrec_worker
    mov rcx, -1                         # task-pool mode (chunk_size=1, min=2)
    lea r8, [rbp - 2144]                # &ctx
    call .Lrt_par_for_start
    or dword ptr [rbp - 2112], edx      # overflow while combining task results
    movzx edx, byte ptr [rbp - 2128]    # overflow inside a task worker
    or dword ptr [rbp - 2112], edx
    add qword ptr [rbp - 2104], rax
    jno 7f
    mov dword ptr [rbp - 2112], 1

7:
    mov rax, qword ptr [rbp - 2104]
    mov edx, dword ptr [rbp - 2112]
    add rsp, 2104
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

8:  # binrec_worker(rdi=start, rsi=end_excl, rdx=ctx_ptr) -> rax
    push rbx
    push r12
    push r13
    push r14
    push r15                    # 5 pushes = 40B -> rsp % 16 == 0
    sub rsp, 16
    mov qword ptr [rsp], rdx    # ctx (ctx+16 = overflow flag)
    mov r12, rdi                # i
    mov r13, rsi                # end_excl
    mov r14, qword ptr [rdx + 0] # tasks_ptr
    mov r15, qword ptr [rdx + 8] # seq_fn
    xor ebx, ebx                # acc
81:
    cmp r12, r13
    jge 82f
    mov rdi, qword ptr [r14 + r12 * 8]
    call r15
    add rbx, rax
    jno 83f
    mov rcx, qword ptr [rsp]
    mov byte ptr [rcx + 16], 1
83:
    inc r12
    jmp 81b
82:
    mov rax, rbx
    add rsp, 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lrt_par_binrec_end:

# cg_emit_par_binrec_wrapper(rdi=FnSym_ptr)
# Emits parallel entry stub + step_fn(v, &pair), then aligns and sets cg_cur_seq_off
cg_emit_par_binrec_wrapper:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, rdi                # FnSym ptr

    # Entry stub:
    #   lea rsi, [rip + step_disp32]   (48 8D 35 <disp32>)
    #   lea rdx, [rip + seq_disp32]    (48 8D 15 <disp32>)
    #   call __rt_par_binrec; ret
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x35; call emit_u8
    mov r13, qword ptr [rip + g_code_len]   # step_lea_off
    xor edi, edi; call emit_u32

    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x15; call emit_u8
    mov r14, qword ptr [rip + g_code_len]   # seq_lea_off
    xor edi, edi; call emit_u32

    mov edi, HELPER_PAR_BINREC
    mov esi, HBIT_PAR_BINREC | HBIT_PAR_FOR
    call emit_call_helper
    # rdx != 0 means a partial sum overflowed while combining results, in the + of the return
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_tre_shape
    mov rdi, rax
    call cg_set_loc
    mov edi, 0x48; call emit_u8
    mov edi, 0x85; call emit_u8
    mov edi, 0xD2; call emit_u8
    mov edi, 0x74
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap
    mov edi, 0xC3; call emit_u8             # ret

    # --- Emit step_fn(rdi=v, rsi=pair_ptr) -> eax(0=base in rdx, 1=split) ---
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r13], eax           # patch step_lea_off

    # Temporarily map var_id 0 -> rbx (reg_id 4) so cg_emit_expr evaluates e1, e2 using rbx
    lea rax, [rip + cg_var_loc]
    mov dword ptr [rax], 4

    # push rbx (53); push r12 (41 54); mov rbx, rdi (48 89 FB); mov r12, rsi (49 89 F4)
    mov edi, 0x53; call emit_u8
    mov edi, 0x41; call emit_u8; mov edi, 0x54; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xFB; call emit_u8
    mov edi, 0x49; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xF4; call emit_u8

    # Locate stmt1 (NODE_IF) and stmt2 (NODE_RETURN)
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_B]   # body block
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15, qword ptr [rax + NODE_OFF_A]   # stmt1 idx (NODE_IF)
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]

    # Condition: cmp rbx, imm8 (48 83 FB <imm8>) -> j<inv> .split
    mov rax, qword ptr [r15 + NODE_OFF_A]   # cond binary
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rax + NODE_OFF_EXTRA] # op (LE, LT, EQ)
    mov rcx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rcx + NODE_OFF_A]   # imm8
    push rdx
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xFB; call emit_u8
    pop rdi; call emit_u8
    mov edi, 0x0F; call emit_u8
    cmp ebx, TOK_LE; je .Lpbw_jg
    cmp ebx, TOK_LT; je .Lpbw_jge
    mov edi, 0x85; jmp .Lpbw_jcc
.Lpbw_jg:  mov edi, 0x8F; jmp .Lpbw_jcc
.Lpbw_jge: mov edi, 0x8D
.Lpbw_jcc:
    call emit_u8
    mov rbx, qword ptr [rip + g_code_len]   # jcc_to_split_off
    xor edi, edi; call emit_u32

    # Base case: load base_val into rdx, return eax=0
    mov rax, qword ptr [r15 + NODE_OFF_B]   # then block
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]   # NODE_RETURN
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]   # base expr (var 0 or imm)
    call cg_emit_expr
    # mov rdx, rax (48 89 C2); xor eax, eax (31 C0); pop r12 (41 5C); pop rbx (5B); ret (C3)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x41; call emit_u8; mov edi, 0x5C; call emit_u8
    mov edi, 0x5B; call emit_u8; mov edi, 0xC3; call emit_u8

    # .split: patch jcc_to_split_off
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rbx + 4]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + rbx], eax

    # The split path only runs when the base-case condition is false
    mov r13, qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond

    # Locate stmt2's binary '+' -> LHS call arg (e1), RHS call arg (e2)
    movsxd rax, dword ptr [r15 + NODE_OFF_NEXT]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]   # NODE_BINARY '+'
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]   # call1 idx
    mov r15, qword ptr [rax + NODE_OFF_B]   # call2 idx

    # Eval e1 -> mov [r12 + 0], rax (49 89 04 24)
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0x49; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x04; call emit_u8; mov edi, 0x24; call emit_u8

    # Eval e2 -> mov [r12 + 8], rax (49 89 44 24 08)
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0x49; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x44; call emit_u8; mov edi, 0x24; call emit_u8; mov edi, 0x08; call emit_u8
    mov rdi, r13
    call cg_fact_undo

    # mov eax, 1 (B8 01 00 00 00); pop r12; pop rbx; ret
    mov edi, 0xB8; call emit_u8; mov edi, 1; call emit_u32
    mov edi, 0x41; call emit_u8; mov edi, 0x5C; call emit_u8
    mov edi, 0x5B; call emit_u8; mov edi, 0xC3; call emit_u8

    # Align sequential f_seq entry to 16 bytes & patch seq_lea_off
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_cur_seq_off], rax
    lea rcx, [r14 + 4]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r14], eax

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# __rt_par_slice_dc(rdi=xs_ptr, rsi=xs_len, rdx=lo, rcx=hi, r8=part_fn, r9=seq_fn, r10d=elem_shift)
# Two-stage parallel divide-and-conquer on disjoint sub-slices via persistent __rt_par_for pool.
.Lrt_par_slice_dc_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 616                        # 8 + 48 + 616 = 672 (16B aligned)

    mov r12, rsp                        # ctx base (608 bytes)
    mov qword ptr [r12 + 0], rdi        # xs_ptr
    mov qword ptr [r12 + 8], r8         # part_fn
    mov qword ptr [r12 + 16], r9        # seq_fn
    mov qword ptr [r12 + 24], r10       # elem_shift
    mov r13, rdx                        # lo
    mov r14, rcx                        # hi

    # Stage 0 (main): partition [lo, hi] once -> 2 disjoint sub-ranges
    mov r15, r14
    sub r15, r13
    inc r15                             # sub_len = hi - lo + 1
    mov cl, byte ptr [r12 + 24]
    mov rdi, r13
    shl rdi, cl
    add rdi, qword ptr [r12 + 0]        # sub_ptr
    mov rsi, r15                        # sub_len
    xor edx, edx                        # 0
    lea rcx, [r15 - 1]                  # sub_len - 1
    call qword ptr [r12 + 8]            # part_fn -> mid_rel
    test rax, rax
    js 70f
    lea rdx, [r15 - 1]
    cmp rax, rdx
    jge 70f

    add rax, r13                        # mid = lo + mid_rel
    mov qword ptr [r12 + 32], r13       # in_ranges[0].lo
    mov qword ptr [r12 + 40], rax       # in_ranges[0].hi
    inc rax
    mov qword ptr [r12 + 48], rax       # in_ranges[1].lo
    mov qword ptr [r12 + 56], r14       # in_ranges[1].hi
    mov qword ptr [r12 + 64], 0         # out_cnt[0]
    mov qword ptr [r12 + 72], 0         # out_cnt[1]

    # Stage 1: 2 threads split both halves 3 levels in parallel -> up to 16 disjoint tasks
    xor edi, edi
    mov esi, 2
    lea rdx, [rip + 80f]
    mov rcx, -1
    mov r8, r12
.Lsdc_c1:
    .byte 0xE8; .long 0                 # call __rt_par_for (patched)

    # Pack ctx.tasks[0..7] and ctx.tasks[8..15] contiguously into ctx.flat_tasks[0..n-1]
    xor ecx, ecx                        # n_total
    xor r8d, r8d                        # i = 0
    mov r9, qword ptr [r12 + 64]
10: cmp r8, r9; jae 11f
    mov rax, r8; shl rax, 4
    mov rdx, qword ptr [r12 + 80 + rax]
    mov r10, qword ptr [r12 + 88 + rax]
    mov r11, rcx; shl r11, 4
    mov qword ptr [r12 + 336 + r11], rdx
    mov qword ptr [r12 + 344 + r11], r10
    inc rcx; inc r8; jmp 10b
11: xor r8d, r8d
    mov r9, qword ptr [r12 + 72]
12: cmp r8, r9; jae 13f
    mov rax, r8; shl rax, 4
    mov rdx, qword ptr [r12 + 208 + rax] # 80 + 8*16 = 208
    mov r10, qword ptr [r12 + 216 + rax]
    mov r11, rcx; shl r11, 4
    mov qword ptr [r12 + 336 + r11], rdx
    mov qword ptr [r12 + 344 + r11], r10
    inc rcx; inc r8; jmp 12b
13: test rcx, rcx
    jz 75f

    # Stage 2: dispatch up to 16 disjoint sub-slices to persistent worker pool
    xor edi, edi
    mov rsi, rcx
    lea rdx, [rip + 90f]
    mov rcx, -1
    mov r8, r12
.Lsdc_c2:
    .byte 0xE8; .long 0                 # call __rt_par_for (patched)
    jmp 75f

70: # Fallback if partition returned out-of-range split point
    mov cl, byte ptr [r12 + 24]
    mov rdi, r13; shl rdi, cl; add rdi, qword ptr [r12 + 0]
    mov rsi, r15; xor edx, edx; lea rcx, [r15 - 1]
    call qword ptr [r12 + 16]
75:
    add rsp, 616
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret

80: # split_worker(rdi=start, rsi=end_excl, rdx=ctx) -> 0
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 312                        # 8 + 48 + 312 = 368 (16B aligned)
    mov r12, rdx                        # ctx
    mov qword ptr [rsp + 256], rdi      # k
    mov qword ptr [rsp + 264], rsi      # end_excl
81:
    mov rbx, qword ptr [rsp + 256]
    cmp rbx, qword ptr [rsp + 264]
    jge 89f
    mov r14, rsp                        # cur_buf (bufA: 128B)
    lea r15, [rsp + 128]                # next_buf (bufB: 128B)
    mov rax, rbx; shl rax, 4
    mov rcx, qword ptr [r12 + 32 + rax]
    mov rdx, qword ptr [r12 + 40 + rax]
    mov qword ptr [r14 + 0], rcx
    mov qword ptr [r14 + 8], rdx
    mov qword ptr [rsp + 272], 1        # cur_cnt = 1
    mov qword ptr [rsp + 288], 0        # out_n = 0
    mov qword ptr [rsp + 296], 3        # levels = 3 (up to 8 tasks per half)
82:
    cmp qword ptr [rsp + 296], 0; jle 87f
    cmp qword ptr [rsp + 272], 0; jle 87f
    mov qword ptr [rsp + 280], 0        # next_cnt = 0
    mov qword ptr [rsp + 304], 0        # idx = 0
83:
    mov rax, qword ptr [rsp + 304]
    cmp rax, qword ptr [rsp + 272]
    jge 86f
    shl rax, 4
    mov r13, qword ptr [r14 + rax]      # a
    mov rbx, qword ptr [r14 + rax + 8]  # b
    cmp r13, rbx
    jge 85f
    mov rax, rbx; sub rax, r13
    cmp rax, 256
    jl 84f                              # small enough -> emit directly as leaf task
    inc rax                             # sub_len = b - a + 1
    push rax
    mov cl, byte ptr [r12 + 24]
    mov rdi, r13; shl rdi, cl; add rdi, qword ptr [r12 + 0]
    mov rsi, rax; xor edx, edx; lea rcx, [rax - 1]
    call qword ptr [r12 + 8]            # part_fn -> m_rel
    pop r8                              # sub_len
    test rax, rax; js 84f
    lea r9, [r8 - 1]
    cmp rax, r9; jge 84f
    add rax, r13                        # m = a + m_rel
    mov rcx, qword ptr [rsp + 280]
    mov rdx, rcx; shl rdx, 4
    mov qword ptr [r15 + rdx], r13
    mov qword ptr [r15 + rdx + 8], rax
    inc rax
    mov qword ptr [r15 + rdx + 16], rax
    mov qword ptr [r15 + rdx + 24], rbx
    add rcx, 2
    mov qword ptr [rsp + 280], rcx
    jmp 85f
84: # Append leaf (a, b) to ctx.tasks[k*8 + out_n++]
    mov r8, qword ptr [rsp + 256]
    shl r8, 3
    mov r9, qword ptr [rsp + 288]
    add r8, r9
    shl r8, 4
    mov qword ptr [r12 + 80 + r8], r13
    mov qword ptr [r12 + 88 + r8], rbx
    inc r9
    mov qword ptr [rsp + 288], r9
85:
    inc qword ptr [rsp + 304]
    jmp 83b
86:
    xchg r14, r15
    mov rax, qword ptr [rsp + 280]
    mov qword ptr [rsp + 272], rax
    dec qword ptr [rsp + 296]
    jmp 82b
87: # Flush remaining frontier cur_buf[0..cur_cnt-1] into ctx.tasks[k*8 + out_n++]
    xor ecx, ecx
88: cmp rcx, qword ptr [rsp + 272]; jge 885f
    mov rax, rcx; shl rax, 4
    mov r13, qword ptr [r14 + rax]
    mov rbx, qword ptr [r14 + rax + 8]
    cmp r13, rbx; jge 882f
    mov r8, qword ptr [rsp + 256]; shl r8, 3
    mov r9, qword ptr [rsp + 288]
    add r8, r9; shl r8, 4
    mov qword ptr [r12 + 80 + r8], r13
    mov qword ptr [r12 + 88 + r8], rbx
    inc r9
    mov qword ptr [rsp + 288], r9
882:
    inc rcx; jmp 88b
885:
    mov rax, qword ptr [rsp + 256]
    mov rdx, qword ptr [rsp + 288]
    mov qword ptr [r12 + 64 + rax * 8], rdx
    inc rax
    mov qword ptr [rsp + 256], rax
    jmp 81b
89:
    xor eax, eax
    add rsp, 312
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret

90: # sort_worker(rdi=start, rsi=end_excl, rdx=ctx) -> 0
    push rbx; push r12; push r13; push r14; push r15 # rsp % 16 == 0
    mov r12, rdx
    mov r13, rdi
    mov r14, rsi
91: cmp r13, r14; jge 93f
    mov rax, r13; shl rax, 4
    mov rbx, qword ptr [r12 + 336 + rax] # a
    mov r15, qword ptr [r12 + 344 + rax] # b
    cmp rbx, r15; jge 92f
    mov rsi, r15; sub rsi, rbx; inc rsi # sub_len
    mov cl, byte ptr [r12 + 24]
    mov rdi, rbx; shl rdi, cl; add rdi, qword ptr [r12 + 0]
    xor edx, edx; lea rcx, [rsi - 1]
    call qword ptr [r12 + 16]           # seq_fn
92: inc r13; jmp 91b
93: xor eax, eax
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
.Lrt_par_slice_dc_end:

# __rt_par_accept(rdi=worker_fn, rsi=snap) - spawns up to 8 accept worker threads (Linux x86_64)
.Lrt_par_accept_start:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 136                        # 8 + 48 + 136 = 192 (16B aligned)
    mov r12, rdi                        # worker_fn
    mov r13, rsi                        # snap
    xor edi, edi; mov esi, 128; mov rdx, rsp
    mov eax, 204                        # SYS_SCHED_GETAFFINITY
    syscall
    mov r14d, 1
    test rax, rax; jle 25f
    xor r14d, r14d; xor ecx, ecx
22: cmp rcx, rax; jae 25f
    movzx edx, byte ptr [rsp + rcx]
23: test edx, edx; jz 24f
    mov r10d, edx; and r10d, 1; add r14, r10; shr edx, 1; jmp 23b
24: inc rcx; jmp 22b
25: cmp r14, 8; jbe 26f
    mov r14d, 8                         # cap at 8 accept workers (saturates loopback, tiny RSS)
26: cmp r14, 1; jle 40f
    lea rsi, [r14 - 1]
    shl rsi, 16                         # (W - 1) * 64 KiB lazily committed stacks
    xor edi, edi; mov edx, 3; mov r10d, 0x4022; mov r8, -1; xor r9d, r9d
    mov eax, 9                          # SYS_MMAP
    syscall
    test rax, rax; js 40f
    mov r15, rax
    mov ebx, 1
29: cmp rbx, r14; jae 40f
    lea rdi, [rbx - 1]; shl rdi, 16; add rdi, r15
    mov esi, 4096; xor edx, edx
    mov eax, 10                         # SYS_MPROTECT guard page
    syscall
    mov rsi, rbx; shl rsi, 16; add rsi, r15
    mov qword ptr [rsi - 8], r12        # worker_fn
    mov qword ptr [rsi - 16], r13       # snap
    sub rsi, 16                         # child rsp (16B aligned)
    mov edi, 0x10F00                    # CLONE_VM|FS|FILES|SIGHAND|THREAD
    xor edx, edx; xor r10d, r10d; xor r8d, r8d
    mov eax, 56                         # SYS_CLONE
    syscall
    test rax, rax; jz 50f
    js 40f
    inc rbx; jmp 29b
40: # Main thread joins accept pool
    mov rdi, r13
    call r12
    add rsp, 136
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret
50: # Child accept worker (rsp % 16 == 0)
    pop rdi                             # snap
    pop rax                             # worker_fn
    call rax
    xor edi, edi
    mov eax, 60                         # SYS_EXIT (thread exit)
    syscall
.Lrt_par_accept_end:

# cg_emit_par_slice_dc_wrapper(rdi=FnSym ptr)
# Emits parallel entry stub + leaf part_fn, then aligns and sets cg_cur_seq_off for seq_fn.
cg_emit_par_slice_dc_wrapper:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 56                         # [rsp+0..24] j1,j2,j3,lea_part,lea_seq; +40 elem_shift

    mov r12, rdi
    # Determine elem_shift from param 0 type
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx eax, byte ptr [rax + NODE_OFF_TYPE]
    and eax, 15
    lea rcx, [rip + .Lsize_log]
    movzx eax, byte ptr [rcx + rax]
    mov qword ptr [rsp + 40], rax

    # Entry stub: if (lo < 0 || hi >= len || hi - lo < 1024) jmp seq_fn
    # test rdx, rdx (48 85 D2); js seq (0F 88 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xD2; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x88; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 0], rax
    xor edi, edi; call emit_u32
    # cmp rcx, rsi (48 39 F1); jge seq (0F 8D <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xF1; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x8D; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 8], rax
    xor edi, edi; call emit_u32
    # mov rax, rcx (48 89 C8); sub rax, rdx (48 29 D0); cmp rax, 1024 (48 3D 00 04 00 00); jl seq
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC8; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x29; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x3D; call emit_u8; mov edi, 1024; call emit_u32
    mov edi, 0x0F; call emit_u8; mov edi, 0x8C; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 16], rax
    xor edi, edi; call emit_u32
    # lea r8, [rip + part_fn] (4C 8D 05 <disp32>); lea r9, [rip + seq_fn] (4C 8D 0D <disp32>)
    mov edi, 0x4C; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 24], rax
    xor edi, edi; call emit_u32
    mov edi, 0x4C; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x0D; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 32], rax
    xor edi, edi; call emit_u32
    # mov r10d, elem_shift (41 BA <u32>); sub rsp, 8; call __rt_par_slice_dc; add rsp, 8; ret
    mov edi, 0x41; call emit_u8; mov edi, 0xBA; call emit_u8
    mov edi, dword ptr [rsp + 40]; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xEC; call emit_u8; mov edi, 8; call emit_u8
    mov edi, HELPER_PAR_SLICE_DC
    mov esi, HBIT_PAR_SLICE_DC | HBIT_PAR_FOR
    call emit_call_helper
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC4; call emit_u8; mov edi, 8; call emit_u8
    mov edi, 0xC3; call emit_u8

    # --- Emit leaf part_fn(rdi=xs_ptr, rsi=xs_len, rdx=lo, rcx=hi) -> rax=mid ---
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov r9, qword ptr [rsp + 24]
    lea rcx, [r9 + 4]; sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r9], eax

    call cg_facts_reset
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax                            # NODE_FN ptr
    mov qword ptr [rip + cg_cur_fn_node], r13
    mov qword ptr [rip + cg_cur_nparams], 3
    mov qword ptr [rip + cg_cur_tre_kind], 0
    mov qword ptr [rip + cg_tail_void_stmt], -1
    mov qword ptr [rip + cg_par_acc_id], -1
    mov qword ptr [rip + cg_void_sw_done], 0
    mov qword ptr [rip + cg_sw_done], 0
    mov qword ptr [rip + cg_inl_ret], 0
    mov qword ptr [rip + cg_tre_add_ret], 0
    mov qword ptr [rip + cg_used_callee_mask], 0
    mov qword ptr [rip + cg_has_frame], 0
    mov qword ptr [rip + cg_cur_fn_has_drop], 0
    mov qword ptr [rip + cg_pad_rsp], 0
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    lea rcx, [rip + g_par_sdc_split]
    mov rax, qword ptr [rcx + rax * 8]
    mov qword ptr [rip + cg_sdc_stop_stmt], rax

    # Allocate all vars in leaf9 pool (zero calls inside partition phase)
    movzx r14d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d; xor r9d, r9d; xor r11d, r11d
    lea rbx, [rip + .Lpool_leaf9]
    lea r10, [rip + cg_var_loc]
.Lpfs_av:
    cmp r8d, r14d; jae .Lpfs_av_done
    cmp r8d, CG_MAX_VARS; jae .Lpfs_av_done
    cmp r11d, 9; jae .Lpfs_spill
    movzx eax, byte ptr [rbx + r11]
    inc r11d
    mov dword ptr [r10 + r8 * 4], eax
    cmp eax, 4; jb .Lpfs_anext
    sub eax, 4
    mov rdx, 1; mov ecx, eax; shl rdx, cl
    or qword ptr [rip + cg_used_callee_mask], rdx
    jmp .Lpfs_anext
.Lpfs_spill:
    add r9d, 8; mov eax, r9d; neg eax
    mov dword ptr [r10 + r8 * 4], eax
.Lpfs_anext:
    inc r8d; jmp .Lpfs_av
.Lpfs_av_done:
    # Push used callee-saved regs + optional frame
    xor r10d, r10d; xor ebx, ebx
.Lpfs_push:
    cmp ebx, 5; jae .Lpfs_frame
    mov rax, qword ptr [rip + cg_used_callee_mask]
    bt rax, rbx; jnc 1f
    push r9; push r10
    lea edi, [ebx + 4]; call emit_push_reg
    pop r10; pop r9
    inc r10d
1:  inc ebx; jmp .Lpfs_push
.Lpfs_frame:
    test r9d, r9d; jz .Lpfs_params
    mov qword ptr [rip + cg_has_frame], 1
    push r9; push r10
    mov edi, 0x55; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE5; call emit_u8
    pop r10; pop r9
    inc r10d
    add r9d, 15; and r9d, -16
    test r10d, 1; jnz 2f
    add r9d, 8
2:  mov qword ptr [rip + cg_frame_bytes], r9
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xEC; call emit_u8
    mov edi, r9d; call emit_u32
.Lpfs_params:
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx
.Lpfs_pl:
    cmp r14, -1; je .Lpfs_body
    cmp ebx, 6; jae .Lpfs_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, ebx
    call cg_copy_abi_param
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 3f
    cmp ecx, TY_ARRAY_BASE; jae 3f
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi; mov esi, ebx
    call cg_copy_abi_param
    inc ebx
3:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lpfs_pl
.Lpfs_body:
    # Emit partition statements S1 .. S_{k-3} (stopping at cg_sdc_stop_stmt)
    mov rax, qword ptr [r13 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]   # S0
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT] # S1
    call cg_emit_stmts
    mov qword ptr [rip + cg_sdc_stop_stmt], -1
    # Return mid_sym in RAX
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    lea rcx, [rip + g_par_sdc_mid]
    mov edi, dword ptr [rcx + rax * 8]
    call cg_load_var_rax
    call cg_emit_epilogue
    call cg_flush_traps
    call cg_facts_reset

    # Align sequential seq_fn entry to 16 bytes & patch j1, j2, j3, lea_seq
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_cur_seq_off], rax
    mov r8, qword ptr [rip + g_code_buf]
    mov r9, qword ptr [rsp + 0];  lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rsp + 8];  lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rsp + 16]; lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rsp + 32]; lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx

    add rsp, 56
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# SSE2 is available on all desktop x86_64 targets. The two accumulators
# cover four i64 elements per iteration and never read beyond the slice.
# rsi = data, rcx = element count, rax = initial value and result.
.macro FOLD_I64 name, vecop, scalarop
.Lfold_\name:
    cmp rcx, 4
    jl 2f
    movq xmm0, rax
    pxor xmm1, xmm1
1:  movdqu xmm2, [rsi]
    movdqu xmm3, [rsi + 16]
    \vecop xmm0, xmm2
    \vecop xmm1, xmm3
    add rsi, 32
    sub rcx, 4
    cmp rcx, 4
    jge 1b
    \vecop xmm0, xmm1
    pshufd xmm1, xmm0, 0x4E
    \vecop xmm0, xmm1
    movq rax, xmm0
2:  test rcx, rcx
    jle 4f
3:  \scalarop rax, qword ptr [rsi]
    add rsi, 8
    dec rcx
    jnz 3b
4:
.Lfold_\name\()_end:
.endm
FOLD_I64 sum, paddq, add
FOLD_I64 xor, pxor, xor

SEC_RODATA
.Lfc_swap_tab:  .byte TOK_EQ, TOK_NEQ, TOK_GT, TOK_GE, TOK_LT, TOK_LE
.Lfc_inv_tab:   .byte TOK_NEQ, TOK_EQ, TOK_GE, TOK_GT, TOK_LE, TOK_LT
.Lcg_main:      .asciz "main"
.Lcg_s_x86_64:  .ascii "x86_64"
.Lcg_no_main:   .asciz "error[E0302]: missing entry point function 'main'\n  caused by: executable targets require either 'function main()' or top-level statements\n  help / what you can do: add 'function main() { ... }' to your source file\n"
# Narrow-type normalization: `movsx/movzx rcx, <low part of rax>` and the same into rax,
# indexed by (type - TY_I8): i8, i16, i32, u8, u16, u32
.Lnop_tab:  .byte 0x90,0,0,0,0,0,0,0, 0x66,0x90,0,0,0,0,0,0, 0x0F,0x1F,0x00,0,0,0,0,0, 0x0F,0x1F,0x40,0x00,0,0,0,0
            .byte 0x0F,0x1F,0x44,0x00,0x00,0,0,0, 0x66,0x0F,0x1F,0x44,0x00,0x00,0,0
            .byte 0x0F,0x1F,0x80,0x00,0x00,0x00,0x00,0, 0x0F,0x1F,0x84,0x00,0x00,0x00,0x00,0x00
.Lnorm_rcx: .byte 0x48,0x0F,0xBE,0xC8, 0x48,0x0F,0xBF,0xC8, 0x48,0x63,0xC8,0, 0x0F,0xB6,0xC8,0, 0x0F,0xB7,0xC8,0, 0x89,0xC1,0,0
.Lnorm_rax: .byte 0x48,0x0F,0xBE,0xC0, 0x48,0x0F,0xBF,0xC0, 0x48,0x63,0xC0,0, 0x0F,0xB6,0xC0,0, 0x0F,0xB7,0xC0,0, 0x89,0xC0,0,0
.Lnorm_len: .byte 4, 4, 3, 3, 3, 2
# Element load `rax <- [rsi]` / store `[rsi] <- rax` per type id (void..u64, f32, f64)
.Lld_rsi:
    .byte 0x48,0x8B,0x06,0, 0x48,0x8B,0x06,0, 0x0F,0xB6,0x06,0, 0x48,0x8B,0x06,0
    .byte 0x48,0x8B,0x06,0, 0x48,0x0F,0xBE,0x06, 0x48,0x0F,0xBF,0x06, 0x48,0x63,0x06,0
    .byte 0x0F,0xB6,0x06,0, 0x0F,0xB7,0x06,0, 0x8B,0x06,0,0, 0x48,0x8B,0x06,0
    .byte 0x8B,0x06,0,0, 0x48,0x8B,0x06,0
.Lld_rsi_len: .byte 3, 3, 3, 3, 3, 4, 4, 3, 3, 3, 2, 3, 2, 3
.Lst_rsi:
    .byte 0x48,0x89,0x06,0, 0x48,0x89,0x06,0, 0x88,0x06,0,0, 0x48,0x89,0x06,0
    .byte 0x48,0x89,0x06,0, 0x88,0x06,0,0, 0x66,0x89,0x06,0, 0x89,0x06,0,0
    .byte 0x88,0x06,0,0, 0x66,0x89,0x06,0, 0x89,0x06,0,0, 0x48,0x89,0x06,0
    .byte 0x89,0x06,0,0, 0x48,0x89,0x06,0
.Lst_rsi_len: .byte 3, 3, 2, 3, 3, 2, 3, 2, 2, 3, 2, 3, 2, 3
.Lsize_log:   .byte 0, 3, 0, 3, 3, 0, 1, 2, 0, 1, 2, 3, 2, 3

# SSE2 float machine-code snippets
.Lmb_f64_in:     .byte 0x66,0x48,0x0F,0x6E,0xC0, 0x66,0x48,0x0F,0x6E,0xC9
.Lmb_f64_out:    .byte 0x66,0x48,0x0F,0x7E,0xC0
.Lmb_f32_in:     .byte 0x66,0x0F,0x6E,0xC0, 0x66,0x0F,0x6E,0xC9
.Lmb_f32_out:    .byte 0x66,0x0F,0x7E,0xC0
.Lmb_fcmp_eq:    .byte 0x0F,0x94,0xC0, 0x0F,0x9B,0xC2, 0x20,0xD0, 0x0F,0xB6,0xC0
.Lmb_fcmp_neq:   .byte 0x0F,0x95,0xC0, 0x0F,0x9A,0xC2, 0x08,0xD0, 0x0F,0xB6,0xC0
.Lmb_si_f64:     .byte 0xF2,0x48,0x0F,0x2A,0xC0, 0x66,0x48,0x0F,0x7E,0xC0
.Lmb_si_f32:     .byte 0xF3,0x48,0x0F,0x2A,0xC0, 0x66,0x0F,0x7E,0xC0
.Lmb_f64_f32:    .byte 0x66,0x48,0x0F,0x6E,0xC0, 0xF2,0x0F,0x5A,0xC0, 0x66,0x0F,0x7E,0xC0
.Lmb_f32_f64:    .byte 0x66,0x0F,0x6E,0xC0, 0xF3,0x0F,0x5A,0xC0, 0x66,0x48,0x0F,0x7E,0xC0
.Lmb_edi_f32_f64:.byte 0x66,0x0F,0x6E,0xC7, 0xF3,0x0F,0x5A,0xC0, 0x66,0x48,0x0F,0x7E,0xC7
.Lmb_f32_to_x0:  .byte 0x66,0x0F,0x6E,0xC0, 0xF3,0x0F,0x5A,0xC0
.Lmb_f64_si:     .byte 0xF2,0x48,0x0F,0x2C,0xC0
.Lmb_u64_f64:
    .byte 0x48,0x85,0xC0, 0x79,0x17
    .byte 0x48,0x89,0xC2, 0x48,0xD1,0xE8, 0x83,0xE2,0x01, 0x48,0x09,0xD0
    .byte 0xF2,0x48,0x0F,0x2A,0xC0, 0xF2,0x0F,0x58,0xC0, 0xEB,0x05
    .byte 0xF2,0x48,0x0F,0x2A,0xC0, 0x66,0x48,0x0F,0x7E,0xC0
.Lmb_u64_f64_end:
.Lmb_u64_f32:
    .byte 0x48,0x85,0xC0, 0x79,0x17
    .byte 0x48,0x89,0xC2, 0x48,0xD1,0xE8, 0x83,0xE2,0x01, 0x48,0x09,0xD0
    .byte 0xF3,0x48,0x0F,0x2A,0xC0, 0xF3,0x0F,0x58,0xC0, 0xEB,0x05
    .byte 0xF3,0x48,0x0F,0x2A,0xC0, 0x66,0x0F,0x7E,0xC0
.Lmb_u64_f32_end:
.Lmb_f64_u64:
    .byte 0x48,0xB9,0x00,0x00,0x00,0x00,0x00,0x00,0xE0,0x43
    .byte 0x66,0x48,0x0F,0x6E,0xC9, 0x66,0x0F,0x2E,0xC1, 0x72,0x10
    .byte 0xF2,0x0F,0x5C,0xC1, 0xF2,0x48,0x0F,0x2C,0xC0, 0x48,0x0F,0xBA,0xF8,0x3F, 0xEB,0x05
    .byte 0xF2,0x48,0x0F,0x2C,0xC0
.Lmb_f64_u64_end:
.Lparam_modrm:  .byte 0xBD, 0xB5, 0x95, 0x8D, 0x85, 0x8D

# Canonical reg_id table: 0=r10, 1=r11, 2=r8, 3=r9, 4=rbx, 5=r12, 6=r13, 7=r14, 8=r15
.Lreg_r3:       .byte 2, 3, 0, 1, 3, 4, 5, 6, 7
.Lreg_hi:       .byte 1, 1, 1, 1, 0, 1, 1, 1, 1
.Lreg_hw:       .byte 10, 11, 8, 9, 3, 12, 13, 14, 15
# SysV ABI incoming param regs: rdi(7,0), rsi(6,0), rdx(2,0), rcx(1,0), r8(0,1), r9(1,1)
.Labi_r3:       .byte 7, 6, 2, 1, 0, 1
.Labi_hw:       .byte 7, 6, 2, 1, 8, 9
.Labi_hi:       .byte 0, 0, 0, 0, 1, 1

# Allocation pools
.Lpool_leaf9:    .byte 0, 1, 2, 3, 4, 5, 6, 7, 8
.Lpool_leaf9_hi: .byte 0, 1, 4, 5, 6, 7, 8, 2, 3
.Lpool_leaf7:    .byte 0, 1, 4, 5, 6, 7, 8
.Lpool_nonleaf5: .byte 4, 5, 6, 7, 8
.Lpool_caller4:  .byte 0, 1, 2, 3

# SysV ABI C call reg load encodings: mov <rdi,rsi,rdx,rcx,r8,r9>, [rsp + disp8/32]
.Lext_reg_rex:   .byte 0x48, 0x48, 0x48, 0x48, 0x4C, 0x4C
.Lext_reg_mod:   .byte 0x7C, 0x74, 0x54, 0x4C, 0x44, 0x4C

.Lcg_ext_err:
    .asciz "error[E0501]: extern \"C\" calls require object output (--obj or --target linux-kernel)\n  caused by: static ELF64 mode has no dynamic linker to resolve foreign symbols\n  help / what you can do: compile an object file with 'luma build --obj file.lm -o file.o' and link with 'cc file.o -l<lib>'\n"
.Lcg_kern_print_err:
    .asciz "error[E0501]: print/println cannot be used with freestanding --target linux-kernel\n  caused by: kernel object files cannot invoke Linux userspace write syscalls\n  help / what you can do: remove print/println for '--target linux-kernel', or use '--obj' for hosted Linux C linking\n"
.Lcg_net_err:
    .asciz "error[E0501]: built-in 'net' module requires a hosted OS target (x86_64, linux-arm64, macos-arm64, macos-x86_64, windows-x86_64)\n  caused by: freestanding/object targets do not emit standalone OS socket calls\n  help / what you can do: build with a hosted target, or use extern \"C\" for custom socket linking\n"
.Lcg_s_true:   .asciz "true"
.Lcg_s_false:  .asciz "false"
.Lcg_s_assert: .asciz "assertion failed"
.Lcg_asm_err:  .asciz "error[E0501]: unknown or unsupported inline asm instruction for x86_64\n  help / what you can do: use supported instructions (nop, cli, sti, hlt, pause, mfence, lfence, sfence, cpuid, rdtsc, syscall, sysretq, iretq, ud2, wbinvd, invd, cld, std, int3, rdmsr, wrmsr, swapgs, ret, or .byte 0xNN)\n"
.Lasm_dotbyte: .asciz ".byte "
.Lasm_s_nop:   .asciz "nop"
.Lasm_s_cli:   .asciz "cli"
.Lasm_s_sti:   .asciz "sti"
.Lasm_s_hlt:   .asciz "hlt"
.Lasm_s_pause: .asciz "pause"
.Lasm_s_ud2:   .asciz "ud2"
.Lasm_s_ret:   .asciz "ret"
.Lasm_s_iretq: .asciz "iretq"
.Lasm_s_sysc:  .asciz "syscall"
.Lasm_s_sysr:  .asciz "sysretq"
.Lasm_s_cpuid: .asciz "cpuid"
.Lasm_s_rdtsc: .asciz "rdtsc"
.Lasm_s_mf:    .asciz "mfence"
.Lasm_s_lf:    .asciz "lfence"
.Lasm_s_sf:    .asciz "sfence"
.Lasm_s_wb:    .asciz "wbinvd"
.Lasm_s_invd:  .asciz "invd"
.Lasm_s_cld:   .asciz "cld"
.Lasm_s_std:   .asciz "std"
.Lasm_s_int3:  .asciz "int3"
.Lasm_s_rdmsr: .asciz "rdmsr"
.Lasm_s_wrmsr: .asciz "wrmsr"
.Lasm_s_swpgs: .asciz "swapgs"
.Lasm_s_leave: .asciz "leave"
.Lcg_empty_cstr: .asciz ""
SEC_RELRO
.p2align 3
.Lasm_x64_tab:
    .quad .Lasm_s_nop;   .byte 1, 0x90, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_cli;   .byte 1, 0xFA, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_sti;   .byte 1, 0xFB, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_hlt;   .byte 1, 0xF4, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_pause; .byte 2, 0xF3, 0x90, 0, 0, 0, 0, 0
    .quad .Lasm_s_ud2;   .byte 2, 0x0F, 0x0B, 0, 0, 0, 0, 0
    .quad .Lasm_s_ret;   .byte 1, 0xC3, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_iretq; .byte 2, 0x48, 0xCF, 0, 0, 0, 0, 0
    .quad .Lasm_s_sysc;  .byte 2, 0x0F, 0x05, 0, 0, 0, 0, 0
    .quad .Lasm_s_sysr;  .byte 3, 0x48, 0x0F, 0x07, 0, 0, 0, 0
    .quad .Lasm_s_cpuid; .byte 2, 0x0F, 0xA2, 0, 0, 0, 0, 0
    .quad .Lasm_s_rdtsc; .byte 2, 0x0F, 0x31, 0, 0, 0, 0, 0
    .quad .Lasm_s_mf;    .byte 3, 0x0F, 0xAE, 0xF0, 0, 0, 0, 0
    .quad .Lasm_s_lf;    .byte 3, 0x0F, 0xAE, 0xE8, 0, 0, 0, 0
    .quad .Lasm_s_sf;    .byte 3, 0x0F, 0xAE, 0xF8, 0, 0, 0, 0
    .quad .Lasm_s_wb;    .byte 2, 0x0F, 0x09, 0, 0, 0, 0, 0
    .quad .Lasm_s_invd;  .byte 2, 0x0F, 0x08, 0, 0, 0, 0, 0
    .quad .Lasm_s_cld;   .byte 1, 0xFC, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_std;   .byte 1, 0xFD, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_int3;  .byte 1, 0xCC, 0, 0, 0, 0, 0, 0
    .quad .Lasm_s_rdmsr; .byte 2, 0x0F, 0x32, 0, 0, 0, 0, 0
    .quad .Lasm_s_wrmsr; .byte 2, 0x0F, 0x30, 0, 0, 0, 0, 0
    .quad .Lasm_s_swpgs; .byte 3, 0x0F, 0x01, 0xF8, 0, 0, 0, 0
    .quad .Lasm_s_leave; .byte 1, 0xC9, 0, 0, 0, 0, 0, 0
    .quad 0, 0
