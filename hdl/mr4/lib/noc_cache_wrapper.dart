import 'package:rohd/rohd.dart';
import 'constants.dart';
import 'memory_factory.dart';
import 'mesh_router.dart';
import 'noc_router.dart';

/// Supported NoC interconnect topologies for `NocMultiCoreCacheWrapper` & FPGA tops.
enum NocTopology {
  ring1d,
  mesh2d,
  torus2d;

  static NocTopology parse(String raw) {
    switch (raw.toLowerCase()) {
      case 'mesh':
      case 'mesh2d':
        return NocTopology.mesh2d;
      case 'torus':
      case 'torus2d':
        return NocTopology.torus2d;
      case 'ring':
      case 'ring1d':
      default:
        return NocTopology.ring1d;
    }
  }
}

/// Ultra-lean 2-slot elastic registered ring hop stage (primary + skid buffer)
/// using narrow `coreIdWidth`-bit core IDs.
///
/// For 4 cores (`coreIdWidth = 2`), each flit is only **22 bits**
/// (`{dstLocal[0], type[0], srcCore[1:0], dstCore[1:0], payload[15:0]}`),
/// keeping hop cost to ~44 FFs while guaranteeing zero combinational loops,
/// 1-cycle per-hop latency, 1.0 packet/cycle line rate, and lossless
/// backpressure at >100 MHz.
class RegisteredNocHop extends Module {
  final int coreIdWidth;

  RegisteredNocHop({
    required Logic clk,
    required Logic reset,
    required Logic inValid,
    required Logic inType,
    required Logic inSrcCore,
    required Logic inDstCore,
    required Logic inPayload,
    this.coreIdWidth = 2,
    Logic? outReady,
    int? targetCoreId,
    Logic? targetCoreIdIn,
    super.name = 'reg_noc_hop',
    super.definitionName,
  }) {
    final packWidth = 1 + 1 + coreIdWidth + coreIdWidth + MicroRISC4Constants.dataWidth;

    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    final vIn = addInput('inValid', inValid);
    final tIn = addInput('inType', inType);
    final scIn = addInput('inSrcCore', inSrcCore, width: coreIdWidth);
    final dcIn = addInput('inDstCore', inDstCore, width: coreIdWidth);
    final pIn =
        addInput('inPayload', inPayload, width: MicroRISC4Constants.dataWidth);
    final rOut = addInput('outReady', outReady ?? Const(1));
    final Logic? targetIdPort = targetCoreIdIn != null
        ? addInput('targetCoreId', targetCoreIdIn, width: coreIdWidth)
        : null;

    final inReadyOut = addOutput('inReady');
    final vOut = addOutput('outValid');
    final dstLocalOut = addOutput('outDstLocal');
    final tOut = addOutput('outType');
    final scOut = addOutput('outSrcCore', width: coreIdWidth);
    final dcOut = addOutput('outDstCore', width: coreIdWidth);
    final pOut = addOutput('outPayload', width: MicroRISC4Constants.dataWidth);

    final primaryValidQ = Logic(name: 'primaryValidQ');
    final primaryDataQ = Logic(name: 'primaryDataQ', width: packWidth);
    final skidValidQ = Logic(name: 'skidValidQ');
    final skidDataQ = Logic(name: 'skidDataQ', width: packWidth);

    final inDstLocal = targetIdPort != null
        ? dcIn.eq(targetIdPort)
        : (targetCoreId != null
            ? dcIn.eq(Const(targetCoreId, width: coreIdWidth))
            : Const(0));
    final inPack = [inDstLocal, tIn, scIn, dcIn, pIn].swizzle();
    final inReady = ~skidValidQ;
    final inAccept = vIn & inReady;
    final outAccept = primaryValidQ & rOut;

    const pHi = MicroRISC4Constants.dataWidth - 1;
    final dcLo = MicroRISC4Constants.dataWidth;
    final dcHi = dcLo + coreIdWidth - 1;
    final scLo = dcHi + 1;
    final scHi = scLo + coreIdWidth - 1;
    final tBit = scHi + 1;
    final locBit = tBit + 1;

    inReadyOut <= inReady;
    vOut <= primaryValidQ;
    dstLocalOut <= primaryDataQ[locBit];
    tOut <= primaryDataQ[tBit];
    scOut <= primaryDataQ.slice(scHi, scLo);
    dcOut <= primaryDataQ.slice(dcHi, dcLo);
    pOut <= primaryDataQ.slice(pHi, 0);

    Sequential(clk, reset: reset, resetValues: {
      primaryValidQ: 0,
      primaryDataQ: 0,
      skidValidQ: 0,
      skidDataQ: 0,
    }, [
      If(outAccept, then: [
        If(skidValidQ, then: [
          primaryValidQ < 1,
          primaryDataQ < skidDataQ,
          skidValidQ < 0,
        ], orElse: [
          If(inAccept, then: [
            primaryValidQ < 1,
            primaryDataQ < inPack,
          ], orElse: [
            primaryValidQ < 0,
          ]),
        ]),
      ], orElse: [
        If(inAccept, then: [
          If(primaryValidQ, then: [
            skidValidQ < 1,
            skidDataQ < inPack,
          ], orElse: [
            primaryValidQ < 1,
            primaryDataQ < inPack,
          ]),
        ]),
      ]),
    ]);
  }
}

