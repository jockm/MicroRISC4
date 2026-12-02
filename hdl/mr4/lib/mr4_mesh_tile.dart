// ==============================================================================
// FILE: hdl/mr4/lib/mr4_mesh_tile.dart
// Hierarchical Reusable 2D Mesh/Torus ASIC Compute Tile (`mr4_mesh_tile`, F.2)
// and Multi-Tile 2D Mesh/Torus Cluster (`Mr4MeshCluster` / `mr4_mesh16_top`).
//
// Architectural Properties:
//   - ONE identical hardened `mr4_mesh_tile` macro is stamped out W*H times
//     (e.g., 4x4 = 16 tiles, 8x8 = 64 tiles) using static `tile_id = {y, x}`.
//   - Embedded 5-port XY-routed `Mr4MeshRouter` (N/S/E/W + Local) with elastic
//     registered input buffers on all 4 perimeter ports -> ZERO combinational
//     feed-throughs, ZERO combinational loops, 1.0 cycle/hop, O(sqrt(N)) hop
//     latency, and O(sqrt(N)) bisection bandwidth!
//   - 100% transparent to software: existing MMIO ABI (`0x0020`–`0x002A`),
//     Hardware Trap 14 doorbells, and `NOC_INFO` work without ISA changes.
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'asic_top.dart';
import 'constants.dart';
import 'cpu_config.dart';
import 'cpu_core.dart';
import 'memory_factory.dart';
import 'mesh_router.dart';
import 'noc_router.dart';
import 'uart.dart';

/// Reusable self-contained 2D Mesh/Torus MicroRISC4 ASIC Compute Tile (`mr4_mesh_tile`).
class Mr4MeshTile extends Module {
  late final CpuCore cpu;
  final int meshCols;
  final int meshRows;
  final int numCores;
  final int coreIdWidth;
  final int nocFifoDepth;
  final int uartDivisor;
  final bool torus;
  final bool pipelineRouter;

