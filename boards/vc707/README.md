# z86 PC on the Xilinx VC707

`z86_vc707` is the z86 PC on the VC707 (`xc7vx485tffg1761-2`). It was begun as a place-and-route
benchmark for the open flow of [synthgui](https://github.com/jrrk2/synthgui) (the Verilator
synthesis mapper, nextpnr-himbaechel, prjxray), a large out-of-order CPU beside the Vortex and
legend64 netlists, and is put together so that it also runs on the board: built with Vivado from
the same RTL it boots FreeDOS from an SD card, with the picture on HDMI.

The VC707 has no processor beside the FPGA, so nothing here uses `linux/` or `z86-run`. The board
side is [legend64](https://github.com/jrrk2)'s: its LiteDRAM DDR3 core and line adapter, its 16550
UART, its BPI flash bus and its SGMII Ethernet PHY and MAC, with the same pins, and the SD host
legend64 had on this board (lowRISC's). `z86_vc707.sv` is `legend64_vc707.sv` with the PC
in the place of the RISC-V SoC.

| | |
| --- | --- |
| CPU | `Z86_PROFILE_LITE` by default (`RUN=full DEFINES=` for `Z86_PROFILE_FULL`); the L2's data array is block RAM, there being no UltraRAM |
| Memory | 1 GiB DDR3 SODIMM through LiteDRAM (DDR3-800); the PC is shown 64 MiB |
| ROM window | 256 KiB of block RAM at `0xC0000`: VGA BIOS, an option ROM, the boot monitor, system BIOS |
| Video | the VGA on the HDMI connector (ADV7511), the system clock as pixel clock: 640 pixel modes at 59.5 Hz, the 720 pixel text modes at 62 Hz |
| Console | what the BIOS and DOS print through INT 10h is copied to COM1; what is typed at the USB UART arrives as PS/2 keystrokes |
| COM1 | legend64's 16550 on the USB UART, `0x3F8`, IRQ 4, 115200 8N1 whatever the divisor |
| Disk | the SD card as the first IDE drive: a small processor beside the PC (PicoRV32) is the drive behind the PC's IDE controller; a file `LINUX.IMG` on the card's FAT16 partition is the second drive |
| Network | an NE2000 at `0x300`, IRQ 3, on legend64's SGMII PHY and MAC |
| Board bridge | I/O ports `0xA00..0xA08`: LEDs, switches, LiteDRAM's control registers, the BPI flash, the state of the Ethernet link and of the board controller |
| Not there | floppy media; sound output; SVGA modes (the VGA shows its standard modes only: 256 KiB, no byte-per-pixel scanout) |

## How it boots

On the Zynq boards the host loads the BIOS images into guest RAM and releases the CPU. Here:

1. The ROM window is block RAM, preloaded (`scripts/mkrom.py`) with `firmware/boot1.rom` at
   `0xC0000`, the option ROM (`sw/vgacon.S`) at `0xC8000`, the boot monitor at `0xD0000` and
   `firmware/boot0.rom` at `0xF0000`. `system.sv`'s boot loader copies the window onto itself and
   releases the CPU.
2. The BIOS's reset vector is patched to enter the monitor (`sw/`), which switches to 32-bit
   protected mode, prints a banner on COM1, initialises and levels the DDR3 with LiteX's
   `liblitedram` through the bridge, tests the memory, waits for the board controller to say
   what disk there is, copies the ROM window
   to where the reset vector reads it (just below 16 MiB, as the other boards' boot loader does)
   and returns to real mode at the BIOS's own reset entry. Until the DDR3 is up nothing but the
   block RAM is touched: code, data and stack are in it (z86 write-protects the ROM window, so
   data and stack use a second, writable place of the same RAM at `0x07FC0000`, above the 64 MiB).
3. The BIOS runs its POST, finds the IDE drive and boots from it. The option ROM takes INT 10h's
   teletype call: a copy of each character goes to COM1.

After a warm reset the monitor sees the DDR3 already up and goes straight to the BIOS.

LEDs: 7 heartbeat, 6 DDR3 ready, 5..0 the last byte written to port `0x80` (DIP switch 6: boot
loader state; DIP switch 5: the monitor's own LEDs). DIP switch 7 puts the BIOS's debug port
(`0x402`) on the UART pin instead of COM1; `firmware/boot0.rom` is built without debug output, so
with it on nothing is printed at all.

### The disk

The PC's IDE controller (`rtl/pc/soc/ide.v`) is a drive's registers with nothing behind them:
on the Zynq boards Linux on the host carries out every command over the PC's management bus
(`linux/userspace/z86-ide.c`). Here a PicoRV32 beside the PC does (`rtl/z86_vc707_bmc.sv`, its
program `bmc/main.c`, 6 KiB of RV32IM in 16 KiB of block RAM): it brings the card up through
lowRISC's SD host (`sd_periph`, in the `third_party/lowrisc-fpga` submodule, with its original
registers and not the SDHCI ones later commits there put in front of it; the sequences are those
of legend64's monitor driver for it), answers IDENTIFY, reads, writes and the housekeeping
commands a sector at a time through the host's buffer, tells the PC which drives there are and
that the floppy drives are empty, and fills in the CMOS memory the BIOS reads its set-up from.
So the BIOS, DOS and an operating system with its own IDE driver see an ordinary disk.

The whole card is the first drive. If its first partition is FAT16 and has `LINUX.IMG` in its
root directory, in one piece, that file's sectors are the second drive (a disk for a system
that wants one of its own, without partitioning the card again). The controller's log goes to
the debug line (DIP switch 7); the boot monitor prints what it found.

### The network card

`rtl/z86_vc707_ne2000.sv` is an NE2000 as a driver sees it (the DP8390's registers, the data
port in its 8- and 16-bit forms, the address PROM, 16 KiB of packet memory with the receive
ring) on the byte streams of legend64's `legend_sgmii` (LiteEth's SGMII PHY, `eth_mac_1g`),
through legend64's packet FIFOs. The station address is `02:7A:38:36:00:01`. DIP switch 4 puts
the link's state on the LEDs: link up, PHY ready, a frame in, a frame out, two bits of the count
of frames sent.

### The keyboard

What is typed at the USB UART arrives as PS/2 keystrokes (`rtl/z86_vc707_keys.sv`): letters,
digits and symbols of a US keyboard with Shift as needed, Ctrl for control characters, the cursor
keys for the terminal's `ESC [ A..D`. Each key is pressed and released at once; there are no
function keys, Page Up or Down, or Alt yet.

To run the released bitstream and card image without building anything, see [INSTALL.md](INSTALL.md).

## Files

| | |
| --- | --- |
| `rtl/z86_vc707.sv` | board top: LiteDRAM, clocks, pads |
| `rtl/z86_vc707_soc.sv` | the PC on the system clock: `system`, `pc_memory`, the blocks below, the SD host, the keyboard |
| `rtl/z86_vc707_mem.sv` | z86's AXI4 master onto the ROM window RAM and legend64's DDR3 line port |
| `rtl/z86_vc707_io.sv` | COM1 and the board bridge on `system.sv`'s `ext_io_*` port |
| `rtl/z86_vc707_hdmi.sv` | the VGA's pixels to the ADV7511, and its set-up over I2C |
| `rtl/z86_vc707_keys.sv` | characters from the UART as PS/2 scan codes |
| `rtl/z86_vc707_ne2000.sv` | the NE2000 |
| `rtl/z86_vc707_bmc.sv`, `bmc/` | the board controller (the disk) and its program; `rtl/third_party/picorv32.v` is PicoRV32 (ISC licence) |
| `sw/` | boot monitor (x86, `gcc -m32`): DDR3 (`sw/ddr/` is what `liblitedram` needs); `vgacon.S` is the option ROM |
| `scripts/prepare.py`, `rtl_patches.py` | build copy of the RTL and the rewrites the mapper needs (below) |
| `scripts/mkrom.py`, `gen_project.py` | ROM window image; synthgui project |
| `scripts/vivado_netlist.tcl`, `vivado_rtl.tcl` | the Vivado runs |
| `constraints/z86_vc707_open.xdc` | pins and clocks |
| `mapper-patches/` | the mapper commits this design needed, as patches (below) |
| `dos/` | for the PC under DOS: `lboot.S` starts a Linux 1.0 kernel with a command line; the CoreMark port |
| `tb/` | the PC with a memory model on the line port, legend64's SD card model and a test boot sector (`linuxboot.S`: one that starts a Linux 1.0 kernel); `tb_ne2000.sv`: the NE2000 with its streams looped back |

Outside this directory: `rtl/pc/system.sv` has the `ext_io_*` port (the PC's byte-wide I/O bus,
for ports a board decodes) and `ext_irq_3`/`ext_irq_4`, which the other boards and the simulator
tie off; and `rtl/pc/soc/vga.v` shows the rows of the 200-line modes twice, not four times, when
it makes the picture itself (the other boards' host draws it).

## Building

The RTL borrowed from other projects (legend64's memory controller side, UART, flash bus and
Ethernet wrapper; the Ethernet PHY and MAC; lowRISC's SD host) is in submodules under
`third_party/`, each held at the commit this board was built and tried with, so that it does not
change when its upstream does: see [third_party/README.md](third_party/README.md).
`git submodule update --init --recursive` fetches them. Tools are taken from where they are
installed: a RISC-V gcc for the board controller's program (`RISCV_TOOLS`), Vivado, and for the
open flow synthgui (`SYNTHGUI_DIR`, default `~/synthgui`) and the mapper (`MAPPER`, its
`VERILATOR_ROOT`).

```sh
make -C boards/vc707 sim                   # boot monitor, then the BIOS's POST, no card (7 minutes)
make -C boards/vc707 sim-sd                # the same with a card: the IDE disk, both drives, keys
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
passes; the BIOS runs its POST; the picture is on HDMI and the text on COM1; FreeDOS 1.3 boots
from the SD card as an IDE disk (kernel 2043, HimemX), takes its keys from the UART, and is on the
network through the NE2000 (Crynwr's packet driver, mTCP: DHCP, and files fetched over HTTP at
some 100 KiB/s). Fractint and Doom (shareware 1.9, under DOS/4GW) run. LITE profile at 25 MHz:
about 92,000 LUTs (30%), 44,000 flip-flops, 293 block RAM tiles, timing met (worst slack 1.6 to
2.2 ns over the builds). Vivado needs two more rewrites than the mapper (`VIVADO_PATCHES` in
`scripts/rtl_patches.py`: 2021.1 takes neither `$countones` of a signal nor a `defparam` after its
instance; upstream uses 2024.2).

Measured under DOS as DJGPP programs (GCC 12.2 `-O2 -march=pentiumpro`, CWSDPMI; the sources
legend64's figures were made from, `dos/coremark_portme.c` the port; times from the PC's own
8254, not checked against a wall clock):

| LITE, 25 MHz | | per MHz |
|---|---|---|
| CoreMark, iterations/s | 34.1 | 1.36 |
| Dhrystone 2.1, per second | 24,364 | 975 |
| Whetstone, double precision, MIPS | 28.6 | 1.14 |
| Doom 1.9 shareware, `-timedemo demo3`, frames/s | 11.0 | |

Linux 1.0.9 (Slackware 2.0's `net` kernel): LOADLIN shows nothing; started from DOS as a boot
sector would start it (`dos/lboot.S`, with `hd=15400,16,63 hd=8,16,63` because the BIOS's
255-head geometry does not fit that driver's drive/head register) it decompresses, starts, and
stops at `HD-controller reset failed`: the drive answered a reset with 0 in the error register,
not 1. That is put right in `bmc/main.c` and has not been run on the board since; nor has the
second drive been read there. In simulation the kernel loaded by `tb/linuxboot.S` fails its
decompressor's CRC: the first 32 KiB loaded (at `1000:0000`) is not what is on the card, the
rest is; unexplained.

The boot monitor sets the text mode up itself (the font from the VGA BIOS's ROM) and prints on
the screen with a copy to COM1.

**The open flow** maps the design (mapper at `434d561`, 25 MHz, no timing-driven passes; LITE
with everything above) to 197,338 LUT1..LUT6 cells (59,523 LUT6), 55,115 flip-flops and 10,309
`CARRY4`; it was 338,481 LUTs before the mapper placed selects by the values of their index
variable (below). Against the same RTL elsewhere:

| | LUTs as logic | LUT6 | flip-flops | `CARRY4` | slices |
|---|---|---|---|---|---|
| Vivado 2021.1 from RTL, routed | 90,851 | 46,429 | 45,441 | 3,916 | 28,550 |
| yosys 0.64 with yosys-slang, after synthesis | 112,905 | 17,638 | 45,790 | 3,662 | |
| the mapper | 197,338 | 59,523 | 55,115 | 10,309 | |
| the mapper's EDIF after Vivado's `opt_design`, routed | 143,578 | 45,156 | 53,704 | 9,456 | 51,475 |
| sv2v 0.0.13 and yosys 0.65 (both patched to take the RTL), after synthesis | 210,652 | 35,117 | 46,852 | 4,316 | |

The mapper's structural netlist of the PC (`--struct-only-output`, simulated with a library of
its primitives) runs the boot monitor and the BIOS's POST as the RTL does, clock for clock.
Vivado places and routes the mapper's EDIF and meets timing (`make vivado`, 0.78 ns of setup
slack at 25 MHz), and that bitstream boots FreeDOS from the SD card on the board and runs Doom.
It took three more changes to the mapper, each a netlist made wrong with no diagnostic:

- the initial contents of a memory wider than 64 bits (the microcode ROM's rows are 72) lost
  their upper bits: the board controller started and the PC did not;
- a register stored inverted had its D complemented in a node that was another register's D too
  (`mapper-patches/0009`): the microsequencer's branch result came out inverted and the PC never
  left the reset vector. Which registers are hit depends on the shape abc gives the logic, so
  any change of options moved it;
- a register declared inside a clocked block was read as 0 and dropped (`mapper-patches/0008`):
  the IDE controller lost its buffer counter and the BIOS's ATA detect failed.

All three are in `mapper-patches/` (`0010` is the first); none has a test in the mapper's suite
yet. They were found by replaying the mapped core alone against the structural netlist's
simulation, by abc's `cec` on the stages of the mapping, by the mapper's own random-simulation
checks (`mapper-patches/0011`, `V3MAP_CHECK_CHAINS=1`), and by binding mapped modules into the
RTL simulation (below).

The mapper maps an instance at a time, and a partition's output that abc proved constant was a
free input to the partitions reading it: 69,027 LUT inputs on 23,049 LUTs of that netlist were
tied to 0 or 1. Vivado's `opt_design` folds them; nextpnr does not, and its check of a LUT5
paired with a LUT6 then fails an assertion after placement. `mapper-patches/0012` gives such
constants to the reading partitions before abc maps them and folds what is left: 59,456 LUT6
become 50,355 and 33,693 LUT5 26,621. Through Vivado that is 140,497 LUTs as logic and 51,276
slices (144,006 and 51,951 before it), timing met with 0.06 ns of setup slack, and the
bitstream boots FreeDOS and runs Doom on the board.

nextpnr places and routes that netlist (default placer, 5 h 40 min on one thread), and **its
bitstream works on the board**: FreeDOS from the SD card, Whetstone, Quake and a DHCP lease
through the NE2000, with no Vivado in the path. It does not meet timing: `clk_sys` 23.37 MHz
against 25, the two Ethernet clocks 122.55 and 114.47 MHz against 125, and 22 hold violations
left after the hold fixer. The DDR3 data pads are without their DCI termination, which nextpnr
drops, and the memory levels and tests all the same. Two things stand between `make pnr` and
`make bit`:

- nextpnr writes `LVCMOS18.DRIVE.I12_I8` on the 41 LVCMOS18 pads of the 1.8 V banks, a feature
  prjxray-db's `virtex7` does not have; `fasm2frames` refuses it, and the lines have to come out
  of the FASM by hand (Vivado's bitstream, decoded, has none there either);
- the static placer (`--placer static`) stops on an assertion: a single-precision `exp()` in its
  wirelength model overflows on a net spanning more than about 355 rows of the placer's grid,
  and this device's has 358
  ([openXC7/nextpnr#288](https://github.com/openXC7/nextpnr/pull/288)).

`scripts/vivado_elab.tcl` and `scripts/cmp_rtl.py` set Vivado's elaboration of each module
(`synth_design -rtl`) beside the mapper's structural netlist of it, in bits of registers,
multiplexers, comparators and adders: where the mapper's representation is larger than it need be,
before any LUT is made.

### The mapper

`MAPPER` must be jrrk2/verilator's `synthesis` branch at `434d561` with `mapper-patches/0008`
to `0012`, or later with them in (`e483de3` has `0008` to `0010`); `mapper-patches/` is what
all of that adds to `ee67fd5` (branch `fix-sweep`), as a series. What z86 needed of the front end:

- variables declared in a `begin` block inside an `always_comb` are temporaries of that block,
  not latches;
- with `--struct-only-full-case`, a `unique`/`priority case` that names fewer values than its
  selector can hold is taken at its word (the OPL3's operator counters);
- a slice of an element of an unpacked *port* array is merged with a write of the whole element
  in the same block, and may be indexed by a variable.

And seven faults it found, each of which made the netlist wrong with no diagnostic (all are in
`ee67fd5` without the patches; `t_synth_map_slices` in the mapper's tests has each):

- a slice write over earlier slices cut differently left the old slices' names behind, and a
  later `if` wrote them back: fields of a packed struct were lost (`ild.sv`);
- a slice from before an `if` that both arms replaced was kept over what they wrote
  (`execute_address.sv`);
- `$countones` of a signal was replaced by its operand, with only a comment in the netlist;
- of two nonblocking writes to bits of one register chosen by variables, in one clock
  (`q[head] <= 0; q[tail] <= 1;`), the first was lost (`full_decoder.sv`);
- a read of bits inside a slice of another cut took the older value of the whole variable
  (`isb.sv`);
- a write of the whole variable in a branch left the names of the slices it replaced, and a
  merge of branches wrote them back over newer ones (`isb.sv`);
- a function that assigns its own input argument had the assignments dropped (`l2_cache.sv`'s
  `merge()`: every partial store into the L2).

They were found by simulating the structural netlist, and then, a module at a time, by binding
each module of that netlist into the RTL simulation beside the module it was made from, on the
same inputs, and comparing outputs and named internal signals through a real boot.

Still open: a write to an element of an array of structs chosen by a variable is expanded bit by
bit (correct, and a good part of why the netlist is several times Vivado's size); and the
power-up values of some memories and registers (the OPL3's, the floppy's) do not reach the
netlist.

The mapper also takes any module named `memory_*` for one of its own memory primitives, which
dropped the outputs of two CPU modules; they are renamed in the build copy.

### The RTL rewrites

`scripts/rtl_patches.py` lists what is changed in the build copy, each the same logic in a form
the mapper takes: the L2 data array in block RAM; two concurrent assertions left out; a bit of an
array element chosen by two variables written as a loop over the bits; `dpram_difclk`'s unused
second write port removed; the inputs of unused DMA channels tied to 0. The simulation of the
build copy with the synthesis defines boots as the original RTL does.