/// Ultra-lean multi-core registered packet + doorbell interconnect wrapper.
/// Supports 1D Lean Elastic Ring (`ring1d`, default) as well as 2D XY-routed
/// Mesh (`mesh2d`) and Torus (`torus2d`) via `Mr4MeshRouter`.
class NocMultiCoreCacheWrapper extends Module {
  final int numCores;
  final int serverCoreId;
  final int fifoDepth;
  final int coreIdWidth;
  final int opRead;
  final int opWrite;
  final NocTopology topology;
  final int meshCols;
  final int meshRows;
  final bool pipelineRouter;
  final MemoryTarget memoryTarget;

  /// Derive default `(cols, rows)` with power-of-two `cols` for a 2D mesh of `n` cores.
  static (int, int) defaultMeshDims(int n) {
    // Pick largest power-of-two cols <= sqrt(n) or dividing n cleanly (e.g., 48 -> 8x6, 16 -> 4x4, 4 -> 2x2)
    var bestCols = 2;
    for (var c = 2; c <= n ~/ 2; c <<= 1) {
      if (n % c == 0) {
        final r = n ~/ c;
        if (r >= 2 && (c - r).abs() <= (bestCols - (n ~/ bestCols)).abs()) {
          bestCols = c;
        }
      }
    }
    return (bestCols, n ~/ bestCols);
  }

