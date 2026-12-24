# compiler/backend/formats/pe32plus.s - Direct UEFI x86_64 & AArch64 PE32+ (.efi) Emitter
# Produces a tiny, zero-bloat, spec-compliant UEFI PE32+ application (AMD64 or ARM64):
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

SEC_TEXT

# pe32plus_emit() -> writes PE32+ .efi image into g_out_buf, sets g_out_len, returns 0
.global pe32plus_emit
pe32plus_emit:
    push rbp
    mov rbp, rsp
    sub rsp, 16                             # [rbp-8] = data_vsize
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

    # data_vsize = max(UEFI_DATA_SIZE, g_bss_size) — preserves 64B default when bss unused,
    # while letting UEFI zero-fill virtual pages for string bump arena if g_bss_size > 0
    mov rax, qword ptr [rip + g_bss_size]
    cmp rax, UEFI_DATA_SIZE
    jae 2f
    mov eax, UEFI_DATA_SIZE
2:  mov qword ptr [rbp - 8], rax
    add rax, PE_SECT_ALIGN - 1
    and rax, -PE_SECT_ALIGN
    lea r9, [r8 + rax]                      # r9 = reloc_rva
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
    mov eax, 0x8664                         # Machine = IMAGE_FILE_MACHINE_AMD64
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    jne 3f
    mov eax, 0xAA64                         # Machine = IMAGE_FILE_MACHINE_ARM64
3:  mov word ptr  [r12 + 0x44], ax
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
    mov rax, 0x400000
    mov qword ptr [r12 + 0xA0], rax         # SizeOfStackReserve = 4 MiB
    mov rax, 0x100000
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
    mov eax, dword ptr [rbp - 8]
    mov dword ptr [r12 + 0x170 + 8],  eax           # VirtualSize = data_vsize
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

# ==============================================================================
# pe32plus_win64_emit() - Windows x86_64 Console PE32+ (.exe) with kernel32.dll IAT
#   Section 0 (.text):  RVA 0x1000, RX — machine code + rodata
#   Section 1 (.data):  RVA data_rva, RW — zero-initialized globals & string arena (.bss)
#   Section 2 (.idata): RVA idata_rva, RW — IAT (offset 0) + ILT + IDT + kernel32.dll Hint/Names
#   Section 3 (.reloc): RVA reloc_rva, R|Discardable — empty base relocation block (ASLR-safe)
# ==============================================================================
.equ PE_IDATA_RAW_SIZE, 0x800
.equ PE_WIN_IAT_OFF,    0x000   # 48 * 8 = 384 (0x180): slots 0..29 kernel32, 30..31 NULL, 32..43 ws2_32, 44 NULL
.equ PE_WIN_ILT_OFF,    0x180   # 48 * 8 = 384 (0x180): mirrors IAT
.equ PE_WIN_IDT_OFF,    0x300   # up to 3 * 20 = 60B (kernel32 + optional ws2_32 + NULL)
.equ PE_WIN_DLL_OFF,    0x340   # "kernel32.dll\0" at +0x340, "ws2_32.dll\0" at +0x350
.equ PE_WIN_WS2_DLL_OFF,0x350
.equ PE_WIN_HNT_OFF,    0x360   # Hint/Name table entries (2-byte aligned, fits cleanly in 0x800)

.global pe32plus_win64_emit
pe32plus_win64_emit:
    push rbp
    mov rbp, rsp
    sub rsp, 48                             # locals: [rbp-8]=data_rva, [rbp-16]=idata_rva, [rbp-24]=reloc_rva, [rbp-32]=data_vsize, [rbp-40]=idata_raw_off
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, qword ptr [rip + g_out_buf]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_rodata_len]

    # text_vsize = max(1, code_len + rodata_len)
    lea rbx, [r13 + r14]
    test rbx, rbx
    jnz 1f
    mov ebx, 1
