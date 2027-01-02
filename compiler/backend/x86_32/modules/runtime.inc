# compiler/backend/x86_32/modules/runtime.inc — Linux i386 / Win PE32 runtime & rodata
# ==============================================================================
# Runtime Helpers (Linux i386 int 0x80 & Windows PE32 kernel32.dll IAT)
# ==============================================================================
# Helper to emit a platform stdout/stderr write-all loop of (ecx=buf, edx=len, r8d=is_stderr) (#172)
# Retries short writes, EINTR, and EAGAIN (via poll on Linux); exits with code 1 on stdout I/O error.
x32_emit_write_buf:
    push r13
    mov r13, qword ptr [rip + g_code_len]
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je .Lx32wb_win
    test r8d, r8d; jnz 1f
    lea rsi, [rip + .Lx32_lin_wro_start]
    lea rcx, [rip + .Lx32_lin_wro_end]
    jmp .Lx32wb_copy
1:  lea rsi, [rip + .Lx32_lin_wre_start]
    lea rcx, [rip + .Lx32_lin_wre_end]
    jmp .Lx32wb_copy
.Lx32wb_win:
    test r8d, r8d; jnz 2f
    lea rdi, [r13 + .Lx32_win_wro_gsh - .Lx32_win_wro_start]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_STD_HANDLE; call patch_add_plain
    lea rdi, [r13 + .Lx32_win_wro_wf - .Lx32_win_wro_start]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; call patch_add_plain
    lea rdi, [r13 + .Lx32_win_wro_ep - .Lx32_win_wro_start]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_EXIT_PROCESS; call patch_add_plain
    lea rsi, [rip + .Lx32_win_wro_start]
    lea rcx, [rip + .Lx32_win_wro_end]
    jmp .Lx32wb_copy
2:  lea rdi, [r13 + .Lx32_win_wre_gsh - .Lx32_win_wre_start]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_STD_HANDLE; call patch_add_plain
    lea rdi, [r13 + .Lx32_win_wre_wf - .Lx32_win_wre_start]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; call patch_add_plain
    lea rsi, [rip + .Lx32_win_wre_start]
    lea rcx, [rip + .Lx32_win_wre_end]
.Lx32wb_copy:
    sub rcx, rsi
    mov rdi, qword ptr [rip + g_code_buf]; add rdi, r13
    add qword ptr [rip + g_code_len], rcx
    rep movsb
    pop r13
    ret

x32_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    mov rax, (1 << HELPER_VEC_FREE) | (1 << HELPER_STR_CONCAT) | (1 << HELPER_STR_SLICE) | (1 << HELPER_STR_TRIM) | (1 << HELPER_I64_TO_STR) | (1 << HELPER_SB_APPEND) | (1 << HELPER_SB_TO_STR)
    test rbx, rax; jnz 2f
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz 1f
2:  or rbx, HBIT_STR_ALLOC | HBIT_TRAP
1:  mov rax, (1 << X32_HELPER_DIVMOD64) | (1 << X32_HELPER_MUL64) | (1 << X32_HELPER_SH64)
    test rbx, rax; jz 3f
    or rbx, HBIT_TRAP
3:  lea r12, [rip + g_helper_offs]

    # --- HELPER_PRINT_NL ---
    bt rbx, HELPER_PRINT_NL; jnc .Lx32h_pstr
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0x890A6A53; call x32_u32; mov edi, 0xE1; call x32_u8  # push ebx ; push 10 ('\n') ; mov ecx, esp
    mov edi, 2; mov esi, 1; call x32_emit_mov_imm   # mov edx, 1
    xor r8d, r8d; call x32_emit_write_buf
    mov edi, 0x5B04C483; call x32_u32; mov edi, 0xC3; call x32_u8

    # --- HELPER_PRINT_STR (eax = cstr) ---
.Lx32h_pstr:
    bt rbx, HELPER_PRINT_STR; jnc .Lx32h_pint
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0x31C18953; call x32_u32; mov edi, 0xD2; call x32_u8  # push ebx ; mov ecx, eax ; xor edx, edx
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x113C80; call x32_u32  # cmp byte [ecx+edx], 0
    call x32_je; push rax
    mov edi, 0x42; call x32_u8                      # inc edx
    call x32_jmp_to_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xD285; call x32_u16  # test edx, edx
    call x32_je; push rax
    xor r8d, r8d; call x32_emit_write_buf
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC35B; call x32_u16

    # --- HELPER_PRINT_I64 / HELPER_PRINT_U64 (edx:eax = 64-bit integer) ---
.Lx32h_pint:
    mov rax, HBIT_PRINT_I64 | HBIT_PRINT_U64
    test rbx, rax; jz .Lx32h_pbool
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 0x5EBC931; call x32_u32  # xor ecx, ecx (signed) ; jmp +5 (skip mov ecx, 1)
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 1; mov esi, 1; call x32_emit_mov_imm      # mov ecx, 1 (unsigned)
    # Prologue & 64-bit decimal formatting into [ebp-32..ebp-1]
    mov edi, 0x83E58955; call x32_u32; mov edi, 0x565320EC; call x32_u32; mov edi, 0x57; call x32_u8  # push ebp; mov ebp, esp ; sub esp, 32 ; push ebx, esi, edi
    mov r13, qword ptr [rip + g_code_len]
    lea rsi, [rip + .Lx32_fmt64]
    lea rcx, [rip + .Lx32_fmt64_end]
    sub rcx, rsi
    mov rdi, qword ptr [rip + g_code_buf]; add rdi, r13
    add qword ptr [rip + g_code_len], rcx
    rep movsb
    # .Lx32_fmt64 leaves ecx=ptr, edx=len
    xor r8d, r8d; call x32_emit_write_buf
    mov edi, 0xC95B5E5F; call x32_u32; mov edi, 0xC3; call x32_u8

    # --- HELPER_PRINT_BOOL (eax = b) ---
.Lx32h_pbool:
    bt rbx, HELPER_PRINT_BOOL; jnc .Lx32h_trap
    lea rdi, [rip + .Lx32_s_true];  mov esi, 4; call x32_add_rodata; mov r13d, eax
    lea rdi, [rip + .Lx32_s_false]; mov esi, 5; call x32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0xC08553; call x32_u24
    call x32_je; push rax
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r13d; call x32_emit_mov_abs
    mov edi, 2; mov esi, 4; call x32_emit_mov_imm
    call x32_emit_jmp_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r14d; call x32_emit_mov_abs
    mov edi, 2; mov esi, 5; call x32_emit_mov_imm
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor r8d, r8d; call x32_emit_write_buf
    mov edi, 0xC35B; call x32_u16

    # --- HELPER_TRAP (eax = trap_code) ---
.Lx32h_trap:
    bt rbx, HELPER_TRAP; jnc .Lx32h_streq
    lea rdi, [rip + .Lx32_s_trap]; mov esi, 14; call x32_add_rodata; mov r13d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r13d; call x32_emit_mov_abs
    mov edi, 2; mov esi, 14; call x32_emit_mov_imm
    mov r8d, 1; call x32_emit_write_buf
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    mov edi, 3; mov esi, 101; call x32_emit_mov_imm # mov ebx, 101
    xor edi, edi; mov esi, 252; call x32_emit_mov_imm
    mov edi, 0x80CD; call x32_u16
    jmp .Lx32h_streq
1:  mov edi, 0x656A; call x32_u16
    mov edi, WIN_IAT_EXIT_PROCESS; call x32_emit_call_iat

    # --- HELPER_STR_EQ (eax = s1, edx = s2) -> eax (0/1) ---
.Lx32h_streq:
    bt rbx, HELPER_STR_EQ; jnc .Lx32h_ends
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov edi, 0xC6895756; call x32_u32; mov edi, 0xD789; call x32_u16  # mov esi, eax ; mov edi, edx
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF06B60F; call x32_u32; mov edi, 0xC8390FB6; call x32_u32  # movzx eax, [esi] ; movzx ecx, [edi] ; cmp eax, ecx
    mov edi, 0x85; call x32_emit_jcc_ph; push rax          # jne neq
    mov edi, 0xC085; call x32_u16  # test eax, eax
    call x32_je; push rax          # je eq
    mov edi, 0x4746; call x32_u16  # inc esi; inc edi
    call x32_jmp_to_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, 1; call x32_emit_mov_imm
    call x32_emit_jmp_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC031; call x32_u16
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC35E5F; call x32_u24

    # A suffix must fit before we can align it. Check both strings while
    # counting its bytes, then advance the receiver until the ends match.
