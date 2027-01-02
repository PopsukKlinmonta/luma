# compiler/sema/modules/builtins_uefi.inc — Builtins: uefi & shared type-error helpers
# --- Built-in "uefi" module type checking ---
.Lsbu_check_uefi:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_UEFI;       je 1f
    cmp rax, TARGET_UEFI_ARM64; je 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_uefi_title]
    lea rcx, [rip + .Le_uefi_cause]
    lea r8, [rip + .Le_uefi_help]
    xor r9d, r9d
    call diag_report_fn
1:  ret

# uefi.arch() / uefi.vendor(): str
.Lsbu_str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_STR
    jmp .Lse_ret

# uefi.specMajor() / specMinor() / firmwareRev() / memoryBytes(): i64
.Lsbu_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# unsafe { uefi.systemTable() / uefi.imageHandle() }: i64
.Lsbu_unsafe_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    call sema_err_unsafe
1:  cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# uefi.clear() / reboot() / shutdown(): void
.Lsbu_void_0:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.sleepMs(ms: i64): void
.Lsbu_void_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.enableCursor(visible: bool): void
.Lsbu_void_bool:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_BOOL; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.setColor(fg: i64, bg: i64) / setCursor(col: i64, row: i64): void
.Lsbu_void_2i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.fileExists(path: str): bool
.Lsbu_bool_str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# uefi.fileSize(path: str): i64
.Lsbu_i64_str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# uefi.readFile(path: str): str?
.Lsbu_optstr_str:
    call .Lsbu_check_uefi
    mov r15d, TY_OPT_BASE + TY_STR
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# uefi.bootImage(path: str, cmdline: str): i64
.Lsbu_i64_2str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# Helper: require unsafe { ... } for low-level UEFI operations
.Lsbu_req_unsafe:
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    call sema_err_unsafe
1:  ret

# uefi.gopFillRect(x, y, w, h, rgb): void
.Lsbu_void_5i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 5; jne .Lse_arity_err_bi
    mov rbx, r14
    mov r15d, 5
1:  mov rdi, rbx; call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    dec r15d; jz 2f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  mov eax, TY_VOID
    jmp .Lse_ret

# unsafe { uefi.allocatePages(pages: i64): i64 }
.Lsbu_unsafe_i64_1i64:
    call .Lsbu_check_uefi
    call .Lsbu_req_unsafe
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# unsafe { uefi.freePages(addr: i64, pages: i64): void }
.Lsbu_unsafe_void_2i64:
    call .Lsbu_check_uefi
    call .Lsbu_req_unsafe
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# unsafe { uefi.locateProtocol(guidLo: i64, guidHi: i64): i64 }
# unsafe { uefi.configTable(guidLo: i64, guidHi: i64): i64 }
.Lsbu_unsafe_i64_2i64:
    call .Lsbu_check_uefi
    call .Lsbu_req_unsafe
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# uefi.secureBoot(): bool
.Lsbu_bool_0:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_BOOL
    jmp .Lse_ret

# uefi.gopSetMode(mode: i64): bool / uefi.setWatchdog(seconds: i64): bool
.Lsbu_bool_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# uefi.gopModeWidth(mode: i64): i64 / uefi.gopModeHeight(mode: i64): i64
.Lsbu_i64_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# uefi.writeFile(path: str, data: str): bool / uefi.setVar(name: str, val: str): bool
.Lsbu_bool_2str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# uefi.listDir(path: str): Vec<str>
.Lsbu_list_dir:
    call .Lsbu_check_uefi
    mov r15d, TY_VEC_BASE + TY_STR
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# uefi.time(out: i64[]): bool — atomic RTC read into out[0..5] = [year, month, day, hour, minute, second]
.Lsbu_time_all:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14
    call .Lsbu_check_mut_i64_buf
    mov eax, TY_BOOL
    jmp .Lse_ret

# unsafe { uefi.exitBootServicesMap(out: i64[]): i64 } — exit boot services and fill out[0..3] = [ptr, size, descSize, descVer]
.Lsbu_exit_bs_map:
    call .Lsbu_check_uefi
    call .Lsbu_req_unsafe
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14
    call .Lsbu_check_mut_i64_buf
    mov eax, TY_I64
    jmp .Lse_ret

# Helper: validate rdi = mutable i64[] / i64[N] / Vec<i64> (enforces FLAG_MUT on arrays/Vecs)
.Lsbu_check_mut_i64_buf:
    mov esi, TY_I64
    call sema_check_mut_buf
    cmp eax, -1; je 2f
    ret
