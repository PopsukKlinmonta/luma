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

    # data_vsize = max(UEFI_DATA_SIZE + 64, g_bss_size) so EDK2 zeroes the trailing
    # arena header read by UEFI_ARENA_ALLOC / UEFI_FREE_EXIT_SLABS even when g_bss_size == 0.
    mov rax, qword ptr [rip + g_bss_size]
    cmp rax, UEFI_DATA_SIZE + 64
    jae 2f
    mov eax, UEFI_DATA_SIZE + 64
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
.equ PE_IDATA_RAW_SIZE, 0x1000  # space for the fixed runtime imports
.equ PE_FIXED_SLOTS,    WIN_IAT_WSA_STARTUP + WIN_IAT_WS2_COUNT + 1
.equ PE_DESC_SIZE,      20
.equ PE_NET_BITS, HBIT_NET_PARSE_IPV4 | HBIT_NET_TCP_LISTEN | HBIT_NET_TCP_ACCEPT | HBIT_NET_TCP_CONNECT | HBIT_NET_SEND | HBIT_NET_RECV | HBIT_NET_CLOSE | HBIT_NET_UDP_BIND | HBIT_NET_UDP_SENDTO

.macro PE_TEST_NET
    test qword ptr [rip + g_used_helpers], PE_NET_BITS
    jnz 91f
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_WAIT | HBIT2_NET_RECV_BYTES
91:
.endm

SEC_BSS
.p2align 3
# At most one function and one terminating NULL per declaration.
pe_extra_imports: .quad 0
pe_slot_bytes:    .long 0
pe_desc_bytes:    .long 0
pe_name_bytes:    .long 0

SEC_TEXT
# Return the DLL token for FnSym rdi, or zero for an unqualified C extern.
pe_dll_token:
    mov eax, dword ptr [rdi + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_D]
    ret

# Assign slots before resolving RIP-relative calls. Only emitted calls mark
# their declaration pending (-1); unused declarations create no dependencies.
.global pe64_plan_imports
pe64_plan_imports:
    push rbx; push r12; push r13; push r14; push r15
    cmp qword ptr [rip + pe_extra_imports], 0
    jne 1f
    mov rdi, (FN_BUF_CAP / FN_SIZE) * 16
    call sys_mmap_anon
    mov qword ptr [rip + pe_extra_imports], rax
1:  mov dword ptr [rip + pe_slot_bytes], 0
    mov dword ptr [rip + pe_desc_bytes], 0
    mov dword ptr [rip + pe_name_bytes], 0
    mov r12, qword ptr [rip + g_fns]
    mov r13, qword ptr [rip + g_fn_count]
    shl r13, FN_SHIFT
    add r13, r12
    # Reuse the runtime's existing kernel32 slots, including for extern "C".
.Lpp_fixed:
    cmp r12, r13
    jae .Lpp_groups
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Lpp_fixed_next
    cmp dword ptr [r12 + FN_OFF_CODE_OFF], -1
    jne .Lpp_fixed_next
    mov rdi, r12
    call pe_dll_token
    mov r15, rax
    test rax, rax
    jz .Lpp_find
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    inc rdi
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    sub esi, 2
    lea rdx, [rip + .Lpe_k32_dll]
    call slice_eq_cstr
    test eax, eax
    jz .Lpp_fixed_next
.Lpp_find:
    xor ebx, ebx
    lea r14, [rip + .Lpe_k32_names]
.Lpp_search:
    mov rdi, qword ptr [r12 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r12 + FN_OFF_NAME_LEN]
    mov rdx, qword ptr [r14 + rbx * 8]
    call slice_eq_cstr
    test eax, eax
    jnz .Lpp_found
    inc ebx
    cmp ebx, WIN_IAT_K32_WIN64_CNT
    jb .Lpp_search
    test r15, r15
    jnz .Lpp_fixed_next
    mov edi, dword ptr [r12 + FN_OFF_DEF_TOK]
    lea rsi, [rip + .Lpe_import_code]
    lea rdx, [rip + .Lpe_missing_dll]
    lea rcx, [rip + .Lpe_missing_cause]
    lea r8, [rip + .Lpe_missing_help]
    call diag_report
    mov rax, -1
    jmp .Lpp_ret
