# compiler/common/str.s - String & Memory Primitives (Pure x86_64 ASM)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.section .text

# cstr_len(rdi=s) -> rax
.global cstr_len
cstr_len:
    xor eax, eax
.Lcl_loop:
    cmp byte ptr [rdi + rax], 0
    je .Lcl_done
    inc rax
    jmp .Lcl_loop
.Lcl_done:
    ret

# cstr_eq(rdi=a, rsi=b) -> rax (1 if equal, 0 otherwise)
.global cstr_eq
cstr_eq:
.Lce_loop:
    mov al, byte ptr [rdi]
    mov cl, byte ptr [rsi]
    cmp al, cl
    jne .Lce_no
    test al, al
    jz .Lce_yes
    inc rdi
    inc rsi
    jmp .Lce_loop
.Lce_yes:
    mov eax, 1
    ret
.Lce_no:
    xor eax, eax
    ret

# slice_eq(rdi=p1, rsi=len1, rdx=p2, rcx=len2) -> rax (1 if equal, 0 otherwise)
.global slice_eq
slice_eq:
    cmp rsi, rcx
    jne .Lse_no
    xor r8d, r8d
.Lse_loop:
    cmp r8, rsi
    jae .Lse_yes
    mov al, byte ptr [rdi + r8]
    cmp al, byte ptr [rdx + r8]
    jne .Lse_no
    inc r8
    jmp .Lse_loop
.Lse_yes:
    mov eax, 1
    ret
.Lse_no:
    xor eax, eax
    ret

# slice_eq_cstr(rdi=ptr, rsi=len, rdx=cstr) -> rax (1 if equal, 0 otherwise)
.global slice_eq_cstr
slice_eq_cstr:
    xor r8d, r8d
.Lsec_loop:
    cmp r8, rsi
    jae .Lsec_end
    mov al, byte ptr [rdx + r8]
    test al, al
    jz .Lsec_no
    cmp al, byte ptr [rdi + r8]
    jne .Lsec_no
    inc r8
    jmp .Lsec_loop
.Lsec_end:
    cmp byte ptr [rdx + r8], 0
    jne .Lsec_no
    mov eax, 1
    ret
.Lsec_no:
    xor eax, eax
    ret

# mem_copy(rdi=dst, rsi=src, rdx=len) -> rax (dst)
.global mem_copy
mem_copy:
    mov rax, rdi
    mov rcx, rdx
    cld
    rep movsb
    ret

# mem_zero(rdi=dst, rsi=len)
.global mem_zero
mem_zero:
    xor eax, eax
    mov rcx, rsi
    cld
    rep stosb
    ret

# cstr_concat(rdi=dst, rsi=a, rdx=b) -> dst filled with a+b+NUL
.global cstr_concat
cstr_concat:
    mov r8, rdi
.Lcc_a:
    mov al, byte ptr [rsi]
    test al, al
    jz .Lcc_b
    mov byte ptr [r8], al
    inc rsi
    inc r8
    jmp .Lcc_a
.Lcc_b:
    mov al, byte ptr [rdx]
    mov byte ptr [r8], al
    test al, al
    jz .Lcc_done
    inc rdx
    inc r8
    jmp .Lcc_b
.Lcc_done:
    ret

# cstr_ends_with(rdi=s, rsi=suffix) -> rax (1 if true, 0 if false)
.global cstr_ends_with
cstr_ends_with:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    call cstr_len
    mov r8, rax             # len(s)
    mov rdi, r12
    call cstr_len
    mov r9, rax             # len(suffix)
    cmp r8, r9
    jb .Lcew_no
    sub r8, r9
    lea rdi, [rbx + r8]
    mov rsi, r12
    call cstr_eq
    jmp .Lcew_ret
.Lcew_no:
    xor eax, eax
.Lcew_ret:
    pop r12
    pop rbx
    ret

# version_check_min(rdi=slice_ptr, rsi=slice_len) -> eax (0 if current >= req, -1 if too old)
# Accepts "MAJOR.MINOR.PATCH", "MAJOR.MINOR", optional leading ">=" or "v".
.global version_check_min
version_check_min:
    push rbx
    push r12
    push r13
    push r14

    mov r12, rdi
    mov r13, rsi
    xor ecx, ecx            # index

    # Skip optional ">=" or "v"
    cmp rcx, r13; jae .Lvcm_ok
    movzx eax, byte ptr [r12 + rcx]
    cmp al, '>'; jne .Lvcm_chk_v
    inc rcx
    cmp rcx, r13; jae .Lvcm_ok
    cmp byte ptr [r12 + rcx], '='; jne .Lvcm_parse
    inc rcx
    jmp .Lvcm_parse
.Lvcm_chk_v:
    cmp al, 'v'; jne .Lvcm_parse
    inc rcx

.Lvcm_parse:
    # Parse major (r8), minor (r9), patch (r10)
    xor r8d, r8d
    xor r9d, r9d
    xor r10d, r10d

.Lvcm_maj:
    cmp rcx, r13; jae .Lvcm_cmp
    movzx eax, byte ptr [r12 + rcx]
    cmp al, '.'; je .Lvcm_min_s
    cmp al, '0'; jb .Lvcm_cmp
    cmp al, '9'; ja .Lvcm_cmp
    imul r8, r8, 10
    sub eax, '0'
    add r8, rax
    inc rcx
    jmp .Lvcm_maj

.Lvcm_min_s:
    inc rcx
.Lvcm_min:
    cmp rcx, r13; jae .Lvcm_cmp
    movzx eax, byte ptr [r12 + rcx]
    cmp al, '.'; je .Lvcm_pat_s
    cmp al, '0'; jb .Lvcm_cmp
    cmp al, '9'; ja .Lvcm_cmp
    imul r9, r9, 10
    sub eax, '0'
    add r9, rax
    inc rcx
    jmp .Lvcm_min

.Lvcm_pat_s:
    inc rcx
.Lvcm_pat:
    cmp rcx, r13; jae .Lvcm_cmp
    movzx eax, byte ptr [r12 + rcx]
    cmp al, '0'; jb .Lvcm_cmp
    cmp al, '9'; ja .Lvcm_cmp
    imul r10, r10, 10
    sub eax, '0'
    add r10, rax
    inc rcx
    jmp .Lvcm_pat

.Lvcm_cmp:
    cmp r8, LUMA_VER_MAJOR
    ja .Lvcm_too_old
    jb .Lvcm_ok
    cmp r9, LUMA_VER_MINOR
    ja .Lvcm_too_old
    jb .Lvcm_ok
    cmp r10, LUMA_VER_PATCH
    ja .Lvcm_too_old
.Lvcm_ok:
    xor eax, eax
    jmp .Lvcm_ret
.Lvcm_too_old:
    mov eax, -1
.Lvcm_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
