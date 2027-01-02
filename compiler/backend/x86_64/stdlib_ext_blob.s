# compiler/backend/x86_64/stdlib_ext_blob.s
# Pure-Assembly x86_64 SIMD-Accelerated Stdlib Engine (0 relocations, 0 libc, SSE2 + SSSE3)
#
# Entry: (rdi=op, rsi=a1, rdx=a2, rcx=a3, r8=out_opt, r9=alloc_fn, r10=bss_ptr, r11=os_flag)
#   os_flag: 0 = Linux x86_64, 1 = macOS x86_64, 2 = FreeBSD x86_64
#   bss_ptr: 64-byte aligned BSS block:
#     [0x00..0x07] WyRand u64 state
#     [0x08..0x0F] time.nowNs TSC mode (0=uncalibrated, 1=sys, 2=1GHz, >2=32.32 ns/tick scale)
#     [0x10..0x17] cached CPUID caps (bit0=probed, bit1=SSSE3+SHA-NI, bit2=OSXSAVE+AVX2+YMM)
#     [0x40..0xA8] path and string length cache slots (0x40..0x9F ptr/len pairs, 0xA0/0xA8 last-slash)
.intel_syntax noprefix
.text
.p2align 4
.globl _luma_x64_stdlib_ext_start
_luma_x64_stdlib_ext_start:
    # === ZERO-STACK LEAF FAST PATHS ===
    cmp rdi, 17; je Lxe_path_join_leaf
    cmp rdi, 18; je Lxe_path_basename_leaf
    cmp rdi, 19; je Lxe_path_dirname_leaf
    cmp rdi, 20; je Lxe_path_ext_leaf
    cmp rdi, 13; je Lxe_rand_u64_leaf
    cmp rdi, 14; je Lxe_rand_range_leaf
    cmp rdi, 15; je Lxe_rand_f64_leaf
    cmp rdi, 8;  je Lxe_time_now_ns_leaf
    cmp rdi, 12; je Lxe_rand_seed_leaf
    cmp rdi, 22; je Lxe_rand_reduce_xor_leaf
    cmp rdi, 23; je Lxe_rand_reduce_add_leaf

    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 56
    # [rbp-48]=op, [rbp-56]=a1, [rbp-64]=a2, [rbp-72]=out_opt, [rbp-80]=alloc_fn, [rbp-88]=bss_ptr, [rbp-96]=os_flag
    mov qword ptr [rbp - 48], rdi
    mov qword ptr [rbp - 56], rsi
    mov qword ptr [rbp - 64], rdx
    mov qword ptr [rbp - 72], r8
    mov qword ptr [rbp - 80], r9
    mov qword ptr [rbp - 88], r10
    mov qword ptr [rbp - 96], r11

    cmp rdi, 0;  je Lxe_sha256_str
    cmp rdi, 1;  je Lxe_sha256_bytes
    cmp rdi, 2;  je Lxe_hmac_sha256
    cmp rdi, 3;  je Lxe_rand_bytes
    cmp rdi, 4;  je Lxe_b64_enc
    cmp rdi, 5;  je Lxe_b64_dec
    cmp rdi, 6;  je Lxe_hex_enc
    cmp rdi, 7;  je Lxe_hex_dec
    cmp rdi, 9;  je Lxe_time_unix_ms
    cmp rdi, 10; je Lxe_time_unix_sec
    cmp rdi, 11; je Lxe_time_sleep_us
    cmp rdi, 16; je Lxe_rand_secure_u64
    cmp rdi, 21; je Lxe_os_cpucount
    cmp rdi, 24; je Lxe_md5_str
    cmp rdi, 25; je Lxe_md5_bytes
    cmp rdi, 28; je Lxe_b64u_dec
    cmp rdi, 29; je Lxe_b32_dec
    cmp rdi, 30; je Lxe_url_dec
    xor eax, eax

Lxe_ret:
    add rsp, 56
    pop r15; pop r14; pop r13; pop r12; pop rbx
    pop rbp
    ret

# ============================================================================
# LEAF FAST PATHS: time.nowNs (rdtsc + auto-calibrated invariant TSC!), rand.seed/u64/range/f64/reduce
# ============================================================================
Lxe_time_now_ns_leaf:
    cmp r11, 3
    jae Lxe_now_unavail
    mov rcx, qword ptr [r10 + 8]
    cmp rcx, 2
    je Lxe_now_tsc_1g
    ja Lxe_now_tsc_scale
    cmp rcx, 1
    je Lxe_now_sys
    jmp Lxe_now_cal
Lxe_now_tsc_1g:
    rdtsc
    shl rdx, 32
    or rax, rdx
    ret
Lxe_now_tsc_scale:
    rdtsc
    shl rdx, 32
    or rax, rdx
    mul rcx
    shrd rax, rdx, 32
    ret
Lxe_now_sys:
    cmp r11, 3
    jae Lxe_now_unavail
    sub rsp, 32
    cmp r11, 1
    je Lxe_now_mac
    mov edi, 1                      # Linux CLOCK_MONOTONIC
    mov eax, 228                    # Linux SYS_clock_gettime
    test r11, r11
    jz 1f
    mov edi, 4                      # FreeBSD CLOCK_MONOTONIC
    mov eax, 232                    # FreeBSD SYS_clock_gettime
1:  mov rsi, rsp
    syscall
    mov rax, qword ptr [rsp]
    imul rax, rax, 1000000000
    add rax, qword ptr [rsp + 8]
    add rsp, 32
    ret
Lxe_now_mac:
    mov qword ptr [rsp + 16], 0
    mov rdi, rsp
    xor esi, esi
    lea rdx, [rsp + 16]             # Darwin gettimeofday 3rd arg: monotonic mach_absolute_time (ns on x86_64)
    mov eax, 0x2000074              # Darwin SYS_gettimeofday
    syscall
    mov rax, qword ptr [rsp + 16]
    test rax, rax
    jnz 2f
    mov rax, qword ptr [rsp]
    imul rax, rax, 1000000000
    mov ecx, dword ptr [rsp + 8]
    imul rcx, rcx, 1000
    add rax, rcx
2:  add rsp, 32
    ret
Lxe_now_unavail:
    xor eax, eax
    ret
# Bracketed clock sample: (r13=os_flag) -> rax=ns, rdx=tsc_mid, rcx=tsc_gap (clobbers rdi, rsi, r8, r9, r11)
Lxe_cal_sample:
    rdtsc
    shl rdx, 32
    or rax, rdx
    push rax                        # save tsc_a across Lxe_now_sys
    mov r11, r13
    call Lxe_now_sys                # rax = ns
    mov r9, rax
    rdtsc
    shl rdx, 32
    or rax, rdx                     # tsc_b
    pop r8                          # tsc_a
    mov rcx, rax
    sub rcx, r8                     # gap = tsc_b - tsc_a
    mov rdx, rcx
    shr rdx, 1
    add rdx, r8                     # tsc_mid = tsc_a + (gap >> 1)
    mov rax, r9                     # ns
    ret
# One-time invariant TSC calibration (bracketed samples reject preemptions; snaps within <0.1% of 1 GHz / 24 MHz)
Lxe_now_cal:
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 32                     # [rsp+0]=attempts, [rsp+8]=gap0, [rsp+16]=init_count
    mov r12, r10                    # save bss_ptr
    mov r13, r11                    # save os_flag
    mov eax, 0x80000000
    cpuid
    cmp eax, 0x80000007
    jb Lxe_cal_fail
    mov eax, 0x80000007
    cpuid
    test edx, 0x100                 # bit 8: Invariant TSC
    jz Lxe_cal_fail
    mov qword ptr [rsp], 8          # up to 8 outer calibration attempts
Lxe_cal_retry:
    # Take 3 initial bracketed samples and keep the one with the tightest tsc_gap
    call Lxe_cal_sample
    mov r14, rax                    # ns0
    mov r15, rdx                    # tsc0
    mov qword ptr [rsp + 8], rcx    # gap0
    mov qword ptr [rsp + 16], 2
Lxe_cal_init:
    call Lxe_cal_sample
    cmp rcx, qword ptr [rsp + 8]
    jae 1f
    mov r14, rax
    mov r15, rdx
    mov qword ptr [rsp + 8], rcx
1:  dec qword ptr [rsp + 16]
    jnz Lxe_cal_init
Lxe_cal_spin:
    call Lxe_cal_sample             # rax=ns1, rdx=tsc1, rcx=gap1
    mov rbx, rax
    sub rbx, r14                    # d_ns = ns1 - ns0
    jb Lxe_cal_next                 # reject backward clock
    cmp rbx, 250000                 # wait >= 250 us
    jb Lxe_cal_spin
    mov r8, rdx
    sub r8, r15                     # d_tsc = tsc1 - tsc0
    jbe Lxe_cal_next
    mov r9, qword ptr [rsp + 8]     # gap0
    add r9, rcx                     # gap0 + gap1
    jc Lxe_cal_next
    mov r10, r9
    shr r10, 54
    jnz Lxe_cal_too_wide
    shl r9, 9                       # 512 * (gap0 + gap1) => max rel error <= (gap0+gap1)/(2*d_tsc) <= 1/1024 (<0.1%)
    cmp r8, r9
    jae Lxe_cal_compute
Lxe_cal_too_wide:
    cmp rbx, 8000000                # keep spinning up to 8 ms before restarting start sample
    jb Lxe_cal_spin
Lxe_cal_next:
    dec qword ptr [rsp]
    jnz Lxe_cal_retry
    jmp Lxe_cal_fail
Lxe_cal_compute:
    mov rcx, r8                     # divisor = d_tsc
    mov rax, rbx
    mov rdx, rbx
    shl rax, 32
    shr rdx, 32                     # rdx:rax = d_ns << 32
    cmp rdx, rcx
    jae Lxe_cal_fail
    div rcx                         # rax = (d_ns << 32) / d_tsc (32.32 fixed point)
    # Snap 1 GHz (0x100000000 +/- 1/1024 = 0.098%) -> mode 2 (exact ns = tsc, 4 insns!)
    mov rcx, 0x100000000
    mov rdx, rax
    sub rdx, rcx
    jns 1f
    neg rdx
1:  cmp rdx, 0x400000               # 1/1024 = 0.0977% (< 0.1%)
    ja 2f
    mov qword ptr [r12 + 8], 2
    jmp Lxe_cal_done
2:  # Snap 24 MHz (125/3 * 2^32 = 0x29AAAAAAAB +/- 1/1024 = 0.098%)
    mov rcx, 0x29AAAAAAAB
    mov rdx, rax
    sub rdx, rcx
    jns 3f
    neg rdx
3:  cmp rdx, 0xA6AAAAA              # 1/1024 = 0.0977% (< 0.1%)
    ja 4f
    mov rax, rcx
4:  cmp rax, 4
    jb Lxe_cal_fail
    mov qword ptr [r12 + 8], rax
    jmp Lxe_cal_done
Lxe_cal_fail:
    mov qword ptr [r12 + 8], 1
Lxe_cal_done:
    add rsp, 32
    mov r10, r12
    mov r11, r13
    pop r15; pop r14; pop r13; pop r12; pop rbx
    jmp Lxe_time_now_ns_leaf

Lxe_rand_seed_leaf:
    mov rax, 0x9E3779B97F4A7C15
    xor rsi, rax
    jnz 1f
    mov esi, 1
1:  mov qword ptr [r10], rsi
    xor eax, eax
    ret

Lxe_rand_autoseed:
    rdtsc
    shl rdx, 32
    or rax, rdx
    mov rsi, 0xcafedeadbeeffeed
    xor rsi, rax
    or rsi, 1
    mov qword ptr [r10], rsi
    ret

Lxe_rand_u64_leaf:
    mov rax, qword ptr [r10]
    test rax, rax
    jnz Lxe_wy_step
    call Lxe_rand_autoseed
    mov rax, qword ptr [r10]
Lxe_wy_step:
    mov rcx, 0xa0761d6478bd642f
    mov rax, rcx
    lock xadd qword ptr [r10], rax          # atomic WyRand state advance (#116)
    add rax, rcx                            # rax = new_state = old_state + C
    mov rcx, 0xe7037ed1a0b428db
    xor rcx, rax
    mul rcx                         # rdx:rax = s * (s ^ c)
    xor rax, rdx
    ret

Lxe_rand_range_leaf:
    cmp rdx, rsi
    jle Lxe_rr_bad
    mov rdi, rdx
    sub rdi, rsi                    # unsigned span = (u64)max - (u64)min
    push rsi                        # [rsp+8] = min
    push rdi                        # [rsp+0] = span
    call Lxe_rand_u64_leaf
    mov rdi, qword ptr [rsp]
    mul rdi                         # rdx:rax = r * span
    cmp rax, rdi
    jae Lxe_rr_done                 # fast path: lo >= span (no division!)
    mov r8, rdx                     # save hi
    mov r9, rax                     # save lo
    mov rax, rdi
    neg rax
    xor edx, edx
    div rdi                         # rdx = t = (-span) % span
    mov r11, rdx                    # r11 = threshold t
    mov rdx, r8
    cmp r9, r11
    jae Lxe_rr_done
Lxe_rr_rej:
    push r11
    call Lxe_rand_u64_leaf
    pop r11
    mov rdi, qword ptr [rsp]
    mul rdi
    cmp rax, r11
    jb Lxe_rr_rej
Lxe_rr_done:
    add rsp, 8                      # drop span
    pop rsi                         # min
    lea rax, [rsi + rdx]
    ret
Lxe_rr_bad:
    mov rax, rsi
    ret

Lxe_rand_f64_leaf:
    call Lxe_rand_u64_leaf
    shr rax, 11
    cvtsi2sd xmm0, rax
    mov rcx, 0x3ca0000000000000
    movq xmm1, rcx
    mulsd xmm0, xmm1
    movq rax, xmm0
    ret

# 4x Unrolled Register-Resident WyRand Reduction (op 22=XOR, op 23=ADD)
# Entry: rsi=count (>=0), rdx=init_acc, r10=bss_ptr -> rax=new_acc (100% bit-identical!)
.p2align 4
Lxe_rand_reduce_xor_leaf:
    push rbx; push r12; push r13; push r14; push r15
    mov r9, rdx                     # save acc before auto-seeding clobbers edx
    mov r8, qword ptr [r10]
    test r8, r8
    jnz Lxrrx_go
    rdtsc; shl rdx, 32; or rax, rdx
    mov r8, 0xcafedeadbeeffeed; xor r8, rax; or r8, 1
Lxrrx_go:
    mov rcx, rsi                    # rem
    mov r11, 0xa0761d6478bd642f     # C
    mov r12, 0xe7037ed1a0b428db     # C2
    lea r13, [r11 + r11]            # 2C
    lea r14, [r13 + r11]            # 3C
    lea r15, [r13 + r13]            # 4C
    cmp rcx, 4
    jb Lxrrx_tail
.p2align 4
Lxrrx_lp4:
    lea rdi, [r8 + r11]
    lea rsi, [r8 + r13]
    lea rbx, [r8 + r14]
    add r8, r15

    mov rax, rdi; xor rdi, r12; mul rdi; xor rax, rdx; xor r9, rax
    mov rax, rsi; xor rsi, r12; mul rsi; xor rax, rdx; xor r9, rax
    mov rax, rbx; xor rbx, r12; mul rbx; xor rax, rdx; xor r9, rax
    mov rax, r8;  mov rdi, r8; xor rdi, r12; mul rdi; xor rax, rdx; xor r9, rax

    sub rcx, 4
    cmp rcx, 4
    jae Lxrrx_lp4
Lxrrx_tail:
    test rcx, rcx
    jz Lxrrx_done
