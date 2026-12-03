#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Module by module, the design before technology mapping as two tools see it:

  cmp_rtl.py <elab_cells.txt from scripts/vivado_elab.tcl> <the mapper's --struct-only-output netlist> [--csv FILE]

Vivado's elaboration (synth_design -rtl) is generic cells: RTL_MUX, RTL_REG, RTL_ADD, RTL_EQ ...
The mapper's structural netlist is its own generic cells: mux2, dff_en, adder, comparator_eq ...
Both are counted in bits, per module (all instances and parameterisations of a module together,
the cells of generate blocks with their module), so that where the mapper's representation of a
module is larger than it need be shows before any LUT is made:

  reg     register bits
  mux     two-input multiplexer bits (an N-input multiplexer of W bits is (N-1)*W)
  eq      equality comparators (==, !=): how many, and their input bits
  add     adder and subtractor bits
  logic   and/or/xor/not bits
  rel     ordering comparators; shf shifters; mul multipliers; rom/ram/sel as each tool has them
          (Vivado: RTL_ROM, RTL_RAM, and RTL_BSEL/RTL_BMERGE, its variable bit selects and merges)
"""
import collections, re, sys

def base(name):
    return name.split('__')[0]

def clog2(n):
    return max(1, (n - 1).bit_length())

M = ('reg', 'mux', 'eqn', 'eqb', 'add', 'logic', 'rel', 'shf', 'mul', 'rom', 'ram', 'sel')

def vivado(path):
    hier = {}; cells = []
    for l in open(path):
        f = l.split()
        if f[0] == 'H': hier[f[1]] = f[2]
        elif f[0] == 'P': cells.append((f[1], f[2], int(f[3]), int(f[4])))
    tot = collections.defaultdict(collections.Counter); top = None
    for name, ref, no, ni in cells:
        p = name
        while '/' in p:
            p = p.rsplit('/', 1)[0]
            if p in hier: break
        else:
            p = None
        mod = base(hier[p]) if p else 'z86_vc707'
        t = re.sub(r'(__BREG_)?\d*$', '', ref)
        c = tot[mod]
        if t.startswith('RTL_REG') or t == 'RTL_LATCH': c['reg'] += no
        elif t == 'RTL_MUX':
            n = next((n for n in range(2, 4097) if n * no + clog2(n) == ni), max(2, round(ni / max(no, 1))))
            c['mux'] += (n - 1) * no
        elif t in ('RTL_EQ', 'RTL_NEQ'): c['eqn'] += 1; c['eqb'] += ni // 2
        elif t in ('RTL_ADD', 'RTL_SUB', 'RTL_MINUS'): c['add'] += no
        elif t in ('RTL_AND', 'RTL_OR', 'RTL_XOR', 'RTL_XNOR', 'RTL_INV'): c['logic'] += no
        elif t.startswith('RTL_REDUCTION'): c['logic'] += ni
        elif t in ('RTL_LT', 'RTL_GT', 'RTL_LEQ', 'RTL_GEQ'): c['rel'] += 1
        elif 'SHIFT' in t: c['shf'] += 1
        elif t == 'RTL_MULT': c['mul'] += 1
        elif t == 'RTL_ROM': c['rom'] += 1
        elif t == 'RTL_RAM': c['ram'] += 1
        elif t in ('RTL_BSEL', 'RTL_BMERGE'): c['sel'] += 1
    return tot

def mapper(path):
    own = collections.defaultdict(collections.Counter); kids = collections.defaultdict(collections.Counter)
    mods = []; cur = None
    text = open(path).read().split('\n')
    names = set(m.group(1) for l in text for m in [re.match(r'^module\s+(\w+)', l)] if m)
    inst = re.compile(r'^\s+(\w+)\s+(?:#\((.*?)\)\s+)?[\w\[\]$.\\]+\s*\($')
    for l in text:
        m = re.match(r'^module\s+(\w+)', l)
        if m: cur = m.group(1); mods.append(cur); continue
        m = inst.match(l)
        if not m or cur is None: continue
        t, params = m.group(1), m.group(2) or ''
        if t in names: kids[cur][t] += 1; continue
        w = re.search(r'\.WIDTH\((\d+)\)', params); w = int(w.group(1)) if w else 1
        n = re.search(r'\.(?:N|INPUTS|NUM_INPUTS)\((\d+)\)', params); n = int(n.group(1)) if n else 2
        c = own[cur]
        if t in ('dff_en', 'dff', 'latch_en'): c['reg'] += w
        elif t == 'mux2': c['mux'] += w
        elif t == 'mux4': c['mux'] += 3 * w
        elif t == 'mux_n': c['mux'] += (n - 1) * w
        elif t in ('comparator_eq', 'comparator_neq'): c['eqn'] += 1; c['eqb'] += w
        elif t in ('adder', 'adder_carry', 'subtractor', 'negator', 'incrementer', 'decrementer'): c['add'] += w
        elif t.startswith('bitwise_') or t.startswith('reduction_') or t == 'logical_not': c['logic'] += w
        elif t.startswith('comparator_'): c['rel'] += 1
        elif t.startswith('shifter') or t == 'barrel_shifter': c['shf'] += 1
        elif t.startswith('multiplier') or t.startswith('divider'): c['mul'] += 1
        elif t == 'rom': c['rom'] += 1
        elif t.startswith('memory') or t == 'register_file': c['ram'] += 1
    # how many times each module is in the design
    count = collections.Counter(); top = mods[0] if 'z86_vc707' not in names else 'z86_vc707'
    def walk(m, k):
        count[m] += k
        for ch, n in kids[m].items(): walk(ch, k * n)
    walk(top, 1)
    tot = collections.defaultdict(collections.Counter)
    for m, k in count.items():
        for key, v in own[m].items(): tot[base(m)][key] += v * k
    return tot

def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    csv = sys.argv[sys.argv.index('--csv') + 1] if '--csv' in sys.argv else None
    if csv: args.remove(csv)
    v, m = vivado(args[0]), mapper(args[1])
    mods = sorted(set(v) | set(m), key=lambda k: -(m[k]['mux'] + 8 * m[k]['eqn'] - v[k]['mux'] - 8 * v[k]['eqn']))
    hdr = f"{'module':<26}{'reg':>15}{'mux bits':>19}{'eq cmp':>15}{'eq bits':>17}{'add':>13}{'logic':>17}{'rom/ram/sel V':>15}"
    print(hdr); print(f"{'':<26}" + f"{'Vivado/mapper':>15}{'Vivado/mapper':>19}{'Viv/map':>15}{'Viv/map':>17}{'Viv/map':>13}{'Viv/map':>17}")
    tv, tm = collections.Counter(), collections.Counter()
    rows = []
    for k in mods:
        a, b = v[k], m[k]; tv.update(a); tm.update(b)
        rows.append((k, a, b))
    def line(k, a, b):
        return (f"{k[:25]:<26}{a['reg']:>7}/{b['reg']:<7}{a['mux']:>9}/{b['mux']:<9}{a['eqn']:>7}/{b['eqn']:<7}"
                f"{a['eqb']:>8}/{b['eqb']:<8}{a['add']:>6}/{b['add']:<6}{a['logic']:>8}/{b['logic']:<8}"
                f"{a['rom']:>5}/{a['ram']}/{a['sel']}")
    for k, a, b in rows[:45]: print(line(k, a, b))
    print(line('TOTAL', tv, tm))
    if csv:
        with open(csv, 'w') as f:
            f.write('module,' + ','.join(f'vivado_{x},mapper_{x}' for x in M) + '\n')
            for k, a, b in rows: f.write(k + ',' + ','.join(f'{a[x]},{b[x]}' for x in M) + '\n')

if __name__ == '__main__':
    main()
