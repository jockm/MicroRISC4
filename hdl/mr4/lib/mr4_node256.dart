// ==============================================================================
// FILE: hdl/mr4/lib/mr4_node256.dart
// Phase 4 Track M: 2-Level Hierarchical 256-Core MR4 Node (16x16 2D Mesh/Torus)
//
// Hierarchy:
//   Level 0: `mr4_mesh_tile_256` (1 core + 4 KB SRAM + 5-port MeshRouter + Boot Wave)
//   Level 1: `mr4_supertile_4x4` (4x4 = 16 tiles, 64 KB SRAM, 4-lane N/S/E/W edges)
//   Level 2: `mr4_node256_top`   (4x4 = 16 supertiles = 256 cores, 1 MB SRAM)
//
// Both ORFS hierarchical hardening and Verilator 256-core simulation use the
// exact same three compact SystemVerilog modules (`(* blackbox *)` stubs are
// guarded by `` `ifdef SYNTHESIS `` so Yosys/ORFS sees hardened macros while
// Verilator links the full 3-level hierarchy in <10 seconds).
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'constants.dart';
import 'cpu_config.dart';
import 'mr4_mesh_tile.dart';
import 'noc_cache_wrapper.dart';

class _LinkBundle {
  final Logic valid;
  final Logic type;
  final Logic src;
  final Logic dst;
  final Logic payload;
  final Logic ready;

  _LinkBundle(String name, int idWidth)
      : valid = Logic(name: '${name}_valid'),
        type = Logic(name: '${name}_type'),
        src = Logic(name: '${name}_src', width: idWidth),
        dst = Logic(name: '${name}_dst', width: idWidth),
        payload = Logic(
            name: '${name}_payload', width: MicroRISC4Constants.dataWidth),
        ready = Logic(name: '${name}_ready');
}

/// Level-1 reusable hardened 4x4 Supertile macro (`mr4_supertile_4x4`).
///
/// Instantiates 16 identical `mr4_mesh_tile_256` blocks (`u_tile_0_0..u_tile_3_3`)
/// with global 8-bit `tile_id = {supertile_y[1:0], ty[1:0], supertile_x[1:0], tx[1:0]}`
/// and exposes 4 mesh lanes + 4 boot-wave lanes on each cardinal perimeter edge.
class Mr4Supertile4x4 extends Module {
  static const int subCols = 4;
  static const int subRows = 4;
  static const int meshCols = 16;
  static const int meshRows = 16;
  static const int coreIdWidth = 8;

  final bool torus;
  final bool pipelineRouter;
  final bool pipelineNocHops;
  final bool useTileBlackbox;
  final String tileModuleName;

