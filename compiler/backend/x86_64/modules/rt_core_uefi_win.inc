# compiler/backend/x86_64/modules/rt_core_uefi_win.inc — Runtime: print/trap, UEFI & Win console
# Position-Independent Runtime Helper Templates
.Lrt_exit0_start:
    xor edi, edi
.Lrt_exit0_sys:
    mov eax, 231
    syscall
.Lrt_exit0_end:

.Lrt_exit_rax_start:
    mov rdi, rax
.Lrt_exit_rax_sys:
    mov eax, 231
    syscall
.Lrt_exit_rax_end:

.Lrt_print_cstr_start:
    mov rsi, rdi
    xor edx, edx
1:
    cmp byte ptr [rsi + rdx], 0
    je 2f
    inc rdx
    jmp 1b
2:
.Lrt_print_cstr_sys:
    mov eax, 1
    mov edi, 1
    syscall
    ret
.Lrt_print_cstr_end:

.Lrt_print_nl_start:
    push 10
    mov rsi, rsp
.Lrt_print_nl_sys:
    mov eax, 1
    mov edi, 1
    mov edx, 1
    syscall
    pop rax
    ret
.Lrt_print_nl_end:

.Lrt_print_i64_start:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov rax, rdi
    lea rcx, [rbp - 1]
    test esi, esi
    jz 0f
    mov byte ptr [rcx], 10
    dec rcx
0:
    xor r8d, r8d
    test rax, rax
    jns 1f
    mov r8d, 1
    neg rax
1:
    test rax, rax
    jnz 2f
    mov byte ptr [rcx], '0'
    dec rcx
    jmp 3f
2:
    xor edx, edx
    mov r9, 10
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 2b
3:
    test r8d, r8d
    jz 4f
    mov byte ptr [rcx], '-'
    dec rcx
4:
    inc rcx
    lea rdx, [rbp]
    sub rdx, rcx
    mov rsi, rcx
.Lrt_print_i64_sys:
    mov eax, 1
    mov edi, 1
    syscall
    leave
    ret
.Lrt_print_i64_end:

.Lrt_print_bool_start:
    lea rsi, [rip + 1f]
    mov edx, 4
    test rdi, rdi
    jnz 2f
    lea rsi, [rip + 3f]
    mov edx, 5
2:
.Lrt_print_bool_sys:
    mov eax, 1
    mov edi, 1
    syscall
    ret
1:  .ascii "true"
3:  .ascii "false"
.Lrt_print_bool_end:

.Lrt_print_u64_start:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov rax, rdi
    lea rcx, [rbp - 1]
    test esi, esi
    jz 0f
    mov byte ptr [rcx], 10
    dec rcx
0:
    mov r9d, 10
1:
    xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 1b
    inc rcx
    lea rdx, [rbp]
    sub rdx, rcx
    mov rsi, rcx
.Lrt_print_u64_sys:
    mov eax, 1
    mov edi, 1
    syscall
    leave
    ret
.Lrt_print_u64_end:

# __rt_print_f64(rdi = IEEE-754 f64 bits): formats decimal/scientific float to stdout
.Lrt_print_f64_start:
    push rbp
    mov rbp, rsp
    sub rsp, 80
    push rbx
    push r12
    push r13
    push r14
    lea r12, [rbp - 64]
    mov rax, rdi
    mov rcx, rax
    shr rcx, 52
    and ecx, 0x7FF
    cmp ecx, 0x7FF
    jne .Lpf_finite
    mov rdx, rax
    shl rdx, 12
    test rdx, rdx
    jz .Lpf_inf
    mov dword ptr [r12], 0x004E614E
    add r12, 3
    jmp .Lpf_write
.Lpf_inf:
    test rax, rax
    jns 1f
    mov byte ptr [r12], '-'
    inc r12
1:  mov dword ptr [r12], 0x69666E49
    mov dword ptr [r12 + 4], 0x7974696E
    add r12, 8
    jmp .Lpf_write
.Lpf_finite:
    mov rcx, rax
    shl rcx, 1
    jz .Lpf_zero
    test rax, rax
    jns 2f
    mov byte ptr [r12], '-'
    inc r12
    btr rax, 63
2:  movq xmm0, rax
    xor r13d, r13d
    xor r14d, r14d
    mov rax, 0x430C6BF526340000
    movq xmm1, rax
    ucomisd xmm0, xmm1
    jae .Lpf_sci
    mov rax, 0x3F1A36E2EB1C432D
    movq xmm1, rax
    ucomisd xmm0, xmm1
    jae .Lpf_fixed
.Lpf_sci:
    mov r14d, 1
    mov rax, 0x4024000000000000
    movq xmm1, rax
    mov rax, 0x3FF0000000000000
    movq xmm2, rax
    mov rax, 0x4202A05F20000000
    movq xmm3, rax
    mov rax, 0x3DDB7CDFD9D7BDBB
    movq xmm4, rax
.Lpf_sd10:
    ucomisd xmm0, xmm3
    jb .Lpf_sd1
    divsd xmm0, xmm3
    add r13d, 10
    jmp .Lpf_sd10
.Lpf_sd1:
    ucomisd xmm0, xmm1
    jb .Lpf_su10
    divsd xmm0, xmm1
    inc r13d
    jmp .Lpf_sd1
.Lpf_su10:
    ucomisd xmm0, xmm4
    jae .Lpf_su1
    mulsd xmm0, xmm3
    sub r13d, 10
    jmp .Lpf_su10
.Lpf_su1:
    ucomisd xmm0, xmm2
    jae .Lpf_fixed
    mulsd xmm0, xmm1
    dec r13d
    jmp .Lpf_su1
.Lpf_fixed:
    cvttsd2si rbx, xmm0
    cvtsi2sd xmm1, rbx
    subsd xmm0, xmm1
    mov rax, 0x412E848000000000
    movq xmm1, rax
    mulsd xmm0, xmm1
    mov rax, 0x3FE0000000000000
    movq xmm1, rax
    addsd xmm0, xmm1
    cvttsd2si rax, xmm0
    cmp rax, 1000000
    jb 3f
    sub rax, 1000000
    inc rbx
    test r14d, r14d
    jz 3f
    cmp rbx, 10
    jb 3f
    mov ebx, 1
    xor eax, eax
    inc r13d
3:  push rax
    mov rax, rbx
    lea rcx, [rbp - 65]
    mov r9d, 10
4:  xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 4b
    inc rcx
5:  lea rdx, [rbp - 64]
    cmp rcx, rdx
    jae 6f
    mov al, byte ptr [rcx]
    mov byte ptr [r12], al
    inc rcx
    inc r12
    jmp 5b
6:  pop rax
    test rax, rax
    jz .Lpf_after_frac
    mov byte ptr [r12], '.'
    inc r12
    lea rcx, [r12 + 5]
    mov r8d, 6
    mov r9d, 10
7:  xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    dec r8d
    jnz 7b
    add r12, 6
8:  cmp byte ptr [r12 - 1], '0'
    jne .Lpf_after_frac
    dec r12
    jmp 8b
.Lpf_after_frac:
    test r14d, r14d
    jz .Lpf_write
    mov byte ptr [r12], 'e'
    inc r12
    mov byte ptr [r12], '+'
    test r13d, r13d
    jns 9f
    mov byte ptr [r12], '-'
    neg r13d
9:  inc r12
    mov eax, r13d
    cmp eax, 10
    jae 10f
    mov byte ptr [r12], '0'
    inc r12
10: lea rcx, [rbp - 65]
    mov r9d, 10
11: xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 11b
    inc rcx
12: lea rdx, [rbp - 64]
    cmp rcx, rdx
    jae .Lpf_write
    mov al, byte ptr [rcx]
    mov byte ptr [r12], al
    inc rcx
    inc r12
    jmp 12b
.Lpf_zero:
    mov byte ptr [r12], '0'
    inc r12
.Lpf_write:
    lea rsi, [rbp - 64]
    mov rdx, r12
    sub rdx, rsi
.Lrt_print_f64_sys:
    mov eax, 1
    mov edi, 1
    syscall
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
.Lrt_print_f64_end:

# __rt_trap(edi = packed trap code, rdx = index, rcx = length, r8 = function name)
# Prints "error: <what> at <file>:<line>:<col>" to stderr and exits all threads with code 101.
# With TRAP_REL_FLAG (--release): "error: <what> in function '<name>' (defined at <file>:<line>)".
.Lrt_trap_start:
    and rsp, -16
    sub rsp, 0x1100                 # the message is built here and written at once
    mov r12d, edi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov rdi, rsp
    lea rsi, [rip + .Ltr_s_err]
    call .Ltr_cat                   # rsi now points at the first kind name
    mov ecx, r12d
    shr ecx, TRAP_KIND_SHIFT
    jz 2f
1:  lodsb
    test al, al
    jnz 1b
    loop 1b
2:  call .Ltr_cat
    mov eax, r12d
    shr eax, TRAP_KIND_SHIFT
    cmp eax, TRAP_INDEX - 1
    jne 3f
    lea rsi, [rip + .Ltr_s_ix1]
    call .Ltr_cat
    mov rax, r14
    call .Ltr_num
    call .Ltr_cat
    mov rax, r15
    call .Ltr_num
    call .Ltr_cat
3:  lea rsi, [rip + .Ltr_s_at]
    test r12d, TRAP_REL_FLAG
    jz 4f
    lea rsi, [rip + .Ltr_s_fn]
    call .Ltr_cat
    mov rsi, rbx
    call .Ltr_cat
    lea rsi, [rip + .Ltr_s_def]
4:  call .Ltr_cat
.Ltr_path:
    lea rsi, [rip + .Ltr_path]      # patched to the source path string in rodata
    call .Ltr_cat
    mov al, ':'
    stosb
    mov eax, r12d
    shr eax, 12
    and eax, TRAP_LINE_MAX
    call .Ltr_num
    mov al, ')'
    test r12d, TRAP_REL_FLAG
    jnz 5f
    mov al, ':'
    stosb
    mov eax, r12d
    and eax, 4095
    call .Ltr_num
    jmp 6f
5:  stosb
6:  mov al, 10
    stosb
    mov rdx, rdi
    mov rsi, rsp
    sub rdx, rsi
    mov edi, 2
.Lrt_trap_sys_w:
    mov eax, 1
    syscall
    mov edi, 101
.Lrt_trap_sys_e:
    mov eax, 231                    # exit_group: stop every thread
    syscall
.Ltr_cat:                           # append the string at rsi; rsi ends past its NUL
    lodsb
    test al, al
    jz 9f
    stosb
    jmp .Ltr_cat
.Ltr_num:                           # append rax as a signed decimal number
    test rax, rax
    jns 7f
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax
7:  xor ecx, ecx
    mov r8d, 10
8:  xor edx, edx
    div r8
    push rdx
    inc ecx
    test rax, rax
    jnz 8b
1:  pop rax
    add al, '0'
    stosb
    loop 1b
9:  ret
.Ltr_s_err:   .asciz "error: "
              .asciz "integer overflow"
              .asciz "index out of bounds"
              .asciz "division by zero"
              .asciz "shift amount out of range"
.Ltr_s_ix1:   .asciz " (index "
              .asciz ", length "
              .asciz ")"
.Ltr_s_at:    .asciz " at "
.Ltr_s_fn:    .asciz " in function '"
.Ltr_s_def:   .asciz "' (defined at "
.Lrt_trap_end:

# Position-independent hosted panic helper: rdi = msg cstr -> stderr + exit 101
.Lrt_panic_start:
    sub rsp, 520
    mov r10, rdi
    mov rdi, rsp
    lea rsi, [rip + .Lrp_pfx]
1:  lodsb
    test al, al
    jz 2f
    stosb
    jmp 1b
2:  mov rsi, r10
    lea r9, [rsp + 500]
3:  lodsb
    test al, al
    jz 4f
    cmp rdi, r9
    jae 4f
    stosb
    jmp 3b
4:  mov byte ptr [rdi], 10
    inc rdi
    mov rdx, rdi
    sub rdx, rsp
    mov rsi, rsp
    mov edi, 2
.Lrt_panic_sys_w:
    mov eax, 1
    syscall
    mov edi, 101
.Lrt_panic_sys_e:
    mov eax, 231                    # exit_group: stop every thread
    syscall
.Lrp_pfx: .asciz "error: panic: "
.Lrt_panic_end:

.macro UEFI_X64_RESTORE_REGS
    movups xmm6,  xmmword ptr [rsp + 0]
    movups xmm7,  xmmword ptr [rsp + 16]
    movups xmm8,  xmmword ptr [rsp + 32]
    movups xmm9,  xmmword ptr [rsp + 48]
    movups xmm10, xmmword ptr [rsp + 64]
    movups xmm11, xmmword ptr [rsp + 80]
    movups xmm12, xmmword ptr [rsp + 96]
    movups xmm13, xmmword ptr [rsp + 112]
    movups xmm14, xmmword ptr [rsp + 128]
    movups xmm15, xmmword ptr [rsp + 144]
    add rsp, 168
    pop r15
    pop r14
    pop r13
    pop r12
    pop rsi
    pop rdi
    pop rbp
    pop rbx
    ret
.endm

.macro UEFI_X64_ABORT_EXIT data_lbl
    lea r9, [rip + \data_lbl]
\data_lbl:
    cmp qword ptr [r9 + UEFI_DATA_EXITED], 0
    jne 90f
    mov rsp, qword ptr [r9 + UEFI_DATA_RSP]
    mov rax, 0x8000000000000015             # EFI_ABORTED
    UEFI_X64_RESTORE_REGS
90: and rsp, -16
    sub rsp, 32
    mov rax, qword ptr [r9 + UEFI_DATA_SYSTAB]
    test rax, rax
    jz 91f
    mov rax, qword ptr [rax + 0x58]         # RuntimeServices
    test rax, rax
    jz 91f
    mov ecx, 2                              # EfiResetShutdown
    mov rdx, 0x8000000000000015             # EFI_ABORTED
    xor r8d, r8d
    xor r9d, r9d
    call qword ptr [rax + 0x68]             # ResetSystem