Lxrrx_tl:
    add r8, r11
    mov rax, r8; mov rdi, r8; xor rdi, r12; mul rdi; xor rax, rdx; xor r9, rax
    dec rcx
    jnz Lxrrx_tl
Lxrrx_done:
    mov qword ptr [r10], r8
    mov rax, r9
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

.p2align 4
Lxe_rand_reduce_add_leaf:
    push rbx; push r12; push r13; push r14; push r15
    mov r9, rdx                     # save acc before auto-seeding clobbers edx
    mov r8, qword ptr [r10]
    test r8, r8
    jnz Lxrra_go
    rdtsc; shl rdx, 32; or rax, rdx
    mov r8, 0xcafedeadbeeffeed; xor r8, rax; or r8, 1
Lxrra_go:
    mov rcx, rsi
    mov r11, 0xa0761d6478bd642f
    mov r12, 0xe7037ed1a0b428db
    lea r13, [r11 + r11]
    lea r14, [r13 + r11]
    lea r15, [r13 + r13]
    cmp rcx, 4
    jb Lxrra_tail
.p2align 4
Lxrra_lp4:
    lea rdi, [r8 + r11]
    lea rsi, [r8 + r13]
    lea rbx, [r8 + r14]
    add r8, r15

    mov rax, rdi; xor rdi, r12; mul rdi; xor rax, rdx; add r9, rax
    mov rax, rsi; xor rsi, r12; mul rsi; xor rax, rdx; add r9, rax
    mov rax, rbx; xor rbx, r12; mul rbx; xor rax, rdx; add r9, rax
    mov rax, r8;  mov rdi, r8; xor rdi, r12; mul rdi; xor rax, rdx; add r9, rax

    sub rcx, 4
    cmp rcx, 4
    jae Lxrra_lp4
Lxrra_tail:
    test rcx, rcx
    jz Lxrra_done
Lxrra_tl:
    add r8, r11
    mov rax, r8; mov rdi, r8; xor rdi, r12; mul rdi; xor rax, rdx; add r9, rax
    dec rcx
    jnz Lxrra_tl
Lxrra_done:
    mov qword ptr [r10], r8
    mov rax, r9
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# ============================================================================
# UTILITY: 64-Byte Unrolled Page-Safe SSE2 strlen(rdi=s) -> rax
# ============================================================================
Lxe_strlen:
    mov rax, rdi
    pxor xmm0, xmm0
    mov ecx, eax
    and ecx, 0xfff
    cmp ecx, 0xff0
    ja Lxs_a
    movdqu xmm1, xmmword ptr [rax]
    pcmpeqb xmm1, xmm0
    pmovmskb edx, xmm1
    test edx, edx
    jnz Lxs_h
    add rax, 16
    and rax, -16
    jmp Lxs_v64
Lxs_a:
    test al, 15; jz Lxs_v64
    cmp byte ptr [rax], 0; je Lxs_d
    inc rax; jmp Lxs_a
.p2align 4
Lxs_v64:
    mov ecx, eax
    and ecx, 0xfff
    cmp ecx, 0xfc0
    ja Lxs_v16
    movdqa xmm1, xmmword ptr [rax]
    movdqa xmm2, xmmword ptr [rax + 16]
    movdqa xmm3, xmmword ptr [rax + 32]
    movdqa xmm4, xmmword ptr [rax + 48]
    pcmpeqb xmm1, xmm0
    pcmpeqb xmm2, xmm0
    pcmpeqb xmm3, xmm0
    pcmpeqb xmm4, xmm0
    por xmm1, xmm2
    por xmm3, xmm4
    por xmm1, xmm3
    pmovmskb edx, xmm1
    test edx, edx
    jnz Lxs_v16
    add rax, 64
    jmp Lxs_v64
Lxs_v16:
    movdqa xmm1, xmmword ptr [rax]
    pcmpeqb xmm1, xmm0
    pmovmskb edx, xmm1
    test edx, edx; jnz Lxs_h
    add rax, 16; jmp Lxs_v16
Lxs_h:
    bsf edx, edx; add rax, rdx
Lxs_d:
    sub rax, rdi
    ret

# Cached strlen(rdi=s, rsi=bss_ptr) -> rax=len (checks Slots 4/5/0; rotates 4->5 on miss)
Lxe_strlen_cached:
    cmp rdi, qword ptr [rsi + 0x80]; je 1f
    cmp rdi, qword ptr [rsi + 0x90]; je 2f
    cmp rdi, qword ptr [rsi + 0x40]; je 3f
    push rsi
    call Lxe_strlen
    pop rsi
    mov rcx, qword ptr [rsi + 0x80]
    mov rdx, qword ptr [rsi + 0x88]
    mov qword ptr [rsi + 0x90], rcx
    mov qword ptr [rsi + 0x98], rdx
    mov qword ptr [rsi + 0x80], rdi
    mov qword ptr [rsi + 0x88], rax
    ret
1:  mov rax, qword ptr [rsi + 0x88]; ret
2:  mov rax, qword ptr [rsi + 0x98]; ret
3:  mov rax, qword ptr [rsi + 0x48]; ret

# Cached CPUID feature probe: Lxe_cpu_caps(rdi=bss_ptr) -> eax
# bit 0: probed, bit 1: SSSE3 + SHA-NI (leaf 7 EBX[29]), bit 2: OSXSAVE + AVX2 + XCR0 YMM
Lxe_cpu_caps:
    mov eax, dword ptr [rdi + 0x10]
    test eax, 1
    jnz 9f
    push rbx
    push rdi
    mov r8d, 1
    xor eax, eax; cpuid
    cmp eax, 7; jb 8f
    mov eax, 1; cpuid
    mov r9d, ecx
    mov eax, 7; xor ecx, ecx; cpuid
    mov r10d, ebx
    bt r9d, 9; jnc 1f
    bt r10d, 29; jnc 1f
    or r8d, 2
1:  bt r9d, 27; jnc 8f
    bt r10d, 5; jnc 8f
    xor ecx, ecx
    xgetbv
    and eax, 6
    cmp eax, 6; jne 8f
    or r8d, 4
8:  pop rdi
    pop rbx
    mov eax, r8d
    mov dword ptr [rdi + 0x10], eax
9:  ret

# ============================================================================
# CRYPTO: Fully-Unrolled 64-Round x86_64 SHA-256 + SSSE3 Hex Digest + HMAC
# ============================================================================
# Macro definitions for SHA-256 schedule/rounds, MD5 rounds, and SSSE3 hex encoding
.macro XSHA_SCHED off
    mov eax, dword ptr [rsp + (\off) - 60]; mov edx, eax; ror edx, 7; mov edi, eax; ror edi, 18; xor edx, edi; shr eax, 3; xor edx, eax
    mov eax, dword ptr [rsp + (\off) - 8];  mov edi, eax; ror edi, 17; mov r8d, eax; ror r8d, 19; xor edi, r8d; shr eax, 10; xor edi, eax
    add edx, dword ptr [rsp + (\off) - 64]; add edx, dword ptr [rsp + (\off) - 28]; add edx, edi; mov dword ptr [rsp + (\off)], edx
.endm

.macro XSHA_ROUND a, b, c, d, e, f, g, h, h64, woff, k
    add \h, dword ptr [rsp + (\woff)]
    lea \h, [\h64 + (\k)]
    mov eax, \e; ror eax, 6; mov edx, \e; ror edx, 11; xor eax, edx; mov edx, \e; ror edx, 25; xor eax, edx
    mov edx, \f; xor edx, \g; and edx, \e; xor edx, \g
    add \h, eax; add \h, edx; add \d, \h
    mov eax, \a; ror eax, 2; mov edx, \a; ror edx, 13; xor eax, edx; mov edx, \a; ror edx, 22; xor eax, edx
    mov edx, \a; mov ebx, \a; or edx, \b; and ebx, \b; and edx, \c; or edx, ebx
    add \h, eax; add \h, edx
.endm

.macro XSHA256_NI_R4 m0, m1, m2, m3, koff, do_msg
    movdqa xmm0, \m0
    paddd  xmm0, xmmword ptr [r8 + \koff]
    sha256rnds2 xmm6, xmm5
    .if \do_msg
    sha256msg1 \m0, \m1
    movdqa xmm7, \m3
    palignr xmm7, \m2, 4
    paddd \m0, xmm7
    sha256msg2 \m0, \m3
    .endif
    pshufd xmm0, xmm0, 0x0E
    sha256rnds2 xmm5, xmm6
.endm

.macro XMD5_F a, a64, b, c, d, next_moff, k, s
    lea \a, [\a64 + rax + (\k)]
    mov eax, dword ptr [rsi + (\next_moff)]
    mov edx, \c; xor edx, \d; and edx, \b; xor edx, \d
    add \a, edx; rol \a, \s; add \a, \b
.endm

.macro XMD5_G a, a64, b, c, d, next_moff, k, s
    lea \a, [\a64 + rax + (\k)]
    mov eax, dword ptr [rsi + (\next_moff)]
    mov edx, \d; not edx; and edx, \c; add \a, edx
    mov edx, \d; and edx, \b
    add \a, edx; rol \a, \s; add \a, \b
.endm

.macro XMD5_H a, a64, b, c, d, next_moff, k, s
    lea \a, [\a64 + rax + (\k)]
    mov eax, dword ptr [rsi + (\next_moff)]
    mov edx, \c; xor edx, \d; xor edx, \b
    add \a, edx; rol \a, \s; add \a, \b
.endm

.macro XMD5_I a, a64, b, c, d, next_moff, k, s
    lea \a, [\a64 + rax + (\k)]
    mov eax, dword ptr [rsi + (\next_moff)]
    mov edx, \d; not edx; or edx, \b; xor edx, \c
    add \a, edx; rol \a, \s; add \a, \b
.endm

.macro XMD5_I_LAST a, a64, b, c, d, k, s
    lea \a, [\a64 + rax + (\k)]
    mov edx, \d; not edx; or edx, \b; xor edx, \c
    add \a, edx; rol \a, \s; add \a, \b
.endm

.macro XHEX16 src, dst, lut, mask
    movdqu xmm0, xmmword ptr [\src]
    movdqa xmm1, xmm0; psrlw xmm1, 4; pand xmm1, \mask
    pand xmm0, \mask
    movdqa xmm2, \lut; pshufb xmm2, xmm1
    movdqa xmm3, \lut; pshufb xmm3, xmm0
    movdqa xmm6, xmm2; punpcklbw xmm6, xmm3
    movdqa xmm7, xmm2; punpckhbw xmm7, xmm3
    movdqu xmmword ptr [\dst], xmm6
    movdqu xmmword ptr [\dst + 16], xmm7
.endm
Lxsha_init:
    lea rax, [rip + Lxsha_iv]
    movdqu xmm0, xmmword ptr [rax]
    movdqu xmm1, xmmword ptr [rax + 16]
    movdqu xmmword ptr [rdi], xmm0
    movdqu xmmword ptr [rdi + 16], xmm1
    ret

# Lxsha_blocks(rdi=state32, rsi=data, rdx=num_blocks, rcx=bss_ptr)
# Runtime-dispatches to SHA-NI (CPUID leaf 7 EBX[29] & SSSE3), fallback to 64-round unrolled scalar!
.p2align 4
Lxsha_blocks:
    test rdx, rdx
    jz Lxsb_done
    mov eax, dword ptr [rcx + 0x10]
    test eax, 1
    jnz 1f
    push rdi; push rsi; push rdx; push rcx
    mov rdi, rcx
    call Lxe_cpu_caps
    pop rcx; pop rdx; pop rsi; pop rdi
1:  test eax, 2
    jnz Lxsha_blocks_ni
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 296
    mov qword ptr [rsp + 256], rdi
    mov qword ptr [rsp + 264], rsi
    mov qword ptr [rsp + 272], rdx
    lea rax, [rip + Lxbswap32_mask]
    movdqa xmm5, xmmword ptr [rax]
