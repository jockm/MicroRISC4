// ==============================================================================
// FILE: asic/mr4_fakeram/sim/fakeram_models.sv
// Cycle-Accurate 4-State Behavioral Models for ORFS FakeRAM Macros (Track G.1)
//   - Nangate 45 nm: fakeram45_1024x32 (1024x32 with per-bit w_mask_in)
//   - ASAP7 7 nm:    fakeram7_2048x39  (2048x39 unmasked 1P SRAM)
// ==============================================================================
`timescale 1ns/1ps

module fakeram45_1024x32 (
  input  logic        clk,
  input  logic        ce_in,
  input  logic        we_in,
  input  logic [9:0]  addr_in,
  input  logic [31:0] wd_in,
  input  logic [31:0] w_mask_in,
  output logic [31:0] rd_out
);
  logic [31:0] mem [0:1023];
  integer i;
  initial begin
    for (i = 0; i < 1024; i = i + 1) mem[i] = 32'hDEAD_BEEF;
    rd_out = 32'h0;
  end

  always @(posedge clk) begin
    if (ce_in) begin
      if (we_in) begin
        mem[addr_in] <= (mem[addr_in] & ~w_mask_in) | (wd_in & w_mask_in);
      end else begin
        rd_out <= mem[addr_in];
      end
    end
  end
endmodule

module fakeram7_2048x39 (
  input  logic        clk,
  input  logic        ce_in,
  input  logic        we_in,
  input  logic [10:0] addr_in,
  input  logic [38:0] wd_in,
  output logic [38:0] rd_out
);
  logic [38:0] mem [0:2047];
  integer i;
  initial begin
    for (i = 0; i < 2048; i = i + 1) mem[i] = 39'h55_DEAD_BEEF;
    rd_out = 39'h0;
  end

  always @(posedge clk) begin
    if (ce_in) begin
      if (we_in) begin
        mem[addr_in] <= wd_in;
      end else begin
        rd_out <= mem[addr_in];
      end
    end
  end
endmodule
