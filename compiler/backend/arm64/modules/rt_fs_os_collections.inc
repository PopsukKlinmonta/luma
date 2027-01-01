# compiler/backend/arm64/modules/rt_fs_os_collections.inc — Runtime: fs, os, Vec, Map, Set & SB
.Lafo_posix_fsos:
    # --- ARM64 "fs" & "os" Runtime Helpers (Linux ARM64 & macOS ARM64) ---
    # HELPER_FS_READ_FILE(x0=path, x1=out_res) -> x0=out_res (Result<str, i64>)
    bt rbx, HELPER_FS_READ_FILE
    jnc .Lafo_wf
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_FILE * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0103F3; call a64_emit32    # x19 = out_res
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    # Linux: openat(-100, path, 0, 0)
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = path
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0 (O_RDONLY)
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    jmp 2f
1:  mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
2:  mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; push rax # [1] b.lt err_neg
    mov edi, 0xAA0003F4; call a64_emit32    # x20 = fd
    # Single-syscall fstat (replaces 2x lseek AND avoids over-allocation / 2nd EOF read!):
    mov edi, 0xD103C3FF; call a64_emit32    # sub sp, sp, #240 (fits Linux/macOS/FreeBSD 224B stat)
    mov edi, 0xAA1403E0; call a64_emit32    # x0 = fd
    mov edi, 0x910003E1; call a64_emit32    # x1 = sp (&stat)
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 30f
    mov edi, 80; mov esi, 339; call a64_emit_syscall_checked # Linux fstat(80) / macOS fstat64(339)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 31f
    mov edi, 0xB94013E9; call a64_emit32    # ldr w9, [sp, #16] (Linux st_mode)
    mov edi, 0xF9401BF5; call a64_emit32    # ldr x21, [sp, #48] (Linux st_size)
    jmp 32f
30: mov edi, 80; mov esi, 551; call a64_emit_syscall_checked # FreeBSD SYS_fstat = 551
    mov edi, 0x794033E9; call a64_emit32    # ldrh w9, [sp, #24] (FreeBSD st_mode)
    mov edi, 0xF9403BF5; call a64_emit32    # ldr x21, [sp, #112] (FreeBSD st_size)
    jmp 32f
31: mov edi, 0x79400BE9; call a64_emit32    # ldrh w9, [sp, #4] (macOS st_mode)
    mov edi, 0xF94033F5; call a64_emit32    # ldr x21, [sp, #96] (macOS st_size)
32: mov edi, 0x9103C3FF; call a64_emit32    # add sp, sp, #240
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r13, rax # b.lt stat_fallback
    # Check regular file: (w9 & 0xF000) == 0x8000 (else pipe/procfs -> 4096 fallback)
    mov edi, 0x530C3D29; call a64_emit32    # lsr w9, w9, #12 (top 4 bits of mode)
    mov edi, 0x7100213F; call a64_emit32    # cmp w9, #8 (S_IFREG >> 12)
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax  # b.eq stat_ok
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 21; mov esi, 4096; call a64_mov_imm64    # x21 = 4096 fallback
    call a64_emit_b_ph; mov r13, rax                  # b do_alloc
    # stat_ok:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 9; mov esi, 0xFF00; call a64_mov_imm64
    mov edi, 0xEB0902BF; call a64_emit32    # cmp x21, #0xFF00
    mov edi, 9; call a64_emit_bcond_ph; mov r15, rax  # b.ls do_alloc
    mov edi, 0xAA1403E0; call a64_emit32    # close(fd)
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0; mov rsi, -27; call a64_mov_imm64
    call a64_emit_b_ph; push rax            # [2] b err_neg
    # do_alloc:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910006A0; call a64_emit32    # add x0, x21, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = buf
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp]
    mov r13, qword ptr [rip + g_code_len]   # read loop
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp] (total)
    mov edi, 0xEB15013F; call a64_emit32    # cmp x9, x21
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax  # b.hs read_done
    mov edi, 0xAA1403E0; call a64_emit32    # x0 = fd
    mov edi, 0x8B0902C1; call a64_emit32    # add x1, x22, x9
    mov edi, 0xCB0902A2; call a64_emit32    # sub x2, x21, x9
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; push rax     # [3] b.lt read_error
    mov edi, 0; call a64_emit_bcond_ph; mov r15, rax  # b.eq read_done (EOF)
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp]
    mov edi, 0x8B000129; call a64_emit32    # add x9, x9, x0
    mov edi, 0xF90003E9; call a64_emit32    # str x9, [sp]
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # read_done:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp]
    mov edi, 0x38296ADF; call a64_emit32    # strb wzr, [x22, x9]
    mov edi, 0xAA1403E0; call a64_emit32    # close(fd)
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xF900027F; call a64_emit32    # str xzr, [x19, #0]
    mov edi, 0xF9000676; call a64_emit32    # str x22, [x19, #8]
    call a64_emit_b_ph; mov r13, rax        # b rf_ret
    # A failed read must discard any partial result. Preserve -errno
    # across close, which returns a separate status in x0.
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19  # [3]
    mov edi, 0xF90007E0; call a64_emit32    # str x0, [sp, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xF94007E0; call a64_emit32    # ldr x0, [sp, #8]
    # err_neg:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26  # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19  # [1]
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000269; call a64_emit32    # str x9, [x19, #0]
    mov edi, 0xF9000660; call a64_emit32    # str x0, [x19, #8]
    # rf_ret:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    call a64_emit_net_epi

    # HELPER_FS_WRITE_FILE(x0=path, x1=data, x2=out_res) -> x0=out_res (Result<i64, i64>)
.Lafo_wf:
    bt rbx, HELPER_FS_WRITE_FILE
    jnc .Lafo_ex
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_WRITE_FILE * 8], rax
    call a64_emit_net_pro
    mov edi, 0xAA0203F3; call a64_emit32    # x19 = out_res
    mov edi, 0xAA0003F4; call a64_emit32    # x20 = path
    mov edi, 0xAA0103F5; call a64_emit32    # x21 = data
    mov edi, 0xAA0103E0; call a64_emit32    # x0 = data
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = len
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    # Linux: openat(-100, path, 0x241, 0644)
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xAA1403E1; call a64_emit32    # x1 = path
    mov edi, 2; mov esi, 0x241; call a64_mov_imm64
    mov edi, 3; mov esi, 0644; call a64_mov_imm64
    jmp 2f
1:  mov edi, 0xAA1403E0; call a64_emit32    # x0 = path
    mov edi, 1; mov esi, 0x601; call a64_mov_imm64
    mov edi, 2; mov esi, 0644; call a64_mov_imm64
2:  mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax # [1] b.lt err_open
    mov edi, 0xAA0003F4; call a64_emit32    # x20 = fd
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp] (written)
    mov r13, qword ptr [rip + g_code_len]   # write loop
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp]
    mov edi, 0xEB16013F; call a64_emit32    # cmp x9, x22
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax  # b.hs wr_ok
    mov edi, 0xAA1403E0; call a64_emit32    # x0 = fd
    mov edi, 0x8B0902A1; call a64_emit32    # add x1, x21, x9
    mov edi, 0xCB0902C2; call a64_emit32    # sub x2, x22, x9
    mov edi, 64; mov esi, 4; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov r15, rax # b.lt wr_err
    mov edi, 0xF94003E9; call a64_emit32
    mov edi, 0x8B000129; call a64_emit32
    mov edi, 0xF90003E9; call a64_emit32
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # wr_ok:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xF900027F; call a64_emit32    # str xzr, [x19, #0]
    mov edi, 0xF9000676; call a64_emit32    # str x22, [x19, #8]
    call a64_emit_b_ph; mov r13, rax        # b wf_ret
    # wr_err:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF90007E0; call a64_emit32    # str x0, [sp, #8]
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xF94007E0; call a64_emit32    # ldr x0, [sp, #8]
    # err_open:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000269; call a64_emit32    # str x9, [x19, #0]
    mov edi, 0xF9000660; call a64_emit32    # str x0, [x19, #8]
    # wf_ret:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32
    call a64_emit_net_epi

    # HELPER_FS_EXISTS(x0=path) -> x0=0/1
.Lafo_ex:
    bt rbx, HELPER_FS_EXISTS
    jnc .Lafo_rm
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = path
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0 (F_OK)
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    jmp 2f
1:  mov edi, 0xD2800001; call a64_emit32    # x1 = 0
2:  mov edi, 48; mov esi, 33; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_FS_REMOVE(x0=path, x1=out_res) -> x0=out_res
.Lafo_rm:
    bt rbx, HELPER_FS_REMOVE
    jnc .Lafo_ac
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_REMOVE * 8], rax
    mov edi, 0xAA0103E9; call a64_emit32    # x9 = out_res (preserved across syscall)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = path
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
1:  mov edi, 35; mov esi, 10; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov r13, rax  # b.lt err
    mov edi, 0xF900013F; call a64_emit32    # str xzr, [x9, #0]
    mov edi, 0xF900053F; call a64_emit32    # str xzr, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD280002A; call a64_emit32    # mov x10, #1
    mov edi, 0xF900012A; call a64_emit32    # str x10, [x9, #0]
    mov edi, 0xF9000520; call a64_emit32    # str x0, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_OS_ARGC() -> x0=argc
.Lafo_ac:
    bt rbx, HELPER_OS_ARGC
    jnc .Lafo_ag
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    mov edi, 0xF9400100; call a64_emit32    # ldr x0, [x8, #0]
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_OS_ARG(x0=index, x1=out_opt) -> x0=out_opt (str?)
.Lafo_ag:
    bt rbx, HELPER_OS_ARG
    jnc .Lafo_ev
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r13, rax  # b.lt none
    mov edi, 0xF9400109; call a64_emit32    # ldr x9, [x8, #0] (argc)
    mov edi, 0xEB09001F; call a64_emit32    # cmp x0, x9
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax  # b.ge none
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (argv)
    mov edi, 0xF8607929; call a64_emit32    # ldr x9, [x9, x0, lsl #3]
    mov edi, 0xD280002A; call a64_emit32    # mov x10, #1
    mov edi, 0xF900002A; call a64_emit32    # str x10, [x1, #0]
    mov edi, 0xF9000429; call a64_emit32    # str x9, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF900003F; call a64_emit32    # str xzr, [x1, #0]
    mov edi, 0xF900043F; call a64_emit32    # str xzr, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_OS_ENV(x0=name, x1=out_opt) -> x0=out_opt (str?)
.Lafo_ev:
    bt rbx, HELPER_OS_ENV
    jnc .Lafo_nm
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ENV * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    mov edi, 0xF9400908; call a64_emit32    # ldr x8, [x8, #16] (envp)
    mov edi, 8; call a64_emit_cbz_ph; push rax # [1] cbz envp, none
    mov r13, qword ptr [rip + g_code_len]   # outer loop
    mov edi, 0xF9400109; call a64_emit32    # ldr x9, [x8] (entry)
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] cbz entry, none
    mov edi, 0xD280000A; call a64_emit32    # mov x10, #0 (idx)
    mov r14, qword ptr [rip + g_code_len]   # inner loop
    mov edi, 0x386A680B; call a64_emit32    # ldrb w11, [x0, x10]
    mov edi, 11; call a64_emit_cbz_ph; mov r15, rax   # cbz w11, chk_eq
    mov edi, 0x386A692C; call a64_emit32    # ldrb w12, [x9, x10]
    mov edi, 0x6B0C017F; call a64_emit32    # cmp w11, w12
    mov edi, 1; call a64_emit_bcond_ph; push rax # [3] b.ne next_ent
    mov edi, 0x9100054A; call a64_emit32    # add x10, x10, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    # chk_eq:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x386A692C; call a64_emit32    # ldrb w12, [x9, x10]
    mov edi, 0x7100F59F; call a64_emit32    # cmp w12, #61 ('=')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax  # b.ne next_ent
    mov edi, 0x8B0A0129; call a64_emit32    # add x9, x9, x10
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xD280002A; call a64_emit32    # mov x10, #1
    mov edi, 0xF900002A; call a64_emit32    # str x10, [x1, #0]
    mov edi, 0xF9000429; call a64_emit32    # str x9, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # next_ent:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91002108; call a64_emit32    # add x8, x8, #8
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # none:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xF900003F; call a64_emit32    # str xzr, [x1, #0]
    mov edi, 0xF900043F; call a64_emit32    # str xzr, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_OS_NOW_MS() -> x0=ms
.Lafo_nm:
    bt rbx, HELPER_OS_NOW_MS
    jnc .Lafo_ex2
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Lafo_nm_mac
    # Linux/FreeBSD ARM64: clock_gettime(0, sp) (Linux 113, FreeBSD 232)
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0xD2800000; call a64_emit32    # x0 = 0 (CLOCK_REALTIME)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 113; mov esi, 232; call a64_emit_syscall
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp, #0] (tv_sec)
    mov edi, 0xF94007EA; call a64_emit32    # ldr x10, [sp, #8] (tv_nsec)
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 11; mov esi, 1000; call a64_mov_imm64
    mov edi, 0x9B0B7D29; call a64_emit32    # mul x9, x9, x11
    mov edi, 11; mov esi, 1000000; call a64_mov_imm64
    mov edi, 0x9ACB094A; call a64_emit32    # udiv x10, x10, x11
    mov edi, 0x8B0A0120; call a64_emit32    # add x0, x9, x10
    mov edi, 0xD65F03C0; call a64_emit32    # ret
.Lafo_nm_mac:
    # Darwin gettimeofday writes a 64-bit tv_sec and 32-bit tv_usec.
    mov edi, 0xA9BF7FFF; call a64_emit32    # stp xzr, xzr, [sp, #-16]!
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 113; mov esi, 116; call a64_emit_syscall
    mov edi, 0xB9400BE1; call a64_emit32    # ldr w1, [sp, #8]
    mov edi, 0xF84107E0; call a64_emit32    # ldr x0, [sp], #16
    mov edi, 11; mov esi, 1000; call a64_mov_imm64
    mov edi, 0x9B0B7C09; call a64_emit32    # mul x9, x0, x11
    mov edi, 0x9ACB082A; call a64_emit32    # udiv x10, x1, x11
    mov edi, 0x8B0A0120; call a64_emit32    # add x0, x9, x10
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_OS_EXIT(x0=code)
.Lafo_ex2:
    bt rbx, HELPER_OS_EXIT
    jnc .Lavh_grow
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXIT * 8], rax
    mov edi, 94; mov esi, 1; call a64_emit_syscall

    # --- Zero-Libc Heap, Vec<T>, StringBuilder, str.split, fs.readLine Helpers (ARM64) ---

    # HELPER_VEC_GROW(x0=&vec, x1=min_cap, x2=elem_size)
.Lavh_grow:
    bt rbx, HELPER_VEC_GROW
    jnc .Lavh_free
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_GROW * 8], rax
    mov edi, 0xF9400809; call a64_emit32    # ldr x9, [x0, #16] (cap)
    mov edi, 0xEB01013F; call a64_emit32    # cmp x9, x1
    mov edi, 2; call a64_emit_bcond_ph; push rax # [1] b.hs ret
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    jne 1f
    call a64_emit_uefi_require_boot
1:
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]!
    mov edi, 0xA9BF63F7; call a64_emit32    # stp x23, x24, [sp, #-16]!
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (&vec)
    mov edi, 0xAA0203F4; call a64_emit32    # mov x20, x2 (elem_size)
    # new_cap = max(old_cap * 2, min_cap, 1)
    mov edi, 0xD37FF929; call a64_emit32    # lsl x9, x9, #1
    mov edi, 0xEB01013F; call a64_emit32    # cmp x9, x1
    mov edi, 0x9A812129; call a64_emit32    # csel x9, x9, x1, hs
    mov edi, 9; call a64_emit_cbnz_ph; mov r13, rax
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Check high half and page-rounding overflow before allocating.
    mov edi, 0x9BD47D2A; call a64_emit32    # umulh x10, x9, x20
    mov edi, 0xB400004A; call a64_emit32    # cbz x10, +8
    mov edi, 0xD4200000; call a64_emit32    # brk #0
    mov edi, 0x9B147D29; call a64_emit32    # mul x9, x9, x20
    # Sub-page small-object slab allocator (64..2048B classes) for Linux/macOS ARM64:
    # packs up to 256 small Vec/StringBuilder/Map buffers into one 16 KiB page (256x less RAM!)
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lavh_grow_page_align
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lavh_grow_page_align
    cmp qword ptr [rip + g_bss_size], 0x62000
    jae 700f
    mov qword ptr [rip + g_bss_size], 0x62000
