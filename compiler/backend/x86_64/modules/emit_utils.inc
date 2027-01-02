# compiler/backend/x86_64/modules/emit_utils.inc — x86_64 encoders, var access, divmod & traps

# Low-Level Byte & Register Encoding Primitives
.global emit_u8
emit_u8:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov byte ptr [rcx + rax], dil
    inc rax
    mov qword ptr [rip + g_code_len], rax
    ret

emit_u16:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov word ptr [rcx + rax], di
    add rax, 2
    mov qword ptr [rip + g_code_len], rax
    ret

# The fourth byte is written too; the next instruction replaces it.
emit_u24:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 3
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

.global emit_bytes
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

.equ X64_RO_HT_CAP,         4096
.equ X64_RO_HT_MASK,        4095
.equ X64_RO_HT_MAX_LOAD,    3072
.equ X64_RO_HT_MAX_PROBE,   16

SEC_BSS
.p2align 3
x64_ro_ht_cnt:      .quad 0
x64_ro_ht_off:      .space X64_RO_HT_CAP * 4    # ro_off + 1 (0 = empty)
x64_ro_ht_len:      .space X64_RO_HT_CAP * 4    # string byte length
x64_ro_ht_hash:     .space X64_RO_HT_CAP * 4    # FNV-1a 32-bit hash
SEC_TEXT

# x64_ro_ht_reset(): clear string literal deduplication table at start of each build (#801)
x64_ro_ht_reset:
    cmp qword ptr [rip + x64_ro_ht_cnt], 0
    je 1f
    mov qword ptr [rip + x64_ro_ht_cnt], 0
    lea rdi, [rip + x64_ro_ht_off]
    mov esi, X64_RO_HT_CAP * 4
    jmp mem_zero
1:  ret

# add_rodata_cstr(rdi=ptr, rsi=len) -> rax (offset in g_rodata_buf, NUL-terminated, deduplicated #801)
add_rodata_cstr:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r13, rdi                            # r13 = ptr
    mov r12, rsi                            # r12 = len

    # Auto-reset if g_rodata_len was cleared for a new build without calling x64_ro_ht_reset
    cmp qword ptr [rip + g_rodata_len], 0
    jne .Lxro_hash_init
    cmp qword ptr [rip + x64_ro_ht_cnt], 0
    je .Lxro_hash_init
    call x64_ro_ht_reset

.Lxro_hash_init:
    # FNV-1a 32-bit hash of ptr[0..len)
    mov r14d, 2166136261
    xor ecx, ecx
.Lxro_hash:
    cmp rcx, r12
    jae .Lxro_probe_init
    movzx edx, byte ptr [r13 + rcx]
    xor r14d, edx
    imul r14d, r14d, 16777619
    inc rcx
    jmp .Lxro_hash

.Lxro_probe_init:
    mov ebx, r14d
    and ebx, X64_RO_HT_MASK                 # current slot
    mov r15d, -1                            # empty slot index (-1 = none)
    xor ecx, ecx                            # probe count
.Lxro_probe:
    cmp ecx, X64_RO_HT_MAX_PROBE
    jae .Lxro_miss
    lea rax, [rip + x64_ro_ht_off]
    mov edx, dword ptr [rax + rbx * 4]
    test edx, edx
    jz .Lxro_empty
    lea rax, [rip + x64_ro_ht_hash]
    cmp dword ptr [rax + rbx * 4], r14d
    jne .Lxro_next
    lea rax, [rip + x64_ro_ht_len]
    cmp dword ptr [rax + rbx * 4], r12d
    jne .Lxro_next
    # Candidate match: compare bytes with slice_eq
    dec edx                                 # candidate ro_off
    push rcx
    push rdx
    mov rdi, qword ptr [rip + g_rodata_buf]
    add rdi, rdx
    mov rsi, r12
    mov rdx, r13
    mov rcx, r12
    call slice_eq
    pop rdx
    pop rcx
    test eax, eax
    jz .Lxro_next
    mov eax, edx                            # deduplication hit!
    jmp .Lxro_ret
.Lxro_next:
    inc ebx
    and ebx, X64_RO_HT_MASK
    inc ecx
    jmp .Lxro_probe
.Lxro_empty:
    mov r15d, ebx