.Lpp_found:
    mov dword ptr [r12 + FN_OFF_CODE_OFF], ebx
.Lpp_fixed_next:
    add r12, FN_SIZE
    jmp .Lpp_fixed

.Lpp_groups:
    mov r12, qword ptr [rip + g_fns]
    xor r14d, r14d
.Lpp_group:
    cmp r12, r13
    jae .Lpp_done
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Lpp_next
    cmp dword ptr [r12 + FN_OFF_CODE_OFF], -1
    jne .Lpp_next
    mov rdi, r12
    call pe_dll_token
    mov r15, rax
    add dword ptr [rip + pe_desc_bytes], PE_DESC_SIZE
    mov eax, dword ptr [r15 + TOK_OFF_LEN]  # minus quotes, plus NUL and alignment
    and eax, -2
    add dword ptr [rip + pe_name_bytes], eax
    mov rbx, r12
    jmp .Lpp_append
.Lpp_member:
    cmp rbx, r13
    jae .Lpp_end_group
    test dword ptr [rbx + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Lpp_next_member
    cmp dword ptr [rbx + FN_OFF_CODE_OFF], -1
    jne .Lpp_next_member
    mov rdi, rbx
    call pe_dll_token
    mov rdi, qword ptr [r15 + TOK_OFF_PTR]
    mov esi, dword ptr [r15 + TOK_OFF_LEN]
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    call slice_eq
    test eax, eax
    jz .Lpp_next_member
.Lpp_append:
    mov rax, qword ptr [rip + pe_extra_imports]
    mov qword ptr [rax + r14 * 8], rbx
    lea eax, [r14 + PE_FIXED_SLOTS]
    mov dword ptr [rbx + FN_OFF_CODE_OFF], eax
    inc r14d
    mov eax, dword ptr [rbx + FN_OFF_NAME_LEN]
    add eax, 4                              # 2-byte hint, NUL and alignment
    and eax, -2
    add dword ptr [rip + pe_name_bytes], eax
.Lpp_next_member:
    add rbx, FN_SIZE
    jmp .Lpp_member
.Lpp_end_group:
    mov rax, qword ptr [rip + pe_extra_imports]
    mov qword ptr [rax + r14 * 8], 0
    inc r14d
.Lpp_next:
    add r12, FN_SIZE
    jmp .Lpp_group
.Lpp_done:
    shl r14d, 3
    mov dword ptr [rip + pe_slot_bytes], r14d
    xor eax, eax
.Lpp_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

.global pe32plus_win64_emit
pe32plus_win64_emit:
    push rbp
    mov rbp, rsp
    sub rsp, 56                             # locals: [rbp-8]=data_rva, [rbp-16]=idata_rva, [rbp-24]=reloc_rva, [rbp-32]=data_vsize, [rbp-40]=idata_raw_off, [rbp-48]=idata_raw_size, [rbp-56]=idata_vsize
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

    # idata_rva = data_rva + data_vsize; idata_raw_off = 0x200 + text_raw + 0x200
    lea r9, [r8 + rax]
    mov qword ptr [rbp - 16], r9            # idata_rva
    lea rdx, [r15 + PE_HDR_SIZE + PE_DATA_RAW_SIZE]
    mov qword ptr [rbp - 40], rdx           # idata_raw_off

    # Upper-bound total size for OUT_BUF_CAP check and zeroing before emitting .idata.
    mov eax, dword ptr [rip + pe_slot_bytes]
    lea eax, [rax * 2 + PE_IDATA_RAW_SIZE + PE_FILE_ALIGN - 1]
    add eax, dword ptr [rip + pe_desc_bytes]
    add eax, dword ptr [rip + pe_name_bytes]
    and eax, -PE_FILE_ALIGN
    lea rax, [rdx + rax + PE_RELOC_RAW_SIZE]
    cmp rax, OUT_BUF_CAP
    ja .Lpw_too_large

    mov rdi, r12
    mov rsi, rax
    call mem_zero

    # Emit .idata first so VirtualSize, SizeOfRawData, reloc_rva and SizeOfImage
    # all derive from the exact emitted byte count (no virtual-page gap before .reloc).
    mov rdi, qword ptr [rbp - 40]
    add rdi, r12
    mov esi, dword ptr [rbp - 16]
    call pe64_emit_imports
    mov qword ptr [rbp - 56], rax           # exact .idata VirtualSize
    lea rcx, [rax + PE_FILE_ALIGN - 1]
    and rcx, -PE_FILE_ALIGN
    mov qword ptr [rbp - 48], rcx           # exact .idata SizeOfRawData
    lea r10, [rax + PE_SECT_ALIGN - 1]
    and r10, -PE_SECT_ALIGN                 # align_up(VirtualSize, 0x1000) == align_up(SizeOfRawData, 0x1000)
    add r10, qword ptr [rbp - 16]           # reloc_rva
    mov qword ptr [rbp - 24], r10
    lea r11, [r10 + PE_SECT_ALIGN]          # SizeOfImage

    mov rax, qword ptr [rbp - 40]
    add rax, rcx
    add rax, PE_RELOC_RAW_SIZE
    mov qword ptr [rip + g_out_len], rax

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
    mov eax, dword ptr [rbp - 48]
    add eax, PE_DATA_RAW_SIZE + PE_RELOC_RAW_SIZE
    mov dword ptr [r12 + 0x60], eax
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
    mov ecx, dword ptr [rip + pe_slot_bytes]
    lea ecx, [rax + rcx * 2 + PE_FIXED_SLOTS * 16]
    mov dword ptr [r12 + 0xD0], ecx
    mov ecx, 40                             # 2 descriptors (kernel32.dll + null)
    mov r8d, (WIN_IAT_K32_WIN64_CNT + 1) * 8
    PE_TEST_NET
    jz 3f
    mov ecx, 60                             # 3 descriptors (kernel32.dll + ws2_32.dll + null)
    mov r8d, (WIN_IAT_WSA_STARTUP + WIN_IAT_WS2_COUNT + 1) * 8
3:  add ecx, dword ptr [rip + pe_desc_bytes]
    mov dword ptr [r12 + 0xD4], ecx
    mov edx, dword ptr [rip + pe_slot_bytes]
    test edx, edx
    jz 4f
    lea r8d, [rdx + PE_FIXED_SLOTS * 8]
4:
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
    mov rdx, qword ptr [rbp - 40]           # idata_raw_off
    mov byte ptr  [r12 + 0x198 + 0], '.'
    mov byte ptr  [r12 + 0x198 + 1], 'i'
    mov byte ptr  [r12 + 0x198 + 2], 'd'
    mov byte ptr  [r12 + 0x198 + 3], 'a'
    mov byte ptr  [r12 + 0x198 + 4], 't'
    mov byte ptr  [r12 + 0x198 + 5], 'a'
    mov eax, dword ptr [rbp - 56]
    mov dword ptr [r12 + 0x198 + 8],  eax   # VirtualSize = exact .idata bytes used
    mov eax, dword ptr [rbp - 16]
    mov dword ptr [r12 + 0x198 + 12], eax   # VirtualAddress = idata_rva
    mov eax, dword ptr [rbp - 48]
    mov dword ptr [r12 + 0x198 + 16], eax   # SizeOfRawData = align_up(VirtualSize, 0x200)
    mov dword ptr [r12 + 0x198 + 20], edx
    mov dword ptr [r12 + 0x198 + 36], 0xC0000040

    # --- Section 3: .reloc (at 0x1C0) ---
    mov r8, qword ptr [rbp - 48]
    add r8, rdx                             # reloc_raw_off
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
.Lpw_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
.Lpw_too_large:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lpe_too_large]
    call write_cstr
    mov rax, -1
    jmp .Lpw_ret

