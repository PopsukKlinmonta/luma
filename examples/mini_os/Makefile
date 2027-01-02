LUMA ?= ../../build/luma
BUILD ?= build
IMAGE = $(BUILD)/mini.img
TEST_IMAGES = $(addprefix $(BUILD)/test-,EMPTY.img RESERVED.img UD.img GP.img PF.img)

.PHONY: all
all: $(IMAGE)

$(BUILD):
	mkdir -p "$@"

$(BUILD)/mini.o: boot.s | $(BUILD)
	$(AS) --64 -o "$@" "$<"

$(BUILD)/kernel.o: src/main.lm src/pages.lm $(LUMA) | $(BUILD)
	"$(LUMA)" build --target linux-kernel --release "$<" -o "$@"

$(BUILD)/test-%.o: boot.s | $(BUILD)
	$(AS) --64 --defsym TEST_$*=1 -o "$@" "$<"

$(BUILD)/%.img: $(BUILD)/%.o $(BUILD)/kernel.o image.ld
	$(LD) -T image.ld -o "$@" "$<" "$(BUILD)/kernel.o"
	truncate -s 1M "$@"
