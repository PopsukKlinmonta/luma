# Linux x86-64 fs.replaceBytes. Keep the same write protocol as the host
# formatter, with local syscall wrappers so the template has no relocations.
.macro rf_call name
    call .Lrf_sys_\name
.endm
    cmp rdx, rax                       # reject negative and oversized counts
    jbe 1f
    mov rax, -1
    jmp .Lrf_done
1:  call .Lrf_main
    test rax, rax; jns .Lrf_done
    mov rax, -1
    jmp .Lrf_done
.Lrf_main:
.include "compiler/project/replace_source.inc"
.Lrf_sys_replace_mode:
.include "compiler/common/linux_replace_mode.inc"
.Lrf_sys_getpid:
    mov eax, SYS_GETPID; syscall; ret
.Lrf_sys_readlink:
    mov eax, SYS_READLINK; syscall; ret
.Lrf_sys_open:
    mov eax, SYS_OPEN; syscall; ret
.Lrf_sys_write:
    mov eax, SYS_WRITE; syscall; ret
.Lrf_sys_close:
    mov eax, SYS_CLOSE; syscall; ret
.Lrf_sys_chmod:
    mov eax, SYS_CHMOD; syscall; ret
.Lrf_sys_rename:
    mov eax, SYS_RENAME; syscall; ret
.Lrf_sys_unlink:
    mov eax, SYS_UNLINK; syscall; ret
.Lrf_done:
