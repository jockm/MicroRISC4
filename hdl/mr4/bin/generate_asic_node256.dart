// ==============================================================================
// FILE: hdl/mr4/bin/generate_asic_node256.dart
// Phase 4 Track M: 2-Level Hierarchical 256-Core MR4 Node SV Generator
//
// Emits three compact, identical-for-ORFS-and-Verilator SystemVerilog files
// under --out (default: ../../build/asic_node256_asap7):
//   1. mr4_mesh_tile_256.sv  - Level 0 hardened tile (1 core + 4 KB SRAM + router + Boot Wave)
//   2. mr4_supertile_4x4.sv  - Level 1 hardened 4x4 supertile (16x mr4_mesh_tile_256)
//   3. mr4_node256_top.sv    - Level 2 256-core chip (16x mr4_supertile_4x4, 1 MB SRAM)
//   4. mr4_mesh_router_256.sv - Standalone 16x16 Mr4MeshRouter for bisection benchmark
// ==============================================================================

import 'dart:io';
import 'package:rohd/rohd.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/memory_factory.dart';
import 'package:microrisc4_rohd/mesh_router.dart';
import 'package:microrisc4_rohd/mr4_mesh_tile.dart';
import 'package:microrisc4_rohd/mr4_node256.dart';

void main(List<String> args) async {
  String? bootHexPath;
  var outDir = '../../build/asic_node256_asap7';
  var memTargetStr = 'sram1p';
  var memWords = 2048;
  var memLatency = 2;
  var bootRomBase = 0x0100;
  var bootRomWords = 512;
  var clkFreqMhz = 2500;
  var torus = false;
  var pipelineRouter = true;
  var pipelineNocHops = false;
  var nocFifoDepth = 16;
  var topName = 'mr4_node256_top';
  int? uartDivisor;
  var enableMath = false;
  var enableFpu = false;
  var enableSleep = false;
  var enableLowPower = false;
  var enable5Stage = false;
  var pipelineDepth = 4;
  var btbEntries = 0;
  var sramDiv = 1;
  var l0Words = 16;
  var sramPdk = SramPdk.fakeram7;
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
    } else if (args[i] == '--torus') {
      torus = true;
    } else if (args[i] == '--no-pipeline-router') {
      pipelineRouter = false;
    } else if (args[i] == '--pipeline-noc-hops') {
      pipelineNocHops = true;
    } else if (args[i] == '--noc-fifo-depth' && i + 1 < args.length) {
      nocFifoDepth = int.tryParse(args[++i]) ?? nocFifoDepth;
    } else if (args[i] == '--top-name' && i + 1 < args.length) {
      topName = args[++i];
    } else if (args[i] == '--uart-divisor' && i + 1 < args.length) {
      uartDivisor = int.tryParse(args[++i]);
    } else if (args[i] == '--enable-math') {
      enableMath = true;
    } else if (args[i] == '--enable-fpu') {
      enableFpu = true;
    } else if (args[i] == '--enable-sleep') {
      enableSleep = true;
    } else if (args[i] == '--enable-low-power') {
      enableLowPower = true;
    } else if (args[i] == '--enable-5stage') {
      enable5Stage = true;
      if (pipelineDepth < 5) pipelineDepth = 5;
    } else if (args[i] == '--pipeline-depth' && i + 1 < args.length) {
      pipelineDepth = int.tryParse(args[++i]) ?? pipelineDepth;
      if (pipelineDepth >= 5) enable5Stage = true;
    } else if (args[i] == '--btb-entries' && i + 1 < args.length) {
      btbEntries = int.tryParse(args[++i]) ?? btbEntries;
    } else if (args[i] == '--sram-div' && i + 1 < args.length) {
      sramDiv = int.tryParse(args[++i]) ?? sramDiv;
    } else if (args[i] == '--l0-words' && i + 1 < args.length) {
      l0Words = int.tryParse(args[++i]) ?? l0Words;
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
    stderr.writeln('Error: invalid --mem-target "$memTargetStr"');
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

  final tileCfg = CpuConfig(
    coreId: 0,
    enableCpuid: true,
    enableUart: true,
    enableCrossTraps: true,
    enableEpc: true,
    enableMathAccel: enableMath,
    enableFpu: enableFpu,
    enableSleep: enableSleep,
    enableLowPower: enableLowPower,
    enableSpi: false,
    enableNoc: true,
    enableSdramCache: false,
    isPipelined: true,
    enable5Stage: enable5Stage,
    pipelineDepth: pipelineDepth,
    btbEntries: btbEntries,
    sramDiv: sramDiv,
    l0BufferWords: l0Words,
    memReadLatency: memLatency,
    memoryTarget: target,
    bootRomBase: bootRomBase,
    bootRomWords: romWords,
    sramMacroName: sramMacroName,
    sramPdk: sramPdk,
    clkFreqMhz: clkFreqMhz,
    nocChannels: 1,
    nocFifoDepth: nocFifoDepth,
    trapTableBase: 0x0100,
    memWords: memWords,
  );

  final topo = torus ? '16x16 2D Torus' : '16x16 2D Mesh';
  print(
    'Building MicroRISC4 256-Core Node ($topo, 2-level hierarchy: '
    'mr4_mesh_tile_256 -> mr4_supertile_4x4 -> $topName, '
    'target=$memTargetStr, pdk=${sramPdk.name}, clk=${clkFreqMhz}MHz, '
    'pipe=${pipelineDepth}stage, btb=$btbEntries, sramDiv=$sramDiv, l0=${l0Words}w, '
    'router=${pipelineRouter ? "2stage" : "1stage"}, bootWave=on'
    '${enableSleep ? ", sleep=on" : ""}'
    '${enableLowPower ? ", lowPower=on" : ""}'
    '${romWords != null ? ", bootRom=0x${bootRomBase.toRadixString(16)}+${romWords.length}w" : ""})...',
  );

  final dir = Directory(outDir);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }

  // 1. Level 0: Hardened 256-core tile (`mr4_mesh_tile_256.sv`)
  final singleTile = Mr4MeshTile(
    clk: Logic(name: 'clk'),
    rstN: Logic(name: 'rst_n'),
    tileId: Logic(name: 'tile_id', width: 8),
    uartRxd: Logic(name: 'uart_rxd'),
    nInValid: Logic(name: 'n_in_valid'),
    nInType: Logic(name: 'n_in_type'),
    nInSrc: Logic(name: 'n_in_src', width: 8),
    nInDst: Logic(name: 'n_in_dst', width: 8),
    nInPayload: Logic(name: 'n_in_payload', width: 16),
    nOutReady: Logic(name: 'n_out_ready'),
    sInValid: Logic(name: 's_in_valid'),
    sInType: Logic(name: 's_in_type'),
    sInSrc: Logic(name: 's_in_src', width: 8),
    sInDst: Logic(name: 's_in_dst', width: 8),
    sInPayload: Logic(name: 's_in_payload', width: 16),
    sOutReady: Logic(name: 's_out_ready'),
    eInValid: Logic(name: 'e_in_valid'),
    eInType: Logic(name: 'e_in_type'),
    eInSrc: Logic(name: 'e_in_src', width: 8),
    eInDst: Logic(name: 'e_in_dst', width: 8),
    eInPayload: Logic(name: 'e_in_payload', width: 16),
    eOutReady: Logic(name: 'e_out_ready'),
    wInValid: Logic(name: 'w_in_valid'),
    wInType: Logic(name: 'w_in_type'),
    wInSrc: Logic(name: 'w_in_src', width: 8),
    wInDst: Logic(name: 'w_in_dst', width: 8),
    wInPayload: Logic(name: 'w_in_payload', width: 16),
    wOutReady: Logic(name: 'w_out_ready'),
    bwWInValid: Logic(name: 'bw_w_in_valid'),
    bwWInData: Logic(name: 'bw_w_in_data', width: 16),
    bwNInValid: Logic(name: 'bw_n_in_valid'),
    bwNInData: Logic(name: 'bw_n_in_data', width: 16),
    meshCols: 16,
    meshRows: 16,
    torus: torus,
    pipelineRouter: pipelineRouter,
    enableBootWave: true,
    tileModuleName: 'mr4_mesh_tile_256',
    nocFifoDepth: nocFifoDepth,
    config: tileCfg,
    uartDivisor: uartDivisor,
    name: 'mr4_mesh_tile_256',
  );
  await singleTile.build();
  final tileSv = singleTile.dumpSystemVerilog();
  final tileFile = File('${dir.path}/mr4_mesh_tile_256.sv');
  await tileFile.writeAsString(tileSv);

  // 2. Level 1: Hardened 4x4 Supertile (`mr4_supertile_4x4.sv`)
  final supertile = Mr4Supertile4x4(
    clk: Logic(name: 'clk'),
    rstN: Logic(name: 'rst_n'),
    supertileX: Logic(name: 'supertile_x', width: 2),
    supertileY: Logic(name: 'supertile_y', width: 2),
    uartRxd: Logic(name: 'uart_rxd'),
    nInValid: List.generate(4, (k) => Logic(name: 'n${k}_in_valid')),
    nInType: List.generate(4, (k) => Logic(name: 'n${k}_in_type')),
    nInSrc: List.generate(4, (k) => Logic(name: 'n${k}_in_src', width: 8)),
    nInDst: List.generate(4, (k) => Logic(name: 'n${k}_in_dst', width: 8)),
    nInPayload: List.generate(4, (k) => Logic(name: 'n${k}_in_payload', width: 16)),
    nOutReady: List.generate(4, (k) => Logic(name: 'n${k}_out_ready')),
    sInValid: List.generate(4, (k) => Logic(name: 's${k}_in_valid')),
    sInType: List.generate(4, (k) => Logic(name: 's${k}_in_type')),
    sInSrc: List.generate(4, (k) => Logic(name: 's${k}_in_src', width: 8)),
    sInDst: List.generate(4, (k) => Logic(name: 's${k}_in_dst', width: 8)),
    sInPayload: List.generate(4, (k) => Logic(name: 's${k}_in_payload', width: 16)),
    sOutReady: List.generate(4, (k) => Logic(name: 's${k}_out_ready')),
    eInValid: List.generate(4, (k) => Logic(name: 'e${k}_in_valid')),
    eInType: List.generate(4, (k) => Logic(name: 'e${k}_in_type')),
    eInSrc: List.generate(4, (k) => Logic(name: 'e${k}_in_src', width: 8)),
    eInDst: List.generate(4, (k) => Logic(name: 'e${k}_in_dst', width: 8)),
    eInPayload: List.generate(4, (k) => Logic(name: 'e${k}_in_payload', width: 16)),
    eOutReady: List.generate(4, (k) => Logic(name: 'e${k}_out_ready')),
    wInValid: List.generate(4, (k) => Logic(name: 'w${k}_in_valid')),
    wInType: List.generate(4, (k) => Logic(name: 'w${k}_in_type')),
    wInSrc: List.generate(4, (k) => Logic(name: 'w${k}_in_src', width: 8)),
    wInDst: List.generate(4, (k) => Logic(name: 'w${k}_in_dst', width: 8)),
    wInPayload: List.generate(4, (k) => Logic(name: 'w${k}_in_payload', width: 16)),
    wOutReady: List.generate(4, (k) => Logic(name: 'w${k}_out_ready')),
    bwNInValid: List.generate(4, (k) => Logic(name: 'bw_n${k}_in_valid')),
    bwNInData: List.generate(4, (k) => Logic(name: 'bw_n${k}_in_data', width: 16)),
    bwWInValid: List.generate(4, (k) => Logic(name: 'bw_w${k}_in_valid')),
    bwWInData: List.generate(4, (k) => Logic(name: 'bw_w${k}_in_data', width: 16)),
    torus: torus,
    pipelineRouter: pipelineRouter,
    pipelineNocHops: pipelineNocHops,
    useTileBlackbox: true,
    tileModuleName: 'mr4_mesh_tile_256',
  );
  await supertile.build();
  final stSv = supertile.dumpSystemVerilog();
  final stFile = File('${dir.path}/mr4_supertile_4x4.sv');
  await stFile.writeAsString(stSv);

  // 3. Level 2: Top 256-Core Node (`mr4_node256_top.sv`)
  final nodeTop = Mr4Node256(
    clk: Logic(name: 'clk'),
    rstN: Logic(name: 'rst_n'),
    uartRxd: Logic(name: 'uart_rxd'),
    torus: torus,
    pipelineNocHops: pipelineNocHops,
    name: topName,
  );
  await nodeTop.build();
  final topSv = nodeTop.dumpSystemVerilog();
  final topFile = File('${dir.path}/$topName.sv');
  await topFile.writeAsString(topSv);

  // 4. Standalone 16x16 Mesh & Torus routers for bisection bandwidth benchmark
  for (final isTorus in [false, true]) {
    final rtrName = isTorus ? 'mr4_torus_router_256' : 'mr4_mesh_router_256';
    final rtr = Mr4MeshRouter(
      clk: Logic(name: 'clk'),
      reset: Logic(name: 'reset'),
      tileId: Logic(name: 'tile_id', width: 8),
      nInValid: Logic(name: 'n_in_valid'),
      nInType: Logic(name: 'n_in_type'),
      nInSrc: Logic(name: 'n_in_src', width: 8),
      nInDst: Logic(name: 'n_in_dst', width: 8),
      nInPayload: Logic(name: 'n_in_payload', width: 16),
      nOutReady: Logic(name: 'n_out_ready'),
      sInValid: Logic(name: 's_in_valid'),
      sInType: Logic(name: 's_in_type'),
      sInSrc: Logic(name: 's_in_src', width: 8),
      sInDst: Logic(name: 's_in_dst', width: 8),
      sInPayload: Logic(name: 's_in_payload', width: 16),
      sOutReady: Logic(name: 's_out_ready'),
      eInValid: Logic(name: 'e_in_valid'),
      eInType: Logic(name: 'e_in_type'),
      eInSrc: Logic(name: 'e_in_src', width: 8),
      eInDst: Logic(name: 'e_in_dst', width: 8),
      eInPayload: Logic(name: 'e_in_payload', width: 16),
      eOutReady: Logic(name: 'e_out_ready'),
      wInValid: Logic(name: 'w_in_valid'),
      wInType: Logic(name: 'w_in_type'),
      wInSrc: Logic(name: 'w_in_src', width: 8),
      wInDst: Logic(name: 'w_in_dst', width: 8),
      wInPayload: Logic(name: 'w_in_payload', width: 16),
      wOutReady: Logic(name: 'w_out_ready'),
      lInValid: Logic(name: 'l_in_valid'),
      lInType: Logic(name: 'l_in_type'),
      lInDst: Logic(name: 'l_in_dst', width: 8),
      lInPayload: Logic(name: 'l_in_payload', width: 16),
      lOutReady: Logic(name: 'l_out_ready'),
      meshCols: 16,
      meshRows: 16,
      torus: isTorus,
      pipelineRouter: pipelineRouter,
      name: rtrName,
      definitionName: rtrName,
    );
    await rtr.build();
    final rtrSv = rtr.dumpSystemVerilog();
    await File('${dir.path}/$rtrName.sv').writeAsString(rtrSv);
  }

  print('256-Core Node generation complete:');
  print('  ${tileFile.path} (${tileSv.length} bytes)');
  print('  ${stFile.path} (${stSv.length} bytes)');
  print('  ${topFile.path} (${topSv.length} bytes)');
  print('  ${dir.path}/mr4_mesh_router_256.sv + mr4_torus_router_256.sv');
}