  Mr4MeshTile({
    required Logic clk,
    required Logic rstN,
    required Logic tileId,
    required Logic uartRxd,
    // North
    required Logic nInValid,
    required Logic nInType,
    required Logic nInSrc,
    required Logic nInDst,
    required Logic nInPayload,
    required Logic nOutReady,
    // South
    required Logic sInValid,
    required Logic sInType,
    required Logic sInSrc,
    required Logic sInDst,
    required Logic sInPayload,
    required Logic sOutReady,
    // East
    required Logic eInValid,
    required Logic eInType,
    required Logic eInSrc,
    required Logic eInDst,
    required Logic eInPayload,
    required Logic eOutReady,
    // West
    required Logic wInValid,
    required Logic wInType,
    required Logic wInSrc,
    required Logic wInDst,
    required Logic wInPayload,
    required Logic wOutReady,
    this.meshCols = 4,
    this.meshRows = 4,
    this.torus = false,
    this.pipelineRouter = false,
    this.nocFifoDepth = 16,
    CpuConfig? config,
    int? uartDivisor,
    super.name = 'mr4_mesh_tile',
  })  : numCores = meshCols * meshRows,
        coreIdWidth = Mr4MeshRouter.coordWidth(meshCols) +
            Mr4MeshRouter.coordWidth(meshRows),
        uartDivisor = uartDivisor ??
            AsicTop.defaultUartDivisor(
                (config ?? const CpuConfig(clkFreqMhz: 100)).clkFreqMhz) {
    const dw = MicroRISC4Constants.dataWidth;
    final baseCfg = config ??
        const CpuConfig(
          coreId: 0,
          enableCpuid: true,
          enableUart: true,
          enableCrossTraps: true,
          enableEpc: true,
          enableMathAccel: false,
          enableSpi: false,
          enableNoc: true,
          enableSdramCache: false,
          isPipelined: true,
          memReadLatency: 1,
          memoryTarget: MemoryTarget.asicFlop,
          clkFreqMhz: 100,
          trapTableBase: 0x0100,
          memWords: 1024,
        );

    assert(baseCfg.memoryTarget != MemoryTarget.fpgaEcp5,
        'Mr4MeshTile requires MemoryTarget.asicSram, asicSram1p, or asicFlop');

    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    tileId = addInput('tile_id', tileId, width: coreIdWidth);
    uartRxd = addInput('uart_rxd', uartRxd);

    // Perimeter N/S/E/W inputs
    nInValid = addInput('n_in_valid', nInValid);
    nInType = addInput('n_in_type', nInType);
    nInSrc = addInput('n_in_src', nInSrc, width: coreIdWidth);
    nInDst = addInput('n_in_dst', nInDst, width: coreIdWidth);
    nInPayload = addInput('n_in_payload', nInPayload, width: dw);
    nOutReady = addInput('n_out_ready', nOutReady);

    sInValid = addInput('s_in_valid', sInValid);
    sInType = addInput('s_in_type', sInType);
    sInSrc = addInput('s_in_src', sInSrc, width: coreIdWidth);
    sInDst = addInput('s_in_dst', sInDst, width: coreIdWidth);
    sInPayload = addInput('s_in_payload', sInPayload, width: dw);
    sOutReady = addInput('s_out_ready', sOutReady);

    eInValid = addInput('e_in_valid', eInValid);
    eInType = addInput('e_in_type', eInType);
    eInSrc = addInput('e_in_src', eInSrc, width: coreIdWidth);
    eInDst = addInput('e_in_dst', eInDst, width: coreIdWidth);
    eInPayload = addInput('e_in_payload', eInPayload, width: dw);
    eOutReady = addInput('e_out_ready', eOutReady);

    wInValid = addInput('w_in_valid', wInValid);
    wInType = addInput('w_in_type', wInType);
    wInSrc = addInput('w_in_src', wInSrc, width: coreIdWidth);
    wInDst = addInput('w_in_dst', wInDst, width: coreIdWidth);
    wInPayload = addInput('w_in_payload', wInPayload, width: dw);
    wOutReady = addInput('w_out_ready', wOutReady);

    // Outputs
    final uartTxdOut = addOutput('uart_txd');
    final debugPcOut = addOutput('debug_pc', width: 16);

    final nInReadyOut = addOutput('n_in_ready');
    final nOutValidOut = addOutput('n_out_valid');
    final nOutTypeOut = addOutput('n_out_type');
    final nOutSrcOut = addOutput('n_out_src', width: coreIdWidth);
    final nOutDstOut = addOutput('n_out_dst', width: coreIdWidth);
    final nOutPayloadOut = addOutput('n_out_payload', width: dw);

    final sInReadyOut = addOutput('s_in_ready');
    final sOutValidOut = addOutput('s_out_valid');
    final sOutTypeOut = addOutput('s_out_type');
    final sOutSrcOut = addOutput('s_out_src', width: coreIdWidth);
    final sOutDstOut = addOutput('s_out_dst', width: coreIdWidth);
    final sOutPayloadOut = addOutput('s_out_payload', width: dw);

    final eInReadyOut = addOutput('e_in_ready');
    final eOutValidOut = addOutput('e_out_valid');
    final eOutTypeOut = addOutput('e_out_type');
    final eOutSrcOut = addOutput('e_out_src', width: coreIdWidth);
    final eOutDstOut = addOutput('e_out_dst', width: coreIdWidth);
    final eOutPayloadOut = addOutput('e_out_payload', width: dw);

    final wInReadyOut = addOutput('w_in_ready');
    final wOutValidOut = addOutput('w_out_valid');
    final wOutTypeOut = addOutput('w_out_type');
    final wOutSrcOut = addOutput('w_out_src', width: coreIdWidth);
    final wOutDstOut = addOutput('w_out_dst', width: coreIdWidth);
    final wOutPayloadOut = addOutput('w_out_payload', width: dw);

    final sysReset = ~rstN;

    // UART RX/TX MMIO latches
    final uartRxdLatch = Logic(name: 'uart_rxd_latch', width: 8);
    final uartRxValid = Logic(name: 'uart_rx_valid');
    final txBusyLatch = Logic(name: 'tx_busy_latch');

    final cpuRxData = [uartRxValid, Const(0, width: 7), uartRxdLatch].swizzle();
    final cpuTxStatus =
        mux(txBusyLatch, Const(1, width: 16), Const(0, width: 16));

    final nocRdataBus = Logic(name: 'noc_rdata_bus', width: 16);
    final nocTrapReq = Logic(name: 'noc_trap_req');

    final effectiveConfig = CpuConfig(
      coreId: 0, // Runtime identity supplied by strapped `tile_id`
      enableCpuid: true,
      enableCpuInfo: baseCfg.enableCpuInfo,
      enableUart: true,
      enableCrossTraps: true,
      enableEpc: true,
      enableShadowRegs: baseCfg.enableShadowRegs,
      enableMathAccel: baseCfg.enableMathAccel,
      enableFpu: baseCfg.enableFpu,
      enableSpi: false,
      enableNoc: true,
      enableSdramCache: false,
      isPipelined: true,
      enable5Stage: baseCfg.enable5Stage,
      pipelineDepth: baseCfg.pipelineDepth,
      usePrefixAdder: baseCfg.usePrefixAdder,
      btbEntries: baseCfg.btbEntries,
      memReadLatency: baseCfg.memReadLatency,
      memoryTarget: baseCfg.memoryTarget,
      bootRomBase: baseCfg.bootRomBase,
      bootRomWords: baseCfg.bootRomWords,
      sramMacroName: baseCfg.sramMacroName,
      sramPdk: baseCfg.sramPdk,
      sramInterleaved: baseCfg.sramInterleaved,
      clkFreqMhz: baseCfg.clkFreqMhz,
      cpuVersionMajor: baseCfg.cpuVersionMajor,
      cpuVersionMinor: baseCfg.cpuVersionMinor,
      cpuCaps2: baseCfg.cpuCaps2,
      nocChannels: 1,
      nocFifoDepth: nocFifoDepth,
      trapTableBase: baseCfg.trapTableBase,
      memWords: baseCfg.memWords,
    );

    cpu = CpuCore(
      clk: clk,
      rstN: rstN,
      mmioRxData: cpuRxData,
      mmioTxStatus: cpuTxStatus,
      extTrapReq: nocTrapReq,
      extTrapNum: Const(14, width: 4),
      nocRdata: nocRdataBus,
      coreIdIn: tileId,
      config: effectiveConfig,
      name: 'cpu_core',
    );

    // Fast MMIO decode for NoC NI (0x0020..0x002A)
    final busAddr = cpu.portBAddr;
    final busWdata = cpu.portBWdata;
    final busWe = cpu.portBWe;
    final busEn = cpu.portBEn;
    final inNocRange = busAddr.slice(15, 4).eq(Const(0x002, width: 12)) &
        busAddr.slice(3, 0).lte(Const(0xA, width: 4));

    // Late-bound router <-> local NI wires
    final rtrLOutValid = Logic(name: 'rtr_l_out_valid');
    final rtrLOutType = Logic(name: 'rtr_l_out_type');
    final rtrLOutSrc = Logic(name: 'rtr_l_out_src', width: coreIdWidth);
    final rtrLOutPayload = Logic(name: 'rtr_l_out_payload', width: dw);
    final rtrLInReady = Logic(name: 'rtr_l_in_ready');

    final ni = NocRouterNi(
      clk: clk,
      reset: sysReset,
      mmioAddr: busAddr,
      mmioWdata: busWdata,
      mmioWe: busEn & busWe & inNocRange,
      mmioRe: busEn & (~busWe) & inNocRange,
      netInValid: rtrLOutValid,
      netInType: rtrLOutType,
      netInSrcCore: rtrLOutSrc,
      netInPayload: rtrLOutPayload,
      netOutReady: rtrLInReady,
      coreId: 0,
      numCores: numCores,
      fifoDepth: nocFifoDepth,
      meshCols: meshCols,
      meshRows: meshRows,
      memoryTarget: baseCfg.memoryTarget,
      name: 'noc_ni',
    );

    nocRdataBus <= ni.output('mmioRdata');

    // One-shot-per-doorbell MBOX cross-trap gate (matches Mr4Tile & Ulx3sTop)
    final mboxReq = ni.output('mboxTrapReq');
    final mboxTrapInFlightQ = Logic(name: 'mbox_trap_inflight_q');
    nocTrapReq <= mboxReq & (~mboxTrapInFlightQ);
    Sequential(clk, reset: sysReset, resetValues: {
      mboxTrapInFlightQ: 0,
    }, [
      If(~mboxReq, then: [
        mboxTrapInFlightQ < 0,
      ], orElse: [
        If(cpu.extTrapAck, then: [
          mboxTrapInFlightQ < 1,
        ]),
      ]),
    ]);

    final router = Mr4MeshRouter(
      clk: clk,
      reset: sysReset,
      tileId: tileId,
      nInValid: nInValid,
      nInType: nInType,
      nInSrc: nInSrc,
      nInDst: nInDst,
      nInPayload: nInPayload,
      nOutReady: nOutReady,
      sInValid: sInValid,
      sInType: sInType,
      sInSrc: sInSrc,
      sInDst: sInDst,
      sInPayload: sInPayload,
      sOutReady: sOutReady,
      eInValid: eInValid,
      eInType: eInType,
      eInSrc: eInSrc,
      eInDst: eInDst,
      eInPayload: eInPayload,
      eOutReady: eOutReady,
      wInValid: wInValid,
      wInType: wInType,
      wInSrc: wInSrc,
      wInDst: wInDst,
      wInPayload: wInPayload,
      wOutReady: wOutReady,
      lInValid: ni.output('netOutValid'),
      lInType: ni.output('netOutType'),
      lInDst: ni.output('netOutDstCore'),
      lInPayload: ni.output('netOutPayload'),
      lOutReady: ni.output('netInReady'),
      meshCols: meshCols,
      meshRows: meshRows,
      torus: torus,
      pipelineRouter: pipelineRouter,
      name: 'mesh_router',
    );

    rtrLOutValid <= router.lOutValid;
    rtrLOutType <= router.lOutType;
    rtrLOutSrc <= router.lOutSrc;
    rtrLOutPayload <= router.lOutPayload;
    rtrLInReady <= router.lInReady;

    // Perimeter outputs
    nInReadyOut <= router.nInReady;
    nOutValidOut <= router.nOutValid;
    nOutTypeOut <= router.nOutType;
    nOutSrcOut <= router.nOutSrc;
    nOutDstOut <= router.nOutDst;
    nOutPayloadOut <= router.nOutPayload;

    sInReadyOut <= router.sInReady;
    sOutValidOut <= router.sOutValid;
    sOutTypeOut <= router.sOutType;
    sOutSrcOut <= router.sOutSrc;
    sOutDstOut <= router.sOutDst;
    sOutPayloadOut <= router.sOutPayload;

    eInReadyOut <= router.eInReady;
    eOutValidOut <= router.eOutValid;
    eOutTypeOut <= router.eOutType;
    eOutSrcOut <= router.eOutSrc;
    eOutDstOut <= router.eOutDst;
    eOutPayloadOut <= router.eOutPayload;

    wInReadyOut <= router.wInReady;
    wOutValidOut <= router.wOutValid;
    wOutTypeOut <= router.wOutType;
    wOutSrcOut <= router.wOutSrc;
    wOutDstOut <= router.wOutDst;
    wOutPayloadOut <= router.wOutPayload;

    // Tile UART (active on Tile 0; workers tie uart_rxd = 1)
    final uart = Uart(
      clk: clk,
      reset: sysReset,
      serialRxd: uartRxd,
      txd: cpu.txData,
      txdStrobe: cpu.txStrobe,
      divisor: this.uartDivisor,
    );
    uartTxdOut <= uart.serialTxd;
    debugPcOut <= cpu.debugPc;

    Sequential(clk, reset: sysReset, resetValues: {
      uartRxValid: 0,
      uartRxdLatch: 0,
    }, [
      If(uart.rxdStrobe, then: [
        uartRxdLatch < uart.rxd,
        uartRxValid < 1,
      ], orElse: [
        If(cpu.rxPop, then: [
          uartRxValid < 0,
        ]),
      ]),
    ]);

    Sequential(clk, reset: sysReset, resetValues: {
      txBusyLatch: 0,
    }, [
      If(cpu.txStrobe, then: [
        txBusyLatch < 1,
      ], orElse: [
        If(uart.txdReady, then: [
          txBusyLatch < 0,
        ]),
      ]),
    ]);
  }

