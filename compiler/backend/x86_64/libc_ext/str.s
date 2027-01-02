# compiler/backend/x86_64/libc_ext/str.s
# Memory and string builtins. SSE2 is the baseline; AVX2 is used for long
# copies when the CPU and kernel support it. Reads that may pass the end of a
# string are aligned, or checked so that they never enter another page.

# memcpy shares memmove's code, so overlapping memcpy calls are harmless.
LCFN memcpy, 4
    jmp lc_memmove

LCFN memmove, 4
    mov rax, rdi
    cmp rdx, 16
    jb 10f
    cmp rdx, 32
    ja 1f
    movups xmm0, xmmword ptr [rsi]
    movups xmm1, xmmword ptr [rsi + rdx - 16]
    movups xmmword ptr [rdi], xmm0
    movups xmmword ptr [rdi + rdx - 16], xmm1
    ret
1:  cmp rdx, 64
    ja 2f
    movups xmm0, xmmword ptr [rsi]
    movups xmm1, xmmword ptr [rsi + 16]
    movups xmm2, xmmword ptr [rsi + rdx - 32]
    movups xmm3, xmmword ptr [rsi + rdx - 16]
    movups xmmword ptr [rdi], xmm0
    movups xmmword ptr [rdi + 16], xmm1
    movups xmmword ptr [rdi + rdx - 32], xmm2
    movups xmmword ptr [rdi + rdx - 16], xmm3
    ret
2:  # Keep both ends in registers: the loop may overwrite them in the source.
    movups xmm4, xmmword ptr [rsi]
    movups xmm5, xmmword ptr [rsi + 16]
    movups xmm6, xmmword ptr [rsi + 32]
    movups xmm7, xmmword ptr [rsi + 48]
    movups xmm8, xmmword ptr [rsi + rdx - 64]
    movups xmm9, xmmword ptr [rsi + rdx - 48]
    movups xmm10, xmmword ptr [rsi + rdx - 32]
    movups xmm11, xmmword ptr [rsi + rdx - 16]
    lea r8, [rdi + rdx]         # end of destination
    cmp rdx, 128
    jbe 9f
    mov rcx, rdi
    sub rcx, rsi
    jz 99f
    cmp rcx, rdx
    jb 5f                       # destination starts inside the source
    # Forward, destination aligned to 32.
    lea rcx, [rdi + 32]
    and rcx, -32
    sub rcx, rdi
    add rsi, rcx
    lea r9, [rdi + rcx]
    lea r10, [r8 - 64]
    cmp rdx, 1024
    jae 4f
3:  movups xmm0, xmmword ptr [rsi]
    movups xmm1, xmmword ptr [rsi + 16]
    movups xmm2, xmmword ptr [rsi + 32]
    movups xmm3, xmmword ptr [rsi + 48]
    movaps xmmword ptr [r9], xmm0
    movaps xmmword ptr [r9 + 16], xmm1
    movaps xmmword ptr [r9 + 32], xmm2
    movaps xmmword ptr [r9 + 48], xmm3
    add rsi, 64
    add r9, 64
    cmp r9, r10
    jb 3b
    jmp 9f
4:  mov r11, rax
    CPU_FLAGS
    test eax, CPU_AVX2
    mov rax, r11
    jz 3b
    lea r11, [r8 - 128]
41: vmovdqu ymm0, ymmword ptr [rsi]
    vmovdqu ymm1, ymmword ptr [rsi + 32]
    vmovdqu ymm2, ymmword ptr [rsi + 64]
    vmovdqu ymm3, ymmword ptr [rsi + 96]
    vmovdqa ymmword ptr [r9], ymm0
    vmovdqa ymmword ptr [r9 + 32], ymm1
    vmovdqa ymmword ptr [r9 + 64], ymm2
    vmovdqa ymmword ptr [r9 + 96], ymm3
    sub rsi, -128
    sub r9, -128
    cmp r9, r11
    jb 41b
    vzeroupper                  # keeps the low halves of xmm4-xmm11
    cmp r9, r10
    jb 3b
    jmp 9f
5:  # Backward, destination end aligned to 16.
    mov r9, r8
    and r9, -16
    mov rcx, r8
    sub rcx, r9
    lea rsi, [rsi + rdx]
    sub rsi, rcx
    lea r10, [rdi + 64]
