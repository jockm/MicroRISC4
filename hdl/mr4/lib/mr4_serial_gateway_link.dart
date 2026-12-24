// ==============================================================================
// FILE: hdl/mr4/lib/mr4_serial_gateway_link.dart
// Stage PS-3: Low-Pin-Count Synchronous Serial Link Bridge for Multi-FPGA
// MR4 Clusters (ULX3S-85F / Colorlight 5A-75B over PMOD/J19 Headers).
//
// Converts one parallel `Mr4NodeGateway` off-chip credit-based 2-VC interface
// into a 6-wire full-duplex inter-board serial link (3 TX + 3 RX + common GND):
//   - TX: `ser_tx_frame`, `ser_tx_data`, `ser_tx_clk`
//   - RX: `ser_rx_frame`, `ser_rx_data`, `ser_rx_clk`
//
// Fixed 64-bit Frame Format (MSB-first):
//   [63:61] sync_hdr  = 3'b101
//   [60]    flit_v    (1 = valid flit, 0 = credit-only frame)
//   [59]    vc        (0 = VC_DATA, 1 = VC_CTRL / Trap 14)
//   [58]    type      (0 = Data FIFO, 1 = MBOX Doorbell)
//   [57:56] cred_ret  ([1] = VC_CTRL credit return, [0] = VC_DATA credit return)
//   [55:40] src[15:0] (zero-extended if idWidth < 16)
//   [39:24] dst[15:0] (zero-extended if idWidth < 16)
//   [23:8]  pay[15:0]
//   [7:0]   crc8[7:0] (CRC-8/ATM poly 0x07 over bits [63:8])
//
// Features:
//   - Pending per-VC credit accumulators guarantee ZERO lost credit returns
//     while a 64-bit frame is shifting out.
//   - CRC-8 verification on RX drops corrupted frames and increments an 8-bit
//     sticky diagnostic counter (`crc_err_count`).
//   - Configurable `bitDiv` clock divider for clean jumper-wire SI on 3.3V headers.
// ==============================================================================

import 'package:rohd/rohd.dart';

/// Serializes/deserializes one `Mr4NodeGateway` edge link over 3 TX + 3 RX wires.
class Mr4SerialGatewayLink extends Module {
  static const int frameBits = 64;
  static const int payloadBits = 56; // bits [63:8]
  static const int syncHeader = 0x5; // 3'b101
  static const int crcPoly = 0x07;

  final int idWidth;
  final int bitDiv;

