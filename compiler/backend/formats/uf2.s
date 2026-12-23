# compiler/backend/formats/uf2.s - Microsoft UF2 Firmware Image Emitter (ARM Cortex-M / RP2040)
# Wraps g_code_buf + g_rodata_buf into 512-byte UF2 blocks (256-byte payload per block,
# RP2040 family ID 0xE48BFF56, base flash address 0x10000000).
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ UF2_MAGIC0,     0x0A324655     # "UF2\n"
.equ UF2_MAGIC1,     0x9E5D5157
.equ UF2_MAGIC_END,  0x0AB16F30
.equ UF2_FLAG_FAM,   0x00002000     # familyID present
.equ UF2_RP2040_FAM, 0xE48BFF56     # Raspberry Pi Pico (RP2040)
.equ UF2_BASE_ADDR,  0x10000000     # XIP flash base

SEC_TEXT

# uf2_emit() -> writes UF2 firmware image into g_out_buf, sets g_out_len, returns 0
.global uf2_emit
uf2_emit:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, qword ptr [rip + g_code_len]
    mov r13, qword ptr [rip + g_rodata_len]
    lea r14, [r12 + r13]                # total payload bytes
    lea r15, [r14 + 255]
    shr r15, 8                          # numBlocks = ceil(total / 256)
    test r15, r15
    jnz 1f
    mov r15d, 1
1:
    mov rax, r15
    shl rax, 9                          # numBlocks * 512
    cmp rax, OUT_BUF_CAP
    jbe 2f
    mov rax, -1
    jmp .Luf2_ret
2:
    mov qword ptr [rip + g_out_len], rax
    xor ebx, ebx                        # blockNo = 0

.Luf2_block:
    cmp rbx, r15
    jae .Luf2_ok

    mov rax, rbx
    shl rax, 9
    add rax, qword ptr [rip + g_out_buf] # dst block ptr
    push rax
    mov rdi, rax
    mov esi, 512
    call mem_zero
    pop rdi                             # dst block ptr

    mov dword ptr [rdi + 0],   UF2_MAGIC0
    mov dword ptr [rdi + 4],   UF2_MAGIC1
    mov dword ptr [rdi + 8],   UF2_FLAG_FAM
    mov eax, ebx
    shl eax, 8
    add eax, UF2_BASE_ADDR
    mov dword ptr [rdi + 12],  eax      # targetAddr
    mov dword ptr [rdi + 16],  256      # payloadSize
    mov dword ptr [rdi + 20],  ebx      # blockNo
    mov dword ptr [rdi + 24],  r15d     # numBlocks
    mov dword ptr [rdi + 28],  UF2_RP2040_FAM
    mov dword ptr [rdi + 508], UF2_MAGIC_END

    # Copy up to 256 bytes from (g_code_buf || g_rodata_buf) at stream offset blockNo * 256
    mov r8, rbx
    shl r8, 8                           # src_off
    xor ecx, ecx                        # i = 0..255
    mov r9, qword ptr [rip + g_code_buf]
    mov r10, qword ptr [rip + g_rodata_buf]
.Luf2_copy:
    cmp ecx, 256
    jae .Luf2_next
    cmp r8, r14
    jae .Luf2_next
    cmp r8, r12
    jae .Luf2_from_ro
    mov al, byte ptr [r9 + r8]
    jmp .Luf2_store
.Luf2_from_ro:
    mov r11, r8
    sub r11, r12
    mov al, byte ptr [r10 + r11]
.Luf2_store:
    mov byte ptr [rdi + 32 + rcx], al
    inc r8
    inc ecx
    jmp .Luf2_copy

.Luf2_next:
    inc rbx
    jmp .Luf2_block

.Luf2_ok:
    xor eax, eax
.Luf2_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
