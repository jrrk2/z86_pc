# z86_pc on the VC707 through the open flow (synthgui: Verilator synthesis mapper ->
# nextpnr-himbaechel -> prjxray -> openFPGALoader). See README.md.
#
#   make sim        the PC with a memory model on the DDR3 port: boot monitor, then the BIOS's POST
#   make project    build copy of the RTL, ROM image and synthgui project in .build/vc707/<RUN>
#   make synth      map                      make pnr     place and route (nextpnr)
#   make bit        bitstream                make program load it over JTAG
#   make gui        open the project in synthgui
#   make vivado     place and route the same netlist with Vivado, for comparison
#   make vivado-rtl the same sources through Vivado from RTL
#
#   RUN=name  CLK_MHZ=25  DEFINES=Z86_PROFILE_LITE  TIMING_PASSES=2  MAX_FANOUT=32
PYTHON ?= python3
RUN ?= lite
CLK_MHZ ?= 25
DEFINES ?= Z86_PROFILE_LITE
TIMING_PASSES ?= -1
MAX_FANOUT ?= 0
# deep memories in x2/x4 block RAM tiles; LUT6 and smaller only (wide LUTs cost area here)
MAPPER_FLAGS ?= --map-only-bram-x2-x4 --map-only-no-wide-lut

PC   := $(abspath ../..)
Z86_DIR ?= $(PC)/z86
CPU  := $(abspath $(Z86_DIR))
LEGEND64_DIR ?= $(CURDIR)/third_party/legend64
# RTL borrowed from other projects: submodules under third_party/, each at the commit this board was
# built and tried with (third_party/README.md); a file no repository holds is in rtl/third_party/
SDHOST_DIR   ?= $(CURDIR)/third_party/lowrisc-fpga/board/vc707/src
ETHMIN_DIR   ?= $(CURDIR)/third_party/synthgui/projects/vc707_ethmin-src
LITEDRAM_CORE ?= $(CURDIR)/rtl/third_party/litedram_core_open.v
export ETHMIN_DIR LITEDRAM_CORE
SYNTHGUI_DIR ?= $(HOME)/synthgui
SYNTHCLI ?= $(SYNTHGUI_DIR)/build/synthcli
SYNTHGUI ?= $(SYNTHGUI_DIR)/build/synthgui
# VERILATOR_ROOT of a mapper build that has mapper-patches/ applied (see README.md)
MAPPER ?= $(PC)/.build/vc707/mapper/tip

OUT  := $(PC)/.build/vc707/$(RUN)
PROJ := $(OUT)/z86_vc707.json
SIM  := $(PC)/.build/vc707/sim

SHELL := /bin/bash
.SHELLFLAGS := -o pipefail -c
.PHONY: rom project synth pnr bit program gui vivado vivado-rtl sim sim-sd sim-build clean

