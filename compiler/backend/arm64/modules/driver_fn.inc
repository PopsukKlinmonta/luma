# compiler/backend/arm64/modules/driver_fn.inc — arm64_codegen driver & function emitter
# Format layout constants matching compiler/backend/formats/{elf64,macho64,pe32plus}.s (#821)
.ifndef ELF_BASE_VADDR
.equ ELF_BASE_VADDR,        0x400000
.endif
.ifndef ELF_HDR_TOTAL
.equ ELF_HDR_TOTAL,         120
.endif
.ifndef ELF_PHDR_SIZE
.equ ELF_PHDR_SIZE,         56
.endif
.ifndef MACHO_CODE_OFF
.equ MACHO_CODE_OFF,        0x280
.endif
.ifndef MACHO_DATA_CMD_PAD
.equ MACHO_DATA_CMD_PAD,    0x40
.endif
.ifndef MACHO_BASE_VADDR
.equ MACHO_BASE_VADDR,      0x100000000
.endif
.ifndef PE_TEXT_RVA
.equ PE_TEXT_RVA,           0x1000
.endif
.ifndef NODE_SLICE_EXPR
.equ NODE_SLICE_EXPR,       51
.endif

a64_ensure_bufs:
    cmp qword ptr [rip + a64_var_off], 0
    jne 1f
    mov rdi, (A64_MAX_VARS * 4) * 6 + (A64_MAX_VARS * 2) + (A64_MAX_JUMPS * 4) * 4 + (A64_MAX_TRAPS * 24) + (8192 * 8) + ((FN_BUF_CAP / FN_SIZE) * 5)
    call sys_mmap_anon
    test rax, rax
    jns 2f
    jmp fatal_arena_oom
2:  mov qword ptr [rip + a64_var_off], rax
    add rax, A64_MAX_VARS * 4
    mov qword ptr [rip + a64_var_loc], rax
    add rax, A64_MAX_VARS * 4
    mov qword ptr [rip + a64_var_weight], rax
    add rax, A64_MAX_VARS * 4
    mov qword ptr [rip + a64_var_first], rax
    add rax, A64_MAX_VARS * 4
    mov qword ptr [rip + a64_var_last], rax
    add rax, A64_MAX_VARS * 4
    mov qword ptr [rip + a64_var_klen_off], rax
    add rax, A64_MAX_VARS * 4
    mov qword ptr [rip + a64_var_flags], rax
    add rax, A64_MAX_VARS
    mov qword ptr [rip + a64_var_tried], rax
    add rax, A64_MAX_VARS
    mov qword ptr [rip + a64_brk_offs], rax
    add rax, A64_MAX_JUMPS * 4
    mov qword ptr [rip + a64_brk_depths], rax
    add rax, A64_MAX_JUMPS * 4
    mov qword ptr [rip + a64_cnt_offs], rax
    add rax, A64_MAX_JUMPS * 4
    mov qword ptr [rip + a64_cnt_depths], rax
    add rax, A64_MAX_JUMPS * 4
    mov qword ptr [rip + a64_trap_tab], rax
    add rax, A64_MAX_TRAPS * 16
    mov qword ptr [rip + a64_trap_reg], rax
    add rax, A64_MAX_TRAPS * 4
    mov qword ptr [rip + a64_trap_clen], rax
    add rax, A64_MAX_TRAPS * 4
    mov qword ptr [rip + a64_time_cold_tab], rax
    add rax, 8192 * 8
    mov qword ptr [rip + a64_dce_stack], rax
    add rax, (FN_BUF_CAP / FN_SIZE) * 4
    mov qword ptr [rip + a64_fn_reach], rax
1:  ret

# --- Top-Level Entrypoint: arm64_codegen() -> rax (0 ok, -1 err) ---
.global arm64_codegen
arm64_codegen:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    call a64_ensure_bufs
    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    call a64_ro_ht_reset
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + g_stdlib_ops], 0
    mov qword ptr [rip + g_prod_ops], 0
    call cg_detect_prog_mt
    mov qword ptr [rip + a64_loop_depth], 0
    mov qword ptr [rip + a64_sw_depth], 0
    mov qword ptr [rip + a64_rand_hoisted], 0
    mov qword ptr [rip + a64_str_active], 0
    mov qword ptr [rip + a64_brk_cnt], 0
    mov qword ptr [rip + a64_cnt_cnt], 0
    mov qword ptr [rip + a64_try_frame], 0
    mov qword ptr [rip + a64_trap_cnt], 0
    mov qword ptr [rip + a64_time_cold_cnt], 0
    mov qword ptr [rip + a64_f64_cnt], 0
    mov rsi, qword ptr [rip + g_mod_count]
    cmp rsi, MOD_MAX
    jbe 10f
    mov esi, MOD_MAX
10: shl esi, 2
    test esi, esi
    jz 11f
    lea rdi, [rip + a64_mod_trap]
    call mem_zero
11:

    mov rax, qword ptr [rip + g_test_fn_idx]
    cmp rax, -1
    jne .La64_has_main
    lea rdi, [rip + .La64_main]
    mov esi, 4
    call sema_find_fn
    cmp rax, -1
    jne .La64_has_main

    mov edi, TEXT_ERR_NO_MAIN
    call text_err
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .La64_ret

.La64_has_main:
    mov r12, rax

    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .La64_uefi_entry

    # If os.argc/arg/env is used (on POSIX), reserve [bss+0x60000..0x61000) and capture argc/argv/envp
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .La64_win_entry
    cmp qword ptr [rip + g_os_used], 0
    je .La64_skip_os_save
    mov qword ptr [rip + g_bss_size], 0x61000
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, bss_page
    mov edi, ebx; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .La64_os_save_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je .La64_os_save_fbsd
    # Linux ARM64 _start stack: [sp]=argc, sp+8=argv, argv+argc*8+8=envp
    WORDS
    .long 0xF94003E9         # ldr x9, [sp]
    .long 0xF9000109         # str x9, [x8, #0]
    .long 0x910023EA         # add x10, sp, #8
    .long 0xF900050A         # str x10, [x8, #8]
    .long 0x8B090D4B         # add x11, x10, x9, lsl #3
    .long 0x9100216B         # add x11, x11, #8
    .long 0xF900090B         # str x11, [x8, #16]
    WORDS_END
    jmp .La64_skip_os_save
.La64_os_save_fbsd:
    # FreeBSD ARM64 _start passes x0 = ap (&argc); argv = x0+8; envp = argv+argc*8+8
    WORDS
    .long 0xF9400009         # ldr x9, [x0]
    .long 0xF9000109         # str x9, [x8, #0]
    .long 0x9100200A         # add x10, x0, #8
    .long 0xF900050A         # str x10, [x8, #8]
    .long 0x8B090D4B         # add x11, x10, x9, lsl #3
    .long 0x9100216B         # add x11, x11, #8
    .long 0xF900090B         # str x11, [x8, #16]
    WORDS_END
    jmp .La64_skip_os_save
.La64_os_save_mac:
    # macOS ARM64 LC_MAIN passes x0=argc, x1=argv, x2=envp
    WORD_PAIR 0xF9000100, 0xF9000501  # str x0, [x8, #0] ; str x1, [x8, #8]
    mov edi, 0xF9000902; call a64_emit32  # str x2, [x8, #16]
    jmp .La64_skip_os_save
.La64_win_entry:
    # Enable UTF-8 console output on hosted Windows ARM64 startup (#214; w0 = 65001, zero shadow space)
    mov edi, 0x529FBD20; call a64_emit32    # mov w0, #65001
    mov edi, WIN_IAT_SET_CONSOLE_CP
    call a64_emit_win_call
.La64_skip_os_save:

    # _start: bl main -> exit(0 or x0)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x94000000                     # bl main
    call a64_emit32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, r12d
    call patch_add_plain

    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    jne 1f
    call a64_zero_x0                     # movz x0, #0
1:  cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .La64_win_exit
    mov edi, 94                             # Linux AArch64 SYS_exit_group (ends all threads, issue #755)
    mov esi, 1                              # macOS SYS_exit
    call a64_emit_syscall
    jmp .La64_emit_fns
.La64_win_exit:
    mov edi, WIN_IAT_EXIT_PROCESS
    call a64_emit_win_call
    jmp .La64_emit_fns

