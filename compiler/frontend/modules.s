# compiler/frontend/modules.s - Source files of one program: the main file and the files it imports
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ MD_RAW_CAP,            4096
.equ MD_PATH_CAP,           0x10000
.equ MD_DEPTH_MAX,          256

SEC_BSS
.global g_mod_count
g_mod_count:    .quad 0
.global g_cur_mod
g_cur_mod:      .quad 0         # module whose names are visible to sema_find_fn
.global g_src_text
g_src_text:     .quad 0         # text of the module being lexed or reported on
.global g_imp_count
g_imp_count:    .quad 0
md_src_used:    .quad 0
md_path_len:    .quad 0
.global g_mod_tab
g_mod_tab:      .space MOD_MAX << MOD_SHIFT
.global g_imp_tab
g_imp_tab:      .space IMP_MAX << IMP_SHIFT
.global g_mod_last_path
g_mod_last_path:.quad 0         # resolved path of the last import, for "not found" messages
md_stat:        .space 144
md_raw:         .space MD_RAW_CAP
md_paths:       .space MD_PATH_CAP
md_starts:      .space MD_DEPTH_MAX * 4
md_dotdot:      .space MD_DEPTH_MAX

SEC_TEXT

# modules_load(rdi=main file path) -> rax: 0 ok, -1 compile error (reported), -2 main file unreadable
# Loads the main file, then lexes and parses each module in turn; parsing an `import` adds the
# imported file to the end of the module list.
.global modules_load
modules_load:
    push rbx
    push r12
    mov r12, rdi
    xor eax, eax
    mov qword ptr [rip + g_mod_count], rax
    mov qword ptr [rip + g_imp_count], rax
    mov qword ptr [rip + md_src_used], rax
    mov qword ptr [rip + md_path_len], rax
    mov qword ptr [rip + g_cur_mod], rax
    call cstr_len
    mov rdx, rax
    lea rdi, [rip + .Lmd_empty]
    mov rsi, r12
    call mod_resolve
    test rax, rax
    jz .Lml_open_err
    mov rsi, rax
    mov rdi, r12
    call mod_add
    test rax, rax
    js .Lml_open_err
    call parser_begin
    xor ebx, ebx
.Lml_loop:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Lml_parsed
    mov edi, ebx
    call mod_set
    mov rcx, rbx
    shl rcx, MOD_SHIFT
    lea rdx, [rip + g_mod_tab]
    add rcx, rdx
    mov rax, qword ptr [rip + g_tok_count]
    mov dword ptr [rcx + MOD_OFF_TOK0], eax
    call lexer_run
    test rax, rax
    jnz .Lml_err
    mov rcx, rbx
    shl rcx, MOD_SHIFT
    lea rdx, [rip + g_mod_tab]
    add rcx, rdx
    mov rax, qword ptr [rip + g_tok_count]
    mov dword ptr [rcx + MOD_OFF_TOK1], eax
    mov edi, dword ptr [rcx + MOD_OFF_TOK0]
    mov esi, ebx
    call parser_module
    cmp qword ptr [rip + g_err_count], 0
    jne .Lml_err
    inc rbx
    jmp .Lml_loop
.Lml_parsed:
    xor edi, edi
    call mod_set
    call parser_finish
    test rax, rax
    jnz .Lml_err
    xor eax, eax
    jmp .Lml_ret
.Lml_open_err:
    mov rax, -2
    jmp .Lml_ret
.Lml_err:
    mov rax, -1
.Lml_ret:
    pop r12
    pop rbx
    ret

# mod_add(rdi=display path, rsi=normalized path) -> rax = module id; each file is read once, however
# it is reached. -1 when it cannot be read or there are too many files.
.global mod_add
mod_add:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rdi, r12
    lea rsi, [rip + md_stat]
    call sys_stat_dev_ino
    test rax, rax
    js .Lma_fail
    mov r8, qword ptr [rip + md_stat]       # st_dev
    mov r9, qword ptr [rip + md_stat + 8]   # st_ino
    xor ebx, ebx
    lea rcx, [rip + g_mod_tab]
.Lma_find:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Lma_new
    cmp r8, qword ptr [rcx + MOD_OFF_DEV]
    jne 1f
    cmp r9, qword ptr [rcx + MOD_OFF_INO]
    je .Lma_found
