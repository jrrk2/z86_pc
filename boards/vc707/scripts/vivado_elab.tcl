# z86_vc707 elaborated by Vivado (synth_design -rtl): the design as generic RTL cells (RTL_ADD,
# RTL_MUX, RTL_REG ...), before any mapping, with every cell written out for a comparison with
# the mapper's own architecture-independent netlist (scripts/cmp_rtl.py).
#   vivado -mode batch -source vivado_elab.tcl -tclargs <run dir> <legend64 dir> <defines> <system clock period ns> <rom dir>
# Writes elab_cells.txt in the directory Vivado is started in:
#   H <instance path> <module>                      a hierarchical instance
#   P <instance path> <cell type> <outputs> <inputs>  a primitive and its pin counts (bits)
lassign $argv run legend defines period romdir
set part xc7vx485tffg1761-2
set out [pwd]

set f [open $run/sources.f]; set files [split [string trim [read $f]] \n]; close $f
foreach n {legend_uart16550.sv legend_flash.sv litedram_line_adapter.sv legend_eth.sv legend_sgmii.sv} { lappend files $legend/fpga/rtl/$n }
# the SGMII PHY and the MAC under legend_sgmii (ETHMIN_DIR), and the LiteDRAM core (LITEDRAM_CORE): the Makefile's
set ethmin $::env(ETHMIN_DIR)
foreach n {liteeth_sgmii_phy.v eth_mac_1g.sv axis_gmii_rx.sv rgmii_lfsr.sv} { lappend files $ethmin/$n }
lappend files $legend/fpga/third_party/verilog-ethernet/axis_gmii_tx.sv
lappend files $::env(LITEDRAM_CORE)
foreach n $files {
    if {[file extension $n] eq ".sv"} { read_verilog -sv $n } else { read_verilog -sv $n }
}

set defs [list SYNTHESIS Z86_HARDWARE Z86_L2 "Z86_MICROCODE_DIR=\"$run/src/z86/.build/microcode-rtl\""]
foreach d $defines { lappend defs $d }
set div [expr {$period}]
synth_design -rtl -rtl_skip_mlo -name rtl_1 -top z86_vc707 -part $part -include_dirs [list $run/src/pc_rtl $run/src/sdhost] -verilog_define $defs \
    -generic SYS_DIV=[format %.3f $div] -generic CLK_HZ=[expr {int(1e9 / $period + 0.5)}] \
    -generic BUILD_ID=32'h[format %08x [expr {[clock seconds] & 0xffff}]] \
    -generic "ROM_LO_HEX=\"$romdir/rom_lo.hex\"" -generic "ROM_HI_HEX=\"$romdir/rom_hi.hex\"" \
    -generic "BMC_HEX=\"$romdir/bmc.hex\""
puts "RESULT elaboration done"
set fo [open $out/elab_cells.txt w]
foreach c [get_cells -hierarchical -filter {IS_PRIMITIVE == 0}] {
    puts $fo "H [get_property NAME $c] [get_property REF_NAME $c]"
}
set n 0
foreach c [get_cells -hierarchical -filter {IS_PRIMITIVE == 1}] {
    set no [llength [get_pins -quiet -of_objects $c -filter {DIRECTION == OUT}]]
    set ni [llength [get_pins -quiet -of_objects $c -filter {DIRECTION == IN}]]
    puts $fo "P [get_property NAME $c] [get_property REF_NAME $c] $no $ni"
    incr n
}
close $fo
puts "RESULT $n primitive cells written"
