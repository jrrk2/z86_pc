// SPDX-License-Identifier: Apache-2.0
//
// z86_vc707_hdmi: the PC's VGA output on the VC707's HDMI connector (ADV7511, U48).
//
// The VGA core makes its pixels on the system clock, at the lower of the VGA dot clock and the
// system clock: at 25 MHz that is a pixel every clock (640 pixel modes at 59.5 Hz; the 720
// pixel text modes at 25 MHz instead of 28.3 MHz, 62 Hz instead of 70 Hz), so the system
// clock is the pixel clock and nothing is resampled. Modes with a slower dot clock repeat
// pixels.
//
// The ADV7511 takes 36 bits, 12 for each colour (R on D[35:24], G on D[23:12], B on D[11:0]);
// the 8 bits of a colour go to the top of its 12 and are repeated below. It is set up over the
// board's I2C bus (through the PCA9548 at 0x74, channel 5, to the ADV7511 at 0x39) by the
// sequence below, which is sent again about once a second so that a monitor plugged in later,
// or a transmitter that powered itself down without one, comes up too.
module z86_vc707_hdmi #(
    parameter int unsigned CLK_HZ = 25_000_000
) (
    input  logic        clk,
    input  logic        rst,
    input  logic [7:0]  vid_r, vid_g, vid_b,
    input  logic        vid_hsync, vid_vsync, vid_de,

    output logic [35:0] hdmi_d,
    output logic        hdmi_de, hdmi_hsync, hdmi_vsync,
    output logic        hdmi_clk,
    output logic        scl_t,       // 1: released (pulled up), 0: driven low
    output logic        sda_t,
    input  logic        sda_i
);
  // ------------------------------------------------------------------ video
  always_ff @(posedge clk) begin
    hdmi_d     <= vid_de ? {vid_r, vid_r[7:4], vid_g, vid_g[7:4], vid_b, vid_b[7:4]} : 36'd0;
    hdmi_de    <= vid_de;
    hdmi_hsync <= vid_hsync;
    hdmi_vsync <= vid_vsync;
  end
  // the pixel clock, inverted: the data changes on its falling edge and is taken on its rising
  ODDR #(.DDR_CLK_EDGE("SAME_EDGE")) u_clk (.Q(hdmi_clk), .C(clk), .CE(1'b1), .D1(1'b0), .D2(1'b1),
                                           .R(1'b0), .S(1'b0));

  // ------------------------------------------------------------------ I2C set-up
  localparam int N = 17;
  // {device address (7 bits), two bytes?, first byte, second byte}
  function automatic logic [23:0] step(input int i);
    case (i)
      0:  return {7'h74, 1'b0, 8'h20, 8'h00};   // I2C switch: channel 5, the ADV7511
      1:  return {7'h39, 1'b1, 8'h41, 8'h10};   // power up
      2:  return {7'h39, 1'b1, 8'h98, 8'h03};   // the values the data sheet fixes
      3:  return {7'h39, 1'b1, 8'h9a, 8'he0};
      4:  return {7'h39, 1'b1, 8'h9c, 8'h30};
      5:  return {7'h39, 1'b1, 8'h9d, 8'h61};
      6:  return {7'h39, 1'b1, 8'ha2, 8'ha4};
      7:  return {7'h39, 1'b1, 8'ha3, 8'ha4};
      8:  return {7'h39, 1'b1, 8'he0, 8'hd0};
      9:  return {7'h39, 1'b1, 8'hf9, 8'h00};
      10: return {7'h39, 1'b1, 8'h15, 8'h00};   // input: RGB 4:4:4, separate syncs
      11: return {7'h39, 1'b1, 8'h16, 8'h30};   // output: RGB 4:4:4, 8 bits a colour
      12: return {7'h39, 1'b1, 8'h17, 8'h00};   // syncs as they come
      13: return {7'h39, 1'b1, 8'h18, 8'h46};   // no colour space conversion
      14: return {7'h39, 1'b1, 8'h48, 8'h00};   // colours at the top of their 12 bits
      15: return {7'h39, 1'b1, 8'haf, 8'h14};   // DVI: no info frames wanted
      default: return {7'h39, 1'b1, 8'hd6, 8'hc0};   // do not wait for hot plug detect
    endcase
  endfunction

  // a quarter of a 100 kHz bit
  localparam int unsigned QDIV = CLK_HZ / 400_000;
  logic [$clog2(QDIV+1)-1:0] qcnt;
  logic        tick;
  always_ff @(posedge clk) begin
    if (rst || qcnt == QDIV - 1) qcnt <= '0; else qcnt <= qcnt + 1'b1;
    tick <= !rst && qcnt == QDIV - 1;
  end

  typedef enum logic [2:0] {I_WAIT, I_START, I_BITS, I_STOP, I_NEXT} ist_e;
  ist_e        ist;
  logic [4:0]  idx;
  logic [1:0]  ph;          // quarter of the bit
  logic [4:0]  bitn;        // bit of the message, 9 to a byte (the ninth is the acknowledge)
  logic [26:0] sh;          // address+write, ack, byte, ack, byte, ack
  logic [4:0]  nbits;
  logic [18:0] pause;       // in quarter bits: about 1.3 s
  logic [23:0] cur;
  assign cur = step(int'(idx));

  always_ff @(posedge clk) begin
    if (rst) begin
      ist <= I_WAIT; idx <= '0; ph <= '0; bitn <= '0; pause <= '0;
      scl_t <= 1'b1; sda_t <= 1'b1; sh <= '1; nbits <= '0;
    end else if (tick) begin
      unique case (ist)
        I_WAIT: begin
          scl_t <= 1'b1; sda_t <= 1'b1; idx <= '0;
          pause <= pause + 1'b1;
          if (&pause) ist <= I_START;
        end
        I_START: begin                      // SDA falls while SCL is high
          ph <= ph + 1'b1;
          unique case (ph)
            2'd0: begin scl_t <= 1'b1; sda_t <= 1'b1; end
            2'd1: sda_t <= 1'b0;
            2'd2: scl_t <= 1'b0;
            default: begin
              sh    <= {cur[23:17], 1'b0, 1'b1, cur[15:8], 1'b1, cur[7:0], 1'b1};
              nbits <= cur[16] ? 5'd27 : 5'd18;
              bitn  <= '0;
              ist   <= I_BITS;
            end
          endcase
        end
        I_BITS: begin
          ph <= ph + 1'b1;
          unique case (ph)
            2'd0: sda_t <= sh[26];          // 1 releases the line: a one, or room for the acknowledge
            2'd1: scl_t <= 1'b1;
            2'd2: ;
            default: begin
              scl_t <= 1'b0;
              sh    <= {sh[25:0], 1'b1};
              bitn  <= bitn + 1'b1;
              if (bitn + 1'b1 == nbits) ist <= I_STOP;
            end
          endcase
        end
        I_STOP: begin                       // SDA rises while SCL is high
          ph <= ph + 1'b1;
          unique case (ph)
            2'd0: sda_t <= 1'b0;
            2'd1: scl_t <= 1'b1;
            2'd2: sda_t <= 1'b1;
            default: ist <= I_NEXT;
          endcase
        end
        default: begin
          if (idx == N - 1) ist <= I_WAIT;
          else begin idx <= idx + 1'b1; ist <= I_START; end
        end
      endcase
    end
  end
endmodule