.Lx32h_ends:
    bt rbx, HELPER_STR_ENDS; jc .Lx32h_align
    bt rbx, HELPER_STR_STARTS; jc .Lx32h_starts
    jmp .Lx32h_slen
.Lx32h_align:
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_ENDS * 8], rax
    mov edi, 0xC931; call x32_u16                  # xor ecx, ecx
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x000A3C80; call x32_u32             # cmp byte [edx+ecx], 0
    call x32_je; push rax
    mov edi, 0x00083C80; call x32_u32             # cmp byte [eax+ecx], 0
    mov edi, 0x85; call x32_emit_jcc_ph; push rax
    mov edi, 0xC3C031; call x32_u24  # xor eax, eax ; ret
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x41; call x32_u8                     # inc ecx
    call x32_jmp_to_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x00083C80; call x32_u32             # cmp byte [eax+ecx], 0
    call x32_je; push rax
    mov edi, 0x40; call x32_u8                     # inc eax
    call x32_jmp_to_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32

    # Both paths compare bytes up to the pattern's terminator.
.Lx32h_starts:
    mov r13, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_STARTS * 8], r13
    mov edi, 0xC9840A8A; call x32_u32  # mov cl, [edx] ; test cl, cl
    call x32_je; push rax
    mov edi, 0x0838; call x32_u16                  # cmp [eax], cl
    mov edi, 0x85; call x32_emit_jcc_ph; push rax
    mov edi, 0x4240; call x32_u16                  # inc eax, inc edx
    call x32_jmp_to_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC3C031; call x32_u24  # xor eax, eax ; ret
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, 1; call x32_emit_mov_imm
    mov edi, 0xC3; call x32_u8

    # --- HELPER_STR_LEN (eax = s) -> eax ---
.Lx32h_slen:
    bt rbx, HELPER_STR_LEN; jnc .Lx32h_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    mov edi, 0xC031C189; call x32_u32  # mov ecx, eax ; xor eax, eax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x13C80; call x32_u32  # cmp byte [ecx+eax], 0
    call x32_je; push rax
    mov edi, 0x40; call x32_u8                             # inc eax
    call x32_jmp_to_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC3; call x32_u8

    # --- HELPER_OS_ARGC() -> eax ---
.Lx32h_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .Lx32h_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je .Lx32h_win_ac
    xor edi, edi; mov esi, PATCH_BSS; mov edx, 0x60000; call x32_emit_mov_abs
    mov edi, 0xC3008B; call x32_u24  # mov eax, [eax]
    jmp .Lx32h_os_arg
.Lx32h_win_ac:
    # Lazily parse GetCommandLineA into BSS+0x60000 via HELPER_OS_ARG(-1), then read [BSS+0x60000]
    mov rax, 1; mov cl, HELPER_OS_ARG; shl rax, cl; or rbx, rax
    mov qword ptr [rip + g_used_helpers], rbx
    xor edi, edi; mov esi, -1; call x32_emit_mov_imm
    mov edi, HELPER_OS_ARG; call x32_emit_call_helper
    xor edi, edi; mov esi, PATCH_BSS; mov edx, 0x60000; call x32_emit_mov_abs
    mov edi, 0xC3008B; call x32_u24

    # --- HELPER_OS_ARG (eax = idx) -> eax (cstr or "") ---
.Lx32h_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .Lx32h_fsex
    lea rdi, [rip + .Lx32_s_empty]; xor esi, esi; call x32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je .Lx32h_win_arg
    # Linux: if idx < 0 || idx >= argc -> ""; else argv[idx]
    mov edi, 0xC085; call x32_u16  # test eax, eax
    mov edi, 0x88; call x32_emit_jcc_ph; push rax          # js empty
    mov edi, 1; mov esi, PATCH_BSS; mov edx, 0x60000; call x32_emit_mov_abs # mov ecx, BSS+0x60000
    mov edi, 0x13B; call x32_u16  # cmp eax, [ecx]
    mov edi, 0x8D; call x32_emit_jcc_ph; push rax          # jge empty
    mov edi, 0x8B04518B; call x32_u32; mov edi, 0xC38204; call x32_u24  # mov edx, [ecx+4] (argv) ; mov eax, [edx+eax*4]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call x32_emit_mov_abs
    mov edi, 0xC3; call x32_u8
    jmp .Lx32h_fsex

.Lx32h_win_arg:
    # Windows PE32 command-line tokenizer -> BSS+0x60000: [0]=argc, [4]=inited, [0x10..]=argv[64], [0x200..]=strings
    mov edi, 0x50575653; call x32_u32  # push idx
    mov edi, 3; mov esi, PATCH_BSS; mov edx, 0x60000; call x32_emit_mov_abs # ebx = BSS+0x60000
    mov edi, 0x47B83; call x32_u32  # cmp dword [ebx+4], 0
    mov edi, 0x85; call x32_emit_jcc_ph; push rax   # jne lookup
    mov edi, 0x10443C7; call x32_u32; xor edi, edi; call x32_u24
    mov edi, WIN_IAT_GET_CMD_LINE_A; call x32_emit_call_iat
    mov edi, 0xBB8DC689; call x32_u32; mov edi, 0x200; call x32_u32  # esi = src ; edi = dst
    # Loop: skip spaces/tabs; if NUL -> done; if argc>=64 -> done; record argv[argc]=edi; parse token
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x8406B60F; call x32_u32; mov edi, 0xC0; call x32_u8  # test al, al
    call x32_je; push rax          # je parse_done
    mov edi, 0x474203C; call x32_u32; mov edi, 0x675093C; call x32_u32  # cmp al, ' ' ; cmp al, '\t'
    mov edi, 0x46; call x32_u8                             # inc esi
    call x32_jmp_to_r13
    # Check argc < 64
    mov edi, 0xF9830B8B; call x32_u32; mov edi, 0x40; call x32_u8  # mov ecx, [ebx]
    mov edi, 0x8D; call x32_emit_jcc_ph; push rax          # jge parse_done
    # argv[ecx] = edi; [ebx]++
    mov edi, 0x108B7C89; call x32_u32; mov edi, 0xD23103FF; call x32_u32  # inc dword [ebx] ; edx = in_quote (0)
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x8406B60F; call x32_u32; mov edi, 0xC0; call x32_u8
    call x32_je; push rax          # je tok_end
    mov edi, 0x975223C; call x32_u32; mov edi, 0x4601F283; call x32_u32  # cmp al, '"' ; xor edx, 1
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r15d; call x32_patch_rel32
    mov edi, 0x1075D285; call x32_u32; mov edi, 0x203C; call x32_u16  # test edx, edx ; jnz copy_ch
    call x32_je; push rax          # je tok_end
    mov edi, 0x93C; call x32_u16
    call x32_je; push rax          # je tok_end
    # copy_ch: [edi++] = al; esi++; jmp r15
    mov edi, 0x46470788; call x32_u32
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r15d; call x32_patch_rel32
    # tok_end:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x470007C6; call x32_u32
    call x32_jmp_to_r13
    # parse_done:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    # lookup:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC08558; call x32_u24  # pop eax = idx
    mov edi, 0x88; call x32_emit_jcc_ph; push rax
    mov edi, 0x33B; call x32_u16  # cmp eax, [ebx]
    mov edi, 0x8D; call x32_emit_jcc_ph; push rax
    mov edi, 0x1083448B; call x32_u32  # mov eax, [ebx+eax*4+0x10]
    call x32_emit_jmp_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call x32_emit_mov_abs
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC35B5E5F; call x32_u32

.Lx32h_fsex:
    bt rbx, HELPER_FS_EXISTS; jnc .Lx32h_stat
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    mov edi, 0x31C38953; call x32_u32; mov edi, 0xC9; call x32_u8  # push ebx ; ebx = path ; ecx = 0 (F_OK)
    xor edi, edi; mov esi, 33; call x32_emit_mov_imm       # SYS_access = 33
    mov edi, 0xC08580CD; call x32_u32; mov edi, 0xFC0940F; call x32_u32; mov edi, 0xC35BC0B6; call x32_u32  # sete al ; movzx eax, al
    jmp .Lx32h_stat
1:  call x32_push_eax
    mov edi, WIN_IAT_GET_FILE_ATTR; call x32_emit_call_iat
    mov edi, 0xFFFF883; call x32_u32; mov edi, 0xB60FC095; call x32_u32; mov edi, 0xC3C0; call x32_u16  # setne al