# pe64_emit_imports(rdi=zeroed .idata, esi=RVA) -> eax (bytes used)
# Layout: contiguous IAT, matching ILT, descriptors, DLL names and hint/names.
pe64_emit_imports:
    push rbx; push r12; push r13; push r14; push r15
    mov rbx, rdi
    mov r12d, esi
    mov r13d, dword ptr [rip + pe_slot_bytes]
    add r13d, PE_FIXED_SLOTS * 8             # ILT offset
    lea r14, [rbx + r13 * 2]                 # next descriptor
    mov r10d, dword ptr [rip + pe_desc_bytes]
    lea r10d, [r10 + r13 * 2 + 0x40]         # reserve 3 fixed descriptors
    mov r15d, r10d                           # next name offset
    xor edx, edx
    lea rsi, [rip + .Lpe_k32_dll]
    mov ecx, 12
    call .Lpw_dll
    PE_TEST_NET
    jz 1f
    lea r15d, [r10 + 16]
    mov edx, WIN_IAT_WSA_STARTUP
    lea rsi, [rip + .Lpe_ws2_dll]
    mov ecx, 10
    call .Lpw_dll
1:  lea r15d, [r10 + 32]
    xor edx, edx
    lea r9, [rip + .Lpe_k32_names]
    mov r10d, WIN_IAT_K32_WIN64_CNT
    call .Lpw_fixed_names
    PE_TEST_NET
    jz .Lpw_extra
    mov edx, WIN_IAT_WSA_STARTUP
    lea r9, [rip + .Lpe_ws2_names]
    mov r10d, WIN_IAT_WS2_COUNT
    call .Lpw_fixed_names
