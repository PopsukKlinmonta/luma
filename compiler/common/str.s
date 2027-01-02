# compiler/common/str.s - String & Memory Primitives (Pure x86_64 ASM)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT

# cstr_len(rdi=s) -> rax
.global cstr_len
cstr_len:
    xor eax, eax
.Lcl_loop:
    cmp byte ptr [rdi + rax], 0
    je .Lcl_done
    inc rax
    jmp .Lcl_loop
.Lcl_done:
    ret

# cstr_eq(rdi=a, rsi=b) -> rax (1 if equal, 0 otherwise)
.global cstr_eq
cstr_eq:
.Lce_loop:
    mov al, byte ptr [rdi]
    mov cl, byte ptr [rsi]
    cmp al, cl
    jne .Lce_no
    test al, al
    jz .Lce_yes
    inc rdi
    inc rsi
    jmp .Lce_loop
.Lce_yes:
    mov eax, 1
    ret
.Lce_no:
    xor eax, eax
    ret

# slice_eq(rdi=p1, rsi=len1, rdx=p2, rcx=len2) -> rax (1 if equal, 0 otherwise)
.global slice_eq
slice_eq:
    cmp rsi, rcx
    jne .Lse_no
    cmp rdi, rdx
    je .Lse_yes
    xor r8d, r8d
    lea r9, [rsi - 8]
.Lse_wloop:
    cmp r8, r9
    jg .Lse_bloop
    mov rax, qword ptr [rdi + r8]
    cmp rax, qword ptr [rdx + r8]
    jne .Lse_no
    add r8, 8
    jmp .Lse_wloop
.Lse_bloop:
    cmp r8, rsi
    jae .Lse_yes
    mov al, byte ptr [rdi + r8]
    cmp al, byte ptr [rdx + r8]
    jne .Lse_no
    inc r8
    jmp .Lse_bloop
.Lse_yes:
    mov eax, 1
    ret
.Lse_no:
    xor eax, eax
    ret

# slice_eq_cstr(rdi=ptr, rsi=len, rdx=cstr) -> rax (1 if equal, 0 otherwise)
.global slice_eq_cstr
slice_eq_cstr:
    xor r8d, r8d
.Lsec_loop:
    cmp r8, rsi
    jae .Lsec_end
    mov al, byte ptr [rdx + r8]
    test al, al
    jz .Lsec_no
    cmp al, byte ptr [rdi + r8]
    jne .Lsec_no
    inc r8
    jmp .Lsec_loop
.Lsec_end:
    cmp byte ptr [rdx + r8], 0
    jne .Lsec_no
    mov eax, 1
    ret
.Lsec_no:
    xor eax, eax
    ret

# mem_copy(rdi=dst, rsi=src, rdx=len) -> rax (dst); advances rdi by len
.global mem_copy
mem_copy:
    mov rax, rdi
    mov rcx, rdx
    shr rcx, 3
    cld
    rep movsq
    mov rcx, rdx
    and ecx, 7
    rep movsb
    ret

# mem_zero(rdi=dst, rsi=len)
.global mem_zero
mem_zero:
    xor eax, eax
    mov rcx, rsi
    shr rcx, 3
    cld
    rep stosq
    mov rcx, rsi
    and ecx, 7
    rep stosb
    ret

# cstr_concat(rdi=dst, rsi=a, rdx=b) -> dst filled with a+b+NUL
.global cstr_concat
cstr_concat:
    mov r8, rdi
.Lcc_a:
    mov al, byte ptr [rsi]
    test al, al
    jz .Lcc_b
    mov byte ptr [r8], al
    inc rsi
    inc r8
    jmp .Lcc_a
.Lcc_b:
    mov al, byte ptr [rdx]
    mov byte ptr [r8], al
    test al, al
    jz .Lcc_done
    inc rdx
    inc r8
    jmp .Lcc_b
.Lcc_done:
    ret

# version_check_min(rdi=slice_ptr, rsi=slice_len) -> eax
#   0  = valid and current >= req
#  -1  = valid and current < req (compiler too old, E0502)
#  -2  = invalid version requirement syntax or >64-bit component (#96)
# Accepts "MAJOR[.MINOR[.PATCH]]" with optional leading ">=" (followed by optional spaces)
# and/or optional lowercase "v". Rejects empty strings, bare ">", "^", "~", "=", trailing junk,
# empty components after ".", and unsigned 64-bit overflow.
.global version_check_min
version_check_min:
    push r12
    push r13

    mov r12, rdi
    mov r13, rsi
    xor ecx, ecx            # index
    movabs rsi, 0x1999999999999999  # UINT64_MAX / 10

    cmp rcx, r13; jae .Lvcm_invalid
    movzx eax, byte ptr [r12 + rcx]
    cmp al, '>'; jne .Lvcm_chk_v
    inc rcx
    cmp rcx, r13; jae .Lvcm_invalid
    cmp byte ptr [r12 + rcx], '='; jne .Lvcm_invalid
    inc rcx
.Lvcm_skip_sp:
    cmp rcx, r13; jae .Lvcm_invalid
    movzx eax, byte ptr [r12 + rcx]
    cmp al, ' '; je 1f
    cmp al, 9;   jne .Lvcm_chk_v
1:  inc rcx
    jmp .Lvcm_skip_sp

.Lvcm_chk_v:
    cmp rcx, r13; jae .Lvcm_invalid
    cmp byte ptr [r12 + rcx], 'v'; jne .Lvcm_parse
    inc rcx

.Lvcm_parse:
    # Parse major (r8), minor (r9), patch (r10)
    xor r8d, r8d
    xor r9d, r9d
    xor r10d, r10d

    # --- MAJOR (required, >= 1 digit) ---
    xor edi, edi
.Lvcm_maj:
    cmp rcx, r13; jae .Lvcm_maj_end
    movzx eax, byte ptr [r12 + rcx]
    cmp al, '.'; je .Lvcm_maj_dot
    cmp al, '0'; jb .Lvcm_invalid
    cmp al, '9'; ja .Lvcm_invalid
    sub eax, '0'
    cmp r8, rsi; ja .Lvcm_invalid
    jb 1f
    cmp eax, 5;  ja .Lvcm_invalid
1:  imul r8, r8, 10
    add r8, rax
    inc edi
    inc rcx
    jmp .Lvcm_maj
.Lvcm_maj_end:
    test edi, edi; jz .Lvcm_invalid
    jmp .Lvcm_cmp
.Lvcm_maj_dot:
    test edi, edi; jz .Lvcm_invalid
    inc rcx

    # --- MINOR (required after '.', >= 1 digit) ---
    xor edi, edi
.Lvcm_min:
    cmp rcx, r13; jae .Lvcm_min_end
    movzx eax, byte ptr [r12 + rcx]
    cmp al, '.'; je .Lvcm_min_dot
    cmp al, '0'; jb .Lvcm_invalid
    cmp al, '9'; ja .Lvcm_invalid
    sub eax, '0'
    cmp r9, rsi; ja .Lvcm_invalid
    jb 1f
    cmp eax, 5;  ja .Lvcm_invalid
1:  imul r9, r9, 10
    add r9, rax
    inc edi
    inc rcx
    jmp .Lvcm_min
.Lvcm_min_end:
    test edi, edi; jz .Lvcm_invalid
    jmp .Lvcm_cmp
.Lvcm_min_dot:
    test edi, edi; jz .Lvcm_invalid
    inc rcx

    # --- PATCH (required after second '.', >= 1 digit, must reach end) ---
    xor edi, edi
.Lvcm_pat:
    cmp rcx, r13; jae .Lvcm_pat_end
    movzx eax, byte ptr [r12 + rcx]
    cmp al, '0'; jb .Lvcm_invalid
    cmp al, '9'; ja .Lvcm_invalid
    sub eax, '0'
    cmp r10, rsi; ja .Lvcm_invalid
    jb 1f
    cmp eax, 5;   ja .Lvcm_invalid
1:  imul r10, r10, 10
    add r10, rax
    inc edi
    inc rcx
    jmp .Lvcm_pat
.Lvcm_pat_end:
    test edi, edi; jz .Lvcm_invalid

.Lvcm_cmp:
    cmp r8, LUMA_VER_MAJOR
    ja .Lvcm_too_old
    jb .Lvcm_ok
    cmp r9, LUMA_VER_MINOR
    ja .Lvcm_too_old
    jb .Lvcm_ok
    cmp r10, LUMA_VER_PATCH
    ja .Lvcm_too_old
