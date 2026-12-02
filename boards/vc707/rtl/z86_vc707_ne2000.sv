// SPDX-License-Identifier: Apache-2.0
//
// z86_vc707_ne2000: an NE2000 network card for the PC, on legend64's Ethernet MAC.
//
// What a driver sees is the NE2000: the DP8390's registers at +0..15 (three pages), the data
// port at +16..23 through which the card's memory is read and written ("remote DMA"), the reset
// port at +24..31, the address PROM at 0x0000 and 16 KiB of packet memory at 0x4000..0x7FFF
// with the receive ring in it. What is under it is not a DP8390: frames go to and come from the
// byte streams of legend_sgmii (LiteEth's SGMII PHY and eth_mac_1g), which pads short frames,
// makes and checks the frame check sequence and keeps the gap between frames; they cross
// between the MAC's two clocks and the system clock in legend64's packet FIFOs (legend_eth.sv),
// a frame at a time.
//
// As on the card: a received frame is stored in the ring from CURR in 256-byte pages behind a
// four-byte header (status, next page, length including the header), CURR moves on, and the ring
// is full when the next page would be BNRY (the frame is dropped, OVW is set). The frame check
// sequence is not stored. Accepted are frames to the station address, broadcasts if RCR says
// so, all multicasts if RCR accepts multicasts (the hash filter is not looked at), everything
// in promiscuous mode. A transmission is TBCR bytes from page TPSR. With TCR in a loopback
// mode nothing is sent. Of the interrupt causes, PRX, PTX, OVW, RDC and RST are made.
//
// The I/O bus cannot wait, so what the data port will give next is fetched ahead. With DCR's
// word bit set the data port moves two bytes of the card's memory an access, as the NE2000's
// 16-bit port does: the PC's bus brings a word access as two byte accesses, to +16 and +17, of
// which the first gives or takes the low byte and steps the address by two, the second the
// high byte; a byte access to +16 alone has the low byte and steps by two all the same.
module z86_vc707_ne2000 #(
    parameter logic [47:0] MAC = 48'h02_7a_38_36_00_01     // station address, first byte highest
) (
    input  logic        clk,
    input  logic        rst,

    input  logic        sel,           // an access to +0..31
    input  logic        io_read,
    input  logic        io_write,
    input  logic [4:0]  io_address,
    input  logic [7:0]  io_writedata,
    output logic [7:0]  q,             // combinational: the port read now
    output logic        irq,

    // receive stream from the MAC, on its receive clock; tuser with tlast marks a bad frame
    input  logic        mac_rx_clk,
    input  logic        mac_rx_rst,
    input  logic [7:0]  rx_tdata,
    input  logic        rx_tvalid,
    input  logic        rx_tlast,
    input  logic        rx_tuser,
    // transmit stream to the MAC, on its transmit clock
    input  logic        mac_tx_clk,
    input  logic        mac_tx_rst,
    output logic [7:0]  tx_tdata,
    output logic        tx_tvalid,
    output logic        tx_tlast,
    input  logic        tx_tready
);
  // ------------------------------------------------------------------ registers
  logic [7:0]  cr, pstart, pstop, bnry, tpsr, isr, rcr, tcr, dcr, imr, curr, tsr, rsr;
  logic [15:0] tbcr, rsar, rbcr;
  logic [7:0]  par [0:5];
  logic [7:0]  mar [0:7];
  logic [1:0]  page;
  assign page = cr[7:6];
  assign irq  = |(isr[6:0] & imr[6:0]);

  // ------------------------------------------------------------------ card memory
  // 16 KiB, one write and one read at a time: the host's port before the frame engines
  logic [7:0]  mem [0:16383];
  logic [13:0] mem_wa, mem_ra;
  logic [7:0]  mem_wd, mem_q;
  logic        mem_we, mem_re;
  always_ff @(posedge clk) begin
    if (mem_we) mem[mem_wa] <= mem_wd;
    if (mem_re) mem_q <= mem[mem_ra];
  end

  // the address PROM: each byte twice, the station address and the two 'W's that say NE2000
  function automatic logic [7:0] prom(input logic [4:0] a);
    case (a[4:1])
      4'd0: prom = MAC[47:40];
      4'd1: prom = MAC[39:32];
      4'd2: prom = MAC[31:24];
      4'd3: prom = MAC[23:16];
      4'd4: prom = MAC[15:8];
      4'd5: prom = MAC[7:0];
      4'd14, 4'd15: prom = 8'h57;
      default: prom = 8'h00;
    endcase
  endfunction

  // ------------------------------------------------------------------ the host's data port
  logic        host_rd, host_wr, host_data, host_reg, host_reset;
  assign host_data  = sel && io_address[4:3] == 2'b10;
  assign host_reset = sel && io_address[4:3] == 2'b11;
  assign host_reg   = sel && !io_address[4];
  assign host_rd    = host_data && io_read;
  assign host_wr    = host_data && io_write;

  logic [7:0]  dma_q;           // the byte the data port gives next
  logic [7:0]  dma_q1, dma_hi;  // word mode: the byte after it; the high byte of the word last begun
  logic [2:0]  pf;              // fetching them: 1 address out, 2 data in, 3 and 4 the same for the second
  logic        pf_req;
  logic        wordm;
  logic [15:0] wr_hi_addr;      // word mode: where the high byte of the word being written goes
  assign wordm = dcr[0];
  logic        rsar_in_mem, rsar_in_prom;
  assign rsar_in_mem  = rsar[15:14] == 2'b01;
  assign rsar_in_prom = rsar[15:5] == 11'd0;

  // remote DMA address after a byte: the ring wraps at PSTOP
  function automatic logic [15:0] dma_next(input logic [15:0] a);
    logic [15:0] n;
    n = a + 16'd1;
    if (n == {pstop, 8'h00}) n = {pstart, 8'h00};
    return n;
  endfunction
  logic [15:0] rsar1;           // the byte after rsar
  assign rsar1 = dma_next(rsar);
  function automatic logic [7:0] card_byte(input logic [15:0] a, input logic [7:0] m);
    return a[15:5] == 11'd0 ? prom(a[4:0]) : a[15:14] == 2'b01 ? m : 8'hff;
  endfunction
  logic data_lo, data_hi;       // the access is the low (or only) byte, or a word's high byte
  assign data_hi = wordm && io_address[0];
  assign data_lo = !data_hi;

  // ------------------------------------------------------------------ receive: MAC clock side
  // The stream's bytes, eight to a word: [63:0] the bytes (the first lowest), [66:64] how many
  // less one, [67] the frame's last word. A frame is committed whole or not at all.
  logic [71:0] rxw_d;
  logic        rxw_v, rxw_commit, rxw_abort, rxw_full;
  logic [63:0] rx_acc;
  logic [2:0]  rx_n;
  logic        rx_drop;         // the rest of this frame is not wanted
  always_ff @(posedge mac_rx_clk) begin
    rxw_v <= 1'b0; rxw_commit <= 1'b0; rxw_abort <= 1'b0;
    if (mac_rx_rst) begin
      rx_n <= '0; rx_drop <= 1'b0; rx_acc <= '0;
    end else if (rx_tvalid) begin
      rx_acc[8*rx_n +: 8] <= rx_tdata;
      if (rx_tlast) begin
        rx_n    <= '0;
        rx_drop <= 1'b0;
        if (rx_drop || rx_tuser || rxw_full) rxw_abort <= 1'b1;
        else begin
          rxw_d <= {4'b0, 1'b1, rx_n, 64'h0};
          rxw_d[63:0] <= rx_acc;
          rxw_d[8*rx_n +: 8] <= rx_tdata;
          rxw_v <= 1'b1; rxw_commit <= 1'b1;
        end
      end else begin
        rx_n <= rx_n + 1'b1;
        if (rx_n == 3'd7) begin
          if (rxw_full) rx_drop <= 1'b1;
          else if (!rx_drop) begin
            rxw_d <= {4'b0, 1'b0, 3'd7, rx_tdata, rx_acc[55:0]};
            rxw_v <= 1'b1;
          end
        end
      end
    end
  end

  logic [71:0] rxr_d;
  logic        rxr_v, rxr_ready;
  legend_pkt_fifo #(.AW(10)) u_rxf (
      .wclk(mac_rx_clk), .wrst(mac_rx_rst), .w_valid(rxw_v), .w_data(rxw_d), .w_commit(rxw_commit),
      .w_abort(rxw_abort), .w_patch(1'b0), .w_patch_idx('0), .w_full(rxw_full), .w_free(),
      .rclk(clk), .rrst(rst), .r_valid(rxr_v), .r_data(rxr_d), .r_ready(rxr_ready));

  // ------------------------------------------------------------------ transmit: MAC clock side
  logic [71:0] txw_d, txr_d;
  logic        txw_v, txw_commit, txw_full, txr_v, txr_ready;
  legend_pkt_fifo #(.AW(9)) u_txf (
      .wclk(clk), .wrst(rst), .w_valid(txw_v), .w_data(txw_d), .w_commit(txw_commit),
      .w_abort(1'b0), .w_patch(1'b0), .w_patch_idx('0), .w_full(txw_full), .w_free(),
      .rclk(mac_tx_clk), .rrst(mac_tx_rst), .r_valid(txr_v), .r_data(txr_d), .r_ready(txr_ready));
  logic [2:0] tx_i;
  assign tx_tdata  = txr_d[8*tx_i +: 8];
  assign tx_tvalid = txr_v;
  assign tx_tlast  = txr_d[67] && tx_i == txr_d[66:64];
  assign txr_ready = tx_tready && tx_i == txr_d[66:64];
  always_ff @(posedge mac_tx_clk) begin
    if (mac_tx_rst) tx_i <= '0;
    else if (txr_v && tx_tready) tx_i <= tx_i == txr_d[66:64] ? 3'd0 : tx_i + 1'b1;
  end

  // ------------------------------------------------------------------ the frame engines
  // receive: a FIFO word's bytes into the ring, then the header
  typedef enum logic [3:0] {R_IDLE, R_BYTES, R_SKIP, R_HDR0, R_HDR1, R_HDR2, R_HDR3, R_DONE} rst_e;
  rst_e        rs;
  logic [15:0] r_wp;            // where the next byte goes
  logic [15:0] r_len;           // bytes of the frame so far
  logic [2:0]  r_i;
  logic        r_first, r_multi, r_accept_w, r_ovw, r_wr;
  logic [7:0]  r_next;          // the page after the frame
  logic [47:0] r_dst;
  assign r_dst = {rxr_d[7:0], rxr_d[15:8], rxr_d[23:16], rxr_d[31:24], rxr_d[39:32], rxr_d[47:40]};
  assign r_accept_w = rcr[4] || r_dst == {par[0], par[1], par[2], par[3], par[4], par[5]}
                      || (&r_dst && rcr[2]) || (rxr_d[0] && !(&r_dst) && rcr[3]);
  function automatic logic [7:0] page_after(input logic [7:0] p);
    return (p + 8'd1 == pstop) ? pstart : p + 8'd1;
  endfunction

  // transmit: TBCR bytes from page TPSR into FIFO words
  typedef enum logic [2:0] {T_IDLE, T_ADDR, T_DATA, T_PUSH, T_END} tst_e;
  tst_e        ts;
  logic [15:0] t_ra, t_left;
  logic [63:0] t_acc;
  logic [2:0]  t_n;
  logic        t_rd;            // the engine reads a byte this clock

  // memory ports: the host first
  logic        host_mem_wr, pf_rd;
  logic [15:0] host_wa;
  assign host_wa     = data_hi ? wr_hi_addr : rsar;
  assign host_mem_wr = host_wr && cr[5:3] == 3'b010 && host_wa[15:14] == 2'b01;
  assign pf_rd       = pf == 3'd1 || pf == 3'd3;
  assign r_wr        = (rs == R_BYTES || rs == R_HDR0 || rs == R_HDR1 || rs == R_HDR2 || rs == R_HDR3)
                       && !host_mem_wr && (rs != R_BYTES || (rxr_v && !r_ovw));
  assign t_rd        = ts == T_ADDR && !pf_rd;
  assign mem_we = host_mem_wr || r_wr;
  assign mem_wa = host_mem_wr ? host_wa[13:0] : r_wp[13:0];
  assign mem_wd = host_mem_wr ? io_writedata
                : rs == R_HDR0 ? {2'b00, r_multi, 4'b0000, 1'b1}
                : rs == R_HDR1 ? r_next
                : rs == R_HDR2 ? r_len[7:0]
                : rs == R_HDR3 ? r_len[15:8]
                : rxr_d[8*r_i +: 8];
  assign mem_re = pf_rd || t_rd;
  assign mem_ra = pf_rd ? (pf == 3'd3 ? rsar1[13:0] : rsar[13:0]) : t_ra[13:0];
  assign rxr_ready = (rs == R_BYTES || rs == R_SKIP) && rxr_v
                     && (rs == R_SKIP || r_ovw || (r_wr && r_i == rxr_d[66:64]));

  // ------------------------------------------------------------------ read data
  always_comb begin
    q = 8'h00;
    if (io_address[4:3] == 2'b10) q = data_hi ? dma_hi : dma_q;
    else if (io_address[4]) q = 8'h00;
    else if (io_address[3:0] == 4'h0) q = cr;
    else unique case (page)
      2'd0: unique case (io_address[3:0])
        4'h1: q = curr;                          // CLDA0/1: where the ring stands
        4'h2: q = 8'h00;
        4'h3: q = bnry;
        4'h4: q = tsr;
        4'h7: q = isr;
        4'h8: q = rsar[7:0];
        4'h9: q = rsar[15:8];
        4'hc: q = rsr;
        default: q = 8'h00;
      endcase
      2'd1: unique case (io_address[3:0])
        4'h1, 4'h2, 4'h3, 4'h4, 4'h5, 4'h6: q = par[io_address[2:0] - 3'd1];
        4'h7: q = curr;
        default: q = mar[io_address[2:0]];
      endcase
      default: unique case (io_address[3:0])
        4'h1: q = pstart;
        4'h2: q = pstop;
        4'h4: q = tpsr;
        4'hc: q = rcr;
        4'hd: q = tcr;
        4'he: q = dcr;
        4'hf: q = imr;
        default: q = 8'h00;
      endcase
    endcase
  end

  // ------------------------------------------------------------------ everything clocked
  logic running;
  assign running = cr[1] && !cr[0];

  always_ff @(posedge clk) begin
    txw_v <= 1'b0; txw_commit <= 1'b0;
    if (rst) begin
      cr <= 8'h21; pstart <= 8'h46; pstop <= 8'h80; bnry <= 8'h46; tpsr <= 8'h40; isr <= 8'h80;
      rcr <= '0; tcr <= '0; dcr <= '0; imr <= '0; curr <= 8'h47; tsr <= '0; rsr <= '0;
      tbcr <= '0; rsar <= '0; rbcr <= '0;
      for (int i = 0; i < 6; i++) par[i] <= '0;
      for (int i = 0; i < 8; i++) mar[i] <= '0;
      dma_q <= '0; dma_q1 <= '0; dma_hi <= '0; wr_hi_addr <= '0; pf <= '0; pf_req <= 1'b0;
      rs <= R_IDLE; r_wp <= '0; r_len <= '0; r_i <= '0; r_first <= 1'b0; r_multi <= 1'b0; r_ovw <= 1'b0;
      r_next <= '0;
      ts <= T_IDLE; t_ra <= '0; t_left <= '0; t_acc <= '0; t_n <= '0;
    end else begin
      // ---- the byte ahead for the data port
      if (pf == 3'd1) pf <= 3'd2;
      else if (pf == 3'd2) begin
        dma_q <= card_byte(rsar, mem_q);
        pf    <= 3'd3;
      end else if (pf == 3'd3) pf <= 3'd4;
      else if (pf == 3'd4) begin
        dma_q1 <= card_byte(rsar1, mem_q);
        pf     <= 3'd0;
      end else if (pf_req) begin pf <= 3'd1; pf_req <= 1'b0; end

      // ---- the host
      if (host_reset && (io_read || io_write)) begin
        cr <= 8'h21; isr <= 8'h80; imr <= '0;
      end
      if (((host_rd && cr[5:3] == 3'b001) || (host_wr && cr[5:3] == 3'b010)) && data_lo) begin
        if (wordm) begin
          rsar       <= dma_next(rsar1);
          rbcr       <= rbcr <= 16'd2 ? 16'd0 : rbcr - 16'd2;
          dma_hi     <= dma_q1;
          wr_hi_addr <= rsar1;
          if (rbcr <= 16'd2) isr[6] <= 1'b1;               // remote DMA complete
        end else begin
          rsar <= rsar1;
          rbcr <= rbcr - 16'd1;
          if (rbcr == 16'd1) isr[6] <= 1'b1;
        end
        if (host_rd) pf_req <= 1'b1;
      end
      if (host_reg && io_write) begin
        if (io_address[3:0] == 4'h0) begin
          cr <= {io_writedata[7:3], io_writedata[2] | cr[2], io_writedata[1:0]};
          if (io_writedata[5:3] == 3'b001) pf_req <= 1'b1;
          if (io_writedata[1] && !io_writedata[0]) isr[7] <= 1'b0;
          if (io_writedata[0]) isr[7] <= 1'b1;
        end else unique case (page)
          2'd0: unique case (io_address[3:0])
            4'h1: pstart <= io_writedata;
            4'h2: pstop  <= io_writedata;
            4'h3: bnry   <= io_writedata;
            4'h4: tpsr   <= io_writedata;
            4'h5: tbcr[7:0]  <= io_writedata;
            4'h6: tbcr[15:8] <= io_writedata;
            4'h7: isr <= isr & ~{1'b0, io_writedata[6:0]};
            4'h8: rsar[7:0]  <= io_writedata;
            4'h9: rsar[15:8] <= io_writedata;
            4'ha: rbcr[7:0]  <= io_writedata;
            4'hb: rbcr[15:8] <= io_writedata;
            4'hc: rcr <= io_writedata;
            4'hd: tcr <= io_writedata;
            4'he: dcr <= io_writedata;
            default: imr <= io_writedata;
          endcase
          2'd1: unique case (io_address[3:0])
            4'h1, 4'h2, 4'h3, 4'h4, 4'h5, 4'h6: par[io_address[2:0] - 3'd1] <= io_writedata;
            4'h7: curr <= io_writedata;
            default: mar[io_address[2:0]] <= io_writedata;
          endcase
          default: ;
        endcase
      end

      // ---- receive
      unique case (rs)
        R_IDLE: if (rxr_v) begin
          r_wp    <= {curr, 8'h04};
          r_len   <= 16'd0;
          r_i     <= '0;
          r_ovw   <= 1'b0;
          r_multi <= rxr_d[0];
          rs      <= (running && r_accept_w) ? R_BYTES : R_SKIP;
        end
        R_SKIP: if (rxr_v && rxr_d[67]) rs <= R_IDLE;
        R_BYTES: if (rxr_v) begin
          if (r_ovw) begin
            if (rxr_d[67]) begin isr[4] <= 1'b1; rs <= R_IDLE; end
          end else if (r_wr) begin
            r_len <= r_len + 16'd1;
            r_i   <= r_i == rxr_d[66:64] ? 3'd0 : r_i + 1'b1;
            if (r_wp[7:0] == 8'hff) begin
              // into the next page, which must not be the one the driver has yet to read
              if (page_after(r_wp[15:8]) == bnry) r_ovw <= 1'b1;
              r_wp <= {page_after(r_wp[15:8]), 8'h00};
            end else r_wp <= r_wp + 16'd1;
            if (r_i == rxr_d[66:64] && rxr_d[67]) begin
              // the frame is in: its header goes to the first page
              r_next <= (r_wp[7:0] == 8'hff) ? page_after(page_after(r_wp[15:8])) : page_after(r_wp[15:8]);
              rs     <= R_DONE;
            end
          end
        end
        R_DONE: begin
          if (r_ovw || r_next == bnry) begin isr[4] <= 1'b1; rs <= R_IDLE; end
          else begin
            r_len <= r_len + 16'd4;
            r_wp  <= {curr, 8'h00};
            rs    <= R_HDR0;
          end
        end
        R_HDR0: if (r_wr) begin r_wp <= r_wp + 16'd1; rs <= R_HDR1; end
        R_HDR1: if (r_wr) begin r_wp <= r_wp + 16'd1; rs <= R_HDR2; end
        R_HDR2: if (r_wr) begin r_wp <= r_wp + 16'd1; rs <= R_HDR3; end
        R_HDR3: if (r_wr) begin
          curr   <= r_next;
          rsr    <= {2'b00, r_multi, 4'b0000, 1'b1};
          isr[0] <= 1'b1;
          rs     <= R_IDLE;
        end
        default: rs <= R_IDLE;
      endcase

      // ---- transmit
      unique case (ts)
        T_IDLE: if (cr[2]) begin
          t_ra   <= {tpsr, 8'h00};
          t_left <= tbcr;
          t_n    <= '0;
          // nothing goes out in a loopback mode, or of an impossible length
          ts     <= (tcr[2:1] != 2'b00 || tbcr == 16'd0 || tbcr > 16'd1514) ? T_END : T_ADDR;
        end
        T_ADDR: if (t_rd) ts <= T_DATA;
        T_DATA: begin
          t_acc[8*t_n +: 8] <= mem_q;
          t_ra   <= t_ra + 16'd1;
          t_left <= t_left - 16'd1;
          if (t_n == 3'd7 || t_left == 16'd1) ts <= T_PUSH;
          else begin t_n <= t_n + 1'b1; ts <= T_ADDR; end
        end
        T_PUSH: if (!txw_full) begin
          txw_d      <= {4'b0, t_left == 16'd0, t_n, t_acc};
          txw_v      <= 1'b1;
          txw_commit <= t_left == 16'd0;
          t_n        <= '0;
          ts         <= t_left == 16'd0 ? T_END : T_ADDR;
        end
        T_END: begin
          cr[2]  <= 1'b0;
          tsr    <= 8'h01;
          isr[1] <= 1'b1;
          ts     <= T_IDLE;
        end
        default: ts <= T_IDLE;
      endcase
    end
  end
endmodule