91: cli
    hlt
    jmp 91b
.endm

.Lrt_uefi_panic_start:
    sub rsp, 520
    mov r10, rdi
    mov rdi, rsp
    lea rsi, [rip + .Lupn_pfx]
1:  lodsb
    test al, al
    jz 2f
    stosb
    jmp 1b
2:  mov rsi, r10
    lea r9, [rsp + 500]
3:  lodsb
    test al, al
    jz 4f
    cmp rdi, r9
    jae 4f
    stosb
    jmp 3b
4:  mov byte ptr [rdi], 10
    inc rdi
    mov rdx, rdi
    mov rsi, rsp
    sub rdx, rsi
    .byte 0xE8; .long 0
.Lupn_p_write:
    UEFI_X64_ABORT_EXIT .Lupn_p_data
.Lupn_pfx: .asciz "error: panic: "
.Lrt_uefi_panic_end:

# Position-Independent UEFI x86_64 Runtime Helper Templates (MS x64 ABI -> Luma SysV)
.Lrt_uefi_entry_start:
    push rbx
    push rbp
    push rdi
    push rsi
    push r12
    push r13
    push r14
    push r15
    sub rsp, 168                    # 8 pushes + 168B (10*16B xmm6..15 + 8B pad) -> rsp % 16 == 0
    movups xmmword ptr [rsp + 0],   xmm6
    movups xmmword ptr [rsp + 16],  xmm7
    movups xmmword ptr [rsp + 32],  xmm8
    movups xmmword ptr [rsp + 48],  xmm9
    movups xmmword ptr [rsp + 64],  xmm10
    movups xmmword ptr [rsp + 80],  xmm11
    movups xmmword ptr [rsp + 96],  xmm12
    movups xmmword ptr [rsp + 112], xmm13
    movups xmmword ptr [rsp + 128], xmm14
    movups xmmword ptr [rsp + 144], xmm15
    mov qword ptr [rip + .Lue_p_imgh], rcx
.Lue_p_imgh:
    mov qword ptr [rip + .Lue_p_systab], rdx
.Lue_p_systab:
    mov rax, qword ptr [rdx + 0x40] # SystemTable->ConOut
    mov qword ptr [rip + .Lue_p_conout], rax
.Lue_p_conout:
    mov qword ptr [rip + .Lue_p_rsp], rsp
.Lue_p_rsp:
.Lrt_uefi_entry_end:

.Lrt_uefi_exit_start:
    push rax                                # preserve EFI_STATUS return value
    lea r12, [rip + .Luex_p_data]
.Luex_p_data:
    cmp qword ptr [r12 + UEFI_DATA_EXITED], 0
    jne .Luex_post_exit
    mov r13, qword ptr [r12 + UEFI_DATA_ARENA_HEAD]
    test r13, r13
    jz .Luex_no_free
    mov rax, qword ptr [r12 + UEFI_DATA_SYSTAB]
    test rax, rax
    jz .Luex_no_free
    mov rbx, qword ptr [rax + 0x60]         # SystemTable->BootServices
    test rbx, rbx
    jz .Luex_no_free
    mov r14, qword ptr [r13 + 32]           # overflow slab linked list head
    mov qword ptr [r13 + 32], 0
    mov qword ptr [r13 + 24], 0
    mov r15, rsp
    and rsp, -16
    sub rsp, 32
.Luex_free_lp:
    test r14, r14
    jz .Luex_free_done
    mov r12, qword ptr [r14]                # next slab
    lea rcx, [r14 - 16]                     # raw AllocatePool pointer
    call qword ptr [rbx + 0x48]             # BootServices->FreePool
    mov r14, r12
    jmp .Luex_free_lp
.Luex_free_done:
    mov rsp, r15
.Luex_no_free:
    pop rax
    UEFI_X64_RESTORE_REGS
.Luex_post_exit:
    pop rdx                                 # ResetStatus (0 for void main or return value)
    and rsp, -16
    sub rsp, 32
    mov rax, qword ptr [r12 + UEFI_DATA_SYSTAB]
    test rax, rax
    jz .Luex_halt
    mov rax, qword ptr [rax + 0x58]         # RuntimeServices
    test rax, rax
    jz .Luex_halt
    mov rax, qword ptr [rax + 0x68]         # RuntimeServices->ResetSystem
    test rax, rax
    jz .Luex_halt
    mov ecx, 2                              # EfiResetShutdown
    xor r8d, r8d                            # DataSize = 0
    xor r9d, r9d                            # ResetData = NULL
    call rax
.Luex_halt:
    cli
    hlt
    jmp .Luex_halt
.Lrt_uefi_exit_end:

# UEFI x86_64 slab refill trampoline for HELPER_STR_ALLOC: records &arena_hdr in UEFI_DATA_ARENA_HEAD
.Luefi_slab:
    mov qword ptr [rip + .Lus_p_ahead], r8
.Lus_p_ahead:
    .byte 0xE9; .long 0                     # jmp HELPER_VEC_GROW
.Luefi_slab_end:

# __rt_uefi_try_alloc(rdi=size) -> rax=ptr | 0 (fallible UEFI string-arena allocator, never traps)
.Lrt_uefi_try_alloc_start:
    add rdi, 15
    jo .Luta_zero
    and rdi, -16
    jle .Luta_zero
    lea r8, [rip + .Luta_p_bss]             # &arena_hdr
.Luta_p_bss:
    mov rax, qword ptr [r8 + 8]
    test rax, rax
    jnz .Luta_space
    lea rax, [r8 + 64]
    mov qword ptr [r8 + 8], rax
    mov qword ptr [r8 + 16], 0x100000 - 64
.Luta_space:
    cmp rdi, qword ptr [r8 + 16]
    ja .Luta_refill
    sub qword ptr [r8 + 16], rdi
    lea rcx, [rax + rdi]
    mov qword ptr [r8 + 8], rcx
    ret
.Luta_refill:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    and rsp, -16
    sub rsp, 48                             # [0..31] shadow, [32] new_raw
    mov r12, rdi                            # rounded size
    mov r13, r8                             # arena_hdr
    lea r9, [rip + .Luta_p_data]
.Luta_p_data:
    cmp qword ptr [r9 + UEFI_DATA_EXITED], 0
    jne .Luta_fail
    mov rax, qword ptr [r9 + UEFI_DATA_SYSTAB]
    test rax, rax
    jz .Luta_fail
    mov rbx, qword ptr [rax + 0x60]         # BootServices
    test rbx, rbx
    jz .Luta_fail
    mov qword ptr [r9 + UEFI_DATA_ARENA_HEAD], r13
    mov rax, r12
    add rax, 32                             # 16B Vec header + 16B slab link + data
    jc .Luta_fail
    mov r14d, 65536
    cmp rax, r14
    cmova r14, rax
    mov qword ptr [rsp + 32], 0
    mov ecx, 2                              # EfiLoaderData
    mov rdx, r14
    lea r8, [rsp + 32]
    call qword ptr [rbx + 0x40]             # BootServices->AllocatePool
    test rax, rax
    jnz .Luta_fail
    mov rax, qword ptr [rsp + 32]           # new_raw
    test rax, rax
    jz .Luta_fail
    mov qword ptr [rax], r14                # Vec header: mapped_bytes
    mov qword ptr [rax + 8], 0
    lea rcx, [rax + 16]                     # slab ptr (matches HELPER_VEC_FREE)
    mov rdx, qword ptr [r13 + 32]           # prev slab_head
    mov qword ptr [rcx], rdx
    mov qword ptr [r13 + 32], rcx
    inc qword ptr [r13 + 24]
    lea rax, [rcx + 16]                     # returned str ptr
    lea rdx, [rax + r12]
    mov qword ptr [r13 + 8], rdx            # new cursor
    mov rdx, r14
    sub rdx, 32
    sub rdx, r12
    mov qword ptr [r13 + 16], rdx           # new remaining
    jmp .Luta_done
.Luta_fail:
    xor eax, eax
.Luta_done:
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Luta_zero:
    xor eax, eax
    ret
.Lrt_uefi_try_alloc_end:

# __rt_uefi_write(rsi = UTF-8 ptr, rdx = byte len) -> writes to ConOut->OutputString as UTF-16LE
# Expands bare `\n` to `\r\n`, handles 1/2/3-byte UTF-8, preserves all SysV callee-saved regs.
.Lrt_uefi_write_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    and rsp, -16
    sub rsp, 288                    # [rsp+0..31] MS x64 shadow space, [rsp+32..287] CHAR16[128]
    mov r12, rsi
    lea r13, [rsi + rdx]
    xor r14d, r14d
    mov rbx, qword ptr [rip + .Luw_p_conout]
.Luw_p_conout:
    test rbx, rbx
    jz .Luw_done
.Luw_chunk:
    cmp r12, r13
    jae .Luw_done
    lea rdi, [rsp + 32]
    lea rcx, [rsp + 280]            # stop with room for \r\n + NUL
.Luw_fill:
    cmp r12, r13
    jae .Luw_flush
    cmp rdi, rcx
    jae .Luw_flush
    movzx eax, byte ptr [r12]
    inc r12
    cmp al, 10                      # '\n'
    jne .Luw_not_nl
    cmp r14b, 13                    # already preceded by '\r'?
    je .Luw_emit_lf
    mov word ptr [rdi], 13
    add rdi, 2
.Luw_emit_lf:
    mov word ptr [rdi], 10
    add rdi, 2
    mov r14d, 10
    jmp .Luw_fill
.Luw_not_nl:
    mov r14d, eax
    test al, 0x80
    jz .Luw_store
    # 2-byte UTF-8: 110xxxxx 10xxxxxx
    mov r8d, eax
    and r8d, 0xE0
    cmp r8d, 0xC0
    jne .Luw_chk_utf3
    cmp r12, r13
    jae .Luw_qmark
    and eax, 0x1F
    shl eax, 6
    movzx r8d, byte ptr [r12]
    inc r12
    and r8d, 0x3F
    or eax, r8d
    jmp .Luw_store
.Luw_chk_utf3:
    # 3-byte UTF-8: 1110xxxx 10xxxxxx 10xxxxxx
    mov r8d, eax
    and r8d, 0xF0
    cmp r8d, 0xE0
    jne .Luw_chk_utf4
    lea r9, [r12 + 1]
    cmp r9, r13
    jae .Luw_qmark
    and eax, 0x0F
    shl eax, 12
    movzx r8d, byte ptr [r12]
    and r8d, 0x3F
    shl r8d, 6
    or eax, r8d
    movzx r8d, byte ptr [r12 + 1]
    and r8d, 0x3F
    or eax, r8d
    add r12, 2
    jmp .Luw_store
.Luw_chk_utf4:
    # Skip continuation bytes of 4-byte UTF-8 and emit '?'
    and eax, 0xF8
    cmp eax, 0xF0
    jne .Luw_qmark
    lea r9, [r12 + 3]
    cmp r9, r13
    ja .Luw_qmark
    mov r12, r9
.Luw_qmark:
    mov eax, '?'
.Luw_store:
    mov word ptr [rdi], ax
    add rdi, 2
    jmp .Luw_fill
.Luw_flush:
    mov word ptr [rdi], 0
    mov rcx, rbx                    # arg1: ConOut (This)
    lea rdx, [rsp + 32]             # arg2: CHAR16 *String
    call qword ptr [rbx + 8]        # ConOut->OutputString(ConOut, buf)
    jmp .Luw_chunk
.Luw_done:
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_uefi_write_end:

# __rt_uefi_vendor() -> rax = pointer to NUL-terminated UTF-8 FirmwareVendor string in .data
.Lrt_uefi_vendor_start:
    lea rax, [rip + .Luv_p_buf]
.Luv_p_buf:
    mov rcx, qword ptr [rip + .Luv_p_systab]
.Luv_p_systab:
    mov rdi, rax
    mov byte ptr [rdi], 0
    test rcx, rcx
    jz .Luv_done
    mov rsi, qword ptr [rcx + 0x18] # SystemTable->FirmwareVendor (CHAR16*)
    test rsi, rsi
    jz .Luv_done
    lea rdx, [rax + 124]
.Luv_loop:
    movzx ecx, word ptr [rsi]
    test ecx, ecx
    jz .Luv_end
    cmp rdi, rdx
    jae .Luv_end
    add rsi, 2
    cmp ecx, 0x80
    jae .Luv_u2
    mov byte ptr [rdi], cl
    inc rdi
    jmp .Luv_loop
.Luv_u2:
    cmp ecx, 0x800
    jae .Luv_u3
    mov r8d, ecx
    shr r8d, 6
    or r8d, 0xC0
    mov byte ptr [rdi], r8b
    and ecx, 0x3F
    or ecx, 0x80
    mov byte ptr [rdi + 1], cl
    add rdi, 2
    jmp .Luv_loop
.Luv_u3:
    mov r8d, ecx
    shr r8d, 12
    or r8d, 0xE0
    mov byte ptr [rdi], r8b
    mov r8d, ecx
    shr r8d, 6
    and r8d, 0x3F
    or r8d, 0x80
    mov byte ptr [rdi + 1], r8b
    and ecx, 0x3F
    or ecx, 0x80
    mov byte ptr [rdi + 2], cl
    add rdi, 3
    jmp .Luv_loop
.Luv_end:
    mov byte ptr [rdi], 0
.Luv_done:
    ret
.Lrt_uefi_vendor_end:

# __rt_uefi_mem_bytes() -> rax = total RAM in bytes known to the firmware via BootServices->GetMemoryMap
# (includes runtime services code/data and ACPI NVS memory)
.Lrt_uefi_mem_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    and rsp, -16
    sub rsp, 96                     # [rsp+0..31] shadow, [rsp+32] arg5, [rsp+48..87] locals
    xor r13d, r13d                  # totalPages = 0
    mov rax, qword ptr [rip + .Lum_p_systab]
