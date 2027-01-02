# compiler/backend/arm64/win64_helpers.s - Windows ARM64 (AArch64 PE32+) Runtime Helpers
# Direct kernel32.dll IAT calls using standard AAPCS64 calling convention (x0..x7, zero shadow space).
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT

# a64_emit_win_call(edi=WIN_IAT_*) - emits: adrp x16, idata_page; ldr x16, [x16, #slot*8]; blr x16
.global a64_emit_win_call
a64_emit_win_call:
    push rbx
    push r12
    mov r12d, edi
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000010                     # adrp x16, #0
    call a64_emit32
    mov edi, ebx
    mov esi, PATCH_IAT
    mov edx, r12d
    call patch_add_plain
    mov edi, r12d
    shl edi, 10
    or edi, 0xF9400210                      # ldr x16, [x16, #(slot * 8)]
    call a64_emit32
    mov edi, 0xD63F0200                     # blr x16
    call a64_emit32
    pop r12
    pop rbx
    ret

# a64_emit_win_write_fd(edi=std_handle: -11 stdout, -12 stderr): writes (x1=buf, x2=len) preserving x19..x30 & sp
.global a64_emit_win_write_fd
a64_emit_win_write_fd:
    push rbx
    mov ebx, edi
    WORD_PAIR 0xA9BD7BFD, 0xA90153F3  # stp x29, x30, [sp, #-48]! ; stp x19, x20, [sp, #16]
    WORD_PAIR 0xAA0103F3, 0xAA0203F4  # mov x19, x1 (buf) ; mov x20, x2 (len)
    xor edi, edi
    movsxd rsi, ebx
    call a64_mov_imm64                      # x0 = STD_OUTPUT/ERROR_HANDLE
    mov edi, WIN_IAT_GET_STD_HANDLE; call a64_emit_win_call
    WORD_PAIR 0xAA1303E1, 0xAA1403E2  # mov x1, x19 (buf) ; mov x2, x20 (len)
    WORD_PAIR 0x910083E3, 0xD2800004  # add x3, sp, #32 (&written) ; mov x4, #0 (NULL)
    mov edi, WIN_IAT_WRITE_FILE; call a64_emit_win_call
    WORD_PAIR 0xA94153F3, 0xA8C37BFD  # ldp x19, x20, [sp, #16] ; ldp x29, x30, [sp], #48
    pop rbx
    ret

# a64_win_emit_fs_os_helpers(rdi=g_used_helpers, rsi=&g_helper_offs)
.global a64_win_emit_fs_os_helpers
a64_win_emit_fs_os_helpers:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14; push r15
    mov rbx, rdi
    mov r12, rsi

    # --- HELPER_FS_READ_FILE(x0=path, x1=out_res) -> x0=out_res (Result<str, i64>) ---
    bt rbx, HELPER_FS_READ_FILE
    jnc .Lw64_wf
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_FILE * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0103F3; call a64_emit32    # x19 = out_res
    # Open the current file for reading and allow the path to be replaced.
    mov edi, 1; mov esi, 0x80000000; call a64_mov_imm64
    mov edi, 0xD2800002 | (.Lwin_read_share << 5); call a64_emit32
    WORD_PAIR 0xD2800003, 0xD2800064  # x3 = 0 ; x4 = 3
    WORD_PAIR 0xD2801005, 0xD2800006  # x5 = 0x80 ; x6 = 0
    mov edi, WIN_IAT_CREATE_FILE_A; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32    # cmn x0, #1 (INVALID_HANDLE_VALUE)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [1] b.eq err_gle
    WORD_PAIR 0xAA0003F4, 0xD2800001  # x20 = hFile ; x1 = NULL
    mov edi, WIN_IAT_GET_FILE_SIZE; call a64_emit_win_call
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = size (low 32)
    mov edi, 9; mov esi, 0xFF00; call a64_mov_imm64
    mov edi, 0xEB0902BF; call a64_emit32    # cmp x21, #0xFF00
    mov edi, 9; call a64_emit_bcond_ph; mov r13, rax # b.ls sz_ok
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xD2800360; call a64_emit32    # x0 = 27
    call a64_emit_b_ph; push rax            # [2] b err_code
    # sz_ok:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910006A0; call a64_emit32    # x0 = size + 1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORDS
    .long 0xAA0003F6         # x22 = buf
    .long 0xB90003FF         # str wzr, [sp] (nread = 0)
    .long 0xAA1403E0         # x0 = hFile
    .long 0xAA1603E1         # x1 = buf
    .long 0xAA1503E2         # x2 = size
    .long 0x910003E3         # x3 = sp (&nread)
    .long 0xD2800004         # x4 = NULL
    WORDS_END
    mov edi, WIN_IAT_READ_FILE; call a64_emit_win_call
    WORD_PAIR 0xB94003E9, 0x38296ADF  # ldr w9, [sp] ; strb wzr, [x22, x9]
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    WORD_PAIR 0xF900027F, 0xF9000676  # str xzr, [x19, #0] ; str x22, [x19, #8]
    call a64_emit_b_ph; mov r14, rax        # b done
    # err_gle:
    pop r15                                 # [2] err_code b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    WORD_PAIR 0xD2800029, 0xF9000269  # x9 = 1
    mov edi, 0xF9000660; call a64_emit32
    # done:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_FS_WRITE_FILE(x0=path, x1=data, x2=out_res) -> x0=out_res (Result<i64, i64>) ---
.Lw64_wf:
    bt rbx, HELPER_FS_WRITE_FILE
    jnc .Lw64_ex
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_WRITE_FILE * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0203F3, 0xAA0003F4  # x19 = out_res ; x20 = path
    WORD_PAIR 0xAA0103F5, 0xAA0103E0  # x21 = data
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F6, 0xAA1403E0  # x22 = len ; x0 = path
    mov edi, 1; mov esi, 0x40000000; call a64_mov_imm64 # GENERIC_WRITE
    WORDS
    .long 0xD2800002         # share = 0
    .long 0xD2800003         # sec = NULL
    .long 0xD2800044         # CREATE_ALWAYS = 2
    .long 0xD2801005         # 0x80
    .long 0xD2800006         # NULL
    WORDS_END
    mov edi, WIN_IAT_CREATE_FILE_A; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; mov r13, rax # b.eq err
    WORDS
    .long 0xAA0003F4         # x20 = hFile
    .long 0xAA1503E1         # x1 = data
    .long 0xAA1603E2         # x2 = len
    .long 0x910003E3         # x3 = sp (&written)
    .long 0xD2800004         # x4 = NULL
    WORDS_END
    mov edi, WIN_IAT_WRITE_FILE; call a64_emit_win_call
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    WORD_PAIR 0xF900027F, 0xF9000676
    call a64_emit_b_ph; mov r14, rax
    # err:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    WORD_PAIR 0xD2800029, 0xF9000269
    mov edi, 0xF9000660; call a64_emit32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_FS_EXISTS(x0=path) -> x0=0/1 ---
.Lw64_ex:
    bt rbx, HELPER_FS_EXISTS
    jnc .Lw64_rm
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, WIN_IAT_GET_FILE_ATTR; call a64_emit_win_call
    WORD_PAIR 0x3100041F, 0x9A9F07E0  # cmn w0, #1 (INVALID_FILE_ATTRIBUTES) ; cset x0, ne
    WORD_PAIR 0xA8C17BFD, 0xD65F03C0  # ldp x29, x30, [sp], #16 ; ret

    # --- HELPER_FS_REMOVE(x0=path, x1=out_res) -> x0=out_res ---
