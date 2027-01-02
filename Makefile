# Luma compiler build (GNU as + ld, static, no libc)

AS       := as
LD       := ld
ASFLAGS  := -64 -I .
LDFLAGS  := -nostdlib -static -z noexecstack --gc-sections
# The compiler is built without symbols. `make DEBUG=1` keeps them.
ifndef DEBUG
LDFLAGS  += -s
STRIP    := strip
# Nothing links against the compiler, so it exports no symbols.
MACLINK  := -Wl,-dead_strip,-no_exported_symbols,-no_function_starts
else
STRIP    := true
MACLINK  := -Wl,-dead_strip
endif

BUILD_DIR := build
OBJ_DIR   := $(BUILD_DIR)/obj
GEN_DIR   := $(BUILD_DIR)/gen
TARGET    ?= $(BUILD_DIR)/luma

# Everything asked of this computer, in one shell: starting a process for each costs more than
# assembling a file. Words: system, processor, version, edition, commit, full commit, date, cores.
# VERSION is the single source of truth for the compiler version. The default edition for new
# projects changes with compiler releases, never the clock. Cores: 0 when the command line
# already says -j (GNU Make 3.81 does not show -j1 in MAKEFLAGS).
HOST := $(shell sh tools/host_info.sh "$(SOURCE_DATE_EPOCH)" "$(filter -j% --jobs%,$(MAKEFLAGS))" $$PPID)
HOST_OS          := $(word 1,$(HOST))
HOST_ARCH        := $(word 2,$(HOST))
LUMA_VERSION     := $(word 3,$(HOST))
LUMA_EDITION     := $(word 4,$(HOST))
LUMA_COMMIT      := $(filter-out none,$(word 5,$(HOST)))
LUMA_COMMIT_FULL := $(filter-out none,$(word 6,$(HOST)))
LUMA_BUILD_DATE  := $(word 7,$(HOST))
ifneq (0,$(word 8,$(HOST)))
MAKEFLAGS += -j$(word 8,$(HOST))
endif
VER_PARTS    := $(subst ., ,$(LUMA_VERSION))
VER_MAJOR    := $(word 1,$(VER_PARTS))
VER_MINOR    := $(word 2,$(VER_PARTS))
VER_PATCH    := $(word 3,$(VER_PARTS))

ASM_COMMON_SRCS := \
	compiler/entry/main.s \
	compiler/common/arena.s \
	compiler/common/str.s \
	compiler/diag/diagnostics.s \
	compiler/frontend/lexer.s \
	compiler/frontend/parser.s \
	compiler/frontend/modules.s \
	compiler/sema/sema.s \
	compiler/ir/opt.s \
	compiler/backend/targets.s \
	compiler/backend/ext_link.s \
	compiler/backend/entry_guard.s \
	compiler/backend/kernel/codegen.s \
	compiler/backend/kernel/expr.s \
	compiler/backend/x86_64/codegen.s \
	compiler/backend/x86_32/codegen.s \
	compiler/backend/arm64/codegen.s \
	compiler/backend/arm64/win64_helpers.s \
	compiler/backend/arm32/codegen.s \
	compiler/backend/arm32/win_arm32.s \
	compiler/backend/formats/elf64.s \
	compiler/backend/formats/elf64_obj.s \
	compiler/backend/formats/elf32.s \
	compiler/backend/formats/macho64.s \
	compiler/backend/formats/uf2.s \
	compiler/backend/x86_16/mbr.s \
	compiler/backend/formats/flat.s \
	compiler/backend/arm/cortex_m.s \
	compiler/backend/riscv/codegen.s \
	compiler/backend/riscv/rv32_codegen.s \
	compiler/backend/xtensa/target.s \
	compiler/backend/formats/pe32plus.s \
	compiler/backend/formats/pe32.s \
	compiler/project/project.s \
	compiler/project/packages.s \
	compiler/project/fmt.s \
	compiler/project/lsp.s