6:  movups xmm0, xmmword ptr [rsi - 16]
    movups xmm1, xmmword ptr [rsi - 32]
    movups xmm2, xmmword ptr [rsi - 48]
    movups xmm3, xmmword ptr [rsi - 64]
    movaps xmmword ptr [r9 - 16], xmm0
    movaps xmmword ptr [r9 - 32], xmm1
    movaps xmmword ptr [r9 - 48], xmm2
    movaps xmmword ptr [r9 - 64], xmm3
    sub rsi, 64
    sub r9, 64
    cmp r9, r10
    ja 6b
9:  movups xmmword ptr [rdi], xmm4
    movups xmmword ptr [rdi + 16], xmm5
    movups xmmword ptr [rdi + 32], xmm6
    movups xmmword ptr [rdi + 48], xmm7
    movups xmmword ptr [r8 - 64], xmm8
    movups xmmword ptr [r8 - 48], xmm9
    movups xmmword ptr [r8 - 32], xmm10
    movups xmmword ptr [r8 - 16], xmm11
99: ret
10: cmp edx, 8
    jb 11f
    mov rcx, qword ptr [rsi]
    mov r8, qword ptr [rsi + rdx - 8]
    mov qword ptr [rdi], rcx
    mov qword ptr [rdi + rdx - 8], r8
    ret
11: cmp edx, 4
    jb 12f
    mov ecx, dword ptr [rsi]
    mov r8d, dword ptr [rsi + rdx - 4]
    mov dword ptr [rdi], ecx
    mov dword ptr [rdi + rdx - 4], r8d
    ret
12: test edx, edx
    jz 99b
    movzx ecx, byte ptr [rsi]
    movzx r8d, byte ptr [rsi + rdx - 1]
    shr edx, 1
    movzx r9d, byte ptr [rsi + rdx]
    mov byte ptr [rdi + rdx], r9b
    mov byte ptr [rdi], cl
    jc 13f
    mov byte ptr [rdi + 1], r8b # size 2
    ret
13: lea edx, [rdx + rdx]        # size 1 or 3
    mov byte ptr [rdi + rdx], r8b
    ret

LCFN memcmp, 4
    cmp rdx, 16
    jb 5f
    lea r8, [rdx - 16]          # offset of the last full block
    xor ecx, ecx
    cmp rdx, 128
    jae 10f
1:  movups xmm0, xmmword ptr [rdi + rcx]
    movups xmm1, xmmword ptr [rsi + rcx]
    pcmpeqb xmm0, xmm1
    pmovmskb eax, xmm0
    sub eax, 0xFFFF
    jnz 3f
    cmp rcx, r8
    jae 2f
    add rcx, 16
    cmp rcx, r8
    jb 1b
    mov rcx, r8
    jmp 1b
2:  ret                         # eax = 0
3:  bsf eax, eax
    add rcx, rax
    movzx eax, byte ptr [rdi + rcx]
    movzx ecx, byte ptr [rsi + rcx]
    sub eax, ecx
    ret
5:  cmp edx, 8
    jb 6f
    mov rax, qword ptr [rdi]
    mov rcx, qword ptr [rsi]
    cmp rax, rcx
    jne 7f
    mov rax, qword ptr [rdi + rdx - 8]
    mov rcx, qword ptr [rsi + rdx - 8]
    cmp rax, rcx
    jne 7f
    xor eax, eax
    ret
6:  xor r8d, r8d
61: cmp r8, rdx
    je 62f
    movzx eax, byte ptr [rdi + r8]
    movzx ecx, byte ptr [rsi + r8]
    inc r8
    sub eax, ecx
    jz 61b
    ret
62: xor eax, eax
    ret
7:  bswap rax
    bswap rcx
    cmp rax, rcx
    sbb eax, eax
    or eax, 1
    ret
10: # Skip equal 64-byte groups; the loop above locates the difference.
    lea r9, [rdx - 64]
    CPU_FLAGS
    test eax, CPU_AVX2
    jnz 13f