.Lxro_miss:
    mov rbx, qword ptr [rip + g_rodata_len]
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rdi, [rax + rbx]
    mov rsi, r13
    mov rdx, r12
    call mem_copy
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rcx, [rbx + r12]
    mov byte ptr [rax + rcx], 0
    inc rcx
    mov qword ptr [rip + g_rodata_len], rcx
    cmp r15d, 0
    jl .Lxro_done
    mov rax, qword ptr [rip + x64_ro_ht_cnt]
    cmp rax, X64_RO_HT_MAX_LOAD
    jae .Lxro_done
    lea rcx, [rip + x64_ro_ht_off]
    lea edx, [rbx + 1]
    mov dword ptr [rcx + r15 * 4], edx
    lea rcx, [rip + x64_ro_ht_len]
    mov dword ptr [rcx + r15 * 4], r12d
    lea rcx, [rip + x64_ro_ht_hash]
    mov dword ptr [rcx + r15 * 4], r14d
    inc rax
    mov qword ptr [rip + x64_ro_ht_cnt], rax
.Lxro_done:
    mov rax, rbx
.Lxro_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# add_rodata_fn_name(rdi=ptr, rsi=len) -> rax
# Adds a function name to rodata for --release traps, formatting Struct$method as Struct.method (#697).
add_rodata_fn_name:
    xor ecx, ecx
.Lxrf_scan:
    cmp rcx, rsi
    jae add_rodata_cstr
    cmp byte ptr [rdi + rcx], '$'
    je .Lxrf_has_dollar
    inc rcx
    jmp .Lxrf_scan
.Lxrf_has_dollar:
    cmp rsi, 512
    ja .Lxrf_direct
    push rbp
    mov rbp, rsp
    sub rsp, 512
    xor ecx, ecx
.Lxrf_copy:
    cmp rcx, rsi
    jae .Lxrf_add
    mov al, byte ptr [rdi + rcx]
    cmp al, '$'
    jne 1f
    mov al, '.'
1:  mov byte ptr [rsp + rcx], al
    inc rcx
    jmp .Lxrf_copy
.Lxrf_add:
    mov rdi, rsp
    call add_rodata_cstr
    leave
    ret
.Lxrf_direct:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    cmp qword ptr [rip + g_rodata_len], 0
    jne .Lxrf_dwrite
    cmp qword ptr [rip + x64_ro_ht_cnt], 0
    je .Lxrf_dwrite
    call x64_ro_ht_reset
.Lxrf_dwrite:
    mov r8, qword ptr [rip + g_rodata_len]
    mov r9, qword ptr [rip + g_rodata_buf]
    lea r10, [r9 + r8]
    xor ecx, ecx
.Lxrf_dloop:
    cmp rcx, r12
    jae .Lxrf_dfin
    mov al, byte ptr [rbx + rcx]
    cmp al, '$'
    jne 2f
    mov al, '.'
2:  mov byte ptr [r10 + rcx], al
    inc rcx
    jmp .Lxrf_dloop
.Lxrf_dfin:
    mov byte ptr [r10 + r12], 0
    lea rax, [r8 + r12 + 1]
    mov qword ptr [rip + g_rodata_len], rax
    mov rax, r8
    pop r13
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
    call emit_zero32
    pop rdx
    mov edi, r8d
    mov esi, PATCH_HELPER
    call patch_add_plain
    ret

emit_call_helper2:
    or qword ptr [rip + g_used_helpers2], rsi
    push rbx
    push rdi
    mov edi, 0xE8
    call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    pop rdx
    mov edi, ebx
    mov esi, PATCH_HELPER
    call patch_add_plain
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

# emit_op_rr(edi=opcode, esi=dst_reg_id, edx=src_reg_id) -> op dst, src (r/m64=dst, r64=src)
emit_op_rr:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12d, esi
    mov r13d, edx
    lea rcx, [rip + .Lreg_hi]
    movzx eax, byte ptr [rcx + r13]     # hi_src -> REX.R (bit 2)
    shl eax, 2
    movzx edx, byte ptr [rcx + r12]     # hi_dst -> REX.B (bit 0)
    or eax, edx
    or eax, 0x48
    mov edi, eax
    call emit_u8
    mov edi, ebx
    call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx eax, byte ptr [rcx + r13]     # r3_src -> reg field
    shl eax, 3
    movzx edx, byte ptr [rcx + r12]     # r3_dst -> rm field
    or eax, edx
    or eax, 0xC0
    mov edi, eax
    call emit_u8
    pop r13
    pop r12
    pop rbx
    ret