  Mr4Supertile4x4({
    required Logic clk,
    required Logic rstN,
    required Logic supertileX,
    required Logic supertileY,
    required Logic uartRxd,
    // 4-lane perimeter mesh inputs per cardinal edge
    required List<Logic> nInValid,
    required List<Logic> nInType,
    required List<Logic> nInSrc,
    required List<Logic> nInDst,
    required List<Logic> nInPayload,
    required List<Logic> nOutReady,
    required List<Logic> sInValid,
    required List<Logic> sInType,
    required List<Logic> sInSrc,
    required List<Logic> sInDst,
    required List<Logic> sInPayload,
    required List<Logic> sOutReady,
    required List<Logic> eInValid,
    required List<Logic> eInType,
    required List<Logic> eInSrc,
    required List<Logic> eInDst,
    required List<Logic> eInPayload,
    required List<Logic> eOutReady,
    required List<Logic> wInValid,
    required List<Logic> wInType,
    required List<Logic> wInSrc,
    required List<Logic> wInDst,
    required List<Logic> wInPayload,
    required List<Logic> wOutReady,
    // 4-lane Boot Broadcast Wave inputs on North & West perimeter edges
    required List<Logic> bwNInValid,
    required List<Logic> bwNInData,
    required List<Logic> bwWInValid,
    required List<Logic> bwWInData,
    this.torus = false,
    this.pipelineRouter = true,
    this.pipelineNocHops = false,
    this.useTileBlackbox = true,
    this.tileModuleName = 'mr4_mesh_tile_256',
    int nocFifoDepth = 16,
    CpuConfig? tileConfig,
    int? uartDivisor,
    super.name = 'mr4_supertile_4x4',
  }) {
    const dw = MicroRISC4Constants.dataWidth;
    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    supertileX = addInput('supertile_x', supertileX, width: 2);
    supertileY = addInput('supertile_y', supertileY, width: 2);
    uartRxd = addInput('uart_rxd', uartRxd);

    final uartTxdOut = addOutput('uart_txd');
    final debugPcOut = addOutput('debug_pc', width: 16);

    // Register 4-lane cardinal perimeter I/Os
    final nIV = <Logic>[];
    final nIT = <Logic>[];
    final nIS = <Logic>[];
    final nID = <Logic>[];
    final nIP = <Logic>[];
    final nOR = <Logic>[];
    final nIR = <Logic>[];
    final nOV = <Logic>[];
    final nOT = <Logic>[];
    final nOS = <Logic>[];
    final nOD = <Logic>[];
    final nOP = <Logic>[];

    final sIV = <Logic>[];
    final sIT = <Logic>[];
    final sIS = <Logic>[];
    final sID = <Logic>[];
    final sIP = <Logic>[];
    final sOR = <Logic>[];
    final sIR = <Logic>[];
    final sOV = <Logic>[];
    final sOT = <Logic>[];
    final sOS = <Logic>[];
    final sOD = <Logic>[];
    final sOP = <Logic>[];

    final eIV = <Logic>[];
    final eIT = <Logic>[];
    final eIS = <Logic>[];
    final eID = <Logic>[];
    final eIP = <Logic>[];
    final eOR = <Logic>[];
    final eIR = <Logic>[];
    final eOV = <Logic>[];
    final eOT = <Logic>[];
    final eOS = <Logic>[];
    final eOD = <Logic>[];
    final eOP = <Logic>[];

    final wIV = <Logic>[];
    final wIT = <Logic>[];
    final wIS = <Logic>[];
    final wID = <Logic>[];
    final wIP = <Logic>[];
    final wOR = <Logic>[];
    final wIR = <Logic>[];
    final wOV = <Logic>[];
    final wOT = <Logic>[];
    final wOS = <Logic>[];
    final wOD = <Logic>[];
    final wOP = <Logic>[];

    final bwNIV = <Logic>[];
    final bwNID = <Logic>[];
    final bwWIV = <Logic>[];
    final bwWID = <Logic>[];
    final bwSOV = <Logic>[];
    final bwSOD = <Logic>[];
    final bwEOV = <Logic>[];
    final bwEOD = <Logic>[];

    for (var k = 0; k < subCols; k++) {
      nIV.add(addInput('n${k}_in_valid', nInValid[k]));
      nIT.add(addInput('n${k}_in_type', nInType[k]));
      nIS.add(addInput('n${k}_in_src', nInSrc[k], width: coreIdWidth));
      nID.add(addInput('n${k}_in_dst', nInDst[k], width: coreIdWidth));
      nIP.add(addInput('n${k}_in_payload', nInPayload[k], width: dw));
      nOR.add(addInput('n${k}_out_ready', nOutReady[k]));
      nIR.add(addOutput('n${k}_in_ready'));
      nOV.add(addOutput('n${k}_out_valid'));
      nOT.add(addOutput('n${k}_out_type'));
      nOS.add(addOutput('n${k}_out_src', width: coreIdWidth));
      nOD.add(addOutput('n${k}_out_dst', width: coreIdWidth));
      nOP.add(addOutput('n${k}_out_payload', width: dw));

      sIV.add(addInput('s${k}_in_valid', sInValid[k]));
      sIT.add(addInput('s${k}_in_type', sInType[k]));
      sIS.add(addInput('s${k}_in_src', sInSrc[k], width: coreIdWidth));
      sID.add(addInput('s${k}_in_dst', sInDst[k], width: coreIdWidth));
      sIP.add(addInput('s${k}_in_payload', sInPayload[k], width: dw));
      sOR.add(addInput('s${k}_out_ready', sOutReady[k]));
      sIR.add(addOutput('s${k}_in_ready'));
      sOV.add(addOutput('s${k}_out_valid'));
      sOT.add(addOutput('s${k}_out_type'));
      sOS.add(addOutput('s${k}_out_src', width: coreIdWidth));
      sOD.add(addOutput('s${k}_out_dst', width: coreIdWidth));
      sOP.add(addOutput('s${k}_out_payload', width: dw));

      bwNIV.add(addInput('bw_n${k}_in_valid', bwNInValid[k]));
      bwNID.add(addInput('bw_n${k}_in_data', bwNInData[k], width: dw));
      bwSOV.add(addOutput('bw_s${k}_out_valid'));
      bwSOD.add(addOutput('bw_s${k}_out_data', width: dw));
    }

    for (var k = 0; k < subRows; k++) {
      eIV.add(addInput('e${k}_in_valid', eInValid[k]));
      eIT.add(addInput('e${k}_in_type', eInType[k]));
      eIS.add(addInput('e${k}_in_src', eInSrc[k], width: coreIdWidth));
      eID.add(addInput('e${k}_in_dst', eInDst[k], width: coreIdWidth));
      eIP.add(addInput('e${k}_in_payload', eInPayload[k], width: dw));
      eOR.add(addInput('e${k}_out_ready', eOutReady[k]));
      eIR.add(addOutput('e${k}_in_ready'));
      eOV.add(addOutput('e${k}_out_valid'));
      eOT.add(addOutput('e${k}_out_type'));
      eOS.add(addOutput('e${k}_out_src', width: coreIdWidth));
      eOD.add(addOutput('e${k}_out_dst', width: coreIdWidth));
      eOP.add(addOutput('e${k}_out_payload', width: dw));

      wIV.add(addInput('w${k}_in_valid', wInValid[k]));
      wIT.add(addInput('w${k}_in_type', wInType[k]));
      wIS.add(addInput('w${k}_in_src', wInSrc[k], width: coreIdWidth));
      wID.add(addInput('w${k}_in_dst', wInDst[k], width: coreIdWidth));
      wIP.add(addInput('w${k}_in_payload', wInPayload[k], width: dw));
      wOR.add(addInput('w${k}_out_ready', wOutReady[k]));
      wIR.add(addOutput('w${k}_in_ready'));
      wOV.add(addOutput('w${k}_out_valid'));
      wOT.add(addOutput('w${k}_out_type'));
      wOS.add(addOutput('w${k}_out_src', width: coreIdWidth));
      wOD.add(addOutput('w${k}_out_dst', width: coreIdWidth));
      wOP.add(addOutput('w${k}_out_payload', width: dw));

      bwWIV.add(addInput('bw_w${k}_in_valid', bwWInValid[k]));
      bwWID.add(addInput('bw_w${k}_in_data', bwWInData[k], width: dw));
      bwEOV.add(addOutput('bw_e${k}_out_valid'));
      bwEOD.add(addOutput('bw_e${k}_out_data', width: dw));
    }

    int idx(int tx, int ty) => ty * subCols + tx;
    const total = subCols * subRows;
    final tN = List.generate(total, (i) => _LinkBundle('tl_${i}_n', coreIdWidth));
    final tS = List.generate(total, (i) => _LinkBundle('tl_${i}_s', coreIdWidth));
    final tE = List.generate(total, (i) => _LinkBundle('tl_${i}_e', coreIdWidth));
    final tW = List.generate(total, (i) => _LinkBundle('tl_${i}_w', coreIdWidth));

    final bwEOutV = List.generate(total, (i) => Logic(name: 'tbw_${i}_e_v'));
    final bwEOutD =
        List.generate(total, (i) => Logic(name: 'tbw_${i}_e_d', width: dw));
    final bwSOutV = List.generate(total, (i) => Logic(name: 'tbw_${i}_s_v'));
    final bwSOutD =
        List.generate(total, (i) => Logic(name: 'tbw_${i}_s_d', width: dw));

    final one1 = Const(1);
    final sysReset = ~rstN;
    final tnOutRWire = List.generate(total, (i) => Logic(name: 't_${i}_n_or'));
    final tsOutRWire = List.generate(total, (i) => Logic(name: 't_${i}_s_or'));
    final teOutRWire = List.generate(total, (i) => Logic(name: 't_${i}_e_or'));
    final twOutRWire = List.generate(total, (i) => Logic(name: 't_${i}_w_or'));

    // Connect a tile output port to an internal link bundle, optionally
    // inserting a 1-deep RegisteredNocHop skid buffer for FF-to-FF closure.
    void connectInternalHop({
      required String name,
      required Logic outValid,
      required Logic outType,
      required Logic outSrc,
      required Logic outDst,
      required Logic outPayload,
      required Logic senderOutReady,
      required _LinkBundle bundle,
    }) {
      if (pipelineNocHops) {
        final hop = RegisteredNocHop(
          clk: clk,
          reset: sysReset,
          inValid: outValid,
          inType: outType,
          inSrcCore: outSrc,
          inDstCore: outDst,
          inPayload: outPayload,
          coreIdWidth: coreIdWidth,
          outReady: bundle.ready,
          name: name,
          definitionName: 'mr4_supertile_noc_hop',
        );
        bundle.valid <= hop.output('outValid');
        bundle.type <= hop.output('outType');
        bundle.src <= hop.output('outSrcCore');
        bundle.dst <= hop.output('outDstCore');
        bundle.payload <= hop.output('outPayload');
        senderOutReady <= hop.output('inReady');
      } else {
        bundle.valid <= outValid;
        bundle.type <= outType;
        bundle.src <= outSrc;
        bundle.dst <= outDst;
        bundle.payload <= outPayload;
        senderOutReady <= bundle.ready;
      }
    }

    // Connect a tile output port to a perimeter port, optionally inserting a
    // 1-deep RegisteredNocHop skid buffer inside Level-1 `mr4_supertile_4x4`
    // so Level-2 `mr4_node256_top` stays purely wire-only (zero CTS skew!).
    void connectPerimeterHop({
      required String name,
      required Logic outValid,
      required Logic outType,
      required Logic outSrc,
      required Logic outDst,
      required Logic outPayload,
      required Logic senderOutReady,
      required Logic extOutReady,
      required Logic extOutValid,
      required Logic extOutType,
      required Logic extOutSrc,
      required Logic extOutDst,
      required Logic extOutPayload,
    }) {
      if (pipelineNocHops) {
        final hop = RegisteredNocHop(
          clk: clk,
          reset: sysReset,
          inValid: outValid,
          inType: outType,
          inSrcCore: outSrc,
          inDstCore: outDst,
          inPayload: outPayload,
          coreIdWidth: coreIdWidth,
          outReady: extOutReady,
          name: name,
          definitionName: 'mr4_supertile_noc_hop',
        );
        extOutValid <= hop.output('outValid');
        extOutType <= hop.output('outType');
        extOutSrc <= hop.output('outSrcCore');
        extOutDst <= hop.output('outDstCore');
        extOutPayload <= hop.output('outPayload');
        senderOutReady <= hop.output('inReady');
      } else {
        extOutValid <= outValid;
        extOutType <= outType;
        extOutSrc <= outSrc;
        extOutDst <= outDst;
        extOutPayload <= outPayload;
        senderOutReady <= extOutReady;
      }
    }

    void connectPerimeterBw({
      required String name,
      required Logic inValid,
      required Logic inData,
      required Logic outValid,
      required Logic outData,
    }) {
      if (pipelineNocHops) {
        final vReg = Logic(name: '${name}_v');
        final dReg = Logic(name: '${name}_d', width: dw);
        Sequential(clk, reset: sysReset, resetValues: {
          vReg: 0,
          dReg: 0,
        }, [
          vReg < inValid,
          dReg < inData,
        ]);
        outValid <= vReg;
        outData <= dReg;
      } else {
        outValid <= inValid;
        outData <= inData;
      }
    }

    for (var ty = 0; ty < subRows; ty++) {
      for (var tx = 0; tx < subCols; tx++) {
        final i = idx(tx, ty);
        // Global tile_id = {supertile_y[1:0], ty[1:0], supertile_x[1:0], tx[1:0]}
        final tileIdStrap = [
          supertileY,
          Const(ty, width: 2),
          supertileX,
          Const(tx, width: 2),
        ].swizzle();
        final tileRxd = (tx == 0 && ty == 0) ? uartRxd : one1;

        // North port: external if ty == 0, else internal South output of (tx, ty-1)
        final tnInV = (ty == 0) ? nIV[tx] : tS[idx(tx, ty - 1)].valid;
        final tnInT = (ty == 0) ? nIT[tx] : tS[idx(tx, ty - 1)].type;
        final tnInS = (ty == 0) ? nIS[tx] : tS[idx(tx, ty - 1)].src;
        final tnInD = (ty == 0) ? nID[tx] : tS[idx(tx, ty - 1)].dst;
        final tnInP = (ty == 0) ? nIP[tx] : tS[idx(tx, ty - 1)].payload;
        final tnOutR = tnOutRWire[i];

        // South port: external if ty == 3, else internal North output of (tx, ty+1)
        final tsInV = (ty == subRows - 1) ? sIV[tx] : tN[idx(tx, ty + 1)].valid;
        final tsInT = (ty == subRows - 1) ? sIT[tx] : tN[idx(tx, ty + 1)].type;
        final tsInS = (ty == subRows - 1) ? sIS[tx] : tN[idx(tx, ty + 1)].src;
        final tsInD = (ty == subRows - 1) ? sID[tx] : tN[idx(tx, ty + 1)].dst;
        final tsInP = (ty == subRows - 1) ? sIP[tx] : tN[idx(tx, ty + 1)].payload;
        final tsOutR = tsOutRWire[i];

        // East port: external if tx == 3, else internal West output of (tx+1, ty)
        final teInV = (tx == subCols - 1) ? eIV[ty] : tW[idx(tx + 1, ty)].valid;
        final teInT = (tx == subCols - 1) ? eIT[ty] : tW[idx(tx + 1, ty)].type;
        final teInS = (tx == subCols - 1) ? eIS[ty] : tW[idx(tx + 1, ty)].src;
        final teInD = (tx == subCols - 1) ? eID[ty] : tW[idx(tx + 1, ty)].dst;
        final teInP = (tx == subCols - 1) ? eIP[ty] : tW[idx(tx + 1, ty)].payload;
        final teOutR = teOutRWire[i];

        // West port: external if tx == 0, else internal East output of (tx-1, ty)
        final twInV = (tx == 0) ? wIV[ty] : tE[idx(tx - 1, ty)].valid;
        final twInT = (tx == 0) ? wIT[ty] : tE[idx(tx - 1, ty)].type;
        final twInS = (tx == 0) ? wIS[ty] : tE[idx(tx - 1, ty)].src;
        final twInD = (tx == 0) ? wID[ty] : tE[idx(tx - 1, ty)].dst;
        final twInP = (tx == 0) ? wIP[ty] : tE[idx(tx - 1, ty)].payload;
        final twOutR = twOutRWire[i];

        // Boot Broadcast Wave inputs
        final tbwWInV = (tx == 0) ? bwWIV[ty] : bwEOutV[idx(tx - 1, ty)];
        final tbwWInD = (tx == 0) ? bwWID[ty] : bwEOutD[idx(tx - 1, ty)];
        final tbwNInV = (ty == 0) ? bwNIV[tx] : bwSOutV[idx(tx, ty - 1)];
        final tbwNInD = (ty == 0) ? bwNID[tx] : bwSOutD[idx(tx, ty - 1)];

        late final Logic nInReady;
        late final Logic nOutValid;
        late final Logic nOutType;
        late final Logic nOutSrc;
        late final Logic nOutDst;
        late final Logic nOutPayload;
        late final Logic sInReady;
        late final Logic sOutValid;
        late final Logic sOutType;
        late final Logic sOutSrc;
        late final Logic sOutDst;
        late final Logic sOutPayload;
        late final Logic eInReady;
        late final Logic eOutValid;
        late final Logic eOutType;
        late final Logic eOutSrc;
        late final Logic eOutDst;
        late final Logic eOutPayload;
        late final Logic wInReady;
        late final Logic wOutValid;
        late final Logic wOutType;
        late final Logic wOutSrc;
        late final Logic wOutDst;
        late final Logic wOutPayload;
        late final Logic tileBwEV;
        late final Logic tileBwED;
        late final Logic tileBwSV;
        late final Logic tileBwSD;
        late final Logic tileUartTxd;
        late final Logic tileDebugPc;

        if (useTileBlackbox) {
          final bb = Mr4MeshTileBlackbox(
            clk: clk,
            rstN: rstN,
            tileId: tileIdStrap,
            uartRxd: tileRxd,
            nInValid: tnInV,
            nInType: tnInT,
            nInSrc: tnInS,
            nInDst: tnInD,
            nInPayload: tnInP,
            nOutReady: tnOutR,
            sInValid: tsInV,
            sInType: tsInT,
            sInSrc: tsInS,
            sInDst: tsInD,
            sInPayload: tsInP,
            sOutReady: tsOutR,
            eInValid: teInV,
            eInType: teInT,
            eInSrc: teInS,
            eInDst: teInD,
            eInPayload: teInP,
            eOutReady: teOutR,
            wInValid: twInV,
            wInType: twInT,
            wInSrc: twInS,
            wInDst: twInD,
            wInPayload: twInP,
            wOutReady: twOutR,
            bwWInValid: tbwWInV,
            bwWInData: tbwWInD,
            bwNInValid: tbwNInV,
            bwNInData: tbwNInD,
            coreIdWidth: coreIdWidth,
            enableBootWave: true,
            tileModuleName: tileModuleName,
            ifdefSynthesisGuard: true,
            name: 'u_tile_${tx}_$ty',
          );
          nInReady = bb.nInReady;
          nOutValid = bb.nOutValid;
          nOutType = bb.nOutType;
          nOutSrc = bb.nOutSrc;
          nOutDst = bb.nOutDst;
          nOutPayload = bb.nOutPayload;
          sInReady = bb.sInReady;
          sOutValid = bb.sOutValid;
          sOutType = bb.sOutType;
          sOutSrc = bb.sOutSrc;
          sOutDst = bb.sOutDst;
          sOutPayload = bb.sOutPayload;
          eInReady = bb.eInReady;
          eOutValid = bb.eOutValid;
          eOutType = bb.eOutType;
          eOutSrc = bb.eOutSrc;
          eOutDst = bb.eOutDst;
          eOutPayload = bb.eOutPayload;
          wInReady = bb.wInReady;
          wOutValid = bb.wOutValid;
          wOutType = bb.wOutType;
          wOutSrc = bb.wOutSrc;
          wOutDst = bb.wOutDst;
          wOutPayload = bb.wOutPayload;
          tileBwEV = bb.bwEOutValid;
          tileBwED = bb.bwEOutData;
          tileBwSV = bb.bwSOutValid;
          tileBwSD = bb.bwSOutData;
          tileUartTxd = bb.uartTxd;
          tileDebugPc = bb.debugPc;
        } else {
          final tile = Mr4MeshTile(
            clk: clk,
            rstN: rstN,
            tileId: tileIdStrap,
            uartRxd: tileRxd,
            nInValid: tnInV,
            nInType: tnInT,
            nInSrc: tnInS,
            nInDst: tnInD,
            nInPayload: tnInP,
            nOutReady: tnOutR,
            sInValid: tsInV,
            sInType: tsInT,
            sInSrc: tsInS,
            sInDst: tsInD,
            sInPayload: tsInP,
            sOutReady: tsOutR,
            eInValid: teInV,
            eInType: teInT,
            eInSrc: teInS,
            eInDst: teInD,
            eInPayload: teInP,
            eOutReady: teOutR,
            wInValid: twInV,
            wInType: twInT,
            wInSrc: twInS,
            wInDst: twInD,
            wInPayload: twInP,
            wOutReady: twOutR,
            bwWInValid: tbwWInV,
            bwWInData: tbwWInD,
            bwNInValid: tbwNInV,
            bwNInData: tbwNInD,
            meshCols: meshCols,
            meshRows: meshRows,
            torus: torus,
            pipelineRouter: pipelineRouter,
            enableBootWave: true,
            tileModuleName: tileModuleName,
            nocFifoDepth: nocFifoDepth,
            config: tileConfig,
            uartDivisor: uartDivisor,
            name: 'u_tile_${tx}_$ty',
          );
          nInReady = tile.nInReady;
          nOutValid = tile.nOutValid;
          nOutType = tile.nOutType;
          nOutSrc = tile.nOutSrc;
          nOutDst = tile.nOutDst;
          nOutPayload = tile.nOutPayload;
          sInReady = tile.sInReady;
          sOutValid = tile.sOutValid;
          sOutType = tile.sOutType;
          sOutSrc = tile.sOutSrc;
          sOutDst = tile.sOutDst;
          sOutPayload = tile.sOutPayload;
          eInReady = tile.eInReady;
          eOutValid = tile.eOutValid;
          eOutType = tile.eOutType;
          eOutSrc = tile.eOutSrc;
          eOutDst = tile.eOutDst;
          eOutPayload = tile.eOutPayload;
          wInReady = tile.wInReady;
          wOutValid = tile.wOutValid;
          wOutType = tile.wOutType;
          wOutSrc = tile.wOutSrc;
          wOutDst = tile.wOutDst;
          wOutPayload = tile.wOutPayload;
          tileBwEV = tile.bwEOutValid;
          tileBwED = tile.bwEOutData;
          tileBwSV = tile.bwSOutValid;
          tileBwSD = tile.bwSOutData;
          tileUartTxd = tile.uartTxd;
          tileDebugPc = tile.debugPc;
        }

        // Wire internal bundles + perimeter outputs
        if (ty == 0) {
          nIR[tx] <= nInReady;
          connectPerimeterHop(
            name: 'phop_n_$tx',
            outValid: nOutValid,
            outType: nOutType,
            outSrc: nOutSrc,
            outDst: nOutDst,
            outPayload: nOutPayload,
            senderOutReady: tnOutRWire[i],
            extOutReady: nOR[tx],
            extOutValid: nOV[tx],
            extOutType: nOT[tx],
            extOutSrc: nOS[tx],
            extOutDst: nOD[tx],
            extOutPayload: nOP[tx],
          );
        } else {
          tS[idx(tx, ty - 1)].ready <= nInReady;
          connectInternalHop(
            name: 'thop_n_${tx}_$ty',
            outValid: nOutValid,
            outType: nOutType,
            outSrc: nOutSrc,
            outDst: nOutDst,
            outPayload: nOutPayload,
            senderOutReady: tnOutRWire[i],
            bundle: tN[i],
          );
        }

        if (ty == subRows - 1) {
          sIR[tx] <= sInReady;
          connectPerimeterHop(
            name: 'phop_s_$tx',
            outValid: sOutValid,
            outType: sOutType,
            outSrc: sOutSrc,
            outDst: sOutDst,
            outPayload: sOutPayload,
            senderOutReady: tsOutRWire[i],
            extOutReady: sOR[tx],
            extOutValid: sOV[tx],
            extOutType: sOT[tx],
            extOutSrc: sOS[tx],
            extOutDst: sOD[tx],
            extOutPayload: sOP[tx],
          );
          connectPerimeterBw(
            name: 'pbw_s_$tx',
            inValid: tileBwSV,
            inData: tileBwSD,
            outValid: bwSOV[tx],
            outData: bwSOD[tx],
          );
        } else {
          tN[idx(tx, ty + 1)].ready <= sInReady;
          connectInternalHop(
            name: 'thop_s_${tx}_$ty',
            outValid: sOutValid,
            outType: sOutType,
            outSrc: sOutSrc,
            outDst: sOutDst,
            outPayload: sOutPayload,
            senderOutReady: tsOutRWire[i],
            bundle: tS[i],
          );
          bwSOutV[i] <= tileBwSV;
          bwSOutD[i] <= tileBwSD;
        }

        if (tx == subCols - 1) {
          eIR[ty] <= eInReady;
          connectPerimeterHop(
            name: 'phop_e_$ty',
            outValid: eOutValid,
            outType: eOutType,
            outSrc: eOutSrc,
            outDst: eOutDst,
            outPayload: eOutPayload,
            senderOutReady: teOutRWire[i],
            extOutReady: eOR[ty],
            extOutValid: eOV[ty],
            extOutType: eOT[ty],
            extOutSrc: eOS[ty],
            extOutDst: eOD[ty],
            extOutPayload: eOP[ty],
          );
          connectPerimeterBw(
            name: 'pbw_e_$ty',
            inValid: tileBwEV,
            inData: tileBwED,
            outValid: bwEOV[ty],
            outData: bwEOD[ty],
          );
        } else {
          tW[idx(tx + 1, ty)].ready <= eInReady;
          connectInternalHop(
            name: 'thop_e_${tx}_$ty',
            outValid: eOutValid,
            outType: eOutType,
            outSrc: eOutSrc,
            outDst: eOutDst,
            outPayload: eOutPayload,
            senderOutReady: teOutRWire[i],
            bundle: tE[i],
          );
          bwEOutV[i] <= tileBwEV;
          bwEOutD[i] <= tileBwED;
        }

        if (tx == 0) {
          wIR[ty] <= wInReady;
          connectPerimeterHop(
            name: 'phop_w_$ty',
            outValid: wOutValid,
            outType: wOutType,
            outSrc: wOutSrc,
            outDst: wOutDst,
            outPayload: wOutPayload,
            senderOutReady: twOutRWire[i],
            extOutReady: wOR[ty],
            extOutValid: wOV[ty],
            extOutType: wOT[ty],
            extOutSrc: wOS[ty],
            extOutDst: wOD[ty],
            extOutPayload: wOP[ty],
          );
        } else {
          tE[idx(tx - 1, ty)].ready <= wInReady;
          connectInternalHop(
            name: 'thop_w_${tx}_$ty',
            outValid: wOutValid,
            outType: wOutType,
            outSrc: wOutSrc,
            outDst: wOutDst,
            outPayload: wOutPayload,
            senderOutReady: twOutRWire[i],
            bundle: tW[i],
          );
        }

        if (tx == 0 && ty == 0) {
          uartTxdOut <= tileUartTxd;
          debugPcOut <= tileDebugPc;
        }
      }
    }
  }

