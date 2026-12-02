// z86_vc707_mem: the z86 CPU's AXI4 memory master onto the VC707's memory.
//
//   0x000C_0000 .. 0x000F_FFFF   the ROM window: 256 KiB of block RAM holding the option ROMs,
//                                the boot monitor and the system BIOS
//   0x00FC_0000 .. 0x00FF_FFFF   the copy of the ROM window the PC keeps under its reset vector:
//                                the same block RAM until the DDR3 is ready, DDR3 after that (the
//                                boot monitor copies the window there), so that it is ordinary
//                                memory to an operating system, as on the other boards
//   0x07FC_0000 .. 0x07FF_FFFF   the same block RAM again, for the boot monitor's data and stack:
//                                z86 does not let the CPU write the ROM window itself, and this
//                                is above the memory the PC is told it has
//   everything else below 1 GiB  DDR3, one 64-byte line at a time through the line port that
//                                legend64's litedram_line_adapter takes (a request is a change
//                                of level of mem_req, the answer a change of level of mem_ack)
//
// The DDR3 is not usable until the monitor has run LiteDRAM's initialisation. Until then
// (ddr_ready low) its range reads as zeros and ignores writes, so a stray fetch cannot wait for
// ever on a controller that is not yet answering.
//
// z86 issues 64-byte line fills and writebacks as four 16-byte INCR beats on a 64-byte boundary,
// and single beats (with byte strobes on writes) for uncached accesses. One transaction is taken
// at a time; a partial write to DDR3 reads the line, merges and writes it back.
module z86_vc707_mem #(
    // the ROM window's image, 16384 words of 128 bits, as its low and high 64-bit halves
    // ($readmemh; scripts/mkrom.py writes them)
    parameter ROM_LO_HEX = "rom_lo.hex",
    parameter ROM_HI_HEX = "rom_hi.hex"
) (
    input  logic         clk,
    input  logic         rst,
    input  logic         ddr_ready,     // DDR3 initialised (set by the boot monitor)

    input  logic [39:0]  s_axi_awaddr,
    input  logic [7:0]   s_axi_awlen,
    input  logic         s_axi_awvalid,
    output logic         s_axi_awready,
    input  logic [127:0] s_axi_wdata,
    input  logic [15:0]  s_axi_wstrb,
    input  logic         s_axi_wlast,
    input  logic         s_axi_wvalid,
    output logic         s_axi_wready,
    output logic [1:0]   s_axi_bresp,
    output logic         s_axi_bvalid,
    input  logic         s_axi_bready,
    input  logic [39:0]  s_axi_araddr,
    input  logic [7:0]   s_axi_arlen,
    input  logic         s_axi_arvalid,
    output logic         s_axi_arready,
    output logic [127:0] s_axi_rdata,
    output logic [1:0]   s_axi_rresp,
    output logic         s_axi_rlast,
    output logic         s_axi_rvalid,
    input  logic         s_axi_rready,

    // DDR3 line port (to litedram_line_adapter, which is on the memory controller's clock)
    output logic         mem_req,
    output logic         mem_we,
    output logic [23:0]  mem_addr,
    output logic [511:0] mem_wdata,
    input  logic         mem_ack,       // asynchronous
    input  logic [511:0] mem_rdata
);
  // in the block RAM: the ROM window, its second place, and its copy while there is no DDR3
  function automatic logic in_rom(input logic [31:0] a, input logic ddr);
    return a[31:18] == 14'h0003 || a[31:18] == 14'h01ff || (a[31:18] == 14'h003f && !ddr);
  endfunction
  function automatic logic in_ddr(input logic [31:0] a);
    return a[31:30] == 2'b00;
  endfunction

  // ------------------------------------------------------------------ ROM window block RAM
  // Two memories of 64 bits with byte write enables: the widest the mapper initialises from a
  // file when a memory is written in byte lanes.
  logic [63:0]  rom_lo [0:16383], rom_hi [0:16383];
  logic [13:0]  rom_ra, rom_wa;
  logic [127:0] rom_q, rom_wd;
  logic [15:0]  rom_we;
  initial begin
    $readmemh(ROM_LO_HEX, rom_lo);
    $readmemh(ROM_HI_HEX, rom_hi);
  end
  always_ff @(posedge clk) begin
    for (int i = 0; i < 8; i++) if (rom_we[i]) rom_lo[rom_wa][8*i+:8] <= rom_wd[8*i+:8];
    rom_q[63:0] <= rom_lo[rom_ra];
  end
  always_ff @(posedge clk) begin
    for (int i = 0; i < 8; i++) if (rom_we[8+i]) rom_hi[rom_wa][8*i+:8] <= rom_wd[64+8*i+:8];
    rom_q[127:64] <= rom_hi[rom_ra];
  end

  // ------------------------------------------------------------------ transaction
  typedef enum logic [3:0] {
    S_IDLE, S_RD_ROM, S_RD_ROMQ, S_RD_LINE, S_RD_BEAT, S_WR_DATA, S_WR_FETCH, S_WR_LINE, S_WR_RESP
  } state_e;
  state_e       state;
  logic [31:0]  addr;
  logic [7:0]   len, beat;
  logic         rom_sel, ddr_sel, turn;
  logic [511:0] line;         // the DDR3 line being read, or built for a write
  logic [63:0]  line_strb;
  (* ASYNC_REG = "TRUE" *) logic [1:0] ack_s;
  logic         ack_seen;
  logic         line_done;
  logic [1:0]   lane;         // the 16-byte word of the line this beat is

  assign line_done = ack_s[1] != ack_seen;
  assign lane      = addr[5:4] + beat[1:0];

  assign s_axi_arready = state == S_IDLE && (!s_axi_awvalid || turn);
  assign s_axi_awready = state == S_IDLE && (!s_axi_arvalid || !turn);
  assign s_axi_wready  = state == S_WR_DATA;
  assign s_axi_rresp   = 2'b00;
  assign s_axi_bresp   = 2'b00;
  assign s_axi_rlast   = beat == len;
  assign s_axi_bvalid  = state == S_WR_RESP;
  assign s_axi_rvalid  = state == S_RD_BEAT;
  assign s_axi_rdata   = rom_sel ? rom_q : ddr_sel ? line[128*lane+:128] : 128'h0;

  assign rom_ra = addr[17:4] + 14'(beat);
  assign rom_wa = addr[17:4] + 14'(beat);
  assign rom_wd = s_axi_wdata;
  assign rom_we = (state == S_WR_DATA && s_axi_wvalid && rom_sel) ? s_axi_wstrb : 16'h0;

  assign mem_addr  = addr[29:6];
  assign mem_wdata = line;

  always_ff @(posedge clk) begin
    ack_s <= {ack_s[0], mem_ack};
    if (rst) begin
      state <= S_IDLE; turn <= 1'b0; mem_req <= 1'b0; mem_we <= 1'b0;
      ack_seen <= ack_s[1];
      addr <= '0; len <= '0; beat <= '0; rom_sel <= 1'b0; ddr_sel <= 1'b0;
      line <= '0; line_strb <= '0;
    end else begin
      unique case (state)
        S_IDLE: begin
          beat <= '0;
          if (s_axi_arvalid && s_axi_arready) begin
            turn    <= 1'b0;
            addr    <= s_axi_araddr[31:0];
            len     <= s_axi_arlen;
            rom_sel <= in_rom(s_axi_araddr[31:0], ddr_ready);
            ddr_sel <= !in_rom(s_axi_araddr[31:0], ddr_ready) && in_ddr(s_axi_araddr[31:0]) && ddr_ready;
            if (in_rom(s_axi_araddr[31:0], ddr_ready)) state <= S_RD_ROM;
            else if (in_ddr(s_axi_araddr[31:0]) && ddr_ready) begin
              mem_req <= !mem_req; mem_we <= 1'b0; state <= S_RD_LINE;
            end else state <= S_RD_BEAT;
          end else if (s_axi_awvalid && s_axi_awready) begin
            turn      <= 1'b1;
            addr      <= s_axi_awaddr[31:0];
            len       <= s_axi_awlen;
            rom_sel   <= in_rom(s_axi_awaddr[31:0], ddr_ready);
            ddr_sel   <= !in_rom(s_axi_awaddr[31:0], ddr_ready) && in_ddr(s_axi_awaddr[31:0]) && ddr_ready;
            line_strb <= '0;
            state     <= S_WR_DATA;
          end
        end

        // ---- reads
        S_RD_ROM:  state <= S_RD_ROMQ;      // address into the RAM
        S_RD_ROMQ: state <= S_RD_BEAT;      // its word out
        S_RD_LINE: if (line_done) begin
          ack_seen <= ack_s[1];
          line     <= mem_rdata;
          state    <= S_RD_BEAT;
        end
        S_RD_BEAT: if (s_axi_rready) begin
          if (beat == len) state <= S_IDLE;
          else begin
            beat <= beat + 8'd1;
            if (rom_sel) state <= S_RD_ROM;
          end
        end

        // ---- writes
        S_WR_DATA: if (s_axi_wvalid) begin
          for (int i = 0; i < 16; i++) if (s_axi_wstrb[i]) line[128*lane+8*i+:8] <= s_axi_wdata[8*i+:8];
          line_strb[16*lane+:16] <= line_strb[16*lane+:16] | s_axi_wstrb;
          beat <= beat + 8'd1;
          if (s_axi_wlast) begin
            if (!ddr_sel) state <= S_WR_RESP;
            else if (&(line_strb | (64'(s_axi_wstrb) << (16*lane)))) begin
              mem_req <= !mem_req; mem_we <= 1'b1; state <= S_WR_LINE;
            end else begin
              mem_req <= !mem_req; mem_we <= 1'b0; state <= S_WR_FETCH;
            end
          end
        end
        S_WR_FETCH: if (line_done) begin      // the bytes this write does not carry
          ack_seen <= ack_s[1];
          for (int i = 0; i < 64; i++) if (!line_strb[i]) line[8*i+:8] <= mem_rdata[8*i+:8];
          mem_req <= !mem_req; mem_we <= 1'b1; state <= S_WR_LINE;
        end
        S_WR_LINE: if (line_done) begin
          ack_seen <= ack_s[1];
          state    <= S_WR_RESP;
        end
        S_WR_RESP: if (s_axi_bready) state <= S_IDLE;
        default: state <= S_IDLE;
      endcase
    end
  end
endmodule
