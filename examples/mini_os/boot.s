.intel_syntax noprefix
.section .boot, "ax"
.code16
.global _start
_start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7c00
    sti
    push dx
    mov ax, 3                              # VGA 80x25 text mode
    int 0x10
    pop dx                                 # BIOS boot drive
    mov si, offset disk_packet
    mov ah, 0x42                           # read sectors 1..16
    int 0x13
    jc disk_error

    # Ask the BIOS for up to 128 address ranges. Keep count zero until
    # the whole list is available. A short or truncated list is unusable.
    xor ax, ax
    mov es, ax
    mov ds, ax
    xor ebx, ebx                           # continuation token
    xor ebp, ebp                           # accepted descriptors
    mov dword ptr [0x5008], ebp
    mov dword ptr [0x500c], ebp
    mov di, 0x5100
next_range:
    mov dword ptr [di + 20], 1             # default for a 20-byte reply
    mov eax, 0xe820
    mov edx, 0x534d4150                    # SMAP
    mov ecx, 24
    int 0x15
    jc last_range                          # some BIOSes set CF after the last entry
    cmp eax, 0x534d4150
    jne no_map
    cmp ecx, 20
    je range_ok
    cmp ecx, 24
    jne no_map
range_ok:
    inc bp
    test ebx, ebx
    jz last_range
    add di, 24
    cmp bp, 128
    jb next_range
    jmp no_map
last_range:
    mov word ptr [0x5008], bp
no_map:
    cli
    cld

    # Use three page tables below the boot sector. Identity map 0..2 MiB.
    xor ax, ax
    mov es, ax
    mov ds, ax
    mov di, 0x1000
    mov cx, 0x1800
    rep stosw
    mov word ptr [0x1000], 0x2003
    mov word ptr [0x2000], 0x3003
    mov word ptr [0x3000], 0x0083
    lgdt [descriptor]
    mov eax, cr4
    or eax, 1 << 5                         # PAE
    mov cr4, eax
    mov eax, 0x1000
    mov cr3, eax
    mov ecx, 0xc0000080
    rdmsr
    or eax, 1 << 8                         # EFER.LME
    wrmsr
    mov eax, cr0
    or eax, 0x80000001                     # paging + protected mode
    mov cr0, eax
    jmp 0x08:long_mode

disk_error:
    mov ax, 0x0e45                         # BIOS teletype 'E'
    xor bx, bx
    int 0x10
    cli
1:  hlt
    jmp 1b

.balign 8
disk_packet:
    .byte 16, 0
    .word 16, 0x7e00, 0
    .quad 1
gdt:
    .quad 0
    .quad 0x00af9a000000ffff
    .quad 0x00cf92000000ffff
descriptor:
    .word descriptor - gdt - 1
    .long gdt

.org 510
.word 0xaa55

# The BIOS disk read places this section above the boot signature.
.section .text, "ax"
.code64
long_mode:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x70000
    mov edi, offset bss_start
    mov ecx, offset bss_end
    sub ecx, edi
    xor eax, eax
    rep stosb

    # The loaded image ends below 64 KiB, so each interrupt gate needs
    # only the low offset word. Default unexpected interrupts to a halt.
    mov edi, 0x4000
    mov ecx, 256
    movabs rax, 0x00008e0000080000
    mov ax, offset fatal
1:  mov [rdi], rax
    mov qword ptr [rdi+8], 0
    add edi, 16
    loop 1b
    mov edi, 0x4000
    mov ecx, 32
    mov ax, offset exceptions
1:  mov [rdi], ax
    add ax, 16
    add edi, 16
    loop 1b
    mov word ptr [0x4000 + 32 * 16], offset timer
    lidt [idt]
    mov qword ptr [0x5000], 0
.ifdef TEST_EMPTY
    mov qword ptr [0x5008], 0
