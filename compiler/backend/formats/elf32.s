# compiler/backend/formats/elf32.s - Minimal Direct Linux ELF32 Emitter (RV32, x86 i386, ARM32)
# Produces a compact static Linux ELF32 executable:
#   - 52-byte Elf32_Ehdr (ELFCLASS32, ELFDATA2LSB, ET_EXEC)
#     - TARGET_RISCV32:     e_machine = 243 (EM_RISCV), e_flags = 0,          vaddr = 0x10000
#     - TARGET_LINUX_X86:   e_machine = 3   (EM_386),   e_flags = 0,          vaddr = 0x08048000
#     - TARGET_LINUX_ARM32: e_machine = 40  (EM_ARM),   e_flags = 0x05000000, vaddr = 0x10000
#   - 32-byte Elf32_Phdr (PT_LOAD PF_R|PF_X)
#   - Optional 2nd 32-byte Elf32_Phdr (PT_LOAD PF_R|PF_W for .bss)
#   - Raw .text (g_code_buf) + .rodata (g_rodata_buf) at file offset 84 (or 116)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ ELF32_VADDR_DEFAULT, 0x10000
.equ ELF32_VADDR_X86,     0x08048000
.equ ELF32_HDR_1,         84       # 52 (Ehdr) + 32 (Phdr)  (4-byte aligned)
.equ ELF32_HDR_2,         116      # 52 (Ehdr) + 64 (2 Phdrs) (4-byte aligned)

SEC_TEXT

# elf32_emit() -> writes ELF32 binary into g_out_buf, sets g_out_len, returns 0
.global elf32_emit
elf32_emit:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, qword ptr [rip + g_out_buf]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_rodata_len]

    mov r15d, ELF32_HDR_1
    cmp qword ptr [rip + g_bss_size], 0
    je 1f
    mov r15d, ELF32_HDR_2
1:
    lea rbx, [r13 + r14]
    add rbx, r15
    cmp rbx, OUT_BUF_CAP
    ja .Lelf32_out_full
    mov qword ptr [rip + g_out_len], rbx

    # Zero header area
    mov rdi, r12
    mov esi, r15d
    call mem_zero

    # Select e_machine (r8d), e_flags (r9d), base_vaddr (r10d) from g_target
    mov eax, dword ptr [rip + g_target]
    cmp eax, TARGET_LINUX_X86
    je .Le32_t_x86
    cmp eax, TARGET_LINUX_ARM32
    je .Le32_t_arm32
    mov r8d, 243                        # EM_RISCV
    xor r9d, r9d                        # soft-float RV32IM
    mov r10d, ELF32_VADDR_DEFAULT
    jmp .Le32_hdr
.Le32_t_x86:
    mov r8d, 3                          # EM_386
    xor r9d, r9d
    mov r10d, ELF32_VADDR_X86
    jmp .Le32_hdr
.Le32_t_arm32:
    mov r8d, 40                         # EM_ARM
    mov r9d, 0x05000000                 # EF_ARM_EABI_VER5
    mov r10d, ELF32_VADDR_DEFAULT

.Le32_hdr:
    # --- Elf32_Ehdr (52 bytes at offset 0) ---
    mov byte ptr [r12 + 0],  0x7F
    mov byte ptr [r12 + 1],  69         # 'E'
    mov byte ptr [r12 + 2],  76         # 'L'
    mov byte ptr [r12 + 3],  70         # 'F'
    mov byte ptr [r12 + 4],  1          # ELFCLASS32
    mov byte ptr [r12 + 5],  1          # ELFDATA2LSB
    mov byte ptr [r12 + 6],  1          # EV_CURRENT
    mov byte ptr [r12 + 7],  0          # ELFOSABI_NONE

    mov word ptr [r12 + 16], 2          # e_type = ET_EXEC
    mov word ptr [r12 + 18], r8w        # e_machine
    mov dword ptr [r12 + 20], 1         # e_version = 1
    lea eax, [r15d + r10d]
    mov dword ptr [r12 + 24], eax       # e_entry = base_vaddr + hdr_total
    mov dword ptr [r12 + 28], 52        # e_phoff = 52
    mov dword ptr [r12 + 32], 0         # e_shoff = 0
    mov dword ptr [r12 + 36], r9d       # e_flags
    mov word ptr [r12 + 40], 52         # e_ehsize = 52
    mov word ptr [r12 + 42], 32         # e_phentsize = 32
    mov eax, 1
    cmp qword ptr [rip + g_bss_size], 0
    je 1f
    mov eax, 2
1:  mov word ptr [r12 + 44], ax         # e_phnum = 1 or 2
    mov word ptr [r12 + 46], 0          # e_shentsize = 0
    mov word ptr [r12 + 48], 0          # e_shnum = 0
    mov word ptr [r12 + 50], 0          # e_shstrndx = 0

    # --- Elf32_Phdr 0 (32 bytes at offset 52): PT_LOAD PF_R|PF_X ---
    mov dword ptr [r12 + 52 + 0],  1        # p_type = PT_LOAD
    mov dword ptr [r12 + 52 + 4],  0        # p_offset = 0
    mov dword ptr [r12 + 52 + 8],  r10d     # p_vaddr
    mov dword ptr [r12 + 52 + 12], r10d     # p_paddr
    mov dword ptr [r12 + 52 + 16], ebx      # p_filesz = total
    mov dword ptr [r12 + 52 + 20], ebx      # p_memsz = total
    mov dword ptr [r12 + 52 + 24], 5        # p_flags = PF_R | PF_X
    mov dword ptr [r12 + 52 + 28], 0x1000   # p_align = 4096

    # --- Optional Elf32_Phdr 1 (32 bytes at offset 84): PT_LOAD PF_R|PF_W (.bss) ---
    mov rcx, qword ptr [rip + g_bss_size]
    test rcx, rcx
    jz .Le32_copy
    lea eax, [ebx + 0xFFF]
    and eax, -0x1000
    add eax, r10d
    mov dword ptr [r12 + 84 + 0],  1        # p_type = PT_LOAD
    mov dword ptr [r12 + 84 + 4],  0        # p_offset = 0
    mov dword ptr [r12 + 84 + 8],  eax      # p_vaddr
    mov dword ptr [r12 + 84 + 12], eax      # p_paddr
    mov dword ptr [r12 + 84 + 16], 0        # p_filesz = 0
    mov dword ptr [r12 + 84 + 20], ecx      # p_memsz = g_bss_size
    mov dword ptr [r12 + 84 + 24], 6        # p_flags = PF_R | PF_W
    mov dword ptr [r12 + 84 + 28], 0x1000   # p_align = 4096

.Le32_copy:
    lea rdi, [r12 + r15]
    mov rsi, qword ptr [rip + g_code_buf]
    mov rdx, r13
    call mem_copy

    test r14, r14
    jz .Le32_done
    lea rdi, [r12 + r15]
    add rdi, r13
    mov rsi, qword ptr [rip + g_rodata_buf]
    mov rdx, r14
    call mem_copy

.Le32_done:
    xor eax, eax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lelf32_out_full:
    call fatal_out_too_large
