# Luma Compiler Shared Definitions (Pure x86_64 Assembly)

# Compiler version and edition are generated from the VERSION file by the Makefile
# (LUMA_VER_MAJOR, LUMA_VER_MINOR, LUMA_VER_PATCH, LUMA_EDITION).
.include "build/gen/version.inc"

# Portable section directives (Linux ELF64 vs macOS x86_64 Mach-O vs Windows x64 COFF)
.ifndef HOST_WIN64
.equ HOST_WIN64, 0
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
.equ SYS_MMAP,              9
.equ SYS_MPROTECT,          10
.equ SYS_MUNMAP,            11
.equ SYS_GETPID,            39
.equ SYS_CLONE,             56
.equ SYS_FORK,              57
.equ SYS_EXECVE,            59
.equ SYS_EXIT,              60
.equ SYS_WAIT4,             61
.equ SYS_MKDIR,             83
.equ SYS_UNLINK,            87
.equ SYS_CHMOD,             90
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
.equ O_WCT,                 0x241   # O_WRONLY | O_CREAT | O_TRUNC

.equ PROT_RW,               3       # PROT_READ | PROT_WRITE
.equ MAP_PRIV_ANON,         0x22    # MAP_PRIVATE | MAP_ANONYMOUS

.equ AT_EMPTY_PATH,         0x1000

.equ CLONE_THREAD_FLAGS,    0x10F00 # CLONE_VM|CLONE_FS|CLONE_FILES|CLONE_SIGHAND|CLONE_THREAD
.equ CLONE_PAR_FLAGS,       0x210F00 # + CLONE_CHILD_CLEARTID (kernel-synchronized join)
.equ FUTEX_WAIT,            0
.equ FUTEX_WAKE,            1

# --- Arena Capacities ---
.equ SRC_BUF_CAP,           0x200000  # 2 MiB source buffer
.equ TOK_BUF_CAP,           0x400000  # 4 MiB = 131072 tokens
.equ NODE_BUF_CAP,          0x800000  # 8 MiB = 131072 AST nodes
.equ FN_BUF_CAP,            0x20000   # 128 KiB = 2048 functions
.equ VAR_BUF_CAP,           0x40000   # 256 KiB = 4096 variables
.equ CODE_BUF_CAP,          0x200000  # 2 MiB machine code buffer
.equ RODATA_BUF_CAP,        0x100000  # 1 MiB read-only data buffer
.equ OUT_BUF_CAP,           0x300000  # 3 MiB output file buffer
.equ STR_POOL_CAP,          0x100000  # 1 MiB decoded string pool
.equ PATCH_BUF_CAP,         0x80000   # 512 KiB = 32768 patches
.equ VMETA_CAP,             0x40000   # 256 KiB = 65536 per-variable type entries
.equ VMETA_IMM_OFF,         VMETA_CAP # then 1 byte per entry: 1 if the binding is never reassigned

# --- Source files (modules): the main file is module 0, imported files follow ---
.equ MOD_MAX,               255
.equ MOD_BUILTIN_NET,       0x7FFF0001
.equ MOD_BUILTIN_FS,        0x7FFF0002
.equ MOD_BUILTIN_OS,        0x7FFF0003
.equ MOD_BUILTIN_UEFI,      0x7FFF0004
.equ MOD_BUILTIN_MATH,      0x7FFF0005
.equ MOD_SHIFT,             6
.equ MOD_OFF_DISP,          0    # path as shown in messages
.equ MOD_OFF_KEY,           8    # normalized path, imports inside the file resolve against it
.equ MOD_OFF_TEXT,          16   # source text inside g_src_buf
.equ MOD_OFF_LEN,           24
.equ MOD_OFF_TOK0,          32   # u32: first token
.equ MOD_OFF_TOK1,          36   # u32: one past the last token (its EOF)
.equ MOD_OFF_DEV,           40   # device and inode: the same file reached by two paths loads once
.equ MOD_OFF_INO,           48
.equ IMP_MAX,               4096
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