# emit_mov_rr(edi=dst_reg_id, esi=src_reg_id) -> mov dst, src
emit_mov_rr:
    mov edx, esi
    mov esi, edi
    mov edi, 0x89
    jmp emit_op_rr

# emit_cmp_rr(edi=lhs_reg_id, esi=rhs_reg_id) -> cmp lhs, rhs (39 /r: cmp r/m, r)
emit_cmp_rr:
    mov edx, esi
    mov esi, edi
    mov edi, 0x39
    jmp emit_op_rr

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
    mov edi, edi
    lea rax, [rip + .Lreg_hw]
    movzx edi, byte ptr [rax + rdi]
    jmp emit_pop_hw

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
    cmp edx, 4
    jne 9f
    dec qword ptr [rip + g_patch_count]     # the reference goes with its instruction
9:  ret

# cg_rax_take(edi=dst hardware reg): mov dst, rax where rax is dead afterwards
cg_rax_take:
    push rbx
    mov ebx, edi
    call cg_rax_reuse
    test eax, eax
    jz 1f
    mov edi, ebx
    call cg_rax_put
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

# cg_rax_put(edi=dst hardware reg, rdx=kind, rcx=value): what cg_rax_reuse removed, in dst
cg_rax_put:
    mov rsi, rcx
    cmp edx, 1
    je emit_mov_hw_imm
    ja 2f
    cmp esi, edi
    jne emit_mov_hw
    ret
2:  cmp edx, 3
    je 3f
    ja emit_lea_rodata
    mov rdx, qword ptr [rip + cg_rax_disp]
    jmp emit_lea_hw
3:  mov esi, edi
    mov rdx, rcx
    mov edi, 0x8B
    jmp emit_frame_op

# emit_lea_rodata(edi=dst hardware reg, esi=offset in the constants): lea dst, [rip + constant]
emit_lea_rodata:
    push rsi
    push rdi
    shr edi, 3
    lea edi, [rdi * 4 + 0x48]
    call emit_u8
    mov edi, 0x8D; call emit_u8
    pop rdi
    and edi, 7
    lea edi, [rdi * 8 + 0x05]
    call emit_u8
    pop rdx
    push qword ptr [rip + g_code_len]
    push rdx
    call emit_zero32
    pop rdx
    pop rdi
    mov esi, PATCH_RODATA
    xor ecx, ecx
    jmp patch_add

# cg_rax_undo(rdi=start): an operand was saved by the code at start and a second one evaluated
# after it. rsi = where that one began. If it is a single instruction, remove both and return
# eax = 1 with its kind and value in rdx and rcx.
cg_rax_undo:
    xor eax, eax
    cmp rsi, qword ptr [rip + cg_rax_start]
    jne 9f
    push rdi
    call cg_rax_reuse
    pop rdi
    test eax, eax
    jz 9f
    mov qword ptr [rip + g_code_len], rdi
9:  ret

# cg_arg_simple(rdi=expr idx, r12=call): a single move into the ABI register
# suffices for constants and scalar locals outside the destination registers.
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
    js 1f
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 4
    ja 2f
    mov eax, 1                              # these calls never write r8 or r9
    ret
1:  cmp eax, -0x1000000; je 8f
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    mov eax, dword ptr [rcx + rdi * 4]
    cmp eax, TY_I64; je 3f
    cmp eax, TY_I8; jb 8f
    cmp eax, TY_U64; ja 8f                  # excludes by-reference and aggregate slots
3:  mov eax, 1
    ret
2:  lea rcx, [rip + .Lreg_hw]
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
    jae 3f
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
    xor edx, edx            # /0 = add
    jmp .Lemit_alu_reg_imm

emit_sub_reg_imm:
    mov edx, 5              # /5 = sub

# .Lemit_alu_reg_imm(edi=reg_id, rsi=imm64, edx=modrm_reg_ext)
.Lemit_alu_reg_imm:
    push rbx
    push r12
    mov ebx, edi
    mov r12, rsi
    movsx rax, r12b
    cmp rax, r12
    jne .Leari_32
    mov edi, 0x83
    mov esi, ebx
    call emit_rex_op_rm
    mov edi, r12d
    call emit_u8
    jmp .Leari_ret
.Leari_32:
    mov edi, 0x81
    mov esi, ebx
    call emit_rex_op_rm
    mov edi, r12d
    call emit_u32