.Lw64_rm:
    bt rbx, HELPER_FS_REMOVE
    jnc .Lw64_ac
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_REMOVE * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0103F3; call a64_emit32    # x19 = out_res
    mov edi, WIN_IAT_DELETE_FILE_A; call a64_emit_win_call
    mov edi, 0; call a64_emit_cbz_ph; mov r13, rax # cbz err
    WORD_PAIR 0xF900027F, 0xF900067F
    call a64_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    WORD_PAIR 0xD2800029, 0xF9000269
    mov edi, 0xF9000660; call a64_emit32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_OS_ARGC() -> x0=argc (tokenizes GetCommandLineA) ---
.Lw64_ac:
    bt rbx, HELPER_OS_ARGC
    jnc .Lw64_ag
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, WIN_IAT_GET_CMD_LINE_A; call a64_emit_win_call
    # x0 = p, x9 = count = 0
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov r13, qword ptr [rip + g_code_len]   # skip_ws:
    mov edi, 0x3940000A; call a64_emit32    # ldrb w10, [x0]
    mov edi, 10; call a64_emit_cbz_ph; push rax # [1] done
    mov edi, 0x7100815F; call a64_emit32    # cmp w10, #32 (' ')
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x7100255F; call a64_emit32    # cmp w10, #9 ('\t')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax # b.ne start_tok
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # start_tok:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0x7100895F; call a64_emit32    # cmp w10, #34 ('"')
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax # b.ne unq_loop
    mov edi, 0x91000400; call a64_emit32    # skip opening '"'
    mov r15, qword ptr [rip + g_code_len]   # q_loop:
    mov edi, 0x3940000A; call a64_emit32
    mov edi, 10; call a64_emit_cbz_ph; push rax # [2] done
    WORD_PAIR 0x91000400, 0x7100895F  # cmp w10, #34
    mov edi, 0; call a64_emit_bcond_ph      # b.eq skip_ws
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    call a64_emit_b_ph; mov edi, eax; mov esi, r15d; call a64_patch_b26
    # unq_loop:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x3940000A; call a64_emit32
    mov edi, 10; call a64_emit_cbz_ph; push rax # [3] done
    mov edi, 0x7100815F; call a64_emit32    # ' '
    mov edi, 0; call a64_emit_bcond_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x7100255F; call a64_emit32    # '\t'
    mov edi, 0; call a64_emit_bcond_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x91000400; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r15d; call a64_patch_b26
    # done:
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b19             # [3]
    pop rdi; call a64_patch_b19             # [2]
    pop rdi; call a64_patch_b19             # [1]
    WORD_PAIR 0xAA0903E0, 0xA8C17BFD  # mov x0, x9
    mov edi, 0xD65F03C0; call a64_emit32

    # --- HELPER_OS_ARG(x0=idx, x1=out_opt) -> x0=out_opt (str?) ---
.Lw64_ag:
    bt rbx, HELPER_OS_ARG
    jnc .Lw64_ev
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0103F4  # x19 = target_idx ; x20 = out_opt
    mov edi, 0xF100027F; call a64_emit32  # cmp x19, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax # b.lt none
    mov edi, WIN_IAT_GET_CMD_LINE_A; call a64_emit_win_call
    WORD_PAIR 0xAA0003F5, 0xD2800016  # x21 = p ; x22 = cur_idx = 0
    mov r13, qword ptr [rip + g_code_len]   # skip_ws:
    mov edi, 0x394002AA; call a64_emit32    # ldrb w10, [x21]
    mov edi, 10; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax # cbz none
    mov edi, 0x7100815F; call a64_emit32    # ' '
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x7100255F; call a64_emit32    # '\t'
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910006B5; call a64_emit32    # add x21, x21, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # start_tok: x11 = tok_start, scan to end -> x12 = tok_end
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x7100895F; call a64_emit32    # '"'
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax # b.ne unq
    mov edi, 0x910006B5; call a64_emit32    # skip '"'
    mov edi, 0xAA1503EB; call a64_emit32    # x11 = start
    mov r15, qword ptr [rip + g_code_len]   # q_scan:
    mov edi, 0x394002AA; call a64_emit32
    mov edi, 10; call a64_emit_cbz_ph; push rax # [1] q_end_nul
    mov edi, 0x7100895F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; push rax # [2] q_end_qt
    mov edi, 0x910006B5; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r15d; call a64_patch_b26
    # q_end_qt: x12 = x21, advance x21 past '"'
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    WORD_PAIR 0xAA1503EC, 0x910006B5  # x12 = end ; x21++
    call a64_emit_b_ph; push rax            # [3] b have_tok
    # q_end_nul:
    pop r15                                 # [3] have_tok
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xAA1503EC; call a64_emit32
    call a64_emit_b_ph; push rax            # [4] b have_tok
    # unq:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1503EB; call a64_emit32    # x11 = start
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x394002AA; call a64_emit32
    mov edi, 10; call a64_emit_cbz_ph; push rax # [5]
    mov edi, 0x7100815F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; push rax # [6]
    mov edi, 0x7100255F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; push rax # [7]
    mov edi, 0x910006B5; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b19             # [7]
    pop rdi; call a64_patch_b19             # [6]
    pop rdi; call a64_patch_b19             # [5]
    mov edi, 0xAA1503EC; call a64_emit32    # x12 = end
    # have_tok:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [4]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xEB1302DF; call a64_emit32    # cmp x22, x19
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq found
    mov edi, 0x910006D6; call a64_emit32    # add x22, x22, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # found: copy [x11..x12) into HELPER_STR_ALLOC(len+1)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xAA0B03F5, 0xCB0B0196  # x21 = start ; sub x22, x12, x11 (len)
    mov edi, 0x910006C0; call a64_emit32  # add x0, x22, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F3, 0xAA1503E1  # x19 = dst_base ; x1 = src
    mov edi, 0xAA1603E2; call a64_emit32  # x2 = len
    call a64_emit_memcpy_x0_x1_x2
    WORD_PAIR 0x3900001F, 0xD2800029  # strb wzr, [x0]
    WORD_PAIR 0xF9000289, 0xF9000693  # str #1, [x20, #0] ; str x19, [x20, #8]
    call a64_emit_b_ph; mov r15, rax
    # none:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    WORD_PAIR 0xF900029F, 0xF900069F
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1403E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_OS_ENV(x0=name, x1=out_opt) -> x0=out_opt (str?) ---
.Lw64_ev:
    bt rbx, HELPER_OS_ENV
    jnc .Lw64_nm
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ENV * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0103F4  # x19 = name ; x20 = out_opt
    WORD_PAIR 0xD2800001, 0xD2800002  # lpBuffer = NULL ; nSize = 0
    mov edi, WIN_IAT_GET_ENV_VAR_A; call a64_emit_win_call
    mov edi, 0; call a64_emit_cbz_ph; mov r13, rax # not found
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = needed (incl NUL)
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F6, 0xAA1303E0  # x22 = buf ; x0 = name
    WORD_PAIR 0xAA1603E1, 0xAA1503E2  # x1 = buf ; x2 = needed
    mov edi, WIN_IAT_GET_ENV_VAR_A; call a64_emit_win_call
    WORD_PAIR 0xD2800029, 0xF9000289
    mov edi, 0xF9000696; call a64_emit32
    call a64_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xF900029F, 0xF900069F
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1403E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_OS_NOW_MS() -> x0=ms ---
.Lw64_nm:
    bt rbx, HELPER_OS_NOW_MS
    jnc .Lw64_ex2
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, WIN_IAT_GET_TICK_CNT64; call a64_emit_win_call
    WORD_PAIR 0xA8C17BFD, 0xD65F03C0

    # --- HELPER_OS_EXIT(x0=code) ---
.Lw64_ex2:
    bt rbx, HELPER_OS_EXIT
    jnc .Lw64_ret
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXIT * 8], rax
    mov edi, WIN_IAT_EXIT_PROCESS; call a64_emit_win_call

.Lw64_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_win_emit_fs_read_line(rdi=&g_helper_offs) - HELPER_FS_READ_LINE(x0=&out_opt)
.global a64_win_emit_fs_read_line
a64_win_emit_fs_read_line:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_LINE * 8], rax
    call a64_emit_net_pro
    WORDS
    .long 0xD10103FF         # sub sp, sp, #64 ([sp..23]=sb, [sp+32]=ch, [sp+40]=nread)
    .long 0xAA0003F3         # x19 = out_opt
    .long 0xD2800014         # x20 = got_any = 0
    .long 0xF90003FF         # sb = {0,0,0}
    .long 0xF90007FF
    .long 0xF9000BFF
    .long 0x92800120         # mov x0, #-10 (STD_INPUT_HANDLE)
    WORDS_END
    mov edi, WIN_IAT_GET_STD_HANDLE; call a64_emit_win_call
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = hStdin
    mov r13, qword ptr [rip + g_code_len]   # read_loop:
    WORDS
    .long 0xB9002BFF         # str wzr, [sp, #40] (nread=0)
    .long 0xAA1503E0         # x0 = hStdin
    .long 0x910083E1         # x1 = sp+32 (&ch)
    .long 0xD2800022         # x2 = 1
    .long 0x9100A3E3         # x3 = sp+40 (&nread)
    .long 0xD2800004         # x4 = NULL
    WORDS_END
    mov edi, WIN_IAT_READ_FILE; call a64_emit_win_call
    mov edi, 0; call a64_emit_cbz_ph; push rax # [1] eof
    mov edi, 0xB9402BE9; call a64_emit32    # ldr w9, [sp, #40]
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] eof
    WORD_PAIR 0xD2800034, 0x394083E1  # x20 = 1 ; ldrb w1, [sp, #32]
    mov edi, 0x7100283F; call a64_emit32  # cmp w1, #10 ('\n')
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq done_line
    mov edi, 0x910003E0; call a64_emit32    # x0 = sp (&sb)
    mov edi, HELPER_SB_APPEND_BYTE; xor esi, esi; call a64_emit_bl_helper
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # done_line: strip trailing '\r'
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF94007E9; call a64_emit32
    mov edi, 9; call a64_emit_cbz_ph; push rax # [3] finish
    WORD_PAIR 0xF94003EA, 0xD1000529
    WORD_PAIR 0x3869694B, 0x7100357F  # '\r'
    mov edi, 1; call a64_emit_bcond_ph; push rax # [4] finish
    mov edi, 0xF90007E9; call a64_emit32
    call a64_emit_b_ph; push rax            # [5] finish
    # eof:
    mov rsi, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 24]; call a64_patch_b19 # [2]
    mov rdi, qword ptr [rsp + 32]; call a64_patch_b19 # [1]
    mov edi, 20; call a64_emit_cbnz_ph; push rax # [6] finish
    WORD_PAIR 0xF900027F, 0xF900067F
    call a64_emit_b_ph; mov r15, rax        # exit
    # finish:
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b19             # [6]
    pop rdi; call a64_patch_b26             # [5]
    pop rdi; call a64_patch_b19             # [4]
    pop rdi; call a64_patch_b19             # [3]
    add rsp, 16                             # drop [1],[2]
    mov edi, 0x910003E0; call a64_emit32
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F5, 0x910003E0
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xD2800029, 0xF9000269
    mov edi, 0xF9000675; call a64_emit32
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    WORD_PAIR 0xAA1303E0, 0x910103FF  # add sp, sp, #64
    call a64_emit_net_epi
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_win_emit_fs_raw_io(rdi=&g_helper_offs) - HELPER_FS_RAW_IO(x0=path, x1=ptr, x2=len, x3=mode) -> x0
.global a64_win_emit_fs_raw_io
a64_win_emit_fs_raw_io:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0103F4  # x19 = path ; x20 = ptr
    WORD_PAIR 0xAA0203F5, 0xAA0303F6  # x21 = len ; x22 = mode
    mov edi, 22; call a64_emit_cbnz_ph; push rax # [1] mode!=0 -> write
    # Read branch
    mov edi, 1; mov esi, 0x80000000; call a64_mov_imm64
    mov edi, 0xD2800002 | (.Lwin_read_share << 5); call a64_emit32
    WORD_PAIR 0xD2800003, 0xD2800064
    WORD_PAIR 0xD2801005, 0xD2800006
    mov edi, WIN_IAT_CREATE_FILE_A; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; push rax # [2] b.eq err
    WORD_PAIR 0xAA0003F3, 0xD2800016  # x19 = hFile ; x22 = total = 0
    mov r13, qword ptr [rip + g_code_len]   # rd_loop:
    mov edi, 0xEB1502DF; call a64_emit32    # cmp x22, x21
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax # b.hs rd_done
    WORDS
    .long 0xB90003FF         # str wzr, [sp]
    .long 0xAA1303E0         # x0 = hFile
    .long 0x8B160281         # x1 = x20 + x22
    .long 0xCB1602A2         # x2 = x21 - x22
    .long 0x910003E3         # x3 = sp (&nread)
    .long 0xD2800004
    WORDS_END
    mov edi, WIN_IAT_READ_FILE; call a64_emit_win_call
    mov edi, 0; call a64_emit_cbz_ph; push rax # [3] rd_done
    mov edi, 0xB94003E9; call a64_emit32    # ldr w9, [sp]
    mov edi, 9; call a64_emit_cbz_ph; mov r15, rax # cbz rd_done
    mov edi, 0x8B0902D6; call a64_emit32    # add x22, x22, x9
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # rd_done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    pop rdi; call a64_patch_b19             # [3]
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xAA1603E0; call a64_emit32
    call a64_emit_b_ph; push rax            # [4] ret
    # Write branch: CreateFileA(path, GENERIC_WRITE, 0, 0, CREATE_ALWAYS=2, 0x80, 0)
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 1; mov esi, 0x40000000; call a64_mov_imm64
    WORDS
    .long 0xD2800002
    .long 0xD2800003
    .long 0xD2800044
    .long 0xD2801005
    .long 0xD2800006
    WORDS_END
    mov edi, WIN_IAT_CREATE_FILE_A; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; push rax # [5] b.eq err
    WORDS
    .long 0xAA0003F3
    .long 0xB90003FF
    .long 0xAA1403E1         # x1 = ptr
    .long 0xAA1503E2         # x2 = len
    .long 0x910003E3         # x3 = sp (&written)
    .long 0xD2800004
    WORDS_END
    mov edi, WIN_IAT_WRITE_FILE; call a64_emit_win_call
    WORD_PAIR 0xAA0003F6, 0xAA1303E0  # x22 = ok
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 22; call a64_emit_cbz_ph; push rax # [6] err
    mov edi, 0xB94003E0; call a64_emit32    # ldr w0, [sp] (written)
    call a64_emit_b_ph; mov r14, rax        # ret
    # err:
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b19             # [6]
    pop rdi; call a64_patch_b19             # [5]
    pop r15                                 # [4] rd ret b
    pop rdi; call a64_patch_b19             # [2]
    pop rax                                 # [1]
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r15d; call a64_patch_b26
    mov edi, r14d; call a64_patch_b26
    call a64_emit_net_epi
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_win_emit_ext_fs_os(): extended fs (mkdir/rmdir/rename/chdir/stat/listDir) & os (pid/sleep/cwd/exec)
.global a64_win_emit_ext_fs_os
a64_win_emit_ext_fs_os:
    push rbp; mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14; push r15
    lea r12, [rip + g_helper_offs]

    # --- HELPER_FS_PATH_OP(x0=p1, x1=p2, x2=out_res, x3=op: 0=mkdir,1=rmdir,2=rename,3=chdir) ---
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP
    jz .Lw64e_stat
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_PATH_OP * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0203F3, 0xAA0303F4  # x19 = out_res ; x20 = op
    # op==0: CreateDirectoryA(p1, NULL)
    mov edi, 20; call a64_emit_cbnz_ph; mov r13, rax
    mov edi, 0xD2800001; call a64_emit32
    mov edi, WIN_IAT_CREATE_DIR_A; call a64_emit_win_call
    call a64_emit_b_ph; mov qword ptr [rbp - 8], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # op==1: RemoveDirectoryA(p1)
    mov edi, 0xF100069F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    mov edi, WIN_IAT_REMOVE_DIR_A; call a64_emit_win_call
    call a64_emit_b_ph; mov qword ptr [rbp - 16], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # op==2: MoveFileA(p1, p2)
    mov edi, 0xF1000A9F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    mov edi, WIN_IAT_MOVE_FILE_A; call a64_emit_win_call
    call a64_emit_b_ph; mov qword ptr [rbp - 24], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # op==3: SetCurrentDirectoryA(p1)
    mov edi, WIN_IAT_SET_CUR_DIR_A; call a64_emit_win_call
    # check bool return
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b26
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, 0; call a64_emit_cbz_ph; mov r14, rax
    WORD_PAIR 0xF900027F, 0xF900067F
    call a64_emit_b_ph; mov r15, rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    WORD_PAIR 0xD2800029, 0xF9000269
    mov edi, 0xF9000660; call a64_emit32
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_FS_STAT_OP(x0=path, x1=out_res, x2=op: 0=isDir,1=isFile,2=fileSize) ---
.Lw64e_stat:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP
    jz .Lw64e_ld
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_STAT_OP * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0103F4  # x19 = path ; x20 = out_res
    WORD_PAIR 0xAA0203F5, 0xF1000ABF  # x21 = op ; cmp x21, #2
    mov edi, 0; call a64_emit_bcond_ph; mov r13, rax # b.eq fileSize
    mov edi, WIN_IAT_GET_FILE_ATTR; call a64_emit_win_call
    mov edi, 0x3100041F; call a64_emit32    # cmn w0, #1
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq ret0
    WORD_PAIR 0xD280020A, 0xEA0A001F  # mov x10, #0x10 (DIR) ; tst x0, x10
    mov edi, 21; call a64_emit_cbnz_ph; mov r15, rax # op==1 (isFile)
    mov edi, 0x9A9F07E0; call a64_emit32    # cset x0, ne (isDir)
    call a64_emit_b_ph; mov qword ptr [rbp - 8], rax
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq (isFile)
    call a64_emit_b_ph; mov qword ptr [rbp - 16], rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    call a64_emit_b_ph; mov qword ptr [rbp - 24], rax
    # fileSize: CreateFileA + GetFileSize + CloseHandle
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 1; mov esi, 0x80000000; call a64_mov_imm64
    mov edi, 0xD2800002 | (.Lwin_read_share << 5); call a64_emit32
    WORD_PAIR 0xD2800003, 0xD2800064
    WORD_PAIR 0xD2801005, 0xD2800006
    mov edi, WIN_IAT_CREATE_FILE_A; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # err
    WORD_PAIR 0xAA0003F6, 0x910003E1  # x22 = hFile ; x1 = sp (&high)
    mov edi, WIN_IAT_GET_FILE_SIZE; call a64_emit_win_call
    WORD_PAIR 0xB94003E9, 0xAA098000  # ldr w9, [sp] (high) ; orr x0, x0, x9, lsl #32
    WORD_PAIR 0xAA0003F3, 0xAA1603E0  # x19 = size64
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    WORD_PAIR 0xF900029F, 0xF9000693
    mov edi, 0xAA1403E0; call a64_emit32
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    WORD_PAIR 0xD2800029, 0xF9000289
    WORD_PAIR 0xF9000680, 0xAA1403E0
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b26
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    call a64_emit_net_epi

    # --- HELPER_FS_LIST_DIR(x0=path, x1=out_vec) -> x0=out_vec ---
.Lw64e_ld:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_LIST_DIR
    jz .Lw64e_om
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_LIST_DIR * 8], rax
    call a64_emit_net_pro
    WORDS
    .long 0xD10603FF         # sub sp, sp, #384 (WIN32_FIND_DATAA 320B at [sp])
    .long 0xAA0003F3         # x19 = path
    .long 0xAA0103F4         # x20 = out_vec
    .long 0xF900029F         # vec = {0,0,0}
    .long 0xF900069F
    .long 0xF9000A9F
    WORDS_END
    # Build pattern = path + "\*" via HELPER_STR_ALLOC
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F5, 0x91001000  # x21 = path_len ; add x0, x0, #4
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F6, 0xAA1303E1  # x22 = pat
    mov edi, 0xAA1503E2; call a64_emit32
    call a64_emit_memcpy_x0_x1_x2
    WORDS
    .long 0xD2800B89         # '\\' (92)
    .long 0x38001409
    .long 0xD2800549         # '*' (42)
    .long 0x38001409
    .long 0x3900001F         # NUL
    .long 0xAA1603E0         # x0 = pat
    .long 0x910003E1         # x1 = sp (&find_data)
    WORDS_END
    mov edi, WIN_IAT_FIND_FIRST_A; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax # b.eq done
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = hFind
    mov r13, qword ptr [rip + g_code_len]   # entry_loop:
    mov edi, 0x9100B3F3; call a64_emit32    # add x19, sp, #44 (cFileName)
    # skip "." and ".."
    WORD_PAIR 0x39400269, 0x7100B93F  # ldrb w9, [x19, #0] ; cmp w9, #46 ('.')
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax # b.ne keep
    mov edi, 0x39400669; call a64_emit32    # ldrb w9, [x19, #1]
    mov edi, 9; call a64_emit_cbz_ph; push rax # [1] skip "."
    mov edi, 0x7100B93F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax # b.ne keep
    mov edi, 0x39400A69; call a64_emit32    # ldrb w9, [x19, #2]
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] skip ".."
    # keep: copy name into HELPER_STR_ALLOC and push onto out_vec
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F6, 0x91000400  # x22 = len
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xF900B7E0, 0xAA1303E1  # str x0, [sp, #360] (saved copy)
    mov edi, 0xAA1603E2; call a64_emit32
    call a64_emit_memcpy_x0_x1_x2
    WORD_PAIR 0x3900001F, 0xAA1403E0  # x0 = out_vec
    mov edi, 0xF940B7E1; call a64_emit32  # ldr x1, [sp, #360]
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    # next:
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b19             # [2]
    pop rdi; call a64_patch_b19             # [1]
    WORD_PAIR 0xAA1503E0, 0x910003E1  # x0 = hFind ; x1 = sp
    mov edi, WIN_IAT_FIND_NEXT_A; call a64_emit_win_call
    mov edi, 0; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0xAA1503E0; call a64_emit32
    mov edi, WIN_IAT_FIND_CLOSE; call a64_emit_win_call
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xAA1403E0, 0x910603FF  # add sp, sp, #384
    call a64_emit_net_epi

    # --- HELPER_OS_MISC(x0=arg, x1=op: 0=pid,1=sleepMs,2=cwd) ---
