# compiler/project/fmt.s - Pure-ASM Comment-Preserving Luma Source Formatter
# Formats Luma source text with 4-space brace indentation, clean operator/punctuation
# spacing, blank-line collapsing, and verbatim comment/string preservation.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT

.macro rf_call name
    call sys_\name
.endm

.global fmt_replace_source
fmt_replace_source:
.include "compiler/project/replace_source.inc"

# fmt_emit_byte(al=byte): appends to [r13 + r14] if r14 < r15; caller keeps r13=dst, r14=out_len, r15=dst_cap
fmt_emit_byte:
    cmp r14, r15
    jae 1f
    mov byte ptr [r13 + r14], al
    inc r14
1:  ret

# luma_format_source(rdi=src_ptr, rsi=src_len, rdx=dst_buf, rcx=dst_cap) -> rax (out_len or -1 on overflow)
.global luma_format_source
luma_format_source:
    push rbp
    mov rbp, rsp
    sub rsp, 352                            # includes 32 interpolation brace counts
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rbp - 8], rdi            # src_ptr
    mov qword ptr [rbp - 16], rsi           # src_len
    mov r13, rdx                            # dst_buf
    xor r14d, r14d                          # out_len
    mov r15, rcx                            # dst_cap
    mov qword ptr [rbp - 24], 0             # indent (4 spaces per level)
    mov qword ptr [rbp - 32], 0             # in_block_comment
    mov qword ptr [rbp - 40], 0             # prev_blank
    mov qword ptr [rbp - 48], 0             # wrote_any
    xor ebx, ebx                            # pos in src

.Lfmt_line_loop:
    cmp r14, r15
    jae .Lfmt_ovf
    cmp rbx, qword ptr [rbp - 16]
    jae .Lfmt_eof

    call .Lfmt_find_end
    jmp .Lfmt_tr_done

# Find trimmed end r12 and next_pos, starting at rbx (also after a literal).
.Lfmt_find_end:
    mov r8, qword ptr [rbp - 8]
    mov r9, qword ptr [rbp - 16]
    mov r12, rbx
.Lfmt_eol_scan:
    cmp r12, r9
    jae .Lfmt_eol_found
    movzx eax, byte ptr [r8 + r12]
    cmp eax, 10                             # '\n'
    je .Lfmt_eol_found
    inc r12
    jmp .Lfmt_eol_scan
.Lfmt_eol_found:
    # Compute next_pos (after '\n') and strip trailing '\r'
    mov rax, r12
    cmp rax, r9
    jae 1f
    inc rax
1:  mov qword ptr [rbp - 56], rax           # next_pos
    cmp r12, rbx
    jbe .Lfmt_trim_right
    cmp byte ptr [r8 + r12 - 1], 13         # '\r'
    jne .Lfmt_trim_right
    dec r12

.Lfmt_trim_right:
    cmp r12, rbx
    jbe .Lfmt_end_ret
    movzx eax, byte ptr [r8 + r12 - 1]
    cmp eax, 32                             # ' '
    je 1f
    cmp eax, 9                              # '\t'
    jne .Lfmt_end_ret
1:  dec r12
    jmp .Lfmt_trim_right
.Lfmt_end_ret:
    ret
.Lfmt_tr_done:

    # Keep continuation indentation. The body scanner copies through */ and
    # processes any remaining code or comments on the same line.
    cmp qword ptr [rbp - 32], 0
    je .Lfmt_code_line
    mov qword ptr [rbp - 40], 0
    mov qword ptr [rbp - 48], 1
    jmp .Lfmt_body_init

.Lfmt_code_line:
    # Trim leading whitespace
.Lfmt_trim_left:
    cmp rbx, r12
    jae .Lfmt_blank_line
    movzx eax, byte ptr [r8 + rbx]
    cmp eax, 32
    je 1f
    cmp eax, 9
    jne .Lfmt_tl_done
1:  inc rbx
    jmp .Lfmt_trim_left

.Lfmt_blank_line:
    cmp qword ptr [rbp - 48], 0
    je .Lfmt_next_line
    cmp qword ptr [rbp - 40], 0
    jne .Lfmt_next_line
    mov eax, 10
    call fmt_emit_byte
    mov qword ptr [rbp - 40], 1
    jmp .Lfmt_next_line

.Lfmt_tl_done:
    mov qword ptr [rbp - 40], 0
    mov qword ptr [rbp - 48], 1

    # Count leading '}' characters for dedent
    xor ecx, ecx
    mov rdx, rbx
.Lfmt_lead_rb:
    cmp rdx, r12
    jae .Lfmt_lead_done
    cmp byte ptr [r8 + rdx], 125            # '}'
    jne .Lfmt_lead_done
    inc rcx
    inc rdx
    jmp .Lfmt_lead_rb
.Lfmt_lead_done:
    mov rax, qword ptr [rbp - 24]
    sub rax, rcx
    jns 1f
    xor eax, eax
1:  shl rax, 2                              # line_indent * 4 spaces
    mov rcx, rax
.Lfmt_emit_ind:
    test rcx, rcx
    jz .Lfmt_body_init
    mov eax, 32
    call fmt_emit_byte
    dec rcx
    jmp .Lfmt_emit_ind

.Lfmt_body_init:
    mov qword ptr [rbp - 64], 0             # line_lbraces
    mov qword ptr [rbp - 72], 0             # line_rbraces
    mov qword ptr [rbp - 80], 0             # last_out (char)
    mov qword ptr [rbp - 88], 0             # pending_space (0/1)
    xor r11d, r11d                          # in_line_comment (0/1)

.Lfmt_char_loop:
    cmp rbx, r12
    jae .Lfmt_line_done
    mov r8, qword ptr [rbp - 8]
    movzx eax, byte ptr [r8 + rbx]

    # Inside line comment: verbatim to EOL
    test r11d, r11d
    jz 1f
    call fmt_emit_byte
    inc rbx
    jmp .Lfmt_char_loop
1:
    # Inside block comment: verbatim until */
    cmp qword ptr [rbp - 32], 0
    je 2f
    call fmt_emit_byte
    cmp eax, 42                             # '*'
    jne 10f
    lea rcx, [rbx + 1]
    cmp rcx, r12
    jae 10f
    cmp byte ptr [r8 + rcx], 47             # '/'
    jne 10f
    mov eax, 47
    call fmt_emit_byte
    mov qword ptr [rbp - 32], 0
    mov qword ptr [rbp - 80], 47
    add rbx, 2
    jmp .Lfmt_char_loop
10: inc rbx
    jmp .Lfmt_char_loop
2:
    # Whitespace -> pending_space = 1
    cmp eax, 32
    je .Lfmt_ws
    cmp eax, 9
    je .Lfmt_ws

    # String start '"' or template string '`'
    cmp eax, 34
    je .Lfmt_str_start
    cmp eax, 96
    je .Lfmt_str_start

    # Comments: // or /*
    cmp eax, 47                             # '/'
    jne .Lfmt_chk_braces
    lea rcx, [rbx + 1]
    cmp rcx, r12
    jae .Lfmt_chk_braces
    movzx edx, byte ptr [r8 + rcx]
    cmp edx, 47                             # '//'
    je .Lfmt_lc_start
    cmp edx, 42                             # '/*'
    je .Lfmt_bc_start

.Lfmt_chk_braces:
    cmp eax, 123                            # '{'
    je .Lfmt_lbrace
    cmp eax, 125                            # '}'
    je .Lfmt_rbrace
    cmp eax, 44                             # ','
    je .Lfmt_comma
    cmp eax, 59                             # ';'
    je .Lfmt_semi
    cmp eax, 41                             # ')'
    je .Lfmt_nospace_before
    cmp eax, 93                             # ']'
    je .Lfmt_nospace_before
    cmp eax, 46                             # '.' (handle '..=' and '..')
    je .Lfmt_dot
    cmp eax, 40                             # '('
    je .Lfmt_open_delim
    cmp eax, 91                             # '['
    je .Lfmt_open_delim
    cmp eax, 58                             # ':'
    je .Lfmt_colon

    # Match <<= and >>= before their trailing <= or >= can be split off.
    lea rcx, [rbx + 1]
    cmp rcx, r12
    jae .Lfmt_chk_eq1
    movzx edx, byte ptr [r8 + rcx]
    cmp eax, edx
    jne .Lfmt_op2
    cmp eax, '<'; je .Lfmt_shift
    cmp eax, '>'; jne .Lfmt_op2