.p2align 4
Lxsb_blk:
    mov rsi, qword ptr [rsp + 264]
    # SSSE3 16-byte bswap for W[0..15]!
    movdqu xmm0, xmmword ptr [rsi]
    movdqu xmm1, xmmword ptr [rsi + 16]
    movdqu xmm2, xmmword ptr [rsi + 32]
    movdqu xmm3, xmmword ptr [rsi + 48]
    pshufb xmm0, xmm5
    pshufb xmm1, xmm5
    pshufb xmm2, xmm5
    pshufb xmm3, xmm5
    movdqu xmmword ptr [rsp], xmm0
    movdqu xmmword ptr [rsp + 16], xmm1
    movdqu xmmword ptr [rsp + 32], xmm2
    movdqu xmmword ptr [rsp + 48], xmm3
    XSHA_SCHED 64
    XSHA_SCHED 68
    XSHA_SCHED 72
    XSHA_SCHED 76
    XSHA_SCHED 80
    XSHA_SCHED 84
    XSHA_SCHED 88
    XSHA_SCHED 92
    XSHA_SCHED 96
    XSHA_SCHED 100
    XSHA_SCHED 104
    XSHA_SCHED 108
    XSHA_SCHED 112
    XSHA_SCHED 116
    XSHA_SCHED 120
    XSHA_SCHED 124
    XSHA_SCHED 128
    XSHA_SCHED 132
    XSHA_SCHED 136
    XSHA_SCHED 140
    XSHA_SCHED 144
    XSHA_SCHED 148
    XSHA_SCHED 152
    XSHA_SCHED 156
    XSHA_SCHED 160
    XSHA_SCHED 164
    XSHA_SCHED 168
    XSHA_SCHED 172
    XSHA_SCHED 176
    XSHA_SCHED 180
    XSHA_SCHED 184
    XSHA_SCHED 188
    XSHA_SCHED 192
    XSHA_SCHED 196
    XSHA_SCHED 200
    XSHA_SCHED 204
    XSHA_SCHED 208
    XSHA_SCHED 212
    XSHA_SCHED 216
    XSHA_SCHED 220
    XSHA_SCHED 224
    XSHA_SCHED 228
    XSHA_SCHED 232
    XSHA_SCHED 236
    XSHA_SCHED 240
    XSHA_SCHED 244
    XSHA_SCHED 248
    XSHA_SCHED 252

    mov rdi, qword ptr [rsp + 256]
    mov r8d,  dword ptr [rdi + 0]
    mov r9d,  dword ptr [rdi + 4]
    mov r10d, dword ptr [rdi + 8]
    mov r11d, dword ptr [rdi + 12]
    mov r12d, dword ptr [rdi + 16]
    mov r13d, dword ptr [rdi + 20]
    mov r14d, dword ptr [rdi + 24]
    mov r15d, dword ptr [rdi + 28]
    XSHA_ROUND r8d , r9d , r10d, r11d, r12d, r13d, r14d, r15d, r15,   0, 1116352408
    XSHA_ROUND r15d, r8d , r9d , r10d, r11d, r12d, r13d, r14d, r14,   4, 1899447441
    XSHA_ROUND r14d, r15d, r8d , r9d , r10d, r11d, r12d, r13d, r13,   8, -1245643825
    XSHA_ROUND r13d, r14d, r15d, r8d , r9d , r10d, r11d, r12d, r12,  12, -373957723
    XSHA_ROUND r12d, r13d, r14d, r15d, r8d , r9d , r10d, r11d, r11,  16, 961987163
    XSHA_ROUND r11d, r12d, r13d, r14d, r15d, r8d , r9d , r10d, r10,  20, 1508970993
    XSHA_ROUND r10d, r11d, r12d, r13d, r14d, r15d, r8d , r9d , r9 ,  24, -1841331548
    XSHA_ROUND r9d , r10d, r11d, r12d, r13d, r14d, r15d, r8d , r8 ,  28, -1424204075
    XSHA_ROUND r8d , r9d , r10d, r11d, r12d, r13d, r14d, r15d, r15,  32, -670586216
    XSHA_ROUND r15d, r8d , r9d , r10d, r11d, r12d, r13d, r14d, r14,  36, 310598401
    XSHA_ROUND r14d, r15d, r8d , r9d , r10d, r11d, r12d, r13d, r13,  40, 607225278
    XSHA_ROUND r13d, r14d, r15d, r8d , r9d , r10d, r11d, r12d, r12,  44, 1426881987
    XSHA_ROUND r12d, r13d, r14d, r15d, r8d , r9d , r10d, r11d, r11,  48, 1925078388
    XSHA_ROUND r11d, r12d, r13d, r14d, r15d, r8d , r9d , r10d, r10,  52, -2132889090
    XSHA_ROUND r10d, r11d, r12d, r13d, r14d, r15d, r8d , r9d , r9 ,  56, -1680079193
    XSHA_ROUND r9d , r10d, r11d, r12d, r13d, r14d, r15d, r8d , r8 ,  60, -1046744716
    XSHA_ROUND r8d , r9d , r10d, r11d, r12d, r13d, r14d, r15d, r15,  64, -459576895
    XSHA_ROUND r15d, r8d , r9d , r10d, r11d, r12d, r13d, r14d, r14,  68, -272742522
    XSHA_ROUND r14d, r15d, r8d , r9d , r10d, r11d, r12d, r13d, r13,  72, 264347078
    XSHA_ROUND r13d, r14d, r15d, r8d , r9d , r10d, r11d, r12d, r12,  76, 604807628
    XSHA_ROUND r12d, r13d, r14d, r15d, r8d , r9d , r10d, r11d, r11,  80, 770255983
    XSHA_ROUND r11d, r12d, r13d, r14d, r15d, r8d , r9d , r10d, r10,  84, 1249150122
    XSHA_ROUND r10d, r11d, r12d, r13d, r14d, r15d, r8d , r9d , r9 ,  88, 1555081692
    XSHA_ROUND r9d , r10d, r11d, r12d, r13d, r14d, r15d, r8d , r8 ,  92, 1996064986
    XSHA_ROUND r8d , r9d , r10d, r11d, r12d, r13d, r14d, r15d, r15,  96, -1740746414
    XSHA_ROUND r15d, r8d , r9d , r10d, r11d, r12d, r13d, r14d, r14, 100, -1473132947
    XSHA_ROUND r14d, r15d, r8d , r9d , r10d, r11d, r12d, r13d, r13, 104, -1341970488
    XSHA_ROUND r13d, r14d, r15d, r8d , r9d , r10d, r11d, r12d, r12, 108, -1084653625
    XSHA_ROUND r12d, r13d, r14d, r15d, r8d , r9d , r10d, r11d, r11, 112, -958395405
    XSHA_ROUND r11d, r12d, r13d, r14d, r15d, r8d , r9d , r10d, r10, 116, -710438585
    XSHA_ROUND r10d, r11d, r12d, r13d, r14d, r15d, r8d , r9d , r9 , 120, 113926993
    XSHA_ROUND r9d , r10d, r11d, r12d, r13d, r14d, r15d, r8d , r8 , 124, 338241895
    XSHA_ROUND r8d , r9d , r10d, r11d, r12d, r13d, r14d, r15d, r15, 128, 666307205
    XSHA_ROUND r15d, r8d , r9d , r10d, r11d, r12d, r13d, r14d, r14, 132, 773529912
    XSHA_ROUND r14d, r15d, r8d , r9d , r10d, r11d, r12d, r13d, r13, 136, 1294757372
    XSHA_ROUND r13d, r14d, r15d, r8d , r9d , r10d, r11d, r12d, r12, 140, 1396182291
    XSHA_ROUND r12d, r13d, r14d, r15d, r8d , r9d , r10d, r11d, r11, 144, 1695183700
    XSHA_ROUND r11d, r12d, r13d, r14d, r15d, r8d , r9d , r10d, r10, 148, 1986661051
    XSHA_ROUND r10d, r11d, r12d, r13d, r14d, r15d, r8d , r9d , r9 , 152, -2117940946
    XSHA_ROUND r9d , r10d, r11d, r12d, r13d, r14d, r15d, r8d , r8 , 156, -1838011259
    XSHA_ROUND r8d , r9d , r10d, r11d, r12d, r13d, r14d, r15d, r15, 160, -1564481375
    XSHA_ROUND r15d, r8d , r9d , r10d, r11d, r12d, r13d, r14d, r14, 164, -1474664885
    XSHA_ROUND r14d, r15d, r8d , r9d , r10d, r11d, r12d, r13d, r13, 168, -1035236496
    XSHA_ROUND r13d, r14d, r15d, r8d , r9d , r10d, r11d, r12d, r12, 172, -949202525
    XSHA_ROUND r12d, r13d, r14d, r15d, r8d , r9d , r10d, r11d, r11, 176, -778901479
    XSHA_ROUND r11d, r12d, r13d, r14d, r15d, r8d , r9d , r10d, r10, 180, -694614492
    XSHA_ROUND r10d, r11d, r12d, r13d, r14d, r15d, r8d , r9d , r9 , 184, -200395387
    XSHA_ROUND r9d , r10d, r11d, r12d, r13d, r14d, r15d, r8d , r8 , 188, 275423344
    XSHA_ROUND r8d , r9d , r10d, r11d, r12d, r13d, r14d, r15d, r15, 192, 430227734
    XSHA_ROUND r15d, r8d , r9d , r10d, r11d, r12d, r13d, r14d, r14, 196, 506948616
    XSHA_ROUND r14d, r15d, r8d , r9d , r10d, r11d, r12d, r13d, r13, 200, 659060556
    XSHA_ROUND r13d, r14d, r15d, r8d , r9d , r10d, r11d, r12d, r12, 204, 883997877
    XSHA_ROUND r12d, r13d, r14d, r15d, r8d , r9d , r10d, r11d, r11, 208, 958139571
    XSHA_ROUND r11d, r12d, r13d, r14d, r15d, r8d , r9d , r10d, r10, 212, 1322822218
    XSHA_ROUND r10d, r11d, r12d, r13d, r14d, r15d, r8d , r9d , r9 , 216, 1537002063
    XSHA_ROUND r9d , r10d, r11d, r12d, r13d, r14d, r15d, r8d , r8 , 220, 1747873779
    XSHA_ROUND r8d , r9d , r10d, r11d, r12d, r13d, r14d, r15d, r15, 224, 1955562222
    XSHA_ROUND r15d, r8d , r9d , r10d, r11d, r12d, r13d, r14d, r14, 228, 2024104815
    XSHA_ROUND r14d, r15d, r8d , r9d , r10d, r11d, r12d, r13d, r13, 232, -2067236844
    XSHA_ROUND r13d, r14d, r15d, r8d , r9d , r10d, r11d, r12d, r12, 236, -1933114872
    XSHA_ROUND r12d, r13d, r14d, r15d, r8d , r9d , r10d, r11d, r11, 240, -1866530822
    XSHA_ROUND r11d, r12d, r13d, r14d, r15d, r8d , r9d , r10d, r10, 244, -1538233109
    XSHA_ROUND r10d, r11d, r12d, r13d, r14d, r15d, r8d , r9d , r9 , 248, -1090935817
    XSHA_ROUND r9d , r10d, r11d, r12d, r13d, r14d, r15d, r8d , r8 , 252, -965641998
    mov rdi, qword ptr [rsp + 256]
    add dword ptr [rdi + 0],  r8d
    add dword ptr [rdi + 4],  r9d
    add dword ptr [rdi + 8],  r10d
    add dword ptr [rdi + 12], r11d
    add dword ptr [rdi + 16], r12d
    add dword ptr [rdi + 20], r13d
    add dword ptr [rdi + 24], r14d
    add dword ptr [rdi + 28], r15d

    add qword ptr [rsp + 264], 64
    dec qword ptr [rsp + 272]
    jnz Lxsb_blk
    add rsp, 296
    pop r15; pop r14; pop r13; pop r12; pop rbx
    pop rbp
Lxsb_done:
    ret
.p2align 4
Lxsha_blocks_ni:
    movdqu xmm5, xmmword ptr [rdi]
    movdqu xmm6, xmmword ptr [rdi + 16]
    pshufd xmm5, xmm5, 0x1B
    pshufd xmm6, xmm6, 0x1B
    movdqa xmm7, xmm6
    punpckhqdq xmm7, xmm5                   # STATE0 = (F, E, B, A)
    punpcklqdq xmm6, xmm5                   # STATE1 = (H, G, D, C)
    movdqa xmm5, xmm7
    movdqa xmm10, xmmword ptr [rip + Lxbswap32_mask]
.p2align 4
1:  movdqa xmm8, xmm5; movdqa xmm9, xmm6
    movdqu xmm1, xmmword ptr [rsi];      pshufb xmm1, xmm10
    movdqu xmm2, xmmword ptr [rsi + 16]; pshufb xmm2, xmm10
    movdqu xmm3, xmmword ptr [rsi + 32]; pshufb xmm3, xmm10
    movdqu xmm4, xmmword ptr [rsi + 48]; pshufb xmm4, xmm10
    lea r8, [rip + Lxsha_k]
    mov ecx, 3
2:  XSHA256_NI_R4 xmm1, xmm2, xmm3, xmm4,  0, 1
    XSHA256_NI_R4 xmm2, xmm3, xmm4, xmm1, 16, 1
    XSHA256_NI_R4 xmm3, xmm4, xmm1, xmm2, 32, 1
    XSHA256_NI_R4 xmm4, xmm1, xmm2, xmm3, 48, 1
    add r8, 64
    dec ecx; jnz 2b
    XSHA256_NI_R4 xmm1, xmm2, xmm3, xmm4,  0, 0
    XSHA256_NI_R4 xmm2, xmm3, xmm4, xmm1, 16, 0
    XSHA256_NI_R4 xmm3, xmm4, xmm1, xmm2, 32, 0
    XSHA256_NI_R4 xmm4, xmm1, xmm2, xmm3, 48, 0
    paddd xmm5, xmm8
    paddd xmm6, xmm9
    add rsi, 64
    dec rdx; jnz 1b
    movdqa xmm7, xmm6
    punpckhqdq xmm7, xmm5                   # (D, C, B, A)
    punpcklqdq xmm6, xmm5                   # (H, G, F, E)
    pshufd xmm7, xmm7, 0x1B                 # (A, B, C, D)
    pshufd xmm6, xmm6, 0x1B                 # (E, F, G, H)
    movdqu xmmword ptr [rdi], xmm7
    movdqu xmmword ptr [rdi + 16], xmm6
    ret

# Lxsha_pad_finish(rdi=state32, rsi=tail_ptr, rdx=tail_len, rcx=total_bytes, r8=bss_ptr)
# Pads the final <64-byte tail with 0x80 + big-endian bit length and runs Lxsha_blocks.
Lxsha_pad_finish:
    push rbx; push r12
    sub rsp, 136
    mov rbx, rdi                    # save state32
    mov r12, r8                     # save bss_ptr
    pxor xmm0, xmm0
    movdqu xmmword ptr [rsp],       xmm0
    movdqu xmmword ptr [rsp + 16],  xmm0
    movdqu xmmword ptr [rsp + 32],  xmm0
    movdqu xmmword ptr [rsp + 48],  xmm0
    movdqu xmmword ptr [rsp + 64],  xmm0
    movdqu xmmword ptr [rsp + 80],  xmm0
    movdqu xmmword ptr [rsp + 96],  xmm0
    movdqu xmmword ptr [rsp + 112], xmm0
    mov r8, rcx                     # total_bytes
    mov r9, rdx                     # tail_len
    mov rdi, rsp
    mov rcx, r9
    cld; rep movsb
    mov byte ptr [rsp + r9], 0x80
    mov rax, r8; shl rax, 3; bswap rax
    cmp r9, 56; jae Lxspf_two
    mov qword ptr [rsp + 56], rax
    mov edx, 1; jmp Lxspf_fin
Lxspf_two:
    mov qword ptr [rsp + 120], rax
    mov edx, 2
Lxspf_fin:
    mov rdi, rbx; mov rsi, rsp; mov rcx, r12; call Lxsha_blocks
    add rsp, 136
    pop r12; pop rbx
    ret

# Lxsha_raw(rdi=in, rsi=len, rdx=out32, rcx=bss_ptr)
Lxsha_raw:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14
    sub rsp, 32
    mov r12, rdi; mov r13, rsi; mov rbx, rdx; mov r14, rcx
    mov rdi, rsp; call Lxsha_init
    mov rdx, r13; shr rdx, 6
    test rdx, rdx; jz Lxsr_pad
    mov rdi, rsp; mov rsi, r12; mov rcx, r14; call Lxsha_blocks
    mov rax, r13; and rax, -64; add r12, rax
Lxsr_pad:
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13; and rdx, 63
    mov rcx, r13
    mov r8, r14
    call Lxsha_pad_finish
    lea rax, [rip + Lxbswap32_mask]
    movdqa xmm2, xmmword ptr [rax]
    movdqu xmm0, xmmword ptr [rsp]
    movdqu xmm1, xmmword ptr [rsp + 16]
    pshufb xmm0, xmm2
    pshufb xmm1, xmm2
    movdqu xmmword ptr [rbx], xmm0
    movdqu xmmword ptr [rbx + 16], xmm1
    add rsp, 32
    pop r14; pop r13; pop r12; pop rbx
    pop rbp
    ret

# SSSE3 32-byte digest -> 64-char lowercase hex!
Lxdigest_hex:
    push rbx; push r12
    mov r12, rdi
    mov edi, 65
    call rsi
    mov rbx, rax
    lea r8, [rip + Lxhex_lut]
    movdqu xmm4, xmmword ptr [r8]
    lea r8, [rip + Lxmask_0f]
    movdqa xmm5, xmmword ptr [r8]
    XHEX16 r12,        rbx,        xmm4, xmm5
    XHEX16 "r12 + 16", "rbx + 32", xmm4, xmm5
    mov byte ptr [rbx + 64], 0
    mov rax, rbx
    pop r12; pop rbx
    ret

Lxe_sha256_str:
    mov rdi, qword ptr [rbp - 56]
    call Lxe_strlen
    mov qword ptr [rbp - 64], rax
Lxe_sha256_bytes:
    sub rsp, 32
    mov rdi, qword ptr [rbp - 56]
    mov rsi, qword ptr [rbp - 64]
    mov rdx, rsp
    mov rcx, qword ptr [rbp - 88]
    call Lxsha_raw
    mov rdi, rsp
    mov rsi, qword ptr [rbp - 80]
    call Lxdigest_hex
    add rsp, 32
    jmp Lxe_ret

# ============================================================================
# CRYPTO: Fully-Unrolled 64-Round x86_64 MD5 (op 24 & op 25) + SSSE3 Hex!
# ============================================================================
# Lxmd5_blocks(rdi=state16, rsi=data, rdx=num_blocks) -> rsi=advanced data ptr
# Clobbers: rax, rcx, rdx, r8-r15 (including callee-saved r12-r15).
.p2align 4
Lxmd5_blocks:
    test rdx, rdx
    jz Lxmd5_done
    mov rcx, rdx
    mov r8d,  dword ptr [rdi + 0]
    mov r9d,  dword ptr [rdi + 4]
    mov r10d, dword ptr [rdi + 8]
    mov r11d, dword ptr [rdi + 12]
.p2align 4
Lxmd5_blk:
    mov r12d, r8d
    mov r13d, r9d
    mov r14d, r10d
    mov r15d, r11d
    mov eax, dword ptr [rsi + 0]
    XMD5_F r8d , r8 , r9d , r10d, r11d,  4,  -680876936,  7
    XMD5_F r11d, r11, r8d , r9d , r10d,  8,  -389564586, 12
    XMD5_F r10d, r10, r11d, r8d , r9d , 12,   606105819, 17
    XMD5_F r9d , r9 , r10d, r11d, r8d , 16, -1044525330, 22
    XMD5_F r8d , r8 , r9d , r10d, r11d, 20,  -176418897,  7
    XMD5_F r11d, r11, r8d , r9d , r10d, 24,  1200080426, 12
    XMD5_F r10d, r10, r11d, r8d , r9d , 28, -1473231341, 17
    XMD5_F r9d , r9 , r10d, r11d, r8d , 32,   -45705983, 22
    XMD5_F r8d , r8 , r9d , r10d, r11d, 36,  1770035416,  7
    XMD5_F r11d, r11, r8d , r9d , r10d, 40, -1958414417, 12
    XMD5_F r10d, r10, r11d, r8d , r9d , 44,      -42063, 17
    XMD5_F r9d , r9 , r10d, r11d, r8d , 48, -1990404162, 22
    XMD5_F r8d , r8 , r9d , r10d, r11d, 52,  1804603682,  7
    XMD5_F r11d, r11, r8d , r9d , r10d, 56,   -40341101, 12
    XMD5_F r10d, r10, r11d, r8d , r9d , 60, -1502002290, 17
    XMD5_F r9d , r9 , r10d, r11d, r8d ,  4,  1236535329, 22
    XMD5_G r8d , r8 , r9d , r10d, r11d, 24,  -165796510,  5
    XMD5_G r11d, r11, r8d , r9d , r10d, 44, -1069501632,  9
    XMD5_G r10d, r10, r11d, r8d , r9d ,  0,   643717713, 14
    XMD5_G r9d , r9 , r10d, r11d, r8d , 20,  -373897302, 20
    XMD5_G r8d , r8 , r9d , r10d, r11d, 40,  -701558691,  5
    XMD5_G r11d, r11, r8d , r9d , r10d, 60,    38016083,  9
    XMD5_G r10d, r10, r11d, r8d , r9d , 16,  -660478335, 14
    XMD5_G r9d , r9 , r10d, r11d, r8d , 36,  -405537848, 20
    XMD5_G r8d , r8 , r9d , r10d, r11d, 56,   568446438,  5
    XMD5_G r11d, r11, r8d , r9d , r10d, 12, -1019803690,  9
    XMD5_G r10d, r10, r11d, r8d , r9d , 32,  -187363961, 14
    XMD5_G r9d , r9 , r10d, r11d, r8d , 52,  1163531501, 20
    XMD5_G r8d , r8 , r9d , r10d, r11d,  8, -1444681467,  5
    XMD5_G r11d, r11, r8d , r9d , r10d, 28,   -51403784,  9
    XMD5_G r10d, r10, r11d, r8d , r9d , 48,  1735328473, 14
    XMD5_G r9d , r9 , r10d, r11d, r8d , 20, -1926607734, 20
    XMD5_H r8d , r8 , r9d , r10d, r11d, 32,     -378558,  4
    XMD5_H r11d, r11, r8d , r9d , r10d, 44, -2022574463, 11
    XMD5_H r10d, r10, r11d, r8d , r9d , 56,  1839030562, 16
    XMD5_H r9d , r9 , r10d, r11d, r8d ,  4,   -35309556, 23
    XMD5_H r8d , r8 , r9d , r10d, r11d, 16, -1530992060,  4
    XMD5_H r11d, r11, r8d , r9d , r10d, 28,  1272893353, 11
    XMD5_H r10d, r10, r11d, r8d , r9d , 40,  -155497632, 16
    XMD5_H r9d , r9 , r10d, r11d, r8d , 52, -1094730640, 23
    XMD5_H r8d , r8 , r9d , r10d, r11d,  0,   681279174,  4
    XMD5_H r11d, r11, r8d , r9d , r10d, 12,  -358537222, 11
    XMD5_H r10d, r10, r11d, r8d , r9d , 24,  -722521979, 16
    XMD5_H r9d , r9 , r10d, r11d, r8d , 36,    76029189, 23
    XMD5_H r8d , r8 , r9d , r10d, r11d, 48,  -640364487,  4
    XMD5_H r11d, r11, r8d , r9d , r10d, 60,  -421815835, 11
    XMD5_H r10d, r10, r11d, r8d , r9d ,  8,   530742520, 16
    XMD5_H r9d , r9 , r10d, r11d, r8d ,  0,  -995338651, 23
    XMD5_I r8d , r8 , r9d , r10d, r11d, 28,  -198630844,  6
    XMD5_I r11d, r11, r8d , r9d , r10d, 56,  1126891415, 10
    XMD5_I r10d, r10, r11d, r8d , r9d , 20, -1416354905, 15
    XMD5_I r9d , r9 , r10d, r11d, r8d , 48,   -57434055, 21
    XMD5_I r8d , r8 , r9d , r10d, r11d, 12,  1700485571,  6
    XMD5_I r11d, r11, r8d , r9d , r10d, 40, -1894986606, 10
    XMD5_I r10d, r10, r11d, r8d , r9d ,  4,    -1051523, 15
    XMD5_I r9d , r9 , r10d, r11d, r8d , 32, -2054922799, 21
    XMD5_I r8d , r8 , r9d , r10d, r11d, 60,  1873313359,  6
    XMD5_I r11d, r11, r8d , r9d , r10d, 24,   -30611744, 10
    XMD5_I r10d, r10, r11d, r8d , r9d , 52, -1560198380, 15
    XMD5_I r9d , r9 , r10d, r11d, r8d , 16,  1309151649, 21
    XMD5_I r8d , r8 , r9d , r10d, r11d, 44,  -145523070,  6
    XMD5_I r11d, r11, r8d , r9d , r10d,  8, -1120210379, 10
    XMD5_I r10d, r10, r11d, r8d , r9d , 36,   718787259, 15
    XMD5_I_LAST r9d , r9 , r10d, r11d, r8d ,  -343485551, 21
    add r8d,  r12d
    add r9d,  r13d
    add r10d, r14d
    add r11d, r15d
    add rsi, 64
    dec rcx
    jnz Lxmd5_blk
    mov dword ptr [rdi + 0],  r8d
    mov dword ptr [rdi + 4],  r9d
    mov dword ptr [rdi + 8],  r10d
    mov dword ptr [rdi + 12], r11d
Lxmd5_done:
    ret

Lxe_md5_str:
    mov rdi, qword ptr [rbp - 56]
    call Lxe_strlen
    mov qword ptr [rbp - 64], rax
Lxe_md5_bytes:
    sub rsp, 160                    # [rsp..15]=state, [rsp+16..143]=128B pad buf
    mov dword ptr [rsp + 0],  0x67452301
    mov dword ptr [rsp + 4],  0xefcdab89
    mov dword ptr [rsp + 8],  0x98badcfe
    mov dword ptr [rsp + 12], 0x10325476
    mov rsi, qword ptr [rbp - 56]
    mov rdx, qword ptr [rbp - 64]
    shr rdx, 6
    test rdx, rdx
    jz Lxmd5_pad
    mov rdi, rsp
    call Lxmd5_blocks
Lxmd5_pad:
    # rsi already points past full 64-byte blocks!
    pxor xmm0, xmm0
    movdqu xmmword ptr [rsp + 16], xmm0
    movdqu xmmword ptr [rsp + 32], xmm0
    movdqu xmmword ptr [rsp + 48], xmm0
    movdqu xmmword ptr [rsp + 64], xmm0
    movdqu xmmword ptr [rsp + 80], xmm0
    movdqu xmmword ptr [rsp + 96], xmm0
    movdqu xmmword ptr [rsp + 112], xmm0
    movdqu xmmword ptr [rsp + 128], xmm0
    mov rcx, qword ptr [rbp - 64]
    and rcx, 63
    lea rdi, [rsp + 16]
    push rcx
    cld; rep movsb
    pop rcx
    mov byte ptr [rsp + 16 + rcx], 0x80
    mov rax, qword ptr [rbp - 64]
    shl rax, 3                      # little-endian bit length!
    cmp rcx, 56
    jae Lxmd5_two
    mov qword ptr [rsp + 16 + 56], rax
    mov edx, 1
    jmp Lxmd5_fin
Lxmd5_two:
    mov qword ptr [rsp + 16 + 120], rax
    mov edx, 2
Lxmd5_fin:
    mov rdi, rsp
    lea rsi, [rsp + 16]
    call Lxmd5_blocks
    # SSSE3 16B LE digest -> 32-char lowercase hex!
    mov edi, 33
    call qword ptr [rbp - 80]
    lea r8, [rip + Lxhex_lut]
    movdqu xmm4, xmmword ptr [r8]
    lea r8, [rip + Lxmask_0f]
    movdqa xmm5, xmmword ptr [r8]
    XHEX16 rsp, rax, xmm4, xmm5
    mov byte ptr [rax + 32], 0
    add rsp, 160
    jmp Lxe_ret

Lxe_hmac_sha256:
    sub rsp, 256
    mov rdi, qword ptr [rbp - 56]; call Lxe_strlen; mov r12, rax
    mov rdi, qword ptr [rbp - 64]; call Lxe_strlen; mov r13, rax
    pxor xmm0, xmm0
    movdqu xmmword ptr [rsp], xmm0
    movdqu xmmword ptr [rsp + 16], xmm0
    movdqu xmmword ptr [rsp + 32], xmm0
    movdqu xmmword ptr [rsp + 48], xmm0
    cmp r12, 64; ja Lxhm_hk
    mov rdi, rsp; mov rsi, qword ptr [rbp - 56]; mov rcx, r12; cld; rep movsb
    jmp Lxhm_kok
Lxhm_hk:
    mov rdi, qword ptr [rbp - 56]; mov rsi, r12; mov rdx, rsp; mov rcx, qword ptr [rbp - 88]; call Lxsha_raw
Lxhm_kok:
    # SSE2 XOR 64-byte ipad
    lea rax, [rip + Lxpad_36]
    movdqa xmm4, xmmword ptr [rax]
    movdqu xmm0, xmmword ptr [rsp];      pxor xmm0, xmm4; movdqu xmmword ptr [rsp + 96], xmm0
    movdqu xmm1, xmmword ptr [rsp + 16]; pxor xmm1, xmm4; movdqu xmmword ptr [rsp + 112], xmm1
    movdqu xmm2, xmmword ptr [rsp + 32]; pxor xmm2, xmm4; movdqu xmmword ptr [rsp + 128], xmm2
    movdqu xmm3, xmmword ptr [rsp + 48]; pxor xmm3, xmm4; movdqu xmmword ptr [rsp + 144], xmm3
    lea rdi, [rsp + 192]; call Lxsha_init
    lea rdi, [rsp + 192]; lea rsi, [rsp + 96]; mov edx, 1; mov rcx, qword ptr [rbp - 88]; call Lxsha_blocks
    mov r14, qword ptr [rbp - 64]
    mov rdx, r13; shr rdx, 6
    test rdx, rdx; jz Lxhm_ipad
    lea rdi, [rsp + 192]; mov rsi, r14; mov rcx, qword ptr [rbp - 88]; call Lxsha_blocks
    mov rax, r13; and rax, -64; add r14, rax
Lxhm_ipad:
    lea rdi, [rsp + 192]
    mov rsi, r14
    mov rdx, r13; and rdx, 63
    lea rcx, [r13 + 64]
    mov r8, qword ptr [rbp - 88]
    call Lxsha_pad_finish
    lea rax, [rip + Lxbswap32_mask]
    movdqa xmm2, xmmword ptr [rax]
    movdqu xmm0, xmmword ptr [rsp + 192]; pshufb xmm0, xmm2; movdqu xmmword ptr [rsp + 160], xmm0
    movdqu xmm1, xmmword ptr [rsp + 208]; pshufb xmm1, xmm2; movdqu xmmword ptr [rsp + 176], xmm1
    # SSE2 XOR 64-byte opad
    lea rax, [rip + Lxpad_5c]
    movdqa xmm4, xmmword ptr [rax]
    movdqu xmm0, xmmword ptr [rsp];      pxor xmm0, xmm4; movdqu xmmword ptr [rsp + 96], xmm0
    movdqu xmm1, xmmword ptr [rsp + 16]; pxor xmm1, xmm4; movdqu xmmword ptr [rsp + 112], xmm1
    movdqu xmm2, xmmword ptr [rsp + 32]; pxor xmm2, xmm4; movdqu xmmword ptr [rsp + 128], xmm2
    movdqu xmm3, xmmword ptr [rsp + 48]; pxor xmm3, xmm4; movdqu xmmword ptr [rsp + 144], xmm3
    lea rdi, [rsp + 96]; mov esi, 96; lea rdx, [rsp + 64]; mov rcx, qword ptr [rbp - 88]; call Lxsha_raw
    lea rdi, [rsp + 64]; mov rsi, qword ptr [rbp - 80]; call Lxdigest_hex
    add rsp, 256
    jmp Lxe_ret

# ============================================================================
# CSPRNG: randomBytes (op 3) & secureU64 (op 16)
# ============================================================================
Lxe_rand_bytes:
    cmp qword ptr [rbp - 96], 3; jae Lxe_rb_e
    mov r12, qword ptr [rbp - 56]
    mov r13, qword ptr [rbp - 64]
    test r13, r13; jle Lxe_rb_z
    mov r14, r13
Lxe_rb_l:
    test r14, r14; jz Lxe_rb_d
    cmp qword ptr [rbp - 96], 1; je Lxe_rb_mac
    cmp qword ptr [rbp - 96], 2; je Lxe_rb_fbsd
    mov rdi, r12; mov rsi, r14; xor edx, edx
    mov eax, 318
    syscall
    cmp rax, -4; je Lxe_rb_l
    test rax, rax; jle Lxe_rb_e
    add r12, rax; sub r14, rax
    jmp Lxe_rb_l
Lxe_rb_fbsd:
    mov rdi, r12; mov rsi, r14; xor edx, edx
    mov eax, 563                    # FreeBSD SYS_getrandom
    syscall
    jnc 1f
    cmp eax, 4; je Lxe_rb_l
    jmp Lxe_rb_e
1:  test rax, rax; jle Lxe_rb_e
    add r12, rax; sub r14, rax
    jmp Lxe_rb_l
Lxe_rb_mac:
    mov rsi, 256
    cmp r14, rsi; cmovb rsi, r14
    mov rdi, r12
    mov eax, 0x20001f4
    syscall
    jc Lxe_rb_e
    add r12, rsi; sub r14, rsi
    jmp Lxe_rb_l
Lxe_rb_d:
    mov rax, r13; jmp Lxe_ret
Lxe_rb_z:
    xor eax, eax; jmp Lxe_ret
Lxe_rb_e:
    mov rax, -1; jmp Lxe_ret

Lxe_rand_secure_u64:
    sub rsp, 16
    mov qword ptr [rsp], 0
    cmp qword ptr [rbp - 96], 3; jae Lxe_rsu_d
    cmp qword ptr [rbp - 96], 1; je Lxe_rsu_m
    cmp qword ptr [rbp - 96], 2; je Lxe_rsu_fbsd
Lxe_rsu_lin:
    mov rdi, rsp; mov esi, 8; xor edx, edx
    mov eax, 318                    # Linux getrandom
    syscall
    cmp rax, -4; je Lxe_rsu_lin
    jmp Lxe_rsu_d
Lxe_rsu_fbsd:
    mov rdi, rsp; mov esi, 8; xor edx, edx
    mov eax, 563                    # FreeBSD getrandom
    syscall
    jnc Lxe_rsu_d
    cmp eax, 4; je Lxe_rsu_fbsd
    jmp Lxe_rsu_d