11: movups xmm0, xmmword ptr [rdi + rcx]
    movups xmm1, xmmword ptr [rsi + rcx]
    pcmpeqb xmm0, xmm1
    movups xmm2, xmmword ptr [rdi + rcx + 16]
    movups xmm3, xmmword ptr [rsi + rcx + 16]
    pcmpeqb xmm2, xmm3
    movups xmm4, xmmword ptr [rdi + rcx + 32]
    movups xmm5, xmmword ptr [rsi + rcx + 32]
    pcmpeqb xmm4, xmm5
    movups xmm6, xmmword ptr [rdi + rcx + 48]
    movups xmm7, xmmword ptr [rsi + rcx + 48]
    pcmpeqb xmm6, xmm7
    pand xmm0, xmm2
    pand xmm4, xmm6
    pand xmm0, xmm4
    pmovmskb eax, xmm0
    cmp eax, 0xFFFF
    jne 1b
    add rcx, 64
    cmp rcx, r9
    jbe 11b
12: cmp rcx, r8
    jbe 1b
    mov rcx, r8
    jmp 1b
13: lea r10, [rdx - 128]
130: cmp rcx, r10
    ja 131f
    vmovdqu ymm0, ymmword ptr [rdi + rcx]
    vmovdqu ymm1, ymmword ptr [rdi + rcx + 32]
    vmovdqu ymm2, ymmword ptr [rdi + rcx + 64]
    vmovdqu ymm3, ymmword ptr [rdi + rcx + 96]
    vpxor ymm0, ymm0, ymmword ptr [rsi + rcx]
    vpxor ymm1, ymm1, ymmword ptr [rsi + rcx + 32]
    vpxor ymm2, ymm2, ymmword ptr [rsi + rcx + 64]
    vpxor ymm3, ymm3, ymmword ptr [rsi + rcx + 96]
    vpor ymm0, ymm0, ymm1
    vpor ymm2, ymm2, ymm3
    vpor ymm0, ymm0, ymm2
    vptest ymm0, ymm0
    jnz 131f
    sub rcx, -128
    jmp 130b
131: cmp rcx, r9
    ja 15f
132: vmovdqu ymm0, ymmword ptr [rdi + rcx]
    vpcmpeqb ymm0, ymm0, ymmword ptr [rsi + rcx]
    vmovdqu ymm1, ymmword ptr [rdi + rcx + 32]
    vpcmpeqb ymm1, ymm1, ymmword ptr [rsi + rcx + 32]
    vpand ymm0, ymm0, ymm1
    vpmovmskb eax, ymm0
    cmp eax, -1
    jne 14f
    add rcx, 64
    cmp rcx, r9
    jbe 132b
15: vzeroupper
    jmp 12b
14: vzeroupper
    jmp 1b

# lc_zero(rdi = bytes, rdx = count >= 64). Preserves rax.
LCFN zero, 4
    mov r8, rax
    lea rcx, [rdi + rdx - 64]
    CPU_FLAGS
    test eax, CPU_AVX2
    mov rax, r8
    pxor xmm0, xmm0
    jz 2f
    vpxor xmm0, xmm0, xmm0
1:  vmovdqu ymmword ptr [rdi], ymm0
    vmovdqu ymmword ptr [rdi + 32], ymm0
    add rdi, 64
    cmp rdi, rcx
    jb 1b
    vmovdqu ymmword ptr [rcx], ymm0
    vmovdqu ymmword ptr [rcx + 32], ymm0
    vzeroupper
    ret
2:  movups xmmword ptr [rdi], xmm0
    movups xmmword ptr [rdi + 16], xmm0
    movups xmmword ptr [rdi + 32], xmm0
    movups xmmword ptr [rdi + 48], xmm0
    add rdi, 64
    cmp rdi, rcx
    jb 2b
    movups xmmword ptr [rcx], xmm0
    movups xmmword ptr [rcx + 16], xmm0
    movups xmmword ptr [rcx + 32], xmm0
    movups xmmword ptr [rcx + 48], xmm0
    ret

LCFN strlen, 4
    mov rax, rdi
    and rax, -16
    pxor xmm0, xmm0
    mov ecx, edi
    and ecx, 15
    movaps xmm1, xmmword ptr [rax]
    pcmpeqb xmm1, xmm0
    pmovmskb edx, xmm1
    shr edx, cl
    test edx, edx
    jz 1f
    bsf eax, edx
    ret
1:  add rax, 16
    test al, 63
    jz 2f
    movaps xmm1, xmmword ptr [rax]
    pcmpeqb xmm1, xmm0
    pmovmskb edx, xmm1
    test edx, edx
    jz 1b
    jmp 4f