.Lfmt_shift:
    inc rcx
    cmp rcx, r12
    jae .Lfmt_ord
    cmp byte ptr [r8 + rcx], '='
    jne .Lfmt_ord
    mov ecx, 3
    jmp .Lfmt_spaced
.Lfmt_op2:
    cmp eax, 43; jne 30f; cmp edx, 43; je .Lfmt_tight2 # '++'
30: cmp eax, 45; jne 31f; cmp edx, 45; je .Lfmt_tight2 # '--'
31: cmp edx, 61                             # '?='
    jne 32f
    cmp eax, 61; je .Lfmt_spaced2           # '=='
    cmp eax, 33; je .Lfmt_spaced2           # '!='
    cmp eax, 60; je .Lfmt_spaced2           # '<='
    cmp eax, 62; je .Lfmt_spaced2           # '>='
    cmp eax, 43; je .Lfmt_spaced2           # '+='
    cmp eax, 45; je .Lfmt_spaced2           # '-='
    cmp eax, 42; je .Lfmt_spaced2           # '*='
    cmp eax, 47; je .Lfmt_spaced2           # '/='
    cmp eax, 37; je .Lfmt_spaced2           # '%='
    cmp eax, '&'; je .Lfmt_spaced2
    cmp eax, '|'; je .Lfmt_spaced2
    cmp eax, '^'; je .Lfmt_spaced2
32: cmp eax, 38; jne 33f; cmp edx, 38; je .Lfmt_spaced2 # '&&'
33: cmp eax, 124; jne 34f; cmp edx, 124; je .Lfmt_spaced2 # '||'
34: cmp eax, 63; jne 341f; cmp edx, 63; je .Lfmt_spaced2 # '??'
341: cmp eax, 61; jne 342f; cmp edx, 62; je .Lfmt_spaced2 # '=>'
342: cmp eax, 124; jne 35f; cmp edx, 62; je .Lfmt_spaced2 # '|>'
35: cmp edx, 37                             # '+%' '-%' '*%'
    jne 36f
    cmp eax, 43; je .Lfmt_spaced2
    cmp eax, 45; je .Lfmt_spaced2
    cmp eax, 42; je .Lfmt_spaced2
36: cmp edx, 124                            # '+|' '-|' '*|'
    jne .Lfmt_chk_eq1
    cmp eax, 43; je .Lfmt_spaced2
    cmp eax, 45; je .Lfmt_spaced2
    cmp eax, 42; je .Lfmt_spaced2

.Lfmt_chk_eq1:
    cmp eax, 61                             # standalone '='
    je .Lfmt_spaced1
    cmp eax, 43                             # binary '+' (preserve 1e+16)
    jne .Lfmt_ord
    mov rcx, qword ptr [rbp - 80]
    cmp rcx, 41; je .Lfmt_spaced1           # ')'
    cmp rcx, 93; je .Lfmt_spaced1           # ']'
    cmp rcx, 34; je .Lfmt_spaced1           # '"'
    cmp rcx, 96; je .Lfmt_spaced1           # '`'
    cmp rcx, 101; je .Lfmt_chk_sci          # 'e'
    cmp rcx, 69;  je .Lfmt_chk_sci          # 'E'
    cmp rcx, 48; jb .Lfmt_ord
    cmp rcx, 57; jbe .Lfmt_spaced1
    cmp rcx, 65; jb .Lfmt_ord
    cmp rcx, 90; jbe .Lfmt_spaced1
    cmp rcx, 95; je .Lfmt_spaced1
    cmp rcx, 97; jb .Lfmt_ord
    cmp rcx, 122; jbe .Lfmt_spaced1
    jmp .Lfmt_ord
