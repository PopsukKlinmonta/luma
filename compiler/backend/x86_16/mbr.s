# compiler/backend/x86_16/mbr.s - 16-Bit Real Mode MBR Code Generator (0x7C00)
# Compiles `@target("mbr")` Luma programs directly into 16-bit x86 real-mode
# machine code suitable for a 512-byte BIOS Master Boot Record.
# Outputs via both BIOS `int 0x10` teletype AND COM1 serial (`0x3F8`) so the
# boot sector works identically on real hardware screens and headless QEMU
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ MBR_ORG, 0x7C00

SEC_TEXT

mbr_emit_u8:
    mov rax, qword ptr [rip + g_code_len]
    cmp rax, CODE_BUF_CAP
    jae .Lmbr_code_full
    mov rcx, qword ptr [rip + g_code_buf]
    mov byte ptr [rcx + rax], dil
    inc rax
    mov qword ptr [rip + g_code_len], rax
    ret

mbr_emit_u16:
    mov rax, qword ptr [rip + g_code_len]
    cmp rax, CODE_BUF_CAP - 2
    ja .Lmbr_code_full
    mov rcx, qword ptr [rip + g_code_buf]
    mov word ptr [rcx + rax], di
    add rax, 2
    mov qword ptr [rip + g_code_len], rax
    ret

mbr_emit_bytes:
    push rbx
    mov rbx, rsi
    mov rcx, qword ptr [rip + g_code_len]
    mov rdx, CODE_BUF_CAP
    sub rdx, rcx
    cmp rbx, rdx
    ja .Lmbr_code_full
    mov rax, qword ptr [rip + g_code_buf]
    lea rdx, [rax + rcx]
    mov rsi, rdi
    mov rdi, rdx
    mov rdx, rbx
    call mem_copy
    add qword ptr [rip + g_code_len], rbx
    pop rbx
    ret

.Lmbr_code_full:
    call fatal_code_too_large

# mbr_add_str(rdi=ptr, rsi=len, edx=add_crlf) -> rax (offset in g_rodata_buf)
mbr_add_str:
    push rbx
    push r12
    push r13
    mov rbx, qword ptr [rip + g_rodata_len]
    mov r12, rsi
    mov r13d, edx
    mov rcx, RODATA_BUF_CAP
    sub rcx, rbx
    mov rax, r12
    inc rax                             # NUL
    test r13d, r13d
    jz 1f
    add rax, 2                          # CRLF
1:  cmp rax, rcx
    ja .Lmbr_rodata_full
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rdx, [rax + rbx]
    mov rsi, rdi
    mov rdi, rdx
    mov rdx, r12
    call mem_copy
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rcx, [rbx + r12]
    test r13d, r13d
    jz .Lmas_nul
    mov byte ptr [rax + rcx], 13        # '\r'
    inc rcx
    mov byte ptr [rax + rcx], 10        # '\n'
    inc rcx
.Lmas_nul:
    mov byte ptr [rax + rcx], 0
    inc rcx
    mov qword ptr [rip + g_rodata_len], rcx
    mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

.Lmbr_rodata_full:
    call fatal_rodata_too_large

# mbr_codegen() -> rax (0 ok, -1 err)
.global mbr_codegen
mbr_codegen:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_patch_count], 0

    # Find `main`
    lea rdi, [rip + .Lmbr_main_name]
    mov esi, 4
    call sema_find_fn
    cmp rax, -1
    jne .Lmbr_ok
    mov edi, STDERR_FD
    lea rsi, [rip + .Lmbr_no_main]
    call write_cstr
    mov rax, -1
    jmp .Lmbr_ret

.Lmbr_ok:
    # Emit 16-bit real-mode prologue (cli; xor ax,ax; mov ds/es/ss,ax; mov sp,0x7C00; sti)
    push rax
    lea rdi, [rip + .Lmbr16_prologue_start]
    mov esi, .Lmbr16_prologue_end - .Lmbr16_prologue_start
    call mbr_emit_bytes
    pop rax

    # Walk statements of main()
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_B]   # body NODE_BLOCK idx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r12, qword ptr [rax + NODE_OFF_A]   # first stmt

.Lmbr_stmt_loop:
    cmp r12, -1
    je .Lmbr_emit_halt
    mov r13, r12
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]

    # Look for expression statements calling print("...") or println("...")
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_EXPR_STMT
    jne .Lmbr_next_stmt
    mov r14, qword ptr [r13 + NODE_OFF_A]
    cmp r14, -1
    je .Lmbr_next_stmt
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_CALL
    jne .Lmbr_next_stmt

    mov eax, dword ptr [r14 + NODE_OFF_SYM]
    xor r15d, r15d
    cmp eax, BUILTIN_PRINT
    je .Lmbr_do_print
    cmp eax, BUILTIN_PRINTLN
    jne .Lmbr_next_stmt
    mov r15d, 1

