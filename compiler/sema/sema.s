# compiler/sema/sema.s - Type Checker & Default Memory-Safety Verifier
# Enforces:
#   - Safe & immutable bindings by default (`let x = 1;`)
#   - Explicit `let mut` for mutable bindings
#   - Explicit `unsafe { ... }` gate for `unsafe let`, `unsafe fn`, `mem_read`, `mem_write`
#   - Strict type checking, arity checking, scope resolution
#   - `@single_core` and `@target("...")` directive processing
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.ifndef BUILTIN_NET_LOCAL_PORT
.equ BUILTIN_NET_LOCAL_PORT, 0x100203
.endif

# Sema-only fields in the unused tail of each 64-byte variable slot.
# Immutable aliases point directly to the constructor's slot in g_vars.
.equ SEM_SYNC_FREED, 44   # u32
.equ VAR_OFF_HNEXT, 56     # u32: variable + 1 that had this hash before
.equ VAR_OFF_HASH, 60      # u32: slot in s_var_ht
.equ VAR_HT_SLOTS, 65536
.equ VAR_HT_MIN, 48        # with fewer variables a plain search is faster
.equ SEM_SYNC_OWNER, 48   # pointer, or 0 for an untracked i64
.equ SEM_SYNC_NEXT,  56   # next owner in the list of definite releases

# --- Target capability bitmasks (bit t = 1 << TARGET_t; 23 targets 0..22) ---
# Must precede all sema module includes so `test reg, TMASK_*` encodes an immediate,
# not a forward-reference memory operand.
.if TARGET_ESP32S3_C != 22
.error "Update target capability bitmasks in compiler/sema/sema.s for new TARGET_*"
.endif
.equ TMASK_FULL64_HOSTED, (1<<TARGET_X86_64)|(1<<TARGET_OBJ)|(1<<TARGET_MACOS_X64)|(1<<TARGET_MACOS_ARM64)|(1<<TARGET_LINUX_ARM64)|(1<<TARGET_WINDOWS_X64)|(1<<TARGET_WINDOWS_ARM64)|(1<<TARGET_FREEBSD_X64)|(1<<TARGET_FREEBSD_ARM64)
.equ TMASK_FULL64_ALLOC,  TMASK_FULL64_HOSTED|(1<<TARGET_UEFI)|(1<<TARGET_UEFI_ARM64)
.equ TMASK_NET,           TMASK_FULL64_HOSTED & ~(1<<TARGET_WINDOWS_ARM64)
.equ TMASK_EPOLL,         (1<<TARGET_X86_64)|(1<<TARGET_OBJ)|(1<<TARGET_LINUX_ARM64)|(1<<TARGET_MACOS_ARM64)|(1<<TARGET_FREEBSD_X64)|(1<<TARGET_FREEBSD_ARM64)
.equ TMASK_POSIX64,       (1<<TARGET_X86_64)|(1<<TARGET_OBJ)|(1<<TARGET_MACOS_X64)|(1<<TARGET_MACOS_ARM64)|(1<<TARGET_LINUX_ARM64)|(1<<TARGET_FREEBSD_X64)|(1<<TARGET_FREEBSD_ARM64)
.equ TMASK_BASIC_HOSTED,  TMASK_FULL64_HOSTED|(1<<TARGET_LINUX_X86)|(1<<TARGET_WINDOWS_X86)|(1<<TARGET_LINUX_ARM32)|(1<<TARGET_WINDOWS_ARM32)|(1<<TARGET_RISCV64)|(1<<TARGET_RISCV32)
.equ TMASK_BASIC_ALLOC,   TMASK_BASIC_HOSTED|(1<<TARGET_UEFI)|(1<<TARGET_UEFI_ARM64)
.equ TMASK_RV_AND_64,     TMASK_FULL64_ALLOC|(1<<TARGET_RISCV64)
.equ TMASK_X86_PORT,      (1<<TARGET_X86_64)|(1<<TARGET_MBR)|(1<<TARGET_UEFI)|(1<<TARGET_KERNEL)|(1<<TARGET_OBJ)|(1<<TARGET_MACOS_X64)|(1<<TARGET_WINDOWS_X64)|(1<<TARGET_LINUX_X86)|(1<<TARGET_WINDOWS_X86)|(1<<TARGET_FREEBSD_X64)

# Modular subsystems (zero-overhead assembler includes)
.include "compiler/sema/modules/state.inc"
.include "compiler/sema/modules/imports_env.inc"
.include "compiler/sema/modules/pass_driver.inc"
.include "compiler/sema/modules/stmt.inc"
.include "compiler/sema/modules/types_coerce.inc"
.include "compiler/sema/modules/expr_calls.inc"
.include "compiler/sema/modules/builtins_json_regex_math.inc"
.include "compiler/sema/modules/builtins_net.inc"
.include "compiler/sema/modules/builtins_fs_os.inc"
.include "compiler/sema/modules/builtins_uefi.inc"
.include "compiler/sema/modules/builtins_stdlib_ext.inc"
.include "compiler/sema/modules/generics_closures.inc"
.include "compiler/sema/modules/libc_ext.inc"
.include "compiler/sema/modules/rodata_tables.inc"
.include "compiler/sema/modules/short_calls.inc"
.include "compiler/sema/modules/ownership.inc"
