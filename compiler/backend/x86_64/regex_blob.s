# compiler/backend/x86_64/regex_blob.s
# Pure-Assembly x86_64 SSE2 SIMD-Prefiltered Thompson NFA / Pike VM Regex Engine
# Zero libc, zero syscalls, zero heap during compilation, 100% PIC (0 relocations).
# NOTE: Uses Mach-O private labels (L*, no leading dot) so both ELF and Mach-O emit 0 relocations!
#
# Entry: _luma_x64_regex_start(rdi=op, rsi=pat, rdx=text, rcx=arg3, r8=alloc_fn, r9=vec_push_fn) -> rax
#   op 0: test(pat, text) -> bool (0|1)
#   op 1: find(pat, text, out_opt) -> out_opt (str?)
#   op 2: findIndex(pat, text, out_opt) -> out_opt (i64?)
#   op 3: count(pat, text) -> i64
#   op 4: findAll(pat, text, out_vec) -> out_vec (Vec<str>)
#   op 5: replace(pat, text, repl) -> str
#   op 6: replaceAll(pat, text, repl) -> str
#   op 7: split(pat, text, out_vec) -> out_vec (Vec<str>)
#
# Context layout at rbx (12288 bytes = 3 x 4KB pages on stack):
#   +0     .. +2047  : states[256]      (8B each: +0 op, +1 arg1, +2 arg2, +3 pad, +4 u16 out1, +6 u16 out2; up to 255 usable states)
#   +2048  .. +3071  : classes[32][32]  (32 x 256-bit charclass bitmaps)
#   +3072  .. +3199  : uclass_hdr[32]   (4B each: +0 u16 start, +2 u16 count into uranges)
#   +3200  .. +3711  : uranges[64]      (8B each: +0 u32 lo, +4 u32 hi Unicode codepoint ranges)
#   +3712  .. +3967  : lit_buf[4][64]   (up to 4 unescaped literals for SIMD prefilters)
#   +3968  .. +3999  : lit_lens[4]      (i64[4])
#   +4000  .. +4031  : pf_bytes[32]     (multi-first bytes OR [lo, span] OR up to 4 SSE2 [lo, span] pairs)
#   +4096  .. +6143  : start_cur[256]   (i64 leftmost match start per active state)
#   +6144  .. +8191  : dead_from[256]   (i64 dead-state suffix watermark, lazily initialized when flags bit 5 is set)
#   +8192  .. +10239 : start_nxt[256]   (i64 leftmost match start for next step)
#   +10240 : op
#   +10248 : pat
#   +10256 : text
#   +10264 : arg3 (repl or out_ptr)
#   +10272 : alloc_fn
#   +10280 : vec_push_fn
#   +10288 : pat_len
#   +10296 : text_len
#   +10304 : nstates
#   +10312 : nclasses
#   +10320 : flags (bit0=icase, bit1=multiline, bit2=dotall, bit3=has_lazy, bit4=has_alt, bit5=has_dead)
#   +10328 : pf_mode (0=general, 1=pure_lit, 2=pure_alt_lit, 3=lit_prefix, 4=multi_first, 5=anchored, 6=range_first, 8=class_first)
#   +10336 : pf_count
#   +10344 : pat_cur
#   +10352 : pat_end
#   +10360 : comp_err
#   +10368 : repl_len
#   +10376 : tmp0
#   +10384 : tmp1
#   +10392 : tmp2
#   +10400 : nuranges
#
# Opcodes:
#   0  = OP_MATCH
#   1  = OP_CHAR   (arg1=byte, arg2=icase, out1=next)
#   2  = OP_ANY    (arg1=dotall, out1=next, out2=ucont_chain)
#   3  = OP_CLASS  (arg1=class_idx, arg2=uflags[bit0=utf8_aware, bit1=negate_utf8], out1=next, out2=ucont_chain)
#   4  = OP_SPLIT  (out1=higher_priority_branch, out2=lower_priority_branch)
#   5  = OP_JMP    (out1=target)
#   6  = OP_BOL    (arg1=multiline, out1=next)
#   7  = OP_EOL    (arg1=multiline, out1=next)
#   8  = OP_WB     (out1=next)
#   9  = OP_NWB    (out1=next)
#   10 = OP_UCONT  (UTF-8 continuation byte 0x80..0xBF, out1=next)

.intel_syntax noprefix

# ============================================================================
# Shared Assembler Macros (deduplicated matching and anchor rules, #481)
# ============================================================================

# Test if byte in eax is ASCII word char [0-9A-Za-z_]; writes 0|1 to \outreg. Clobbers \tmp.
.macro IS_WORD_BYTE outreg, tmp
    lea \tmp, [rax - 48]
    cmp \tmp, 10; jb Liwb1_\@
    mov \tmp, eax; or \tmp, 32; sub \tmp, 97
    cmp \tmp, 26; jb Liwb1_\@
    cmp al, 95; je Liwb1_\@
    xor \outreg, \outreg
    jmp Liwbd_\@
Liwb1_\@:
    mov \outreg, 1
Liwbd_\@:
.endm

# Shared consuming-state matcher (OP_CHAR=1, OP_ANY=2, OP_CLASS=3, OP_UCONT=10).
# Inputs: r11=state_idx, al=op, r9d=byte text[pos], \posreg=pos, \lenreg=text_len.
# On match: sets ecx = dst_state (zero-extended in rcx) and jumps to \ok_lbl.
# On mismatch: jumps to \fail_lbl.
# Clobbers: rax, rcx, rdx, r8. (Preserves rdi, rsi, r9, r10, r11, r12..r15 across cold UTF-8 call.)
.macro MATCH_CONSUMING posreg, lenreg, ok_lbl, fail_lbl
    cmp al, 1; je Lmmc_ch_\@
    cmp al, 2; je Lmmc_any_\@
    cmp al, 3; je Lmmc_cls_\@
    cmp al, 10; jne \fail_lbl
    # OP_UCONT (10): UTF-8 continuation byte 0x80..0xBF
    mov eax, r9d; and eax, 0xC0
    cmp eax, 0x80; jne \fail_lbl
    movzx ecx, word ptr [rbx + r11 * 8 + 4]
    jmp \ok_lbl
Lmmc_ch_\@:
    movzx edx, byte ptr [rbx + r11 * 8 + 1]
    cmp r9d, edx; je Lmmc_o1_\@
    cmp byte ptr [rbx + r11 * 8 + 2], 0; je \fail_lbl
    mov eax, edx; or eax, 32; sub eax, 97; cmp eax, 26; jae \fail_lbl
    xor edx, 32; cmp r9d, edx; jne \fail_lbl
    jmp Lmmc_o1_\@
Lmmc_any_\@:
    cmp r9d, 0x80; jae Lmmc_any_u8_\@
    cmp byte ptr [rbx + r11 * 8 + 1], 0; jne Lmmc_o1_\@
    cmp r9d, 10; je \fail_lbl
    jmp Lmmc_o1_\@
Lmmc_any_u8_\@:
    mov eax, r9d; and eax, 0xC0
    cmp eax, 0x80; je \fail_lbl
    movzx ecx, word ptr [rbx + r11 * 8 + 6]
    cmp r9d, 0xE0; jb Lmmc_u2_\@
    cmp r9d, 0xF0; jb Lmmc_u3_\@
    cmp r9d, 0xF8; jb \ok_lbl
    jmp \fail_lbl
Lmmc_u2_\@:
    add ecx, 2; jmp \ok_lbl
Lmmc_u3_\@:
    add ecx, 1; jmp \ok_lbl
Lmmc_cls_\@:
    cmp byte ptr [rbx + r11 * 8 + 2], 0; je Lmmc_cbmp_\@
    cmp r9d, 0x80; jae Lmmc_cu8_\@
Lmmc_cbmp_\@:
    movzx eax, byte ptr [rbx + r11 * 8 + 1]
    shl rax, 5; lea r8, [rbx + 2048 + rax]
    mov eax, r9d; shr eax, 3
    mov ecx, r9d; and ecx, 7
    movzx edx, byte ptr [r8 + rax]
    bt edx, ecx; jnc \fail_lbl
Lmmc_o1_\@:
    movzx ecx, word ptr [rbx + r11 * 8 + 4]
    jmp \ok_lbl
Lmmc_cu8_\@:
    push rdi; push rsi; push r9; push r10; push r11
    mov rdx, \lenreg
    mov rsi, \posreg
    lea rdi, [rbx + r11 * 8]
    call Lr_match_uclass
    pop r11; pop r10; pop r9; pop rsi; pop rdi
    test eax, eax; js \fail_lbl
    mov ecx, eax
    jmp \ok_lbl
.endm

# Shared anchor & word-boundary test (OP_BOL=6, OP_EOL=7, OP_WB=8, OP_NWB=9).
# Inputs: r11=state_idx, al=op, \posreg=pos, \lenreg=text_len.
# Jumps to \ok_lbl if assertion holds, else \fail_lbl.
# Clobbers: rax, rcx, rdx, r8, r9. (Preserves rdi, rsi, r10, r11, r12..r15!)
.macro CHECK_ANCHOR posreg, lenreg, ok_lbl, fail_lbl
    cmp al, 6; je Lmca_bol_\@
    cmp al, 7; je Lmca_eol_\@
    cmp al, 8; je Lmca_wb_\@
    cmp al, 9; jne \fail_lbl
    xor r8d, r8d                    # want_diff = 0 (\B)
    jmp Lmca_wbc_\@
Lmca_bol_\@:
    test \posreg, \posreg; jz \ok_lbl
    cmp byte ptr [rbx + r11 * 8 + 1], 0; je \fail_lbl
    mov rax, qword ptr [rbx + 10256]
    cmp byte ptr [rax + \posreg - 1], 10; je \ok_lbl
    jmp \fail_lbl
Lmca_eol_\@:
    cmp \posreg, \lenreg; je \ok_lbl
    cmp byte ptr [rbx + r11 * 8 + 1], 0; je \fail_lbl
    mov rax, qword ptr [rbx + 10256]
    cmp byte ptr [rax + \posreg], 10; je \ok_lbl
    jmp \fail_lbl
Lmca_wb_\@:
    mov r8d, 1                      # want_diff = 1 (\b)
Lmca_wbc_\@:
    mov r9, qword ptr [rbx + 10256]
    xor ecx, ecx                    # left_is_word
    test \posreg, \posreg; jz Lmca_wbr_\@
    movzx eax, byte ptr [r9 + \posreg - 1]
    IS_WORD_BYTE ecx, edx
Lmca_wbr_\@:
    xor edx, edx                    # right_is_word
    cmp \posreg, \lenreg; jae Lmca_wbm_\@
    movzx eax, byte ptr [r9 + \posreg]
    push rcx
    IS_WORD_BYTE edx, ecx
    pop rcx
Lmca_wbm_\@:
    xor ecx, edx
    cmp ecx, r8d; je \ok_lbl
    jmp \fail_lbl
.endm

.text
.globl _luma_x64_regex_start
_luma_x64_regex_start:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    # Allocate 12296 bytes (12288 context + 8 alignment), probing every 4KB guard page
    sub rsp, 4096; mov qword ptr [rsp], 0
    sub rsp, 4096; mov qword ptr [rsp], 0
    sub rsp, 4096
    mov qword ptr [rsp], 0
    sub rsp, 8
    mov qword ptr [rsp], 0
    mov rbx, rsp

    mov qword ptr [rbx + 10240], rdi # op
    mov qword ptr [rbx + 10248], rsi # pat
    mov qword ptr [rbx + 10256], rdx # text
    mov qword ptr [rbx + 10264], rcx # arg3
    mov qword ptr [rbx + 10272], r8  # alloc_fn
    mov qword ptr [rbx + 10280], r9  # vec_push_fn
    xor eax, eax
    mov qword ptr [rbx + 10304], rax # nstates
    mov qword ptr [rbx + 10312], rax # nclasses
    mov qword ptr [rbx + 10320], rax # flags
    mov qword ptr [rbx + 10328], rax # pf_mode
    mov qword ptr [rbx + 10336], rax # pf_count
    mov qword ptr [rbx + 10360], rax # comp_err
    mov qword ptr [rbx + 10400], rax # nuranges

    mov rdi, rsi
    call Lr_strlen
    mov qword ptr [rbx + 10288], rax
    mov rsi, qword ptr [rbx + 10248]
    mov qword ptr [rbx + 10344], rsi
    add rsi, rax
    mov qword ptr [rbx + 10352], rsi

    mov rdi, qword ptr [rbx + 10256]
    call Lr_strlen
    mov qword ptr [rbx + 10296], rax

    # Pre-init out_opt / out_vec
    mov rax, qword ptr [rbx + 10240]
    cmp rax, 1; je Lr_init_opt
    cmp rax, 2; je Lr_init_opt
    cmp rax, 4; je Lr_init_vec
    cmp rax, 7; je Lr_init_vec
    jmp Lr_do_compile
Lr_init_opt:
    mov rdi, qword ptr [rbx + 10264]
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    jmp Lr_do_compile
Lr_init_vec:
    mov rdi, qword ptr [rbx + 10264]
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0

Lr_do_compile:
    call Lr_compile
    cmp qword ptr [rbx + 10360], 0
    jne Lr_comp_fail
    call Lr_analyze_pf

    mov rax, qword ptr [rbx + 10240]
    cmp rax, 0; je Lr_op_test
    cmp rax, 1; je Lr_op_find
    cmp rax, 2; je Lr_op_find_idx
    cmp rax, 3; je Lr_op_count
    cmp rax, 4; je Lr_op_find_all
    cmp rax, 5; je Lr_op_replace
    cmp rax, 6; je Lr_op_replace_all
    cmp rax, 7; je Lr_op_split
    jmp Lr_ret0

Lr_comp_fail:
    mov rax, qword ptr [rbx + 10240]
    cmp rax, 1; je Lr_ret_arg3
    cmp rax, 2; je Lr_ret_arg3
    cmp rax, 4; je Lr_ret_arg3
    cmp rax, 7; je Lr_ret_arg3
    cmp rax, 5; je Lr_ret_text
    cmp rax, 6; je Lr_ret_text
    jmp Lr_ret0

Lr_ret_text:
    mov rax, qword ptr [rbx + 10256]
    jmp Lr_exit
Lr_ret_arg3:
    mov rax, qword ptr [rbx + 10264]
    jmp Lr_exit
Lr_ret0:
    xor eax, eax
Lr_exit:
    add rsp, 12296
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# ============================================================================
# Helpers: SSE2 strlen, memcpy, UTF-8 step/decode, hex, unified escape decoder
# ============================================================================
Lr_strlen:
    test rdi, rdi
    jz Lrsl_z
    mov rax, rdi
    pxor xmm0, xmm0
Lrsl_a:
    test al, 15
    jz Lrsl_v
    cmp byte ptr [rax], 0
    je Lrsl_d
    inc rax
    jmp Lrsl_a
Lrsl_v:
    movdqa xmm1, xmmword ptr [rax]
    pcmpeqb xmm1, xmm0
    pmovmskb ecx, xmm1
    test ecx, ecx
    jnz Lrsl_h
    add rax, 16
    jmp Lrsl_v
Lrsl_h:
    bsf ecx, ecx
    add rax, rcx
Lrsl_d:
    sub rax, rdi
    ret
Lrsl_z:
    xor eax, eax
    ret

# Lr_memcpy(rdi=dst, rsi=src, rdx=len)
Lr_memcpy:
    test rdx, rdx
    jz Lrmc_r
Lrmc_16:
    cmp rdx, 16
    jb Lrmc_1
    movdqu xmm0, xmmword ptr [rsi]
    movdqu xmmword ptr [rdi], xmm0
    add rsi, 16; add rdi, 16; sub rdx, 16
    jmp Lrmc_16
Lrmc_1:
    mov rcx, rdx
    cld
    rep movsb
Lrmc_r:
    ret

# Lr_utf8_next(rdi=pos) -> rax=next_pos (advances past one UTF-8 codepoint, #189)
Lr_utf8_next:
    mov r8, qword ptr [rbx + 10256]
    mov r9, qword ptr [rbx + 10296]
    lea rax, [rdi + 1]
Lru8_l:
    cmp rax, r9; jae Lru8_r
    movzx ecx, byte ptr [r8 + rax]
    and ecx, 0xC0
    cmp ecx, 0x80; jne Lru8_r
    inc rax; jmp Lru8_l
Lru8_r:
    ret

# Lr_decode_utf8(rdi=ptr, rsi=end) -> eax=cp, edx=len (0 if invalid/continuation/truncated)
Lr_decode_utf8:
    cmp rdi, rsi; jae Lrdu_bad
    movzx eax, byte ptr [rdi]
    cmp eax, 0x80; jb Lrdu_1
    cmp eax, 0xC2; jb Lrdu_bad
    cmp eax, 0xF4; ja Lrdu_bad
    mov r8, rsi; sub r8, rdi        # avail
    cmp eax, 0xE0; jb Lrdu_2
    cmp eax, 0xF0; jb Lrdu_3
    # 4-byte UTF-8
    cmp r8, 4; jb Lrdu_bad
    movzx ecx, byte ptr [rdi + 1]; mov r9d, ecx; and r9d, 0xC0; cmp r9d, 0x80; jne Lrdu_bad
    movzx edx, byte ptr [rdi + 2]; mov r9d, edx; and r9d, 0xC0; cmp r9d, 0x80; jne Lrdu_bad
    movzx r10d, byte ptr [rdi + 3]; mov r9d, r10d; and r9d, 0xC0; cmp r9d, 0x80; jne Lrdu_bad
    and eax, 0x07; shl eax, 18
    and ecx, 0x3F; shl ecx, 12; or eax, ecx
    and edx, 0x3F; shl edx, 6;  or eax, edx
    and r10d, 0x3F; or eax, r10d
    cmp eax, 0x10FFFF; ja Lrdu_bad
    mov edx, 4; ret
Lrdu_3:
    cmp r8, 3; jb Lrdu_bad
    movzx ecx, byte ptr [rdi + 1]; mov r9d, ecx; and r9d, 0xC0; cmp r9d, 0x80; jne Lrdu_bad
    movzx edx, byte ptr [rdi + 2]; mov r9d, edx; and r9d, 0xC0; cmp r9d, 0x80; jne Lrdu_bad
    and eax, 0x0F; shl eax, 12
    and ecx, 0x3F; shl ecx, 6; or eax, ecx
    and edx, 0x3F; or eax, edx
    mov edx, 3; ret