1:
    # text_raw = align_up(text_vsize, 0x200)
    lea r15, [rbx + PE_FILE_ALIGN - 1]
    and r15, -PE_FILE_ALIGN

    # data_rva = 0x1000 + align_up(text_vsize, 0x1000)
    lea r8, [rbx + PE_SECT_ALIGN - 1]
    and r8, -PE_SECT_ALIGN
    add r8, PE_TEXT_RVA
    mov qword ptr [rbp - 8], r8

    # data_vsize = max(0x1000, align_up(g_bss_size + 64, 0x1000))
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 64 + PE_SECT_ALIGN - 1
    and rax, -PE_SECT_ALIGN
    cmp rax, PE_SECT_ALIGN
    jae 2f
    mov eax, PE_SECT_ALIGN
2:  mov qword ptr [rbp - 32], rax

    # idata_rva = data_rva + data_vsize; reloc_rva = idata_rva + 0x1000
    lea r9, [r8 + rax]
    mov qword ptr [rbp - 16], r9
    lea r10, [r9 + PE_SECT_ALIGN]
    mov qword ptr [rbp - 24], r10
    lea r11, [r10 + PE_SECT_ALIGN]          # SizeOfImage

    # Total file length = 0x200 + text_raw + 0x200 (.data) + 0x400 (.idata) + 0x200 (.reloc)
    lea rax, [r15 + PE_HDR_SIZE + PE_DATA_RAW_SIZE + PE_IDATA_RAW_SIZE + PE_RELOC_RAW_SIZE]
    mov qword ptr [rip + g_out_len], rax

    push r11
    mov rdi, r12
    mov rsi, rax
    call mem_zero
    pop r11

    # --- DOS Header (64 bytes at 0x00) ---
    mov word ptr  [r12 + 0x00], 0x5A4D      # "MZ"
    mov dword ptr [r12 + 0x3C], 0x40        # e_lfanew = 64

    # --- PE Signature (4 bytes at 0x40) ---
    mov dword ptr [r12 + 0x40], 0x00004550  # "PE\0\0"

    # --- COFF File Header (20 bytes at 0x44) ---
    mov eax, 0x8664                         # AMD64
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne 1f
    mov eax, 0xAA64                         # ARM64 (AArch64)
1:  mov word ptr  [r12 + 0x44], ax
    mov word ptr  [r12 + 0x46], 4           # 4 sections: .text, .data, .idata, .reloc
    mov word ptr  [r12 + 0x54], 240         # SizeOfOptionalHeader (PE32+)
    mov word ptr  [r12 + 0x56], 0x0022      # EXECUTABLE_IMAGE | LARGE_ADDRESS_AWARE

    # --- PE32+ Optional Header (240 bytes at 0x58) ---
    mov word ptr  [r12 + 0x58], 0x020B      # PE32+
    mov byte ptr  [r12 + 0x5A], LUMA_VER_MAJOR
    mov byte ptr  [r12 + 0x5B], LUMA_VER_MINOR
    mov dword ptr [r12 + 0x5C], r15d        # SizeOfCode
    mov dword ptr [r12 + 0x60], PE_DATA_RAW_SIZE + PE_IDATA_RAW_SIZE + PE_RELOC_RAW_SIZE
    mov dword ptr [r12 + 0x68], PE_TEXT_RVA # AddressOfEntryPoint = 0x1000
    mov dword ptr [r12 + 0x6C], PE_TEXT_RVA # BaseOfCode = 0x1000
    mov rax, 0x0000000140000000
    mov qword ptr [r12 + 0x70], rax         # ImageBase
    mov dword ptr [r12 + 0x78], PE_SECT_ALIGN
    mov dword ptr [r12 + 0x7C], PE_FILE_ALIGN
    mov word ptr  [r12 + 0x80], 6           # MajorOperatingSystemVersion = 6 (Vista/Win7/10/11)
    mov word ptr  [r12 + 0x88], 6           # MajorSubsystemVersion = 6
    mov dword ptr [r12 + 0x90], r11d        # SizeOfImage
    mov dword ptr [r12 + 0x94], PE_HDR_SIZE # SizeOfHeaders = 0x200
    mov word ptr  [r12 + 0x9C], 3           # Subsystem = IMAGE_SUBSYSTEM_WINDOWS_CUI
    mov word ptr  [r12 + 0x9E], 0x8160      # HIGH_ENTROPY_VA | DYNAMIC_BASE | NX_COMPAT | TERMINAL_SERVER_AWARE
    mov rax, 0x400000
    mov qword ptr [r12 + 0xA0], rax         # SizeOfStackReserve = 4 MiB
    mov rax, 0x100000
    mov qword ptr [r12 + 0xB0], rax         # SizeOfHeapReserve  = 1 MiB
    mov qword ptr [r12 + 0xA8], 0x10000     # SizeOfStackCommit  = 64 KiB
    mov qword ptr [r12 + 0xB8], 0x1000      # SizeOfHeapCommit   = 4 KiB
    mov dword ptr [r12 + 0xC4], 16          # NumberOfRvaAndSizes = 16

    # DataDirectory[1] (Import Table) at 0xD0; include ws2_32.dll descriptor when "net" is used
    mov rax, qword ptr [rbp - 16]           # idata_rva
    lea ecx, [eax + PE_WIN_IDT_OFF]
    mov dword ptr [r12 + 0xD0], ecx
    mov rdx, qword ptr [rip + g_used_helpers]
    mov ecx, 40                             # 2 descriptors (kernel32.dll + null)
    mov r8d, 248                            # IAT size (31 * 8)
    test rdx, HBIT_NET_PARSE_IPV4 | HBIT_NET_TCP_LISTEN | HBIT_NET_TCP_ACCEPT | HBIT_NET_TCP_CONNECT | HBIT_NET_SEND | HBIT_NET_RECV | HBIT_NET_CLOSE | HBIT_NET_UDP_BIND | HBIT_NET_UDP_SENDTO
    jz 3f
    mov ecx, 60                             # 3 descriptors (kernel32.dll + ws2_32.dll + null)
    mov r8d, 360                            # IAT size (45 * 8)
3:  mov dword ptr [r12 + 0xD4], ecx
    # DataDirectory[5] (Base Relocation Table) at 0xF0
    mov ecx, dword ptr [rbp - 24]           # reloc_rva
    mov dword ptr [r12 + 0xF0], ecx
    mov dword ptr [r12 + 0xF4], PE_RELOC_VSIZE
    # DataDirectory[12] (IAT) at 0x128
    mov dword ptr [r12 + 0x128], eax        # idata_rva + 0
    mov dword ptr [r12 + 0x12C], r8d

    # --- Section 0: .text (at 0x148) ---
    mov byte ptr  [r12 + 0x148 + 0], '.'
    mov byte ptr  [r12 + 0x148 + 1], 't'
    mov byte ptr  [r12 + 0x148 + 2], 'e'
    mov byte ptr  [r12 + 0x148 + 3], 'x'
    mov byte ptr  [r12 + 0x148 + 4], 't'
    mov dword ptr [r12 + 0x148 + 8],  ebx
    mov dword ptr [r12 + 0x148 + 12], PE_TEXT_RVA
    mov dword ptr [r12 + 0x148 + 16], r15d
    mov dword ptr [r12 + 0x148 + 20], PE_HDR_SIZE
    mov dword ptr [r12 + 0x148 + 36], 0x60000020

    # --- Section 1: .data (at 0x170) ---
    lea rcx, [r15 + PE_HDR_SIZE]            # data_raw_off
    mov byte ptr  [r12 + 0x170 + 0], '.'
    mov byte ptr  [r12 + 0x170 + 1], 'd'
    mov byte ptr  [r12 + 0x170 + 2], 'a'
    mov byte ptr  [r12 + 0x170 + 3], 't'
    mov byte ptr  [r12 + 0x170 + 4], 'a'
    mov eax, dword ptr [rbp - 32]
    mov dword ptr [r12 + 0x170 + 8],  eax   # VirtualSize = data_vsize
    mov eax, dword ptr [rbp - 8]
    mov dword ptr [r12 + 0x170 + 12], eax   # VirtualAddress = data_rva
    mov dword ptr [r12 + 0x170 + 16], PE_DATA_RAW_SIZE
    mov dword ptr [r12 + 0x170 + 20], ecx
    mov dword ptr [r12 + 0x170 + 36], 0xC0000040

    # --- Section 2: .idata (at 0x198) ---
    lea rdx, [rcx + PE_DATA_RAW_SIZE]       # idata_raw_off
    mov qword ptr [rbp - 40], rdx
    mov byte ptr  [r12 + 0x198 + 0], '.'
    mov byte ptr  [r12 + 0x198 + 1], 'i'
    mov byte ptr  [r12 + 0x198 + 2], 'd'
    mov byte ptr  [r12 + 0x198 + 3], 'a'
    mov byte ptr  [r12 + 0x198 + 4], 't'
    mov byte ptr  [r12 + 0x198 + 5], 'a'
    mov eax, dword ptr [rbp - 16]
    mov dword ptr [r12 + 0x198 + 12], eax   # VirtualAddress = idata_rva
    mov dword ptr [r12 + 0x198 + 16], PE_IDATA_RAW_SIZE
    mov dword ptr [r12 + 0x198 + 20], edx
    mov dword ptr [r12 + 0x198 + 36], 0xC0000040

    # --- Section 3: .reloc (at 0x1C0) ---
    lea r8, [rdx + PE_IDATA_RAW_SIZE]       # reloc_raw_off
    mov byte ptr  [r12 + 0x1C0 + 0], '.'
    mov byte ptr  [r12 + 0x1C0 + 1], 'r'
    mov byte ptr  [r12 + 0x1C0 + 2], 'e'
    mov byte ptr  [r12 + 0x1C0 + 3], 'l'
    mov byte ptr  [r12 + 0x1C0 + 4], 'o'
    mov byte ptr  [r12 + 0x1C0 + 5], 'c'
    mov dword ptr [r12 + 0x1C0 + 8],  PE_RELOC_VSIZE
    mov eax, dword ptr [rbp - 24]
    mov dword ptr [r12 + 0x1C0 + 12], eax   # VirtualAddress = reloc_rva
    mov dword ptr [r12 + 0x1C0 + 16], PE_RELOC_RAW_SIZE
    mov dword ptr [r12 + 0x1C0 + 20], r8d
    mov dword ptr [r12 + 0x1C0 + 36], 0x42000040

    # Write minimal valid base relocation block in .reloc
    mov dword ptr [r12 + r8 + 0], PE_TEXT_RVA
    mov dword ptr [r12 + r8 + 4], PE_RELOC_VSIZE

    # Populate .idata section (IAT + ILT + IDT + "kernel32.dll" + Hint/Names)
    mov rbx, r12
    add rbx, qword ptr [rbp - 40]           # rbx = &file[idata_raw_off]
    mov r8, qword ptr [rbp - 16]            # r8  = idata_rva

    # IDT entry 0 for kernel32.dll at PE_WIN_IDT_OFF
    lea eax, [r8d + PE_WIN_ILT_OFF]
    mov dword ptr [rbx + PE_WIN_IDT_OFF + 0], eax   # OriginalFirstThunk
    lea eax, [r8d + PE_WIN_DLL_OFF]
    mov dword ptr [rbx + PE_WIN_IDT_OFF + 12], eax  # Name
    mov dword ptr [rbx + PE_WIN_IDT_OFF + 16], r8d  # FirstThunk (IAT at +0)

    # Copy "kernel32.dll\0" at PE_WIN_DLL_OFF
    lea rdi, [rbx + PE_WIN_DLL_OFF]
    lea rsi, [rip + .Lpe_k32_dll]
    mov edx, 13
    call mem_copy

    # Build Hint/Name entries and fill IAT[i] & ILT[i] for all Win64 kernel32 imports
    lea r9, [rip + .Lpe_k32_names]
    xor r10d, r10d                          # i = 0..29
    mov r11d, PE_WIN_HNT_OFF                # cursor inside .idata
