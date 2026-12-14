// ==============================================================================
// FILE: hdl/mr4/test/rgmii_eth_mac_test.dart
// Phase 5 Track S.7a: RGMII 1000M/100M Ethernet MAC, MDIO & Cl5Top Integration Tests
// ==============================================================================

import 'dart:async';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import 'package:microrisc4_rohd/cl5_top.dart';
import 'package:microrisc4_rohd/constants.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/rgmii_eth_mac.dart';

/// Reference software IEEE 802.3 CRC-32 matching EthMacCore.nextCrc32Byte.
int swEthernetCrc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    var b = byte & 0xFF;
    for (var i = 0; i < 8; i++) {
      final lsb = (crc ^ b) & 1;
      crc = (crc >>> 1) ^ (lsb != 0 ? 0xEDB88320 : 0);
      b >>>= 1;
    }
  }
  return (~crc) & 0xFFFFFFFF;
}

/// Minimal MicroRISC4 16-bit encoder for inline Cl5Top CPU integration test.
class _Mr4MiniAsm {
  final Map<int, int> mem = {};
  final Map<String, int> labels = {};
  final List<void Function()> fixups = [];
  int addr = 0x0100;
  int slot = 0;

  void org(int a) {
    align();
    addr = a & 0xFFFF;
  }

  void align() {
    if (slot == 1) {
      emitByte(0x00);
    }
  }

  void label(String name) {
    align();
    labels[name] = addr;
  }

  void emitByte(int b) {
    final prev = mem[addr] ?? 0;
    if (slot == 0) {
      mem[addr] = (prev & 0xFF00) | (b & 0xFF);
      slot = 1;
    } else {
      mem[addr] = (prev & 0x00FF) | ((b & 0xFF) << 8);
      addr++;
      slot = 0;
    }
  }

  void push8(int reg, int imm8) {
    align();
    emitByte(0xF8 | (reg & 3));
    emitByte(imm8 & 0xFF);
  }

  void load16(int reg, int val) {
    push8(reg, (val >> 8) & 0xFF);
    push8(reg, val & 0xFF);
  }

  void load16Label(int reg, String target) {
    align();
    final a = addr;
    push8(reg, 0);
    push8(reg, 0);
    fixups.add(() {
      final t = labels[target]!;
      mem[a] = 0xF8 | (reg & 3) | (((t >> 8) & 0xFF) << 8);
      mem[a + 1] = 0xF8 | (reg & 3) | ((t & 0xFF) << 8);
    });
  }

  void ldReg(int dst, int src) => emitByte(0x00 | ((dst & 3) << 2) | (src & 3));
  void ldImm4(int imm4) => emitByte(0x10 | (imm4 & 0xF));
  void ldPeek(int dst, int src) => emitByte(0x20 | ((dst & 3) << 2) | (src & 3));
  void ldPoke(int dst, int src) => emitByte(0x30 | ((dst & 3) << 2) | (src & 3));
  void add(int dst, int src) => emitByte(0x60 | ((dst & 3) << 2) | (src & 3));
  void and_(int dst, int src) => emitByte(0xA0 | ((dst & 3) << 2) | (src & 3));
  void inc(int reg) => emitByte(0xC8 | (reg & 3));
  void dec(int reg) => emitByte(0xCC | (reg & 3));
  void jmpZ(int rTarget, int rCond) =>
      emitByte(0xD0 | ((rTarget & 3) << 2) | (rCond & 3));
  void jmp(int reg) => emitByte(0xF0 | (reg & 3));

