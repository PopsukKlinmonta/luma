# compiler/backend/formats/pe32plus.s - Direct UEFI x86_64 PE32+ (.efi) Emitter
# Produces a tiny, zero-bloat, spec-compliant UEFI x86_64 PE32+ application:
#   - 0x000..0x1BF: DOS header (64) + PE sig (4) + COFF hdr (20) + PE32+ Optional hdr (240)
#                   + 3 Section headers (.text, .data, .reloc = 120), padded to 0x200
#   - Section 0 (.text):  RVA 0x1000, RX — machine code (g_code_buf) + rodata (g_rodata_buf)
#   - Section 1 (.data):  RVA align_up(0x1000 + text_vsize, 0x1000), RW — UEFI runtime state
#   - Section 2 (.reloc): RVA data_rva + 0x1000, R|Discardable — empty base relocation block
# All generated code is 100% RIP-relative, so no base relocation fixups are needed.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ PE_SECT_ALIGN,     0x1000
.equ PE_FILE_ALIGN,     0x200
.equ PE_HDR_SIZE,       0x200
.equ PE_TEXT_RVA,       0x1000
.equ PE_RELOC_VSIZE,    12
.equ PE_DATA_RAW_SIZE,  0x200
.equ PE_RELOC_RAW_SIZE, 0x200

.section .text

# pe32plus_emit() -> writes PE32+ .efi image into g_out_buf, sets g_out_len, returns 0
.global pe32plus_emit
pe32plus_emit:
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

    # text_vsize = code_len + rodata_len (ensure >= 1)
    lea rbx, [r13 + r14]
    test rbx, rbx
    jnz 1f
    mov ebx, 1
1:
    # text_raw = align_up(text_vsize, 0x200)
    lea r15, [rbx + PE_FILE_ALIGN - 1]
    and r15, -PE_FILE_ALIGN

    # data_rva = PE_TEXT_RVA + align_up(text_vsize, 0x1000)
    lea r8, [rbx + PE_SECT_ALIGN - 1]
    and r8, -PE_SECT_ALIGN
    add r8, PE_TEXT_RVA                     # r8 = data_rva
    lea r9, [r8 + PE_SECT_ALIGN]            # r9 = reloc_rva
    lea r10, [r9 + PE_SECT_ALIGN]           # r10 = SizeOfImage

    # File offsets:
    #   .text  at 0x200
    #   .data  at 0x200 + text_raw
    #   .reloc at 0x200 + text_raw + 0x200
    #   total  =  0x200 + text_raw + 0x400
    lea r11, [r15 + PE_HDR_SIZE + PE_DATA_RAW_SIZE + PE_RELOC_RAW_SIZE]
    mov qword ptr [rip + g_out_len], r11

    # Zero entire output buffer (headers + padding + zero-initialized .data/.reloc)
    push r8
    push r9
    push r10
    mov rdi, r12
    mov rsi, r11
    call mem_zero
    pop r10
    pop r9
    pop r8

    # --- DOS Header (64 bytes at 0x00) ---
    mov word ptr  [r12 + 0x00], 0x5A4D      # e_magic = "MZ"
    mov dword ptr [r12 + 0x3C], 0x40        # e_lfanew = 64

    # --- PE Signature (4 bytes at 0x40) ---
    mov dword ptr [r12 + 0x40], 0x00004550  # "PE\0\0"

    # --- COFF File Header (20 bytes at 0x44) ---
    mov word ptr  [r12 + 0x44], 0x8664      # Machine = IMAGE_FILE_MACHINE_AMD64
    mov word ptr  [r12 + 0x46], 3           # NumberOfSections = 3 (.text, .data, .reloc)
    mov word ptr  [r12 + 0x54], 240         # SizeOfOptionalHeader = 0xF0 (PE32+)
    mov word ptr  [r12 + 0x56], 0x0022      # Characteristics = EXECUTABLE_IMAGE | LARGE_ADDRESS_AWARE

    # --- PE32+ Optional Header (240 bytes at 0x58) ---
    mov word ptr  [r12 + 0x58], 0x020B      # Magic = PE32+
    mov byte ptr  [r12 + 0x5A], LUMA_VER_MAJOR
    mov byte ptr  [r12 + 0x5B], LUMA_VER_MINOR
    mov dword ptr [r12 + 0x5C], r15d        # SizeOfCode = text_raw
    mov dword ptr [r12 + 0x60], PE_DATA_RAW_SIZE + PE_RELOC_RAW_SIZE # SizeOfInitializedData
    mov dword ptr [r12 + 0x68], PE_TEXT_RVA # AddressOfEntryPoint = 0x1000
    mov dword ptr [r12 + 0x6C], PE_TEXT_RVA # BaseOfCode = 0x1000
    mov rax, 0x0000000140000000
    mov qword ptr [r12 + 0x70], rax         # ImageBase
    mov dword ptr [r12 + 0x78], PE_SECT_ALIGN # SectionAlignment = 0x1000
    mov dword ptr [r12 + 0x7C], PE_FILE_ALIGN # FileAlignment = 0x200
    mov dword ptr [r12 + 0x90], r10d        # SizeOfImage
    mov dword ptr [r12 + 0x94], PE_HDR_SIZE # SizeOfHeaders = 0x200
    mov word ptr  [r12 + 0x9C], 10          # Subsystem = IMAGE_SUBSYSTEM_EFI_APPLICATION
    mov word ptr  [r12 + 0x9E], 0x0140      # DllCharacteristics = DYNAMIC_BASE | NX_COMPAT
    mov rax, 0x100000
    mov qword ptr [r12 + 0xA0], rax         # SizeOfStackReserve = 1 MiB
    mov qword ptr [r12 + 0xB0], rax         # SizeOfHeapReserve  = 1 MiB
    mov qword ptr [r12 + 0xA8], 0x10000     # SizeOfStackCommit  = 64 KiB
    mov qword ptr [r12 + 0xB8], 0x1000      # SizeOfHeapCommit   = 4 KiB
    mov dword ptr [r12 + 0xC4], 16          # NumberOfRvaAndSizes = 16

    # DataDirectory[5] (Base Relocation Table) at 0xC8 + 5*8 = 0xF0
    mov dword ptr [r12 + 0xF0], r9d         # VirtualAddress = reloc_rva
    mov dword ptr [r12 + 0xF4], PE_RELOC_VSIZE # Size = 12

    # --- Section Header 0: .text (40 bytes at 0x148) ---
    mov byte ptr  [r12 + 0x148 + 0], '.'
    mov byte ptr  [r12 + 0x148 + 1], 't'
    mov byte ptr  [r12 + 0x148 + 2], 'e'
    mov byte ptr  [r12 + 0x148 + 3], 'x'
    mov byte ptr  [r12 + 0x148 + 4], 't'
    mov dword ptr [r12 + 0x148 + 8],  ebx           # VirtualSize = code_len + rodata_len
    mov dword ptr [r12 + 0x148 + 12], PE_TEXT_RVA   # VirtualAddress = 0x1000
    mov dword ptr [r12 + 0x148 + 16], r15d          # SizeOfRawData = text_raw
    mov dword ptr [r12 + 0x148 + 20], PE_HDR_SIZE   # PointerToRawData = 0x200
    mov dword ptr [r12 + 0x148 + 36], 0x60000020    # CNT_CODE | MEM_EXECUTE | MEM_READ

    # --- Section Header 1: .data (40 bytes at 0x170) ---
    lea rcx, [r15 + PE_HDR_SIZE]                    # data_raw_off
    mov byte ptr  [r12 + 0x170 + 0], '.'
    mov byte ptr  [r12 + 0x170 + 1], 'd'
    mov byte ptr  [r12 + 0x170 + 2], 'a'
    mov byte ptr  [r12 + 0x170 + 3], 't'
    mov byte ptr  [r12 + 0x170 + 4], 'a'
    mov dword ptr [r12 + 0x170 + 8],  UEFI_DATA_SIZE # VirtualSize = 64
    mov dword ptr [r12 + 0x170 + 12], r8d           # VirtualAddress = data_rva
    mov dword ptr [r12 + 0x170 + 16], PE_DATA_RAW_SIZE
    mov dword ptr [r12 + 0x170 + 20], ecx           # PointerToRawData = data_raw_off
    mov dword ptr [r12 + 0x170 + 36], 0xC0000040    # CNT_INITIALIZED_DATA | MEM_READ | MEM_WRITE

    # --- Section Header 2: .reloc (40 bytes at 0x198) ---
    lea rdx, [rcx + PE_DATA_RAW_SIZE]               # reloc_raw_off
    mov byte ptr  [r12 + 0x198 + 0], '.'
    mov byte ptr  [r12 + 0x198 + 1], 'r'
    mov byte ptr  [r12 + 0x198 + 2], 'e'
    mov byte ptr  [r12 + 0x198 + 3], 'l'
    mov byte ptr  [r12 + 0x198 + 4], 'o'
    mov byte ptr  [r12 + 0x198 + 5], 'c'
    mov dword ptr [r12 + 0x198 + 8],  PE_RELOC_VSIZE
    mov dword ptr [r12 + 0x198 + 12], r9d           # VirtualAddress = reloc_rva
    mov dword ptr [r12 + 0x198 + 16], PE_RELOC_RAW_SIZE
    mov dword ptr [r12 + 0x198 + 20], edx           # PointerToRawData = reloc_raw_off
    mov dword ptr [r12 + 0x198 + 36], 0x42000040    # CNT_INITIALIZED_DATA | MEM_DISCARDABLE | MEM_READ

    # Write minimal valid base relocation block in .reloc (PageRVA=0x1000, SizeOfBlock=12, two ABSOLUTE pads)
    mov dword ptr [r12 + rdx + 0], PE_TEXT_RVA
    mov dword ptr [r12 + rdx + 4], PE_RELOC_VSIZE

    # Copy .text machine code at offset 0x200
    lea rdi, [r12 + PE_HDR_SIZE]
    mov rsi, qword ptr [rip + g_code_buf]
    mov rdx, r13
    call mem_copy

    # Copy .rodata immediately after machine code inside .text
    test r14, r14
    jz .Lpe_done
    lea rdi, [r12 + PE_HDR_SIZE]
    add rdi, r13
    mov rsi, qword ptr [rip + g_rodata_buf]
    mov rdx, r14
    call mem_copy

.Lpe_done:
    xor eax, eax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