.Lpw_imp_loop:
    cmp r10d, WIN_IAT_K32_WIN64_CNT
    jae .Lpw_imp_done
    lea rax, [r8 + r11]                     # RVA of IMAGE_IMPORT_BY_NAME
    mov qword ptr [rbx + PE_WIN_IAT_OFF + r10 * 8], rax
    mov qword ptr [rbx + PE_WIN_ILT_OFF + r10 * 8], rax
    mov word ptr [rbx + r11], 0             # Hint = 0
    add r11d, 2
    mov rsi, qword ptr [r9 + r10 * 8]       # cstr name
    push r8
    push r9
    push r10
    push r11
    mov rdi, rsi
    call cstr_len
    mov rdx, rax
    inc rdx                                 # include NUL terminator
    pop r11
    push rdx
    lea rdi, [rbx + r11]
    call mem_copy
    pop rdx
    pop r10
    pop r9
    pop r8
    add r11d, edx
    add r11d, 1
    and r11d, -2                            # 2-byte align next Hint/Name entry
    inc r10d
    jmp .Lpw_imp_loop
.Lpw_imp_done:
    # Optional IDT entry 1 for ws2_32.dll (slots 32..43) when "net" helpers are used
    mov rdx, qword ptr [rip + g_used_helpers]
    test rdx, HBIT_NET_PARSE_IPV4 | HBIT_NET_TCP_LISTEN | HBIT_NET_TCP_ACCEPT | HBIT_NET_TCP_CONNECT | HBIT_NET_SEND | HBIT_NET_RECV | HBIT_NET_CLOSE | HBIT_NET_UDP_BIND | HBIT_NET_UDP_SENDTO
    jz .Lpw_ws2_done
    lea eax, [r8d + PE_WIN_ILT_OFF + 256]
    mov dword ptr [rbx + PE_WIN_IDT_OFF + 20], eax  # OriginalFirstThunk (ILT[32])
    lea eax, [r8d + PE_WIN_WS2_DLL_OFF]
    mov dword ptr [rbx + PE_WIN_IDT_OFF + 32], eax  # Name ("ws2_32.dll")
    lea eax, [r8d + 256]
    mov dword ptr [rbx + PE_WIN_IDT_OFF + 36], eax  # FirstThunk (IAT[32])
    push r8; push r11
    lea rdi, [rbx + PE_WIN_WS2_DLL_OFF]
    lea rsi, [rip + .Lpe_ws2_dll]
    mov edx, 11
    call mem_copy
    pop r11; pop r8
    lea r9, [rip + .Lpe_ws2_names]
    xor r10d, r10d
