# compiler/backend/x86_64/modules/rt_str_collections.inc — Runtime: str ops, Vec, Map, Set & SB
.Lrt_str_len_start:
    xor eax, eax
1:  cmp byte ptr [rdi + rax], 0
    je 2f
    inc rax
    jmp 1b
2:  ret
.Lrt_str_len_end:

# Scan the first 16 bytes without rounding the pointer down. If fewer
# than 16 bytes remain on this 4 KiB page, use byte loads to the boundary.
# The next aligned block can overlap the first one by up to 15 bytes.
.macro X64_STR_LEN_PREFIX
    push rdx
    mov rdx, rdi
    mov eax, edi
    and eax, 4095
    cmp eax, 4080
    jbe 2f
1:  cmp byte ptr [rdx], 0
    je 4f
    inc rdx
    test dl, 15
    jnz 1b
2:  pxor xmm0, xmm0
    movups xmm1, xmmword ptr [rdx]
    pcmpeqb xmm0, xmm1
    pmovmskb eax, xmm0
    test eax, eax
    jnz 3f
    add rdx, 16
    and rdx, -16
    test dl, 63
    jnz 2b
.endm

.Lhost_str_len:
    X64_STR_LEN_PREFIX
    # Reduce four aligned blocks to one zero test. Only revisit the line
    # containing a NUL to find the exact byte. Never cross a page boundary.
    pxor xmm1, xmm1
5:  movaps xmm0, xmmword ptr [rdx]
    movaps xmm2, xmmword ptr [rdx + 32]
    pminub xmm0, xmmword ptr [rdx + 16]
    pminub xmm2, xmmword ptr [rdx + 48]
    pminub xmm0, xmm2
    pcmpeqb xmm0, xmm1
    pmovmskb eax, xmm0
    test eax, eax
    jnz 2b
    add rdx, 64
    jmp 5b
3:  bsf eax, eax
    add rdx, rax
4:  mov rax, rdx
    sub rax, rdi
    pop rdx
    ret
.Lhost_str_len_end:

# Linux x86_64 strlen with one-time CPUID-dispatched 128B/iter AVX2 fast path for >= 64B strings.
# Preserves general-purpose registers except rax, like .Lhost_str_len.
.Llin_str_len_avx2:
    X64_STR_LEN_PREFIX
    # Reached 64B alignment. Check the cached CPUID AVX2 flag.
.Llsl_avx2_bss:
    lea rax, [rip + 0]                      # patched -> cg_avx2_bss_off
    cmp byte ptr [rax], 2
    je 6f
    cmp byte ptr [rax], 1
    je 5f
    push rbx
    push rcx
    push rdx
    push r8
    mov r8, rax
    xor eax, eax
    cpuid
    cmp eax, 7
    jb 7f
    mov eax, 1
    cpuid
    and ecx, 0x18000000
    cmp ecx, 0x18000000
    jne 7f
    xor ecx, ecx
    xgetbv
    and eax, 6
    cmp eax, 6
    jne 7f
    mov eax, 7
    xor ecx, ecx
    cpuid
    test ebx, 0x20
    jz 7f
    mov byte ptr [r8], 2
    jmp 8f
7:  mov byte ptr [r8], 1
8:  movzx eax, byte ptr [r8]
    pop r8
    pop rdx
    pop rcx
    pop rbx
    cmp eax, 2
    je 6f
5:  pxor xmm1, xmm1
51: movaps xmm0, xmmword ptr [rdx]
    movaps xmm2, xmmword ptr [rdx + 32]
    pminub xmm0, xmmword ptr [rdx + 16]
    pminub xmm2, xmmword ptr [rdx + 48]
    pminub xmm0, xmm2
    pcmpeqb xmm0, xmm1
    pmovmskb eax, xmm0
    test eax, eax
    jnz 2b
    add rdx, 64
    jmp 51b
6:  vpxor ymm1, ymm1, ymm1
    test dl, 64
    jz 61f
    vmovdqa ymm0, ymmword ptr [rdx]
    vpminub ymm0, ymm0, ymmword ptr [rdx + 32]
    vpcmpeqb ymm0, ymm0, ymm1
    vpmovmskb eax, ymm0
    test eax, eax
    jnz 62f
    add rdx, 64
61: vmovdqa ymm0, ymmword ptr [rdx]
    vpminub ymm0, ymm0, ymmword ptr [rdx + 32]
    vmovdqa ymm2, ymmword ptr [rdx + 64]
    vpminub ymm2, ymm2, ymmword ptr [rdx + 96]
    vpminub ymm0, ymm0, ymm2
    vpcmpeqb ymm0, ymm0, ymm1
    vpmovmskb eax, ymm0
    test eax, eax
    jnz 62f
    add rdx, 128
    jmp 61b
62: vzeroupper
    jmp 2b
3:  bsf eax, eax
    add rdx, rax
4:  mov rax, rdx
    sub rax, rdi
    pop rdx
    ret
.Llin_str_len_avx2_end:

# __rt_str_concat(rdi=s1, rsi=s2) -> rax=new NUL-terminated str
.Lrt_str_concat_start:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
1:  cmp byte ptr [r12 + rbx], 0
    je 2f
    inc rbx
    jmp 1b
2:  xor r14d, r14d
3:  cmp byte ptr [r13 + r14], 0
    je 4f
    inc r14
    jmp 3b
4:  lea rdi, [rbx + r14 + 1]
    .byte 0xE8; .long 0
.Lsc_p_alloc:
    mov rdi, rax
    mov rsi, r12
    mov rcx, rbx
    call .Lsc_copy
    lea rdi, [rax + rbx]
    mov rsi, r13
    lea rcx, [r14 + 1]               # include trailing NUL
    call .Lsc_copy
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# Short byte copies use overlapping ends within [src, src + length).
.Lsc_copy:
    cmp rcx, 8
    jb 2f
    cmp rcx, 16
    ja 3f
    mov rdx, qword ptr [rsi]
    mov r8, qword ptr [rsi + rcx - 8]
    mov qword ptr [rdi], rdx
    mov qword ptr [rdi + rcx - 8], r8
    ret
2:  cmp rcx, 4
    jb 4f
    mov edx, dword ptr [rsi]
    mov r8d, dword ptr [rsi + rcx - 4]
    mov dword ptr [rdi], edx
    mov dword ptr [rdi + rcx - 4], r8d
    ret
3:  cmp rcx, 32
    ja 4f
    movups xmm0, xmmword ptr [rsi]
    movups xmm1, xmmword ptr [rsi + rcx - 16]
    movups xmmword ptr [rdi], xmm0
    movups xmmword ptr [rdi + rcx - 16], xmm1
    ret
4:  rep movsb
    ret
.Lrt_str_concat_end:

# __rt_str_slice(rdi=s, rsi=start, rdx=end) -> rax=new str (or 0 with rdx=bad_idx, rcx=len on OOB)
.Lrt_str_slice_start:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    .byte 0xE8; .long 0
.Lss_p_len:
    mov rbx, rax                            # len
    cmp r13, rbx
    ja .Lss_bad_start
    cmp r14, rbx
    ja .Lss_bad_end
    cmp r13, r14
    ja .Lss_bad_start
    mov rcx, r14
    sub rcx, r13                            # slice_len
    push rcx
    lea rdi, [rcx + 1]
    .byte 0xE8; .long 0
.Lss_p_alloc:
    pop rcx
    mov rdx, rax
    mov rdi, rax
    lea rsi, [r12 + r13]
    rep movsb
    mov byte ptr [rdi], 0
    mov rax, rdx
    jmp .Lss_out
.Lss_bad_start:
    mov rdx, r13
    mov rcx, rbx
    xor eax, eax
    jmp .Lss_out
.Lss_bad_end:
    mov rdx, r14
    mov rcx, rbx
    xor eax, eax
.Lss_out:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lrt_str_slice_end:

# __rt_str_starts(rdi=s, rsi=pfx) -> rax=0/1
.Lrt_str_starts_start:
1:  mov dl, byte ptr [rsi]
    test dl, dl
    jz 2f
    cmp byte ptr [rdi], dl
    jne 3f
    inc rdi
    inc rsi
    jmp 1b
2:  mov eax, 1
    ret
3:  xor eax, eax
    ret
.Lrt_str_starts_end:

# __rt_str_ends(rdi=s, rsi=sfx) -> rax=0/1
.Lrt_str_ends_start:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    .byte 0xE8; .long 0
.Lse_p_len1:
    mov rbx, rax
    mov rdi, r13
    .byte 0xE8; .long 0
.Lse_p_len2:
    cmp rax, rbx
    ja 3f
    sub rbx, rax
    lea rdi, [r12 + rbx]
    mov rsi, r13
1:  mov dl, byte ptr [rsi]
    test dl, dl
    jz 2f
    cmp byte ptr [rdi], dl
    jne 3f
    inc rdi
    inc rsi
    jmp 1b
2:  mov eax, 1
    jmp 4f
3:  xor eax, eax
4:  pop r13
    pop r12
    pop rbx
    ret
.Lrt_str_ends_end:

# __rt_{i64,u64}_to_str(rdi=value) -> rax=str
# Format backwards in the arena. One block fits 14 decimal digits,
# a sign and a terminator. Two blocks fit any i64 or u64.
.macro X64_INT_TO_STR signed, alloc_site
    push rdi
    mov rcx, rdi
.if \signed
    test rcx, rcx
    jns 1f
    neg rcx                                 # unsigned magnitude also fits for MIN
.endif
1:  mov rax, 100000000000000
    cmp rcx, rax
    mov edi, 16
    jb 2f
    mov edi, 32
2:  .byte 0xE8; .long 0
\alloc_site:
    pop r8
    dec rdi                                 # arena cursor just beyond our allocation
    mov byte ptr [rdi], 0
    mov rax, rcx
    mov r9, 0xCCCCCCCCCCCCCCCD
3:  mov rcx, rax
    mul r9
    shr rdx, 3                              # quotient = high64(value * ceil(2^67 / 10)) >> 3
    lea rax, [rdx + rdx*4]
    add eax, eax
    sub ecx, eax
    add cl, '0'
    dec rdi
    mov byte ptr [rdi], cl
    mov rax, rdx
    test rax, rax
    jnz 3b
.if \signed
    test r8, r8
    jns 4f
    dec rdi
    mov byte ptr [rdi], '-'
.endif
4:  mov rax, rdi
    ret
.endm

.Lrt_i64_to_str_start:
    X64_INT_TO_STR 1, .Li2s_p_alloc
.Lrt_i64_to_str_end:

.Lrt_u64_to_str_start:
    X64_INT_TO_STR 0, .Lu2s_p_alloc
.Lrt_u64_to_str_end:

# __rt_f64_to_str(rdi=f64_bits) -> rax=str: exact shortest round-trip decimal via 18-limb Dragon4 (#247, #738)
.Lrt_f64_to_str_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 776                            # 5*8 + 776 = 816 (16B aligned, < 4096B Win64 guard)
    # Stack frame: [0..143]=R, [144..287]=S, [288..431]=Mp, [432..575]=Mm, [576..719]=T,
    #              [720..751]=digits, [752]=result_base, [760]=is_even, [768]=k
    mov r15, rdi                            # save f64_bits across HELPER_STR_ALLOC
    mov edi, 48
    .byte 0xE8; .long 0                     # call HELPER_STR_ALLOC
.Lf2s_p_alloc:
    mov qword ptr [rsp + 752], rax          # save result str base
    mov r12, rax                            # dst cursor
    mov rax, r15
    mov rcx, rax
    shr rcx, 52
    and ecx, 0x7FF
    cmp ecx, 0x7FF
    jne .Lf2s_finite
    mov rdx, rax
    shl rdx, 12
    test rdx, rdx
    jz .Lf2s_inf
    mov dword ptr [r12], 0x004E614E         # "NaN"
    add r12, 3
    jmp .Lf2s_done
.Lf2s_inf:
    test rax, rax
    jns 1f
    mov byte ptr [r12], '-'
    inc r12
1:  mov dword ptr [r12], 0x69666E49         # "Infi"
    mov dword ptr [r12 + 4], 0x7974696E     # "nity"
    add r12, 8
    jmp .Lf2s_done
.Lf2s_finite:
    mov rcx, rax
    shl rcx, 1
    jz .Lf2s_zero
    test rax, rax
    jns 2f
    mov byte ptr [r12], '-'
    inc r12
    btr rax, 63
2:  mov rcx, rax
    shr rcx, 52                             # E in 0..2046
    mov rdx, 0x000FFFFFFFFFFFFF
    and rax, rdx                            # M (52-bit mantissa)
    xor r15d, r15d                          # unequal = 0
    test ecx, ecx
    jnz .Lf2s_norm
    mov r13, rax                            # subnormal: f = M
    mov r14d, -1074                         # e = -1074
    jmp .Lf2s_have_fe
.Lf2s_norm:
    test rax, rax
    jnz 3f
    cmp ecx, 1
    jbe 3f
    mov r15d, 1                             # power-of-two boundary (E > 1, M == 0)
3:  mov rdx, 0x0010000000000000
    or rax, rdx
    mov r13, rax                            # f = M | (1 << 52)
    mov r14d, ecx
    sub r14d, 1075                          # e = E - 1075
.Lf2s_have_fe:
    mov eax, r13d
    not eax
    and eax, 1
    mov qword ptr [rsp + 760], rax          # is_even = (f & 1) == 0

    # Initialize exact bigints R, S, Mp, Mm (18 qwords = 1152 bits each)
    test r14d, r14d
    js .Lf2s_eneg
    # e >= 0: R = f<<(e+1+unequal), S = 1<<(1+unequal), Mp = 1<<(e+unequal), Mm = 1<<e
    lea rdi, [rsp + 0]
    mov rax, r13
    lea ecx, [r14 + r15 + 1]
    call .Lf2s_set_shl
    lea rdi, [rsp + 144]
    mov eax, 1
    lea ecx, [r15 + 1]
    call .Lf2s_set_shl
    lea rdi, [rsp + 288]
    mov eax, 1
    lea ecx, [r14 + r15]
    call .Lf2s_set_shl
    lea rdi, [rsp + 432]
    mov eax, 1
    mov ecx, r14d
    call .Lf2s_set_shl
    jmp .Lf2s_est_k
.Lf2s_eneg:
    # e < 0: R = f<<(1+unequal), S = 1<<(1+unequal-e), Mp = 1<<unequal, Mm = 1
    lea rdi, [rsp + 0]
    mov rax, r13
    lea ecx, [r15 + 1]
    call .Lf2s_set_shl
    lea rdi, [rsp + 144]
    mov eax, 1
    mov ecx, 1
    add ecx, r15d
    sub ecx, r14d
    call .Lf2s_set_shl
    lea rdi, [rsp + 288]
    mov eax, 1
    mov ecx, r15d
    call .Lf2s_set_shl
    lea rdi, [rsp + 432]
    mov eax, 1
    xor ecx, ecx
    call .Lf2s_set_shl

.Lf2s_est_k:
    # Estimate decimal exponent k = floor((e + bsr(f)) * log10(2))
    bsr rax, r13
    movsxd rcx, r14d
    add rax, rcx
    imul rax, rax, 78913
    sar rax, 18
    mov rbx, rax                            # rbx = k
    test rbx, rbx
    jle .Lf2s_k_le0
    lea rdi, [rsp + 144]
    mov esi, ebx
    call .Lf2s_mul_pow10
    jmp .Lf2s_adj_hi
.Lf2s_k_le0:
    jz .Lf2s_adj_hi
    mov r15d, ebx
    neg r15d
    lea rdi, [rsp + 0];   mov esi, r15d; call .Lf2s_mul_pow10
    lea rdi, [rsp + 288]; mov esi, r15d; call .Lf2s_mul_pow10
    lea rdi, [rsp + 432]; mov esi, r15d; call .Lf2s_mul_pow10

.Lf2s_adj_hi:
    lea rdi, [rsp + 576]
    lea rsi, [rsp + 0]
    lea rdx, [rsp + 288]
    call .Lf2s_add                          # T = R + Mp
    lea rdi, [rsp + 576]
    lea rsi, [rsp + 144]
    call .Lf2s_cmp
    cmp eax, 0
    jg .Lf2s_inc_k
    jl .Lf2s_adj_lo
    cmp qword ptr [rsp + 760], 0
    je .Lf2s_adj_lo
.Lf2s_inc_k:
    lea rdi, [rsp + 144]
    mov esi, 10
    call .Lf2s_mul_u64
    inc rbx
    jmp .Lf2s_adj_hi

.Lf2s_adj_lo:
    lea rdi, [rsp + 576]
    lea rsi, [rsp + 0]
    lea rdx, [rsp + 288]
    call .Lf2s_add                          # T = R + Mp
    lea rdi, [rsp + 576]
    mov esi, 10
    call .Lf2s_mul_u64                      # T = 10 * (R + Mp)
    lea rdi, [rsp + 576]
    lea rsi, [rsp + 144]
    call .Lf2s_cmp
    cmp eax, 0
    jg .Lf2s_gen_init
    jl .Lf2s_dec_k
    cmp qword ptr [rsp + 760], 0
    jne .Lf2s_gen_init
.Lf2s_dec_k:
    lea rdi, [rsp + 0];   mov esi, 10; call .Lf2s_mul_u64
    lea rdi, [rsp + 288]; mov esi, 10; call .Lf2s_mul_u64
    lea rdi, [rsp + 432]; mov esi, 10; call .Lf2s_mul_u64
    dec rbx
    jmp .Lf2s_adj_lo

.Lf2s_gen_init:
    mov qword ptr [rsp + 768], rbx          # save k
    lea r13, [rsp + 720]                    # digits write cursor
.Lf2s_gen_loop:
    lea rdi, [rsp + 0];   mov esi, 10; call .Lf2s_mul_u64
    lea rdi, [rsp + 288]; mov esi, 10; call .Lf2s_mul_u64
    lea rdi, [rsp + 432]; mov esi, 10; call .Lf2s_mul_u64
    xor r14d, r14d                          # q = 0
.Lf2s_div_lp:
    lea rdi, [rsp + 0]
    lea rsi, [rsp + 144]
    call .Lf2s_cmp
    test eax, eax
    js .Lf2s_div_done
    lea rdi, [rsp + 0]
    lea rsi, [rsp + 144]
    call .Lf2s_sub
    inc r14d
    jmp .Lf2s_div_lp
.Lf2s_div_done:
    # low = (R < Mm) || (R == Mm && is_even)
    lea rdi, [rsp + 0]
    lea rsi, [rsp + 432]
    call .Lf2s_cmp
    xor r15d, r15d
    cmp eax, 0
    jl 1f
    jg 2f
    cmp qword ptr [rsp + 760], 0
    je 2f
1:  mov r15d, 1
2:  # high = (R + Mp > S) || (R + Mp == S && is_even)
    lea rdi, [rsp + 576]
    lea rsi, [rsp + 0]
    lea rdx, [rsp + 288]
    call .Lf2s_add
    lea rdi, [rsp + 576]
    lea rsi, [rsp + 144]
    call .Lf2s_cmp
    xor ebx, ebx
    cmp eax, 0
    jg 3f
    jl 4f
    cmp qword ptr [rsp + 760], 0
    je 4f
3:  mov ebx, 1
4:  test r15d, r15d
    jnz .Lf2s_low_set
    test ebx, ebx
    jnz .Lf2s_emit_q1_stop
    lea eax, [r14d + '0']
    mov byte ptr [r13], al
    inc r13
    jmp .Lf2s_gen_loop
.Lf2s_low_set:
    test ebx, ebx
    jz .Lf2s_emit_q_stop
    # Both low & high: compare 2*R vs S (round-to-even on exact midpoint)
    lea rdi, [rsp + 576]
    lea rsi, [rsp + 0]
    lea rdx, [rsp + 0]
    call .Lf2s_add
    lea rdi, [rsp + 576]
    lea rsi, [rsp + 144]
    call .Lf2s_cmp
    cmp eax, 0
    jl .Lf2s_emit_q_stop
    jg .Lf2s_emit_q1_stop
    test r14d, 1
    jz .Lf2s_emit_q_stop
.Lf2s_emit_q1_stop:
    inc r14d
.Lf2s_emit_q_stop:
    lea eax, [r14d + '0']
    mov byte ptr [r13], al
    inc r13

    # Format digits [rsp+720..r13) with decimal exponent e10 = k - 1
    lea r14, [rsp + 720]
    sub r13, r14                            # r13 = n (1..17)
    mov rbx, qword ptr [rsp + 768]          # rbx = k
    lea r15, [rbx - 1]                      # r15 = e10
    cmp r15, -4
    jl .Lf2s_fmt_sci
    cmp r15, 14
    jg .Lf2s_fmt_sci

    # Fixed notation (1e-4 <= |x| < 1e15)
    test rbx, rbx
    jg .Lf2s_fix_ge1
    mov word ptr [r12], 0x2E30              # "0."
    add r12, 2
    mov rcx, rbx
    neg rcx
    jz 2f
1:  mov byte ptr [r12], '0'
    inc r12
    dec rcx
    jnz 1b
2:  xor ecx, ecx
3:  cmp rcx, r13
    jae .Lf2s_done
    mov al, byte ptr [r14 + rcx]
    mov byte ptr [r12], al
    inc r12
    inc rcx
    jmp 3b

.Lf2s_fix_ge1:
    cmp rbx, r13
    jge .Lf2s_fix_int
    xor ecx, ecx
4:  cmp rcx, rbx
    jae 5f
    mov al, byte ptr [r14 + rcx]
    mov byte ptr [r12], al
    inc r12
    inc rcx
    jmp 4b
5:  mov byte ptr [r12], '.'
    inc r12
6:  cmp rcx, r13
    jae .Lf2s_done
    mov al, byte ptr [r14 + rcx]
    mov byte ptr [r12], al
    inc r12
    inc rcx
    jmp 6b

.Lf2s_fix_int:
    xor ecx, ecx
7:  cmp rcx, r13
    jae 8f
    mov al, byte ptr [r14 + rcx]
    mov byte ptr [r12], al
    inc r12
    inc rcx
    jmp 7b
8:  mov rcx, rbx
    sub rcx, r13
    jz .Lf2s_done
9:  mov byte ptr [r12], '0'
    inc r12
    dec rcx
    jnz 9b
    jmp .Lf2s_done

.Lf2s_fmt_sci:
    mov al, byte ptr [r14]
    mov byte ptr [r12], al
    inc r12
    cmp r13, 1
    jbe .Lf2s_sci_e
    mov byte ptr [r12], '.'
    inc r12
    mov ecx, 1
10: cmp rcx, r13
    jae .Lf2s_sci_e
    mov al, byte ptr [r14 + rcx]
    mov byte ptr [r12], al
    inc r12
    inc rcx
    jmp 10b
.Lf2s_sci_e:
    mov byte ptr [r12], 'e'
    inc r12
    mov byte ptr [r12], '+'
    test r15, r15
    jns 11f
    mov byte ptr [r12], '-'
    neg r15
11: inc r12
    mov eax, r15d
    cmp eax, 10
    jae 12f
    mov byte ptr [r12], '0'
    inc r12
12: cmp eax, 100
    jb 13f
    xor edx, edx
    mov ecx, 100
    div ecx
    add al, '0'
    mov byte ptr [r12], al
    inc r12
    mov eax, edx
    xor edx, edx
    mov ecx, 10
    div ecx
    add al, '0'
    mov byte ptr [r12], al
    inc r12
    add dl, '0'
    mov byte ptr [r12], dl
    inc r12
    jmp .Lf2s_done
13: cmp eax, 10
    jb 14f
    xor edx, edx
    mov ecx, 10
    div ecx
    add al, '0'
    mov byte ptr [r12], al
    inc r12
    mov eax, edx
14: add al, '0'
    mov byte ptr [r12], al
    inc r12
    jmp .Lf2s_done

.Lf2s_zero:
    mov byte ptr [r12], '0'
    inc r12
.Lf2s_done:
    mov byte ptr [r12], 0
    mov rax, qword ptr [rsp + 752]
    add rsp, 776
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

# Local 18-limb (1152-bit) unsigned bigint helpers for Dragon4
.Lf2s_set_shl:
    xor edx, edx
    mov r8d, 18
1:  mov qword ptr [rdi + rdx * 8], 0
    inc edx
    dec r8d
    jnz 1b
    mov edx, ecx
    shr edx, 6
    and ecx, 63
    mov r8, rax
    shl r8, cl
    mov qword ptr [rdi + rdx * 8], r8
    test ecx, ecx
    jz 2f
    mov r9d, 64
    sub r9d, ecx
    mov ecx, r9d
    shr rax, cl
    mov qword ptr [rdi + rdx * 8 + 8], rax
2:  ret

.Lf2s_mul_u64:
    xor r8d, r8d
    xor ecx, ecx
1:  mov rax, qword ptr [rdi + rcx * 8]
    mul rsi
    add rax, r8
    adc rdx, 0
    mov qword ptr [rdi + rcx * 8], rax
    mov r8, rdx
    inc ecx
    cmp ecx, 18
    jb 1b
    ret

.Lf2s_mul_pow10:
    mov r9d, esi
1:  cmp r9d, 19
    jb 2f
    movabs rsi, 0x8AC7230489E80000          # 10^19
    call .Lf2s_mul_u64
    sub r9d, 19
    jmp 1b
2:  test r9d, r9d
    jz 4f
    mov eax, 1
3:  imul rax, rax, 10
    dec r9d
    jnz 3b
    mov rsi, rax
    call .Lf2s_mul_u64
4:  ret

.Lf2s_add:
    xor r8d, r8d                            # i = 0, CF = 0
    mov ecx, 18
1:  mov rax, qword ptr [rsi + r8 * 8]
    adc rax, qword ptr [rdx + r8 * 8]
    mov qword ptr [rdi + r8 * 8], rax
    lea r8, [r8 + 1]
    dec ecx
    jnz 1b
    ret

.Lf2s_sub:
    xor r8d, r8d                            # i = 0, CF = 0
    mov ecx, 18
1:  mov rax, qword ptr [rdi + r8 * 8]
    sbb rax, qword ptr [rsi + r8 * 8]
    mov qword ptr [rdi + r8 * 8], rax
    lea r8, [r8 + 1]
    dec ecx
    jnz 1b
    ret

.Lf2s_cmp:
    mov ecx, 17
1:  mov rax, qword ptr [rdi + rcx * 8]
    cmp rax, qword ptr [rsi + rcx * 8]
    jb 2f
    ja 3f
    dec ecx
    jns 1b
    xor eax, eax
    ret
2:  mov eax, -1
    ret
3:  mov eax, 1
    ret
.Lrt_f64_to_str_end:

# __rt_str_parse_int(rdi=s, rsi=min, rdx=max, rcx=is_u, r8=out_res) -> rax=out_res
.Lrt_str_parse_int_start:
    xor r9d, r9d                            # neg flag
    movzx eax, byte ptr [rdi]
    cmp al, '-'
    jne 1f
    test rcx, rcx
    jnz .Lspi_err_inv
    mov r9d, 1
    inc rdi
    jmp 2f
1:  cmp al, '+'
    jne 2f
    inc rdi
2:  movzx eax, byte ptr [rdi]
    sub eax, '0'
    cmp eax, 9
    ja .Lspi_err_inv
    xor r10d, r10d                          # acc (u64)
    mov r11, 1844674407370955161            # u64.MAX / 10
3:  movzx eax, byte ptr [rdi]
    test eax, eax
    jz 4f
    sub eax, '0'
    cmp eax, 9
    ja .Lspi_err_inv
    cmp r10, r11
    ja .Lspi_err_ovf
    imul r10, r10, 10
    add r10, rax
    jc .Lspi_err_ovf
    inc rdi
    jmp 3b
4:  test rcx, rcx
    jnz .Lspi_chk_u
    test r9d, r9d
    jnz .Lspi_chk_neg
    cmp r10, rdx
    ja .Lspi_err_ovf
    mov rax, r10
    jmp .Lspi_ok
.Lspi_chk_u:
    cmp r10, rdx
    ja .Lspi_err_ovf
    mov rax, r10
    jmp .Lspi_ok
.Lspi_chk_neg:
    mov r11, rsi
    neg r11                                 # unsigned |min| (works for i64.MIN too!)
    cmp r10, r11
    ja .Lspi_err_ovf
    mov rax, r10
    neg rax
.Lspi_ok:
    mov qword ptr [r8], 0
    mov qword ptr [r8 + 8], rax
    mov rax, r8
    ret
.Lspi_err_inv:
    mov qword ptr [r8], 1
    lea rax, [rip + .Lspi_s_inv]
    mov qword ptr [r8 + 8], rax
    mov rax, r8
    ret
.Lspi_err_ovf:
    mov qword ptr [r8], 1
    lea rax, [rip + .Lspi_s_ovf]
    mov qword ptr [r8 + 8], rax
    mov rax, r8
    ret
.Lspi_s_inv: .asciz "invalid integer"
.Lspi_s_ovf: .asciz "integer overflow"
.Lrt_str_parse_int_end:

# --- Zero-Libc Dynamic Heap, Vec<T>, StringBuilder, str.split, and fs.readLine Helpers ---

# TTAS spinlock with exponential pause backoff on dword ptr [\lock_reg].
# Uncontended fast path is 2 instructions (lock bts + jnc).
.macro X64_SPIN_LOCK lock_reg, tmp1, tmp2
    lock bts dword ptr [\lock_reg], 0
    jnc .Lsl_acq_\@
    mov \tmp1, 1
.Lsl_wait_\@:
    mov \tmp2, \tmp1
.Lsl_pause_\@:
    pause
    dec \tmp2
    jnz .Lsl_pause_\@
    cmp \tmp1, 64
    jae .Lsl_poll_\@
    add \tmp1, \tmp1
.Lsl_poll_\@:
    cmp dword ptr [\lock_reg], 0
    jne .Lsl_wait_\@
    lock bts dword ptr [\lock_reg], 0
    jc .Lsl_wait_\@
.Lsl_acq_\@:
.endm

# Compute 128B-aligned shard byte offset (0..8064) from stack pointer -> \out_reg (clobbers \tmp_reg).
# Uses 512 KiB stack granularity folded with upper bits and 128B stride so Linux/Windows (1 MiB) and
# macOS (512 KiB) worker stacks map to distinct cache lines with zero L1/L2/Rosetta false sharing (#176).
.macro X64_VEC_SHARD_OFF out_reg, tmp_reg
    mov \out_reg, rsp
    shr \out_reg, 12
    mov \tmp_reg, \out_reg
    shr \tmp_reg, 6
    xor \out_reg, \tmp_reg
    and \out_reg, 0x1F80
.endm

# Shared Vec growth capacity calculation: [r12+16]=old_cap, rsi=min_cap, r13=elem_size -> rax=page-aligned bytes
.macro X64_VEC_CALC_BYTES hdr_size, ovf_lbl
    mov rax, qword ptr [r12 + 16]
    shl rax, 1
    jc \ovf_lbl
    cmp rax, rsi
    cmovb rax, rsi
    test rax, rax
    jnz .Lvcb_nz_\@
    mov eax, 1
.Lvcb_nz_\@:
    test rax, rax
    js \ovf_lbl
    imul rax, r13
    jo \ovf_lbl
    add rax, 4095 + \hdr_size
    jo \ovf_lbl
    and rax, -4096
.endm

# Shared Vec growth header init + old-element copy: rax=raw_base, r12=&vec, r13=elem_size, r14=mapped_bytes -> r15=new_ptr
.macro X64_VEC_INIT_COPY hdr_size, skip_lbl
    mov qword ptr [rax], r14
    mov qword ptr [rax + 8], 0
    lea r15, [rax + \hdr_size]
    mov rsi, qword ptr [r12]
    test rsi, rsi
    jz \skip_lbl
    mov rcx, qword ptr [r12 + 8]
    imul rcx, r13
    mov rdi, r15
    rep movsb
.endm

# Shared Vec growth tail: compute new capacity and store {new_ptr, new_cap} into [r12].
.macro X64_VEC_FINISH hdr_size
    lea rax, [r14 - \hdr_size]
    xor edx, edx
    div r13
    mov qword ptr [r12], r15
    mov qword ptr [r12 + 16], rax
.endm

# Shared 64-shard recycled mapping cache lookup for Linux (0), macOS (1), and Windows (2) x86_64 (#175, #176).
# 128B BSS header layout:
#   Cache line 0: +0 table_ptr (8 KiB page pair of 64 x 128B shards, read-only after lock-free CAS init)
#   Cache line 1: +64 glob_lock (u32), +72 xfer_ptr, +80 xfer_size, +88 large_ptr (Linux), +96 large_size (Linux)
# Each 128B shard (own 128B cache-line pair): +0 lock (u32), +8 total_bytes, +16/+32/+48 3 x {ptr, size}.
.macro X64_VEC_CACHE_LOOKUP os_kind, vcache_lbl, alloc_lbl, have_mem_lbl, hdr_size
.if \os_kind != 0
    cmp r14, 262144
    ja \alloc_lbl
.endif
\vcache_lbl:
    lea r8, [rip + 0]
.if \os_kind == 0
    cmp r14, 262144
    ja .Lvcl_large_\@
.endif
    mov r10, r8
    mov r11, qword ptr [r10]
    test r11, r11
    jz .Lvcl_init_\@
.Lvcl_have_tbl_\@:
    X64_VEC_SHARD_OFF rcx, rdx
    lea r8, [r11 + rcx]
    X64_SPIN_LOCK r8, eax, edx
    xor ebx, ebx
    mov r9, -1
    lea rcx, [r8 + 16]
    mov edx, 3
.Lvcl_scan_\@:
    mov rax, qword ptr [rcx]
    test rax, rax
    jz .Lvcl_snext_\@
    mov rsi, qword ptr [rcx + 8]
    cmp rsi, r14
    jb .Lvcl_snext_\@
    je .Lvcl_exact_\@
    cmp rsi, r9
    jae .Lvcl_snext_\@
    mov rbx, rcx
    mov r9, rsi
.Lvcl_snext_\@:
    add rcx, 16
    dec edx
    jnz .Lvcl_scan_\@
    test rbx, rbx
    jz .Lvcl_miss_\@
    jmp .Lvcl_take_\@
.Lvcl_exact_\@:
    mov rbx, rcx
    mov r9, rsi
.Lvcl_take_\@:
    mov rax, qword ptr [rbx]
    mov qword ptr [rbx], 0
    mov qword ptr [rbx + 8], 0
    sub qword ptr [r8 + 8], r9
    mov dword ptr [r8], 0
.Lvcl_reuse_\@:
    mov r14, r9
    # A growing vector copies its initialized prefix below. A new
    # Vec.zeroed preloads its length. Clear just those bytes to avoid
    # dirtying spare pages in a larger, reclaimable mapping.
    cmp qword ptr [r12], 0
    jne \have_mem_lbl
    mov rcx, qword ptr [r12 + 8]
    test rcx, rcx
    jz \have_mem_lbl
    push rax
    lea rdi, [rax + \hdr_size]
    imul rcx, r13
    xor eax, eax
    rep stosb
    pop rax
    jmp \have_mem_lbl
.Lvcl_miss_\@:
    mov dword ptr [r8], 0
    # Cross-thread transfer slot: plain read first so 0 atomic ops when empty/small.
    cmp qword ptr [r10 + 80], r14
    jb \alloc_lbl
    lea r8, [r10 + 64]
    X64_SPIN_LOCK r8, eax, edx
    mov r9, qword ptr [r10 + 80]
    cmp r9, r14
    jb .Lvcl_xmiss_\@
    mov rax, qword ptr [r10 + 72]
    test rax, rax
    jz .Lvcl_xmiss_\@
    mov qword ptr [r10 + 72], 0
    mov qword ptr [r10 + 80], 0
    mov dword ptr [r8], 0
    jmp .Lvcl_reuse_\@
.Lvcl_xmiss_\@:
    mov dword ptr [r8], 0
    jmp \alloc_lbl
.if \os_kind == 0
.Lvcl_large_\@:
    # One separate MADV_FREE slot in cache line 1 ([r8+88]/[r8+96], guarded by [r8+64]).
    cmp qword ptr [r8 + 96], r14
    jb \alloc_lbl
    lea r8, [r8 + 64]
    X64_SPIN_LOCK r8, eax, edx
    mov r9, qword ptr [r8 + 32]
    cmp r9, r14
    jb .Lvcl_xmiss_\@
    mov rax, qword ptr [r8 + 24]
    test rax, rax
    jz .Lvcl_xmiss_\@
    mov qword ptr [r8 + 24], 0
    mov qword ptr [r8 + 32], 0
    mov dword ptr [r8], 0
    jmp .Lvcl_reuse_\@
.endif
.Lvcl_init_\@:
    # Cold path (once per process): allocate zeroed 8 KiB 64-shard table (128B/shard) and CAS into [rbx].
    mov rbx, r10
.if \os_kind == 0
    xor edi, edi
    mov esi, 8192
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    mov eax, 9                              # Linux SYS_mmap
    syscall
    test rax, rax
    jle \alloc_lbl
    mov r11, rax
    xor eax, eax
    lock cmpxchg qword ptr [rbx], r11
    je \alloc_lbl                           # freshly zeroed table has no cached entries yet
    mov r15, rax
    mov rdi, r11
    mov esi, 8192
    mov eax, 11                             # Linux SYS_munmap
    syscall
    mov r11, r15
.elseif \os_kind == 1
    xor edi, edi
    mov esi, 8192
    mov edx, 3
    mov r10d, 0x1002
    mov r8, -1
    xor r9d, r9d
    mov eax, 0x020000C5                     # macOS SYS_mmap
    syscall
    jc \alloc_lbl
    test rax, rax
    jle \alloc_lbl
    mov r11, rax
    xor eax, eax
    lock cmpxchg qword ptr [rbx], r11
    je \alloc_lbl
    mov r15, rax
    mov rdi, r11
    mov esi, 8192
    mov eax, 0x02000049                     # macOS SYS_munmap
    syscall
    mov r11, r15
.else
    mov edx, 8192
    call .Lwvg_do_va
    test rax, rax
    jle \alloc_lbl
    mov r11, rax
    xor eax, eax
    lock cmpxchg qword ptr [rbx], r11
    je \alloc_lbl
    mov r15, rax
    mov rcx, r11
    call .Lwvg_do_vf
    mov r11, r15
.endif
    mov r10, rbx
    jmp .Lvcl_have_tbl_\@
.endm

# Shared 64-shard recycled mapping cache store for Linux (0), macOS (1), and Windows (2) x86_64 (#175, #176).
.macro X64_VEC_CACHE_FREE os_kind, vcache_lbl, unmap_lbl
.if \os_kind == 0
    cmp rsi, 4194304
    ja \unmap_lbl
.else
    cmp rsi, 262144
    ja \unmap_lbl
.endif
\vcache_lbl:
    lea r8, [rip + 0]
.if \os_kind == 0
    cmp rsi, 262144
    ja .Lvcf_large_\@
.endif
    mov r10, r8
    mov r8, qword ptr [r10]
    test r8, r8
    jz \unmap_lbl
    X64_VEC_SHARD_OFF rcx, rdx
    add r8, rcx
    X64_SPIN_LOCK r8, eax, edx
    mov rdx, qword ptr [r8 + 8]
    add rdx, rsi
    cmp rdx, 524288
    ja .Lvcf_sfull_\@
    lea rcx, [r8 + 16]
    cmp qword ptr [rcx], 0; je .Lvcf_store_\@
    add rcx, 16
    cmp qword ptr [rcx], 0; je .Lvcf_store_\@
    add rcx, 16
    cmp qword ptr [rcx], 0; je .Lvcf_store_\@
.Lvcf_sfull_\@:
    mov dword ptr [r8], 0
    # Cross-thread transfer slot: plain read first so 0 atomic ops if occupied.
    cmp qword ptr [r10 + 72], 0
    jne \unmap_lbl
    lea r8, [r10 + 64]
    X64_SPIN_LOCK r8, eax, edx
    cmp qword ptr [r10 + 72], 0
    jne .Lvcf_xfull_\@
    mov qword ptr [r10 + 72], rdi
    mov qword ptr [r10 + 80], rsi
    mov dword ptr [r8], 0
    pop rax
    ret
.Lvcf_xfull_\@:
    mov dword ptr [r8], 0
    jmp \unmap_lbl
.Lvcf_store_\@:
    mov qword ptr [rcx], rdi
    mov qword ptr [rcx + 8], rsi
    mov qword ptr [r8 + 8], rdx
    mov dword ptr [r8], 0
    pop rax
    ret
.if \os_kind == 0
.Lvcf_large_\@:
    # MADV_FREE can recycle cold pages under memory pressure. Keep at
    # most one large region and never hold the spin lock across a syscall.
    cmp qword ptr [r8 + 88], 0
    jne \unmap_lbl
    mov edx, 8
    mov eax, 28                             # SYS_madvise
    syscall
    test eax, eax
    jnz \unmap_lbl
    lea r8, [r8 + 64]
    X64_SPIN_LOCK r8, eax, edx
    cmp qword ptr [r8 + 24], 0
    jne .Lvcf_xfull_\@
    mov qword ptr [r8 + 24], rdi
    mov qword ptr [r8 + 32], rsi
    mov dword ptr [r8], 0
    pop rax
    ret
.endif
.endm

# __rt_vec_grow(rdi=&vec, rsi=min_cap, rdx=elem_size) on Linux x86_64
# Keep payloads one cache line past the page-aligned mapping base.
# This avoids split cache lines on bulk reads into Vec<u8> and file
# scratch buffers. Capacity excludes the entire padded header.
.Llin_vec_grow_start:
    cmp qword ptr [rdi + 16], rsi
    jae 9f
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rdx
    X64_VEC_CALC_BYTES LIN_VEC_HEADER, 8f
    # Avoid power-of-2 slabs missing 2^N element counts by the 64B header.
    cmp rax, 65536
    jb 11f
    lea rcx, [rax - 1]
    test rax, rcx
    jnz 11f
    add rax, 4096
    jo 8f
11: mov r14, rax                            # mapped_bytes
    # A full buffer has no unused elements to clear. Move its anonymous
    # mapping with the header, keeping growth zero-filled. If remapping
    # is unavailable the original mapping is still valid for copying.
    mov rdi, qword ptr [r12]
    test rdi, rdi
    jz .Lvg_try_cache
    mov rsi, qword ptr [r12 + 8]
    cmp rsi, qword ptr [r12 + 16]
    jne .Lvg_try_cache
    sub rdi, LIN_VEC_HEADER
    mov rsi, qword ptr [rdi]
    mov rdx, r14
    mov r10d, 1                             # MREMAP_MAYMOVE
    mov eax, 25                             # SYS_mremap (Linux x86-64)
    syscall
    test rax, rax
    js .Lvg_try_cache
    mov qword ptr [rax], r14
    lea r15, [rax + LIN_VEC_HEADER]
    jmp 2f
.Lvg_try_cache:
    X64_VEC_CACHE_LOOKUP 0, .Lvg_vcache, .Lvg_alloc, .Lvg_have_mem, LIN_VEC_HEADER
.Lvg_alloc:
    xor edi, edi
    mov rsi, r14
    mov edx, 3                              # PROT_READ | PROT_WRITE
    mov r10d, 0x22                          # MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    mov eax, 9                              # SYS_mmap
    syscall
    test rax, rax
    jle 8f
.Lvg_have_mem:
    X64_VEC_INIT_COPY LIN_VEC_HEADER, 2f
    mov rdi, qword ptr [r12]
    sub rdi, LIN_VEC_HEADER
    mov rsi, qword ptr [rdi]
    mov eax, 11                             # SYS_munmap
    syscall
2:  X64_VEC_FINISH LIN_VEC_HEADER
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
9:  ret
8:  ud2                                     # invalid capacity or allocation failure
.Llin_vec_grow_end:

# __rt_vec_grow(rdi=&vec, rsi=min_cap, rdx=elem_size) on macOS x86_64
.Lmac_vec_grow_start:
    cmp qword ptr [rdi + 16], rsi
    jae 9f
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rdx
    X64_VEC_CALC_BYTES 16, 8f
    mov r14, rax
    X64_VEC_CACHE_LOOKUP 1, .Lmvg_vcache, .Lmvg_alloc, .Lmvg_have_mem, 16
.Lmvg_alloc:
    xor edi, edi
    mov rsi, r14
    mov edx, 3
    mov r10d, 0x1002                        # MAP_PRIVATE | MAP_ANON
    mov r8, -1
    xor r9d, r9d
    mov eax, 0x020000C5                     # macOS mmap
    syscall
    jc 8f
    test rax, rax
    jle 8f
.Lmvg_have_mem:
    X64_VEC_INIT_COPY 16, 2f
    mov rdi, qword ptr [r12]
    sub rdi, 16
    mov rsi, qword ptr [rdi]
    mov eax, 0x02000049                     # macOS munmap
    syscall
2:  X64_VEC_FINISH 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
9:  ret
8:  ud2                                     # invalid capacity or allocation failure
.Lmac_vec_grow_end:

# __rt_vec_grow(rdi=&vec, rsi=min_cap, rdx=elem_size) on Windows x86_64
.Lwin_vec_grow_start:
    cmp qword ptr [rdi + 16], rsi
    jae 9f
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    mov r12, rdi
    mov r13, rdx
    X64_VEC_CALC_BYTES 16, 8f
    mov r14, rax
    X64_VEC_CACHE_LOOKUP 2, .Lwvg_vcache, .Lwvg_alloc, .Lwvg_have_mem, 16
.Lwvg_alloc:
    mov rdx, r14
    call .Lwvg_do_va
    test rax, rax
    jle 8f
.Lwvg_have_mem:
    X64_VEC_INIT_COPY 16, 2f
    mov rcx, qword ptr [r12]
    sub rcx, 16
    call .Lwvg_do_vf
2:  X64_VEC_FINISH 16
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
9:  ret
8:  ud2                                     # invalid capacity or allocation failure
.Lwvg_do_va:
    sub rsp, 40                             # align rsp (entry 8 mod 16 -> 0 mod 16) + 32B Win64 shadow
    xor ecx, ecx
    mov r8d, 0x3000                         # MEM_COMMIT | MEM_RESERVE
    mov r9d, 4                              # PAGE_READWRITE
    .byte 0xFF, 0x15
    .long 0
.Lwvg_p_va:
    add rsp, 40
    ret
.Lwvg_do_vf:
    sub rsp, 40
    xor edx, edx
    mov r8d, 0x8000                         # MEM_RELEASE
    .byte 0xFF, 0x15
    .long 0
.Lwvg_p_vf:
    add rsp, 40
    ret
.Lwin_vec_grow_end:

# __rt_vec_free(rdi=&vec) on Linux x86_64 — preserves rax!
.Llin_vec_free_start:
    mov rsi, qword ptr [rdi]
    test rsi, rsi
    jz 1f
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    push rax
    lea rdi, [rsi - LIN_VEC_HEADER]
    mov rsi, qword ptr [rdi]
    test rsi, rsi
    jnz 2f
    mov dword ptr [rdi + 8], 0              # release static BSS scratch lock (0 syscalls!)
    pop rax
    ret
2:  X64_VEC_CACHE_FREE 0, .Lvf_vcache, .Lvf_unmap
.Lvf_unmap:
    mov eax, 11                             # SYS_munmap
    syscall
    pop rax
1:  ret
.Llin_vec_free_end:

# __rt_vec_free(rdi=&vec) on macOS x86_64 — preserves rax!
.Lmac_vec_free_start:
    mov rsi, qword ptr [rdi]
    test rsi, rsi
    jz 1f
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    push rax
    lea rdi, [rsi - 16]
    mov rsi, qword ptr [rdi]
    X64_VEC_CACHE_FREE 1, .Lmvf_vcache, .Lmvf_unmap
.Lmvf_unmap:
    mov eax, 0x02000049                     # macOS munmap
    syscall
    pop rax
1:  ret
.Lmac_vec_free_end:

# __rt_vec_free(rdi=&vec) on Windows x86_64 — preserves rax!
.Lwin_vec_free_start:
    mov rsi, qword ptr [rdi]
    test rsi, rsi
    jz 1f
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    push rax
    lea rdi, [rsi - 16]
    mov rsi, qword ptr [rdi]
    X64_VEC_CACHE_FREE 2, .Lwvf_vcache, .Lwvf_unmap
.Lwvf_unmap:
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    mov rcx, rdi
    xor edx, edx
    mov r8d, 0x8000                         # MEM_RELEASE
    .byte 0xFF, 0x15
    .long 0
.Lwvf_p_vf:
    mov rsp, rbp
    pop rbp
    pop rax
1:  ret
.Lwin_vec_free_end:

# __rt_vec_grow(rdi=&vec, rsi=min_cap, rdx=elem_size) on UEFI x86_64 (BootServices->AllocatePool/FreePool)
.Luefi_vec_grow_start:
    cmp qword ptr [rdi + 16], rsi
    jae 9f
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    sub rsp, 48                             # [rsp+0..31] MS x64 shadow, [rsp+32] new_raw out
    mov r12, rdi
    mov r13, rdx
    lea r9, [rip + .Luvg_p_data]
.Luvg_p_data:
    cmp qword ptr [r9 + UEFI_DATA_EXITED], 0
    jne 7f
    mov rax, qword ptr [r9 + UEFI_DATA_SYSTAB]
    test rax, rax
    jz 7f
    mov rbx, qword ptr [rax + 0x60]         # SystemTable->BootServices
    test rbx, rbx
    jz 7f
    X64_VEC_CALC_BYTES 16, 8f
    mov r14, rax
    mov qword ptr [rsp + 32], 0
    mov ecx, 2                              # EfiLoaderData
    mov rdx, r14
    lea r8,  [rsp + 32]
    call qword ptr [rbx + 0x40]             # BootServices->AllocatePool
    test rax, rax
    jnz 8f
    mov rax, qword ptr [rsp + 32]
    test rax, rax
    jz 8f
    # Zero-fill newly allocated pool buffer (matches mmap/VirtualAlloc zero-init for Map/Set)
    mov rdi, rax
    mov rcx, r14
    shr rcx, 3
    push rax
    xor eax, eax
    cld
    rep stosq
    pop rax
    X64_VEC_INIT_COPY 16, 2f
    mov rcx, qword ptr [r12]
    sub rcx, 16
    call qword ptr [rbx + 0x48]             # BootServices->FreePool
2:  X64_VEC_FINISH 16
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
9:  ret
7:  # Boot services already exited: stop cleanly via RuntimeServices->ResetSystem or halt
    mov rax, qword ptr [r9 + UEFI_DATA_SYSTAB]
    test rax, rax
    jz 71f
    mov rax, qword ptr [rax + 0x58]         # RuntimeServices
    test rax, rax
    jz 71f
    mov ecx, 2                              # EfiResetShutdown
    mov rdx, 0x8000000000000015             # EFI_ABORTED
    xor r8d, r8d
    xor r9d, r9d
    call qword ptr [rax + 0x68]             # ResetSystem
71: cli
    hlt
    jmp 71b
8:  ud2                                     # invalid capacity or allocation failure
.Luefi_vec_grow_end:

# __rt_vec_free(rdi=&vec) on UEFI x86_64 — preserves rax!
.Luefi_vec_free_start:
    mov rsi, qword ptr [rdi]
    test rsi, rsi
    jz 1f
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    push rbp
    mov rbp, rsp
    push rax
    and rsp, -16
    sub rsp, 32
    lea rax, [rip + .Luvf_p_data]
.Luvf_p_data:
    cmp qword ptr [rax + UEFI_DATA_EXITED], 0
    jne 2f
    mov rax, qword ptr [rax + UEFI_DATA_SYSTAB]
    test rax, rax
    jz 2f
    mov rax, qword ptr [rax + 0x60]         # SystemTable->BootServices
    test rax, rax
    jz 2f
    lea rcx, [rsi - 16]
    call qword ptr [rax + 0x48]             # BootServices->FreePool
2:  lea rsp, [rbp - 8]
    pop rax
    pop rbp
1:  ret
.Luefi_vec_free_end:

# __rt_vec_push(rdi=&vec, rsi=val, rdx=elem_size)
.Lrt_vec_push_start:
    mov r8, qword ptr [rdi + 8]
    cmp r8, qword ptr [rdi + 16]
    jb 1f
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    lea rsi, [r8 + 1]
    .byte 0xE8; .long 0
.Lvp_p_grow:
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    mov r8, qword ptr [rdi + 8]
    pop r13
    pop r12
    pop rbx
1:  mov rcx, qword ptr [rdi]
    mov rax, r8
    imul rax, rdx
    cmp edx, 8; je 2f
    cmp edx, 4; je 3f
    cmp edx, 2; je 4f
    mov byte ptr [rcx + rax], sil
    jmp 5f
4:  mov word ptr [rcx + rax], si
    jmp 5f
3:  mov dword ptr [rcx + rax], esi
    jmp 5f
2:  mov qword ptr [rcx + rax], rsi
5:  inc qword ptr [rdi + 8]
    ret
.Lrt_vec_push_end:

# __rt_vec_pop(rdi=&vec, rsi=&out_opt, rdx=elem_ty) -> rax=&out_opt
.Lrt_vec_pop_start:
    mov r8, qword ptr [rdi + 8]
    test r8, r8
    jz .Lvpop_none
    dec r8
    mov qword ptr [rdi + 8], r8
    mov rcx, qword ptr [rdi]
    cmp edx, TY_I8;   je .Lvpop_i8
    cmp edx, TY_I16;  je .Lvpop_i16
    cmp edx, TY_I32;  je .Lvpop_i32
    cmp edx, TY_BOOL; je .Lvpop_u8
    cmp edx, TY_U8;   je .Lvpop_u8
    cmp edx, TY_U16;  je .Lvpop_u16
    cmp edx, TY_U32;  je .Lvpop_u32
    cmp edx, TY_F32;  je .Lvpop_u32
    mov rax, qword ptr [rcx + r8 * 8]
    jmp .Lvpop_some
.Lvpop_i8:
    movsx rax, byte ptr [rcx + r8]
    jmp .Lvpop_some
.Lvpop_i16:
    movsx rax, word ptr [rcx + r8 * 2]
    jmp .Lvpop_some
.Lvpop_i32:
    movsxd rax, dword ptr [rcx + r8 * 4]
    jmp .Lvpop_some
.Lvpop_u8:
    movzx eax, byte ptr [rcx + r8]
    jmp .Lvpop_some
.Lvpop_u16:
    movzx eax, word ptr [rcx + r8 * 2]
    jmp .Lvpop_some
.Lvpop_u32:
    mov eax, dword ptr [rcx + r8 * 4]
.Lvpop_some:
    mov qword ptr [rsi], 1
    mov qword ptr [rsi + 8], rax
    mov rax, rsi
    ret
.Lvpop_none:
    mov qword ptr [rsi], 0
    mov qword ptr [rsi + 8], 0
    mov rax, rsi
    ret
.Lrt_vec_pop_end:

# __rt_sb_append(rdi=&sb, rsi=str)
.Lrt_sb_append_start:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov rdi, r12
    .byte 0xE8; .long 0
.Lsba_p_len:
    test rax, rax
    jz 9f
    mov r13, rax                            # slen
    mov rdx, qword ptr [rbx + 8]
    lea rsi, [rdx + r13 + 1]
    cmp rsi, qword ptr [rbx + 16]
    jbe 1f
    mov rdi, rbx
    mov edx, 1
    .byte 0xE8; .long 0
.Lsba_p_grow:
1:  mov rdi, qword ptr [rbx]
    add rdi, qword ptr [rbx + 8]
    mov rsi, r12
    mov rcx, r13
    rep movsb
    mov byte ptr [rdi], 0
    add qword ptr [rbx + 8], r13
9:  pop r13
    pop r12
    pop rbx
    ret
.Lrt_sb_append_end:

# __rt_sb_append_byte(rdi=&sb, rsi=u8)
.Lrt_sb_app_byte_start:
    mov r8, qword ptr [rdi + 8]
    lea r9, [r8 + 2]
    cmp r9, qword ptr [rdi + 16]
    jbe 1f
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov rsi, r9
    mov edx, 1
    .byte 0xE8; .long 0
.Lsbb_p_grow:
    mov rdi, rbx
    mov rsi, r12
    mov r8, qword ptr [rdi + 8]
    add rsp, 8
    pop r12
    pop rbx
1:  mov rcx, qword ptr [rdi]
    mov byte ptr [rcx + r8], sil
    mov byte ptr [rcx + r8 + 1], 0
    inc qword ptr [rdi + 8]
    ret
.Lrt_sb_app_byte_end:

# __rt_sb_append_int(rdi=&sb, rsi=i64)
.Lrt_sb_app_int_start:
    mov rcx, qword ptr [rdi + 8]
    lea rax, [rcx + 21]                     # sign, 19 digits and NUL
    cmp rax, qword ptr [rdi + 16]
    jbe .Lsbi_format
    push rdi
    push rsi
    push rcx
    mov rsi, rax
    mov edx, 1
    .byte 0xE8; .long 0
.Lsbi_p_grow:
    pop rcx
    pop rsi
    pop rdi
.Lsbi_format:
    mov r8, rdi
    mov rdi, qword ptr [r8]
    add rdi, rcx
    mov rax, rsi
    test rax, rax
    jns .Lsbi_unsigned
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax                                 # unsigned magnitude also fits for MIN
.Lsbi_unsigned:
    cmp rax, 10
    jb .Lsbi_last
    sub rsp, 24
    lea rsi, [rsp + 24]
    mov r9, 0xCCCCCCCCCCCCCCCD
.Lsbi_digit:
    mov rcx, rax
    mul r9
    shr rdx, 3
    lea rax, [rdx + rdx*4]
    add rax, rax
    sub ecx, eax
    add cl, '0'
    dec rsi
    mov byte ptr [rsi], cl
    mov rax, rdx
    cmp rax, 10
    jae .Lsbi_digit
    add al, '0'
    mov byte ptr [rdi], al
    inc rdi
    lea rcx, [rsp + 24]
    sub rcx, rsi
    rep movsb
    add rsp, 24
    jmp .Lsbi_done
.Lsbi_last:
    add al, '0'
    mov byte ptr [rdi], al
    inc rdi
.Lsbi_done:
    mov byte ptr [rdi], 0
    sub rdi, qword ptr [r8]
    mov qword ptr [r8 + 8], rdi
    ret
.Lrt_sb_app_int_end:

# __rt_sb_to_str(rdi=&sb) -> rax=NUL-terminated str (survives after sb is freed)
.Lrt_sb_to_str_start:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, qword ptr [rbx + 8]
    lea rdi, [r12 + 1]
    .byte 0xE8; .long 0
.Lsbt_p_sa:
    mov rdx, rax
    test r12, r12
    jz 3f
    mov rdi, rax
    mov rsi, qword ptr [rbx]
    mov rcx, r12
    rep movsb
3:  mov byte ptr [rdx + r12], 0
    mov rax, rdx
    add rsp, 8
    pop r12
    pop rbx
    ret
.Lrt_sb_to_str_end:

# __rt_str_split(rdi=s, rsi=delim, rdx=&out_vec) -> rax=&out_vec
.Lrt_str_split_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    mov qword ptr [rbp - 48], rdi           # s
    mov qword ptr [rbp - 56], rsi           # delim
    mov qword ptr [rbp - 64], rdx           # out_vec
    mov rdi, rdx
    .byte 0xE8; .long 0
.Lspl_p_free:
    mov rdi, qword ptr [rbp - 48]
    .byte 0xE8; .long 0
.Lspl_p_l1:
    mov qword ptr [rbp - 72], rax           # slen
    mov rdi, qword ptr [rbp - 56]
    .byte 0xE8; .long 0
.Lspl_p_l2:
    mov qword ptr [rbp - 80], rax           # dlen
    test rax, rax
    jnz .Lspl_nonempty
    # Empty delimiter: match the ARM64 UTF-8 split, clamping the final unit.
    xor r12d, r12d
.Lspl_el:
    mov r13, qword ptr [rbp - 72]
    sub r13, r12
    jbe .Lspl_done
    mov rcx, qword ptr [rbp - 48]
    movzx edx, byte ptr [rcx + r12]
    mov edi, 1
    cmp dl, 0xc0; jb 1f
    inc edi
    cmp dl, 0xe0; jb 1f
    inc edi
    cmp dl, 0xf0; jb 1f
    inc edi
1:  cmp r13, rdi
    cmova r13, rdi
    lea rdi, [r13 + 1]
    .byte 0xE8; .long 0
.Lspl_p_sa1:
    mov rsi, qword ptr [rbp - 48]
    add rsi, r12
    mov rdi, rax
    mov rcx, r13
    rep movsb
    mov byte ptr [rdi], 0
    mov rdi, qword ptr [rbp - 64]
    mov rsi, rax
    mov edx, 8
    .byte 0xE8; .long 0
.Lspl_p_vp1:
    add r12, r13
    jmp .Lspl_el
.Lspl_nonempty:
    xor r12d, r12d                          # start = 0
    xor r13d, r13d                          # pos = 0
    mov r14, qword ptr [rbp - 72]
    sub r14, qword ptr [rbp - 80]           # max_pos = slen - dlen (signed)
.Lspl_loop:
    cmp r13, r14
    jg .Lspl_final
    mov rdi, qword ptr [rbp - 48]
    add rdi, r13
    mov rsi, qword ptr [rbp - 56]
    mov rcx, qword ptr [rbp - 80]
    repe cmpsb
    jne .Lspl_next
    mov r15, r13
    sub r15, r12                            # part_len
    lea rdi, [r15 + 1]
    .byte 0xE8; .long 0
.Lspl_p_sa2:
    mov rbx, rax
    mov rdi, rbx
    mov rsi, qword ptr [rbp - 48]
    add rsi, r12
    mov rcx, r15
    rep movsb
    mov byte ptr [rbx + r15], 0
    mov rdi, qword ptr [rbp - 64]
    mov rsi, rbx
    mov edx, 8
    .byte 0xE8; .long 0
.Lspl_p_vp2:
    add r13, qword ptr [rbp - 80]
    mov r12, r13
    jmp .Lspl_loop
.Lspl_next:
    inc r13
    jmp .Lspl_loop
.Lspl_final:
    mov r15, qword ptr [rbp - 72]
    sub r15, r12
    lea rdi, [r15 + 1]
    .byte 0xE8; .long 0
.Lspl_p_sa3:
    mov rbx, rax
    mov rdi, rbx
    mov rsi, qword ptr [rbp - 48]
    add rsi, r12
    mov rcx, r15
    rep movsb
    mov byte ptr [rbx + r15], 0
    mov rdi, qword ptr [rbp - 64]
    mov rsi, rbx
    mov edx, 8
    .byte 0xE8; .long 0
.Lspl_p_vp3:
.Lspl_done:
    mov rax, qword ptr [rbp - 64]
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_str_split_end:

# Inline stream templates (Linux x86_64). r8/r9/r10 are caller-saved;
# syscall clobbers rcx/r11. Never retry close: Linux already releases the fd.
.Lstream_open:
    mov edx, 0644
1:  mov eax, 2
    syscall
    cmp rax, -4                            # EINTR before opening
    je 1b
.Lstream_open_end:

.Lstream_close:
    mov rdi, rax
    cmp rdi, 0x7fffffff
    ja 1f
    mov eax, 3
    syscall
    jmp 2f
1:  mov rax, -9                            # EBADF
2:
.Lstream_close_end:

# Stack: capacity, pointer, count, offset, fd. r8d=syscall number.
.Lstream_io:
    pop rdx
    pop rsi
    pop rax
    pop r9
    pop rdi
    test rax, rax
    js 3f
    cmp r9, rdx                           # unsigned check also rejects negative offset
    ja 3f
    sub rdx, r9                           # avoid overflow in offset + count
    cmp rax, rdx
    ja 3f
    test rax, rax
    jz 4f                                 # empty range does no I/O
    cmp rdi, 0x7fffffff
    ja 5f
    add rsi, r9
    mov rdx, rax
1:  mov eax, r8d
    syscall
    cmp rax, -4                            # EINTR: no bytes transferred
    je 1b
    jmp 4f
3:  mov rax, -22                           # EINVAL, before touching buffer or fd
    jmp 4f
5:  mov rax, -9                            # EBADF
4:
.Lstream_io_end:
.Lstream_replace:
.include "compiler/backend/x86_64/modules/replace_linux.inc"
.Lstream_replace_end:

# __rt_fs_read_line(rdi=&out_opt) -> rax=&out_opt (str?) on Linux x86_64
# Uses a 4 KiB BSS stdin buffer (single read syscall per 4 KiB) + 255B fast stack buffer.
.Llin_fs_rl_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 320                            # [rbp-320..-66]: 255B line; [rbp-64]: cur; [rbp-56..-33]: SB
    mov r12, rdi
    xor r13d, r13d                          # got_any = 0
    xor ebx, ebx                            # stack_len = 0 (or -1 once spilled to SB)
    mov qword ptr [rbp - 56], 0
    mov qword ptr [rbp - 48], 0
    mov qword ptr [rbp - 40], 0
.Llrl_bss:
    lea r14, [rip + 0]                      # patched -> BSS stdin buffer [pos, end, 4096B]
1:  mov rax, qword ptr [r14]
    cmp rax, qword ptr [r14 + 8]
    jb 15f
.Llrl_sys:
    mov eax, 0                              # Linux SYS_read (patched for macOS/FreeBSD)
    xor edi, edi                            # fd = 0 (stdin), also clears CF=0
    lea rsi, [r14 + 16]
    mov edx, 4096
    syscall
    jnc 14f
    neg rax
14: cmp rax, -4                             # retry on EINTR (Linux -4, macOS/FreeBSD CF=1 & 4) (#645)
    je .Llrl_sys
    cmp rax, 0
    jle 3f
    mov qword ptr [r14], 0
    mov qword ptr [r14 + 8], rax
    xor eax, eax
15: movzx esi, byte ptr [r14 + 16 + rax]
    inc rax
    mov qword ptr [r14], rax
    mov r13d, 1
    cmp esi, 10                             # '\n'
    je 2f
    test ebx, ebx
    js 11f
    cmp ebx, 255
    jae 10f
    mov byte ptr [rbp - 320 + rbx], sil
    inc ebx
    jmp 1b
10: # Spill 255 stack bytes into StringBuilder before appending current byte (keep rsp 16B aligned!)
    mov byte ptr [rbp - 64], sil
    xor r13d, r13d
12: cmp r13d, ebx
    jae 13f
    lea rdi, [rbp - 56]
    movzx esi, byte ptr [rbp - 320 + r13]
    .byte 0xE8; .long 0
.Llrl_p_sbb0:
    inc r13d
    jmp 12b
13: mov r13d, 1
    mov ebx, -1
    movzx esi, byte ptr [rbp - 64]
11: lea rdi, [rbp - 56]
    .byte 0xE8; .long 0
.Llrl_p_sbb:
    jmp 1b
2:  test ebx, ebx
    js 20f
    test ebx, ebx
    jz 40f
    cmp byte ptr [rbp - 321 + rbx], 13      # strip trailing '\r'
    jne 40f
    dec ebx
    jmp 40f
20: mov rax, qword ptr [rbp - 48]
    test rax, rax
    jz 4f
    mov rcx, qword ptr [rbp - 56]
    cmp byte ptr [rcx + rax - 1], 13        # strip trailing '\r'
    jne 4f
    dec qword ptr [rbp - 48]
    jmp 4f
3:  test r13d, r13d
    jnz 2b                                  # strip trailing '\r' even at EOF without '\n' (#647)
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 5f
40: # Fast path (<= 255B line): allocate directly from string arena, zero mmap/munmap!
    lea rdi, [rbx + 1]
    .byte 0xE8; .long 0
.Llrl_p_sa:
    mov rdi, rax
    lea rsi, [rbp - 320]
    mov ecx, ebx
    rep movsb
    mov byte ptr [rdi], 0
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    jmp 5f
4:  lea rdi, [rbp - 56]
    .byte 0xE8; .long 0
.Llrl_p_sbt:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    lea rdi, [rbp - 56]
    .byte 0xE8; .long 0
.Llrl_p_free:
5:  mov rax, r12
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Llin_fs_rl_end:

# __rt_fs_read_line(rdi=&out_opt) on Windows x86_64 (4 KiB BSS-buffered stdin)
.Lwin_fs_rl_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 80
    and rsp, -16
    sub rsp, 48                             # permanent shadow + 5th arg
    mov r12, rdi
    xor r13d, r13d
    mov qword ptr [rbp - 56], 0
    mov qword ptr [rbp - 48], 0
    mov qword ptr [rbp - 40], 0
.Lwrl_bss:
    lea r14, [rip + 0]                      # patched -> BSS stdin buffer [pos, end, 4096B]
    xor ebx, ebx                            # lazy hStdin
1:  mov rax, qword ptr [r14]
    cmp rax, qword ptr [r14 + 8]
    jb 15f
    test rbx, rbx
    jnz 10f
    mov ecx, -10                            # STD_INPUT_HANDLE
    .byte 0xFF, 0x15
    .long 0
.Lwrl_p_gsh:
    mov rbx, rax                            # hStdin
10: mov dword ptr [rbp - 64], 0
    mov rcx, rbx
    lea rdx, [r14 + 16]
    mov r8d, 4096
    lea r9, [rbp - 64]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lwrl_p_rf:
    test eax, eax
    jz 3f
    mov eax, dword ptr [rbp - 64]
    test eax, eax
    jz 3f
    mov qword ptr [r14], 0
    mov qword ptr [r14 + 8], rax
    xor eax, eax
15: movzx esi, byte ptr [r14 + 16 + rax]
    inc rax
    mov qword ptr [r14], rax
    mov r13d, 1
    cmp esi, 10
    je 2f
    lea rdi, [rbp - 56]
    .byte 0xE8; .long 0
.Lwrl_p_sbb:
    jmp 1b
2:  mov rax, qword ptr [rbp - 48]
    test rax, rax
    jz 4f
    mov rcx, qword ptr [rbp - 56]
    cmp byte ptr [rcx + rax - 1], 13
    jne 4f
    dec qword ptr [rbp - 48]
    jmp 4f
3:  test r13d, r13d
    jnz 2b                                  # strip trailing '\r' even at EOF without '\n' (#647)
    mov qword ptr [r12], 0
    mov qword ptr [r12 + 8], 0
    jmp 5f
4:  lea rdi, [rbp - 56]
    .byte 0xE8; .long 0
.Lwrl_p_sbt:
    mov qword ptr [r12], 1
    mov qword ptr [r12 + 8], rax
    lea rdi, [rbp - 56]
    .byte 0xE8; .long 0
.Lwrl_p_free:
5:  mov rax, r12
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lwin_fs_rl_end:

# __rt_vec_clone(rdi=&dst, rsi=&src, rdx=elem_size)
.Lrt_vec_clone_start:
    mov qword ptr [rdi], 0
    mov qword ptr [rdi + 8], 0
    mov qword ptr [rdi + 16], 0
    mov r8, qword ptr [rsi + 8]
    test edx, edx
    jns 1f
    mov r8, qword ptr [rsi + 16]
1:  test r8, r8
    jz 9f
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    and edx, 0x7FFFFFFF
    mov rsi, r8
    .byte 0xE8; .long 0
.Lvcl_p_grow:
    mov rax, qword ptr [r12 + 8]
    mov qword ptr [rbx + 8], rax
    mov rcx, rax
    test r13d, r13d
    jns 2f
    mov rcx, qword ptr [r12 + 16]
    mov qword ptr [rbx + 16], rcx
2:  and r13d, 0x7FFFFFFF
    imul rcx, r13
    mov rdi, qword ptr [rbx]
    mov rsi, qword ptr [r12]
    rep movsb
    pop r13
    pop r12
    pop rbx
9:  ret
.Lrt_vec_clone_end:

# Shared Map key hash (SplitMix64 for integers; page-safe, alignment-invariant 8-byte SWAR
# word hash + avalanche mix for NUL-terminated str, matching ARM64 a64_emit_map_hash, #666).
# Clobbers rax, rdx, r9, r10, r11 (preserves rcx, rbx, rdi, rsi, r12..r15 except out_reg).
.macro X64_MAP_HASH key_reg, out_reg, use_mem, flag_arg
.if \use_mem
    cmp qword ptr [rbp - \flag_arg], 0
.else
    test \flag_arg, \flag_arg
.endif
    jne .Lmh_str_\@
    mov \out_reg, \key_reg
    mov r9, \out_reg; shr r9, 30; xor \out_reg, r9
    movabs r9, 0xBF58476D1CE4E5B9; imul \out_reg, r9
    mov r9, \out_reg; shr r9, 27; xor \out_reg, r9
    movabs r9, 0x94D049BB133111EB; imul \out_reg, r9
    mov r9, \out_reg; shr r9, 31; xor \out_reg, r9
    jmp .Lmh_done_\@
.Lmh_str_\@:
    push rcx
    movabs \out_reg, 0xCBF29CE484222325
    movabs r9,  0xBF58476D1CE4E5B9
    movabs rcx, 0x0101010101010101
    movabs rdx, 0x8080808080808080
    mov r10, \key_reg
.Lmh_wlp_\@:
    mov eax, r10d
    and eax, 4095
    cmp eax, 4088
    ja .Lmh_ps_\@
    mov r11, qword ptr [r10]
    mov rax, r11
    sub rax, rcx
    not r11
    and rax, r11
    not r11
    test rax, rdx
    jnz .Lmh_tail_\@
.Lmh_mix_\@:
    xor \out_reg, r11
    imul \out_reg, r9
    add r10, 8
    jmp .Lmh_wlp_\@
.Lmh_ps_\@:
    xor r11d, r11d
    xor edx, edx
.Lmh_pslp_\@:
    movzx eax, byte ptr [r10 + rdx]
    test eax, eax
    jz .Lmh_tail_\@
    shr r11, 8
    shl rax, 56
    or r11, rax
    inc rdx
    cmp edx, 8
    jb .Lmh_pslp_\@
    mov rdx, rcx
    shl rdx, 7
    jmp .Lmh_mix_\@
.Lmh_tail_\@:
    movzx eax, byte ptr [r10]
    test eax, eax
    jz .Lmh_fin_\@
    xor \out_reg, rax
    imul \out_reg, r9
    inc r10
    jmp .Lmh_tail_\@
.Lmh_fin_\@:
    mov rax, \out_reg
    shr rax, 33
    xor \out_reg, rax
    imul \out_reg, r9
    mov rax, \out_reg
    shr rax, 33
    xor \out_reg, rax
    pop rcx
.Lmh_done_\@:
.endm

# __rt_map_set(rdi=&map, rsi=key, rdx=val, ecx=is_str_key) -> rax (1=inserted, 0=updated)
.Lrt_map_set_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    mov qword ptr [rbp - 48], rdi
    mov qword ptr [rbp - 56], rsi
    mov qword ptr [rbp - 64], rdx
    mov qword ptr [rbp - 72], rcx
    mov r8, qword ptr [rdi + 16]
    mov r9, qword ptr [rdi + 8]
    test r8, r8
    jz .Lms_grow
    lea rax, [r9 + 1]
    shl rax, 2
    lea r10, [r8 + r8 * 2]
    cmp rax, r10
    jbe .Lms_ins
.Lms_grow:
    mov r14, r8
    shl r14, 1
    test r14, r14
    jnz 1f
    mov r14d, 16
1:  mov qword ptr [rbp - 96], 0
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 80], 0
    lea rdi, [rbp - 96]
    mov rsi, r14
    mov edx, 24
    .byte 0xE8; .long 0
.Lms_p_grow:
    mov rdi, qword ptr [rbp - 96]
    lea rcx, [r14 + r14 * 2]
    xor eax, eax
    rep stosq
    mov qword ptr [rbp - 80], r14
    mov r12, qword ptr [rbp - 48]
    mov r13, qword ptr [r12]
    mov r15, qword ptr [r12 + 16]
    test r13, r13
    jz .Lms_swap
    xor ebx, ebx
.Lms_rh_lp:
    cmp rbx, r15
    jae .Lms_free_old
    lea rax, [rbx + rbx * 2]
    shl rax, 3
    cmp qword ptr [r13 + rax], 1
    jne .Lms_rh_nx
    mov rdi, qword ptr [r13 + rax + 8]
    mov rsi, qword ptr [r13 + rax + 16]
    X64_MAP_HASH rdi, r8, 1, 72
    lea r9, [r14 - 1]
    and r8, r9
    mov r10, qword ptr [rbp - 96]
30: lea r11, [r8 + r8 * 2]
    shl r11, 3
    cmp qword ptr [r10 + r11], 0
    je 31f
    inc r8
    and r8, r9
    jmp 30b
31: mov qword ptr [r10 + r11], 1
    mov qword ptr [r10 + r11 + 8], rdi
    mov qword ptr [r10 + r11 + 16], rsi
    inc qword ptr [rbp - 88]
.Lms_rh_nx:
    inc rbx
    jmp .Lms_rh_lp
.Lms_free_old:
    mov rdi, qword ptr [rbp - 48]
    .byte 0xE8; .long 0
.Lms_p_free:
.Lms_swap:
    mov r12, qword ptr [rbp - 48]
    mov rax, qword ptr [rbp - 96]; mov qword ptr [r12], rax
    mov rax, qword ptr [rbp - 88]; mov qword ptr [r12 + 8], rax
    mov rax, qword ptr [rbp - 80]; mov qword ptr [r12 + 16], rax
.Lms_ins:
    mov rdi, qword ptr [rbp - 56]
    X64_MAP_HASH rdi, r13, 1, 72
    mov r12, qword ptr [rbp - 48]
    mov r14, qword ptr [r12 + 16]
    lea r15, [r14 - 1]
    and r13, r15
    mov rbx, -1
.Lms_prb:
    test r14, r14
    jz .Lms_put
    mov r10, qword ptr [r12]
    lea rax, [r13 + r13 * 2]
    shl rax, 3
    mov r8, qword ptr [r10 + rax]
    test r8, r8
    jz .Lms_put
    cmp r8, 2
    jne .Lms_ceq
    cmp rbx, -1
    jne .Lms_pnx
    mov rbx, r13
    jmp .Lms_pnx
.Lms_ceq:
    mov rdi, qword ptr [r10 + rax + 8]
    mov rsi, qword ptr [rbp - 56]
    cmp qword ptr [rbp - 72], 0
    jne 6f
    cmp rdi, rsi
    je .Lms_upd
    jmp .Lms_pnx
6:  push r14
    push rax
    .byte 0xE8; .long 0
.Lms_p_seq:
    pop rdx
    pop r14
    test eax, eax
    jz .Lms_pnx
    mov rax, rdx
    mov r10, qword ptr [r12]
.Lms_upd:
    mov rdx, qword ptr [rbp - 64]
    mov qword ptr [r10 + rax + 16], rdx
    xor eax, eax
    jmp .Lms_ret
.Lms_pnx:
    inc r13
    and r13, r15
    dec r14
    jmp .Lms_prb
.Lms_put:
    cmp rbx, -1
    je 7f
    mov r13, rbx
7:  mov r10, qword ptr [r12]
    lea rax, [r13 + r13 * 2]
    shl rax, 3
    mov qword ptr [r10 + rax], 1
    mov rdx, qword ptr [rbp - 56]; mov qword ptr [r10 + rax + 8], rdx
    mov rdx, qword ptr [rbp - 64]; mov qword ptr [r10 + rax + 16], rdx
    inc qword ptr [r12 + 8]
    mov eax, 1
.Lms_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_map_set_end:

# __rt_map_get(rdi=&map, rsi=key, rdx=out_opt_or_0, ecx=is_str_key) -> rax (out_opt or 0/1)
.Lrt_map_get_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    mov r12, rdi
    mov qword ptr [rbp - 48], rsi
    mov qword ptr [rbp - 56], rdx
    mov qword ptr [rbp - 64], rcx
    mov r14, qword ptr [r12 + 16]
    test r14, r14
    jz .Lmg_miss
    cmp qword ptr [r12], 0
    je .Lmg_miss
    X64_MAP_HASH rsi, r13, 0, ecx
    lea r15, [r14 - 1]
    and r13, r15
.Lmg_prb:
    test r14, r14
    jz .Lmg_miss
    mov rbx, qword ptr [r12]
    lea rax, [r13 + r13 * 2]
    shl rax, 3
    mov r8, qword ptr [rbx + rax]
    test r8, r8
    jz .Lmg_miss
    cmp r8, 1
    jne .Lmg_pnx
    mov rdi, qword ptr [rbx + rax + 8]
    mov rsi, qword ptr [rbp - 48]
    cmp qword ptr [rbp - 64], 0
    jne 3f
    cmp rdi, rsi
    je .Lmg_hit
    jmp .Lmg_pnx
3:  push r14
    push rax
    .byte 0xE8; .long 0
.Lmg_p_seq:
    pop rdx
    pop r14
    test eax, eax
    jz .Lmg_pnx
    mov rax, rdx
    mov rbx, qword ptr [r12]
.Lmg_hit:
    mov rdx, qword ptr [rbx + rax + 16]
    mov rax, qword ptr [rbp - 56]
    test rax, rax
    jz 4f
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], rdx
    jmp .Lmg_ret
4:  mov eax, 1
    jmp .Lmg_ret
.Lmg_pnx:
    inc r13
    and r13, r15
    dec r14
    jmp .Lmg_prb
.Lmg_miss:
    mov rax, qword ptr [rbp - 56]
    test rax, rax
    jz 5f
    mov qword ptr [rax], 0
    mov qword ptr [rax + 8], 0
    jmp .Lmg_ret
5:  xor eax, eax
.Lmg_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_map_get_end:

# __rt_map_remove(rdi=&map, rsi=key, edx=is_str_key) -> rax (1=removed, 0=missing)
.Lrt_map_rem_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24
    mov r12, rdi
    mov qword ptr [rbp - 48], rsi
    mov qword ptr [rbp - 56], rdx
    mov r14, qword ptr [r12 + 16]
    test r14, r14
    jz .Lmr_miss
    cmp qword ptr [r12], 0
    je .Lmr_miss
    X64_MAP_HASH rsi, r13, 0, edx
    lea r15, [r14 - 1]
    and r13, r15
.Lmr_prb:
    test r14, r14
    jz .Lmr_miss
    mov rbx, qword ptr [r12]
    lea rax, [r13 + r13 * 2]
    shl rax, 3
    mov r8, qword ptr [rbx + rax]
    test r8, r8
    jz .Lmr_miss
    cmp r8, 1
    jne .Lmr_pnx
    mov rdi, qword ptr [rbx + rax + 8]
    mov rsi, qword ptr [rbp - 48]
    cmp qword ptr [rbp - 56], 0
    jne 3f
    cmp rdi, rsi
    je .Lmr_hit
    jmp .Lmr_pnx
3:  push r14
    push rax
    .byte 0xE8; .long 0
.Lmr_p_seq:
    pop rdx
    pop r14
    test eax, eax
    jz .Lmr_pnx
    mov rax, rdx
    mov rbx, qword ptr [r12]
.Lmr_hit:
    dec qword ptr [r12 + 8]
    # Backward-shift deletion (Knuth Algorithm R — zero tombstones!)
    lea r14, [r13 + 1]
    and r14, r15
.Lmr_bs_lp:
    lea rcx, [r14 + r14 * 2]
    shl rcx, 3
    cmp qword ptr [rbx + rcx], 0
    je .Lmr_bs_done
    mov rsi, qword ptr [rbx + rcx + 8]
    X64_MAP_HASH rsi, r8, 1, 56
    and r8, r15
    mov r9, r13; sub r9, r8; and r9, r15
    mov r10, r14; sub r10, r8; and r10, r15
    cmp r9, r10
    jae .Lmr_bs_nx
    lea rdx, [r13 + r13 * 2]
    shl rdx, 3
    mov rax, qword ptr [rbx + rcx]
    mov qword ptr [rbx + rdx], rax
    mov rax, qword ptr [rbx + rcx + 8]
    mov qword ptr [rbx + rdx + 8], rax
    mov rax, qword ptr [rbx + rcx + 16]
    mov qword ptr [rbx + rdx + 16], rax
    mov r13, r14
.Lmr_bs_nx:
    inc r14
    and r14, r15
    jmp .Lmr_bs_lp
.Lmr_bs_done:
    lea rdx, [r13 + r13 * 2]
    shl rdx, 3
    mov qword ptr [rbx + rdx], 0
    mov eax, 1
    jmp .Lmr_ret
.Lmr_pnx:
    inc r13
    and r13, r15
    dec r14
    jmp .Lmr_prb
.Lmr_miss:
    xor eax, eax
.Lmr_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_map_rem_end:

# __rt_str_trim(rdi=s) -> rax=trimmed str
.Lrt_str_trim_start:
    push rbx
    push r12
    push r13
    mov r12, rdi
    .byte 0xE8; .long 0
.Ltrm_p_len:
    mov r13, rax
    xor ebx, ebx
1:  cmp rbx, r13
    jae 2f
    movzx eax, byte ptr [r12 + rbx]
    cmp eax, 32; je 10f
    sub eax, 9
    cmp eax, 4; ja 2f
10: inc rbx
    jmp 1b
2:  cmp r13, rbx
    jbe 3f
    movzx eax, byte ptr [r12 + r13 - 1]
    cmp eax, 32; je 20f
    sub eax, 9
    cmp eax, 4; ja 3f
20: dec r13
    jmp 2b
3:  sub r13, rbx
    lea rdi, [r13 + 1]
    .byte 0xE8; .long 0
.Ltrm_p_sa:
    mov rdi, rax
    lea rsi, [r12 + rbx]
    mov rcx, r13
    rep movsb
    mov byte ptr [rax + r13], 0
    pop r13
    pop r12
    pop rbx
    ret
.Lrt_str_trim_end:

# Broadcast ASCII case-fold constants into xmm2..xmm4 (or ymm2..ymm4 when avx2=1).
# Bias the 26 target bytes into [-128,-103]. All other bytes, including UTF-8,
# compare greater and get a zero XOR mask. Input: ebx='A'(65) or 'a'(97). Clobbers edx.
.macro X64_CASE_CONSTS avx2
    mov edx, 128
    sub edx, ebx
    imul edx, edx, 0x01010101
.if \avx2
    vmovd xmm2, edx
    vpbroadcastd ymm2, xmm2
    mov edx, 0x99999999
    vmovd xmm3, edx
    vpbroadcastd ymm3, xmm3
    mov edx, 0x20202020
    vmovd xmm4, edx
    vpbroadcastd ymm4, xmm4
.else
    movd xmm2, edx
    pshufd xmm2, xmm2, 0
    mov edx, 0x99999999
    movd xmm3, edx
    pshufd xmm3, xmm3, 0
    mov edx, 0x20202020
    movd xmm4, edx
    pshufd xmm4, xmm4, 0
.endif
.endm

# Linux x86_64 fast entry for __rt_str_case(rdi=s, esi=mode, rdx=opt_vec_ptr):
# Single-pass 64B/iter SSE2 case-fold + NUL detect into a lock-guarded 64 KiB BSS scratch
# when rdx != 0 (non-escaping local toLower/toUpper), avoiding both strlen and SYS_mmap!
# Contended, escaping, or >= 65472B strings transparently fall through to .Lrt_str_case_start.
.Llin_str_case_fast:
    test rdx, rdx
    jz .Llin_str_case_fast_end
.Llscf_bss:
    lea rax, [rip + 0]                      # patched -> 64B-aligned 65600B BSS scratch
    lea rcx, [rax + 64]
    mov r8, qword ptr [rdx]
    cmp r8, rcx
    je .Llscf_have
    test r8, r8
    jnz .Llin_str_case_fast_end
    lock bts dword ptr [rax + 8], 0
    jc .Llin_str_case_fast_end
.Llscf_have:
    push rbx
    push r12
    push r14
    mov r12, rdi
    mov r14, rdx
    mov rax, rcx                            # dst = scratch + 64
    mov ebx, esi
    shl ebx, 5
    add ebx, 65                             # 'A' (65) or 'a' (97)
    xor ecx, ecx
    # Check cached CPUID AVX2 flag at [rax - 52] (inside scratch 64B header)
    cmp byte ptr [rax - 52], 2
    je .Llscf_avx2
    cmp byte ptr [rax - 52], 1
    je .Llscf_sse2
    push rax
    push rbx
    push rcx
    push rdx
    mov r8, rax
    xor eax, eax
    cpuid
    cmp eax, 7
    jb 91f
    mov eax, 1
    cpuid
    and ecx, 0x18000000
    cmp ecx, 0x18000000
    jne 91f
    xor ecx, ecx
    xgetbv
    and eax, 6
    cmp eax, 6
    jne 91f
    mov eax, 7
    xor ecx, ecx
    cpuid
    test ebx, 0x20
    jz 91f
    mov byte ptr [r8 - 52], 2
    jmp 92f
91: mov byte ptr [r8 - 52], 1
92: pop rdx
    pop rcx
    pop rbx
    pop rax
    cmp byte ptr [rax - 52], 2
    je .Llscf_avx2
.Llscf_sse2:
    X64_CASE_CONSTS 0
    pxor xmm11, xmm11
.Llscf_p1:
    lea r8, [r12 + rcx]
    test r8b, 15
    jz .Llscf_p16
    movzx edx, byte ptr [r12 + rcx]
    test edx, edx
    jz .Llscf_done
    mov edi, edx
    sub edi, ebx
    cmp edi, 26
    sbb edi, edi
    and edi, 32
    xor edx, edi
    mov byte ptr [rax + rcx], dl
    inc rcx
    jmp .Llscf_p1
.Llscf_p16:
    lea r8, [r12 + rcx]
    test r8b, 63
    jz .Llscf_v64
    movaps xmm0, xmmword ptr [r12 + rcx]
    movaps xmm1, xmm0
    pcmpeqb xmm1, xmm11
    pmovmskb edx, xmm1
    test edx, edx
    jnz .Llscf_tail
    movaps xmm1, xmm0
    paddb xmm1, xmm2
    pcmpgtb xmm1, xmm3
    pandn xmm1, xmm4
    pxor xmm0, xmm1
    movups xmmword ptr [rax + rcx], xmm0
    add rcx, 16
    jmp .Llscf_p16
.Llscf_v64:
    cmp rcx, 65472
    jae .Llscf_spill
    movaps xmm0, xmmword ptr [r12 + rcx]
    movaps xmm5, xmmword ptr [r12 + rcx + 16]
    movaps xmm7, xmmword ptr [r12 + rcx + 32]
    movaps xmm9, xmmword ptr [r12 + rcx + 48]
    movaps xmm1, xmm0
    movaps xmm6, xmm7
    pminub xmm1, xmm5
    pminub xmm6, xmm9
    pminub xmm1, xmm6
    pcmpeqb xmm1, xmm11
    pmovmskb edx, xmm1
    test edx, edx
    jnz .Llscf_tail
    movaps xmm1, xmm0
    movaps xmm6, xmm5
    movaps xmm8, xmm7
    movaps xmm10, xmm9
    paddb xmm1, xmm2
    paddb xmm6, xmm2
    paddb xmm8, xmm2
    paddb xmm10, xmm2
    pcmpgtb xmm1, xmm3
    pcmpgtb xmm6, xmm3
    pcmpgtb xmm8, xmm3
    pcmpgtb xmm10, xmm3
    pandn xmm1, xmm4
    pandn xmm6, xmm4
    pandn xmm8, xmm4
    pandn xmm10, xmm4
    pxor xmm0, xmm1
    pxor xmm5, xmm6
    pxor xmm7, xmm8
    pxor xmm9, xmm10
    movups xmmword ptr [rax + rcx], xmm0
    movups xmmword ptr [rax + rcx + 16], xmm5
    movups xmmword ptr [rax + rcx + 32], xmm7
    movups xmmword ptr [rax + rcx + 48], xmm9
    add rcx, 64
    jmp .Llscf_v64