  Map<int, int> finish() {
    align();
    for (final fn in fixups) {
      fn();
    }
    return mem;
  }
}

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  group('EthMacCore + Ecp5RgmiiPads (Track S.7a)', () {
    test('IEEE 802.3 CRC-32 matches known 60-byte ARP Ethernet test vector', () {
      // Standard 60-byte ARP request frame (broadcast dst, 02:4d:52:34:00:01 src)
      final frame = <int>[
        0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
        0x02, 0x4D, 0x52, 0x34, 0x00, 0x01,
        0x08, 0x06,
        ...List<int>.filled(46, 0x00),
      ];
      expect(swEthernetCrc32(frame), equals(0xD604ABDB));
    });

    test(
        '1000BASE-T RGMII DDR loopback: short frame padding, FCS check, corrupt FCS drop, MAC filter & multi-frame pop',
        () async {
      final clkSys = SimpleClockGenerator(14).clk; // ~71 MHz
      final clk125 = SimpleClockGenerator(8).clk; // 125 MHz
      final rstN = Logic(name: 'rst_n');
      final mmioAddr = Logic(name: 'mmio_addr', width: 16);
      final mmioWdata = Logic(name: 'mmio_wdata', width: 16);
      final mmioWe = Logic(name: 'mmio_we');
      final mmioRe = Logic(name: 'mmio_re');
      final mdioIn = Logic(name: 'mdio_in');

      // Loop TX pads directly back to RX pads via a small RGMII phase/hold wire
      final loopbackRxClk = Logic(name: 'eth_rx_clk_lb');
      final loopbackRxCtl = Logic(name: 'eth_rx_ctl_lb');
      final loopbackRxd = Logic(name: 'eth_rxd_lb', width: 4);
      final rxCtlR = Logic(name: 'rx_ctl_r');
      final rxCtlF = Logic(name: 'rx_ctl_f');
      final rxdR = Logic(name: 'rxd_r', width: 4);
      final rxdF = Logic(name: 'rxd_f', width: 4);

      rstN.put(0);
      mmioAddr.put(0);
      mmioWdata.put(0);
      mmioWe.put(0);
      mmioRe.put(0);
      mdioIn.put(1);

      final mac = EthMacCore(
        clkSys: clkSys,
        rstN: rstN,
        clkTx: clk125,
        clkRx: loopbackRxClk,
        mmioAddr: mmioAddr,
        mmioWdata: mmioWdata,
        mmioWe: mmioWe,
        mmioRe: mmioRe,
        rxCtlR: rxCtlR,
        rxCtlF: rxCtlF,
        rxdR: rxdR,
        rxdF: rxdF,
        mdioIn: mdioIn,
      );

      final pads = Ecp5RgmiiPads(
        clkTx: clk125,
        ethRxClk: loopbackRxClk,
        ethRxCtl: loopbackRxCtl,
        ethRxd: loopbackRxd,
        txcD0: mac.txcD0,
        txcD1: mac.txcD1,
        txCtlR: mac.txCtlR,
        txCtlF: mac.txCtlF,
        txdR: mac.txdR,
        txdF: mac.txdF,
      );

      // Phase-delay RGMII RX clock slightly (+2 ticks) vs TX data for clean DDR capture
      var injectFcsFlip = false;
      var activeEdges = 0;
      loopbackRxClk.put(0);
      loopbackRxCtl.put(0);
      loopbackRxd.put(0);

      pads.ethTxClk.changed.listen((_) {
        final v = pads.ethTxClk.value;
        if (v.isValid) {
          Simulator.registerAction(
            Simulator.time + 2,
            () => loopbackRxClk.put(v),
          );
        }
      });
      pads.ethTxCtl.changed.listen((_) {
        final ctl = pads.ethTxCtl.value;
        if (ctl.isValid) {
          loopbackRxCtl.put(ctl);
          if (!ctl.toBool()) {
            activeEdges = 0;
          }
        }
      });
      pads.ethTxd.changed.listen((_) {
        if (!pads.ethTxd.value.isValid) return;
        final v = pads.ethTxd.value.toInt();
        final ctlValid =
            pads.ethTxCtl.value.isValid && pads.ethTxCtl.value.toBool();
        if (ctlValid) activeEdges++;
        final flip = injectFcsFlip && ctlValid && activeEdges >= 20;
        loopbackRxd.put(flip ? (v ^ 0x1) : v);
      });

      rxCtlR <= pads.rxCtlR;
      rxCtlF <= pads.rxCtlF;
      rxdR <= pads.rxdR;
      rxdF <= pads.rxdF;

      await mac.build();
      await pads.build();

      Future<void> sysWrite(int addr, int val) async {
        mmioAddr.put(addr);
        mmioWdata.put(val & 0xFFFF);
        mmioWe.put(1);
        mmioRe.put(0);
        await clkSys.nextPosedge;
        mmioWe.put(0);
        await clkSys.nextPosedge;
      }

      Future<int> sysRead(int addr) async {
        mmioAddr.put(addr);
        mmioWe.put(0);
        mmioRe.put(1);
        await clkSys.nextPosedge;
        mmioRe.put(0);
        await clkSys.nextPosedge; // Registered mmioRdataReg output
        return mac.mmioRdataReg.value.toInt();
      }

      Future<void> sendFrame(List<int> bytes) async {
        while ((await sysRead(MicroRISC4Constants.addrEthCtrlStat) & 0x10) != 0) {
          await clkSys.nextPosedge;
        }
        for (var i = 0; i < bytes.length; i += 2) {
          final lo = bytes[i] & 0xFF;
          final hi = (i + 1 < bytes.length) ? (bytes[i + 1] & 0xFF) : 0;
          await sysWrite(MicroRISC4Constants.addrEthData, lo | (hi << 8));
        }
        await sysWrite(MicroRISC4Constants.addrEthTxLen, bytes.length);
      }

      Future<List<int>> recvFrame({int maxWait = 400}) async {
        for (var t = 0; t < maxWait; t++) {
          if ((await sysRead(MicroRISC4Constants.addrEthCtrlStat) & 0x01) != 0) {
            final len = await sysRead(MicroRISC4Constants.addrEthRxLen);
            final words = (len + 1) >> 1;
            final out = <int>[];
            for (var w = 0; w < words; w++) {
              final word = await sysRead(MicroRISC4Constants.addrEthData);
              out.add(word & 0xFF);
              if (out.length < len) out.add((word >> 8) & 0xFF);
            }
            return out;
          }
          await clkSys.nextPosedge;
        }
        fail('Timed out waiting for RX frame');
      }

      unawaited(Simulator.run());
      try {
        expect(pads.ethRstN.value.toInt(), equals(1),
            reason: 'PHYRstB must stay deasserted on Colorlight V8.0');

        for (var i = 0; i < 6; i++) {
          await clkSys.nextPosedge;
        }
        rstN.put(1);
        for (var i = 0; i < 12; i++) {
          await clkSys.nextPosedge;
        }

        // Check MDIO bit-bang control register readback
        await sysWrite(MicroRISC4Constants.addrEthMdio, 0x0007); // oe=1, o=1, mdc=1
        final mdioVal = await sysRead(MicroRISC4Constants.addrEthMdio);
        expect(mdioVal & 0x0007, equals(0x0007));
        expect((mdioVal >> 15) & 1, equals(1));

        // 1. Short 20-byte broadcast frame -> TX pads to 60 bytes + FCS, RX strips FCS & delivers 60B
        final shortFrame = <int>[
          0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
          0x10, 0x20, 0x30, 0x40, 0x50, 0x60,
          0x08, 0x00,
          0x11, 0x22, 0x33, 0x44, 0x55, 0x66,
        ];
        await sendFrame(shortFrame);
        final rx1 = await recvFrame();
        expect(rx1.length, equals(60));
        expect(rx1.sublist(0, 20), equals(shortFrame));
        expect(rx1.sublist(20), equals(List<int>.filled(40, 0)));

        // 2. Unicast frame matching default MAC 02:4D:52:34:00:01 (64 bytes, no pad needed)
        final uniFrame = List<int>.generate(64, (i) {
          if (i < 6) return [0x02, 0x4D, 0x52, 0x34, 0x00, 0x01][i];
          return (0xA0 + i) & 0xFF;
        });
        await sendFrame(uniFrame);
        final rx2 = await recvFrame();
        expect(rx2, equals(uniFrame));

        // 3. Foreign unicast frame dropped when promisc=0
        final foreignFrame = List<int>.generate(60, (i) {
          if (i < 6) return [0xDE, 0xAD, 0xBE, 0xEF, 0xCA, 0xFE][i];
          return i;
        });
        await sendFrame(foreignFrame);
        for (var i = 0; i < 200; i++) {
          await clkSys.nextPosedge;
        }
        expect(await sysRead(MicroRISC4Constants.addrEthCtrlStat) & 0x01,
            equals(0),
            reason: 'Foreign unicast should be dropped when promisc=0');

        // 4. Enable promisc=1 -> foreign unicast accepted
        await sysWrite(MicroRISC4Constants.addrEthCtrlStat, 0x0007); // mac_en=1, spd1000=1, promisc=1
        await sendFrame(foreignFrame);
        final rx3 = await recvFrame();
        expect(rx3, equals(foreignFrame));

        // 5. Corrupt frame bit -> bad FCS must be silently dropped
        injectFcsFlip = true;
        await sendFrame(uniFrame);
        for (var i = 0; i < 200; i++) {
          await clkSys.nextPosedge;
        }
        injectFcsFlip = false;
        expect(await sysRead(MicroRISC4Constants.addrEthCtrlStat) & 0x01,
            equals(0),
            reason: 'Corrupt CRC frame must be dropped');

        // 6. Queue 2 frames back-to-back and skip first frame with 1 write to ETH_RX_LEN
        await sendFrame(shortFrame);
        for (var i = 0; i < 160; i++) {
          await clkSys.nextPosedge;
        }
        await sendFrame(uniFrame);
        for (var i = 0; i < 160; i++) {
          await clkSys.nextPosedge;
        }
        expect(await sysRead(MicroRISC4Constants.addrEthCtrlStat) & 0x01,
            equals(1));
        expect(await sysRead(MicroRISC4Constants.addrEthRxLen), equals(60));
        await sysWrite(MicroRISC4Constants.addrEthRxLen, 1); // Skip frame 1
        for (var i = 0; i < 20; i++) {
          await clkSys.nextPosedge;
        }
        final rxSkipped = await recvFrame();
        expect(rxSkipped, equals(uniFrame));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('100BASE-TX RGMII nibble-mode loopback & 25 MHz 50% duty TXC',
        () async {
      final clkSys = SimpleClockGenerator(14).clk;
      final clk125 = SimpleClockGenerator(8).clk;
      final rstN = Logic(name: 'rst_n');
      final mmioAddr = Logic(name: 'mmio_addr', width: 16);
      final mmioWdata = Logic(name: 'mmio_wdata', width: 16);
      final mmioWe = Logic(name: 'mmio_we');
      final mmioRe = Logic(name: 'mmio_re');
      final mdioIn = Logic(name: 'mdio_in');

      final lbRxClk = Logic(name: 'lb_rx_clk');
      final lbRxCtl = Logic(name: 'lb_rx_ctl');
      final lbRxd = Logic(name: 'lb_rxd', width: 4);
      final rxCtlR = Logic(name: 'rx_ctl_r');
      final rxCtlF = Logic(name: 'rx_ctl_f');
      final rxdR = Logic(name: 'rxd_r', width: 4);
      final rxdF = Logic(name: 'rxd_f', width: 4);

      rstN.put(0);
      mmioAddr.put(0);
      mmioWdata.put(0);
      mmioWe.put(0);
      mmioRe.put(0);
      mdioIn.put(1);
      lbRxClk.put(0);
      lbRxCtl.put(0);
      lbRxd.put(0);

      final mac = EthMacCore(
        clkSys: clkSys,
        rstN: rstN,
        clkTx: clk125,
        clkRx: lbRxClk,
        mmioAddr: mmioAddr,
        mmioWdata: mmioWdata,
        mmioWe: mmioWe,
        mmioRe: mmioRe,
        rxCtlR: rxCtlR,
        rxCtlF: rxCtlF,
        rxdR: rxdR,
        rxdF: rxdF,
        mdioIn: mdioIn,
      );
      final pads = Ecp5RgmiiPads(
        clkTx: clk125,
        ethRxClk: lbRxClk,
        ethRxCtl: lbRxCtl,
        ethRxd: lbRxd,
        txcD0: mac.txcD0,
        txcD1: mac.txcD1,
        txCtlR: mac.txCtlR,
        txCtlF: mac.txCtlF,
        txdR: mac.txdR,
        txdF: mac.txdF,
      );

      var txClkEdges = 0;
      pads.ethTxClk.posedge.listen((_) => txClkEdges++);
      pads.ethTxClk.changed.listen((_) {
        final v = pads.ethTxClk.value;
        if (v.isValid) {
          Simulator.registerAction(Simulator.time + 2, () => lbRxClk.put(v));
        }
      });
      pads.ethTxCtl.changed.listen((_) {
        if (pads.ethTxCtl.value.isValid) {
          lbRxCtl.put(pads.ethTxCtl.value);
        }
      });
      pads.ethTxd.changed.listen((_) {
        if (pads.ethTxd.value.isValid) {
          lbRxd.put(pads.ethTxd.value);
        }
      });

      rxCtlR <= pads.rxCtlR;
      rxCtlF <= pads.rxCtlF;
      rxdR <= pads.rxdR;
      rxdF <= pads.rxdF;

      await mac.build();
      await pads.build();

      Future<void> sysWrite(int addr, int val) async {
        mmioAddr.put(addr);
        mmioWdata.put(val & 0xFFFF);
        mmioWe.put(1);
        mmioRe.put(0);
        await clkSys.nextPosedge;
        mmioWe.put(0);
        await clkSys.nextPosedge;
      }

      Future<int> sysRead(int addr) async {
        mmioAddr.put(addr);
        mmioWe.put(0);
        mmioRe.put(1);
        await clkSys.nextPosedge;
        mmioRe.put(0);
        await clkSys.nextPosedge;
        return mac.mmioRdataReg.value.toInt();
      }

      unawaited(Simulator.run());
      try {
        for (var i = 0; i < 6; i++) {
          await clkSys.nextPosedge;
        }
        rstN.put(1);
        for (var i = 0; i < 12; i++) {
          await clkSys.nextPosedge;
        }

        // Switch to 100BASE-TX (speed_1000 = 0): mac_en=1, speed1000=0, promisc=0
        await sysWrite(MicroRISC4Constants.addrEthCtrlStat, 0x0001);
        for (var i = 0; i < 20; i++) {
          await clk125.nextPosedge;
        }

        // Verify TX clock runs at exactly 1/5th of clk125 (25 MHz)
        txClkEdges = 0;
        for (var i = 0; i < 100; i++) {
          await clk125.nextPosedge;
        }
        expect(txClkEdges, inInclusiveRange(19, 21));

        // Send & receive a 60-byte frame over 25 MHz 4-bit RGMII
        final frame100 = List<int>.generate(60, (i) {
          if (i < 6) return 0xFF; // Broadcast
          return (0x50 + i) & 0xFF;
        });
        for (var i = 0; i < frame100.length; i += 2) {
          await sysWrite(MicroRISC4Constants.addrEthData,
              frame100[i] | (frame100[i + 1] << 8));
        }
        await sysWrite(MicroRISC4Constants.addrEthTxLen, frame100.length);

        var gotRx = false;
        for (var t = 0; t < 1500; t++) {
          if ((await sysRead(MicroRISC4Constants.addrEthCtrlStat) & 0x01) != 0) {
            gotRx = true;
            break;
          }
          await clkSys.nextPosedge;
        }
        expect(gotRx, isTrue, reason: '100BASE-TX frame should arrive on RX');
        final rxLen = await sysRead(MicroRISC4Constants.addrEthRxLen);
        expect(rxLen, equals(60));
        final got = <int>[];
        for (var w = 0; w < 30; w++) {
          final word = await sysRead(MicroRISC4Constants.addrEthData);
          got.add(word & 0xFF);
          got.add((word >> 8) & 0xFF);
        }
        expect(got, equals(frame100));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test(
        'Live Cl5Top(enableEth: true) Core 0 CPU program checks CPU_CAPS.b13 and loops back Ethernet frame via MMIO',
        () async {
      // Inline firmware running on Core 0:
      //   1. Checks CPU_CAPS (0x001C) & 0x2000 != 0
      //   2. Writes 7-word (14B) broadcast frame into ETH_DATA (0x004A) & triggers TX 14B (0x004B)
      //   3. Polls ETH_CTRL_STAT (0x0048) bit 0 for RX_AVAIL
      //   4. Reads ETH_RX_LEN (0x0049 -> expect 60) and stores at 0x0400, first word at 0x0401, last caps at 0x0402
      //   5. Halts in self-loop
      final asm = _Mr4MiniAsm();
      asm.org(0x0100);
      asm.label('start');
      // Read CPU_CAPS -> [0x0402]
      asm.load16(0, MicroRISC4Constants.addrCpuCaps);
      asm.ldPeek(1, 0);
      asm.load16(2, 0x0402);
      asm.ldPoke(2, 1);

      // Write 7 words of broadcast frame -> ETH_DATA (0x004A)
      asm.load16(0, MicroRISC4Constants.addrEthData);
      asm.load16(1, 0xFFFF);
      asm.ldPoke(0, 1);
      asm.ldPoke(0, 1);
      asm.ldPoke(0, 1);
      asm.load16(1, 0x4D02);
      asm.ldPoke(0, 1);
      asm.load16(1, 0x3452);
      asm.ldPoke(0, 1);
      asm.load16(1, 0x0100);
      asm.ldPoke(0, 1);
      asm.load16(1, 0x0608); // EtherType 0x0806
      asm.ldPoke(0, 1);

      // Trigger TX length = 14
      asm.load16(2, MicroRISC4Constants.addrEthTxLen);
      asm.load16(1, 14);
      asm.ldPoke(2, 1);

      // Poll ETH_CTRL_STAT bit 0
      asm.label('poll_rx');
      asm.load16(0, MicroRISC4Constants.addrEthCtrlStat);
      asm.ldPeek(1, 0);
      asm.ldImm4(1);
      asm.and_(1, 0);
      asm.load16Label(3, 'poll_rx');
      asm.jmpZ(3, 1);

      // Read ETH_RX_LEN -> [0x0400]
      asm.load16(0, MicroRISC4Constants.addrEthRxLen);
      asm.ldPeek(1, 0);
      asm.load16(2, 0x0400);
      asm.ldPoke(2, 1);

      // Read first RX word (0xFFFF) -> [0x0401]
      asm.load16(0, MicroRISC4Constants.addrEthData);
      asm.ldPeek(1, 0);
      asm.load16(2, 0x0401);
      asm.ldPoke(2, 1);

      asm.label('done');
      asm.load16Label(0, 'done');
      asm.jmp(0);

      final initMem = asm.finish();
      initMem[0x0400] = 0;
      initMem[0x0401] = 0;
      initMem[0x0402] = 0;
      final clk25 = SimpleClockGenerator(10).clk;
      final uartRxd = Logic(name: 'uart_rxd');
      final ethRxClk = Logic(name: 'eth_rx_clk');
      final ethRxCtl = Logic(name: 'eth_rx_ctl');
      final ethRxd = Logic(name: 'eth_rxd', width: 4);
      uartRxd.put(1);
      ethRxClk.put(0);
      ethRxCtl.put(0);
      ethRxd.put(0);

      final top = Cl5Top(
        clk25mhz: clk25,
        uartRxd: uartRxd,
        ethRxClk: ethRxClk,
        ethRxCtl: ethRxCtl,
        ethRxd: ethRxd,
        config: const CpuConfig(
          coreId: 0,
          enableCpuid: false,
          enableUart: true,
          enableCrossTraps: false,
          enableEth: true,
          trapTableBase: 0x0100,
          memWords: 2048,
        ),
        clkFreqMhz: 48,
        uartDivisorOverride: 8,
        resetHoldBits: 2,
        initialMemory: initMem,
      );

      // Wire external RGMII loopback on Cl5Top ports (+2 tick clock delay)
      top.ethTxClk.changed.listen((_) {
        final v = top.ethTxClk.value;
        if (v.isValid) {
          Simulator.registerAction(Simulator.time + 2, () => ethRxClk.put(v));
        }
      });
      top.ethTxCtl.changed.listen((_) {
        if (top.ethTxCtl.value.isValid) {
          ethRxCtl.put(top.ethTxCtl.value);
        }
      });
      top.ethTxd.changed.listen((_) {
        if (top.ethTxd.value.isValid) {
          ethRxd.put(top.ethTxd.value);
        }
      });

      await top.build();
      expect(
          top.outputs.keys.toSet().containsAll(
              {'eth_tx_clk', 'eth_tx_ctl', 'eth_txd', 'eth_rst_n', 'eth_mdc'}),
          isTrue);
      expect(top.inOuts.keys.contains('eth_mdio'), isTrue);

      unawaited(Simulator.run());
      try {
        for (var i = 0; i < 1000; i++) {
          await clk25.nextPosedge;
          if (top.cpu.ram.mem[0x0400] == 60 && top.cpu.ram.mem[0x0401] == 0xFFFF) {
            break;
          }
        }
        expect(top.cpu.ram.mem[0x0402] & MicroRISC4Constants.capEth,
            equals(MicroRISC4Constants.capEth),
            reason: 'CPU_CAPS.b13 (0x2000) must be set when enableEth=true');
        expect(top.cpu.ram.mem[0x0400], equals(60),
            reason: 'Core 0 should receive padded 60-byte Ethernet frame');
        expect(top.cpu.ram.mem[0x0401], equals(0xFFFF));
        expect(top.ethRstN.value.toInt(), equals(1));
      } finally {
        await Simulator.endSimulation();
      }
    });
  });
}
