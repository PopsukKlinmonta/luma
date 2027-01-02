# compiler/backend/x86_64/json_blob.s
# Pure-Assembly x86_64 SSE2 SIMD RFC-8259 JSON Engine (zero libc, zero syscalls, 0 relocations)
#
# Entry: (rdi=op, rsi=s, rdx=arg1, rcx=arg2, r8=out_opt, r9=alloc_fn) -> rax
.intel_syntax noprefix
.text
.globl _luma_x64_json_start
_luma_x64_json_start:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 64
    # [rbp-48]=op, [rbp-56]=s, [rbp-64]=arg1, [rbp-72]=arg2, [rbp-80]=out_opt, [rbp-88]=alloc_fn, [rbp-96]=slen, [rbp-104]=s_end
    mov qword ptr [rbp - 48], rdi
    mov qword ptr [rbp - 56], rsi
    mov qword ptr [rbp - 64], rdx
    mov qword ptr [rbp - 72], rcx
    mov qword ptr [rbp - 80], r8
    mov qword ptr [rbp - 88], r9

    mov rdi, rsi
    call Lj_strlen
    mov qword ptr [rbp - 96], rax
    add rax, qword ptr [rbp - 56]
    mov qword ptr [rbp - 104], rax

    # Preload SSE2 splat constants: xmm13='"', xmm14='\\', xmm15=0x1F (unsigned <= 0x1F => < 0x20)
    mov eax, 34; movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    mov eax, 92; movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
    mov eax, 31; movd xmm15, eax; punpcklbw xmm15, xmm15; punpcklwd xmm15, xmm15; pshufd xmm15, xmm15, 0

    mov rax, qword ptr [rbp - 48]
    cmp rax, 0;  je Lj_op_validate
    cmp rax, 1;  je Lj_op_has
    cmp rax, 2;  je Lj_op_getstr
    cmp rax, 3;  je Lj_op_getint
    cmp rax, 4;  je Lj_op_getfloat
    cmp rax, 5;  je Lj_op_getbool
    cmp rax, 6;  je Lj_op_getraw
    cmp rax, 7;  je Lj_op_getpath
    cmp rax, 8;  je Lj_op_arrlen
    cmp rax, 9;  je Lj_op_arrget
    cmp rax, 10; je Lj_op_stringify
    cmp rax, 11; je Lj_op_minify
    cmp rax, 12; je Lj_op_count
    xor eax, eax
    jmp Lj_exit

# Lj_strlen(rdi=s) -> rax
Lj_strlen:
    mov rax, rdi
    pxor xmm0, xmm0
Lsl_a:
    test al, 15; jz Lsl_v
    cmp byte ptr [rax], 0; je Lsl_d
    inc rax; jmp Lsl_a
Lsl_v:
    movdqa xmm1, xmmword ptr [rax]
    pcmpeqb xmm1, xmm0
    pmovmskb edx, xmm1
    test edx, edx; jnz Lsl_h
    add rax, 16; jmp Lsl_v
Lsl_h:
    bsf edx, edx; add rax, rdx
Lsl_d:
    sub rax, rdi
    ret

# Lj_skip_ws(rdi=p, rsi=end) -> rax=p
Lj_skip_ws:
    mov rax, rdi
Lsw_l:
    cmp rax, rsi; jae Lsw_r
    movzx edx, byte ptr [rax]
    cmp dl, 32; je Lsw_a
    cmp dl, 10; je Lsw_a
    cmp dl, 13; je Lsw_a
    cmp dl, 9;  jne Lsw_r
Lsw_a:
    inc rax; jmp Lsw_l
Lsw_r:
    ret

# Lj_memcpy(rdi=dst, rsi=src, rdx=n)
Lj_memcpy:
    cmp rdx, 16; jb 1f
0:  movdqu xmm0, xmmword ptr [rsi]; movdqu xmmword ptr [rdi], xmm0
    add rsi, 16; add rdi, 16; sub rdx, 16
    cmp rdx, 16; jae 0b
1:  mov rcx, rdx; cld; rep movsb
    ret

# Lj_skip_str(rdi=p, rsi=end, edx=strict) -> rax=after_quote or 0
Lj_skip_str:
    cmp rdi, rsi; jae Lss_err
    cmp byte ptr [rdi], 34; jne Lss_err
    inc rdi
    pxor xmm4, xmm4
    test edx, edx; jz Lss_loop
    pcmpeqb xmm4, xmm4              # all 0xFF when strict: catch >= 0x80 for UTF-8 check (#369)
Lss_loop:
    lea rax, [rdi + 16]
    cmp rax, rsi; ja Lss_sc
    movdqu xmm0, xmmword ptr [rdi]
    movdqa xmm1, xmm0; pcmpeqb xmm1, xmm13   # '"'
    movdqa xmm2, xmm0; pcmpeqb xmm2, xmm14   # '\\'
    movdqa xmm3, xmm0; pminub xmm3, xmm15; pcmpeqb xmm3, xmm0 # <= 0x1F
    movdqa xmm5, xmm0; pand xmm5, xmm4       # >= 0x80 when strict
    por xmm1, xmm2; por xmm1, xmm3; por xmm1, xmm5
    pmovmskb eax, xmm1
    test eax, eax; jnz Lss_hit
    add rdi, 16; jmp Lss_loop
Lss_hit:
    bsf eax, eax; add rdi, rax
Lss_sc:
    cmp rdi, rsi; jae Lss_err
    movzx eax, byte ptr [rdi]
    cmp al, 34; je Lss_ok
    cmp al, 92; je Lss_esc
    cmp al, 32; jb Lss_ctrl
    test al, 0x80; jnz Lss_utf8
    inc rdi; jmp Lss_loop
Lss_ctrl:
    test edx, edx; jnz Lss_err
    inc rdi; jmp Lss_loop
Lss_utf8:
    test edx, edx; jz Lss_u_skip
    # Strict RFC 3629 UTF-8 validation (#369)
    cmp al, 0xC2; jb Lss_err
    cmp al, 0xE0; jb Lss_u2
    cmp al, 0xF0; jb Lss_u3
    cmp al, 0xF4; ja Lss_err
    # 4-byte sequence (0xF0..0xF4)
    lea rcx, [rdi + 4]; cmp rcx, rsi; ja Lss_err
    movzx ecx, byte ptr [rdi + 1]
    cmp al, 0xF0; jne 1f
    sub ecx, 0x90; cmp ecx, 0x2F; ja Lss_err; jmp 3f
1:  cmp al, 0xF4; jne 2f
    sub ecx, 0x80; cmp ecx, 0x0F; ja Lss_err; jmp 3f
2:  sub ecx, 0x80; cmp ecx, 0x3F; ja Lss_err
3:  movzx ecx, byte ptr [rdi + 2]; sub ecx, 0x80; cmp ecx, 0x3F; ja Lss_err
    movzx ecx, byte ptr [rdi + 3]; sub ecx, 0x80; cmp ecx, 0x3F; ja Lss_err
    add rdi, 4; jmp Lss_loop
Lss_u3:
    # 3-byte sequence (0xE0..0xEF)
    lea rcx, [rdi + 3]; cmp rcx, rsi; ja Lss_err
    movzx ecx, byte ptr [rdi + 1]
    cmp al, 0xE0; jne 4f
    sub ecx, 0xA0; cmp ecx, 0x1F; ja Lss_err; jmp 6f