Lrdu_2:
    cmp r8, 2; jb Lrdu_bad
    movzx ecx, byte ptr [rdi + 1]; mov r9d, ecx; and r9d, 0xC0; cmp r9d, 0x80; jne Lrdu_bad
    and eax, 0x1F; shl eax, 6
    and ecx, 0x3F; or eax, ecx
    mov edx, 2; ret
Lrdu_1:
    mov edx, 1; ret
Lrdu_bad:
    xor eax, eax; xor edx, edx; ret

# Lr_match_uclass(rdi=state_ptr, rsi=pos, rdx=text_len) -> eax=dst_state (-1 on fail)
Lr_match_uclass:
    push r12; push r13
    mov r12, rdi                    # state_ptr
    mov r8, qword ptr [rbx + 10256] # text
    lea rdi, [r8 + rsi]
    lea rsi, [r8 + rdx]
    call Lr_decode_utf8             # eax=cp, edx=ulen
    cmp edx, 2; jb Lrmuc_fail
    mov r13d, edx                   # ulen (2..4)
    movzx r8d, byte ptr [r12 + 1]   # class_idx
    movzx r9d, byte ptr [r12 + 2]   # uflags
    movzx r10d, word ptr [rbx + 3072 + r8 * 4]     # u_start
    movzx r11d, word ptr [rbx + 3072 + r8 * 4 + 2] # u_count
    lea rsi, [rbx + 3200 + r10 * 8] # uranges + u_start
    xor ecx, ecx                    # found = 0
    xor edx, edx                    # i = 0
Lrmuc_l:
    cmp edx, r11d; jae Lrmuc_chk
    cmp eax, dword ptr [rsi + rdx * 8]; jb Lrmuc_nx
    cmp eax, dword ptr [rsi + rdx * 8 + 4]; ja Lrmuc_nx
    mov ecx, 1; jmp Lrmuc_chk
Lrmuc_nx:
    inc edx; jmp Lrmuc_l
Lrmuc_chk:
    shr r9d, 1; and r9d, 1
    xor ecx, r9d
    test ecx, ecx; jz Lrmuc_fail
    movzx eax, word ptr [r12 + 6]   # out2 = ucont3
    mov edx, 4; sub edx, r13d       # 2->+2, 3->+1, 4->+0
    add eax, edx
    pop r13; pop r12; ret
Lrmuc_fail:
    mov eax, -1
    pop r13; pop r12; ret

# Lr_hex_val(edi=ch) -> eax=0..15 or -1
Lr_hex_val:
    lea eax, [rdi - 48]
    cmp eax, 10; jb Lrhv_ok
    mov eax, edi; or eax, 32; sub eax, 97
    cmp eax, 6; jb Lrhv_af
    mov eax, -1; ret
Lrhv_af:
    add eax, 10
Lrhv_ok:
    ret

# Lr_parse_esc(): unified escape decoder (pat_cur points right after '\\') (#185, #187)
# Output: eax = kind (0=byte in edx, 1=predef class letter in edx, 2=\b (edx=8), 3=\B, 4=\A, 5=\z, -1=error)
# Advances [rbx + 10344]. Preserves r12..r15.
Lr_parse_esc:
    mov r8, qword ptr [rbx + 10344]
    mov r9, qword ptr [rbx + 10352]
    cmp r8, r9; jae Lrpesc_err
    movzx ecx, byte ptr [r8]
    inc r8; mov qword ptr [rbx + 10344], r8
    cmp ecx, 100; je Lrpesc_cls     # \d
    cmp ecx, 68;  je Lrpesc_cls     # \D
    cmp ecx, 119; je Lrpesc_cls     # \w
    cmp ecx, 87;  je Lrpesc_cls     # \W
    cmp ecx, 115; je Lrpesc_cls     # \s
    cmp ecx, 83;  je Lrpesc_cls     # \S
    cmp ecx, 98;  je Lrpesc_wb      # \b
    cmp ecx, 66;  je Lrpesc_nwb     # \B
    cmp ecx, 65;  je Lrpesc_bol     # \A
    cmp ecx, 122; je Lrpesc_eol     # \z
    cmp ecx, 110; jne Lrpe_1; mov edx, 10; jmp Lrpesc_byte
Lrpe_1: cmp ecx, 114; jne Lrpe_2; mov edx, 13; jmp Lrpesc_byte
Lrpe_2: cmp ecx, 116; jne Lrpe_3; mov edx, 9;  jmp Lrpesc_byte
Lrpe_3: cmp ecx, 102; jne Lrpe_4; mov edx, 12; jmp Lrpesc_byte
Lrpe_4: cmp ecx, 118; jne Lrpe_5; mov edx, 11; jmp Lrpesc_byte
Lrpe_5: cmp ecx, 120; jne Lrpe_6    # \xHH
    mov rax, r9; sub rax, r8; cmp rax, 2; jb Lrpesc_err
    movzx edi, byte ptr [r8]; call Lr_hex_val; test eax, eax; js Lrpesc_err
    shl eax, 4; mov r10d, eax
    mov r8, qword ptr [rbx + 10344]
    movzx edi, byte ptr [r8 + 1]; call Lr_hex_val; test eax, eax; js Lrpesc_err
    or eax, r10d; mov edx, eax
    add qword ptr [rbx + 10344], 2
    jmp Lrpesc_byte
Lrpe_6:
    # Reject unknown escaped ASCII letters [A-Za-z] and digits [0-9] (#185)
    lea eax, [rcx - 48]; cmp eax, 10; jb Lrpesc_err
    mov eax, ecx; or eax, 32; sub eax, 97; cmp eax, 26; jb Lrpesc_err
    mov edx, ecx
Lrpesc_byte:
    xor eax, eax; ret
Lrpesc_cls:
    mov eax, 1; mov edx, ecx; ret
Lrpesc_wb:
    mov eax, 2; mov edx, 8; ret
Lrpesc_nwb:
    mov eax, 3; xor edx, edx; ret
Lrpesc_bol:
    mov eax, 4; xor edx, edx; ret
Lrpesc_eol:
    mov eax, 5; xor edx, edx; ret
Lrpesc_err:
    mov eax, -1; xor edx, edx; ret

# Lr_set_class_bit(rdi=class_ptr, esi=byte, edx=icase)
Lr_set_class_bit:
    and esi, 255
    mov eax, esi; shr eax, 3
    mov ecx, esi; and ecx, 7
    mov r8d, 1; shl r8d, cl
    or byte ptr [rdi + rax], r8b
    test edx, edx; jz Lrscb_r
    mov eax, esi; or eax, 32; sub eax, 97
    cmp eax, 26; jae Lrscb_r
    xor esi, 32
    mov eax, esi; shr eax, 3
    mov ecx, esi; and ecx, 7
    mov r8d, 1; shl r8d, cl
    or byte ptr [rdi + rax], r8b
Lrscb_r:
    ret

# Lr_add_urange(edi=lo, esi=hi)
Lr_add_urange:
    mov rax, qword ptr [rbx + 10400]
    cmp rax, 64; jae Lrau_err
    mov dword ptr [rbx + 3200 + rax * 8], edi
    mov dword ptr [rbx + 3200 + rax * 8 + 4], esi
    inc rax; mov qword ptr [rbx + 10400], rax
    ret
Lrau_err:
    mov qword ptr [rbx + 10360], 1
    ret

# Lr_intern_class(rdi=tmp_bmp_ptr, esi=u_start, edx=u_count) -> eax=class_idx (-1 on err)
Lr_intern_class:
    mov r8, qword ptr [rbx + 10312] # nclasses
    test edx, edx; jnz Lric_new
    xor ecx, ecx
Lric_dup:
    cmp rcx, r8; jae Lric_new
    cmp word ptr [rbx + 3072 + rcx * 4 + 2], 0; jne Lric_nx
    mov rax, rcx; shl rax, 5; lea r9, [rbx + 2048 + rax]
    mov rax, qword ptr [r9];      cmp rax, qword ptr [rdi];      jne Lric_nx
    mov rax, qword ptr [r9 + 8];  cmp rax, qword ptr [rdi + 8];  jne Lric_nx
    mov rax, qword ptr [r9 + 16]; cmp rax, qword ptr [rdi + 16]; jne Lric_nx
    mov rax, qword ptr [r9 + 24]; cmp rax, qword ptr [rdi + 24]; jne Lric_nx
    mov eax, ecx; ret
Lric_nx:
    inc rcx; jmp Lric_dup
Lric_new:
    cmp r8, 32; jae Lric_err
    mov rax, r8; shl rax, 5; lea r9, [rbx + 2048 + rax]
    mov rax, qword ptr [rdi];      mov qword ptr [r9], rax
    mov rax, qword ptr [rdi + 8];  mov qword ptr [r9 + 8], rax
    mov rax, qword ptr [rdi + 16]; mov qword ptr [r9 + 16], rax
    mov rax, qword ptr [rdi + 24]; mov qword ptr [r9 + 24], rax
    mov word ptr [rbx + 3072 + r8 * 4], si
    mov word ptr [rbx + 3072 + r8 * 4 + 2], dx
    mov eax, r8d
    inc r8; mov qword ptr [rbx + 10312], r8
    ret
Lric_err:
    mov qword ptr [rbx + 10360], 1
    mov eax, -1; ret

# Lr_fill_predef_class(rdi=class_ptr, esi=letter 'd','D','w','W','s','S')
# Constant 32-byte bitmaps ORed in 2x128-bit SSE2 ops.
Lr_fill_predef_class:
    lea r8, [rip + Lr_predef_tbl]
    cmp esi, 100; je Lfpc_or         # 'd'
    cmp esi, 68;  je Lfpc_D          # 'D'
    cmp esi, 119; je Lfpc_w          # 'w'
    cmp esi, 87;  je Lfpc_W          # 'W'
    cmp esi, 115; je Lfpc_s          # 's'
    add r8, 160; jmp Lfpc_or         # 'S'
Lfpc_D:
    add r8, 32; jmp Lfpc_or
Lfpc_w:
    add r8, 64; jmp Lfpc_or
Lfpc_W:
    add r8, 96; jmp Lfpc_or
Lfpc_s:
    add r8, 128
Lfpc_or:
    movups xmm0, xmmword ptr [r8]
    movups xmm1, xmmword ptr [r8 + 16]
    movups xmm2, xmmword ptr [rdi]
    movups xmm3, xmmword ptr [rdi + 16]
    por xmm2, xmm0
    por xmm3, xmm1
    movups xmmword ptr [rdi], xmm2
    movups xmmword ptr [rdi + 16], xmm3
    ret
.p2align 4
Lr_predef_tbl:
    .quad 0x03FF000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
    .quad 0xFC00FFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF
    .quad 0x03FF000000000000, 0x07FFFFFE87FFFFFE, 0x0000000000000000, 0x0000000000000000
    .quad 0xFC00FFFFFFFFFFFF, 0xF800000178000001, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF
    .quad 0x0000000100003E00, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
    .quad 0xFFFFFFFEFFFFC1FF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF

# ============================================================================
# Compiler: Lr_emit, Lr_emit_utf8_tail, Lr_shift_states, Lr_clone_states, Lr_compile
# ============================================================================
# Lr_emit(edi=op, esi=arg1, edx=arg2, ecx=out1, r8d=out2) -> eax=state_idx
Lr_emit:
    mov rax, qword ptr [rbx + 10304]
    cmp rax, 255; jae Lrem_full
    lea r9, [rbx + rax * 8]
    mov byte ptr [r9 + 0], dil
    mov byte ptr [r9 + 1], sil
    mov byte ptr [r9 + 2], dl
    mov byte ptr [r9 + 3], 0
    mov word ptr [r9 + 4], cx
    mov word ptr [r9 + 6], r8w
    lea r10, [rax + 1]
    mov qword ptr [rbx + 10304], r10
    ret
Lrem_full:
    mov qword ptr [rbx + 10360], 1
    mov eax, -1
    ret

# Lr_emit_utf8_tail(): emits 3 chained OP_UCONT states
Lr_emit_utf8_tail:
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 10; xor esi, esi; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 10; xor esi, esi; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 10; xor esi, esi; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit
    ret

# Lr_shift_states(rdi=a0, rsi=a1)
Lr_shift_states:
    mov r8, qword ptr [rbx + 10304]
    cmp r8, 255; jae Lrsh_err
    mov r9, rsi
Lrsh_l:
    cmp r9, rdi; jbe Lrsh_done
    dec r9
    mov rax, qword ptr [rbx + r9 * 8]
    mov rcx, rax; shr rcx, 32; and ecx, 0xFFFF
    cmp rcx, rdi; jb Lrsh_o2
    cmp rcx, rsi; ja Lrsh_o2
    inc rcx
    mov r10, 0xFFFF00000000; not r10; and rax, r10
    shl rcx, 32; or rax, rcx
Lrsh_o2:
    mov rcx, rax; shr rcx, 48
    cmp rcx, rdi; jb Lrsh_st
    cmp rcx, rsi; ja Lrsh_st
    inc rcx
    mov r10, 0x0000FFFFFFFFFFFF; and rax, r10
    shl rcx, 48; or rax, rcx
Lrsh_st:
    mov qword ptr [rbx + r9 * 8 + 8], rax
    jmp Lrsh_l
Lrsh_done:
    inc r8
    mov qword ptr [rbx + 10304], r8
    ret
Lrsh_err:
    mov qword ptr [rbx + 10360], 1
    ret

# Lr_clone_states(rdi=a0, rsi=a1) -> rax=new_start
Lr_clone_states:
    mov r8, qword ptr [rbx + 10304]
    mov r9, rsi; sub r9, rdi
    lea r10, [r8 + r9]
    cmp r10, 255; jae Lrcl_err
    mov r11, r8; sub r11, rdi
    xor edx, edx
Lrcl_l:
    cmp rdx, r9; jae Lrcl_done
    lea rcx, [rdi + rdx]
    mov rax, qword ptr [rbx + rcx * 8]
    push r10
    mov rcx, rax; shr rcx, 32; and ecx, 0xFFFF
    cmp rcx, rdi; jb Lrcl_o2
    cmp rcx, rsi; ja Lrcl_o2
    add rcx, r11
    mov r10, 0xFFFF00000000; not r10; and rax, r10
    shl rcx, 32; or rax, rcx
Lrcl_o2:
    mov rcx, rax; shr rcx, 48
    cmp rcx, rdi; jb Lrcl_st
    cmp rcx, rsi; ja Lrcl_st
    add rcx, r11
    mov r10, 0x0000FFFFFFFFFFFF; and rax, r10
    shl rcx, 48; or rax, rcx
Lrcl_st:
    pop r10
    lea rcx, [r8 + rdx]
    mov qword ptr [rbx + rcx * 8], rax
    inc rdx
    jmp Lrcl_l
Lrcl_done:
    mov qword ptr [rbx + 10304], r10
    mov rax, r8
    ret
Lrcl_err:
    mov qword ptr [rbx + 10360], 1
    mov rax, r8
    ret

Lr_compile:
    mov r8, qword ptr [rbx + 10344]
    mov r9, qword ptr [rbx + 10352]
    mov rax, r9; sub rax, r8
    cmp rax, 3; jb Lrc_go
    cmp byte ptr [r8], 40; jne Lrc_go
    cmp byte ptr [r8 + 1], 63; jne Lrc_go
    lea r10, [r8 + 2]
    xor r11d, r11d
Lrc_fl:
    cmp r10, r9; jae Lrc_go
    movzx eax, byte ptr [r10]
    cmp al, 41; je Lrc_fl_ok
    cmp al, 105; je Lrc_fi
    cmp al, 109; je Lrc_fm
    cmp al, 115; je Lrc_fs
    jmp Lrc_go
Lrc_fi: or r11, 1; inc r10; jmp Lrc_fl
Lrc_fm: or r11, 2; inc r10; jmp Lrc_fl
Lrc_fs: or r11, 4; inc r10; jmp Lrc_fl
Lrc_fl_ok:
    mov qword ptr [rbx + 10320], r11
    inc r10
    mov qword ptr [rbx + 10344], r10
Lrc_go:
    call Lr_parse_expr
    cmp qword ptr [rbx + 10360], 0; jne Lrc_ret
    mov r8, qword ptr [rbx + 10344]
    cmp r8, qword ptr [rbx + 10352]; jne Lrc_err
    xor edi, edi; xor esi, esi; xor edx, edx
    mov ecx, 0xFFFF; mov r8d, 0xFFFF
    call Lr_emit
    ret
Lrc_err:
    mov qword ptr [rbx + 10360], 1
Lrc_ret:
    ret

# Lr_parse_expr(): branch ('|' branch)*
# Chains open end-of-branch OP_JMP states through out1 (unlimited branches, 0 stack array, #190).
Lr_parse_expr:
    push r12; push r13; push r14
    mov r12, qword ptr [rbx + 10304] # b0
    call Lr_parse_branch
    cmp qword ptr [rbx + 10360], 0; jne Lrpe_ret
    mov r8, qword ptr [rbx + 10344]
    cmp r8, qword ptr [rbx + 10352]; jae Lrpe_ret
    cmp byte ptr [r8], 124; jne Lrpe_ret
    # Alternation: set has_alt (bit 4) so NFA uses leftmost-first Pike VM (#188)
    or qword ptr [rbx + 10320], 16
    mov r13d, 0xFFFF                # jmp_head = sentinel
Lrpe_alt:
    mov rdi, r12
    mov rsi, qword ptr [rbx + 10304]
    call Lr_shift_states
    cmp qword ptr [rbx + 10360], 0; jne Lrpe_ret
    mov edi, 5; xor esi, esi; xor edx, edx; mov ecx, r13d; mov r8d, 0xFFFF
    call Lr_emit
    cmp qword ptr [rbx + 10360], 0; jne Lrpe_ret
    mov r13, rax                    # jmp_head = new OP_JMP index
    mov r14, qword ptr [rbx + 10304]
    lea r10, [rbx + r12 * 8]
    mov byte ptr [r10 + 0], 4       # OP_SPLIT
    mov byte ptr [r10 + 1], 0
    mov byte ptr [r10 + 2], 0
    mov byte ptr [r10 + 3], 0
    lea eax, [r12 + 1]
    mov word ptr [r10 + 4], ax
    mov word ptr [r10 + 6], r14w
    inc qword ptr [rbx + 10344]
    mov r12, r14
    call Lr_parse_branch
    cmp qword ptr [rbx + 10360], 0; jne Lrpe_ret
    mov r8, qword ptr [rbx + 10344]
    cmp r8, qword ptr [rbx + 10352]; jae Lrpe_patch
    cmp byte ptr [r8], 124; je Lrpe_alt