.La64_uefi_entry:
    # UEFI AArch64 entry: EFI_STATUS efi_main(x0=ImageHandle, x1=SystemTable)
    # Save AAPCS64 callee-saved registers (x19..x30 + d8..d15 = 160B, 16-byte aligned, #641)
    WORDS
    .long 0xA9B67BFD         # stp x29, x30, [sp, #-160]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xA90363F7         # stp x23, x24, [sp, #48]
    .long 0xA9046BF9         # stp x25, x26, [sp, #64]
    .long 0xA90573FB         # stp x27, x28, [sp, #80]
    .long 0x6D0627E8         # stp d8,  d9,  [sp, #96]
    .long 0x6D072FEA         # stp d10, d11, [sp, #112]
    .long 0x6D0837EC         # stp d12, d13, [sp, #128]
    .long 0x6D093FEE         # stp d14, d15, [sp, #144]
    .long 0x910003FD         # mov x29, sp
    WORDS_END

    # Store ImageHandle, SystemTable, SystemTable->ConOut ([x1, #0x40]), and saved sp into .data
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    WORDS
    .long 0xF9000100         # str x0, [x8, #0]   (UEFI_DATA_IMGH)
    .long 0xF9000501         # str x1, [x8, #8]   (UEFI_DATA_SYSTAB)
    .long 0xF9402029         # ldr x9, [x1, #64]  (SystemTable->ConOut)
    .long 0xF9000909         # str x9, [x8, #16]  (UEFI_DATA_CONOUT)
    .long 0x910003EA         # mov x10, sp
    .long 0xF9000D0A         # str x10, [x8, #24] (UEFI_DATA_RSP)
    WORDS_END

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x94000000; call a64_emit32    # bl main
    mov edi, ebx; mov esi, PATCH_CALL_FN; mov edx, r12d; call patch_add_plain

    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    jne 2f
    call a64_zero_x0    # movz x0, #0 (EFI_SUCCESS)
2:  call a64_emit_uefi_epilogue

.La64_emit_fns:
    # Transitive Dead Function Elimination (DCE) starting from entry (main or selected test)
    mov rdi, r12
    call a64_compute_reach
    # Emit only reachable functions
    xor r12d, r12d
.La64_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .La64_helpers
    mov rcx, qword ptr [rip + a64_fn_reach]
    cmp byte ptr [rcx + r12], 0
    je .La64_fn_next
    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .La64_fn_next
    mov rdi, r12
    call a64_emit_fn
.La64_fn_next:
    inc r12
    jmp .La64_fn_loop

.La64_helpers:
    call a64_emit_runtime_helpers

    # Apply all patches (PATCH_CALL_FN, PATCH_RODATA, PATCH_HELPER, PATCH_TRAP_MOD)
    xor r12d, r12d
    mov r13, qword ptr [rip + g_patch_count]
    mov r14, qword ptr [rip + g_code_buf]
    mov r15, qword ptr [rip + g_code_len]
.La64_ploop:
    cmp r12, r13
    jae .La64_ok
    mov rax, r12
    shl rax, PATCH_SHIFT
    add rax, qword ptr [rip + g_patches]
    mov ecx, dword ptr [rax + PATCH_OFF_CODE]
    mov edx, dword ptr [rax + PATCH_OFF_KIND]
    mov r8d, dword ptr [rax + PATCH_OFF_TARGET]

    cmp edx, PATCH_CALL_FN;  je .La64_p_fn
    cmp edx, PATCH_HELPER;   je .La64_p_helper
    cmp edx, PATCH_TRAP_MOD; je .La64_p_trap
    cmp edx, PATCH_RODATA;   je .La64_p_rodata
    cmp edx, PATCH_EXTERN;   je .La64_p_extern
    cmp edx, PATCH_DATA;     je .La64_p_bss
    cmp edx, PATCH_BSS;      je .La64_p_bss
    cmp edx, PATCH_IAT;      je .La64_p_iat
    jmp .La64_p_next

.La64_p_fn:
    mov rax, r8; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, dword ptr [rax + FN_OFF_CODE_OFF]
    mov eax, dword ptr [r14 + rcx]
    and eax, 0x9F000000
    cmp eax, 0x10000000
    je .La64_p_fn_adr
    mov r10, rsi
    cmp eax, 0x90000000
    je .La64_p_adrp
    mov edi, ecx
    call a64_patch_b26
    jmp .La64_p_next
.La64_p_fn_adr:
    mov rax, rsi
    sub rax, rcx
    lea rdi, [rax + 0x100000]
    cmp rdi, 0x200000
    jae .La64_too_far
    lea rdi, [r14 + rcx]
    call a64_patch_adr_imm
    jmp .La64_p_next

.La64_p_helper:
    lea r9, [rip + g_helper_offs]
    mov esi, dword ptr [r9 + r8 * 8]
    test esi, esi
    jz .La64_p_missing_helper
    mov edi, ecx
    call a64_patch_b26
    jmp .La64_p_next

.La64_p_trap:
    lea r9, [rip + a64_mod_trap]
    mov esi, dword ptr [r9 + r8 * 4]
    dec esi
    mov edi, ecx
    call a64_patch_b26
    jmp .La64_p_next

.La64_p_rodata:
    lea r10, [r15 + r8]                     # code_len + ro_off
.La64_p_adrp:
    # r10 = target, counted from the start of the code
    # Patch `adrp xd, page_delta; add xd, xd, #lo12` (±4 GiB range!)
    xor r9d, r9d                            # Windows/UEFI PE32+: .text RVA PE_TEXT_RVA (0 mod 4 KiB)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 1f
    mov r9d, MACHO_CODE_OFF
    cmp qword ptr [rip + g_bss_size], 0
    je 2f
    mov r9d, MACHO_CODE_OFF + MACHO_DATA_CMD_PAD
    jmp 2f
1:  cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 11f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 2f
11: mov r9d, ELF_HDR_TOTAL
    cmp qword ptr [rip + g_bss_size], 0
    je 2f
    mov r9d, ELF_HDR_TOTAL + ELF_PHDR_SIZE
2:  lea rax, [r10 + r9]                     # target_off = code_off + target
    mov r10, rax
    and r10d, 0xFFF                         # page_lo12
    shr rax, 12
    lea r11, [rcx + r9]                     # pc_off = code_off + insn_off
    shr r11, 12
    sub rax, r11                            # page_delta
    lea rdi, [r14 + rcx]
    call a64_patch_adr_imm
    shl r10d, 10                            # imm12 << 10
    mov eax, dword ptr [rdi + 4]
    and eax, 0xFFC003FF                     # preserve add xd, xd, #...
    or eax, r10d
    mov dword ptr [rdi + 4], eax
    jmp .La64_p_next

.La64_p_missing_helper:
    mov edi, STDERR_FD
    lea rsi, [rip + .La64_hlp_err]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .La64_ret

.La64_p_extern:
    # Report extern "C" call with source location, target name, and accurate help (#532)
    mov edi, r8d
    call a64_find_extern_call_tok
    cmp rax, -1
    je .La64_p_extern_noloc
    mov rdi, rax
    lea rsi, [rip + .La64_e0501]
    lea rdx, [rip + .La64_ext_linux]
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64; jne 1f
    lea rdx, [rip + .La64_ext_macos]; jmp 4f
1:  cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64; jne 2f
    lea rdx, [rip + .La64_ext_fbsd]; jmp 4f
2:  cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64; jne 3f
    lea rdx, [rip + .La64_ext_win]; jmp 4f
3:  cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64; jne 4f
    lea rdx, [rip + .La64_ext_uefi]
4:  lea rcx, [rip + .La64_ext_cause]
    lea r8, [rip + .La64_ext_help]
    call diag_report
    mov rax, -1
    jmp .La64_ret
.La64_p_extern_noloc:
    mov edi, STDERR_FD
    lea rsi, [rip + .La64_ext_unsup]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .La64_ret

.La64_p_iat:
    # Patch `adrp x16, idata_page` for Windows ARM64 PE32+ (.idata RVA = data_rva + data_vsize)
    mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    add rax, 0xFFF
    and rax, -0x1000
    add rax, PE_TEXT_RVA                    # data_rva
    mov r9, qword ptr [rip + g_bss_size]
    add r9, 64 + 0xFFF
    and r9, -0x1000
    cmp r9, PE_TEXT_RVA
    jae 1f
    mov r9d, PE_TEXT_RVA