4:  cmp al, 0xED; jne 5f
    sub ecx, 0x80; cmp ecx, 0x1F; ja Lss_err; jmp 6f
5:  sub ecx, 0x80; cmp ecx, 0x3F; ja Lss_err
6:  movzx ecx, byte ptr [rdi + 2]; sub ecx, 0x80; cmp ecx, 0x3F; ja Lss_err
    add rdi, 3; jmp Lss_loop
Lss_u2:
    # 2-byte sequence (0xC2..0xDF)
    lea rcx, [rdi + 2]; cmp rcx, rsi; ja Lss_err
    movzx ecx, byte ptr [rdi + 1]; sub ecx, 0x80; cmp ecx, 0x3F; ja Lss_err
    add rdi, 2; jmp Lss_loop
Lss_u_skip:
    inc rdi; jmp Lss_loop
Lss_esc:
    inc rdi
    cmp rdi, rsi; jae Lss_err
    movzx eax, byte ptr [rdi]
    test edx, edx; jz Lss_e1
    cmp al, 34; je Lss_e1
    cmp al, 92; je Lss_e1
    cmp al, 47; je Lss_e1
    cmp al, 98; je Lss_e1
    cmp al, 102; je Lss_e1
    cmp al, 110; je Lss_e1
    cmp al, 114; je Lss_e1
    cmp al, 116; je Lss_e1
    cmp al, 117; jne Lss_err
    lea rcx, [rdi + 5]; cmp rcx, rsi; ja Lss_err
    mov r8d, 1
Lss_uh:
    movzx eax, byte ptr [rdi + r8]
    sub eax, 48; cmp eax, 9; jbe Lss_uok
    movzx eax, byte ptr [rdi + r8]; or eax, 32; sub eax, 97
    cmp eax, 5; ja Lss_err
Lss_uok:
    inc r8d; cmp r8d, 5; jb Lss_uh
    add rdi, 5; jmp Lss_loop
Lss_e1:
    inc rdi; jmp Lss_loop
Lss_ok:
    lea rax, [rdi + 1]
    ret
Lss_err:
    xor eax, eax
    ret

# Lj_skip_val(rdi=p, rsi=end, edx=strict, ecx=depth) -> rax=after_val or 0
# Strict validator caps container nesting at 128 levels (depth 0..127 accepted, matching ARM64, #207).
# Non-strict mode skips containers iteratively with no depth limit and exact {}/[] matching (#207).
Lj_skip_val:
    push rbx; push r12
    mov ebx, edx; mov r12d, ecx
    call Lj_skip_ws
    mov rdi, rax
    cmp rdi, rsi; jae Lsv_errp
    movzx eax, byte ptr [rdi]
    cmp al, 34;  je Lsv_str
    cmp al, 123; je Lsv_obj
    cmp al, 91;  je Lsv_arr
    cmp al, 116; je Lsv_true
    cmp al, 102; je Lsv_false
    cmp al, 110; je Lsv_null
    # Number
    cmp al, 45; jne Lsv_nd
    inc rdi; cmp rdi, rsi; jae Lsv_errp
    movzx eax, byte ptr [rdi]
Lsv_nd:
    cmp al, 48; je Lsv_nz
    sub eax, 49; cmp eax, 8; ja Lsv_errp
    inc rdi
Lsv_ni:
    cmp rdi, rsi; jae Lsv_ok
    movzx eax, byte ptr [rdi]
    sub eax, 48; cmp eax, 9; ja Lsv_nf
    inc rdi; jmp Lsv_ni
Lsv_nz:
    inc rdi
    cmp rdi, rsi; jae Lsv_ok
Lsv_nf:
    movzx eax, byte ptr [rdi]
    cmp al, 46; jne Lsv_ne
    inc rdi; cmp rdi, rsi; jae Lsv_errp
    movzx eax, byte ptr [rdi]
    sub eax, 48; cmp eax, 9; ja Lsv_errp
    inc rdi
Lsv_nfl:
    cmp rdi, rsi; jae Lsv_ok
    movzx eax, byte ptr [rdi]
    sub eax, 48; cmp eax, 9; ja Lsv_ne
    inc rdi; jmp Lsv_nfl
Lsv_ne:
    movzx eax, byte ptr [rdi]
    or eax, 32; cmp al, 101; jne Lsv_ok
    inc rdi; cmp rdi, rsi; jae Lsv_errp
    movzx eax, byte ptr [rdi]
    cmp al, 43; je Lsv_es
    cmp al, 45; jne Lsv_ed
Lsv_es:
    inc rdi; cmp rdi, rsi; jae Lsv_errp
Lsv_ed:
    movzx eax, byte ptr [rdi]
    sub eax, 48; cmp eax, 9; ja Lsv_errp
    inc rdi
Lsv_el:
    cmp rdi, rsi; jae Lsv_ok
    movzx eax, byte ptr [rdi]
    sub eax, 48; cmp eax, 9; ja Lsv_ok
    inc rdi; jmp Lsv_el

Lsv_str:
    mov edx, ebx; call Lj_skip_str
    pop r12; pop rbx; ret
Lsv_true:
    lea rax, [rdi + 4]; cmp rax, rsi; ja Lsv_errp
    cmp dword ptr [rdi], 0x65757274; jne Lsv_errp
    pop r12; pop rbx; ret
Lsv_null:
    lea rax, [rdi + 4]; cmp rax, rsi; ja Lsv_errp
    cmp dword ptr [rdi], 0x6C6C756E; jne Lsv_errp
    pop r12; pop rbx; ret
Lsv_false:
    lea rax, [rdi + 5]; cmp rax, rsi; ja Lsv_errp
    cmp dword ptr [rdi], 0x736C6166; jne Lsv_errp
    cmp byte ptr [rdi + 4], 101; jne Lsv_errp
    pop r12; pop rbx; ret

Lsv_arr:
    test ebx, ebx; jz Lsv_fast_container
    cmp r12d, 128; jae Lsv_errp
    inc rdi; call Lj_skip_ws; mov rdi, rax
    cmp rdi, rsi; jae Lsv_errp
    cmp byte ptr [rdi], 93; je Lsv_c1
    inc r12d
Lsv_al:
    mov edx, ebx; mov ecx, r12d; call Lj_skip_val
    test rax, rax; jz Lsv_errp
    mov rdi, rax; call Lj_skip_ws; mov rdi, rax
    cmp rdi, rsi; jae Lsv_errp
    cmp byte ptr [rdi], 93; je Lsv_c1
    cmp byte ptr [rdi], 44; jne Lsv_errp
    inc rdi; jmp Lsv_al

Lsv_obj:
    test ebx, ebx; jz Lsv_fast_container
    cmp r12d, 128; jae Lsv_errp
    inc rdi; call Lj_skip_ws; mov rdi, rax
    cmp rdi, rsi; jae Lsv_errp
    cmp byte ptr [rdi], 125; je Lsv_c1
    inc r12d
Lsv_ol:
    call Lj_skip_ws; mov rdi, rax
    mov edx, ebx; call Lj_skip_str
    test rax, rax; jz Lsv_errp
    mov rdi, rax; call Lj_skip_ws; mov rdi, rax
    cmp rdi, rsi; jae Lsv_errp
    cmp byte ptr [rdi], 58; jne Lsv_errp
    inc rdi
    mov edx, ebx; mov ecx, r12d; call Lj_skip_val
    test rax, rax; jz Lsv_errp
    mov rdi, rax; call Lj_skip_ws; mov rdi, rax
    cmp rdi, rsi; jae Lsv_errp
    cmp byte ptr [rdi], 125; je Lsv_c1
    cmp byte ptr [rdi], 44; jne Lsv_errp
    inc rdi; jmp Lsv_ol

