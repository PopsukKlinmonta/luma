# compiler/backend/riscv/target.s - RISC-V RV32/RV64 (ESP32-C3/RP2350/Satellites)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.section .text
.global riscv_target_report_status
riscv_target_report_status:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lrv_msg]
    call write_cstr
    ret

.section .rodata
.Lrv_msg:
    .asciz "error[E0501]: target 'riscv32/riscv64' (ESP32-C3/C6, RP2350, satellites) encoder is scheduled for v0.2\n  caused by: v0.1 currently emits native x86_64 ELF64 and 16-bit x86 MBR flat binaries\n  help / what you can do: run with '--target x86_64' or '--target mbr', or check docs/architecture/overview.md\n"