2:  movaps xmm1, xmmword ptr [rax]          # one cache line at a time
    pminub xmm1, xmmword ptr [rax + 16]
    movaps xmm2, xmmword ptr [rax + 32]
    pminub xmm2, xmmword ptr [rax + 48]
    pminub xmm1, xmm2
    pcmpeqb xmm1, xmm0
    pmovmskb edx, xmm1
    add rax, 64
    test edx, edx
    jz 2b
    sub rax, 64
3:  movaps xmm1, xmmword ptr [rax]
    pcmpeqb xmm1, xmm0
    pmovmskb edx, xmm1
    test edx, edx
    jnz 4f
    add rax, 16
    jmp 3b
4:  bsf edx, edx
    add rax, rdx
    sub rax, rdi
    ret

# lc_strnlen(text, max): reads only aligned blocks that start before the limit.
LCFN strnlen
    mov rax, rsi
    test rsi, rsi
    jz 9f
    mov rdx, rdi
    and rdx, -16
    pxor xmm0, xmm0
    mov ecx, edi
    and ecx, 15
    movaps xmm1, xmmword ptr [rdx]
    pcmpeqb xmm1, xmm0
    pmovmskb r8d, xmm1
    shr r8d, cl
    test r8d, r8d
    jz 1f
    bsf r8d, r8d
    cmp r8, rax
    cmovb rax, r8
    ret
1:  add rdx, 16
    mov r9, rdx
    sub r9, rdi
    cmp r9, rax
    jae 9f
    movaps xmm1, xmmword ptr [rdx]
    pcmpeqb xmm1, xmm0
    pmovmskb r8d, xmm1
    test r8d, r8d
    jz 1b
    bsf r8d, r8d
    add r9, r8
    cmp r9, rax
    cmovb rax, r9
9:  ret

LCFN strcmp, 4
    xor ecx, ecx
    pxor xmm3, xmm3
1:  lea eax, [rdi + rcx]
    lea edx, [rsi + rcx]
    and eax, 4095
    and edx, 4095
    cmp eax, 4080
    ja 4f
    cmp edx, 4080
    ja 4f
2:  movups xmm0, xmmword ptr [rdi + rcx]
    movups xmm1, xmmword ptr [rsi + rcx]
    pcmpeqb xmm1, xmm0
    pcmpeqb xmm0, xmm3
    pandn xmm0, xmm1            # equal and not NUL
    pmovmskb eax, xmm0
    sub eax, 0xFFFF
    jnz 3f
    add rcx, 16
    jmp 1b
3:  bsf eax, eax
    add rcx, rax
    movzx eax, byte ptr [rdi + rcx]
    movzx edx, byte ptr [rsi + rcx]
    sub eax, edx
    ret
4:  mov r8d, 16                 # cross the page boundary bytewise
5:  movzx eax, byte ptr [rdi + rcx]
    movzx edx, byte ptr [rsi + rcx]
    cmp eax, edx
    jne 6f
    test eax, eax
    jz 7f
    inc rcx
    dec r8d
    jnz 5b
    jmp 1b
6:  sub eax, edx
7:  ret

# Case folding covers A-Z only, as in the C locale.
LCFN strcasecmp
    mov rdx, -1
    jmp lc_strncasecmp

LCFN strncasecmp
    xor ecx, ecx
    movaps xmm5, xmmword ptr [rip + 8f]
    movaps xmm6, xmmword ptr [rip + 8f + 16]
    movaps xmm7, xmmword ptr [rip + 8f + 32]
    pxor xmm4, xmm4
1:  mov r9, rdx
    sub r9, rcx
    jz 9f
    cmp r9, 16
    jb 4f
    lea eax, [rdi + rcx]
    lea r8d, [rsi + rcx]
    and eax, 4095
    and r8d, 4095
    cmp eax, 4080
    ja 3f
    cmp r8d, 4080
    ja 3f
    movups xmm0, xmmword ptr [rdi + rcx]
    movups xmm1, xmmword ptr [rsi + rcx]
    movaps xmm2, xmm0
    paddb xmm2, xmm5            # A-Z becomes the 26 smallest signed values
    movaps xmm3, xmm6
    pcmpgtb xmm3, xmm2
    pand xmm3, xmm7
    por xmm3, xmm0              # folded a
    movaps xmm2, xmm1
    paddb xmm2, xmm5
    movaps xmm8, xmm6
    pcmpgtb xmm8, xmm2
    pand xmm8, xmm7
    por xmm8, xmm1              # folded b
    pcmpeqb xmm3, xmm8
    pcmpeqb xmm0, xmm4
    pandn xmm0, xmm3
    pmovmskb eax, xmm0
    sub eax, 0xFFFF
    jnz 2f
    add rcx, 16
    jmp 1b