# Iterative non-strict container skipper with 4096-level exact {}/[] bitset and unlimited depth (#207)
Lsv_fast_container:
    sub rsp, 512
    cmp byte ptr [rdi], 123
    je Lfc_open_brace
    btr qword ptr [rsp], 0
    jmp Lfc_opened
Lfc_open_brace:
    bts qword ptr [rsp], 0
Lfc_opened:
    mov ecx, 1
    inc rdi
Lfc_loop:
    cmp rdi, rsi; jae Lfc_err
    movzx eax, byte ptr [rdi]
    cmp al, 34;  je Lfc_str
    cmp al, 123; je Lfc_ob
    cmp al, 91;  je Lfc_oa
    cmp al, 125; je Lfc_cb
    cmp al, 93;  je Lfc_ca
    inc rdi; jmp Lfc_loop
Lfc_str:
    push rcx
    xor edx, edx; call Lj_skip_str
    pop rcx
    test rax, rax; jz Lfc_err
    mov rdi, rax; jmp Lfc_loop
Lfc_ob:
    cmp rcx, 4096; jae 1f
    bts qword ptr [rsp], rcx
1:  inc rcx; inc rdi; jmp Lfc_loop
Lfc_oa:
    cmp rcx, 4096; jae 1f
    btr qword ptr [rsp], rcx
1:  inc rcx; inc rdi; jmp Lfc_loop
Lfc_cb:
    dec rcx
    cmp rcx, 4096; jae 1f
    bt qword ptr [rsp], rcx
    jnc Lfc_err
1:  inc rdi
    test rcx, rcx; jnz Lfc_loop
    add rsp, 512; jmp Lsv_ok
Lfc_ca:
    dec rcx
    cmp rcx, 4096; jae 1f
    bt qword ptr [rsp], rcx
    jc Lfc_err
1:  inc rdi
    test rcx, rcx; jnz Lfc_loop
    add rsp, 512; jmp Lsv_ok
Lfc_err:
    add rsp, 512; jmp Lsv_errp

Lsv_c1:
    inc rdi
Lsv_ok:
    mov rax, rdi; pop r12; pop rbx; ret
Lsv_errp:
    pop r12; pop rbx
    xor eax, eax; ret

# Lj_key_eq_esc(rdi=doc_start, rsi=doc_end, rdx=target_start, rcx=target_end) -> eax=1 if equal else 0
# Decodes JSON string escapes in [doc_start..doc_end) on the fly while comparing to [target_start..target_end) (#90).
# Preserves all callee-saved registers.
Lj_key_eq_esc:
Lke_loop:
    cmp rdi, rsi; jae Lke_end
    movzx eax, byte ptr [rdi]; inc rdi
    cmp al, 92; je Lke_esc
    cmp rdx, rcx; jae Lke_no
    cmp al, byte ptr [rdx]; jne Lke_no
    inc rdx; jmp Lke_loop
Lke_end:
    cmp rdx, rcx
    sete al; movzx eax, al
    ret
Lke_no:
    xor eax, eax
    ret
Lke_esc:
    cmp rdi, rsi; jae Lke_no
    movzx eax, byte ptr [rdi]; inc rdi
    cmp al, 34;  je Lke_cmp1
    cmp al, 92;  je Lke_cmp1
    cmp al, 47;  je Lke_cmp1
    cmp al, 110; jne 1f; mov al, 10; jmp Lke_cmp1
1:  cmp al, 114; jne 2f; mov al, 13; jmp Lke_cmp1
2:  cmp al, 116; jne 3f; mov al, 9;  jmp Lke_cmp1
3:  cmp al, 98;  jne 4f; mov al, 8;  jmp Lke_cmp1
4:  cmp al, 102; jne 5f; mov al, 12; jmp Lke_cmp1
5:  cmp al, 117; jne Lke_no
    lea r8, [rdi + 4]; cmp r8, rsi; ja Lke_no
    xor r9d, r9d; xor r8d, r8d
Lke_hx:
    movzx eax, byte ptr [rdi + r8]
    sub eax, 48; cmp eax, 9; jbe Lke_hd
    movzx eax, byte ptr [rdi + r8]; or eax, 32; sub eax, 87
    cmp eax, 10; jb Lke_no
    cmp eax, 15; ja Lke_no
Lke_hd:
    shl r9d, 4; or r9d, eax
    inc r8d; cmp r8d, 4; jb Lke_hx
    add rdi, 4
    test r9d, r9d; jz Lke_fffd
    cmp r9d, 0xD800; jb Lke_enc
    cmp r9d, 0xE000; jae Lke_enc
    cmp r9d, 0xDC00; jae Lke_fffd
    # High surrogate 0xD800..0xDBFF: check for following \uDC00..\uDFFF
    lea r8, [rdi + 6]; cmp r8, rsi; ja Lke_fffd
    cmp byte ptr [rdi], 92; jne Lke_fffd
    cmp byte ptr [rdi + 1], 117; jne Lke_fffd
    xor r10d, r10d; mov r8d, 2
Lke_hx2:
    movzx eax, byte ptr [rdi + r8]
    sub eax, 48; cmp eax, 9; jbe Lke_hd2
    movzx eax, byte ptr [rdi + r8]; or eax, 32; sub eax, 87
    cmp eax, 10; jb Lke_fffd
    cmp eax, 15; ja Lke_fffd
Lke_hd2:
    shl r10d, 4; or r10d, eax
    inc r8d; cmp r8d, 6; jb Lke_hx2
    lea eax, [r10 - 0xDC00]; cmp eax, 0x3FF; ja Lke_fffd
    add rdi, 6
    sub r9d, 0xD800; shl r9d, 10
    lea r9d, [r9 + rax + 0x10000]
    lea r8, [rdx + 4]; cmp r8, rcx; ja Lke_no
    mov eax, r9d; shr eax, 18; or eax, 0xF0; cmp byte ptr [rdx], al; jne Lke_no
    mov eax, r9d; shr eax, 12; and eax, 0x3F; or eax, 0x80; cmp byte ptr [rdx + 1], al; jne Lke_no
    mov eax, r9d; shr eax, 6;  and eax, 0x3F; or eax, 0x80; cmp byte ptr [rdx + 2], al; jne Lke_no
    mov eax, r9d; and eax, 0x3F; or eax, 0x80; cmp byte ptr [rdx + 3], al; jne Lke_no
    add rdx, 4; jmp Lke_loop
Lke_fffd:
    mov r9d, 0xFFFD
Lke_enc:
    cmp r9d, 0x80; jae Lke_u2
    mov eax, r9d
Lke_cmp1:
    cmp rdx, rcx; jae Lke_no
    cmp byte ptr [rdx], al; jne Lke_no
    inc rdx; jmp Lke_loop
Lke_u2:
    cmp r9d, 0x800; jae Lke_u3
    lea r8, [rdx + 2]; cmp r8, rcx; ja Lke_no
    mov eax, r9d; shr eax, 6; or eax, 0xC0; cmp byte ptr [rdx], al; jne Lke_no
    mov eax, r9d; and eax, 0x3F; or eax, 0x80; cmp byte ptr [rdx + 1], al; jne Lke_no
    add rdx, 2; jmp Lke_loop
