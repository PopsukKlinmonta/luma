# compiler/backend/x86_64/prod_ext/ecc.s
# 100% Pure x86_64 Assembly: Constant-Time X25519 (RFC 7748), Ed25519 (RFC 8032), P-256 (secp256r1)

# ============================================================================
# 1. GF(2^255 - 19) in 4 x 64-bit limbs (little-endian, 32B)
# ============================================================================
# xfe_cswap(rdi=a, rsi=b, rdx=bit01)
xfe_cswap:
    neg rdx
    xor ecx, ecx
1:  mov rax, qword ptr [rdi + rcx * 8]
    mov r8,  qword ptr [rsi + rcx * 8]
    mov r9,  rax; xor r9, r8; and r9, rdx
    xor rax, r9; xor r8, r9
    mov qword ptr [rdi + rcx * 8], rax
    mov qword ptr [rsi + rcx * 8], r8
    inc rcx; cmp rcx, 4; jb 1b
    ret

# xfe_add(rdi=out, rsi=a, rdx=b)
xfe_add:
    mov r8,  qword ptr [rsi + 0];  add r8,  qword ptr [rdx + 0]
    mov r9,  qword ptr [rsi + 8];  adc r9,  qword ptr [rdx + 8]
    mov r10, qword ptr [rsi + 16]; adc r10, qword ptr [rdx + 16]
    mov r11, qword ptr [rsi + 24]; adc r11, qword ptr [rdx + 24]
    sbb rax, rax; and eax, 38
    add r8, rax; adc r9, 0; adc r10, 0; adc r11, 0
    sbb rax, rax; and eax, 38
    add r8, rax
    mov qword ptr [rdi + 0], r8;  mov qword ptr [rdi + 8], r9
    mov qword ptr [rdi + 16], r10; mov qword ptr [rdi + 24], r11
    ret

# xfe_sub(rdi=out, rsi=a, rdx=b)
xfe_sub:
    mov r8,  qword ptr [rsi + 0];  sub r8,  qword ptr [rdx + 0]
    mov r9,  qword ptr [rsi + 8];  sbb r9,  qword ptr [rdx + 8]
    mov r10, qword ptr [rsi + 16]; sbb r10, qword ptr [rdx + 16]
    mov r11, qword ptr [rsi + 24]; sbb r11, qword ptr [rdx + 24]
    sbb rax, rax; and eax, 38
    sub r8, rax; sbb r9, 0; sbb r10, 0; sbb r11, 0
    sbb rax, rax; and eax, 38
    sub r8, rax
    mov qword ptr [rdi + 0], r8;  mov qword ptr [rdi + 8], r9
    mov qword ptr [rdi + 16], r10; mov qword ptr [rdi + 24], r11
    ret

# xmul_4x4(rdi=out64, rsi=a32, rdx=b32) — 256x256 -> 512-bit unsigned product
xmul_4x4:
    push rbx
    mov r11, rdx
    xor eax, eax
    mov qword ptr [rdi+0], rax;  mov qword ptr [rdi+8], rax
    mov qword ptr [rdi+16], rax; mov qword ptr [rdi+24], rax
    mov qword ptr [rdi+32], rax; mov qword ptr [rdi+40], rax
    mov qword ptr [rdi+48], rax; mov qword ptr [rdi+56], rax
    xor ecx, ecx
1:  mov r8, qword ptr [rsi + rcx * 8]
    xor r9d, r9d; xor ebx, ebx
2:  mov rax, r8; mul qword ptr [r11 + r9 * 8]
    lea r10, [rcx + r9]
    add rax, qword ptr [rdi + r10 * 8]; adc rdx, 0
    add rax, rbx; adc rdx, 0
    mov qword ptr [rdi + r10 * 8], rax; mov rbx, rdx
    inc r9; cmp r9, 4; jb 2b
    lea r10, [rcx + 4]; mov qword ptr [rdi + r10 * 8], rbx
    inc rcx; cmp rcx, 4; jb 1b
    pop rbx; ret

