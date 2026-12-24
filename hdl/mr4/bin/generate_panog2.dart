// ==============================================================================
// FILE: hdl/mr4/bin/generate_panog2.dart
// Phase 7 Track 7.4b/7.4c: Pano Logic G2 rev C (Spartan-6 XC6SLX100-3)
// Single-Core & Multi-Core Lean Ring NoC Cluster Generator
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
import 'package:microrisc4_rohd/noc_cache_wrapper.dart';
import 'package:microrisc4_rohd/noc_router.dart';
import 'package:microrisc4_rohd/reset_repeater.dart';
import 'package:microrisc4_rohd/uart.dart';

class Mr4PanoG2Core extends Module {
  Mr4PanoG2Core({
    required Logic clk,
    required Logic rstN,
    required Logic uartRxd,
    required Logic spiMiso,
    required CpuConfig config,
    required int uartDivisor,
    int numCores = 1,
    int workerMemWords = 4096,
    int nocFifoDepth = 16,
    String? initHexFile,
    String? workerInitHexFile,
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
    final Logic? ethRdataIn = config.enableEth
        ? addInput('eth_rdata', Logic(name: 'eth_rdata_dflt', width: 16), width: 16)
        : null;
    final Logic? ethBusAddr =
        config.enableEth ? addOutput('eth_bus_addr', width: 16) : null;
    final Logic? ethBusWdata =
        config.enableEth ? addOutput('eth_bus_wdata', width: 16) : null;
    final Logic? ethBusWe = config.enableEth ? addOutput('eth_bus_we') : null;
    final Logic? ethBusEn = config.enableEth ? addOutput('eth_bus_en') : null;

    final useNoc = numCores >= 2;
    final coreCount = useNoc ? numCores : 1;
    final uartReset = ~rstN;
    final uartRxdLatch = Logic(name: 'uart_rxd_latch', width: 8);
    final uartRxValid = Logic(name: 'uart_rx_valid');
    final txBusyLatch = Logic(name: 'tx_busy_latch');

    final cpuRxData = [uartRxValid, Const(0, width: 7), uartRxdLatch].concat();
    final cpuTxStatus = [Const(0, width: 15), txBusyLatch].concat();

    final resetTree = PerCoreResetTree.build(
      clk: clk,
      rootRstN: rstN,
      coreCount: coreCount,
      prefix: 'pano_rst',
    );

    final nocRdataPerCore =
        List.generate(coreCount, (c) => Logic(name: 'noc_rdata_$c', width: 16));
    final coreExtTrapReq =
        List.generate(coreCount, (c) => Logic(name: 'ext_trap_req_$c'));
    final mboxTrapVecConst = Const(0x0E, width: 4);

    final core0Cfg = CpuConfig(
      coreId: 0,
      enableCpuid: true,
      enableUart: true,
      enableCrossTraps: useNoc,
      enableEpc: useNoc,
      enableMathAccel: config.enableMathAccel,
      enableFpu: config.enableFpu,
      enableSleep: config.enableSleep,
      enableLowPower: config.enableLowPower,
      enableSpi: config.enableSpi,
      enableEth: config.enableEth,
      enableNoc: useNoc,
      nocChannels: 1,
      nocFifoDepth: nocFifoDepth,
      memoryTarget: MemoryTarget.fpgaEcp5,
      memReadLatency: 2,
      clkFreqMhz: config.clkFreqMhz,
      trapTableBase: config.trapTableBase,
      memWords: config.memWords,
    );

    final cores = <CpuCore>[
      CpuCore(
        clk: clk,
        rstN: resetTree.coreRstN[0],
        mmioRxData: cpuRxData,
        mmioTxStatus: cpuTxStatus,
        extTrapReq: useNoc ? coreExtTrapReq[0] : null,
        extTrapNum: useNoc ? mboxTrapVecConst : null,
        nocRdata: useNoc ? nocRdataPerCore[0] : null,
        ethRdata: ethRdataIn,
        spiMiso: spiMiso,
        config: core0Cfg,
        initHexFile: initHexFile,
        name: 'cpu0',
      ),
    ];

    for (var c = 1; c < coreCount; c++) {
      final wCfg = CpuConfig(
        coreId: c,
        enableCpuid: true,
        enableUart: false,
        enableCrossTraps: true,
        enableEpc: true,
        enableMathAccel: config.enableMathAccel,
        enableFpu: config.enableFpu,
        enableSleep: config.enableSleep,
        enableLowPower: config.enableLowPower,
        enableSpi: false,
        enableNoc: true,
        nocChannels: 1,
        nocFifoDepth: nocFifoDepth,
        memoryTarget: MemoryTarget.fpgaEcp5,
        memReadLatency: 2,
        clkFreqMhz: config.clkFreqMhz,
        trapTableBase: config.trapTableBase,
        memWords: workerMemWords,
      );
      cores.add(
        CpuCore(
          clk: clk,
          rstN: resetTree.coreRstN[c],
          extTrapReq: coreExtTrapReq[c],
          extTrapNum: mboxTrapVecConst,
          nocRdata: nocRdataPerCore[c],
          config: wCfg,
          initHexFile: workerInitHexFile,
          name: 'cpu_w$c',
        ),
      );
    }

    if (useNoc) {
      final mmioAddr = <Logic>[];
      final mmioWdata = <Logic>[];
      final mmioWe = <Logic>[];
      final mmioRe = <Logic>[];
      final netOutReady = List.generate(coreCount, (_) => Const(1));

      for (var c = 0; c < coreCount; c++) {
        final busEn = cores[c].output('port_b_en_out');
        final busWe = cores[c].output('port_b_we_out');
        final busAddr = cores[c].output('port_b_addr_out');
        final busWdata = cores[c].output('port_b_wdata_out');
        final inNocRange = busAddr.slice(15, 4).eq(Const(0x002, width: 12)) &
            busAddr.slice(3, 0).lte(Const(0xA, width: 4));
        mmioAddr.add(busAddr);
        mmioWdata.add(busWdata);
        mmioWe.add(busEn & busWe & inNocRange);
        mmioRe.add(busEn & (~busWe) & inNocRange);
      }

      final idWidth = NocRouterNi.idWidthForCores(coreCount);
      final nocFabric = NocMultiCoreCacheWrapper(
        clk: clk,
        reset: uartReset,
        perCoreReset: resetTree.coreReset,
        mmioAddr: mmioAddr,
        mmioWdata: mmioWdata,
        mmioWe: mmioWe,
        mmioRe: mmioRe,
        netOutReady: netOutReady,
        srvInjectValid: Const(0),
        srvInjectType: Const(0),
        srvInjectSrcCore: Const(0, width: idWidth),
        srvInjectDstCore: Const(0, width: idWidth),
        srvInjectPayload: Const(0, width: MicroRISC4Constants.dataWidth),
        numCores: coreCount,
        serverCoreId: 0,
        fifoDepth: nocFifoDepth,
        topology: NocTopology.ring1d,
        name: 'pano_noc_fabric',
      );

      for (var c = 0; c < coreCount; c++) {
        nocRdataPerCore[c] <= nocFabric.output('mmioRdataReg_$c');
        final mboxReq = nocFabric.output('mboxTrapReq_$c');
        final inFlightQ = Logic(name: 'mbox_inflight_$c');
        coreExtTrapReq[c] <= mboxReq & (~inFlightQ);
        Sequential(clk, reset: resetTree.coreReset[c], resetValues: {
          inFlightQ: 0,
        }, [
          If(~mboxReq, then: [
            inFlightQ < 0,
          ], orElse: [
            If(cores[c].extTrapAck, then: [
              inFlightQ < 1,
            ]),
          ]),
        ]);
      }
    }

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
      data: cores[0].txData,
      dataStrobe: cores[0].txStrobe,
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
        If(cores[0].rxPop, then: [
          uartRxValid < 0,
        ]),
      ]),
      If(cores[0].txStrobe, then: [
        txBusyLatch < 1,
      ], orElse: [
        If(tx.ready, then: [
          txBusyLatch < 0,
        ]),
      ]),
    ]);

    uartTxd <= tx.serial;
    if (config.enableEth) {
      ethBusAddr! <= cores[0].output('port_b_addr_out');
      ethBusWdata! <= cores[0].output('port_b_wdata_out');
      ethBusWe! <= cores[0].output('port_b_we_out');
      ethBusEn! <= cores[0].output('port_b_en_out');
    }
    if (config.enableSpi) {
      spiCsN <= cores[0].output('spi_cs_n');
      spiSck <= cores[0].output('spi_sck');
      spiMosI <= cores[0].output('spi_mosi');
    } else {
      spiCsN <= Const(1);
      spiSck <= Const(0);
      spiMosI <= Const(0);
    }
  }
}

