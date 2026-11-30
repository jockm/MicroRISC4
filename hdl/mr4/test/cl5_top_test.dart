// ==============================================================================
// FILE: hdl/mr4/test/cl5_top_test.dart
// Colorlight 5A-75B rev 8.0 (`Cl5Top`) Boot, UART I/O & Multi-Core Tests
// ==============================================================================

import 'dart:io';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import 'package:microrisc4_rohd/cl5_top.dart';
import 'package:microrisc4_rohd/cpu_config.dart';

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

      final sv = top.generateSynth();
      expect(sv, contains('module Cl5Top'));
      expect(sv, contains('cl5_noc_fabric'));
      expect(sv, contains('uart_txd'));
      expect(sv, contains('uart_rxd'));
    });
  });
}
