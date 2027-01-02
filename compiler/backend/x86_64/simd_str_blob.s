# compiler/backend/x86_64/simd_str_blob.s
# Pure-Assembly x86_64 SSE2 String SIMD + TypeScript String Ext + O(n) In-Place MSB Radix Sort
# Zero libc, zero syscalls, 100% position-independent (0 relocations).
#
# Dispatch header (fixed 5-byte relative jmp entries at +0, +5, +10):
#   +0:  jmp Lsimd_indexof  (rdi=hay, rsi=needle) -> rax=idx or -1
#   +5:  jmp Lstr_ext       (rdi=op, rsi=s, rdx=arg1, rcx=arg2, r8=alloc_fn) -> rax=res
#   +10: jmp Lvec_ops       (rdi=&vec, rsi=arg1, rdx=op_and_sz) -> void (op 3: rax=sum)
.intel_syntax noprefix
.text
.globl _luma_x64_simd_str_start
_luma_x64_simd_str_start:
    .byte 0xE9; .long Lsimd_indexof - (. + 4)
    .byte 0xE9; .long Lstr_ext      - (. + 4)
    .byte 0xE9; .long Lvec_ops      - (. + 4)

# Helper: Lstrlen_sse2(rdi=s) -> rax=len (clobbers r9, xmm0..xmm1; preserves rdi, rsi, rdx, rcx, r8, r10, r11)
Lstrlen_sse2:
    mov rax, rdi
    pxor xmm0, xmm0
Lsl_al:
    test al, 15
    jz Lsl_vec
    cmp byte ptr [rax], 0
    je Lsl_done
    inc rax
    jmp Lsl_al
Lsl_vec:
    movdqa xmm1, xmmword ptr [rax]
    pcmpeqb xmm1, xmm0
    pmovmskb r9d, xmm1
    test r9d, r9d
    jnz Lsl_hit
    add rax, 16
    jmp Lsl_vec
Lsl_hit:
    bsf r9d, r9d
    add rax, r9
Lsl_done:
    sub rax, rdi
    ret

# Helper: Lmemcpy_sse2(rdi=dst, rsi=src, rdx=n)
Lmemcpy_sse2:
    cmp rdx, 16
    jb Lmc_8
Lmc_16:
    movdqu xmm0, xmmword ptr [rsi]
    movdqu xmmword ptr [rdi], xmm0
    add rsi, 16
    add rdi, 16
    sub rdx, 16
    cmp rdx, 16
    jae Lmc_16
Lmc_8:
    cmp rdx, 8
    jb Lmc_1
    mov rax, qword ptr [rsi]
    mov qword ptr [rdi], rax
    add rsi, 8
    add rdi, 8
    sub rdx, 8
Lmc_1:
    test rdx, rdx
    jz Lmc_ret
    mov rcx, rdx
    cld
    rep movsb
Lmc_ret:
    ret

# ============================================================================
# 1. SSE2 indexOf(rdi=hay, rsi=needle) -> rax=idx or -1
# ============================================================================
Lsimd_indexof:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                    # hay
    mov r13, rsi                    # needle

    mov rdi, r13
    call Lstrlen_sse2
    mov r14, rax                    # nlen
    test r14, r14
    jnz Lio_ne
    xor eax, eax
    jmp Lio_ret
Lio_ne:
    mov rdi, r12
    call Lstrlen_sse2
    mov r15, rax                    # hlen
    cmp r14, r15
    ja Lio_nf

    movzx eax, byte ptr [r13]       # first byte
    mov ebx, eax
    movd xmm1, eax
    punpcklbw xmm1, xmm1
    punpcklwd xmm1, xmm1
    pshufd xmm1, xmm1, 0            # xmm1 = splat(first)

    cmp r14, 1
    jne Lio_multi

    # 1-byte SSE2 memchr
    mov r8, r12
    lea r9, [r12 + r15]             # end
    lea r10, [r9 - 16]
Lio1_vec:
    cmp r8, r10
    ja Lio1_tail
    movdqu xmm0, xmmword ptr [r8]
    pcmpeqb xmm0, xmm1
    pmovmskb edx, xmm0
    test edx, edx
    jnz Lio1_hit
    add r8, 16
    jmp Lio1_vec
