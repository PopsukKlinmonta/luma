# compiler/backend/targets.s - Target Registry & Dispatch (Pure x86_64 ASM)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

# Each host compiles one function for one target at a time. Share the
# offset table and cover every variable ID the frontend can allocate.
SEC_BSS
.p2align 3
.global backend_var_off
backend_var_off: .space 65536 * 4
.global backend_defer_frame
backend_defer_frame: .quad 0

SEC_TEXT

# Emit a guarded block (rdi=node index, rsi=loop depth, rdx=try frame,
# rcx=backend block emitter). Its normal cleanup follows it in the AST.
# Frames live on the compiler stack, with no runtime registration cost.
.global backend_emit_defer_scope
backend_emit_defer_scope:
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rax, dword ptr [rax + NODE_OFF_NEXT]
    push rcx
    push rdx
    push rsi
    push rax
    push qword ptr [rip + backend_defer_frame]
    mov qword ptr [rip + backend_defer_frame], rsp
    call rcx
    pop qword ptr [rip + backend_defer_frame]
    add rsp, 32
    ret

# Emit cleanups on a nonlocal exit, innermost first. edi=DEFER_EXIT_*,
# rsi=current loop depth or try frame when leaving only that region.
.global backend_emit_deferred
backend_emit_deferred:
    cmp qword ptr [rip + backend_defer_frame], 0
    je .Lde_ret
    push rbx
    push r12
    push r13
    push r15
    mov rbx, qword ptr [rip + backend_defer_frame]
    push rbx
    mov qword ptr [rip + backend_defer_frame], 0
    mov r12d, edi
    mov r13, rsi
.Lde_loop:
    test r12d, r12d
    jz 1f
    cmp qword ptr [rbx + r12], r13
    jne .Lde_done
1:  mov rdi, qword ptr [rbx + 8]
    call qword ptr [rbx + 32]
    mov rbx, qword ptr [rbx]
    test rbx, rbx
    jnz .Lde_loop
.Lde_done:
    pop qword ptr [rip + backend_defer_frame]
    pop r15
    pop r13
    pop r12
    pop rbx
.Lde_ret:
    ret

# target_parse_slice(rdi=ptr, rsi=len) -> rax (TARGET_* or -1)
.global target_parse_slice
target_parse_slice:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rip + target_names]
1:  mov rdi, rbx
    mov rsi, r12
    lea rdx, [r13 + 1]
    call slice_eq_cstr
    test eax, eax
    jnz 3f
2:  inc r13                                 # to the next name
    cmp byte ptr [r13], 0
    jne 2b
    inc r13
    cmp byte ptr [r13], 0xFF
    jne 1b
3:  movsx rax, byte ptr [r13]
    pop r13
    pop r12
    pop rbx
    ret

# target_name(edi=TARGET_*) -> rcx = its name
.global target_name
target_name:
    lea rcx, [rip + target_names]
1:  cmp byte ptr [rcx], dil
    je 3f
2:  inc rcx
    cmp byte ptr [rcx], 0
    jne 2b
    inc rcx
    jmp 1b
3:  inc rcx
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

# target_is_windows() -> eax (1 for Windows executable targets)
.global target_is_windows
target_is_windows:
    mov rax, qword ptr [rip + g_target]
    cmp eax, TARGET_WINDOWS_X64; je 1f
    cmp eax, TARGET_WINDOWS_X86; je 1f
    cmp eax, TARGET_WINDOWS_ARM64; je 1f
    cmp eax, TARGET_WINDOWS_ARM32; je 1f
    xor eax, eax
    ret
1:  mov eax, 1
    ret

# backend_emit_for_target() -> rax (0 ok, -1 err)
.global backend_emit_for_target
backend_emit_for_target:
    mov rax, qword ptr [rip + g_target]
    cmp eax, TARGET_X86_64
    je .Lbe_x64
    cmp eax, TARGET_MBR
    je .Lbe_mbr
    cmp eax, TARGET_ESP32S3_C
    je kernel_c_emit
    cmp eax, TARGET_KERNEL_C
    je kernel_c_emit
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
    cmp eax, TARGET_FREEBSD_X64
    je .Lbe_x64
    cmp eax, TARGET_FREEBSD_ARM64
    je .Lbe_lin_arm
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

    # Unhandled target ID (internal compiler error)
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_target_msg]
    call write_cstr
    mov edi, STDERR_FD
    mov rsi, qword ptr [rip + g_target]
    call write_u64
    mov edi, STDERR_FD
    lea rsi, [rip + .Lerr_target_nl]
    call write_cstr
    mov rax, -1
    ret

.Lbe_x64:
    call x86_64_codegen
    test rax, rax
    jnz .Lbe_err
    call arena_release_after_codegen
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
    call arena_release_after_codegen
    xor edi, edi
    call macho64_emit
    ret