# xfe_mul(rdi=out, rsi=a, rdx=b) — fully unrolled register-resident 4x4 + mod 2^255-19
.p2align 4
xfe_mul:
    push rbp; push rbx; push r12; push r13; push r14; push r15
    mov rbp, rdx                                    # rbp = b
    # Row 0: a[0] * b[0..3] -> r8..r12
    mov rbx, qword ptr [rsi + 0]
    mov rax, qword ptr [rbp + 0];  mul rbx; mov r8,  rax; mov rcx, rdx
    mov rax, qword ptr [rbp + 8];  mul rbx; add rax, rcx; adc rdx, 0; mov r9,  rax; mov rcx, rdx
    mov rax, qword ptr [rbp + 16]; mul rbx; add rax, rcx; adc rdx, 0; mov r10, rax; mov rcx, rdx
    mov rax, qword ptr [rbp + 24]; mul rbx; add rax, rcx; adc rdx, 0; mov r11, rax; mov r12, rdx
    # Row 1: a[1] * b[0..3] += r9..r12, -> r13
    mov rbx, qword ptr [rsi + 8]
    mov rax, qword ptr [rbp + 0];  mul rbx; add r9,  rax; adc rdx, 0; mov rcx, rdx
    mov rax, qword ptr [rbp + 8];  mul rbx; add rax, rcx; adc rdx, 0; add r10, rax; adc rdx, 0; mov rcx, rdx
    mov rax, qword ptr [rbp + 16]; mul rbx; add rax, rcx; adc rdx, 0; add r11, rax; adc rdx, 0; mov rcx, rdx
    mov rax, qword ptr [rbp + 24]; mul rbx; add rax, rcx; adc rdx, 0; add r12, rax; adc rdx, 0; mov r13, rdx
    # Row 2: a[2] * b[0..3] += r10..r13, -> r14
    mov rbx, qword ptr [rsi + 16]
    mov rax, qword ptr [rbp + 0];  mul rbx; add r10, rax; adc rdx, 0; mov rcx, rdx
    mov rax, qword ptr [rbp + 8];  mul rbx; add rax, rcx; adc rdx, 0; add r11, rax; adc rdx, 0; mov rcx, rdx
    mov rax, qword ptr [rbp + 16]; mul rbx; add rax, rcx; adc rdx, 0; add r12, rax; adc rdx, 0; mov rcx, rdx
    mov rax, qword ptr [rbp + 24]; mul rbx; add rax, rcx; adc rdx, 0; add r13, rax; adc rdx, 0; mov r14, rdx
    # Row 3: a[3] * b[0..3] += r11..r14, -> r15
    mov rbx, qword ptr [rsi + 24]
    mov rax, qword ptr [rbp + 0];  mul rbx; add r11, rax; adc rdx, 0; mov rcx, rdx
    mov rax, qword ptr [rbp + 8];  mul rbx; add rax, rcx; adc rdx, 0; add r12, rax; adc rdx, 0; mov rcx, rdx
    mov rax, qword ptr [rbp + 16]; mul rbx; add rax, rcx; adc rdx, 0; add r13, rax; adc rdx, 0; mov rcx, rdx
    mov rax, qword ptr [rbp + 24]; mul rbx; add rax, rcx; adc rdx, 0; add r14, rax; adc rdx, 0; mov r15, rdx
    # Reduce (r8..r11) += 38 * (r12..r15)
    mov ebp, 38
    mov rax, r12; mul rbp; add r8,  rax; mov rcx, rdx; adc rcx, 0
    mov rax, r13; mul rbp; add rax, rcx; adc rdx, 0; add r9,  rax; mov rcx, rdx; adc rcx, 0
    mov rax, r14; mul rbp; add rax, rcx; adc rdx, 0; add r10, rax; mov rcx, rdx; adc rcx, 0
    mov rax, r15; mul rbp; add rax, rcx; adc rdx, 0; add r11, rax; adc rdx, 0
    imul rdx, rdx, 38
    add r8, rdx; adc r9, 0; adc r10, 0; adc r11, 0
    sbb rax, rax; and eax, 38
    add r8, rax
    mov qword ptr [rdi + 0], r8;  mov qword ptr [rdi + 8], r9
    mov qword ptr [rdi + 16], r10; mov qword ptr [rdi + 24], r11
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# xfe_sq(rdi=out, rsi=a) — dedicated 10-mul register-resident squaring + mod 2^255-19
.p2align 4
xfe_sq:
    push rbp; push rbx; push r12; push r13; push r14; push r15
    # 6 off-diagonal products -> r9..r14
    mov rbx, qword ptr [rsi + 0]
    mov rax, qword ptr [rsi + 8];  mul rbx; mov r9,  rax; mov r10, rdx
    mov rax, qword ptr [rsi + 16]; mul rbx; add r10, rax; adc rdx, 0; mov r11, rdx
    mov rax, qword ptr [rsi + 24]; mul rbx; add r11, rax; adc rdx, 0; mov r12, rdx
    mov rbx, qword ptr [rsi + 8]
    mov rax, qword ptr [rsi + 16]; mul rbx; add r11, rax; adc rdx, 0; mov rcx, rdx
    mov rax, qword ptr [rsi + 24]; mul rbx; add rax, rcx; adc rdx, 0; add r12, rax; adc rdx, 0; mov r13, rdx
    mov rbx, qword ptr [rsi + 16]
    mov rax, qword ptr [rsi + 24]; mul rbx; add r13, rax; adc rdx, 0; mov r14, rdx
    # Double off-diagonal sum into r9..r15
    xor r15d, r15d
    add r9,  r9
    adc r10, r10
    adc r11, r11
    adc r12, r12
    adc r13, r13
    adc r14, r14
    adc r15, r15
    # Add 4 diagonal squares a[0]^2 .. a[3]^2
    xor ebx, ebx
    mov rax, qword ptr [rsi + 0];  mul rax; mov r8, rax
    add r9, rdx; setc bl
    mov rax, qword ptr [rsi + 8];  mul rax; add rax, rbx; adc rdx, 0
    add r10, rax; adc r11, rdx; setc bl
    mov rax, qword ptr [rsi + 16]; mul rax; add rax, rbx; adc rdx, 0
    add r12, rax; adc r13, rdx; setc bl
    mov rax, qword ptr [rsi + 24]; mul rax; add rax, rbx; adc rdx, 0
    add r14, rax; adc r15, rdx
    # Reduce (r8..r11) += 38 * (r12..r15)
    mov ebp, 38
    mov rax, r12; mul rbp; add r8,  rax; mov rcx, rdx; adc rcx, 0
    mov rax, r13; mul rbp; add rax, rcx; adc rdx, 0; add r9,  rax; mov rcx, rdx; adc rcx, 0
    mov rax, r14; mul rbp; add rax, rcx; adc rdx, 0; add r10, rax; mov rcx, rdx; adc rcx, 0
    mov rax, r15; mul rbp; add rax, rcx; adc rdx, 0; add r11, rax; adc rdx, 0
    imul rdx, rdx, 38
    add r8, rdx; adc r9, 0; adc r10, 0; adc r11, 0
    sbb rax, rax; and eax, 38
    add r8, rax
    mov qword ptr [rdi + 0], r8;  mov qword ptr [rdi + 8], r9
    mov qword ptr [rdi + 16], r10; mov qword ptr [rdi + 24], r11
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# xfe_mul_a24(rdi=out, rsi=a) — a * 121665
xfe_mul_a24:
    mov r11d, 121665
    mov rax, qword ptr [rsi + 0];  mul r11; mov r8,  rax; mov rcx, rdx
    mov rax, qword ptr [rsi + 8];  mul r11; add rax, rcx; adc rdx, 0; mov r9,  rax; mov rcx, rdx
    mov rax, qword ptr [rsi + 16]; mul r11; add rax, rcx; adc rdx, 0; mov r10, rax; mov rcx, rdx
    mov rax, qword ptr [rsi + 24]; mul r11; add rax, rcx; adc rdx, 0; mov r11, rax; mov rcx, rdx
    imul rcx, rcx, 38
    add r8, rcx; adc r9, 0; adc r10, 0; adc r11, 0
    sbb rax, rax; and eax, 38
    add r8, rax
    mov qword ptr [rdi + 0], r8;  mov qword ptr [rdi + 8], r9
    mov qword ptr [rdi + 16], r10; mov qword ptr [rdi + 24], r11
    ret

xfe_freeze:
    mov r8,  qword ptr [rsi + 0]
    mov r9,  qword ptr [rsi + 8]
    mov r10, qword ptr [rsi + 16]
    mov r11, qword ptr [rsi + 24]
    mov rax, r11; shr rax, 63
    btr r11, 63
    imul rax, rax, 19
    add r8, rax; adc r9, 0; adc r10, 0; adc r11, 0
    mov rax, r8;  add rax, 19
    mov rcx, r9;  adc rcx, 0
    mov rdx, r10; adc rdx, 0
    mov rsi, r11; adc rsi, 0
    bt  rsi, 63
    btr rsi, 63
    cmovc r8,  rax
    cmovc r9,  rcx
    cmovc r10, rdx
    cmovc r11, rsi
    mov qword ptr [rdi + 0], r8;  mov qword ptr [rdi + 8], r9
    mov qword ptr [rdi + 16], r10; mov qword ptr [rdi + 24], r11
    ret

# .Lxfe_sqn(rdi=dst, rsi=src, ebx=count) — dst = src^(2^count)
.Lxfe_sqn:
    call xfe_sq
    mov rsi, rdi
    dec ebx; jnz .Lxfe_sqn
    ret

