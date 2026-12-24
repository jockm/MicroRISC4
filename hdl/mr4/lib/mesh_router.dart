// ==============================================================================
// FILE: hdl/mr4/lib/mesh_router.dart
// Lean 5-Port (N/S/E/W + Local) 2D XY-Routed Registered Mesh/Torus Router (F.2)
//
// Architectural Properties:
//   - Dimension-Order XY routing (`tile_id = {y, x}`): routes X first (E/W),
//     then Y (S/N), then Local — provably deadlock-free on 2D Mesh with 0 VCs.
//   - Optional shortest-path wrap-around mode (`torus: true`) for 2D Torus.
//   - All 4 external inputs (N/S/E/W) are buffered by 2-slot `RegisteredNocHop`
//     elastic skid stages -> ZERO combinational feed-through paths across tile
//     boundaries, ZERO combinational loops, 1.0 cycle/hop latency, flat Fmax.
//   - XY turn-pruned crossbars: E/W outputs are 2:1 (opposite + Local), N/S are
//     4:1 (opposite + E + W + Local), Local is 5:1 (N + S + E + W + Local),
//     each with a lightweight round-robin arbiter to guarantee zero starvation.
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'constants.dart';
import 'noc_cache_wrapper.dart';

/// 5-port (North, South, East, West, Local) XY-routed registered NoC router.
class Mr4MeshRouter extends Module {
  final int meshCols;
  final int meshRows;
  final int xWidth;
  final int yWidth;
  final int coreIdWidth;
  final int nodeXWidth;
  final int nodeYWidth;
  final int nodeIdWidth;
  final bool enableClusterRouting;
  final int clusterCols;
  final int clusterRows;
  final bool torus;
  final bool pipelineRouter;
  final bool lowPowerIdleHold;

  static bool _isPow2(int n) => n >= 2 && (n & (n - 1)) == 0;

  static int coordWidth(int dim) => (dim <= 1) ? 1 : (dim - 1).bitLength;

