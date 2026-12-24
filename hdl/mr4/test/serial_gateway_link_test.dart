import 'dart:async';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import 'package:microrisc4_rohd/mr4_node_gateway.dart';
import 'package:microrisc4_rohd/mr4_serial_gateway_link.dart';

void main() {
  group('Stage PS-3: Mr4SerialGatewayLink (6-wire CRC-8 Inter-Board Bridge)', () {
    setUp(() async {
      await Simulator.reset();
    });

    test('Transfers VC_DATA, VC_CTRL, and piggybacked credits with 0 CRC errors',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic(name: 'reset');

      final txV = Logic(name: 'tx_v');
      final txVc = Logic(name: 'tx_vc');
      final txT = Logic(name: 'tx_t');
      final txS = Logic(name: 'tx_s', width: 16);
      final txD = Logic(name: 'tx_d', width: 16);
      final txP = Logic(name: 'tx_p', width: 16);
      final txCR = Logic(name: 'tx_cr', width: 2);

      // Loopback TX -> RX wires
      final wireFrame = Logic(name: 'wire_frame');
      final wireData = Logic(name: 'wire_data');

      final link = Mr4SerialGatewayLink(
        clk: clk,
        reset: reset,
        idWidth: 16,
        bitDiv: 1,
        gwTxValid: txV,
        gwTxVc: txVc,
        gwTxType: txT,
        gwTxSrc: txS,
        gwTxDst: txD,
        gwTxPayload: txP,
        gwTxCreditReturn: txCR,
        serRxFrame: wireFrame,
        serRxData: wireData,
      );
      wireFrame <= link.serTxFrame;
      wireData <= link.serTxData;

      await link.build();

      reset.put(1);
      txV.put(0);
      txVc.put(0);
      txT.put(0);
      txS.put(0);
      txD.put(0);
      txP.put(0);
      txCR.put(0);

      final gotFlits = <({int vc, int type, int src, int dst, int pay})>[];
      var gotCred0 = 0;
      var gotCred1 = 0;

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        reset.put(0);

        // Launch VC_DATA flit
        txV.put(1);
        txVc.put(0);
        txT.put(0);
        txS.put(0x0012);
        txD.put(0x0345);
        txP.put(0xBEEF);
        await clk.nextPosedge;
        txV.put(0);

        // While shifting out, pulse credit return for BOTH VCs twice -> must NOT drop!
        txCR.put(0x3);
        await clk.nextPosedge;
        txCR.put(0x1);
        await clk.nextPosedge;
        txCR.put(0x0);

        for (var c = 0; c < 220; c++) {
          await clk.nextPosedge;
          if (link.gwRxValid.value.toBool()) {
            gotFlits.add((
              vc: link.gwRxVc.value.toInt(),
              type: link.gwRxType.value.toInt(),
              src: link.gwRxSrc.value.toInt(),
              dst: link.gwRxDst.value.toInt(),
              pay: link.gwRxPayload.value.toInt(),
            ));
          }
          final cr = link.gwRxCreditReturn.value.toInt();
          if ((cr & 0x1) != 0) gotCred0++;
          if ((cr & 0x2) != 0) gotCred1++;
          if (gotFlits.length == 1 && gotCred0 >= 2 && gotCred1 >= 1) break;
        }

        expect(gotFlits.length, equals(1));
        expect(gotFlits[0].vc, equals(0));
        expect(gotFlits[0].type, equals(0));
        expect(gotFlits[0].src, equals(0x0012));
        expect(gotFlits[0].dst, equals(0x0345));
        expect(gotFlits[0].pay, equals(0xBEEF));
        expect(gotCred0, equals(2));
        expect(gotCred1, equals(1));
        expect(link.crcErrCount.value.toInt(), equals(0));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('CRC-8 drops single-bit corrupted frame and increments crc_err_count',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic(name: 'reset');

      final txV = Logic(name: 'tx_v');
      final txVc = Logic(name: 'tx_vc');
      final txT = Logic(name: 'tx_t');
      final txS = Logic(name: 'tx_s', width: 16);
      final txD = Logic(name: 'tx_d', width: 16);
      final txP = Logic(name: 'tx_p', width: 16);
      final txCR = Logic(name: 'tx_cr', width: 2);
      final injectErr = Logic(name: 'inject_err');

      final wireFrame = Logic(name: 'wire_frame');
      final wireData = Logic(name: 'wire_data');

      final link = Mr4SerialGatewayLink(
        clk: clk,
        reset: reset,
        idWidth: 16,
        bitDiv: 1,
        gwTxValid: txV,
        gwTxVc: txVc,
        gwTxType: txT,
        gwTxSrc: txS,
        gwTxDst: txD,
        gwTxPayload: txP,
        gwTxCreditReturn: txCR,
        serRxFrame: wireFrame,
        serRxData: wireData,
      );
      wireFrame <= link.serTxFrame;
      wireData <= (link.serTxData ^ injectErr);

      await link.build();

      reset.put(1);
      txV.put(0);
      txVc.put(0);
      txT.put(0);
      txS.put(0);
      txD.put(0);
      txP.put(0);
      txCR.put(0);
      injectErr.put(0);

      var sawValid = false;

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        reset.put(0);

        txV.put(1);
        txVc.put(1);
        txT.put(1);
        txS.put(0x0001);
        txD.put(0x0202);
        txP.put(0xC014);
        await clk.nextPosedge;
        txV.put(0);

        for (var c = 0; c < 72; c++) {
          // Flip 1 bit mid-frame!
          injectErr.put(c == 20 ? 1 : 0);
          await clk.nextPosedge;
          if (link.gwRxValid.value.toBool()) sawValid = true;
        }
        injectErr.put(0);

        expect(sawValid, isFalse, reason: 'Corrupted frame must be dropped');
        expect(link.crcErrCount.value.toInt(), equals(1));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('End-to-end 2-Board Mr4NodeGateway <-> Mr4SerialGatewayLink full duplex',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final reset = Logic(name: 'reset');

      // Board A inputs/outputs (1 edge lane each for compact test)
      final aInV = Logic(name: 'a_iv');
      final aInT = Logic(name: 'a_it');
      final aInS = Logic(name: 'a_is', width: 16);
      final aInD = Logic(name: 'a_id', width: 16);
      final aInP = Logic(name: 'a_ip', width: 16);
      final aOutR = Logic(name: 'a_or');

      // Board B inputs/outputs
      final bInV = Logic(name: 'b_iv');
      final bInT = Logic(name: 'b_it');
      final bInS = Logic(name: 'b_is', width: 16);
      final bInD = Logic(name: 'b_id', width: 16);
      final bInP = Logic(name: 'b_ip', width: 16);
      final bOutR = Logic(name: 'b_or');

      // Placeholders for inter-board serial RX wires
      final aSerRxF = Logic(name: 'a_srxf');
      final aSerRxD = Logic(name: 'a_srxd');
      final bSerRxF = Logic(name: 'b_srxf');
      final bSerRxD = Logic(name: 'b_srxd');

      // Placeholders for gateway RX from serial link
      final aGwRxV = Logic(name: 'a_grxv');
      final aGwRxVc = Logic(name: 'a_grxvc');
      final aGwRxT = Logic(name: 'a_grxt');
      final aGwRxS = Logic(name: 'a_grxs', width: 16);
      final aGwRxD = Logic(name: 'a_grxd', width: 16);
      final aGwRxP = Logic(name: 'a_grxp', width: 16);
      final aGwRxCR = Logic(name: 'a_grxcr', width: 2);

      final bGwRxV = Logic(name: 'b_grxv');
      final bGwRxVc = Logic(name: 'b_grxvc');
      final bGwRxT = Logic(name: 'b_grxt');
      final bGwRxS = Logic(name: 'b_grxs', width: 16);
      final bGwRxD = Logic(name: 'b_grxd', width: 16);
      final bGwRxP = Logic(name: 'b_grxp', width: 16);
      final bGwRxCR = Logic(name: 'b_grxcr', width: 2);

      final gwA = Mr4NodeGateway(
        clk: clk,
        reset: reset,
        laneCount: 1,
        idWidth: 16,
        vcDepth: 4,
        maxCredits: 4,
        edgeInValid: [aInV],
        edgeInType: [aInT],
        edgeInSrc: [aInS],
        edgeInDst: [aInD],
        edgeInPayload: [aInP],
        edgeOutReady: [aOutR],
        rxValid: aGwRxV,
        rxVc: aGwRxVc,
        rxType: aGwRxT,
        rxSrc: aGwRxS,
        rxDst: aGwRxD,
        rxPayload: aGwRxP,
        rxCreditReturn: aGwRxCR,
        name: 'gw_a',
      );
      final gwB = Mr4NodeGateway(
        clk: clk,
        reset: reset,
        laneCount: 1,
        idWidth: 16,
        vcDepth: 4,
        maxCredits: 4,
        edgeInValid: [bInV],
        edgeInType: [bInT],
        edgeInSrc: [bInS],
        edgeInDst: [bInD],
        edgeInPayload: [bInP],
        edgeOutReady: [bOutR],
        rxValid: bGwRxV,
        rxVc: bGwRxVc,
        rxType: bGwRxT,
        rxSrc: bGwRxS,
        rxDst: bGwRxD,
        rxPayload: bGwRxP,
        rxCreditReturn: bGwRxCR,
        name: 'gw_b',
      );

      final serA = Mr4SerialGatewayLink(
        clk: clk,
        reset: reset,
        idWidth: 16,
        bitDiv: 1,
        gwTxValid: gwA.txValid,
        gwTxVc: gwA.txVc,
        gwTxType: gwA.txType,
        gwTxSrc: gwA.txSrc,
        gwTxDst: gwA.txDst,
        gwTxPayload: gwA.txPayload,
        gwTxCreditReturn: gwA.txCreditReturn,
        serRxFrame: aSerRxF,
        serRxData: aSerRxD,
        name: 'ser_a',
      );
      final serB = Mr4SerialGatewayLink(
        clk: clk,
        reset: reset,
        idWidth: 16,
        bitDiv: 1,
        gwTxValid: gwB.txValid,
        gwTxVc: gwB.txVc,
        gwTxType: gwB.txType,
        gwTxSrc: gwB.txSrc,
        gwTxDst: gwB.txDst,
        gwTxPayload: gwB.txPayload,
        gwTxCreditReturn: gwB.txCreditReturn,
        serRxFrame: bSerRxF,
        serRxData: bSerRxD,
        name: 'ser_b',
      );

      // Cross-connect serial wires (Board A TX <-> Board B RX)
      bSerRxF <= serA.serTxFrame;
      bSerRxD <= serA.serTxData;
      aSerRxF <= serB.serTxFrame;
      aSerRxD <= serB.serTxData;

      // Connect serial RX outputs back to local gateways
      aGwRxV <= serA.gwRxValid;
      aGwRxVc <= serA.gwRxVc;
      aGwRxT <= serA.gwRxType;
      aGwRxS <= serA.gwRxSrc;
      aGwRxD <= serA.gwRxDst;
      aGwRxP <= serA.gwRxPayload;
      aGwRxCR <= serA.gwRxCreditReturn;

      bGwRxV <= serB.gwRxValid;
      bGwRxVc <= serB.gwRxVc;
      bGwRxT <= serB.gwRxType;
      bGwRxS <= serB.gwRxSrc;
      bGwRxD <= serB.gwRxDst;
      bGwRxP <= serB.gwRxPayload;
      bGwRxCR <= serB.gwRxCreditReturn;

      await gwA.build();
      await gwB.build();
      await serA.build();
      await serB.build();

      reset.put(1);
      aInV.put(0);
      aInT.put(0);
      aInS.put(0);
      aInD.put(0);
      aInP.put(0);
      aOutR.put(1);
      bInV.put(0);
      bInT.put(0);
      bInS.put(0);
      bInD.put(0);
      bInP.put(0);
      bOutR.put(1);

      var bGot = -1;
      var aGot = -1;
      var aGotType = -1;

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        reset.put(0);

        // Simultaneously: A sends VC_DATA 0x1234 -> B, B sends Trap 14 VC_CTRL 0xC014 -> A
        aInV.put(1);
        aInT.put(0);
        aInS.put(0x0000);
        aInD.put(0x0103);
        aInP.put(0x1234);

        bInV.put(1);
        bInT.put(1);
        bInS.put(0x0103);
        bInD.put(0x0000);
        bInP.put(0xC014);

        await clk.nextPosedge;
        aInV.put(0);
        bInV.put(0);

        for (var c = 0; c < 120; c++) {
          await clk.nextPosedge;
          if (gwB.edgeOutValid(0).value.toBool()) {
            bGot = gwB.edgeOutPayload(0).value.toInt();
          }
          if (gwA.edgeOutValid(0).value.toBool()) {
            aGot = gwA.edgeOutPayload(0).value.toInt();
            aGotType = gwA.edgeOutType(0).value.toInt();
          }
          if (bGot >= 0 && aGot >= 0) break;
        }

        expect(bGot, equals(0x1234));
        expect(aGot, equals(0xC014));
        expect(aGotType, equals(1));
        expect(serA.crcErrCount.value.toInt(), equals(0));
        expect(serB.crcErrCount.value.toInt(), equals(0));
      } finally {
        await Simulator.endSimulation();
      }
    });
  });
}
