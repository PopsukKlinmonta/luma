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

# .Lw64_emit_cbz_w_ph(edi=reg) -> eax = insn_off of `cbz w<reg>, .` (#799)
.Lw64_emit_cbz_w_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    and edi, 31
    or edi, 0x34000000
    call a64_emit32
    pop rax
    ret

# .Lw64_emit_cbnz_w_ph(edi=reg) -> eax = insn_off of `cbnz w<reg>, .` (#799)
.Lw64_emit_cbnz_w_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    and edi, 31
    or edi, 0x35000000
    call a64_emit32
    pop rax
    ret

# .Lw64_emit_path_alloc(): reserve 65536B (32768 UTF-16 units) with 4 KiB stack guard probes (#101)
.Lw64_emit_path_alloc:
    WORDS
    .long 0x52800209         # mov w9, #16
    .long 0xD14007FF         # sub sp, sp, #4096
    .long 0xF90003FF         # str xzr, [sp] (probe guard page)
    .long 0x71000529         # subs w9, w9, #1
    .long 0x54FFFFA1         # b.ne -12
    WORDS_END
    ret

# .Lw64_emit_path_free(): release 65536B without touching registers or flags
.Lw64_emit_path_free:
    mov edi, 0x914043FF                     # add sp, sp, #0x10, lsl #12 (65536)
    jmp a64_emit32

# .Lw64_emit_utf8_to_wide(edi=src_reg, esi=dst_sp_off, edx=cap): MultiByteToWideChar(65001, 8, x<src>, -1, sp+off, cap) -> w0
.Lw64_emit_utf8_to_wide:
    push rbx; push r12; push r13
    mov ebx, edi
    mov r12d, esi
    mov r13d, edx
    and ebx, 31
    shl ebx, 16
    or ebx, 0xAA0003E2                      # mov x2, x<src_reg> (before clobbering x0)
    mov edi, ebx; call a64_emit32
    xor edi, edi; mov esi, 65001; call a64_mov_imm64 # w0 = CP_UTF8
    WORD_PAIR 0xD2800101, 0x12800003        # mov x1, #8 (MB_ERR_INVALID_CHARS) ; mov w3, #-1
    mov edi, r12d; and edi, 0xFFF; shl edi, 10; or edi, 0x910003E4 # add x4, sp, #dst_sp_off
    call a64_emit32
    mov edi, 5; mov esi, r13d; call a64_mov_imm64 # w5 = cap
    mov edi, WIN_IAT_UTF8_TO_WIDE; call a64_emit_win_call
    pop r13; pop r12; pop rbx
    ret

# .Lw64_emit_w2u8_call(edi=dwFlags): WideCharToMultiByte(65001, flags, x2, w3, x4, w5, NULL, NULL) -> w0
.Lw64_emit_w2u8_call:
    push rbx
    mov ebx, edi
    xor edi, edi; mov esi, 65001; call a64_mov_imm64 # w0 = CP_UTF8
    mov edi, 1; mov esi, ebx; call a64_mov_imm64     # w1 = dwFlags
    WORD_PAIR 0xD2800006, 0xD2800007        # mov x6, #0 ; mov x7, #0
    mov edi, WIN_IAT_WIDE_TO_UTF8; call a64_emit_win_call
    pop rbx
    ret

# a64_emit_win_write_fd(edi=std_handle: -11 stdout, -12 stderr): write-all (x1=buf, x2=len) preserving x19..x30 & sp (#172)
.global a64_emit_win_write_fd
a64_emit_win_write_fd:
    push rbx; push r12; push r13; push r14; push r15
    mov ebx, edi
    mov edi, 2; call a64_emit_cbz_ph; mov r12, rax # cbz x2, done_ret
    WORDS
    .long 0xA9BC7BFD         # stp x29, x30, [sp, #-64]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xF90013F5         # str x21, [sp, #32]
    .long 0xAA0103F3         # mov x19, x1 (buf)
    .long 0xAA0203F4         # mov x20, x2 (len)
    WORDS_END
    xor edi, edi
    movsxd rsi, ebx
    call a64_mov_imm64                      # x0 = STD_OUTPUT/ERROR_HANDLE
    mov edi, WIN_IAT_GET_STD_HANDLE; call a64_emit_win_call
    xor edi, edi; call a64_emit_cbz_ph; push rax # [1] cbz x0, done (NULL handle)
    mov edi, 0xB100041F; call a64_emit32    # cmn x0, #1 (INVALID_HANDLE_VALUE)
    xor edi, edi; call a64_emit_bcond_ph; push rax # [2] b.eq done
    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (hOut)
    mov r13, qword ptr [rip + g_code_len]   # wr_loop:
    WORDS
    .long 0xB9002BFF         # str wzr, [sp, #40] (written = 0)
    .long 0xAA1503E0         # mov x0, x21 (hFile)
    .long 0xAA1303E1         # mov x1, x19 (buf)
    .long 0xAA1403E2         # mov x2, x20 (rem)
    .long 0xB2407BE9         # mov x9, #0x7fffffff
    .long 0xEB09005F         # cmp x2, x9
    .long 0x9A828122         # csel x2, x9, x2, hi
    .long 0x9100A3E3         # add x3, sp, #40 (&written)
    .long 0xD2800004         # mov x4, #0 (NULL)
    WORDS_END
    mov edi, WIN_IAT_WRITE_FILE; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov r14, rax # cbz w0, done
    mov edi, 0xB9402BE9; call a64_emit32    # ldr w9, [sp, #40] (written)
    mov edi, 9; call .Lw64_emit_cbz_w_ph; mov r15, rax # cbz w9, done
    WORD_PAIR 0x8B090273, 0xEB090294        # add x19, x19, x9 ; subs x20, x20, x9
    mov edi, 8; call a64_emit_bcond_ph      # b.hi wr_loop
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    # done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r15d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    pop rdi; call a64_patch_b19             # [2]
    pop rdi; call a64_patch_b19             # [1]
    WORDS
    .long 0xF94013F5         # ldr x21, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C47BFD         # ldp x29, x30, [sp], #64
    WORDS_END
    # done_ret:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# a64_win_emit_fs_os_helpers(rdi=g_used_helpers, rsi=&g_helper_offs)
