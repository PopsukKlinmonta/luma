# compiler/sema/modules/libc_ext.inc - C and POSIX functions built into Luma
# Called only after every other lookup failed, so user functions, imports and
# explicit extern declarations take precedence. A hit registers the same
# symbol that an extern "C" declaration in the calling module would create;
# argument checks, the unsafe rule and the C calling convention follow from it.

# sema_libc_builtin(r14 = name, r15 = length, r12 = call node)
# -> rax = function index, or -1
sema_libc_builtin:
    push rbx
    push r13
    push rbp
    lea rbx, [rip + .Llxs_table]
1:  movzx eax, byte ptr [rbx]
    cmp eax, 255
    je .Llxs_none
    movzx ecx, byte ptr [rbx + 2]           # name length
    movzx eax, byte ptr [rbx + 4]           # parameters
    lea r13, [rbx + rax + 5]                # name
    lea rbp, [r13 + rcx]                    # next entry
    cmp rcx, r15
    jne 2f
    mov rdi, r14
    mov rsi, r15
    mov rdx, r13
    call slice_eq
    test eax, eax
    jnz 3f
2:  mov rbx, rbp
    jmp 1b
3:  mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_X86_64
    je 4f
    cmp rax, TARGET_OBJ
    je 4f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Llxs_title]
    lea rcx, [rip + .Llxs_cause]
    lea r8, [rip + .Llxs_help]
    xor r9d, r9d
    call diag_report_fn
4:  # NODE_FN without a body
    mov edi, NODE_FN
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov rbp, rdx
    push rax
    mov dword ptr [rbp + NODE_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE
    mov qword ptr [rbp + NODE_OFF_A], -1
    mov qword ptr [rbp + NODE_OFF_B], -1
    movzx eax, byte ptr [rbx + 3]
    mov qword ptr [rbp + NODE_OFF_C], rax
    movzx eax, byte ptr [rbx + 4]
    mov dword ptr [rbp + NODE_OFF_EXTRA], eax

    mov rax, qword ptr [rip + g_fn_count]
    cmp rax, FN_MAX - 1
    jae .Lsema_full
    push rax
    mov dword ptr [rbp + NODE_OFF_SYM], eax
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    push rax
    mov qword ptr [rax + FN_OFF_NAME_PTR], r13
    mov dword ptr [rax + FN_OFF_NAME_LEN], r15d
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    mov dword ptr [rax + FN_OFF_DEF_TOK], ecx
    mov rcx, qword ptr [rsp + 16]
    mov dword ptr [rax + FN_OFF_NODE], ecx
    movzx ecx, byte ptr [rbx + 3]
    mov dword ptr [rax + FN_OFF_RET_TYPE], ecx
    movzx ecx, byte ptr [rbx + 4]
    mov dword ptr [rax + FN_OFF_NPARAMS], ecx
    mov dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE
    mov qword ptr [rax + FN_OFF_PTYPES], 0
    mov dword ptr [rax + FN_OFF_CODE_OFF], 0
    # FRAME has no other use for a function without a body: section + 1, with
    # bit 16 set when linked programs use the native code too.
    movzx ecx, byte ptr [rbx + 1]
    movzx edx, byte ptr [rbx]
    and edx, 1
    shl edx, 16
    or ecx, edx
    mov dword ptr [rax + FN_OFF_FRAME], ecx
    mov dword ptr [rax + FN_OFF_VMETA], 0
    mov rcx, qword ptr [rip + g_cur_mod]
    mov word ptr [rax + FN_OFF_MOD], cx
    mov qword ptr [rip + g_libc_used], 1
    test byte ptr [rbx], 2
    jz 5f
    mov qword ptr [rip + g_libc_ssl], 1

5:  # Parameters: r13d = number, rbp = where the next index goes
    add rbp, NODE_OFF_A
    xor r13d, r13d
6:  movzx eax, byte ptr [rbx + 4]
    cmp r13d, eax
    jae 8f
    mov edi, NODE_PARAM
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    test r13d, r13d
    jnz 7f
    mov qword ptr [rbp], rax                # first parameter: 64-bit field
    jmp 71f
7:  mov dword ptr [rbp], eax
71: lea rbp, [rdx + NODE_OFF_NEXT]
    lea rcx, [rbx + r13]
    movzx eax, byte ptr [rcx + 5]
    mov dword ptr [rdx + NODE_OFF_TYPE], eax
    mov rcx, qword ptr [rsp]
    add rcx, r13
    mov byte ptr [rcx + FN_OFF_PTYPES], al
    inc r13d
    jmp 6b
8:  inc qword ptr [rip + g_fn_count]
    add rsp, 8
    pop rax
    add rsp, 8
    jmp .Llxs_ret
.Llxs_none:
    mov rax, -1
.Llxs_ret:
    pop rbp
    pop r13
    pop rbx
    ret
