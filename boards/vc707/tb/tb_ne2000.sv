// SPDX-License-Identifier: Apache-2.0
// z86_vc707_ne2000 as a driver uses it, the MAC's transmit stream looped back into its receive
// stream: the PROM, a frame out and in again through the ring (byte and word wide), the ring's
// wrap, the address filter, and the ring full.
`timescale 1ns/1ps
module tb_ne2000;
  logic clk = 0, mclk = 0, rst = 1;
  always #20 clk = !clk;        // 25 MHz
  always #4  mclk = !mclk;      // 125 MHz
  logic        sel = 0, io_read = 0, io_write = 0;
  logic [4:0]  io_address = 0;
  logic [7:0]  io_writedata = 0, q, rd;
  logic        irq;
  logic [7:0]  tx_tdata, rx_tdata;
  logic        tx_tvalid, tx_tlast, tx_tready, rx_tvalid, rx_tlast;
  // the loop: one byte a clock, and a gap after each frame as the MAC leaves one
  int gap = 0;
  assign tx_tready = gap == 0;
  always_ff @(posedge mclk) begin
    rx_tvalid <= tx_tvalid && tx_tready; rx_tdata <= tx_tdata; rx_tlast <= tx_tlast;
    if (tx_tvalid && tx_tready && tx_tlast) gap <= 12; else if (gap != 0) gap <= gap - 1;
  end
  z86_vc707_ne2000 dut (.clk, .rst, .sel, .io_read, .io_write, .io_address, .io_writedata, .q, .irq,
      .mac_rx_clk(mclk), .mac_rx_rst(rst), .rx_tdata, .rx_tvalid, .rx_tlast, .rx_tuser(1'b0),
      .mac_tx_clk(mclk), .mac_tx_rst(rst), .tx_tdata, .tx_tvalid, .tx_tlast, .tx_tready);

  task automatic outb(input logic [4:0] a, input logic [7:0] d);
    @(posedge clk); #1 sel = 1; io_write = 1; io_address = a; io_writedata = d;
    @(posedge clk); #1 sel = 0; io_write = 0;
    repeat (6) @(posedge clk);
  endtask
  task automatic inb(input logic [4:0] a, output logic [7:0] d);
    @(posedge clk); #1 sel = 1; io_read = 1; io_address = a;
    @(negedge clk); d = q;                  // registered by the bus in this cycle
    @(posedge clk); #1 sel = 0; io_read = 0;
    repeat (6) @(posedge clk);
  endtask
  int errors = 0;
  task automatic check(input string what, input logic [31:0] got, input logic [31:0] want);
    if (got !== want) begin $display("FAIL %s: %h, expected %h", what, got, want); errors++; end
  endtask
  localparam logic [7:0] MACB [6] = '{8'h02, 8'h7a, 8'h38, 8'h36, 8'h00, 8'h01};

  task automatic dma(input logic [15:0] addr, input logic [15:0] n, input bit wr);
    outb(5'h00, 8'h22);                     // page 0, start, no DMA
    outb(5'h0a, n[7:0]); outb(5'h0b, n[15:8]);
    outb(5'h08, addr[7:0]); outb(5'h09, addr[15:8]);
    outb(5'h00, wr ? 8'h12 : 8'h0a);
  endtask
  // a frame of n bytes to `dst`, the bytes after the addresses counting from `seed`
  task automatic send(input logic [47:0] dst, input int n, input logic [7:0] seed);
    logic [7:0] b;
    dma(16'h4000, 16'(n), 1);
    for (int i = 0; i < n; i++) begin
      b = i < 6 ? dst[8*(5-i) +: 8] : i < 12 ? MACB[i-6] : 8'(seed + i);
      outb(5'h10 + 5'(i & 1), b);
    end
    outb(5'h04, 8'h40); outb(5'h05, n[7:0]); outb(5'h06, n[15:8]);
    outb(5'h00, 8'h26);                     // transmit
    do inb(5'h07, rd); while (!rd[1]);
    outb(5'h07, 8'h02);
  endtask
  // the frame at the ring's read position: checked against what send() made, BNRY moved on
  logic [7:0] rpage;
  task automatic receive(input logic [47:0] dst, input int n, input logic [7:0] seed);
    logic [7:0] st, nx, l0, l1, b, want;
    for (int t = 0; t < 4000; t++) begin inb(5'h07, rd); if (rd[0]) break; end
    check("PRX", rd[0], 1);
    outb(5'h07, 8'h01);
    dma({rpage, 8'h00}, 16'd4, 0);
    inb(5'h10, st); inb(5'h11, nx); inb(5'h10, l0); inb(5'h11, l1);
    check("header status", st & 8'h01, 1);
    check("header length", {l1, l0}, n + 4);
    dma({rpage, 8'h04}, 16'(n), 0);
    for (int i = 0; i < n; i++) begin
      inb(5'h10 + 5'(i & 1), b);
      want = i < 6 ? dst[8*(5-i) +: 8] : i < 12 ? MACB[i-6] : 8'(seed + i);
      if (b !== want) begin $display("FAIL frame byte %0d: %h, expected %h", i, b, want); errors++; break; end
    end
    rpage = nx;
    outb(5'h03, nx == 8'h46 ? 8'h7f : nx - 8'd1);
  endtask

  logic [7:0] b, cur;
  initial begin
    repeat (20) @(posedge clk); rst = 0; repeat (20) @(posedge clk);
    inb(5'h1f, b);                          // reset
    inb(5'h07, b); check("ISR after reset", b, 8'h80);
    outb(5'h00, 8'h21); outb(5'h0e, 8'h49);
    // the PROM, a byte read of each word as drivers do: the address, the 'W's in words 14 and 15
    dma(16'h0000, 16'd32, 0);
    for (int i = 0; i < 16; i++) begin
      inb(5'h10, b);
      if (i < 6) check("PROM", b, MACB[i]);
      if (i >= 14) check("PROM signature", b, 8'h57);
    end
    inb(5'h07, b); check("RDC", b[6], 1);
    // as a driver sets the card up
    outb(5'h0c, 8'h04);                     // RCR: broadcasts
    outb(5'h0d, 8'h00);                     // TCR: normal
    outb(5'h01, 8'h46); outb(5'h02, 8'h80); outb(5'h03, 8'h46);
    outb(5'h07, 8'hff); outb(5'h0f, 8'h1f);
    outb(5'h00, 8'h61);                     // page 1
    for (int i = 0; i < 6; i++) outb(5'h01 + 5'(i), MACB[i]);
    outb(5'h07, 8'h47);
    inb(5'h03, b); check("PAR2 read back", b, 8'h38);
    outb(5'h00, 8'h22);
    rpage = 8'h47;
    // out and back
    send(48'h027a38360001, 60, 8'h10); receive(48'h027a38360001, 60, 8'h10);
    check("irq", irq, 0);
    send(48'hffffffffffff, 61, 8'h33); receive(48'hffffffffffff, 61, 8'h33);
    send(48'h027a38360001, 1514, 8'h77); receive(48'h027a38360001, 1514, 8'h77);
    // not ours: nothing arrives
    send(48'h020000000099, 64, 8'h01);
    repeat (3000) @(posedge clk);
    inb(5'h07, b); check("filtered frame", b[0], 0);
    // round the ring: 60 frames of 600 bytes pass PSTOP several times
    for (int k = 0; k < 60; k++) begin send(48'h027a38360001, 600 + k, 8'(k)); receive(48'h027a38360001, 600 + k, 8'(k)); end
    // the ring full: frames sent and none read, until OVW
    for (int k = 0; k < 16; k++) send(48'h027a38360001, 1500, 8'h55);
    repeat (40000) @(posedge clk);
    inb(5'h07, b); check("OVW", b[4], 1);
    outb(5'h00, 8'h62); inb(5'h07, cur); outb(5'h00, 8'h22);
    if (cur == rpage) begin $display("FAIL: CURR ran into the read position"); errors++; end
    // and what did get in is still good
    receive(48'h027a38360001, 1500, 8'h55);
    if (errors == 0) $display("PASS"); else $display("%0d ERRORS", errors);
    $finish;
  end
  initial begin #2s; $display("FAIL: timeout"); $finish; end
endmodule
