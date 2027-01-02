# compiler/backend/formats/elf64_obj.s - Relocatable Linux x86_64 ELF64 (.o) Emitter
# Emits a standard ET_REL object file compatible with GNU ld, lld, gcc, clang, and kernel builds:
#   Section 0: NULL
#   Section 1: .text           (SHT_PROGBITS, AX, align 16)
#   Section 2: .rodata         (SHT_PROGBITS, A,  align 8)
#   Section 3: .rela.text      (SHT_RELA, R_X86_64_PC32 for .rodata, R_X86_64_PLT32 for extern)
#   Section 4: .symtab         (SHT_SYMTAB: local funcs, global export/main funcs, UND externs)
#   Section 5: .strtab         (SHT_STRTAB)
#   Section 6: .shstrtab       (SHT_STRTAB)
#   Section 7: .note.GNU-stack (SHT_PROGBITS, empty, marks stack non-executable)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ R_X86_64_PC32,     2
.equ R_X86_64_PLT32,    4
.equ EO_MAX_FNS,        FN_BUF_CAP / FN_SIZE

SEC_BSS
.p2align 3
eo_fn_sym:      .quad 0                 # u32 symtab index for each extern fn_idx
eo_text_off:    .quad 0
eo_rodata_off:  .quad 0
eo_symtab_off:  .quad 0
eo_symtab_sz:   .quad 0
eo_strtab_off:  .quad 0
eo_strtab_len:  .quad 0
eo_rela_off:    .quad 0
eo_rela_sz:     .quad 0
eo_shstr_off:   .quad 0
eo_shdr_off:    .quad 0
eo_first_glob:  .quad 0

SEC_TEXT

# eo_is_global(rdi=defined FnSym*) -> eax. Imported Luma API names such as
# close must not interpose on libc. Only explicit C exports cross module
# boundaries in the ELF namespace. Direct object output also keeps the
# entry file's plain exports for assembly and freestanding callers.
.global eo_is_global
eo_is_global:
    test dword ptr [rdi + FN_OFF_FLAGS], FLAG_EXPORT_C
    jnz 2f
    cmp word ptr [rdi + FN_OFF_MOD], 0
    jne 1f
    cmp qword ptr [rip + g_native_link], 0
    jne 3f
    test dword ptr [rdi + FN_OFF_FLAGS], FLAG_EXPORT
    jnz 2f
3:
    cmp dword ptr [rdi + FN_OFF_NAME_LEN], 4
    jne 1f
    mov rax, qword ptr [rdi + FN_OFF_NAME_PTR]
    cmp dword ptr [rax], 0x6E69616D     # "main" little-endian
    jne 1f
2:  mov eax, 1
    ret
1:  xor eax, eax
    ret

# eo_add_str(rdi=ptr, rsi=len) -> eax (offset in .strtab)
eo_add_str:
    push rbx
    push r12
    mov rbx, qword ptr [rip + eo_strtab_len]
    mov r12, rsi
    mov rax, qword ptr [rip + eo_strtab_off]
    add rax, rbx
    mov rcx, OUT_BUF_CAP
    sub rcx, rax
    cmp r12, rcx
    jae .Leo_out_full
    mov rax, qword ptr [rip + g_out_buf]
    add rax, qword ptr [rip + eo_strtab_off]
    lea rdx, [rax + rbx]
    mov rsi, rdi
    mov rdi, rdx
    mov rdx, r12
    call mem_copy
    mov rax, qword ptr [rip + g_out_buf]
    add rax, qword ptr [rip + eo_strtab_off]
    lea rcx, [rbx + r12]
    mov byte ptr [rax + rcx], 0
    inc rcx
    mov qword ptr [rip + eo_strtab_len], rcx
    mov eax, ebx
    pop r12
    pop rbx
    ret

# eo_write_sym(rdi=sym_idx, esi=st_name, edx=st_info, ecx=st_shndx, r8=st_value)
eo_write_sym:
    imul rax, rdi, 24
    add rax, qword ptr [rip + eo_symtab_off]
    add rax, qword ptr [rip + g_out_buf]
    mov dword ptr [rax + 0],  esi       # st_name
    mov byte ptr  [rax + 4],  dl        # st_info
    mov byte ptr  [rax + 5],  0         # st_other
    mov word ptr  [rax + 6],  cx        # st_shndx
    mov qword ptr [rax + 8],  r8        # st_value
    mov qword ptr [rax + 16], 0         # st_size
    ret