  Mr4MeshRouter({
    required Logic clk,
    required Logic reset,
    required Logic tileId,
    // Optional Stage PS-2 hierarchical cluster addressing: id = {node_id, tile_id}
    Logic? nodeId,
    this.enableClusterRouting = false,
    this.clusterCols = 16,
    this.clusterRows = 16,
    // North port
    required Logic nInValid,
    required Logic nInType,
    required Logic nInSrc,
    required Logic nInDst,
    required Logic nInPayload,
    required Logic nOutReady,
    // South port
    required Logic sInValid,
    required Logic sInType,
    required Logic sInSrc,
    required Logic sInDst,
    required Logic sInPayload,
    required Logic sOutReady,
    // East port
    required Logic eInValid,
    required Logic eInType,
    required Logic eInSrc,
    required Logic eInDst,
    required Logic eInPayload,
    required Logic eOutReady,
    // West port
    required Logic wInValid,
    required Logic wInType,
    required Logic wInSrc,
    required Logic wInDst,
    required Logic wInPayload,
    required Logic wOutReady,
    // Local NI port
    required Logic lInValid,
    required Logic lInType,
    required Logic lInDst,
    required Logic lInPayload,
    required Logic lOutReady,
    this.meshCols = 4,
    this.meshRows = 4,
    this.torus = false,
    this.pipelineRouter = false,
    this.lowPowerIdleHold = false,
    super.name = 'mr4_mesh_router',
    super.definitionName,
  })  : xWidth = coordWidth(meshCols),
        yWidth = coordWidth(meshRows),
        nodeXWidth = enableClusterRouting ? coordWidth(clusterCols) : 0,
        nodeYWidth = enableClusterRouting ? coordWidth(clusterRows) : 0,
        nodeIdWidth = enableClusterRouting
            ? (coordWidth(clusterCols) + coordWidth(clusterRows))
            : 0,
        coreIdWidth = (coordWidth(meshCols) + coordWidth(meshRows)) +
            (enableClusterRouting
                ? (coordWidth(clusterCols) + coordWidth(clusterRows))
                : 0) {
    assert(_isPow2(meshCols) && meshRows >= 2,
        'meshCols must be power of two >= 2 and meshRows >= 2 (got ${meshCols}x$meshRows)');
    assert(!torus || _isPow2(meshRows),
        'Torus wrap-around requires meshRows to be a power of two >= 2 (got ${meshCols}x$meshRows)');
    if (enableClusterRouting) {
      assert(_isPow2(clusterCols) && _isPow2(clusterRows),
          'clusterCols/clusterRows must be power of two >= 2 (got ${clusterCols}x$clusterRows)');
      assert(nodeId != null,
          'nodeId is required when enableClusterRouting is true');
    }

    const dw = MicroRISC4Constants.dataWidth;
    final localIdWidth = xWidth + yWidth;

    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    tileId = addInput('tile_id', tileId, width: localIdWidth);
    final Logic? myNodeIdIn = enableClusterRouting
        ? addInput('node_id', nodeId!, width: nodeIdWidth)
        : null;
    final Logic fullMyId = enableClusterRouting
        ? [myNodeIdIn!, tileId].concat()
        : tileId;

    // Direction inputs
    final inV = [
      addInput('n_in_valid', nInValid),
      addInput('s_in_valid', sInValid),
      addInput('e_in_valid', eInValid),
      addInput('w_in_valid', wInValid),
    ];
    final inT = [
      addInput('n_in_type', nInType),
      addInput('s_in_type', sInType),
      addInput('e_in_type', eInType),
      addInput('w_in_type', wInType),
    ];
    final inSc = [
      addInput('n_in_src', nInSrc, width: coreIdWidth),
      addInput('s_in_src', sInSrc, width: coreIdWidth),
      addInput('e_in_src', eInSrc, width: coreIdWidth),
      addInput('w_in_src', wInSrc, width: coreIdWidth),
    ];
    final inDc = [
      addInput('n_in_dst', nInDst, width: coreIdWidth),
      addInput('s_in_dst', sInDst, width: coreIdWidth),
      addInput('e_in_dst', eInDst, width: coreIdWidth),
      addInput('w_in_dst', wInDst, width: coreIdWidth),
    ];
    final inP = [
      addInput('n_in_payload', nInPayload, width: dw),
      addInput('s_in_payload', sInPayload, width: dw),
      addInput('e_in_payload', eInPayload, width: dw),
      addInput('w_in_payload', wInPayload, width: dw),
    ];
    final outReady = [
      addInput('n_out_ready', nOutReady),
      addInput('s_out_ready', sOutReady),
      addInput('e_out_ready', eOutReady),
      addInput('w_out_ready', wOutReady),
      addInput('l_out_ready', lOutReady),
    ];

    // Local injection inputs (src is implicitly this tile's strapped tile_id)
    final lV = addInput('l_in_valid', lInValid);
    final lT = addInput('l_in_type', lInType);
    final lDc = addInput('l_in_dst', lInDst, width: coreIdWidth);
    final lP = addInput('l_in_payload', lInPayload, width: dw);

    // Outputs for N, S, E, W, L
    const dirNames = ['n', 's', 'e', 'w', 'l'];
    final inReadyOut = <Logic>[];
    final outValidOut = <Logic>[];
    final outTypeOut = <Logic>[];
    final outSrcOut = <Logic>[];
    final outDstOut = <Logic>[];
    final outPayloadOut = <Logic>[];

    for (var d = 0; d < 5; d++) {
      final p = dirNames[d];
      inReadyOut.add(addOutput('${p}_in_ready'));
      outValidOut.add(addOutput('${p}_out_valid'));
      outTypeOut.add(addOutput('${p}_out_type'));
      outSrcOut.add(addOutput('${p}_out_src', width: coreIdWidth));
      outDstOut.add(addOutput('${p}_out_dst', width: coreIdWidth));
      outPayloadOut.add(addOutput('${p}_out_payload', width: dw));
    }

    // 1. Elastic 2-slot registered input buffers on all 4 external ports (N/S/E/W)
    //    (plus Local port L when pipelineRouter=true, decoupling NocRouterNi's
    //    netOutReady from the 22-gate arbiter path -> cuts tile depth in half!).
    final bufCount = pipelineRouter ? 5 : 4;
    final bufOutReady = List.generate(
        bufCount, (d) => Logic(name: 'buf_out_ready_${dirNames[d]}'));
    final bufV = <Logic>[];
    final bufT = <Logic>[];
    final bufSc = <Logic>[];
    final bufDc = <Logic>[];
    final bufP = <Logic>[];

    for (var d = 0; d < 4; d++) {
      final hop = RegisteredNocHop(
        clk: clk,
        reset: reset,
        inValid: inV[d],
        inType: inT[d],
        inSrcCore: inSc[d],
        inDstCore: inDc[d],
        inPayload: inP[d],
        coreIdWidth: coreIdWidth,
        outReady: bufOutReady[d],
        name: 'in_buf_${dirNames[d]}',
      );
      inReadyOut[d] <= hop.output('inReady'); // Strictly ~skidValidQ (FF Q!)
      bufV.add(hop.output('outValid'));
      bufT.add(hop.output('outType'));
      bufSc.add(hop.output('outSrcCore'));
      bufDc.add(hop.output('outDstCore'));
      bufP.add(hop.output('outPayload'));
    }

    if (pipelineRouter) {
      final hopL = RegisteredNocHop(
        clk: clk,
        reset: reset,
        inValid: lV,
        inType: lT,
        inSrcCore: fullMyId,
        inDstCore: lDc,
        inPayload: lP,
        coreIdWidth: coreIdWidth,
        outReady: bufOutReady[4],
        name: 'in_buf_l',
      );
      inReadyOut[4] <= hopL.output('inReady'); // Strictly ~skidValidQ (FF Q!)
      bufV.add(hopL.output('outValid'));
      bufT.add(hopL.output('outType'));
      bufSc.add(hopL.output('outSrcCore'));
      bufDc.add(hopL.output('outDstCore'));
      bufP.add(hopL.output('outPayload'));
    }

    // Unified 5-input stream array: 0=N, 1=S, 2=E, 3=W, 4=L
    final srcV = pipelineRouter ? bufV : [...bufV, lV];
    final srcT = pipelineRouter ? bufT : [...bufT, lT];
    final srcSc = pipelineRouter ? bufSc : [...bufSc, fullMyId];
    final srcDc = pipelineRouter ? bufDc : [...bufDc, lDc];
    final srcP = pipelineRouter ? bufP : [...bufP, lP];

    // 2. XY Route Decode per input port (purely from registered head-of-line dst!)
    //    When enableClusterRouting=true, id = {node_y, node_x, tile_y, tile_x}:
    //      - If dst_node == my_node: route locally on (tile_x, tile_y).
    //      - If dst_node != my_node: route toward the inter-node XY edge
    //        (node_x first -> E/W die edge, then node_y -> S/N die edge).
    final myX = tileId.slice(xWidth - 1, 0);
    final myY = tileId.slice(localIdWidth - 1, xWidth);
    final halfX = Const(meshCols >> 1, width: xWidth);
    final halfY = Const(meshRows >> 1, width: yWidth);

    final myNX = enableClusterRouting
        ? myNodeIdIn!.slice(nodeXWidth - 1, 0)
        : null;
    final myNY = enableClusterRouting
        ? myNodeIdIn!.slice(nodeIdWidth - 1, nodeXWidth)
        : null;
    final halfNX = enableClusterRouting
        ? Const(clusterCols >> 1, width: nodeXWidth)
        : null;
    final halfNY = enableClusterRouting
        ? Const(clusterRows >> 1, width: nodeYWidth)
        : null;

    // routeReq[inPort][outPort]: 1 if inPort is valid and targets outPort
    // Out ports: 0=N, 1=S, 2=E, 3=W, 4=L
    final routeReq = List.generate(5, (i) {
      final dstX = srcDc[i].slice(xWidth - 1, 0);
      final dstY = srcDc[i].slice(localIdWidth - 1, xWidth);
      final xEq = dstX.eq(myX);
      final yEq = dstY.eq(myY);

      final Logic localEast;
      final Logic localWest;
      final Logic localSouth;
      final Logic localNorth;

      if (torus) {
        final dx = dstX - myX;
        final dy = dstY - myY;
        localEast = (~xEq) & dx.lte(halfX);
        localWest = (~xEq) & (~dx.lte(halfX));
        localSouth = xEq & (~yEq) & dy.lte(halfY);
        localNorth = xEq & (~yEq) & (~dy.lte(halfY));
      } else {
        localEast = (~xEq) & dstX.gt(myX);
        localWest = (~xEq) & (~dstX.gt(myX));
        localSouth = xEq & (~yEq) & dstY.gt(myY);
        localNorth = xEq & (~yEq) & (~dstY.gt(myY));
      }
      final localHere = xEq & yEq;

      final Logic goEast;
      final Logic goWest;
      final Logic goSouth;
      final Logic goNorth;
      final Logic goLocal;

      if (enableClusterRouting) {
        final dstNode = srcDc[i].slice(coreIdWidth - 1, localIdWidth);
        final dstNX = dstNode.slice(nodeXWidth - 1, 0);
        final dstNY = dstNode.slice(nodeIdWidth - 1, nodeXWidth);
        final nxEq = dstNX.eq(myNX!);
        final nyEq = dstNY.eq(myNY!);
        final isLocalNode = nxEq & nyEq;

        final Logic remEast;
        final Logic remWest;
        final Logic remSouth;
        final Logic remNorth;

        if (torus) {
          final dnx = dstNX - myNX;
          final dny = dstNY - myNY;
          remEast = (~nxEq) & dnx.lte(halfNX!);
          remWest = (~nxEq) & (~dnx.lte(halfNX));
          remSouth = nxEq & (~nyEq) & dny.lte(halfNY!);
          remNorth = nxEq & (~nyEq) & (~dny.lte(halfNY));
        } else {
          remEast = (~nxEq) & dstNX.gt(myNX);
          remWest = (~nxEq) & (~dstNX.gt(myNX));
          remSouth = nxEq & (~nyEq) & dstNY.gt(myNY);
          remNorth = nxEq & (~nyEq) & (~dstNY.gt(myNY));
        }

        goEast = mux(isLocalNode, localEast, remEast);
        goWest = mux(isLocalNode, localWest, remWest);
        goSouth = mux(isLocalNode, localSouth, remSouth);
        goNorth = mux(isLocalNode, localNorth, remNorth);
        goLocal = isLocalNode & localHere;
      } else {
        goEast = localEast;
        goWest = localWest;
        goSouth = localSouth;
        goNorth = localNorth;
        goLocal = localHere;
      }

      return <Logic>[
        srcV[i] & goNorth, // 0 = N
        srcV[i] & goSouth, // 1 = S
        srcV[i] & goEast,  // 2 = E
        srcV[i] & goWest,  // 3 = W
        srcV[i] & goLocal, // 4 = L
      ];
    });

    // 3. XY-pruned candidate input lists per output port:
    //    - N_out (0): S(1), E(2), W(3), L(4)  [never N(0)]
    //    - S_out (1): N(0), E(2), W(3), L(4)  [never S(1)]
    //    - E_out (2): W(3), L(4)              [XY forbids N/S -> X turns!]
    //    - W_out (3): E(2), L(4)              [XY forbids N/S -> X turns!]
    //    - L_out (4): N(0), S(1), E(2), W(3), L(4)
    const candidatesPerOut = <List<int>>[
      [1, 2, 3, 4],    // N_out
      [0, 2, 3, 4],    // S_out
      [3, 4],          // E_out
      [2, 4],          // W_out
      [0, 1, 2, 3, 4], // L_out
    ];

    // Collect grant*outReady signals back to each input port (5 inputs)
    final inputConsumedTerms = List.generate(5, (_) => <Logic>[]);

    for (var outIdx = 0; outIdx < 5; outIdx++) {
      final cands = candidatesPerOut[outIdx];
      final k = cands.length;
      final ptrWidth = (k - 1).bitLength; // 1 for k=2, 2 for k=4, 3 for k=5
      final rrPtr = Logic(name: 'rr_ptr_${dirNames[outIdx]}', width: ptrWidth);

      final reqs = [for (final inIdx in cands) routeReq[inIdx][outIdx]];
      final anyReq = reqs.reduce((a, b) => a | b);

      // Build rotating priority one-hot grants purely from FF-backed `reqs` & `rrPtr`
      final grants = _buildRoundRobinGrants(
        reqs: reqs,
        rrPtr: rrPtr,
        prefix: 'arb_${dirNames[outIdx]}',
      );

      // Advance round-robin pointer strictly past the winning slot on fire
      final nextPtr = Logic(name: 'rr_next_${dirNames[outIdx]}', width: ptrWidth);
      Combinational([
        nextPtr < rrPtr,
        If.block([
          Iff(grants[0], [nextPtr < Const(1 % k, width: ptrWidth)]),
          for (var c = 1; c < k; c++)
            ElseIf(grants[c], [
              nextPtr < Const((c + 1) % k, width: ptrWidth),
            ]),
        ]),
      ]);

      // Output payload/header mux (depends strictly on internal FFs, NEVER outReady!)
      final selT = Logic(name: 'out_t_${dirNames[outIdx]}');
      final selSc = Logic(name: 'out_sc_${dirNames[outIdx]}', width: coreIdWidth);
      final selDc = Logic(name: 'out_dc_${dirNames[outIdx]}', width: coreIdWidth);
      final selP = Logic(name: 'out_p_${dirNames[outIdx]}', width: dw);

      Combinational([
        selT < Const(0),
        selSc < Const(0, width: coreIdWidth),
        selDc < Const(0, width: coreIdWidth),
        selP < Const(0, width: dw),
        If.block([
          Iff(grants[0], [
            selT < srcT[cands[0]],
            selSc < srcSc[cands[0]],
            selDc < srcDc[cands[0]],
            selP < srcP[cands[0]],
          ]),
          for (var c = 1; c < k; c++)
            ElseIf(grants[c], [
              selT < srcT[cands[c]],
              selSc < srcSc[cands[c]],
              selDc < srcDc[cands[c]],
              selP < srcP[cands[c]],
            ]),
        ]),
      ]);

      // Track I.4: Optional 2-stage output-registered elastic pipeline (`SW_ALLOC/XBAR -> OUT_BUF`)
      // Cuts inter-tile forward & backward logic to ZERO gates (FF Q -> wire -> FF D)
      // and isolates external outReady from the arbiter/crossbar while sustaining 1.0 flit/cyc!
      final Logic arbReady;
      if (pipelineRouter) {
        final outBuf = RegisteredNocHop(
          clk: clk,
          reset: reset,
          inValid: anyReq,
          inType: selT,
          inSrcCore: selSc,
          inDstCore: selDc,
          inPayload: selP,
          coreIdWidth: coreIdWidth,
          outReady: outReady[outIdx],
          name: 'out_buf_${dirNames[outIdx]}',
        );
        arbReady = outBuf.output('inReady'); // Strictly ~skidValidQ (local FF Q!)
        outValidOut[outIdx] <= outBuf.output('outValid');
        if (lowPowerIdleHold) {
          final obV = outBuf.output('outValid');
          final holdT = Logic(name: 'hold_t_${dirNames[outIdx]}');
          final holdSc =
              Logic(name: 'hold_sc_${dirNames[outIdx]}', width: coreIdWidth);
          final holdDc =
              Logic(name: 'hold_dc_${dirNames[outIdx]}', width: coreIdWidth);
          final holdP = Logic(name: 'hold_p_${dirNames[outIdx]}', width: dw);
          Sequential(clk, reset: reset, resetValues: {
            holdT: Const(0, width: 1),
            holdSc: Const(0, width: coreIdWidth),
            holdDc: Const(0, width: coreIdWidth),
            holdP: Const(0, width: dw),
          }, [
            If(obV, then: [
              holdT < outBuf.output('outType'),
              holdSc < outBuf.output('outSrcCore'),
              holdDc < outBuf.output('outDstCore'),
              holdP < outBuf.output('outPayload'),
            ]),
          ]);
          outTypeOut[outIdx] <= mux(obV, outBuf.output('outType'), holdT);
          outSrcOut[outIdx] <= mux(obV, outBuf.output('outSrcCore'), holdSc);
          outDstOut[outIdx] <= mux(obV, outBuf.output('outDstCore'), holdDc);
          outPayloadOut[outIdx] <= mux(obV, outBuf.output('outPayload'), holdP);
        } else {
          outTypeOut[outIdx] <= outBuf.output('outType');
          outSrcOut[outIdx] <= outBuf.output('outSrcCore');
          outDstOut[outIdx] <= outBuf.output('outDstCore');
          outPayloadOut[outIdx] <= outBuf.output('outPayload');
        }
      } else {
        arbReady = outReady[outIdx];
        outValidOut[outIdx] <= anyReq;
        if (lowPowerIdleHold) {
          final holdT = Logic(name: 'hold_t_${dirNames[outIdx]}');
          final holdSc =
              Logic(name: 'hold_sc_${dirNames[outIdx]}', width: coreIdWidth);
          final holdDc =
              Logic(name: 'hold_dc_${dirNames[outIdx]}', width: coreIdWidth);
          final holdP = Logic(name: 'hold_p_${dirNames[outIdx]}', width: dw);
          Sequential(clk, reset: reset, resetValues: {
            holdT: Const(0, width: 1),
            holdSc: Const(0, width: coreIdWidth),
            holdDc: Const(0, width: coreIdWidth),
            holdP: Const(0, width: dw),
          }, [
            If(anyReq, then: [
              holdT < selT,
              holdSc < selSc,
              holdDc < selDc,
              holdP < selP,
            ]),
          ]);
          outTypeOut[outIdx] <= mux(anyReq, selT, holdT);
          outSrcOut[outIdx] <= mux(anyReq, selSc, holdSc);
          outDstOut[outIdx] <= mux(anyReq, selDc, holdDc);
          outPayloadOut[outIdx] <= mux(anyReq, selP, holdP);
        } else {
          outTypeOut[outIdx] <= selT;
          outSrcOut[outIdx] <= selSc;
          outDstOut[outIdx] <= selDc;
          outPayloadOut[outIdx] <= selP;
        }
      }

      Sequential(clk, reset: reset, resetValues: {
        rrPtr: 0,
      }, [
        If(anyReq & arbReady, then: [
          rrPtr < nextPtr,
        ]),
      ]);

      // Feed granted-and-ready consume pulse back to each candidate input buffer
      for (var c = 0; c < k; c++) {
        inputConsumedTerms[cands[c]].add(grants[c] & arbReady);
      }
    }

    // Wire consumed pulses back to input buffers (and Local NI if unpipelined)
    for (var d = 0; d < 4; d++) {
      bufOutReady[d] <= inputConsumedTerms[d].reduce((a, b) => a | b);
    }
    if (pipelineRouter) {
      bufOutReady[4] <= inputConsumedTerms[4].reduce((a, b) => a | b);
    } else {
      inReadyOut[4] <= inputConsumedTerms[4].reduce((a, b) => a | b);
    }
  }