# --- Token Struct (32 bytes = 1 << 5) ---
.equ TOK_OFF_KIND,          0
.equ TOK_OFF_LINE,          4
.equ TOK_OFF_COL,           8
.equ TOK_OFF_LEN,           12
.equ TOK_OFF_PTR,           16
.equ TOK_OFF_IVAL,          24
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
.equ TY_MAP,                30   # Map<K, V> = 30 | (K << 16) | (V << 24) (24 bytes: ptr, len, cap; auto-freed)
.equ TY_SET,                31   # Set<T>    = 31 | (T << 16) (24 bytes: ptr, len, cap; auto-freed)
.equ TY_NULL,               254
.equ TY_UNKNOWN,            255
# Composite types: low byte = base + element type id, bits 16..31 = array length
.equ TY_SLICE_BASE,         32   # readonly T[] read-only slice (pointer + length)
.equ TY_MSLICE_BASE,        48   # T[]          mutable slice
.equ TY_ARRAY_BASE,         64   # T[N]         fixed-size array stored inline
.equ TY_OPT_BASE,           80   # T?           optional scalar (80..95, 16 bytes: tag + val)
.equ TY_RES_BASE,           96   # Result<T, E> (96..127, up to 32 distinct instantiations)
.equ TY_STRUCT_BASE,        128  # struct types (128..191, up to 64 structs)
.equ TY_ENUM_BASE,          192  # enum types   (192..253, up to 62 enums)
.equ VMETA_BYREF,           0x80000000 # g_var_meta bit 31: aggregate param passed as pointer

# --- Result Table Constants ---
.equ RES_MAX,               32
.equ RES_OFF_OK_TY,         0
.equ RES_OFF_ERR_TY,        4
.equ RES_OFF_PAY_SZ,        8
.equ RES_OFF_SIZE,          12   # 8 + max(8, agg_size(ok), agg_size(err))
.equ RES_SIZE,              16
.equ RES_SHIFT,             4

# --- Enum & Struct Table Constants ---
.equ ENUM_MAX,              62
.equ ENUM_OFF_NAME_PTR,     0
.equ ENUM_OFF_NAME_LEN,     8
.equ ENUM_OFF_DEF_TOK,      12
.equ ENUM_OFF_VSTART,       16
.equ ENUM_OFF_VCOUNT,       20
.equ ENUM_OFF_MAX_FIELDS,   24   # 0 = unit enum (scalar i64), 1..4 = tagged union
.equ ENUM_OFF_MOD,          28
.equ ENUM_SIZE,             32
.equ ENUM_SHIFT,            5

.equ EVAR_MAX,              512
.equ EVAR_OFF_NAME_PTR,     0
.equ EVAR_OFF_NAME_LEN,     8
.equ EVAR_OFF_TAG,          12
.equ EVAR_OFF_NFIELDS,      16
.equ EVAR_OFF_FTYPES,       20   # 4 x u8 field types
.equ EVAR_OFF_DEF_TOK,      24
.equ EVAR_OFF_ENUM,         28
.equ EVAR_SIZE,             32
.equ EVAR_SHIFT,            5

.equ STRUCT_MAX,            64
.equ STRUCT_OFF_NAME_PTR,   0
.equ STRUCT_OFF_NAME_LEN,   8
.equ STRUCT_OFF_DEF_TOK,    12
.equ STRUCT_OFF_FSTART,     16
.equ STRUCT_OFF_FCOUNT,     20
.equ STRUCT_OFF_SIZE,       24   # byte size (aligned to max_align, or packed)
.equ STRUCT_OFF_FLAGS,      28   # bit 0 = packed, bits 8..15 = align, bits 16..23 = mod
.equ STRUCT_SIZE,           32
.equ STRUCT_SHIFT,          5

.equ SFIELD_MAX,            512
.equ SFIELD_OFF_NAME_PTR,   0
.equ SFIELD_OFF_NAME_LEN,   8
.equ SFIELD_OFF_OFFSET,     12
.equ SFIELD_OFF_TYPE,       16
.equ SFIELD_OFF_DEF_TOK,    20
.equ SFIELD_OFF_STRUCT,     24
.equ SFIELD_SIZE,           32
.equ SFIELD_SHIFT,          5

