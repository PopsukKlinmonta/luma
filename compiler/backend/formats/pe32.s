# compiler/backend/formats/pe32.s - Direct Windows 32-bit x86 & ARM32 (ARMNT) PE32 (.exe) Emitter
# Produces a standalone Windows 32-bit Console PE32 executable:
#   - TARGET_WINDOWS_X86:   IMAGE_FILE_MACHINE_I386  (0x014C)
#   - TARGET_WINDOWS_ARM32: IMAGE_FILE_MACHINE_ARMNT (0x01C4, Thumb-2)
#   - ImageBase = 0x00400000 (ASLR DYNAMIC_BASE enabled with real .reloc fixups)
#   - Section 0 (.text):  RVA 0x1000, RX — machine code (g_code_buf) + rodata (g_rodata_buf)
#   - Section 1 (.data):  RVA data_rva, RW — zero-initialized runtime/CLI state (.bss)
#   - Section 2 (.idata): RVA idata_rva, RW — 32-bit IAT + ILT + IDT + 31 kernel32.dll Hint/Names
#   - Section 3 (.reloc): RVA reloc_rva, R|Discardable — PE32 base relocation blocks
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ PE32_SECT_ALIGN,     0x1000
.equ PE32_FILE_ALIGN,     0x200
.equ PE32_HDR_SIZE,       0x200
.equ PE32_IMAGE_BASE,     0x00400000
.equ PE32_TEXT_RVA,       0x1000
.equ PE32_DATA_RAW_SIZE,  0x200
.equ PE32_IDATA_RAW_SIZE, 0x600

# .idata internal layout (32-bit thunks: 4 bytes per slot)
.equ PE32_IAT_OFF,        0x000   # 32 * 4 = 128B (slots 0..30 kernel32, slot 31 NULL)
.equ PE32_ILT_OFF,        0x080   # 32 * 4 = 128B (mirrors IAT)
.equ PE32_IDT_OFF,        0x100   # 2 * 20 = 40B (kernel32.dll + NULL)
.equ PE32_DLL_OFF,        0x130   # "kernel32.dll\0"
.equ PE32_HNT_OFF,        0x140   # Hint/Name entries (~520B -> fits inside 0x600)

SEC_TEXT

# pe32_build_reloc(rdi=dst_or_null) -> rax (byte size of .reloc blocks)
# Collects every absolute-address patch in g_patches into 4 KiB-page
# IMAGE_BASE_RELOCATION blocks (HIGHLOW=3 for x86, THUMB_MOV32=7 for ARMNT).
pe32_build_reloc:
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rbx, rdi                                # dst (0 = count only)
    xor r12d, r12d                              # out_pos
    mov r13, -1                                 # cur_block_off (-1 = none open)
    xor r14d, r14d                              # cur_page_rva
    mov r15d, 0x3000                            # IMAGE_REL_BASED_HIGHLOW << 12
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM32
    jne 1f
    mov r15d, 0x7000                            # IMAGE_REL_BASED_THUMB_MOV32 << 12
1:
    xor r8d, r8d                                # patch index
    mov r9, qword ptr [rip + g_patch_count]
    mov r10, qword ptr [rip + g_patches]
    mov r11, qword ptr [rip + g_code_buf]

.Lp32r_loop:
    cmp r8, r9
    jae .Lp32r_end
    mov rax, r8
    shl rax, PATCH_SHIFT
    add rax, r10
    mov edx, dword ptr [rax + PATCH_OFF_KIND]
    mov ecx, dword ptr [rax + PATCH_OFF_CODE]

    cmp edx, PATCH_RODATA; je .Lp32r_emit
    cmp edx, PATCH_BSS;    je .Lp32r_emit
    cmp edx, PATCH_IAT;    je .Lp32r_emit
    cmp edx, PATCH_CALL_FN; jne .Lp32r_next

    # PATCH_CALL_FN is absolute only for function-pointer loads (not relative call/BL)
    cmp r15d, 0x7000
    je .Lp32r_chk_arm_fn
    test ecx, ecx
    jz .Lp32r_next
    cmp byte ptr [r11 + rcx - 1], 0xB8          # mov eax, fn_ptr
    jne .Lp32r_next
    jmp .Lp32r_emit