.Lbe_mac_arm:
    call arm64_codegen
    test rax, rax
    jnz .Lbe_err
    call arena_release_after_codegen
    mov edi, 1
    call macho64_emit
    ret

.Lbe_lin_arm:
    call arm64_codegen
    test rax, rax
    jnz .Lbe_err
    call arena_release_after_codegen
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

# backend_too_many_jumps(): does not return
.global backend_too_many_jumps
backend_too_many_jumps:
    lea rsi, [rip + .Lbad_jumps]
    call fatal_error

# backend_unsupported_expr(rdi=expression node). Report only the first
# unsupported operation so dependent expressions do not drown out its location.
.global backend_unsupported_expr
backend_unsupported_expr:
    cmp qword ptr [rip + g_err_count], 0
    jne .Lbad_call_done
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
    push rdi
    mov edi, dword ptr [rip + g_target]
    call target_name
    pop rdi
    lea rsi, [rip + .Lbad_call_code]
    lea rdx, [rip + .Lbad_call_title]
    lea r8, [rip + .Lbad_call_help]
    call diag_report
.Lbad_call_done:
    ret

SEC_RODATA
.Lbad_jumps: .asciz "error: a function has more than 65,536 break or continue statements\n  help / what you can do: split the function into smaller ones\n"
.Lbad_call_code:  .asciz "E0501"
.Lbad_call_title: .asciz "expression is unavailable on the selected target"
.Lbad_call_help:  .asciz "use a supported operation or value width, or build for x86_64 or linux-arm64"

# The targets by number. The first name of a target is the one shown in messages.
target_names:
    .byte TARGET_X86_64; .asciz "x86_64"
    .byte TARGET_X86_64; .asciz "linux-x86_64"
    .byte TARGET_MBR; .asciz "mbr"
    .byte TARGET_UEFI; .asciz "uefi"
    .byte TARGET_UEFI_ARM64; .asciz "uefi-arm64"
    .byte TARGET_UEFI_ARM64; .asciz "uefi-aarch64"
    .byte TARGET_ESP32S3_C; .asciz "esp32s3-c"
    .byte TARGET_KERNEL_C; .asciz "linux-kernel-c"
    .byte TARGET_KERNEL; .asciz "linux-kernel"
    .byte TARGET_OBJ; .asciz "obj"
    .byte TARGET_MACOS_X64; .asciz "macos-x86_64"
    .byte TARGET_MACOS_ARM64; .asciz "macos-arm64"
    .byte TARGET_FREEBSD_X64; .asciz "freebsd-x86_64"
    .byte TARGET_FREEBSD_X64; .asciz "freebsd-x64"
    .byte TARGET_FREEBSD_X64; .asciz "freebsd"
    .byte TARGET_FREEBSD_ARM64; .asciz "freebsd-arm64"
    .byte TARGET_FREEBSD_ARM64; .asciz "freebsd-aarch64"
    .byte TARGET_LINUX_ARM64; .asciz "linux-arm64"
    .byte TARGET_LINUX_ARM64; .asciz "aarch64"
    .byte TARGET_LINUX_ARM32; .asciz "linux-arm32"
    .byte TARGET_LINUX_ARM32; .asciz "arm32"
    .byte TARGET_LINUX_ARM32; .asciz "armv7"
    .byte TARGET_WINDOWS_X64; .asciz "windows-x86_64"
    .byte TARGET_WINDOWS_X64; .asciz "win64"
    .byte TARGET_WINDOWS_ARM64; .asciz "windows-arm64"
    .byte TARGET_WINDOWS_ARM64; .asciz "win-arm64"
    .byte TARGET_WINDOWS_ARM32; .asciz "windows-arm32"
    .byte TARGET_WINDOWS_ARM32; .asciz "win-arm32"
    .byte TARGET_WINDOWS_ARM32; .asciz "windows-armnt"
    .byte TARGET_LINUX_X86; .asciz "linux-x86"
    .byte TARGET_LINUX_X86; .asciz "x86"
    .byte TARGET_LINUX_X86; .asciz "i386"
    .byte TARGET_WINDOWS_X86; .asciz "windows-x86"
    .byte TARGET_WINDOWS_X86; .asciz "win32"
    .byte TARGET_WINDOWS_X86; .asciz "windows-i386"
    .byte TARGET_ARM_CM; .asciz "arm-cortex-m"
    .byte TARGET_ARM_CM; .asciz "pico"
    .byte TARGET_RISCV32; .asciz "riscv32"
    .byte TARGET_RISCV64; .asciz "riscv64"
    .byte TARGET_XTENSA; .asciz "xtensa"
    .byte TARGET_XTENSA; .asciz "esp32"
    .byte 0xFF

.Lerr_target_msg:
    .asciz "internal error: unhandled target ID "
.Lerr_target_nl:
    .asciz "\n"