Lio1_hit:
    bsf edx, edx
    add r8, rdx
    sub r8, r12
    mov rax, r8
    jmp Lio_ret
Lio1_tail:
    cmp r8, r9
    jae Lio_nf
    cmp byte ptr [r8], bl
    je Lio1_f
    inc r8
    jmp Lio1_tail
Lio1_f:
    mov rax, r8
    sub rax, r12
    jmp Lio_ret

Lio_multi:
    lea rcx, [r14 - 1]              # nlen - 1
    movzx edx, byte ptr [r13 + rcx] # last byte
    movd xmm2, edx
    punpcklbw xmm2, xmm2
    punpcklwd xmm2, xmm2
    pshufd xmm2, xmm2, 0            # xmm2 = splat(last)

    mov r8, r12                     # p
    mov r9, r15
    sub r9, r14
    inc r9
    add r9, r12                     # limit = hay + hlen - nlen + 1
    lea r10, [r9 - 16]
Liom_vec:
    cmp r8, r10
    ja Lio_sc
    movdqu xmm0, xmmword ptr [r8]
    movdqu xmm3, xmmword ptr [r8 + rcx]
    pcmpeqb xmm0, xmm1
    pcmpeqb xmm3, xmm2
    pand xmm0, xmm3
    pmovmskb esi, xmm0
    test esi, esi
    jz Liom_next
Liom_cand:
    bsf edi, esi
    lea r11, [r8 + rdi]
    mov rax, 1
Liom_cmp8:
    lea rdi, [rax + 8]
    cmp rdi, rcx
    ja Liom_cmp1
    mov rdi, qword ptr [r11 + rax]
    cmp rdi, qword ptr [r13 + rax]
    jne Liom_miss
    add rax, 8
    jmp Liom_cmp8
Liom_cmp1:
    cmp rax, rcx
    jae Liom_hit
    mov dil, byte ptr [r11 + rax]
    cmp dil, byte ptr [r13 + rax]
    jne Liom_miss
    inc rax
    jmp Liom_cmp1
Liom_hit:
    mov rax, r11
    sub rax, r12
    jmp Lio_ret
Liom_miss:
    lea edi, [esi - 1]
    and esi, edi
    jnz Liom_cand
Liom_next:
    add r8, 16
    jmp Liom_vec

Lio_sc:
    cmp r8, r9
    jae Lio_nf
    cmp byte ptr [r8], bl
    jne Lios_n
    cmp byte ptr [r8 + rcx], dl
    jne Lios_n
    mov rax, 1
Lios_c:
    cmp rax, rcx
    jae Lios_f
    mov dil, byte ptr [r8 + rax]
    cmp dil, byte ptr [r13 + rax]
    jne Lios_n
    inc rax
    jmp Lios_c
Lios_f:
    mov rax, r8
    sub rax, r12
    jmp Lio_ret
Lios_n:
    inc r8
    jmp Lio_sc

Lio_nf:
    mov rax, -1
Lio_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# ============================================================================
# 2. TypeScript String Extended Operations
#    (rdi=op, rsi=s, rdx=arg1, rcx=arg2, r8=alloc_fn) -> rax
# ============================================================================
Lstr_ext:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 24                     # [rsp+0]=arg2, [rsp+8]=alloc_fn, [rsp+16]=slen

    mov r12, rdi                    # op
    mov r13, rsi                    # s
    mov r14, rdx                    # arg1
    mov qword ptr [rsp + 0], rcx    # arg2
    mov qword ptr [rsp + 8], r8     # alloc_fn

    mov rdi, r13
    call Lstrlen_sse2
    mov qword ptr [rsp + 16], rax   # slen
    mov r15, rax

    cmp r12, 0; je Lse_ts
    cmp r12, 1; je Lse_te
    cmp r12, 2; je Lse_rep
    cmp r12, 3; je Lse_ps
    cmp r12, 4; je Lse_pe
    cmp r12, 5; je Lse_lio
    cmp r12, 6; je Lse_ca
    # op 7: charCodeAt
    cmp r14, 0; jl Lse_m1
    cmp r14, r15; jge Lse_m1
    movzx eax, byte ptr [r13 + r14]
    jmp Lse_done
