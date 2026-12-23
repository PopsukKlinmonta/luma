# compiler/backend/formats/elf64.s - Minimal Direct Linux x86_64 ELF64 Emitter
# Produces a tiny, zero-bloat static Linux x86_64 ELF64 executable:
#   - 64-byte Elf64_Ehdr
#   - 56-byte Elf64_Phdr (single PT_LOAD PF_R|PF_X at vaddr 0x400000)
#   - Raw .text (g_code_buf) + .rodata (g_rodata_buf) right at file offset 120
# Typical output size for "Hello, Luma": ~190-240 bytes total
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ ELF_BASE_VADDR, 0x400000
.equ ELF_HDR_TOTAL,  120        # 64 (Ehdr) + 56 (Phdr)

SEC_TEXT

# elf64_emit() -> writes ELF64 binary into g_out_buf, sets g_out_len, returns 0
.global elf64_emit
elf64_emit:
    push rbx
    push r12
    push r13
    push r14

    mov r12, qword ptr [rip + g_out_buf]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_rodata_len]

    # Total file/mem size = 120 + code_len + rodata_len
    lea rbx, [r13 + r14 + ELF_HDR_TOTAL]
    mov qword ptr [rip + g_out_len], rbx

    # Zero header area (120 bytes)
    mov rdi, r12
    mov esi, ELF_HDR_TOTAL
    call mem_zero

    # --- Elf64_Ehdr (64 bytes at offset 0) ---
    mov byte ptr [r12 + 0],  0x7F
    mov byte ptr [r12 + 1],  'E'
    mov byte ptr [r12 + 2],  'L'
    mov byte ptr [r12 + 3],  'F'
    mov byte ptr [r12 + 4],  2          # ELFCLASS64
    mov byte ptr [r12 + 5],  1          # ELFDATA2LSB
    mov byte ptr [r12 + 6],  1          # EV_CURRENT
    mov byte ptr [r12 + 7],  0          # ELFOSABI_NONE

    mov word ptr [r12 + 16], 2          # e_type = ET_EXEC
    mov eax, 62                         # EM_X86_64
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne 1f
    mov eax, 183                        # EM_AARCH64
1:  mov word ptr [r12 + 18], ax         # e_machine
    mov dword ptr [r12 + 20], 1         # e_version = 1
    mov rax, ELF_BASE_VADDR + ELF_HDR_TOTAL
    mov qword ptr [r12 + 24], rax       # e_entry = 0x400078
    mov qword ptr [r12 + 32], 64        # e_phoff = 64
    mov qword ptr [r12 + 40], 0         # e_shoff = 0
    mov dword ptr [r12 + 48], 0         # e_flags = 0
    mov word ptr [r12 + 52], 64         # e_ehsize = 64
    mov word ptr [r12 + 54], 56         # e_phentsize = 56
    mov word ptr [r12 + 56], 1          # e_phnum = 1
    mov word ptr [r12 + 58], 0          # e_shentsize = 0
    mov word ptr [r12 + 60], 0          # e_shnum = 0
    mov word ptr [r12 + 62], 0          # e_shstrndx = 0

    # --- Elf64_Phdr (56 bytes at offset 64) ---
    mov dword ptr [r12 + 64 + 0],  1    # p_type = PT_LOAD
    mov dword ptr [r12 + 64 + 4],  5    # p_flags = PF_R | PF_X (read + exec)
    mov qword ptr [r12 + 64 + 8],  0    # p_offset = 0
    mov rax, ELF_BASE_VADDR
    mov qword ptr [r12 + 64 + 16], rax  # p_vaddr = 0x400000
    mov qword ptr [r12 + 64 + 24], rax  # p_paddr = 0x400000
    mov qword ptr [r12 + 64 + 32], rbx  # p_filesz = total
    mov qword ptr [r12 + 64 + 40], rbx  # p_memsz = total
    mov qword ptr [r12 + 64 + 48], 0x1000 # p_align = 4096

    # Copy .text machine code at offset 120
    lea rdi, [r12 + ELF_HDR_TOTAL]
    mov rsi, qword ptr [rip + g_code_buf]
    mov rdx, r13
    call mem_copy

    # Copy .rodata immediately after .text
    test r14, r14
    jz .Le64_done
    lea rdi, [r12 + ELF_HDR_TOTAL]
    add rdi, r13
    mov rsi, qword ptr [rip + g_rodata_buf]
    mov rdx, r14
    call mem_copy

.Le64_done:
    xor eax, eax
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