ifeq ($(HOST_OS),Darwin)
HOST_DARWIN  := 1
HOST_WIN64   := 0
HOST_FREEBSD := 0
NATIVE_ARM64 ?= $(if $(filter arm64,$(HOST_ARCH)),1,0)
ifeq ($(NATIVE_ARM64),1)
ASM_SRCS     := $(ASM_COMMON_SRCS)
else
ASM_SRCS     := $(ASM_COMMON_SRCS) compiler/common/sys_darwin.s
endif
VER_RO_SEC   := .section __TEXT,__const
else ifeq ($(HOST_OS)/$(HOST_ARCH),FreeBSD/amd64)
HOST_DARWIN  := 0
HOST_WIN64   := 0
HOST_FREEBSD := 1
NATIVE_ARM64 := 0
CC           ?= cc
ASM_SRCS     := $(ASM_COMMON_SRCS) compiler/common/sys_freebsd.s
VER_RO_SEC   := .section .rodata
else ifneq (,$(filter MINGW% MSYS% CYGWIN%,$(HOST_OS)))
HOST_DARWIN  := 0
HOST_WIN64   := 1
HOST_FREEBSD := 0
NATIVE_ARM64 := 0
CC           := gcc
TARGET       := $(BUILD_DIR)/luma.exe
ASM_SRCS     := $(ASM_COMMON_SRCS) compiler/common/sys_win64.s
VER_RO_SEC   := .section .rdata
else ifeq ($(HOST_OS)/$(HOST_ARCH),Linux/aarch64)
HOST_DARWIN  := 0
HOST_WIN64   := 0
HOST_FREEBSD := 0
NATIVE_ARM64 := 1
ASM_SRCS     := $(ASM_COMMON_SRCS)
VER_RO_SEC   := .section .rodata
else
HOST_DARWIN  := 0
HOST_WIN64   := 0
HOST_FREEBSD := 0
NATIVE_ARM64 := 0
ASM_SRCS     := $(ASM_COMMON_SRCS) compiler/common/sys.s compiler/entry/multicore.s
VER_RO_SEC   := .section .rodata
endif

ifeq ($(NATIVE_ARM64),1)
A64_OBJ_DIR  := $(OBJ_DIR)/arm64
ifeq ($(HOST_DARWIN),1)
A64_SYS_OBJ  := $(A64_OBJ_DIR)/compiler/common/sys_darwin_arm64.o
else
A64_SYS_OBJ  := $(A64_OBJ_DIR)/compiler/common/sys_linux_arm64.o
endif
OBJS := $(patsubst %.s,$(A64_OBJ_DIR)/%.o,$(ASM_SRCS)) $(A64_SYS_OBJ) $(A64_OBJ_DIR)/gen/version.o
else
OBJS := $(patsubst %.s,$(OBJ_DIR)/%.o,$(ASM_SRCS)) $(OBJ_DIR)/gen/version.o
endif

.DEFAULT_GOAL := all

# One mkdir for all folders, before the first object.
$(OBJS): | folders
folders:
	@mkdir -p $(sort $(GEN_DIR)/ $(dir $(OBJS) $(TARGET)))

.PHONY: folders all clean test examples bench mbr-demo uefi-demo uefi-arm64-demo uefi-selftest uefi-arm64-selftest dist-compilers site site-deploy help FORCE

ifeq ($(HOST_OS),Darwin)

all: $(TARGET)

ifeq ($(NATIVE_ARM64),1)
$(TARGET): $(OBJS)
	clang -arch arm64 $(MACLINK) -o $@ $(OBJS)
	@$(STRIP) $@ 2>/dev/null || true
	@printf "Built %s (%s bytes, luma %s, native macOS ARM64)\n" "$@" "$$(stat -f%z $@)" "$(LUMA_VERSION)"

$(A64_OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	clang -arch arm64 -x assembler -c -I . -o $@ $<

$(A64_SYS_OBJ): compiler/common/sys_darwin_arm64.s compiler/common/sha256_arm64.inc
	clang -arch arm64 -x assembler -c -I . -o $@ $<

$(A64_OBJ_DIR)/%.o: %.s compiler/common/defs.inc compiler/common/texts_defs.inc $(GEN_DIR)/version.inc tools/x64_to_arm64.py
	@python3 tools/x64_to_arm64.py "$<" -o "$@.s" --root . --os darwin
	clang -arch arm64 -x assembler -c -I . -o "$@" "$@.s"
else
$(TARGET): $(OBJS)
	clang -arch x86_64 $(MACLINK) -o $@ $(OBJS)
	@$(STRIP) $@ 2>/dev/null || true
	@printf "Built %s (%s bytes, luma %s, macOS x86_64)\n" "$@" "$$(stat -f%z $@)" "$(LUMA_VERSION)"

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	clang -arch x86_64 -x assembler -c -I . -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc compiler/common/texts_defs.inc $(GEN_DIR)/version.inc tools/darwin-asm.awk
	@awk -f tools/darwin-asm.awk "$<" > "$@.s"
	clang -arch x86_64 -x assembler -c -I . -o "$@" "$@.s"
endif

mbr-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target mbr examples/mbr_boot/src/main.lm -o $(BUILD_DIR)/mbr_boot.bin
	@printf "MBR image: %s (%s bytes)\n" "$(BUILD_DIR)/mbr_boot.bin" "$$(stat -f%z $(BUILD_DIR)/mbr_boot.bin)"

uefi-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi examples/uefi_hello/src/main.lm -o $(BUILD_DIR)/uefi_hello.efi
	@printf "UEFI image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_hello.efi" "$$(stat -f%z $(BUILD_DIR)/uefi_hello.efi)"

uefi-arm64-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi-arm64 examples/uefi_hello/src/main.lm -o $(BUILD_DIR)/uefi_hello_arm64.efi
	@printf "UEFI ARM64 image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_hello_arm64.efi" "$$(stat -f%z $(BUILD_DIR)/uefi_hello_arm64.efi)"

uefi-selftest: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi examples/uefi_selftest/src/main.lm -o $(BUILD_DIR)/uefi_selftest.efi
	@printf "UEFI selftest image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_selftest.efi" "$$(stat -f%z $(BUILD_DIR)/uefi_selftest.efi)"

uefi-arm64-selftest: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi-arm64 examples/uefi_selftest/src/main.lm -o $(BUILD_DIR)/uefi_selftest_arm64.efi
	@printf "UEFI ARM64 selftest image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_selftest_arm64.efi" "$$(stat -f%z $(BUILD_DIR)/uefi_selftest_arm64.efi)"

else ifeq ($(HOST_FREEBSD),1)

all: $(TARGET)

$(TARGET): $(OBJS)
	$(LD) $(LDFLAGS) -o $@ $(OBJS)
	@printf "Built %s (%s bytes, luma %s, native FreeBSD amd64)\n" "$@" "$$(stat -f%z $@)" "$(LUMA_VERSION)"

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	$(CC) -x assembler -c -I . -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc compiler/common/texts_defs.inc $(GEN_DIR)/version.inc tools/darwin-asm.awk
	@awk -f tools/darwin-asm.awk "$<" > "$@.s"
	$(CC) -x assembler -c -I . -o "$@" "$@.s"

else ifeq ($(HOST_WIN64),1)

all: $(TARGET)

$(TARGET): $(OBJS)
	$(CC) -nostdlib -Wl,-e,mainCRTStartup -Wl,--gc-sections -o $@ $(OBJS) -lkernel32
	@printf "Built %s (%s bytes, luma %s, Windows x64)\n" "$@" "$$(stat -c%s $@)" "$(LUMA_VERSION)"

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	$(AS) $(ASFLAGS) -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc compiler/common/texts_defs.inc $(GEN_DIR)/version.inc
	$(AS) $(ASFLAGS) -o $@ $<

else ifeq ($(HOST_OS)/$(HOST_ARCH),Linux/aarch64)

all: $(TARGET)

$(TARGET): $(OBJS)
	$(LD) $(LDFLAGS) -o $@ $(OBJS)
	@printf "Built %s (%s bytes, luma %s, native Linux ARM64)\n" "$@" "$$(stat -c%s $@)" "$(LUMA_VERSION)"

$(A64_OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	$(AS) -I . -o $@ $<

$(A64_SYS_OBJ): compiler/common/sys_linux_arm64.s compiler/common/sha256_arm64.inc
	$(AS) -I . -o $@ $<

$(A64_OBJ_DIR)/%.o: %.s compiler/common/defs.inc compiler/common/texts_defs.inc $(GEN_DIR)/version.inc tools/x64_to_arm64.py
	@python3 tools/x64_to_arm64.py "$<" -o "$@.s" --root . --os linux
	$(AS) -I . -o "$@" "$@.s"

test: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash tests/run_tests.sh

bench: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash bench/run_bench.sh

else ifneq ($(HOST_OS)/$(HOST_ARCH),Linux/x86_64)

all:
	@echo "Host $(HOST_OS)/$(HOST_ARCH): use the native standalone compiler binary for your platform" >&2
	@echo "  build/dist/luma-<os>-<arch> (built with 'make dist-compilers')." >&2
	@echo "Supported native host binaries (12):" >&2
	@echo "  linux-x86_64, linux-arm64, linux-arm32, linux-x86, linux-riscv64, linux-riscv32," >&2
	@echo "  macos-arm64, macos-x86_64, windows-x86_64.exe, windows-x86.exe, windows-arm64.exe, windows-arm32.exe" >&2
	@exit 1

else

# GNU as emits a copy of every .equ from defs.inc in each translation
# unit. Retain function and data symbols, omit duplicate local constants.
ASFLAGS += --strip-local-absolute

all: $(TARGET)

$(TARGET): $(OBJS)
	$(LD) $(LDFLAGS) -o $@ $(OBJS)
	@printf "Built %s (%s bytes, luma %s)\n" "$@" "$$(stat -c%s $@)" "$(LUMA_VERSION)"

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s Makefile
	$(AS) $(ASFLAGS) -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc compiler/common/texts_defs.inc $(GEN_DIR)/version.inc Makefile
	$(AS) $(ASFLAGS) -o $@ $<

test: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash tests/run_tests.sh

bench: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash bench/run_bench.sh

mbr-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target mbr examples/mbr_boot/src/main.lm -o $(BUILD_DIR)/mbr_boot.bin
	@printf "MBR image: %s (%s bytes)\n" "$(BUILD_DIR)/mbr_boot.bin" "$$(stat -c%s $(BUILD_DIR)/mbr_boot.bin)"

uefi-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi examples/uefi_hello/src/main.lm -o $(BUILD_DIR)/uefi_hello.efi
	@printf "UEFI image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_hello.efi" "$$(stat -c%s $(BUILD_DIR)/uefi_hello.efi)"

uefi-arm64-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi-arm64 examples/uefi_hello/src/main.lm -o $(BUILD_DIR)/uefi_hello_arm64.efi
	@printf "UEFI ARM64 image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_hello_arm64.efi" "$$(stat -c%s $(BUILD_DIR)/uefi_hello_arm64.efi)"

uefi-selftest: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi examples/uefi_selftest/src/main.lm -o $(BUILD_DIR)/uefi_selftest.efi
	@printf "UEFI selftest image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_selftest.efi" "$$(stat -c%s $(BUILD_DIR)/uefi_selftest.efi)"

uefi-arm64-selftest: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi-arm64 examples/uefi_selftest/src/main.lm -o $(BUILD_DIR)/uefi_selftest_arm64.efi
	@printf "UEFI ARM64 selftest image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_selftest_arm64.efi" "$$(stat -c%s $(BUILD_DIR)/uefi_selftest_arm64.efi)"

endif

# Rebuild the affected emitters when their assembly includes change.
$(OBJ_DIR)/compiler/common/sys.o $(OBJ_DIR)/compiler/common/sys_darwin.o $(OBJ_DIR)/compiler/common/sys_freebsd.o $(OBJ_DIR)/compiler/common/sys_win64.o: compiler/common/sha256_x64.inc
$(OBJ_DIR)/compiler/common/arena.o $(OBJ_DIR)/arm64/compiler/common/arena.o: compiler/common/texts.lz.inc
$(OBJ_DIR)/compiler/frontend/parser.o: $(wildcard compiler/frontend/parser/*.inc)
$(OBJ_DIR)/compiler/sema/sema.o: $(wildcard compiler/sema/modules/*.inc)
$(OBJ_DIR)/compiler/backend/arm64/codegen.o: $(wildcard compiler/backend/arm64/*.inc) $(wildcard compiler/backend/arm64/modules/*.inc)
$(OBJ_DIR)/compiler/backend/x86_64/codegen.o: $(wildcard compiler/backend/x86_64/*.inc) $(wildcard compiler/backend/x86_64/modules/*.inc)
$(OBJ_DIR)/compiler/backend/riscv/codegen.o: compiler/backend/riscv/encode.inc $(wildcard compiler/backend/riscv/modules/*.inc)
$(OBJ_DIR)/compiler/backend/riscv/rv32_codegen.o: compiler/backend/riscv/encode.inc $(wildcard compiler/backend/riscv/rv32_modules/*.inc)
$(OBJ_DIR)/compiler/backend/x86_32/codegen.o: $(wildcard compiler/backend/x86_32/modules/*.inc)
$(OBJ_DIR)/compiler/backend/arm32/codegen.o: $(wildcard compiler/backend/arm32/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/frontend/parser.o: $(wildcard compiler/frontend/parser/*.inc)
$(OBJ_DIR)/arm64/compiler/sema/sema.o: $(wildcard compiler/sema/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/arm64/codegen.o: $(wildcard compiler/backend/arm64/*.inc) $(wildcard compiler/backend/arm64/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/x86_64/codegen.o: $(wildcard compiler/backend/x86_64/*.inc) $(wildcard compiler/backend/x86_64/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/riscv/codegen.o: compiler/backend/riscv/encode.inc $(wildcard compiler/backend/riscv/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/riscv/rv32_codegen.o: compiler/backend/riscv/encode.inc $(wildcard compiler/backend/riscv/rv32_modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/x86_32/codegen.o: $(wildcard compiler/backend/x86_32/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/arm32/codegen.o: $(wildcard compiler/backend/arm32/modules/*.inc)
$(OBJ_DIR)/compiler/backend/arm32/win_arm32.o $(OBJ_DIR)/arm64/compiler/backend/arm32/win_arm32.o: compiler/backend/arm32/win_short_calls.inc
$(OBJ_DIR)/arm64/compiler/project/packages.o: compiler/project/git.inc compiler/project/selectors.inc

# Share release metadata across all compiler hosts. Only replace changed files.
# Ends the recipe of a generated file: $$new becomes its text, unless it is that already.
SAVE_NEW = old=; if [ -f $@ ]; then old=$$(cat $@); fi; \
	if [ "$$new" != "$$old" ]; then printf '%s\n' "$$new" > $@; fi

$(GEN_DIR)/version.s: FORCE | folders
	@new=$$(printf '%s\n.global g_luma_version_str\ng_luma_version_str: .asciz "%s"\n.global g_luma_edition_str\ng_luma_edition_str: .asciz "%s"\n.global g_luma_commit_str\ng_luma_commit_str: .asciz "%s"\n.global g_luma_commit_full_str\ng_luma_commit_full_str: .asciz "%s"\n.global g_luma_build_date_str\ng_luma_build_date_str: .asciz "%s"\n' \
		"$(VER_RO_SEC)" "$(LUMA_VERSION)" "$(LUMA_EDITION)" "$(LUMA_COMMIT)" "$(LUMA_COMMIT_FULL)" "$(LUMA_BUILD_DATE)"); $(SAVE_NEW)

FORCE:

$(GEN_DIR)/version.inc: FORCE | folders
	@new=$$(printf '.equ LUMA_VER_MAJOR, %s\n.equ LUMA_VER_MINOR, %s\n.equ LUMA_VER_PATCH, %s\n.equ LUMA_EDITION, %s\n.equ HOST_DARWIN, %s\n.equ HOST_WIN64, %s\n.equ HOST_ARM64, %s\n.equ HOST_FREEBSD, %s\n' \
		"$(VER_MAJOR)" "$(VER_MINOR)" "$(VER_PATCH)" "$(LUMA_EDITION)" "$(HOST_DARWIN)" "$(HOST_WIN64)" "$(NATIVE_ARM64)" "$(HOST_FREEBSD)"); $(SAVE_NEW)

# The bootstrap sources are also compiled directly and copied to isolated
# directories for cross-builds. Keep their metadata in one generated module.
SELFHOST_INFO := compiler_selfhost/src/build_info.lm
ifneq ($(wildcard compiler_selfhost/src/main.lm),)
$(TARGET): | $(SELFHOST_INFO)
$(SELFHOST_INFO): FORCE
	@printf '%s\n' '// Generated by Make from VERSION.' \
		'export function compilerVersion(): str { return "$(LUMA_VERSION)"; }' \
		'export function projectEdition(): str { return "$(LUMA_EDITION)"; }' \
		'export function compilerCommit(): str { return "$(LUMA_COMMIT)"; }' \
		'export function compilerCommitFull(): str { return "$(LUMA_COMMIT_FULL)"; }' \
		'export function compilerBuildDate(): str { return "$(LUMA_BUILD_DATE)"; }' > $@.tmp
	@if cmp -s $@.tmp $@; then rm -f $@.tmp; else mv -f $@.tmp $@; fi
endif

PYTHON ?= python3
ifeq ($(HOST_WIN64),1)
PYTHON := python
endif

ifneq (,$(filter 1,$(HOST_WIN64) $(HOST_DARWIN)))
test: examples
	@$(PYTHON) tools/run_regressions.py --luma "$(TARGET)"

bench: $(TARGET)
	@$(PYTHON) bench/desktop.py --luma "$(TARGET)"
endif

examples: $(TARGET)
	@$(PYTHON) tools/run_examples.py --luma "$(TARGET)"

dist-compilers: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash tools/build_dist_compilers.sh

# Website development uses a sibling checkout. Deploy its pinned reference.
WEBSITE_DIR ?= ../luma-website

site site-deploy:
	@test -f "$(WEBSITE_DIR)/Makefile" || { echo "Clone https://github.com/luma-lang/website with --recurse-submodules into $(WEBSITE_DIR)" >&2; exit 1; }
	$(MAKE) -C "$(WEBSITE_DIR)" $@

$(OBJ_DIR)/compiler/common/sys.o: compiler/common/linux_replace_mode.inc
$(OBJ_DIR)/compiler/project/fmt.o $(OBJ_DIR)/arm64/compiler/project/fmt.o: compiler/project/replace_source.inc
$(OBJ_DIR)/compiler/backend/x86_64/codegen.o $(OBJ_DIR)/arm64/compiler/backend/x86_64/codegen.o: compiler/project/replace_source.inc compiler/common/linux_replace_mode.inc
$(OBJ_DIR)/compiler/project/packages.o: compiler/project/git.inc compiler/project/selectors.inc

clean:
	rm -rf $(BUILD_DIR) tests/.tmp
	rm -f $(SELFHOST_INFO)

help:
	@echo "Luma build targets:"
	@echo "  make           Build the compiler (build/luma)"
	@echo "  make test      Run the test suite"
	@echo "  make bench     Benchmark compile speed and output binary size"
	@echo "  make mbr-demo  Compile the 512-byte bootable MBR example"
	@echo "  make uefi-demo Compile the PE32+ UEFI x86_64 (.efi) example"
	@echo "  make uefi-arm64-demo Compile the PE32+ UEFI AArch64 (.efi) example"
	@echo "  make uefi-selftest Compile the full UEFI x86_64 self-test (.efi) example"
	@echo "  make uefi-arm64-selftest Compile the full UEFI AArch64 self-test (.efi) example"
	@echo "  make bootstrap       Rebuild and verify build/luma-selfhost (optional BOOTSTRAP_SEED=path)"
	@echo "  make selfhost-parity Check self-hosted output, runtime traps, diagnostics and libraries"
	@echo "  make dist-compilers  Build all 12 native host compiler binaries in build/dist/"
	@echo "  make site      Build the sibling website checkout"
	@echo "  make site-deploy  Build the site and upload it to the web server"
	@echo "  make clean     Remove build artifacts"

# Rebuild the compiler written in Luma with the last verified generation.
# An explicit seed keeps a clean bootstrap independent of the local assembler.
SELFHOST := $(BUILD_DIR)/luma-selfhost
BOOTSTRAP_SEED ?= $(if $(wildcard $(SELFHOST)),$(SELFHOST),$(TARGET))
.PHONY: bootstrap selfhost-parity
bootstrap: $(SELFHOST_INFO) $(if $(filter $(TARGET),$(BOOTSTRAP_SEED)),$(TARGET))
	@$(PYTHON) tools/bootstrap.py --seed "$(BOOTSTRAP_SEED)" --output "$(SELFHOST)"

# Keep a bootstrap from an existing compiler independent of the assembler.
# A normal build also compares diagnostics and traps with the full compiler.
SELFHOST_REFERENCE = $(if $(wildcard $(TARGET)),--full "$(TARGET)")
selfhost-parity: bootstrap
	@$(PYTHON) tests/cli/selfhost_release.py "$(SELFHOST)" --all
	@$(PYTHON) tests/cli/selfhost_runtime.py "$(SELFHOST)" $(SELFHOST_REFERENCE) $(if $(shell command -v qemu-aarch64),--qemu qemu-aarch64)
	@$(PYTHON) tests/cli/selfhost_diagnostics.py "$(SELFHOST)" $(SELFHOST_REFERENCE)
	@$(PYTHON) -B tests/cli/selfhost_libraries.py "$(SELFHOST)"
	@$(PYTHON) -B tests/sync/request_lifetime.py "$(SELFHOST)" --selfhost
	@$(PYTHON) tests/fs/streams.py "$(SELFHOST)"
	@$(PYTHON) -B tests/cli/selfhost_editor.py "$(SELFHOST)" $(SELFHOST_REFERENCE)
	@if command -v qemu-aarch64 >/dev/null; then $(PYTHON) tests/cli/selfhost_arm64_pairs.py "$(SELFHOST)" --qemu qemu-aarch64; fi