.Llscf_tail:
    movzx edx, byte ptr [r12 + rcx]
    test edx, edx
    jz .Llscf_done
    mov edi, edx
    sub edi, ebx
    cmp edi, 26
    sbb edi, edi
    and edi, 32
    xor edx, edi
    mov byte ptr [rax + rcx], dl
    inc rcx
    jmp .Llscf_tail
.Llscf_done:
    mov byte ptr [rax + rcx], 0
    mov qword ptr [r14], rax
    mov qword ptr [r14 + 8], rcx
    mov qword ptr [r14 + 16], 65536
    pop r14
    pop r12
    pop rbx
    ret
.Llscf_spill:
    mov qword ptr [r14], 0
    mov qword ptr [r14 + 8], 0
    mov qword ptr [r14 + 16], 0
    mov dword ptr [rax - 56], 0
    mov rdi, r12
    sub ebx, 65
    shr ebx, 5
    mov esi, ebx
    mov rdx, r14
    pop r14
    pop r12
    pop rbx
    jmp .Llin_str_case_fast_end
.Llscf_avx2:
.Llscf_ap1:
    lea r8, [r12 + rcx]
    test r8b, 31
    jz .Llscf_ap32_init
    movzx edx, byte ptr [r12 + rcx]
    test edx, edx
    jz .Llscf_done
    mov edi, edx
    sub edi, ebx
    cmp edi, 26
    sbb edi, edi
    and edi, 32
    xor edx, edi
    mov byte ptr [rax + rcx], dl
    inc rcx
    jmp .Llscf_ap1
.Llscf_ap32_init:
    X64_CASE_CONSTS 1
    vpxor ymm11, ymm11, ymm11
.Llscf_ap32:
    lea r8, [r12 + rcx]
    test r8b, 127
    jz .Llscf_v128
    vmovdqa ymm0, ymmword ptr [r12 + rcx]
    vpcmpeqb ymm1, ymm11, ymm0
    vpmovmskb edx, ymm1
    test edx, edx
    jnz .Llscf_tail_avx2
    vpaddb ymm1, ymm0, ymm2
    vpcmpgtb ymm1, ymm1, ymm3
    vpandn ymm1, ymm1, ymm4
    vpxor ymm0, ymm0, ymm1
    vmovdqu ymmword ptr [rax + rcx], ymm0
    add rcx, 32
    jmp .Llscf_ap32
.Llscf_v128:
    cmp rcx, 65408
    jae .Llscf_spill_avx2
    vmovdqa ymm0, ymmword ptr [r12 + rcx]
    vmovdqa ymm5, ymmword ptr [r12 + rcx + 32]
    vmovdqa ymm7, ymmword ptr [r12 + rcx + 64]
    vmovdqa ymm9, ymmword ptr [r12 + rcx + 96]
    vpminub ymm1, ymm0, ymm5
    vpminub ymm6, ymm9, ymm7
    vpminub ymm1, ymm1, ymm6
    vpcmpeqb ymm1, ymm11, ymm1
    vpmovmskb edx, ymm1
    test edx, edx
    jnz .Llscf_tail_avx2
    vpaddb ymm1, ymm0, ymm2
    vpaddb ymm6, ymm5, ymm2
    vpaddb ymm8, ymm7, ymm2
    vpaddb ymm10, ymm9, ymm2
    vpcmpgtb ymm1, ymm1, ymm3
    vpcmpgtb ymm6, ymm6, ymm3
    vpcmpgtb ymm8, ymm8, ymm3
    vpcmpgtb ymm10, ymm10, ymm3
    vpandn ymm1, ymm1, ymm4
    vpandn ymm6, ymm6, ymm4
    vpandn ymm8, ymm8, ymm4
    vpandn ymm10, ymm10, ymm4
    vpxor ymm0, ymm0, ymm1
    vpxor ymm5, ymm5, ymm6
    vpxor ymm7, ymm8, ymm7
    vpxor ymm9, ymm9, ymm10
    vmovdqu ymmword ptr [rax + rcx], ymm0
    vmovdqu ymmword ptr [rax + rcx + 32], ymm5
    vmovdqu ymmword ptr [rax + rcx + 64], ymm7
    vmovdqu ymmword ptr [rax + rcx + 96], ymm9
    add rcx, 128
    jmp .Llscf_v128
.Llscf_tail_avx2:
    vzeroupper
    jmp .Llscf_tail
.Llscf_spill_avx2:
    vzeroupper
    jmp .Llscf_spill
.Llin_str_case_fast_end:

# __rt_str_case(rdi=s, esi=mode: 0=lower, 1=upper, rdx=opt_vec_ptr or 0) -> rax=new str
.Lrt_str_case_start:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r12, rdi
    mov ebx, esi
    mov r14, rdx
    .byte 0xE8; .long 0
.Lcas_p_len:
    mov r13, rax
    test r14, r14
    jnz .Lcas_use_vec
    lea rdi, [r13 + 1]
    .byte 0xE8; .long 0
.Lcas_p_sa:
    jmp .Lcas_have_dst
.Lcas_use_vec:
    lea rsi, [r13 + 1]
    cmp qword ptr [r14 + 16], rsi
    jae 1f
    mov rdi, r14
    mov edx, 1
    .byte 0xE8; .long 0
.Lcas_p_grow:
1:  mov qword ptr [r14 + 8], r13
    mov rax, qword ptr [r14]
.Lcas_have_dst:
    shl ebx, 5
    add ebx, 65                         # first source letter: 'A' or 'a'
    xor ecx, ecx
.Lcas_vec:
    mov rdi, r13
    and rdi, -16
    jz .Lcas_vec_end
    X64_CASE_CONSTS 0
    # 2x unrolled 32-byte SSE2 loop using xmm0..xmm5 (all volatile on Windows x64)
    lea rsi, [rdi - 16]
    cmp rcx, rsi
    jae 2f
1:  movups xmm0, [r12 + rcx]
    movups xmm5, [r12 + rcx + 16]
    movaps xmm1, xmm0
    paddb xmm1, xmm2
    pcmpgtb xmm1, xmm3
    pandn xmm1, xmm4
    pxor xmm0, xmm1
    movups [rax + rcx], xmm0
    movaps xmm1, xmm5
    paddb xmm1, xmm2
    pcmpgtb xmm1, xmm3
    pandn xmm1, xmm4
    pxor xmm5, xmm1
    movups [rax + rcx + 16], xmm5
    add rcx, 32
    cmp rcx, rsi
    jb 1b
2:  cmp rcx, rdi
    jae .Lcas_vec_end
    movups xmm0, [r12 + rcx]
    movaps xmm1, xmm0
    paddb xmm1, xmm2
    pcmpgtb xmm1, xmm3
    pandn xmm1, xmm4
    pxor xmm0, xmm1
    movups [rax + rcx], xmm0
    add rcx, 16
.Lcas_vec_end:
.Lcas_vec64:
    mov rdi, r13
    and rdi, -16
    jz .Lcas_vec64_end
    X64_CASE_CONSTS 0
    # 4x unrolled 64-byte SSE2 loop using xmm0..xmm10 (all volatile on SysV Linux/macOS)
    mov rsi, r13
    and rsi, -64
    jz 2f
1:  movups xmm0, [r12 + rcx]
    movups xmm5, [r12 + rcx + 16]
    movups xmm7, [r12 + rcx + 32]
    movups xmm9, [r12 + rcx + 48]
    movaps xmm1, xmm0
    movaps xmm6, xmm5
    movaps xmm8, xmm7
    movaps xmm10, xmm9
    paddb xmm1, xmm2
    paddb xmm6, xmm2
    paddb xmm8, xmm2
    paddb xmm10, xmm2
    pcmpgtb xmm1, xmm3
    pcmpgtb xmm6, xmm3
    pcmpgtb xmm8, xmm3
    pcmpgtb xmm10, xmm3
    pandn xmm1, xmm4
    pandn xmm6, xmm4
    pandn xmm8, xmm4
    pandn xmm10, xmm4
    pxor xmm0, xmm1
    pxor xmm5, xmm6
    pxor xmm7, xmm8
    pxor xmm9, xmm10
    movups [rax + rcx], xmm0
    movups [rax + rcx + 16], xmm5
    movups [rax + rcx + 32], xmm7
    movups [rax + rcx + 48], xmm9
    add rcx, 64
    cmp rcx, rsi
    jb 1b
2:  cmp rcx, rdi
    jae .Lcas_vec64_end
3:  movups xmm0, [r12 + rcx]
    movaps xmm1, xmm0
    paddb xmm1, xmm2
    pcmpgtb xmm1, xmm3
    pandn xmm1, xmm4
    pxor xmm0, xmm1
    movups [rax + rcx], xmm0
    add rcx, 16
    cmp rcx, rdi
    jb 3b
.Lcas_vec64_end:
.Lcas_tail:
    cmp rcx, r13
    je 2f
1:  movzx edx, byte ptr [r12 + rcx]
    mov edi, edx
    sub edi, ebx
    cmp edi, 26
    sbb edi, edi
    and edi, 32
    xor edx, edi
    mov byte ptr [rax + rcx], dl
    inc rcx
    cmp rcx, r13
    jb 1b
2:  mov byte ptr [rax + r13], 0
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lrt_str_case_end:

# __rt_str_replace(rdi=s, rsi=from, rdx=to) -> rax=new str
.Lrt_str_rep_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    mov qword ptr [rbp - 48], rdi           # s
    mov qword ptr [rbp - 56], rsi           # from
    mov qword ptr [rbp - 64], rdx           # to
    .byte 0xE8; .long 0
.Lrep_p_l1:
    mov qword ptr [rbp - 72], rax           # s_len
    mov rdi, qword ptr [rbp - 56]
    .byte 0xE8; .long 0
.Lrep_p_l2:
    mov qword ptr [rbp - 80], rax           # f_len
    mov rdi, qword ptr [rbp - 64]
    .byte 0xE8; .long 0
.Lrep_p_l3:
    mov qword ptr [rbp - 88], rax           # t_len
    mov r14, qword ptr [rbp - 80]
    test r14, r14
    jnz 1f
    mov rax, qword ptr [rbp - 48]
    jmp .Lrep_ret
1:  # Pass 1: count non-overlapping occurrences -> r15
    xor r15d, r15d
    xor r12d, r12d
    mov r13, qword ptr [rbp - 72]
    mov rbx, qword ptr [rbp - 48]
    mov r8, qword ptr [rbp - 56]
.Lrep_c1:
    lea rax, [r12 + r14]
    cmp rax, r13
    ja .Lrep_alloc
    xor ecx, ecx
.Lrep_m1:
    cmp rcx, r14
    jae .Lrep_hit1
    movzx eax, byte ptr [rbx + r12]
    add rbx, rcx
    movzx eax, byte ptr [rbx + r12]
    sub rbx, rcx
    cmp al, byte ptr [r8 + rcx]
    jne .Lrep_nx1
    inc rcx
    jmp .Lrep_m1
.Lrep_hit1:
    inc r15
    add r12, r14
    jmp .Lrep_c1
.Lrep_nx1:
    inc r12
    jmp .Lrep_c1
.Lrep_alloc:
    # out_len = s_len - cnt * f_len + cnt * t_len
    mov rax, r15
    imul rax, qword ptr [rbp - 88]
    mov rcx, r15
    imul rcx, r14
    add rax, r13
    sub rax, rcx
    mov qword ptr [rbp - 96], rax           # out_len
    lea rdi, [rax + 1]
    .byte 0xE8; .long 0
.Lrep_p_sa:
    mov r9, rax                             # out_ptr
    mov r10, rax                            # dst cursor
    xor r12d, r12d
    mov r13, qword ptr [rbp - 72]
    mov rbx, qword ptr [rbp - 48]
    mov r8, qword ptr [rbp - 56]
.Lrep_c2:
    cmp r12, r13
    jae .Lrep_done
    lea rax, [r12 + r14]
    cmp rax, r13
    ja .Lrep_copy1
    xor ecx, ecx
.Lrep_m2:
    cmp rcx, r14
    jae .Lrep_hit2
    lea rdx, [r12 + rcx]
    movzx eax, byte ptr [rbx + rdx]
    cmp al, byte ptr [r8 + rcx]
    jne .Lrep_copy1
    inc rcx
    jmp .Lrep_m2
.Lrep_hit2:
    mov rdi, r10
    mov rsi, qword ptr [rbp - 64]
    mov rcx, qword ptr [rbp - 88]
    rep movsb
    mov r10, rdi
    add r12, r14
    jmp .Lrep_c2
.Lrep_copy1:
    movzx eax, byte ptr [rbx + r12]
    mov byte ptr [r10], al
    inc r10
    inc r12
    jmp .Lrep_c2
.Lrep_done:
    mov byte ptr [r10], 0
    mov rax, r9
.Lrep_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_str_rep_end:

