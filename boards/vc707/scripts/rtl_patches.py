"""Source rewrites the VC707 open flow applies to its build copy of the RTL.

The z86 CPU is a pinned submodule and the PC peripherals are shared with the
other boards, so nothing here touches the checked-in files: prepare.py copies
them and applies each (file, old, new) below, requiring `old` to occur exactly
once. Every entry is the same logic written a way the Verilator synthesis
mapper (jrrk2/verilator, branch synthesis) accepts; the reason is given with it.
"""

# (path relative to the build copy, old text, new text)
PATCHES = []


def patch(path, old, new):
    PATCHES.append((path, old, new))


# ---------------------------------------------------------------- no UltraRAM on Virtex-7
# The L2's data array asks for UltraRAM, which 7-series parts do not have.
patch('z86/rtl/memory/l2_cache.sv',
      'sdp_ram #(.WIDTH(128), .ADDR_BITS(SET_BITS + 2), .STYLE("ultra")) data_ram (',
      'sdp_ram #(.WIDTH(128), .ADDR_BITS(SET_BITS + 2), .STYLE("block")) data_ram (')

# ---------------------------------------------------------------- simulation-only checks
# Two concurrent assertions with a disable condition of more than one signal:
# the mapper turns their sampling into an always block it cannot clock.
patch('z86/rtl/z86.sv',
      """    assert property (
        @(posedge clk) disable iff (!reset_n || init_valid) i_req_valid && !i_req_ready |=> i_req_valid && $stable(
        {i_req_addr, i_req_id}
    ));
    assert property (
        @(posedge clk) disable iff (!reset_n || init_valid) d_req_valid && !d_req_ready |=> d_req_valid && $stable(
        {d_req_addr, d_req_id, d_req_data, d_req_be, d_req_write, d_req_bypass, d_req_io, d_req_wide, d_req_alloc}
    ));
""",
      """`ifndef SYNTHESIS
    assert property (
        @(posedge clk) disable iff (!reset_n || init_valid) i_req_valid && !i_req_ready |=> i_req_valid && $stable(
        {i_req_addr, i_req_id}
    ));
    assert property (
        @(posedge clk) disable iff (!reset_n || init_valid) d_req_valid && !d_req_ready |=> d_req_valid && $stable(
        {d_req_addr, d_req_id, d_req_data, d_req_be, d_req_write, d_req_bypass, d_req_io, d_req_wide, d_req_alloc}
    ));
`endif
""")

# ---------------------------------------------------------------- one bit of one array element
# A write to array[i][j] with both i and j variable is a decoder over the
# elements and their bits; the mapper wants the bit position constant, so the
# decoder is written out as loops.
patch('z86/rtl/fetch/l1_icache.sv',
      'valid[fill_set][victim] <= 1;',
      'for (int w = 0; w < WAYS; w++) if (victim == WAY_BITS\'(w)) valid[fill_set][w] <= 1;')
patch('z86/rtl/memory/l2_cache.sv',
      "m_beat_got[beat_owner][beat_index] <= 1'b1;",
      "for (int b = 0; b < 4; b++) if (beat_index == 2'(b)) m_beat_got[beat_owner][b] <= 1'b1;")
patch('z86/rtl/memory/dtlb.sv',
      '''                valid_4k_q[fill_4k_way][fill_linear[15:12]]  <= 1'b1;
                global_4k_q[fill_4k_way][fill_linear[15:12]] <= fill_g;
''',
      '''                for (int b = 0; b < 16; b++) if (fill_linear[15:12] == 4'(b)) begin
                    valid_4k_q[fill_4k_way][b]  <= 1'b1;
                    global_4k_q[fill_4k_way][b] <= fill_g;
                end
''')
patch('z86/rtl/fetch/itlb.sv',
      '''                valid_4k_q[fill_4k_way][fill_linear[15:12]]  <= 1'b1;
                global_4k_q[fill_4k_way][fill_linear[15:12]] <= fill_g;
''',
      '''                for (int b = 0; b < 16; b++) if (fill_linear[15:12] == 4'(b)) begin
                    valid_4k_q[fill_4k_way][b]  <= 1'b1;
                    global_4k_q[fill_4k_way][b] <= fill_g;
                end
''')

patch('z86/rtl/issue/id_input_buffer.sv',
      "next_pat[t_way][spec_arch_bhr_q[t_way] * 2 +: 2] = spec_sat2(old_st, predictor_taken);",
      "for (int b = 0; b < 16; b++) if (spec_arch_bhr_q[t_way] == 4'(b))\n"
      "                        next_pat[t_way][b * 2 +: 2] = spec_sat2(old_st, predictor_taken);")
# The same for a blocking write in always_comb, where the element is chosen by
# an expression: every element is named so each keeps the default it was given.
patch('z86/rtl/out_of_order/rs_ready.sv',
      "U_SEG: rs_age_poll[is_agu_segment_op(rs_entries[j].u.kind, rs_entries[j].u.op) ? PORT_P2 : PORT_P0][j] = 1;",
      "U_SEG: if (is_agu_segment_op(rs_entries[j].u.kind, rs_entries[j].u.op)) rs_age_poll[PORT_P2][j] = 1;\n"
      "                           else rs_age_poll[PORT_P0][j] = 1;")
patch('z86/rtl/out_of_order/rs_ready.sv',
      "default: rs_age_poll[(!SINGLE_ALU && rs_entries[j].port1) ? PORT_P1 : PORT_P0][j] = 1;",
      "default: if (!SINGLE_ALU && rs_entries[j].port1) rs_age_poll[PORT_P1][j] = 1;\n"
      "                             else rs_age_poll[PORT_P0][j] = 1;")

# ---------------------------------------------------------------- dual-clock RAM model
# dpram_difclk's behavioural model registers port B's address and reads the
# array through it, and can write from either clock. Neither is a block RAM to
# the mapper (the four 64 KiB VGA planes became 32768 LUT RAMs). No user writes
# through port B, so it is a read port with a registered output: the timing of
# the XPM memory the Zynq boards use in its place (one clock of latency, the
# output held while the port is not enabled).
# system.sv runs the VGA on the system clock (clk_vga = clk_sys), and a block RAM
# the mapper infers has one clock, so both ports are clocked by clk_a.
patch('pc_rtl/common/dpram.v',
      """    reg [DATW-1:0] q_a_r;
    reg [ADRW-1:0] address_b_r;
    assign q_a = q_a_r;
    assign q_b = mem[address_b_r];
""",
      """    reg [DATW-1:0] q_a_r, q_b_r;
    assign q_a = q_a_r;
    assign q_b = q_b_r;
""")
patch('pc_rtl/common/dpram.v',
      """    // PORT B
    always @(posedge clk_b) 
        if (wren_b_i) 
            mem[address_b] <= data_b;

    always @(posedge clk_b)
        if (enable_b_i)
            address_b_r <= address_b;
""",
      """    // PORT B (read only; on port A's clock, which is the clock system.sv gives both)
    always @(posedge clk_a)
        if (enable_b_i)
            q_b_r <= mem[address_b];
""")


# ---------------------------------------------------------------- inputs left open
# Unused DMA channels have nothing on their request and data inputs. Vendor
# tools read an open input as 0; the mapper stops on a net with no driver.
patch('pc_rtl/system.sv',
      """	.dma_5_writedata   (dma_sb_writedata)
);
""",
      """	.dma_5_writedata   (dma_sb_writedata),

	.dma_0_req         (1'b0),
	.dma_0_writedata   (8'd0),
	.dma_3_req         (1'b0),
	.dma_3_writedata   (8'd0),
	.dma_6_req         (1'b0),
	.dma_6_writedata   (16'd0),
	.dma_7_req         (1'b0),
	.dma_7_writedata   (16'd0)
);
""")
patch('pc_rtl/soc/dma.v',
      """	.ch1_req(dma_5_req),
	.ch1_ack(dma_5_ack),
""",
      """	.ch0_req(1'b0),
	.ch0_writedata(16'd0),

	.ch1_req(dma_5_req),
	.ch1_ack(dma_5_ack),
""")

patch('pc_rtl/soc/vga.v',
      """	.address_b      (pel_after_panning[3:0]),
	.q_b            (pel_palette)
""",
      """	.address_b      (pel_after_panning[3:0]),
	.data_b         (6'd0),
	.wren_b         (1'b0),
	.q_b            (pel_palette)
""")
patch('pc_rtl/soc/vga.v',
      """	.address_b      (pel_dac_index),
	.q_b            (dac_color)
""",
      """	.address_b      (pel_dac_index),
	.data_b         (18'd0),
	.wren_b         (1'b0),
	.q_b            (dac_color)
""")
patch('pc_rtl/soc/sound/sound.v', "	.clk_dac(),\n", "	.clk_dac(1'b0),\n")
# IRQ 9 has no source of its own (it is IRQ 2's cascade input ORed with nothing).
patch('pc_rtl/system.sv',
      "	interrupt[9]  = irq_9 | irq_2;\n",
      "	interrupt[9]  = irq_2;\n")

# ---------------------------------------------------------------- reserved module names
# The mapper keeps the names memory_* for its own memory primitives and reads a
# module of that name as one, so its outputs drive nothing. (identifier, new name),
# replaced as whole words in the files listed.
RENAMES = [
    (('z86/rtl/memory/memory_access.sv', 'z86/rtl/memory/mob.sv'), 'memory_access', 'mob_access'),
    (('z86/rtl/memory/memory_retry.sv', 'z86/rtl/memory/mob.sv'), 'memory_retry', 'mob_retry'),
]


# ---------------------------------------------------------------- Vivado from RTL
# Further rewrites for `make vivado-rtl` only (scripts/vivado_rtl.tcl): constructs the
# Vivado release to hand (2021.1) does not take. Upstream builds z86 with 2024.2.
VIVADO_PATCHES = [
    # a defparam after the instance it names is not found
    ('pc_rtl/system.sv',
     """uart_tx_V2 mpu_uart_tx_i
(
""",
     """uart_tx_V2 #(.clk_freq(SYS_FREQ), .uart_freq(31250)) mpu_uart_tx_i
(
"""),
    ('pc_rtl/system.sv',
     """defparam mpu_uart_tx_i.clk_freq  = SYS_FREQ;
defparam mpu_uart_tx_i.uart_freq = 31250;
""",
     ""),
]


# $countones of a signal is "not constant" to 2021.1's synthesis: every use becomes a call of
# this function (the argument widened to 128 bits, more than any use has).
VIVADO_POPCOUNT_PKG = """// Written by boards/vc707/scripts/prepare.py --vivado: $countones for Vivado 2021.1.
package z86_vivado_pkg;
    function automatic int popcount(input logic [127:0] v);
        int n;
        n = 0;
        for (int i = 0; i < 128; i++) n = n + int'(v[i]);
        return n;
    endfunction
endpackage
"""


def replace_countones(text):
    out, pos = [], 0
    while True:
        i = text.find('$countones(', pos)
        if i < 0:
            out.append(text[pos:])
            return ''.join(out)
        j, depth = i + len('$countones('), 1
        while depth:
            depth += {'(': 1, ')': -1}.get(text[j], 0)
            j += 1
        out.append(text[pos:i] + "z86_vivado_pkg::popcount(128'(" + text[i + len('$countones('):j - 1] + '))')
        pos = j


def apply(root, vivado=False):
    """Apply every patch under `root`; raise if one no longer matches."""
    from pathlib import Path
    for path, old, new in PATCHES + (VIVADO_PATCHES if vivado else []):
        f = Path(root) / path
        text = f.read_text()
        n = text.count(old)
        if n != 1:
            raise SystemExit(f'{path}: patch target found {n} times, expected once:\n{old}')
        f.write_text(text.replace(old, new))
    if vivado:
        (Path(root) / 'z86/rtl/z86_vivado_pkg.sv').write_text(VIVADO_POPCOUNT_PKG)
        for f in (Path(root) / 'z86/rtl').rglob('*.sv'):
            if f.name != 'z86_vivado_pkg.sv':
                f.write_text(replace_countones(f.read_text()))
    import re
    for paths, old, new in RENAMES:
        for path in paths:
            f = Path(root) / path
            text, n = re.subn(rf'\b{old}\b', new, f.read_text())
            if not n:
                raise SystemExit(f'{path}: nothing named {old}')
            f.write_text(text)