.endif
.ifdef TEST_RESERVED
    # A reserved 4 KiB frame overrides an otherwise usable interval.
    mov qword ptr [0x5008], 2
    mov qword ptr [0x5100], 0
    mov qword ptr [0x5108], 0x9f000
    mov dword ptr [0x5110], 1
    mov dword ptr [0x5114], 1
    mov qword ptr [0x5118], 0x48000
    mov qword ptr [0x5120], 4096
    mov dword ptr [0x5128], 2
    mov dword ptr [0x512c], 1
    mov qword ptr [0x48000], 0x1234        # check that Luma leaves it alone
.endif
.ifdef TEST_RESERVED_FIRST
    # A reserved 4 KiB frame listed before the usable interval still overrides it.
    mov qword ptr [0x5008], 2
    mov qword ptr [0x5100], 0x48000
    mov qword ptr [0x5108], 4096
    mov dword ptr [0x5110], 2
    mov dword ptr [0x5114], 1
    mov qword ptr [0x5118], 0
    mov qword ptr [0x5120], 0x9f000
    mov dword ptr [0x5128], 1
    mov dword ptr [0x512c], 1
    mov qword ptr [0x48000], 0x1234        # check that Luma leaves it alone
.endif
.ifdef TEST_ATTR_BIT3
    # An overlapping range with ACPI extended attribute bit 3 set is rejected.
    mov qword ptr [0x5008], 1
    mov qword ptr [0x5100], 0
    mov qword ptr [0x5108], 0x9f000
    mov dword ptr [0x5110], 1
    mov dword ptr [0x5114], 9
    mov qword ptr [0x48000], 0x1234        # check that Luma leaves it alone
.endif
.ifdef TEST_DISABLED
    # A disabled usable range (attribute bit 0 clear) cannot cover the pool.
    mov qword ptr [0x5008], 1
    mov qword ptr [0x5100], 0
    mov qword ptr [0x5108], 0x9f000
    mov dword ptr [0x5110], 1
    mov dword ptr [0x5114], 0
    mov qword ptr [0x48000], 0x1234        # check that Luma leaves it alone
.endif
.ifdef TEST_PARTIAL
    # A usable range that ends inside the page pool does not cover all 16 frames.
    mov qword ptr [0x5008], 1
    mov qword ptr [0x5100], 0
    mov qword ptr [0x5108], 0x48000
    mov dword ptr [0x5110], 1
    mov dword ptr [0x5114], 1
    mov qword ptr [0x48000], 0x1234        # check that Luma leaves it alone
.endif
    call main
    cmp qword ptr [0x5000], 0
    je fatal
.ifdef TEST_UD
    ud2
.endif
.ifdef TEST_GP
    mov ax, 0x18                           # past the end of the GDT
    mov es, ax
.endif
.ifdef TEST_PF
    mov rax, qword ptr [0x200000]          # first byte outside the identity mapping
.endif
    sti
idle:
    hlt
    jmp idle

timer:
    # The CPU aligns RSP and pushes five words. Save the nine volatile
    # integer registers to align the stack for the SysV call. IRQ0 only
    # interrupts the idle loop, which has no floating-point state.
    cld
    push rax
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    call onTick
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    iretq

# Give the first 32 gates fixed-stride stubs. Normalize the stack to
# [error, RIP, CS, RFLAGS, RSP, SS] before calling the diagnostic.
.balign 16
exceptions:
.irp vector,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    .balign 16
    .if !(\vector == 8 || (\vector >= 10 && \vector <= 14) || \vector == 17 || \vector == 21 || \vector == 29 || \vector == 30)
        push 0
    .endif
    mov edi, \vector
    jmp fault
.endr

fault:
    cld
    mov rsi, [rsp]
    mov rdx, [rsp + 8]
    mov rcx, cr2
    call onFault
    jmp stopped

fatal:
    cli
    mov dx, 0x3f8
    mov al, '!'
    out dx, al
stopped:
    hlt
    jmp stopped

idt:
    .word 4095
    .quad 0x4000

.section .note.GNU-stack, "", @progbits
