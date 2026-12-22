import 'dart:async';

import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/reset_repeater.dart';
import 'package:microrisc4_rohd/ulx3s_top.dart';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';

class _ResetTreeHarness extends Module {
  late final List<Logic> coreRstN;
  late final List<Logic> coreReset;

  _ResetTreeHarness(
    Logic clk,
    Logic rootRstN, {
    required int coreCount,
  }) : super(name: 'reset_tree_harness_$coreCount') {
    clk = addInput('clk', clk);
    rootRstN = addInput('root_rst_n', rootRstN);
    final tree = PerCoreResetTree.build(
      clk: clk,
      rootRstN: rootRstN,
      coreCount: coreCount,
    );
    coreRstN = [
      for (var c = 0; c < coreCount; c++)
        addOutput('core_rst_n_$c')..gets(tree.coreRstN[c]),
    ];
    coreReset = [
      for (var c = 0; c < coreCount; c++)
        addOutput('core_reset_$c')..gets(tree.coreReset[c]),
    ];
  }
}

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  group('PerCoreResetTree (Track F.1)', () {
    test('1-level tree (<=8 cores) releases all 4 cores in lockstep after 1 cycle',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final rootRstN = Logic(name: 'root_rst_n');
      final dut = _ResetTreeHarness(clk, rootRstN, coreCount: 4);
      await dut.build();

      // Verify SV has 4 keep-preserved mr4_reset_repeater instances and no group repeaters
      final sv = dut.dumpSystemVerilog();
      expect(
        RegExp(r'\bmr4_reset_repeater\s+rst_tree_core_\d+').allMatches(sv).length,
        equals(4),
      );
      expect(sv.contains('rst_tree_grp_'), isFalse);
      expect(sv.contains('keep_hierarchy = "true"'), isTrue);
      expect(sv.contains('keep = "true"'), isTrue);
      expect(sv.contains('syn_preserve = 1'), isTrue);

      Future<void> tick() async {
        await clk.nextPosedge;
        await Simulator.postTick.first;
      }

      rootRstN.put(0);
      unawaited(Simulator.run());
      try {
        await tick();
        await tick();
        for (var c = 0; c < 4; c++) {
          expect(dut.coreRstN[c].value.toInt(), equals(0));
          expect(dut.coreReset[c].value.toInt(), equals(1));
        }

        // Release rootRstN; 1-level repeater releases on next posedge
        rootRstN.put(1);
        await tick();
        for (var c = 0; c < 4; c++) {
          expect(dut.coreRstN[c].value.toInt(), equals(1));
          expect(dut.coreReset[c].value.toInt(), equals(0));
        }

        // Re-assert reset; all 4 cores assert together on next posedge
        rootRstN.put(0);
        await tick();
        for (var c = 0; c < 4; c++) {
          expect(dut.coreRstN[c].value.toInt(), equals(0));
          expect(dut.coreReset[c].value.toInt(), equals(1));
        }
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('2-level tree (>8 cores) releases all 16 cores in lockstep after 2 cycles',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final rootRstN = Logic(name: 'root_rst_n');
      final dut = _ResetTreeHarness(clk, rootRstN, coreCount: 16);
      await dut.build();

      // 2 group repeaters (16 / 8) + 16 leaf repeaters = 18 instances
      final sv = dut.dumpSystemVerilog();
      expect(
        RegExp(r'\bmr4_reset_repeater\s+rst_tree_grp_\d+').allMatches(sv).length,
        equals(2),
      );
      expect(
        RegExp(r'\bmr4_reset_repeater\s+rst_tree_core_\d+').allMatches(sv).length,
        equals(16),
      );

      Future<void> tick() async {
        await clk.nextPosedge;
        await Simulator.postTick.first;
      }

      rootRstN.put(0);
      unawaited(Simulator.run());
      try {
        await tick();
        await tick();
        for (var c = 0; c < 16; c++) {
          expect(dut.coreRstN[c].value.toInt(), equals(0));
          expect(dut.coreReset[c].value.toInt(), equals(1));
        }

        // Release rootRstN: after 1 cycle still held in reset (group stage propagating)
        rootRstN.put(1);
        await tick();
        for (var c = 0; c < 16; c++) {
          expect(dut.coreRstN[c].value.toInt(), equals(0));
          expect(dut.coreReset[c].value.toInt(), equals(1));
        }

        // After 2nd cycle: all 16 cores release in exact lockstep
        await tick();
        for (var c = 0; c < 16; c++) {
          expect(dut.coreRstN[c].value.toInt(), equals(1));
          expect(dut.coreReset[c].value.toInt(), equals(0));
        }
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('Ulx3sTop(nocCores: 8) emits 8 keep-preserved reset repeaters',
        () async {
      final clk25 = SimpleClockGenerator(10).clk;
      final btnPwrN = Logic(name: 'btn_pwr_n');
      final ftdiTxd = Logic(name: 'ftdi_txd');
      final top = Ulx3sTop(
        clk25mhz: clk25,
        btnPwrN: btnPwrN,
        ftdiTxd: ftdiTxd,
        config: const CpuConfig(
          coreId: 0,
          enableCpuid: true,
          enableUart: true,
          enableCrossTraps: false,
          enableMathAccel: false,
          memWords: 2048,
          nocChannels: 1,
          nocFifoDepth: 16,
        ),
        nocCores: 8,
        workerMemWords: 2048,
      );
      await top.build();
      final sv = top.dumpSystemVerilog();
      expect(
        RegExp(r'\bmr4_reset_repeater\s+ulx3s_rst_core_\d+').allMatches(sv).length,
        equals(8),
      );
    });
  });
}
