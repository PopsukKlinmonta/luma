# compiler/backend/arm64/modules/emit_utils.inc — Low-level A64 instruction & regalloc utils
SEC_TEXT

# --- Low-level ARM64 instruction emitters ---

# a64_emit32(edi=insn)
.global a64_emit32
a64_emit32:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

.equ A64_RO_HT_CAP,         4096
.equ A64_RO_HT_MASK,        4095
.equ A64_RO_HT_MAX_LOAD,    3072
.equ A64_RO_HT_MAX_PROBE,   16

SEC_BSS
.p2align 3
a64_ro_ht_cnt:      .quad 0
a64_ro_ht_off:      .space A64_RO_HT_CAP * 4    # ro_off + 1 (0 = empty)
a64_ro_ht_len:      .space A64_RO_HT_CAP * 4    # string byte length
a64_ro_ht_hash:     .space A64_RO_HT_CAP * 4    # FNV-1a 32-bit hash
SEC_TEXT

# a64_ro_ht_reset(): clear string literal deduplication table at start of each build (#801)
a64_ro_ht_reset:
    cmp qword ptr [rip + a64_ro_ht_cnt], 0
    je 1f
    mov qword ptr [rip + a64_ro_ht_cnt], 0
    lea rdi, [rip + a64_ro_ht_off]
    mov esi, A64_RO_HT_CAP * 4
    jmp mem_zero
1:  ret

# a64_add_rodata(rdi=ptr, rsi=len) -> rax (offset in g_rodata_buf, NUL-terminated, deduplicated #801)
.global a64_add_rodata
a64_add_rodata:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r13, rdi                            # r13 = ptr
    mov r12, rsi                            # r12 = len

    # FNV-1a 32-bit hash of ptr[0..len)
    mov r14d, 2166136261
    xor ecx, ecx
.Laro_hash:
    cmp rcx, r12
    jae .Laro_probe_init
    movzx edx, byte ptr [r13 + rcx]
    xor r14d, edx
    imul r14d, r14d, 16777619
    inc rcx
    jmp .Laro_hash

.Laro_probe_init:
    mov ebx, r14d
    and ebx, A64_RO_HT_MASK                 # current slot
    mov r15d, -1                            # empty slot index (-1 = none)
    xor ecx, ecx                            # probe count
.Laro_probe:
    cmp ecx, A64_RO_HT_MAX_PROBE
    jae .Laro_miss
    lea rax, [rip + a64_ro_ht_off]
    mov edx, dword ptr [rax + rbx * 4]
    test edx, edx
    jz .Laro_empty
    lea rax, [rip + a64_ro_ht_hash]
    cmp dword ptr [rax + rbx * 4], r14d
    jne .Laro_next
    lea rax, [rip + a64_ro_ht_len]
    cmp dword ptr [rax + rbx * 4], r12d
    jne .Laro_next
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
    jz .Laro_next
    mov eax, edx                            # deduplication hit!
    jmp .Laro_ret
.Laro_next:
    inc ebx
    and ebx, A64_RO_HT_MASK
    inc ecx
    jmp .Laro_probe
.Laro_empty:
    mov r15d, ebx

.Laro_miss:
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
    jl .Laro_done
    mov rax, qword ptr [rip + a64_ro_ht_cnt]
    cmp rax, A64_RO_HT_MAX_LOAD
    jae .Laro_done
    lea rcx, [rip + a64_ro_ht_off]
    lea edx, [rbx + 1]
    mov dword ptr [rcx + r15 * 4], edx
    lea rcx, [rip + a64_ro_ht_len]
    mov dword ptr [rcx + r15 * 4], r12d
    lea rcx, [rip + a64_ro_ht_hash]
    mov dword ptr [rcx + r15 * 4], r14d
    inc rax
    mov qword ptr [rip + a64_ro_ht_cnt], rax
.Laro_done:
    mov rax, rbx
.Laro_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_add_rodata_fn_name(rdi=ptr, rsi=len) -> rax
# Adds a function name to rodata for --release traps, formatting Struct$method as Struct.method (#697).
a64_add_rodata_fn_name:
    xor ecx, ecx
.Larf_scan:
    cmp rcx, rsi
    jae a64_add_rodata
    cmp byte ptr [rdi + rcx], '$'
    je .Larf_has_dollar
    inc rcx
    jmp .Larf_scan
.Larf_has_dollar:
    cmp rsi, 512
    ja .Larf_direct
    push rbp
    mov rbp, rsp
    sub rsp, 512
    xor ecx, ecx
.Larf_copy:
    cmp rcx, rsi
    jae .Larf_add
    mov al, byte ptr [rdi + rcx]
    cmp al, '$'
    jne 1f
    mov al, '.'
1:  mov byte ptr [rsp + rcx], al
    inc rcx
    jmp .Larf_copy
.Larf_add:
    mov rdi, rsp
    call a64_add_rodata
    leave
    ret
.Larf_direct:
    mov r8, qword ptr [rip + g_rodata_len]
    mov r9, qword ptr [rip + g_rodata_buf]
    lea r10, [r9 + r8]
    xor ecx, ecx
.Larf_dloop:
    cmp rcx, rsi
    jae .Larf_dfin
    mov al, byte ptr [rdi + rcx]
    cmp al, '$'
    jne 2f
    mov al, '.'
2:  mov byte ptr [r10 + rcx], al
    inc rcx
    jmp .Larf_dloop
.Larf_dfin:
    mov byte ptr [r10 + rsi], 0
    lea rax, [r8 + rsi + 1]
    mov qword ptr [rip + g_rodata_len], rax
    mov rax, r8
    ret

# a64_patch_b26(edi=insn_off, esi=target_off): patch B or BL imm26
.global a64_patch_b26
a64_patch_b26:
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi
    sub ecx, edi
    sar ecx, 2
    and ecx, 0x03FFFFFF
    mov edx, dword ptr [rax + rdi]
    and edx, 0xFC000000
    or edx, ecx
    mov dword ptr [rax + rdi], edx
    ret

# a64_patch_b19(edi=insn_off, esi=target_off): patch B.cond / CBZ / CBNZ imm19
.global a64_patch_b19
a64_patch_b19:
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi
    sub ecx, edi
    lea edx, [rcx + 0x100000]
    cmp edx, 0x200000                       # these reach 1 MiB in either direction
    jae 1f
    sar ecx, 2
    and ecx, 0x7FFFF
    shl ecx, 5
    mov edx, dword ptr [rax + rdi]
    and edx, 0xFF00001F
    or edx, ecx
    mov dword ptr [rax + rdi], edx
    ret
1:  mov dword ptr [rip + a64_far_branch], 1
    ret

# a64_emit_fn_addr(edi=rd, esi=fn_idx): rd = address of a function. ADR reaches 1 MiB, so a
# program that could be larger takes ADRP + ADD.
.global a64_emit_fn_addr
a64_emit_fn_addr:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    mov rdi, qword ptr [rip + g_code_len]
    mov esi, PATCH_CALL_FN
    mov edx, r12d
    call patch_add_plain
    mov edi, 0x10000000
    cmp qword ptr [rip + g_node_count], A64_ADR_NODES
    ja 1f
    or edi, ebx
    call a64_emit32
    jmp 2f
1:  mov edi, 0x90000000
    or edi, ebx
    call a64_emit32
    mov edi, ebx
    shl edi, 5
    or edi, ebx
    or edi, 0x91000000                      # add rd, rd, #lo12
    call a64_emit32
2:  pop r12
    pop rbx
    ret

# a64_emit_b_ph() -> eax = insn_off of `b .`
.global a64_emit_b_ph
a64_emit_b_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x14000000
    call a64_emit32
    pop rax
    ret

# a64_emit_bcond_ph(edi=cond 0..15) -> eax = insn_off of `b.cond .`
.global a64_emit_bcond_ph
a64_emit_bcond_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    and edi, 15
    or edi, 0x54000000
    call a64_emit32
    pop rax
    ret

# a64_emit_cbz_ph(edi=reg) -> eax = insn_off of `cbz xreg, .`
.global a64_emit_cbz_ph
a64_emit_cbz_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    and edi, 31
    or edi, 0xB4000000
    call a64_emit32
    pop rax
    ret

# a64_emit_cbnz_ph(edi=reg) -> eax = insn_off of `cbnz xreg, .`
.global a64_emit_cbnz_ph
a64_emit_cbnz_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    and edi, 31
    or edi, 0xB5000000
    call a64_emit32
    pop rax
    ret

# a64_emit_bl_helper(edi=helper_id, esi=optional_mask)
# Unified helper call emitter for all helper IDs (0..101). Automatically sets the matching bit
# in g_used_helpers (< 64) or g_used_helpers2 (>= 64), accounting for HBIT2_NET_RECV_BYTES at bit 22
# between HELPER_NET_WAIT (85) and HELPER_NET_COPY_BYTES (86) (#800).
# a64_emit_bl_helper2 is retained as an alias for callers in other modules.
.global a64_emit_bl_helper
a64_emit_bl_helper:
a64_emit_bl_helper2:
    mov eax, edi
    cmp eax, 64
    jae .Laebh_hi
    bts qword ptr [rip + g_used_helpers], rax
    or qword ptr [rip + g_used_helpers], rsi
    jmp .Laebh_emit
.Laebh_hi:
    cmp eax, HELPER_NET_COPY_BYTES
    jb 1f
    inc eax                                 # skip HBIT2_NET_RECV_BYTES (bit 22)
1:  sub eax, 64
    bts qword ptr [rip + g_used_helpers2], rax
    or qword ptr [rip + g_used_helpers2], rsi
.Laebh_emit:
    push rdi
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x94000000
    call a64_emit32
    pop rdx
    mov edi, r8d
    mov esi, PATCH_HELPER
    call patch_add_plain
    ret

# a64_emit_adr_rodata(edi=rd, esi=ro_off): emits `adrp x<rd>, page; add x<rd>, x<rd>, #lo12` (±4 GiB range)
.global a64_emit_adr_rodata
a64_emit_adr_rodata:
    push rbx
    push rsi
    mov ebx, edi
    and ebx, 31
    mov r8, qword ptr [rip + g_code_len]
    push r8
    mov edi, 0x90000000
    or edi, ebx                             # adrp xd, #0
    call a64_emit32
    mov edi, ebx
    shl edi, 5
    or edi, ebx
    or edi, 0x91000000                      # add xd, xd, #0
    call a64_emit32
    pop r8
    pop rdx
    mov edi, r8d
    mov esi, PATCH_RODATA
    call patch_add_plain
    pop rbx
    ret

# a64_mov_rr(edi=rd, esi=rm): mov xd, xm (orr xd, xzr, xm)
a64_mov_rr:
    and edi, 31
    and esi, 31
    shl esi, 16
    or edi, esi
    or edi, 0xAA0003E0
    jmp a64_emit32

# a64_push_x0(): str x0, [sp, #-16]!
a64_push_x0:
    mov edi, 0xF81F0FE0
    jmp a64_emit32

# a64_pop(edi=rt): ldr x<rt>, [sp], #16
a64_pop:
    and edi, 31
    or edi, 0xF84107E0
    jmp a64_emit32

# a64_mov_imm64(edi=rd, rsi=val): load arbitrary 64-bit immediate into x<rd>
.global a64_mov_imm64
a64_mov_imm64:
    push rbx
    push r12
    push r13
    mov ebx, edi
    and ebx, 31
    mov r12, rsi

    test r12, r12
    jnz .Lam_nz
    # movz xd, #0
    mov edi, 0xD2800000
    or edi, ebx
    call a64_emit32
    jmp .Lam_ret

.Lam_nz:
    # Check loop-invariant hoisted 64-bit constant cache (x16/x17) -> 1-insn mov!
    mov rcx, qword ptr [rip + a64_hc_cnt]
    test rcx, rcx
    jz .Lam_no_hc
    xor eax, eax
.Lam_hc_lp:
    cmp rax, rcx
    jae .Lam_no_hc
    lea rdx, [rip + a64_hc_val]
    cmp qword ptr [rdx + rax * 8], r12
    jne .Lam_hc_nx
    lea rdx, [rip + a64_hc_reg]
    mov esi, dword ptr [rdx + rax * 4]
    mov edi, ebx
    call a64_mov_rr
    jmp .Lam_ret
.Lam_hc_nx:
    inc rax
    jmp .Lam_hc_lp
.Lam_no_hc:
    # Count 0x0000 and 0xFFFF 16-bit chunks (#472)
    mov rax, r12
    xor r8d, r8d                            # zero_cnt
    xor r9d, r9d                            # ffff_cnt
    mov ecx, 4
.Lam_cnt:
    mov edx, eax
    and edx, 0xFFFF
    jnz 1f
    inc r8d
    jmp 2f
1:  cmp edx, 0xFFFF
    jne 2f
    inc r9d
2:  shr rax, 16
    dec ecx
    jnz .Lam_cnt

    cmp r9d, r8d
    jbe .Lam_chunks                         # movz + movk path (preserves positive constants)

    # More 0xFFFF chunks than 0x0000 chunks: start with movn for first non-0xFFFF chunk, then movk
    xor r13d, r13d                          # emitted_first = 0
    xor ecx, ecx                            # hw = 0..3
.Lam_nloop:
    mov rax, r12
    mov edx, ecx
    shl edx, 4
    push rcx
    mov cl, dl
    shr rax, cl
    pop rcx
    and eax, 0xFFFF
    cmp eax, 0xFFFF
    je .Lam_nnext
    test r13d, r13d
    jnz .Lam_nmovk
    xor eax, 0xFFFF                         # ~chunk & 0xFFFF
    shl eax, 5
    mov edx, ecx
    shl edx, 21
    or eax, edx
    or eax, ebx
    or eax, 0x92800000                      # movn xd, #(~chunk), lsl #(hw*16)
    mov r13d, 1
    jmp .Lam_nemit
.Lam_nmovk:
    shl eax, 5
    mov edx, ecx
    shl edx, 21
    or eax, edx
    or eax, ebx
    or eax, 0xF2800000                      # movk xd, #chunk, lsl #(hw*16)
.Lam_nemit:
    push rcx
    mov edi, eax
    call a64_emit32
    pop rcx
.Lam_nnext:
    inc ecx
    cmp ecx, 4
    jb .Lam_nloop
    test r13d, r13d
    jnz .Lam_ret
    mov edi, 0x92800000                     # all 4 chunks 0xFFFF (-1): movn xd, #0
    or edi, ebx
    call a64_emit32
    jmp .Lam_ret

.Lam_chunks:
    xor r13d, r13d                          # emitted_first = 0
    xor ecx, ecx                            # hw = 0..3
.Lam_loop:
    mov rax, r12
    mov edx, ecx
    shl edx, 4
    push rcx
    mov cl, dl
    shr rax, cl
    pop rcx
    and eax, 0xFFFF
    test eax, eax
    jz .Lam_next
    shl eax, 5
    mov edx, ecx
    shl edx, 21
    or eax, edx
    or eax, ebx
    test r13d, r13d
    jnz .Lam_movk
    or eax, 0xD2800000                      # movz
    mov r13d, 1
    jmp .Lam_emit
.Lam_movk:
    or eax, 0xF2800000                      # movk
.Lam_emit:
    push rcx
    mov edi, eax
    call a64_emit32
    pop rcx
.Lam_next:
    inc ecx
    cmp ecx, 4
    jb .Lam_loop

.Lam_ret:
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_syscall(edi=linux_num, esi=bsd_num): load syscall reg and emit svc
a64_emit_syscall:
    push rbx
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Laes_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je .Laes_fbsd
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne .Laes_unsupported
    # Linux ARM64: movz x8, #linux_num; svc #0
    mov ebx, edi
    shl ebx, 5
    or ebx, 0xD2800008
    mov edi, ebx
    call a64_emit32
    mov edi, 0xD4000001                     # svc #0
    call a64_emit32
    pop rbx
    ret
.Laes_unsupported:
    mov edi, STDERR_FD
    lea rsi, [rip + .La64_hlp_err]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    pop rbx
    ret
.Laes_fbsd:
    # FreeBSD ARM64: movz x8, #bsd_num; svc #0
    mov ebx, esi
    shl ebx, 5
    or ebx, 0xD2800008
    mov edi, ebx
    call a64_emit32
    mov edi, 0xD4000001                     # svc #0
    call a64_emit32
    pop rbx
    ret
.Laes_mac:
    # macOS ARM64: upgrade hot I/O & net syscalls to XNU *_nocancel fast-path (skips pthread cancel lock!)
    mov ebx, esi
    cmp ebx, 3;   jne 10f; mov ebx, 396; jmp 19f   # SYS_read      -> SYS_read_nocancel
10: cmp ebx, 4;   jne 11f; mov ebx, 397; jmp 19f   # SYS_write     -> SYS_write_nocancel
11: cmp ebx, 5;   jne 12f; mov ebx, 398; jmp 19f   # SYS_open      -> SYS_open_nocancel
12: cmp ebx, 6;   jne 13f; mov ebx, 399; jmp 19f   # SYS_close     -> SYS_close_nocancel
13: cmp ebx, 29;  jne 14f; mov ebx, 403; jmp 19f   # SYS_recvfrom  -> SYS_recvfrom_nocancel
14: cmp ebx, 30;  jne 15f; mov ebx, 404; jmp 19f   # SYS_accept    -> SYS_accept_nocancel
15: cmp ebx, 133; jne 19f; mov ebx, 413            # SYS_sendto    -> SYS_sendto_nocancel
19: # movz x16, #macos_num; svc #0x80
    shl ebx, 5
    or ebx, 0xD2800010
    mov edi, ebx
    call a64_emit32
    mov edi, 0xD4001001                     # svc #0x80
    call a64_emit32
    pop rbx
    ret

# a64_emit_syscall_checked(edi=linux_num, esi=bsd_num): syscall returning -errno on error
a64_emit_syscall_checked:
    call a64_emit_syscall
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 2f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
2:  mov edi, 0x54000043                     # b.cc +8 (CF=0 => ok)
    call a64_emit32
    mov edi, 0xCB0003E0                     # neg x0, x0
    call a64_emit32
1:  ret

# a64_emit_pack_sa(): pack sockaddr_in at [sp] from x20=port, x21=ip_net
a64_emit_pack_sa:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    mov edi, 0xD2800049                     # movz x9, #2 (Linux AF_INET)
    jmp 2f
1:  mov edi, 0xD2804209                     # movz x9, #0x0210 (BSD sin_len=16, AF_INET=2)
2:  call a64_emit32
    WORDS
    .long 0x790003E9         # strh w9, [sp, #0]
    .long 0x5AC00689         # rev16 w9, w20 (htons(port))
    .long 0x790007E9         # strh w9, [sp, #2]
    .long 0xB90007F5         # str w21, [sp, #4]
    .long 0xF90007FF         # str xzr, [sp, #8]
    WORDS_END
    ret

# a64_emit_net_pro(): save x29,x30,x19..x22 + reserve 32B scratch at [sp]
.global a64_emit_net_pro
a64_emit_net_pro:
    WORD_PAIR 0xA9BD7BFD, 0xA90153F3  # stp x29, x30, [sp, #-48]! ; stp x19, x20, [sp, #16]
    WORD_PAIR 0xA9025BF5, 0xD10083FF  # stp x21, x22, [sp, #32] ; sub sp, sp, #32
    ret

# a64_emit_net_epi(): release 32B scratch, restore x19..x22,x29,x30, ret
.global a64_emit_net_epi
a64_emit_net_epi:
    WORDS
    .long 0x910083FF         # add sp, sp, #32
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C37BFD         # ldp x29, x30, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END
    ret

# a64_var_type(edi=var_id) -> eax
a64_var_type:
    mov rax, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rax + rdi * 4]
    ret

# a64_lea_var(edi=var_id, esi=dst_reg): compute address [x29 - off] into x<dst_reg>
a64_lea_var:
    cmp edi, dword ptr [rip + a64_nrvo_var]
    jne 0f
    xor edi, edi
    jmp a64_load_var                        # NRVO var lives directly at sret_ptr (var 0)!
0:  push rbx
    push r12
    mov rcx, qword ptr [rip + a64_var_off]
    mov ebx, dword ptr [rcx + rdi * 4]      # positive offset below x29
    mov r12d, esi
    and r12d, 31
    cmp ebx, 4095
    ja .Lalv_big
    # sub xd, x29, #off
    mov edi, ebx
    shl edi, 10
    or edi, 0xD10003A0
    or edi, r12d
    call a64_emit32
    pop r12
    pop rbx
    ret
.Lalv_big:
    mov edi, r12d
    mov rsi, rbx
    call a64_mov_imm64
    # sub xd, x29, xd
    mov edi, r12d
    shl edi, 16
    or edi, 0xCB0003A0
    or edi, r12d
    call a64_emit32
    pop r12
    pop rbx
    ret

# a64_load_var(edi=var_id, esi=dst_reg): load 64-bit variable into x<dst_reg> (handles xReg, dReg, stack)
a64_load_var:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    and r12d, 31
    cmp ebx, A64_MAX_VARS
    jae .Lald_stk
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0
    jl .Lald_stk
    cmp eax, 32
    jge .Lald_freg
    cmp eax, r12d
    je .Lald_ret
    mov edi, r12d
    mov esi, eax
    call a64_mov_rr
    jmp .Lald_ret
.Lald_freg:
    sub eax, 32
    shl eax, 5
    or eax, 0x9E660000                      # fmov x<dst>, d<src>
    or eax, r12d
    mov edi, eax
    call a64_emit32
    jmp .Lald_ret
.Lald_stk:
    mov rcx, qword ptr [rip + a64_var_off]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 255
    ja .Lald_big
    # ldur xd, [x29, #-off]
    neg eax
    and eax, 0x1FF
    shl eax, 12
    or eax, 0xF84003A0
    or eax, r12d
    mov edi, eax
    call a64_emit32
    jmp .Lald_ret
.Lald_big:
    mov edi, ebx
    mov esi, 9                              # x9 = addr
    call a64_lea_var
    # ldr xd, [x9]
    mov edi, 0xF9400120
    or edi, r12d
    call a64_emit32
.Lald_ret:
    pop r12
    pop rbx
    ret

# a64_store_var(edi=var_id, esi=src_reg): store 64-bit x<src_reg> into variable (handles xReg, dReg, stack)
a64_store_var:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    and r12d, 31
    cmp ebx, A64_MAX_VARS
    jae .Last_stk
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0
    jl .Last_stk
    cmp eax, 32
    jge .Last_freg
    cmp eax, r12d
    je .Last_ret
    mov edi, eax
    mov esi, r12d
    call a64_mov_rr
    jmp .Last_ret
.Last_freg:
    sub eax, 32
    mov edi, r12d
    shl edi, 5
    or edi, 0x9E670000                      # fmov d<dst>, x<src>
    or edi, eax
    call a64_emit32
    jmp .Last_ret
.Last_stk:
    mov rcx, qword ptr [rip + a64_var_off]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 255
    ja .Last_big
    # stur xs, [x29, #-off]
    neg eax
    and eax, 0x1FF
    shl eax, 12
    or eax, 0xF80003A0
    or eax, r12d
    mov edi, eax
    call a64_emit32
    jmp .Last_ret
.Last_big:
    mov edi, ebx
    mov esi, 9                              # x9 = addr
    call a64_lea_var
    # str xs, [x9]
    mov edi, 0xF9000120
    or edi, r12d
    call a64_emit32
.Last_ret:
    pop r12
    pop rbx
    ret

# a64_set_loc(rdi=node_ptr) / a64_set_loc_tok(edi=tok_idx)
a64_set_loc:
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
a64_set_loc_tok:
    mov eax, edi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_LINE]
    mov edx, dword ptr [rax + TOK_OFF_COL]
    cmp ecx, TRAP_LINE_MAX
    jbe 1f
    mov ecx, TRAP_LINE_MAX
1:  cmp edx, 4095
    jbe 2f
    mov edx, 4095
2:  shl ecx, 12
    or ecx, edx
    mov dword ptr [rip + a64_trap_loc], ecx
    ret

# a64_record_trap(edi=branch_off, esi=trap_kind)
# Records a pending branch (b.cond/cbz/cbnz) to be patched to a cold trap stub at function end.
a64_record_trap:
    mov rax, qword ptr [rip + a64_trap_cnt]
    cmp rax, A64_MAX_TRAPS
    jae 9f
    mov r8, rax
    inc rax
    mov qword ptr [rip + a64_trap_cnt], rax
    shl r8, 4
    mov r9, qword ptr [rip + a64_trap_tab]
    add r9, r8
    mov dword ptr [r9 + 0], edi             # branch_off
    lea eax, [esi - 1]
    shl eax, TRAP_KIND_SHIFT
    cmp qword ptr [rip + g_release], 0
    je 1f
    or eax, TRAP_REL_FLAG
    jmp 2f
1:  or eax, dword ptr [rip + a64_trap_loc]
2:  mov dword ptr [r9 + 4], eax             # packed trap code
    # The inliner restores the caller before we flush these stubs.
    mov ecx, dword ptr [rip + a64_cur_fn_idx]
    mov dword ptr [r9 + 8], ecx             # source function, including its module
    mov rax, qword ptr [rip + a64_trap_cnt]
    dec rax
    mov rcx, qword ptr [rip + a64_trap_reg]
    mov dword ptr [rcx + rax * 4], 0
    ret
9:  mov dword ptr [rip + a64_far_branch], 1 # an unpatched branch would jump to itself
    ret

# a64_emit_bcond_trap(edi=fail_cond, esi=trap_kind)
a64_emit_bcond_trap:
    push rsi
    call a64_emit_bcond_ph
    pop rsi
    mov edi, eax
    jmp a64_record_trap

# a64_trap_island(): between two statements of a very large function, emit the pending trap
# stubs before the first recorded branch gets out of reach of them.
a64_trap_island:
    cmp qword ptr [rip + a64_trap_cnt], 0
    je 9f
    mov rcx, qword ptr [rip + a64_trap_tab]
    mov ecx, dword ptr [rcx]
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rcx
    cmp rax, 0x80000
    jb 9f
    push rbx
    call a64_emit_b_ph
    mov ebx, eax
    call a64_flush_traps
    mov edi, ebx
    call a64_patch_b26_here
    pop rbx
9:  ret

# a64_flush_traps(): emit cold trap stubs at function end and patch every recorded branch
a64_flush_traps:
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, qword ptr [rip + a64_trap_cnt]
    test r12, r12
    jz .Laft_done

    # Cache the last source function's name and definition token.
    sub rsp, 8
    mov dword ptr [rsp], -1
    mov r15d, -1                            # fn_name rodata offset
    xor ebx, ebx
.Laft_loop:
    cmp rbx, r12
    jae .Laft_reset
    mov rax, rbx
    shl rax, 4
    mov r13, qword ptr [rip + a64_trap_tab]
    add r13, rax

    # In --release mode, deduplicate identical cold trap stubs within this function!
    cmp qword ptr [rip + g_release], 0
    je .Laft_emit_new
    mov eax, dword ptr [r13 + 4]            # packed trap code
    mov rcx, qword ptr [rip + a64_trap_reg]
    mov r14d, dword ptr [rcx + rbx * 4]     # reg fixup descriptor
    mov rcx, qword ptr [rip + a64_trap_clen]
    mov r11d, dword ptr [rcx + rbx * 4]     # const len
    xor r8d, r8d
.Laft_dedup:
    cmp r8, rbx
    jae .Laft_emit_new
    mov r9, r8; shl r9, 4
    mov r10, qword ptr [rip + a64_trap_tab]
    cmp dword ptr [r10 + r9 + 4], eax
    jne .Laft_dedup_next
    mov ecx, dword ptr [r13 + 8]
    cmp dword ptr [r10 + r9 + 8], ecx
    jne .Laft_dedup_next
    mov rcx, qword ptr [rip + a64_trap_reg]
    cmp dword ptr [rcx + r8 * 4], r14d
    jne .Laft_dedup_next
    test r14d, r14d
    jz .Laft_reuse
    mov rcx, qword ptr [rip + a64_trap_clen]
    cmp dword ptr [rcx + r8 * 4], r11d
    je .Laft_reuse
.Laft_dedup_next:
    inc r8
    jmp .Laft_dedup
.Laft_reuse:
    mov edi, dword ptr [r13 + 0]
    mov esi, dword ptr [r10 + r9 + 12]      # existing stub code offset
    call a64_patch_b19
    mov dword ptr [r13 + 12], esi
    jmp .Laft_next

.Laft_emit_new:
    # Patch branch at [r13 + 0] to current g_code_len and record stub offset
    mov edi, dword ptr [r13 + 0]
    mov rsi, qword ptr [rip + g_code_len]
    mov dword ptr [r13 + 12], esi
    call a64_patch_b19

    # Emit cold register moves for fast bounds-check traps (zero hot-path overhead!)
    mov rcx, qword ptr [rip + a64_trap_reg]
    mov r14d, dword ptr [rcx + rbx * 4]
    test r14d, r14d
    jz .Laft_no_regfix
    mov ecx, r14d; shr ecx, 8; and ecx, 0xFF # len_reg (0..31 or 0xFF=const)
    mov eax, r14d; and eax, 0xFF             # idx_reg (0..31 or 0xFE=already x1)
    # If len_reg == 1, copy x1 -> x2 BEFORE overwriting x1!
    cmp ecx, 1; jne 50f
    cmp eax, 2; jne 49f
    # The offset and length are already in x2 and x1, respectively.
    mov edi, 9; mov esi, 2; call a64_mov_rr
    mov edi, 2; mov esi, 1; call a64_mov_rr
    mov edi, 1; mov esi, 9; call a64_mov_rr
    jmp .Laft_no_regfix
49: push rax
    mov edi, 2; mov esi, 1; call a64_mov_rr
    pop rax
    mov ecx, 2
50: cmp eax, 1; je 51f
    cmp eax, 0xFE; je 51f
    push rcx
    mov edi, 1; mov esi, eax; call a64_mov_rr # mov x1, x<idx_reg>
    pop rcx
51: cmp ecx, 0xFF; jne 52f
    mov rdx, qword ptr [rip + a64_trap_clen]
    mov esi, dword ptr [rdx + rbx * 4]
    mov edi, 2; call a64_mov_imm64          # mov x2, #const_len
    jmp .Laft_no_regfix
52: cmp ecx, 2; je .Laft_no_regfix
    mov edi, 2; mov esi, ecx; call a64_mov_rr # mov x2, x<len_reg>
.Laft_no_regfix:

    # In release mode resolve the source function here, only once per
    # group of emitted stubs. Debug records already hold the exact token.
    mov esi, dword ptr [r13 + 4]
    test esi, TRAP_REL_FLAG
    jz .Laft_code
    mov r14d, dword ptr [r13 + 8]
    cmp r14d, dword ptr [rsp]
    je .Laft_location
    mov dword ptr [rsp], r14d
    shl r14, FN_SHIFT
    add r14, qword ptr [rip + g_fns]
    mov edi, dword ptr [r14 + FN_OFF_DEF_TOK]
    call a64_set_loc_tok
    mov rdi, qword ptr [r14 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r14 + FN_OFF_NAME_LEN]
    call a64_add_rodata_fn_name
    mov r15d, eax
.Laft_location:
    mov esi, dword ptr [r13 + 4]
    or esi, dword ptr [rip + a64_trap_loc]
.Laft_code:
    xor edi, edi
    call a64_mov_imm64

    # In --release mode, x3 = function name ptr
    cmp r15d, -1
    je .Laft_call
    mov edi, 3
    mov esi, r15d
    call a64_emit_adr_rodata

.Laft_call:
    cmp qword ptr [rip + g_mod_count], 1
    jbe .Laft_call_single
    or qword ptr [rip + g_used_helpers], HBIT_TRAP
    mov eax, dword ptr [r13 + 8]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx r14d, word ptr [rax + FN_OFF_MOD]
    lea rcx, [rip + a64_mod_trap]
    mov dword ptr [rcx + r14 * 4], 1
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x94000000                     # bl <mod_trap>
    call a64_emit32
    mov edi, r8d
    mov esi, PATCH_TRAP_MOD
    mov edx, r14d
    call patch_add_plain
    jmp .Laft_next

.Laft_call_single:
    mov edi, HELPER_TRAP
    mov esi, HBIT_TRAP
    call a64_emit_bl_helper

.Laft_next:
    inc rbx
    jmp .Laft_loop

.Laft_reset:
    add rsp, 8
    mov qword ptr [rip + a64_trap_cnt], 0
.Laft_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_wrap(edi=type): truncate/extend x0 to narrow type width
a64_emit_wrap:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_I32; je 3f
    cmp edi, TY_U8;  je 4f
    cmp edi, TY_U16; je 5f
    cmp edi, TY_U32; je 6f
    ret
1:  mov edi, 0x93401C00; jmp a64_emit32     # sxtb x0, w0
2:  mov edi, 0x93403C00; jmp a64_emit32     # sxth x0, w0
3:  mov edi, 0x93407C00; jmp a64_emit32     # sxtw x0, w0
4:  mov edi, 0x92401C00; jmp a64_emit32     # and x0, x0, #0xFF
5:  mov edi, 0x92403C00; jmp a64_emit32     # and x0, x0, #0xFFFF
6:  mov edi, 0x2A0003E0; jmp a64_emit32     # mov w0, w0

# a64_emit_norm_check(edi=type): for narrow types, trap TRAP_OVERFLOW unless x0 is in range
a64_emit_norm_check:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne a64_emit_wrap
    cmp edi, TY_I8
    jb 9f
    cmp edi, TY_U32
    ja 9f
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_I32; je 3f
    cmp edi, TY_U8;  je 4f
    cmp edi, TY_U16; je 5f
    # TY_U32: mov w2, w0
    mov edi, 0x2A0003E2
    jmp 7f
1:  mov edi, 0x93401C02; jmp 7f             # sxtb x2, w0
2:  mov edi, 0x93403C02; jmp 7f             # sxth x2, w0
3:  mov edi, 0x93407C02; jmp 7f             # sxtw x2, w0
4:  mov edi, 0x92401C02; jmp 7f             # and x2, x0, #0xFF
5:  mov edi, 0x92403C02                     # and x2, x0, #0xFFFF
7:  call a64_emit32
    mov edi, 0xEB02001F                     # cmp x0, x2
    call a64_emit32
    mov edi, 1                              # b.ne
    mov esi, TRAP_OVERFLOW
    jmp a64_emit_bcond_trap
9:  ret

# a64_emit_clamp(edi=type): clamp x0 to [MIN, MAX] of narrow type
a64_emit_clamp:
    push rbx
    mov ebx, edi
    mov edi, 2
    lea rax, [rip + g_ty_max]
    mov rsi, qword ptr [rax + rbx * 8]
    call a64_mov_imm64
    mov edi, 0xEB02001F                     # cmp x0, x2
    call a64_emit32
    mov edi, 0x9A80C040                     # csel x0, x2, x0, gt
    call a64_emit32
    mov edi, 2
    lea rax, [rip + g_ty_min]
    mov rsi, qword ptr [rax + rbx * 8]
    call a64_mov_imm64
    mov edi, 0xEB02001F                     # cmp x0, x2
    call a64_emit32
    mov edi, 0x9A80B040                     # csel x0, x2, x0, lt
    call a64_emit32
    pop rbx
    ret

# a64_try_const_divmod(rdi=lhs_idx, rsi=imm, edx=op_tok, ecx=aux_ty, r8d=dst_xreg) -> eax=1 emitted
# Checked x<dst> = lhs / imm or lhs % imm for constant power-of-two divisors (i64/u64).
# A power-of-two divisor >= 1 cannot trap: it is never zero and never -1.
a64_try_const_divmod:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    mov ebx, ecx
    mov r15d, r8d
    and r15d, 31
    cmp ebx, TY_I64
    je .Latcd_signed_chk
    cmp ebx, TY_U64
    jne .Latcd_no
    test r13, r13
    jz .Latcd_no
    jmp .Latcd_pow2
.Latcd_signed_chk:
    test r13, r13
    jle .Latcd_no
.Latcd_pow2:
    lea rax, [r13 - 1]
    test r13, rax
    jnz .Latcd_magic
    bsf rcx, r13
    cmp ebx, TY_I64
    jne 1f
    cmp ecx, 62
    ja .Latcd_no
1:
    mov rdi, r12
    call a64_try_ireg
    cmp eax, 0
    jge 2f
    mov rdi, r12
    call a64_emit_expr
    xor eax, eax
2:  mov r9d, eax
    bsf r10, r13
    test r10d, r10d
    jnz .Latcd_k_gt0
    cmp r14d, TOK_PERCENT
    je .Latcd_mod1
    cmp r9d, r15d
    je .Latcd_yes
    mov eax, r9d; shl eax, 16
    or eax, r15d
    or eax, 0xAA0003E0
    mov edi, eax; call a64_emit32
    jmp .Latcd_yes
.Latcd_magic:
    # Non-power-of-two positive constant i64 divisor d > 1 -> Granlund-Montgomery magic multiply!
    cmp ebx, TY_I64
    jne .Latcd_no
    cmp r13, 1
    jle .Latcd_no
    mov rdi, r12
    call a64_try_ireg
    cmp eax, 0
    jge 3f
    mov rdi, r12
    call a64_emit_expr
    xor eax, eax
3:  mov r9d, eax
    call a64_emit_const_divmod_magic
    jmp .Latcd_yes
.Latcd_mod1:
    mov eax, r15d
    or eax, 0xD2800000
    mov edi, eax; call a64_emit32
    jmp .Latcd_yes
.Latcd_k_gt0:
    cmp ebx, TY_U64
    je .Latcd_unsigned
    cmp r14d, TOK_SLASH
    je .Latcd_sdiv
    # Signed modulo by 2^k: q = (x + ((x >> 63) & (2^k - 1))) >> k; r = x - (q << k)
    cmp r10d, 1
    jne 1f
    # k == 1: add x2, xR, xR, lsr #63
    mov eax, r9d; shl eax, 16
    or eax, 0x8B40FC02                       # add x2, xR, xR, lsr #63
    mov edx, r9d; shl edx, 5
    or eax, edx
    mov edi, eax; call a64_emit32
    jmp 2f
1:  mov edi, 0x937FFC02                      # asr x2, xR, #63
    mov eax, r9d; shl eax, 5; or edi, eax
    call a64_emit32
    mov eax, r10d; dec eax; shl eax, 10      # and x2, x2, #(k-1 mask)  -- k <= 63
    or eax, 0x92400042
    mov edi, eax; call a64_emit32
    mov eax, r9d; shl eax, 5
    or eax, 0x8B020002                       # add x2, xR, x2
    mov edi, eax; call a64_emit32
2:  mov eax, r10d; shl eax, 16
    or eax, 0x9340FC42                       # asr x2, x2, #k
    mov edi, eax; call a64_emit32
    mov eax, 64; sub eax, r10d; and eax, 63; shl eax, 16
    mov ecx, 63; sub ecx, r10d; shl ecx, 10
    or eax, ecx; or eax, 0xD3400042          # lsl x2, x2, #k
    mov edi, eax; call a64_emit32
    mov eax, r9d; shl eax, 5
    or eax, r15d
    or eax, 0xCB020000                       # sub xDst, xR, x2
    mov edi, eax; call a64_emit32
    jmp .Latcd_yes
.Latcd_sdiv:
    # Signed division by 2^k using x2 scratch: (x + ((x >> 63) & (2^k - 1))) >> k
    cmp r10d, 1
    jne 1f
    mov eax, r9d; shl eax, 16
    mov edx, r9d; shl edx, 5
    or eax, edx
    or eax, 0x8B40FC02                       # add x2, xR, xR, lsr #63
    mov edi, eax; call a64_emit32
    jmp 2f
1:  mov edi, 0x937FFC02                      # asr x2, xR, #63
    mov eax, r9d; shl eax, 5; or edi, eax
    call a64_emit32
    mov eax, r10d; dec eax; shl eax, 10
    or eax, 0x92400042                       # and x2, x2, #(2^k - 1)
    mov edi, eax; call a64_emit32
    mov eax, r9d; shl eax, 5
    or eax, 0x8B020002                       # add x2, xR, x2
    mov edi, eax; call a64_emit32
2:  mov eax, r10d; shl eax, 16
    or eax, r15d
    or eax, 0x9340FC40                       # asr xDst, x2, #k (Rn=2)
    mov edi, eax; call a64_emit32
    jmp .Latcd_yes
.Latcd_unsigned:
    cmp r14d, TOK_SLASH
    je .Latcd_udiv
    mov eax, r10d; dec eax; shl eax, 10
    mov edx, r9d; shl edx, 5; or eax, edx
    or eax, r15d
    or eax, 0x92400000
    mov edi, eax; call a64_emit32
    jmp .Latcd_yes
.Latcd_udiv:
    mov eax, r10d; shl eax, 16
    mov edx, r9d; shl edx, 5; or eax, edx
    or eax, r15d
    or eax, 0xD340FC00
    mov edi, eax; call a64_emit32
.Latcd_yes:
    mov eax, 1
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Latcd_no:
    xor eax, eax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_binop(edi=op_tok, esi=operand_type): x0 = x0 <op> x1 with full runtime checks
a64_emit_binop:
    push rbx
    push r15
    mov ebx, edi
    mov r15d, esi

    cmp r15d, TY_F32;        je .Lab_float
    cmp r15d, TY_F64;        je .Lab_float
    cmp ebx, TOK_PLUS;       je .Lab_add
    cmp ebx, TOK_MINUS;      je .Lab_sub
    cmp ebx, TOK_STAR;       je .Lab_mul
    cmp ebx, TOK_SLASH;      je .Lab_div
    cmp ebx, TOK_PERCENT;    je .Lab_div
    cmp ebx, TOK_AMP;        je .Lab_and
    cmp ebx, TOK_PIPE;       je .Lab_or
    cmp ebx, TOK_CARET;      je .Lab_xor
    cmp ebx, TOK_SHL;        je .Lab_shift
    cmp ebx, TOK_SHR;        je .Lab_shift
    cmp ebx, TOK_PLUS_WRAP;  je .Lab_addw
    cmp ebx, TOK_MINUS_WRAP; je .Lab_subw
    cmp ebx, TOK_STAR_WRAP;  je .Lab_mulw
    cmp ebx, TOK_PLUS_SAT;   je .Lab_adds
    cmp ebx, TOK_MINUS_SAT;  je .Lab_subs
    cmp ebx, TOK_STAR_SAT;   je .Lab_muls
    jmp .Lab_ret

.Lab_add:
    mov edi, 0xAB010000                     # adds x0, x0, x1
    call a64_emit32
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 2f
    cmp r15d, TY_I64
    jne 1f
    mov edi, 6                              # b.vs
    call a64_trap_ne
    jmp .Lab_ret
1:  cmp r15d, TY_U64
    jne 2f
    mov edi, 2                              # b.cs (carry = unsigned add overflow)
    call a64_trap_ne
    jmp .Lab_ret
2:  mov edi, r15d
    call a64_emit_norm_check
    jmp .Lab_ret

.Lab_sub:
    mov edi, 0xEB010000                     # subs x0, x0, x1
    call a64_emit32
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 2f
    cmp r15d, TY_I64
    jne 1f
    mov edi, 6                              # b.vs
    call a64_trap_ne
    jmp .Lab_ret
1:  cmp r15d, TY_U64
    jne 2f
    mov edi, 3                              # b.cc (no carry = unsigned borrow/underflow)
    call a64_trap_ne
    jmp .Lab_ret
2:  mov edi, r15d
    call a64_emit_norm_check
    jmp .Lab_ret

.Lab_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lab_mul_unchecked
    cmp r15d, TY_I64
    je .Lab_mul_i64
    cmp r15d, TY_U64
    je .Lab_mul_u64
.Lab_mul_unchecked:
    mov edi, 0x9B017C00                     # mul x0, x0, x1
    call a64_emit32
    mov edi, r15d
    call a64_emit_norm_check
    jmp .Lab_ret
.Lab_mul_i64:
    WORD_PAIR 0x9B017C02, 0x9B417C03  # mul x2, x0, x1 ; smulh x3, x0, x1
    WORD_PAIR 0xEB82FC7F, 0xAA0203E0  # cmp x3, x2, asr #63 ; mov x0, x2
    mov edi, 1                              # b.ne
    call a64_trap_ne
    jmp .Lab_ret
.Lab_mul_u64:
    WORD_PAIR 0x9B017C02, 0x9BC17C03  # mul x2, x0, x1 ; umulh x3, x0, x1
    mov edi, 0xAA0203E0; call a64_emit32  # mov x0, x2
    mov edi, 3
    call a64_emit_cbnz_ph
    mov edi, eax
    mov esi, TRAP_OVERFLOW
    call a64_record_trap
    jmp .Lab_ret

.Lab_div:
    mov edi, 1
    call a64_emit_cbz_ph
    mov edi, eax
    mov esi, TRAP_DIV0
    call a64_record_trap
    cmp r15d, TY_U8; jb .Lab_div_not_u32
    cmp r15d, TY_U32; ja .Lab_div_not_u32
    mov edi, 0x1AC10802; call a64_emit32    # udiv w2, w0, w1 (32-bit unsigned, fast!)
    cmp ebx, TOK_PERCENT
    jne 1f
    mov edi, 0x1B018040; call a64_emit32    # msub w0, w2, w1, w0 (zero-extends to x0)
    jmp .Lab_ret
1:  mov edi, 0x2A0203E0; call a64_emit32    # mov w0, w2 (zero-extends to x0)
    jmp .Lab_ret
.Lab_div_not_u32:
    cmp r15d, TY_U64
    je .Lab_udiv
    # For signed i64 div, also trap INT64_MIN / -1 as overflow
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lab_sdiv
    cmp r15d, TY_I64
    jne .Lab_sdiv
    cmp ebx, TOK_SLASH
    jne .Lab_sdiv
    mov edi, 0xB100043F; call a64_word_b_ne    # cmn x1, #1 (x1 == -1?) ; b.ne skip
    push rax
    mov edi, 2
    mov rsi, 0x8000000000000000
    call a64_mov_imm64
    mov edi, 0xEB02001F; call a64_emit32    # cmp x0, x2
    mov edi, 0                              # b.eq trap_ovf
    call a64_trap_ne
    pop rdi
    call a64_patch_b19_here
.Lab_sdiv:
    mov edi, 0x9AC10C02; call a64_emit32    # sdiv x2, x0, x1
    jmp .Lab_div_fin
.Lab_udiv:
    mov edi, 0x9AC10802; call a64_emit32    # udiv x2, x0, x1
.Lab_div_fin:
    cmp ebx, TOK_PERCENT
    je .Lab_mod_fin
    mov edi, 0xAA0203E0; call a64_emit32    # mov x0, x2
    mov edi, r15d
    call a64_emit_norm_check
    jmp .Lab_ret
.Lab_mod_fin:
    mov edi, 0x9B018040; call a64_emit32    # msub x0, x2, x1, x0
    jmp .Lab_ret

.Lab_and:
    mov edi, 0x8A010000; call a64_emit32; jmp .Lab_ret
.Lab_or:
    mov edi, 0xAA010000; call a64_emit32; jmp .Lab_ret
.Lab_xor:
    mov edi, 0xCA010000; call a64_emit32; jmp .Lab_ret

.Lab_shift:
    lea rax, [rip + g_ty_width]
    movzx edi, byte ptr [rax + r15]
    shl edi, 10
    or edi, 0xF100003F                      # cmp x1, #width
    call a64_emit32
    mov edi, 2                              # b.hs (unsigned >= width catches < 0 too)
    mov esi, TRAP_SHIFT
    call a64_emit_bcond_trap
    cmp ebx, TOK_SHR
    je .Lab_shr
    mov edi, 0x9AC12000; call a64_emit32    # lslv x0, x0, x1
    mov edi, r15d
    call a64_emit_wrap
    jmp .Lab_ret
.Lab_shr:
    lea rax, [rip + g_ty_unsigned]
    cmp byte ptr [rax + r15], 0
    jne 1f
    mov edi, 0x9AC12800; call a64_emit32    # asrv x0, x0, x1
    jmp .Lab_ret
1:  mov edi, 0x9AC12400; call a64_emit32    # lsrv x0, x0, x1
    jmp .Lab_ret

.Lab_addw:
    mov edi, 0x8B010000; call a64_emit32
    mov edi, r15d; call a64_emit_wrap; jmp .Lab_ret
.Lab_subw:
    mov edi, 0xCB010000; call a64_emit32
    mov edi, r15d; call a64_emit_wrap; jmp .Lab_ret
.Lab_mulw:
    mov edi, 0x9B017C00; call a64_emit32
    mov edi, r15d; call a64_emit_wrap; jmp .Lab_ret

.Lab_adds:
    mov edi, 0xAB010000; call a64_emit32    # adds x0, x0, x1
    cmp r15d, TY_U64; je .Lab_sat_u64_max
    cmp r15d, TY_I64; jne .Lab_sat_narrow
    # i64 overflow: result is MAX if x1 >= 0 else MIN (MAX ^ (x1 >> 63))
    mov edi, 7                              # b.vc ok
    call a64_emit_bcond_ph
    push rax
    mov edi, 2
    mov rsi, 0x7FFFFFFFFFFFFFFF
    call a64_mov_imm64
    mov edi, 0xCA81FC40; call a64_emit32    # eor x0, x2, x1, asr #63
    pop rdi
    call a64_patch_b19_here
    jmp .Lab_ret

.Lab_subs:
    mov edi, 0xEB010000; call a64_emit32    # subs x0, x0, x1
    cmp r15d, TY_U64; jne 1f
    # u64 underflow (cc): clamp to 0
    mov edi, 0x9A9F2000; call a64_emit32    # csel x0, x0, xzr, cs
    jmp .Lab_ret
1:  cmp r15d, TY_I64; jne .Lab_sat_narrow
    # i64 overflow: MAX if x1 < 0 else MIN -> MAX ^ ~(x1 >> 63) -> eon x0, x2, x1, asr #63
    mov edi, 7                              # b.vc ok
    call a64_emit_bcond_ph
    push rax
    mov edi, 2
    mov rsi, 0x7FFFFFFFFFFFFFFF
    call a64_mov_imm64
    mov edi, 0xCAA1FC40; call a64_emit32    # eon x0, x2, x1, asr #63
    pop rdi
    call a64_patch_b19_here
    jmp .Lab_ret

.Lab_muls:
    cmp r15d, TY_U64; jne 1f
    WORDS
    .long 0x9B017C02         # mul x2, x0, x1
    .long 0x9BC17C03         # umulh x3, x0, x1
    .long 0xAA0203E0         # mov x0, x2
    .long 0xF100007F         # cmp x3, #0
    .long 0xDA9F0000         # csinv x0, x0, xzr, eq (~0 when x3 != 0)
    WORDS_END
    jmp .Lab_ret
1:  cmp r15d, TY_I64; jne .Lab_muls_narrow
    WORDS
    .long 0xCA010004         # eor x4, x0, x1 (sign xor)
    .long 0x9B017C02         # mul x2, x0, x1
    .long 0x9B417C03         # smulh x3, x0, x1
    .long 0xEB82FC7F         # cmp x3, x2, asr #63
    .long 0xAA0203E0         # mov x0, x2
    WORDS_END
    call a64_b_eq                              # b.eq ok
    push rax
    mov edi, 2
    mov rsi, 0x7FFFFFFFFFFFFFFF
    call a64_mov_imm64
    mov edi, 0xCA84FC40; call a64_emit32    # eor x0, x2, x4, asr #63
    pop rdi
    call a64_patch_b19_here
    jmp .Lab_ret
.Lab_muls_narrow:
    mov edi, 0x9B017C00; call a64_emit32    # mul x0, x0, x1
    cmp r15d, TY_U32; jne .Lab_sat_narrow
    # The full u32 product can exceed i64.MAX. Saturate if any upper bit is set.
    WORD_PAIR 0xF2607C1F, 0x5A9F0000  # tst x0, #0xffffffff00000000 ; csinv w0, w0, wzr, eq
    jmp .Lab_ret

.Lab_sat_u64_max:
    mov edi, 0xDA9F3000; call a64_emit32    # csinv x0, x0, xzr, cc (~0 when cs)
    jmp .Lab_ret

.Lab_sat_narrow:
    mov edi, r15d
    call a64_emit_clamp

.Lab_ret:
    pop r15
    pop rbx
    ret

.Lab_float:
    cmp r15d, TY_F32; je .Lab_f32
    WORD_PAIR 0x9E670000, 0x9E670021  # fmov d0, x0 ; fmov d1, x1
    mov edi, 0x1E612800                     # fadd d0, d0, d1
    cmp ebx, TOK_PLUS;  je 1f
    mov edi, 0x1E613800                     # fsub
    cmp ebx, TOK_MINUS; je 1f
    mov edi, 0x1E610800                     # fmul
    cmp ebx, TOK_STAR;  je 1f
    mov edi, 0x1E611800                     # fdiv
1:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lab_ret
.Lab_f32:
    WORD_PAIR 0x1E270000, 0x1E270021  # fmov s0, w0 ; fmov s1, w1
    mov edi, 0x1E212800                     # fadd s0, s0, s1
    cmp ebx, TOK_PLUS;  je 2f
    mov edi, 0x1E213800                     # fsub
    cmp ebx, TOK_MINUS; je 2f
    mov edi, 0x1E210800                     # fmul
    cmp ebx, TOK_STAR;  je 2f
    mov edi, 0x1E211800                     # fdiv
2:  call a64_emit32
    mov edi, 0x1E260000; call a64_emit32    # fmov w0, s0
    jmp .Lab_ret

# a64_emit_vec_ptr(edi=var_id, esi=dst_reg): sets x<dst_reg> = &vec (preserves x0 if dst_reg != 0)
a64_emit_vec_ptr:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    call a64_var_type
    test eax, VMETA_BYREF
    jnz 1f
    mov edi, ebx
    mov esi, r12d
    call a64_lea_var
    pop r12
    pop rbx
    ret
1:  mov edi, ebx
    mov esi, r12d
    call a64_load_var
    pop r12
    pop rbx
    ret

# a64_emit_elem_addr(edi=base var_id, esi=arr_or_slice_or_vec_type, edx=1 to bounds-check)
# Input: x0 = index. Output: x3 = element address. Clobbers x1, x2, x3, x9.
a64_emit_elem_addr:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12d, esi
    mov r13d, edx
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 1f
    xor r13d, r13d
1:  movzx eax, r12b
    cmp eax, TY_SLICE_BASE
    jb .Laea_vec
    cmp eax, TY_ARRAY_BASE
    jb .Laea_slice

    # Fixed array [T; N]
    test r13d, r13d
    jz .Laea_arr_addr
    mov edi, 2
    mov esi, r12d
    shr esi, 16                             # N
    call a64_mov_imm64
    WORD_PAIR 0xAA0003E1, 0xEB02001F  # mov x1, x0 (index for trap) ; cmp x0, x2
    mov edi, 2                              # b.hs trap_index
    mov esi, TRAP_INDEX
    call a64_emit_bcond_trap
.Laea_arr_addr:
    mov edi, ebx
    call a64_lea_var_x3                              # x3 = base addr
    jmp .Laea_scale

.Laea_vec:
    mov edi, ebx
    mov esi, 3
    call a64_emit_vec_ptr                   # x3 = &vec (x0 = index preserved)
    test r13d, r13d
    jz .Laea_vec_ptr
    WORD_PAIR 0xF9400462, 0xAA0003E1  # ldr x2, [x3, #8] (len) ; mov x1, x0 (index for trap)
    mov edi, 0xEB02001F; call a64_emit32  # cmp x0, x2
    mov edi, 2                              # b.hs trap_index
    mov esi, TRAP_INDEX
    call a64_emit_bcond_trap
.Laea_vec_ptr:
    mov edi, 0xF9400063; call a64_emit32    # ldr x3, [x3, #0] (data ptr)
    jmp .Laea_scale

.Laea_slice:
    test r13d, r13d
    jz .Laea_slice_ptr
    lea edi, [ebx + 1]                      # length variable
    call a64_load_var_x2                              # x2 = len
    WORD_PAIR 0xAA0003E1, 0xEB02001F  # mov x1, x0 (index for trap) ; cmp x0, x2
    mov edi, 2                              # b.hs trap_index
    mov esi, TRAP_INDEX
    call a64_emit_bcond_trap
.Laea_slice_ptr:
    mov edi, ebx
    call a64_load_var_x3                              # x3 = ptr

.Laea_scale:
    # x3 = x3 + x0 * elem_size
    movzx eax, r12b
    cmp eax, TY_VEC_AGG
    je .Laea_agg_mul
    and eax, 15
    lea rcx, [rip + .La64_size_log]
    movzx eax, byte ptr [rcx + rax]
    shl eax, 10
    or eax, 0x8B000063                      # add x3, x3, x0, lsl #shift
    mov edi, eax
    call a64_emit32
    jmp .Laea_ret
.Laea_agg_mul:
    mov edi, r12d
    call ty_vec_elem
    mov edi, eax
    call ty_elem_stride
    mov esi, eax
    mov edi, 9                              # x9 = elem_sz
    call a64_mov_imm64
    mov edi, 0x9B090C03; call a64_emit32    # madd x3, x0, x9, x3
.Laea_ret:
    pop r13
    pop r12
    pop rbx
    ret

# a64_load_x3(edi=elem_type): x0 = [x3]
a64_load_x3:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_I32; je 3f
    cmp edi, TY_U8;  je 4f
    cmp edi, TY_BOOL; je 4f
    cmp edi, TY_U16; je 5f
    cmp edi, TY_U32; je 6f
    cmp edi, TY_F32; je 6f
    mov edi, 0xF9400060; jmp a64_emit32     # ldr x0, [x3]
1:  mov edi, 0x39800060; jmp a64_emit32     # ldrsb x0, [x3]
2:  mov edi, 0x79800060; jmp a64_emit32     # ldrsh x0, [x3]
3:  mov edi, 0xB9800060; jmp a64_emit32     # ldrsw x0, [x3]
4:  mov edi, 0x39400060; jmp a64_emit32     # ldrb w0, [x3]
5:  mov edi, 0x79400060; jmp a64_emit32     # ldrh w0, [x3]
6:  mov edi, 0xB9400060; jmp a64_emit32     # ldr w0, [x3]

# a64_store_x3(edi=elem_type): [x3] = x0
a64_store_x3:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_U8;  je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_U16; je 2f
    cmp edi, TY_I32; je 3f
    cmp edi, TY_U32; je 3f
    cmp edi, TY_F32; je 3f
    mov edi, 0xF9000060; jmp a64_emit32     # str x0, [x3]
1:  mov edi, 0x39000060; jmp a64_emit32     # strb w0, [x3]
2:  mov edi, 0x79000060; jmp a64_emit32     # strh w0, [x3]
3:  mov edi, 0xB9000060; jmp a64_emit32     # str w0, [x3]

# a64_patch_loop_jumps(rdi=target_off, rsi=offs_arr, rdx=depths_arr, rcx=cnt_ptr)
a64_patch_loop_jumps:
    push rbx
    push r12
    push r13
    mov r12, qword ptr [rcx]
    mov r13, qword ptr [rip + a64_loop_depth]
    xor r8d, r8d
    xor r9d, r9d
.Laplj_loop:
    cmp r8, r12
    jae .Laplj_done
    mov eax, dword ptr [rdx + r8 * 4]
    cmp rax, r13
    jne .Laplj_keep
    push rdi
    push rsi
    push rdx
    push rcx
    push r8
    push r9
    mov ebx, dword ptr [rsi + r8 * 4]
    mov rsi, rdi
    mov edi, ebx
    call a64_patch_b26
    pop r9
    pop r8
    pop rcx
    pop rdx
    pop rsi
    pop rdi
    jmp .Laplj_next
.Laplj_keep:
    mov ebx, dword ptr [rsi + r8 * 4]
    mov dword ptr [rsi + r9 * 4], ebx
    mov dword ptr [rdx + r9 * 4], eax
    inc r9
.Laplj_next:
    inc r8
    jmp .Laplj_loop
.Laplj_done:
    mov qword ptr [rcx], r9
    pop r13
    pop r12
    pop rbx
    ret