.Lvcm_ok:
    xor eax, eax
    jmp .Lvcm_ret
.Lvcm_too_old:
    mov eax, -1
    jmp .Lvcm_ret
.Lvcm_invalid:
    mov eax, -2
.Lvcm_ret:
    pop r13
    pop r12
    ret

# ==============================================================================
# Shared Host I/O Routines (single definition for all 6 hosts, #296 / #98 / #297 / #299)
# ==============================================================================

# write_cstr(rdi=fd, rsi=cstr) -> rax
.global write_cstr
write_cstr:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov rdi, rsi
    call cstr_len
    mov rdi, rbx
    mov rsi, r12
    mov rdx, rax
    call sys_write
    add rsp, 8
    pop r12
    pop rbx
    ret

# write_u64(rdi=fd, rsi=value) -> rax
.global write_u64
write_u64:
    push rbp
    mov rbp, rsp
    sub rsp, 48
    mov r8, rdi             # fd
    mov rax, rsi            # value
    lea rcx, [rbp - 1]
    mov byte ptr [rcx], 0
    test rax, rax
    jnz .Lwu_loop
    dec rcx
    mov byte ptr [rcx], '0'
    jmp .Lwu_emit
.Lwu_loop:
    xor edx, edx
    mov r9, 10
    div r9
    add dl, '0'
    dec rcx
    mov byte ptr [rcx], dl
    test rax, rax
    jnz .Lwu_loop
.Lwu_emit:
    lea rdx, [rbp - 1]
    sub rdx, rcx
    mov rdi, r8
    mov rsi, rcx
    call sys_write
    leave
    ret

# read_entire_file(rdi=path, rsi=dst_buf, rdx=max_cap) -> rax (bytes read or -1)
# Reads until EOF (0) so pipes, /dev/stdin, and process substitutions work (#98).
# Uses sys_stat_dev_ino only as an early rejection for regular files >= max_cap.
.global read_entire_file
read_entire_file:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    push rbx
    push r12
    push r13
    push r14

    mov rbx, rdi            # path
    mov r12, rsi            # dst_buf
    mov r13, rdx            # max_cap

    # Early reject regular files whose reported size already exceeds max_cap - 1
    lea rsi, [rbp - 16]
    call sys_stat_dev_ino
    test rax, rax
    js .Lref_open
    cmp rax, r13
    jae .Lref_err

.Lref_open:
    mov rdi, rbx
    xor esi, esi            # O_RDONLY
    xor edx, edx
    call sys_open
    test rax, rax
    js .Lref_err
    mov rbx, rax            # fd

    xor r14d, r14d          # total read
.Lref_loop:
    cmp r14, r13
    jae .Lref_close_err     # buffer full before EOF (keep 1 byte for NUL)
    mov rdi, rbx
    lea rsi, [r12 + r14]
    mov rdx, r13
    sub rdx, r14
    call sys_read
    cmp rax, -4             # EINTR
    je .Lref_loop
    test rax, rax
    js .Lref_close_err
    jz .Lref_done
    add r14, rax
    jmp .Lref_loop

.Lref_done:
    mov byte ptr [r12 + r14], 0
    mov rdi, rbx
    call sys_close
    mov rax, r14
    jmp .Lref_ret

.Lref_close_err:
    mov rdi, rbx
    call sys_close
.Lref_err:
    mov rax, -1
.Lref_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# write_entire_file(rdi=path, rsi=buf, rdx=len, rcx=mode) -> rax (0 ok, negative error)
# Atomic write via temporary file in the same directory + rename (#297, #299):
#   - Preserves previous output on write/close failure (e.g. RLIMIT_FSIZE / ENOSPC).
#   - Checks sys_close return value on both atomic and direct paths.
#   - Sets execute bits for classes with read permission when overwriting a regular
#     file with an executable (mode & 0111), preserving private modes such as 0700.
#   - Preserves non-regular targets (e.g. /dev/null) via direct write without rename.
#   - Probes O_WRONLY without O_TRUNC on Linux so running executables return -ETXTBSY.
.global write_entire_file
write_entire_file:
    push rbp
    mov rbp, rsp
    sub rsp, 56
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rbx, rdi            # path
    mov r12, rsi            # buf
    mov r13, rdx            # len
    mov qword ptr [rbp - 8], rcx    # requested mode
    mov qword ptr [rbp - 16], 0     # need_chmod (1 if existing regular file)

    # Check if path is an existing writable, unaliased regular file
    mov rdi, rbx
    call sys_replace_mode
    test eax, eax
    js .Lwef_not_reg

    # Existing regular file: old mode is in eax
    mov r14d, eax