.Lfmt_chk_sci:
    cmp r14, 2
    jb .Lfmt_spaced1
    movzx r9d, byte ptr [r13 + r14 - 2]
    cmp r9d, 48; jb .Lfmt_spaced1
    cmp r9d, 57; jbe .Lfmt_ord              # digit + 'e' + '+' -> scientific float
    jmp .Lfmt_spaced1

.Lfmt_ord:
    # Ordinary character
    call .Lfmt_flush_sp
    mov r8, qword ptr [rbp - 8]
    movzx eax, byte ptr [r8 + rbx]
    call fmt_emit_byte
    mov qword ptr [rbp - 80], rax
    mov qword ptr [rbp - 88], 0
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_ws:
    mov qword ptr [rbp - 88], 1
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_str_start:
    mov r10d, eax                           # quote, or zero inside an expression
    call .Lfmt_flush_sp
    mov qword ptr [rbp - 80], r10
    mov qword ptr [rbp - 88], 0
    mov r9, qword ptr [rbp - 16]
    lea rdx, [rbx + 1]                      # cursor through untrimmed source
    xor ecx, ecx                            # active interpolations
.Lfmt_quote_scan:
    cmp rdx, r9
    jae .Lfmt_incomplete
    movzx eax, byte ptr [r8 + rdx]
    inc rdx
    test r10d, r10d
    jz .Lfmt_expr
    cmp al, 92                              # escaped byte
    jne 1f
    inc rdx
    jmp .Lfmt_quote_scan
1:  cmp eax, r10d
    jne 2f
    test ecx, ecx
    jz .Lfmt_quote_copy
    xor r10d, r10d                          # return to enclosing expression
    jmp .Lfmt_quote_scan
2:  cmp r10d, 96
    jne .Lfmt_quote_scan
    cmp al, '$'
    jne .Lfmt_quote_scan
    cmp rdx, r9
    jae .Lfmt_incomplete
    cmp byte ptr [r8 + rdx], '{'
    jne .Lfmt_quote_scan
    cmp ecx, 32                             # cover both lexers (ASM 16, Luma 32)
    jae .Lfmt_incomplete
    mov qword ptr [rbp + rcx*8 - 352], 1
    inc ecx
    inc rdx
    xor r10d, r10d
    jmp .Lfmt_quote_scan

.Lfmt_expr:
    cmp al, 34
    je 1f
    cmp al, 96
    jne 2f
1:  mov r10d, eax
    jmp .Lfmt_quote_scan
2:  cmp al, '{'
    jne 3f
    inc qword ptr [rbp + rcx*8 - 360]
    jmp .Lfmt_quote_scan
3:  cmp al, '}'
    jne 4f
    dec qword ptr [rbp + rcx*8 - 360]
    jnz .Lfmt_quote_scan
    dec ecx
    mov r10d, 96
    jmp .Lfmt_quote_scan
4:  cmp al, '/'
    jne .Lfmt_quote_scan
    cmp rdx, r9
    jae .Lfmt_incomplete
    cmp byte ptr [r8 + rdx], '/'
    jne 6f
5:  inc rdx
    cmp rdx, r9
    jae .Lfmt_incomplete
    cmp byte ptr [r8 + rdx], 10
    jne 5b
    jmp .Lfmt_quote_scan
6:  cmp byte ptr [r8 + rdx], '*'
    jne .Lfmt_quote_scan
    inc rdx
7:  inc rdx
    cmp rdx, r9
    jae .Lfmt_incomplete
    cmp word ptr [r8 + rdx - 1], 0x2f2a    # */
    jne 7b
    inc rdx
    jmp .Lfmt_quote_scan

.Lfmt_incomplete:
    mov rdx, r9                             # preserve opaque suffix through EOF
    xor r10d, r10d
.Lfmt_quote_copy:
    mov rcx, rdx
    sub rcx, rbx
    mov rax, r15
    sub rax, r14
    cmp rcx, rax
    jae .Lfmt_ovf
    lea rsi, [r8 + rbx]
    lea rdi, [r13 + r14]
    add r14, rcx
    rep movsb
    test r10d, r10d
    jz .Lfmt_ret
    mov rbx, rdx
    cmp rbx, r12
    jbe .Lfmt_char_loop
    call .Lfmt_find_end                     # resume on closing delimiter's line
    jmp .Lfmt_char_loop