void main(List<String> args) async {
  var outDir = '../../build/panog2';
  var numCores = 1;
  var memWords = 8192;
  var workerMemWords = 4096;
  var clkFreqMhz = 24;
  var baud = 1000000;
  var enableMath = false;
  var enableFpu = false;
  var enableSleep = false;
  var enableLowPower = false;
  var enableSpi = false;
  var enableEth = false;
  String? hexPath;
  String? workerHexPath;

  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--out' && i + 1 < args.length) {
      outDir = args[++i];
    } else if (args[i] == '--cores' && i + 1 < args.length) {
      numCores = int.tryParse(args[++i]) ?? numCores;
    } else if (args[i] == '--hex' && i + 1 < args.length) {
      hexPath = args[++i];
    } else if (args[i] == '--worker-hex' && i + 1 < args.length) {
      workerHexPath = args[++i];
    } else if (args[i] == '--mem-words' && i + 1 < args.length) {
      memWords = int.tryParse(args[++i]) ?? memWords;
    } else if (args[i] == '--worker-mem-words' && i + 1 < args.length) {
      workerMemWords = int.tryParse(args[++i]) ?? workerMemWords;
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
    } else if (args[i] == '--enable-eth') {
      enableEth = true;
    }
  }

  final uartDivisor = (clkFreqMhz * 1000000) ~/ baud;
  final cfg = CpuConfig(
    coreId: 0,
    enableCpuid: true,
    enableUart: true,
    enableCrossTraps: numCores >= 2,
    enableMathAccel: enableMath,
    enableFpu: enableFpu,
    enableSleep: enableSleep,
    enableLowPower: enableLowPower,
    enableSpi: enableSpi,
    enableEth: enableEth,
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
    numCores: numCores,
    workerMemWords: workerMemWords,
    initHexFile: hexPath,
    workerInitHexFile: workerHexPath,
  );
  await top.build();

  final dir = Directory(outDir);
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final svPath = '${dir.path}/mr4_panog2_core.sv';
  await File(svPath).writeAsString(top.dumpSystemVerilog());
  print(
    'Generated $svPath (cores=$numCores, memWords=$memWords, '
    'workerMemWords=$workerMemWords, clk=${clkFreqMhz}MHz, baud=$baud, '
    'uartDiv=$uartDivisor, sleep=$enableSleep, lowPower=$enableLowPower)',
  );
}