1:  add rax, r9                             # idata_rva
    lea r9, [rcx + PE_TEXT_RVA]             # pc_rva
    jmp .La64_pb_enc

.La64_p_bss:
    # ADRP always counts 4 KiB units, even when the OS maps larger pages.
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .La64_pb_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .La64_pb_uefi
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .La64_pb_mac
    # ELF64 with two headers. Match the RW segment alignment in elf64_emit.
    lea rax, [r15 + ELF_HDR_TOTAL + ELF_PHDR_SIZE]
    add rax, qword ptr [rip + g_rodata_len]
    mov edx, 4096
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne 1f
    mov edx, LINUX_ARM64_ELF_ALIGN
1:  lea rax, [rax + rdx - 1]
    neg rdx
    and rax, rdx
    add rax, ELF_BASE_VADDR                 # bss_va
    lea r9, [rcx + ELF_BASE_VADDR + ELF_HDR_TOTAL + ELF_PHDR_SIZE] # pc_va
    jmp .La64_pb_enc
.La64_pb_uefi:
    # UEFI ARM64 PE32+: .text at PE_TEXT_RVA, .data at PE_TEXT_RVA + align_up_4k(code+ro)
    mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    add rax, 0xFFF
    and rax, -0x1000
    add rax, PE_TEXT_RVA                    # data_rva
    lea r9, [rcx + PE_TEXT_RVA]             # pc_rva
    jmp .La64_pb_enc
.La64_pb_mac:
    # macOS ARM64 Mach-O (__DATA -> code at MACHO_BASE_VADDR + MACHO_CODE_OFF + MACHO_DATA_CMD_PAD)
    lea rax, [r15 + MACHO_CODE_OFF + MACHO_DATA_CMD_PAD]
    add rax, qword ptr [rip + g_rodata_len]
    add rax, 0x3FFF
    and rax, -0x4000
    mov r9, MACHO_BASE_VADDR
    add rax, r9                             # bss_va
    lea r9, [r9 + rcx + MACHO_CODE_OFF + MACHO_DATA_CMD_PAD] # pc_va
.La64_pb_enc:
    shr rax, 12
    shr r9, 12
    sub rax, r9                             # page_delta (in 4 KiB pages)
    lea rdi, [r14 + rcx]
    call a64_patch_adr_imm
    jmp .La64_p_next

.La64_p_next:
    inc r12
    jmp .La64_ploop

.La64_too_far:
    mov dword ptr [rip + a64_far_branch], 1
.La64_ok:
    cmp dword ptr [rip + a64_far_branch], 0
    je 1f
    mov dword ptr [rip + a64_far_branch], 0
    mov edi, TEXT_ERR_FAR_BRANCH
    call text_err
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .La64_ret
1:  xor eax, eax
    cmp qword ptr [rip + g_err_count], 0
    je .La64_ret
    mov rax, -1
.La64_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_patch_adr_imm(rax=signed imm21, rdi=insn ptr): encode immlo/immhi into ADR or ADRP.
# Preserves rdi, rcx, r8..r15.
a64_patch_adr_imm:
    mov edx, eax
    and edx, 3
    shl edx, 29                             # immlo
    mov esi, eax
    sar esi, 2
    and esi, 0x7FFFF
    shl esi, 5                              # immhi
    or edx, esi
    mov eax, dword ptr [rdi]
    and eax, 0x9F00001F                     # preserve op + rd
    or eax, edx
    mov dword ptr [rdi], eax
    ret

# a64_find_extern_call_tok(edi=extern_fn_idx) -> rax (call token idx, or -1) (#532)
a64_find_extern_call_tok:
    push rbx
    push r12
    push r13
    mov r12d, edi
    xor ebx, ebx
    mov r13, qword ptr [rip + g_fn_count]
.Lafect_fn:
    cmp rbx, r13
    jae .Lafect_fallback
    mov rcx, qword ptr [rip + a64_fn_reach]
    cmp byte ptr [rcx + rbx], 0
    je .Lafect_next
    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lafect_next
    mov eax, dword ptr [rax + FN_OFF_NODE]
    cmp eax, -1
    je .Lafect_next
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    mov esi, r12d
    call a64_find_call_node_tok
    cmp rax, -1
    jne .Lafect_ret
.Lafect_next:
    inc rbx
    jmp .Lafect_fn
.Lafect_fallback:
    mov rax, r12
    cmp rax, r13
    jae .Lafect_none
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movsxd rax, dword ptr [rax + FN_OFF_DEF_TOK]
    cmp rax, 0
    jl .Lafect_none
    cmp rax, qword ptr [rip + g_tok_count]
    jae .Lafect_none
    jmp .Lafect_ret
.Lafect_none:
    mov rax, -1
.Lafect_ret:
    pop r13
    pop r12
    pop rbx
    ret

# a64_find_call_node_tok(rdi=node_idx, esi=target_fn_idx) -> rax (tok_idx or -1)
a64_find_call_node_tok:
    cmp rdi, 0; jle .Lafcnt_none
    cmp rdi, qword ptr [rip + g_node_count]; jae .Lafcnt_none
    push rbx; push r12; push r13
    mov r13d, esi
.Lafcnt_loop:
    cmp rdi, 0; jle .Lafcnt_done
    cmp rdi, qword ptr [rip + g_node_count]; jae .Lafcnt_done
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_KIND]

    cmp ebx, NODE_CALL; jne 1f
    cmp dword ptr [r12 + NODE_OFF_SYM], r13d
    jne 10f
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    jmp .Lafcnt_ret
10: mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    jmp .Lafcnt_next

1:  cmp ebx, NODE_CLOSURE; jne 2f
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    jmp .Lafcnt_next

2:  cmp ebx, NODE_ARRAY_LIT; je .Lafcnt_a
    cmp ebx, NODE_CAST; je .Lafcnt_a
    cmp ebx, NODE_UNARY; je .Lafcnt_a
    cmp ebx, NODE_RETURN; je .Lafcnt_a
    cmp ebx, NODE_EXPR_STMT; je .Lafcnt_a
    cmp ebx, NODE_BLOCK; je .Lafcnt_a
    cmp ebx, NODE_FIELD; je .Lafcnt_a
    cmp ebx, NODE_FIELD_INIT; je .Lafcnt_a
    cmp ebx, NODE_INDEX; je .Lafcnt_a
    cmp ebx, NODE_ENUM_VAL; je .Lafcnt_a
    cmp ebx, NODE_STRUCT_LIT; je .Lafcnt_a
    cmp ebx, NODE_OPT_WRAP; je .Lafcnt_a
    cmp ebx, NODE_RES_OK; je .Lafcnt_a
    cmp ebx, NODE_RES_ERR; je .Lafcnt_a
    cmp ebx, NODE_TRY_OP; je .Lafcnt_a
    cmp ebx, NODE_AWAIT; je .Lafcnt_a
    cmp ebx, NODE_ASSIGN; je .Lafcnt_a
    cmp ebx, NODE_LET; je .Lafcnt_a

    cmp ebx, NODE_BINARY; je .Lafcnt_ab
    cmp ebx, NODE_WHILE; je .Lafcnt_ab
    cmp ebx, NODE_TRY; je .Lafcnt_ab
    cmp ebx, NODE_COALESCE; je .Lafcnt_ab
    cmp ebx, NODE_INDEX_ASSIGN; je .Lafcnt_ab
    cmp ebx, NODE_FIELD_ASSIGN; je .Lafcnt_ab
    cmp ebx, NODE_METHOD; je .Lafcnt_ab
    cmp ebx, NODE_CALL_IND; je .Lafcnt_ab

    cmp ebx, NODE_FOR_EACH; jne 3f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    jmp .Lafcnt_next

3:  cmp ebx, NODE_IF; je .Lafcnt_abc
    cmp ebx, NODE_FOR_RANGE; je .Lafcnt_abc
    cmp ebx, NODE_SWITCH; je .Lafcnt_abc
    cmp ebx, NODE_MATCH; je .Lafcnt_abc
    cmp ebx, NODE_CASE; je .Lafcnt_abc
    cmp ebx, NODE_SLICE_EXPR; je .Lafcnt_abc

    cmp ebx, NODE_FOR; jne .Lafcnt_next
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    jmp .Lafcnt_next

