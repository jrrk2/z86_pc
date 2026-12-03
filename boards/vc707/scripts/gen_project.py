#!/usr/bin/env python3
"""synthgui project for z86_pc on the VC707 (open flow: Verilator synthesis mapper ->
nextpnr-himbaechel -> prjxray).

synthgui (github.com/jrrk2/synthgui) projects are JSON files. This one takes its tool paths,
pipeline steps and place and route options from legend64's VC707 project, which is proven in
this flow with the same DDR3 PHY, and points them at this design's build copy of the RTL
(scripts/prepare.py) and at legend64's memory controller, UART and flash sources.
"""
import argparse
import json
import re
from pathlib import Path

BOARD = Path(__file__).resolve().parents[1]

ap = argparse.ArgumentParser(description=__doc__)
ap.add_argument('--out', type=Path, required=True, help='run directory (holds sources.f, rom_lo.hex, rom_hi.hex)')
ap.add_argument('--legend64', type=Path, required=True, help='legend64 repository')
ap.add_argument('--ethmin', type=Path, required=True, help="the Ethernet PHY and MAC sources (synthgui's vc707_ethmin-src)")
ap.add_argument('--litedram-core', type=Path, required=True, help='the LiteDRAM core for the open flow')
ap.add_argument('--mapper', type=Path, help="VERILATOR_ROOT of the mapper to use, if not synthgui's own")
ap.add_argument('--clk-mhz', type=float, default=25.0, help='system clock; 1000/clk must suit the MMCM')
ap.add_argument('--define', action='append', default=[], help='further Verilog defines (Z86_PROFILE_LITE)')
ap.add_argument('--timing-passes', type=int, default=-1,
                help="timing-driven mapping passes after the first; -1 leaves the mapper's timing analysis off")
ap.add_argument('--max-fanout', type=int, default=0, help='--map-only-max-fanout; 0 for none')
ap.add_argument('--mapper-flags', default='', help='more options for the mapper')
ap.add_argument('--build-id', default='0')
args = ap.parse_args()

out = args.out.resolve()
legend = args.legend64.resolve()
ref = json.loads((legend / 'synthgui/legend64_vc707.json').read_text())

div = 1000.0 / args.clk_mhz
if abs(div * 8 - round(div * 8)) > 1e-9 or not 1.0 <= div <= 128.0:
    raise SystemExit(f'{args.clk_mhz} MHz: 1000/clk must be a multiple of 0.125 between 1 and 128')
period = 1000.0 / args.clk_mhz
clk_hz = round(args.clk_mhz * 1e6)

# constraints: the checked-in pins with this run's clock period, and the mapper's clocks
xdc = (BOARD / 'constraints/z86_vc707_open.xdc').read_text()
xdc = re.sub(r'(create_clock -name clk_sys -period )[0-9.]+', lambda m: f'{m.group(1)}{period:.3f}', xdc)
(out / 'z86_vc707_open.xdc').write_text(xdc)
(out / 'z86_vc707_synth.sdc').write_text(
    '# Timing constraints for the mapper (verilator --map-only-sdc); written by gen_project.py.\n'
    'create_clock -name sys_clk_p -period 5.000 [get_ports sys_clk_p]\n'
    f'create_clock -name clk_sys -period {period:.3f} [get_pins u_mmcm/CLKOUT0]\n')

sources = (out / 'sources.f').read_text().split()
sources += [str(legend / 'fpga/rtl' / f) for f in
            ('legend_uart16550.sv', 'legend_flash.sv', 'litedram_line_adapter.sv', 'legend_eth.sv',
             'legend_sgmii.sv')]
ethmin = args.ethmin.resolve()
sources += [str(ethmin / f) for f in ('liteeth_sgmii_phy.v', 'eth_mac_1g.sv', 'axis_gmii_rx.sv', 'rgmii_lfsr.sv')]
sources.append(str(legend / 'fpga/third_party/verilog-ethernet/axis_gmii_tx.sv'))
sources.append(str(args.litedram_core.resolve()))

params = [f'-GSYS_DIV={div:.3f}', f'-GCLK_HZ={clk_hz}', f'-GBUILD_ID={args.build_id}',
          f"-GROM_LO_HEX='\"{out}/rom_lo.hex\"'", f"-GROM_HI_HEX='\"{out}/rom_hi.hex\"'",
          f"-GBMC_HEX='\"{out}/bmc.hex\"'",
          f"'-DZ86_MICROCODE_DIR=\"{out}/src/z86/.build/microcode-rtl\"'",
          '--struct-only-full-case', '-Wno-USEBEFOREDECL', '-Wno-BLKANDNBLK',
          f'--map-only-pins {out}/z86_vc707_open.xdc']
if args.timing_passes >= 0:
    params += [f'--map-only-sdc {out}/z86_vc707_synth.sdc',
               f'--map-only-timing-report {out}/work/z86_vc707_timing.rpt',
               f'--map-only-timing-iterations {args.timing_passes}']
if args.max_fanout:
    params.append(f'--map-only-max-fanout {args.max_fanout}')
if args.mapper_flags:
    params.append(args.mapper_flags)

proj = dict(ref)
proj.update({
    'name': 'z86 PC on the VC707 (LiteDRAM)',
    'top': 'z86_vc707',
    'work': str(out / 'work'),
    'xdc': str(out / 'z86_vc707_open.xdc'),
    'srcdir': str(out),
    'sources': sources,
    'incdirs': [str(out / 'src/pc_rtl'), str(out / 'src/sdhost')],
    'defines': ['SYNTHESIS', 'Z86_HARDWARE', 'Z86_L2', *args.define],
    # legend64's hard cells (the SGMII transceiver among them), and what this board adds: the HDMI
    # clock's output register, the SD clock's tristate pad and the SD host's own block RAM
    'blackboxes': sorted(set(ref['blackboxes']) | {'ODDR', 'OBUFT', 'RAMB36E1'}),
    'params': ' '.join(params),
})
proj.pop('bram_fom_budget', None)
if args.mapper:
    root = args.mapper.resolve()
    proj['verilator'] = str(root / 'bin/verilator_bin')
    proj['verilator_root'] = str(root if (root / 'include').is_dir() else root / 'share/verilator')
(out / 'z86_vc707.json').write_text(json.dumps(proj, indent=2) + '\n')
print(out / 'z86_vc707.json')