  NocMultiCoreCacheWrapper({
    required Logic clk,
    required Logic reset,
    List<Logic>? perCoreReset,
    required List<Logic> mmioAddr,
    required List<Logic> mmioWdata,
    required List<Logic> mmioWe,
    required List<Logic> mmioRe,
    required List<Logic> netOutReady,
    required Logic srvInjectValid,
    required Logic srvInjectType,
    required Logic srvInjectSrcCore,
    required Logic srvInjectDstCore,
    required Logic srvInjectPayload,
    this.numCores = 4,
    this.serverCoreId = 0,
    this.fifoDepth = 16,
    this.opRead = 0,
    this.opWrite = 1,
    this.topology = NocTopology.ring1d,
    int meshCols = 0,
    int meshRows = 0,
    this.pipelineRouter = false,
    this.memoryTarget = MemoryTarget.fpgaEcp5,
    super.name = 'noc_multicore_cache_wrapper',
  })  : meshCols = (topology == NocTopology.ring1d)
            ? 0
            : (meshCols > 0 ? meshCols : defaultMeshDims(numCores).$1),
        meshRows = (topology == NocTopology.ring1d)
            ? 0
            : (meshRows > 0 ? meshRows : defaultMeshDims(numCores).$2),
        coreIdWidth = NocRouterNi.idWidthForCores(numCores) {
    assert(numCores >= 1, 'numCores must be >= 1');
    if (topology != NocTopology.ring1d) {
      assert(this.meshCols * this.meshRows == numCores,
          '2D mesh/torus dimensions ${this.meshCols}x${this.meshRows} must equal numCores=$numCores');
    }
    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    final coreResets = <Logic>[];
    if (perCoreReset != null) {
      assert(perCoreReset.length == numCores,
          'perCoreReset length must match numCores');
      for (var c = 0; c < numCores; c++) {
        coreResets.add(addInput('coreReset_$c', perCoreReset[c]));
      }
    } else {
      for (var c = 0; c < numCores; c++) {
        coreResets.add(reset);
      }
    }

    final addrs = <Logic>[];
    final wdatas = <Logic>[];
    final wes = <Logic>[];
    final res = <Logic>[];
    final readys = <Logic>[];

    for (var c = 0; c < numCores; c++) {
      addrs.add(addInput('mmioAddr_$c', mmioAddr[c],
          width: MicroRISC4Constants.addrWidth));
      wdatas.add(addInput('mmioWdata_$c', mmioWdata[c],
          width: MicroRISC4Constants.dataWidth));
      wes.add(addInput('mmioWe_$c', mmioWe[c]));
      res.add(addInput('mmioRe_$c', mmioRe[c]));
      readys.add(addInput('netOutReady_$c', netOutReady[c]));
      addOutput('mmioRdata_$c', width: MicroRISC4Constants.dataWidth);
      addOutput('mmioRdataReg_$c', width: MicroRISC4Constants.dataWidth);
      addOutput('mboxTrapReq_$c');
      addOutput('netOutValid_$c');
      addOutput('netOutType_$c');
      addOutput('netOutDstCore_$c', width: coreIdWidth);
      addOutput('netOutPayload_$c', width: MicroRISC4Constants.dataWidth);
    }

    final srvV = addInput('srvInjectValid', srvInjectValid);
    final srvT = addInput('srvInjectType', srvInjectType);
    final srvSc = addInput('srvInjectSrcCore', srvInjectSrcCore, width: coreIdWidth);
    final srvDc = addInput('srvInjectDstCore', srvInjectDstCore, width: coreIdWidth);
    final srvP = addInput('srvInjectPayload', srvInjectPayload,
        width: MicroRISC4Constants.dataWidth);

    // Local NI RX/TX wires
    final niInV = List.generate(numCores, (i) => Logic(name: 'niInV_$i'));
    final niInT = List.generate(numCores, (i) => Logic(name: 'niInT_$i'));
    final niInSc = List.generate(
        numCores, (i) => Logic(name: 'niInSc_$i', width: coreIdWidth));
    final niInP = List.generate(
      numCores,
      (i) => Logic(name: 'niInP_$i', width: MicroRISC4Constants.dataWidth),
    );
    final niOutReady =
        List.generate(numCores, (i) => Logic(name: 'niOutReady_$i'));

    final nis = <NocRouterNi>[];
    for (var c = 0; c < numCores; c++) {
      final ni = NocRouterNi(
        clk: clk,
        reset: coreResets[c],
        mmioAddr: addrs[c],
        mmioWdata: wdatas[c],
        mmioWe: wes[c],
        mmioRe: res[c],
        netInValid: niInV[c],
        netInType: niInT[c],
        netInSrcCore: niInSc[c],
        netInPayload: niInP[c],
        netOutReady: niOutReady[c],
        coreId: c,
        numCores: numCores,
        fifoDepth: fifoDepth,
        meshCols: this.meshCols,
        meshRows: this.meshRows,
        memoryTarget: memoryTarget,
        name: 'noc_ni_core_$c',
      );
      nis.add(ni);

      output('mmioRdata_$c') <= ni.output('mmioRdata');
      output('mmioRdataReg_$c') <= ni.output('mmioRdataReg');
      output('mboxTrapReq_$c') <= ni.output('mboxTrapReq');
      output('netOutValid_$c') <= ni.output('netOutValid');
      output('netOutType_$c') <= ni.output('netOutType');
      output('netOutDstCore_$c') <= ni.output('netOutDstCore');
      output('netOutPayload_$c') <= ni.output('netOutPayload');
    }

    if (topology == NocTopology.ring1d) {
      // Narrow ring signals entering node c from upstream hop (c - 1) -> c
      final hopInV = List.generate(numCores, (i) => Logic(name: 'hopInV_$i'));
      final hopInT = List.generate(numCores, (i) => Logic(name: 'hopInT_$i'));
      final hopInSc = List.generate(
          numCores, (i) => Logic(name: 'hopInSc_$i', width: coreIdWidth));
      final hopInDc = List.generate(
          numCores, (i) => Logic(name: 'hopInDc_$i', width: coreIdWidth));
      final hopInP = List.generate(
        numCores,
        (i) => Logic(name: 'hopInP_$i', width: MicroRISC4Constants.dataWidth),
      );
      final hopInDstLocal =
          List.generate(numCores, (i) => Logic(name: 'hopInDstLocal_$i'));
      final hopInReady =
          List.generate(numCores, (i) => Logic(name: 'hopInReady_$i'));

      // Narrow ring signals leaving node c into downstream hop c -> (c + 1) % N
      final hopOutV = List.generate(numCores, (i) => Logic(name: 'hopOutV_$i'));
      final hopOutT = List.generate(numCores, (i) => Logic(name: 'hopOutT_$i'));
      final hopOutSc = List.generate(
          numCores, (i) => Logic(name: 'hopOutSc_$i', width: coreIdWidth));
      final hopOutDc = List.generate(
          numCores, (i) => Logic(name: 'hopOutDc_$i', width: coreIdWidth));
      final hopOutP = List.generate(
        numCores,
        (i) => Logic(name: 'hopOutP_$i', width: MicroRISC4Constants.dataWidth),
      );
      final hopOutReady =
          List.generate(numCores, (i) => Logic(name: 'hopOutReady_$i'));

      // 1D Lean Elastic Ring
      for (var c = 0; c < numCores; c++) {
        final nextCore = (c + 1) % numCores;
        final hop = RegisteredNocHop(
          clk: clk,
          reset: coreResets[c],
          inValid: hopOutV[c],
          inType: hopOutT[c],
          inSrcCore: hopOutSc[c],
          inDstCore: hopOutDc[c],
          inPayload: hopOutP[c],
          coreIdWidth: coreIdWidth,
          outReady: hopInReady[nextCore],
          targetCoreId: nextCore,
          name: 'hop_${c}_to_$nextCore',
        );
        hopOutReady[c] <= hop.output('inReady');
        hopInV[nextCore] <= hop.output('outValid');
        hopInDstLocal[nextCore] <= hop.output('outDstLocal');
        hopInT[nextCore] <= hop.output('outType');
        hopInSc[nextCore] <= hop.output('outSrcCore');
        hopInDc[nextCore] <= hop.output('outDstCore');
        hopInP[nextCore] <= hop.output('outPayload');
      }

      // Per-node ring stop: local ejection + transit-priority forwarding + local injection
      for (var c = 0; c < numCores; c++) {
        final ni = nis[c];
        final coreIdConst = Const(c, width: coreIdWidth);

        final ringForLocal = hopInV[c] & hopInDstLocal[c];
        final ringForForward = hopInV[c] & (~hopInDstLocal[c]);
        final srvForCore = srvV & srvDc.eq(coreIdConst);

        niInV[c] <= srvForCore | ringForLocal;
        niInT[c] <= mux(srvForCore, srvT, hopInT[c]);
        niInSc[c] <= mux(srvForCore, srvSc, hopInSc[c]);
        niInP[c] <= mux(srvForCore, srvP, hopInP[c]);

        final localOutV = ni.output('netOutValid');
        final localOutT = ni.output('netOutType');
        final localOutDc = ni.output('netOutDstCore');
        final localOutP = ni.output('netOutPayload');
        final localInjectV = localOutV & readys[c];

        hopOutV[c] <= ringForForward | localInjectV;
        hopOutT[c] <= mux(ringForForward, hopInT[c], localOutT);
        hopOutSc[c] <= mux(ringForForward, hopInSc[c], coreIdConst);
        hopOutDc[c] <= mux(ringForForward, hopInDc[c], localOutDc);
        hopOutP[c] <= mux(ringForForward, hopInP[c], localOutP);

        niOutReady[c] <= readys[c] & hopOutReady[c] & (~ringForForward);

        hopInReady[c] <= mux(
          ringForLocal,
          (~srvForCore) & ni.output('netInReady'),
          mux(ringForForward, hopOutReady[c], Const(1)),
        );
      }
    } else {
      // 2D XY-Routed Mesh / Torus (meshCols x meshRows grid of Mr4MeshRouter)
      final isTorus = topology == NocTopology.torus2d;
      const dw = MicroRISC4Constants.dataWidth;
      final nInV = List.generate(numCores, (i) => Logic(name: 'm_nInV_$i'));
      final nInT = List.generate(numCores, (i) => Logic(name: 'm_nInT_$i'));
      final nInSc = List.generate(numCores, (i) => Logic(name: 'm_nInSc_$i', width: coreIdWidth));
      final nInDc = List.generate(numCores, (i) => Logic(name: 'm_nInDc_$i', width: coreIdWidth));
      final nInP = List.generate(numCores, (i) => Logic(name: 'm_nInP_$i', width: dw));
      final nOutR = List.generate(numCores, (i) => Logic(name: 'm_nOutR_$i'));

      final sInV = List.generate(numCores, (i) => Logic(name: 'm_sInV_$i'));
      final sInT = List.generate(numCores, (i) => Logic(name: 'm_sInT_$i'));
      final sInSc = List.generate(numCores, (i) => Logic(name: 'm_sInSc_$i', width: coreIdWidth));
      final sInDc = List.generate(numCores, (i) => Logic(name: 'm_sInDc_$i', width: coreIdWidth));
      final sInP = List.generate(numCores, (i) => Logic(name: 'm_sInP_$i', width: dw));
      final sOutR = List.generate(numCores, (i) => Logic(name: 'm_sOutR_$i'));

      final eInV = List.generate(numCores, (i) => Logic(name: 'm_eInV_$i'));
      final eInT = List.generate(numCores, (i) => Logic(name: 'm_eInT_$i'));
      final eInSc = List.generate(numCores, (i) => Logic(name: 'm_eInSc_$i', width: coreIdWidth));
      final eInDc = List.generate(numCores, (i) => Logic(name: 'm_eInDc_$i', width: coreIdWidth));
      final eInP = List.generate(numCores, (i) => Logic(name: 'm_eInP_$i', width: dw));
      final eOutR = List.generate(numCores, (i) => Logic(name: 'm_eOutR_$i'));

      final wInV = List.generate(numCores, (i) => Logic(name: 'm_wInV_$i'));
      final wInT = List.generate(numCores, (i) => Logic(name: 'm_wInT_$i'));
      final wInSc = List.generate(numCores, (i) => Logic(name: 'm_wInSc_$i', width: coreIdWidth));
      final wInDc = List.generate(numCores, (i) => Logic(name: 'm_wInDc_$i', width: coreIdWidth));
      final wInP = List.generate(numCores, (i) => Logic(name: 'm_wInP_$i', width: dw));
      final wOutR = List.generate(numCores, (i) => Logic(name: 'm_wOutR_$i'));

      final routers = <Mr4MeshRouter>[];
      for (var c = 0; c < numCores; c++) {
        final ni = nis[c];
        final coreIdConst = Const(c, width: coreIdWidth);
        final srvForCore = srvV & srvDc.eq(coreIdConst);
        final lOutReady = (~srvForCore) & ni.output('netInReady');
        final lInValid = ni.output('netOutValid') & readys[c];

        final rtr = Mr4MeshRouter(
          clk: clk,
          reset: coreResets[c],
          tileId: coreIdConst,
          nInValid: nInV[c],
          nInType: nInT[c],
          nInSrc: nInSc[c],
          nInDst: nInDc[c],
          nInPayload: nInP[c],
          nOutReady: nOutR[c],
          sInValid: sInV[c],
          sInType: sInT[c],
          sInSrc: sInSc[c],
          sInDst: sInDc[c],
          sInPayload: sInP[c],
          sOutReady: sOutR[c],
          eInValid: eInV[c],
          eInType: eInT[c],
          eInSrc: eInSc[c],
          eInDst: eInDc[c],
          eInPayload: eInP[c],
          eOutReady: eOutR[c],
          wInValid: wInV[c],
          wInType: wInT[c],
          wInSrc: wInSc[c],
          wInDst: wInDc[c],
          wInPayload: wInP[c],
          wOutReady: wOutR[c],
          lInValid: lInValid,
          lInType: ni.output('netOutType'),
          lInDst: ni.output('netOutDstCore'),
          lInPayload: ni.output('netOutPayload'),
          lOutReady: lOutReady,
          meshCols: this.meshCols,
          meshRows: this.meshRows,
          torus: isTorus,
          pipelineRouter: pipelineRouter,
          name: 'mesh_rtr_$c',
        );
        routers.add(rtr);

        niOutReady[c] <= readys[c] & rtr.lInReady;
        niInV[c] <= srvForCore | rtr.lOutValid;
        niInT[c] <= mux(srvForCore, srvT, rtr.lOutType);
        niInSc[c] <= mux(srvForCore, srvSc, rtr.lOutSrc);
        niInP[c] <= mux(srvForCore, srvP, rtr.lOutPayload);
      }

      // Wire 2D N/S/E/W neighbor links across the meshCols x meshRows grid
      int idOf(int x, int y) => y * this.meshCols + x;
      for (var y = 0; y < this.meshRows; y++) {
        for (var x = 0; x < this.meshCols; x++) {
          final idx = idOf(x, y);
          // North neighbor (y - 1)
          if (y > 0 || isTorus) {
            final nb = routers[idOf(x, (y - 1 + this.meshRows) % this.meshRows)];
            nInV[idx] <= nb.sOutValid;
            nInT[idx] <= nb.sOutType;
            nInSc[idx] <= nb.sOutSrc;
            nInDc[idx] <= nb.sOutDst;
            nInP[idx] <= nb.sOutPayload;
            nOutR[idx] <= nb.sInReady;
          } else {
            nInV[idx] <= Const(0);
            nInT[idx] <= Const(0);
            nInSc[idx] <= Const(0, width: coreIdWidth);
            nInDc[idx] <= Const(0, width: coreIdWidth);
            nInP[idx] <= Const(0, width: dw);
            nOutR[idx] <= Const(1);
          }
          // South neighbor (y + 1)
          if (y + 1 < this.meshRows || isTorus) {
            final nb = routers[idOf(x, (y + 1) % this.meshRows)];
            sInV[idx] <= nb.nOutValid;
            sInT[idx] <= nb.nOutType;
            sInSc[idx] <= nb.nOutSrc;
            sInDc[idx] <= nb.nOutDst;
            sInP[idx] <= nb.nOutPayload;
            sOutR[idx] <= nb.nInReady;
          } else {
            sInV[idx] <= Const(0);
            sInT[idx] <= Const(0);
            sInSc[idx] <= Const(0, width: coreIdWidth);
            sInDc[idx] <= Const(0, width: coreIdWidth);
            sInP[idx] <= Const(0, width: dw);
            sOutR[idx] <= Const(1);
          }
          // East neighbor (x + 1)
          if (x + 1 < this.meshCols || isTorus) {
            final nb = routers[idOf((x + 1) % this.meshCols, y)];
            eInV[idx] <= nb.wOutValid;
            eInT[idx] <= nb.wOutType;
            eInSc[idx] <= nb.wOutSrc;
            eInDc[idx] <= nb.wOutDst;
            eInP[idx] <= nb.wOutPayload;
            eOutR[idx] <= nb.wInReady;
          } else {
            eInV[idx] <= Const(0);
            eInT[idx] <= Const(0);
            eInSc[idx] <= Const(0, width: coreIdWidth);
            eInDc[idx] <= Const(0, width: coreIdWidth);
            eInP[idx] <= Const(0, width: dw);
            eOutR[idx] <= Const(1);
          }
          // West neighbor (x - 1)
          if (x > 0 || isTorus) {
            final nb = routers[idOf((x - 1 + this.meshCols) % this.meshCols, y)];
            wInV[idx] <= nb.eOutValid;
            wInT[idx] <= nb.eOutType;
            wInSc[idx] <= nb.eOutSrc;
            wInDc[idx] <= nb.eOutDst;
            wInP[idx] <= nb.eOutPayload;
            wOutR[idx] <= nb.eInReady;
          } else {
            wInV[idx] <= Const(0);
            wInT[idx] <= Const(0);
            wInSc[idx] <= Const(0, width: coreIdWidth);
            wInDc[idx] <= Const(0, width: coreIdWidth);
            wInP[idx] <= Const(0, width: dw);
            wOutR[idx] <= Const(1);
          }
        }
      }
    }
  }
}
