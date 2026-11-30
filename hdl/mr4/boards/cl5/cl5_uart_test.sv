// =============================================================================
// FILE: hdl/mr4/boards/cl5/cl5_uart_test.sv
// Colorlight 5A-75B rev 8.0 (LFE5U-25F-6BG256C) Standalone J19 UART Hardware Test
//
// Pinout (hdl/mr4/boards/cl5/cl5_v8.lpf):
//   clk_25mhz : P6 (25 MHz board clock)
//   uart_txd  : T6 (J19 DATA_LED- -> USB-UART RX; also blinks onboard green LED)
//   uart_rxd  : R7 (J19 KEY+      <- USB-UART TX)
//
// Behavior (115,200 baud 8-N-1, DIV = 25,000,000 / 115,200 = 217, 0.006% error):
//   1. Emits "CL5 UART OK! Type to echo...\r\n" right after reset and every ~1.5s
//      while idle so opening a serial terminal at any time confirms TX immediately.
//   2. Echoes every received RX byte back over TX (expanding CR -> CR+LF and
//      deferring the periodic banner while typing) to confirm RX on R7 cleanly.
// =============================================================================

module cl5_uart_test #(
    parameter integer CLK_HZ      = 25_000_000,
    parameter integer BAUD        = 115_200,
    parameter integer BANNER_WAIT = 37_500_000 // ~1.5 s at 25 MHz
) (
    input  wire clk_25mhz,
    output wire uart_txd,
    input  wire uart_rxd
);
    localparam integer BIT_TICKS  = (CLK_HZ + (BAUD / 2)) / BAUD; // 217
    localparam integer HALF_TICKS = BIT_TICKS / 2;                // 108

    // Clean internal power-on reset (no external button needed)
    reg [7:0] por_cnt = 8'd0;
    wire      rst_n   = por_cnt[7];
    always @(posedge clk_25mhz) begin
        if (!rst_n) por_cnt <= por_cnt + 8'd1;
    end

    // -------------------------------------------------------------------------
    // UART Transmitter (8-N-1, idle high)
    // -------------------------------------------------------------------------
    reg        tx_busy  = 1'b0;
    reg [9:0]  tx_shift = 10'h3FF;
    reg [3:0]  tx_bits  = 4'd0;
    reg [15:0] tx_div   = 16'd0;
    reg        tx_start;
    reg [7:0]  tx_byte;

    assign uart_txd = tx_shift[0];

    always @(posedge clk_25mhz) begin
        if (!rst_n) begin
            tx_busy  <= 1'b0;
            tx_shift <= 10'h3FF;
            tx_bits  <= 4'd0;
            tx_div   <= 16'd0;
        end else if (!tx_busy) begin
            if (tx_start) begin
                tx_shift <= {1'b1, tx_byte, 1'b0}; // {stop, data[7:0], start}
                tx_bits  <= 4'd10;
                tx_div   <= BIT_TICKS - 1;
                tx_busy  <= 1'b1;
            end
        end else if (tx_div != 16'd0) begin
            tx_div <= tx_div - 16'd1;
        end else begin
            tx_div   <= BIT_TICKS - 1;
            tx_shift <= {1'b1, tx_shift[9:1]};
            if (tx_bits == 4'd1) begin
                tx_busy <= 1'b0;
                tx_bits <= 4'd0;
            end else begin
                tx_bits <= tx_bits - 4'd1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // UART Receiver (8-N-1, 2-FF synchronizer + mid-bit sampling)
    // -------------------------------------------------------------------------
    reg [1:0]  rx_sync = 2'b11;
    wire       rx_in   = rx_sync[1];
    reg        rx_prev = 1'b1;
    reg [7:0]  rx_edges = 8'd0;

    reg [1:0]  rx_st   = 2'd0; // 0=idle, 1=start, 2=data, 3=stop
    reg [15:0] rx_div  = 16'd0;
    reg [2:0]  rx_bidx = 3'd0;
    reg [7:0]  rx_shf  = 8'd0;
    reg        rx_valid = 1'b0;
    reg [7:0]  rx_data  = 8'd0;

    always @(posedge clk_25mhz) begin
        rx_sync <= {rx_sync[0], uart_rxd};
        rx_prev <= rx_in;
        if (!rst_n) begin
            rx_edges <= 8'd0;
        end else if (rx_prev && !rx_in) begin
            rx_edges <= rx_edges + 8'd1;
        end
    end

    always @(posedge clk_25mhz) begin
        if (!rst_n) begin
            rx_st    <= 2'd0;
            rx_div   <= 16'd0;
            rx_bidx  <= 3'd0;
            rx_shf   <= 8'd0;
            rx_valid <= 1'b0;
            rx_data  <= 8'd0;
        end else begin
            rx_valid <= 1'b0;
            case (rx_st)
                2'd0: begin
                    // Detect falling edge of start bit
                    if (rx_prev && !rx_in) begin
                        rx_st  <= 2'd1;
                        rx_div <= HALF_TICKS - 1;
                    end
                end
                2'd1: begin
                    if (rx_div != 16'd0) begin
                        rx_div <= rx_div - 16'd1;
                    end else if (!rx_in) begin
                        rx_st   <= 2'd2;
                        rx_div  <= BIT_TICKS - 1;
                        rx_bidx <= 3'd0;
                    end else begin
                        rx_st <= 2'd0; // false start glitch
                    end
                end
                2'd2: begin
                    if (rx_div != 16'd0) begin
                        rx_div <= rx_div - 16'd1;
                    end else begin
                        rx_shf <= {rx_in, rx_shf[7:1]};
                        rx_div <= BIT_TICKS - 1;
                        if (rx_bidx == 3'd7) begin
                            rx_st <= 2'd3;
                        end else begin
                            rx_bidx <= rx_bidx + 3'd1;
                        end
                    end
                end
                2'd3: begin
                    if (rx_div != 16'd0) begin
                        rx_div <= rx_div - 16'd1;
                    end else begin
                        if (rx_in) begin // valid stop bit
                            rx_data  <= rx_shf;
                            rx_valid <= 1'b1;
                        end
                        rx_st <= 2'd0;
                    end
                end
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Banner + Echo Controller (with live R7 level & falling-edge counter)
    // Banner: "CL5 UART OK! RX=x E=xx\r\n" (24 bytes)
    // -------------------------------------------------------------------------
    localparam integer BANNER_LEN = 24;
    function [7:0] hex_ascii;
        input [3:0] nib;
        begin
            hex_ascii = (nib < 4'd10) ? (8'h30 + {4'd0, nib}) : (8'h37 + {4'd0, nib});
        end
    endfunction

    function [7:0] banner_char;
        input [4:0] idx;
        input       rx_lvl;
        input [7:0] edges;
        begin
            case (idx)
                5'd0:  banner_char = "C";
                5'd1:  banner_char = "L";
                5'd2:  banner_char = "5";
                5'd3:  banner_char = " ";
                5'd4:  banner_char = "U";
                5'd5:  banner_char = "A";
                5'd6:  banner_char = "R";
                5'd7:  banner_char = "T";
                5'd8:  banner_char = " ";
                5'd9:  banner_char = "O";
                5'd10: banner_char = "K";
                5'd11: banner_char = "!";
                5'd12: banner_char = " ";
                5'd13: banner_char = "R";
                5'd14: banner_char = "X";
                5'd15: banner_char = "=";
                5'd16: banner_char = rx_lvl ? "1" : "0";
                5'd17: banner_char = " ";
                5'd18: banner_char = "E";
                5'd19: banner_char = "=";
                5'd20: banner_char = hex_ascii(edges[7:4]);
                5'd21: banner_char = hex_ascii(edges[3:0]);
                5'd22: banner_char = 8'h0D; // '\r'
                5'd23: banner_char = 8'h0A; // '\n'
                default: banner_char = 8'h00;
            endcase
        end
    endfunction

    reg        sending_banner = 1'b1; // emit banner immediately after reset
    reg [4:0]  banner_idx     = 5'd0;
    reg [25:0] idle_cnt       = 26'd0;
    reg        rx_pending     = 1'b0;
    reg [7:0]  rx_hold        = 8'd0;
    reg        send_lf_next   = 1'b0;

    always_comb begin
        tx_start = 1'b0;
        tx_byte  = 8'h00;
        if (rst_n && !tx_busy) begin
            if (send_lf_next) begin
                tx_start = 1'b1;
                tx_byte  = 8'h0A;
            end else if (rx_pending) begin
                tx_start = 1'b1;
                tx_byte  = rx_hold;
            end else if (sending_banner) begin
                tx_start = 1'b1;
                tx_byte  = banner_char(banner_idx, rx_in, rx_edges);
            end
        end
    end

    always @(posedge clk_25mhz) begin
        if (!rst_n) begin
            sending_banner <= 1'b1;
            banner_idx     <= 5'd0;
            idle_cnt       <= 26'd0;
            rx_pending     <= 1'b0;
            rx_hold        <= 8'd0;
            send_lf_next   <= 1'b0;
        end else begin
            // Capture incoming RX byte and defer periodic banner while user types
            if (rx_valid) begin
                rx_pending <= 1'b1;
                rx_hold    <= rx_data;
                idle_cnt   <= 26'd0;
            end

            // Advance TX state when a byte is accepted
            if (!tx_busy) begin
                if (send_lf_next) begin
                    send_lf_next <= 1'b0;
                end else if (rx_pending) begin
                    rx_pending <= 1'b0;
                    if (rx_hold == 8'h0D) begin
                        send_lf_next <= 1'b1;
                    end
                end else if (sending_banner) begin
                    if (banner_idx == BANNER_LEN - 1) begin
                        sending_banner <= 1'b0;
                        banner_idx     <= 5'd0;
                        idle_cnt       <= 26'd0;
                    end else begin
                        banner_idx <= banner_idx + 5'd1;
                    end
                end else begin
                    // Periodic idle heartbeat banner
                    if (idle_cnt >= BANNER_WAIT - 1) begin
                        sending_banner <= 1'b1;
                        banner_idx     <= 5'd0;
                        idle_cnt       <= 26'd0;
                    end else begin
                        idle_cnt <= idle_cnt + 26'd1;
                    end
                end
            end
        end
    end
endmodule