.Lafcnt_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    jmp .Lafcnt_next
.Lafcnt_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret
    jmp .Lafcnt_next
.Lafcnt_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call a64_find_call_node_tok
    cmp rax, -1; jne .Lafcnt_ret

.Lafcnt_next:
    movsxd rdi, dword ptr [r12 + NODE_OFF_NEXT]
    jmp .Lafcnt_loop
.Lafcnt_done:
    mov rax, -1
.Lafcnt_ret:
    pop r13; pop r12; pop rbx
    ret
.Lafcnt_none:
    mov rax, -1
    ret

SEC_RODATA
.La64_e0501:     .asciz "E0501"
.La64_ext_linux: .asciz "extern \"C\" calls are not supported on linux-arm64"
.La64_ext_macos: .asciz "extern \"C\" calls are not supported on macos-arm64"
.La64_ext_fbsd:  .asciz "extern \"C\" calls are not supported on freebsd-arm64"
.La64_ext_win:   .asciz "extern \"C\" calls are not supported on windows-arm64"
.La64_ext_uefi:  .asciz "extern \"C\" calls are not supported on uefi-arm64"
.La64_ext_cause: .asciz "this target emits a standalone binary without object-file C FFI linking"
.La64_ext_help:  .asciz "C FFI calls are currently supported only on the x86_64 object or linux-kernel targets"
.La64_ext_unsup: .asciz "error[E0501]: extern \"C\" calls are not supported on ARM64 targets\n"
SEC_BSS
.p2align 3
a64_epi_cnt:    .quad 0                     # branches waiting for shared drop epilogue
a64_epi_offs:   .space 16384 * 4            # code offsets of `b shared_epi` placeholders
SEC_TEXT

# --- Function Emitter ---
a64_emit_epilogue:
    # A scalar return can bypass several loop exits. Rewind the outer
    # mark before restoring the frame. The scope helper preserves x0/d0.
    mov rax, qword ptr [rip + a64_str_active]
    test eax, eax
    jz .Laepi_no_scope
    push rbx
    mov rbx, rax
1:  dec rbx
    jz 2f
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    jmp 1b
2:  call a64_rewind_plain_strings
    pop rbx
.Laepi_no_scope:
    cmp qword ptr [rip + a64_cur_fn_has_drop], 0
    je .Laepi_done
    mov rcx, qword ptr [rip + a64_epi_cnt]
    cmp rcx, 16384
    jae a64_emit_drop_epilogue
    call a64_emit_b_ph
    mov rcx, qword ptr [rip + a64_epi_cnt]
    lea rdx, [rip + a64_epi_offs]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a64_epi_cnt]
    ret

a64_emit_drop_epilogue:
    push rbx
    push r12
    push r13
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov ebx, dword ptr [rax + FN_OFF_RET_TYPE]
    cmp ebx, TY_F64
    jne 5f
    mov edi, 0xFC1F0FE0; call a64_emit32    # str d0, [sp, #-16]!
    jmp 6f
5:  call a64_push_x0                        # preserve return value in x0
6:  mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx r12d, word ptr [rax + FN_OFF_NVARS]
    xor r13d, r13d
2:  cmp r13d, r12d
    jae 4f
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + r13 * 4]
    test eax, VMETA_BYREF
    jnz 3f
    movzx eax, al
    cmp eax, TY_SB
    jb 3f
    cmp eax, TY_SLICE_BASE
    jae 3f
    mov edi, r13d
    xor esi, esi
    call a64_lea_var                        # x0 = &v
    mov edi, HELPER_VEC_FREE
    call a64_helper_direct
3:  inc r13d
    jmp 2b
4:  cmp ebx, TY_F64
    jne 41f
    mov edi, 0xFC4107E0; call a64_emit32    # ldr d0, [sp], #16
    jmp 42f
41: xor edi, edi
    call a64_pop                            # restore return value x0
42: pop r13
    pop r12
    pop rbx
.Laepi_done:
    cmp qword ptr [rip + a64_has_frame], 0
    jne 10f
    call a64_ret    # zero-frame leaf ret
    ret
10: mov esi, 0x400000
    xor edx, edx
    call a64_emit_saved_pairs
    mov edi, 0x910003BF; call a64_emit32    # mov sp, x29
    WORD_PAIR 0xA8C17BFD, 0xD65F03C0  # ldp x29, x30, [sp], #16 ; ret
    ret

# a64_emit_saved_pairs(esi = 0 to save or 0x400000 to restore, edx = 1 when the first
# pair also reserves the area): the used pairs of x19..x28 and d8..d31, which lie below x29.
# The offsets are fixed: with one push or pop per pair every call waited for the stack pointer
# of the one before, and recursive functions took up to 30% longer.
a64_emit_saved_pairs:
    push rbx
    push r12
    push r13
    push r14
    mov r12d, esi
    mov r13d, edx
    mov r14, qword ptr [rip + a64_save_bytes]
    neg r14d                                # offset of the next pair
    xor ebx, ebx                            # 0..4 for x19..x28, 5..16 for d8..d31
1:  mov rax, qword ptr [rip + a64_used_int_mask]
    mov edi, 0xA9000000 | (20 << 10) | (29 << 5) | 19   # stp x19, x20, [x29]
    lea ecx, [rbx + rbx]
    cmp ebx, 5
    jb 2f
    mov rax, qword ptr [rip + a64_used_fp_mask]
    mov edi, 0x6D000000 | (9 << 10) | (29 << 5) | 8     # stp d8, d9, [x29]
    sub ecx, 10
2:  shr rax, cl
    test eax, 3
    jz 4f
    imul ecx, ecx, 0x401
    add edi, ecx
    or edi, r12d
    test r13d, r13d
    jz 3f
    xor r13d, r13d
    add edi, 0x800000 | (2 << 5)            # stp ..., [sp, #-save_bytes]!
3:  mov eax, r14d
    sar eax, 3
    and eax, 0x7F
    shl eax, 15
    or edi, eax
    call a64_emit32
    add r14d, 16
4:  inc ebx
    cmp ebx, 17
    jb 1b
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_compute_reach(rdi=entry_idx): transitive Dead Function Elimination from entry
a64_compute_reach:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    # Zero reach table
    mov rcx, qword ptr [rip + g_fn_count]
    cmp rcx, FN_BUF_CAP / FN_SIZE; jbe 1f; mov ecx, FN_BUF_CAP / FN_SIZE
1:  mov r8, qword ptr [rip + a64_fn_reach]
    xor eax, eax
2:  cmp rax, rcx; jae 3f
    mov byte ptr [r8 + rax], 0
    inc rax; jmp 2b
3:
    xor r14d, r14d                          # r14 = worklist stack count
    # Seed entry_idx (main, or the selected @test / test_ function during `luma test`)
    cmp rdi, rcx; jae 7f
    mov byte ptr [r8 + rdi], 1
    mov r9, qword ptr [rip + a64_dce_stack]
    mov dword ptr [r9], edi
    mov r14d, 1

7:  # Worklist loop
    test r14, r14; jz 9f
    dec r14
    mov r9, qword ptr [rip + a64_dce_stack]
    mov ebx, dword ptr [r9 + r14 * 4]       # fn_idx
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz 7b
    mov eax, dword ptr [rax + FN_OFF_NODE]
    cmp eax, -1; je 7b
    mov dword ptr [rip + a64_dce_fn], ebx
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]   # fn body node
    call a64_dce_walk
    jmp 7b
9:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_dce_mark(edi=fn_idx): mark fn reachable & push onto worklist (uses r14 as stack count)
SEC_BSS
.p2align 2
a64_dce_fn: .long 0                         # the function being walked
SEC_TEXT
a64_dce_mark:
    cmp rdi, qword ptr [rip + g_fn_count]; jae 1f
    cmp rdi, FN_BUF_CAP / FN_SIZE; jae 1f
    mov r8, qword ptr [rip + a64_fn_reach]
    cmp byte ptr [r8 + rdi], 0; jne 1f
    mov byte ptr [r8 + rdi], 1
    mov r9, qword ptr [rip + a64_dce_stack]
    mov dword ptr [r9 + r14 * 4], edi
    inc r14
