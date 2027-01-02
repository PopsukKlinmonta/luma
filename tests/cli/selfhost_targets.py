"""Expected rejections for the self-hosted macOS ARM64 backend.

Each name is a tests/run source. Both build profiles must produce the named
diagnostic or both must build and run with the normal expected output.
"""

MACOS_REJECTIONS = (
    ("E0501", "function types unavailable on this target",
     "float_expressions functional"),
    ("E0501", "aggregate type unavailable on this target",
     "borrowed_containers map_set_str nested_result str_reclaim strings_mut_struct ts_builtins"),
    ("E0501", "generic declarations unavailable on this target",
     "generics"),
    ("E0301", "use of undeclared variable",
     "float_struct json_full mut_struct_fields nested_structs opt_edge_cases"
     " regex_full vec_slice_args"),
    ("E0302", "call to undeclared function",
     "socket_wait"),
    ("E0302", "unknown module function call",
     "net_strings"),
    ("E0302", "unknown struct method",
     "struct_methods"),
    ("E0401", "unknown property or method access",
     "float_select vec_sort_boundaries"),
    ("E0501", "enum declarations",
     "ascii_case enums_switch optionals_result structs tail_aggregates vec_opt_agg"),
    ("E0501", "mutable vector parameter on this target",
     "string_scan vec_append vec_sb"),
    ("E0501", "numeric runtime on this target",
     "math math_full rand_reduction"),
    ("E0501", "printing floats on this target",
     "float_rounding floats"),
    ("E0501", "saturating arithmetic on this target",
     "int_types operator_precedence unsigned_math"),
    ("E0501", "text formatting on this target",
     "recursive_order template_strings"),
    ("E0501", "unsigned 64-bit literals on this target",
     "integer_bases loop_variants mul_call u64_u8_ops unsigned_guard"),
    ("E0501", "unsupported memory intrinsic on this target",
     "addr_of frame_copy frame_operands inline_alias large_fixed_arrays memory_intrinsics"
     " register_pressure string_mutation"),
    ("E0501", "unsupported string conversion on this target",
     "str_range_copy string_lifetime"),
)

MACOS_GROUPS = {
    "check_values": "function values and closures",
    "check_extensions": "memory intrinsics",
    "check_numeric_and_slices": "mutable vector parameters",
    "check_saturation": "saturating arithmetic",
    "check_frame_access": "memory intrinsics",
}


def rejections(target):
    if target != "macos-arm64":
        return {}
    return {name: (code, reason) for code, reason, names in MACOS_REJECTIONS for name in names.split()}


def matches_rejection(line, expected):
    if not expected:
        return False
    code, reason = expected
    return line.startswith(f"error[{code}]: ") and line.endswith(reason)


def skip_group(target, group):
    reason = MACOS_GROUPS.get(group) if target == "macos-arm64" else None
    if reason:
        print(f"SKIP {target} {group} ({reason})")
    return bool(reason)
