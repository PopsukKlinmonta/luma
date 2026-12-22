# Luma compiler build (GNU as + ld, static, no libc)

AS       := as
LD       := ld
ASFLAGS  := -64 -I .
LDFLAGS  := -nostdlib -static -z noexecstack --gc-sections

BUILD_DIR := build
OBJ_DIR   := $(BUILD_DIR)/obj
TARGET    := $(BUILD_DIR)/luma

ASM_SRCS := \
	compiler/entry/main.s \
	compiler/entry/multicore.s \
	compiler/common/sys.s \
	compiler/common/arena.s \
	compiler/common/str.s \
	compiler/diag/diagnostics.s \
	compiler/frontend/lexer.s \
	compiler/frontend/parser.s \
	compiler/sema/sema.s \
	compiler/ir/opt.s \
	compiler/backend/targets.s \
	compiler/backend/x86_64/codegen.s \
	compiler/backend/formats/elf64.s \
	compiler/backend/x86_16/mbr.s \
	compiler/backend/formats/flat.s \
	compiler/backend/arm/target.s \
	compiler/backend/riscv/target.s \
	compiler/backend/xtensa/target.s \
	compiler/backend/formats/pe32plus.s \
	compiler/project/project.s

OBJS := $(patsubst %.s,$(OBJ_DIR)/%.o,$(ASM_SRCS))

.PHONY: all clean test bench mbr-demo help

all: $(TARGET)

$(TARGET): $(OBJS)
	@mkdir -p $(dir $@)
	$(LD) $(LDFLAGS) -o $@ $(OBJS)
	@printf "Built %s (%s bytes, pure x86_64 ASM, zero libc)\n" "$@" "$$(stat -c%s $@)"

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

test: $(TARGET)
	@bash tests/run_tests.sh

bench: $(TARGET)
	@bash bench/run_bench.sh

mbr-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target mbr examples/mbr_boot/src/main.lm -o $(BUILD_DIR)/mbr_boot.bin
	@printf "MBR image: %s (%s bytes)\n" "$(BUILD_DIR)/mbr_boot.bin" "$$(stat -c%s $(BUILD_DIR)/mbr_boot.bin)"

clean:
	rm -rf $(BUILD_DIR) tests/.tmp

help:
	@echo "Luma Pure-ASM Build Targets:"
	@echo "  make           Build the pure-ASM Luma compiler (build/luma)"
	@echo "  make test      Run unit, safety, diagnostic, CLI, and MBR tests"
	@echo "  make bench     Benchmark compile speed and output binary size"
	@echo "  make mbr-demo  Compile the 512-byte bootable MBR example"
	@echo "  make clean     Remove build artifacts"