Lxe_rsu_m:
    mov rdi, rsp; mov esi, 8; mov eax, 0x20001f4; syscall
Lxe_rsu_d:
    mov rax, qword ptr [rsp]
    add rsp, 16
    jmp Lxe_ret

# ============================================================================
# ENCODING: SSSE3 SIMD Base64 Encode/Decode & Hex Encode/Decode!
# ============================================================================
Lxe_b64_enc:
    mov r12, qword ptr [rbp - 56]
    mov rdi, r12; mov rsi, qword ptr [rbp - 88]; call Lxe_strlen_cached; mov r13, rax
    test r13, r13; jz Lxe_empty_str
    lea rax, [r13 + 2]; xor edx, edx; mov ecx, 3; div rcx
    lea rdi, [rax * 4 + 1]
    call qword ptr [rbp - 80]
    mov r14, rax
    mov rdi, rax
    mov rsi, r12
    mov rcx, r13
    cmp rcx, 28
    jb Lxb64e_sse_chk
    # Check cached AVX2 capability (OSXSAVE + AVX2 + XCR0 YMM)
    mov r10, qword ptr [rbp - 88]
    mov eax, dword ptr [r10 + 0x10]
    test eax, 1
    jnz 1f
    push rdi; push rsi; push rcx
    mov rdi, r10; call Lxe_cpu_caps
    pop rcx; pop rsi; pop rdi
1:  test eax, 4
    jz Lxb64e_sse_chk
    # AVX2 256-bit Mula-Lemire Base64 Encode (24B -> 32B per iter!)
    lea r8, [rip + Lxb64e_shuf]
    vbroadcasti128 ymm8,  xmmword ptr [r8]
    vbroadcasti128 ymm9,  xmmword ptr [r8 + 16]
    vbroadcasti128 ymm10, xmmword ptr [r8 + 32]
    vbroadcasti128 ymm11, xmmword ptr [r8 + 48]
    vbroadcasti128 ymm12, xmmword ptr [r8 + 64]
    vbroadcasti128 ymm13, xmmword ptr [r8 + 80]
    vbroadcasti128 ymm14, xmmword ptr [r8 + 96]
    vbroadcasti128 ymm15, xmmword ptr [r8 + 112]
    vbroadcasti128 ymm7,  xmmword ptr [r8 + 128]
.p2align 4
Lxb64e_avx2:
    vmovdqu xmm0, xmmword ptr [rsi]
    vinserti128 ymm0, ymm0, xmmword ptr [rsi + 12], 1
    vpshufb ymm0, ymm0, ymm8
    vpand ymm1, ymm0, ymm9
    vpmulhuw ymm1, ymm1, ymm10
    vpand ymm0, ymm0, ymm11
    vpmullw ymm0, ymm0, ymm12
    vpor ymm0, ymm0, ymm1
    vpsubusb ymm1, ymm0, ymm13
    vpcmpgtb ymm2, ymm14, ymm0
    vpand ymm2, ymm2, ymm15
    vpor ymm1, ymm1, ymm2
    vpshufb ymm3, ymm7, ymm1
    vpaddb ymm0, ymm0, ymm3
    vmovdqu ymmword ptr [rdi], ymm0
    add rsi, 24
    add rdi, 32
    sub rcx, 24
    cmp rcx, 28
    jae Lxb64e_avx2
    vzeroupper
Lxb64e_sse_chk:
    cmp rcx, 16
    jb Lxb64e_sc_prep
    # SSSE3 Mula-Lemire Base64 Encode (12B -> 16B per iter, ~10x faster than scalar!)
    lea r8, [rip + Lxb64e_shuf]
    movdqa xmm8,  xmmword ptr [r8]          # shuf (1, 0, 2, 1, Ellipsis)
    movdqa xmm9,  xmmword ptr [r8 + 16]     # mask_ac 0x0fc0fc00
    movdqa xmm10, xmmword ptr [r8 + 32]     # mul_ac  0x04000040
    movdqa xmm11, xmmword ptr [r8 + 48]     # mask_bd 0x003f03f0
    movdqa xmm12, xmmword ptr [r8 + 64]     # mul_bd  0x01000010
    movdqa xmm13, xmmword ptr [r8 + 80]     # c51
    movdqa xmm14, xmmword ptr [r8 + 96]     # c26
    movdqa xmm15, xmmword ptr [r8 + 112]    # c13
    movdqa xmm7,  xmmword ptr [r8 + 128]    # enc_1reg_lut
.p2align 4
Lxb64e_simd:
    cmp rcx, 16
    jb Lxb64e_sc_prep
    movdqu xmm0, xmmword ptr [rsi]
    pshufb xmm0, xmm8
    movdqa xmm1, xmm0; pand xmm1, xmm9;  pmulhuw xmm1, xmm10
    pand   xmm0, xmm11; pmullw xmm0, xmm12
    por    xmm0, xmm1                       # 16 x 6-bit Base64 indices in 0..63
    movdqa xmm1, xmm0; psubusb xmm1, xmm13  # max(0, idx - 51)
    movdqa xmm2, xmm14; pcmpgtb xmm2, xmm0  # 26 > idx ? 0xFF : 0
    pand   xmm2, xmm15                      # 13 if idx < 26
    por    xmm1, xmm2
    movdqa xmm3, xmm7; pshufb xmm3, xmm1
    paddb  xmm0, xmm3
    movdqu xmmword ptr [rdi], xmm0
    add rsi, 12
    add rdi, 16
    sub rcx, 12
    jmp Lxb64e_simd
Lxb64e_sc_prep:
    lea r8, [rip + Lxb64_enc_lut]
Lxb64e_l:
    cmp rcx, 3; jb Lxb64e_t
    movzx eax, byte ptr [rsi]
    shl eax, 16
    movzx edx, byte ptr [rsi + 1]
    shl edx, 8
    or eax, edx
    movzx edx, byte ptr [rsi + 2]
    or eax, edx
    mov edx, eax; shr edx, 18; and edx, 63; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi], dl
    mov edx, eax; shr edx, 12; and edx, 63; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi + 1], dl
    mov edx, eax; shr edx, 6;  and edx, 63; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi + 2], dl
    and eax, 63;                            mov al, byte ptr [r8 + rax]; mov byte ptr [rdi + 3], al
    add rsi, 3; add rdi, 4; sub rcx, 3
    jmp Lxb64e_l
Lxb64e_t:
    test rcx, rcx; jz Lxb64e_f
    cmp rcx, 1; jne Lxb64e_t2
    movzx eax, byte ptr [rsi]
    mov edx, eax; shr edx, 2; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi], dl
    and eax, 3; shl eax, 4;   mov al, byte ptr [r8 + rax]; mov byte ptr [rdi + 1], al
    mov word ptr [rdi + 2], 0x3d3d
    add rdi, 4; jmp Lxb64e_f
Lxb64e_t2:
    movzx eax, byte ptr [rsi]; shl eax, 8
    movzx edx, byte ptr [rsi + 1]; or eax, edx
    mov edx, eax; shr edx, 10; and edx, 63; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi], dl
    mov edx, eax; shr edx, 4;  and edx, 63; mov dl, byte ptr [r8 + rdx]; mov byte ptr [rdi + 1], dl
    and eax, 15; shl eax, 2;                mov al, byte ptr [r8 + rax]; mov byte ptr [rdi + 2], al
    mov byte ptr [rdi + 3], '='
    add rdi, 4
Lxb64e_f:
    mov byte ptr [rdi], 0
    mov rcx, qword ptr [rbp - 88]
    sub rdi, r14
    mov qword ptr [rcx + 0x40], r14
    mov qword ptr [rcx + 0x48], rdi
    mov rax, r14
    jmp Lxe_ret
Lxe_empty_str:
    mov edi, 1; call qword ptr [rbp - 80]
    mov byte ptr [rax], 0
    jmp Lxe_ret

Lxe_b64_dec:
    mov r12, qword ptr [rbp - 56]
    mov rdi, r12; mov rsi, qword ptr [rbp - 88]; call Lxe_strlen_cached; mov r13, rax
    test r13, r13; jz Lxb64d_emp
    test r13, 3; jnz Lxb64d_null
    mov rax, r13; shr rax, 2; lea rax, [rax + rax * 2]
    xor ecx, ecx
    cmp byte ptr [r12 + r13 - 1], '='; jne Lxb64d_al
    inc rcx
    cmp byte ptr [r12 + r13 - 2], '='; jne Lxb64d_al
    inc rcx
Lxb64d_al:
    sub rax, rcx; lea rdi, [rax + 1]
    call qword ptr [rbp - 80]
    mov r14, rax; mov rdi, rax
    mov rsi, r12
    lea rcx, [r13 - 4]
    xor r9d, r9d
    # AVX2 256-bit Mula-Lemire Base64 Decode (32B -> 24B/iter while r9 + 40 <= rcx so 32B store never overruns!)
    cmp rcx, 40
    jb Lxb64d_sse_chk
    mov r10, qword ptr [rbp - 88]
    mov eax, dword ptr [r10 + 0x10]
    test eax, 1
    jnz 1f
    push rdi; push rsi; push rcx; push r9
    mov rdi, r10; call Lxe_cpu_caps
    pop r9; pop rcx; pop rsi; pop rdi
1:  test eax, 4
    jz Lxb64d_sse_chk
    lea r10, [rcx - 40]
    lea r8, [rip + Lxb64d_simd_tbl]
    vbroadcasti128 ymm8,  xmmword ptr [r8]
    vbroadcasti128 ymm9,  xmmword ptr [r8 + 16]
    vbroadcasti128 ymm10, xmmword ptr [r8 + 32]
    vbroadcasti128 ymm11, xmmword ptr [r8 + 48]
    vbroadcasti128 ymm12, xmmword ptr [r8 + 64]
    vbroadcasti128 ymm13, xmmword ptr [r8 + 80]
    vbroadcasti128 ymm14, xmmword ptr [r8 + 96]
    vbroadcasti128 ymm15, xmmword ptr [r8 + 112]
    vmovdqu ymm6, ymmword ptr [rip + Lxb64d_avx2_perm]
    vpxor ymm7, ymm7, ymm7
.p2align 4
Lxb64d_avx2:
    cmp r9, r10
    ja Lxb64d_avx2_chk
    vmovdqu ymm0, ymmword ptr [rsi]
    vpand ymm1, ymm0, ymm11
    vpsrlw ymm2, ymm0, 4
    vpand ymm2, ymm2, ymm11
    vpshufb ymm3, ymm8, ymm1
    vpshufb ymm4, ymm9, ymm2
    vpand ymm3, ymm3, ymm4
    vpor ymm7, ymm7, ymm3
    vpcmpeqb ymm5, ymm0, ymm12
    vpaddb ymm2, ymm2, ymm5
    vpshufb ymm5, ymm10, ymm2
    vpaddb ymm0, ymm0, ymm5
    vpmaddubsw ymm0, ymm0, ymm13
    vpmaddwd ymm0, ymm0, ymm14
    vpshufb ymm0, ymm0, ymm15
    vpermd ymm0, ymm6, ymm0
    vmovdqu ymmword ptr [rdi], ymm0
    add rsi, 32
    add rdi, 24
    add r9, 32
    jmp Lxb64d_avx2
Lxb64d_avx2_chk:
    vptest ymm7, ymm7
    vzeroupper
    jnz Lxb64d_null
Lxb64d_sse_chk:
    # SSSE3 Mula-Lemire Base64 Decode (16B -> 12B/iter while r9 + 20 <= rcx so 16B store never overruns!)
    lea r10, [rcx - 20]
    cmp rcx, 20
    jb Lxb64d_sc_prep
    lea r8, [rip + Lxb64d_simd_tbl]
    movdqa xmm8,  xmmword ptr [r8]          # lut_lo
    movdqa xmm9,  xmmword ptr [r8 + 16]     # lut_hi
    movdqa xmm10, xmmword ptr [r8 + 32]     # lut_roll
    movdqa xmm11, xmmword ptr [r8 + 48]     # mask_0f
    movdqa xmm12, xmmword ptr [r8 + 64]     # c2f ('/')
    movdqa xmm13, xmmword ptr [r8 + 80]     # mul_ub 0x01400140...
    movdqa xmm14, xmmword ptr [r8 + 96]     # mul_wd 0x00011000...
    movdqa xmm15, xmmword ptr [r8 + 112]    # pack_shuf (2, 1, 0, 6, 5, 4, Ellipsis)
    pxor xmm7, xmm7                         # error accumulator
.p2align 4
Lxb64d_simd:
    cmp r9, r10
    ja Lxb64d_simd_chk
    movdqu xmm0, xmmword ptr [rsi]
    movdqa xmm1, xmm0; pand xmm1, xmm11     # lo = b & 0x0f
    movdqa xmm2, xmm0; psrlw xmm2, 4; pand xmm2, xmm11 # hi = (b >> 4) & 0x0f
    movdqa xmm3, xmm8; pshufb xmm3, xmm1    # lut_lo[lo]
    movdqa xmm4, xmm9; pshufb xmm4, xmm2    # lut_hi[hi]
    pand   xmm3, xmm4
    por    xmm7, xmm3                       # accumulate any invalid byte!
    movdqa xmm5, xmm0; pcmpeqb xmm5, xmm12  # -1 if b == '/' else 0
    paddb  xmm2, xmm5                       # roll_idx = hi - (b=='/')
    movdqa xmm6, xmm10; pshufb xmm6, xmm2   # lut_roll[roll_idx]
    paddb  xmm0, xmm6                       # 16 x 6-bit decoded values!
    pmaddubsw xmm0, xmm13
    pmaddwd   xmm0, xmm14
    pshufb    xmm0, xmm15
    movdqu xmmword ptr [rdi], xmm0
    add rsi, 16
    add rdi, 12
    add r9, 16
    jmp Lxb64d_simd
Lxb64d_simd_chk:
    pxor xmm0, xmm0
    pcmpeqb xmm7, xmm0
    pmovmskb eax, xmm7
    cmp eax, 0xffff
    jne Lxb64d_null
Lxb64d_sc_prep:
    lea r8, [rip + Lxb64_dec_lut]
Lxb64d_l:
    cmp r9, rcx; jae Lxb64d_last
    movzx eax, byte ptr [rsi];     movzx eax, byte ptr [r8 + rax]
    movzx edx, byte ptr [rsi + 1]; movzx edx, byte ptr [r8 + rdx]
    movzx r10d, byte ptr [rsi + 2];movzx r10d, byte ptr [r8 + r10]
    movzx r11d, byte ptr [rsi + 3];movzx r11d, byte ptr [r8 + r11]
    mov ebx, eax; or ebx, edx; or ebx, r10d; or ebx, r11d
    test ebx, 0x80; jnz Lxb64d_null
    shl eax, 2; mov ebx, edx; shr ebx, 4; or eax, ebx; mov byte ptr [rdi], al
    shl edx, 4; mov ebx, r10d; shr ebx, 2; or edx, ebx; mov byte ptr [rdi + 1], dl
    shl r10d, 6; or r10d, r11d; mov byte ptr [rdi + 2], r10b
    add rsi, 4; add rdi, 3; add r9, 4
    jmp Lxb64d_l
