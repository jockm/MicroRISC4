// ==============================================================================
// FILE: asic/mr4_fakeram/bb/fakeram_bb.sv
// Yosys Blackbox Stubs for ORFS FakeRAM Macros (45 nm & 7 nm, Track G.1)
// Used ONLY by standalone `make asic-fakeram-check` (ORFS uses PDK .lib files).
// ==============================================================================

(* blackbox *)
module fakeram45_1024x32 (
  input  logic        clk,
  input  logic        ce_in,
  input  logic        we_in,
  input  logic [9:0]  addr_in,
  input  logic [31:0] wd_in,
  input  logic [31:0] w_mask_in,
  output logic [31:0] rd_out
);
endmodule

(* blackbox *)
module fakeram7_2048x39 (
  input  logic        clk,
  input  logic        ce_in,
  input  logic        we_in,
  input  logic [10:0] addr_in,
  input  logic [38:0] wd_in,
  output logic [38:0] rd_out
);
endmodule
