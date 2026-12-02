// SPDX-License-Identifier: Apache-2.0
//
// z86_vc707_bmc: a small processor beside the PC that does what the Zynq boards' host does
// over the PC's management bus: it is the drive behind the IDE controller, with the SD card
// as its medium, and it sets up the CMOS memory (bmc/main.c).
//
// A PicoRV32 (RV32IM) with 16 KiB of block RAM for program, data and stack, and:
//   0x1000_0000 + 4 * a   the management bus's 16-bit word at address a (system.sv mgmt_*):
//                         a read or a write is one access there, timed as the Zynq boards'
//                         control block times it (address, a one-clock strobe, the data taken
//                         the clock after)
//   0x2000_0000           lowRISC's SD host: its registers at +8n, its buffer at +0x4000, the
//                         low or high half of a doubleword by address bit 2
//   0x3000_0000  +0  status, for the PC to read (the board bridge's BOARD_BMC)
//                +4  system clocks since reset     +8  CLK_HZ
//                +12 {IDE1's request, IDE0's request}
//                +16 (write) a character for the debug line     +20 1 in simulation
module z86_vc707_bmc #(
    parameter int unsigned CLK_HZ = 25_000_000,
    parameter              FW_HEX = "bmc.hex",       // 4096 words ($readmemh)
    parameter bit          SIM    = 1'b0
) (
    input  logic        clk,
    input  logic        rst,

    output logic [15:0] mgmt_address,
    output logic        mgmt_read,
    output logic        mgmt_write,
    output logic [15:0] mgmt_writedata,
    input  logic [15:0] mgmt_readdata,
    input  logic [2:0]  ide0_request,
    input  logic [2:0]  ide1_request,

    output logic        sd_req,
    output logic        sd_we,
    output logic [11:0] sd_addr,
    output logic [7:0]  sd_be,
    output logic [63:0] sd_wdata,
    input  logic        sd_ack,
    input  logic [63:0] sd_rdata,

    output logic [31:0] status,
    output logic [7:0]  dbg_byte,
    output logic        dbg_we
);
  logic        mem_valid, mem_ready;
  logic [31:0] mem_addr, mem_wdata, mem_rdata;
  logic [3:0]  mem_wstrb;
  picorv32 #(
      .ENABLE_COUNTERS(0), .ENABLE_COUNTERS64(0), .CATCH_MISALIGN(0), .CATCH_ILLINSN(0),
      .ENABLE_MUL(1), .ENABLE_DIV(1), .BARREL_SHIFTER(1), .PROGADDR_RESET(32'h0), .STACKADDR(32'h0000_4000)
  ) u_cpu (
      .clk, .resetn(!rst), .trap(),
      .mem_valid, .mem_instr(), .mem_ready, .mem_addr, .mem_wdata, .mem_wstrb, .mem_rdata,
      .mem_la_read(), .mem_la_write(), .mem_la_addr(), .mem_la_wdata(), .mem_la_wstrb(),
      .pcpi_valid(), .pcpi_insn(), .pcpi_rs1(), .pcpi_rs2(), .pcpi_wr(1'b0), .pcpi_rd(32'h0),
      .pcpi_wait(1'b0), .pcpi_ready(1'b0), .irq(32'h0), .eoi(), .trace_valid(), .trace_data()
  );

  // ------------------------------------------------------------------ program and data
  logic [31:0] ram [0:4095];
  logic [31:0] ram_q;
  logic        ram_sel, ram_ack;
  initial $readmemh(FW_HEX, ram);
  assign ram_sel = mem_valid && mem_addr[31:28] == 4'h0;
  always_ff @(posedge clk) begin
    for (int i = 0; i < 4; i++)
      if (ram_sel && !ram_ack && mem_wstrb[i]) ram[mem_addr[13:2]][8*i +: 8] <= mem_wdata[8*i +: 8];
    ram_q <= ram[mem_addr[13:2]];
  end

  // ------------------------------------------------------------------ the rest
  typedef enum logic [2:0] {P_IDLE, P_MG_PULSE, P_MG_TAKE, P_SD, P_SD_END, P_DONE} pst_e;
  pst_e        ps;
  logic [31:0] per_q, cycles;
  logic        per_ack;
  logic [15:0] mg_q;
  assign sd_we    = |mem_wstrb;
  assign sd_addr  = mem_addr[14:3];
  assign sd_be    = mem_addr[2] ? {mem_wstrb, 4'h0} : {4'h0, mem_wstrb};
  assign sd_wdata = {2{mem_wdata}};
  assign mgmt_address   = mem_addr[17:2];
  assign mgmt_writedata = mem_wdata[15:0];

  assign mem_ready = ram_ack || per_ack;
  assign mem_rdata = ram_ack ? ram_q : per_q;

  always_ff @(posedge clk) begin
    cycles  <= cycles + 1'b1;
    ram_ack <= ram_sel && !ram_ack;
    per_ack <= 1'b0;
    dbg_we  <= 1'b0;
    mgmt_read <= 1'b0; mgmt_write <= 1'b0;
    if (rst) begin
      ps <= P_IDLE; sd_req <= 1'b0; status <= '0; cycles <= '0; per_q <= '0; dbg_byte <= '0; mg_q <= '0;
    end else begin
      unique case (ps)
        P_IDLE: if (mem_valid && !per_ack) begin
          unique case (mem_addr[31:28])
            4'h1: begin                 // management bus: the address has had this clock to settle
              mgmt_read  <= mem_wstrb == 4'h0;
              mgmt_write <= mem_wstrb != 4'h0;
              ps <= P_MG_PULSE;
            end
            4'h2: begin sd_req <= 1'b1; ps <= P_SD; end
            4'h3: begin
              unique case (mem_addr[4:2])
                3'd0: begin per_q <= status; if (mem_wstrb != 4'h0) status <= mem_wdata; end
                3'd1: per_q <= cycles;
                3'd2: per_q <= CLK_HZ;
                3'd3: per_q <= {26'b0, ide1_request, ide0_request};
                3'd4: begin per_q <= '0; if (mem_wstrb != 4'h0) begin dbg_byte <= mem_wdata[7:0]; dbg_we <= 1'b1; end end
                default: per_q <= {31'b0, SIM};
              endcase
              per_ack <= 1'b1; ps <= P_DONE;
            end
            default: ;                  // the block RAM answers for itself
          endcase
        end
        P_MG_PULSE: ps <= P_MG_TAKE;    // the strobe is up in this clock
        P_MG_TAKE: begin
          per_q   <= {16'b0, mgmt_readdata};
          per_ack <= 1'b1;
          ps      <= P_DONE;
        end
        P_SD: if (sd_ack) begin
          sd_req  <= 1'b0;
          per_q   <= mem_addr[2] ? sd_rdata[63:32] : sd_rdata[31:0];
          ps      <= P_SD_END;
        end
        P_SD_END: if (!sd_ack) begin per_ack <= 1'b1; ps <= P_DONE; end
        default: ps <= P_IDLE;          // P_DONE: the processor takes the answer
      endcase
    end
  end
endmodule
