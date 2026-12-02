// z86_vc707: the z86 PC on the Xilinx VC707 (xc7vx485tffg1761-2), for the open flow
// (Verilator synthesis mapper -> nextpnr-himbaechel -> prjxray).
//
//   200 MHz board clock -> LiteDRAM (DDR3-800, 100 MHz user clock)
//                       -> MMCM -> clk_sys (1 GHz / SYS_DIV), which everything else runs on
//
// The memory controller, its line adapter, the UART and the flash bus are legend64's
// (github.com/jrrk2, ~/riscv): this top is legend64_vc707 with the z86 PC in the place of the
// RISC-V SoC, and the same pins. See z86_vc707_soc.sv for what is in the PC and README.md
// for how it boots.
//
// LED 7 heartbeat (clk_sys / 2^25)   LED 6 DDR3 ready (set by the boot monitor)
// LED 5..0  DIP switch 6 off: the last BIOS POST code (port 0x80), low six bits
//           DIP switch 6 on:  LED 5 BIOS image copied, 4 first instruction, 3 a POST code
//                             seen, 2..0 boot loader stage
// DIP switch 7 on: the UART pin carries the BIOS's debug port (0x402) instead of COM1
// Board register 0x2000_0000 (the monitor's LEDs) replaces LED 5..0 while DIP switch 5 is on.