.Lfmt_lc_start:
    cmp qword ptr [rbp - 80], 0
    je 1f
    mov eax, 32
    call fmt_emit_byte
1:  mov eax, 47
    call fmt_emit_byte
    mov eax, 47
    call fmt_emit_byte
    mov r11d, 1
    mov qword ptr [rbp - 88], 0
    add rbx, 2
    jmp .Lfmt_char_loop

.Lfmt_bc_start:
    call .Lfmt_flush_sp
    mov eax, 47
    call fmt_emit_byte
    mov eax, 42
    call fmt_emit_byte
    mov qword ptr [rbp - 32], 1
    mov qword ptr [rbp - 88], 0
    add rbx, 2
    jmp .Lfmt_char_loop

.Lfmt_lbrace:
    inc qword ptr [rbp - 64]
    mov rcx, qword ptr [rbp - 80]
    test rcx, rcx
    jz 1f
    cmp rcx, 40; je 1f                      # '('
    cmp rcx, 91; je 1f                      # '['
    cmp rcx, 123; je 1f                     # '{'
    mov eax, 32
    call fmt_emit_byte
1:  mov eax, 123
    call fmt_emit_byte
    mov qword ptr [rbp - 80], 123
    mov qword ptr [rbp - 88], 0
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_rbrace:
    inc qword ptr [rbp - 72]
    cmp qword ptr [rbp - 88], 0
    je 1f
    mov rcx, qword ptr [rbp - 80]
    test rcx, rcx
    jz 1f
    cmp rcx, 123; je 1f                     # '{}'
    mov eax, 32
    call fmt_emit_byte
1:  mov eax, 125
    call fmt_emit_byte
    mov qword ptr [rbp - 80], 125
    mov qword ptr [rbp - 88], 0
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_comma:
    mov eax, 44
    call fmt_emit_byte
    mov qword ptr [rbp - 80], 44
    mov qword ptr [rbp - 88], 1
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_semi:
    mov eax, 59
    call fmt_emit_byte
    mov qword ptr [rbp - 80], 59
    mov qword ptr [rbp - 88], 1
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_nospace_before:
    call fmt_emit_byte
    mov qword ptr [rbp - 80], rax
    mov qword ptr [rbp - 88], 0
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_dot:
    mov eax, 46
    call fmt_emit_byte
    inc rbx
    cmp rbx, r12
    jae 1f
    cmp byte ptr [r8 + rbx], 46             # '..'
    jne 1f
    mov eax, 46
    call fmt_emit_byte
    inc rbx
    cmp rbx, r12
    jae 1f
    cmp byte ptr [r8 + rbx], 61             # '..='
    jne 1f
    mov eax, 61
    call fmt_emit_byte
    inc rbx
1:  mov qword ptr [rbp - 80], 46
    mov qword ptr [rbp - 88], 0
    jmp .Lfmt_char_loop

.Lfmt_open_delim:
    push rax
    cmp eax, 40                             # '(' -> ensure space after if/for/while/switch/catch
    jne 1f
    cmp qword ptr [rbp - 88], 0
    jne 1f
    # Check if the identifier immediately preceding '(' in [r13..r13+r14) is a control keyword
    mov rcx, r14
2:  test rcx, rcx
    jz 3f
    movzx edx, byte ptr [r13 + rcx - 1]
    cmp edx, 97; jb 3f                      # 'a'..'z'
    cmp edx, 122; ja 3f
    dec rcx
    jmp 2b
3:  mov rdx, r14
    sub rdx, rcx                            # word len
    lea rdi, [r13 + rcx]
    cmp rdx, 2; jne 4f
    cmp word ptr [rdi], 0x6669; je 5f       # "if"
4:  cmp rdx, 3; jne 6f
    cmp word ptr [rdi], 0x6F66; jne 6f      # "fo"
    cmp byte ptr [rdi + 2], 114; je 5f      # "for"