.Lum_p_systab:
    test rax, rax
    jz .Lum_done
    mov rbx, qword ptr [rax + 0x60] # SystemTable->BootServices
    test rbx, rbx
    jz .Lum_done
    mov qword ptr [rsp + 48], 0     # mapSize
    mov qword ptr [rsp + 64], 0     # descSize
    mov qword ptr [rsp + 80], 0     # buf
    lea rcx, [rsp + 48]
    xor edx, edx
    lea r8,  [rsp + 56]
    lea r9,  [rsp + 64]
    lea rax, [rsp + 72]
    mov qword ptr [rsp + 32], rax
    call qword ptr [rbx + 0x38]     # BootServices->GetMemoryMap
    mov rdx, qword ptr [rsp + 48]
    test rdx, rdx
    jz .Lum_done
    add rdx, 4096
    mov qword ptr [rsp + 48], rdx
    mov ecx, 2                      # EfiLoaderData
    lea r8,  [rsp + 80]
    call qword ptr [rbx + 0x40]     # BootServices->AllocatePool
    test rax, rax
    jnz .Lum_done
    mov r12, qword ptr [rsp + 80]
    test r12, r12
    jz .Lum_done
    lea rcx, [rsp + 48]
    mov rdx, r12
    lea r8,  [rsp + 56]
    lea r9,  [rsp + 64]
    lea rax, [rsp + 72]
    mov qword ptr [rsp + 32], rax
    call qword ptr [rbx + 0x38]     # BootServices->GetMemoryMap
    test rax, rax
    jnz .Lum_free
    mov rcx, qword ptr [rsp + 48]   # mapSize
    mov r8,  qword ptr [rsp + 64]   # descSize
    test r8, r8
    jz .Lum_free
    xor edx, edx                    # off = 0
.Lum_loop:
    cmp rdx, rcx
    jae .Lum_free
    mov eax, dword ptr [r12 + rdx]  # Type
    cmp eax, 1
    jb .Lum_next
    cmp eax, 10
    ja .Lum_next
    cmp eax, 8
    je .Lum_next
    add r13, qword ptr [r12 + rdx + 0x18] # NumberOfPages
.Lum_next:
    add rdx, r8
    jmp .Lum_loop
.Lum_free:
    mov rcx, r12
    call qword ptr [rbx + 0x48]     # BootServices->FreePool
.Lum_done:
    mov rax, r13
    shl rax, 12
    lea rsp, [rbp - 24]
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_uefi_mem_end:

# __rt_uefi_conctl(edi=op, rsi=a1, rdx=a2):
#   0=ClearScreen, 1=SetAttribute, 2=SetCursorPosition, 3=EnableCursor, 4=consoleCols, 5=consoleRows
.Lrt_uefi_conctl_start:
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 64                             # [rsp+0..31] shadow, [32]=cols, [40]=rows, [48]=op
    mov rcx, qword ptr [rip + .Lucc_p_conout]
.Lucc_p_conout:
    test rcx, rcx
    jz .Lucc_zero
    test edi, edi
    jnz 1f
    call qword ptr [rcx + 0x30]             # ConOut->ClearScreen(ConOut)
    jmp .Lucc_done
1:  cmp edi, 1
    jne 2f
    and esi, 15
    and edx, 7
    shl edx, 4
    or edx, esi
    call qword ptr [rcx + 0x28]             # ConOut->SetAttribute(ConOut, attr)
    jmp .Lucc_done
2:  cmp edi, 2
    jne 3f
    mov r8, rdx                             # row
    mov rdx, rsi                            # col
    call qword ptr [rcx + 0x38]             # ConOut->SetCursorPosition(ConOut, col, row)
    jmp .Lucc_done
3:  cmp edi, 3
    jne 4f
    xor edx, edx
    test rsi, rsi
    setnz dl
    call qword ptr [rcx + 0x40]             # ConOut->EnableCursor(ConOut, visible)
    jmp .Lucc_done
4:  # op 4 = consoleCols, op 5 = consoleRows via ConOut->QueryMode(ConOut, ConOut->Mode->Mode, &cols, &rows)
    mov dword ptr [rsp + 48], edi
    mov rax, qword ptr [rcx + 0x48]         # ConOut->Mode
    test rax, rax
    jz .Lucc_zero
    movsxd rdx, dword ptr [rax + 4]         # Mode->Mode
    mov qword ptr [rsp + 32], 0
    mov qword ptr [rsp + 40], 0
    lea r8, [rsp + 32]                      # &cols
    lea r9, [rsp + 40]                      # &rows
    call qword ptr [rcx + 0x18]             # ConOut->QueryMode
    test rax, rax
    jnz .Lucc_zero
    mov rax, qword ptr [rsp + 32]           # cols
    cmp dword ptr [rsp + 48], 5
    jne .Lucc_done
    mov rax, qword ptr [rsp + 40]           # rows
    jmp .Lucc_done
.Lucc_zero:
    xor eax, eax
.Lucc_done:
    mov rsp, rbp
    pop rbp
    ret
.Lrt_uefi_conctl_end:

# __rt_uefi_key(edi=blocking 0/1) -> rax = UnicodeChar or (0x10000 | ScanCode) or -1
.Lrt_uefi_key_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    and rsp, -16
    sub rsp, 64                             # [rsp+0..31] shadow, [rsp+32] key, [rsp+40] ev, [rsp+48] idx
    mov r13d, edi
    mov rax, qword ptr [rip + .Luk_p_systab]
.Luk_p_systab:
    test rax, rax
    jz .Luk_none
    mov rbx, qword ptr [rax + 0x30]         # SystemTable->ConIn
    test rbx, rbx
    jz .Luk_none
    mov r12, qword ptr [rax + 0x60]         # SystemTable->BootServices
.Luk_retry:
    mov qword ptr [rsp + 32], 0
    mov rcx, rbx
    lea rdx, [rsp + 32]
    call qword ptr [rbx + 8]                # ConIn->ReadKeyStroke(ConIn, &key)
    test rax, rax
    jz .Luk_got
    test r13d, r13d
    jz .Luk_none
    mov rcx, 0x8000000000000006             # EFI_NOT_READY
    cmp rax, rcx
    jne .Luk_none                           # hardware/device error -> return -1
    test r12, r12
    jz .Luk_none
    mov rax, qword ptr [rbx + 16]           # ConIn->WaitForKey
    test rax, rax
    jz .Luk_none
    mov qword ptr [rsp + 40], rax
    mov ecx, 1
    lea rdx, [rsp + 40]
    lea r8,  [rsp + 48]
    call qword ptr [r12 + 0x60]             # BootServices->WaitForEvent
    test rax, rax
    jnz .Luk_none                           # WaitForEvent failed -> return -1
    jmp .Luk_retry
.Luk_got:
    movzx eax, word ptr [rsp + 34]          # UnicodeChar
    test eax, eax
    jnz .Luk_done
    movzx eax, word ptr [rsp + 32]          # ScanCode
    or eax, 0x10000
    jmp .Luk_done
.Luk_none:
    mov rax, -1
.Luk_done:
    lea rsp, [rbp - 24]
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_uefi_key_end:

# __rt_uefi_stall(rdi=ms) -> BootServices->Stall(ms * 1000)
.Lrt_uefi_stall_start:
    test rdi, rdi
    jle .Lus_ret
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    mov rax, qword ptr [rip + .Lus_p_systab]
.Lus_p_systab:
    test rax, rax
    jz .Lus_done
    mov rax, qword ptr [rax + 0x60]         # SystemTable->BootServices
    test rax, rax
    jz .Lus_done
    imul rcx, rdi, 1000
    call qword ptr [rax + 0xF8]             # BootServices->Stall
.Lus_done:
    mov rsp, rbp
    pop rbp
.Lus_ret:
    ret
.Lrt_uefi_stall_end:

# __rt_uefi_reset(edi=resetType 0=Cold/reboot, 2=Shutdown) -> RuntimeServices->ResetSystem
.Lrt_uefi_reset_start:
    push rbp
    mov rbp, rsp
    and rsp, -16
    sub rsp, 32
    mov rax, qword ptr [rip + .Lur_p_systab]
.Lur_p_systab:
    test rax, rax
    jz .Lur_done
    mov rax, qword ptr [rax + 0x58]         # SystemTable->RuntimeServices
    test rax, rax
    jz .Lur_done
    mov ecx, edi
    xor edx, edx
    xor r8d, r8d
    xor r9d, r9d
    call qword ptr [rax + 0x68]             # RuntimeServices->ResetSystem
.Lur_done:
    mov rsp, rbp
    pop rbp
    ret
.Lrt_uefi_reset_end:

# Shared UTF-8 -> UTF-16LE converter (single definition per #802, full UTF-8 + surrogate pairs per #173).
# Inputs: rsi=UTF-8 src (NUL-terminated), rdi=CHAR16 dst, rdx=limit (dst_end - 2, leaves room for NUL).
# On exit: NUL written at [rdi], rdi advanced 2 bytes past NUL. Clobbers rax, rcx, r8, r9, rsi, rdi.
.macro UEFI_X64_UTF8_TO_UTF16 slash_map
.Lu816_lp_\@:
    movzx eax, byte ptr [rsi]
    test al, al
    jz .Lu816_done_\@
    cmp rdi, rdx
    jae .Lu816_done_\@
    inc rsi
    test al, 0x80
    jnz .Lu816_mb_\@
.if \slash_map
    cmp al, 47                              # '/' -> '\'
    jne .Lu816_st_\@
    mov al, 92
.endif
    jmp .Lu816_st_\@
.Lu816_mb_\@:
    mov ecx, eax
    and ecx, 0xE0
    cmp ecx, 0xC0
    jne .Lu816_chk3_\@
    # 2-byte UTF-8: 110xxxxx 10xxxxxx
    movzx ecx, byte ptr [rsi]
    xor ecx, 0x80
    test cl, 0xC0
    jnz .Lu816_rep_\@
    inc rsi
    and eax, 0x1F
    shl eax, 6
    or eax, ecx
    jmp .Lu816_st_\@
.Lu816_chk3_\@:
    mov ecx, eax
    and ecx, 0xF0
    cmp ecx, 0xE0
    jne .Lu816_chk4_\@
    # 3-byte UTF-8: 1110xxxx 10xxxxxx 10xxxxxx
    movzx ecx, byte ptr [rsi]
    xor ecx, 0x80
    test cl, 0xC0
    jnz .Lu816_rep_\@
    movzx r8d, byte ptr [rsi + 1]
    xor r8d, 0x80
    test r8b, 0xC0
    jnz .Lu816_rep_\@
    add rsi, 2
    and eax, 0x0F
    shl eax, 12
    shl ecx, 6
    or eax, ecx
    or eax, r8d
    jmp .Lu816_st_\@
.Lu816_chk4_\@:
    mov ecx, eax
    and ecx, 0xF8
    cmp ecx, 0xF0
    jne .Lu816_rep_\@
    # 4-byte UTF-8: 11110xxx 10xxxxxx 10xxxxxx 10xxxxxx -> UTF-16 surrogate pair
    movzx ecx, byte ptr [rsi]
    xor ecx, 0x80
    test cl, 0xC0
    jnz .Lu816_rep_\@
    movzx r8d, byte ptr [rsi + 1]
    xor r8d, 0x80
    test r8b, 0xC0
    jnz .Lu816_rep_\@
    movzx r9d, byte ptr [rsi + 2]
    xor r9d, 0x80
    test r9b, 0xC0
    jnz .Lu816_rep_\@
    add rsi, 3
    and eax, 0x07
    shl eax, 18
    shl ecx, 12
    shl r8d, 6
    or eax, ecx
    or eax, r8d
    or eax, r9d
    cmp eax, 0x10000
    jb .Lu816_rep_\@
    cmp eax, 0x10FFFF
    ja .Lu816_rep_\@
    lea rcx, [rdi + 2]
    cmp rcx, rdx
    jae .Lu816_done_\@
    sub eax, 0x10000
    mov ecx, eax
    shr ecx, 10
    or ecx, 0xD800
    mov word ptr [rdi], cx
    and eax, 0x3FF
    or eax, 0xDC00
    mov word ptr [rdi + 2], ax
    add rdi, 4
    jmp .Lu816_lp_\@
.Lu816_rep_\@:
    mov eax, 0xFFFD
.Lu816_st_\@:
    mov word ptr [rdi], ax
    add rdi, 2
    jmp .Lu816_lp_\@
.Lu816_done_\@:
    mov word ptr [rdi], 0
    add rdi, 2
.endm

# Shared UTF-16LE -> UTF-8 converter (joins surrogate pairs into 4-byte UTF-8 per #173/#642).
# Inputs: rsi=CHAR16 src, rcx=max units, rdi=UTF-8 dst, rdx=limit (dst_end - 1, leaves room for NUL).
# On exit: NUL written at [rdi] (rdi points to NUL). Clobbers rax, rcx, r8, r9, rsi, rdi.
.macro UEFI_X64_UTF16_TO_UTF8
.Lu168_lp_\@:
    test rcx, rcx
    jz .Lu168_done_\@
    movzx eax, word ptr [rsi]
    test eax, eax
    jz .Lu168_done_\@
    add rsi, 2
    dec rcx
    cmp eax, 0x80
    jae .Lu168_mb_\@
    cmp rdi, rdx
    jae .Lu168_done_\@
    mov byte ptr [rdi], al
    inc rdi
    jmp .Lu168_lp_\@
.Lu168_mb_\@:
    cmp eax, 0x800
    jae .Lu168_chk34_\@
    lea r8, [rdi + 2]
    cmp r8, rdx
    ja .Lu168_done_\@
    mov r8d, eax; shr r8d, 6; or r8d, 0xC0; mov byte ptr [rdi], r8b
    and eax, 0x3F; or eax, 0x80; mov byte ptr [rdi + 1], al
    add rdi, 2
    jmp .Lu168_lp_\@