# xfe_inv(rdi=out, rsi=a) — RFC 7748 addition chain: z^(2^255 - 21) in 254 sq + 11 mul!
xfe_inv:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    sub rsp, 136
    # [rsp+0]: t0, [rsp+32]: s1 (z2/z_5_0/z_20_0/z_50_0), [rsp+64]: s2 (z9/z_10_0/z_100_0), [rsp+96]: z11
    mov r12, rdi; mov r13, rsi
    lea rdi, [rsp + 32]; mov rsi, r13; call xfe_sq                  # z2 = z^2
    mov rdi, rsp; lea rsi, [rsp + 32]; mov ebx, 2; call .Lxfe_sqn   # t0 = z^8
    lea rdi, [rsp + 64]; mov rsi, rsp; mov rdx, r13; call xfe_mul   # z9 = z^9
    lea rdi, [rsp + 96]; lea rsi, [rsp + 64]; lea rdx, [rsp + 32]; call xfe_mul # z11 = z^11
    mov rdi, rsp; lea rsi, [rsp + 96]; call xfe_sq                  # t0 = z^22
    lea rdi, [rsp + 32]; mov rsi, rsp; lea rdx, [rsp + 64]; call xfe_mul # z_5_0 = z^(2^5-1)
    mov rdi, rsp; lea rsi, [rsp + 32]; mov ebx, 5; call .Lxfe_sqn   # t0 = z^(2^10-2^5)
    lea rdi, [rsp + 64]; mov rsi, rsp; lea rdx, [rsp + 32]; call xfe_mul # z_10_0 = z^(2^10-1)
    mov rdi, rsp; lea rsi, [rsp + 64]; mov ebx, 10; call .Lxfe_sqn  # t0 = z^(2^20-2^10)
    lea rdi, [rsp + 32]; mov rsi, rsp; lea rdx, [rsp + 64]; call xfe_mul # z_20_0 = z^(2^20-1)
    mov rdi, rsp; lea rsi, [rsp + 32]; mov ebx, 20; call .Lxfe_sqn  # t0 = z^(2^40-2^20)
    mov rdi, rsp; mov rsi, rsp; lea rdx, [rsp + 32]; call xfe_mul   # t0 = z^(2^40-1)
    mov rdi, rsp; mov rsi, rsp; mov ebx, 10; call .Lxfe_sqn         # t0 = z^(2^50-2^10)
    lea rdi, [rsp + 32]; mov rsi, rsp; lea rdx, [rsp + 64]; call xfe_mul # z_50_0 = z^(2^50-1)
    mov rdi, rsp; lea rsi, [rsp + 32]; mov ebx, 50; call .Lxfe_sqn  # t0 = z^(2^100-2^50)
    lea rdi, [rsp + 64]; mov rsi, rsp; lea rdx, [rsp + 32]; call xfe_mul # z_100_0 = z^(2^100-1)
    mov rdi, rsp; lea rsi, [rsp + 64]; mov ebx, 100; call .Lxfe_sqn # t0 = z^(2^200-2^100)
    mov rdi, rsp; mov rsi, rsp; lea rdx, [rsp + 64]; call xfe_mul   # t0 = z^(2^200-1)
    mov rdi, rsp; mov rsi, rsp; mov ebx, 50; call .Lxfe_sqn         # t0 = z^(2^250-2^50)
    mov rdi, rsp; mov rsi, rsp; lea rdx, [rsp + 32]; call xfe_mul   # t0 = z^(2^250-1)
    mov rdi, rsp; mov rsi, rsp; mov ebx, 5; call .Lxfe_sqn          # t0 = z^(2^255-32)
    mov rdi, rsp; mov rsi, rsp; lea rdx, [rsp + 96]; call xfe_mul   # t0 = z^(2^255-21)
    mov rdi, r12; mov rsi, rsp; call xfe_freeze
    add rsp, 136
    pop r13; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 2. X25519 (RFC 7748): xpe_x25519_raw(rdi=out32, rsi=scalar32, rdx=u32) -> 32 or -1
# ============================================================================
xpe_x25519_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 296
    # [rsp+0]: e(32), [rsp+32]: x1(32), [rsp+64]: x2(32), [rsp+96]: z2(32),
    # [rsp+128]: x3(32), [rsp+160]: z3(32), [rsp+192]: A(32), [rsp+224]: B(32), [rsp+256]: C(32)
    mov r12, rdi; mov r13, rdx
    mov rdi, rsp; mov edx, 32; call xpe_memcpy
    and byte ptr [rsp + 0], 248
    and byte ptr [rsp + 31], 127
    or  byte ptr [rsp + 31], 64
    lea rdi, [rsp + 32]; mov rsi, r13; mov edx, 32; call xpe_memcpy
    and byte ptr [rsp + 63], 127
    xor eax, eax
    mov qword ptr [rsp + 64], 1;  mov qword ptr [rsp + 72], rax
    mov qword ptr [rsp + 80], rax; mov qword ptr [rsp + 88], rax
    mov qword ptr [rsp + 96], rax; mov qword ptr [rsp + 104], rax
    mov qword ptr [rsp + 112], rax; mov qword ptr [rsp + 120], rax
    lea rdi, [rsp + 128]; lea rsi, [rsp + 32]; mov edx, 32; call xpe_memcpy
    mov qword ptr [rsp + 160], 1;  mov qword ptr [rsp + 168], rax
    mov qword ptr [rsp + 176], rax; mov qword ptr [rsp + 184], rax

    xor r14d, r14d                                  # swap = 0
    mov r15d, 254                                   # t = 254..0
1:  mov eax, r15d; shr eax, 3
    movzx ebx, byte ptr [rsp + rax]
    mov ecx, r15d; and ecx, 7; shr ebx, cl; and ebx, 1
    xor r14, rbx
    lea rdi, [rsp + 64]; lea rsi, [rsp + 128]; mov rdx, r14; call xfe_cswap
    lea rdi, [rsp + 96]; lea rsi, [rsp + 160]; mov rdx, r14; call xfe_cswap
    mov r14, rbx

    lea rdi, [rsp + 192]; lea rsi, [rsp + 64];  lea rdx, [rsp + 96];  call xfe_add
    lea rdi, [rsp + 224]; lea rsi, [rsp + 64];  lea rdx, [rsp + 96];  call xfe_sub
    lea rdi, [rsp + 256]; lea rsi, [rsp + 128]; lea rdx, [rsp + 160]; call xfe_add
    lea rdi, [rsp + 160]; lea rsi, [rsp + 128]; lea rdx, [rsp + 160]; call xfe_sub
    lea rdi, [rsp + 128]; lea rsi, [rsp + 160]; lea rdx, [rsp + 192]; call xfe_mul
    lea rdi, [rsp + 160]; lea rsi, [rsp + 256]; lea rdx, [rsp + 224]; call xfe_mul
    lea rdi, [rsp + 192]; lea rsi, [rsp + 192]; call xfe_sq
    lea rdi, [rsp + 224]; lea rsi, [rsp + 224]; call xfe_sq
    lea rdi, [rsp + 64];  lea rsi, [rsp + 192]; lea rdx, [rsp + 224]; call xfe_mul
    lea rdi, [rsp + 256]; lea rsi, [rsp + 192]; lea rdx, [rsp + 224]; call xfe_sub
    lea rdi, [rsp + 224]; lea rsi, [rsp + 256]; call xfe_mul_a24
    lea rdi, [rsp + 192]; lea rsi, [rsp + 192]; lea rdx, [rsp + 224]; call xfe_add
    lea rdi, [rsp + 96];  lea rsi, [rsp + 256]; lea rdx, [rsp + 192]; call xfe_mul
    lea rdi, [rsp + 192]; lea rsi, [rsp + 128]; lea rdx, [rsp + 160]; call xfe_add
    lea rdi, [rsp + 224]; lea rsi, [rsp + 128]; lea rdx, [rsp + 160]; call xfe_sub
    lea rdi, [rsp + 128]; lea rsi, [rsp + 192]; call xfe_sq
    lea rdi, [rsp + 224]; lea rsi, [rsp + 224]; call xfe_sq
    lea rdi, [rsp + 160]; lea rsi, [rsp + 32];  lea rdx, [rsp + 224]; call xfe_mul

    dec r15d; jns 1b
    lea rdi, [rsp + 64]; lea rsi, [rsp + 128]; mov rdx, r14; call xfe_cswap
    lea rdi, [rsp + 96]; lea rsi, [rsp + 160]; mov rdx, r14; call xfe_cswap
    lea rdi, [rsp + 192]; lea rsi, [rsp + 96]; call xfe_inv
    lea rdi, [rsp + 64];  lea rsi, [rsp + 64]; lea rdx, [rsp + 192]; call xfe_mul
    mov rdi, r12; lea rsi, [rsp + 64]; call xfe_freeze

    mov rax, qword ptr [r12 + 0]; or rax, qword ptr [r12 + 8]
    or  rax, qword ptr [r12 + 16]; or rax, qword ptr [r12 + 24]
    mov rcx, 32; mov rdx, -1; test rax, rax; cmove rcx, rdx
    mov rax, rcx
    add rsp, 296
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

