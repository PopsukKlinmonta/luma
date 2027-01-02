# compiler/project/fmt.s - Pure-ASM Comment-Preserving Luma Source Formatter
# Formats Luma source text with 4-space brace indentation, clean operator/punctuation
# spacing, blank-line collapsing, and verbatim comment/string preservation.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_TEXT

.if (HOST_FREEBSD == 0) && (HOST_WIN64 == 0)
.macro rf_call name
    call sys_\name
.endm

.global fmt_replace_source
fmt_replace_source:
.include "compiler/project/replace_source.inc"
.endif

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
    sub rsp, 704                            # locals + 32 interp counts + 256-byte open_stack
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
    mov qword ptr [rbp - 24], 0             # cur_indent (4 spaces per level)
    mov qword ptr [rbp - 32], 0             # in_block_comment
    mov qword ptr [rbp - 40], 0             # prev_blank
    mov qword ptr [rbp - 48], 0             # wrote_any
    mov qword ptr [rbp - 64], 0             # use_crlf (1 iff pure CRLF input, #579)
    mov qword ptr [rbp - 96], 0             # open_stack_len (0..255)
    mov qword ptr [rbp - 104], 0            # line_start_indent (eff_indent of current line)
    mov qword ptr [rbp - 112], 0            # open_delim_cnt (count of '(' / '[' on stack)
    mov qword ptr [rbp - 120], 0            # prev_ends_op
    mov qword ptr [rbp - 128], 0            # case_mask (bit b = active case at indent level b)
    mov qword ptr [rbp - 136], 0            # line_is_case
    # Preserve CRLF line endings when every newline in the source is CRLF (#579).
    # Mixed CRLF/LF inputs and LF-only inputs normalize to LF.
    xor ecx, ecx                            # scan index
    xor edx, edx                            # saw_crlf
.Lfmt_eol_detect:
    cmp rcx, rsi
    jae .Lfmt_eol_detect_done
    cmp byte ptr [rdi + rcx], 10            # '\n'
    jne 1f
    test rcx, rcx
    jz .Lfmt_eol_lf
    cmp byte ptr [rdi + rcx - 1], 13        # '\r'
    jne .Lfmt_eol_lf
    mov edx, 1
1:  inc rcx
    jmp .Lfmt_eol_detect
.Lfmt_eol_detect_done:
    mov qword ptr [rbp - 64], rdx
.Lfmt_eol_lf:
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
    mov qword ptr [rbp - 136], 0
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
    call .Lfmt_emit_eol
    mov qword ptr [rbp - 40], 1
    jmp .Lfmt_next_line

.Lfmt_tl_done:
    mov qword ptr [rbp - 40], 0
    mov qword ptr [rbp - 48], 1
    mov qword ptr [rbp - 136], 0            # line_is_case = 0

    # Peek leading '}', ')', ']' against open_stack to compute leading dedent
    xor ecx, ecx                            # lead_dedent
    xor r9d, r9d                            # lead_closers_cnt
    mov r10, qword ptr [rbp - 96]           # simulated stack len
    mov rdx, rbx
.Lfmt_lead_rb:
    cmp rdx, r12
    jae .Lfmt_lead_done
    movzx eax, byte ptr [r8 + rdx]
    cmp eax, 125; je 1f                     # '}'
    cmp eax, 41;  je 1f                     # ')'
    cmp eax, 93;  jne .Lfmt_lead_done       # ']'
1:  inc r9
    test r10, r10
    jz 2f
    dec r10
    movzx eax, byte ptr [rbp + r10 - 688]   # bit 0 = delta (0 or 1), bit 1 = is_delim
    and eax, 1
    add rcx, rax
2:  inc rdx
    jmp .Lfmt_lead_rb
.Lfmt_lead_done:
    # eff_indent = max(0, cur_indent - lead_dedent)
    mov rax, qword ptr [rbp - 24]
    sub rax, rcx
    jns 1f
    xor eax, eax
1:  mov r10, rax                            # r10 = eff_indent
    mov qword ptr [rbp - 104], r10          # line_start_indent

    # Clear case_mask bits strictly above eff_indent
    cmp r10, 63
    jae 2f
    push rcx
    mov rcx, r10
    inc rcx
    mov rdx, 1
    shl rdx, cl
    dec rdx
    and qword ptr [rbp - 128], rdx
    pop rcx