Lke_u3:
    lea r8, [rdx + 3]; cmp r8, rcx; ja Lke_no
    mov eax, r9d; shr eax, 12; or eax, 0xE0; cmp byte ptr [rdx], al; jne Lke_no
    mov eax, r9d; shr eax, 6;  and eax, 0x3F; or eax, 0x80; cmp byte ptr [rdx + 1], al; jne Lke_no
    mov eax, r9d; and eax, 0x3F; or eax, 0x80; cmp byte ptr [rdx + 2], al; jne Lke_no
    add rdx, 3; jmp Lke_loop

# Lj_find_key(rdi=p, rsi=end, rdx=kptr, rcx=klen) -> rax=vstart(or 0), rdx=vend
Lj_find_key:
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    call Lj_skip_ws; mov rdi, rax
    cmp rdi, r12; jae Lfk_no
    cmp byte ptr [rdi], 123; jne Lfk_no
    inc rdi
Lfk_l:
    mov rsi, r12; call Lj_skip_ws; mov rdi, rax
    cmp rdi, r12; jae Lfk_no
    cmp byte ptr [rdi], 125; je Lfk_no
    cmp byte ptr [rdi], 34; jne Lfk_no
    lea rbx, [rdi + 1]              # key_start
    mov rsi, r12; xor edx, edx; call Lj_skip_str
    test rax, rax; jz Lfk_no
    lea r8, [rax - 1]; sub r8, rbx  # cand_len
    mov rdi, rax; mov rsi, r12; call Lj_skip_ws; mov rdi, rax
    cmp rdi, r12; jae Lfk_no
    cmp byte ptr [rdi], 58; jne Lfk_no
    inc rdi; mov rsi, r12; call Lj_skip_ws; mov rdi, rax
    cmp r8, r14; jb Lfk_sk          # raw_len < target_len cannot match even with escapes
    ja Lfk_esc                      # raw_len > target_len can only match if doc key has escapes (#90)
    # Fast raw compare when raw_len == target_len (reject '\\' since any escape shrinks decoded len)
    xor r9d, r9d
Lfk_c:
    cmp r9, r14; jae Lfk_hit
    mov al, byte ptr [rbx + r9]
    cmp al, byte ptr [r13 + r9]; jne Lfk_sk
    cmp al, 92; je Lfk_sk
    inc r9; jmp Lfk_c
Lfk_esc:
    push rdi
    mov rdi, rbx
    lea rsi, [rbx + r8]
    mov rdx, r13
    lea rcx, [r13 + r14]
    call Lj_key_eq_esc
    pop rdi
    test eax, eax; jz Lfk_sk
Lfk_hit:
    mov rbx, rdi
    mov rsi, r12; xor edx, edx; xor ecx, ecx; call Lj_skip_val
    test rax, rax; jz Lfk_no
    mov rdx, rax; mov rax, rbx
    pop r14; pop r13; pop r12; pop rbx; ret
Lfk_sk:
    mov rsi, r12; xor edx, edx; xor ecx, ecx; call Lj_skip_val
    test rax, rax; jz Lfk_no
    mov rdi, rax; mov rsi, r12; call Lj_skip_ws; mov rdi, rax
    cmp rdi, r12; jae Lfk_no
    cmp byte ptr [rdi], 44; jne Lfk_no
    inc rdi; jmp Lfk_l
Lfk_no:
    xor eax, eax; xor edx, edx
    pop r14; pop r13; pop r12; pop rbx; ret

# Lj_unescape_str(rdi=qstart, rsi=qend, rdx=alloc_fn) -> rax=new_str or 0
Lj_unescape_str:
    push rbx; push r12; push r13; push r14
    mov rax, rsi; sub rax, rdi
    cmp rax, 2; jb Lu_no
    cmp byte ptr [rdi], 34; jne Lu_no
    lea r12, [rdi + 1]
    lea r13, [rsi - 1]
    mov r14, rdx
    mov rdi, r13; sub rdi, r12; inc rdi
    call r14
    mov rbx, rax                    # out_base
    # Reload xmm14 ('\\') after allocator call (SysV ABI caller-saved XMM, #618-safe)
    mov eax, 92; movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
    mov r8, rbx                     # dst
    mov r9, r12                     # cur
Lu_l:
    lea rax, [r9 + 16]; cmp rax, r13; ja Lu_sc
    movdqu xmm0, xmmword ptr [r9]
    movdqa xmm1, xmm0; pcmpeqb xmm1, xmm14
    pmovmskb eax, xmm1; test eax, eax; jnz Lu_vec_hit
    movdqu xmmword ptr [r8], xmm0
    add r8, 16; add r9, 16; jmp Lu_l
Lu_vec_hit:
    # Store full 16B block (guaranteed in-bounds: output <= input, r9 + 16 <= r13) and jump to escape (#373)
    movdqu xmmword ptr [r8], xmm0
    bsf eax, eax
    add r8, rax
    lea r9, [r9 + rax + 1]
    jmp Lu_esc
Lu_sc:
    cmp r9, r13; jae Lu_done
    movzx eax, byte ptr [r9]; inc r9
    cmp al, 92; jne Lu_put
Lu_esc:
    cmp r9, r13; jae Lu_done
    movzx eax, byte ptr [r9]; inc r9
    cmp al, 110; jne 1f; mov al, 10; jmp Lu_put
1:  cmp al, 114; jne 2f; mov al, 13; jmp Lu_put
2:  cmp al, 116; jne 3f; mov al, 9;  jmp Lu_put
3:  cmp al, 98;  jne 4f; mov al, 8;  jmp Lu_put
4:  cmp al, 102; jne 5f; mov al, 12; jmp Lu_put
5:  cmp al, 117; jne Lu_put
    lea rcx, [r9 + 4]; cmp rcx, r13; ja Lu_no
    xor edx, edx; xor ecx, ecx
Lu_hx:
    movzx eax, byte ptr [r9 + rcx]
    sub eax, 48; cmp eax, 9; jbe Lu_hd
    movzx eax, byte ptr [r9 + rcx]; or eax, 32; sub eax, 87
    cmp eax, 10; jb Lu_no
    cmp eax, 15; ja Lu_no
Lu_hd:
    shl edx, 4; or edx, eax
    inc ecx; cmp ecx, 4; jb Lu_hx
    add r9, 4
    # Map \u0000 to U+FFFD so NUL-terminated Luma str does not truncate trailing text (#368)
    test edx, edx; jz Lu_fffd
    cmp edx, 0xD800; jb Lu_enc
    cmp edx, 0xE000; jae Lu_enc
    cmp edx, 0xDC00; jae Lu_fffd
    # High surrogate 0xD800..0xDBFF: check for following \uDC00..\uDFFF
    lea rcx, [r9 + 6]; cmp rcx, r13; ja Lu_fffd
    cmp byte ptr [r9], 92; jne Lu_fffd
    cmp byte ptr [r9 + 1], 117; jne Lu_fffd
    xor r10d, r10d; mov ecx, 2
Lu_hx2:
    movzx eax, byte ptr [r9 + rcx]
    sub eax, 48; cmp eax, 9; jbe Lu_hd2
    movzx eax, byte ptr [r9 + rcx]; or eax, 32; sub eax, 87
    cmp eax, 10; jb Lu_fffd
    cmp eax, 15; ja Lu_fffd
