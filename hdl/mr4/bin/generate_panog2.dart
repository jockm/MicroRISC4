// ==============================================================================
// FILE: hdl/mr4/bin/generate_panog2.dart
// Phase 7 Track 7.4b: Pano Logic G2 rev C (Spartan-6 XC6SLX100-3) Core Generator
//
// Emits `mr4_panog2_core.sv` with zero ECP5 primitives, matching the ports of
// `fpga/panog2/panog2_mr4_top.v`. Convert to Verilog-2001 for ISE 14.7 with:
//   sv2v build/panog2/mr4_panog2_core.sv > build/panog2/mr4_panog2_core.v
// ==============================================================================

import 'dart:io';
import 'package:rohd/rohd.dart';
import 'package:microrisc4_rohd/constants.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/cpu_core.dart';
import 'package:microrisc4_rohd/memory_factory.dart';
import 'package:microrisc4_rohd/uart.dart';

class Mr4PanoG2Core extends Module {
  Mr4PanoG2Core({
    required Logic clk,
    required Logic rstN,
    required Logic uartRxd,
    required Logic spiMiso,
    required CpuConfig config,
    required int uartDivisor,
    String? initHexFile,
    super.name = 'mr4_panog2_core',
  }) {
    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    uartRxd = addInput('uart_rxd', uartRxd);
    spiMiso = addInput('spi_miso', spiMiso);

    final uartTxd = addOutput('uart_txd');
    final spiCsN = addOutput('spi_cs_n');
    final spiSck = addOutput('spi_sck');
    final spiMosI = addOutput('spi_mosi');

    final uartReset = ~rstN;
    final uartRxdLatch = Logic(name: 'uart_rxd_latch', width: 8);
    final uartRxValid = Logic(name: 'uart_rx_valid');
    final txBusyLatch = Logic(name: 'tx_busy_latch');

    final cpuRxData = [uartRxValid, Const(0, width: 7), uartRxdLatch].concat();
    final cpuTxStatus = [Const(0, width: 15), txBusyLatch].concat();

    final cpu = CpuCore(
      clk: clk,
      rstN: rstN,
      mmioRxData: cpuRxData,
      mmioTxStatus: cpuTxStatus,
      spiMiso: spiMiso,
      config: config,
      initHexFile: initHexFile,
      name: 'cpu0',
    );

    final rxDivisor = (uartDivisor ~/ 4) < 1 ? 1 : (uartDivisor ~/ 4);
    final rx = UartRx(
      clk: clk,
      reset: uartReset,
      serial: uartRxd,
      divisor: rxDivisor,
      name: 'uart_rx',
    );
    final tx = UartTx(
      clk: clk,
      reset: uartReset,
      data: cpu.txData,
      dataStrobe: cpu.txStrobe,
      divisor: uartDivisor,
      name: 'uart_tx',
    );

    Sequential(clk, reset: uartReset, resetValues: {
      uartRxdLatch: 0,
      uartRxValid: 0,
      txBusyLatch: 0,
    }, [
      If(rx.dataStrobe, then: [
        uartRxdLatch < rx.data,
        uartRxValid < 1,
      ], orElse: [
        If(cpu.rxPop, then: [
          uartRxValid < 0,
        ]),
      ]),
      If(cpu.txStrobe, then: [
        txBusyLatch < 1,
      ], orElse: [
        If(tx.ready, then: [
          txBusyLatch < 0,
        ]),
      ]),
    ]);

    uartTxd <= tx.serial;
    if (config.enableSpi) {
      spiCsN <= cpu.output('spi_cs_n');
      spiSck <= cpu.output('spi_sck');
      spiMosI <= cpu.output('spi_mosi');
    } else {
      spiCsN <= Const(1);
      spiSck <= Const(0);
      spiMosI <= Const(0);
    }
  }
}

void main(List<String> args) async {
  var outDir = '../../build/panog2';
  var memWords = 8192;
  var clkFreqMhz = 25;
  var baud = 1000000;
  var enableMath = false;
  var enableFpu = false;
  var enableSleep = false;
  var enableLowPower = false;
  var enableSpi = false;
  String? hexPath;

  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--out' && i + 1 < args.length) {
      outDir = args[++i];
    } else if (args[i] == '--hex' && i + 1 < args.length) {
      hexPath = args[++i];
    } else if (args[i] == '--mem-words' && i + 1 < args.length) {
      memWords = int.tryParse(args[++i]) ?? memWords;
    } else if (args[i] == '--clk-mhz' && i + 1 < args.length) {
      clkFreqMhz = int.tryParse(args[++i]) ?? clkFreqMhz;
    } else if (args[i] == '--baud' && i + 1 < args.length) {
      baud = int.tryParse(args[++i]) ?? baud;
    } else if (args[i] == '--enable-math') {
      enableMath = true;
    } else if (args[i] == '--enable-fpu') {
      enableFpu = true;
    } else if (args[i] == '--enable-sleep') {
      enableSleep = true;
    } else if (args[i] == '--enable-low-power') {
      enableLowPower = true;
    } else if (args[i] == '--enable-spi') {
      enableSpi = true;
    }
  }

  final uartDivisor = (clkFreqMhz * 1000000) ~/ baud;
  final cfg = CpuConfig(
    coreId: 0,
    enableCpuid: true,
    enableUart: true,
    enableCrossTraps: false,
    enableMathAccel: enableMath,
    enableFpu: enableFpu,
    enableSleep: enableSleep,
    enableLowPower: enableLowPower,
    enableSpi: enableSpi,
    memoryTarget: MemoryTarget.fpgaEcp5,
    memReadLatency: 2,
    clkFreqMhz: clkFreqMhz,
    trapTableBase: MicroRISC4Constants.trapTableBase,
    memWords: memWords,
  );

  final top = Mr4PanoG2Core(
    clk: Logic(name: 'clk'),
    rstN: Logic(name: 'rst_n'),
    uartRxd: Logic(name: 'uart_rxd'),
    spiMiso: Logic(name: 'spi_miso'),
    config: cfg,
    uartDivisor: uartDivisor,
    initHexFile: hexPath,
  );
  await top.build();

  final dir = Directory(outDir);
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final svPath = '${dir.path}/mr4_panog2_core.sv';
  await File(svPath).writeAsString(top.dumpSystemVerilog());
  print(
    'Generated $svPath (memWords=$memWords, clk=${clkFreqMhz}MHz, '
    'baud=$baud, uartDiv=$uartDivisor, sleep=$enableSleep, lowPower=$enableLowPower)',
  );
}
