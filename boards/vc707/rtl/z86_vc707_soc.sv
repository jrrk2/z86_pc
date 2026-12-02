// z86_vc707_soc: the z86 PC with the VC707's memory and devices; everything here runs on the
// system clock. The board top (z86_vc707) adds the DDR3 controller, the clocks and the pads;
// the testbench (tb/tb_z86_vc707_soc.sv) puts a memory model on the line port instead.
//
// There is no host processor on this board, so what z86-run does on the Zynq boards is done
// here by the PC itself:
//   - the ROM window is block RAM preloaded with the BIOS images and a boot monitor
//     (z86_vc707_mem); system.sv's boot loader copies it onto itself and releases the CPU
//   - the reset vector enters the monitor (sw/), which initialises the DDR3 through LiteDRAM's
//     control registers, reached by I/O ports (z86_vc707_io), and then starts the BIOS
//   - COM1 is legend64's 16550 on the board's USB UART; the BIOS's debug port (0x402) can be
//     sent to the same pin instead (uart_bios)
//   - a keyboard that answers the BIOS's self-test stands on the PS/2 port; there are no
//     disks, and the VGA is not brought out
module z86_vc707_soc #(
    parameter int unsigned CLK_HZ   = 25_000_000,
    parameter int unsigned BAUD     = 115_200,
    parameter logic [31:0] BUILD_ID = 32'h0,
    parameter              ROM_LO_HEX = "rom_lo.hex",   // the ROM window image (scripts/mkrom.py)
    parameter              ROM_HI_HEX = "rom_hi.hex",
    parameter              BMC_HEX  = "bmc.hex",     // the board controller's program (bmc/)
    parameter bit          SIM      = 1'b0,
    parameter bit          UART_WAIT_MEASURED = 1'b0,
    // 0/1/2: 16/32/64 MiB shown to software. Not 3 (128 MiB): the monitor's data is in the
    // last 256 KiB below z86's 128 MiB cacheable limit (z86_vc707_mem).
    parameter logic [1:0]  RAM_SIZE = 2'd2
) (
    input  logic         clk,
    input  logic         rst,          // synchronous
    input  logic [31:0]  clk_meas_hz,  // this clock's frequency as measured, 0 until known

    // DDR3 line port and controller registers (legend64's litedram_line_adapter)
    output logic         mem_req,
    output logic         mem_we,
    output logic [23:0]  mem_addr,
    output logic [511:0] mem_wdata,
    input  logic         mem_ack,
    input  logic [511:0] mem_rdata,
    output logic         dcsr_req,
    output logic         dcsr_we,
    output logic [13:0]  dcsr_addr,
    output logic [31:0]  dcsr_wdata,
    input  logic         dcsr_ack,
    input  logic [31:0]  dcsr_rdata,
    output logic         ddr_ready,

    output logic         uart_tx,
    input  logic         uart_rx,
    input  logic         uart_bios,    // 1: the pin carries the BIOS debug port, not COM1
    output logic [7:0]   led,          // from software (board register)
    input  logic [7:0]   dip,
    input  logic [4:0]   btn,

    output logic [23:0]  fl_addr,
    input  logic [15:0]  fl_dq_i,
    output logic [15:0]  fl_dq_o,
    output logic         fl_dq_t,
    output logic         fl_ce_n,
    output logic         fl_oe_n,
    output logic         fl_we_n,
    output logic         fl_adv_n,

    // progress, for LEDs and the testbench
    output logic [2:0]   boot_stage,
    output logic         bios_loaded,
    output logic         first_instruction,
    output logic [7:0]   post_code,
    output logic         post_write,
    output logic [15:0]  cpu_cs,
    output logic [31:0]  cpu_eip,
    output logic [7:0]   bios_dbg_byte,
    output logic         bios_dbg_we,

    // the VGA picture, a pixel a clock (see z86_vc707_hdmi)
    // SD card slot: lowRISC's SD host (sd_periph), its pads' buffers in the top level
    output logic         sd_clk_o, sd_clk_oe, sd_cmd_o, sd_cmd_oe, sd_dat_oe,
    output logic [3:0]   sd_dat_o,
    input  logic         sd_cmd_i,
    input  logic [3:0]   sd_dat_i,

    // Ethernet: the byte streams of legend_sgmii's MAC, each on its own clock (z86_vc707_ne2000)
    input  logic         eth_rx_clk, eth_rx_rst,
    input  logic [7:0]   eth_rx_tdata,
    input  logic         eth_rx_tvalid, eth_rx_tlast, eth_rx_tuser,
    input  logic         eth_tx_clk, eth_tx_rst,
    output logic [7:0]   eth_tx_tdata,
    output logic         eth_tx_tvalid, eth_tx_tlast,
    input  logic         eth_tx_tready,
    input  logic [15:0]  eth_status,

    output logic [7:0]   vid_r, vid_g, vid_b,
    output logic         vid_hsync, vid_vsync, vid_de
);
  // ------------------------------------------------------------------ the PC
  logic [31:0]  mem0_addr, mem0_din, mem0_dout;
  logic [3:0]   mem0_be;
  logic         mem0_line_read, mem0_valid, mem0_write, mem0_ready, mem0_resp_valid;
  logic [127:0] mem0_line_dout;
  logic         mem0_line_resp_valid;
  logic [31:0]  mem1_addr, mem1_din, mem1_dout;
  logic [3:0]   mem1_be;
  logic         mem1_valid, mem1_write, mem1_ready, mem1_resp_valid;
  logic [28:0]  aux_addr;
  logic [63:0]  aux_din, aux_dout;
  logic [7:0]   aux_be;
  logic         aux_rd, aux_we, aux_busy, aux_dout_ready;

  logic         coh_available, coh_valid, coh_ready, coh_write, coh_response_valid, memory_idle;
  logic [31:0]  coh_address;
  logic [2:0]   coh_size;
  logic [127:0] coh_data, coh_response_data;
  logic [15:0]  coh_mask;

  logic [39:0]  awaddr, araddr;
  logic [7:0]   awlen, arlen;
  logic         awvalid, awready, wlast, wvalid, wready, bvalid, bready;
  logic         arvalid, arready, rlast, rvalid, rready;
  logic [127:0] wdata, rdata;
  logic [15:0]  wstrb;
  logic [1:0]   bresp, rresp;

  logic [15:0]  io_address;
  logic         io_read, io_write, io_cs, irq_com1;
  logic [7:0]   io_writedata, io_readdata;

  logic         ps2_kbd_clk, ps2_kbd_dat, ps2_kbd_clk_fb, ps2_kbd_dat_fb;

  system #(
      .SYS_FREQ(CLK_HZ),
      .DCACHE_SET_BITS(7),
      .ICACHE_SET_BITS(7),
      .ENABLE_X87(1'b1),
      .ENABLE_CMS(1'b0),
      .VGA_USE_URAM(1'b0),
      .VGA_ONDEMAND_SCANOUT(1'b0)
  ) pc (
      .clk_sys(clk),
      .reset(rst),
      .hps_apply_reset(1'b0),
      .clock_rate(28'(CLK_HZ)),
      .floppy_wp(2'b00),
      .joystick_dis(2'b11),
      .joystick_dig_1(14'd0),
      .joystick_dig_2(14'd0),
      .joystick_ana_1(16'd0),
      .joystick_ana_2(16'd0),
      .joystick_mode(2'd0),
      .joystick_timed(2'd0),
      .fdd_request(),
      .ide0_request(ide0_request),
      .ide1_request(ide1_request),
      .mgmt_address(mgmt_address),
      .mgmt_read(mgmt_read),
      .mgmt_readdata(mgmt_readdata),
      .mgmt_write(mgmt_write),
      .mgmt_writedata(mgmt_writedata),

      .z86_memory_reset_n(!rst),
      .z86_memory_base(40'd0),
      .z86_cache_invalidate(rst),
      .z86_cache_ready(),
      .z86_memory_idle(memory_idle),
      .z86_coherent_available(coh_available),
      .z86_coherent_valid(coh_valid),
      .z86_coherent_ready(coh_ready),
      .z86_coherent_write(coh_write),
      .z86_coherent_address(coh_address),
      .z86_coherent_size(coh_size),
      .z86_coherent_data(coh_data),
      .z86_coherent_mask(coh_mask),
      .z86_coherent_response_valid(coh_response_valid),
      .z86_coherent_response_data(coh_response_data),
      .z86_l2_hits(),
      .z86_l2_misses(),
      .z86_l2_fill_beats(),
      .z86_l2_read_beats(),
      .z86_l2_errors(),
      .z86_bus_debug(),
      .z86_m_axi_awid(),
      .z86_m_axi_awaddr(awaddr),
      .z86_m_axi_awlen(awlen),
      .z86_m_axi_awsize(),
      .z86_m_axi_awburst(),
      .z86_m_axi_awlock(),
      .z86_m_axi_awcache(),
      .z86_m_axi_awprot(),
      .z86_m_axi_awqos(),
      .z86_m_axi_awvalid(awvalid),
      .z86_m_axi_awready(awready),
      .z86_m_axi_wdata(wdata),
      .z86_m_axi_wstrb(wstrb),
      .z86_m_axi_wlast(wlast),
      .z86_m_axi_wvalid(wvalid),
      .z86_m_axi_wready(wready),
      .z86_m_axi_bid(1'b0),
      .z86_m_axi_bresp(bresp),
      .z86_m_axi_bvalid(bvalid),
      .z86_m_axi_bready(bready),
      .z86_m_axi_arid(),
      .z86_m_axi_araddr(araddr),
      .z86_m_axi_arlen(arlen),
      .z86_m_axi_arsize(),
      .z86_m_axi_arburst(),
      .z86_m_axi_arlock(),
      .z86_m_axi_arcache(),
      .z86_m_axi_arprot(),
      .z86_m_axi_arqos(),
      .z86_m_axi_arvalid(arvalid),
      .z86_m_axi_arready(arready),
      .z86_m_axi_rid(1'b0),
      .z86_m_axi_rdata(rdata),
      .z86_m_axi_rresp(rresp),
      .z86_m_axi_rlast(rlast),
      .z86_m_axi_rvalid(rvalid),
      .z86_m_axi_rready(rready),
      .ext_io_address(io_address),
      .ext_io_read(io_read),
      .ext_io_write(io_write),
      .ext_io_writedata(io_writedata),
      .ext_io_cs(io_cs || ne_cs),
      .ext_io_readdata(ne_cs ? ne_rd : io_readdata),
      .ext_irq_3(ne_irq),
      .ext_irq_4(irq_com1),
      .ext_mem_busy(1'b0),
      .ext_mem0_addr(mem0_addr),
      .ext_mem0_din(mem0_din),
      .ext_mem0_dout(mem0_dout),
      .ext_mem0_resp_valid(mem0_resp_valid),
      .ext_mem0_line_dout(mem0_line_dout),
      .ext_mem0_line_resp_valid(mem0_line_resp_valid),
      .ext_mem0_be(mem0_be),
      .ext_mem0_burstcount(),
      .ext_mem0_line_read(mem0_line_read),
      .ext_mem0_ready(mem0_ready),
      .ext_mem0_valid(mem0_valid),
      .ext_mem0_write(mem0_write),
      .ext_mem1_addr(mem1_addr),
      .ext_mem1_din(mem1_din),
      .ext_mem1_dout(mem1_dout),
      .ext_mem1_resp_valid(mem1_resp_valid),
      .ext_mem1_be(mem1_be),
      .ext_mem1_burstcount(),
      .ext_mem1_ready(mem1_ready),
      .ext_mem1_valid(mem1_valid),
      .ext_mem1_write(mem1_write),

      .ddram_busy(aux_busy),
      .ddram_burstcnt(),
      .ddram_addr(aux_addr),
      .ddram_dout(aux_dout),
      .ddram_dout_ready(aux_dout_ready),
      .ddram_rd(aux_rd),
      .ddram_din(aux_din),
      .ddram_be(aux_be),
      .ddram_we(aux_we),

      .ioctl_download(1'b0),
      .ioctl_index(16'd0),
      .ioctl_wr(1'b0),
      .ioctl_addr(27'd0),
      .ioctl_dout(16'd0),
      .img_mounted(1'b0),
      .img_readonly(1'b0),
      .img_size(64'd0),
      .img_ack(1'b0),
      .img_buff_din(16'd0),
      .ps2_mouseclk_in(1'b1),
      .ps2_mousedat_in(1'b1),
      .ps2_mouseclk_out(),
      .ps2_mousedat_out(),
      .ps2_kbclk_in(ps2_kbd_clk),
      .ps2_kbdat_in(ps2_kbd_dat),
      .ps2_kbclk_out(ps2_kbd_clk_fb),
      .ps2_kbdat_out(ps2_kbd_dat_fb),
      .mouse_data(8'd0),
      .mouse_data_valid(1'b0),
      .mouse_host_cmd_clear(1'b0),
      .dbg_uart_byte(bios_dbg_byte),
      .dbg_uart_we(bios_dbg_we),
      .bootcfg(6'd0),
      .ram_size(RAM_SIZE),
      .uma_ram(1'b0),
      .cpu_speed_osd(2'd0),
      .video_f60(1'b0),
      .video_r(vid_r), .video_g(vid_g), .video_b(vid_b),
      .video_hsync(vid_hsync), .video_vsync(vid_vsync), .video_blank_n(vid_de),
      .video_border(1'b0),
      .video_scanline_req(1'b0),
      .video_scanline_frame_start(1'b0),
      .video_scanline_y(11'd0),
      .clk_audio(clk),
      .sound_fm_mode(1'b1),
      .sound_cms_en(1'b0),

      .debug_boot_stage(boot_stage),
      .debug_bios_loaded(bios_loaded),
      .debug_first_instruction(first_instruction),
      .debug_post_code(post_code),
      .debug_post_write(post_write),
      .cpu_cs(cpu_cs),
      .cpu_eip(cpu_eip),
      .dbg_sel(5'd0)
  );

  pc_memory memory (
      .aclk(clk), .aresetn(!rst),
      .mem0_valid, .mem0_write, .mem0_addr, .mem0_din, .mem0_be, .mem0_line_read, .mem0_ready,
      .mem0_dout, .mem0_resp_valid, .mem0_line_dout, .mem0_line_resp_valid,
      .mem1_valid, .mem1_write, .mem1_addr, .mem1_din, .mem1_be,
      .mem1_ready, .mem1_dout, .mem1_resp_valid,
      .aux_rd, .aux_we, .aux_addr, .aux_din, .aux_be, .aux_busy, .aux_dout, .aux_dout_ready,
      .request_count(), .stall_cycle_count(),
      .coherent_available(coh_available), .coherent_valid(coh_valid),
      .coherent_ready(coh_ready), .coherent_write(coh_write),
      .coherent_address(coh_address), .coherent_size(coh_size),
      .coherent_data(coh_data), .coherent_mask(coh_mask),
      .coherent_response_valid(coh_response_valid),
      .coherent_response_data(coh_response_data),
      .memory_idle(memory_idle)
  );

  // ------------------------------------------------------------------ memory
  z86_vc707_mem #(.ROM_LO_HEX(ROM_LO_HEX), .ROM_HI_HEX(ROM_HI_HEX)) u_mem (
      .clk, .rst, .ddr_ready,
      .s_axi_awaddr(awaddr), .s_axi_awlen(awlen), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
      .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wlast(wlast), .s_axi_wvalid(wvalid),
      .s_axi_wready(wready), .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
      .s_axi_araddr(araddr), .s_axi_arlen(arlen), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
      .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rlast(rlast), .s_axi_rvalid(rvalid),
      .s_axi_rready(rready),
      .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_ack, .mem_rdata
  );

  // ------------------------------------------------------------------ I/O ports
  logic com1_tx;
  z86_vc707_io #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .BUILD_ID(BUILD_ID), .SIM(SIM),
                 .UART_WAIT_MEASURED(UART_WAIT_MEASURED)) u_io (
      .clk, .rst, .clk_meas_hz, .eth_status, .bmc_status,
      .io_address, .io_read, .io_write, .io_writedata, .io_cs, .io_readdata, .irq_com1,
      .uart_tx(com1_tx), .uart_rx, .led, .dip, .btn, .ddr_ready,
      .dcsr_req, .dcsr_we, .dcsr_addr, .dcsr_wdata, .dcsr_ack, .dcsr_rdata,
      .fl_addr, .fl_dq_i, .fl_dq_o, .fl_dq_t, .fl_ce_n, .fl_oe_n, .fl_we_n, .fl_adv_n,
      .sd_req(io_sd_req), .sd_we(), .sd_addr(), .sd_be(), .sd_wdata(), .sd_ack(io_sd_req), .sd_rdata(64'h0)
  );

  // ------------------------------------------------------------------ network card
  // An NE2000 at 0x300, IRQ 3. Its read data is registered in the cycle of the read strobe,
  // like the other devices'.
  logic       ne_cs, ne_irq;
  logic [7:0] ne_q, ne_rd;
  assign ne_cs = io_address[15:5] == 11'(16'h0300 >> 5);
  z86_vc707_ne2000 u_ne2000 (
      .clk, .rst, .sel(ne_cs), .io_read, .io_write, .io_address(io_address[4:0]), .io_writedata,
      .q(ne_q), .irq(ne_irq),
      .mac_rx_clk(eth_rx_clk), .mac_rx_rst(eth_rx_rst), .rx_tdata(eth_rx_tdata), .rx_tvalid(eth_rx_tvalid),
      .rx_tlast(eth_rx_tlast), .rx_tuser(eth_rx_tuser),
      .mac_tx_clk(eth_tx_clk), .mac_tx_rst(eth_tx_rst), .tx_tdata(eth_tx_tdata), .tx_tvalid(eth_tx_tvalid),
      .tx_tlast(eth_tx_tlast), .tx_tready(eth_tx_tready)
  );
  always_ff @(posedge clk) if (io_read && ne_cs) ne_rd <= ne_q;

  // ------------------------------------------------------------------ disk
  // The board controller is the host of the PC's IDE controller, as Linux is on the Zynq
  // boards: it answers the drive's commands over the management bus with the SD card's blocks
  // (lowRISC's SD host as legend64 has it on this board; data through its 4 KiB buffer, its
  // port into main memory not used) and sets up the CMOS memory. The board bridge's SD
  // address range answers at once and reads zero.
  logic        io_sd_req;
  logic [15:0] mgmt_address, mgmt_writedata, mgmt_readdata;
  logic        mgmt_read, mgmt_write;
  logic [2:0]  ide0_request, ide1_request;
  logic [31:0] bmc_status;
  logic [7:0]  bmc_dbg_byte;
  logic        bmc_dbg_we;
  logic        sd_req, sd_we, sd_ack;
  logic [11:0] sd_addr;
  logic [7:0]  sd_be;
  logic [63:0] sd_wdata, sd_rdata;
  z86_vc707_bmc #(.CLK_HZ(CLK_HZ), .FW_HEX(BMC_HEX), .SIM(SIM)) u_bmc (
      .clk, .rst, .mgmt_address, .mgmt_read, .mgmt_write, .mgmt_writedata, .mgmt_readdata,
      .ide0_request, .ide1_request,
      .sd_req, .sd_we, .sd_addr, .sd_be, .sd_wdata, .sd_ack, .sd_rdata,
      .status(bmc_status), .dbg_byte(bmc_dbg_byte), .dbg_we(bmc_dbg_we)
  );
  sd_periph u_sd (
      .clk, .rst, .req(sd_req), .we(sd_we), .addr(sd_addr), .be(sd_be), .wdata(sd_wdata),
      .ack(sd_ack), .rdata(sd_rdata), .irq(), .to_led(),
      .x_req(), .x_we(), .x_addr(), .x_wdata(), .x_be(), .x_gnt(1'b0), .x_rvalid(1'b0), .x_rdata(64'h0),
      .sd_clk_o, .sd_clk_oe, .sd_cmd_o, .sd_cmd_oe, .sd_cmd_i, .sd_dat_o, .sd_dat_oe, .sd_dat_i,
      .sd_detect(1'b0)
  );

  // The BIOS prints its messages on port 0x402 without waiting for anything: a FIFO takes
  // them and a transmitter of its own sends them at the same rate as COM1.
  logic bios_tx;
  z86_vc707_dbgtx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_dbgtx (
      .clk, .rst, .clk_hz(clk_meas_hz), .byte_i(bmc_dbg_we ? bmc_dbg_byte : bios_dbg_byte),
      .we(bios_dbg_we || bmc_dbg_we), .tx(bios_tx)
  );
  assign uart_tx = uart_bios ? bios_tx : com1_tx;

  // ------------------------------------------------------------------ keyboard
  // The PS/2 device model the other boards feed from their host; here a responder answers the
  // commands the BIOS and operating systems send a keyboard, so it is found present.
  localparam int unsigned PS2_HALF = CLK_HZ / 25_000;      // 12.5 kHz PS/2 clock
  logic [$clog2(PS2_HALF)-1:0] ps2_div;
  logic        ps2_clock, kbd_we, kbd_rd;
  logic [7:0]  kbd_wdata;
  logic [8:0]  kbd_host_cmd;
  always_ff @(posedge clk) begin
    if (rst) begin
      ps2_div <= '0; ps2_clock <= 1'b0;
    end else if (ps2_div == $clog2(PS2_HALF)'(PS2_HALF - 1)) begin
      ps2_div <= '0; ps2_clock <= !ps2_clock;
    end else ps2_div <= ps2_div + 1'b1;
  end
  logic       kbd_tx_empty, sc_valid, sc_ready;
  logic [7:0] sc_data;
  z86_ps2_device ps2_keyboard (
      .clk_sys(clk), .reset(rst), .wdata(kbd_wdata), .we(kbd_we), .ps2_clk(ps2_clock),
      .ps2_clk_out(ps2_kbd_clk), .ps2_dat_out(ps2_kbd_dat), .tx_empty(kbd_tx_empty),
      .ps2_clk_in(ps2_kbd_clk_fb), .ps2_dat_in(ps2_kbd_dat_fb),
      .rdata(kbd_host_cmd), .rd(kbd_rd)
  );
  z86_vc707_kbd u_kbd (.clk, .rst, .host_cmd(kbd_host_cmd), .host_rd(kbd_rd), .wdata(kbd_wdata), .we(kbd_we),
                       .sc_valid, .sc_data, .sc_ready);
  // what is typed at the USB UART, as keys (the line is COM1's receiver's too)
  z86_vc707_keys #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_keys (
      .clk, .rst, .rx(uart_rx), .ps2_idle(kbd_tx_empty && !kbd_we), .sc_valid, .sc_data, .sc_ready);
endmodule

// z86_vc707_kbd: answers a PS/2 host's commands as an idle keyboard does: acknowledge (FA) to
// everything, then the self-test result (AA) after a reset and the identity (AB 83) when asked;
// an echo (EE) is echoed.
module z86_vc707_kbd (
    input  logic       clk,
    input  logic       rst,
    input  logic [8:0] host_cmd,     // [8] a byte from the host is waiting
    output logic       host_rd,      // take it
    output logic [7:0] wdata,        // byte to the host
    output logic       we,
    input  logic       sc_valid,     // a key's byte to send when the host asks nothing
    input  logic [7:0] sc_data,
    output logic       sc_ready
);
  typedef enum logic [2:0] {K_IDLE, K_TAKE, K_ACK, K_B1, K_B2} kstate_e;
  kstate_e    state;
  logic [7:0] cmd;
  always_ff @(posedge clk) begin
    host_rd  <= 1'b0;
    we       <= 1'b0;
    sc_ready <= 1'b0;
    if (rst) begin
      state <= K_IDLE; cmd <= '0; wdata <= '0;
    end else begin
      unique case (state)
        K_IDLE: if (host_cmd[8]) begin
          cmd <= host_cmd[7:0]; host_rd <= 1'b1; state <= K_TAKE;
        end else if (sc_valid && !sc_ready) begin
          wdata <= sc_data; we <= 1'b1; sc_ready <= 1'b1;
        end
        K_TAKE: state <= K_ACK;       // the device model drops its flag (and its FIFO) first
        K_ACK: begin
          wdata <= cmd == 8'hee ? 8'hee : 8'hfa; we <= 1'b1;
          state <= (cmd == 8'hff || cmd == 8'hf2) ? K_B1 : K_IDLE;
        end
        K_B1: begin
          wdata <= cmd == 8'hff ? 8'haa : 8'hab; we <= 1'b1;
          state <= cmd == 8'hf2 ? K_B2 : K_IDLE;
        end
        K_B2: begin
          wdata <= 8'h83; we <= 1'b1; state <= K_IDLE;
        end
        default: state <= K_IDLE;
      endcase
    end
  end
endmodule

// z86_vc707_dbgtx: a 512-byte FIFO and an 8N1 transmitter (the same fractional baud divider
// as legend_uart16550, from the clock's measured frequency once it is known).
module z86_vc707_dbgtx #(
    parameter int unsigned CLK_HZ = 25_000_000,
    parameter int unsigned BAUD   = 115_200
) (
    input  logic        clk,
    input  logic        rst,
    input  logic [31:0] clk_hz,
    input  logic [7:0]  byte_i,
    input  logic        we,
    output logic        tx
);
  logic [7:0]  fifo [512];
  logic [8:0]  wp, rp;
  logic [7:0]  q;
  logic        q_valid;
  logic [31:0] hz_q;
  logic [32:0] acc, acc_wrap;
  logic        tick;
  logic [9:0]  sr;
  logic [3:0]  bits;
  assign acc_wrap = acc + 33'(BAUD) - {1'b0, hz_q};
  assign tx       = bits != 4'd0 ? sr[0] : 1'b1;
  always_ff @(posedge clk) begin
    if (we && wp + 9'd1 != rp) fifo[wp] <= byte_i;
    q    <= fifo[rp];
    hz_q <= clk_hz != 32'd0 ? clk_hz : 32'(CLK_HZ);
    if (rst) begin
      wp <= '0; rp <= '0; q_valid <= 1'b0; acc <= '0; tick <= 1'b0; sr <= '1; bits <= '0;
    end else begin
      tick <= !acc_wrap[32];
      acc  <= acc_wrap[32] ? acc + 33'(BAUD) : acc_wrap;
      if (we && wp + 9'd1 != rp) wp <= wp + 9'd1;
      q_valid <= rp != wp && !q_valid && bits == 4'd0;   // q is the word at rp one cycle on
      if (bits == 4'd0) begin
        if (q_valid) begin sr <= {1'b1, q, 1'b0}; bits <= 4'd10; rp <= rp + 9'd1; acc <= '0; end   // a whole start bit
      end else if (tick) begin
        sr <= {1'b1, sr[9:1]}; bits <= bits - 4'd1;
      end
    end
  end
endmodule