Lxb64d_last:
    movzx eax, byte ptr [rsi];     movzx eax, byte ptr [r8 + rax]
    movzx edx, byte ptr [rsi + 1]; movzx edx, byte ptr [r8 + rdx]
    mov ebx, eax; or ebx, edx; test ebx, 0x80; jnz Lxb64d_null
    shl eax, 2; mov ebx, edx; shr ebx, 4; or eax, ebx; mov byte ptr [rdi], al; inc rdi
    movzx r10d, byte ptr [rsi + 2]
    cmp r10b, '='; je Lxb64d_p2
    movzx r10d, byte ptr [r8 + r10]; test r10d, 0x80; jnz Lxb64d_null
    shl edx, 4; mov ebx, r10d; shr ebx, 2; or edx, ebx; mov byte ptr [rdi], dl; inc rdi
    movzx r11d, byte ptr [rsi + 3]
    cmp r11b, '='; je Lxb64d_ok
    movzx r11d, byte ptr [r8 + r11]; test r11d, 0x80; jnz Lxb64d_null
    shl r10d, 6; or r10d, r11d; mov byte ptr [rdi], r10b; inc rdi
    jmp Lxb64d_ok
Lxb64d_p2:
    cmp byte ptr [rsi + 3], '='; jne Lxb64d_null
Lxb64d_ok:
    mov byte ptr [rdi], 0
    mov rcx, qword ptr [rbp - 88]
    sub rdi, r14
    mov qword ptr [rcx + 0x40], r14
    mov qword ptr [rcx + 0x48], rdi
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], r14
    jmp Lxe_ret
Lxb64d_emp:
    mov edi, 1; call qword ptr [rbp - 80]
    mov byte ptr [rax], 0
    mov r14, rax
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], r14
    jmp Lxe_ret
Lxb64d_null:
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 0
    mov qword ptr [rax + 8], 0
    jmp Lxe_ret

# SSSE3 2x Unrolled Hex Encode (32B -> 64B per iter!)
Lxe_hex_enc:
    mov r12, qword ptr [rbp - 56]
    mov rdi, r12; mov rsi, qword ptr [rbp - 88]; call Lxe_strlen_cached; mov r13, rax
    lea rdi, [r13 * 2 + 1]
    call qword ptr [rbp - 80]
    mov r14, rax; mov rdi, rax
    mov rsi, r12; mov rcx, r13
    lea r8, [rip + Lxhex_lut]
    lea r9, [rip + Lxmask_0f]
    cmp rcx, 32
    jb Lxhe_sse_prep
    mov r10, qword ptr [rbp - 88]
    mov eax, dword ptr [r10 + 0x10]
    test eax, 1
    jnz 1f
    push rdi; push rsi; push rcx; push r8; push r9
    mov rdi, r10; call Lxe_cpu_caps
    pop r9; pop r8; pop rcx; pop rsi; pop rdi
1:  test eax, 4
    jz Lxhe_sse_prep
    # AVX2 256-bit Hex Encode (32B -> 64B per iter!)
    vbroadcasti128 ymm8, xmmword ptr [r8]
    vbroadcasti128 ymm9, xmmword ptr [r9]
.p2align 4
Lxhe_avx2:
    vmovdqu ymm0, ymmword ptr [rsi]
    vpermq  ymm0, ymm0, 0xD8
    vpsrlw  ymm1, ymm0, 4
    vpand   ymm1, ymm1, ymm9
    vpand   ymm0, ymm0, ymm9
    vpshufb ymm2, ymm8, ymm1
    vpshufb ymm3, ymm8, ymm0
    vpunpcklbw ymm6, ymm2, ymm3
    vpunpckhbw ymm7, ymm2, ymm3
    vmovdqu ymmword ptr [rdi], ymm6
    vmovdqu ymmword ptr [rdi + 32], ymm7
    add rsi, 32; add rdi, 64; sub rcx, 32
    cmp rcx, 32
    jae Lxhe_avx2
    vzeroupper
Lxhe_sse_prep:
    movdqu xmm8, xmmword ptr [r8]
    movdqa xmm9, xmmword ptr [r9]
.p2align 4
Lxhe_simd2:
    cmp rcx, 32
    jb Lxhe_simd1
    XHEX16 rsi,        rdi,        xmm8, xmm9
    XHEX16 "rsi + 16", "rdi + 32", xmm8, xmm9
    add rsi, 32; add rdi, 64; sub rcx, 32
    jmp Lxhe_simd2
Lxhe_simd1:
    cmp rcx, 16
    jb Lxhe_sc
    XHEX16 rsi, rdi, xmm8, xmm9
    add rsi, 16; add rdi, 32; sub rcx, 16
Lxhe_sc:
    test rcx, rcx; jz Lxhe_f
    movzx edx, byte ptr [rsi]
    mov eax, edx; shr eax, 4; mov al, byte ptr [r8 + rax]; mov byte ptr [rdi], al
    and edx, 15;              mov al, byte ptr [r8 + rdx]; mov byte ptr [rdi + 1], al
    inc rsi; add rdi, 2; dec rcx
    jmp Lxhe_sc
Lxhe_f:
    mov byte ptr [rdi], 0
    mov rcx, qword ptr [rbp - 88]
    sub rdi, r14
    mov qword ptr [rcx + 0x50], r14
    mov qword ptr [rcx + 0x58], rdi
    mov rax, r14
    jmp Lxe_ret

# SSSE3 Hex Decode (32B -> 16B per iter, 100% validated across all 256 bytes!)
Lxe_hex_dec:
    mov r12, qword ptr [rbp - 56]
    mov rdi, r12; mov rsi, qword ptr [rbp - 88]; call Lxe_strlen_cached; mov r13, rax
    test r13, 1; jnz Lxb64d_null
    mov rcx, r13; shr rcx, 1
    lea rdi, [rcx + 1]
    push rcx
    call qword ptr [rbp - 80]
    pop rcx
    mov r14, rax; mov rdi, rax; mov rsi, r12
    cmp rcx, 32
    jb Lxhd_sse_chk
    mov r10, qword ptr [rbp - 88]
    mov eax, dword ptr [r10 + 0x10]
    test eax, 1
    jnz 1f
    push rdi; push rsi; push rcx
    mov rdi, r10; call Lxe_cpu_caps
    pop rcx; pop rsi; pop rdi
1:  test eax, 4
    jz Lxhd_sse_chk
    # AVX2 256-bit Hex Decode (64 hex chars -> 32 bytes per iter, 100% validated!)
    lea r8, [rip + Lxhexd_simd_tbl]
    vbroadcasti128 ymm8,  xmmword ptr [r8]
    vbroadcasti128 ymm9,  xmmword ptr [r8 + 16]
    vbroadcasti128 ymm10, xmmword ptr [r8 + 32]
    vbroadcasti128 ymm11, xmmword ptr [r8 + 48]
    vbroadcasti128 ymm12, xmmword ptr [r8 + 64]
    vbroadcasti128 ymm13, xmmword ptr [r8 + 80]
    vbroadcasti128 ymm14, xmmword ptr [r8 + 96]
    vbroadcasti128 ymm15, xmmword ptr [r8 + 112]
    vbroadcasti128 ymm6,  xmmword ptr [r8 + 128]
    vpcmpeqb ymm7, ymm7, ymm7
.p2align 4
Lxhd_avx2:
    vmovdqu ymm0, ymmword ptr [rsi]
    vpsubb ymm1, ymm0, ymm8; vpxor ymm1, ymm1, ymm11
    vpcmpgtb ymm2, ymm12, ymm1
    vpor ymm3, ymm0, ymm9; vpsubb ymm3, ymm3, ymm10; vpxor ymm3, ymm3, ymm11
    vpcmpgtb ymm4, ymm13, ymm3
    vpor ymm2, ymm2, ymm4; vpand ymm7, ymm7, ymm2
    vpand ymm0, ymm0, ymm14; vpand ymm4, ymm4, ymm15; vpaddb ymm0, ymm0, ymm4
    vpmaddubsw ymm0, ymm0, ymm6
    vmovdqu ymm1, ymmword ptr [rsi + 32]
    vpsubb ymm2, ymm1, ymm8; vpxor ymm2, ymm2, ymm11
    vpcmpgtb ymm3, ymm12, ymm2
    vpor ymm4, ymm1, ymm9; vpsubb ymm4, ymm4, ymm10; vpxor ymm4, ymm4, ymm11
    vpcmpgtb ymm5, ymm13, ymm4
    vpor ymm3, ymm3, ymm5; vpand ymm7, ymm7, ymm3
    vpand ymm1, ymm1, ymm14; vpand ymm5, ymm5, ymm15; vpaddb ymm1, ymm1, ymm5
    vpmaddubsw ymm1, ymm1, ymm6
    vpackuswb ymm0, ymm0, ymm1
    vpermq ymm0, ymm0, 0xD8
    vmovdqu ymmword ptr [rdi], ymm0
    add rsi, 64; add rdi, 32; sub rcx, 32
    cmp rcx, 32
    jae Lxhd_avx2
    vpmovmskb eax, ymm7
    vzeroupper
    cmp eax, -1
    jne Lxb64d_null
Lxhd_sse_chk:
    cmp rcx, 16
    jb Lxhd_sc_prep
    lea r8, [rip + Lxhexd_simd_tbl]
    movdqa xmm8,  xmmword ptr [r8]          # c48 ('0')
    movdqa xmm9,  xmmword ptr [r8 + 16]     # c20 (0x20)
    movdqa xmm10, xmmword ptr [r8 + 32]     # c97 ('a')
    movdqa xmm11, xmmword ptr [r8 + 48]     # c80 (0x80)
    movdqa xmm12, xmmword ptr [r8 + 64]     # c8a (0x80 + 10)
    movdqa xmm13, xmmword ptr [r8 + 80]     # c86 (0x80 + 6)
    movdqa xmm14, xmmword ptr [r8 + 96]     # mask_0f (0x0f)
    movdqa xmm15, xmmword ptr [r8 + 112]    # c9 (9)
    movdqa xmm6,  xmmword ptr [r8 + 128]    # mul_16_1 (0x01100110...)
    pcmpeqb xmm7, xmm7                      # all_valid = 0xFF...FF
.p2align 4
Lxhd_simd:
    cmp rcx, 16
    jb Lxhd_simd_chk
    # First 16 hex chars -> 8 bytes in xmm0
    movdqu xmm0, xmmword ptr [rsi]
    movdqa xmm1, xmm0; psubb xmm1, xmm8; pxor xmm1, xmm11
    movdqa xmm2, xmm12; pcmpgtb xmm2, xmm1  # is_dig
    movdqa xmm3, xmm0; por xmm3, xmm9; psubb xmm3, xmm10; pxor xmm3, xmm11
    movdqa xmm4, xmm13; pcmpgtb xmm4, xmm3  # is_let
    por    xmm2, xmm4; pand xmm7, xmm2      # all_valid &= (is_dig | is_let)
    pand   xmm0, xmm14; pand xmm4, xmm15; paddb xmm0, xmm4 # nib0 (0..15)
    pmaddubsw xmm0, xmm6                    # 8 packed bytes in 16-bit lanes!
    # Next 16 hex chars -> 8 bytes in xmm1
    movdqu xmm1, xmmword ptr [rsi + 16]
    movdqa xmm2, xmm1; psubb xmm2, xmm8; pxor xmm2, xmm11
    movdqa xmm3, xmm12; pcmpgtb xmm3, xmm2  # is_dig
    movdqa xmm4, xmm1; por xmm4, xmm9; psubb xmm4, xmm10; pxor xmm4, xmm11
    movdqa xmm5, xmm13; pcmpgtb xmm5, xmm4  # is_let
    por    xmm3, xmm5; pand xmm7, xmm3
    pand   xmm1, xmm14; pand xmm5, xmm15; paddb xmm1, xmm5 # nib1 (0..15)
    pmaddubsw xmm1, xmm6
    packuswb xmm0, xmm1                     # 16 decoded bytes!
    movdqu xmmword ptr [rdi], xmm0
    add rsi, 32; add rdi, 16; sub rcx, 16
    jmp Lxhd_simd
Lxhd_simd_chk:
    pmovmskb eax, xmm7
    cmp eax, 0xffff
    jne Lxb64d_null
Lxhd_sc_prep:
    lea r8, [rip + Lxhex_dec_lut]
Lxhd_l:
    test rcx, rcx; jz Lxb64d_ok
    movzx eax, byte ptr [rsi];     movzx eax, byte ptr [r8 + rax]
    movzx edx, byte ptr [rsi + 1]; movzx edx, byte ptr [r8 + rdx]
    mov ebx, eax; or ebx, edx; test ebx, 0x80; jnz Lxb64d_null
    shl eax, 4; or eax, edx; mov byte ptr [rdi], al
    add rsi, 2; inc rdi; dec rcx
    jmp Lxhd_l

# ============================================================================
# TIME: unixMs (9), unixSec (10), sleepUs (11)
# ============================================================================
Lxe_time_unix_ms:
    cmp qword ptr [rbp - 96], 3; jae Lxtm_unavail
    sub rsp, 32
    cmp qword ptr [rbp - 96], 1; je Lxtm_m
    mov eax, 228
    cmp qword ptr [rbp - 96], 2; jne 1f
    mov eax, 232                    # FreeBSD SYS_clock_gettime
1:  xor edi, edi; mov rsi, rsp; syscall
    mov rcx, qword ptr [rsp + 8]
    mov rdi, 1000000; mov rax, rcx; xor edx, edx; div rdi
    mov rcx, qword ptr [rsp]; imul rcx, rcx, 1000; add rax, rcx
    add rsp, 32; jmp Lxe_ret
Lxtm_m:
    mov rdi, rsp; xor esi, esi; xor edx, edx; mov eax, 0x2000074; syscall
    mov eax, dword ptr [rsp + 8]; xor edx, edx; mov ecx, 1000; div rcx
    mov rcx, qword ptr [rsp]; imul rcx, rcx, 1000; add rax, rcx
    add rsp, 32; jmp Lxe_ret
Lxtm_unavail:
    xor eax, eax; jmp Lxe_ret

Lxe_time_unix_sec:
    cmp qword ptr [rbp - 96], 3; jae Lxts_unavail
    sub rsp, 32
    cmp qword ptr [rbp - 96], 1; je Lxts_m
    mov eax, 228
    cmp qword ptr [rbp - 96], 2; jne 1f
    mov eax, 232                    # FreeBSD SYS_clock_gettime
1:  xor edi, edi; mov rsi, rsp; syscall
    mov rax, qword ptr [rsp]; add rsp, 32; jmp Lxe_ret
Lxts_m:
    mov rdi, rsp; xor esi, esi; xor edx, edx; mov eax, 0x2000074; syscall
    mov rax, qword ptr [rsp]; add rsp, 32; jmp Lxe_ret
Lxts_unavail:
    xor eax, eax; jmp Lxe_ret

Lxe_time_sleep_us:
    cmp qword ptr [rbp - 96], 3; jae Lxsu_d
    mov rax, qword ptr [rbp - 56]
    test rax, rax; jle Lxsu_d
    sub rsp, 32
    cmp qword ptr [rbp - 96], 1; je Lxsu_m
    xor edx, edx; mov ecx, 1000000; div rcx
    imul rdx, rdx, 1000
    mov qword ptr [rsp], rax; mov qword ptr [rsp + 8], rdx
    mov rdi, rsp; mov rsi, rsp      # nanosleep writes the remainder over the request
    cmp qword ptr [rbp - 96], 2; je Lxsu_fbsd
Lxsu_retry:
    mov eax, 35; syscall            # Linux nanosleep
    cmp eax, -4; je Lxsu_retry      # -EINTR
    jmp Lxsu_release
Lxsu_fbsd:
    mov eax, 240; syscall           # FreeBSD nanosleep
    jnc Lxsu_release
    cmp eax, 4; je Lxsu_fbsd        # EINTR (CF=1, positive errno)
    jmp Lxsu_release
Lxsu_m:
    # macOS select() rejects tv_sec > 100,000,000 with EINVAL and does not restart on EINTR (#621).
    # Chunk waits to at most 100,000,000s and loop until the remaining microseconds reach zero.
    mov r12, rax                    # remaining_us (> 0)
