# Host output files. Every backend uses the same write, close and cleanup
# rules, including native ARM64 hosts via the assembly translator.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT

.macro rf_call name
    call sys_\name
.endm

.global replace_existing_file
replace_existing_file:
.include "compiler/project/replace_source.inc"

# rdi = path, rsi = data, rdx = length, rcx = creation mode.
# A temporary executable must never replace a pre-existing path.
.global write_new_file
write_new_file:
    xor r8d, r8d
    jmp .Loutput_begin

.global write_entire_file
write_entire_file:
    mov r8d, 1
.Loutput_begin:
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15d, r8d
    mov ebx, ecx
.if HOST_WIN64 == 0
    test r15d, r15d; jz .Loutput_create
    lea rsi, [rip + .Loutput_null]
    call cstr_eq
    test eax, eax; jz .Loutput_create
    # Open the sink directly without creating, removing or renaming it.
    mov rdi, r12; mov esi, 1; xor edx, edx
    call sys_open
    test eax, eax; js .Loutput_failed
    xor r12d, r12d
    jmp .Loutput_fd
.endif
.Loutput_create:
    mov rdi, r12; mov esi, O_WCX; mov edx, ebx
    call sys_open
    test eax, eax; jns .Loutput_fd
    test r15d, r15d; jz .Loutput_failed
    mov rdi, r12; mov rsi, r13; mov rdx, r14
    call replace_existing_file
    test rax, rax; js .Loutput_return       # preserve ETXTBSY for the retry loop
    jmp .Loutput_ok

.Loutput_fd:
    mov ebx, eax
.Loutput_loop:
    test r14, r14; jz .Loutput_close
    mov edi, ebx; mov rsi, r13; mov rdx, r14
    call sys_write
    test rax, rax; jle .Loutput_abort
    add r13, rax
    sub r14, rax
    jmp .Loutput_loop
.Loutput_close:
    mov edi, ebx
    call sys_close
    test eax, eax; jnz .Loutput_cleanup
.Loutput_ok:
    xor eax, eax
    jmp .Loutput_return
.Loutput_abort:
    mov edi, ebx
    call sys_close
.Loutput_cleanup:
    test r12, r12; jz .Loutput_failed
    mov rdi, r12
    call sys_unlink
.Loutput_failed:
    mov rax, -1
.Loutput_return:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

SEC_RODATA
.Loutput_null: .asciz "/dev/null"
