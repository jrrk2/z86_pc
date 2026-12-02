# z86 PC on the Xilinx VC707

`z86_vc707` is the z86 PC on the VC707 (`xc7vx485tffg1761-2`). It was begun as a place-and-route
benchmark for the open flow of [synthgui](https://github.com/jrrk2/synthgui) (the Verilator
synthesis mapper, nextpnr-himbaechel, prjxray), a large out-of-order CPU beside the Vortex and
legend64 netlists, and is put together so that it also runs on the board: built with Vivado from
the same RTL it boots FreeDOS from an SD card, with the picture on HDMI.

The VC707 has no processor beside the FPGA, so nothing here uses `linux/` or `z86-run`. The board
side is [legend64](https://github.com/jrrk2)'s: its LiteDRAM DDR3 core and line adapter, its 16550
UART and its BPI flash bus, with the same pins, and the SD host legend64 has on this board
(lowRISC's, from the `lowrisc-chip` checkout). `z86_vc707.sv` is `legend64_vc707.sv` with the PC
in the place of the RISC-V SoC.

| | |
| --- | --- |
| CPU | `Z86_PROFILE_LITE` by default (`RUN=full DEFINES=` for `Z86_PROFILE_FULL`); the L2's data array is block RAM, there being no UltraRAM |
| Memory | 1 GiB DDR3 SODIMM through LiteDRAM (DDR3-800); the PC is shown 64 MiB |
| ROM window | 256 KiB of block RAM at `0xC0000`: VGA BIOS, an option ROM, the boot monitor, system BIOS |
| Video | the VGA on the HDMI connector (ADV7511), the system clock as pixel clock: 640 pixel modes at 59.5 Hz, the 720 pixel text modes at 62 Hz |
| Console | what the BIOS and DOS print through INT 10h is copied to COM1; what is typed at the USB UART arrives as PS/2 keystrokes |
| COM1 | legend64's 16550 on the USB UART, `0x3F8`, IRQ 4, 115200 8N1 whatever the divisor |
| Disk | the SD card as drive `80h` through INT 13h (lowRISC's SD host, four data lines, 6.25 MHz) |
| Board bridge | I/O ports `0xA00..0xA08`: LEDs, switches, LiteDRAM's control registers, the BPI flash, the SD host |
| Not there | the IDE and floppy controllers answer with no media; sound output; Ethernet |

## How it boots

On the Zynq boards the host loads the BIOS images into guest RAM and releases the CPU. Here:

1. The ROM window is block RAM, preloaded (`scripts/mkrom.py`) with `firmware/boot1.rom` at
   `0xC0000`, the option ROM (`sw/vgacon.S`) at `0xC8000`, the boot monitor at `0xD0000` and
   `firmware/boot0.rom` at `0xF0000`. `system.sv`'s boot loader copies the window onto itself and
   releases the CPU.
2. The BIOS's reset vector is patched to enter the monitor (`sw/`), which switches to 32-bit
   protected mode, prints a banner on COM1, initialises and levels the DDR3 with LiteX's
   `liblitedram` through the bridge, tests the memory, sets up the SD card, copies the ROM window
   to where the reset vector reads it (just below 16 MiB, as the other boards' boot loader does)
   and returns to real mode at the BIOS's own reset entry. Until the DDR3 is up nothing but the
   block RAM is touched: code, data and stack are in it (z86 write-protects the ROM window, so
   data and stack use a second, writable place of the same RAM at `0x07FC0000`, above the 64 MiB).
3. The BIOS runs its POST. The option ROM takes INT 10h's teletype call (a copy of each character
   goes to COM1) and INT 13h (drive `80h` is the SD card), and the BIOS boots from the card.

After a warm reset the monitor sees the DDR3 already up and goes straight to the BIOS.

LEDs: 7 heartbeat, 6 DDR3 ready, 5..0 the last byte written to port `0x80` (DIP switch 6: boot
loader state; DIP switch 5: the monitor's own LEDs). DIP switch 7 puts the BIOS's debug port
(`0x402`) on the UART pin instead of COM1; `firmware/boot0.rom` is built without debug output, so
with it on nothing is printed at all.

### The SD card as a disk

The SD host is `sd_periph` of `lowrisc-chip` (`fpga/board/vc707/src`, branch `legend64-vc707`),
read from that checkout when the sources are prepared, on the bridge at `0x3000_0000` (its
registers; its 4 KiB buffer at `+0x4000`). Data goes through the buffer: the host's port into main
memory is not connected. `sw/sd.c` is legend64's monitor driver for the same host
(`fpga/board/vc707/sw/lowrisc_sd.h`) with the registers reached through the bridge.

INT 13h for drive `80h` (`sw/int13.c`) is the monitor's 32-bit C: the entry at `D000:0004`
(`sw/start.S`) goes to protected mode, runs the call on the monitor's stack and comes back. It
does reset, read, write, verify, the parameters, the disk type and the packet calls (41h..44h,
48h), with 63 sectors and the fewest heads that keep the cylinders within 1024. What that costs:

- the caller must be in real mode: no EMM386, JEMM or other V86 memory manager (HIMEM is fine);
- interrupts are off for as long as a call takes, so the clock loses ticks under heavy disk use;
- a sector is fetched through the bridge 32 bits at a time: a few hundred KiB a second.

The whole card is the disk: a DOS that boots from its first partition can reach, and with `FDISK`
or `FORMAT` destroy, whatever else is on the card.

## Files

| | |
| --- | --- |
| `rtl/z86_vc707.sv` | board top: LiteDRAM, clocks, pads |
| `rtl/z86_vc707_soc.sv` | the PC on the system clock: `system`, `pc_memory`, the blocks below, the SD host, the keyboard |
| `rtl/z86_vc707_mem.sv` | z86's AXI4 master onto the ROM window RAM and legend64's DDR3 line port |
| `rtl/z86_vc707_io.sv` | COM1 and the board bridge on `system.sv`'s `ext_io_*` port |
| `rtl/z86_vc707_hdmi.sv` | the VGA's pixels to the ADV7511, and its set-up over I2C |
| `rtl/z86_vc707_keys.sv` | characters from the UART as PS/2 scan codes |
| `sw/` | boot monitor (x86, `gcc -m32`): DDR3 (`sw/ddr/` is what `liblitedram` needs), SD card, INT 13h; `vgacon.S` is the option ROM |
| `scripts/prepare.py`, `rtl_patches.py` | build copy of the RTL and the rewrites the mapper needs (below) |
| `scripts/mkrom.py`, `gen_project.py` | ROM window image; synthgui project |
| `scripts/vivado_netlist.tcl`, `vivado_rtl.tcl` | the Vivado runs |
| `constraints/z86_vc707_open.xdc` | pins and clocks |
| `mapper-patches/` | the mapper commits this design needed, as patches (below) |
| `tb/` | the PC with a memory model on the line port, legend64's SD card model and a test boot sector |

The one change outside this directory is in `rtl/pc/system.sv`: the `ext_io_*` port (the PC's
byte-wide I/O bus, for ports a board decodes) and `ext_irq_3`/`ext_irq_4`. The other boards and
the simulator tie it off.

## Building

Needs, beside this repository: legend64 (`LEGEND64_DIR`, default `~/riscv`, for the memory
controller, UART, flash bus and its LiteX checkout; the SD card model of the simulation is on its
`dual-issue` branch, `SD_MODEL`), lowrisc-chip (`LOWRISC_DIR`, default `~/lowrisc-chip`, for the SD
host), and for the open flow synthgui (`SYNTHGUI_DIR`, default `~/synthgui`) and the mapper
(`MAPPER`, its `VERILATOR_ROOT`).

```sh
make -C boards/vc707 sim                   # boot monitor, then the BIOS's POST, no card (7 minutes)
make -C boards/vc707 sim-sd                # the same with a card: boot sector, INT 13h, keys
make -C boards/vc707 vivado-rtl            # Vivado from RTL: the bitstream that runs on the board (25 minutes)
make -C boards/vc707 synth                 # the open flow: map (15 minutes)
make -C boards/vc707 pnr                   # place and route
make -C boards/vc707 vivado                # Vivado place and route of the mapper's netlist
make -C boards/vc707 synth RUN=full DEFINES=    # the 3-wide CPU
```

Everything is written to `.build/vc707/<RUN>/`: `src/` (the build copy), `rom_lo.hex`/`rom_hi.hex`,
`z86_vc707.json` (the synthgui project; `make gui` opens it), `work/` (logs, netlist, routed
design) and `vivado_rtl/`. `CLK_MHZ` sets the system clock (25; the VGA's pixel clock is the
system clock, so HDMI wants it at 25), `TIMING_PASSES` and `MAX_FANOUT` the mapper's timing-driven
options, `MAPPER_FLAGS` the rest.

As a benchmark for nextpnr alone, the inputs are `work/z86_vc707.json` and `z86_vc707_open.xdc` in
the run directory, as `vortex_vc707.json` and its XDC are.

## State

**Vivado from RTL (2021.1), on the board:** the monitor levels the DDR3 and its memory test
passes; the BIOS runs its POST; the picture is on HDMI and the text on COM1; FreeDOS 1.3 boots from
the SD card's first partition to its prompt (kernel 2043, HimemX). LITE profile at 25 MHz: about
90,000 LUTs, 41,000 flip-flops, 290 block RAM tiles, timing met (worst slack 1.3 ns). Vivado needs
two more rewrites than the mapper (`VIVADO_PATCHES` in `scripts/rtl_patches.py`: 2021.1 takes
neither `$countones` of a signal nor a `defparam` after its instance; upstream uses 2024.2).
The keyboard from the UART has been simulated (`make sim-sd`), not yet tried on the board.

**The open flow does not yet give a working design.** With the mapper at `ee67fd5` (branch
`fix-sweep`) and the first patch of `mapper-patches/`:

| Profile | LUT1..LUT6 | LUT RAM (`RAM64X1D`) | FF | `CARRY4` | `RAMB36E1` | `DSP48E1` |
| --- | --- | --- | --- | --- | --- | --- |
| LITE | 309,908 (111,032 LUT6) | 4,555 | 45,724 | 10,417 | 360 | 19 |
| FULL | 419,156 (153,247 LUT6) | 17,138 | 63,731 | 21,669 | 491 | 29 |

- That LITE netlist routes in Vivado (164,448 LUTs after `opt_design`, 5.8 ns slack at 40 ns,
  81 logic levels on the worst path) but does not work: simulated, the CPU never leaves its reset
  vector. The cause was the mapper (next section), and the counts above are of that wrong netlist.
- nextpnr (the build in `~/synthgui/build-deps/nextpnr`) packs it to 379,862 of 607,200
  `SLICE_LUTX` (62%) and then fails: about 70 minutes for each of two placer iterations, and the
  legaliser gives up in the third with 28,055 LUT cells unplaced ("design is probably at
  utilisation limit").
- Neither has been run again with the mapper as it now is.

### The mapper

`MAPPER` must be jrrk2/verilator's `synthesis` branch at `4942a32` or later; `mapper-patches/` is
what that adds to `ee67fd5` (branch `fix-sweep`), as a series. What z86 needed of the front end:

- variables declared in a `begin` block inside an `always_comb` are temporaries of that block,
  not latches;
- with `--struct-only-full-case`, a `unique`/`priority case` that names fewer values than its
  selector can hold is taken at its word (the OPL3's operator counters);
- a slice of an element of an unpacked *port* array is merged with a write of the whole element
  in the same block, and may be indexed by a variable.

And four faults it found, each of which made the netlist wrong with no diagnostic (all are in
`ee67fd5` without the patches):

- a slice write over earlier slices cut differently left the old slices' names behind, and a
  later `if` wrote them back: fields of a packed struct were lost (`ild.sv`);
- a slice from before an `if` that both arms replaced was kept over what they wrote
  (`execute_address.sv`);
- `$countones` of a signal was replaced by its operand, with only a comment in the netlist;
- of two nonblocking writes to bits of one register chosen by variables, in one clock
  (`q[head] <= 0; q[tail] <= 1;`), the first was lost (`full_decoder.sv`).

With these the mapper's structural netlist of the PC (`--struct-only-output`, simulated with a
library of its primitives) boots the monitor and prints its banner, then goes wrong in the memory
path: at least one more fault is open, in the fetch buffer (`isb.sv`).

The mapper also takes any module named `memory_*` for one of its own memory primitives, which
dropped the outputs of two CPU modules; they are renamed in the build copy.

### The RTL rewrites

`scripts/rtl_patches.py` lists what is changed in the build copy, each the same logic in a form
the mapper takes: the L2 data array in block RAM; two concurrent assertions left out; a bit of an
array element chosen by two variables written as a loop over the bits; `dpram_difclk`'s unused
second write port removed; the inputs of unused DMA channels tied to 0. The simulation of the
build copy with the synthesis defines boots as the original RTL does.
