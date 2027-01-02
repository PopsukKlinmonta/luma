# ARM64 code that builds strings. It is written here as words with their assembly text,
# and the two routines at the end copy it into the program.
SEC_RODATA
    .p2align 2
.La64_number_code:
    # x0=value, x1=prefix, x2=plen:
    #   0           : no prefix, no suffix
    #   > 0 (b62=0) : known plen, no suffix
    #   -1          : unknown plen (calls STR_LEN), no suffix
    #   plen|(1<<62): known plen + suffix (x3=suffix, x4=slen >= 0)
    #   -2          : unknown plen (calls STR_LEN) + suffix (x3=suffix, x4=slen >= 0)
    # -> x0=new string
    # i64_to_str:
    .long 0xD37FFC0D    # lsr x13, x0, #63   (1 for a minus sign)
    .long 0xF100001F    # cmp x0, #0
    .long 0xDA805400    # cneg x0, x0, mi
    # number:
    .long 0xAA1E03F1    # mov x17, x30
    .long 0xAA0103EC    # mov x12, x1
    .long 0xAA0203EF    # mov x15, x2
    .long 0xD2800010    # mov x16, #0        (slen = 0 by default)
    .long 0xB6F801A2    # tbz x2, #63, chk_sfx
    .long 0xD280000B    # mov x11, #0
    .long 0xB100085F    # cmn x2, #2         (x2 == -2 -> unknown plen + suffix)
    .long 0x54000061    # b.ne do_strlen
    .long 0xAA0303E7    # mov x7, x3         (save suffix ptr)
    .long 0xAA0403EB    # mov x11, x4        (save slen across STR_LEN)
    # do_strlen:
    .long 0xAA0003EE    # mov x14, x0
    .long 0xAA0103E0    # mov x0, x1
    .long 0x94000000    # bl STR_LEN         (+60)
    .long 0xAA0003EF    # mov x15, x0
    .long 0xAA0E03E0    # mov x0, x14
    .long 0xAA0B03F0    # mov x16, x11
    .long 0x14000005    # b 1f
    # chk_sfx:
    .long 0xB6F00082    # tbz x2, #62, 1f    (fast path: existing callers)
    .long 0xAA0303E7    # mov x7, x3         (suffix ptr)
    .long 0xAA0403F0    # mov x16, x4        (suffix len)
    .long 0x9240F44F    # and x15, x2, #0x3fffffffffffffff
    .long 0x529C2009    # 1: mov w9, #0xe100
    .long 0x72A0BEA9    # movk w9, #0x5f5, lsl #16   (10^8)
    .long 0xD280000B    # mov x11, #0
    .long 0xEB09001F    # cmp x0, x9
    .long 0x540005E2    # b.hs 7f
    .long 0x9400006F    # bl digits
    .long 0xB2480064    # orr x4, x3, #1 << 56   (zero still has one digit)
    .long 0xDAC00084    # rbit x4, x4
    .long 0xDAC01084    # clz x4, x4
    .long 0x927D0884    # and x4, x4, #0x38
    .long 0xB204C463    # orr x3, x3, #0x3030303030303030
    .long 0x9AC42463    # lsr x3, x3, x4   (the digits, then zero bytes)
    .long 0x8B0D01E0    # add x0, x15, x13
    .long 0x8B100000    # add x0, x0, x16
    .long 0x91002400    # add x0, x0, #9
    .long 0xAA0F03E1    # 2: mov x1, x15
    .long 0x94000000    # bl STR_ALLOC       (+160)
    .long 0xB400024F    # cbz x15, 5f
    .long 0xF10021FF    # cmp x15, #8
    .long 0x540000E2    # b.hs 3f
    .long 0x92402D89    # and x9, x12, #0xfff
    .long 0xF13FE13F    # cmp x9, #0xff8
    .long 0x540002C8    # b.hi 8f
    .long 0xF9400189    # ldr x9, [x12]   (the number overwrites what is too much)
    .long 0xF9000009    # str x9, [x0]
    .long 0x1400000A    # b 5f
    .long 0xD10021E8    # 3: sub x8, x15, #8
    .long 0xD280000A    # mov x10, #0
    .long 0xF86A6989    # 4: ldr x9, [x12, x10]
    .long 0xF82A6809    # str x9, [x0, x10]
    .long 0x9100214A    # add x10, x10, #8
    .long 0xEB08015F    # cmp x10, x8
    .long 0x54FFFF83    # b.lo 4b
    .long 0xF8686989    # ldr x9, [x12, x8]
    .long 0xF8286809    # str x9, [x0, x8]
    .long 0x8B0F0005    # 5: add x5, x0, x15
    .long 0xB400006D    # cbz x13, 6f
    .long 0x528005A6    # mov w6, #'-'
    .long 0x380014A6    # strb w6, [x5], #1
    .long 0xB50005EB    # 6: cbnz x11, 9f
    .long 0xF90000A3    # str x3, [x5]
    .long 0xB5000670    # cbnz x16, copy_sfx8
    .long 0x390020BF    # strb wzr, [x5, #8]
    .long 0xD65F0220    # ret x17
    .long 0xD10005E8    # 8: sub x8, x15, #1   (near the end of a page: one byte at a time)
    .long 0x38686989    # ldrb w9, [x12, x8]
    .long 0x38286809    # strb w9, [x0, x8]
    .long 0xD10005EF    # sub x15, x15, #1
    .long 0xB5FFFF8F    # cbnz x15, 8b
    .long 0x8B0101EF    # add x15, x15, x1
    .long 0x17FFFFF1    # b 5b
    # 9 to 20 digits: 24 digits with zeros in front go to the stack
    .long 0xD10083FF    # 7: sub sp, sp, #32
    .long 0x9AC9080A    # udiv x10, x0, x9
    .long 0x9B098140    # msub x0, x10, x9, x0
    .long 0x9400003E    # bl digits
    .long 0xB204C463    # orr x3, x3, #0x3030303030303030
    .long 0xF9000BE3    # str x3, [sp, #16]
    .long 0x9AC9094B    # udiv x11, x10, x9
    .long 0x9B09A960    # msub x0, x11, x9, x10
    .long 0x94000039    # bl digits
    .long 0xAA0303EE    # mov x14, x3
    .long 0xAA0B03E0    # mov x0, x11
    .long 0x94000036    # bl digits
    .long 0xDAC00064    # rbit x4, x3
    .long 0xDAC01084    # clz x4, x4
    .long 0xDAC001C5    # rbit x5, x14
    .long 0xDAC010A5    # clz x5, x5
    .long 0x910100A5    # add x5, x5, #64
    .long 0xF100007F    # cmp x3, #0
    .long 0x9A851084    # csel x4, x4, x5, ne
    .long 0xD343FC84    # lsr x4, x4, #3   (zeros in front)
    .long 0xB204C463    # orr x3, x3, #0x3030303030303030
    .long 0xB204C5CE    # orr x14, x14, #0x3030303030303030
    .long 0xA9003BE3    # stp x3, x14, [sp]
    .long 0xD280030B    # mov x11, #24
    .long 0xCB04016B    # sub x11, x11, x4   (digits: 9 to 20)
    .long 0x8B2463E5    # add x5, sp, x4
    .long 0x8B0B00A6    # add x6, x5, x11
    .long 0xA94010A3    # ldp x3, x4, [x5]
    .long 0xF85F80CE    # ldur x14, [x6, #-8]
    .long 0x910083FF    # add sp, sp, #32
    .long 0x8B0D01E0    # add x0, x15, x13
    .long 0x8B0B0000    # add x0, x0, x11
    .long 0x8B100000    # add x0, x0, x16
    .long 0x91002000    # add x0, x0, #8
    .long 0x17FFFFBA    # b 2b
    .long 0xA90010A3    # 9: stp x3, x4, [x5]
    .long 0x8B0B00A5    # add x5, x5, x11
    .long 0xF81F80AE    # stur x14, [x5, #-8]
    .long 0xB50000D0    # cbnz x16, copy_sfx
    .long 0x390000BF    # strb wzr, [x5]
    .long 0xD65F0220    # ret x17
    # copy_sfx8: advance x5 by ndigits = 8 - (x4 >> 3)
    .long 0xD2800109    # mov x9, #8
    .long 0xCB440D29    # sub x9, x9, x4, lsr #3
    .long 0x8B0900A5    # add x5, x5, x9
    # copy_sfx: copy x16 bytes from x7 to x5, append NUL, ret x17
    .long 0xF100221F    # cmp x16, #8
    .long 0x54000183    # b.lo sfx_small
    .long 0xD1002208    # sub x8, x16, #8
    .long 0xD280000A    # mov x10, #0
    .long 0xF86A68E9    # sfx_loop8: ldr x9, [x7, x10]
    .long 0xF82A68A9    # str x9, [x5, x10]
    .long 0x9100214A    # add x10, x10, #8
    .long 0xEB08015F    # cmp x10, x8
    .long 0x54FFFF83    # b.lo sfx_loop8
    .long 0xF86868E9    # ldr x9, [x7, x8]
    .long 0xF82868A9    # str x9, [x5, x8]
    .long 0x383068BF    # strb wzr, [x5, x16]
    .long 0xD65F0220    # ret x17
    .long 0xD280000A    # sfx_small: mov x10, #0
    .long 0x386A68E9    # sfx_loop1: ldrb w9, [x7, x10]
    .long 0x382A68A9    # strb w9, [x5, x10]
    .long 0x9100054A    # add x10, x10, #1
    .long 0xEB10015F    # cmp x10, x16
    .long 0x54FFFF83    # b.lo sfx_loop1
    .long 0x383068BF    # strb wzr, [x5, x16]
    .long 0xD65F0220    # ret x17
    # digits:
    .long 0x5282EB26    # mov w6, #0x1759
    .long 0x72BA36E6    # movk w6, #0xd1b7, lsl #16
    .long 0x9B067C03    # mul x3, x0, x6
    .long 0xD36DFC63    # lsr x3, x3, #45   (/ 10000)
    .long 0x5284E205    # mov w5, #10000
    .long 0x1B058064    # msub w4, w3, w5, w0
    .long 0xAA048063    # orr x3, x3, x4, lsl #32
    .long 0x52828F66    # mov w6, #5243
    .long 0x9B067C64    # mul x4, x3, x6
    .long 0xD353FC84    # lsr x4, x4, #19   (/ 100 in both halves)
    .long 0x92001884    # and x4, x4, #0x0000007f0000007f
    .long 0x52800C85    # mov w5, #100
    .long 0x9B058C83    # msub x3, x4, x5, x3
    .long 0xAA034083    # orr x3, x4, x3, lsl #16
    .long 0x52800CE6    # mov w6, #103
    .long 0x9B067C64    # mul x4, x3, x6
    .long 0xD34AFC84    # lsr x4, x4, #10   (/ 10 in all quarters)
    .long 0x92008C84    # and x4, x4, #0x000f000f000f000f
    .long 0x52800145    # mov w5, #10
    .long 0x9B058C83    # msub x3, x4, x5, x3
    .long 0xAA032083    # orr x3, x4, x3, lsl #8
    .long 0xD65F03C0    # ret