// SPDX-License-Identifier: Apache-2.0 (legend_freq, from legend64)
// legend_freq: the frequency of clk in hertz, measured against a reference clock of known
// frequency (legend64's, unchanged): the UARTs take their baud rate from it, so a bitstream
// whose MMCM is reprogrammed after routing keeps 115200.
module legend_freq #(
    parameter int unsigned REF_HZ = 100_000_000
) (
    input  wire        ref_clk,
    input  wire        ref_rst,
    input  wire        clk,
    input  wire        rst,
    output reg  [31:0] hz
);
  reg [27:0] r_cnt;
  reg        gate;
  always @(posedge ref_clk) begin
    if (ref_rst) begin
      r_cnt <= 28'd0; gate <= 1'b0;
    end else if (r_cnt == REF_HZ / 8 - 1) begin
      r_cnt <= 28'd0; gate <= !gate;
    end else r_cnt <= r_cnt + 28'd1;
  end
  (* ASYNC_REG = "TRUE" *) reg [2:0] g_s;
  reg [28:0] cnt;
  reg        seen;
  always @(posedge clk) begin
    g_s <= {g_s[1:0], gate};
    if (rst) begin
      g_s <= 3'b000; cnt <= 29'd0; seen <= 1'b0; hz <= 32'd0;
    end else if (g_s[2] != g_s[1]) begin
      if (seen) hz <= {cnt, 3'b000};
      seen <= 1'b1;
      cnt  <= 29'd1;
    end else cnt <= cnt + 29'd1;
  end
endmodule

module z86_vc707 #(
    parameter real         SYS_DIV  = 40.0,          // clk_sys = 1 GHz / SYS_DIV
    parameter int unsigned CLK_HZ   = 25_000_000,
    parameter logic [31:0] BUILD_ID = 32'h0,
    parameter              ROM_LO_HEX = "rom_lo.hex",
    parameter              ROM_HI_HEX = "rom_hi.hex",
    parameter              BMC_HEX    = "bmc.hex"
) (
    input  wire        sys_clk_p,
    input  wire        sys_clk_n,
    input  wire        sys_rst,         // CPU_RESET button, active high
    output wire [7:0]  LED,
    input  wire [7:0]  GPIO_DIP_SW,
    input  wire [4:0]  GPIO_SW,
    input  wire        UART_RX,
    output wire        UART_TX,

    inout  wire [63:0] ddr3_dq,
    inout  wire [7:0]  ddr3_dqs_n,
    inout  wire [7:0]  ddr3_dqs_p,
    output wire [13:0] ddr3_addr,
    output wire [2:0]  ddr3_ba,
    output wire        ddr3_ras_n,
    output wire        ddr3_cas_n,
    output wire        ddr3_we_n,
    output wire        ddr3_reset_n,
    output wire [0:0]  ddr3_ck_p,
    output wire [0:0]  ddr3_ck_n,
    output wire [0:0]  ddr3_cke,
    output wire [0:0]  ddr3_cs_n,
    output wire [7:0]  ddr3_dm,
    output wire [0:0]  ddr3_odt,

    // the configuration flash (linear BPI, 16 bits wide)
    output wire [23:0] bpi_addr,        // bit n is flash pin A<n+1>
    inout  wire [15:0] bpi_dq,
    output wire        bpi_ce_n,
    output wire        bpi_oe_n,
    output wire        bpi_we_n,
    output wire        bpi_adv_n,

    // HDMI (ADV7511) and the I2C bus it is set up over
    output wire [35:0] HDMI_D,
    output wire        HDMI_CLK,
    output wire        HDMI_DE,
    output wire        HDMI_HSYNC,
    output wire        HDMI_VSYNC,
    output wire        HDMI_SPDIF,
    inout  wire        IIC_SCL_MAIN,
    inout  wire        IIC_SDA_MAIN,
    output wire        IIC_MUX_RESET_B,

    // SD card slot (through the board's level shifter)
    // SGMII to the Marvell PHY (legend64's legend_sgmii), for the NE2000
    input  wire        sgmii_rxp,
    input  wire        sgmii_rxn,
    output wire        sgmii_txp,
    output wire        sgmii_txn,
    input  wire        sgmii_refclk_p,
    input  wire        sgmii_refclk_n,
    output wire        eth_rst_n,

    output wire        sdio_clk,
    inout  wire        sdio_cmd,
    inout  wire [3:0]  sdio_dat
);
  // ------------------------------------------------------------------ memory controller
  wire         mem_clk, mem_rst, clk200;
  wire         mem_req, mem_we, mem_ack;
  wire [23:0]  mem_addr;
  wire [511:0] mem_wdata, mem_rdata;
  wire         dcsr_req, dcsr_we, dcsr_ack;
  wire [13:0]  dcsr_addr;
  wire [31:0]  dcsr_wdata, dcsr_rdata;
  wire         cmd_valid, cmd_we, cmd_ready, wd_valid, wd_ready, rd_valid, rd_ready;
  wire [23:0]  cmd_addr;
  wire [511:0] wd_data, rd_data;
  wire [63:0]  wd_we;
  wire [29:0]  wb_adr;
  wire [31:0]  wb_dat_w, wb_dat_r;
  wire [3:0]   wb_sel;
  wire         wb_cyc, wb_stb, wb_we, wb_ack;

  IBUFDS u_ibuf_clk (.I(sys_clk_p), .IB(sys_clk_n), .O(clk200));
  litedram_core u_litedram (
      .clk(clk200), .rst(sys_rst), .pll_locked(), .user_clk(mem_clk), .user_rst(mem_rst),
      .init_done(), .init_error(),
      .ddram_a(ddr3_addr), .ddram_ba(ddr3_ba), .ddram_ras_n(ddr3_ras_n), .ddram_cas_n(ddr3_cas_n),
      .ddram_we_n(ddr3_we_n), .ddram_cs_n(ddr3_cs_n), .ddram_dm(ddr3_dm), .ddram_dq(ddr3_dq),
      .ddram_dqs_p(ddr3_dqs_p), .ddram_dqs_n(ddr3_dqs_n), .ddram_clk_p(ddr3_ck_p), .ddram_clk_n(ddr3_ck_n),
      .ddram_cke(ddr3_cke), .ddram_odt(ddr3_odt), .ddram_reset_n(ddr3_reset_n),
      .user_port_native_0_cmd_valid(cmd_valid), .user_port_native_0_cmd_ready(cmd_ready),
      .user_port_native_0_cmd_we(cmd_we), .user_port_native_0_cmd_addr(cmd_addr),
      .user_port_native_0_wdata_valid(wd_valid), .user_port_native_0_wdata_ready(wd_ready),
      .user_port_native_0_wdata_we(wd_we), .user_port_native_0_wdata_data(wd_data),
      .user_port_native_0_rdata_valid(rd_valid), .user_port_native_0_rdata_ready(rd_ready),
      .user_port_native_0_rdata_data(rd_data),
      .wb_ctrl_adr(wb_adr), .wb_ctrl_dat_w(wb_dat_w), .wb_ctrl_dat_r(wb_dat_r), .wb_ctrl_sel(wb_sel),
      .wb_ctrl_cyc(wb_cyc), .wb_ctrl_stb(wb_stb), .wb_ctrl_we(wb_we), .wb_ctrl_ack(wb_ack),
      .wb_ctrl_err(), .wb_ctrl_cti(3'b000), .wb_ctrl_bte(2'b00)
  );
  litedram_line_adapter u_adapter (
      .clk(mem_clk), .rst(mem_rst),
      .req(mem_req), .we(mem_we), .line(mem_addr), .wdata(mem_wdata), .ack(mem_ack), .rdata(mem_rdata),
      .csr_req(dcsr_req), .csr_we(dcsr_we), .csr_addr(dcsr_addr), .csr_wdata(dcsr_wdata),
      .csr_ack(dcsr_ack), .csr_rdata(dcsr_rdata),
      .cmd_addr, .cmd_valid, .cmd_we, .cmd_ready,
      .wdata_data(wd_data), .wdata_we(wd_we), .wdata_valid(wd_valid), .wdata_ready(wd_ready),
      .rdata_data(rd_data), .rdata_valid(rd_valid), .rdata_ready(rd_ready),
      .wb_adr, .wb_dat_w, .wb_sel, .wb_cyc, .wb_stb, .wb_we, .wb_ack, .wb_dat_r
  );

  // ------------------------------------------------------------------ system clock
  wire clk_sys, clk_fb, clk_sys_u, mmcm_locked;
  MMCME2_BASE #(
      .CLKIN1_PERIOD(10.000), .DIVCLK_DIVIDE(1),
      .CLKFBOUT_MULT_F(10.000),              // 1 GHz VCO from the controller's 100 MHz
      .CLKOUT0_DIVIDE_F(SYS_DIV)
  ) u_mmcm (
      .CLKIN1(mem_clk), .CLKFBIN(clk_fb), .CLKFBOUT(clk_fb), .CLKFBOUTB(),
      .CLKOUT0(clk_sys_u), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
      .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
      .LOCKED(mmcm_locked), .PWRDWN(1'b0), .RST(mem_rst)
  );
  BUFG u_bufg_sys (.I(clk_sys_u), .O(clk_sys));

  (* ASYNC_REG = "TRUE" *) reg [3:0] rst_sync = 4'hf;
  always @(posedge clk_sys or negedge mmcm_locked)
    if (!mmcm_locked) rst_sync <= 4'hf;
    else              rst_sync <= {rst_sync[2:0], 1'b0};
  wire rst_sys = rst_sync[3];

  wire [31:0] clk_meas_hz;
  legend_freq #(.REF_HZ(100_000_000)) u_freq (
      .ref_clk(mem_clk), .ref_rst(mem_rst), .clk(clk_sys), .rst(rst_sys), .hz(clk_meas_hz));

  // ------------------------------------------------------------------ the PC
  wire [7:0]  soc_led, post_code;
  wire [2:0]  boot_stage;
  wire        bios_loaded, first_instruction, post_write, ddr_ready;
  wire [15:0] fl_dq_i, fl_dq_o;
  wire        fl_dq_t;
  z86_vc707_soc #(.CLK_HZ(CLK_HZ), .BUILD_ID(BUILD_ID), .ROM_LO_HEX(ROM_LO_HEX), .ROM_HI_HEX(ROM_HI_HEX), .BMC_HEX(BMC_HEX),
                  .UART_WAIT_MEASURED(1'b1)) u_soc (
      .clk(clk_sys), .rst(rst_sys), .clk_meas_hz,
      .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_ack, .mem_rdata,
      .dcsr_req, .dcsr_we, .dcsr_addr, .dcsr_wdata, .dcsr_ack, .dcsr_rdata, .ddr_ready,
      .uart_tx(UART_TX), .uart_rx(UART_RX), .uart_bios(GPIO_DIP_SW[7]),
      .led(soc_led), .dip(GPIO_DIP_SW), .btn(GPIO_SW),
      .fl_addr(bpi_addr), .fl_dq_i, .fl_dq_o, .fl_dq_t, .fl_ce_n(bpi_ce_n), .fl_oe_n(bpi_oe_n),
      .fl_we_n(bpi_we_n), .fl_adv_n(bpi_adv_n),
      .boot_stage, .bios_loaded, .first_instruction, .post_code, .post_write,
      .cpu_cs(), .cpu_eip(), .bios_dbg_byte(), .bios_dbg_we(),
      .vid_r, .vid_g, .vid_b, .vid_hsync, .vid_vsync, .vid_de,
      .sd_clk_o, .sd_clk_oe, .sd_cmd_o, .sd_cmd_oe, .sd_cmd_i, .sd_dat_o, .sd_dat_oe, .sd_dat_i,
      .eth_rx_clk, .eth_rx_rst, .eth_rx_tdata, .eth_rx_tvalid, .eth_rx_tlast, .eth_rx_tuser,
      .eth_tx_clk, .eth_tx_rst, .eth_tx_tdata, .eth_tx_tvalid, .eth_tx_tlast, .eth_tx_tready, .eth_status
  );

  // ------------------------------------------------------------------ Ethernet
  // LiteEth's SGMII PHY and the byte-stream MAC, as legend64 has them
  wire       eth_rx_clk, eth_rx_rst, eth_tx_clk, eth_tx_rst;
  wire [7:0] eth_rx_tdata, eth_tx_tdata;
  wire       eth_rx_tvalid, eth_rx_tlast, eth_rx_tuser, eth_tx_tvalid, eth_tx_tlast, eth_tx_tready;
  wire [15:0] eth_status;
  legend_sgmii u_eth (
      .clk_int(clk_sys), .rst_int(rst_sys),
      .sgmii_rxp, .sgmii_rxn, .sgmii_txp, .sgmii_txn, .sgmii_refclk_p, .sgmii_refclk_n,
      .phy_reset_n(eth_rst_n),
      .tx_clk(eth_tx_clk), .tx_rst(eth_tx_rst),
      .tx_axis_tdata(eth_tx_tdata), .tx_axis_tvalid(eth_tx_tvalid), .tx_axis_tlast(eth_tx_tlast),
      .tx_axis_tready(eth_tx_tready), .tx_frames_out(),
      .rx_clk(eth_rx_clk), .rx_rst(eth_rx_rst),
      .rx_axis_tdata(eth_rx_tdata), .rx_axis_tvalid(eth_rx_tvalid), .rx_axis_tlast(eth_rx_tlast),
      .rx_axis_tuser(eth_rx_tuser), .pcspma_status(eth_status)
  );

  // ------------------------------------------------------------------ SD card pads
  wire [3:0] sd_dat_o, sd_dat_i;
  wire       sd_clk_o, sd_clk_oe, sd_cmd_o, sd_cmd_oe, sd_cmd_i, sd_dat_oe;
  OBUFT u_obuf_sdclk  (.O(sdio_clk), .I(sd_clk_o), .T(!sd_clk_oe));
  IOBUF u_iobuf_sdcmd (.IO(sdio_cmd), .I(sd_cmd_o), .T(!sd_cmd_oe), .O(sd_cmd_i));
  genvar si;
  generate
    for (si = 0; si < 4; si = si + 1) begin : g_sddat
      IOBUF u_iobuf (.IO(sdio_dat[si]), .I(sd_dat_o[si]), .T(!sd_dat_oe), .O(sd_dat_i[si]));
    end
  endgenerate

  // ------------------------------------------------------------------ HDMI
  wire [7:0] vid_r, vid_g, vid_b;
  wire       vid_hsync, vid_vsync, vid_de;
  wire       scl_t, sda_t, sda_i;
  z86_vc707_hdmi #(.CLK_HZ(CLK_HZ)) u_hdmi (
      .clk(clk_sys), .rst(rst_sys), .vid_r, .vid_g, .vid_b, .vid_hsync, .vid_vsync, .vid_de,
      .hdmi_d(HDMI_D), .hdmi_de(HDMI_DE), .hdmi_hsync(HDMI_HSYNC), .hdmi_vsync(HDMI_VSYNC),
      .hdmi_clk(HDMI_CLK), .scl_t, .sda_t, .sda_i);
  IOBUF u_scl (.IO(IIC_SCL_MAIN), .I(1'b0), .T(scl_t), .O());
  IOBUF u_sda (.IO(IIC_SDA_MAIN), .I(1'b0), .T(sda_t), .O(sda_i));
  assign IIC_MUX_RESET_B = 1'b1;
  assign HDMI_SPDIF = 1'b0;

  genvar gi;
  generate
    for (gi = 0; gi < 16; gi = gi + 1) begin : g_dq
      IOBUF u_iobuf (.IO(bpi_dq[gi]), .I(fl_dq_o[gi]), .T(fl_dq_t), .O(fl_dq_i[gi]));
    end
  endgenerate

  // ------------------------------------------------------------------ LEDs
  reg [24:0] hb;
  reg        post_seen;
  always @(posedge clk_sys or negedge mmcm_locked)
    if (!mmcm_locked) hb <= 25'd0;
    else              hb <= hb + 1'b1;
  always @(posedge clk_sys)
    if (rst_sys) post_seen <= 1'b0;
    else if (post_write) post_seen <= 1'b1;
  // DIP switch 4: the Ethernet PHY: link up, PHY ready, a frame seen in, one sent, and two bits
  // of the count of frames sent
  wire [5:0] led_low = GPIO_DIP_SW[4] ? {eth_status[0], eth_status[1], eth_status[6], eth_status[7], eth_status[13:12]}
                     : GPIO_DIP_SW[5] ? soc_led[5:0]
                     : GPIO_DIP_SW[6] ? {bios_loaded, first_instruction, post_seen, boot_stage}
                     : post_code[5:0];
  assign LED = {hb[24], ddr_ready, led_low};
endmodule
