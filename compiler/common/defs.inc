# Luma Compiler Shared Definitions (Pure x86_64 Assembly)

# Compiler version and edition are generated from the VERSION file by the Makefile
# (LUMA_VER_MAJOR, LUMA_VER_MINOR, LUMA_VER_PATCH, LUMA_EDITION).
# Guarded so builds that pre-define or supply version.inc via -I $(GEN_DIR)
# do not fall back to the default build/gen/version.inc (#597).
.ifndef LUMA_VER_MAJOR
.include "build/gen/version.inc"
.endif
.include "compiler/common/texts_defs.inc"

# Portable section directives (Linux ELF64 vs macOS x86_64 Mach-O vs Windows x64 COFF)
.ifndef HOST_DARWIN
.equ HOST_DARWIN, 0
.endif
.ifndef HOST_WIN64
.equ HOST_WIN64, 0
.endif
.ifndef HOST_ARM64
.equ HOST_ARM64, 0
.endif
.ifndef HOST_FREEBSD
.equ HOST_FREEBSD, 0
.endif
.if HOST_DARWIN
.macro SEC_TEXT
    .section __TEXT,__text,regular,pure_instructions
.endm
.macro SEC_RODATA
    .section __TEXT,__const
.endm
.macro SEC_RELRO
    .section __DATA,__const
.endm
.macro SEC_DATA
    .section __DATA,__data
.endm
.macro SEC_BSS
    .section __DATA,__bss
.endm
.elseif HOST_WIN64
.macro SEC_TEXT
    .section .text
.endm
.macro SEC_RODATA
    .section .rdata
.endm
.macro SEC_RELRO
    .section .rdata
.endm
.macro SEC_DATA
    .section .data
.endm
.macro SEC_BSS
    .section .bss
.endm
.else
.macro SEC_TEXT
    .section .text
.endm
.macro SEC_RODATA
    .section .rodata
.endm
.macro SEC_RELRO
    .section .data.rel.ro, "aw"
.endm
.macro SEC_DATA
    .section .data
.endm
.macro SEC_BSS
    .section .bss
.endm
.endif

# --- Linux x86_64 Syscall Numbers ---
.equ SYS_READ,              0
.equ SYS_WRITE,             1
.equ SYS_OPEN,              2
.equ SYS_CLOSE,             3
.equ SYS_FSTAT,             5
.equ SYS_LSTAT,             6
.equ SYS_MMAP,              9
.equ SYS_MPROTECT,          10
.equ SYS_MUNMAP,            11
.equ SYS_NANOSLEEP,         35
.equ SYS_GETPID,            39
.equ SYS_CLONE,             56
.equ SYS_FORK,              57
.equ SYS_EXECVE,            59
.equ SYS_EXIT,              60
.equ SYS_WAIT4,             61
.equ SYS_FCNTL,             72
.equ SYS_RENAME,            82
.equ SYS_MKDIR,             83
.equ SYS_RMDIR,             84
.equ SYS_UNLINK,            87
.equ SYS_READLINK,          89
.equ SYS_CHMOD,             90
.equ SYS_GETPPID,           110
.equ SYS_PRCTL,             157
.equ SYS_FUTEX,             202
.equ SYS_SCHED_GETAFFINITY, 204
.equ SYS_EXIT_GROUP,        231
.equ SYS_OPENAT,            257
.equ SYS_MEMFD_CREATE,      319
.equ SYS_EXECVEAT,          322

# --- File / mmap / execveat constants ---
.equ STDIN_FD,              0
.equ STDOUT_FD,             1
.equ STDERR_FD,             2

.equ O_RDONLY,              0
.equ O_WRONLY,              1
.equ O_CREAT,               0x40
.equ O_TRUNC,               0x200
.equ O_WCX,                 0xC1    # O_WRONLY | O_CREAT | O_EXCL
.equ O_WCT,                 0x241   # O_WRONLY | O_CREAT | O_TRUNC

.equ PROT_RW,               3       # PROT_READ | PROT_WRITE
.equ MAP_PRIV_ANON,         0x22    # MAP_PRIVATE | MAP_ANONYMOUS

.equ AT_EMPTY_PATH,         0x1000
.equ MFD_CLOEXEC,           0x0001
.equ MFD_EXEC,              0x0010

.equ CLONE_THREAD_FLAGS,    0x10F00 # CLONE_VM|CLONE_FS|CLONE_FILES|CLONE_SIGHAND|CLONE_THREAD
.equ CLONE_PAR_FLAGS,       0x210F00 # + CLONE_CHILD_CLEARTID (kernel-synchronized join)
.equ FUTEX_WAIT,            0
.equ FUTEX_WAKE,            1

# --- Arena Capacities (lazy anonymous mmap: zero RSS cost until touched) ---
.equ SRC_BUF_CAP,           0x10000000 # 256 MiB source buffer
.equ LINK_ARG_CAP,          4096       # combined CLI and manifest linker arguments
.equ TOK_BUF_CAP,           0x20000000 # 512 MiB = 16,777,216 tokens
.equ NODE_BUF_CAP,          0x40000000 # 1 GiB   = 16,777,216 AST nodes
.equ FN_BUF_CAP,            0x1000000  # 16 MiB  = 262,144 functions
.equ VAR_BUF_CAP,           0x1000000  # 16 MiB  = 262,144 variables
.equ CODE_BUF_CAP,          0x10000000 # 256 MiB machine code buffer
.equ RODATA_BUF_CAP,        0x8000000  # 128 MiB read-only data buffer
.equ OUT_BUF_CAP,           0x18000000 # 384 MiB output file buffer
.equ STR_POOL_CAP,          0x8000000  # 128 MiB decoded string pool
.equ PATCH_BUF_CAP,         0x8000000  # 128 MiB = 8,388,608 patches
.equ VMETA_CAP,             0x800000   # 8 MiB   = 2,097,152 per-variable type entries
.equ TOK_MAX,               TOK_BUF_CAP / 32
.equ NODE_MAX,              NODE_BUF_CAP / 64
.equ FN_MAX,                FN_BUF_CAP / 64
.equ VAR_MAX,               VAR_BUF_CAP / 64
.equ VMETA_MAX,             VMETA_CAP / 4
.equ JUMPS_MAX,             65536      # break and continue statements waiting for their target
.equ FN_VAR_MAX,            65536      # variables and temporaries of one function, in every back end
.equ PATCH_MAX,             PATCH_BUF_CAP / 16

# The passes recurse over the syntax tree, so the compiler runs on a stack of its own that is
# mapped once and filled on demand. The parser may use PARSE_STACK of it. What is left is
# enough for the later passes to walk any tree that fits in NODE_BUF_CAP.
.equ STACK_CAP,             0x40000000 # 1 GiB
.equ PARSE_STACK,           0x8000000  # 128 MiB
# Statements may use BLOCK_STACK of that: some passes look at the inside of every `if` and loop
# again for each one around it, so 40,000 of them in each other would take minutes.
.equ BLOCK_STACK,           0x100000   # 1 MiB
.equ PARSE_STACK_SMALL,     0x80000    # 512 KiB, when the system's own stack is used
.equ ERR_MAX,               100        # errors shown before the compiler stops
.equ VMETA_IMM_OFF,         VMETA_CAP  # then 1 byte per entry: 1 if the binding is never reassigned

# --- Source files (modules): the main file is module 0, imported files follow ---
.equ MOD_MAX,               16384      # also in .Lerr_files_full
.equ PK_MAX,                255        # packages in one program
.equ MOD_BUILTIN_NET,       0x7FFF0001
.equ MOD_BUILTIN_FS,        0x7FFF0002
.equ MOD_BUILTIN_OS,        0x7FFF0003
.equ MOD_BUILTIN_UEFI,      0x7FFF0004
.equ MOD_BUILTIN_MATH,      0x7FFF0005
.equ MOD_BUILTIN_SYNC,      0x7FFF0006
.equ MOD_BUILTIN_JSON,      0x7FFF0007
.equ MOD_BUILTIN_REGEX,     0x7FFF0008
.equ MOD_BUILTIN_CRYPTO,    0x7FFF0009
.equ MOD_BUILTIN_ENCODING,  0x7FFF000A
.equ MOD_BUILTIN_TIME,      0x7FFF000B
.equ MOD_BUILTIN_RAND,      0x7FFF000C
.equ MOD_BUILTIN_PATH,      0x7FFF000D
.equ MOD_BUILTIN_GZIP,      0x7FFF000E
.equ MOD_BUILTIN_TLS,       0x7FFF000F
.equ MOD_BUILTIN_UUID,      0x7FFF0010
.equ MOD_BUILTIN_BITS,      0x7FFF0011
.equ MOD_BUILTIN_BYTES,     0x7FFF0012
.equ MOD_SHIFT,             6
.equ MOD_OFF_DISP,          0    # path as shown in messages
.equ MOD_OFF_KEY,           8    # normalized path, imports inside the file resolve against it
.equ MOD_OFF_TEXT,          16   # stable source text for this module
.equ MOD_OFF_LEN,           24
.equ MOD_OFF_TOK0,          32   # u32: first token
.equ MOD_OFF_TOK1,          36   # u32: one past the last token (its EOF)
.equ MOD_OFF_DEV,           40   # device and inode: the same file reached by two paths loads once
.equ MOD_OFF_INO,           48
.equ MOD_OFF_PKG,           56   # manifest owning this module's named dependencies
.equ IMP_MAX,               65536
.equ IMP_SHIFT,             5
.equ IMP_OFF_MOD,           0    # u32: importing module
.equ IMP_OFF_LOCAL,         4    # u32: token of the local name
.equ IMP_OFF_REMOTE,        8    # u32: token of the imported function's name
.equ IMP_OFF_TARGET,        12   # u32: module imported from
.equ IMP_OFF_FN,            16   # i32: resolved function, -1 until sema resolves it

# --- Token Kinds ---
.equ TOK_EOF,               0
.equ TOK_IDENT,             1
.equ TOK_INT,               2
.equ TOK_STRING,            3
.equ TOK_FLOAT,             4

.equ TOK_LET,               10
.equ TOK_CONST,             12
.equ TOK_FN,                13
.equ TOK_RETURN,            14
.equ TOK_IF,                15
.equ TOK_ELSE,              16
.equ TOK_WHILE,             17
.equ TOK_UNSAFE,            18
.equ TOK_TRUE,              19
.equ TOK_FALSE,             20
.equ TOK_EXTERN,            21
.equ TOK_EXPORT,            22
.equ TOK_FOR,               23
.equ TOK_BREAK,             24
.equ TOK_CONTINUE,          25
.equ TOK_AS,                26
.equ TOK_IMPORT,            27
.equ TOK_READONLY,          28
.equ TOK_ENUM,              29

