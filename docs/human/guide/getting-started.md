# Getting Started with Luma

Welcome to **Luma**, a low-level language with TypeScript-style syntax, memory safety by default, and a compiler written in x86_64 assembly. Luma is a work in progress (v0.2.3); see the README for what is implemented.

## 1. Build the Compiler
On Linux x86_64, only GNU `as` and `ld` are needed (no C compiler, no Rust, no LLVM). On macOS, `make` assembles the pure-ASM compiler directly against `libSystem`:
```bash
make
```
This produces `build/luma`.

## 2. Run Your First Script (Python/Node Style)
Create `hello.lm`:
```ts
const name = "Luma";
const answer = 21 * 2;
print("Hello from ");
println(name);
println(answer);
```
Run it directly:
```bash
./build/luma hello.lm
```
Luma compiles `hello.lm` straight into native machine code and runs it immediately.

## 3. Create a Project (Cargo Style)
```bash
./build/luma new my_app
cd my_app
../build/luma build            # builds build/debug/my_app
../build/luma build --release  # builds build/release/my_app
../build/luma run              # compiles & executes
```

## 4. Loops (`for` & `while`)
Luma supports both **range `for .. of` loops** and **classic TypeScript `for` loops** with `++`, `--`, `+=`, `-=`, `*=`, `/=`, `break`, and `continue`:
```ts
// Safe range loop (0..10 exclusive, 1..=5 inclusive)
for (const i of 0..10) {
    println(i);
}

// Classic TypeScript for loop
for (let i = 0; i < 10; i += 2) {
    println(i);
}
```

## 5. Multi-Core by Default
When it can prove it is safe, Luma automatically runs pure loops (a `for .. of` that only adds into one accumulator) and pure divide-and-conquer recursion on several CPU cores. Results are identical either way. To disable it:
- **CLI**: `luma build --single-core` or `luma script.lm --single-core`
- **In code**: add `@singleCore` at the top of your `.lm` file.

## 6. Numbers and Arrays
```ts
const small: u8 = 200;        // 0..255
println(u8.MAX);              // 255
const wrapped = small +% 100; // 44: wrapping on purpose
const capped = small +| 100;  // 255: saturating

let scores: i64[3] = [70, 85, 92];
scores[0] += 5;
for (const s of scores) { println(s); }
println(scores.len());
```

## 7. Runtime Errors
Luma checks every integer operation and array access. If something goes wrong the program stops with a message and exit code 101:
```
error: integer overflow at main.lm:4:22
error: index out of bounds (index 5, length 3) at main.lm:9:13
```
