`timescale 1ns/1ps
// Testbench for z86_vc707_soc: the PC on the system clock, with a memory model on the DDR3 line
// port in place of LiteDRAM. The boot monitor sees the simulation flag in the board status
// register and skips the DDR3 initialisation (the control registers here just acknowledge).
//
// Prints what the PC sends on COM1 (decoded from the pin), the BIOS's debug port and each new
// POST code. Passes when the monitor has handed over and the BIOS, finding no disk, has ended
// its POST with "No bootable device" on the text screen (about 18 million clocks); with
// +expect_post=XX, when that POST code is written instead. Fails at +max_cycles.
//
// With GATE defined nothing inside the design is looked at, so the same testbench runs a
// mapped netlist of z86_vc707_soc (its parameters are then the ones it was mapped with);
// +expect_post=77 is the BIOS's first code after the monitor.
module tb_z86_vc707_soc;
  localparam int unsigned CLK_HZ = 25_000_000;
  parameter  int unsigned SD_BLOCKS = 2048;        // the card of the simulation, in 512-byte blocks
  localparam int unsigned BAUD   = 1_000_000;      // 25 clocks a bit (the UART oversamples 16 times)

  logic clk = 1'b0, rst;
  int unsigned rst_n = 0;
  always #20 clk = !clk;
  always_ff @(posedge clk) if (rst_n < 20) rst_n <= rst_n + 1;
  assign rst = rst_n < 20;

  logic         mem_req, mem_we, mem_ack = 1'b0;
  logic [23:0]  mem_addr;
  logic [511:0] mem_wdata, mem_rdata = '0;
  logic         dcsr_req, dcsr_we, dcsr_ack = 1'b0;
  logic [13:0]  dcsr_addr;
  logic [31:0]  dcsr_wdata;
  logic         ddr_ready, uart_tx;
  logic [7:0]   led, post_code, bios_dbg_byte;
  logic [2:0]   boot_stage;
  logic         bios_loaded, first_instruction, post_write, bios_dbg_we;
  logic [15:0]  cpu_cs;
  logic [31:0]  cpu_eip;

  z86_vc707_soc
`ifndef GATE
      #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .BUILD_ID(32'h5a86), .SIM(1'b1))
