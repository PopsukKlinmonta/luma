# compiler/backend/x86_64/libc_ext/dns.s
# getaddrinfo and freeaddrinfo: numeric addresses, /etc/hosts, then DNS over
# UDP with TCP for truncated replies. struct addrinfo follows glibc.
#
# One mapping holds all working state, so stack use stays small. rbp points at
# it in every routine below.
.equ EAI_BADFLAGS,   -1
.equ EAI_NONAME,     -2
.equ EAI_AGAIN,      -3
.equ EAI_FAIL,       -4
.equ EAI_NODATA,     -5
.equ EAI_FAMILY,     -6
.equ EAI_SOCKTYPE,   -7
.equ EAI_SERVICE,    -8
.equ EAI_ADDRFAMILY, -9
.equ EAI_MEMORY,     -10
.equ EAI_SYSTEM,     -11

.equ W_HOST,     0              # caller's pointers
.equ W_SERVICE,  8
.equ W_RESULT,   16
.equ W_FLAGS,    24
.equ W_FAMILY,   28
.equ W_TYPE,     32
.equ W_PROTO,    36
.equ W_PORT,     40             # network byte order
.equ W_NAMED,    44             # service given by name
.equ W_NADDR,    48
.equ W_NKIND,    52
.equ W_NSERV,    80
.equ W_NDOTS,    84
.equ W_TIMEOUT,  88             # seconds
.equ W_TRIES,    92
.equ W_NSEARCH,  96
.equ W_SEEN,     100            # 1 name exists without data, 2 no answer
.equ W_HEAD,     104
.equ W_TAIL,     112
.equ W_CANON,    120            # canonical name or 0
.equ W_SEARCH,   128            # 6 pointers into the resolver file
.equ W_CONF,     176            # its mapping and size
.equ W_CONFSZ,   184
.equ W_QLEN,     192            # per query: length
.equ W_QSTATE,   200            # 0 waiting, 1 answered, 2 no data, 3 no name
.equ W_QWAIT,    208            # waiting for the current server
.equ W_QN,       216
.equ W_SERVERS,  224            # 3 x (length, sockaddr_in6 in 28 bytes)
.equ W_SCOPE,    320
.equ W_DEADLINE, 328
.equ W_KINDS,    336            # up to 4 x (socktype, protocol), before W_NAME
.equ W_NAME,     384            # name being queried
.equ W_EXPECT,   640
.equ W_TMP,      896
.equ W_CANBUF,   1152
.equ W_Q0,       1408           # queries, 2-byte TCP length in front
.equ W_Q1,       1728
.equ W_ADDRS,    2048           # 64 x (family, scope, 16 bytes, key, unused)
.equ ADDR_MAX,   64
.equ W_RX,       4096
.equ RX_MAX,     65535
.equ W_SIZE,     73728

# lc_aton(rdi = text) -> eax = 1 and edx = address in network order. Accepts
# the inet_aton forms: one to four parts, decimal, octal or hexadecimal.
LCFN aton
    push rbx
    xor r8d, r8d                # address so far
    xor r9d, r9d                # parts
1:  movzx eax, byte ptr [rdi]
    lea ecx, [rax - '0']
    cmp ecx, 10
    jae 9f
    mov r10d, 10
    test ecx, ecx
    jnz 2f
    mov r10d, 8
    movzx eax, byte ptr [rdi + 1]
    or eax, 32
    cmp eax, 'x'
    jne 2f
    mov r10d, 16
    add rdi, 2
    xor r11d, r11d
    mov ebx, 1                  # needs a digit
    jmp 3f
2:  xor r11d, r11d
    xor ebx, ebx
3:  movzx eax, byte ptr [rdi]
    lea ecx, [rax - '0']
    cmp ecx, 10
    jb 4f
    cmp r10d, 16
    jne 5f
    or eax, 32
    lea ecx, [rax - 'a' + 10]
    cmp ecx, 10
    jb 5f
    cmp ecx, 16
    jae 5f
4:  cmp ecx, r10d
    jae 9f
    xor ebx, ebx
    imul r11, r10
    add r11, rcx
    mov eax, r11d
    cmp rax, r11
    jne 9f
    inc rdi
    jmp 3b
5:  test ebx, ebx
    jnz 9f
    movzx eax, byte ptr [rdi]
    inc r9d
    cmp eax, '.'
    jne 6f
    cmp r9d, 4
    je 9f
    cmp r11, 255
    ja 9f
    shl r8d, 8
    or r8d, r11d
    inc rdi
    jmp 1b
6:  test eax, eax
    jnz 9f
    # The last part fills the remaining bytes.
    mov ecx, 5
    sub ecx, r9d
    shl ecx, 3                  # its width in bits
    mov rax, r11
    shr rax, cl
    test rax, rax
    jnz 9f
    mov rax, r8
    shl rax, cl
    or rax, r11
    bswap eax
    mov edx, eax
    mov eax, 1
    pop rbx
    ret
9:  xor eax, eax
    pop rbx
    ret

# lc_pton6(rdi = text, rsi = 16 bytes, rdx = &u32 scope) -> eax = 1 or 0.
# Accepts "%index" and "%interface" suffixes.
LCFN pton6
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 64
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov dword ptr [rdx], 0
    pxor xmm0, xmm0
    movups xmmword ptr [rsi], xmm0
    xor ebx, ebx                # bytes written
    mov r15, -1                 # position of "::"
    cmp byte ptr [r12], ':'
    jne 1f
    inc r12
    cmp byte ptr [r12], ':'
    jne 90f
1:  # Start of a group
    movzx eax, byte ptr [r12]
    cmp eax, ':'
    jne 2f
    cmp r15, -1
    jne 90f
    mov r15, rbx
    inc r12
    movzx eax, byte ptr [r12]
    test eax, eax
    jz 7f
    cmp eax, '%'
    je 7f
2:  mov r8, r12                 # in case this is an embedded IPv4 address
    xor r9d, r9d
    xor r10d, r10d
3:  movzx eax, byte ptr [r12]
    lea ecx, [rax - '0']
    cmp ecx, 10
    jb 4f
    mov ecx, eax
    or ecx, 32
    sub ecx, 'a' - 10
    cmp ecx, 10
    jb 5f
    cmp ecx, 16
    jae 5f
4:  shl r9d, 4
    or r9d, ecx
    inc r10d
    cmp r10d, 4
    ja 90f
    inc r12
    jmp 3b
5:  test r10d, r10d
    jz 90f
    cmp eax, '.'
    je 6f
    cmp ebx, 16
    jae 90f
    mov ecx, r9d
    xchg cl, ch
    mov word ptr [r13 + rbx], cx
    add ebx, 2
    test eax, eax
    jz 7f
    cmp eax, '%'
    je 7f
    cmp eax, ':'
    jne 90f
    inc r12
    cmp byte ptr [r12], 0
    je 90f
    cmp byte ptr [r12], '%'
    je 90f
    jmp 1b
6:  # Embedded IPv4: strict dotted decimal at the end
    cmp ebx, 12
    ja 90f
    mov r12, r8
    mov r8d, 4
61: xor r9d, r9d
    xor r10d, r10d
62: movzx eax, byte ptr [r12]
    lea ecx, [rax - '0']
    cmp ecx, 10
    jae 63f
    cmp r10d, 1                 # no leading zeros
    jne 64f
    test r9d, r9d
    jz 90f
64: imul r9d, r9d, 10
    add r9d, ecx
    cmp r9d, 255
    ja 90f
    inc r10d
    inc r12
    jmp 62b
63: test r10d, r10d
    jz 90f
    mov byte ptr [r13 + rbx], r9b
    inc ebx
    dec r8d
    jz 65f
    cmp eax, '.'
    jne 90f
    inc r12
    jmp 61b
65: test eax, eax
    jz 7f
    cmp eax, '%'
    jne 90f
7:  # Expand "::"
    cmp r15, -1
    jne 71f
    cmp ebx, 16
    jne 90f
    jmp 8f
71: cmp ebx, 16
    je 90f
    mov ecx, 15
