COMMON := ../preboot/common
VIDEO_VARIANT := auto
include $(COMMON)/make/common.mk
export PATH := $(RETRO68)/bin:$(PATH)

all: build/CacheBoot.dsk app

.PHONY: all app
app:
	cmake -S . -B build/app -DCMAKE_TOOLCHAIN_FILE=$(RETRO68)/m68k-apple-macos/cmake/retro68.toolchain.cmake
	cmake --build build/app
	cp build/app/CacheTest.dsk build/CacheTest.dsk

build:
	mkdir -p $@

build/CacheBoot.dsk: supervisor.c checks.h $(DISPLAY_SRC) $(BOOT_STUB_SRC) pack.py Makefile | build
	$(AS) $(ASFLAGS) -o build/boot.o $(BOOT_STUB_SRC)
	$(LD) $(LDFLAGS) -T $(BOOT_STUB_LD) -o build/boot.elf build/boot.o
	$(OBJCOPY) -O binary build/boot.elf build/boot
	$(CC) $(CFLAGS) -c supervisor.c -o build/test.o
	$(CC) $(CFLAGS) -c $(DISPLAY_SRC) -o build/display.o
	$(LD) $(LDFLAGS) -T $(PAYLOAD_LD) -o build/test.elf build/test.o build/display.o
	$(OBJCOPY) -O binary build/test.elf build/test
	cd build && python3 ../pack.py
