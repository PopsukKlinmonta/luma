/*
 * compiler/host/luma_x86_64.h
 *
 * Complete 100% Native x86_64 Backend & Cross-Platform Binary Emitters for
 * Luma:
 *   - Full language parity with ARM64: i8..i64, u8..u64, f64/f32 (SSE2), bool,
 * str, structs + impl methods, enums + match, arrays/slices, generics, fn
 * pointers, checked/wrapping/saturating arithmetic, 4 KiB buffered stdout (via
 * r15 = BSS), Heap alloc/free, dynamic Vec, String ops, File I/O, nowNs().
 *   - Binary formats (zero external assembler/linker/Docker):
 *       1. Linux x86_64 static ELF64   (--target linux-x86_64 / x86_64)
 *       2. macOS x86_64 Mach-O 64-bit  (--target macos-x86_64)
 *       3. Windows x86_64 PE32+ (.exe) (--target windows-x86_64 / win64)
 */
#ifndef LUMA_X86_64_H
#define LUMA_X86_64_H

typedef enum { X64_OS_LINUX = 0, X64_OS_MACOS = 1, X64_OS_WINDOWS = 2 } X64OS;

#define X64_MAX_CODE (512 * 1024)
#define X64_MAX_RELOCS 32768

static uint8_t g_x64_code[X64_MAX_CODE];
static uint32_t g_x64_ncode = 0;
static X64OS g_x64_os = X64_OS_LINUX;

typedef struct {
  uint32_t patch_off;
  uint32_t ro_off;
} X64RoReloc;
typedef struct {
  uint32_t patch_off;
  int fn_idx;
} X64CallReloc;
typedef struct {
  uint32_t patch_off;
  int fn_idx;
} X64FnAddrReloc;

static X64RoReloc g_x64_ro_relocs[X64_MAX_RELOCS];
static uint32_t g_x64_nro_relocs = 0;
static X64CallReloc g_x64_call_relocs[X64_MAX_RELOCS];
static uint32_t g_x64_ncall_relocs = 0;
static X64FnAddrReloc g_x64_fnaddr_relocs[4096];
static uint32_t g_x64_nfnaddr_relocs = 0;
static uint32_t g_x64_bss_mov_off = 0; /* offset of `mov r15, imm64` for BSS */
static uint32_t g_x64_win_iat_off =
    0; /* offset of `mov r14, imm64` for Win64 IAT */
static bool g_x64_uses_par = false;
static uint32_t g_x64_rt_aot_par_for = 0;
static int g_x64_reg_idx = 0;
static int g_x64_max_reg = 0;
static bool g_x64_in_par_worker = false;
static const int g_x64_reg_pool[4] = {3, 12, 13, 14}; /* rbx, r12, r13, r14 */

/* Low-level x86_64 byte emitters */
static inline void x8(uint8_t b) {
  if (g_x64_ncode >= X64_MAX_CODE - 32) {
    set_err("error: x86_64 code buffer overflow");
    return;
  }
  g_x64_code[g_x64_ncode++] = b;
}
static inline void x32(uint32_t v) {
  x8(v);
  x8(v >> 8);
  x8(v >> 16);
  x8(v >> 24);
}
static inline void x64(uint64_t v) {
  x32((uint32_t)v);
  x32((uint32_t)(v >> 32));
}
static inline void x_patch32(uint32_t off, uint32_t v) {
  memcpy(g_x64_code + off, &v, 4);
}
static inline void x_patch64(uint32_t off, uint64_t v) {
  memcpy(g_x64_code + off, &v, 8);
}
static inline void x_patch_rel32(uint32_t patch_off, uint32_t target) {
  int32_t rel = (int32_t)target - (int32_t)(patch_off + 4);
  x_patch32(patch_off, (uint32_t)rel);
}

/* x86_64 Register indices: RAX=0, RCX=1, RDX=2, RBX=3, RSP=4, RBP=5, RSI=6,
 * RDI=7, R8..R15=8..15 */
static inline void x_rex(bool w, int r, int x, int b) {
  x8(0x40u | (w ? 8u : 0u) | ((r & 8) ? 4u : 0u) | ((x & 8) ? 2u : 0u) |
     ((b & 8) ? 1u : 0u));
}
static void x_mov_rr(int dst, int src) {
  if (dst != src) {
    x_rex(true, src, 0, dst);
    x8(0x89);
    x8(0xC0 | ((src & 7) << 3) | (dst & 7));
  }
}
static void x_mov_ri64(int dst, uint64_t imm) {
  if (imm == 0) {
    if (dst >= 8)
      x_rex(false, dst, 0, dst);
    x8(0x31);
    x8(0xC0 | ((dst & 7) << 3) | (dst & 7));
    return;
  }
  if (imm <= 0x7FFFFFFFULL) {
    if (dst >= 8)
      x_rex(false, 0, 0, dst);
    x8(0xB8 | (dst & 7));
    x32((uint32_t)imm);
    return;
  }
  x_rex(true, 0, 0, dst);
  x8(0xB8 | (dst & 7));
  x64(imm);
}
static void x_push(int r) {
  if (r >= 8)
    x8(0x41);
  x8(0x50 | (r & 7));
}
static void x_pop(int r) {
  if (r >= 8)
    x8(0x41);
  x8(0x58 | (r & 7));
}
static void x_ret(void) { x8(0xC3); }
static void x_syscall(void) {
  x8(0x0F);
  x8(0x05);
}
static void x_add_rr(int d, int s) {
  x_rex(true, s, 0, d);
  x8(0x01);
  x8(0xC0 | ((s & 7) << 3) | (d & 7));
}
static void x_sub_rr(int d, int s) {
  x_rex(true, s, 0, d);
  x8(0x29);
  x8(0xC0 | ((s & 7) << 3) | (d & 7));
}
static void x_and_rr(int d, int s) {
  x_rex(true, s, 0, d);
  x8(0x21);
  x8(0xC0 | ((s & 7) << 3) | (d & 7));
}
static void x_or_rr(int d, int s) {
  x_rex(true, s, 0, d);
  x8(0x09);
  x8(0xC0 | ((s & 7) << 3) | (d & 7));
}
static void x_xor_rr(int d, int s) {
  x_rex(true, s, 0, d);
  x8(0x31);
  x8(0xC0 | ((s & 7) << 3) | (d & 7));
}
static void x_cmp_rr(int a, int b) {
  x_rex(true, b, 0, a);
  x8(0x39);
  x8(0xC0 | ((b & 7) << 3) | (a & 7));
}
static void x_test_rr(int a, int b) {
  x_rex(true, b, 0, a);
  x8(0x85);
  x8(0xC0 | ((b & 7) << 3) | (a & 7));
}
static void x_imul_rr(int d, int s) {
  x_rex(true, d, 0, s);
  x8(0x0F);
  x8(0xAF);
  x8(0xC0 | ((d & 7) << 3) | (s & 7));
}
static void x_imul_rri32(int d, int s, int32_t imm) {
  x_rex(true, d, 0, s);
  x8(0x69);
  x8(0xC0 | ((d & 7) << 3) | (s & 7));
  x32((uint32_t)imm);
}
static void x_add_ri32(int d, int32_t imm) {
  x_rex(true, 0, 0, d);
  x8(0x81);
  x8(0xC0 | (d & 7));
  x32((uint32_t)imm);
}
static void x_sub_ri32(int d, int32_t imm) {
  x_rex(true, 0, 0, d);
  x8(0x81);
  x8(0xE8 | (d & 7));
  x32((uint32_t)imm);
}
static void x_cmp_ri32(int d, int32_t imm) {
  x_rex(true, 0, 0, d);
  x8(0x81);
  x8(0xF8 | (d & 7));
  x32((uint32_t)imm);
}
static void x_neg(int d) {
  x_rex(true, 0, 0, d);
  x8(0xF7);
  x8(0xD8 | (d & 7));
}
static void x_not(int d) {
  x_rex(true, 0, 0, d);
  x8(0xF7);
  x8(0xD0 | (d & 7));
}
static void x_shl_cl(int d) {
  x_rex(true, 0, 0, d);
  x8(0xD3);
  x8(0xE0 | (d & 7));
}
static void x_shr_cl(int d) {
  x_rex(true, 0, 0, d);
  x8(0xD3);
  x8(0xE8 | (d & 7));
}
static void x_sar_cl(int d) {
  x_rex(true, 0, 0, d);
  x8(0xD3);
  x8(0xF8 | (d & 7));
}
static void x_shl_i(int d, uint8_t s) {
  x_rex(true, 0, 0, d);
  x8(0xC1);
  x8(0xE0 | (d & 7));
  x8(s);
}
static void x_shr_i(int d, uint8_t s) {
  x_rex(true, 0, 0, d);
  x8(0xC1);
  x8(0xE8 | (d & 7));
  x8(s);
}
static void x_cqo(void) {
  x8(0x48);
  x8(0x99);
}
static void x_idiv(int r) {
  x_rex(true, 0, 0, r);
  x8(0xF7);
  x8(0xF8 | (r & 7));
}
static void x_div(int r) {
  x_rex(true, 0, 0, r);
  x8(0xF7);
  x8(0xF0 | (r & 7));
}
static void x_mul(int r) {
  x_rex(true, 0, 0, r);
  x8(0xF7);
  x8(0xE0 | (r & 7));
} /* rdx:rax = rax * r */
static void x_call_r(int r) {
  if (r >= 8)
    x8(0x41);
  x8(0xFF);
  x8(0xD0 | (r & 7));
}
static void x_jmp_r(int r) {
  if (r >= 8)
    x8(0x41);
  x8(0xFF);
  x8(0xE0 | (r & 7));
}
static void x_test_ri32(int r, int32_t imm) {
  x_rex(true, 0, 0, r);
  x8(0xF7);
  x8(0xC0 | (r & 7));
  x32((uint32_t)imm);
}
static uint32_t x_lea_rip_ph(int dst) {
  x_rex(true, dst, 0, 0);
  x8(0x8D);
  x8(0x05 | ((dst & 7) << 3));
  uint32_t p = g_x64_ncode;
  x32(0);
  return p;
}

/* Memory [base + disp32] */
static void x_modrm_disp32(int reg, int base, int32_t disp) {
  x8(0x80 | ((reg & 7) << 3) | (base & 7));
  if ((base & 7) == 4)
    x8(0x24); /* SIB for RSP/R12 */
  x32((uint32_t)disp);
}
static void x_ld64(int dst, int base, int32_t disp) {
  x_rex(true, dst, 0, base);
  x8(0x8B);
  x_modrm_disp32(dst, base, disp);
}
static void x_st64(int base, int32_t disp, int src) {
  x_rex(true, src, 0, base);
  x8(0x89);
  x_modrm_disp32(src, base, disp);
}
static void x_lea(int dst, int base, int32_t disp) {
  x_rex(true, dst, 0, base);
  x8(0x8D);
  x_modrm_disp32(dst, base, disp);
}
static void x_ld32u(int dst, int base, int32_t disp) {
  x_rex(false, dst, 0, base);
  x8(0x8B);
  x_modrm_disp32(dst, base, disp);
}
static void x_ld8u_base_idx(int dst, int base, int idx) {
  /* movzx dst, byte [base + idx] (base != rbp/r13, idx != rsp) */
  x_rex(true, dst, idx, base);
  x8(0x0F);
  x8(0xB6);
  x8(0x04 | ((dst & 7) << 3));
  x8(((idx & 7) << 3) | (base & 7));
}
static void x_st8_base_idx(int base, int idx, int src) {
  x_rex(false, src, idx, base);
  x8(0x88);
  x8(0x04 | ((src & 7) << 3));
  x8(((idx & 7) << 3) | (base & 7));
}

/* Jumps / branches (rel32) — cc: E=4, NE=5, B=2, AE=3, BE=6, A=7, L=0xC,
 * GE=0xD, LE=0xE, G=0xF, O=0, NO=1 */
static uint32_t x_jmp_ph(void) {
  x8(0xE9);
  uint32_t p = g_x64_ncode;
  x32(0);
  return p;
}
static uint32_t x_jcc_ph(uint8_t cc) {
  x8(0x0F);
  x8(0x80 | cc);
  uint32_t p = g_x64_ncode;
  x32(0);
  return p;
}
static uint32_t x_call_ph(void) {
  x8(0xE8);
  uint32_t p = g_x64_ncode;
  x32(0);
  return p;
}
static void x_jmp_to(uint32_t tgt) {
  uint32_t p = x_jmp_ph();
  x_patch_rel32(p, tgt);
}
static void x_jcc_to(uint8_t cc, uint32_t tgt) {
  uint32_t p = x_jcc_ph(cc);
  x_patch_rel32(p, tgt);
}
static void x_call_to(uint32_t tgt) {
  uint32_t p = x_call_ph();
  x_patch_rel32(p, tgt);
}
static void x_setcc_rax(uint8_t cc) {
  x8(0x0F);
  x8(0x90 | cc);
  x8(0xC0);
  x8(0x48);
  x8(0x0F);
  x8(0xB6);
  x8(0xC0);
}

/* SSE2 Floating-Point Encoders (xmm0, xmm1) */
static void x_movq_xmm_r(int xm, int r) {
  x8(0x66);
  x_rex(true, xm, 0, r);
  x8(0x0F);
  x8(0x6E);
  x8(0xC0 | ((xm & 7) << 3) | (r & 7));
}
static void x_movq_r_xmm(int r, int xm) {
  x8(0x66);
  x_rex(true, xm, 0, r);
  x8(0x0F);
  x8(0x7E);
  x8(0xC0 | ((xm & 7) << 3) | (r & 7));
}
static void x_addsd(int d, int s) {
  x8(0xF2);
  x8(0x0F);
  x8(0x58);
  x8(0xC0 | ((d & 7) << 3) | (s & 7));
}
static void x_subsd(int d, int s) {
  x8(0xF2);
  x8(0x0F);
  x8(0x5C);
  x8(0xC0 | ((d & 7) << 3) | (s & 7));
}
static void x_mulsd(int d, int s) {
  x8(0xF2);
  x8(0x0F);
  x8(0x59);
  x8(0xC0 | ((d & 7) << 3) | (s & 7));
}
static void x_divsd(int d, int s) {
  x8(0xF2);
  x8(0x0F);
  x8(0x5E);
  x8(0xC0 | ((d & 7) << 3) | (s & 7));
}
static void x_ucomisd(int a, int b) {
  x8(0x66);
  x8(0x0F);
  x8(0x2E);
  x8(0xC0 | ((a & 7) << 3) | (b & 7));
}
static void x_cvtsi2sd(int xm, int r) {
  x8(0xF2);
  x_rex(true, xm, 0, r);
  x8(0x0F);
  x8(0x2A);
  x8(0xC0 | ((xm & 7) << 3) | (r & 7));
}
static void x_cvttsd2si(int r, int xm) {
  x8(0xF2);
  x_rex(true, r, 0, xm);
  x8(0x0F);
  x8(0x2C);
  x8(0xC0 | ((r & 7) << 3) | (xm & 7));
}
static void x_cvtsd2ss(int d, int s) {
  x8(0xF2);
  x8(0x0F);
  x8(0x5A);
  x8(0xC0 | ((d & 7) << 3) | (s & 7));
}
static void x_cvtss2sd(int d, int s) {
  x8(0xF3);
  x8(0x0F);
  x8(0x5A);
  x8(0xC0 | ((d & 7) << 3) | (s & 7));
}

static void x_emit_load_rodata(int dst, uint32_t ro_off) {
  /* mov dst, imm64 (patched with exact rodata VA!) */
  x_rex(true, 0, 0, dst);
  x8(0xB8 | (dst & 7));
  if (g_x64_nro_relocs < X64_MAX_RELOCS)
    g_x64_ro_relocs[g_x64_nro_relocs++] = (X64RoReloc){g_x64_ncode, ro_off};
  x64(0);
}

static void x_truncate(int r, TyKind k) {
  switch (k) {
  case TY_I8:
    x_rex(true, r, 0, r);
    x8(0x0F);
    x8(0xBE);
    x8(0xC0 | ((r & 7) << 3) | (r & 7));
    break;
  case TY_I16:
    x_rex(true, r, 0, r);
    x8(0x0F);
    x8(0xBF);
    x8(0xC0 | ((r & 7) << 3) | (r & 7));
    break;
  case TY_I32:
    x_rex(true, r, 0, r);
    x8(0x63);
    x8(0xC0 | ((r & 7) << 3) | (r & 7));
    break;
  case TY_U8:
    x_rex(true, r, 0, r);
    x8(0x0F);
    x8(0xB6);
    x8(0xC0 | ((r & 7) << 3) | (r & 7));
    break;
  case TY_U16:
    x_rex(true, r, 0, r);
    x8(0x0F);
    x8(0xB7);
    x8(0xC0 | ((r & 7) << 3) | (r & 7));
    break;
  case TY_U32:
    x_rex(false, r, 0, r);
    x8(0x89);
    x8(0xC0 | ((r & 7) << 3) | (r & 7));
    break;
  default:
    break;
  }
}

/* ---------- x86_64 Runtime Stubs (Linux / macOS / Windows x64) ----------
 * r15 = BSS base (16 KiB): [r15+0] = out_len, [r15+8..4103] = out_buf
 * On Windows x64: r14 = IAT base:
 *   [r14+0]=GetStdHandle, [r14+8]=WriteFile, [r14+16]=ExitProcess,
 *   [r14+24]=VirtualAlloc, [r14+32]=VirtualFree, [r14+40]=GetTickCount64
 */
static uint32_t g_x64_rt_flush, g_x64_rt_write_buf, g_x64_rt_print_i64,
    g_x64_rt_print_u64, g_x64_rt_print_f64;
static uint32_t g_x64_rt_alloc, g_x64_rt_free, g_x64_rt_vec_new,
    g_x64_rt_vec_push, g_x64_rt_vec_get, g_x64_rt_vec_set, g_x64_rt_vec_free;
static uint32_t g_x64_rt_str_eq, g_x64_rt_str_concat, g_x64_rt_read_file,
    g_x64_rt_write_file, g_x64_rt_write_bytes, g_x64_rt_now_ns;
static uint32_t g_x64_rt_parse_ipv4, g_x64_rt_net_tcp_listen,
    g_x64_rt_net_tcp_accept, g_x64_rt_net_tcp_connect;
static uint32_t g_x64_rt_net_recv, g_x64_rt_net_udp_bind,
    g_x64_rt_net_udp_sendto;

static void x_syscall_checked(uint64_t mac_num, uint64_t lin_num) {
  x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? (0x2000000ULL | mac_num) : lin_num);
  x_syscall();
  if (g_x64_os == X64_OS_MACOS) {
    uint32_t ok = x_jcc_ph(3); /* jnc (CF=0 => success) */
    x_neg(0);                  /* rax = -errno */
    x_patch_rel32(ok, g_x64_ncode);
  }
}

static void x_pack_sockaddr_x64(int32_t sp_disp, int port_r, int ip_r) {
  x_mov_rr(8, port_r);
  x_mov_ri64(10, 0xFF);
  x_and_rr(8, 10);
  x_shl_i(8, 8);
  x_mov_rr(9, port_r);
  x_shr_i(9, 8);
  x_and_rr(9, 10);
  x_or_rr(8, 9);
  x_shl_i(8, 16);
  x_mov_ri64(9, g_x64_os == X64_OS_MACOS ? 0x0210ULL : 0x0002ULL);
  x_or_rr(8, 9);
  x_mov_rr(9, ip_r);
  x_shl_i(9, 32);
  x_or_rr(8, 9);
  x_st64(4, sp_disp, 8);
  x_mov_ri64(9, 0);
  x_st64(4, sp_disp + 8, 9);
}
static uint32_t g_x64_rt_trap_ovf, g_x64_rt_trap_div0, g_x64_rt_trap_shf,
    g_x64_rt_trap_oob;

static void x_emit_raw_write(int fd_val, int buf_reg, int len_reg) {
  /* Preserves nothing except r14/r15/rbx/rbp; writes buf_reg[0..len_reg) to fd
   * (1=stdout, 2=stderr) */
  if (g_x64_os == X64_OS_WINDOWS) {
    x_push(buf_reg);
    x_push(len_reg);
    x_sub_ri32(4, 48); /* shadow space + written out */
    x_mov_ri64(
        1, (uint64_t)(fd_val == 2
                          ? -12LL
                          : -11LL)); /* STD_OUTPUT_HANDLE=-11, STD_ERROR=-12 */
    x_ld64(0, 14, 0);
    x_call_r(0);      /* GetStdHandle */
    x_mov_rr(1, 0);   /* rcx = handle */
    x_ld64(2, 4, 56); /* rdx = buf */
    x_ld64(8, 4, 48); /* r8  = len */
    x_lea(9, 4, 40);  /* r9  = &written */
    x_mov_ri64(0, 0);
    x_st64(4, 32, 0); /* 5th arg lpOverlapped = NULL */
    x_ld64(0, 14, 8);
    x_call_r(0); /* WriteFile */
    x_add_ri32(4, 48);
    x_pop(len_reg);
    x_pop(buf_reg);
  } else {
    x_mov_rr(6, buf_reg);
    x_mov_rr(2, len_reg);
    x_mov_ri64(7, (uint64_t)fd_val);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x2000004ULL : 1ULL);
    x_syscall();
  }
}

static void x_emit_exit(int code) {
  if (g_x64_os == X64_OS_WINDOWS) {
    x_sub_ri32(4, 40);
    x_mov_ri64(1, (uint64_t)code);
    x_ld64(0, 14, 16);
    x_call_r(0); /* ExitProcess */
  } else {
    x_mov_ri64(7, (uint64_t)code);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x2000001ULL : 60ULL);
    x_syscall();
  }
}