1:  ret

# a64_dce_walk(rdi=node_idx): walk AST node & siblings, marking called/referenced functions
a64_dce_walk:
    cmp rdi, 0; jle .Ladw_ret
    cmp rdi, qword ptr [rip + g_node_count]; jae .Ladw_ret
    push rbx; push r12
.Ladw_loop:
    cmp rdi, 0; jle .Ladw_done
    cmp rdi, qword ptr [rip + g_node_count]; jae .Ladw_done
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_KIND]

    cmp ebx, NODE_CALL; jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, BUILTIN_SYNC_SPAWN; je 10f
    cmp edi, BUILTIN_FN_PTR;     jne 11f
10: mov edi, dword ptr [r12 + NODE_OFF_AUX] # sync.spawn / fnPtr store target fn_idx in NODE_OFF_AUX
11: cmp edi, dword ptr [rip + a64_dce_fn]; jne 12f
    mov eax, edi; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov byte ptr [rax + FN_OFF_SELF_REC], 1
12: call a64_dce_mark
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk
    jmp .Ladw_next

1:  cmp ebx, NODE_CLOSURE; jne 2f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call a64_dce_mark
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_dce_walk
    jmp .Ladw_next

2:  # Single-child A only
    cmp ebx, NODE_ARRAY_LIT; je .Ladw_a
    cmp ebx, NODE_CAST; je .Ladw_a
    cmp ebx, NODE_UNARY; je .Ladw_a
    cmp ebx, NODE_RETURN; je .Ladw_a
    cmp ebx, NODE_EXPR_STMT; je .Ladw_a
    cmp ebx, NODE_BLOCK; je .Ladw_a
    cmp ebx, NODE_FIELD; je .Ladw_a
    cmp ebx, NODE_FIELD_INIT; je .Ladw_a
    cmp ebx, NODE_INDEX; je .Ladw_a
    cmp ebx, NODE_ENUM_VAL; je .Ladw_a
    cmp ebx, NODE_STRUCT_LIT; je .Ladw_a
    cmp ebx, NODE_OPT_WRAP; je .Ladw_a
    cmp ebx, NODE_RES_OK; je .Ladw_a
    cmp ebx, NODE_RES_ERR; je .Ladw_a
    cmp ebx, NODE_TRY_OP; je .Ladw_a
    cmp ebx, NODE_AWAIT; je .Ladw_a
    cmp ebx, NODE_ASSIGN; je .Ladw_a
    cmp ebx, NODE_LET; je .Ladw_a

    # Two-child A + B (including NODE_CALL_IND where C is fn_ty, NOT a node!)
    cmp ebx, NODE_BINARY; je .Ladw_ab
    cmp ebx, NODE_WHILE; je .Ladw_ab
    cmp ebx, NODE_TRY; je .Ladw_ab
    cmp ebx, NODE_COALESCE; je .Ladw_ab
    cmp ebx, NODE_INDEX_ASSIGN; je .Ladw_ab
    cmp ebx, NODE_FIELD_ASSIGN; je .Ladw_ab
    cmp ebx, NODE_METHOD; je .Ladw_ab
    cmp ebx, NODE_CALL_IND; je .Ladw_ab

    # A + C (NODE_FOR_EACH)
    cmp ebx, NODE_FOR_EACH; jne 3f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a64_dce_walk
    jmp .Ladw_next

3:  # Three-child A + B + C (explicit whitelist only)
    cmp ebx, NODE_IF; je .Ladw_abc
    cmp ebx, NODE_FOR_RANGE; je .Ladw_abc
    cmp ebx, NODE_SWITCH; je .Ladw_abc
    cmp ebx, NODE_MATCH;  je .Ladw_abc
    cmp ebx, NODE_CASE; je .Ladw_abc
    cmp ebx, NODE_SLICE_EXPR; je .Ladw_abc

    # Four-child A + B + C + D (NODE_FOR: init, cond, step, body)
    cmp ebx, NODE_FOR; jne .Ladw_next
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call a64_dce_walk
    jmp .Ladw_next

.Ladw_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a64_dce_walk
    jmp .Ladw_next
.Ladw_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_dce_walk
    jmp .Ladw_next
.Ladw_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_dce_walk

.Ladw_next:
    movsxd rdi, dword ptr [r12 + NODE_OFF_NEXT]
    jmp .Ladw_loop
.Ladw_done:
    pop r12; pop rbx
.Ladw_ret:
    ret

# a64_emit_str_length() emits x0 = len(x0). The leaf helper uses only
# x0..x2. Cache two (pointer, length) pairs in this invocation's own frame.
a64_emit_str_length:
    # The helper's shared slots hold only the results of path and encoding
    # functions, so indexing needs this entry to stay linear.
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz .La64_len_slow
    push rbx
    shl edi, 10
    or edi, 0xD10003A3                      # sub x3, x29, #cache_off
    call a64_emit32
    WORDS
    .long 0xF9400061         # ldr x1, [x3]          (ptr0)
    .long 0xEB01001F         # cmp x0, x1
    .long 0x54000061         # b.ne check1 (+3 insns)
    .long 0xF9400460         # ldr x0, [x3, #8]      (len0)
    .long 0x1400000B         # b done (+11 insns)
    .long 0xF9400862         # check1: ldr x2, [x3, #16] (ptr1)
    .long 0xEB02001F         # cmp x0, x2
    .long 0x54000061         # b.ne miss (+3 insns)
    .long 0xF9400C60         # ldr x0, [x3, #24]     (len1)
    .long 0x14000006         # b done (+6 insns)
    .long 0xF9400462         # miss: ldr x2, [x3, #8] (old len0)
    .long 0xA9010861         # stp x1, x2, [x3, #16]  (demote slot0 -> slot1)
    .long 0xF9000060         # str x0, [x3]           (new ptr0)
    WORDS_END
    mov edi, HELPER_STR_LEN; call a64_helper_direct
    mov edi, 0xF9000460; call a64_emit32    # str x0, [x3, #8]
    pop rbx
    ret
.La64_len_slow:
    mov edi, HELPER_STR_LEN
    xor esi, esi
    jmp a64_emit_bl_helper

# Return from a simple base case before the prologue (r12 = function)
a64_emit_entry_guard:
    mov qword ptr [rip + a64_guard_fn], -1
    mov rdi, r12
    call entry_guard
    test eax, eax
    jz 9f
    call a64_emit_guard_cmp
    xor eax, 1
    mov edi, eax
    call a64_emit_bcond_ph
    push rax
    call a64_emit_guard_result
    call a64_ret    # ret
    pop rdi
    call a64_patch_b19_here
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    mov qword ptr [rip + a64_guard_fn], rax
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + a64_guard_body], rax
9:  ret

# The result of the base case in x0. The arguments are still in their registers.
a64_emit_guard_result:
    mov rsi, qword ptr [rip + eg_ret + 8]
    xor edi, edi
    cmp qword ptr [rip + eg_ret], 1
    jne a64_mov_imm64
    test esi, esi
    jz 9f                                   # already in x0
    mov edi, esi
    shl edi, 16
    or edi, 0xAA0003E0                      # mov x0, xC
    jmp a64_emit32
9:  ret

# Compare as entry_guard found -> eax = condition code for the base case
a64_emit_guard_cmp:
    mov edi, dword ptr [rip + eg_lhs + 8]
    shl edi, 5
    mov eax, dword ptr [rip + eg_rhs + 8]
    cmp qword ptr [rip + eg_rhs], 1
    je 1f
    shl eax, 10
    or eax, 0xF100001F                      # cmp xA, #imm
    jmp 2f
1:  shl eax, 16
    or eax, 0xEB00001F                      # cmp xA, xB
2:  or edi, eax
    call a64_emit32
    mov ecx, dword ptr [rip + eg_op]
    lea rax, [rip + .Laeg_cond]
    movzx eax, byte ptr [rax + rcx - TOK_EQ]
    ret

