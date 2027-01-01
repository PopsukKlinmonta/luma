# compiler/sema/modules/rodata_tables.inc — Type tables, builtin registries & diagnostics
SEC_RODATA
.p2align 3
# Per-type limits and properties, indexed by type id (TY_*)
.global g_ty_min
g_ty_min:   .quad 0, 0x8000000000000000, 0, 0, 0, -128, -32768, -2147483648, 0, 0, 0, 0, 0xFF7FFFFF, 0xFFEFFFFFFFFFFFFF
.global g_ty_max
g_ty_max:   .quad 0, 0x7FFFFFFFFFFFFFFF, 0, 0, 0, 127, 32767, 2147483647, 255, 65535, 4294967295, 0xFFFFFFFFFFFFFFFF, 0x7F7FFFFF, 0x7FEFFFFFFFFFFFFF
.global g_ty_width
g_ty_width: .byte 0, 64, 0, 0, 64, 8, 16, 32, 8, 16, 32, 64, 32, 64
.global g_ty_unsigned
g_ty_unsigned: .byte 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0
.global g_ty_size
g_ty_size:  .byte 0, 8, 1, 8, 8, 1, 2, 4, 1, 2, 4, 8, 4, 8     # bytes per array element

.Ldir_single_core:  .asciz "singleCore"
.Ldir_single_core_old: .asciz "single_core"
.Ldir_target:       .asciz "target"
.Ldir_luma:         .asciz "luma"
.Lbi_await:         .asciz "await"
.Lbi_print:         .asciz "print"
.Lbi_println:       .asciz "println"
.Lbi_str_eq:        .asciz "strEq"
.Lbi_to_string:     .asciz "toString"
.Lbi_m_len:         .asciz "len"
.Lbi_m_slice:       .asciz "slice"
.Lbi_m_starts:      .asciz "startsWith"
.Lbi_m_ends:        .asciz "endsWith"
.Lbi_m_contains:    .asciz "contains"
.Lbi_m_indexof:     .asciz "indexOf"
.Lbi_panic:         .asciz "panic"
.Lbi_assert:        .asciz "assert"
.Lbi_inb:           .asciz "inb"
.Lbi_outb:          .asciz "outb"
.Lbi_asm:           .asciz "asm"
.Le_asm_title:      .asciz "asm() requires a compile-time string literal"
.Le_asm_cause:      .asciz "inline assembly templates must be known at compile time to emit native machine code"
.Le_asm_help:       .asciz "pass a string literal inside unsafe { }, e.g. unsafe { asm(\"cli; hlt\"); }"
.Le_port_title:     .asciz "x86 port I/O (inb/outb) is not supported on non-x86 targets"
.Le_port_cause:     .asciz "hardware port I/O instructions exist only on x86/x86_64 architectures"
.Le_port_help:      .asciz "compile with an x86 target (e.g. --target linux-kernel, uefi, or x86_64) or use MMIO (memRead8/memWrite8)"
.Lbi_ok:            .asciz "ok"
.Lbi_err:           .asciz "err"
.Lbi_net_tl:        .asciz "tcpListen"
.Lbi_net_tlr:       .asciz "tcpListenReuse"
.Lbi_net_ta:        .asciz "tcpAccept"
.Lbi_net_tc:        .asciz "tcpConnect"
.Lbi_net_sn:        .asciz "send"
.Lbi_net_snb2:      .asciz "sendBytes"
.Lbi_net_cpb:       .asciz "copyBytes"
.Lbi_net_fhdr:      .asciz "findHeaderEnd"
.Lbi_net_ru32:      .asciz "readU32BE"
.Lbi_net_wu32:      .asciz "writeU32BE"
.Lbi_net_ru64:      .asciz "readU64BE"
.Lbi_net_wu64:      .asciz "writeU64BE"
.Lbi_net_eqb:       .asciz "eqBytes"
.Lbi_net_rv:        .asciz "recv"
.Lbi_net_cl:        .asciz "close"
.Lbi_net_ub:        .asciz "udpBind"
.Lbi_net_us:        .asciz "udpSendTo"
.Lbi_net_ur:        .asciz "udpRecv"
.Lbi_net_urf:       .asciz "udpRecvFrom"
.Lbi_net_usb:       .asciz "udpSendToBytes"
.Lbi_net_urb:       .asciz "udpRecvBatch"
.Lbi_net_usb2:      .asciz "udpSendBatch"
.Lbi_net_rvb:       .asciz "recvBytes"
.Lbi_net_wait:      .asciz "waitReadable"
.Lbi_mem_read:      .asciz "memRead"
.Lbi_mem_write:     .asciz "memWrite"
.Lbi_mem_read8:     .asciz "memRead8"
.Lbi_mem_read16:    .asciz "memRead16"
.Lbi_mem_read32:    .asciz "memRead32"
.Lbi_mem_write8:    .asciz "memWrite8"
.Lbi_mem_write16:   .asciz "memWrite16"
.Lbi_mem_write32:   .asciz "memWrite32"

SEC_RELRO
.p2align 3
.Lbi_unsafe_tab:
    .quad .Lbi_mem_read8;    .long BUILTIN_MEM_READ8,      1, TY_U8,   0
    .quad .Lbi_mem_read16;   .long BUILTIN_MEM_READ16,     1, TY_U16,  0
    .quad .Lbi_mem_read32;   .long BUILTIN_MEM_READ32,     1, TY_U32,  0
    .quad .Lbi_mem_write8;   .long BUILTIN_MEM_WRITE8,     2, TY_VOID, 0
    .quad .Lbi_mem_write16;  .long BUILTIN_MEM_WRITE16,    2, TY_VOID, 0
    .quad .Lbi_mem_write32;  .long BUILTIN_MEM_WRITE32,    2, TY_VOID, 0
    .quad 0, 0, 0
# Indexed by MOD_BUILTIN_* in defs.inc.
.Lbi_modules:
    .quad .Lbi_net_tab, .Lbi_fs_tab, .Lbi_os_tab
    .quad .Lbi_uefi_tab, .Lbi_math_tab, .Lbi_sync_tab
    .quad .Lbi_json_tab, .Lbi_regex_tab
    .quad .Lbi_crypto_tab, .Lbi_encoding_tab, .Lbi_time_tab
    .quad .Lbi_rand_tab, .Lbi_path_tab, .Lbi_gzip_tab, .Lbi_tls_tab
.Lbi_net_tab:
    .quad .Lbi_net_tl;       .long BUILTIN_NET_TCP_LISTEN, 0
    .quad .Lbi_net_tlr;      .long BUILTIN_NET_TCP_LISTEN_REUSE, 0
    .quad .Lbi_net_ta;       .long BUILTIN_NET_TCP_ACCEPT, 0
    .quad .Lbi_net_tc;       .long BUILTIN_NET_TCP_CONNECT,0
    .quad .Lbi_net_sn;       .long BUILTIN_NET_SEND,       0
    .quad .Lbi_net_snb2;     .long BUILTIN_NET_SEND_BYTES, 0
    .quad .Lbi_net_cpb;      .long BUILTIN_NET_COPY_BYTES, 0
    .quad .Lbi_net_fhdr;     .long BUILTIN_NET_FIND_HDR,   0
    .quad .Lbi_net_ru32;     .long BUILTIN_NET_READ_U32BE, 0
    .quad .Lbi_net_wu32;     .long BUILTIN_NET_WRITE_U32BE, 0
    .quad .Lbi_net_ru64;     .long BUILTIN_NET_READ_U64BE, 0
    .quad .Lbi_net_wu64;     .long BUILTIN_NET_WRITE_U64BE, 0
    .quad .Lbi_net_eqb;      .long BUILTIN_NET_EQ_BYTES,   0
    .quad .Lbi_net_rv;       .long BUILTIN_NET_RECV,       0
    .quad .Lbi_net_rvb;      .long BUILTIN_NET_RECV_BYTES, 0
    .quad .Lbi_net_cl;       .long BUILTIN_NET_CLOSE,      0
    .quad .Lbi_net_ub;       .long BUILTIN_NET_UDP_BIND,   0
    .quad .Lbi_net_us;       .long BUILTIN_NET_UDP_SENDTO, 0
    .quad .Lbi_net_ur;       .long BUILTIN_NET_UDP_RECV,   0
    .quad .Lbi_net_urf;      .long BUILTIN_NET_UDP_RECV_FROM, 0
    .quad .Lbi_net_usb;      .long BUILTIN_NET_UDP_SEND_BYTES, 0
    .quad .Lbi_net_urb;      .long BUILTIN_NET_UDP_RECV_BATCH, 0
    .quad .Lbi_net_usb2;     .long BUILTIN_NET_UDP_SEND_BATCH, 0
    .quad .Lbi_net_wait;     .long BUILTIN_NET_WAIT,       0
    .quad .Lbi_net_snb;      .long BUILTIN_NET_SET_NONBLOCK, 0
    .quad .Lbi_net_epc;      .long BUILTIN_NET_EPOLL_CREATE, 0
    .quad .Lbi_net_epa;      .long BUILTIN_NET_EPOLL_ADD,    0
    .quad .Lbi_net_epm;      .long BUILTIN_NET_EPOLL_MOD,    0
    .quad .Lbi_net_epd;      .long BUILTIN_NET_EPOLL_DEL,    0
    .quad .Lbi_net_epw;      .long BUILTIN_NET_EPOLL_WAIT,   0
    .quad .Lbi_net_pip4;     .long BUILTIN_NET_PEER_IPV4,    0
    .quad .Lbi_net_shut;     .long BUILTIN_NET_SHUTDOWN,     0
    .quad .Lbi_net_res;      .long BUILTIN_NET_RESOLVE,      0
    .quad .Lbi_net_res6;     .long BUILTIN_NET_RESOLVE6,     0
    .quad .Lbi_net_tl6;      .long BUILTIN_NET_TCP_LISTEN6,  0
    .quad .Lbi_net_tc6;      .long BUILTIN_NET_TCP_CONNECT6, 0
    .quad .Lbi_net_ub6;      .long BUILTIN_NET_UDP_BIND6,    0
    .quad .Lbi_net_us6;      .long BUILTIN_NET_UDP_SENDTO6,  0
    .quad .Lbi_net_ur6;      .long BUILTIN_NET_UDP_RECV6,    0
    .quad 0, 0
.Lbi_sync_tab:
    .quad .Lbi_sync_sp;      .long BUILTIN_SYNC_SPAWN,       0
    .quad .Lbi_sync_jn;      .long BUILTIN_SYNC_JOIN,        0
    .quad .Lbi_sync_an;      .long BUILTIN_SYNC_ATOMIC_NEW,  0
    .quad .Lbi_sync_al;      .long BUILTIN_SYNC_ATOMIC_LOAD, 0
    .quad .Lbi_sync_as;      .long BUILTIN_SYNC_ATOMIC_STORE,0
    .quad .Lbi_sync_aa;      .long BUILTIN_SYNC_ATOMIC_ADD,  0
    .quad .Lbi_sync_ac;      .long BUILTIN_SYNC_ATOMIC_CAS,  0
    .quad .Lbi_sync_af;      .long BUILTIN_SYNC_ATOMIC_FREE, 0
    .quad .Lbi_sync_mn;      .long BUILTIN_SYNC_MUTEX_NEW,   0
    .quad .Lbi_sync_ml;      .long BUILTIN_SYNC_MUTEX_LOCK,  0
    .quad .Lbi_sync_mu;      .long BUILTIN_SYNC_MUTEX_UNLOCK,0
    .quad .Lbi_sync_mf;      .long BUILTIN_SYNC_MUTEX_FREE,  0
    .quad .Lbi_sync_cn;      .long BUILTIN_SYNC_CHAN_NEW,    0
    .quad .Lbi_sync_cs;      .long BUILTIN_SYNC_CHAN_SEND,   0
    .quad .Lbi_sync_cr;      .long BUILTIN_SYNC_CHAN_RECV,   0
    .quad .Lbi_sync_cc;      .long BUILTIN_SYNC_CHAN_CLOSE,  0
    .quad .Lbi_sync_cf;      .long BUILTIN_SYNC_CHAN_FREE,   0
    .quad 0, 0
.Lbi_fs_tab:
    .quad .Lbi_fs_open_read;   .long BUILTIN_FS_OPEN_READ,   0
    .quad .Lbi_fs_open_write;  .long BUILTIN_FS_OPEN_WRITE,  0
    .quad .Lbi_fs_open_append; .long BUILTIN_FS_OPEN_APPEND, 0
    .quad .Lbi_fs_read;        .long BUILTIN_FS_READ,        0
    .quad .Lbi_fs_write;       .long BUILTIN_FS_WRITE,       0
    .quad .Lbi_net_cl;         .long BUILTIN_FS_CLOSE,       0
    .quad .Lbi_fs_rf;        .long BUILTIN_FS_READ_FILE,   0
    .quad .Lbi_fs_wf;        .long BUILTIN_FS_WRITE_FILE,  0
    .quad .Lbi_fs_rb;        .long BUILTIN_FS_READ_BYTES,  0
    .quad .Lbi_fs_wb;        .long BUILTIN_FS_WRITE_BYTES, 0
    .quad .Lbi_fs_replace;   .long BUILTIN_FS_REPLACE_BYTES, 0
    .quad .Lbi_fs_we;        .long BUILTIN_FS_WRITE_EXEC,  0
    .quad .Lbi_fs_ex;        .long BUILTIN_FS_EXISTS,      0
    .quad .Lbi_fs_rm;        .long BUILTIN_FS_REMOVE,      0
    .quad .Lbi_fs_rl;        .long BUILTIN_FS_READ_LINE,   0
    .quad .Lbi_fs_mk;        .long BUILTIN_FS_MKDIR,       0
    .quad .Lbi_fs_rd;        .long BUILTIN_FS_RMDIR,       0
    .quad .Lbi_fs_id;        .long BUILTIN_FS_IS_DIR,      0
    .quad .Lbi_fs_if;        .long BUILTIN_FS_IS_FILE,     0
    .quad .Lbi_fs_sz;        .long BUILTIN_FS_FILE_SIZE,   0
    .quad .Lbi_fs_rn;        .long BUILTIN_FS_RENAME,      0
    .quad .Lbi_fs_ld;        .long BUILTIN_FS_LIST_DIR,    0
    .quad 0, 0
.Lbi_os_tab:
    .quad .Lbi_os_ac;        .long BUILTIN_OS_ARGC,        0
    .quad .Lbi_os_ag;        .long BUILTIN_OS_ARG,         0
    .quad .Lbi_os_as;        .long BUILTIN_OS_ARG_STR,     0
    .quad .Lbi_os_ev;        .long BUILTIN_OS_ENV,         0
    .quad .Lbi_os_nm;        .long BUILTIN_OS_NOW_MS,      0
    .quad .Lbi_os_ex;        .long BUILTIN_OS_EXIT,        0
    .quad .Lbi_os_pd;        .long BUILTIN_OS_PID,         0
    .quad .Lbi_os_fk;        .long BUILTIN_OS_FORK,        0
    .quad .Lbi_os_sl;        .long BUILTIN_OS_SLEEP_MS,    0
    .quad .Lbi_os_cw;        .long BUILTIN_OS_CWD,         0
    .quad .Lbi_os_cd;        .long BUILTIN_OS_CHDIR,       0
    .quad .Lbi_os_xc;        .long BUILTIN_OS_EXEC,        0
    .quad .Lbi_os_xo;        .long BUILTIN_OS_EXEC_OUT,    0
    .quad .Lbi_os_sm;        .long BUILTIN_OS_STR_MARK,    0
    .quad .Lbi_os_sr;        .long BUILTIN_OS_STR_REWIND,  0
    .quad .Lbi_os_sa;        .long BUILTIN_OS_STR_ALLOC,   0
    .quad .Lbi_os_ps;        .long BUILTIN_OS_PTR_TO_STR,  0
    .quad .Lbi_os_cpu;       .long BUILTIN_OS_CPU_COUNT,   0
    .quad .Lbi_os_plat;      .long BUILTIN_OS_PLATFORM,    0
    .quad .Lbi_os_arch;      .long BUILTIN_OS_ARCH,        0
    .quad .Lbi_os_kill;      .long BUILTIN_OS_KILL,        0
    .quad .Lbi_os_tmp;       .long BUILTIN_OS_TEMP_DIR,    0
    .quad 0, 0
.Lbi_sqrt:  .asciz "sqrt"
.Lbi_abs:   .asciz "abs"
.Lbi_floor: .asciz "floor"
.Lbi_ceil:  .asciz "ceil"
.Lbi_round: .asciz "round"
.Lbi_trunc: .asciz "trunc"
.Lbi_min:   .asciz "min"
.Lbi_max:   .asciz "max"
.Lbi_isnan: .asciz "isNaN"
.Lbi_isinf: .asciz "isInf"
.Lbi_fmod:  .asciz "fmod"
.Lbi_sin:   .asciz "sin"
.Lbi_cos:   .asciz "cos"
.Lbi_tan:   .asciz "tan"
.Lbi_exp:   .asciz "exp"
.Lbi_ln:    .asciz "ln"
.Lbi_log2:  .asciz "log2"
.Lbi_log10: .asciz "log10"
.Lbi_pow:   .asciz "pow"
.Lbi_atan:  .asciz "atan"
.Lbi_atan2: .asciz "atan2"
.Lbi_asin:  .asciz "asin"
.Lbi_acos:  .asciz "acos"
.Lbi_pi:    .asciz "pi"
.Lbi_e:     .asciz "e"
.Lbi_net_snb:  .asciz "setNonBlocking"
.Lbi_net_pip4: .asciz "peerIpv4"
.Lbi_net_epc:  .asciz "epollCreate"
.Lbi_net_epa:  .asciz "epollAdd"
.Lbi_net_epm:  .asciz "epollMod"
.Lbi_net_epd:  .asciz "epollDel"
.Lbi_net_epw:  .asciz "epollWait"
.Lbi_sync_sp:  .asciz "spawn"
.Lbi_sync_jn:  .asciz "join"
.Lbi_sync_an:  .asciz "atomicNew"
.Lbi_sync_al:  .asciz "atomicLoad"
.Lbi_sync_as:  .asciz "atomicStore"
.Lbi_sync_aa:  .asciz "atomicAdd"
.Lbi_sync_ac:  .asciz "atomicCas"
.Lbi_sync_af:  .asciz "atomicFree"
.Lbi_sync_mn:  .asciz "mutexNew"
.Lbi_sync_ml:  .asciz "mutexLock"
.Lbi_sync_mu:  .asciz "mutexUnlock"
.Lbi_sync_mf:  .asciz "mutexFree"
.Lbi_sync_cn:  .asciz "chanNew"
.Lbi_sync_cs:  .asciz "chanSend"
.Lbi_sync_cr:  .asciz "chanRecv"
.Lbi_sync_cc:  .asciz "chanClose"
.Lbi_sync_cf:  .asciz "chanFree"
.balign 8
.Lbi_math_tab:
    .quad .Lbi_sqrt;  .long BUILTIN_MATH_SQRT,   0
    .quad .Lbi_abs;   .long BUILTIN_MATH_ABS,    0
    .quad .Lbi_floor; .long BUILTIN_MATH_FLOOR,  0
    .quad .Lbi_ceil;  .long BUILTIN_MATH_CEIL,   0
    .quad .Lbi_round; .long BUILTIN_MATH_ROUND,  0
    .quad .Lbi_trunc; .long BUILTIN_MATH_TRUNC,  0
    .quad .Lbi_min;   .long BUILTIN_MATH_MIN,    0
    .quad .Lbi_max;   .long BUILTIN_MATH_MAX,    0
    .quad .Lbi_isnan; .long BUILTIN_MATH_IS_NAN, 0
    .quad .Lbi_isinf; .long BUILTIN_MATH_IS_INF, 0
    .quad .Lbi_fmod;  .long BUILTIN_MATH_FMOD,   0
    .quad .Lbi_sin;   .long BUILTIN_MATH_SIN,    0
    .quad .Lbi_cos;   .long BUILTIN_MATH_COS,    0
    .quad .Lbi_tan;   .long BUILTIN_MATH_TAN,    0
    .quad .Lbi_exp;   .long BUILTIN_MATH_EXP,    0
    .quad .Lbi_ln;    .long BUILTIN_MATH_LN,     0
    .quad .Lbi_log2;  .long BUILTIN_MATH_LOG2,   0
    .quad .Lbi_log10; .long BUILTIN_MATH_LOG10,  0
    .quad .Lbi_pow;   .long BUILTIN_MATH_POW,    0
    .quad .Lbi_atan;  .long BUILTIN_MATH_ATAN,   0
    .quad .Lbi_atan2; .long BUILTIN_MATH_ATAN2,  0
    .quad .Lbi_asin;  .long BUILTIN_MATH_ASIN,   0
    .quad .Lbi_acos;  .long BUILTIN_MATH_ACOS,   0
    .quad .Lbi_pi;    .long BUILTIN_MATH_PI,     0
    .quad .Lbi_e;     .long BUILTIN_MATH_E,      0
    .quad 0, 0
.Lbi_json_tab:
    .quad .Lbi_j_val;   .long BUILTIN_JSON_VALIDATE,      0
    .quad .Lbi_j_has;   .long BUILTIN_JSON_HAS,           0
    .quad .Lbi_j_gstr;  .long BUILTIN_JSON_GET_STR,       0
    .quad .Lbi_j_gint;  .long BUILTIN_JSON_GET_INT,       0
    .quad .Lbi_j_gflt;  .long BUILTIN_JSON_GET_FLOAT,     0
    .quad .Lbi_j_gbool; .long BUILTIN_JSON_GET_BOOL,      0
    .quad .Lbi_j_graw;  .long BUILTIN_JSON_GET_RAW,       0
    .quad .Lbi_j_gpath; .long BUILTIN_JSON_GET_PATH,      0
    .quad .Lbi_j_alen;  .long BUILTIN_JSON_ARRAY_LEN,     0
    .quad .Lbi_j_aget;  .long BUILTIN_JSON_ARRAY_GET,     0
    .quad .Lbi_j_sstr;  .long BUILTIN_JSON_STRINGIFY_STR, 0
    .quad .Lbi_j_min;   .long BUILTIN_JSON_MINIFY,        0
    .quad .Lbi_j_cnt;   .long BUILTIN_JSON_COUNT_MATCHES, 0
    .quad 0, 0
.Lbi_regex_tab:
    .quad .Lbi_r_test;  .long BUILTIN_REGEX_TEST,         0
    .quad .Lbi_r_find;  .long BUILTIN_REGEX_FIND,         0
    .quad .Lbi_r_fidx;  .long BUILTIN_REGEX_FIND_INDEX,   0
    .quad .Lbi_r_cnt;   .long BUILTIN_REGEX_COUNT,        0
    .quad .Lbi_r_fall;  .long BUILTIN_REGEX_FIND_ALL,     0
    .quad .Lbi_r_repl;  .long BUILTIN_REGEX_REPLACE,      0
    .quad .Lbi_r_repla; .long BUILTIN_REGEX_REPLACE_ALL,  0
    .quad .Lbi_r_split; .long BUILTIN_REGEX_SPLIT,        0
    .quad 0, 0
.Lbi_crypto_tab:
    .quad .Lbi_c_sha;    .long BUILTIN_CRYPTO_SHA256,        0
    .quad .Lbi_c_shab;   .long BUILTIN_CRYPTO_SHA256_B,      0
    .quad .Lbi_c_hmac;   .long BUILTIN_CRYPTO_HMAC256,       0
    .quad .Lbi_c_randb;  .long BUILTIN_CRYPTO_RAND_B,        0
    .quad .Lbi_c_md5;    .long BUILTIN_CRYPTO_MD5,           0
    .quad .Lbi_c_md5b;   .long BUILTIN_CRYPTO_MD5_B,         0
    .quad .Lbi_c_sha1;   .long BUILTIN_CRYPTO_SHA1,          0
    .quad .Lbi_c_sha384; .long BUILTIN_CRYPTO_SHA384,        0
    .quad .Lbi_c_sha512; .long BUILTIN_CRYPTO_SHA512,        0
    .quad .Lbi_c_hm384;  .long BUILTIN_CRYPTO_HMAC384,       0
    .quad .Lbi_c_hm512;  .long BUILTIN_CRYPTO_HMAC512,       0
    .quad .Lbi_c_hkext;  .long BUILTIN_CRYPTO_HKDF_EXT,      0
    .quad .Lbi_c_hkexp;  .long BUILTIN_CRYPTO_HKDF_EXP,      0
    .quad .Lbi_c_a128e;  .long BUILTIN_CRYPTO_AES128_GCM_ENC,0
    .quad .Lbi_c_a128d;  .long BUILTIN_CRYPTO_AES128_GCM_DEC,0
    .quad .Lbi_c_a256e;  .long BUILTIN_CRYPTO_AES256_GCM_ENC,0
    .quad .Lbi_c_a256d;  .long BUILTIN_CRYPTO_AES256_GCM_DEC,0
    .quad .Lbi_c_cce;    .long BUILTIN_CRYPTO_CHACHA_ENC,    0
    .quad .Lbi_c_ccd;    .long BUILTIN_CRYPTO_CHACHA_DEC,    0
    .quad .Lbi_c_xpub;   .long BUILTIN_CRYPTO_X25519_PUB,    0
    .quad .Lbi_c_xshr;   .long BUILTIN_CRYPTO_X25519_SHARED, 0
    .quad .Lbi_c_edpub;  .long BUILTIN_CRYPTO_ED25519_PUB,   0
    .quad .Lbi_c_edsig;  .long BUILTIN_CRYPTO_ED25519_SIGN,  0
    .quad .Lbi_c_edver;  .long BUILTIN_CRYPTO_ED25519_VERIFY,0
    .quad .Lbi_c_p2pub;  .long BUILTIN_CRYPTO_P256_PUB,      0
    .quad .Lbi_c_p2shr;  .long BUILTIN_CRYPTO_P256_SHARED,   0
    .quad 0, 0
.Lbi_gzip_tab:
    .quad .Lbi_gz_comp;  .long BUILTIN_GZIP_COMPRESS,        0
    .quad .Lbi_gz_dec;   .long BUILTIN_GZIP_DECOMPRESS,      0
    .quad .Lbi_gz_def;   .long BUILTIN_GZIP_DEFLATE,         0
    .quad .Lbi_gz_inf;   .long BUILTIN_GZIP_INFLATE,         0
    .quad .Lbi_gz_crc;   .long BUILTIN_GZIP_CRC32,           0
    .quad 0, 0
.Lbi_tls_tab:
    .quad .Lbi_t_conn;   .long BUILTIN_TLS_CONNECT,          0
    .quad .Lbi_t_connv;  .long BUILTIN_TLS_CONNECT_VER,      0
    .quad .Lbi_t_lstn;   .long BUILTIN_TLS_LISTEN,           0
    .quad .Lbi_t_lstnv;  .long BUILTIN_TLS_LISTEN_VER,       0
    .quad .Lbi_t_acc;    .long BUILTIN_TLS_ACCEPT,           0
    .quad .Lbi_t_snd;    .long BUILTIN_TLS_SEND,             0
    .quad .Lbi_t_sndb;   .long BUILTIN_TLS_SEND_BYTES,       0
    .quad .Lbi_t_rcv;    .long BUILTIN_TLS_RECV,             0
    .quad .Lbi_t_rcvb;   .long BUILTIN_TLS_RECV_BYTES,       0
    .quad .Lbi_t_ver;    .long BUILTIN_TLS_VERSION,          0
    .quad .Lbi_t_cls;    .long BUILTIN_TLS_CLOSE,            0
    .quad .Lbi_t_dconn;  .long BUILTIN_TLS_DTLS_CONNECT,     0
    .quad .Lbi_t_dlstn;  .long BUILTIN_TLS_DTLS_LISTEN,      0
    .quad .Lbi_t_dacc;   .long BUILTIN_TLS_DTLS_ACCEPT,      0
    .quad .Lbi_t_wrap;   .long BUILTIN_TLS_WRAP_FD,          0
    .quad 0, 0
.Lbi_encoding_tab:
    .quad .Lbi_e_b64e;  .long BUILTIN_ENC_B64_ENC,        0
    .quad .Lbi_e_b64d;  .long BUILTIN_ENC_B64_DEC,        0
    .quad .Lbi_e_hexe;  .long BUILTIN_ENC_HEX_ENC,        0
    .quad .Lbi_e_hexd;  .long BUILTIN_ENC_HEX_DEC,        0
    .quad 0, 0
.Lbi_time_tab:
    .quad .Lbi_t_ns;    .long BUILTIN_TIME_NOW_NS,        0
    .quad .Lbi_t_ums;   .long BUILTIN_TIME_UNIX_MS,       0
    .quad .Lbi_t_usec;  .long BUILTIN_TIME_UNIX_SEC,      0
    .quad .Lbi_t_slpu;  .long BUILTIN_TIME_SLEEP_US,      0
    .quad 0, 0
.Lbi_rand_tab:
    .quad .Lbi_rn_seed; .long BUILTIN_RAND_SEED,          0
    .quad .Lbi_rn_u64;  .long BUILTIN_RAND_U64,           0
    .quad .Lbi_rn_i64;  .long BUILTIN_RAND_I64,           0
    .quad .Lbi_rn_rng;  .long BUILTIN_RAND_RANGE,         0
    .quad .Lbi_rn_f64;  .long BUILTIN_RAND_F64,           0
    .quad .Lbi_rn_sec;  .long BUILTIN_RAND_SECURE_U64,    0
    .quad 0, 0
.Lbi_path_tab:
    .quad .Lbi_p_join;  .long BUILTIN_PATH_JOIN,          0
    .quad .Lbi_p_base;  .long BUILTIN_PATH_BASENAME,      0
    .quad .Lbi_p_dir;   .long BUILTIN_PATH_DIRNAME,       0
    .quad .Lbi_p_ext;   .long BUILTIN_PATH_EXT,           0
    .quad 0, 0
.Lbi_net_shut: .asciz "shutdown"
.Lbi_os_cpu:   .asciz "cpuCount"
.Lbi_os_plat:  .asciz "platform"
.Lbi_os_arch:  .asciz "arch"
.Lbi_os_kill:  .asciz "kill"
.Lbi_os_tmp:   .asciz "tempDir"
.Lbi_c_sha:    .asciz "sha256"
.Lbi_c_sha1:   .asciz "sha1"
.Lbi_c_sha384: .asciz "sha384"
.Lbi_c_sha512: .asciz "sha512"
.Lbi_c_hm384:  .asciz "hmacSha384"
.Lbi_c_hm512:  .asciz "hmacSha512"
.Lbi_c_hkext:  .asciz "hkdfExtract"
.Lbi_c_hkexp:  .asciz "hkdfExpand"
.Lbi_c_a128e:  .asciz "aes128GcmEncrypt"
.Lbi_c_a128d:  .asciz "aes128GcmDecrypt"
.Lbi_c_a256e:  .asciz "aes256GcmEncrypt"
.Lbi_c_a256d:  .asciz "aes256GcmDecrypt"
.Lbi_c_cce:    .asciz "chacha20Poly1305Encrypt"
.Lbi_c_ccd:    .asciz "chacha20Poly1305Decrypt"
.Lbi_c_xpub:   .asciz "x25519Public"
.Lbi_c_xshr:   .asciz "x25519Shared"
.Lbi_c_edpub:  .asciz "ed25519Public"
.Lbi_c_edsig:  .asciz "ed25519Sign"
.Lbi_c_edver:  .asciz "ed25519Verify"
.Lbi_c_p2pub:  .asciz "p256Public"
.Lbi_c_p2shr:  .asciz "p256Shared"
.Lbi_gz_comp:  .asciz "compress"
.Lbi_gz_dec:   .asciz "decompress"
.Lbi_gz_def:   .asciz "deflate"
.Lbi_gz_inf:   .asciz "inflate"
.Lbi_gz_crc:   .asciz "crc32"
.Lbi_net_res:  .asciz "resolve"
.Lbi_net_res6: .asciz "resolve6"
.Lbi_net_tl6:  .asciz "tcpListen6"
.Lbi_net_tc6:  .asciz "tcpConnect6"
.Lbi_net_ub6:  .asciz "udpBind6"
.Lbi_net_us6:  .asciz "udpSendTo6"
.Lbi_net_ur6:  .asciz "udpRecvFrom6"
.Lbi_t_conn:   .asciz "connect"
.Lbi_t_connv:  .asciz "connectVersion"
.Lbi_t_lstn:   .asciz "listen"
.Lbi_t_lstnv:  .asciz "listenVersion"
.Lbi_t_acc:    .asciz "accept"
.Lbi_t_snd:    .asciz "send"
.Lbi_t_sndb:   .asciz "sendBytes"
.Lbi_t_rcv:    .asciz "recv"
.Lbi_t_rcvb:   .asciz "recvBytes"
.Lbi_t_ver:    .asciz "protocolVersion"
.Lbi_t_cls:    .asciz "close"
.Lbi_t_dconn:  .asciz "dtlsConnect"
.Lbi_t_dlstn:  .asciz "dtlsListen"
.Lbi_t_dacc:   .asciz "dtlsAccept"
.Lbi_t_wrap:   .asciz "wrapFd"
.Lbi_c_shab:   .asciz "sha256Bytes"
.Lbi_c_hmac:   .asciz "hmacSha256"
.Lbi_c_randb:  .asciz "randomBytes"
.Lbi_c_md5:    .asciz "md5"
.Lbi_c_md5b:   .asciz "md5Bytes"
.Lbi_e_b64e:   .asciz "base64Encode"
.Lbi_e_b64d:   .asciz "base64Decode"
.Lbi_e_hexe:   .asciz "hexEncode"
.Lbi_e_hexd:   .asciz "hexDecode"
.Lbi_t_ns:     .asciz "nowNs"
.Lbi_t_ums:    .asciz "unixMs"
.Lbi_t_usec:   .asciz "unixSec"
.Lbi_t_slpu:   .asciz "sleepUs"
.Lbi_rn_seed:  .asciz "seed"
.Lbi_rn_u64:   .asciz "u64"
.Lbi_rn_i64:   .asciz "i64"
.Lbi_rn_rng:   .asciz "range"
.Lbi_rn_f64:   .asciz "f64"
.Lbi_rn_sec:   .asciz "secureU64"
.Lbi_p_join:   .asciz "join"
.Lbi_p_base:   .asciz "basename"
.Lbi_p_dir:    .asciz "dirname"
.Lbi_p_ext:    .asciz "ext"
.Lbi_j_val:   .asciz "validate"
.Lbi_j_has:   .asciz "has"
.Lbi_j_gstr:  .asciz "getStr"
.Lbi_j_gint:  .asciz "getInt"
.Lbi_j_gflt:  .asciz "getFloat"
.Lbi_j_gbool: .asciz "getBool"
.Lbi_j_graw:  .asciz "getRaw"
.Lbi_j_gpath: .asciz "getPath"
.Lbi_j_alen:  .asciz "arrayLen"
.Lbi_j_aget:  .asciz "arrayGet"
.Lbi_j_sstr:  .asciz "stringifyStr"
.Lbi_j_min:   .asciz "minify"
.Lbi_j_cnt:   .asciz "countMatches"
.Lbi_r_test:  .asciz "test"
.Lbi_r_find:  .asciz "find"
.Lbi_r_fidx:  .asciz "findIndex"
.Lbi_r_cnt:   .asciz "count"
.Lbi_r_fall:  .asciz "findAll"
.Lbi_r_repl:  .asciz "replace"
.Lbi_r_repla: .asciz "replaceAll"
.Lbi_r_split: .asciz "split"
.balign 8
.Lbi_uefi_tab:
    .quad .Lbi_uefi_arch;    .long BUILTIN_UEFI_ARCH,      0
    .quad .Lbi_uefi_vendor;  .long BUILTIN_UEFI_VENDOR,    0
    .quad .Lbi_uefi_smaj;    .long BUILTIN_UEFI_SPEC_MAJ,  0
    .quad .Lbi_uefi_smin;    .long BUILTIN_UEFI_SPEC_MIN,  0
    .quad .Lbi_uefi_fwrev;   .long BUILTIN_UEFI_FW_REV,    0
    .quad .Lbi_uefi_mem;     .long BUILTIN_UEFI_MEM_BYTES, 0
    .quad .Lbi_uefi_st;      .long BUILTIN_UEFI_SYSTAB,    0
    .quad .Lbi_uefi_ih;      .long BUILTIN_UEFI_IMGH,      0
    .quad .Lbi_uefi_clr;     .long BUILTIN_UEFI_CLEAR,     0
    .quad .Lbi_uefi_col;     .long BUILTIN_UEFI_SETCOLOR,  0
    .quad .Lbi_uefi_cur;     .long BUILTIN_UEFI_SETCURSOR, 0
    .quad .Lbi_uefi_enc;     .long BUILTIN_UEFI_EN_CURSOR, 0
    .quad .Lbi_uefi_rk;      .long BUILTIN_UEFI_READ_KEY,  0
    .quad .Lbi_uefi_wk;      .long BUILTIN_UEFI_WAIT_KEY,  0
    .quad .Lbi_uefi_slp;     .long BUILTIN_UEFI_SLEEP_MS,  0
    .quad .Lbi_uefi_reb;     .long BUILTIN_UEFI_REBOOT,    0
    .quad .Lbi_uefi_shd;     .long BUILTIN_UEFI_SHUTDOWN,  0
    .quad .Lbi_uefi_fex;     .long BUILTIN_UEFI_FEXISTS,   0
    .quad .Lbi_uefi_fsz;     .long BUILTIN_UEFI_FSIZE,     0
    .quad .Lbi_uefi_rf;      .long BUILTIN_UEFI_READFILE,  0
    .quad .Lbi_uefi_cmd;     .long BUILTIN_UEFI_CMDLINE,   0
    .quad .Lbi_uefi_boot;    .long BUILTIN_UEFI_BOOTIMG,   0
    .quad .Lbi_uefi_gw;      .long BUILTIN_UEFI_GOP_W,     0
    .quad .Lbi_uefi_gh;      .long BUILTIN_UEFI_GOP_H,     0
    .quad .Lbi_uefi_gs;      .long BUILTIN_UEFI_GOP_STRIDE,0
    .quad .Lbi_uefi_gf;      .long BUILTIN_UEFI_GOP_FMT,   0
    .quad .Lbi_uefi_gfb;     .long BUILTIN_UEFI_GOP_FB,    0
    .quad .Lbi_uefi_gsz;     .long BUILTIN_UEFI_GOP_SIZE,  0
    .quad .Lbi_uefi_grect;   .long BUILTIN_UEFI_GOP_RECT,  0
    .quad .Lbi_uefi_apg;     .long BUILTIN_UEFI_ALLOC_PG,  0
    .quad .Lbi_uefi_fpg;     .long BUILTIN_UEFI_FREE_PG,   0
    .quad .Lbi_uefi_ebs;     .long BUILTIN_UEFI_EXIT_BS,   0
    .quad .Lbi_uefi_locp;    .long BUILTIN_UEFI_LOC_PROTO, 0
    .quad .Lbi_uefi_ty;      .long BUILTIN_UEFI_TIME_Y,    0
    .quad .Lbi_uefi_tmo;     .long BUILTIN_UEFI_TIME_MO,   0
    .quad .Lbi_uefi_td;      .long BUILTIN_UEFI_TIME_D,    0
    .quad .Lbi_uefi_th;      .long BUILTIN_UEFI_TIME_H,    0
    .quad .Lbi_uefi_tmi;     .long BUILTIN_UEFI_TIME_MI,   0
    .quad .Lbi_uefi_ts;      .long BUILTIN_UEFI_TIME_S,    0
    .quad .Lbi_uefi_wf;      .long BUILTIN_UEFI_WRITEFILE,  0
    .quad .Lbi_uefi_rmf;     .long BUILTIN_UEFI_REMOVEFILE, 0
    .quad .Lbi_uefi_mkd;     .long BUILTIN_UEFI_MKDIR,      0
    .quad .Lbi_uefi_ld;      .long BUILTIN_UEFI_LISTDIR,    0
    .quad .Lbi_uefi_rfb;     .long BUILTIN_UEFI_READ_BYTES, 0
    .quad .Lbi_uefi_wfb;     .long BUILTIN_UEFI_WRITE_BYTES,0
    .quad .Lbi_uefi_ccols;   .long BUILTIN_UEFI_CON_COLS,   0
    .quad .Lbi_uefi_crows;   .long BUILTIN_UEFI_CON_ROWS,   0
    .quad .Lbi_uefi_gmcnt;   .long BUILTIN_UEFI_GOP_MCNT,   0
    .quad .Lbi_uefi_gmode;   .long BUILTIN_UEFI_GOP_MODE,   0
    .quad .Lbi_uefi_gmw;     .long BUILTIN_UEFI_GOP_MW,     0
    .quad .Lbi_uefi_gmh;     .long BUILTIN_UEFI_GOP_MH,     0
    .quad .Lbi_uefi_gsetm;   .long BUILTIN_UEFI_GOP_SETM,   0
    .quad .Lbi_uefi_gvar;    .long BUILTIN_UEFI_GETVAR,     0
    .quad .Lbi_uefi_svar;    .long BUILTIN_UEFI_SETVAR,     0
    .quad .Lbi_uefi_dvar;    .long BUILTIN_UEFI_DELVAR,     0
    .quad .Lbi_uefi_sboot;   .long BUILTIN_UEFI_SECBOOT,    0
    .quad .Lbi_uefi_cfgt;    .long BUILTIN_UEFI_CFGTAB,     0
    .quad .Lbi_uefi_wdog;    .long BUILTIN_UEFI_WATCHDOG,   0
    .quad 0, 0

SEC_RODATA

.Le_unsafe_code:     .asciz "E0101"
.Le_unsafe_op_title: .asciz "memory safety violation: unsafe operation in safe context"
.Le_unsafe_op_cause: .asciz "Luma is memory-safe by default; raw memory/hardware calls are blocked outside unsafe blocks"
.Le_unsafe_op_help:  .asciz "wrap this statement inside an explicit 'unsafe { ... }' block or use a safe abstraction"
.Le_unsafe_var_title:.asciz "memory safety violation: unsafe binding accessed outside unsafe block"
.Le_unsafe_var_cause:.asciz "this variable was explicitly declared with 'unsafe const' or 'unsafe let' and cannot be touched in safe code"
.Le_unsafe_var_help: .asciz "access this binding inside 'unsafe { ... }', or re-declare it as a safe 'const' or 'let' binding"
.Le_unsafe_fn_title: .asciz "memory safety violation: calling 'unsafe function' outside unsafe block"
.Le_unsafe_fn_cause: .asciz "functions marked 'unsafe function' uphold manual safety invariants that the compiler cannot verify"

.Le_sync_lifetime_code:  .asciz "E0204"
.Le_sync_lifetime_title: .asciz "this sync handle was already freed"
.Le_sync_lifetime_cause: .asciz "freeing a handle invalidates every alias of that handle"
.Le_sync_lifetime_help:  .asciz "free the handle once, after its last use"

.Le_borrow_code:     .asciz "E0205"
.Le_borrow_title:    .asciz "cannot borrow a slice and pass the same vector as a mutable parameter"
.Le_borrow_cause:    .asciz "growing or replacing the vector can invalidate the slice"
.Le_borrow_help:     .asciz "finish the mutation first, pass a separate buffer, or remove mut from the vector parameter"

.Le_immut_code:      .asciz "E0201"
.Le_immut_title:     .asciz "cannot assign to immutable binding"
.Le_immut_cause:     .asciz "variables declared with 'const' (and function parameters) are immutable"
.Le_immut_help:      .asciz "change 'const' to 'let' if you intend to mutate this variable"

.Le_dup_code:        .asciz "E0202"
.Le_dup_var_title:   .asciz "duplicate variable declaration in the same scope"
.Le_dup_var_cause:   .asciz "a binding with this exact name already exists in the current lexical block"
.Le_dup_var_help:    .asciz "choose a distinct variable name, or reassign the existing 'let' variable"
.Le_dup_fn_title:    .asciz "duplicate function definition"
.Le_dup_fn_cause:    .asciz "another function with the same name was already defined in this module"
.Le_dup_fn_help:     .asciz "rename one of the functions or remove the duplicate definition"
.Le_dup_imp_title:   .asciz "imported name is already taken"
.Le_dup_imp_cause:   .asciz "this file already has a function or another import with this name"
.Le_dup_imp_help:    .asciz "import it under another name: import { f as other_name } from \"./file.lm\";"
.Le_imp_code:        .asciz "E0306"
.Le_imp_none_title:  .asciz "imported function does not exist"
.Le_imp_none_cause:  .asciz "the imported file defines no function with this name"
.Le_imp_none_help:   .asciz "check the spelling, or add 'export function <name>(...)' to the imported file"
.Le_imp_priv_title:  .asciz "imported function is not exported"
.Le_imp_priv_cause:  .asciz "functions are private to their file unless declared with 'export function'"
.Le_imp_priv_help:   .asciz "add 'export' before 'function' where the function is defined"

.Le_undef_var_code:  .asciz "E0301"
.Le_undef_var_title: .asciz "use of undeclared variable"
.Le_undef_var_cause: .asciz "no variable with this name is visible in the current or enclosing scope"
.Le_undef_var_help:  .asciz "declare it first with 'const <name> = <value>;' or 'let <name> = <value>;'"

.Le_undef_fn_code:   .asciz "E0302"
.Le_undef_fn_title:  .asciz "call to undeclared function"
.Le_undef_fn_cause:  .asciz "no function or builtin with this name exists in this compilation unit"
.Le_undef_fn_help:   .asciz "define 'function <name>(...) { ... }' or check built-in names (print, println, memRead, memWrite)"

.Le_arity_code:      .asciz "E0303"
.Le_arity_title:     .asciz "wrong number of arguments in function call"
.Le_arity_cause:     .asciz "the argument count passed here does not match the function parameter list"
.Le_arity_help:      .asciz "add or remove arguments so the call matches the function signature shown at 'defined at'"

.Le_ty_code:         .asciz "E0401"
.Le_default_title:   .asciz "parameter default has the wrong type"
.Le_default_cause:   .asciz "the literal does not match the declared parameter type"
.Le_default_help:    .asciz "use a matching literal or change the parameter type"
.Le_ty_let_title:    .asciz "type mismatch in variable initialization"
.Le_ty_let_cause:    .asciz "the initializer expression type does not match the explicit type annotation"
.Le_ty_let_help:     .asciz "update the type annotation or change the initializer expression to match"
.Le_ty_as_title:     .asciz "type mismatch in variable assignment"
.Le_ty_as_cause:     .asciz "the right-hand value type differs from the variable's declared type"
.Le_ty_as_help:      .asciz "assign a value matching the variable's type shown at 'defined at'"
.Le_ty_ret_title:    .asciz "return expression type does not match function return type"
.Le_ty_ret_cause:    .asciz "this function declares a different return type than the expression returned here"
.Le_ty_ret_help:     .asciz "return a value of the declared type or update the function's ': <type>' signature"
.Le_ty_op_title:     .asciz "invalid operand type for this operator"
.Le_ty_op_cause:     .asciz "arithmetic, bitwise, shift and ordering operators require integer operands"
.Le_ty_op_help:      .asciz "use integer operands; bool values only support ==, !=, &&, || and !"
.Le_ty_mix_title:    .asciz "mismatched operand types"
.Le_ty_mix_cause:    .asciz "the operands have different types and neither converts to the other without losing information"
.Le_ty_mix_help:     .asciz "convert one side explicitly with `as`, e.g. `x as i64`"
.Le_neg_title:       .asciz "cannot negate an unsigned value"
.Le_neg_cause:       .asciz "unsigned integer types (u8, u16, u32, u64) cannot hold negative values"
.Le_neg_help:        .asciz "cast to a signed type first, e.g. `-(x as i64)`"
.Le_cast_title:      .asciz "invalid cast"
.Le_cast_cause:      .asciz "`as` converts integer or bool values to integer types only"
.Le_cast_help:       .asciz "check the source and target types of this conversion"
.Le_arr_ret_title:   .asciz "unsupported array or slice return type"
.Le_arr_ret_cause:   .asciz "fixed arrays require a direct synchronous Luma call on hosted x86-64 or ARM64"
.Le_arr_ret_help:    .asciz "use a named helper function returning a fixed array or fill a mutable slice parameter"
.Le_arr_no_ret:      .asciz "array result must be returned on every path"
.Le_arr_no_ret_cause: .asciz "falling through would leave the result array uninitialized"
.Le_arr_no_ret_help: .asciz "end the function with a return or return from both branches of an if"
.Le_arr_param_title: .asciz "array parameters are not supported; use a slice"
.Le_arr_param_cause: .asciz "arrays are passed to functions as slices (pointer + length), not copied"
.Le_arr_param_help:  .asciz "write the parameter as `xs: readonly T[]`, or `xs: T[]` to modify the caller's array"
.Le_slice_var_title: .asciz "slices cannot be stored in variables yet"
.Le_slice_var_cause: .asciz "a slice parameter refers to the caller's array; v0.2 only allows using it directly"
.Le_slice_var_help:  .asciz "index the parameter directly, e.g. `xs[i]`, or loop with `for (const v of xs)`"
.Le_roslice_title:   .asciz "cannot modify elements through a read-only slice"
.Le_roslice_cause:   .asciz "`readonly T[]` slice parameters cannot be modified"
.Le_roslice_help:    .asciz "declare the parameter as `T[]` (without `readonly`) if the function should modify the array"
.Le_loop_opt_title:  .asciz "loop may use a null optional on a later iteration"
.Le_loop_opt_cause:  .asciz "a write in the loop invalidates an earlier null check"
.Le_loop_opt_help:   .asciz "check the optional inside the loop before using its value"
.Le_optlen_title:    .asciz "cannot call .len() on a possible null string"
.Le_optlen_cause:    .asciz "this value has type str?"
.Le_optlen_help:     .asciz "check for null first or supply a default with ??"
.Le_noindex_title:   .asciz "this value cannot be indexed"
.Le_noindex_cause:   .asciz "only arrays and slices support `[index]` and `.len()`"
.Le_noindex_help:    .asciz "declare an array, e.g. `const xs = [1, 2, 3];`"
.Le_idx_type_title:  .asciz "array index must be an integer"
.Le_idx_type_cause:  .asciz "elements are addressed by integer position starting at 0"
.Le_idx_type_help:   .asciz "use an integer expression as the index"
.Le_oob_code:        .asciz "E0403"
.Le_oob_title:       .asciz "array index is out of bounds"
.Le_oob_cause:       .asciz "this constant index is outside the array, whose valid indices are 0 to length - 1"
.Le_oob_help:        .asciz "use an index between 0 and the array length minus one"
.Le_elem_title:      .asciz "array element type mismatch"
.Le_elem_cause:      .asciz "every element must have the array's element type (integers, bool or str)"
.Le_elem_help:       .asciz "make all elements the same type, or convert with `as`"
.Le_arrlen_title:    .asciz "array literal length does not match the declared type"
.Le_arrlen_cause:    .asciz "the number of elements must equal N in `T[N]`"
.Le_arrlen_help:     .asciz "add or remove elements, use `[value; N]`, or change N"
.Le_arrcount_title:  .asciz "array length must be between 1 and 65535"
.Le_arrcount_cause:  .asciz "arrays have a fixed size that is stored on the stack"
.Le_arrcount_help:   .asciz "use a length from 1 to 65535"
.Le_arrlit_title:    .asciz "array literals require a binding, assignment or fixed-array return"
.Le_arrlit_cause:    .asciz "an array literal needs storage for its elements"
.Le_arrlit_help:     .asciz "write `const xs = [1, 2, 3];` and use `xs`"
.Le_foreach_title:   .asciz "`for .. of` needs a range or an array"
.Le_foreach_cause:   .asciz "write `for (const i of a..b)` for numbers or `for (const v of xs)` for an array or slice variable"
.Le_foreach_help:    .asciz "loop over a range or an array variable"
.Le_slicearg_title:  .asciz "argument must be an array or slice with the same element type"
.Le_slicearg_cause:  .asciz "slice parameters take an array or slice variable whose element type matches exactly"
.Le_slicearg_help:   .asciz "pass an array variable of the matching element type"
.Le_mutarg_title:    .asciz "cannot pass an immutable array as `T[]`"
.Le_mutarg_cause:    .asciz "the function may modify the elements, but the array was declared with `const` or `readonly`"
.Le_mutarg_help:     .asciz "declare the array with `let` or change the parameter to `readonly T[]`"
.Le_print_title:     .asciz "print accepts integers, bool and str"
.Le_print_cause:     .asciz "arrays and slices cannot be printed directly"
.Le_print_help:      .asciz "print elements one at a time, e.g. `for (const v of xs) { println(v); }`"
.Le_lit_code:        .asciz "E0402"
.Le_lit_title:       .asciz "integer literal does not fit in the expected type"
.Le_lit_cause:       .asciz "the value is outside the range of the integer type required here"
.Le_lit_help:        .asciz "use a wider type, or check the limits with constants like u8.MAX and i32.MIN"
.Le_ty_arg_title:    .asciz "argument type mismatch in function call"
.Le_ty_strcmp_title: .asciz "ordered comparison and logical operators are not supported on 'str' values"
.Le_ty_strcmp_cause: .asciz "only '==' and '!=' are supported on str values (ordered <, <=, >, >= are not supported)"
.Le_ty_strcmp_help:  .asciz "use '==' or '!=' (or strEq(a, b)) to compare strings"
.Le_mut_param_title: .asciz "'mut' parameter modifier is only supported for struct types"
.Le_mut_param_cause: .asciz "slices already express mutability via 'T[]' vs 'readonly T[]', and scalar parameters are passed by value"
.Le_mut_param_help:  .asciz "use 'mut p: StructName' for mutable struct parameters, or 'T[]' for mutable slices"
.Le_mut_arg_title:   .asciz "cannot pass immutable value to 'mut' parameter"
.Le_mut_arg_cause:   .asciz "the callee parameter is declared 'mut' and may mutate the struct in place"
.Le_mut_arg_help:    .asciz "declare the variable with 'let' instead of 'const' (or pass a 'mut' struct parameter)"
.Le_m_undef_title:   .asciz "unknown method on this type"
.Le_m_undef_cause:   .asciz "this type does not provide the requested method"
.Le_m_undef_help:    .asciz "str supports .len(), .slice(a, b), .startsWith(s), .endsWith(s), .contains(s), .indexOf(s), .toString(); scalars support .toString()"
.Le_np_code:         .asciz "E0304"
.Le_ext_count:       .asciz "too many foreign function parameters"
.Le_ext_limit:       .asciz "extern calls support up to 16 scalar arguments"
.Le_ext_reduce:      .asciz "use a wrapper accepting 16 or fewer arguments"
.Le_dll_name:        .asciz "invalid extern library name"
.Le_dll_chars:       .asciz "expected \"C\" or a .dll filename containing only ASCII letters, digits, dots, underscores and hyphens"
.Le_dll_example:     .asciz "use a DLL name without a path, e.g. extern \"kernel32.dll\" function GetCurrentProcessId(): u32;"
.Le_dll_target:      .asciz "DLL import requires windows-x86_64"
.Le_dll_platform:    .asciz "this target does not support Windows x64 DLL calls"
.Le_dll_build:       .asciz "compile with --target windows-x86_64"
.Le_dll_type:        .asciz "unsupported Windows x64 foreign function signature"
.Le_dll_scalar:      .asciz "only scalar arguments and scalar or void returns are supported"
.Le_dll_ptr:         .asciz "pass a pointer to a buffer with addrOf instead of an aggregate"
.Le_np_title:        .asciz "function has more than 6 parameters"
.Le_np_cause:        .asciz "v0.1 passes arguments only in the 6 System V registers (rdi, rsi, rdx, rcx, r8, r9)"
.Le_np_help:         .asciz "reduce the parameter count to 6 or fewer, e.g. by splitting the function"
.Le_ty_arg_cause:    .asciz "the argument expression type does not match the parameter type in the callee signature"
.Le_ty_arg_help:     .asciz "pass a value matching the callee's parameter type shown at 'defined at'"
.Le_ty_range_title:  .asciz "range bounds in 'for .. of' must be integers"
.Le_ty_range_cause:  .asciz "start..end ranges iterate over integer indices (i64), not strings"
.Le_ty_range_help:   .asciz "use integer expressions for both bounds, e.g. 'for (const i of 0..10)'"
.Le_loop_code:       .asciz "E0203"
.Le_loop_title:      .asciz "'break' or 'continue' used outside of a loop"
.Le_loop_cause:      .asciz "loop control statements are only valid inside a 'for' or 'while' loop body"
.Le_loop_help:       .asciz "move this statement inside a loop, or use 'return' to exit a function"
.Le_ver_code:        .asciz "E0502"
.Le_ver_title:       .asciz "source file requires a newer Luma compiler version"
.Le_ver_cause:       .asciz "the '@luma(\"...\")' minimum version requirement is newer than this compiler (check 'luma --version')"
.Le_ver_help:        .asciz "upgrade the Luma compiler or lower the '@luma(\"...\")' version requirement if compatible"
.Le_exh_code:        .asciz "E0404"
.Le_tbound_code:     .asciz "E0405"
.Le_tbound_title:    .asciz "type does not satisfy required trait bound"
.Le_tbound_cause:    .asciz "a generic type argument must implement every trait listed in its bound"
.Le_tbound_help:     .asciz "add 'impl TraitName for TypeName { ... }' for this type"
.Le_exh_title:       .asciz "non-exhaustive switch on enum"
.Le_exh_cause:       .asciz "not all variants of this enum are handled and there is no 'default:' arm"
.Le_exh_help:        .asciz "add a 'case' for every missing variant, or add a 'default:' arm"
.Le_sw_scrut_title:  .asciz "switch expression must be an integer, bool, or enum"
.Le_sw_scrut_cause:  .asciz "switch supports integer types, bool, and enums"
.Le_sw_scrut_help:   .asciz "switch on an integer, bool, or enum value"
.Le_sw_pat_title:    .asciz "switch case pattern does not match the switched type"
.Le_sw_pat_cause:    .asciz "case patterns must match the type of the expression in switch(...)"
.Le_sw_pat_help:     .asciz "use integer/bool literals for scalar switches or Enum.Variant patterns for enum switches"
.Le_sw_enum_title:   .asciz "case pattern names a different enum than the switched value"
.Le_sw_enum_cause:   .asciz "the qualified enum type in this case does not match the enum being switched on"
.Le_sw_var_title:    .asciz "unknown variant in enum switch case"
.Le_sw_var_cause:    .asciz "no variant with this name exists in the switched enum"
.Le_sw_arity_title:  .asciz "wrong number of payload bindings in enum switch case"
.Le_sw_arity_cause:  .asciz "the destructuring pattern binds a different number of fields than the variant declares"
.Le_sw_arity_help:   .asciz "match the exact number of payload fields in the variant definition (use '_' to ignore a field)"
.Le_ev_arity_title:  .asciz "wrong number of payload values for enum variant"
.Le_ev_arity_cause:  .asciz "this variant expects a different number of payload arguments"
.Le_ev_arity_help:   .asciz "pass one argument per field declared on this enum variant"
.Le_not_struct_title:.asciz "field access on a non-struct value"
.Le_not_struct_cause:.asciz "only struct values have named fields"
.Le_not_struct_help: .asciz "declare a struct type or check the expression before '.'"
.Le_sf_unk_title:    .asciz "unknown field on struct"
.Le_sf_unk_cause:    .asciz "no field with this name is declared on this struct"
.Le_sf_unk_help:     .asciz "check the field names in the struct definition"
.Le_sf_dup_title:    .asciz "duplicate field in struct literal"
.Le_sf_dup_cause:    .asciz "each field in a struct literal may only be initialized once"
.Le_sf_ty_title:     .asciz "type mismatch in struct field initializer"
.Le_sf_ty_cause:     .asciz "the initializer expression does not match the field's declared type"
.Le_sf_miss_title:   .asciz "missing field in struct literal"
.Le_sf_miss_cause:   .asciz "every field declared on the struct must be initialized (Luma has no uninitialized fields)"
.Le_sf_miss_help:    .asciz "provide values for all fields of this struct"
.Le_infer_title:     .asciz "cannot infer type for 'null' or Result constructor without a type annotation"
.Le_infer_cause:     .asciz "null needs an explicit optional type (e.g. u16?), and ok()/err() need an explicit Result<T, E> type"
.Le_infer_help:      .asciz "add a type annotation, e.g. 'const p: u16? = null;' or 'const r: Result<i64, str> = ok(1);'"
.Le_qq_lhs_title:    .asciz "left operand of '??' must be an optional type (T?)"
.Le_qq_lhs_cause:    .asciz "the nullish coalescing operator '??' unwraps an optional T? with a fallback value"
.Le_qq_lhs_help:     .asciz "use an optional value of type T? on the left side of '??'"
.Le_qq_rhs_title:    .asciz "fallback type of '??' does not match the optional's inner type"
.Le_qq_rhs_cause:    .asciz "the right side of 'a ?? b' must have type T (or T?) when 'a' has type T?"
.Le_qq_rhs_help:     .asciz "provide a fallback value matching the inner type of the optional"
.Le_q_res_title:     .asciz "'?' operator requires a Result<T, E> expression"
.Le_q_res_cause:     .asciz "postfix '?' unwraps ok(v) or propagates err(e) from a Result<T, E>"
.Le_q_res_help:      .asciz "apply '?' to a function call or variable of type Result<T, E>"
.Le_q_fn_title:      .asciz "'?' outside 'try' requires the enclosing function to return a matching Result<T, E>"
.Le_q_fn_cause:      .asciz "this function does not return a Result with the same error type E as the '?' expression"
.Le_q_fn_help:       .asciz "wrap this code in 'try { ... } catch (e) { ... }', or return Result<..., E> from this function"
.Le_try_noq_title:   .asciz "'try' block contains no '?' expression"
.Le_try_noq_cause:   .asciz "the error type of 'catch (e)' is inferred from the '?' expressions inside 'try'"
.Le_try_noq_help:    .asciz "use '?' on a Result<T, E> inside 'try { ... }', or remove the unused try/catch"
.Le_try_mix_title:   .asciz "mismatched error types inside 'try' block"
.Le_try_mix_cause:   .asciz "all '?' expressions inside a single 'try' block must have the same error type E"
.Lbi_fs_rf:          .asciz "readFile"
.Lbi_fs_rb:          .asciz "readBytes"
.Lbi_fs_open_read:   .asciz "openRead"
.Lbi_fs_open_write:  .asciz "openWrite"
.Lbi_fs_open_append: .asciz "openAppend"
.Lbi_fs_read:        .asciz "read"
.Lbi_fs_write:       .asciz "write"
.Le_stream_title:   .asciz "persistent file streams are unavailable on this target"
.Le_stream_cause:   .asciz "fs.openRead/openWrite/openAppend/read/write/close currently require Linux x86_64"
.Le_stream_help:    .asciz "build with --target x86_64"
.Lbi_fs_wb:          .asciz "writeBytes"
.Lbi_fs_replace:     .asciz "replaceBytes"
.Le_replace_title:   .asciz "fs.replaceBytes is unavailable on this target"
.Le_replace_cause:   .asciz "atomic file replacement currently requires Linux x86_64"
.Lbi_fs_we:          .asciz "writeExec"
.Lbi_fs_wf:          .asciz "writeFile"
.Lbi_fs_ex:          .asciz "exists"
.Lbi_fs_rm:          .asciz "remove"
.Lbi_fs_rl:          .asciz "readLine"
.Lbi_fs_mk:          .asciz "mkdir"
.Lbi_fs_rd:          .asciz "rmdir"
.Lbi_fs_id:          .asciz "isDir"
.Lbi_fs_if:          .asciz "isFile"
.Lbi_fs_sz:          .asciz "fileSize"
.Lbi_fs_rn:          .asciz "rename"
.Lbi_fs_ld:          .asciz "listDir"
.Lbi_m_push:         .asciz "push"
.Lbi_m_pop:          .asciz "pop"
.Lbi_m_cap:          .asciz "cap"
.Lbi_m_isempty:      .asciz "isEmpty"
.Lbi_m_clear:        .asciz "clear"
.Lbi_m_append:       .asciz "append"
.Lbi_m_app_byte:     .asciz "appendByte"
.Lbi_m_app_int:      .asciz "appendInt"
.Lbi_m_split:        .asciz "split"
.Lbi_m_set:          .asciz "set"
.Lbi_m_get:          .asciz "get"
.Lbi_m_has:          .asciz "has"
.Lbi_m_add:          .asciz "add"
.Lbi_m_remove:       .asciz "remove"
.Lbi_m_trim:         .asciz "trim"
.Lbi_m_replace:      .asciz "replace"
.Lbi_m_upper:        .asciz "toUpper"
.Lbi_m_lower:        .asciz "toLower"
.Lbi_os_ac:          .asciz "argc"
.Lbi_os_ag:          .asciz "arg"
.Lbi_os_as:          .asciz "argStr"
.Lbi_os_ev:          .asciz "env"
.Lbi_os_nm:          .asciz "nowMs"
.Lbi_os_ex:          .asciz "exit"
.Lbi_os_pd:          .asciz "pid"
.Lbi_os_fk:          .asciz "fork"
.Lbi_os_sl:          .asciz "sleepMs"
.Lbi_os_cw:          .asciz "cwd"
.Lbi_os_cd:          .asciz "chdir"
.Lbi_os_xc:          .asciz "exec"
.Lbi_os_xo:          .asciz "execOutput"
.Lbi_os_sm:          .asciz "strMark"
.Lbi_os_sr:          .asciz "strRewind"
.Lbi_os_sa:          .asciz "strAlloc"
.Lbi_os_ps:          .asciz "ptrToStr"
.Le_win_api_title:   .asciz "operation is unavailable on this Windows target"
.Le_win_api_cause:   .asciz "the backend has no Windows implementation for this call"
.Le_win_api_help:    .asciz "use a supported operation or select a target that implements this call"
.Le_recv_bytes_title: .asciz "net.recvBytes is unavailable on this target"
.Le_recv_bytes_cause: .asciz "this backend has no byte socket receiver"
.Le_wait_title:      .asciz "net.waitReadable is unavailable on this target"
.Le_wait_cause:      .asciz "this backend has no socket polling implementation"
.Le_wait_help:       .asciz "target Linux or macOS on x86_64 or ARM64, or Windows x64"
.Le_defer:           .asciz "Unsupported defer statement"
.Le_defer_cause:     .asciz "defer requires a block statement on a hosted x86_64 or ARM64 target."
.Le_defer_help:      .asciz "Move defer into the block body or use explicit cleanup on this target."
.Le_fsos_code:       .asciz "E0501"
.Le_fork_title:      .asciz "os.fork() is unavailable on this target"
.Le_fork_cause:      .asciz "Luma supports fork only on Linux and macOS for x86_64 and ARM64"
.Le_fork_help:       .asciz "choose x86_64, linux-arm64, macos-x86_64 or macos-arm64, or start workers separately"
.Le_fsos_title:      .asciz "'fs' and 'os' modules require a hosted OS target"
.Le_fsos_cause:      .asciz "freestanding targets (linux-kernel, linux-kernel-c, esp32s3-c, mbr, uefi) have no hosted filesystem or process environment"
.Le_fsos_help:       .asciz "compile for a hosted target (x86_64, linux-arm64, macos-arm64, macos-x86_64, or windows-x86_64)"
.Lbi_uefi_arch:      .asciz "arch"
.Lbi_uefi_vendor:    .asciz "vendor"
.Lbi_uefi_smaj:      .asciz "specMajor"
.Lbi_uefi_smin:      .asciz "specMinor"
.Lbi_uefi_fwrev:     .asciz "firmwareRev"
.Lbi_uefi_mem:       .asciz "memoryBytes"
.Lbi_uefi_st:        .asciz "systemTable"
.Lbi_uefi_ih:        .asciz "imageHandle"
.Lbi_uefi_clr:       .asciz "clear"
.Lbi_uefi_col:       .asciz "setColor"
.Lbi_uefi_cur:       .asciz "setCursor"
.Lbi_uefi_enc:       .asciz "enableCursor"
.Lbi_uefi_rk:        .asciz "readKey"
.Lbi_uefi_wk:        .asciz "waitKey"
.Lbi_uefi_slp:       .asciz "sleepMs"
.Lbi_uefi_reb:       .asciz "reboot"
.Lbi_uefi_shd:       .asciz "shutdown"
.Lbi_uefi_fex:       .asciz "fileExists"
.Lbi_uefi_fsz:       .asciz "fileSize"
.Lbi_uefi_rf:        .asciz "readFile"
.Lbi_uefi_cmd:       .asciz "cmdline"
.Lbi_uefi_boot:      .asciz "bootImage"
.Lbi_uefi_gw:        .asciz "gopWidth"
.Lbi_uefi_gh:        .asciz "gopHeight"
.Lbi_uefi_gs:        .asciz "gopStride"
.Lbi_uefi_gf:        .asciz "gopPixelFormat"
.Lbi_uefi_gfb:       .asciz "gopFramebuffer"
.Lbi_uefi_gsz:       .asciz "gopSize"
.Lbi_uefi_grect:     .asciz "gopFillRect"
.Lbi_uefi_apg:       .asciz "allocatePages"
.Lbi_uefi_fpg:       .asciz "freePages"
.Lbi_uefi_ebs:       .asciz "exitBootServices"
.Lbi_uefi_locp:      .asciz "locateProtocol"
.Lbi_uefi_ty:        .asciz "timeYear"
.Lbi_uefi_tmo:       .asciz "timeMonth"
.Lbi_uefi_td:        .asciz "timeDay"
.Lbi_uefi_th:        .asciz "timeHour"
.Lbi_uefi_tmi:       .asciz "timeMinute"
.Lbi_uefi_ts:        .asciz "timeSecond"
.Lbi_uefi_wf:        .asciz "writeFile"
.Lbi_uefi_rmf:       .asciz "removeFile"
.Lbi_uefi_mkd:       .asciz "mkdir"
.Lbi_uefi_ld:        .asciz "listDir"
.Lbi_uefi_rfb:       .asciz "readFileBytes"
.Lbi_uefi_wfb:       .asciz "writeFileBytes"
.Lbi_uefi_ccols:     .asciz "consoleCols"
.Lbi_uefi_crows:     .asciz "consoleRows"
.Lbi_uefi_gmcnt:     .asciz "gopModeCount"
.Lbi_uefi_gmode:     .asciz "gopMode"
.Lbi_uefi_gmw:       .asciz "gopModeWidth"
.Lbi_uefi_gmh:       .asciz "gopModeHeight"
.Lbi_uefi_gsetm:     .asciz "gopSetMode"
.Lbi_uefi_gvar:      .asciz "getVar"
.Lbi_uefi_svar:      .asciz "setVar"
.Lbi_uefi_dvar:      .asciz "deleteVar"
.Lbi_uefi_sboot:     .asciz "secureBoot"
.Lbi_uefi_cfgt:      .asciz "configTable"
.Lbi_uefi_wdog:      .asciz "setWatchdog"
.Le_uefi_title:      .asciz "'uefi' module requires a UEFI target"
.Le_uefi_cause:      .asciz "UEFI firmware queries (SystemTable, BootServices, ConOut) only exist on UEFI PE32+ targets"
.Le_uefi_help:       .asciz "compile with '--target uefi' (x86_64) or '--target uefi-arm64' (AArch64)"
.Lbi_addr_of:        .asciz "addrOf"
.Lbi_fn_ptr:         .asciz "fnPtr"
.Le_ao_lval_title:   .asciz "addrOf() requires a variable, struct field, or array element"
.Le_ao_lval_cause:   .asciz "temporary expressions and literals do not have a stable memory address"
.Le_ao_lval_help:    .asciz "store the value in a variable first, then pass it to addrOf(x)"
.Le_fp_bad_title:    .asciz "fnPtr() requires the name of a defined Luma function"
.Le_fp_bad_cause:    .asciz "only non-extern Luma functions can be converted to a raw function pointer"
.Le_fp_bad_help:     .asciz "pass a defined function name, e.g. 'const cb = fnPtr(onEvent);'"
.Lstr_env_name:      .asciz "__env"
.Lstr_pnames:        .asciz "$p0"
                     .asciz "$p1"
                     .asciz "$p2"
                     .asciz "$p3"
.Lstr_c_xs:          .asciz "$xs"
.Lstr_c_cb:          .asciz "$cb"
.Lstr_c_i:           .asciz "$i"
.Lstr_c_out:         .asciz "$out"
.Lstr_c_v:           .asciz "$v"
.Lbi_m_map:          .asciz "map"
.Lbi_m_filter:       .asciz "filter"
.Lbi_m_reduce:       .asciz "reduce"
.Lbi_m_fold:         .asciz "fold"
.Lbi_m_foreach:      .asciz "forEach"
.Lbi_m_any:          .asciz "any"
.Lbi_m_all:          .asciz "all"
.Lbi_m_find:         .asciz "find"
.Lbi_m_some:         .asciz "some"
.Lbi_m_every:        .asciz "every"
.Lbi_m_find_idx:     .asciz "findIndex"
.Lbi_m_includes:     .asciz "includes"
.Lbi_m_last_idx:     .asciz "lastIndexOf"
.Lbi_m_join:         .asciz "join"
.Lbi_m_concat:       .asciz "concat"
.Lbi_m_torev:        .asciz "toReversed"
.Lbi_m_flatmap:      .asciz "flatMap"
.Lbi_m_sum:          .asciz "sum"
.Lbi_m_sort:         .asciz "sort"
.Lbi_m_reverse:      .asciz "reverse"
.Lbi_m_fill:         .asciz "fill"
.Lbi_m_trim_start:   .asciz "trimStart"
.Lbi_m_trim_end:     .asciz "trimEnd"
.Lbi_m_replace_all:  .asciz "replaceAll"
.Lbi_m_upper_ts:     .asciz "toUpperCase"
.Lbi_m_lower_ts:     .asciz "toLowerCase"
.Lbi_m_repeat:       .asciz "repeat"
.Lbi_m_pad_start:    .asciz "padStart"
.Lbi_m_pad_end:      .asciz "padEnd"
.Lbi_m_char_at:      .asciz "charAt"
.Lbi_m_char_code_at: .asciz "charCodeAt"
.Lstr_c_j:           .asciz "$j"
.Lstr_c_k:           .asciz "$k"
.Lbi_m_unwrap_or:    .asciz "unwrapOr"
.Le_not_callable_title: .asciz "expression is not callable"
.Le_not_callable_cause: .asciz "only functions and closures of type '(...) => R' can be called"
.Le_not_callable_help:  .asciz "check the expression type or pass a function/closure value"
.Le_lam_param_title:    .asciz "cannot infer closure parameter type"
.Le_lam_param_cause:    .asciz "this lambda has no surrounding expected function type to infer its parameter type from"
.Le_lam_param_help:     .asciz "add an explicit parameter type annotation, e.g. '(x: i64) => x * 2'"
.Le_cap_own_title:      .asciz "cannot capture owned collection or slice in closure"
.Le_cap_own_cause:      .asciz "closures capture outer variables by value snapshot; copying a Vec/Map/Set/StringBuilder or borrowed slice would risk use-after-free or double-free"
.Le_cap_own_help:       .asciz "pass the collection or slice as a closure parameter, or capture a scalar/struct/str value instead"
.Le_cap_limit_title:    .asciz "closure captures too many variables"
.Le_cap_limit_cause:    .asciz "a single closure may capture at most 8 outer variables"
.Le_cap_limit_help:     .asciz "group related captured values into a struct before capturing"
.Le_lam_depth_title:    .asciz "closures nested too deeply"
.Le_lam_depth_cause:    .asciz "Luma supports up to 4 levels of nested closure definitions"
.Le_lam_depth_help:     .asciz "extract an inner lambda into a named helper function"