.global a64_win_emit_fs_os_helpers
a64_win_emit_fs_os_helpers:
    push rbp
    mov rbp, rsp
    sub rsp, 96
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
    call .Lw64_emit_path_alloc              # [sp+0..31]=scratch, [sp+32..65567]=wide path
    xor edi, edi; mov esi, 32; mov edx, 32768; call .Lw64_emit_utf8_to_wide
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 8], rax # cbz w0, err_gle (#101/#799)
    # Open the current file for reading and allow the path to be replaced.
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32 (wide path)
    mov edi, 1; mov esi, 0x80000000; call a64_mov_imm64
    mov edi, 0xD2800002 | (.Lwin_read_share << 5); call a64_emit32
    WORD_PAIR 0xD2800003, 0xD2800064        # x3 = 0 ; x4 = 3 (OPEN_EXISTING)
    WORD_PAIR 0xD2801005, 0xD2800006        # x5 = 0x80 ; x6 = 0
    mov edi, WIN_IAT_CREATE_FILE_W; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32    # cmn x0, #1 (INVALID_HANDLE_VALUE)
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax # b.eq err_gle
    WORDS
    .long 0xAA0003F4         # mov x20, x0 (hFile)
    .long 0xB90003FF         # str wzr, [sp] (high = 0)
    .long 0x910003E1         # mov x1, sp (&high) (#626)
    WORDS_END
    mov edi, WIN_IAT_GET_FILE_SIZE; call a64_emit_win_call
    WORD_PAIR 0x2A0003F5, 0x310006BF        # mov w21, w0 (zero-ext low 32, #799) ; cmn w21, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax # b.ne chk_size
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov r15, rax # cbz w0, chk_size (0xFFFFFFFF valid low size)
    WORD_PAIR 0x2A0003F5, 0xAA1403E0        # mov w21, w0 ; mov x0, x20
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21 (err)
    call a64_emit_b_ph; mov qword ptr [rbp - 24], rax # b err_code
    # chk_size: reject high != 0 or low > 0xFF00 (#626)
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xB94003E9; call a64_emit32    # ldr w9, [sp] (high)
    mov edi, 9; call .Lw64_emit_cbnz_w_ph; mov r13, rax # cbnz w9, too_big
    mov edi, 9; mov esi, 0xFF00; call a64_mov_imm64
    mov edi, 0xEB0902BF; call a64_emit32    # cmp x21, #0xFF00
    mov edi, 9; call a64_emit_bcond_ph; mov r15, rax # b.ls sz_ok
    # too_big:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xD2801BE0; call a64_emit32    # x0 = 223 (ERROR_FILE_TOO_LARGE, #731)
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax # b err_code
    # sz_ok:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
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
    xor edi, edi; call .Lw64_emit_cbnz_w_ph; mov r13, rax # cbnz w0, rf_ok (#168/#799)
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    WORD_PAIR 0x2A0003F5, 0xAA1403E0        # mov w21, w0 (err) ; mov x0, x20 (hFile)
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xAA1503E0; call a64_emit32    # x0 = err
    call a64_emit_b_ph; mov qword ptr [rbp - 40], rax # b err_code
    # rf_ok:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xB94003E9, 0x38296ADF        # ldr w9, [sp] ; strb wzr, [x22, x9]
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    WORD_PAIR 0xF900027F, 0xF9000676        # str xzr, [x19, #0] ; str x22, [x19, #8]
    call a64_emit_b_ph; mov r14, rax        # b done
    # err_gle:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    mov edi, 0x2A0003E0; call a64_emit32    # mov w0, w0 (zero-extend DWORD, #799)
    # err_code:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 40]; call a64_patch_b26
    WORD_PAIR 0xD2800029, 0xF9000269        # x9 = 1 ; str x9, [x19, #0]
    mov edi, 0xF9000660; call a64_emit32    # str x0, [x19, #8]
    # done:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call .Lw64_emit_path_free
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_FS_WRITE_FILE(x0=path, x1=data, x2=out_res) -> x0=out_res (Result<i64, i64>) ---
.Lw64_wf:
    bt rbx, HELPER_FS_WRITE_FILE
    jnc .Lw64_ex
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_WRITE_FILE * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0203F3, 0xAA0003F4        # x19 = out_res ; x20 = path
    WORD_PAIR 0xAA0103F5, 0xAA0103E0        # x21 = data ; x0 = data
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = len
    call .Lw64_emit_path_alloc
    mov edi, 20; mov esi, 32; mov edx, 32768; call .Lw64_emit_utf8_to_wide
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 8], rax # cbz w0, err_open (#101/#799)
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32 (wide path)
    mov edi, 1; mov esi, 0x40000000; call a64_mov_imm64 # GENERIC_WRITE
    WORDS
    .long 0xD2800002         # share = 0
    .long 0xD2800003         # sec = NULL
    .long 0xD2800044         # CREATE_ALWAYS = 2
    .long 0xD2801005         # 0x80
    .long 0xD2800006         # NULL
    WORDS_END
    mov edi, WIN_IAT_CREATE_FILE_W; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax # b.eq err_open
    WORDS
    .long 0xAA0003F4         # x20 = hFile
    .long 0xF90007F6         # str x22, [sp, #8] (save total len for ok result)
    WORDS_END
    # Write loop: continue after short writes, check BOOL result and zero progress (#515/#799)
    mov r15, qword ptr [rip + g_code_len]   # .wf_loop:
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax # cbz x22, wf_done
    WORDS
    .long 0xB90003FF         # str wzr, [sp]
    .long 0xAA1403E0         # x0 = hFile
    .long 0xAA1503E1         # x1 = cur_ptr
    .long 0xAA1603E2         # x2 = rem_len
    .long 0xB2407BE9         # mov x9, #0x7fffffff
    .long 0xEB09005F         # cmp x2, x9
    .long 0x9A828122         # csel x2, x9, x2, hi
    .long 0x910003E3         # x3 = sp (&written)
    .long 0xD2800004         # x4 = NULL
    WORDS_END
    mov edi, WIN_IAT_WRITE_FILE; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 32], rax # cbz w0, wf_err_gle (#799)
    mov edi, 0xB94003E9; call a64_emit32    # ldr w9, [sp] (bytes written)
    mov edi, 9; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 40], rax # cbz w9, wf_err_stall
    WORDS
    .long 0x8B0902B5         # add x21, x21, x9
    .long 0xCB0902D6         # sub x22, x22, x9
    WORDS_END
    call a64_emit_b_ph; mov edi, eax; mov esi, r15d; call a64_patch_b26
    # wf_done:
    mov edi, dword ptr [rbp - 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    WORDS
    .long 0xF94007F6         # ldr x22, [sp, #8] (total len)
    .long 0xF900027F         # str xzr, [x19, #0] (tag = ok)
    .long 0xF9000676         # str x22, [x19, #8] (len)
    WORDS_END
    call a64_emit_b_ph; mov r14, rax        # b wf_ret
    # wf_err_gle: GetLastError before CloseHandle
    mov edi, dword ptr [rbp - 32]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    mov edi, 0x2A0003F5; call a64_emit32    # mov w21, w0 (err_code, zero-extended)
    call a64_emit_b_ph; mov qword ptr [rbp - 48], rax # b wf_close_err
    # wf_err_stall: zero bytes written with rem > 0 -> error 29 (ERROR_WRITE_FAULT)
    mov edi, dword ptr [rbp - 40]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD28003B5; call a64_emit32    # mov x21, #29
    # wf_close_err:
    mov edi, dword ptr [rbp - 48]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xAA1503E0; call a64_emit32    # x0 = saved err_code
    call a64_emit_b_ph; mov qword ptr [rbp - 56], rax # b store_err
    # err_open:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    mov edi, 0x2A0003E0; call a64_emit32    # mov w0, w0 (zero-extend DWORD, #799)
    # store_err:
    mov edi, dword ptr [rbp - 56]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    WORD_PAIR 0xD2800029, 0xF9000269
    mov edi, 0xF9000660; call a64_emit32
    # wf_ret:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call .Lw64_emit_path_free
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_FS_EXISTS(x0=path) -> x0=0/1 ---
.Lw64_ex:
    bt rbx, HELPER_FS_EXISTS
    jnc .Lw64_rm
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    call .Lw64_emit_path_alloc              # [sp..sp+65535] = wide path (#101)
    xor edi, edi; xor esi, esi; mov edx, 32768; call .Lw64_emit_utf8_to_wide
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov r13, rax # cbz w0, ex_fail (#799)
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, WIN_IAT_GET_FILE_ATTR_W; call a64_emit_win_call
    WORD_PAIR 0x3100041F, 0x9A9F07E0        # cmn w0, #1 (INVALID_FILE_ATTRIBUTES) ; cset x0, ne
    call a64_emit_b_ph; mov r14, rax        # b ex_done
    # ex_fail:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    # ex_done:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call .Lw64_emit_path_free
    WORD_PAIR 0xA8C17BFD, 0xD65F03C0        # ldp x29, x30, [sp], #16 ; ret

    # --- HELPER_FS_REMOVE(x0=path, x1=out_res) -> x0=out_res ---
.Lw64_rm:
    bt rbx, HELPER_FS_REMOVE
    jnc .Lw64_ac
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_REMOVE * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0103F3; call a64_emit32    # x19 = out_res
    call .Lw64_emit_path_alloc
    xor edi, edi; mov esi, 32; mov edx, 32768; call .Lw64_emit_utf8_to_wide
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov r15, rax # cbz w0, err (#101/#799)
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32
    mov edi, WIN_IAT_DELETE_FILE_W; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov r13, rax # cbz w0, err (#799)
    WORD_PAIR 0xF900027F, 0xF900067F
    call a64_emit_b_ph; mov r14, rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r15d; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    mov edi, 0x2A0003E0; call a64_emit32    # mov w0, w0 (zero-extend DWORD, #799)
    WORD_PAIR 0xD2800029, 0xF9000269
    mov edi, 0xF9000660; call a64_emit32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call .Lw64_emit_path_free
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_OS_ARGC() -> x0=argc (Win32 CommandLineToArgvW rules on GetCommandLineW, #101) ---
.Lw64_ac:
    bt rbx, HELPER_OS_ARGC
    jnc .Lw64_ag
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, WIN_IAT_GET_CMD_LINE_W; call a64_emit_win_call
    # x0 = wchar_t* p, x9 = argc = 0, w11 = in_quote, x12 = bs_count
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov r13, qword ptr [rip + g_code_len]   # skip_ws:
    mov edi, 0x7940000A; call a64_emit32    # ldrh w10, [x0]
    mov edi, 10; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 8], rax # cbz w10, done
    mov edi, 0x7100815F; call a64_emit32    # cmp w10, #32 (' ')
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq ws_adv
    mov edi, 0x7100255F; call a64_emit32    # cmp w10, #9 ('\t')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax # b.ne tok_start
    # ws_adv:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91000800; call a64_emit32    # add x0, x0, #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26 # b skip_ws
    # tok_start:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0x91000529, 0x5280000B        # add x9, x9, #1 ; mov w11, #0 (in_quote = 0)
    mov r14, qword ptr [rip + g_code_len]   # tok_loop:
    mov edi, 0x7940000A; call a64_emit32    # ldrh w10, [x0]
    mov edi, 10; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 16], rax # cbz w10, done
    mov edi, 0x7101715F; call a64_emit32    # cmp w10, #92 ('\\')
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 24], rax # b.eq bs_run
    mov edi, 0x7100895F; call a64_emit32    # cmp w10, #34 ('"')
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 32], rax # b.eq quote_ch
    mov edi, 11; call .Lw64_emit_cbnz_w_ph; mov r15, rax # cbnz w11, tok_adv
    mov edi, 0x7100815F; call a64_emit32    # cmp w10, #32 (' ')
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 40], rax # b.eq tok_end
    mov edi, 0x7100255F; call a64_emit32    # cmp w10, #9 ('\t')
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 48], rax # b.eq tok_end
    # tok_adv:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 56], rax           # save tok_adv_off
    mov edi, r15d; mov rsi, rax; call a64_patch_b19
    mov edi, 0x91000800; call a64_emit32    # add x0, x0, #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26 # b tok_loop
    # tok_end:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, 0x91000800; call a64_emit32    # add x0, x0, #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26 # b skip_ws
    # bs_run: only backslashes immediately before '"' are special
    mov edi, dword ptr [rbp - 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD280000C; call a64_emit32    # mov x12, #0
    mov r15, qword ptr [rip + g_code_len]   # bs_loop:
    WORDS
    .long 0x9100058C         # add x12, x12, #1
    .long 0x91000800         # add x0, x0, #2
    .long 0x7940000A         # ldrh w10, [x0]
    .long 0x7101715F         # cmp w10, #92 ('\\')
    WORDS_END
    mov edi, 0; call a64_emit_bcond_ph; mov edi, eax; mov esi, r15d; call a64_patch_b19 # b.eq bs_loop
    mov edi, 0x7100895F; call a64_emit32    # cmp w10, #34 ('"')
    mov edi, 1; call a64_emit_bcond_ph; mov edi, eax; mov esi, r14d; call a64_patch_b19 # b.ne tok_loop
    mov edi, 0x7200019F; call a64_emit32    # tst w12, #1
    mov edi, 1; call a64_emit_bcond_ph; mov edi, eax; mov esi, dword ptr [rbp - 56]; call a64_patch_b19 # b.ne tok_adv
    # quote_ch: consume '"'; handle '""' inside quotes or toggle in_quote
    mov edi, dword ptr [rbp - 32]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91000800; call a64_emit32    # add x0, x0, #2
    mov edi, 11; call .Lw64_emit_cbz_w_ph; mov r15, rax # cbz w11, flip_q
    WORD_PAIR 0x7940000A, 0x7100895F        # ldrh w10, [x0] ; cmp w10, #34 ('"')
    mov edi, 0; call a64_emit_bcond_ph; mov edi, eax; mov esi, dword ptr [rbp - 56]; call a64_patch_b19 # b.eq tok_adv
    # flip_q:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x5200016B; call a64_emit32    # eor w11, w11, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26 # b tok_loop
    # done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    WORD_PAIR 0xAA0903E0, 0xA8C17BFD        # mov x0, x9 ; ldp x29, x30, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # --- HELPER_OS_ARG(x0=idx, x1=out_opt) -> x0=out_opt (str?, Win32 UTF-16 -> UTF-8, #101/#799) ---
.Lw64_ag:
    bt rbx, HELPER_OS_ARG
    jnc .Lw64_ev
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0103F4        # x19 = target_idx ; x20 = out_opt
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax # b.lt early_none
    call .Lw64_emit_path_alloc              # [sp+0..31]=scratch, [sp+32..65567]=decoded UTF-16 token
    mov edi, WIN_IAT_GET_CMD_LINE_W; call a64_emit_win_call
    WORD_PAIR 0xAA0003F5, 0xD2800016        # x21 = wchar_t* p ; x22 = cur_idx = 0
    mov r13, qword ptr [rip + g_code_len]   # skip_ws:
    mov edi, 0x794002AA; call a64_emit32    # ldrh w10, [x21]
    mov edi, 10; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 16], rax # cbz w10, none
    mov edi, 0x7100815F; call a64_emit32    # cmp w10, #32 (' ')
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq ws_adv
    mov edi, 0x7100255F; call a64_emit32    # cmp w10, #9 ('\t')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax # b.ne tok_start
    # ws_adv:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91000AB5; call a64_emit32    # add x21, x21, #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26 # b skip_ws
    # tok_start: decode token into [sp+32 .. sp+65568) (x13=dst, x14=dst_end, w11=in_quote)
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0x910083ED         # add x13, sp, #32 (dst)
    .long 0x914043EE         # add x14, sp, #65536
    .long 0x910081CE         # add x14, x14, #32 (dst_end)
    .long 0x5280000B         # mov w11, #0 (in_quote = 0)
    WORDS_END
    mov r14, qword ptr [rip + g_code_len]   # tok_loop:
    mov edi, 0x794002AA; call a64_emit32    # ldrh w10, [x21]
    mov edi, 10; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 24], rax # cbz w10, tok_done_nul
    mov edi, 0x7101715F; call a64_emit32    # cmp w10, #92 ('\\')
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 32], rax # b.eq bs_run
    mov edi, 0x7100895F; call a64_emit32    # cmp w10, #34 ('"')
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 40], rax # b.eq quote_ch
    mov edi, 11; call .Lw64_emit_cbnz_w_ph; mov r15, rax # cbnz w11, emit_and_adv
    mov edi, 0x7100815F; call a64_emit32    # cmp w10, #32 (' ')
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 48], rax # b.eq tok_done_ws
    mov edi, 0x7100255F; call a64_emit32    # cmp w10, #9 ('\t')
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 56], rax # b.eq tok_done_ws
    # emit_and_adv:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 64], rax           # save emit_and_adv_off
    mov edi, r15d; mov rsi, rax; call a64_patch_b19
    WORD_PAIR 0x91000AB5, 0xEB0E01BF        # add x21, x21, #2 ; cmp x13, x14
    mov edi, 2; call a64_emit_bcond_ph; mov edi, eax; mov esi, r14d; call a64_patch_b19 # b.hs tok_loop
    mov edi, 0x780025AA; call a64_emit32    # strh w10, [x13], #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26 # b tok_loop
    # bs_run: count consecutive backslashes into x12
    mov edi, dword ptr [rbp - 32]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD280000C; call a64_emit32    # mov x12, #0
    mov r15, qword ptr [rip + g_code_len]   # bs_loop:
    WORDS
    .long 0x9100058C         # add x12, x12, #1
    .long 0x91000AB5         # add x21, x21, #2
    .long 0x794002AA         # ldrh w10, [x21]
    .long 0x7101715F         # cmp w10, #92 ('\\')
    WORDS_END
    mov edi, 0; call a64_emit_bcond_ph; mov edi, eax; mov esi, r15d; call a64_patch_b19 # b.eq bs_loop
    mov edi, 0x7100895F; call a64_emit32    # cmp w10, #34 ('"')
    mov edi, 1; call a64_emit_bcond_ph; push rax # [bs1] b.ne bs_emit_lit
    # Before '"': emit x12/2 backslashes, then odd escapes '"' / even toggles quote
    WORD_PAIR 0xD341FD8F, 0x52800B89        # lsr x15, x12, #1 ; mov w9, #92 ('\\')
    mov r15, qword ptr [rip + g_code_len]   # bs_emit_half:
    mov edi, 15; call a64_emit_cbz_ph; push rax # [bs2] cbz x15, bs_half_done
    mov edi, 0xEB0E01BF; call a64_emit32    # cmp x13, x14
    mov edi, 2; call a64_emit_bcond_ph; push rax # [bs3] b.hs bs_half_done
    WORD_PAIR 0x780025A9, 0xD10005EF        # strh w9, [x13], #2 ; sub x15, x15, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r15d; call a64_patch_b26 # b bs_emit_half
    # bs_half_done:
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b19             # [bs3]
    pop rdi; call a64_patch_b19             # [bs2]
    mov edi, 0x7200019F; call a64_emit32    # tst w12, #1
    mov edi, 1; call a64_emit_bcond_ph; mov edi, eax; mov esi, dword ptr [rbp - 64]; call a64_patch_b19 # b.ne emit_and_adv
    call a64_emit_b_ph; push rax            # [bs4] b quote_ch
    # bs_emit_lit: emit all x12 literal backslashes, then reprocess w10 in tok_loop
    pop r15                                 # [bs4] b quote_ch
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [bs1]
    mov edi, 0x52800B89; call a64_emit32    # mov w9, #92 ('\\')
    push r15                                # save [bs4]
    mov r15, qword ptr [rip + g_code_len]   # bs_lit_lp:
    mov edi, 12; call a64_emit_cbz_ph; mov edi, eax; mov esi, r14d; call a64_patch_b19 # cbz x12, tok_loop
    mov edi, 0xEB0E01BF; call a64_emit32    # cmp x13, x14
    mov edi, 2; call a64_emit_bcond_ph; mov edi, eax; mov esi, r14d; call a64_patch_b19 # b.hs tok_loop
    WORD_PAIR 0x780025A9, 0xD100058C        # strh w9, [x13], #2 ; sub x12, x12, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r15d; call a64_patch_b26 # b bs_lit_lp
    # quote_ch: consume '"'; handle '""' inside quotes or toggle in_quote
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b26             # [bs4]
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, 0x91000AB5; call a64_emit32    # add x21, x21, #2
    mov edi, 11; call .Lw64_emit_cbz_w_ph; mov r15, rax # cbz w11, flip_q
    WORD_PAIR 0x794002AA, 0x7100895F        # ldrh w10, [x21] ; cmp w10, #34 ('"')
    mov edi, 0; call a64_emit_bcond_ph; mov edi, eax; mov esi, dword ptr [rbp - 64]; call a64_patch_b19 # b.eq emit_and_adv
    # flip_q:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x5200016B; call a64_emit32    # eor w11, w11, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26 # b tok_loop
    # tok_done_ws: consume whitespace separator
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, 0x91000AB5; call a64_emit32    # add x21, x21, #2
    # tok_done_nul:
    mov edi, dword ptr [rbp - 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xEB1302DF; call a64_emit32    # cmp x22, x19
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq found
    mov edi, 0x910006D6; call a64_emit32    # add x22, x22, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26 # b skip_ws
    # found: convert decoded UTF-16 token [sp+32 .. x13) -> UTF-8 via WideCharToMultiByte
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0x910083F5         # add x21, sp, #32 (tok_start)
    .long 0xCB1501B6         # sub x22, x13, x21 (byte len)
    .long 0xD341FED6         # lsr x22, x22, #1 (cch = UTF-16 code units)
    WORDS_END
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 72], rax # cbz x22, empty_arg
    WORDS
    .long 0xAA1503E2         # mov x2, x21 (lpWideCharStr)
    .long 0xAA1603E3         # mov x3, x22 (cchWideChar)
    .long 0xD2800004         # mov x4, #0 (lpMultiByteStr = NULL)
    .long 0xD2800005         # mov x5, #0 (cbMultiByte = 0)
    WORDS_END
    xor edi, edi; call .Lw64_emit_w2u8_call
    mov edi, 0x2A0003F3; call a64_emit32    # mov w19, w0 (utf8_len, zero-extended)
    mov edi, 19; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 80], rax # cbz w19, empty_arg
    mov edi, 0x91000660; call a64_emit32    # add x0, x19, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORDS
    .long 0xF90003E0         # str x0, [sp] (save dst)
    .long 0xAA0003E4         # mov x4, x0 (lpMultiByteStr = dst)
    .long 0xAA1503E2         # mov x2, x21 (lpWideCharStr)
    .long 0xAA1603E3         # mov x3, x22 (cchWideChar)
    .long 0xAA1303E5         # mov x5, x19 (cbMultiByte = utf8_len)
    WORDS_END
    xor edi, edi; call .Lw64_emit_w2u8_call
    WORDS
    .long 0xF94003E9         # ldr x9, [sp] (dst)
    .long 0x2A0003EA         # mov w10, w0 (actual bytes written, zero-extended)
    .long 0x382A693F         # strb wzr, [x9, x10] (NUL terminate)
    .long 0xAA0903F3         # mov x19, x9 (dst)
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 88], rax # b store_some
    # empty_arg:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 72]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0x3900001F, 0xAA0003F3        # strb wzr, [x0] ; mov x19, x0
    # store_some:
    mov edi, dword ptr [rbp - 88]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    WORD_PAIR 0xD2800029, 0xF9000289        # mov x9, #1 ; str x9, [x20, #0]
    mov edi, 0xF9000693; call a64_emit32    # str x19, [x20, #8]
    call a64_emit_b_ph; mov r15, rax        # b free_and_ret
    # none:
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xF900029F, 0xF900069F        # str xzr, [x20, #0] ; str xzr, [x20, #8]
    # free_and_ret:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call .Lw64_emit_path_free
    call a64_emit_b_ph; mov r14, rax        # b arg_ret
    # early_none:
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xF900029F, 0xF900069F        # str xzr, [x20, #0] ; str xzr, [x20, #8]
    # arg_ret:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    call a64_emit_net_epi

    # --- HELPER_OS_ENV(x0=name, x1=out_opt) -> x0=out_opt (str?) ---