Lrpe_patch:
    mov rax, qword ptr [rbx + 10304]
Lrpe_pl:
    cmp r13d, 0xFFFF; je Lrpe_ret
    movzx edx, word ptr [rbx + r13 * 8 + 4]
    mov word ptr [rbx + r13 * 8 + 4], ax
    mov r13d, edx
    jmp Lrpe_pl
Lrpe_ret:
    pop r14; pop r13; pop r12
    ret

Lr_parse_branch:
Lrpb_l:
    cmp qword ptr [rbx + 10360], 0; jne Lrpb_r
    mov r8, qword ptr [rbx + 10344]
    cmp r8, qword ptr [rbx + 10352]; jae Lrpb_r
    movzx eax, byte ptr [r8]
    cmp al, 124; je Lrpb_r
    cmp al, 41; je Lrpb_r
    call Lr_parse_piece
    jmp Lrpb_l
Lrpb_r:
    ret

# Lr_parse_brace(): parses {n}, {n,}, or {n,m} when [pat_cur] == '{'.
# Output: eax=0 (not brace; pat_cur unchanged), 1 (valid; rdx=min_n, rcx=max_m or -1), -1 (error; comp_err=1).
Lr_parse_brace:
    mov r8, qword ptr [rbx + 10344]
    mov r9, qword ptr [rbx + 10352]
    lea r10, [r8 + 1]
    xor r11d, r11d                  # min_n
    xor ecx, ecx                    # has_d1
Lrbr_n1:
    cmp r10, r9; jae Lrbr_none
    movzx eax, byte ptr [r10]
    lea edx, [rax - 48]; cmp edx, 10; jae Lrbr_c1
    imul r11, r11, 10; add r11, rdx; mov ecx, 1; inc r10
    cmp r11, 250; ja Lrbr_err
    jmp Lrbr_n1
Lrbr_c1:
    test ecx, ecx; jz Lrbr_none
    mov r8, r11                     # max_m = min_n
    cmp al, 125; je Lrbr_ok
    cmp al, 44; jne Lrbr_none
    inc r10
    cmp r10, r9; jae Lrbr_none
    movzx eax, byte ptr [r10]
    cmp al, 125; je Lrbr_unb
    xor r8d, r8d; xor ecx, ecx
Lrbr_n2:
    cmp r10, r9; jae Lrbr_none
    movzx eax, byte ptr [r10]
    lea edx, [rax - 48]; cmp edx, 10; jae Lrbr_c2
    imul r8, r8, 10; add r8, rdx; mov ecx, 1; inc r10
    cmp r8, 250; ja Lrbr_err
    jmp Lrbr_n2
Lrbr_c2:
    test ecx, ecx; jz Lrbr_none
    cmp al, 125; jne Lrbr_none
    cmp r8, r11; jb Lrbr_err
    jmp Lrbr_ok
Lrbr_unb:
    mov r8, -1
Lrbr_ok:
    inc r10; mov qword ptr [rbx + 10344], r10
    mov eax, 1; mov rdx, r11; mov rcx, r8; ret
Lrbr_none:
    xor eax, eax; ret
Lrbr_err:
    mov qword ptr [rbx + 10360], 1
    mov eax, -1; ret

# Lr_chk_lazy(): consumes '?' if present, sets flags bit 3; modifies only rax and r8.
Lr_chk_lazy:
    mov r8, qword ptr [rbx + 10344]
    cmp r8, qword ptr [rbx + 10352]; jae Lrclz_0
    cmp byte ptr [r8], 63; jne Lrclz_0
    inc qword ptr [rbx + 10344]
    or qword ptr [rbx + 10320], 8
    mov eax, 1; ret
Lrclz_0:
    xor eax, eax; ret

# Lr_chk_second_quant(): rejects a second quantifier directly after one (#185)
Lr_chk_second_quant:
    mov r8, qword ptr [rbx + 10344]
    cmp r8, qword ptr [rbx + 10352]; jae Lrcsq_r
    movzx eax, byte ptr [r8]
    cmp al, 42; je Lrcsq_e
    cmp al, 43; je Lrcsq_e
    cmp al, 63; je Lrcsq_e
    cmp al, 123; jne Lrcsq_r
    call Lr_parse_brace
    test eax, eax; jz Lrcsq_r
Lrcsq_e:
    mov qword ptr [rbx + 10360], 1
Lrcsq_r:
    ret

Lr_parse_piece:
    push r12; push r13; push r14; push r15
    mov r12, qword ptr [rbx + 10304] # a0
    call Lr_parse_atom
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    mov r13, qword ptr [rbx + 10304] # a1
    mov r8, qword ptr [rbx + 10344]
    cmp r8, qword ptr [rbx + 10352]; jae Lrpp_ret
    movzx eax, byte ptr [r8]
    cmp al, 42; je Lrpp_star
    cmp al, 43; je Lrpp_plus
    cmp al, 63; je Lrpp_quest
    cmp al, 123; je Lrpp_brace
    jmp Lrpp_ret

Lrpp_empty_q:
    # Empty atom followed by quantifier (#378): consume optional '?' and reject second quantifier
    mov r8, qword ptr [rbx + 10344]
    cmp r8, qword ptr [rbx + 10352]; jae Lrpp_ret
    cmp byte ptr [r8], 63; jne Lrpp_eq2
    inc qword ptr [rbx + 10344]
Lrpp_eq2:
    call Lr_chk_second_quant
    jmp Lrpp_ret

Lrpp_star:
    inc qword ptr [rbx + 10344]
    cmp r12, r13; je Lrpp_empty_q
    call Lr_chk_lazy; mov r14d, eax
    call Lr_chk_second_quant
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    mov rdi, r12; mov rsi, r13; call Lr_shift_states
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    mov edi, 5; xor esi, esi; xor edx, edx; mov ecx, r12d; mov r8d, 0xFFFF
    call Lr_emit
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    mov rax, qword ptr [rbx + 10304]
    lea r10, [rbx + r12 * 8]
    mov byte ptr [r10 + 0], 4
    mov byte ptr [r10 + 1], 0
    mov byte ptr [r10 + 2], 0
    mov byte ptr [r10 + 3], 0
    lea ecx, [r12 + 1]
    test r14d, r14d; jnz Lrpp_slz
    mov word ptr [r10 + 4], cx; mov word ptr [r10 + 6], ax; jmp Lrpp_ret
Lrpp_slz:
    mov word ptr [r10 + 4], ax; mov word ptr [r10 + 6], cx; jmp Lrpp_ret

Lrpp_plus:
    inc qword ptr [rbx + 10344]
    cmp r12, r13; je Lrpp_empty_q
    call Lr_chk_lazy; mov r14d, eax
    call Lr_chk_second_quant
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    mov edi, 4; xor esi, esi; xor edx, edx
    lea r10d, [r13 + 1]
    test r14d, r14d; jnz Lrpp_plz
    mov ecx, r12d; mov r8d, r10d; call Lr_emit; jmp Lrpp_ret
Lrpp_plz:
    mov ecx, r10d; mov r8d, r12d; call Lr_emit; jmp Lrpp_ret

Lrpp_quest:
    inc qword ptr [rbx + 10344]
    cmp r12, r13; je Lrpp_empty_q
    call Lr_chk_lazy; mov r14d, eax
    call Lr_chk_second_quant
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    mov rdi, r12; mov rsi, r13; call Lr_shift_states
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    mov rax, qword ptr [rbx + 10304]
    lea r10, [rbx + r12 * 8]
    mov byte ptr [r10 + 0], 4
    mov byte ptr [r10 + 1], 0
    mov byte ptr [r10 + 2], 0
    mov byte ptr [r10 + 3], 0
    lea ecx, [r12 + 1]
    test r14d, r14d; jnz Lrpp_qlz
    mov word ptr [r10 + 4], cx; mov word ptr [r10 + 6], ax; jmp Lrpp_ret
Lrpp_qlz:
    mov word ptr [r10 + 4], ax; mov word ptr [r10 + 6], cx; jmp Lrpp_ret

Lrpp_brace:
    call Lr_parse_brace
    cmp eax, 1; jne Lrpp_ret
    cmp r12, r13; je Lrpp_empty_q
    mov r11, rdx                    # min_n
    mov r15, rcx                    # max_m (-1 = unbounded)
    call Lr_chk_lazy; mov r14d, eax # Lr_chk_lazy preserves r11 and r15 (#481)
    push r11
    call Lr_chk_second_quant
    pop r11
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    test r11, r11; jnz Lrpb_mpos
    test r15, r15; jz Lrpb_z0
    cmp r15, -1; je Lrpb_zstar
    # {0, m}: make [r12..r13) optional first, then (m-1) optional clones
    mov rdi, r12; mov rsi, r13; call Lr_shift_states
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    mov rax, qword ptr [rbx + 10304]
    lea r10, [rbx + r12 * 8]
    mov byte ptr [r10 + 0], 4; mov byte ptr [r10 + 1], 0; mov byte ptr [r10 + 2], 0; mov byte ptr [r10 + 3], 0
    lea ecx, [r12 + 1]
    test r14d, r14d; jnz Lrpb_z0l
    mov word ptr [r10 + 4], cx; mov word ptr [r10 + 6], ax; jmp Lrpb_z0n
Lrpb_z0l:
    mov word ptr [r10 + 4], ax; mov word ptr [r10 + 6], cx
Lrpb_z0n:
    inc r12; inc r13
    lea r11, [r15 - 1]
    jmp Lrpb_opt_l
Lrpb_z0:
    mov qword ptr [rbx + 10304], r12; jmp Lrpp_ret
Lrpb_zstar:
    mov rdi, r12; mov rsi, r13; call Lr_shift_states
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    mov edi, 5; xor esi, esi; xor edx, edx; mov ecx, r12d; mov r8d, 0xFFFF; call Lr_emit
    cmp qword ptr [rbx + 10360], 0; jne Lrpp_ret
    mov rax, qword ptr [rbx + 10304]
    lea r10, [rbx + r12 * 8]
    mov byte ptr [r10 + 0], 4; mov byte ptr [r10 + 1], 0; mov byte ptr [r10 + 2], 0; mov byte ptr [r10 + 3], 0
    lea ecx, [r12 + 1]
    test r14d, r14d; jnz Lrpb_zsl
    mov word ptr [r10 + 4], cx; mov word ptr [r10 + 6], ax; jmp Lrpp_ret
Lrpb_zsl:
    mov word ptr [r10 + 4], ax; mov word ptr [r10 + 6], cx; jmp Lrpp_ret

Lrpb_mpos:
    push r11
    lea rcx, [r11 - 1]
    mov rax, r12
Lrpb_reql:
    test rcx, rcx; jz Lrpb_reqd
    push rcx
    mov rdi, r12; mov rsi, r13; call Lr_clone_states
    pop rcx
    cmp qword ptr [rbx + 10360], 0; jne Lrpb_popr
    dec rcx; jmp Lrpb_reql
Lrpb_reqd:
    pop r11
    cmp r15, -1; je Lrpb_unbt
    mov rcx, r15; sub rcx, r11
    mov r11, rcx
Lrpb_opt_l:
    test r11, r11; jz Lrpp_ret
    push r11
    mov edi, 4; xor esi, esi; xor edx, edx; mov ecx, 0xFFFF; mov r8d, 0xFFFF
    call Lr_emit
    mov r9, rax
    cmp qword ptr [rbx + 10360], 0; jne Lrpb_popr
    push r9
    mov rdi, r12; mov rsi, r13; call Lr_clone_states
    pop r9
    cmp qword ptr [rbx + 10360], 0; jne Lrpb_popr
    mov rcx, qword ptr [rbx + 10304]
    lea r10, [rbx + r9 * 8]
    test r14d, r14d; jnz Lrpb_oll
    mov word ptr [r10 + 4], ax; mov word ptr [r10 + 6], cx; jmp Lrpb_oln
Lrpb_oll:
    mov word ptr [r10 + 4], cx; mov word ptr [r10 + 6], ax
Lrpb_oln:
    pop r11; dec r11; jmp Lrpb_opt_l

Lrpb_unbt:
    mov r9, qword ptr [rbx + 10304]
    lea r10d, [r9 + 1]
    mov edi, 4; xor esi, esi; xor edx, edx
    test r14d, r14d; jnz Lrpb_utl
    mov ecx, eax; mov r8d, r10d; call Lr_emit; jmp Lrpp_ret
Lrpb_utl:
    mov ecx, r10d; mov r8d, eax; call Lr_emit; jmp Lrpp_ret

Lrpb_popr:
    pop r11
Lrpp_ret:
    pop r15; pop r14; pop r13; pop r12
    ret

Lr_parse_atom:
    push r12; push r13; push r14; push r15
    mov r8, qword ptr [rbx + 10344]
    mov r9, qword ptr [rbx + 10352]
    cmp r8, r9; jae Lrpa_err
    movzx r12d, byte ptr [r8]
    inc r8; mov qword ptr [rbx + 10344], r8

    cmp r12d, 40; je Lrpa_grp
    cmp r12d, 91; je Lrpa_cls
    cmp r12d, 46; je Lrpa_any
    cmp r12d, 94; je Lrpa_bol
    cmp r12d, 36; je Lrpa_eol
    cmp r12d, 92; je Lrpa_esc
    cmp r12d, 42; je Lrpa_err
    cmp r12d, 43; je Lrpa_err
    cmp r12d, 63; je Lrpa_err

    # UTF-8 multi-byte literal atom (#189)
    cmp r12d, 0xC2; jb Lrpa_char
    lea rdi, [r8 - 1]; mov rsi, r9
    call Lr_decode_utf8             # edx = ulen
    cmp edx, 2; jb Lrpa_char
    mov r13, qword ptr [rbx + 10344]; dec r13 # start ptr
    mov r14d, edx                             # ulen
    lea r8, [r13 + r14]; mov qword ptr [rbx + 10344], r8
    xor r15d, r15d
Lrpa_u8l:
    cmp r15, r14; jae Lrpa_ret
    movzx esi, byte ptr [r13 + r15]
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 1; xor edx, edx; mov r8d, 0xFFFF
    call Lr_emit
    cmp qword ptr [rbx + 10360], 0; jne Lrpa_ret
    inc r15; jmp Lrpa_u8l

Lrpa_char:
    mov edx, dword ptr [rbx + 10320]; and edx, 1
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 1; mov esi, r12d; mov r8d, 0xFFFF
    call Lr_emit; jmp Lrpa_ret

Lrpa_any:
    # OP_ANY + 3 OP_UCONT states for full UTF-8 codepoint matching (#189)
    mov esi, dword ptr [rbx + 10320]; shr esi, 2; and esi, 1
    mov eax, dword ptr [rbx + 10304]
    lea ecx, [rax + 4]              # out1 = after ucont chain
    lea r8d, [rax + 1]              # out2 = ucont3
    mov edi, 2; xor edx, edx
    call Lr_emit
    cmp qword ptr [rbx + 10360], 0; jne Lrpa_ret
    call Lr_emit_utf8_tail
    jmp Lrpa_ret

Lrpa_bol:
    mov esi, dword ptr [rbx + 10320]; shr esi, 1; and esi, 1
Lrpa_bol_arg:
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 6; xor edx, edx; mov r8d, 0xFFFF
    call Lr_emit; jmp Lrpa_ret

Lrpa_eol:
    mov esi, dword ptr [rbx + 10320]; shr esi, 1; and esi, 1
Lrpa_eol_arg:
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 7; xor edx, edx; mov r8d, 0xFFFF
    call Lr_emit; jmp Lrpa_ret

Lrpa_grp:
    cmp r8, r9; jae Lrpa_err
    mov rax, r9; sub rax, r8; cmp rax, 2; jb Lrpa_gin
    cmp byte ptr [r8], 63; jne Lrpa_gin
    cmp byte ptr [r8 + 1], 58; jne Lrpa_gin
    add r8, 2; mov qword ptr [rbx + 10344], r8
Lrpa_gin:
    call Lr_parse_expr
    cmp qword ptr [rbx + 10360], 0; jne Lrpa_ret
    mov r8, qword ptr [rbx + 10344]
    cmp r8, qword ptr [rbx + 10352]; jae Lrpa_err
    cmp byte ptr [r8], 41; jne Lrpa_err
    inc qword ptr [rbx + 10344]
    jmp Lrpa_ret

Lrpa_esc:
    call Lr_parse_esc
    test eax, eax; js Lrpa_err
    jz Lrpa_esc_b
    cmp eax, 1; je Lrpa_pcls
    cmp eax, 2; je Lrpa_wb
    cmp eax, 3; je Lrpa_nwb
    cmp eax, 4; je Lrpa_esc_A
    # kind 5: \z (OP_EOL multiline=0)
    xor esi, esi; jmp Lrpa_eol_arg
Lrpa_esc_A:
    xor esi, esi; jmp Lrpa_bol_arg
Lrpa_esc_b:
    mov r12d, edx; jmp Lrpa_char

Lrpa_wb:
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 8; xor esi, esi; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit; jmp Lrpa_ret
Lrpa_nwb:
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 9; xor esi, esi; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit; jmp Lrpa_ret

Lrpa_pcls:
    mov r12d, edx                   # letter ('d','D','w','W','s','S')
    sub rsp, 32
    xor eax, eax
    mov qword ptr [rsp], rax; mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], rax; mov qword ptr [rsp + 24], rax
    mov rdi, rsp; mov esi, r12d; call Lr_fill_predef_class
    mov rdi, rsp; xor esi, esi; xor edx, edx; call Lr_intern_class
    add rsp, 32
    test eax, eax; js Lrpa_ret
    mov r13d, eax                   # class_idx
    cmp r12d, 97; jb Lrpa_pcls_u8
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 3; mov esi, r13d; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit; jmp Lrpa_ret
Lrpa_pcls_u8:
    mov eax, dword ptr [rbx + 10304]
    lea ecx, [rax + 4]; lea r8d, [rax + 1]
    mov edi, 3; mov esi, r13d; mov edx, 3; call Lr_emit
    cmp qword ptr [rbx + 10360], 0; jne Lrpa_ret
    call Lr_emit_utf8_tail
    jmp Lrpa_ret