.Lx32h_stat:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP; jz .Lx32h_fs_raw
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_STAT_OP * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    lea rsi, [rip + .Lx32_linux_stat]
    lea rcx, [rip + .Lx32_linux_stat_end]
    jmp 2f
1:  lea rdi, [r13 + .Lx32_stat_attrs - .Lx32_win_stat]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_PE32_GET_FILE_ATTR_EX; call patch_add_plain
    lea rdi, [r13 + .Lx32_stat_error - .Lx32_win_stat]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR; call patch_add_plain
    lea rsi, [rip + .Lx32_win_stat]
    lea rcx, [rip + .Lx32_win_stat_end]
2:  sub rcx, rsi
    mov rdi, qword ptr [rip + g_code_buf]; add rdi, r13
    add qword ptr [rip + g_code_len], rcx
    rep movsb

.Lx32h_fs_raw:
    bt rbx, HELPER_FS_RAW_IO; jnc .Lx32h_sleep
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    lea rsi, [rip + .Lx32_linux_io]
    lea rcx, [rip + .Lx32_linux_io_end]
    jmp 2f
1:
    lea rdi, [r13 + .Lx32_write_open - .Lx32_win_io]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_CREATE_FILE_A; call patch_add_plain
    lea rdi, [r13 + .Lx32_read_data - .Lx32_win_io]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_READ_FILE; call patch_add_plain
    lea rdi, [r13 + .Lx32_write_data - .Lx32_win_io]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; call patch_add_plain
    lea rdi, [r13 + .Lx32_write_close - .Lx32_win_io]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_CLOSE_HANDLE; call patch_add_plain
    lea rdi, [r13 + .Lx32_write_error - .Lx32_win_io]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_GET_LAST_ERROR; call patch_add_plain
    lea rsi, [rip + .Lx32_win_io]
    lea rcx, [rip + .Lx32_win_io_end]
2:  sub rcx, rsi
    mov rdi, qword ptr [rip + g_code_buf]; add rdi, r13
    add qword ptr [rip + g_code_len], rcx
    rep movsb

.Lx32h_sleep:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz .Lx32h_now_ms
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_MISC * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    lea rsi, [rip + .Lx32_sleep]
    lea rcx, [rip + .Lx32_sleep_end]
    jmp 2f
1:  lea rdi, [r13 + .Lx32_win_sleep_iat - .Lx32_win_sleep]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_SLEEP; call patch_add_plain
    lea rdi, [r13 + .Lx32_win_sleep_iat2 - .Lx32_win_sleep]
    mov esi, PATCH_IAT; mov edx, WIN_IAT_SLEEP; call patch_add_plain
    lea rsi, [rip + .Lx32_win_sleep]
    lea rcx, [rip + .Lx32_win_sleep_end]
2:  sub rcx, rsi
    mov rdi, qword ptr [rip + g_code_buf]; add rdi, r13
    add qword ptr [rip + g_code_len], rcx
    rep movsb

.Lx32h_now_ms:
    bt rbx, HELPER_OS_NOW_MS; jnc .Lx32h_math64
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], r13
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    lea rsi, [rip + .Lx32_now_ms]
    lea rcx, [rip + .Lx32_now_ms_end]
    sub rcx, rsi
    mov rdi, qword ptr [rip + g_code_buf]; add rdi, r13
    add qword ptr [rip + g_code_len], rcx
    rep movsb
    jmp .Lx32h_math64
1:  mov edi, 0x5408EC83; call x32_u32       # sub esp, 8 ; push esp
    mov edi, WIN_IAT_GET_TICK_CNT64; call x32_emit_call_iat
    mov edi, 0x2D5A58; call x32_u24         # pop eax ; pop edx ; sub eax, imm32
    mov edi, 0xD53E8000; call x32_u32       # lo(116444736000000000)
    mov edi, 0xDA81; call x32_u16           # sbb edx, imm32
    mov edi, 0x019DB1DE; call x32_u32       # hi(116444736000000000)
    mov edi, 0xB953; call x32_u16           # push ebx ; mov ecx, 10000
    mov edi, 10000; call x32_u32
    mov edi, 0x31D08950; call x32_u32       # push eax ; mov eax, edx ; xor edx, ...
    mov edi, 0x89F1F7D2; call x32_u32       # ... edx ; div ecx ; mov ebx, ...
    mov edi, 0xF1F758C3; call x32_u32       # ... eax ; pop eax ; div ecx
    mov edi, 0xC35BDA89; call x32_u32       # mov edx, ebx ; pop ebx ; ret

.Lx32h_math64:
    mov rax, (1 << X32_HELPER_DIVMOD64) | (1 << X32_HELPER_MUL64) | (1 << X32_HELPER_SH64)
    test rbx, rax; jz .Lx32h_osexec
    mov r13, qword ptr [rip + g_code_len]
    lea rsi, [rip + .Lx32m_start]
    lea rcx, [rip + .Lx32m_end]
    sub rcx, rsi
    mov rdi, qword ptr [rip + g_code_buf]; add rdi, r13
    add qword ptr [rip + g_code_len], rcx
    rep movsb
    lea rax, [r13 + .Lx32m_mul64 - .Lx32m_start]
    mov qword ptr [r12 + X32_HELPER_MUL64 * 8], rax
    lea rax, [r13 + .Lx32m_divmod64 - .Lx32m_start]
    mov qword ptr [r12 + X32_HELPER_DIVMOD64 * 8], rax
    lea rax, [r13 + .Lx32m_sh64 - .Lx32m_start]
    mov qword ptr [r12 + X32_HELPER_SH64 * 8], rax
    lea rdi, [r13 + .Lx32m_trap - .Lx32m_start]
    mov esi, PATCH_HELPER; mov edx, HELPER_TRAP; call patch_add_plain

    # --- HELPER_OS_EXEC(eax=cmd) -> eax=exit_code ---
.Lx32h_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .Lx32h_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je .Lx32h_win_osexec
    # Linux i386: fork(2), child execve("/bin/sh", argv, NULL)(11), parent wait4(114)
    mov edi, 0x89575653; call x32_u32; mov edi, 0xC6; call x32_u8  # esi = cmd
    xor edi, edi; mov esi, 2; call x32_emit_mov_imm        # SYS_fork = 2
    mov edi, 0xC08580CD; call x32_u32
    mov edi, 0x88; call x32_emit_jcc_ph; push rax          # [1] js err
    mov edi, 0x85; call x32_emit_jcc_ph; push rax          # [2] jnz parent
    # child: push 0; push cmd; push "-c"; push "/bin/sh"
    lea rdi, [rip + .Lx32_s_sh]; mov esi, 7; call x32_add_rodata; mov r13d, eax
    lea rdi, [rip + .Lx32_s_dashc]; mov esi, 2; call x32_add_rodata; mov r14d, eax
    mov edi, 0x56006A; call x32_u24  # push 0 ; push cmd
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call x32_emit_mov_abs; call x32_push_eax
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r13d; call x32_emit_mov_abs; mov edi, 0x89C38950; call x32_u32; mov edi, 0xD231E1; call x32_u24  # ebx = "/bin/sh" ; ecx = esp (argv) ; edx = NULL
    xor edi, edi; mov esi, 11; call x32_emit_mov_imm       # SYS_execve = 11
    mov edi, 0x80CD; call x32_u16
    mov edi, 3; mov esi, 127; call x32_emit_mov_imm        # ebx = 127
    xor edi, edi; mov esi, 252; call x32_emit_mov_imm      # SYS_exit_group = 252
    mov edi, 0x80CD; call x32_u16
    # parent:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [2]
    mov edi, 0xC389006A; call x32_u32; mov edi, 0xD231E189; call x32_u32  # status slot on stack ; ebx = pid ; ecx = &status ; edx = 0
    mov edi, 0xF631; call x32_u16  # esi = 0
    xor edi, edi; mov esi, 114; call x32_emit_mov_imm      # SYS_wait4 = 114
    mov edi, 0xC15880CD; call x32_u32; mov edi, 0xFF2508E8; call x32_u32; xor edi, edi; call x32_u24  # pop eax (status) ; shr eax, 8
    call x32_emit_jmp_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [1]
    xor edi, edi; mov esi, -1; call x32_emit_mov_imm
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC35B5E5F; call x32_u32
    jmp .Lx32h_done