2:
    # Check if trimmed line starts with "case " / "case\t" or "default:" / "default :"
    mov rdx, r12
    sub rdx, rbx                            # line_rem
    cmp rdx, 5
    jb .Lfmt_chk_lead_cont
    cmp dword ptr [r8 + rbx], 0x65736163    # "case"
    jne 3f
    movzx eax, byte ptr [r8 + rbx + 4]
    cmp eax, 32
    je .Lfmt_is_case_lbl
    cmp eax, 9
    je .Lfmt_is_case_lbl
3:  cmp rdx, 8
    jb .Lfmt_chk_lead_cont
    cmp dword ptr [r8 + rbx], 0x61666564    # "defa"
    jne .Lfmt_chk_lead_cont
    cmp word ptr [r8 + rbx + 4], 0x6C75     # "ul"
    jne .Lfmt_chk_lead_cont
    cmp byte ptr [r8 + rbx + 6], 116        # 't'
    jne .Lfmt_chk_lead_cont
    lea r11, [rbx + 7]
4:  cmp r11, r12
    jae .Lfmt_chk_lead_cont
    movzx eax, byte ptr [r8 + r11]
    cmp eax, 32
    je 5f
    cmp eax, 9
    jne 6f
5:  inc r11
    jmp 4b
6:  cmp eax, 58                             # ':'
    jne .Lfmt_chk_lead_cont
.Lfmt_is_case_lbl:
    mov qword ptr [rbp - 136], 1            # line_is_case = 1
    cmp r10, 64
    jae .Lfmt_chk_lead_cont
    push rcx
    mov rcx, r10
    mov rdx, 1
    shl rdx, cl
    not rdx
    and qword ptr [rbp - 128], rdx          # clear active case at eff_indent
    pop rcx

.Lfmt_chk_lead_cont:
    # Check if trimmed line starts with '.' (not '..') or a binary continuation operator
    xor r11d, r11d                          # lead_cont = 0
    movzx eax, byte ptr [r8 + rbx]
    lea rdx, [rbx + 1]
    cmp eax, 46                             # '.'
    jne 20f
    cmp rdx, r12
    jae 29f
    cmp byte ptr [r8 + rdx], 46             # '..' is range, not method chain
    je 29f
    mov r11d, 1
    jmp 29f
20: cmp eax, 43                             # '+' (not '++')
    jne 21f
    cmp rdx, r12
    jae 28f
    cmp byte ptr [r8 + rdx], 43
    je 29f
    jmp 28f
21: cmp eax, 45                             # '-' followed by whitespace
    jne 22f
    cmp rdx, r12
    jae 29f
    movzx edx, byte ptr [r8 + rdx]
    cmp edx, 32
    je 28f
    cmp edx, 9
    je 28f
    jmp 29f
22: cmp eax, 47                             # '/' (not '//' or '/*')
    jne 23f
    cmp rdx, r12
    jae 28f
    movzx edx, byte ptr [r8 + rdx]
    cmp edx, 47
    je 29f
    cmp edx, 42
    je 29f
    jmp 28f
23: cmp eax, 42; je 28f                     # '*'
    cmp eax, 37; je 28f                     # '%'
    cmp eax, 94; je 28f                     # '^'
    cmp eax, 38; je 28f                     # '&' / '&&'
    cmp eax, 124; je 28f                    # '|' / '||' / '|>'
    cmp rdx, r12
    jae 29f
    movzx edx, byte ptr [r8 + rdx]
    cmp eax, 63; jne 24f; cmp edx, 63; je 28f # '??'
24: cmp eax, 61; jne 25f; cmp edx, 61; je 28f # '=='
25: cmp eax, 33; jne 26f; cmp edx, 61; je 28f # '!='
26: cmp eax, 60; jne 27f; cmp edx, 61; je 28f # '<='
27: cmp eax, 62; jne 29f; cmp edx, 61; je 28f # '>='
    jmp 29f
28: mov r11d, 1
29:
    # Count set bits in case_mask -> case_extra in rdx
    mov rax, qword ptr [rbp - 128]
    xor edx, edx
31: test rax, rax
    jz 32f
    test eax, 1
    jz 33f
    inc rdx
33: shr rax, 1
    jmp 31b
32:
    # total_indent = eff_indent + case_extra
    mov rax, r10
    add rax, rdx
    # Continuation indent: +1 if leading '.'/op, or (open_delim_cnt==0 && prev_ends_op && !lead_closers && !line_is_case)
    test r11d, r11d
    jnz 34f
    cmp qword ptr [rbp - 112], 0
    jne 35f
    cmp qword ptr [rbp - 120], 0
    je 35f
    test r9, r9
    jnz 35f
    cmp qword ptr [rbp - 136], 0
    jne 35f
34: inc rax
35: shl rax, 2                              # line_indent * 4 spaces
    mov rcx, rax
.Lfmt_emit_ind:
    test rcx, rcx
    jz .Lfmt_body_init
    mov eax, 32
    call fmt_emit_byte
    dec rcx
    jmp .Lfmt_emit_ind

.Lfmt_body_init:
    mov qword ptr [rbp - 80], 0             # last_out (char)
    mov qword ptr [rbp - 88], 0             # pending_space (0/1)
    mov qword ptr [rbp - 144], 0            # line_ends_op
    mov qword ptr [rbp - 152], 0            # line_has_code
    mov qword ptr [rbp - 160], 0            # line_last_code_ch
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
    SWITCH_SMALL eax
    CASE eax, 123, .Lfmt_lbrace  # '{'
    CASE eax, 125, .Lfmt_rbrace  # '}'
    CASE eax, 44, .Lfmt_comma  # ','
    CASE eax, 59, .Lfmt_semi  # ';'
    CASE eax, 41, .Lfmt_nospace_before  # ')'
    CASE eax, 93, .Lfmt_nospace_before  # ']'
    CASE eax, 46, .Lfmt_dot  # '.' (handle '..=' and '..')
    CASE eax, 40, .Lfmt_open_delim  # '('
    CASE eax, 91, .Lfmt_open_delim  # '['
    CASE eax, 58, .Lfmt_colon  # ':'
    SWITCH_END

    # Match <<= and >>= before their trailing <= or >= can be split off.
    lea rcx, [rbx + 1]
    cmp rcx, r12
    jae .Lfmt_chk_eq1
    movzx edx, byte ptr [r8 + rcx]
    cmp eax, edx
    jne .Lfmt_op2
    cmp eax, '<'; je .Lfmt_lshift
    cmp eax, '>'; jne .Lfmt_op2
.Lfmt_rshift:
    inc rcx
    cmp rcx, r12
    jae .Lfmt_ord
    cmp byte ptr [r8 + rcx], '='
    jne .Lfmt_ord
    mov ecx, 3
    jmp .Lfmt_spaced
.Lfmt_lshift:
    inc rcx
    cmp rcx, r12
    jae .Lfmt_spaced2
    cmp byte ptr [r8 + rcx], '='
    jne .Lfmt_spaced2
    mov ecx, 3
    jmp .Lfmt_spaced
.Lfmt_op2:
    cmp eax, 43; jne 30f; cmp edx, 43; je .Lfmt_tight2 # '++'
30: cmp eax, 45; jne 301f; cmp edx, 45; je .Lfmt_tight2 # '--'
301: cmp eax, 45; jne 31f; cmp edx, 62; je .Lfmt_spaced2 # '->'
31: cmp edx, 61                             # '?='
    jne 32f
    SWITCH_SMALL eax
    CASE eax, 61, .Lfmt_spaced2  # '=='
    CASE eax, 33, .Lfmt_spaced2  # '!='
    CASE eax, 60, .Lfmt_spaced2  # '<='
    CASE eax, 62, .Lfmt_spaced2  # '>='
    CASE eax, 43, .Lfmt_spaced2  # '+='
    CASE eax, 45, .Lfmt_spaced2  # '-='
    CASE eax, 42, .Lfmt_spaced2  # '*='
    CASE eax, 47, .Lfmt_spaced2  # '/='
    CASE eax, 37, .Lfmt_spaced2  # '%='
    SWITCH_END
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
    cmp eax, 42; je .Lfmt_spaced1           # '*'
    cmp eax, 47; je .Lfmt_spaced1           # '/'
    cmp eax, 37; je .Lfmt_spaced1           # '%'
    cmp eax, 94; je .Lfmt_spaced1           # '^'
    cmp eax, 124; je .Lfmt_spaced1          # '|'
    cmp eax, 43; je .Lfmt_chk_bin_op        # binary '+' (preserve 1e+16)
    cmp eax, 45; je .Lfmt_chk_bin_op        # binary '-' (preserve unary - and 1e-16)
    cmp eax, 38; je .Lfmt_chk_bin_op        # binary '&' (preserve unary &)
    jmp .Lfmt_ord