  @override
  String get definitionName => 'mr4_mesh_tile';

  Logic get uartTxd => output('uart_txd');
  Logic get debugPc => output('debug_pc');

  Logic get nInReady => output('n_in_ready');
  Logic get nOutValid => output('n_out_valid');
  Logic get nOutType => output('n_out_type');
  Logic get nOutSrc => output('n_out_src');
  Logic get nOutDst => output('n_out_dst');
  Logic get nOutPayload => output('n_out_payload');

  Logic get sInReady => output('s_in_ready');
  Logic get sOutValid => output('s_out_valid');
  Logic get sOutType => output('s_out_type');
  Logic get sOutSrc => output('s_out_src');
  Logic get sOutDst => output('s_out_dst');
  Logic get sOutPayload => output('s_out_payload');

  Logic get eInReady => output('e_in_ready');
  Logic get eOutValid => output('e_out_valid');
  Logic get eOutType => output('e_out_type');
  Logic get eOutSrc => output('e_out_src');
  Logic get eOutDst => output('e_out_dst');
  Logic get eOutPayload => output('e_out_payload');

  Logic get wInReady => output('w_in_ready');
  Logic get wOutValid => output('w_out_valid');
  Logic get wOutType => output('w_out_type');
  Logic get wOutSrc => output('w_out_src');
  Logic get wOutDst => output('w_out_dst');
  Logic get wOutPayload => output('w_out_payload');
}

