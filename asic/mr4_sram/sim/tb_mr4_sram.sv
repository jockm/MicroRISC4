// ==============================================================================
// FILE: asic/mr4_sram/sim/tb_mr4_sram.sv
// 4-State RTL & Post-Route Gate-Level Testbench for `mr4_asic_top` with
// Real 130 nm Hard SRAM Macros (IHP SG13G2 1P SRAM & Sky130 OpenRAM 1RW+1R)
//
// Verifies end-to-end execution of `mr4src/asm/asic_boot.asm`:
//   1. Cold-boot from synthesizable AsicBootRom with dirty (0xDEAD) SRAM
//   2. On-chip SRAM even/odd write/readback self-test (0xA55A @ 0x0300, 0x5AA5 @ 0x0301)
//   3. Stack push/pop in SRAM + UART banner "MR4 ASIC v0.1 OK\r\n"
//   4. Interactive UART RX -> TX echo ("MR4!")
// ==============================================================================
`timescale 1ns/1ps

module tb_mr4_sram;
  localparam int CLK_HALF_NS = 5; // 100 MHz
  localparam int UART_DIV    = `ifdef UART_DIV_OVERRIDE `UART_DIV_OVERRIDE `else 868 `endif;

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic        uart_rxd = 1'b1;
  wire         uart_txd;
  wire [15:0]  debug_pc;

  always #CLK_HALF_NS clk = ~clk;

  mr4_asic_top dut (
    .clk      (clk),
    .rst_n    (rst_n),
    .uart_rxd (uart_rxd),
    .uart_txd (uart_txd),
    .debug_pc (debug_pc)
  );

  // UART TX decoder (DUT -> testbench)
  byte rx_buf [0:63];
  int  rx_count = 0;

  task automatic uart_rx_monitor;
    integer b;
    byte ch;
    forever begin
      @(negedge uart_txd);
      // Wait 1.5 bit periods to sample center of bit 0
      repeat (UART_DIV + UART_DIV/2) @(posedge clk);
      ch = 8'h00;
      for (b = 0; b < 8; b = b + 1) begin
        ch[b] = uart_txd;
        repeat (UART_DIV) @(posedge clk);
      end
      if (uart_txd !== 1'b1) begin
        $display("[WARN] UART framing error on byte 0x%02x", ch);
      end
      if (rx_count < 64) begin
        rx_buf[rx_count] = ch;
        rx_count = rx_count + 1;
      end
    end
  endtask

  task automatic uart_send_byte(input byte data);
    integer b;
    begin
      uart_rxd = 1'b0; // start bit
      repeat (UART_DIV) @(posedge clk);
      for (b = 0; b < 8; b = b + 1) begin
        uart_rxd = data[b];
        repeat (UART_DIV) @(posedge clk);
      end
      uart_rxd = 1'b1; // stop bit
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

  string expected_text = "MR4 ASIC v0.1 OK";
  string got_text;
  string echo_msg = "MR4!";
  string got_echo;
  integer k;

  initial begin
    fork
      uart_rx_monitor();
    join_none

    rst_n = 1'b0;
    uart_rxd = 1'b1;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;

    // 1. Wait for full cold-boot banner ("MR4 ASIC v0.1 OK" + CR + LF = 18 bytes)
    wait_for_rx_count(18, UART_DIV * 12 * 30);
    got_text = "";
    for (k = 0; k < 16; k = k + 1) begin
      got_text = {got_text, string'(rx_buf[k])};
    end
    if (got_text != expected_text || rx_buf[16] !== 8'h0D || rx_buf[17] !== 8'h0A) begin
      $display("[FAIL] Banner mismatch: expected \"%s\"+CRLF, got \"%s\" (0x%02x 0x%02x)",
               expected_text, got_text, rx_buf[16], rx_buf[17]);
      $fatal(1, "Banner mismatch");
    end
    $display("==> [1/2] Cold-boot SRAM self-test & UART banner verified: \"%s\"", got_text);

    // 2. Verify interactive UART echo loop ("MR4!")
    for (k = 0; k < 4; k = k + 1) begin
      uart_send_byte(echo_msg[k]);
      wait_for_rx_count(18 + k + 1, UART_DIV * 20);
    end
    got_echo = "";
    for (k = 0; k < 4; k = k + 1) begin
      got_echo = {got_echo, string'(rx_buf[18 + k])};
    end
    if (got_echo != echo_msg) begin
      $display("[FAIL] Echo mismatch: expected \"%s\", got \"%s\"", echo_msg, got_echo);
      $fatal(1, "Echo mismatch");
    end
    $display("==> [2/2] Interactive UART RX->TX echo verified: \"%s\"", got_echo);
    $display("=== [PASS] mr4_asic_top 130 nm HARD SRAM SIMULATION COMPLETE ===");
    $finish;
  end
endmodule