1:  inc rbx
    add rcx, 1 << MOD_SHIFT
    jmp .Lma_find
.Lma_new:
    cmp rbx, MOD_MAX
    jae .Lma_fail
    mov rdx, SRC_BUF_CAP - 1
    sub rdx, qword ptr [rip + md_src_used]
    jle .Lma_fail
    mov rsi, qword ptr [rip + g_src_buf]
    add rsi, qword ptr [rip + md_src_used]
    push rsi
    push rsi
    mov rdi, r12
    call read_entire_file
    pop rsi
    pop rsi
    test rax, rax
    js .Lma_fail
    mov rcx, rbx
    shl rcx, MOD_SHIFT
    lea rdx, [rip + g_mod_tab]
    add rcx, rdx
    mov qword ptr [rcx + MOD_OFF_DISP], r12
    mov qword ptr [rcx + MOD_OFF_KEY], r13
    mov qword ptr [rcx + MOD_OFF_TEXT], rsi
    mov qword ptr [rcx + MOD_OFF_LEN], rax
    mov qword ptr [rcx + MOD_OFF_TOK0], 0
    mov rdx, qword ptr [rip + md_stat]
    mov qword ptr [rcx + MOD_OFF_DEV], rdx
    mov rdx, qword ptr [rip + md_stat + 8]
    mov qword ptr [rcx + MOD_OFF_INO], rdx
    lea rax, [rax + 1]
    add qword ptr [rip + md_src_used], rax
    inc qword ptr [rip + g_mod_count]
.Lma_found:
    mov rax, rbx
    jmp .Lma_ret
.Lma_fail:
    mov rax, -1
.Lma_ret:
    pop r13
    pop r12
    pop rbx
    ret

# mod_import(rdi=importing module, rsi=path ptr, rdx=path len) -> rax = module id, or -1 when the
# file cannot be read (g_mod_last_path holds the path that was tried)
.global mod_import
mod_import:
    push rbx
    push r12
    # Built-in virtual modules: "net", "fs", "os" (+ "std/*" / "luma/*" aliases)
    push rdi
    push rsi
    push rdx
    mov rdi, rsi
    mov rsi, rdx
    lea rdx, [rip + .Lmd_net1]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_net
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_net2]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_net
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_net3]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_net
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_fs1];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_fs
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_fs2];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_fs
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_fs3];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_fs
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_os1];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_os
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_os2];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_os
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_os3];  call slice_eq_cstr; test eax, eax; jnz .Lmi_is_os
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_math1]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_math
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_math2]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_math
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_math3]; call slice_eq_cstr; test eax, eax; jnz .Lmi_is_math
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_uefi1];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_uefi
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_uefi2];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_uefi
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    lea rdx, [rip + .Lmd_uefi3];call slice_eq_cstr; test eax, eax; jnz .Lmi_is_uefi
    pop rdx
    pop rsi
    pop rdi
    mov rbx, qword ptr [rip + md_path_len]
    shl rdi, MOD_SHIFT
    lea rax, [rip + g_mod_tab]
    mov rdi, qword ptr [rax + rdi + MOD_OFF_KEY]
    call mod_resolve
    mov qword ptr [rip + g_mod_last_path], rax
    test rax, rax
    jz .Lmi_fail
    mov r12, qword ptr [rip + g_mod_count]
    mov rdi, rax
    mov rsi, rax
    call mod_add
    test rax, rax
    js .Lmi_ret
    cmp rax, r12
    jae .Lmi_ret
    mov qword ptr [rip + md_path_len], rbx  # already loaded: drop the new copy of its path
    jmp .Lmi_ret
.Lmi_is_net:
    add rsp, 24
    mov eax, MOD_BUILTIN_NET
    jmp .Lmi_ret
.Lmi_is_fs:
    add rsp, 24
    mov eax, MOD_BUILTIN_FS
    jmp .Lmi_ret
.Lmi_is_os:
    add rsp, 24
    mov eax, MOD_BUILTIN_OS
    jmp .Lmi_ret
.Lmi_is_math:
    add rsp, 24
    mov eax, MOD_BUILTIN_MATH
    jmp .Lmi_ret
