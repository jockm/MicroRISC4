// ==============================================================================
// FILE: hdl/mr4/lib/rgmii_eth_mac.dart
// Phase 5 Track S.7a: Hardware 1000BASE-T / 100BASE-TX RGMII Ethernet MAC + MDIO
//
// Targets Colorlight 5A-75B rev 8.0 (LFE5U-25F + Realtek RTL8211FD RGMII PHY).
// Exposes MMIO 0x0048-0x004F (CPU_CAPS.b13 = 0x2000):
//   0x0048 ETH_CTRL_STAT (R/W): W={rst_fifos@15, ..., promisc@2, speed1000@1, mac_en@0}
//                              R={speed1000_est@15, 10'b0, tx_busy@4, tx_ovf@3, rx_ovf@2, tx_rdy@1, rx_avail@0}
//   0x0049 ETH_RX_LEN    (R/W): R=front RX frame len (bytes, 0 if empty); W=pop/skip front RX frame
//   0x004A ETH_DATA      (R/W): R=pop/advance 16-bit LE RX word; W=push 16-bit LE TX word
//   0x004B ETH_TX_LEN    (W)  : trigger TX of frame len (14..1514 bytes) from tx_ram
//   0x004C ETH_MAC0      (R/W): MAC bytes [1:0] LE (reset 0x4D02 -> 02:4D:...)
//   0x004D ETH_MAC1      (R/W): MAC bytes [3:2] LE (reset 0x3452 -> ...:52:34:...)
//   0x004E ETH_MAC2      (R/W): MAC bytes [5:4] LE (reset 0x0100 -> ...:00:01)
//   0x004F ETH_MDIO      (R/W): W={mdio_oe@2, mdio_o@1, mdc@0}; R={mdio_i@15, 12'b0, oe, o, mdc}
// ==============================================================================

import 'dart:typed_data';
import 'package:rohd/rohd.dart';

/// 1024 x 16-bit (2 KB) Simple Dual-Port Dual-Clock Block RAM.
/// Emits canonical dual-clock Verilog inferred as 1x ECP5 DP16KD by Yosys.
class AsyncPacketRam extends Module with SystemVerilog {
  final Uint16List mem = Uint16List(1024);

  AsyncPacketRam({
    required Logic wrClk,
    required Logic wrEn,
    required Logic wrAddr,
    required Logic wrData,
    required Logic rdClk,
    required Logic rdAddr,
    super.name = 'async_packet_ram',
  }) {
    wrClk = addInput('wr_clk', wrClk);
    wrEn = addInput('wr_en', wrEn);
    wrAddr = addInput('wr_addr', wrAddr, width: 10);
    wrData = addInput('wr_data', wrData, width: 16);
    rdClk = addInput('rd_clk', rdClk);
    rdAddr = addInput('rd_addr', rdAddr, width: 10);
    final rdData = addOutput('rd_data', width: 16);

    final rdComb = Logic(name: 'rd_comb_sim', width: 16);
    final wrFireQ = Logic(name: 'wr_fire_q_sim');
    final wrAddrQ = Logic(name: 'wr_addr_q_sim', width: 10);
    final wrDataQ = Logic(name: 'wr_data_q_sim', width: 16);

    void refreshRead() {
      final addr = rdAddr.value.isValid ? rdAddr.value.toInt() & 0x3FF : 0;
      rdComb.put(mem[addr]);
    }

    rdComb.put(0);
    rdData.put(0);
    wrFireQ.put(0);
    wrAddrQ.put(0);
    wrDataQ.put(0);

    rdAddr.changed.listen((_) => refreshRead());

    Sequential(rdClk, [
      rdData < rdComb,
    ]);

    Sequential(wrClk, [
      wrFireQ < wrEn,
      wrAddrQ < wrAddr,
      wrDataQ < wrData,
    ]);

    wrClk.posedge.listen((_) {
      Simulator.postTick.first.then(
        (_) {
          if (wrFireQ.value.isValid && wrFireQ.value.toBool()) {
            final wa = wrAddrQ.value.isValid ? wrAddrQ.value.toInt() & 0x3FF : 0;
            final wd = wrDataQ.value.isValid ? wrDataQ.value.toInt() & 0xFFFF : 0;
            mem[wa] = wd;
          }
          refreshRead();
        },
        onError: (_) {},
      );
    });
  }

  Logic get rdData => output('rd_data');

  @override
  String definitionVerilog(String definitionType) => '''
module $definitionType (
  input  logic        wr_clk,
  input  logic        wr_en,
  input  logic [9:0]  wr_addr,
  input  logic [15:0] wr_data,
  input  logic        rd_clk,
  input  logic [9:0]  rd_addr,
  output logic [15:0] rd_data
);
  logic [15:0] mem [0:1023];

  always_ff @(posedge wr_clk) begin
    if (wr_en) begin
      mem[wr_addr] <= wr_data;
    end
  end

  always_ff @(posedge rd_clk) begin
    rd_data <= mem[rd_addr];
  end
endmodule
''';
}

/// Dedicated Lattice ECP5 `EHXPLLL` multiplying 25 MHz -> 125.000 MHz
/// for 1000BASE-T / 100BASE-TX RGMII TX clock generation (VCO = 500 MHz).
class Ecp5EthPll extends Module with SystemVerilog {
  Ecp5EthPll({
    required Logic clkIn,
    super.name = 'ecp5_eth_pll',
  }) {
    clkIn = addInput('clk_in', clkIn);
    final clk125 = addOutput('clk_125mhz');
    final locked = addOutput('locked');

    locked <= Const(1);
    clk125 <= clkIn;
  }

  Logic get clk125mhz => output('clk_125mhz');
  Logic get locked => output('locked');

  @override
  String definitionVerilog(String definitionType) => '''
module $definitionType (
  input  logic clk_in,
  output logic clk_125mhz,
  output logic locked
);
  logic clkop_fb;

  (* FREQUENCY_PIN_CLKI="25" *)
  (* FREQUENCY_PIN_CLKOP="125" *)
  (* ICP_CURRENT="12" *) (* LPF_RESISTOR="8" *) (* MFG_ENABLE_FILTEROPAMP="1" *) (* MFG_GMCREF_SEL="2" *)
  EHXPLLL #(
    .PLLRST_ENA("DISABLED"),
    .INTFB_WAKE("DISABLED"),
    .STDBY_ENABLE("DISABLED"),
    .DPHASE_SOURCE("DISABLED"),
    .OUTDIVIDER_MUXA("DIVA"),
    .OUTDIVIDER_MUXB("DIVB"),
    .OUTDIVIDER_MUXC("DIVC"),
    .OUTDIVIDER_MUXD("DIVD"),
    .CLKI_DIV(1),
    .CLKFB_DIV(5),
    .CLKOP_ENABLE("ENABLED"),
    .CLKOP_DIV(4),
    .CLKOP_CPHASE(2),
    .CLKOP_FPHASE(0),
    .FEEDBK_PATH("CLKOP")
  ) eth_pll_inst (
    .CLKI(clk_in),
    .CLKFB(clkop_fb),
    .CLKINTFB(),
    .CLKOP(clkop_fb),
    .CLKOS(),
    .CLKOS2(),
    .CLKOS3(),
    .LOCK(locked),
    .INTLOCK(),
    .RST(1'b0),
    .STDBY(1'b0),
    .PHASESEL0(1'b0),
    .PHASESEL1(1'b0),
    .PHASEDIR(1'b0),
    .PHASESTEP(1'b0),
    .PHASELOADREG(1'b0),
    .ENCLKOP(1'b0),
    .ENCLKOS(1'b0),
    .ENCLKOS2(1'b0),
    .ENCLKOS3(1'b0)
  );
  assign clk_125mhz = clkop_fb;
endmodule
''';
}

/// Hardware Lattice ECP5 RGMII IOB DDR Primitive Bridge (`ODDRX1F` + `IDDRX1F`
/// + optional `DELAYG`). Always keeps `eth_rst_n = 1` because on Colorlight
/// 5A-75B rev 8.0 PHY U13 sources the FPGA's 25 MHz clock on pin P6.
class Ecp5RgmiiPads extends Module with SystemVerilog {
  final int rxDelayTaps;

  Ecp5RgmiiPads({
    required Logic clkTx,
    required Logic ethRxClk,
    required Logic ethRxCtl,
    required Logic ethRxd,
    required Logic txcD0,
    required Logic txcD1,
    required Logic txCtlR,
    required Logic txCtlF,
    required Logic txdR,
    required Logic txdF,
    this.rxDelayTaps = 0,
    super.name = 'ecp5_rgmii_pads',
  }) {
    clkTx = addInput('clk_tx', clkTx);
    ethRxClk = addInput('eth_rx_clk', ethRxClk);
    ethRxCtl = addInput('eth_rx_ctl', ethRxCtl);
    ethRxd = addInput('eth_rxd', ethRxd, width: 4);
    txcD0 = addInput('txc_d0', txcD0);
    txcD1 = addInput('txc_d1', txcD1);
    txCtlR = addInput('tx_ctl_r', txCtlR);
    txCtlF = addInput('tx_ctl_f', txCtlF);
    txdR = addInput('txd_r', txdR, width: 4);
    txdF = addInput('txd_f', txdF, width: 4);

    final ethTxClk = addOutput('eth_tx_clk');
    final ethTxCtl = addOutput('eth_tx_ctl');
    final ethTxd = addOutput('eth_txd', width: 4);
    final ethRstN = addOutput('eth_rst_n');
    final rxCtlR = addOutput('rx_ctl_r');
    final rxCtlF = addOutput('rx_ctl_f');
    final rxdR = addOutput('rxd_r', width: 4);
    final rxdF = addOutput('rxd_f', width: 4);

    // Dart simulation model of DDR ODDRX1F / IDDRX1F behavior
    ethRstN <= Const(1);

    final txCtlRLatch = Logic(name: 'sim_tx_ctl_r');
    final txCtlFLatch = Logic(name: 'sim_tx_ctl_f');
    final txcD0Latch = Logic(name: 'sim_txc_d0');
    final txcD1Latch = Logic(name: 'sim_txc_d1');
    final txdRLatch = Logic(name: 'sim_txd_r', width: 4);
    final txdFLatch = Logic(name: 'sim_txd_f', width: 4);

    Sequential(clkTx, [
      txCtlRLatch < txCtlR,
      txCtlFLatch < txCtlF,
      txcD0Latch < txcD0,
      txcD1Latch < txcD1,
      txdRLatch < txdR,
      txdFLatch < txdF,
    ]);

    ethTxClk <= mux(clkTx, txcD0Latch, txcD1Latch);
    ethTxCtl <= mux(clkTx, txCtlRLatch, txCtlFLatch);
    ethTxd <= mux(clkTx, txdRLatch, txdFLatch);

    final rxCtlRiseCap = Logic(name: 'sim_rx_ctl_rcap');
    final rxCtlRisePaired = Logic(name: 'sim_rx_ctl_rpaired');
    final rxCtlFallCap = Logic(name: 'sim_rx_ctl_fcap');
    final rxdRiseCap = Logic(name: 'sim_rxd_rcap', width: 4);
    final rxdRisePaired = Logic(name: 'sim_rxd_rpaired', width: 4);
    final rxdFallCap = Logic(name: 'sim_rxd_fcap', width: 4);
    final ethRxClkN = ~ethRxClk;

    Sequential(ethRxClkN, [
      rxCtlRisePaired < rxCtlRiseCap,
      rxCtlFallCap < ethRxCtl,
      rxdRisePaired < rxdRiseCap,
      rxdFallCap < ethRxd,
    ]);

    Sequential(ethRxClk, [
      rxCtlRiseCap < ethRxCtl,
      rxdRiseCap < ethRxd,
      rxCtlR < rxCtlRisePaired,
      rxCtlF < rxCtlFallCap,
      rxdR < rxdRisePaired,
      rxdF < rxdFallCap,
    ]);
  }

  Logic get ethTxClk => output('eth_tx_clk');
  Logic get ethTxCtl => output('eth_tx_ctl');
  Logic get ethTxd => output('eth_txd');
  Logic get ethRstN => output('eth_rst_n');
  Logic get rxCtlR => output('rx_ctl_r');
  Logic get rxCtlF => output('rx_ctl_f');
  Logic get rxdR => output('rxd_r');
  Logic get rxdF => output('rxd_f');