.Lw64_ev:
    bt rbx, HELPER_OS_ENV
    jnc .Lw64_nm
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ENV * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0103F4        # x19 = name ; x20 = out_opt
    WORD_PAIR 0xD2800001, 0xD2800002        # lpBuffer = NULL ; nSize = 0
    mov edi, WIN_IAT_GET_ENV_VAR_A; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov r13, rax # cbz w0, not found (#799)
    WORD_PAIR 0x2A0003F5, 0x2A0003E0        # mov w21, w0 (needed) ; mov w0, w0 (zero-ext DWORD)
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F6, 0xAA1303E0        # x22 = buf ; x0 = name
    WORD_PAIR 0xAA1603E1, 0xAA1503E2        # x1 = buf ; x2 = needed
    mov edi, WIN_IAT_GET_ENV_VAR_A; call a64_emit_win_call
    WORD_PAIR 0xD2800029, 0xF9000289
    mov edi, 0xF9000696; call a64_emit32
    call a64_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xF900029F, 0xF900069F
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1403E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_OS_NOW_MS() -> x0=ms (Unix epoch ms via GetSystemTimeAsFileTime) ---
.Lw64_nm:
    bt rbx, HELPER_OS_NOW_MS
    jnc .Lw64_ex2
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], rax
    WORD_PAIR 0xA9BE7BFD, 0x910043E0        # stp x29, x30, [sp, #-32]! ; add x0, sp, #16
    mov edi, WIN_IAT_GET_TICK_CNT64; call a64_emit_win_call
    mov edi, 0xF9400BE0; call a64_emit32    # ldr x0, [sp, #16]
    mov edi, 9; movabs rsi, 116444736000000000; call a64_mov_imm64
    WORD_PAIR 0xCB090000, 0xD284E209        # sub x0, x0, x9 ; mov x9, #10000
    WORD_PAIR 0x9AC90800, 0xA8C27BFD        # udiv x0, x0, x9 ; ldp x29, x30, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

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
# Uses 4 KiB BSS stdin buffer at bss+0x62000 ([pos, end, 4096B]) for 1 ReadFile / 4 KiB.
.global a64_win_emit_fs_read_line
a64_win_emit_fs_read_line:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    cmp qword ptr [rip + g_bss_size], 0x64000
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x64000
1:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_LINE * 8], rax
    call a64_emit_net_pro
    WORDS
    .long 0xD10103FF         # sub sp, sp, #64 ([sp..23]=sb, [sp+40]=nread)
    .long 0xAA0003F3         # x19 = out_opt
    .long 0xD2800014         # x20 = got_any = 0
    .long 0xD2800015         # x21 = hStdin (lazy)
    .long 0xF90003FF         # sb = {0,0,0}
    .long 0xF90007FF
    .long 0xF9000BFF
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000016; call a64_emit32    # adrp x22, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    mov edi, 0x91418AD6; call a64_emit32    # add x22, x22, #0x62, lsl #12
    mov r13, qword ptr [rip + g_code_len]   # read_loop:
    WORD_PAIR 0xA9402AC9, 0xEB0A013F        # ldp x9, x10, [x22] (pos, end) ; cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph; push rax # [0] b.lo have_byte
    mov edi, 21; call a64_emit_cbnz_ph; push rax # [H] cbnz x21, have_handle
    mov edi, 0x92800120; call a64_emit32    # mov x0, #-10 (STD_INPUT_HANDLE)
    mov edi, WIN_IAT_GET_STD_HANDLE; call a64_emit_win_call
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = hStdin
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [H]
    WORDS
    .long 0xB9002BFF         # str wzr, [sp, #40] (nread=0)
    .long 0xAA1503E0         # x0 = hStdin
    .long 0x910042C1         # x1 = x22 + 16 (4096B buf)
    .long 0xD2820002         # x2 = 4096
    .long 0x9100A3E3         # x3 = sp + 40 (&nread)
    .long 0xD2800004         # x4 = NULL
    WORDS_END
    mov edi, WIN_IAT_READ_FILE; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbz_w_ph; push rax # [1] cbz w0, eof (#799)
    mov edi, 0xB9402BE9; call a64_emit32    # ldr w9, [sp, #40]
    mov edi, 9; call .Lw64_emit_cbz_w_ph; push rax # [2] cbz w9, eof
    WORD_PAIR 0xF90002DF, 0xF90006C9        # str xzr, [x22] (pos=0) ; str x9, [x22, #8] (end=nread)
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    # have_byte:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [0]
    WORDS
    .long 0x910042CA         # add x10, x22, #16
    .long 0x38696941         # ldrb w1, [x10, x9]
    .long 0x91000529         # add x9, x9, #1
    .long 0xF90002C9         # str x9, [x22] (pos++)
    .long 0xD2800034         # x20 = 1 (got_any)
    .long 0x7100283F         # cmp w1, #10 ('\n')
    WORDS_END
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
    add rsp, 24                             # drop [0],[1],[2]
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

