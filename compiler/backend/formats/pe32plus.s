# compiler/backend/formats/pe32plus.s - UEFI PE32+ (.efi) Container Emitter
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.section .text
.global pe32plus_report_status
pe32plus_report_status:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lpe_msg]
    call write_cstr
    ret

.section .rodata
.Lpe_msg:
    .asciz "error[E0501]: target 'uefi' (PE32+ .efi MS-x64 ABI) emitter is scheduled for v0.2\n  caused by: v0.1 currently emits native x86_64 ELF64 and 16-bit x86 MBR flat binaries\n  help / what you can do: use '--target mbr' for boot-sector testing or '--target x86_64' for Linux ELF64\n"