  /// Generates a combinational one-hot round-robin grant vector of length `reqs.length`.
  static List<Logic> _buildRoundRobinGrants({
    required List<Logic> reqs,
    required Logic rrPtr,
    required String prefix,
  }) {
    final k = reqs.length;
    final ptrWidth = rrPtr.width;
    final grants = List.generate(k, (c) => Logic(name: '${prefix}_g_$c'));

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

    final caseItems = [
      for (var p = 0; p < k; p++) CaseItem(Const(p, width: ptrWidth), buildOrder(p)),
    ];

    Combinational([
      for (var c = 0; c < k; c++) grants[c] < Const(0),
      Case(rrPtr, caseItems, defaultItem: buildOrder(0)),
    ]);

    return grants;
  }

  Logic get nInReady => output('n_in_ready');
  Logic get sInReady => output('s_in_ready');
  Logic get eInReady => output('e_in_ready');
  Logic get wInReady => output('w_in_ready');
  Logic get lInReady => output('l_in_ready');

  Logic get nOutValid => output('n_out_valid');
  Logic get nOutType => output('n_out_type');
  Logic get nOutSrc => output('n_out_src');
  Logic get nOutDst => output('n_out_dst');
  Logic get nOutPayload => output('n_out_payload');

  Logic get sOutValid => output('s_out_valid');
  Logic get sOutType => output('s_out_type');
  Logic get sOutSrc => output('s_out_src');
  Logic get sOutDst => output('s_out_dst');
  Logic get sOutPayload => output('s_out_payload');

  Logic get eOutValid => output('e_out_valid');
  Logic get eOutType => output('e_out_type');
  Logic get eOutSrc => output('e_out_src');
  Logic get eOutDst => output('e_out_dst');
  Logic get eOutPayload => output('e_out_payload');

  Logic get wOutValid => output('w_out_valid');
  Logic get wOutType => output('w_out_type');
  Logic get wOutSrc => output('w_out_src');
  Logic get wOutDst => output('w_out_dst');
  Logic get wOutPayload => output('w_out_payload');

  Logic get lOutValid => output('l_out_valid');
  Logic get lOutType => output('l_out_type');
  Logic get lOutSrc => output('l_out_src');
  Logic get lOutDst => output('l_out_dst');
  Logic get lOutPayload => output('l_out_payload');
}