.Lfmt_chk_bin_op:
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
    cmp rcx, 122; ja .Lfmt_ord
    jmp .Lfmt_chk_kw_unary
.Lfmt_chk_sci:
    cmp eax, 38                             # '&' is never scientific notation
    je .Lfmt_chk_kw_unary
    cmp qword ptr [rbp - 88], 0             # whitespace before +/- -> binary (e.g. 0x1e -1)
    jne .Lfmt_chk_kw_unary
    cmp r14, 2
    jb .Lfmt_chk_kw_unary
    movzx r9d, byte ptr [r13 + r14 - 2]
    cmp r9d, 48; jb .Lfmt_chk_kw_unary
    cmp r9d, 57; jbe .Lfmt_ord              # digit + 'e' + '+'/'-' -> scientific float
.Lfmt_chk_kw_unary:
    # Treat '+', '-', '&' as unary after keywords that take an expression
    mov rcx, r14
1:  test rcx, rcx
    jz 2f
    movzx edx, byte ptr [r13 + rcx - 1]
    cmp edx, 97; jb 11f
    cmp edx, 122; jbe 12f
11: cmp edx, 65; jb 13f
    cmp edx, 90; jbe 12f
13: cmp edx, 48; jb 14f
    cmp edx, 57; jbe 12f
14: cmp edx, 95; jne 2f
12: dec rcx
    jmp 1b
2:  test rcx, rcx
    jz 3f
    cmp byte ptr [r13 + rcx - 1], 46        # field access like obj.case -> binary
    je .Lfmt_spaced1
3:  mov rdx, r14
    sub rdx, rcx                            # word len
    lea rdi, [r13 + rcx]
    cmp rdx, 2; jne 4f
    cmp word ptr [rdi], 0x6E69; je .Lfmt_ord # "in"
    cmp word ptr [rdi], 0x666F; je .Lfmt_ord # "of"
    jmp .Lfmt_spaced1
4:  cmp rdx, 4; jne 5f
    cmp dword ptr [rdi], 0x65736163; je .Lfmt_ord # "case"
    cmp dword ptr [rdi], 0x65736C65; je .Lfmt_ord # "else"
    jmp .Lfmt_spaced1
5:  cmp rdx, 5; jne 6f
    cmp dword ptr [rdi], 0x69617761; jne 51f # "awai"
    cmp byte ptr [rdi + 4], 116; je .Lfmt_ord # "await"
51: cmp dword ptr [rdi], 0x6F726874; jne 52f # "thro"
    cmp byte ptr [rdi + 4], 119; je .Lfmt_ord # "throw"
52: cmp dword ptr [rdi], 0x6C656979; jne .Lfmt_spaced1 # "yiel"
    cmp byte ptr [rdi + 4], 100; je .Lfmt_ord # "yield"
    jmp .Lfmt_spaced1
6:  cmp rdx, 6; jne .Lfmt_spaced1
    cmp dword ptr [rdi], 0x75746572; jne .Lfmt_spaced1 # "retu"
    cmp word ptr [rdi + 4], 0x6E72; je .Lfmt_ord # "return"
    jmp .Lfmt_spaced1

.Lfmt_ord:
    # Ordinary character
    call .Lfmt_flush_sp
    mov r8, qword ptr [rbp - 8]
    movzx eax, byte ptr [r8 + rbx]
    call fmt_emit_byte
    mov qword ptr [rbp - 80], rax
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 160], rax
    # Track single-char binary operators that pass through .Lfmt_ord
    mov qword ptr [rbp - 144], 0
    cmp eax, 45; je 1f                      # '-'
    cmp eax, 42; je 1f                      # '*'
    cmp eax, 47; je 1f                      # '/'
    cmp eax, 37; je 1f                      # '%'
    cmp eax, 38; je 1f                      # '&'
    cmp eax, 124; je 1f                     # '|'
    cmp eax, 94; je 1f                      # '^'
    cmp eax, 60; jne 2f                     # '<'
1:  mov qword ptr [rbp - 144], 1
2:  inc rbx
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
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 0
    mov qword ptr [rbp - 160], r10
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
    je 20f
    cmp al, 10                              # newline in double-quoted string -> incomplete
    je .Lfmt_incomplete
    jmp .Lfmt_quote_scan