.Lpw_extra:
    mov r9, qword ptr [rip + pe_extra_imports]
    xor r10d, r10d
    mov edx, PE_FIXED_SLOTS
.Lpw_group:
    cmp r10d, dword ptr [rip + pe_slot_bytes]
    jae .Lpw_mirror
    mov rdi, qword ptr [r9 + r10]
    call pe_dll_token
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    inc rsi
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    sub ecx, 2
    call .Lpw_dll
.Lpw_member:
    mov rax, qword ptr [r9 + r10]
    add r10d, 8
    test rax, rax
    jz .Lpw_end_group
    mov rsi, qword ptr [rax + FN_OFF_NAME_PTR]
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    call .Lpw_symbol
    inc edx
    jmp .Lpw_member
.Lpw_end_group:
    inc edx                                  # NULL thunk
    jmp .Lpw_group
.Lpw_mirror:
    lea rdi, [rbx + r13]
    mov rsi, rbx
    mov edx, r13d
    call mem_copy
    mov eax, r15d
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

.Lpw_fixed_names:
    mov rsi, qword ptr [r9]
    mov rdi, rsi
    call cstr_len
    mov ecx, eax
    call .Lpw_symbol
    inc edx
    add r9, 8
    dec r10d
    jnz .Lpw_fixed_names
    ret

# edx = slot, rsi:ecx = name without NUL. The pre-zeroed buffer supplies
# hint words, string terminators, padding and the final empty descriptor.
.Lpw_dll:
    lea eax, [r12 + rdx * 8]
    mov dword ptr [r14 + 16], eax            # FirstThunk
    add eax, r13d
    mov dword ptr [r14], eax                 # OriginalFirstThunk
    lea eax, [r12 + r15]
    mov dword ptr [r14 + 12], eax            # Name
    add r14, PE_DESC_SIZE
    jmp .Lpw_name
.Lpw_symbol:
    lea eax, [r12 + r15]
    mov qword ptr [rbx + rdx * 8], rax
    add r15d, 2                              # Hint
.Lpw_name:
    lea rdi, [rbx + r15]
    lea r15d, [r15 + rcx + 2]
    and r15d, -2
    rep movsb
    ret

