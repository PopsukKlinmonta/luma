# compiler/backend/x86_64/codegen.s - Optimizing Register-Allocating x86_64 Backend
# Pure-ASM direct machine-code emitter featuring:
#   - Hardware register allocation (up to 9 regs in leaf fns, 5 callee-saved in non-leaf)
#   - Zero-frame leaf prologues/epilogues (zero rbp/stack overhead)
#   - Direct reg/imm binary ops & in-place updates (eliminates push/pop stack traffic)
#   - Fused compare-and-branch (including 1-cycle `x % 2 == 0` via `test al, 1`)
#   - Strength reduction (`x / 2^k`, `x % 2^k`, `x * 2^k`, `x * 3` via `lea`)
#   - Compile-time Granlund-Montgomery 64-bit signed magic-number div/mod for constants
#   - Direct & Additive Tail-Recursion-to-Loop Elimination (TRE)
#   - Dead-helper elimination for tiny ELF64 binaries
.intel_syntax noprefix
.include "compiler/common/defs.inc"
.include "compiler/backend/x86_64/libc_ext_defs.inc"

# BIN_CHECK opclass: runtime overflow check for the binary node in r12 whose operand type is r15d
# (opclass 0 = add/sub, 1 = mul, 2 = value-range only); skipped when the operand ranges prove it
.macro BIN_CHECK opclass
    mov rdi, r12
    mov esi, \opclass
    mov edx, r15d
    call cg_bin_check
.endm

.equ CG_MAX_VARS,   4096
.equ TRE_ACC_REG,   8       # r15 (canonical reg_id 8)
.equ CG_RANGE_DEPTH_MAX, 128
.equ CG_TRAP_CAP,   65536   # pending out-of-line trap stubs per function
.equ CG_FACT_CAP,   65536   # range-fact undo log entries
.equ CG_JS_CAP,     32768   # assigned-variable frame entries

.equ TCP_AUTO_SLOTS, 4096
.equ TCP_AUTO_PROBES, 48
.equ TCP_AUTO_BACKOFF_NS, 256000
.equ TCP_AUTO_INTERVAL_NS, 64000

SEC_BSS
.p2align 3
cg_loop_bool_ret:    .quad 0, 0     # shared return guards for false and true
cg_loop_depth:       .quad 0
cg_sw_depth:         .quad 0
cg_sw_lstack:        .space 64 * 8
cg_range_head:       .quad 0        # current scalar range frame, or zero
cg_brk_cnt:          .quad 0
cg_bin_depth:        .quad 0        # nested calls of cg_bin_range
cg_cnt_cnt:          .quad 0
cg_brk_offs:         .quad 0
cg_brk_depths:       .quad 0
cg_cnt_offs:         .quad 0
cg_cnt_depths:       .quad 0

