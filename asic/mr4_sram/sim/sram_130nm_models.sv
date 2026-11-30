// ==============================================================================
// FILE: asic/mr4_sram/sim/sram_130nm_models.sv
// Cycle-Accurate 4-State Behavioral Models for Real 130 nm Hard SRAM Macros:
//   - IHP SG13G2: RM_IHPSG13_1P_1024x16_c2_bm_bist, RM_IHPSG13_1P_4096x16_c3_bm_bist
//   - SkyWater 130 nm OpenRAM: sky130_sram_2kbyte_1rw1r_32x512_8
//
// Used by `make asic-sram-sim` (compiling `mr4_asic_top.sv` with -DSYNTHESIS)
// and post-route Gate-Level Simulation to verify exact pin polarity, byte/bit
// write masks, A_DLY tie-high, and 1-cycle read latency.
// ==============================================================================
`timescale 1ns/1ps

module RM_IHPSG13_1P_1024x16_c2_bm_bist (
  input  logic        A_CLK,
  input  logic        A_MEN,
  input  logic        A_WEN,
  input  logic        A_REN,
  input  logic [9:0]  A_ADDR,
  input  logic [15:0] A_DIN,
  output logic [15:0] A_DOUT,
  input  logic [15:0] A_BM,
  input  logic        A_DLY,
  input  logic        A_BIST_CLK,
  input  logic        A_BIST_EN,
  input  logic        A_BIST_MEN,
  input  logic        A_BIST_WEN,
  input  logic        A_BIST_REN,
  input  logic [9:0]  A_BIST_ADDR,
  input  logic [15:0] A_BIST_DIN,
  input  logic [15:0] A_BIST_BM
);
  logic [15:0] mem [0:1023];
  integer i;
  initial begin
    // Intentionally leave memory filled with non-zero pattern to prove cold boot
    // does not depend on zeroed SRAM!
    for (i = 0; i < 1024; i = i + 1) mem[i] = 16'hDEAD;
    A_DOUT = 16'h0000;
  end

  always @(posedge A_CLK) begin
    if (A_MEN) begin
      if (A_DLY !== 1'b1) begin
        $display("[FAIL] RM_IHPSG13_1P_1024x16_c2_bm_bist: A_DLY must be tied 1'b1!");
        $fatal(1, "A_DLY violation");
      end
      if (A_BIST_EN === 1'b1) begin
        $display("[FAIL] RM_IHPSG13_1P_1024x16_c2_bm_bist: unexpected A_BIST_EN=1");
        $fatal(1, "BIST violation");
      end
      if (A_WEN) begin
        mem[A_ADDR] <= (mem[A_ADDR] & ~A_BM) | (A_DIN & A_BM);
      end
      if (A_REN && !A_WEN) begin
        A_DOUT <= mem[A_ADDR];
      end
    end
  end
endmodule

module RM_IHPSG13_1P_4096x16_c3_bm_bist (
  input  logic        A_CLK,
  input  logic        A_MEN,
  input  logic        A_WEN,
  input  logic        A_REN,
  input  logic [11:0] A_ADDR,
  input  logic [15:0] A_DIN,
  output logic [15:0] A_DOUT,
  input  logic [15:0] A_BM,
  input  logic        A_DLY,
  input  logic        A_BIST_CLK,
  input  logic        A_BIST_EN,
  input  logic        A_BIST_MEN,
  input  logic        A_BIST_WEN,
  input  logic        A_BIST_REN,
  input  logic [11:0] A_BIST_ADDR,
  input  logic [15:0] A_BIST_DIN,
  input  logic [15:0] A_BIST_BM
);
  logic [15:0] mem [0:4095];
  integer i;
  initial begin
    for (i = 0; i < 4096; i = i + 1) mem[i] = 16'hDEAD;
    A_DOUT = 16'h0000;
  end

  always @(posedge A_CLK) begin
    if (A_MEN) begin
      if (A_DLY !== 1'b1) begin
        $display("[FAIL] RM_IHPSG13_1P_4096x16_c3_bm_bist: A_DLY must be tied 1'b1!");
        $fatal(1, "A_DLY violation");
      end
      if (A_WEN) begin
        mem[A_ADDR] <= (mem[A_ADDR] & ~A_BM) | (A_DIN & A_BM);
      end
      if (A_REN && !A_WEN) begin
        A_DOUT <= mem[A_ADDR];
      end
    end
  end
endmodule

module sky130_sram_2kbyte_1rw1r_32x512_8 (
  input  logic        clk0,
  input  logic        csb0,
  input  logic        web0,
  input  logic [3:0]  wmask0,
  input  logic [8:0]  addr0,
  input  logic [31:0] din0,
  output logic [31:0] dout0,
  input  logic        clk1,
  input  logic        csb1,
  input  logic [8:0]  addr1,
  output logic [31:0] dout1
);
  logic [31:0] mem [0:511];
  logic        csb0_reg, web0_reg, csb1_reg;
  logic [3:0]  wmask0_reg;
  logic [8:0]  addr0_reg, addr1_reg;
  logic [31:0] din0_reg;
  integer i;

  initial begin
    for (i = 0; i < 512; i = i + 1) mem[i] = 32'hDEAD_BEEF;
    dout0 = 32'h0;
    dout1 = 32'h0;
    csb0_reg = 1'b1;
    web0_reg = 1'b1;
    csb1_reg = 1'b1;
  end

  // Match OpenRAM sky130_sram_2kbyte_1rw1r_32x512_8.v exact timing:
  // register inputs on posedge, perform masked write & drive dout on negedge.
  always @(posedge clk0) begin
    csb0_reg   <= csb0;
    web0_reg   <= web0;
    wmask0_reg <= wmask0;
    addr0_reg  <= addr0;
    din0_reg   <= din0;
  end

  always @(negedge clk0) begin
    if (!csb0_reg && !web0_reg) begin
      if (wmask0_reg[0]) mem[addr0_reg][7:0]   <= din0_reg[7:0];
      if (wmask0_reg[1]) mem[addr0_reg][15:8]  <= din0_reg[15:8];
      if (wmask0_reg[2]) mem[addr0_reg][23:16] <= din0_reg[23:16];
      if (wmask0_reg[3]) mem[addr0_reg][31:24] <= din0_reg[31:24];
    end
    if (!csb0_reg && web0_reg) begin
      dout0 <= mem[addr0_reg];
    end else begin
      // Match VLSIDA OpenRAM behavior: dout0 is X when idle or writing
      dout0 <= 32'hx;
    end
  end

  always @(posedge clk1) begin
    csb1_reg  <= csb1;
    addr1_reg <= addr1;
  end

  always @(negedge clk1) begin
    if (!csb1_reg) begin
      dout1 <= mem[addr1_reg];
    end else begin
      // Match VLSIDA OpenRAM behavior: dout1 is X when deselected
      dout1 <= 32'hx;
    end
  end
endmodule
