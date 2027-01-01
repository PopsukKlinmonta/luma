# compiler/backend/arm64/modules/driver_fn.inc — arm64_codegen driver & function emitter
a64_ensure_bufs:
    cmp qword ptr [rip + a64_var_off], 0
    jne 1f
    mov rdi, (A64_MAX_VARS * 4) * 6 + (A64_MAX_VARS * 2) + (A64_MAX_JUMPS * 4) * 4 + (A64_MAX_TRAPS * 24) + (8192 * 8) + ((FN_BUF_CAP / FN_SIZE) * 5)
    call sys_mmap_anon
    mov qword ptr [rip + a64_var_off], rax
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
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    # The compiler can emit several images in the same process. A helper
    # offset is valid only for the image that emitted it.
    lea rdi, [rip + g_helper_offs]
    xor eax, eax
    mov ecx, 128
    rep stosq
    call cg_detect_prog_mt
    mov qword ptr [rip + a64_loop_depth], 0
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

    mov edi, STDERR_FD
    lea rsi, [rip + .La64_no_main]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .La64_ret

.La64_has_main:
    mov r12, rax

    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .La64_uefi_entry

    # If os.argc/arg/env is used (on POSIX), reserve [bss+0x60000..0x61000) and capture argc/argv/envp
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .La64_skip_os_save
    cmp qword ptr [rip + g_os_used], 0
    je .La64_skip_os_save
    mov qword ptr [rip + g_bss_size], 0x61000
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, ebx; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .La64_os_save_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je .La64_os_save_fbsd
    # Linux ARM64 _start stack: [sp]=argc, sp+8=argv, argv+argc*8+8=envp
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp]
    mov edi, 0xF9000109; call a64_emit32    # str x9, [x8, #0]
    mov edi, 0x910023EA; call a64_emit32    # add x10, sp, #8
    mov edi, 0xF900050A; call a64_emit32    # str x10, [x8, #8]
    mov edi, 0x8B090D4B; call a64_emit32    # add x11, x10, x9, lsl #3
    mov edi, 0x9100216B; call a64_emit32    # add x11, x11, #8
    mov edi, 0xF900090B; call a64_emit32    # str x11, [x8, #16]
    jmp .La64_skip_os_save
.La64_os_save_fbsd:
    # FreeBSD ARM64 _start passes x0 = ap (&argc); argv = x0+8; envp = argv+argc*8+8
    mov edi, 0xF9400009; call a64_emit32    # ldr x9, [x0]
    mov edi, 0xF9000109; call a64_emit32    # str x9, [x8, #0]
    mov edi, 0x9100200A; call a64_emit32    # add x10, x0, #8
    mov edi, 0xF900050A; call a64_emit32    # str x10, [x8, #8]
    mov edi, 0x8B090D4B; call a64_emit32    # add x11, x10, x9, lsl #3
    mov edi, 0x9100216B; call a64_emit32    # add x11, x11, #8
    mov edi, 0xF900090B; call a64_emit32    # str x11, [x8, #16]
    jmp .La64_skip_os_save
.La64_os_save_mac:
    # macOS ARM64 LC_MAIN passes x0=argc, x1=argv, x2=envp
    mov edi, 0xF9000100; call a64_emit32    # str x0, [x8, #0]
    mov edi, 0xF9000501; call a64_emit32    # str x1, [x8, #8]
    mov edi, 0xF9000902; call a64_emit32    # str x2, [x8, #16]
.La64_skip_os_save:

    # _start: bl main -> exit(0 or x0)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x94000000                     # bl main
    call a64_emit32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, r12d
    xor ecx, ecx
    call patch_add

    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    jne 1f
    mov edi, 0xD2800000                     # movz x0, #0
    call a64_emit32
1:  cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .La64_win_exit
    mov edi, 93                             # Linux SYS_exit_group / SYS_exit
    mov esi, 1                              # macOS SYS_exit
    call a64_emit_syscall
    jmp .La64_emit_fns
.La64_win_exit:
    mov edi, WIN_IAT_EXIT_PROCESS
    call a64_emit_win_call
    jmp .La64_emit_fns