Lse_m1:
    mov rax, -1
    jmp Lse_done

Lse_ca:
    cmp r14, 0; jl Lse_emp
    cmp r14, r15; jge Lse_emp
    mov rdi, 2; call qword ptr [rsp + 8]
    mov cl, byte ptr [r13 + r14]
    mov byte ptr [rax], cl
    mov byte ptr [rax + 1], 0
    jmp Lse_done

Lse_emp:
    mov rdi, 1; call qword ptr [rsp + 8]
    mov byte ptr [rax], 0
    jmp Lse_done

Lse_ts:
    xor ebx, ebx
Lts_l:
    cmp rbx, r15; jae Lts_c
    movzx eax, byte ptr [r13 + rbx]
    cmp al, 32; je Lts_a
    sub eax, 9; cmp eax, 4; jbe Lts_a
    jmp Lts_c
Lts_a:
    inc rbx; jmp Lts_l
Lts_c:
    mov r12, r15; sub r12, rbx      # new_len
    lea rdi, [r12 + 1]; call qword ptr [rsp + 8]
    mov r14, rax                    # dst
    mov rdi, r14; lea rsi, [r13 + rbx]; mov rdx, r12; call Lmemcpy_sse2
    mov byte ptr [r14 + r12], 0
    mov rax, r14
    jmp Lse_done

Lse_te:
    mov r12, r15
Lte_l:
    test r12, r12; jz Lte_c
    movzx eax, byte ptr [r13 + r12 - 1]
    cmp al, 32; je Lte_d
    sub eax, 9; cmp eax, 4; jbe Lte_d
    jmp Lte_c
Lte_d:
    dec r12; jmp Lte_l
Lte_c:
    lea rdi, [r12 + 1]; call qword ptr [rsp + 8]
    mov r14, rax
    mov rdi, r14; mov rsi, r13; mov rdx, r12; call Lmemcpy_sse2
    mov byte ptr [r14 + r12], 0
    mov rax, r14
    jmp Lse_done

Lse_rep:
    cmp r14, 0; jle Lse_emp
    test r15, r15; jz Lse_emp
    mov rbx, r15; imul rbx, r14     # total = slen * n
    lea rdi, [rbx + 1]; call qword ptr [rsp + 8]
    mov r12, rax                    # dst
    mov rdi, r12; mov rsi, r13; mov rdx, r15; call Lmemcpy_sse2
    mov r14, r15                    # filled
Lrep_l:
    cmp r14, rbx; jae Lrep_d
    mov rdx, rbx; sub rdx, r14
    cmp rdx, r14; jbe 1f; mov rdx, r14
1:  push rdx
    lea rdi, [r12 + r14]; mov rsi, r12; call Lmemcpy_sse2
    pop rdx
    add r14, rdx
    jmp Lrep_l
Lrep_d:
    mov byte ptr [r12 + rbx], 0
    mov rax, r12
    jmp Lse_done

Lse_ps:
    cmp r15, r14; jge Lse_orig
    mov rdi, qword ptr [rsp + 0]; call Lstrlen_sse2
    mov rbx, rax                    # fill_len
    test rbx, rbx; jz Lse_orig
    lea rdi, [r14 + 1]; call qword ptr [rsp + 8]
    mov r12, rax                    # dst
    mov r10, r14; sub r10, r15      # pad_bytes
    xor r11d, r11d                  # pos
Lps_l:
    cmp r11, r10; jae Lps_t
    mov rdx, r10; sub rdx, r11
    cmp rdx, rbx; jbe 1f; mov rdx, rbx
1:  push rdx; push r10; push r11
    lea rdi, [r12 + r11]; mov rsi, qword ptr [rsp + 24]; call Lmemcpy_sse2
    pop r11; pop r10; pop rdx
    add r11, rdx
    jmp Lps_l
Lps_t:
    lea rdi, [r12 + r10]; mov rsi, r13; mov rdx, r15; call Lmemcpy_sse2
    mov byte ptr [r12 + r14], 0
    mov rax, r12
    jmp Lse_done