# ---------------------------------------------------------------- ROM window image
$(OUT)/rom_lo.hex: sw/*.c sw/*.S sw/*.h sw/ddr/* sw/link.ld scripts/mkrom.py $(PC)/firmware/boot0.rom $(PC)/firmware/boot1.rom
	@mkdir -p $(OUT)
	read seg off < <($(PYTHON) scripts/mkrom.py --entry $(PC)/firmware/boot0.rom) && \
	$(MAKE) -C sw OUT=$(OUT)/sw LEGEND64_DIR=$(LEGEND64_DIR) BIOS_ENTRY_SEG=$$seg BIOS_ENTRY_OFF=$$off
	$(PYTHON) scripts/mkrom.py --vga $(PC)/firmware/boot1.rom --bios $(PC)/firmware/boot0.rom \
		--monitor $(OUT)/sw/monitor.bin --option $(OUT)/sw/vgacon.bin --out $(OUT)
rom: $(OUT)/rom_lo.hex $(OUT)/bmc.hex
# the board controller's program (the SD card as the IDE disk)
$(OUT)/bmc.hex: bmc/main.c bmc/crt0.S bmc/link.ld bmc/Makefile
	$(MAKE) -C bmc OUT=$(OUT)/bmc
	cp $(OUT)/bmc/bmc.hex $@

# ---------------------------------------------------------------- open flow
project: $(OUT)/rom_lo.hex $(OUT)/bmc.hex
	$(MAKE) -C $(CPU) microcode-rtl PYTHON=$(PYTHON)
	$(PYTHON) scripts/prepare.py --out $(OUT) --z86-dir $(CPU) --sdhost $(SDHOST_DIR)
	$(PYTHON) scripts/gen_project.py --out $(OUT) --legend64 $(LEGEND64_DIR) --ethmin $(ETHMIN_DIR) --litedram-core $(LITEDRAM_CORE) --mapper $(MAPPER) \
		--clk-mhz $(CLK_MHZ) $(foreach d,$(DEFINES),--define $(d)) \
		--timing-passes $(TIMING_PASSES) --max-fanout $(MAX_FANOUT) \
		$(if $(MAPPER_FLAGS),--mapper-flags '$(MAPPER_FLAGS)')

synth: project
	$(SYNTHCLI) --project $(PROJ) --run synth
pnr:
	$(SYNTHCLI) --project $(PROJ) --run pnr
bit:
	$(SYNTHCLI) --project $(PROJ) --run bit
program:
	$(SYNTHCLI) --project $(PROJ) --run program
# The same netlist and pins placed and routed by Vivado (VIVADO_EFFORT: plain, explore, or
# empty for opt/place/phys_opt/route), into $(OUT)/vivado.
VIVADO ?= /opt/Xilinx/Vivado/2021.1/bin/vivado
VIVADO_EFFORT ?=
vivado:
	mkdir -p $(OUT)/vivado
	cd $(OUT)/vivado && $(VIVADO) -mode batch -nojournal -log vivado.log -source $(CURDIR)/scripts/vivado_netlist.tcl \
		-tclargs $(OUT)/work/z86_vc707.edf $(OUT)/z86_vc707_open.xdc $(OUT)/vivado \
		$(shell $(PYTHON) -c 'print(1000.0/$(CLK_MHZ))') $(VIVADO_EFFORT)
# The same sources through Vivado from RTL (synthesis, place and route), into $(OUT)/vivado_rtl.
# VIVADO_STOP=synth stops after synthesis.
VIVADO_STOP ?=
vivado-rtl: $(OUT)/rom_lo.hex $(OUT)/bmc.hex
	$(MAKE) -C $(CPU) microcode-rtl PYTHON=$(PYTHON)
	mkdir -p $(OUT)/vivado_rtl
	$(PYTHON) scripts/prepare.py --out $(OUT)/vivado_rtl --z86-dir $(CPU) --sdhost $(SDHOST_DIR) --vivado
	cp $(OUT)/z86_vc707_open.xdc $(OUT)/vivado_rtl/ 2>/dev/null || cp constraints/z86_vc707_open.xdc $(OUT)/vivado_rtl/
	cd $(OUT)/vivado_rtl && $(VIVADO) -mode batch -nojournal -log vivado.log -source $(CURDIR)/scripts/vivado_rtl.tcl \
		-tclargs $(OUT)/vivado_rtl $(LEGEND64_DIR) "$(DEFINES)" $(shell $(PYTHON) -c 'print(1000.0/$(CLK_MHZ))') $(OUT) $(VIVADO_STOP)
gui: project
	$(SYNTHGUI) --project $(PROJ) &

# ---------------------------------------------------------------- simulation
# Needs a Verilator recent enough for the z86 sources; the mapper's own tree is one.
VERILATOR_SIM_ROOT ?= $(MAPPER)
SDSRC := $(SDHOST_DIR)
# the card in the simulation: legend64's model (its dual-issue branch has it)
SD_MODEL ?= $(CURDIR)/tb/third_party/sd_model.sv
SIM_ARGS ?=
SIM_THREADS ?= 8
SIM_VFLAGS ?=
sim-build:
	$(MAKE) -C $(CPU) microcode-rtl PYTHON=$(PYTHON)
	mkdir -p $(SIM)
	$(PYTHON) $(PC)/tools/sources.py | grep -v -e z86_pc_sim.sv -e sdram_sim.v > $(SIM)/platform.f
	cd $(CPU) && VERILATOR_ROOT=$(VERILATOR_SIM_ROOT) $(VERILATOR_SIM_ROOT)/bin/verilator --binary --timing --no-assert \
		--x-initial fast --x-assign fast -O3 -o tb_z86_vc707_soc --top-module tb_z86_vc707_soc $(SIM_VFLAGS) $(foreach d,$(DEFINES),-D$(d)) -DZ86_L2 \
		'-DZ86_MICROCODE_DIR="$(CPU)/.build/microcode-rtl"' $(if $(filter-out 0,$(SIM_THREADS)),--threads $(SIM_THREADS)) \
		-Wno-fatal -Wno-PINMISSING -Wno-TIMESCALEMOD -Wno-PINCONNECTEMPTY -Wno-USEBEFOREDECL -Wno-BLKANDNBLK \
		-f rtl/files.f -f $(SIM)/platform.f $(PC)/rtl/pc_memory.sv \
		$(LEGEND64_DIR)/fpga/rtl/legend_uart16550.sv $(LEGEND64_DIR)/fpga/rtl/legend_flash.sv \
		+incdir+$(CURDIR)/rtl/third_party $(addprefix $(SDSRC)/,sd_crc_7.v sd_crc_16.v sd_cmd_serial_host.v sd_data_serial_host.sv sd_top.sv sd_periph.sv) \
		$(SD_MODEL) \
		$(PC)/boards/vc707/rtl/z86_vc707_mem.sv $(PC)/boards/vc707/rtl/z86_vc707_io.sv $(PC)/boards/vc707/rtl/z86_vc707_keys.sv \
		$(PC)/boards/vc707/rtl/z86_vc707_ne2000.sv $(LEGEND64_DIR)/fpga/rtl/legend_eth.sv \
		$(PC)/boards/vc707/rtl/z86_vc707_bmc.sv $(PC)/boards/vc707/rtl/third_party/picorv32.v \
		$(PC)/boards/vc707/rtl/z86_vc707_soc.sv $(PC)/boards/vc707/tb/tb_z86_vc707_soc.sv \
		--Mdir $(SIM)/obj -j 0 -CFLAGS "-O3 -march=native" > $(SIM)/build.log 2>&1 || (tail -20 $(SIM)/build.log; exit 1)
sim: $(OUT)/rom_lo.hex $(OUT)/bmc.hex
	@test -x $(SIM)/obj/tb_z86_vc707_soc || $(MAKE) sim-build
	cp $(OUT)/rom_lo.hex $(OUT)/rom_hi.hex $(OUT)/bmc.hex $(SIM)/
	cd $(SIM) && obj/tb_z86_vc707_soc $(SIM_ARGS)
# the same with a card in the slot: its boot sector reads and writes through INT 13h
$(SIM)/sd.img: tb/sdboot.S tb/mksdimg.py
	@mkdir -p $(SIM)
	$(CC) -m32 -c tb/sdboot.S -o $(SIM)/sdboot.o
	ld -m elf_i386 -Ttext 0x7c00 -e _start --oformat binary -o $(SIM)/sdboot.bin $(SIM)/sdboot.o
	$(PYTHON) tb/mksdimg.py $(SIM)/sdboot.bin $@
sim-sd: $(OUT)/rom_lo.hex $(OUT)/bmc.hex $(SIM)/sd.img
	@test -x $(SIM)/obj/tb_z86_vc707_soc || $(MAKE) sim-build
	cp $(OUT)/rom_lo.hex $(OUT)/rom_hi.hex $(OUT)/bmc.hex $(SIM)/
	cd $(SIM) && obj/tb_z86_vc707_soc +sdimg=sd.img $(SIM_ARGS)

clean:
	rm -rf $(OUT) $(SIM)