.equ TOK_LPAREN,            30
.equ TOK_RPAREN,            31
.equ TOK_LBRACE,            32
.equ TOK_RBRACE,            33
.equ TOK_LBRACKET,          34
.equ TOK_RBRACKET,          35
.equ TOK_SEMI,              36
.equ TOK_COLON,             37
.equ TOK_COMMA,             38
.equ TOK_DOT,               39
.equ TOK_AT,                40
.equ TOK_ASSIGN,            41
.equ TOK_PLUS,              42
.equ TOK_MINUS,             43
.equ TOK_STAR,              44
.equ TOK_SLASH,             45
.equ TOK_PERCENT,           46
.equ TOK_EQ,                47
.equ TOK_NEQ,               48
.equ TOK_LT,                49
.equ TOK_LE,                50
.equ TOK_GT,                51
.equ TOK_GE,                52
.equ TOK_AND,               53
.equ TOK_OR,                54
.equ TOK_BANG,              55
.equ TOK_DOTDOT,            56
.equ TOK_DOTDOTEQ,          57
.equ TOK_PLUSPLUS,          58
.equ TOK_MINUSMINUS,        59
.equ TOK_PLUSEQ,            60
.equ TOK_MINUSEQ,           61
.equ TOK_STAREQ,            62
.equ TOK_SLASHEQ,           63
.equ TOK_AMP,               64
.equ TOK_PIPE,              65
.equ TOK_CARET,             66
.equ TOK_TILDE,             67
.equ TOK_SHL,               68
.equ TOK_SHR,               69
.equ TOK_PERCENTEQ,         70
.equ TOK_AMPEQ,             71
.equ TOK_PIPEEQ,            72
.equ TOK_CARETEQ,           73
.equ TOK_SHLEQ,             74
.equ TOK_SHREQ,             75
.equ TOK_PLUS_WRAP,         76   # +%
.equ TOK_MINUS_WRAP,        77   # -%
.equ TOK_STAR_WRAP,         78   # *%
.equ TOK_PLUS_SAT,          79   # +|
.equ TOK_MINUS_SAT,         80   # -|
.equ TOK_STAR_SAT,          81   # *|
.equ TOK_SWITCH,            82
.equ TOK_CASE,              83
.equ TOK_DEFAULT,           84
.equ TOK_STRUCT,            85
.equ TOK_NULL,              86
.equ TOK_TRY,               87
.equ TOK_CATCH,             88
.equ TOK_QUESTION,          89   # ?
.equ TOK_QQ,                90   # ??
.equ TOK_TPL_STR,           91   # `plain template string`
.equ TOK_TPL_HEAD,          92   # `prefix${
.equ TOK_TPL_MID,           93   # }middle${
.equ TOK_TPL_TAIL,          94   # }suffix`
.equ TOK_FAT_ARROW,         95   # =>
.equ TOK_PIPE_GT,           96   # |>
.equ TOK_ASYNC,             98   # async (still referenced by compiler/project/lsp.s)

# --- Token Struct (32 bytes = 1 << 5) ---
.equ TOK_OFF_KIND,          0
.equ TOK_OFF_LINE,          4
.equ TOK_OFF_COL,           8
.equ TOK_OFF_LEN,           12
.equ TOK_OFF_PTR,           16
.equ TOK_OFF_IVAL,          24
.equ TOK_OFF_BINDING,       TOK_OFF_IVAL   # TOK_IDENT only in LSP mode: declaration token + 1, 0 unknown, -1 ambiguous
.equ TOK_SIZE,              32
.equ TOK_SHIFT,             5

# --- Type IDs ---
.equ TY_VOID,               0
.equ TY_I64,                1
.equ TY_BOOL,               2
.equ TY_STR,                3
.equ TY_PTR,                4    # legacy id; `ptr` now parses as i64
.equ TY_I8,                 5
.equ TY_I16,                6
.equ TY_I32,                7
.equ TY_U8,                 8
.equ TY_U16,                9
.equ TY_U32,                10
.equ TY_U64,                11
.equ TY_F32,                12
.equ TY_F64,                13
.equ TY_SB,                 16   # StringBuilder (24 bytes: ptr, len, cap; auto-freed)
.equ TY_VEC_BASE,           16   # Vec<T> = 16 + elem_ty (17..29, 24 bytes: ptr, len, cap; auto-freed)
.equ TY_VEC_AGG,            20   # Vec<Agg> = 20 | (elem_ty << 16) (struct/enum/fn/opt/res)
.equ TY_MAP,                30   # Map<K, V> = 30 | (K << 16) | (V << 24) (24 bytes: ptr, len, cap; auto-freed)
.equ TY_SET,                31   # Set<T>    = 31 | (T << 16) (24 bytes: ptr, len, cap; auto-freed)
.equ TY_NULL,               254
.equ TY_UNKNOWN,            255
# Composite types: low byte = base + element type id, bits 16..31 = array length
.equ TY_SLICE_BASE,         32   # readonly T[] read-only slice (pointer + length)
.equ TY_MSLICE_BASE,        48   # T[]          mutable slice
.equ TY_ARRAY_BASE,         64   # T[N]         fixed-size array stored inline
.equ TY_OPT_BASE,           80   # T?           optional scalar (81..93, 16B) or TY_OPT_AGG|(agg<<16)
.equ TY_OPT_AGG,            80   # Agg? = 80 | (inner_ty << 16) (8 + agg_size bytes: tag + val)
.equ TY_RES_BASE,           96   # Result<T, E> (96..127, up to 32 distinct instantiations)
.equ TY_STRUCT_BASE,        128  # struct types (128..191, up to 64 structs)
.equ TY_ENUM_BASE,          192  # enum types   (192..223, up to 32 enums)
.equ TY_FN_BASE,            224  # closure/fn types (224..253, up to 30 distinct signatures; 16B: fn_ptr+env_ptr)
# Keep the reference flag between the low-byte type and the 16-bit array length.
.equ VMETA_BYREF,           0x00008000 # g_var_meta for an aggregate parameter
.equ TY_TPARAM_FLAG,        0x40000000 # generic type parameter placeholder: bit30 | (wrap<<8) | idx(0..3)
.equ TY_FUTURE_FLAG,        0x20000000 # Future<T> = bit29 | T (async task handle returning T)

# --- Result Table Constants ---
.equ RES_MAX,               32
.equ RES_OFF_OK_TY,         0
.equ RES_OFF_ERR_TY,        4
.equ RES_OFF_PAY_SZ,        8
.equ RES_OFF_SIZE,          12   # 8 + max(8, agg_size(ok), agg_size(err))
.equ RES_SIZE,              16
.equ RES_SHIFT,             4

# --- Enum, Struct & Function Type Table Constants ---
.equ ENUM_MAX,              32
.equ FNTYPE_MAX,            30
.equ FNTYPE_OFF_NPARAMS,    0    # u32: 0..4
.equ FNTYPE_OFF_RET,        4    # u32: full 32-bit return type_id
.equ FNTYPE_OFF_PTYPES,     8    # 4 x u32 param type_ids (16 bytes)
.equ FNTYPE_OFF_FLAGS,      24   # u32: bit 0 = has generic TY_TPARAM_FLAG
.equ FNTYPE_SIZE,           32
.equ FNTYPE_SHIFT,          5
.equ CAP_MAX,               65536
.equ CAP_ENTRY_SIZE,        160  # { count(4), env_bytes(4), pad(8), var_ids[8](32), var_tys[8](32), offs[8](32), defs[8](32), spare(16) }
.equ FLAG_CLOSURE_EXPR,     1    # NODE_CLOSURE flag: B is single expression (not block)
.equ ENUM_OFF_NAME_PTR,     0
.equ ENUM_OFF_NAME_LEN,     8
.equ ENUM_OFF_DEF_TOK,      12
.equ ENUM_OFF_VSTART,       16
.equ ENUM_OFF_VCOUNT,       20
.equ ENUM_OFF_MAX_FIELDS,   24   # 0 = unit enum (scalar i64), 1..4 = tagged union
.equ ENUM_OFF_MOD,          28
.equ ENUM_SIZE,             32
.equ ENUM_SHIFT,            5

.equ EVAR_MAX,              16384
.equ EVAR_OFF_NAME_PTR,     0
.equ EVAR_OFF_NAME_LEN,     8
.equ EVAR_OFF_TAG,          12
.equ EVAR_OFF_NFIELDS,      16
.equ EVAR_OFF_FTYPES,       20   # 4 x u8 field types
.equ EVAR_OFF_DEF_TOK,      24
.equ EVAR_OFF_ENUM,         28
.equ EVAR_SIZE,             32
.equ EVAR_SHIFT,            5

.equ TRAIT_MAX,             64
.equ TRAIT_METH_MAX,        4096
.equ GFN_BOUND_MAX,         16384 # generic functions with trait bounds
.equ CALL_TARG_MAX,         65536 # calls written as f<T>(...)
.equ GSTRUCT_MAX,           256   # generic struct templates
.equ GSTRUCT_SHIFT,         10
.equ GSTRUCT_FIELDS,        120
.equ GSTRUCT_OFF_TOKS,      32    # u32[GSTRUCT_FIELDS]
.equ GSTRUCT_OFF_TYS,       512   # u32[GSTRUCT_FIELDS]
.equ GFN_MAX,               16384 # generic function templates
.equ GFN_INST_MAX,          65536 # cached instances of them
.equ NARROW_MAX,            4096  # null checks in force at one place
.equ NARROW_BITS,           64    # of these, the checks whose later writes are tracked one by one
.equ CAP_BOUND_MAX,         65536 # names bound inside one closure

.equ STRUCT_MAX,            64
.equ STRUCT_OFF_NAME_PTR,   0
.equ STRUCT_OFF_NAME_LEN,   8
.equ STRUCT_OFF_DEF_TOK,    12
.equ STRUCT_OFF_FSTART,     16
.equ STRUCT_OFF_FCOUNT,     20
.equ STRUCT_OFF_SIZE,       24   # byte size (aligned to max_align, or packed)
.equ STRUCT_OFF_FLAGS,      28   # bit 0 = packed, bits 8..15 = align, bits 16..31 = mod
.equ STRUCT_SIZE,           32
.equ STRUCT_SHIFT,          5

.equ SFIELD_MAX,            16384
.equ SFIELD_OFF_NAME_PTR,   0
.equ SFIELD_OFF_NAME_LEN,   8
.equ SFIELD_OFF_OFFSET,     12
.equ SFIELD_OFF_TYPE,       16
.equ SFIELD_OFF_DEF_TOK,    20
.equ SFIELD_OFF_STRUCT,     24
.equ SFIELD_SIZE,           32
.equ SFIELD_SHIFT,          5

# Offsets in a backend_defer_frame. Zero unwinds the entire chain.
.equ DEFER_EXIT_RETURN,     0
.equ DEFER_EXIT_LOOP,       16
.equ DEFER_EXIT_CATCH,      24

# --- Node Flags ---
.equ FLAG_MUT,              1
.equ FLAG_UNSAFE,           2
.equ FLAG_DEFER,            4    # NODE_BLOCK cleanup before semantic lowering
.equ FLAG_DEFER_SCOPE,      8    # NODE_BLOCK whose NEXT holds its cleanup
.equ FLAG_CONST,            4
.equ FLAG_EXPORT,           8
.equ FLAG_PARAM,            16
.equ FLAG_TRE_RET,          32   # return stmt converted to tail-recursion loop jump
.equ FLAG_PAR_LOOP,         64   # provably pure parallel for..of reduction loop
.equ FLAG_PAR_MOD,          128  # parallel reduction uses `(acc + x) % C`
.equ FLAG_EXTERN,           256  # extern "C" foreign function declaration (no body)
.equ FLAG_LIT,              512  # NODE_INT written as a literal in source (adapts to context type)
.equ FLAG_LIT_BIG,          1024 # literal value >= 2^63 (only fits u64)
.equ FLAG_LIT_NEGBIG,       2048 # negated literal below i64.MIN (always out of range)
.equ FLAG_ARR_REPEAT,       4096 # NODE_ARRAY_LIT written as [value; count]
.equ FLAG_FN_HAS_ARR,       4096 # FnSym flag: function has array or slice variables
.equ FLAG_FN_SLICE_PARAMS,  8192 # FnSym flag: some parameter is a slice (passed as pointer + length)
.equ FLAG_FN_PAR_SLICE_DC,  16384 # FnSym flag: pure divide-and-conquer slice recursion
.equ FLAG_PAR_ACCEPT,       16384 # NODE_WHILE flag: pure infinite net.tcpAccept server loop
.equ FLAG_FN_SRET,          32768 # FnSym flag: returns aggregate via hidden first pointer param
.equ FLAG_EXPORT_C,         65536 # FnSym flag: export "C" function (System V xmm float params/return)
.equ FLAG_FN_ADDR_TAKEN,    4194304 # a local address escapes through addrOf
.equ FLAG_FN_ASYNC,         2097152 # FnSym flag: async function (returns Future<T>)
.equ FLAG_FN_STR_INDEX,     262144 # string subscript or loop length read
.equ FLAG_TEST,             131072 # FnSym/NODE_FN flag: @test unit test function
.equ FLAG_GENERIC,          524288 # NODE_FN flag: generic function template (monomorphized on call)
.equ FLAG_FN_CHECKED,       1048576 # FnSym flag: synthesized lambda already Pass-2 checked
.equ FN_MUT_SHIFT,          24    # FnSym flags bits 24..31: mut-param bitmask for params 0..7
.equ FLAG_UNWRAP_OPT,       16384 # NODE_IDENT flag: narrowed T? variable (load [ptr + 8])
.equ FLAG_CASE_ENUM,        1     # NODE_CASE flag: enum variant pattern (vs scalar literal)
.equ FLAG_STRUCT_PACKED,    1     # StructSym flag: @packed (1-byte field alignment)

# --- AST Node Kinds ---
.equ NODE_PROGRAM,          1
.equ NODE_DIRECTIVE,        2
.equ NODE_FN,               3    # D = DLL name token pointer for named externs, otherwise 0
.equ NODE_PARAM,            4    # A = default literal node index + 1, or 0 for a required parameter
.equ NODE_BLOCK,            5
.equ NODE_LET,              6
.equ NODE_ASSIGN,           7
.equ NODE_RETURN,           8
.equ NODE_IF,               9
.equ NODE_WHILE,            10
.equ NODE_EXPR_STMT,        11
.equ NODE_FOR,              12
.equ NODE_FOR_RANGE,        13
.equ NODE_BREAK,            14
.equ NODE_CONTINUE,         15
.equ NODE_FOR_EACH,         16   # TOK = loop var, A = NODE_IDENT array/slice, C = body, D(high 32) = hidden index var id
.equ NODE_SWITCH,           17   # A = scrutinee expr, B = NODE_CASE list, C = default block/-1, SYM = scrut var, AUX = type
.equ NODE_CASE,             18   # A = scalar lit/-1, B = binding ident list/-1, C = body block, D = qual tok/-1, EXTRA = tag
.equ NODE_TRY,              19   # TOK = catch var tok, A = try block, B = catch block, SYM = catch var_id, TYPE = err_ty
.equ NODE_INT,              20
.equ NODE_STR,              21
.equ NODE_BOOL,             22
.equ NODE_IDENT,            23   # D (low 32): mutable borrow count at Vec evaluation
.equ NODE_UNARY,            24
.equ NODE_BINARY,           25
.equ NODE_CALL,             26
.equ NODE_CAST,             27   # A = expr, EXTRA = target type
.equ NODE_INDEX,            28   # TOK = array ident, A = index expr, SYM = var id, AUX = array/slice type
.equ NODE_INDEX_ASSIGN,     29   # TOK = array ident, A = index expr, B = rhs, EXTRA = TOK_ASSIGN or binary op
.equ NODE_LEN,              30   # TOK = array ident: `xs.len()`
.equ NODE_ARRAY_LIT,        31   # A = first element (linked by NEXT) or repeated value, EXTRA = count
.equ NODE_FLOAT,            32   # A = IEEE-754 f64 (or f32 low 32 bits) raw bits
.equ NODE_ENUM_VAL,         33   # A = payload args/-1, D = argc, EXTRA = tag, AUX = ev_idx, SYM = temp slot var_id
.equ NODE_STRUCT_LIT,       34   # A = NODE_FIELD_INIT list/-1, D = count, TYPE = TY_STRUCT_BASE+sid, SYM = temp slot
.equ NODE_FIELD,            35   # TOK = field name, A = base expr, EXTRA = field byte off, TYPE = field type
.equ NODE_FIELD_ASSIGN,     36   # TOK = field name, A = base expr, B = rhs, EXTRA = op, AUX = field off, TYPE = field type
.equ NODE_FIELD_INIT,       37   # TOK = field name, A = val expr, EXTRA = field byte off, TYPE = field type
.equ NODE_NULL,             38   # TYPE = TY_NULL or TY_OPT_BASE+T, SYM = temp slot var_id
.equ NODE_OPT_WRAP,         39   # A = inner scalar expr, TYPE = TY_OPT_BASE+T, SYM = temp slot var_id
.equ NODE_COALESCE,         40   # A = opt expr, B = fallback expr, TYPE = T or T?, SYM = opt ptr var_id
.equ NODE_RES_OK,           41   # A = ok value expr, TYPE = TY_RES_BASE+rid, SYM = temp slot var_id
.equ NODE_RES_ERR,          42   # A = err value expr, TYPE = TY_RES_BASE+rid, SYM = temp slot var_id
.equ NODE_TRY_OP,           43   # A = Result expr, TYPE = ok_ty, AUX = err_ty, EXTRA = res_ty, SYM = 0(fn)/1(try)
.equ NODE_OPT_UNWRAP,       44   # SYM = narrowed T? var_id, TYPE = inner T (loads [opt_ptr + 8])
.equ NODE_METHOD,           45   # TOK = method tok, A = receiver expr, B = arg list/-1, EXTRA = argc, SYM = BUILTIN_*
.equ NODE_CLOSURE,          46   # A=params/-1, B=body, C=ret_ty, D=temp slot var_id, EXTRA=nparams, SYM=fn_idx, AUX=cap_id+1
.equ NODE_CALL_IND,         47   # A=callee expr, B=arg list/-1, C=fn_ty, D=sret temp slot, EXTRA=argc
.equ NODE_CAP_LOAD,         48   # EXTRA=byte offset in __env (param 0), TYPE=captured type
.equ NODE_MATCH,            49   # A=scrutinee, B=NODE_CASE list (C=arm expr), C=default expr/-1, D=res temp slot, SYM=scrut var, AUX=scrut ty, TYPE=res ty
.equ NODE_AWAIT,            50   # A=future expr, TYPE=unwrapped T, EXTRA=1 if fused direct call else 0
.equ NODE_SLICE_EXPR,       51   # A=base expr, B=start expr, C=end expr, AUX=base_ty, TYPE=slice_ty

# --- Node Struct (64 bytes = 1 << 6) ---
.equ NODE_OFF_KIND,         0
.equ NODE_OFF_FLAGS,        4
.equ NODE_OFF_TOK,          8
.equ NODE_OFF_TYPE,         12
.equ NODE_OFF_A,            16
.equ NODE_OFF_B,            24
.equ NODE_OFF_C,            32
.equ NODE_OFF_D,            40
.equ NODE_OFF_NEXT,         48
.equ NODE_OFF_EXTRA,        52
.equ NODE_OFF_SYM,          56
.equ NODE_OFF_AUX,          60
.equ NODE_SIZE,             64
.equ NODE_SHIFT,            6

# --- Function Symbol Struct (64 bytes = 1 << 6) ---
.equ FN_OFF_NAME_PTR,       0
.equ FN_OFF_NAME_LEN,       8
.equ FN_OFF_DEF_TOK,        12
.equ FN_OFF_NODE,           16
.equ FN_OFF_RET_TYPE,       20
.equ FN_OFF_NPARAMS,        24
.equ FN_OFF_FLAGS,          28
.equ FN_OFF_PTYPES,         32   # 8 bytes: 1 byte per param type (max 8 params)
.equ FN_OFF_CODE_OFF,       40
.equ FN_OFF_FRAME,          44
.equ FN_OFF_VMETA,          48   # u32: index of this function's entries in g_var_meta
.equ FN_OFF_MOD,            52   # u16: source file (module) the function is defined in
.equ FN_OFF_NVARS,          56   # u16: total unique var_ids in function
.equ FN_OFF_IS_LEAF,        58   # u8:  x86-64 leaf register allocation is allowed
.equ FN_OFF_TRE_KIND,       59   # u8:  0=none, 1=direct tail rec, 2=additive tail rec
.equ FN_OFF_IS_PURE,        60   # u8:  1 if side-effect-free (safe for parallel loops)
.equ FN_OFF_LOOP_CTX,       61   # u8:  1 if (transitively) called repeatedly (from a loop or recursion)
.equ FN_OFF_SELF_REC,       62   # u8:  1 if the function calls itself
.equ FN_SIZE,               64
.equ FN_SHIFT,              6

# --- Variable Symbol Struct (64 bytes = 1 << 6) ---
.equ VAR_OFF_NAME_PTR,      0
.equ VAR_OFF_NAME_LEN,      8
.equ VAR_OFF_DEF_TOK,       12
.equ VAR_OFF_TYPE,          16
.equ VAR_OFF_FLAGS,         20
.equ VAR_OFF_SCOPE,         24
.equ VAR_OFF_STACKOFF,      28
.equ VAR_OFF_OWNER_FN,      32
.equ VAR_OFF_VEC_BORROWS,   36   # u32: mutable Vec arguments checked for this binding
.equ VAR_OFF_ID,            40   # u32: unique monotonic per-function var_id (0..nvars-1)
.equ VAR_SIZE,              64
.equ VAR_SHIFT,             6

# --- Patch Struct (16 bytes = 1 << 4) ---
.equ PATCH_OFF_CODE,        0
.equ PATCH_OFF_KIND,        4
.equ PATCH_OFF_TARGET,      8
.equ PATCH_OFF_EXTRA,       12
.equ PATCH_SIZE,            16
.equ PATCH_SHIFT,           4

.equ PATCH_CALL_FN,         1
.equ PATCH_RODATA,          2
.equ PATCH_HELPER,          3
.equ PATCH_TRAP_MOD,        4    # call to the trap entry of module <target> (more than one file)
.equ PATCH_EXTERN,          5    # ELF64 .o R_X86_64_PLT32 relocation to extern fn_idx
.equ PATCH_DATA,            6    # UEFI .data section RIP-relative reference
.equ PATCH_BSS,             7    # Writable RW .bss base address (e.g. 64 KiB net recv ring)
.equ PATCH_IAT,             8    # Windows PE32+ .idata IAT slot (target = WIN_IAT_*)

# Let a publisher rename or replace a file while a reader holds the old snapshot.
.equ .Lwin_read_share, 5    # FILE_SHARE_READ | FILE_SHARE_DELETE

# --- Windows PE32+ kernel32.dll IAT Slot Indices ---
.equ WIN_IAT_EXIT_PROCESS,  0
.equ WIN_IAT_GET_STD_HANDLE,1
.equ WIN_IAT_WRITE_FILE,    2
.equ WIN_IAT_CREATE_FILE_A, 3
.equ WIN_IAT_READ_FILE,     4
.equ WIN_IAT_CLOSE_HANDLE,  5
.equ WIN_IAT_GET_FILE_SIZE, 6
.equ WIN_IAT_GET_FILE_ATTR, 7
.equ WIN_IAT_DELETE_FILE_A, 8
.equ WIN_IAT_GET_CMD_LINE_A,9
.equ WIN_IAT_GET_ENV_VAR_A, 10
.equ WIN_IAT_GET_TICK_CNT64,11
.equ WIN_IAT_GET_LAST_ERROR,12
.equ WIN_IAT_VIRTUAL_ALLOC, 13
.equ WIN_IAT_VIRTUAL_FREE,  14
# Extended kernel32.dll imports shared with PE32
.equ WIN_IAT_CREATE_DIR_A,  15
.equ WIN_IAT_REMOVE_DIR_A,  16
.equ WIN_IAT_MOVE_FILE_A,   17
.equ WIN_IAT_FIND_FIRST_A,  18
.equ WIN_IAT_FIND_NEXT_A,   19
.equ WIN_IAT_FIND_CLOSE,    20
.equ WIN_IAT_GET_CUR_PID,   21
.equ WIN_IAT_SLEEP,         22
.equ WIN_IAT_GET_CUR_DIR_A, 23
.equ WIN_IAT_SET_CUR_DIR_A, 24
.equ WIN_IAT_CREATE_PROC_A, 25
.equ WIN_IAT_WAIT_SINGLE,   26
.equ WIN_IAT_GET_EXIT_CODE, 27
.equ WIN_IAT_CREATE_PIPE,   28
.equ WIN_IAT_SET_HANDLE_INF,29
.equ WIN_IAT_PE32_GET_FILE_ATTR_EX, 30  # PE32 only
.equ WIN_IAT_PE32_CNT,      31
.equ WIN_IAT_GET_CMD_LINE_W,30
.equ WIN_IAT_WIDE_TO_UTF8,  31
.equ WIN_IAT_UTF8_TO_WIDE,    32
.equ WIN_IAT_CREATE_FILE_W,   33
.equ WIN_IAT_GET_FILE_ATTR_W, 34
.equ WIN_IAT_DELETE_FILE_W,   35
.equ WIN_IAT_CREATE_DIR_W,    36
.equ WIN_IAT_REMOVE_DIR_W,    37
.equ WIN_IAT_MOVE_FILE_W,     38
.equ WIN_IAT_FIND_FIRST_W,    39
.equ WIN_IAT_FIND_NEXT_W,     40
.equ WIN_IAT_GET_CUR_DIR_W,   41
.equ WIN_IAT_SET_CUR_DIR_W,   42
.equ WIN_IAT_CREATE_THREAD,   43
.equ WIN_IAT_CREATE_EVENT_A,  44
.equ WIN_IAT_SET_EVENT,       45
.equ WIN_IAT_RESET_EVENT,     46
.equ WIN_IAT_GET_ENV_VAR_W,   47
.equ WIN_IAT_CREATE_PROC_W,   48
.equ WIN_IAT_SET_CONSOLE_CP,  49
.equ WIN_IAT_PERF_COUNTER,    50
.equ WIN_IAT_PERF_FREQUENCY,  51
.equ WIN_IAT_K32_WIN64_CNT, 52
# The maximum number of tokens is reached with alternating letters and spaces.
.equ WIN_ARGS_SLOTS,        16385
.equ WIN_ARGS_BYTES,        32768 * 3
.equ WIN_ARGS_TEXT,         64 + WIN_ARGS_SLOTS * 8
# Winsock follows the kernel32 terminator when "net" is imported.
.equ WIN_IAT_WSA_STARTUP,   53
.equ WIN_IAT_SOCKET,        54
.equ WIN_IAT_BIND,          55
.equ WIN_IAT_LISTEN,        56
.equ WIN_IAT_ACCEPT,        57
.equ WIN_IAT_CONNECT,       58
.equ WIN_IAT_SEND,          59
.equ WIN_IAT_RECV,          60
.equ WIN_IAT_CLOSESOCKET,   61
.equ WIN_IAT_SENDTO,        62
.equ WIN_IAT_RECVFROM,      63
.equ WIN_IAT_SETSOCKOPT,    64
.equ WIN_IAT_WSA_POLL,      65
.equ WIN_IAT_WS2_COUNT,     13

# --- UEFI .data Section Offsets (relative to .data start) ---
.equ UEFI_DATA_IMGH,        0       # EFI_HANDLE ImageHandle
.equ UEFI_DATA_SYSTAB,      8       # EFI_SYSTEM_TABLE *SystemTable
.equ UEFI_DATA_CONOUT,      16      # EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *ConOut
.equ UEFI_DATA_RSP,         24      # saved rsp/sp inside efi_entry (for clean trap exit)
.equ UEFI_DATA_EXITED,      32      # non-zero once ExitBootServices succeeded
.equ UEFI_DATA_GOP,         40      # cached EFI_GRAPHICS_OUTPUT_PROTOCOL *
.equ UEFI_DATA_ARENA_HEAD,  48      # pointer to string arena header (freed on normal UEFI exit)
.equ UEFI_DATA_TRY_ALLOC,   56      # non-zero during fallible UEFI string alloc (return 0 on OOM)
.equ UEFI_DATA_VENDOR,      64      # 128-byte UTF-8 FirmwareVendor cache (NUL-terminated)
.equ UEFI_DATA_SIZE,        256     # virtual size of .data section

# --- Helper IDs & Bitmasks ---
.equ HELPER_PRINT_STR,      0
.equ HELPER_PRINT_NL,       1
.equ HELPER_PRINT_I64,      2
.equ HELPER_MEM_READ,       3
.equ HELPER_PAR_FOR,        5
.equ HELPER_PAR_BINREC,     6
.equ HELPER_PRINT_BOOL,     7
.equ HELPER_PRINT_U64,      8
.equ HELPER_TRAP,           9
.equ HELPER_UEFI_WRITE,     10
.equ HELPER_STR_EQ,         11
.equ HELPER_NET_PARSE_IPV4, 12
.equ HELPER_NET_TCP_LISTEN, 13
.equ HELPER_NET_TCP_ACCEPT, 14
.equ HELPER_NET_TCP_CONNECT,15
.equ HELPER_NET_SEND,       16
.equ HELPER_NET_RECV,       17
.equ HELPER_NET_CLOSE,      18
.equ HELPER_NET_UDP_BIND,   19
.equ HELPER_NET_UDP_SENDTO, 20
.equ HELPER_PAR_SLICE_DC,   21
.equ HELPER_PAR_ACCEPT,     22
.equ HELPER_PRINT_F64,      23
.equ HELPER_PANIC,          24
.equ HELPER_STR_ALLOC,      25
.equ HELPER_STR_LEN,        26
.equ HELPER_STR_CONCAT,     27
.equ HELPER_STR_SLICE,      28
.equ HELPER_STR_STARTS,     29
.equ HELPER_STR_ENDS,       30
.equ HELPER_STR_INDEX_OF,   31
.equ HELPER_I64_TO_STR,     32
.equ HELPER_U64_TO_STR,     33
.equ HELPER_F64_TO_STR,     34
.equ HELPER_STR_PARSE_INT,  35
.equ HELPER_FS_READ_FILE,   36
.equ HELPER_FS_WRITE_FILE,  37
.equ HELPER_FS_EXISTS,      38
.equ HELPER_FS_REMOVE,      39
.equ HELPER_OS_ARGC,        40
.equ HELPER_OS_ARG,         41
.equ HELPER_OS_ENV,         42
.equ HELPER_OS_NOW_MS,      43
.equ HELPER_OS_EXIT,        44
.equ HELPER_WIN_WRITE,      45
.equ HELPER_VEC_GROW,       46
.equ HELPER_VEC_FREE,       47
.equ HELPER_VEC_PUSH,       48
.equ HELPER_VEC_POP,        49
.equ HELPER_SB_APPEND,      50
.equ HELPER_SB_APPEND_BYTE, 51
.equ HELPER_SB_APPEND_INT,  52
.equ HELPER_SB_TO_STR,      53
.equ HELPER_STR_SPLIT,      54
.equ HELPER_FS_READ_LINE,   55
.equ HELPER_VEC_CLONE,      56
.equ HELPER_MAP_SET,        57
.equ HELPER_MAP_GET,        58
.equ HELPER_MAP_REMOVE,     59
.equ HELPER_STR_TRIM,       60
.equ HELPER_STR_REPLACE,    61
.equ HELPER_STR_CASE,       62
.equ HELPER_FS_RAW_IO,      63
# Extended helper slots (tracked in g_used_helpers2)
.equ HELPER_UEFI_VENDOR,    64
.equ HELPER_UEFI_MEM,       65
.equ HELPER_UEFI_CONCTL,    66
.equ HELPER_UEFI_KEY,       67
.equ HELPER_UEFI_STALL,     68
.equ HELPER_UEFI_RESET,     69
.equ HELPER_UEFI_FS,        70
.equ HELPER_UEFI_BOOT,      71
.equ HELPER_UEFI_GOP,       72
.equ HELPER_UEFI_SYS,       73
.equ HELPER_UEFI_TIME,      74
.equ HELPER_UEFI_BLT,       75
.equ HELPER_FS_PATH_OP,     76
.equ HELPER_FS_STAT_OP,     77
.equ HELPER_FS_LIST_DIR,    78
.equ HELPER_OS_MISC,        79
.equ HELPER_OS_EXEC,        80
.equ HELPER_TCP_READ,       81
.equ HELPER_STR_SCOPE,      82
.equ HELPER_SYNC_OP,        83
.equ HELPER_NET_EPOLL,      84
.equ HELPER_NET_WAIT,       85
.equ HELPER_NET_COPY_BYTES, 86
.equ HELPER_NET_FIND_HDR,   87
.equ HELPER_NET_EQ_BYTES,   88
.equ HELPER_NET_UDP_BATCH,  89
.equ HELPER_MATH_OP,        90
.equ HELPER_JSON_OP,        91
.equ HELPER_REGEX_OP,       92
.equ HELPER_STR_EXT,        93
.equ HELPER_VEC_SORT,       94
.equ HELPER_SUM_PREFIX,     95
.equ HELPER_STDLIB_EXT,     96
.equ HELPER_UEFI_FS_RW,     97
.equ HELPER_UEFI_VAR,       98
.equ HELPER_PROD_EXT,       99
.equ HELPER_STR_EVAC,       100
.equ HELPER_LIBC_EXT,       101            # startup for C library builtins
.equ HELPER_UEFI_TRY_ALLOC, 102            # fallible UEFI string-arena alloc (returns 0 on OOM)
.equ HBIT2_UEFI_VENDOR,     1
.equ HBIT2_UEFI_MEM,        2
.equ HBIT2_UEFI_CONCTL,     4
.equ HBIT2_UEFI_KEY,        8
.equ HBIT2_UEFI_STALL,      16
.equ HBIT2_UEFI_RESET,      32
.equ HBIT2_UEFI_FS,         64
.equ HBIT2_UEFI_BOOT,       128
.equ HBIT2_UEFI_GOP,        256
.equ HBIT2_UEFI_SYS,        512
.equ HBIT2_UEFI_TIME,       1024
.equ HBIT2_UEFI_BLT,        2048
.equ HBIT2_FS_PATH_OP,      4096
.equ HBIT2_FS_STAT_OP,      8192
.equ HBIT2_FS_LIST_DIR,     16384
.equ HBIT2_OS_MISC,         32768
.equ HBIT2_OS_EXEC,         65536
.equ HBIT2_TCP_READ,        131072
.equ HBIT2_STR_SCOPE,       262144
.equ HBIT2_SYNC_OP,         524288
.equ HBIT2_NET_EPOLL,       1048576
.equ HBIT2_NET_WAIT,        2097152
.equ HBIT2_NET_RECV_BYTES,  4194304        # bit 22: Windows IAT flag only (no HELPER_* id; shifts >=86 by +1)
.equ HBIT2_NET_COPY_BYTES,  8388608
.equ HBIT2_NET_FIND_HDR,    16777216
.equ HBIT2_NET_EQ_BYTES,    33554432
.equ HBIT2_NET_UDP_BATCH,   67108864
.equ HBIT2_MATH_OP,         134217728
.equ HBIT2_JSON_OP,         268435456
.equ HBIT2_REGEX_OP,        536870912
.equ HBIT2_STR_EXT,         1073741824
.equ HBIT2_VEC_SORT,        2147483648
.equ SUM_PREFIX_BIT,        32             # bit index in g_used_helpers2 for bt/bts
.equ STDLIB_EXT_BIT,        33             # bit index in g_used_helpers2 for bt/bts
.equ UEFI_FS_RW_BIT,        34             # bit index in g_used_helpers2 for bt/bts
.equ UEFI_VAR_BIT,          35             # bit index in g_used_helpers2 for bt/bts
.equ PROD_EXT_BIT,          36             # bit index in g_used_helpers2 for HELPER_PROD_EXT
.equ STR_EVAC_BIT,          37             # bit index in g_used_helpers2 for HELPER_STR_EVAC

# Guard masks that 32-bit and RISC-V back ends compute as 1 << (id - 64) (#781)
.if HBIT2_FS_PATH_OP - (1 << (HELPER_FS_PATH_OP - 64))
    .error "HBIT2_FS_PATH_OP does not match HELPER_FS_PATH_OP"
.endif
.if HBIT2_FS_STAT_OP - (1 << (HELPER_FS_STAT_OP - 64))
    .error "HBIT2_FS_STAT_OP does not match HELPER_FS_STAT_OP"
.endif
.if HBIT2_OS_MISC - (1 << (HELPER_OS_MISC - 64))
    .error "HBIT2_OS_MISC does not match HELPER_OS_MISC"
.endif
.if HBIT2_OS_EXEC - (1 << (HELPER_OS_EXEC - 64))
    .error "HBIT2_OS_EXEC does not match HELPER_OS_EXEC"
.endif
.if HBIT2_STR_SCOPE - (1 << (HELPER_STR_SCOPE - 64))
    .error "HBIT2_STR_SCOPE does not match HELPER_STR_SCOPE"
.endif

.equ HBIT_PRINT_STR,        1
.equ HBIT_PRINT_NL,         2
.equ HBIT_PRINT_I64,        4
.equ HBIT_PAR_FOR,          32
.equ HBIT_PAR_BINREC,       64
.equ HBIT_PRINT_BOOL,       128
.equ HBIT_PRINT_U64,        256
.equ HBIT_TRAP,             512
.equ HBIT_UEFI_WRITE,       1024
.equ HBIT_STR_EQ,           2048
.equ HBIT_NET_PARSE_IPV4,   4096
.equ HBIT_NET_TCP_LISTEN,   8192
.equ HBIT_NET_TCP_ACCEPT,   16384
.equ HBIT_NET_TCP_CONNECT,  32768
.equ HBIT_NET_SEND,         65536
.equ HBIT_NET_RECV,         131072
.equ HBIT_NET_CLOSE,        262144
.equ HBIT_NET_UDP_BIND,     524288
.equ HBIT_NET_UDP_SENDTO,   1048576
.equ HBIT_PAR_SLICE_DC,     2097152
.equ HBIT_PAR_ACCEPT,       4194304
.equ HBIT_PRINT_F64,        8388608
.equ HBIT_PANIC,            16777216
.equ HBIT_STR_ALLOC,        33554432
.equ HBIT_STR_CONCAT,       134217728
.equ HBIT_STR_SLICE,        268435456
.equ HBIT_STR_STARTS,       536870912
.equ HBIT_STR_ENDS,         1073741824

# --- Runtime trap kinds (passed to the trap helper in esi) ---
.equ TRAP_OVERFLOW,         1
.equ TRAP_INDEX,            2
.equ TRAP_DIV0,             3
.equ TRAP_SHIFT,            4
.equ TRAP_STUB_LEN,         10   # bytes emitted by cg_emit_trap
# The trap helper gets one packed code in edi: col (bits 0-11), line (12-28),
# --release flag (29, r8 = function name, line/col are the function's), kind - 1 (30-31)
.equ TRAP_LINE_MAX,         0x1FFFF
.equ TRAP_REL_FLAG,         0x20000000
.equ TRAP_KIND_SHIFT,       30

# --- Targets ---
.equ TARGET_X86_64,         0
.equ TARGET_MBR,            1
.equ TARGET_UEFI,           2
.equ TARGET_KERNEL,         3
.equ TARGET_ARM_CM,         4
.equ TARGET_RISCV32,        5
.equ TARGET_RISCV64,        6
.equ TARGET_XTENSA,         7
.equ TARGET_OBJ,            8    # Hosted Linux x86_64 relocatable ELF64 .o (for C/lib linking)
.equ TARGET_MACOS_X64,      9    # macOS x86_64 Mach-O 64-bit (ad-hoc signed)
.equ TARGET_MACOS_ARM64,    10   # macOS ARM64 (Apple Silicon) Mach-O 64-bit (ad-hoc signed)
.equ TARGET_LINUX_ARM64,    11   # Linux ARM64 (AArch64) static ELF64
.equ TARGET_WINDOWS_X64,    12   # Windows x86_64 Console PE32+ (.exe) with kernel32.dll IAT
.equ TARGET_LINUX_X86,      13   # Linux x86 32-bit (i386) static ELF32
.equ TARGET_WINDOWS_X86,    14   # Windows x86 32-bit (i386) Console PE32 (.exe) with kernel32.dll IAT
.equ TARGET_LINUX_ARM32,    15   # Linux ARM 32-bit (ARMv7-A EABI) static ELF32
.equ TARGET_UEFI_ARM64,     16   # UEFI AArch64 (ARM64) PE32+ (.efi)
.equ TARGET_WINDOWS_ARM64,  17   # Windows ARM64 (AArch64) Console PE32+ (.exe) with kernel32.dll IAT
.equ TARGET_WINDOWS_ARM32,  18   # Windows ARM32 (ARMNT Thumb-2) Console PE32 (.exe) with kernel32.dll IAT

.equ TARGET_KERNEL_C,       19   # Freestanding GNU C for the target kernel toolchain
.equ TARGET_FREEBSD_X64,    20   # FreeBSD x86_64 (amd64) static ELF64 (EI_OSABI=9)
.equ TARGET_FREEBSD_ARM64,  21   # FreeBSD ARM64 (aarch64) static ELF64 (EI_OSABI=9)
.equ TARGET_ESP32S3_C,      22   # ESP-IDF component via Xtensa GCC

# Keep ELF load segments separate on all Linux ARM64 kernels (4, 16 or 64 KiB).
.equ LINUX_ARM64_ELF_ALIGN, 65536

# --- Binary Format Layout Constants (shared by format writers & ARM64 patcher, #821) ---
.equ ELF_BASE_VADDR,        0x400000
.equ ELF_HDR_TOTAL,         120             # 64 (Ehdr) + 56 (Phdr)
.equ ELF_PHDR_SIZE,         56
.equ ELF_HDR_TOTAL_BSS,     176             # 64 (Ehdr) + 2 * 56 (Phdr)
.equ MACHO_CODE_OFF,        0x280           # 32B header + 600B load commands, padded to 16B
.equ MACHO_DATA_CMD_PAD,    0x40            # extra padding when __DATA segment command is added
.equ MACHO_CODE_OFF_DATA,   0x2C0           # MACHO_CODE_OFF + MACHO_DATA_CMD_PAD
.equ MACHO_BASE_VA,         0x100000000
.equ MACHO_BASE_VADDR,      0x100000000
.equ PE_TEXT_RVA,           0x1000

# --- Builtin Function IDs (stored in NODE_OFF_SYM, above every function number) ---
.equ BUILTIN_BASE,          0x100000
.equ BUILTIN_PRINT,         0x100001
.equ BUILTIN_PRINTLN,       0x100002
.equ BUILTIN_MEM_READ,      0x100003
.equ BUILTIN_MEM_WRITE,     0x100004
.equ BUILTIN_MEM_READ8,     0x100005
.equ BUILTIN_MEM_READ16,    0x100006
.equ BUILTIN_MEM_READ32,    0x100007
.equ BUILTIN_MEM_WRITE8,    0x100008
.equ BUILTIN_MEM_WRITE16,   0x100009
.equ BUILTIN_MEM_WRITE32,   0x10000A
.equ BUILTIN_STR_EQ,        0x10000B
.equ BUILTIN_NET_TCP_LISTEN,0x10000C
.equ BUILTIN_NET_TCP_ACCEPT,0x10000D
.equ BUILTIN_NET_TCP_CONNECT,0x10000E
.equ BUILTIN_NET_SEND,      0x10000F
.equ BUILTIN_NET_RECV,      0x100010
.equ BUILTIN_NET_CLOSE,     0x100011
.equ BUILTIN_NET_UDP_BIND,  0x100012
.equ BUILTIN_NET_UDP_SENDTO,0x100013
.equ BUILTIN_NET_UDP_RECV,  0x100014
.equ BUILTIN_PANIC,         0x100015
.equ BUILTIN_STR_LEN,       0x100016
.equ BUILTIN_STR_SLICE,     0x100017
.equ BUILTIN_STR_STARTS,    0x100018
.equ BUILTIN_STR_ENDS,      0x100019
.equ BUILTIN_STR_CONTAINS,  0x10001A
.equ BUILTIN_STR_INDEX_OF,  0x10001B
.equ BUILTIN_TO_STRING,     0x10001C
.equ BUILTIN_INT_PARSE,     0x10001D
.equ BUILTIN_FS_READ_FILE,  0x10001E
.equ BUILTIN_FS_WRITE_FILE, 0x10001F
.equ BUILTIN_FS_EXISTS,     0x100020
.equ BUILTIN_FS_REMOVE,     0x100021
.equ BUILTIN_OS_ARGC,       0x100022
.equ BUILTIN_OS_ARG,        0x100023
.equ BUILTIN_OS_ENV,        0x100024
.equ BUILTIN_OS_NOW_MS,     0x100025
.equ BUILTIN_OS_EXIT,       0x100026
.equ BUILTIN_ADDR_OF,       0x100027
.equ BUILTIN_FN_PTR,        0x100028
.equ BUILTIN_VEC_NEW,       0x100029
.equ BUILTIN_VEC_PUSH,      0x10002A
.equ BUILTIN_VEC_POP,       0x10002B
.equ BUILTIN_VEC_LEN,       0x10002C
.equ BUILTIN_VEC_CAP,       0x10002D
.equ BUILTIN_VEC_IS_EMPTY,  0x10002E
.equ BUILTIN_VEC_CLEAR,     0x10002F
.equ BUILTIN_SB_NEW,        0x100030
.equ BUILTIN_SB_APPEND,     0x100031
.equ BUILTIN_SB_APPEND_BYTE,0x100032
.equ BUILTIN_SB_APPEND_INT, 0x100033
.equ BUILTIN_SB_CLEAR,      0x100034
.equ BUILTIN_SB_TO_STR,     0x100035
.equ BUILTIN_STR_SPLIT,     0x100036
.equ BUILTIN_FS_READ_LINE,  0x100037
.equ BUILTIN_ASSERT,        0x100038
.equ BUILTIN_INB,           0x100039
.equ BUILTIN_OUTB,          0x10003A
.equ BUILTIN_MAP_SET,       0x10003B
.equ BUILTIN_MAP_GET,       0x10003C
.equ BUILTIN_MAP_HAS,       0x10003D
.equ BUILTIN_MAP_REMOVE,    0x10003E
.equ BUILTIN_MAP_CLEAR,     0x10003F
.equ BUILTIN_SET_ADD,       0x100040
.equ BUILTIN_STR_TRIM,      0x100041
.equ BUILTIN_STR_REPLACE,   0x100042
.equ BUILTIN_STR_UPPER,     0x100043
.equ BUILTIN_STR_LOWER,     0x100044
.equ BUILTIN_ASM,           0x100045
.equ BUILTIN_FS_READ_BYTES, 0x100046
.equ BUILTIN_FS_WRITE_BYTES,0x100047
.equ BUILTIN_FS_REPLACE_BYTES, 0x100181
.equ BUILTIN_FS_WRITE_EXEC, 0x100048
.equ BUILTIN_OS_ARG_STR,    0x100049
.equ BUILTIN_UEFI_ARCH,     0x10004A
.equ BUILTIN_UEFI_VENDOR,   0x10004B
.equ BUILTIN_UEFI_SPEC_MAJ, 0x10004C
.equ BUILTIN_UEFI_SPEC_MIN, 0x10004D
.equ BUILTIN_UEFI_FW_REV,   0x10004E
.equ BUILTIN_UEFI_MEM_BYTES,0x10004F
.equ BUILTIN_UEFI_SYSTAB,   0x100050
.equ BUILTIN_UEFI_IMGH,     0x100051
.equ BUILTIN_UEFI_CLEAR,    0x100052
.equ BUILTIN_UEFI_SETCOLOR, 0x100053
.equ BUILTIN_UEFI_SETCURSOR,0x100054
.equ BUILTIN_UEFI_EN_CURSOR,0x100055
.equ BUILTIN_UEFI_READ_KEY, 0x100056
.equ BUILTIN_UEFI_WAIT_KEY, 0x100057
.equ BUILTIN_UEFI_SLEEP_MS, 0x100058
.equ BUILTIN_UEFI_REBOOT,   0x100059
.equ BUILTIN_UEFI_SHUTDOWN, 0x10005A
.equ BUILTIN_UEFI_FEXISTS,  0x10005B
.equ BUILTIN_UEFI_FSIZE,    0x10005C
.equ BUILTIN_UEFI_READFILE, 0x10005D
.equ BUILTIN_UEFI_CMDLINE,  0x10005E
.equ BUILTIN_UEFI_BOOTIMG,  0x10005F
.equ BUILTIN_UEFI_GOP_W,    0x100060
.equ BUILTIN_UEFI_GOP_H,    0x100061
.equ BUILTIN_UEFI_GOP_STRIDE,0x100062
.equ BUILTIN_UEFI_GOP_FMT,  0x100063
.equ BUILTIN_UEFI_GOP_FB,   0x100064
.equ BUILTIN_UEFI_GOP_SIZE, 0x100065
.equ BUILTIN_UEFI_GOP_RECT, 0x100066
.equ BUILTIN_UEFI_ALLOC_PG, 0x100067
.equ BUILTIN_UEFI_FREE_PG,  0x100068
.equ BUILTIN_UEFI_EXIT_BS,  0x100069
.equ BUILTIN_UEFI_LOC_PROTO,0x10006A
.equ BUILTIN_UEFI_TIME_Y,   0x10006B
.equ BUILTIN_UEFI_TIME_MO,  0x10006C
.equ BUILTIN_UEFI_TIME_D,   0x10006D
.equ BUILTIN_UEFI_TIME_H,   0x10006E
.equ BUILTIN_UEFI_TIME_MI,  0x10006F
.equ BUILTIN_UEFI_TIME_S,   0x100070
.equ BUILTIN_FS_MKDIR,      0x100071
.equ BUILTIN_FS_RMDIR,      0x100072
.equ BUILTIN_FS_IS_DIR,     0x100073
.equ BUILTIN_FS_IS_FILE,    0x100074
.equ BUILTIN_FS_FILE_SIZE,  0x100075
.equ BUILTIN_FS_RENAME,     0x100076
.equ BUILTIN_FS_LIST_DIR,   0x100077
.equ BUILTIN_OS_PID,        0x100078
.equ BUILTIN_OS_SLEEP_MS,   0x100079
.equ BUILTIN_OS_CWD,        0x10007A
.equ BUILTIN_OS_CHDIR,      0x10007B
.equ BUILTIN_OS_EXEC,       0x10007C
.equ BUILTIN_OS_EXEC_OUT,   0x10007D
.equ BUILTIN_MATH_SQRT,     0x10007E
.equ BUILTIN_MATH_ABS,      0x10007F
.equ BUILTIN_NET_SET_NONBLOCK, 0x100080
.equ BUILTIN_NET_EPOLL_CREATE, 0x100081
.equ BUILTIN_NET_EPOLL_ADD,    0x100082
.equ BUILTIN_NET_EPOLL_MOD,    0x100083
.equ BUILTIN_NET_EPOLL_DEL,    0x100084
.equ BUILTIN_NET_EPOLL_WAIT,   0x100085
.equ BUILTIN_SYNC_SPAWN,       0x100086
.equ BUILTIN_SYNC_JOIN,        0x100087
.equ BUILTIN_SYNC_ATOMIC_NEW,  0x100088
.equ BUILTIN_SYNC_ATOMIC_LOAD, 0x100089
.equ BUILTIN_SYNC_ATOMIC_STORE,0x10008A
.equ BUILTIN_SYNC_ATOMIC_ADD,  0x10008B
.equ BUILTIN_SYNC_ATOMIC_CAS,  0x10008C
.equ BUILTIN_SYNC_ATOMIC_FREE, 0x10008D
.equ BUILTIN_SYNC_MUTEX_NEW,   0x10008E
.equ BUILTIN_SYNC_MUTEX_LOCK,  0x10008F
.equ BUILTIN_SYNC_MUTEX_UNLOCK,0x100090
.equ BUILTIN_SYNC_MUTEX_FREE,  0x100091
.equ BUILTIN_SYNC_CHAN_NEW,    0x100092
.equ BUILTIN_SYNC_CHAN_SEND,   0x100093
.equ BUILTIN_SYNC_CHAN_RECV,   0x100094
.equ BUILTIN_SYNC_CHAN_CLOSE,  0x100095
.equ BUILTIN_SYNC_CHAN_FREE,   0x100096
.equ BUILTIN_NET_WAIT,         0x100097
.equ BUILTIN_NET_RECV_BYTES,   0x100098
.equ BUILTIN_NET_SEND_BYTES,   0x100099
.equ BUILTIN_NET_TCP_LISTEN_REUSE, 0x10009A
.equ BUILTIN_OS_FORK,          0x10009B
.equ BUILTIN_NET_COPY_BYTES,   0x10009C
.equ BUILTIN_NET_FIND_HDR,     0x10009D
.equ BUILTIN_NET_UDP_RECV_FROM, 0x10009E
.equ BUILTIN_NET_UDP_SEND_BYTES,0x10009F
.equ BUILTIN_NET_READ_U32BE,    0x1000A0
.equ BUILTIN_NET_WRITE_U32BE,   0x1000A1
.equ BUILTIN_NET_READ_U64BE,    0x1000A2
.equ BUILTIN_NET_WRITE_U64BE,   0x1000A3
.equ BUILTIN_NET_EQ_BYTES,      0x1000A4
.equ BUILTIN_NET_UDP_RECV_BATCH,0x1000A5
.equ BUILTIN_NET_UDP_SEND_BATCH,0x1000A6
.equ BUILTIN_NET_PEER_IPV4,     0x1000E5
.equ BUILTIN_OS_STR_MARK,       0x1000E6
.equ BUILTIN_OS_STR_REWIND,     0x1000E7
.equ BUILTIN_OS_STR_ALLOC,      0x1000E8
.equ BUILTIN_OS_PTR_TO_STR,     0x1000E9
.equ BUILTIN_MATH_FLOOR,       0x1000A7
.equ BUILTIN_MATH_CEIL,        0x1000A8
.equ BUILTIN_MATH_ROUND,       0x1000A9
.equ BUILTIN_MATH_TRUNC,       0x1000AA
.equ BUILTIN_MATH_MIN,         0x1000AB
.equ BUILTIN_MATH_MAX,         0x1000AC
.equ BUILTIN_MATH_IS_NAN,      0x1000AD
.equ BUILTIN_MATH_IS_INF,      0x1000AE
.equ BUILTIN_MATH_FMOD,        0x1000AF
.equ BUILTIN_MATH_SIN,         0x1000B0
.equ BUILTIN_MATH_COS,         0x1000B1
.equ BUILTIN_MATH_TAN,         0x1000B2
.equ BUILTIN_MATH_EXP,         0x1000B3
.equ BUILTIN_MATH_LN,          0x1000B4
.equ BUILTIN_MATH_LOG2,        0x1000B5
.equ BUILTIN_MATH_LOG10,       0x1000B6
.equ BUILTIN_MATH_POW,         0x1000B7
.equ BUILTIN_MATH_ATAN,        0x1000B8
.equ BUILTIN_MATH_ATAN2,       0x1000B9
.equ BUILTIN_MATH_ASIN,        0x1000BA
.equ BUILTIN_MATH_ACOS,        0x1000BB
.equ BUILTIN_MATH_PI,          0x1000BC
.equ BUILTIN_MATH_E,           0x1000BD
.equ BUILTIN_STR_TRIM_START,   0x1000BE
.equ BUILTIN_STR_TRIM_END,     0x1000BF
.equ BUILTIN_STR_REPEAT,       0x1000C0
.equ BUILTIN_STR_PAD_START,    0x1000C1
.equ BUILTIN_STR_PAD_END,      0x1000C2
.equ BUILTIN_STR_LAST_INDEX_OF,0x1000C3
.equ BUILTIN_STR_CHAR_AT,      0x1000C4
.equ BUILTIN_STR_CHAR_CODE_AT, 0x1000C5
.equ BUILTIN_VEC_SORT,         0x1000C6
.equ BUILTIN_VEC_REVERSE,      0x1000C7
.equ BUILTIN_VEC_FILL,         0x1000C8
.equ BUILTIN_JSON_VALIDATE,    0x1000C9
.equ BUILTIN_JSON_HAS,         0x1000CA
.equ BUILTIN_JSON_GET_STR,     0x1000CB
.equ BUILTIN_JSON_GET_INT,     0x1000CC
.equ BUILTIN_JSON_GET_FLOAT,   0x1000CD
.equ BUILTIN_JSON_GET_BOOL,    0x1000CE
.equ BUILTIN_JSON_GET_RAW,     0x1000CF
.equ BUILTIN_JSON_GET_PATH,    0x1000D0
.equ BUILTIN_JSON_ARRAY_LEN,   0x1000D1
.equ BUILTIN_JSON_ARRAY_GET,   0x1000D2
.equ BUILTIN_JSON_STRINGIFY_STR,0x1000D3
.equ BUILTIN_JSON_MINIFY,      0x1000D4
.equ BUILTIN_JSON_COUNT_MATCHES,0x1000D5
.equ BUILTIN_REGEX_TEST,       0x1000D6
.equ BUILTIN_REGEX_FIND,       0x1000D7
.equ BUILTIN_REGEX_FIND_INDEX, 0x1000D8
.equ BUILTIN_REGEX_COUNT,      0x1000D9
.equ BUILTIN_REGEX_FIND_ALL,   0x1000DA
.equ BUILTIN_REGEX_REPLACE,    0x1000DB
.equ BUILTIN_REGEX_REPLACE_ALL,0x1000DC
.equ BUILTIN_REGEX_SPLIT,      0x1000DD
.equ BUILTIN_VEC_SUM,          0x1000DE
.equ BUILTIN_FS_OPEN_READ,     0x1000DF
.equ BUILTIN_FS_OPEN_WRITE,    0x1000E0
.equ BUILTIN_FS_OPEN_APPEND,   0x1000E1
.equ BUILTIN_FS_READ,          0x1000E2
.equ BUILTIN_FS_WRITE,         0x1000E3
.equ BUILTIN_FS_CLOSE,         0x1000E4
.equ BUILTIN_NET_SHUTDOWN,     0x1000EA
.equ BUILTIN_OS_CPU_COUNT,     0x1000EB
.equ BUILTIN_OS_PLATFORM,      0x1000EC
.equ BUILTIN_OS_ARCH,          0x1000ED
.equ BUILTIN_OS_KILL,          0x1000EE
.equ BUILTIN_OS_TEMP_DIR,      0x1000EF
.equ BUILTIN_CRYPTO_SHA256,    0x1000F0
.equ BUILTIN_CRYPTO_SHA256_B,  0x1000F1
.equ BUILTIN_CRYPTO_HMAC256,   0x1000F2
.equ BUILTIN_CRYPTO_RAND_B,    0x1000F3
.equ BUILTIN_ENC_B64_ENC,      0x1000F4
.equ BUILTIN_ENC_B64_DEC,      0x1000F5
.equ BUILTIN_ENC_HEX_ENC,      0x1000F6
.equ BUILTIN_ENC_HEX_DEC,      0x1000F7
.equ BUILTIN_TIME_NOW_NS,      0x1000F8
.equ BUILTIN_TIME_UNIX_MS,     0x1000F9
.equ BUILTIN_TIME_UNIX_SEC,    0x1000FA
.equ BUILTIN_TIME_SLEEP_US,    0x1000FB
.equ BUILTIN_RAND_SEED,        0x1000FC
.equ BUILTIN_RAND_U64,         0x1000FD
.equ BUILTIN_RAND_I64,         0x1000FE
.equ BUILTIN_RAND_RANGE,       0x1000FF
.equ BUILTIN_RAND_F64,         0x100100
.equ BUILTIN_RAND_SECURE_U64,  0x100101
.equ BUILTIN_PATH_JOIN,        0x100102
.equ BUILTIN_PATH_BASENAME,    0x100103
.equ BUILTIN_PATH_DIRNAME,     0x100104
.equ BUILTIN_PATH_EXT,         0x100105
.equ BUILTIN_CRYPTO_MD5,       0x100106
.equ BUILTIN_CRYPTO_MD5_B,     0x100107
.equ BUILTIN_UEFI_WRITEFILE,   0x100108
.equ BUILTIN_UEFI_REMOVEFILE,  0x100109
.equ BUILTIN_UEFI_MKDIR,       0x10010A
.equ BUILTIN_UEFI_LISTDIR,     0x10010B
.equ BUILTIN_UEFI_READ_BYTES,  0x10010C
.equ BUILTIN_UEFI_WRITE_BYTES, 0x10010D
.equ BUILTIN_UEFI_CON_COLS,    0x10010E
.equ BUILTIN_UEFI_CON_ROWS,    0x10010F
.equ BUILTIN_UEFI_GOP_MCNT,    0x100110
.equ BUILTIN_UEFI_GOP_MODE,    0x100111
.equ BUILTIN_UEFI_GOP_MW,      0x100112
.equ BUILTIN_UEFI_GOP_MH,      0x100113
.equ BUILTIN_UEFI_GOP_SETM,    0x100114
.equ BUILTIN_UEFI_GETVAR,      0x100115
.equ BUILTIN_UEFI_SETVAR,      0x100116
.equ BUILTIN_UEFI_DELVAR,      0x100117
.equ BUILTIN_UEFI_SECBOOT,     0x100118
.equ BUILTIN_UEFI_CFGTAB,      0x100119
.equ BUILTIN_UEFI_WATCHDOG,    0x10011A
.equ BUILTIN_VEC_ZEROED,       0x10011B
# Phase 3 & Phase 4 Production Builtins (contiguous op = id - BUILTIN_PROD_BASE, 0..46)
.equ BUILTIN_PROD_BASE,            0x100120
.equ BUILTIN_CRYPTO_SHA1,          0x100120
.equ BUILTIN_CRYPTO_SHA384,        0x100121
.equ BUILTIN_CRYPTO_SHA512,        0x100122
.equ BUILTIN_CRYPTO_HMAC384,       0x100123
.equ BUILTIN_CRYPTO_HMAC512,       0x100124
.equ BUILTIN_CRYPTO_HKDF_EXT,      0x100125
.equ BUILTIN_CRYPTO_HKDF_EXP,      0x100126
.equ BUILTIN_CRYPTO_AES128_GCM_ENC,0x100127
.equ BUILTIN_CRYPTO_AES128_GCM_DEC,0x100128
.equ BUILTIN_CRYPTO_AES256_GCM_ENC,0x100129
.equ BUILTIN_CRYPTO_AES256_GCM_DEC,0x10012A
.equ BUILTIN_CRYPTO_CHACHA_ENC,    0x10012B
.equ BUILTIN_CRYPTO_CHACHA_DEC,    0x10012C
.equ BUILTIN_CRYPTO_X25519_PUB,    0x10012D
.equ BUILTIN_CRYPTO_X25519_SHARED, 0x10012E
.equ BUILTIN_CRYPTO_ED25519_PUB,   0x10012F
.equ BUILTIN_CRYPTO_ED25519_SIGN,  0x100130
.equ BUILTIN_CRYPTO_ED25519_VERIFY,0x100131
.equ BUILTIN_CRYPTO_P256_PUB,      0x100132
.equ BUILTIN_CRYPTO_P256_SHARED,   0x100133
.equ BUILTIN_GZIP_COMPRESS,        0x100134
.equ BUILTIN_GZIP_DECOMPRESS,      0x100135
.equ BUILTIN_GZIP_DEFLATE,         0x100136
.equ BUILTIN_GZIP_INFLATE,         0x100137
.equ BUILTIN_GZIP_CRC32,           0x100138
.equ BUILTIN_NET_RESOLVE,          0x100139
.equ BUILTIN_NET_RESOLVE6,         0x10013A
.equ BUILTIN_NET_TCP_LISTEN6,      0x10013B
.equ BUILTIN_NET_TCP_CONNECT6,     0x10013C
.equ BUILTIN_NET_UDP_BIND6,        0x10013D
.equ BUILTIN_NET_UDP_SENDTO6,      0x10013E
.equ BUILTIN_NET_UDP_RECV6,        0x10013F
.equ BUILTIN_TLS_CONNECT,          0x100140
.equ BUILTIN_TLS_CONNECT_VER,      0x100141
.equ BUILTIN_TLS_LISTEN,           0x100142
.equ BUILTIN_TLS_LISTEN_VER,       0x100143
.equ BUILTIN_TLS_ACCEPT,           0x100144
.equ BUILTIN_TLS_SEND,             0x100145
.equ BUILTIN_TLS_SEND_BYTES,       0x100146
.equ BUILTIN_TLS_RECV,             0x100147
.equ BUILTIN_TLS_RECV_BYTES,       0x100148
.equ BUILTIN_TLS_VERSION,          0x100149
.equ BUILTIN_TLS_CLOSE,            0x10014A
.equ BUILTIN_TLS_DTLS_CONNECT,     0x10014B
.equ BUILTIN_TLS_DTLS_LISTEN,      0x10014C
.equ BUILTIN_TLS_DTLS_ACCEPT,      0x10014D
.equ BUILTIN_TLS_WRAP_FD,          0x10014E
# UUID, hashing/AES additions, byte and bit helpers, calendar helpers (prod_ext ops 47+)
.equ BUILTIN_UUID_V4,              0x10014F
.equ BUILTIN_UUID_V7,              0x100150
.equ BUILTIN_UUID_NIL,             0x100151
.equ BUILTIN_UUID_IS_VALID,        0x100152
.equ BUILTIN_UUID_VERSION,         0x100153
.equ BUILTIN_UUID_VARIANT,         0x100154
.equ BUILTIN_UUID_V3,              0x100155
.equ BUILTIN_UUID_V5,              0x100156
.equ BUILTIN_UUID_TO_BYTES,        0x100157
.equ BUILTIN_UUID_FROM_BYTES,      0x100158
.equ BUILTIN_CRYPTO_SHA3_256,      0x100159
.equ BUILTIN_CRYPTO_SHA3_512,      0x10015A
.equ BUILTIN_CRYPTO_BLAKE2B,       0x10015B
.equ BUILTIN_CRYPTO_PBKDF2_SHA256, 0x10015C
.equ BUILTIN_CRYPTO_HMAC_SHA1,     0x10015D
.equ BUILTIN_CRYPTO_HMAC_MD5,      0x10015E
.equ BUILTIN_CRYPTO_AES128_CTR_XOR,0x10015F
.equ BUILTIN_CRYPTO_AES256_CTR_XOR,0x100160
.equ BUILTIN_CRYPTO_AES128_CBC_ENC,0x100161
.equ BUILTIN_CRYPTO_AES128_CBC_DEC,0x100162
.equ BUILTIN_CRYPTO_AES256_CBC_ENC,0x100163
.equ BUILTIN_CRYPTO_AES256_CBC_DEC,0x100164
.equ BUILTIN_BYTES_COPY,           0x100165
.equ BUILTIN_BYTES_FILL,           0x100166
.equ BUILTIN_BYTES_COMPARE,        0x100167
.equ BUILTIN_BYTES_EQUAL,          0x100168
.equ BUILTIN_BYTES_FIND_BYTE,      0x100169
.equ BUILTIN_BITS_POPCOUNT,        0x10016A
.equ BUILTIN_BITS_CLZ,             0x10016B
.equ BUILTIN_BITS_CTZ,             0x10016C
.equ BUILTIN_BITS_WIDTH,           0x10016D
.equ BUILTIN_BITS_ROTL,            0x10016E
.equ BUILTIN_BITS_ROTR,            0x10016F
.equ BUILTIN_BITS_BSWAP,           0x100170
.equ BUILTIN_BITS_BITREVERSE,      0x100171
.equ BUILTIN_BITS_IS_POW2,         0x100172
.equ BUILTIN_TIME_ISO8601,         0x100173
.equ BUILTIN_TIME_YEAR,            0x100174
.equ BUILTIN_TIME_MONTH,           0x100175
.equ BUILTIN_TIME_DAY,             0x100176
.equ BUILTIN_TIME_HOUR,            0x100177
.equ BUILTIN_TIME_MINUTE,          0x100178
.equ BUILTIN_TIME_SECOND,          0x100179
.equ BUILTIN_TIME_WEEKDAY,         0x10017A
.equ BUILTIN_TIME_YEAR_DAY,        0x10017B
.equ BUILTIN_TIME_DAYS_FROM_CIVIL, 0x10017C
.equ BUILTIN_ENC_B64U_ENC,         0x10017D
.equ BUILTIN_ENC_BASE32_ENC,       0x10017E
.equ BUILTIN_ENC_URL_ENC,          0x10017F
.equ BUILTIN_NET_UDP_SEND_BYTES6,  0x100180
.equ BUILTIN_PROD_LAST,            0x100180
# Optional-return encoding decoders live in the stdlib_ext blob (op 28..30)
.equ BUILTIN_ENC_B64U_DEC,         0x100200
.equ BUILTIN_ENC_BASE32_DEC,       0x100201
.equ BUILTIN_ENC_URL_DEC,          0x100202
# Extended builtins (#65, #66, #67, #658)
.equ BUILTIN_NET_LOCAL_PORT,       0x100203
.equ BUILTIN_NET_COPY_RANGE,       0x100204
.equ BUILTIN_VEC_RESERVE,          0x100205
.equ BUILTIN_VEC_RESIZE,           0x100206
.equ BUILTIN_VEC_EXTEND,           0x100207
.equ BUILTIN_NET_READ_U32LE,       0x100208
.equ BUILTIN_NET_WRITE_U32LE,      0x100209
.equ BUILTIN_NET_READ_U64LE,       0x10020A
.equ BUILTIN_NET_WRITE_U64LE,      0x10020B
.equ BUILTIN_NET_READ_U16LE,       0x10020C
.equ BUILTIN_NET_WRITE_U16LE,      0x10020D
.equ BUILTIN_NET_READ_U16BE,       0x10020E
.equ BUILTIN_NET_WRITE_U16BE,      0x10020F
.equ BUILTIN_FLOAT_TO_BITS,        0x100210
.equ BUILTIN_FLOAT_FROM_BITS,      0x100211
# Reserved/extended builtins (#202, #643, #725, #808)
.equ BUILTIN_UEFI_EXIT_BS_MAP,     0x100220
.equ BUILTIN_UEFI_TIME,            0x100221
.equ BUILTIN_INW,                  0x100222
.equ BUILTIN_OUTW,                 0x100223
.equ BUILTIN_INL,                  0x100224
.equ BUILTIN_OUTL,                 0x100225
.equ BUILTIN_UEFI_READ_BYTES_AT,   0x100226

# Fixed machine code of a target with 32-bit instructions. Write .long lines, or the RV_ macros of
# riscv/encode.inc, between WORDS and WORDS_END; none may be 0. Clobbers rax, rcx, rdi.
.equ in_words, 0
.macro WORDS
    lea rdi, [rip + 770f]
    call emit_words
    SEC_RODATA
770:
    .set in_words, 1
.endm
.macro WORDS_END
    .long 0
    .set in_words, 0
    SEC_TEXT
.endm
# Two instructions: smaller than WORDS for up to four
.macro WORD_PAIR first, second
    movabs rdi, (\second << 32) | \first
    call emit_word_pair
.endm

# Long lists of "if the register is this constant, go there":
#     SWITCH_BUILTIN ebx              # BUILTIN_ ids; SWITCH_SMALL: constants from 0 to 4095
#     CASE ebx, BUILTIN_PRINT, .Lprint
#     SWITCH_END
#     ...                             # no case fits; all registers are unchanged, the flags are not
# Use it where speed does not matter much: a fitting case costs a mispredicted return. It cannot be
# used in runtime routines that are copied into programs.
# On x86-64 a case is 4 bytes of a table instead of up to 12 bytes of code: the constant in the top
# 12 bits, then the distance from the end of the call plus 2^19. See switch_ebx in arena.s.
.macro SWITCH_START routine
.if HOST_ARM64 == 0
    push rcx
    lea rcx, [rip + 770f]
    call \routine
771:
    SEC_RODATA
770:
.endif
.endm
.macro SWITCH_SMALL reg
    .set switch_base, 0
    SWITCH_START switch_\reg
.endm
.macro SWITCH_BUILTIN reg
    .set switch_base, BUILTIN_PRINT & ~0xFFF
    SWITCH_START switch_builtin_\reg
.endm
.macro CASE reg, value, target
.if HOST_ARM64
    cmp \reg, \value
    je \target
.else
.if ((\value) - switch_base) >> 12
    .error "a constant that does not fit in a SWITCH"
.endif
    .long \target - 771b + 0x80000 + ((((\value) - switch_base)) << 20)
.endif
.endm
.macro SWITCH_END
.if HOST_ARM64 == 0
    .long 0
    SEC_TEXT
.endif
.endm
