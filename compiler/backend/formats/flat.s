# compiler/backend/formats/flat.s - Raw Flat Binary & 512-Byte MBR Emitter
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.section .text

# flat_emit_mbr() -> packs g_code_buf + g_rodata_buf into exact 512-byte MBR
# with 0x55 0xAA boot signature at bytes 510..511.
.global flat_emit_mbr
flat_emit_mbr:
    push rbx
    push r12
    push r13

    mov r12, qword ptr [rip + g_code_len]
    mov r13, qword ptr [rip + g_rodata_len]
    lea rax, [r12 + r13]
    cmp rax, 510
    jbe .Lfm_fits

    mov edi, STDERR_FD
    lea rsi, [rip + .Lfm_too_big]
    call write_cstr
    mov rax, -1
    jmp .Lfm_ret

.Lfm_fits:
    mov rbx, qword ptr [rip + g_out_buf]
    mov rdi, rbx
    mov esi, 512
    call mem_zero

    # Copy 16-bit code at offset 0
    mov rdi, rbx
    mov rsi, qword ptr [rip + g_code_buf]
    mov rdx, r12
    call mem_copy

    # Copy string data immediately after code
    test r13, r13
    jz .Lfm_sig
    lea rdi, [rbx + r12]
    mov rsi, qword ptr [rip + g_rodata_buf]
    mov rdx, r13
    call mem_copy

.Lfm_sig:
    # Standard x86 BIOS MBR boot signature (0xAA55 little-endian)
    mov byte ptr [rbx + 510], 0x55
    mov byte ptr [rbx + 511], 0xAA
    mov qword ptr [rip + g_out_len], 512
    xor eax, eax

.Lfm_ret:
    pop r13
    pop r12
    pop rbx
    ret

.section .rodata
.Lfm_too_big:
    .asciz "error[E0501]: MBR boot sector exceeds 510-byte limit\n  caused by: legacy x86 Master Boot Records must fit within 510 bytes plus the 2-byte 0xAA55 signature\n  help / what you can do: shorten strings or load a second-stage kernel from disk\n"
