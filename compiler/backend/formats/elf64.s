# compiler/backend/formats/elf64.s - Static ELF64 with RX text and optional zero-filled RW data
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
    push r15

    mov r12, qword ptr [rip + g_out_buf]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_rodata_len]

    # When g_bss_size > 0, add a second PT_LOAD (RW, p_filesz=0, p_memsz=g_bss_size)
    mov r15d, ELF_HDR_TOTAL             # 120 (1 phdr) or 176 (2 phdrs)
    cmp qword ptr [rip + g_bss_size], 0
    je 1f
    mov r15d, ELF_HDR_TOTAL + 56        # 176
1:
    # Total file size = hdr_total + code_len + rodata_len
    lea rbx, [r13 + r14]
    add rbx, r15
    cmp rbx, OUT_BUF_CAP
    ja .Lelf64_out_full
    mov qword ptr [rip + g_out_len], rbx

    # Zero header area (120 or 176 bytes)
    mov rdi, r12
    mov esi, r15d
    call mem_zero

    # --- Elf64_Ehdr (64 bytes at offset 0) ---
    mov byte ptr [r12 + 0],  0x7F
    mov byte ptr [r12 + 1],  'E'
    mov byte ptr [r12 + 2],  'L'
    mov byte ptr [r12 + 3],  'F'
    mov byte ptr [r12 + 4],  2          # ELFCLASS64
    mov byte ptr [r12 + 5],  1          # ELFDATA2LSB
    mov byte ptr [r12 + 6],  1          # EV_CURRENT
    xor eax, eax                        # ELFOSABI_NONE
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 0f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 10f
0:  mov eax, 9                          # ELFOSABI_FREEBSD
10: mov byte ptr [r12 + 7],  al

    mov word ptr [r12 + 16], 2          # e_type = ET_EXEC
    mov eax, 62                         # EM_X86_64
    xor edx, edx                        # e_flags = 0
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 11f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
11: mov eax, 183                        # EM_AARCH64
    jmp 2f
1:  cmp qword ptr [rip + g_target], TARGET_RISCV64
    jne 2f
    mov eax, 243                        # EM_RISCV
    mov edx, 4                          # EF_RISCV_FLOAT_ABI_DOUBLE
2:  mov word ptr [r12 + 18], ax         # e_machine
    mov dword ptr [r12 + 20], 1         # e_version = 1
    lea rax, [r15 + ELF_BASE_VADDR]
    mov qword ptr [r12 + 24], rax       # e_entry = 0x400000 + hdr_total
    mov qword ptr [r12 + 32], 64        # e_phoff = 64
    mov qword ptr [r12 + 40], 0         # e_shoff = 0
    mov dword ptr [r12 + 48], edx       # e_flags
    mov word ptr [r12 + 52], 64         # e_ehsize = 64
    mov word ptr [r12 + 54], 56         # e_phentsize = 56
    mov eax, 1
    cmp qword ptr [rip + g_bss_size], 0
    je 1f
    mov eax, 2
1:  mov word ptr [r12 + 56], ax         # e_phnum = 1 or 2
    mov word ptr [r12 + 58], 0          # e_shentsize = 0
    mov word ptr [r12 + 60], 0          # e_shnum = 0
    mov word ptr [r12 + 62], 0          # e_shstrndx = 0

    # --- Elf64_Phdr 0 (56 bytes at offset 64): PF_R | PF_X ---
    mov dword ptr [r12 + 64 + 0],  1    # p_type = PT_LOAD
    mov dword ptr [r12 + 64 + 4],  5    # p_flags = PF_R | PF_X (read + exec)
    mov qword ptr [r12 + 64 + 8],  0    # p_offset = 0
    mov rax, ELF_BASE_VADDR
    mov qword ptr [r12 + 64 + 16], rax  # p_vaddr = 0x400000
    mov qword ptr [r12 + 64 + 24], rax  # p_paddr = 0x400000
    mov qword ptr [r12 + 64 + 32], rbx  # p_filesz = total
    mov qword ptr [r12 + 64 + 40], rbx  # p_memsz = total
    mov edx, 4096
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne 1f
    mov edx, LINUX_ARM64_ELF_ALIGN
1:  mov qword ptr [r12 + 64 + 48], rdx  # p_align

    # --- Optional Elf64_Phdr 1 (56 bytes at offset 120): PF_R | PF_W (.bss) ---
    mov rcx, qword ptr [rip + g_bss_size]
    test rcx, rcx
    jz .Le64_copy
    mov qword ptr [r12 + 120 + 48], rdx # same p_align for both segments
    lea rax, [rbx + rdx - 1]
    neg rdx
    and rax, rdx
    add rax, ELF_BASE_VADDR             # page-aligned RW vaddr
    mov dword ptr [r12 + 120 + 0],  1   # PT_LOAD
    mov dword ptr [r12 + 120 + 4],  6   # PF_R | PF_W
    mov qword ptr [r12 + 120 + 8],  0   # p_offset = 0, no padding in the file
    mov qword ptr [r12 + 120 + 16], rax # p_vaddr
    mov qword ptr [r12 + 120 + 24], rax # p_paddr
    mov qword ptr [r12 + 120 + 32], 0   # p_filesz = 0 (zero-filled)
    mov qword ptr [r12 + 120 + 40], rcx # p_memsz = g_bss_size

.Le64_copy:
    # Copy .text machine code at offset hdr_total
    lea rdi, [r12 + r15]
    mov rsi, qword ptr [rip + g_code_buf]
    mov rdx, r13
    call mem_copy

    # Copy .rodata immediately after .text
    test r14, r14
    jz .Le64_done
    lea rdi, [r12 + r15]
    add rdi, r13
    mov rsi, qword ptr [rip + g_rodata_buf]
    mov rdx, r14
    call mem_copy

.Le64_done:
    xor eax, eax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

.Lelf64_out_full:
    call fatal_out_too_large