# a64_win_emit_fs_raw_io(rdi=&g_helper_offs) - HELPER_FS_RAW_IO(x0=path, x1=ptr, x2=len, x3=mode) -> x0 (#732: -GetLastError)
.global a64_win_emit_fs_raw_io
a64_win_emit_fs_raw_io:
    push rbp; mov rbp, rsp
    sub rsp, 96
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0103F4        # x19 = path ; x20 = ptr
    WORD_PAIR 0xAA0203F5, 0xAA0303F6        # x21 = len ; x22 = mode
    call .Lw64_emit_path_alloc              # [sp+0..31]=scratch, [sp+32..65567]=wide path (#101)
    mov edi, 0xF10002BF; call a64_emit32    # cmp x21, #0 (reject negative len -> -87)
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 72], rax # b.lt bad_len
    mov edi, 19; mov esi, 32; mov edx, 32768; call .Lw64_emit_utf8_to_wide
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 64], rax # cbz w0, err_gle (#101/#799)
    mov edi, 22; call a64_emit_cbnz_ph; mov qword ptr [rbp - 8], rax # mode!=0 -> write
    # Read branch (#168, #732: capture GetLastError before CloseHandle, handle ERROR_BROKEN_PIPE=109, cap chunks to 0x7FFFFFFF)
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32 (wide path)
    mov edi, 1; mov esi, 0x80000000; call a64_mov_imm64
    mov edi, 0xD2800002 | (.Lwin_read_share << 5); call a64_emit32
    WORD_PAIR 0xD2800003, 0xD2800064
    WORD_PAIR 0xD2801005, 0xD2800006
    mov edi, WIN_IAT_CREATE_FILE_W; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax # b.eq err_gle
    WORD_PAIR 0xAA0003F3, 0xD2800016        # x19 = hFile ; x22 = total = 0
    mov r13, qword ptr [rip + g_code_len]   # rd_loop:
    mov edi, 0xEB1502DF; call a64_emit32    # cmp x22, x21
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax # b.hs rd_done
    WORDS
    .long 0xB90003FF         # str wzr, [sp]
    .long 0xAA1303E0         # x0 = hFile
    .long 0x8B160281         # x1 = x20 + x22
    .long 0xCB1602A2         # x2 = x21 - x22
    .long 0xB2407BE9         # mov x9, #0x7fffffff
    .long 0xEB09005F         # cmp x2, x9
    .long 0x9A828122         # csel x2, x9, x2, hi
    .long 0x910003E3         # x3 = sp (&nread)
    .long 0xD2800004         # x4 = NULL
    WORDS_END
    mov edi, WIN_IAT_READ_FILE; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbnz_w_ph; mov rbx, rax # cbnz w0, rd_ok (#799)
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    mov edi, 0x7101B41F; call a64_emit32    # cmp w0, #109 (ERROR_BROKEN_PIPE)
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 24], rax # b.eq rd_done
    WORDS
    .long 0x2A0003E0         # mov w0, w0 (zero-extend DWORD)
    .long 0x35000040         # cbnz w0, +8
    .long 0xD2800020         # mov x0, #1
    .long 0xCB0003E0         # neg x0, x0
    .long 0xAA0003F6         # mov x22, x0 (-GetLastError)
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax # b close_err
    # rd_ok:
    mov edi, ebx; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB94003E9; call a64_emit32    # ldr w9, [sp]
    mov edi, 9; call .Lw64_emit_cbz_w_ph; mov r15, rax # cbz w9, rd_done
    mov edi, 0x8B0902D6; call a64_emit32    # add x22, x22, x9
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # rd_done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 80], rax # cbz w0, err_gle
    mov edi, 0xAA1603E0; call a64_emit32
    call a64_emit_b_ph; mov qword ptr [rbp - 40], rax # b ret
    # Write branch: CreateFileW(path, GENERIC_WRITE, 0, 0, CREATE_ALWAYS=2, 0x80, 0)
    # Loop on partial writes, cap each WriteFile call to 0x7FFFFFFF, return -GetLastError or -29 on 0 progress (#168, #732).
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32 (wide path)
    mov edi, 1; mov esi, 0x40000000; call a64_mov_imm64
    WORDS
    .long 0xD2800002
    .long 0xD2800003
    .long 0xD2800044
    .long 0xD2801005
    .long 0xD2800006
    WORDS_END
    mov edi, WIN_IAT_CREATE_FILE_W; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 48], rax # b.eq err_gle
    WORD_PAIR 0xAA0003F3, 0xD2800016        # x19 = hFile ; x22 = total = 0
    mov r13, qword ptr [rip + g_code_len]   # wr_loop:
    mov edi, 0xEB1502DF; call a64_emit32    # cmp x22, x21
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax # b.hs wr_done
    WORDS
    .long 0xB90003FF         # str wzr, [sp]
    .long 0xAA1303E0         # x0 = hFile
    .long 0x8B160281         # x1 = x20 + x22
    .long 0xCB1602A2         # x2 = x21 - x22
    .long 0xB2407BE9         # mov x9, #0x7fffffff
    .long 0xEB09005F         # cmp x2, x9
    .long 0x9A828122         # csel x2, x9, x2, hi
    .long 0x910003E3         # x3 = sp (&written)
    .long 0xD2800004         # x4 = NULL
    WORDS_END
    mov edi, WIN_IAT_WRITE_FILE; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 56], rax # cbz w0, wr_gle_close (#799)
    mov edi, 0xB94003E9; call a64_emit32    # ldr w9, [sp]
    mov edi, 9; call .Lw64_emit_cbz_w_ph; mov r15, rax # cbz w9, wr_stalled
    mov edi, 0x8B0902D6; call a64_emit32    # add x22, x22, x9
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # wr_done:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 88], rax # cbz w0, err_gle
    mov edi, 0xAA1603E0; call a64_emit32    # x0 = total written
    call a64_emit_b_ph; mov r14, rax        # b ret
    # wr_gle_close: capture GetLastError before CloseHandle (#732)
    mov edi, dword ptr [rbp - 56]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    WORDS
    .long 0x2A0003E0         # mov w0, w0
    .long 0x35000040         # cbnz w0, +8
    .long 0xD2800020         # mov x0, #1
    .long 0xCB0003E0         # neg x0, x0
    .long 0xAA0003F6         # mov x22, x0 (-GetLastError)
    WORDS_END
    call a64_emit_b_ph; push rax            # [1] b close_err
    # wr_stalled: 0-byte write -> -29 (-ERROR_WRITE_FAULT)
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92800396; call a64_emit32    # mov x22, #-29
    # close_err: x22 holds saved negative error code across CloseHandle (#732)
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b26             # [1]
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xAA1603E0; call a64_emit32    # x0 = saved -err
    call a64_emit_b_ph; mov r15, rax        # b ret
    # bad_len: negative len -> -87 (-ERROR_INVALID_PARAMETER)
    mov edi, dword ptr [rbp - 72]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92800AC0; call a64_emit32    # mov x0, #-87
    call a64_emit_b_ph; push rax            # [2] b ret
    # err_gle: no open handle (or CloseHandle failed) -> -GetLastError()
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19
    mov edi, dword ptr [rbp - 88]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    WORDS
    .long 0x2A0003E0         # mov w0, w0
    .long 0x35000040         # cbnz w0, +8
    .long 0xD2800020         # mov x0, #1
    .long 0xCB0003E0         # neg x0, x0
    WORDS_END
    # ret:
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b26             # [2]
    mov edi, dword ptr [rbp - 40]; call a64_patch_b26
    mov edi, r14d; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    call .Lw64_emit_path_free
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
    WORD_PAIR 0xAA0203F3, 0xAA0303F4        # x19 = out_res ; x20 = op
    mov edi, 0xAA0103F5; call a64_emit32    # x21 = p2
    call .Lw64_emit_path_alloc              # [sp+32..65567] = wide p1 (#101)
    xor edi, edi; mov esi, 32; mov edx, 32768; call .Lw64_emit_utf8_to_wide
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 32], rax # cbz w0, err (#101/#799)
    # op==0: CreateDirectoryW(p1_w, NULL)
    mov edi, 20; call a64_emit_cbnz_ph; mov r13, rax
    WORD_PAIR 0x910083E0, 0xD2800001        # add x0, sp, #32 ; mov x1, #0
    mov edi, WIN_IAT_CREATE_DIR_W; call a64_emit_win_call
    call a64_emit_b_ph; mov qword ptr [rbp - 8], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # op==1: RemoveDirectoryW(p1_w)
    mov edi, 0xF100069F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32
    mov edi, WIN_IAT_REMOVE_DIR_W; call a64_emit_win_call
    call a64_emit_b_ph; mov qword ptr [rbp - 16], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # op==2: MoveFileExW(p1_w, p2_w, MOVEFILE_REPLACE_EXISTING=1) (#101/#169)
    mov edi, 0xF1000A9F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    call .Lw64_emit_path_alloc              # [sp+32]=p2_w, [sp+65568]=p1_w
    mov edi, 21; mov esi, 32; mov edx, 32768; call .Lw64_emit_utf8_to_wide
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov r14, rax # cbz w0, mv_done (w0=0, GLE set)
    WORDS
    .long 0x914043E0         # add x0, sp, #65536
    .long 0x91008000         # add x0, x0, #32 (p1_w)
    .long 0x910083E1         # add x1, sp, #32 (p2_w)
    .long 0xD2800022         # mov x2, #1 (MOVEFILE_REPLACE_EXISTING)
    WORDS_END
    mov edi, WIN_IAT_MOVE_FILE_W; call a64_emit_win_call
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call .Lw64_emit_path_free               # release second path buffer (preserves w0)
    call a64_emit_b_ph; mov qword ptr [rbp - 24], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # op==3: SetCurrentDirectoryW(p1_w)
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32
    mov edi, WIN_IAT_SET_CUR_DIR_W; call a64_emit_win_call
    # check BOOL return (32-bit w0, #799)
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b26
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov r14, rax
    WORD_PAIR 0xF900027F, 0xF900067F
    call a64_emit_b_ph; mov r15, rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    mov edi, 0x2A0003E0; call a64_emit32    # mov w0, w0 (zero-extend DWORD, #799)
    WORD_PAIR 0xD2800029, 0xF9000269
    mov edi, 0xF9000660; call a64_emit32
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call .Lw64_emit_path_free
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_net_epi

    # --- HELPER_FS_STAT_OP(x0=path, x1=out_res, x2=op: 0=isDir,1=isFile,2=fileSize) ---
