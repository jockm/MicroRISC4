// ==============================================================================
// File: fpga/panog2/panog2_mii_mac.v
// Phase 7 Track 7.4: 100BASE-TX MII Ethernet MAC + Clause-22 MDIO for Pano G2
// (Spartan-6 XC6SLX100-3, Marvell 88E1111 PHY, ISE 14.7 Verilog-2001)
//
// Exposes MicroRISC4 standard Ethernet MMIO ABI at 0x0048-0x004F (CPU_CAPS.b13):
//   0x0048 ETH_CTRL_STAT (R/W): W={rst_fifos@15, ..., promisc@2, speed1000@1, mac_en@0}
//                              R={speed1000_est@15, 10'b0, tx_busy@4, tx_ovf@3, rx_ovf@2, tx_rdy@1, rx_avail@0}
//   0x0049 ETH_RX_LEN    (R/W): R=front RX frame len (bytes, 0 if empty); W=pop front RX frame
//   0x004A ETH_DATA      (R/W): R=pop 16-bit LE RX word; W=push 16-bit LE TX word
//   0x004B ETH_TX_LEN    (W)  : trigger TX of frame len (14..1514 bytes) from tx_ram
//   0x004C ETH_MAC0      (R/W): MAC bytes [1:0] LE (reset 0x4D02)
//   0x004D ETH_MAC1      (R/W): MAC bytes [3:2] LE (reset 0x3452)
//   0x004E ETH_MAC2      (R/W): MAC bytes [5:4] LE (reset 0x0100)
//   0x004F ETH_MDIO      (R/W): W={mdio_oe@2, mdio_o@1, mdc@0}; R={mdio_i@15, 12'b0, oe, o, mdc}
// ==============================================================================

module panog2_mii_mac (
    input  wire        clk,
    input  wire        rst_n,
    // Core 0 Port B MMIO bus (0x0048..0x004F)
    input  wire [15:0] bus_addr,
    input  wire [15:0] bus_wdata,
    input  wire        bus_we,
    input  wire        bus_en,
    output reg  [15:0] rdata,
    // MII PHY interface (25 MHz TX/RX clocks)
    input  wire        eth_tx_clk,
    input  wire        eth_rx_clk,
    output reg         eth_tx_en,
    output wire        eth_tx_er,
    output reg  [3:0]  eth_txd,
    input  wire        eth_rx_dv,
    input  wire        eth_rx_er,
    input  wire [3:0]  eth_rxd,
    // Clause-22 MDIO
    output reg         eth_mdc,
    inout  wire        eth_mdio
);
    assign eth_tx_er = 1'b0;

    wire is_eth = (bus_addr[15:3] == 13'h0009); // 0x0048..0x004F
    wire [2:0] reg_off = bus_addr[2:0];

    // Control & MAC registers
    reg        mac_en     = 1'b1;
    reg        speed_1000 = 1'b0;
    reg        promisc    = 1'b0;
    reg [15:0] mac0       = 16'h4D02;
    reg [15:0] mac1       = 16'h3452;
    reg [15:0] mac2       = 16'h0100;
    reg        mdio_oe    = 1'b0;
    reg        mdio_o     = 1'b0;
    reg        mdio_i_s0  = 1'b1, mdio_i_s1 = 1'b1;
    assign eth_mdio = mdio_oe ? mdio_o : 1'bz;

    // -------------------------------------------------------------------------
    // Dual-clock 1024 x 16-bit (2 KB) TX packet RAM
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg [15:0] tx_ram [0:1023];
    reg [9:0]  tx_wr_idx = 10'd0;
    reg [10:0] tx_frame_bytes = 11'd0;
    reg        tx_req_tog = 1'b0;
    reg        tx_busy_s0 = 1'b0, tx_busy_s1 = 1'b0;
    reg        tx_done_s0 = 1'b0, tx_done_s1 = 1'b0;
    reg        tx_done_tog = 1'b0;
    reg        tx_busy_sys = 1'b0;
    reg        tx_ovf = 1'b0;

    // -------------------------------------------------------------------------
    // Single-frame 1024 x 16-bit (2 KB) RX packet RAM (CDC via toggle handshake)
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg [15:0] rx_ram [0:1023];
    reg [10:0] rx_frame_len_lat = 11'd0;
    reg        rx_ready_tog = 1'b0;
    reg        rx_ready_s0 = 1'b0, rx_ready_s1 = 1'b0, rx_ready_prev = 1'b0;
    reg        rx_avail = 1'b0;
    reg [10:0] rx_len_sys = 11'd0;
    reg [9:0]  rx_rd_idx = 10'd0;
    reg [15:0] rx_rd_data = 16'd0;
    reg        rx_ovf = 1'b0;
    reg        rx_consumed_tog = 1'b0;
    reg        rx_cons_s0 = 1'b0, rx_cons_s1 = 1'b0;

    wire       tx_ram_we = bus_en && is_eth && bus_we && (reg_off == 3'd2) && !tx_busy_sys;
    always @(posedge clk) begin
        if (tx_ram_we)
            tx_ram[tx_wr_idx] <= bus_wdata;
    end

    // System-clock MMIO logic
    always @(posedge clk) begin
        if (!rst_n) begin
            mac_en      <= 1'b1;
            speed_1000  <= 1'b0;
            promisc     <= 1'b0;
            mac0        <= 16'h4D02;
            mac1        <= 16'h3452;
            mac2        <= 16'h0100;
            eth_mdc     <= 1'b0;
            mdio_oe     <= 1'b0;
            mdio_o      <= 1'b0;
            mdio_i_s0   <= 1'b1;
            mdio_i_s1   <= 1'b1;
            tx_wr_idx   <= 10'd0;
            tx_busy_sys <= 1'b0;
            tx_ovf      <= 1'b0;
            rx_avail    <= 1'b0;
            rx_len_sys  <= 11'd0;
            rx_rd_idx   <= 10'd0;
            rx_ovf      <= 1'b0;
            tx_busy_s0  <= 1'b0;
            tx_busy_s1  <= 1'b0;
            tx_done_s0  <= 1'b0;
            tx_done_s1  <= 1'b0;
            rx_ready_s0 <= 1'b0;
            rx_ready_s1 <= 1'b0;
            rx_ready_prev <= 1'b0;
        end else begin
            mdio_i_s0   <= eth_mdio;
            mdio_i_s1   <= mdio_i_s0;
            tx_busy_s0  <= tx_active;
            tx_busy_s1  <= tx_busy_s0;
            tx_done_s0  <= tx_done_tog;
            tx_done_s1  <= tx_done_s0;
            if (tx_done_s1 != tx_req_tog)
                tx_busy_sys <= 1'b1;
            else
                tx_busy_sys <= tx_busy_s1;

            rx_ready_s0 <= rx_ready_tog;
            rx_ready_s1 <= rx_ready_s0;
            if (rx_ready_s1 != rx_ready_prev) begin
                rx_ready_prev <= rx_ready_s1;
                if (!rx_avail) begin
                    rx_avail   <= 1'b1;
                    rx_len_sys <= rx_frame_len_lat;
                    rx_rd_idx  <= 10'd0;
                end else begin
                    rx_ovf <= 1'b1;
                end
            end

            rx_rd_data <= rx_ram[rx_rd_idx];

            if (bus_en && is_eth) begin
                if (bus_we) begin
                    case (reg_off)
                        3'd0: begin // ETH_CTRL_STAT
                            mac_en     <= bus_wdata[0];
                            speed_1000 <= bus_wdata[1];
                            promisc    <= bus_wdata[2];
                            if (bus_wdata[15]) begin
                                tx_wr_idx <= 10'd0;
                                tx_ovf    <= 1'b0;
                                rx_avail  <= 1'b0;
                                rx_rd_idx <= 10'd0;
                                rx_ovf    <= 1'b0;
                            end
                        end
                        3'd1: begin // ETH_RX_LEN write = pop front RX frame
                            rx_avail        <= 1'b0;
                            rx_len_sys      <= 11'd0;
                            rx_rd_idx       <= 10'd0;
                            rx_consumed_tog <= ~rx_consumed_tog;
                        end
                        3'd2: begin // ETH_DATA write = push TX word
                            if (!tx_busy_sys) begin
                                tx_wr_idx <= tx_wr_idx + 10'd1;
                            end else begin
                                tx_ovf <= 1'b1;
                            end
                        end
                        3'd3: begin // ETH_TX_LEN write = start TX
                            if (!tx_busy_sys && bus_wdata[10:0] >= 11'd14 && bus_wdata[10:0] <= 11'd1514) begin
                                tx_frame_bytes <= bus_wdata[10:0];
                                tx_req_tog     <= ~tx_req_tog;
                                tx_busy_sys    <= 1'b1;
                                tx_wr_idx      <= 10'd0;
                            end
                        end
                        3'd4: mac0 <= bus_wdata;
                        3'd5: mac1 <= bus_wdata;
                        3'd6: mac2 <= bus_wdata;
                        3'd7: begin // ETH_MDIO
                            eth_mdc <= bus_wdata[0];
                            mdio_o  <= bus_wdata[1];
                            mdio_oe <= bus_wdata[2];
                        end
                    endcase
                end else if (reg_off == 3'd2 && rx_avail) begin
                    rx_rd_idx <= rx_rd_idx + 10'd1;
                end
            end
        end
    end

    always @(*) begin
        rdata = 16'h0000;
        if (is_eth) begin
            case (reg_off)
                3'd0: rdata = {1'b0, 10'd0, tx_busy_sys, tx_ovf, rx_ovf, ~tx_busy_sys, rx_avail};
                3'd1: rdata = rx_avail ? {5'd0, rx_len_sys} : 16'd0;
                3'd2: rdata = rx_rd_data;
                3'd4: rdata = mac0;
                3'd5: rdata = mac1;
                3'd6: rdata = mac2;
                3'd7: rdata = {mdio_i_s1, 12'd0, mdio_oe, mdio_o, eth_mdc};
                default: rdata = 16'h0000;
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // CRC-32 helper function (IEEE 802.3, 4-bit nibble step)
    // -------------------------------------------------------------------------
    function [31:0] crc32_nibble;
        input [31:0] c;
        input [3:0]  d;
        integer k;
        reg [31:0] t;
        begin
            t = c;
            for (k = 0; k < 4; k = k + 1) begin
                if ((t[0] ^ d[k]) == 1'b1)
                    t = (t >> 1) ^ 32'hEDB88320;
                else
                    t = (t >> 1);
            end
            crc32_nibble = t;
        end
    endfunction

    // -------------------------------------------------------------------------
    // MII TX FSM (eth_tx_clk domain, 25 MHz)
    // -------------------------------------------------------------------------
    localparam [2:0] TX_IDLE = 3'd0, TX_PRE = 3'd1, TX_DATA = 3'd2, TX_FCS = 3'd3, TX_IFG = 3'd4;
    reg [2:0]  tx_st = TX_IDLE;
    reg        tx_req_s0 = 1'b0, tx_req_s1 = 1'b0, tx_req_prev = 1'b0;
    reg        tx_active = 1'b0;
    reg [11:0] tx_nib_cnt = 12'd0;
    reg [11:0] tx_total_nib = 12'd0;
    reg [11:0] tx_data_nib = 12'd0;
    reg [15:0] tx_word = 16'd0;
    reg [31:0] tx_crc = 32'hFFFFFFFF;

    wire [3:0] cur_tx_nib = (tx_nib_cnt >= tx_data_nib) ? 4'h0 :
                            (tx_nib_cnt[1:0] == 2'd0) ? tx_word[3:0] :
                            (tx_nib_cnt[1:0] == 2'd1) ? tx_word[7:4] :
                            (tx_nib_cnt[1:0] == 2'd2) ? tx_word[11:8] :
                                                        tx_word[15:12];

    // Textbook single-read-port dual-clock BRAM template for XST 14.7 RAMB16BWER
    wire [9:0] tx_rd_addr = (tx_st == TX_IDLE || tx_st == TX_PRE) ? 10'd0 :
                            (tx_nib_cnt[1:0] == 2'd3) ? (tx_nib_cnt[11:2] + 10'd1) :
                                                        tx_nib_cnt[11:2];
    always @(posedge eth_tx_clk) begin
        tx_word <= tx_ram[tx_rd_addr];
    end

    always @(posedge eth_tx_clk) begin
        tx_req_s0 <= tx_req_tog;
        tx_req_s1 <= tx_req_s0;
        case (tx_st)
            TX_IDLE: begin
                eth_tx_en <= 1'b0;
                eth_txd   <= 4'h0;
                tx_active <= 1'b0;
                if (tx_req_s1 != tx_req_prev) begin
                    tx_req_prev  <= tx_req_s1;
                    tx_active    <= 1'b1;
                    tx_nib_cnt   <= 12'd0;
                    tx_data_nib  <= {tx_frame_bytes, 1'b0};
                    tx_total_nib <= (tx_frame_bytes < 11'd60) ? 12'd120 : {tx_frame_bytes, 1'b0};
                    tx_crc       <= 32'hFFFFFFFF;
                    tx_st        <= TX_PRE;
                end
            end
            TX_PRE: begin
                eth_tx_en <= 1'b1;
                eth_txd   <= (tx_nib_cnt == 12'd15) ? 4'hD : 4'h5;
                if (tx_nib_cnt == 12'd15) begin
                    tx_nib_cnt <= 12'd0;
                    tx_st      <= TX_DATA;
                end else begin
                    tx_nib_cnt <= tx_nib_cnt + 12'd1;
                end
            end
            TX_DATA: begin
                eth_tx_en <= 1'b1;
                eth_txd   <= cur_tx_nib;
                tx_crc    <= crc32_nibble(tx_crc, cur_tx_nib);
                if (tx_nib_cnt + 12'd1 >= tx_total_nib) begin
                    tx_nib_cnt <= 12'd0;
                    tx_st      <= TX_FCS;
                end else begin
                    tx_nib_cnt <= tx_nib_cnt + 12'd1;
                end
            end
            TX_FCS: begin
                eth_tx_en <= 1'b1;
                eth_txd   <= ~tx_crc[3:0];
                tx_crc    <= {4'h0, tx_crc[31:4]};
                if (tx_nib_cnt == 12'd7) begin
                    tx_nib_cnt <= 12'd0;
                    tx_st      <= TX_IFG;
                end else begin
                    tx_nib_cnt <= tx_nib_cnt + 12'd1;
                end
            end
            TX_IFG: begin
                eth_tx_en <= 1'b0;
                eth_txd   <= 4'h0;
                if (tx_nib_cnt == 12'd23) begin
                    tx_active   <= 1'b0;
                    tx_done_tog <= tx_req_prev;
                    tx_st       <= TX_IDLE;
                end else begin
                    tx_nib_cnt <= tx_nib_cnt + 12'd1;
                end
            end
            default: tx_st <= TX_IDLE;
        endcase
    end

    // -------------------------------------------------------------------------
    // MII RX FSM (eth_rx_clk domain, 25 MHz)
    // -------------------------------------------------------------------------
    reg        rx_in_frame = 1'b0;
    reg [11:0] rx_nib_cnt = 12'd0;
    reg [15:0] rx_pack = 16'd0;
    reg [31:0] rx_crc = 32'hFFFFFFFF;
    reg        rx_bad = 1'b0;
    reg        rx_full = 1'b0;

    always @(posedge eth_rx_clk) begin
        rx_cons_s0 <= rx_consumed_tog;
        rx_cons_s1 <= rx_cons_s0;
        if (rx_cons_s1 == rx_ready_tog)
            rx_full <= 1'b0;

        if (eth_rx_dv) begin
            if (!rx_in_frame) begin
                if (eth_rxd == 4'hD) begin
                    rx_in_frame <= 1'b1;
                    rx_nib_cnt  <= 12'd0;
                    rx_crc      <= 32'hFFFFFFFF;
                    rx_bad      <= 1'b0;
                end
            end else begin
                if (eth_rx_er)
                    rx_bad <= 1'b1;
                rx_crc <= crc32_nibble(rx_crc, eth_rxd);
                case (rx_nib_cnt[1:0])
                    2'd0: rx_pack[3:0]   <= eth_rxd;
                    2'd1: rx_pack[7:4]   <= eth_rxd;
                    2'd2: rx_pack[11:8]  <= eth_rxd;
                    2'd3: begin
                        if (!rx_full && rx_nib_cnt[11:2] < 10'd760)
                            rx_ram[rx_nib_cnt[11:2]] <= {eth_rxd, rx_pack[11:0]};
                    end
                endcase
                rx_nib_cnt <= rx_nib_cnt + 12'd1;
            end
        end else if (rx_in_frame) begin
            rx_in_frame <= 1'b0;
            // Strip 4-byte FCS (8 nibbles); verify magic residue 0xDEBB20E3
            if (!rx_bad && !rx_full && rx_nib_cnt >= 12'd128 && rx_crc == 32'hDEBB20E3) begin
                rx_frame_len_lat <= rx_nib_cnt[11:1] - 11'd4;
                rx_ready_tog     <= ~rx_ready_tog;
                rx_full          <= 1'b1;
            end
        end
    end
endmodule