# elf64_obj_emit() -> writes ELF64 ET_REL .o into g_out_buf, sets g_out_len, returns 0
.global elf64_obj_emit
elf64_obj_emit:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    cmp qword ptr [rip + eo_fn_sym], 0
    jne 1f
    mov rdi, EO_MAX_FNS * 4
    call sys_mmap_anon
    mov qword ptr [rip + eo_fn_sym], rax
1:  mov r12, qword ptr [rip + g_out_buf]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_rodata_len]

    # Zero Elf64_Ehdr (64 bytes at offset 0)
    mov rdi, r12
    mov esi, 64
    call mem_zero

    # --- 1. Copy .text at offset 64 (16-byte aligned) ---
    mov qword ptr [rip + eo_text_off], 64
    lea rdi, [r12 + 64]
    mov rsi, qword ptr [rip + g_code_buf]
    mov rdx, r13
    call mem_copy
    lea rbx, [r13 + 64]                 # cursor

    # --- 2. Copy .rodata (8-byte aligned) ---
    add rbx, 7
    and rbx, -8
    mov qword ptr [rip + eo_rodata_off], rbx
    lea rax, [rbx + r14]
    cmp rax, OUT_BUF_CAP
    ja .Leo_out_full
    test r14, r14
    jz .Leo_after_rodata
    lea rdi, [r12 + rbx]
    mov rsi, qword ptr [rip + g_rodata_buf]
    mov rdx, r14
    call mem_copy
    add rbx, r14

.Leo_after_rodata:
    # --- 3. Build .symtab and .strtab simultaneously ---
    # Exact symbol count = 4 (NULL, .text, .rodata, .bss) + g_fn_count
    add rbx, 7
    and rbx, -8
    mov qword ptr [rip + eo_symtab_off], rbx
    mov rax, qword ptr [rip + g_fn_count]
    add rax, 4
    imul rax, rax, 24
    mov qword ptr [rip + eo_symtab_sz], rax
    add rbx, rax
    cmp rbx, OUT_BUF_CAP - 1
    ja .Leo_out_full
    mov qword ptr [rip + eo_strtab_off], rbx
    mov byte ptr [r12 + rbx], 0         # .strtab[0] = '\0'
    mov qword ptr [rip + eo_strtab_len], 1

    # Sym 0: NULL
    xor edi, edi; xor esi, esi; xor edx, edx; xor ecx, ecx; xor r8d, r8d
    call eo_write_sym
    # Sym 1: .text section (STB_LOCAL | STT_SECTION = 0x03, shndx = 1)
    mov edi, 1; xor esi, esi; mov edx, 0x03; mov ecx, 1; xor r8d, r8d
    call eo_write_sym
    # Sym 2: .rodata section (STB_LOCAL | STT_SECTION = 0x03, shndx = 2)
    mov edi, 2; xor esi, esi; mov edx, 0x03; mov ecx, 2; xor r8d, r8d
    call eo_write_sym
    # Sym 3: .bss section (STB_LOCAL | STT_SECTION = 0x03, shndx = 8)
    mov edi, 3; xor esi, esi; mov edx, 0x03; mov ecx, 8; xor r8d, r8d
    call eo_write_sym

    mov r15d, 4                         # next sym_idx

    # Pass A: STB_LOCAL defined functions
    xor ebx, ebx
.Leo_sa_loop:
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Leo_sb_start
    mov r13, rbx; shl r13, FN_SHIFT; add r13, qword ptr [rip + g_fns]
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Leo_sa_next
    mov rdi, r13; call eo_is_global
    test eax, eax
    jnz .Leo_sa_next
    mov rdi, qword ptr [r13 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r13 + FN_OFF_NAME_LEN]
    call eo_add_str
    mov esi, eax
    mov edi, r15d
    mov edx, 0x02                       # STB_LOCAL | STT_FUNC
    mov ecx, 1                          # .text
    mov r8d, dword ptr [r13 + FN_OFF_CODE_OFF]
    call eo_write_sym
    inc r15d
.Leo_sa_next:
    inc rbx
    jmp .Leo_sa_loop

.Leo_sb_start:
    # First global symbol index goes into .symtab sh_info
    mov qword ptr [rip + eo_first_glob], r15

    # Pass B: STB_GLOBAL defined functions
    xor ebx, ebx
