# compiler/backend/arm32/codegen.s - Pure x86_64 ASM -> Native 32-bit ARM (ARMv7-A A32) Codegen
# Emits direct ARMv7-A A32 machine code for Linux ARM32 EABI static ELF32 (e_machine = 40, EF_ARM_EABI_VER5).
# Enforces Luma runtime safety traps (overflow, bounds, div0, shift) with exit code 101.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ A32_MAX_JUMPS,  JUMPS_MAX
.equ A32_MAX_TRAPS,  65536
.equ A32_HELPER_DIVMOD,   HELPER_MEM_READ
.equ A32_HELPER_DIVMOD64, HELPER_PAR_FOR
.equ A32_HELPER_MUL64,    HELPER_PAR_BINREC
.equ A32_HELPER_SH64,     HELPER_PAR_SLICE_DC

# ARM32 A32 condition codes
.equ CC_EQ, 0x0
.equ CC_NE, 0x1
.equ CC_CS, 0x2     # unsigned >= (HS)
.equ CC_CC, 0x3     # unsigned <  (LO)
.equ CC_MI, 0x4     # negative
.equ CC_PL, 0x5     # non-negative
.equ CC_VS, 0x6     # signed overflow
.equ CC_HI, 0x8     # unsigned >
.equ CC_LS, 0x9     # unsigned <=
.equ CC_GE, 0xA     # signed >=
.equ CC_LT, 0xB     # signed <
.equ CC_GT, 0xC     # signed >
.equ CC_LE, 0xD     # signed <=
.equ CC_AL, 0xE

SEC_BSS
.p2align 3
a32_frame_sz:     .quad 0
a32_cur_vmeta:    .quad 0
a32_cur_fn_idx:   .quad 0
a32_catch_off:    .quad 0
a32_mark_bytes:   .quad 0
a32_bool_offset:  .quad 0
a32_has_sb:       .quad 0
a32_loop_depth:   .quad 0
a32_sw_depth:     .quad 0
a32_sw_lstack:    .space 256
a32_brk_cnt:      .quad 0
a32_cnt_cnt:      .quad 0
a32_brk_offs:     .quad 0
a32_brk_depths:   .quad 0
a32_cnt_offs:     .quad 0
a32_cnt_depths:   .quad 0
a32_trap_cnt:     .quad 0
a32_trap_tab:     .quad 0                       # { b_off(4), trap_code(4), pad(8) }

SEC_TEXT

a32_ensure_bufs:
    cmp qword ptr [rip + a32_brk_offs], 0
    jne 1f
    mov rdi, (A32_MAX_JUMPS * 4) * 4 + (A32_MAX_TRAPS * 16)
    call sys_mmap_anon
    test rax, rax
    jns 2f
    jmp fatal_arena_oom
2:
    mov qword ptr [rip + a32_brk_offs], rax
    add rax, A32_MAX_JUMPS * 4
    mov qword ptr [rip + a32_brk_depths], rax
    add rax, A32_MAX_JUMPS * 4
    mov qword ptr [rip + a32_cnt_offs], rax
    add rax, A32_MAX_JUMPS * 4
    mov qword ptr [rip + a32_cnt_depths], rax
    add rax, A32_MAX_JUMPS * 4
    mov qword ptr [rip + a32_trap_tab], rax
1:  ret

# Modular subsystems (zero-overhead assembler includes)
.include "compiler/backend/arm32/modules/emit_utils.inc"
.include "compiler/backend/arm32/modules/driver_fn_stmt.inc"
.include "compiler/backend/arm32/modules/expr_builtins.inc"
.include "compiler/backend/arm32/modules/runtime.inc"
.include "compiler/backend/arm32/modules/short_calls.inc"