.Lu168_chk34_\@:
    mov r8d, eax; and r8d, 0xFC00; cmp r8d, 0xD800; jne .Lu168_u3_\@
    test rcx, rcx; jz .Lu168_u3_\@
    movzx r9d, word ptr [rsi]
    mov r8d, r9d; and r8d, 0xFC00; cmp r8d, 0xDC00; jne .Lu168_u3_\@
    add rsi, 2
    dec rcx
    and eax, 0x3FF; shl eax, 10
    and r9d, 0x3FF; or eax, r9d
    add eax, 0x10000
    lea r8, [rdi + 4]
    cmp r8, rdx
    ja .Lu168_done_\@
    mov r8d, eax; shr r8d, 18; or r8d, 0xF0; mov byte ptr [rdi], r8b
    mov r8d, eax; shr r8d, 12; and r8d, 0x3F; or r8d, 0x80; mov byte ptr [rdi + 1], r8b
    mov r8d, eax; shr r8d, 6;  and r8d, 0x3F; or r8d, 0x80; mov byte ptr [rdi + 2], r8b
    and eax, 0x3F; or eax, 0x80; mov byte ptr [rdi + 3], al
    add rdi, 4
    jmp .Lu168_lp_\@
.Lu168_u3_\@:
    lea r8, [rdi + 3]
    cmp r8, rdx
    ja .Lu168_done_\@
    mov r8d, eax; shr r8d, 12; or r8d, 0xE0; mov byte ptr [rdi], r8b
    mov r8d, eax; shr r8d, 6;  and r8d, 0x3F; or r8d, 0x80; mov byte ptr [rdi + 1], r8b
    and eax, 0x3F; or eax, 0x80; mov byte ptr [rdi + 2], al
    add rdi, 3
    jmp .Lu168_lp_\@
.Lu168_done_\@:
    mov byte ptr [rdi], 0
.endm

# __rt_uefi_fs(rdi=path, rsi=out_opt, edx=op):
#   op 0: fileExists(path) -> 0/1
#   op 1: fileSize(path)   -> fsize or -1
#   op 2: readFile(path)   -> fills out_opt {tag, ptr} and returns out_opt
#   op 3: cmdline()        -> UTF-8 cstr decoded from LoadedImage->LoadOptions
.Lrt_uefi_fs_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    sub rsp, 2176                           # [128..1151]=path16(1024B), [1152..2175]=infoBuf(1024B)
    mov qword ptr [rsp + 48], rdx           # op
    mov qword ptr [rsp + 56], rsi           # out_opt
    mov qword ptr [rsp + 112], rdi          # path
    mov r12, qword ptr [rip + .Lufs_p_imgh]
.Lufs_p_imgh:
    mov rax, qword ptr [rip + .Lufs_p_systab]
.Lufs_p_systab:
    test r12, r12
    jz .Lufs_fail
    test rax, rax
    jz .Lufs_fail
    mov rbx, qword ptr [rax + 0x60]         # BootServices
    test rbx, rbx
    jz .Lufs_fail
    # HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, &li)
    mov qword ptr [rsp + 64], 0
    mov rcx, r12
    lea rdx, [rip + .Lufs_g_li]
    lea r8,  [rsp + 64]
    call qword ptr [rbx + 0x98]
    test rax, rax
    jnz .Lufs_fail
    mov r13, qword ptr [rsp + 64]           # li
    test r13, r13
    jz .Lufs_fail

    # op == 3: cmdline() from LoadedImage->LoadOptions (UTF-16LE -> UTF-8 in string arena)
    cmp qword ptr [rsp + 48], 3
    jne .Lufs_open_vol
    mov eax, dword ptr [r13 + 0x30]         # LoadOptionsSize (bytes)
    shr eax, 1                              # nchars
    mov r14, rax
    mov r15, qword ptr [r13 + 0x38]         # LoadOptions (CHAR16*)
    test r14, r14
    jz .Lufs_fail
    test r15, r15
    jz .Lufs_fail
    lea rdi, [r14 + r14 * 2 + 1]            # 3 bytes per CHAR16 + NUL
    .byte 0xE8; .long 0                     # call HELPER_UEFI_TRY_ALLOC
.Lufs_p_talloc1:
    test rax, rax
    jz .Lufs_fail
    mov r12, rax                            # dst start
    mov rsi, r15
    mov rcx, r14
    mov rdi, r12
    lea rdx, [r14 + r14 * 2]
    add rdx, r12                            # limit = dst + nchars * 3
    UEFI_X64_UTF16_TO_UTF8
    mov rax, r12
    jmp .Lufs_ret

.Lufs_open_vol:
    mov rcx, qword ptr [r13 + 0x18]         # li->DeviceHandle
    test rcx, rcx
    jz .Lufs_fail
    mov qword ptr [rsp + 72], 0
    lea rdx, [rip + .Lufs_g_sfs]
    lea r8,  [rsp + 72]
    call qword ptr [rbx + 0x98]             # HandleProtocol(DeviceHandle, SFS_GUID, &sfs)
    test rax, rax
    jnz .Lufs_fail
    mov rcx, qword ptr [rsp + 72]
    test rcx, rcx
    jz .Lufs_fail
    mov qword ptr [rsp + 80], 0
    lea rdx, [rsp + 80]
    call qword ptr [rcx + 8]                # sfs->OpenVolume(sfs, &root)
    test rax, rax
    jnz .Lufs_fail
    mov r13, qword ptr [rsp + 80]           # root
    test r13, r13
    jz .Lufs_fail

    # Convert path to UTF-16LE at [rsp + 128..1151], replacing '/' with '\'
    mov rsi, qword ptr [rsp + 112]
    lea rdi, [rsp + 128]
    lea rdx, [rsp + 1150]                   # room for NUL
    UEFI_X64_UTF8_TO_UTF16 1

    # root->Open(root, &file, path16, READ=1, 0)
    mov qword ptr [rsp + 88], 0
    mov rcx, r13
    lea rdx, [rsp + 88]
    lea r8,  [rsp + 128]
    mov r9d, 1
    mov qword ptr [rsp + 32], 0
    call qword ptr [r13 + 8]
    test rax, rax
    jnz .Lufs_close_root_fail
    mov r14, qword ptr [rsp + 88]           # file
    test r14, r14
    jz .Lufs_close_root_fail

    # op == 0: fileExists -> close file & root, return 1
    cmp qword ptr [rsp + 48], 0
    jne .Lufs_get_info
    mov rcx, r14; call qword ptr [r14 + 16]
    mov rcx, r13; call qword ptr [r13 + 16]
    mov eax, 1
    jmp .Lufs_ret

.Lufs_get_info:
    mov qword ptr [rsp + 96], 1024
    mov rcx, r14
    lea rdx, [rip + .Lufs_g_finfo]
    lea r8,  [rsp + 96]
    lea r9,  [rsp + 1152]                   # info_buf (1024B)
    call qword ptr [r14 + 0x40]             # file->GetInfo
    test rax, rax
    jnz .Lufs_close_both_fail
    mov r15, qword ptr [rsp + 1160]         # EFI_FILE_INFO.FileSize (+8)

    # op == 1: fileSize -> close file & root, return fsize
    cmp qword ptr [rsp + 48], 1
    jne .Lufs_read_body
    mov rcx, r14; call qword ptr [r14 + 16]
    mov rcx, r13; call qword ptr [r13 + 16]
    mov rax, r15
    jmp .Lufs_ret

.Lufs_read_body:
    # op == 2: allocate fsize + 1 in string arena (fallible, returns null on OOM) & file->Read
    test r15, r15
    js .Lufs_close_both_fail
    lea rdi, [r15 + 1]
    .byte 0xE8; .long 0                     # call HELPER_UEFI_TRY_ALLOC
.Lufs_p_talloc2:
    test rax, rax
    jz .Lufs_close_both_fail
    mov r12, rax                            # str_buf
    mov qword ptr [rsp + 96], r15
    test r15, r15
    jz .Lufs_read_ok
    mov rcx, r14
    lea rdx, [rsp + 96]
    mov r8, r12
    call qword ptr [r14 + 0x20]             # file->Read
    test rax, rax
    jnz .Lufs_close_both_fail
.Lufs_read_ok:
    mov rax, qword ptr [rsp + 96]
    mov byte ptr [r12 + rax], 0
    mov rcx, r14; call qword ptr [r14 + 16]
    mov rcx, r13; call qword ptr [r13 + 16]
    mov rax, qword ptr [rsp + 56]           # out_opt
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], r12
    jmp .Lufs_ret

.Lufs_close_both_fail:
    mov rcx, r14; call qword ptr [r14 + 16]
.Lufs_close_root_fail:
    mov rcx, r13; call qword ptr [r13 + 16]
.Lufs_fail:
    mov rdx, qword ptr [rsp + 48]
    test rdx, rdx
    jz .Lufs_f0
    cmp rdx, 1
    je .Lufs_f1
    cmp rdx, 3
    je .Lufs_f3
    mov rax, qword ptr [rsp + 56]
    mov qword ptr [rax], 0
    mov qword ptr [rax + 8], 0
    jmp .Lufs_ret
.Lufs_f0:
    xor eax, eax
    jmp .Lufs_ret
.Lufs_f1:
    mov rax, -1
    jmp .Lufs_ret
.Lufs_f3:
    lea rax, [rip + .Lufs_p_empty]
.Lufs_p_empty:
.Lufs_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lufs_g_li:
    .long 0x5B1B31A1; .word 0x9562, 0x11D2; .byte 0x8E, 0x3F, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lufs_g_sfs:
    .long 0x964E5B22; .word 0x6459, 0x11D2; .byte 0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lufs_g_finfo:
    .long 0x09576E92; .word 0x6D3F, 0x11D2; .byte 0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lrt_uefi_fs_end:

# __rt_uefi_boot(rdi=path, rsi=cmdline) -> rax = EFI_STATUS (0 = EFI_SUCCESS)
.Lrt_uefi_boot_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    sub rsp, 1184                           # [112..1135]=path16(1024B)
    mov qword ptr [rsp + 96], rsi           # cmdline
    mov r14, rdi                            # path
    mov r12, qword ptr [rip + .Lub_p_imgh]
.Lub_p_imgh:
    mov rax, qword ptr [rip + .Lub_p_systab]
.Lub_p_systab:
    test r12, r12
    jz .Lub_err
    test rax, rax
    jz .Lub_err
    mov rbx, qword ptr [rax + 0x60]         # BootServices
    test rbx, rbx
    jz .Lub_err

    # 1. HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, &li) -> DeviceHandle
    mov qword ptr [rsp + 48], 0
    mov rcx, r12
    lea rdx, [rip + .Lub_g_li]
    lea r8,  [rsp + 48]
    call qword ptr [rbx + 0x98]
    test rax, rax
    jnz .Lub_done
    mov rax, qword ptr [rsp + 48]
    mov rcx, qword ptr [rax + 0x18]         # DeviceHandle
    test rcx, rcx
    jz .Lub_err

    # 2. HandleProtocol(DeviceHandle, DEVPATH_GUID, &baseDp)
    mov qword ptr [rsp + 56], 0
    lea rdx, [rip + .Lub_g_dp]
    lea r8,  [rsp + 56]
    call qword ptr [rbx + 0x98]
    test rax, rax
    jnz .Lub_done
    mov r13, qword ptr [rsp + 56]           # baseDp
    test r13, r13
    jz .Lub_err

    # 3. Walk baseDp to End-of-Entire-Hardware-Device-Path (0x7F, 0xFF) -> r15 = baseLen
    xor r15d, r15d
.Lub_dp_walk:
    cmp byte ptr [r13 + r15], 0x7F
    jne 1f
    cmp byte ptr [r13 + r15 + 1], 0xFF
    je .Lub_dp_found
1:  movzx eax, word ptr [r13 + r15 + 2]
    cmp eax, 4
    jb .Lub_dp_found
    add r15, rax
    jmp .Lub_dp_walk
.Lub_dp_found:

    # 4. Convert path to UTF-16LE at [rsp + 112..1135], '/' -> '\', compute pathBytes (with NUL)
    mov rsi, r14
    lea rdi, [rsp + 112]
    lea rdx, [rsp + 1134]
    UEFI_X64_UTF8_TO_UTF16 1
    lea rax, [rsp + 112]
    sub rdi, rax                            # pathBytes (incl. NUL)
    mov qword ptr [rsp + 104], rdi

    # 5. AllocatePool(2, baseLen + 4 + pathBytes + 4, &dpBuf)
    mov qword ptr [rsp + 64], 0
    lea rdx, [r15 + rdi + 8]
    mov ecx, 2
    lea r8,  [rsp + 64]
    call qword ptr [rbx + 0x40]
    test rax, rax
    jnz .Lub_done
    mov r14, qword ptr [rsp + 64]           # dpBuf
    test r14, r14
    jz .Lub_err

    # Copy baseDp[0..baseLen) + MEDIA_FILEPATH_DP node + End node
    cld
    mov rdi, r14
    mov rsi, r13
    mov rcx, r15
    rep movsb
    mov byte ptr [rdi], 4                   # MEDIA_DEVICE_PATH
    mov byte ptr [rdi + 1], 4               # MEDIA_FILEPATH_DP
    mov rcx, qword ptr [rsp + 104]          # pathBytes
    lea eax, [ecx + 4]
    mov word ptr [rdi + 2], ax
    add rdi, 4
    lea rsi, [rsp + 112]
    rep movsb
    mov byte ptr [rdi], 0x7F
    mov byte ptr [rdi + 1], 0xFF
    mov word ptr [rdi + 2], 4

    # 6. BootServices->LoadImage(0, ImageHandle, dpBuf, NULL, 0, &childHandle)
    mov qword ptr [rsp + 72], 0
    xor ecx, ecx
    mov rdx, r12
    mov r8, r14
    xor r9d, r9d
    mov qword ptr [rsp + 32], 0
    lea rax, [rsp + 72]
    mov qword ptr [rsp + 40], rax
    call qword ptr [rbx + 0xC8]             # LoadImage
    mov r15, rax                            # save LoadImage status
    mov rcx, r14
    call qword ptr [rbx + 0x48]             # FreePool(dpBuf)
    test r15, r15
    jz .Lub_loaded
    mov rcx, qword ptr [rsp + 72]           # childHandle (may be valid on EFI_SECURITY_VIOLATION)
    test rcx, rcx
    jz 1f
    call qword ptr [rbx + 0xE0]             # BootServices->UnloadImage(childHandle)
1:  mov rax, r15
    jmp .Lub_done