700:
    mov edi, 0x9100412A; call a64_emit32    # add x10, x9, #16 (raw_need)
    mov edi, 0xF120015F; call a64_emit32    # cmp x10, #2048
    mov edi, 8; call a64_emit_bcond_ph; push rax # [S0] b.hi page_align
    # Find smallest power-of-two slot_sz in {64, 128, 256, 512, 1024, 2048} -> x22=slot_sz, x21=cls(0..5)
    mov edi, 0xD2800816; call a64_emit32    # mov x22, #64
    mov edi, 0xD2800015; call a64_emit32    # mov x21, #0
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB0A02DF; call a64_emit32    # cmp x22, x10
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax # b.hs cls_done
    mov edi, 0xD37FFAD6; call a64_emit32    # lsl x22, x22, #1
    mov edi, 0x910006B5; call a64_emit32    # add x21, x21, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Acquire lock at bss+0x61000
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418508; call a64_emit32    # add x8, x8, #0x61, lsl #12
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x885FFD09; call a64_emit32    # ldaxr w9, [x8]
    mov edi, 9; call a64_emit_cbnz_ph; mov r15, rax
    mov edi, 0x880AFD0B; call a64_emit32    # stlxr w10, w11, [x8]
    mov edi, 10; call a64_emit_cbz_ph; push rax # [S1] acquired
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD503203F; call a64_emit32    # yield
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [S1]
    # Check free_head[cls] at [x8 + 0x20 + x21*8]
    mov edi, 0x9100810A; call a64_emit32    # add x10, x8, #0x20
    mov edi, 0xF8757940; call a64_emit32    # ldr x0, [x10, x21, lsl #3]
    mov edi, 0; call a64_emit_cbz_ph; push rax # [S2] cbz x0, try_bump
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8] (next)
    mov edi, 0xF8357949; call a64_emit32    # str x9, [x10, x21, lsl #3]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8] (unlock)
    # Zero [x0 + 16 .. x0 + x22) so recycled small blocks match fresh OS-zeroed mmap
    mov edi, 0x91004009; call a64_emit32    # add x9, x0, #16
    mov edi, 0x8B16000A; call a64_emit32    # add x10, x0, x22
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xA8817D3F; call a64_emit32    # stp xzr, xzr, [x9], #16
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph; mov edi, eax; mov esi, r14d; call a64_patch_b19
    call a64_emit_b_ph; push rax            # [S3] b sub_done
    # try_bump: check slab_cur ([x8,#0x50]) + x22 <= slab_end ([x8,#0x58])
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [S2]
    mov edi, 0xA9452D0A; call a64_emit32    # ldp x10, x11, [x8, #0x50]
    mov edi, 0x8B16014C; call a64_emit32    # add x12, x10, x22
    mov edi, 0xEB0B019F; call a64_emit32    # cmp x12, x11
    mov edi, 8; call a64_emit_bcond_ph; push rax # [S4] b.hi need_slab
    mov edi, 0xF900290C; call a64_emit32    # str x12, [x8, #0x50]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    mov edi, 0xAA0A03E0; call a64_emit32    # mov x0, x10
    call a64_emit_b_ph; push rax            # [S5] b sub_done
    # need_slab: unlock, mmap 16384B page, re-lock, carve x22 bytes, store rest as [slab_cur, slab_end]
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [S4]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    mov edi, 0xD2800000; call a64_emit32    # x0 = 0
    mov edi, 0xD2880001; call a64_emit32    # x1 = 16384
    mov edi, 0xD2800062; call a64_emit32    # x2 = 3 (PROT_RW)
    mov esi, 0x22
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 7010f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 701f
7010: mov esi, 0x1002
701: mov edi, 3; call a64_mov_imm64
    mov edi, 0x92800004; call a64_emit32    # x4 = -1
    mov edi, 0xD2800005; call a64_emit32    # x5 = 0
    mov edi, 222; mov esi, 197
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 7011f
    mov esi, 477
7011: call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x5400004C; call a64_emit32    # b.gt +8
    mov edi, 0xD4200000; call a64_emit32    # brk #0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418508; call a64_emit32    # add x8, x8, #0x61, lsl #12
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x885FFD09; call a64_emit32    # ldaxr w9, [x8]
    mov edi, 9; call a64_emit_cbnz_ph; mov r15, rax
    mov edi, 0x880AFD0B; call a64_emit32    # stlxr w10, w11, [x8]
    mov edi, 10; call a64_emit_cbz_ph; push rax # [S6]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD503203F; call a64_emit32    # yield
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [S6]
    mov edi, 0x8B16000A; call a64_emit32    # add x10, x0, x22 (new slab_cur)
    mov edi, 0x9140100B; call a64_emit32    # add x11, x0, #0x4000 (new slab_end)
    mov edi, 0xA9052D0A; call a64_emit32    # stp x10, x11, [x8, #0x50]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    # sub_done: patch [S5] and [S3], emit branch to have_buf (saved on stack as [S_DONE])
    mov r14, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r14; call a64_patch_b26 # [S5]
    add rsp, 8                              # discard [S4]
    pop rdi; mov rsi, r14; call a64_patch_b26 # [S3]
    add rsp, 8                              # discard [S2]
    call a64_emit_b_ph; mov r15, rax        # [S_DONE] b have_buf
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [S0] page_align
    push r15                                # push [S_DONE] onto stack (popped at have_buf!)
.Lavh_grow_page_align:
    mov esi, 4111
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 70f
    mov esi, 16399                          # 16 KiB hardware page alignment on Apple Silicon!
70: mov edi, 10; call a64_mov_imm64
    mov edi, 0xAB0A0129; call a64_emit32    # adds x9, x9, x10
    mov edi, 0x54000043; call a64_emit32    # b.cc +8
    mov edi, 0xD4200000; call a64_emit32    # brk #0
    mov esi, 4095
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne 71f
    mov esi, 16383
71: mov edi, 10; call a64_mov_imm64
    mov edi, 0x8A2A0136; call a64_emit32    # bic x22, x9, x10 (mapped_bytes)
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lavh_grow_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lavh_grow_win
    # Linux & macOS ARM64: reserve bss+0x61000 for 1-slot atomic Vec recycling cache
    cmp qword ptr [rip + g_bss_size], 0x62000
    jae 10f
    mov qword ptr [rip + g_bss_size], 0x62000
10: mov edi, 0xF9400269; call a64_emit32    # ldr x9, [x19, #0] (old_ptr)
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] cbz x9, try_vcache
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je .Lavh_grow_mremap
    # macOS ARM64: no mremap -> b.al do_mmap for [3], never-taken placeholders [4],[5]
    mov edi, 14; call a64_emit_bcond_ph; push rax # [3] b.al do_mmap (patched via b19)
    mov edi, 15; call a64_emit_bcond_ph; push rax # [4] b.nv (never taken, safe to patch)
    call a64_emit_b_ph; push rax            # [5] b mremap_done (unreachable, safe to patch)
    jmp .Lavh_grow_vcache_enter
.Lavh_grow_mremap:
    # Fast path 1: full buffer (old_ptr != 0 && old_len == old_cap) -> SYS_mremap(216) zero-copy!
    mov edi, 0xF940066A; call a64_emit32    # ldr x10, [x19, #8] (old_len)
    mov edi, 0xF9400A6B; call a64_emit32    # ldr x11, [x19, #16] (old_cap)
    mov edi, 0xEB0B015F; call a64_emit32    # cmp x10, x11
    mov edi, 1; call a64_emit_bcond_ph; push rax # [3] b.ne do_mmap
    mov edi, 0xD1004120; call a64_emit32    # sub x0, x9, #16 (old_raw)
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0] (old_mapped)
    mov edi, 0xF140043F; call a64_emit32    # cmp x1, #4096 (skip mremap for sub-page slab!)
    mov edi, 3; call a64_emit_bcond_ph; push rax # [3b] b.lo do_mmap
    mov edi, 0xAA1603E2; call a64_emit32    # mov x2, x22 (new_mapped)
    mov edi, 0xD2800023; call a64_emit32    # mov x3, #1 (MREMAP_MAYMOVE)
    mov edi, 0xD2801B08; call a64_emit32    # mov x8, #216 (SYS_mremap)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; push rax # [4] b.le do_mmap
    mov edi, 0xF9000016; call a64_emit32    # str x22, [x0, #0]
    mov edi, 0x91004017; call a64_emit32    # add x23, x0, #16 (new_ptr)
    call a64_emit_b_ph; push rax            # [5] b mremap_done
.Lavh_grow_vcache_enter:
    # Fast path 2: old_ptr == 0 -> check 1-slot atomic recycled mapping cache at bss+0x61000
    mov r14, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 24]
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne 703f
    mov rdi, qword ptr [rsp + 32]
703: mov rsi, r14; call a64_patch_b19 # [2] try_vcache
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418508; call a64_emit32    # add x8, x8, #0x61, lsl #12
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1
    mov r14, qword ptr [rip + g_code_len]   # lock spin
    mov edi, 0x885FFD09; call a64_emit32    # ldaxr w9, [x8]
    mov edi, 9; call a64_emit_cbnz_ph; mov r15, rax
    mov edi, 0x880AFD0B; call a64_emit32    # stlxr w10, w11, [x8]
    mov edi, 10; call a64_emit_cbz_ph; push rax # [6] acquired
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD503203F; call a64_emit32    # yield
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [6] acquired
    mov edi, 0xF9400500; call a64_emit32    # ldr x0, [x8, #8] (cached_ptr)
    mov edi, 0; call a64_emit_cbz_ph; push rax # [7] miss
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16] (cached_sz)
    mov edi, 0xEB16013F; call a64_emit32    # cmp x9, x22
    mov edi, 3; call a64_emit_bcond_ph; push rax # [8] b.lo miss
    # For scalar Vec (elem_size <= 8), accept any cached_sz >= x22 (no zero-fill needed!)
    # For Map/struct (elem_size > 8), keep 4x cap so we don't zero-fill huge buffers.
    mov edi, 0xF100229F; call a64_emit32    # cmp x20, #8
    mov edi, 9; call a64_emit_bcond_ph; mov r15, rax # b.ls accept_any
    mov edi, 0xEB16093F; call a64_emit32    # cmp x9, x22, lsl #2
    mov edi, 8; call a64_emit_bcond_ph; push rax # [9] b.hi miss
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Hit! Claim slot, unlock, update x22 = cached_sz
    # Fast path: elem_size <= 8 (Vec<scalar> / StringBuilder) -> zero only byte 0 unless vec.len != 0 (Vec.zeroed)!
    mov edi, 0xF900051F; call a64_emit32    # str xzr, [x8, #8]
    mov edi, 0xF900091F; call a64_emit32    # str xzr, [x8, #16]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    mov edi, 0xAA0903F6; call a64_emit32    # mov x22, x9
    mov edi, 0xF940066A; call a64_emit32    # ldr x10, [x19, #8] (nonzero if Vec.zeroed)
    mov edi, 10; call a64_emit_cbnz_ph; push rax # cbnz x10, full_zero
    mov edi, 0xF100229F; call a64_emit32    # cmp x20, #8
    mov edi, 8; call a64_emit_bcond_ph; mov r15, rax # b.hi full_zero
    mov edi, 0x3900401F; call a64_emit32    # strb wzr, [x0, #16]
    call a64_emit_b_ph; mov r14, rax        # b zero_done
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # full_zero:
    mov edi, 0x91004009; call a64_emit32    # add x9, x0, #16
    mov edi, 0x8B16000A; call a64_emit32    # add x10, x0, x22
    push r14
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xA8817D3F; call a64_emit32    # stp xzr, xzr, [x9], #16
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b19
    pop r14
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # zero_done:
    call a64_emit_b_ph; push rax            # [10] b have_buf
    # miss: unlock and fall through to mmap
    mov r14, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8];  mov rsi, r14; call a64_patch_b19 # [9]
    mov rdi, qword ptr [rsp + 16]; mov rsi, r14; call a64_patch_b19 # [8]
    mov rdi, qword ptr [rsp + 24]; mov rsi, r14; call a64_patch_b19 # [7]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    # Save [5] (mremap_done) and [10] (have_buf) across mmap
    pop r15                                 # [10] have_buf
    add rsp, 24                             # discard [9],[8],[7]
    pop r14                                 # [5] mremap_done
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [4]
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne 702f
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3b]
702: pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    add rsp, 8                              # discard [2]
    push r14                                # [A] mremap_done
    push r15                                # [B] have_buf
.Lavh_grow_mmap:
    # mmap(NULL, x22, 3, MAP_ANON, -1, 0)
    mov edi, 0xD2800000; call a64_emit32    # x0 = 0
    mov edi, 0xAA1603E1; call a64_emit32    # x1 = mapped_bytes
    mov edi, 0xD2800062; call a64_emit32    # x2 = 3 (PROT_RW)
    mov esi, 0x22
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 10f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
10: mov esi, 0x1002
1:  mov edi, 3; call a64_mov_imm64          # x3 = MAP_PRIVATE | MAP_ANON
    mov edi, 0x92800004; call a64_emit32    # x4 = -1
    mov edi, 0xD2800005; call a64_emit32    # x5 = 0
    mov edi, 222; mov esi, 197
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 11f
    mov esi, 477                            # FreeBSD SYS_mmap
11: call a64_emit_syscall_checked
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 15f
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 15f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne .Lavh_grow_have_buf
15: pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [B] have_buf
    pop r14                                 # [A] mremap_done
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [S_DONE] sub-page hit!
    push r14                                # re-push [A] mremap_done
    jmp .Lavh_grow_have_buf
.Lavh_grow_win:
    # Windows ARM64: VirtualAlloc(NULL, x22, MEM_COMMIT|MEM_RESERVE=0x3000, PAGE_READWRITE=4)
    mov edi, 0xD2800000; call a64_emit32    # x0 = NULL
    mov edi, 0xAA1603E1; call a64_emit32    # x1 = mapped_bytes
    mov edi, 0xD2860002; call a64_emit32    # x2 = 0x3000
    mov edi, 0xD2800083; call a64_emit32    # x3 = 4
    mov edi, WIN_IAT_VIRTUAL_ALLOC; call a64_emit_win_call
    jmp .Lavh_grow_have_buf
.Lavh_grow_uefi:
    # UEFI AArch64: BootServices->AllocatePool(EfiLoaderData=2, mapped_bytes, &buf) + zero-fill
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, r13d; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 0xF9403138; call a64_emit32    # ldr x24, [x9, #0x60] (BootServices)
    mov edi, 0xD10043FF; call a64_emit32    # sub sp, sp, #16
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (EfiLoaderData)
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22 (mapped_bytes)
    mov edi, 0x910003E2; call a64_emit32    # mov x2, sp (&new_raw)
    mov edi, 0xF9402308; call a64_emit32    # ldr x8, [x24, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov edi, 0xB4000040; call a64_emit32    # cbz x0, +8 (EFI_SUCCESS)
    mov edi, 0xD4200000; call a64_emit32    # brk #0
    mov edi, 0xF94003E0; call a64_emit32    # ldr x0, [sp] (new_raw)
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0
    mov edi, 0x8B16000A; call a64_emit32    # add x10, x0, x22
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF800853F; call a64_emit32    # str xzr, [x9], #8
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph      # b.lo zero_loop
    mov edi, eax; mov esi, r13d; call a64_patch_b19
.Lavh_grow_have_buf:
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x5400004C; call a64_emit32    # b.gt +8
    mov edi, 0xD4200000; call a64_emit32    # brk #0
    mov edi, 0xF9000016; call a64_emit32    # str x22, [x0, #0]
    mov edi, 0xF900041F; call a64_emit32    # str xzr, [x0, #8]
    mov edi, 0x91004017; call a64_emit32    # add x23, x0, #16 (new_ptr)
    # Copy old buffer & munmap/FreePool if old_ptr != 0
    mov edi, 0xF9400275; call a64_emit32    # ldr x21, [x19, #0] (old_ptr)
    mov edi, 21; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xF9400662; call a64_emit32    # ldr x2, [x19, #8] (old_len)
    mov edi, 0x9B147C42; call a64_emit32    # mul x2, x2, x20 (copy_bytes)
    mov edi, 0xAA1703E0; call a64_emit32    # mov x0, x23 (dst)
    mov edi, 0xAA1503E1; call a64_emit32    # mov x1, x21 (src)
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xD10042A0; call a64_emit32    # sub x0, x21, #16 (old_raw)
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lavh_grow_free_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lavh_grow_free_win
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0] (old_mapped)
    mov edi, 0xF140043F; call a64_emit32    # cmp x1, #4096 (sub-page slab?)
    mov edi, 2; call a64_emit_bcond_ph; push rax # [F0] b.hs do_unmap
    # Return old sub-page slot to free_head[ctz(x1)-6]
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418508; call a64_emit32    # add x8, x8, #0x61, lsl #12
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x885FFD09; call a64_emit32    # ldaxr w9, [x8]
    mov edi, 9; call a64_emit_cbnz_ph; mov r15, rax
    mov edi, 0x880AFD0B; call a64_emit32    # stlxr w10, w11, [x8]
    mov edi, 10; call a64_emit_cbz_ph; push rax # [F1]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD503203F; call a64_emit32    # yield
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [F1]
    mov edi, 0xDAC00029; call a64_emit32    # rbit x9, x1
    mov edi, 0xDAC01129; call a64_emit32    # clz x9, x9
    mov edi, 0xD1001929; call a64_emit32    # sub x9, x9, #6
    mov edi, 0x9100810A; call a64_emit32    # add x10, x8, #0x20
    mov edi, 0xF869794B; call a64_emit32    # ldr x11, [x10, x9, lsl #3]
    mov edi, 0xF900040B; call a64_emit32    # str x11, [x0, #8]
    mov edi, 0xF8297940; call a64_emit32    # str x0, [x10, x9, lsl #3]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    call a64_emit_b_ph; push rax            # [F2] b free_done
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [F0]
    mov edi, 215; mov esi, 73; call a64_emit_syscall
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [F2]
    add rsp, 8                              # discard [F0]
    jmp .Lavh_grow_free_done