Lu_hd2:
    shl r10d, 4; or r10d, eax
    inc ecx; cmp ecx, 6; jb Lu_hx2
    lea eax, [r10 - 0xDC00]; cmp eax, 0x3FF; ja Lu_fffd
    add r9, 6
    sub edx, 0xD800; shl edx, 10
    lea edx, [rdx + rax + 0x10000]
    mov eax, edx; shr eax, 18; or eax, 0xF0; mov byte ptr [r8], al; inc r8
    mov eax, edx; shr eax, 12; and eax, 0x3F; or eax, 0x80; mov byte ptr [r8], al; inc r8
    mov eax, edx; shr eax, 6;  and eax, 0x3F; or eax, 0x80; mov byte ptr [r8], al; inc r8
    mov eax, edx; and eax, 0x3F; or eax, 0x80; mov byte ptr [r8], al; inc r8
    jmp Lu_l
Lu_fffd:
    mov edx, 0xFFFD
Lu_enc:
    cmp edx, 0x80; jae Lu_u2
    mov byte ptr [r8], dl; inc r8; jmp Lu_l
Lu_u2:
    cmp edx, 0x800; jae Lu_u3
    mov eax, edx; shr eax, 6; or eax, 0xC0; mov byte ptr [r8], al; inc r8
    mov eax, edx; and eax, 0x3F; or eax, 0x80; mov byte ptr [r8], al; inc r8
    jmp Lu_l
Lu_u3:
    mov eax, edx; shr eax, 12; or eax, 0xE0; mov byte ptr [r8], al; inc r8
    mov eax, edx; shr eax, 6; and eax, 0x3F; or eax, 0x80; mov byte ptr [r8], al; inc r8
    mov eax, edx; and eax, 0x3F; or eax, 0x80; mov byte ptr [r8], al; inc r8
    jmp Lu_l
Lu_put:
    mov byte ptr [r8], al; inc r8; jmp Lu_l
Lu_done:
    mov byte ptr [r8], 0
    mov rax, rbx
    pop r14; pop r13; pop r12; pop rbx; ret
Lu_no:
    xor eax, eax
    pop r14; pop r13; pop r12; pop rbx; ret

# Lj_arr_elem(rdi=p, rsi=end, rdx=target_idx) -> rax=start(or 0), rdx=end, rcx=count
Lj_arr_elem:
    push rbx; push r12; push r13; push r14
    mov r12, rsi; mov r13, rdx; xor r14d, r14d
    call Lj_skip_ws; mov rdi, rax
    cmp rdi, r12; jae Lae_bad
    cmp byte ptr [rdi], 91; jne Lae_bad
    inc rdi; mov rsi, r12; call Lj_skip_ws; mov rdi, rax
    cmp rdi, r12; jae Lae_bad
    cmp byte ptr [rdi], 93; je Lae_end
Lae_l:
    mov rsi, r12; call Lj_skip_ws; mov rbx, rax; mov rdi, rax
    mov rsi, r12; xor edx, edx; xor ecx, ecx; call Lj_skip_val
    test rax, rax; jz Lae_bad
    cmp r14, r13; je Lae_hit
    inc r14
    mov rdi, rax; mov rsi, r12; call Lj_skip_ws; mov rdi, rax
    cmp rdi, r12; jae Lae_bad
    cmp byte ptr [rdi], 93; je Lae_end
    cmp byte ptr [rdi], 44; jne Lae_bad
    inc rdi; jmp Lae_l
Lae_hit:
    mov rdx, rax; mov rax, rbx; mov rcx, r14
    pop r14; pop r13; pop r12; pop rbx; ret
Lae_end:
    xor eax, eax; xor edx, edx; mov rcx, r14
    pop r14; pop r13; pop r12; pop rbx; ret
Lae_bad:
    xor eax, eax; xor edx, edx; mov rcx, -1
    pop r14; pop r13; pop r12; pop rbx; ret

# ============================================================================
# Operations
# ============================================================================
Lj_op_validate:
    mov rdi, qword ptr [rbp - 56]
    mov rsi, qword ptr [rbp - 104]
    mov edx, 1; xor ecx, ecx
    call Lj_skip_val
    test rax, rax; jz Lj_ret0
    mov rdi, rax; mov rsi, qword ptr [rbp - 104]; call Lj_skip_ws
    cmp rax, qword ptr [rbp - 104]
    sete al; movzx eax, al
    jmp Lj_exit

Lj_op_has:
    mov rdi, qword ptr [rbp - 64]; call Lj_strlen; mov rcx, rax
    mov rdi, qword ptr [rbp - 56]; mov rsi, qword ptr [rbp - 104]; mov rdx, qword ptr [rbp - 64]
    call Lj_find_key
    test rax, rax; setne al; movzx eax, al
    jmp Lj_exit

Lj_op_getstr:
    mov r12, qword ptr [rbp - 80]
    mov qword ptr [r12], 0; mov qword ptr [r12 + 8], 0
    mov rdi, qword ptr [rbp - 64]; call Lj_strlen; mov rcx, rax
    mov rdi, qword ptr [rbp - 56]; mov rsi, qword ptr [rbp - 104]; mov rdx, qword ptr [rbp - 64]
    call Lj_find_key
    test rax, rax; jz Lj_ret_opt
    mov rdi, rax; mov rsi, rdx; mov rdx, qword ptr [rbp - 88]
    call Lj_unescape_str
    test rax, rax; jz Lj_ret_opt
    mov qword ptr [r12], 1; mov qword ptr [r12 + 8], rax
    jmp Lj_ret_opt

Lj_op_getint:
    mov r12, qword ptr [rbp - 80]
    mov qword ptr [r12], 0; mov qword ptr [r12 + 8], 0
    mov rdi, qword ptr [rbp - 64]; call Lj_strlen; mov rcx, rax
    mov rdi, qword ptr [rbp - 56]; mov rsi, qword ptr [rbp - 104]; mov rdx, qword ptr [rbp - 64]
    call Lj_find_key
    test rax, rax; jz Lj_ret_opt
    mov r10, rax                    # p
    mov r11, rdx                    # vend
    xor r8d, r8d                    # neg
    cmp byte ptr [r10], 45; jne Lgi_d0
    mov r8d, 1; inc r10; cmp r10, r11; jae Lj_ret_opt
Lgi_d0:
    cmp r10, r11; jae Lj_ret_opt
    xor r9d, r9d
    mov rbx, 0x7FFFFFFFFFFFFFFF
    add rbx, r8                     # max magnitude: INT64_MAX (pos) or 2^63 (neg) (#91)
    mov r13d, 10
Lgi_l:
    cmp r10, r11; jae Lgi_ok
    movzx ecx, byte ptr [r10]; inc r10
    sub ecx, 48; cmp ecx, 9; ja Lj_ret_opt
    mov rax, r9
    mul r13                         # rdx:rax = acc * 10 (unsigned)
    test rdx, rdx; jnz Lj_ret_opt
    add rax, rcx
    jc Lj_ret_opt
    cmp rax, rbx; ja Lj_ret_opt
    mov r9, rax
    jmp Lgi_l
Lgi_ok:
    test r8d, r8d; jz 1f; neg r9