.Lp32r_chk_arm_fn:
    movzx eax, word ptr [r11 + rcx]
    and eax, 0xFBF0
    cmp eax, 0xF240                             # Thumb-2 MOVW
    jne .Lp32r_next
    test word ptr [r11 + rcx + 2], 0x8000       # bit 15 = 0 for MOVW (1 for BL)
    jnz .Lp32r_next

.Lp32r_emit:
    lea eax, [ecx + PE32_TEXT_RVA]              # rva = 0x1000 + code_off
    mov edx, eax
    and edx, -PE32_SECT_ALIGN                   # page_rva = rva & ~0xFFF
    and eax, PE32_SECT_ALIGN - 1                # page_off = rva & 0xFFF

    cmp r13, -1
    je .Lp32r_open_block
    cmp edx, r14d
    je .Lp32r_add_entry

    # Close current block (pad to 4-byte multiple, fill header)
    mov rcx, r12
    sub rcx, r13
    test rcx, 2
    jz 2f
    test rbx, rbx
    jz 3f
    mov word ptr [rbx + r12], 0                 # IMAGE_REL_BASED_ABSOLUTE pad
3:  add r12, 2
    add rcx, 2
2:  test rbx, rbx
    jz .Lp32r_open_block
    mov dword ptr [rbx + r13 + 0], r14d         # VirtualAddress = cur_page_rva
    mov dword ptr [rbx + r13 + 4], ecx          # SizeOfBlock

.Lp32r_open_block:
    mov r13, r12
    mov r14d, edx
    add r12, 8                                  # reserve IMAGE_BASE_RELOCATION header

.Lp32r_add_entry:
    or eax, r15d                                # (type << 12) | page_off
    test rbx, rbx
    jz 4f
    mov word ptr [rbx + r12], ax
4:  add r12, 2

.Lp32r_next:
    inc r8
    jmp .Lp32r_loop

.Lp32r_end:
    cmp r13, -1
    je .Lp32r_check_empty
    mov rcx, r12
    sub rcx, r13
    test rcx, 2
    jz 5f
    test rbx, rbx
    jz 6f
    mov word ptr [rbx + r12], 0
6:  add r12, 2
    add rcx, 2
5:  test rbx, rbx
    jz .Lp32r_done
    mov dword ptr [rbx + r13 + 0], r14d
    mov dword ptr [rbx + r13 + 4], ecx
    jmp .Lp32r_done

.Lp32r_check_empty:
    test r12, r12
    jnz .Lp32r_done
    test rbx, rbx
    jz 7f
    mov dword ptr [rbx + 0], PE32_TEXT_RVA
    mov dword ptr [rbx + 4], 12
    mov dword ptr [rbx + 8], 0
7:  mov r12d, 12

.Lp32r_done:
    mov rax, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# pe32_win32_emit() -> writes PE32 .exe into g_out_buf, sets g_out_len, returns 0
.global pe32_win32_emit
pe32_win32_emit:
    push rbp
    mov rbp, rsp
    sub rsp, 72                     # [rbp-8]=data_rva, -16=idata_rva, -24=data_vsize, -32=idata_raw_off, -40=reloc_rva, -48=reloc_vsize, -56=reloc_raw, -64=reloc_raw_off, -72=size_of_image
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
    lea r15, [rbx + PE32_FILE_ALIGN - 1]
    and r15, -PE32_FILE_ALIGN

    # data_rva = 0x1000 + align_up(text_vsize, 0x1000)
    lea r8, [rbx + PE32_SECT_ALIGN - 1]
    and r8, -PE32_SECT_ALIGN
    add r8, PE32_TEXT_RVA
    mov qword ptr [rbp - 8], r8

    # data_vsize = max(0x1000, align_up(g_bss_size + 64, 0x1000))
    mov rax, qword ptr [rip + g_bss_size]
    add rax, 64 + PE32_SECT_ALIGN - 1
    and rax, -PE32_SECT_ALIGN
    cmp rax, PE32_SECT_ALIGN
    jae 2f
    mov eax, PE32_SECT_ALIGN