.Lavh_grow_free_win:
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2900002; call a64_emit32    # x2 = 0x8000 (MEM_RELEASE)
    mov edi, WIN_IAT_VIRTUAL_FREE; call a64_emit_win_call
    jmp .Lavh_grow_free_done
.Lavh_grow_free_uefi:
    mov edi, 0xF9402708; call a64_emit32    # ldr x8, [x24, #0x48] (FreePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
.Lavh_grow_free_done:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    je 16f
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 16f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 11f
16: pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [A] mremap_done
11: # actual_cap = (mapped_bytes - 16) / elem_size
    mov edi, 0xD10042C9; call a64_emit32    # sub x9, x22, #16
    mov edi, 0x9AD40929; call a64_emit32    # udiv x9, x9, x20
    mov edi, 0xF9000277; call a64_emit32    # str x23, [x19, #0]
    mov edi, 0xF9000A69; call a64_emit32    # str x9, [x19, #16]
    mov edi, 0xA8C163F7; call a64_emit32    # ldp x23, x24, [sp], #16
    mov edi, 0xA8C15BF5; call a64_emit32    # ldp x21, x22, [sp], #16
    mov edi, 0xA8C153F3; call a64_emit32    # ldp x19, x20, [sp], #16
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_VEC_FREE(x0=&vec)
.Lavh_free:
    bt rbx, HELPER_VEC_FREE
    jnc .Lavh_push
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_FREE * 8], rax
    mov edi, 0xF9400009; call a64_emit32    # ldr x9, [x0, #0] (ptr)
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xF900001F; call a64_emit32    # str xzr, [x0, #0]
    mov edi, 0xF900041F; call a64_emit32    # str xzr, [x0, #8]
    mov edi, 0xF900081F; call a64_emit32    # str xzr, [x0, #16]
    mov edi, 0xD1004120; call a64_emit32    # sub x0, x9, #16
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lavh_free_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lavh_free_win
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0]
    # Linux & macOS ARM64: sub-page small objects (< 4096B) return to free_head[cls] with 0 syscalls!
    cmp qword ptr [rip + g_bss_size], 0x62000
    jae 12f
    mov qword ptr [rip + g_bss_size], 0x62000
12: mov edi, 0xF140043F; call a64_emit32    # cmp x1, #4096
    mov edi, 2; call a64_emit_bcond_ph; push rax # [VF0] b.hs big_free
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418508; call a64_emit32    # add x8, x8, #0x61, lsl #12
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x885FFD09; call a64_emit32    # ldaxr w9, [x8]
    mov edi, 9; call a64_emit_cbnz_ph; mov r15, rax
    mov edi, 0x880AFD0B; call a64_emit32    # stlxr w10, w11, [x8]
    mov edi, 10; call a64_emit_cbz_ph; push rax # [VF1]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD503203F; call a64_emit32    # yield
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [VF1]
    mov edi, 0xDAC00029; call a64_emit32    # rbit x9, x1
    mov edi, 0xDAC01129; call a64_emit32    # clz x9, x9
    mov edi, 0xD1001929; call a64_emit32    # sub x9, x9, #6
    mov edi, 0x9100810A; call a64_emit32    # add x10, x8, #0x20
    mov edi, 0xF869794B; call a64_emit32    # ldr x11, [x10, x9, lsl #3]
    mov edi, 0xF900040B; call a64_emit32    # str x11, [x0, #8]
    mov edi, 0xF8297940; call a64_emit32    # str x0, [x10, x9, lsl #3]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    call a64_emit_b_ph; push rax            # [VF2] b free_done
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [VF0]
    mov edi, 9; mov esi, 262144; call a64_mov_imm64
    mov edi, 0xEB09003F; call a64_emit32    # cmp x1, #262144 (256 KiB 1-slot cache; larger buffers unmap immediately!)
    mov edi, 8; call a64_emit_bcond_ph; push rax # [1] b.hi munmap
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418508; call a64_emit32    # add x8, x8, #0x61, lsl #12
    mov edi, 0x5280002B; call a64_emit32    # mov w11, #1
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x885FFD09; call a64_emit32    # ldaxr w9, [x8]
    mov edi, 9; call a64_emit_cbnz_ph; mov r15, rax
    mov edi, 0x880AFD0B; call a64_emit32    # stlxr w10, w11, [x8]
    mov edi, 10; call a64_emit_cbz_ph; push rax # [2] acquired
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD503203F; call a64_emit32    # yield
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2] acquired
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8]
    mov edi, 9; call a64_emit_cbnz_ph; push rax # [3] full -> unlock & munmap
    mov edi, 0xF9000500; call a64_emit32    # str x0, [x8, #8]
    mov edi, 0xF9000901; call a64_emit32    # str x1, [x8, #16]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    call a64_emit_b_ph; push rax            # [4] b free_done
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    mov edi, 0x889FFD1F; call a64_emit32    # stlr wzr, [x8]
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 215; mov esi, 73; call a64_emit_syscall
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [4]
    add rsp, 16                             # discard [3],[1]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [VF2]
    add rsp, 8                              # discard [VF0]
    jmp .Lavh_free_done
.Lavh_free_win:
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2900002; call a64_emit32    # x2 = 0x8000
    mov edi, WIN_IAT_VIRTUAL_FREE; call a64_emit_win_call
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    jmp .Lavh_free_done
.Lavh_free_uefi:
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, r14d; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 0xF9400D0A; call a64_emit32    # ldr x10, [x8, #24] (UEFI_DATA_RSP)
    mov edi, 0xB400008A; call a64_emit32    # cbz x10, +16 (skip FreePool)
    mov edi, 0xF940312A; call a64_emit32    # ldr x10, [x9, #0x60] (BootServices)
    mov edi, 0xF9402548; call a64_emit32    # ldr x8, [x10, #0x48] (FreePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
.Lavh_free_done:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_VEC_PUSH(x0=&vec, x1=val, x2=elem_size)
.Lavh_push:
    bt rbx, HELPER_VEC_PUSH
    jnc .Lavh_pop
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_PUSH * 8], rax
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8] (len)
    mov edi, 0xF940080A; call a64_emit32    # ldr x10, [x0, #16] (cap)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph; mov r13, rax # b.lo store
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]!
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2
    mov edi, 0x91000521; call a64_emit32    # add x1, x9, #1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov edi, 0xAA1503E2; call a64_emit32    # mov x2, x21
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8]
    mov edi, 0xA8C15BF5; call a64_emit32    # ldp x21, x22, [sp], #16
    mov edi, 0xA8C153F3; call a64_emit32    # ldp x19, x20, [sp], #16
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF940000B; call a64_emit32    # ldr x11, [x0, #0] (ptr)
    mov edi, 0x9B027D2A; call a64_emit32    # mul x10, x9, x2 (byte_off)
    mov edi, 0xF100205F; call a64_emit32    # cmp x2, #8
    mov edi, 0; call a64_emit_bcond_ph; push rax # [1] s8
    mov edi, 0xF100105F; call a64_emit32    # cmp x2, #4
    mov edi, 0; call a64_emit_bcond_ph; push rax # [2] s4
    mov edi, 0xF100085F; call a64_emit32    # cmp x2, #2
    mov edi, 0; call a64_emit_bcond_ph; push rax # [3] s2
    mov edi, 0x382A6961; call a64_emit32    # strb w1, [x11, x10]
    call a64_emit_b_ph; push rax            # [4] done
    pop r15; pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    mov edi, 0x782A6961; call a64_emit32    # strh w1, [x11, x10]
    call a64_emit_b_ph; push rax            # [5] done
    pop r14; pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 0xB82A6961; call a64_emit32    # str w1, [x11, x10]
    call a64_emit_b_ph; mov r13, rax        # [6] done
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xF82A6961; call a64_emit32    # str x1, [x11, x10]
    # All store widths join at the length increment. a64_patch_b26 clobbers rax.
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_VEC_POP(x0=&vec, x1=&out_opt, x2=elem_ty) -> x0=&out_opt
.Lavh_pop:
    bt rbx, HELPER_VEC_POP
    jnc .Lavh_sba
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_POP * 8], rax
    mov edi, 0xF940040A; call a64_emit32    # ldr x10, [x0, #8] (len)
    mov edi, 10; call a64_emit_cbz_ph; push rax # [1] none
    mov edi, 0xD100054A; call a64_emit32    # sub x10, x10, #1
    mov edi, 0xF900040A; call a64_emit32    # str x10, [x0, #8]
    mov edi, 0xF9400009; call a64_emit32    # ldr x9, [x0, #0] (ptr)
    # Branch on elem_ty in x2
    mov edi, 0xF100145F; call a64_emit32    # cmp x2, #5 (TY_I8)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [2]
    mov edi, 0xF100185F; call a64_emit32    # cmp x2, #6 (TY_I16)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [3]
    mov edi, 0xF1001C5F; call a64_emit32    # cmp x2, #7 (TY_I32)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [4]
    mov edi, 0xF100085F; call a64_emit32    # cmp x2, #2 (TY_BOOL)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [5]
    mov edi, 0xF100205F; call a64_emit32    # cmp x2, #8 (TY_U8)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [6]
    mov edi, 0xF100245F; call a64_emit32    # cmp x2, #9 (TY_U16)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [7]
    mov edi, 0xF100285F; call a64_emit32    # cmp x2, #10 (TY_U32)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [8]
    mov edi, 0xF100305F; call a64_emit32    # cmp x2, #12 (TY_F32)
    mov edi, 0; call a64_emit_bcond_ph; push rax # [9]
    # 64-bit load
    mov edi, 0xF86A7923; call a64_emit32    # ldr x3, [x9, x10, lsl #3]
    call a64_emit_b_ph; push rax            # [10] some
    # u32/f32
    pop r15
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [8]
    mov edi, 0xB86A7923; call a64_emit32    # ldr w3, [x9, x10, lsl #2]
    call a64_emit_b_ph; push rax            # [s1]
    # u16
    pop r14
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [7]
    mov edi, 0x786A7923; call a64_emit32    # ldrh w3, [x9, x10, lsl #1]
    call a64_emit_b_ph; push rax            # [s2]
    # u8/bool
    pop r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [6]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [5]
    mov edi, 0x386A6923; call a64_emit32    # ldrb w3, [x9, x10]
    call a64_emit_b_ph; push rax            # [s3]
    # i32
    pop rdx; push r15; push r14; push r13; push rdx
    mov rax, qword ptr [rsp + 32]           # [4]
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB8AA7923; call a64_emit32    # ldrsw x3, [x9, x10, lsl #2]
    call a64_emit_b_ph; push rax            # [s4]
    # i16
    mov rax, qword ptr [rsp + 48]           # [3]
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x78AA7923; call a64_emit32    # ldrsh x3, [x9, x10, lsl #1]
    call a64_emit_b_ph; push rax            # [s5]
    # i8
    mov rax, qword ptr [rsp + 64]           # [2]
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x38AA6923; call a64_emit32    # ldrsb x3, [x9, x10]
    # some:
    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [s5]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [s4]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [s3]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [s2]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [s1]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [10]
    add rsp, 24                             # discard [4],[3],[2]
    mov edi, 0xD2800024; call a64_emit32    # mov x4, #1
    mov edi, 0xF9000024; call a64_emit32    # str x4, [x1, #0]
    mov edi, 0xF9000423; call a64_emit32    # str x3, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # none:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xF900003F; call a64_emit32    # str xzr, [x1, #0]
    mov edi, 0xF900043F; call a64_emit32    # str xzr, [x1, #8]
    mov edi, 0xAA0103E0; call a64_emit32    # mov x0, x1
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_SB_APPEND(x0=&sb, x1=s) - fast zero-spill path when cap suffices
.Lavh_sba:
    bt rbx, HELPER_SB_APPEND
    jnc .Lavh_sbb
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND * 8], rax
    # Inline strlen(x1) into x11
    mov edi, 0xD280000B; call a64_emit32    # mov x11, #0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x386B682C; call a64_emit32    # ldrb w12, [x1, x11]
    mov edi, 12; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x9100056B; call a64_emit32    # add x11, x11, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 11; call a64_emit_cbnz_ph; push rax
    mov edi, 0xD65F03C0; call a64_emit32    # empty string: ret
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8] (len)
    mov edi, 0x8B0B012A; call a64_emit32    # add x10, x9, x11
    mov edi, 0x9100054A; call a64_emit32    # add x10, x10, #1 (need)
    mov edi, 0xF940080C; call a64_emit32    # ldr x12, [x0, #16] (cap)
    mov edi, 0xEB0C015F; call a64_emit32    # cmp x10, x12
    mov edi, 9; call a64_emit_bcond_ph; mov r13, rax # b.ls copy
    # Slow grow path
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &sb
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = s
    mov edi, 0xAA0B03F5; call a64_emit32    # x21 = slen
    mov edi, 0xAA0A03E1; call a64_emit32    # x1 = need
    mov edi, 0xD2800022; call a64_emit32    # x2 = 1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xAA1403E1; call a64_emit32
    mov edi, 0xAA1503EB; call a64_emit32    # x11 = slen
    mov edi, 0xF9400409; call a64_emit32    # x9 = len
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    # Fast copy: x0=&sb, x1=s, x9=len, x11=slen
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF940000C; call a64_emit32    # ldr x12, [x0, #0] (data)
    mov edi, 0x8B09018C; call a64_emit32    # add x12, x12, x9 (dst)
    mov edi, 0x8B0B0129; call a64_emit32    # add x9, x9, x11 (new len)
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x3840142D; call a64_emit32    # ldrb w13, [x1], #1
    mov edi, 0x3800158D; call a64_emit32    # strb w13, [x12], #1
    mov edi, 0xF100056B; call a64_emit32    # subs x11, x11, #1
    mov edi, 1; call a64_emit_bcond_ph; mov edi, eax; mov esi, r14d; call a64_patch_b19
    mov edi, 0x3900019F; call a64_emit32    # strb wzr, [x12]
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_SB_APPEND_BYTE(x0=&sb, x1=u8)
.Lavh_sbb:
    bt rbx, HELPER_SB_APPEND_BYTE
    jnc .Lavh_sbi
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND_BYTE * 8], rax
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8]
    mov edi, 0x9100092A; call a64_emit32    # add x10, x9, #2
    mov edi, 0xF940080B; call a64_emit32    # ldr x11, [x0, #16]
    mov edi, 0xEB0B015F; call a64_emit32    # cmp x10, x11
    mov edi, 9; call a64_emit_bcond_ph; mov r13, rax # b.ls store
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &sb
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = b
    mov edi, 0xAA0A03E1; call a64_emit32    # x1 = need
    mov edi, 0xD2800022; call a64_emit32    # x2 = 1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xAA1403E1; call a64_emit32
    mov edi, 0xF9400409; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF940000B; call a64_emit32    # ldr x11, [x0, #0]
    mov edi, 0x8B09016B; call a64_emit32    # add x11, x11, x9
    mov edi, 0x39000161; call a64_emit32    # strb w1, [x11, #0]
    mov edi, 0x3900057F; call a64_emit32    # strb wzr, [x11, #1]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_SB_APPEND_INT(x0=&sb, x1=i64) - zero-alloc direct formatter with div-free 0..255 fast path
.Lavh_sbi:
    bt rbx, HELPER_SB_APPEND_INT
    jnc .Lavh_sbt
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND_INT * 8], rax
    mov edi, 0xF9400409; call a64_emit32    # ldr x9, [x0, #8] (len)
    mov edi, 0x9100612A; call a64_emit32    # add x10, x9, #24 (need)
    mov edi, 0xF940080B; call a64_emit32    # ldr x11, [x0, #16] (cap)
    mov edi, 0xEB0B015F; call a64_emit32    # cmp x10, x11
    mov edi, 9; call a64_emit_bcond_ph; mov r13, rax # b.ls fast
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &sb
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = n
    mov edi, 0xAA0A03E1; call a64_emit32    # x1 = need
    mov edi, 0xD2800022; call a64_emit32    # x2 = 1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xAA1403E1; call a64_emit32
    mov edi, 0xF9400409; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF940000A; call a64_emit32    # ldr x10, [x0, #0] (data)
    mov edi, 0x8B09014B; call a64_emit32    # add x11, x10, x9 (dst)
    # Fast div-free path for 0 <= n <= 255
    mov edi, 0xF103FC3F; call a64_emit32    # cmp x1, #255
    mov edi, 8; call a64_emit_bcond_ph; push rax # b.hi general (unsigned -> rejects <0 and >255!)
    mov edi, 0xF100283F; call a64_emit32    # cmp x1, #10
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs ge10
    # 0..9 (1 digit)
    mov edi, 0x1100C02C; call a64_emit32    # add w12, w1, #'0'
    mov edi, 0x3900016C; call a64_emit32    # strb w12, [x11, #0]
    mov edi, 0x3900057F; call a64_emit32    # strb wzr, [x11, #1]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # ge10:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF101903F; call a64_emit32    # cmp x1, #100
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs ge100
    # 10..99 (2 digits: tens = (n * 205) >> 11)
    mov edi, 0xD28019AC; call a64_emit32    # mov x12, #205
    mov edi, 0x9B0C7C2D; call a64_emit32    # mul x13, x1, x12
    mov edi, 0xD34BFDAD; call a64_emit32    # lsr x13, x13, #11
    mov edi, 0xD280014E; call a64_emit32    # mov x14, #10
    mov edi, 0x9B0E85AE; call a64_emit32    # msub x14, x13, x14, x1
    mov edi, 0x1100C1AD; call a64_emit32    # add w13, w13, #'0'
    mov edi, 0x1100C1CE; call a64_emit32    # add w14, w14, #'0'
    mov edi, 0x3900016D; call a64_emit32    # strb w13, [x11, #0]
    mov edi, 0x3900056E; call a64_emit32    # strb w14, [x11, #1]
    mov edi, 0x3900097F; call a64_emit32    # strb wzr, [x11, #2]
    mov edi, 0x91000929; call a64_emit32    # add x9, x9, #2
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # ge100 (100..255: 3 digits)
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD280002C; call a64_emit32    # mov x12, #1
    mov edi, 0xD1019021; call a64_emit32    # sub x1, x1, #100
    mov edi, 0xF101903F; call a64_emit32    # cmp x1, #100
    mov edi, 3; call a64_emit_bcond_ph; mov r14, rax # b.lo lt200
    mov edi, 0xD280004C; call a64_emit32    # mov x12, #2
    mov edi, 0xD1019021; call a64_emit32    # sub x1, x1, #100
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x1100C18C; call a64_emit32    # add w12, w12, #'0'
    mov edi, 0x3900016C; call a64_emit32    # strb w12, [x11, #0]
    mov edi, 0xD28019AC; call a64_emit32    # mov x12, #205
    mov edi, 0x9B0C7C2D; call a64_emit32    # mul x13, x1, x12
    mov edi, 0xD34BFDAD; call a64_emit32    # lsr x13, x13, #11
    mov edi, 0xD280014E; call a64_emit32    # mov x14, #10
    mov edi, 0x9B0E85AE; call a64_emit32    # msub x14, x13, x14, x1
    mov edi, 0x1100C1AD; call a64_emit32    # add w13, w13, #'0'
    mov edi, 0x1100C1CE; call a64_emit32    # add w14, w14, #'0'
    mov edi, 0x3900056D; call a64_emit32    # strb w13, [x11, #1]
    mov edi, 0x3900096E; call a64_emit32    # strb w14, [x11, #2]
    mov edi, 0x39000D7F; call a64_emit32    # strb wzr, [x11, #3]
    mov edi, 0x91000D29; call a64_emit32    # add x9, x9, #3
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    # general i64 (zero-alloc via 32B stack scratch)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0xF100003F; call a64_emit32    # cmp x1, #0
    mov edi, 10; call a64_emit_bcond_ph; mov r13, rax # b.ge pos
    mov edi, 0xD28005AC; call a64_emit32    # mov x12, #45 ('-')
    mov edi, 0x3800156C; call a64_emit32    # strb w12, [x11], #1
    mov edi, 0xCB0103E1; call a64_emit32    # neg x1, x1
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910083EC; call a64_emit32    # add x12, sp, #32
    mov edi, 0xD280014D; call a64_emit32    # mov x13, #10
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x9ACD082E; call a64_emit32    # udiv x14, x1, x13
    mov edi, 0x9B0D85CF; call a64_emit32    # msub x15, x14, x13, x1
    mov edi, 0x9100C1EF; call a64_emit32    # add x15, x15, #'0'
    mov edi, 0x381FFD8F; call a64_emit32    # strb w15, [x12, #-1]!
    mov edi, 0xAA0E03E1; call a64_emit32    # mov x1, x14
    mov edi, 1; call a64_emit_cbnz_ph; mov edi, eax; mov esi, r14d; call a64_patch_b19
    mov edi, 0x910083EE; call a64_emit32    # add x14, sp, #32
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB0E019F; call a64_emit32    # cmp x12, x14
    mov edi, 10; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0x3840158F; call a64_emit32    # ldrb w15, [x12], #1
    mov edi, 0x3800156F; call a64_emit32    # strb w15, [x11], #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x3900017F; call a64_emit32    # strb wzr, [x11]
    mov edi, 0xCB0A0169; call a64_emit32    # sub x9, x11, x10
    mov edi, 0xF9000409; call a64_emit32    # str x9, [x0, #8]
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # HELPER_SB_TO_STR(x0=&sb) -> x0=NUL-terminated str
.Lavh_sbt:
    bt rbx, HELPER_SB_TO_STR
    jnc .Lavh_spl
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_TO_STR * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &sb
    mov edi, 0xF9400674; call a64_emit32    # ldr x20, [x19, #8]
    mov edi, 0x91000680; call a64_emit32    # add x0, x20, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = dst
    mov edi, 0xF9400261; call a64_emit32    # ldr x1, [x19, #0]
    mov edi, 0xAA1403E2; call a64_emit32    # mov x2, x20
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_STR_SPLIT(x0=s, x1=delim, x2=&out_vec) -> x0=&out_vec
.Lavh_spl:
    bt rbx, HELPER_STR_SPLIT
    jnc .Lavh_rl
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SPLIT * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32    # x19=s, x20=delim
    mov edi, 0xA9BF5BF5; call a64_emit32    # x21=out_vec, x22=slen
    mov edi, 0xA9BF63F7; call a64_emit32    # x23=dlen, x24=start
    mov edi, 0xA9BF6BF9; call a64_emit32    # x25=pos, x26=max_pos
    mov edi, 0xAA0003F3; call a64_emit32
    mov edi, 0xAA0103F4; call a64_emit32
    mov edi, 0xAA0203F5; call a64_emit32
    mov edi, 0xAA1503E0; call a64_emit32    # free old out_vec
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = slen
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F7; call a64_emit32    # x23 = dlen
    mov edi, 23; call a64_emit_cbnz_ph; mov r13, rax # cbnz x23, nonempty
    # Empty delimiter: 1-byte pieces
    mov edi, 0xD2800018; call a64_emit32    # x24 = 0
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB16031F; call a64_emit32    # cmp x24, x22
    mov edi, 2; call a64_emit_bcond_ph; push rax # [1] b.hs done
    mov edi, 0xD2800040; call a64_emit32    # x0 = 2
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x38786A69; call a64_emit32    # ldrb w9, [x19, x24]
    mov edi, 0x39000009; call a64_emit32    # strb w9, [x0, #0]
    mov edi, 0x3900041F; call a64_emit32    # strb wzr, [x0, #1]
    mov edi, 0xAA0003E1; call a64_emit32    # x1 = piece
    mov edi, 0xAA1503E0; call a64_emit32    # x0 = out_vec
    mov edi, 0xD2800102; call a64_emit32    # x2 = 8
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x91000718; call a64_emit32    # add x24, x24, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    # Nonempty delimiter:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800018; call a64_emit32    # x24 = start = 0
    mov edi, 0xD2800019; call a64_emit32    # x25 = pos = 0
    mov edi, 0xCB1702DA; call a64_emit32    # sub x26, x22, x23 (max_pos)
    mov r13, qword ptr [rip + g_code_len]   # outer loop
    mov edi, 0xEB1A033F; call a64_emit32    # cmp x25, x26
    mov edi, 12; call a64_emit_bcond_ph; push rax # [2] b.gt final
    # Compare s[pos..+dlen] with delim[0..dlen]
    mov edi, 0x8B190269; call a64_emit32    # add x9, x19, x25
    mov edi, 0xD280000A; call a64_emit32    # x10 = 0
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB17015F; call a64_emit32    # cmp x10, x23
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax # b.hs matched
    mov edi, 0x386A692B; call a64_emit32    # ldrb w11, [x9, x10]
    mov edi, 0x386A6A8C; call a64_emit32    # ldrb w12, [x20, x10]
    mov edi, 0x6B0C017F; call a64_emit32    # cmp w11, w12
    mov edi, 1; call a64_emit_bcond_ph; push rax # [3] b.ne nomatch
    mov edi, 0x9100054A; call a64_emit32    # add x10, x10, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    # matched:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB180329; call a64_emit32    # sub x9, x25, x24 (part_len)
    mov edi, 0x91000520; call a64_emit32    # add x0, x9, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003E9; call a64_emit32    # x9 = piece (saved in x10? wait: push x0!)
    call a64_push_x0
    mov edi, 0x8B180261; call a64_emit32    # add x1, x19, x24
    mov edi, 0xCB180322; call a64_emit32    # sub x2, x25, x24
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 1; call a64_pop                # x1 = piece
    mov edi, 0xAA1503E0; call a64_emit32    # x0 = out_vec
    mov edi, 0xD2800102; call a64_emit32    # x2 = 8
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x8B170339; call a64_emit32    # add x25, x25, x23
    mov edi, 0xAA1903F8; call a64_emit32    # mov x24, x25
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # nomatch:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    mov edi, 0x91000739; call a64_emit32    # add x25, x25, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # final piece:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 0xCB1802C9; call a64_emit32    # sub x9, x22, x24 (part_len)
    mov edi, 0x91000520; call a64_emit32    # add x0, x9, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    call a64_push_x0
    mov edi, 0x8B180261; call a64_emit32    # add x1, x19, x24
    mov edi, 0xCB1802C2; call a64_emit32    # sub x2, x22, x24
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 1; call a64_pop                # x1 = piece
    mov edi, 0xAA1503E0; call a64_emit32    # x0 = out_vec
    mov edi, 0xD2800102; call a64_emit32    # x2 = 8
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    # done:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21 (out_vec)
    mov edi, 0xA8C16BF9; call a64_emit32
    mov edi, 0xA8C163F7; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_FS_READ_LINE(x0=&out_opt) -> x0=&out_opt
.Lavh_rl:
    bt rbx, HELPER_FS_READ_LINE
    jnc .Lavh_cln
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Lavh_rl_posix
    mov rdi, r12
    call a64_win_emit_fs_read_line
    jmp .Lavh_cln
.Lavh_rl_posix:
    cmp qword ptr [rip + g_target], TARGET_LINUX_ARM64
    jne .Lavh_rl_mac
    # Linux ARM64: 4 KiB BSS-buffered fs.readLine() at bss+0x62000 (1 syscall / 4 KiB!)
    cmp qword ptr [rip + g_bss_size], 0x64000
    jae 13f
    mov qword ptr [rip + g_bss_size], 0x64000
13: mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_LINE * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]! (x19=&out_opt, x20=got_any)
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]! (x21=sb_used, x22=bss_buf)
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32 ([sp..sp+23]=sb)
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &out_opt
    mov edi, 0xD2800014; call a64_emit32    # x20 = 0 (got_any)
    mov edi, 0xD2800015; call a64_emit32    # x21 = 0 (sb_used)
    mov edi, 0xF90003FF; call a64_emit32    # sb = {0, 0, 0}
    mov edi, 0xF90007FF; call a64_emit32
    mov edi, 0xF9000BFF; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000016; call a64_emit32    # adrp x22, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418AD6; call a64_emit32    # add x22, x22, #0x62, lsl #12
    # Main buffer loop
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF94002C9; call a64_emit32    # ldr x9, [x22, #0] (pos)
    mov edi, 0xF94006CA; call a64_emit32    # ldr x10, [x22, #8] (end)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 3; call a64_emit_bcond_ph; push rax # [1] b.lo have_bytes
    # Refill 4096 bytes from stdin
    mov edi, 0xD2800000; call a64_emit32    # x0 = 0 (stdin)
    mov edi, 0x910042C1; call a64_emit32    # add x1, x22, #16
    mov edi, 0xD2820002; call a64_emit32    # mov x2, #4096
    mov edi, 0xD28007E8; call a64_emit32    # mov x8, #63 (SYS_read)
    mov edi, 0xD4000001; call a64_emit32    # svc #0
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; push rax # [2] b.le eof
    mov edi, 0xD2800009; call a64_emit32    # x9 = 0
    mov edi, 0xAA0003EA; call a64_emit32    # x10 = bytes_read
    mov edi, 0xF90002DF; call a64_emit32    # str xzr, [x22, #0]
    mov edi, 0xF90006CA; call a64_emit32    # str x10, [x22, #8]
    # have_bytes: x9=pos, x10=end (x9 < x10)
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xD2800034; call a64_emit32    # x20 = 1 (got_any)
    mov edi, 0x910042CB; call a64_emit32    # add x11, x22, #16 (buf_base)
    mov edi, 0xAA0903EC; call a64_emit32    # mov x12, x9 (scan)
    mov r14, qword ptr [rip + g_code_len]   # scan for '\n'
    mov edi, 0xEB0A019F; call a64_emit32    # cmp x12, x10
    mov edi, 2; call a64_emit_bcond_ph; push rax # [3] b.hs no_nl
    mov edi, 0x386C696D; call a64_emit32    # ldrb w13, [x11, x12]
    mov edi, 0x710029BF; call a64_emit32    # cmp w13, #10 ('\n')
    mov edi, 0; call a64_emit_bcond_ph; push rax # [4] b.eq found_nl
    mov edi, 0x9100058C; call a64_emit32    # add x12, x12, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    # found_nl: x9=pos, x12=nl_idx, x11=buf_base
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [4]
    mov edi, 0x9100058D; call a64_emit32    # add x13, x12, #1 (next_pos)
    mov edi, 0xF90002CD; call a64_emit32    # str x13, [x22, #0]
    mov edi, 0xCB09018E; call a64_emit32    # sub x14, x12, x9 (chunk_len)
    # Fast direct path when sb_used == 0: allocate exact line once, zero StringBuilder overhead!
    mov edi, 21; call a64_emit_cbnz_ph; push rax # [5] cbnz x21, append_sb_done
    mov edi, 14; call a64_emit_cbz_ph; push rax # [6] cbz x14, direct_alloc
    mov edi, 0xD100058F; call a64_emit32    # sub x15, x12, #1
    mov edi, 0x386F696D; call a64_emit32    # ldrb w13, [x11, x15]
    mov edi, 0x710035BF; call a64_emit32    # cmp w13, #13 ('\r')
    mov edi, 1; call a64_emit_bcond_ph; push rax # [7] b.ne direct_alloc
    mov edi, 0xD10005CE; call a64_emit32    # sub x14, x14, #1
    mov r14, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [7]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [6]
    # Save src (x11+x9) and len (x14) across HELPER_STR_ALLOC
    mov edi, 0x8B090161; call a64_emit32    # add x1, x11, x9
    mov edi, 0xA9BF3BE1; call a64_emit32    # stp x1, x14, [sp, #-16]!
    mov edi, 0x910005C0; call a64_emit32    # add x0, x14, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xA8C13BE1; call a64_emit32    # ldp x1, x14, [sp], #16
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0 (saved ptr)
    mov edi, 0xAA0E03E2; call a64_emit32    # mov x2, x14
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 0xD280002A; call a64_emit32    # mov x10, #1
    mov edi, 0xF900026A; call a64_emit32    # str x10, [x19, #0]
    mov edi, 0xF9000669; call a64_emit32    # str x9, [x19, #8]
    call a64_emit_b_ph; push rax            # [8] b exit
    # append_sb_done: sb was used, append final chunk x11+x9 (len x14), strip '\r', finish_sb
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [5]
    mov edi, 14; call a64_emit_cbz_ph; push rax # [9] cbz x14, strip_sb_cr
    mov edi, 0x8B090161; call a64_emit32    # add x1, x11, x9
    mov edi, 0xA9BF3BE1; call a64_emit32    # stp x1, x14, [sp, #-16]!
    mov edi, 0xF9400FE1; call a64_emit32    # ldr x1, [sp, #24] (sb.len, sp shifted +16)
    mov edi, 0x8B0E0021; call a64_emit32    # add x1, x1, x14
    mov edi, 0x910043E0; call a64_emit32    # add x0, sp, #16 (&sb)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xA8C13BE1; call a64_emit32    # ldp x1, x14, [sp], #16
    mov edi, 0xF94003E0; call a64_emit32    # ldr x0, [sp, #0] (sb.ptr)
    mov edi, 0xF94007EA; call a64_emit32    # ldr x10, [sp, #8] (sb.len)
    mov edi, 0x8B0A0000; call a64_emit32    # add x0, x0, x10
    mov edi, 0x8B0E014A; call a64_emit32    # add x10, x10, x14
    mov edi, 0xF90007EA; call a64_emit32    # str x10, [sp, #8]
    mov edi, 0xAA0E03E2; call a64_emit32    # mov x2, x14
    call a64_emit_memcpy_x0_x1_x2
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [9] strip_sb_cr
    mov edi, 0xF94007E9; call a64_emit32    # ldr x9, [sp, #8]
    mov edi, 9; call a64_emit_cbz_ph; push rax # [10] finish_sb
    mov edi, 0xF94003EA; call a64_emit32    # ldr x10, [sp, #0]
    mov edi, 0xD1000529; call a64_emit32    # sub x9, x9, #1
    mov edi, 0x3869694B; call a64_emit32    # ldrb w11, [x10, x9]
    mov edi, 0x7100357F; call a64_emit32    # cmp w11, #13
    mov edi, 1; call a64_emit_bcond_ph; push rax # [11] finish_sb
    mov edi, 0xF90007E9; call a64_emit32    # str x9, [sp, #8]
    call a64_emit_b_ph; push rax            # [12] finish_sb
    # no_nl: bulk append buf[pos..end] to sb, set pos=end, set x21=1, loop back to r13
    mov rdi, qword ptr [rsp + 40]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    mov edi, 0xF90002CA; call a64_emit32    # str x10, [x22, #0] (pos = end)
    mov edi, 0xD2800035; call a64_emit32    # x21 = 1 (sb_used)
    mov edi, 0xCB09014E; call a64_emit32    # sub x14, x10, x9 (chunk_len)
    mov edi, 0x8B090161; call a64_emit32    # add x1, x11, x9
    mov edi, 0xA9BF3BE1; call a64_emit32    # stp x1, x14, [sp, #-16]!
    mov edi, 0xF9400FE1; call a64_emit32    # ldr x1, [sp, #24]
    mov edi, 0x8B0E0021; call a64_emit32    # add x1, x1, x14
    mov edi, 0x910043E0; call a64_emit32    # add x0, sp, #16 (&sb)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xA8C13BE1; call a64_emit32    # ldp x1, x14, [sp], #16
    mov edi, 0xF94003E0; call a64_emit32    # ldr x0, [sp, #0]
    mov edi, 0xF94007EA; call a64_emit32    # ldr x10, [sp, #8]
    mov edi, 0x8B0A0000; call a64_emit32    # add x0, x0, x10
    mov edi, 0x8B0E014A; call a64_emit32    # add x10, x10, x14
    mov edi, 0xF90007EA; call a64_emit32    # str x10, [sp, #8]
    mov edi, 0xAA0E03E2; call a64_emit32    # mov x2, x14
    call a64_emit_memcpy_x0_x1_x2
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # eof:
    mov rdi, qword ptr [rsp + 48]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 20; call a64_emit_cbnz_ph; push rax # [13] finish_sb
    mov edi, 0xF900027F; call a64_emit32    # str xzr, [x19, #0]
    mov edi, 0xF900067F; call a64_emit32    # str xzr, [x19, #8]
    call a64_emit_b_ph; mov r15, rax        # b exit
    # finish_sb:
    mov r14, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [13]
    pop rdi; mov rsi, r14; call a64_patch_b26 # [12]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [11]
    pop rdi; mov rsi, r14; call a64_patch_b19 # [10]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xD2800029; call a64_emit32    # x9 = 1
    mov edi, 0xF9000269; call a64_emit32    # str x9, [x19, #0]
    mov edi, 0xF9000660; call a64_emit32    # str x0, [x19, #8]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    # exit:
    mov r14, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r14; call a64_patch_b26 # [8]
    mov edi, r15d; mov rsi, r14; call a64_patch_b26
    add rsp, 32                             # discard [5],[3],[2],[1]
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32
    jmp .Lavh_cln
.Lavh_rl_mac:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_READ_LINE * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32    # x19=&out_opt, x20=got_any
    mov edi, 0xD100C3FF; call a64_emit32    # sub sp, sp, #48 ([sp..sp+23]=sb, [sp+32]=ch)
    mov edi, 0xAA0003F3; call a64_emit32
    mov edi, 0xD2800014; call a64_emit32    # x20 = 0
    mov edi, 0xF90003FF; call a64_emit32    # sb = {0, 0, 0}
    mov edi, 0xF90007FF; call a64_emit32
    mov edi, 0xF9000BFF; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]   # read loop
    mov edi, 0xD2800000; call a64_emit32    # x0 = 0 (stdin)
    mov edi, 0x910083E1; call a64_emit32    # add x1, sp, #32
    mov edi, 0xD2800022; call a64_emit32    # x2 = 1
    mov edi, 63; mov esi, 3; call a64_emit_syscall
    xor r14d, r14d
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 10f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
10: mov edi, 2; call a64_emit_bcond_ph; mov r14, rax # b.cs eof (macOS/FreeBSD)
1:  mov edi, 0xF100041F; call a64_emit32    # cmp x0, #1
    mov edi, 1; call a64_emit_bcond_ph; push rax # [1] b.ne eof
    mov edi, 0xD2800034; call a64_emit32    # x20 = 1 (got_any)
    mov edi, 0x394083E1; call a64_emit32    # ldrb w1, [sp, #32]
    mov edi, 0x7100283F; call a64_emit32    # cmp w1, #10 ('\n')
    mov edi, 0; call a64_emit_bcond_ph; push rax # [2] b.eq done_line
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp (&sb)
    mov edi, HELPER_SB_APPEND_BYTE; xor esi, esi; call a64_emit_bl_helper
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    # done_line: strip trailing '\r'
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 0xF94007E9; call a64_emit32    # ldr x9, [sp, #8] (sb.len)
    mov edi, 9; call a64_emit_cbz_ph; push rax # [3] finish
    mov edi, 0xF94003EA; call a64_emit32    # ldr x10, [sp, #0]
    mov edi, 0xD1000529; call a64_emit32    # sub x9, x9, #1
    mov edi, 0x3869694B; call a64_emit32    # ldrb w11, [x10, x9]
    mov edi, 0x7100357F; call a64_emit32    # cmp w11, #13 ('\r')
    mov edi, 1; call a64_emit_bcond_ph; push rax # [4] finish
    mov edi, 0xF90007E9; call a64_emit32    # str x9, [sp, #8]
    call a64_emit_b_ph; push rax            # [5] finish
    # Both syscall errors and zero-byte reads finish a pending line.
    # a64_patch_b19 replaces rax with the code buffer, so keep the
    # shared destination in r13 after emitting the loop back edge.
    mov r13, qword ptr [rip + g_code_len]
    test r14, r14; jz 2f
    mov edi, r14d; mov rsi, r13; call a64_patch_b19
2:  mov rdi, qword ptr [rsp + 24]; mov rsi, r13; call a64_patch_b19 # [1]
    mov edi, 20; call a64_emit_cbnz_ph; push rax # [6] finish
    mov edi, 0xF900027F; call a64_emit32    # str xzr, [x19, #0]
    mov edi, 0xF900067F; call a64_emit32    # str xzr, [x19, #8]
    call a64_emit_b_ph; mov r15, rax        # exit
    # finish:
    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b19 # [6]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [5]
    pop rdi; mov rsi, r13; call a64_patch_b19 # [4]
    pop rdi; mov rsi, r13; call a64_patch_b19 # [3]
    add rsp, 8                              # discard [1]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xD2800029; call a64_emit32    # x9 = 1
    mov edi, 0xF9000269; call a64_emit32    # str x9, [x19, #0]
    mov edi, 0xF9000660; call a64_emit32    # str x0, [x19, #8]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    # exit:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0x9100C3FF; call a64_emit32    # add sp, sp, #48
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_VEC_CLONE(x0=&dst, x1=&src, x2=elem_size)
.Lavh_cln:
    bt rbx, HELPER_VEC_CLONE
    jnc .Lavh_mset
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_VEC_CLONE * 8], rax
    mov edi, 0xF900001F; call a64_emit32    # str xzr, [x0, #0]
    mov edi, 0xF900041F; call a64_emit32    # str xzr, [x0, #8]
    mov edi, 0xF900081F; call a64_emit32    # str xzr, [x0, #16]
    mov edi, 0xF9400429; call a64_emit32    # ldr x9, [x1, #8] (src.len)
    mov edi, 0xF100605F; call a64_emit32    # cmp x2, #24
    mov edi, 1; call a64_emit_bcond_ph; push rax # b.ne 1f
    mov edi, 0xF9400829; call a64_emit32    # ldr x9, [x1, #16] (src.cap for Map/Set)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &dst
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = &src
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = elem_size
    mov edi, 0xAA0903E1; call a64_emit32    # x1 = src.len or src.cap
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF9400682; call a64_emit32    # ldr x2, [x20, #8]
    mov edi, 0xF9000662; call a64_emit32    # str x2, [x19, #8]
    mov edi, 0xF10062BF; call a64_emit32    # cmp x21, #24
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 0xF9400A82; call a64_emit32    # ldr x2, [x20, #16]
    mov edi, 0xF9000A62; call a64_emit32    # str x2, [x19, #16]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9B157C42; call a64_emit32    # mul x2, x2, x21
    mov edi, 0xF9400260; call a64_emit32    # ldr x0, [x19, #0]
    mov edi, 0xF9400281; call a64_emit32    # ldr x1, [x20, #0]
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_MAP_SET(x0=&map, x1=key, x2=val, x3=is_str_key) -> x0 (1=inserted, 0=updated)
.Lavh_mset:
    bt rbx, HELPER_MAP_SET
    jnc .Lavh_mget
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_SET * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xA9BF53F3; call a64_emit32    # stp x19, x20, [sp, #-16]!
    mov edi, 0xA9BF5BF5; call a64_emit32    # stp x21, x22, [sp, #-16]!
    mov edi, 0xA9BF63F7; call a64_emit32    # stp x23, x24, [sp, #-16]!
    mov edi, 0xA9BF6BF9; call a64_emit32    # stp x25, x26, [sp, #-16]!
    mov edi, 0xA9BF73FB; call a64_emit32    # stp x27, x28, [sp, #-16]!
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32 (tmp map at [sp+0..24))
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &map
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = key
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = val
    mov edi, 0xAA0303F6; call a64_emit32    # x22 = is_str_key
    # Check grow: cap == 0 || (len + 1) * 4 > cap * 3
    mov edi, 0xF9400A78; call a64_emit32    # ldr x24, [x19, #16] (cap)
    mov edi, 24; call a64_emit_cbz_ph; push rax # [1] grow
    mov edi, 0xF9400669; call a64_emit32    # ldr x9, [x19, #8] (len)
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xD37EF529; call a64_emit32    # lsl x9, x9, #2
    mov edi, 0x8B18070A; call a64_emit32    # add x10, x24, x24, lsl #1 (cap * 3)
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 9; call a64_emit_bcond_ph; push rax # [2] b.ls do_ins
    # grow: new_cap (x25) = cap ? cap*2 : 16
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xD37FF319; call a64_emit32    # lsl x25, x24, #1
    mov edi, 25; call a64_emit_cbnz_ph; push rax
    mov edi, 0xD2800219; call a64_emit32    # mov x25, #16
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0]
    mov edi, 0xF90007FF; call a64_emit32    # str xzr, [sp, #8]
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1903E1; call a64_emit32    # mov x1, x25
    mov edi, 0xD2800302; call a64_emit32    # mov x2, #24
    mov edi, HELPER_VEC_GROW; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF9000BF9; call a64_emit32    # str x25, [sp, #16] (power-of-2 new_cap)
    # Rehash old entries
    mov edi, 0xF9400277; call a64_emit32    # ldr x23, [x19, #0] (old_ptr)
    mov edi, 23; call a64_emit_cbz_ph; push rax # [3] swap
    mov edi, 0xD280001A; call a64_emit32    # mov x26, #0 (i)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB18035F; call a64_emit32    # cmp x26, x24
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax # b.hs free_old
    mov edi, 0xD280030B; call a64_emit32    # mov x11, #24
    mov edi, 0x9B0B7F4A; call a64_emit32    # mul x10, x26, x11
    mov edi, 0x8B0A02EA; call a64_emit32    # add x10, x23, x10 (&old[i])
    mov edi, 0xF940014B; call a64_emit32    # ldr x11, [x10, #0]
    mov edi, 0xF100057F; call a64_emit32    # cmp x11, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax # b.ne rh_nx
    mov edi, 0xF940055B; call a64_emit32    # ldr x27, [x10, #8] (old_key)
    mov edi, 0xF940095C; call a64_emit32    # ldr x28, [x10, #16] (old_val)
    mov edi, 0xAA1B03E0; call a64_emit32    # mov x0, x27
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22
    call a64_emit_map_hash                  # -> x9 = hash
    mov edi, 0xD100072A; call a64_emit32    # sub x10, x25, #1 (mask)
    mov edi, 0x8A0A0129; call a64_emit32    # and x9, x9, x10
    mov edi, 0xF94003EC; call a64_emit32    # ldr x12, [sp, #0] (new_ptr)
    mov edi, 0xD280030D; call a64_emit32    # mov x13, #24
    push r13; push r14; push r15
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9B0D7D2E; call a64_emit32    # mul x14, x9, x13
    mov edi, 0x8B0E018E; call a64_emit32    # add x14, x12, x14
    mov edi, 0xF94001CF; call a64_emit32    # ldr x15, [x14, #0]
    mov edi, 15; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0x8A0A0129; call a64_emit32    # and x9, x9, x10
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop r15; pop r14; pop r13
    mov edi, 0xD280002F; call a64_emit32    # mov x15, #1
    mov edi, 0xF90001CF; call a64_emit32    # str x15, [x14, #0]
    mov edi, 0xF90005DB; call a64_emit32    # str x27, [x14, #8]
    mov edi, 0xF90009DC; call a64_emit32    # str x28, [x14, #16]
    mov edi, 0xF94007EF; call a64_emit32    # ldr x15, [sp, #8]
    mov edi, 0x910005EF; call a64_emit32    # add x15, x15, #1
    mov edi, 0xF90007EF; call a64_emit32    # str x15, [sp, #8]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9100075A; call a64_emit32    # add x26, x26, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3] swap
    mov edi, 0xF94003E9; call a64_emit32; mov edi, 0xF9000269; call a64_emit32
    mov edi, 0xF94007E9; call a64_emit32; mov edi, 0xF9000669; call a64_emit32
    mov edi, 0xF9400BE9; call a64_emit32; mov edi, 0xF9000A69; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2] do_ins
    pop rax
    # Probe & insert/update
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (key)
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22 (is_str)
    call a64_emit_map_hash                  # -> x9
    mov edi, 0xF9400A78; call a64_emit32    # ldr x24, [x19, #16] (cap / rem)
    mov edi, 0xD1000719; call a64_emit32    # sub x25, x24, #1 (mask)
    mov edi, 0x8A190137; call a64_emit32    # and x23, x9, x25 (idx)
    mov edi, 0x9280001A; call a64_emit32    # mov x26, #-1 (first_tomb)
    mov r13, qword ptr [rip + g_code_len]   # probe loop
    mov edi, 24; call a64_emit_cbz_ph; push rax # [A] put
    mov edi, 0xF940026B; call a64_emit32    # ldr x11, [x19, #0]
    mov edi, 0xD280030C; call a64_emit32    # mov x12, #24
    mov edi, 0x9B0C7EEB; call a64_emit32    # Wait: don't clobber x11! Use x10:
    sub qword ptr [rip + g_code_len], 4
    mov edi, 0x9B0C7EEA; call a64_emit32    # mul x10, x23, x12
    mov edi, 0x8B0A017B; call a64_emit32    # add x27, x11, x10 (&slot)
    mov edi, 0xF940036C; call a64_emit32    # ldr x12, [x27, #0] (state)
    mov edi, 12; call a64_emit_cbz_ph; push rax # [B] found_empty -> put
    mov edi, 0xF100099F; call a64_emit32    # cmp x12, #2
    mov edi, 1; call a64_emit_bcond_ph; push rax # [C] chk_eq
    mov edi, 0xB100075F; call a64_emit32    # cmn x26, #1
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 0xAA1703FA; call a64_emit32    # mov x26, x23
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call a64_emit_b_ph; push rax            # [D] pnext
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [C]
    mov edi, 0xF9400760; call a64_emit32    # ldr x0, [x27, #8]
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov edi, 22; call a64_emit_cbnz_ph; push rax # [E] str_cmp
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
    mov edi, 0; call a64_emit_bcond_ph; push rax # [F] upd
    call a64_emit_b_ph; push rax            # [G] pnext
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [E]
    mov edi, HELPER_STR_EQ; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0; call a64_emit_cbz_ph; push rax # [H] pnext
    # upd:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [F]
    mov edi, 0xF9000B75; call a64_emit32    # str x21, [x27, #16]
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    call a64_emit_b_ph; mov r14, rax        # j ret
    # pnext:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [H]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [G]
    pop rax; pop rax                        # [F],[E]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [D]
    pop rax                                 # [C]
    mov edi, 0x910006F7; call a64_emit32    # add x23, x23, #1
    mov edi, 0x8A1902F7; call a64_emit32    # and x23, x23, x25
    mov edi, 0xD1000718; call a64_emit32    # sub x24, x24, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # put:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [B]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [A]
    mov edi, 0xB100075F; call a64_emit32    # cmn x26, #1
    mov edi, 0; call a64_emit_bcond_ph; push rax
    mov edi, 0xAA1A03F7; call a64_emit32    # mov x23, x26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF940026B; call a64_emit32    # ldr x11, [x19, #0]
    mov edi, 0xD280030C; call a64_emit32    # mov x12, #24
    mov edi, 0x9B0C7EEA; call a64_emit32    # mul x10, x23, x12
    mov edi, 0x8B0A016A; call a64_emit32    # add x10, x11, x10
    mov edi, 0xD280002C; call a64_emit32    # mov x12, #1
    mov edi, 0xF900014C; call a64_emit32    # str x12, [x10, #0]
    mov edi, 0xF9000554; call a64_emit32    # str x20, [x10, #8]
    mov edi, 0xF9000955; call a64_emit32    # str x21, [x10, #16]
    mov edi, 0xF9400669; call a64_emit32    # ldr x9, [x19, #8]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0xF9000669; call a64_emit32    # str x9, [x19, #8]
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA8C173FB; call a64_emit32
    mov edi, 0xA8C16BF9; call a64_emit32
    mov edi, 0xA8C163F7; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_MAP_GET(x0=&map, x1=key, x2=out_opt_or_0, x3=is_str_key) -> x0
.Lavh_mget:
    bt rbx, HELPER_MAP_GET
    jnc .Lavh_mrem
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_GET * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xA9BF63F7; call a64_emit32
    mov edi, 0xA9BF6BF9; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &map
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = key
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = out_opt
    mov edi, 0xAA0303F6; call a64_emit32    # x22 = is_str
    mov edi, 0xF9400A78; call a64_emit32    # ldr x24, [x19, #16]
    mov edi, 24; call a64_emit_cbz_ph; push rax # [1] miss
    mov edi, 0xF9400269; call a64_emit32    # ldr x9, [x19, #0]
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] miss
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, 0xAA1603E1; call a64_emit32
    call a64_emit_map_hash
    mov edi, 0xD1000719; call a64_emit32    # sub x25, x24, #1
    mov edi, 0x8A190137; call a64_emit32    # and x23, x9, x25
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 24; call a64_emit_cbz_ph; push rax # [3] miss
    mov edi, 0xF940026B; call a64_emit32
    mov edi, 0xD280030C; call a64_emit32
    mov edi, 0x9B0C7EEA; call a64_emit32
    mov edi, 0x8B0A017A; call a64_emit32    # add x26, x11, x10 (&slot)
    mov edi, 0xF940034C; call a64_emit32    # ldr x12, [x26, #0]
    mov edi, 12; call a64_emit_cbz_ph; push rax # [4] miss
    mov edi, 0xF100059F; call a64_emit32    # cmp x12, #1
    mov edi, 1; call a64_emit_bcond_ph; push rax # [5] pnext
    mov edi, 0xF9400740; call a64_emit32    # ldr x0, [x26, #8]
    mov edi, 0xAA1403E1; call a64_emit32
    mov edi, 22; call a64_emit_cbnz_ph; push rax # [6] str_cmp
    mov edi, 0xEB01001F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; push rax # [7] hit
    call a64_emit_b_ph; push rax            # [8] pnext
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [6]
    mov edi, HELPER_STR_EQ; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0; call a64_emit_cbz_ph; push rax # [9] pnext
    # hit:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [7]
    mov edi, 0xF9400B4A; call a64_emit32    # ldr x10, [x26, #16] (val)
    mov edi, 21; call a64_emit_cbz_ph; push rax
    mov edi, 0xD280002B; call a64_emit32
    mov edi, 0xF90002AB; call a64_emit32    # str #1, [x21, #0]
    mov edi, 0xF90006AA; call a64_emit32    # str x10, [x21, #8]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21
    call a64_emit_b_ph; mov r14, rax        # j ret
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    call a64_emit_b_ph; mov r15, rax        # j ret
    # pnext:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [8]
    pop rax; pop rax                        # [7],[6]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [5]
    mov edi, 0x910006F7; call a64_emit32
    mov edi, 0x8A1902F7; call a64_emit32
    mov edi, 0xD1000718; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # miss:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [4]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 21; call a64_emit_cbz_ph; push rax
    mov edi, 0xF90002BF; call a64_emit32    # str xzr, [x21, #0]
    mov edi, 0xF90006BF; call a64_emit32    # str xzr, [x21, #8]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21
    call a64_emit_b_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xA8C16BF9; call a64_emit32
    mov edi, 0xA8C163F7; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_MAP_REMOVE(x0=&map, x1=key, x2=is_str_key) -> x0 (0/1)
.Lavh_mrem:
    bt rbx, HELPER_MAP_REMOVE
    jnc .Lavh_strim
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_MAP_REMOVE * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xA9BF63F7; call a64_emit32
    mov edi, 0xA9BF6BF9; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = &map
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = key
    mov edi, 0xAA0203F6; call a64_emit32    # x22 = is_str
    mov edi, 0xF9400A78; call a64_emit32
    mov edi, 24; call a64_emit_cbz_ph; push rax # [1] miss
    mov edi, 0xF9400269; call a64_emit32
    mov edi, 9; call a64_emit_cbz_ph; push rax # [2] miss
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, 0xAA1603E1; call a64_emit32
    call a64_emit_map_hash
    mov edi, 0xD1000719; call a64_emit32
    mov edi, 0x8A190137; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 24; call a64_emit_cbz_ph; push rax # [3] miss
    mov edi, 0xF940026B; call a64_emit32
    mov edi, 0xD280030C; call a64_emit32
    mov edi, 0x9B0C7EEA; call a64_emit32
    mov edi, 0x8B0A017A; call a64_emit32    # x26 = &slot
    mov edi, 0xF940034C; call a64_emit32
    mov edi, 12; call a64_emit_cbz_ph; push rax # [4] miss
    mov edi, 0xF100059F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; push rax # [5] pnext
    mov edi, 0xF9400740; call a64_emit32
    mov edi, 0xAA1403E1; call a64_emit32
    mov edi, 22; call a64_emit_cbnz_ph; push rax # [6] str_cmp
    mov edi, 0xEB01001F; call a64_emit32
    mov edi, 0; call a64_emit_bcond_ph; push rax # [7] hit
    call a64_emit_b_ph; push rax            # [8] pnext
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [6]
    mov edi, HELPER_STR_EQ; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0; call a64_emit_cbz_ph; push rax # [9] pnext
    # hit:
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [7]
    mov edi, 0xD280004A; call a64_emit32    # mov x10, #2 (tombstone)
    mov edi, 0xF900034A; call a64_emit32    # str x10, [x26, #0]
    mov edi, 0xF9400669; call a64_emit32
    mov edi, 0xD1000529; call a64_emit32    # len--
    mov edi, 0xF9000669; call a64_emit32
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    call a64_emit_b_ph; mov r14, rax
    # pnext:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [8]
    pop rax; pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [5]
    mov edi, 0x910006F7; call a64_emit32
    mov edi, 0x8A1902F7; call a64_emit32
    mov edi, 0xD1000718; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # miss:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [4]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [3]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xD2800000; call a64_emit32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xA8C16BF9; call a64_emit32
    mov edi, 0xA8C163F7; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_STR_TRIM(x0=s) -> x0
.Lavh_strim:
    bt rbx, HELPER_STR_TRIM
    jnc .Lavh_scase
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_TRIM * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = s
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = end = len
    mov edi, 0xD2800014; call a64_emit32    # x20 = start = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB15029F; call a64_emit32    # cmp x20, x21
    mov edi, 2; call a64_emit_bcond_ph; push rax
    mov edi, 0x38746A69; call a64_emit32    # ldrb w9, [x19, x20]
    mov edi, 0x7100813F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax # ' '
    mov edi, 0x7100253F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax # '\t'
    mov edi, 0x7100293F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax # '\n'
    mov edi, 0x7100353F; call a64_emit32; mov edi, 1; call a64_emit_bcond_ph; push rax # != '\r' -> break
    mov rdi, qword ptr [rsp + 8];  mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rdi, qword ptr [rsp + 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91000694; call a64_emit32    # start++
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rax; pop rax; pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB1402BF; call a64_emit32    # cmp x21, x20
    mov edi, 9; call a64_emit_bcond_ph; push rax # b.ls done
    mov edi, 0xD10006AA; call a64_emit32    # sub x10, x21, #1
    mov edi, 0x386A6A69; call a64_emit32    # ldrb w9, [x19, x10]
    mov edi, 0x7100813F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax
    mov edi, 0x7100253F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax
    mov edi, 0x7100293F; call a64_emit32; mov edi, 0; call a64_emit_bcond_ph; push rax
    mov edi, 0x7100353F; call a64_emit32; mov edi, 1; call a64_emit_bcond_ph; push rax
    mov rdi, qword ptr [rsp + 8];  mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rdi, qword ptr [rsp + 24]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD10006B5; call a64_emit32    # end--
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rax; pop rax; pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB1402B5; call a64_emit32    # sub x21, x21, x20 (out_len)
    mov edi, 0x910006A0; call a64_emit32    # add x0, x21, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # save out_ptr in x22 (wait: save x22? use x11? memcpy clobbers x0,x1,x2,x3 only! Save in x9!)
    sub qword ptr [rip + g_code_len], 4
    mov edi, 0xAA0003E9; call a64_emit32    # x9 = out_ptr
    mov edi, 0x8B140261; call a64_emit32    # add x1, x19, x20
    mov edi, 0xAA1503E2; call a64_emit32    # x2 = out_len
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_STR_CASE(x0=s, x1=mode: 0=lower, 1=upper) -> x0 (16-byte NEON + branchless tail)
.Lavh_scase:
    bt rbx, HELPER_STR_CASE
    jnc .Lavh_srep
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_CASE * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = s
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = mode
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F5; call a64_emit32    # x21 = len
    mov edi, 0x910006A0; call a64_emit32    # add x0, x21, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    # w9 = mode ? 97 ('a') : 65 ('A'); v1=dup(w9), v2=dup(26), v3=dup(32)
    mov edi, 0x52800829; call a64_emit32    # mov w9, #65
    mov edi, 0x52800C2A; call a64_emit32    # mov w10, #97
    mov edi, 0xF100029F; call a64_emit32    # cmp x20, #0
    mov edi, 0x1A8A0129; call a64_emit32    # csel w9, w9, w10, eq
    mov edi, 0x4E010D21; call a64_emit32    # dup v1.16b, w9
    mov edi, 0x5280034A; call a64_emit32    # mov w10, #26
    mov edi, 0x4E010D42; call a64_emit32    # dup v2.16b, w10
    mov edi, 0x5280040B; call a64_emit32    # mov w11, #32
    mov edi, 0x4E010D63; call a64_emit32    # dup v3.16b, w11
    mov edi, 0xAA1303ED; call a64_emit32    # mov x13, x19 (src)
    mov edi, 0xAA0003EE; call a64_emit32    # mov x14, x0  (dst)
    mov edi, 0xAA1503EF; call a64_emit32    # mov x15, x21 (rem)
    # 16-byte NEON loop
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF10041FF; call a64_emit32    # cmp x15, #16
    mov edi, 3; call a64_emit_bcond_ph; push rax # [1] b.lo tail
    mov edi, 0x3CC105A0; call a64_emit32    # ldr q0, [x13], #16
    mov edi, 0x6E218404; call a64_emit32    # sub v4.16b, v0.16b, v1.16b
    mov edi, 0x6E243444; call a64_emit32    # cmhi v4.16b, v2.16b, v4.16b
    mov edi, 0x4E231C84; call a64_emit32    # and v4.16b, v4.16b, v3.16b
    mov edi, 0x6E241C00; call a64_emit32    # eor v0.16b, v0.16b, v4.16b
    mov edi, 0x3C8105C0; call a64_emit32    # str q0, [x14], #16
    mov edi, 0xD10041EF; call a64_emit32    # sub x15, x15, #16
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    # Branchless scalar tail (0..15 bytes)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 15; call a64_emit_cbz_ph; push rax # [2] cbz x15, done
    mov edi, 0x52800410; call a64_emit32    # mov w16, #32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x384015AA; call a64_emit32    # ldrb w10, [x13], #1
    mov edi, 0x4B09014B; call a64_emit32    # sub w11, w10, w9
    mov edi, 0x12001D6B; call a64_emit32    # and w11, w11, #0xFF
    mov edi, 0x7100697F; call a64_emit32    # cmp w11, #26
    mov edi, 0x4A10014C; call a64_emit32    # eor w12, w10, w16
    mov edi, 0x1A8A318A; call a64_emit32    # csel w10, w12, w10, lo
    mov edi, 0x380015CA; call a64_emit32    # strb w10, [x14], #1
    mov edi, 0xF10005EF; call a64_emit32    # subs x15, x15, #1
    mov edi, 1; call a64_emit_bcond_ph      # b.ne tail_loop
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 0x390001DF; call a64_emit32    # strb wzr, [x14]
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_STR_REPLACE(x0=s, x1=from, x2=to) -> x0
.Lavh_srep:
    bt rbx, HELPER_STR_REPLACE
    jnc .Lafo_fs_raw
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_REPLACE * 8], rax
    mov edi, 0xA9BF7BFD; call a64_emit32
    mov edi, 0xA9BF53F3; call a64_emit32
    mov edi, 0xA9BF5BF5; call a64_emit32
    mov edi, 0xA9BF63F7; call a64_emit32
    mov edi, 0xA9BF6BF9; call a64_emit32
    mov edi, 0xA9BF73FB; call a64_emit32
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = s
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = from
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = to
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # x22 = s_len
    mov edi, 0xAA1403E0; call a64_emit32
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F7; call a64_emit32    # x23 = f_len
    mov edi, 0xAA1503E0; call a64_emit32
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F8; call a64_emit32    # x24 = t_len
    mov edi, 23; call a64_emit_cbnz_ph; push rax
    mov edi, 0xAA1303E0; call a64_emit32    # f_len == 0 -> return s
    call a64_emit_b_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Pass 1: x25 = cnt = 0, x26 = i = 0
    mov edi, 0xD2800019; call a64_emit32
    mov edi, 0xD280001A; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x8B170349; call a64_emit32    # add x9, x26, x23
    mov edi, 0xEB16013F; call a64_emit32    # cmp x9, x22
    mov edi, 8; call a64_emit_bcond_ph; push rax # b.hi alloc
    mov edi, 0xD280000A; call a64_emit32    # x10 = k = 0
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB17015F; call a64_emit32    # cmp x10, x23
    mov edi, 2; call a64_emit_bcond_ph; push rax # hit1
    mov edi, 0x8B0A034B; call a64_emit32    # add x11, x26, x10
    mov edi, 0x386B6A6C; call a64_emit32    # ldrb w12, [x19, x11]
    mov edi, 0x386A6A8D; call a64_emit32    # ldrb w13, [x20, x10]
    mov edi, 0x6B0D019F; call a64_emit32    # cmp w12, w13
    mov edi, 1; call a64_emit_bcond_ph; push rax # nx1
    mov edi, 0x9100054A; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # hit1
    mov edi, 0x91000739; call a64_emit32    # cnt++
    mov edi, 0x8B17035A; call a64_emit32    # i += f_len
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # nx1
    pop rax
    mov edi, 0x9100075A; call a64_emit32    # i++
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # alloc
    mov edi, 0x9B187F20; call a64_emit32    # mul x0, x25, x24
    mov edi, 0x9B177F29; call a64_emit32    # mul x9, x25, x23
    mov edi, 0x8B160000; call a64_emit32    # add x0, x0, x22
    mov edi, 0xCB090000; call a64_emit32    # sub x0, x0, x9
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003FB; call a64_emit32    # x27 = out_ptr
    mov edi, 0xAA0003FC; call a64_emit32    # x28 = dst cursor
    mov edi, 0xD280001A; call a64_emit32    # x26 = i = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB16035F; call a64_emit32    # cmp x26, x22
    mov edi, 2; call a64_emit_bcond_ph; push rax # b.hs done
    mov edi, 0x8B170349; call a64_emit32
    mov edi, 0xEB16013F; call a64_emit32
    mov edi, 8; call a64_emit_bcond_ph; push rax # b.hi copy1
    mov edi, 0xD280000A; call a64_emit32
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEB17015F; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; push rax # hit2
    mov edi, 0x8B0A034B; call a64_emit32
    mov edi, 0x386B6A6C; call a64_emit32
    mov edi, 0x386A6A8D; call a64_emit32
    mov edi, 0x6B0D019F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; push rax # copy1
    mov edi, 0x9100054A; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # hit2
    mov edi, 0xAA1C03E0; call a64_emit32    # x0 = dst
    mov edi, 0xAA1503E1; call a64_emit32    # x1 = to
    mov edi, 0xAA1803E2; call a64_emit32    # x2 = t_len
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xAA0003FC; call a64_emit32    # dst = x0
    mov edi, 0x8B17035A; call a64_emit32    # i += f_len
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # copy1 from cmp
    pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # copy1 from bounds
    mov edi, 0x387A6A69; call a64_emit32    # ldrb w9, [x19, x26]
    mov edi, 0x38001789; call a64_emit32    # strb w9, [x28], #1
    mov edi, 0x9100075A; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # done
    mov edi, 0x3900039F; call a64_emit32    # strb wzr, [x28]
    mov edi, 0xAA1B03E0; call a64_emit32    # mov x0, x27
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0xA8C173FB; call a64_emit32
    mov edi, 0xA8C16BF9; call a64_emit32
    mov edi, 0xA8C163F7; call a64_emit32
    mov edi, 0xA8C15BF5; call a64_emit32
    mov edi, 0xA8C153F3; call a64_emit32
    mov edi, 0xA8C17BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32

    # HELPER_FS_RAW_IO(x0=path, x1=ptr, x2=len, x3=mode) -> x0 (bytes or -1)
.Lafo_fs_raw:
    bt rbx, HELPER_FS_RAW_IO
    jnc .Lafo_done
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Lafo_raw_posix
    mov rdi, r12
    call a64_win_emit_fs_raw_io
    jmp .Lafo_done
.Lafo_raw_posix:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    # Leaf prologue: only save x19..x22 (no x29/x30, no 32B scratch frame)
    mov edi, 0xA9BE53F3; call a64_emit32    # stp x19, x20, [sp, #-32]!
    mov edi, 0xA9015BF5; call a64_emit32    # stp x21, x22, [sp, #16]
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = path
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = ptr
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = len
    mov edi, 0xAA0303F6; call a64_emit32    # x22 = mode
    mov edi, 22; call a64_emit_cbnz_ph; push rax # [1] mode!=0 -> write
    # Read branch: openat(-100, path, 0, 0) / BSD open(path, 0, 0)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64; je 1f
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, 0xD2800002; call a64_emit32
    mov edi, 0xD2800003; call a64_emit32; jmp 2f
1:  mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0xD2800001; call a64_emit32
    mov edi, 0xD2800002; call a64_emit32
2:  mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax # [2] b.lt err
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd
    mov edi, 0xD2800016; call a64_emit32    # x22 = total = 0
    mov edi, 21; call a64_emit_cbz_ph; mov r14, rax # cbz x21, rd_done
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0x8B160281; call a64_emit32    # add x1, x20, x22
    mov edi, 0xCB1602A2; call a64_emit32    # sub x2, x21, x22
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 13; call a64_emit_bcond_ph; mov r15, rax # b.le rd_done
    mov edi, 0x8B0002D6; call a64_emit32    # add x22, x22, x0
    mov edi, 0xEB1502DF; call a64_emit32    # cmp x22, x21
    mov edi, 3; call a64_emit_bcond_ph      # b.lo rd_loop (zero taken branch on single-shot read!)
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xAA1603E0; call a64_emit32
    call a64_emit_b_ph; push rax            # [3] b ret
    # Write branch
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64; je 3f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64; je 3f
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32
    mov edi, 2; mov esi, 0x241; call a64_mov_imm64
    mov edi, 0xAA1603E3; call a64_emit32; jmp 4f # x3 = mode
3:  mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 1; mov esi, 0x601; call a64_mov_imm64
    mov edi, 0xAA1603E2; call a64_emit32    # x2 = mode
4:  mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax # [4] b.lt err
    mov edi, 0xAA0003F3; call a64_emit32    # x19 = fd
    mov edi, 0xD2800016; call a64_emit32    # x22 = total = 0
    mov edi, 21; call a64_emit_cbz_ph; mov r14, rax # cbz x21, wr_done
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 0x8B160281; call a64_emit32
    mov edi, 0xCB1602A2; call a64_emit32
    mov edi, 64; mov esi, 4; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov r15, rax # b.lt wr_err
    mov edi, 0x8B0002D6; call a64_emit32
    mov edi, 0xEB1502DF; call a64_emit32    # cmp x22, x21
    mov edi, 3; call a64_emit_bcond_ph      # b.lo wr_loop (zero taken branch on single-shot write!)
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xAA1603E0; call a64_emit32
    call a64_emit_b_ph; mov r14, rax        # b ret
    # wr_err: close fd then err
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    # err:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [4]
    pop r15                                 # [3] rd ret b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    pop rax                                 # [1] already patched
    mov edi, 0; mov rsi, -1; call a64_mov_imm64
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    # Leaf epilogue
    mov edi, 0xA9415BF5; call a64_emit32    # ldp x21, x22, [sp, #16]
    mov edi, 0xA8C253F3; call a64_emit32    # ldp x19, x20, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Lafo_done:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Lafo_ext_posix
    call a64_win_emit_ext_fs_os
    # Byte operations and the following portable helpers are shared.
    # a64_emit_sync_op selects its own Windows implementation.
    jmp 42f
.Lafo_ext_posix:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP
    jz 1f
    call a64_emit_fs_path_op
1:  test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP
    jz 2f
    call a64_emit_fs_stat_op
2:  test qword ptr [rip + g_used_helpers2], HBIT2_FS_LIST_DIR
    jz 3f
    call a64_emit_fs_list_dir
3:  test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC
    jz 4f
    call a64_emit_os_misc
4:  test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC
    jz 41f
    call a64_emit_os_exec
41: test qword ptr [rip + g_used_helpers2], HBIT2_NET_EPOLL
    jz 42f
    call a64_emit_net_epoll
42: test qword ptr [rip + g_used_helpers2], HBIT2_NET_COPY_BYTES
    jz 43f
    call a64_emit_net_copy_bytes
43: test qword ptr [rip + g_used_helpers2], HBIT2_NET_FIND_HDR
    jz 431f
    call a64_emit_net_find_hdr
431: test qword ptr [rip + g_used_helpers2], HBIT2_NET_EQ_BYTES
    jz 432f
    call a64_emit_net_eq_bytes
432: cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je 44f
    test qword ptr [rip + g_used_helpers2], HBIT2_NET_UDP_BATCH
    jz 44f
    call a64_emit_net_udp_batch
44: test qword ptr [rip + g_used_helpers2], HBIT2_SYNC_OP
    jz 45f
    call a64_emit_sync_op
45: test qword ptr [rip + g_used_helpers2], HBIT2_MATH_OP
    jz 46f
    call a64_emit_math_op
46: bt qword ptr [rip + g_used_helpers], HELPER_STR_INDEX_OF
    jc 461f
    test dword ptr [rip + g_used_helpers2], HBIT2_STR_EXT | HBIT2_VEC_SORT
    jz 47f
461: call a64_emit_simd_str
47: test qword ptr [rip + g_used_helpers2], HBIT2_JSON_OP
    jz 48f
    call a64_emit_json_op
48: test qword ptr [rip + g_used_helpers2], HBIT2_REGEX_OP
    jz 49f
    call a64_emit_regex_op
49: cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je 5f
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc 50f
    call a64_emit_stdlib_ext
50: bt qword ptr [rip + g_used_helpers2], PROD_EXT_BIT
    jnc 5f
    call a64_emit_prod_ext
5:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_fs_path_op(): __rt_fs_path_op(x0=p1, x1=p2, x2=out_res, x3=op: 0=mkdir,1=rmdir,2=rename,3=chdir)
a64_emit_fs_path_op:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_FS_PATH_OP * 8], rax
    mov edi, 0xAA0203E9; call a64_emit32    # mov x9, x2 (out_res)
    mov edi, 0xAA0303EA; call a64_emit32    # mov x10, x3 (op)

    # op == 0: mkdir
    mov edi, 0xF100015F; call a64_emit32    # cmp x10, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 2; mov esi, 0755; call a64_mov_imm64
    jmp 2f
1:  mov edi, 1; mov esi, 0755; call a64_mov_imm64
2:  mov edi, 34; mov esi, 136; call a64_emit_syscall_checked
    call a64_emit_b_ph; mov qword ptr [rbp - 8], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 1: rmdir
    mov edi, 0xF100055F; call a64_emit32    # cmp x10, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 3f
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 2; mov esi, 0x200; call a64_mov_imm64 # AT_REMOVEDIR
3:  mov edi, 35; mov esi, 137; call a64_emit_syscall_checked
    call a64_emit_b_ph; mov qword ptr [rbp - 16], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 2: rename
    mov edi, 0xF100095F; call a64_emit32    # cmp x10, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 4f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 4f
    mov edi, 0xAA0103E3; call a64_emit32    # mov x3, x1 (to)
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (from)
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 2; mov rsi, -100; call a64_mov_imm64
4:  mov edi, 38; mov esi, 128; call a64_emit_syscall_checked
    call a64_emit_b_ph; mov qword ptr [rbp - 24], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 3: chdir
    mov edi, 49; mov esi, 12; call a64_emit_syscall_checked

    # Result check
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b26
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r13, rax # b.lt err
    mov edi, 0xF900013F; call a64_emit32    # str xzr, [x9, #0]
    mov edi, 0xF900053F; call a64_emit32    # str xzr, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD280002B; call a64_emit32    # mov x11, #1
    mov edi, 0xF900012B; call a64_emit32    # str x11, [x9, #0]
    mov edi, 0xF9000520; call a64_emit32    # str x0, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_fs_stat_op(): __rt_fs_stat_op(x0=path, x1=out_res, x2=op: 0=isDir,1=isFile,2=fileSize)
a64_emit_fs_stat_op:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_FS_STAT_OP * 8], rax
    mov edi, 0xD103C3FF; call a64_emit32    # sub sp, sp, #240 (fits Linux/macOS/FreeBSD 224B stat)
    mov edi, 0xAA0103E9; call a64_emit32    # mov x9, x1 (out_res)
    mov edi, 0xAA0203EA; call a64_emit32    # mov x10, x2 (op)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0 (path)
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0x910003E2; call a64_emit32    # mov x2, sp
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    jmp 2f
1:  mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
2:  mov edi, 79; mov esi, 338
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 21f
    mov esi, 552                            # FreeBSD SYS_fstatat
21: call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov r12, rax # b.lt err
    # op == 2: fileSize
    mov edi, 0xF100095F; call a64_emit32    # cmp x10, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax # b.ne bool_op
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 31f
    mov edi, 0xF9401BE0; call a64_emit32    # ldr x0, [sp, #48] (Linux st_size)
    jmp 4f
31: mov edi, 0xF9403BE0; call a64_emit32    # ldr x0, [sp, #112] (FreeBSD st_size)
    jmp 4f
3:  mov edi, 0xF94033E0; call a64_emit32    # ldr x0, [sp, #96] (macOS st_size)
4:  mov edi, 0xF900013F; call a64_emit32    # str xzr, [x9, #0]
    mov edi, 0xF9000520; call a64_emit32    # str x0, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    call a64_emit_b_ph; mov qword ptr [rbp - 8], rax
    # bool_op (0=isDir, 1=isFile)
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 5f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 51f
    mov edi, 0xB94013E9; call a64_emit32    # ldr w9, [sp, #16] (Linux st_mode)
    jmp 6f
51: mov edi, 0x794033E9; call a64_emit32    # ldrh w9, [sp, #24] (FreeBSD st_mode)
    jmp 6f
5:  mov edi, 0x79400BE9; call a64_emit32    # ldrh w9, [sp, #4] (macOS st_mode)
6:  mov edi, 0x12140D29; call a64_emit32    # and w9, w9, #0xF000
    mov edi, 0xF100015F; call a64_emit32    # cmp x10, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax # b.ne chk_file
    mov edi, 0x7140113F; call a64_emit32    # cmp w9, #0x4000
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    call a64_emit_b_ph; mov qword ptr [rbp - 16], rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x7140213F; call a64_emit32    # cmp w9, #0x8000
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    call a64_emit_b_ph; mov qword ptr [rbp - 24], rax
    # err:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100095F; call a64_emit32    # cmp x10, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov edi, 0xD280002B; call a64_emit32    # mov x11, #1
    mov edi, 0xF900012B; call a64_emit32    # str x11, [x9, #0]
    mov edi, 0xF9000520; call a64_emit32    # str x0, [x9, #8]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    # done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b26
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, 0x9103C3FF; call a64_emit32    # add sp, sp, #240
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_fs_list_dir(): __rt_fs_list_dir(x0=path, x1=out_vec) -> x0=out_vec (Vec<str>)
a64_emit_fs_list_dir:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14; push r15
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_FS_LIST_DIR * 8], rax
    mov edi, 0xA9BB7BFD; call a64_emit32    # stp x29, x30, [sp, #-80]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xD14007FF; call a64_emit32    # sub sp, sp, #4096
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (path)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (out_vec)
    mov edi, 0xF900029F; call a64_emit32    # str xzr, [x20, #0]
    mov edi, 0xF900069F; call a64_emit32    # str xzr, [x20, #8]
    mov edi, 0xF9000A9F; call a64_emit32    # str xzr, [x20, #16]

    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 11f
    mov edi, 0; mov rsi, -100; call a64_mov_imm64
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, 2; mov esi, 0x4000; call a64_mov_imm64  # ARM64 Linux O_DIRECTORY
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    jmp 2f
11: mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 1; mov esi, 0x20000; call a64_mov_imm64 # FreeBSD O_DIRECTORY
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    jmp 2f
1:  mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 1; mov esi, 0x100000; call a64_mov_imm64 # macOS O_DIRECTORY
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
2:  mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax # b.lt done
    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (fd)
    mov edi, 0xF90803FF; call a64_emit32    # str xzr, [sp, #4096] (basep=0)

    # read loop:
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21 (fd)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xD2820002; call a64_emit32    # mov x2, #4096
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 30f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 3f
30: mov edi, 0x914007E3; call a64_emit32    # add x3, sp, #4096 (&basep)
3:  mov edi, 61; mov esi, 344
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 31f
    mov esi, 554                            # FreeBSD SYS_getdirentries
31: call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax # b.le close_fd
    mov edi, 0xAA0003F6; call a64_emit32    # mov x22, x0 (nread)
    mov edi, 0xD2800017; call a64_emit32    # mov x23, #0 (pos)

    # ent loop:
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB1602FF; call a64_emit32    # cmp x23, x22
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax # b.hs read_loop
    mov edi, r13d; mov rsi, rbx; call a64_patch_b19
    mov edi, 0x8B3763F8; call a64_emit32    # add x24, sp, x23
    mov edi, 0x79402309; call a64_emit32    # ldrh w9, [x24, #16] (d_reclen)
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    mov edi, r13d; mov rsi, rbx; call a64_patch_b19
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 4f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 41f
    mov edi, 0x91004F19; call a64_emit32    # add x25, x24, #19 (Linux d_name)
    jmp 5f
41: mov edi, 0x91006319; call a64_emit32    # add x25, x24, #24 (FreeBSD ino64 d_name)
    jmp 5f
4:  mov edi, 0x91005719; call a64_emit32    # add x25, x24, #21 (macOS d_name)
5:  mov edi, 0x8B0902F7; call a64_emit32    # add x23, x23, x9
    # Skip "." and ".."
    mov edi, 0x3940032A; call a64_emit32    # ldrb w10, [x25]
    mov edi, 0x7100B95F; call a64_emit32    # cmp w10, #46 ('.')
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax # b.ne add_ent
    mov edi, 0x3940072A; call a64_emit32    # ldrb w10, [x25, #1]
    mov edi, 10; call a64_emit_cbz_ph; mov r13, rax
    mov edi, r13d; mov rsi, r12; call a64_patch_b19
    mov edi, 0x7100B95F; call a64_emit32    # cmp w10, #46 ('.')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax # b.ne add_ent
    mov edi, 0x39400B2A; call a64_emit32    # ldrb w10, [x25, #2]
    mov edi, 10; call a64_emit_cbz_ph; mov r13, rax
    mov edi, r13d; mov rsi, r12; call a64_patch_b19
    # add_ent:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003FA; call a64_emit32    # mov x26, x0 (len)
    mov edi, 0x91000740; call a64_emit32    # add x0, x26, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F8; call a64_emit32    # mov x24, x0 (dst)
    mov edi, 0xAA1903E1; call a64_emit32    # mov x1, x25 (src)
    mov edi, 0x91000742; call a64_emit32    # add x2, x26, #1
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (&out_vec)
    mov edi, 0xAA1803E1; call a64_emit32    # mov x1, x24 (str)
    mov edi, 0xD2800102; call a64_emit32    # mov x2, #8
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # close_fd:
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked

    # done:
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0x914007FF; call a64_emit32    # add sp, sp, #4096
    mov edi, 0xA9446BF9; call a64_emit32
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C57BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_os_misc(): __rt_os_misc(x0=arg0, x1=op: 0=pid, 1=sleepMs, 2=cwd)
a64_emit_os_misc:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_OS_MISC * 8], rax

    # op == 0: pid
    mov edi, 0xF100003F; call a64_emit32    # cmp x1, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 172; mov esi, 20; call a64_emit_syscall
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 1: sleepMs
    mov edi, 0xF100043F; call a64_emit32    # cmp x1, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph; mov r13, rax # b.le ret
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 10; mov esi, 1000; call a64_mov_imm64
    mov edi, 0x9ACA0809; call a64_emit32    # udiv x9, x0, x10 (sec)
    mov edi, 0x9B0A812B; call a64_emit32    # msub x11, x9, x10, x0 (ms rem)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 12; mov esi, 1000000; call a64_mov_imm64
    mov edi, 0x9B0C7D6B; call a64_emit32    # mul x11, x11, x12 (nsec)
    mov edi, 0xF90003E9; call a64_emit32    # str x9, [sp, #0]
    mov edi, 0xF90007EB; call a64_emit32    # str x11, [sp, #8]
    # Linux/FreeBSD write the remaining interval back to the same timespec on EINTR.
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 101; mov esi, 240; call a64_emit_syscall_checked # Linux 101 / FreeBSD 240
    mov edi, 0xB100101F; call a64_emit32    # cmn x0, #4 (-EINTR)
    xor edi, edi; call a64_emit_bcond_ph    # b.eq retry
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    jmp 2f
1:  mov edi, 12; mov esi, 1000; call a64_mov_imm64
    mov edi, 0x9B0C7D6B; call a64_emit32    # mul x11, x11, x12 (usec)
    mov edi, 0xF90003E9; call a64_emit32    # str x9, [sp, #0]
    mov edi, 0xB9000BEB; call a64_emit32    # str w11, [sp, #8]
    mov edi, 0xB9000FFF; call a64_emit32    # str wzr, [sp, #12]
    mov edi, 0xD2800000; call a64_emit32    # x0=0
    mov edi, 0xD2800001; call a64_emit32    # x1=0
    mov edi, 0xD2800002; call a64_emit32    # x2=0
    mov edi, 0xD2800003; call a64_emit32    # x3=0
    mov edi, 0x910003E4; call a64_emit32    # mov x4, sp
    mov edi, 101; mov esi, 93; call a64_emit_syscall
2:  mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 2: cwd()
    mov edi, 0xA9BE7BFD; call a64_emit32    # stp x29, x30, [sp, #-32]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xD11083FF; call a64_emit32    # sub sp, sp, #1056
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 1; mov esi, 1024; call a64_mov_imm64
    mov edi, 17; mov esi, 326; call a64_emit_syscall_checked # Linux getcwd(17) / FreeBSD __getcwd(326)
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13                             # Linux: <= 0 is error
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 31f
    mov edi, 11                             # FreeBSD __getcwd returns 0 on success, < 0 on error
31: call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax
    mov qword ptr [rbp - 16], 0
    jmp 4f
3:  lea rdi, [rip + .La64_dot]; mov esi, 1; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 56; mov esi, 5; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (fd)
    mov edi, 0xD2800641; call a64_emit32    # mov x1, #50 (F_GETPATH)
    mov edi, 0x910003E2; call a64_emit32    # mov x2, sp
    mov edi, 25; mov esi, 92; call a64_emit_syscall_checked
    mov edi, 0xAA0003F4; call a64_emit32    # mov x20, x0 (rc)
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xF100029F; call a64_emit32    # cmp x20, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax
4:  mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, HELPER_STR_LEN; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (len)
    mov edi, 0x91000660; call a64_emit32    # add x0, x19, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F4; call a64_emit32    # mov x20, x0 (dst)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x91000662; call a64_emit32    # add x2, x19, #1
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    call a64_emit_b_ph; mov r14, rax
    # empty:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8]; call a64_patch_b19
    mov edi, dword ptr [rbp - 16]
    test edi, edi; jz 5f
    call a64_patch_b19
5:  mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov edi, 0x911083FF; call a64_emit32    # add sp, sp, #1056
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C27BFD; call a64_emit32    # ldp x29, x30, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_os_exec(): __rt_os_exec(x0=cmd, x1=out_res, x2=op: 0=exec, 1=execOutput)
a64_emit_os_exec:
    push rbp
    mov rbp, rsp
    sub rsp, 96
    push rbx; push r12; push r13; push r14; push r15
    lea rdi, [rip + .La64_sh]; mov esi, 7; call a64_add_rodata; mov dword ptr [rbp - 80], eax
    lea rdi, [rip + .La64_dashc]; mov esi, 2; call a64_add_rodata; mov dword ptr [rbp - 84], eax
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_OS_EXEC * 8], rax

    mov edi, 0xA9BB7BFD; call a64_emit32    # stp x29, x30, [sp, #-80]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xD14007FF; call a64_emit32    # sub sp, sp, #4096
    mov edi, 0xD10203FF; call a64_emit32    # sub sp, sp, #128
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (cmd)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (out_res)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (op)
    mov edi, 0x910003F8; call a64_emit32    # mov x24, sp (4096B chunk)
    mov edi, 0x914007FA; call a64_emit32    # add x26, sp, #4096 (128B locals)

    # If op==1, zero sb and create pipe
    mov edi, 21; call a64_emit_cbz_ph; mov r12, rax # cbz x21, fork
    mov edi, 0xF9000B5F; call a64_emit32    # str xzr, [x26, #16]
    mov edi, 0xF9000F5F; call a64_emit32    # str xzr, [x26, #24]
    mov edi, 0xF900135F; call a64_emit32    # str xzr, [x26, #32]
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26 (&fds)
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 59; mov esi, 542; call a64_emit_syscall_checked # Linux pipe2(59) / FreeBSD pipe2(542)
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax # b.lt err
    jmp 2f
1:  mov edi, 59; mov esi, 42; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xB9000340; call a64_emit32    # str w0, [x26, #0]
    mov edi, 0xB9000741; call a64_emit32    # str w1, [x26, #4]
2:  mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # fork / clone
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 3f
    mov edi, 0xD2800220; call a64_emit32    # mov x0, #17 (SIGCHLD)
    mov edi, 0xD2800001; call a64_emit32    # x1 = 0
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    mov edi, 0xD2800004; call a64_emit32    # x4 = 0
    mov edi, 220; mov esi, 2; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax # b.lt fork_fail
    xor edi, edi; call a64_emit_cbnz_ph; mov r12, rax # cbnz x0, parent
    jmp 4f
3:  mov edi, 220; mov esi, 2; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax # b.lt fork_fail
    mov edi, 1; call a64_emit_cbz_ph; mov r12, rax # cbz x1, parent (macOS fork)
4:
    # Child: redirect stdout if op==1
    mov edi, 21; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xB9400340; call a64_emit32    # ldr w0, [x26, #0] (rd_fd)
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xB9400740; call a64_emit32    # ldr w0, [x26, #4] (wr_fd)
    mov edi, 0xD2800021; call a64_emit32    # mov x1, #1 (stdout)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 24; mov esi, 90; call a64_emit_syscall_checked
    mov edi, 0xB9400740; call a64_emit32    # ldr w0, [x26, #4]
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # execve("/bin/sh", ["/bin/sh", "-c", cmd, NULL], envp)
    mov edi, 9;  mov esi, dword ptr [rbp - 80]; call a64_emit_adr_rodata
    mov edi, 10; mov esi, dword ptr [rbp - 84]; call a64_emit_adr_rodata
    mov edi, 0xF9001749; call a64_emit32    # str x9, [x26, #40]
    mov edi, 0xF9001B4A; call a64_emit32    # str x10, [x26, #48]
    mov edi, 0xF9001F53; call a64_emit32    # str x19, [x26, #56]
    mov edi, 0xF900235F; call a64_emit32    # str xzr, [x26, #64]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91418108; call a64_emit32    # add x8, x8, #0x60, lsl #12
    mov edi, 0xF9400902; call a64_emit32    # ldr x2, [x8, #16] (envp)
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9 ("/bin/sh")
    mov edi, 0x9100A341; call a64_emit32    # add x1, x26, #40 (&argv)
    mov edi, 221; mov esi, 59; call a64_emit_syscall
    mov edi, 0xD2800FE0; call a64_emit32    # mov x0, #127
    mov edi, 94; mov esi, 1; call a64_emit_syscall

    # Parent:
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0003F6; call a64_emit32    # mov x22, x0 (child pid)
    mov edi, 21; call a64_emit_cbz_ph; mov r12, rax # cbz x21, wait
    mov edi, 0xB9400740; call a64_emit32    # close wr_fd
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov rbx, qword ptr [rip + g_code_len]   # read loop
    mov edi, 0xB9400340; call a64_emit32    # ldr w0, [x26, #0] (rd_fd)
    mov edi, 0xAA1803E1; call a64_emit32    # mov x1, x24 (buf)
    mov edi, 2; mov esi, 4095; call a64_mov_imm64
    mov edi, 63; mov esi, 3; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 13; call a64_emit_bcond_ph; mov r13, rax # b.le rd_done
    mov edi, 0x38206B1F; call a64_emit32    # strb wzr, [x24, x0]
    mov edi, 0x91004340; call a64_emit32    # add x0, x26, #16 (&sb)
    mov edi, 0xAA1803E1; call a64_emit32    # mov x1, x24
    mov edi, HELPER_SB_APPEND; xor esi, esi; call a64_emit_bl_helper
    call a64_emit_b_ph
    mov edi, eax; mov esi, ebx; call a64_patch_b26
    # rd_done:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xB9400340; call a64_emit32    # close rd_fd
    mov edi, 57; mov esi, 6; call a64_emit_syscall_checked

    # wait4(pid, &wstatus, 0, 0)
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1603E0; call a64_emit32    # mov x0, x22 (pid)
    mov edi, 0x91002341; call a64_emit32    # add x1, x26, #8 (&wstatus)
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
    mov edi, 260; mov esi, 7; call a64_emit_syscall_checked
    mov edi, 0xB9400B40; call a64_emit32    # ldr w0, [x26, #8]
    mov edi, 0x12001809; call a64_emit32    # and w9, w0, #0x7F
    mov edi, 9; call a64_emit_cbnz_ph; mov r12, rax
    mov edi, 0x53087C00; call a64_emit32    # lsr w0, w0, #8
    mov edi, 0x12001C00; call a64_emit32    # and w0, w0, #0xFF
    call a64_emit_b_ph; mov r13, rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x11020120; call a64_emit32    # add w0, w9, #128
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26

    # If op==0, return exit code in x0
    mov edi, 21; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax
    mov edi, 0xAA0003F9; call a64_emit32    # mov x25, x0 (exit code)
    mov edi, 25; call a64_emit_cbnz_ph; mov r14, rax # cbnz x25, out_err
    mov edi, 0x91004340; call a64_emit32    # add x0, x26, #16 (&sb)
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003F6; call a64_emit32    # mov x22, x0 (str)
    mov edi, 0x91004340; call a64_emit32
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF900029F; call a64_emit32    # str xzr, [x20, #0]
    mov edi, 0xF9000696; call a64_emit32    # str x22, [x20, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    # out_err:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x91004340; call a64_emit32
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000289; call a64_emit32    # str x9, [x20, #0]
    mov edi, 0xF9000699; call a64_emit32    # str x25, [x20, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    call a64_emit_b_ph; mov qword ptr [rbp - 40], rax

    # fork_fail:
    mov edi, dword ptr [rbp - 16]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 21; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xB9400340; call a64_emit32; mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, 0xB9400740; call a64_emit32; mov edi, 57; mov esi, 6; call a64_emit_syscall_checked
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # err:
    mov edi, dword ptr [rbp - 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, 21; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000289; call a64_emit32    # str x9, [x20, #0]
    mov edi, 0xF9000680; call a64_emit32    # str x0, [x20, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20

    # done:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 40]; call a64_patch_b26
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, 0x910203FF; call a64_emit32    # add sp, sp, #128
    mov edi, 0x914007FF; call a64_emit32    # add sp, sp, #4096
    mov edi, 0xA9446BF9; call a64_emit32
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C57BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# Local ARM64 branch/syscall emitters used by epoll & sync helpers
.global a64_emit_bl_to
a64_emit_bl_to:
    sub edi, dword ptr [rip + g_code_len]
    sar edi, 2
    and edi, 0x03FFFFFF
    or edi, 0x94000000
    jmp a64_emit32

.global a64_emit_b_to
a64_emit_b_to:
    sub edi, dword ptr [rip + g_code_len]
    sar edi, 2
    and edi, 0x03FFFFFF
    or edi, 0x14000000
    jmp a64_emit32

a64_emit_futex_sys:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je .Laef_mac
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je .Laef_fbsd
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
    mov edi, 98; xor esi, esi; jmp a64_emit_syscall
.Laef_fbsd:
    # FreeBSD _umtx_op(x0=addr, x1=0->15(WAIT_UINT_PRIVATE)|1->16(WAKE_PRIVATE), x2=val, 0, 0)
    mov edi, 0x91003C21; call a64_emit32    # add x1, x1, #15
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    xor edi, edi; mov esi, 454; jmp a64_emit_syscall
.Laef_mac:
    # Darwin XNU __ulock_wait(515) / __ulock_wake(516):
    # Input: x0=addr, x1=op (0=WAIT, 1=WAKE), x2=val_or_cnt
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0 (save addr)
    mov edi, 0xAA0103EA; call a64_emit32    # mov x10, x1 (save op)
    xor edi, edi; mov esi, 0x01000001; call a64_mov_imm64 # x0 = UL_COMPARE_AND_WAIT | ULF_NO_ERRNO
    mov edi, 0xAA0903E1; call a64_emit32    # mov x1, x9 (addr)
    mov edi, 10; call a64_emit_cbz_ph; push rax # [1] cbz x10, .do_wait
    # WAKE: if x2 > 1 -> orr x0, x0, #0x100 (ULF_WAKE_ALL); x2 = 0
    mov edi, 0xF100045F; call a64_emit32    # cmp x2, #1
    mov edi, 13; call a64_emit_bcond_ph; push rax # [2] b.le .wk1
    mov edi, 0xB2780000; call a64_emit32    # orr x0, x0, #0x100 (ULF_WAKE_ALL)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [2]
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2804090; call a64_emit32    # movz x16, #516 (SYS_ulock_wake)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    call a64_emit_b_ph; push rax            # [3] b .done
    # .do_wait:
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # [1]
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0 (infinite timeout)
    mov edi, 0xD2804070; call a64_emit32    # movz x16, #515 (SYS_ulock_wait)
    mov edi, 0xD4001001; call a64_emit32    # svc #0x80
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26 # [3]
    add rsp, 8                              # pop [1]
    ret

a64_emit_mmap_anon:
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xD2800062; call a64_emit32    # mov x2, #3 (PROT_RW)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    mov edi, 0xD2800443; call a64_emit32    # mov x3, #0x22 (Linux MAP_PRIVATE | MAP_ANONYMOUS)
    jmp 2f
1:  mov edi, 3; mov esi, 0x1002; call a64_mov_imm64 # x3 = BSD MAP_PRIVATE | MAP_ANON
2:  mov edi, 0x92800004; call a64_emit32    # mov x4, #-1
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
    mov edi, 222; mov esi, 197
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 3f
    mov esi, 477                            # FreeBSD SYS_mmap
3:  jmp a64_emit_syscall_checked