  @override
  String get definitionName => 'mr4_supertile_4x4';
}

/// Port-exact `` `ifdef SYNTHESIS (* blackbox *) `` stub for `mr4_supertile_4x4`.
class Mr4Supertile4x4Blackbox extends Module with SystemVerilog {
  static const int subCols = 4;
  static const int subRows = 4;
  static const int coreIdWidth = 8;

  Mr4Supertile4x4Blackbox({
    required Logic clk,
    required Logic rstN,
    required Logic supertileX,
    required Logic supertileY,
    required Logic uartRxd,
    required List<Logic> nInValid,
    required List<Logic> nInType,
    required List<Logic> nInSrc,
    required List<Logic> nInDst,
    required List<Logic> nInPayload,
    required List<Logic> nOutReady,
    required List<Logic> sInValid,
    required List<Logic> sInType,
    required List<Logic> sInSrc,
    required List<Logic> sInDst,
    required List<Logic> sInPayload,
    required List<Logic> sOutReady,
    required List<Logic> eInValid,
    required List<Logic> eInType,
    required List<Logic> eInSrc,
    required List<Logic> eInDst,
    required List<Logic> eInPayload,
    required List<Logic> eOutReady,
    required List<Logic> wInValid,
    required List<Logic> wInType,
    required List<Logic> wInSrc,
    required List<Logic> wInDst,
    required List<Logic> wInPayload,
    required List<Logic> wOutReady,
    required List<Logic> bwNInValid,
    required List<Logic> bwNInData,
    required List<Logic> bwWInValid,
    required List<Logic> bwWInData,
    super.name = 'mr4_supertile_4x4_inst',
  }) : super(definitionName: 'mr4_supertile_4x4') {
    const dw = MicroRISC4Constants.dataWidth;
    addInput('clk', clk);
    addInput('rst_n', rstN);
    addInput('supertile_x', supertileX, width: 2);
    addInput('supertile_y', supertileY, width: 2);
    addInput('uart_rxd', uartRxd);

    addOutput('uart_txd');
    addOutput('debug_pc', width: 16);

    for (var k = 0; k < subCols; k++) {
      addInput('n${k}_in_valid', nInValid[k]);
      addInput('n${k}_in_type', nInType[k]);
      addInput('n${k}_in_src', nInSrc[k], width: coreIdWidth);
      addInput('n${k}_in_dst', nInDst[k], width: coreIdWidth);
      addInput('n${k}_in_payload', nInPayload[k], width: dw);
      addInput('n${k}_out_ready', nOutReady[k]);
      addOutput('n${k}_in_ready');
      addOutput('n${k}_out_valid');
      addOutput('n${k}_out_type');
      addOutput('n${k}_out_src', width: coreIdWidth);
      addOutput('n${k}_out_dst', width: coreIdWidth);
      addOutput('n${k}_out_payload', width: dw);

      addInput('s${k}_in_valid', sInValid[k]);
      addInput('s${k}_in_type', sInType[k]);
      addInput('s${k}_in_src', sInSrc[k], width: coreIdWidth);
      addInput('s${k}_in_dst', sInDst[k], width: coreIdWidth);
      addInput('s${k}_in_payload', sInPayload[k], width: dw);
      addInput('s${k}_out_ready', sOutReady[k]);
      addOutput('s${k}_in_ready');
      addOutput('s${k}_out_valid');
      addOutput('s${k}_out_type');
      addOutput('s${k}_out_src', width: coreIdWidth);
      addOutput('s${k}_out_dst', width: coreIdWidth);
      addOutput('s${k}_out_payload', width: dw);

      addInput('bw_n${k}_in_valid', bwNInValid[k]);
      addInput('bw_n${k}_in_data', bwNInData[k], width: dw);
      addOutput('bw_s${k}_out_valid');
      addOutput('bw_s${k}_out_data', width: dw);
    }

    for (var k = 0; k < subRows; k++) {
      addInput('e${k}_in_valid', eInValid[k]);
      addInput('e${k}_in_type', eInType[k]);
      addInput('e${k}_in_src', eInSrc[k], width: coreIdWidth);
      addInput('e${k}_in_dst', eInDst[k], width: coreIdWidth);
      addInput('e${k}_in_payload', eInPayload[k], width: dw);
      addInput('e${k}_out_ready', eOutReady[k]);
      addOutput('e${k}_in_ready');
      addOutput('e${k}_out_valid');
      addOutput('e${k}_out_type');
      addOutput('e${k}_out_src', width: coreIdWidth);
      addOutput('e${k}_out_dst', width: coreIdWidth);
      addOutput('e${k}_out_payload', width: dw);

      addInput('w${k}_in_valid', wInValid[k]);
      addInput('w${k}_in_type', wInType[k]);
      addInput('w${k}_in_src', wInSrc[k], width: coreIdWidth);
      addInput('w${k}_in_dst', wInDst[k], width: coreIdWidth);
      addInput('w${k}_in_payload', wInPayload[k], width: dw);
      addInput('w${k}_out_ready', wOutReady[k]);
      addOutput('w${k}_in_ready');
      addOutput('w${k}_out_valid');
      addOutput('w${k}_out_type');
      addOutput('w${k}_out_src', width: coreIdWidth);
      addOutput('w${k}_out_dst', width: coreIdWidth);
      addOutput('w${k}_out_payload', width: dw);

      addInput('bw_w${k}_in_valid', bwWInValid[k]);
      addInput('bw_w${k}_in_data', bwWInData[k], width: dw);
      addOutput('bw_e${k}_out_valid');
      addOutput('bw_e${k}_out_data', width: dw);
    }
  }

  @override
  String get definitionName => 'mr4_supertile_4x4';

  Logic get uartTxd => output('uart_txd');
  Logic get debugPc => output('debug_pc');

  Logic port(String p, int k, String suffix) => output('$p${k}_$suffix');
  Logic bwSOutValid(int k) => output('bw_s${k}_out_valid');
  Logic bwSOutData(int k) => output('bw_s${k}_out_data');
  Logic bwEOutValid(int k) => output('bw_e${k}_out_valid');
  Logic bwEOutData(int k) => output('bw_e${k}_out_data');

  @override
  String definitionVerilog(String definitionType) {
    final buf = StringBuffer();
    buf.writeln('`ifndef MR4_HIER_SIM');
    buf.writeln('(* blackbox *)');
    buf.writeln('module mr4_supertile_4x4 (');
    buf.writeln('  input  logic clk,');
    buf.writeln('  input  logic rst_n,');
    buf.writeln('  input  logic [1:0] supertile_x,');
    buf.writeln('  input  logic [1:0] supertile_y,');
    buf.writeln('  input  logic uart_rxd,');
    for (final p in ['n', 's', 'e', 'w']) {
      for (var k = 0; k < 4; k++) {
        buf.writeln('  input  logic $p${k}_in_valid,');
        buf.writeln('  input  logic $p${k}_in_type,');
        buf.writeln('  input  logic [7:0] $p${k}_in_src,');
        buf.writeln('  input  logic [7:0] $p${k}_in_dst,');
        buf.writeln('  input  logic [15:0] $p${k}_in_payload,');
        buf.writeln('  input  logic $p${k}_out_ready,');
        buf.writeln('  output logic $p${k}_in_ready,');
        buf.writeln('  output logic $p${k}_out_valid,');
        buf.writeln('  output logic $p${k}_out_type,');
        buf.writeln('  output logic [7:0] $p${k}_out_src,');
        buf.writeln('  output logic [7:0] $p${k}_out_dst,');
        buf.writeln('  output logic [15:0] $p${k}_out_payload,');
      }
    }
    for (var k = 0; k < 4; k++) {
      buf.writeln('  input  logic bw_n${k}_in_valid,');
      buf.writeln('  input  logic [15:0] bw_n${k}_in_data,');
      buf.writeln('  input  logic bw_w${k}_in_valid,');
      buf.writeln('  input  logic [15:0] bw_w${k}_in_data,');
      buf.writeln('  output logic bw_s${k}_out_valid,');
      buf.writeln('  output logic [15:0] bw_s${k}_out_data,');
      buf.writeln('  output logic bw_e${k}_out_valid,');
      buf.writeln('  output logic [15:0] bw_e${k}_out_data,');
    }
    buf.writeln('  output logic uart_txd,');
    buf.writeln('  output logic [15:0] debug_pc');
    buf.writeln(');');
    buf.writeln('endmodule');
    buf.writeln('`endif');
    return buf.toString();
  }
}

/// Level-2 Top-Level 256-Core MR4 Node (`mr4_node256_top`).
///
/// Instantiates a 4x4 grid of hardened `mr4_supertile_4x4` macros (`u_st_0_0..u_st_3_3`),
/// totaling 256 MicroRISC4 cores + 1 MB distributed SRAM on a 16x16 2D Mesh or Torus
/// with a chip-wide 30-cycle Hardware Boot Broadcast Wave.
class Mr4Node256 extends Module {
  static const int stCols = 4;
  static const int stRows = 4;
  static const int lanes = 4;
  static const int coreIdWidth = 8;

  final bool torus;
  final bool pipelineNocHops;

  Mr4Node256({
    required Logic clk,
    required Logic rstN,
    required Logic uartRxd,
    this.torus = false,
    this.pipelineNocHops = false,
    super.name = 'mr4_node256_top',
  }) {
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

    int stIdx(int sx, int sy) => sy * stCols + sx;
    const totalSt = stCols * stRows;

    final stN = List.generate(
      totalSt,
      (i) => List.generate(lanes, (k) => _LinkBundle('st_${i}_n$k', coreIdWidth)),
    );
    final stS = List.generate(
      totalSt,
      (i) => List.generate(lanes, (k) => _LinkBundle('st_${i}_s$k', coreIdWidth)),
    );
    final stE = List.generate(
      totalSt,
      (i) => List.generate(lanes, (k) => _LinkBundle('st_${i}_e$k', coreIdWidth)),
    );
    final stW = List.generate(
      totalSt,
      (i) => List.generate(lanes, (k) => _LinkBundle('st_${i}_w$k', coreIdWidth)),
    );

    final stBwSOutV = List.generate(
      totalSt,
      (i) => List.generate(lanes, (k) => Logic(name: 'stbw_${i}_s${k}_v')),
    );
    final stBwSOutD = List.generate(
      totalSt,
      (i) => List.generate(
          lanes, (k) => Logic(name: 'stbw_${i}_s${k}_d', width: dw)),
    );
    final stBwEOutV = List.generate(
      totalSt,
      (i) => List.generate(lanes, (k) => Logic(name: 'stbw_${i}_e${k}_v')),
    );
    final stBwEOutD = List.generate(
      totalSt,
      (i) => List.generate(
          lanes, (k) => Logic(name: 'stbw_${i}_e${k}_d', width: dw)),
    );

    final zero1 = Const(0);
    final one1 = Const(1);
    final zeroId = Const(0, width: coreIdWidth);
    final zeroP = Const(0, width: dw);

    final stNOutR = List.generate(
      totalSt,
      (i) => List.generate(lanes, (k) => Logic(name: 'st_${i}_n${k}_or')),
    );
    final stSOutR = List.generate(
      totalSt,
      (i) => List.generate(lanes, (k) => Logic(name: 'st_${i}_s${k}_or')),
    );
    final stEOutR = List.generate(
      totalSt,
      (i) => List.generate(lanes, (k) => Logic(name: 'st_${i}_e${k}_or')),
    );
    final stWOutR = List.generate(
      totalSt,
      (i) => List.generate(lanes, (k) => Logic(name: 'st_${i}_w${k}_or')),
    );

    // Phase 6 (6.5d): Inter-supertile skid buffers & boot-wave FFs live
    // INSIDE Level-1 `Mr4Supertile4x4`, keeping Level-2 `Mr4Node256` purely
    // wire-only (zero loose top-level NoC FFs -> zero macro-vs-FF CTS skew!).
    void connectStHop({
      required String name,
      required bool active,
      required Logic outValid,
      required Logic outType,
      required Logic outSrc,
      required Logic outDst,
      required Logic outPayload,
      required Logic senderOutReady,
      required _LinkBundle bundle,
    }) {
      bundle.valid <= outValid;
      bundle.type <= outType;
      bundle.src <= outSrc;
      bundle.dst <= outDst;
      bundle.payload <= outPayload;
      if (active) senderOutReady <= bundle.ready;
    }

    void connectStBw({
      required String name,
      required Logic inValid,
      required Logic inData,
      required Logic outValid,
      required Logic outData,
    }) {
      outValid <= inValid;
      outData <= inData;
    }

    for (var sy = 0; sy < stRows; sy++) {
      for (var sx = 0; sx < stCols; sx++) {
        final i = stIdx(sx, sy);
        final hasN = torus || sy > 0;
        final hasS = torus || sy < stRows - 1;
        final hasW = torus || sx > 0;
        final hasE = torus || sx < stCols - 1;

        final nNbr = stIdx(sx, (sy + stRows - 1) % stRows);
        final sNbr = stIdx(sx, (sy + 1) % stRows);
        final wNbr = stIdx((sx + stCols - 1) % stCols, sy);
        final eNbr = stIdx((sx + 1) % stCols, sy);

        final bb = Mr4Supertile4x4Blackbox(
          clk: clk,
          rstN: sysRstN,
          supertileX: Const(sx, width: 2),
          supertileY: Const(sy, width: 2),
          uartRxd: (sx == 0 && sy == 0) ? uartRxd : one1,
          nInValid: List.generate(lanes, (k) => hasN ? stS[nNbr][k].valid : zero1),
          nInType: List.generate(lanes, (k) => hasN ? stS[nNbr][k].type : zero1),
          nInSrc: List.generate(lanes, (k) => hasN ? stS[nNbr][k].src : zeroId),
          nInDst: List.generate(lanes, (k) => hasN ? stS[nNbr][k].dst : zeroId),
          nInPayload: List.generate(lanes, (k) => hasN ? stS[nNbr][k].payload : zeroP),
          nOutReady: List.generate(lanes, (k) => hasN ? stNOutR[i][k] : one1),
          sInValid: List.generate(lanes, (k) => hasS ? stN[sNbr][k].valid : zero1),
          sInType: List.generate(lanes, (k) => hasS ? stN[sNbr][k].type : zero1),
          sInSrc: List.generate(lanes, (k) => hasS ? stN[sNbr][k].src : zeroId),
          sInDst: List.generate(lanes, (k) => hasS ? stN[sNbr][k].dst : zeroId),
          sInPayload: List.generate(lanes, (k) => hasS ? stN[sNbr][k].payload : zeroP),
          sOutReady: List.generate(lanes, (k) => hasS ? stSOutR[i][k] : one1),
          eInValid: List.generate(lanes, (k) => hasE ? stW[eNbr][k].valid : zero1),
          eInType: List.generate(lanes, (k) => hasE ? stW[eNbr][k].type : zero1),
          eInSrc: List.generate(lanes, (k) => hasE ? stW[eNbr][k].src : zeroId),
          eInDst: List.generate(lanes, (k) => hasE ? stW[eNbr][k].dst : zeroId),
          eInPayload: List.generate(lanes, (k) => hasE ? stW[eNbr][k].payload : zeroP),
          eOutReady: List.generate(lanes, (k) => hasE ? stEOutR[i][k] : one1),
          wInValid: List.generate(lanes, (k) => hasW ? stE[wNbr][k].valid : zero1),
          wInType: List.generate(lanes, (k) => hasW ? stE[wNbr][k].type : zero1),
          wInSrc: List.generate(lanes, (k) => hasW ? stE[wNbr][k].src : zeroId),
          wInDst: List.generate(lanes, (k) => hasW ? stE[wNbr][k].dst : zeroId),
          wInPayload: List.generate(lanes, (k) => hasW ? stE[wNbr][k].payload : zeroP),
          wOutReady: List.generate(lanes, (k) => hasW ? stWOutR[i][k] : one1),
          // Boot Broadcast Wave NEVER wraps around outer chip boundaries
          bwNInValid: List.generate(
              lanes, (k) => (sy > 0) ? stBwSOutV[stIdx(sx, sy - 1)][k] : zero1),
          bwNInData: List.generate(
              lanes, (k) => (sy > 0) ? stBwSOutD[stIdx(sx, sy - 1)][k] : zeroP),
          bwWInValid: List.generate(
              lanes, (k) => (sx > 0) ? stBwEOutV[stIdx(sx - 1, sy)][k] : zero1),
          bwWInData: List.generate(
              lanes, (k) => (sx > 0) ? stBwEOutD[stIdx(sx - 1, sy)][k] : zeroP),
          name: 'u_st_${sx}_$sy',
        );

        for (var k = 0; k < lanes; k++) {
          if (hasN) stS[nNbr][k].ready <= bb.port('n', k, 'in_ready');
          if (hasS) stN[sNbr][k].ready <= bb.port('s', k, 'in_ready');
          if (hasE) stW[eNbr][k].ready <= bb.port('e', k, 'in_ready');
          if (hasW) stE[wNbr][k].ready <= bb.port('w', k, 'in_ready');

          connectStHop(
            name: 'sthop_n_${sx}_${sy}_$k',
            active: hasN,
            outValid: bb.port('n', k, 'out_valid'),
            outType: bb.port('n', k, 'out_type'),
            outSrc: bb.port('n', k, 'out_src'),
            outDst: bb.port('n', k, 'out_dst'),
            outPayload: bb.port('n', k, 'out_payload'),
            senderOutReady: stNOutR[i][k],
            bundle: stN[i][k],
          );
          connectStHop(
            name: 'sthop_s_${sx}_${sy}_$k',
            active: hasS,
            outValid: bb.port('s', k, 'out_valid'),
            outType: bb.port('s', k, 'out_type'),
            outSrc: bb.port('s', k, 'out_src'),
            outDst: bb.port('s', k, 'out_dst'),
            outPayload: bb.port('s', k, 'out_payload'),
            senderOutReady: stSOutR[i][k],
            bundle: stS[i][k],
          );
          connectStHop(
            name: 'sthop_e_${sx}_${sy}_$k',
            active: hasE,
            outValid: bb.port('e', k, 'out_valid'),
            outType: bb.port('e', k, 'out_type'),
            outSrc: bb.port('e', k, 'out_src'),
            outDst: bb.port('e', k, 'out_dst'),
            outPayload: bb.port('e', k, 'out_payload'),
            senderOutReady: stEOutR[i][k],
            bundle: stE[i][k],
          );
          connectStHop(
            name: 'sthop_w_${sx}_${sy}_$k',
            active: hasW,
            outValid: bb.port('w', k, 'out_valid'),
            outType: bb.port('w', k, 'out_type'),
            outSrc: bb.port('w', k, 'out_src'),
            outDst: bb.port('w', k, 'out_dst'),
            outPayload: bb.port('w', k, 'out_payload'),
            senderOutReady: stWOutR[i][k],
            bundle: stW[i][k],
          );

          connectStBw(
            name: 'stbw_s_${sx}_${sy}_$k',
            inValid: bb.bwSOutValid(k),
            inData: bb.bwSOutData(k),
            outValid: stBwSOutV[i][k],
            outData: stBwSOutD[i][k],
          );
          connectStBw(
            name: 'stbw_e_${sx}_${sy}_$k',
            inValid: bb.bwEOutValid(k),
            inData: bb.bwEOutData(k),
            outValid: stBwEOutV[i][k],
            outData: stBwEOutD[i][k],
          );
        }

        if (sx == 0 && sy == 0) {
          uartTxdOut <= bb.uartTxd;
          debugPcOut <= bb.debugPc;
        }
      }
    }
  }

  @override
  String get definitionName => name;
}