2:  mov qword ptr [rbp - 24], rax

    # idata_rva = data_rva + data_vsize; reloc_rva = idata_rva + 0x1000
    lea r9, [r8 + rax]
    mov qword ptr [rbp - 16], r9
    lea r10, [r9 + PE32_SECT_ALIGN]
    mov qword ptr [rbp - 40], r10

    # Pass 1: compute .reloc byte size, raw size, and SizeOfImage
    xor edi, edi
    call pe32_build_reloc
    mov qword ptr [rbp - 48], rax               # reloc_vsize
    lea rcx, [rax + PE32_FILE_ALIGN - 1]
    and rcx, -PE32_FILE_ALIGN
    mov qword ptr [rbp - 56], rcx               # reloc_raw
    lea r11, [rax + PE32_SECT_ALIGN - 1]
    and r11, -PE32_SECT_ALIGN
    add r11, qword ptr [rbp - 40]
    mov qword ptr [rbp - 72], r11               # SizeOfImage

    # Total file size = 0x200 + text_raw + 0x200 (.data) + 0x600 (.idata) + reloc_raw
    lea rax, [r15 + PE32_HDR_SIZE + PE32_DATA_RAW_SIZE + PE32_IDATA_RAW_SIZE]
    add rax, rcx
    mov qword ptr [rip + g_out_len], rax

    mov rdi, r12
    mov rsi, rax
    call mem_zero

    # --- DOS Header (64 bytes at 0x00) ---
    mov word ptr  [r12 + 0x00], 0x5A4D          # "MZ"
    mov dword ptr [r12 + 0x3C], 0x40            # e_lfanew = 64

    # --- PE Signature (4 bytes at 0x40) ---
    mov dword ptr [r12 + 0x40], 0x00004550      # "PE\0\0"

    # --- COFF File Header (20 bytes at 0x44) ---
    mov eax, 0x014C                             # Machine = IMAGE_FILE_MACHINE_I386
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM32
    jne 3f
    mov eax, 0x01C4                             # Machine = IMAGE_FILE_MACHINE_ARMNT (Thumb-2)
3:  mov word ptr  [r12 + 0x44], ax
    mov word ptr  [r12 + 0x46], 4               # NumberOfSections = 4 (.text, .data, .idata, .reloc)
    mov word ptr  [r12 + 0x54], 224             # SizeOfOptionalHeader = 0xE0 (PE32)
    mov word ptr  [r12 + 0x56], 0x0102          # EXECUTABLE_IMAGE | 32BIT_MACHINE (relocs present)

    # --- PE32 Optional Header (224 bytes at 0x58..0x137) ---
    mov word ptr  [r12 + 0x58], 0x010B          # Magic = PE32
    mov byte ptr  [r12 + 0x5A], LUMA_VER_MAJOR
    mov byte ptr  [r12 + 0x5B], LUMA_VER_MINOR
    mov dword ptr [r12 + 0x5C], r15d            # SizeOfCode = text_raw
    mov eax, dword ptr [rbp - 56]
    add eax, PE32_DATA_RAW_SIZE + PE32_IDATA_RAW_SIZE
    mov dword ptr [r12 + 0x60], eax             # SizeOfInitializedData
    mov dword ptr [r12 + 0x68], PE32_TEXT_RVA   # AddressOfEntryPoint = 0x1000
    mov dword ptr [r12 + 0x6C], PE32_TEXT_RVA   # BaseOfCode = 0x1000
    mov eax, dword ptr [rbp - 8]
    mov dword ptr [r12 + 0x70], eax             # BaseOfData = data_rva
    mov dword ptr [r12 + 0x74], PE32_IMAGE_BASE # ImageBase = 0x00400000
    mov dword ptr [r12 + 0x78], PE32_SECT_ALIGN # SectionAlignment = 0x1000
    mov dword ptr [r12 + 0x7C], PE32_FILE_ALIGN # FileAlignment = 0x200
    mov ax, 6
    xor ecx, ecx
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM32
    jne 4f
    mov ax, 6                                   # Windows RT / 10 ARMNT = 6.2
    mov cx, 2