# ============================================================================
# 3. Ed25519 (RFC 8032) & P-256 (secp256r1)
# ============================================================================
.p2align 4
.Lxed_d:  .quad 0x75eb4dca135978a3, 0x00700a4d4141d8ab, 0x8cc740797779e898, 0x52036cee2b6ffe73
.Lxed_d2: .quad 0xebd69b9426b2f159, 0x00e0149a8283b156, 0x198e80f2eef3d130, 0x2406d9dc56dffce7
.Lxed_i:  .quad 0xc4ee1b274a0ea0b0, 0x2f431806ad2fe478, 0x2b4d00993dfbd7a7, 0x2b8324804fc1df0b
.Lxed_bx: .quad 0xc9562d608f25d51a, 0x692cc7609525a7b2, 0xc0a4e231fdd6dc5c, 0x216936d3cd6e53fe
.Lxed_by: .quad 0x6666666666666658, 0x6666666666666666, 0x6666666666666666, 0x6666666666666666
.Lxed_L:  .quad 0x5812631a5cf5d3ed, 0x14def9dea2f79cd6, 0x0000000000000000, 0x1000000000000000

xed_add:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14
    sub rsp, 296
    # [rsp+0]: A, [32]: B, [64]: C, [96]: D, [128]: E, [160]: F, [192]: G, [224]: H, [256]: t0
    mov rbx, rdi; mov r12, rsi; mov r14, rdx
    lea rdi, [rsp+256]; lea rsi, [r12+32]; mov rdx, r12; call xfe_sub
    lea rdi, [rsp+128]; lea rsi, [r14+32]; mov rdx, r14; call xfe_sub
    lea rdi, [rsp+0];   lea rsi, [rsp+256]; lea rdx, [rsp+128]; call xfe_mul
    lea rdi, [rsp+256]; lea rsi, [r12+32]; mov rdx, r12; call xfe_add
    lea rdi, [rsp+128]; lea rsi, [r14+32]; mov rdx, r14; call xfe_add
    lea rdi, [rsp+32];  lea rsi, [rsp+256]; lea rdx, [rsp+128]; call xfe_mul
    lea rdi, [rsp+64];  lea rsi, [r12+96]; lea rdx, [r14+96]; call xfe_mul
    lea rdi, [rsp+64];  lea rsi, [rsp+64]; lea rdx, [rip+.Lxed_d2]; call xfe_mul
    lea rdi, [rsp+96];  lea rsi, [r12+64]; lea rdx, [r14+64]; call xfe_mul
    lea rdi, [rsp+96];  lea rsi, [rsp+96]; lea rdx, [rsp+96]; call xfe_add
    lea rdi, [rsp+128]; lea rsi, [rsp+32]; lea rdx, [rsp+0];  call xfe_sub
    lea rdi, [rsp+160]; lea rsi, [rsp+96]; lea rdx, [rsp+64]; call xfe_sub
    lea rdi, [rsp+192]; lea rsi, [rsp+96]; lea rdx, [rsp+64]; call xfe_add
    lea rdi, [rsp+224]; lea rsi, [rsp+32]; lea rdx, [rsp+0];  call xfe_add
    mov rdi, rbx;       lea rsi, [rsp+128]; lea rdx, [rsp+160]; call xfe_mul
    lea rdi, [rbx+32];  lea rsi, [rsp+192]; lea rdx, [rsp+224]; call xfe_mul
    lea rdi, [rbx+64];  lea rsi, [rsp+160]; lea rdx, [rsp+192]; call xfe_mul
    lea rdi, [rbx+96];  lea rsi, [rsp+128]; lea rdx, [rsp+224]; call xfe_mul
    add rsp, 296
    pop r14; pop r12; pop rbx; pop rbp; ret

xed_scalarmult:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14
    sub rsp, 264
    mov rbx, rdi; mov r12, rdx
    lea rdi, [rsp+128]; mov edx, 128; call xpe_memcpy
    mov rdi, rsp; xor esi, esi; mov edx, 128; call xpe_memset
    mov qword ptr [rsp+32], 1; mov qword ptr [rsp+64], 1
    xor r14d, r14d
1:  mov eax, r14d; shr eax, 3
    movzx edx, byte ptr [r12 + rax]
    mov ecx, r14d; and ecx, 7; shr edx, cl; test edx, 1; jz 2f
    mov rdi, rsp; mov rsi, rsp; lea rdx, [rsp+128]; call xed_add
2:  lea rdi, [rsp+128]; lea rsi, [rsp+128]; lea rdx, [rsp+128]; call xed_add
    inc r14d; cmp r14d, 256; jb 1b
    mov rdi, rbx; mov rsi, rsp; mov edx, 128; call xpe_memcpy
    add rsp, 264
    pop r14; pop r12; pop rbx; pop rbp; ret

xed_base_pt:
    push rbx; mov rbx, rdi
    lea rsi, [rip+.Lxed_bx]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+32]; lea rsi, [rip+.Lxed_by]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+64]; xor esi, esi; mov edx, 32; call xpe_memset
    mov qword ptr [rbx+64], 1
    lea rdi, [rbx+96]; mov rsi, rbx; lea rdx, [rbx+32]; call xfe_mul
    pop rbx; ret

xed_encode:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 96
    mov rbx, rdi; mov r12, rsi
    mov rdi, rsp; lea rsi, [r12+64]; call xfe_inv
    lea rdi, [rsp+32]; mov rsi, r12; mov rdx, rsp; call xfe_mul
    lea rdi, [rsp+32]; lea rsi, [rsp+32]; call xfe_freeze
    lea rdi, [rsp+64]; lea rsi, [r12+32]; mov rdx, rsp; call xfe_mul
    mov rdi, rbx; lea rsi, [rsp+64]; call xfe_freeze
    mov al, byte ptr [rsp+32]; and al, 1; shl al, 7; or byte ptr [rbx+31], al
    add rsp, 96
    pop r12; pop rbx; pop rbp; ret

xed_sc_reduce:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14; push r15
    sub rsp, 48
    mov r12, rdi; mov r14, rsi
    xor eax, eax
    mov qword ptr [rsp+0], rax; mov qword ptr [rsp+8], rax
    mov qword ptr [rsp+16], rax; mov qword ptr [rsp+24], rax; mov qword ptr [rsp+32], rax
    mov ebx, 511
1:  mov eax, ebx; shr eax, 3
    movzx r8d, byte ptr [r14 + rax]
    mov ecx, ebx; and ecx, 7; shr r8d, cl; and r8d, 1
    mov r9,  qword ptr [rsp+0];  mov r10, qword ptr [rsp+8]
    mov r11, qword ptr [rsp+16]; mov r15, qword ptr [rsp+24]; mov rdx, qword ptr [rsp+32]
    shld rdx, r15, 1; shld r15, r11, 1; shld r11, r10, 1; shld r10, r9, 1
    shl r9, 1; or r9, r8
    mov rax, r9;  sub rax, qword ptr [rip+.Lxed_L+0]
    mov rcx, r10; sbb rcx, qword ptr [rip+.Lxed_L+8]
    mov rsi, r11; sbb rsi, qword ptr [rip+.Lxed_L+16]
    mov rdi, r15; sbb rdi, qword ptr [rip+.Lxed_L+24]
    mov r8,  rdx; sbb r8,  0
    cmovnc r9, rax; cmovnc r10, rcx; cmovnc r11, rsi; cmovnc r15, rdi; cmovnc rdx, r8
    mov qword ptr [rsp+0], r9; mov qword ptr [rsp+8], r10
    mov qword ptr [rsp+16], r11; mov qword ptr [rsp+24], r15; mov qword ptr [rsp+32], rdx
    dec ebx; jns 1b
    mov rax, qword ptr [rsp+0];  mov qword ptr [r12+0], rax
    mov rax, qword ptr [rsp+8];  mov qword ptr [r12+8], rax
    mov rax, qword ptr [rsp+16]; mov qword ptr [r12+16], rax
    mov rax, qword ptr [rsp+24]; mov qword ptr [r12+24], rax
    add rsp, 48
    pop r15; pop r14; pop r12; pop rbx; pop rbp; ret