.Lub_loaded:
    mov r13, qword ptr [rsp + 72]           # childHandle
    xor r14d, r14d                          # optBuf = NULL
    mov rsi, qword ptr [rsp + 96]           # cmdline
    test rsi, rsi
    jz .Lub_start
    cmp byte ptr [rsi], 0
    je .Lub_start
    # Measure cmdline length & allocate UTF-16LE LoadOptions
    xor ecx, ecx
3:  cmp byte ptr [rsi + rcx], 0
    je 4f
    inc rcx
    jmp 3b
4:  lea r15, [rcx + 1]
    shl r15, 1                              # cmdBytes (incl. NUL)
    mov qword ptr [rsp + 80], 0
    mov ecx, 2
    mov rdx, r15
    lea r8,  [rsp + 80]
    call qword ptr [rbx + 0x40]             # AllocatePool
    test rax, rax
    jnz .Lub_unload_status
    mov r14, qword ptr [rsp + 80]           # optBuf
    test r14, r14
    jz .Lub_unload_m1
    mov rsi, qword ptr [rsp + 96]
    mov rdi, r14
    lea rdx, [r14 + r15 - 2]
    UEFI_X64_UTF8_TO_UTF16 0
    sub rdi, r14
    mov r15, rdi                            # actual UTF-16LE LoadOptionsSize (incl. NUL)
    mov qword ptr [rsp + 88], 0
    mov rcx, r13
    lea rdx, [rip + .Lub_g_li]
    lea r8,  [rsp + 88]
    call qword ptr [rbx + 0x98]             # HandleProtocol(childHandle, LOADED_IMAGE_GUID, &childLI)
    test rax, rax
    jnz .Lub_unload_status
    mov rax, qword ptr [rsp + 88]
    test rax, rax
    jz .Lub_unload_m1
    mov dword ptr [rax + 0x30], r15d        # LoadOptionsSize
    mov qword ptr [rax + 0x38], r14         # LoadOptions

.Lub_start:
    mov rcx, r13
    xor edx, edx
    xor r8d, r8d
    call qword ptr [rbx + 0xD0]             # BootServices->StartImage
    mov r15, rax
    test r14, r14
    jz 6f
    mov rcx, r14
    call qword ptr [rbx + 0x48]             # FreePool(optBuf)
6:  mov rax, r15
    jmp .Lub_done

.Lub_unload_m1:
    mov rax, -1
.Lub_unload_status:
    mov r15, rax                            # save error status
    test r14, r14
    jz 7f
    mov rcx, r14
    call qword ptr [rbx + 0x48]             # FreePool(optBuf)
7:  mov rcx, r13
    call qword ptr [rbx + 0xE0]             # BootServices->UnloadImage(childHandle)
    mov rax, r15
    jmp .Lub_done

.Lub_err:
    mov rax, -1
.Lub_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lub_g_li:
    .long 0x5B1B31A1; .word 0x9562, 0x11D2; .byte 0x8E, 0x3F, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lub_g_dp:
    .long 0x09576E91; .word 0x6D3F, 0x11D2; .byte 0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lrt_uefi_boot_end:

# __rt_uefi_gop(edi=op, rsi=mode_arg) -> rax
#   0=w, 1=h, 2=stride, 3=fmt, 4=fb, 5=size, 6=modeCount, 7=mode, 8=modeWidth, 9=modeHeight, 10=setMode
.Lrt_uefi_gop_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    and rsp, -16
    sub rsp, 64                             # [rsp+0..31] shadow, [32]=gop, [40]=infoSize, [48]=qInfo
    mov r12d, edi                           # op
    mov r13, rsi                            # mode_arg
    lea rbx, [rip + .Lug_p_data]            # &uefi_data
.Lug_p_data:
    cmp qword ptr [rbx + UEFI_DATA_EXITED], 0
    jne .Lug_fail
    mov rax, qword ptr [rbx + UEFI_DATA_GOP]
    test rax, rax
    jnz .Lug_have_gop
    mov rax, qword ptr [rbx + UEFI_DATA_SYSTAB]
    test rax, rax
    jz .Lug_fail
    mov rdx, qword ptr [rax + 0x60]         # BootServices
    test rdx, rdx
    jz .Lug_fail
    mov qword ptr [rsp + 32], 0             # gop = NULL
    lea rcx, [rip + .Lug_guid]
    mov r10, rdx                            # BootServices in r10
    xor edx, edx
    lea r8, [rsp + 32]
    call qword ptr [r10 + 0x140]            # BootServices->LocateProtocol
    test rax, rax
    jnz .Lug_fail
    mov rax, qword ptr [rsp + 32]           # gop
    test rax, rax
    jz .Lug_fail
    mov qword ptr [rbx + UEFI_DATA_GOP], rax
.Lug_have_gop:
    mov rcx, qword ptr [rax + 0x18]         # mode = gop->Mode
    test rcx, rcx
    jz .Lug_fail
    cmp r12d, 6; je 6f
    cmp r12d, 7; je 7f
    cmp r12d, 8; je 8f
    cmp r12d, 9; je 8f
    cmp r12d, 10; je 10f
    mov rdx, qword ptr [rcx + 0x08]         # info = mode->Info
    test rdx, rdx
    jz .Lug_fail
    cmp r12d, 0; je 0f
    cmp r12d, 1; je 1f
    cmp r12d, 2; je 2f
    cmp r12d, 3; je 3f
    cmp r12d, 4; je 4f
    mov rax, qword ptr [rcx + 0x20]         # FrameBufferSize
    jmp .Lug_done
0:  mov eax, dword ptr [rdx + 0x04]         # HorizontalResolution
    jmp .Lug_done
1:  mov eax, dword ptr [rdx + 0x08]         # VerticalResolution
    jmp .Lug_done
2:  mov eax, dword ptr [rdx + 0x20]         # PixelsPerScanLine
    jmp .Lug_done
3:  mov eax, dword ptr [rdx + 0x0C]         # PixelFormat
    jmp .Lug_done
4:  mov rax, qword ptr [rcx + 0x18]         # FrameBufferBase
    jmp .Lug_done
6:  mov eax, dword ptr [rcx + 0x00]         # MaxMode
    jmp .Lug_done
7:  mov eax, dword ptr [rcx + 0x04]         # Mode
    jmp .Lug_done
8:  # QueryMode(gop, mode_arg, &infoSize, &qInfo) -> width(8) / height(9)
    test r13, r13
    js .Lug_fail
    mov edx, dword ptr [rcx + 0x00]         # MaxMode
    cmp r13, rdx
    jae .Lug_fail
    mov qword ptr [rsp + 40], 0
    mov qword ptr [rsp + 48], 0
    mov rcx, rax                            # gop
    mov edx, r13d                           # mode
    lea r8, [rsp + 40]                      # &infoSize
    lea r9, [rsp + 48]                      # &qInfo
    call qword ptr [rcx + 0x00]             # gop->QueryMode
    test rax, rax
    jnz .Lug_fail
    mov rdx, qword ptr [rsp + 48]           # qInfo
    test rdx, rdx
    jz .Lug_fail
    mov r13d, dword ptr [rdx + 0x04]        # HorizontalResolution
    cmp r12d, 9
    jne 9f
    mov r13d, dword ptr [rdx + 0x08]        # VerticalResolution
9:  mov rcx, rdx
    mov rax, qword ptr [rbx + UEFI_DATA_SYSTAB]
    mov rax, qword ptr [rax + 0x60]         # BootServices
    call qword ptr [rax + 0x48]             # BootServices->FreePool(qInfo)
    mov eax, r13d
    jmp .Lug_done
10: # SetMode(gop, mode_arg) -> bool
    test r13, r13
    js .Lug_fail
    mov edx, dword ptr [rcx + 0x00]         # MaxMode
    cmp r13, rdx
    jae .Lug_fail
    mov rcx, rax                            # gop
    mov edx, r13d                           # mode
    call qword ptr [rcx + 0x08]             # gop->SetMode
    test rax, rax
    sete al
    movzx eax, al
    jmp .Lug_done
.Lug_fail:
    xor eax, eax
    cmp r12d, 3
    je 11f
    cmp r12d, 7
    jne .Lug_done
11: mov rax, -1                             # -1 when no GOP for gopPixelFormat() / gopMode()
.Lug_done:
    lea rsp, [rbp - 24]
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lug_guid:
    .long 0x9042A9DE; .word 0x23DC, 0x4A38; .byte 0x96, 0xFB, 0x7A, 0xDE, 0xD0, 0x80, 0x51, 0x6A
.Lrt_uefi_gop_end:

# __rt_uefi_blt(rdi=x, rsi=y, rdx=w, rcx=h, r8=rgb): safe clipped GOP VideoFill rectangle
.Lrt_uefi_blt_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    sub rsp, 128                            # [0..31] shadow, [32..79] stack args, [80]=pixel, [88]=gop
    test rdx, rdx; jle .Lublt_done
    test rcx, rcx; jle .Lublt_done
    mov r12, rdi                            # x
    mov r13, rsi                            # y
    mov r14, rdx                            # w
    mov r15, rcx                            # h
    and r8d, 0x00FFFFFF                     # {Blue, Green, Red, 0}
    mov dword ptr [rsp + 0x50], r8d         # pixel
    lea rbx, [rip + .Lublt_p_data]          # &uefi_data
.Lublt_p_data:
    cmp qword ptr [rbx + UEFI_DATA_EXITED], 0
    jne .Lublt_done
    mov rcx, qword ptr [rbx + UEFI_DATA_GOP]
    test rcx, rcx
    jnz .Lublt_have_gop
    mov rax, qword ptr [rbx + UEFI_DATA_SYSTAB]
    test rax, rax
    jz .Lublt_done
    mov r10, qword ptr [rax + 0x60]         # BootServices
    test r10, r10
    jz .Lublt_done
    mov qword ptr [rsp + 0x58], 0           # gop = NULL
    lea rcx, [rip + .Lublt_guid]
    xor edx, edx
    lea r8, [rsp + 0x58]
    call qword ptr [r10 + 0x140]            # LocateProtocol
    test rax, rax
    jnz .Lublt_done
    mov rcx, qword ptr [rsp + 0x58]         # gop
    test rcx, rcx
    jz .Lublt_done
    mov qword ptr [rbx + UEFI_DATA_GOP], rcx
.Lublt_have_gop:
    # Clip rectangle [x, y, w, h] against current GOP screen dimensions (overflow-safe)
    mov rax, qword ptr [rcx + 0x18]         # gop->Mode
    test rax, rax
    jz .Lublt_done
    mov rax, qword ptr [rax + 0x08]         # mode->Info
    test rax, rax
    jz .Lublt_done
    mov r8d, dword ptr [rax + 0x04]         # sw (zero-extended)
    mov r9d, dword ptr [rax + 0x08]         # sh (zero-extended)
    test r8, r8; jz .Lublt_done
    test r9, r9; jz .Lublt_done
    # Clip X: if x >= sw -> done; if x < 0 -> w += x, if w <= 0 -> done, x = 0; if w > sw - x -> w = sw - x
    cmp r12, r8; jge .Lublt_done
    test r12, r12; jns 1f
    add r14, r12
    jle .Lublt_done
    xor r12d, r12d
1:  mov rax, r8
    sub rax, r12                            # maxW = sw - x (> 0)
    cmp r14, rax
    cmovg r14, rax
    # Clip Y: if y >= sh -> done; if y < 0 -> h += y, if h <= 0 -> done, y = 0; if h > sh - y -> h = sh - y
    cmp r13, r9; jge .Lublt_done
    test r13, r13; jns 2f
    add r15, r13
    jle .Lublt_done
    xor r13d, r13d
2:  mov rax, r9
    sub rax, r13                            # maxH = sh - y (> 0)
    cmp r15, rax
    cmovg r15, rax
    lea rdx, [rsp + 0x50]                   # &pixel
    xor r8d, r8d                            # EfiBltVideoFill = 0
    xor r9d, r9d                            # SourceX = 0
    mov qword ptr [rsp + 0x20], 0           # SourceY = 0
    mov qword ptr [rsp + 0x28], r12         # DestinationX = x
    mov qword ptr [rsp + 0x30], r13         # DestinationY = y
    mov qword ptr [rsp + 0x38], r14         # Width = w
    mov qword ptr [rsp + 0x40], r15         # Height = h
    mov qword ptr [rsp + 0x48], 0           # Delta = 0
    call qword ptr [rcx + 0x10]             # gop->Blt
.Lublt_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lublt_guid:
    .long 0x9042A9DE; .word 0x23DC, 0x4A38; .byte 0x96, 0xFB, 0x7A, 0xDE, 0xD0, 0x80, 0x51, 0x6A
.Lrt_uefi_blt_end:

# __rt_uefi_sys(rdi=arg0, rsi=arg1, edx=op):
#   0: allocatePages(pages) -> physAddr|0
#   1: freePages(addr, pages) -> 0
#   2: exitBootServices() -> EFI_STATUS (0 = OK)
#   3: locateProtocol(guidLo, guidHi) -> ptr|0
#   4: configTable(guidLo, guidHi) -> ptr|0
#   5: setWatchdog(seconds) -> bool
#   6: exitBootServicesMap(out_ptr, out_len) -> EFI_STATUS (fills out[0..3]=[ptr,size,descSize,descVer])
.Lrt_uefi_sys_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    sub rsp, 128                            # [0..31] shadow, [32] arg5, [48..119] locals
    mov r12, rdi                            # arg0
    mov r13, rsi                            # arg1
    mov r14d, edx                           # op
    lea r8, [rip + .Lusy_p_data]            # &uefi_data
.Lusy_p_data:
    mov r15, qword ptr [r8 + UEFI_DATA_IMGH]    # ImageHandle
    mov rax, qword ptr [r8 + UEFI_DATA_SYSTAB]  # SystemTable
    mov qword ptr [rsp + 0x68], r8          # save &uefi_data across firmware calls
    test rax, rax
    jz .Lusy_zero
    cmp r14d, 4
    je .Lusy_cfgtab
    cmp qword ptr [r8 + UEFI_DATA_EXITED], 0
    jz 1f
    cmp r14d, 2; je .Lusy_m1
    cmp r14d, 6; je .Lusy_m1
    jmp .Lusy_zero