Lxsu_m_loop:
    mov r10, qword ptr [rbp - 88]   # bss_ptr
    mov r11, qword ptr [rbp - 96]   # os_flag (1 = macOS)
    call Lxe_time_now_ns_leaf
    mov r13, rax                    # t_before_ns
    mov rax, r12
    xor edx, edx
    mov ecx, 1000000
    div rcx                         # rax = sec, rdx = rem_us
    xor r14d, r14d                  # clamped = 0
    cmp rax, 100000000
    jbe Lxsu_m_go
    mov eax, 100000000
    xor edx, edx
    mov r14d, 1                     # clamped = 1
Lxsu_m_go:
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    xor edi, edi; xor esi, esi; xor edx, edx; xor r10d, r10d; mov r8, rsp
    mov eax, 0x200005d; syscall     # Darwin select
    jc Lxsu_m_err
    test r14d, r14d
    jz Lxsu_release                 # unclamped wait finished cleanly
    mov rax, 100000000000000        # 100,000,000s in us
    sub r12, rax
    jg Lxsu_m_loop
    jmp Lxsu_release
Lxsu_m_err:
    cmp eax, 4                      # EINTR (CF=1, positive errno)
    jne Lxsu_release
    mov r10, qword ptr [rbp - 88]   # bss_ptr
    mov r11, qword ptr [rbp - 96]   # os_flag
    call Lxe_time_now_ns_leaf
    sub rax, r13                    # elapsed_ns
    jbe Lxsu_m_loop
    xor edx, edx
    mov ecx, 1000
    div rcx                         # elapsed_us
    sub r12, rax
    jg Lxsu_m_loop
Lxsu_release:
    add rsp, 32
Lxsu_d:
    xor eax, eax; jmp Lxe_ret

# ============================================================================
# PATH: Zero-Copy Leaf basename (18) & ext (20) + Fast SSE2 join (17) & dirname (19)
# ============================================================================
# Zero-frame leaf path.join(rsi=a, rdx=b, r9=alloc_fn, r10=bss_ptr) -> rax (Cached Len + Slot 0!)
Lxe_path_join_leaf:
    push r12; push r13; push r14; push r15; push rbx; push r10
    mov r12, rsi; mov r14, rdx; mov rbx, r9
    # Cached strlen(a) in Slot 4/5
    cmp r12, qword ptr [r10 + 0x80]; jne 1f
    mov r13, qword ptr [r10 + 0x88]; jmp 2f
1:  cmp r12, qword ptr [r10 + 0x90]; jne 11f
    mov r13, qword ptr [r10 + 0x98]; jmp 2f
11: mov rdi, r12; call Lxe_strlen; mov r13, rax
    mov r10, qword ptr [rsp]
    mov qword ptr [r10 + 0x80], r12; mov qword ptr [r10 + 0x88], r13
2:  # Cached strlen(b) in Slot 5/4
    cmp r14, qword ptr [r10 + 0x90]; jne 3f
    mov r15, qword ptr [r10 + 0x98]; jmp 4f
3:  cmp r14, qword ptr [r10 + 0x80]; jne 31f
    mov r15, qword ptr [r10 + 0x88]; jmp 4f
31: mov rdi, r14; call Lxe_strlen; mov r15, rax
    mov r10, qword ptr [rsp]
    mov qword ptr [r10 + 0x90], r14; mov qword ptr [r10 + 0x98], r15
4:  test r15, r15; jz Lxpjl_a
    test r13, r13; jz Lxpjl_b
    cmp byte ptr [r14], '/'; je Lxpjl_b
Lxpjl_tr:
    cmp r13, 1; jbe Lxpjl_sep
    cmp byte ptr [r12 + r13 - 1], '/'; jne Lxpjl_sep
    dec r13; jmp Lxpjl_tr
Lxpjl_sep:
    mov r8d, 1
    cmp r13, 1; jne Lxpjl_al
    cmp byte ptr [r12], '/'; jne Lxpjl_al
    xor r8d, r8d
Lxpjl_al:
    push r8
    lea rdi, [r13 + r15]
    add rdi, r8
    push rdi                        # save total_len
    inc rdi
    call rbx
    pop rcx                         # total_len
    pop r8
    mov r10, qword ptr [rsp]
    mov qword ptr [r10 + 0x40], rax
    mov qword ptr [r10 + 0x48], rcx
    mov rdi, rax; push rax
    mov rsi, r12; mov rcx, r13; call Lxmemcpy
    test r8d, r8d; jz Lxpjl_cb
    mov byte ptr [rdi], '/'; inc rdi
Lxpjl_cb:
    mov rsi, r14; mov rcx, r15; call Lxmemcpy
    mov byte ptr [rdi], 0
    pop rax
    pop r10; pop rbx; pop r15; pop r14; pop r13; pop r12; ret
Lxpjl_a:
    mov rax, r12
    pop r10; pop rbx; pop r15; pop r14; pop r13; pop r12; ret
Lxpjl_b:
    mov rax, r14
    pop r10; pop rbx; pop r15; pop r14; pop r13; pop r12; ret

# Zero-frame leaf path.dirname(rsi=p, r9=alloc_fn, r10=bss_ptr) -> rax (O(1) [0xA0] hit + SSE2 + Slot 2!)
# Follows Node path.posix.dirname semantics: strips trailing slashes, then returns everything
# before the last remaining slash (preserving internal repeated slashes, e.g. "a//b" -> "a/").
Lxe_path_dirname_leaf:
    # O(1) last-slash cache hit (populated by path.basename — ZERO scan!)
    cmp rsi, qword ptr [r10 + 0xA0]
    jne Lxpdl_miss
    mov rcx, qword ptr [r10 + 0xA8]
    test rcx, rcx
    js Lxpdl_dot
    jmp Lxpdl_found
Lxpdl_miss:
    cmp rsi, qword ptr [r10 + 0x40]; jne 1f
    mov rax, qword ptr [r10 + 0x48]; jmp 2f
1:  mov rdi, rsi
    call Lxe_strlen
2:  test rax, rax; jz Lxpdl_dot
    mov rcx, rax
Lxpdl_s:
    cmp rcx, 1; jbe Lxpdl_sc
    cmp byte ptr [rsi + rcx - 1], '/'; jne Lxpdl_sc
    dec rcx; jmp Lxpdl_s
Lxpdl_sc:
    cmp rcx, 16; jb Lxpdl_l
    lea r8, [rip + Lxslash_vec]
    movdqa xmm2, xmmword ptr [r8]
Lxpdl_v:
    sub rcx, 16
    movdqu xmm0, xmmword ptr [rsi + rcx]
    pcmpeqb xmm0, xmm2
    pmovmskb eax, xmm0
    test eax, eax; jnz Lxpdl_vhit
    cmp rcx, 16; jae Lxpdl_v
Lxpdl_l:
    test rcx, rcx; jz Lxpdl_dot
    dec rcx
    cmp byte ptr [rsi + rcx], '/'; jne Lxpdl_l
    jmp Lxpdl_found
Lxpdl_vhit:
    bsr eax, eax
    add rcx, rax
Lxpdl_found:
    test rcx, rcx; jz Lxpdl_root
    push r10; push rsi; push rcx
    lea rdi, [rcx + 1]
    call r9
    pop rcx; pop rsi; pop r10
    mov qword ptr [r10 + 0x60], rax
    mov qword ptr [r10 + 0x68], rcx
    mov rdi, rax; push rax
    call Lxmemcpy
    mov byte ptr [rdi], 0
    pop rax
    ret
Lxpdl_dot:
    lea rax, [rip + Lxstr_dot]
    mov qword ptr [r10 + 0x60], rax; mov qword ptr [r10 + 0x68], 1
    ret
Lxpdl_root:
    lea rax, [rip + Lxstr_slash]
    mov qword ptr [r10 + 0x60], rax; mov qword ptr [r10 + 0x68], 1
    ret

Lxe_path_basename_leaf:
    # rsi = p, r9 = alloc_fn, r10 = bss_ptr (Slot 0 hit + SSE2 + [0xA0] + Slot 1!)
    cmp rsi, qword ptr [r10 + 0x40]; jne 1f
    mov rax, qword ptr [r10 + 0x48]; jmp 2f
1:  mov rdi, rsi
    call Lxe_strlen
2:  test rax, rax; jz Lxpbl_empty
    mov rcx, rax
    cmp byte ptr [rsi + rcx - 1], '/'
    je Lxpbl_tr
    mov rdx, rcx
    cmp rdx, 16; jb Lxpbl_back
    lea r8, [rip + Lxslash_vec]
    movdqa xmm2, xmmword ptr [r8]
Lxpbl_v:
    sub rdx, 16
    movdqu xmm0, xmmword ptr [rsi + rdx]
    pcmpeqb xmm0, xmm2
    pmovmskb eax, xmm0
    test eax, eax; jnz Lxpbl_vhit
    cmp rdx, 16; jae Lxpbl_v
Lxpbl_back:
    test rdx, rdx; jz Lxpbl_all
    dec rdx
    cmp byte ptr [rsi + rdx], '/'
    jne Lxpbl_back
    jmp Lxpbl_hit
Lxpbl_vhit:
    bsr eax, eax
    add rdx, rax
Lxpbl_hit:
    mov qword ptr [r10 + 0xA0], rsi
    mov qword ptr [r10 + 0xA8], rdx
    lea rax, [rsi + rdx + 1]
    sub rcx, rdx; dec rcx
    mov qword ptr [r10 + 0x50], rax
    mov qword ptr [r10 + 0x58], rcx
    ret
Lxpbl_all:
    mov qword ptr [r10 + 0xA0], rsi
    mov qword ptr [r10 + 0xA8], -1
    mov rax, rsi
    mov qword ptr [r10 + 0x50], rax
    mov qword ptr [r10 + 0x58], rcx
    ret
Lxpbl_empty:
    lea rax, [rip + Lxstr_empty]
    mov qword ptr [r10 + 0x50], rax
    mov qword ptr [r10 + 0x58], 0
    ret
Lxpbl_tr:
    cmp rcx, 1; jbe Lxpbl_ts
    cmp byte ptr [rsi + rcx - 1], '/'; jne Lxpbl_ts
    dec rcx; jmp Lxpbl_tr
Lxpbl_ts:
    mov rdx, rcx
Lxpbl_tl:
    test rdx, rdx; jz Lxpbl_tcp
    cmp byte ptr [rsi + rdx - 1], '/'; je Lxpbl_tcp
    dec rdx; jmp Lxpbl_tl
Lxpbl_tcp:
    push r10; push rsi; push rdx; push rcx
    mov rdi, rcx; sub rdi, rdx; inc rdi
    call r9
    pop rcx; pop rdx; pop rsi; pop r10
    mov rdi, rax; push rax
    lea rsi, [rsi + rdx]; sub rcx, rdx
    mov qword ptr [r10 + 0x50], rax
    mov qword ptr [r10 + 0x58], rcx
    cld; rep movsb
    mov byte ptr [rdi], 0
    pop rax
    ret

Lxe_path_ext_leaf:
    cmp rsi, qword ptr [r10 + 0x40]; jne 1f
    mov rax, qword ptr [r10 + 0x48]; jmp 2f
1:  mov rdi, rsi
    call Lxe_strlen
2:  test rax, rax; jz Lxpel_empty
    mov rdx, rax
    mov rcx, rax
Lxpel_back:
    test rcx, rcx; jz Lxpel_empty
    dec rcx
    mov al, byte ptr [rsi + rcx]
    cmp al, '/'; je Lxpel_empty
    cmp al, '.'; jne Lxpel_back
    test rcx, rcx; jz Lxpel_empty
    cmp byte ptr [rsi + rcx - 1], '/'; je Lxpel_empty
    # Basename ".." has no extension (while "..." still returns ".").
    lea rax, [rcx + 1]
    cmp rax, rdx; jne Lxpel_ok
    cmp byte ptr [rsi + rcx - 1], '.'; jne Lxpel_ok
    cmp rcx, 1; je Lxpel_empty
    cmp byte ptr [rsi + rcx - 2], '/'; je Lxpel_empty
Lxpel_ok:
    lea rax, [rsi + rcx]
    sub rdx, rcx
    mov qword ptr [r10 + 0x70], rax
    mov qword ptr [r10 + 0x78], rdx
    ret
Lxpel_empty:
    lea rax, [rip + Lxstr_empty]
    mov qword ptr [r10 + 0x70], rax
    mov qword ptr [r10 + 0x78], 0
    ret

# Fast SSE2/8B/1B copy helper: Lxmemcpy(rdi=dst, rsi=src, rcx=len) -> rdi=dst+len
Lxmemcpy:
    cmp rcx, 16; jb Lxmc_8
    mov rax, rcx; sub rax, 16
    xor edx, edx
Lxmc_16:
    movdqu xmm0, xmmword ptr [rsi + rdx]
    movdqu xmmword ptr [rdi + rdx], xmm0
    add rdx, 16
    cmp rdx, rax; jb Lxmc_16
    movdqu xmm0, xmmword ptr [rsi + rax]
    movdqu xmmword ptr [rdi + rax], xmm0
    add rdi, rcx
    ret
Lxmc_8:
    cmp rcx, 8; jb Lxmc_4
    mov rax, rcx; sub rax, 8
    mov rdx, qword ptr [rsi]; mov qword ptr [rdi], rdx
    mov rdx, qword ptr [rsi + rax]; mov qword ptr [rdi + rax], rdx
    add rdi, rcx
    ret
Lxmc_4:
    cmp rcx, 4; jb Lxmc_1
    mov rax, rcx; sub rax, 4
    mov edx, dword ptr [rsi]; mov dword ptr [rdi], edx
    mov edx, dword ptr [rsi + rax]; mov dword ptr [rdi + rax], edx
    add rdi, rcx
    ret
Lxmc_1:
    cld; rep movsb
    ret

# Legacy uncached path.join / path.dirname (extracted by tools/selfhost_numeric.py;
# kept in an unreferenced section so the full compiler never links it into programs).
_luma_selfhost_path_legacy:
Lxe_path_join:
    mov r12, qword ptr [rbp - 56]; mov rdi, r12; call Lxe_strlen; mov r13, rax
    mov r14, qword ptr [rbp - 64]; mov rdi, r14; call Lxe_strlen; mov r15, rax
    test r15, r15; jz Lxpj_a
    test r13, r13; jz Lxpj_b
    cmp byte ptr [r14], '/'; je Lxpj_b
Lxpj_tr:
    cmp r13, 1; jbe Lxpj_sep
    cmp byte ptr [r12 + r13 - 1], '/'; jne Lxpj_sep
    dec r13; jmp Lxpj_tr
Lxpj_sep:
    mov ebx, 1
    cmp r13, 1; jne Lxpj_al
    cmp byte ptr [r12], '/'; jne Lxpj_al
    xor ebx, ebx
Lxpj_al:
    lea rdi, [r13 + r15]
    add rdi, rbx; inc rdi
    call qword ptr [rbp - 80]
    mov rdi, rax; push rax
    mov rsi, r12; mov rcx, r13; call Lxmemcpy
    test ebx, ebx; jz Lxpj_cb
    mov byte ptr [rdi], '/'; inc rdi
Lxpj_cb:
    mov rsi, r14; mov rcx, r15; call Lxmemcpy
    mov byte ptr [rdi], 0
    pop rax; jmp Lxe_ret
Lxpj_a: mov rax, r12; jmp Lxe_ret
Lxpj_b: mov rax, r14; jmp Lxe_ret

Lxe_path_dirname:
    mov r12, qword ptr [rbp - 56]; mov rdi, r12; call Lxe_strlen; mov r13, rax
    test r13, r13; jz Lxpd_dot