72: cmp rbx, r15
    jbe 73f
    dec ebx
    mov al, byte ptr [r13 + rbx]
    mov byte ptr [r13 + rbx], 0
    mov byte ptr [r13 + rcx], al
    dec ecx
    jmp 72b
73:
8:  cmp byte ptr [r12], '%'
    jne 89f
    inc r12
    cmp byte ptr [r12], 0
    je 90f
    xor eax, eax
    mov rdi, r12
81: movzx ecx, byte ptr [rdi]
    test ecx, ecx
    jz 88f
    sub ecx, '0'
    cmp ecx, 10
    jae 82f
    imul rax, rax, 10
    add rax, rcx
    mov ecx, eax
    cmp rcx, rax
    jne 90f
    inc rdi
    jmp 81b
82: # Interface name -> index
    pxor xmm0, xmm0
    movups xmmword ptr [rsp], xmm0
    movups xmmword ptr [rsp + 16], xmm0
    movups xmmword ptr [rsp + 32], xmm0
    xor ecx, ecx
83: movzx eax, byte ptr [r12 + rcx]
    mov byte ptr [rsp + rcx], al
    test eax, eax
    jz 84f
    inc ecx
    cmp ecx, 16
    jb 83b
    jmp 90f
84: mov edi, 10
    mov esi, 0x80002            # SOCK_DGRAM | SOCK_CLOEXEC
    xor edx, edx
    mov eax, 41
    syscall
    test eax, eax
    js 90f
    mov ebx, eax
    mov edi, eax
    mov esi, 0x8933             # SIOCGIFINDEX
    mov rdx, rsp
    mov eax, 16
    syscall
    mov r12, rax
    mov edi, ebx
    mov eax, 3
    syscall
    test r12, r12
    jnz 90f
    mov eax, dword ptr [rsp + 16]
88: mov dword ptr [r14], eax
89: mov eax, 1
    jmp 91f
90: xor eax, eax
91: add rsp, 64
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# lc_addaddr(edi = family, rsi = address, edx = scope): append unless full or
# already present. Clobbers rax, rcx, rsi, rdi, r8.
LCFN addaddr
    mov eax, dword ptr [rbp + W_NADDR]
    cmp eax, ADDR_MAX
    jae 9f
    lea rcx, [rax + rax * 2]
    lea r8, [rbp + rcx * 8 + W_ADDRS]
    pxor xmm0, xmm0
    movd xmm0, dword ptr [rsi]
    cmp edi, 2
    je 1f
    movups xmm0, xmmword ptr [rsi]
1:  lea rcx, [rbp + W_ADDRS]
2:  cmp rcx, r8
    je 4f
    cmp dword ptr [rcx], edi
    jne 3f
    cmp dword ptr [rcx + 4], edx
    jne 3f
    movups xmm1, xmmword ptr [rcx + 8]
    pcmpeqb xmm1, xmm0
    pmovmskb esi, xmm1
    cmp esi, 0xFFFF
    je 9f
3:  add rcx, 24
    jmp 2b
4:  mov dword ptr [r8], edi
    mov dword ptr [r8 + 4], edx
    movups xmmword ptr [r8 + 8], xmm0
    inc dword ptr [rbp + W_NADDR]
9:  ret

# lc_token(rdi = position, stops at newline, '#', ';' or NUL)
# -> rax = token or 0, rdx = its length, rdi = position after it
LCFN token
1:  movzx ecx, byte ptr [rdi]
    cmp ecx, ' '
    je 2f
    cmp ecx, 9
    je 2f
    cmp ecx, 13
    jne 3f
2:  inc rdi
    jmp 1b
3:  mov rax, rdi
4:  movzx ecx, byte ptr [rdi]
    cmp ecx, ' '
    jbe 5f
    cmp ecx, '#'
    je 5f
    cmp ecx, ';'
    je 5f
    inc rdi
    jmp 4b
5:  mov rdx, rdi
    sub rdx, rax
    jnz 6f
    xor eax, eax
6:  ret

# lc_nextline(rdi) -> rdi = start of the next line, ZF set at the end
LCFN nextline
1:  movzx ecx, byte ptr [rdi]
    test ecx, ecx
    jz 2f
    inc rdi
    cmp ecx, 10
    jne 1b
    cmp byte ptr [rdi], 0
2:  ret

# lc_decimal(rdi = text, rsi = length) -> rax = value or -1 (also above 2^31)
LCFN decimal
    xor eax, eax
    test rsi, rsi
    jz 9f
1:  movzx ecx, byte ptr [rdi]
    sub ecx, '0'
    cmp ecx, 10
    jae 9f
    lea rax, [rax + rax * 4]
    lea rax, [rcx + rax * 2]
    bt rax, 31
    jc 9f
    inc rdi
    dec rsi
    jnz 1b
    ret
9:  or rax, -1
    ret

# Service name or number -> eax = 0 or an EAI code. Sets W_PORT and W_KINDS.
LCFN service
    push rbx; push r12; push r13; push r14
    mov rbx, qword ptr [rbp + W_SERVICE]
    mov r14d, 7                 # bit 0 TCP, bit 1 UDP, bit 2 SCTP
    test rbx, rbx
    jz 10f
    cmp dword ptr [rbp + W_TYPE], 3         # raw sockets have no services
    je 91f
    mov rdi, rbx
    call lc_strlen
    mov r12, rax
    mov rdi, rbx
    mov rsi, rax
    call lc_decimal
    test rax, rax
    js 1f
    cmp eax, 65535
    ja 91f
    xchg al, ah
    mov dword ptr [rbp + W_PORT], eax
    jmp 10f
1:  test dword ptr [rbp + W_FLAGS], 0x400   # AI_NUMERICSERV
    jnz 92f
    test r12, r12
    jz 91f
    mov dword ptr [rbp + W_NAMED], 1
    lea rdi, [rip + 99f]
    call lc_readfile
    mov r9, r8
    lea rdi, [rip + 98f]        # minimal systems have no services file
    xor r13d, r13d
    test rax, rax
    jz 2f
    mov rdi, rax
    mov r13, rax
2:  xor r14d, r14d
    push r9; push r9
3:  call lc_token               # name
    test rax, rax
    jz 7f
    mov r8, rax
    mov r9, rdx
    call lc_token               # port/protocol
    test rax, rax
    jz 7f
    mov r10, rax
    mov r11, rdx
4:  cmp r9, r12                 # the name or one of its aliases
    jne 5f
    xor ecx, ecx
41: cmp rcx, r12
    je 6f
    mov al, byte ptr [r8 + rcx]
    cmp al, byte ptr [rbx + rcx]
    jne 5f
    inc rcx
    jmp 41b
5:  call lc_token
    test rax, rax
    jz 7f
    mov r8, rax
    mov r9, rdx
    jmp 4b
6:  cmp r11, 5
    jb 7f
    mov eax, dword ptr [r10 + r11 - 4]
    mov edx, 1
    cmp eax, 0x7063742F         # "/tcp"
    je 61f
    mov edx, 2
    cmp eax, 0x7064752F         # "/udp"
    je 61f
    cmp r11, 6
    jb 7f
    cmp eax, 0x70746373         # "sctp"
    jne 7f
    cmp byte ptr [r10 + r11 - 5], '/'
    jne 7f
    dec r11                     # skip the extra protocol character
    mov edx, 4
61: push rdi; push rdx
    mov rdi, r10
    lea rsi, [r11 - 4]
    call lc_decimal
    pop rdx; pop rdi
    cmp rax, 65535
    ja 7f
    xchg al, ah
    test r14d, r14d
    jz 62f
    cmp eax, dword ptr [rbp + W_PORT]
    jne 7f
62: mov dword ptr [rbp + W_PORT], eax
    or r14d, edx
7:  call lc_nextline
    jnz 3b
    pop rsi; pop rsi
    test r13, r13
    jz 8f
    mov rdi, r13
    mov eax, 11
    syscall
8:  test r14d, r14d
    jz 91f
10: # Combinations of socket type and protocol that the hints allow
    lea rsi, [rip + 97f]
    lea rdi, [rbp + W_KINDS]
    xor r8d, r8d