.if (HOST_DARWIN == 0) && (HOST_WIN64 == 0)
    # Linux/FreeBSD: probe O_WRONLY without truncation so running binaries return -ETXTBSY (#297, #599)
    mov rdi, rbx
    mov esi, O_WRONLY
    xor edx, edx
    call sys_open
    test rax, rax
    js .Lwef_ret
    mov rdi, rax
    call sys_close
.endif

    # Compute target mode from old mode (r14d) and requested mode ([rbp - 8]) (#299):
    # - Executable (req & 0111): add +x only for classes that can read (0700 stays 0700, 0644 -> 0755)
    # - Non-executable (req & 0111 == 0): clear execute bits (object files / images stay non-exec)
    mov rcx, qword ptr [rbp - 8]
    test ecx, 0111
    jz .Lwef_nonexec_mode
    mov eax, r14d
    and eax, 0444
    shr eax, 2
    or r14d, eax
    jmp .Lwef_set_mode
.Lwef_nonexec_mode:
    and r14d, 0666
.Lwef_set_mode:
    mov qword ptr [rbp - 8], r14
    mov qword ptr [rbp - 16], 1
    jmp .Lwef_atomic

.Lwef_not_reg:
    # Distinguish non-existent path (atomic create) from existing non-regular target (/dev/null, dir, ro)
    mov rdi, rbx
    lea rsi, [rbp - 32]
    call sys_stat_dev_ino
    test rax, rax
    jns .Lwef_direct        # exists & not replaceable regular file -> direct write

.Lwef_atomic:
    # Build "<dir>.luma_tmp_<pid>_<seq>" in g_wef_tmp_path
    mov rdi, rbx
    call cstr_len
    cmp rax, 4000
    jae .Lwef_direct
    # Find last path separator ('/' on Unix, '/' or '\' on Windows)
    mov rcx, rax
    xor r14d, r14d          # dir_prefix_len (includes trailing separator)
.Lwef_find_sep:
    test rcx, rcx
    jz .Lwef_got_dir
    dec rcx
    movzx edx, byte ptr [rbx + rcx]
    cmp dl, '/'
    je .Lwef_sep_found
.if HOST_WIN64
    cmp dl, 92              # '\'
    je .Lwef_sep_found
.endif
    jmp .Lwef_find_sep
.Lwef_sep_found:
    lea r14, [rcx + 1]
.Lwef_got_dir:
    call sys_getpid
    mov qword ptr [rbp - 24], rax   # pid
    mov qword ptr [rbp - 32], 0     # attempt counter (0..7)

.Lwef_mktemp:
    lea rdi, [rip + g_wef_tmp_path]
    test r14, r14
    jz .Lwef_copy_pref
    mov rsi, rbx
    mov rdx, r14
    call mem_copy
.Lwef_copy_pref:
    lea rdi, [rip + g_wef_tmp_path]
    add rdi, r14
    lea rsi, [rip + .Lwef_tmp_pref]
    mov edx, 10                     # ".luma_tmp_"
    call mem_copy
    lea r15, [rip + g_wef_tmp_path]
    add r15, r14
    add r15, 10

    # Format pid decimal into [r15..]
    mov rax, qword ptr [rbp - 24]
    call .Lwef_fmt_u64
    mov byte ptr [r15], '_'
    inc r15
    mov rax, qword ptr [rip + g_wef_seq]
    inc qword ptr [rip + g_wef_seq]
    call .Lwef_fmt_u64
    mov byte ptr [r15], 0

    lea rdi, [rip + g_wef_tmp_path]
    mov esi, O_WCX
    mov rdx, qword ptr [rbp - 8]
    call sys_open
    test rax, rax
    jns .Lwef_opened_tmp
    # Retry on EEXIST (-17) up to 8 times; propagate all other errors immediately
    cmp rax, -17
    jne .Lwef_ret
    inc qword ptr [rbp - 32]
    cmp qword ptr [rbp - 32], 8
    jb .Lwef_mktemp
    jmp .Lwef_ret