2:  call sema_err_arg
    ret

# uefi.readFileBytes(path: str, buf: u8[]): i64
.Lsbu_read_bytes:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lsbf_mut_bytes

# uefi.readFileBytesAt(path: str, offset: i64, buf: u8[]): i64
.Lsbu_read_bytes_at:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lsbf_mut_bytes

# uefi.writeFileBytes(path: str, buf: readonly u8[], len: i64): i64
.Lsbu_write_bytes:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

.Lsbf_tyerr_r15_r14:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    call sema_err_arg_at
    mov eax, r15d
    jmp .Lse_ret

.Lsbf_tyerr_r15:
    call sema_err_arg
    mov eax, r15d
    jmp .Lse_ret

.Lsbn_tyerr_str_r14:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    call sema_err_arg_at
    mov eax, TY_STR
    jmp .Lse_ret

.Lsbn_tyerr_str:
    call sema_err_arg
    mov eax, TY_STR
    jmp .Lse_ret

.Lsbn_tyerr_r14:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    call sema_err_arg_at
    mov eax, TY_I64
    jmp .Lse_ret

.Lsbn_tyerr:
    call sema_err_arg
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_bi_mem_read:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MEM_READ
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_bmr_arity
    call sema_err_unsafe
.Lse_bmr_arity:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    je .Lse_i64
    jmp .Lse_arity_err_bi

# addrOf(lvalue): ptr (UNSAFE — returns raw memory address of a local/param/field/element)
.Lse_bi_addr_of:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ADDR_OF
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    call sema_err_unsafe
1:  cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je .Lse_ao_ok
    cmp ecx, NODE_FIELD; je .Lse_ao_ok
    cmp ecx, NODE_INDEX; je .Lse_ao_ok
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ao_lval_title]
    lea rcx, [rip + .Le_ao_lval_cause]
    lea r8, [rip + .Le_ao_lval_help]
    xor r9d, r9d
    call diag_report_fn
.Lse_ao_ok:
    mov rax, qword ptr [rip + s_cur_fnsym]
    test rax, rax; jz 1f
    or dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_ADDR_TAKEN
1:  mov eax, TY_I64
    jmp .Lse_ret

# fnPtr(funcName): ptr (UNSAFE — returns raw code address of a defined Luma function)
.Lse_bi_fn_ptr:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FN_PTR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    call sema_err_unsafe
1:  cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lse_fp_bad
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    push rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    pop rcx
    test rax, rax
    js .Lse_fp_undef
    cmp rax, BUILTIN_BASE
    jae .Lse_fp_undef
    mov rdx, rax; shl rdx, FN_SHIFT; add rdx, qword ptr [rip + g_fns]
    test dword ptr [rdx + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lse_fp_bad
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov qword ptr [r12 + NODE_OFF_A], -1
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_fp_undef:
    mov edi, ecx
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_undef_fn_title]
    lea rcx, [rip + .Le_undef_fn_cause]
    lea r8, [rip + .Le_undef_fn_help]
    xor r9d, r9d
    call diag_report_fn
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_fp_bad:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_fp_bad_title]
    lea rcx, [rip + .Le_fp_bad_cause]
    lea r8, [rip + .Le_fp_bad_help]
    xor r9d, r9d
    call diag_report_fn
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_bi_mem_write:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MEM_WRITE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_bmw_arity
    call sema_err_unsafe
.Lse_bmw_arity:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    je .Lse_ret_void
    jmp .Lse_arity_err_bi

.Lse_bi_unsafe_hit:
    # rbx -> { name_cstr(8), id(4), arity(4), ret_type(4), pad(4) }
    mov eax, dword ptr [rbx + 8]
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov eax, dword ptr [rbx + 16]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_buh_arity
    call sema_err_unsafe
.Lse_buh_arity:
    mov eax, dword ptr [rbx + 12]
    cmp dword ptr [r12 + NODE_OFF_EXTRA], eax
    jne .Lse_arity_err_bi
    mov eax, dword ptr [rbx + 16]
    jmp .Lse_ret

.Lse_arity_err_bi:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_arity_title]
    lea rcx, [rip + .Le_arity_cause]
    lea r8, [rip + .Le_arity_bi_help]
    xor r9d, r9d
    call diag_report_fn
.Lse_ret_void:
    mov eax, TY_VOID
    jmp .Lse_ret

