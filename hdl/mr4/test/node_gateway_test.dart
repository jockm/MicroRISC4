import 'dart:async';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import 'package:microrisc4_rohd/mr4_node_gateway.dart';

void main() {
  group('Stage PS-2: Mr4NodeGateway & 16-bit Hierarchical Cluster Addressing', () {
    setUp(() async {
      await Simulator.reset();
    });

    test('VC_CTRL strictly bypasses exhausted VC_DATA credits', () async {
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic(name: 'reset');

      final edgeInV = List.generate(2, (i) => Logic(name: 'ev_$i'));
      final edgeInT = List.generate(2, (i) => Logic(name: 'et_$i'));
      final edgeInS = List.generate(2, (i) => Logic(name: 'es_$i', width: 16));
      final edgeInD = List.generate(2, (i) => Logic(name: 'ed_$i', width: 16));
      final edgeInP = List.generate(2, (i) => Logic(name: 'ep_$i', width: 16));
      final edgeOutR = List.generate(2, (i) => Logic(name: 'eor_$i'));

      final rxV = Logic(name: 'rx_v');
      final rxVc = Logic(name: 'rx_vc');
      final rxT = Logic(name: 'rx_t');
      final rxS = Logic(name: 'rx_s', width: 16);
      final rxD = Logic(name: 'rx_d', width: 16);
      final rxP = Logic(name: 'rx_p', width: 16);
      final rxCR = Logic(name: 'rx_cr', width: 2);

      final gw = Mr4NodeGateway(
        clk: clk,
        reset: reset,
        laneCount: 2,
        idWidth: 16,
        tileXWidth: 4,
        tileYWidth: 4,
        vcDepth: 4,
        maxCredits: 2,
        dispatchOnX: true,
        edgeInValid: edgeInV,
        edgeInType: edgeInT,
        edgeInSrc: edgeInS,
        edgeInDst: edgeInD,
        edgeInPayload: edgeInP,
        edgeOutReady: edgeOutR,
        rxValid: rxV,
        rxVc: rxVc,
        rxType: rxT,
        rxSrc: rxS,
        rxDst: rxD,
        rxPayload: rxP,
        rxCreditReturn: rxCR,
      );
      await gw.build();

      // Zero inputs & reset
      reset.put(1);
      for (var i = 0; i < 2; i++) {
        edgeInV[i].put(0);
        edgeInT[i].put(0);
        edgeInS[i].put(0);
        edgeInD[i].put(0);
        edgeInP[i].put(0);
        edgeOutR[i].put(1);
      }
      rxV.put(0);
      rxVc.put(0);
      rxT.put(0);
      rxS.put(0);
      rxD.put(0);
      rxP.put(0);
      rxCR.put(0);

      final seen = <({int vc, int type, int payload})>[];

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        await clk.nextPosedge;
        reset.put(0);

        // Saturate lane 0 with VC_DATA (type=0) while NO credits return
        edgeInV[0].put(1);
        edgeInT[0].put(0);
        edgeInS[0].put(0x0001);
        edgeInD[0].put(0x0102);
        edgeInP[0].put(0xD000);

        for (var c = 0; c < 4; c++) {
          await clk.nextPosedge;
          if (gw.txValid.value.toBool()) {
            seen.add((
              vc: gw.txVc.value.toInt(),
              type: gw.txType.value.toInt(),
              payload: gw.txPayload.value.toInt(),
            ));
          }
          edgeInP[0].put(0xD001 + c);
        }

        // Exactly maxCredits (2) VC_DATA flits may leave!
        expect(seen.where((f) => f.vc == 0).length, equals(2));

        // Now assert a VC_CTRL (Trap 14 doorbell, type=1) on lane 1
        edgeInV[1].put(1);
        edgeInT[1].put(1);
        edgeInS[1].put(0x0010);
        edgeInD[1].put(0x0110);
        edgeInP[1].put(0xC014);

        var ctrlPassed = false;
        for (var c = 0; c < 3; c++) {
          await clk.nextPosedge;
          if (gw.txValid.value.toBool() &&
              gw.txVc.value.toInt() == 1 &&
              gw.txPayload.value.toInt() == 0xC014) {
            ctrlPassed = true;
          }
          edgeInV[1].put(0);
        }
        expect(ctrlPassed, isTrue,
            reason: 'VC_CTRL must bypass exhausted VC_DATA credits');

        // Return 1 VC_DATA credit and verify exactly 1 more data flit transmits
        edgeInV[0].put(1);
        edgeInT[0].put(0);
        edgeInP[0].put(0xD0FF);
        rxCR.put(0x1); // bit 0 = VC_DATA credit return
        await clk.nextPosedge;
        rxCR.put(0x0);

        var resumed = false;
        for (var c = 0; c < 3; c++) {
          await clk.nextPosedge;
          if (gw.txValid.value.toBool() && gw.txVc.value.toInt() == 0) {
            resumed = true;
          }
        }
        expect(resumed, isTrue,
            reason: 'Returning a VC_DATA credit must unblock data TX');
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('RX dispatches by dst_tile_x (N/S) and emits 1-cycle credit returns', () async {
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic(name: 'reset');

      final edgeInV = List.generate(4, (i) => Logic(name: 'ev_$i'));
      final edgeInT = List.generate(4, (i) => Logic(name: 'et_$i'));
      final edgeInS = List.generate(4, (i) => Logic(name: 'es_$i', width: 16));
      final edgeInD = List.generate(4, (i) => Logic(name: 'ed_$i', width: 16));
      final edgeInP = List.generate(4, (i) => Logic(name: 'ep_$i', width: 16));
      final edgeOutR = List.generate(4, (i) => Logic(name: 'eor_$i'));

      final rxV = Logic(name: 'rx_v');
      final rxVc = Logic(name: 'rx_vc');
      final rxT = Logic(name: 'rx_t');
      final rxS = Logic(name: 'rx_s', width: 16);
      final rxD = Logic(name: 'rx_d', width: 16);
      final rxP = Logic(name: 'rx_p', width: 16);
      final rxCR = Logic(name: 'rx_cr', width: 2);
      final bwInV = Logic(name: 'bw_iv');
      final bwInD = Logic(name: 'bw_id', width: 16);

      final gw = Mr4NodeGateway(
        clk: clk,
        reset: reset,
        laneCount: 4,
        idWidth: 16,
        tileXWidth: 4,
        tileYWidth: 4,
        vcDepth: 4,
        maxCredits: 4,
        dispatchOnX: true,
        edgeInValid: edgeInV,
        edgeInType: edgeInT,
        edgeInSrc: edgeInS,
        edgeInDst: edgeInD,
        edgeInPayload: edgeInP,
        edgeOutReady: edgeOutR,
        rxValid: rxV,
        rxVc: rxVc,
        rxType: rxT,
        rxSrc: rxS,
        rxDst: rxD,
        rxPayload: rxP,
        rxCreditReturn: rxCR,
        bwInValid: bwInV,
        bwInData: bwInD,
      );
      await gw.build();

      reset.put(1);
      for (var i = 0; i < 4; i++) {
        edgeInV[i].put(0);
        edgeInT[i].put(0);
        edgeInS[i].put(0);
        edgeInD[i].put(0);
        edgeInP[i].put(0);
        edgeOutR[i].put(1);
      }
      rxV.put(0);
      rxVc.put(0);
      rxT.put(0);
      rxS.put(0);
      rxD.put(0);
      rxP.put(0);
      rxCR.put(0);
      bwInV.put(0);
      bwInD.put(0);

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        reset.put(0);

        // Push a flit targeting tile_x = 3 (dst = 0x0123), plus boot wave word
        rxV.put(1);
        rxVc.put(0);
        rxT.put(0);
        rxS.put(0x0001);
        rxD.put(0x0123); // tile_x = 3 -> must exit on lane 3
        rxP.put(0xBEEF);
        bwInV.put(1);
        bwInD.put(0xB007);
        await clk.nextPosedge;

        rxV.put(0);
        bwInV.put(0);

        // Boot wave must emerge after 1 cycle
        expect(gw.bwOutValid.value.toBool(), isTrue);
        expect(gw.bwOutData.value.toInt(), equals(0xB007));

        // RX flit must emerge on lane 3 only
        expect(gw.edgeOutValid(0).value.toBool(), isFalse);
        expect(gw.edgeOutValid(1).value.toBool(), isFalse);
        expect(gw.edgeOutValid(2).value.toBool(), isFalse);
        expect(gw.edgeOutValid(3).value.toBool(), isTrue);
        expect(gw.edgeOutPayload(3).value.toInt(), equals(0xBEEF));

        // Next posedge: VC0 credit return pulse must assert
        await clk.nextPosedge;
        expect(gw.txCreditReturn.value.toInt(), equals(0x1));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('4-Node (2x2 x 4x4 = 64 routers) Cluster routes all cross-node XY & Trap 14 cleanly',
        () async {
      const tileCols = 4;
      const tileRows = 4;
      const clusterCols = 2;
      const clusterRows = 2;
      const tilesPerNode = tileCols * tileRows;
      const nodeCount = clusterCols * clusterRows;

      // Full address width: {node_y[0], node_x[0], tile_y[1:0], tile_x[1:0]} = 6 bits
      // (Exact same hierarchical logic as 16-bit {node_y[3:0], node_x[3:0], tile_y[3:0], tile_x[3:0]})
      int makeAddr(int nx, int ny, int tx, int ty) =>
          (ny << 5) | (nx << 4) | (ty << 2) | tx;
      int nodeIdx(int nx, int ny) => ny * clusterCols + nx;
      int tileIdx(int tx, int ty) => ty * tileCols + tx;

      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic(name: 'reset');

      // Per-node local ports
      final lInV = List.generate(
          nodeCount, (n) => List.generate(tilesPerNode, (t) => Logic(name: 'n${n}_t${t}_lv')));
      final lInT = List.generate(
          nodeCount, (n) => List.generate(tilesPerNode, (t) => Logic(name: 'n${n}_t${t}_lt')));
      final lInD = List.generate(
          nodeCount,
          (n) => List.generate(
              tilesPerNode, (t) => Logic(name: 'n${n}_t${t}_ld', width: 6)));
      final lInP = List.generate(
          nodeCount,
          (n) => List.generate(
              tilesPerNode, (t) => Logic(name: 'n${n}_t${t}_lp', width: 16)));
      final lOutR = List.generate(
          nodeCount, (n) => List.generate(tilesPerNode, (t) => Logic(name: 'n${n}_t${t}_lr')));

      // Inter-node off-chip credit-link placeholders
      final nRxV = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxv'));
      final nRxVc = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxvc'));
      final nRxT = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxt'));
      final nRxS = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxs', width: 6));
      final nRxD = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxd', width: 6));
      final nRxP = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxp', width: 16));
      final nRxCR = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxcr', width: 2));

      final sRxV = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxv'));
      final sRxVc = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxvc'));
      final sRxT = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxt'));
      final sRxS = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxs', width: 6));
      final sRxD = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxd', width: 6));
      final sRxP = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxp', width: 16));
      final sRxCR = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxcr', width: 2));

      final eRxV = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxv'));
      final eRxVc = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxvc'));
      final eRxT = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxt'));
      final eRxS = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxs', width: 6));
      final eRxD = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxd', width: 6));
      final eRxP = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxp', width: 16));
      final eRxCR = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxcr', width: 2));

      final wRxV = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxv'));
      final wRxVc = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxvc'));
      final wRxT = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxt'));
      final wRxS = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxs', width: 6));
      final wRxD = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxd', width: 6));
      final wRxP = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxp', width: 16));
      final wRxCR = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxcr', width: 2));

      final nodes = <Mr4ClusterNodeFabric>[];
      for (var ny = 0; ny < clusterRows; ny++) {
        for (var nx = 0; nx < clusterCols; nx++) {
          final n = nodeIdx(nx, ny);
          final nid = (ny << 1) | nx;
          nodes.add(Mr4ClusterNodeFabric(
            clk: clk,
            reset: reset,
            nodeId: Const(nid, width: 2),
            tileCols: tileCols,
            tileRows: tileRows,
            clusterCols: clusterCols,
            clusterRows: clusterRows,
            vcDepth: 4,
            maxCredits: 4,
            nRxValid: nRxV[n],
            nRxVc: nRxVc[n],
            nRxType: nRxT[n],
            nRxSrc: nRxS[n],
            nRxDst: nRxD[n],
            nRxPayload: nRxP[n],
            nRxCreditReturn: nRxCR[n],
            sRxValid: sRxV[n],
            sRxVc: sRxVc[n],
            sRxType: sRxT[n],
            sRxSrc: sRxS[n],
            sRxDst: sRxD[n],
            sRxPayload: sRxP[n],
            sRxCreditReturn: sRxCR[n],
            eRxValid: eRxV[n],
            eRxVc: eRxVc[n],
            eRxType: eRxT[n],
            eRxSrc: eRxS[n],
            eRxDst: eRxD[n],
            eRxPayload: eRxP[n],
            eRxCreditReturn: eRxCR[n],
            wRxValid: wRxV[n],
            wRxVc: wRxVc[n],
            wRxType: wRxT[n],
            wRxSrc: wRxS[n],
            wRxDst: wRxD[n],
            wRxPayload: wRxP[n],
            wRxCreditReturn: wRxCR[n],
            lInValid: lInV[n],
            lInType: lInT[n],
            lInDst: lInD[n],
            lInPayload: lInP[n],
            lOutReady: lOutR[n],
            name: 'node_${nx}_$ny',
          ));
        }
      }

      // Wire 2x2 inter-node credit links (East<->West and South<->North)
      for (var ny = 0; ny < clusterRows; ny++) {
        for (var nx = 0; nx < clusterCols; nx++) {
          final n = nodeIdx(nx, ny);
          if (ny == 0) {
            nRxV[n] <= Const(0);
            nRxVc[n] <= Const(0);
            nRxT[n] <= Const(0);
            nRxS[n] <= Const(0, width: 6);
            nRxD[n] <= Const(0, width: 6);
            nRxP[n] <= Const(0, width: 16);
            nRxCR[n] <= Const(0, width: 2);
          } else {
            final north = nodeIdx(nx, ny - 1);
            nRxV[n] <= nodes[north].txValid('s');
            nRxVc[n] <= nodes[north].txVc('s');
            nRxT[n] <= nodes[north].txType('s');
            nRxS[n] <= nodes[north].txSrc('s');
            nRxD[n] <= nodes[north].txDst('s');
            nRxP[n] <= nodes[north].txPayload('s');
            nRxCR[n] <= nodes[north].txCreditReturn('s');
          }
          if (ny == clusterRows - 1) {
            sRxV[n] <= Const(0);
            sRxVc[n] <= Const(0);
            sRxT[n] <= Const(0);
            sRxS[n] <= Const(0, width: 6);
            sRxD[n] <= Const(0, width: 6);
            sRxP[n] <= Const(0, width: 16);
            sRxCR[n] <= Const(0, width: 2);
          } else {
            final south = nodeIdx(nx, ny + 1);
            sRxV[n] <= nodes[south].txValid('n');
            sRxVc[n] <= nodes[south].txVc('n');
            sRxT[n] <= nodes[south].txType('n');
            sRxS[n] <= nodes[south].txSrc('n');
            sRxD[n] <= nodes[south].txDst('n');
            sRxP[n] <= nodes[south].txPayload('n');
            sRxCR[n] <= nodes[south].txCreditReturn('n');
          }
          if (nx == clusterCols - 1) {
            eRxV[n] <= Const(0);
            eRxVc[n] <= Const(0);
            eRxT[n] <= Const(0);
            eRxS[n] <= Const(0, width: 6);
            eRxD[n] <= Const(0, width: 6);
            eRxP[n] <= Const(0, width: 16);
            eRxCR[n] <= Const(0, width: 2);
          } else {
            final east = nodeIdx(nx + 1, ny);
            eRxV[n] <= nodes[east].txValid('w');
            eRxVc[n] <= nodes[east].txVc('w');
            eRxT[n] <= nodes[east].txType('w');
            eRxS[n] <= nodes[east].txSrc('w');
            eRxD[n] <= nodes[east].txDst('w');
            eRxP[n] <= nodes[east].txPayload('w');
            eRxCR[n] <= nodes[east].txCreditReturn('w');
          }
          if (nx == 0) {
            wRxV[n] <= Const(0);
            wRxVc[n] <= Const(0);
            wRxT[n] <= Const(0);
            wRxS[n] <= Const(0, width: 6);
            wRxD[n] <= Const(0, width: 6);
            wRxP[n] <= Const(0, width: 16);
            wRxCR[n] <= Const(0, width: 2);
          } else {
            final west = nodeIdx(nx - 1, ny);
            wRxV[n] <= nodes[west].txValid('e');
            wRxVc[n] <= nodes[west].txVc('e');
            wRxT[n] <= nodes[west].txType('e');
            wRxS[n] <= nodes[west].txSrc('e');
            wRxD[n] <= nodes[west].txDst('e');
            wRxP[n] <= nodes[west].txPayload('e');
            wRxCR[n] <= nodes[west].txCreditReturn('e');
          }
        }
      }

      // Build all 4 interconnected nodes
      for (final node in nodes) {
        await node.build();
      }

      // Init all local inputs
      reset.put(1);
      for (var n = 0; n < nodeCount; n++) {
        for (var t = 0; t < tilesPerNode; t++) {
          lInV[n][t].put(0);
          lInT[n][t].put(0);
          lInD[n][t].put(0);
          lInP[n][t].put(0);
          lOutR[n][t].put(1);
        }
      }

      final packets = <({
        int sNx, int sNy, int sTx, int sTy,
        int dNx, int dNy, int dTx, int dTy,
        int type, int payload,
      })>[
        // Diagonal NW -> SE (VC_DATA)
        (sNx: 0, sNy: 0, sTx: 0, sTy: 0, dNx: 1, dNy: 1, dTx: 3, dTy: 3, type: 0, payload: 0x1111),
        // Reverse diagonal SE -> NW (Trap 14 VC_CTRL doorbell!)
        (sNx: 1, sNy: 1, sTx: 3, sTy: 3, dNx: 0, dNy: 0, dTx: 0, dTy: 0, type: 1, payload: 0xE014),
        // Same-X diff-Y (exercises N/S gateway dispatchOnX!)
        (sNx: 0, sNy: 0, sTx: 3, sTy: 1, dNx: 0, dNy: 1, dTx: 1, dTy: 2, type: 0, payload: 0x2222),
        // Same-Y diff-X (exercises E/W gateway dispatchOnY!)
        (sNx: 0, sNy: 0, sTx: 1, sTy: 3, dNx: 1, dNy: 0, dTx: 2, dTy: 0, type: 0, payload: 0x3333),
        // Local intra-node inside remote node (1,1)
        (sNx: 1, sNy: 1, sTx: 1, sTy: 0, dNx: 1, dNy: 1, dTx: 2, dTy: 3, type: 0, payload: 0x4444),
        // Diagonal SW -> NE (Trap 14 VC_CTRL)
        (sNx: 0, sNy: 1, sTx: 0, sTy: 3, dNx: 1, dNy: 0, dTx: 3, dTy: 0, type: 1, payload: 0x5555),
      ];

      final received = <int, ({int src, int dst, int type, int payload})>{};

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        await clk.nextPosedge;
        reset.put(0);

        // Inject all packets simultaneously on cycle 0!
        for (final p in packets) {
          final sn = nodeIdx(p.sNx, p.sNy);
          final st = tileIdx(p.sTx, p.sTy);
          lInV[sn][st].put(1);
          lInT[sn][st].put(p.type);
          lInD[sn][st].put(makeAddr(p.dNx, p.dNy, p.dTx, p.dTy));
          lInP[sn][st].put(p.payload);
        }

        // Wait until all local ports accept (1 cycle for unpipelined unique sources)
        await clk.nextPosedge;
        for (final p in packets) {
          final sn = nodeIdx(p.sNx, p.sNy);
          final st = tileIdx(p.sTx, p.sTy);
          lInV[sn][st].put(0);
        }

        for (var cyc = 0; cyc < 50; cyc++) {
          for (var n = 0; n < nodeCount; n++) {
            for (var t = 0; t < tilesPerNode; t++) {
              if (nodes[n].lOutValid(t).value.isValid &&
                  nodes[n].lOutValid(t).value.toBool()) {
                final pl = nodes[n].lOutPayload(t).value.toInt();
                received[pl] = (
                  src: nodes[n].lOutSrc(t).value.toInt(),
                  dst: nodes[n].lOutDst(t).value.toInt(),
                  type: nodes[n].lOutType(t).value.toInt(),
                  payload: pl,
                );
              }
            }
          }
          if (received.length == packets.length) break;
          await clk.nextPosedge;
        }

        for (final p in packets) {
          expect(received.containsKey(p.payload), isTrue,
              reason:
                  'Packet 0x${p.payload.toRadixString(16)} did not arrive at (${p.dNx},${p.dNy}):(${p.dTx},${p.dTy})');
          final got = received[p.payload]!;
          expect(got.src, equals(makeAddr(p.sNx, p.sNy, p.sTx, p.sTy)));
          expect(got.dst, equals(makeAddr(p.dNx, p.dNy, p.dTx, p.dTy)));
          expect(got.type, equals(p.type));
        }
      } finally {
        await Simulator.endSimulation();
      }
    });
  });
}