2:  bsf eax, eax
    add rcx, rax
    mov r9d, 1
    jmp 4f
3:  mov r9d, 16
4:  movzx eax, byte ptr [rdi + rcx]
    movzx r8d, byte ptr [rsi + rcx]
    lea r10d, [rax - 65]
    lea r11d, [rax + 32]
    cmp r10d, 26
    cmovb eax, r11d
    lea r10d, [r8 - 65]
    lea r11d, [r8 + 32]
    cmp r10d, 26
    cmovb r8d, r11d
    cmp eax, r8d
    jne 5f
    test eax, eax
    jz 9f
    inc rcx
    dec r9
    jnz 4b
    jmp 1b
5:  sub eax, r8d
    ret
9:  xor eax, eax
    ret
    .p2align 4
8:  .fill 16, 1, 0x3F           # 128 - 'A'
    .fill 16, 1, 0x9A           # -128 + 26
    .fill 16, 1, 0x20

LCFN strchr, 4
    movzx eax, sil
    imul eax, eax, 0x01010101
    movd xmm1, eax
    pshufd xmm1, xmm1, 0
    pxor xmm0, xmm0
    mov ecx, edi
    and ecx, 15
    and rdi, -16
    movaps xmm2, xmmword ptr [rdi]
    movaps xmm3, xmm2
    pcmpeqb xmm2, xmm1
    pcmpeqb xmm3, xmm0
    por xmm2, xmm3
    pmovmskb eax, xmm2
    shr eax, cl
    shl eax, cl
    test eax, eax
    jnz 2f
1:  add rdi, 16
    movaps xmm2, xmmword ptr [rdi]
    movaps xmm3, xmm2
    pcmpeqb xmm2, xmm1
    pcmpeqb xmm3, xmm0
    por xmm2, xmm3
    pmovmskb eax, xmm2
    test eax, eax
    jz 1b
2:  bsf eax, eax
    add rax, rdi
    cmp byte ptr [rax], sil
    jne 3f
    ret
3:  xor eax, eax
    ret

LCFN strdup
    push rbx
    mov rbx, rdi
    call lc_strlen
    mov rsi, rax
    mov rdi, rbx
    pop rbx
    jmp lc_dupn

LCFN strndup
    push rbx
    mov rbx, rdi
    call lc_strnlen
    mov rsi, rax
    mov rdi, rbx
    pop rbx
    jmp lc_dupn

# lc_dupn(rdi = bytes, rsi = count): copy and add a NUL
LCFN dupn
    push rbx; push r12
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + 1]
    call lc_alloc
    test rax, rax
    jz 1f
    mov byte ptr [rax + r12], 0
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    call lc_memcpy
1:  pop r12; pop rbx
    ret

LCFN strstr
    movzx eax, byte ptr [rsi]
    test eax, eax
    jz 8f
    push rbx; push r12
    mov rbx, rsi
    mov esi, eax
    call lc_strchr              # skip to the first candidate
    test rax, rax
    jz 7f
    cmp byte ptr [rbx + 1], 0
    je 7f
    mov r12, rax
    mov rdi, rbx
    call lc_strlen
    push rax
    mov rdi, r12
    call lc_strlen
    mov rsi, rax
    pop rcx
    mov rdx, rbx
    mov rdi, r12
    pop r12; pop rbx
    jmp lc_memmem
7:  pop r12; pop rbx
    ret
8:  mov rax, rdi
    ret

# memmem: an AVX2 (when supported) or SSE2 filter compares the first and last
# needle bytes and checks candidates directly. Checking work is limited; once
# the limit is spent the search continues with Two-Way, so the worst case stays linear.
LCFN memmem, 4
    test rcx, rcx
    jnz 1f
    mov rax, rdi
    ret
