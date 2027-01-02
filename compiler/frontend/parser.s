# compiler/frontend/parser.s - Recursive-Descent Luma Parser (Pure x86_64 ASM)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_BSS
.p2align 3
p_in_defer: .quad 0         # nesting depth while parsing a cleanup
p_pos:      .quad 0         # current token index
p_close_tab:  .quad 0       # for each token from p_close_base: the distance of the ')' of a '(', or -1
p_close_base: .quad 0
p_close_end:  .quad 0       # the token count it was made for, 0 = none
p_close_cap:  .quad 0
p_items:    .quad 0, 0      # head and tail of top-level items (directives + functions) of all files
p_stmts:    .quad 0, 0      # head and tail of the main file's top-level script statements
p_mod:      .quad 0         # module being parsed
p_unwind:   .quad 0         # stack pointer of parser_module, to leave a deep parse at once
p_method_sid:   .quad 0     # active struct_id + 1 when parsing struct/impl methods (0 = none)
p_method_flags: .quad 0     # inherited flags (e.g. FLAG_EXPORT) for struct/impl methods
p_extra_head:   .quad 0     # extra top-level NODE_FN list emitted by struct/impl
p_extra_tail:   .quad 0
# Active generic type parameter scope (<T, U, ...>, up to 4)
p_tparam_cnt:   .quad 0
p_tparam_ptrs:  .space 32   # 4 x u64
p_tparam_lens:  .space 16   # 4 x u32
p_tparam_bounds:.space 32   # 4 x u64 trait bitmasks (1 << trait_id)
# Trait definitions (up to 64), method signatures, impl matrix (64 x 256B), generic fn bounds
.global g_trait_count, g_traits, g_trait_meth_cnt, g_trait_meths, g_trait_impls
.global g_gfn_bound_cnt, g_gfn_bounds
g_trait_count:    .quad 0
g_trait_meth_cnt: .quad 0
g_trait_impls_dirty: .quad 0            # 1 once any impl is recorded (skip zeroing fresh BSS!)
g_gfn_bound_cnt:  .quad 0
.global g_gstruct_count, g_call_targs, g_call_targ_cnt
.global g_enum_exported, g_struct_exported
g_gstruct_count:    .quad 0
g_gstruct_inst_cnt: .quad 0
g_call_targ_cnt:    .quad 0
g_enum_exported:    .space ENUM_MAX
g_struct_exported:  .space STRUCT_MAX

g_traits:         .space TRAIT_MAX * 32        # { name_ptr(8), name_len(4), tok(4), mstart(4), mcnt(4), pad(8) }
g_trait_meths:    .space TRAIT_METH_MAX * 64   # { name_ptr(8), name_len(4), nparams(4), ret_ty(4), mut_mask(4), has_self(4), pad(4), ptypes[8](32) }
g_trait_impls:    .space 64 * 256       # byte[trait_id * 256 + type_id] = 1 if implemented
g_gfn_bounds:     .space GFN_BOUND_MAX * 40       # { fn_node_idx(8), bounds[4](32) }
# Generic struct templates + concrete instantiation cache (up to 64)
# GStruct entry (1 << GSTRUCT_SHIFT bytes):
#   0:name_ptr(8), 8:name_len(4), 12:def_tok(4), 16:ntparams(4), 20:fcount(4), 24:flags(4), 28:mod(4)
#   GSTRUCT_OFF_TOKS:field_toks[], GSTRUCT_OFF_TYS:field_tys[]
g_gstructs:         .space GSTRUCT_MAX << GSTRUCT_SHIFT
g_gstruct_insts:    .space 64 * 24      # { gsid(4), targs[4](16), sid(4) }
g_call_targs:       .space CALL_TARG_MAX * 24     # { ntargs(4), targs[4](16), pad(4) }
p_msg_buf:  .space 4200

SEC_TEXT

# Modular subsystems (zero-overhead assembler includes)
.include "compiler/frontend/parser/types.inc"
.include "compiler/frontend/parser/generics_module.inc"
.include "compiler/frontend/parser/decls.inc"
.include "compiler/frontend/parser/stmt.inc"
.include "compiler/frontend/parser/expr.inc"
.include "compiler/frontend/parser/switch_rodata.inc"