.Lw64e_om:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC
    jz .Lw64e_oe
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_MISC * 8], rax
    call a64_emit_net_pro
    mov edi, 1; call a64_emit_cbnz_ph; mov r13, rax # op!=0
    mov edi, WIN_IAT_GET_CUR_PID; call a64_emit_win_call
    call a64_emit_b_ph; mov qword ptr [rbp - 8], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100043F; call a64_emit32    # cmp x1, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    mov edi, WIN_IAT_SLEEP; call a64_emit_win_call
    call a64_emit_b_ph; mov qword ptr [rbp - 16], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # op==2: cwd
    mov edi, 0; mov esi, 4096; call a64_mov_imm64
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F3, 0x3900027F  # x19 = buf ; buf[0] = 0
    mov edi, 0; mov esi, 4096; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, WIN_IAT_GET_CUR_DIR_A; call a64_emit_win_call
    mov edi, 0xAA1303E0; call a64_emit32
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b26
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    call a64_emit_net_epi

    # --- HELPER_OS_EXEC(x0=cmd, x1=out_res, x2=op: 0=exec,1=execOutput) ---
.Lw64e_oe:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC
    jz .Lw64e_done
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    call a64_emit_net_pro
    # Reserve 256B on stack:
    #   [sp+0..15]=arg8/9 for CreateProcessA, [sp+16..119]=STARTUPINFOA(104B),
    #   [sp+128..151]=PROCESS_INFORMATION(24B), [sp+160..183]=SECURITY_ATTRIBUTES(24B),
    #   [sp+192..215]=sb(24B), [sp+224]=hRead, [sp+232]=hWrite, [sp+240]=exit_code/nread
    WORDS
    .long 0xD10403FF         # sub sp, sp, #256
    .long 0xAA0003F3         # x19 = cmd
    .long 0xAA0103F4         # x20 = out_res
    .long 0xAA0203F5         # x21 = op
    # Zero [sp..sp+256)
    .long 0x910003E9
    .long 0x910403EA
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xF800853F, 0xEB0A013F  # str xzr, [x9], #8
    mov edi, 3; call a64_emit_bcond_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    # Build "cmd.exe /c " + cmd via HELPER_STR_ALLOC
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F6, 0x91003400  # x22 = cmd_len ; add x0, x0, #13
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF9007FE0; call a64_emit32    # str x0, [sp, #248] (cmdline)
    lea rdi, [rip + .Lw64_cmd_pfx]; mov esi, 11; call a64_add_rodata
    mov edi, 1; mov esi, eax; call a64_emit_adr_rodata
    mov edi, 0xD2800162; call a64_emit32    # x2 = 11
    call a64_emit_memcpy_x0_x1_x2
    WORD_PAIR 0xAA1303E1, 0xAA1603E2
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32
    # Set STARTUPINFOA.cb = 104 at [sp+16]
    mov edi, 0xD2800D09; call a64_emit32    # mov x9, #104
    mov edi, 0xB90013E9; call a64_emit32    # str w9, [sp, #16]
    # If op==1, create pipe and configure STARTUPINFOA handles
    mov edi, 21; call a64_emit_cbz_ph; mov r13, rax # skip pipe
    WORDS
    .long 0xD2800309         # sa.nLength = 24
    .long 0xB900A3E9         # [sp+160]
    .long 0xD2800029         # sa.bInheritHandle = 1
    .long 0xB900B3E9         # [sp+176]
    .long 0x910383E0         # x0 = sp+224 (&hRead)
    .long 0x9103A3E1         # x1 = sp+232 (&hWrite)
    .long 0x910283E2         # x2 = sp+160 (&sa)
    .long 0xD2800003         # nSize = 0
    WORDS_END
    mov edi, WIN_IAT_CREATE_PIPE; call a64_emit_win_call
    mov edi, 0; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax # err
    WORD_PAIR 0xF94073E0, 0xD2800021  # ldr x0, [sp, #224] (hRead) ; HANDLE_FLAG_INHERIT = 1
    mov edi, 0xD2800002; call a64_emit32  # 0
    mov edi, WIN_IAT_SET_HANDLE_INF; call a64_emit_win_call
    WORD_PAIR 0xD2802009, 0xB9004FE9  # STARTF_USESTDHANDLES = 0x100 ; [sp+16+60 = sp+76]
    mov edi, 0x92800120; call a64_emit32  # STD_INPUT_HANDLE
    mov edi, WIN_IAT_GET_STD_HANDLE; call a64_emit_win_call
    WORD_PAIR 0xF90033E0, 0xF94077E9  # [sp+16+80 = sp+96] = hStdInput ; ldr x9, [sp, #232] (hWrite)
    WORD_PAIR 0xF90037E9, 0x92800160  # [sp+16+88 = sp+104] = hStdOutput ; STD_ERROR_HANDLE
    mov edi, WIN_IAT_GET_STD_HANDLE; call a64_emit_win_call
    mov edi, 0xF9003BE0; call a64_emit32    # [sp+16+96 = sp+112] = hStdError
    # spawn: CreateProcessA(NULL, cmdline, NULL, NULL, op, 0, NULL, NULL, &si, &pi)
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0x910043E9         # &si = sp+16
    .long 0xF90003E9         # [sp+0] = arg8 (&si)
    .long 0x910203E9         # &pi = sp+128
    .long 0xF90007E9         # [sp+8] = arg9 (&pi)
    .long 0xD2800000         # x0 = NULL
    .long 0xF9407FE1         # x1 = cmdline
    .long 0xD2800002
    .long 0xD2800003
    .long 0xAA1503E4         # x4 = bInheritHandles (op)
    .long 0xD2800005
    .long 0xD2800006
    .long 0xD2800007
    WORDS_END
    mov edi, WIN_IAT_CREATE_PROC_A; call a64_emit_win_call
    mov edi, 0; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax # spawn_err
    # If op==1: close hWrite and read hRead into sb at [sp+192]
    mov edi, 21; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xF94077E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xD10403FF; call a64_emit32    # sub sp, sp, #256 (temp read buf at [sp])
    mov r14, qword ptr [rip + g_code_len]   # rd_pipe:
    WORDS
    .long 0xF940F3E0         # ldr x0, [sp, #480] (hRead = 224+256)
    .long 0x910003E1         # x1 = sp
    .long 0xD2801FE2         # x2 = 255
    .long 0x9107C3E3         # x3 = sp+496 (&nread = 240+256)
    .long 0xD2800004
    WORDS_END
    mov edi, WIN_IAT_READ_FILE; call a64_emit_win_call
    mov edi, 0; call a64_emit_cbz_ph; push rax # [1] pipe_eof
    mov edi, 0xB941F3E9; call a64_emit32    # ldr w9, [sp, #496]
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] pipe_eof
    WORD_PAIR 0x910003EA, 0x3829695F  # x10 = sp ; strb wzr, [sp, x9]
    WORD_PAIR 0x910703E0, 0x910003E1  # x0 = sp+448 (&sb = 192+256) ; x1 = sp
    mov edi, HELPER_SB_APPEND; xor esi, esi; call a64_emit_bl_helper
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b19             # [2]
    pop rdi; call a64_patch_b19             # [1]
    WORD_PAIR 0x910403FF, 0xF94073E0  # add sp, sp, #256 ; close hRead
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    # wait: WaitForSingleObject(pi.hProcess, INFINITE) + GetExitCodeProcess + CloseHandle(hProcess/hThread)
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF94043E0; call a64_emit32    # ldr x0, [sp, #128] (hProcess)
    mov edi, 1; mov esi, 0xFFFFFFFF; call a64_mov_imm64
    mov edi, WIN_IAT_WAIT_SINGLE; call a64_emit_win_call
    WORD_PAIR 0xF94043E0, 0x9103C3E1  # x1 = sp+240 (&exit_code)
    mov edi, WIN_IAT_GET_EXIT_CODE; call a64_emit_win_call
    mov edi, 0xF94043E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xF94047E0; call a64_emit32    # ldr x0, [sp, #136] (hThread)
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xB940F3E0; call a64_emit32    # ldr w0, [sp, #240] (exit_code)
    mov edi, 21; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax # op==0 done
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = exit_code
    mov edi, 22; call a64_emit_cbnz_ph; mov r14, rax # non-zero -> err
    mov edi, 0x910303E0; call a64_emit32    # &sb = sp+192
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F3, 0x910303E0
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xF900029F, 0xF9000693
    mov edi, 0xAA1403E0; call a64_emit32
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    # non-zero exit code for execOutput:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910303E0; call a64_emit32
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xD2800029, 0xF9000289
    WORD_PAIR 0xF9000696, 0xAA1403E0
    call a64_emit_b_ph; mov qword ptr [rbp - 40], rax
    # spawn_err / pipe_err:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, 21; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax
    WORD_PAIR 0xD2800029, 0xF9000289
    WORD_PAIR 0xF9000680, 0xAA1403E0
    # done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 40]; call a64_patch_b26
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, 0x910403FF; call a64_emit32    # add sp, sp, #256
    call a64_emit_net_epi