1:  mov qword ptr [r12], 1; mov qword ptr [r12 + 8], r9
    jmp Lj_ret_opt

Lj_op_getfloat:
    mov r12, qword ptr [rbp - 80]
    mov qword ptr [r12], 0; mov qword ptr [r12 + 8], 0
    mov rdi, qword ptr [rbp - 64]; call Lj_strlen; mov rcx, rax
    mov rdi, qword ptr [rbp - 56]; mov rsi, qword ptr [rbp - 104]; mov rdx, qword ptr [rbp - 64]
    call Lj_find_key
    test rax, rax; jz Lj_ret_opt
    xor r8d, r8d                    # neg
    cmp byte ptr [rax], 45; jne Lgf_d0
    mov r8d, 1; inc rax; cmp rax, rdx; jae Lj_ret_opt
Lgf_d0:
    movzx ecx, byte ptr [rax]; sub ecx, 48; cmp ecx, 9; ja Lj_ret_opt
    xor r9d, r9d                    # mant
    xor r10d, r10d                  # sig
    xor r11d, r11d                  # exp10
    xor ebx, ebx                    # in_frac
Lgf_l:
    cmp rax, rdx; jae Lgf_sc
    movzx ecx, byte ptr [rax]
    cmp cl, 46; jne Lgf_ce
    test ebx, ebx; jnz Lj_ret_opt
    mov ebx, 1; inc rax; jmp Lgf_l
Lgf_ce:
    mov esi, ecx; or esi, 32; cmp sil, 101; je Lgf_ex
    sub ecx, 48; cmp ecx, 9; ja Lj_ret_opt
    inc rax
    cmp r10d, 18; jae Lgf_ext
    imul r9, r9, 10; add r9, rcx; inc r10d
    test ebx, ebx; jz Lgf_l
    dec r11; jmp Lgf_l
Lgf_ext:
    test ebx, ebx; jnz Lgf_l
    inc r11; jmp Lgf_l
Lgf_ex:
    inc rax; cmp rax, rdx; jae Lj_ret_opt
    xor r13d, r13d
    movzx ecx, byte ptr [rax]
    cmp cl, 43; je Lgf_es
    cmp cl, 45; jne Lgf_ed
    mov r13d, 1
Lgf_es:
    inc rax
Lgf_ed:
    xor r14d, r14d
Lgf_el:
    cmp rax, rdx; jae Lgf_ea
    movzx ecx, byte ptr [rax]; inc rax
    sub ecx, 48; cmp ecx, 9; ja Lj_ret_opt
    imul r14, r14, 10; add r14, rcx; jmp Lgf_el
Lgf_ea:
    test r13d, r13d; jz 1f; sub r11, r14; jmp Lgf_sc
1:  add r11, r14
Lgf_sc:
    cvtsi2sd xmm0, r9
    test r11, r11; jz Lgf_sn
    mov eax, 10; cvtsi2sd xmm2, eax
    cmp r11, 0; jl Lgf_ne
Lgf_pl:
    mulsd xmm0, xmm2; dec r11; jnz Lgf_pl; jmp Lgf_sn
Lgf_ne:
    neg r11
Lgf_nl:
    divsd xmm0, xmm2; dec r11; jnz Lgf_nl
Lgf_sn:
    movq rax, xmm0
    test r8d, r8d; jz 2f
    mov rcx, 0x8000000000000000; xor rax, rcx
2:  mov qword ptr [r12], 1; mov qword ptr [r12 + 8], rax
    jmp Lj_ret_opt

Lj_op_getbool:
    mov r12, qword ptr [rbp - 80]
    mov qword ptr [r12], 0; mov qword ptr [r12 + 8], 0
    mov rdi, qword ptr [rbp - 64]; call Lj_strlen; mov rcx, rax
    mov rdi, qword ptr [rbp - 56]; mov rsi, qword ptr [rbp - 104]; mov rdx, qword ptr [rbp - 64]
    call Lj_find_key
    test rax, rax; jz Lj_ret_opt
    sub rdx, rax
    cmp rdx, 4; jne Lgb_f
    cmp byte ptr [rax], 116; jne Lj_ret_opt
    mov qword ptr [r12], 1; mov qword ptr [r12 + 8], 1
    jmp Lj_ret_opt
Lgb_f:
    cmp rdx, 5; jne Lj_ret_opt
    cmp byte ptr [rax], 102; jne Lj_ret_opt
    mov qword ptr [r12], 1; mov qword ptr [r12 + 8], 0
    jmp Lj_ret_opt

Lj_op_getraw:
    mov r12, qword ptr [rbp - 80]
    mov qword ptr [r12], 0; mov qword ptr [r12 + 8], 0
    mov rdi, qword ptr [rbp - 64]; call Lj_strlen; mov rcx, rax
    mov rdi, qword ptr [rbp - 56]; mov rsi, qword ptr [rbp - 104]; mov rdx, qword ptr [rbp - 64]
    call Lj_find_key
    test rax, rax; jz Lj_ret_opt
Lj_copy_slice:
    mov r13, rax; mov r14, rdx; sub r14, rax
    lea rdi, [r14 + 1]; call qword ptr [rbp - 88]
    mov rbx, rax
    mov rdi, rbx; mov rsi, r13; mov rdx, r14; call Lj_memcpy
    mov byte ptr [rbx + r14], 0
    mov r12, qword ptr [rbp - 80]
    mov qword ptr [r12], 1; mov qword ptr [r12 + 8], rbx
    jmp Lj_ret_opt

Lj_op_getpath:
    mov r12, qword ptr [rbp - 80]
    mov qword ptr [r12], 0; mov qword ptr [r12 + 8], 0
    mov rdi, qword ptr [rbp - 64]; call Lj_strlen
    mov r13, qword ptr [rbp - 64]   # pcur
    lea r14, [r13 + rax]            # pend
    mov r15, qword ptr [rbp - 56]   # cstart
    mov rbx, qword ptr [rbp - 104]  # cend
Lgp_seg:
    cmp r13, r14; jae Lgp_leaf
    mov rax, r13
Lgp_dot:
    cmp rax, r14; jae Lgp_hv
    cmp byte ptr [rax], 46; je Lgp_hv
    inc rax; jmp Lgp_dot
Lgp_hv:
    mov rcx, rax; sub rcx, r13      # seg_len
    test rcx, rcx; jz Lj_ret_opt
    mov r8, rax; cmp r8, r14; jae 1f; inc r8
1:  push r8; push rcx
    mov rdi, r15; mov rsi, rbx; call Lj_skip_ws; mov rdi, rax
    pop rcx; pop r8
    cmp rdi, rbx; jae Lj_ret_opt
    movzx eax, byte ptr [rdi]
    cmp al, 123; je Lgp_obj
    cmp al, 91; jne Lj_ret_opt
    xor edx, edx; xor r9d, r9d
    mov r10, 0x0CCCCCCCCCCCCCCC     # INT64_MAX / 10 (#91)
Lgp_pi:
    cmp r9, rcx; jae Lgp_ai
    movzx eax, byte ptr [r13 + r9]; sub eax, 48; cmp eax, 9; ja Lj_ret_opt
    cmp rdx, r10; ja Lj_ret_opt
    imul rdx, rdx, 10; add rdx, rax
    js Lj_ret_opt
    inc r9; jmp Lgp_pi