.Lx32h_win_osexec:
    # Windows x86 PE32 CreateProcessA(NULL, "cmd.exe /c "+cmd, ...)
    # Frame: [ebp-68]=STARTUPINFOA(68B), [ebp-84]=PROCESS_INFO(16B), [ebp-88]=code, [ebp-600]=cmdline(512B)
    mov edi, 0x81E58955; call x32_u32; mov edi, 0x260EC; call x32_u32; mov edi, 0x57565300; call x32_u32; mov edi, 0xC389; call x32_u16  # ebx = cmd
    # Zero [ebp-88..ebp)
    mov edi, 0xA87D8D; call x32_u24  # lea edi, [ebp-88]
    mov edi, 1; mov esi, 22; call x32_emit_mov_imm
    mov edi, 0xF3FCC031; call x32_u32; mov edi, 0xAB; call x32_u8  # rep stosd
    # Build "cmd.exe /c " + cmd at [ebp-600]
    lea rdi, [rip + .Lx32_s_cmd]; mov esi, 11; call x32_add_rodata
    mov edi, 6; mov esi, PATCH_RODATA; mov edx, eax; call x32_emit_mov_abs # esi = "cmd.exe /c "
    mov edi, 0xBD8D; call x32_u16; mov edi, -600; call x32_u32  # lea edi, [ebp-600]
    mov edi, 1; mov esi, 11; call x32_emit_mov_imm
    mov edi, 0xDE89A4F3; call x32_u32  # rep movsb ; esi = cmd
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xC084AAAC; call x32_u32  # lodsb ; stosb
    mov edi, 0x85; call x32_emit_jcc_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    # STARTUPINFOA.cb = 68 at [ebp-68]
    mov edi, 0x44BC45C7; call x32_u32; xor edi, edi; call x32_u24
    # CreateProcessA(0, &cmdline, 0, 0, 0, 0, 0, 0, &si, &pi) (stdcall right-to-left)
    mov edi, 0x50AC458D; call x32_u32; mov edi, 0x50BC458D; call x32_u32  # &pi (-84) ; &si (-68)
    mov edi, 0x6A006A; call x32_u32; mov edi, 0x6A006A; call x32_u32
    mov edi, 0x6A006A; call x32_u32
    mov edi, 0x858D; call x32_u16; mov edi, -600; call x32_u32; mov edi, 0x6A50; call x32_u24
    mov edi, WIN_IAT_CREATE_PROC_A; call x32_emit_call_iat
    mov edi, 0xC085; call x32_u16
    call x32_je; mov r13, rax      # je err
    mov edi, 0x75FFFF6A; call x32_u32; mov edi, 0xAC; call x32_u8  # INFINITE (-1) ; pi.hProcess
    mov edi, WIN_IAT_WAIT_SINGLE; call x32_emit_call_iat
    mov edi, 0x50A8458D; call x32_u32; mov edi, 0xAC75FF; call x32_u24  # &code
    mov edi, WIN_IAT_GET_EXIT_CODE; call x32_emit_call_iat
    mov edi, 0xAC75FF; call x32_u24
    mov edi, WIN_IAT_CLOSE_HANDLE; call x32_emit_call_iat
    mov edi, 0xB075FF; call x32_u24  # pi.hThread
    mov edi, WIN_IAT_CLOSE_HANDLE; call x32_emit_call_iat
    mov edi, 0xA8458B; call x32_u24  # eax = code
    call x32_emit_jmp_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, -1; call x32_emit_mov_imm
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC95B5E5F; call x32_u32; mov edi, 0xC3; call x32_u8

.Lx32h_done:
    bt rbx, HELPER_STR_ALLOC; jnc .Lx32h_exit
    cmp qword ptr [rip + g_bss_size], 65568; jae 1f
    mov qword ptr [rip + g_bss_size], 65568
1:  mov r13, qword ptr [rip + g_code_len]
    lea rsi, [rip + .Lx32t_text]
    lea rcx, [rip + .Lx32t_map]
    sub rcx, rsi
    mov rdi, qword ptr [rip + g_code_buf]; add rdi, r13
    add qword ptr [rip + g_code_len], rcx
    rep movsb
    lea rax, [r13 + .Lx32t_alloc - .Lx32t_text]
    mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    lea rax, [r13 + .Lx32t_concat - .Lx32t_text]
    mov qword ptr [r12 + HELPER_STR_CONCAT * 8], rax
    lea rax, [r13 + .Lx32t_slice - .Lx32t_text]
    mov qword ptr [r12 + HELPER_STR_SLICE * 8], rax
    lea rax, [r13 + .Lx32t_trim - .Lx32t_text]
    mov qword ptr [r12 + HELPER_STR_TRIM * 8], rax
    lea rax, [r13 + .Lx32t_itoa - .Lx32t_text]
    mov qword ptr [r12 + HELPER_I64_TO_STR * 8], rax
    lea rax, [r13 + .Lx32t_append - .Lx32t_text]
    mov qword ptr [r12 + HELPER_SB_APPEND * 8], rax
    lea rax, [r13 + .Lx32t_snapshot - .Lx32t_text]
    mov qword ptr [r12 + HELPER_SB_TO_STR * 8], rax
    lea rax, [r13 + .Lx32t_free - .Lx32t_text]
    mov qword ptr [r12 + HELPER_VEC_FREE * 8], rax
    lea rax, [r13 + .Lx32t_rewind - .Lx32t_text]
    mov qword ptr [r12 + HELPER_STR_SCOPE * 8], rax
    lea rdi, [r13 + .Lx32t_base - .Lx32t_text]
    mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    lea rdi, [r13 + .Lx32t_trap - .Lx32t_text]
    mov esi, PATCH_HELPER; mov edx, HELPER_TRAP; call patch_add_plain
    lea rdi, [r13 + .Lx32t_unmap - .Lx32t_text]
    mov rsi, qword ptr [rip + g_code_len]
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 2f
    add rsi, .Lx32t_munmap - .Lx32t_linux_map
    call x32_patch_rel32
    lea rsi, [rip + .Lx32t_linux_map]
    lea rcx, [rip + .Lx32t_linux_end]
    jmp 1f
2:  add rsi, .Lx32t_release - .Lx32t_win_map
    call x32_patch_rel32
    mov rdi, qword ptr [rip + g_code_len]
    add rdi, .Lx32t_exit - .Lx32t_win_map
    mov esi, PATCH_IAT; mov edx, WIN_IAT_EXIT_PROCESS; call patch_add_plain
    mov rdi, qword ptr [rip + g_code_len]
    add rdi, .Lx32t_vf - .Lx32t_win_map
    mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_FREE; call patch_add_plain
    mov rdi, qword ptr [rip + g_code_len]
    add rdi, .Lx32t_va - .Lx32t_win_map
    mov esi, PATCH_IAT; mov edx, WIN_IAT_VIRTUAL_ALLOC; call patch_add_plain
    lea rsi, [rip + .Lx32t_win_map]
    lea rcx, [rip + .Lx32t_win_end]
1:  sub rcx, rsi
    mov rdi, qword ptr [rip + g_code_buf]; add rdi, qword ptr [rip + g_code_len]
    add qword ptr [rip + g_code_len], rcx
    rep movsb
.Lx32h_exit:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA

# i386 runtime templates copied into the target program.
.code32
# Strings use a 64 KiB first slab in BSS. Reserve more storage on demand
# without wrapping over earlier strings, even when a builder grows.
.Lx32t_text:
.Lx32t_state:
    .byte 0xbf
.Lx32t_base: .long 0                  # edi=&{cursor,limit,newest mapping}
    ret

.Lx32t_rewind:
    pushad
    call .Lx32t_state
    mov ebx, dword ptr [edi + 8]
1:  cmp ebx, dword ptr [esp + 44]
    je 2f
    mov ecx, dword ptr [ebx + 4]
    push dword ptr [ebx]
    call .Lx32t_release_buffer
    pop ebx
    jmp 1b
2:  lea esi, [esp + 36]
    mov ecx, 3
    rep movsd
    popad
    ret

.Lx32t_free:
    mov ebx, dword ptr [eax]
    test ebx, ebx
    jz 1f
    mov ecx, dword ptr [eax + 16]
.Lx32t_release_buffer:
    .byte 0xe9
.Lx32t_unmap: .long 0
1:  ret

.Lx32t_alloc:                         # eax=bytes, preserves other registers
    pushad
    call .Lx32t_state
    mov ebx, dword ptr [edi]
    test ebx, ebx
    jnz 1f
    lea ebx, [edi + 32]
    lea edx, [ebx + 65536]
    mov dword ptr [edi + 4], edx