# a64_emit_guarded_call(edi = function) -> eax = 1 when the call was emitted here.
# The arguments are in their registers. A function that calls itself tests the base case
# first, which for most recursive functions saves more than half of the calls.
.global a64_emit_guarded_call
a64_emit_guarded_call:
    xor eax, eax
    mov edi, edi
    cmp rdi, qword ptr [rip + a64_guard_fn]
    jne 9f
    mov ecx, dword ptr [rip + eg_ret + 8]
    cmp qword ptr [rip + eg_ret], 1
    je 1f
    test ecx, ecx
    jnz 9f
    mov ecx, 31                             # the constant 0
1:  push rbx
    push r12
    mov r12d, ecx
    call a64_emit_guard_cmp
    mov ebx, eax
    test r12d, r12d
    jz 2f
    mov edi, r12d
    shl edi, 5
    mov eax, ebx
    shl eax, 12
    or edi, eax
    or edi, 0x9A800000                      # csel x0, xC, x0, cond
    call a64_emit32
2:  mov edi, ebx
    call a64_emit_bcond_ph
    mov r12, rax
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x94000000; call a64_emit32    # bl past the test
    mov edi, ebx
    mov rsi, qword ptr [rip + a64_guard_body]
    call a64_patch_b26
    mov rdi, r12
    call a64_patch_b19_here
    mov eax, 1
    pop r12
    pop rbx
9:  ret
SEC_RODATA
.Laeg_cond: .byte 0, 1, 11, 13, 12, 10      # eq, ne, lt, le, gt, ge
SEC_TEXT

a64_emit_fn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rip + a64_cur_fn_idx], rdi
    mov r12, rdi
    shl r12, FN_SHIFT
    add r12, qword ptr [rip + g_fns]

    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + a64_cur_vmeta], rdx

    mov edi, dword ptr [r12 + FN_OFF_DEF_TOK]
    call a64_set_loc_tok

    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    # Pass 1: Pure Additive Recurrence Iterative Lowering (e.g. fib(n) -> O(n) checked loop!)
    call a64_try_emit_additive_rec
    test eax, eax
    jz .Laf_normal_fn
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret
.Laf_normal_fn:
    # Analyze function: leaf detection, weighted int/FP register allocation, 3-pass stack layout
    mov qword ptr [rip + a64_inl_depth], 0
    mov qword ptr [rip + a64_inl_x_cur], 10
    mov qword ptr [rip + a64_inl_d_cur], 20
    mov qword ptr [rip + a64_inl_ret_active], 0
    mov qword ptr [rip + a64_inl_ret_cnt], 0
    mov qword ptr [rip + a64_inl_budget], 0
    mov qword ptr [rip + a64_fr_depth], 0
    mov qword ptr [rip + a64_hc_cnt], 0
    mov qword ptr [rip + a64_epi_cnt], 0
    mov rdi, r12
    call a64_analyze_fn

    cmp qword ptr [rip + a64_has_frame], 0
    je .Laf_params                          # true zero-frame leaf: 0 prologue instructions!

    call a64_emit_entry_guard
    # Prologue: stp x29, x30, [sp, #-16]!; mov x29, sp
    WORD_PAIR 0xA9BF7BFD, 0x910003FD

    # Reserve the saved registers and the locals in one step when the offset allows it
    mov r9, qword ptr [rip + a64_frame_sz]
    mov eax, dword ptr [rip + a64_save_bytes]
    test eax, eax
    jz .Laf_sub_frame
    mov edx, 1
    test r9d, r9d
    jz 2f                                   # the first store does it
    lea edi, [r9 + rax]
    xor r9d, r9d
    cmp edi, 4095
    jbe 1f
    mov edi, eax
    mov r9, qword ptr [rip + a64_frame_sz]
1:  push r9
    shl edi, 10
    or edi, 0xD10003FF                      # sub sp, sp, #bytes
    call a64_emit32
    pop r9
    xor edx, edx
2:  push r9
    xor esi, esi
    call a64_emit_saved_pairs
    pop r9

.Laf_sub_frame:
    test r9d, r9d
    jz .Laf_params
    cmp r9d, 4095
    ja .Laf_sub_big
    mov edi, r9d
    shl edi, 10
    or edi, 0xD10003FF                      # sub sp, sp, #frame_sz
    call a64_emit32
    jmp .Laf_params
.Laf_sub_big:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Laf_sub_big_plain
    # Windows ARM64 >4 KiB stack guard probe loop: step down 4096 bytes at a time
    mov edi, 9
    mov rsi, r9
    call a64_mov_imm64
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xF140053F; call a64_word_b_ls    # cmp x9, #4096
    mov r15, rax # b.ls final
    WORD_PAIR 0xD14007FF, 0xF90003FF  # sub sp, sp, #4096 ; str xzr, [sp]
    mov edi, 0xD1400529; call a64_word_b  # sub x9, x9, #4096
    call a64_patch_b26_r14
    mov edi, r15d; call a64_patch_b19_here
    WORD_PAIR 0xCB2963FF, 0xF90003FF  # sub sp, sp, x9 ; str xzr, [sp]
    jmp .Laf_params
.Laf_sub_big_plain:
    mov edi, 9
    mov rsi, r9
    call a64_mov_imm64
    mov edi, 0xCB2963FF; call a64_emit32    # sub sp, sp, x9 (uxtx)

.Laf_params:
    # Pass 3: Record tail-recursion loop entry right after prologue (before storing incoming params!)
    mov qword ptr [rip + a64_tre_eligible], 0
    mov qword ptr [rip + a64_tre_tail_stmt], -1
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_EXTERN
    jnz .Laf_tre_skip
    cmp qword ptr [rip + a64_has_spill_params], 0
    jne .Laf_tre_skip
    cmp qword ptr [rip + a64_cur_fn_has_drop], 0
    jne .Laf_tre_skip
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + a64_tre_top_off], rax
    mov qword ptr [rip + a64_tre_eligible], 1
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call a64_find_tail_stmt
    mov qword ptr [rip + a64_tre_tail_stmt], rax
.Laf_tre_skip:
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz 1f
    shl edi, 10
    or edi, 0xD10003A9                      # sub x9, x29, #cache_off
    call a64_emit32
    WORD_PAIR 0xA9007D3F, 0xA9017D3F        # stp xzr, xzr, [x9] ; stp xzr, xzr, [x9, #16]
1:
    # Store incoming AAPCS64 params (x0..x6 for int/ptr/sret, d0..d6 for f64, overflow at [x29, #16+sidx*8])
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r13, rax                            # NODE_FN ptr
    mov r14, qword ptr [r13 + NODE_OFF_A]   # param node idx
    xor ebx, ebx                            # xidx
    xor r15d, r15d                          # fidx
    push 0                                  # [rsp + 0] = spill slot index (sidx)
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Laf_ploop
    xor edi, edi
    xor esi, esi
    call a64_store_var                      # var_id 0 = x0 (sret_ptr)
    mov ebx, 1
.Laf_ploop:
    cmp r14, -1
    je .Laf_p_done
    mov rax, r14
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    push rax                                # [rsp+0] = NODE_PARAM ptr, [rsp+8] = sidx
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_F64
    je .Laf_pf64
    cmp ebx, 7
    jae .Laf_pint_spill
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, ebx
    call a64_store_var
    jmp .Laf_pint_w1_done
.Laf_pint_spill:
    mov edi, dword ptr [rsp + 8]
    inc qword ptr [rsp + 8]
    call a64_load_spill_x8
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, 8
    call a64_store_var
.Laf_pint_w1_done:
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE
    jb .Laf_pnext
    cmp ecx, TY_ARRAY_BASE
    jae .Laf_pnext
    cmp ebx, 7
    jae .Laf_pslice_spill
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    mov esi, ebx
    call a64_store_var
    jmp .Laf_pslice_done
.Laf_pslice_spill:
    mov edi, dword ptr [rsp + 8]
    inc qword ptr [rsp + 8]
    call a64_load_spill_x8
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    mov esi, 8
    call a64_store_var
.Laf_pslice_done:
    inc ebx
    jmp .Laf_pnext
.Laf_pf64:
    cmp r15d, 7
    jae .Laf_pf64_spill
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, r15d
    call a64_store_fvar
    jmp .Laf_pf64_done
.Laf_pf64_spill:
    mov edi, dword ptr [rsp + 8]
    inc qword ptr [rsp + 8]
    call a64_load_spill_d7
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, 7
    call a64_store_fvar
.Laf_pf64_done:
    inc r15d
.Laf_pnext:
    pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laf_ploop

.Laf_p_done:
    add rsp, 8                              # pop sidx

.Laf_body:
    # Zero-initialize owned local Vec<T>/StringBuilder slots so early returns are safe
    cmp qword ptr [rip + a64_cur_fn_has_drop], 0
    je .Laf_zvec_done
    movzx r14d, word ptr [r12 + FN_OFF_NVARS]
    xor ebx, ebx
2:  cmp ebx, r14d
    jae .Laf_zvec_done
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + rbx * 4]
    test eax, VMETA_BYREF
    jnz 3f
    movzx eax, al
    cmp eax, TY_SB
    jb 3f
    cmp eax, TY_SLICE_BASE
    jae 3f
    mov edi, ebx
    mov esi, 9
    call a64_lea_var                        # x9 = &v
    WORD_PAIR 0xF900013F, 0xF900053F  # str xzr, [x9, #0] ; str xzr, [x9, #8]
    mov edi, 0xF900093F; call a64_emit32  # str xzr, [x9, #16]
3:  inc ebx
    jmp 2b
.Laf_zvec_done:
    # Function-scope automatic string arena rewind for non-string-returning helpers
    cmp qword ptr [rip + a64_has_frame], 0; je .Laf_no_fn_str
    cmp qword ptr [rip + a64_fn_is_leaf], 0; jne .Laf_no_fn_str
    cmp qword ptr [rip + a64_try_frame], 0; jne .Laf_no_fn_str
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64; je 10f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64; je 10f
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64; jne .Laf_no_fn_str
10: mov rdi, qword ptr [rip + a64_cur_fn_idx]
    mov rsi, qword ptr [rip + a64_cur_vmeta]
    call cg_check_str_fn
    test eax, eax; jz .Laf_no_fn_str
    mov qword ptr [rip + a64_tre_eligible], 0
    mov r14, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORDS
    .long 0x91404108         # add x8, x8, #0x10000
    .long 0xA9402909         # ldp x9, x10, [x8]
    .long 0xA9BE2BE9         # stp x9, x10, [sp, #-32]!
    .long 0xF9400909         # ldr x9, [x8, #16]
    .long 0xD288000A         # movz x10, #16384
    .long 0xA9012BE9         # stp x9, x10, [sp, #16]
    WORDS_END
    mov rax, qword ptr [rip + a64_str_active]
    imul rcx, rax, 20
    lea rdx, [rip + a64_evac_stack]
    mov dword ptr [rdx + rcx], 0
    inc qword ptr [rip + a64_str_active]
.Laf_no_fn_str:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call a64_emit_block

    # Skip unreachable implicit return 0 when the top-level body ends with a return
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1
    je .Laf_implicit_ret
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1
    je .Laf_implicit_ret
30: mov rcx, rax
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    movsxd rdx, dword ptr [rcx + NODE_OFF_NEXT]
    cmp rdx, -1
    je 31f
    mov rax, rdx
    jmp 30b
31: cmp dword ptr [rcx + NODE_OFF_KIND], NODE_RETURN
    je .Laf_after_ret

.Laf_implicit_ret:
    # Implicit return 0
    cmp dword ptr [r12 + FN_OFF_RET_TYPE], TY_F64
    jne 1f
    mov edi, 0x2F00E400; call a64_emit32    # movi d0, #0
    jmp 2f
1:  call a64_zero_x0    # movz x0, #0
2:  call a64_emit_epilogue

.Laf_after_ret:
    # Emit shared drop epilogue once and patch all return branches to it
    mov rbx, qword ptr [rip + a64_epi_cnt]
    test rbx, rbx
    jz .Laf_no_shared_epi
    lea r14, [rip + a64_epi_offs]
    lea rcx, [rbx - 1]
    mov eax, dword ptr [r14 + rcx * 4]
    add rax, 4
    cmp rax, qword ptr [rip + g_code_len]
    jne 32f
    sub qword ptr [rip + g_code_len], 4     # final return falls straight into epilogue
    dec rbx
32: xor r15d, r15d
33: cmp r15, rbx
    jae 34f
    mov edi, dword ptr [r14 + r15 * 4]
    call a64_patch_b26_here
    inc r15
    jmp 33b
34: mov qword ptr [rip + a64_epi_cnt], 0
    call a64_emit_drop_epilogue
.Laf_no_shared_epi:
    mov qword ptr [rip + a64_str_active], 0
    call a64_flush_traps
    call a64_flush_time_cold

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Each non-escaping loop owns a 32-byte mark on the guest stack.
# A jump to an enclosing catch skips the stack adjustment, but the catch
# sets the stack pointer from the frame again.
# Only non-leaf functions save LR and keep locals out of caller registers.
a64_mark_loop_strings:
    push rbx
    push r14
    xor eax, eax
    cmp qword ptr [rip + a64_inl_depth], 0; jne .Lams_ret
    cmp qword ptr [rip + a64_fn_is_leaf], 0; jne .Lams_ret
    cmp qword ptr [rip + a64_str_active], 16; jae .Lams_ret
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64; jne .Lams_ret
1:  mov rdi, r12
    mov rsi, qword ptr [rip + a64_cur_fn_idx]
    mov rdx, qword ptr [rip + a64_cur_vmeta]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_FOR_EACH
    jne 10f
    # Support NODE_FOR_EACH string arena reclamation even if cg_check_str_loop only checks NODE_FOR_RANGE (#146)
    sub rsp, NODE_SIZE
    mov dword ptr [rsp + NODE_OFF_KIND], NODE_FOR_RANGE
    mov dword ptr [rsp + NODE_OFF_FLAGS], 0
    mov rax, qword ptr [r12 + NODE_OFF_C]
    mov qword ptr [rsp + NODE_OFF_C], rax
    mov rdi, rsp
    call cg_check_str_loop
    add rsp, NODE_SIZE
    jmp 12f
10: call cg_check_str_loop
12: test eax, eax
    jz .Lams_ret
    mov ebx, eax                            # 1 = plain, 2 = evacuating
    cmp ebx, 2
    jne 2f
    # Verify no evacuated var has its address taken (bit 0 of a64_var_flags)
    mov rcx, qword ptr [rip + cg_lstr_evac_cnt]
    lea r8, [rip + cg_lstr_evac_vars]
    mov r9, qword ptr [rip + a64_var_flags]
    xor edx, edx
11: cmp rdx, rcx; jae 2f
    mov eax, dword ptr [r8 + rdx * 4]
    cmp eax, A64_MAX_VARS; jae .Lams_zero
    test byte ptr [r9 + rax], 1; jnz .Lams_zero
    inc edx; jmp 11b
2:  mov r14, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORDS
    .long 0x91404108         # add x8, x8, #0x10000
    .long 0xA9402909         # ldp x9, x10, [x8]
    .long 0xA9BE2BE9         # stp x9, x10, [sp, #-32]!
    .long 0xF9400909         # ldr x9, [x8, #16]
    .long 0xD288000A         # movz x10, #16384 (initial evac thresh)
    .long 0xA9012BE9         # stp x9, x10, [sp, #16]
    WORDS_END
    mov rax, qword ptr [rip + a64_str_active]
    imul rcx, rax, 20
    lea rdx, [rip + a64_evac_stack]
    add rdx, rcx
    cmp ebx, 2
    jne 3f
    mov rax, qword ptr [rip + cg_lstr_evac_cnt]
    mov dword ptr [rdx], eax
    lea r8, [rip + cg_lstr_evac_vars]
    mov eax, dword ptr [r8 + 0];  mov dword ptr [rdx + 4], eax
    mov eax, dword ptr [r8 + 4];  mov dword ptr [rdx + 8], eax
    mov eax, dword ptr [r8 + 8];  mov dword ptr [rdx + 12], eax
    mov eax, dword ptr [r8 + 12]; mov dword ptr [rdx + 16], eax
    jmp 4f
3:  mov dword ptr [rdx], 0
4:  inc qword ptr [rip + a64_str_active]
    mov eax, ebx
.Lams_ret:
    pop r14
    pop rbx
    ret
