#!/usr/bin/env python3
"""Build copy of the RTL for z86_pc on the VC707 (open flow).

Copies the PC peripherals, the board RTL and the z86 CPU (with its generated
microcode images) into <out>/src, applies scripts/rtl_patches.py, and writes
<out>/sources.f: the files in compile order, one per line.
"""
import argparse
import shutil
import sys
from pathlib import Path

BOARD = Path(__file__).resolve().parents[1]
PC = BOARD.parents[1]
sys.path.insert(0, str(BOARD / 'scripts'))
import rtl_patches  # noqa: E402

# PC sources the open flow leaves out: the SDRAM simulation model, and the
# OPL3 package, which is listed first by hand.
SKIP = {'sdram_sim.v', 'opl3_pkg.sv'}


SDHOST = ('sd_crc_7.v', 'sd_crc_16.v', 'sd_cmd_serial_host.v', 'sd_data_serial_host.sv', 'sd_top.sv',
          'sd_periph.sv')


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--out', type=Path, required=True)
    ap.add_argument('--z86-dir', type=Path, default=PC / 'z86')
    ap.add_argument('--extra', type=Path, nargs='*', default=[],
                    help='further source files, appended to sources.f as they are')
    ap.add_argument('--lowrisc', type=Path, default=Path.home() / 'lowrisc-chip',
                    help='lowrisc-chip checkout (branch legend64-vc707): the SD host')
    ap.add_argument('--vivado', action='store_true', help='also the rewrites Vivado synthesis needs')
    args = ap.parse_args()

    z86 = args.z86_dir.resolve()
    micro = z86 / '.build/microcode-rtl'
    if not (micro / 'microcode_pkg.sv').is_file():
        sys.exit(f'{micro} is missing: run make -C {z86} microcode-rtl first')

    src = args.out.resolve() / 'src'
    if src.exists():
        shutil.rmtree(src)
    shutil.copytree(PC / 'rtl/pc', src / 'pc_rtl')
    shutil.copytree(BOARD / 'rtl', src / 'board')
    shutil.copyfile(PC / 'rtl/pc_memory.sv', src / 'board/pc_memory.sv')
    names = [n for n in (z86 / 'rtl/files.f').read_text().split()
             if n.endswith(('.sv', '.v')) and not n.startswith('tests/')]
    for n in names:
        (src / 'z86' / n).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(z86 / n, src / 'z86' / n)
    for f in micro.glob('*.mem'):
        shutil.copyfile(f, src / 'z86/.build/microcode-rtl' / f.name)

    # lowRISC's SD host as legend64 has it on this board (sd_periph and what is under it)
    sd = args.lowrisc.resolve() / 'fpga/board/vc707/src'
    (src / 'sdhost').mkdir()
    for n in SDHOST:
        shutil.copyfile(sd / n, src / 'sdhost' / n)
    shutil.copyfile(args.lowrisc.resolve() / 'src/main/verilog/sd_defines.h', src / 'sdhost/sd_defines.h')

    rtl_patches.apply(src, vivado=args.vivado)

    files = [src / 'pc_rtl/soc/sound/opl3/opl3_pkg.sv']
    if args.vivado:
        files.append(src / 'z86/rtl/z86_vivado_pkg.sv')
    files += sorted(f for f in (src / 'pc_rtl').rglob('*')
                    if f.suffix in ('.sv', '.v') and f.name not in SKIP)
    files += [src / 'z86' / n for n in names]
    files += sorted((src / 'board').glob('*.sv')) + sorted((src / 'board').glob('*.v'))
    files += sorted((src / 'board/third_party').glob('*.v'))
    files += [src / 'sdhost' / n for n in SDHOST]
    files += [f.resolve() for f in args.extra]
    (args.out / 'sources.f').write_text(''.join(f'{f}\n' for f in files))
    print(f'{len(files)} sources -> {args.out}')


if __name__ == '__main__':
    main()