1:  test eax, eax
    jle .Lx32t_abort
    mov ecx, dword ptr [edi + 4]
    sub ecx, ebx
    cmp eax, ecx
    jbe 3f
    lea esi, [eax + 8]
    cmp esi, 65536
    jae 2f
    mov esi, 65536
2:  push edi
    push esi
    call .Lx32t_map
    pop esi
    pop edi
    test eax, eax
    jz .Lx32t_abort
    mov ebx, dword ptr [edi + 8]
    mov dword ptr [eax], ebx
    mov dword ptr [eax + 4], esi
    mov dword ptr [edi + 8], eax
    lea ebx, [eax + 8]
    add eax, esi
    jc .Lx32t_abort
    mov dword ptr [edi + 4], eax
    mov eax, dword ptr [esp + 28]
3:  add eax, ebx
    mov dword ptr [edi], eax
    mov dword ptr [esp + 28], ebx
    popad
    ret
.Lx32t_abort:
    .byte 0xe9
.Lx32t_trap: .long 0

.Lx32t_len:                           # esi=text, ecx=length
    mov edi, esi
    mov ecx, -1
    xor eax, eax
    repne scasb
    not ecx
    dec ecx
    js .Lx32t_abort
    ret

.Lx32t_concat:                        # eax=left, edx=right
    push ebx
    push edi
    push esi
    mov ebx, eax
    mov esi, edx
    call .Lx32t_len
    push ecx
    mov esi, ebx
    call .Lx32t_len
    mov eax, ecx
    add eax, dword ptr [esp]
    jo .Lx32t_abort
    inc eax
    call .Lx32t_alloc
    mov edi, eax
    rep movsb
    pop ecx
    mov esi, edx
    jmp .Lx32t_copy

.Lx32t_slice:                         # eax=text, ecx=start, edx=end
    push ebx
    push edi
    push esi
    mov ebx, ecx
    mov esi, eax
    call .Lx32t_len
    cmp edx, ecx
    ja .Lx32t_abort
    cmp ebx, edx
    ja .Lx32t_abort
    add esi, ebx
    mov ecx, edx
    sub ecx, ebx
    jmp .Lx32t_save

.Lx32t_space:
    cmp al, 32
    je 1f
    cmp al, 9
    je 1f
    cmp al, 10
    je 1f
    cmp al, 13
1:  ret

.Lx32t_trim:
    push ebx
    push edi
    push esi
    mov esi, eax
    call .Lx32t_len
1:  test ecx, ecx
    jz .Lx32t_save
    mov al, byte ptr [esi]
    call .Lx32t_space
    jne 2f
    inc esi
    dec ecx
    jmp 1b
2:  mov al, byte ptr [esi + ecx - 1]
    call .Lx32t_space
    jne .Lx32t_save
    dec ecx
    jnz 2b
    jmp .Lx32t_save

.Lx32t_snapshot:
    push ebx
    push edi
    push esi
    mov ecx, dword ptr [eax + 8]
    mov esi, dword ptr [eax]
.Lx32t_save:
    lea eax, [ecx + 1]
    call .Lx32t_alloc
    mov edi, eax
.Lx32t_copy:
    rep movsb
    mov byte ptr [edi], 0
    pop esi
    pop edi
    pop ebx
    ret

.Lx32t_itoa:                          # edx:eax=64-bit integer, ecx=unsigned flag
    push ebx
    push edi
    push esi
    sub esp, 28
    mov dword ptr [esp], 0            # neg flag
    test ecx, ecx
    jnz 1f
    test edx, edx
    jns 1f
    mov dword ptr [esp], 1
    neg eax
    adc edx, 0
    neg edx
1:  mov esi, edx                      # esi = hi
    mov edi, eax                      # edi = lo
    lea ecx, [esp + 27]               # write cursor (backwards)
    mov ebx, 10
2:  mov eax, esi
    xor edx, edx
    div ebx
    mov esi, eax                      # hi' = hi / 10
    mov eax, edi
    div ebx                           # (hi%10:lo) / 10 -> eax=lo', edx=digit
    mov edi, eax
    add dl, 48
    dec ecx
    mov byte ptr [ecx], dl
    mov eax, esi
    or eax, edi
    jnz 2b
    cmp dword ptr [esp], 0
    je 3f
    dec ecx
    mov byte ptr [ecx], 45
3:  mov esi, ecx
    lea ecx, [esp + 27]
    sub ecx, esi
    lea eax, [ecx + 1]
    call .Lx32t_alloc
    mov edi, eax
    rep movsb
    mov byte ptr [edi], 0
    add esp, 28
    pop esi
    pop edi
    pop ebx
    ret

.Lx32t_append:                        # eax=builder, edx=data, ecx=byte flag
    push ebx
    push edi
    push esi
    push edx
    mov ebx, eax
    test ecx, ecx
    jnz 1f
    mov esi, edx
    call .Lx32t_len
    jmp 2f
1:  mov ecx, 1
    mov esi, esp
2:  mov edx, dword ptr [ebx + 8]
    add edx, ecx
    jo .Lx32t_abort
    inc edx                           # include trailing NUL
    js .Lx32t_abort
    mov eax, dword ptr [ebx + 16]
    mov edi, dword ptr [ebx]
    cmp edx, eax
    jbe 4f
    test eax, eax
    jnz 3f
    mov eax, 32
3:  cmp eax, edx
    jae 5f
    add eax, eax
    jno 3b
    mov eax, edx
5:  pushad
    mov esi, eax
    call .Lx32t_map
    test eax, eax
    jz .Lx32t_abort
    mov ebx, dword ptr [esp + 16]
    mov esi, dword ptr [ebx]
    mov edi, eax
    mov ecx, dword ptr [ebx + 8]
    rep movsb
    mov ecx, dword ptr [ebx + 16]
    mov edx, dword ptr [esp + 28]
    mov dword ptr [ebx], eax
    mov dword ptr [ebx + 16], edx
    mov ebx, dword ptr [esp]             # saved edi is the previous buffer
    mov dword ptr [esp], eax             # restore new buffer into edi
    test ebx, ebx
    jz 6f
    call .Lx32t_release_buffer
6:  popad
4:  add edi, dword ptr [ebx + 8]
    rep movsb
    mov byte ptr [edi], 0
    dec edx
    mov dword ptr [ebx + 8], edx
    mov eax, ebx
    add esp, 4
    pop esi
    pop edi
    pop ebx
    ret

.Lx32t_map:
.Lx32t_linux_map:
    push ebp
    mov ecx, esi
    mov edx, 3
    mov esi, 0x22
    mov edi, -1
    xor ebx, ebx
    xor ebp, ebp
    mov eax, 192                      # mmap2
    int 0x80
    pop ebp
    cmp eax, -4095
    jb 1f
    xor eax, eax
1:  ret
.Lx32t_munmap:
    mov eax, 91
    int 0x80
    test eax, eax
    jnz .Lx32t_abort
    ret
.Lx32t_linux_end:
.Lx32t_win_map:
    push 4                            # PAGE_READWRITE
    push 0x3000                       # MEM_COMMIT | MEM_RESERVE
    push esi
    push 0
    .byte 0xff, 0x15
.Lx32t_va: .long 0
    ret
.Lx32t_release:
    push 0x8000
    push 0
    push ebx
    .byte 0xff, 0x15
.Lx32t_vf: .long 0
    test eax, eax
    jnz 1f
    push 101
    .byte 0xff, 0x15
.Lx32t_exit: .long 0
1:  ret
.Lx32t_win_end:

.Lx32_fmt64:                          # edx:eax=64-bit int, ecx=unsigned; formats into [ebp-32..ebp-1] -> ecx=ptr, edx=len
    mov dword ptr [ebp - 32], 0       # neg flag
    test ecx, ecx
    jnz 1f
    test edx, edx
    jns 1f
    mov dword ptr [ebp - 32], 1
    neg eax
    adc edx, 0
    neg edx
1:  mov esi, edx                      # hi
    mov edi, eax                      # lo
    lea ecx, [ebp - 1]
    mov ebx, 10
2:  mov eax, esi
    xor edx, edx
    div ebx
    mov esi, eax
    mov eax, edi
    div ebx
    mov edi, eax
    add dl, 48
    dec ecx
    mov byte ptr [ecx], dl
    mov eax, esi
    or eax, edi
    jnz 2b
    cmp dword ptr [ebp - 32], 0
    je 3f
    dec ecx
    mov byte ptr [ecx], 45
3:  lea edx, [ebp - 1]
    sub edx, ecx
.Lx32_fmt64_end:

.Lx32_sleep:                          # edx:eax = ms (signed i64)
    test edx, edx
    js 2f
    mov ecx, eax
    or ecx, edx
    jz 2f
    push ebx
    push esi
    mov ebx, 1000
    mov esi, eax                      # save ms_lo
    mov eax, edx                      # ms_hi
    xor edx, edx
    div ebx                           # eax = sec_hi, edx = rem_hi
    push eax                          # [esp] = sec_hi
    mov eax, esi                      # rem_hi:ms_lo
    div ebx                           # eax = sec_lo, edx = ms_rem (0..999)
    imul edx, edx, 1000000            # nsec_lo
    pop esi                           # sec_hi
    sub esp, 16
    mov dword ptr [esp + 0], eax      # tv_sec lo
    mov dword ptr [esp + 4], esi      # tv_sec hi
    mov dword ptr [esp + 8], edx      # tv_nsec lo
    mov dword ptr [esp + 12], 0       # tv_nsec hi
    push edi
1:  xor ebx, ebx                      # CLOCK_REALTIME = 0
    xor ecx, ecx                      # flags = 0
    lea edx, [esp + 4]                # &req64
    lea esi, [esp + 4]                # &rem64
    mov eax, 407                      # i386 SYS_clock_nanosleep_time64
    int 0x80
    cmp eax, -4                       # -EINTR
    je 1b
    cmp eax, -38                      # -ENOSYS fallback (< Linux 5.1)
    jne 3f
    mov eax, dword ptr [esp + 4]      # sec_lo
    mov edx, dword ptr [esp + 12]     # nsec_lo
    mov dword ptr [esp + 4], eax
    mov dword ptr [esp + 8], edx
    lea ebx, [esp + 4]
    lea ecx, [esp + 4]
4:  mov eax, 162                      # i386 SYS_nanosleep
    int 0x80
    cmp eax, -4
    je 4b
3:  pop edi
    add esp, 16
    pop esi
    pop ebx
2:  ret
.Lx32_sleep_end:

.Lx32_win_sleep:                      # edx:eax = ms (signed i64)
    test edx, edx
    js 9f
    mov ecx, eax
    or ecx, edx
    jz 9f
    push esi
    push edi
    mov esi, eax
    mov edi, edx
1:  test edi, edi
    jnz 2f
    test esi, esi
    jns 3f
2:  push 0x7fffffff
    .byte 0xff, 0x15
.Lx32_win_sleep_iat: .long 0
    sub esi, 0x7fffffff
    sbb edi, 0
    jmp 1b
3:  test esi, esi
    jz 4f
    push esi
    .byte 0xff, 0x15
.Lx32_win_sleep_iat2: .long 0
4:  pop edi
    pop esi
9:  ret
.Lx32_win_sleep_end:

.Lx32_now_ms:                         # -> edx:eax = Unix epoch ms (Y2038-safe)
    push ebx
    sub esp, 16
    xor ebx, ebx                      # CLOCK_REALTIME = 0
    mov ecx, esp
    mov eax, 403                      # i386 SYS_clock_gettime64
    int 0x80
    cmp eax, -38                      # -ENOSYS fallback
    jne 1f
    xor ebx, ebx
    mov ecx, esp
    mov eax, 265                      # i386 SYS_clock_gettime
    int 0x80
    mov eax, dword ptr [esp + 4]      # nsec32
    mov dword ptr [esp + 8], eax
    mov eax, dword ptr [esp + 0]      # sec32
    cdq
    mov dword ptr [esp + 4], edx
1:  mov eax, dword ptr [esp + 8]      # nsec
    xor edx, edx
    mov ecx, 1000000
    div ecx                           # eax = ms_frac
    mov ecx, eax
    mov eax, dword ptr [esp + 0]      # sec_lo
    mov ebx, 1000
    mul ebx                           # edx:eax = sec_lo * 1000
    mov ebx, dword ptr [esp + 4]      # sec_hi
    imul ebx, ebx, 1000
    add edx, ebx
    add eax, ecx
    adc edx, 0
    add esp, 16
    pop ebx
    ret
.Lx32_now_ms_end:

# 64-bit integer helpers: mul64, divmod64, sh64 (all take LHS on stack [esp+4..+8], RHS in edx:eax, mode in ecx; ret 8)
.Lx32m_start:
.Lx32m_abort:
    .byte 0xe9
.Lx32m_trap: .long 0

# mul64: [esp+4]=a_lo, [esp+8]=a_hi, edx:eax=b, ecx=mode(0=wrap,1=i64,2=u64,bit2=saturate) -> edx:eax
.Lx32m_mul64:
    push ebx
    push esi
    push edi
    # frame: [esp+16]=a_lo, [esp+20]=a_hi
    mov esi, dword ptr [esp + 16]     # a_lo
    mov edi, dword ptr [esp + 20]     # a_hi
    test ecx, ecx
    jnz .Lx32m_mul_chk
    # Wrap 64-bit multiply: p_lo = lo(a_lo*b_lo), p_hi = hi(a_lo*b_lo) + a_lo*b_hi + a_hi*b_lo
    mov ebx, eax                      # b_lo
    imul edi, eax                     # a_hi * b_lo
    imul edx, esi                     # a_lo * b_hi
    add edi, edx
    mov eax, esi
    mul ebx                           # edx:eax = a_lo * b_lo
    add edx, edi
    pop edi
    pop esi
    pop ebx
    ret 8
.Lx32m_mul_chk:
    push ecx                          # [esp+0]=mode
    push 0                            # [esp+0]=neg_res, [esp+4]=mode
    # frame shifted by 8: a_lo=esi, a_hi=edi, b_lo=eax, b_hi=edx
    test dword ptr [esp + 4], 1
    jz 1f
    # Signed: record result sign and take unsigned magnitudes
    mov ebx, edi
    xor ebx, edx
    shr ebx, 31
    mov dword ptr [esp], ebx          # neg_res
    test edi, edi
    jns 10f
    neg esi
    adc edi, 0
    neg edi
10: test edx, edx
    jns 1f
    neg eax
    adc edx, 0
    neg edx
1:  # Unsigned 64x64 -> 64 check: a=edi:esi, b=edx:eax
    mov ebx, eax                      # b_lo
    mov ecx, edx                      # b_hi
    test edi, edi
    jz 2f
    test ecx, ecx
    jnz .Lx32m_mul_ovf                # both high words nonzero -> >= 2^64
2:  # cross1 = a_lo * b_hi
    mov eax, esi
    mul ecx                           # edx:eax = a_lo * b_hi
    test edx, edx
    jnz .Lx32m_mul_ovf
    push eax                          # [esp] = cross1
    # cross2 = a_hi * b_lo
    mov eax, edi
    mul ebx                           # edx:eax = a_hi * b_lo
    test edx, edx
    jnz .Lx32m_mul_ovf2
    add eax, dword ptr [esp]          # cross_sum
    jc .Lx32m_mul_ovf2
    mov dword ptr [esp], eax
    # low product = a_lo * b_lo
    mov eax, esi
    mul ebx                           # edx:eax = a_lo * b_lo
    add edx, dword ptr [esp]          # p_hi
    jc .Lx32m_mul_ovf2
    add esp, 4
    test dword ptr [esp + 4], 1
    jz 9f
    # Signed range check on unsigned magnitude edx:eax
    cmp dword ptr [esp], 0
    jne 3f
    # Positive: must be <= 0x7FFFFFFF_FFFFFFFF
    test edx, edx
    js .Lx32m_mul_ovf
    jmp 9f
3:  # Negative: must be <= 0x80000000_00000000
    cmp edx, 0x80000000
    ja .Lx32m_mul_ovf
    jb 4f
    test eax, eax
    jnz .Lx32m_mul_ovf
4:  neg eax
    adc edx, 0
    neg edx
9:  add esp, 8
    pop edi
    pop esi
    pop ebx
    ret 8
.Lx32m_mul_ovf2:
    add esp, 4
.Lx32m_mul_ovf:
    test dword ptr [esp + 4], 4
    jz 1f
    mov eax, -1
    mov edx, -1
    test dword ptr [esp + 4], 1
    jz 9b                             # u64.MAX
    mov eax, dword ptr [esp]
    dec eax                           # 0 if negative, -1 if positive
    mov edx, eax
    xor edx, 0x80000000
    jmp 9b
1:
    add esp, 8
    pop edi
    pop esi
    pop ebx
    jmp .Lx32m_abort