.La64_uefi_entry:
    # UEFI AArch64 entry: EFI_STATUS efi_main(x0=ImageHandle, x1=SystemTable)
    # Save AAPCS64 callee-saved registers (x19..x30 = 96B, 16-byte aligned)
    mov edi, 0xA9BA7BFD; call a64_emit32    # stp x29, x30, [sp, #-96]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xA90573FB; call a64_emit32    # stp x27, x28, [sp, #80]
    mov edi, 0x910003FD; call a64_emit32    # mov x29, sp

    # Store ImageHandle, SystemTable, SystemTable->ConOut ([x1, #0x40]), and saved sp into .data
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9000100; call a64_emit32    # str x0, [x8, #0]   (UEFI_DATA_IMGH)
    mov edi, 0xF9000501; call a64_emit32    # str x1, [x8, #8]   (UEFI_DATA_SYSTAB)
    mov edi, 0xF9402029; call a64_emit32    # ldr x9, [x1, #64]  (SystemTable->ConOut)
    mov edi, 0xF9000909; call a64_emit32    # str x9, [x8, #16]  (UEFI_DATA_CONOUT)
    mov edi, 0x910003EA; call a64_emit32    # mov x10, sp
    mov edi, 0xF9000D0A; call a64_emit32    # str x10, [x8, #24] (UEFI_DATA_RSP)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x94000000; call a64_emit32    # bl main
    mov edi, ebx; mov esi, PATCH_CALL_FN; mov edx, r12d; xor ecx, ecx; call patch_add

    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_VOID
    jne 2f
    mov edi, 0xD2800000; call a64_emit32    # movz x0, #0 (EFI_SUCCESS)
2:  call a64_emit_uefi_epilogue

.La64_emit_fns:
    # Transitive Dead Function Elimination (DCE) starting from main (r12) + any @test fns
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
    mov edi, ecx
    call a64_patch_b26
    jmp .La64_p_next
.La64_p_fn_adr:
    mov rax, rsi
    sub rax, rcx
    mov edi, eax; and edi, 3; shl edi, 29
    mov esi, eax; sar esi, 2; and esi, 0x7FFFF; shl esi, 5
    or edi, esi
    mov eax, dword ptr [r14 + rcx]
    and eax, 0x9F00001F
    or eax, edi
    mov dword ptr [r14 + rcx], eax
    jmp .La64_p_next

.La64_p_helper:
    # Offset zero is the program entry, never a runtime helper.
    cmp r8d, 128
    jae .La64_p_missing
    lea r9, [rip + g_helper_offs]
    mov rsi, qword ptr [r9 + r8 * 8]
    test rsi, rsi
    jz .La64_p_missing
    cmp rsi, qword ptr [rip + g_code_len]
    jae .La64_p_missing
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
    mov eax, dword ptr [r14 + rcx]
    and eax, 0x9F000000
    cmp eax, 0x90000000
    jne .La64_p_rodata_adr
    # Patch `adrp xd, page_delta; add xd, xd, #lo12` (±4 GiB range!)
    xor r9d, r9d                            # Windows/UEFI PE32+: .text RVA 0x1000 (0 mod 4 KiB)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 1f
    mov r9d, 0x280
    cmp qword ptr [rip + g_bss_size], 0
    je 2f
    mov r9d, 0x2C0
    jmp 2f
1:  cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 11f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 2f
11: mov r9d, 120
    cmp qword ptr [rip + g_bss_size], 0
    je 2f
    mov r9d, 176
2:  lea rax, [r15 + r8]                     # code_len + ro_off
    add rax, r9                             # target_off = code_off + code_len + ro_off
    mov r10, rax
    and r10d, 0xFFF                         # page_lo12
    shr rax, 12
    lea r11, [rcx + r9]                     # pc_off = code_off + insn_off
    shr r11, 12
    sub rax, r11                            # page_delta
    mov edi, eax
    and edi, 3
    shl edi, 29                             # immlo
    mov esi, eax
    sar esi, 2
    and esi, 0x7FFFF
    shl esi, 5                              # immhi
    or edi, esi
    lea r11, [r14 + rcx]
    mov eax, dword ptr [r11]
    and eax, 0x9F00001F                     # preserve adrp op + rd
    or eax, edi
    mov dword ptr [r11], eax
    shl r10d, 10                            # imm12 << 10
    mov eax, dword ptr [r11 + 4]
    and eax, 0xFFC003FF                     # preserve add xd, xd, #...
    or eax, r10d
    mov dword ptr [r11 + 4], eax
    jmp .La64_p_next
.La64_p_rodata_adr:
    # Patch `adr xd, delta` where delta = (code_len + ro_off) - insn_off
    lea rax, [r15 + r8]
    sub rax, rcx                            # delta
    mov edi, eax
    and edi, 3
    shl edi, 29                             # immlo
    mov esi, eax
    sar esi, 2
    and esi, 0x7FFFF
    shl esi, 5                              # immhi
    or edi, esi
    mov eax, dword ptr [r14 + rcx]
    and eax, 0x9F00001F                     # preserve op + rd
    or eax, edi
    mov dword ptr [r14 + rcx], eax
    jmp .La64_p_next

.La64_p_missing:
    lea rsi, [rip + .La64_helper_err]
    jmp .La64_p_error
.La64_p_extern:
    lea rsi, [rip + .La64_ext_err]
.La64_p_error:
    mov edi, STDERR_FD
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
    add rax, 0x1000                         # data_rva
    mov r9, qword ptr [rip + g_bss_size]
    add r9, 64 + 0xFFF
    and r9, -0x1000
    cmp r9, 0x1000
    jae 1f
    mov r9d, 0x1000
1:  add rax, r9                             # idata_rva
    lea r9, [rcx + 0x1000]                  # pc_rva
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
    lea rax, [r15 + 176]
    add rax, qword ptr [rip + g_rodata_len]
    mov edx, 4096
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne 1f
    mov edx, LINUX_ARM64_ELF_ALIGN
1:  lea rax, [rax + rdx - 1]
    neg rdx
    and rax, rdx
    add rax, 0x400000                       # bss_va
    lea r9, [rcx + 0x400000 + 176]          # pc_va
    jmp .La64_pb_enc
.La64_pb_uefi:
    # UEFI ARM64 PE32+: .text at RVA 0x1000, .data at RVA 0x1000 + align_up_4k(code+ro)
    mov rax, r15
    add rax, qword ptr [rip + g_rodata_len]
    add rax, 0xFFF
    and rax, -0x1000
    add rax, 0x1000                         # data_rva
    lea r9, [rcx + 0x1000]                  # pc_rva
    jmp .La64_pb_enc
.La64_pb_mac:
    # macOS ARM64 Mach-O (__DATA -> code at 0x1000002C0, bss at 0x100000000 + align_up_16k(0x2C0+code+ro))
    lea rax, [r15 + 0x2C0]
    add rax, qword ptr [rip + g_rodata_len]
    add rax, 0x3FFF
    and rax, -0x4000
    mov r9, 0x100000000
    add rax, r9                             # bss_va
    lea r9, [r9 + rcx + 0x2C0]              # pc_va
.La64_pb_enc:
    shr rax, 12
    shr r9, 12
    sub rax, r9                             # page_delta (in 4 KiB pages)
    mov edi, eax
    and edi, 3
    shl edi, 29                             # immlo
    mov esi, eax
    sar esi, 2
    and esi, 0x7FFFF
    shl esi, 5                              # immhi
    or edi, esi
    mov eax, dword ptr [r14 + rcx]
    and eax, 0x9F00001F
    or eax, edi
    mov dword ptr [r14 + rcx], eax
    jmp .La64_p_next

.La64_p_next:
    inc r12
    jmp .La64_ploop

.La64_ok:
    xor eax, eax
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
    xor esi, esi
    call a64_emit_bl_helper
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
    mov edi, 0xD65F03C0; call a64_emit32    # zero-frame leaf ret
    ret
10: push rbx
    mov rax, qword ptr [rip + a64_save_bytes]
    test eax, eax
    jnz 11f
    mov edi, 0x910003BF; call a64_emit32    # mov sp, x29
    jmp 12f
11: shl eax, 10
    or eax, 0xD10003BF                      # sub sp, x29, #save_bytes
    mov edi, eax
    call a64_emit32
12: # Pop callee-saved d8..d31 pairs in reverse (p = 11..0)
    mov ebx, 11
13: cmp ebx, 0
    jl 14f
    mov rax, qword ptr [rip + a64_used_fp_mask]
    mov ecx, ebx; shl ecx, 1
    shr rax, cl
    test eax, 3
    jz 131f
    lea edx, [ecx + 8]                      # dA = 8 + 2*p
    lea edi, [edx + 1]                      # dB = dA + 1
    shl edi, 10
    or edi, edx
    or edi, 0x6CC103E0                      # ldp dA, dB, [sp], #16
    call a64_emit32
131:dec ebx
    jmp 13b
14: # Pop callee-saved x19..x28 pairs in reverse (p = 4..0)
    mov ebx, 4
15: cmp ebx, 0
    jl 16f
    mov rax, qword ptr [rip + a64_used_int_mask]
    mov ecx, ebx; shl ecx, 1
    shr rax, cl
    test eax, 3
    jz 151f
    lea edx, [ecx + 19]                     # xA = 19 + 2*p
    lea edi, [edx + 1]                      # xB = xA + 1
    shl edi, 10
    or edi, edx
    or edi, 0xA8C103E0                      # ldp xA, xB, [sp], #16
    call a64_emit32
151:dec ebx
    jmp 15b
16: mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop rbx
    ret

# a64_compute_reach(rdi=main_idx): transitive Dead Function Elimination from main (+ @test fns)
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
    # Seed main_idx
    cmp rdi, rcx; jae 4f
    mov byte ptr [r8 + rdi], 1
    mov r9, qword ptr [rip + a64_dce_stack]
    mov dword ptr [r9], edi
    mov r14d, 1
4:  # Also seed any @test function
    xor ebx, ebx
5:  cmp rbx, rcx; jae 7f
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_TEST
    jz 6f
    cmp byte ptr [r8 + rbx], 0; jne 6f
    mov byte ptr [r8 + rbx], 1
    mov r9, qword ptr [rip + a64_dce_stack]
    mov dword ptr [r9 + r14 * 4], ebx
    inc r14
6:  inc rbx; jmp 5b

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
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]   # fn body node
    call a64_dce_walk
    jmp 7b
9:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_dce_mark(edi=fn_idx): mark fn reachable & push onto worklist (uses r14 as stack count)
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
11: call a64_dce_mark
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
# x0..x2. Cache a pointer and length in this invocation's own frame.
a64_emit_str_length:
    # When stdlib_ext is active, HELPER_STR_LEN already has a 4-slot L1 BSS cache;
    # bypass the 1-slot frame cache to avoid thrashing on multi-string expressions (e.g. path).
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jc .La64_len_slow
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz .La64_len_slow
    push rbx
    shl edi, 10
    or edi, 0xD10003A3                      # sub x3, x29, #cache_off
    call a64_emit32
    mov edi, 0xF9400061; call a64_emit32    # ldr x1, [x3]
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
    mov edi, 0x54000061; call a64_emit32    # b.ne miss
    mov edi, 0xF9400460; call a64_emit32    # ldr x0, [x3, #8]
    mov edi, 0x14000004; call a64_emit32    # b done
    mov edi, 0xF9000060; call a64_emit32    # miss: str x0, [x3]
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF9000460; call a64_emit32    # str x0, [x3, #8]
    pop rbx
    ret
.La64_len_slow:
    mov edi, HELPER_STR_LEN
    xor esi, esi
    jmp a64_emit_bl_helper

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
    mov rdi, r12
    call a64_analyze_fn

    cmp qword ptr [rip + a64_has_frame], 0
    je .Laf_params                          # true zero-frame leaf: 0 prologue instructions!

    # Prologue: stp x29, x30, [sp, #-16]!; mov x29, sp
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0x910003FD; call a64_emit32

    # Save used callee-saved x19..x28 pairs (p = 0..4)
    xor ebx, ebx
.Laf_save_int:
    cmp ebx, 5
    jae .Laf_save_fp_init
    mov rax, qword ptr [rip + a64_used_int_mask]
    mov ecx, ebx; shl ecx, 1
    shr rax, cl
    test eax, 3
    jz 1f
    lea edx, [ecx + 19]
    lea edi, [edx + 1]
    shl edi, 10
    or edi, edx
    or edi, 0xA9BF03E0                      # stp xA, xB, [sp, #-16]!
    call a64_emit32
1:  inc ebx
    jmp .Laf_save_int

.Laf_save_fp_init:
    # Save used callee-saved d8..d31 pairs (p = 0..11)
    xor ebx, ebx
.Laf_save_fp:
    cmp ebx, 12
    jae .Laf_sub_frame
    mov rax, qword ptr [rip + a64_used_fp_mask]
    mov ecx, ebx; shl ecx, 1
    shr rax, cl
    test eax, 3
    jz 2f
    lea edx, [ecx + 8]
    lea edi, [edx + 1]
    shl edi, 10
    or edi, edx
    or edi, 0x6DBF03E0                      # stp dA, dB, [sp, #-16]!
    call a64_emit32
2:  inc ebx
    jmp .Laf_save_fp

.Laf_sub_frame:
    mov r9, qword ptr [rip + a64_frame_sz]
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
    mov edi, 0xF140053F; call a64_emit32    # cmp x9, #4096
    mov edi, 9; call a64_emit_bcond_ph; mov r15, rax # b.ls final
    mov edi, 0xD14007FF; call a64_emit32    # sub sp, sp, #4096
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp]
    mov edi, 0xD1400529; call a64_emit32    # sub x9, x9, #4096
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB2963FF; call a64_emit32    # sub sp, sp, x9
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp]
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
    mov edi, 0xA9007D3F; call a64_emit32    # stp xzr, xzr, [x9]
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
    mov edi, 0xF900013F; call a64_emit32    # str xzr, [x9, #0]
    mov edi, 0xF900053F; call a64_emit32    # str xzr, [x9, #8]
    mov edi, 0xF900093F; call a64_emit32    # str xzr, [x9, #16]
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
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    mov edi, 0xA9402909; call a64_emit32    # ldp x9, x10, [x8]
    mov edi, 0xA9BE2BE9; call a64_emit32    # stp x9, x10, [sp, #-32]!
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16]
    mov edi, 0xD288000A; call a64_emit32    # movz x10, #16384
    mov edi, 0xA9012BE9; call a64_emit32    # stp x9, x10, [sp, #16]
    mov rax, qword ptr [rip + a64_str_active]
    imul rcx, rax, 20
    lea rdx, [rip + a64_evac_stack]
    mov dword ptr [rdx + rcx], 0
    inc qword ptr [rip + a64_str_active]
.Laf_no_fn_str:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call a64_emit_block

    # Implicit return 0
    cmp dword ptr [r12 + FN_OFF_RET_TYPE], TY_F64
    jne 1f
    mov edi, 0x2F00E400; call a64_emit32    # movi d0, #0
    jmp 2f
1:  mov edi, 0xD2800000; call a64_emit32    # movz x0, #0
2:  call a64_emit_epilogue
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
# A jump to an enclosing catch could bypass the stack adjustment.
# Only non-leaf functions save LR and keep locals out of caller registers.
a64_mark_loop_strings:
    push rbx
    push r14
    xor eax, eax
    cmp qword ptr [rip + a64_inl_depth], 0; jne .Lams_ret
    cmp qword ptr [rip + a64_try_frame], 0; jne .Lams_ret
    cmp qword ptr [rip + a64_fn_is_leaf], 0; jne .Lams_ret
    cmp qword ptr [rip + a64_str_active], 16; jae .Lams_ret
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64; jne .Lams_ret
1:  mov rdi, r12
    mov rsi, qword ptr [rip + a64_cur_fn_idx]
    mov rdx, qword ptr [rip + a64_cur_vmeta]
    call cg_check_str_loop
    test eax, eax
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
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    mov edi, 0xA9402909; call a64_emit32    # ldp x9, x10, [x8]
    mov edi, 0xA9BE2BE9; call a64_emit32    # stp x9, x10, [sp, #-32]!
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16]
    mov edi, 0xD288000A; call a64_emit32    # movz x10, #16384 (initial evac thresh)
    mov edi, 0xA9012BE9; call a64_emit32    # stp x9, x10, [sp, #16]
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
    mov esi, HBIT2_STR_SCOPE
    call a64_emit_bl_helper2
    mov edi, dword ptr [rip + a64_str_cache_off]
    test edi, edi
    jz 1f
    shl edi, 10
    or edi, 0xD10003A9                      # sub x9, x29, #cache_off
    call a64_emit32
    mov edi, 0xA9007D3F; call a64_emit32    # stp xzr, xzr, [x9]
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
    bts qword ptr [rip + g_used_helpers2], STR_EVAC_BIT
    or qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    mov edi, HELPER_STR_EVAC
    xor esi, esi
    call a64_emit_bl_helper2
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
    mov edi, 0xA9007D3F; call a64_emit32    # stp xzr, xzr, [x9]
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

