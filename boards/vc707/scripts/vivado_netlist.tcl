# Place and route the mapper's netlist of z86_vc707 with Vivado: the same netlist and pins as the
# open flow, to compare place and route alone and to tell a fault in the mapping from one in
# nextpnr or the bitstream tools. After legend64's synthgui/vivado_netlist.tcl.
#   vivado -mode batch -source vivado_netlist.tcl -tclargs <netlist.edf> <open-flow xdc> <out dir> <system clock period ns> [explore|plain]
# `plain` places and routes and does nothing else, which measures the netlist as the mapper wrote
# it; the default adds opt_design and phys_opt_design; `explore` uses the Explore directives.
lassign $argv edf xdc out period effort
file mkdir $out
set_part xc7vx485tffg1761-2
read_edif $edf
link_design -top z86_vc707 -part xc7vx485tffg1761-2

# Pins, I/O standards and configuration properties come from the open flow's XDC; its clock
# lines are for nextpnr (clocks on nets) and are replaced below.
set fi [open $xdc r]; set fo [open $out/pins.xdc w]
while {[gets $fi line] >= 0} {
    if {[string match "set_property *get_ports*" $line] || [string match "set_property *current_design*" $line]} {
        puts $fo $line
    }
}
close $fi; close $fo
read_xdc $out/pins.xdc
# the DDR3 banks' reference voltage and DCI, which Vivado checks and the open flow does not model
set_property INTERNAL_VREF 0.75 [get_iobanks 37]
set_property INTERNAL_VREF 0.75 [get_iobanks 38]
set_property INTERNAL_VREF 0.75 [get_iobanks 39]
set_property DCI_CASCADE {37 38} [get_iobanks 39]

create_clock -name sys_clk_p -period 5.0 [get_ports sys_clk_p]
# the system clock domain (the outputs of u_mmcm) is asynchronous to the memory controller's
set mmcm [get_cells -hierarchical -filter {NAME =~ *u_mmcm && REF_NAME =~ MMCME2*}]
set core_clks [get_clocks -of_objects [get_pins -of_objects $mmcm -filter {REF_PIN_NAME =~ CLKOUT* || REF_PIN_NAME == CLKFBOUT}]]
set mem_clks {}
foreach c [get_clocks -include_generated_clocks sys_clk_p] {
    if {[lsearch -exact $core_clks $c] < 0} {lappend mem_clks $c}
}
# Ethernet, as in vivado_rtl.tcl, by cell type: the netlist's names are the mapper's
set gt [get_cells -quiet -hierarchical -filter {REF_NAME == GTXE2_CHANNEL}]
set eth_groups {}
if {[llength $gt] == 1} {
    create_clock -period 8.000 -name sgmii_refclk [get_ports sgmii_refclk_p]
    create_clock -period 16.000 -name eth_txout [get_pins -of_objects $gt -filter {REF_PIN_NAME == TXOUTCLK}]
    create_clock -period 16.000 -name eth_rxout [get_pins -of_objects $gt -filter {REF_PIN_NAME == RXOUTCLK}]
    set eth_groups [list -group [get_clocks -include_generated_clocks eth_txout] \
        -group [get_clocks -include_generated_clocks eth_rxout] -group [get_clocks sgmii_refclk]]
}
set_clock_groups -asynchronous -group $mem_clks -group $core_clks {*}$eth_groups
set_false_path -to [get_ports -quiet {sdio_clk sdio_cmd sdio_dat[*] eth_rst_n HDMI_SPDIF IIC_MUX_RESET_B}]
set_false_path -from [get_ports -quiet {sdio_cmd sdio_dat[*]}]
set_false_path -to [get_ports {LED[*] UART_TX bpi_addr[*] bpi_dq[*] bpi_ce_n bpi_oe_n bpi_we_n bpi_adv_n}]
set_false_path -from [get_ports {GPIO_DIP_SW[*] GPIO_SW[*] UART_RX sys_rst bpi_dq[*]}]
puts "system clocks: $core_clks (netlist period $period ns)"

report_utilization -file $out/util_netlist.rpt
if {$effort eq "explore"} {
    opt_design -directive Explore
    place_design -directive ExtraTimingOpt
    phys_opt_design -directive AggressiveExplore
    route_design -directive Explore
    phys_opt_design -directive AggressiveExplore
} elseif {$effort eq "plain"} {
    place_design
    route_design
} else {
    opt_design
    place_design
    phys_opt_design
    route_design
}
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