Lxpd_s:
    cmp r13, 1; jbe Lxpd_sc
    cmp byte ptr [r12 + r13 - 1], '/'; jne Lxpd_sc
    dec r13; jmp Lxpd_s
Lxpd_sc:
    mov r14, r13
Lxpd_l:
    test r14, r14; jz Lxpd_dot
    dec r14
    cmp byte ptr [r12 + r14], '/'; jne Lxpd_l
    test r14, r14; jz Lxpd_root
    lea rdi, [r14 + 1]; call qword ptr [rbp - 80]
    mov rdi, rax; push rax
    mov rsi, r12; mov rcx, r14; call Lxmemcpy
    mov byte ptr [rdi], 0
    pop rax; jmp Lxe_ret
Lxpd_dot:
    lea rax, [rip + Lxstr_dot]; jmp Lxe_ret
Lxpd_root:
    lea rax, [rip + Lxstr_slash]; jmp Lxe_ret

# ============================================================================
# OS: op 21 os.cpuCount() -> i64
# ============================================================================
Lxe_os_cpucount:
    cmp qword ptr [rbp - 96], 3; jae Lxcpu_unavail
    sub rsp, 144
    cmp qword ptr [rbp - 96], 0; jne Lxcpu_m
    xor edi, edi; mov esi, 128; mov rdx, rsp
    mov eax, 204
    syscall
    test rax, rax; jle Lxcpu_fb
    mov rcx, rax; xor r8d, r8d; xor r9d, r9d
Lxcpu_cnt:
    cmp r9, rcx; jae Lxcpu_ld
    movzx eax, byte ptr [rsp + r9]
Lxcpu_bc:
    test eax, eax; jz Lxcpu_nx
    mov edx, eax; dec edx; and eax, edx; inc r8; jmp Lxcpu_bc
Lxcpu_nx:
    inc r9; jmp Lxcpu_cnt
Lxcpu_ld:
    add rsp, 144; mov rax, r8; cmp rax, 1; jge Lxe_ret; mov eax, 1; jmp Lxe_ret
Lxcpu_m:
    mov dword ptr [rsp], 6
    mov dword ptr [rsp + 4], 3
    mov dword ptr [rsp + 8], 0
    mov qword ptr [rsp + 16], 4
    mov rdi, rsp; mov esi, 2; lea rdx, [rsp + 8]; lea r10, [rsp + 16]
    xor r8d, r8d; xor r9d, r9d
    mov eax, 0x20000ca
    cmp qword ptr [rbp - 96], 2; jne 1f
    mov eax, 202                    # FreeBSD SYS___sysctl
1:  syscall
    mov eax, dword ptr [rsp + 8]
    add rsp, 144; cmp rax, 1; jge Lxe_ret; mov eax, 1; jmp Lxe_ret
Lxcpu_fb:
    add rsp, 144
Lxcpu_unavail:
    mov eax, 1; jmp Lxe_ret

# ============================================================================
# READ-ONLY SIMD TABLES (16-byte aligned, PIC inside .text, 0 relocations!)
# ============================================================================
.p2align 4
Lxsha_iv:
    .long 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    .long 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
.p2align 4
Lxsha_k:
    .long 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5
    .long 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174
    .long 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da
    .long 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967
    .long 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85
    .long 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070
    .long 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3
    .long 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
.p2align 4
Lxb64d_avx2_perm:
    .long 0, 1, 2, 4, 5, 6, 3, 7
.p2align 4
Lxbswap32_mask:
    .byte 3,2,1,0, 7,6,5,4, 11,10,9,8, 15,14,13,12
.p2align 4
Lxmask_0f:
    .fill 16, 1, 0x0f
.p2align 4
Lxpad_36:
    .fill 16, 1, 0x36
.p2align 4
Lxpad_5c:
    .fill 16, 1, 0x5c
.p2align 4
Lxslash_vec:
    .fill 16, 1, 0x2f
.p2align 4
Lxb64e_shuf:
    .byte 1,0,2,1, 4,3,5,4, 7,6,8,7, 10,9,11,10
    .long 0x0fc0fc00, 0x0fc0fc00, 0x0fc0fc00, 0x0fc0fc00
    .long 0x04000040, 0x04000040, 0x04000040, 0x04000040
    .long 0x003f03f0, 0x003f03f0, 0x003f03f0, 0x003f03f0
    .long 0x01000010, 0x01000010, 0x01000010, 0x01000010
    .fill 16, 1, 51
    .fill 16, 1, 26
    .fill 16, 1, 13
    .byte 71, 252,252,252,252,252,252,252,252,252,252, 237, 240, 65, 0, 0
.p2align 4
Lxb64d_simd_tbl:
    .byte 0x15,0x11,0x11,0x11,0x11,0x11,0x11,0x11,0x11,0x11,0x13,0x1A,0x1B,0x1B,0x1B,0x1A
    .byte 0x10,0x10,0x01,0x02,0x04,0x08,0x04,0x08,0x10,0x10,0x10,0x10,0x10,0x10,0x10,0x10
    .byte 0, 16, 19, 4, 191, 191, 185, 185, 0, 0, 0, 0, 0, 0, 0, 0
    .fill 16, 1, 0x0f
    .fill 16, 1, 0x2f
    .long 0x01400140, 0x01400140, 0x01400140, 0x01400140
    .long 0x00011000, 0x00011000, 0x00011000, 0x00011000
    .byte 2,1,0, 6,5,4, 10,9,8, 14,13,12, 255,255,255,255
.p2align 4
Lxhexd_simd_tbl:
    .fill 16, 1, 48
    .fill 16, 1, 0x20
    .fill 16, 1, 97
    .fill 16, 1, 0x80
    .fill 16, 1, 0x8a
    .fill 16, 1, 0x86
    .fill 16, 1, 0x0f
    .fill 16, 1, 9
    .long 0x01100110, 0x01100110, 0x01100110, 0x01100110
Lxhex_lut:
    .ascii "0123456789abcdef"
Lxstr_empty:
    .byte 0
Lxstr_dot:
    .byte '.', 0
Lxstr_slash:
    .byte '/', 0
Lxb64_enc_lut:
    .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
Lxb64_dec_lut:
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255, 62,255,255,255, 63
    .byte  52, 53, 54, 55, 56, 57, 58, 59, 60, 61,255,255,255,255,255,255
    .byte 255,  0,  1,  2,  3,  4,  5,  6,  7,  8,  9, 10, 11, 12, 13, 14
    .byte  15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25,255,255,255,255,255
    .byte 255, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40
    .byte  41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,255,255,255,255,255
    .fill 128, 1, 255

# ============================================================================
# Ops 28..30: base64UrlDecode / base32Decode / urlDecode  (optional str?)
# out_opt = [rbp-72]: {hasVal, ptr}; alloc = [rbp-80]; a1 = [rbp-56]
# ============================================================================
Lxe_b64u_dec:
    sub rsp, 64
    mov r12, qword ptr [rbp - 56]
    xor eax, eax
    test r12, r12
    jz 1f
2:  cmp byte ptr [r12 + rax], 0
    je 1f
    inc rax
    jmp 2b
1:  mov r13, rax
    xor ecx, ecx
3:  test r13, r13
    jz 4f
    cmp byte ptr [r12 + r13 - 1], '='
    jne 4f
    dec r13
    inc ecx
    jmp 3b
4:  cmp ecx, 2
    ja .Lb64u_null
    test ecx, ecx
    jz 5f
    test rax, 3
    jnz .Lb64u_null
5:  mov rcx, r13
    and ecx, 3
    cmp ecx, 1
    je .Lb64u_null
    lea rdi, [rax + 1]
    call qword ptr [rbp - 80]
    test rax, rax
    jz .Lb64u_null
    mov r14, rax
    xor r8d, r8d
    xor r9d, r9d
    xor r10d, r10d
    xor r11d, r11d
.Lb64u_loop:
    cmp r8, r13
    jae .Lb64u_end
    movzx eax, byte ptr [r12 + r8]
    cmp eax, 'A'; jb .Lb64u_l1
    cmp eax, 'Z'; ja .Lb64u_l1
    sub eax, 'A'
    jmp .Lb64u_have
.Lb64u_l1:
    cmp eax, 'a'; jb .Lb64u_l2
    cmp eax, 'z'; ja .Lb64u_l2
    sub eax, 'a'
    add eax, 26
    jmp .Lb64u_have
.Lb64u_l2:
    cmp eax, '0'; jb .Lb64u_l3
    cmp eax, '9'; ja .Lb64u_l3
    sub eax, '0'
    add eax, 52
    jmp .Lb64u_have
.Lb64u_l3:
    cmp eax, '-'; je .Lb64u_62
    cmp eax, '+'; je .Lb64u_62
    cmp eax, '_'; je .Lb64u_63
    cmp eax, '/'; je .Lb64u_63
    jmp .Lb64u_bad
.Lb64u_62:
    mov eax, 62
    jmp .Lb64u_have
.Lb64u_63:
    mov eax, 63
.Lb64u_have:
    shl r10d, 6
    or r10d, eax
    add r11d, 6
    cmp r11d, 8
    jb .Lb64u_next
    sub r11d, 8
    mov eax, r10d
    mov ecx, r11d
    shr eax, cl
    mov byte ptr [r14 + r9], al
    inc r9
.Lb64u_next:
    inc r8
    jmp .Lb64u_loop
.Lb64u_end:
    test r11d, r11d
    jz .Lb64u_ok
    mov eax, 1
    mov ecx, r11d
    shl eax, cl
    dec eax
    test r10d, eax
    jnz .Lb64u_bad
.Lb64u_ok:
    mov byte ptr [r14 + r9], 0
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], r14
    add rsp, 64
    jmp Lxe_ret
.Lb64u_bad:
.Lb64u_null:
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 0
    mov qword ptr [rax + 8], 0
    add rsp, 64
    jmp Lxe_ret

Lxe_b32_dec:
    sub rsp, 64
    mov r12, qword ptr [rbp - 56]
    xor eax, eax
    test r12, r12
    jz 1f
2:  cmp byte ptr [r12 + rax], 0
    je 1f
    inc rax
    jmp 2b
1:  mov r15, rax                      # n
    mov r13, rax                      # n2
    xor ecx, ecx                      # pad
3:  test r13, r13
    jz 4f
    cmp byte ptr [r12 + r13 - 1], '='
    jne 4f
    dec r13
    inc ecx
    jmp 3b
4:  cmp ecx, 6
    ja .Lb32d_null
    test ecx, ecx
    jz 5f
    test r15, 7
    jnz .Lb32d_null
5:  mov rcx, r13
    and ecx, 7
    cmp ecx, 1
    je .Lb32d_null
    cmp ecx, 3
    je .Lb32d_null
    cmp ecx, 6
    je .Lb32d_null
    lea rdi, [r15 + 1]
    call qword ptr [rbp - 80]
    test rax, rax
    jz .Lb32d_null
    mov r14, rax
    xor r8d, r8d
    xor r9d, r9d
    xor r10d, r10d
    xor r11d, r11d
.Lb32d_loop:
    cmp r8, r13
    jae .Lb32d_end
    movzx eax, byte ptr [r12 + r8]
    cmp eax, 'A'; jb .Lb32d_l1
    cmp eax, 'Z'; ja .Lb32d_l1
    sub eax, 'A'
    jmp .Lb32d_have
.Lb32d_l1:
    cmp eax, '2'; jb .Lb32d_bad
    cmp eax, '7'; ja .Lb32d_bad
    sub eax, '2'
    add eax, 26
.Lb32d_have:
    shl r10d, 5
    or r10d, eax
    add r11d, 5
    cmp r11d, 8
    jb .Lb32d_next
    sub r11d, 8
    mov eax, r10d
    mov ecx, r11d
    shr eax, cl
    mov byte ptr [r14 + r9], al
    inc r9
.Lb32d_next:
    inc r8
    jmp .Lb32d_loop
.Lb32d_end:
    test r11d, r11d
    jz .Lb32d_ok
    mov eax, 1
    mov ecx, r11d
    shl eax, cl
    dec eax
    test r10d, eax
    jnz .Lb32d_bad
.Lb32d_ok:
    mov byte ptr [r14 + r9], 0
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], r14
    add rsp, 64
    jmp Lxe_ret
.Lb32d_bad:
.Lb32d_null:
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 0
    mov qword ptr [rax + 8], 0
    add rsp, 64
    jmp Lxe_ret

Lxe_url_dec:
    sub rsp, 64
    mov r12, qword ptr [rbp - 56]
    xor eax, eax
    test r12, r12
    jz 1f
2:  cmp byte ptr [r12 + rax], 0
    je 1f
    inc rax
    jmp 2b
1:  mov r13, rax                      # n
    lea rdi, [rax + 1]
    call qword ptr [rbp - 80]
    test rax, rax
    jz .Lurld_null
    mov r14, rax                      # out
    xor r8d, r8d                      # src index
    xor r9d, r9d                      # out index
.Lurld_loop:
    cmp r8, r13
    jae .Lurld_done
    movzx eax, byte ptr [r12 + r8]
    cmp eax, '%'
    je .Lurld_pct
    mov byte ptr [r14 + r9], al
    inc r8
    inc r9
    jmp .Lurld_loop
.Lurld_pct:
    lea rcx, [r8 + 2]
    cmp rcx, r13
    jae .Lurld_bad
    movzx eax, byte ptr [r12 + r8 + 1]
    # hex value -> edx
    cmp eax, '0'; jb .Lurld_h1u
    cmp eax, '9'; ja .Lurld_h1u
    sub eax, '0'; jmp .Lurld_h1ok
.Lurld_h1u:
    or eax, 0x20
    cmp eax, 'a'; jb .Lurld_bad
    cmp eax, 'f'; ja .Lurld_bad
    sub eax, 'a'; add eax, 10
.Lurld_h1ok:
    shl eax, 4
    mov edx, eax
    movzx eax, byte ptr [r12 + r8 + 2]
    cmp eax, '0'; jb .Lurld_h2u
    cmp eax, '9'; ja .Lurld_h2u
    sub eax, '0'; jmp .Lurld_h2ok
.Lurld_h2u:
    or eax, 0x20
    cmp eax, 'a'; jb .Lurld_bad
    cmp eax, 'f'; ja .Lurld_bad
    sub eax, 'a'; add eax, 10
.Lurld_h2ok:
    or edx, eax
    mov byte ptr [r14 + r9], dl
    inc r9
    add r8, 3
    jmp .Lurld_loop
.Lurld_done:
    mov byte ptr [r14 + r9], 0
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], r14
    add rsp, 64
    jmp Lxe_ret
.Lurld_bad:
.Lurld_null:
    mov rax, qword ptr [rbp - 72]
    mov qword ptr [rax], 0
    mov qword ptr [rax + 8], 0
    add rsp, 64
    jmp Lxe_ret

Lxhex_dec_lut:
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte   0,  1,  2,  3,  4,  5,  6,  7,  8,  9,255,255,255,255,255,255
    .byte 255, 10, 11, 12, 13, 14, 15,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .byte 255, 10, 11, 12, 13, 14, 15,255,255,255,255,255,255,255,255,255
    .byte 255,255,255,255,255,255,255,255,255,255,255,255,255,255,255,255
    .fill 128, 1, 255
.purgem XSHA_SCHED
.purgem XSHA_ROUND
.purgem XSHA256_NI_R4
.purgem XMD5_F
.purgem XMD5_G
.purgem XMD5_H
.purgem XMD5_I
.purgem XMD5_I_LAST
.purgem XHEX16
.globl _luma_x64_stdlib_ext_end
_luma_x64_stdlib_ext_end:
