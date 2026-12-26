# compiler/backend/targets.s - Target Registry & Dispatch (Pure x86_64 ASM)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT

# target_parse_slice(rdi=ptr, rsi=len) -> rax (TARGET_* or -1)
.global target_parse_slice
target_parse_slice:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi

    lea rdx, [rip + .Lt_x86_64]; call slice_eq_cstr; test eax, eax; jnz .Lret_x64
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_mbr];      call slice_eq_cstr; test eax, eax; jnz .Lret_mbr
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_uefi];     call slice_eq_cstr; test eax, eax; jnz .Lret_uefi
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_uefi_a64]; call slice_eq_cstr; test eax, eax; jnz .Lret_uefi_a64
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_uefi_aa64];call slice_eq_cstr; test eax, eax; jnz .Lret_uefi_a64
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_kernel];   call slice_eq_cstr; test eax, eax; jnz .Lret_kern
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_obj];      call slice_eq_cstr; test eax, eax; jnz .Lret_obj
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_mac_x64];  call slice_eq_cstr; test eax, eax; jnz .Lret_mac_x64
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_mac_arm];  call slice_eq_cstr; test eax, eax; jnz .Lret_mac_arm
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_lin_arm];  call slice_eq_cstr; test eax, eax; jnz .Lret_lin_arm
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_aarch64];  call slice_eq_cstr; test eax, eax; jnz .Lret_lin_arm
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_lin_a32];  call slice_eq_cstr; test eax, eax; jnz .Lret_lin_a32
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_arm32];    call slice_eq_cstr; test eax, eax; jnz .Lret_lin_a32
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_armv7];    call slice_eq_cstr; test eax, eax; jnz .Lret_lin_a32
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_win_x64];  call slice_eq_cstr; test eax, eax; jnz .Lret_win_x64
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_win64];    call slice_eq_cstr; test eax, eax; jnz .Lret_win_x64
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_win_a64];  call slice_eq_cstr; test eax, eax; jnz .Lret_win_a64
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_wina64];   call slice_eq_cstr; test eax, eax; jnz .Lret_win_a64
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_win_a32];  call slice_eq_cstr; test eax, eax; jnz .Lret_win_a32
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_wina32];   call slice_eq_cstr; test eax, eax; jnz .Lret_win_a32
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_win_armnt];call slice_eq_cstr; test eax, eax; jnz .Lret_win_a32
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_lin_x86];  call slice_eq_cstr; test eax, eax; jnz .Lret_lin_x86
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_x86];      call slice_eq_cstr; test eax, eax; jnz .Lret_lin_x86
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_i386];     call slice_eq_cstr; test eax, eax; jnz .Lret_lin_x86
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_win_x86];  call slice_eq_cstr; test eax, eax; jnz .Lret_win_x86
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_win32];    call slice_eq_cstr; test eax, eax; jnz .Lret_win_x86
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_win_i386]; call slice_eq_cstr; test eax, eax; jnz .Lret_win_x86
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_arm];      call slice_eq_cstr; test eax, eax; jnz .Lret_arm
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_pico];     call slice_eq_cstr; test eax, eax; jnz .Lret_arm
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_rv32];     call slice_eq_cstr; test eax, eax; jnz .Lret_rv32
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_rv64];     call slice_eq_cstr; test eax, eax; jnz .Lret_rv64
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_xtensa];   call slice_eq_cstr; test eax, eax; jnz .Lret_xtensa
    mov rdi, rbx; mov rsi, r12; lea rdx, [rip + .Lt_esp32];    call slice_eq_cstr; test eax, eax; jnz .Lret_xtensa

    mov rax, -1
    jmp .Ltp_done
.Lret_x64:    mov eax, TARGET_X86_64;  jmp .Ltp_done
.Lret_mbr:    mov eax, TARGET_MBR;     jmp .Ltp_done
.Lret_uefi:    mov eax, TARGET_UEFI;       jmp .Ltp_done
.Lret_uefi_a64:mov eax, TARGET_UEFI_ARM64; jmp .Ltp_done
.Lret_kern:   mov eax, TARGET_KERNEL;  jmp .Ltp_done
.Lret_arm:    mov eax, TARGET_ARM_CM;  jmp .Ltp_done
.Lret_rv32:   mov eax, TARGET_RISCV32; jmp .Ltp_done
.Lret_rv64:   mov eax, TARGET_RISCV64; jmp .Ltp_done
.Lret_xtensa: mov eax, TARGET_XTENSA;     jmp .Ltp_done
.Lret_obj:    mov eax, TARGET_OBJ;        jmp .Ltp_done
.Lret_mac_x64:mov eax, TARGET_MACOS_X64;  jmp .Ltp_done
.Lret_mac_arm:mov eax, TARGET_MACOS_ARM64;jmp .Ltp_done
.Lret_lin_arm:mov eax, TARGET_LINUX_ARM64;jmp .Ltp_done
.Lret_win_x64:mov eax, TARGET_WINDOWS_X64;jmp .Ltp_done
.Lret_win_a64:mov eax, TARGET_WINDOWS_ARM64;jmp .Ltp_done
.Lret_win_a32:mov eax, TARGET_WINDOWS_ARM32;jmp .Ltp_done
.Lret_lin_x86:mov eax, TARGET_LINUX_X86;  jmp .Ltp_done
.Lret_win_x86:mov eax, TARGET_WINDOWS_X86;jmp .Ltp_done
.Lret_lin_a32:mov eax, TARGET_LINUX_ARM32
.Ltp_done:
    pop r12
    pop rbx
    ret