4:  mov word ptr  [r12 + 0x80], ax              # MajorOperatingSystemVersion
    mov word ptr  [r12 + 0x82], cx              # MinorOperatingSystemVersion
    mov word ptr  [r12 + 0x88], ax              # MajorSubsystemVersion
    mov word ptr  [r12 + 0x8A], cx              # MinorSubsystemVersion
    mov eax, dword ptr [rbp - 72]
    mov dword ptr [r12 + 0x90], eax             # SizeOfImage
    mov dword ptr [r12 + 0x94], PE32_HDR_SIZE   # SizeOfHeaders = 0x200
    mov word ptr  [r12 + 0x9C], 3               # Subsystem = IMAGE_SUBSYSTEM_WINDOWS_CUI
    mov word ptr  [r12 + 0x9E], 0x8140          # DYNAMIC_BASE | NX_COMPAT | TERMINAL_SERVER_AWARE
    mov dword ptr [r12 + 0xA0], 0x400000        # SizeOfStackReserve = 4 MiB
    mov dword ptr [r12 + 0xA4], 0x10000         # SizeOfStackCommit  = 64 KiB
    mov dword ptr [r12 + 0xA8], 0x100000        # SizeOfHeapReserve  = 1 MiB
    mov dword ptr [r12 + 0xAC], 0x1000          # SizeOfHeapCommit   = 4 KiB
    mov dword ptr [r12 + 0xB4], 16              # NumberOfRvaAndSizes = 16

    # DataDirectory[1] (Import Table) at 0xB8 + 8 = 0xC0
    mov eax, dword ptr [rbp - 16]               # idata_rva
    lea ecx, [eax + PE32_IDT_OFF]
    mov dword ptr [r12 + 0xC0], ecx
    mov dword ptr [r12 + 0xC4], 40              # 2 descriptors (kernel32 + NULL)
    # DataDirectory[5] (Base Relocation Table) at 0xB8 + 5*8 = 0xE0
    mov ecx, dword ptr [rbp - 40]               # reloc_rva
    mov dword ptr [r12 + 0xE0], ecx
    mov ecx, dword ptr [rbp - 48]               # reloc_vsize
    mov dword ptr [r12 + 0xE4], ecx
    # DataDirectory[12] (IAT) at 0xB8 + 12*8 = 0x118
    mov dword ptr [r12 + 0x118], eax            # idata_rva + 0
    mov dword ptr [r12 + 0x11C], (WIN_IAT_PE32_CNT + 1) * 4  # Include the null slot

    # --- Section Header 0: .text (at 0x138) ---
    mov byte ptr  [r12 + 0x138 + 0], 46         # '.'
    mov byte ptr  [r12 + 0x138 + 1], 116        # 't'
    mov byte ptr  [r12 + 0x138 + 2], 101        # 'e'
    mov byte ptr  [r12 + 0x138 + 3], 120        # 'x'
    mov byte ptr  [r12 + 0x138 + 4], 116        # 't'
    mov dword ptr [r12 + 0x138 + 8],  ebx
    mov dword ptr [r12 + 0x138 + 12], PE32_TEXT_RVA
    mov dword ptr [r12 + 0x138 + 16], r15d
    mov dword ptr [r12 + 0x138 + 20], PE32_HDR_SIZE
    mov dword ptr [r12 + 0x138 + 36], 0x60000020

    # --- Section Header 1: .data (at 0x160) ---
    lea rcx, [r15 + PE32_HDR_SIZE]              # data_raw_off
    mov byte ptr  [r12 + 0x160 + 0], 46         # '.'
    mov byte ptr  [r12 + 0x160 + 1], 100        # 'd'
    mov byte ptr  [r12 + 0x160 + 2], 97         # 'a'
    mov byte ptr  [r12 + 0x160 + 3], 116        # 't'
    mov byte ptr  [r12 + 0x160 + 4], 97         # 'a'
    mov eax, dword ptr [rbp - 24]
    mov dword ptr [r12 + 0x160 + 8],  eax       # VirtualSize = data_vsize
    mov eax, dword ptr [rbp - 8]
    mov dword ptr [r12 + 0x160 + 12], eax       # VirtualAddress = data_rva
    mov dword ptr [r12 + 0x160 + 16], PE32_DATA_RAW_SIZE
    mov dword ptr [r12 + 0x160 + 20], ecx
    mov dword ptr [r12 + 0x160 + 36], 0xC0000040

    # --- Section Header 2: .idata (at 0x188) ---
    lea rdx, [rcx + PE32_DATA_RAW_SIZE]         # idata_raw_off
    mov qword ptr [rbp - 32], rdx
    mov byte ptr  [r12 + 0x188 + 0], 46         # '.'
    mov byte ptr  [r12 + 0x188 + 1], 105        # 'i'
    mov byte ptr  [r12 + 0x188 + 2], 100        # 'd'
    mov byte ptr  [r12 + 0x188 + 3], 97         # 'a'
    mov byte ptr  [r12 + 0x188 + 4], 116        # 't'
    mov byte ptr  [r12 + 0x188 + 5], 97         # 'a'
    mov eax, dword ptr [rbp - 16]
    mov dword ptr [r12 + 0x188 + 12], eax       # VirtualAddress = idata_rva
    mov dword ptr [r12 + 0x188 + 16], PE32_IDATA_RAW_SIZE
    mov dword ptr [r12 + 0x188 + 20], edx
    mov dword ptr [r12 + 0x188 + 36], 0xC0000040

    # --- Section Header 3: .reloc (at 0x1B0) ---
    lea r8, [rdx + PE32_IDATA_RAW_SIZE]         # reloc_raw_off
    mov qword ptr [rbp - 64], r8
    mov byte ptr  [r12 + 0x1B0 + 0], 46         # '.'
    mov byte ptr  [r12 + 0x1B0 + 1], 114        # 'r'
    mov byte ptr  [r12 + 0x1B0 + 2], 101        # 'e'
    mov byte ptr  [r12 + 0x1B0 + 3], 108        # 'l'
    mov byte ptr  [r12 + 0x1B0 + 4], 111        # 'o'
    mov byte ptr  [r12 + 0x1B0 + 5], 99         # 'c'
    mov eax, dword ptr [rbp - 48]
    mov dword ptr [r12 + 0x1B0 + 8],  eax       # VirtualSize = reloc_vsize
    mov eax, dword ptr [rbp - 40]
    mov dword ptr [r12 + 0x1B0 + 12], eax       # VirtualAddress = reloc_rva
    mov eax, dword ptr [rbp - 56]
    mov dword ptr [r12 + 0x1B0 + 16], eax       # SizeOfRawData = reloc_raw
    mov dword ptr [r12 + 0x1B0 + 20], r8d       # PointerToRawData = reloc_raw_off
    mov dword ptr [r12 + 0x1B0 + 36], 0x42000040 # CNT_INITIALIZED_DATA | MEM_DISCARDABLE | MEM_READ

    # Populate .idata (32-bit IAT + ILT + IDT + "kernel32.dll" + Hint/Names)
    mov rbx, r12
    add rbx, qword ptr [rbp - 32]               # rbx = &file[idata_raw_off]
    mov r8d, dword ptr [rbp - 16]               # r8d = idata_rva

    lea eax, [r8d + PE32_ILT_OFF]
    mov dword ptr [rbx + PE32_IDT_OFF + 0], eax # OriginalFirstThunk
    lea eax, [r8d + PE32_DLL_OFF]
    mov dword ptr [rbx + PE32_IDT_OFF + 12], eax # Name
    mov dword ptr [rbx + PE32_IDT_OFF + 16], r8d # FirstThunk (IAT at +0)

    lea rdi, [rbx + PE32_DLL_OFF]
    lea rsi, [rip + .Lp32_k32_dll]
    mov edx, 13
    call mem_copy

    lea r9, [rip + .Lp32_k32_names]
    xor r10d, r10d
    mov r11d, PE32_HNT_OFF