20: cmp al, '$'
    jne .Lfmt_quote_scan
    cmp rdx, r9
    jae .Lfmt_incomplete
    cmp byte ptr [r8 + rdx], '{'
    jne .Lfmt_quote_scan
    cmp ecx, 32                             # cover both lexers (ASM 16, Luma 32)
    jae .Lfmt_incomplete
    mov qword ptr [rbp + rcx*8 - 432], 1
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
    inc qword ptr [rbp + rcx*8 - 440]
    jmp .Lfmt_quote_scan
3:  cmp al, '}'
    jne 4f
    dec qword ptr [rbp + rcx*8 - 440]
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
    # Push '{' (is_delim=0) onto open_stack; add +1 iff cur_indent <= line_start_indent
    xor ecx, ecx
    mov rax, qword ptr [rbp - 24]
    cmp rax, qword ptr [rbp - 104]
    jg 90f
    inc rax
    mov qword ptr [rbp - 24], rax
    mov ecx, 1
90: mov rdx, qword ptr [rbp - 96]
    cmp rdx, 255
    jae 91f
    mov byte ptr [rbp + rdx - 688], cl
    inc rdx
    mov qword ptr [rbp - 96], rdx
91: mov rcx, qword ptr [rbp - 80]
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
    mov qword ptr [rbp - 88], 1
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 0
    mov qword ptr [rbp - 160], 123
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_rbrace:
    # Pop top of open_stack
    mov rdx, qword ptr [rbp - 96]
    test rdx, rdx
    jz 92f
    dec rdx
    mov qword ptr [rbp - 96], rdx
    movzx eax, byte ptr [rbp + rdx - 688]
    test eax, 2
    jz 91f
    cmp qword ptr [rbp - 112], 0
    je 91f
    dec qword ptr [rbp - 112]
91: and eax, 1
    sub qword ptr [rbp - 24], rax
    jns 92f
    mov qword ptr [rbp - 24], 0
92: mov rcx, qword ptr [rbp - 80]
    test rcx, rcx
    jz 1f
    cmp rcx, 123; je 1f                     # '{}'
    cmp rcx, 125; jne 93f                   # preserve '}}' unless space was pending
    cmp qword ptr [rbp - 88], 0
    je 1f
93: mov eax, 32
    call fmt_emit_byte
1:  mov eax, 125
    call fmt_emit_byte
    mov qword ptr [rbp - 80], 125
    mov qword ptr [rbp - 88], 1
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 0
    mov qword ptr [rbp - 160], 125
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_comma:
    mov eax, 44
    call fmt_emit_byte
    mov qword ptr [rbp - 80], 44
    mov qword ptr [rbp - 88], 1
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 0
    mov qword ptr [rbp - 160], 44
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_semi:
    mov eax, 59
    call fmt_emit_byte
    mov qword ptr [rbp - 80], 59
    mov qword ptr [rbp - 88], 1
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 0
    mov qword ptr [rbp - 160], 59
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_nospace_before:
    push rax
    mov rdx, qword ptr [rbp - 96]
    test rdx, rdx
    jz 92f
    dec rdx
    mov qword ptr [rbp - 96], rdx
    movzx eax, byte ptr [rbp + rdx - 688]
    test eax, 2
    jz 91f
    cmp qword ptr [rbp - 112], 0
    je 91f
    dec qword ptr [rbp - 112]
91: and eax, 1
    sub qword ptr [rbp - 24], rax
    jns 92f
    mov qword ptr [rbp - 24], 0
92: pop rax
    call fmt_emit_byte
    mov qword ptr [rbp - 80], rax
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 0
    mov qword ptr [rbp - 160], rax
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_dot:
    mov eax, 46
    call fmt_emit_byte
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 1            # single trailing '.' continues
    mov qword ptr [rbp - 160], 46
    inc rbx
    cmp rbx, r12
    jae 1f
    cmp byte ptr [r8 + rbx], 46             # '..'
    jne 1f
    mov qword ptr [rbp - 144], 0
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
    # Push '(' or '[' (is_delim=2) onto open_stack; add +1 iff cur_indent <= line_start_indent
    mov ecx, 2
    mov rax, qword ptr [rbp - 24]
    cmp rax, qword ptr [rbp - 104]
    jg 90f
    inc rax
    mov qword ptr [rbp - 24], rax
    or ecx, 1