1:  cmp rcx, rsi
    ja 99f
    push rbx; push rbp; push r12; push r13; push r14; push r15
    mov rbx, rdi                # position
    lea r12, [rdi + rsi]
    sub r12, rcx                # last possible match
    mov r13, rdx                # needle
    mov r14, rcx                # needle size
    lea r15, [rsi + rcx]
    shr r15, 1
    add r15, 1024               # checking budget in bytes
    # AVX2 fast path: 64 bytes/iter (2x32B) when haystack window >= 64
    lea rax, [rbx + 63]
    cmp rax, r12
    ja 15f
    CPU_FLAGS
    test eax, CPU_AVX2
    jz 15f
    vpbroadcastb ymm6, byte ptr [r13]
    vpbroadcastb ymm7, byte ptr [r13 + r14 - 1]
    lea r8, [r12 - 63]
    lea r9, [r14 - 1]
.p2align 4
20: vmovdqu ymm0, ymmword ptr [rbx]
    vmovdqu ymm1, ymmword ptr [rbx + r9]
    vmovdqu ymm2, ymmword ptr [rbx + 32]
    vmovdqu ymm3, ymmword ptr [rbx + r9 + 32]
    vpcmpeqb ymm0, ymm0, ymm6
    vpcmpeqb ymm1, ymm1, ymm7
    vpcmpeqb ymm2, ymm2, ymm6
    vpcmpeqb ymm3, ymm3, ymm7
    vpand ymm0, ymm0, ymm1
    vpand ymm2, ymm2, ymm3
    vpor ymm4, ymm0, ymm2
    vptest ymm4, ymm4
    jnz 24f
21: add rbx, 64
    cmp rbx, r8
    jbe 20b
    # Single 32B AVX2 block if remaining >= 32
22: lea rax, [rbx + 31]
    cmp rax, r12
    ja 28f
    vmovdqu ymm0, ymmword ptr [rbx]
    vmovdqu ymm1, ymmword ptr [rbx + r9]
    vpcmpeqb ymm0, ymm0, ymm6
    vpcmpeqb ymm1, ymm1, ymm7
    vpand ymm0, ymm0, ymm1
    vpmovmskb ebp, ymm0
    test ebp, ebp
    jnz 26f
23: add rbx, 32
    jmp 22b
24: vpmovmskb ebp, ymm0
    vpmovmskb r10d, ymm2
    shl r10, 32
    mov eax, ebp
    or r10, rax                 # 64-bit candidate mask across [rbx..rbx+63]
25: bsf rax, r10
    add rax, rbx
    xor ecx, ecx
251: cmp rcx, r14
    je 29f
    movzx edx, byte ptr [rax + rcx]
    cmp dl, byte ptr [r13 + rcx]
    jne 252f
    inc rcx
    jmp 251b
252: sub r15, rcx
    js 27f
    lea rcx, [r10 - 1]
    and r10, rcx
    jnz 25b
    jmp 21b
26: bsf eax, ebp
    add rax, rbx
    xor ecx, ecx
261: cmp rcx, r14
    je 29f
    movzx edx, byte ptr [rax + rcx]
    cmp dl, byte ptr [r13 + rcx]
    jne 262f
    inc rcx
    jmp 261b
262: sub r15, rcx
    js 27f
    lea ecx, [rbp - 1]
    and ebp, ecx
    jnz 26b
    jmp 23b
27: vzeroupper
    jmp 7f
28: vzeroupper
    jmp 15f
29: vzeroupper
    jmp 90f
15: movzx eax, byte ptr [r13]
    imul eax, eax, 0x01010101
    movd xmm6, eax
    pshufd xmm6, xmm6, 0
    movzx eax, byte ptr [r13 + r14 - 1]
    imul eax, eax, 0x01010101
    movd xmm7, eax
    pshufd xmm7, xmm7, 0
2:  lea rax, [rbx + 15]
    cmp rax, r12
    ja 6f
    movups xmm0, xmmword ptr [rbx]
    movups xmm1, xmmword ptr [rbx + r14 - 1]
    pcmpeqb xmm0, xmm6
    pcmpeqb xmm1, xmm7
    pand xmm0, xmm1
    pmovmskb ebp, xmm0
    test ebp, ebp
    jnz 4f
3:  add rbx, 16
    jmp 2b
4:  bsf eax, ebp
    add rax, rbx
    xor ecx, ecx
5:  cmp rcx, r14
    je 90f
    movzx edx, byte ptr [rax + rcx]
    cmp dl, byte ptr [r13 + rcx]
    jne 51f
    inc rcx
    jmp 5b
51: sub r15, rcx
    js 7f
    lea ecx, [rbp - 1]
    and ebp, ecx
    jnz 4b
    jmp 3b