.Lmbr_do_print:
    mov rax, qword ptr [r14 + NODE_OFF_A]
    cmp rax, -1
    je .Lmbr_next_stmt
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_STR
    jne .Lmbr_next_stmt

    mov rdi, qword ptr [rax + NODE_OFF_A]
    mov rsi, qword ptr [rax + NODE_OFF_B]
    mov edx, r15d
    call mbr_add_str
    mov rbx, rax            # rodata offset

    # Emit 16-bit: mov si, imm16 (BE <imm16>) - patch with 0x7C00 + code_len + rodata_off
    mov edi, 0xBE
    call mbr_emit_u8
    mov r8, qword ptr [rip + g_code_len]
    xor edi, edi
    call mbr_emit_u16
    mov edi, r8d
    mov esi, PATCH_RODATA
    mov edx, ebx
    call patch_add_plain

    # Emit 16-bit: call bios_puts (E8 <rel16>) - patch with helper 0
    mov edi, 0xE8
    call mbr_emit_u8
    mov r8, qword ptr [rip + g_code_len]
    xor edi, edi
    call mbr_emit_u16
    mov edi, r8d
    mov esi, PATCH_HELPER
    xor edx, edx
    call patch_add_plain

.Lmbr_next_stmt:
    movsxd r12, dword ptr [r13 + NODE_OFF_NEXT]
    jmp .Lmbr_stmt_loop

.Lmbr_emit_halt:
    # Emit clean halt loop (cli; hlt; jmp $-2)
    lea rdi, [rip + .Lmbr16_halt_start]
    mov esi, .Lmbr16_halt_end - .Lmbr16_halt_start
    call mbr_emit_bytes

    # Emit bios_puts subroutine and record its offset
    mov r14, qword ptr [rip + g_code_len]   # bios_puts offset
    lea rdi, [rip + .Lmbr16_puts_start]
    mov esi, .Lmbr16_puts_end - .Lmbr16_puts_start
    call mbr_emit_bytes

    # Patch all 16-bit relocations
    mov r15, qword ptr [rip + g_code_len]   # rodata starts right after code
    mov r13, qword ptr [rip + g_code_buf]
    xor r12d, r12d
.Lmbr_p_loop:
    cmp r12, qword ptr [rip + g_patch_count]
    jae .Lmbr_done
    mov rax, r12
    shl rax, PATCH_SHIFT
    add rax, qword ptr [rip + g_patches]
    mov ecx, dword ptr [rax + PATCH_OFF_CODE]
    mov edx, dword ptr [rax + PATCH_OFF_KIND]
    mov r8d, dword ptr [rax + PATCH_OFF_TARGET]

    cmp edx, PATCH_RODATA
    je .Lmbr_p_str
    # PATCH_HELPER -> rel16 to bios_puts (r14 - (patch_off + 2))
    mov rax, r14
    lea r9, [rcx + 2]
    sub rax, r9
    mov word ptr [r13 + rcx], ax
    jmp .Lmbr_p_next

.Lmbr_p_str:
    # Absolute 16-bit address = 0x7C00 + g_code_len + rodata_off
    lea rax, [r15 + r8 + MBR_ORG]
    mov word ptr [r13 + rcx], ax

.Lmbr_p_next:
    inc r12
    jmp .Lmbr_p_loop

.Lmbr_done:
    xor eax, eax
.Lmbr_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Verified 16-bit Real-Mode x86 Machine Code Templates (.code16)
.code16
.Lmbr16_prologue_start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00
    sti
.Lmbr16_prologue_end:

.Lmbr16_halt_start:
    cli
1:
    hlt
    jmp 1b
.Lmbr16_halt_end:

.Lmbr16_puts_start:
    # Prints NUL-terminated string at DS:SI to BIOS video (int 0x10) AND COM1 (0x3F8)
1:
    lodsb
    test al, al
    jz 2f
    mov ah, 0x0E
    xor bx, bx
    int 0x10
    mov dx, 0x3F8
    out dx, al
    jmp 1b
2:
    .byte 0xC3                              # ret; the assembler of macOS would make it a 32-bit one
.Lmbr16_puts_end:
.code64

SEC_RODATA
.Lmbr_main_name: .asciz "main"
.Lmbr_no_main:   .asciz "error[E0302]: MBR target requires 'function main()' or top-level print statements\n"
