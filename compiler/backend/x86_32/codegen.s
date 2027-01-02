# compiler/backend/x86_32/codegen.s - Pure x86_64 ASM -> Native 32-bit x86 (i386) Codegen
# Emits direct i386 machine code for:
#   - TARGET_LINUX_X86   (static Linux ELF32, e_machine = 3, int 0x80 syscalls)
#   - TARGET_WINDOWS_X86 (standalone Windows PE32 .exe, 32-bit kernel32.dll IAT, >4KB stack probe)
# Enforces Luma runtime safety traps (overflow, bounds, div0, shift) with exit code 101.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ X32_MAX_JUMPS,  JUMPS_MAX
.equ X32_MAX_TRAPS,  65536
.equ X32_HELPER_DIVMOD64, HELPER_PAR_FOR
.equ X32_HELPER_MUL64,    HELPER_PAR_BINREC
.equ X32_HELPER_SH64,     HELPER_PAR_SLICE_DC

SEC_BSS
.p2align 3
x32_frame_sz:     .quad 0
x32_has_builder:  .quad 0
x32_marks:        .quad 0                       # active string arena marks in bytes
x32_catch:        .quad 0                       # active catch landing pad
x32_cur_vmeta:    .quad 0
x32_cur_fn_idx:   .quad 0
x32_loop_depth:   .quad 0
x32_sw_depth:     .quad 0
x32_sw_lstack:    .space 256
x32_brk_cnt:      .quad 0
x32_cnt_cnt:      .quad 0
x32_brk_offs:     .quad 0
x32_brk_depths:   .quad 0
x32_cnt_offs:     .quad 0
x32_cnt_depths:   .quad 0
x32_trap_cnt:     .quad 0
x32_trap_tab:     .quad 0                       # { jcc_disp_off(4), trap_code(4), pad(8) }

SEC_TEXT

x32_ensure_bufs:
    cmp qword ptr [rip + x32_brk_offs], 0
    jne 1f
    mov rdi, (X32_MAX_JUMPS * 4) * 4 + (X32_MAX_TRAPS * 16)
    call sys_mmap_anon
    test rax, rax
    jns 2f
    jmp fatal_arena_oom
2:
    mov qword ptr [rip + x32_brk_offs], rax
    add rax, X32_MAX_JUMPS * 4
    mov qword ptr [rip + x32_brk_depths], rax
    add rax, X32_MAX_JUMPS * 4
    mov qword ptr [rip + x32_cnt_offs], rax
    add rax, X32_MAX_JUMPS * 4
    mov qword ptr [rip + x32_cnt_depths], rax
    add rax, X32_MAX_JUMPS * 4
    mov qword ptr [rip + x32_trap_tab], rax
1:  ret

# Modular subsystems (zero-overhead assembler includes)
.include "compiler/backend/x86_32/modules/emit_utils.inc"
.include "compiler/backend/x86_32/modules/driver_fn_stmt.inc"
.include "compiler/backend/x86_32/modules/expr_builtins.inc"
.include "compiler/backend/x86_32/modules/runtime.inc"
.include "compiler/backend/x86_32/modules/short_calls.inc"
