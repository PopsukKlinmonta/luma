# Working with JSON, patterns and lists

These examples use the Luma 0.10.12 development compiler. Save each
example in its own file and run it with `luma`, for example
`luma event.lm`. No package installation is needed.

The examples run on Linux x86-64 and Linux ARM64 under QEMU. They also
cross-compile for Windows and macOS on both architectures. On 32-bit
Linux x86 the compiler reports `E0501` for these examples.

## Read a worker event

Use `std/json` to select the built-in module explicitly. If your
`luma.toml` declares a dependency named `json`, a bare `"json"` import
selects that package. Otherwise it selects the built-in module. The same
rule applies to `regex` and `std/regex`. The [JSON package](https://github.com/luma-lang/library/tree/main/data/json)
has its own API, including `get` and `asString`.

```ts
import * as json from "std/json";

function main() {
    const event = "{\"worker\":\"east\",\"jobs\":[{\"id\":42}]}";
    if (!json.validate(event)) {
        println("invalid event");
        return;
    }
    println(json.getStr(event, "worker") ?? "unknown");
    println(json.getPath(event, "jobs.0.id") ?? "missing");
    println(json.getInt(event, "retries") ?? 0);
}
```

This prints `east`, `42` and `0` on separate lines. The path selects the
first job's ID as text. Typed lookups such as `getInt` return an optional
value. Here `?? 0` treats a missing retry count and one of the wrong type
the same way. Use that default only if both cases mean zero in your app.

The [JSON examples](../../../tests/run/json_full.lm) also cover
`getFloat`, `getBool`, `getRaw`, `arrayGet`, string quoting with
`stringifyStr` and counting matches in newline-delimited JSON.

## Find job IDs in a log line

```ts
import * as regex from "std/regex";

function main() {
    const line = "  job-12 finished, job-37 waiting  ";
    const text = line.trimStart().trimEnd();
    const jobs = regex.findAll("job-\\d+", text);
    println(jobs.join(", "));
    println(regex.replaceAll("job-\\d+", text, "job"));
}
```

The first line is `job-12, job-37`. The second is `job finished, job waiting`.
Pass the pattern first. Write `\\d` in a Luma string to send `\d` to
the pattern matcher. For a single match, `find` returns optional text
and `findIndex` returns an optional byte offset. In `regex.split`, a
zero-width match at the start of the current segment advances past one
UTF-8 codepoint without emitting a leading empty part, and a zero-width
match at the end of the text ends the split without adding a trailing
empty part (for example, `regex.split("x*", "abc")` produces 3 parts
`a`, `b`, `c`, and `regex.split("$", "abc")` produces 1 part `abc`,
whereas a non-empty trailing delimiter such as `regex.split(",", "a,b,")`
still produces a trailing empty part). See the
[pattern examples](../../../tests/run/regex_full.lm) for anchors,
character classes, alternatives and `split`.

Supported syntax: literals, `.`, `^`, `$`, `\b`, `\B`, character classes
`[a-z]`, `[^...]`, predefined classes `\d`/`\D`/`\w`/`\W`/`\s`/`\S`,
groups `(...)` and `(?:...)`, inline flags `(?i)`/`(?m)`/`(?s)`,
alternation `|`, greedy and lazy quantifiers `*`, `+`, `?`, `{n}`,
`{n,}`, `{n,m}`, `*?`, `+?`, `??`, `{n,m}?`. Engine limits: up to 127
compiled NFA states, 64 alternation branches per group, 16 distinct
character classes (identical classes are deduplicated), and `{n,m}`
bounds up to 120. Invalid literal patterns are rejected at compile time.

String positions count bytes. A call to `charAt` can split a multibyte
UTF-8 character. Use it for ASCII fields. Outside the string, `charAt`
returns `""` and `charCodeAt` returns `-1`.

## Summarize request times

```ts
function slow(ms: i64): bool {
    return ms > 100;
}

function main() {
    let times: Vec<i64> = Vec.new();
    times.push(120);
    times.push(20);
    times.push(45);
    times.sort();
    println(times.join(", "));
    println(times.some(slow));
    println(times.sum());
    const longest = times.toReversed().slice(0, 2);
    println(longest.join(", "));
}
```

This prints `20, 45, 120`, `true`, `185` and `120, 45`. The call to
`sort()` changes the original vector. It supports `i64`, `u64` and
`f64`. For `Vec<f64>`, `sort()` canonicalizes NaN values so both `+NaN`
and `-NaN` consistently sort last across all architectures. Like
`sort()`, `reverse()` and `fill(value)` need a mutable
vector. Here `toReversed()` makes a copy so the original stays sorted.
The end of `slice(0, 2)` is exclusive.

An empty vector sums to zero. For `i64` and `u64`, `sum()` checks each
addition in order, even in release builds. With both positive and negative
numbers, sorting first can change whether an intermediate sum overflows.
See [integer overflow checks](../../ai/parts/safety.md).

The [vector and string examples](../../../tests/run/ts_builtins.lm)
show `every`, `findIndex`, `includes`, `concat`, `flatMap`, `padStart`,
`padEnd` and `repeat`.