.Lwef_opened_tmp:
    mov r14, rax            # fd
    xor r15d, r15d          # bytes written
.Lwef_wloop:
    cmp r15, r13
    jae .Lwef_wdone
    mov rdi, r14
    lea rsi, [r12 + r15]
    mov rdx, r13
    sub rdx, r15
    call sys_write
    cmp rax, -4             # EINTR
    je .Lwef_wloop
    test rax, rax
    jle .Lwef_werr
    add r15, rax
    jmp .Lwef_wloop

.Lwef_wdone:
    mov rdi, r14
    call sys_close
    test rax, rax
    js .Lwef_unlink_err

.if HOST_WIN64 == 0
    cmp qword ptr [rbp - 16], 0
    je .Lwef_rename
    lea rdi, [rip + g_wef_tmp_path]
    mov rsi, qword ptr [rbp - 8]
    call sys_chmod
    test rax, rax
    js .Lwef_unlink_err
.endif

.Lwef_rename:
    lea rdi, [rip + g_wef_tmp_path]
    mov rsi, rbx
    call sys_rename
    test rax, rax
    js .Lwef_unlink_err
    xor eax, eax
    jmp .Lwef_ret

.Lwef_werr:
    test rax, rax
    js 1f
    mov rax, -1
1:  mov r15, rax            # save negative error code
    mov rdi, r14
    call sys_close
    mov rax, r15
.Lwef_unlink_err:
    mov r15, rax
    lea rdi, [rip + g_wef_tmp_path]
    call sys_unlink
    mov rax, r15
    jmp .Lwef_ret

# Direct write path for non-regular existing targets (e.g. /dev/null, pipes, read-only check)
.Lwef_direct:
.if HOST_WIN64 == 0
    # Refuse to follow symlinks or aliased files directly in world-writable
    # /tmp, /var/tmp, or /private/tmp (including repeated '/' and '/./' prefixes)
    cmp byte ptr [rbx], '/'
    jne .Lwef_direct_open
    mov rcx, rbx
1:  cmp byte ptr [rcx], '/'
    jne 2f
    inc rcx
    jmp 1b
2:  # Optional "var/" or "private/" prefix before "tmp/"
    cmp byte ptr [rcx + 0], 'v'
    jne 3f
    cmp byte ptr [rcx + 1], 'a'
    jne 3f
    cmp byte ptr [rcx + 2], 'r'
    jne 3f
    cmp byte ptr [rcx + 3], '/'
    jne 3f
    add rcx, 4
    jmp 4f
3:  cmp byte ptr [rcx + 0], 'p'
    jne 5f
    cmp byte ptr [rcx + 1], 'r'
    jne 5f
    cmp byte ptr [rcx + 2], 'i'
    jne 5f
    cmp byte ptr [rcx + 3], 'v'
    jne 5f
    cmp byte ptr [rcx + 4], 'a'
    jne 5f
    cmp byte ptr [rcx + 5], 't'
    jne 5f
    cmp byte ptr [rcx + 6], 'e'
    jne 5f
    cmp byte ptr [rcx + 7], '/'
    jne 5f
    add rcx, 8
4:  cmp byte ptr [rcx], '/'
    jne 5f
    inc rcx
    jmp 4b
5:  cmp byte ptr [rcx + 0], 't'
    jne .Lwef_direct_open
    cmp byte ptr [rcx + 1], 'm'
    jne .Lwef_direct_open
    cmp byte ptr [rcx + 2], 'p'
    jne .Lwef_direct_open
    cmp byte ptr [rcx + 3], '/'
    jne .Lwef_direct_open
    add rcx, 4
6:  cmp byte ptr [rcx], '/'
    je 7f
    cmp byte ptr [rcx], '.'
    jne 8f
    cmp byte ptr [rcx + 1], '/'
    jne 8f
    add rcx, 2
    jmp 6b