.Lmi_is_uefi:
    add rsp, 24
    mov eax, MOD_BUILTIN_UEFI
    jmp .Lmi_ret
.Lmi_fail:
    lea rax, [rip + .Lmd_empty]
    mov qword ptr [rip + g_mod_last_path], rax
    mov rax, -1
.Lmi_ret:
    pop r12
    pop rbx
    ret

# mod_set(edi=module id): names of this module become visible, and messages point into its file
.global mod_set
mod_set:
    mov eax, edi
    mov qword ptr [rip + g_cur_mod], rax
# mod_view(edi=module id): messages point into this module's file
.global mod_view
mod_view:
    mov eax, edi
    shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    add rax, rcx
    mov rcx, qword ptr [rax + MOD_OFF_DISP]
    mov qword ptr [rip + g_src_path], rcx
    mov rcx, qword ptr [rax + MOD_OFF_TEXT]
    mov qword ptr [rip + g_src_text], rcx
    mov rcx, qword ptr [rax + MOD_OFF_LEN]
    mov qword ptr [rip + g_src_len], rcx
    ret

# mod_of_tok(edi=token idx) -> eax = module the token belongs to (0 for synthesized tokens)
.global mod_of_tok
mod_of_tok:
    xor eax, eax
    mov rcx, qword ptr [rip + g_mod_count]
    lea rdx, [rip + g_mod_tab]
1:  cmp rax, rcx
    jae 8f
    cmp edi, dword ptr [rdx + MOD_OFF_TOK0]
    jb 2f
    cmp edi, dword ptr [rdx + MOD_OFF_TOK1]
    jb 9f
2:  inc eax
    add rdx, 1 << MOD_SHIFT
    jmp 1b
8:  xor eax, eax
9:  ret

# mod_resolve(rdi=importing file's path, rsi=import path ptr, rdx=len) -> rax = normalized path
# (stored in md_paths) of the import relative to the importing file's directory, with `.lm` added
# when missing; 0 when the path is empty or too long
mod_resolve:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    mov r13, rdx
    lea r14, [rip + md_raw]
    xor r15d, r15d
    test r13, r13
    jz .Lmr_fail
    cmp byte ptr [r12], '/'
    je .Lmr_spec
    cmp byte ptr [r12], 92                  # '\\'
    je .Lmr_spec
    cmp r13, 2
    jb .Lmr_rel
    cmp byte ptr [r12 + 1], ':'             # Windows drive path e.g. C:\...
    je .Lmr_spec
.Lmr_rel:
    mov rbx, rdi
    call cstr_len
.Lmr_dir:
    test rax, rax
    jz .Lmr_spec
    cmp byte ptr [rbx + rax - 1], '/'
    je .Lmr_dir_copy
    cmp byte ptr [rbx + rax - 1], 92        # '\\'
    je .Lmr_dir_copy
    dec rax
    jmp .Lmr_dir
.Lmr_dir_copy:
    cmp rax, MD_RAW_CAP / 2
    ja .Lmr_fail
    mov r15, rax
    mov rdi, r14
    mov rsi, rbx
    mov rdx, rax
    call mem_copy
.Lmr_spec:
    lea rax, [r15 + r13]
    cmp rax, MD_RAW_CAP - 8
    ja .Lmr_fail
    lea rdi, [r14 + r15]
    mov rsi, r12
    mov rdx, r13
    call mem_copy
    add r15, r13
    cmp r13, 3
    jb .Lmr_ext
    cmp word ptr [r14 + r15 - 3], 0x6C2E    # ".l"
    jne .Lmr_ext
    cmp byte ptr [r14 + r15 - 1], 'm'
    je .Lmr_norm
.Lmr_ext:
    mov byte ptr [r14 + r15], '.'
    mov byte ptr [r14 + r15 + 1], 'l'
    mov byte ptr [r14 + r15 + 2], 'm'
    add r15, 3
.Lmr_norm:
    mov byte ptr [r14 + r15], 0
    # Normalize Windows backslashes '\\' to '/' before path component cleanup
    xor ecx, ecx
