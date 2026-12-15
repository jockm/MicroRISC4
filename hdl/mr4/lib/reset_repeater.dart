// ==============================================================================
// FILE: hdl/mr4/lib/reset_repeater.dart
// Keep-Preserved 1-FF Local Reset Repeater for Multi-Core Fanout Isolation (F.1)
//
// Emits `(* keep = "true", syn_preserve = 1, dont_touch = "true" *)` on both
// active-low (`q`) and active-high (`q_n`) registered outputs so Yosys
// `opt_merge` / `opt_dff` never collapses per-core reset repeaters back into a
// single high-fanout global reset net on 16-56 core ECP5/ASIC designs.
// ==============================================================================

import 'package:rohd/rohd.dart';

class ResetRepeater extends Module with SystemVerilog {
  ResetRepeater({
    required Logic clk,
    required Logic d,
    super.name = 'reset_repeater',
  }) {
    clk = addInput('clk', clk);
    d = addInput('d', d);
    final qOut = addOutput('q');
    final qNOut = addOutput('q_n');

    final qReg = Logic(name: 'q_reg');
    final qNReg = Logic(name: 'qn_reg');
    Sequential(clk, [
      qReg < d,
      qNReg < ~d,
    ]);
    // Power-on safe defaults matching ECP5 GSR (active-low reset = 0, active-high = 1)
    qReg.put(0);
    qNReg.put(1);

    qOut <= qReg;
    qNOut <= qNReg;
  }

  /// Registered active-low reset (`rst_n`), 1 cycle delayed from `d`.
  Logic get q => output('q');

  /// Registered active-high reset (`reset`), 1 cycle delayed from `~d`.
  Logic get qN => output('q_n');

  @override
  String get definitionName => 'mr4_reset_repeater';

  @override
  String definitionVerilog(String definitionType) => '''
(* keep_hierarchy = "true" *)
module $definitionType (
  input  logic clk,
  input  logic d,
  (* keep = "true" *) output logic q,
  (* keep = "true" *) output logic q_n
);
  (* keep = "true", syn_preserve = 1, dont_touch = "true" *)
  logic q_reg = 1'b0;
  (* keep = "true", syn_preserve = 1, dont_touch = "true" *)
  logic qn_reg = 1'b1;

  always_ff @(posedge clk) begin
    q_reg  <= d;
    qn_reg <= ~d;
  end

  assign q   = q_reg;
  assign q_n = qn_reg;
endmodule
''';
}

/// Builds a 1-level (<=8 cores) or 2-level (>8 cores, fanout <= 8/branch)
/// keep-preserved reset repeater tree from an active-low root `rootRstN`.
class PerCoreResetTree {
  final List<Logic> coreRstN;
  final List<Logic> coreReset;

  PerCoreResetTree._(this.coreRstN, this.coreReset);

  factory PerCoreResetTree.build({
    required Logic clk,
    required Logic rootRstN,
    required int coreCount,
    int groupSize = 8,
    String prefix = 'rst_tree',
  }) {
    if (coreCount <= 1) {
      return PerCoreResetTree._([rootRstN], [~rootRstN]);
    }
    final useTwoLevel = coreCount > groupSize;
    final groupSources = <Logic>[];
    if (useTwoLevel) {
      final numGroups = (coreCount + groupSize - 1) ~/ groupSize;
      for (var g = 0; g < numGroups; g++) {
        final grp = ResetRepeater(
          clk: clk,
          d: rootRstN,
          name: '${prefix}_grp_$g',
        );
        groupSources.add(grp.q);
      }
    }
    final rstNs = <Logic>[];
    final resets = <Logic>[];
    for (var c = 0; c < coreCount; c++) {
      final src = useTwoLevel ? groupSources[c ~/ groupSize] : rootRstN;
      final leaf = ResetRepeater(
        clk: clk,
        d: src,
        name: '${prefix}_core_$c',
      );
      rstNs.add(leaf.q);
      resets.add(leaf.qN);
    }
    return PerCoreResetTree._(rstNs, resets);
  }
}

/// Keep-preserved N-bit synchronous-reset register for ASIC fanout isolation.
/// Prevents Yosys `opt_merge` from collapsing dedicated local index-mirror FFs
/// back onto high-fanout SRAM/incrementer nets (e.g. `portAAddr[3:0] -> BTB`).
class KeepSyncReg extends Module with SystemVerilog {
  final int width;

  KeepSyncReg({
    required Logic clk,
    required Logic reset,
    required Logic d,
    required Logic rstVal,
    required this.width,
    super.name = 'keep_sync_reg',
  }) {
    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    d = addInput('d', d, width: width);
    rstVal = addInput('rst_val', rstVal, width: width);
    final qOut = addOutput('q', width: width);

    final qReg = Logic(name: 'q_reg', width: width);
    Sequential(clk, [
      If(reset, then: [
        qReg < rstVal,
      ], orElse: [
        qReg < d,
      ]),
    ]);
    qOut <= qReg;
  }

  Logic get q => output('q');

  @override
  String get definitionName => 'mr4_keep_sync_reg_w$width';

  @override
  String definitionVerilog(String definitionType) => '''
(* keep_hierarchy = "true" *)
module $definitionType (
  input  logic clk,
  input  logic reset,
  input  logic [${width - 1}:0] d,
  input  logic [${width - 1}:0] rst_val,
  output logic [${width - 1}:0] q
);
  always_ff @(posedge clk) begin
    if (reset) q <= rst_val;
    else       q <= d;
  end
endmodule
''';
}

/// Keep-preserved N-bit synchronous-reset register with compile-time constant
/// reset value (`${width}'d$resetValue`), avoiding an external runtime `rst_val`
/// MUX2 on critical read-pointer / BTB index paths in ASIC synthesis.
class KeepConstSyncReg extends Module with SystemVerilog {
  final int width;
  final int resetValue;

  KeepConstSyncReg({
    required Logic clk,
    required Logic reset,
    required Logic d,
    required this.width,
    required this.resetValue,
    super.name = 'keep_const_reg',
  }) {
    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    d = addInput('d', d, width: width);
    final qOut = addOutput('q', width: width);

    final qReg = Logic(name: 'q_reg', width: width);
    final rstConst = Const(resetValue, width: width);
    Sequential(clk, [
      If(reset, then: [
        qReg < rstConst,
      ], orElse: [
        qReg < d,
      ]),
    ]);
    qOut <= qReg;
  }

  Logic get q => output('q');

  @override
  String get definitionName => 'mr4_keep_const_reg_w${width}_r$resetValue';

  @override
  String definitionVerilog(String definitionType) => '''
(* keep_hierarchy = "true" *)
module $definitionType (
  input  logic clk,
  input  logic reset,
  input  logic [${width - 1}:0] d,
  output logic [${width - 1}:0] q
);
  always_ff @(posedge clk) begin
    if (reset) q <= ${width}'d$resetValue;
    else       q <= d;
  end
endmodule
''';
}
