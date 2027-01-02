# compiler/sema/modules/state.inc — Sema BSS state & symbol hash tables
SEC_BSS
.p2align 3
s_cur_ret_type:  .quad 0
s_cur_stack_off: .quad 0    # grows downward: -8, -16, ...
s_in_unsafe:     .quad 0    # nesting depth of unsafe blocks/fns
s_loop_depth:    .quad 0    # nesting depth of while/for loops
s_switch_depth:  .quad 0    # nesting depth of switch statements
s_fn_var_total:  .quad 0    # monotonic per-function unique var_id counter
.global g_recv_used
g_recv_used:     .quad 0    # network receive buffers can be reused at the same address
s_cur_fnsym:     .quad 0    # FnSym of the function being checked
s_fn_meta_base:  .quad 0    # this function's first entry in g_var_meta
s_narrow_cnt:    .quad 0    # active null-narrowing stack depth
s_narrow_node:   .quad 0    # the last `a && b` or `a || b` that was checked, and
s_narrow_top:    .quad 0    # the stack depth while its right side was checked
s_narrow_invalid: .quad 0   # reassignments on paths reaching the current statement
s_defer_writes:  .quad 0    # active narrowings assigned in the guarded remainder
s_loop_reads:    .quad 0    # narrowings used by a loop condition or body
s_loop_again:    .quad 0    # invalidations on explicit continue paths
s_try_depth:     .quad 0    # nesting depth of try { ... } blocks
s_try_err_ty:    .quad 0    # inferred error type E for current try block
s_gfn_count:     .quad 0    # generic function templates 
s_gfn_inst_cnt:  .quad 0    # monomorphization cache entries 
s_closure_hint:  .quad 0    # active flag (0 or 1); followed by 32-bit hint fields
s_hint_nparams:  .quad 0
s_hint_ret:      .quad 0
s_hint_ptypes:   .space 16  # 4 x u32 full 32-bit param types
s_hint_sp:       .quad 0    # stack depth for nested hint push/pop (0..15)
s_hint_stk:      .space 16 * 40  # 16 frames x 40B (active,nparams,ret,ptypes[4])
s_cur_env_vid:   .quad 0    # var_id of __env param in current lambda (0 or 1 if sret)
s_fn_thunks_dirty: .quad 0         # high-water mark of written s_fn_thunks entries (0 on fresh BSS)
s_lam_depth:     .quad 0    # active nested lambda sema depth (0..3)
.equ LAM_HDR_SIZE, 152
s_lam_hdr:       .space 4 * LAM_HDR_SIZE   # saved outer scalar sema globals per depth
s_var_saved:     .quad 0    # variables of the outer functions of a closure, kept at the end of g_vars
s_vmeta_saved:   .quad 0    # and their types, at the end of g_var_meta
s_var_ht_n:      .quad 0    # g_vars[0..n) are linked into s_var_ht
s_cap_bound_cnt: .quad 0    # bound-variable stack during capture scan
s_comb_cnt:      .quad 0    # cached combinator helper functions (up to 4096)
s_fn_ht_built:   .quad 0    # number of g_fns entries indexed in s_fn_ht_slots
s_fn_ht_base:    .quad 0    # cached g_fns pointer (invalidates table if reset)
s_fn_ht_mask:    .quad 0    # dynamic power-of-2 mask (1023, 8191, 65535 or 524287)

# Keep large generic and closure tables off the counter pages.
s_gfns:          .space GFN_MAX * 32   # { node(4), ntparams(4), name_ptr(8), name_len(4), def_tok(4), mod(4), pad(4) }
s_gfn_insts:     .space GFN_INST_MAX * 24  # { gfn_idx(4), targs[4](16), fn_idx(4) }
s_fn_thunks:     .space FN_MAX * 4  # cached thunk fn_idx+1 per named fn_idx
s_cap_bound_ptr: .space CAP_BOUND_MAX * 8
s_cap_bound_len: .space CAP_BOUND_MAX * 4
s_fn_ht_slots:   .space FN_MAX * 2 * 4  # O(1) open-addressed (mod, name) -> fn_idx + 1 (0=empty)
s_narrow_id:     .space NARROW_MAX * 4
s_narrow_ty:     .space NARROW_MAX * 4
s_lam_narrow:    .space 4 * NARROW_MAX * 8  # of the outer functions of a closure
s_var_ht:        .space VAR_HT_SLOTS * 4  # newest variable + 1 per name hash; each links to the one before
s_comb_cache:    .space 4096 * 16  # { op(4), param0_ty(4), cb_ty(4), fn_idx(4) }

# Unified ownership, borrow, sync lifetime & async task tracking (#63)
.equ OWN_MAX_VARS,      4096
.equ OWN_SNAP_POOL_CAP, 524288     # 512 KiB bump pool for control-flow state snapshots
own_nvars:       .quad 0
own_cur_fn:      .quad 0
own_vmeta_base:  .quad 0
own_diverged:    .quad 0
own_silent:      .quad 0
own_defer_depth: .quad 0
own_bind_task:   .quad 0           # -1 or task var_id receiving an unfused async call
own_break_ptr:   .quad 0           # active break join snapshot (0 = none)
own_break_hit:   .quad 0
own_cont_ptr:    .quad 0           # active continue join snapshot (0 = none)
own_cont_hit:    .quad 0
own_catch_ptr:   .quad 0           # active try-catch join snapshot (0 = none)
own_catch_hit:   .quad 0
own_defer_ptr:   .quad 0           # active defer exit join snapshot (0 = none)
own_defer_hit:   .quad 0
own_snap_sp:     .quad 0           # byte offset into own_snap_pool
own_sync_mask:   .quad 0           # scratch mask in sema_compute_sync_frees
own_state:       .space OWN_MAX_VARS        # u8[4096]: 0=LIVE,1=MOVED,2=MMOVED,3=FREED,4=MFREED
own_kind:        .space OWN_MAX_VARS        # u8[4096]: 0=NONE,1=CONT,2=SYNC,3=TASK
own_sync_grp:    .space OWN_MAX_VARS * 2    # u16[4096]: root sync var_id + 1 (0 = none)
own_async_task:  .space OWN_MAX_VARS * 2    # u16[4096]: borrowing task var_id + 1 (0=none, 0xFFFE=reported)
own_tok:         .space OWN_MAX_VARS * 4    # u32[4096]: move/free site token
own_async_tok:   .space OWN_MAX_VARS * 4    # u32[4096]: async call token
own_def_tok:     .space OWN_MAX_VARS * 4    # u32[4096]: declaration token per var_id
own_sync_pbit:   .space OWN_MAX_VARS        # u8[4096]: scratch param bitmask for sync-free analysis
g_fn_frees_mask: .space FN_MAX              # u8[FN_MAX]: bitmask of params 0..7 freed by fn_idx
own_snap_pool:   .space OWN_SNAP_POOL_CAP
