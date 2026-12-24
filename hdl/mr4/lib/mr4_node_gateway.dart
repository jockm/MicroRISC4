// ==============================================================================
// FILE: hdl/mr4/lib/mr4_node_gateway.dart
// Stage PS-2: 16-Bit Hierarchical Cluster Edge Gateway (`Mr4NodeGateway`)
// and Multi-Node Fabric Wrapper (`Mr4ClusterNodeFabric`).
//
// Architectural Properties (Road_to_Pocket_Supercomputer.md §3.2, §5.1, §5.3):
//   - Concentrates `laneCount` on-die cardinal edge links (e.g. 2 or 4) onto
//     one full-duplex off-chip credit-based link per N/S/E/W edge.
//   - Strict 2-VC separation: VC0 = VC_DATA (type==0), VC1 = VC_CTRL (type==1,
//     Trap 14 doorbells / control). VC_CTRL has strict TX priority over VC_DATA
//     and dedicated RX FIFO storage so data congestion can NEVER block control.
//   - Credit-based flow control: TX tracks per-VC remote credits (0..maxCredits)
//     returned asynchronously via `rx_credit_return[1:0]`.
//   - Pure-XY coordinate-aligned RX lane dispatch:
//       * N/S gateways (`dispatchOnX = true`) route incoming flits to lane
//         `dst_tile_x` so packets descend straight down the destination column
//         with ZERO illegal N/S -> E/W turns inside the receiving Node!
//       * E/W gateways (`dispatchOnX = false`) route incoming flits to lane
//         `dst_tile_y` so packets cross straight along the destination row.
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'constants.dart';
import 'mesh_router.dart';

/// Credit-based 2-VC edge concentrator for one cardinal edge (N, S, E, or W)
/// of a Tier-1 MR4 Node inside a Tier-2 multi-Node Cluster.
class Mr4NodeGateway extends Module {
  final int laneCount;
  final int idWidth;
  final int tileXWidth;
  final int tileYWidth;
  final int vcDepth;
  final int maxCredits;
  final bool dispatchOnX;

  /// Number of bits needed for credit counter `0..maxCredits`.
  static int _creditWidth(int maxCred) => maxCred.bitLength + 1;

  /// Number of bits for FIFO pointer `0..depth-1`.
  static int _ptrWidth(int depth) => (depth <= 1) ? 1 : (depth - 1).bitLength;

