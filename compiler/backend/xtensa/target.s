# compiler/backend/xtensa/target.s - Xtensa LX6/LX7 (ESP32) Target
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.section .text
.global xtensa_target_report_status
xtensa_target_report_status:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lxt_msg]
    call write_cstr
    ret

.section .rodata
.Lxt_msg:
    .asciz "error[E0501]: target 'xtensa' (ESP32) encoder is scheduled for v0.2\n  caused by: v0.1 currently emits native x86_64 ELF64 and 16-bit x86 MBR flat binaries\n  help / what you can do: run with '--target x86_64' or '--target mbr', or check docs/architecture/overview.md\n"