# Current function register allocation & frame state
# All variable IDs need a location. CG_MAX_VARS only bounds optimization tables.
cg_var_loc:          .quad 0                 # i32: >=0 reg_id (0..8), <0 [rbp + off]
cg_used_callee_mask: .quad 0        # bits 0..4 => rbx(4), r12(5), r13(6), r14(7), r15(8)
cg_has_frame:        .quad 0        # fixed frame for spills or catch handlers
cg_cur_fn_has_drop:  .quad 0        # 1 if current function has owned local Vec<T>/StringBuilder
cg_dest_node:        .quad 0        # root expression constructing a fresh struct
cg_dest_off:         .quad 0        # negative rbp offset, or 0 for hidden return pointer
cg_str_cache_off:    .quad 0        # negative rbp offset of (pointer, byte length), or zero
cg_vcache_bss_off:   .quad 0        # BSS offset of Linux x86_64 recycled Vec mapping cache, or -1
cg_avx2_bss_off:     .quad 0        # BSS offset of cached runtime CPUID AVX2 flag (0/1/2), or -1
cg_se_bss_off:       .quad 0        # BSS offset of 256B stdlib_ext state + O(1) str-len/path cache, or -1
.global cg_prog_is_mt
cg_prog_is_mt:       .quad 0        # 1 if any parallel loop/accept/slice-dc/export-C exists in program
cg_prog_has_unsafe:  .quad 0        # 1 if any unsafe block exists in program
.global cg_str_may_change
cg_str_may_change:   .quad 0        # same pointer can have a different length
.global cg_str_reset_shared
cg_str_reset_shared: .quad 0        # pointer keys can expire between calls
cg_str_arena_bss_off:.quad 0        # BSS offset of HELPER_STR_ALLOC arena (shared with HELPER_STR_SCOPE)
cg_str_mark_slots:   .quad 0        # max simultaneously active marks in this function
cg_str_mark_off:     .quad 0        # negative rbp offset of 24B arena mark slot, or 0
cg_str_active:       .quad 0        # number of active marks, outermost first
cg_lstr_fn:          .quad 0
cg_lstr_vmeta:       .quad 0
cg_lstr_has_alloc:   .quad 0        # temp flag during cg_loop_str_reclaim_ok walk
cg_lstr_ok:          .quad 0        # temp flag during cg_loop_str_reclaim_ok walk
.global cg_lstr_evac_cnt
cg_lstr_evac_cnt:    .quad 0        # count of outer plain TY_STR vars assigned in loop (0..4)
.global cg_lstr_evac_vars
cg_lstr_evac_vars:   .space 4 * 4   # var_ids of outer plain TY_STR vars to evacuate
cg_lstr_no_evac:     .quad 0        # 1 if loop cannot use evacuation (e.g. closure captures)
cg_lstr_seen_n:      .quad 0
cg_lstr_seen:        .space 64 * 4   # allocation-only call walk, one visit per function
cg_frame_bytes:      .quad 0        # aligned spill bytes for current function
cg_pad_rsp:          .quad 0        # 1 if extra `sub rsp, 8` needed for 16B align
cg_spill_param_base: .quad 0        # positive rbp offset of stack-spilled param 0 ((pushes+1)*8)
cg_cur_tre_kind:     .quad 0        # 0=none, 1=direct, 2=additive
cg_try_frame:        .quad 0        # active host-stack try/catch handler frame pointer
cg_fn_tre_top:       .quad 0        # code offset of TRE loop header
cg_tre_rot_off:      .quad 0        # code offset after a leading `if (c) { return ...; }`, or -1
cg_tre_rot_cond:     .quad 0        # its condition c
cg_tre_rot_then:     .quad 0        # code offset of that if's body
cg_if_then_off:      .quad 0        # code offset of the body of the last if emitted
cg_tre_rot_blk:      .quad 0        # that if's body block, emitted at the first loop-back site
cg_sw_done:          .quad 0        # 1 when the shrink-wrap test of the first if ran before the prologue
cg_tre_acc:          .quad 0        # register of the additive tail-recursion accumulator
cg_inl_ret:          .quad 0        # the tail return whose first self call is inlined, or 0
cg_inl_active:       .quad 0        # 1 while that inlined copy is being emitted
cg_tre_add_ret:      .quad 0        # the only additive tail return, whose + an overflow belongs to
cg_cur_nparams:      .quad 0
cg_trap_loc:         .quad 0        # packed (line << 12 | col) of the expression being emitted
cg_cur_vmeta:        .quad 0        # pointer to the current function's per-variable types
cg_arr_elem:         .quad 0        # element type while emitting an array initializer
cg_cur_fn_idx:       .quad 0
cg_cur_seq_off:      .quad 0        # -1 unless parallel binary-rec fn has separate seq entry
cg_fn_loc:           .quad 0        # packed location of the current function (release traps)

# Out-of-line trap stubs, emitted after the function body. 32-byte entries:
# +0 u32 rel32 field offset, +4 u32 packed trap code, +12 u32 stub offset, +16 u8 prefix len, +17 prefix
cg_trap_tab:         .quad 0
cg_trap_cnt:         .quad 0
cg_mod_trap:         .space MOD_MAX * 4  # per file: code offset of its trap entry + 1, or 1 once a trap needs one
.p2align 3
cg_px_buf:           .space 32
cg_spec_budget:      .quad 0
cg_guard:            .quad 0        # 0, or the jcc byte (0x8x) that skips a trap after the guard test
cg_rdi_busy:         .quad 0        # >0 while rdi holds a live scratch value across cg_emit_expr
cg_guard_len:        .quad 0        # length of that test (cg_guard_buf), at most 8 bytes
cg_guard_buf:        .quad 0
cg_ic_cc:            .quad 0        # condition code of the if being converted, or -1 when it is in sil
cg_ic_inv:           .quad 0        # 1 when the else side is computed first (the sides are swapped)
cg_ic_cost:          .quad 0        # cg_spec_ok cost of the then side

# Known value ranges of i64 variables, scoped by an undo log of (var, old lo, old hi)
cg_fact_lo:          .quad 0
cg_fact_hi:          .quad 0
cg_fact_log:         .quad 0
cg_js_var:           .quad 0
cg_js_lo:            .quad 0
cg_js_hi:            .quad 0
cg_js_top:           .quad 0
cg_fact_n:           .quad 0
# The last instruction that set rax to a register copy or a constant, while nothing follows it
cg_rax_start:        .quad 0
cg_rax_end:          .quad 0        # -1 when nothing is known
cg_rax_kind:         .quad 0        # 0 = copy of hardware register cg_rax_val, 1 = constant,
                                    # 2 = register cg_rax_val plus cg_rax_disp, 3 = frame slot cg_rax_val,
                                    # 4 = address of the constant at cg_rax_val
cg_rax_val:          .quad 0
cg_rax_disp:         .quad 0
cg_rax_copy_end:     .quad 0        # g_code_len right after `mov hw, rax` or a store to the frame, or -1
cg_rax_copy_hw:      .quad 0        # hw reg, or frame offset if negative, that matches rax at cg_rax_copy_end
cg_unused_call:      .quad 0        # node of the call whose result the current statement ignores
cg_rel_le_a:         .quad 0        # var_id a where a <= b holds, or -1
cg_rel_le_b:         .quad 0        # var_id b
cg_tracked_vars:     .quad 0        # min(current function's variable count, CG_MAX_VARS)
cg_range_depth:      .quad 0
cg_has_addr:         .quad 0        # at least one tracked variable has its address taken
cg_body_calls:       .quad 0                # possible clobbering calls in the variable walk
cg_bchk_n:           .quad 0
cg_tail_void_stmt:   .quad 0
cg_tail_void_cnt:    .quad 0        # count of void tail self-call NODE_EXPR_STMTs (0..32)
cg_tail_void_set:    .space 32 * 4  # u32 node_idx list of all void tail self-calls (#622)
cg_tail_direct_ok:   .quad 0        # 1 if function allows backend direct self tail calls (#622)
cg_cur_fn_node:      .quad 0
cg_par_acc_id:   .quad 0
cg_par_snap_off: .quad 0
cg_par_fb_initial:        .quad 0
cg_par_fb_jne:       .quad 0
cg_par_fb_call:      .quad 0
cg_par_fb_skip:      .quad 0
cg_void_sw_done:     .quad 0
cg_void_sw_op:       .quad 0
cg_void_sw_a:        .quad 0
cg_void_sw_b:        .quad 0
cg_sdc_stop_stmt:    .quad 0
cg_list_stmt:        .quad 0        # current statement in a sequential block
cg_list_after:       .quad 0        # immediate successor of an if arm, or -1

# Per-function columns share one zeroed block. A short function touches
# only the first page, while the allocator can still track CG_MAX_VARS.
cg_var_init:         .quad 0  # immutable initializer, or null
cg_read_buf:         .quad 0  # binding -> result ID + 1, then result ID -> negative Vec offset
cg_wrap_buf:         .quad 0  # non-escaping read-wrapper binding -> 1, then negative (Vec+Result) offset
cg_case_buf:         .quad 0  # non-escaping toLower/toUpper binding -> 1, then negative Vec<u8> offset
cg_local_len:        .quad 0  # loop-invariant str binding -> private length cache offset
cg_str_range:        .quad 0  # counter id -> immutable string id + 1
cg_str_stride:       .quad 0  # positive divisor in an exclusive s.len()/w bound
cg_var_weight:       .quad 0
cg_var_order:        .quad 0
cg_var_is_param:     .quad 0
cg_var_call_live:    .quad 0
cg_var_read:         .quad 0
cg_var_addr:         .quad 0
cg_range_level:      .quad 0  # lexical nesting of immutable range counters

cg_range_reg:        .space 256     # register id + 1 per byte-sized nesting depth
# Match CG_COLUMN in cg_prepare_vars. One qword, seven dwords,
# one word and five byte flags per tracked variable.
cg_var_scratch:      .space CG_MAX_VARS * (8 + 7*4 + 2 + 5)
cg_lstr_local:       .space CG_MAX_VARS # shared with the ARM64 string pass
cg_bchk_base:        .space CG_MAX_VARS * 4
cg_bchk_log:         .space 256 * 8

SEC_TEXT

# Modular subsystems (zero-overhead assembler includes)
.include "compiler/backend/x86_64/modules/emit_utils.inc"
.include "compiler/backend/x86_64/modules/opt_range_facts.inc"
.include "compiler/backend/x86_64/modules/opt_simd_loops.inc"
.include "compiler/backend/x86_64/modules/opt_arith_scope.inc"
.include "compiler/backend/x86_64/modules/driver_runtime_emit.inc"
.include "compiler/backend/x86_64/modules/libc_ext.inc"
.include "compiler/backend/x86_64/modules/fn_epilogue.inc"
.include "compiler/backend/x86_64/modules/stmt.inc"
.include "compiler/backend/x86_64/modules/expr.inc"
.include "compiler/backend/x86_64/modules/builtins_net.inc"
.include "compiler/backend/x86_64/modules/builtins_fs_os_netio.inc"
.include "compiler/backend/x86_64/modules/builtins_uefi.inc"
.include "compiler/backend/x86_64/modules/builtins_fs_math_json_os.inc"
.include "compiler/backend/x86_64/modules/builtins_net_epoll_sync.inc"
.include "compiler/backend/x86_64/modules/builtins_stdlib_ext.inc"
.include "compiler/backend/x86_64/modules/rt_core_uefi_win.inc"
.include "compiler/backend/x86_64/modules/rt_fs_os.inc"
.include "compiler/backend/x86_64/modules/rt_freebsd.inc"
.include "compiler/backend/x86_64/modules/rt_str_net_epoll.inc"
.include "compiler/backend/x86_64/modules/rt_sync_math.inc"
.include "compiler/backend/x86_64/modules/rt_str_collections.inc"
.include "compiler/backend/x86_64/modules/rt_win_net_par_rodata.inc"
.include "compiler/backend/x86_64/modules/short_calls.inc"
