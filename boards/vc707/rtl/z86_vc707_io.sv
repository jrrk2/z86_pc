// z86_vc707_io: the VC707's own devices on the PC's I/O port bus (system.sv's ext_io_* port).
//
//   0x3F8..0x3FF  COM1: legend64's 16550 (legend_uart16550), 115200 8N1 whatever the divisor
//                 latch says, interrupt on IRQ4
//   0xA00..0xA08  board bridge: one 32-bit register access at a time into legend64's
//                 peripheral address space, so the boot monitor uses the same register maps
//                 as legend64's:
//                   0xA00..0xA03  ADDR   (byte 0 at 0xA00)
//                   0xA04..0xA07  DATA   write data, then read data
//                   0xA08         write: bit0 start a read, bit1 start a write,
//                                        bits 7:4 byte enables of a write (flash only)
//                                 read:  bit0 busy
//                 behind it:
//                   0x2000_0000  LEDs (write, read back)       0x2000_0004  {buttons, DIP switches}
//                   0x2000_0008  status: bit0 DDR3 ready (write 1 once the memory is initialised),
//                                bit1 the memory needs software initialisation, bit2 simulation
//                   0x2000_000c  CLK_HZ   0x2000_0010  BUILD_ID   0x2000_0014  clock Hz as measured
//                   0x4000_0000  LiteDRAM control registers (64 KiB)
//                   0x6000_0000  the BPI configuration flash (32 MiB window), see legend_flash
//
// The I/O bus gives no way to hold the CPU, so accesses that take time (the memory controller's
// registers cross into its clock; the flash is slow) run behind the busy bit.
module z86_vc707_io #(
    parameter int unsigned CLK_HZ   = 25_000_000,
    parameter int unsigned BAUD     = 115_200,
    parameter logic [31:0] BUILD_ID = 32'h0,
    parameter bit          SIM      = 1'b0,
    parameter bit          UART_WAIT_MEASURED = 1'b0,
    parameter logic [15:0] BRIDGE_BASE = 16'h0A00
) (
    input  logic        clk,
    input  logic        rst,
    input  logic [31:0] clk_meas_hz,
    input  logic [31:0] bmc_status,    // the board controller's (bmc/main.c): bit 31 ready, bit 30 no card, the card's blocks
    input  logic [15:0] eth_status,    // legend_sgmii's (asynchronous): bit 0 link up, bit 1 PHY ready

    // PC I/O port bus
    input  logic [15:0] io_address,
    input  logic        io_read,
    input  logic        io_write,
    input  logic [7:0]  io_writedata,
    output logic        io_cs,
    output logic [7:0]  io_readdata,
    output logic        irq_com1,

    output logic        uart_tx,
    input  logic        uart_rx,
    output logic [7:0]  led,
    input  logic [7:0]  dip,
    input  logic [4:0]  btn,
    output logic        ddr_ready,

    // memory controller registers: held-steady request/acknowledge into the controller's clock
    output logic        dcsr_req,
    output logic        dcsr_we,
    output logic [13:0] dcsr_addr,
    output logic [31:0] dcsr_wdata,
    input  logic        dcsr_ack,      // asynchronous
    input  logic [31:0] dcsr_rdata,

    // parallel NOR flash
    output logic [23:0] fl_addr,
    input  logic [15:0] fl_dq_i,
    output logic [15:0] fl_dq_o,
    output logic        fl_dq_t,
    output logic        fl_ce_n,
    output logic        fl_oe_n,
    output logic        fl_we_n,
    output logic        fl_adv_n,

    // SD host (lowRISC's, sd_periph): its register port, a doubleword with byte enables;
    // the request stays up until the acknowledge, the acknowledge until the request has gone
    output logic        sd_req,
    output logic        sd_we,
    output logic [11:0] sd_addr,
    output logic [7:0]  sd_be,
    output logic [63:0] sd_wdata,
    input  logic        sd_ack,
    input  logic [63:0] sd_rdata
);
  logic cs_com1, cs_bridge;
  assign cs_com1   = io_address[15:3] == 13'(16'h03F8 >> 3);
  assign cs_bridge = io_address[15:4] == BRIDGE_BASE[15:4];
  assign io_cs     = cs_com1 || cs_bridge;

  // ------------------------------------------------------------------ COM1
  logic [7:0] uart_q;
  legend_uart16550 #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .WAIT_MEASURED(UART_WAIT_MEASURED)) u_uart (
      .clk, .rst, .clk_hz(clk_meas_hz),
      .sel(cs_com1 && (io_read || io_write)), .we(io_write), .addr(io_address[2:0]),
      .wdata(io_writedata), .rdata(uart_q), .irq(irq_com1),
      .rx(uart_rx), .tx(uart_tx)
  );

  // ------------------------------------------------------------------ bridge
  typedef enum logic [2:0] {B_IDLE, B_REG, B_DCSR, B_DCSR_END, B_FLASH, B_FLASH_Q, B_SD, B_SD_END} bstate_e;
  bstate_e     bstate;
  logic [31:0] b_addr, b_data;
  logic        b_we;
  logic [3:0]  b_be;
  logic        sel_board, sel_dcsr, sel_flash, sel_sd;
  assign sel_board = b_addr[31:16] == 16'h2000;
  assign sel_dcsr  = b_addr[31:16] == 16'h4000;
  assign sel_sd    = b_addr[31:16] == 16'h3000;      // registers at +0, the buffer at +0x4000
  assign sel_flash = b_addr[31:27] == 5'h0c;

  (* ASYNC_REG = "TRUE" *) logic [1:0] dcsr_ack_s;
  assign dcsr_addr  = b_addr[15:2];
  assign dcsr_we    = b_we;
  assign dcsr_wdata = b_data;

  assign sd_we    = b_we;
  assign sd_addr  = b_addr[14:3];
  assign sd_be    = b_addr[2] ? {b_be, 4'h0} : {4'h0, b_be};
  assign sd_wdata = {2{b_data}};

  logic        fl_gnt;
  logic [63:0] fl_q;
  legend_flash #(.CLK_HZ(CLK_HZ)) u_flash (
      .clk, .rst,
      .req(bstate == B_FLASH), .we(b_we), .addr(b_addr[24:1]),
      .be(b_addr[2] ? {b_be, 4'h0} : {4'h0, b_be}), .wdata({2{b_data}}),
      .gnt(fl_gnt), .rdata(fl_q),
      .fl_addr, .fl_dq_i, .fl_dq_o, .fl_dq_t, .fl_ce_n, .fl_oe_n, .fl_we_n, .fl_adv_n
  );

  logic [31:0] board_q;
  logic [15:0] eth_status_m, eth_status_s;
  always_ff @(posedge clk) begin eth_status_m <= eth_status; eth_status_s <= eth_status_m; end
  always_comb begin
    unique case (b_addr[7:2])
      6'h00:   board_q = {24'b0, led};
      6'h01:   board_q = {19'b0, btn, dip};
      6'h02:   board_q = {29'b0, SIM, 1'b1, ddr_ready};
      6'h03:   board_q = CLK_HZ;
      6'h04:   board_q = BUILD_ID;
      6'h05:   board_q = clk_meas_hz;
      6'h06:   board_q = {16'b0, eth_status_s};
      6'h07:   board_q = bmc_status;
      default: board_q = 32'h0;
    endcase
  end

  logic bridge_wr, bridge_rd;
  assign bridge_wr = cs_bridge && io_write;
  assign bridge_rd = cs_bridge && io_read;

  always_ff @(posedge clk) begin
    dcsr_ack_s <= {dcsr_ack_s[0], dcsr_ack};
    if (rst) begin
      bstate <= B_IDLE; b_addr <= '0; b_data <= '0; b_we <= 1'b0; b_be <= '0;
      led <= '0; ddr_ready <= 1'b0; dcsr_req <= 1'b0; dcsr_ack_s <= '0; sd_req <= 1'b0;
    end else begin
      if (bridge_wr && bstate == B_IDLE) begin
        unique case (io_address[3:0])
          4'h0: b_addr[7:0]   <= io_writedata;
          4'h1: b_addr[15:8]  <= io_writedata;
          4'h2: b_addr[23:16] <= io_writedata;
          4'h3: b_addr[31:24] <= io_writedata;
          4'h4: b_data[7:0]   <= io_writedata;
          4'h5: b_data[15:8]  <= io_writedata;
          4'h6: b_data[23:16] <= io_writedata;
          4'h7: b_data[31:24] <= io_writedata;
          4'h8: if (io_writedata[1:0] != 2'b00) begin
            b_we   <= io_writedata[1];
            b_be   <= io_writedata[7:4];
            bstate <= sel_dcsr ? B_DCSR : sel_flash ? B_FLASH : sel_sd ? B_SD : B_REG;
          end
          default: ;
        endcase
      end
      unique case (bstate)
        B_REG: begin
          if (b_we && sel_board) begin
            if (b_addr[7:2] == 6'h00) led <= b_data[7:0];
            if (b_addr[7:2] == 6'h02) ddr_ready <= b_data[0];
          end
          if (!b_we) b_data <= sel_board ? board_q : 32'h0;
          bstate <= B_IDLE;
        end
        // the request stays up until the acknowledge is seen, the acknowledge until the request
        // has gone: the next access starts only when both are down again
        B_DCSR: begin
          dcsr_req <= 1'b1;
          if (dcsr_req && dcsr_ack_s[1]) begin
            dcsr_req <= 1'b0;
            if (!b_we) b_data <= dcsr_rdata;
            bstate <= B_DCSR_END;
          end
        end
        B_DCSR_END: if (!dcsr_ack_s[1]) bstate <= B_IDLE;
        B_SD: begin
          sd_req <= 1'b1;
          if (sd_req && sd_ack) begin
            sd_req <= 1'b0;
            if (!b_we) b_data <= b_addr[2] ? sd_rdata[63:32] : sd_rdata[31:0];
            bstate <= B_SD_END;
          end
        end
        B_SD_END: if (!sd_ack) bstate <= B_IDLE;
        B_FLASH: if (fl_gnt) bstate <= B_FLASH_Q;
        B_FLASH_Q: begin
          if (!b_we) b_data <= b_addr[2] ? fl_q[63:32] : fl_q[31:0];
          bstate <= B_IDLE;
        end
        default: ;
      endcase
    end
  end

  // ------------------------------------------------------------------ read data
  // registered in the cycle of the read strobe, like the PC's own devices
  logic [7:0] bridge_q;
  always_comb begin
    unique case (io_address[3:0])
      4'h0:    bridge_q = b_addr[7:0];
      4'h1:    bridge_q = b_addr[15:8];
      4'h2:    bridge_q = b_addr[23:16];
      4'h3:    bridge_q = b_addr[31:24];
      4'h4:    bridge_q = b_data[7:0];
      4'h5:    bridge_q = b_data[15:8];
      4'h6:    bridge_q = b_data[23:16];
      4'h7:    bridge_q = b_data[31:24];
      4'h8:    bridge_q = {7'b0, bstate != B_IDLE};
      default: bridge_q = 8'hff;
    endcase
  end
  always_ff @(posedge clk) begin
    if (rst) io_readdata <= 8'hff;
    else if (io_read && cs_com1) io_readdata <= uart_q;
    else if (bridge_rd) io_readdata <= bridge_q;
  end
endmodule