xed_sc_muladd:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14; push r15
    sub rsp, 64
    mov r12, rdi; mov r14, rcx
    mov rdi, rsp; call xmul_4x4
    mov rax, qword ptr [r14+0];  add qword ptr [rsp+0], rax
    mov rax, qword ptr [r14+8];  adc qword ptr [rsp+8], rax
    mov rax, qword ptr [r14+16]; adc qword ptr [rsp+16], rax
    mov rax, qword ptr [r14+24]; adc qword ptr [rsp+24], rax
    adc qword ptr [rsp+32], 0; adc qword ptr [rsp+40], 0
    adc qword ptr [rsp+48], 0; adc qword ptr [rsp+56], 0
    mov rdi, r12; mov rsi, rsp; call xed_sc_reduce
    add rsp, 64
    pop r15; pop r14; pop r12; pop rbx; pop rbp; ret

xed_decode:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14
    sub rsp, 296
    # [0]: y, [32]: y2, [64]: u, [96]: v, [128]: x, [160]: v3, [192]: one, [224]: v7, [256]: base
    mov r12, rdi
    mov rdi, rsp; mov edx, 32; call xpe_memcpy
    movzx r14d, byte ptr [rsp+31]; shr r14d, 7
    and byte ptr [rsp+31], 0x7f
    mov qword ptr [rsp+192], 1; mov qword ptr [rsp+200], 0
    mov qword ptr [rsp+208], 0; mov qword ptr [rsp+216], 0
    lea rdi, [rsp+32];  mov rsi, rsp; call xfe_sq
    lea rdi, [rsp+64];  lea rsi, [rsp+32]; lea rdx, [rsp+192]; call xfe_sub
    lea rdi, [rsp+96];  lea rsi, [rsp+32]; lea rdx, [rip+.Lxed_d]; call xfe_mul
    lea rdi, [rsp+96];  lea rsi, [rsp+96]; lea rdx, [rsp+192]; call xfe_add
    lea rdi, [rsp+160]; lea rsi, [rsp+96]; call xfe_sq
    lea rdi, [rsp+160]; lea rsi, [rsp+160]; lea rdx, [rsp+96]; call xfe_mul
    lea rdi, [rsp+224]; lea rsi, [rsp+160]; call xfe_sq
    lea rdi, [rsp+224]; lea rsi, [rsp+224]; lea rdx, [rsp+96]; call xfe_mul
    lea rdi, [rsp+256]; lea rsi, [rsp+64];  lea rdx, [rsp+224]; call xfe_mul
    mov qword ptr [rsp+128], 1; mov qword ptr [rsp+136], 0
    mov qword ptr [rsp+144], 0; mov qword ptr [rsp+152], 0
    xor ebx, ebx
1:  cmp ebx, 1; je 2f
    lea rdi, [rsp+128]; lea rsi, [rsp+128]; lea rdx, [rsp+256]; call xfe_mul
2:  lea rdi, [rsp+256]; lea rsi, [rsp+256]; call xfe_sq
    inc ebx; cmp ebx, 252; jb 1b
    lea rdi, [rsp+128]; lea rsi, [rsp+128]; lea rdx, [rsp+64];  call xfe_mul
    lea rdi, [rsp+128]; lea rsi, [rsp+128]; lea rdx, [rsp+160]; call xfe_mul
    lea rdi, [rsp+224]; lea rsi, [rsp+128]; call xfe_sq
    lea rdi, [rsp+224]; lea rsi, [rsp+224]; lea rdx, [rsp+96]; call xfe_mul
    lea rdi, [rsp+224]; lea rsi, [rsp+224]; lea rdx, [rsp+64]; call xfe_sub
    lea rdi, [rsp+224]; lea rsi, [rsp+224]; call xfe_freeze
    mov rax, qword ptr [rsp+224]; or rax, qword ptr [rsp+232]
    or  rax, qword ptr [rsp+240]; or rax, qword ptr [rsp+248]
    jz 3f
    lea rdi, [rsp+128]; lea rsi, [rsp+128]; lea rdx, [rip+.Lxed_i]; call xfe_mul
    lea rdi, [rsp+224]; lea rsi, [rsp+128]; call xfe_sq
    lea rdi, [rsp+224]; lea rsi, [rsp+224]; lea rdx, [rsp+96]; call xfe_mul
    lea rdi, [rsp+224]; lea rsi, [rsp+224]; lea rdx, [rsp+64]; call xfe_sub
    lea rdi, [rsp+224]; lea rsi, [rsp+224]; call xfe_freeze
    mov rax, qword ptr [rsp+224]; or rax, qword ptr [rsp+232]
    or  rax, qword ptr [rsp+240]; or rax, qword ptr [rsp+248]
    jnz 8f
3:  lea rdi, [rsp+128]; lea rsi, [rsp+128]; call xfe_freeze
    movzx eax, byte ptr [rsp+128]; and eax, 1; cmp eax, r14d; je 4f
    xor eax, eax
    mov qword ptr [rsp+224], rax; mov qword ptr [rsp+232], rax
    mov qword ptr [rsp+240], rax; mov qword ptr [rsp+248], rax
    lea rdi, [rsp+128]; lea rsi, [rsp+224]; lea rdx, [rsp+128]; call xfe_sub
4:  mov rdi, r12;       lea rsi, [rsp+128]; mov edx, 32; call xpe_memcpy
    lea rdi, [r12+32];  mov rsi, rsp;       mov edx, 32; call xpe_memcpy
    lea rdi, [r12+64];  lea rsi, [rsp+192]; mov edx, 32; call xpe_memcpy
    lea rdi, [r12+96];  mov rsi, r12;       lea rdx, [r12+32]; call xfe_mul
    xor eax, eax; jmp 9f
8:  mov eax, -1
9:  add rsp, 296
    pop r14; pop r12; pop rbx; pop rbp; ret

# --- P-256 (secp256r1) ---
.p2align 4
.Lxp256_p:  .quad 0xffffffffffffffff, 0x00000000ffffffff, 0x0000000000000000, 0xffffffff00000001
.Lxp256_b:  .quad 0x3bce3c3e27d2604b, 0x651d06b0cc53b0f6, 0xb3ebbd55769886bc, 0x5ac635d8aa3a93e7
.Lxp256_gx: .quad 0xf4a13945d898c296, 0x77037d812deb33a0, 0xf8bce6e563a440f2, 0x6b17d1f2e12c4247
.Lxp256_gy: .quad 0xcbb6406837bf51f5, 0x2bce33576b315ece, 0x8ee7eb4a7c0f9e16, 0x4fe342e2fe1a7f9b

xp256_add:
    push rbx
    mov r8,  qword ptr [rsi+0];  add r8,  qword ptr [rdx+0]
    mov r9,  qword ptr [rsi+8];  adc r9,  qword ptr [rdx+8]
    mov r10, qword ptr [rsi+16]; adc r10, qword ptr [rdx+16]
    mov r11, qword ptr [rsi+24]; adc r11, qword ptr [rdx+24]
    setc bl; movzx ebx, bl
    mov rax, r8;  sub rax, qword ptr [rip+.Lxp256_p+0]
    mov rcx, r9;  sbb rcx, qword ptr [rip+.Lxp256_p+8]
    mov rsi, r10; sbb rsi, qword ptr [rip+.Lxp256_p+16]
    mov rdx, r11; sbb rdx, qword ptr [rip+.Lxp256_p+24]
    sbb rbx, 0
    cmovnc r8, rax; cmovnc r9, rcx; cmovnc r10, rsi; cmovnc r11, rdx
    mov qword ptr [rdi+0], r8;  mov qword ptr [rdi+8], r9
    mov qword ptr [rdi+16], r10; mov qword ptr [rdi+24], r11
    pop rbx; ret