.Lmr_bs:
    cmp rcx, r15
    jae .Lmr_bs_done
    cmp byte ptr [r14 + rcx], 92
    jne 1f
    mov byte ptr [r14 + rcx], '/'
1:  inc rcx
    jmp .Lmr_bs
.Lmr_bs_done:
    mov rax, qword ptr [rip + md_path_len]
    cmp rax, MD_PATH_CAP - MD_RAW_CAP - 8
    ja .Lmr_fail
    lea rbx, [rip + md_paths]
    add rbx, rax                            # output
    xor ecx, ecx                            # output length
    xor r8d, r8d                            # components kept
    xor esi, esi                            # input position
    cmp byte ptr [r14], '/'
    jne .Lmr_loop
    mov byte ptr [rbx], '/'
    mov ecx, 1
.Lmr_loop:
    cmp byte ptr [r14 + rsi], '/'
    jne .Lmr_comp
    inc rsi
    jmp .Lmr_loop
.Lmr_comp:
    cmp byte ptr [r14 + rsi], 0
    je .Lmr_end
    mov rdi, rsi
.Lmr_scan:
    mov al, byte ptr [r14 + rdi]
    test al, al
    jz .Lmr_have
    cmp al, '/'
    je .Lmr_have
    inc rdi
    jmp .Lmr_scan
.Lmr_have:
    mov rdx, rdi
    sub rdx, rsi
    cmp rdx, 1
    jne .Lmr_chk_up
    cmp byte ptr [r14 + rsi], '.'
    je .Lmr_next
.Lmr_chk_up:
    xor r10d, r10d
    cmp rdx, 2
    jne .Lmr_push
    cmp word ptr [r14 + rsi], 0x2E2E        # ".."
    jne .Lmr_push
    mov r10d, 1
    test r8, r8
    jz .Lmr_up_top
    lea r9, [rip + md_dotdot]
    cmp byte ptr [r9 + r8 - 1], 0
    jne .Lmr_push
    lea r9, [rip + md_starts]
    mov ecx, dword ptr [r9 + r8 * 4 - 4]
    dec r8
    jmp .Lmr_next
.Lmr_up_top:
    cmp byte ptr [r14], '/'
    je .Lmr_next
.Lmr_push:
    cmp r8, MD_DEPTH_MAX
    jae .Lmr_fail
    lea r9, [rip + md_starts]
    mov dword ptr [r9 + r8 * 4], ecx
    lea r9, [rip + md_dotdot]
    mov byte ptr [r9 + r8], r10b
    inc r8
    test rcx, rcx
    jz .Lmr_copy
    cmp byte ptr [rbx + rcx - 1], '/'
    je .Lmr_copy
    mov byte ptr [rbx + rcx], '/'
    inc rcx
.Lmr_copy:
    mov r11, rsi
.Lmr_copy_loop:
    cmp r11, rdi
    jae .Lmr_next
    mov al, byte ptr [r14 + r11]
    mov byte ptr [rbx + rcx], al
    inc rcx
    inc r11
    jmp .Lmr_copy_loop
.Lmr_next:
    mov rsi, rdi
    jmp .Lmr_loop
.Lmr_end:
    mov byte ptr [rbx + rcx], 0
    inc rcx
    add qword ptr [rip + md_path_len], rcx
    mov rax, rbx
    jmp .Lmr_ret
.Lmr_fail:
    xor eax, eax
.Lmr_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

SEC_RODATA
.Lmd_empty:     .asciz ""
.Lmd_net1:      .asciz "net"
.Lmd_net2:      .asciz "std/net"
.Lmd_net3:      .asciz "luma/net"
.Lmd_fs1:       .asciz "fs"
.Lmd_fs2:       .asciz "std/fs"
.Lmd_fs3:       .asciz "luma/fs"
.Lmd_os1:       .asciz "os"
.Lmd_os2:       .asciz "std/os"
.Lmd_os3:       .asciz "luma/os"
.Lmd_math1:     .asciz "math"
.Lmd_math2:     .asciz "std/math"
.Lmd_math3:     .asciz "luma/math"
.Lmd_uefi1:     .asciz "uefi"
.Lmd_uefi2:     .asciz "std/uefi"
.Lmd_uefi3:     .asciz "luma/uefi"