.Leo_sb_loop:
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Leo_sc_start
    mov r13, rbx; shl r13, FN_SHIFT; add r13, qword ptr [rip + g_fns]
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Leo_sb_next
    mov rdi, r13; call eo_is_global
    test eax, eax
    jz .Leo_sb_next
    mov rdi, qword ptr [r13 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r13 + FN_OFF_NAME_LEN]
    call eo_add_str
    mov esi, eax
    mov edi, r15d
    mov edx, 0x12                       # STB_GLOBAL | STT_FUNC
    mov ecx, 1                          # .text
    mov r8d, dword ptr [r13 + FN_OFF_CODE_OFF]
    call eo_write_sym
    inc r15d
.Leo_sb_next:
    inc rbx
    jmp .Leo_sb_loop

.Leo_sc_start:
    # Pass C: STB_GLOBAL undefined extern "C" functions (record sym_idx in eo_fn_sym[])
    xor ebx, ebx
.Leo_sc_loop:
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Leo_rela_start
    mov r13, rbx; shl r13, FN_SHIFT; add r13, qword ptr [rip + g_fns]
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Leo_sc_next
    cmp rbx, EO_MAX_FNS
    jae .Leo_sc_next
    mov rax, qword ptr [rip + eo_fn_sym]
    mov dword ptr [rax + rbx * 4], r15d
    mov rdi, qword ptr [r13 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r13 + FN_OFF_NAME_LEN]
    call eo_add_str
    mov esi, eax
    mov edi, r15d
    mov edx, 0x10                       # STB_GLOBAL | STT_NOTYPE
    xor ecx, ecx                        # SHN_UNDEF
    xor r8d, r8d
    call eo_write_sym
    inc r15d
.Leo_sc_next:
    inc rbx
    jmp .Leo_sc_loop

.Leo_rela_start:
    # --- 4. Emit .rela.text for all PATCH_RODATA and PATCH_EXTERN entries ---
    mov rbx, qword ptr [rip + eo_strtab_off]
    add rbx, qword ptr [rip + eo_strtab_len]
    add rbx, 7
    and rbx, -8
    mov qword ptr [rip + eo_rela_off], rbx
    mov r14, rbx                        # write cursor for .rela.text

    xor r13d, r13d                      # patch idx
    mov r15, qword ptr [rip + g_patch_count]
.Leo_rela_loop:
    cmp r13, r15
    jae .Leo_rela_done
    mov rax, r13; shl rax, PATCH_SHIFT; add rax, qword ptr [rip + g_patches]
    mov ecx, dword ptr [rax + PATCH_OFF_CODE]
    mov edx, dword ptr [rax + PATCH_OFF_KIND]
    mov r8d, dword ptr [rax + PATCH_OFF_TARGET]

    cmp edx, PATCH_RODATA
    je .Leo_r_rodata
    cmp edx, PATCH_BSS
    je .Leo_r_bss
    cmp edx, PATCH_EXTERN
    je .Leo_r_extern
    jmp .Leo_r_next

.Leo_r_rodata:
    cmp r14, OUT_BUF_CAP - 24
    ja .Leo_out_full
    # R_X86_64_PC32 against sym 2 (.rodata), addend = rodata_off - 4
    mov qword ptr [r12 + r14 + 0], rcx  # r_offset
    mov rax, 0x200000002                # (2 << 32) | R_X86_64_PC32
    mov qword ptr [r12 + r14 + 8], rax  # r_info
    lea rax, [r8 - 4]
    mov qword ptr [r12 + r14 + 16], rax # r_addend
    add r14, 24
    jmp .Leo_r_next

.Leo_r_bss:
    cmp r14, OUT_BUF_CAP - 24
    ja .Leo_out_full
    # R_X86_64_PC32 against sym 3 (.bss), addend = bss_off - 4
    mov qword ptr [r12 + r14 + 0], rcx  # r_offset
    mov rax, 0x300000002                # (3 << 32) | R_X86_64_PC32
    mov qword ptr [r12 + r14 + 8], rax  # r_info
    lea rax, [r8 - 4]
    mov qword ptr [r12 + r14 + 16], rax # r_addend
    add r14, 24
    jmp .Leo_r_next

