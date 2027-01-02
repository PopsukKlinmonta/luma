LUMA ?= ../../build/luma
LUMA_BIN := $(or $(shell command -v "$(LUMA)" 2>/dev/null),$(LUMA))
GTK_LIBS ?= $(shell pkg-config --libs gtk+-3.0 atk)
BUILD ?= build
PREFIX ?= /usr/local
BINDIR = $(DESTDIR)$(PREFIX)/bin
APPLICATIONS = $(DESTDIR)$(PREFIX)/share/applications

.PHONY: all run test live-build install install-live test-install
all: $(BUILD)/chat

$(BUILD)/chat.o: main.lm live/src/search.lm $(LUMA_BIN)
	mkdir -p "$(BUILD)"
	"$(LUMA_BIN)" build --release --obj "$<" -o "$@"

$(BUILD)/chat: $(BUILD)/chat.o
	$(CC) "$<" $(GTK_LIBS) -o "$@"

run: $(BUILD)/chat
	"$<"

test: $(BUILD)/chat
	G_DEBUG=fatal-criticals timeout 15s "$<" --self-test

live-build:
	cd live && "$(abspath $(LUMA_BIN))" build --release

install: $(BUILD)/chat
	install -Dm755 "$<" "$(BINDIR)/luma-chat"
	install -Dm644 desktop/org.luma_lang.ChatDemo.desktop "$(APPLICATIONS)/org.luma_lang.ChatDemo.desktop"

install-live: live-build
	install -Dm755 live/build/release/chat-live "$(BINDIR)/luma-chat-live"
	install -Dm644 desktop/org.luma_lang.Chat.desktop "$(APPLICATIONS)/org.luma_lang.Chat.desktop"

test-install:
	python3 desktop/test_install.py