/// Port-exact `(* blackbox *)` SystemVerilog stub for hardened `mr4_mesh_tile` macros.
class Mr4MeshTileBlackbox extends Module with SystemVerilog {
  final int coreIdWidth;

  Mr4MeshTileBlackbox({
    required Logic clk,
    required Logic rstN,
    required Logic tileId,
    required Logic uartRxd,
    required Logic nInValid,
    required Logic nInType,
    required Logic nInSrc,
    required Logic nInDst,
    required Logic nInPayload,
    required Logic nOutReady,
    required Logic sInValid,
    required Logic sInType,
    required Logic sInSrc,
    required Logic sInDst,
    required Logic sInPayload,
    required Logic sOutReady,
    required Logic eInValid,
    required Logic eInType,
    required Logic eInSrc,
    required Logic eInDst,
    required Logic eInPayload,
    required Logic eOutReady,
    required Logic wInValid,
    required Logic wInType,
    required Logic wInSrc,
    required Logic wInDst,
    required Logic wInPayload,
    required Logic wOutReady,
    required this.coreIdWidth,
    super.name = 'mr4_mesh_tile_inst',
  }) : super(definitionName: 'mr4_mesh_tile') {
    const dw = MicroRISC4Constants.dataWidth;
    addInput('clk', clk);
    addInput('rst_n', rstN);
    addInput('tile_id', tileId, width: coreIdWidth);
    addInput('uart_rxd', uartRxd);

    addInput('n_in_valid', nInValid);
    addInput('n_in_type', nInType);
    addInput('n_in_src', nInSrc, width: coreIdWidth);
    addInput('n_in_dst', nInDst, width: coreIdWidth);
    addInput('n_in_payload', nInPayload, width: dw);
    addInput('n_out_ready', nOutReady);

    addInput('s_in_valid', sInValid);
    addInput('s_in_type', sInType);
    addInput('s_in_src', sInSrc, width: coreIdWidth);
    addInput('s_in_dst', sInDst, width: coreIdWidth);
    addInput('s_in_payload', sInPayload, width: dw);
    addInput('s_out_ready', sOutReady);

    addInput('e_in_valid', eInValid);
    addInput('e_in_type', eInType);
    addInput('e_in_src', eInSrc, width: coreIdWidth);
    addInput('e_in_dst', eInDst, width: coreIdWidth);
    addInput('e_in_payload', eInPayload, width: dw);
    addInput('e_out_ready', eOutReady);

    addInput('w_in_valid', wInValid);
    addInput('w_in_type', wInType);
    addInput('w_in_src', wInSrc, width: coreIdWidth);
    addInput('w_in_dst', wInDst, width: coreIdWidth);
    addInput('w_in_payload', wInPayload, width: dw);
    addInput('w_out_ready', wOutReady);

    addOutput('uart_txd');
    addOutput('debug_pc', width: 16);

    for (final p in ['n', 's', 'e', 'w']) {
      addOutput('${p}_in_ready');
      addOutput('${p}_out_valid');
      addOutput('${p}_out_type');
      addOutput('${p}_out_src', width: coreIdWidth);
      addOutput('${p}_out_dst', width: coreIdWidth);
      addOutput('${p}_out_payload', width: dw);
    }
  }