90: mov rdx, qword ptr [rbp - 96]
    cmp rdx, 255
    jae 91f
    mov byte ptr [rbp + rdx - 688], cl
    inc rdx
    mov qword ptr [rbp - 96], rdx
    inc qword ptr [rbp - 112]               # open_delim_cnt++
91: mov rax, qword ptr [rsp]
    cmp eax, 40                             # '(' -> ensure space after if/for/while/switch/catch
    jne 1f
    cmp qword ptr [rbp - 88], 0
    jne 1f
    # Check if the identifier immediately preceding '(' in [r13..r13+r14) is a control keyword
    mov rcx, r14
2:  test rcx, rcx
    jz 3f
    movzx edx, byte ptr [r13 + rcx - 1]
    cmp edx, 95; je 20f                     # '_'
    cmp edx, 97; jb 21f
    cmp edx, 122; jbe 20f                   # 'a'..'z'
    jmp 3f
21: cmp edx, 65; jb 22f
    cmp edx, 90; jbe 20f                    # 'A'..'Z'
    jmp 3f
22: cmp edx, 48; jb 3f
    cmp edx, 57; ja 3f                      # '0'..'9'
20: dec rcx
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
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 0
    mov qword ptr [rbp - 160], rax
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_colon:
    mov eax, 58
    call fmt_emit_byte
    mov qword ptr [rbp - 80], 58
    mov qword ptr [rbp - 88], 1
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 0
    mov qword ptr [rbp - 160], 58
    inc rbx
    jmp .Lfmt_char_loop

.Lfmt_tight2:
    call fmt_emit_byte
    mov eax, edx
    call fmt_emit_byte
    mov qword ptr [rbp - 80], rdx
    mov qword ptr [rbp - 88], 0
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 0
    mov qword ptr [rbp - 160], rdx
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
    mov qword ptr [rbp - 152], 1
    mov qword ptr [rbp - 144], 1
    mov qword ptr [rbp - 160], rax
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

# Helper: emit line ending (CRLF when input is pure CRLF, else LF, #579)
.Lfmt_emit_eol:
    cmp qword ptr [rbp - 64], 0
    je 1f
    mov eax, 13
    call fmt_emit_byte
1:  mov eax, 10
    jmp fmt_emit_byte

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
1:  call .Lfmt_emit_eol
    # Clear case_mask bits strictly above new cur_indent
    mov rax, qword ptr [rbp - 24]
    cmp rax, 63
    jae 4f
    mov rcx, rax
    inc rcx
    mov rdx, 1
    shl rdx, cl
    dec rdx
    and qword ptr [rbp - 128], rdx
4:  # If this was a case/default line ending with ':', activate case indent at new cur_indent
    cmp qword ptr [rbp - 136], 0
    je 5f
    cmp qword ptr [rbp - 160], 58           # ':'
    jne 5f
    cmp rax, 64
    jae 5f
    mov rcx, rax
    mov rdx, 1
    shl rdx, cl
    or qword ptr [rbp - 128], rdx
5:  # Update prev_ends_op if line had non-comment code
    cmp qword ptr [rbp - 152], 0
    je 6f
    mov rax, qword ptr [rbp - 144]
    mov qword ptr [rbp - 120], rax
6:

.Lfmt_next_line:
    mov rbx, qword ptr [rbp - 56]
    jmp .Lfmt_line_loop

.Lfmt_eof:
    cmp r14, r15
    jae .Lfmt_ovf
    # Trim trailing blank lines (leave single trailing EOL if non-empty)
    cmp qword ptr [rbp - 64], 0
    jne .Lfmt_trim_eof_crlf
.Lfmt_trim_eof:
    cmp r14, 2
    jb .Lfmt_ret
    cmp byte ptr [r13 + r14 - 1], 10
    jne .Lfmt_ret
    cmp byte ptr [r13 + r14 - 2], 10
    jne .Lfmt_ret
    dec r14
    jmp .Lfmt_trim_eof
.Lfmt_trim_eof_crlf:
    cmp r14, 4
    jb .Lfmt_ret
    cmp byte ptr [r13 + r14 - 1], 10
    jne .Lfmt_ret
    cmp byte ptr [r13 + r14 - 2], 13
    jne .Lfmt_ret
    cmp byte ptr [r13 + r14 - 3], 10
    jne .Lfmt_ret
    cmp byte ptr [r13 + r14 - 4], 13
    jne .Lfmt_ret
    sub r14, 2
    jmp .Lfmt_trim_eof_crlf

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