  @override
  String definitionVerilog(String definitionType) {
    final useDelay = rxDelayTaps > 0;
    final rxCtlWire = useDelay ? 'rx_ctl_dly' : 'eth_rx_ctl';
    final rxdWire = useDelay ? 'rxd_dly' : 'eth_rxd';
    final delayBlock = useDelay
        ? '''
  logic rx_ctl_dly;
  logic [3:0] rxd_dly;
  DELAYG #(.DEL_MODE("USER_DEFINED"), .DEL_VALUE($rxDelayTaps)) dly_rx_ctl (
    .A(eth_rx_ctl), .Z(rx_ctl_dly)
  );
  genvar gi_dly;
  generate
    for (gi_dly = 0; gi_dly < 4; gi_dly = gi_dly + 1) begin : gen_rx_dly
      DELAYG #(.DEL_MODE("USER_DEFINED"), .DEL_VALUE($rxDelayTaps)) dly_rxd (
        .A(eth_rxd[gi_dly]), .Z(rxd_dly[gi_dly])
      );
    end
  endgenerate
'''
        : '';

    return '''
module $definitionType (
  input  logic       clk_tx,
  input  logic       eth_rx_clk,
  input  logic       eth_rx_ctl,
  input  logic [3:0] eth_rxd,
  input  logic       txc_d0,
  input  logic       txc_d1,
  input  logic       tx_ctl_r,
  input  logic       tx_ctl_f,
  input  logic [3:0] txd_r,
  input  logic [3:0] txd_f,
  output logic       eth_tx_clk,
  output logic       eth_tx_ctl,
  output logic [3:0] eth_txd,
  output logic       eth_rst_n,
  output logic       rx_ctl_r,
  output logic       rx_ctl_f,
  output logic [3:0] rxd_r,
  output logic [3:0] rxd_f
);
  assign eth_rst_n = 1'b1;

  ODDRX1F oddr_txc (
    .D0(txc_d0), .D1(txc_d1), .SCLK(clk_tx), .RST(1'b0), .Q(eth_tx_clk)
  );
  ODDRX1F oddr_tx_ctl (
    .D0(tx_ctl_r), .D1(tx_ctl_f), .SCLK(clk_tx), .RST(1'b0), .Q(eth_tx_ctl)
  );

  genvar gi;
  generate
    for (gi = 0; gi < 4; gi = gi + 1) begin : gen_tx_oddr
      ODDRX1F oddr_txd (
        .D0(txd_r[gi]), .D1(txd_f[gi]), .SCLK(clk_tx), .RST(1'b0), .Q(eth_txd[gi])
      );
    end
  endgenerate

$delayBlock
  IDDRX1F iddr_rx_ctl (
    .D($rxCtlWire), .SCLK(eth_rx_clk), .RST(1'b0), .Q0(rx_ctl_r), .Q1(rx_ctl_f)
  );

  genvar gr;
  generate
    for (gr = 0; gr < 4; gr = gr + 1) begin : gen_rx_iddr
      IDDRX1F iddr_rxd (
        .D($rxdWire[gr]), .SCLK(eth_rx_clk), .RST(1'b0), .Q0(rxd_r[gr]), .Q1(rxd_f[gr])
      );
    end
  endgenerate
endmodule
''';
  }
}

/// Dual-Speed (1000BASE-T / 100BASE-TX) IEEE 802.3 Ethernet MAC Core + MDIO.
class EthMacCore extends Module {
  // TX FSM states
  static const int _txIdle = 0;
  static const int _txPreamble = 1;
  static const int _txPayload = 2;
  static const int _txPad = 3;
  static const int _txFcs = 4;
  static const int _txIpg = 5;

  // RX FSM states
  static const int _rxIdle = 0;
  static const int _rxData = 1;
  static const int _rxCommit = 2;
  static const int _rxDrop = 3;

  // clkSys RX prefetch states
  static const int _rxsIdle = 0;
  static const int _rxsWaitHdr1 = 1;
  static const int _rxsWaitHdr2 = 2;
  static const int _rxsWaitW01 = 3;
  static const int _rxsWaitW02 = 4;
  static const int _rxsWarmup = 5;
  static const int _rxsReady = 6;

  /// Combinational 1-byte IEEE 802.3 CRC-32 step (reflected poly 0xEDB88320).
  static Logic nextCrc32Byte(Logic crc, Logic byteIn) {
    var c = crc;
    for (var i = 0; i < 8; i++) {
      final lsb = c[0] ^ byteIn[i];
      c = [Const(0), c.slice(31, 1)].swizzle() ^
          mux<Logic>(lsb, Const(0xEDB88320, width: 32), Const(0, width: 32));
    }
    return c;
  }