Lrpa_cls:
    # Build 32B bitmap on stack [rsp..rsp+31]; r12=u_start, r13=negate, r14d=cp1, r15d=is_raw1
    sub rsp, 32
    xor eax, eax
    mov qword ptr [rsp], rax; mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], rax; mov qword ptr [rsp + 24], rax
    mov r12, qword ptr [rbx + 10400] # u_start
    xor r13d, r13d                   # negate = 0
    mov r8, qword ptr [rbx + 10344]
    mov r9, qword ptr [rbx + 10352]
    cmp r8, r9; jae Lrpa_cl_err
    cmp byte ptr [r8], 94; jne Lrpa_clf
    mov r13d, 1; inc r8; mov qword ptr [rbx + 10344], r8
Lrpa_clf:
    # First ']' is a literal item that can start a range (e.g. []-a], #187)
    cmp r8, r9; jae Lrpa_cl_err
    cmp byte ptr [r8], 93; jne Lrpa_cll
    inc r8; mov qword ptr [rbx + 10344], r8
    mov r14d, 93; xor r15d, r15d
    jmp Lrpa_clc1

Lrpa_cll:
    cmp qword ptr [rbx + 10360], 0; jne Lrpa_cl_err
    mov r8, qword ptr [rbx + 10344]
    mov r9, qword ptr [rbx + 10352]
    cmp r8, r9; jae Lrpa_cl_err
    movzx r14d, byte ptr [r8]
    inc r8; mov qword ptr [rbx + 10344], r8
    cmp r14d, 93; je Lrpa_cle
    cmp r14d, 92; jne Lrpa_cl_lit
    call Lr_parse_esc
    test eax, eax; jz Lrpa_cl_eb
    cmp eax, 2; je Lrpa_cl_eb       # \b -> 8 inside [...]
    cmp eax, 1; jne Lrpa_cl_err     # predefined class only
    mov r14d, edx
    mov rdi, rsp; mov esi, r14d; call Lr_fill_predef_class
    cmp r14d, 97; jae Lrpa_cll
    mov edi, 0x80; mov esi, 0x10FFFF; call Lr_add_urange
    jmp Lrpa_cll
Lrpa_cl_eb:
    mov r14d, edx; mov r15d, 1; jmp Lrpa_clc1
Lrpa_cl_lit:
    cmp r14d, 0x80; jb Lrpa_cl_asc
    lea rdi, [r8 - 1]; mov rsi, r9; call Lr_decode_utf8
    cmp edx, 2; jb Lrpa_cl_raw
    dec edx; add qword ptr [rbx + 10344], rdx
    mov r14d, eax; xor r15d, r15d; jmp Lrpa_clc1
Lrpa_cl_raw:
    mov r15d, 1; jmp Lrpa_clc1
Lrpa_cl_asc:
    xor r15d, r15d

Lrpa_clc1:
    mov r8, qword ptr [rbx + 10344]
    mov r9, qword ptr [rbx + 10352]
    mov rax, r9; sub rax, r8; cmp rax, 2; jb Lrpa_cl1
    cmp byte ptr [r8], 45; jne Lrpa_cl1
    movzx r10d, byte ptr [r8 + 1]
    cmp r10d, 93; je Lrpa_cl1
    add r8, 2; mov qword ptr [rbx + 10344], r8
    cmp r10d, 92; jne Lrpa_clr2_lit
    call Lr_parse_esc
    test eax, eax; jz Lrpa_clr2_eb
    cmp eax, 2; je Lrpa_clr2_eb
    jmp Lrpa_cl_err                 # reject \d etc. at range end (#187)
Lrpa_clr2_eb:
    mov r10d, edx; mov r11d, 1; jmp Lrpa_clr
Lrpa_clr2_lit:
    cmp r10d, 0x80; jb Lrpa_clr2_asc
    lea rdi, [r8 - 1]; mov rsi, r9; call Lr_decode_utf8
    cmp edx, 2; jb Lrpa_clr2_raw
    dec edx; add qword ptr [rbx + 10344], rdx
    mov r10d, eax; xor r11d, r11d; jmp Lrpa_clr
Lrpa_clr2_raw:
    mov r11d, 1; jmp Lrpa_clr
Lrpa_clr2_asc:
    xor r11d, r11d

Lrpa_clr:
    cmp r14d, r10d; ja Lrpa_cl_err
    mov eax, r15d; or eax, r11d
    jz Lrpa_cl_urng
    cmp r10d, 255; ja Lrpa_cl_urng
    mov esi, r14d
Lrpa_cl_rbl:
    push rsi; push r10
    mov rdi, rsp; add rdi, 16
    mov edx, dword ptr [rbx + 10320]; and edx, 1
    call Lr_set_class_bit
    pop r10; pop rsi
    cmp esi, r10d; je Lrpa_cll
    inc esi; jmp Lrpa_cl_rbl
Lrpa_cl_urng:
    cmp r14d, 128; jae Lrpa_cl_uonly
    mov r11d, r10d; cmp r11d, 127; jbe Lrpa_cl_ra1
    mov r11d, 127
Lrpa_cl_ra1:
    mov esi, r14d
Lrpa_cl_ral:
    push rsi; push r10; push r11
    lea rdi, [rsp + 24]
    mov edx, dword ptr [rbx + 10320]; and edx, 1
    call Lr_set_class_bit
    pop r11; pop r10; pop rsi
    cmp esi, r11d; je Lrpa_cl_ra2
    inc esi; jmp Lrpa_cl_ral
Lrpa_cl_ra2:
    cmp r10d, 128; jb Lrpa_cll
    mov edi, 128; mov esi, r10d; call Lr_add_urange
    jmp Lrpa_cll
Lrpa_cl_uonly:
    mov edi, r14d; mov esi, r10d; call Lr_add_urange
    jmp Lrpa_cll

Lrpa_cl1:
    test r15d, r15d; jnz Lrpa_cl1_bmp
    cmp r14d, 128; jae Lrpa_cl1_u8
Lrpa_cl1_bmp:
    mov rdi, rsp; mov esi, r14d
    mov edx, dword ptr [rbx + 10320]; and edx, 1
    call Lr_set_class_bit
    jmp Lrpa_cll
Lrpa_cl1_u8:
    mov edi, r14d; mov esi, r14d; call Lr_add_urange
    jmp Lrpa_cll

Lrpa_cle:
    test r13d, r13d; jz Lrpa_cl_int
    not qword ptr [rsp]; not qword ptr [rsp + 8]
    not qword ptr [rsp + 16]; not qword ptr [rsp + 24]
Lrpa_cl_int:
    mov r14, qword ptr [rbx + 10400]; sub r14, r12 # u_count
    mov rdi, rsp; mov esi, r12d; mov edx, r14d; call Lr_intern_class
    add rsp, 32
    test eax, eax; js Lrpa_ret
    mov r12d, eax                   # ci
    test r13d, r13d; jnz Lrpa_cl_neg
    test r14, r14; jnz Lrpa_cl_posu
    mov ecx, dword ptr [rbx + 10304]; inc ecx
    mov edi, 3; mov esi, r12d; xor edx, edx; mov r8d, 0xFFFF; call Lr_emit; jmp Lrpa_ret
Lrpa_cl_neg:
    mov edx, 3; jmp Lrpa_cl_eu8
Lrpa_cl_posu:
    mov edx, 1
Lrpa_cl_eu8:
    mov eax, dword ptr [rbx + 10304]
    lea ecx, [rax + 4]; lea r8d, [rax + 1]
    mov edi, 3; mov esi, r12d; call Lr_emit
    cmp qword ptr [rbx + 10360], 0; jne Lrpa_ret
    call Lr_emit_utf8_tail
    jmp Lrpa_ret

Lrpa_cl_err:
    add rsp, 32
Lrpa_err:
    mov qword ptr [rbx + 10360], 1
Lrpa_ret:
    pop r15; pop r14; pop r13; pop r12
    ret

# ============================================================================
# Multi-Tier SSE2 SIMD Prefilter Analyzer (Lr_analyze_pf)
# Tiers: 1=pure_lit, 2=pure_alt_lit, 3=lit_prefix, 4=multi_first,
#        5=anchored, 6=range_first, 8=class_first, 0=general
# ============================================================================
Lr_analyze_pf:
    push r12; push r13; push r14; push r15
    mov r12, qword ptr [rbx + 10248]
    mov r13, r12; add r13, qword ptr [rbx + 10288]
    # Skip leading (?ims)
    mov rax, r13; sub rax, r12; cmp rax, 3; jb Lra_cw
    cmp byte ptr [r12], 40; jne Lra_cw
    cmp byte ptr [r12 + 1], 63; jne Lra_cw
    lea r8, [r12 + 2]
Lra_fl:
    cmp r8, r13; jae Lra_cw
    movzx eax, byte ptr [r8]
    cmp al, 41; je Lra_fok
    cmp al, 105; je Lra_fnx
    cmp al, 109; je Lra_fnx
    cmp al, 115; je Lra_fnx
    jmp Lra_cw
Lra_fnx: inc r8; jmp Lra_fl
Lra_fok: lea r12, [r8 + 1]

Lra_cw:
    mov rax, r13; sub rax, r12; cmp rax, 3; jb Lra_ps
    cmp byte ptr [r12], 40; jne Lra_ps
    cmp byte ptr [r13 - 1], 41; jne Lra_ps
    lea r8, [r12 + 1]
    cmp byte ptr [r8], 63; jne Lra_cw2
    cmp byte ptr [r8 + 1], 58; jne Lra_ps
    add r8, 2
Lra_cw2:
    mov r12, r8; dec r13

Lra_ps:
    cmp r12, r13; jae Lra_cnfa
    xor r14d, r14d                  # k = 0
    lea r15, [rbx + 3712]           # dst = lit_buf[0]
    xor ecx, ecx                    # cur_len = 0
Lra_pl:
    cmp r12, r13; jae Lra_pe
    movzx eax, byte ptr [r12]; inc r12
    cmp al, 124; je Lra_pbar
    cmp al, 94;  je Lra_cnfa
    cmp al, 36;  je Lra_cnfa
    cmp al, 46;  je Lra_cnfa
    cmp al, 42;  je Lra_cnfa
    cmp al, 43;  je Lra_cnfa
    cmp al, 63;  je Lra_cnfa
    cmp al, 40;  je Lra_cnfa
    cmp al, 41;  je Lra_cnfa
    cmp al, 91;  je Lra_cnfa
    cmp al, 93;  je Lra_cnfa
    cmp al, 123; je Lra_cnfa
    cmp al, 125; je Lra_cnfa
    cmp al, 92;  jne Lra_pput
    # Unified escape decoder (#187)
    mov qword ptr [rbx + 10344], r12
    mov qword ptr [rbx + 10352], r13
    push rcx
    call Lr_parse_esc
    pop rcx
    test eax, eax; jnz Lra_cnfa
    mov r12, qword ptr [rbx + 10344]
    mov eax, edx
Lra_pput:
    cmp rcx, 64; jae Lra_cnfa
    mov byte ptr [r15 + rcx], al
    inc rcx; jmp Lra_pl
Lra_pbar:
    test rcx, rcx; jz Lra_cnfa
    mov qword ptr [rbx + 3968 + r14 * 8], rcx
    inc r14; cmp r14, 4; jae Lra_cnfa
    mov rax, r14; shl rax, 6; lea r15, [rbx + 3712 + rax]
    xor ecx, ecx; jmp Lra_pl
Lra_pe:
    test rcx, rcx; jz Lra_cnfa
    mov qword ptr [rbx + 3968 + r14 * 8], rcx
    inc r14
    mov qword ptr [rbx + 10336], r14
    cmp r14, 1; jne Lra_salt
    mov qword ptr [rbx + 10328], 1; jmp Lra_ret
Lra_salt:
    mov qword ptr [rbx + 10328], 2; jmp Lra_ret

Lra_cnfa:
    movzx eax, byte ptr [rbx + 0]
    cmp al, 6; jne Lra_cpref
    cmp byte ptr [rbx + 1], 0; jne Lra_cpref
    mov qword ptr [rbx + 10328], 5; jmp Lra_ret

Lra_cpref:
    # Skip leading OP_WB / OP_NWB so \bneedle\b gets Tier 3 PF_LIT_PREFIX (#374)
    xor r8d, r8d                    # s = 0
    xor edx, edx                    # skip guard
Lra_prsk:
    cmp edx, 8; jae Lra_ceps
    movzx eax, byte ptr [rbx + r8 * 8]
    cmp al, 8; je Lra_prsk1
    cmp al, 9; jne Lra_pri
Lra_prsk1:
    movzx r8d, word ptr [rbx + r8 * 8 + 4]
    inc edx; jmp Lra_prsk
Lra_pri:
    xor ecx, ecx                    # len = 0
    lea r15, [rbx + 3712]
Lra_prl:
    cmp byte ptr [rbx + r8 * 8], 1; jne Lra_prd
    mov al, byte ptr [rbx + r8 * 8 + 1]
    mov byte ptr [r15 + rcx], al
    inc rcx; cmp rcx, 32; jae Lra_prd
    movzx r8d, word ptr [rbx + r8 * 8 + 4]
    jmp Lra_prl
Lra_prd:
    test rcx, rcx; jz Lra_ceps
    mov qword ptr [rbx + 3968], rcx
    mov qword ptr [rbx + 10328], 3; jmp Lra_ret

Lra_ceps:
    # 256-bit epsilon closure over SPLIT/JMP/WB/NWB on stack [rsp..rsp+31] (#374, #190)
    sub rsp, 32
    xor eax, eax
    mov qword ptr [rsp], 1; mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], rax; mov qword ptr [rsp + 24], rax
Lra_ecl:
    xor r14d, r14d                  # changed = 0
    xor r8d, r8d
    mov r9, qword ptr [rbx + 10304]
Lra_ecs:
    cmp r8, r9; jae Lra_ecn
    bt qword ptr [rsp], r8; jnc Lra_eci
    movzx eax, byte ptr [rbx + r8 * 8]
    cmp al, 5; je Lra_ecj
    cmp al, 8; je Lra_ecj           # OP_WB (#374)
    cmp al, 9; je Lra_ecj           # OP_NWB (#374)
    cmp al, 4; jne Lra_eci
    movzx ecx, word ptr [rbx + r8 * 8 + 6]
    bts qword ptr [rsp], rcx; jc Lra_ecj
    mov r14d, 1
Lra_ecj:
    movzx ecx, word ptr [rbx + r8 * 8 + 4]
    bts qword ptr [rsp], rcx; jc Lra_eci
    mov r14d, 1
Lra_eci:
    inc r8; jmp Lra_ecs
Lra_ecn:
    test r14d, r14d; jnz Lra_ecl

    xor r8d, r8d
    mov r9, qword ptr [rbx + 10304]
    xor r10d, r10d                  # char_cnt
    xor r11d, r11d                  # class_cnt
    mov r14, -1                     # class_idx
    lea r15, [rbx + 4000]           # pf_bytes
Lra_ins:
    cmp r8, r9; jae Lra_insd
    bt qword ptr [rsp], r8; jnc Lra_innx
    movzx eax, byte ptr [rbx + r8 * 8]
    cmp al, 4; je Lra_innx
    cmp al, 5; je Lra_innx
    cmp al, 8; je Lra_innx
    cmp al, 9; je Lra_innx
    cmp al, 1; je Lra_inch
    cmp al, 3; je Lra_incl
    jmp Lra_eps_ret
Lra_inch:
    movzx edx, byte ptr [rbx + r8 * 8 + 1]
    movzx r12d, byte ptr [rbx + r8 * 8 + 2] # icase
    xor ecx, ecx
Lra_idd:
    cmp rcx, r10; jae Lra_ida
    cmp byte ptr [r15 + rcx], dl; je Lra_inch_ic
    inc rcx; jmp Lra_idd
Lra_ida:
    cmp r10, 4; jae Lra_eps_ret
    mov byte ptr [r15 + r10], dl; inc r10
Lra_inch_ic:
    test r12d, r12d; jz Lra_innx
    mov eax, edx; or eax, 32; sub eax, 97; cmp eax, 26; jae Lra_innx
    xor edx, 32
    xor ecx, ecx
Lra_idd2:
    cmp rcx, r10; jae Lra_ida2
    cmp byte ptr [r15 + rcx], dl; je Lra_innx
    inc rcx; jmp Lra_idd2
Lra_ida2:
    cmp r10, 4; jae Lra_eps_ret
    mov byte ptr [r15 + r10], dl; inc r10; jmp Lra_innx
Lra_incl:
    # Reject UTF-8-aware classes for ASCII SIMD prefilters
    cmp byte ptr [rbx + r8 * 8 + 2], 0; jne Lra_eps_ret
    movzx edx, byte ptr [rbx + r8 * 8 + 1]
    test r11, r11; jz Lra_incl1
    cmp rdx, r14; je Lra_innx       # same class_idx across branches -> deduplicate
    jmp Lra_eps_ret
Lra_incl1:
    mov r14, rdx; mov r11d, 1
Lra_innx:
    inc r8; jmp Lra_ins

Lra_insd:
    test r11, r11; jnz Lra_irng
    test r10, r10; jz Lra_eps_ret
    mov qword ptr [rbx + 10336], r10
    mov qword ptr [rbx + 10328], 4; jmp Lra_eps_ret
Lra_irng:
    test r10, r10; jnz Lra_eps_ret
    cmp r11, 1; jne Lra_eps_ret
    shl r14, 5; lea rsi, [rbx + 2048 + r14]
    # Extract up to 4 contiguous runs (lo, span) with span <= 127 and total popcnt <= 128 (#374)
    xor r8d, r8d                    # num_runs
    xor r10d, r10d                  # total_popcnt
    xor ecx, ecx                    # b = 0..255
Lra_rl:
    cmp ecx, 256; jae Lra_rld
    bt qword ptr [rsi], rcx; jnc Lra_rnx
    # Start of a run at lo = ecx
    mov r9d, ecx                    # lo
