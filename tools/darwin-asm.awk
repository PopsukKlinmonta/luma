# LLVM's Intel parser treats a forward label as a memory operand and
# rejects two labels in one instruction. Name each local distance with
# .set, then mark immediate operands explicitly. Keep address offsets
# inside brackets as displacements. GNU as needs no conversion.
{
    line = $0
    while (match(line, /\.L[[:alnum:]_]+[ \t]*-[ \t]*\.L[[:alnum:]_]+/)) {
        prefix = substr(line, 1, RSTART - 1)
        if (prefix ~ /[#"]/ || prefix ~ /^[ \t]*\./) break
        expr = substr(line, RSTART, RLENGTH)
        suffix = substr(line, RSTART + RLENGTH)
        symbol = "Lluma_distance_" ++count
        print ".set " symbol ", " expr
        if (prefix !~ /\[[^]]*$/) symbol = "offset " symbol
        line = prefix symbol suffix
    }
    print line
}
