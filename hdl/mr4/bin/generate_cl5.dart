// ==============================================================================
// FILE: hdl/mr4/bin/generate_cl5.dart
// SystemVerilog Generator CLI for Colorlight 5A-75B rev 8.0 (ECP5-25F)
// ==============================================================================

import 'dart:io';
import 'package:rohd/rohd.dart';
import 'package:microrisc4_rohd/cl5_top.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/noc_cache_wrapper.dart';
import 'package:microrisc4_rohd/tdp_bram.dart';

void main(List<String> args) async {
  var hexPath = 'system_image.hex';
  String? workerHexPath;
  var outDir = '.';
  var memWords = 32768;
  var workerMemWords = 2048;
  var nocCores = 0;
  var nocTopology = NocTopology.ring1d;
  var meshCols = 0;
  var meshRows = 0;
  var pipelineRouter = false;
  var nocChannels = 1;
  var nocFifoDepth = 16;
  var enableSdramCache = false;
  var cacheLines = 64;
  var clkFreqMhz = 48;
  var uartBaud = 115200;
  int? resetHoldBits;
  var mathMode = 'none'; // none | core0 | all
  var enableFpu = false;
  var enableFp4 = false;
  var enableVec = false;
  var enableEth = false;
  var ethRxDelayTaps = 0;
  var enable5Stage = false;
  var pipelineDepth = 4;
  var btbEntries = 0;

  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--hex' && i + 1 < args.length) {
      hexPath = args[++i];
    } else if (args[i] == '--worker-hex' && i + 1 < args.length) {
      final v = args[++i];
      workerHexPath = v.isEmpty ? null : v;
    } else if (args[i] == '--out' && i + 1 < args.length) {
      outDir = args[++i];
    } else if (args[i] == '--mem-words' && i + 1 < args.length) {
      memWords = int.tryParse(args[++i]) ?? memWords;
    } else if (args[i] == '--worker-mem-words' && i + 1 < args.length) {
      workerMemWords = int.tryParse(args[++i]) ?? workerMemWords;
    } else if (args[i] == '--noc-cores' && i + 1 < args.length) {
      nocCores = int.tryParse(args[++i]) ?? nocCores;
    } else if (args[i] == '--noc-topology' && i + 1 < args.length) {
      nocTopology = NocTopology.parse(args[++i]);
    } else if (args[i] == '--mesh-cols' && i + 1 < args.length) {
      meshCols = int.tryParse(args[++i]) ?? meshCols;
    } else if (args[i] == '--mesh-rows' && i + 1 < args.length) {
      meshRows = int.tryParse(args[++i]) ?? meshRows;
    } else if (args[i] == '--pipeline-router') {
      pipelineRouter = true;
    } else if (args[i] == '--noc-channels' && i + 1 < args.length) {
      nocChannels = int.tryParse(args[++i]) ?? nocChannels;
    } else if (args[i] == '--noc-fifo-depth' && i + 1 < args.length) {
      nocFifoDepth = int.tryParse(args[++i]) ?? nocFifoDepth;
    } else if (args[i] == '--enable-sdram-cache') {
      enableSdramCache = true;
    } else if (args[i] == '--cache-lines' && i + 1 < args.length) {
      cacheLines = int.tryParse(args[++i]) ?? cacheLines;
    } else if (args[i] == '--clk-mhz' && i + 1 < args.length) {
      clkFreqMhz = int.tryParse(args[++i]) ?? clkFreqMhz;
    } else if (args[i] == '--baud' && i + 1 < args.length) {
      uartBaud = int.tryParse(args[++i]) ?? uartBaud;
    } else if (args[i] == '--reset-hold-bits' && i + 1 < args.length) {
      resetHoldBits = int.tryParse(args[++i]) ?? resetHoldBits;
    } else if (args[i] == '--enable-math' && i + 1 < args.length) {
      mathMode = args[++i].toLowerCase();
    } else if (args[i] == '--enable-fpu') {
      enableFpu = true;
    } else if (args[i] == '--enable-fp4') {
      enableFp4 = true;
    } else if (args[i] == '--enable-vec') {
      enableVec = true;
    } else if (args[i] == '--enable-eth') {
      enableEth = true;
    } else if (args[i] == '--eth-rx-delay-taps' && i + 1 < args.length) {
      ethRxDelayTaps = int.tryParse(args[++i]) ?? ethRxDelayTaps;
    } else if (args[i] == '--enable-5stage') {
      enable5Stage = true;
      if (pipelineDepth < 5) pipelineDepth = 5;
    } else if (args[i] == '--pipeline-depth' && i + 1 < args.length) {
      pipelineDepth = int.tryParse(args[++i]) ?? pipelineDepth;
      if (pipelineDepth >= 5) enable5Stage = true;
    } else if (args[i] == '--btb-entries' && i + 1 < args.length) {
      btbEntries = int.tryParse(args[++i]) ?? btbEntries;
    }
  }

  final enableCore0Math =
      mathMode == '1' || mathMode == 'core0' || mathMode == 'all';
  final enableWorkerMath = mathMode == 'all';
  // Keep POR hold ~10-15 ms across 48-96 MHz so J19 UART settles cleanly
  final effResetHoldBits = resetHoldBits ?? (clkFreqMhz >= 72 ? 20 : 19);
  final uartDiv = Cl5Top.computeUartDivisor(clkFreqMhz, uartBaud);
  final actualBaud = (clkFreqMhz * 1000000 / uartDiv).round();

  print(
    'Building MicroRISC4 Colorlight 5A-75B rev 8.0 (ECP5-25F) in ROHD '
    '(clk=${clkFreqMhz}MHz, baud=$uartBaud [div=$uartDiv, actual=$actualBaud], '
    'memWords=$memWords, nocCores=$nocCores'
    '${nocCores >= 2 ? ', topo=${nocTopology.name}, workerMemWords=$workerMemWords, nocChannels=$nocChannels, nocFifoDepth=$nocFifoDepth' : ''}'
    '${enableSdramCache ? ', sdramCache=M12L64322A(${cacheLines}x8w)' : ''}'
    '${enableCore0Math ? ', math=$mathMode' : ''}'
    '${enableFpu ? ', fpu=fp16' : ''}'
    '${enableFp4 ? ', fp4=e2m1' : ''}'
    '${enableVec ? ', vec=dma' : ''}'
    '${enableEth ? ', eth=rgmii(rxDly=$ethRxDelayTaps)' : ''}'
    '${pipelineDepth != 4 ? ', pipe=${pipelineDepth}stage' : (enable5Stage ? ', pipe=5stage' : '')}'
    '${btbEntries > 0 ? ', btb=$btbEntries' : ''})...',
  );

  final clk25 = Logic(name: 'clk_25mhz');
  final uartRxd = Logic(name: 'uart_rxd');

  final cfg = CpuConfig(
    coreId: 0,
    enableCpuid: nocCores >= 2,
    enableUart: true,
    enableCrossTraps: nocCores >= 2,
    enableMathAccel: enableCore0Math,
    enableFpu: enableFpu,
    enableFp4: enableFp4,
    enableVec: enableVec,
    enableEth: enableEth,
    enableSpi: false,
    enableNoc: nocCores >= 2,
    enableSdramCache: enableSdramCache,
    cacheLines: cacheLines,
    enable5Stage: enable5Stage,
    pipelineDepth: pipelineDepth,
    btbEntries: btbEntries,
    clkFreqMhz: clkFreqMhz,
    nocChannels: nocChannels,
    nocFifoDepth: nocFifoDepth,
    trapTableBase: 0x0100,
    memWords: memWords,
  );

  final top = Cl5Top(
    clk25mhz: clk25,
    uartRxd: uartRxd,
    ethRxDelayTaps: ethRxDelayTaps,
    config: cfg,
    nocCores: nocCores,
    nocTopology: nocTopology,
    meshCols: meshCols,
    meshRows: meshRows,
    pipelineRouter: pipelineRouter,
    workerMemWords: workerMemWords,
    enableWorkerMathAccel: enableWorkerMath,
    clkFreqMhz: clkFreqMhz,
    uartBaud: uartBaud,
    resetHoldBits: effResetHoldBits,
    initHexFile: hexPath,
    workerInitHexFile: workerHexPath,
  );

  await top.build();

  print('Synthesizing to SystemVerilog...');
  final generatedSv = top.dumpSystemVerilog();

  final dir = Directory(outDir);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }
  TdpBram.writeBankHexFiles(
    hexFileName: hexPath,
    outDir: dir.path,
    depth: memWords,
  );
  if (nocCores >= 2 && workerHexPath != null) {
    TdpBram.writeBankHexFiles(
      hexFileName: workerHexPath,
      outDir: dir.path,
      depth: workerMemWords,
    );
  }
  final outFile = File('${dir.path}/cl5_top_rohd.sv');
  await outFile.writeAsString(generatedSv);

  print('Generation complete: ${outFile.path} (${generatedSv.length} bytes)');
}