11: mov eax, dword ptr [rsi]
    mov edx, dword ptr [rsi + 4]
    mov ecx, dword ptr [rbp + W_TYPE]
    test ecx, ecx
    jz 12f
    cmp ecx, eax
    jne 15f
12: mov ecx, dword ptr [rbp + W_PROTO]
    cmp eax, 3
    je 13f
    cmp edx, 132                 # IPPROTO_SCTP
    je 122f
    test ecx, ecx
    jz 121f
    cmp ecx, edx
    jne 15f
121: lea ecx, [rax - 1]
    bt r14d, ecx
    jnc 15f
    jmp 14f
122: test r14d, 4
    jz 15f
    test ecx, ecx
    jz 123f
    cmp ecx, edx
    jne 15f
    # With only a protocol hint libc selects the first matching type.
    cmp dword ptr [rbp + W_TYPE], 0
    jne 14f
    cmp eax, 1
    jne 15f
    jmp 14f
123: cmp eax, 5
    jne 124f
    cmp dword ptr [rbp + W_TYPE], 5
    je 14f
124: # Unspecified hints include both SCTP types only for a named service.
    cmp dword ptr [rbp + W_TYPE], 0
    jne 15f
    cmp dword ptr [rbp + W_NAMED], 0
    je 15f
    jmp 14f
13: cmp dword ptr [rbp + W_NAMED], 0
    jne 15f
    cmp dword ptr [rbp + W_TYPE], 0
    jne 131f
    cmp ecx, 6
    je 15f
    cmp ecx, 17
    je 15f
    cmp ecx, 132
    je 15f
131: mov edx, ecx                # raw sockets take any protocol
14: mov dword ptr [rdi], eax
    mov dword ptr [rdi + 4], edx
    add rdi, 8
    inc r8d
15: add rsi, 8
    cmp dword ptr [rsi], 0
    jne 11b
    mov dword ptr [rbp + W_NKIND], r8d
    xor eax, eax
    test r8d, r8d
    jnz 93f
    mov ecx, dword ptr [rbp + W_TYPE]
    cmp ecx, 5
    jne 151f
    mov ecx, dword ptr [rbp + W_PROTO]
    test ecx, ecx
    jz 91f
    cmp ecx, 132
    je 91f
    jmp 16f
151: cmp ecx, 3
    ja 16f
    test ecx, ecx
    jz 91f
    cmp dword ptr [rbp + W_NAMED], 0
    jne 91f
16: mov eax, EAI_SOCKTYPE
    jmp 93f
91: mov eax, EAI_SERVICE
    jmp 93f
92: mov eax, EAI_NONAME
93: pop r14; pop r13; pop r12; pop rbx
    ret
    .p2align 2
97: .long 1, 6, 2, 17, 3, 0, 1, 132, 5, 132, 0
98: .ascii "domain 53/tcp\ndomain 53/udp\nhttp 80/tcp\nhttps 443/tcp\nhttps 443/udp\n"
    .asciz "ssh 22/tcp\nsmtp 25/tcp\nntp 123/udp\n"
99: .asciz "/etc/services"

# Look the host up in /etc/hosts. Adds addresses of the requested families.
LCFN hosts
    push rbx; push r12; push r13; push r14; push r15
    lea rdi, [rip + 99f]
    call lc_readfile
    test rax, rax
    jz 9f
    mov rbx, rax
    mov r15, r8
    mov rdi, qword ptr [rbp + W_HOST]
    call lc_strlen
    mov r12, rax
    mov rdi, rbx
1:  call lc_token
    test rax, rax
    jz 7f
    cmp rdx, 63
    ja 7f
    mov r13, rax                # address
    mov r14, rdx
    xor r9d, r9d                # first name
2:  call lc_token
    test rax, rax
    jz 7f
    test r9, r9
    jnz 3f
    mov r9, rax
    mov r10, rdx
3:  cmp rdx, r12
    jne 2b
    push rdi; push r9; push r10; push rdx
    mov rdi, rax
    mov rsi, qword ptr [rbp + W_HOST]
    call lc_strncasecmp
    pop rdx; pop r10; pop r9; pop rdi
    test eax, eax
    jnz 2b
    push rdi; push r9; push r10
    lea rdi, [rbp + W_TMP]
    mov rsi, r13
    mov rcx, r14
    rep movsb
    mov byte ptr [rdi], 0
    lea rdi, [rbp + W_TMP]
    call lc_aton
    test eax, eax
    jz 4f
    mov dword ptr [rbp + W_TMP], edx
    mov edi, 2
    jmp 5f
4:  lea rdi, [rbp + W_TMP]
    lea rsi, [rbp + W_TMP + 64]
    lea rdx, [rbp + W_SCOPE]
    call lc_pton6
    test eax, eax
    jz 6f
    movups xmm0, xmmword ptr [rbp + W_TMP + 64]
    movups xmmword ptr [rbp + W_TMP], xmm0
    mov edi, 10
5:  pop r10; pop r9
    push r9; push r10
    call lc_wanted
    jz 6f
    push r9; push r10
    mov edx, dword ptr [rbp + W_SCOPE]
    cmp edi, 2
    jne 51f
    xor edx, edx
51: lea rsi, [rbp + W_TMP]
    call lc_addaddr
    pop r10; pop r9
    cmp qword ptr [rbp + W_CANON], 0
    jne 6f
    cmp r10, 255
    ja 6f
    lea rdi, [rbp + W_CANBUF]
    mov qword ptr [rbp + W_CANON], rdi
    mov rsi, r9
    mov rcx, r10
    rep movsb
    mov byte ptr [rdi], 0
6:  pop r10; pop r9; pop rdi
7:  call lc_nextline
    jnz 1b
    mov rdi, rbx
    mov rsi, r15
    mov eax, 11
    syscall
9:  pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
99: .asciz "/etc/hosts"

# ZF clear when family edi can contribute to the result. Clobbers eax.
LCFN wanted
    mov eax, dword ptr [rbp + W_FAMILY]
    test eax, eax
    jz 1f
    cmp eax, edi
    je 1f
    cmp edi, 2
    jne 2f
    test dword ptr [rbp + W_FLAGS], 8       # AI_V4MAPPED with AF_INET6
    ret
1:  or eax, 1
    ret
2:  xor eax, eax
    ret

# Host name rules: labels of 1-63 letters, digits, '-' or '_', 253 in total.
# -> eax = length without a trailing dot, or -1. edx = dots in the name.
LCFN checkname
    xor eax, eax
    xor edx, edx
    xor r8d, r8d                # label length
1:  movzx ecx, byte ptr [rdi + rax]
    test ecx, ecx
    jz 4f
    cmp ecx, '.'
    je 3f
    mov r9d, ecx
    or r9d, 32
    sub r9d, 'a'
    cmp r9d, 26
    jb 2f
    lea r9d, [rcx - '0']
    cmp r9d, 10
    jb 2f
    cmp ecx, '-'
    je 2f
    cmp ecx, '_'
    jne 9f
2:  inc r8d
    cmp r8d, 63
    ja 9f
    inc eax
    cmp eax, 254
    jbe 1b
9:  or eax, -1
    ret
3:  test r8d, r8d
    jz 9b
    xor r8d, r8d
    inc edx
    inc eax
    jmp 1b
4:  test eax, eax
    jz 9b
    test r8d, r8d
    jnz 5f
    dec eax                     # one trailing dot
5:  cmp eax, 253
    ja 9b
    ret

# Read /etc/resolv.conf. Without a usable server, 127.0.0.1 is assumed.
LCFN resolvconf
    push rbx; push r12; push r13
    mov dword ptr [rbp + W_NDOTS], 1
    mov dword ptr [rbp + W_TIMEOUT], 5
    mov dword ptr [rbp + W_TRIES], 2
    lea rdi, [rip + 99f]
    call lc_readfile
    test rax, rax
    jz 80f
    mov qword ptr [rbp + W_CONF], rax
    mov qword ptr [rbp + W_CONFSZ], r8
    mov rbx, rax
1:  mov rdi, rbx
    call lc_token
    test rax, rax
    jz 70f
    mov rbx, rdi
    mov rcx, qword ptr [rax]    # the mapping has at least eight spare bytes
    cmp rdx, 10
    jne 20f
    mov r8, 0x76726573656D616E  # "nameserv"
    cmp rcx, r8
    jne 70f
    cmp word ptr [rax + 8], 0x7265
    jne 70f
    call lc_token
    test rax, rax
    jz 70f
    cmp rdx, 63
    ja 70f
    cmp dword ptr [rbp + W_NSERV], 3
    jae 70f
    mov rsi, rax
    mov rcx, rdx
    mov rbx, rdi
    lea rdi, [rbp + W_TMP]
    rep movsb
    mov byte ptr [rdi], 0
    mov ecx, dword ptr [rbp + W_NSERV]
    shl ecx, 5
    lea r12, [rbp + rcx + W_SERVERS]
    lea rdi, [rbp + W_TMP]
    call lc_aton
    test eax, eax
    jz 2f
    mov dword ptr [r12], 16
    mov dword ptr [r12 + 4], 0x35000002     # AF_INET, port 53
    mov dword ptr [r12 + 8], edx
    inc dword ptr [rbp + W_NSERV]
    jmp 70f
2:  lea rdi, [rbp + W_TMP]
    lea rsi, [r12 + 12]
    lea rdx, [rbp + W_SCOPE]
    call lc_pton6
    test eax, eax
    jz 70f
    mov eax, dword ptr [rbp + W_SCOPE]
    mov dword ptr [r12 + 28], eax
    mov dword ptr [r12], 28
    mov dword ptr [r12 + 4], 0x3500000A
    mov dword ptr [r12 + 8], 0
    inc dword ptr [rbp + W_NSERV]
    jmp 70f
20: cmp rdx, 6
    jne 30f
    mov r8d, 1
    shl rcx, 16
    mov r9, 0x6E69616D6F640000  # "domain"
    cmp rcx, r9
    je 21f
    mov r8d, 6
    mov r9, 0x6863726165730000  # "search"
    cmp rcx, r9
    jne 70f
21: mov r12d, r8d               # the last directive replaces earlier ones
    mov dword ptr [rbp + W_NSEARCH], 0
22: mov rdi, rbx
    call lc_token
    test rax, rax
    jz 70f
    mov rbx, rdi
    # Keep the terminator: cut the word only after stepping past it.
    cmp byte ptr [rdi], 10
    sete r13b
    cmp byte ptr [rdi], 0
    je 23f
    mov byte ptr [rdi], 0
    inc rbx
23: mov ecx, dword ptr [rbp + W_NSEARCH]
    mov qword ptr [rbp + rcx * 8 + W_SEARCH], rax
    inc ecx
    mov dword ptr [rbp + W_NSEARCH], ecx
    test r13b, r13b
    jnz 71f
    cmp ecx, r12d
    jb 22b
    jmp 70f
30: cmp rdx, 7
    jne 70f
    shl rcx, 8
    mov r9, 0x736E6F6974706F00  # "options"
    cmp rcx, r9
    jne 70f
31: mov rdi, rbx
    call lc_token
    test rax, rax
    jz 70f
    mov rbx, rdi
    mov r12, rax
    mov r13, rdx
    lea rdi, [rip + 96f]        # "ndots:"
    mov esi, 6
    mov ecx, W_NDOTS
    mov r8d, 15
    call 50f
    lea rdi, [rip + 97f]        # "timeout:"
    mov esi, 8
    mov ecx, W_TIMEOUT
    mov r8d, 30
    call 50f
    lea rdi, [rip + 98f]        # "attempts:"
    mov esi, 9
    mov ecx, W_TRIES
    mov r8d, 5
    call 50f
    jmp 31b
50: cmp r13, rsi
    jbe 59f
    xor edx, edx
51: mov al, byte ptr [rdi + rdx]
    cmp al, byte ptr [r12 + rdx]
    jne 59f
    inc edx
    cmp edx, esi
    jb 51b
    push rcx
    lea rdi, [r12 + rsi]
    mov rax, r13
    sub rax, rsi
    mov rsi, rax
    call lc_decimal
    pop rcx
    test rax, rax
    js 59f
    cmp eax, r8d
    cmova eax, r8d
    test eax, eax
    jnz 52f
    cmp ecx, W_NDOTS
    je 52f
    inc eax
52: mov dword ptr [rbp + rcx], eax
59: ret
70: mov rdi, rbx
    call lc_nextline
    mov rbx, rdi
    jnz 1b
    jmp 80f
71: cmp byte ptr [rbx], 0
    jne 1b
80: cmp dword ptr [rbp + W_NSERV], 0
    jne 81f
    mov dword ptr [rbp + W_NSERV], 1
    mov dword ptr [rbp + W_SERVERS], 16
    mov dword ptr [rbp + W_SERVERS + 4], 0x35000002
    mov dword ptr [rbp + W_SERVERS + 8], 0x0100007F
81: pop r13; pop r12; pop rbx
    ret
96: .ascii "ndots:"
97: .ascii "timeout:"
98: .ascii "attempts:"
99: .asciz "/etc/resolv.conf"

# lc_dnsname(rdi = 256-byte buffer, rsi = offset in the reply, rdx = reply
# length) -> rax = offset after the name, or -1. Pointers must go backwards, so
# malformed names cannot loop.
LCFN dnsname
    push rbx; push r12
    or r12, -1                  # offset after the first pointer
    xor ebx, ebx                # characters written
    mov r11, rsi                # pointers must stay below this
1:  cmp rsi, rdx
    jae 9f
    movzx eax, byte ptr [rbp + rsi + W_RX]
    inc rsi
    test eax, eax
    jz 7f
    cmp eax, 0xC0
    jae 5f
    cmp eax, 63
    ja 9f
    lea rcx, [rsi + rax]
    cmp rcx, rdx
    ja 9f
    test ebx, ebx
    jz 2f
    mov byte ptr [rdi + rbx], '.'
    inc ebx
2:  lea ecx, [rbx + rax]
    cmp ecx, 253
    ja 9f
3:  movzx ecx, byte ptr [rbp + rsi + W_RX]
    mov r8d, ecx
    or r8d, 32
    sub r8d, 'a'
    cmp r8d, 26
    jb 4f
    lea r8d, [rcx - '0']
    cmp r8d, 10
    jb 4f
    cmp ecx, '-'
    je 4f
    cmp ecx, '_'
    jne 9f
4:  mov byte ptr [rdi + rbx], cl
    inc ebx
    inc rsi
    dec eax
    jnz 3b
    jmp 1b
5:  cmp rsi, rdx
    jae 9f
    and eax, 63
    shl eax, 8
    movzx ecx, byte ptr [rbp + rsi + W_RX]
    or eax, ecx
    inc rsi
    cmp r12, -1
    cmove r12, rsi
    cmp rax, r11
    jae 9f
    mov r11, rax
    mov rsi, rax
    jmp 1b
7:  mov byte ptr [rdi + rbx], 0
    mov rax, rsi
    cmp r12, -1
    cmovne rax, r12
    pop r12; pop rbx
    ret
9:  or rax, -1
    pop r12; pop rbx
    ret

# lc_reply(ebx = query, r12 = length of the reply in W_RX)
# -> eax: 0 not ours, 1 done (W_QSTATE set), 2 server failure, 3 truncated
LCFN reply
    push r13; push r14; push r15
    cmp r12, 12
    jb 90f
    imul eax, ebx, W_Q1 - W_Q0
    lea r13, [rbp + rax + W_Q0 + 2]         # query
    mov r14d, dword ptr [rbp + rbx * 4 + W_QLEN]
    mov ax, word ptr [rbp + W_RX]
    cmp ax, word ptr [r13]
    jne 90f
    mov eax, dword ptr [rbp + W_RX + 2]     # flags, question count
    test al, 0xF8                           # response, standard query
    jns 90f
    test al, 0x78
    jnz 90f
    shr eax, 16
    cmp eax, 0x0100
    jne 90f
    cmp r12, r14
    jb 90f
    # The question must be the one asked, apart from case in the name.
    mov ecx, 12
1:  movzx eax, byte ptr [r13 + rcx]
    movzx edx, byte ptr [rbp + rcx + W_RX]
    cmp eax, edx
    je 2f
    xor edx, eax
    cmp edx, 32
    jne 90f
    or eax, 32
    sub eax, 'a'
    cmp eax, 26
    jae 90f
2:  inc ecx
    cmp ecx, r14d
    jb 1b
    movzx eax, byte ptr [rbp + W_RX + 3]
    and eax, 15
    jz 3f
    cmp eax, 3
    jne 92f
    mov dword ptr [rbp + rbx * 4 + W_QSTATE], 3
    jmp 91f
3:  test byte ptr [rbp + W_RX + 2], 2
    jnz 93f
    lea rsi, [rbp + W_NAME]
    lea rdi, [rbp + W_EXPECT]
    mov ecx, 32
    rep movsq
    # Follow aliases. Servers list them in order, but that is not guaranteed.
    mov r15d, 16                            # passes
4:  xor r13d, r13d                          # bit 0: address, bit 2: alias
    movzx ecx, word ptr [rbp + W_RX + 6]
    xchg cl, ch
    push rcx
    mov rsi, r14
5:  sub dword ptr [rsp], 1
    jc 20f
    lea rdi, [rbp + W_TMP]
    mov rdx, r12
    call lc_dnsname
    mov r8d, 1                              # a readable owner
    test rax, rax
    jns 7f
    # Other owners may hold characters no host name has: skip them.
    xor r8d, r8d
6:  cmp rsi, r12
    jae 19f
    movzx eax, byte ptr [rbp + rsi + W_RX]
    test eax, eax
    jz 61f
    cmp eax, 0xC0
    jae 62f
    lea rsi, [rsi + rax + 1]
    jmp 6b
62: inc rsi
61: lea rax, [rsi + 1]
7:  lea rcx, [rax + 10]
    cmp rcx, r12
    ja 19f
    movzx edx, word ptr [rbp + rax + W_RX + 8]
    xchg dl, dh                             # data length
    lea rsi, [rcx + rdx]
    cmp rsi, r12
    ja 19f
    test r8d, r8d
    jz 5b
    mov eax, dword ptr [rbp + rax + W_RX]   # type, class
    push rsi; push rcx; push rax; push rdx
    lea rdi, [rbp + W_TMP]
    lea rsi, [rbp + W_EXPECT]
    call lc_strcasecmp
    mov r8d, eax
    pop rdx; pop rax; pop rcx; pop rsi
    test r8d, r8d
    jnz 5b
    cmp eax, 0x01000500                     # CNAME
    jne 8f
    test r13d, 1
    jnz 5b
    push rsi; push rsi
    lea rdi, [rbp + W_TMP]
    mov rsi, rcx
    mov rdx, r12
    call lc_dnsname
    test rax, rax
    js 71f
    lea rsi, [rbp + W_TMP]
    lea rdi, [rbp + W_EXPECT]
    mov ecx, 32
    rep movsq
    pop rsi; pop rsi
    or r13d, 4
    jmp 5b
71: pop rsi; pop rsi
    jmp 19f
8:  mov edi, 2
    cmp eax, 0x01000100                     # A
    jne 9f
    test ebx, ebx
    jnz 5b
    cmp edx, 4
    je 10f
    jmp 5b
9:  mov edi, 10
    cmp eax, 0x01001C00                     # AAAA
    jne 5b
    test ebx, ebx
    jz 5b
    cmp edx, 16
    jne 5b
10: or r13d, 1
    push rsi; push rsi
    lea rsi, [rbp + rcx + W_RX]
    xor edx, edx
    call lc_addaddr
    pop rsi; pop rsi
    jmp 5b
19: # Malformed: use nothing from it
    pop rcx
    jmp 92f
20: pop rcx
    test r13d, 1
    jnz 21f
    test r13d, 4
    jz 22f
    dec r15d
    jnz 4b
22: mov dword ptr [rbp + rbx * 4 + W_QSTATE], 2
    jmp 91f
21: mov dword ptr [rbp + rbx * 4 + W_QSTATE], 1
    cmp qword ptr [rbp + W_CANON], 0
    jne 91f
    lea rsi, [rbp + W_EXPECT]
    lea rdi, [rbp + W_CANBUF]
    mov qword ptr [rbp + W_CANON], rdi
    mov ecx, 32
    rep movsq
91: mov eax, 1
    jmp 99f
90: xor eax, eax
    jmp 99f
92: mov eax, 2
    jmp 99f
93: mov eax, 3
99: pop r15; pop r14; pop r13
    ret

# Milliseconds of CLOCK_MONOTONIC -> rax
LCFN millis
    sub rsp, 24
    mov edi, 1
    mov rsi, rsp
    mov eax, 228
    syscall
    mov rax, qword ptr [rsp + 8]
    xor edx, edx
    mov ecx, 1000000
    div rcx
    imul rcx, qword ptr [rsp], 1000
    add rax, rcx
    add rsp, 24
    ret

# lc_waitfd(edi = fd, esi = events) -> eax > 0 when ready before W_DEADLINE
LCFN waitfd
    push rbx; push r12
    sub rsp, 24
    mov dword ptr [rsp], edi
    mov dword ptr [rsp + 4], esi
1:  call lc_millis
    mov rdx, qword ptr [rbp + W_DEADLINE]
    sub rdx, rax
    jle 8f
    mov rdi, rsp
    mov esi, 1
    mov eax, 7                  # poll
    syscall
    cmp eax, -4
    je 1b
    jmp 9f
8:  xor eax, eax
9:  add rsp, 24
    pop r12; pop rbx
    ret

# lc_tcpquery(ebx = query, r13 = server) -> eax as lc_reply, 2 on any failure
LCFN tcpquery
    push r12; push r14; push r15
    movzx edi, word ptr [r13 + 4]
    mov esi, 0x80801            # SOCK_STREAM | NONBLOCK | CLOEXEC
    xor edx, edx
    mov eax, 41
    syscall
    test eax, eax
    js 90f
    mov r14d, eax
    mov edi, eax
    lea rsi, [r13 + 4]
    mov edx, dword ptr [r13]
    mov eax, 42
    syscall
    test eax, eax
    jz 1f
    cmp eax, -115               # EINPROGRESS
    je 1f
    cmp eax, -4
    jne 80f
1:  imul eax, ebx, W_Q1 - W_Q0
    lea r15, [rbp + rax + W_Q0]
    mov r12d, dword ptr [rbp + rbx * 4 + W_QLEN]
    add r12d, 2
2:  mov edi, r14d
    mov esi, 4                  # POLLOUT
    call lc_waitfd
    test eax, eax
    jle 80f
    mov edi, r14d
    mov rsi, r15
    mov edx, r12d
    mov r10d, 0x4000            # MSG_NOSIGNAL
    xor r8d, r8d
    xor r9d, r9d
    mov eax, 44
    syscall
    cmp eax, -11
    je 2b
    cmp eax, -4
    je 2b
    test eax, eax
    jle 80f
    add r15, rax
    sub r12d, eax
    jnz 2b
    # Two-byte length, then the message. The length goes in front of W_RX.
    lea r15, [rbp + W_RX - 2]
    mov r12d, 2
    call 50f
    jnz 80f
    mov ax, word ptr [rbp + W_RX - 2]
    xchg al, ah
    movzx r12d, ax
    push r12
    lea r15, [rbp + W_RX]
    call 50f
    pop r12
    jnz 80f
    call lc_reply
    cmp eax, 1
    je 81f
80: mov eax, 2
81: push rax
    mov edi, r14d
    mov eax, 3
    syscall
    pop rax
    jmp 91f
90: mov eax, 2
91: pop r15; pop r14; pop r12
    ret
50: test r12d, r12d             # read r12 bytes to r15, ZF set on success
    jz 59f
    mov edi, r14d
    mov esi, 1
    call lc_waitfd
    test eax, eax
    jle 58f
    mov edi, r14d
    mov rsi, r15
    mov edx, r12d
    xor eax, eax
    syscall
    cmp eax, -11
    je 50b
    cmp eax, -4
    je 50b
    test eax, eax
    jle 58f
    add r15, rax
    sub r12d, eax
    jmp 50b