  @override
  String get definitionName => 'mr4_mesh_tile';

  Logic get uartTxd => output('uart_txd');
  Logic get debugPc => output('debug_pc');

  Logic get nInReady => output('n_in_ready');
  Logic get nOutValid => output('n_out_valid');
  Logic get nOutType => output('n_out_type');
  Logic get nOutSrc => output('n_out_src');
  Logic get nOutDst => output('n_out_dst');
  Logic get nOutPayload => output('n_out_payload');

  Logic get sInReady => output('s_in_ready');
  Logic get sOutValid => output('s_out_valid');
  Logic get sOutType => output('s_out_type');
  Logic get sOutSrc => output('s_out_src');
  Logic get sOutDst => output('s_out_dst');
  Logic get sOutPayload => output('s_out_payload');

  Logic get eInReady => output('e_in_ready');
  Logic get eOutValid => output('e_out_valid');
  Logic get eOutType => output('e_out_type');
  Logic get eOutSrc => output('e_out_src');
  Logic get eOutDst => output('e_out_dst');
  Logic get eOutPayload => output('e_out_payload');

  Logic get wInReady => output('w_in_ready');
  Logic get wOutValid => output('w_out_valid');
  Logic get wOutType => output('w_out_type');
  Logic get wOutSrc => output('w_out_src');
  Logic get wOutDst => output('w_out_dst');
  Logic get wOutPayload => output('w_out_payload');

