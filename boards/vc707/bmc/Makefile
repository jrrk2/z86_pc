# The board controller's program (bmc.hex: 4096 words for z86_vc707_bmc's block RAM), RV32IM,
# built with legend64's RISC-V toolchain.
#   make OUT=dir
LEGEND64_DIR ?= $(HOME)/riscv
OUT ?= build
P   ?= $(LEGEND64_DIR)/tools/root/usr/bin/riscv64-unknown-elf-
CFLAGS := -march=rv32im -mabi=ilp32 -Os -Wall -ffreestanding -fno-builtin -nostdlib -ffunction-sections -fdata-sections

all: $(OUT)/bmc.hex
$(OUT)/bmc.elf: crt0.S main.c link.ld
	@mkdir -p $(OUT)
	$(P)gcc $(CFLAGS) -T link.ld -Wl,--gc-sections -Wl,--no-warn-rwx-segments -o $@ crt0.S main.c
	$(P)objdump -d $@ > $(OUT)/bmc.dis
$(OUT)/bmc.hex: $(OUT)/bmc.elf
	$(P)objcopy -O binary $< $(OUT)/bmc.bin
	python3 -c "import sys,struct; b=open('$(OUT)/bmc.bin','rb').read(); b+=bytes(-len(b)%4); w=struct.unpack('<%dI'%(len(b)//4),b); assert len(w)<=4096; open('$@','w').write(''.join('%08x\n'%x for x in w)+'00000000\n'*(4096-len(w))); print('bmc: %d bytes of 16384'%len(b))"
clean:
	rm -rf $(OUT)
.PHONY: all clean