# divmod64: [esp+4]=n_lo, [esp+8]=n_hi, edx:eax=d, ecx=mode(bit0=unsigned,bit1=rem,bit2=no_ovf) -> edx:eax
.Lx32m_divmod64:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    # [ebp+8]=n_lo, [ebp+12]=n_hi; allocate 24B locals at [ebp-36..-16]
    # [ebp-16]=d_lo, [ebp-20]=d_hi, [ebp-24]=mode, [ebp-28]=q_neg, [ebp-32]=r_neg
    sub esp, 24
    mov ebx, eax
    or ebx, edx
    jz .Lx32m_abort                   # div by zero
    mov dword ptr [ebp - 16], eax     # d_lo
    mov dword ptr [ebp - 20], edx     # d_hi
    mov dword ptr [ebp - 24], ecx     # mode
    mov dword ptr [ebp - 28], 0       # q_neg
    mov dword ptr [ebp - 32], 0       # r_neg
    mov esi, dword ptr [ebp + 8]      # n_lo
    mov edi, dword ptr [ebp + 12]     # n_hi
    test ecx, 1
    jnz 1f                            # unsigned
    # Signed: check i64.MIN / -1
    cmp edi, 0x80000000
    jne 10f
    test esi, esi
    jnz 10f
    cmp eax, -1
    jne 10f
    cmp edx, -1
    jne 10f
    test ecx, 2                       # rem?
    jz 11f
    xor eax, eax
    xor edx, edx
    jmp .Lx32m_div_ret
11: test ecx, 4                       # no_ovf?
    jz .Lx32m_abort
    mov eax, esi
    mov edx, edi
    jmp .Lx32m_div_ret
10: mov ebx, edi
    xor ebx, edx
    shr ebx, 31
    mov dword ptr [ebp - 28], ebx     # q_neg
    mov ebx, edi
    shr ebx, 31
    mov dword ptr [ebp - 32], ebx     # r_neg
    test edi, edi
    jns 12f
    neg esi
    adc edi, 0
    neg edi
12: test edx, edx
    jns 1f
    neg eax
    adc edx, 0
    neg edx
    mov dword ptr [ebp - 16], eax
    mov dword ptr [ebp - 20], edx
1:  # Unsigned 64-bit restoring binary division:
    # dividend/quotient in edi:esi, remainder in edx:eax (starts 0), divisor in [ebp-20]:[ebp-16]
    xor eax, eax
    xor edx, edx
    mov ecx, 64
2:  shl esi, 1
    rcl edi, 1
    rcl eax, 1
    rcl edx, 1
    jc 4f                             # 65th bit set -> rem >= 2^64 > d
    # Compare rem (edx:eax) >= d ([ebp-20]:[ebp-16])
    cmp edx, dword ptr [ebp - 20]
    jb 3f
    ja 4f
    cmp eax, dword ptr [ebp - 16]
    jb 3f
4:  sub eax, dword ptr [ebp - 16]
    sbb edx, dword ptr [ebp - 20]
    or esi, 1
3:  dec ecx
    jnz 2b
    # Now q = edi:esi, r = edx:eax
    test dword ptr [ebp - 24], 2
    jnz 5f
    # Return quotient
    mov eax, esi
    mov edx, edi
    cmp dword ptr [ebp - 28], 0
    je .Lx32m_div_ret
    jmp 6f
5:  # Return remainder
    cmp dword ptr [ebp - 32], 0
    je .Lx32m_div_ret
6:  neg eax
    adc edx, 0
    neg edx
.Lx32m_div_ret:
    add esp, 24
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret 8

# sh64: [esp+4]=v_lo, [esp+8]=v_hi, edx:eax=cnt, ecx=mode(0=shl,1=sar,2=shr) -> edx:eax
.Lx32m_sh64:
    test edx, edx
    jnz .Lx32m_abort
    cmp eax, 64
    jae .Lx32m_abort
    push ebx
    mov ebx, ecx                      # mode
    mov ecx, eax                      # cnt (0..63)
    mov eax, dword ptr [esp + 8]      # v_lo
    mov edx, dword ptr [esp + 12]     # v_hi
    test ebx, ebx
    jnz 1f
    # shl
    cmp cl, 32
    jae 10f
    shld edx, eax, cl
    shl eax, cl
    pop ebx
    ret 8
10: mov edx, eax
    shl edx, cl                       # i386 masks cl by 31 -> cl - 32!
    xor eax, eax
    pop ebx
    ret 8
1:  cmp ebx, 1
    jne 2f
    # sar (signed)
    cmp cl, 32
    jae 11f
    shrd eax, edx, cl
    sar edx, cl
    pop ebx
    ret 8
11: mov eax, edx
    sar eax, cl
    sar edx, 31
    pop ebx
    ret 8
2:  # shr (unsigned)
    cmp cl, 32
    jae 12f
    shrd eax, edx, cl
    shr edx, cl
    pop ebx
    ret 8
12: mov eax, edx
    shr eax, cl
    xor edx, edx
    pop ebx
    ret 8
.Lx32m_end:

# eax=path, ecx=0 (dir), 1 (file) or 2 (size), edx=Result storage for size.
.Lx32_linux_stat:
    push ebx
    push esi
    push edi
    mov ebx, eax
    mov esi, edx
    mov edi, ecx
    sub esp, 96
    mov ecx, esp
    mov eax, 195                      # i386 stat64
    int 0x80
    test eax, eax
    js .Lx32_stat_failed
    cmp edi, 2
    je .Lx32_stat_size
    mov eax, dword ptr [esp + 16]
    and eax, 0xf000
    inc edi
    shl edi, 14                      # S_IFDIR or S_IFREG
    cmp eax, edi
    sete al
    movzx eax, al
    jmp .Lx32_stat_done
.Lx32_stat_failed:
    neg eax
    cmp edi, 2
    je .Lx32_stat_err
    xor eax, eax
    jmp .Lx32_stat_done
.Lx32_stat_size:
    mov eax, 75                      # EOVERFLOW for negative 64-bit size
    xor edx, edx
    cmp dword ptr [esp + 48], 0
    jl .Lx32_stat_err
    mov eax, dword ptr [esp + 44]
    mov edx, dword ptr [esp + 48]
    xor ecx, ecx
    jmp .Lx32_stat_store
.Lx32_stat_err:
    xor edx, edx
    mov ecx, 1
.Lx32_stat_store:
    mov dword ptr [esi], ecx
    mov dword ptr [esi + 8], eax
    mov dword ptr [esi + 12], edx
    mov eax, esi
.Lx32_stat_done:
    add esp, 96
    pop edi
    pop esi
    pop ebx
    ret
.Lx32_linux_stat_end:

.Lx32_win_stat:
    push esi
    push edi
    mov esi, edx
    mov edi, ecx
    sub esp, 36                      # WIN32_FILE_ATTRIBUTE_DATA
    push esp
    push 0
    push eax
    .byte 0xff, 0x15
.Lx32_stat_attrs: .long 0            # GetFileAttributesExA
    test eax, eax
    jz .Lx32_win_failed
    test byte ptr [esp], 16
    setne al
    movzx eax, al
    cmp edi, 2
    je .Lx32_win_size
    xor eax, edi
    jmp .Lx32_win_done
.Lx32_win_failed:
    cmp edi, 2
    jne .Lx32_win_done
    .byte 0xff, 0x15
.Lx32_stat_error: .long 0            # GetLastError
    jmp .Lx32_win_err
.Lx32_win_size:
    test eax, eax
    mov eax, 267                     # ERROR_DIRECTORY
    jnz .Lx32_win_err
    mov eax, 534                     # ERROR_ARITHMETIC_OVERFLOW
    cmp dword ptr [esp + 28], 0
    jl .Lx32_win_err
    mov eax, dword ptr [esp + 32]
    mov edx, dword ptr [esp + 28]
    xor ecx, ecx
    jmp .Lx32_win_store
.Lx32_win_err:
    xor edx, edx
    mov ecx, 1
.Lx32_win_store:
    mov dword ptr [esi], ecx
    mov dword ptr [esi + 8], eax
    mov dword ptr [esi + 12], edx
    mov eax, esi
.Lx32_win_done:
    add esp, 36
    pop edi
    pop esi
    ret
.Lx32_win_stat_end:

# Binary I/O: eax=path, edx=buffer, ecx=length, esi=0 (read) or file mode.
# Text write: eax=path, ecx=text, edx=out Result, esi=-1.
# Keep the mode, optional Result and starting buffer on the stack. Retry partial
# transfers, accept EOF only on reads and preserve the first error through close.
.macro X32_FILE_IO windows
    push ebx
    push esi
    push edi
    mov ebx, eax
    cmp esi, -1
    jne 10f
    push ecx
    push edx
    push 0644
    mov esi, ecx
    mov edi, ecx
    mov ecx, -1
    xor eax, eax
    repne scasb
    not ecx
    mov edi, ecx
    dec edi
.if \windows
    mov eax, 534
.else
    mov eax, -75
.endif
    js 8f
    jmp 11f
10: push edx
    push 0
    push esi
    mov esi, edx
    mov edi, ecx
11:
.if \windows
    cmp dword ptr [esp], 0
    push 0
    push 0x80
    je 12f
    push 2                           # CREATE_ALWAYS
    push 0
    push 0
    push 0x40000000
    jmp 13f
12: push 3                           # OPEN_EXISTING
    push 0
    push .Lwin_read_share
    push 0x80000000
13: push ebx
    .byte 0xff, 0x15
.Lx32_write_open: .long 0
    mov ebx, eax
    cmp eax, -1
    je .Lx32_win_last_error
.else
    mov ecx, 0x8000                  # O_LARGEFILE
    mov edx, dword ptr [esp]
    test edx, edx
    jz .Lx32_linux_open
    or ecx, 577                      # O_WRONLY | O_CREAT | O_TRUNC
.Lx32_linux_open:
    mov eax, 5
    int 0x80
    cmp eax, -4
    je .Lx32_linux_open
    test eax, eax
    js 8f
    mov ebx, eax
.endif
1:  test edi, edi
    jz 5f
.if \windows
    cmp dword ptr [esp], 0
    push 0                           # DWORD transferred
    mov eax, esp
    push 0
    push eax
    push edi
    push esi
    push ebx
    je 12f
    .byte 0xff, 0x15
.Lx32_write_data: .long 0
    jmp 13f
12: .byte 0xff, 0x15
.Lx32_read_data: .long 0
13: test eax, eax
    pop eax
    jz .Lx32_win_last_error
.else
    mov eax, 3
    cmp dword ptr [esp], 0
    je 12f
    inc eax
12: mov ecx, esi
    mov edx, edi
    int 0x80
    cmp eax, -4
    je 1b
    test eax, eax
    js 4f
.endif
    test eax, eax
    jnz 2f
    cmp dword ptr [esp], 0
    jne 3f
    xor edi, edi                     # EOF
    jmp 5f
2:  add esi, eax
    sub edi, eax
    jmp 1b
.if \windows
.Lx32_win_last_error:
    .byte 0xff, 0x15
.Lx32_write_error: .long 0
    cmp ebx, -1
    je 8f
    jmp 4f
3:  mov eax, 29                      # ERROR_WRITE_FAULT
.else
3:  mov eax, -5                      # EIO
.endif
4:  mov edi, eax
5:
.if \windows
    push ebx
    .byte 0xff, 0x15
.Lx32_write_close: .long 0
    mov ebx, -1
    test edi, edi
    jnz 7f
    test eax, eax
    jz .Lx32_win_last_error
.else
    mov eax, 6
    int 0x80
    test edi, edi
    jnz 7f
    test eax, eax
    js 8f
.endif
    mov eax, esi
    sub eax, dword ptr [esp + 8]
    xor ecx, ecx
    jmp 9f
7:  mov eax, edi
8:
.if !\windows
    neg eax
.endif
    mov ecx, 1
9:  add esp, 4
    pop edx
    test edx, edx
    jz 14f
    mov dword ptr [edx], ecx
    mov dword ptr [edx + 8], eax
    mov dword ptr [edx + 12], 0
    mov eax, edx
    jmp 15f
14: test ecx, ecx
    jz 15f
    mov eax, -1                      # raw I/O failure
15: add esp, 4
    pop edi
    pop esi
    pop ebx
    ret
.endm
.Lx32_linux_io:
    X32_FILE_IO 0
.Lx32_linux_io_end:
.Lx32_win_io:
    X32_FILE_IO 1
.Lx32_win_io_end:

# Linux i386 stdout/stderr write-all template (ecx=buf, edx=len) (#172)
.macro X32_LIN_WR is_err, pfx
\pfx\()_start:
    test edx, edx
    jz 9f
    push ebx
1:  mov eax, 4                      # Linux i386 SYS_write
.if \is_err
    mov ebx, 2                      # stderr
.else
    mov ebx, 1                      # stdout
.endif
    int 0x80
    test eax, eax
    jle 2f
    add ecx, eax
    sub edx, eax
    ja 1b
    jmp 8f
2:  cmp eax, -4                     # -EINTR
    je 1b
    cmp eax, -11                    # -EAGAIN
    jne 3f
    push ecx
    push edx
    push 4                          # events = POLLOUT (4), revents = 0
.if \is_err
    push 2                          # fd = 2
.else
    push 1                          # fd = 1
.endif
    mov ebx, esp                    # struct pollfd *fds
    mov ecx, 1                      # nfds = 1
    mov edx, -1                     # timeout = -1
    mov eax, 168                    # Linux i386 SYS_poll
    int 0x80
    add esp, 8
    pop edx
    pop ecx
    jmp 1b
3:
.if !\is_err
    mov ebx, 1
    mov eax, 252                    # Linux i386 SYS_exit_group(1)
    int 0x80
.endif
8:  pop ebx
9:
\pfx\()_end:
.endm
X32_LIN_WR 0, .Lx32_lin_wro
X32_LIN_WR 1, .Lx32_lin_wre

# Windows PE32 stdout/stderr write-all template (ecx=buf, edx=len) (#172)
.macro X32_WIN_WR is_err, pfx
\pfx\()_start:
    test edx, edx
    jz 9f
    push ebx
    push esi
    push edi
    mov esi, ecx
    mov edi, edx
.if \is_err
    push -12                        # STD_ERROR_HANDLE
.else
    push -11                        # STD_OUTPUT_HANDLE
.endif
    .byte 0xff, 0x15
\pfx\()_gsh: .long 0                # GetStdHandle
    mov ebx, eax
    cmp ebx, -1
    je 3f
    test ebx, ebx
    jz 3f
    sub esp, 4                      # DWORD written
1:  mov dword ptr [esp], 0
    mov eax, esp
    push 0                          # lpOverlapped = NULL
    push eax                        # lpNumberOfBytesWritten
    push edi                        # nNumberOfBytesToWrite
    push esi                        # lpBuffer
    push ebx                        # hFile
    .byte 0xff, 0x15
\pfx\()_wf: .long 0                 # WriteFile
    test eax, eax
    jz 2f
    mov eax, dword ptr [esp]
    test eax, eax
    jz 2f
    add esi, eax
    sub edi, eax
    ja 1b
    add esp, 4
    jmp 8f
2:  add esp, 4
3:
.if !\is_err
    push 1
    .byte 0xff, 0x15
\pfx\()_ep: .long 0                 # ExitProcess(1)
.endif
8:  pop edi
    pop esi
    pop ebx
9:
\pfx\()_end:
.endm
X32_WIN_WR 0, .Lx32_win_wro
X32_WIN_WR 1, .Lx32_win_wre

.code64

.Lx32_s_main:   .asciz "main"
.Lx32_s_true:   .asciz "true"
.Lx32_s_false:  .asciz "false"
.Lx32_s_empty:  .asciz ""
.Lx32_s_sh:     .asciz "/bin/sh"
.Lx32_s_dashc:  .asciz "-c"
.Lx32_s_cmd:    .asciz "cmd.exe /c "
.Lx32_s_trap:   .asciz "runtime error\n"
.Lx32_s_nop:    .asciz "nop"
.Lx32_s_pause:  .asciz "pause"
.Lx32_s_mfence: .asciz "mfence"
.Lx32_s_hlt:    .asciz "hlt"
.Lx32_s_cli:    .asciz "cli"
.Lx32_s_sti:    .asciz "sti"
.Lx32_e_nomain: .asciz "error[E0302]: missing entry point function 'main'\n  caused by: executable targets require either 'function main()' or top-level statements\n  help / what you can do: add 'function main() { ... }' to your source file\n"
.Lx32_ty_size:
    # 0=VOID,1=I64,2=BOOL,3=STR,4=PTR,5=I8,6=I16,7=I32,8=U8,9=U16,10=U32,11=U64,12=F32,13=F64
    .byte 0, 8, 1, 4, 4, 1, 2, 4, 1, 2, 4, 8, 4, 4, 0, 0