.Lw64e_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_win_emit_sync_op() — Windows ARM64 (AArch64 PE32+) Concurrency Helper ("sync")
# Direct kernel32.dll IAT calls: VirtualAlloc/VirtualFree, CreateThread, CreateEventA, SetEvent, ResetEvent, WaitForSingleObject, CloseHandle.
.global a64_win_emit_sync_op
a64_win_emit_sync_op:
    push rbp
    mov rbp, rsp
    sub rsp, 128                            # [rbp-4..-72]=17 dispatch patches, [rbp-80]=mlock_off, [rbp-84]=munlock_off
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_SYNC_OP * 8], rax

    xor ebx, ebx
.Lwso_disp:
    cmp ebx, 17; jae .Lwso_disp_def
    mov edi, ebx; shl edi, 10; or edi, 0xF100001F; call a64_emit32 # cmp x0, #ebx
    xor edi, edi; call a64_emit_bcond_ph
    lea rcx, [rbp - 4]
    mov rdx, rbx; neg rdx
    mov dword ptr [rcx + rdx * 4], eax
    inc ebx; jmp .Lwso_disp
.Lwso_disp_def:
    WORD_PAIR 0xD2800000, 0xD65F03C0

    # op 0: spawn(x1=fn, x2=arg_or_nwords, x3=args_buf_or_0) -> x0=tcb ([0]=fn, [8]=arg, [16]=ret, [24]=hThread)
    mov edi, dword ptr [rbp - 4]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xA9BD53F3         # stp x19, x20, [sp, #-48]!
    .long 0xA9015BF5         # stp x21, x22, [sp, #16]
    .long 0xF90013FE         # str x30, [sp, #32]
    .long 0xAA0103F4         # mov x20, x1 (fn)
    .long 0xAA0203F5         # mov x21, x2 (arg or nwords)
    .long 0xAA0303F6         # mov x22, x3 (args_buf_ptr or 0)
    .long 0xD2800000         # VirtualAlloc(0, 4096, 0x3000, 4)
    WORDS_END
    mov edi, 1; mov esi, 4096; call a64_mov_imm64
    mov edi, 2; mov esi, 0x3000; call a64_mov_imm64
    mov edi, 0xD2800083; call a64_emit32    # mov x3, #4
    mov edi, WIN_IAT_VIRTUAL_ALLOC; call a64_emit_win_call
    xor edi, edi; call a64_emit_cbz_ph; mov r12, rax # cbz x0, sp_fail
    WORDS
    .long 0xAA0003F3         # mov x19, x0 (tcb)
    .long 0xF9000274         # str x20, [x19, #0]
    .long 0xF9000675         # str x21, [x19, #8]
    .long 0xF9000A7F         # str xzr, [x19, #16]
    .long 0xF9000E7F         # str xzr, [x19, #24]
    WORDS_END
    # If x22 != 0, copy x21 words (<= 468) from [x22] into [x19 + 352] and set tcb.arg = x19 + 352
    mov edi, 22; call a64_emit_cbz_ph; mov r15, rax # cbz x22, .copy_done
    mov edi, 0xF10752BF; call a64_emit32    # cmp x21, #468
    mov edi, 8; call a64_emit_bcond_ph; mov dword ptr [rbp - 88], eax # b.hi sp_free
    WORDS
    .long 0x91058269         # add x9, x19, #352
    .long 0xF9000669         # str x9, [x19, #8] (tcb.arg = &tcb.args[0])
    .long 0xAA1603EA         # mov x10, x22 (src)
    .long 0xAA1503EB         # mov x11, x21 (cnt)
    .long 0xB40000AB         # cbz x11, +20 (.copy_done)
    .long 0xF840854C         # ldr x12, [x10], #8
    .long 0xF800852C         # str x12, [x9], #8
    .long 0xD100056B         # sub x11, x11, #1
    .long 0x17FFFFFC         # b -16
    WORDS_END
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xD2800000         # lpThreadAttributes = 0
    .long 0xD2800001         # dwStackSize = 0
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0x10000002, 0xAA1303E3  # adr x2, .tramp (patched below) ; lpParameter = tcb
    WORD_PAIR 0xD2800004, 0xD2800005  # dwCreationFlags = 0 ; lpThreadId = 0
    mov edi, WIN_IAT_CREATE_THREAD; call a64_emit_win_call
    xor edi, edi; call a64_emit_cbz_ph; mov r14, rax # cbz x0, sp_free
    WORDS
    .long 0xF9000E60         # str x0, [x19, #24] (hThread)
    .long 0xAA1303E0         # mov x0, x19
    .long 0xF94013FE         # ldr x30, [sp, #32]
    .long 0xA9415BF5         # ldp x21, x22, [sp, #16]
    .long 0xA8C353F3         # ldp x19, x20, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END
    # .tramp(x0=tcb)
    mov rdx, qword ptr [rip + g_code_len]
    sub edx, r13d
    push r14
    mov r14, qword ptr [rip + g_code_buf]
    mov eax, edx; and eax, 3; shl eax, 29
    mov ecx, edx; shr ecx, 2; and ecx, 0x7FFFF; shl ecx, 5
    or eax, ecx; or eax, 0x10000002          # adr x2, .tramp
    mov dword ptr [r14 + r13], eax
    pop r14
    WORDS
    .long 0xA9BF7BF3         # stp x19, x30, [sp, #-16]!
    .long 0xAA0003F3         # mov x19, x0
    .long 0xF9400660         # ldr x0, [x19, #8] (arg)
    .long 0xF9400269         # ldr x9, [x19, #0] (fn)
    .long 0xD63F0120         # blr x9
    .long 0xF9000A60         # str x0, [x19, #16] (ret)
    .long 0xA8C17BF3         # ldp x19, x30, [sp], #16
    .long 0xD65F03C0
    WORDS_END
    # sp_free:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, dword ptr [rbp - 88]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xAA1303E0, 0xD2800001
    mov edi, 2; mov esi, 0x8000; call a64_mov_imm64
    mov edi, WIN_IAT_VIRTUAL_FREE; call a64_emit_win_call
    # sp_fail:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xD2800000         # mov x0, #0
    .long 0xF94013FE         # ldr x30, [sp, #32]
    .long 0xA9415BF5         # ldp x21, x22, [sp, #16]
    .long 0xA8C353F3         # ldp x19, x20, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END

    # op 1: join(x1=tcb) -> x0=ret
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    WORDS
    .long 0xA9BE53F3
    .long 0xA9017BF5
    .long 0xAA0103F3         # x19 = tcb
    .long 0xF9400E60         # x0 = hThread
    .long 0x92800001         # x1 = INFINITE (-1)
    WORDS_END
    mov edi, WIN_IAT_WAIT_SINGLE; call a64_emit_win_call
    mov edi, 0xF9400E60; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    WORD_PAIR 0xF9400A74, 0xAA1303E0  # x20 = ret
    mov edi, 0xD2800001; call a64_emit32
    mov edi, 2; mov esi, 0x8000; call a64_mov_imm64
    mov edi, WIN_IAT_VIRTUAL_FREE; call a64_emit_win_call
    WORD_PAIR 0xAA1403E0, 0xA9417BF5
    WORD_PAIR 0xA8C253F3, 0xD65F03C0
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xD65F03C0

    # op 2: atomicNew(x1=init)
    mov edi, dword ptr [rbp - 12]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BF7BF3, 0xAA0103F3
    mov edi, 0xD2800000; call a64_emit32
    mov edi, 1; mov esi, 4096; call a64_mov_imm64
    mov edi, 2; mov esi, 0x3000; call a64_mov_imm64
    mov edi, 0xD2800083; call a64_emit32
    mov edi, WIN_IAT_VIRTUAL_ALLOC; call a64_emit_win_call
    xor edi, edi; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xF9000013; call a64_emit32    # str x19, [x0]
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA8C17BF3, 0xD65F03C0

    # op 3: atomicLoad(x1=a)
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD5033BBF, 0xC8DFFC20
    mov edi, 0xD65F03C0; call a64_emit32

    # op 4: atomicStore(x1=a, x2=val)
    mov edi, dword ptr [rbp - 20]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xC89FFC22, 0xD5033BBF
    mov edi, 0xD65F03C0; call a64_emit32

    # op 5: atomicAdd(x1=a, x2=delta) -> old_val
    mov edi, dword ptr [rbp - 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xC85FFC20
    .long 0x8B02000B
    .long 0xC80AFC2B
    .long 0x35FFFFAA
    .long 0xD65F03C0
    WORDS_END

    # op 6: atomicCas(x1=a, x2=exp, x3=des) -> bool
    mov edi, dword ptr [rbp - 28]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xC85FFC29
    .long 0xEB02013F
    .long 0x540000A1
    .long 0xC80AFC23
    .long 0x35FFFF8A
    .long 0xD2800020
    .long 0xD65F03C0
    .long 0xD5033F5F
    .long 0xD2800000
    .long 0xD65F03C0
    WORDS_END

    # op 7: atomicFree(x1=a)
    mov edi, dword ptr [rbp - 32]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    WORD_PAIR 0xA9BF7BF3, 0xAA0103E0
    mov edi, 0xD2800001; call a64_emit32
    mov edi, 2; mov esi, 0x8000; call a64_mov_imm64
    mov edi, WIN_IAT_VIRTUAL_FREE; call a64_emit_win_call
    mov edi, 0xA8C17BF3; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xD65F03C0

    # op 8: mutexNew() -> [0]=u32 state, [8]=hEvent (auto-reset)
    mov edi, dword ptr [rbp - 36]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BF7BF3, 0xD2800000
    mov edi, 1; mov esi, 4096; call a64_mov_imm64
    mov edi, 2; mov esi, 0x3000; call a64_mov_imm64
    mov edi, 0xD2800083; call a64_emit32
    mov edi, WIN_IAT_VIRTUAL_ALLOC; call a64_emit_win_call
    xor edi, edi; call a64_emit_cbz_ph; mov r12, rax
    WORDS
    .long 0xAA0003F3
    .long 0xD2800000
    .long 0xD2800001
    .long 0xD2800002
    .long 0xD2800003
    WORDS_END
    mov edi, WIN_IAT_CREATE_EVENT_A; call a64_emit_win_call
    WORD_PAIR 0xF9000660, 0xAA1303E0  # str x0, [x19, #8]
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA8C17BF3, 0xD65F03C0

    # op 9: mutexLock(x1=m)
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 80], eax
    mov edi, dword ptr [rbp - 40]; mov rsi, rax; call a64_patch_b19
    mov edi, 0x885FFC29; call a64_emit32    # ldaxr w9, [x1]
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax
    WORD_PAIR 0x5280002B, 0x880AFC2B  # mov w11, #1 ; stlxr w10, w11, [x1]
    WORD_PAIR 0x35FFFF8A, 0xD65F03C0
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD5033F5F, 0xA9BF7BF3  # clrex ; stp x19, x30, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32
    mov rbx, qword ptr [rip + g_code_len]   # .loop:
    WORD_PAIR 0x885FFE69, 0x5280004B  # ldaxr w9, [x19] ; mov w11, #2
    WORD_PAIR 0x880AFE6B, 0x35FFFFAA  # stlxr w10, w11, [x19]
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    WORD_PAIR 0xF9400660, 0x92800001  # ldr x0, [x19, #8] ; mov x1, #-1
    mov edi, WIN_IAT_WAIT_SINGLE; call a64_emit_win_call
    mov edi, ebx; call a64_emit_b_to
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA8C17BF3, 0xD65F03C0

    # op 10: mutexUnlock(x1=m)
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 84], eax
    mov edi, dword ptr [rbp - 44]; mov rsi, rax; call a64_patch_b19
    WORDS
    .long 0x885FFC29
    .long 0x5100052B
    .long 0x880AFC2B
    .long 0x35FFFFAA
    .long 0x7100053F
    WORDS_END
    xor edi, edi; call a64_emit_bcond_ph; mov r12, rax
    WORD_PAIR 0x889FFC3F, 0xA9BF7BF3  # stlr wzr, [x1]
    mov edi, 0xF9400420; call a64_emit32  # ldr x0, [x1, #8]
    mov edi, WIN_IAT_SET_EVENT; call a64_emit_win_call
    mov edi, 0xA8C17BF3; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32

    # op 11: mutexFree(x1=m)
    mov edi, dword ptr [rbp - 48]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    WORD_PAIR 0xA9BF7BF3, 0xAA0103F3
    mov edi, 0xF9400660; call a64_emit32
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xAA1303E0, 0xD2800001
    mov edi, 2; mov esi, 0x8000; call a64_mov_imm64
    mov edi, WIN_IAT_VIRTUAL_FREE; call a64_emit_win_call
    mov edi, 0xA8C17BF3; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xD65F03C0

    # op 12: chanNew(x1=cap)
    mov edi, dword ptr [rbp - 52]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BE53F3, 0xA9017BF5
    mov edi, 0xF100043F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xD2800021; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xAA0103F4, 0xD37DF021  # x20 = cap ; lsl x1, x1, #3
    mov edi, 9; mov esi, 64 + 4095; call a64_mov_imm64
    mov edi, 0x8B090021; call a64_emit32
    mov edi, 9; mov rsi, -4096; call a64_mov_imm64
    WORD_PAIR 0x8A090021, 0xD2800000  # x1 = aligned size
    mov edi, 2; mov esi, 0x3000; call a64_mov_imm64
    mov edi, 0xD2800083; call a64_emit32
    mov edi, WIN_IAT_VIRTUAL_ALLOC; call a64_emit_win_call
    xor edi, edi; call a64_emit_cbz_ph; mov r12, rax
    WORDS
    .long 0xAA0003F3         # x19 = ch
    .long 0xF9000A74         # [ch+16] = cap
    .long 0xD2800000
    .long 0xD2800001
    .long 0xD2800002
    .long 0xD2800003
    WORDS_END
    mov edi, WIN_IAT_CREATE_EVENT_A; call a64_emit_win_call
    WORDS
    .long 0xF9000660         # [ch+8] = hMutexEvt (auto, 0)
    .long 0xD2800000
    .long 0xD2800021
    .long 0xD2800002
    .long 0xD2800003
    WORDS_END
    mov edi, WIN_IAT_CREATE_EVENT_A; call a64_emit_win_call
    WORDS
    .long 0xF9001A60         # [ch+48] = hNotEmpty (manual, 0)
    .long 0xD2800000
    .long 0xD2800021
    .long 0xD2800022
    .long 0xD2800003
    WORDS_END
    mov edi, WIN_IAT_CREATE_EVENT_A; call a64_emit_win_call
    WORD_PAIR 0xF9001E60, 0xAA1303E0  # [ch+56] = hNotFull (manual, 1)
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9417BF5, 0xA8C253F3
    mov edi, 0xD65F03C0; call a64_emit32

    # op 13: chanSend(x1=ch, x2=val) -> x0=1(sent)|0(closed)
    mov edi, dword ptr [rbp - 56]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BE53F3, 0xA9017BF5
    WORD_PAIR 0xAA0103F3, 0xAA0203F4  # x19 = ch ; x20 = val
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to
    mov edi, 0xB9400669; call a64_emit32    # closed
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax
    WORD_PAIR 0xF9400E69, 0xF9400A6A  # len ; cap
    mov edi, 0xEB0A013F; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs full
    WORDS
    .long 0xF9401669         # tail
    .long 0x9101026A         # &ring[0]
    .long 0xF8297954         # ring[tail] = val
    .long 0x91000529
    .long 0xF9400A6A
    .long 0xEB0A013F
    WORDS_END
    mov edi, 3; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xD2800009; call a64_emit32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xF9001669
    .long 0xF9400E69
    .long 0x91000529
    .long 0xF9000E69
    .long 0xF9401A60         # SetEvent(notEmpty) under lock
    WORDS_END
    mov edi, WIN_IAT_SET_EVENT; call a64_emit_win_call
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    WORD_PAIR 0xD2800020, 0xA9417BF5
    WORD_PAIR 0xA8C253F3, 0xD65F03C0
    # full:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9401E60; call a64_emit32    # ResetEvent(notFull) under lock
    mov edi, WIN_IAT_RESET_EVENT; call a64_emit_win_call
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    WORD_PAIR 0xF9401E60, 0x92800001
    mov edi, WIN_IAT_WAIT_SINGLE; call a64_emit_win_call
    mov edi, ebx; call a64_emit_b_to
    # closed:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    WORD_PAIR 0xD2800000, 0xA9417BF5
    WORD_PAIR 0xA8C253F3, 0xD65F03C0

    # op 14: chanRecv(x1=ch, x2=&opt) -> x0=&opt
    mov edi, dword ptr [rbp - 60]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BE53F3, 0xA9017BF5
    WORD_PAIR 0xAA0103F3, 0xAA0203F4  # x19 = ch ; x20 = &opt
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to
    mov edi, 0xF9400E69; call a64_emit32    # len
    mov edi, 9; call a64_emit_cbz_ph; mov r12, rax
    WORDS
    .long 0xF9401269         # head
    .long 0x9101026A         # &ring[0]
    .long 0xF8697955         # x21 = ring[head]
    .long 0x91000529
    .long 0xF9400A6A
    .long 0xEB0A013F
    WORDS_END
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xD2800009; call a64_emit32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xF9001269
    .long 0xF9400E69
    .long 0xD1000529
    .long 0xF9000E69
    .long 0xF9401E60         # SetEvent(notFull) under lock
    WORDS_END
    mov edi, WIN_IAT_SET_EVENT; call a64_emit_win_call
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    WORDS
    .long 0xD2800029
    .long 0xF9000289
    .long 0xF9000695
    .long 0xAA1403E0
    .long 0xA9417BF5
    .long 0xA8C253F3
    .long 0xD65F03C0
    WORDS_END
    # empty:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB9400669; call a64_emit32
    mov edi, 9; call a64_emit_cbnz_ph; mov r14, rax
    mov edi, 0xF9401A60; call a64_emit32    # ResetEvent(notEmpty) under lock
    mov edi, WIN_IAT_RESET_EVENT; call a64_emit_win_call
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    WORD_PAIR 0xF9401A60, 0x92800001
    mov edi, WIN_IAT_WAIT_SINGLE; call a64_emit_win_call
    mov edi, ebx; call a64_emit_b_to
    # empty & closed:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    WORDS
    .long 0xF900029F
    .long 0xF900069F
    .long 0xAA1403E0
    .long 0xA9417BF5
    .long 0xA8C253F3
    .long 0xD65F03C0
    WORDS_END

    # op 15: chanClose(x1=ch)
    mov edi, dword ptr [rbp - 64]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BF7BF3, 0xAA0103F3
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to
    WORD_PAIR 0x52800029, 0xB9000669  # closed = 1
    mov edi, 0xF9401A60; call a64_emit32
    mov edi, WIN_IAT_SET_EVENT; call a64_emit_win_call
    mov edi, 0xF9401E60; call a64_emit32
    mov edi, WIN_IAT_SET_EVENT; call a64_emit_win_call
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to
    WORD_PAIR 0xA8C17BF3, 0xD65F03C0

    # op 16: chanFree(x1=ch)
    mov edi, dword ptr [rbp - 68]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    WORD_PAIR 0xA9BF7BF3, 0xAA0103F3
    mov edi, 0xF9400660; call a64_emit32
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9401A60; call a64_emit32
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9401E60; call a64_emit32
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xAA1303E0, 0xD2800001
    mov edi, 2; mov esi, 0x8000; call a64_mov_imm64
    mov edi, WIN_IAT_VIRTUAL_FREE; call a64_emit_win_call
    mov edi, 0xA8C17BF3; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xD65F03C0

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

SEC_RODATA
.Lw64_cmd_pfx: .asciz "cmd.exe /c "
