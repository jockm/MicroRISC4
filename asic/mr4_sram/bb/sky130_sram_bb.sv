// ==============================================================================
// FILE: asic/mr4_sram/bb/sky130_sram_bb.sv
// Yosys Blackbox Stub for SkyWater 130 nm OpenRAM 2KB 1RW+1R SRAM Macro
// Used ONLY by standalone `make asic-sram-check` (ORFS uses foundry .lib files).
// ==============================================================================

(* blackbox *)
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
endmodule
