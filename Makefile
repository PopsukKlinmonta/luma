# Luma compiler build (GNU as + ld, static, no libc)

AS       := as
LD       := ld
ASFLAGS  := -64 -I .
LDFLAGS  := -nostdlib -static -z noexecstack --gc-sections

BUILD_DIR := build
OBJ_DIR   := $(BUILD_DIR)/obj
GEN_DIR   := $(BUILD_DIR)/gen
TARGET    ?= $(BUILD_DIR)/luma

HOST_OS      := $(shell uname -s)
HOST_ARCH    := $(shell uname -m)
HOST_CURDIR  := $(CURDIR)
DOCKER_ENV   :=
ifneq (,$(filter MINGW% MSYS% CYGWIN%,$(HOST_OS)))
HOST_CURDIR  := $(shell cygpath -w "$(CURDIR)" 2>/dev/null || echo "$(CURDIR)")
DOCKER_ENV   := MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
endif
DOCKER_IMAGE := luma-toolchain:amd64
DOCKER_ELF   := $(BUILD_DIR)/luma.elf
DOCKER_RUN   := $(DOCKER_ENV) docker run --rm --platform linux/amd64 -v "$(HOST_CURDIR):/work" -w /work $(DOCKER_IMAGE)

# VERSION is the single source of truth for the compiler version.
LUMA_VERSION := $(strip $(shell cat VERSION))
LUMA_EDITION := 2026
VER_PARTS    := $(subst ., ,$(LUMA_VERSION))
VER_MAJOR    := $(word 1,$(VER_PARTS))
VER_MINOR    := $(word 2,$(VER_PARTS))
VER_PATCH    := $(word 3,$(VER_PARTS))
LUMA_COMMIT      := $(shell git rev-parse --short=7 HEAD 2>/dev/null)
LUMA_COMMIT_FULL := $(shell git rev-parse HEAD 2>/dev/null)
LUMA_BUILD_DATE  := $(shell date $(if $(SOURCE_DATE_EPOCH),-u -d @$(SOURCE_DATE_EPOCH)) +%F)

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
	compiler/backend/arm/target.s \
	compiler/backend/arm/cortex_m.s \
	compiler/backend/riscv/target.s \
	compiler/backend/riscv/codegen.s \
	compiler/backend/riscv/rv32_codegen.s \
	compiler/backend/xtensa/target.s \
	compiler/backend/formats/pe32plus.s \
	compiler/backend/formats/pe32.s \
	compiler/project/project.s \
	compiler/project/fmt.s

ifeq ($(HOST_OS),Darwin)
HOST_DARWIN := 1
HOST_WIN64  := 0
ASM_SRCS    := $(ASM_COMMON_SRCS) compiler/common/sys_darwin.s
VER_RO_SEC  := .section __TEXT,__const
else ifneq (,$(filter MINGW% MSYS% CYGWIN%,$(HOST_OS)))
HOST_DARWIN := 0
HOST_WIN64  := 1
TARGET      := $(BUILD_DIR)/luma.exe
ASM_SRCS    := $(ASM_COMMON_SRCS) compiler/common/sys_win64.s
VER_RO_SEC  := .section .rdata
else
HOST_DARWIN := 0
HOST_WIN64  := 0
ASM_SRCS    := $(ASM_COMMON_SRCS) compiler/common/sys.s compiler/entry/multicore.s
VER_RO_SEC  := .section .rodata
endif

OBJS := $(patsubst %.s,$(OBJ_DIR)/%.o,$(ASM_SRCS)) $(OBJ_DIR)/gen/version.o

.PHONY: all clean test bench mbr-demo uefi-demo uefi-arm64-demo dist-compilers site site-deploy help docker-image FORCE

ifeq ($(HOST_OS),Darwin)

all: $(TARGET)

$(TARGET): $(OBJS)
	@mkdir -p $(dir $@)
	clang -arch x86_64 -Wl,-dead_strip -o $@ $(OBJS)
	@strip -x $@ 2>/dev/null || true
	@printf "Built %s (%s bytes, luma %s, pure ASM macOS host)\n" "$@" "$$(stat -f%z $@)" "$(LUMA_VERSION)"

$(GEN_DIR)/version.inc: VERSION Makefile
	@mkdir -p $(dir $@)
	@printf '.equ LUMA_VER_MAJOR, %s\n.equ LUMA_VER_MINOR, %s\n.equ LUMA_VER_PATCH, %s\n.equ LUMA_EDITION, %s\n.equ HOST_DARWIN, %s\n' \
		"$(VER_MAJOR)" "$(VER_MINOR)" "$(VER_PATCH)" "$(LUMA_EDITION)" "$(HOST_DARWIN)" > $@