.Lams_zero:
    xor eax, eax
    jmp .Lams_ret

# Reusing a string address also invalidates the frame's length cache.
a64_rewind_plain_strings:
    mov edi, HELPER_STR_SCOPE
    call a64_helper_direct
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz 1f
    shl edi, 10
    or edi, 0xD10003A9                      # sub x9, x29, #cache_off
    call a64_emit32
    WORD_PAIR 0xA9007D3F, 0xA9017D3F        # stp xzr, xzr, [x9] ; stp xzr, xzr, [x9, #16]
1:  ret

a64_rewind_loop_strings:
    mov rax, qword ptr [rip + a64_str_active]
    test rax, rax; jz a64_rewind_plain_strings
    dec rax
    imul rcx, rax, 20
    lea rdx, [rip + a64_evac_stack]
    add rdx, rcx
    mov ecx, dword ptr [rdx]
    test ecx, ecx
    jz a64_rewind_plain_strings
    # Evacuating rewind: spill cnt (1..4) outer TY_STR vars to [sp..sp+31], call HELPER_STR_EVAC, reload
    push rbx
    push r12
    push r13
    mov r12, rdx                            # &evac_entry
    mov r13d, ecx                           # cnt (1..4)
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    xor ebx, ebx
10: cmp ebx, r13d; jae 11f
    mov edi, dword ptr [r12 + 4 + rbx * 4]
    xor esi, esi
    call a64_load_var                       # x0 = outer str var
    mov edi, ebx; shl edi, 10; or edi, 0xF90003E0 # str x0, [sp, #(j*8)]
    call a64_emit32
    inc ebx; jmp 10b
11: mov edi, 0x910003E0; call a64_emit32    # mov x0, sp (&ptrs)
    mov edi, r13d; shl edi, 5; or edi, 0xD2800001 # movz x1, #cnt
    call a64_emit32
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32 (&mark)
    or qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    mov edi, HELPER_STR_EVAC
    call a64_helper_direct
    xor ebx, ebx
12: cmp ebx, r13d; jae 13f
    mov edi, ebx; shl edi, 10; or edi, 0xF94003E0 # ldr x0, [sp, #(j*8)]
    call a64_emit32
    mov edi, dword ptr [r12 + 4 + rbx * 4]
    xor esi, esi
    call a64_store_var                      # outer str var = updated ptr
    inc ebx; jmp 12b
13: mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz 14f
    shl edi, 10
    or edi, 0xD10003A9                      # sub x9, x29, #cache_off
    call a64_emit32
    WORD_PAIR 0xA9007D3F, 0xA9017D3F        # stp xzr, xzr, [x9] ; stp xzr, xzr, [x9, #16]
14: pop r13
    pop r12
    pop rbx
    ret

# a64_safe_str_set(r12=for_range node) -> sets a64_safe_str_var/a64_safe_idx_var if
# this is `for (const i of 0..s.len())` with immutable i and immutable str s.
# Safe because neither i nor s can change inside the loop, and 0 <= i < s.len() always.
a64_safe_str_set:
    push rbx
    push r13
    mov qword ptr [rip + a64_safe_str_var], 0
    mov qword ptr [rip + a64_safe_idx_var], 0
    cmp qword ptr [rip + cg_str_may_change], 0; jne .Lasss_no
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lasss_no      # inclusive: i+1 can reach len
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT; jnz .Lasss_no # `let i` may be reassigned
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_INT; jne .Lasss_no
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lasss_no
    cmp qword ptr [rbx + NODE_OFF_A], 0; jne .Lasss_no
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_LEN; jne .Lasss_no
    mov r13d, dword ptr [rbx + NODE_OFF_SYM]   # candidate string var id
    cmp r13d, A64_MAX_VARS; jae .Lasss_no
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + r13 * 4]
    and eax, ~VMETA_BYREF
    cmp eax, TY_STR; jne .Lasss_no
    # immutability byte: g_var_meta + VMETA_IMM_OFF + FN_OFF_VMETA + var_id
    mov rbx, qword ptr [rip + a64_cur_fn_idx]
    shl rbx, FN_SHIFT
    add rbx, qword ptr [rip + g_fns]
    mov ebx, dword ptr [rbx + FN_OFF_VMETA]    # base (in var units)
    lea r9, [rbx + VMETA_IMM_OFF]
    add r9, qword ptr [rip + g_var_meta]
    cmp byte ptr [r9 + r13], 0; je .Lasss_no
    # loop var must also be immutable and in a register
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, A64_MAX_VARS; jae .Lasss_no
    cmp byte ptr [r9 + rdx], 0; je .Lasss_no
    mov r10, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [r10 + rdx * 4]
    cmp eax, 0; jl .Lasss_no
    cmp eax, 32; jge .Lasss_no
    inc r13
    mov qword ptr [rip + a64_safe_str_var], r13
    inc rdx
    mov qword ptr [rip + a64_safe_idx_var], rdx
    # Reject if the loop body could mutate the string: any call, method, unsafe
    # block, pointer write, or assignment through a non-index target.
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_safe_str_body_ok
    test eax, eax
    jnz .Lasss_no
    jmp .Lasss_done
.Lasss_no:
    mov qword ptr [rip + a64_safe_str_var], 0
    mov qword ptr [rip + a64_safe_idx_var], 0
.Lasss_done:

    pop r13
    pop rbx
    ret

# a64_safe_str_body_ok(rdi=node_idx) -> eax=1 if body contains any construct that
# could mutate memory or call out (conservative), 0 if purely local arithmetic/indexing.
a64_safe_str_body_ok:
    cmp rdi, -1
    je .Lassb_ok
    push rbx
    mov rbx, rdi
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rbx + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK; je .Lassb_list
    cmp eax, NODE_LET; je .Lassb_a
    cmp eax, NODE_ASSIGN; je .Lassb_assign
    cmp eax, NODE_INDEX_ASSIGN; je .Lassb_bad
    cmp eax, NODE_FIELD_ASSIGN; je .Lassb_bad
    cmp eax, NODE_CALL; je .Lassb_bad
    cmp eax, NODE_METHOD; je .Lassb_bad
    cmp eax, NODE_CALL_IND; je .Lassb_bad
    cmp eax, NODE_IF; je .Lassb_if
    cmp eax, NODE_BINARY; je .Lassb_bin
    cmp eax, NODE_UNARY; je .Lassb_a
    cmp eax, NODE_CAST; je .Lassb_a
    cmp eax, NODE_FIELD; je .Lassb_a
    cmp eax, NODE_IDENT; je .Lassb_ok_pop
    cmp eax, NODE_INT; je .Lassb_ok_pop
    cmp eax, NODE_FLOAT; je .Lassb_ok_pop
    cmp eax, NODE_BOOL; je .Lassb_ok_pop
    cmp eax, NODE_STR; je .Lassb_ok_pop
    cmp eax, NODE_INDEX; je .Lassb_idx
    cmp eax, NODE_EXPR_STMT; je .Lassb_a
    cmp eax, NODE_RETURN; je .Lassb_a
    cmp eax, NODE_BREAK; je .Lassb_ok_pop
    cmp eax, NODE_CONTINUE; je .Lassb_ok_pop
    cmp eax, NODE_LEN; je .Lassb_ok_pop
    jmp .Lassb_bad
.Lassb_ok_pop:
    xor eax, eax
    pop rbx
    ret
.Lassb_ok:
    xor eax, eax
    ret
.Lassb_bad:
    mov eax, 1
    pop rbx
    ret
.Lassb_list:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    mov rax, rbx
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
.Lassb_ret_ok:
    xor eax, eax
    pop rbx
    ret
.Lassb_ret_bad:
    mov eax, 1
    pop rbx
    ret
.Lassb_a:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    jmp .Lassb_ret_ok
.Lassb_assign:
    # assignment to a plain variable is fine (the loop accumulator); reject
    # anything that writes through memory (handled by INDEX/FIELD/INDEX_ASSIGN).
    jmp .Lassb_a
.Lassb_if:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    jmp .Lassb_ret_ok
.Lassb_bin:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    jmp .Lassb_ret_ok
.Lassb_idx:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    call a64_safe_str_body_ok
    test eax, eax; jnz .Lassb_ret_bad
    jmp .Lassb_ret_ok

