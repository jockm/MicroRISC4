// ==============================================================================
// FILE: hdl/mr4/test/bank_mmu_test.dart
// Phase 8 Track 8.2: Unit Tests for 4 x 16K-Word BankMmu
// ==============================================================================

import 'dart:async';
import 'package:microrisc4_rohd/bank_mmu.dart';
import 'package:microrisc4_rohd/constants.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';

void main() {
  group('Track 8.2: Bank Switching / Simple MMU', () {
    setUp(Simulator.reset);

    test('CpuConfig default keeps enableBanking=false and CPU_CAPS2.b2=0', () {
      expect(const CpuConfig().enableBanking, isFalse);
      expect(
        const CpuConfig().cpuCaps2Word & MicroRISC4Constants.cap2Banking,
        equals(0),
      );
      expect(
        const CpuConfig(enableBanking: true).cpuCaps2Word &
            MicroRISC4Constants.cap2Banking,
        equals(MicroRISC4Constants.cap2Banking),
      );
    });

    test('Reset maps 0,1,2,3; BANK_SEL2 remaps; low MMIO & conveyor stay pinned',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final bAddr = Logic(name: 'b_addr', width: 16);
      final bWdata = Logic(name: 'b_wdata', width: 16);
      final bWe = Logic(name: 'b_we');
      final bEn = Logic(name: 'b_en');
      final xAddr = Logic(name: 'x_addr', width: 16);

      final mmu = BankMmu(
        clk: clk,
        rstN: rstN,
        portBAddr: bAddr,
        portBWdata: bWdata,
        portBWe: bWe,
        portBEn: bEn,
        xlateAddr: xAddr,
        bankCount: 16,
        pinConveyor: true,
        conveyorBase: 0xFC00,
      );
      await mmu.build();

      rstN.put(0);
      bAddr.put(0);
      bWdata.put(0);
      bWe.put(0);
      bEn.put(0);
      xAddr.put(0x8000);

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        await clk.nextPosedge;
        rstN.put(1);
        await clk.nextPosedge;

        // Default contiguous identity mapping: windows 0..3 -> banks 0..3
        for (var w = 0; w < 4; w++) {
          xAddr.put((w << 14) | 0x0400);
          expect(mmu.activeBank.value.toInt(), equals(w));
          expect(mmu.physAddr.value.toInt(), equals((w << 14) | 0x0400));
        }

        // Remap Window 2 (0x8000-0xBFFF) -> physical bank 7
        bAddr.put(MicroRISC4Constants.addrBankSel2);
        bWdata.put(7);
        bWe.put(1);
        bEn.put(1);
        await clk.nextPosedge;
        bWe.put(0);
        bEn.put(0);

        xAddr.put(0x8123);
        expect(mmu.activeBank.value.toInt(), equals(7));
        expect(mmu.physAddr.value.toInt(), equals((7 << 14) | 0x0123));

        // Remap Window 0 -> bank 9 and Window 3 -> bank 11
        bAddr.put(MicroRISC4Constants.addrBankSel0);
        bWdata.put(9);
        bWe.put(1);
        bEn.put(1);
        await clk.nextPosedge;
        bAddr.put(MicroRISC4Constants.addrBankSel3);
        bWdata.put(11);
        await clk.nextPosedge;
        bWe.put(0);
        bEn.put(0);

        // Low MMIO/trap vectors stay pinned to bank 0!
        xAddr.put(0x0100);
        expect(mmu.isPinned.value.toInt(), equals(1));
        expect(mmu.activeBank.value.toInt(), equals(0));

        // Normal code/data in window 0 uses bank 9
        xAddr.put(0x0400);
        expect(mmu.isPinned.value.toInt(), equals(0));
        expect(mmu.activeBank.value.toInt(), equals(9));

        // Pinned conveyor window (0xFC00-0xFFFF) stays pinned to bank 3!
        xAddr.put(0xFC00);
        expect(mmu.isPinned.value.toInt(), equals(1));
        expect(mmu.activeBank.value.toInt(), equals(3));

        // Normal window 3 below 0xFC00 uses bank 11
        xAddr.put(0xFBF0);
        expect(mmu.isPinned.value.toInt(), equals(0));
        expect(mmu.activeBank.value.toInt(), equals(11));

        // Clean SV emission
        final sv = mmu.dumpSystemVerilog();
        expect(sv, contains('BankMmu'));
        expect(sv, contains('phys_addr'));
      } finally {
        await Simulator.endSimulation();
      }
    });
  });
}
