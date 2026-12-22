// ==============================================================================
// FILE: hdl/mr4/bin/generate_asic.dart
// Dedicated ASIC SystemVerilog Generator CLI for MicroRISC4 (`mr4_asic_top`)
// ==============================================================================

import 'dart:io';
import 'package:rohd/rohd.dart';
import 'package:microrisc4_rohd/asic_top.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/memory_factory.dart';

void main(List<String> args) async {
  String? bootHexPath;
  var outDir = '../../build/asic';
  var memTargetStr = 'sram'; // sram | flop
  var memWords = 2048;
  var memLatency = 1;
  var bootRomBase = 0x0100;
  var bootRomWords = 512;
  var clkFreqMhz = 100;
  int? uartDivisor;
  var enableSpi = false;
  var enableMath = false;
  var enableFpu = false;
  var enableFp4 = false;
  var enableVec = false;
  var enable5Stage = false;
  var pipelineDepth = 4;
  var btbEntries = 0;
  var sramInterleaved = false;
  var sramDiv = 1;
  var l0BufferWords = 16;
  var sramPdk = SramPdk.generic;
  String? sramMacroName;

  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--boot-hex' && i + 1 < args.length) {
      bootHexPath = args[++i];
    } else if (args[i] == '--out' && i + 1 < args.length) {
      outDir = args[++i];
    } else if (args[i] == '--mem-target' && i + 1 < args.length) {
      memTargetStr = args[++i].toLowerCase();
    } else if (args[i] == '--mem-words' && i + 1 < args.length) {
      memWords = int.tryParse(args[++i]) ?? memWords;
    } else if (args[i] == '--mem-latency' && i + 1 < args.length) {
      memLatency = int.tryParse(args[++i]) ?? memLatency;
    } else if (args[i] == '--boot-rom-base' && i + 1 < args.length) {
      bootRomBase = int.tryParse(args[++i]) ?? bootRomBase;
    } else if (args[i] == '--boot-rom-words' && i + 1 < args.length) {
      bootRomWords = int.tryParse(args[++i]) ?? bootRomWords;
    } else if (args[i] == '--clk-mhz' && i + 1 < args.length) {
      clkFreqMhz = int.tryParse(args[++i]) ?? clkFreqMhz;
    } else if (args[i] == '--uart-divisor' && i + 1 < args.length) {
      uartDivisor = int.tryParse(args[++i]);
    } else if (args[i] == '--enable-spi') {
      enableSpi = true;
    } else if (args[i] == '--enable-math') {
      enableMath = true;
    } else if (args[i] == '--enable-fpu') {
      enableFpu = true;
    } else if (args[i] == '--enable-fp4') {
      enableFp4 = true;
    } else if (args[i] == '--enable-vec') {
      enableVec = true;
    } else if (args[i] == '--enable-5stage') {
      enable5Stage = true;
      if (pipelineDepth < 5) pipelineDepth = 5;
    } else if (args[i] == '--pipeline-depth' && i + 1 < args.length) {
      pipelineDepth = int.tryParse(args[++i]) ?? pipelineDepth;
      if (pipelineDepth >= 5) enable5Stage = true;
    } else if (args[i] == '--btb-entries' && i + 1 < args.length) {
      btbEntries = int.tryParse(args[++i]) ?? btbEntries;
    } else if (args[i] == '--sram-interleaved') {
      sramInterleaved = true;
    } else if (args[i] == '--sram-div' && i + 1 < args.length) {
      sramDiv = int.tryParse(args[++i]) ?? sramDiv;
    } else if (args[i] == '--l0-words' && i + 1 < args.length) {
      l0BufferWords = int.tryParse(args[++i]) ?? l0BufferWords;
    } else if (args[i] == '--sram-pdk' && i + 1 < args.length) {
      sramPdk = SramPdk.parse(args[++i]);
    } else if (args[i] == '--sram-macro' && i + 1 < args.length) {
      sramMacroName = args[++i];
    }
  }

  final MemoryTarget target;
  if (memTargetStr == 'sram') {
    target = MemoryTarget.asicSram;
  } else if (memTargetStr == 'sram1p') {
    target = MemoryTarget.asicSram1p;
  } else if (memTargetStr == 'flop') {
    target = MemoryTarget.asicFlop;
  } else {
    stderr.writeln('Error: --mem-target must be "sram", "sram1p", or "flop", got "$memTargetStr"');
    exit(2);
  }

  List<int>? romWords;
  if (bootHexPath != null && bootHexPath.isNotEmpty) {
    if (!File(bootHexPath).existsSync()) {
      stderr.writeln('Error: Boot ROM hex file not found: $bootHexPath');
      exit(2);
    }
    romWords = MemoryFactory.loadBootRomFromHex(
      bootHexPath,
      baseAddr: bootRomBase,
      wordCount: bootRomWords,
    );
  }

  print(
    'Building MicroRISC4 ASIC Top (mr4_asic_top) in ROHD '
    '(target=$memTargetStr, sramPdk=${sramPdk.name}'
    '${sramInterleaved ? ', interleaved=2bank' : ''}'
    '${sramDiv > 1 ? ', sramDiv=$sramDiv, l0=${l0BufferWords}w' : ''}, '
    'clk=${clkFreqMhz}MHz, memWords=$memWords, '
    'memLatency=$memLatency'
    '${romWords != null ? ', bootRom=0x${bootRomBase.toRadixString(16)}+${romWords.length}w' : ', bootRom=none'}'
    '${enableSpi ? ', spi=on' : ''}'
    '${enableMath ? ', math=on' : ''}'
    '${enableFpu ? ', fpu=fp16' : ''}'
    '${enableFp4 ? ', fp4=e2m1' : ''}'
    '${enableVec ? ', vec=dma' : ''}'
    '${pipelineDepth != 4 ? ', pipe=${pipelineDepth}stage' : (enable5Stage ? ', pipe=5stage' : '')}'
    '${btbEntries > 0 ? ', btb=$btbEntries' : ''}'
    '${uartDivisor != null ? ', uartDiv=$uartDivisor' : ''})...',
  );

  final top = AsicTop(
    clk: Logic(name: 'clk'),
    rstN: Logic(name: 'rst_n'),
    uartRxd: Logic(name: 'uart_rxd'),
    spiMiso: enableSpi ? Logic(name: 'spi_miso') : null,
    uartDivisor: uartDivisor,
    config: CpuConfig(
      coreId: 0,
      enableCpuid: false,
      enableUart: true,
      enableCrossTraps: false,
      enableMathAccel: enableMath,
      enableFpu: enableFpu,
      enableFp4: enableFp4,
      enableVec: enableVec,
      enableSpi: enableSpi,
      enableNoc: false,
      enableSdramCache: false,
      isPipelined: true,
      enable5Stage: enable5Stage,
      pipelineDepth: pipelineDepth,
      btbEntries: btbEntries,
      memReadLatency: memLatency,
      memoryTarget: target,
      bootRomBase: bootRomBase,
      bootRomWords: romWords,
      sramMacroName: sramMacroName,
      sramPdk: sramPdk,
      sramInterleaved: sramInterleaved,
      sramDiv: sramDiv,
      l0BufferWords: l0BufferWords,
      clkFreqMhz: clkFreqMhz,
      trapTableBase: 0x0100,
      memWords: memWords,
    ),
  );

  await top.build();

  print('Synthesizing ASIC SystemVerilog...');
  final sv = top.dumpSystemVerilog();

  final dir = Directory(outDir);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }
  final outFile = File('${dir.path}/mr4_asic_top.sv');
  await outFile.writeAsString(sv);

  print('ASIC generation complete: ${outFile.path} (${sv.length} bytes)');
}