.Lp32_imp_loop:
    cmp r10d, WIN_IAT_PE32_CNT
    jae .Lp32_imp_done
    lea eax, [r8d + r11d]                       # RVA of IMAGE_IMPORT_BY_NAME
    mov dword ptr [rbx + PE32_IAT_OFF + r10 * 4], eax
    mov dword ptr [rbx + PE32_ILT_OFF + r10 * 4], eax
    mov word ptr [rbx + r11], 0                 # Hint = 0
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
    jmp .Lp32_imp_loop
.Lp32_imp_done:
    mov dword ptr [r12 + 0x188 + 8], r11d       # .idata VirtualSize

    # Pass 2: populate .reloc base relocation blocks
    mov rdi, r12
    add rdi, qword ptr [rbp - 64]
    call pe32_build_reloc

    # Copy .text & .rodata at offset 0x200
    lea rdi, [r12 + PE32_HDR_SIZE]
    mov rsi, qword ptr [rip + g_code_buf]
    mov rdx, r13
    call mem_copy
    test r14, r14
    jz .Lp32_done
    lea rdi, [r12 + PE32_HDR_SIZE]
    add rdi, r13
    mov rsi, qword ptr [rip + g_rodata_buf]
    mov rdx, r14
    call mem_copy

.Lp32_done:
    xor eax, eax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Lp32_k32_dll:  .asciz "kernel32.dll"