7:  inc rcx
    jmp 6b
8:  movzx eax, byte ptr [rcx]
    test al, al
    jz .Lwef_direct_refuse
    cmp al, '/'
    je 9f
    inc rcx
    jmp 8b
9:  inc rcx
    cmp byte ptr [rcx], '/'
    je 9b
    cmp byte ptr [rcx], 0
    jne .Lwef_direct_open
.Lwef_direct_refuse:
    mov rax, -17
    jmp .Lwef_ret
.Lwef_direct_open:
.endif
    mov rdi, rbx
    mov esi, O_WCT
    mov rdx, qword ptr [rbp - 8]
    call sys_open
    test rax, rax
    js .Lwef_ret
    mov r14, rax            # fd
    xor r15d, r15d
.Lwef_dloop:
    cmp r15, r13
    jae .Lwef_ddone
    mov rdi, r14
    lea rsi, [r12 + r15]
    mov rdx, r13
    sub rdx, r15
    call sys_write
    cmp rax, -4             # EINTR
    je .Lwef_dloop
    test rax, rax
    jle .Lwef_derr
    add r15, rax
    jmp .Lwef_dloop
.Lwef_ddone:
    mov rdi, r14
    call sys_close
    test rax, rax
    js .Lwef_ret
    xor eax, eax
    jmp .Lwef_ret
.Lwef_derr:
    test rax, rax
    js 1f
    mov rax, -1
1:  mov r15, rax
    mov rdi, r14
    call sys_close
    mov rax, r15
.Lwef_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Helper: format unsigned rax as decimal at [r15..], advancing r15. Clobbers rax, rcx, rdx, r8, r9.
.Lwef_fmt_u64:
    sub rsp, 32
    lea r8, [rsp + 31]
    xor ecx, ecx
    mov r9, 10
1:  xor edx, edx
    div r9
    add dl, '0'
    dec r8
    mov byte ptr [r8], dl
    inc ecx
    test rax, rax
    jnz 1b
2:  mov al, byte ptr [r8]
    mov byte ptr [r15], al
    inc r8
    inc r15
    dec ecx
    jnz 2b
    add rsp, 32
    ret

# report_child_signal(edi=sig) -> eax (128 + sig)
# Shared across all Unix hosts (#296).
.global report_child_signal
report_child_signal:
    push r12
    mov r12d, edi
    mov edi, STDERR_FD
    lea rsi, [rip + .Lcsig_msg]
    call write_cstr
    mov edi, STDERR_FD
    mov esi, r12d
    call write_u64
    lea rsi, [rip + .Lcsig_other]
    cmp r12d, 4;  jne 1f; lea rsi, [rip + .Lcsig_ill]
1:  cmp r12d, 6;  jne 2f; lea rsi, [rip + .Lcsig_abrt]
.if HOST_DARWIN || HOST_FREEBSD
2:  cmp r12d, 10; jne 3f; lea rsi, [rip + .Lcsig_bus]
.else
2:  cmp r12d, 7;  jne 3f; lea rsi, [rip + .Lcsig_bus]
.endif
3:  cmp r12d, 8;  jne 4f; lea rsi, [rip + .Lcsig_fpe]
4:  cmp r12d, 11; jne 5f; lea rsi, [rip + .Lcsig_segv]
5:  mov edi, STDERR_FD
    call write_cstr
    lea eax, [r12 + 128]
    pop r12
    ret

SEC_BSS
.p2align 3
g_wef_seq:      .quad 0
g_wef_tmp_path: .space 4200

SEC_RODATA
.Lwef_tmp_pref: .asciz ".luma_tmp_"
.Lcsig_msg:     .asciz "error: program terminated by signal "
.Lcsig_ill:     .asciz " (SIGILL: illegal instruction)\n"
.Lcsig_abrt:    .asciz " (SIGABRT: aborted)\n"
.Lcsig_bus:     .asciz " (SIGBUS: bus error)\n"
.Lcsig_fpe:     .asciz " (SIGFPE: integer division by zero or overflow)\n"
.Lcsig_segv:    .asciz " (SIGSEGV: invalid memory access or stack overflow)\n"
.Lcsig_other:   .asciz "\n"
