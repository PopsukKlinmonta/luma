# compiler/backend/arm/target.s - ARM Cortex-M (Pi Pico RP2040) / AArch64 Target
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.section .text
.global arm_target_report_status
arm_target_report_status:
    mov edi, STDERR_FD
    lea rsi, [rip + .Larm_msg]
    call write_cstr
    ret

.section .rodata
.Larm_msg:
    .asciz "error[E0501]: target 'arm-cortex-m' (Pi Pico / RP2040 / ARM) encoder is scheduled for v0.2\n  caused by: v0.1 currently emits native x86_64 ELF64 and 16-bit x86 MBR flat binaries\n  help / what you can do: run with '--target x86_64' or '--target mbr', or check docs/architecture/overview.md\n"
