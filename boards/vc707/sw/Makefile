# Boot monitor for z86_pc on the VC707: monitor.bin, linked at 0xD0000 (see link.ld).
# The DDR3 initialisation and levelling is LiteX's liblitedram, compiled from legend64's LiteX
# checkout against the headers generated with its LiteDRAM core.
#
#   make OUT=dir BIOS_ENTRY_SEG=0xf000 BIOS_ENTRY_OFF=0xe05b
LEGEND64_DIR ?= $(HOME)/riscv
OUT          ?= build
CC           ?= gcc
BIOS_ENTRY_SEG ?= 0xf000
BIOS_ENTRY_OFF ?= 0xe05b

LD_GEN := $(LEGEND64_DIR)/fpga/litedram/build/software/include
LXSW   := $(LEGEND64_DIR)/third_party/litex/litex/soc/software
GCCINC := $(shell $(CC) -print-file-name=include)

# The PC is shown 64 MiB of the DDR3; the address test (from 16 MiB up) stays inside it.
ARCH   := -m32 -march=i486 -mno-80387 -mno-mmx -mno-sse -fno-pic -fno-pie -fno-stack-protector \
          -fno-asynchronous-unwind-tables -fcf-protection=none -ffreestanding -fno-builtin
CFLAGS := $(ARCH) -Os -Wall -nostdinc -isystem $(GCCINC) -Iddr/shim \
          -DMAIN_RAM_SIZE=0x02000000UL
DDR_CFLAGS := $(CFLAGS) -Wno-unused -include ddr/csr_access.h -I$(LD_GEN) -I$(LXSW)/include -Iddr/cpu -I$(LXSW) \
          -DCONFIG_CPU_NOP='"nop"' -DCSR_BASE=0x40000000L -DMAIN_RAM_BASE_VA=MAIN_RAM_BASE

OBJS := $(OUT)/start.o $(OUT)/monitor.o $(OUT)/sd.o $(OUT)/int13.o $(OUT)/glue.o $(OUT)/sdram.o $(OUT)/accessors.o

all: $(OUT)/monitor.bin $(OUT)/vgacon.bin

$(OUT)/vgacon.bin: vgacon.S
	@mkdir -p $(OUT)
	$(CC) $(ARCH) -c $< -o $(OUT)/vgacon.o
	ld -m elf_i386 -Ttext 0 -e _start --oformat binary -o $@ $(OUT)/vgacon.o

$(OUT)/start.o: start.S
	@mkdir -p $(OUT)
	$(CC) $(ARCH) -DBIOS_ENTRY_SEG=$(BIOS_ENTRY_SEG) -DBIOS_ENTRY_OFF=$(BIOS_ENTRY_OFF) -c $< -o $@
$(OUT)/monitor.o: monitor.c board.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -c $< -o $@
$(OUT)/sd.o: sd.c sd.h board.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -c $< -o $@
$(OUT)/int13.o: int13.c sd.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -c $< -o $@
$(OUT)/glue.o: ddr/glue.c board.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -c $< -o $@
$(OUT)/sdram.o: $(LXSW)/liblitedram/sdram.c $(LD_GEN)/generated/sdram_phy.h ddr/csr_access.h
	@mkdir -p $(OUT)
	$(CC) $(DDR_CFLAGS) -c $< -o $@
$(OUT)/accessors.o: $(LXSW)/liblitedram/accessors.c ddr/csr_access.h
	@mkdir -p $(OUT)
	$(CC) $(DDR_CFLAGS) -c $< -o $@

$(OUT)/monitor.elf: $(OBJS) link.ld
	ld -m elf_i386 -T link.ld --gc-sections -Map $(OUT)/monitor.map -o $@ $(OBJS)
$(OUT)/monitor.bin: $(OUT)/monitor.elf
	objcopy -O binary $< $@
	objdump -d -M i386 $< > $(OUT)/monitor.dis
	@size $<

clean:
	rm -rf $(OUT)
.PHONY: all clean