.Leo_r_extern:
    cmp r14, OUT_BUF_CAP - 24
    ja .Leo_out_full
    # R_X86_64_PLT32 against extern sym_idx, addend = -4
    mov r9, qword ptr [rip + eo_fn_sym]
    mov eax, dword ptr [r9 + r8 * 4]
    shl rax, 32
    or rax, R_X86_64_PLT32
    mov qword ptr [r12 + r14 + 0], rcx  # r_offset
    mov qword ptr [r12 + r14 + 8], rax  # r_info
    mov qword ptr [r12 + r14 + 16], -4  # r_addend
    add r14, 24

.Leo_r_next:
    inc r13
    jmp .Leo_rela_loop

.Leo_rela_done:
    mov rax, r14
    sub rax, qword ptr [rip + eo_rela_off]
    mov qword ptr [rip + eo_rela_sz], rax

    # --- 5. Copy .shstrtab ---
    mov eax, .Leo_shstrtab_end - .Leo_shstrtab
    lea rax, [r14 + rax + 7 + 576]
    cmp rax, OUT_BUF_CAP
    ja .Leo_out_full
    mov qword ptr [rip + eo_shstr_off], r14
    lea rdi, [r12 + r14]
    lea rsi, [rip + .Leo_shstrtab]
    mov edx, .Leo_shstrtab_end - .Leo_shstrtab
    call mem_copy
    add r14, .Leo_shstrtab_end - .Leo_shstrtab

    # --- 6. Emit 9 Section Headers (9 * 64 = 576 bytes, 8-byte aligned) ---
    add r14, 7
    and r14, -8
    mov qword ptr [rip + eo_shdr_off], r14

    lea rdi, [r12 + r14]
    mov esi, 576
    call mem_zero

    lea rbx, [r12 + r14]                # shdr table base

    # Section 1: .text (sh_name = 1)
    mov dword ptr [rbx + 64 + 0],  1    # sh_name = ".text"
    mov dword ptr [rbx + 64 + 4],  1    # SHT_PROGBITS
    mov qword ptr [rbx + 64 + 8],  6    # SHF_ALLOC | SHF_EXECINSTR
    mov rax, qword ptr [rip + eo_text_off]
    mov qword ptr [rbx + 64 + 24], rax  # sh_offset
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbx + 64 + 32], rax  # sh_size
    mov qword ptr [rbx + 64 + 48], 16   # sh_addralign

    # Section 2: .rodata (sh_name = 7)
    mov dword ptr [rbx + 128 + 0],  7   # sh_name = ".rodata"
    mov dword ptr [rbx + 128 + 4],  1   # SHT_PROGBITS
    mov qword ptr [rbx + 128 + 8],  2   # SHF_ALLOC
    mov rax, qword ptr [rip + eo_rodata_off]
    mov qword ptr [rbx + 128 + 24], rax
    mov rax, qword ptr [rip + g_rodata_len]
    mov qword ptr [rbx + 128 + 32], rax
    mov qword ptr [rbx + 128 + 48], 8

    # Section 3: .rela.text (sh_name = 15)
    mov dword ptr [rbx + 192 + 0],  15  # sh_name = ".rela.text"
    mov dword ptr [rbx + 192 + 4],  4   # SHT_RELA
    mov qword ptr [rbx + 192 + 8],  0x40 # SHF_INFO_LINK
    mov rax, qword ptr [rip + eo_rela_off]
    mov qword ptr [rbx + 192 + 24], rax
    mov rax, qword ptr [rip + eo_rela_sz]
    mov qword ptr [rbx + 192 + 32], rax
    mov dword ptr [rbx + 192 + 40], 4   # sh_link = .symtab
    mov dword ptr [rbx + 192 + 44], 1   # sh_info = .text
    mov qword ptr [rbx + 192 + 48], 8
    mov qword ptr [rbx + 192 + 56], 24  # sh_entsize

    # Section 4: .symtab (sh_name = 26)
    mov dword ptr [rbx + 256 + 0],  26  # sh_name = ".symtab"
    mov dword ptr [rbx + 256 + 4],  2   # SHT_SYMTAB
    mov rax, qword ptr [rip + eo_symtab_off]
    mov qword ptr [rbx + 256 + 24], rax
    mov rax, qword ptr [rip + eo_symtab_sz]
    mov qword ptr [rbx + 256 + 32], rax
    mov dword ptr [rbx + 256 + 40], 5   # sh_link = .strtab
    mov rax, qword ptr [rip + eo_first_glob]
    mov dword ptr [rbx + 256 + 44], eax # sh_info = first global sym idx
    mov qword ptr [rbx + 256 + 48], 8
    mov qword ptr [rbx + 256 + 56], 24  # sh_entsize

    # Section 5: .strtab (sh_name = 34)
    mov dword ptr [rbx + 320 + 0],  34  # sh_name = ".strtab"
    mov dword ptr [rbx + 320 + 4],  3   # SHT_STRTAB
    mov rax, qword ptr [rip + eo_strtab_off]
    mov qword ptr [rbx + 320 + 24], rax
    mov rax, qword ptr [rip + eo_strtab_len]
    mov qword ptr [rbx + 320 + 32], rax
    mov qword ptr [rbx + 320 + 48], 1

    # Section 6: .shstrtab (sh_name = 42)
    mov dword ptr [rbx + 384 + 0],  42  # sh_name = ".shstrtab"
    mov dword ptr [rbx + 384 + 4],  3   # SHT_STRTAB
    mov rax, qword ptr [rip + eo_shstr_off]
    mov qword ptr [rbx + 384 + 24], rax
    mov qword ptr [rbx + 384 + 32], .Leo_shstrtab_end - .Leo_shstrtab
    mov qword ptr [rbx + 384 + 48], 1

    # Section 7: .note.GNU-stack (sh_name = 52)
    mov dword ptr [rbx + 448 + 0],  52  # sh_name = ".note.GNU-stack"
    mov dword ptr [rbx + 448 + 4],  1   # SHT_PROGBITS
    mov qword ptr [rbx + 448 + 24], r14
    mov qword ptr [rbx + 448 + 48], 1

    # Section 8: .bss (sh_name = 68, SHT_NOBITS, SHF_ALLOC | SHF_WRITE)
    mov dword ptr [rbx + 512 + 0],  68  # sh_name = ".bss"
    mov dword ptr [rbx + 512 + 4],  8   # SHT_NOBITS
    mov qword ptr [rbx + 512 + 8],  3   # SHF_ALLOC | SHF_WRITE
    mov qword ptr [rbx + 512 + 24], r14
    mov rax, qword ptr [rip + g_bss_size]
    mov qword ptr [rbx + 512 + 32], rax
    mov qword ptr [rbx + 512 + 48], 64

    # --- 7. Fill Elf64_Ehdr ---
    mov byte ptr  [r12 + 0],  0x7F
    mov byte ptr  [r12 + 1],  'E'
    mov byte ptr  [r12 + 2],  'L'
    mov byte ptr  [r12 + 3],  'F'
    mov byte ptr  [r12 + 4],  2         # ELFCLASS64
    mov byte ptr  [r12 + 5],  1         # ELFDATA2LSB
    mov byte ptr  [r12 + 6],  1         # EV_CURRENT
    mov word ptr  [r12 + 16], 1         # e_type = ET_REL
    mov word ptr  [r12 + 18], 62        # e_machine = EM_X86_64
    mov dword ptr [r12 + 20], 1         # e_version = 1
    mov qword ptr [r12 + 40], r14       # e_shoff
    mov word ptr  [r12 + 52], 64        # e_ehsize
    mov word ptr  [r12 + 58], 64        # e_shentsize
    mov word ptr  [r12 + 60], 9         # e_shnum
    mov word ptr  [r12 + 62], 6         # e_shstrndx = .shstrtab

    lea rax, [r14 + 576]
    mov qword ptr [rip + g_out_len], rax

    xor eax, eax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Leo_out_full:
    call fatal_out_too_large

SEC_RODATA
.Leo_shstrtab:
    .byte 0                             # 0:  ""
    .asciz ".text"                      # 1:  ".text"
    .asciz ".rodata"                    # 7:  ".rodata"
    .asciz ".rela.text"                 # 15: ".rela.text"
    .asciz ".symtab"                    # 26: ".symtab"
    .asciz ".strtab"                    # 34: ".strtab"
    .asciz ".shstrtab"                  # 42: ".shstrtab"
    .asciz ".note.GNU-stack"            # 52: ".note.GNU-stack"
    .asciz ".bss"                       # 68: ".bss"
.Leo_shstrtab_end:
