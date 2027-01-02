# compiler/backend/arm64/codegen.s - Pure x86_64 ASM -> Native ARM64 (AArch64) Code Generator
# Emits direct ARM64 machine code for:
#   - TARGET_LINUX_ARM64 (Linux AArch64 static ELF64, svc #0, x8 = syscall)
#   - TARGET_MACOS_ARM64 (macOS Apple Silicon Mach-O 64-bit, svc #0x80, x16 = syscall)
#   - TARGET_UEFI_ARM64  (UEFI AArch64 PE32+ .efi, AAPCS64, ConOut->OutputString)
# Enforces all Luma runtime safety checks (overflow, div0, shift range, array/slice bounds)
# with identical output and exit-101 error formatting as the x86_64 backend.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

# Every variable ID needs a frame location, including hidden slice lengths.
# FN_OFF_NVARS is u16 (max 65535 locals per fn), so 65536 covers the full range!
# Only the first 256 participate in the quadratic register allocation pass.
.equ A64_MAX_VARS,          65536
.equ A64_ADR_NODES,         8192    # a program with fewer syntax nodes stays below 1 MiB of code
.equ A64_REG_VARS,          256
.equ A64_MAX_JUMPS,         JUMPS_MAX
.equ A64_MAX_TRAPS,         65536

SEC_BSS
.p2align 3
a64_icsel_heavy:    .quad 0                     # an arm of the checked `if` divides
a64_far_branch:     .quad 0                     # a branch or address did not reach its target
a64_max_patch_target: .quad 0                   # highest code offset targeted by a64_patch_b19/b26
a64_var_off:        .quad 0                     # i32 positive byte offset below x29
a64_str_cache_off:  .quad 0                     # offset below x29, or zero
a64_frame_sz:       .quad 0
a64_cur_fn_has_drop:.quad 0
a64_cur_vmeta:      .quad 0
a64_cur_fn_idx:     .quad 0
a64_guard_fn:       .quad 0                 # function with a test before its prologue, or -1
a64_guard_body:     .quad 0                 # where its prologue starts
a64_trap_loc:       .quad 0
a64_arr_elem:       .quad 0
a64_loop_depth:     .quad 0
a64_rand_hoisted:   .quad 0
a64_str_active:     .quad 0         # number of 32-byte string marks on the guest stack
a64_evac_stack:     .space 16 * 20  # per active scope: { cnt(4), vars[4](16) } = 20B (0 = plain rewind)
a64_brk_cnt:        .quad 0
a64_cnt_cnt:        .quad 0
a64_brk_offs:       .quad 0
a64_brk_depths:     .quad 0
a64_cnt_offs:       .quad 0
a64_cnt_depths:     .quad 0
a64_try_frame:      .quad 0
a64_x67_depth:      .quad 0         # 0=none, 1=x6 live, 2=x6+x7 live (zero-spill expr stack)
a64_mod_trap:       .space MOD_MAX * 4          # code_off + 1 of module trap trampoline
.p2align 3
# Safe string-index loop: while inside `for (i of 0..s.len())`, s[i] needs no bounds check
# Encoded as var_id + 1 (0 = no active fast path) so the BSS starts zero-initialized.
a64_safe_str_var:   .quad 0                     # var id + 1 of the string whose length bounds the loop
a64_safe_idx_var:   .quad 0                     # loop variable id + 1 matching that length
# Per-function cold trap stubs: { branch_off(4), code(4), fn_idx(4), stub_off(4) } = 16B
a64_trap_cnt:       .quad 0
a64_trap_tab:       .quad 0
a64_time_cold_cnt:  .quad 0
a64_time_cold_tab:  .quad 0                     # { bne_off(4), resume_off(4) }
a64_fn_reach:       .quad 0                     # 1 byte per function: reachable from main/@test
a64_dce_stack:      .quad 0                     # worklist for transitive DCE

.include "compiler/backend/arm64/opt_emit.inc"
.include "compiler/backend/arm64/turbo_opt.inc"
.include "compiler/backend/arm64/loop_opt.inc"


# Modular subsystems (zero-overhead assembler includes)
.include "compiler/backend/arm64/modules/emit_utils.inc"
.include "compiler/backend/arm64/modules/driver_fn.inc"
.include "compiler/backend/arm64/modules/stmt.inc"
.include "compiler/backend/arm64/modules/expr.inc"
.include "compiler/backend/arm64/modules/builtins_net.inc"
.include "compiler/backend/arm64/modules/builtins_fs_os_netio.inc"
.include "compiler/backend/arm64/modules/builtins_uefi.inc"
.include "compiler/backend/arm64/modules/builtins_fs_math_json_os.inc"
.include "compiler/backend/arm64/modules/builtins_net_epoll_sync.inc"
.include "compiler/backend/arm64/modules/builtins_stdlib_ext.inc"
.include "compiler/backend/arm64/modules/rt_core_uefi.inc"
.include "compiler/backend/arm64/modules/rt_net_tcp_udp.inc"
.include "compiler/backend/arm64/modules/rt_str_arena.inc"
.include "compiler/backend/arm64/modules/rt_fs_os_collections.inc"
.include "compiler/backend/arm64/modules/rt_net_epoll_simd.inc"
.include "compiler/backend/arm64/modules/rt_sync_math_rodata.inc"
.include "compiler/backend/arm64/modules/rt_str_build.inc"
.include "compiler/backend/arm64/modules/short_calls.inc"