xp256_sub:
    push rbx
    mov r8,  qword ptr [rsi+0];  sub r8,  qword ptr [rdx+0]
    mov r9,  qword ptr [rsi+8];  sbb r9,  qword ptr [rdx+8]
    mov r10, qword ptr [rsi+16]; sbb r10, qword ptr [rdx+16]
    mov r11, qword ptr [rsi+24]; sbb r11, qword ptr [rdx+24]
    setc cl
    mov rax, r8;  add rax, qword ptr [rip+.Lxp256_p+0]
    mov rsi, r9;  adc rsi, qword ptr [rip+.Lxp256_p+8]
    mov rdx, r10; adc rdx, qword ptr [rip+.Lxp256_p+16]
    mov rbx, r11; adc rbx, qword ptr [rip+.Lxp256_p+24]
    test cl, cl
    cmovnz r8, rax; cmovnz r9, rsi; cmovnz r10, rdx; cmovnz r11, rbx
    mov qword ptr [rdi+0], r8;  mov qword ptr [rdi+8], r9
    mov qword ptr [rdi+16], r10; mov qword ptr [rdi+24], r11
    pop rbx; ret

xp256_mul:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 72
    mov r12, rdi
    mov rdi, rsp; call xmul_4x4

    mov r8,  qword ptr [rsp+32]; mov r9,  qword ptr [rsp+40]
    mov r10, qword ptr [rsp+48]; mov r11, qword ptr [rsp+56]
    mov rax, r8;  sub rax, qword ptr [rip+.Lxp256_p+0]
    mov rcx, r9;  sbb rcx, qword ptr [rip+.Lxp256_p+8]
    mov rsi, r10; sbb rsi, qword ptr [rip+.Lxp256_p+16]
    mov rdx, r11; sbb rdx, qword ptr [rip+.Lxp256_p+24]
    cmovnc r8, rax; cmovnc r9, rcx; cmovnc r10, rsi; cmovnc r11, rdx

    mov ebx, 255
3:  mov eax, ebx; shr eax, 6
    mov r15, qword ptr [rsp + rax * 8]
    mov ecx, ebx; and ecx, 63; shr r15, cl; and r15d, 1
    mov r14, r11; shr r14, 63
    shld r11, r10, 1; shld r10, r9, 1; shld r9, r8, 1
    shl r8, 1; or r8, r15
    mov rax, r8;  sub rax, qword ptr [rip+.Lxp256_p+0]
    mov rcx, r9;  sbb rcx, qword ptr [rip+.Lxp256_p+8]
    mov rsi, r10; sbb rsi, qword ptr [rip+.Lxp256_p+16]
    mov rdx, r11; sbb rdx, qword ptr [rip+.Lxp256_p+24]
    sbb r14, 0
    cmovnc r8, rax; cmovnc r9, rcx; cmovnc r10, rsi; cmovnc r11, rdx
    dec ebx; jns 3b
    mov qword ptr [r12+0], r8;  mov qword ptr [r12+8], r9
    mov qword ptr [r12+16], r10; mov qword ptr [r12+24], r11
    add rsp, 72
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp; ret

xp256_sq: mov rdx, rsi; jmp xp256_mul

xp256_inv:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 96
    mov r12, rdi
    lea rdi, [rsp+32]; mov edx, 32; call xpe_memcpy
    mov qword ptr [rsp+0], 1; mov qword ptr [rsp+8], 0
    mov qword ptr [rsp+16], 0; mov qword ptr [rsp+24], 0
    mov rax, qword ptr [rip+.Lxp256_p+0]; sub rax, 2; mov qword ptr [rsp+64], rax
    mov rax, qword ptr [rip+.Lxp256_p+8];  mov qword ptr [rsp+72], rax
    mov rax, qword ptr [rip+.Lxp256_p+16]; mov qword ptr [rsp+80], rax
    mov rax, qword ptr [rip+.Lxp256_p+24]; mov qword ptr [rsp+88], rax
    xor ebx, ebx
1:  mov eax, ebx; shr eax, 6
    mov rdx, qword ptr [rsp + 64 + rax * 8]
    mov ecx, ebx; and ecx, 63; shr rdx, cl; test edx, 1; jz 2f
    mov rdi, rsp; mov rsi, rsp; lea rdx, [rsp+32]; call xp256_mul
2:  lea rdi, [rsp+32]; lea rsi, [rsp+32]; call xp256_sq
    inc ebx; cmp ebx, 256; jb 1b
    mov rdi, r12; mov rsi, rsp; mov edx, 32; call xpe_memcpy
    add rsp, 96
    pop r12; pop rbx; pop rbp; ret

# Constant-time select helpers (dst = cond != 0 ? a : b)
# xp256_ct_sel32(rdi=dst, rsi=a, rdx=b, rcx=cond)
xp256_ct_sel32:
    test rcx, rcx
    .irp off, 0, 8, 16, 24
    mov rax, qword ptr [rdx+\off]
    mov r8,  qword ptr [rsi+\off]
    cmovnz rax, r8
    mov qword ptr [rdi+\off], rax
    .endr
    ret

# xp256_ct_sel72(rdi=dst, rsi=a, rdx=b, rcx=cond)
xp256_ct_sel72:
    test rcx, rcx
    .irp off, 0, 8, 16, 24, 32, 40, 48, 56, 64
    mov rax, qword ptr [rdx+\off]
    mov r8,  qword ptr [rsi+\off]
    cmovnz rax, r8
    mov qword ptr [rdi+\off], rax
    .endr
    ret

# xp256_point_valid(rdi=pt72) -> rax=1 if valid point on P-256 curve, 0 otherwise (H8)
xp256_point_valid:
    push rbp; mov rbp, rsp
    push rbx; push r12
    sub rsp, 128
    # [rsp+0..31]: lhs(y^2), [rsp+32..63]: rhs, [rsp+64..95]: t(x^2)
    mov rbx, rdi
    cmp qword ptr [rbx+64], 0; jne .Lxpv_bad
    # Check x < p
    mov rax, qword ptr [rbx+0];  sub rax, qword ptr [rip+.Lxp256_p+0]
    mov rax, qword ptr [rbx+8];  sbb rax, qword ptr [rip+.Lxp256_p+8]
    mov rax, qword ptr [rbx+16]; sbb rax, qword ptr [rip+.Lxp256_p+16]
    mov rax, qword ptr [rbx+24]; sbb rax, qword ptr [rip+.Lxp256_p+24]
    jae .Lxpv_bad
    # Check y < p
    mov rax, qword ptr [rbx+32]; sub rax, qword ptr [rip+.Lxp256_p+0]
    mov rax, qword ptr [rbx+40]; sbb rax, qword ptr [rip+.Lxp256_p+8]
    mov rax, qword ptr [rbx+48]; sbb rax, qword ptr [rip+.Lxp256_p+16]
    mov rax, qword ptr [rbx+56]; sbb rax, qword ptr [rip+.Lxp256_p+24]
    jae .Lxpv_bad
    # lhs = y^2 mod p
    mov rdi, rsp; lea rsi, [rbx+32]; call xp256_sq
    # t = x^2 mod p; rhs = t * x = x^3
    lea rdi, [rsp+64]; mov rsi, rbx; call xp256_sq
    lea rdi, [rsp+32]; lea rsi, [rsp+64]; mov rdx, rbx; call xp256_mul
    # rhs = x^3 - 3x + b
    lea rdi, [rsp+32]; lea rsi, [rsp+32]; mov rdx, rbx; call xp256_sub
    lea rdi, [rsp+32]; lea rsi, [rsp+32]; mov rdx, rbx; call xp256_sub
    lea rdi, [rsp+32]; lea rsi, [rsp+32]; mov rdx, rbx; call xp256_sub
    lea rdi, [rsp+32]; lea rsi, [rsp+32]; lea rdx, [rip+.Lxp256_b]; call xp256_add
    mov rdi, rsp; lea rsi, [rsp+32]; mov edx, 32; call xpe_ct_memcmp
    test eax, eax; sete al; movzx eax, al; jmp .Lxpv_ret
.Lxpv_bad:
    xor eax, eax
.Lxpv_ret:
    add rsp, 128; pop r12; pop rbx; pop rbp; ret

# xp256_pt_add(rdi=out72, rsi=p72, rdx=q72) — Constant-time (zero secret-dependent branches, H8!)
xp256_pt_add:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14
    sub rsp, 392
    # [0]: lam(32), [32]: num_dbl(32), [64]: den_dbl(32), [96]: num_add(32), [128]: den_add(32),
    # [160]: num(32), [192]: den(32), [224]: res(72B: rx+0, ry+32, inf+64), [304]: t(32),
    # [336]: is_dbl, [344]: is_neg
    mov rbx, rdi; mov r12, rsi; mov r14, rdx
    mov rdi, r12; mov rsi, r14; mov edx, 32; call xpe_ct_memcmp
    xor eax, 1; mov qword ptr [rsp+336], rax                # x_eq
    lea rdi, [r12+32]; lea rsi, [r14+32]; mov edx, 32; call xpe_ct_memcmp
    xor eax, 1                                              # y_eq
    mov rcx, qword ptr [rsp+336]
    mov rdx, rcx; and rdx, rax; mov qword ptr [rsp+336], rdx # is_dbl = x_eq & y_eq
    xor eax, 1; and rcx, rax; mov qword ptr [rsp+344], rcx   # is_neg = x_eq & !y_eq

    # Doubling slope: num_dbl = 3*px^2 - 3, den_dbl = 2*py
    lea rdi, [rsp+32];  mov rsi, r12; call xp256_sq
    lea rdi, [rsp+304]; lea rsi, [rsp+32]; lea rdx, [rsp+32]; call xp256_add
    lea rdi, [rsp+32];  lea rsi, [rsp+32]; lea rdx, [rsp+304]; call xp256_add
    mov qword ptr [rsp+304], 3; mov qword ptr [rsp+312], 0
    mov qword ptr [rsp+320], 0; mov qword ptr [rsp+328], 0
    lea rdi, [rsp+32];  lea rsi, [rsp+32]; lea rdx, [rsp+304]; call xp256_sub
    lea rdi, [rsp+64];  lea rsi, [r12+32]; lea rdx, [r12+32]; call xp256_add

    # Addition slope: num_add = qy - py, den_add = qx - px
    lea rdi, [rsp+96];  lea rsi, [r14+32]; lea rdx, [r12+32]; call xp256_sub
    lea rdi, [rsp+128]; mov rsi, r14;      mov rdx, r12;      call xp256_sub

    # Constant-time select (num, den) based on is_dbl
    lea rdi, [rsp+160]; lea rsi, [rsp+32]; lea rdx, [rsp+96];  mov rcx, qword ptr [rsp+336]; call xp256_ct_sel32
    lea rdi, [rsp+192]; lea rsi, [rsp+64]; lea rdx, [rsp+128]; mov rcx, qword ptr [rsp+336]; call xp256_ct_sel32

    # lam = num * den^-1
    lea rdi, [rsp+304]; lea rsi, [rsp+192]; call xp256_inv
    mov rdi, rsp;       lea rsi, [rsp+160]; lea rdx, [rsp+304]; call xp256_mul

    # rx = lam^2 - px - qx -> [rsp+224]
    lea rdi, [rsp+224]; mov rsi, rsp; call xp256_sq
    lea rdi, [rsp+224]; lea rsi, [rsp+224]; mov rdx, r12; call xp256_sub
    lea rdi, [rsp+224]; lea rsi, [rsp+224]; mov rdx, r14; call xp256_sub

    # ry = lam*(px - rx) - py -> [rsp+256]
    lea rdi, [rsp+304]; mov rsi, r12; lea rdx, [rsp+224]; call xp256_sub
    lea rdi, [rsp+256]; mov rsi, rsp; lea rdx, [rsp+304]; call xp256_mul
    lea rdi, [rsp+256]; lea rsi, [rsp+256]; lea rdx, [r12+32]; call xp256_sub

    # res.inf = is_neg; select p if q.inf; select q if p.inf
    mov rax, qword ptr [rsp+344]; mov qword ptr [rsp+288], rax
    lea rdi, [rsp+224]; mov rsi, r12; lea rdx, [rsp+224]; mov rcx, qword ptr [r14+64]; call xp256_ct_sel72
    mov rdi, rbx;       mov rsi, r14; lea rdx, [rsp+224]; mov rcx, qword ptr [r12+64]; call xp256_ct_sel72
    add rsp, 392
    pop r14; pop r12; pop rbx; pop rbp; ret

# xp256_scalarmult(rdi=out72, rsi=base72, rdx=scalar_be32) — Constant-time (H8!)
xp256_scalarmult:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14
    sub rsp, 248
    # [rsp+0..71]: acc(72), [rsp+80..151]: cur(72), [rsp+160..231]: tmp(72), [rsp+240]: bit
    mov rbx, rdi; mov r12, rdx
    lea rdi, [rsp+80]; mov edx, 72; call xpe_memcpy
    mov rdi, rsp; xor esi, esi; mov edx, 64; call xpe_memset
    mov qword ptr [rsp+64], 1
    xor r14d, r14d
1:  mov eax, 31; mov ecx, r14d; shr ecx, 3; sub eax, ecx
    movzx edx, byte ptr [r12 + rax]
    mov ecx, r14d; and ecx, 7; shr edx, cl; and edx, 1
    mov qword ptr [rsp+240], rdx
    # Always add: tmp = acc + cur; acc = ct_sel72(bit, tmp, acc)
    lea rdi, [rsp+160]; mov rsi, rsp; lea rdx, [rsp+80]; call xp256_pt_add
    mov rdi, rsp; lea rsi, [rsp+160]; mov rdx, rsp; mov rcx, qword ptr [rsp+240]; call xp256_ct_sel72
    # Always double: cur = cur + cur
    lea rdi, [rsp+80]; lea rsi, [rsp+80]; lea rdx, [rsp+80]; call xp256_pt_add
    inc r14d; cmp r14d, 256; jb 1b
    mov rdi, rbx; mov rsi, rsp; mov edx, 72; call xpe_memcpy
    add rsp, 248
    pop r14; pop r12; pop rbx; pop rbp; ret

xp256_swap32:
    mov rax, qword ptr [rsi+0];  bswap rax; mov qword ptr [rdi+24], rax
    mov rax, qword ptr [rsi+8];  bswap rax; mov qword ptr [rdi+16], rax
    mov rax, qword ptr [rsi+16]; bswap rax; mov qword ptr [rdi+8], rax
    mov rax, qword ptr [rsi+24]; bswap rax; mov qword ptr [rdi+0], rax
    ret

# ============================================================================
# Dispatch Handlers for Ops 13..19
# ============================================================================
.Lxpe_op_x25519_pub:
    cmp qword ptr [r12+8], 32;  jb .Lxpe_ret_neg1
    cmp qword ptr [r12+24], 32; jb .Lxpe_ret_neg1
    sub rsp, 32
    mov qword ptr [rsp+0], 9; mov qword ptr [rsp+8], 0
    mov qword ptr [rsp+16], 0; mov qword ptr [rsp+24], 0
    mov rdi, qword ptr [r12+16]; mov rsi, qword ptr [r12+0]; mov rdx, rsp
    call xpe_x25519_raw
    add rsp, 32; jmp .Lxpe_ret

