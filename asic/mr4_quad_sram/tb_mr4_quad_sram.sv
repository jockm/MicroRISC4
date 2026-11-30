// ==============================================================================
// FILE: asic/mr4_quad_sram/tb_mr4_quad_sram.sv
// 4-State RTL & Post-Route Hierarchical Gate-Level Testbench for 4-Tile 130 nm
// Hard-SRAM Shuttle Chip (`mr4_quad_top` = 4x `mr4_tile` + 8x IHP 1P SRAMs)
//
// Verifies end-to-end execution of unified `mr4src/asm/asic_tile_boot.asm`:
//   1. Cold-boot of all 4 tiles from AsicBootRom with dirty (0xDEAD) SRAMs
//   2. Tile 0 UART banner: "MR4 TILE0 OK\r\n"
//   3. 4-tile Hardware Lean Ring MBOX doorbell -> Trap 14 ISR -> ERET -> RX FIFO
//      round-trip across Tiles 1, 2, 3 -> Tile 0 prints "RING PASS\r\n"
//   4. Interactive UART RX -> TX echo on Tile 0 ("QUAD")
// ==============================================================================
`timescale 1ns/1ps

module tb_mr4_quad_sram;
  localparam int CLK_HALF_NS = 5; // 100 MHz
  localparam int UART_DIV    = `ifdef UART_DIV_OVERRIDE `UART_DIV_OVERRIDE `else 868 `endif;

  logic       clk = 1'b0;
  logic       rst_n = 1'b0;
  logic       uart_rxd = 1'b1;
  wire        uart_txd;
  wire [15:0] debug_pc;

  always #CLK_HALF_NS clk = ~clk;

  mr4_quad_top dut (
    .clk      (clk),
    .rst_n    (rst_n),
    .uart_rxd (uart_rxd),
    .uart_txd (uart_txd),
    .debug_pc (debug_pc)
  );

  byte rx_buf [0:127];
  int  rx_count = 0;

  task automatic uart_rx_monitor;
    integer b;
    byte ch;
    forever begin
      @(negedge uart_txd);
      repeat (UART_DIV + UART_DIV/2) @(posedge clk);
      ch = 8'h00;
      for (b = 0; b < 8; b = b + 1) begin
        ch[b] = uart_txd;
        repeat (UART_DIV) @(posedge clk);
      end
      if (uart_txd !== 1'b1) begin
        $display("[WARN] UART framing error on byte 0x%02x", ch);
      end
      if (rx_count < 128) begin
        rx_buf[rx_count] = ch;
        rx_count = rx_count + 1;
      end
    end
  endtask

  task automatic uart_send_byte(input byte data);
    integer b;
    begin
      uart_rxd = 1'b0;
      repeat (UART_DIV) @(posedge clk);
      for (b = 0; b < 8; b = b + 1) begin
        uart_rxd = data[b];
        repeat (UART_DIV) @(posedge clk);
      end
      uart_rxd = 1'b1;
      repeat (UART_DIV * 2) @(posedge clk);
    end
  endtask

  task automatic wait_for_rx_count(input int target, input int max_cycles);
    int c;
    begin
      c = 0;
      while (rx_count < target && c < max_cycles) begin
        @(posedge clk);
        c = c + 1;
      end
      if (rx_count < target) begin
        $display("[FAIL] Timeout waiting for %0d UART bytes (got %0d, debug_pc=0x%04x)",
                 target, rx_count, debug_pc);
        $fatal(1, "UART timeout");
      end
    end
  endtask

  string exp_tile0 = "MR4 TILE0 OK";
  string exp_pass  = "RING PASS";
  string echo_msg  = "QUAD";
  string got_tile0, got_pass, got_echo;
  integer k;

  initial begin
    fork
      uart_rx_monitor();
    join_none

    rst_n = 1'b0;
    uart_rxd = 1'b1;
    repeat (12) @(posedge clk);
    rst_n = 1'b1;

    // 1. Wait for "MR4 TILE0 OK\r\n" (14 bytes)
    wait_for_rx_count(14, UART_DIV * 12 * 30);
    got_tile0 = "";
    for (k = 0; k < 12; k = k + 1) begin
      got_tile0 = {got_tile0, string'(rx_buf[k])};
    end
    if (got_tile0 != exp_tile0 || rx_buf[12] !== 8'h0D || rx_buf[13] !== 8'h0A) begin
      $display("[FAIL] Tile 0 banner mismatch: expected \"%s\"+CRLF, got \"%s\" (0x%02x 0x%02x)",
               exp_tile0, got_tile0, rx_buf[12], rx_buf[13]);
      $fatal(1, "Tile 0 banner mismatch");
    end
    $display("==> [1/3] Tile 0 cold-boot UART banner verified: \"%s\"", got_tile0);

    // 2. Wait for 4-tile Lean Ring Trap-14 round-trip "RING PASS\r\n" (+11 bytes = 25 total)
    wait_for_rx_count(25, UART_DIV * 12 * 30 + 20000);
    got_pass = "";
    for (k = 0; k < 9; k = k + 1) begin
      got_pass = {got_pass, string'(rx_buf[14 + k])};
    end
    if (got_pass != exp_pass || rx_buf[23] !== 8'h0D || rx_buf[24] !== 8'h0A) begin
      $display("[FAIL] 4-Tile Ring result mismatch: expected \"%s\"+CRLF, got \"%s\" (0x%02x 0x%02x)",
               exp_pass, got_pass, rx_buf[23], rx_buf[24]);
      $fatal(1, "Ring round-trip failed");
    end
    $display("==> [2/3] 4-Tile Lean Ring Trap-14 round-trip across Tiles 1..3 verified: \"%s\"", got_pass);

    // 3. Interactive UART echo on Tile 0 ("QUAD")
    for (k = 0; k < 4; k = k + 1) begin
      uart_send_byte(echo_msg[k]);
      wait_for_rx_count(25 + k + 1, UART_DIV * 25);
    end
    got_echo = "";
    for (k = 0; k < 4; k = k + 1) begin
      got_echo = {got_echo, string'(rx_buf[25 + k])};
    end
    if (got_echo != echo_msg) begin
      $display("[FAIL] Echo mismatch: expected \"%s\", got \"%s\"", echo_msg, got_echo);
      $fatal(1, "Echo mismatch");
    end
    $display("==> [3/3] Tile 0 interactive UART echo verified: \"%s\"", got_echo);
    $display("=== [PASS] 4-TILE 130 nm HARD-SRAM SHUTTLE CHIP (mr4_quad_top) COMPLETE ===");
    $finish;
  end
endmodule