  Mr4NodeGateway({
    required Logic clk,
    required Logic reset,
    // On-die edge inputs (from Node perimeter routers heading off-chip)
    required List<Logic> edgeInValid,
    required List<Logic> edgeInType,
    required List<Logic> edgeInSrc,
    required List<Logic> edgeInDst,
    required List<Logic> edgeInPayload,
    // On-die edge outputs readiness (backpressure from Node perimeter routers)
    required List<Logic> edgeOutReady,
    // Off-chip credit-based RX link (from neighboring Node gateway TX)
    required Logic rxValid,
    required Logic rxVc,
    required Logic rxType,
    required Logic rxSrc,
    required Logic rxDst,
    required Logic rxPayload,
    // Asynchronous credit returns received from neighboring Node gateway
    required Logic rxCreditReturn,
    // Optional spanning-tree boot broadcast wave passthrough
    Logic? bwInValid,
    Logic? bwInData,
    this.laneCount = 4,
    this.idWidth = 16,
    this.tileXWidth = 4,
    this.tileYWidth = 4,
    this.vcDepth = 4,
    this.maxCredits = 4,
    this.dispatchOnX = true,
    super.name = 'mr4_node_gateway',
  }) {
    assert(edgeInValid.length == laneCount &&
        edgeInType.length == laneCount &&
        edgeInSrc.length == laneCount &&
        edgeInDst.length == laneCount &&
        edgeInPayload.length == laneCount &&
        edgeOutReady.length == laneCount);
    assert(maxCredits >= 1 && vcDepth >= 2);
    assert(laneCount >= 1 && (laneCount & (laneCount - 1)) == 0,
        'laneCount must be a power of 2 (got $laneCount)');

    const dw = MicroRISC4Constants.dataWidth;
    final credW = _creditWidth(maxCredits);

    clk = addInput('clk', clk);
    reset = addInput('reset', reset);

    final eInV = <Logic>[];
    final eInT = <Logic>[];
    final eInS = <Logic>[];
    final eInD = <Logic>[];
    final eInP = <Logic>[];
    final eOutR = <Logic>[];

    final eInR = <Logic>[];
    final eOutV = <Logic>[];
    final eOutT = <Logic>[];
    final eOutS = <Logic>[];
    final eOutD = <Logic>[];
    final eOutP = <Logic>[];

    for (var l = 0; l < laneCount; l++) {
      eInV.add(addInput('edge${l}_in_valid', edgeInValid[l]));
      eInT.add(addInput('edge${l}_in_type', edgeInType[l]));
      eInS.add(addInput('edge${l}_in_src', edgeInSrc[l], width: idWidth));
      eInD.add(addInput('edge${l}_in_dst', edgeInDst[l], width: idWidth));
      eInP.add(addInput('edge${l}_in_payload', edgeInPayload[l], width: dw));
      eOutR.add(addInput('edge${l}_out_ready', edgeOutReady[l]));

      eInR.add(addOutput('edge${l}_in_ready'));
      eOutV.add(addOutput('edge${l}_out_valid'));
      eOutT.add(addOutput('edge${l}_out_type'));
      eOutS.add(addOutput('edge${l}_out_src', width: idWidth));
      eOutD.add(addOutput('edge${l}_out_dst', width: idWidth));
      eOutP.add(addOutput('edge${l}_out_payload', width: dw));
    }

    rxValid = addInput('rx_valid', rxValid);
    rxVc = addInput('rx_vc', rxVc);
    rxType = addInput('rx_type', rxType);
    rxSrc = addInput('rx_src', rxSrc, width: idWidth);
    rxDst = addInput('rx_dst', rxDst, width: idWidth);
    rxPayload = addInput('rx_payload', rxPayload, width: dw);
    rxCreditReturn = addInput('rx_credit_return', rxCreditReturn, width: 2);

    final txValidOut = addOutput('tx_valid');
    final txVcOut = addOutput('tx_vc');
    final txTypeOut = addOutput('tx_type');
    final txSrcOut = addOutput('tx_src', width: idWidth);
    final txDstOut = addOutput('tx_dst', width: idWidth);
    final txPayloadOut = addOutput('tx_payload', width: dw);
    final txCreditRetOut = addOutput('tx_credit_return', width: 2);

    final bwInV = addInput('bw_in_valid', bwInValid ?? Const(0));
    final bwInD =
        addInput('bw_in_data', bwInData ?? Const(0, width: dw), width: dw);
    final bwOutV = addOutput('bw_out_valid');
    final bwOutD = addOutput('bw_out_data', width: dw);

    // =========================================================================
    // 1. Spanning-Tree Boot Broadcast Wave (1-cycle registered hop)
    // =========================================================================
    final bwVQ = Logic(name: 'bw_v_q');
    final bwDQ = Logic(name: 'bw_d_q', width: dw);
    Sequential(clk, reset: reset, resetValues: {
      bwVQ: 0,
      bwDQ: 0,
    }, [
      bwVQ < bwInV,
      bwDQ < bwInD,
    ]);
    bwOutV <= bwVQ;
    bwOutD <= bwDQ;

    // =========================================================================
    // 2. TX Path: Edge Lanes -> 2-VC Credit-Gated Off-Chip Link
    //    - VC1 (VC_CTRL, type == 1) has strict priority over VC0 (VC_DATA).
    //    - Within each VC, round-robin fairness selects among eligible lanes.
    //    - Output is registered for clean inter-chip timing closure.
    // =========================================================================
    final credData = Logic(name: 'cred_vc0', width: credW);
    final credCtrl = Logic(name: 'cred_vc1', width: credW);
    final hasCredData = credData.gt(Const(0, width: credW));
    final hasCredCtrl = credCtrl.gt(Const(0, width: credW));

    final rrW = (laneCount <= 1) ? 1 : (laneCount - 1).bitLength;
    final rrPtrData = Logic(name: 'tx_rr_vc0', width: rrW);
    final rrPtrCtrl = Logic(name: 'tx_rr_vc1', width: rrW);

    final reqCtrl = [for (var l = 0; l < laneCount; l++) eInV[l] & eInT[l]];
    final reqData = [for (var l = 0; l < laneCount; l++) eInV[l] & (~eInT[l])];

    final grantsCtrl = _buildRoundRobinGrants(
      reqs: reqCtrl,
      rrPtr: rrPtrCtrl,
      prefix: 'tx_g_vc1',
    );
    final grantsData = _buildRoundRobinGrants(
      reqs: reqData,
      rrPtr: rrPtrData,
      prefix: 'tx_g_vc0',
    );

    final anyCtrl = reqCtrl.reduce((a, b) => a | b) & hasCredCtrl;
    final anyData = reqData.reduce((a, b) => a | b) & hasCredData;

    final fireCtrl = anyCtrl;
    final fireData = (~anyCtrl) & anyData;
    final txFire = fireCtrl | fireData;

    final laneGrantCtrl = [
      for (var l = 0; l < laneCount; l++) fireCtrl & grantsCtrl[l]
    ];
    final laneGrantData = [
      for (var l = 0; l < laneCount; l++) fireData & grantsData[l]
    ];

    for (var l = 0; l < laneCount; l++) {
      eInR[l] <= (laneGrantCtrl[l] | laneGrantData[l]);
    }

    // Selected TX flit
    final selT = Logic(name: 'tx_sel_t');
    final selS = Logic(name: 'tx_sel_s', width: idWidth);
    final selD = Logic(name: 'tx_sel_d', width: idWidth);
    final selP = Logic(name: 'tx_sel_p', width: dw);

    Combinational([
      selT < Const(0),
      selS < Const(0, width: idWidth),
      selD < Const(0, width: idWidth),
      selP < Const(0, width: dw),
      If.block([
        Iff(laneGrantCtrl[0] | laneGrantData[0], [
          selT < eInT[0],
          selS < eInS[0],
          selD < eInD[0],
          selP < eInP[0],
        ]),
        for (var l = 1; l < laneCount; l++)
          ElseIf(laneGrantCtrl[l] | laneGrantData[l], [
            selT < eInT[l],
            selS < eInS[l],
            selD < eInD[l],
            selP < eInP[l],
          ]),
      ]),
    ]);

    // Registered TX output stage
    final txVQ = Logic(name: 'tx_v_q');
    final txVcQ = Logic(name: 'tx_vc_q');
    final txTQ = Logic(name: 'tx_t_q');
    final txSQ = Logic(name: 'tx_s_q', width: idWidth);
    final txDQ = Logic(name: 'tx_d_q', width: idWidth);
    final txPQ = Logic(name: 'tx_p_q', width: dw);

    Sequential(clk, reset: reset, resetValues: {
      txVQ: 0,
      txVcQ: 0,
      txTQ: 0,
      txSQ: 0,
      txDQ: 0,
      txPQ: 0,
    }, [
      txVQ < txFire,
      If(txFire, then: [
        txVcQ < fireCtrl,
        txTQ < selT,
        txSQ < selS,
        txDQ < selD,
        txPQ < selP,
      ]),
    ]);

    txValidOut <= txVQ;
    txVcOut <= txVcQ;
    txTypeOut <= txTQ;
    txSrcOut <= txSQ;
    txDstOut <= txDQ;
    txPayloadOut <= txPQ;

    // Update credit counters: decrement on local TX fire, increment on rxCreditReturn
    final retData = rxCreditReturn[0];
    final retCtrl = rxCreditReturn[1];
    final oneCred = Const(1, width: credW);
    final nextCredData = mux(
      fireData & (~retData),
      credData - oneCred,
      mux((~fireData) & retData, credData + oneCred, credData),
    );
    final nextCredCtrl = mux(
      fireCtrl & (~retCtrl),
      credCtrl - oneCred,
      mux((~fireCtrl) & retCtrl, credCtrl + oneCred, credCtrl),
    );

    final nextRrData = _nextRrPtr(grantsData, rrPtrData, laneCount, rrW, 'rr0');
    final nextRrCtrl = _nextRrPtr(grantsCtrl, rrPtrCtrl, laneCount, rrW, 'rr1');

    Sequential(clk, reset: reset, resetValues: {
      credData: maxCredits,
      credCtrl: maxCredits,
      rrPtrData: 0,
      rrPtrCtrl: 0,
    }, [
      credData < nextCredData,
      credCtrl < nextCredCtrl,
      If(fireData, then: [rrPtrData < nextRrData]),
      If(fireCtrl, then: [rrPtrCtrl < nextRrCtrl]),
    ]);

    // =========================================================================
    // 3. RX Path: Per-VC Elastic FIFOs -> Coordinate-Aligned Edge Lane Dispatch
    //    - Strict VC separation prevents VC_DATA HOL blocking VC_CTRL!
    //    - Emits 1-cycle `tx_credit_return[vc]` whenever a flit leaves a VC FIFO.
    // =========================================================================
    final rxFifoCtrl = _buildVcFifo(
      clk: clk,
      reset: reset,
      push: rxValid & rxVc,
      inType: rxType,
      inSrc: rxSrc,
      inDst: rxDst,
      inPayload: rxPayload,
      idWidth: idWidth,
      depth: vcDepth,
      prefix: 'rx_vc1',
    );
    final rxFifoData = _buildVcFifo(
      clk: clk,
      reset: reset,
      push: rxValid & (~rxVc),
      inType: rxType,
      inSrc: rxSrc,
      inDst: rxDst,
      inPayload: rxPayload,
      idWidth: idWidth,
      depth: vcDepth,
      prefix: 'rx_vc0',
    );

    // Compute target lane index for each VC head flit:
    //   N/S edge (dispatchOnX=true): lane = dst_tile_x
    //   E/W edge (dispatchOnX=false): lane = dst_tile_y
    final laneSelW = (laneCount <= 1) ? 1 : (laneCount - 1).bitLength;
    Logic extractLane(Logic dst) {
      if (laneCount == 1) return Const(0, width: 1);
      final baseBit = dispatchOnX ? 0 : tileXWidth;
      final coordW = dispatchOnX ? tileXWidth : tileYWidth;
      final sliceW = laneSelW < coordW ? laneSelW : coordW;
      return dst.slice(baseBit + sliceW - 1, baseBit);
    }

    final ctrlLane = extractLane(rxFifoCtrl.dst);
    final dataLane = extractLane(rxFifoData.dst);

    // Per-lane eligibility & strict VC_CTRL priority dispatch
    final lanePopCtrl = <Logic>[];
    final lanePopData = <Logic>[];
    for (var l = 0; l < laneCount; l++) {
      final lConst = Const(l, width: laneSelW);
      final cHit = rxFifoCtrl.valid & ctrlLane.eq(lConst);
      final dHit = rxFifoData.valid & dataLane.eq(lConst);

      final outV = cHit | dHit;
      eOutV[l] <= outV;
      eOutT[l] <= mux(cHit, rxFifoCtrl.type, rxFifoData.type);
      eOutS[l] <= mux(cHit, rxFifoCtrl.src, rxFifoData.src);
      eOutD[l] <= mux(cHit, rxFifoCtrl.dst, rxFifoData.dst);
      eOutP[l] <= mux(cHit, rxFifoCtrl.payload, rxFifoData.payload);

      lanePopCtrl.add(cHit & eOutR[l]);
      lanePopData.add((~cHit) & dHit & eOutR[l]);
    }

    final popCtrl = lanePopCtrl.reduce((a, b) => a | b);
    final popData = lanePopData.reduce((a, b) => a | b);
    rxFifoCtrl.pop <= popCtrl;
    rxFifoData.pop <= popData;

    // Return credits to neighboring gateway asynchronously (registered 1 cycle)
    final txRetQ = Logic(name: 'tx_credit_ret_q', width: 2);
    Sequential(clk, reset: reset, resetValues: {
      txRetQ: 0,
    }, [
      txRetQ < [popCtrl, popData].concat(),
    ]);
    txCreditRetOut <= txRetQ;
  }

  static Logic _nextRrPtr(
    List<Logic> grants,
    Logic rrPtr,
    int k,
    int ptrWidth,
    String prefix,
  ) {
    if (k <= 1) return Const(0, width: ptrWidth);
    final nextPtr = Logic(name: '${prefix}_next', width: ptrWidth);
    Combinational([
      nextPtr < rrPtr,
      If.block([
        Iff(grants[0], [nextPtr < Const(1 % k, width: ptrWidth)]),
        for (var c = 1; c < k; c++)
          ElseIf(grants[c], [nextPtr < Const((c + 1) % k, width: ptrWidth)]),
      ]),
    ]);
    return nextPtr;
  }

  static List<Logic> _buildRoundRobinGrants({
    required List<Logic> reqs,
    required Logic rrPtr,
    required String prefix,
  }) {
    final k = reqs.length;
    final grants = List.generate(k, (c) => Logic(name: '${prefix}_$c'));
    if (k == 1) {
      grants[0] <= reqs[0];
      return grants;
    }
    final ptrWidth = rrPtr.width;

    List<Conditional> buildOrder(int p) {
      final assigns = <Conditional>[];
      Logic? priorAny;
      for (var step = 0; step < k; step++) {
        final idx = (p + step) % k;
        final g = priorAny == null ? reqs[idx] : (reqs[idx] & (~priorAny));
        assigns.add(grants[idx] < g);
        priorAny = priorAny == null ? reqs[idx] : (priorAny | reqs[idx]);
      }
      return assigns;
    }

    Combinational([
      for (var c = 0; c < k; c++) grants[c] < Const(0),
      Case(
        rrPtr,
        [
          for (var p = 0; p < k; p++)
            CaseItem(Const(p, width: ptrWidth), buildOrder(p)),
        ],
        defaultItem: buildOrder(0),
      ),
    ]);
    return grants;
  }

  static _VcFifoHandle _buildVcFifo({
    required Logic clk,
    required Logic reset,
    required Logic push,
    required Logic inType,
    required Logic inSrc,
    required Logic inDst,
    required Logic inPayload,
    required int idWidth,
    required int depth,
    required String prefix,
  }) {
    const dw = MicroRISC4Constants.dataWidth;
    final pW = _ptrWidth(depth);
    final cntW = depth.bitLength + 1;

    final wrPtr = Logic(name: '${prefix}_wr', width: pW);
    final rdPtr = Logic(name: '${prefix}_rd', width: pW);
    final count = Logic(name: '${prefix}_cnt', width: cntW);
    final pop = Logic(name: '${prefix}_pop');

    final memT =
        List.generate(depth, (i) => Logic(name: '${prefix}_t_$i'));
    final memS = List.generate(
        depth, (i) => Logic(name: '${prefix}_s_$i', width: idWidth));
    final memD = List.generate(
        depth, (i) => Logic(name: '${prefix}_d_$i', width: idWidth));
    final memP = List.generate(
        depth, (i) => Logic(name: '${prefix}_p_$i', width: dw));

    final valid = count.gt(Const(0, width: cntW));
    final full = count.eq(Const(depth, width: cntW));
    final doPush = push & (~full);
    final doPop = pop & valid;

    final nextCnt = mux(
      doPush & (~doPop),
      count + Const(1, width: cntW),
      mux((~doPush) & doPop, count - Const(1, width: cntW), count),
    );

    final nextWr = mux(
      wrPtr.eq(Const(depth - 1, width: pW)),
      Const(0, width: pW),
      wrPtr + Const(1, width: pW),
    );
    final nextRd = mux(
      rdPtr.eq(Const(depth - 1, width: pW)),
      Const(0, width: pW),
      rdPtr + Const(1, width: pW),
    );

    final resetMap = <Logic, dynamic>{
      wrPtr: 0,
      rdPtr: 0,
      count: 0,
      for (var i = 0; i < depth; i++) ...{
        memT[i]: 0,
        memS[i]: 0,
        memD[i]: 0,
        memP[i]: 0,
      }
    };

    Sequential(clk, reset: reset, resetValues: resetMap, [
      count < nextCnt,
      If(doPush, then: [
        wrPtr < nextWr,
        Case(
          wrPtr,
          [
            for (var i = 0; i < depth; i++)
              CaseItem(Const(i, width: pW), [
                memT[i] < inType,
                memS[i] < inSrc,
                memD[i] < inDst,
                memP[i] < inPayload,
              ]),
          ],
        ),
      ]),
      If(doPop, then: [
        rdPtr < nextRd,
      ]),
    ]);

    final headT = Logic(name: '${prefix}_hd_t');
    final headS = Logic(name: '${prefix}_hd_s', width: idWidth);
    final headD = Logic(name: '${prefix}_hd_d', width: idWidth);
    final headP = Logic(name: '${prefix}_hd_p', width: dw);

    Combinational([
      headT < memT[0],
      headS < memS[0],
      headD < memD[0],
      headP < memP[0],
      Case(
        rdPtr,
        [
          for (var i = 0; i < depth; i++)
            CaseItem(Const(i, width: pW), [
              headT < memT[i],
              headS < memS[i],
              headD < memD[i],
              headP < memP[i],
            ]),
        ],
      ),
    ]);

    return _VcFifoHandle(
      valid: valid,
      pop: pop,
      type: headT,
      src: headS,
      dst: headD,
      payload: headP,
    );
  }

  Logic get txValid => output('tx_valid');
  Logic get txVc => output('tx_vc');
  Logic get txType => output('tx_type');
  Logic get txSrc => output('tx_src');
  Logic get txDst => output('tx_dst');
  Logic get txPayload => output('tx_payload');
  Logic get txCreditReturn => output('tx_credit_return');
  Logic get bwOutValid => output('bw_out_valid');
  Logic get bwOutData => output('bw_out_data');

  Logic edgeInReady(int lane) => output('edge${lane}_in_ready');
  Logic edgeOutValid(int lane) => output('edge${lane}_out_valid');
  Logic edgeOutType(int lane) => output('edge${lane}_out_type');
  Logic edgeOutSrc(int lane) => output('edge${lane}_out_src');
  Logic edgeOutDst(int lane) => output('edge${lane}_out_dst');
  Logic edgeOutPayload(int lane) => output('edge${lane}_out_payload');
}

class _VcFifoHandle {
  final Logic valid;
  final Logic pop;
  final Logic type;
  final Logic src;
  final Logic dst;
  final Logic payload;

  _VcFifoHandle({
    required this.valid,
    required this.pop,
    required this.type,
    required this.src,
    required this.dst,
    required this.payload,
  });
}

/// Complete Tier-1 Cluster Node router fabric (`tileCols × tileRows` routers
/// with `enableClusterRouting: true`) wrapped by 4 `Mr4NodeGateway` edge
/// concentrators (North, South, East, West).
class Mr4ClusterNodeFabric extends Module {
  final int tileCols;
  final int tileRows;
  final int clusterCols;
  final int clusterRows;
  final int tileXWidth;
  final int tileYWidth;
  final int nodeIdWidth;
  final int coreIdWidth;
  late final List<Mr4MeshRouter> routers;
  late final Mr4NodeGateway gwN;
  late final Mr4NodeGateway gwS;
  late final Mr4NodeGateway gwE;
  late final Mr4NodeGateway gwW;

  Mr4ClusterNodeFabric({
    required Logic clk,
    required Logic reset,
    required Logic nodeId,
    // Off-chip credit-based RX links for N, S, E, W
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
    // Local tile injection/ejection ports (length = tileCols * tileRows)
    required List<Logic> lInValid,
    required List<Logic> lInType,
    required List<Logic> lInDst,
    required List<Logic> lInPayload,
    required List<Logic> lOutReady,
    this.tileCols = 4,
    this.tileRows = 4,
    this.clusterCols = 2,
    this.clusterRows = 2,
    bool torus = false,
    bool pipelineRouter = false,
    int vcDepth = 4,
    int maxCredits = 4,
    super.name = 'mr4_cluster_node_fabric',
  })  : tileXWidth = Mr4MeshRouter.coordWidth(tileCols),
        tileYWidth = Mr4MeshRouter.coordWidth(tileRows),
        nodeIdWidth = Mr4MeshRouter.coordWidth(clusterCols) +
            Mr4MeshRouter.coordWidth(clusterRows),
        coreIdWidth = Mr4MeshRouter.coordWidth(tileCols) +
            Mr4MeshRouter.coordWidth(tileRows) +
            Mr4MeshRouter.coordWidth(clusterCols) +
            Mr4MeshRouter.coordWidth(clusterRows) {
    final total = tileCols * tileRows;
    assert(lInValid.length == total);
    const dw = MicroRISC4Constants.dataWidth;

    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    nodeId = addInput('node_id', nodeId, width: nodeIdWidth);

    // Off-chip gateway inputs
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
      addInput('n_rx_src', nRxSrc, width: coreIdWidth),
      addInput('s_rx_src', sRxSrc, width: coreIdWidth),
      addInput('e_rx_src', eRxSrc, width: coreIdWidth),
      addInput('w_rx_src', wRxSrc, width: coreIdWidth),
    ];
    final rxD = [
      addInput('n_rx_dst', nRxDst, width: coreIdWidth),
      addInput('s_rx_dst', sRxDst, width: coreIdWidth),
      addInput('e_rx_dst', eRxDst, width: coreIdWidth),
      addInput('w_rx_dst', wRxDst, width: coreIdWidth),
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

    // Local tile ports
    final localIV = <Logic>[];
    final localIT = <Logic>[];
    final localID = <Logic>[];
    final localIP = <Logic>[];
    final localOR = <Logic>[];
    final localIR = <Logic>[];
    final localOV = <Logic>[];
    final localOT = <Logic>[];
    final localOS = <Logic>[];
    final localOD = <Logic>[];
    final localOP = <Logic>[];

    for (var i = 0; i < total; i++) {
      localIV.add(addInput('l${i}_in_valid', lInValid[i]));
      localIT.add(addInput('l${i}_in_type', lInType[i]));
      localID.add(addInput('l${i}_in_dst', lInDst[i], width: coreIdWidth));
      localIP.add(addInput('l${i}_in_payload', lInPayload[i], width: dw));
      localOR.add(addInput('l${i}_out_ready', lOutReady[i]));

      localIR.add(addOutput('l${i}_in_ready'));
      localOV.add(addOutput('l${i}_out_valid'));
      localOT.add(addOutput('l${i}_out_type'));
      localOS.add(addOutput('l${i}_out_src', width: coreIdWidth));
      localOD.add(addOutput('l${i}_out_dst', width: coreIdWidth));
      localOP.add(addOutput('l${i}_out_payload', width: dw));
    }

    int idx(int x, int y) => y * tileCols + x;

    // Inter-router wires (late-bound via placeholders)
    final rNInV = List.generate(total, (i) => Logic(name: 'r${i}_n_iv'));
    final rNInT = List.generate(total, (i) => Logic(name: 'r${i}_n_it'));
    final rNInS =
        List.generate(total, (i) => Logic(name: 'r${i}_n_is', width: coreIdWidth));
    final rNInD =
        List.generate(total, (i) => Logic(name: 'r${i}_n_id', width: coreIdWidth));
    final rNInP =
        List.generate(total, (i) => Logic(name: 'r${i}_n_ip', width: dw));
    final rNOutR = List.generate(total, (i) => Logic(name: 'r${i}_n_or'));

    final rSInV = List.generate(total, (i) => Logic(name: 'r${i}_s_iv'));
    final rSInT = List.generate(total, (i) => Logic(name: 'r${i}_s_it'));
    final rSInS =
        List.generate(total, (i) => Logic(name: 'r${i}_s_is', width: coreIdWidth));
    final rSInD =
        List.generate(total, (i) => Logic(name: 'r${i}_s_id', width: coreIdWidth));
    final rSInP =
        List.generate(total, (i) => Logic(name: 'r${i}_s_ip', width: dw));
    final rSOutR = List.generate(total, (i) => Logic(name: 'r${i}_s_or'));

    final rEInV = List.generate(total, (i) => Logic(name: 'r${i}_e_iv'));
    final rEInT = List.generate(total, (i) => Logic(name: 'r${i}_e_it'));
    final rEInS =
        List.generate(total, (i) => Logic(name: 'r${i}_e_is', width: coreIdWidth));
    final rEInD =
        List.generate(total, (i) => Logic(name: 'r${i}_e_id', width: coreIdWidth));
    final rEInP =
        List.generate(total, (i) => Logic(name: 'r${i}_e_ip', width: dw));
    final rEOutR = List.generate(total, (i) => Logic(name: 'r${i}_e_or'));

    final rWInV = List.generate(total, (i) => Logic(name: 'r${i}_w_iv'));
    final rWInT = List.generate(total, (i) => Logic(name: 'r${i}_w_it'));
    final rWInS =
        List.generate(total, (i) => Logic(name: 'r${i}_w_is', width: coreIdWidth));
    final rWInD =
        List.generate(total, (i) => Logic(name: 'r${i}_w_id', width: coreIdWidth));
    final rWInP =
        List.generate(total, (i) => Logic(name: 'r${i}_w_ip', width: dw));
    final rWOutR = List.generate(total, (i) => Logic(name: 'r${i}_w_or'));

    final localIdWidth = tileXWidth + tileYWidth;
    routers = [];
    for (var y = 0; y < tileRows; y++) {
      for (var x = 0; x < tileCols; x++) {
        final i = idx(x, y);
        final tid = (y << tileXWidth) | x;
        final r = Mr4MeshRouter(
          clk: clk,
          reset: reset,
          tileId: Const(tid, width: localIdWidth),
          nodeId: nodeId,
          enableClusterRouting: true,
          clusterCols: clusterCols,
          clusterRows: clusterRows,
          meshCols: tileCols,
          meshRows: tileRows,
          torus: torus,
          pipelineRouter: pipelineRouter,
          nInValid: rNInV[i],
          nInType: rNInT[i],
          nInSrc: rNInS[i],
          nInDst: rNInD[i],
          nInPayload: rNInP[i],
          nOutReady: rNOutR[i],
          sInValid: rSInV[i],
          sInType: rSInT[i],
          sInSrc: rSInS[i],
          sInDst: rSInD[i],
          sInPayload: rSInP[i],
          sOutReady: rSOutR[i],
          eInValid: rEInV[i],
          eInType: rEInT[i],
          eInSrc: rEInS[i],
          eInDst: rEInD[i],
          eInPayload: rEInP[i],
          eOutReady: rEOutR[i],
          wInValid: rWInV[i],
          wInType: rWInT[i],
          wInSrc: rWInS[i],
          wInDst: rWInD[i],
          wInPayload: rWInP[i],
          wOutReady: rWOutR[i],
          lInValid: localIV[i],
          lInType: localIT[i],
          lInDst: localID[i],
          lInPayload: localIP[i],
          lOutReady: localOR[i],
          name: 'u_r_${x}_$y',
        );
        routers.add(r);
        localIR[i] <= r.lInReady;
        localOV[i] <= r.lOutValid;
        localOT[i] <= r.lOutType;
        localOS[i] <= r.lOutSrc;
        localOD[i] <= r.lOutDst;
        localOP[i] <= r.lOutPayload;
      }
    }

    // Internal mesh links
    for (var y = 0; y < tileRows; y++) {
      for (var x = 0; x < tileCols; x++) {
        final i = idx(x, y);
        if (y > 0) {
          final n = idx(x, y - 1);
          rNInV[i] <= routers[n].sOutValid;
          rNInT[i] <= routers[n].sOutType;
          rNInS[i] <= routers[n].sOutSrc;
          rNInD[i] <= routers[n].sOutDst;
          rNInP[i] <= routers[n].sOutPayload;
          rNOutR[i] <= routers[n].sInReady;
        }
        if (y < tileRows - 1) {
          final s = idx(x, y + 1);
          rSInV[i] <= routers[s].nOutValid;
          rSInT[i] <= routers[s].nOutType;
          rSInS[i] <= routers[s].nOutSrc;
          rSInD[i] <= routers[s].nOutDst;
          rSInP[i] <= routers[s].nOutPayload;
          rSOutR[i] <= routers[s].nInReady;
        }
        if (x < tileCols - 1) {
          final e = idx(x + 1, y);
          rEInV[i] <= routers[e].wOutValid;
          rEInT[i] <= routers[e].wOutType;
          rEInS[i] <= routers[e].wOutSrc;
          rEInD[i] <= routers[e].wOutDst;
          rEInP[i] <= routers[e].wOutPayload;
          rEOutR[i] <= routers[e].wInReady;
        }
        if (x > 0) {
          final w = idx(x - 1, y);
          rWInV[i] <= routers[w].eOutValid;
          rWInT[i] <= routers[w].eOutType;
          rWInS[i] <= routers[w].eOutSrc;
          rWInD[i] <= routers[w].eOutDst;
          rWInP[i] <= routers[w].eOutPayload;
          rWOutR[i] <= routers[w].eInReady;
        }
      }
    }

    // Perimeter N/S/E/W Edge Gateways
    gwN = Mr4NodeGateway(
      clk: clk,
      reset: reset,
      laneCount: tileCols,
      idWidth: coreIdWidth,
      tileXWidth: tileXWidth,
      tileYWidth: tileYWidth,
      vcDepth: vcDepth,
      maxCredits: maxCredits,
      dispatchOnX: true,
      edgeInValid: [for (var x = 0; x < tileCols; x++) routers[idx(x, 0)].nOutValid],
      edgeInType: [for (var x = 0; x < tileCols; x++) routers[idx(x, 0)].nOutType],
      edgeInSrc: [for (var x = 0; x < tileCols; x++) routers[idx(x, 0)].nOutSrc],
      edgeInDst: [for (var x = 0; x < tileCols; x++) routers[idx(x, 0)].nOutDst],
      edgeInPayload: [for (var x = 0; x < tileCols; x++) routers[idx(x, 0)].nOutPayload],
      edgeOutReady: [for (var x = 0; x < tileCols; x++) routers[idx(x, 0)].nInReady],
      rxValid: rxV[0],
      rxVc: rxVc[0],
      rxType: rxT[0],
      rxSrc: rxS[0],
      rxDst: rxD[0],
      rxPayload: rxP[0],
      rxCreditReturn: rxCR[0],
      name: 'gw_n',
    );
    for (var x = 0; x < tileCols; x++) {
      final i = idx(x, 0);
      rNOutR[i] <= gwN.edgeInReady(x);
      rNInV[i] <= gwN.edgeOutValid(x);
      rNInT[i] <= gwN.edgeOutType(x);
      rNInS[i] <= gwN.edgeOutSrc(x);
      rNInD[i] <= gwN.edgeOutDst(x);
      rNInP[i] <= gwN.edgeOutPayload(x);
    }

    gwS = Mr4NodeGateway(
      clk: clk,
      reset: reset,
      laneCount: tileCols,
      idWidth: coreIdWidth,
      tileXWidth: tileXWidth,
      tileYWidth: tileYWidth,
      vcDepth: vcDepth,
      maxCredits: maxCredits,
      dispatchOnX: true,
      edgeInValid: [for (var x = 0; x < tileCols; x++) routers[idx(x, tileRows - 1)].sOutValid],
      edgeInType: [for (var x = 0; x < tileCols; x++) routers[idx(x, tileRows - 1)].sOutType],
      edgeInSrc: [for (var x = 0; x < tileCols; x++) routers[idx(x, tileRows - 1)].sOutSrc],
      edgeInDst: [for (var x = 0; x < tileCols; x++) routers[idx(x, tileRows - 1)].sOutDst],
      edgeInPayload: [for (var x = 0; x < tileCols; x++) routers[idx(x, tileRows - 1)].sOutPayload],
      edgeOutReady: [for (var x = 0; x < tileCols; x++) routers[idx(x, tileRows - 1)].sInReady],
      rxValid: rxV[1],
      rxVc: rxVc[1],
      rxType: rxT[1],
      rxSrc: rxS[1],
      rxDst: rxD[1],
      rxPayload: rxP[1],
      rxCreditReturn: rxCR[1],
      name: 'gw_s',
    );
    for (var x = 0; x < tileCols; x++) {
      final i = idx(x, tileRows - 1);
      rSOutR[i] <= gwS.edgeInReady(x);
      rSInV[i] <= gwS.edgeOutValid(x);
      rSInT[i] <= gwS.edgeOutType(x);
      rSInS[i] <= gwS.edgeOutSrc(x);
      rSInD[i] <= gwS.edgeOutDst(x);
      rSInP[i] <= gwS.edgeOutPayload(x);
    }

    gwE = Mr4NodeGateway(
      clk: clk,
      reset: reset,
      laneCount: tileRows,
      idWidth: coreIdWidth,
      tileXWidth: tileXWidth,
      tileYWidth: tileYWidth,
      vcDepth: vcDepth,
      maxCredits: maxCredits,
      dispatchOnX: false,
      edgeInValid: [for (var y = 0; y < tileRows; y++) routers[idx(tileCols - 1, y)].eOutValid],
      edgeInType: [for (var y = 0; y < tileRows; y++) routers[idx(tileCols - 1, y)].eOutType],
      edgeInSrc: [for (var y = 0; y < tileRows; y++) routers[idx(tileCols - 1, y)].eOutSrc],
      edgeInDst: [for (var y = 0; y < tileRows; y++) routers[idx(tileCols - 1, y)].eOutDst],
      edgeInPayload: [for (var y = 0; y < tileRows; y++) routers[idx(tileCols - 1, y)].eOutPayload],
      edgeOutReady: [for (var y = 0; y < tileRows; y++) routers[idx(tileCols - 1, y)].eInReady],
      rxValid: rxV[2],
      rxVc: rxVc[2],
      rxType: rxT[2],
      rxSrc: rxS[2],
      rxDst: rxD[2],
      rxPayload: rxP[2],
      rxCreditReturn: rxCR[2],
      name: 'gw_e',
    );
    for (var y = 0; y < tileRows; y++) {
      final i = idx(tileCols - 1, y);
      rEOutR[i] <= gwE.edgeInReady(y);
      rEInV[i] <= gwE.edgeOutValid(y);
      rEInT[i] <= gwE.edgeOutType(y);
      rEInS[i] <= gwE.edgeOutSrc(y);
      rEInD[i] <= gwE.edgeOutDst(y);
      rEInP[i] <= gwE.edgeOutPayload(y);
    }

    gwW = Mr4NodeGateway(
      clk: clk,
      reset: reset,
      laneCount: tileRows,
      idWidth: coreIdWidth,
      tileXWidth: tileXWidth,
      tileYWidth: tileYWidth,
      vcDepth: vcDepth,
      maxCredits: maxCredits,
      dispatchOnX: false,
      edgeInValid: [for (var y = 0; y < tileRows; y++) routers[idx(0, y)].wOutValid],
      edgeInType: [for (var y = 0; y < tileRows; y++) routers[idx(0, y)].wOutType],
      edgeInSrc: [for (var y = 0; y < tileRows; y++) routers[idx(0, y)].wOutSrc],
      edgeInDst: [for (var y = 0; y < tileRows; y++) routers[idx(0, y)].wOutDst],
      edgeInPayload: [for (var y = 0; y < tileRows; y++) routers[idx(0, y)].wOutPayload],
      edgeOutReady: [for (var y = 0; y < tileRows; y++) routers[idx(0, y)].wInReady],
      rxValid: rxV[3],
      rxVc: rxVc[3],
      rxType: rxT[3],
      rxSrc: rxS[3],
      rxDst: rxD[3],
      rxPayload: rxP[3],
      rxCreditReturn: rxCR[3],
      name: 'gw_w',
    );
    for (var y = 0; y < tileRows; y++) {
      final i = idx(0, y);
      rWOutR[i] <= gwW.edgeInReady(y);
      rWInV[i] <= gwW.edgeOutValid(y);
      rWInT[i] <= gwW.edgeOutType(y);
      rWInS[i] <= gwW.edgeOutSrc(y);
      rWInD[i] <= gwW.edgeOutDst(y);
      rWInP[i] <= gwW.edgeOutPayload(y);
    }

    // Export off-chip TX links
    const dirNames = ['n', 's', 'e', 'w'];
    final gws = [gwN, gwS, gwE, gwW];
    for (var d = 0; d < 4; d++) {
      final p = dirNames[d];
      addOutput('${p}_tx_valid') <= gws[d].txValid;
      addOutput('${p}_tx_vc') <= gws[d].txVc;
      addOutput('${p}_tx_type') <= gws[d].txType;
      addOutput('${p}_tx_src', width: coreIdWidth) <= gws[d].txSrc;
      addOutput('${p}_tx_dst', width: coreIdWidth) <= gws[d].txDst;
      addOutput('${p}_tx_payload', width: dw) <= gws[d].txPayload;
      addOutput('${p}_tx_credit_return', width: 2) <= gws[d].txCreditReturn;
    }
  }

  Logic lInReady(int i) => output('l${i}_in_ready');
  Logic lOutValid(int i) => output('l${i}_out_valid');
  Logic lOutType(int i) => output('l${i}_out_type');
  Logic lOutSrc(int i) => output('l${i}_out_src');
  Logic lOutDst(int i) => output('l${i}_out_dst');
  Logic lOutPayload(int i) => output('l${i}_out_payload');

  Logic txValid(String dir) => output('${dir}_tx_valid');
  Logic txVc(String dir) => output('${dir}_tx_vc');
  Logic txType(String dir) => output('${dir}_tx_type');
  Logic txSrc(String dir) => output('${dir}_tx_src');
  Logic txDst(String dir) => output('${dir}_tx_dst');
  Logic txPayload(String dir) => output('${dir}_tx_payload');
  Logic txCreditReturn(String dir) => output('${dir}_tx_credit_return');
}