.Leari_ret:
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
    mov rcx, qword ptr [rip + cg_var_loc]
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
    movsxd rdx, eax
    mov rcx, qword ptr [rip + g_code_len]
    cmp rcx, qword ptr [rip + cg_rax_copy_end]
    jne 1f
    cmp rdx, qword ptr [rip + cg_rax_copy_hw]
    jne 1f                                  # else rax was just stored there
    mov qword ptr [rip + cg_rax_copy_end], -1
    mov qword ptr [rip + cg_rax_end], -1
    ret
1:  push rcx
    push rdx
    mov edi, 0x8B
    xor esi, esi
    call emit_frame_op
    pop rdx
    pop rdi
    mov esi, 3
    jmp cg_rax_note

# cg_narrow_rax(eax=type): rax holds a value from C, where the unused part of a register can hold
# anything. Emits the sign or zero extension that Luma values have; nothing for 64-bit types.
cg_narrow_rax:
    cmp eax, TY_BOOL; je 2f
    sub eax, TY_I8; jb 1f
    cmp eax, TY_U32 - TY_I8; ja 1f
3:  lea rcx, [rip + .Lnarrow_rax]
    mov edi, dword ptr [rcx + rax * 4]
4:  push rdi
    call emit_u8
    pop rdi
    shr edi, 8
    jnz 4b
    ret
2:  mov eax, TY_U8 - TY_I8
    jmp 3b
1:  ret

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
    jae 3f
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
    pop rsi
    jmp emit_frame_disp
2:  movsxd rax, ecx
    cmp rax, rcx
    jne 4f
    # mov qword ptr [rbp + off], imm32
    push rcx
    mov edi, 0xC748; call emit_u16
    mov edi, 0x85
    pop rax
    pop rsi
    push rax
    call emit_frame_disp
    pop rdi
    jmp emit_u32
4:  xor edi, edi
    mov rsi, rcx
    call emit_mov_hw_imm
3:  mov edx, dword ptr [rsp]
    mov edi, 0x89
    xor esi, esi
    call emit_frame_op
    pop rdx
    movsxd rdx, edx
    mov qword ptr [rip + cg_rax_copy_hw], rdx   # the slot matches rax now
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_rax_copy_end], rax
    ret

# emit_frame_op(edi=opcode, esi=hardware register or /extension, edx=frame offset)
# REX.W with a possible extended register in the ModRM reg field.
emit_frame_op:
    push rdx
    push rsi
    push rdi
    shr esi, 3
    lea edi, [rsi * 4 + 0x48]
    call emit_u8
    pop rdi
    call emit_u8
    pop rcx
    and ecx, 7
    lea edi, [rcx * 8 + 0x85]
    pop rsi
    jmp emit_frame_disp

# emit_frame_disp(edi=ModRM for [rbp+disp32], esi=frame offset)
# Use mod=01 for signed byte offsets. Keep the reg and base fields.
emit_frame_disp:
    push rsi
    movsx eax, sil
    cmp eax, esi
    jne 1f
    sub edi, 0x40
    call emit_u8
    pop rdi
    jmp emit_u8
1:  call emit_u8
    pop rdi
    jmp emit_u32

# Granlund-Montgomery Signed 64-Bit Constant Magic-Number Div / Mod
# compute_magic_s64(rdi=d > 1) -> rax=M, edx=shift_s, ecx=need_add (0/1)
.global compute_magic_s64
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

# Given d > 1 in rdi and 0 <= x <= hi in rsi, return the reciprocal
# M = ceil(2^64 / d) or zero when the high product may be inexact.
# Let e = M*d - 2^64. If hi*e < 2^64, then
# d * low64(x*M) = (x % d)*2^64 + x*e.
cg_remainder_multiplier:
    mov rax, -1; xor edx, edx; div rdi
    lea rcx, [rax + 1]
    lea rax, [rdi - 1]; sub rax, rdx
    mul rsi
    xor eax, eax
    test rdx, rdx; cmovz rax, rcx
    ret

# Emit the high half of low64(x*M) * d. The low product is in the
# generated program's rax, the divisor is in the compiler's rsi.
cg_emit_remainder_high:
    mov edi, 2; call emit_mov_hw_imm
    mov edi, 0xE2F748; call emit_u24  # mul rdx
    mov edi, 2; jmp cg_rax_from_hw

