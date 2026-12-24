import 'dart:async';
import 'dart:io';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/memory_factory.dart';
import 'package:microrisc4_rohd/mr4_mesh_tile.dart';
import 'package:microrisc4_rohd/mr4_node_gateway.dart';

/// Complete 4-Node (2x2 Nodes x 2x2 CPU Tiles = 16 full MicroRISC4 cores)
/// interconnected strictly via `Mr4NodeGateway` credit-based 2-VC edge links
/// and spanning-tree Boot Broadcast Wave passthrough.
class _Mr4Cluster4CpuNode extends Module {
  late final List<Mr4MeshTile> tiles;
  late final Mr4NodeGateway gwN;
  late final Mr4NodeGateway gwS;
  late final Mr4NodeGateway gwE;
  late final Mr4NodeGateway gwW;

  _Mr4Cluster4CpuNode({
    required Logic clk,
    required Logic rstN,
    required Logic nodeId,
    required Logic uartRxd,
    required CpuConfig tileConfig,
    required int uartDivisor,
    // Off-chip credit links
    required Logic nRxValid,
    required Logic nRxVc,
    required Logic nRxType,
    required Logic nRxSrc,
    required Logic nRxDst,
    required Logic nRxPayload,
    required Logic nRxCreditReturn,
    required Logic sRxValid,
    required Logic sRxVc,
    required Logic sRxType,
    required Logic sRxSrc,
    required Logic sRxDst,
    required Logic sRxPayload,
    required Logic sRxCreditReturn,
    required Logic eRxValid,
    required Logic eRxVc,
    required Logic eRxType,
    required Logic eRxSrc,
    required Logic eRxDst,
    required Logic eRxPayload,
    required Logic eRxCreditReturn,
    required Logic wRxValid,
    required Logic wRxVc,
    required Logic wRxType,
    required Logic wRxSrc,
    required Logic wRxDst,
    required Logic wRxPayload,
    required Logic wRxCreditReturn,
    // Inter-node Boot Broadcast Wave inputs (N & W)
    required Logic bwNInValid,
    required Logic bwNInData,
    required Logic bwWInValid,
    required Logic bwWInData,
    super.name = 'mr4_cluster4_node',
  }) {
    const tileCols = 2;
    const tileRows = 2;
    const clusterCols = 2;
    const clusterRows = 2;
    const total = tileCols * tileRows;
    const idW = 4; // {ny[0], nx[0], ty[0], tx[0]}
    const dw = 16;

    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    final sysReset = ~rstN;
    nodeId = addInput('node_id', nodeId, width: 2);
    uartRxd = addInput('uart_rxd', uartRxd);

    final rxV = [
      addInput('n_rx_valid', nRxValid),
      addInput('s_rx_valid', sRxValid),
      addInput('e_rx_valid', eRxValid),
      addInput('w_rx_valid', wRxValid),
    ];
    final rxVc = [
      addInput('n_rx_vc', nRxVc),
      addInput('s_rx_vc', sRxVc),
      addInput('e_rx_vc', eRxVc),
      addInput('w_rx_vc', wRxVc),
    ];
    final rxT = [
      addInput('n_rx_type', nRxType),
      addInput('s_rx_type', sRxType),
      addInput('e_rx_type', eRxType),
      addInput('w_rx_type', wRxType),
    ];
    final rxS = [
      addInput('n_rx_src', nRxSrc, width: idW),
      addInput('s_rx_src', sRxSrc, width: idW),
      addInput('e_rx_src', eRxSrc, width: idW),
      addInput('w_rx_src', wRxSrc, width: idW),
    ];
    final rxD = [
      addInput('n_rx_dst', nRxDst, width: idW),
      addInput('s_rx_dst', sRxDst, width: idW),
      addInput('e_rx_dst', eRxDst, width: idW),
      addInput('w_rx_dst', wRxDst, width: idW),
    ];
    final rxP = [
      addInput('n_rx_payload', nRxPayload, width: dw),
      addInput('s_rx_payload', sRxPayload, width: dw),
      addInput('e_rx_payload', eRxPayload, width: dw),
      addInput('w_rx_payload', wRxPayload, width: dw),
    ];
    final rxCR = [
      addInput('n_rx_credit_return', nRxCreditReturn, width: 2),
      addInput('s_rx_credit_return', sRxCreditReturn, width: 2),
      addInput('e_rx_credit_return', eRxCreditReturn, width: 2),
      addInput('w_rx_credit_return', wRxCreditReturn, width: 2),
    ];

    bwNInValid = addInput('bw_n_in_valid', bwNInValid);
    bwNInData = addInput('bw_n_in_data', bwNInData, width: dw);
    bwWInValid = addInput('bw_w_in_valid', bwWInValid);
    bwWInData = addInput('bw_w_in_data', bwWInData, width: dw);

    int idx(int tx, int ty) => ty * tileCols + tx;

    // Late-bound tile link placeholders
    final nIV = List.generate(total, (i) => Logic(name: 't${i}_niv'));
    final nIT = List.generate(total, (i) => Logic(name: 't${i}_nit'));
    final nIS = List.generate(total, (i) => Logic(name: 't${i}_nis', width: idW));
    final nID = List.generate(total, (i) => Logic(name: 't${i}_nid', width: idW));
    final nIP = List.generate(total, (i) => Logic(name: 't${i}_nip', width: dw));
    final nOR = List.generate(total, (i) => Logic(name: 't${i}_nor'));

    final sIV = List.generate(total, (i) => Logic(name: 't${i}_siv'));
    final sIT = List.generate(total, (i) => Logic(name: 't${i}_sit'));
    final sIS = List.generate(total, (i) => Logic(name: 't${i}_sis', width: idW));
    final sID = List.generate(total, (i) => Logic(name: 't${i}_sid', width: idW));
    final sIP = List.generate(total, (i) => Logic(name: 't${i}_sip', width: dw));
    final sOR = List.generate(total, (i) => Logic(name: 't${i}_sor'));

    final eIV = List.generate(total, (i) => Logic(name: 't${i}_eiv'));
    final eIT = List.generate(total, (i) => Logic(name: 't${i}_eit'));
    final eIS = List.generate(total, (i) => Logic(name: 't${i}_eis', width: idW));
    final eID = List.generate(total, (i) => Logic(name: 't${i}_eid', width: idW));
    final eIP = List.generate(total, (i) => Logic(name: 't${i}_eip', width: dw));
    final eOR = List.generate(total, (i) => Logic(name: 't${i}_eor'));

    final wIV = List.generate(total, (i) => Logic(name: 't${i}_wiv'));
    final wIT = List.generate(total, (i) => Logic(name: 't${i}_wit'));
    final wIS = List.generate(total, (i) => Logic(name: 't${i}_wis', width: idW));
    final wID = List.generate(total, (i) => Logic(name: 't${i}_wid', width: idW));
    final wIP = List.generate(total, (i) => Logic(name: 't${i}_wip', width: dw));
    final wOR = List.generate(total, (i) => Logic(name: 't${i}_wor'));

    final bwNV = List.generate(total, (i) => Logic(name: 't${i}_bwnv'));
    final bwND = List.generate(total, (i) => Logic(name: 't${i}_bwnd', width: dw));
    final bwWV = List.generate(total, (i) => Logic(name: 't${i}_bwwv'));
    final bwWD = List.generate(total, (i) => Logic(name: 't${i}_bwwd', width: dw));

    tiles = [];
    for (var ty = 0; ty < tileRows; ty++) {
      for (var tx = 0; tx < tileCols; tx++) {
        final i = idx(tx, ty);
        final localId = (ty << 1) | tx;
        tiles.add(Mr4MeshTile(
          clk: clk,
          rstN: rstN,
          tileId: Const(localId, width: 2),
          nodeId: nodeId,
          enableClusterRouting: true,
          clusterCols: clusterCols,
          clusterRows: clusterRows,
          uartRxd: i == 0 ? uartRxd : Const(1),
          meshCols: tileCols,
          meshRows: tileRows,
          torus: false,
          pipelineRouter: false,
          enableBootWave: true,
          nocFifoDepth: 16,
          config: tileConfig,
          uartDivisor: uartDivisor,
          nInValid: nIV[i],
          nInType: nIT[i],
          nInSrc: nIS[i],
          nInDst: nID[i],
          nInPayload: nIP[i],
          nOutReady: nOR[i],
          sInValid: sIV[i],
          sInType: sIT[i],
          sInSrc: sIS[i],
          sInDst: sID[i],
          sInPayload: sIP[i],
          sOutReady: sOR[i],
          eInValid: eIV[i],
          eInType: eIT[i],
          eInSrc: eIS[i],
          eInDst: eID[i],
          eInPayload: eIP[i],
          eOutReady: eOR[i],
          wInValid: wIV[i],
          wInType: wIT[i],
          wInSrc: wIS[i],
          wInDst: wID[i],
          wInPayload: wIP[i],
          wOutReady: wOR[i],
          bwNInValid: bwNV[i],
          bwNInData: bwND[i],
          bwWInValid: bwWV[i],
          bwWInData: bwWD[i],
          name: 'tile_${tx}_$ty',
        ));
      }
    }

    // Internal 2x2 tile mesh & boot broadcast wave wiring
    for (var ty = 0; ty < tileRows; ty++) {
      for (var tx = 0; tx < tileCols; tx++) {
        final i = idx(tx, ty);
        if (ty > 0) {
          final n = idx(tx, ty - 1);
          nIV[i] <= tiles[n].sOutValid;
          nIT[i] <= tiles[n].sOutType;
          nIS[i] <= tiles[n].sOutSrc;
          nID[i] <= tiles[n].sOutDst;
          nIP[i] <= tiles[n].sOutPayload;
          nOR[i] <= tiles[n].sInReady;
          bwNV[i] <= tiles[n].bwSOutValid;
          bwND[i] <= tiles[n].bwSOutData;
        } else {
          // Top-row tile (0,0) gets inter-node boot wave from North gateway
          // when this node is in column 0 (ny > 0), or West gateway when ny == 0.
          bwNV[i] <= ((tx == 0) ? bwNInValid : Const(0));
          bwND[i] <= ((tx == 0) ? bwNInData : Const(0, width: dw));
        }
        if (ty < tileRows - 1) {
          final s = idx(tx, ty + 1);
          sIV[i] <= tiles[s].nOutValid;
          sIT[i] <= tiles[s].nOutType;
          sIS[i] <= tiles[s].nOutSrc;
          sID[i] <= tiles[s].nOutDst;
          sIP[i] <= tiles[s].nOutPayload;
          sOR[i] <= tiles[s].nInReady;
        }
        if (tx < tileCols - 1) {
          final e = idx(tx + 1, ty);
          eIV[i] <= tiles[e].wOutValid;
          eIT[i] <= tiles[e].wOutType;
          eIS[i] <= tiles[e].wOutSrc;
          eID[i] <= tiles[e].wOutDst;
          eIP[i] <= tiles[e].wOutPayload;
          eOR[i] <= tiles[e].wInReady;
        }
        if (tx > 0) {
          final w = idx(tx - 1, ty);
          wIV[i] <= tiles[w].eOutValid;
          wIT[i] <= tiles[w].eOutType;
          wIS[i] <= tiles[w].eOutSrc;
          wID[i] <= tiles[w].eOutDst;
          wIP[i] <= tiles[w].eOutPayload;
          wOR[i] <= tiles[w].eInReady;
          bwWV[i] <= tiles[w].bwEOutValid;
          bwWD[i] <= tiles[w].bwEOutData;
        } else {
          // Row-0 tile (0,0) can also accept West inter-node boot wave
          bwWV[i] <= ((ty == 0) ? bwWInValid : Const(0));
          bwWD[i] <= ((ty == 0) ? bwWInData : Const(0, width: dw));
        }
      }
    }

    // Note: Inside Mr4MeshTile (top row), bwRegValidQ selects bwWInV when isTopRow.
    // For col-0 nodes (ny > 0, nx == 0), tile (0,0) receives its inter-node boot wave
    // on West via OR with bwNInValid so both row-0 (from West) and col-0 (from North)
    // root tiles pick up the spanning-tree broadcast wave seamlessly!
    // (For Node (0,0), both bwWInValid and bwNInValid are tied to 0.)

    // Perimeter N/S/E/W Gateways (laneCount = 2)
    gwN = Mr4NodeGateway(
      clk: clk,
      reset: sysReset,
      laneCount: 2,
      idWidth: idW,
      tileXWidth: 1,
      tileYWidth: 1,
      vcDepth: 4,
      maxCredits: 4,
      dispatchOnX: true,
      edgeInValid: [tiles[idx(0, 0)].nOutValid, tiles[idx(1, 0)].nOutValid],
      edgeInType: [tiles[idx(0, 0)].nOutType, tiles[idx(1, 0)].nOutType],
      edgeInSrc: [tiles[idx(0, 0)].nOutSrc, tiles[idx(1, 0)].nOutSrc],
      edgeInDst: [tiles[idx(0, 0)].nOutDst, tiles[idx(1, 0)].nOutDst],
      edgeInPayload: [tiles[idx(0, 0)].nOutPayload, tiles[idx(1, 0)].nOutPayload],
      edgeOutReady: [tiles[idx(0, 0)].nInReady, tiles[idx(1, 0)].nInReady],
      rxValid: rxV[0],
      rxVc: rxVc[0],
      rxType: rxT[0],
      rxSrc: rxS[0],
      rxDst: rxD[0],
      rxPayload: rxP[0],
      rxCreditReturn: rxCR[0],
      name: 'gw_n',
    );
    for (var tx = 0; tx < 2; tx++) {
      final i = idx(tx, 0);
      nOR[i] <= gwN.edgeInReady(tx);
      nIV[i] <= gwN.edgeOutValid(tx);
      nIT[i] <= gwN.edgeOutType(tx);
      nIS[i] <= gwN.edgeOutSrc(tx);
      nID[i] <= gwN.edgeOutDst(tx);
      nIP[i] <= gwN.edgeOutPayload(tx);
    }

    gwS = Mr4NodeGateway(
      clk: clk,
      reset: sysReset,
      laneCount: 2,
      idWidth: idW,
      tileXWidth: 1,
      tileYWidth: 1,
      vcDepth: 4,
      maxCredits: 4,
      dispatchOnX: true,
      edgeInValid: [tiles[idx(0, 1)].sOutValid, tiles[idx(1, 1)].sOutValid],
      edgeInType: [tiles[idx(0, 1)].sOutType, tiles[idx(1, 1)].sOutType],
      edgeInSrc: [tiles[idx(0, 1)].sOutSrc, tiles[idx(1, 1)].sOutSrc],
      edgeInDst: [tiles[idx(0, 1)].sOutDst, tiles[idx(1, 1)].sOutDst],
      edgeInPayload: [tiles[idx(0, 1)].sOutPayload, tiles[idx(1, 1)].sOutPayload],
      edgeOutReady: [tiles[idx(0, 1)].sInReady, tiles[idx(1, 1)].sInReady],
      rxValid: rxV[1],
      rxVc: rxVc[1],
      rxType: rxT[1],
      rxSrc: rxS[1],
      rxDst: rxD[1],
      rxPayload: rxP[1],
      rxCreditReturn: rxCR[1],
      name: 'gw_s',
    );
    for (var tx = 0; tx < 2; tx++) {
      final i = idx(tx, 1);
      sOR[i] <= gwS.edgeInReady(tx);
      sIV[i] <= gwS.edgeOutValid(tx);
      sIT[i] <= gwS.edgeOutType(tx);
      sIS[i] <= gwS.edgeOutSrc(tx);
      sID[i] <= gwS.edgeOutDst(tx);
      sIP[i] <= gwS.edgeOutPayload(tx);
    }

    gwE = Mr4NodeGateway(
      clk: clk,
      reset: sysReset,
      laneCount: 2,
      idWidth: idW,
      tileXWidth: 1,
      tileYWidth: 1,
      vcDepth: 4,
      maxCredits: 4,
      dispatchOnX: false,
      edgeInValid: [tiles[idx(1, 0)].eOutValid, tiles[idx(1, 1)].eOutValid],
      edgeInType: [tiles[idx(1, 0)].eOutType, tiles[idx(1, 1)].eOutType],
      edgeInSrc: [tiles[idx(1, 0)].eOutSrc, tiles[idx(1, 1)].eOutSrc],
      edgeInDst: [tiles[idx(1, 0)].eOutDst, tiles[idx(1, 1)].eOutDst],
      edgeInPayload: [tiles[idx(1, 0)].eOutPayload, tiles[idx(1, 1)].eOutPayload],
      edgeOutReady: [tiles[idx(1, 0)].eInReady, tiles[idx(1, 1)].eInReady],
      rxValid: rxV[2],
      rxVc: rxVc[2],
      rxType: rxT[2],
      rxSrc: rxS[2],
      rxDst: rxD[2],
      rxPayload: rxP[2],
      rxCreditReturn: rxCR[2],
      name: 'gw_e',
    );
    for (var ty = 0; ty < 2; ty++) {
      final i = idx(1, ty);
      eOR[i] <= gwE.edgeInReady(ty);
      eIV[i] <= gwE.edgeOutValid(ty);
      eIT[i] <= gwE.edgeOutType(ty);
      eIS[i] <= gwE.edgeOutSrc(ty);
      eID[i] <= gwE.edgeOutDst(ty);
      eIP[i] <= gwE.edgeOutPayload(ty);
    }

    gwW = Mr4NodeGateway(
      clk: clk,
      reset: sysReset,
      laneCount: 2,
      idWidth: idW,
      tileXWidth: 1,
      tileYWidth: 1,
      vcDepth: 4,
      maxCredits: 4,
      dispatchOnX: false,
      edgeInValid: [tiles[idx(0, 0)].wOutValid, tiles[idx(0, 1)].wOutValid],
      edgeInType: [tiles[idx(0, 0)].wOutType, tiles[idx(0, 1)].wOutType],
      edgeInSrc: [tiles[idx(0, 0)].wOutSrc, tiles[idx(0, 1)].wOutSrc],
      edgeInDst: [tiles[idx(0, 0)].wOutDst, tiles[idx(0, 1)].wOutDst],
      edgeInPayload: [tiles[idx(0, 0)].wOutPayload, tiles[idx(0, 1)].wOutPayload],
      edgeOutReady: [tiles[idx(0, 0)].wInReady, tiles[idx(0, 1)].wInReady],
      rxValid: rxV[3],
      rxVc: rxVc[3],
      rxType: rxT[3],
      rxSrc: rxS[3],
      rxDst: rxD[3],
      rxPayload: rxP[3],
      rxCreditReturn: rxCR[3],
      name: 'gw_w',
    );
    for (var ty = 0; ty < 2; ty++) {
      final i = idx(0, ty);
      wOR[i] <= gwW.edgeInReady(ty);
      wIV[i] <= gwW.edgeOutValid(ty);
      wIT[i] <= gwW.edgeOutType(ty);
      wIS[i] <= gwW.edgeOutSrc(ty);
      wID[i] <= gwW.edgeOutDst(ty);
      wIP[i] <= gwW.edgeOutPayload(ty);
    }

    // Export UART TX and off-chip credit links + East/South boot wave outputs
    addOutput('uart_txd') <= tiles[0].output('uart_txd');
    addOutput('bw_e_out_valid') <= tiles[idx(1, 0)].bwEOutValid;
    addOutput('bw_e_out_data', width: dw) <= tiles[idx(1, 0)].bwEOutData;
    addOutput('bw_s_out_valid') <= tiles[idx(0, 1)].bwSOutValid;
    addOutput('bw_s_out_data', width: dw) <= tiles[idx(0, 1)].bwSOutData;

    const dirNames = ['n', 's', 'e', 'w'];
    final gws = [gwN, gwS, gwE, gwW];
    for (var d = 0; d < 4; d++) {
      final p = dirNames[d];
      addOutput('${p}_tx_valid') <= gws[d].txValid;
      addOutput('${p}_tx_vc') <= gws[d].txVc;
      addOutput('${p}_tx_type') <= gws[d].txType;
      addOutput('${p}_tx_src', width: idW) <= gws[d].txSrc;
      addOutput('${p}_tx_dst', width: idW) <= gws[d].txDst;
      addOutput('${p}_tx_payload', width: dw) <= gws[d].txPayload;
      addOutput('${p}_tx_credit_return', width: 2) <= gws[d].txCreditReturn;
    }
  }

  Logic txValid(String dir) => output('${dir}_tx_valid');
  Logic txVc(String dir) => output('${dir}_tx_vc');
  Logic txType(String dir) => output('${dir}_tx_type');
  Logic txSrc(String dir) => output('${dir}_tx_src');
  Logic txDst(String dir) => output('${dir}_tx_dst');
  Logic txPayload(String dir) => output('${dir}_tx_payload');
  Logic txCreditReturn(String dir) => output('${dir}_tx_credit_return');
}

void main() {
  test('Stage PS-2: 4-Node (16 full CPU cores) executes node256_boot.asm across Mr4NodeGateway links',
      () async {
    await Simulator.reset();
    final hexFile = File('../../build/asic_node256_asap7/node256_boot.hex');
    expect(hexFile.existsSync(), isTrue, reason: 'node256_boot.hex must exist');

    final romWords = MemoryFactory.loadBootRomFromHex(
      hexFile.path,
      baseAddr: 0x0100,
      wordCount: 512,
    );

    final tileCfg = CpuConfig(
      coreId: 0,
      enableCpuid: true,
      enableUart: true,
      enableCrossTraps: true,
      enableEpc: true,
      enableNoc: true,
      isPipelined: true,
      memReadLatency: 1,
      memoryTarget: MemoryTarget.asicFlop,
      bootRomBase: 0x0100,
      bootRomWords: romWords,
      clkFreqMhz: 100,
      trapTableBase: 0x0100,
      memWords: 1024,
    );

    final clk = SimpleClockGenerator(10).clk;
    final rstN = Logic(name: 'rst_n');
    final uartRxd = Logic(name: 'uart_rxd');

    const nodeCount = 4;
    int nodeIdx(int nx, int ny) => ny * 2 + nx;

    final nRxV = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxv'));
    final nRxVc = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxvc'));
    final nRxT = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxt'));
    final nRxS = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxs', width: 4));
    final nRxD = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxd', width: 4));
    final nRxP = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxp', width: 16));
    final nRxCR = List.generate(nodeCount, (n) => Logic(name: 'n${n}_nrxcr', width: 2));

    final sRxV = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxv'));
    final sRxVc = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxvc'));
    final sRxT = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxt'));
    final sRxS = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxs', width: 4));
    final sRxD = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxd', width: 4));
    final sRxP = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxp', width: 16));
    final sRxCR = List.generate(nodeCount, (n) => Logic(name: 'n${n}_srxcr', width: 2));

    final eRxV = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxv'));
    final eRxVc = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxvc'));
    final eRxT = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxt'));
    final eRxS = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxs', width: 4));
    final eRxD = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxd', width: 4));
    final eRxP = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxp', width: 16));
    final eRxCR = List.generate(nodeCount, (n) => Logic(name: 'n${n}_erxcr', width: 2));

    final wRxV = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxv'));
    final wRxVc = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxvc'));
    final wRxT = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxt'));
    final wRxS = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxs', width: 4));
    final wRxD = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxd', width: 4));
    final wRxP = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxp', width: 16));
    final wRxCR = List.generate(nodeCount, (n) => Logic(name: 'n${n}_wrxcr', width: 2));

    final bwNIV = List.generate(nodeCount, (n) => Logic(name: 'n${n}_bwniv'));
    final bwNID = List.generate(nodeCount, (n) => Logic(name: 'n${n}_bwnid', width: 16));
    final bwWIV = List.generate(nodeCount, (n) => Logic(name: 'n${n}_bwwiv'));
    final bwWID = List.generate(nodeCount, (n) => Logic(name: 'n${n}_bwwid', width: 16));

    final nodes = <_Mr4Cluster4CpuNode>[];
    for (var ny = 0; ny < 2; ny++) {
      for (var nx = 0; nx < 2; nx++) {
        final n = nodeIdx(nx, ny);
        final nid = (ny << 1) | nx;
        nodes.add(_Mr4Cluster4CpuNode(
          clk: clk,
          rstN: rstN,
          nodeId: Const(nid, width: 2),
          uartRxd: n == 0 ? uartRxd : Const(1),
          tileConfig: tileCfg,
          uartDivisor: 2,
          nRxValid: nRxV[n],
          nRxVc: nRxVc[n],
          nRxType: nRxT[n],
          nRxSrc: nRxS[n],
          nRxDst: nRxD[n],
          nRxPayload: nRxP[n],
          nRxCreditReturn: nRxCR[n],
          sRxValid: sRxV[n],
          sRxVc: sRxVc[n],
          sRxType: sRxT[n],
          sRxSrc: sRxS[n],
          sRxDst: sRxD[n],
          sRxPayload: sRxP[n],
          sRxCreditReturn: sRxCR[n],
          eRxValid: eRxV[n],
          eRxVc: eRxVc[n],
          eRxType: eRxT[n],
          eRxSrc: eRxS[n],
          eRxDst: eRxD[n],
          eRxPayload: eRxP[n],
          eRxCreditReturn: eRxCR[n],
          wRxValid: wRxV[n],
          wRxVc: wRxVc[n],
          wRxType: wRxT[n],
          wRxSrc: wRxS[n],
          wRxDst: wRxD[n],
          wRxPayload: wRxP[n],
          wRxCreditReturn: wRxCR[n],
          bwNInValid: bwNIV[n],
          bwNInData: bwNID[n],
          bwWInValid: bwWIV[n],
          bwWInData: bwWID[n],
          name: 'node_${nx}_$ny',
        ));
      }
    }

    // Connect 2x2 inter-node credit links & spanning-tree boot broadcast wave:
    //   Node(0,0) -> East -> Node(1,0)
    //   Node(0,0) -> South -> Node(0,1) -> East -> Node(1,1)
    for (var ny = 0; ny < 2; ny++) {
      for (var nx = 0; nx < 2; nx++) {
        final n = nodeIdx(nx, ny);
        if (ny == 0) {
          nRxV[n] <= Const(0);
          nRxVc[n] <= Const(0);
          nRxT[n] <= Const(0);
          nRxS[n] <= Const(0, width: 4);
          nRxD[n] <= Const(0, width: 4);
          nRxP[n] <= Const(0, width: 16);
          nRxCR[n] <= Const(0, width: 2);
        } else {
          final north = nodeIdx(nx, ny - 1);
          nRxV[n] <= nodes[north].txValid('s');
          nRxVc[n] <= nodes[north].txVc('s');
          nRxT[n] <= nodes[north].txType('s');
          nRxS[n] <= nodes[north].txSrc('s');
          nRxD[n] <= nodes[north].txDst('s');
          nRxP[n] <= nodes[north].txPayload('s');
          nRxCR[n] <= nodes[north].txCreditReturn('s');
        }
        if (ny == 1) {
          sRxV[n] <= Const(0);
          sRxVc[n] <= Const(0);
          sRxT[n] <= Const(0);
          sRxS[n] <= Const(0, width: 4);
          sRxD[n] <= Const(0, width: 4);
          sRxP[n] <= Const(0, width: 16);
          sRxCR[n] <= Const(0, width: 2);
        } else {
          final south = nodeIdx(nx, ny + 1);
          sRxV[n] <= nodes[south].txValid('n');
          sRxVc[n] <= nodes[south].txVc('n');
          sRxT[n] <= nodes[south].txType('n');
          sRxS[n] <= nodes[south].txSrc('n');
          sRxD[n] <= nodes[south].txDst('n');
          sRxP[n] <= nodes[south].txPayload('n');
          sRxCR[n] <= nodes[south].txCreditReturn('n');
        }
        if (nx == 1) {
          eRxV[n] <= Const(0);
          eRxVc[n] <= Const(0);
          eRxT[n] <= Const(0);
          eRxS[n] <= Const(0, width: 4);
          eRxD[n] <= Const(0, width: 4);
          eRxP[n] <= Const(0, width: 16);
          eRxCR[n] <= Const(0, width: 2);
        } else {
          final east = nodeIdx(nx + 1, ny);
          eRxV[n] <= nodes[east].txValid('w');
          eRxVc[n] <= nodes[east].txVc('w');
          eRxT[n] <= nodes[east].txType('w');
          eRxS[n] <= nodes[east].txSrc('w');
          eRxD[n] <= nodes[east].txDst('w');
          eRxP[n] <= nodes[east].txPayload('w');
          eRxCR[n] <= nodes[east].txCreditReturn('w');
        }
        if (nx == 0) {
          wRxV[n] <= Const(0);
          wRxVc[n] <= Const(0);
          wRxT[n] <= Const(0);
          wRxS[n] <= Const(0, width: 4);
          wRxD[n] <= Const(0, width: 4);
          wRxP[n] <= Const(0, width: 16);
          wRxCR[n] <= Const(0, width: 2);
        } else {
          final west = nodeIdx(nx - 1, ny);
          wRxV[n] <= nodes[west].txValid('e');
          wRxVc[n] <= nodes[west].txVc('e');
          wRxT[n] <= nodes[west].txType('e');
          wRxS[n] <= nodes[west].txSrc('e');
          wRxD[n] <= nodes[west].txDst('e');
          wRxP[n] <= nodes[west].txPayload('e');
          wRxCR[n] <= nodes[west].txCreditReturn('e');
        }

        // Boot broadcast wave spanning tree: feed top-row tile(0,0) via West port!
        //   Node (0,0): root (0)
        //   Node (1,0): from Node (0,0) East
        //   Node (0,1): from Node (0,0) South (fed into West of tile(0,0)!)
        //   Node (1,1): from Node (0,1) East
        bwNIV[n] <= Const(0);
        bwNID[n] <= Const(0, width: 16);
        if (nx == 0 && ny == 0) {
          bwWIV[n] <= Const(0);
          bwWID[n] <= Const(0, width: 16);
        } else if (nx == 1 && ny == 0) {
          bwWIV[n] <= nodes[nodeIdx(0, 0)].output('bw_e_out_valid');
          bwWID[n] <= nodes[nodeIdx(0, 0)].output('bw_e_out_data');
        } else if (nx == 0 && ny == 1) {
          bwWIV[n] <= nodes[nodeIdx(0, 0)].output('bw_s_out_valid');
          bwWID[n] <= nodes[nodeIdx(0, 0)].output('bw_s_out_data');
        } else {
          bwWIV[n] <= nodes[nodeIdx(0, 1)].output('bw_e_out_valid');
          bwWID[n] <= nodes[nodeIdx(0, 1)].output('bw_e_out_data');
        }
      }
    }

    for (final node in nodes) {
      await node.build();
    }

    rstN.put(0);
    uartRxd.put(1);

    final rxBytes = <int>[];
    var uartState = 0;
    var uartTicks = 0;
    var uartByte = 0;

    unawaited(Simulator.run());
    try {
      for (var c = 0; c < 6; c++) {
        await clk.nextPosedge;
      }
      rstN.put(1);

      const maxCycles = 8000;
      var cycle = 0;
      var sawPass = false;

      while (cycle < maxCycles) {
        await clk.nextPosedge;
        cycle++;

        final txd = nodes[0].output('uart_txd').value.isValid
            ? nodes[0].output('uart_txd').value.toInt()
            : 1;
        // uartDivisor = 2 -> bit period = 2 cycles
        if (uartState == 0) {
          if (txd == 0) {
            uartState = 1;
            uartTicks = 0;
            uartByte = 0;
          }
        } else {
          uartTicks++;
          if (uartTicks == 2) {
            uartTicks = 0;
            if (uartState <= 8) {
              if (txd == 1) uartByte |= (1 << (uartState - 1));
              uartState++;
            } else {
              rxBytes.add(uartByte);
              uartState = 0;
              final text = String.fromCharCodes(rxBytes);
              if (text.contains('NODE256 PASS')) {
                sawPass = true;
                break;
              }
              if (text.contains('NODE256 FAIL')) {
                break;
              }
            }
          }
        }
      }

      final text = String.fromCharCodes(rxBytes);
      expect(sawPass, isTrue,
          reason:
              'Expected NODE256 PASS over UART across 4-Node (16-core) cluster after $cycle cycles, got: "$text"');
    } finally {
      await Simulator.endSimulation();
    }
  });
}