1:  mov rbx, qword ptr [rax + 0x60]         # BootServices
    test rbx, rbx
    jnz 2f
    cmp r14d, 2; je .Lusy_m1
    cmp r14d, 6; je .Lusy_m1
    jmp .Lusy_zero

2:  cmp r14d, 0; je .Lusy_alloc
    cmp r14d, 1; je .Lusy_free
    cmp r14d, 2; je .Lusy_ebs
    cmp r14d, 5; je .Lusy_wdog
    cmp r14d, 6; je .Lusy_ebs_map

    # op == 3: locateProtocol(guidLo=r12, guidHi=r13)
    mov qword ptr [rsp + 0x48], r12
    mov qword ptr [rsp + 0x50], r13
    mov qword ptr [rsp + 0x30], 0           # iface = NULL
    lea rcx, [rsp + 0x48]                   # &guid
    xor edx, edx
    lea r8, [rsp + 0x30]                    # &iface
    call qword ptr [rbx + 0x140]            # LocateProtocol
    test rax, rax
    jnz .Lusy_zero
    mov rax, qword ptr [rsp + 0x30]
    jmp .Lusy_done

.Lusy_cfgtab:
    # op == 4: walk SystemTable->ConfigurationTable[0..NumberOfTableEntries-1] (24B each)
    mov rcx, qword ptr [rax + 0x68]         # NumberOfTableEntries
    mov rdx, qword ptr [rax + 0x70]         # ConfigurationTable
    test rdx, rdx
    jz .Lusy_zero
    test rcx, rcx
    jz .Lusy_zero
.Lusy_cfg_lp:
    cmp qword ptr [rdx], r12
    jne .Lusy_cfg_nx
    cmp qword ptr [rdx + 8], r13
    jne .Lusy_cfg_nx
    mov rax, qword ptr [rdx + 16]           # VendorTable
    jmp .Lusy_done
.Lusy_cfg_nx:
    add rdx, 24
    dec rcx
    jnz .Lusy_cfg_lp
    jmp .Lusy_zero

.Lusy_wdog:
    # op == 5: BootServices->SetWatchdogTimer(seconds, 0x10000, 0, NULL) == 0
    test r12, r12
    js .Lusy_zero
    mov rcx, r12
    mov edx, 0x10000
    xor r8d, r8d
    xor r9d, r9d
    call qword ptr [rbx + 0x100]            # SetWatchdogTimer
    test rax, rax
    sete al
    movzx eax, al
    jmp .Lusy_done

.Lusy_alloc:
    test r12, r12
    jle .Lusy_zero
    mov qword ptr [rsp + 0x30], 0           # physAddr = 0
    xor ecx, ecx                            # AllocateAnyPages = 0
    mov edx, 2                              # EfiLoaderData = 2
    mov r8, r12                             # pages
    lea r9, [rsp + 0x30]                    # &physAddr
    call qword ptr [rbx + 0x28]             # AllocatePages
    test rax, rax
    jnz .Lusy_zero
    mov rax, qword ptr [rsp + 0x30]
    jmp .Lusy_done

.Lusy_free:
    test r12, r12
    jz .Lusy_zero
    test r13, r13
    jle .Lusy_zero
    mov rcx, r12
    mov rdx, r13
    call qword ptr [rbx + 0x30]             # FreePages
    jmp .Lusy_zero

.Lusy_ebs_map:
    test r12, r12
    jz .Lusy_m1
    cmp r13, 4
    jl .Lusy_m1
    mov qword ptr [rsp + 0x58], r12         # out_ptr
    jmp .Lusy_ebs_go
.Lusy_ebs:
    mov qword ptr [rsp + 0x58], 0           # no output buffer
.Lusy_ebs_go:
    # Step 1: probe GetMemoryMap size
    mov qword ptr [rsp + 0x30], 0           # mapSize = 0
    mov qword ptr [rsp + 0x48], 0           # zero upper 32 bits of descVer
    lea rcx, [rsp + 0x30]
    xor edx, edx
    lea r8, [rsp + 0x38]                    # &mapKey
    lea r9, [rsp + 0x40]                    # &descSize
    lea rax, [rsp + 0x48]
    mov qword ptr [rsp + 0x20], rax         # &descVer
    call qword ptr [rbx + 0x38]             # GetMemoryMap
    mov r12, qword ptr [rsp + 0x30]
    add r12, 4096                           # headroom for allocation + growth
    mov ecx, 2                              # EfiLoaderData
    mov rdx, r12
    lea r8, [rsp + 0x50]                    # &mapBuf
    call qword ptr [rbx + 0x40]             # AllocatePool
    test rax, rax
    jnz .Lusy_done
    mov r13, qword ptr [rsp + 0x50]         # mapBuf
    mov r14d, 2                             # up to 2 ExitBootServices attempts
.Lusy_ebs_try:
    mov qword ptr [rsp + 0x30], r12         # mapSize = allocSize
    mov qword ptr [rsp + 0x48], 0
    lea rcx, [rsp + 0x30]
    mov rdx, r13
    lea r8, [rsp + 0x38]                    # &mapKey
    lea r9, [rsp + 0x40]                    # &descSize
    lea rax, [rsp + 0x48]
    mov qword ptr [rsp + 0x20], rax         # &descVer
    call qword ptr [rbx + 0x38]             # GetMemoryMap
    test rax, rax
    jnz .Lusy_ebs_fail_free
    mov rcx, r15                            # ImageHandle
    mov rdx, qword ptr [rsp + 0x38]         # mapKey
    call qword ptr [rbx + 0xE8]             # ExitBootServices
    test rax, rax
    jz .Lusy_ebs_ok
    dec r14d
    jnz .Lusy_ebs_try
.Lusy_ebs_fail_free:
    mov r12, rax                            # save EFI error status
    mov rcx, r13
    call qword ptr [rbx + 0x48]             # FreePool(mapBuf)
    mov rax, r12
    jmp .Lusy_done
.Lusy_ebs_ok:
    mov r8, qword ptr [rsp + 0x68]          # &uefi_data
    mov qword ptr [r8 + UEFI_DATA_CONOUT], 0
    mov qword ptr [r8 + UEFI_DATA_EXITED], 1
    mov qword ptr [r8 + UEFI_DATA_GOP], 0
    mov rcx, qword ptr [rsp + 0x58]         # out_ptr (NULL for exitBootServices)
    test rcx, rcx
    jz 3f
    mov qword ptr [rcx + 0], r13            # out[0] = mapBuf (never freed)
    mov rax, qword ptr [rsp + 0x30]
    mov qword ptr [rcx + 8], rax            # out[1] = mapSize
    mov rax, qword ptr [rsp + 0x40]
    mov qword ptr [rcx + 16], rax           # out[2] = descSize
    mov eax, dword ptr [rsp + 0x48]
    mov qword ptr [rcx + 24], rax           # out[3] = descVer
3:  xor eax, eax
    jmp .Lusy_done

.Lusy_m1:
    mov rax, -1
    jmp .Lusy_done
.Lusy_zero:
    xor eax, eax
.Lusy_done:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_uefi_sys_end:

# __rt_uefi_time(edi=field: 0=Y, 1=Mo, 2=D, 3=H, 4=Mi, 5=S, 6=atomic all into rsi[0..5], rdx=len) -> rax
.Lrt_uefi_time_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    and rsp, -16
    sub rsp, 64                             # [0..31] shadow, [32..47] EFI_TIME (16B)
    mov r12d, edi
    mov r13, rsi                            # out_ptr (when op == 6)
    mov r14, rdx                            # out_len (when op == 6)
    cmp r12d, 6
    jne 7f
    test r13, r13
    jz .Lut_zero
    cmp r14, 6
    jl .Lut_zero
7:  .byte 0x48, 0x8B, 0x05
    .long 0                                 # mov rax, [rip + UEFI_DATA_SYSTAB]
.Lut_p_systab:
    test rax, rax
    jz .Lut_zero
    mov rbx, qword ptr [rax + 0x58]         # RuntimeServices
    test rbx, rbx
    jz .Lut_zero
    mov qword ptr [rsp + 0x20], 0
    mov qword ptr [rsp + 0x28], 0
    lea rcx, [rsp + 0x20]                   # &time
    xor edx, edx                            # Capabilities = NULL
    call qword ptr [rbx + 0x18]             # RuntimeServices->GetTime
    test rax, rax
    jnz .Lut_zero
    cmp r12d, 6; je 6f
    cmp r12d, 0; je 0f
    cmp r12d, 1; je 1f
    cmp r12d, 2; je 2f
    cmp r12d, 3; je 3f
    cmp r12d, 4; je 4f
    movzx eax, byte ptr [rsp + 0x26]        # Second (+6)
    jmp .Lut_done
0:  movzx eax, word ptr [rsp + 0x20]        # Year (+0)
    jmp .Lut_done
1:  movzx eax, byte ptr [rsp + 0x22]        # Month (+2)
    jmp .Lut_done
2:  movzx eax, byte ptr [rsp + 0x23]        # Day (+3)
    jmp .Lut_done
3:  movzx eax, byte ptr [rsp + 0x24]        # Hour (+4)
    jmp .Lut_done
4:  movzx eax, byte ptr [rsp + 0x25]        # Minute (+5)
    jmp .Lut_done
6:  movzx eax, word ptr [rsp + 0x20]; mov qword ptr [r13 + 0],  rax
    movzx eax, byte ptr [rsp + 0x22]; mov qword ptr [r13 + 8],  rax
    movzx eax, byte ptr [rsp + 0x23]; mov qword ptr [r13 + 16], rax
    movzx eax, byte ptr [rsp + 0x24]; mov qword ptr [r13 + 24], rax
    movzx eax, byte ptr [rsp + 0x25]; mov qword ptr [r13 + 32], rax
    movzx eax, byte ptr [rsp + 0x26]; mov qword ptr [r13 + 40], rax
    mov eax, 1
    jmp .Lut_done
.Lut_zero:
    xor eax, eax
.Lut_done:
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lrt_uefi_time_end:

# __rt_uefi_fs_rw(rdi=path, rsi=arg1, rdx=arg2, ecx=op, r8=offset):
#   0: writeFile(path, data_cstr) -> bool
#   1: removeFile(path) -> bool
#   2: mkdir(path) -> bool
#   3: listDir(path, &out_vec) -> &out_vec
#   4: readFileBytes(path, buf_ptr, cap) -> bytes_read | -1
#   5: writeFileBytes(path, buf_ptr, len) -> bytes_written | -1
#   6: readFileBytesAt(path, buf_ptr, cap, offset=r8) -> bytes_read | -1
.Lrt_uefi_fs_rw_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    and rsp, -16
    sub rsp, 2944                           # [0..31] shadow, [32] arg5, [48..127] locals, [128..1151] path16(1024B), [1152..2175] infoBuf(1024B), [2176..2943] utf8Buf(768B)
    mov qword ptr [rsp + 48], rcx           # op
    mov qword ptr [rsp + 56], rdi           # path
    mov qword ptr [rsp + 64], rsi           # arg1
    mov qword ptr [rsp + 72], rdx           # arg2
    mov qword ptr [rsp + 120], r8           # offset (op == 6)

    # For op == 3 (listDir), clear/free out_vec upfront so error paths still return valid empty Vec
    cmp rcx, 3
    jne .Lufsrw_init
    mov rdi, rsi
    .byte 0xE8; .long 0                     # call HELPER_VEC_FREE
.Lufsrw_p_vfree:

.Lufsrw_init:
    mov r12, qword ptr [rip + .Lufsrw_p_imgh]
.Lufsrw_p_imgh:
    mov rax, qword ptr [rip + .Lufsrw_p_systab]
.Lufsrw_p_systab:
    test r12, r12
    jz .Lufsrw_fail
    test rax, rax
    jz .Lufsrw_fail
    mov rbx, qword ptr [rax + 0x60]         # BootServices
    test rbx, rbx
    jz .Lufsrw_fail
    # HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, &li)
    mov qword ptr [rsp + 80], 0
    mov rcx, r12
    lea rdx, [rip + .Lufsrw_g_li]
    lea r8, [rsp + 80]
    call qword ptr [rbx + 0x98]
    test rax, rax
    jnz .Lufsrw_fail
    mov rax, qword ptr [rsp + 80]
    test rax, rax
    jz .Lufsrw_fail
    mov rcx, qword ptr [rax + 0x18]         # DeviceHandle
    test rcx, rcx
    jz .Lufsrw_fail
    # HandleProtocol(DeviceHandle, SFS_GUID, &sfs)
    mov qword ptr [rsp + 88], 0
    lea rdx, [rip + .Lufsrw_g_sfs]
    lea r8, [rsp + 88]
    call qword ptr [rbx + 0x98]
    test rax, rax
    jnz .Lufsrw_fail
    mov rcx, qword ptr [rsp + 88]
    test rcx, rcx
    jz .Lufsrw_fail
    # sfs->OpenVolume(sfs, &root)
    mov qword ptr [rsp + 96], 0
    lea rdx, [rsp + 96]
    call qword ptr [rcx + 8]
    test rax, rax
    jnz .Lufsrw_fail
    mov r13, qword ptr [rsp + 96]           # r13 = root
    test r13, r13
    jz .Lufsrw_fail

    # Convert path to UTF-16LE at [rsp + 128..1151], replacing '/' with '\'
    mov rsi, qword ptr [rsp + 56]
    lea rdi, [rsp + 128]
    lea rdx, [rsp + 1150]
    UEFI_X64_UTF8_TO_UTF16 1

    mov rax, qword ptr [rsp + 48]           # op
    cmp rax, 0; je .Lufsrw_write
    cmp rax, 1; je .Lufsrw_remove
    cmp rax, 2; je .Lufsrw_mkdir
    cmp rax, 3; je .Lufsrw_listdir
    cmp rax, 4; je .Lufsrw_readb
    cmp rax, 6; je .Lufsrw_readb_at