.Lp32_fn_0:     .asciz "ExitProcess"
.Lp32_fn_1:     .asciz "GetStdHandle"
.Lp32_fn_2:     .asciz "WriteFile"
.Lp32_fn_3:     .asciz "CreateFileA"
.Lp32_fn_4:     .asciz "ReadFile"
.Lp32_fn_5:     .asciz "CloseHandle"
.Lp32_fn_6:     .asciz "GetFileSize"
.Lp32_fn_7:     .asciz "GetFileAttributesA"
.Lp32_fn_8:     .asciz "DeleteFileA"
.Lp32_fn_9:     .asciz "GetCommandLineA"
.Lp32_fn_10:    .asciz "GetEnvironmentVariableA"
.Lp32_fn_11:    .asciz "GetSystemTimeAsFileTime"
.Lp32_fn_12:    .asciz "GetLastError"
.Lp32_fn_13:    .asciz "VirtualAlloc"
.Lp32_fn_14:    .asciz "VirtualFree"
.Lp32_fn_15:    .asciz "CreateDirectoryA"
.Lp32_fn_16:    .asciz "RemoveDirectoryA"
.Lp32_fn_17:    .asciz "MoveFileExA"
.Lp32_fn_18:    .asciz "FindFirstFileA"
.Lp32_fn_19:    .asciz "FindNextFileA"
.Lp32_fn_20:    .asciz "FindClose"
.Lp32_fn_21:    .asciz "GetCurrentProcessId"
.Lp32_fn_22:    .asciz "Sleep"
.Lp32_fn_23:    .asciz "GetCurrentDirectoryA"
.Lp32_fn_24:    .asciz "SetCurrentDirectoryA"
.Lp32_fn_25:    .asciz "CreateProcessA"
.Lp32_fn_26:    .asciz "WaitForSingleObject"
.Lp32_fn_27:    .asciz "GetExitCodeProcess"
.Lp32_fn_28:    .asciz "CreatePipe"
.Lp32_fn_29:    .asciz "SetHandleInformation"
.Lp32_fn_30:    .asciz "GetFileAttributesExA"

SEC_RELRO
.p2align 3
.Lp32_k32_names:
    .quad .Lp32_fn_0, .Lp32_fn_1, .Lp32_fn_2, .Lp32_fn_3
    .quad .Lp32_fn_4, .Lp32_fn_5, .Lp32_fn_6, .Lp32_fn_7
    .quad .Lp32_fn_8, .Lp32_fn_9, .Lp32_fn_10, .Lp32_fn_11
    .quad .Lp32_fn_12, .Lp32_fn_13, .Lp32_fn_14, .Lp32_fn_15
    .quad .Lp32_fn_16, .Lp32_fn_17, .Lp32_fn_18, .Lp32_fn_19
    .quad .Lp32_fn_20, .Lp32_fn_21, .Lp32_fn_22, .Lp32_fn_23
    .quad .Lp32_fn_24, .Lp32_fn_25, .Lp32_fn_26, .Lp32_fn_27
    .quad .Lp32_fn_28, .Lp32_fn_29, .Lp32_fn_30