6:  cmp rdx, 5; jne 7f
    cmp dword ptr [rdi], 0x6C696877; jne 8f # "whil"
    cmp byte ptr [rdi + 4], 101; je 5f      # "while"
8:  cmp dword ptr [rdi], 0x63746163; jne 7f # "catc"
    cmp byte ptr [rdi + 4], 104; je 5f      # "catch"
7:  cmp rdx, 6; jne 1f
    cmp dword ptr [rdi], 0x74697773; jne 1f # "swit"
    cmp word ptr [rdi + 4], 0x6863; jne 1f  # "ch"
5:  mov qword ptr [rbp - 88], 1
1:  call .Lfmt_flush_sp
    pop rax
    call fmt_emit_byte
    mov qword ptr [rbp - 80], rax
    mov qword ptr [rbp - 88], 0
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_colon:
    mov eax, 58
    call fmt_emit_byte
    mov qword ptr [rbp - 80], 58
    mov qword ptr [rbp - 88], 1
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_tight2:
    call fmt_emit_byte
    mov eax, edx
    call fmt_emit_byte
    mov qword ptr [rbp - 80], rdx
    mov qword ptr [rbp - 88], 0
    add rbx, 2
    jmp .Lfmt_char_loop

.Lfmt_spaced2:
    mov ecx, 2
    jmp .Lfmt_spaced
.Lfmt_spaced1:
    mov ecx, 1
.Lfmt_spaced:
    cmp qword ptr [rbp - 80], 0
    je 1f
    mov eax, 32
    call fmt_emit_byte
1:  movzx eax, byte ptr [r8 + rbx]
    call fmt_emit_byte
    inc rbx
    dec ecx
    jnz 1b
    mov qword ptr [rbp - 80], rax
    mov qword ptr [rbp - 88], 1
    jmp .Lfmt_char_loop

# Helper: emit one space if pending_space != 0 and last_out allows it
.Lfmt_flush_sp:
    cmp qword ptr [rbp - 88], 0
    je 9f
    mov rcx, qword ptr [rbp - 80]
    test rcx, rcx; jz 9f
    cmp rcx, 40; je 9f                      # '('
    cmp rcx, 91; je 9f                      # '['
    cmp rcx, 46; je 9f                      # '.'
    cmp rcx, 64; je 9f                      # '@'
    mov eax, 32
    call fmt_emit_byte
9:  ret

.Lfmt_line_done:
    # A full buffer may end in partial indentation. Never trim it into success.
    cmp r14, r15
    jae .Lfmt_ovf
    # Strip any trailing spaces accidentally emitted on this line
.Lfmt_strip_sp:
    test r14, r14
    jz 1f
    cmp byte ptr [r13 + r14 - 1], 32
    jne 1f
    dec r14
    jmp .Lfmt_strip_sp
1:  mov eax, 10
    call fmt_emit_byte
    # Update indent = max(0, indent + line_lbraces - line_rbraces)
    mov rax, qword ptr [rbp - 24]
    add rax, qword ptr [rbp - 64]
    sub rax, qword ptr [rbp - 72]
    jns 2f
    xor eax, eax
2:  mov qword ptr [rbp - 24], rax

.Lfmt_next_line:
    mov rbx, qword ptr [rbp - 56]
    jmp .Lfmt_line_loop

.Lfmt_eof:
    # Trim trailing blank lines (leave single trailing '\n' if non-empty)
.Lfmt_trim_eof:
    cmp r14, 2
    jb .Lfmt_ret
    cmp byte ptr [r13 + r14 - 1], 10
    jne .Lfmt_ret
    cmp byte ptr [r13 + r14 - 2], 10
    jne .Lfmt_ret
    dec r14
    jmp .Lfmt_trim_eof

.Lfmt_ret:
    cmp r14, r15
    jae .Lfmt_ovf
    mov byte ptr [r13 + r14], 0
    mov rax, r14
    jmp .Lfmt_out
.Lfmt_ovf:
    mov rax, -1
.Lfmt_out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
