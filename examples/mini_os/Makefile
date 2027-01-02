LUMA ?= ../../build/luma
LUMA_BIN := $(or $(shell command -v "$(LUMA)" 2>/dev/null),$(LUMA))
QEMU ?= qemu-system-x86_64
BUILD ?= build
IMAGE = $(BUILD)/mini.img
TEST_IMAGES = $(addprefix $(BUILD)/test-,EMPTY.img RESERVED.img RESERVED_FIRST.img ATTR_BIT3.img DISABLED.img PARTIAL.img UD.img GP.img PF.img)
BOOT = $(QEMU) -snapshot -drive format=raw,if=ide,file="$(IMAGE)" -boot c -no-reboot

.PHONY: all run serial test
all: $(IMAGE)

$(BUILD):
	mkdir -p "$@"

$(BUILD)/mini.o: boot.s | $(BUILD)
	$(AS) --64 -o "$@" "$<"

$(BUILD)/kernel.o: src/main.lm src/pages.lm $(LUMA_BIN) | $(BUILD)
	"$(LUMA_BIN)" build --target linux-kernel --release "$<" -o "$@"

$(BUILD)/test-%.o: boot.s | $(BUILD)
	$(AS) --64 --defsym TEST_$*=1 -o "$@" "$<"

$(BUILD)/%.img: $(BUILD)/%.o $(BUILD)/kernel.o image.ld
	$(LD) -T image.ld -o "$@" "$<" "$(BUILD)/kernel.o"
	truncate -s 1M "$@"

run: $(IMAGE)
	$(BOOT) -serial stdio

serial: $(IMAGE)
	$(BOOT) -display none -serial mon:stdio

test: $(IMAGE) $(TEST_IMAGES)
	timeout 60s python3 boot_test.py "$(QEMU)" $(foreach image,$^,"$(image)")