Lse_pe:
    cmp r15, r14; jge Lse_orig
    mov rdi, qword ptr [rsp + 0]; call Lstrlen_sse2
    mov rbx, rax
    test rbx, rbx; jz Lse_orig
    lea rdi, [r14 + 1]; call qword ptr [rsp + 8]
    mov r12, rax
    mov rdi, r12; mov rsi, r13; mov rdx, r15; call Lmemcpy_sse2
    mov r11, r15
Lpe_l:
    cmp r11, r14; jae Lpe_d
    mov rdx, r14; sub rdx, r11
    cmp rdx, rbx; jbe 1f; mov rdx, rbx
1:  push rdx; push r11
    lea rdi, [r12 + r11]; mov rsi, qword ptr [rsp + 16]; call Lmemcpy_sse2
    pop r11; pop rdx
    add r11, rdx
    jmp Lpe_l
Lpe_d:
    mov byte ptr [r12 + r14], 0
    mov rax, r12
    jmp Lse_done

Lse_orig:
    mov rax, r13
    jmp Lse_done

Lse_lio:
    mov rdi, r14; call Lstrlen_sse2
    mov rbx, rax                    # nlen
    test rbx, rbx; jnz Llio_ne
    mov rax, r15
    jmp Lse_done
Llio_ne:
    cmp rbx, r15; ja Lse_m1
    mov r10, r15; sub r10, rbx      # i
    mov dl, byte ptr [r14]
Llio_l:
    cmp byte ptr [r13 + r10], dl
    jne Llio_n
    mov r11, 1
Llio_c:
    cmp r11, rbx; jae Llio_h
    lea rax, [r10 + r11]
    mov cl, byte ptr [r13 + rax]
    cmp cl, byte ptr [r14 + r11]
    jne Llio_n
    inc r11; jmp Llio_c
Llio_h:
    mov rax, r10
    jmp Lse_done
Llio_n:
    test r10, r10; jz Lse_m1
    dec r10; jmp Llio_l

Lse_done:
    add rsp, 24
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# ============================================================================
# 3. Vector Native Operations (O(n) In-Place MSB American Flag Radix Sort, Reverse, Fill, Sum)
#    (rdi=&vec, rsi=arg1, rdx=op_and_sz) -> void (op 3: rax=sum)
# ============================================================================
Lvec_ops:
    mov eax, edx
    and eax, 255
    mov r8, qword ptr [rdi]         # data
    mov r9, qword ptr [rdi + 8]     # len
    cmp eax, 1; je Lvo_rev
    cmp eax, 2; je Lvo_fill
    cmp eax, 3; je Lvo_sum

    # op 0: sort(data=r8, len=r9, kind=rsi)
    cmp r9, 1; jle Lvo_done
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    mov r12, r8                     # data
    mov r13, r9                     # len
    mov r14, rsi                    # kind
    mov rbx, 0x8000000000000000

    cmp r14, 1; je Lvs_go
    xor ecx, ecx
    cmp r14, 0; jne Lvs_pre_f
Lvs_pre_i:
    xor qword ptr [r12 + rcx * 8], rbx
    inc rcx; cmp rcx, r13; jb Lvs_pre_i
    jmp Lvs_go
Lvs_pre_f:
    lea r8, [rbx - 1]               # 0x7FFFFFFFFFFFFFFF (abs mask)
    mov r9, 0x7FF0000000000000      # +Inf
    mov r10, 0x7FF8000000000000     # +qNaN (canonical NaN -> sorts last, #379)
Lvs_pre_f_l:
    mov rax, qword ptr [r12 + rcx * 8]
    mov rdx, rax
    and rdx, r8                     # |bits|
    cmp rdx, r9                     # |bits| > +Inf iff NaN
    cmova rax, r10                  # canonicalize any NaN to +qNaN
    mov rdx, rax; sar rdx, 63; or rdx, rbx
    xor rax, rdx
    mov qword ptr [r12 + rcx * 8], rax
    inc rcx; cmp rcx, r13; jb Lvs_pre_f_l