58: or eax, 1
59: ret

# lc_query: resolve W_NAME (length in rdi). Adds addresses; sets W_SEEN bits.
# -> eax = 1 if at least one address was found
LCFN query
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 24
    mov r14, rdi
    mov dword ptr [rbp + W_QN], 0
    mov qword ptr [rbp + W_QSTATE], 0
    xor ebx, ebx
1:  # Query ebx: 0 asks for A, 1 for AAAA
    mov edi, 2
    mov ecx, 10
    test ebx, ebx
    cmovnz edi, ecx
    call lc_wanted
    jnz 2f
    mov dword ptr [rbp + rbx * 4 + W_QSTATE], 4     # not asked
    jmp 6f
2:  imul eax, ebx, W_Q1 - W_Q0
    lea r12, [rbp + rax + W_Q0]
    lea rdi, [r12 + 2]
    mov esi, 2
    call lc_entropy             # unpredictable id; the port comes from the kernel
    test eax, eax
    jz 90f
    test ebx, ebx
    jz 21f
    mov ax, word ptr [r12 + 2]  # the two ids must differ
    cmp ax, word ptr [rbp + W_Q0 + 2]
    jne 21f
    xor byte ptr [r12 + 2], 1
21: mov dword ptr [r12 + 4], 0x01000001     # recursion desired, one question
    mov qword ptr [r12 + 8], 0
    lea rdi, [r12 + 14]
    lea rsi, [rbp + W_NAME]
    lea r8, [rsi + r14]
3:  mov r9, rdi                 # label length goes here
    inc rdi
    xor ecx, ecx
4:  cmp rsi, r8
    je 5f
    movzx eax, byte ptr [rsi]
    inc rsi
    cmp eax, '.'
    je 5f
    mov byte ptr [rdi], al
    inc rdi
    inc ecx
    jmp 4b
5:  mov byte ptr [r9], cl
    cmp rsi, r8
    jb 3b
    mov byte ptr [rdi], 0
    mov eax, 0x01000100
    mov ecx, 0x01001C00
    test ebx, ebx
    cmovnz eax, ecx
    mov dword ptr [rdi + 1], eax
    lea rax, [rdi + 5]
    sub rax, r12
    sub eax, 2
    mov dword ptr [rbp + rbx * 4 + W_QLEN], eax
    xchg al, ah
    mov word ptr [r12], ax
6:  inc ebx
    cmp ebx, 2
    jb 1b

    mov eax, dword ptr [rbp + W_TRIES]
    mov dword ptr [rsp], eax
10: mov dword ptr [rsp + 4], 0              # server
11: mov eax, dword ptr [rsp + 4]
    shl eax, 5
    lea r13, [rbp + rax + W_SERVERS]
    movzx edi, word ptr [r13 + 4]
    mov esi, 0x80802            # SOCK_DGRAM | NONBLOCK | CLOEXEC
    xor edx, edx
    mov eax, 41
    syscall
    test eax, eax
    js 30f
    mov r15d, eax
    mov edi, eax
    lea rsi, [r13 + 4]
    mov edx, dword ptr [r13]
    mov eax, 42                 # a connected socket drops other senders
    syscall
    test eax, eax
    js 29f
    call lc_millis
    imul ecx, dword ptr [rbp + W_TIMEOUT], 1000
    add rax, rcx
    mov qword ptr [rbp + W_DEADLINE], rax
    xor ebx, ebx
12: xor eax, eax
    cmp dword ptr [rbp + rbx * 4 + W_QSTATE], 0
    jne 13f
    imul eax, ebx, W_Q1 - W_Q0
    lea rsi, [rbp + rax + W_Q0 + 2]
    mov edx, dword ptr [rbp + rbx * 4 + W_QLEN]
    mov edi, r15d
    mov r10d, 0x4000
    xor r8d, r8d
    xor r9d, r9d
    mov eax, 44
    syscall
    test eax, eax
    js 29f                      # refused: the error belongs to an earlier send
    mov eax, 1
13: mov dword ptr [rbp + rbx * 4 + W_QWAIT], eax
    inc ebx
    cmp ebx, 2
    jb 12b
20: cmp qword ptr [rbp + W_QWAIT], 0
    je 29f
    mov edi, r15d
    mov esi, 1
    call lc_waitfd
    test eax, eax
    jle 29f
    mov edi, r15d
    lea rsi, [rbp + W_RX]
    mov edx, RX_MAX
    xor eax, eax
    syscall
    cmp eax, -11
    je 20b
    cmp eax, -4
    je 20b
    test eax, eax
    js 29f                      # refused: try the next server now
    mov r12, rax
    xor ebx, ebx
21: cmp dword ptr [rbp + rbx * 4 + W_QWAIT], 0
    je 22f
    call lc_reply
    test eax, eax
    jnz 23f
22: inc ebx
    cmp ebx, 2
    jb 21b
    jmp 20b
23: mov dword ptr [rbp + rbx * 4 + W_QWAIT], 0
    cmp eax, 3
    jne 20b
    call lc_tcpquery
    jmp 20b
29: mov edi, r15d
    mov eax, 3
    syscall
30: cmp dword ptr [rbp + W_QSTATE], 0
    je 31f
    cmp dword ptr [rbp + W_QSTATE + 4], 0
    jne 40f
31: mov eax, dword ptr [rsp + 4]
    inc eax
    mov dword ptr [rsp + 4], eax
    cmp eax, dword ptr [rbp + W_NSERV]
    jb 11b
    dec dword ptr [rsp]
    jnz 10b
40: xor eax, eax
    xor ebx, ebx
41: mov ecx, dword ptr [rbp + rbx * 4 + W_QSTATE]
    cmp ecx, 1
    jne 42f
    mov eax, 1
42: test ecx, ecx
    jnz 43f
    or dword ptr [rbp + W_SEEN], 2
43: cmp ecx, 2
    jne 44f
    or dword ptr [rbp + W_SEEN], 1
44: inc ebx
    cmp ebx, 2
    jb 41b
    jmp 91f
90: or dword ptr [rbp + W_SEEN], 2
    xor eax, eax
91: add rsp, 24
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# lc_resolve -> eax = 0 or an EAI code. Applies the search list.
LCFN resolve
    push rbx; push r12; push r13; push r14
    mov rbx, qword ptr [rbp + W_HOST]
    mov rdi, rbx
    call lc_checkname
    test eax, eax
    js 90f
    mov r12d, eax               # length
    mov r13d, edx               # dots
    # RFC 6761: localhost names never leave the machine.
    cmp eax, 9
    jb 3f
    lea rsi, [rbx + rax - 9]
    cmp eax, 9
    je 1f
    cmp byte ptr [rsi - 1], '.'
    jne 3f
1:  mov rdi, rsi
    lea rsi, [rip + 99f]
    mov edx, 9
    call lc_strncasecmp
    test eax, eax
    jnz 3f
    mov edi, 10
    call lc_wanted
    jz 2f
    lea rsi, [rip + 98f]
    xor edx, edx
    call lc_addaddr
2:  mov edi, 2
    call lc_wanted
    jz 80f
    lea rsi, [rip + 97f]
    xor edx, edx
    call lc_addaddr
    jmp 80f
3:  call lc_resolvconf
    xor r14d, r14d              # the plain name was tried
    cmp byte ptr [rbx + r12], '.'
    je 4f
    cmp r13d, dword ptr [rbp + W_NDOTS]
    jb 5f
4:  mov r14d, 1
    call 50f
    jnz 80f
    cmp byte ptr [rbx + r12], '.'
    je 70f
