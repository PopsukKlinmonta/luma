# Getting Started with Luma

Welcome to **Luma**, a low-level language with TypeScript-inspired syntax, immutable-by-default bindings, and a compiler written in x86_64 assembly. Luma is a work in progress (v0.1.0); see the README for what is implemented.

## 1. Build the Compiler
Only GNU `as` and `ld` are needed (no C compiler, no Rust, no LLVM):
```bash
make
```
This produces `build/luma`, a static Linux `x86_64` executable.

## 2. Run Your First Script (Python/Node Style)
Create `hello.lm`:
```ts
let name = "Luma";
let answer = 21 * 2;
print("Hello from ");
println(name);
println(answer);
```
Run it directly:
```bash
./build/luma hello.lm
```
Luma compiles `hello.lm` straight into native machine code in memory and runs it immediately.

## 3. Create a Project (Cargo Style)
```bash
./build/luma new my_app
cd my_app
../build/luma build            # builds build/debug/my_app
../build/luma build --release  # builds build/release/my_app (same code as debug for now)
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
When it can prove it is safe, Luma automatically runs pure loops (a `for .. of` that only adds into one accumulator) and pure divide-and-conquer recursion on several CPU cores. Results are identical either way. To disable it:
- **CLI**: `luma build --single-core` or `luma script.lm --single-core`
- **In code**: add `@single_core` at the top of your `.lm` file.

## 6. When a Program Crashes
There is no runtime error handling yet. If your program divides by zero or accesses invalid memory, `luma` prints the signal (for example `SIGFPE`) and exits with `128 + signal`.
