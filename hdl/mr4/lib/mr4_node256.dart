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
        final tnOutR = (ty == 0) ? nOR[tx] : tN[i].ready;

        // South port: external if ty == 3, else internal North output of (tx, ty+1)
        final tsInV = (ty == subRows - 1) ? sIV[tx] : tN[idx(tx, ty + 1)].valid;
        final tsInT = (ty == subRows - 1) ? sIT[tx] : tN[idx(tx, ty + 1)].type;
        final tsInS = (ty == subRows - 1) ? sIS[tx] : tN[idx(tx, ty + 1)].src;
        final tsInD = (ty == subRows - 1) ? sID[tx] : tN[idx(tx, ty + 1)].dst;
        final tsInP = (ty == subRows - 1) ? sIP[tx] : tN[idx(tx, ty + 1)].payload;
        final tsOutR = (ty == subRows - 1) ? sOR[tx] : tS[i].ready;

        // East port: external if tx == 3, else internal West output of (tx+1, ty)
        final teInV = (tx == subCols - 1) ? eIV[ty] : tW[idx(tx + 1, ty)].valid;
        final teInT = (tx == subCols - 1) ? eIT[ty] : tW[idx(tx + 1, ty)].type;
        final teInS = (tx == subCols - 1) ? eIS[ty] : tW[idx(tx + 1, ty)].src;
        final teInD = (tx == subCols - 1) ? eID[ty] : tW[idx(tx + 1, ty)].dst;
        final teInP = (tx == subCols - 1) ? eIP[ty] : tW[idx(tx + 1, ty)].payload;
        final teOutR = (tx == subCols - 1) ? eOR[ty] : tE[i].ready;

        // West port: external if tx == 0, else internal East output of (tx-1, ty)
        final twInV = (tx == 0) ? wIV[ty] : tE[idx(tx - 1, ty)].valid;
        final twInT = (tx == 0) ? wIT[ty] : tE[idx(tx - 1, ty)].type;
        final twInS = (tx == 0) ? wIS[ty] : tE[idx(tx - 1, ty)].src;
        final twInD = (tx == 0) ? wID[ty] : tE[idx(tx - 1, ty)].dst;
        final twInP = (tx == 0) ? wIP[ty] : tE[idx(tx - 1, ty)].payload;
        final twOutR = (tx == 0) ? wOR[ty] : tW[i].ready;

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
          nOV[tx] <= nOutValid;
          nOT[tx] <= nOutType;
          nOS[tx] <= nOutSrc;
          nOD[tx] <= nOutDst;
          nOP[tx] <= nOutPayload;
        } else {
          tS[idx(tx, ty - 1)].ready <= nInReady;
          tN[i].valid <= nOutValid;
          tN[i].type <= nOutType;
          tN[i].src <= nOutSrc;
          tN[i].dst <= nOutDst;
          tN[i].payload <= nOutPayload;
        }

        if (ty == subRows - 1) {
          sIR[tx] <= sInReady;
          sOV[tx] <= sOutValid;
          sOT[tx] <= sOutType;
          sOS[tx] <= sOutSrc;
          sOD[tx] <= sOutDst;
          sOP[tx] <= sOutPayload;
          bwSOV[tx] <= tileBwSV;
          bwSOD[tx] <= tileBwSD;
        } else {
          tN[idx(tx, ty + 1)].ready <= sInReady;
          tS[i].valid <= sOutValid;
          tS[i].type <= sOutType;
          tS[i].src <= sOutSrc;
          tS[i].dst <= sOutDst;
          tS[i].payload <= sOutPayload;
          bwSOutV[i] <= tileBwSV;
          bwSOutD[i] <= tileBwSD;
        }

        if (tx == subCols - 1) {
          eIR[ty] <= eInReady;
          eOV[ty] <= eOutValid;
          eOT[ty] <= eOutType;
          eOS[ty] <= eOutSrc;
          eOD[ty] <= eOutDst;
          eOP[ty] <= eOutPayload;
          bwEOV[ty] <= tileBwEV;
          bwEOD[ty] <= tileBwED;
        } else {
          tW[idx(tx + 1, ty)].ready <= eInReady;
          tE[i].valid <= eOutValid;
          tE[i].type <= eOutType;
          tE[i].src <= eOutSrc;
          tE[i].dst <= eOutDst;
          tE[i].payload <= eOutPayload;
          bwEOutV[i] <= tileBwEV;
          bwEOutD[i] <= tileBwED;
        }

        if (tx == 0) {
          wIR[ty] <= wInReady;
          wOV[ty] <= wOutValid;
          wOT[ty] <= wOutType;
          wOS[ty] <= wOutSrc;
          wOD[ty] <= wOutDst;
          wOP[ty] <= wOutPayload;
        } else {
          tE[idx(tx - 1, ty)].ready <= wInReady;
          tW[i].valid <= wOutValid;
          tW[i].type <= wOutType;
          tW[i].src <= wOutSrc;
          tW[i].dst <= wOutDst;
          tW[i].payload <= wOutPayload;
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

  Mr4Node256({
    required Logic clk,
    required Logic rstN,
    required Logic uartRxd,
    this.torus = false,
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
          nOutReady: List.generate(lanes, (k) => hasN ? stN[i][k].ready : one1),
          sInValid: List.generate(lanes, (k) => hasS ? stN[sNbr][k].valid : zero1),
          sInType: List.generate(lanes, (k) => hasS ? stN[sNbr][k].type : zero1),
          sInSrc: List.generate(lanes, (k) => hasS ? stN[sNbr][k].src : zeroId),
          sInDst: List.generate(lanes, (k) => hasS ? stN[sNbr][k].dst : zeroId),
          sInPayload: List.generate(lanes, (k) => hasS ? stN[sNbr][k].payload : zeroP),
          sOutReady: List.generate(lanes, (k) => hasS ? stS[i][k].ready : one1),
          eInValid: List.generate(lanes, (k) => hasE ? stW[eNbr][k].valid : zero1),
          eInType: List.generate(lanes, (k) => hasE ? stW[eNbr][k].type : zero1),
          eInSrc: List.generate(lanes, (k) => hasE ? stW[eNbr][k].src : zeroId),
          eInDst: List.generate(lanes, (k) => hasE ? stW[eNbr][k].dst : zeroId),
          eInPayload: List.generate(lanes, (k) => hasE ? stW[eNbr][k].payload : zeroP),
          eOutReady: List.generate(lanes, (k) => hasE ? stE[i][k].ready : one1),
          wInValid: List.generate(lanes, (k) => hasW ? stE[wNbr][k].valid : zero1),
          wInType: List.generate(lanes, (k) => hasW ? stE[wNbr][k].type : zero1),
          wInSrc: List.generate(lanes, (k) => hasW ? stE[wNbr][k].src : zeroId),
          wInDst: List.generate(lanes, (k) => hasW ? stE[wNbr][k].dst : zeroId),
          wInPayload: List.generate(lanes, (k) => hasW ? stE[wNbr][k].payload : zeroP),
          wOutReady: List.generate(lanes, (k) => hasW ? stW[i][k].ready : one1),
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

          stN[i][k].valid <= bb.port('n', k, 'out_valid');
          stN[i][k].type <= bb.port('n', k, 'out_type');
          stN[i][k].src <= bb.port('n', k, 'out_src');
          stN[i][k].dst <= bb.port('n', k, 'out_dst');
          stN[i][k].payload <= bb.port('n', k, 'out_payload');

          stS[i][k].valid <= bb.port('s', k, 'out_valid');
          stS[i][k].type <= bb.port('s', k, 'out_type');
          stS[i][k].src <= bb.port('s', k, 'out_src');
          stS[i][k].dst <= bb.port('s', k, 'out_dst');
          stS[i][k].payload <= bb.port('s', k, 'out_payload');

          stE[i][k].valid <= bb.port('e', k, 'out_valid');
          stE[i][k].type <= bb.port('e', k, 'out_type');
          stE[i][k].src <= bb.port('e', k, 'out_src');
          stE[i][k].dst <= bb.port('e', k, 'out_dst');
          stE[i][k].payload <= bb.port('e', k, 'out_payload');

          stW[i][k].valid <= bb.port('w', k, 'out_valid');
          stW[i][k].type <= bb.port('w', k, 'out_type');
          stW[i][k].src <= bb.port('w', k, 'out_src');
          stW[i][k].dst <= bb.port('w', k, 'out_dst');
          stW[i][k].payload <= bb.port('w', k, 'out_payload');

          stBwSOutV[i][k] <= bb.bwSOutValid(k);
          stBwSOutD[i][k] <= bb.bwSOutData(k);
          stBwEOutV[i][k] <= bb.bwEOutValid(k);
          stBwEOutD[i][k] <= bb.bwEOutData(k);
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