.La64_number_code_end:
.La64_concat_code:
    # str_concat:
    .long 0xAA1E03F1    # mov x17, x30
    .long 0xAA0003EB    # mov x11, x0
    .long 0xAA0103EC    # mov x12, x1
    .long 0x94000000    # bl STR_LEN
    .long 0xAA0003ED    # mov x13, x0
    .long 0xAA0C03E0    # mov x0, x12
    .long 0x94000000    # bl STR_LEN
    .long 0xAA0003EE    # mov x14, x0
    .long 0x8B0001A0    # add x0, x13, x0
    .long 0x91000400    # add x0, x0, #1
    .long 0x94000000    # bl STR_ALLOC
    .long 0xAA0B03E1    # mov x1, x11
    .long 0xAA0D03E2    # mov x2, x13
    .long 0xAA0003E3    # mov x3, x0
    .long 0x94000005    # bl copy
    .long 0xAA0C03E1    # mov x1, x12
    .long 0x910005C2    # add x2, x14, #1   (with the zero byte)
    .long 0x8B0D0003    # add x3, x0, x13
    .long 0xAA1103FE    # mov x30, x17
    # x1=from, x2=bytes, x3=to. Neither reads nor writes outside of them.
    # copy:
    .long 0xF100405F    # cmp x2, #16
    .long 0x54000283    # b.lo 3f
    .long 0x8B020024    # add x4, x1, x2
    .long 0x8B020065    # add x5, x3, x2
    .long 0xA97F2889    # ldp x9, x10, [x4, #-16]
    .long 0xF1010042    # subs x2, x2, #64
    .long 0x540000E3    # b.lo 2f
    .long 0xACC10420    # 1: ldp q0, q1, [x1], #32
    .long 0xACC10C22    # ldp q2, q3, [x1], #32
    .long 0xAC810460    # stp q0, q1, [x3], #32
    .long 0xAC810C62    # stp q2, q3, [x3], #32
    .long 0xF1010042    # subs x2, x2, #64
    .long 0x54FFFF62    # b.hs 1b
    .long 0xB100C042    # 2: adds x2, x2, #48
    .long 0x540000A4    # b.mi 5f
    .long 0xA8C12026    # 4: ldp x6, x8, [x1], #16
    .long 0xA8812066    # stp x6, x8, [x3], #16
    .long 0xF1004042    # subs x2, x2, #16
    .long 0x54FFFFA5    # b.pl 4b
    .long 0xA93F28A9    # 5: stp x9, x10, [x5, #-16]
    .long 0xD65F03C0    # ret
    .long 0x36180102    # 3: tbz x2, #3, 6f
    .long 0xF9400029    # ldr x9, [x1]
    .long 0x8B020024    # add x4, x1, x2
    .long 0xF85F808A    # ldur x10, [x4, #-8]
    .long 0xF9000069    # str x9, [x3]
    .long 0x8B020065    # add x5, x3, x2
    .long 0xF81F80AA    # stur x10, [x5, #-8]
    .long 0xD65F03C0    # ret
    .long 0x36100102    # 6: tbz x2, #2, 7f
    .long 0xB9400029    # ldr w9, [x1]
    .long 0x8B020024    # add x4, x1, x2
    .long 0xB85FC08A    # ldur w10, [x4, #-4]
    .long 0xB9000069    # str w9, [x3]
    .long 0x8B020065    # add x5, x3, x2
    .long 0xB81FC0AA    # stur w10, [x5, #-4]
    .long 0xD65F03C0    # ret
    .long 0xB4000122    # 7: cbz x2, 8f
    .long 0x39400029    # ldrb w9, [x1]
    .long 0xD341FC44    # lsr x4, x2, #1
    .long 0x3864682A    # ldrb w10, [x1, x4]
    .long 0xD1000445    # sub x5, x2, #1
    .long 0x38656826    # ldrb w6, [x1, x5]
    .long 0x39000069    # strb w9, [x3]
    .long 0x3824686A    # strb w10, [x3, x4]
    .long 0x38256866    # strb w6, [x3, x5]
    .long 0xD65F03C0    # 8: ret