`endif
      dut (
      .clk, .rst, .clk_meas_hz(32'd0),
      .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_ack, .mem_rdata,
      .dcsr_req, .dcsr_we, .dcsr_addr, .dcsr_wdata, .dcsr_ack, .dcsr_rdata(32'h0), .ddr_ready,
      .uart_tx, .uart_rx(kbd_line), .uart_bios(1'b0), .led, .dip(8'h00), .btn(5'h00),
      .fl_addr(), .fl_dq_i(16'hffff), .fl_dq_o(), .fl_dq_t(), .fl_ce_n(), .fl_oe_n(), .fl_we_n(), .fl_adv_n(),
      .boot_stage, .bios_loaded, .first_instruction, .post_code, .post_write, .cpu_cs, .cpu_eip,
      .bios_dbg_byte, .bios_dbg_we,
      .eth_rx_clk(clk), .eth_rx_rst(rst), .eth_rx_tdata(8'h00), .eth_rx_tvalid(1'b0), .eth_rx_tlast(1'b0),
      .eth_rx_tuser(1'b0), .eth_tx_clk(clk), .eth_tx_rst(rst), .eth_tx_tdata(), .eth_tx_tvalid(), .eth_tx_tlast(),
      .eth_tx_tready(1'b1), .eth_status(16'h0),
      .sd_clk_o(s_clk_o), .sd_clk_oe(s_clk_oe), .sd_cmd_o(s_cmd_o), .sd_cmd_oe(s_cmd_oe), .sd_cmd_i(s_cmd),
      .sd_dat_o(s_dat_o), .sd_dat_oe(s_dat_oe), .sd_dat_i(s_dat)
  );

  // ------------------------------------------------------------------ typing
  // With a card, its boot sector asks for three keys: "aB1" is sent as a terminal would.
  logic kbd_line = 1'b1;
  task automatic type_char(input logic [7:0] c);
    kbd_line = 1'b0; #(1s / BAUD);
    for (int i = 0; i < 8; i++) begin kbd_line = c[i]; #(1s / BAUD); end
    kbd_line = 1'b1; #(1s / BAUD);
  endtask
  initial begin
    wait (sd_in && typed_go);
    type_char("a"); #20ms; type_char("B"); #20ms; type_char("1");
  end
  bit typed_go = 1'b0;
  always_ff @(posedge clk) if (!typed_go && cycles % 100_000 == 0 && text_has("SD disk ok")) typed_go <= 1'b1;

  // ------------------------------------------------------------------ SD card
  // legend64's card model on the host's lines, if +sdimg=<file> gives it contents; with none
  // the slot is empty. A card whose boot sector says so ends the run ("SD BOOT OK" on the screen).
  wire        s_clk_o, s_clk_oe, s_cmd_o, s_cmd_oe, s_dat_oe, c_cmd_o, c_cmd_oe;
  wire [3:0]  s_dat_o, c_dat_o, c_dat_oe, s_dat;
  bit         sd_in = 1'b0;
  string      sdfile;
  wire        s_clk = s_clk_oe ? s_clk_o : 1'b1;
  wire        s_cmd = s_cmd_oe ? s_cmd_o : (sd_in && c_cmd_oe) ? c_cmd_o : 1'b1;
  for (genvar gi = 0; gi < 4; gi++) begin : g_sd
    assign s_dat[gi] = s_dat_oe ? s_dat_o[gi] : (sd_in && c_dat_oe[gi]) ? c_dat_o[gi] : 1'b1;
  end
`ifndef NO_SD_MODEL
  sd_model #(.BLOCKS(SD_BLOCKS)) sd (.clk(s_clk & sd_in), .cmd_i(s_cmd), .cmd_o(c_cmd_o), .cmd_oe(c_cmd_oe),
                                .dat_i(s_dat), .dat_o(c_dat_o), .dat_oe(c_dat_oe));
  initial if ($value$plusargs("sdimg=%s", sdfile)) begin
    sd_in = 1'b1;
    #1;                           // after the model has cleared its memory
    $display("SD card: %0d bytes of %s", sd.load(sdfile), sdfile);
  end
`else
  assign c_cmd_o = 1'b1; assign c_cmd_oe = 1'b0; assign c_dat_o = 4'hf; assign c_dat_oe = 4'h0;
`endif

  // ------------------------------------------------------------------ DDR3 line memory
  // A request is a change of level of mem_req; answered a few clocks later by a change of mem_ack.
  logic [511:0] lines [logic [23:0]];
  logic         req_seen = 1'b0;
  int unsigned  wait_n = 0, line_reads = 0, line_writes = 0;
  always_ff @(posedge clk) begin
    if (mem_req != req_seen && wait_n == 0) wait_n <= 6;
    if (wait_n == 1) begin
      req_seen <= mem_req;
      if (mem_we) begin lines[mem_addr] = mem_wdata; line_writes <= line_writes + 1; end
      else begin
        mem_rdata <= lines.exists(mem_addr) ? lines[mem_addr] : {16{32'hdead_0000 | 32'(mem_addr[15:0])}};
        line_reads <= line_reads + 1;
      end
      mem_ack <= !mem_ack;
    end
    if (wait_n != 0) wait_n <= wait_n - 1;
    dcsr_ack <= dcsr_req;
  end

  // ------------------------------------------------------------------ what the PC says
  localparam int BIT = CLK_HZ / BAUD;
  int unsigned  rx_cnt = 0, rx_bit = 0;
  logic [7:0]   rx_sr;
  string        com1_line = "", bios_line = "", com1_all = "";
  logic [7:0]   post_last = 8'h00;
  int unsigned  posts = 0;
  bit           handed_over = 1'b0;
  always_ff @(posedge clk) begin
    if (rx_bit == 0) begin
      if (!uart_tx) begin rx_bit <= 1; rx_cnt <= BIT + BIT / 2 - 1; end
    end else if (rx_cnt == 0) begin
      rx_cnt <= BIT - 1;
      if (rx_bit <= 8) begin rx_sr <= {uart_tx, rx_sr[7:1]}; rx_bit <= rx_bit + 1; end
      else begin
        rx_bit <= 0;
        if (rx_sr == 8'h0a) begin
          $display("[%0t] COM1: %s", $time, com1_line);
          if (com1_line == "Starting the BIOS") handed_over <= 1'b1;
          com1_all = {com1_all, com1_line, "\n"};
          com1_line = "";
        end else if (rx_sr != 8'h0d) com1_line = {com1_line, string'(rx_sr)};
      end
    end else rx_cnt <= rx_cnt - 1;

    if (bios_dbg_we) begin
      if (bios_dbg_byte == 8'h0a) begin $display("[%0t] BIOS: %s", $time, bios_line); bios_line = ""; end
      else if (bios_dbg_byte != 8'h0d) bios_line = {bios_line, string'(bios_dbg_byte)};
    end
    if (post_write) begin
      posts <= posts + 1;
      if (post_code != post_last) $display("[%0t] POST %02x", $time, post_code);
      post_last <= post_code;
    end
  end

`ifndef GATE
  // ------------------------------------------------------------------ +trace_axi=N: the CPU's
  // first N memory transactions after the boot loader has finished
  int unsigned trace_axi = 0;
  initial void'($value$plusargs("trace_axi=%d", trace_axi));
  always_ff @(posedge clk) if (trace_axi != 0 && bios_loaded) begin
    if (dut.arvalid && dut.arready) begin
      $display("[%0t] AR %08x len %0d", $time, dut.araddr[31:0], dut.arlen); trace_axi <= trace_axi - 1;
    end
    if (dut.rvalid && dut.rready) $display("[%0t]  R %032x%s", $time, dut.rdata, dut.rlast ? " last" : "");
    if (dut.awvalid && dut.awready) begin
      $display("[%0t] AW %08x len %0d", $time, dut.awaddr[31:0], dut.awlen); trace_axi <= trace_axi - 1;
    end
    if (dut.pc.cpu_valid && dut.pc.cpu_ready)
      $display("[%0t] CPU %s %s %08x be %x line %0d wdata %08x", $time, dut.pc.cpu_io_sig ? "io " : "mem", dut.pc.cpu_write ? "W" : "R",
               {dut.pc.cpu_addr, 2'b00}, dut.pc.cpu_be, dut.pc.cpu_line_read, dut.pc.cpu_dout_z);
    if (dut.pc.cpu_resp_valid) $display("[%0t] CPU  resp %08x", $time, dut.pc.cpu_din_z);
    if (dut.pc.cpu_line_resp_valid) $display("[%0t] CPU  line %032x", $time, dut.pc.cpu_line_din);
    if (dut.wvalid && dut.wready) $display("[%0t]  W %032x strb %04x%s", $time, dut.wdata, dut.wstrb, dut.wlast ? " last" : "");
  end

  logic a20_q = 1'b1;
  always_ff @(posedge clk) begin
    a20_q <= dut.pc.a20_enable;
    if (trace_axi != 0 && a20_q != dut.pc.a20_enable)
      $display("[%0t] A20 -> %0d (rst %0d, io %04x wr %0d rd %0d data %02x)", $time, dut.pc.a20_enable, rst,
               dut.io_address, dut.io_write, dut.io_read, dut.io_writedata);
  end
`else
  int unsigned trace_axi = 0;
`endif

  // ------------------------------------------------------------------ the text screen
  // The VGA is not brought out on this board; at the end of a run the 80x25 text page is read
  // from the VGA's planes (characters in plane 0, attributes in plane 1, one cell per address
  // in odd/even mode) and printed, trailing blanks dropped.
  int text_stride = 2;
  initial void'($value$plusargs("text_stride=%d", text_stride));
  function automatic logic [7:0] text_cell(input int n);
`ifndef GATE
    return dut.pc.vga_inst.plane_ram_0.default_ram.ram.mem[16'(n * text_stride)];
`else
    return 8'h20;      // a mapped netlist keeps the planes in block RAM primitives
`endif
  endfunction
  function automatic bit text_has(input string what);
    for (int n = 0; n + what.len() <= 2000; n++) begin
      bit hit = 1'b1;
      for (int k = 0; k < what.len() && hit; k++) hit = text_cell(n + k) == what[k];
      if (hit) return 1'b1;
    end
    return 1'b0;
  endfunction
  task automatic show_text_screen;
    string row;
    int    last;
    logic [7:0] ch;
    $display("---- VGA text page ----");
    for (int y = 0; y < 25; y++) begin
      row = ""; last = -1;
      for (int x = 0; x < 80; x++) begin
        ch = text_cell(y * 80 + x);
        if (ch < 8'h20 || ch > 8'h7e) ch = 8'h20;
        row = {row, string'(ch)};
        if (ch != 8'h20) last = x;
      end
      if (last >= 0) $display("%02d| %s", y, row.substr(0, last));
    end
    $display("-----------------------");
  endtask

  // ------------------------------------------------------------------ run
  longint unsigned cycles = 0, max_cycles = 30_000_000, text_every = 0;
  int              expect_post = -1;
  initial begin
    void'($value$plusargs("max_cycles=%d", max_cycles));
    void'($value$plusargs("text_every=%d", text_every));
    void'($value$plusargs("expect_post=%h", expect_post));
  end
  always_ff @(posedge clk) begin
    cycles <= cycles + 1;
`ifndef GATE
    if (trace_axi != 0 && cycles != 0 && cycles % 100_000 == 0)
      $display("[%0t] cpu reset_n %0d valid %0d addr %08x write %0d io %0d ready %0d | mem0 valid %0d ready %0d | coherent valid %0d ready %0d available %0d idle %0d | axi state %0d",
               $time, dut.pc.cpu_reset_n, dut.pc.cpu_valid, {dut.pc.cpu_addr, 2'b00}, dut.pc.cpu_write, dut.pc.cpu_io_sig, dut.pc.cpu_ready,
               dut.mem0_valid, dut.mem0_ready, dut.coh_valid, dut.coh_ready, dut.coh_available, dut.memory_idle, dut.u_mem.state);
`endif
    if (cycles != 0 && cycles % 2_000_000 == 0)
      $display("[%0t] %0d cycles: stage %0d, %04x:%08x, DDR3 %s, %0d line reads, %0d writes, %0d POST writes",
               $time, cycles, boot_stage, cpu_cs, cpu_eip, ddr_ready ? "ready" : "closed", line_reads, line_writes, posts);
    if (handed_over && ((expect_post >= 0 && post_write && post_code == 8'(expect_post))
                        || (expect_post < 0 && cycles % 250_000 == 0 && text_has(sd_in ? "SD BOOT OK" : "No bootable device")))) begin
      show_text_screen();
      $display("PASS: monitor handed over, BIOS POST complete after %0d cycles (%0d DDR3 line reads, %0d writes)",
               cycles, line_reads, line_writes);
      $finish;
    end
    if (text_every != 0 && cycles != 0 && cycles % text_every == 0) show_text_screen();
    if (cycles >= max_cycles) begin
      $display("FAIL: %0d cycles; stage %0d, %04x:%08x, handed over %0d, last POST %02x", cycles, boot_stage,
               cpu_cs, cpu_eip, handed_over, post_last);
      show_text_screen();
      $fatal(1, "timeout");
    end
  end
endmodule