$(GEN_DIR)/version.s: FORCE
	@mkdir -p $(dir $@)
	@printf '%s\n.global g_luma_version_str\ng_luma_version_str: .asciz "%s"\n.global g_luma_edition_str\ng_luma_edition_str: .asciz "%s"\n.global g_luma_commit_str\ng_luma_commit_str: .asciz "%s"\n.global g_luma_commit_full_str\ng_luma_commit_full_str: .asciz "%s"\n.global g_luma_build_date_str\ng_luma_build_date_str: .asciz "%s"\n' \
		"$(VER_RO_SEC)" "$(LUMA_VERSION)" "$(LUMA_EDITION)" "$(LUMA_COMMIT)" "$(LUMA_COMMIT_FULL)" "$(LUMA_BUILD_DATE)" > $@.tmp
	@cmp -s $@.tmp $@ && rm -f $@.tmp || mv -f $@.tmp $@

FORCE:

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	@mkdir -p $(dir $@)
	clang -arch x86_64 -c -I . -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc $(GEN_DIR)/version.inc
	@mkdir -p $(dir $@)
	clang -arch x86_64 -c -I . -o $@ $<

test: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash tests/run_tests.sh

bench: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash bench/run_bench.sh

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

else ifeq ($(HOST_WIN64),1)

all: $(TARGET)

$(TARGET): $(OBJS)
	@mkdir -p $(dir $@)
	gcc -nostdlib -Wl,-e,mainCRTStartup -Wl,--gc-sections -o $@ $(OBJS) -lkernel32
	@printf "Built %s (%s bytes, luma %s, pure ASM Windows x64 host)\n" "$@" "$$(stat -c%s $@)" "$(LUMA_VERSION)"

$(GEN_DIR)/version.inc: VERSION Makefile
	@mkdir -p $(dir $@)
	@printf '.equ LUMA_VER_MAJOR, %s\n.equ LUMA_VER_MINOR, %s\n.equ LUMA_VER_PATCH, %s\n.equ LUMA_EDITION, %s\n.equ HOST_DARWIN, %s\n.equ HOST_WIN64, %s\n' \
		"$(VER_MAJOR)" "$(VER_MINOR)" "$(VER_PATCH)" "$(LUMA_EDITION)" "$(HOST_DARWIN)" "$(HOST_WIN64)" > $@

$(GEN_DIR)/version.s: FORCE
	@mkdir -p $(dir $@)
	@printf '%s\n.global g_luma_version_str\ng_luma_version_str: .asciz "%s"\n.global g_luma_edition_str\ng_luma_edition_str: .asciz "%s"\n.global g_luma_commit_str\ng_luma_commit_str: .asciz "%s"\n.global g_luma_commit_full_str\ng_luma_commit_full_str: .asciz "%s"\n.global g_luma_build_date_str\ng_luma_build_date_str: .asciz "%s"\n' \
		"$(VER_RO_SEC)" "$(LUMA_VERSION)" "$(LUMA_EDITION)" "$(LUMA_COMMIT)" "$(LUMA_COMMIT_FULL)" "$(LUMA_BUILD_DATE)" > $@.tmp
	@cmp -s $@.tmp $@ && rm -f $@.tmp || mv -f $@.tmp $@

FORCE:

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc $(GEN_DIR)/version.inc
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

else ifneq ($(HOST_OS)/$(HOST_ARCH),Linux/x86_64)

all: docker-image
	@$(DOCKER_RUN) make TARGET=$(DOCKER_ELF)
	@mkdir -p $(BUILD_DIR)
	@cp compiler/host/host_luma_wrapper.sh $(TARGET)
	@chmod +x $(TARGET)
	@printf "Created host wrapper %s -> %s (%s/%s via Docker linux/amd64)\n" "$(TARGET)" "$(DOCKER_ELF)" "$(HOST_OS)" "$(HOST_ARCH)"

docker-image:
	@command -v docker >/dev/null 2>&1 || { \
		echo "error: Luma is a Linux x86_64 assembly compiler; Docker is required on $(HOST_OS)/$(HOST_ARCH)." >&2; \
		exit 1; \
	}
	@docker info >/dev/null 2>&1 || { \
		echo "error: Docker daemon is not running. Start Docker Desktop and retry." >&2; \
		exit 1; \
	}
	@docker image inspect $(DOCKER_IMAGE) >/dev/null 2>&1 || \
		docker build --platform linux/amd64 -t $(DOCKER_IMAGE) .

test: docker-image
	@$(DOCKER_RUN) make TARGET=$(DOCKER_ELF) test

bench: docker-image
	@$(DOCKER_RUN) make TARGET=$(DOCKER_ELF) bench

mbr-demo: docker-image
	@$(DOCKER_RUN) make TARGET=$(DOCKER_ELF) mbr-demo

uefi-demo: docker-image
	@$(DOCKER_RUN) make TARGET=$(DOCKER_ELF) uefi-demo

uefi-arm64-demo: docker-image
	@$(DOCKER_RUN) make TARGET=$(DOCKER_ELF) uefi-arm64-demo

else

all: $(TARGET)

$(TARGET): $(OBJS)
	@mkdir -p $(dir $@)
	$(LD) $(LDFLAGS) -o $@ $(OBJS)
	@printf "Built %s (%s bytes, luma %s)\n" "$@" "$$(stat -c%s $@)" "$(LUMA_VERSION)"

$(GEN_DIR)/version.inc: VERSION Makefile
	@mkdir -p $(dir $@)
	@printf '.equ LUMA_VER_MAJOR, %s\n.equ LUMA_VER_MINOR, %s\n.equ LUMA_VER_PATCH, %s\n.equ LUMA_EDITION, %s\n.equ HOST_DARWIN, %s\n' \
		"$(VER_MAJOR)" "$(VER_MINOR)" "$(VER_PATCH)" "$(LUMA_EDITION)" "$(HOST_DARWIN)" > $@

# Regenerated on every build but only rewritten when the version, commit or date changes.
$(GEN_DIR)/version.s: FORCE
	@mkdir -p $(dir $@)
	@printf '%s\n.global g_luma_version_str\ng_luma_version_str: .asciz "%s"\n.global g_luma_edition_str\ng_luma_edition_str: .asciz "%s"\n.global g_luma_commit_str\ng_luma_commit_str: .asciz "%s"\n.global g_luma_commit_full_str\ng_luma_commit_full_str: .asciz "%s"\n.global g_luma_build_date_str\ng_luma_build_date_str: .asciz "%s"\n' \
		"$(VER_RO_SEC)" "$(LUMA_VERSION)" "$(LUMA_EDITION)" "$(LUMA_COMMIT)" "$(LUMA_COMMIT_FULL)" "$(LUMA_BUILD_DATE)" > $@.tmp
	@cmp -s $@.tmp $@ && rm -f $@.tmp || mv -f $@.tmp $@

FORCE:

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc $(GEN_DIR)/version.inc
	@mkdir -p $(dir $@)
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

endif

dist-compilers: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash tools/build_dist_compilers.sh

SITE_HOST ?= miyabidell
SITE_DIR  ?= /var/www/luma

SITE_OUT  := $(BUILD_DIR)/site
AI_DOCS   := docs/ai/README.md docs/ai/skills.md docs/ai/parts/syntax.md docs/ai/parts/modules.md \
             docs/ai/parts/errors.md docs/ai/parts/cli.md docs/ai/parts/safety.md \
             docs/ai/parts/baremetal.md docs/ai/parts/ffi.md

site:
	@rm -rf $(SITE_OUT)
	@mkdir -p $(SITE_OUT)
	cp -r docs/human/website/. $(SITE_OUT)/
	cp -r docs/ai $(SITE_OUT)/ai
	@v=$$(cat $(SITE_OUT)/assets/style.css $(SITE_OUT)/assets/site.js | sha1sum | cut -c1-8); \
	 find $(SITE_OUT) -name '*.html' -exec sed -i \
	   -e "s|/assets/style.css\"|/assets/style.css?v=$$v\"|" \
	   -e "s|/assets/site.js\"|/assets/site.js?v=$$v\"|" {} +
	@{ printf '# Luma $(LUMA_VERSION): complete reference for AI models\n\n'; \
	   for f in $(AI_DOCS); do cat $$f; printf '\n\n'; done; \
	   printf '# Grammar (EBNF)\n\n```ebnf\n'; cat docs/ai/grammar.ebnf; printf '```\n'; } > $(SITE_OUT)/llms-full.txt
	@printf "Site: %s\n" "$(SITE_OUT)"

site-deploy: site
	rsync -a --delete $(SITE_OUT)/ $(SITE_HOST):$(SITE_DIR)/

clean:
	rm -rf $(BUILD_DIR) tests/.tmp

help:
	@echo "Luma build targets:"
	@echo "  make           Build the compiler (build/luma)"
	@echo "  make test      Run the test suite"
	@echo "  make bench     Benchmark compile speed and output binary size"
	@echo "  make mbr-demo  Compile the 512-byte bootable MBR example"
	@echo "  make uefi-demo Compile the PE32+ UEFI x86_64 (.efi) example"
	@echo "  make uefi-arm64-demo Compile the PE32+ UEFI AArch64 (.efi) example"
	@echo "  make dist-compilers  Build all 10 native host compiler binaries in build/dist/"
	@echo "  make site      Assemble the website into build/site/"
	@echo "  make site-deploy  Build the site and upload it to the web server"
	@echo "  make clean     Remove build artifacts"