.Lufsrw_write:
    # op 0 (writeFile): measure cstr_len(arg1) -> [rsp+72]; op 5 (writeFileBytes): [rsp+72] already set
    cmp qword ptr [rsp + 48], 0
    jne .Lufsrw_wr_del
    mov rsi, qword ptr [rsp + 64]
    xor ecx, ecx
2:  cmp byte ptr [rsi + rcx], 0
    je 3f
    inc rcx
    jmp 2b
3:  mov qword ptr [rsp + 72], rcx
.Lufsrw_wr_del:
    # Delete existing file first so overwrite always truncates cleanly on every UEFI FAT driver
    mov qword ptr [rsp + 104], 0
    mov rcx, r13
    lea rdx, [rsp + 104]
    lea r8, [rsp + 128]
    mov r9d, 3                              # READ | WRITE
    mov qword ptr [rsp + 32], 0
    call qword ptr [r13 + 8]                # root->Open
    test rax, rax
    jnz .Lufsrw_wr_create
    mov rcx, qword ptr [rsp + 104]
    test rcx, rcx
    jz .Lufsrw_wr_create
    call qword ptr [rcx + 0x18]             # file->Delete (also closes handle)
.Lufsrw_wr_create:
    mov qword ptr [rsp + 104], 0
    mov rcx, r13
    lea rdx, [rsp + 104]
    lea r8, [rsp + 128]
    mov rax, 0x8000000000000003             # CREATE | WRITE | READ
    mov r9, rax
    mov qword ptr [rsp + 32], 0
    call qword ptr [r13 + 8]                # root->Open
    test rax, rax
    jnz .Lufsrw_close_root_fail
    mov r14, qword ptr [rsp + 104]          # r14 = file
    test r14, r14
    jz .Lufsrw_close_root_fail
    mov rax, qword ptr [rsp + 72]           # len
    mov qword ptr [rsp + 112], rax          # ioSize = len
    test rax, rax
    jz .Lufsrw_wr_flush
    mov rcx, r14
    lea rdx, [rsp + 112]                    # &ioSize
    mov r8, qword ptr [rsp + 64]            # data ptr
    call qword ptr [r14 + 0x28]             # file->Write
    test rax, rax
    jnz .Lufsrw_close_both_fail
.Lufsrw_wr_flush:
    mov rcx, r14; call qword ptr [r14 + 0x50] # file->Flush
    test rax, rax
    jnz .Lufsrw_close_both_fail
    mov rcx, r14; call qword ptr [r14 + 0x10] # file->Close
    mov rcx, r13; call qword ptr [r13 + 0x10] # root->Close
    cmp qword ptr [rsp + 48], 0
    jne 4f
    mov eax, 1                              # writeFile -> true
    jmp .Lufsrw_ret
4:  mov rax, qword ptr [rsp + 112]          # writeFileBytes -> bytes written
    jmp .Lufsrw_ret

.Lufsrw_remove:
    mov qword ptr [rsp + 104], 0
    mov rcx, r13
    lea rdx, [rsp + 104]
    lea r8, [rsp + 128]
    mov r9d, 3                              # READ | WRITE
    mov qword ptr [rsp + 32], 0
    call qword ptr [r13 + 8]                # root->Open
    test rax, rax
    jnz .Lufsrw_close_root_fail
    mov r14, qword ptr [rsp + 104]
    test r14, r14
    jz .Lufsrw_close_root_fail
    mov rcx, r14
    call qword ptr [r14 + 0x18]             # file->Delete (always closes file!)
    mov r15, rax                            # save delete status
    mov rcx, r13; call qword ptr [r13 + 0x10] # root->Close
    test r15, r15
    sete al
    movzx eax, al
    jmp .Lufsrw_ret

.Lufsrw_mkdir:
    mov qword ptr [rsp + 104], 0
    mov rcx, r13
    lea rdx, [rsp + 104]
    lea r8, [rsp + 128]
    mov rax, 0x8000000000000003             # CREATE | WRITE | READ
    mov r9, rax
    mov qword ptr [rsp + 32], 0x10          # EFI_FILE_DIRECTORY
    call qword ptr [r13 + 8]                # root->Open
    test rax, rax
    jnz .Lufsrw_close_root_fail
    mov r14, qword ptr [rsp + 104]
    test r14, r14
    jz .Lufsrw_close_root_fail
    mov rcx, r14; call qword ptr [r14 + 0x10]
    mov rcx, r13; call qword ptr [r13 + 0x10]
    mov eax, 1
    jmp .Lufsrw_ret

.Lufsrw_readb_at:
    cmp qword ptr [rsp + 120], 0
    jl .Lufsrw_close_root_fail
.Lufsrw_readb:
    mov qword ptr [rsp + 104], 0
    mov rcx, r13
    lea rdx, [rsp + 104]
    lea r8, [rsp + 128]
    mov r9d, 1                              # READ
    mov qword ptr [rsp + 32], 0
    call qword ptr [r13 + 8]                # root->Open
    test rax, rax
    jnz .Lufsrw_close_root_fail
    mov r14, qword ptr [rsp + 104]
    test r14, r14
    jz .Lufsrw_close_root_fail
    cmp qword ptr [rsp + 48], 6
    jne 50f
    mov rcx, r14
    mov rdx, qword ptr [rsp + 120]          # offset
    call qword ptr [r14 + 0x38]             # file->SetPosition(file, offset)
    test rax, rax
    jnz .Lufsrw_close_both_fail
50: mov rax, qword ptr [rsp + 72]           # cap
    test rax, rax
    js .Lufsrw_close_both_fail
    mov qword ptr [rsp + 112], rax
    jz 5f
    mov rcx, r14
    lea rdx, [rsp + 112]
    mov r8, qword ptr [rsp + 64]            # buf ptr
    call qword ptr [r14 + 0x20]             # file->Read
    test rax, rax
    jnz .Lufsrw_close_both_fail
5:  mov rcx, r14; call qword ptr [r14 + 0x10]
    mov rcx, r13; call qword ptr [r13 + 0x10]
    mov rax, qword ptr [rsp + 112]          # bytes read
    jmp .Lufsrw_ret

.Lufsrw_listdir:
    # If path16 is "" or "\", iterate root directly; else Open dir
    mov r14, r13                            # dir = root
    movzx eax, word ptr [rsp + 128]
    test eax, eax
    jz .Lufsrw_ld_rewind
    cmp eax, 92                             # '\'
    jne .Lufsrw_ld_open
    cmp word ptr [rsp + 130], 0
    je .Lufsrw_ld_rewind
.Lufsrw_ld_open:
    mov qword ptr [rsp + 104], 0
    mov rcx, r13
    lea rdx, [rsp + 104]
    lea r8, [rsp + 128]
    mov r9d, 1                              # READ
    mov qword ptr [rsp + 32], 0
    call qword ptr [r13 + 8]
    test rax, rax
    jnz .Lufsrw_close_root_fail
    mov r14, qword ptr [rsp + 104]
    test r14, r14
    jz .Lufsrw_close_root_fail
.Lufsrw_ld_rewind:
    mov rcx, r14
    xor edx, edx
    call qword ptr [r14 + 0x38]             # dir->SetPosition(dir, 0)
.Lufsrw_ld_loop:
    mov qword ptr [rsp + 112], 1024
    mov rcx, r14
    lea rdx, [rsp + 112]
    lea r8, [rsp + 1152]                    # infoBuf (1024B)
    call qword ptr [r14 + 0x20]             # dir->Read
    test rax, rax
    jnz .Lufsrw_ld_done
    cmp qword ptr [rsp + 112], 0
    je .Lufsrw_ld_done
    # EFI_FILE_INFO.FileName starts at +0x50 (rsp + 1152 + 80 = rsp + 1232)
    lea rsi, [rsp + 1232]
    movzx eax, word ptr [rsi]
    test eax, eax
    jz .Lufsrw_ld_loop
    cmp eax, '.'
    jne .Lufsrw_ld_dec
    movzx ecx, word ptr [rsi + 2]
    test ecx, ecx
    jz .Lufsrw_ld_loop                      # skip "."
    cmp ecx, '.'
    jne .Lufsrw_ld_dec
    cmp word ptr [rsi + 4], 0
    je .Lufsrw_ld_loop                      # skip ".."
.Lufsrw_ld_dec:
    # UTF-16LE -> UTF-8 into [rsp + 2176..2943] (768B, joins surrogate pairs)
    mov ecx, 512
    lea rdi, [rsp + 2176]
    lea rdx, [rsp + 2943]
    UEFI_X64_UTF16_TO_UTF8
    lea rax, [rsp + 2176]
    sub rdi, rax                            # utf8_len
    lea r15, [rdi + 1]                      # alloc_len (with NUL)
    mov rdi, r15
    .byte 0xE8; .long 0                     # call HELPER_STR_ALLOC
.Lufsrw_p_salloc:
    mov r12, rax                            # new str ptr
    cld
    mov rdi, r12
    lea rsi, [rsp + 2176]
    mov rcx, r15
    rep movsb
    mov rdi, qword ptr [rsp + 64]           # &out_vec
    mov rsi, r12                            # str ptr
    mov edx, 8                              # elem_size = 8
    .byte 0xE8; .long 0                     # call HELPER_VEC_PUSH
.Lufsrw_p_vpush:
    jmp .Lufsrw_ld_loop
.Lufsrw_ld_done:
    cmp r14, r13
    je 6f
    mov rcx, r14; call qword ptr [r14 + 0x10]
6:  mov rcx, r13; call qword ptr [r13 + 0x10]
    mov rax, qword ptr [rsp + 64]           # return &out_vec
    jmp .Lufsrw_ret

.Lufsrw_close_both_fail:
    mov rcx, r14; call qword ptr [r14 + 0x10]
.Lufsrw_close_root_fail:
    mov rcx, r13; call qword ptr [r13 + 0x10]
.Lufsrw_fail:
    mov rcx, qword ptr [rsp + 48]
    cmp rcx, 3
    je 7f
    cmp rcx, 4
    jae 8f
    xor eax, eax                            # false for writeFile/removeFile/mkdir
    jmp .Lufsrw_ret
7:  mov rax, qword ptr [rsp + 64]           # &out_vec for listDir
    jmp .Lufsrw_ret
8:  mov rax, -1                             # -1 for readFileBytes/writeFileBytes
.Lufsrw_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Lufsrw_g_li:
    .long 0x5B1B31A1; .word 0x9562, 0x11D2; .byte 0x8E, 0x3F, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lufsrw_g_sfs:
    .long 0x964E5B22; .word 0x6459, 0x11D2; .byte 0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B
.Lrt_uefi_fs_rw_end:

# __rt_uefi_var(rdi=name, rsi=arg1, edx=op):
#   0: getVar(name, &out_opt) -> &out_opt
#   1: setVar(name, val) -> bool
#   2: deleteVar(name) -> bool
#   3: secureBoot() -> bool
.Lrt_uefi_var_start:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    and rsp, -16
    sub rsp, 1152                           # [0..31] shadow, [32] arg5, [48]=op, [56]=arg1, [64]=sz, [72]=buf/byte, [128..1151]=name16(1024B)
    mov qword ptr [rsp + 48], rdx           # op
    mov qword ptr [rsp + 56], rsi           # arg1
    .byte 0x48, 0x8B, 0x05
    .long 0                                 # mov rax, [rip + UEFI_DATA_SYSTAB]
.Luvr_p_systab:
    test rax, rax
    jz .Luvr_fail
    mov r12, qword ptr [rax + 0x58]         # RuntimeServices
    mov rbx, qword ptr [rax + 0x60]         # BootServices
    test r12, r12
    jz .Luvr_fail

    cmp qword ptr [rsp + 48], 3
    jne .Luvr_conv_name
    # op 3: secureBoot() -> GetVariable(L"SecureBoot", EFI_GLOBAL_VARIABLE_GUID, NULL, &sz(1), &val)
    mov qword ptr [rsp + 64], 1
    mov qword ptr [rsp + 72], 0
    lea rcx, [rip + .Luvr_s_sb]
    lea rdx, [rip + .Luvr_g_global]
    xor r8d, r8d
    lea r9, [rsp + 64]
    lea rax, [rsp + 72]
    mov qword ptr [rsp + 32], rax
    call qword ptr [r12 + 0x48]             # RuntimeServices->GetVariable
    test rax, rax
    jnz .Luvr_fail
    xor eax, eax
    cmp byte ptr [rsp + 72], 1
    sete al
    jmp .Luvr_ret

.Luvr_conv_name:
    mov rsi, rdi
    lea rdi, [rsp + 128]
    lea rdx, [rsp + 1150]
    UEFI_X64_UTF8_TO_UTF16 0

    mov rax, qword ptr [rsp + 48]
    cmp rax, 0; je .Luvr_get
    cmp rax, 1; je .Luvr_set

    # op 2: deleteVar(name) -> SetVariable(name16, LUMA_GUID, 0, 0, NULL)
    lea rcx, [rsp + 128]
    lea rdx, [rip + .Luvr_g_luma]
    xor r8d, r8d
    xor r9d, r9d
    mov qword ptr [rsp + 32], 0
    call qword ptr [r12 + 0x58]             # RuntimeServices->SetVariable
    test rax, rax
    sete al
    movzx eax, al
    jmp .Luvr_ret

.Luvr_set:
    # op 1: setVar(name, val) -> SetVariable(name16, LUMA_GUID, 7, max(1, len), data)
    mov rsi, qword ptr [rsp + 56]           # val
    xor ecx, ecx
3:  cmp byte ptr [rsi + rcx], 0
    je 4f
    inc rcx
    jmp 3b
4:  mov qword ptr [rsp + 72], 0             # 1-byte NUL fallback when val is ""
    test rcx, rcx
    jnz 5f
    mov ecx, 1
    lea rsi, [rsp + 72]
5:  mov r9, rcx                             # DataSize
    mov qword ptr [rsp + 32], rsi           # Data
    lea rcx, [rsp + 128]
    lea rdx, [rip + .Luvr_g_luma]
    mov r8d, 7                              # NV | BS | RT
    call qword ptr [r12 + 0x58]             # RuntimeServices->SetVariable
    test rax, rax
    sete al
    movzx eax, al
    jmp .Luvr_ret