Lgp_ai:
    mov r13, r8; mov rsi, rbx; call Lj_arr_elem
    test rax, rax; jz Lj_ret_opt
    mov r15, rax; mov rbx, rdx; jmp Lgp_seg
Lgp_obj:
    mov rdx, r13; mov r13, r8; mov rsi, rbx; call Lj_find_key
    test rax, rax; jz Lj_ret_opt
    mov r15, rax; mov rbx, rdx; jmp Lgp_seg
Lgp_leaf:
    mov rdi, r15; mov rsi, rbx; call Lj_skip_ws
    cmp rax, rbx; jae Lj_ret_opt
    mov r15, rax
    mov rdi, rax; mov rsi, rbx; xor edx, edx; xor ecx, ecx
    call Lj_skip_val
    test rax, rax; jz Lj_ret_opt
    mov rbx, rax
    mov rax, r15
    cmp byte ptr [rax], 34; jne Lgp_raw
    mov rdi, rax; mov rsi, rbx; mov rdx, qword ptr [rbp - 88]
    call Lj_unescape_str
    test rax, rax; jz Lj_ret_opt
    mov qword ptr [r12], 1; mov qword ptr [r12 + 8], rax
    jmp Lj_ret_opt
Lgp_raw:
    mov rdx, rbx; jmp Lj_copy_slice

Lj_op_arrlen:
    mov rdi, qword ptr [rbp - 56]; mov rsi, qword ptr [rbp - 104]; mov rdx, -1
    call Lj_arr_elem
    mov rax, rcx
    jmp Lj_exit

Lj_op_arrget:
    mov r12, qword ptr [rbp - 80]
    mov qword ptr [r12], 0; mov qword ptr [r12 + 8], 0
    mov rdx, qword ptr [rbp - 64]
    cmp rdx, 0; jl Lj_ret_opt
    mov rdi, qword ptr [rbp - 56]; mov rsi, qword ptr [rbp - 104]
    call Lj_arr_elem
    test rax, rax; jz Lj_ret_opt
    jmp Lj_copy_slice

Lj_op_stringify:
    mov r12, qword ptr [rbp - 56]   # p
    mov r13, qword ptr [rbp - 104]  # end
    xor r14d, r14d                  # extra
Lsf_c:
    lea rax, [r12 + 16]; cmp rax, r13; ja Lsf_sc
    movdqu xmm0, xmmword ptr [r12]
    movdqa xmm1, xmm0; pcmpeqb xmm1, xmm13
    movdqa xmm2, xmm0; pcmpeqb xmm2, xmm14
    movdqa xmm3, xmm0; pminub xmm3, xmm15; pcmpeqb xmm3, xmm0
    por xmm1, xmm2; por xmm1, xmm3
    pmovmskb eax, xmm1; test eax, eax; jnz Lsf_sc16
    add r12, 16; jmp Lsf_c
Lsf_sc16:
    mov ecx, 16
Lsf_16l:
    movzx eax, byte ptr [r12]; inc r12
    cmp al, 34; je 1f; cmp al, 92; je 1f; cmp al, 32; jae 2f
    cmp al, 10; je 1f; cmp al, 13; je 1f; cmp al, 9; je 1f; cmp al, 8; je 1f; cmp al, 12; je 1f
    add r14, 5; jmp 2f
1:  inc r14
2:  dec ecx; jnz Lsf_16l
    jmp Lsf_c
Lsf_sc:
    cmp r12, r13; jae Lsf_al
    movzx eax, byte ptr [r12]; inc r12
    cmp al, 34; je 3f; cmp al, 92; je 3f; cmp al, 32; jae Lsf_sc
    cmp al, 10; je 3f; cmp al, 13; je 3f; cmp al, 9; je 3f; cmp al, 8; je 3f; cmp al, 12; je 3f
    add r14, 5; jmp Lsf_sc
3:  inc r14; jmp Lsf_sc
Lsf_al:
    mov rdi, qword ptr [rbp - 96]; add rdi, r14; add rdi, 3
    call qword ptr [rbp - 88]
    mov rbx, rax                    # out_base
    mov byte ptr [rax], 34
    lea r8, [rax + 1]
    test r14, r14; jnz Lsf_ee
    mov rdi, r8; mov rsi, qword ptr [rbp - 56]; mov rdx, qword ptr [rbp - 96]; call Lj_memcpy
    mov rax, qword ptr [rbp - 96]
    mov byte ptr [rbx + rax + 1], 34
    mov byte ptr [rbx + rax + 2], 0
    mov rax, rbx; jmp Lj_exit
Lsf_ee:
    mov r12, qword ptr [rbp - 56]
Lsf_el:
    cmp r12, r13; jae Lsf_ed
    movzx eax, byte ptr [r12]; inc r12
    cmp al, 34; je Le_q; cmp al, 92; je Le_bs; cmp al, 32; jae Le_r
    cmp al, 10; je Le_n; cmp al, 13; je Le_cr; cmp al, 9; je Le_t; cmp al, 8; je Le_b; cmp al, 12; je Le_f
    mov byte ptr [r8], 92; mov byte ptr [r8 + 1], 117
    mov byte ptr [r8 + 2], 48; mov byte ptr [r8 + 3], 48
    mov ecx, eax; shr ecx, 4; add ecx, 48; cmp cl, 57; jbe 4f; add cl, 39
4:  mov byte ptr [r8 + 4], cl
    and eax, 15; add eax, 48; cmp al, 57; jbe 5f; add al, 39
5:  mov byte ptr [r8 + 5], al; add r8, 6; jmp Lsf_el
Le_q:  mov byte ptr [r8], 92; inc r8; mov al, 34;  jmp Le_r
Le_bs: mov byte ptr [r8], 92; inc r8; mov al, 92;  jmp Le_r
Le_n:  mov byte ptr [r8], 92; inc r8; mov al, 110; jmp Le_r
Le_cr: mov byte ptr [r8], 92; inc r8; mov al, 114; jmp Le_r
Le_t:  mov byte ptr [r8], 92; inc r8; mov al, 116; jmp Le_r
Le_b:  mov byte ptr [r8], 92; inc r8; mov al, 98;  jmp Le_r
Le_f:  mov byte ptr [r8], 92; inc r8; mov al, 102
Le_r:  mov byte ptr [r8], al; inc r8; jmp Lsf_el
Lsf_ed:
    mov byte ptr [r8], 34; mov byte ptr [r8 + 1], 0
    mov rax, rbx; jmp Lj_exit

Lj_op_minify:
    mov rdi, qword ptr [rbp - 96]; inc rdi
    call qword ptr [rbp - 88]
    mov rbx, rax; mov r8, rax
    # Reload xmm13 ('"') and xmm14 ('\\') after allocator call (#618-safe)
    mov eax, 34; movd xmm13, eax; punpcklbw xmm13, xmm13; punpcklwd xmm13, xmm13; pshufd xmm13, xmm13, 0
    mov eax, 92; movd xmm14, eax; punpcklbw xmm14, xmm14; punpcklwd xmm14, xmm14; pshufd xmm14, xmm14, 0
    mov r12, qword ptr [rbp - 56]; mov r13, qword ptr [rbp - 104]
Lmn_l:
    cmp r12, r13; jae Lmn_d
    movzx eax, byte ptr [r12]
    cmp al, 32; je Lmn_sk; cmp al, 10; je Lmn_sk; cmp al, 13; je Lmn_sk; cmp al, 9; je Lmn_sk
    cmp al, 34; je Lmn_str
    mov byte ptr [r8], al; inc r8; inc r12; jmp Lmn_l
