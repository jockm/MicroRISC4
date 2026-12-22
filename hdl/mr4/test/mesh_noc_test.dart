// ==============================================================================
// FILE: hdl/mr4/test/mesh_noc_test.dart
// Comprehensive 2D Mesh & Torus NoC Verification (Track F.2):
//   1. Mr4MeshRouter XY routing, Torus wrap-around shortest-path, round-robin
//      multi-port contention fairness, and lossless backpressure
//   2. 4x4 (16-Node) Pure Mesh & Torus fabric hop-latency scaling (O(sqrt(N)))
//      and 8-stream parallel bisection bandwidth verification
//   3. 4x4 (16-Tile) Mr4MeshCluster hierarchical blackbox & flat RTL generation
// ==============================================================================

import 'dart:async';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/memory_factory.dart';
import 'package:microrisc4_rohd/mesh_router.dart';
import 'package:microrisc4_rohd/mr4_mesh_tile.dart';
import 'package:microrisc4_rohd/noc_cache_wrapper.dart';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';

/// Pure 4x4 (16-router) fabric harness without CPU cores for fast cycle-exact
/// hop latency, wrap-around, and 8-stream bisection bandwidth verification.
class _MeshFabric4x4 extends Module {
  final int cols = 4;
  final int rows = 4;
  final bool torus;
  final bool pipelineRouter;

  late final List<Logic> lInValid;
  late final List<Logic> lInType;
  late final List<Logic> lInDst;
  late final List<Logic> lInPayload;
  late final List<Logic> lOutReady;

  late final List<Logic> lInReady;
  late final List<Logic> lOutValid;
  late final List<Logic> lOutType;
  late final List<Logic> lOutSrc;
  late final List<Logic> lOutDst;
  late final List<Logic> lOutPayload;

  _MeshFabric4x4(
    Logic clk,
    Logic reset, {
    this.torus = false,
    this.pipelineRouter = false,
  }) : super(name: torus ? 'torus_fabric_4x4' : 'mesh_fabric_4x4') {
    clk = addInput('clk', clk);
    reset = addInput('reset', reset);

    final n = cols * rows;
    lInValid = List.generate(n, (i) => addInput('l_in_v_$i', Logic()));
    lInType = List.generate(n, (i) => addInput('l_in_t_$i', Logic()));
    lInDst = List.generate(n, (i) => addInput('l_in_dst_$i', Logic(width: 4), width: 4));
    lInPayload = List.generate(n, (i) => addInput('l_in_p_$i', Logic(width: 16), width: 16));
    lOutReady = List.generate(n, (i) => addInput('l_out_rdy_$i', Logic()));

    lInReady = List.generate(n, (i) => addOutput('l_in_rdy_$i'));
    lOutValid = List.generate(n, (i) => addOutput('l_out_v_$i'));
    lOutType = List.generate(n, (i) => addOutput('l_out_t_$i'));
    lOutSrc = List.generate(n, (i) => addOutput('l_out_src_$i', width: 4));
    lOutDst = List.generate(n, (i) => addOutput('l_out_dst_$i', width: 4));
    lOutPayload = List.generate(n, (i) => addOutput('l_out_p_$i', width: 16));

    // Directed inter-router link bundles
    final nV = List.generate(n, (i) => Logic(name: 'nV_$i'));
    final nT = List.generate(n, (i) => Logic(name: 'nT_$i'));
    final nSc = List.generate(n, (i) => Logic(name: 'nSc_$i', width: 4));
    final nDc = List.generate(n, (i) => Logic(name: 'nDc_$i', width: 4));
    final nP = List.generate(n, (i) => Logic(name: 'nP_$i', width: 16));
    final nR = List.generate(n, (i) => Logic(name: 'nR_$i'));

    final sV = List.generate(n, (i) => Logic(name: 'sV_$i'));
    final sT = List.generate(n, (i) => Logic(name: 'sT_$i'));
    final sSc = List.generate(n, (i) => Logic(name: 'sSc_$i', width: 4));
    final sDc = List.generate(n, (i) => Logic(name: 'sDc_$i', width: 4));
    final sP = List.generate(n, (i) => Logic(name: 'sP_$i', width: 16));
    final sR = List.generate(n, (i) => Logic(name: 'sR_$i'));

    final eV = List.generate(n, (i) => Logic(name: 'eV_$i'));
    final eT = List.generate(n, (i) => Logic(name: 'eT_$i'));
    final eSc = List.generate(n, (i) => Logic(name: 'eSc_$i', width: 4));
    final eDc = List.generate(n, (i) => Logic(name: 'eDc_$i', width: 4));
    final eP = List.generate(n, (i) => Logic(name: 'eP_$i', width: 16));
    final eR = List.generate(n, (i) => Logic(name: 'eR_$i'));

    final wV = List.generate(n, (i) => Logic(name: 'wV_$i'));
    final wT = List.generate(n, (i) => Logic(name: 'wT_$i'));
    final wSc = List.generate(n, (i) => Logic(name: 'wSc_$i', width: 4));
    final wDc = List.generate(n, (i) => Logic(name: 'wDc_$i', width: 4));
    final wP = List.generate(n, (i) => Logic(name: 'wP_$i', width: 16));
    final wR = List.generate(n, (i) => Logic(name: 'wR_$i'));

    int idx(int x, int y) => y * cols + x;
    final z1 = Const(0);
    final o1 = Const(1);
    final z4 = Const(0, width: 4);
    final z16 = Const(0, width: 16);

    for (var y = 0; y < rows; y++) {
      for (var x = 0; x < cols; x++) {
        final i = idx(x, y);
        final hasN = torus || y > 0;
        final hasS = torus || y < rows - 1;
        final hasW = torus || x > 0;
        final hasE = torus || x < cols - 1;

        final nNbr = idx(x, (y + rows - 1) % rows);
        final sNbr = idx(x, (y + 1) % rows);
        final wNbr = idx((x + cols - 1) % cols, y);
        final eNbr = idx((x + 1) % cols, y);

        final r = Mr4MeshRouter(
          clk: clk,
          reset: reset,
          tileId: Const(i, width: 4),
          nInValid: hasN ? sV[nNbr] : z1,
          nInType: hasN ? sT[nNbr] : z1,
          nInSrc: hasN ? sSc[nNbr] : z4,
          nInDst: hasN ? sDc[nNbr] : z4,
          nInPayload: hasN ? sP[nNbr] : z16,
          nOutReady: hasN ? nR[i] : o1,
          sInValid: hasS ? nV[sNbr] : z1,
          sInType: hasS ? nT[sNbr] : z1,
          sInSrc: hasS ? nSc[sNbr] : z4,
          sInDst: hasS ? nDc[sNbr] : z4,
          sInPayload: hasS ? nP[sNbr] : z16,
          sOutReady: hasS ? sR[i] : o1,
          eInValid: hasE ? wV[eNbr] : z1,
          eInType: hasE ? wT[eNbr] : z1,
          eInSrc: hasE ? wSc[eNbr] : z4,
          eInDst: hasE ? wDc[eNbr] : z4,
          eInPayload: hasE ? wP[eNbr] : z16,
          eOutReady: hasE ? eR[i] : o1,
          wInValid: hasW ? eV[wNbr] : z1,
          wInType: hasW ? eT[wNbr] : z1,
          wInSrc: hasW ? eSc[wNbr] : z4,
          wInDst: hasW ? eDc[wNbr] : z4,
          wInPayload: hasW ? eP[wNbr] : z16,
          wOutReady: hasW ? wR[i] : o1,
          lInValid: lInValid[i],
          lInType: lInType[i],
          lInDst: lInDst[i],
          lInPayload: lInPayload[i],
          lOutReady: lOutReady[i],
          meshCols: cols,
          meshRows: rows,
          torus: torus,
          pipelineRouter: pipelineRouter,
          name: 'rtr_${x}_$y',
        );

        if (hasN) sR[nNbr] <= r.nInReady;
        if (hasS) nR[sNbr] <= r.sInReady;
        if (hasE) wR[eNbr] <= r.eInReady;
        if (hasW) eR[wNbr] <= r.wInReady;

        nV[i] <= r.nOutValid;
        nT[i] <= r.nOutType;
        nSc[i] <= r.nOutSrc;
        nDc[i] <= r.nOutDst;
        nP[i] <= r.nOutPayload;

        sV[i] <= r.sOutValid;
        sT[i] <= r.sOutType;
        sSc[i] <= r.sOutSrc;
        sDc[i] <= r.sOutDst;
        sP[i] <= r.sOutPayload;

        eV[i] <= r.eOutValid;
        eT[i] <= r.eOutType;
        eSc[i] <= r.eOutSrc;
        eDc[i] <= r.eOutDst;
        eP[i] <= r.eOutPayload;

        wV[i] <= r.wOutValid;
        wT[i] <= r.wOutType;
        wSc[i] <= r.wOutSrc;
        wDc[i] <= r.wOutDst;
        wP[i] <= r.wOutPayload;

        lInReady[i] <= r.lInReady;
        lOutValid[i] <= r.lOutValid;
        lOutType[i] <= r.lOutType;
        lOutSrc[i] <= r.lOutSrc;
        lOutDst[i] <= r.lOutDst;
        lOutPayload[i] <= r.lOutPayload;
      }
    }
  }
}

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  group('Mr4MeshRouter Standalone (Track F.2)', () {
    test('XY dimension-order routing, multi-port fairness, and lossless backpressure',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic(name: 'reset');
      // Tile (1, 1) -> id = (1 << 2) | 1 = 5
      final tileId = Logic(name: 'tile_id', width: 4);

      final nV = Logic(), nT = Logic(), nSc = Logic(width: 4), nDc = Logic(width: 4), nP = Logic(width: 16), nOR = Logic();
      final sV = Logic(), sT = Logic(), sSc = Logic(width: 4), sDc = Logic(width: 4), sP = Logic(width: 16), sOR = Logic();
      final eV = Logic(), eT = Logic(), eSc = Logic(width: 4), eDc = Logic(width: 4), eP = Logic(width: 16), eOR = Logic();
      final wV = Logic(), wT = Logic(), wSc = Logic(width: 4), wDc = Logic(width: 4), wP = Logic(width: 16), wOR = Logic();
      final lV = Logic(), lT = Logic(), lDc = Logic(width: 4), lP = Logic(width: 16), lOR = Logic();

      final rtr = Mr4MeshRouter(
        clk: clk,
        reset: reset,
        tileId: tileId,
        nInValid: nV, nInType: nT, nInSrc: nSc, nInDst: nDc, nInPayload: nP, nOutReady: nOR,
        sInValid: sV, sInType: sT, sInSrc: sSc, sInDst: sDc, sInPayload: sP, sOutReady: sOR,
        eInValid: eV, eInType: eT, eInSrc: eSc, eInDst: eDc, eInPayload: eP, eOutReady: eOR,
        wInValid: wV, wInType: wT, wInSrc: wSc, wInDst: wDc, wInPayload: wP, wOutReady: wOR,
        lInValid: lV, lInType: lT, lInDst: lDc, lInPayload: lP, lOutReady: lOR,
        meshCols: 4,
        meshRows: 4,
        torus: false,
      );
      await rtr.build();

      void clearInputs() {
        for (final v in [nV, sV, eV, wV, lV, nT, sT, eT, wT, lT]) {
          v.put(0);
        }
        for (final id in [nSc, sSc, eSc, wSc, nDc, sDc, eDc, wDc, lDc]) {
          id.put(0);
        }
        for (final p in [nP, sP, eP, wP, lP]) {
          p.put(0);
        }
        for (final r in [nOR, sOR, eOR, wOR, lOR]) {
          r.put(1);
        }
      }

      Future<void> tick() async {
        await clk.nextPosedge;
        await Simulator.postTick.first;
      }

      clearInputs();
      reset.put(1);
      tileId.put(5); // (x=1, y=1)

      unawaited(Simulator.run());
      try {
        await tick();
        reset.put(0);
        await tick();

        // Test XY routing from Local (1,1):
        // 1. dst = (3,2) = 11 -> X differs (3 > 1) -> East!
        lV.put(1);
        lDc.put((2 << 2) | 3);
        lP.put(0xEA57);
        expect(rtr.eOutValid.value.toInt(), equals(1));
        expect(rtr.eOutPayload.value.toInt(), equals(0xEA57));
        expect(rtr.eOutSrc.value.toInt(), equals(5));
        expect(rtr.sOutValid.value.toInt(), equals(0));

        // 2. dst = (0,3) = 12 -> X differs (0 < 1) -> West!
        lDc.put((3 << 2) | 0);
        lP.put(0xBEEF);
        expect(rtr.wOutValid.value.toInt(), equals(1));
        expect(rtr.wOutPayload.value.toInt(), equals(0xBEEF));

        // 3. dst = (1,3) = 13 -> X matches, Y > 1 -> South!
        lDc.put((3 << 2) | 1);
        lP.put(0x5007);
        expect(rtr.sOutValid.value.toInt(), equals(1));
        expect(rtr.sOutPayload.value.toInt(), equals(0x5007));

        // 4. dst = (1,0) = 1 -> X matches, Y < 1 -> North!
        lDc.put((0 << 2) | 1);
        lP.put(0xABCD);
        expect(rtr.nOutValid.value.toInt(), equals(1));
        expect(rtr.nOutPayload.value.toInt(), equals(0xABCD));

        // 5. dst = (1,1) = 5 -> Local self-eject!
        lDc.put(5);
        lP.put(0x10CA);
        expect(rtr.lOutValid.value.toInt(), equals(1));
        expect(rtr.lOutPayload.value.toInt(), equals(0x10CA));
        lV.put(0);
        await tick();

        // 6. Simultaneous 4-way contention toward South (dst = (1,3) = 13)
        //    from N, E, W, and L under alternating backpressure!
        const dstS = (3 << 2) | 1;
        nV.put(1); nSc.put(1); nDc.put(dstS); nP.put(0xA001);
        eV.put(1); eSc.put(6); eDc.put(dstS); eP.put(0xA002);
        wV.put(1); wSc.put(4); wDc.put(dstS); wP.put(0xA003);
        sOR.put(0); // stall South output while latching N, E, W into input buffers
        await tick();
        // Deassert N/E/W inputs (now buffered inside in_buf_n/e/w) and inject Local
        nV.put(0); eV.put(0); wV.put(0);
        lV.put(1); lDc.put(dstS); lP.put(0xA004);

        final received = <int>[];
        for (var cyc = 0; cyc < 12; cyc++) {
          final rdy = (cyc % 2 == 1) ? 1 : 0; // toggle backpressure every cycle!
          sOR.put(rdy);
          if (rdy == 1 && rtr.sOutValid.value.toInt() == 1) {
            received.add(rtr.sOutPayload.value.toInt());
          }
          final lConsumed = rtr.lInReady.value.toInt() == 1;
          await tick();
          if (lConsumed) lV.put(0);
        }
        expect(received.toSet(), equals({0xA001, 0xA002, 0xA003, 0xA004}),
            reason: 'All 4 contending packets must emerge losslessly under backpressure');
        expect(received.length, equals(4));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('Torus mode routes shortest wrap-around path (0,0)->(3,0) via West and (0,0)->(0,3) via North',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic();
      final tileId = Logic(width: 4);
      final z1 = Const(0);
      final o1 = Const(1);
      final z4 = Const(0, width: 4);
      final z16 = Const(0, width: 16);
      final lV = Logic(), lDc = Logic(width: 4), lP = Logic(width: 16);

      final rtr = Mr4MeshRouter(
        clk: clk,
        reset: reset,
        tileId: tileId,
        nInValid: z1, nInType: z1, nInSrc: z4, nInDst: z4, nInPayload: z16, nOutReady: o1,
        sInValid: z1, sInType: z1, sInSrc: z4, sInDst: z4, sInPayload: z16, sOutReady: o1,
        eInValid: z1, eInType: z1, eInSrc: z4, eInDst: z4, eInPayload: z16, eOutReady: o1,
        wInValid: z1, wInType: z1, wInSrc: z4, wInDst: z4, wInPayload: z16, wOutReady: o1,
        lInValid: lV, lInType: z1, lInDst: lDc, lInPayload: lP, lOutReady: o1,
        meshCols: 4,
        meshRows: 4,
        torus: true,
      );
      await rtr.build();

      reset.put(1);
      tileId.put(0); // (0, 0)
      lV.put(0);
      lDc.put(0);
      lP.put(0);

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        await Simulator.postTick.first;
        reset.put(0);
        await clk.nextPosedge;
        await Simulator.postTick.first;

        // (0,0) -> (3,0): dx=3 > halfX(2) -> West wrap-around (1 hop!)
        lV.put(1);
        lDc.put(3);
        lP.put(0x1111);
        await Simulator.postTick.first;
        expect(rtr.wOutValid.value.toInt(), equals(1));
        expect(rtr.eOutValid.value.toInt(), equals(0));

        // (0,0) -> (0,3) = 12: dy=3 > halfY(2) -> North wrap-around (1 hop!)
        lDc.put(12);
        lP.put(0x2222);
        await Simulator.postTick.first;
        expect(rtr.nOutValid.value.toInt(), equals(1));
        expect(rtr.sOutValid.value.toInt(), equals(0));
      } finally {
        await Simulator.endSimulation();
      }
    });
  });

  group('4x4 (16-Node) Mesh vs Torus Fabric Scaling (Track F.2)', () {
    test('4x4 2D Mesh: corner-to-corner 6 hops + 8 parallel bisection streams',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic();
      final dut = _MeshFabric4x4(clk, reset, torus: false);
      await dut.build();

      Future<void> tick() async {
        await clk.nextPosedge;
        await Simulator.postTick.first;
      }

      reset.put(1);
      for (var i = 0; i < 16; i++) {
        dut.lInValid[i].put(0);
        dut.lInType[i].put(0);
        dut.lInDst[i].put(0);
        dut.lInPayload[i].put(0);
        dut.lOutReady[i].put(1);
      }

      unawaited(Simulator.run());
      try {
        await tick();
        reset.put(0);
        await tick();

        // 1. Exact hop latency: corner (0,0)=0 -> corner (3,3)=15 on 4x4 Mesh = 6 hops!
        dut.lInValid[0].put(1);
        dut.lInDst[0].put(15);
        dut.lInPayload[0].put(0xC0DE);
        expect(dut.lInReady[0].value.toInt(), equals(1));

        var hops = 0;
        var arrived = false;
        for (var c = 1; c <= 12; c++) {
          await tick();
          dut.lInValid[0].put(0);
          if (dut.lOutValid[15].value.toInt() == 1) {
            hops = c;
            arrived = true;
            expect(dut.lOutSrc[15].value.toInt(), equals(0));
            expect(dut.lOutPayload[15].value.toInt(), equals(0xC0DE));
            break;
          }
        }
        expect(arrived, isTrue);
        expect(hops, equals(6), reason: '4x4 Mesh (0,0)->(3,3) must take exact Manhattan distance 6 hops');

        // 2. Parallel Bisection Bandwidth: 4 East-bound rows (x=0 -> x=3) +
        //    4 West-bound rows (x=3 -> x=0) = 8 simultaneous streams crossing x=1|2!
        await tick();
        for (var y = 0; y < 4; y++) {
          final left = y * 4 + 0;
          final right = y * 4 + 3;
          dut.lInValid[left].put(1);
          dut.lInDst[left].put(right);
          dut.lInPayload[left].put(0xE000 | y);

          dut.lInValid[right].put(1);
          dut.lInDst[right].put(left);
          dut.lInPayload[right].put(0xF000 | y);
        }
        await tick();
        for (var i = 0; i < 16; i++) {
          dut.lInValid[i].put(0);
        }

        // All 8 packets travel 3 hops in parallel and arrive on exact cycle 3!
        final arrivedAt = <int, int>{};
        for (var c = 2; c <= 6; c++) {
          await tick();
          for (var y = 0; y < 4; y++) {
            final left = y * 4 + 0;
            final right = y * 4 + 3;
            if (dut.lOutValid[right].value.toInt() == 1) {
              expect(dut.lOutPayload[right].value.toInt(), equals(0xE000 | y));
              arrivedAt[right] = c;
            }
            if (dut.lOutValid[left].value.toInt() == 1) {
              expect(dut.lOutPayload[left].value.toInt(), equals(0xF000 | y));
              arrivedAt[left] = c;
            }
          }
        }
        expect(arrivedAt.length, equals(8),
            reason: 'All 8 bidirectional bisection streams must arrive in parallel');
        for (final cyc in arrivedAt.values) {
          expect(cyc, equals(3), reason: 'Each 3-hop row traversal completes concurrently in 3 cycles');
        }
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('4x4 2D Torus: wrap-around (0,0)->(3,3) takes 2 hops, diameter (0,0)->(2,2) takes 4 hops',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic();
      final dut = _MeshFabric4x4(clk, reset, torus: true);
      await dut.build();

      Future<void> tick() async {
        await clk.nextPosedge;
        await Simulator.postTick.first;
      }

      reset.put(1);
      for (var i = 0; i < 16; i++) {
        dut.lInValid[i].put(0);
        dut.lInType[i].put(0);
        dut.lInDst[i].put(0);
        dut.lInPayload[i].put(0);
        dut.lOutReady[i].put(1);
      }

      unawaited(Simulator.run());
      try {
        await tick();
        reset.put(0);
        await tick();

        // (0,0) -> (3,3) wraps West then North = 2 hops!
        dut.lInValid[0].put(1);
        dut.lInDst[0].put(15);
        dut.lInPayload[0].put(0x7090);
        var hopsWrap = 0;
        for (var c = 1; c <= 8; c++) {
          await tick();
          dut.lInValid[0].put(0);
          if (dut.lOutValid[15].value.toInt() == 1) {
            hopsWrap = c;
            expect(dut.lOutPayload[15].value.toInt(), equals(0x7090));
            break;
          }
        }
        expect(hopsWrap, equals(2));

        // (0,0) -> (2,2) = 10: 2 East + 2 South = 4 hops (4x4 Torus diameter!)
        await tick();
        dut.lInValid[0].put(1);
        dut.lInDst[0].put((2 << 2) | 2);
        dut.lInPayload[0].put(0xD1A4);
        var hopsDiam = 0;
        for (var c = 1; c <= 8; c++) {
          await tick();
          dut.lInValid[0].put(0);
          if (dut.lOutValid[10].value.toInt() == 1) {
            hopsDiam = c;
            expect(dut.lOutPayload[10].value.toInt(), equals(0xD1A4));
            break;
          }
        }
        expect(hopsDiam, equals(4));
      } finally {
        await Simulator.endSimulation();
      }
    });
  });

  group('Mr4MeshCluster Hierarchical RTL Emission (Track F.2)', () {
    test('4x4 Mr4MeshCluster blackbox emits 16 mr4_mesh_tile instances cleanly',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final uartRxd = Logic(name: 'uart_rxd');

      final cluster = Mr4MeshCluster(
        clk: clk,
        rstN: rstN,
        uartRxd: uartRxd,
        meshCols: 4,
        meshRows: 4,
        torus: false,
        useTileBlackbox: true,
        name: 'mr4_mesh16_top',
      );
      await cluster.build();
      final sv = cluster.dumpSystemVerilog();

      expect(
        RegExp(r'\bmr4_mesh_tile\s+u_tile_\d+_\d+').allMatches(sv).length,
        equals(16),
      );
      expect(sv.contains('(* blackbox *)'), isTrue);
      expect(sv.contains('EHXPLLL'), isFalse);
      expect(sv.contains('ram_style'), isFalse);
    });

    test('Standalone Mr4MeshTile builds and emits clean ASIC SystemVerilog',
        () async {
      final tile = Mr4MeshTile(
        clk: Logic(name: 'clk'),
        rstN: Logic(name: 'rst_n'),
        tileId: Logic(name: 'tile_id', width: 4),
        uartRxd: Logic(name: 'uart_rxd'),
        nInValid: Logic(), nInType: Logic(), nInSrc: Logic(width: 4), nInDst: Logic(width: 4), nInPayload: Logic(width: 16), nOutReady: Logic(),
        sInValid: Logic(), sInType: Logic(), sInSrc: Logic(width: 4), sInDst: Logic(width: 4), sInPayload: Logic(width: 16), sOutReady: Logic(),
        eInValid: Logic(), eInType: Logic(), eInSrc: Logic(width: 4), eInDst: Logic(width: 4), eInPayload: Logic(width: 16), eOutReady: Logic(),
        wInValid: Logic(), wInType: Logic(), wInSrc: Logic(width: 4), wInDst: Logic(width: 4), wInPayload: Logic(width: 16), wOutReady: Logic(),
        meshCols: 4,
        meshRows: 4,
        config: const CpuConfig(
          memoryTarget: MemoryTarget.asicSram1p,
          sramPdk: SramPdk.fakeram7,
          memWords: 2048,
          memReadLatency: 2,
          clkFreqMhz: 2500,
        ),
      );
      await tile.build();
      final sv = tile.dumpSystemVerilog();
      expect(sv.contains('module mr4_mesh_tile'), isTrue);
      expect(sv.contains('fakeram7_2048x39'), isTrue);
      expect(sv.contains('EHXPLLL'), isFalse);
      expect(sv.contains(r'$readmemh'), isFalse);
    });
  });

  group('Pipelined 2-Stage 5-Port Mesh Router (Track I.4)', () {
    test(
        '4x4 2D Mesh (pipelineRouter=true): diagonal hop, 8-stream bisection & lossless backpressure',
        () async {
      await Simulator.reset();
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic(name: 'reset');
      final dut = _MeshFabric4x4(clk, reset, torus: false, pipelineRouter: true);
      await dut.build();

      reset.put(1);
      for (var i = 0; i < 16; i++) {
        dut.lInValid[i].put(0);
        dut.lInType[i].put(0);
        dut.lInDst[i].put(0);
        dut.lInPayload[i].put(0);
        dut.lOutReady[i].put(1);
      }

      unawaited(Simulator.run());
      try {
        Future<void> tick() async {
          await clk.nextPosedge;
          await Simulator.postTick.first;
        }

        await tick();
        await tick();
        reset.put(0);
        await tick();

        // 1. Corner-to-corner (0,0) -> (3,3): 6 inter-tile hops + local out_buf
        dut.lInValid[0].put(1);
        dut.lInDst[0].put(15);
        dut.lInPayload[0].put(0xBEEF);
        var arrived = false;
        for (var c = 1; c <= 20; c++) {
          await tick();
          dut.lInValid[0].put(0);
          if (dut.lOutValid[15].value.toInt() == 1) {
            expect(dut.lOutSrc[15].value.toInt(), equals(0));
            expect(dut.lOutPayload[15].value.toInt(), equals(0xBEEF));
            arrived = true;
            break;
          }
        }
        expect(arrived, isTrue, reason: 'Corner-to-corner packet must arrive');
        await tick(); // Consume 0xBEEF from tile 15 out_buf before bisection test

        // 2. 8-stream simultaneous bisection + intermittent backpressure:
        //    Each row y=0..3 sends 4 packets East (0,y)->(3,y) AND 4 packets West (3,y)->(0,y)
        //    = 32 total packets crossing the vertical bisection concurrently!
        final sentE = List.filled(4, 0);
        final sentW = List.filled(4, 0);
        final rxE = List.generate(4, (_) => <int>[]);
        final rxW = List.generate(4, (_) => <int>[]);

        for (var c = 0; c < 48; c++) {
          // Stall receivers every 4th cycle to stress elastic skid buffers
          final rdy = (c % 4 == 2) ? 0 : 1;
          for (var i = 0; i < 16; i++) {
            dut.lOutReady[i].put(rdy);
            dut.lInValid[i].put(0);
          }
          for (var y = 0; y < 4; y++) {
            final srcE = y * 4 + 0;
            final dstE = y * 4 + 3;
            if (sentE[y] < 4) {
              dut.lInValid[srcE].put(1);
              dut.lInDst[srcE].put(dstE);
              dut.lInPayload[srcE].put(0xE000 | (y << 4) | sentE[y]);
            }
            final srcW = y * 4 + 3;
            final dstW = y * 4 + 0;
            if (sentW[y] < 4) {
              dut.lInValid[srcW].put(1);
              dut.lInDst[srcW].put(dstW);
              dut.lInPayload[srcW].put(0x5000 | (y << 4) | sentW[y]);
            }
          }
          // Sample handshake right before clock edge
          final fireE = [
            for (var y = 0; y < 4; y++)
              sentE[y] < 4 && dut.lInReady[y * 4 + 0].value.toInt() == 1
          ];
          final fireW = [
            for (var y = 0; y < 4; y++)
              sentW[y] < 4 && dut.lInReady[y * 4 + 3].value.toInt() == 1
          ];
          final capE = [
            for (var y = 0; y < 4; y++)
              (rdy == 1 && dut.lOutValid[y * 4 + 3].value.toInt() == 1)
                  ? dut.lOutPayload[y * 4 + 3].value.toInt()
                  : -1
          ];
          final capW = [
            for (var y = 0; y < 4; y++)
              (rdy == 1 && dut.lOutValid[y * 4 + 0].value.toInt() == 1)
                  ? dut.lOutPayload[y * 4 + 0].value.toInt()
                  : -1
          ];
          await tick();
          for (var y = 0; y < 4; y++) {
            if (fireE[y]) sentE[y]++;
            if (fireW[y]) sentW[y]++;
            if (capE[y] >= 0) rxE[y].add(capE[y]);
            if (capW[y] >= 0) rxW[y].add(capW[y]);
          }
        }

        for (var y = 0; y < 4; y++) {
          expect(rxE[y], equals([for (var k = 0; k < 4; k++) 0xE000 | (y << 4) | k]));
          expect(rxW[y], equals([for (var k = 0; k < 4; k++) 0x5000 | (y << 4) | k]));
        }
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('4x4 2D Torus (pipelineRouter=true): wrap-around shortest path',
        () async {
      await Simulator.reset();
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic(name: 'reset');
      final dut = _MeshFabric4x4(clk, reset, torus: true, pipelineRouter: true);
      await dut.build();

      reset.put(1);
      for (var i = 0; i < 16; i++) {
        dut.lInValid[i].put(0);
        dut.lInType[i].put(0);
        dut.lInDst[i].put(0);
        dut.lInPayload[i].put(0);
        dut.lOutReady[i].put(1);
      }

      unawaited(Simulator.run());
      try {
        Future<void> tick() async {
          await clk.nextPosedge;
          await Simulator.postTick.first;
        }

        await tick();
        await tick();
        reset.put(0);
        await tick();

        // (0,0) -> (3,3) wraps West then North (2 hops!)
        dut.lInValid[0].put(1);
        dut.lInDst[0].put(15);
        dut.lInPayload[0].put(0x7091);
        var arrived = false;
        for (var c = 1; c <= 12; c++) {
          await tick();
          dut.lInValid[0].put(0);
          if (dut.lOutValid[15].value.toInt() == 1) {
            expect(dut.lOutPayload[15].value.toInt(), equals(0x7091));
            arrived = true;
            break;
          }
        }
        expect(arrived, isTrue);
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('Pipelined 7-stage Mr4MeshTile emits out_buf_* and zero FPGA primitives',
        () async {
      final tile = Mr4MeshTile(
        clk: Logic(name: 'clk'),
        rstN: Logic(name: 'rst_n'),
        tileId: Logic(name: 'tile_id', width: 4),
        uartRxd: Logic(name: 'uart_rxd'),
        nInValid: Logic(), nInType: Logic(), nInSrc: Logic(width: 4), nInDst: Logic(width: 4), nInPayload: Logic(width: 16), nOutReady: Logic(),
        sInValid: Logic(), sInType: Logic(), sInSrc: Logic(width: 4), sInDst: Logic(width: 4), sInPayload: Logic(width: 16), sOutReady: Logic(),
        eInValid: Logic(), eInType: Logic(), eInSrc: Logic(width: 4), eInDst: Logic(width: 4), eInPayload: Logic(width: 16), eOutReady: Logic(),
        wInValid: Logic(), wInType: Logic(), wInSrc: Logic(width: 4), wInDst: Logic(width: 4), wInPayload: Logic(width: 16), wOutReady: Logic(),
        meshCols: 4,
        meshRows: 4,
        pipelineRouter: true,
        config: const CpuConfig(
          memoryTarget: MemoryTarget.asicSram1p,
          sramPdk: SramPdk.fakeram7,
          pipelineDepth: 7,
          btbEntries: 16,
          memWords: 2048,
          memReadLatency: 2,
          clkFreqMhz: 2500,
        ),
      );
      await tile.build();
      final sv = tile.dumpSystemVerilog();
      expect(sv, contains('module mr4_mesh_tile'));
      expect(sv, contains('out_buf_n'));
      expect(sv, contains('out_buf_s'));
      expect(sv, contains('out_buf_e'));
      expect(sv, contains('out_buf_w'));
      expect(sv, contains('out_buf_l'));
      expect(sv, contains('fakeram7_2048x39'));
      expect(sv, isNot(contains('EHXPLLL')));
      expect(sv, isNot(contains(r'$readmemh')));
    });

    test('NocMultiCoreCacheWrapper 4x4 2D Mesh & 8x6 (48-core) Mesh NOC_INFO + XY delivery',
        () async {
      // 1. Verify 8x6 (48-core) 2D Mesh builds cleanly with contiguous IDs 0..47
      final clk48 = Logic(name: 'clk48');
      final rst48 = Logic(name: 'rst48');
      final w48 = NocMultiCoreCacheWrapper(
        clk: clk48,
        reset: rst48,
        mmioAddr: List.generate(48, (_) => Const(0, width: 16)),
        mmioWdata: List.generate(48, (_) => Const(0, width: 16)),
        mmioWe: List.generate(48, (_) => Const(0)),
        mmioRe: List.generate(48, (_) => Const(0)),
        netOutReady: List.generate(48, (_) => Const(1)),
        srvInjectValid: Const(0),
        srvInjectType: Const(0),
        srvInjectSrcCore: Const(0, width: 6),
        srvInjectDstCore: Const(0, width: 6),
        srvInjectPayload: Const(0, width: 16),
        numCores: 48,
        topology: NocTopology.mesh2d,
        meshCols: 8,
        meshRows: 6,
        pipelineRouter: true,
        name: 'mesh48_wrapper',
      );
      await w48.build();
      expect(w48.meshCols, equals(8));
      expect(w48.meshRows, equals(6));
      expect(w48.coreIdWidth, equals(6));

      // 2. Live 4x4 2D Mesh simulation: verify NOC_INFO == 0x4410 and (0,0)->(3,3) packet + MBOX
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic();
      final addrs = List.generate(16, (i) => Logic(name: 'a_$i', width: 16));
      final wdatas = List.generate(16, (i) => Logic(name: 'wd_$i', width: 16));
      final wes = List.generate(16, (i) => Logic(name: 'we_$i'));
      final res = List.generate(16, (i) => Logic(name: 're_$i'));
      final wrap = NocMultiCoreCacheWrapper(
        clk: clk,
        reset: reset,
        mmioAddr: addrs,
        mmioWdata: wdatas,
        mmioWe: wes,
        mmioRe: res,
        netOutReady: List.generate(16, (_) => Const(1)),
        srvInjectValid: Const(0),
        srvInjectType: Const(0),
        srvInjectSrcCore: Const(0, width: 4),
        srvInjectDstCore: Const(0, width: 4),
        srvInjectPayload: Const(0, width: 16),
        numCores: 16,
        topology: NocTopology.mesh2d,
        meshCols: 4,
        meshRows: 4,
        pipelineRouter: true,
        name: 'mesh16_wrapper',
      );
      await wrap.build();

      reset.put(1);
      for (var i = 0; i < 16; i++) {
        addrs[i].put(0);
        wdatas[i].put(0);
        wes[i].put(0);
        res[i].put(0);
      }

      Future<void> tick() async {
        await clk.nextPosedge;
        await Simulator.postTick.first;
      }

      unawaited(Simulator.run());
      try {
        await tick();
        reset.put(0);
        await tick();

        // Read NOC_INFO (0x002A) on core 0 -> expect {meshRows=4, meshCols=4, numCores=16} = 0x4410
        addrs[0].put(0x002A);
        res[0].put(1);
        await tick();
        expect(wrap.output('mmioRdataReg_0').value.toInt(), equals(0x4410));
        res[0].put(0);

        // Core 0 (0,0) sends data 0xCAFE and MBOX 0xBEEF to Core 15 (3,3)
        addrs[0].put(0x0021); wdatas[0].put(15); wes[0].put(1);
        await tick();
        addrs[0].put(0x0020); wdatas[0].put(0xCAFE);
        await tick();
        addrs[0].put(0x0025); wdatas[0].put(0xBEEF);
        await tick();
        wes[0].put(0);

        // Wait for arrival at Core 15 (6 hops + pipelined router stages <= 24 cycles)
        for (var c = 0; c < 24; c++) {
          await tick();
          if (wrap.output('mboxTrapReq_15').value.toInt() == 1) break;
        }
        expect(wrap.output('mboxTrapReq_15').value.toInt(), equals(1));

        // Pop data & MBOX on Core 15
        addrs[15].put(0x0022); res[15].put(1);
        await tick();
        expect(wrap.output('mmioRdataReg_15').value.toInt(), equals(0xCAFE));

        addrs[15].put(0x0026);
        await tick();
        expect(wrap.output('mmioRdataReg_15').value.toInt(), equals(0xBEEF));
        res[15].put(0);
      } finally {
        await Simulator.endSimulation();
      }
    });
  });
}
