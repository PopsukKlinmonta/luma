# Getting Started with Luma

Welcome to **Luma** — a low-level, memory-safe-by-default programming language with TypeScript-inspired syntax and a 100% pure-assembly compiler.

## 1. Build the Compiler
Only GNU `as` and `ld` are needed (no C compiler, no Rust, no LLVM):
```bash
make
```
This produces `build/luma`, a standalone static pure-ASM Linux `x86_64` executable.

## 2. Run Your First Script (Python/Node Style)
Create `hello.lm`:
```ts
let name = "Luma";
let answer = 21 * 2;
println("Hello from " );
println(name);
println(answer);
```
Run it directly:
```bash
./build/luma hello.lm
```
Luma compiles `hello.lm` straight into native machine code in memory and runs it immediately.

## 3. Create a Serious Project (Cargo Style)
```bash
./build/luma new my_app
cd my_app
../build/luma build            # builds build/debug/my_app
../build/luma build --release  # builds tiny build/release/my_app
../build/luma run              # compiles & executes
```

## 4. Loops (`for` & `while`)
Luma supports both **safe range `for .. of` loops** (immutable counter by default) and **classic TypeScript `for` loops** with `++`, `--`, `+=`, `-=`, `*=`, `/=`, `break`, and `continue`:
```ts
// Safe range loop (0..10 exclusive, 1..=5 inclusive)
for (let i of 0..10) {
    println(i);
}

// Classic TypeScript for loop
for (let mut i = 0; i < 10; i += 2) {
    println(i);
}
```

## 5. Multi-Core by Default
Luma enables multi-core compilation and target execution automatically. To disable multi-core mode:
- **CLI**: `luma build --single-core` or `luma script.lm --single-core`
- **In code**: add `@single_core` at the top of your `.lm` file.