.Lw64e_stat:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP
    jz .Lw64e_ld
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_STAT_OP * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0103F4        # x19 = path ; x20 = out_res
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = op
    call .Lw64_emit_path_alloc              # [sp+32..65567] = wide path (#101)
    mov edi, 19; mov esi, 32; mov edx, 32768; call .Lw64_emit_utf8_to_wide
    xor edi, edi; call .Lw64_emit_cbnz_w_ph; mov r13, rax # cbnz w0, conv_ok (#101/#799)
    mov edi, 0xF1000ABF; call a64_emit32    # cmp x21, #2
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 40], rax # b.eq fs_err
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    call a64_emit_b_ph; mov qword ptr [rbp - 48], rax # b done
    # conv_ok:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF1000ABF; call a64_emit32    # cmp x21, #2
    mov edi, 0; call a64_emit_bcond_ph; mov r13, rax # b.eq fileSize
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32
    mov edi, WIN_IAT_GET_FILE_ATTR_W; call a64_emit_win_call
    mov edi, 0x3100041F; call a64_emit32    # cmn w0, #1
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq ret0
    WORD_PAIR 0xD280020A, 0x6A0A001F        # mov x10, #0x10 (DIR) ; tst w0, w10 (#799)
    mov edi, 21; call a64_emit_cbnz_ph; mov r15, rax # op==1 (isFile)
    mov edi, 0x9A9F07E0; call a64_emit32    # cset x0, ne (isDir)
    call a64_emit_b_ph; mov qword ptr [rbp - 8], rax
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq (isFile)
    call a64_emit_b_ph; mov qword ptr [rbp - 16], rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32
    call a64_emit_b_ph; mov qword ptr [rbp - 24], rax
    # fileSize: CreateFileW + GetFileSize + CloseHandle
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32
    mov edi, 1; mov esi, 0x80000000; call a64_mov_imm64
    mov edi, 0xD2800002 | (.Lwin_read_share << 5); call a64_emit32
    WORD_PAIR 0xD2800003, 0xD2800064
    WORD_PAIR 0xD2801005, 0xD2800006
    mov edi, WIN_IAT_CREATE_FILE_W; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # err
    WORDS
    .long 0xAA0003F6         # mov x22, x0 (hFile)
    .long 0xB90003FF         # str wzr, [sp]
    .long 0x910003E1         # mov x1, sp (&high)
    WORDS_END
    mov edi, WIN_IAT_GET_FILE_SIZE; call a64_emit_win_call
    WORD_PAIR 0x2A0003F3, 0x3100041F        # mov w19, w0 (zero-ext low 32) ; cmn w0, #1 (#729)
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax # b.ne sz_ok
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov r15, rax # cbz w0, sz_ok (0xFFFFFFFF valid low size)
    WORD_PAIR 0x2A0003F5, 0xAA1603E0        # mov w21, w0 (err) ; mov x0, x22 (hFile)
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21 (err)
    call a64_emit_b_ph; mov qword ptr [rbp - 56], rax # b fs_err_store
    # sz_ok:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    WORDS
    .long 0xB94003E9         # ldr w9, [sp] (high)
    .long 0xAA098273         # orr x19, x19, x9, lsl #32 (size64)
    .long 0xAA1603E0         # x0 = hFile
    WORDS_END
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    WORD_PAIR 0xF900029F, 0xF9000693
    mov edi, 0xAA1403E0; call a64_emit32
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    # fs_err:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, WIN_IAT_GET_LAST_ERROR; call a64_emit_win_call
    mov edi, 0x2A0003E0; call a64_emit32    # mov w0, w0 (zero-extend DWORD, #799)
    # fs_err_store:
    mov edi, dword ptr [rbp - 56]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    WORD_PAIR 0xD2800029, 0xF9000289
    WORD_PAIR 0xF9000680, 0xAA1403E0
    # done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b26
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 48]; call a64_patch_b26
    call .Lw64_emit_path_free
    call a64_emit_net_epi

    # --- HELPER_FS_LIST_DIR(x0=path, x1=out_vec) -> x0=out_vec (#101/#624/#799) ---