  Mr4SerialGatewayLink({
    required Logic clk,
    required Logic reset,
    // Local Mr4NodeGateway TX side (to be serialized out)
    required Logic gwTxValid,
    required Logic gwTxVc,
    required Logic gwTxType,
    required Logic gwTxSrc,
    required Logic gwTxDst,
    required Logic gwTxPayload,
    required Logic gwTxCreditReturn,
    // Inter-board serial RX wires (from remote board)
    required Logic serRxFrame,
    required Logic serRxData,
    this.idWidth = 16,
    this.bitDiv = 1,
    super.name = 'mr4_serial_gateway_link',
  }) {
    assert(idWidth >= 1 && idWidth <= 16);
    assert(bitDiv >= 1);

    const dw = 16;
    clk = addInput('clk', clk);
    reset = addInput('reset', reset);

    gwTxValid = addInput('gw_tx_valid', gwTxValid);
    gwTxVc = addInput('gw_tx_vc', gwTxVc);
    gwTxType = addInput('gw_tx_type', gwTxType);
    gwTxSrc = addInput('gw_tx_src', gwTxSrc, width: idWidth);
    gwTxDst = addInput('gw_tx_dst', gwTxDst, width: idWidth);
    gwTxPayload = addInput('gw_tx_payload', gwTxPayload, width: dw);
    gwTxCreditReturn = addInput('gw_tx_credit_return', gwTxCreditReturn, width: 2);

    serRxFrame = addInput('ser_rx_frame', serRxFrame);
    serRxData = addInput('ser_rx_data', serRxData);

    final serTxFrameOut = addOutput('ser_tx_frame');
    final serTxDataOut = addOutput('ser_tx_data');
    final serTxClkOut = addOutput('ser_tx_clk');

    final gwRxValidOut = addOutput('gw_rx_valid');
    final gwRxVcOut = addOutput('gw_rx_vc');
    final gwRxTypeOut = addOutput('gw_rx_type');
    final gwRxSrcOut = addOutput('gw_rx_src', width: idWidth);
    final gwRxDstOut = addOutput('gw_rx_dst', width: idWidth);
    final gwRxPayloadOut = addOutput('gw_rx_payload', width: dw);
    final gwRxCredRetOut = addOutput('gw_rx_credit_return', width: 2);
    final crcErrCountOut = addOutput('crc_err_count', width: 8);
    final txBusyOut = addOutput('tx_busy');

    // =========================================================================
    // 1. TX Bit-Rate Tick Generator
    // =========================================================================
    final Logic bitTick;
    final Logic txClkReg;
    if (bitDiv == 1) {
      bitTick = Const(1);
      txClkReg = clk;
    } else {
      final divW = bitDiv.bitLength;
      final divCnt = Logic(name: 'tx_div_cnt', width: divW);
      final tickW = divCnt.eq(Const(bitDiv - 1, width: divW));
      final clkQ = Logic(name: 'tx_ser_clk_q');
      Sequential(clk, reset: reset, resetValues: {
        divCnt: 0,
        clkQ: 0,
      }, [
        If(tickW, then: [
          divCnt < 0,
          clkQ < ~clkQ,
        ], orElse: [
          divCnt < divCnt + Const(1, width: divW),
        ]),
      ]);
      bitTick = tickW;
      txClkReg = clkQ;
    }
    serTxClkOut <= txClkReg;

    // =========================================================================
    // 2. TX Pending Flit Buffer (1-entry) & Pending Per-VC Credit Counters
    // =========================================================================
    final pendFlitV = Logic(name: 'tx_pf_v');
    final pendFlitVc = Logic(name: 'tx_pf_vc');
    final pendFlitT = Logic(name: 'tx_pf_t');
    final pendFlitS = Logic(name: 'tx_pf_s', width: 16);
    final pendFlitD = Logic(name: 'tx_pf_d', width: 16);
    final pendFlitP = Logic(name: 'tx_pf_p', width: 16);

    final pendCred0 = Logic(name: 'tx_pc0', width: 4);
    final pendCred1 = Logic(name: 'tx_pc1', width: 4);

    final txBusy = Logic(name: 'tx_busy_q');
    final txBitCnt = Logic(name: 'tx_bit_cnt', width: 6);
    final txShift = Logic(name: 'tx_shift_q', width: frameBits);

    final src16 = (idWidth == 16)
        ? gwTxSrc
        : [Const(0, width: 16 - idWidth), gwTxSrc].concat();
    final dst16 = (idWidth == 16)
        ? gwTxDst
        : [Const(0, width: 16 - idWidth), gwTxDst].concat();

    // Decide when to launch a new 64-bit frame
    final haveFlit = gwTxValid | pendFlitV;
    final hasCred0 = pendCred0.gt(Const(0, width: 4)) | gwTxCreditReturn[0];
    final hasCred1 = pendCred1.gt(Const(0, width: 4)) | gwTxCreditReturn[1];
    final launchFrame = (~txBusy) & bitTick & (haveFlit | hasCred0 | hasCred1);

    final sendFlitV = haveFlit;
    final sendVc = mux(pendFlitV, pendFlitVc, gwTxVc);
    final sendT = mux(pendFlitV, pendFlitT, gwTxType);
    final sendS = mux(pendFlitV, pendFlitS, src16);
    final sendD = mux(pendFlitV, pendFlitD, dst16);
    final sendP = mux(pendFlitV, pendFlitP, gwTxPayload);
    final sendC0 = hasCred0;
    final sendC1 = hasCred1;

    final txHeader56 = [
      Const(syncHeader, width: 3),
      sendFlitV,
      sendVc,
      sendT,
      sendC1,
      sendC0,
      sendS,
      sendD,
      sendP,
    ].concat();
    final txCrc8 = _buildCrc8(txHeader56, 'tx_crc');
    final txFrameWord = [txHeader56, txCrc8].concat();

    // Update pending flit latch (captures incoming gwTxValid while shifter busy)
    final consumePendFlit = launchFrame & pendFlitV;
    final captureNewFlit = gwTxValid & ((~launchFrame) | pendFlitV);

    Sequential(clk, reset: reset, resetValues: {
      pendFlitV: 0,
      pendFlitVc: 0,
      pendFlitT: 0,
      pendFlitS: 0,
      pendFlitD: 0,
      pendFlitP: 0,
    }, [
      If(captureNewFlit, then: [
        pendFlitV < 1,
        pendFlitVc < gwTxVc,
        pendFlitT < gwTxType,
        pendFlitS < src16,
        pendFlitD < dst16,
        pendFlitP < gwTxPayload,
      ], orElse: [
        If(consumePendFlit, then: [
          pendFlitV < 0,
        ]),
      ]),
    ]);

    // Update pending credit counters (never drop a credit return!)
    final incC0 = gwTxCreditReturn[0];
    final incC1 = gwTxCreditReturn[1];
    final decC0 = launchFrame & sendC0;
    final decC1 = launchFrame & sendC1;

    final nextC0 = mux(
      incC0 & (~decC0),
      mux(pendCred0.eq(Const(15, width: 4)), pendCred0, pendCred0 + Const(1, width: 4)),
      mux((~incC0) & decC0,
          mux(pendCred0.eq(Const(0, width: 4)), pendCred0, pendCred0 - Const(1, width: 4)),
          pendCred0),
    );
    final nextC1 = mux(
      incC1 & (~decC1),
      mux(pendCred1.eq(Const(15, width: 4)), pendCred1, pendCred1 + Const(1, width: 4)),
      mux((~incC1) & decC1,
          mux(pendCred1.eq(Const(0, width: 4)), pendCred1, pendCred1 - Const(1, width: 4)),
          pendCred1),
    );

    // TX shift register (MSB first, 64 cycles at bitTick)
    final txDone = txBusy & bitTick & txBitCnt.eq(Const(frameBits - 1, width: 6));
    Sequential(clk, reset: reset, resetValues: {
      pendCred0: 0,
      pendCred1: 0,
      txBusy: 0,
      txBitCnt: 0,
      txShift: 0,
    }, [
      pendCred0 < nextC0,
      pendCred1 < nextC1,
      If(launchFrame, then: [
        txBusy < 1,
        txBitCnt < 0,
        txShift < txFrameWord,
      ], orElse: [
        If(txBusy & bitTick, then: [
          txShift < [txShift.slice(frameBits - 2, 0), Const(0)].concat(),
          If(txDone, then: [
            txBusy < 0,
            txBitCnt < 0,
          ], orElse: [
            txBitCnt < txBitCnt + Const(1, width: 6),
          ]),
        ]),
      ]),
    ]);

    serTxFrameOut <= txBusy;
    serTxDataOut <= txShift[frameBits - 1];
    txBusyOut <= txBusy;

    // =========================================================================
    // 3. RX Shift Register, Framing & CRC-8 Validation
    // =========================================================================
    final rxShift = Logic(name: 'rx_shift_q', width: frameBits);
    final rxBitCnt = Logic(name: 'rx_bit_cnt', width: 6);
    final rxValidQ = Logic(name: 'rx_out_v_q');
    final rxVcQ = Logic(name: 'rx_out_vc_q');
    final rxTQ = Logic(name: 'rx_out_t_q');
    final rxSQ = Logic(name: 'rx_out_s_q', width: idWidth);
    final rxDQ = Logic(name: 'rx_out_d_q', width: idWidth);
    final rxPQ = Logic(name: 'rx_out_p_q', width: dw);
    final rxCredQ = Logic(name: 'rx_out_cr_q', width: 2);
    final crcErrQ = Logic(name: 'rx_crc_err_q', width: 8);

    final nextRxShift = [rxShift.slice(frameBits - 2, 0), serRxData].concat();
    final rxFrameComplete =
        serRxFrame & bitTick & rxBitCnt.eq(Const(frameBits - 1, width: 6));

    final rxHeader56 = nextRxShift.slice(frameBits - 1, 8);
    final rxCrcIn = nextRxShift.slice(7, 0);
    final rxCrcCalc = _buildCrc8(rxHeader56, 'rx_crc');
    final rxSyncOk = nextRxShift.slice(63, 61).eq(Const(syncHeader, width: 3));
    final rxFrameGood = rxFrameComplete & rxSyncOk & rxCrcCalc.eq(rxCrcIn);
    final rxFrameBad = rxFrameComplete & (~(rxSyncOk & rxCrcCalc.eq(rxCrcIn)));

    Sequential(clk, reset: reset, resetValues: {
      rxShift: 0,
      rxBitCnt: 0,
      rxValidQ: 0,
      rxVcQ: 0,
      rxTQ: 0,
      rxSQ: 0,
      rxDQ: 0,
      rxPQ: 0,
      rxCredQ: 0,
      crcErrQ: 0,
    }, [
      rxValidQ < 0,
      rxCredQ < 0,
      If(serRxFrame & bitTick, then: [
        rxShift < nextRxShift,
        If(rxFrameComplete, then: [
          rxBitCnt < 0,
        ], orElse: [
          rxBitCnt < rxBitCnt + Const(1, width: 6),
        ]),
      ], orElse: [
        If(~serRxFrame, then: [
          rxBitCnt < 0,
        ]),
      ]),
      If(rxFrameGood, then: [
        rxValidQ < nextRxShift[60],
        rxVcQ < nextRxShift[59],
        rxTQ < nextRxShift[58],
        rxCredQ < nextRxShift.slice(57, 56),
        rxSQ < nextRxShift.slice(40 + idWidth - 1, 40),
        rxDQ < nextRxShift.slice(24 + idWidth - 1, 24),
        rxPQ < nextRxShift.slice(23, 8),
      ]),
      If(rxFrameBad, then: [
        crcErrQ < crcErrQ + Const(1, width: 8),
      ]),
    ]);

    gwRxValidOut <= rxValidQ;
    gwRxVcOut <= rxVcQ;
    gwRxTypeOut <= rxTQ;
    gwRxSrcOut <= rxSQ;
    gwRxDstOut <= rxDQ;
    gwRxPayloadOut <= rxPQ;
    gwRxCredRetOut <= rxCredQ;
    crcErrCountOut <= crcErrQ;
  }

  /// Purely combinational CRC-8 (poly 0x07, init 0x00) over `data` MSB-first.
  static Logic _buildCrc8(Logic data, String prefix) {
    final w = data.width;
    Logic crc = Const(0, width: 8);
    for (var i = w - 1; i >= 0; i--) {
      final fb = data[i] ^ crc[7];
      final shifted = [crc.slice(6, 0), Const(0)].concat();
      crc = mux(fb, shifted ^ Const(crcPoly, width: 8), shifted);
    }
    return crc;
  }

  Logic get serTxFrame => output('ser_tx_frame');
  Logic get serTxData => output('ser_tx_data');
  Logic get serTxClk => output('ser_tx_clk');
  Logic get gwRxValid => output('gw_rx_valid');
  Logic get gwRxVc => output('gw_rx_vc');
  Logic get gwRxType => output('gw_rx_type');
  Logic get gwRxSrc => output('gw_rx_src');
  Logic get gwRxDst => output('gw_rx_dst');
  Logic get gwRxPayload => output('gw_rx_payload');
  Logic get gwRxCreditReturn => output('gw_rx_credit_return');
  Logic get crcErrCount => output('crc_err_count');
  Logic get txBusy => output('tx_busy');
}