.La64_concat_code_end:
SEC_TEXT

# a64_emit_number_helpers(): HELPER_I64_TO_STR and HELPER_U64_TO_STR(x0=value, x1=text in front, x2=its length, 0 for none, negative if not known) -> x0=new string
.global a64_emit_number_helpers
a64_emit_number_helpers:
    push rbx
    mov rbx, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_I64_TO_STR * 8], rbx
    lea rax, [rbx + 648]   # the two words after the table
    mov qword ptr [rip + g_helper_offs + HELPER_U64_TO_STR * 8], rax
    lea rdi, [rip + .La64_number_code]
    mov esi, .La64_number_code_end - .La64_number_code
    call emit_bytes
    lea edi, [rbx + 60];  mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN;   call patch_add_plain
    lea edi, [rbx + 160]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    WORD_PAIR 0xD280000D, 0x17FFFF60  # mov x13, #0 ; b number
    pop rbx
    ret

# a64_emit_concat_helper(): HELPER_STR_CONCAT(x0, x1) -> x0=new string
.global a64_emit_concat_helper
a64_emit_concat_helper:
    push rbx
    mov rbx, qword ptr [rip + g_code_len]
    mov qword ptr [rip + g_helper_offs + HELPER_STR_CONCAT * 8], rbx
    lea rdi, [rip + .La64_concat_code]
    mov esi, .La64_concat_code_end - .La64_concat_code
    call emit_bytes
    lea edi, [rbx + 12]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; call patch_add_plain
    lea edi, [rbx + 24]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_LEN; call patch_add_plain
    lea edi, [rbx + 40]; mov esi, PATCH_HELPER; mov edx, HELPER_STR_ALLOC; call patch_add_plain
    pop rbx
    ret