Lra_run:
    inc r10d
    inc ecx
    cmp ecx, 256; jae Lra_rune
    bt qword ptr [rsi], rcx; jc Lra_run
Lra_rune:
    mov eax, ecx; dec eax; sub eax, r9d # span = hi - lo
    cmp eax, 127; ja Lra_eps_ret
    cmp r8d, 4; jae Lra_eps_ret
    mov byte ptr [r15 + r8 * 2], r9b
    mov byte ptr [r15 + r8 * 2 + 1], al
    inc r8d
    jmp Lra_rl
Lra_rnx:
    inc ecx; jmp Lra_rl
Lra_rld:
    test r8d, r8d; jz Lra_eps_ret
    cmp r10d, 128; ja Lra_eps_ret
    cmp r8d, 1; jne Lra_cls8
    mov qword ptr [rbx + 10328], 6  # PF_RANGE_FIRST
    jmp Lra_eps_ret
Lra_cls8:
    mov qword ptr [rbx + 10336], r8 # num_runs (2..4)
    mov qword ptr [rbx + 10328], 8  # PF_CLASS_FIRST (#374)
Lra_eps_ret:
    add rsp, 32
Lra_ret:
    pop r15; pop r14; pop r13; pop r12
    ret

# ============================================================================
# Dead-State Suffix Watermark Helper (Lr_commit_dead) (#375)
# Input: rdi = run_start[256] ptr on stack
# ============================================================================
Lr_commit_dead:
    lea r8, [rbx + 6144]            # dead_from[256]
    test qword ptr [rbx + 10320], 32; jnz Lrcd_upd
    or qword ptr [rbx + 10320], 32
    mov rax, 0x7FFFFFFFFFFFFFFF
    mov r9, qword ptr [rbx + 10304]
    xor ecx, ecx
Lrcd_init:
    cmp rcx, r9; jae Lrcd_upd
    mov qword ptr [r8 + rcx * 8], rax
    inc rcx; jmp Lrcd_init
Lrcd_upd:
    mov r9, qword ptr [rbx + 10304]
    xor ecx, ecx
Lrcd_ul:
    cmp rcx, r9; jae Lrcd_r
    mov rax, qword ptr [rdi + rcx * 8]
    test rax, rax; js Lrcd_nx
    cmp rax, qword ptr [r8 + rcx * 8]; jge Lrcd_nx
    mov qword ptr [r8 + rcx * 8], rax
Lrcd_nx:
    inc rcx; jmp Lrcd_ul
Lrcd_r:
    ret

# ============================================================================
# Anchored Thompson NFA / Pike VM: Lr_nfa_anchored(rdi=start_pos, rsi=max_steps) -> rax=m_end|-1|-2
# ============================================================================
Lr_nfa_anchored:
    push r12; push r13; push r14; push r15
    sub rsp, 88                     # [0..31]=cur[4], [32..63]=nxt[4], [64]=budget, [72]=steps, [80]=text_len
    mov r14, rdi                    # pos
    mov qword ptr [rsp + 64], rsi   # budget
    mov qword ptr [rsp + 72], 0     # steps
    mov rax, qword ptr [rbx + 10296]
    mov qword ptr [rsp + 80], rax   # text_len
    mov r15, -1                     # best_end
    test qword ptr [rbx + 10320], 24; jnz Lna_pike
    xor eax, eax
    mov qword ptr [rsp], 1; mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], rax; mov qword ptr [rsp + 24], rax

Lna_loop:
    mov rdi, rsp; mov rsi, r14
    call Lr_eps_closure
    mov rcx, qword ptr [rbx + 10304]; dec rcx
    bt qword ptr [rsp], rcx; jnc Lna_nom
    mov r15, r14
Lna_nom:
    cmp r14, qword ptr [rsp + 80]; jae Lna_done
    mov rax, qword ptr [rsp + 64]
    test rax, rax; jz Lna_step
    inc qword ptr [rsp + 72]
    cmp qword ptr [rsp + 72], rax; ja Lna_bud
Lna_step:
    mov r8, qword ptr [rbx + 10256]
    movzx r9d, byte ptr [r8 + r14]  # c
    xor eax, eax
    mov qword ptr [rsp + 32], rax; mov qword ptr [rsp + 40], rax
    mov qword ptr [rsp + 48], rax; mov qword ptr [rsp + 56], rax
    lea rdi, [rsp + 32]             # nxt_ptr
    mov rsi, qword ptr [rsp + 80]   # text_len
    xor r12d, r12d                  # word idx 0..3
Lna_wl:
    mov r10, qword ptr [rsp + r12 * 8]
    test r10, r10; jz Lna_wnx
Lna_bl:
    bsf r11, r10
    lea rax, [r10 - 1]; and r10, rax
    mov rax, r12; shl rax, 6; add r11, rax
    call Lr_step_state
    test r10, r10; jnz Lna_bl
Lna_wnx:
    inc r12; cmp r12, 4; jb Lna_wl
    # Copy nxt -> cur and check empty
    mov rax, qword ptr [rsp + 32]; mov qword ptr [rsp + 0], rax; mov rcx, rax
    mov rax, qword ptr [rsp + 40]; mov qword ptr [rsp + 8], rax; or rcx, rax
    mov rax, qword ptr [rsp + 48]; mov qword ptr [rsp + 16], rax; or rcx, rax
    mov rax, qword ptr [rsp + 56]; mov qword ptr [rsp + 24], rax; or rcx, rax
    test rcx, rcx; jz Lna_done
    inc r14; jmp Lna_loop

Lna_bud:
    mov rax, -2; jmp Lna_ret
Lna_done:
    mov rax, r15
Lna_ret:
    add rsp, 88
    pop r15; pop r14; pop r13; pop r12
    ret

# Pike VM ordered-thread anchored matcher for lazy quantifiers & alternation (#119, #188)
# Stack (1104B): [0..255]=cur, [256..511]=nxt, [512..1023]=dfs, [1024..1055]=visited, [1056..1087]=nxt_seen, [1088]=cur_len, [1096]=idx
Lna_pike:
    sub rsp, 1104
    mov byte ptr [rsp], 0
    mov qword ptr [rsp + 1088], 1
Lnp_pos:
    xor eax, eax
    mov qword ptr [rsp + 1024], rax; mov qword ptr [rsp + 1032], rax
    mov qword ptr [rsp + 1040], rax; mov qword ptr [rsp + 1048], rax
    mov qword ptr [rsp + 1056], rax; mov qword ptr [rsp + 1064], rax
    mov qword ptr [rsp + 1072], rax; mov qword ptr [rsp + 1080], rax
    xor edi, edi                    # nxt_len = 0
    mov qword ptr [rsp + 1096], 0   # idx = 0
    mov r13, qword ptr [rsp + 1104 + 80] # text_len
Lnp_cur:
    mov rax, qword ptr [rsp + 1096]
    cmp rax, qword ptr [rsp + 1088]; jae Lnp_after_cur
    movzx ecx, byte ptr [rsp + rax]
    inc qword ptr [rsp + 1096]
    mov byte ptr [rsp + 512], cl
    mov esi, 1                      # dfs_top = 1
Lnp_dfs:
    test rsi, rsi; jz Lnp_cur
    dec rsi
    movzx r11d, byte ptr [rsp + 512 + rsi]
    bts qword ptr [rsp + 1024], r11; jc Lnp_dfs
    # Dead-state watermark check (#375)
    test qword ptr [rbx + 10320], 32; jz Lnp_live
    cmp r14, qword ptr [rbx + 6144 + r11 * 8]; jae Lnp_dfs
Lnp_live:
    movzx eax, byte ptr [rbx + r11 * 8]
    test al, al; jz Lnp_match
    cmp al, 4; je Lnp_split
    cmp al, 5; je Lnp_jmp
    cmp al, 6; jae Lnp_chk_anc
Lnp_cons:
    cmp r14, r13; jae Lnp_dfs
    mov r8, qword ptr [rbx + 10256]
    movzx r9d, byte ptr [r8 + r14]
    MATCH_CONSUMING r14, r13, Lnp_adv, Lnp_dfs
Lnp_chk_anc:
    cmp al, 10; je Lnp_cons
    CHECK_ANCHOR r14, r13, Lnp_jmp, Lnp_dfs
Lnp_adv:
    bts qword ptr [rsp + 1056], rcx; jc Lnp_dfs
    mov byte ptr [rsp + 256 + rdi], cl
    inc rdi; jmp Lnp_dfs
Lnp_split:
    movzx eax, word ptr [rbx + r11 * 8 + 6]
    mov byte ptr [rsp + 512 + rsi], al; inc rsi
Lnp_jmp:
    movzx eax, word ptr [rbx + r11 * 8 + 4]
    mov byte ptr [rsp + 512 + rsi], al; inc rsi
    jmp Lnp_dfs
Lnp_match:
    mov r15, r14
Lnp_after_cur:
    test rdi, rdi; jz Lnp_done
    cmp r14, r13; jae Lnp_done
    mov rax, qword ptr [rsp + 1104 + 64]
    test rax, rax; jz Lnp_cp
    inc qword ptr [rsp + 1104 + 72]
    cmp qword ptr [rsp + 1104 + 72], rax; ja Lnp_bud
Lnp_cp:
    xor ecx, ecx
Lnp_cpl:
    cmp rcx, rdi; jae Lnp_cpd
    mov al, byte ptr [rsp + 256 + rcx]
    mov byte ptr [rsp + rcx], al
    inc rcx; jmp Lnp_cpl
Lnp_cpd:
    mov qword ptr [rsp + 1088], rdi
    inc r14; jmp Lnp_pos
Lnp_bud:
    add rsp, 1104
    mov rax, -2; jmp Lna_ret
Lnp_done:
    add rsp, 1104
    mov rax, r15; jmp Lna_ret

# Lr_step_state(r11=s, r9d=c, rdi=nxt_ptr, rsi=text_len, r14=pos)
Lr_step_state:
    movzx eax, byte ptr [rbx + r11 * 8]
    MATCH_CONSUMING r14, rsi, Lss_add, Lss_no
Lss_add:
    bts qword ptr [rdi], rcx
Lss_no:
    ret

# Lr_eps_closure(rdi=cur_ptr, rsi=pos)
Lr_eps_closure:
    push r12; push r13; push r14; push r15
    mov r12, rdi                    # cur_ptr
    mov r14, rsi                    # pos
    mov r15, qword ptr [rbx + 10296] # text_len
Lec_out:
    xor r13d, r13d                  # changed = 0
    xor edi, edi                    # word idx 0..3
Lec_wl:
    mov r10, qword ptr [r12 + rdi * 8]
    test r10, r10; jz Lec_wnx
Lec_bl:
    bsf r11, r10
    lea rax, [r10 - 1]; and r10, rax
    mov rax, rdi; shl rax, 6; add r11, rax
    test qword ptr [rbx + 10320], 32; jz Lec_live
    cmp r14, qword ptr [rbx + 6144 + r11 * 8]; jb Lec_live
    btr qword ptr [r12], r11
    jmp Lec_bnx
Lec_live:
    call Lec_one
Lec_bnx:
    test r10, r10; jnz Lec_bl
Lec_wnx:
    inc rdi; cmp rdi, 4; jb Lec_wl
    test r13d, r13d; jnz Lec_out
    pop r15; pop r14; pop r13; pop r12
    ret

Lec_one:
    movzx eax, byte ptr [rbx + r11 * 8]
    cmp al, 4; je Leco_sp
    cmp al, 5; je Leco_j1
    cmp al, 6; jb Leco_ret
    cmp al, 10; jae Leco_ret
    CHECK_ANCHOR r14, r15, Leco_j1, Leco_ret
Leco_sp:
    movzx ecx, word ptr [rbx + r11 * 8 + 6]
    bts qword ptr [r12], rcx; jc Leco_j1
    mov r13d, 1
Leco_j1:
    movzx ecx, word ptr [rbx + r11 * 8 + 4]
    bts qword ptr [r12], rcx; jc Leco_ret
    mov r13d, 1
Leco_ret:
    ret

# ============================================================================
# Single-Pass Thompson NFA / Pike VM (Lr_nfa_general)
# Leftmost-first semantics: uses single-pass ordered-thread Pike VM when
# has_lazy or has_alt is set, and greedy bitset Thompson NFA otherwise (where
# leftmost-first equals leftmost-longest). Guaranteed O(N * M) per search;
# dead-state suffix watermarking also keeps multi-match loops linear (#375).
# Input: rdi = search_pos -> Output: rax = m_start (-1), rdx = m_end
# ============================================================================
Lr_nfa_general:
    push r12; push r13; push r14; push r15
    mov r14, rdi                    # pos
    mov r15, qword ptr [rbx + 10296] # text_len
    test qword ptr [rbx + 10320], 24; jnz Lng_pike

    # Bitset Thompson NFA stack frame (2144B):
    #   [0..31]=cur, [32..63]=nxt, [64]=best_start, [72]=best_end, [80]=tracking, [96..2143]=run_start[256]
    sub rsp, 2144
    mov qword ptr [rsp], 0          # probe
    xor eax, eax
    mov qword ptr [rsp + 0], rax; mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], rax; mov qword ptr [rsp + 24], rax
    mov qword ptr [rsp + 64], -1    # best_start
    mov qword ptr [rsp + 72], -1    # best_end
    mov qword ptr [rsp + 80], 0     # tracking

Lng_loop:
    cmp qword ptr [rsp + 64], -1; jne Lng_eps
    bt qword ptr [rsp], 0; jc Lng_eps
    bts qword ptr [rsp], 0
    mov qword ptr [rbx + 4096], r14 # start_cur[0] = pos
Lng_eps:
    mov rdi, rsp; mov rsi, r14
    call Lr_eps_closure_st

    mov rcx, qword ptr [rbx + 10304]; dec rcx
    bt qword ptr [rsp], rcx; jnc Lng_nom
    mov rax, qword ptr [rbx + 4096 + rcx * 8] # st
    mov rdx, qword ptr [rsp + 64]             # best_start
    cmp rdx, -1; je Lng_take
    cmp rax, rdx; jb Lng_take; ja Lng_nom
    mov qword ptr [rsp + 72], r14
    mov qword ptr [rsp + 80], 0
    jmp Lng_prune
Lng_take:
    mov qword ptr [rsp + 64], rax
    mov qword ptr [rsp + 72], r14
    mov qword ptr [rsp + 80], 0
Lng_prune:
    mov r12, qword ptr [rsp + 64]   # best_start
    xor r13d, r13d                  # any_left
    xor edi, edi                    # word idx 0..3
Lng_pw:
    mov r10, qword ptr [rsp + rdi * 8]
    xor r8d, r8d                    # new_word
    test r10, r10; jz Lng_pws
Lng_pb:
    bsf r11, r10
    lea rax, [r10 - 1]; and r10, rax
    mov rcx, rdi; shl rcx, 6; add rcx, r11
    cmp qword ptr [rbx + 4096 + rcx * 8], r12; ja Lng_pbn
    bts r8, r11
Lng_pbn:
    test r10, r10; jnz Lng_pb
Lng_pws:
    mov qword ptr [rsp + rdi * 8], r8
    or r13, r8
    inc rdi; cmp rdi, 4; jb Lng_pw
    test r13, r13; jz Lng_done
    jmp Lng_eof_chk

Lng_nom:
    cmp qword ptr [rsp + 64], -1; je Lng_eof_chk
    cmp qword ptr [rsp + 80], 0; jne Lng_tu
    mov rax, r14; sub rax, qword ptr [rsp + 72]
    cmp rax, 32; jb Lng_eof_chk
    mov qword ptr [rsp + 80], 1
    mov r9, qword ptr [rbx + 10304]
    xor ecx, ecx
Lng_ti:
    cmp rcx, r9; jae Lng_tu
    mov qword ptr [rsp + 96 + rcx * 8], -1
    inc rcx; jmp Lng_ti
Lng_tu:
    mov r9, qword ptr [rbx + 10304]
    xor ecx, ecx
Lng_tl:
    cmp rcx, r9; jae Lng_eof_chk
    bt qword ptr [rsp], rcx; jnc Lng_tc
    cmp qword ptr [rsp + 96 + rcx * 8], -1; jne Lng_tn
    mov qword ptr [rsp + 96 + rcx * 8], r14
    jmp Lng_tn
Lng_tc:
    mov qword ptr [rsp + 96 + rcx * 8], -1
Lng_tn:
    inc rcx; jmp Lng_tl

Lng_eof_chk:
    cmp r14, r15; jb Lng_step
    cmp qword ptr [rsp + 80], 0; je Lng_done
    lea rdi, [rsp + 96]; call Lr_commit_dead
    jmp Lng_done

Lng_step:
    mov r8, qword ptr [rbx + 10256]
    movzx r9d, byte ptr [r8 + r14]  # c
    xor eax, eax
    mov qword ptr [rsp + 32], rax; mov qword ptr [rsp + 40], rax
    mov qword ptr [rsp + 48], rax; mov qword ptr [rsp + 56], rax
    lea rdi, [rsp + 32]             # nxt_ptr
    mov rsi, r15                    # text_len
    xor r12d, r12d
Lng_sw:
    mov r10, qword ptr [rsp + r12 * 8]
    test r10, r10; jz Lng_swnx
Lng_sb:
    bsf r11, r10
    lea rax, [r10 - 1]; and r10, rax
    mov rax, r12; shl rax, 6; add r11, rax
    call Lr_step_state_st
    test r10, r10; jnz Lng_sb
Lng_swnx:
    inc r12; cmp r12, 4; jb Lng_sw

    # Swap nxt -> cur and copy start_nxt -> start_cur for active states
    xor r13d, r13d
    xor edi, edi
Lng_cw:
    mov r10, qword ptr [rsp + 32 + rdi * 8]
    mov qword ptr [rsp + rdi * 8], r10
    or r13, r10
    test r10, r10; jz Lng_cwnx
Lng_cb:
    bsf r11, r10
    lea rax, [r10 - 1]; and r10, rax
    mov rcx, rdi; shl rcx, 6; add rcx, r11
    mov rax, qword ptr [rbx + 8192 + rcx * 8]
    mov qword ptr [rbx + 4096 + rcx * 8], rax
    test r10, r10; jnz Lng_cb
Lng_cwnx:
    inc rdi; cmp rdi, 4; jb Lng_cw

    cmp qword ptr [rsp + 64], -1; je Lng_inc
    test r13, r13; jz Lng_done
