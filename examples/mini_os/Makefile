LUMA ?= ../../build/luma
LUMA_BIN := $(or $(shell command -v "$(LUMA)" 2>/dev/null),$(LUMA))
BUILD ?= build
IMAGE = $(BUILD)/mini.img

.PHONY: all
all: $(IMAGE)

$(BUILD):
	mkdir -p "$@"

$(BUILD)/mini.o: boot.s | $(BUILD)
	$(AS) --64 -o "$@" "$<"

$(BUILD)/kernel.o: src/main.lm src/pages.lm $(LUMA_BIN) | $(BUILD)
	"$(LUMA_BIN)" build --target linux-kernel --release "$<" -o "$@"

$(BUILD)/%.img: $(BUILD)/%.o $(BUILD)/kernel.o image.ld
	$(LD) -T image.ld -o "$@" "$<" "$(BUILD)/kernel.o"
	truncate -s 1M "$@"