.Lw64e_ld:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_LIST_DIR
    jz .Lw64e_om
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_LIST_DIR * 8], rax
    call a64_emit_net_pro
    WORDS
    .long 0xAA0003F3         # x19 = path
    .long 0xAA0103F4         # x20 = out_vec
    .long 0xF900029F         # vec = {0,0,0}
    .long 0xF900069F
    .long 0xF9000A9F
    .long 0x39400269         # ldrb w9, [x19] (empty path -> empty list, #624)
    WORDS_END
    mov edi, 9; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 16], rax # cbz w9, early_ret
    call .Lw64_emit_path_alloc              # 65536B wide pattern / UTF-8 entry buffer
    mov edi, 0xD10983FF; call a64_emit32    # sub sp, sp, #608 ([sp..591]=WIN32_FIND_DATAW, [sp+592]=saved, [sp+608..]=buf)
    mov edi, 19; mov esi, 608; mov edx, 32766; call .Lw64_emit_utf8_to_wide
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 8], rax # cbz w0, done
    # Append "\*" (or "*" if path already ends with '\' or '/') in UTF-16
    WORDS
    .long 0x2A0003E9         # mov w9, w0 (cch incl NUL, >= 2)
    .long 0xD1000529         # sub x9, x9, #1 (index of NUL)
    .long 0x910983EA         # add x10, sp, #608
    .long 0x8B09054A         # add x10, x10, x9, lsl #1 (&nul)
    .long 0x785FE14B         # ldurh w11, [x10, #-2] (last wchar)
    .long 0x7101717F         # cmp w11, #92 ('\\')
    WORDS_END
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq skip_sep
    mov edi, 0x7100BD7F; call a64_emit32    # cmp w11, #47 ('/')
    mov edi, 0; call a64_emit_bcond_ph; mov r15, rax # b.eq skip_sep
    WORD_PAIR 0x52800B8B, 0x7800254B        # mov w11, #92 ('\\') ; strh w11, [x10], #2
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    WORDS
    .long 0x5280054B         # mov w11, #42 ('*')
    .long 0x7900014B         # strh w11, [x10, #0]
    .long 0x7900055F         # strh wzr, [x10, #2] (NUL)
    .long 0x910983E0         # add x0, sp, #608 (pat_w)
    .long 0x910003E1         # mov x1, sp (&WIN32_FIND_DATAW)
    WORDS_END
    mov edi, WIN_IAT_FIND_FIRST_W; call a64_emit_win_call
    mov edi, 0xB100041F; call a64_emit32    # cmn x0, #1
    mov edi, 0; call a64_emit_bcond_ph; mov qword ptr [rbp - 24], rax # b.eq done
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = hFind
    mov r13, qword ptr [rip + g_code_len]   # entry_loop:
    mov edi, 0x9100B3F3; call a64_emit32    # add x19, sp, #44 (cFileName WCHAR[260])
    # skip "." and ".." in UTF-16
    WORD_PAIR 0x79400269, 0x7100B93F        # ldrh w9, [x19, #0] ; cmp w9, #46 ('.')
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax # b.ne keep
    mov edi, 0x79400669; call a64_emit32    # ldrh w9, [x19, #2]
    mov edi, 9; call .Lw64_emit_cbz_w_ph; push rax # [1] skip "."
    mov edi, 0x7100B93F; call a64_emit32    # cmp w9, #46 ('.')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax # b.ne keep
    mov edi, 0x79400A69; call a64_emit32    # ldrh w9, [x19, #4]
    mov edi, 9; call .Lw64_emit_cbz_w_ph; push rax # [2] skip ".."
    # keep: convert cFileName (UTF-16) -> UTF-8 into [sp+608] and push onto out_vec
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    WORDS
    .long 0xAA1303E2         # mov x2, x19 (cFileName)
    .long 0x12800003         # mov w3, #-1
    .long 0x910983E4         # add x4, sp, #608 (reuse buffer)
    .long 0xD2808005         # mov x5, #1024 (max 260*3+1=781)
    WORDS_END
    mov edi, 0x80; call .Lw64_emit_w2u8_call # WC_ERR_INVALID_CHARS
    xor edi, edi; call .Lw64_emit_cbz_w_ph; push rax # [3] cbz w0, next
    WORD_PAIR 0x2A0003F6, 0x2A0003E0        # mov w22, w0 (bytes incl NUL) ; mov w0, w0
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORDS
    .long 0xF9012BE0         # str x0, [sp, #592] (saved copy)
    .long 0x910983E1         # add x1, sp, #608 (src)
    .long 0xAA1603E2         # mov x2, x22 (len incl NUL)
    WORDS_END
    call a64_emit_memcpy_x0_x1_x2
    WORD_PAIR 0xAA1403E0, 0xF9412BE1        # mov x0, x20 (out_vec) ; ldr x1, [sp, #592]
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    # next:
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b19             # [3]
    pop rdi; call a64_patch_b19             # [2]
    pop rdi; call a64_patch_b19             # [1]
    WORD_PAIR 0xAA1503E0, 0x910003E1        # x0 = hFind ; x1 = sp
    mov edi, WIN_IAT_FIND_NEXT_W; call a64_emit_win_call
    xor edi, edi; call .Lw64_emit_cbnz_w_ph # cbnz w0, entry_loop (#799)
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0xAA1503E0; call a64_emit32
    mov edi, WIN_IAT_FIND_CLOSE; call a64_emit_win_call
    # done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, 0x910983FF; call a64_emit32    # add sp, sp, #608
    call .Lw64_emit_path_free
    # early_ret:
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (out_vec)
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
    mov edi, 0x2A0003E0; call a64_emit32    # mov w0, w0 (zero-extend DWORD, #799)
    call a64_emit_b_ph; mov qword ptr [rbp - 8], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100043F; call a64_emit32    # cmp x1, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    # op==1: sleepMs — ignore <= 0 (#516), loop in <= 0x7FFFFFFF ms chunks (#625)
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 24], rax # b.le done
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (remaining ms)
    mov r14, qword ptr [rip + g_code_len]   # .sleep_loop:
    WORDS
    .long 0xB2407BE9         # mov x9, #0x7fffffff
    .long 0xEB09027F         # cmp x19, x9
    .long 0x9A938120         # csel x0, x9, x19, hi
    .long 0xCB000273         # sub x19, x19, x0
    WORDS_END
    mov edi, WIN_IAT_SLEEP; call a64_emit_win_call
    mov edi, 19; call a64_emit_cbnz_ph      # cbnz x19, .sleep_loop
    mov edi, eax; mov esi, r14d; call a64_patch_b19
    call a64_emit_b_ph; mov qword ptr [rbp - 16], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # op==2: cwd — GetCurrentDirectoryW + WideCharToMultiByte + exact-size alloc (#101/#736/#799)
    call .Lw64_emit_path_alloc              # [sp+32..65567] = 32768 UTF-16 units
    WORD_PAIR 0x52900000, 0x910083E1        # mov w0, #32768 ; add x1, sp, #32
    mov edi, WIN_IAT_GET_CUR_DIR_W; call a64_emit_win_call
    mov edi, 0x2A0003E9; call a64_emit32    # mov w9, w0 (zero-extend DWORD)
    mov edi, 9; call .Lw64_emit_cbz_w_ph; mov r14, rax # cbz w9, cwd_empty
    WORD_PAIR 0x5290000A, 0x6B0A013F        # mov w10, #32768 ; cmp w9, w10
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax # b.hs cwd_empty
    # Query exact UTF-8 byte length (including NUL)
    WORDS
    .long 0x910083E2         # add x2, sp, #32
    .long 0x12800003         # mov w3, #-1
    .long 0xD2800004         # mov x4, #0
    .long 0xD2800005         # mov x5, #0
    WORDS_END
    mov edi, 0x80; call .Lw64_emit_w2u8_call
    mov edi, 0x2A0003F4; call a64_emit32    # mov w20, w0 (needed UTF-8 bytes incl NUL)
    mov edi, 20; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 32], rax # cbz w20, cwd_empty
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORDS
    .long 0xAA0003F3         # mov x19, x0 (dst)
    .long 0x910083E2         # add x2, sp, #32 (src_w)
    .long 0x12800003         # mov w3, #-1
    .long 0xAA1303E4         # mov x4, x19 (dst)
    .long 0xAA1403E5         # mov x5, x20 (cap)
    WORDS_END
    mov edi, 0x80; call .Lw64_emit_w2u8_call
    xor edi, edi; call .Lw64_emit_cbnz_w_ph; mov qword ptr [rbp - 40], rax # cbnz w0, cwd_ok
    mov edi, 0x3900027F; call a64_emit32    # strb wzr, [x19]
    # cwd_ok:
    mov edi, dword ptr [rbp - 40]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    call a64_emit_b_ph; mov qword ptr [rbp - 48], rax # b cwd_done
    # cwd_empty:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    # cwd_done:
    mov edi, dword ptr [rbp - 48]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call .Lw64_emit_path_free
    # done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b26
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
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
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 8], rax # cbz w0, pipe_err (#799)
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
    xor edi, edi; call .Lw64_emit_cbz_w_ph; mov qword ptr [rbp - 16], rax # cbz w0, spawn_err (#799)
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
    xor edi, edi; call .Lw64_emit_cbz_w_ph; push rax # [1] cbz w0, pipe_eof (#799)
    mov edi, 0xB941F3E9; call a64_emit32    # ldr w9, [sp, #496]
    mov edi, 9; call .Lw64_emit_cbz_w_ph; push rax # [2] cbz w9, pipe_eof
    # Scan chunk [sp .. sp + w9) for embedded NUL byte (#651); keep draining pipe if already flagged
    mov edi, 0xF940EFEB; call a64_emit32    # ldr x11, [sp, #472] (saw_nul = [orig_sp + 216])
    mov edi, 11; call a64_emit_cbnz_ph      # cbnz x11, rd_pipe
    mov edi, eax; mov esi, r14d; call a64_patch_b19
    mov edi, 0xD280000A; call a64_emit32    # mov x10, #0
    mov r15, qword ptr [rip + g_code_len]   # nul_scan:
    mov edi, 0x386A6BEB; call a64_emit32    # ldrb w11, [sp, x10]
    mov edi, 11; call .Lw64_emit_cbnz_w_ph; push rax # [3] cbnz w11, nul_next
    WORD_PAIR 0xD280002B, 0xF900EFEB        # mov x11, #1 ; str x11, [sp, #472] (saw_nul = 1)
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26 # b rd_pipe
    # nul_next:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    WORD_PAIR 0x9100054A, 0xEB09015F        # add x10, x10, #1 ; cmp x10, x9
    mov edi, 3; call a64_emit_bcond_ph      # b.lo nul_scan
    mov edi, eax; mov esi, r15d; call a64_patch_b19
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
    mov edi, 0xB900F3FF; call a64_emit32    # str wzr, [sp, #240] (exit_code = 0)
    WORD_PAIR 0xF94043E0, 0x9103C3E1        # ldr x0, [sp, #128] ; add x1, sp, #240 (&exit_code)
    mov edi, WIN_IAT_GET_EXIT_CODE; call a64_emit_win_call
    mov edi, 0xF94043E0; call a64_emit32
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xF94047E0; call a64_emit32    # ldr x0, [sp, #136] (hThread)
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xB940F3E0; call a64_emit32    # ldr w0, [sp, #240] (exit_code)
    mov edi, 21; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax # op==0 done
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = exit_code
    mov edi, 22; call a64_emit_cbnz_ph; mov r14, rax # non-zero -> err
    # Reject output containing embedded NUL bytes with err(22) (EINVAL) (#651)
    mov edi, 0xF9406FE9; call a64_emit32    # ldr x9, [sp, #216] (saw_nul)
    mov edi, 9; call a64_emit_cbz_ph; push rax # cbz x9, ok_out
    mov edi, 0xD28002D6; call a64_emit32    # mov x22, #22 (EINVAL)
    call a64_emit_b_ph; push rax            # b out_err
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # ok_out
    mov edi, 0x910303E0; call a64_emit32    # &sb = sp+192
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xAA0003F3, 0x910303E0
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xF900029F, 0xF9000693
    mov edi, 0xAA1403E0; call a64_emit32
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    # non-zero exit code (or embedded NUL -> err(22)) for execOutput:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    pop rdi; call a64_patch_b26             # from saw_nul -> out_err
    add rsp, 8
    mov edi, 0x910303E0; call a64_emit32
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xD2800029, 0xF9000289
    WORD_PAIR 0xF9000696, 0xAA1403E0
    call a64_emit_b_ph; mov qword ptr [rbp - 40], rax
    # spawn_err: close pipe handles if op != 0 (#627)
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 21; call a64_emit_cbz_ph; mov r15, rax # cbz x21, pipe_err
    mov edi, 0xF94073E0; call a64_emit32    # ldr x0, [sp, #224] (hRead)
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xF94077E0; call a64_emit32    # ldr x0, [sp, #232] (hWrite)
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    # pipe_err:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r15d; call a64_patch_b19
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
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

# Local sync emitters to avoid repeating VirtualAlloc/VirtualFree/CreateEventA sequences (#628)
.Lw64_emit_valloc_page:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 (lpAddress = NULL)
    mov edi, 1; mov esi, 4096; call a64_mov_imm64 # x1 = 4096
    mov edi, 2; mov esi, 0x3000; call a64_mov_imm64 # x2 = MEM_COMMIT|MEM_RESERVE
    mov edi, 0xD2800083; call a64_emit32    # mov x3, #4 (PAGE_READWRITE)
    mov edi, WIN_IAT_VIRTUAL_ALLOC; jmp a64_emit_win_call

.Lw64_emit_vfree_x19:
    WORD_PAIR 0xAA1303E0, 0xD2800001        # mov x0, x19 ; mov x1, #0 (dwSize)
    mov edi, 2; mov esi, 0x8000; call a64_mov_imm64 # x2 = MEM_RELEASE
    mov edi, WIN_IAT_VIRTUAL_FREE; jmp a64_emit_win_call