.Lxpe_op_x25519_shared:
    cmp qword ptr [r12+8], 32;  jb .Lxpe_ret_neg1
    cmp qword ptr [r12+24], 32; jb .Lxpe_ret_neg1
    cmp qword ptr [r12+40], 32; jb .Lxpe_ret_neg1
    mov rdi, qword ptr [r12+32]; mov rsi, qword ptr [r12+0]; mov rdx, qword ptr [r12+16]
    call xpe_x25519_raw; jmp .Lxpe_ret

.Lxpe_op_ed25519_pub:
    cmp qword ptr [r12+8], 32;  jb .Lxpe_ret_neg1
    cmp qword ptr [r12+24], 32; jb .Lxpe_ret_neg1
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+16]
    call xpe_ed25519_pub_raw
    mov eax, 32; jmp .Lxpe_ret

.Lxpe_op_ed25519_sign:
    cmp qword ptr [r12+8], 32;  jb .Lxpe_ret_neg1
    cmp qword ptr [r12+40], 64; jb .Lxpe_ret_neg1
    mov rdi, qword ptr [r12+0]; mov rsi, qword ptr [r12+16]
    mov rdx, qword ptr [r12+24]; mov rcx, qword ptr [r12+32]
    call xpe_ed25519_sign_raw
    mov eax, 64; jmp .Lxpe_ret

# xpe_ed25519_verify_raw(rdi=pub32, rsi=msg, rdx=mlen, rcx=sig64) -> rax=1 ok, 0 fail (C7)
xpe_ed25519_verify_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r14
    sub rsp, 712
    # [0..127]: A, [128..255]: R, [256..383]: B/sB, [384..511]: kA/rhs,
    # [512..575]: khash, [576..607]: ksc, [608..639]: enc1, [640..671]: enc2,
    # [672]: pub32, [680]: msg, [688]: mlen, [696]: sig64
    mov qword ptr [rsp+672], rdi
    mov qword ptr [rsp+680], rsi
    mov qword ptr [rsp+688], rdx
    mov qword ptr [rsp+696], rcx
    mov rax, rcx
    mov r8, qword ptr [rax+32]; sub r8, qword ptr [rip+.Lxed_L+0]
    mov r8, qword ptr [rax+40]; sbb r8, qword ptr [rip+.Lxed_L+8]
    mov r8, qword ptr [rax+48]; sbb r8, qword ptr [rip+.Lxed_L+16]
    mov r8, qword ptr [rax+56]; sbb r8, qword ptr [rip+.Lxed_L+24]
    jae 7f
    mov rdi, rsp; mov rsi, qword ptr [rsp+672]; call xed_decode; test eax, eax; jnz 7f
    lea rdi, [rsp+128]; mov rsi, qword ptr [rsp+696]; call xed_decode; test eax, eax; jnz 7f
    mov rdi, qword ptr [rsp+688]; add rdi, 64; call r13
    test rax, rax; jz 7f
    mov rbx, rax
    mov rdi, rbx; mov rsi, qword ptr [rsp+696]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+32]; mov rsi, qword ptr [rsp+672]; mov edx, 32; call xpe_memcpy
    lea rdi, [rbx+64]; mov rsi, qword ptr [rsp+680]; mov rdx, qword ptr [rsp+688]; call xpe_memcpy
    mov rdi, rbx; mov rsi, qword ptr [rsp+688]; add rsi, 64; lea rdx, [rsp+512]; xor ecx, ecx; call xpe_sha512_raw
    lea rdi, [rsp+576]; lea rsi, [rsp+512]; call xed_sc_reduce
    lea rdi, [rsp+256]; call xed_base_pt
    lea rdi, [rsp+256]; lea rsi, [rsp+256]; mov rdx, qword ptr [rsp+696]; add rdx, 32; call xed_scalarmult
    lea rdi, [rsp+384]; mov rsi, rsp; lea rdx, [rsp+576]; call xed_scalarmult
    lea rdi, [rsp+384]; lea rsi, [rsp+128]; lea rdx, [rsp+384]; call xed_add
    lea rdi, [rsp+608]; lea rsi, [rsp+256]; call xed_encode
    lea rdi, [rsp+640]; lea rsi, [rsp+384]; call xed_encode
    lea rdi, [rsp+608]; lea rsi, [rsp+640]; mov edx, 32; call xpe_ct_memcmp
    test eax, eax; sete al; movzx eax, al
    jmp 9f
7:  xor eax, eax
9:  add rsp, 712
    pop r14; pop r12; pop rbx; pop rbp; ret

.Lxpe_op_ed25519_verify:
    cmp qword ptr [r12+8], 32;  jb 8f
    cmp qword ptr [r12+40], 64; jb 8f
    mov rdi, qword ptr [r12+0]
    mov rsi, qword ptr [r12+16]
    mov rdx, qword ptr [r12+24]
    mov rcx, qword ptr [r12+32]
    call xpe_ed25519_verify_raw
    jmp .Lxpe_ret
8:  xor eax, eax; jmp .Lxpe_ret

.Lxpe_op_p256_pub:
    cmp qword ptr [r12+8], 32;  jb .Lxpe_ret_neg1
    cmp qword ptr [r12+24], 65; jb .Lxpe_ret_neg1
    sub rsp, 160
    mov rdi, rsp;      lea rsi, [rip+.Lxp256_gx]; mov edx, 32; call xpe_memcpy
    lea rdi, [rsp+32]; lea rsi, [rip+.Lxp256_gy]; mov edx, 32; call xpe_memcpy
    mov qword ptr [rsp+64], 0
    lea rdi, [rsp+80]; mov rsi, rsp; mov rdx, qword ptr [r12+0]; call xp256_scalarmult
    cmp qword ptr [rsp+144], 0; jne 1f
    mov rbx, qword ptr [r12+16]; mov byte ptr [rbx], 4
    lea rdi, [rbx+1];  lea rsi, [rsp+80];  call xp256_swap32
    lea rdi, [rbx+33]; lea rsi, [rsp+112]; call xp256_swap32
    add rsp, 160; mov eax, 65; jmp .Lxpe_ret
1:  add rsp, 160; jmp .Lxpe_ret_neg1

.Lxpe_op_p256_shared:
    cmp qword ptr [r12+8], 32;  jb .Lxpe_ret_neg1
    cmp qword ptr [r12+24], 65; jb .Lxpe_ret_neg1
    cmp qword ptr [r12+40], 32; jb .Lxpe_ret_neg1
    mov rbx, qword ptr [r12+16]
    cmp byte ptr [rbx], 4; jne .Lxpe_ret_neg1
    sub rsp, 160
    mov rdi, rsp;      lea rsi, [rbx+1];  call xp256_swap32
    lea rdi, [rsp+32]; lea rsi, [rbx+33]; call xp256_swap32
    mov qword ptr [rsp+64], 0
    mov rdi, rsp; call xp256_point_valid
    test eax, eax; jz 1f
    lea rdi, [rsp+80]; mov rsi, rsp; mov rdx, qword ptr [r12+0]; call xp256_scalarmult
    cmp qword ptr [rsp+144], 0; jne 1f
    mov rdi, qword ptr [r12+32]; lea rsi, [rsp+80]; call xp256_swap32
    add rsp, 160; mov eax, 32; jmp .Lxpe_ret
1:  add rsp, 160; jmp .Lxpe_ret_neg1
