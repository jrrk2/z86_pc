// SPDX-License-Identifier: Apache-2.0
//
// z86_vc707_keys: the board's USB UART as the PC's keyboard.
//
// Each character received (8N1, the same line COM1's receiver listens to) becomes the PS/2
// (scan code set 2) bytes of pressing and releasing the key that types it on a US keyboard:
// with Shift for capitals and the upper symbols, with Ctrl for the control characters that
// are not keys of their own, and the cursor keys for the terminal's ESC [ A..D. An ESC that
// nothing follows within a fiftieth of a second is the Escape key.
//
// The bytes are handed over one at a time (sc_valid/sc_ready), the next only when the PS/2
// device has sent the last (ps2_idle): characters wait in a 64 character queue meanwhile, and
// are dropped when it is full.
module z86_vc707_keys #(
    parameter int unsigned CLK_HZ = 25_000_000,
    parameter int unsigned BAUD   = 115_200
) (
    input  logic       clk,
    input  logic       rst,
    input  logic       rx,
    input  logic       ps2_idle,
    output logic       sc_valid,
    output logic [7:0] sc_data,
    input  logic       sc_ready
);
  // ------------------------------------------------------------------ receiver
  localparam int unsigned DIV = CLK_HZ / BAUD;
  logic [1:0]  rx_s;
  logic [15:0] rx_cnt;
  logic [3:0]  rx_bit;
  logic [7:0]  rx_sh;
  logic        rx_busy, ch_valid;
  logic [7:0]  ch;
  always_ff @(posedge clk) begin
    rx_s <= {rx_s[0], rx};
    ch_valid <= 1'b0;
    if (rst) begin
      rx_busy <= 1'b0; rx_cnt <= '0; rx_bit <= '0; rx_sh <= '0; ch <= '0;
    end else if (!rx_busy) begin
      if (!rx_s[1]) begin rx_busy <= 1'b1; rx_cnt <= 16'(DIV / 2); rx_bit <= '0; end
    end else if (rx_cnt != 0) rx_cnt <= rx_cnt - 1'b1;
    else begin
      rx_cnt <= 16'(DIV - 1);
      rx_bit <= rx_bit + 1'b1;
      if (rx_bit == 4'd0) begin
        if (rx_s[1]) rx_busy <= 1'b0;             // not a start bit after all
      end else if (rx_bit <= 4'd8) rx_sh <= {rx_s[1], rx_sh[7:1]};
      else begin
        rx_busy <= 1'b0;
        if (rx_s[1]) begin ch <= rx_sh; ch_valid <= 1'b1; end
      end
    end
  end

  // ------------------------------------------------------------------ queue of characters
  logic [7:0] q [0:63];
  logic [6:0] q_wr, q_rd;
  logic [7:0] q_out;
  logic       q_empty, q_full, q_pop;
  assign q_empty = q_wr == q_rd;
  assign q_full  = q_wr[5:0] == q_rd[5:0] && q_wr[6] != q_rd[6];
  assign q_out   = q[q_rd[5:0]];
  always_ff @(posedge clk) begin
    if (ch_valid && !q_full) q[q_wr[5:0]] <= ch;
    if (rst) begin q_wr <= '0; q_rd <= '0; end
    else begin
      if (ch_valid && !q_full) q_wr <= q_wr + 1'b1;
      if (q_pop) q_rd <= q_rd + 1'b1;
    end
  end

  // ------------------------------------------------------------------ character to key
  // {known, Shift, the key's code}
  function automatic logic [9:0] key_of(input logic [6:0] c);
    case (c)
      "a", "A": key_of = {1'b1, c == "A", 8'h1c};  "b", "B": key_of = {1'b1, c == "B", 8'h32};
      "c", "C": key_of = {1'b1, c == "C", 8'h21};  "d", "D": key_of = {1'b1, c == "D", 8'h23};
      "e", "E": key_of = {1'b1, c == "E", 8'h24};  "f", "F": key_of = {1'b1, c == "F", 8'h2b};
      "g", "G": key_of = {1'b1, c == "G", 8'h34};  "h", "H": key_of = {1'b1, c == "H", 8'h33};
      "i", "I": key_of = {1'b1, c == "I", 8'h43};  "j", "J": key_of = {1'b1, c == "J", 8'h3b};
      "k", "K": key_of = {1'b1, c == "K", 8'h42};  "l", "L": key_of = {1'b1, c == "L", 8'h4b};
      "m", "M": key_of = {1'b1, c == "M", 8'h3a};  "n", "N": key_of = {1'b1, c == "N", 8'h31};
      "o", "O": key_of = {1'b1, c == "O", 8'h44};  "p", "P": key_of = {1'b1, c == "P", 8'h4d};
      "q", "Q": key_of = {1'b1, c == "Q", 8'h15};  "r", "R": key_of = {1'b1, c == "R", 8'h2d};
      "s", "S": key_of = {1'b1, c == "S", 8'h1b};  "t", "T": key_of = {1'b1, c == "T", 8'h2c};
      "u", "U": key_of = {1'b1, c == "U", 8'h3c};  "v", "V": key_of = {1'b1, c == "V", 8'h2a};
      "w", "W": key_of = {1'b1, c == "W", 8'h1d};  "x", "X": key_of = {1'b1, c == "X", 8'h22};
      "y", "Y": key_of = {1'b1, c == "Y", 8'h35};  "z", "Z": key_of = {1'b1, c == "Z", 8'h1a};
      "0", ")": key_of = {1'b1, c == ")", 8'h45};  "1", "!": key_of = {1'b1, c == "!", 8'h16};
      "2", "@": key_of = {1'b1, c == "@", 8'h1e};  "3", "#": key_of = {1'b1, c == "#", 8'h26};
      "4", "$": key_of = {1'b1, c == "$", 8'h25};  "5", "%": key_of = {1'b1, c == "%", 8'h2e};
      "6", "^": key_of = {1'b1, c == "^", 8'h36};  "7", "&": key_of = {1'b1, c == "&", 8'h3d};
      "8", "*": key_of = {1'b1, c == "*", 8'h3e};  "9", "(": key_of = {1'b1, c == "(", 8'h46};
      "`", "~": key_of = {1'b1, c == "~", 8'h0e};  "-", "_": key_of = {1'b1, c == "_", 8'h4e};
      "=", "+": key_of = {1'b1, c == "+", 8'h55};  "[", "{": key_of = {1'b1, c == "{", 8'h54};
      "]", "}": key_of = {1'b1, c == "}", 8'h5b};  "\\", "|": key_of = {1'b1, c == "|", 8'h5d};
      ";", ":": key_of = {1'b1, c == ":", 8'h4c};  "'", "\"": key_of = {1'b1, c == "\"", 8'h52};
      ",", "<": key_of = {1'b1, c == "<", 8'h41};  ".", ">": key_of = {1'b1, c == ">", 8'h49};
      "/", "?": key_of = {1'b1, c == "?", 8'h4a};
      " ":      key_of = {2'b10, 8'h29};
      7'h0d, 7'h0a: key_of = {2'b10, 8'h5a};       // Enter
      7'h08, 7'h7f: key_of = {2'b10, 8'h66};       // Backspace
      7'h09:    key_of = {2'b10, 8'h0d};           // Tab
      7'h1b:    key_of = {2'b10, 8'h76};           // Escape
      default:  key_of = 10'h000;
    endcase
  endfunction

  // ------------------------------------------------------------------ the bytes of a key
  typedef enum logic [3:0] {S_IDLE, S_ESC, S_CSI, S_MOD, S_EXT, S_MAKE, S_EXT2, S_BRK, S_CODE, S_MODBRK, S_MODCODE,
                            S_SEND} st_e;
  st_e         st, after;
  logic [7:0]  code, modk;             // the key; Shift (12) or Ctrl (14), or 0
  logic        ext;                    // an E0 key
  logic [19:0] esc_t;
  localparam int unsigned ESC_WAIT = CLK_HZ / 50;
  logic [9:0]  k;
  logic [6:0]  kc;
  // a control character that is not a key of its own is Ctrl and its letter
  assign kc = (q_out[6:0] < 7'h20 && q_out[6:0] != 7'h08 && q_out[6:0] != 7'h09 && q_out[6:0] != 7'h0a
               && q_out[6:0] != 7'h0d && q_out[6:0] != 7'h1b) ? (q_out[6:0] | 7'h60) : q_out[6:0];
  assign k  = key_of(kc);

  always_ff @(posedge clk) begin
    q_pop <= 1'b0;
    if (rst) begin
      st <= S_IDLE; after <= S_IDLE; code <= '0; modk <= '0; ext <= 1'b0; esc_t <= '0;
      sc_valid <= 1'b0; sc_data <= '0;
    end else begin
      unique case (st)
        S_IDLE: if (!q_empty && !q_pop) begin
          q_pop <= 1'b1;
          ext   <= 1'b0;
          if (q_out[6:0] == 7'h1b) begin esc_t <= '0; st <= S_ESC; end
          else if (k[9]) begin
            code <= k[7:0];
            modk <= kc != q_out[6:0] ? 8'h14 : k[8] ? 8'h12 : 8'h00;
            st   <= S_MOD;
          end
        end
        // Escape: the key, unless "[" comes at once
        S_ESC: begin
          esc_t <= esc_t + 1'b1;
          if (!q_empty && !q_pop) begin
            if (q_out == "[") begin q_pop <= 1'b1; esc_t <= '0; st <= S_CSI; end
            else begin code <= 8'h76; modk <= 8'h00; st <= S_MOD; end
          end else if (esc_t == 20'(ESC_WAIT)) begin code <= 8'h76; modk <= 8'h00; st <= S_MOD; end
        end
        S_CSI: begin
          esc_t <= esc_t + 1'b1;
          if (!q_empty && !q_pop) begin
            q_pop <= 1'b1;
            modk  <= 8'h00;
            ext   <= 1'b1;
            st    <= S_MOD;
            unique case (q_out)
              "A": code <= 8'h75;      // up
              "B": code <= 8'h72;      // down
              "C": code <= 8'h74;      // right
              "D": code <= 8'h6b;      // left
              "H": code <= 8'h6c;      // Home
              "F": code <= 8'h69;      // End
              default: st <= S_IDLE;
            endcase
          end else if (esc_t == 20'(ESC_WAIT)) st <= S_IDLE;
        end
        S_MOD:     if (modk != 0) begin sc_data <= modk; after <= S_EXT; st <= S_SEND; end else st <= S_EXT;
        S_EXT:     if (ext) begin sc_data <= 8'he0; after <= S_MAKE; st <= S_SEND; end else st <= S_MAKE;
        S_MAKE:    begin sc_data <= code; after <= S_EXT2; st <= S_SEND; end
        S_EXT2:    if (ext) begin sc_data <= 8'he0; after <= S_BRK; st <= S_SEND; end else st <= S_BRK;
        S_BRK:     begin sc_data <= 8'hf0; after <= S_CODE; st <= S_SEND; end
        S_CODE:    begin sc_data <= code; after <= S_MODBRK; st <= S_SEND; end
        S_MODBRK:  if (modk != 0) begin sc_data <= 8'hf0; after <= S_MODCODE; st <= S_SEND; end else st <= S_IDLE;
        S_MODCODE: begin sc_data <= modk; after <= S_IDLE; st <= S_SEND; end
        // one byte: offered when the PS/2 device is idle, the next state when it is taken
        S_SEND: begin
          if (sc_valid && sc_ready) begin sc_valid <= 1'b0; st <= after; end
          else if (!sc_valid && ps2_idle) sc_valid <= 1'b1;
        end
        default: st <= S_IDLE;
      endcase
    end
  end
endmodule
