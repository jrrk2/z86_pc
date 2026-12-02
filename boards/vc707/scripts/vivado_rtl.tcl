# z86_vc707 from RTL with Vivado: synthesis, place and route of the same sources the open flow
# maps (the build copy of scripts/prepare.py --vivado), for a reference to hold the mapper's
# netlist and nextpnr's result against.
#   vivado -mode batch -source vivado_rtl.tcl -tclargs <run dir> <legend64 dir> <defines> <system clock period ns> <rom dir> [synth]
# <run dir> holds sources.f and src/; reports and checkpoints are written to the directory
# Vivado is started in. `synth` stops after synthesis.
lassign $argv run legend defines period romdir stop
set part xc7vx485tffg1761-2
set out [pwd]

set f [open $run/sources.f]; set files [split [string trim [read $f]] \n]; close $f
foreach n {legend_uart16550.sv legend_flash.sv litedram_line_adapter.sv legend_eth.sv legend_sgmii.sv} { lappend files $legend/fpga/rtl/$n }
# the SGMII PHY and the MAC under legend_sgmii: synthgui's vc707_ethmin sources, as legend64 takes them
set ethmin [expr {[info exists ::env(SYNTHGUI_DIR)] ? $::env(SYNTHGUI_DIR) : "$::env(HOME)/synthgui"}]/projects/vc707_ethmin-src
foreach n {liteeth_sgmii_phy.v eth_mac_1g.sv axis_gmii_rx.sv rgmii_lfsr.sv} { lappend files $ethmin/$n }
lappend files $legend/fpga/third_party/verilog-ethernet/axis_gmii_tx.sv
lappend files $legend/build/synthgui/litedram_core_open.v
foreach n $files {
    if {[file extension $n] eq ".sv"} { read_verilog -sv $n } else { read_verilog -sv $n }
}

# pins from the open flow's XDC; clocks as in vivado_netlist.tcl, applied after synthesis
set fi [open $run/z86_vc707_open.xdc r]; set fo [open $out/pins.xdc w]
while {[gets $fi line] >= 0} {
    if {[string match "set_property *get_ports*" $line] || [string match "set_property *current_design*" $line]} {
        puts $fo $line
    }
}
close $fi; close $fo

set defs [list SYNTHESIS Z86_HARDWARE Z86_L2 "Z86_MICROCODE_DIR=\"$run/src/z86/.build/microcode-rtl\""]
foreach d $defines { lappend defs $d }
set div [expr {$period}]
synth_design -top z86_vc707 -part $part -include_dirs [list $run/src/pc_rtl $run/src/sdhost] -verilog_define $defs \
    -generic SYS_DIV=[format %.3f $div] -generic CLK_HZ=[expr {int(1e9 / $period + 0.5)}] \
    -generic BUILD_ID=32'h[format %08x [expr {[clock seconds] & 0xffff}]] \
    -generic "ROM_LO_HEX=\"$romdir/rom_lo.hex\"" -generic "ROM_HI_HEX=\"$romdir/rom_hi.hex\"" \
    -generic "BMC_HEX=\"$romdir/bmc.hex\""
write_checkpoint -force $out/synth.dcp
report_utilization -file $out/util_synth.rpt
report_utilization -hierarchical -hierarchical_depth 5 -file $out/util_synth_hier.rpt
puts "RESULT synthesis done"
if {$stop eq "synth"} { exit }

read_xdc $out/pins.xdc
set_property INTERNAL_VREF 0.75 [get_iobanks 37]
set_property INTERNAL_VREF 0.75 [get_iobanks 38]
set_property INTERNAL_VREF 0.75 [get_iobanks 39]
set_property DCI_CASCADE {37 38} [get_iobanks 39]
create_clock -name sys_clk_p -period 5.0 [get_ports sys_clk_p]
set mmcm [get_cells -hierarchical -filter {NAME =~ *u_mmcm && REF_NAME =~ MMCME2*}]
set core_clks [get_clocks -of_objects [get_pins -of_objects $mmcm -filter {REF_PIN_NAME =~ CLKOUT* || REF_PIN_NAME == CLKFBOUT}]]
set mem_clks {}
foreach c [get_clocks -include_generated_clocks sys_clk_p] {
    if {[lsearch -exact $core_clks $c] < 0} {lappend mem_clks $c}
}
# Ethernet (legend64's constraints): the reference, and the transceiver's 62.5 MHz output clocks
# from which the PHY's MMCMs make the 125 MHz GMII clocks; all unrelated to the other two groups
create_clock -period 8.000 -name sgmii_refclk [get_ports sgmii_refclk_p]
create_clock -period 16.000 -name eth_txout [get_pins u_eth/i_phy/GTXE2_CHANNEL/TXOUTCLK]
create_clock -period 16.000 -name eth_rxout [get_pins u_eth/i_phy/GTXE2_CHANNEL/RXOUTCLK]
set_clock_groups -asynchronous -group $mem_clks -group $core_clks \
    -group [get_clocks -include_generated_clocks eth_txout] -group [get_clocks -include_generated_clocks eth_rxout] \
    -group [get_clocks sgmii_refclk]
# SD card: the registers on its lines in the pads; its clock is a quarter of the system clock or
# slower and data changes half a card clock from the edge that takes it
set_property IOB TRUE [get_ports {sdio_clk sdio_cmd sdio_dat[*]}]
set_false_path -to [get_ports {sdio_clk sdio_cmd sdio_dat[*] eth_rst_n HDMI_SPDIF IIC_MUX_RESET_B}]
set_false_path -from [get_ports {sdio_cmd sdio_dat[*]}]
set_false_path -to [get_ports {LED[*] UART_TX bpi_addr[*] bpi_dq[*] bpi_ce_n bpi_oe_n bpi_we_n bpi_adv_n}]
set_false_path -from [get_ports {GPIO_DIP_SW[*] GPIO_SW[*] UART_RX sys_rst bpi_dq[*]}]

opt_design
place_design
phys_opt_design
route_design
write_checkpoint -force $out/route.dcp
report_timing_summary -file $out/timing.rpt -max_paths 5
foreach c $core_clks {
    set p [get_timing_paths -quiet -setup -group $c -max_paths 1]
    if {$p ne {}} { puts "RESULT clock $c period [get_property PERIOD $c] slack [get_property SLACK $p] levels [get_property LOGIC_LEVELS $p] from [get_property STARTPOINT_PIN $p] to [get_property ENDPOINT_PIN $p]" }
}
report_utilization -file $out/util.rpt
report_drc -file $out/drc.rpt
puts "RESULT WNS=[get_property SLACK [get_timing_paths -max_paths 1 -setup]] WHS=[get_property SLACK [get_timing_paths -max_paths 1 -hold]]"
write_bitstream -force $out/z86_vc707.bit
puts "RESULT bitstream written"
