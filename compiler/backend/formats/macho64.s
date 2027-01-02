# compiler/backend/formats/macho64.s - Direct macOS 64-bit Mach-O Emitter + Pure-ASM SHA-256
# Produces standalone, ad-hoc signed Mach-O 64-bit executables for both:
#   - macOS ARM64  (Apple Silicon, 16 KiB segment alignment, ~16.6 KiB minimum)
#   - macOS x86_64 (Intel / Rosetta 2, 4 KiB segment alignment, ~4.3 KiB minimum)
# Includes FIPS 180-4 SHA-256 in pure x86_64 assembly for LC_CODE_SIGNATURE (no codesign/ld).
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ MACHO_MAGIC_64,        0xFEEDFACF
.equ MACHO_CPU_X86_64,      0x01000007
.equ MACHO_CPU_ARM64,       0x0100000C
.equ MACHO_SUB_X86_64,      3
.equ MACHO_SUB_ARM64,       0
.equ MACHO_FILETYPE_EXEC,   2
.equ MACHO_FLAGS_PIE,       0x00200085      # NOUNDEFS | DYLDLINK | TWOLEVEL | PIE

.equ MACHO_CODE_OFF,        0x280           # 32B header + 600B load commands, padded to 16B
.equ MACHO_SIZEOFCMDS,      600
.equ MACHO_NCMDS,           11
.equ MACHO_BASE_VA,         0x100000000

.equ LC_SYMTAB,             0x02
.equ LC_DYSYMTAB,           0x0B
.equ LC_LOAD_DYLIB,         0x0C
.equ LC_LOAD_DYLINKER,      0x0E
.equ LC_SEGMENT_64,         0x19
.equ LC_CODE_SIGNATURE,     0x1D
.equ LC_BUILD_VERSION,      0x32
.equ LC_DYLD_INFO_ONLY,     0x80000022
.equ LC_MAIN,               0x80000028

SEC_TEXT

# sha256_compress(rdi=state_8xdword, rsi=block_64B)
sha256_compress:
    push rbp
    mov rbp, rsp
    sub rsp, 304                            # [rbp-256]: W[64] (256B), [rbp-288]: a..h (32B), [rbp-296]: state ptr
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rbp - 296], rdi

    # Load W[0..15] from big-endian 64-byte block
    xor ecx, ecx
.Ls2_load:
    mov eax, dword ptr [rsi + rcx * 4]
    bswap eax
    mov dword ptr [rbp - 256 + rcx * 4], eax
    inc ecx
    cmp ecx, 16
    jb .Ls2_load

    # Expand W[16..63]
.Ls2_exp:
    # s0 = ror(W[i-15], 7) ^ ror(W[i-15], 18) ^ (W[i-15] >> 3)
    mov eax, dword ptr [rbp - 256 + rcx * 4 - 15 * 4]
    mov edx, eax
    mov r8d, eax
    ror eax, 7
    ror edx, 18
    shr r8d, 3
    xor eax, edx
    xor eax, r8d                            # eax = s0

    # s1 = ror(W[i-2], 17) ^ ror(W[i-2], 19) ^ (W[i-2] >> 10)
    mov edx, dword ptr [rbp - 256 + rcx * 4 - 2 * 4]
    mov r8d, edx
    mov r9d, edx
    ror edx, 17
    ror r8d, 19
    shr r9d, 10
    xor edx, r8d
    xor edx, r9d                            # edx = s1

    add eax, dword ptr [rbp - 256 + rcx * 4 - 16 * 4]
    add eax, dword ptr [rbp - 256 + rcx * 4 - 7 * 4]
    add eax, edx
    mov dword ptr [rbp - 256 + rcx * 4], eax
    inc ecx
    cmp ecx, 64
    jb .Ls2_exp

    # Working vars: r8d=a, r9d=b, r10d=c, r11d=d, r12d=e, r13d=f, r14d=g, r15d=h
    mov r8d,  dword ptr [rdi + 0]
    mov r9d,  dword ptr [rdi + 4]
    mov r10d, dword ptr [rdi + 8]
    mov r11d, dword ptr [rdi + 12]
    mov r12d, dword ptr [rdi + 16]
    mov r13d, dword ptr [rdi + 20]
    mov r14d, dword ptr [rdi + 24]
    mov r15d, dword ptr [rdi + 28]

    lea rbx, [rip + sha256_k]
    xor ecx, ecx
.Ls2_round:
    # S1 = ror(e, 6) ^ ror(e, 11) ^ ror(e, 25)
    mov eax, r12d
    mov edx, r12d
    mov edi, r12d
    ror eax, 6
    ror edx, 11
    ror edi, 25
    xor eax, edx
    xor eax, edi                            # eax = S1

    # ch = (e & f) ^ ((~e) & g)
    mov edx, r12d
    and edx, r13d
    mov edi, r12d
    not edi
    and edi, r14d
    xor edx, edi                            # edx = ch

    # temp1 = h + S1 + ch + K[i] + W[i] -> esi
    mov esi, r15d
    add esi, eax
    add esi, edx
    add esi, dword ptr [rbx + rcx * 4]
    add esi, dword ptr [rbp - 256 + rcx * 4]

    # S0 = ror(a, 2) ^ ror(a, 13) ^ ror(a, 22)
    mov eax, r8d
    mov edx, r8d
    mov edi, r8d
    ror eax, 2
    ror edx, 13
    ror edi, 22
    xor eax, edx
    xor eax, edi                            # eax = S0

    # maj = (a & b) ^ (a & c) ^ (b & c)
    mov edx, r8d
    and edx, r9d
    mov edi, r8d
    and edi, r10d
    xor edx, edi
    mov edi, r9d
    and edi, r10d
    xor edx, edi                            # edx = maj

    add eax, edx                            # eax = temp2 = S0 + maj

    mov r15d, r14d                          # h = g
    mov r14d, r13d                          # g = f
    mov r13d, r12d                          # f = e
    mov r12d, r11d
    add r12d, esi                           # e = d + temp1
    mov r11d, r10d                          # d = c
    mov r10d, r9d                           # c = b
    mov r9d,  r8d                           # b = a
    mov r8d,  esi
    add r8d,  eax                           # a = temp1 + temp2

    inc ecx
    cmp ecx, 64
    jb .Ls2_round

    mov rdi, qword ptr [rbp - 296]
    add dword ptr [rdi + 0],  r8d
    add dword ptr [rdi + 4],  r9d
    add dword ptr [rdi + 8],  r10d
    add dword ptr [rdi + 12], r11d
    add dword ptr [rdi + 16], r12d
    add dword ptr [rdi + 20], r13d
    add dword ptr [rdi + 24], r14d
    add dword ptr [rdi + 28], r15d

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sha256_blocks(rdi=state, rsi=data, rdx=blocks)
sha256_blocks:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    lea rcx, [rip + sha256_k]
    call sys_sha256_blocks
    test eax, eax
    jnz 2f
1:  test r13, r13
    jz 2f
    mov rdi, rbx
    mov rsi, r12
    call sha256_compress
    add r12, 64
    dec r13
    jmp 1b
2:  pop r13
    pop r12
    pop rbx
    ret

# sha256_hash(rdi=data, rsi=len, rdx=out32)
.global sha256_hash
sha256_hash:
    push rbp
    mov rbp, rsp
    sub rsp, 176                            # [rbp-32]: H[8], [rbp-160]: pad[128]
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, rdi                            # data
    mov r13, rsi                            # total len
    mov r14, rdx                            # out32
    mov r15, rsi                            # remaining

    # Initialize H[0..7]
    lea rdi, [rbp - 32]
    lea rsi, [rip + .Lsha256_iv]
    mov edx, 32
    call mem_copy

    # Process full 64-byte blocks
    lea rdi, [rbp - 32]
    mov rsi, r12
    mov rdx, r15
    shr rdx, 6
    call sha256_blocks
    mov rax, r15
    and rax, -64
    add r12, rax
    and r15d, 63

    # Zero 128-byte padding buffer
    lea rdi, [rbp - 160]
    mov esi, 128
    call mem_zero

    # Copy trailing rem bytes (0..63)
    test r15, r15
    jz .Ls2h_marker
    lea rdi, [rbp - 160]
    mov rsi, r12
    mov rdx, r15
    call mem_copy

.Ls2h_marker:
    mov byte ptr [rbp - 160 + r15], 0x80
    mov rax, r13
    shl rax, 3                              # bit length
    bswap rax
    cmp r15, 56
    jae .Ls2h_two
    mov qword ptr [rbp - 160 + 56], rax
    mov edx, 1
    jmp .Ls2h_last
.Ls2h_two:
    mov qword ptr [rbp - 160 + 120], rax
    mov edx, 2
.Ls2h_last:
    lea rdi, [rbp - 32]
    lea rsi, [rbp - 160]
    call sha256_blocks

.Ls2h_out:
    xor ecx, ecx
1:  mov eax, dword ptr [rbp - 32 + rcx * 4]
    bswap eax
    mov dword ptr [r14 + rcx * 4], eax
    inc ecx
    cmp ecx, 8
    jb 1b

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# macho64_emit(edi=is_arm64: 1=ARM64, 0=x86_64) -> writes signed Mach-O 64-bit into g_out_buf, sets g_out_len, returns 0
.global macho64_emit
macho64_emit:
    push rbp
    mov rbp, rsp
    sub rsp, 96                             # locals: [-64]=code_off, [-72]=data_vmsize, [-80]=le_hdr, [-88]=bind_size
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov dword ptr [rbp - 4], edi            # is_arm64
    mov r12, qword ptr [rip + g_out_buf]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_rodata_len]

    # page_align = 0x4000 (ARM64) or 0x1000 (x86_64)
    mov ebx, 0x1000
    test edi, edi
    jz 1f
    mov ebx, 0x4000
1:  mov qword ptr [rbp - 16], rbx           # page_align

    # Optional RW __DATA segment when g_bss_size > 0
    mov eax, MACHO_CODE_OFF                 # 0x280
    xor edx, edx                            # data_vmsize = 0
    mov rcx, qword ptr [rip + g_bss_size]
    test rcx, rcx
    jz 1f
    mov eax, MACHO_CODE_OFF + 0x40          # 0x2C0 (adds 72B __DATA load cmd)
    lea rdx, [rcx + rbx - 1]
    lea r8, [rbx - 1]
    not r8
    and rdx, r8                             # data_vmsize = align_up(g_bss_size, page_align)
1:  mov qword ptr [rbp - 64], rax           # code_off
    mov qword ptr [rbp - 72], rdx           # data_vmsize

    # text_size = align_up(code_off + code_len + rodata_len, page_align)
    add rax, r13
    add rax, r14
    lea rcx, [rbx - 1]
    add rax, rcx
    not rcx
    and rax, rcx
    mov r15, rax                            # r15 = text_size = le_off

    # sig_off = le_off + le_hdr (16 normally, 80 when macOS x86_64 pthread bind table is present)
    mov eax, 16
    cmp qword ptr [rip + g_macho_pthread_bss_off], 0
    jl 1f
    mov eax, 80
1:  mov qword ptr [rbp - 80], rax           # le_hdr
    lea r8, [r15 + rax]
    mov qword ptr [rbp - 24], r8            # sig_off = code_limit

    # n_slots = (sig_off + 4095) >> 12
    lea rax, [r8 + 4095]
    shr rax, 12
    mov qword ptr [rbp - 32], rax           # n_slots

    # ident = "luma\0" (5B) -> hash_off = 93, cd_len = 93 + n_slots*32, sb_len = 20 + cd_len
    shl rax, 5
    lea r9, [rax + 93]                      # cd_len
    lea r10, [r9 + 20]                      # sb_len (sig_len)
    mov qword ptr [rbp - 40], r9            # cd_len
    mov qword ptr [rbp - 48], r10           # sb_len

    mov rax, qword ptr [rbp - 80]           # le_hdr
    lea r11, [r10 + rax]                    # le_size = le_hdr + sb_len
    mov qword ptr [rbp - 56], r11           # le_size

    # total_size = text_size + le_size
    lea rax, [r15 + r11]
    cmp rax, OUT_BUF_CAP
    ja .Lmacho_out_full
    mov qword ptr [rip + g_out_len], rax

    # Zero entire image
    mov rdi, r12
    mov rsi, rax
    call mem_zero

    # --- 1. mach_header_64 (32 bytes at 0x00) ---
    mov dword ptr [r12 + 0], MACHO_MAGIC_64
    mov eax, MACHO_CPU_X86_64
    mov edx, MACHO_SUB_X86_64
    cmp dword ptr [rbp - 4], 0
    je 1f
    mov eax, MACHO_CPU_ARM64
    mov edx, MACHO_SUB_ARM64
1:  mov dword ptr [r12 + 4],  eax           # cputype
    mov dword ptr [r12 + 8],  edx           # cpusubtype
    mov dword ptr [r12 + 12], MACHO_FILETYPE_EXEC
    mov eax, MACHO_NCMDS
    mov ecx, MACHO_SIZEOFCMDS
    cmp qword ptr [rbp - 72], 0
    je 1f
    inc eax                                 # 12 load commands
    add ecx, 72                             # 672 bytes
1:  mov dword ptr [r12 + 16], eax
    mov dword ptr [r12 + 20], ecx
    mov dword ptr [r12 + 24], MACHO_FLAGS_PIE

    # --- 2. Load Command 1: LC_SEGMENT_64 __PAGEZERO (72 bytes at 0x20) ---
    mov dword ptr [r12 + 0x20 + 0], LC_SEGMENT_64
    mov dword ptr [r12 + 0x20 + 4], 72
    lea rdi, [r12 + 0x20 + 8]
    lea rsi, [rip + .Lm_pagezero]
    mov edx, 10
    call mem_copy
    mov rax, MACHO_BASE_VA
    mov qword ptr [r12 + 0x20 + 32], rax    # vmsize = 0x100000000

    # --- 3. Load Command 2: LC_SEGMENT_64 __TEXT + __text (152 bytes at 0x68) ---
    mov dword ptr [r12 + 0x68 + 0], LC_SEGMENT_64
    mov dword ptr [r12 + 0x68 + 4], 152
    lea rdi, [r12 + 0x68 + 8]
    lea rsi, [rip + .Lm_text_seg]
    mov edx, 6
    call mem_copy
    mov rax, MACHO_BASE_VA
    mov qword ptr [r12 + 0x68 + 24], rax    # vmaddr = 0x100000000
    mov qword ptr [r12 + 0x68 + 32], r15    # vmsize = text_size
    mov qword ptr [r12 + 0x68 + 48], r15    # filesize = text_size
    mov dword ptr [r12 + 0x68 + 56], 5      # maxprot = VM_PROT_READ | VM_PROT_EXECUTE
    mov dword ptr [r12 + 0x68 + 60], 5      # initprot = VM_PROT_READ | VM_PROT_EXECUTE
    mov dword ptr [r12 + 0x68 + 64], 1      # nsects = 1

    # section_64 __text (80 bytes at 0xB0)
    lea rdi, [r12 + 0xB0 + 0]
    lea rsi, [rip + .Lm_text_sect]
    mov edx, 6
    call mem_copy
    lea rdi, [r12 + 0xB0 + 16]
    lea rsi, [rip + .Lm_text_seg]
    mov edx, 6
    call mem_copy
    mov rcx, qword ptr [rbp - 64]           # code_off
    mov rax, MACHO_BASE_VA
    add rax, rcx
    mov qword ptr [r12 + 0xB0 + 32], rax    # addr
    mov qword ptr [r12 + 0xB0 + 40], r13    # size = code_len
    mov dword ptr [r12 + 0xB0 + 48], ecx
    mov eax, 4
    cmp dword ptr [rbp - 4], 0
    je 1f
    mov eax, 2
1:  mov dword ptr [r12 + 0xB0 + 52], eax    # align (log2)
    mov dword ptr [r12 + 0xB0 + 64], 0x80000400 # S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS

    # rbx = pointer to next load command (starts at r12 + 0x100)
    lea rbx, [r12 + 0x100]

    # --- Optional Load Command: LC_SEGMENT_64 __DATA (72 bytes, zero-filled RW .bss) ---
    mov rax, qword ptr [rbp - 72]           # data_vmsize
    test rax, rax
    jz .Lm64_after_data
    mov dword ptr [rbx + 0], LC_SEGMENT_64
    mov dword ptr [rbx + 4], 72
    lea rdi, [rbx + 8]
    lea rsi, [rip + .Lm_data_seg]
    mov edx, 6
    call mem_copy
    mov rax, MACHO_BASE_VA
    add rax, r15                            # vmaddr = 0x100000000 + text_size
    mov qword ptr [rbx + 24], rax
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rbx + 32], rax           # vmsize = data_vmsize
    mov dword ptr [rbx + 56], 3             # maxprot = VM_PROT_READ | VM_PROT_WRITE
    mov dword ptr [rbx + 60], 3             # initprot = VM_PROT_READ | VM_PROT_WRITE
    add rbx, 72
.Lm64_after_data:

    # --- 4. LC_SEGMENT_64 __LINKEDIT (72 bytes at rbx + 0x00) ---
    mov dword ptr [rbx + 0], LC_SEGMENT_64
    mov dword ptr [rbx + 4], 72
    lea rdi, [rbx + 8]
    lea rsi, [rip + .Lm_linkedit]
    mov edx, 10
    call mem_copy
    mov rax, MACHO_BASE_VA
    add rax, r15
    add rax, qword ptr [rbp - 72]           # vmaddr = 0x100000000 + text_size + data_vmsize
    mov qword ptr [rbx + 24], rax
    mov rcx, qword ptr [rbp - 16]           # page_align
    mov r11, qword ptr [rbp - 56]           # le_size
    lea rax, [r11 + rcx - 1]
    dec rcx
    not rcx
    and rax, rcx                            # le_vmsize = align_up(le_size, page_align)
    mov qword ptr [rbx + 32], rax           # vmsize
    mov qword ptr [rbx + 40], r15           # fileoff = text_size
    mov qword ptr [rbx + 48], r11           # filesize = le_size
    mov dword ptr [rbx + 56], 1             # maxprot = VM_PROT_READ
    mov dword ptr [rbx + 60], 1             # initprot = VM_PROT_READ

    # --- 5. LC_DYLD_INFO_ONLY (48 bytes at rbx + 0x48) ---
    mov dword ptr [rbx + 0x48 + 0], LC_DYLD_INFO_ONLY
    mov dword ptr [rbx + 0x48 + 4], 48
    mov rax, qword ptr [rip + g_macho_pthread_bss_off]
    test rax, rax
    jl .Lm64_no_bind
    # Emit dyld bind opcodes at r12 + r15 + 16 (binding _pthread_create and _pthread_join into __DATA)
    lea rdi, [r12 + r15 + 16]
    mov rsi, rdi                            # start ptr
    mov byte ptr [rdi], 0x11; inc rdi       # BIND_OPCODE_SET_DYLIB_ORDINAL_IMM | 1 (libSystem)
    mov byte ptr [rdi], 0x40; inc rdi       # BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM
    push rsi; lea rsi, [rip + .Lm_sym_pc]; mov edx, 16; call mem_copy; pop rsi
    mov byte ptr [rdi], 0x51; inc rdi       # BIND_OPCODE_SET_TYPE_IMM | BIND_TYPE_POINTER
    mov byte ptr [rdi], 0x72; inc rdi       # BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB | 2 (__DATA)
    mov rax, qword ptr [rip + g_macho_pthread_bss_off]
1:  mov cl, al; and cl, 0x7F; shr rax, 7
    test rax, rax; jz 2f
    or cl, 0x80; mov byte ptr [rdi], cl; inc rdi; jmp 1b
2:  mov byte ptr [rdi], cl; inc rdi
    mov byte ptr [rdi], 0x90; inc rdi       # BIND_OPCODE_DO_BIND (_pthread_create)
    mov byte ptr [rdi], 0x40; inc rdi       # BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM
    push rsi; lea rsi, [rip + .Lm_sym_pj]; mov edx, 14; call mem_copy; pop rsi
    mov byte ptr [rdi], 0x90; inc rdi       # BIND_OPCODE_DO_BIND (_pthread_join)
    mov byte ptr [rdi], 0x00; inc rdi       # BIND_OPCODE_DONE
    sub rdi, rsi                            # bind_size
    lea eax, [r15 + 16]
    mov dword ptr [rbx + 0x48 + 16], eax    # bind_off
    mov dword ptr [rbx + 0x48 + 20], edi    # bind_size
.Lm64_no_bind:

    # --- 6. LC_SYMTAB (24 bytes at rbx + 0x78) ---
    mov dword ptr [rbx + 0x78 + 0],  LC_SYMTAB
    mov dword ptr [rbx + 0x78 + 4],  24
    mov dword ptr [rbx + 0x78 + 8],  r15d   # symoff = le_off
    mov dword ptr [rbx + 0x78 + 16], r15d   # stroff = le_off
    mov dword ptr [rbx + 0x78 + 20], 4      # strsize = 4

    # --- 7. LC_DYSYMTAB (80 bytes at rbx + 0x90) ---
    mov dword ptr [rbx + 0x90 + 0], LC_DYSYMTAB
    mov dword ptr [rbx + 0x90 + 4], 80

    # --- 8. LC_LOAD_DYLINKER (32 bytes at rbx + 0xE0) ---
    mov dword ptr [rbx + 0xE0 + 0], LC_LOAD_DYLINKER
    mov dword ptr [rbx + 0xE0 + 4], 32
    mov dword ptr [rbx + 0xE0 + 8], 12
    lea rdi, [rbx + 0xE0 + 12]
    lea rsi, [rip + .Lm_dyld]
    mov edx, 13
    call mem_copy

    # --- 9. LC_BUILD_VERSION (24 bytes at rbx + 0x100) ---
    mov dword ptr [rbx + 0x100 + 0],  LC_BUILD_VERSION
    mov dword ptr [rbx + 0x100 + 4],  24
    mov dword ptr [rbx + 0x100 + 8],  1             # PLATFORM_MACOS
    mov dword ptr [rbx + 0x100 + 12], 0x000B0000    # minos = 11.0.0
    mov dword ptr [rbx + 0x100 + 16], 0x000E0000    # sdk   = 14.0.0

    # --- 10. LC_MAIN (24 bytes at rbx + 0x118) ---
    mov dword ptr [rbx + 0x118 + 0], LC_MAIN
    mov dword ptr [rbx + 0x118 + 4], 24
    mov rax, qword ptr [rbp - 64]                   # entryoff = code_off
    mov qword ptr [rbx + 0x118 + 8], rax

    # --- 11. LC_LOAD_DYLIB libSystem (56 bytes at rbx + 0x130) ---
    mov dword ptr [rbx + 0x130 + 0],  LC_LOAD_DYLIB
    mov dword ptr [rbx + 0x130 + 4],  56
    mov dword ptr [rbx + 0x130 + 8],  24
    mov dword ptr [rbx + 0x130 + 12], 2             # timestamp
    mov dword ptr [rbx + 0x130 + 16], 1356 << 16    # current_version
    mov dword ptr [rbx + 0x130 + 20], 1 << 16       # compatibility_version
    lea rdi, [rbx + 0x130 + 24]
    lea rsi, [rip + .Lm_libsystem]
    mov edx, 26
    call mem_copy

    # --- 12. LC_CODE_SIGNATURE (16 bytes at rbx + 0x168) ---
    mov dword ptr [rbx + 0x168 + 0], LC_CODE_SIGNATURE
    mov dword ptr [rbx + 0x168 + 4], 16
    mov rax, qword ptr [rbp - 24]           # sig_off
    mov dword ptr [rbx + 0x168 + 8], eax
    mov rax, qword ptr [rbp - 48]           # sb_len
    mov dword ptr [rbx + 0x168 + 12], eax

    # --- Copy .text and .rodata at code_off ---
    mov rbx, qword ptr [rbp - 64]           # code_off
    lea rdi, [r12 + rbx]
    mov rsi, qword ptr [rip + g_code_buf]
    mov rdx, r13
    call mem_copy

    test r14, r14
    jz .Lm64_sig
    lea rdi, [r12 + rbx]
    add rdi, r13
    mov rsi, qword ptr [rip + g_rodata_buf]
    mov rdx, r14
    call mem_copy