# For (x * a + y) % d, distribute the reciprocal multiply over the sum.
# The two low products can run independently. This requires a proof that
# both source operations are safe and their sum is nonnegative. Limit
# inputs to locals so no call, indexing or side effect can be skipped.
# r13 = dividend node id, r14 = positive constant divisor greater than 1.
cg_try_affine_remainder:
    cmp r15d, TY_I64; jne .Laffrem_no
    lea rax, [r14 - 1]
    test r14, rax; jz .Laffrem_no
    mov rdx, qword ptr [rip + g_nodes]
    mov rdi, r13; shl rdi, NODE_SHIFT; add rdi, rdx
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne .Laffrem_no
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_PLUS; jne .Laffrem_no
    cmp dword ptr [rdi + NODE_OFF_TYPE], TY_I64; jne .Laffrem_no
    mov rax, qword ptr [rdi + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, rdx
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Laffrem_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_STAR; jne .Laffrem_no
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_I64; jne .Laffrem_no
    mov rcx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, rdx
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Laffrem_no
    mov r8, qword ptr [rax + NODE_OFF_A]
    shl r8, NODE_SHIFT; add r8, rdx
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Laffrem_no
    mov r9, qword ptr [rdi + NODE_OFF_B]
    shl r9, NODE_SHIFT; add r9, rdx
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Laffrem_no
    push rbx; push r12; push r15
    mov ebx, dword ptr [r8 + NODE_OFF_SYM]
    mov r12d, dword ptr [r9 + NODE_OFF_SYM]
    mov r15, qword ptr [rcx + NODE_OFF_A]
    push rdi
    mov rdi, rax; call cg_bin_range
    pop rdi
    test eax, eax; jz .Laffrem_fallback
    call cg_bin_range
    test eax, eax; jz .Laffrem_fallback
    test rsi, rsi; js .Laffrem_fallback
    mov rdi, r14; mov rsi, rdx
    call cg_remainder_multiplier
    test rax, rax; jz .Laffrem_fallback
    push rax
    imul r15, rax
    mov edi, ebx; call cg_load_var_rax
    mov edi, 2; mov rsi, r15; call emit_mov_hw_imm
    mov edi, 0xC2AF0F48; call emit_u32      # imul rax, rdx
    mov edi, 1; xor esi, esi; call emit_mov_hw
    mov edi, r12d; call cg_load_var_rax
    mov edi, 2; pop rsi; call emit_mov_hw_imm
    mov edi, 0xC2AF0F48; call emit_u32; mov edi, 0xC80148; call emit_u24  # add rax, rcx
    mov rsi, r14; call cg_emit_remainder_high
    pop r15; pop r12; pop rbx
    mov eax, 1; ret
.Laffrem_fallback:
    pop r15; pop r12; pop rbx
.Laffrem_no:
    xor eax, eax; ret

# cg_emit_magic_divmod(rdi=d > 1, esi=is_mod (0=/, 1=%), edx=1 if x >= 0, rcx=hi_bound)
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
    mov r15, rcx            # hi_bound when nonnegative

    cmp r13d, 3; jne .Lmdm_quotient
    mov rdi, r12; mov rsi, r15
    call cg_remainder_multiplier
    test rax, rax; jz .Lmdm_quotient
    mov edi, 2
    mov rsi, rax
    call emit_mov_hw_imm                    # mov rdx, M
    mov edi, 0xC2AF0F48                     # imul rax, rdx
    call emit_u32
    mov rsi, r12; call cg_emit_remainder_high
    jmp .Lmdm_ret

.Lmdm_quotient:
    # Fast bounded-unsigned path: when 0 <= x <= hi and there exists S in [32..62]
    # with M = ceil(2^S / d) such that hi * M < 2^64 and hi * (M*d - 2^S) < 2^S,
    # floor(x / d) == (x * M) >> S using a single 3-cycle 64-bit imul + shr.
    test r13d, 2
    jz .Lmdm_signed_full
    test r15, r15
    jle .Lmdm_signed_full
    cmp r12, 0x3FFFFFFF
    ja .Lmdm_signed_full
    mov ecx, 62
.Lmdm_fum_try:
    mov rax, 1
    shl rax, cl                             # 2^S
    lea rax, [rax + r12 - 1]                # 2^S + d - 1
    xor edx, edx
    div r12                                 # rax = M = ceil(2^S / d), rdx = rem
    mov r9, rax                             # M
    mov r10, r12
    dec r10
    sub r10, rdx                            # e = M * d - 2^S
    mov rax, r9
    mul r15                                 # rdx:rax = hi * M
    test rdx, rdx
    jnz .Lmdm_fum_next
    mov rax, r10
    mul r15                                 # rdx:rax = hi * e
    test rdx, rdx
    jnz .Lmdm_signed_full
    mov r8, 1
    shl r8, cl                              # 2^S
    cmp rax, r8
    jae .Lmdm_signed_full
    # Found exact single-multiply unsigned magic (M=r9, S=cl)!
    mov r14, r9
    mov ebx, ecx
    test r13d, 1
    jz 1f
    # mov rcx, rax (48 89 C1) - save original x for remainder
    mov edi, 0xC18948; call emit_u24
1:  # movabs rdx, M (48 BA <M>)
    mov edi, 0xBA48; call emit_u16
    mov rdi, r14;  call emit_u64
    # imul rdx, rax (48 0F AF D0)
    mov edi, 0xD0AF0F48; call emit_u32
    # shr rdx, S (48 C1 EA <S>)
    mov edi, 0xC148; call emit_u16
    mov edi, 0xEA; call emit_u8; mov edi, ebx;  call emit_u8
    jmp .Lmdm_sign_done
.Lmdm_fum_next:
    dec ecx
    cmp ecx, 32
    jae .Lmdm_fum_try

.Lmdm_signed_full:
    mov rdi, r12
    call compute_magic_s64
    mov r14, rax            # M
    mov r15d, edx           # s
    mov ebx, ecx            # need_add

    # mov rcx, rax (48 89 C1) - save original x
    mov edi, 0xC18948; call emit_u24
    # movabs rdx, M (48 BA <M>)
    mov edi, 0xBA48; call emit_u16
    mov rdi, r14;  call emit_u64
    test ebx, ebx
    jz 1f
    test r13d, 2
    jz 1f
    # x >= 0 and M >= 2^63: mul rdx (48 F7 E2) gives the high half of x * M directly
    mov edi, 0xE2F748; call emit_u24
    jmp .Lmdm_shift
1:  # imul rdx (48 F7 EA) -> rdx = signed high 64 bits of rax * M
    mov edi, 0xEAF748; call emit_u24

    test ebx, ebx
    jz .Lmdm_shift
    # add rdx, rcx (48 01 CA)
    mov edi, 0xCA0148; call emit_u24

.Lmdm_shift:
    test r15d, r15d
    jz .Lmdm_sign
    # sar rdx, s (48 C1 FA <s>)
    mov edi, 0xFAC148; call emit_u24
    mov edi, r15d; call emit_u8

.Lmdm_sign:
    test r13d, 2
    jnz .Lmdm_sign_done
    # mov rax, rcx (48 89 C8); shr rax, 63 (48 C1 E8 3F); add rdx, rax (48 01 C2)
    movabs rdi, 0x483FE8C148C88948; call emit_u64; mov edi, 0xC201; call emit_u16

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
    mov edi, 0xD26948; call emit_u24
    mov edi, r12d; call emit_u32
    jmp .Lmdm_sub
.Lmdm_mod64:
    # movabs rax, d64; imul rdx, rax (48 0F AF D0)
    mov edi, 0xB848; call emit_u16
    mov rdi, r12;  call emit_u64
    mov edi, 0xD0AF0F48; call emit_u32
.Lmdm_sub:
    # sub rcx, rdx (48 29 D1); mov rax, rcx
    mov edi, 0xD12948; call emit_u24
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
    call cg_patch_chain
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
    movzx ebx, word ptr [rax + FN_OFF_MOD]
    lea rax, [rip + cg_mod_trap]
    mov dword ptr [rax + rbx * 4], 1
    mov edi, 0xE8
    call emit_u8
    mov rdi, qword ptr [rip + g_code_len]
    push rdi
    call emit_zero32
    pop rdi
    mov esi, PATCH_TRAP_MOD
    mov edx, ebx
    call patch_add_plain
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
    mov r15, qword ptr [rip + cg_trap_tab]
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
    call emit_zero32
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
    mov rax, qword ptr [rip + cg_trap_tab]
    add r12, rax
    mov r8, qword ptr [rip + cg_trap_tab]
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
    mov edi, 0x58D4C; call emit_u24  # lea r8, [rip + name]
    mov r14, qword ptr [rip + g_code_len]
    call emit_zero32
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov rdi, qword ptr [rax + FN_OFF_NAME_PTR]
    mov esi, dword ptr [rax + FN_OFF_NAME_LEN]
    call add_rodata_fn_name
    mov edi, r14d
    mov esi, PATCH_RODATA
    mov edx, eax
    call patch_add_plain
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
    call emit_jmp_op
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

