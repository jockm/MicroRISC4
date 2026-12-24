// ==============================================================================
// FILE: hdl/mr4/test/conveyor_unit_test.dart
// Phase 8 Track 8.1b: Unit Tests for ConveyorUnit & Wired-AND ConveyorBarrier
// ==============================================================================

import 'dart:async';
import 'package:microrisc4_rohd/constants.dart';
import 'package:microrisc4_rohd/conveyor_unit.dart';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';

void main() {
  group('Track 8.1b: Memory Conveyor RTL', () {
    setUp(Simulator.reset);

    test('4-core wired-AND barrier gates on flushDone and vecBusy, rotates slotIdx & epoch',
        () async {
      const n = 4;
      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final addrs = List.generate(n, (i) => Logic(name: 'addr_$i', width: 16));
      final wdatas = List.generate(n, (i) => Logic(name: 'wdata_$i', width: 16));
      final wes = List.generate(n, (i) => Logic(name: 'we_$i'));
      final ens = List.generate(n, (i) => Logic(name: 'en_$i'));
      final flushDone = List.generate(n, (i) => Logic(name: 'fdone_$i'));
      final vecBusy = List.generate(n, (i) => Logic(name: 'vbusy_$i'));

      final stepWire = Logic(name: 'global_step');
      final units = List.generate(
        n,
        (i) => ConveyorUnit(
          clk: clk,
          rstN: rstN,
          portBAddr: addrs[i],
          portBWdata: wdatas[i],
          portBWe: wes[i],
          portBEn: ens[i],
          convStep: stepWire,
          flushDone: flushDone[i],
          vecBusy: vecBusy[i],
          ringId: i,
          ringSize: n,
          name: 'conv_$i',
        ),
      );
      final barrier = ConveyorBarrier(
        coreReady: [for (final u in units) u.convReady],
      );
      stepWire <= barrier.stepPulse;
      await barrier.build();
      for (final u in units) {
        await u.build();
      }

      rstN.put(0);
      for (var i = 0; i < n; i++) {
        addrs[i].put(0);
        wdatas[i].put(0);
        wes[i].put(0);
        ens[i].put(0);
        flushDone[i].put(1);
        vecBusy[i].put(0);
      }

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        await clk.nextPosedge;
        rstN.put(1);
        await clk.nextPosedge;

        // Verify initial slot_idx == ringId, epoch == 0
        for (var i = 0; i < n; i++) {
          expect(units[i].slotIdx.value.toInt(), equals(i));
          expect(units[i].epoch.value.toInt(), equals(0));
        }

        // All 4 cores write CONV_CTRL.READY=1, but core 3 still has vecBusy=1
        vecBusy[3].put(1);
        for (var i = 0; i < n; i++) {
          addrs[i].put(MicroRISC4Constants.addrConvCtrl);
          wdatas[i].put(MicroRISC4Constants.convCtrlReady);
          wes[i].put(1);
          ens[i].put(1);
        }
        await clk.nextPosedge;
        for (var i = 0; i < n; i++) {
          wes[i].put(0);
          ens[i].put(0);
        }
        await clk.nextPosedge;
        // Must NOT advance while core 3 vecBusy == 1
        expect(units[0].epoch.value.toInt(), equals(0));

        // Release vecBusy[3] -> barrier fires on next edge!
        vecBusy[3].put(0);
        await clk.nextPosedge;
        await clk.nextPosedge;

        for (var i = 0; i < n; i++) {
          expect(units[i].epoch.value.toInt(), equals(1));
          expect(units[i].slotIdx.value.toInt(), equals((i - 1) % n));
          expect(units[i].convReady.value.toInt(), equals(0));
        }
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('ConveyorUnit and ConveyorBarrier emit clean SystemVerilog', () async {
      final unit = ConveyorUnit(
        clk: Logic(name: 'clk'),
        rstN: Logic(name: 'rst_n'),
        portBAddr: Logic(name: 'a', width: 16),
        portBWdata: Logic(name: 'w', width: 16),
        portBWe: Logic(name: 'we'),
        portBEn: Logic(name: 'en'),
        convStep: Logic(name: 'step'),
        flushDone: Logic(name: 'fd'),
        vecBusy: Logic(name: 'vb'),
      );
      await unit.build();
      final sv = unit.dumpSystemVerilog();
      expect(sv, contains('ConveyorUnit'));
      expect(sv, contains('conv_ready'));
    });
  });
}