.Lpw_ws2_loop:
    cmp r10d, WIN_IAT_WS2_COUNT
    jae .Lpw_ws2_done
    lea rax, [r8 + r11]
    lea rcx, [r10 + 32]
    mov qword ptr [rbx + PE_WIN_IAT_OFF + rcx * 8], rax
    mov qword ptr [rbx + PE_WIN_ILT_OFF + rcx * 8], rax
    mov word ptr [rbx + r11], 0
    add r11d, 2
    mov rsi, qword ptr [r9 + r10 * 8]
    push r8; push r9; push r10; push r11
    mov rdi, rsi
    call cstr_len
    mov rdx, rax
    inc rdx
    pop r11
    push rdx
    lea rdi, [rbx + r11]
    call mem_copy
    pop rdx; pop r10; pop r9; pop r8
    add r11d, edx
    add r11d, 1
    and r11d, -2
    inc r10d
    jmp .Lpw_ws2_loop
.Lpw_ws2_done:
    mov dword ptr [r12 + 0x198 + 8], r11d   # .idata VirtualSize = exact bytes written

    # Copy .text machine code & .rodata at offset 0x200
    lea rdi, [r12 + PE_HDR_SIZE]
    mov rsi, qword ptr [rip + g_code_buf]
    mov rdx, r13
    call mem_copy
    test r14, r14
    jz .Lpw_done
    lea rdi, [r12 + PE_HDR_SIZE]
    add rdi, r13
    mov rsi, qword ptr [rip + g_rodata_buf]
    mov rdx, r14
    call mem_copy

.Lpw_done:
    xor eax, eax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Lpe_k32_dll:   .asciz "kernel32.dll"