6:  cmp rbx, r12
    ja 91f
    xor ecx, ecx
61: cmp rcx, r14
    je 62f
    movzx edx, byte ptr [rbx + rcx]
    cmp dl, byte ptr [r13 + rcx]
    jne 63f
    inc rcx
    jmp 61b
62: mov rax, rbx
    jmp 90f
63: inc rbx
    sub r15, rcx
    jns 6b
    mov rax, rbx
7:  mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    mov rcx, r14
    call lc_twoway
    jmp 90f
91: xor eax, eax
90: pop r15; pop r14; pop r13; pop r12; pop rbp; pop rbx
    ret
99: xor eax, eax
    ret

# lc_twoway(rdi = text, rsi = last possible match, rdx = needle, rcx = size >= 2)
# Crochemore-Perrin: linear time, constant space.
LCFN twoway, 4
    push rbx; push rbp; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    # Maximal suffix for both byte orders: r8 = ip, r9 = jp, r10 = k, r11 = p
    xor ebx, ebx                # pass
1:  mov r8, -1
    xor r9d, r9d
    mov r10d, 1
    mov r11d, 1
2:  lea rax, [r9 + r10]
    cmp rax, r15
    jae 6f
    movzx ecx, byte ptr [r14 + rax]
    lea rax, [r8 + r10]
    movzx eax, byte ptr [r14 + rax]
    cmp eax, ecx
    je 4f
    seta cl
    cmp cl, bl
    je 5f
    add r9, r10                 # the candidate at jp loses
    mov r10d, 1
    mov r11, r9
    sub r11, r8
    jmp 2b
4:  cmp r10, r11
    je 41f
    inc r10
    jmp 2b
41: add r9, r11
    mov r10d, 1
    jmp 2b
5:  mov r8, r9                  # jp starts a larger suffix
    inc r9
    mov r10d, 1
    mov r11d, 1
    jmp 2b
6:  test ebx, ebx
    jnz 7f
    mov rbp, r8                 # first result: ms, p
    push r11
    inc ebx
    jmp 1b
7:  pop rax
    cmp r8, rbp                 # signed: either may be -1
    jg 8f
    mov r8, rbp
    mov r11, rax
8:  # r8 = ms, r11 = p. Periodic when needle[0..ms] repeats after p bytes.
    lea rbp, [r8 + 1]
    xor ecx, ecx
    lea rdx, [r14 + r11]
81: cmp rcx, rbp
    je 83f
    movzx eax, byte ptr [r14 + rcx]
    cmp al, byte ptr [rdx + rcx]
    jne 82f
    inc rcx
    jmp 81b
82: mov r11, r15                # p = max(ms, l - ms - 1) + 1
    sub r11, r8
    dec r11
    cmp r11, r8
    jge 821f
    mov r11, r8
821: inc r11
    xor ebx, ebx
    jmp 84f
83: mov rbx, r15                # bytes known to match after a full shift
    sub rbx, r11
84: xor r9d, r9d                # mem
10: cmp r12, r13
    ja 98f
    mov rcx, rbp
    cmp rcx, r9
    jae 11f
    mov rcx, r9
11: cmp rcx, r15
    jae 13f
    movzx eax, byte ptr [r14 + rcx]
    cmp al, byte ptr [r12 + rcx]
    jne 12f
    inc rcx
    jmp 11b
12: sub rcx, r8
    add r12, rcx
    xor r9d, r9d
    jmp 10b
13: mov rcx, rbp
14: cmp rcx, r9
    jbe 97f
    movzx eax, byte ptr [r14 + rcx - 1]
    cmp al, byte ptr [r12 + rcx - 1]
    jne 15f
    dec rcx
    jmp 14b
15: add r12, r11
    mov r9, rbx
    jmp 10b
97: mov rax, r12
    jmp 99f
98: xor eax, eax
99: pop r15; pop r14; pop r13; pop r12; pop rbp; pop rbx
    ret

# CRYPTO_memcmp(a, b, size): 0 when equal, in time that depends only on size.
LCFN CRYPTO_memcmp, 4
    xor eax, eax
    xor ecx, ecx
1:  cmp rcx, rdx
    je 2f
    movzx r8d, byte ptr [rdi + rcx]
    xor r8b, byte ptr [rsi + rcx]
    or eax, r8d
    inc rcx
    jmp 1b
2:  ret
