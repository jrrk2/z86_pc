# Running the released build on a VC707

Two files from the release: `z86_vc707.bit` (the FPGA, Vivado 2021.1 from RTL, LITE profile at
25 MHz) and `z86_vc707_dos.img.xz` (an SD card with FreeDOS 1.3). You need a VC707, an SD card of
any size from 128 MiB, a card reader on the host, an HDMI monitor, and the board's two USB
cables (JTAG and UART).

## 1. The card

The image is a whole card: a master boot record and one 64 MiB FAT16 partition from sector 2048.
Writing it **erases the card**. Find the reader's device first (`lsblk`; below it is `/dev/sdX`,
the whole device, not a partition), and make sure nothing on it is mounted.

```
sha256sum -c SHA256SUMS
xz -dc z86_vc707_dos.img.xz | sudo dd of=/dev/sdX bs=1M conv=fsync status=progress
```

On Windows or macOS, decompress the `.xz` and write the `.img` with any raw image writer
(Raspberry Pi Imager's "Use custom", balenaEtcher, Win32 Disk Imager).

The rest of the card is yours: the PC sees the whole card as its first IDE disk, DOS only its
first partition. To add files, mount the partition on the host (`sudo mount /dev/sdX1 /mnt`) and
copy them; names must be 8.3.

To keep a card's other partitions instead, give it a first partition of type `06` of at least
64 MiB and write only the partition, which is the image from its sector 2048 on:
`dd if=z86_vc707_dos.img of=/dev/sdX1 bs=1M skip=1` (the boot sector assumes the partition starts
at sector 2048), then the first 440 bytes of the image (FreeDOS's master boot code) to the
card's sector 0, and mark the partition active. This is how the card in the README was made;
it is not what the image has been tried as.

`scripts/mkdosimg.py` builds the image from FreeDOS's `FD13LITE.img` and a directory of
additions, with no privileges.

## 2. The board

- The card in the SD slot.
- HDMI to a monitor (640x480 at 59.5 Hz, or 720x400 at 62 Hz in text modes; a monitor that
  insists on exact VESA timings may refuse it).
- The USB UART to the host: 115200 8N1, no flow control (`picocom -b 115200 /dev/ttyUSB0`). It is
  the PC's COM1 **and its keyboard**: what you type arrives as keystrokes (US layout; Shift,
  Ctrl, the cursor keys; no function keys, Page Up/Down or Alt), and text written through the
  BIOS is copied to it.
- Ethernet is optional (the SGMII port; DHCP on the network).
- DIP switches (SW2) all off. Switch 7 puts the debug line on the UART in place of COM1;
  4, 5 and 6 change what the LEDs show.

Load the bitstream over JTAG; nothing is written to the flash, so a power cycle brings back
whatever the board had:

```
openFPGALoader --cable digilent z86_vc707.bit
```

or with Vivado's hardware manager (`program_hw_devices` with the `.bit`).

## 3. What you should see

LED 7 blinks; LED 6 comes on when the DDR3 is levelled. On the monitor and the UART:

```
z86_pc on the VC707: boot monitor, build ..., clock 25000000 Hz
  ... read and write levelling of the DDR3 ...
Memtest of 2048 KiB and the address lines: 0 errors
DDR3: initialised, quick test 0 errors
Disk: SD card, ... blocks (... MiB), as the first IDE drive
Ethernet (NE2000 at 0x300, IRQ 3): PHY ready, link up
Starting the BIOS
```

then the BIOS's own screen, `Booting from Hard Disk...`, the FreeDOS kernel's banner, and `C:\>`
(some tens of seconds in all). The CPU RESET button (SW8) restarts the PC without the memory set-up.

`Disk: no SD card` means the card was not there or did not answer when the bitstream started:
it is looked for once, so load the bitstream again with the card in.

## 4. Things to try

```
net                         the NE2000's packet driver, then an address by DHCP
ping 192.168.1.1            (mTCP is in C:\NET: ftp, htget, telnet, ftpsrv, httpserv ...)
cd \bench
coremark                    34 iterations/s
dhry                        asks for the number of runs: 1000000
whet 2000
```

Doom is not in the image. Put `DOOM.EXE` and `DOOM1.WAD` of the shareware version 1.9 in
`C:\DOOM` (from the card reader, or with `htget` from a web server on your network), turn sound
off in its `SETUP` or `DEFAULT.CFG` (there is no sound output), and `doom -timedemo demo3` gives
about 11 frames a second. Only the standard VGA modes are displayed (text, 640x480 in 16 colours,
320x200 in 256), so programs must be told to use those.

## What this build is

Source: the `vc707` branch at the release's tag; `README.md` here says what is in it and what
does not work. The bitstream contains the PC's BIOS and VGA BIOS (`firmware/`, built from the
sources this repository names), LiteDRAM, LiteEth's PHY, PicoRV32 and the other parts listed in
`NOTICE`. The card image's `README.TXT` lists where its programs come from.