  @override
  String definitionVerilog(String definitionType) {
    final idRange = coreIdWidth > 1 ? '[${coreIdWidth - 1}:0] ' : '';
    String dirPorts(String p) => '''
  input  logic ${p}_in_valid,
  input  logic ${p}_in_type,
  input  logic $idRange${p}_in_src,
  input  logic $idRange${p}_in_dst,
  input  logic [15:0] ${p}_in_payload,
  input  logic ${p}_out_ready,
  output logic ${p}_in_ready,
  output logic ${p}_out_valid,
  output logic ${p}_out_type,
  output logic $idRange${p}_out_src,
  output logic $idRange${p}_out_dst,
  output logic [15:0] ${p}_out_payload''';

    return '''
(* blackbox *)
module mr4_mesh_tile (
  input  logic clk,
  input  logic rst_n,
  input  logic ${idRange}tile_id,
  input  logic uart_rxd,
${dirPorts('n')},
${dirPorts('s')},
${dirPorts('e')},
${dirPorts('w')},
  output logic uart_txd,
  output logic [15:0] debug_pc
);
endmodule
''';
  }
}

/// Wire bundle for one directed link between adjacent mesh tiles.
class _MeshLink {
  final Logic valid;
  final Logic type;
  final Logic src;
  final Logic dst;
  final Logic payload;
  final Logic ready;

  _MeshLink(String name, int idWidth)
      : valid = Logic(name: '${name}_valid'),
        type = Logic(name: '${name}_type'),
        src = Logic(name: '${name}_src', width: idWidth),
        dst = Logic(name: '${name}_dst', width: idWidth),
        payload = Logic(name: '${name}_payload', width: MicroRISC4Constants.dataWidth),
        ready = Logic(name: '${name}_ready');
}

/// Hierarchical 2D Mesh / Torus ASIC Cluster (`mr4_mesh16_top` for 4x4 = 16 tiles).
///
/// Instantiates `meshCols * meshRows` identical `mr4_mesh_tile` blocks wired
/// point-to-point on N/S/E/W with static `tile_id = (y << xWidth) | x` straps.
class Mr4MeshCluster extends Module {
  final int meshCols;
  final int meshRows;
  final int numTiles;
  final int coreIdWidth;
  final bool torus;
  final bool pipelineRouter;
  final bool useTileBlackbox;
  final List<Mr4MeshTile> tiles = [];

  Mr4MeshCluster({
    required Logic clk,
    required Logic rstN,
    required Logic uartRxd,
    this.meshCols = 4,
    this.meshRows = 4,
    this.torus = false,
    this.pipelineRouter = false,
    int nocFifoDepth = 16,
    CpuConfig? tileConfig,
    int? uartDivisor,
    this.useTileBlackbox = false,
    super.name = 'mr4_mesh16_top',
  })  : numTiles = meshCols * meshRows,
        coreIdWidth = Mr4MeshRouter.coordWidth(meshCols) +
            Mr4MeshRouter.coordWidth(meshRows) {
    final xWidth = Mr4MeshRouter.coordWidth(meshCols);
    const dw = MicroRISC4Constants.dataWidth;

    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    uartRxd = addInput('uart_rxd', uartRxd);

    final uartTxdOut = addOutput('uart_txd');
    final debugPcOut = addOutput('debug_pc', width: 16);

    // Chip-level 2-FF reset synchronizer
    final rstSync0 = Logic(name: 'rst_sync_0');
    final rstSync1 = Logic(name: 'rst_sync_1');
    Sequential(clk, [
      rstSync0 < rstN,
      rstSync1 < rstSync0,
    ]);
    final sysRstN = rstSync1;

    // Outgoing directed link bundles per tile (x, y)
    int idx(int x, int y) => y * meshCols + x;
    final nOut = List.generate(numTiles, (i) => _MeshLink('link_${i}_n', coreIdWidth));
    final sOut = List.generate(numTiles, (i) => _MeshLink('link_${i}_s', coreIdWidth));
    final eOut = List.generate(numTiles, (i) => _MeshLink('link_${i}_e', coreIdWidth));
    final wOut = List.generate(numTiles, (i) => _MeshLink('link_${i}_w', coreIdWidth));

    final zero1 = Const(0);
    final one1 = Const(1);
    final zeroId = Const(0, width: coreIdWidth);
    final zeroP = Const(0, width: dw);

    for (var y = 0; y < meshRows; y++) {
      for (var x = 0; x < meshCols; x++) {
        final i = idx(x, y);
        final tileIdVal = (y << xWidth) | x;
        final tileIdStrap = Const(tileIdVal, width: coreIdWidth);
        final tileRxd = (i == 0) ? uartRxd : one1;

        // Neighbor presence (always present if torus == true)
        final hasN = torus || y > 0;
        final hasS = torus || y < meshRows - 1;
        final hasW = torus || x > 0;
        final hasE = torus || x < meshCols - 1;

        final nNbr = idx(x, (y + meshRows - 1) % meshRows);
        final sNbr = idx(x, (y + 1) % meshRows);
        final wNbr = idx((x + meshCols - 1) % meshCols, y);
        final eNbr = idx((x + 1) % meshCols, y);

        // North input comes from North neighbor's South output
        final nInV = hasN ? sOut[nNbr].valid : zero1;
        final nInT = hasN ? sOut[nNbr].type : zero1;
        final nInSc = hasN ? sOut[nNbr].src : zeroId;
        final nInDc = hasN ? sOut[nNbr].dst : zeroId;
        final nInP = hasN ? sOut[nNbr].payload : zeroP;
        final nOutRdy = hasN ? nOut[i].ready : one1;

        // South input comes from South neighbor's North output
        final sInV = hasS ? nOut[sNbr].valid : zero1;
        final sInT = hasS ? nOut[sNbr].type : zero1;
        final sInSc = hasS ? nOut[sNbr].src : zeroId;
        final sInDc = hasS ? nOut[sNbr].dst : zeroId;
        final sInP = hasS ? nOut[sNbr].payload : zeroP;
        final sOutRdy = hasS ? sOut[i].ready : one1;

        // East input comes from East neighbor's West output
        final eInV = hasE ? wOut[eNbr].valid : zero1;
        final eInT = hasE ? wOut[eNbr].type : zero1;
        final eInSc = hasE ? wOut[eNbr].src : zeroId;
        final eInDc = hasE ? wOut[eNbr].dst : zeroId;
        final eInP = hasE ? wOut[eNbr].payload : zeroP;
        final eOutRdy = hasE ? eOut[i].ready : one1;

        // West input comes from West neighbor's East output
        final wInV = hasW ? eOut[wNbr].valid : zero1;
        final wInT = hasW ? eOut[wNbr].type : zero1;
        final wInSc = hasW ? eOut[wNbr].src : zeroId;
        final wInDc = hasW ? eOut[wNbr].dst : zeroId;
        final wInP = hasW ? eOut[wNbr].payload : zeroP;
        final wOutRdy = hasW ? wOut[i].ready : one1;

        if (useTileBlackbox) {
          final bb = Mr4MeshTileBlackbox(
            clk: clk,
            rstN: sysRstN,
            tileId: tileIdStrap,
            uartRxd: tileRxd,
            nInValid: nInV,
            nInType: nInT,
            nInSrc: nInSc,
            nInDst: nInDc,
            nInPayload: nInP,
            nOutReady: nOutRdy,
            sInValid: sInV,
            sInType: sInT,
            sInSrc: sInSc,
            sInDst: sInDc,
            sInPayload: sInP,
            sOutReady: sOutRdy,
            eInValid: eInV,
            eInType: eInT,
            eInSrc: eInSc,
            eInDst: eInDc,
            eInPayload: eInP,
            eOutReady: eOutRdy,
            wInValid: wInV,
            wInType: wInT,
            wInSrc: wInSc,
            wInDst: wInDc,
            wInPayload: wInP,
            wOutReady: wOutRdy,
            coreIdWidth: coreIdWidth,
            name: 'u_tile_${x}_$y',
          );
          if (hasN) sOut[nNbr].ready <= bb.nInReady;
          if (hasS) nOut[sNbr].ready <= bb.sInReady;
          if (hasE) wOut[eNbr].ready <= bb.eInReady;
          if (hasW) eOut[wNbr].ready <= bb.wInReady;

          nOut[i].valid <= bb.nOutValid;
          nOut[i].type <= bb.nOutType;
          nOut[i].src <= bb.nOutSrc;
          nOut[i].dst <= bb.nOutDst;
          nOut[i].payload <= bb.nOutPayload;

          sOut[i].valid <= bb.sOutValid;
          sOut[i].type <= bb.sOutType;
          sOut[i].src <= bb.sOutSrc;
          sOut[i].dst <= bb.sOutDst;
          sOut[i].payload <= bb.sOutPayload;

          eOut[i].valid <= bb.eOutValid;
          eOut[i].type <= bb.eOutType;
          eOut[i].src <= bb.eOutSrc;
          eOut[i].dst <= bb.eOutDst;
          eOut[i].payload <= bb.eOutPayload;

          wOut[i].valid <= bb.wOutValid;
          wOut[i].type <= bb.wOutType;
          wOut[i].src <= bb.wOutSrc;
          wOut[i].dst <= bb.wOutDst;
          wOut[i].payload <= bb.wOutPayload;

          if (i == 0) {
            uartTxdOut <= bb.uartTxd;
            debugPcOut <= bb.debugPc;
          }
        } else {
          final tile = Mr4MeshTile(
            clk: clk,
            rstN: sysRstN,
            tileId: tileIdStrap,
            uartRxd: tileRxd,
            nInValid: nInV,
            nInType: nInT,
            nInSrc: nInSc,
            nInDst: nInDc,
            nInPayload: nInP,
            nOutReady: nOutRdy,
            sInValid: sInV,
            sInType: sInT,
            sInSrc: sInSc,
            sInDst: sInDc,
            sInPayload: sInP,
            sOutReady: sOutRdy,
            eInValid: eInV,
            eInType: eInT,
            eInSrc: eInSc,
            eInDst: eInDc,
            eInPayload: eInP,
            eOutReady: eOutRdy,
            wInValid: wInV,
            wInType: wInT,
            wInSrc: wInSc,
            wInDst: wInDc,
            wInPayload: wInP,
            wOutReady: wOutRdy,
            meshCols: meshCols,
            meshRows: meshRows,
            torus: torus,
            pipelineRouter: pipelineRouter,
            nocFifoDepth: nocFifoDepth,
            config: tileConfig,
            uartDivisor: uartDivisor,
            name: 'u_tile_${x}_$y',
          );
          tiles.add(tile);

          if (hasN) sOut[nNbr].ready <= tile.nInReady;
          if (hasS) nOut[sNbr].ready <= tile.sInReady;
          if (hasE) wOut[eNbr].ready <= tile.eInReady;
          if (hasW) eOut[wNbr].ready <= tile.wInReady;

          nOut[i].valid <= tile.nOutValid;
          nOut[i].type <= tile.nOutType;
          nOut[i].src <= tile.nOutSrc;
          nOut[i].dst <= tile.nOutDst;
          nOut[i].payload <= tile.nOutPayload;

          sOut[i].valid <= tile.sOutValid;
          sOut[i].type <= tile.sOutType;
          sOut[i].src <= tile.sOutSrc;
          sOut[i].dst <= tile.sOutDst;
          sOut[i].payload <= tile.sOutPayload;

          eOut[i].valid <= tile.eOutValid;
          eOut[i].type <= tile.eOutType;
          eOut[i].src <= tile.eOutSrc;
          eOut[i].dst <= tile.eOutDst;
          eOut[i].payload <= tile.eOutPayload;

          wOut[i].valid <= tile.wOutValid;
          wOut[i].type <= tile.wOutType;
          wOut[i].src <= tile.wOutSrc;
          wOut[i].dst <= tile.wOutDst;
          wOut[i].payload <= tile.wOutPayload;

          if (i == 0) {
            uartTxdOut <= tile.uartTxd;
            debugPcOut <= tile.debugPc;
          }
        }
      }
    }
  }

  @override
  String get definitionName => name;
}