static void x64_emit_runtime_stubs(void) {
  uint32_t m = g_rt_mask;
  if (m & RT_PRINT_BOOL) {
    g_ro_true = rodata_add("true", 4);
    g_ro_false = rodata_add("false", 5);
  }
  if (m & RT_PRINT_IO) g_ro_nl = rodata_add("\n", 1);
  if (m & RT_PRINT_F64) {
    g_ro_dot = rodata_add(".", 1);
    g_ro_minus = rodata_add("-", 1);
  }
  if (m & RT_TRAP_OVF) g_ro_ovf = rodata_add("error: integer overflow\n", 24);
  if (m & RT_TRAP_DIV0) g_ro_div0 = rodata_add("error: division by zero\n", 24);
  if (m & RT_TRAP_SHF) g_ro_shf = rodata_add("error: shift amount out of range\n", 33);
  if (m & RT_TRAP_OOB) {
    g_ro_oob1 = rodata_add("error: index out of bounds (index ", 34);
    g_ro_oob2 = rodata_add(", length ", 9);
    g_ro_oob3 = rodata_add(")\n", 2);
  }

  if (m & RT_PRINT_IO) {
  /* rt_flush() */
  g_x64_rt_flush = g_x64_ncode;
  x_push(5);
  x_mov_rr(5, 4);
  x_ld64(10, 15, 0); /* len */
  x_test_rr(10, 10);
  uint32_t fz = x_jcc_ph(4); /* je */
  x_lea(11, 15, 8);
  x_emit_raw_write(1, 11, 10);
  x_mov_ri64(0, 0);
  x_st64(15, 0, 0);
  x_patch_rel32(fz, g_x64_ncode);
  x_pop(5);
  x_ret();

  /* rt_write_buf(rdi=src, rsi=len) */
  g_x64_rt_write_buf = g_x64_ncode;
  x_push(5);
  x_mov_rr(5, 4);
  x_push(3);
  x_push(12);
  x_mov_rr(3, 7);
  x_mov_rr(12, 6);  /* rbx=src, r12=len */
  x_ld64(8, 15, 0); /* out_len */
  x_mov_rr(9, 8);
  x_add_rr(9, 12);
  x_cmp_ri32(9, 4096);
  uint32_t fits = x_jcc_ph(6); /* jbe */
  x_call_to(g_x64_rt_flush);
  x_mov_ri64(8, 0);
  x_cmp_ri32(12, 4096);
  uint32_t sm = x_jcc_ph(2); /* jb */
  x_emit_raw_write(1, 3, 12);
  x_pop(12);
  x_pop(3);
  x_pop(5);
  x_ret();
  x_patch_rel32(sm, g_x64_ncode);
  x_patch_rel32(fits, g_x64_ncode);
  x_lea(9, 15, 8);
  x_add_rr(9, 8); /* dst = r15 + 8 + out_len */
  x_mov_ri64(10, 0);
  uint32_t cp = g_x64_ncode;
  x_cmp_rr(10, 12);
  uint32_t cpd = x_jcc_ph(3); /* jae */
  x_ld8u_base_idx(0, 3, 10);
  x_st8_base_idx(9, 10, 0);
  x_add_ri32(10, 1);
  x_jmp_to(cp);
  x_patch_rel32(cpd, g_x64_ncode);
  x_add_rr(8, 12);
  x_st64(15, 0, 8);
  x_pop(12);
  x_pop(3);
  x_pop(5);
  x_ret();
  } /* end RT_PRINT_IO */

  if (m & RT_PRINT_U64) {
  /* rt_print_u64(rdi=val, rsi=add_nl) */
  g_x64_rt_print_u64 = g_x64_ncode;
  x_push(5);
  x_mov_rr(5, 4);
  x_sub_ri32(4, 64);
  x_lea(8, 5, -4);
  x_mov_rr(9, 8); /* r8=end, r9=cur */
  x_test_rr(6, 6);
  uint32_t sn1 = x_jcc_ph(4);
  x_sub_ri32(9, 1);
  x_mov_ri64(0, '\n');
  x_mov_ri64(10, 0);
  x_st8_base_idx(9, 10, 0);
  x_patch_rel32(sn1, g_x64_ncode);
  x_mov_rr(0, 7);
  x_mov_ri64(11, 10);
  x_test_rr(0, 0);
  uint32_t nz1 = x_jcc_ph(5);
  x_sub_ri32(9, 1);
  x_mov_ri64(0, '0');
  x_mov_ri64(10, 0);
  x_st8_base_idx(9, 10, 0);
  uint32_t du = x_jmp_ph();
  x_patch_rel32(nz1, g_x64_ncode);
  uint32_t lpu = g_x64_ncode;
  x_mov_ri64(2, 0);
  x_div(11); /* rax=q, rdx=rem */
  x_add_ri32(2, '0');
  x_sub_ri32(9, 1);
  x_mov_ri64(10, 0);
  x_st8_base_idx(9, 10, 2);
  x_test_rr(0, 0);
  x_jcc_to(5, lpu);
  x_patch_rel32(du, g_x64_ncode);
  x_mov_rr(7, 9);
  x_mov_rr(6, 8);
  x_sub_rr(6, 9);
  x_call_to(g_x64_rt_write_buf);
  x_add_ri32(4, 64);
  x_pop(5);
  x_ret();
  } /* end RT_PRINT_U64 */

  if (m & RT_PRINT_I64) {
  /* rt_print_i64(rdi=val, rsi=add_nl) */
  g_x64_rt_print_i64 = g_x64_ncode;
  x_push(5);
  x_mov_rr(5, 4);
  x_push(3);
  x_sub_ri32(4, 72);
  x_mov_ri64(3, 0);
  x_test_rr(7, 7);
  uint32_t nn = x_jcc_ph(0xD); /* jge */
  x_mov_ri64(3, 1);
  x_neg(7);
  x_patch_rel32(nn, g_x64_ncode);
  x_lea(8, 5, -12);
  x_mov_rr(9, 8);
  x_test_rr(6, 6);
  uint32_t sn2 = x_jcc_ph(4);
  x_sub_ri32(9, 1);
  x_mov_ri64(0, '\n');
  x_mov_ri64(10, 0);
  x_st8_base_idx(9, 10, 0);
  x_patch_rel32(sn2, g_x64_ncode);
  x_mov_rr(0, 7);
  x_mov_ri64(11, 10);
  x_test_rr(0, 0);
  uint32_t nz2 = x_jcc_ph(5);
  x_sub_ri32(9, 1);
  x_mov_ri64(0, '0');
  x_mov_ri64(10, 0);
  x_st8_base_idx(9, 10, 0);
  uint32_t di = x_jmp_ph();
  x_patch_rel32(nz2, g_x64_ncode);
  uint32_t lpi = g_x64_ncode;
  x_mov_ri64(2, 0);
  x_div(11);
  x_add_ri32(2, '0');
  x_sub_ri32(9, 1);
  x_mov_ri64(10, 0);
  x_st8_base_idx(9, 10, 2);
  x_test_rr(0, 0);
  x_jcc_to(5, lpi);
  x_patch_rel32(di, g_x64_ncode);
  x_test_rr(3, 3);
  uint32_t nm = x_jcc_ph(4);
  x_sub_ri32(9, 1);
  x_mov_ri64(0, '-');
  x_mov_ri64(10, 0);
  x_st8_base_idx(9, 10, 0);
  x_patch_rel32(nm, g_x64_ncode);
  x_mov_rr(7, 9);
  x_mov_rr(6, 8);
  x_sub_rr(6, 9);
  x_call_to(g_x64_rt_write_buf);
  x_add_ri32(4, 72);
  x_pop(3);
  x_pop(5);
  x_ret();
  } /* end RT_PRINT_I64 */

  if (m & RT_PRINT_F64) {
  /* rt_print_f64(rdi=double_bits, rsi=add_nl) */
  g_x64_rt_print_f64 = g_x64_ncode;
  x_push(5);
  x_mov_rr(5, 4);
  x_push(3);
  x_push(12);
  x_push(13);
  x_sub_ri32(4, 56);
  x_mov_rr(3, 7);
  x_mov_rr(12, 6);
  x_mov_rr(0, 3);
  x_shr_i(0, 63);
  x_test_rr(0, 0);
  uint32_t fp_pos = x_jcc_ph(4);
  x_mov_ri64(0, 0x7FFFFFFFFFFFFFFFULL);
  x_and_rr(3, 0);
  x_emit_load_rodata(7, g_ro_minus);
  x_mov_ri64(6, 1);
  x_call_to(g_x64_rt_write_buf);
  x_patch_rel32(fp_pos, g_x64_ncode);
  x_movq_xmm_r(0, 3);
  x_mov_ri64(0, 0x412E848000000000ULL);
  x_movq_xmm_r(1, 0);
  x_mulsd(0, 1);
  x_mov_ri64(0, 0x3FE0000000000000ULL);
  x_movq_xmm_r(1, 0);
  x_addsd(0, 1);
  x_cvttsd2si(0, 0); /* rax = scaled */
  x_mov_ri64(11, 1000000);
  x_mov_ri64(2, 0);
  x_div(11); /* rax=ip, rdx=frac */
  x_mov_rr(13, 2);
  x_mov_rr(7, 0);
  x_mov_ri64(6, 0);
  x_call_to(g_x64_rt_print_u64);
  x_emit_load_rodata(7, g_ro_dot);
  x_mov_ri64(6, 1);
  x_call_to(g_x64_rt_write_buf);
  x_lea(8, 5, -32);
  x_mov_rr(9, 8);
  x_mov_rr(0, 13);
  x_mov_ri64(11, 10);
  x_mov_ri64(1, 6);
  uint32_t flp = g_x64_ncode;
  x_mov_ri64(2, 0);
  x_div(11);
  x_add_ri32(2, '0');
  x_sub_ri32(9, 1);
  x_mov_ri64(10, 0);
  x_st8_base_idx(9, 10, 2);
  x_sub_ri32(1, 1);
  x_test_rr(1, 1);
  x_jcc_to(5, flp);
  uint32_t tlp = g_x64_ncode;
  x_mov_rr(0, 8);
  x_sub_rr(0, 9);
  x_cmp_ri32(0, 1);
  uint32_t td1 = x_jcc_ph(6);
  x_mov_rr(1, 8);
  x_sub_ri32(1, 1);
  x_mov_ri64(10, 0);
  x_ld8u_base_idx(0, 1, 10);
  x_cmp_ri32(0, '0');
  uint32_t td2 = x_jcc_ph(5);
  x_mov_rr(8, 1);
  x_jmp_to(tlp);
  x_patch_rel32(td1, g_x64_ncode);
  x_patch_rel32(td2, g_x64_ncode);
  x_mov_rr(7, 9);
  x_mov_rr(6, 8);
  x_sub_rr(6, 9);
  x_call_to(g_x64_rt_write_buf);
  x_test_rr(12, 12);
  uint32_t fnl = x_jcc_ph(4);
  x_emit_load_rodata(7, g_ro_nl);
  x_mov_ri64(6, 1);
  x_call_to(g_x64_rt_write_buf);
  x_patch_rel32(fnl, g_x64_ncode);
  x_add_ri32(4, 56);
  x_pop(13);
  x_pop(12);
  x_pop(3);
  x_pop(5);
  x_ret();
  } /* end RT_PRINT_F64 */

  if (m & RT_ALLOC) {
  /* rt_alloc(rdi=bytes) -> rax */
  g_x64_rt_alloc = g_x64_ncode;
  x_add_ri32(7, 4095);
  x_shr_i(7, 12);
  x_shl_i(7, 12);
  x_test_rr(7, 7);
  uint32_t anz = x_jcc_ph(5);
  x_mov_ri64(7, 4096);
  x_patch_rel32(anz, g_x64_ncode);
  if (g_x64_os == X64_OS_WINDOWS) {
    x_push(5);
    x_mov_rr(5, 4);
    x_sub_ri32(4, 40);
    x_mov_ri64(1, 0);
    x_mov_rr(2, 7);
    x_mov_ri64(8, 0x3000);
    x_mov_ri64(9, 4); /* MEM_COMMIT|RESERVE, PAGE_RW */
    x_ld64(0, 14, 24);
    x_call_r(0);
    x_add_ri32(4, 40);
    x_pop(5);
    x_ret();
  } else {
    x_mov_rr(6, 7);
    x_mov_ri64(7, 0);
    x_mov_ri64(2, 3);
    x_mov_ri64(10, g_x64_os == X64_OS_MACOS ? 0x1002ULL : 0x22ULL);
    x_mov_ri64(8, (uint64_t)-1LL);
    x_mov_ri64(9, 0);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x20000C5ULL : 9ULL);
    x_syscall();
    x_ret();
  }

  /* rt_free(rdi=ptr, rsi=bytes) */
  g_x64_rt_free = g_x64_ncode;
  if (g_x64_os == X64_OS_WINDOWS) {
    x_push(5);
    x_mov_rr(5, 4);
    x_sub_ri32(4, 40);
    x_mov_rr(1, 7);
    x_mov_ri64(2, 0);
    x_mov_ri64(8, 0x8000); /* MEM_RELEASE */
    x_ld64(0, 14, 32);
    x_call_r(0);
    x_add_ri32(4, 40);
    x_pop(5);
    x_ret();
  } else {
    x_add_ri32(6, 4095);
    x_shr_i(6, 12);
    x_shl_i(6, 12);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x2000049ULL : 11ULL);
    x_syscall();
    x_ret();
  }
  } /* end RT_ALLOC */

  if (m & RT_VEC) {
  /* rt_vec_new() -> rax */
  g_x64_rt_vec_new = g_x64_ncode;
  x_push(3);
  x_mov_ri64(7, 4096);
  x_call_to(g_x64_rt_alloc);
  x_mov_rr(3, 0);
  x_mov_ri64(7, 4096);
  x_call_to(g_x64_rt_alloc);
  x_st64(3, 0, 0);
  x_mov_ri64(0, 0);
  x_st64(3, 8, 0);
  x_mov_ri64(0, 512);
  x_st64(3, 16, 0);
  x_mov_rr(0, 3);
  x_pop(3);
  x_ret();

  /* rt_vec_push(rdi=v, rsi=val) */
  g_x64_rt_vec_push = g_x64_ncode;
  x_push(3);
  x_push(12);
  x_push(13);
  x_mov_rr(3, 7);
  x_mov_rr(12, 6);
  x_ld64(8, 3, 8);
  x_ld64(9, 3, 16);
  x_cmp_rr(8, 9);
  uint32_t vpok = x_jcc_ph(2); /* jb */
  x_mov_rr(13, 9);
  x_shl_i(13, 1); /* new_cap */
  x_mov_rr(7, 13);
  x_shl_i(7, 3);
  x_call_to(g_x64_rt_alloc); /* rax=new_buf */
  x_ld64(8, 3, 0);
  x_ld64(9, 3, 8);
  x_mov_ri64(10, 0);
  uint32_t vpcp = g_x64_ncode;
  x_cmp_rr(10, 9);
  uint32_t vpcd = x_jcc_ph(3);
  x_mov_rr(11, 10);
  x_shl_i(11, 3);
  x_mov_rr(1, 8);
  x_add_rr(1, 11);
  x_ld64(2, 1, 0);
  x_mov_rr(1, 0);
  x_add_rr(1, 11);
  x_st64(1, 0, 2);
  x_add_ri32(10, 1);
  x_jmp_to(vpcp);
  x_patch_rel32(vpcd, g_x64_ncode);
  x_push(0);
  x_ld64(7, 3, 0);
  x_ld64(6, 3, 16);
  x_shl_i(6, 3);
  x_call_to(g_x64_rt_free);
  x_pop(0);
  x_st64(3, 0, 0);
  x_st64(3, 16, 13);
  x_patch_rel32(vpok, g_x64_ncode);
  x_ld64(8, 3, 0);
  x_ld64(9, 3, 8);
  x_mov_rr(10, 9);
  x_shl_i(10, 3);
  x_add_rr(8, 10);
  x_st64(8, 0, 12);
  x_add_ri32(9, 1);
  x_st64(3, 8, 9);
  x_pop(13);
  x_pop(12);
  x_pop(3);
  x_ret();

  /* rt_vec_get(rdi=v, rsi=idx) -> rax */
  g_x64_rt_vec_get = g_x64_ncode;
  x_ld64(8, 7, 0);
  x_ld64(9, 7, 8);
  x_cmp_rr(6, 9);
  uint32_t vgok = x_jcc_ph(2);
  x_mov_rr(7, 6);
  x_mov_rr(6, 9);
  x_jmp_to(g_x64_rt_trap_oob);
  x_patch_rel32(vgok, g_x64_ncode);
  x_shl_i(6, 3);
  x_add_rr(8, 6);
  x_ld64(0, 8, 0);
  x_ret();

  /* rt_vec_set(rdi=v, rsi=idx, rdx=val) */
  g_x64_rt_vec_set = g_x64_ncode;
  x_ld64(8, 7, 0);
  x_ld64(9, 7, 8);
  x_cmp_rr(6, 9);
  uint32_t vsok = x_jcc_ph(2);
  x_mov_rr(7, 6);
  x_mov_rr(6, 9);
  x_jmp_to(g_x64_rt_trap_oob);
  x_patch_rel32(vsok, g_x64_ncode);
  x_shl_i(6, 3);
  x_add_rr(8, 6);
  x_st64(8, 0, 2);
  x_ret();

  /* rt_vec_free(rdi=v) */
  g_x64_rt_vec_free = g_x64_ncode;
  x_push(3);
  x_mov_rr(3, 7);
  x_ld64(7, 3, 0);
  x_ld64(6, 3, 16);
  x_shl_i(6, 3);
  x_call_to(g_x64_rt_free);
  x_mov_rr(7, 3);
  x_mov_ri64(6, 4096);
  x_call_to(g_x64_rt_free);
  x_pop(3);
  x_ret();
  } /* end RT_VEC */

  if (m & RT_STR_EQ) {
  /* rt_str_eq(rdi=p1, rsi=l1, rdx=p2, rcx=l2) -> rax */
  g_x64_rt_str_eq = g_x64_ncode;
  x_cmp_rr(6, 1);
  uint32_t sn = x_jcc_ph(5);
  x_mov_ri64(8, 0);
  uint32_t slp = g_x64_ncode;
  x_cmp_rr(8, 6);
  uint32_t sy = x_jcc_ph(3);
  x_ld8u_base_idx(9, 7, 8);
  x_ld8u_base_idx(10, 2, 8);
  x_cmp_rr(9, 10);
  uint32_t seq_n2 = x_jcc_ph(5);
  x_add_ri32(8, 1);
  x_jmp_to(slp);
  x_patch_rel32(sy, g_x64_ncode);
  x_mov_ri64(0, 1);
  x_ret();
  x_patch_rel32(sn, g_x64_ncode);
  x_patch_rel32(seq_n2, g_x64_ncode);
  x_mov_ri64(0, 0);
  x_ret();
  } /* end RT_STR_EQ */

  if (m & RT_STR_CONCAT) {
  /* rt_str_concat(rdi=p1, rsi=l1, rdx=p2, rcx=l2) -> rax=ptr, rdx=l1+l2 */
  g_x64_rt_str_concat = g_x64_ncode;
  x_push(3);
  x_push(12);
  x_push(13);
  x_push(5);
  x_mov_rr(5, 4);
  x_push(7);
  x_push(6);
  x_push(2);
  x_push(1);
  x_mov_rr(7, 6);
  x_add_rr(7, 1);
  x_add_ri32(7, 1);
  x_call_to(g_x64_rt_alloc);
  x_mov_rr(3, 0);
  x_pop(13);
  x_pop(12);
  x_pop(6);
  x_pop(7); /* r13=l2, r12=p2, rsi=l1, rdi=p1 */
  x_mov_ri64(8, 0);
  uint32_t c1 = g_x64_ncode;
  x_cmp_rr(8, 6);
  uint32_t c1d = x_jcc_ph(3);
  x_ld8u_base_idx(0, 7, 8);
  x_st8_base_idx(3, 8, 0);
  x_add_ri32(8, 1);
  x_jmp_to(c1);
  x_patch_rel32(c1d, g_x64_ncode);
  x_mov_rr(9, 3);
  x_add_rr(9, 6);
  x_mov_ri64(8, 0);
  uint32_t c2 = g_x64_ncode;
  x_cmp_rr(8, 13);
  uint32_t c2d = x_jcc_ph(3);
  x_ld8u_base_idx(0, 12, 8);
  x_st8_base_idx(9, 8, 0);
  x_add_ri32(8, 1);
  x_jmp_to(c2);
  x_patch_rel32(c2d, g_x64_ncode);
  x_mov_ri64(0, 0);
  x_st8_base_idx(9, 13, 0);
  x_mov_rr(0, 3);
  x_mov_rr(2, 6);
  x_add_rr(2, 13);
  x_pop(5);
  x_pop(13);
  x_pop(12);
  x_pop(3);
  x_ret();
  } /* end RT_STR_CONCAT */

  if (m & RT_FILE) {
  /* rt_read_file(rdi=path_ptr, rsi=path_len) -> rax=buf, rdx=len (Linux/macOS)
   */
  g_x64_rt_read_file = g_x64_ncode;
  if (g_x64_os == X64_OS_WINDOWS) {
    x_mov_ri64(0, 0);
    x_mov_ri64(2, 0);
    x_ret();
  } else {
    x_push(5);
    x_mov_rr(5, 4);
    x_push(3);
    x_push(12);
    x_push(13);
    x_sub_ri32(4, 1024);
    x_mov_ri64(8, 0);
    uint32_t rc = g_x64_ncode;
    x_cmp_rr(8, 6);
    uint32_t rcd = x_jcc_ph(3);
    x_ld8u_base_idx(0, 7, 8);
    x_lea(9, 4, 0);
    x_st8_base_idx(9, 8, 0);
    x_add_ri32(8, 1);
    x_jmp_to(rc);
    x_patch_rel32(rcd, g_x64_ncode);
    x_mov_ri64(0, 0);
    x_lea(9, 4, 0);
    x_st8_base_idx(9, 6, 0);
    x_mov_rr(7, 9);
    x_mov_ri64(6, 0);
    x_mov_ri64(2, 0);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x2000005ULL : 2ULL);
    x_syscall();
    x_test_rr(0, 0);
    uint32_t rerr = x_jcc_ph(0xC); /* jl */
    x_mov_rr(3, 0);
    x_mov_ri64(7, 262144);
    x_call_to(g_x64_rt_alloc);
    x_mov_rr(12, 0);
    x_mov_ri64(13, 0);
    uint32_t rlp = g_x64_ncode;
    x_mov_rr(7, 3);
    x_mov_rr(6, 12);
    x_add_rr(6, 13);
    x_mov_ri64(2, 262140);
    x_sub_rr(2, 13);
    x_test_rr(2, 2);
    uint32_t rd1 = x_jcc_ph(0xE);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x2000003ULL : 0ULL);
    x_syscall();
    x_test_rr(0, 0);
    uint32_t rd2 = x_jcc_ph(0xE);
    x_add_rr(13, 0);
    x_jmp_to(rlp);
    x_patch_rel32(rd1, g_x64_ncode);
    x_patch_rel32(rd2, g_x64_ncode);
    x_mov_rr(7, 3);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x2000006ULL : 3ULL);
    x_syscall();
    x_mov_rr(0, 12);
    x_mov_rr(2, 13);
    uint32_t rok = x_jmp_ph();
    x_patch_rel32(rerr, g_x64_ncode);
    x_mov_ri64(0, 0);
    x_mov_ri64(2, 0);
    x_patch_rel32(rok, g_x64_ncode);
    x_add_ri32(4, 1024);
    x_pop(13);
    x_pop(12);
    x_pop(3);
    x_pop(5);
    x_ret();
  }

  /* rt_write_file(rdi=p, rsi=pl, rdx=d, rcx=dl) -> rax */
  g_x64_rt_write_file = g_x64_ncode;
  if (g_x64_os == X64_OS_WINDOWS) {
    x_mov_ri64(0, (uint64_t)-1LL);
    x_ret();
  } else {
    x_push(5);
    x_mov_rr(5, 4);
    x_push(3);
    x_push(12);
    x_push(13);
    x_sub_ri32(4, 1024);
    x_mov_rr(12, 2);
    x_mov_rr(13, 1);
    x_mov_ri64(8, 0);
    uint32_t wc = g_x64_ncode;
    x_cmp_rr(8, 6);
    uint32_t wcd = x_jcc_ph(3);
    x_ld8u_base_idx(0, 7, 8);
    x_lea(9, 4, 0);
    x_st8_base_idx(9, 8, 0);
    x_add_ri32(8, 1);
    x_jmp_to(wc);
    x_patch_rel32(wcd, g_x64_ncode);
    x_mov_ri64(0, 0);
    x_lea(9, 4, 0);
    x_st8_base_idx(9, 6, 0);
    x_mov_rr(7, 9);
    x_mov_ri64(6, g_x64_os == X64_OS_MACOS ? 0x601ULL : 0x241ULL);
    x_mov_ri64(2, 0644);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x2000005ULL : 2ULL);
    x_syscall();
    x_test_rr(0, 0);
    uint32_t werr = x_jcc_ph(0xC);
    x_mov_rr(3, 0);
    x_mov_rr(7, 3);
    x_mov_rr(6, 12);
    x_mov_rr(2, 13);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x2000004ULL : 1ULL);
    x_syscall();
    x_mov_rr(12, 0);
    x_mov_rr(7, 3);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x2000006ULL : 3ULL);
    x_syscall();
    x_mov_rr(0, 12);
    uint32_t wok = x_jmp_ph();
    x_patch_rel32(werr, g_x64_ncode);
    x_mov_ri64(0, (uint64_t)-1LL);
    x_patch_rel32(wok, g_x64_ncode);
    x_add_ri32(4, 1024);
    x_pop(13);
    x_pop(12);
    x_pop(3);
    x_pop(5);
    x_ret();
  }

  /* rt_write_bytes(rdi=path_ptr, rsi=path_len, rdx=vec_ptr) -> rax */
  g_x64_rt_write_bytes = g_x64_ncode;
  x_push(5);
  x_mov_rr(5, 4);
  x_push(3);
  x_push(12);
  x_push(13);
  x_push(7);
  x_push(6);
  x_mov_rr(3, 2);   /* rbx = vec */
  x_ld64(12, 3, 8); /* r12 = v->len */
  x_mov_rr(7, 12);
  x_add_ri32(7, 16);
  x_call_to(g_x64_rt_alloc);
  x_mov_rr(13, 0); /* r13 = byte buf */
  x_ld64(8, 3, 0); /* r8 = v->data */
  x_mov_ri64(9, 0);
  uint32_t wblp = g_x64_ncode;
  x_cmp_rr(9, 12);
  uint32_t wbdn = x_jcc_ph(3);
  x_mov_rr(10, 9);
  x_shl_i(10, 3);
  x_add_rr(10, 8);
  x_ld64(0, 10, 0);
  x_mov_rr(11, 13);
  x_st8_base_idx(11, 9, 0);
  x_add_ri32(9, 1);
  x_jmp_to(wblp);
  x_patch_rel32(wbdn, g_x64_ncode);
  x_pop(6);
  x_pop(7);
  x_mov_rr(2, 13);
  x_mov_rr(1, 12);
  x_call_to(g_x64_rt_write_file);
  x_mov_rr(3, 0);
  x_mov_rr(7, 13);
  x_mov_rr(6, 12);
  x_add_ri32(6, 16);
  x_call_to(g_x64_rt_free);
  x_mov_rr(0, 3);
  x_pop(13);
  x_pop(12);
  x_pop(3);
  x_pop(5);
  x_ret();
  } /* end RT_FILE */

  if (m & RT_TIME) {
  /* rt_now_ns() -> rax */
  g_x64_rt_now_ns = g_x64_ncode;
  if (g_x64_os == X64_OS_WINDOWS) {
    x_push(5);
    x_mov_rr(5, 4);
    x_sub_ri32(4, 40);
    x_ld64(0, 14, 40);
    x_call_r(0); /* GetTickCount64 (ms) */
    x_mov_ri64(1, 1000000);
    x_imul_rr(0, 1);
    x_add_ri32(4, 40);
    x_pop(5);
    x_ret();
  } else {
    x_push(5);
    x_mov_rr(5, 4);
    x_sub_ri32(4, 32);
    x_mov_rr(7, 4);
    x_mov_ri64(6, 0);
    x_mov_ri64(0, g_x64_os == X64_OS_MACOS ? 0x2000074ULL : 96ULL);
    x_syscall();
    x_ld64(0, 4, 0);
    x_ld32u(1, 4, 8);
    x_mov_ri64(2, 1000000000ULL);
    x_imul_rr(0, 2);
    x_mov_ri64(2, 1000ULL);
    x_imul_rr(1, 2);
    x_add_rr(0, 1);
    x_add_ri32(4, 32);
    x_pop(5);
    x_ret();
  }
  } /* end RT_TIME */

  /* Traps */
  if (m & RT_TRAP_OVF) {
  g_x64_rt_trap_ovf = g_x64_ncode;
  if (m & RT_PRINT_IO) x_call_to(g_x64_rt_flush);
  x_emit_load_rodata(8, g_ro_ovf);
  x_mov_ri64(9, 24);
  x_emit_raw_write(2, 8, 9);
  x_emit_exit(101);
  }

  if (m & RT_TRAP_DIV0) {
  g_x64_rt_trap_div0 = g_x64_ncode;
  if (m & RT_PRINT_IO) x_call_to(g_x64_rt_flush);
  x_emit_load_rodata(8, g_ro_div0);
  x_mov_ri64(9, 24);
  x_emit_raw_write(2, 8, 9);
  x_emit_exit(101);
  }

  if (m & RT_TRAP_SHF) {
  g_x64_rt_trap_shf = g_x64_ncode;
  if (m & RT_PRINT_IO) x_call_to(g_x64_rt_flush);
  x_emit_load_rodata(8, g_ro_shf);
  x_mov_ri64(9, 33);
  x_emit_raw_write(2, 8, 9);
  x_emit_exit(101);
  }

  if (m & RT_TRAP_OOB) {
  g_x64_rt_trap_oob = g_x64_ncode;
  if (m & RT_PRINT_IO) x_call_to(g_x64_rt_flush);
  x_emit_load_rodata(8, g_ro_oob1);
  x_mov_ri64(9, 34);
  x_emit_raw_write(2, 8, 9);
  x_emit_load_rodata(8, g_ro_oob3);
  x_mov_ri64(9, 2);
  x_emit_raw_write(2, 8, 9);
  x_emit_exit(101);
  }

  if (m & RT_PAR) {
  /* AOT 16-Core GCD parallel-for bridge for macOS x86_64:
   * x64_rt_aot_par_for(rdi=count, rsi=ctx, rdx=worker, rcx=bss)
   * Uses dyld-bound _dispatch_get_global_queue at [r15+4112] and
   * _dispatch_apply_f at [r15+4120] */
  g_x64_rt_aot_par_for = g_x64_ncode;
  x_push(5);
  x_mov_rr(5, 4);
  x_push(3);
  x_push(12);
  x_sub_ri32(4, 32);
  x_mov_rr(3, 7);   /* rbx = count */
  x_st64(4, 0, 2);  /* pkt[0] = worker */
  x_st64(4, 8, 6);  /* pkt[1] = ctx */
  x_st64(4, 16, 1); /* pkt[2] = bss */
  x_mov_ri64(7, 33);
  x_mov_ri64(6, 0); /* QOS_CLASS_USER_INTERACTIVE = 33 */
  x_ld64(0, 15, 4112);
  x_call_r(0);                          /* rax = queue */
  x_mov_rr(7, 3);                       /* arg0: count */
  x_mov_rr(6, 0);                       /* arg1: queue */
  x_mov_rr(2, 4);                       /* arg2: &pkt */
  uint32_t tramp_lea = x_lea_rip_ph(1); /* arg3: trampoline */
  x_ld64(0, 15, 4120);
  x_call_r(0); /* dispatch_apply_f(count, queue, &pkt, tramp) */
  x_add_ri32(4, 32);
  x_pop(12);
  x_pop(3);
  x_pop(5);
  x_ret();

  /* GCD x86_64 trampoline(rdi=&pkt, rsi=idx) -> tail-jumps to worker(rdi=ctx,
   * rsi=idx, rdx=bss) */
  x_patch_rel32(tramp_lea, g_x64_ncode);
  x_ld64(0, 7, 0);  /* rax = worker */
  x_ld64(2, 7, 16); /* rdx = bss */
  x_ld64(7, 7, 8);  /* rdi = ctx (rsi = idx already!) */
  x_jmp_r(0);
  } /* end RT_PAR */

  /* ---------- Native Zero-Libc POSIX Network Runtime Stubs (Linux x86_64 & macOS x86_64) ---------- */

  if (m & RT_NET_IPV4) {
  /* rt_parse_ipv4(rdi=ptr, rsi=len) -> rax = uint32 IPv4 in network byte order
   * 1-entry BSS cache at [r15+4144]=ptr, [r15+4152]=len, [r15+4160]=ip_net */
  g_x64_rt_parse_ipv4 = g_x64_ncode;
  x_ld64(8, 15, 4144);
  x_cmp_rr(8, 7);
  uint32_t xipc_m1 = x_jcc_ph(5); /* jne */
  x_ld64(8, 15, 4152);
  x_cmp_rr(8, 6);
  uint32_t xipc_m2 = x_jcc_ph(5); /* jne */
  x_ld64(0, 15, 4160);
  x_ret();
  x_patch_rel32(xipc_m1, g_x64_ncode);
  x_patch_rel32(xipc_m2, g_x64_ncode);
  x_mov_ri64(8, 0);  /* r8 = res */
  x_mov_ri64(9, 0);  /* r9 = cur */
  x_mov_ri64(1, 0);  /* rcx = shift */
  x_mov_ri64(10, 0); /* r10 = i */
  uint32_t xip_lp = g_x64_ncode;
  x_cmp_rr(10, 6);
  uint32_t xip_dn = x_jcc_ph(3); /* jae */
  x_ld8u_base_idx(11, 7, 10);
  x_cmp_ri32(11, '.');
  uint32_t xip_nd = x_jcc_ph(5); /* jne */
  x_mov_rr(0, 9);
  x_mov_ri64(2, 0xFF);
  x_and_rr(0, 2);
  x_shl_cl(0);
  x_or_rr(8, 0);
  x_add_ri32(1, 8);
  x_mov_ri64(9, 0);
  uint32_t xip_nx = x_jmp_ph();
  x_patch_rel32(xip_nd, g_x64_ncode);
  x_sub_ri32(11, '0');
  x_cmp_ri32(11, 9);
  uint32_t xip_sk = x_jcc_ph(7); /* ja (> 9 unsigned) */
  x_imul_rri32(9, 9, 10);
  x_add_rr(9, 11);
  x_patch_rel32(xip_sk, g_x64_ncode);
  x_patch_rel32(xip_nx, g_x64_ncode);
  x_add_ri32(10, 1);
  x_jmp_to(xip_lp);
  x_patch_rel32(xip_dn, g_x64_ncode);
  x_mov_rr(0, 9);
  x_mov_ri64(2, 0xFF);
  x_and_rr(0, 2);
  x_shl_cl(0);
  x_or_rr(0, 8);
  /* Cache parsed IP unless ptr is inside BSS or the 64 KiB recv ring buffer */
  x_mov_rr(11, 7);
  x_sub_rr(11, 15);
  x_cmp_ri32(11, 16384);
  uint32_t xipc_nc0 = x_jcc_ph(2); /* jb (< 16384 in BSS) */
  x_ld64(10, 15, 4128);
  x_mov_rr(11, 7);
  x_sub_rr(11, 10);
  x_cmp_ri32(11, 65536);
  uint32_t xipc_nc = x_jcc_ph(2); /* jb (< 65536) */
  x_st64(15, 4144, 7);
  x_st64(15, 4152, 6);
  x_st64(15, 4160, 0);
  x_patch_rel32(xipc_nc0, g_x64_ncode);
  x_patch_rel32(xipc_nc, g_x64_ncode);
  x_ret();
  } /* end RT_NET_IPV4 */

  if (m & RT_NET_TCP_LISTEN) {
  /* rt_net_tcp_listen(rdi=port, rsi=ip_net) -> rax = server_fd (or < 0 on err) */
  g_x64_rt_net_tcp_listen = g_x64_ncode;
  if (g_x64_os == X64_OS_WINDOWS) {
    x_mov_ri64(0, (uint64_t)-1LL);
    x_ret();
  } else {
    x_push(5); x_mov_rr(5, 4); x_push(3); x_push(12); x_push(13); x_sub_ri32(4, 40);
    x_mov_rr(3, 7); x_mov_rr(13, 6); /* rbx = port, r13 = ip_net */
    x_mov_ri64(7, 2); x_mov_ri64(6, 1); x_mov_ri64(2, 0); /* AF_INET, SOCK_STREAM, 0 */
    x_syscall_checked(97, 41); /* socket */
    x_test_rr(0, 0); uint32_t xtl_e1 = x_jcc_ph(0xC);
    x_mov_rr(12, 0); /* r12 = fd */
    /* setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, 4) */
    x_mov_ri64(0, 1); x_st64(4, 16, 0);
    x_mov_rr(7, 12);
    x_mov_ri64(6, g_x64_os == X64_OS_MACOS ? 0xFFFF : 1);
    x_mov_ri64(2, g_x64_os == X64_OS_MACOS ? 0x0004 : 2);
    x_lea(10, 4, 16); x_mov_ri64(8, 4);
    x_syscall_checked(105, 54);
    /* bind(fd, &sa(ip_net:port), 16) */
    x_pack_sockaddr_x64(0, 3, 13);
    x_mov_rr(7, 12); x_mov_rr(6, 4); x_mov_ri64(2, 16);
    x_syscall_checked(104, 49);
    x_test_rr(0, 0); uint32_t xtl_e2 = x_jcc_ph(0xC);
    /* listen(fd, 128) */
    x_mov_rr(7, 12); x_mov_ri64(6, 128);
    x_syscall_checked(106, 50);
    x_test_rr(0, 0); uint32_t xtl_e3 = x_jcc_ph(0xC);
    x_mov_rr(0, 12); uint32_t xtl_ok = x_jmp_ph();
    x_patch_rel32(xtl_e2, g_x64_ncode); x_patch_rel32(xtl_e3, g_x64_ncode);
    x_mov_rr(3, 0); x_mov_rr(7, 12); x_syscall_checked(399, 3); x_mov_rr(0, 3);
    x_patch_rel32(xtl_e1, g_x64_ncode); x_patch_rel32(xtl_ok, g_x64_ncode);
    x_add_ri32(4, 40); x_pop(13); x_pop(12); x_pop(3); x_pop(5); x_ret();
  }
  } /* end RT_NET_TCP_LISTEN */

  if (m & RT_NET_TCP_ACCEPT) {
  /* rt_net_tcp_accept(rdi=server_fd) -> rax = client_fd (with automatic TCP_NODELAY=1!) */
  g_x64_rt_net_tcp_accept = g_x64_ncode;
  if (g_x64_os == X64_OS_WINDOWS) {
    x_mov_ri64(0, (uint64_t)-1LL); x_ret();
  } else {
    x_sub_ri32(4, 16);
    x_mov_ri64(6, 0); x_mov_ri64(2, 0);
    x_syscall_checked(30, 43); /* accept */
    x_test_rr(0, 0); uint32_t xta_e = x_jcc_ph(0xC); /* jl */
    x_st64(4, 8, 0); /* [rsp+8] = client_fd */
    x_mov_ri64(9, 1); x_st64(4, 0, 9); /* [rsp+0] = 1 */
    x_mov_rr(7, 0); x_mov_ri64(6, 6); x_mov_ri64(2, 1); /* IPPROTO_TCP=6, TCP_NODELAY=1 */
    x_mov_rr(10, 4); x_mov_ri64(8, 4);
    x_syscall_checked(105, 54); /* setsockopt */
    x_ld64(0, 4, 8);
    x_patch_rel32(xta_e, g_x64_ncode);
    x_add_ri32(4, 16);
    x_ret();
  }
  } /* end RT_NET_TCP_ACCEPT */

  if (m & RT_NET_TCP_CONNECT) {
  /* rt_net_tcp_connect(rdi=ip_ptr, rsi=ip_len, rdx=port) -> rax = fd (with automatic TCP_NODELAY=1!) */
  g_x64_rt_net_tcp_connect = g_x64_ncode;
  if (g_x64_os == X64_OS_WINDOWS) {
    x_mov_ri64(0, (uint64_t)-1LL); x_ret();
  } else {
    x_push(5); x_mov_rr(5, 4); x_push(3); x_push(12); x_push(13); x_sub_ri32(4, 24);
    x_mov_rr(3, 2); /* rbx = port */
    x_call_to(g_x64_rt_parse_ipv4); x_mov_rr(13, 0); /* r13 = ip_net */
    x_mov_ri64(7, 2); x_mov_ri64(6, 1); x_mov_ri64(2, 0);
    x_syscall_checked(97, 41);
    x_test_rr(0, 0); uint32_t xtc_e1 = x_jcc_ph(0xC);
    x_mov_rr(12, 0); /* r12 = fd */
    x_pack_sockaddr_x64(0, 3, 13);
    x_mov_rr(7, 12); x_mov_rr(6, 4); x_mov_ri64(2, 16);
    x_syscall_checked(98, 42); /* connect */
    x_test_rr(0, 0); uint32_t xtc_e2 = x_jcc_ph(0xC);
    /* Enable TCP_NODELAY=1 */
    x_mov_ri64(9, 1); x_st64(4, 0, 9);
    x_mov_rr(7, 12); x_mov_ri64(6, 6); x_mov_ri64(2, 1); x_mov_rr(10, 4); x_mov_ri64(8, 4);
    x_syscall_checked(105, 54);
    x_mov_rr(0, 12); uint32_t xtc_ok = x_jmp_ph();
    x_patch_rel32(xtc_e2, g_x64_ncode);
    x_mov_rr(3, 0); x_mov_rr(7, 12); x_syscall_checked(6, 3); x_mov_rr(0, 3);
    x_patch_rel32(xtc_e1, g_x64_ncode); x_patch_rel32(xtc_ok, g_x64_ncode);
    x_add_ri32(4, 24); x_pop(13); x_pop(12); x_pop(3); x_pop(5); x_ret();
  }
  } /* end RT_NET_TCP_CONNECT */

  if (m & RT_NET_RECV) {
  /* rt_net_recv(rdi=fd, rsi=max_bytes) -> (rax=buf, rdx=bytes_read)
   * 2-tier zero-frame leaf path:
   *   1) max <= 256: L1-hot 4 KiB BSS ring at [r15+4224] (16 slots x 256B, ZERO mmap ever, 1 OS page!)
   *   2) 257..4096:  64 KiB ring at [r15+4128] (16 slots x 4 KiB) */
  g_x64_rt_net_recv = g_x64_ncode;
  if (g_x64_os == X64_OS_WINDOWS) {
    x_mov_ri64(0, 0); x_mov_ri64(2, 0); x_ret();
  } else {
    x_cmp_ri32(6, 256); uint32_t xnr_med = x_jcc_ph(7); /* ja (> 256) */
    /* Tier 1: L1-hot single-page BSS ring (ZERO mmap, ZERO frame!) */
    x_ld64(9, 15, 4136);
    x_mov_rr(10, 9); x_mov_ri64(11, 15); x_and_rr(10, 11);
    x_add_ri32(9, 1); x_st64(15, 4136, 9);
    x_lea(8, 15, 4224);
    x_shl_i(10, 8); x_add_rr(8, 10); /* r8 = bss + 4224 + (slot&15)*256 */
    uint32_t xnr_dr = x_jmp_ph();
    x_patch_rel32(xnr_med, g_x64_ncode);
    x_cmp_ri32(6, 4096); uint32_t xnr_s1 = x_jcc_ph(7); /* ja (> 4096) */
    x_ld64(8, 15, 4128);
    x_test_rr(8, 8); uint32_t xnr_s2 = x_jcc_ph(4); /* je (not yet alloc'd) */
    /* Tier 2: 64 KiB ring buffer leaf path */
    x_ld64(9, 15, 4136);
    x_mov_rr(10, 9); x_mov_ri64(11, 15); x_and_rr(10, 11);
    x_add_ri32(9, 1); x_st64(15, 4136, 9);
    x_shl_i(10, 12); x_add_rr(8, 10); /* r8 = buf */
    x_patch_rel32(xnr_dr, g_x64_ncode);
    x_push(8); /* save buf across syscall */
    x_mov_rr(2, 6); x_mov_rr(6, 8); /* rdi=fd already, rsi=buf, rdx=max */
    x_syscall_checked(396, 0); /* SYS_read_nocancel / SYS_read */
    x_test_rr(0, 0); uint32_t xnr_fok = x_jcc_ph(0xD); /* jge */
    x_mov_ri64(0, 0);
    x_patch_rel32(xnr_fok, g_x64_ncode);
    x_mov_rr(2, 0); x_pop(0); x_ret();
    /* Slow path: first-time 64 KiB ring alloc or max > 4096 */
    x_patch_rel32(xnr_s1, g_x64_ncode); x_patch_rel32(xnr_s2, g_x64_ncode);
    x_push(5); x_mov_rr(5, 4); x_push(3); x_push(12); x_push(13); x_sub_ri32(4, 8);
    x_mov_rr(3, 7); x_mov_rr(12, 6);
    x_cmp_ri32(12, 4096); uint32_t xnr_big = x_jcc_ph(7);
    x_mov_ri64(7, 65536); x_call_to(g_x64_rt_alloc); x_mov_rr(13, 0);
    x_st64(15, 4128, 13);
    x_mov_ri64(8, 1); x_st64(15, 4136, 8);
    uint32_t xnr_gb = x_jmp_ph();
    x_patch_rel32(xnr_big, g_x64_ncode);
    x_mov_rr(7, 12); x_add_ri32(7, 16); x_call_to(g_x64_rt_alloc); x_mov_rr(13, 0);
    x_patch_rel32(xnr_gb, g_x64_ncode);
    x_mov_rr(7, 3); x_mov_rr(6, 13); x_mov_rr(2, 12);
    x_syscall_checked(396, 0);
    x_test_rr(0, 0); uint32_t xnr_ok = x_jcc_ph(0xD);
    x_mov_ri64(0, 0);
    x_patch_rel32(xnr_ok, g_x64_ncode);
    x_mov_rr(2, 0); x_mov_rr(0, 13);
    x_add_ri32(4, 8); x_pop(13); x_pop(12); x_pop(3); x_pop(5); x_ret();
  }
  } /* end RT_NET_RECV */

  if (m & RT_NET_UDP_BIND) {
  /* rt_net_udp_bind(rdi=port, rsi=ip_net) -> rax = fd */
  g_x64_rt_net_udp_bind = g_x64_ncode;
  if (g_x64_os == X64_OS_WINDOWS) {
    x_mov_ri64(0, (uint64_t)-1LL); x_ret();
  } else {
    x_push(5); x_mov_rr(5, 4); x_push(3); x_push(12); x_push(13); x_sub_ri32(4, 40);
    x_mov_rr(3, 7); x_mov_rr(13, 6); /* rbx = port, r13 = ip_net */
    x_mov_ri64(7, 2); x_mov_ri64(6, 2); x_mov_ri64(2, 0); /* AF_INET, SOCK_DGRAM, 0 */
    x_syscall_checked(97, 41);
    x_test_rr(0, 0); uint32_t xub_e1 = x_jcc_ph(0xC);
    x_mov_rr(12, 0);
    x_mov_ri64(0, 1); x_st64(4, 16, 0);
    x_mov_rr(7, 12);
    x_mov_ri64(6, g_x64_os == X64_OS_MACOS ? 0xFFFF : 1);
    x_mov_ri64(2, g_x64_os == X64_OS_MACOS ? 0x0004 : 2);
    x_lea(10, 4, 16); x_mov_ri64(8, 4);
    x_syscall_checked(105, 54);
    x_pack_sockaddr_x64(0, 3, 13);
    x_mov_rr(7, 12); x_mov_rr(6, 4); x_mov_ri64(2, 16);
    x_syscall_checked(104, 49);
    x_test_rr(0, 0); uint32_t xub_e2 = x_jcc_ph(0xC);
    x_mov_rr(0, 12); uint32_t xub_ok = x_jmp_ph();
    x_patch_rel32(xub_e2, g_x64_ncode);
    x_mov_rr(3, 0); x_mov_rr(7, 12); x_syscall_checked(399, 3); x_mov_rr(0, 3);
    x_patch_rel32(xub_e1, g_x64_ncode); x_patch_rel32(xub_ok, g_x64_ncode);
    x_add_ri32(4, 40); x_pop(13); x_pop(12); x_pop(3); x_pop(5); x_ret();
  }
  } /* end RT_NET_UDP_BIND */

  if (m & RT_NET_UDP_DYN) {
  /* rt_net_udp_sendto(rdi=fd, rsi=ip_ptr, rdx=ip_len, rcx=port, r8=data_ptr, r9=data_len) -> rax */
  g_x64_rt_net_udp_sendto = g_x64_ncode;
  if (g_x64_os == X64_OS_WINDOWS) {
    x_mov_ri64(0, (uint64_t)-1LL); x_ret();
  } else {
    x_push(5); x_mov_rr(5, 4); x_push(3); x_push(12); x_push(13); x_sub_ri32(4, 40);
    x_mov_rr(3, 7);   /* rbx = fd */
    x_mov_rr(12, 1);  /* r12 = port */
    x_mov_rr(13, 8);  /* r13 = data_ptr */
    x_st64(4, 24, 9); /* [rsp+24] = data_len */
    x_mov_rr(7, 6); x_mov_rr(6, 2);
    x_call_to(g_x64_rt_parse_ipv4); /* rax = ip_net */
    x_pack_sockaddr_x64(0, 12, 0);
    x_mov_rr(7, 3); x_mov_rr(6, 13); x_ld64(2, 4, 24);
    x_mov_ri64(10, 0); x_mov_rr(8, 4); x_mov_ri64(9, 16);
    x_syscall_checked(413, 44); /* SYS_sendto_nocancel / SYS_sendto */
    x_add_ri32(4, 40); x_pop(13); x_pop(12); x_pop(3); x_pop(5); x_ret();
  }
  } /* end RT_NET_UDP_DYN */
}

/* ---------- x86_64 Codegen (Register Allocator + Branch Fusion + 16-Core GCD +
 * Full Parity) ---------- */

static int32_t x64_alloc_slot(uint32_t bytes) {
  bytes = (bytes + 7u) & ~7u;
  g_frame_used += bytes;
  return -(int32_t)(g_frame_used + 40u);
}

static Var *x64_alloc_var(const char *p, uint32_t len, Ty ty, bool is_mut,
                          bool is_unsafe) {
  if (g_nvars >= MAX_VARS) {
    set_err("error: too many local variables");
    return NULL;
  }
  Var *v = &g_vars[g_nvars++];
  memset(v, 0, sizeof(*v));
  v->name = p;
  v->len = len;
  v->ty = ty;
  v->is_mut = is_mut;
  v->is_unsafe = is_unsafe;
  v->scope_depth = g_scope_depth;
  v->reg = -1;
  v->reg2 = -1;
  int max_regs = (g_x64_os == X64_OS_WINDOWS) ? 3 : 4;
  if ((ty_is_int(ty.kind) || ty_is_float(ty.kind) || ty.kind == TY_BOOL ||
       ty.kind == TY_ENUM || ty.kind == TY_FN) &&
      g_x64_reg_idx < max_regs) {
    v->reg = g_x64_reg_pool[g_x64_reg_idx++];
    if (g_x64_reg_idx > g_x64_max_reg)
      g_x64_max_reg = g_x64_reg_idx;
    return v;
  }
  uint32_t sz = 8;
  if (ty.kind == TY_ARRAY)
    sz = ty_elem_stride(ty.elem) * ty.len;
  else if (ty.kind == TY_STRUCT)
    sz = g_structs[ty.len].total_bytes;
  else if (ty.kind == TY_STR || ty.kind == TY_SLICE || ty.kind == TY_MSLICE)
    sz = 16;
  v->sp_off = (uint32_t)(-x64_alloc_slot(sz));
  return v;
}

static void x64_load_var(Var *v, int dst, int dst2) {
  if (v->reg >= 0) {
    x_mov_rr(dst, v->reg);
    return;
  }
  int32_t off = -(int32_t)v->sp_off;
  if (v->ty.kind == TY_ARRAY) {
    x_lea(dst, 5, off);
    if (dst2 >= 0)
      x_mov_ri64(dst2, v->ty.len);
    return;
  }
  if (v->ty.kind == TY_STRUCT) {
    if (v->reg == -2)
      x_ld64(dst, 5, off); /* struct param ptr stored in slot */
    else
      x_lea(dst, 5, off);
    return;
  }
  x_ld64(dst, 5, off);
  if ((v->ty.kind == TY_STR || v->ty.kind == TY_SLICE ||
       v->ty.kind == TY_MSLICE) &&
      dst2 >= 0)
    x_ld64(dst2, 5, off + 8);
}

static void x64_store_var(Var *v, int src, int src2) {
  if (v->reg >= 0) {
    x_mov_rr(v->reg, src);
    return;
  }
  int32_t off = -(int32_t)v->sp_off;
  x_st64(5, off, src);
  if ((v->ty.kind == TY_STR || v->ty.kind == TY_SLICE ||
       v->ty.kind == TY_MSLICE) &&
      src2 >= 0)
    x_st64(5, off + 8, src2);
}

/* Load elem at [r8 + r9 * stride] -> rax (and rdx for str) */
static void x64_elem_load(TyKind elem) {
  uint32_t st = ty_elem_stride(elem);
  x_mov_rr(10, 9);
  if (st == 2)
    x_shl_i(10, 1);
  else if (st == 4)
    x_shl_i(10, 2);
  else if (st == 8)
    x_shl_i(10, 3);
  else if (st == 16)
    x_shl_i(10, 4);
  x_add_rr(10, 8);
  if (elem == TY_STR) {
    x_ld64(0, 10, 0);
    x_ld64(2, 10, 8);
    return;
  }
  if (st == 1) {
    x_mov_ri64(11, 0);
    x_ld8u_base_idx(0, 10, 11);
    if (elem == TY_I8)
      x_truncate(0, TY_I8);
  } else if (st == 2) {
    x_ld64(0, 10, 0);
    x_truncate(0, elem);
  } else if (st == 4) {
    x_ld32u(0, 10, 0);
    x_truncate(0, elem);
  } else {
    x_ld64(0, 10, 0);
  }
}

/* Store rax (and rdx for str) -> [r8 + r9 * stride] */
static void x64_elem_store(TyKind elem) {
  uint32_t st = ty_elem_stride(elem);
  x_mov_rr(10, 9);
  if (st == 2)
    x_shl_i(10, 1);
  else if (st == 4)
    x_shl_i(10, 2);
  else if (st == 8)
    x_shl_i(10, 3);
  else if (st == 16)
    x_shl_i(10, 4);
  x_add_rr(10, 8);
  if (elem == TY_STR) {
    x_st64(10, 0, 0);
    x_st64(10, 8, 2);
    return;
  }
  if (st == 1) {
    x_mov_ri64(11, 0);
    x_st8_base_idx(10, 11, 0);
  } else if (st == 2) {
    x8(0x66);
    x_rex(false, 0, 0, 10);
    x8(0x89);
    x_modrm_disp32(0, 10, 0);
  } else if (st == 4) {
    x_rex(false, 0, 0, 10);
    x8(0x89);
    x_modrm_disp32(0, 10, 0);
  } else {
    x_st64(10, 0, 0);
  }
}

static Ty x64_gen_binop(TokKind op, TyKind ty) {
  /* lhs in rax (0), rhs in rcx (1) -> result in rax (0) */
  if (ty_is_float(ty)) {
    x_movq_xmm_r(0, 0);
    x_movq_xmm_r(1, 1);
    if (op == TK_PLUS || op == TK_WPLUS) {
      x_addsd(0, 1);
      if (ty == TY_F32) {
        x_cvtsd2ss(0, 0);
        x_cvtss2sd(0, 0);
      }
      x_movq_r_xmm(0, 0);
      return mk_ty(ty);
    }
    if (op == TK_MINUS || op == TK_WMINUS) {
      x_subsd(0, 1);
      if (ty == TY_F32) {
        x_cvtsd2ss(0, 0);
        x_cvtss2sd(0, 0);
      }
      x_movq_r_xmm(0, 0);
      return mk_ty(ty);
    }
    if (op == TK_STAR || op == TK_WSTAR) {
      x_mulsd(0, 1);
      if (ty == TY_F32) {
        x_cvtsd2ss(0, 0);
        x_cvtss2sd(0, 0);
      }
      x_movq_r_xmm(0, 0);
      return mk_ty(ty);
    }
    if (op == TK_SLASH) {
      x_divsd(0, 1);
      if (ty == TY_F32) {
        x_cvtsd2ss(0, 0);
        x_cvtss2sd(0, 0);
      }
      x_movq_r_xmm(0, 0);
      return mk_ty(ty);
    }
    x_ucomisd(0, 1);
    if (op == TK_EQ) {
      x_setcc_rax(4);
      return mk_ty(TY_BOOL);
    }
    if (op == TK_NEQ) {
      x_setcc_rax(5);
      return mk_ty(TY_BOOL);
    }
    if (op == TK_LT) {
      x_setcc_rax(2);
      return mk_ty(TY_BOOL);
    }
    if (op == TK_LE) {
      x_setcc_rax(6);
      return mk_ty(TY_BOOL);
    }
    if (op == TK_GT) {
      x_setcc_rax(7);
      return mk_ty(TY_BOOL);
    }
    if (op == TK_GE) {
      x_setcc_rax(3);
      return mk_ty(TY_BOOL);
    }
    return mk_ty(ty);
  }
  bool is_u = !ty_is_signed(ty);
  int bits = ty_bits(ty);
  switch (op) {
  case TK_PLUS:
    x_add_rr(0, 1);
    if (bits < 64) {
      x_mov_rr(8, 0);
      x_truncate(8, ty);
      x_cmp_rr(0, 8);
      x_jcc_to(5, g_x64_rt_trap_ovf);
    } else
      x_jcc_to(is_u ? 2 : 0, g_x64_rt_trap_ovf);
    return mk_ty(ty);
  case TK_MINUS:
    x_sub_rr(0, 1);
    if (bits < 64) {
      x_mov_rr(8, 0);
      x_truncate(8, ty);
      x_cmp_rr(0, 8);
      x_jcc_to(5, g_x64_rt_trap_ovf);
    } else
      x_jcc_to(is_u ? 2 : 0, g_x64_rt_trap_ovf);
    return mk_ty(ty);
  case TK_STAR:
    if (bits < 64) {
      x_imul_rr(0, 1);
      x_mov_rr(8, 0);
      x_truncate(8, ty);
      x_cmp_rr(0, 8);
      x_jcc_to(5, g_x64_rt_trap_ovf);
    } else if (is_u) {
      x_mul(1);
      x_test_rr(2, 2);
      x_jcc_to(5, g_x64_rt_trap_ovf);
    } else {
      x_imul_rr(0, 1);
      x_jcc_to(0, g_x64_rt_trap_ovf);
    }
    return mk_ty(ty);
  case TK_SLASH:
    x_test_rr(1, 1);
    x_jcc_to(4, g_x64_rt_trap_div0);
    if (is_u) {
      x_mov_ri64(2, 0);
      x_div(1);
    } else {
      x_cqo();
      x_idiv(1);
    }
    x_truncate(0, ty);
    return mk_ty(ty);
  case TK_PERCENT:
    x_test_rr(1, 1);
    x_jcc_to(4, g_x64_rt_trap_div0);
    if (is_u) {
      x_mov_ri64(2, 0);
      x_div(1);
    } else {
      x_cqo();
      x_idiv(1);
    }
    x_mov_rr(0, 2);
    x_truncate(0, ty);
    return mk_ty(ty);
  case TK_WPLUS:
    x_add_rr(0, 1);
    x_truncate(0, ty);
    return mk_ty(ty);
  case TK_WMINUS:
    x_sub_rr(0, 1);
    x_truncate(0, ty);
    return mk_ty(ty);
  case TK_WSTAR:
    x_imul_rr(0, 1);
    x_truncate(0, ty);
    return mk_ty(ty);
  case TK_SPLUS:
  case TK_SMINUS:
  case TK_SSTAR: {
    uint64_t tmax = is_u ? (bits == 64 ? ~0ULL : ((1ULL << bits) - 1ULL))
                         : ((1ULL << (bits - 1)) - 1ULL);
    uint64_t tmin =
        is_u ? 0ULL
             : (bits == 64 ? 0x8000000000000000ULL
                           : (uint64_t)(-(int64_t)(1ULL << (bits - 1))));
    if (bits < 64) {
      if (op == TK_SPLUS)
        x_add_rr(0, 1);
      else if (op == TK_SMINUS)
        x_sub_rr(0, 1);
      else
        x_imul_rr(0, 1);
      if (op == TK_SSTAR && is_u) {
        x_mov_ri64(8, tmax);
        x_cmp_rr(0, 8);
        uint32_t d1 = x_jcc_ph(6); /* jbe */
        x_mov_rr(0, 8);
        x_patch_rel32(d1, g_x64_ncode);
      } else {
        x_mov_ri64(8, tmax);
        x_cmp_rr(0, 8);
        uint32_t ok1 = x_jcc_ph(0xE); /* jle */
        x_mov_rr(0, 8);
        x_patch_rel32(ok1, g_x64_ncode);
        x_mov_ri64(8, tmin);
        x_cmp_rr(0, 8);
        uint32_t ok2 = x_jcc_ph(0xD); /* jge */
        x_mov_rr(0, 8);
        x_patch_rel32(ok2, g_x64_ncode);
      }
    } else if (is_u) {
      if (op == TK_SPLUS) {
        x_add_rr(0, 1);
        uint32_t ok = x_jcc_ph(3);
        x_mov_ri64(0, ~0ULL);
        x_patch_rel32(ok, g_x64_ncode);
      } else if (op == TK_SMINUS) {
        x_sub_rr(0, 1);
        uint32_t ok = x_jcc_ph(3);
        x_mov_ri64(0, 0);
        x_patch_rel32(ok, g_x64_ncode);
      } else {
        x_mul(1);
        x_test_rr(2, 2);
        uint32_t ok = x_jcc_ph(4);
        x_mov_ri64(0, ~0ULL);
        x_patch_rel32(ok, g_x64_ncode);
      }
    } else {
      if (op == TK_SPLUS) {
        x_add_rr(0, 1);
        uint32_t ok = x_jcc_ph(1); /* jno */
        x_test_rr(1, 1);
        uint32_t neg = x_jcc_ph(8); /* js */
        x_mov_ri64(0, tmax);
        uint32_t dn = x_jmp_ph();
        x_patch_rel32(neg, g_x64_ncode);
        x_mov_ri64(0, tmin);
        x_patch_rel32(ok, g_x64_ncode);
        x_patch_rel32(dn, g_x64_ncode);
      } else if (op == TK_SMINUS) {
        x_sub_rr(0, 1);
        uint32_t ok = x_jcc_ph(1); /* jno */
        x_test_rr(1, 1);
        uint32_t neg = x_jcc_ph(8); /* js -> rcx<0 -> +ovf -> tmax */
        x_mov_ri64(0, tmin);
        uint32_t dn = x_jmp_ph();
        x_patch_rel32(neg, g_x64_ncode);
        x_mov_ri64(0, tmax);
        x_patch_rel32(ok, g_x64_ncode);
        x_patch_rel32(dn, g_x64_ncode);
      } else {
        x_mov_rr(8, 0);
        x_xor_rr(8, 1);
        x_imul_rr(0, 1);
        uint32_t ok = x_jcc_ph(1); /* jno */
        x_test_rr(8, 8);
        uint32_t neg = x_jcc_ph(8); /* js */
        x_mov_ri64(0, tmax);
        uint32_t dn = x_jmp_ph();
        x_patch_rel32(neg, g_x64_ncode);
        x_mov_ri64(0, tmin);
        x_patch_rel32(ok, g_x64_ncode);
        x_patch_rel32(dn, g_x64_ncode);
      }
    }
    return mk_ty(ty);
  }
  case TK_AMP:
    x_and_rr(0, 1);
    return mk_ty(ty);
  case TK_PIPE:
    x_or_rr(0, 1);
    return mk_ty(ty);
  case TK_CARET:
    x_xor_rr(0, 1);
    return mk_ty(ty);
  case TK_SHL:
    x_cmp_ri32(1, bits);
    x_jcc_to(3, g_x64_rt_trap_shf);
    x_shl_cl(0);
    x_truncate(0, ty);
    return mk_ty(ty);
  case TK_SHR:
    x_cmp_ri32(1, bits);
    x_jcc_to(3, g_x64_rt_trap_shf);
    if (is_u)
      x_shr_cl(0);
    else
      x_sar_cl(0);
    x_truncate(0, ty);
    return mk_ty(ty);
  case TK_EQ:
    x_cmp_rr(0, 1);
    x_setcc_rax(4);
    return mk_ty(TY_BOOL);
  case TK_NEQ:
    x_cmp_rr(0, 1);
    x_setcc_rax(5);
    return mk_ty(TY_BOOL);
  case TK_LT:
    x_cmp_rr(0, 1);
    x_setcc_rax(is_u ? 2 : 0xC);
    return mk_ty(TY_BOOL);
  case TK_LE:
    x_cmp_rr(0, 1);
    x_setcc_rax(is_u ? 6 : 0xE);
    return mk_ty(TY_BOOL);
  case TK_GT:
    x_cmp_rr(0, 1);
    x_setcc_rax(is_u ? 7 : 0xF);
    return mk_ty(TY_BOOL);
  case TK_GE:
    x_cmp_rr(0, 1);
    x_setcc_rax(is_u ? 3 : 0xD);
    return mk_ty(TY_BOOL);
  default:
    set_err("error: unsupported x86_64 op");
    return mk_ty(ty);
  }
}

static Ty x64_gen_expr(int32_t nid, TyKind hint);
static void x64_gen_stmt(int32_t nid);

/* Hyper-optimized x86_64 POSIX Network Codegen (inline syscalls + compile-time sockaddr_in!) */
static Ty x64_emit_net_op(NetOp op, int32_t args_head) {
  int32_t a1 = args_head;
  int32_t a2 = a1 ? g_nodes[a1].next : 0;
  int32_t a3 = a2 ? g_nodes[a2].next : 0;
  int32_t a4 = a3 ? g_nodes[a3].next : 0;
  switch (op) {
  case NET_TCP_LISTEN:
  case NET_UDP_BIND: {
    uint32_t stub = (op == NET_TCP_LISTEN) ? g_x64_rt_net_tcp_listen : g_x64_rt_net_udp_bind;
    if (a2) {
      /* 2-arg form: tcpListen("127.0.0.1", port) / udpBind("127.0.0.1", port) */
      if (g_nodes[a1].kind == ND_STR) {
        Tok *ipt = &g_toks[g_nodes[a1].tok];
        uint8_t sa[16];
        pack_const_sockaddr(sa, g_str_pool + ipt->str_off, ipt->str_len, 0, true);
        uint32_t ip_net = 0;
        memcpy(&ip_net, sa + 4, 4);
        x64_gen_expr(a2, TY_I64);
        x_mov_rr(7, 0);
        x_mov_ri64(6, ip_net);
      } else {
        x64_gen_expr(a1, TY_STR);
        x_mov_rr(7, 0);
        x_mov_rr(6, 2);
        x_call_to(g_x64_rt_parse_ipv4);
        x_push(0);
        x64_gen_expr(a2, TY_I64);
        x_mov_rr(7, 0);
        x_pop(6);
      }
    } else {
      x64_gen_expr(a1, TY_I64);
      x_mov_rr(7, 0);
      x_mov_ri64(6, 0);
    }
    x_call_to(stub);
    return mk_ty(TY_I64);
  }
  case NET_TCP_ACCEPT:
    x64_gen_expr(a1, TY_I64);
    x_mov_rr(7, 0);
    x_call_to(g_x64_rt_net_tcp_accept);
    return mk_ty(TY_I64);
  case NET_TCP_CONNECT:
    x64_gen_expr(a1, TY_STR);
    x_push(0);
    x_push(2);
    x64_gen_expr(a2, TY_I64);
    x_mov_rr(2, 0);
    x_pop(6);
    x_pop(7);
    x_call_to(g_x64_rt_net_tcp_connect);
    return mk_ty(TY_I64);
  case NET_SEND: {
    if (g_x64_os == X64_OS_WINDOWS) {
      x_mov_ri64(0, (uint64_t)-1LL);
      return mk_ty(TY_I64);
    }
    /* Direct inline 3-arg SYS_write_nocancel(fd, buf, len) */
    Var *vfd = (a1 && g_nodes[a1].kind == ND_IDENT)
                   ? find_var(g_toks[g_nodes[a1].tok].ptr, g_toks[g_nodes[a1].tok].len)
                   : NULL;
    if (vfd && vfd->reg >= 0 && (!vfd->is_unsafe || g_in_unsafe > 0)) {
      if (a2 && g_nodes[a2].kind == ND_STR) {
        Tok *st = &g_toks[g_nodes[a2].tok];
        uint32_t ro = rodata_add(g_str_pool + st->str_off, st->str_len);
        x_mov_rr(7, vfd->reg);
        x_emit_load_rodata(6, ro);
        x_mov_ri64(2, st->str_len);
      } else {
        x64_gen_expr(a2, TY_STR);
        x_mov_rr(6, 0); /* buf -> rsi, len already in rdx */
        x_mov_rr(7, vfd->reg);
      }
    } else {
      x64_gen_expr(a1, TY_I64);
      x_push(0);
      x64_gen_expr(a2, TY_STR);
      x_mov_rr(6, 0);
      x_pop(7);
    }
    x_syscall_checked(397, 1); /* SYS_write_nocancel / SYS_write */
    return mk_ty(TY_I64);
  }
  case NET_RECV:
  case NET_UDP_RECV: {
    Var *vfd = (a1 && g_nodes[a1].kind == ND_IDENT)
                   ? find_var(g_toks[g_nodes[a1].tok].ptr, g_toks[g_nodes[a1].tok].len)
                   : NULL;
    if (vfd && (!vfd->is_unsafe || g_in_unsafe > 0) && a2 && g_nodes[a2].kind == ND_INT) {
      x64_load_var(vfd, 7, -1);
      x_mov_ri64(6, g_nodes[a2].ival);
    } else {
      x64_gen_expr(a1, TY_I64);
      x_push(0);
      x64_gen_expr(a2, TY_I64);
      x_mov_rr(6, 0);
      x_pop(7);
    }
    x_call_to(g_x64_rt_net_recv);
    return mk_ty(TY_STR);
  }
  case NET_CLOSE:
    x64_gen_expr(a1, TY_I64);
    if (g_x64_os != X64_OS_WINDOWS) {
      x_mov_rr(7, 0);
      x_syscall_checked(399, 3); /* inline SYS_close_nocancel / SYS_close */
    }
    return mk_ty(TY_VOID);
  case NET_UDP_SENDTO: {
    if (g_x64_os != X64_OS_WINDOWS && a2 && g_nodes[a2].kind == ND_STR && a3 && g_nodes[a3].kind == ND_INT) {
      /* Compile-time constant sockaddr_in in .rodata + direct inline SYS_sendto_nocancel! */
      Tok *ipt = &g_toks[g_nodes[a2].tok];
      uint8_t sa[16];
      pack_const_sockaddr(sa, g_str_pool + ipt->str_off, ipt->str_len, g_nodes[a3].ival, g_x64_os == X64_OS_MACOS);
      uint32_t ro_sa = rodata_add(sa, 16);
      Var *vfd = (a1 && g_nodes[a1].kind == ND_IDENT)
                     ? find_var(g_toks[g_nodes[a1].tok].ptr, g_toks[g_nodes[a1].tok].len)
                     : NULL;
      if (vfd && vfd->reg >= 0 && (!vfd->is_unsafe || g_in_unsafe > 0)) {
        if (a4 && g_nodes[a4].kind == ND_STR) {
          Tok *dt = &g_toks[g_nodes[a4].tok];
          uint32_t ro_d = rodata_add(g_str_pool + dt->str_off, dt->str_len);
          x_mov_rr(7, vfd->reg);
          x_emit_load_rodata(6, ro_d);
          x_mov_ri64(2, dt->str_len);
        } else {
          x64_gen_expr(a4, TY_STR);
          x_mov_rr(6, 0);
          x_mov_rr(7, vfd->reg);
        }
      } else {
        x64_gen_expr(a1, TY_I64);
        x_push(0);
        x64_gen_expr(a4, TY_STR);
        x_mov_rr(6, 0);
        x_pop(7);
      }
      x_mov_ri64(10, 0);
      x_emit_load_rodata(8, ro_sa);
      x_mov_ri64(9, 16);
      x_syscall_checked(413, 44); /* inline SYS_sendto_nocancel / SYS_sendto */
      return mk_ty(TY_I64);
    }
    x64_gen_expr(a1, TY_I64); x_push(0);
    x64_gen_expr(a2, TY_STR); x_push(0); x_push(2);
    x64_gen_expr(a3, TY_I64); x_push(0);
    x64_gen_expr(a4, TY_STR); x_mov_rr(8, 0); x_mov_rr(9, 2);
    x_pop(1); x_pop(2); x_pop(6); x_pop(7);
    x_call_to(g_x64_rt_net_udp_sendto);
    return mk_ty(TY_I64);
  }
  default:
    return mk_ty(TY_I64);
  }
}

static Ty x64_gen_expr(int32_t nid, TyKind hint) {
  if (g_err_msg[0] || !nid)
    return mk_ty(TY_I64);
  Node *n = &g_nodes[nid];
  switch (n->kind) {
  case ND_INT: {
    TyKind k = ((n->flags & 16u) && ty_is_int(hint)) ? hint : n->ty.kind;
    if (ty_is_float(hint) && (n->flags & 16u)) {
      double d = (double)(int64_t)n->ival;
      uint64_t b = 0;
      memcpy(&b, &d, 8);
      x_mov_ri64(0, b);
      return mk_ty(hint);
    }
    x_mov_ri64(0, n->ival);
    x_truncate(0, k);
    return mk_ty(k);
  }
  case ND_FLOAT:
    x_mov_ri64(0, n->ival);
    return mk_ty(hint == TY_F32 ? TY_F32 : TY_F64);
  case ND_BOOL:
    x_mov_ri64(0, n->ival);
    return mk_ty(TY_BOOL);
  case ND_STR: {
    Tok *t = &g_toks[n->tok];
    uint32_t ro = rodata_add(g_str_pool + t->str_off, t->str_len);
    x_emit_load_rodata(0, ro);
    x_mov_ri64(2, t->str_len);
    return mk_ty(TY_STR);
  }
  case ND_IDENT: {
    Tok *t = &g_toks[n->tok];
    Var *v = find_var(t->ptr, t->len);
    if (!v) {
      int fi = resolve_fn_in_mod(g_cur_mod, t->ptr, t->len);
      if (fi >= 0 && !g_fns[fi].is_generic) {
        x_rex(true, 0, 0, 0);
        x8(0xB8); /* mov rax, fn_va */
        if (g_x64_nfnaddr_relocs < 4096)
          g_x64_fnaddr_relocs[g_x64_nfnaddr_relocs++] =
              (X64FnAddrReloc){g_x64_ncode, fi};
        x64(0);
        return (Ty){TY_FN, g_fns[fi].ret_ty.kind, g_fns[fi].ret_ty.len};
      }
      set_err("error[E0301]: undeclared variable '%.*s'", (int)t->len, t->ptr);
      return mk_ty(TY_VOID);
    }
    x64_load_var(v, 0,
                 (v->ty.kind == TY_STR || v->ty.kind == TY_SLICE ||
                  v->ty.kind == TY_MSLICE || v->ty.kind == TY_ARRAY)
                     ? 2
                     : -1);
    return v->ty;
  }
  case ND_FIELD: {
    Tok *t = &g_toks[n->tok], *ft = &g_toks[n->a];
    Var *v = find_var(t->ptr, t->len);
    if (!v || v->ty.kind != TY_STRUCT) {
      set_err("error: field access on non-struct");
      return mk_ty(TY_I64);
    }
    int fi = find_struct_field((int)v->ty.len, ft->ptr, ft->len);
    if (fi < 0) {
      set_err("error: unknown field");
      return mk_ty(TY_I64);
    }
    StructDef *sd = &g_structs[v->ty.len];
    Ty fty = sd->ftypes[fi];
    x64_load_var(v, 8, -1);
    x_ld64(0, 8, (int32_t)sd->foffs[fi]);
    if (fty.kind == TY_STR || fty.kind == TY_SLICE || fty.kind == TY_MSLICE)
      x_ld64(2, 8, (int32_t)sd->foffs[fi] + 8);
    return fty;
  }
  case ND_LEN: {
    Tok *t = &g_toks[n->tok];
    Var *v = find_var(t->ptr, t->len);
    if (!v) {
      set_err("error: unknown var in .len()");
      return mk_ty(TY_I64);
    }
    if (v->ty.kind == TY_ARRAY)
      x_mov_ri64(0, v->ty.len);
    else
      x64_load_var(v, 8, 0);
    return mk_ty(TY_I64);
  }
  case ND_INDEX: {
    Tok *t = &g_toks[n->tok];
    Var *v = find_var(t->ptr, t->len);
    if (!v) {
      set_err("error: cannot index");
      return mk_ty(TY_I64);
    }
    x64_gen_expr(n->a, TY_I64);
    x_mov_rr(9, 0);
    x64_load_var(v, 8, 10);
    x_cmp_rr(9, 10);
    uint32_t ok = x_jcc_ph(2);
    x_jmp_to(g_x64_rt_trap_oob);
    x_patch_rel32(ok, g_x64_ncode);
    x64_elem_load(v->ty.elem);
    return mk_ty(v->ty.elem);
  }
  case ND_CAST: {
    Ty src = x64_gen_expr(n->a, TY_VOID);
    if (ty_is_float(n->ty.kind) && !ty_is_float(src.kind)) {
      x_cvtsi2sd(0, 0);
      x_movq_r_xmm(0, 0);
    } else if (!ty_is_float(n->ty.kind) && ty_is_float(src.kind)) {
      x_movq_xmm_r(0, 0);
      x_cvttsd2si(0, 0);
      x_truncate(0, n->ty.kind);
    } else if (!ty_is_float(n->ty.kind))
      x_truncate(0, n->ty.kind);
    return n->ty;
  }
  case ND_UNARY: {
    Ty et = x64_gen_expr(n->a, (n->op == TK_BANG) ? TY_BOOL : hint);
    if (n->op == TK_BANG) {
      x_test_rr(0, 0);
      x_setcc_rax(4);
      return mk_ty(TY_BOOL);
    }
    if (n->op == TK_TILDE) {
      x_not(0);
      x_truncate(0, et.kind);
      return et;
    }
    if (n->op == TK_MINUS) {
      if (ty_is_float(et.kind)) {
        x_mov_ri64(1, 0x8000000000000000ULL);
        x_xor_rr(0, 1);
        return et;
      }
      x_mov_rr(1, 0);
      x_mov_ri64(0, 0);
      return x64_gen_binop(TK_MINUS, et.kind);
    }
    return et;
  }
  case ND_BINARY: {
    if (n->op == TK_AND) {
      x64_gen_expr(n->a, TY_BOOL);
      x_test_rr(0, 0);
      uint32_t fj = x_jcc_ph(4);
      x64_gen_expr(n->b, TY_BOOL);
      x_test_rr(0, 0);
      x_setcc_rax(5);
      uint32_t dn = x_jmp_ph();
      x_patch_rel32(fj, g_x64_ncode);
      x_mov_ri64(0, 0);
      x_patch_rel32(dn, g_x64_ncode);
      return mk_ty(TY_BOOL);
    }
    if (n->op == TK_OR) {
      x64_gen_expr(n->a, TY_BOOL);
      x_test_rr(0, 0);
      uint32_t tj = x_jcc_ph(5);
      x64_gen_expr(n->b, TY_BOOL);
      x_test_rr(0, 0);
      x_setcc_rax(5);
      uint32_t dn = x_jmp_ph();
      x_patch_rel32(tj, g_x64_ncode);
      x_mov_ri64(0, 1);
      x_patch_rel32(dn, g_x64_ncode);
      return mk_ty(TY_BOOL);
    }
    bool is_cmp = (n->op >= TK_EQ && n->op <= TK_GE);
    TyKind op_ty = infer_expr_kind(nid, is_cmp ? TY_VOID : hint);
    if (is_cmp) {
      TyKind lk = infer_expr_kind(n->a, TY_VOID),
             rk = infer_expr_kind(n->b, TY_VOID);
      bool la = (g_nodes[n->a].kind == ND_INT && (g_nodes[n->a].flags & 16u));
      bool rb = (g_nodes[n->b].kind == ND_INT && (g_nodes[n->b].flags & 16u));
      op_ty = (la && !rb) ? rk : ((rb && !la) ? lk : ty_common_int(lk, rk));
    }
    if (g_nodes[n->b].kind == ND_INT && !ty_is_float(op_ty)) {
      x64_gen_expr(n->a, op_ty);
      uint64_t rv = g_nodes[n->b].ival;
      /* Fast power-of-2 modulo / shift / small immediate ops */
      if (n->op == TK_WPLUS && rv <= 0x7FFFFFFFULL && ty_bits(op_ty) == 64) {
        x_add_ri32(0, (int32_t)rv);
        return mk_ty(op_ty);
      }
      if (n->op == TK_WMINUS && rv <= 0x7FFFFFFFULL && ty_bits(op_ty) == 64) {
        x_sub_ri32(0, (int32_t)rv);
        return mk_ty(op_ty);
      }
      if (n->op == TK_PLUS && rv <= 0x7FFFFFFFULL && ty_bits(op_ty) == 64) {
        x_add_ri32(0, (int32_t)rv);
        x_jcc_to(!ty_is_signed(op_ty) ? 2 : 0, g_x64_rt_trap_ovf);
        return mk_ty(op_ty);
      }
      if (n->op == TK_MINUS && rv <= 0x7FFFFFFFULL && ty_bits(op_ty) == 64) {
        x_sub_ri32(0, (int32_t)rv);
        x_jcc_to(!ty_is_signed(op_ty) ? 2 : 0, g_x64_rt_trap_ovf);
        return mk_ty(op_ty);
      }
      x_mov_ri64(1, rv);
      return x64_gen_binop(n->op, op_ty);
    }
    if (g_nodes[n->b].kind == ND_IDENT && !ty_is_float(op_ty)) {
      Tok *rt = &g_toks[g_nodes[n->b].tok];
      Var *rv = find_var(rt->ptr, rt->len);
      if (rv && rv->reg >= 0) {
        x64_gen_expr(n->a, op_ty);
        if (rv->is_pos && (n->op == TK_SLASH || n->op == TK_PERCENT) &&
            op_ty == TY_I64) {
          x_cqo();
          x_idiv(rv->reg);
          if (n->op == TK_PERCENT)
            x_mov_rr(0, 2);
          return mk_ty(TY_I64);
        }
        if (n->op == TK_WPLUS && ty_bits(op_ty) == 64) {
          x_add_rr(0, rv->reg);
          return mk_ty(op_ty);
        }
        if (n->op == TK_WMINUS && ty_bits(op_ty) == 64) {
          x_sub_rr(0, rv->reg);
          return mk_ty(op_ty);
        }
        if (n->op == TK_WSTAR && ty_bits(op_ty) == 64) {
          x_imul_rr(0, rv->reg);
          return mk_ty(op_ty);
        }
        if (n->op == TK_CARET) {
          x_xor_rr(0, rv->reg);
          return mk_ty(op_ty);
        }
        x_mov_rr(1, rv->reg);
        return x64_gen_binop(n->op, op_ty);
      }
    }
    x64_gen_expr(n->a, op_ty);
    x_push(0);
    x64_gen_expr(n->b, (n->op == TK_SHL || n->op == TK_SHR) ? TY_I64 : op_ty);
    x_mov_rr(1, 0);
    x_pop(0);
    return x64_gen_binop(n->op, op_ty);
  }
  case ND_METHOD_CALL: {
    Tok *t = &g_toks[n->tok], *mt = &g_toks[n->a];
    int ns_mod = find_mod_namespace(g_cur_mod, t->ptr, t->len);
    if (ns_mod == MOD_BUILTIN_NET) {
      NetOp nop = net_op_by_name(mt->ptr, mt->len);
      if (nop == NET_NONE) {
        set_err("%s:%u:%u: error[E0302]: unknown function '%.*s' in module 'net'",
                g_mods[g_cur_mod].disp_path, mt->line, mt->col, (int)mt->len, mt->ptr);
        return mk_ty(TY_VOID);
      }
      return x64_emit_net_op(nop, n->b);
    }
    if (ns_mod >= 0) {
      int fi = resolve_fn_in_mod(ns_mod, mt->ptr, mt->len);
      if (fi < 0 || !g_fns[fi].is_export) {
        set_err("%s:%u:%u: error[E0306]: function '%.*s' is not exported by module '%.*s'",
                g_mods[g_cur_mod].disp_path, mt->line, mt->col, (int)mt->len, mt->ptr, (int)t->len, t->ptr);
        return mk_ty(TY_VOID);
      }
      FnDef *fn = &g_fns[fi];
      static const int aregs[6] = {7, 6, 2, 1, 8, 9};
      int slots = 0, k = 0;
      for (int32_t a = n->b; a; a = g_nodes[a].next, k++) {
        Ty pty = (k < fn->nparams) ? fn->ptypes[k] : mk_ty(TY_I64);
        bool is2 = (pty.kind == TY_SLICE || pty.kind == TY_MSLICE || pty.kind == TY_STR);
        x64_gen_expr(a, pty.kind);
        if (is2) { x_push(0); x_push(2); slots += 2; }
        else { x_push(0); slots++; }
      }
      for (int s = slots - 1; s >= 0; s--) x_pop(aregs[s]);
      uint32_t cp = x_call_ph();
      if (g_x64_ncall_relocs < X64_MAX_RELOCS)
        g_x64_call_relocs[g_x64_ncall_relocs++] = (X64CallReloc){cp, fi};
      return fn->ret_ty;
    }
    Var *v = find_var(t->ptr, t->len);
    if (!v || v->ty.kind != TY_STRUCT) {
      if (!v && net_op_by_name(mt->ptr, mt->len) != NET_NONE) {
        set_err("%s:%u:%u: error[E0301]: undeclared module '%.*s' (hint: add `import * as %.*s from \"net\";`)",
                g_mods[g_cur_mod].disp_path, t->line, t->col, (int)t->len, t->ptr, (int)t->len, t->ptr);
        return mk_ty(TY_I64);
      }
      set_err("error: method call on non-struct");
      return mk_ty(TY_I64);
    }
    StructDef *sd = &g_structs[v->ty.len];
    char mname[128];
    int mn = snprintf(mname, sizeof(mname), "%.*s__%.*s", (int)sd->name_len,
                      sd->name, (int)mt->len, mt->ptr);
    int fi = resolve_fn_in_mod(g_cur_mod, mname, (uint32_t)mn);
    if (fi < 0) {
      set_err("error: unknown method");
      return mk_ty(TY_I64);
    }
    FnDef *fn = &g_fns[fi];
    static const int aregs[6] = {7, 6, 2, 1,
                                 8, 9}; /* SysV: rdi, rsi, rdx, rcx, r8, r9 */
    x64_load_var(v, 0, -1);
    x_push(0);
    int slots = 1, k = 1;
    for (int32_t a = n->b; a; a = g_nodes[a].next, k++) {
      Ty pty = (k < fn->nparams) ? fn->ptypes[k] : mk_ty(TY_I64);
      bool is2 =
          (pty.kind == TY_SLICE || pty.kind == TY_MSLICE || pty.kind == TY_STR);
      x64_gen_expr(a, pty.kind);
      if (is2) {
        x_push(0);
        x_push(2);
        slots += 2;
      } else {
        x_push(0);
        slots++;
      }
    }
    for (int s = slots - 1; s >= 0; s--)
      x_pop(aregs[s]);
    uint32_t cp = x_call_ph();
    if (g_x64_ncall_relocs < X64_MAX_RELOCS)
      g_x64_call_relocs[g_x64_ncall_relocs++] = (X64CallReloc){cp, fi};
    return fn->ret_ty;
  }
  case ND_CALL: {
    Tok *t = &g_toks[n->tok];
    static const int aregs[6] = {7, 6, 2, 1, 8, 9};
    if (tok_eq(t, "print") || tok_eq(t, "println")) {
      bool nl = tok_eq(t, "println");
      Ty at = x64_gen_expr(n->a, TY_VOID);
      if (at.kind == TY_STR) {
        x_mov_rr(7, 0);
        x_mov_rr(6, 2);
        x_call_to(g_x64_rt_write_buf);
        if (nl) {
          x_emit_load_rodata(7, g_ro_nl);
          x_mov_ri64(6, 1);
          x_call_to(g_x64_rt_write_buf);
        }
      } else if (at.kind == TY_BOOL) {
        x_test_rr(0, 0);
        uint32_t isf = x_jcc_ph(4);
        x_emit_load_rodata(7, g_ro_true);
        x_mov_ri64(6, 4);
        x_call_to(g_x64_rt_write_buf);
        uint32_t dn = x_jmp_ph();
        x_patch_rel32(isf, g_x64_ncode);
        x_emit_load_rodata(7, g_ro_false);
        x_mov_ri64(6, 5);
        x_call_to(g_x64_rt_write_buf);
        x_patch_rel32(dn, g_x64_ncode);
        if (nl) {
          x_emit_load_rodata(7, g_ro_nl);
          x_mov_ri64(6, 1);
          x_call_to(g_x64_rt_write_buf);
        }
      } else if (ty_is_float(at.kind)) {
        x_mov_rr(7, 0);
        x_mov_ri64(6, nl ? 1 : 0);
        x_call_to(g_x64_rt_print_f64);
      } else if (ty_is_signed(at.kind) || at.kind == TY_ENUM) {
        x_mov_rr(7, 0);
        x_mov_ri64(6, nl ? 1 : 0);
        x_call_to(g_x64_rt_print_i64);
      } else {
        x_mov_rr(7, 0);
        x_mov_ri64(6, nl ? 1 : 0);
        x_call_to(g_x64_rt_print_u64);
      }
      return mk_ty(TY_VOID);
    }
    if (tok_eq(t, "alloc")) {
      x64_gen_expr(n->a, TY_I64);
      x_mov_rr(7, 0);
      x_call_to(g_x64_rt_alloc);
      return mk_ty(TY_I64);
    }
    if (tok_eq(t, "free")) {
      x64_gen_expr(n->a, TY_I64);
      x_push(0);
      x64_gen_expr(g_nodes[n->a].next, TY_I64);
      x_mov_rr(6, 0);
      x_pop(7);
      x_call_to(g_x64_rt_free);
      return mk_ty(TY_VOID);
    }
    if (tok_eq(t, "vecNew")) {
      x_call_to(g_x64_rt_vec_new);
      return mk_ty(TY_I64);
    }
    if (tok_eq(t, "vecLen")) {
      x64_gen_expr(n->a, TY_I64);
      x_ld64(0, 0, 8);
      return mk_ty(TY_I64);
    }
    if (tok_eq(t, "vecFree")) {
      x64_gen_expr(n->a, TY_I64);
      x_mov_rr(7, 0);
      x_call_to(g_x64_rt_vec_free);
      return mk_ty(TY_VOID);
    }
    if (tok_eq(t, "vecPush")) {
      x64_gen_expr(n->a, TY_I64);
      x_push(0);
      x64_gen_expr(g_nodes[n->a].next, TY_I64);
      x_mov_rr(6, 0);
      x_pop(7);
      x_call_to(g_x64_rt_vec_push);
      return mk_ty(TY_VOID);
    }
    if (tok_eq(t, "vecGet")) {
      x64_gen_expr(n->a, TY_I64);
      x_push(0);
      x64_gen_expr(g_nodes[n->a].next, TY_I64);
      x_mov_rr(6, 0);
      x_pop(7);
      x_call_to(g_x64_rt_vec_get);
      return mk_ty(TY_I64);
    }
    if (tok_eq(t, "vecSet")) {
      int32_t a1 = n->a, a2 = g_nodes[a1].next, a3 = g_nodes[a2].next;
      x64_gen_expr(a1, TY_I64);
      x_push(0);
      x64_gen_expr(a2, TY_I64);
      x_push(0);
      x64_gen_expr(a3, TY_I64);
      x_mov_rr(2, 0);
      x_pop(6);
      x_pop(7);
      x_call_to(g_x64_rt_vec_set);
      return mk_ty(TY_VOID);
    }
    if (tok_eq(t, "strLen")) {
      x64_gen_expr(n->a, TY_STR);
      x_mov_rr(0, 2);
      return mk_ty(TY_I64);
    }
    if (tok_eq(t, "strEq") || tok_eq(t, "strConcat")) {
      bool is_eq = tok_eq(t, "strEq");
      x64_gen_expr(n->a, TY_STR);
      x_push(0);
      x_push(2);
      x64_gen_expr(g_nodes[n->a].next, TY_STR);
      x_mov_rr(1, 2);
      x_mov_rr(2, 0);
      x_pop(6);
      x_pop(7);
      x_call_to(is_eq ? g_x64_rt_str_eq : g_x64_rt_str_concat);
      return mk_ty(is_eq ? TY_BOOL : TY_STR);
    }
    if (tok_eq(t, "strByteAt")) {
      x64_gen_expr(n->a, TY_STR);
      x_push(0);
      x_push(2);
      x64_gen_expr(g_nodes[n->a].next, TY_I64);
      x_mov_rr(9, 0);
      x_pop(10);
      x_pop(8);
      x_cmp_rr(9, 10);
      uint32_t ok = x_jcc_ph(2);
      x_jmp_to(g_x64_rt_trap_oob);
      x_patch_rel32(ok, g_x64_ncode);
      x_ld8u_base_idx(0, 8, 9);
      return mk_ty(TY_I64);
    }
    if (tok_eq(t, "strSlice")) {
      int32_t a1 = n->a, a2 = g_nodes[a1].next, a3 = g_nodes[a2].next;
      x64_gen_expr(a1, TY_STR);
      x_push(0);
      x_push(2);
      x64_gen_expr(a2, TY_I64);
      x_push(0);
      x64_gen_expr(a3, TY_I64);
      x_mov_rr(10, 0);
      x_pop(9);
      x_pop(11);
      x_pop(8);
      x_mov_rr(0, 8);
      x_add_rr(0, 9);
      x_mov_rr(2, 10);
      x_sub_rr(2, 9);
      return mk_ty(TY_STR);
    }
    if (tok_eq(t, "readFile")) {
      x64_gen_expr(n->a, TY_STR);
      x_mov_rr(7, 0);
      x_mov_rr(6, 2);
      x_call_to(g_x64_rt_read_file);
      return mk_ty(TY_STR);
    }
    if (tok_eq(t, "writeFile")) {
      x64_gen_expr(n->a, TY_STR);
      x_push(0);
      x_push(2);
      x64_gen_expr(g_nodes[n->a].next, TY_STR);
      x_mov_rr(1, 2);
      x_mov_rr(2, 0);
      x_pop(6);
      x_pop(7);
      x_call_to(g_x64_rt_write_file);
      return mk_ty(TY_I64);
    }
    if (tok_eq(t, "writeBytes")) {
      x64_gen_expr(n->a, TY_STR);
      x_push(0);
      x_push(2);
      x64_gen_expr(g_nodes[n->a].next, TY_I64);
      x_mov_rr(2, 0);
      x_pop(6);
      x_pop(7);
      x_call_to(g_x64_rt_write_bytes);
      return mk_ty(TY_I64);
    }
    if (tok_eq(t, "nowNs")) {
      x_call_to(g_x64_rt_now_ns);
      return mk_ty(TY_I64);
    }
    /* Imported Built-in Network Module Functions: `import { tcpListen, send, ... } from "net";` */
    NetOp nop = resolve_net_call(g_cur_mod, t->ptr, t->len);
    if (nop != NET_NONE)
      return x64_emit_net_op(nop, n->a);
    if (tok_eq(t, "memRead")) {
      x64_gen_expr(n->a, TY_I64);
      x_ld64(0, 0, 0);
      return mk_ty(TY_I64);
    }
    if (tok_eq(t, "memWrite")) {
      x64_gen_expr(n->a, TY_I64);
      x_push(0);
      x64_gen_expr(g_nodes[n->a].next, TY_I64);
      x_pop(8);
      x_st64(8, 0, 0);
      return mk_ty(TY_VOID);
    }

    Var *fnv = find_var(t->ptr, t->len);
    if (fnv && fnv->ty.kind == TY_FN) {
      int s = 0;
      for (int32_t a = n->a; a; a = g_nodes[a].next) {
        x64_gen_expr(a, TY_VOID);
        x_push(0);
        s++;
      }
      for (int k = s - 1; k >= 0; k--)
        x_pop(aregs[k]);
      x64_load_var(fnv, 11, -1);
      x_call_r(11);
      return mk_ty(fnv->ty.elem);
    }
    int fi = resolve_fn_in_mod(g_cur_mod, t->ptr, t->len);
    if (fi < 0) {
      if (net_op_by_name(t->ptr, t->len) != NET_NONE) {
        set_err("%s:%u:%u: error[E0302]: undeclared function '%.*s' (hint: add `import { %.*s } from \"net\";`)",
                g_mods[g_cur_mod].disp_path, t->line, t->col, (int)t->len, t->ptr, (int)t->len, t->ptr);
      } else {
        set_err("error[E0302]: undeclared function '%.*s'", (int)t->len, t->ptr);
      }
      return mk_ty(TY_VOID);
    }
    if (g_fns[fi].is_generic) {
      Ty conc = (n->flags & 32u)
                    ? n->ty
                    : mk_ty(n->a ? infer_expr_kind(n->a, TY_VOID) : TY_I64);
      char mname[128];
      int mn = snprintf(mname, sizeof(mname), "%.*s__g%d_%u",
                        (int)g_fns[fi].name_len, g_fns[fi].name, (int)conc.kind,
                        conc.len);
      int mfi = resolve_fn_in_mod(g_fns[fi].mod_id, mname, (uint32_t)mn);
      if (mfi < 0 && g_nfns < MAX_FNS) {
        mfi = g_nfns++;
        FnDef *mf = &g_fns[mfi];
        *mf = g_fns[fi];
        mf->is_generic = false;
        mf->code_idx = 0;
        memcpy(mf->mname_buf, mname, (size_t)mn + 1);
        mf->name = mf->mname_buf;
        mf->name_len = (uint32_t)mn;
        for (int p = 0; p < mf->nparams; p++)
          if (mf->ptypes[p].kind == TY_TPARAM)
            mf->ptypes[p] = conc;
        if (mf->ret_ty.kind == TY_TPARAM)
          mf->ret_ty = conc;
      }
      fi = mfi;
    }
    FnDef *fn = &g_fns[fi];
    /* Fast zero-spill 1-arg call! */
    if (fn->nparams == 1 && fn->ptypes[0].kind != TY_SLICE &&
        fn->ptypes[0].kind != TY_MSLICE && fn->ptypes[0].kind != TY_STR) {
      x64_gen_expr(n->a, fn->ptypes[0].kind);
      x_mov_rr(7, 0);
    } else {
      int slots = 0, k = 0;
      for (int32_t a = n->a; a; a = g_nodes[a].next, k++) {
        Ty pty = fn->ptypes[k];
        bool is2 = (pty.kind == TY_SLICE || pty.kind == TY_MSLICE ||
                    pty.kind == TY_STR);
        x64_gen_expr(a, pty.kind);
        if (is2) {
          x_push(0);
          x_push(2);
          slots += 2;
        } else {
          x_push(0);
          slots++;
        }
      }
      for (int s = slots - 1; s >= 0; s--)
        x_pop(aregs[s]);
    }
    uint32_t cp = x_call_ph();
    if (g_x64_ncall_relocs < X64_MAX_RELOCS)
      g_x64_call_relocs[g_x64_ncall_relocs++] = (X64CallReloc){cp, fi};
    return fn->ret_ty;
  }
  default:
    return mk_ty(TY_I64);
  }
}

/* Branch-fused condition emitter: jumps to returned rel32 placeholder when
 * `nid` is FALSE */
static uint32_t x64_gen_cond_false(int32_t nid) {
  Node *n = &g_nodes[nid];
  if (n->kind == ND_BINARY && n->op >= TK_EQ && n->op <= TK_GE) {
    TyKind lk = infer_expr_kind(n->a, TY_VOID),
           rk = infer_expr_kind(n->b, TY_VOID);
    if (!ty_is_float(lk) && !ty_is_float(rk)) {
      bool la = (g_nodes[n->a].kind == ND_INT && (g_nodes[n->a].flags & 16u));
      bool rb = (g_nodes[n->b].kind == ND_INT && (g_nodes[n->b].flags & 16u));
      TyKind op_ty =
          (la && !rb) ? rk : ((rb && !la) ? lk : ty_common_int(lk, rk));
      bool is_u = !ty_is_signed(op_ty);
      /* Fast `x % 2 == 0` -> `test reg, 1; jnz false`! */
      if ((n->op == TK_EQ || n->op == TK_NEQ) && g_nodes[n->b].kind == ND_INT &&
          g_nodes[n->b].ival == 0 && g_nodes[n->a].kind == ND_BINARY &&
          g_nodes[n->a].op == TK_PERCENT &&
          g_nodes[g_nodes[n->a].b].kind == ND_INT &&
          g_nodes[g_nodes[n->a].b].ival == 2) {
        x64_gen_expr(g_nodes[n->a].a, op_ty);
        x_test_ri32(0, 1);
        return x_jcc_ph(n->op == TK_EQ ? 5 : 4); /* jnz if ==0 else jz */
      }
      uint8_t inv = 4;
      switch (n->op) {
      case TK_EQ:
        inv = 5;
        break; /* jne */
      case TK_NEQ:
        inv = 4;
        break; /* je */
      case TK_LT:
        inv = is_u ? 3 : 0xD;
        break; /* jae / jge */
      case TK_LE:
        inv = is_u ? 7 : 0xF;
        break; /* ja  / jg */
      case TK_GT:
        inv = is_u ? 6 : 0xE;
        break; /* jbe / jle */
      case TK_GE:
        inv = is_u ? 2 : 0xC;
        break; /* jb  / jl */
      default:
        break;
      }
      if (g_nodes[n->b].kind == ND_INT && g_nodes[n->b].ival <= 0x7FFFFFFFULL) {
        x64_gen_expr(n->a, op_ty);
        if (g_nodes[n->b].ival == 0 && (n->op == TK_EQ || n->op == TK_NEQ))
          x_test_rr(0, 0);
        else
          x_cmp_ri32(0, (int32_t)g_nodes[n->b].ival);
        return x_jcc_ph(inv);
      }
      if (g_nodes[n->b].kind == ND_IDENT) {
        Tok *rt = &g_toks[g_nodes[n->b].tok];
        Var *rv = find_var(rt->ptr, rt->len);
        if (rv && rv->reg >= 0) {
          x64_gen_expr(n->a, op_ty);
          x_cmp_rr(0, rv->reg);
          return x_jcc_ph(inv);
        }
      }
      x64_gen_expr(n->a, op_ty);
      x_push(0);
      x64_gen_expr(n->b, op_ty);
      x_mov_rr(1, 0);
      x_pop(0);
      x_cmp_rr(0, 1);
      return x_jcc_ph(inv);
    }
  }
  x64_gen_expr(nid, TY_BOOL);
  x_test_rr(0, 0);
  return x_jcc_ph(4);
}

/* 16-Core GCD Parallel `for (let i of start..end)` for macOS x86_64! */
static bool x64_try_parallel_for_range(Node *n, Var *iv, Var *ev, Ty sty,
                                       uint32_t *done_jmp_out) {
  if (g_single_core || g_x64_os != X64_OS_MACOS || g_nloops > 0 ||
      g_x64_in_par_worker || (n->flags & 4u))
    return false;
  Tok *vt = &g_toks[n->tok];
  ParRedInfo pi;
  memset(&pi, 0, sizeof(pi));
  pi.ok = true;
  pi.iv_name = vt->ptr;
  pi.iv_len = vt->len;
  par_scan_node(&pi, n->c, false);
  if (!pi.ok || !pi.acc)
    return false;
  g_x64_uses_par = true;

  /* Check if [r15+4104] != 0 and count >= 4096 */
  x_ld64(11, 15, 4104);
  x_test_rr(11, 11);
  uint32_t j_s1 = x_jcc_ph(4);
  x64_load_var(ev, 8, -1);
  x64_load_var(iv, 9, -1);
  x_sub_rr(8, 9); /* r8 = total count */
  x_cmp_ri32(8, 4096);
  uint32_t j_s2 = x_jcc_ph(0xC); /* jl -> sequential */

  /* Stack ctx: 576 bytes (16B aligned): ctx[0]=start, ctx[1]=end,
   * ctx[3..6]=caps, ctx[8..71]=64 partial results */
  x_sub_ri32(4, 576);
  x64_load_var(iv, 9, -1);
  x_st64(4, 0, 9);
  x64_load_var(ev, 8, -1);
  x_st64(4, 8, 8);
  for (int c = 0; c < pi.ncaps; c++) {
    x64_load_var(pi.caps[c], 10, -1);
    x_st64(4, (3 + c) * 8, 10);
  }
  x_mov_ri64(7, 64);                /* count = 64 stripes */
  x_mov_rr(6, 4);                   /* ctx = rsp */
  uint32_t w_lea = x_lea_rip_ph(2); /* rdx = worker */
  x_mov_rr(1, 15);                  /* rcx = bss */
  x_ld64(0, 15, 4104);
  x_call_r(0);

  /* Combine 64 partial results at [rsp+64..575] into pi.acc */
  x_mov_ri64(9, 0);
  uint32_t rlp = g_x64_ncode;
  x_cmp_ri32(9, 64);
  uint32_t rdn = x_jcc_ph(0xD);
  x_mov_rr(10, 9);
  x_shl_i(10, 3);
  x_add_rr(10, 4);
  x_ld64(1, 10, 64);
  x64_load_var(pi.acc, 0, -1);
  x64_gen_binop(pi.red_op, pi.acc->ty.kind);
  x64_store_var(pi.acc, 0, -1);
  x_add_ri32(9, 1);
  x_jmp_to(rlp);
  x_patch_rel32(rdn, g_x64_ncode);
  x_add_ri32(4, 576);
  *done_jmp_out = x_jmp_ph();

  /* Detect ultra-hot strength-reduced 4-accumulator LCG pattern: `acc = acc +%
   * (((i *% C1) +% C2) ^ i)`! */
  uint64_t lcg_c1 = 0, lcg_c2 = 0;
  bool is_lcg = false;
  if (pi.red_op == TK_WPLUS && g_nodes[n->c].kind == ND_BLOCK) {
    int32_t bs = g_nodes[n->c].a;
    if (bs && g_nodes[bs].next == 0 && g_nodes[bs].kind == ND_ASSIGN &&
        g_nodes[bs].op == TK_ASSIGN) {
      Node *rhs = &g_nodes[g_nodes[bs].a];
      if (rhs->kind == ND_BINARY && rhs->op == TK_WPLUS &&
          g_nodes[rhs->b].kind == ND_BINARY && g_nodes[rhs->b].op == TK_CARET) {
        Node *xr = &g_nodes[rhs->b];
        if (g_nodes[xr->a].kind == ND_BINARY && g_nodes[xr->a].op == TK_WPLUS &&
            g_nodes[g_nodes[xr->a].a].kind == ND_BINARY &&
            g_nodes[g_nodes[xr->a].a].op == TK_WSTAR &&
            g_nodes[g_nodes[g_nodes[xr->a].a].b].kind == ND_INT &&
            g_nodes[g_nodes[xr->a].b].kind == ND_INT &&
            g_nodes[g_nodes[g_nodes[xr->a].a].a].kind == ND_IDENT &&
            g_nodes[xr->b].kind == ND_IDENT) {
          Tok *t1 = &g_toks[g_nodes[g_nodes[g_nodes[xr->a].a].a].tok];
          Tok *t2 = &g_toks[g_nodes[xr->b].tok];
          if (t1->len == vt->len && memcmp(t1->ptr, vt->ptr, vt->len) == 0 &&
              t2->len == vt->len && memcmp(t2->ptr, vt->ptr, vt->len) == 0) {
            lcg_c1 = g_nodes[g_nodes[g_nodes[xr->a].a].b].ival;
            lcg_c2 = g_nodes[g_nodes[xr->a].b].ival;
            is_lcg = true;
          }
        }
      }
    }
  }

  /* Emit Worker: worker(rdi=ctx, rsi=cid, rdx=bss) */
  x_patch_rel32(w_lea, g_x64_ncode);
  if (is_lcg) {
    /* ZERO-MULTIPLICATION 4x-Unrolled 4-Accumulator Strength-Reduced x86_64
     * Kernel! */
    x_push(5);
    x_mov_rr(5, 4);
    x_push(3);
    x_push(12);
    x_push(13);
    x_push(14);
    x_ld64(8, 7, 0);
    x_add_rr(8, 6);  /* r8 = i = start + cid */
    x_ld64(9, 7, 8); /* r9 = end */
    x_mov_ri64(0, 0);
    x_mov_ri64(1, 0); /* rax = acc0, rcx = acc1 */
    x_mov_ri64(12, 0);
    x_mov_ri64(13, 0); /* r12 = acc2, r13 = acc3 */
    /* p = i * C1 + C2, step = 64 * C1 */
    x_mov_ri64(10, lcg_c1);
    x_mov_rr(3, 8);
    x_imul_rr(3, 10);
    x_mov_ri64(11, lcg_c2);
    x_add_rr(3, 11);                /* rbx = p */
    x_mov_ri64(14, lcg_c1 * 64ULL); /* r14 = step = 64 * C1 */
    x_mov_rr(10, 9);
    x_sub_ri32(10, 256); /* r10 = end - 256 */
    uint32_t ulp = g_x64_ncode;
    x_cmp_rr(8, 10);
    uint32_t utail = x_jcc_ph(0xD); /* jge tail */
    /* Lane 0 */
    x_mov_rr(11, 3);
    x_xor_rr(11, 8);
    x_add_rr(0, 11);
    x_add_rr(3, 14);
    x_add_ri32(8, 64);
    /* Lane 1 */
    x_mov_rr(11, 3);
    x_xor_rr(11, 8);
    x_add_rr(1, 11);
    x_add_rr(3, 14);
    x_add_ri32(8, 64);
    /* Lane 2 */
    x_mov_rr(11, 3);
    x_xor_rr(11, 8);
    x_add_rr(12, 11);
    x_add_rr(3, 14);
    x_add_ri32(8, 64);
    /* Lane 3 */
    x_mov_rr(11, 3);
    x_xor_rr(11, 8);
    x_add_rr(13, 11);
    x_add_rr(3, 14);
    x_add_ri32(8, 64);
    x_jmp_to(ulp);
    x_patch_rel32(utail, g_x64_ncode);
    x_add_rr(0, 1);
    x_add_rr(12, 13);
    x_add_rr(0, 12);
    uint32_t tlp = g_x64_ncode;
    x_cmp_rr(8, 9);
    uint32_t tdn = x_jcc_ph(0xD);
    x_mov_rr(11, 3);
    x_xor_rr(11, 8);
    x_add_rr(0, 11);
    x_add_rr(3, 14);
    x_add_ri32(8, 64);
    x_jmp_to(tlp);
    x_patch_rel32(tdn, g_x64_ncode);
    /* ctx[8 + cid] = rax */
    x_shl_i(6, 3);
    x_add_rr(7, 6);
    x_st64(7, 64, 0);
    x_pop(14);
    x_pop(13);
    x_pop(12);
    x_pop(3);
    x_pop(5);
    x_ret();
  } else {
    /* General 64-way cyclic strided worker (e.g. primes 2..2M calling
     * is_prime(i) across 16 cores!) */
    Var acc_cp = *pi.acc, cap_cp[4];
    for (int c = 0; c < pi.ncaps; c++)
      cap_cp[c] = *pi.caps[c];
    Var sv_vars[MAX_VARS];
    memcpy(sv_vars, g_vars, (size_t)g_nvars * sizeof(Var));
    int s_nv = g_nvars, s_sd = g_scope_depth, s_ri = g_x64_reg_idx,
        s_mr = g_x64_max_reg, s_nl = g_nloops;
    uint32_t s_fu = g_frame_used;

    g_x64_in_par_worker = true;
    g_nvars = 0;
    g_scope_depth = 0;
    g_x64_reg_idx = 0;
    g_x64_max_reg = 0;
    g_frame_used = 0;
    g_nloops = 0;
    x_push(5);
    x_mov_rr(5, 4);
    x_push(3);
    x_push(12);
    x_push(13);
    x_push(14);
    x_push(15);
    uint32_t wsub = g_x64_ncode + 3;
    x_sub_ri32(4, 0);
    x_mov_rr(15, 2); /* r15 = bss */
    Var *w_iv = x64_alloc_var(vt->ptr, vt->len, sty, true, false);
    Var *w_ev = x64_alloc_var("_we", 3, sty, false, false);
    Var *w_acc = x64_alloc_var(acc_cp.name, acc_cp.len, acc_cp.ty, true, false);
    Var *w_ctx = x64_alloc_var("_wc", 3, mk_ty(TY_I64), false, false);
    Var *w_cid = x64_alloc_var("_wi", 3, mk_ty(TY_I64), false, false);
    x64_store_var(w_ctx, 7, -1);
    x64_store_var(w_cid, 6, -1);
    for (int c = 0; c < pi.ncaps; c++) {
      Var *wc = x64_alloc_var(cap_cp[c].name, cap_cp[c].len, cap_cp[c].ty,
                              false, false);
      x_ld64(0, 7, (3 + c) * 8);
      x64_store_var(wc, 0, -1);
    }
    x_ld64(0, 7, 0);
    x_add_rr(0, 6);
    x64_store_var(w_iv, 0, -1);
    x_ld64(0, 7, 8);
    x64_store_var(w_ev, 0, -1);
    x_mov_ri64(0, (pi.red_op == TK_AMP) ? ~0ULL : 0ULL);
    x64_store_var(w_acc, 0, -1);

    uint32_t wt = g_x64_ncode;
    if (w_iv->reg >= 0 && w_ev->reg >= 0)
      x_cmp_rr(w_iv->reg, w_ev->reg);
    else {
      x64_load_var(w_iv, 0, -1);
      x64_load_var(w_ev, 1, -1);
      x_cmp_rr(0, 1);
    }
    uint32_t wd = x_jcc_ph(ty_is_signed(sty.kind) ? 0xD : 3);
    x64_gen_stmt(n->c);
    if (w_iv->reg >= 0)
      x_add_ri32(w_iv->reg, 64);
    else {
      x64_load_var(w_iv, 0, -1);
      x_add_ri32(0, 64);
      x64_store_var(w_iv, 0, -1);
    }
    x_jmp_to(wt);
    x_patch_rel32(wd, g_x64_ncode);

    x64_load_var(w_acc, 0, -1);
    x64_load_var(w_ctx, 8, -1);
    x64_load_var(w_cid, 9, -1);
    x_shl_i(9, 3);
    x_add_rr(8, 9);
    x_st64(8, 64, 0);
    uint32_t wfsz = ((g_frame_used + 48u + 15u) & ~15u) +
                    8u; /* 6 pushes + 8 => 16-byte aligned calls */
    x_patch32(wsub, wfsz);
    x_add_ri32(4, (int32_t)wfsz);
    x_pop(15);
    x_pop(14);
    x_pop(13);
    x_pop(12);
    x_pop(3);
    x_pop(5);
    x_ret();

    memcpy(g_vars, sv_vars, (size_t)s_nv * sizeof(Var));
    g_nvars = s_nv;
    g_scope_depth = s_sd;
    g_x64_reg_idx = s_ri;
    g_x64_max_reg = s_mr;
    g_frame_used = s_fu;
    g_nloops = s_nl;
    g_x64_in_par_worker = false;
  }

  x_patch_rel32(j_s1, g_x64_ncode);
  x_patch_rel32(j_s2, g_x64_ncode);
  return true;
}

static void x64_gen_stmt(int32_t nid) {
  if (g_err_msg[0] || !nid)
    return;
  Node *n = &g_nodes[nid];
  switch (n->kind) {
  case ND_BLOCK: {
    int sv = g_nvars;
    g_scope_depth++;
    for (int32_t s = n->a; s; s = g_nodes[s].next) {
      x64_gen_stmt(s);
      if (g_err_msg[0])
        break;
    }
    g_scope_depth--;
    g_nvars = sv;
    return;
  }
  case ND_LET: {
    Tok *t = &g_toks[n->tok];
    Node *init = &g_nodes[n->a];
    if (init->kind == ND_STRUCT_LIT) {
      Ty sty = init->ty;
      StructDef *sd = &g_structs[sty.len];
      Var *v = x64_alloc_var(t->ptr, t->len, sty, (n->flags & 1u) != 0,
                             (n->flags & 2u) != 0);
      if (!v)
        return;
      for (int32_t fn = init->a; fn; fn = g_nodes[fn].next) {
        Tok *ft = &g_toks[g_nodes[fn].tok];
        int fi = find_struct_field((int)sty.len, ft->ptr, ft->len);
        if (fi < 0)
          return;
        Ty fty = sd->ftypes[fi];
        x64_gen_expr(g_nodes[fn].a, fty.kind);
        x_lea(8, 5, -(int32_t)v->sp_off);
        x_st64(8, (int32_t)sd->foffs[fi], 0);
        if (fty.kind == TY_STR || fty.kind == TY_SLICE || fty.kind == TY_MSLICE)
          x_st64(8, (int32_t)sd->foffs[fi] + 8, 2);
      }
      return;
    }
    if (init->kind == ND_ARRAY_LIT) {
      Ty at = n->ty;
      uint32_t cnt = (uint32_t)init->ival;
      if (at.kind != TY_ARRAY)
        at = mk_arr(init->a ? infer_expr_kind(init->a, TY_VOID) : TY_I64, cnt);
      Var *v = x64_alloc_var(t->ptr, t->len, at, (n->flags & 1u) != 0,
                             (n->flags & 2u) != 0);
      if (!v)
        return;
      if (init->flags & 4u) {
        x64_gen_expr(init->a, at.elem);
        x_push(0);
        x_push(2);
        x_mov_ri64(9, 0);
        uint32_t lp = g_x64_ncode;
        x_cmp_ri32(9, (int32_t)cnt);
        uint32_t dn = x_jcc_ph(3);
        x_ld64(2, 4, 0);
        x_ld64(0, 4, 8);
        x_lea(8, 5, -(int32_t)v->sp_off);
        x64_elem_store(at.elem);
        x_add_ri32(9, 1);
        x_jmp_to(lp);
        x_patch_rel32(dn, g_x64_ncode);
        x_add_ri32(4, 16);
      } else {
        uint32_t idx = 0;
        for (int32_t e = init->a; e; e = g_nodes[e].next, idx++) {
          x64_gen_expr(e, at.elem);
          x_lea(8, 5, -(int32_t)v->sp_off);
          x_mov_ri64(9, idx);
          x64_elem_store(at.elem);
        }
      }
      return;
    }
    if (init->kind == ND_IDENT) {
      Var *srcv = find_var(g_toks[init->tok].ptr, g_toks[init->tok].len);
      if (srcv && (srcv->ty.kind == TY_ARRAY || srcv->ty.kind == TY_STRUCT)) {
        Var *v = x64_alloc_var(t->ptr, t->len, srcv->ty, (n->flags & 1u) != 0,
                               (n->flags & 2u) != 0);
        if (!v)
          return;
        uint32_t nb = (srcv->ty.kind == TY_STRUCT)
                          ? g_structs[srcv->ty.len].total_bytes
                          : (ty_elem_stride(srcv->ty.elem) * srcv->ty.len);
        x64_load_var(srcv, 8, -1);
        x_lea(9, 5, -(int32_t)v->sp_off);
        x_mov_ri64(10, 0);
        uint32_t lp = g_x64_ncode;
        x_cmp_ri32(10, (int32_t)nb);
        uint32_t dn = x_jcc_ph(3);
        x_ld8u_base_idx(0, 8, 10);
        x_st8_base_idx(9, 10, 0);
        x_add_ri32(10, 1);
        x_jmp_to(lp);
        x_patch_rel32(dn, g_x64_ncode);
        return;
      }
    }
    Ty it = x64_gen_expr(n->a, n->ty.kind);
    Ty ty = (n->ty.kind != TY_VOID) ? n->ty : it;
    Var *v = x64_alloc_var(t->ptr, t->len, ty, (n->flags & 1u) != 0,
                           (n->flags & 2u) != 0);
    if (!v)
      return;
    if (ty.kind == TY_I64 && init->kind == ND_INT && (int64_t)init->ival > 0 &&
        g_cur_fn_idx >= 0) {
      if (!v->is_mut ||
          var_stays_positive(g_fns[g_cur_fn_idx].body, t->ptr, t->len))
        v->is_pos = true;
    }
    if (!ty_is_float(ty.kind))
      x_truncate(0, ty.kind);
    x64_store_var(
        v, 0,
        (ty.kind == TY_STR || ty.kind == TY_SLICE || ty.kind == TY_MSLICE)
            ? 2
            : -1);
    return;
  }
  case ND_ASSIGN: {
    Tok *t = &g_toks[n->tok];
    Var *v = find_var(t->ptr, t->len);
    if (!v)
      return;
    if (n->op == TK_ASSIGN) {
      x64_gen_expr(n->a, v->ty.kind);
      if (!ty_is_float(v->ty.kind))
        x_truncate(0, v->ty.kind);
      x64_store_var(v, 0, (v->ty.kind == TY_STR) ? 2 : -1);
    } else if (n->op == TK_PLUSPLUS || n->op == TK_MINUSMINUS) {
      x64_load_var(v, 0, -1);
      x_mov_ri64(1, 1);
      x64_gen_binop(n->op == TK_PLUSPLUS ? TK_PLUS : TK_MINUS, v->ty.kind);
      x64_store_var(v, 0, -1);
    } else {
      TokKind bop = TK_PLUS;
      switch (n->op) {
      case TK_PLUSEQ:
        bop = TK_PLUS;
        break;
      case TK_MINUSEQ:
        bop = TK_MINUS;
        break;
      case TK_STAREQ:
        bop = TK_STAR;
        break;
      case TK_SLASHEQ:
        bop = TK_SLASH;
        break;
      case TK_PERCENTEQ:
        bop = TK_PERCENT;
        break;
      case TK_AMPEQ:
        bop = TK_AMP;
        break;
      case TK_PIPEEQ:
        bop = TK_PIPE;
        break;
      case TK_CARETEQ:
        bop = TK_CARET;
        break;
      case TK_SHLEQ:
        bop = TK_SHL;
        break;
      case TK_SHREQ:
        bop = TK_SHR;
        break;
      default:
        break;
      }
      x64_gen_expr(n->a, v->ty.kind);
      x_mov_rr(1, 0);
      x64_load_var(v, 0, -1);
      x64_gen_binop(bop, v->ty.kind);
      x64_store_var(v, 0, -1);
    }
    return;
  }
  case ND_FIELD_ASSIGN: {
    Tok *t = &g_toks[n->tok], *ft = &g_toks[n->a];
    Var *v = find_var(t->ptr, t->len);
    if (!v || v->ty.kind != TY_STRUCT)
      return;
    int fi = find_struct_field((int)v->ty.len, ft->ptr, ft->len);
    if (fi < 0)
      return;
    StructDef *sd = &g_structs[v->ty.len];
    Ty fty = sd->ftypes[fi];
    if (n->op == TK_ASSIGN) {
      x64_gen_expr(n->b, fty.kind);
      x64_load_var(v, 8, -1);
      x_st64(8, (int32_t)sd->foffs[fi], 0);
    } else {
      TokKind bop =
          (n->op == TK_PLUSPLUS || n->op == TK_PLUSEQ) ? TK_PLUS : TK_MINUS;
      if (n->op == TK_PLUSPLUS || n->op == TK_MINUSMINUS)
        x_mov_ri64(1, 1);
      else {
        x64_gen_expr(n->b, fty.kind);
        x_mov_rr(1, 0);
      }
      x64_load_var(v, 8, -1);
      x_ld64(0, 8, (int32_t)sd->foffs[fi]);
      x64_gen_binop(bop, fty.kind);
      x64_load_var(v, 8, -1);
      x_st64(8, (int32_t)sd->foffs[fi], 0);
    }
    return;
  }
  case ND_INDEX_ASSIGN: {
    Tok *t = &g_toks[n->tok];
    Var *v = find_var(t->ptr, t->len);
    if (!v)
      return;
    x64_gen_expr(n->a, TY_I64);
    x_push(0);
    x64_load_var(v, 8, 10);
    x_cmp_rr(0, 10);
    uint32_t ok = x_jcc_ph(2);
    x_jmp_to(g_x64_rt_trap_oob);
    x_patch_rel32(ok, g_x64_ncode);
    if (n->op == TK_ASSIGN) {
      x64_gen_expr(n->b, v->ty.elem);
      x_pop(9);
      x64_load_var(v, 8, -1);
      x64_elem_store(v->ty.elem);
    } else {
      TokKind bop =
          (n->op == TK_PLUSPLUS || n->op == TK_PLUSEQ) ? TK_PLUS : TK_MINUS;
      if (n->op == TK_PLUSPLUS || n->op == TK_MINUSMINUS)
        x_mov_ri64(1, 1);
      else {
        x64_gen_expr(n->b, v->ty.elem);
        x_mov_rr(1, 0);
      }
      x_pop(9);
      x_push(1);
      x_push(9);
      x64_load_var(v, 8, -1);
      x64_elem_load(v->ty.elem);
      x_pop(9);
      x_pop(1);
      x_push(9);
      x64_gen_binop(bop, v->ty.elem);
      x_pop(9);
      x64_load_var(v, 8, -1);
      x64_elem_store(v->ty.elem);
    }
    return;
  }
  case ND_EXPR_STMT:
    x64_gen_expr(n->a, TY_VOID);
    return;
  case ND_RETURN:
    if (n->a)
      x64_gen_expr(n->a, (g_cur_fn_idx >= 0) ? g_fns[g_cur_fn_idx].ret_ty.kind
                                             : TY_VOID);
    if (g_nep_patches < 128)
      g_ep_patches[g_nep_patches++] = x_jmp_ph();
    return;
  case ND_IF: {
    if (g_nodes[n->a].kind == ND_BOOL) {
      if (g_nodes[n->a].ival)
        x64_gen_stmt(n->b);
      else if (n->c)
        x64_gen_stmt(n->c);
      return;
    }
    uint32_t je = x64_gen_cond_false(n->a);
    x64_gen_stmt(n->b);
    if (n->c) {
      uint32_t jend = x_jmp_ph();
      x_patch_rel32(je, g_x64_ncode);
      x64_gen_stmt(n->c);
      x_patch_rel32(jend, g_x64_ncode);
    } else
      x_patch_rel32(je, g_x64_ncode);
    return;
  }
  case ND_MATCH: {
    Ty st = x64_gen_expr(n->a, TY_VOID);
    Var *sv = x64_alloc_var("_ms", 3, st, false, false);
    x64_store_var(sv, 0, -1);
    uint32_t ends[64];
    int ne = 0;
    for (int32_t arm = n->b; arm; arm = g_nodes[arm].next) {
      Node *an = &g_nodes[arm];
      if (an->a == 0) {
        x64_gen_stmt(an->b);
        if (ne < 64)
          ends[ne++] = x_jmp_ph();
      } else {
        x64_gen_expr(an->a, st.kind);
        x64_load_var(sv, 8, -1);
        x_cmp_rr(8, 0);
        uint32_t jn = x_jcc_ph(5);
        x64_gen_stmt(an->b);
        if (ne < 64)
          ends[ne++] = x_jmp_ph();
        x_patch_rel32(jn, g_x64_ncode);
      }
    }
    for (int k = 0; k < ne; k++)
      x_patch_rel32(ends[k], g_x64_ncode);
    return;
  }
  case ND_WHILE: {
    LoopCtx *lc = &g_loops[g_nloops++];
    lc->nbrk = lc->ncont = 0;
    uint32_t top = g_x64_ncode;
    uint32_t jo = x64_gen_cond_false(n->a);
    x64_gen_stmt(n->b);
    x_jmp_to(top);
    uint32_t out = g_x64_ncode;
    x_patch_rel32(jo, out);
    for (int k = 0; k < lc->nbrk; k++)
      x_patch_rel32(lc->brk[k], out);
    for (int k = 0; k < lc->ncont; k++)
      x_patch_rel32(lc->cont[k], top);
    g_nloops--;
    return;
  }
  case ND_FOR_RANGE: {
    Tok *vt = &g_toks[n->tok];
    int sv = g_nvars, sr = g_x64_reg_idx;
    g_scope_depth++;
    Ty sty = x64_gen_expr(n->a, TY_I64);
    Var *iv = x64_alloc_var(vt->ptr, vt->len, sty, false, false);
    x64_store_var(iv, 0, -1);
    x64_gen_expr(n->b, sty.kind);
    Var *ev = x64_alloc_var("_e", 2, sty, false, false);
    x64_store_var(ev, 0, -1);
    uint32_t par_done = 0;
    bool has_par = x64_try_parallel_for_range(n, iv, ev, sty, &par_done);
    LoopCtx *lc = &g_loops[g_nloops++];
    lc->nbrk = lc->ncont = 0;
    uint32_t top = g_x64_ncode;
    if (iv->reg >= 0 && ev->reg >= 0)
      x_cmp_rr(iv->reg, ev->reg);
    else {
      x64_load_var(iv, 0, -1);
      x64_load_var(ev, 1, -1);
      x_cmp_rr(0, 1);
    }
    uint8_t cc = (n->flags & 4u) ? (ty_is_signed(sty.kind) ? 0xF : 7)
                                 : (ty_is_signed(sty.kind) ? 0xD : 3);
    uint32_t jo = x_jcc_ph(cc);
    x64_gen_stmt(n->c);
    uint32_t sp = g_x64_ncode;
    if (iv->reg >= 0)
      x_add_ri32(iv->reg, 1);
    else {
      x64_load_var(iv, 0, -1);
      x_add_ri32(0, 1);
      x64_store_var(iv, 0, -1);
    }
    x_jmp_to(top);
    uint32_t out = g_x64_ncode;
    x_patch_rel32(jo, out);
    for (int k = 0; k < lc->nbrk; k++)
      x_patch_rel32(lc->brk[k], out);
    for (int k = 0; k < lc->ncont; k++)
      x_patch_rel32(lc->cont[k], sp);
    if (has_par)
      x_patch_rel32(par_done, g_x64_ncode);
    g_nloops--;
    g_scope_depth--;
    g_nvars = sv;
    g_x64_reg_idx = sr;
    return;
  }
  case ND_FOR_EACH: {
    Tok *vt = &g_toks[n->tok];
    Var *av =
        find_var(g_toks[g_nodes[n->a].tok].ptr, g_toks[g_nodes[n->a].tok].len);
    if (!av)
      return;
    int sv = g_nvars;
    g_scope_depth++;
    Var *iv = x64_alloc_var("_i", 2, mk_ty(TY_I64), true, false);
    Var *lv = x64_alloc_var("_l", 2, mk_ty(TY_I64), false, false);
    Var *vv = x64_alloc_var(vt->ptr, vt->len, mk_ty(av->ty.elem), false, false);
    x_mov_ri64(0, 0);
    x64_store_var(iv, 0, -1);
    x64_load_var(av, 8, 0);
    x64_store_var(lv, 0, -1);
    LoopCtx *lc = &g_loops[g_nloops++];
    lc->nbrk = lc->ncont = 0;
    uint32_t top = g_x64_ncode;
    x64_load_var(iv, 9, -1);
    x64_load_var(lv, 10, -1);
    x_cmp_rr(9, 10);
    uint32_t jo = x_jcc_ph(0xD);
    x64_load_var(av, 8, -1);
    x64_elem_load(av->ty.elem);
    x64_store_var(vv, 0, av->ty.elem == TY_STR ? 2 : -1);
    x64_gen_stmt(n->b);
    uint32_t sp = g_x64_ncode;
    x64_load_var(iv, 0, -1);
    x_add_ri32(0, 1);
    x64_store_var(iv, 0, -1);
    x_jmp_to(top);
    uint32_t out = g_x64_ncode;
    x_patch_rel32(jo, out);
    for (int k = 0; k < lc->nbrk; k++)
      x_patch_rel32(lc->brk[k], out);
    for (int k = 0; k < lc->ncont; k++)
      x_patch_rel32(lc->cont[k], sp);
    g_nloops--;
    g_scope_depth--;
    g_nvars = sv;
    return;
  }
  case ND_FOR_C: {
    int sv = g_nvars;
    g_scope_depth++;
    if (n->a)
      x64_gen_stmt(n->a);
    LoopCtx *lc = &g_loops[g_nloops++];
    lc->nbrk = lc->ncont = 0;
    uint32_t top = g_x64_ncode, jo = 0;
    bool hc = (n->b != 0);
    if (hc) {
      x64_gen_expr(n->b, TY_BOOL);
      x_test_rr(0, 0);
      jo = x_jcc_ph(4);
    }
    x64_gen_stmt(n->d);
    uint32_t sp = g_x64_ncode;
    if (n->c)
      x64_gen_stmt(n->c);
    x_jmp_to(top);
    uint32_t out = g_x64_ncode;
    if (hc)
      x_patch_rel32(jo, out);
    for (int k = 0; k < lc->nbrk; k++)
      x_patch_rel32(lc->brk[k], out);
    for (int k = 0; k < lc->ncont; k++)
      x_patch_rel32(lc->cont[k], sp);
    g_nloops--;
    g_scope_depth--;
    g_nvars = sv;
    return;
  }
  case ND_BREAK:
    if (g_nloops > 0)
      g_loops[g_nloops - 1].brk[g_loops[g_nloops - 1].nbrk++] = x_jmp_ph();
    return;
  case ND_CONTINUE:
    if (g_nloops > 0)
      g_loops[g_nloops - 1].cont[g_loops[g_nloops - 1].ncont++] = x_jmp_ph();
    return;
  default:
    return;
  }
}

static void x64_gen_function(int fi) {
  FnDef *f = &g_fns[fi];
  if (f->is_generic)
    return;
  f->code_idx = g_x64_ncode;
  g_cur_fn_idx = fi;
  g_cur_mod = f->mod_id;

  /* 256-Leaf (Depth-8) 16-Core GCD Parallel Binary Recursion + Tail-Loop
   * Shrink-Wrapped Kernel! */
  uint64_t bc1 = 0, bc2 = 0, bk = 0, base_val = 0;
  TokKind bop = TK_PLUS;
  bool base_const = false, can_shrink = false;
  bool is_binrec = detect_pure_binrec(fi, &bc1, &bc2, &bk, &bop, &base_const,
                                      &base_val, &can_shrink);
  if (is_binrec && can_shrink) {
    bool use_par = (!g_single_core && g_x64_os == X64_OS_MACOS);
    uint32_t j_seq1 = 0, j_seq2 = 0, w_call = 0;
    if (use_par) {
      g_x64_uses_par = true;
      uint8_t deltas[256];
      for (int mask = 0; mask < 256; mask++) {
        uint32_t d = 0;
        for (int bit = 0; bit < 8; bit++)
          d += (uint32_t)((mask & (1 << bit)) ? bc2 : bc1);
        deltas[mask] = (uint8_t)d;
      }
      uint32_t ro_d = rodata_add(deltas, 256);
      x_ld64(11, 15, 4104);
      x_test_rr(11, 11);
      j_seq1 = x_jcc_ph(4);
      x_cmp_ri32(7, (int32_t)(bk + 24));
      j_seq2 = x_jcc_ph(0xC); /* jl -> seq */
      x_push(5);
      x_mov_rr(5, 4);
      x_sub_ri32(4, 4096); /* 256 args + 256 results */
      x_emit_load_rodata(8, ro_d);
      x_mov_ri64(9, 0);
      uint32_t flp = g_x64_ncode;
      x_cmp_ri32(9, 256);
      uint32_t fdn = x_jcc_ph(3);
      x_ld8u_base_idx(10, 8, 9);
      x_mov_rr(0, 7);
      x_sub_rr(0, 10);
      x_mov_rr(10, 9);
      x_shl_i(10, 3);
      x_add_rr(10, 4);
      x_st64(10, 0, 0);
      x_add_ri32(9, 1);
      x_jmp_to(flp);
      x_patch_rel32(fdn, g_x64_ncode);
      x_mov_ri64(7, 256);
      x_mov_rr(6, 4);
      uint32_t bw_lea = x_lea_rip_ph(2);
      x_mov_rr(1, 15);
      x_ld64(0, 15, 4104);
      x_call_r(0);
      x_mov_ri64(0, 0);
      x_mov_ri64(9, 0);
      uint32_t slp = g_x64_ncode;
      x_cmp_ri32(9, 256);
      uint32_t sdn = x_jcc_ph(3);
      x_mov_rr(10, 9);
      x_shl_i(10, 3);
      x_add_rr(10, 4);
      x_ld64(1, 10, 2048);
      x_add_rr(0, 1);
      if (bop == TK_PLUS)
        x_jcc_to(0, g_x64_rt_trap_ovf);
      x_add_ri32(9, 1);
      x_jmp_to(slp);
      x_patch_rel32(sdn, g_x64_ncode);
      x_add_ri32(4, 4096);
      x_pop(5);
      x_ret();

      /* Leaf worker: (rdi=ctx, rsi=idx, rdx=bss) */
      x_patch_rel32(bw_lea, g_x64_ncode);
      x_push(5);
      x_mov_rr(5, 4);
      x_push(3);
      x_push(12);
      x_push(15);
      x_sub_ri32(4, 8);
      x_mov_rr(3, 7);
      x_mov_rr(12, 6);
      x_mov_rr(15, 2);
      x_mov_rr(10, 12);
      x_shl_i(10, 3);
      x_add_rr(10, 3);
      x_ld64(7, 10, 0);
      w_call = x_call_ph();
      x_mov_rr(10, 12);
      x_shl_i(10, 3);
      x_add_rr(10, 3);
      x_st64(10, 2048, 0);
      x_add_ri32(4, 8);
      x_pop(15);
      x_pop(12);
      x_pop(3);
      x_pop(5);
      x_ret();
    }
    /* Shrink-Wrapped Tail-Loop Sequential Kernel (cuts recursive calls by 50% +
     * ZERO stack ops on base case!) */
    uint32_t seq_entry = g_x64_ncode;
    if (!use_par)
      f->code_idx = seq_entry;
    else {
      x_patch_rel32(j_seq1, seq_entry);
      x_patch_rel32(j_seq2, seq_entry);
      x_patch_rel32(w_call, seq_entry);
    }
    x_cmp_ri32(7, (int32_t)bk);
    uint32_t j_rec = x_jcc_ph(0xD); /* jge -> recurse (base case is n < bk!) */
    if (base_const)
      x_mov_ri64(0, base_val);
    else
      x_mov_rr(0, 7);
    x_ret();
    x_patch_rel32(j_rec, g_x64_ncode);
    x_push(3);
    x_push(12);
    x_sub_ri32(4, 8);  /* 16-byte aligned! */
    x_mov_rr(3, 7);    /* rbx = n */
    x_mov_ri64(12, 0); /* r12 = acc = 0 */
    uint32_t tloop = g_x64_ncode;
    x_lea(7, 3, -(int32_t)bc1);
    x_call_to(seq_entry);
    x_add_rr(12, 0);
    if (bop == TK_PLUS)
      x_jcc_to(0, g_x64_rt_trap_ovf);
    x_sub_ri32(3, (int32_t)bc2);
    x_cmp_ri32(3, (int32_t)bk);
    x_jcc_to(0xD, tloop); /* jge tloop */
    if (base_const) {
      x_mov_ri64(0, base_val);
      x_add_rr(0, 12);
    } else {
      x_mov_rr(0, 3);
      x_add_rr(0, 12);
    }
    if (bop == TK_PLUS)
      x_jcc_to(0, g_x64_rt_trap_ovf);
    x_add_ri32(4, 8);
    x_pop(12);
    x_pop(3);
    x_ret();
    g_cur_fn_idx = -1;
    return;
  }

  g_nvars = 0;
  g_scope_depth = 0;
  g_frame_used = 0;
  g_nep_patches = 0;
  g_x64_reg_idx = 0;
  g_x64_max_reg = 0;

  x_push(5);
  x_mov_rr(5, 4);
  x_push(3);
  x_push(12);
  x_push(13);
  x_push(14);
  uint32_t sub_imm = g_x64_ncode + 3;
  x_sub_ri32(4, 0); /* patched after body */

  static const int aregs[6] = {7, 6, 2, 1, 8, 9};
  int r = 0;
  for (int i = 0; i < f->nparams; i++) {
    Ty pty = f->ptypes[i];
    bool is2 =
        (pty.kind == TY_SLICE || pty.kind == TY_MSLICE || pty.kind == TY_STR);
    Var *v;
    if (pty.kind == TY_STRUCT) {
      v = x64_alloc_var(f->pnames[i], f->plens[i], mk_ty(TY_STR), true,
                        false); /* forces stack slot */
      v->ty = pty;
      v->reg = -2; /* marks ptr param! */
      x64_store_var(v, aregs[r++], -1);
    } else {
      v = x64_alloc_var(f->pnames[i], f->plens[i], pty, false, false);
      x64_store_var(v, aregs[r], is2 ? aregs[r + 1] : -1);
      r += is2 ? 2 : 1;
    }
  }
  x64_gen_stmt(f->body);
  uint32_t fsz = (g_frame_used == 0) ? 0u : ((g_frame_used + 64u + 15u) & ~15u);
  x_patch32(sub_imm, fsz);
  uint32_t ep = g_x64_ncode;
  for (int k = 0; k < g_nep_patches; k++)
    x_patch_rel32(g_ep_patches[k], ep);
  if (fsz > 0)
    x_add_ri32(4, (int32_t)fsz);
  x_pop(14);
  x_pop(13);
  x_pop(12);
  x_pop(3);
  x_pop(5);
  x_ret();
  g_cur_fn_idx = -1;
}

static bool x64_compile_all(const char *in_file, X64OS os_kind,
                            uint32_t *entry_out) {
  g_src_pool_len = 0;
  g_ntoks = 0;
  g_str_len = 0;
  g_err_msg[0] = '\0';
  g_nmods = 0;
  g_nimps = 0;
  g_nfns = 0;
  g_nnodes = 1;
  g_nstructs = 0;
  g_nenums = 0;
  g_nrodata = 0;
  g_x64_ncode = 0;
  g_x64_nro_relocs = 0;
  g_x64_ncall_relocs = 0;
  g_x64_nfnaddr_relocs = 0;
  g_x64_os = os_kind;
  g_x64_uses_par = false;
  g_x64_in_par_worker = false;

  if (load_module(in_file, in_file) < 0)
    return false;
  if (!validate_imports())
    return false;
  analyze_functions();
  scan_used_runtime();
  x64_emit_runtime_stubs();

  for (int i = 0; i < g_nfns; i++) {
    x64_gen_function(i);
    if (g_err_msg[0])
      return false;
  }

  uint32_t entry = g_x64_ncode;
  x_push(5);
  x_mov_rr(5, 4);
  /* mov r15, bss_va (patched by format emitter!) */
  x_rex(true, 0, 0, 15);
  x8(0xB8 | 7);
  g_x64_bss_mov_off = g_x64_ncode;
  x64(0);
  if (os_kind == X64_OS_MACOS && g_x64_uses_par && !g_single_core) {
    uint32_t pl = x_lea_rip_ph(0);
    x_patch_rel32(pl, g_x64_rt_aot_par_for);
    x_st64(15, 4104, 0);
  }
  if (os_kind == X64_OS_WINDOWS) {
    x_rex(true, 0, 0, 14);
    x8(0xB8 | 6);
    g_x64_win_iat_off = g_x64_ncode;
    x64(0);
  }
  int main_fi = resolve_fn_in_mod(0, "main", 4);
  if (main_fi >= 0) {
    x_call_to(g_fns[main_fi].code_idx);
  } else {
    g_cur_mod = 0;
    g_cur_fn_idx = -1;
    g_nvars = 0;
    g_scope_depth = 0;
    g_frame_used = 0;
    g_nep_patches = 0;
    g_x64_reg_idx = 0;
    g_x64_max_reg = 0;
    uint32_t sub_imm = g_x64_ncode + 3;
    x_sub_ri32(4, 0);
    for (int32_t s = g_mods[0].top_head; s; s = g_nodes[s].next) {
      x64_gen_stmt(s);
      if (g_err_msg[0])
        return false;
    }
    uint32_t ep = g_x64_ncode;
    for (int k = 0; k < g_nep_patches; k++)
      x_patch_rel32(g_ep_patches[k], ep);
    x_patch32(sub_imm, (g_frame_used + 64u + 15u) & ~15u);
  }
  if (g_rt_mask & RT_PRINT_IO)
    x_call_to(g_x64_rt_flush);
  x_emit_exit(0);

  /* Compile any monomorphized generic functions created during top-level /
   * calls */
  for (int i = 0; i < g_nfns; i++) {
    if (!g_fns[i].is_generic && g_fns[i].code_idx == 0 && g_fns[i].body != 0)
      x64_gen_function(i);
  }
  for (uint32_t r = 0; r < g_x64_ncall_relocs; r++)
    x_patch_rel32(g_x64_call_relocs[r].patch_off,
                  g_fns[g_x64_call_relocs[r].fn_idx].code_idx);

  *entry_out = entry;
  return !g_err_msg[0];
}

/* ---------- Format 1: Linux ELF64 Emitter (supports BOTH x86_64 EM=62 and
 * ARM64 EM=183!) ---------- */

static size_t emit_elf64(const char *out_path, uint16_t e_machine,
                         const uint8_t *code, uint32_t code_bytes,
                         uint32_t entry_off, uint64_t *out_code_va,
                         uint64_t *out_ro_va, uint64_t *out_bss_va) {
  uint64_t base_va = 0x400000ULL;
  uint32_t code_foff = 0xB0;
  uint32_t ro_foff = (code_foff + code_bytes + 15u) & ~15u;
  uint32_t file_sz = ro_foff + g_nrodata;
  uint64_t bss_va = base_va + ((file_sz + 0x1FFFFULL) & ~0xFFFFULL);
  if (out_code_va)
    *out_code_va = base_va + code_foff;
  if (out_ro_va)
    *out_ro_va = base_va + ro_foff;
  if (out_bss_va)
    *out_bss_va = bss_va;

  uint8_t *img = (uint8_t *)calloc(1, file_sz);
  if (!img)
    return 0;
  /* ELF64 Header (64 bytes) */
  img[0] = 0x7F;
  img[1] = 'E';
  img[2] = 'L';
  img[3] = 'F';
  img[4] = 2;
  img[5] = 1;
  img[6] = 1;
  uint16_t etype = 2, ehsz = 64, phentsz = 56, phnum = 2;
  uint32_t ever = 1;
  uint64_t entry_va = base_va + code_foff + entry_off, phoff = 64;
  memcpy(img + 16, &etype, 2);
  memcpy(img + 18, &e_machine, 2);
  memcpy(img + 20, &ever, 4);
  memcpy(img + 24, &entry_va, 8);
  memcpy(img + 32, &phoff, 8);
  memcpy(img + 52, &ehsz, 2);
  memcpy(img + 54, &phentsz, 2);
  memcpy(img + 56, &phnum, 2);
  /* PT_LOAD 1: RX code + rodata */
  uint8_t *ph1 = img + 64;
  uint32_t pt_load = 1, pf_rx = 5;
  uint64_t z = 0, fs = file_sz, al = 0x1000;
  memcpy(ph1 + 0, &pt_load, 4);
  memcpy(ph1 + 4, &pf_rx, 4);
  memcpy(ph1 + 8, &z, 8);
  memcpy(ph1 + 16, &base_va, 8);
  memcpy(ph1 + 24, &base_va, 8);
  memcpy(ph1 + 32, &fs, 8);
  memcpy(ph1 + 40, &fs, 8);
  memcpy(ph1 + 48, &al, 8);
  /* PT_LOAD 2: RW 16 KiB zero-fill BSS */
  uint8_t *ph2 = img + 64 + 56;
  uint32_t pf_rw = 6;
  uint64_t bsz = 0x4000;
  memcpy(ph2 + 0, &pt_load, 4);
  memcpy(ph2 + 4, &pf_rw, 4);
  memcpy(ph2 + 8, &z, 8);
  memcpy(ph2 + 16, &bss_va, 8);
  memcpy(ph2 + 24, &bss_va, 8);
  memcpy(ph2 + 32, &z, 8);
  memcpy(ph2 + 40, &bsz, 8);
  memcpy(ph2 + 48, &al, 8);

  memcpy(img + code_foff, code, code_bytes);
  memcpy(img + ro_foff, g_rodata, g_nrodata);

  unlink(out_path);
  int fd = open(out_path, O_WRONLY | O_CREAT | O_TRUNC, 0755);
  if (fd < 0) {
    free(img);
    return 0;
  }
  size_t off = 0;
  while (off < file_sz) {
    ssize_t w = write(fd, img + off, file_sz - off);
    if (w <= 0)
      break;
    off += (size_t)w;
  }
  close(fd);
  free(img);
  return file_sz;
}

static size_t emit_x64_elf64(const char *out_path, uint32_t entry_off) {
  uint64_t base_va = 0x400000ULL, code_va = base_va + 0xB0;
  uint32_t ro_foff = (0xB0 + g_x64_ncode + 15u) & ~15u;
  uint64_t ro_va = base_va + ro_foff;
  uint64_t bss_va = base_va + ((ro_foff + g_nrodata + 0x1FFFFULL) & ~0xFFFFULL);
  x_patch64(g_x64_bss_mov_off, bss_va);
  for (uint32_t r = 0; r < g_x64_nro_relocs; r++)
    x_patch64(g_x64_ro_relocs[r].patch_off, ro_va + g_x64_ro_relocs[r].ro_off);
  for (uint32_t r = 0; r < g_x64_nfnaddr_relocs; r++)
    x_patch64(g_x64_fnaddr_relocs[r].patch_off,
              code_va + g_fns[g_x64_fnaddr_relocs[r].fn_idx].code_idx);
  return emit_elf64(out_path, 62 /* EM_X86_64 */, g_x64_code, g_x64_ncode,
                    entry_off, NULL, NULL, NULL);
}

/* ---------- Format 2: macOS x86_64 Mach-O 64-bit Emitter (runnable on Intel
 * Mac & Rosetta 2!) ---------- */

static size_t emit_x64_macho(const char *out_path, uint32_t entry_off) {
  uint32_t code_off = 0x310, code_bytes = g_x64_ncode;
  uint32_t ro_off = (code_off + code_bytes + 15u) & ~15u;
  uint32_t text_size = (ro_off + g_nrodata + 0xFFFu) & ~0xFFFu;
  uint64_t code_va = 0x100000000ULL + code_off, ro_va = 0x100000000ULL + ro_off,
           bss_va = 0x100000000ULL + text_size;

  x_patch64(g_x64_bss_mov_off, bss_va);
  for (uint32_t r = 0; r < g_x64_nro_relocs; r++)
    x_patch64(g_x64_ro_relocs[r].patch_off, ro_va + g_x64_ro_relocs[r].ro_off);
  for (uint32_t r = 0; r < g_x64_nfnaddr_relocs; r++)
    x_patch64(g_x64_fnaddr_relocs[r].patch_off,
              code_va + g_fns[g_x64_fnaddr_relocs[r].fn_idx].code_idx);

  bool use_aot_gcd = (g_x64_uses_par && !g_single_core);
  uint8_t bind[128];
  uint32_t bind_len = 0;
  if (use_aot_gcd) {
    bind[bind_len++] = 0x11;
    bind[bind_len++] = 0x51;
    bind[bind_len++] = 0x72;
    bind[bind_len++] = 0x90;
    bind[bind_len++] = 0x20; /* ULEB128(4112) */
    bind[bind_len++] = 0x40;
    const char *s1 = "_dispatch_get_global_queue";
    memcpy(bind + bind_len, s1, strlen(s1) + 1);
    bind_len += (uint32_t)strlen(s1) + 1;
    bind[bind_len++] = 0x90;
    bind[bind_len++] = 0x40;
    const char *s2 = "_dispatch_apply_f";
    memcpy(bind + bind_len, s2, strlen(s2) + 1);
    bind_len += (uint32_t)strlen(s2) + 1;
    bind[bind_len++] = 0x90;
    bind[bind_len++] = 0x00;
    while (bind_len & 7u)
      bind[bind_len++] = 0;
  }

  uint32_t data_file_sz = use_aot_gcd ? 0x4000u : 0u;
  uint32_t le_off = text_size + data_file_sz;
  uint32_t sym_off = le_off + bind_len;
  uint32_t sig_off = (sym_off + 4u + 15u) & ~15u;
  size_t sig_len = calc_sig_len(sig_off, "a");
  size_t total = sig_off + sig_len;
  uint8_t *img =
      (total <= sizeof(g_img_buf)) ? g_img_buf : (uint8_t *)calloc(1, total);
  if (!img)
    return 0;
  if (img == g_img_buf) {
    memset(img, 0, code_off);
    memset(img + code_off + code_bytes, 0, ro_off - (code_off + code_bytes));
    memset(img + ro_off + g_nrodata, 0, sig_off - (ro_off + g_nrodata));
  }
  memcpy(img + code_off, g_x64_code, code_bytes);
  memcpy(img + ro_off, g_rodata, g_nrodata);
  if (bind_len)
    memcpy(img + le_off, bind, bind_len);

  uint8_t *p = img + sizeof(struct mach_header_64);
  uint32_t ncmds = 0;
  struct segment_command_64 pz = {0};
  pz.cmd = LC_SEGMENT_64;
  pz.cmdsize = sizeof(pz);
  strcpy(pz.segname, "__PAGEZERO");
  pz.vmsize = 0x100000000ULL;
  memcpy(p, &pz, sizeof(pz));
  p += sizeof(pz);
  ncmds++;
  struct segment_command_64 tx = {0};
  tx.cmd = LC_SEGMENT_64;
  tx.cmdsize = sizeof(tx) + sizeof(struct section_64);
  strcpy(tx.segname, "__TEXT");
  tx.vmaddr = 0x100000000ULL;
  tx.vmsize = text_size;
  tx.filesize = text_size;
  tx.maxprot = 5;
  tx.initprot = 5;
  tx.nsects = 1;
  memcpy(p, &tx, sizeof(tx));
  p += sizeof(tx);
  struct section_64 ts = {0};
  strcpy(ts.sectname, "__text");
  strcpy(ts.segname, "__TEXT");
  ts.addr = code_va;
  ts.size = code_bytes;
  ts.offset = code_off;
  ts.align = 4;
  ts.flags = S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS;
  memcpy(p, &ts, sizeof(ts));
  p += sizeof(ts);
  ncmds++;
  struct segment_command_64 dt = {0};
  dt.cmd = LC_SEGMENT_64;
  dt.cmdsize = sizeof(dt) + sizeof(struct section_64);
  strcpy(dt.segname, "__DATA");
  dt.vmaddr = bss_va;
  dt.vmsize = 0x4000;
  dt.fileoff = use_aot_gcd ? text_size : 0;
  dt.filesize = data_file_sz;
  dt.maxprot = 3;
  dt.initprot = 3;
  dt.nsects = 1;
  memcpy(p, &dt, sizeof(dt));
  p += sizeof(dt);
  struct section_64 bs = {0};
  strcpy(bs.sectname, use_aot_gcd ? "__data" : "__bss");
  strcpy(bs.segname, "__DATA");
  bs.addr = bss_va;
  bs.size = 0x4000;
  bs.offset = use_aot_gcd ? text_size : 0;
  bs.align = 3;
  bs.flags = use_aot_gcd ? 0 : S_ZEROFILL;
  memcpy(p, &bs, sizeof(bs));
  p += sizeof(bs);
  ncmds++;
  struct segment_command_64 le = {0};
  le.cmd = LC_SEGMENT_64;
  le.cmdsize = sizeof(le);
  strcpy(le.segname, "__LINKEDIT");
  le.vmaddr = bss_va + 0x4000;
  le.vmsize = 0x4000;
  le.fileoff = le_off;
  le.filesize = (sig_off - le_off) + sig_len;
  le.maxprot = 1;
  le.initprot = 1;
  memcpy(p, &le, sizeof(le));
  p += sizeof(le);
  ncmds++;
  struct dyld_info_command di = {0};
  di.cmd = LC_DYLD_INFO_ONLY;
  di.cmdsize = sizeof(di);
  di.bind_off = bind_len ? le_off : 0;
  di.bind_size = bind_len;
  memcpy(p, &di, sizeof(di));
  p += sizeof(di);
  ncmds++;
  struct symtab_command st = {0};
  st.cmd = LC_SYMTAB;
  st.cmdsize = sizeof(st);
  st.symoff = sym_off;
  st.stroff = sym_off;
  st.strsize = 4;
  memcpy(p, &st, sizeof(st));
  p += sizeof(st);
  ncmds++;
  struct dysymtab_command dst = {0};
  dst.cmd = LC_DYSYMTAB;
  dst.cmdsize = sizeof(dst);
  memcpy(p, &dst, sizeof(dst));
  p += sizeof(dst);
  ncmds++;
  struct dylinker_command dl = {0};
  dl.cmd = LC_LOAD_DYLINKER;
  dl.cmdsize = 32;
  dl.name.offset = sizeof(dl);
  memcpy(p, &dl, sizeof(dl));
  strcpy((char *)(p + sizeof(dl)), "/usr/lib/dyld");
  p += 32;
  ncmds++;
  struct build_version_command bv = {0};
  bv.cmd = LC_BUILD_VERSION;
  bv.cmdsize = sizeof(bv);
  bv.platform = PLATFORM_MACOS;
  bv.minos = 14 << 16;
  bv.sdk = 14 << 16;
  memcpy(p, &bv, sizeof(bv));
  p += sizeof(bv);
  ncmds++;
  struct entry_point_command ep = {0};
  ep.cmd = LC_MAIN;
  ep.cmdsize = sizeof(ep);
  ep.entryoff = code_off + entry_off;
  memcpy(p, &ep, sizeof(ep));
  p += sizeof(ep);
  ncmds++;
  struct dylib_command lb = {0};
  lb.cmd = LC_LOAD_DYLIB;
  lb.cmdsize = 56;
  lb.dylib.name.offset = sizeof(lb);
  lb.dylib.timestamp = 2;
  lb.dylib.current_version = 1356 << 16;
  lb.dylib.compatibility_version = 1 << 16;
  memcpy(p, &lb, sizeof(lb));
  strcpy((char *)(p + sizeof(lb)), "/usr/lib/libSystem.B.dylib");
  p += 56;
  ncmds++;
  struct linkedit_data_command cs = {0};
  cs.cmd = LC_CODE_SIGNATURE;
  cs.cmdsize = sizeof(cs);
  cs.dataoff = sig_off;
  cs.datasize = (uint32_t)sig_len;
  memcpy(p, &cs, sizeof(cs));
  p += sizeof(cs);
  ncmds++;

  struct mach_header_64 mh = {0};
  mh.magic = MH_MAGIC_64;
  mh.cputype = CPU_TYPE_X86_64;
  mh.cpusubtype = CPU_SUBTYPE_X86_64_ALL;
  mh.filetype = MH_EXECUTE;
  mh.ncmds = ncmds;
  mh.sizeofcmds = (uint32_t)(p - (img + sizeof(mh)));
  mh.flags = MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL; /* non-PIE for fixed VA */
  memcpy(img, &mh, sizeof(mh));
  build_adhoc_sig(img, sig_off, img + sig_off, "a");

  unlink(out_path);
  int fd = open(out_path, O_WRONLY | O_CREAT | O_TRUNC, 0755);
  if (fd < 0) {
    if (img != g_img_buf)
      free(img);
    return 0;
  }
  size_t off = 0;
  while (off < total) {
    ssize_t w = write(fd, img + off, total - off);
    if (w <= 0)
      break;
    off += (size_t)w;
  }
  close(fd);
  if (img != g_img_buf)
    free(img);
  return total;
}

/* ---------- Format 3: Windows x86_64 PE32+ (.exe) with kernel32.dll Import
 * Table ---------- */

static size_t emit_x64_pe32plus(const char *out_path, uint32_t entry_off) {
  uint64_t img_base = 0x140000000ULL;
  uint32_t text_rva = 0x1000, text_raw_off = 0x200;
  uint32_t text_raw_sz = ((g_x64_ncode + g_nrodata + 16u) + 0x1FFu) & ~0x1FFu;
  uint32_t text_vsz = (text_raw_sz + 0xFFFu) & ~0xFFFu;
  uint32_t ro_off_in_text = (g_x64_ncode + 15u) & ~15u;
  uint32_t idata_rva = text_rva + text_vsz,
           idata_raw_off = text_raw_off + text_raw_sz, idata_raw_sz = 0x200;
  uint32_t bss_rva = idata_rva + 0x1000;
  uint32_t img_sz = bss_rva + 0x4000;

  uint64_t code_va = img_base + text_rva,
           ro_va = img_base + text_rva + ro_off_in_text;
  uint64_t iat_va = img_base + idata_rva + 0x40, bss_va = img_base + bss_rva;
  x_patch64(g_x64_bss_mov_off, bss_va);
  x_patch64(g_x64_win_iat_off, iat_va);
  for (uint32_t r = 0; r < g_x64_nro_relocs; r++)
    x_patch64(g_x64_ro_relocs[r].patch_off, ro_va + g_x64_ro_relocs[r].ro_off);
  for (uint32_t r = 0; r < g_x64_nfnaddr_relocs; r++)
    x_patch64(g_x64_fnaddr_relocs[r].patch_off,
              code_va + g_fns[g_x64_fnaddr_relocs[r].fn_idx].code_idx);

  size_t total = idata_raw_off + idata_raw_sz;
  uint8_t *img = (uint8_t *)calloc(1, total);
  if (!img)
    return 0;

  /* DOS Header + PE Signature */
  img[0] = 'M';
  img[1] = 'Z';
  uint32_t pe_off = 0x80;
  memcpy(img + 0x3C, &pe_off, 4);
  uint8_t *pe = img + pe_off;
  pe[0] = 'P';
  pe[1] = 'E';
  pe[2] = 0;
  pe[3] = 0;
  /* COFF Header (20 bytes) */
  uint16_t mach = 0x8664, nsec = 3, opt_sz = 240, chars = 0x0022;
  memcpy(pe + 4, &mach, 2);
  memcpy(pe + 6, &nsec, 2);
  memcpy(pe + 20, &opt_sz, 2);
  memcpy(pe + 22, &chars, 2);
  /* Optional Header PE32+ (240 bytes) */
  uint8_t *oh = pe + 24;
  uint16_t omag = 0x20B, subsys = 3;
  uint32_t ep_rva = text_rva + entry_off, sa = 0x1000, fa = 0x200,
           hdr_sz = 0x200, ndir = 16;
  uint16_t os_maj = 6;
  uint64_t stk_r = 0x100000, stk_c = 0x10000;
  memcpy(oh + 0, &omag, 2);
  memcpy(oh + 16, &ep_rva, 4);
  memcpy(oh + 20, &text_rva, 4);
  memcpy(oh + 24, &img_base, 8);
  memcpy(oh + 32, &sa, 4);
  memcpy(oh + 36, &fa, 4);
  memcpy(oh + 40, &os_maj, 2);
  memcpy(oh + 48, &os_maj, 2);
  memcpy(oh + 56, &img_sz, 4);
  memcpy(oh + 60, &hdr_sz, 4);
  memcpy(oh + 68, &subsys, 2);
  memcpy(oh + 72, &stk_r, 8);
  memcpy(oh + 80, &stk_c, 8);
  memcpy(oh + 88, &stk_r, 8);
  memcpy(oh + 96, &stk_c, 8);
  memcpy(oh + 108, &ndir, 4);
  /* Data Directory[1]: Import Table */
  uint32_t imp_rva = idata_rva, imp_sz = 40;
  memcpy(oh + 112 + 8, &imp_rva, 4);
  memcpy(oh + 112 + 12, &imp_sz, 4);
  /* Data Directory[12]: IAT */
  uint32_t iat_rva = idata_rva + 0x40, iat_sz = 56;
  memcpy(oh + 112 + 96, &iat_rva, 4);
  memcpy(oh + 112 + 100, &iat_sz, 4);

  /* Section Headers (3 * 40 bytes) */
  uint8_t *sh = oh + 240;
  /* .text */
  memcpy(sh, ".text", 5);
  uint32_t ch_rx = 0x60000020;
  memcpy(sh + 8, &text_vsz, 4);
  memcpy(sh + 12, &text_rva, 4);
  memcpy(sh + 16, &text_raw_sz, 4);
  memcpy(sh + 20, &text_raw_off, 4);
  memcpy(sh + 36, &ch_rx, 4);
  /* .idata */
  sh += 40;
  memcpy(sh, ".idata", 6);
  uint32_t ch_id = 0xC0000040, ivsz = 0x1000;
  memcpy(sh + 8, &ivsz, 4);
  memcpy(sh + 12, &idata_rva, 4);
  memcpy(sh + 16, &idata_raw_sz, 4);
  memcpy(sh + 20, &idata_raw_off, 4);
  memcpy(sh + 36, &ch_id, 4);
  /* .bss */
  sh += 40;
  memcpy(sh, ".bss", 4);
  uint32_t ch_bs = 0xC0000080, bvsz = 0x4000;
  memcpy(sh + 8, &bvsz, 4);
  memcpy(sh + 12, &bss_rva, 4);
  memcpy(sh + 36, &ch_bs, 4);

  memcpy(img + text_raw_off, g_x64_code, g_x64_ncode);
  memcpy(img + text_raw_off + ro_off_in_text, g_rodata, g_nrodata);

  /* .idata: Import Descriptor + ILT + IAT + kernel32.dll + 6 function names */
  uint8_t *id = img + idata_raw_off;
  uint32_t ilt_off = 0x80, iat_off = 0x40, name_off = 0xC0, cur_h = 0xE0;
  uint32_t ilt_rva = idata_rva + ilt_off, dll_rva = idata_rva + name_off;
  memcpy(id + 0, &ilt_rva, 4);
  memcpy(id + 12, &dll_rva, 4);
  memcpy(id + 16, &iat_rva, 4);
  strcpy((char *)(id + name_off), "kernel32.dll");
  const char *k32_fns[6] = {"GetStdHandle", "WriteFile",   "ExitProcess",
                            "VirtualAlloc", "VirtualFree", "GetTickCount64"};
  for (int i = 0; i < 6; i++) {
    uint64_t hrva = idata_rva + cur_h;
    memcpy(id + ilt_off + i * 8, &hrva, 8);
    memcpy(id + iat_off + i * 8, &hrva, 8);
    strcpy((char *)(id + cur_h + 2), k32_fns[i]);
    cur_h = (cur_h + 2 + (uint32_t)strlen(k32_fns[i]) + 2u) & ~1u;
  }

  unlink(out_path);
  int fd = open(out_path, O_WRONLY | O_CREAT | O_TRUNC, 0755);
  if (fd < 0) {
    free(img);
    return 0;
  }
  size_t off = 0;
  while (off < total) {
    ssize_t w = write(fd, img + off, total - off);
    if (w <= 0)
      break;
    off += (size_t)w;
  }
  close(fd);
  free(img);
  return total;
}

#endif /* LUMA_X86_64_H */