# --- Node Flags ---
.equ FLAG_MUT,              1
.equ FLAG_UNSAFE,           2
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
.equ FLAG_FN_STR_INDEX,     262144 # string subscript or loop length read
.equ FLAG_TEST,             131072 # FnSym/NODE_FN flag: @test unit test function
.equ FN_MUT_SHIFT,          24    # FnSym flags bits 24..31: mut-param bitmask for params 0..7
.equ FLAG_UNWRAP_OPT,       16384 # NODE_IDENT flag: narrowed T? variable (load [ptr + 8])
.equ FLAG_CASE_ENUM,        1     # NODE_CASE flag: enum variant pattern (vs scalar literal)
.equ FLAG_STRUCT_PACKED,    1     # StructSym flag: @packed (1-byte field alignment)

# --- AST Node Kinds ---
.equ NODE_PROGRAM,          1
.equ NODE_DIRECTIVE,        2
.equ NODE_FN,               3
.equ NODE_PARAM,            4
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
.equ NODE_IDENT,            23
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
.equ FN_OFF_CALLED,         52
.equ FN_OFF_NVARS,          56   # u16: total unique var_ids in function
.equ FN_OFF_IS_LEAF,        58   # u8:  1 if zero NODE_CALLs in body
.equ FN_OFF_TRE_KIND,       59   # u8:  0=none, 1=direct tail rec, 2=additive tail rec
.equ FN_OFF_IS_PURE,        60   # u8:  1 if side-effect-free (safe for parallel loops)
.equ FN_OFF_LOOP_CTX,       61   # u8:  1 if (transitively) called repeatedly (from a loop or recursion)
.equ FN_OFF_SELF_REC,       62   # u8:  1 if the function calls itself
.equ FN_OFF_MOD,            63   # u8:  source file (module) the function is defined in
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
.equ VAR_OFF_USE_TOK,       36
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
.equ WIN_IAT_K32_COUNT,     15   # base kernel32.dll count (used by 32-bit PE32)
# Extended Win64 kernel32.dll imports (slots 15..29; slots 30..31 NULL)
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
.equ WIN_IAT_K32_WIN64_CNT, 30
# Slots 32..43 are ws2_32.dll (emitted when "net" is used; slot 44 NULL)
.equ WIN_IAT_WSA_STARTUP,   32
.equ WIN_IAT_SOCKET,        33
.equ WIN_IAT_BIND,          34
.equ WIN_IAT_LISTEN,        35
.equ WIN_IAT_ACCEPT,        36
.equ WIN_IAT_CONNECT,       37
.equ WIN_IAT_SEND,          38
.equ WIN_IAT_RECV,          39
.equ WIN_IAT_CLOSESOCKET,   40
.equ WIN_IAT_SENDTO,        41
.equ WIN_IAT_RECVFROM,      42
.equ WIN_IAT_SETSOCKOPT,    43
.equ WIN_IAT_WS2_COUNT,     12

# --- UEFI .data Section Offsets (relative to .data start) ---
.equ UEFI_DATA_IMGH,        0       # EFI_HANDLE ImageHandle
.equ UEFI_DATA_SYSTAB,      8       # EFI_SYSTEM_TABLE *SystemTable
.equ UEFI_DATA_CONOUT,      16      # EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *ConOut
.equ UEFI_DATA_RSP,         24      # saved rsp/sp inside efi_entry (for clean trap exit)
.equ UEFI_DATA_VENDOR,      64      # 128-byte UTF-8 FirmwareVendor cache (NUL-terminated)
.equ UEFI_DATA_SIZE,        256     # virtual size of .data section

# --- Helper IDs & Bitmasks ---
.equ HELPER_PRINT_STR,      0
.equ HELPER_PRINT_NL,       1
.equ HELPER_PRINT_I64,      2
.equ HELPER_MEM_READ,       3
.equ HELPER_MEM_WRITE,      4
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

.equ HBIT_PRINT_STR,        1
.equ HBIT_PRINT_NL,         2
.equ HBIT_PRINT_I64,        4
.equ HBIT_MEM_READ,         8
.equ HBIT_MEM_WRITE,        16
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
.equ HBIT_STR_LEN,          67108864
.equ HBIT_STR_CONCAT,       134217728
.equ HBIT_STR_SLICE,        268435456
.equ HBIT_STR_STARTS,       536870912
.equ HBIT_STR_ENDS,         1073741824
.equ HBIT_STR_INDEX_OF,     2147483648
.equ HBIT_I64_TO_STR,       4294967296
.equ HBIT_U64_TO_STR,       8589934592
.equ HBIT_F64_TO_STR,       17179869184
.equ HBIT_STR_PARSE_INT,    34359738368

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

# --- Builtin Function IDs (stored as negative or >= 0x10000 in NODE_OFF_SYM) ---
.equ BUILTIN_PRINT,         0x10001
.equ BUILTIN_PRINTLN,       0x10002
.equ BUILTIN_MEM_READ,      0x10003
.equ BUILTIN_MEM_WRITE,     0x10004
.equ BUILTIN_MEM_READ8,     0x10005
.equ BUILTIN_MEM_READ16,    0x10006
.equ BUILTIN_MEM_READ32,    0x10007
.equ BUILTIN_MEM_WRITE8,    0x10008
.equ BUILTIN_MEM_WRITE16,   0x10009
.equ BUILTIN_MEM_WRITE32,   0x1000A
.equ BUILTIN_STR_EQ,        0x1000B
.equ BUILTIN_NET_TCP_LISTEN,0x1000C
.equ BUILTIN_NET_TCP_ACCEPT,0x1000D
.equ BUILTIN_NET_TCP_CONNECT,0x1000E
.equ BUILTIN_NET_SEND,      0x1000F
.equ BUILTIN_NET_RECV,      0x10010
.equ BUILTIN_NET_CLOSE,     0x10011
.equ BUILTIN_NET_UDP_BIND,  0x10012
.equ BUILTIN_NET_UDP_SENDTO,0x10013
.equ BUILTIN_NET_UDP_RECV,  0x10014
.equ BUILTIN_PANIC,         0x10015
.equ BUILTIN_STR_LEN,       0x10016
.equ BUILTIN_STR_SLICE,     0x10017
.equ BUILTIN_STR_STARTS,    0x10018
.equ BUILTIN_STR_ENDS,      0x10019
.equ BUILTIN_STR_CONTAINS,  0x1001A
.equ BUILTIN_STR_INDEX_OF,  0x1001B
.equ BUILTIN_TO_STRING,     0x1001C
.equ BUILTIN_INT_PARSE,     0x1001D
.equ BUILTIN_FS_READ_FILE,  0x1001E
.equ BUILTIN_FS_WRITE_FILE, 0x1001F
.equ BUILTIN_FS_EXISTS,     0x10020
.equ BUILTIN_FS_REMOVE,     0x10021
.equ BUILTIN_OS_ARGC,       0x10022
.equ BUILTIN_OS_ARG,        0x10023
.equ BUILTIN_OS_ENV,        0x10024
.equ BUILTIN_OS_NOW_MS,     0x10025
.equ BUILTIN_OS_EXIT,       0x10026
.equ BUILTIN_ADDR_OF,       0x10027
.equ BUILTIN_FN_PTR,        0x10028
.equ BUILTIN_VEC_NEW,       0x10029
.equ BUILTIN_VEC_PUSH,      0x1002A
.equ BUILTIN_VEC_POP,       0x1002B
.equ BUILTIN_VEC_LEN,       0x1002C
.equ BUILTIN_VEC_CAP,       0x1002D
.equ BUILTIN_VEC_IS_EMPTY,  0x1002E
.equ BUILTIN_VEC_CLEAR,     0x1002F
.equ BUILTIN_SB_NEW,        0x10030
.equ BUILTIN_SB_APPEND,     0x10031
.equ BUILTIN_SB_APPEND_BYTE,0x10032
.equ BUILTIN_SB_APPEND_INT, 0x10033
.equ BUILTIN_SB_CLEAR,      0x10034
.equ BUILTIN_SB_TO_STR,     0x10035
.equ BUILTIN_STR_SPLIT,     0x10036
.equ BUILTIN_FS_READ_LINE,  0x10037
.equ BUILTIN_ASSERT,        0x10038
.equ BUILTIN_INB,           0x10039
.equ BUILTIN_OUTB,          0x1003A
.equ BUILTIN_MAP_SET,       0x1003B
.equ BUILTIN_MAP_GET,       0x1003C
.equ BUILTIN_MAP_HAS,       0x1003D
.equ BUILTIN_MAP_REMOVE,    0x1003E
.equ BUILTIN_MAP_CLEAR,     0x1003F
.equ BUILTIN_SET_ADD,       0x10040
.equ BUILTIN_STR_TRIM,      0x10041
.equ BUILTIN_STR_REPLACE,   0x10042
.equ BUILTIN_STR_UPPER,     0x10043
.equ BUILTIN_STR_LOWER,     0x10044
.equ BUILTIN_ASM,           0x10045
.equ BUILTIN_FS_READ_BYTES, 0x10046
.equ BUILTIN_FS_WRITE_BYTES,0x10047
.equ BUILTIN_FS_WRITE_EXEC, 0x10048
.equ BUILTIN_OS_ARG_STR,    0x10049
.equ BUILTIN_UEFI_ARCH,     0x1004A
.equ BUILTIN_UEFI_VENDOR,   0x1004B
.equ BUILTIN_UEFI_SPEC_MAJ, 0x1004C
.equ BUILTIN_UEFI_SPEC_MIN, 0x1004D
.equ BUILTIN_UEFI_FW_REV,   0x1004E
.equ BUILTIN_UEFI_MEM_BYTES,0x1004F
.equ BUILTIN_UEFI_SYSTAB,   0x10050
.equ BUILTIN_UEFI_IMGH,     0x10051
.equ BUILTIN_UEFI_CLEAR,    0x10052
.equ BUILTIN_UEFI_SETCOLOR, 0x10053
.equ BUILTIN_UEFI_SETCURSOR,0x10054
.equ BUILTIN_UEFI_EN_CURSOR,0x10055
.equ BUILTIN_UEFI_READ_KEY, 0x10056
.equ BUILTIN_UEFI_WAIT_KEY, 0x10057
.equ BUILTIN_UEFI_SLEEP_MS, 0x10058
.equ BUILTIN_UEFI_REBOOT,   0x10059
.equ BUILTIN_UEFI_SHUTDOWN, 0x1005A
.equ BUILTIN_UEFI_FEXISTS,  0x1005B
.equ BUILTIN_UEFI_FSIZE,    0x1005C
.equ BUILTIN_UEFI_READFILE, 0x1005D
.equ BUILTIN_UEFI_CMDLINE,  0x1005E
.equ BUILTIN_UEFI_BOOTIMG,  0x1005F
.equ BUILTIN_UEFI_GOP_W,    0x10060
.equ BUILTIN_UEFI_GOP_H,    0x10061
.equ BUILTIN_UEFI_GOP_STRIDE,0x10062
.equ BUILTIN_UEFI_GOP_FMT,  0x10063
.equ BUILTIN_UEFI_GOP_FB,   0x10064
.equ BUILTIN_UEFI_GOP_SIZE, 0x10065
.equ BUILTIN_UEFI_GOP_RECT, 0x10066
.equ BUILTIN_UEFI_ALLOC_PG, 0x10067
.equ BUILTIN_UEFI_FREE_PG,  0x10068
.equ BUILTIN_UEFI_EXIT_BS,  0x10069
.equ BUILTIN_UEFI_LOC_PROTO,0x1006A
.equ BUILTIN_UEFI_TIME_Y,   0x1006B
.equ BUILTIN_UEFI_TIME_MO,  0x1006C
.equ BUILTIN_UEFI_TIME_D,   0x1006D
.equ BUILTIN_UEFI_TIME_H,   0x1006E
.equ BUILTIN_UEFI_TIME_MI,  0x1006F
.equ BUILTIN_UEFI_TIME_S,   0x10070
.equ BUILTIN_FS_MKDIR,      0x10071
.equ BUILTIN_FS_RMDIR,      0x10072
.equ BUILTIN_FS_IS_DIR,     0x10073
.equ BUILTIN_FS_IS_FILE,    0x10074
.equ BUILTIN_FS_FILE_SIZE,  0x10075
.equ BUILTIN_FS_RENAME,     0x10076
.equ BUILTIN_FS_LIST_DIR,   0x10077
.equ BUILTIN_OS_PID,        0x10078
.equ BUILTIN_OS_SLEEP_MS,   0x10079
.equ BUILTIN_OS_CWD,        0x1007A
.equ BUILTIN_OS_CHDIR,      0x1007B
.equ BUILTIN_OS_EXEC,       0x1007C
.equ BUILTIN_OS_EXEC_OUT,   0x1007D
.equ BUILTIN_MATH_SQRT,     0x1007E
.equ BUILTIN_MATH_ABS,      0x1007F