Lng_inc:
    inc r14; jmp Lng_loop

Lng_done:
    mov rax, qword ptr [rsp + 64]
    mov rdx, qword ptr [rsp + 72]
    add rsp, 2144
    pop r15; pop r14; pop r13; pop r12
    ret

# Single-Pass Ordered-Thread Pike VM (Lng_pike) for lazy quantifiers & alternation (#119, #188, #375)
# Stack (3184B):
#   [0..255]=cur, [256..511]=nxt, [512..1023]=dfs, [1024..1055]=visited, [1056..1087]=nxt_seen,
#   [1088]=best_start, [1096]=best_end, [1104]=cur_len, [1112]=idx, [1120]=tracking, [1128]=matched_here,
#   [1136..3183]=run_start[256]
Lng_pike:
    sub rsp, 3184
    mov qword ptr [rsp], 0          # probe
    mov qword ptr [rsp + 1088], -1  # best_start
    mov qword ptr [rsp + 1096], -1  # best_end
    mov qword ptr [rsp + 1104], 0   # cur_len
    mov qword ptr [rsp + 1120], 0   # tracking
Lngp_pos:
    xor eax, eax
    mov qword ptr [rsp + 1024], rax; mov qword ptr [rsp + 1032], rax
    mov qword ptr [rsp + 1040], rax; mov qword ptr [rsp + 1048], rax
    mov qword ptr [rsp + 1056], rax; mov qword ptr [rsp + 1064], rax
    mov qword ptr [rsp + 1072], rax; mov qword ptr [rsp + 1080], rax
    xor edi, edi                    # nxt_len = 0
    mov qword ptr [rsp + 1112], 0   # idx = 0
    mov qword ptr [rsp + 1128], 0   # matched_here = 0
Lngp_cur:
    mov rax, qword ptr [rsp + 1112]
    cmp rax, qword ptr [rsp + 1104]; jae Lngp_inj
    movzx ecx, byte ptr [rsp + rax]
    inc qword ptr [rsp + 1112]
    mov r12, qword ptr [rbx + 4096 + rcx * 8] # thread_start
    jmp Lngp_rundfs
Lngp_inj:
    cmp qword ptr [rsp + 1088], -1; jne Lngp_after
    mov qword ptr [rsp + 1112], -1  # sentinel
    xor ecx, ecx                    # state 0
    mov r12, r14                    # thread_start = pos
Lngp_rundfs:
    mov byte ptr [rsp + 512], cl
    mov esi, 1                      # dfs_top = 1
Lngp_dfs:
    test rsi, rsi; jnz Lngp_pop
    cmp qword ptr [rsp + 1112], -1; je Lngp_after
    jmp Lngp_cur
Lngp_pop:
    dec rsi
    movzx r11d, byte ptr [rsp + 512 + rsi]
    bts qword ptr [rsp + 1024], r11; jc Lngp_dfs
    test qword ptr [rbx + 10320], 32; jz Lngp_live
    cmp r14, qword ptr [rbx + 6144 + r11 * 8]; jae Lngp_dfs
Lngp_live:
    movzx eax, byte ptr [rbx + r11 * 8]
    test al, al; jz Lngp_match
    cmp al, 4; je Lngp_split
    cmp al, 5; je Lngp_jmp
    cmp al, 6; jae Lngp_chk_anc
Lngp_cons:
    cmp r14, r15; jae Lngp_dfs
    mov r8, qword ptr [rbx + 10256]
    movzx r9d, byte ptr [r8 + r14]
    MATCH_CONSUMING r14, r15, Lngp_adv, Lngp_dfs
Lngp_chk_anc:
    cmp al, 10; je Lngp_cons
    CHECK_ANCHOR r14, r15, Lngp_jmp, Lngp_dfs
Lngp_adv:
    bts qword ptr [rsp + 1056], rcx; jc Lngp_dfs
    mov byte ptr [rsp + 256 + rdi], cl
    inc rdi
    mov qword ptr [rbx + 8192 + rcx * 8], r12
    jmp Lngp_dfs
Lngp_split:
    movzx eax, word ptr [rbx + r11 * 8 + 6]
    mov byte ptr [rsp + 512 + rsi], al; inc rsi
Lngp_jmp:
    movzx eax, word ptr [rbx + r11 * 8 + 4]
    mov byte ptr [rsp + 512 + rsi], al; inc rsi
    jmp Lngp_dfs
Lngp_match:
    mov qword ptr [rsp + 1088], r12 # best_start
    mov qword ptr [rsp + 1096], r14 # best_end
    mov qword ptr [rsp + 1128], 1   # matched_here
    mov qword ptr [rsp + 1120], 0   # reset tracking

Lngp_after:
    cmp qword ptr [rsp + 1128], 0; jne Lngp_schk
    cmp qword ptr [rsp + 1088], -1; je Lngp_schk
    cmp qword ptr [rsp + 1120], 0; jne Lngp_tu
    mov rax, r14; sub rax, qword ptr [rsp + 1096]
    cmp rax, 32; jb Lngp_schk
    mov qword ptr [rsp + 1120], 1
    mov r9, qword ptr [rbx + 10304]
    xor ecx, ecx
Lngp_ti:
    cmp rcx, r9; jae Lngp_tu
    mov qword ptr [rsp + 1136 + rcx * 8], -1
    inc rcx; jmp Lngp_ti
Lngp_tu:
    mov r9, qword ptr [rbx + 10304]
    xor ecx, ecx
Lngp_tl:
    cmp rcx, r9; jae Lngp_schk
    bt qword ptr [rsp + 1024], rcx; jnc Lngp_tc
    cmp qword ptr [rsp + 1136 + rcx * 8], -1; jne Lngp_tn
    mov qword ptr [rsp + 1136 + rcx * 8], r14
    jmp Lngp_tn
Lngp_tc:
    mov qword ptr [rsp + 1136 + rcx * 8], -1
Lngp_tn:
    inc rcx; jmp Lngp_tl

Lngp_schk:
    cmp qword ptr [rsp + 1088], -1; je Lngp_sgo
    test rdi, rdi; jz Lngp_eof
Lngp_sgo:
    cmp r14, r15; jae Lngp_eof
    xor ecx, ecx
Lngp_cpl:
    cmp rcx, rdi; jae Lngp_cpd
    movzx eax, byte ptr [rsp + 256 + rcx]
    mov byte ptr [rsp + rcx], al
    mov r8, qword ptr [rbx + 8192 + rax * 8]
    mov qword ptr [rbx + 4096 + rax * 8], r8
    inc rcx; jmp Lngp_cpl
Lngp_cpd:
    mov qword ptr [rsp + 1104], rdi
    inc r14; jmp Lngp_pos

Lngp_eof:
    cmp r14, r15; jb Lngp_done
    cmp qword ptr [rsp + 1120], 0; je Lngp_done
    lea rdi, [rsp + 1136]; call Lr_commit_dead
Lngp_done:
    mov rax, qword ptr [rsp + 1088]
    mov rdx, qword ptr [rsp + 1096]
    add rsp, 3184
    pop r15; pop r14; pop r13; pop r12
    ret

# Lr_step_state_st(r11=s, r9d=c, rdi=nxt_ptr, rsi=text_len, r14=pos)
Lr_step_state_st:
    movzx eax, byte ptr [rbx + r11 * 8]
    MATCH_CONSUMING r14, rsi, Lsss_add, Lsss_no
Lsss_add:
    mov r8, qword ptr [rbx + 4096 + r11 * 8]
    bt qword ptr [rdi], rcx; jnc Lsss_set
    cmp r8, qword ptr [rbx + 8192 + rcx * 8]; jae Lsss_no
Lsss_set:
    bts qword ptr [rdi], rcx
    mov qword ptr [rbx + 8192 + rcx * 8], r8
Lsss_no:
    ret

# Lr_eps_closure_st(rdi=cur_ptr, rsi=pos)
Lr_eps_closure_st:
    push r12; push r13; push r14; push r15
    mov r12, rdi
    mov r14, rsi
    mov r15, qword ptr [rbx + 10296]
Lecs_out:
    xor r13d, r13d                  # changed = 0
    xor edi, edi
Lecs_wl:
    mov r10, qword ptr [r12 + rdi * 8]
    test r10, r10; jz Lecs_wnx
Lecs_bl:
    bsf r11, r10
    lea rax, [r10 - 1]; and r10, rax
    mov rax, rdi; shl rax, 6; add r11, rax
    test qword ptr [rbx + 10320], 32; jz Lecs_live
    cmp r14, qword ptr [rbx + 6144 + r11 * 8]; jb Lecs_live
    btr qword ptr [r12], r11
    jmp Lecs_bnx
Lecs_live:
    call Lecs_one
Lecs_bnx:
    test r10, r10; jnz Lecs_bl
Lecs_wnx:
    inc rdi; cmp rdi, 4; jb Lecs_wl
    test r13d, r13d; jnz Lecs_out
    pop r15; pop r14; pop r13; pop r12
    ret

Lecs_add:
    # ecx = dst, rsi = src_start, sets r13d=1 on change
    bt qword ptr [r12], rcx; jnc Lecs_s0
    cmp rsi, qword ptr [rbx + 4096 + rcx * 8]; jae Lecs_an
Lecs_s0:
    bts qword ptr [r12], rcx
    mov qword ptr [rbx + 4096 + rcx * 8], rsi
    mov r13d, 1
Lecs_an:
    ret

Lecs_one:
    movzx eax, byte ptr [rbx + r11 * 8]
    cmp al, 4; jb Lecso_r
    cmp al, 10; jae Lecso_r
    mov rsi, qword ptr [rbx + 4096 + r11 * 8]
    cmp al, 4; je Lecso_sp
    cmp al, 5; je Lecso_j1
    CHECK_ANCHOR r14, r15, Lecso_j1, Lecso_r
Lecso_sp:
    movzx ecx, word ptr [rbx + r11 * 8 + 6]; call Lecs_add
    movzx ecx, word ptr [rbx + r11 * 8 + 4]; jmp Lecs_add
Lecso_j1:
    movzx ecx, word ptr [rbx + r11 * 8 + 4]; jmp Lecs_add
Lecso_r:
    ret

# ============================================================================
# Multi-Tier SSE2 SIMD Match Finder (Lr_find_next)
# Input: rdi = search_pos -> Output: rax = m_start (-1), rdx = m_end
# ============================================================================
# Lr_lit_eq(rdi=text_p, rsi=lit_p, rdx=len, rcx=icase) -> eax=0|1
Lr_lit_eq:
    xor r8d, r8d
    test rcx, rcx; jnz Lle_ic
Lle_cs:
    mov rax, rdx; sub rax, r8; cmp rax, 8; jb Lle_cs1
    mov r9, qword ptr [rdi + r8]; cmp r9, qword ptr [rsi + r8]; jne Lle_no
    add r8, 8; jmp Lle_cs
Lle_cs1:
    cmp r8, rdx; jae Lle_yes
    mov al, byte ptr [rdi + r8]; cmp al, byte ptr [rsi + r8]; jne Lle_no
    inc r8; jmp Lle_cs1
Lle_ic:
    cmp r8, rdx; jae Lle_yes
    movzx eax, byte ptr [rdi + r8]
    movzx r9d, byte ptr [rsi + r8]
    cmp eax, r9d; je Lle_icn
    mov r10d, r9d; or r10d, 32; sub r10d, 97; cmp r10d, 26; jae Lle_no
    xor r9d, 32; cmp eax, r9d; jne Lle_no
Lle_icn: inc r8; jmp Lle_ic
Lle_yes: mov eax, 1; ret
Lle_no:  xor eax, eax; ret

Lr_find_next:
    mov rax, qword ptr [rbx + 10328]
    cmp rax, 1; je Lfn_pure_lit
    cmp rax, 2; je Lfn_pure_alt
    cmp rax, 3; je Lfn_lit_pref
    cmp rax, 4; je Lfn_multi
    cmp rax, 5; je Lfn_anchored
    cmp rax, 6; je Lfn_range
    cmp rax, 8; je Lfn_class
    jmp Lr_nfa_general

Lfn_anchored:
    test rdi, rdi; jnz Lfn_none
    xor edi, edi; xor esi, esi; call Lr_nfa_anchored
    cmp rax, -1; je Lfn_none
    mov rdx, rax; xor eax, eax; ret

# --- Tier 1 & Tier 3: 16B SSE2 1-byte / 2-byte (first+last) Literal Scan ---
Lfn_pure_lit:
Lfn_lit_pref:
    push r12; push r13; push r14; push r15
    sub rsp, 32
    mov r12, rdi
    mov r13, qword ptr [rbx + 10256]
    mov r14, qword ptr [rbx + 10296]
    mov r15, qword ptr [rbx + 3968]
    cmp r15, r14; ja Lfl_none
    mov rax, r14; sub rax, r15; mov qword ptr [rsp], rax
    cmp r12, rax; ja Lfl_none
    mov rax, qword ptr [rbx + 10320]; and rax, 1; mov qword ptr [rsp + 8], rax
    lea rcx, [r15 - 1]; mov qword ptr [rsp + 24], rcx

    xor edx, edx
    mov eax, 0x20; movd xmm15, eax; punpcklbw xmm15, xmm15; punpcklwd xmm15, xmm15; pshufd xmm15, xmm15, 0
    movzx eax, byte ptr [rbx + 3712]
    cmp qword ptr [rsp + 8], 0; je Lfl_s0
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfl_s0
    or eax, 32; or edx, 1
Lfl_s0:
    movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    movzx eax, byte ptr [rbx + 3712 + rcx]
    cmp qword ptr [rsp + 8], 0; je Lfl_s1
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfl_s1
    or eax, 32; or edx, 2
Lfl_s1:
    movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
    mov qword ptr [rsp + 16], rdx

Lfl_vl:
    lea rax, [r12 + 15]; cmp rax, qword ptr [rsp]; ja Lfl_tl
    movdqu xmm0, xmmword ptr [r13 + r12]
    test byte ptr [rsp + 16], 1; jz Lfl_c0
    por xmm0, xmm15
Lfl_c0:
    pcmpeqb xmm0, xmm13
    mov rcx, qword ptr [rsp + 24]
    test rcx, rcx; jz Lfl_chk
    lea r8, [r13 + r12]
    movdqu xmm1, xmmword ptr [r8 + rcx]
    test byte ptr [rsp + 16], 2; jz Lfl_c1
    por xmm1, xmm15
Lfl_c1:
    pcmpeqb xmm1, xmm14
    pand xmm0, xmm1
Lfl_chk:
    pmovmskb r9d, xmm0
    test r9d, r9d; jnz Lfl_vhit
    add r12, 16; jmp Lfl_vl

Lfl_vhit:
    bsf r10d, r9d
    lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    cmp r15, 2; ja Lfl_vcmp
    cmp qword ptr [rsp + 8], 0; jne Lfl_vcmp
    jmp Lfl_vok
Lfl_vcmp:
    push r9; push r11
    lea rdi, [r13 + r11]; lea rsi, [rbx + 3712]; mov rdx, r15; mov rcx, qword ptr [rsp + 24]
    call Lr_lit_eq
    pop r11; pop r9
    test eax, eax; jz Lfl_vnx
Lfl_vok:
    cmp qword ptr [rbx + 10328], 1; je Lfl_phit
    push r9; push r11
    mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored
    pop r11; pop r9
    cmp rax, -2; je Lfl_fb
    cmp rax, -1; jne Lfl_nhit
Lfl_vnx:
    test r9d, r9d; jnz Lfl_vhit
    add r12, 16; jmp Lfl_vl

Lfl_tl:
    cmp r12, qword ptr [rsp]; ja Lfl_none
    lea rdi, [r13 + r12]; lea rsi, [rbx + 3712]; mov rdx, r15; mov rcx, qword ptr [rsp + 8]
    call Lr_lit_eq
    test eax, eax; jz Lfl_tnx
    mov r11, r12
    cmp qword ptr [rbx + 10328], 1; je Lfl_phit
    push r11
    mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored
    pop r11
    cmp rax, -2; je Lfl_fb
    cmp rax, -1; jne Lfl_nhit
Lfl_tnx:
    inc r12; jmp Lfl_tl

Lfl_phit:
    mov rax, r11; lea rdx, [r11 + r15]; jmp Lfl_ret
Lfl_nhit:
    mov rdx, rax; mov rax, r11; jmp Lfl_ret
Lfl_fb:
    mov rdi, r11; call Lr_nfa_general; jmp Lfl_ret
Lfl_none:
    mov rax, -1; mov rdx, -1
Lfl_ret:
    add rsp, 32
    pop r15; pop r14; pop r13; pop r12
    ret

# --- Tier 2: PF_PURE_ALT_LIT (16B SSE2 Parallel Multi-Literal Scan, leftmost-first) ---
Lfn_pure_alt:
    push r12; push r13; push r14; push r15
    sub rsp, 24
    mov r12, rdi
    mov r13, qword ptr [rbx + 10256]
    mov r14, qword ptr [rbx + 10296]
    mov r15, qword ptr [rbx + 10336]
    mov qword ptr [rsp + 16], r15
    mov rax, qword ptr [rbx + 10320]; and rax, 1; mov qword ptr [rsp], rax
    xor edx, edx
    mov eax, 0x20; movd xmm15, eax; punpcklbw xmm15, xmm15; punpcklwd xmm15, xmm15; pshufd xmm15, xmm15, 0
    movzx eax, byte ptr [rbx + 3712]
    cmp qword ptr [rsp], 0; je Lfa_s0
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfa_s0; or eax, 32; or edx, 1
Lfa_s0: movd xmm11, eax; punpcklbw xmm11, xmm11; punpcklwd xmm11, xmm11; pshufd xmm11, xmm11, 0
    movzx eax, byte ptr [rbx + 3776]
    cmp qword ptr [rsp], 0; je Lfa_s1
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfa_s1; or eax, 32; or edx, 2
Lfa_s1: movd xmm12, eax; punpcklbw xmm12, xmm12; punpcklwd xmm12, xmm12; pshufd xmm12, xmm12, 0
    cmp r15, 3; jb Lfa_sd
    movzx eax, byte ptr [rbx + 3840]
    cmp qword ptr [rsp], 0; je Lfa_s2
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfa_s2; or eax, 32; or edx, 4
Lfa_s2: movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    cmp r15, 4; jb Lfa_sd
    movzx eax, byte ptr [rbx + 3904]
    cmp qword ptr [rsp], 0; je Lfa_s3
    mov r8d, eax; or r8d, 32; sub r8d, 97; cmp r8d, 26; jae Lfa_s3; or eax, 32; or edx, 8