SEC_RODATA
.Lpe_import_code: .asciz "E0501"
.Lpe_missing_dll: .asciz "missing DLL name for Windows extern"
.Lpe_missing_cause: .asciz "only built-in kernel32 imports can omit the DLL name"
.Lpe_missing_help: .asciz "name the DLL, e.g. extern \"kernel32.dll\" function GetCurrentThreadId(): u32;"
.Lpe_too_large: .asciz "error: Windows executable exceeds the output buffer size\n"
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
.Lpe_fn_11:     .asciz "GetSystemTimeAsFileTime"
.Lpe_fn_12:     .asciz "GetLastError"
.Lpe_fn_13:     .asciz "VirtualAlloc"
.Lpe_fn_14:     .asciz "VirtualFree"
.Lpe_fn_15:     .asciz "CreateDirectoryA"
.Lpe_fn_16:     .asciz "RemoveDirectoryA"
.Lpe_fn_17:     .asciz "MoveFileExA"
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
.Lpe_fn_30:     .asciz "GetCommandLineW"
.Lpe_fn_31:     .asciz "WideCharToMultiByte"
.Lpe_fn_32:     .asciz "MultiByteToWideChar"
.Lpe_fn_33:     .asciz "CreateFileW"
.Lpe_fn_34:     .asciz "GetFileAttributesW"
.Lpe_fn_35:     .asciz "DeleteFileW"
.Lpe_fn_36:     .asciz "CreateDirectoryW"
.Lpe_fn_37:     .asciz "RemoveDirectoryW"
.Lpe_fn_38:     .asciz "MoveFileExW"
.Lpe_fn_39:     .asciz "FindFirstFileW"
.Lpe_fn_40:     .asciz "FindNextFileW"
.Lpe_fn_41:     .asciz "GetCurrentDirectoryW"
.Lpe_fn_42:     .asciz "SetCurrentDirectoryW"
.Lpe_fn_43:     .asciz "CreateThread"
.Lpe_fn_44:     .asciz "CreateEventA"
.Lpe_fn_45:     .asciz "SetEvent"
.Lpe_fn_46:     .asciz "ResetEvent"
.Lpe_fn_47:     .asciz "GetEnvironmentVariableW"
.Lpe_fn_48:     .asciz "CreateProcessW"
.Lpe_fn_49:     .asciz "SetConsoleOutputCP"
.Lpe_fn_50:     .asciz "QueryPerformanceCounter"
.Lpe_fn_51:     .asciz "QueryPerformanceFrequency"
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
.Lpe_ws_12:     .asciz "WSAPoll"

SEC_RELRO
.p2align 3
.Lpe_k32_names:
    .quad .Lpe_fn_0, .Lpe_fn_1, .Lpe_fn_2, .Lpe_fn_3
    .quad .Lpe_fn_4, .Lpe_fn_5, .Lpe_fn_6, .Lpe_fn_7
    .quad .Lpe_fn_8, .Lpe_fn_9, .Lpe_fn_10, .Lpe_fn_11
    .quad .Lpe_fn_12, .Lpe_fn_13, .Lpe_fn_14, .Lpe_fn_15
    .quad .Lpe_fn_16, .Lpe_fn_17, .Lpe_fn_18, .Lpe_fn_19
    .quad .Lpe_fn_20, .Lpe_fn_21, .Lpe_fn_22, .Lpe_fn_23
    .quad .Lpe_fn_24, .Lpe_fn_25, .Lpe_fn_26, .Lpe_fn_27
    .quad .Lpe_fn_28, .Lpe_fn_29, .Lpe_fn_30, .Lpe_fn_31
    .quad .Lpe_fn_32, .Lpe_fn_33, .Lpe_fn_34, .Lpe_fn_35
    .quad .Lpe_fn_36, .Lpe_fn_37, .Lpe_fn_38, .Lpe_fn_39
    .quad .Lpe_fn_40, .Lpe_fn_41, .Lpe_fn_42
    .quad .Lpe_fn_43, .Lpe_fn_44, .Lpe_fn_45, .Lpe_fn_46
    .quad .Lpe_fn_47, .Lpe_fn_48, .Lpe_fn_49, .Lpe_fn_50, .Lpe_fn_51
.Lpe_ws2_names:
    .quad .Lpe_ws_0, .Lpe_ws_1, .Lpe_ws_2, .Lpe_ws_3
    .quad .Lpe_ws_4, .Lpe_ws_5, .Lpe_ws_6, .Lpe_ws_7
    .quad .Lpe_ws_8, .Lpe_ws_9, .Lpe_ws_10, .Lpe_ws_11, .Lpe_ws_12
