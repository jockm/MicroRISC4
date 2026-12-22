// ==============================================================================
// FILE: asic/mr4_node256_asap7/tb_mr4_node256.sv
// 4-State Full-Chip Verilator Testbench for 256-Core MR4 Node (`mr4_node256_top`)
//   - Hierarchy: mr4_node256_top -> 16x mr4_supertile_4x4 -> 256x mr4_mesh_tile_256
//   - Memory:    256x dirty (0x55_DEAD_BEEF) 2-cycle FakeRAM7 2048x39 SRAM (1 MB)
//
// Verifies end-to-end execution of unified `mr4src/asm/node256_boot.asm`:
//   1. Cold-boot of all 256 cores from AsicBootRom over dirty 0xDEAD SRAM
//   2. Core 0 UART banner: "MR4 NODE256 OK\r\n"
//   3. Hardware Boot Broadcast Wave (`NOC_BCAST_SEND @ 0x002B`):
//      Monitors root (0,0) vs far corner (15,15) (`u_st_3_3.u_tile_3_3`),
//      proving EXACT O(W+H) = 15 + 15 = 30-cycle propagation and all 4 words
//      (0xB007, 0x0101, 0x0202, 0x0303) delivered losslessly!
//   4. 256-Core 16x16 2D Mesh MBOX Trap-14 sweep across ALL 255 workers
//      (Cores 1..255), verifying each reply == 0xC60D + k -> "NODE256 PASS\r\n"
// ==============================================================================
`timescale 1ns/1ps

module tb_mr4_node256;
  localparam int CLK_HALF_NS = 5;
  localparam int UART_DIV    = `ifdef UART_DIV_OVERRIDE `UART_DIV_OVERRIDE `else 16 `endif;

  logic       clk = 1'b0;
  logic       rst_n = 1'b0;
  logic       uart_rxd = 1'b1;
  wire        uart_txd;
  wire [15:0] debug_pc;

  always #CLK_HALF_NS clk = ~clk;

  mr4_node256_top dut (
    .clk      (clk),
    .rst_n    (rst_n),
    .uart_rxd (uart_rxd),
    .uart_txd (uart_txd),
    .debug_pc (debug_pc)
  );

  // Cycle counter & Hardware Boot Broadcast Wave latency monitor:
  // Root tile (0,0) = u_st_0_0.u_tile_0_0
  // Far corner (15,15) = u_st_3_3.u_tile_3_3
  int unsigned cycle_cnt = 0;
  int first_root_bw_cycle   = -1;
  int first_corner_bw_cycle = -1;
  int root_bw_words         = 0;
  int corner_bw_words       = 0;
  logic [15:0] corner_bw_sum = 16'h0000;

  always @(posedge clk) begin
    if (!rst_n) begin
      cycle_cnt <= 0;
    end else begin
      cycle_cnt <= cycle_cnt + 1;
      if (dut.u_st_0_0.u_tile_0_0.bw_s_out_valid) begin
        if (first_root_bw_cycle < 0) first_root_bw_cycle = int'(cycle_cnt);
        root_bw_words = root_bw_words + 1;
      end
      if (dut.u_st_3_3.u_tile_3_3.bw_s_out_valid) begin
        if (first_corner_bw_cycle < 0) first_corner_bw_cycle = int'(cycle_cnt);
        corner_bw_words = corner_bw_words + 1;
        corner_bw_sum = corner_bw_sum + dut.u_st_3_3.u_tile_3_3.bw_s_out_data;
      end
    end
  end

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

  task automatic wait_for_rx_count(input int target, input int max_cycles);
    int c;
    begin
      c = 0;
      while (rx_count < target && c < max_cycles) begin
        @(posedge clk);
        c = c + 1;
      end
      if (rx_count < target) begin
        $display("[FAIL] Timeout waiting for %0d UART bytes (got %0d, debug_pc=0x%04x, cycle=%0d)",
                 target, rx_count, debug_pc, cycle_cnt);
        $fatal(1, "UART timeout");
      end
    end
  endtask

  string exp_banner = "MR4 NODE256 OK";
  string exp_pass   = "NODE256 PASS";
  string got_banner, got_pass;
  integer k;
  int bw_latency;
  int pass_cycle;

  initial begin
    fork
      uart_rx_monitor();
    join_none

    rst_n = 1'b0;
    uart_rxd = 1'b1;
    repeat (12) @(posedge clk);
    rst_n = 1'b1;

    // 1. Wait for "MR4 NODE256 OK\r\n" (16 bytes)
    wait_for_rx_count(16, UART_DIV * 12 * 40);
    got_banner = "";
    for (k = 0; k < 14; k = k + 1) begin
      got_banner = {got_banner, string'(rx_buf[k])};
    end
    if (got_banner != exp_banner || rx_buf[14] !== 8'h0D || rx_buf[15] !== 8'h0A) begin
      $display("[FAIL] Banner mismatch: expected \"%s\"+CRLF, got \"%s\" (0x%02x 0x%02x)",
               exp_banner, got_banner, rx_buf[14], rx_buf[15]);
      $fatal(1, "Node256 banner mismatch");
    end
    $display("==> [1/3] 256-Core Node cold-boot UART banner verified (cycle %0d): \"%s\"",
             cycle_cnt, got_banner);

    // 2. Wait for 255-worker Boot Wave + Trap-14 sweep completion: "NODE256 PASS\r\n" (14 bytes -> total 30)
    wait_for_rx_count(30, UART_DIV * 12 * 40 + 400000);
    pass_cycle = int'(cycle_cnt);
    got_pass = "";
    for (k = 0; k < 12; k = k + 1) begin
      got_pass = {got_pass, string'(rx_buf[16 + k])};
    end
    if (got_pass != exp_pass || rx_buf[28] !== 8'h0D || rx_buf[29] !== 8'h0A) begin
      $display("[FAIL] 256-Core sweep mismatch: expected \"%s\"+CRLF, got \"%s\" (0x%02x 0x%02x)",
               exp_pass, got_pass, rx_buf[28], rx_buf[29]);
      $fatal(1, "Node256 verification failed");
    end

    // 3. Verify Hardware Boot Broadcast Wave exact O(W+H) propagation to corner (15,15)
    //    Unpiped: 30 cycles; with --pipeline-noc-hops (+3 X & +3 Y inter-supertile FFs): 36 cycles
`ifdef MR4_PIPE_HOPS
    bw_latency = first_corner_bw_cycle - first_root_bw_cycle;
    if (first_root_bw_cycle < 0 || bw_latency != 36) begin
      $display("[FAIL] Boot Wave latency mismatch: root=%0d, corner(15,15)=%0d, delta=%0d (expected 36)",
               first_root_bw_cycle, first_corner_bw_cycle, bw_latency);
      $fatal(1, "Boot Wave latency mismatch");
    end
`else
    bw_latency = first_corner_bw_cycle - first_root_bw_cycle;
    if (first_root_bw_cycle < 0 || bw_latency != 30) begin
      $display("[FAIL] Boot Wave latency mismatch: root=%0d, corner(15,15)=%0d, delta=%0d (expected 30)",
               first_root_bw_cycle, first_corner_bw_cycle, bw_latency);
      $fatal(1, "Boot Wave latency mismatch");
    end
`endif
    if (root_bw_words != 4 || corner_bw_words != 4 || corner_bw_sum != 16'hB60D) begin
      $display("[FAIL] Boot Wave integrity mismatch: root_words=%0d, corner_words=%0d, corner_sum=0x%04x (expected 4, 4, 0xB60D)",
               root_bw_words, corner_bw_words, corner_bw_sum);
      $fatal(1, "Boot Wave integrity mismatch");
    end
    $display("==> [2/3] Hardware Boot Broadcast Wave verified: (0,0) -> (15,15) in EXACT %0d cycles (4 words, sum=0x%04x, 0 drops)",
             bw_latency, corner_bw_sum);
    $display("==> [3/3] 256-Core 16x16 2D Mesh Trap-14 + Boot Wave checksum verified across ALL 255 workers (Cores 1..255) in %0d cycles: \"%s\"",
             pass_cycle, got_pass);
    $display("=== [PASS] 256-CORE MR4 NODE (mr4_node256_top, 1 MB SRAM) FULL-CHIP VERIFICATION COMPLETE ===");
    $finish;
  end
endmodule