Lfa_s3: movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
Lfa_sd:
    mov qword ptr [rsp + 8], rdx

Lfa_vl:
    lea rax, [r12 + 16]; cmp rax, r14; ja Lfa_tl
    movdqu xmm0, xmmword ptr [r13 + r12]
    movdqa xmm1, xmm0; por xmm1, xmm15
    mov edx, dword ptr [rsp + 8]
    movdqa xmm2, xmm0; test edx, 1; jz Lfa_b0; movdqa xmm2, xmm1
Lfa_b0: pcmpeqb xmm2, xmm11
    movdqa xmm3, xmm0; test edx, 2; jz Lfa_b1; movdqa xmm3, xmm1
Lfa_b1: pcmpeqb xmm3, xmm12; por xmm2, xmm3
    cmp r15, 3; jb Lfa_chk
    movdqa xmm3, xmm0; test edx, 4; jz Lfa_b2; movdqa xmm3, xmm1
Lfa_b2: pcmpeqb xmm3, xmm13; por xmm2, xmm3
    cmp r15, 4; jb Lfa_chk
    movdqa xmm3, xmm0; test edx, 8; jz Lfa_b3; movdqa xmm3, xmm1
Lfa_b3: pcmpeqb xmm3, xmm14; por xmm2, xmm3
Lfa_chk:
    pmovmskb r9d, xmm2
    test r9d, r9d; jnz Lfa_vhit
    add r12, 16; jmp Lfa_vl

Lfa_vhit:
    bsf r10d, r9d
    lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    xor ecx, ecx
Lfa_bl:
    cmp rcx, r15; jae Lfa_vnx
    mov rdx, qword ptr [rbx + 3968 + rcx * 8]
    lea rax, [r11 + rdx]; cmp rax, r14; ja Lfa_bnx
    push r9; push r11; push rcx; push rdx
    mov rax, rcx; shl rax, 6; lea rsi, [rbx + 3712 + rax]
    lea rdi, [r13 + r11]; mov rcx, qword ptr [rsp + 32]
    call Lr_lit_eq
    pop rdx; pop rcx; pop r11; pop r9
    test eax, eax; jnz Lfa_hit
Lfa_bnx:
    inc rcx; jmp Lfa_bl
Lfa_vnx:
    test r9d, r9d; jnz Lfa_vhit
    add r12, 16; jmp Lfa_vl

Lfa_tl:
    cmp r12, r14; jae Lfa_none
    mov r11, r12; xor ecx, ecx
Lfa_tbl:
    cmp rcx, r15; jae Lfa_tnx
    mov rdx, qword ptr [rbx + 3968 + rcx * 8]
    lea rax, [r11 + rdx]; cmp rax, r14; ja Lfa_tbnx
    push r11; push rcx; push rdx
    mov rax, rcx; shl rax, 6; lea rsi, [rbx + 3712 + rax]
    lea rdi, [r13 + r11]; mov rcx, qword ptr [rsp + 24]
    call Lr_lit_eq
    pop rdx; pop rcx; pop r11
    test eax, eax; jnz Lfa_hit
Lfa_tbnx:
    inc rcx; jmp Lfa_tbl
Lfa_tnx:
    inc r12; jmp Lfa_tl

Lfa_hit:
    mov rax, r11; add rdx, r11; jmp Lfa_ret
Lfa_none:
    mov rax, -1; mov rdx, -1
Lfa_ret:
    add rsp, 24
    pop r15; pop r14; pop r13; pop r12
    ret

# --- Tier 4: PF_MULTI_FIRST (16B SSE2 multi-byte OR -> Anchored NFA) ---
Lfn_multi:
    push r12; push r13; push r14; push r15
    mov r12, rdi
    mov r13, qword ptr [rbx + 10256]
    mov r14, qword ptr [rbx + 10296]
    mov r15, qword ptr [rbx + 10336]
    movzx eax, byte ptr [rbx + 4000]; movd xmm11, eax; punpcklbw xmm11, xmm11; punpcklwd xmm11, xmm11; pshufd xmm11, xmm11, 0
    movzx eax, byte ptr [rbx + 4001]; movd xmm12, eax; punpcklbw xmm12, xmm12; punpcklwd xmm12, xmm12; pshufd xmm12, xmm12, 0
    movzx eax, byte ptr [rbx + 4002]; movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    movzx eax, byte ptr [rbx + 4003]; movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
Lfm_vl:
    lea rax, [r12 + 16]; cmp rax, r14; ja Lfm_tl
    movdqu xmm0, xmmword ptr [r13 + r12]
    movdqa xmm2, xmm0; pcmpeqb xmm2, xmm11
    cmp r15, 2; jb Lfm_c
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm12; por xmm2, xmm3
    cmp r15, 3; jb Lfm_c
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm13; por xmm2, xmm3
    cmp r15, 4; jb Lfm_c
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm14; por xmm2, xmm3
Lfm_c:
    pmovmskb r9d, xmm2
    test r9d, r9d; jnz Lfm_hit
    add r12, 16; jmp Lfm_vl
Lfm_hit:
    bsf r10d, r9d; lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    push r9; push r11
    mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored
    pop r11; pop r9
    cmp rax, -2; je Lfm_fb
    cmp rax, -1; jne Lfm_ok
    test r9d, r9d; jnz Lfm_hit
    add r12, 16; jmp Lfm_vl
Lfm_tl:
    cmp r12, r14; jae Lfm_no
    mov al, byte ptr [r13 + r12]
    xor ecx, ecx
Lfm_tc:
    cmp rcx, r15; jae Lfm_tnx
    cmp al, byte ptr [rbx + 4000 + rcx]; je Lfm_tt
    inc rcx; jmp Lfm_tc
Lfm_tt:
    mov r11, r12
    push r11; mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored; pop r11
    cmp rax, -2; je Lfm_fb
    cmp rax, -1; jne Lfm_ok
Lfm_tnx: inc r12; jmp Lfm_tl
Lfm_ok: mov rdx, rax; mov rax, r11; jmp Lfm_r
Lfm_fb: mov rdi, r11; call Lr_nfa_general; jmp Lfm_r
Lfm_no: mov rax, -1; mov rdx, -1
Lfm_r:  pop r15; pop r14; pop r13; pop r12; ret

# --- Tier 6: PF_RANGE_FIRST (16B SSE2 unsigned range via signed bias: pcmpgtb(span-127, c-(lo+128))) ---
Lfn_range:
    push r12; push r13; push r14; push r15
    mov r12, rdi
    mov r13, qword ptr [rbx + 10256]
    mov r14, qword ptr [rbx + 10296]
    movzx eax, byte ptr [rbx + 4000] # lo
    movzx edx, byte ptr [rbx + 4001] # span (0..127)
    mov r15d, eax; shl r15d, 8; or r15d, edx
    # Unsigned (c - lo) <= span is exact for span <= 127 via signed pcmpgtb(span - 127, c - (lo + 128)).
    lea ecx, [rax + 128]; and ecx, 255
    movd xmm11, ecx; punpcklbw xmm11, xmm11; punpcklwd xmm11, xmm11; pshufd xmm11, xmm11, 0
    lea ecx, [rdx - 127]; and ecx, 255
    movd xmm12, ecx; punpcklbw xmm12, xmm12; punpcklwd xmm12, xmm12; pshufd xmm12, xmm12, 0
Lfr_vl:
    lea rax, [r12 + 16]; cmp rax, r14; ja Lfr_tl
    movdqu xmm0, xmmword ptr [r13 + r12]
    psubb xmm0, xmm11
    movdqa xmm1, xmm12
    pcmpgtb xmm1, xmm0
    pmovmskb r9d, xmm1
    test r9d, r9d; jnz Lfr_hit
    add r12, 16; jmp Lfr_vl
Lfr_hit:
    bsf r10d, r9d; lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    push r9; push r11
    mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored
    pop r11; pop r9
    cmp rax, -2; je Lfr_fb
    cmp rax, -1; jne Lfr_ok
    test r9d, r9d; jnz Lfr_hit
    add r12, 16; jmp Lfr_vl
Lfr_tl:
    cmp r12, r14; jae Lfr_no
    movzx eax, byte ptr [r13 + r12]
    mov ecx, r15d; shr ecx, 8
    sub eax, ecx; and eax, 255
    mov edx, r15d; and edx, 255
    cmp eax, edx; ja Lfr_tnx
    mov r11, r12
    push r11; mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored; pop r11
    cmp rax, -2; je Lfr_fb
    cmp rax, -1; jne Lfr_ok
Lfr_tnx: inc r12; jmp Lfr_tl
Lfr_ok: mov rdx, rax; mov rax, r11; jmp Lfr_r
Lfr_fb: mov rdi, r11; call Lr_nfa_general; jmp Lfr_r
Lfr_no: mov rax, -1; mov rdx, -1
Lfr_r:  pop r15; pop r14; pop r13; pop r12; ret

# --- Tier 8: PF_CLASS_FIRST (16B baseline SSE2 2..4 range OR scan for \w, \s, [a-zA-Z], #374) ---
Lfn_class:
    push r12; push r13; push r14; push r15
    mov r12, rdi
    mov r13, qword ptr [rbx + 10256]
    mov r14, qword ptr [rbx + 10296]
    mov r15, qword ptr [rbx + 10336] # num_runs (2..4)
    # Run 0 -> xmm8 (lo+128), xmm9 (span-127)
    movzx eax, byte ptr [rbx + 4000]; add eax, 128; and eax, 255
    movd xmm8, eax; punpcklbw xmm8, xmm8; punpcklwd xmm8, xmm8; pshufd xmm8, xmm8, 0
    movzx eax, byte ptr [rbx + 4001]; sub eax, 127; and eax, 255
    movd xmm9, eax; punpcklbw xmm9, xmm9; punpcklwd xmm9, xmm9; pshufd xmm9, xmm9, 0
    # Run 1 -> xmm10, xmm11
    movzx eax, byte ptr [rbx + 4002]; add eax, 128; and eax, 255
    movd xmm10, eax; punpcklbw xmm10, xmm10; punpcklwd xmm10, xmm10; pshufd xmm10, xmm10, 0
    movzx eax, byte ptr [rbx + 4003]; sub eax, 127; and eax, 255
    movd xmm11, eax; punpcklbw xmm11, xmm11; punpcklwd xmm11, xmm11; pshufd xmm11, xmm11, 0
    cmp r15, 3; jb Lfc_vl
    # Run 2 -> xmm12, xmm13
    movzx eax, byte ptr [rbx + 4004]; add eax, 128; and eax, 255
    movd xmm12, eax; punpcklbw xmm12, xmm12; punpcklwd xmm12, xmm12; pshufd xmm12, xmm12, 0
    movzx eax, byte ptr [rbx + 4005]; sub eax, 127; and eax, 255
    movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    cmp r15, 4; jb Lfc_vl
    # Run 3 -> xmm14, xmm15
    movzx eax, byte ptr [rbx + 4006]; add eax, 128; and eax, 255
    movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
    movzx eax, byte ptr [rbx + 4007]; sub eax, 127; and eax, 255
    movd xmm15, eax; punpcklbw xmm15, xmm15; punpcklwd xmm15, xmm15; pshufd xmm15, xmm15, 0
Lfc_vl:
    lea rax, [r12 + 16]; cmp rax, r14; ja Lfc_tl
    movdqu xmm0, xmmword ptr [r13 + r12]
    movdqa xmm1, xmm0; psubb xmm1, xmm8;  movdqa xmm2, xmm9;  pcmpgtb xmm2, xmm1
    movdqa xmm1, xmm0; psubb xmm1, xmm10; movdqa xmm3, xmm11; pcmpgtb xmm3, xmm1; por xmm2, xmm3
    cmp r15, 3; jb Lfc_chk
    movdqa xmm1, xmm0; psubb xmm1, xmm12; movdqa xmm3, xmm13; pcmpgtb xmm3, xmm1; por xmm2, xmm3
    cmp r15, 4; jb Lfc_chk
    movdqa xmm1, xmm0; psubb xmm1, xmm14; movdqa xmm3, xmm15; pcmpgtb xmm3, xmm1; por xmm2, xmm3
Lfc_chk:
    pmovmskb r9d, xmm2
    test r9d, r9d; jnz Lfc_hit
    add r12, 16; jmp Lfc_vl
Lfc_hit:
    bsf r10d, r9d; lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    push r9; push r11
    mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored
    pop r11; pop r9
    cmp rax, -2; je Lfc_fb
    cmp rax, -1; jne Lfc_ok
    test r9d, r9d; jnz Lfc_hit
    add r12, 16; jmp Lfc_vl
Lfc_tl:
    cmp r12, r14; jae Lfc_no
    movzx eax, byte ptr [r13 + r12]
    xor ecx, ecx
Lfc_tc:
    cmp rcx, r15; jae Lfc_tnx
    movzx edx, byte ptr [rbx + 4000 + rcx * 2]
    mov r8d, eax; sub r8d, edx; and r8d, 255
    movzx edx, byte ptr [rbx + 4000 + rcx * 2 + 1]
    cmp r8d, edx; jbe Lfc_tt
    inc rcx; jmp Lfc_tc
Lfc_tt:
    mov r11, r12
    push r11; mov rdi, r11; mov rsi, 256; call Lr_nfa_anchored; pop r11
    cmp rax, -2; je Lfc_fb
    cmp rax, -1; jne Lfc_ok
Lfc_tnx: inc r12; jmp Lfc_tl
Lfc_ok: mov rdx, rax; mov rax, r11; jmp Lfc_r
Lfc_fb: mov rdi, r11; call Lr_nfa_general; jmp Lfc_r
Lfc_no: mov rax, -1; mov rdx, -1
Lfc_r:  pop r15; pop r14; pop r13; pop r12; ret

Lfn_none:
    mov rax, -1; mov rdx, -1; ret

# ============================================================================
# Operations 0..7
# ============================================================================
Lr_op_test:
    xor edi, edi; call Lr_find_next
    cmp rax, -1; setne al; movzx eax, al
    jmp Lr_exit

Lr_op_find:
    xor edi, edi; call Lr_find_next
    cmp rax, -1; je Lr_ret_arg3
    mov r12, rax; mov r13, rdx; sub r13, rax
    lea rdi, [r13 + 1]; call qword ptr [rbx + 10272]
    mov r14, rax
    mov rdi, r14; mov rsi, qword ptr [rbx + 10256]; add rsi, r12; mov rdx, r13
    call Lr_memcpy
    mov byte ptr [r14 + r13], 0
    mov rdi, qword ptr [rbx + 10264]
    mov qword ptr [rdi], 1; mov qword ptr [rdi + 8], r14
    mov rax, rdi; jmp Lr_exit

Lr_op_find_idx:
    xor edi, edi; call Lr_find_next
    cmp rax, -1; je Lr_ret_arg3
    mov rdi, qword ptr [rbx + 10264]
    mov qword ptr [rdi], 1; mov qword ptr [rdi + 8], rax
    mov rax, rdi; jmp Lr_exit

# op 3: count(pat, text) -> i64 (pinned SSE2 hot loops for pure_lit & pure_alt)
Lr_op_count:
    mov rax, qword ptr [rbx + 10328]
    cmp rax, 1; je Lrc_flit
    cmp rax, 2; je Lrc_falt
Lrc_gen:
    xor r12d, r12d
    xor r13d, r13d
    mov r14, qword ptr [rbx + 10296]
Lrc_gl:
    mov rdi, r13; call Lr_find_next
    cmp rax, -1; je Lrc_gd
    inc r12
    cmp rdx, rax; ja Lrc_ga
    cmp rax, r14; jae Lrc_gd
    mov rdi, rax; call Lr_utf8_next # advance past one UTF-8 codepoint (#189)
    mov r13, rax; jmp Lrc_gl
Lrc_ga:
    mov r13, rdx; jmp Lrc_gl
Lrc_gd:
    mov rax, r12; jmp Lr_exit

Lrc_flit:
    test qword ptr [rbx + 10320], 1; jnz Lrc_gen
    mov r13, qword ptr [rbx + 10256]
    mov r14, qword ptr [rbx + 10296]
    mov r15, qword ptr [rbx + 3968]
    cmp r15, r14; ja Lr_ret0
    mov r8, r14; sub r8, r15
    lea rcx, [r15 - 1]
    movzx eax, byte ptr [rbx + 3712]
    movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    movzx eax, byte ptr [rbx + 3712 + rcx]
    movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
    xor r12d, r12d
    xor esi, esi
Lrc_flvl:
    lea rax, [r12 + 15]; cmp rax, r8; ja Lrc_fltl
    movdqu xmm0, xmmword ptr [r13 + r12]
    pcmpeqb xmm0, xmm13
    test rcx, rcx; jz Lrc_flc
    lea rdi, [r13 + r12]
    movdqu xmm1, xmmword ptr [rdi + rcx]
    pcmpeqb xmm1, xmm14
    pand xmm0, xmm1
Lrc_flc:
    pmovmskb r9d, xmm0
    test r9d, r9d; jnz Lrc_flh
    add r12, 16; jmp Lrc_flvl
Lrc_flh:
    bsf r10d, r9d; lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    cmp r15, 2; jbe Lrc_flm
    mov rdx, 1
Lrc_flcmp:
    cmp rdx, rcx; jae Lrc_flm
    lea rdi, [r13 + r11]
    mov al, byte ptr [rdi + rdx]
    cmp al, byte ptr [rbx + 3712 + rdx]; jne Lrc_flnx
    inc rdx; jmp Lrc_flcmp
Lrc_flm:
    inc rsi; lea r12, [r11 + r15]; jmp Lrc_flvl
Lrc_flnx:
    test r9d, r9d; jnz Lrc_flh
    add r12, 16; jmp Lrc_flvl