# .Lw64_emit_create_event(edi=bManualReset 0/1, esi=bInitialState 0/1) -> x0 = HANDLE
.Lw64_emit_create_event:
    push rbx; push r12
    mov ebx, edi
    mov r12d, esi
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 (lpEventAttributes = NULL)
    mov edi, ebx; and edi, 1; shl edi, 5; or edi, 0xD2800001; call a64_emit32 # mov x1, #bManualReset
    mov edi, r12d; and edi, 1; shl edi, 5; or edi, 0xD2800002; call a64_emit32 # mov x2, #bInitialState
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (lpName = NULL)
    mov edi, WIN_IAT_CREATE_EVENT_A; call a64_emit_win_call
    pop r12; pop rbx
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
    WORD_PAIR 0xD2800000, 0xD65F03C0        # mov x0, #0 ; ret

    # op 0: spawn(x1=fn, x2=arg) -> x0=tcb ([0]=fn, [8]=arg, [16]=ret, [24]=hThread)
    mov edi, dword ptr [rbp - 4]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xA9BE53F3         # stp x19, x20, [sp, #-32]!
    .long 0xA9017BF5         # stp x21, x30, [sp, #16]
    .long 0xAA0103F4         # mov x20, x1 (fn)
    .long 0xAA0203F5         # mov x21, x2 (arg)
    WORDS_END
    call .Lw64_emit_valloc_page
    xor edi, edi; call a64_emit_cbz_ph; mov r12, rax # cbz x0, sp_fail
    WORDS
    .long 0xAA0003F3         # mov x19, x0 (tcb)
    .long 0xF9000274         # str x20, [x19, #0]
    .long 0xF9000675         # str x21, [x19, #8]
    .long 0xF9000A7F         # str xzr, [x19, #16]
    .long 0xF9000E7F         # str xzr, [x19, #24]
    .long 0xD2800000         # mov x0, #0 (lpThreadAttributes = NULL)
    .long 0xD2800001         # mov x1, #0 (dwStackSize = 0)
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0x10000002, 0xAA1303E3        # adr x2, .tramp (patched below) ; mov x3, x19 (tcb)
    WORD_PAIR 0xD2800004, 0xD2800005        # mov x4, #0 (dwCreationFlags) ; mov x5, #0 (lpThreadId)
    mov edi, WIN_IAT_CREATE_THREAD; call a64_emit_win_call
    xor edi, edi; call a64_emit_cbz_ph; mov r14, rax # cbz x0, sp_free
    WORDS
    .long 0xF9000E60         # str x0, [x19, #24] (hThread)
    .long 0xAA1303E0         # mov x0, x19
    .long 0xA9417BF5         # ldp x21, x30, [sp, #16]
    .long 0xA8C253F3         # ldp x19, x20, [sp], #32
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
    .long 0xD65F03C0         # ret
    WORDS_END
    # sp_free:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call .Lw64_emit_vfree_x19
    # sp_fail:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xA9417BF5        # mov x0, #0 ; ldp x21, x30, [sp, #16]
    WORD_PAIR 0xA8C253F3, 0xD65F03C0        # ldp x19, x20, [sp], #32 ; ret

    # op 1: join(x1=tcb) -> x0=ret
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax # cbz x1, ret0
    WORDS
    .long 0xA9BE53F3         # stp x19, x20, [sp, #-32]!
    .long 0xA9017BF5         # stp x21, x30, [sp, #16]
    .long 0xAA0103F3         # mov x19, x1 (tcb)
    .long 0xF9400E60         # ldr x0, [x19, #24] (hThread)
    .long 0x92800001         # mov x1, #-1 (INFINITE)
    WORDS_END
    mov edi, WIN_IAT_WAIT_SINGLE; call a64_emit_win_call
    mov edi, 0xF9400E60; call a64_emit32    # ldr x0, [x19, #24] (hThread)
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, 0xF9400A74; call a64_emit32    # ldr x20, [x19, #16] (ret)
    call .Lw64_emit_vfree_x19
    WORD_PAIR 0xAA1403E0, 0xA9417BF5        # mov x0, x20 ; ldp x21, x30, [sp, #16]
    WORD_PAIR 0xA8C253F3, 0xD65F03C0        # ldp x19, x20, [sp], #32 ; ret
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xD65F03C0        # mov x0, #0 ; ret

    # op 2: atomicNew(x1=init)
    mov edi, dword ptr [rbp - 12]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BF7BF3, 0xAA0103F3        # stp x19, x30, [sp, #-16]! ; mov x19, x1
    call .Lw64_emit_valloc_page
    xor edi, edi; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xF9000013; call a64_emit32    # str x19, [x0]
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA8C17BF3, 0xD65F03C0        # ldp x19, x30, [sp], #16 ; ret

    # op 3: atomicLoad(x1=a)
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD5033BBF, 0xC8DFFC20        # dmb ish ; ldar x0, [x1]
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 4: atomicStore(x1=a, x2=val)
    mov edi, dword ptr [rbp - 20]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xC89FFC22, 0xD5033BBF        # stlr x2, [x1] ; dmb ish
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 5: atomicAdd(x1=a, x2=delta) -> old_val
    mov edi, dword ptr [rbp - 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xC85FFC20         # ldaxr x0, [x1]
    .long 0x8B02000B         # add x11, x0, x2
    .long 0xC80AFC2B         # stlxr w10, x11, [x1]
    .long 0x35FFFFAA         # cbnz w10, -12
    .long 0xD65F03C0         # ret
    WORDS_END

    # op 6: atomicCas(x1=a, x2=exp, x3=des) -> bool
    mov edi, dword ptr [rbp - 28]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xC85FFC29         # ldaxr x9, [x1]
    .long 0xEB02013F         # cmp x9, x2
    .long 0x540000A1         # b.ne +20 (fail -> clrex)
    .long 0xC80AFC23         # stlxr w10, x3, [x1]
    .long 0x35FFFF8A         # cbnz w10, -16
    .long 0xD2800020         # mov x0, #1
    .long 0xD65F03C0         # ret
    .long 0xD5033F5F         # clrex
    .long 0xD2800000         # mov x0, #0
    .long 0xD65F03C0         # ret
    WORDS_END

    # op 7: atomicFree(x1=a)
    mov edi, dword ptr [rbp - 32]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    WORD_PAIR 0xA9BF7BF3, 0xAA0103F3        # stp x19, x30, [sp, #-16]! ; mov x19, x1
    call .Lw64_emit_vfree_x19
    mov edi, 0xA8C17BF3; call a64_emit32    # ldp x19, x30, [sp], #16
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xD65F03C0        # mov x0, #0 ; ret

    # op 8: mutexNew() -> [0]=u32 state, [8]=hEvent (auto-reset)
    mov edi, dword ptr [rbp - 36]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xA9BF7BF3; call a64_emit32    # stp x19, x30, [sp, #-16]!
    call .Lw64_emit_valloc_page
    xor edi, edi; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (mutex)
    xor edi, edi; xor esi, esi; call .Lw64_emit_create_event # auto-reset, initial=FALSE
    WORD_PAIR 0xF9000660, 0xAA1303E0        # str x0, [x19, #8] ; mov x0, x19
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA8C17BF3, 0xD65F03C0        # ldp x19, x30, [sp], #16 ; ret

    # op 9: mutexLock(x1=m)
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 80], eax
    mov edi, dword ptr [rbp - 40]; mov rsi, rax; call a64_patch_b19
    mov edi, 0x885FFC29; call a64_emit32    # ldaxr w9, [x1]
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax
    WORD_PAIR 0x5280002B, 0x880AFC2B        # mov w11, #1 ; stlxr w10, w11, [x1]
    WORD_PAIR 0x35FFFF8A, 0xD65F03C0        # cbnz w10, -16 ; ret
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD5033F5F, 0xA9BF7BF3        # clrex ; stp x19, x30, [sp, #-16]!
    mov edi, 0xAA0103F3; call a64_emit32    # mov x19, x1
    mov rbx, qword ptr [rip + g_code_len]   # .loop:
    WORD_PAIR 0x885FFE69, 0x5280004B        # ldaxr w9, [x19] ; mov w11, #2
    WORD_PAIR 0x880AFE6B, 0x35FFFFAA        # stlxr w10, w11, [x19] ; cbnz w10, -12
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    WORD_PAIR 0xF9400660, 0x92800001        # ldr x0, [x19, #8] ; mov x1, #-1 (INFINITE)
    mov edi, WIN_IAT_WAIT_SINGLE; call a64_emit_win_call
    mov edi, ebx; call a64_emit_b_to
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA8C17BF3, 0xD65F03C0        # ldp x19, x30, [sp], #16 ; ret

    # op 10: mutexUnlock(x1=m)
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [rbp - 84], eax
    mov edi, dword ptr [rbp - 44]; mov rsi, rax; call a64_patch_b19
    WORDS
    .long 0x885FFC29         # ldaxr w9, [x1]
    .long 0x5100052B         # sub w11, w9, #1
    .long 0x880AFC2B         # stlxr w10, w11, [x1]
    .long 0x35FFFFAA         # cbnz w10, -12
    .long 0x7100053F         # cmp w9, #1
    WORDS_END
    xor edi, edi; call a64_emit_bcond_ph; mov r12, rax
    WORD_PAIR 0x889FFC3F, 0xA9BF7BF3        # stlr wzr, [x1] ; stp x19, x30, [sp, #-16]!
    mov edi, 0xF9400420; call a64_emit32    # ldr x0, [x1, #8]
    mov edi, WIN_IAT_SET_EVENT; call a64_emit_win_call
    mov edi, 0xA8C17BF3; call a64_emit32    # ldp x19, x30, [sp], #16
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 11: mutexFree(x1=m)
    mov edi, dword ptr [rbp - 48]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    WORD_PAIR 0xA9BF7BF3, 0xAA0103F3        # stp x19, x30, [sp, #-16]! ; mov x19, x1
    mov edi, 0xF9400660; call a64_emit32    # ldr x0, [x19, #8] (hEvent)
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call .Lw64_emit_vfree_x19
    mov edi, 0xA8C17BF3; call a64_emit32    # ldp x19, x30, [sp], #16
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xD65F03C0        # mov x0, #0 ; ret

    # op 12: chanNew(x1=cap)
    mov edi, dword ptr [rbp - 52]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BE53F3, 0xA9017BF5        # stp x19, x20, [sp, #-32]! ; stp x21, x30, [sp, #16]
    mov edi, 0xF100043F; call a64_emit32    # cmp x1, #1
    mov edi, 10; call a64_emit_bcond_ph; mov r12, rax # b.ge 1f
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD37CFC29; call a64_emit32    # lsr x9, x1, #60 (reject capacity overflow)
    mov edi, 9; call a64_emit_cbnz_ph; mov r13, rax # cbnz x9, ch_ovf
    WORD_PAIR 0xAA0103F4, 0xD37DF021        # mov x20, x1 (cap) ; lsl x1, x1, #3 (cap * 8)
    mov edi, 9; mov esi, 72 + 4095; call a64_mov_imm64
    mov edi, 0x8B090021; call a64_emit32    # add x1, x1, x9
    mov edi, 9; mov rsi, -4096; call a64_mov_imm64
    WORD_PAIR 0x8A090021, 0xD2800000        # and x1, x1, x9 (aligned size) ; mov x0, #0
    mov edi, 2; mov esi, 0x3000; call a64_mov_imm64 # x2 = MEM_COMMIT|MEM_RESERVE
    mov edi, 0xD2800083; call a64_emit32    # mov x3, #4 (PAGE_READWRITE)
    mov edi, WIN_IAT_VIRTUAL_ALLOC; call a64_emit_win_call
    xor edi, edi; call a64_emit_cbz_ph; mov r12, rax
    WORD_PAIR 0xAA0003F3, 0xF9000A74        # mov x19, x0 (ch) ; str x20, [x19, #16] (cap)
    xor edi, edi; xor esi, esi; call .Lw64_emit_create_event # hMutexEvt: auto, 0
    mov edi, 0xF9000660; call a64_emit32    # str x0, [x19, #8]
    mov edi, 1; xor esi, esi; call .Lw64_emit_create_event   # hNotEmpty: manual, 0
    mov edi, 0xF9001A60; call a64_emit32    # str x0, [x19, #48]
    mov edi, 1; mov esi, 1; call .Lw64_emit_create_event     # hNotFull: manual, 1
    WORD_PAIR 0xF9001E60, 0xAA1303E0        # str x0, [x19, #56] (hNotFull) ; mov x0, x19
    call a64_emit_b_ph; mov r14, rax        # b ch_ret
    # ch_ovf:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    # ch_ret:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b26
    WORD_PAIR 0xA9417BF5, 0xA8C253F3        # ldp x21, x30, [sp, #16] ; ldp x19, x20, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # op 13: chanSend(x1=ch, x2=val) -> x0=1(sent)|0(closed)
    # [ch+64]=ne_waiters (u32), [ch+68]=nf_waiters (u32), [ch+72..]=ring
    mov edi, dword ptr [rbp - 56]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BE53F3, 0xA9017BF5        # stp x19, x20, [sp, #-32]! ; stp x21, x30, [sp, #16]
    WORD_PAIR 0xAA0103F3, 0xAA0203F4        # mov x19, x1 (ch) ; mov x20, x2 (val)
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xB9400669; call a64_emit32    # ldr w9, [x19, #4] (closed)
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax
    WORD_PAIR 0xF9400E69, 0xF9400A6A        # ldr x9, [x19, #24] (len) ; ldr x10, [x19, #16] (cap)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs full
    WORDS
    .long 0xF9401669         # ldr x9, [x19, #40] (tail)
    .long 0x9101226A         # add x10, x19, #72 (&ring[0])
    .long 0xF8297954         # str x20, [x10, x9, lsl #3] (ring[tail] = val)
    .long 0x91000529         # add x9, x9, #1
    .long 0xF9400A6A         # ldr x10, [x19, #16] (cap)
    .long 0xEB0A013F         # cmp x9, x10
    WORDS_END
    mov edi, 3; call a64_emit_bcond_ph; mov r14, rax # b.lo 1f
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xF9001669         # str x9, [x19, #40] (tail)
    .long 0xF9400E69         # ldr x9, [x19, #24] (len)
    .long 0x91000529         # add x9, x9, #1
    .long 0xF9000E69         # str x9, [x19, #24] (len)
    .long 0xB9404269         # ldr w9, [x19, #64] (ne_waiters)
    WORDS_END
    mov edi, 9; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 0xF9401A60; call a64_emit32    # ldr x0, [x19, #48] (hNotEmpty)
    mov edi, WIN_IAT_SET_EVENT; call a64_emit_win_call
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    WORD_PAIR 0xD2800020, 0xA9417BF5        # mov x0, #1 ; ldp x21, x30, [sp, #16]
    WORD_PAIR 0xA8C253F3, 0xD65F03C0        # ldp x19, x20, [sp], #32 ; ret
    # full:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xB9404669         # ldr w9, [x19, #68] (nf_waiters)
    .long 0x11000529         # add w9, w9, #1
    .long 0xB9004669         # str w9, [x19, #68]
    .long 0xF9401E60         # ldr x0, [x19, #56] (hNotFull)
    WORDS_END
    mov edi, WIN_IAT_RESET_EVENT; call a64_emit_win_call
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    WORD_PAIR 0xF9401E60, 0x92800001        # ldr x0, [x19, #56] (hNotFull) ; mov x1, #-1
    mov edi, WIN_IAT_WAIT_SINGLE; call a64_emit_win_call
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    WORDS
    .long 0xB9404669         # ldr w9, [x19, #68] (nf_waiters)
    .long 0x51000529         # sub w9, w9, #1
    .long 0xB9004669         # str w9, [x19, #68]
    WORDS_END
    mov edi, ebx; call a64_emit_b_to
    # closed:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    WORD_PAIR 0xD2800000, 0xA9417BF5        # mov x0, #0 ; ldp x21, x30, [sp, #16]
    WORD_PAIR 0xA8C253F3, 0xD65F03C0        # ldp x19, x20, [sp], #32 ; ret

    # op 14: chanRecv(x1=ch, x2=&opt) -> x0=&opt
    mov edi, dword ptr [rbp - 60]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BE53F3, 0xA9017BF5        # stp x19, x20, [sp, #-32]! ; stp x21, x30, [sp, #16]
    WORD_PAIR 0xAA0103F3, 0xAA0203F4        # mov x19, x1 (ch) ; mov x20, x2 (&opt)
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xF9400E69; call a64_emit32    # ldr x9, [x19, #24] (len)
    mov edi, 9; call a64_emit_cbz_ph; mov r12, rax
    WORDS
    .long 0xF9401269         # ldr x9, [x19, #32] (head)
    .long 0x9101226A         # add x10, x19, #72 (&ring[0])
    .long 0xF8697955         # ldr x21, [x10, x9, lsl #3] (val = ring[head])
    .long 0x91000529         # add x9, x9, #1
    .long 0xF9400A6A         # ldr x10, [x19, #16] (cap)
    .long 0xEB0A013F         # cmp x9, x10
    WORDS_END
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax # b.lo 1f
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORDS
    .long 0xF9001269         # str x9, [x19, #32] (head)
    .long 0xF9400E69         # ldr x9, [x19, #24] (len)
    .long 0xD1000529         # sub x9, x9, #1
    .long 0xF9000E69         # str x9, [x19, #24] (len)
    .long 0xB9404669         # ldr w9, [x19, #68] (nf_waiters)
    WORDS_END
    mov edi, 9; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 0xF9401E60; call a64_emit32    # ldr x0, [x19, #56] (hNotFull)
    mov edi, WIN_IAT_SET_EVENT; call a64_emit_win_call
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    WORDS
    .long 0xD2800029         # mov x9, #1
    .long 0xF9000289         # str x9, [x20, #0] (tag = Some)
    .long 0xF9000695         # str x21, [x20, #8] (val)
    .long 0xAA1403E0         # mov x0, x20
    .long 0xA9417BF5         # ldp x21, x30, [sp, #16]
    .long 0xA8C253F3         # ldp x19, x20, [sp], #32
    .long 0xD65F03C0         # ret
    WORDS_END
    # empty:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB9400669; call a64_emit32    # ldr w9, [x19, #4] (closed)
    mov edi, 9; call a64_emit_cbnz_ph; mov r14, rax
    WORDS
    .long 0xB9404269         # ldr w9, [x19, #64] (ne_waiters)
    .long 0x11000529         # add w9, w9, #1
    .long 0xB9004269         # str w9, [x19, #64]
    .long 0xF9401A60         # ldr x0, [x19, #48] (hNotEmpty)
    WORDS_END
    mov edi, WIN_IAT_RESET_EVENT; call a64_emit_win_call
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    WORD_PAIR 0xF9401A60, 0x92800001        # ldr x0, [x19, #48] (hNotEmpty) ; mov x1, #-1
    mov edi, WIN_IAT_WAIT_SINGLE; call a64_emit_win_call
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    WORDS
    .long 0xB9404269         # ldr w9, [x19, #64] (ne_waiters)
    .long 0x51000529         # sub w9, w9, #1
    .long 0xB9004269         # str w9, [x19, #64]
    WORDS_END
    mov edi, ebx; call a64_emit_b_to
    # empty & closed:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    WORDS
    .long 0xF900029F         # str xzr, [x20, #0] (tag = None)
    .long 0xF900069F         # str xzr, [x20, #8]
    .long 0xAA1403E0         # mov x0, x20
    .long 0xA9417BF5         # ldp x21, x30, [sp, #16]
    .long 0xA8C253F3         # ldp x19, x20, [sp], #32
    .long 0xD65F03C0         # ret
    WORDS_END

    # op 15: chanClose(x1=ch)
    mov edi, dword ptr [rbp - 64]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xA9BF7BF3, 0xAA0103F3        # stp x19, x30, [sp, #-16]! ; mov x19, x1
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 80]; call a64_emit_bl_to # bl mlock
    WORD_PAIR 0x52800029, 0xB9000669        # mov w9, #1 ; str w9, [x19, #4] (closed = 1)
    mov edi, 0xB9404269; call a64_emit32    # ldr w9, [x19, #64] (ne_waiters)
    mov edi, 9; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xF9401A60; call a64_emit32    # ldr x0, [x19, #48] (hNotEmpty)
    mov edi, WIN_IAT_SET_EVENT; call a64_emit_win_call
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB9404669; call a64_emit32    # ldr w9, [x19, #68] (nf_waiters)
    mov edi, 9; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xF9401E60; call a64_emit32    # ldr x0, [x19, #56] (hNotFull)
    mov edi, WIN_IAT_SET_EVENT; call a64_emit_win_call
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, dword ptr [rbp - 84]; call a64_emit_bl_to # bl munlock
    WORD_PAIR 0xA8C17BF3, 0xD65F03C0        # ldp x19, x30, [sp], #16 ; ret

    # op 16: chanFree(x1=ch)
    mov edi, dword ptr [rbp - 68]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax
    WORD_PAIR 0xA9BF7BF3, 0xAA0103F3        # stp x19, x30, [sp, #-16]! ; mov x19, x1
    mov edi, 0xF9400660; call a64_emit32    # ldr x0, [x19, #8] (hMutexEvt)
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9401A60; call a64_emit32    # ldr x0, [x19, #48] (hNotEmpty)
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9401E60; call a64_emit32    # ldr x0, [x19, #56] (hNotFull)
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax
    mov edi, WIN_IAT_CLOSE_HANDLE; call a64_emit_win_call
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call .Lw64_emit_vfree_x19
    mov edi, 0xA8C17BF3; call a64_emit32    # ldp x19, x30, [sp], #16
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xD65F03C0        # mov x0, #0 ; ret

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

SEC_RODATA
.Lw64_cmd_pfx: .asciz "cmd.exe /c "
