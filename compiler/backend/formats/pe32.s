# compiler/backend/formats/pe32.s - Direct Windows 32-bit x86 & ARM32 (ARMNT) PE32 (.exe) Emitter
# Produces a standalone Windows 32-bit Console PE32 executable:
#   - TARGET_WINDOWS_X86:   IMAGE_FILE_MACHINE_I386  (0x014C)
#   - TARGET_WINDOWS_ARM32: IMAGE_FILE_MACHINE_ARMNT (0x01C4, Thumb-2)
#   - Fixed ImageBase = 0x00400000 (RELOCS_STRIPPED)
#   - Section 0 (.text):  RVA 0x1000, RX — machine code (g_code_buf) + rodata (g_rodata_buf)
#   - Section 1 (.data):  RVA data_rva, RW — zero-initialized runtime/CLI state (.bss)
#   - Section 2 (.idata): RVA idata_rva, RW — 32-bit IAT + ILT + IDT + 31 kernel32.dll Hint/Names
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

# pe32_win32_emit() -> writes PE32 .exe into g_out_buf, sets g_out_len, returns 0
.global pe32_win32_emit
pe32_win32_emit:
    push rbp
    mov rbp, rsp
    sub rsp, 48                     # [rbp-8]=data_rva, [rbp-16]=idata_rva, [rbp-24]=data_vsize, [rbp-32]=idata_raw_off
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

    # idata_rva = data_rva + data_vsize; SizeOfImage = idata_rva + 0x1000
    lea r9, [r8 + rax]
    mov qword ptr [rbp - 16], r9
    lea r11, [r9 + PE32_SECT_ALIGN]

    # Total file size = 0x200 + text_raw + 0x200 (.data) + 0x400 (.idata)
    lea rax, [r15 + PE32_HDR_SIZE + PE32_DATA_RAW_SIZE + PE32_IDATA_RAW_SIZE]
    cmp rax, OUT_BUF_CAP
    ja .Lpe32_out_full
    mov qword ptr [rip + g_out_len], rax

    push r11
    mov rdi, r12
    mov rsi, rax
    call mem_zero
    pop r11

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
    mov word ptr  [r12 + 0x46], 3               # NumberOfSections = 3 (.text, .data, .idata)
    mov word ptr  [r12 + 0x54], 224             # SizeOfOptionalHeader = 0xE0 (PE32)
    mov word ptr  [r12 + 0x56], 0x0103          # RELOCS_STRIPPED | EXECUTABLE_IMAGE | 32BIT_MACHINE

    # --- PE32 Optional Header (224 bytes at 0x58..0x137) ---
    mov word ptr  [r12 + 0x58], 0x010B          # Magic = PE32
    mov byte ptr  [r12 + 0x5A], LUMA_VER_MAJOR
    mov byte ptr  [r12 + 0x5B], LUMA_VER_MINOR
    mov dword ptr [r12 + 0x5C], r15d            # SizeOfCode = text_raw
    mov dword ptr [r12 + 0x60], PE32_DATA_RAW_SIZE + PE32_IDATA_RAW_SIZE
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
    mov dword ptr [r12 + 0x90], r11d            # SizeOfImage
    mov dword ptr [r12 + 0x94], PE32_HDR_SIZE   # SizeOfHeaders = 0x200
    mov word ptr  [r12 + 0x9C], 3               # Subsystem = IMAGE_SUBSYSTEM_WINDOWS_CUI
    mov word ptr  [r12 + 0x9E], 0x0100          # DllCharacteristics = NX_COMPAT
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

.Lpe32_out_full:
    call fatal_out_too_large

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
.Lp32_fn_11:    .asciz "GetTickCount64"
.Lp32_fn_12:    .asciz "GetLastError"
.Lp32_fn_13:    .asciz "VirtualAlloc"
.Lp32_fn_14:    .asciz "VirtualFree"
.Lp32_fn_15:    .asciz "CreateDirectoryA"
.Lp32_fn_16:    .asciz "RemoveDirectoryA"
.Lp32_fn_17:    .asciz "MoveFileA"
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