Lvs_go:
    mov rdi, r12; mov rsi, r13; mov edx, 56
    call Lmsb_radix

    cmp r14, 1; je Lvs_done
    xor ecx, ecx
    cmp r14, 0; jne Lvs_post_f
Lvs_post_i:
    xor qword ptr [r12 + rcx * 8], rbx
    inc rcx; cmp rcx, r13; jb Lvs_post_i
    jmp Lvs_done
Lvs_post_f:
    mov rax, qword ptr [r12 + rcx * 8]
    mov rdx, rax; sar rdx, 63; not rdx; or rdx, rbx
    xor rax, rdx
    mov qword ptr [r12 + rcx * 8], rax
    inc rcx; cmp rcx, r13; jb Lvs_post_f

Lvs_done:
    pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# Lmsb_radix(rdi=arr, rsi=n, edx=shift)
Lmsb_radix:
    cmp rsi, 32
    ja Lmr_big
    mov rcx, 1
Lins_o:
    cmp rcx, rsi; jae Lins_d
    mov rax, qword ptr [rdi + rcx * 8]
    mov r8, rcx
Lins_i:
    test r8, r8; jz Lins_p
    mov r9, qword ptr [rdi + r8 * 8 - 8]
    cmp r9, rax; jbe Lins_p
    mov qword ptr [rdi + r8 * 8], r9
    dec r8; jmp Lins_i
Lins_p:
    mov qword ptr [rdi + r8 * 8], rax
    inc rcx; jmp Lins_o
Lins_d:
    ret

Lmr_big:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 2048                   # [rsp]=cur[256] u32, [rsp+1024]=end[256] u32
    mov r12, rdi                    # arr
    mov r13, rsi                    # n
    mov r14d, edx                   # shift

Lmr_tl:
    pxor xmm0, xmm0
    lea rdi, [rsp + 1024]
    mov ecx, 64
Lmr_z:
    movdqu xmmword ptr [rdi], xmm0
    add rdi, 16; dec ecx; jnz Lmr_z

    lea rdi, [rsp + 1024]
    mov ecx, r14d
    mov rax, qword ptr [r12]
    shr rax, cl; and eax, 255; mov r15d, eax # first_b
    xor r8d, r8d
Lmr_h:
    mov rax, qword ptr [r12 + r8 * 8]
    shr rax, cl; and eax, 255
    inc dword ptr [rdi + rax * 4]
    inc r8; cmp r8, r13; jb Lmr_h

    mov eax, dword ptr [rdi + r15 * 4]
    cmp rax, r13
    jne Lmr_pref
    test r14d, r14d; jz Lmr_ex
    sub r14d, 8
    jmp Lmr_tl

Lmr_pref:
    xor eax, eax                    # sum
    xor ebx, ebx                    # b
Lmr_pl:
    mov edx, dword ptr [rsp + 1024 + rbx * 4]
    mov dword ptr [rsp + rbx * 4], eax
    add eax, edx
    mov dword ptr [rsp + 1024 + rbx * 4], eax
    inc rbx; cmp rbx, 256; jb Lmr_pl

    # In-place American Flag cyclic permutation
    xor ebx, ebx                    # b
    mov ecx, r14d
Lmr_pb:
    mov r8d, dword ptr [rsp + rbx * 4]        # i
    mov r9d, dword ptr [rsp + 1024 + rbx * 4] # lim
Lmr_pi:
    cmp r8d, r9d; jae Lmr_pnb
    mov rax, qword ptr [r12 + r8 * 8]
    mov rdx, rax; shr rdx, cl; and edx, 255
    cmp rdx, rbx; je Lmr_pst
Lmr_cyc:
    mov r10d, dword ptr [rsp + rdx * 4]
    lea r11d, [r10d + 1]
    mov dword ptr [rsp + rdx * 4], r11d
    xchg rax, qword ptr [r12 + r10 * 8]
    mov rdx, rax; shr rdx, cl; and edx, 255
    cmp rdx, rbx; jne Lmr_cyc
    mov qword ptr [r12 + r8 * 8], rax
Lmr_pst:
    inc r8d; jmp Lmr_pi
Lmr_pnb:
    mov dword ptr [rsp + rbx * 4], r8d
    inc rbx; cmp rbx, 256; jb Lmr_pb

    test r14d, r14d; jz Lmr_ex
    sub r14d, 8                     # next_shift
    xor r15d, r15d                  # prev_end
    xor ebx, ebx                    # b
Lmr_rb:
    mov eax, dword ptr [rsp + 1024 + rbx * 4]
    mov rsi, rax; sub rsi, r15
    cmp rsi, 1; jbe Lmr_rn
    lea rdi, [r12 + r15 * 8]
    mov edx, r14d
    mov r15, rax
    call Lmsb_radix
    jmp Lmr_ra
Lmr_rn:
    mov r15, rax
Lmr_ra:
    inc rbx; cmp rbx, 256; jb Lmr_rb

Lmr_ex:
    add rsp, 2048
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

Lvo_rev:
    cmp r9, 1; jle Lvo_done
    xor ecx, ecx; lea r10, [r9 - 1]
    cmp rsi, 8; je Lvr8
    cmp rsi, 4; je Lvr4
    cmp rsi, 2; je Lvr2
Lvr1:
    cmp rcx, r10; jae Lvo_done
    mov al, byte ptr [r8 + rcx]; mov dl, byte ptr [r8 + r10]
    mov byte ptr [r8 + rcx], dl; mov byte ptr [r8 + r10], al
    inc rcx; dec r10; jmp Lvr1
Lvr2:
    cmp rcx, r10; jae Lvo_done
    mov ax, word ptr [r8 + rcx * 2]; mov dx, word ptr [r8 + r10 * 2]
    mov word ptr [r8 + rcx * 2], dx; mov word ptr [r8 + r10 * 2], ax
    inc rcx; dec r10; jmp Lvr2
Lvr4:
    cmp rcx, r10; jae Lvo_done
    mov eax, dword ptr [r8 + rcx * 4]; mov edx, dword ptr [r8 + r10 * 4]
    mov dword ptr [r8 + rcx * 4], edx; mov dword ptr [r8 + r10 * 4], eax
    inc rcx; dec r10; jmp Lvr4
Lvr8:
    cmp rcx, r10; jae Lvo_done
    mov rax, qword ptr [r8 + rcx * 8]; mov rdx, qword ptr [r8 + r10 * 8]
    mov qword ptr [r8 + rcx * 8], rdx; mov qword ptr [r8 + r10 * 8], rax
    inc rcx; dec r10; jmp Lvr8

Lvo_fill:
    test r9, r9; jz Lvo_done
    shr rdx, 8
    mov rax, rsi
    mov rdi, r8
    mov rcx, r9
    cld
    cmp rdx, 8; je Lvf8
    cmp rdx, 4; je Lvf4
    cmp rdx, 2; je Lvf2
    rep stosb; ret
Lvf2: rep stosw; ret
Lvf4: rep stosd; ret
Lvf8: rep stosq
Lvo_done:
    ret

# op 3: 4x-unrolled SSE2 paddq sum (r8=data, r9=len) -> rax=sum
Lvo_sum:
    pxor xmm0, xmm0
    pxor xmm1, xmm1
    pxor xmm2, xmm2
    pxor xmm3, xmm3
Lvs_8:
    cmp r9, 8; jb Lvs_t
    paddq xmm0, xmmword ptr [r8]
    paddq xmm1, xmmword ptr [r8 + 16]
    paddq xmm2, xmmword ptr [r8 + 32]
    paddq xmm3, xmmword ptr [r8 + 48]
    add r8, 64
    sub r9, 8
    jmp Lvs_8
Lvs_t:
    paddq xmm0, xmm1
    paddq xmm2, xmm3
    paddq xmm0, xmm2
    pshufd xmm1, xmm0, 0xEE
    paddq xmm0, xmm1
    movq rax, xmm0
Lvs_1:
    test r9, r9; jz Lvs_ret
    add rax, qword ptr [r8]
    add r8, 8
    dec r9
    jmp Lvs_1
Lvs_ret:
    ret