  EthMacCore({
    required Logic clkSys,
    required Logic rstN,
    required Logic clkTx,
    required Logic clkRx,
    required Logic mmioAddr,
    required Logic mmioWdata,
    required Logic mmioWe,
    required Logic mmioRe,
    required Logic rxCtlR,
    required Logic rxCtlF,
    required Logic rxdR,
    required Logic rxdF,
    required Logic mdioIn,
    super.name = 'eth_mac_core',
  }) {
    clkSys = addInput('clk_sys', clkSys);
    rstN = addInput('rst_n', rstN);
    clkTx = addInput('clk_tx', clkTx);
    clkRx = addInput('clk_rx', clkRx);
    mmioAddr = addInput('mmio_addr', mmioAddr, width: 16);
    mmioWdata = addInput('mmio_wdata', mmioWdata, width: 16);
    mmioWe = addInput('mmio_we', mmioWe);
    mmioRe = addInput('mmio_re', mmioRe);
    rxCtlR = addInput('rx_ctl_r', rxCtlR);
    rxCtlF = addInput('rx_ctl_f', rxCtlF);
    rxdR = addInput('rxd_r', rxdR, width: 4);
    rxdF = addInput('rxd_f', rxdF, width: 4);
    mdioIn = addInput('mdio_in', mdioIn);

    final mmioRdataRegOut = addOutput('mmio_rdata_reg', width: 16);
    final txcD0Out = addOutput('txc_d0');
    final txcD1Out = addOutput('txc_d1');
    final txCtlROut = addOutput('tx_ctl_r');
    final txCtlFOut = addOutput('tx_ctl_f');
    final txdROut = addOutput('txd_r', width: 4);
    final txdFOut = addOutput('txd_f', width: 4);
    final mdcOut = addOutput('mdc_out');
    final mdioOutOut = addOutput('mdio_out');
    final mdioOeOut = addOutput('mdio_oe');

    final resetSys = ~rstN;

    // -------------------------------------------------------------------------
    // clkSys Control / Status / MAC Filter / MDIO Registers
    // -------------------------------------------------------------------------
    final macEnQ = Logic(name: 'mac_en_q');
    final speed1000Q = Logic(name: 'speed_1000_q');
    final promiscQ = Logic(name: 'promisc_q');
    final mac0Q = Logic(name: 'eth_mac0_q', width: 16);
    final mac1Q = Logic(name: 'eth_mac1_q', width: 16);
    final mac2Q = Logic(name: 'eth_mac2_q', width: 16);
    final mdcQ = Logic(name: 'eth_mdc_q');
    final mdioOutQ = Logic(name: 'eth_mdio_out_q');
    final mdioOeQ = Logic(name: 'eth_mdio_oe_q');
    final mdioInS0 = Logic(name: 'mdio_in_s0');
    final mdioInS1 = Logic(name: 'mdio_in_s1');

    mdcOut <= mdcQ;
    mdioOutOut <= mdioOutQ;
    mdioOeOut <= mdioOeQ;

    final txWrPtrQ = Logic(name: 'tx_wr_ptr_q', width: 10);
    final txFrameLenQ = Logic(name: 'tx_frame_len_q', width: 11);
    final txStartTogQ = Logic(name: 'tx_start_tog_q');
    final txBusySysQ = Logic(name: 'tx_busy_sys_q');
    final txOvfQ = Logic(name: 'tx_ovf_q');
    final rxOvfSysQ = Logic(name: 'rx_ovf_sys_q');
    final softRstCntQ = Logic(name: 'soft_rst_cnt_q', width: 2);

    // Synchronizers: clkTx -> clkSys (tx_done_tog)
    final txDoneTogTxQ = Logic(name: 'tx_done_tog_tx_q');
    final txDoneS0 = Logic(name: 'tx_done_s0');
    final txDoneS1 = Logic(name: 'tx_done_s1');
    final txDoneS2 = Logic(name: 'tx_done_s2');

    // Synchronizers: clkRx -> clkSys (wrCommit, rxOvf, rxClkHeartbeat)
    final rxWrCommitQ = Logic(name: 'rx_wr_commit_q', width: 10);
    final rxWrTogQ = Logic(name: 'rx_wr_tog_q');
    final rxWrTogS0 = Logic(name: 'rx_wr_tog_s0');
    final rxWrTogS1 = Logic(name: 'rx_wr_tog_s1');
    final rxWrTogS2 = Logic(name: 'rx_wr_tog_s2');
    final wrCommitSysQ = Logic(name: 'wr_commit_sys_q', width: 10);

    final rxOvfTogRxQ = Logic(name: 'rx_ovf_tog_rx_q');
    final rxOvfS0 = Logic(name: 'rx_ovf_s0');
    final rxOvfS1 = Logic(name: 'rx_ovf_s1');
    final rxOvfS2 = Logic(name: 'rx_ovf_s2');

    final rxHbRxQ = Logic(name: 'rx_hb_rx_q');
    final rxHbS0 = Logic(name: 'rx_hb_s0');
    final rxHbS1 = Logic(name: 'rx_hb_s1');
    final rxHbS2 = Logic(name: 'rx_hb_s2');
    final speedWinCntQ = Logic(name: 'speed_win_cnt_q', width: 10);
    final speedEdgeCntQ = Logic(name: 'speed_edge_cnt_q', width: 10);
    final speed1000EstQ = Logic(name: 'speed_1000_est_q');

    // RX Ring Read State (clkSys)
    final rdCommitSysQ = Logic(name: 'rd_commit_sys_q', width: 10);
    final rdCommitTogQ = Logic(name: 'rd_commit_tog_q');
    final rxsStateQ = Logic(name: 'rxs_state_q', width: 3);
    final rxRamRdAddrQ = Logic(name: 'rx_ram_rd_addr_q', width: 10);
    final curRxLenQ = Logic(name: 'cur_rx_len_q', width: 11);
    final rxWordsRemQ = Logic(name: 'rx_words_rem_q', width: 11);
    final rxPrefetchWordQ = Logic(name: 'rx_prefetch_word_q', width: 16);
    final rxReadyQ = Logic(name: 'rx_ready_q');

    // TX Dual-Clock Packet RAM (clkSys write -> clkTx read)
    final regOff = mmioAddr.slice(2, 0);
    final isCtrlStat = regOff.eq(Const(0, width: 3));
    final isRxLen = regOff.eq(Const(1, width: 3));
    final isData = regOff.eq(Const(2, width: 3));
    final isTxLen = regOff.eq(Const(3, width: 3));
    final isMac0 = regOff.eq(Const(4, width: 3));
    final isMac1 = regOff.eq(Const(5, width: 3));
    final isMac2 = regOff.eq(Const(6, width: 3));
    final isMdio = regOff.eq(Const(7, width: 3));

    final txRamWrEn = mmioWe & isData & (~txBusySysQ) & (txWrPtrQ.lt(Const(768, width: 10)));
    final txRdAddrTxQ = Logic(name: 'tx_rd_addr_tx_q', width: 10);

    final txRam = AsyncPacketRam(
      wrClk: clkSys,
      wrEn: txRamWrEn,
      wrAddr: txWrPtrQ,
      wrData: mmioWdata,
      rdClk: clkTx,
      rdAddr: txRdAddrTxQ,
      name: 'eth_tx_ram',
    );

    // RX Dual-Clock Packet RAM (clkRx write -> clkSys read)
    final rxRamWrEnRx = Logic(name: 'rx_ram_wr_en_rx');
    final rxRamWrAddrRx = Logic(name: 'rx_ram_wr_addr_rx', width: 10);
    final rxRamWrDataRx = Logic(name: 'rx_ram_wr_data_rx', width: 16);
    final rxRamRdAddrNext = mux(
      rxsStateQ.eq(Const(_rxsReady, width: 3)) & mmioRe & isData,
      rxRamRdAddrQ + Const(1, width: 10),
      rxRamRdAddrQ,
    );

    final rxRam = AsyncPacketRam(
      wrClk: clkRx,
      wrEn: rxRamWrEnRx,
      wrAddr: rxRamWrAddrRx,
      wrData: rxRamWrDataRx,
      rdClk: clkSys,
      rdAddr: rxRamRdAddrNext,
      name: 'eth_rx_ram',
    );

    // -------------------------------------------------------------------------
    // clkSys Domain Logic (MMIO + RX Ring Prefetch + Status Sync)
    // -------------------------------------------------------------------------
    final txStartEdge = mmioWe &
        isTxLen &
        (~txBusySysQ) &
        mmioWdata.gte(Const(14, width: 16)) &
        mmioWdata.lte(Const(1514, width: 16));
    final softRstCmd = mmioWe & isCtrlStat & mmioWdata[15];
    final rxRingNotEmpty = ~wrCommitSysQ.eq(rdCommitSysQ);
    final rxPopDone = mmioRe & isData & rxReadyQ & rxWordsRemQ.eq(Const(1, width: 11));
    final rxSkipFrame = mmioWe & isRxLen & rxReadyQ;

    final ctrlStatReadVal = [
      speed1000EstQ,
      Const(0, width: 10),
      txBusySysQ,
      txOvfQ,
      rxOvfSysQ,
      ~txBusySysQ,
      rxReadyQ,
    ].swizzle();
    final rxLenReadVal = mux(rxReadyQ, curRxLenQ.zeroExtend(16), Const(0, width: 16));
    final mdioReadVal =
        [mdioInS1, Const(0, width: 12), mdioOeQ, mdioOutQ, mdcQ].swizzle();

    final readComb = mux(
      isCtrlStat,
      ctrlStatReadVal,
      mux(
        isRxLen,
        rxLenReadVal,
        mux(
          isData,
          rxPrefetchWordQ,
          mux(
            isMac0,
            mac0Q,
            mux(
              isMac1,
              mac1Q,
              mux(
                isMac2,
                mac2Q,
                mux(
                  isMdio,
                  mdioReadVal,
                  Const(0, width: 16),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    Sequential(clkSys, reset: resetSys, resetValues: {
      macEnQ: 1,
      speed1000Q: 1,
      promiscQ: 0,
      mac0Q: Const(0x4D02, width: 16),
      mac1Q: Const(0x3452, width: 16),
      mac2Q: Const(0x0100, width: 16),
      mdcQ: 0,
      mdioOutQ: 0,
      mdioOeQ: 0,
      mdioInS0: 1,
      mdioInS1: 1,
      txWrPtrQ: 0,
      txFrameLenQ: 60,
      txStartTogQ: 0,
      txBusySysQ: 0,
      txOvfQ: 0,
      rxOvfSysQ: 0,
      softRstCntQ: 0,
      txDoneS0: 0,
      txDoneS1: 0,
      txDoneS2: 0,
      rxWrTogS0: 0,
      rxWrTogS1: 0,
      rxWrTogS2: 0,
      wrCommitSysQ: 0,
      rxOvfS0: 0,
      rxOvfS1: 0,
      rxOvfS2: 0,
      rxHbS0: 0,
      rxHbS1: 0,
      rxHbS2: 0,
      speedWinCntQ: 0,
      speedEdgeCntQ: 0,
      speed1000EstQ: 0,
      rdCommitSysQ: 0,
      rdCommitTogQ: 0,
      rxsStateQ: _rxsIdle,
      rxRamRdAddrQ: 0,
      curRxLenQ: 0,
      rxWordsRemQ: 0,
      rxPrefetchWordQ: 0,
      rxReadyQ: 0,
      mmioRdataRegOut: 0,
    }, [
      mdioInS0 < mdioIn,
      mdioInS1 < mdioInS0,

      // Sync TX completion toggle
      txDoneS0 < txDoneTogTxQ,
      txDoneS1 < txDoneS0,
      txDoneS2 < txDoneS1,
      If(txDoneS1 ^ txDoneS2, then: [
        txBusySysQ < 0,
      ]),

      // Sync RX committed frame pointer
      rxWrTogS0 < rxWrTogQ,
      rxWrTogS1 < rxWrTogS0,
      rxWrTogS2 < rxWrTogS1,
      If(rxWrTogS1 ^ rxWrTogS2, then: [
        wrCommitSysQ < rxWrCommitQ,
      ]),

      // Sync RX overflow sticky toggle
      rxOvfS0 < rxOvfTogRxQ,
      rxOvfS1 < rxOvfS0,
      rxOvfS2 < rxOvfS1,
      If(rxOvfS1 ^ rxOvfS2, then: [
        rxOvfSysQ < 1,
      ]),

      // Estimate RX clock speed (~125 MHz vs <= 25 MHz) over 1024 clkSys cycles
      rxHbS0 < rxHbRxQ,
      rxHbS1 < rxHbS0,
      rxHbS2 < rxHbS1,
      If(speedWinCntQ.eq(Const(1023, width: 10)), then: [
        speedWinCntQ < 0,
        speed1000EstQ < speedEdgeCntQ.gte(Const(56, width: 10)),
        speedEdgeCntQ < 0,
      ], orElse: [
        speedWinCntQ < speedWinCntQ + 1,
        If(rxHbS1 ^ rxHbS2, then: [
          speedEdgeCntQ < speedEdgeCntQ + 1,
        ]),
      ]),

      If(softRstCntQ.neq(Const(0, width: 2)), then: [
        softRstCntQ < softRstCntQ - 1,
      ]),

      // MMIO Read capture
      If(mmioRe, then: [
        mmioRdataRegOut < readComb,
      ]),

      // MMIO Register Writes
      If(mmioWe, then: [
        If(isCtrlStat, then: [
          macEnQ < mmioWdata[0],
          speed1000Q < mmioWdata[1],
          promiscQ < mmioWdata[2],
          If(mmioWdata[15], then: [
            txWrPtrQ < 0,
            txBusySysQ < 0,
            txOvfQ < 0,
            rxOvfSysQ < 0,
            softRstCntQ < Const(3, width: 2),
            rdCommitSysQ < wrCommitSysQ,
            rdCommitTogQ < ~rdCommitTogQ,
            rxsStateQ < Const(_rxsIdle, width: 3),
            rxReadyQ < 0,
          ]),
        ]),
        If(isData, then: [
          If(~txBusySysQ & txWrPtrQ.lt(Const(768, width: 10)), then: [
            txWrPtrQ < txWrPtrQ + 1,
          ], orElse: [
            txOvfQ < 1,
          ]),
        ]),
        If(isTxLen, then: [
          If(txStartEdge, then: [
            txFrameLenQ < mmioWdata.slice(10, 0),
            txWrPtrQ < 0,
            txBusySysQ < 1,
            txStartTogQ < ~txStartTogQ,
          ], orElse: [
            txOvfQ < 1,
          ]),
        ]),
        If(isMac0, then: [mac0Q < mmioWdata]),
        If(isMac1, then: [mac1Q < mmioWdata]),
        If(isMac2, then: [mac2Q < mmioWdata]),
        If(isMdio, then: [
          mdcQ < mmioWdata[0],
          mdioOutQ < mmioWdata[1],
          mdioOeQ < mmioWdata[2],
        ]),
      ]),

      // RX Ring Prefetch FSM (skipped when softRstCmd fires)
      If(~softRstCmd, then: [
        Case(rxsStateQ, [
          CaseItem(Const(_rxsIdle, width: 3), [
            rxReadyQ < 0,
            If(rxRingNotEmpty, then: [
              rxRamRdAddrQ < rdCommitSysQ,
              rxsStateQ < Const(_rxsWaitHdr1, width: 3),
            ]),
          ]),
          CaseItem(Const(_rxsWaitHdr1, width: 3), [
            rxsStateQ < Const(_rxsWaitHdr2, width: 3),
          ]),
          CaseItem(Const(_rxsWaitHdr2, width: 3), [
            curRxLenQ < rxRam.rdData.slice(10, 0),
            rxWordsRemQ <
                ([Const(0), rxRam.rdData.slice(10, 0)].swizzle() +
                        Const(1, width: 12))
                    .slice(11, 1),
            rxRamRdAddrQ < rdCommitSysQ + Const(1, width: 10),
            rxsStateQ < Const(_rxsWaitW01, width: 3),
          ]),
          CaseItem(Const(_rxsWaitW01, width: 3), [
            rxsStateQ < Const(_rxsWaitW02, width: 3),
          ]),
          CaseItem(Const(_rxsWaitW02, width: 3), [
            rxPrefetchWordQ < rxRam.rdData,
            rxRamRdAddrQ < rxRamRdAddrQ + Const(1, width: 10),
            rxsStateQ < Const(_rxsWarmup, width: 3),
          ]),
          CaseItem(Const(_rxsWarmup, width: 3), [
            // Ensures rxRam.rdData holds word 1 on the very cycle rxReadyQ rises
            rxReadyQ < 1,
            rxsStateQ < Const(_rxsReady, width: 3),
          ]),
          CaseItem(Const(_rxsReady, width: 3), [
            If(rxSkipFrame | rxPopDone, then: [
              rxReadyQ < 0,
              rdCommitSysQ < rdCommitSysQ +
                  Const(1, width: 10) +
                  (([Const(0), curRxLenQ].swizzle() + Const(1, width: 12))
                      .slice(10, 1)),
              rdCommitTogQ < ~rdCommitTogQ,
              rxsStateQ < Const(_rxsIdle, width: 3),
            ], orElse: [
              If(mmioRe & isData, then: [
                rxPrefetchWordQ < rxRam.rdData,
                rxWordsRemQ < rxWordsRemQ - 1,
                rxRamRdAddrQ < rxRamRdAddrQ + Const(1, width: 10),
              ]),
            ]),
          ]),
        ]),
      ]),
    ]);

    // -------------------------------------------------------------------------
    // clkTx Domain (125 MHz RGMII TX Engine: 1000BASE-T DDR + 100BASE-TX 25MHz)
    // -------------------------------------------------------------------------
    final txRstS0 = Logic(name: 'tx_rst_s0');
    final txRstS1 = Logic(name: 'tx_rst_s1');
    final resetTx = ~rstN | txRstS1;

    final txStartS0 = Logic(name: 'tx_start_s0');
    final txStartS1 = Logic(name: 'tx_start_s1');
    final txStartS2 = Logic(name: 'tx_start_s2');
    final txSpdS0 = Logic(name: 'tx_spd_s0');
    final txSpdS1 = Logic(name: 'tx_spd_s1');

    final txStateQ = Logic(name: 'tx_state_q', width: 3);
    final txDiv5Q = Logic(name: 'tx_div5_q', width: 3);
    final txNibSelQ = Logic(name: 'tx_nib_sel_q');
    final txIdxQ = Logic(name: 'tx_idx_q', width: 11);
    final txLenLatchQ = Logic(name: 'tx_len_latch_q', width: 11);
    final txWordQ = Logic(name: 'tx_word_q', width: 16);
    final txCrcQ = Logic(name: 'tx_crc_q', width: 32);

    final txStartTrigger = txStartS1 ^ txStartS2;
    final byteTick = mux(
      txSpdS1,
      Const(1),
      txDiv5Q.eq(Const(4, width: 3)) & txNibSelQ,
    );

    final txCurPayByte = mux(txIdxQ[0], txWordQ.slice(15, 8), txWordQ.slice(7, 0));
    final txFcsInv = ~txCrcQ;
    final txFcsByte = mux(
      txIdxQ.slice(1, 0).eq(Const(0, width: 2)),
      txFcsInv.slice(7, 0),
      mux(
        txIdxQ.slice(1, 0).eq(Const(1, width: 2)),
        txFcsInv.slice(15, 8),
        mux(
          txIdxQ.slice(1, 0).eq(Const(2, width: 2)),
          txFcsInv.slice(23, 16),
          txFcsInv.slice(31, 24),
        ),
      ),
    );
    final txPreByte = mux<Logic>(
      txIdxQ.eq(Const(7, width: 11)),
      Const(0xD5, width: 8),
      Const(0x55, width: 8),
    );

    final txEn = txStateQ.eq(Const(_txPreamble, width: 3)) |
        txStateQ.eq(Const(_txPayload, width: 3)) |
        txStateQ.eq(Const(_txPad, width: 3)) |
        txStateQ.eq(Const(_txFcs, width: 3));

    final txOutByte = mux(
      txStateQ.eq(Const(_txPreamble, width: 3)),
      txPreByte,
      mux(
        txStateQ.eq(Const(_txPayload, width: 3)),
        txCurPayByte,
        mux(
          txStateQ.eq(Const(_txFcs, width: 3)),
          txFcsByte,
          Const(0, width: 8),
        ),
      ),
    );

    final txCrcDataIn = mux(
      txStateQ.eq(Const(_txPayload, width: 3)),
      txCurPayByte,
      Const(0, width: 8),
    );
    final txNextCrc = nextCrc32Byte(txCrcQ, txCrcDataIn);

    final nib100 =
        mux(txNibSelQ, txOutByte.slice(7, 4), txOutByte.slice(3, 0));
    final txcD0100 = txDiv5Q.eq(Const(1, width: 3)) |
        txDiv5Q.eq(Const(2, width: 3)) |
        txDiv5Q.eq(Const(3, width: 3));
    final txcD1100 =
        txDiv5Q.eq(Const(1, width: 3)) | txDiv5Q.eq(Const(2, width: 3));

    txcD0Out <= mux(txSpdS1, Const(1), txcD0100);
    txcD1Out <= mux(txSpdS1, Const(0), txcD1100);
    txCtlROut <= txEn;
    txCtlFOut <= txEn;
    txdROut <= mux(txSpdS1, txOutByte.slice(3, 0), nib100);
    txdFOut <= mux(txSpdS1, txOutByte.slice(7, 4), nib100);

    // Raw reset sync FFs (cleared only on hardware rstN so softRst doesn't self-lock)
    Sequential(clkTx, reset: resetSys, resetValues: {
      txRstS0: 0,
      txRstS1: 0,
    }, [
      txRstS0 < ~softRstCntQ.eq(Const(0, width: 2)),
      txRstS1 < txRstS0,
    ]);

    Sequential(clkTx, reset: resetTx, resetValues: {
      txStartS0: 0,
      txStartS1: 0,
      txStartS2: 0,
      txSpdS0: 1,
      txSpdS1: 1,
      txStateQ: _txIdle,
      txDiv5Q: 0,
      txNibSelQ: 0,
      txIdxQ: 0,
      txLenLatchQ: 60,
      txWordQ: 0,
      txRdAddrTxQ: 0,
      txCrcQ: Const(0xFFFFFFFF, width: 32),
      txDoneTogTxQ: 0,
    }, [
      txStartS0 < txStartTogQ,
      txStartS1 < txStartS0,
      txStartS2 < txStartS1,
      txSpdS0 < speed1000Q,
      txSpdS1 < txSpdS0,

      If(txSpdS1, then: [
        txDiv5Q < 0,
        txNibSelQ < 0,
      ], orElse: [
        If(txDiv5Q.eq(Const(4, width: 3)), then: [
          txDiv5Q < 0,
          txNibSelQ < ~txNibSelQ,
        ], orElse: [
          txDiv5Q < txDiv5Q + 1,
        ]),
      ]),

      Case(txStateQ, [
        CaseItem(Const(_txIdle, width: 3), [
          txRdAddrTxQ < 0,
          txIdxQ < 0,
          If(txStartTrigger, then: [
            txLenLatchQ < txFrameLenQ,
            txStateQ < Const(_txPreamble, width: 3),
            txCrcQ < Const(0xFFFFFFFF, width: 32),
            txDiv5Q < 0,
            txNibSelQ < 0,
          ]),
        ]),
        CaseItem(Const(_txPreamble, width: 3), [
          If(byteTick, then: [
            If(txIdxQ.eq(Const(7, width: 11)), then: [
              txWordQ < txRam.rdData,
              txRdAddrTxQ < Const(1, width: 10),
              txIdxQ < 0,
              txStateQ < Const(_txPayload, width: 3),
            ], orElse: [
              txIdxQ < txIdxQ + 1,
            ]),
          ]),
        ]),
        CaseItem(Const(_txPayload, width: 3), [
          If(byteTick, then: [
            txCrcQ < txNextCrc,
            If(txIdxQ[0], then: [
              txWordQ < txRam.rdData,
              txRdAddrTxQ < txRdAddrTxQ + Const(1, width: 10),
            ]),
            If((txIdxQ + Const(1, width: 11)).eq(txLenLatchQ), then: [
              If(txLenLatchQ.lt(Const(60, width: 11)), then: [
                txIdxQ < txIdxQ + 1,
                txStateQ < Const(_txPad, width: 3),
              ], orElse: [
                txIdxQ < 0,
                txStateQ < Const(_txFcs, width: 3),
              ]),
            ], orElse: [
              txIdxQ < txIdxQ + 1,
            ]),
          ]),
        ]),
        CaseItem(Const(_txPad, width: 3), [
          If(byteTick, then: [
            txCrcQ < txNextCrc,
            If(txIdxQ.eq(Const(59, width: 11)), then: [
              txIdxQ < 0,
              txStateQ < Const(_txFcs, width: 3),
            ], orElse: [
              txIdxQ < txIdxQ + 1,
            ]),
          ]),
        ]),
        CaseItem(Const(_txFcs, width: 3), [
          If(byteTick, then: [
            If(txIdxQ.eq(Const(3, width: 11)), then: [
              txIdxQ < 0,
              txStateQ < Const(_txIpg, width: 3),
            ], orElse: [
              txIdxQ < txIdxQ + 1,
            ]),
          ]),
        ]),
        CaseItem(Const(_txIpg, width: 3), [
          If(byteTick, then: [
            If(txIdxQ.eq(Const(11, width: 11)), then: [
              txDoneTogTxQ < ~txDoneTogTxQ,
              txIdxQ < 0,
              txStateQ < Const(_txIdle, width: 3),
            ], orElse: [
              txIdxQ < txIdxQ + 1,
            ]),
          ]),
        ]),
      ]),
    ]);

    // -------------------------------------------------------------------------
    // clkRx Domain (eth_rx_clk: 1000BASE-T DDR + 100BASE-TX 25MHz -> rx_ram)
    // -------------------------------------------------------------------------
    final rxRstS0 = Logic(name: 'rx_rst_s0');
    final rxRstS1 = Logic(name: 'rx_rst_s1');
    final resetRx = ~rstN | rxRstS1;

    final rxEnS0 = Logic(name: 'rx_en_s0');
    final rxEnS1 = Logic(name: 'rx_en_s1');
    final rxSpdS0 = Logic(name: 'rx_spd_s0');
    final rxSpdS1 = Logic(name: 'rx_spd_s1');
    final rxPromS0 = Logic(name: 'rx_prom_s0');
    final rxPromS1 = Logic(name: 'rx_prom_s1');
    final rxRdTogS0 = Logic(name: 'rx_rd_tog_s0');
    final rxRdTogS1 = Logic(name: 'rx_rd_tog_s1');
    final rxRdTogS2 = Logic(name: 'rx_rd_tog_s2');
    final rdCommitRxQ = Logic(name: 'rd_commit_rx_q', width: 10);

    final rxStateQ = Logic(name: 'rx_state_q', width: 2);
    final rxSeenPreQ = Logic(name: 'rx_seen_pre_q');
    final rxNibPhaseQ = Logic(name: 'rx_nib_phase_q');
    final rxNibLoQ = Logic(name: 'rx_nib_lo_q', width: 4);
    final rxWrTmpQ = Logic(name: 'rx_wr_tmp_q', width: 10);
    final rxWrTmpPlus1Q = Logic(name: 'rx_wr_tmp_plus1_q', width: 10);
    final rxByteCntQ = Logic(name: 'rx_byte_cnt_q', width: 11);
    final rxFrameLenNoFcsQ = Logic(name: 'rx_frame_len_nofcs_q', width: 11);
    final rxLoByteQ = Logic(name: 'rx_lo_byte_q', width: 8);
    final rxErrQ = Logic(name: 'rx_err_q');
    final rxUniMatchQ = Logic(name: 'rx_uni_match_q');
    final rxBcastMatchQ = Logic(name: 'rx_bcast_match_q');
    final rxCrcQ = Logic(name: 'rx_crc_q', width: 32);
    final rxDivCntQ = Logic(name: 'rx_div_cnt_q', width: 5);

    final dv = rxCtlR;
    final er = rxCtlR ^ rxCtlF;
    final rxByte1000 = [rxdF, rxdR].swizzle();
    final rxByte100 = [rxdR, rxNibLoQ].swizzle();
    final rxCurByte = mux(rxSpdS1, rxByte1000, rxByte100);
    final rxByteValid = mux(rxSpdS1, dv, dv & rxNibPhaseQ);

    final sfd1000 = rxSeenPreQ & dv & (~er) & rxByte1000.eq(Const(0xD5, width: 8));
    final sfd100 = rxSeenPreQ & dv & rxdR.eq(Const(0xD, width: 4));
    final sfdHit = mux(rxSpdS1, sfd1000, sfd100);
    final preByteHit = mux(
      rxSpdS1,
      dv & (~er) & rxByte1000.eq(Const(0x55, width: 8)),
      dv & rxdR.eq(Const(0x5, width: 4)),
    );

    // Expected MAC bytes (captured safely in clkRx on frame start)
    final macB0 = mac0Q.slice(7, 0);
    final macB1 = mac0Q.slice(15, 8);
    final macB2 = mac1Q.slice(7, 0);
    final macB3 = mac1Q.slice(15, 8);
    final macB4 = mac2Q.slice(7, 0);
    final macB5 = mac2Q.slice(15, 8);

    final expectedMacByte = mux(
      rxByteCntQ.eq(Const(0, width: 11)),
      macB0,
      mux(
        rxByteCntQ.eq(Const(1, width: 11)),
        macB1,
        mux(
          rxByteCntQ.eq(Const(2, width: 11)),
          macB2,
          mux(
            rxByteCntQ.eq(Const(3, width: 11)),
            macB3,
            mux(
              rxByteCntQ.eq(Const(4, width: 11)),
              macB4,
              macB5,
            ),
          ),
        ),
      ),
    );

    final rxCrcOk = rxCrcQ.eq(Const(0xDEBB20E3, width: 32));
    final rxMacOk = rxUniMatchQ | rxBcastMatchQ | rxPromS1;
    // Zero-carry-chain >= 18 check (<= 1518 is enforced by _rxDrop at 1518).
    final rxLenOk = rxByteCntQ.slice(10, 5).neq(Const(0, width: 6)) |
        (rxByteCntQ[4] & rxByteCntQ.slice(3, 1).neq(Const(0, width: 3)));
    final rxCommitOk = (~rxErrQ) & rxCrcOk & rxMacOk & rxLenOk;

    final rxRingFullAtWrite = rxWrTmpPlus1Q.eq(rdCommitRxQ);
    // Speculatively write trailing odd byte on ~dv (un-committed frames never advance rxWrCommitQ).
    final rxWritingOddFinish = rxStateQ.eq(Const(_rxData, width: 2)) &
        (~dv) &
        rxByteCntQ[0] &
        (~rxRingFullAtWrite);
    final rxWritingEvenByte = rxStateQ.eq(Const(_rxData, width: 2)) &
        rxByteValid &
        rxByteCntQ[0] &
        (~rxRingFullAtWrite);
    final rxWritingHeader = rxStateQ.eq(Const(_rxCommit, width: 2));

    rxRamWrEnRx <= rxWritingHeader | rxWritingOddFinish | rxWritingEvenByte;
    rxRamWrAddrRx <= mux(rxWritingHeader, rxWrCommitQ, rxWrTmpQ);
    rxRamWrDataRx <= mux(
      rxWritingHeader,
      rxFrameLenNoFcsQ.zeroExtend(16),
      [mux(dv, rxCurByte, Const(0, width: 8)), rxLoByteQ].swizzle(),
    );

    // Reset & heartbeat on raw clkRx (hb continues running whenever PHY RX clk is alive)
    Sequential(clkRx, reset: resetSys, resetValues: {
      rxRstS0: 0,
      rxRstS1: 0,
      rxDivCntQ: 0,
    }, [
      rxRstS0 < ~softRstCntQ.eq(Const(0, width: 2)),
      rxRstS1 < rxRstS0,
      rxDivCntQ < rxDivCntQ + 1,
    ]);
    rxHbRxQ <= rxDivCntQ[4];

    Sequential(clkRx, reset: resetRx, resetValues: {
      rxEnS0: 1,
      rxEnS1: 1,
      rxSpdS0: 1,
      rxSpdS1: 1,
      rxPromS0: 0,
      rxPromS1: 0,
      rxRdTogS0: 0,
      rxRdTogS1: 0,
      rxRdTogS2: 0,
      rdCommitRxQ: 0,
      rxWrCommitQ: 0,
      rxWrTogQ: 0,
      rxOvfTogRxQ: 0,
      rxStateQ: _rxIdle,
      rxSeenPreQ: 0,
      rxNibPhaseQ: 0,
      rxNibLoQ: 0,
      rxWrTmpQ: 1,
      rxWrTmpPlus1Q: 2,
      rxByteCntQ: 0,
      rxFrameLenNoFcsQ: 0,
      rxLoByteQ: 0,
      rxErrQ: 0,
      rxUniMatchQ: 1,
      rxBcastMatchQ: 1,
      rxCrcQ: Const(0xFFFFFFFF, width: 32),
    }, [
      rxEnS0 < macEnQ,
      rxEnS1 < rxEnS0,
      rxSpdS0 < speed1000Q,
      rxSpdS1 < rxSpdS0,
      rxPromS0 < promiscQ,
      rxPromS1 < rxPromS0,

      // Sync consumer rdCommit pointer from clkSys
      rxRdTogS0 < rdCommitTogQ,
      rxRdTogS1 < rxRdTogS0,
      rxRdTogS2 < rxRdTogS1,
      If(rxRdTogS1 ^ rxRdTogS2, then: [
        rdCommitRxQ < rdCommitSysQ,
      ]),

      Case(rxStateQ, [
        CaseItem(Const(_rxIdle, width: 2), [
          rxNibPhaseQ < 0,
          rxErrQ < 0,
          rxByteCntQ < 0,
          rxUniMatchQ < 1,
          rxBcastMatchQ < 1,
          rxCrcQ < Const(0xFFFFFFFF, width: 32),
          If(~rxEnS1 | (~dv), then: [
            rxSeenPreQ < 0,
          ], orElse: [
            If(sfdHit, then: [
              rxSeenPreQ < 0,
              If((rxWrCommitQ + Const(1, width: 10)).eq(rdCommitRxQ), then: [
                rxOvfTogRxQ < ~rxOvfTogRxQ,
                rxStateQ < Const(_rxDrop, width: 2),
              ], orElse: [
                rxWrTmpQ < rxWrCommitQ + Const(1, width: 10),
                rxWrTmpPlus1Q < rxWrCommitQ + Const(2, width: 10),
                rxStateQ < Const(_rxData, width: 2),
              ]),
            ], orElse: [
              If(preByteHit, then: [
                rxSeenPreQ < 1,
              ]),
            ]),
          ]),
        ]),

        CaseItem(Const(_rxData, width: 2), [
          If(~dv, then: [
            rxFrameLenNoFcsQ < rxByteCntQ - Const(4, width: 11),
            If(rxCommitOk, then: [
              If(rxByteCntQ[0] & rxRingFullAtWrite, then: [
                rxOvfTogRxQ < ~rxOvfTogRxQ,
                rxStateQ < Const(_rxIdle, width: 2),
              ], orElse: [
                rxStateQ < Const(_rxCommit, width: 2),
              ]),
            ], orElse: [
              rxStateQ < Const(_rxIdle, width: 2),
            ]),
          ], orElse: [
            If(er, then: [
              rxErrQ < 1,
            ]),
            If(~rxSpdS1, then: [
              If(~rxNibPhaseQ, then: [
                rxNibLoQ < rxdR,
                rxNibPhaseQ < 1,
              ], orElse: [
                rxNibPhaseQ < 0,
              ]),
            ]),
            If(rxByteValid, then: [
              If(rxByteCntQ.eq(Const(1518, width: 11)), then: [
                rxStateQ < Const(_rxDrop, width: 2),
              ], orElse: [
                rxCrcQ < nextCrc32Byte(rxCrcQ, rxCurByte),
                If(rxByteCntQ.lt(Const(6, width: 11)), then: [
                  If(rxCurByte.neq(expectedMacByte), then: [
                    rxUniMatchQ < 0,
                  ]),
                  If(rxCurByte.neq(Const(0xFF, width: 8)), then: [
                    rxBcastMatchQ < 0,
                  ]),
                ]),
                If(~rxByteCntQ[0], then: [
                  rxLoByteQ < rxCurByte,
                  rxByteCntQ < rxByteCntQ + 1,
                ], orElse: [
                  If(rxRingFullAtWrite, then: [
                    rxOvfTogRxQ < ~rxOvfTogRxQ,
                    rxStateQ < Const(_rxDrop, width: 2),
                  ], orElse: [
                    rxWrTmpQ < rxWrTmpPlus1Q,
                    rxWrTmpPlus1Q < rxWrTmpPlus1Q + Const(1, width: 10),
                    rxByteCntQ < rxByteCntQ + 1,
                  ]),
                ]),
              ]),
            ]),
          ]),
        ]),

        CaseItem(Const(_rxCommit, width: 2), [
          // Header word was written during this cycle at rxWrCommitQ
          rxWrCommitQ < rxWrCommitQ +
              Const(1, width: 10) +
              (([Const(0), rxFrameLenNoFcsQ].swizzle() + Const(1, width: 12))
                  .slice(10, 1)),
          rxWrTogQ < ~rxWrTogQ,
          rxStateQ < Const(_rxIdle, width: 2),
        ]),

        CaseItem(Const(_rxDrop, width: 2), [
          If(~dv, then: [
            rxStateQ < Const(_rxIdle, width: 2),
          ]),
        ]),
      ]),
    ]);
  }

  Logic get mmioRdataReg => output('mmio_rdata_reg');
  Logic get txcD0 => output('txc_d0');
  Logic get txcD1 => output('txc_d1');
  Logic get txCtlR => output('tx_ctl_r');
  Logic get txCtlF => output('tx_ctl_f');
  Logic get txdR => output('txd_r');
  Logic get txdF => output('txd_f');
  Logic get mdcOut => output('mdc_out');
  Logic get mdioOut => output('mdio_out');
  Logic get mdioOe => output('mdio_oe');
}