5:  xor r13d, r13d
6:  cmp r13d, dword ptr [rbp + W_NSEARCH]
    jae 8f
    mov rdi, qword ptr [rbp + r13 * 8 + W_SEARCH]
    inc r13d
    push rdi; push rdi
    call lc_checkname
    pop rsi; pop rsi
    test eax, eax
    js 6b
    lea ecx, [rax + r12 + 1]
    cmp ecx, 253
    ja 6b
    push rcx; push rsi; push rax
    lea rdi, [rbp + W_NAME]
    mov rsi, rbx
    mov ecx, r12d
    rep movsb
    mov byte ptr [rdi], '.'
    inc rdi
    pop rcx; pop rsi
    rep movsb
    mov byte ptr [rdi], 0
    pop rdi
    call lc_query
    test eax, eax
    jnz 80f
    test dword ptr [rbp + W_SEEN], 2
    jnz 70f                     # no server answers: do not repeat the wait
    jmp 6b
8:  test r14d, r14d
    jnz 70f
    call 50f
    jnz 80f
70: mov eax, EAI_AGAIN
    test dword ptr [rbp + W_SEEN], 2
    jnz 91f
    mov eax, EAI_NODATA
    test dword ptr [rbp + W_SEEN], 1
    jnz 91f
90: mov eax, EAI_NONAME
    jmp 91f
80: xor eax, eax
91: push rax
    mov rdi, qword ptr [rbp + W_CONF]
    test rdi, rdi
    jz 92f
    mov rsi, qword ptr [rbp + W_CONFSZ]
    mov eax, 11
    syscall
92: pop rax
    pop r14; pop r13; pop r12; pop rbx
    ret
50: lea rdi, [rbp + W_NAME]     # query the name as given
    mov rsi, rbx
    mov ecx, r12d
    rep movsb
    mov byte ptr [rdi], 0
    mov edi, r12d
    call lc_query
    test eax, eax
    ret
97: .byte 127, 0, 0, 1
98: .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1
99: .ascii "localhost"

# lc_sockaddr(rsi = address entry, rdi = 28 zeroed bytes) -> edx = length
LCFN sockaddr
    mov eax, dword ptr [rsi]
    mov word ptr [rdi], ax
    mov ecx, dword ptr [rbp + W_PORT]
    mov word ptr [rdi + 2], cx
    cmp eax, 2
    jne 1f
    mov ecx, dword ptr [rsi + 8]
    mov dword ptr [rdi + 4], ecx
    mov edx, 16
    ret
1:  movups xmm0, xmmword ptr [rsi + 8]
    movups xmmword ptr [rdi + 8], xmm0
    mov ecx, dword ptr [rsi + 4]
    mov dword ptr [rdi + 24], ecx
    mov edx, 28
    ret

# lc_reachable(rsi = address entry) -> eax = 1 if the kernel has a route.
# Connecting a UDP socket sends nothing.
LCFN reachable
    push rbx
    sub rsp, 32
    pxor xmm0, xmm0
    movups xmmword ptr [rsp], xmm0
    movups xmmword ptr [rsp + 16], xmm0
    mov rdi, rsp
    call lc_sockaddr
    mov word ptr [rsp + 2], 0xFFFF
    push rdx; push rdx
    mov edi, dword ptr [rsi]
    mov esi, 0x80002
    xor edx, edx
    mov eax, 41
    syscall
    pop rdx; pop rdx
    mov ebx, eax
    xor ecx, ecx
    test eax, eax
    js 1f
    mov edi, eax
    mov rsi, rsp
    mov eax, 42
    syscall
    push rax
    mov edi, ebx
    mov eax, 3
    syscall
    pop rax
    xor ecx, ecx
    test eax, eax
    sete cl
1:  mov eax, ecx
    add rsp, 32
    pop rbx
    ret

# Order addresses as RFC 6724 does for the rules that matter without comparing
# source addresses: reachable first, then by policy-table precedence. Stable.
LCFN sortaddrs
    push rbx; push r12; push r13
    mov r12d, dword ptr [rbp + W_NADDR]
    cmp r12d, 2
    jb 9f
    lea rbx, [rbp + W_ADDRS]
    mov r13d, r12d
1:  mov rsi, rbx
    call lc_reachable
    shl eax, 8
    mov ecx, 35
    cmp dword ptr [rbx], 2
    je 3f
    mov rdx, qword ptr [rbx + 8]
    mov r8, qword ptr [rbx + 16]
    mov ecx, 40
    test rdx, rdx
    jnz 2f
    mov r9, 0x0100000000000000
    cmp r8, r9
    jne 11f
    mov ecx, 50                 # ::1
    jmp 3f
11: cmp r8d, 0xFFFF0000
    jne 2f
    mov ecx, 35                 # ::ffff:0:0/96
    jmp 3f
2:  cmp dx, 0x0220
    jne 21f
    mov ecx, 30                 # 2002::/16
    jmp 3f
21: cmp edx, 0x00000120
    jne 22f
    mov ecx, 5                  # 2001::/32
    jmp 3f
22: and edx, 0xFE
    cmp edx, 0xFC
    jne 3f
    mov ecx, 3                  # fc00::/7
3:  or eax, ecx
    mov ecx, r12d
    sub ecx, r13d
    mov word ptr [rbp + rcx * 2 + W_TMP + 8], ax
    add rbx, 24
    dec r13d
    jnz 1b
    # Insertion sort, largest key first
    mov r8d, 1
4:  mov ecx, r8d
5:  test ecx, ecx
    jz 6f
    movzx eax, word ptr [rbp + rcx * 2 + W_TMP + 8]
    movzx edx, word ptr [rbp + rcx * 2 + W_TMP + 6]
    cmp eax, edx
    jbe 6f
    mov word ptr [rbp + rcx * 2 + W_TMP + 8], dx
    mov word ptr [rbp + rcx * 2 + W_TMP + 6], ax
    lea rax, [rcx + rcx * 2]
    lea rax, [rbp + rax * 8 + W_ADDRS]
    movups xmm0, xmmword ptr [rax]
    movups xmm1, xmmword ptr [rax - 24]
    mov rdx, qword ptr [rax + 16]
    mov r9, qword ptr [rax - 8]
    movups xmmword ptr [rax - 24], xmm0
    mov qword ptr [rax - 8], rdx
    movups xmmword ptr [rax], xmm1
    mov qword ptr [rax + 16], r9
    dec ecx
    jmp 5b
6:  inc r8d
    cmp r8d, r12d
    jb 4b
9:  pop r13; pop r12; pop rbx
    ret

# AF_INET6 with AI_V4MAPPED: turn IPv4 results into ::ffff:a.b.c.d. Without
# AI_ALL they are dropped when there are real IPv6 addresses.
LCFN mapv4
    push rbx
    cmp dword ptr [rbp + W_FAMILY], 10
    jne 9f
    mov ecx, dword ptr [rbp + W_NADDR]
    lea rsi, [rbp + W_ADDRS]
    xor ebx, ebx
    xor edx, edx
1:  cmp edx, ecx
    je 2f
    lea rax, [rdx + rdx * 2]
    cmp dword ptr [rsi + rax * 8], 10
    jne 11f
    inc ebx
11: inc edx
    jmp 1b
2:  test dword ptr [rbp + W_FLAGS], 16      # AI_ALL
    jz 3f
    xor ebx, ebx
3:  mov rdi, rsi                # ebx != 0: drop the IPv4 entries
    xor edx, edx
4:  cmp edx, ecx
    je 7f
    cmp dword ptr [rsi], 10
    je 5f
    test ebx, ebx
    jnz 6f
    mov eax, dword ptr [rsi + 8]
    mov dword ptr [rsi], 10
    mov qword ptr [rsi + 8], 0
    mov dword ptr [rsi + 16], 0xFFFF0000
    mov dword ptr [rsi + 20], eax
5:  movups xmm0, xmmword ptr [rsi]
    mov rax, qword ptr [rsi + 16]
    movups xmmword ptr [rdi], xmm0
    mov qword ptr [rdi + 16], rax
    add rdi, 24
6:  add rsi, 24
    inc edx
    jmp 4b
7:  lea rax, [rbp + W_ADDRS]
    sub rdi, rax
    mov rax, rdi
    xor edx, edx
    mov ecx, 24
    div ecx
    mov dword ptr [rbp + W_NADDR], eax
9:  pop rbx
    ret

LCFN getaddrinfo
    push rbp; push rbx; push r12; push r13; push r14; push r15
    sub rsp, 40
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov eax, EAI_NONAME
    mov rdx, rdi
    or rdx, rsi
    jz 99f
    xor edi, edi
    mov esi, W_SIZE
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    mov eax, 9
    syscall
    cmp rax, -4095
    jb 1f
    mov eax, EAI_MEMORY
    jmp 99f
1:  mov rbp, rax
    mov qword ptr [rbp + W_HOST], rbx
    mov qword ptr [rbp + W_SERVICE], r12
    mov qword ptr [rbp + W_RESULT], r14
    test r13, r13
    jz 2f
    movups xmm0, xmmword ptr [r13]          # flags, family, socktype, protocol
    movups xmmword ptr [rbp + W_FLAGS], xmm0
    jmp 3f
2:  mov dword ptr [rbp + W_FLAGS], 0x28     # AI_V4MAPPED | AI_ADDRCONFIG
3:  mov ecx, dword ptr [rbp + W_FLAGS]
    mov eax, EAI_BADFLAGS
    test ecx, ~0x43F
    jnz 90f
    test ecx, 2                             # AI_CANONNAME needs a name
    jz 4f
    test rbx, rbx
    jz 90f
4:  mov edx, dword ptr [rbp + W_FAMILY]
    test edx, edx
    jz 5f
    cmp edx, 2
    je 5f
    mov eax, EAI_FAMILY
    cmp edx, 10
    jne 90f
5:  call lc_service
    test eax, eax
    jnz 90f
    test rbx, rbx
    jnz 10f

    # No host: loopback, or the wildcard address for AI_PASSIVE
    test dword ptr [rbp + W_FLAGS], 1
    jnz 7f
    mov edi, 10
    call lc_wanted
    jz 6f
    lea rsi, [rip + 98f]
    xor edx, edx
    call lc_addaddr
6:  cmp dword ptr [rbp + W_FAMILY], 10
    je 50f
    mov edi, 2
    lea rsi, [rip + 97f]
    xor edx, edx
    call lc_addaddr
    jmp 50f
7:  cmp dword ptr [rbp + W_FAMILY], 10
    je 8f
    mov edi, 2
    lea rsi, [rip + 96f]
    xor edx, edx
    call lc_addaddr
8:  cmp dword ptr [rbp + W_FAMILY], 2
    je 51f
    mov edi, 10
    lea rsi, [rip + 96f]
    xor edx, edx
    call lc_addaddr
    jmp 51f

10: # Numeric host
    mov rdi, rbx
    call lc_aton
    test eax, eax
    jz 11f
    mov dword ptr [rbp + W_TMP], edx
    mov edi, 2
    call lc_wanted
    mov eax, EAI_ADDRFAMILY
    jz 90f
    lea rsi, [rbp + W_TMP]
    xor edx, edx
    call lc_addaddr
    jmp 12f
11: mov rdi, rbx
    lea rsi, [rbp + W_TMP]
    lea rdx, [rbp + W_SCOPE]
    call lc_pton6
    test eax, eax
    jz 20f
    cmp dword ptr [rbp + W_FAMILY], 2
    jne 13f
    mov eax, EAI_ADDRFAMILY     # only ::ffff:a.b.c.d has an IPv4 form
    cmp qword ptr [rbp + W_TMP], 0
    jne 90f
    cmp dword ptr [rbp + W_TMP + 8], 0xFFFF0000
    jne 90f
    mov edi, 2
    lea rsi, [rbp + W_TMP + 12]
    xor edx, edx
    call lc_addaddr
    jmp 51f
13: mov edi, 10
    lea rsi, [rbp + W_TMP]
    mov edx, dword ptr [rbp + W_SCOPE]
    call lc_addaddr
12: call lc_mapv4
    jmp 51f

20: mov eax, EAI_NONAME
    test dword ptr [rbp + W_FLAGS], 4       # AI_NUMERICHOST
    jnz 90f
    cmp byte ptr [rbx], 0
    je 90f
    call lc_hosts
    cmp dword ptr [rbp + W_NADDR], 0
    jne 40f
    # AI_ADDRCONFIG: do not ask for a family this machine has no route for.
    test dword ptr [rbp + W_FLAGS], 32
    jz 30f
    cmp dword ptr [rbp + W_FAMILY], 0
    jne 30f
    lea rsi, [rip + 94f]
    call lc_reachable
    mov r12d, eax
    lea rsi, [rip + 95f]
    call lc_reachable
    cmp eax, r12d
    je 30f                      # both or neither
    mov ecx, 2
    mov edx, 10
    test eax, eax
    cmovnz ecx, edx
    mov dword ptr [rbp + W_FAMILY], ecx
    and dword ptr [rbp + W_FLAGS], ~8
30: call lc_resolve
    test eax, eax
    jnz 90f
40: call lc_mapv4
50: call lc_sortaddrs

51: # Build the list: every address with every socket type
    xor r12d, r12d
52: cmp r12d, dword ptr [rbp + W_NADDR]
    jae 70f
    xor r13d, r13d
53: cmp r13d, dword ptr [rbp + W_NKIND]
    jae 60f
    mov edi, 80
    call lc_alloc
    test rax, rax
    jz 80f
    mov r14, rax
    pxor xmm0, xmm0
    xor ecx, ecx
54: movups xmmword ptr [rax + rcx], xmm0
    add ecx, 16
    cmp ecx, 80
    jb 54b
    mov ecx, dword ptr [rbp + W_FLAGS]
    mov dword ptr [r14], ecx
    lea rax, [r12 + r12 * 2]
    lea rsi, [rbp + rax * 8 + W_ADDRS]
    mov ecx, dword ptr [rsi]
    mov dword ptr [r14 + 4], ecx
    mov rcx, qword ptr [rbp + r13 * 8 + W_KINDS]
    mov qword ptr [r14 + 8], rcx
    lea rdi, [r14 + 48]
    mov qword ptr [r14 + 24], rdi
    call lc_sockaddr
    mov dword ptr [r14 + 16], edx
    mov rax, qword ptr [rbp + W_TAIL]
    test rax, rax
    jz 55f
    mov qword ptr [rax + 40], r14
    jmp 56f
55: mov qword ptr [rbp + W_HEAD], r14
    test dword ptr [rbp + W_FLAGS], 2
    jz 56f
    mov qword ptr [rbp + W_TAIL], r14
    mov rdi, qword ptr [rbp + W_CANON]
    test rdi, rdi
    cmovz rdi, rbx
    call lc_strdup
    test rax, rax
    jz 80f
    mov qword ptr [r14 + 32], rax
56: mov qword ptr [rbp + W_TAIL], r14
    inc r13d
    jmp 53b
60: inc r12d
    jmp 52b
70: mov rax, qword ptr [rbp + W_HEAD]
    mov rcx, qword ptr [rbp + W_RESULT]
    mov qword ptr [rcx], rax
    xor eax, eax
    jmp 90f
80: mov rdi, qword ptr [rbp + W_HEAD]
    call lc_freeaddrinfo
    mov eax, EAI_MEMORY
90: mov ebx, eax
    mov rdi, rbp
    mov esi, W_SIZE
    mov eax, 11
    syscall
    mov eax, ebx
99: add rsp, 40
    pop r15; pop r14; pop r13; pop r12; pop rbx; pop rbp
    ret
    .p2align 2
94: .long 2, 0, 0x08080808, 0, 0, 0                     # route probes only
95: .long 10, 0
    .byte 0x20, 0x01, 0x48, 0x60, 0x48, 0x60, 0, 0, 0, 0, 0, 0, 0, 0, 0x88, 0x88
96: .long 0, 0, 0, 0
97: .byte 127, 0, 0, 1
98: .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1

LCFN freeaddrinfo
    push rbx; push r12
    mov rbx, rdi
1:  test rbx, rbx
    jz 2f
    mov r12, qword ptr [rbx + 40]
    mov rdi, qword ptr [rbx + 32]
    call lc_free
    mov rdi, rbx
    call lc_free
    mov rbx, r12
    jmp 1b
2:  pop r12; pop rbx
    ret