.Lpe_fn_0:      .asciz "ExitProcess"
.Lpe_fn_1:      .asciz "GetStdHandle"
.Lpe_fn_2:      .asciz "WriteFile"
.Lpe_fn_3:      .asciz "CreateFileA"
.Lpe_fn_4:      .asciz "ReadFile"
.Lpe_fn_5:      .asciz "CloseHandle"
.Lpe_fn_6:      .asciz "GetFileSize"
.Lpe_fn_7:      .asciz "GetFileAttributesA"
.Lpe_fn_8:      .asciz "DeleteFileA"
.Lpe_fn_9:      .asciz "GetCommandLineA"
.Lpe_fn_10:     .asciz "GetEnvironmentVariableA"
.Lpe_fn_11:     .asciz "GetTickCount64"
.Lpe_fn_12:     .asciz "GetLastError"
.Lpe_fn_13:     .asciz "VirtualAlloc"
.Lpe_fn_14:     .asciz "VirtualFree"
.Lpe_fn_15:     .asciz "CreateDirectoryA"
.Lpe_fn_16:     .asciz "RemoveDirectoryA"
.Lpe_fn_17:     .asciz "MoveFileA"
.Lpe_fn_18:     .asciz "FindFirstFileA"
.Lpe_fn_19:     .asciz "FindNextFileA"
.Lpe_fn_20:     .asciz "FindClose"
.Lpe_fn_21:     .asciz "GetCurrentProcessId"
.Lpe_fn_22:     .asciz "Sleep"
.Lpe_fn_23:     .asciz "GetCurrentDirectoryA"
.Lpe_fn_24:     .asciz "SetCurrentDirectoryA"
.Lpe_fn_25:     .asciz "CreateProcessA"
.Lpe_fn_26:     .asciz "WaitForSingleObject"
.Lpe_fn_27:     .asciz "GetExitCodeProcess"
.Lpe_fn_28:     .asciz "CreatePipe"
.Lpe_fn_29:     .asciz "SetHandleInformation"
.Lpe_ws2_dll:   .asciz "ws2_32.dll"
.Lpe_ws_0:      .asciz "WSAStartup"
.Lpe_ws_1:      .asciz "socket"
.Lpe_ws_2:      .asciz "bind"
.Lpe_ws_3:      .asciz "listen"
.Lpe_ws_4:      .asciz "accept"
.Lpe_ws_5:      .asciz "connect"
.Lpe_ws_6:      .asciz "send"
.Lpe_ws_7:      .asciz "recv"
.Lpe_ws_8:      .asciz "closesocket"
.Lpe_ws_9:      .asciz "sendto"
.Lpe_ws_10:     .asciz "recvfrom"
.Lpe_ws_11:     .asciz "setsockopt"
.p2align 3
.Lpe_k32_names:
    .quad .Lpe_fn_0, .Lpe_fn_1, .Lpe_fn_2, .Lpe_fn_3
    .quad .Lpe_fn_4, .Lpe_fn_5, .Lpe_fn_6, .Lpe_fn_7
    .quad .Lpe_fn_8, .Lpe_fn_9, .Lpe_fn_10, .Lpe_fn_11
    .quad .Lpe_fn_12, .Lpe_fn_13, .Lpe_fn_14, .Lpe_fn_15
    .quad .Lpe_fn_16, .Lpe_fn_17, .Lpe_fn_18, .Lpe_fn_19
    .quad .Lpe_fn_20, .Lpe_fn_21, .Lpe_fn_22, .Lpe_fn_23
    .quad .Lpe_fn_24, .Lpe_fn_25, .Lpe_fn_26, .Lpe_fn_27
    .quad .Lpe_fn_28, .Lpe_fn_29
.Lpe_ws2_names:
    .quad .Lpe_ws_0, .Lpe_ws_1, .Lpe_ws_2, .Lpe_ws_3
    .quad .Lpe_ws_4, .Lpe_ws_5, .Lpe_ws_6, .Lpe_ws_7
    .quad .Lpe_ws_8, .Lpe_ws_9, .Lpe_ws_10, .Lpe_ws_11