.Luvr_get:
    # op 0: getVar(name, &out_opt) -> string arena (fallible, works even post-EBS if fits in BSS slab)
    mov qword ptr [rsp + 64], 0
    lea rcx, [rsp + 128]
    lea rdx, [rip + .Luvr_g_luma]
    xor r8d, r8d
    lea r9, [rsp + 64]
    mov qword ptr [rsp + 32], 0
    call qword ptr [r12 + 0x48]             # GetVariable probe size
    test rax, rax
    jz 6f
    mov rcx, 0x8000000000000005             # EFI_BUFFER_TOO_SMALL
    cmp rax, rcx
    jne .Luvr_fail
6:  mov r13, qword ptr [rsp + 64]           # dataSize
    test r13, r13
    js .Luvr_fail
    lea rdi, [r13 + 1]
    .byte 0xE8; .long 0                     # call HELPER_UEFI_TRY_ALLOC
.Luvr_p_talloc:
    test rax, rax
    jz .Luvr_fail
    mov r14, rax
    test r13, r13
    jz 7f
    lea rcx, [rsp + 128]
    lea rdx, [rip + .Luvr_g_luma]
    xor r8d, r8d
    lea r9, [rsp + 64]
    mov qword ptr [rsp + 32], r14
    call qword ptr [r12 + 0x48]             # GetVariable read data
    test rax, rax
    jnz .Luvr_fail
7:  mov rax, qword ptr [rsp + 64]
    mov byte ptr [r14 + rax], 0
    mov rax, qword ptr [rsp + 56]           # out_opt
    mov qword ptr [rax], 1
    mov qword ptr [rax + 8], r14
    jmp .Luvr_ret

.Luvr_fail:
    cmp qword ptr [rsp + 48], 0
    jne 8f
    mov rax, qword ptr [rsp + 56]
    mov qword ptr [rax], 0
    mov qword ptr [rax + 8], 0
    jmp .Luvr_ret
8:  xor eax, eax
.Luvr_ret:
    lea rsp, [rbp - 32]
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.Luvr_g_luma:
    .long 0x4C756D61; .word 0x5545, 0x4649; .byte 0x8A, 0x10, 0x4C, 0x55, 0x4D, 0x41, 0x56, 0x31
.Luvr_g_global:
    .long 0x8BE4DF61; .word 0x93CA, 0x11D2; .byte 0xAA, 0x0D, 0x00, 0xE0, 0x98, 0x03, 0x2B, 0x8C
.Luvr_s_sb:
    .word 'S','e','c','u','r','e','B','o','o','t',0
.Lrt_uefi_var_end:

.Lrt_uefi_print_cstr_start:
    mov rsi, rdi
    xor edx, edx
1:  cmp byte ptr [rsi + rdx], 0
    je 2f
    inc rdx
    jmp 1b
2:  .byte 0xE9
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lupc_p_write:
.Lrt_uefi_print_cstr_end:

.Lrt_uefi_print_nl_start:
    lea rsi, [rip + 1f]
    mov edx, 1
    .byte 0xE9
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lupnl_p_write:
1:  .byte 10
.Lrt_uefi_print_nl_end:

.Lrt_uefi_print_i64_start:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov rax, rdi
    lea rcx, [rbp - 1]
    xor r8d, r8d
    test rax, rax
    jns 1f
    mov r8d, 1
    neg rax
1:  test rax, rax
    jnz 2f
    mov byte ptr [rcx], '0'
    dec rcx
    jmp 3f
2:  xor edx, edx
    mov r9, 10
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 2b
3:  test r8d, r8d
    jz 4f
    mov byte ptr [rcx], '-'
    dec rcx
4:  inc rcx
    lea rdx, [rbp]
    sub rdx, rcx
    mov rsi, rcx
    .byte 0xE8
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lupi_p_write:
    leave
    ret
.Lrt_uefi_print_i64_end:

.Lrt_uefi_print_bool_start:
    lea rsi, [rip + 1f]
    mov edx, 4
    test rdi, rdi
    jnz 2f
    lea rsi, [rip + 3f]
    mov edx, 5
2:  .byte 0xE9
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lupb_p_write:
1:  .ascii "true"
3:  .ascii "false"
.Lrt_uefi_print_bool_end:

.Lrt_uefi_print_u64_start:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov rax, rdi
    lea rcx, [rbp - 1]
    mov r9d, 10
1:  xor edx, edx
    div r9
    add dl, '0'
    mov byte ptr [rcx], dl
    dec rcx
    test rax, rax
    jnz 1b
    inc rcx
    lea rdx, [rbp]
    sub rdx, rcx
    mov rsi, rcx
    .byte 0xE8
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lupu_p_write:
    leave
    ret
.Lrt_uefi_print_u64_end:

# UEFI runtime trap: prints the same located error via ConOut and returns EFI_ABORTED cleanly.
.Lrt_uefi_trap_start:
    cld
    and rsp, -16
    sub rsp, 0x1100
    mov r12d, edi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov rdi, rsp
    lea rsi, [rip + .Lutr_s_err]
    call .Lutr_cat
    mov ecx, r12d
    shr ecx, TRAP_KIND_SHIFT
    jz 2f
1:  lodsb
    test al, al
    jnz 1b
    loop 1b
2:  call .Lutr_cat
    mov eax, r12d
    shr eax, TRAP_KIND_SHIFT
    cmp eax, TRAP_INDEX - 1
    jne 3f
    lea rsi, [rip + .Lutr_s_ix1]
    call .Lutr_cat
    mov rax, r14
    call .Lutr_num
    call .Lutr_cat
    mov rax, r15
    call .Lutr_num
    call .Lutr_cat
3:  lea rsi, [rip + .Lutr_s_at]
    test r12d, TRAP_REL_FLAG
    jz 4f
    lea rsi, [rip + .Lutr_s_fn]
    call .Lutr_cat
    mov rsi, rbx
    call .Lutr_cat
    lea rsi, [rip + .Lutr_s_def]
4:  call .Lutr_cat
    lea rsi, [rip + .Lutr_path_end] # patched to the source path string in rodata
.Lutr_path_end:
    call .Lutr_cat
    mov al, ':'
    stosb
    mov eax, r12d
    shr eax, 12
    and eax, TRAP_LINE_MAX
    call .Lutr_num
    mov al, ')'
    test r12d, TRAP_REL_FLAG
    jnz 5f
    mov al, ':'
    stosb
    mov eax, r12d
    and eax, 4095
    call .Lutr_num
    jmp 6f
5:  stosb
6:  mov al, 10
    stosb
    mov rdx, rdi
    mov rsi, rsp
    sub rdx, rsi
    .byte 0xE8
    .long 0                         # patched to HELPER_UEFI_WRITE
.Lutr_p_write:
    UEFI_X64_ABORT_EXIT .Lutr_p_data
.Lutr_cat:
    lodsb
    test al, al
    jz 9f
    stosb
    jmp .Lutr_cat
.Lutr_num:
    test rax, rax
    jns 7f
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax
7:  xor ecx, ecx
    mov r8d, 10
8:  xor edx, edx
    div r8
    push rdx
    inc ecx
    test rax, rax
    jnz 8b
1:  pop rax
    add al, '0'
    stosb
    loop 1b
9:  ret
.Lutr_s_err:   .asciz "error: "
               .asciz "integer overflow"
               .asciz "index out of bounds"
               .asciz "division by zero"
               .asciz "shift amount out of range"
.Lutr_s_ix1:   .asciz " (index "
               .asciz ", length "
               .asciz ")"
.Lutr_s_at:    .asciz " at "
.Lutr_s_fn:    .asciz " in function '"
.Lutr_s_def:   .asciz "' (defined at "
.Lrt_uefi_trap_end:

# --- Startup argc/argv/envp capture (Linux & macOS x86_64) ---
.Lrt_os_save_lin_start:
.Losl_bss:
    lea rax, [rip + 0]
    mov rcx, qword ptr [rsp]
    mov qword ptr [rax], rcx
    lea rdx, [rsp + 8]
    mov qword ptr [rax + 8], rdx
    lea rdx, [rdx + rcx * 8 + 8]
    mov qword ptr [rax + 16], rdx
.Lrt_os_save_lin_end:

.Lrt_os_save_mac_start:
    mov edi, edi
.Losm_bss:
    lea rax, [rip + 0]
    mov qword ptr [rax], rdi
    mov qword ptr [rax + 8], rsi
    mov qword ptr [rax + 16], rdx
.Lrt_os_save_mac_end:

# --- Windows x86_64 Console Runtime Helpers (Win64 ABI via kernel32.dll IAT) ---
# __rt_win_write(rsi=buf, rdx=len) -> writes to STD_OUTPUT_HANDLE (-11)
.Lrt_win_write_start:
    push rbp
    mov rbp, rsp
    push rsi
    push rdx
    and rsp, -16
    sub rsp, 48
    mov ecx, -11
    .byte 0xFF, 0x15
    .long 0
.Lww_p_gsh:
    mov rcx, rax
    mov rdx, qword ptr [rbp - 8]
    mov r8,  qword ptr [rbp - 16]
    lea r9, [rsp + 40]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lww_p_wf:
    mov rsp, rbp
    pop rbp
    ret
.Lrt_win_write_end:

# __rt_win_panic(rdi=msg_cstr): prints "error: panic: <msg>\n" to stderr (-12) and ExitProcess(101)
.Lrt_win_panic_start:
    cld
    and rsp, -16
    sub rsp, 0xF00                          # < 4096B (safe without Windows _chkstk guard probe)
    mov r12, rdi
    mov rdi, rsp
    lea rsi, [rip + .Lwpn_pref]
1:  lodsb
    test al, al
    jz 2f
    stosb
    jmp 1b
2:  mov rsi, r12
    mov ecx, 0xE80
3:  lodsb
    test al, al
    jz 4f
    stosb
    dec ecx
    jnz 3b
4:  mov al, 10
    stosb
    mov r13, rdi
    sub r13, rsp                        # len
    mov r14, rsp                        # buf
    sub rsp, 48
    mov ecx, -12                        # STD_ERROR_HANDLE
    .byte 0xFF, 0x15
    .long 0
.Lwpn_p_gsh:
    mov rcx, rax
    mov rdx, r14
    mov r8, r13
    lea r9, [rsp + 40]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lwpn_p_wf:
    mov ecx, 101
    .byte 0xFF, 0x15
    .long 0
.Lwpn_p_exit:
.Lwpn_pref: .asciz "error: panic: "
.Lrt_win_panic_end:

# __rt_win_trap(edi=packed, rdx=idx, rcx=len, r8=fn_name, r9=path): prints located trap to stderr and ExitProcess(101)
.Lrt_win_trap_start:
    cld
    and rsp, -16
    sub rsp, 0xF00                          # < 4096B (safe without Windows _chkstk guard probe)
    mov r12d, edi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov rdi, rsp
    lea rsi, [rip + .Lwtr_s_err]
    call .Lwtr_cat
    mov ecx, r12d
    shr ecx, TRAP_KIND_SHIFT
    jz 2f
1:  lodsb
    test al, al
    jnz 1b
    loop 1b
2:  call .Lwtr_cat
    mov eax, r12d
    shr eax, TRAP_KIND_SHIFT
    cmp eax, TRAP_INDEX - 1
    jne 3f
    lea rsi, [rip + .Lwtr_s_ix1]
    call .Lwtr_cat
    mov rax, r14
    call .Lwtr_num
    call .Lwtr_cat
    mov rax, r15
    call .Lwtr_num
    call .Lwtr_cat
3:  lea rsi, [rip + .Lwtr_s_at]
    test r12d, TRAP_REL_FLAG
    jz 4f
    lea rsi, [rip + .Lwtr_s_fn]
    call .Lwtr_cat
    mov rsi, rbx
    call .Lwtr_cat
    lea rsi, [rip + .Lwtr_s_def]
4:  call .Lwtr_cat
    lea rsi, [rip + .Lwtr_path_end]
.Lwtr_path_end:
    call .Lwtr_cat
    mov al, ':'
    stosb
    mov eax, r12d
    shr eax, 12
    and eax, TRAP_LINE_MAX
    call .Lwtr_num
    mov al, ')'
    test r12d, TRAP_REL_FLAG
    jnz 5f
    mov al, ':'
    stosb
    mov eax, r12d
    and eax, 4095
    call .Lwtr_num
    jmp 6f
5:  stosb
6:  mov al, 10
    stosb
    mov r13, rdi
    sub r13, rsp
    mov r14, rsp
    sub rsp, 48
    mov ecx, -12
    .byte 0xFF, 0x15
    .long 0
.Lwtr_p_gsh:
    mov rcx, rax
    mov rdx, r14
    mov r8, r13
    lea r9, [rsp + 40]
    mov qword ptr [rsp + 32], 0
    .byte 0xFF, 0x15
    .long 0
.Lwtr_p_wf:
    mov ecx, 101
    .byte 0xFF, 0x15
    .long 0
.Lwtr_p_exit:
.Lwtr_cat:
    lodsb
    test al, al
    jz 9f
    stosb
    jmp .Lwtr_cat
.Lwtr_num:
    test rax, rax
    jns 7f
    mov byte ptr [rdi], '-'
    inc rdi
    neg rax
7:  xor ecx, ecx
    mov r8d, 10
8:  xor edx, edx
    div r8
    push rdx
    inc ecx
    test rax, rax
    jnz 8b
1:  pop rax
    add al, '0'
    stosb
    loop 1b
9:  ret
.Lwtr_s_err:   .asciz "error: "
               .asciz "integer overflow"
               .asciz "index out of bounds"
               .asciz "division by zero"
               .asciz "shift amount out of range"
.Lwtr_s_ix1:   .asciz " (index "
               .asciz ", length "
               .asciz ")"
.Lwtr_s_at:    .asciz " at "
.Lwtr_s_fn:    .asciz " in function '"
.Lwtr_s_def:   .asciz "' (defined at "
.Lrt_win_trap_end:

