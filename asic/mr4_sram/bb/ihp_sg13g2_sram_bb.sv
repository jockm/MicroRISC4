// ==============================================================================
// FILE: asic/mr4_sram/bb/ihp_sg13g2_sram_bb.sv
// Yosys Blackbox Stubs for IHP 130 nm SG13G2 Foundry 1P SRAM Macros
// Used ONLY by standalone `make asic-sram-check` (ORFS uses foundry .lib files).
// ==============================================================================

(* blackbox *)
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
endmodule

(* blackbox *)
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
endmodule
