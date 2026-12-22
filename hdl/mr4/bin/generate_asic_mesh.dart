// ==============================================================================
// FILE: hdl/mr4/bin/generate_asic_mesh.dart
// Hierarchical 2D Mesh / Torus ASIC Tile & Cluster SV Generator (Track F.2)
//
// Emits three clean artifacts under --out (default: build/asic_mesh16_asap7):
//   1. mr4_mesh_tile.sv       - Single reusable hardened 2D mesh tile macro
//   2. mr4_mesh16_top.sv      - Hierarchical W*H cluster with `(* blackbox *)`
//                               `mr4_mesh_tile` instantiations (for ORFS)
//   3. mr4_mesh16_top_sim.sv  - Full flat W*H SystemVerilog (Verilator/Icarus)
// ==============================================================================

import 'dart:io';
import 'package:rohd/rohd.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/memory_factory.dart';
import 'package:microrisc4_rohd/mesh_router.dart';
import 'package:microrisc4_rohd/mr4_mesh_tile.dart';

void main(List<String> args) async {
  String? bootHexPath;
  var outDir = '../../build/asic_mesh16_asap7';
  var memTargetStr = 'sram1p'; // flop | sram | sram1p
  var memWords = 2048;
  var memLatency = 2;
  var bootRomBase = 0x0100;
  var bootRomWords = 512;
  var clkFreqMhz = 2500;
  var meshCols = 4;
  var meshRows = 4;
  var torus = false;
  var pipelineRouter = false;
  var nocFifoDepth = 16;
  var topName = 'mr4_mesh16_top';
  int? uartDivisor;
  var enableMath = false;
  var enableFpu = false;
  var enable5Stage = false;
  var pipelineDepth = 4;
  var btbEntries = 0;
  var sramInterleaved = false;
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
    } else if (args[i] == '--mesh-cols' && i + 1 < args.length) {
      meshCols = int.tryParse(args[++i]) ?? meshCols;
    } else if (args[i] == '--mesh-rows' && i + 1 < args.length) {
      meshRows = int.tryParse(args[++i]) ?? meshRows;
    } else if (args[i] == '--torus') {
      torus = true;
    } else if (args[i] == '--pipeline-router') {
      pipelineRouter = true;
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
    stderr.writeln(
        'Error: --mem-target must be "sram", "sram1p", or "flop", got "$memTargetStr"');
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

  final idWidth =
      Mr4MeshRouter.coordWidth(meshCols) + Mr4MeshRouter.coordWidth(meshRows);
  final tileCfg = CpuConfig(
    coreId: 0,
    enableCpuid: true,
    enableUart: true,
    enableCrossTraps: true,
    enableEpc: true,
    enableMathAccel: enableMath,
    enableFpu: enableFpu,
    enableSpi: false,
    enableNoc: true,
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
    clkFreqMhz: clkFreqMhz,
    nocChannels: 1,
    nocFifoDepth: nocFifoDepth,
    trapTableBase: 0x0100,
    memWords: memWords,
  );

  final topo = torus ? '2D Torus' : '2D Mesh';
  print(
    'Building MicroRISC4 $topo Tile (`mr4_mesh_tile`) & ${meshCols}x$meshRows (${meshCols * meshRows}-Tile) Cluster (`$topName`) '
    '(target=$memTargetStr, pdk=${sramPdk.name}, clk=${clkFreqMhz}MHz, memWords=$memWords, '
    'nocFifo=$nocFifoDepth, idWidth=$idWidth'
    '${romWords != null ? ', bootRom=0x${bootRomBase.toRadixString(16)}+${romWords.length}w' : ', bootRom=none'}'
    '${enableMath ? ', math=on' : ''}'
    '${enableFpu ? ', fpu=fp16' : ''}'
    '${pipelineDepth != 4 ? ', pipe=${pipelineDepth}stage' : (enable5Stage ? ', pipe=5stage' : '')}'
    '${btbEntries > 0 ? ', btb=$btbEntries' : ''}'
    '${pipelineRouter ? ', router=2stage' : ''}'
    '${uartDivisor != null ? ', uartDiv=$uartDivisor' : ''})...',
  );

  final dir = Directory(outDir);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }

  // 1. Standalone hardened mesh tile macro (`mr4_mesh_tile.sv`)
  final singleTile = Mr4MeshTile(
    clk: Logic(name: 'clk'),
    rstN: Logic(name: 'rst_n'),
    tileId: Logic(name: 'tile_id', width: idWidth),
    uartRxd: Logic(name: 'uart_rxd'),
    nInValid: Logic(name: 'n_in_valid'),
    nInType: Logic(name: 'n_in_type'),
    nInSrc: Logic(name: 'n_in_src', width: idWidth),
    nInDst: Logic(name: 'n_in_dst', width: idWidth),
    nInPayload: Logic(name: 'n_in_payload', width: 16),
    nOutReady: Logic(name: 'n_out_ready'),
    sInValid: Logic(name: 's_in_valid'),
    sInType: Logic(name: 's_in_type'),
    sInSrc: Logic(name: 's_in_src', width: idWidth),
    sInDst: Logic(name: 's_in_dst', width: idWidth),
    sInPayload: Logic(name: 's_in_payload', width: 16),
    sOutReady: Logic(name: 's_out_ready'),
    eInValid: Logic(name: 'e_in_valid'),
    eInType: Logic(name: 'e_in_type'),
    eInSrc: Logic(name: 'e_in_src', width: idWidth),
    eInDst: Logic(name: 'e_in_dst', width: idWidth),
    eInPayload: Logic(name: 'e_in_payload', width: 16),
    eOutReady: Logic(name: 'e_out_ready'),
    wInValid: Logic(name: 'w_in_valid'),
    wInType: Logic(name: 'w_in_type'),
    wInSrc: Logic(name: 'w_in_src', width: idWidth),
    wInDst: Logic(name: 'w_in_dst', width: idWidth),
    wInPayload: Logic(name: 'w_in_payload', width: 16),
    wOutReady: Logic(name: 'w_out_ready'),
    meshCols: meshCols,
    meshRows: meshRows,
    torus: torus,
    pipelineRouter: pipelineRouter,
    nocFifoDepth: nocFifoDepth,
    config: tileCfg,
    uartDivisor: uartDivisor,
  );
  await singleTile.build();
  final tileSv = singleTile.dumpSystemVerilog();
  final tileFile = File('${dir.path}/mr4_mesh_tile.sv');
  await tileFile.writeAsString(tileSv);

  // 2. Hierarchical top-level wrapper (`mr4_mesh16_top.sv`) with blackbox `mr4_mesh_tile`
  final hierCluster = Mr4MeshCluster(
    clk: Logic(name: 'clk'),
    rstN: Logic(name: 'rst_n'),
    uartRxd: Logic(name: 'uart_rxd'),
    meshCols: meshCols,
    meshRows: meshRows,
    torus: torus,
    pipelineRouter: pipelineRouter,
    nocFifoDepth: nocFifoDepth,
    tileConfig: tileCfg,
    uartDivisor: uartDivisor,
    useTileBlackbox: true,
    name: topName,
  );
  await hierCluster.build();
  final hierSv = hierCluster.dumpSystemVerilog();
  final hierFile = File('${dir.path}/$topName.sv');
  await hierFile.writeAsString(hierSv);

  // 3. Full flat simulation RTL (`mr4_mesh16_top_sim.sv`) for Verilator / Icarus sim
  final simCluster = Mr4MeshCluster(
    clk: Logic(name: 'clk'),
    rstN: Logic(name: 'rst_n'),
    uartRxd: Logic(name: 'uart_rxd'),
    meshCols: meshCols,
    meshRows: meshRows,
    torus: torus,
    pipelineRouter: pipelineRouter,
    nocFifoDepth: nocFifoDepth,
    tileConfig: tileCfg,
    uartDivisor: uartDivisor,
    useTileBlackbox: false,
    name: topName,
  );
  await simCluster.build();
  final simSv = simCluster.dumpSystemVerilog();
  final simFile = File('${dir.path}/${topName}_sim.sv');
  await simFile.writeAsString(simSv);

  print('2D Mesh tile & cluster generation complete:');
  print('  ${tileFile.path} (${tileSv.length} bytes)');
  print('  ${hierFile.path} (${hierSv.length} bytes)');
  print('  ${simFile.path} (${simSv.length} bytes)');
}