.Lm64_sig:
    # --- Build Ad-Hoc Code Signature (SuperBlob + CodeDirectory + SHA-256 page hashes) ---
    mov rbx, qword ptr [rbp - 24]           # sig_off (code_limit)
    lea r13, [r12 + rbx]                    # r13 = SuperBlob ptr

    # SuperBlob (20B, big-endian)
    mov eax, 0xFADE0CC0; bswap eax; mov dword ptr [r13 + 0], eax
    mov eax, dword ptr [rbp - 48]; bswap eax; mov dword ptr [r13 + 4], eax
    mov eax, 1;          bswap eax; mov dword ptr [r13 + 8], eax
    mov dword ptr [r13 + 12], 0
    mov eax, 20;         bswap eax; mov dword ptr [r13 + 16], eax

    # CodeDirectory (at r13 + 20, big-endian)
    lea r14, [r13 + 20]
    mov eax, 0xFADE0C02; bswap eax; mov dword ptr [r14 + 0], eax
    mov eax, dword ptr [rbp - 40]; bswap eax; mov dword ptr [r14 + 4], eax
    mov eax, 0x00020400; bswap eax; mov dword ptr [r14 + 8], eax
    mov eax, 0x00020002; bswap eax; mov dword ptr [r14 + 12], eax # CS_ADHOC | CS_LINKER_SIGNED
    mov eax, 93;         bswap eax; mov dword ptr [r14 + 16], eax # hashOffset = 88 + 5
    mov eax, 88;         bswap eax; mov dword ptr [r14 + 20], eax # identOffset = 88
    mov dword ptr [r14 + 24], 0                                   # nSpecialSlots = 0
    mov eax, dword ptr [rbp - 32]; bswap eax; mov dword ptr [r14 + 28], eax # nCodeSlots
    mov eax, ebx;        bswap eax; mov dword ptr [r14 + 32], eax # codeLimit = sig_off
    mov byte ptr [r14 + 36], 32                                   # hashSize = 32
    mov byte ptr [r14 + 37], 2                                    # hashType = SHA-256
    mov byte ptr [r14 + 39], 12                                   # pageSize = 2^12 = 4096
    mov rax, r15;        bswap rax; mov qword ptr [r14 + 72], rax # execSegLimit = text_size
    mov eax, 1;          bswap rax; mov qword ptr [r14 + 80], rax # execSegFlags = MAIN_BINARY
    lea rdi, [r14 + 88]
    lea rsi, [rip + .Lm_ident]
    mov edx, 5
    call mem_copy

    # Hash each 4096-byte page in [0 .. sig_off)
    xor r15d, r15d                          # slot index s
.Lm64_hash_loop:
    cmp r15, qword ptr [rbp - 32]
    jae .Lm64_done
    mov rax, r15
    shl rax, 12                             # off = s * 4096
    mov rsi, rbx
    sub rsi, rax                            # remaining = sig_off - off
    cmp rsi, 4096
    jbe 1f
    mov esi, 4096
1:  lea rdi, [r12 + rax]                    # data ptr
    mov rdx, r15
    shl rdx, 5
    lea rdx, [r14 + 93 + rdx]               # out32 ptr
    call sha256_hash
    inc r15
    jmp .Lm64_hash_loop

.Lm64_done:
    xor eax, eax
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lmacho_out_full:
    call fatal_out_too_large

SEC_RODATA
.Lm_pagezero:   .asciz "__PAGEZERO"
.Lm_text_seg:   .asciz "__TEXT"
.Lm_text_sect:  .asciz "__text"
.Lm_data_seg:   .asciz "__DATA"
.Lm_linkedit:   .asciz "__LINKEDIT"
.Lm_dyld:       .asciz "/usr/lib/dyld"
.Lm_libsystem:  .asciz "/usr/lib/libSystem.B.dylib"
.Lm_ident:      .asciz "luma"
.Lm_sym_pc:     .asciz "_pthread_create"
.Lm_sym_pj:     .asciz "_pthread_join"

SEC_DATA
.global g_macho_pthread_bss_off
.p2align 3
g_macho_pthread_bss_off:
    .quad -1

SEC_RODATA

.p2align 2
.Lsha256_iv:
    .long 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    .long 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19

sha256_k:
    .long 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5
    .long 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5
    .long 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3
    .long 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174
    .long 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc
    .long 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da
    .long 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7
    .long 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967
    .long 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13
    .long 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85
    .long 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3
    .long 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070
    .long 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5
    .long 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3
    .long 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208
    .long 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