# target_parse_cstr(rdi=cstr) -> rax (TARGET_* or -1)
.global target_parse_cstr
target_parse_cstr:
    push rbx
    mov rbx, rdi
    call cstr_len
    mov rdi, rbx
    mov rsi, rax
    call target_parse_slice
    pop rbx
    ret

# backend_emit_for_target() -> rax (0 ok, -1 err)
.global backend_emit_for_target
backend_emit_for_target:
    mov rax, qword ptr [rip + g_target]
    cmp eax, TARGET_X86_64
    je .Lbe_x64
    cmp eax, TARGET_MBR
    je .Lbe_mbr
    cmp eax, TARGET_KERNEL
    je .Lbe_obj
    cmp eax, TARGET_OBJ
    je .Lbe_obj
    cmp eax, TARGET_UEFI
    je .Lbe_uefi
    cmp eax, TARGET_UEFI_ARM64
    je .Lbe_uefi_a64
    cmp eax, TARGET_MACOS_X64
    je .Lbe_mac_x64
    cmp eax, TARGET_MACOS_ARM64
    je .Lbe_mac_arm
    cmp eax, TARGET_LINUX_ARM64
    je .Lbe_lin_arm
    cmp eax, TARGET_WINDOWS_X64
    je .Lbe_win_x64
    cmp eax, TARGET_WINDOWS_ARM64
    je .Lbe_win_a64
    cmp eax, TARGET_WINDOWS_ARM32
    je .Lbe_win_a32
    cmp eax, TARGET_LINUX_X86
    je .Lbe_lin_x86
    cmp eax, TARGET_WINDOWS_X86
    je .Lbe_win_x86
    cmp eax, TARGET_LINUX_ARM32
    je .Lbe_lin_a32
    cmp eax, TARGET_ARM_CM
    je .Lbe_arm
    cmp eax, TARGET_RISCV32
    je .Lbe_rv
    cmp eax, TARGET_RISCV64
    je .Lbe_rv64
    cmp eax, TARGET_XTENSA
    je .Lbe_xtensa

    # Kernel or unknown roadmap target
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_target_msg]
    call write_cstr
    mov rax, -1
    ret

.Lbe_x64:
    call x86_64_codegen
    test rax, rax
    jnz .Lbe_err
    call elf64_emit
    ret

.Lbe_mbr:
    call mbr_codegen
    test rax, rax
    jnz .Lbe_err
    call flat_emit_mbr
    ret

.Lbe_obj:
    call x86_64_codegen
    test rax, rax
    jnz .Lbe_err
    call elf64_obj_emit
    ret

.Lbe_uefi:
    call x86_64_codegen
    test rax, rax
    jnz .Lbe_err
    call pe32plus_emit
    ret

.Lbe_uefi_a64:
    call arm64_codegen
    test rax, rax
    jnz .Lbe_err
    call pe32plus_emit
    ret

.Lbe_mac_x64:
    call x86_64_codegen
    test rax, rax
    jnz .Lbe_err
    xor edi, edi
    call macho64_emit
    ret

.Lbe_mac_arm:
    call arm64_codegen
    test rax, rax
    jnz .Lbe_err
    mov edi, 1
    call macho64_emit
    ret

.Lbe_lin_arm:
    call arm64_codegen
    test rax, rax
    jnz .Lbe_err
    call elf64_emit
    ret

.Lbe_win_x64:
    call x86_64_codegen
    test rax, rax
    jnz .Lbe_err
    call pe32plus_win64_emit
    ret

.Lbe_win_a64:
    call arm64_codegen
    test rax, rax
    jnz .Lbe_err
    call pe32plus_win64_emit
    ret

.Lbe_win_a32:
    call win_arm32_codegen
    test rax, rax
    jnz .Lbe_err
    call pe32_win32_emit
    ret

.Lbe_lin_x86:
    call x86_32_codegen
    test rax, rax
    jnz .Lbe_err
    call elf32_emit
    ret

.Lbe_win_x86:
    call x86_32_codegen
    test rax, rax
    jnz .Lbe_err
    call pe32_win32_emit
    ret

.Lbe_lin_a32:
    call arm32_codegen
    test rax, rax
    jnz .Lbe_err
    call elf32_emit
    ret

.Lbe_rv64:
    call riscv64_codegen
    test rax, rax
    jnz .Lbe_err
    call elf64_emit
    ret

.Lbe_arm:
    call cortex_m_codegen
    test rax, rax
    jnz .Lbe_err
    call uf2_emit
    ret

.Lbe_rv:
    call riscv32_codegen
    test rax, rax
    jnz .Lbe_err
    call elf32_emit
    ret

.Lbe_xtensa:
    call xtensa_target_report_status
    mov rax, -1
    ret

.Lbe_err:
    mov rax, -1
    ret

# backend_check_word(rdi=NODE_INT) -> eax=1 for values that fit in one
# 32-bit backend word. A bit pattern may be sign or zero extended, but
# high bits carrying additional information must never be silently lost.
.global backend_check_word
backend_check_word:
    mov rax, qword ptr [rdi + NODE_OFF_A]
    mov edx, eax
    cmp rax, rdx; je .Lword_ok
    cmp dword ptr [rdi + NODE_OFF_TYPE], TY_U64; je .Lword_bad
    movsxd rdx, eax
    cmp rax, rdx; jne .Lword_bad
.Lword_ok:
    mov eax, 1
    ret
.Lword_bad:
    xor eax, eax
    ret

# backend_unsupported_expr(rdi=expression node). Report only the first
# unsupported operation so dependent expressions do not drown out its location.
.global backend_unsupported_expr
backend_unsupported_expr:
    cmp qword ptr [rip + g_err_count], 0
    jne .Lbad_call_done
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
    mov eax, dword ptr [rip + g_target]
    lea rcx, [rip + .Lt_lin_x86]
    cmp eax, TARGET_LINUX_X86
    je .Lbad_call_report
    lea rcx, [rip + .Lt_win_x86]
    cmp eax, TARGET_WINDOWS_X86
    je .Lbad_call_report
    lea rcx, [rip + .Lt_lin_a32]
    cmp eax, TARGET_LINUX_ARM32
    je .Lbad_call_report
    lea rcx, [rip + .Lt_win_a32]
    cmp eax, TARGET_WINDOWS_ARM32
    je .Lbad_call_report
    lea rcx, [rip + .Lt_rv32]
    cmp eax, TARGET_RISCV32
    je .Lbad_call_report
    lea rcx, [rip + .Lt_rv64]
.Lbad_call_report:
    lea rsi, [rip + .Lbad_call_code]
    lea rdx, [rip + .Lbad_call_title]
    lea r8, [rip + .Lbad_call_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Lbad_call_done:
    ret

SEC_RODATA
.Lbad_call_code:  .asciz "E0501"
.Lbad_call_title: .asciz "expression is unavailable on the selected target"
.Lbad_call_help:  .asciz "use a supported operation or value width, or build for x86_64 or linux-arm64"
.Lt_x86_64: .asciz "x86_64"
.Lt_mbr:    .asciz "mbr"
.Lt_uefi:     .asciz "uefi"
.Lt_uefi_a64: .asciz "uefi-arm64"
.Lt_uefi_aa64:.asciz "uefi-aarch64"
.Lt_kernel: .asciz "linux-kernel"
.Lt_obj:    .asciz "obj"
.Lt_mac_x64:.asciz "macos-x86_64"
.Lt_mac_arm:.asciz "macos-arm64"
.Lt_lin_arm:.asciz "linux-arm64"
.Lt_aarch64:.asciz "aarch64"
.Lt_lin_a32:.asciz "linux-arm32"
.Lt_arm32:  .asciz "arm32"
.Lt_armv7:  .asciz "armv7"
.Lt_win_x64:.asciz "windows-x86_64"
.Lt_win64:  .asciz "win64"
.Lt_win_a64:.asciz "windows-arm64"
.Lt_wina64: .asciz "win-arm64"
.Lt_win_a32:.asciz "windows-arm32"
.Lt_wina32: .asciz "win-arm32"
.Lt_win_armnt:.asciz "windows-armnt"
.Lt_lin_x86:.asciz "linux-x86"
.Lt_x86:    .asciz "x86"
.Lt_i386:   .asciz "i386"
.Lt_win_x86:.asciz "windows-x86"
.Lt_win32:  .asciz "win32"
.Lt_win_i386:.asciz "windows-i386"
.Lt_arm:    .asciz "arm-cortex-m"
.Lt_pico:   .asciz "pico"
.Lt_rv32:   .asciz "riscv32"
.Lt_rv64:   .asciz "riscv64"
.Lt_xtensa: .asciz "xtensa"
.Lt_esp32:  .asciz "esp32"

.Lerr_target_msg:
    .asciz "error[E0501]: target backend not yet enabled in v0.1\n  caused by: linux-kernel freestanding relocatable ELF emitter is scheduled for v0.2\n  help / what you can do: use '--target x86_64' (Linux ELF64) or '--target mbr' (512-byte 16-bit boot sector)\n"
