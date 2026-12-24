// ==============================================================================
// File: fpga/panog2/panog2_mr4_top.v
// Verilog-2001 Board Top Wrapper for MicroRISC4 on Pano Logic G2 rev C
// (Spartan-6 XC6SLX100-3-FGG484, ISE 14.7)
//
// Features:
//   - Drives eth_rst_n (R11) high so the Marvell PHY emits 125 MHz on Y13.
//   - Holds Spartan-6 PLL_BASE in reset for 2^22 pin cycles (~33.6 ms @ 125 MHz)
//     until the PHY clock stabilizes, then generates CLK_SYS = 125 * 28 / (5 * CLK_DIV)
//     (VCO = 700 MHz; default CLK_DIV=28 -> 25 MHz, CLK_DIV=14 -> 50 MHz).
//   - Adaptive-polarity Pano button reset (learns idle level after lock).
//   - RGB LED: Red = reset/unlocked, Green = heartbeat, Blue = UART traffic.
// ==============================================================================

module panog2_mr4_top #(
    parameter integer CLK_DIVCLK = 5,
    parameter integer CLK_MULT   = 24,
    parameter integer CLK_DIV    = 25
) (
    input  wire       clk_125,
    input  wire       uart_rx,
    output wire       uart_tx,
    input  wire       button,
    output wire       led_red,
    output wire       led_green,
    output wire       led_blue,
    // Ethernet PHY Reset + MII + MDIO
    output wire       eth_rst_n,
    output wire       eth_mdc,
    inout  wire       eth_mdio,
    input  wire       eth_tx_clk,
    input  wire       eth_rx_clk,
    output wire       eth_tx_en,
    output wire       eth_tx_er,
    output wire [3:0] eth_txd,
    input  wire       eth_rx_dv,
    input  wire       eth_rx_er,
    input  wire [3:0] eth_rxd,
    // SPI Flash (read-only MAC / future boot)
    output wire       spi_cs_n,
    output wire       spi_sck,
    output wire       spi_mosi,
    input  wire       spi_miso
);
    // Release Ethernet PHY from reset so Y13 runs at 125 MHz
    assign eth_rst_n = 1'b1;
    assign eth_tx_er = 1'b0;

    // Power-on wait for PHY 125 MHz clock stabilization (~33.6 ms)
    reg [22:0] phy_wait = 23'd0;
    wire pll_rst = ~phy_wait[22];
    always @(posedge clk_125) begin
        if (!phy_wait[22])
            phy_wait <= phy_wait + 23'd1;
    end

    wire pll_fb;
    wire pll_clk0;
    wire pll_locked;
    wire clk_sys;

    PLL_BASE #(
        .BANDWIDTH("OPTIMIZED"),
        .CLK_FEEDBACK("CLKFBOUT"),
        .COMPENSATION("INTERNAL"),
        .DIVCLK_DIVIDE(CLK_DIVCLK),
        .CLKFBOUT_MULT(CLK_MULT),
        .CLKFBOUT_PHASE(0.0),
        .CLKOUT0_DIVIDE(CLK_DIV),
        .CLKOUT0_PHASE(0.0),
        .CLKOUT0_DUTY_CYCLE(0.5),
        .CLKIN_PERIOD(8.0),
        .REF_JITTER(0.010)
    ) u_pll (
        .CLKIN(clk_125),
        .CLKFBIN(pll_fb),
        .CLKFBOUT(pll_fb),
        .CLKOUT0(pll_clk0),
        .LOCKED(pll_locked),
        .RST(pll_rst)
    );

    BUFG u_bufg_sys (.I(pll_clk0), .O(clk_sys));

    // Synchronize PLL lock into clk_sys domain (matches NET "pll_locked" TIG)
    reg [1:0] lock_sync = 2'b00;
    always @(posedge clk_sys) begin
        lock_sync <= {lock_sync[0], pll_locked};
    end
    wire sys_ready = lock_sync[1];

    // Adaptive-polarity button debounce & reset
    reg [17:0] init_cnt = 18'd0;
    reg        btn_idle = 1'b0;
    reg        btn_sync0 = 1'b0, btn_sync1 = 1'b0;
    reg [17:0] deb_cnt = 18'd0;
    reg        btn_rst = 1'b1;

    always @(posedge clk_sys) begin
        if (!sys_ready) begin
            init_cnt  <= 18'd0;
            btn_rst   <= 1'b1;
            deb_cnt   <= 18'd0;
        end else begin
            btn_sync0 <= button;
            btn_sync1 <= btn_sync0;
            if (!init_cnt[17]) begin
                init_cnt <= init_cnt + 18'd1;
                btn_idle <= btn_sync1;
                btn_rst  <= 1'b1;
            end else if (btn_sync1 != btn_idle) begin
                if (!deb_cnt[17]) deb_cnt <= deb_cnt + 18'd1;
                else              btn_rst <= 1'b1;
            end else begin
                deb_cnt <= 18'd0;
                btn_rst <= 1'b0;
            end
        end
    end

    wire rst_n = ~btn_rst;

    // Heartbeat & UART traffic LEDs
    reg [24:0] hb_cnt = 25'd0;
    reg [20:0] act_cnt = 21'd0;
    always @(posedge clk_sys) begin
        if (!rst_n) begin
            hb_cnt  <= 25'd0;
            act_cnt <= 21'd0;
        end else begin
            hb_cnt <= hb_cnt + 25'd1;
            if (!uart_rx || !uart_tx)
                act_cnt <= 21'h1FFFFF;
            else if (act_cnt != 21'd0)
                act_cnt <= act_cnt - 21'd1;
        end
    end

    assign led_red   = ~rst_n;
    assign led_green = rst_n & hb_cnt[24];
    assign led_blue  = (act_cnt != 21'd0);

`ifdef PANO_ENABLE_ETH
    wire [15:0] eth_bus_addr;
    wire [15:0] eth_bus_wdata;
    wire        eth_bus_we;
    wire        eth_bus_en;
    wire [15:0] eth_rdata;

    panog2_mii_mac u_eth (
        .clk(clk_sys),
        .rst_n(rst_n),
        .bus_addr(eth_bus_addr),
        .bus_wdata(eth_bus_wdata),
        .bus_we(eth_bus_we),
        .bus_en(eth_bus_en),
        .rdata(eth_rdata),
        .eth_tx_clk(eth_tx_clk),
        .eth_rx_clk(eth_rx_clk),
        .eth_tx_en(eth_tx_en),
        .eth_tx_er(eth_tx_er),
        .eth_txd(eth_txd),
        .eth_rx_dv(eth_rx_dv),
        .eth_rx_er(eth_rx_er),
        .eth_rxd(eth_rxd),
        .eth_mdc(eth_mdc),
        .eth_mdio(eth_mdio)
    );

    Mr4PanoG2Core u_mr4 (
        .clk(clk_sys),
        .rst_n(rst_n),
        .uart_rxd(uart_rx),
        .uart_txd(uart_tx),
        .spi_cs_n(spi_cs_n),
        .spi_sck(spi_sck),
        .spi_mosi(spi_mosi),
        .spi_miso(spi_miso),
        .eth_rdata(eth_rdata),
        .eth_bus_addr(eth_bus_addr),
        .eth_bus_wdata(eth_bus_wdata),
        .eth_bus_we(eth_bus_we),
        .eth_bus_en(eth_bus_en)
    );
`else
    assign eth_mdc   = 1'b0;
    assign eth_tx_en = 1'b0;
    assign eth_txd   = 4'b0000;
    assign eth_mdio  = 1'bz;

    // MicroRISC4 multi-core cluster core (generated via `sv2v` from ROHD)
    Mr4PanoG2Core u_mr4 (
        .clk(clk_sys),
        .rst_n(rst_n),
        .uart_rxd(uart_rx),
        .uart_txd(uart_tx),
        .spi_cs_n(spi_cs_n),
        .spi_sck(spi_sck),
        .spi_mosi(spi_mosi),
        .spi_miso(spi_miso)
    );
`endif
endmodule