Lmn_sk:
    inc r12; jmp Lmn_l
Lmn_str:
    mov byte ptr [r8], al; inc r8; inc r12
Lmn_sl:
    lea rax, [r12 + 16]; cmp rax, r13; ja Lmn_sc
    movdqu xmm0, xmmword ptr [r12]
    movdqa xmm1, xmm0; pcmpeqb xmm1, xmm13
    movdqa xmm2, xmm0; pcmpeqb xmm2, xmm14
    por xmm1, xmm2; pmovmskb eax, xmm1; test eax, eax; jnz Lmn_sc
    movdqu xmmword ptr [r8], xmm0; add r8, 16; add r12, 16; jmp Lmn_sl
Lmn_sc:
    cmp r12, r13; jae Lmn_d
    movzx eax, byte ptr [r12]; inc r12
    mov byte ptr [r8], al; inc r8
    cmp al, 34; je Lmn_l
    cmp al, 92; jne Lmn_sl
    cmp r12, r13; jae Lmn_d
    movzx eax, byte ptr [r12]; inc r12
    mov byte ptr [r8], al; inc r8; jmp Lmn_sl
Lmn_d:
    mov byte ptr [r8], 0; mov rax, rbx; jmp Lj_exit

# op 12: countMatches(ndjson, key, val) -> i64 (SSE2 2-byte prefilter, in-place key compare!)
# Supports empty keys and arbitrarily long keys (#92), full JSON whitespace (#366),
# rejects escaped opening quotes (#371), and shares one candidate verifier (#479).
Lj_op_count:
    mov rdi, qword ptr [rbp - 64]; call Lj_strlen; mov r12, rax # key_len (may be 0 or > 120!)
    mov rdi, qword ptr [rbp - 72]; call Lj_strlen; mov r13, rax # val_len
    mov r14, qword ptr [rbp - 64]   # key_ptr
    lea rbx, [r12 + 2]              # nlen = key_len + 2
    lea r15, [rbx - 1]              # nlen - 1 = key_len + 1
    mov eax, 34                     # when key_len == 0, quoted[1] is closing '"'
    test r12, r12; jz 1f
    movzx eax, byte ptr [r14]       # key[0]
1:  movd xmm11, eax; punpcklbw xmm11, xmm11; punpcklwd xmm11, xmm11; pshufd xmm11, xmm11, 0

    mov r8, qword ptr [rbp - 56]    # p
    mov r9, qword ptr [rbp - 104]   # s_end
    xor r10d, r10d                  # count = 0
    cmp qword ptr [rbp - 96], rbx; jb Ljc_done
    mov r11, r9; sub r11, rbx       # last valid start
    lea rcx, [rbx + 16]
    cmp qword ptr [rbp - 96], rcx; jb Ljc_t
    mov rcx, r11; sub rcx, 16       # vec_lim (guaranteed >= s)
Ljc_v:
    cmp r8, rcx; ja Ljc_t
    movdqu xmm0, xmmword ptr [r8 + 1]
    movdqu xmm1, xmmword ptr [r8 + r15]
    pcmpeqb xmm0, xmm11
    pcmpeqb xmm1, xmm13
    pand xmm0, xmm1
    pmovmskb edx, xmm0
    test edx, edx; jz Ljc_vn
Ljc_vc:
    bsf eax, edx
    lea rdi, [r8 + rax]
    push rdx
    call Ljc_check_cand
    pop rdx
    lea eax, [edx - 1]; and edx, eax; jnz Ljc_vc
Ljc_vn:
    add r8, 16; jmp Ljc_v

Ljc_t:
    cmp r8, r11; ja Ljc_done
    cmp byte ptr [r8], 34; jne Ljc_tn
    mov rdi, r8
    call Ljc_check_cand
Ljc_tn:
    inc r8; jmp Ljc_t

# Shared candidate verifier: rdi=cand (at opening '"'), increments r10 on match.
# Preserves rbx, rcx, r8..r15.
Ljc_check_cand:
    cmp byte ptr [rdi], 34; jne Ljc_ck_ret
    cmp byte ptr [rdi + r15], 34; jne Ljc_ck_ret
    # Reject escaped opening quote (e.g. my\"state) without reading before ndjson (#371)
    cmp rdi, qword ptr [rbp - 56]; jbe Ljc_ck_kcmp
    cmp byte ptr [rdi - 1], 92; je Ljc_ck_ret
Ljc_ck_kcmp:
    xor esi, esi
Ljc_ck_kl:
    cmp rsi, r12; jae Ljc_ck_kh
    mov al, byte ptr [rdi + rsi + 1]
    cmp al, byte ptr [r14 + rsi]; jne Ljc_ck_ret
    inc rsi; jmp Ljc_ck_kl
Ljc_ck_kh:
    add rdi, rbx
Ljc_ck_ws1:
    cmp rdi, r9; jae Ljc_ck_ret
    mov al, byte ptr [rdi]
    cmp al, 32; je 1f; cmp al, 9; je 1f; cmp al, 10; je 1f; cmp al, 13; jne 2f
1:  inc rdi; jmp Ljc_ck_ws1
2:  cmp al, 58; jne Ljc_ck_ret
    inc rdi
Ljc_ck_ws2:
    cmp rdi, r9; jae Ljc_ck_ret
    mov al, byte ptr [rdi]
    cmp al, 32; je 3f; cmp al, 9; je 3f; cmp al, 10; je 3f; cmp al, 13; jne 4f
3:  inc rdi; jmp Ljc_ck_ws2
4:  xor edx, edx                    # is_quoted
    cmp al, 34; jne 5f
    mov edx, 1; inc rdi
5:  lea rax, [rdi + r13]; cmp rax, r9; ja Ljc_ck_ret
    push rcx
    mov rsi, qword ptr [rbp - 72]
    xor ecx, ecx
Ljc_ck_vl:
    cmp rcx, r13; jae Ljc_ck_ve
    mov al, byte ptr [rdi + rcx]
    cmp al, byte ptr [rsi + rcx]; jne Ljc_ck_pop_ret
    inc rcx; jmp Ljc_ck_vl
Ljc_ck_ve:
    pop rcx
    lea rax, [rdi + r13]
    test edx, edx; jz Ljc_ck_vr
    cmp rax, r9; jae Ljc_ck_ret
    cmp byte ptr [rax], 34; jne Ljc_ck_ret
    inc r10; ret
Ljc_ck_vr:
    # Raw value must be non-empty (#366) and followed by delimiter
    test r13, r13; jz Ljc_ck_ret
    cmp rax, r9; jae Ljc_ck_vi
    mov al, byte ptr [rax]
    cmp al, 44; je Ljc_ck_vi; cmp al, 125; je Ljc_ck_vi; cmp al, 93; je Ljc_ck_vi; cmp al, 32; jbe Ljc_ck_vi
    ret
Ljc_ck_vi:
    inc r10
Ljc_ck_ret:
    ret
Ljc_ck_pop_ret:
    pop rcx
    ret

Ljc_done:
    mov rax, r10; jmp Lj_exit

Lj_ret_opt:
    mov rax, qword ptr [rbp - 80]; jmp Lj_exit
Lj_ret0:
    xor eax, eax
Lj_exit:
    add rsp, 64
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret
