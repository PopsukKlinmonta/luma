# compiler/backend/riscv/rv32_codegen.s - Pure x86_64 ASM -> Native RISC-V 32 (RV32IM) Codegen
# Emits direct RV32IM machine code for Linux RISC-V 32 static ELF32 (e_machine = 243).
# Enforces Luma runtime safety traps (overflow, bounds, div0, shift) with exit code 101.
.intel_syntax noprefix
.include "compiler/common/defs.inc"
.include "compiler/backend/riscv/encode.inc"

.equ R32_MAX_JUMPS,  JUMPS_MAX
.equ R32_MAX_TRAPS,  65536
.equ R32_HELPER_DIVMOD64, HELPER_PAR_FOR
.equ R32_HELPER_MUL64,    HELPER_PAR_BINREC
.equ R32_HELPER_SH64,     HELPER_PAR_SLICE_DC

# RV32 register indices
.equ R32_ZERO, 0
.equ R32_RA,   1
.equ R32_SP,   2
.equ R32_T0,   5
.equ R32_T1,   6
.equ R32_T2,   7
.equ R32_S0,   8
.equ R32_S1,   9
.equ R32_A0,   10
.equ R32_A1,   11
.equ R32_A2,   12
.equ R32_A3,   13
.equ R32_A4,   14
.equ R32_A5,   15
.equ R32_A6,   16
.equ R32_A7,   17
.equ R32_S2,   18
.equ R32_S3,   19
.equ R32_S4,   20
.equ R32_S5,   21
.equ R32_T3,   28
.equ R32_T4,   29
.equ R32_T5,   30
.equ R32_T6,   31

# Short forms for the RV32 instructions used by the string runtime.
.macro RV32_ADDI dst, src, imm
    RV_I 0x13, 0, \dst, \src, \imm
.endm
.macro RV32_ADD dst, lhs, rhs
    RV_R 0x33, 0, 0, \dst, \lhs, \rhs
.endm
.macro RV32_SUB dst, lhs, rhs
    RV_R 0x33, 0, 0x20, \dst, \lhs, \rhs
.endm
.macro RV32_LW dst, base, off
    RV_I 0x03, 2, \dst, \base, \off
.endm
.macro RV32_SW src, base, off
    RV_S 0x23, 2, \base, \src, \off
.endm
.macro RV32_LBU dst, base, off
    RV_I 0x03, 4, \dst, \base, \off
.endm
.macro RV32_SB src, base, off
    RV_S 0x23, 0, \base, \src, \off
.endm
.macro RV32_B cond, lhs, rhs, delta
    RV_B \cond, \lhs, \rhs, \delta
.endm

# Copy a bounded span, leaving dst at the first byte after the copy.
.macro RV32_COPY dst, src, len
    RV32_B 0, \len, R32_ZERO, 28
    RV32_LBU R32_T6, \src, 0
    RV32_SB R32_T6, \dst, 0
    RV32_ADDI \src, \src, 1
    RV32_ADDI \dst, \dst, 1
    RV32_ADDI \len, \len, -1
    RV32_B 1, \len, R32_ZERO, -20
.endm

SEC_BSS
.p2align 3
r32_frame_sz:     .quad 0
r32_cur_vmeta:    .quad 0
r32_cur_fn_idx:   .quad 0
r32_fn_loc:       .quad 0
r32_trap_loc:     .quad 0
r32_loop_depth:   .quad 0
r32_sw_depth:     .quad 0
r32_sw_lstack:    .space 256
r32_brk_cnt:      .quad 0
r32_cnt_cnt:      .quad 0
r32_brk_offs:     .quad 0
r32_brk_depths:   .quad 0
r32_cnt_offs:     .quad 0
r32_cnt_depths:   .quad 0
r32_scope_active:  .quad 0                       # current function has a loop mark
r32_scope_safe:    .quad 0
r32_try_frame:    .quad 0
r32_trap_cnt:     .quad 0
r32_trap_tab:     .quad 0                       # { jal_off(4), code(4), pad(8) }

SEC_TEXT

r32_ensure_bufs:
    cmp qword ptr [rip + r32_brk_offs], 0
    jne 1f
    mov rdi, (R32_MAX_JUMPS * 4) * 4 + (R32_MAX_TRAPS * 16)
    call sys_mmap_anon
    test rax, rax
    jns 2f
    jmp fatal_arena_oom
2:
    mov qword ptr [rip + r32_brk_offs], rax
    add rax, R32_MAX_JUMPS * 4
    mov qword ptr [rip + r32_brk_depths], rax
    add rax, R32_MAX_JUMPS * 4
    mov qword ptr [rip + r32_cnt_offs], rax
    add rax, R32_MAX_JUMPS * 4
    mov qword ptr [rip + r32_cnt_depths], rax
    add rax, R32_MAX_JUMPS * 4
    mov qword ptr [rip + r32_trap_tab], rax
1:  ret

# Modular subsystems (zero-overhead assembler includes)
.include "compiler/backend/riscv/rv32_modules/emit_utils.inc"
.include "compiler/backend/riscv/rv32_modules/driver_fn.inc"
.include "compiler/backend/riscv/rv32_modules/stmt.inc"
.include "compiler/backend/riscv/rv32_modules/expr_builtins.inc"
.include "compiler/backend/riscv/rv32_modules/runtime.inc"
.include "compiler/backend/riscv/rv32_modules/short_calls.inc"
