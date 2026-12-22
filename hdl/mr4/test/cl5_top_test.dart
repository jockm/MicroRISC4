// ==============================================================================
// FILE: hdl/mr4/test/cl5_top_test.dart
// Colorlight 5A-75B rev 8.0 (`Cl5Top`) Boot, UART I/O & Multi-Core Tests
// ==============================================================================

import 'dart:async';
import 'dart:io';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import 'package:microrisc4_rohd/cl5_top.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'sdram_controller_test.dart';

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  group('Cl5Top Colorlight 5A-75B rev 8.0', () {
    test('computeUartDivisor produces 4x-aligned divisors with <0.2% error',
        () {
      final expected = {
        48: 416,
        60: 520,
        72: 624,
        84: 728,
        96: 832,
      };
      for (final entry in expected.entries) {
        final div = Cl5Top.computeUartDivisor(entry.key, 115200);
        expect(div, equals(entry.value));
        expect(div % 4, equals(0));
        final actualBaud = (entry.key * 1000000) / div;
        final relErr = (actualBaud - 115200).abs() / 115200.0;
        expect(relErr, lessThan(0.002));
      }
      expect(Cl5Top.computeUartDivisor(48, 3000000), equals(16));
    });

    test('Single-core Cl5Top boots monitor.asm via POR and handles UART RX/TX',
        () async {
      final hexFile = File('system_image.hex');
      expect(
        hexFile.existsSync(),
        isTrue,
        reason: 'system_image.hex must exist (assembled by make test-rohd)',
      );

      final clk25 = SimpleClockGenerator(10).clk;
      final uartRxd = Logic(name: 'uart_rxd');
      uartRxd.put(1); // UART idle high

      const divisor = 8; // 8 cycles/bit in simulation (4x RX oversampling = 2)
      final top = Cl5Top(
        clk25mhz: clk25,
        uartRxd: uartRxd,
        config: const CpuConfig(
          coreId: 0,
          enableCpuid: false,
          enableUart: true,
          enableCrossTraps: false,
          enableMathAccel: false,
          trapTableBase: 0x0100,
          memWords: 32768,
        ),
        clkFreqMhz: 48,
        uartDivisorOverride: divisor,
        resetHoldBits: 2,
        initHexFile: 'system_image.hex',
      );
      await top.build();

      // Verify exact 3-pin top-level interface matching cl5_v8.lpf
      expect(top.inputs.keys.toSet(), equals({'clk_25mhz', 'uart_rxd'}));
      expect(top.outputs.keys.toSet(), equals({'uart_txd'}));

      // UART TX decoder sampling uart_txd on every clk25 posedge
      final txBuf = StringBuffer();
      var rxState = 0; // 0=idle, 1=start, 2..9=data bits, 10=stop
      var rxWait = 0;
      var rxByte = 0;

      // Host->FPGA UART TX queue for sending "e 0100\r" once prompt arrives
      final hostQueue = <int>[];
      var hostSentCmd = false;
      var hostBitIdx = -1; // -1=idle, 0=start, 1..8=data, 9=stop
      var hostWait = 0;
      var hostInterCharGap = 0;
      var hostCurByte = 0;

      var cycles = 0;
      const maxCycles = 120000;

      clk25.posedge.listen((_) {
        cycles++;

        // 1) Decode FPGA uart_txd
        final txBit = top.uartTxd.value.isValid ? top.uartTxd.value.toInt() : 1;
        if (rxState == 0) {
          if (txBit == 0) {
            // Start bit detected; sample center of bit 0 at 1.5 * divisor
            rxState = 1;
            rxWait = divisor + (divisor ~/ 2) - 1;
            rxByte = 0;
          }
        } else if (rxWait > 0) {
          rxWait--;
        } else if (rxState >= 1 && rxState <= 8) {
          rxByte |= (txBit << (rxState - 1));
          rxState++;
          rxWait = divisor - 1;
        } else {
          // Stop bit
          if (txBit == 1) {
            txBuf.writeCharCode(rxByte);
          }
          rxState = 0;
        }

        // Once the real monitor prompt "\n> " appears (not "<addr> " in banner),
        // queue "e 0100\r".
        final current = txBuf.toString();
        if (!hostSentCmd && current.contains('\n> ')) {
          hostSentCmd = true;
          hostQueue.addAll('e 0100\r'.codeUnits);
          hostInterCharGap = 100;
        }

        // 2) Drive FPGA uart_rxd from hostQueue with inter-character spacing so
        // polled monitor.asm has time to echo each character between bytes.
        if (hostBitIdx < 0) {
          if (hostInterCharGap > 0) {
            hostInterCharGap--;
            uartRxd.put(1);
          } else if (hostQueue.isNotEmpty) {
            hostCurByte = hostQueue.removeAt(0);
            hostBitIdx = 0;
            hostWait = divisor - 1;
            uartRxd.put(0); // Start bit
          } else {
            uartRxd.put(1);
          }
        } else if (hostWait > 0) {
          hostWait--;
        } else {
          hostBitIdx++;
          if (hostBitIdx >= 1 && hostBitIdx <= 8) {
            uartRxd.put((hostCurByte >> (hostBitIdx - 1)) & 1);
            hostWait = divisor - 1;
          } else if (hostBitIdx == 9) {
            uartRxd.put(1); // Stop bit
            hostWait = divisor - 1;
          } else {
            hostBitIdx = -1;
            hostInterCharGap = 400;
            uartRxd.put(1);
          }
        }

        // Stop as soon as the monitor prints the examine output for 0100
        if (hostSentCmd && current.contains('0100:')) {
          Simulator.endSimulation();
        } else if (cycles >= maxCycles) {
          Simulator.endSimulation();
        }
      });

      await Simulator.run();

      final output = txBuf.toString();
      expect(
        output,
        contains('MicroRISC4'),
        reason: 'Expected monitor welcome banner over uart_txd, got:\n$output',
      );
      expect(
        output,
        contains('0100:'),
        reason:
            'Expected monitor examine dump after RX "e 0100\\r", got:\n$output',
      );
    });

    test('Multi-core Cl5Top (nocCores=2) builds and synthesizes cleanly',
        () async {
      final clk25 = Logic(name: 'clk_25mhz');
      final uartRxd = Logic(name: 'uart_rxd');

      final top = Cl5Top(
        clk25mhz: clk25,
        uartRxd: uartRxd,
        config: const CpuConfig(
          coreId: 0,
          enableCpuid: true,
          enableUart: true,
          enableCrossTraps: true,
          enableMathAccel: false,
          trapTableBase: 0x0100,
          memWords: 2048,
          nocChannels: 1,
          nocFifoDepth: 16,
        ),
        nocCores: 2,
        workerMemWords: 2048,
        clkFreqMhz: 48,
        uartBaud: 115200,
        resetHoldBits: 2,
        initHexFile: null,
      );
      await top.build();

      expect(top.cores.length, equals(2));
      expect(top.uartDivisor, equals(416));
      expect(top.inputs.keys.toSet(), equals({'clk_25mhz', 'uart_rxd'}));
      expect(top.outputs.keys.toSet(), equals({'uart_txd'}));

      final sv = top.dumpSystemVerilog();
      expect(sv, contains('module Cl5Top'));
      expect(sv, contains('cl5_noc_fabric'));
      expect(sv, contains('uart_txd'));
      expect(sv, contains('uart_rxd'));
    });

    test(
        'Multi-core Cl5Top with M12L64322A SDRAM cache gives every core its own 64K-word slice',
        () async {
      int ldReg(int rr, int rl) => (0x0 << 4) | (rr << 2) | rl;
      int peek(int rr, int rl) => (0x2 << 4) | (rr << 2) | rl;
      int poke(int rr, int rl) => (0x3 << 4) | (rr << 2) | rl;
      int jmp(int rl) => (0xF << 4) | (0x0 << 2) | rl;
      int push8(int rl, int imm8) =>
          ((imm8 & 0xFF) << 8) | (0xF << 4) | (0x2 << 2) | rl;
      int pack(int b0, int b1) => ((b1 & 0xFF) << 8) | (b0 & 0xFF);
      List<int> load16(int reg, int val) => [
            push8(reg, (val >> 8) & 0xFF),
            push8(reg, val & 0xFF),
          ];

      Map<int, int> makeCoreProg(int pattern) {
        final m = <int, int>{};
        var a = 0x0100;
        void emit(List<int> words) {
          for (final w in words) {
            m[a++] = w;
          }
        }

        // Write pattern to SDRAM 0x4000, evict via 0x8000 (forcing real burst writeback),
        // read back 0x4000 from M12L64322A -> local BRAM 0x0200, then spin.
        emit(load16(2, 0x4000));
        emit(load16(0, pattern));
        emit([pack(poke(2, 0), ldReg(0, 0))]);
        emit(load16(2, 0x8000));
        emit(load16(0, pattern ^ 0x00FF));
        emit([pack(poke(2, 0), ldReg(0, 0))]);
        emit(load16(2, 0x4000));
        emit([pack(peek(1, 2), ldReg(0, 0))]);
        emit(load16(2, 0x0200));
        emit([pack(poke(2, 1), ldReg(0, 0))]);
        final spin = a;
        emit(load16(2, spin));
        emit([pack(jmp(2), ldReg(0, 0))]);
        return m;
      }

      final clk25 = SimpleClockGenerator(10).clk;
      final uartRxd = Logic(name: 'uart_rxd');
      final sdramD = LogicNet(name: 'sdram_d', width: 16);
      uartRxd.put(1);

      final top = Cl5Top(
        clk25mhz: clk25,
        uartRxd: uartRxd,
        sdramD: sdramD,
        config: const CpuConfig(
          coreId: 0,
          enableCpuid: true,
          enableUart: true,
          enableCrossTraps: true,
          enableSdramCache: true,
          cacheLines: 32,
          cacheLineWords: 8,
          trapTableBase: 0x0100,
          memWords: 2048,
          nocChannels: 1,
          nocFifoDepth: 16,
        ),
        nocCores: 4,
        workerMemWords: 2048,
        clkFreqMhz: 48,
        uartBaud: 115200,
        resetHoldBits: 2,
        sdramInitWaitCycles: 6,
        sdramRefreshCycles: 250,
        initHexFile: null,
        initialMemory: makeCoreProg(0xAAAA),
        workerInitialMemories: [
          makeCoreProg(0xBBBB),
          makeCoreProg(0xCCCC),
          makeCoreProg(0xDDDD),
        ],
      );
      await top.build();

      // Verify exact Colorlight 5A-75B rev 8.0 SDRAM port set (11-bit A, no CS#/CKE/DQM)
      expect(top.hasSdram, isTrue);
      expect(top.cores.length, equals(4));
      for (final c in top.cores) {
        expect(c.config.enableSdramCache, isTrue);
      }
      expect(
        top.outputs.keys.toSet(),
        equals({
          'uart_txd',
          'sdram_clk',
          'sdram_rasn',
          'sdram_casn',
          'sdram_wen',
          'sdram_ba',
          'sdram_a',
        }),
      );
      expect(top.sdramA.width, equals(11));
      expect(top.sdramBa.width, equals(2));
      expect(top.sdramDNet!.width, equals(16));

      // Attach pin-level M12L64322A (rowBits=11, colBits=8, CS#=GND) behavioral model
      final sdramModel = JedecSdramSimModel(rowBits: 11, colBits: 8)
        ..attachPins(
          clk: top.cpu.input('clk'),
          csN: null,
          rasN: top.sdramRasn,
          casN: top.sdramCasn,
          weN: top.sdramWen,
          ba: top.sdramBa,
          a: top.sdramA,
          dqOut: top.sdramDqOutDebug!,
          dqOe: top.sdramDqOeDebug!,
          sdramDNet: sdramD,
        );

      Simulator.setMaxSimTime(60000);
      unawaited(Simulator.run());
      try {
        Future<void> step() async {
          await clk25.nextPosedge;
          await clk25.nextNegedge;
        }

        var allDone = false;
        for (var cyc = 0; cyc < 3000; cyc++) {
          if (top.cores[0].ram.mem[0x0200] == 0xAAAA &&
              top.cores[1].ram.mem[0x0200] == 0xBBBB &&
              top.cores[2].ram.mem[0x0200] == 0xCCCC &&
              top.cores[3].ram.mem[0x0200] == 0xDDDD) {
            allDone = true;
            break;
          }
          await step();
        }

        expect(sdramModel.initRefreshCount, equals(8));
        expect(sdramModel.lmrSeen, isTrue);
        expect(sdramModel.lmrVal, equals(0x23)); // CL=2, BL=8
        expect(
          allDone,
          isTrue,
          reason:
              'c0=0x${top.cores[0].ram.mem[0x0200].toRadixString(16)}, '
              'c1=0x${top.cores[1].ram.mem[0x0200].toRadixString(16)}, '
              'c2=0x${top.cores[2].ram.mem[0x0200].toRadixString(16)}, '
              'c3=0x${top.cores[3].ram.mem[0x0200].toRadixString(16)}',
        );
        // Verify physical M12L64322A slices {coreId[4:0], addr[15:0]} did not collide!
        expect(sdramModel.mem[0x004000], equals(0xAAAA));
        expect(sdramModel.mem[0x014000], equals(0xBBBB));
        expect(sdramModel.mem[0x024000], equals(0xCCCC));
        expect(sdramModel.mem[0x034000], equals(0xDDDD));
      } finally {
        await Simulator.endSimulation();
      }

      final sv = top.dumpSystemVerilog();
      expect(sv, contains('cl5_sdram_cluster'));
      expect(sv, contains('output logic [10:0] sdram_a'));
      expect(sv, contains('inout wire [15:0] sdram_d'));
    });
  });
}