Lrc_fltl:
    cmp r12, r8; ja Lrc_fld
    push rsi; push r8; push rcx
    lea rdi, [r13 + r12]; lea rsi, [rbx + 3712]; mov rdx, r15; xor ecx, ecx
    call Lr_lit_eq
    pop rcx; pop r8; pop rsi
    test eax, eax; jz Lrc_flti
    inc rsi; add r12, r15; jmp Lrc_fltl
Lrc_flti: inc r12; jmp Lrc_fltl
Lrc_fld:
    mov rax, rsi; jmp Lr_exit

Lrc_falt:
    test qword ptr [rbx + 10320], 1; jnz Lrc_gen
    mov r13, qword ptr [rbx + 10256]
    mov r14, qword ptr [rbx + 10296]
    mov r15, qword ptr [rbx + 10336]
    movzx eax, byte ptr [rbx + 3712]; movd xmm11, eax; punpcklbw xmm11, xmm11; punpcklwd xmm11, xmm11; pshufd xmm11, xmm11, 0
    movzx eax, byte ptr [rbx + 3776]; movd xmm12, eax; punpcklbw xmm12, xmm12; punpcklwd xmm12, xmm12; pshufd xmm12, xmm12, 0
    movzx eax, byte ptr [rbx + 3840]; movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    movzx eax, byte ptr [rbx + 3904]; movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
    xor r12d, r12d
    xor r8d, r8d
Lrc_favl:
    lea rax, [r12 + 16]; cmp rax, r14; ja Lrc_fatl
    movdqu xmm0, xmmword ptr [r13 + r12]
    movdqa xmm2, xmm0; pcmpeqb xmm2, xmm11
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm12; por xmm2, xmm3
    cmp r15, 3; jb Lrc_fac
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm13; por xmm2, xmm3
    cmp r15, 4; jb Lrc_fac
    movdqa xmm3, xmm0; pcmpeqb xmm3, xmm14; por xmm2, xmm3
Lrc_fac:
    pmovmskb r9d, xmm2
    test r9d, r9d; jnz Lrc_fah
    add r12, 16; jmp Lrc_favl
Lrc_fah:
    bsf r10d, r9d; lea eax, [r9d - 1]; and r9d, eax
    lea r11, [r12 + r10]
    xor ecx, ecx
Lrc_fabl:
    cmp rcx, r15; jae Lrc_fanx
    mov rdx, qword ptr [rbx + 3968 + rcx * 8]
    lea rax, [r11 + rdx]; cmp rax, r14; ja Lrc_fabnx
    mov rax, rcx; shl rax, 6; lea rsi, [rbx + 3712 + rax]
    lea rdi, [r13 + r11]
    xor eax, eax
Lrc_facmp:
    cmp rax, rdx; jae Lrc_fam
    mov r10b, byte ptr [rdi + rax]
    cmp r10b, byte ptr [rsi + rax]; jne Lrc_fabnx
    inc rax; jmp Lrc_facmp
Lrc_fam:
    inc r8; lea r12, [r11 + rdx]; jmp Lrc_favl
Lrc_fabnx: inc rcx; jmp Lrc_fabl
Lrc_fanx:
    test r9d, r9d; jnz Lrc_fah
    add r12, 16; jmp Lrc_favl
Lrc_fatl:
    cmp r12, r14; jae Lrc_fad
    xor ecx, ecx
Lrc_fatbl:
    cmp rcx, r15; jae Lrc_fati
    mov rdx, qword ptr [rbx + 3968 + rcx * 8]
    lea rax, [r12 + rdx]; cmp rax, r14; ja Lrc_fatbn
    push r8; push rcx; push rdx
    mov rax, rcx; shl rax, 6; lea rsi, [rbx + 3712 + rax]
    lea rdi, [r13 + r12]; xor ecx, ecx
    call Lr_lit_eq
    pop rdx; pop rcx; pop r8
    test eax, eax; jz Lrc_fatbn
    inc r8; add r12, rdx; jmp Lrc_fatl
Lrc_fatbn: inc rcx; jmp Lrc_fatbl
Lrc_fati: inc r12; jmp Lrc_fatl
Lrc_fad:
    mov rax, r8; jmp Lr_exit

# op 4: findAll(pat, text, out_vec)
Lr_op_find_all:
    xor r12d, r12d
    mov r13, qword ptr [rbx + 10296]
Lrofa_l:
    mov rdi, r12; call Lr_find_next
    cmp rax, -1; je Lr_ret_arg3
    mov r14, rax; mov r15, rdx
    mov rdx, r15; sub rdx, r14
    mov qword ptr [rbx + 10376], rdx # m_len
    lea rdi, [rdx + 1]; call qword ptr [rbx + 10272]
    mov qword ptr [rbx + 10384], rax # str_ptr
    mov rdi, rax; mov rsi, qword ptr [rbx + 10256]; add rsi, r14
    mov rdx, qword ptr [rbx + 10376]; call Lr_memcpy
    mov r8, qword ptr [rbx + 10384]
    mov rdx, qword ptr [rbx + 10376]
    mov byte ptr [r8 + rdx], 0
    mov rdi, qword ptr [rbx + 10264]; mov rsi, r8; mov edx, 8
    call qword ptr [rbx + 10280]
    cmp r15, r14; ja Lrofa_a
    cmp r14, r13; jae Lr_ret_arg3
    mov rdi, r14; call Lr_utf8_next # advance past one UTF-8 codepoint (#189)
    mov r12, rax; jmp Lrofa_l
Lrofa_a:
    mov r12, r15; jmp Lrofa_l

# op 5: replace(pat, text, repl) -> str
Lr_op_replace:
    xor edi, edi; call Lr_find_next
    cmp rax, -1; je Lr_ret_text
    mov r12, rax; mov r13, rdx
    mov rdi, qword ptr [rbx + 10264]; call Lr_strlen
    mov r14, rax
    mov r15, qword ptr [rbx + 10296]
    mov rax, r15; sub rax, r13; add rax, r12; add rax, r14
    mov qword ptr [rbx + 10384], rax
    lea rdi, [rax + 1]; call qword ptr [rbx + 10272]
    mov qword ptr [rbx + 10376], rax
    mov rdi, rax; mov rsi, qword ptr [rbx + 10256]; mov rdx, r12; call Lr_memcpy
    mov rdi, qword ptr [rbx + 10376]; add rdi, r12; mov rsi, qword ptr [rbx + 10264]; mov rdx, r14; call Lr_memcpy
    mov rdi, qword ptr [rbx + 10376]; add rdi, r12; add rdi, r14
    mov rsi, qword ptr [rbx + 10256]; add rsi, r13
    mov rdx, r15; sub rdx, r13; call Lr_memcpy
    mov rax, qword ptr [rbx + 10376]
    mov rcx, qword ptr [rbx + 10384]
    mov byte ptr [rax + rcx], 0
    jmp Lr_exit

# op 6: replaceAll(pat, text, repl) -> str
# Single-pass! Buffers up to 128 (m_start, m_end) spans on stack for exact-size allocation;
# switches to a single-pass growing output buffer when >128 matches so text is NEVER searched twice (#377).
Lr_op_replace_all:
    mov rdi, qword ptr [rbx + 10264]; call Lr_strlen
    mov qword ptr [rbx + 10368], rax # repl_len
    sub rsp, 2048                    # spans[128] = 2048B (16B aligned)
    mov qword ptr [rsp], 0
    xor r12d, r12d                   # search_pos
    mov r13, qword ptr [rbx + 10296] # text_len
    xor r14d, r14d                   # match_count (0..128)
    xor r15d, r15d                   # total_mlen
Lra1_l:
    mov rdi, r12; call Lr_find_next
    cmp rax, -1; je Lra1_exact
    cmp r14, 128; jae Lra1_overflow
    mov rcx, r14; shl rcx, 4
    mov qword ptr [rsp + rcx], rax
    mov qword ptr [rsp + rcx + 8], rdx
    inc r14
    mov rcx, rdx; sub rcx, rax; add r15, rcx
    cmp rdx, rax; ja Lra1_a
    cmp rax, r13; jae Lra1_exact
    mov rdi, rax; call Lr_utf8_next
    mov r12, rax; jmp Lra1_l
Lra1_a:
    mov r12, rdx; jmp Lra1_l

Lra1_exact:
    test r14, r14; jz Lra_no_match
    mov rax, r14; imul rax, qword ptr [rbx + 10368]
    add rax, r13; sub rax, r15
    lea rdi, [rax + 1]; call qword ptr [rbx + 10272]
    mov qword ptr [rbx + 10376], rax # out_buf
    mov r15, rax                     # dst cursor
    xor r12d, r12d                   # span idx
    xor eax, eax                     # prev_end in [rbx+10384]
    mov qword ptr [rbx + 10384], rax
Lra_ex_l:
    cmp r12, r14; jae Lra_ex_tail
    mov rcx, r12; shl rcx, 4
    mov rax, qword ptr [rsp + rcx]     # m_start
    mov rdx, qword ptr [rsp + rcx + 8] # m_end
    mov qword ptr [rbx + 10392], rdx   # save m_end
    mov r8, qword ptr [rbx + 10384]    # prev_end
    mov rdx, rax; sub rdx, r8          # gap
    test rdx, rdx; jz Lra_ex_r
    push rdx
    mov rdi, r15; mov rsi, qword ptr [rbx + 10256]; add rsi, r8
    call Lr_memcpy
    pop rdx; add r15, rdx
Lra_ex_r:
    mov rdx, qword ptr [rbx + 10368]
    test rdx, rdx; jz Lra_ex_n
    push rdx
    mov rdi, r15; mov rsi, qword ptr [rbx + 10264]
    call Lr_memcpy
    pop rdx; add r15, rdx
Lra_ex_n:
    mov rax, qword ptr [rbx + 10392]
    mov qword ptr [rbx + 10384], rax
    inc r12; jmp Lra_ex_l
Lra_ex_tail:
    mov r8, qword ptr [rbx + 10384]
    mov rdx, r13; sub rdx, r8
    test rdx, rdx; jz Lra_ex_z
    push rdx
    mov rdi, r15; mov rsi, qword ptr [rbx + 10256]; add rsi, r8
    call Lr_memcpy
    pop rdx; add r15, rdx
Lra_ex_z:
    mov byte ptr [r15], 0
    add rsp, 2048
    mov rax, qword ptr [rbx + 10376]
    jmp Lr_exit

Lra_no_match:
    add rsp, 2048
    jmp Lr_ret_text

Lra1_overflow:
    # Pending match #129 in (rax=m_start, rdx=m_end). Flush spans[0..127] into growing out_buf.
    mov qword ptr [rbx + 10384], rax # pending m_start
    mov qword ptr [rbx + 10392], rdx # pending m_end
    mov rax, qword ptr [rbx + 10368] # repl_len
    shl rax, 7                       # 128 * repl_len
    cmp rax, r15; jbe Lra_ov_c1
    lea r14, [r13 + rax + 256]       # expanding cap
    jmp Lra_ov_c2
Lra_ov_c1:
    lea r14, [r13 + 256]             # shrinking/equal cap
Lra_ov_c2:
    mov rdi, r14; call qword ptr [rbx + 10272]
    mov qword ptr [rbx + 10376], rax # out_buf
    xor r15d, r15d                   # out_len
    xor r12d, r12d                   # prev_end
    xor ecx, ecx                     # idx = 0..127
Lra_fl_l:
    cmp rcx, 128; jae Lra_fl_done
    push rcx
    mov rax, rcx; shl rax, 4
    mov r8, qword ptr [rsp + 8 + rax]     # m_start
    mov r9, qword ptr [rsp + 8 + rax + 8] # m_end
    push r9
    mov rdx, r8; sub rdx, r12
    test rdx, rdx; jz Lra_fl_r
    push rdx
    mov rdi, qword ptr [rbx + 10376]; add rdi, r15
    mov rsi, qword ptr [rbx + 10256]; add rsi, r12
    call Lr_memcpy
    pop rdx; add r15, rdx
Lra_fl_r:
    mov rdx, qword ptr [rbx + 10368]
    test rdx, rdx; jz Lra_fl_n
    push rdx
    mov rdi, qword ptr [rbx + 10376]; add rdi, r15
    mov rsi, qword ptr [rbx + 10264]
    call Lr_memcpy
    pop rdx; add r15, rdx
Lra_fl_n:
    pop r12                          # prev_end = m_end
    pop rcx; inc rcx; jmp Lra_fl_l

Lra_fl_done:
    add rsp, 2048
    # Now: r12=prev_end, r13=text_len, r14=cap, r15=out_len
    mov rax, qword ptr [rbx + 10384] # pending m_start
    mov rdx, qword ptr [rbx + 10392] # pending m_end
    jmp Lra_st_emit

Lra_st_l:
    mov rdi, qword ptr [rbx + 10384] # search_pos
    call Lr_find_next
    cmp rax, -1; je Lra_st_tail
Lra_st_emit:
    mov qword ptr [rbx + 10384], rax # m_start
    mov qword ptr [rbx + 10392], rdx # m_end
    mov rcx, rax; sub rcx, r12       # gap
    mov r8, r15; add r8, rcx; add r8, qword ptr [rbx + 10368]; inc r8 # needed
    cmp r8, r14; jbe Lra_st_cp
    # Grow out_buf: new_cap = max(cap * 2, needed + 256)
    shl r14, 1
    lea r9, [r8 + 256]
    cmp r14, r9; jae Lra_st_gr
    mov r14, r9
Lra_st_gr:
    mov rdi, r14; call qword ptr [rbx + 10272]
    mov r8, rax
    mov rdi, r8; mov rsi, qword ptr [rbx + 10376]; mov rdx, r15
    push r8; sub rsp, 8              # preserve r8 + 16B align
    call Lr_memcpy
    add rsp, 8; pop r8
    mov qword ptr [rbx + 10376], r8
Lra_st_cp:
    mov rdx, qword ptr [rbx + 10384]; sub rdx, r12
    test rdx, rdx; jz Lra_st_r
    push rdx; sub rsp, 8
    mov rdi, qword ptr [rbx + 10376]; add rdi, r15
    mov rsi, qword ptr [rbx + 10256]; add rsi, r12
    call Lr_memcpy
    add rsp, 8; pop rdx; add r15, rdx
Lra_st_r:
    mov rdx, qword ptr [rbx + 10368]
    test rdx, rdx; jz Lra_st_n
    push rdx; sub rsp, 8
    mov rdi, qword ptr [rbx + 10376]; add rdi, r15
    mov rsi, qword ptr [rbx + 10264]
    call Lr_memcpy
    add rsp, 8; pop rdx; add r15, rdx
Lra_st_n:
    mov rax, qword ptr [rbx + 10384] # m_start
    mov rdx, qword ptr [rbx + 10392] # m_end
    mov r12, rdx                     # prev_end = m_end
    cmp rdx, rax; ja Lra_st_adv
    cmp rax, r13; jae Lra_st_tail
    mov rdi, rax; call Lr_utf8_next
    mov qword ptr [rbx + 10384], rax
    jmp Lra_st_l
Lra_st_adv:
    mov qword ptr [rbx + 10384], rdx
    jmp Lra_st_l

Lra_st_tail:
    mov rdx, r13; sub rdx, r12
    lea r8, [r15 + rdx + 1]
    cmp r8, r14; jbe Lra_st_tcp
    mov r14, r8
    mov rdi, r14; call qword ptr [rbx + 10272]
    mov r8, rax
    push r8; sub rsp, 8
    mov rdi, r8; mov rsi, qword ptr [rbx + 10376]; mov rdx, r15
    call Lr_memcpy
    add rsp, 8; pop r8
    mov qword ptr [rbx + 10376], r8
Lra_st_tcp:
    mov rdx, r13; sub rdx, r12
    test rdx, rdx; jz Lra_st_z
    push rdx; sub rsp, 8
    mov rdi, qword ptr [rbx + 10376]; add rdi, r15
    mov rsi, qword ptr [rbx + 10256]; add rsi, r12
    call Lr_memcpy
    add rsp, 8; pop rdx; add r15, rdx
Lra_st_z:
    mov rax, qword ptr [rbx + 10376]
    mov byte ptr [rax + r15], 0
    jmp Lr_exit

# op 7: split(pat, text, out_vec)
Lr_op_split:
    xor r12d, r12d                   # search_pos
    xor r15d, r15d                   # prev_end
    mov r13, qword ptr [rbx + 10296] # text_len
Lros_l:
    mov rdi, r12; call Lr_find_next
    cmp rax, -1; je Lros_t
    cmp rax, rdx; jne Lros_em
    cmp rax, r13; jae Lros_t
    cmp rax, r15; jne Lros_em
    mov rdi, rax; call Lr_utf8_next  # advance past one UTF-8 codepoint (#189)
    mov r12, rax; jmp Lros_l
Lros_em:
    mov qword ptr [rbx + 10384], rax # m_start
    mov qword ptr [rbx + 10392], rdx # m_end
    mov r14, rax; sub r14, r15       # seg_len
    lea rdi, [r14 + 1]; call qword ptr [rbx + 10272]
    mov qword ptr [rbx + 10376], rax # seg_buf
    mov rdi, rax; mov rsi, qword ptr [rbx + 10256]; add rsi, r15; mov rdx, r14
    call Lr_memcpy
    mov r8, qword ptr [rbx + 10376]
    mov byte ptr [r8 + r14], 0
    mov rdi, qword ptr [rbx + 10264]; mov rsi, r8; mov edx, 8
    call qword ptr [rbx + 10280]
    mov rax, qword ptr [rbx + 10384]
    mov rdx, qword ptr [rbx + 10392]
    mov r15, rdx
    cmp rdx, rax; ja Lros_a
    cmp rax, r13; jae Lros_t
    mov rdi, rax; call Lr_utf8_next
    mov r12, rax; jmp Lros_l
Lros_a:
    mov r12, rdx; jmp Lros_l
Lros_t:
    mov r14, r13; sub r14, r15
    lea rdi, [r14 + 1]; call qword ptr [rbx + 10272]
    mov qword ptr [rbx + 10376], rax
    mov rdi, rax; mov rsi, qword ptr [rbx + 10256]; add rsi, r15; mov rdx, r14
    call Lr_memcpy
    mov r8, qword ptr [rbx + 10376]
    mov byte ptr [r8 + r14], 0
    mov rdi, qword ptr [rbx + 10264]; mov rsi, r8; mov edx, 8
    call qword ptr [rbx + 10280]
    jmp Lr_ret_arg3
