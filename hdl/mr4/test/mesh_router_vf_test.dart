// ==============================================================================
// FILE: hdl/mr4/test/mesh_router_vf_test.dart
// Phase 6 Track 6.1c — ROHD-VF 0.7 Prototype Testbench for Mr4MeshRouter
//
// Demonstrates structured UVM-style verification (Env / Sequencer / Driver /
// Monitor / Scoreboard) verifying lossless delivery and ordering under
// randomized downstream backpressure on the pipelined 2-stage mesh router.
// ==============================================================================

import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:microrisc4_rohd/mesh_router.dart';
import 'package:rohd/rohd.dart';
import 'package:rohd_vf/rohd_vf.dart';
import 'package:test/test.dart';

class _FlitItem extends SequenceItem {
  final int src;
  final int dst;
  final int type;
  final int payload;

  _FlitItem({
    required this.src,
    required this.dst,
    required this.type,
    required this.payload,
  });

  @override
  String toString() =>
      'Flit(src=$src, dst=$dst, type=$type, payload=0x${payload.toRadixString(16)})';
}

class _MeshWestDriver extends Driver<_FlitItem> {
  final Logic clk;
  final Logic reset;
  final Logic valid;
  final Logic type;
  final Logic src;
  final Logic dst;
  final Logic payload;
  final Logic ready;
  final Queue<_FlitItem> _pending = Queue<_FlitItem>();
  final void Function(_FlitItem item) onSent;

  _MeshWestDriver(
    super.name,
    super.parent, {
    required super.sequencer,
    required this.clk,
    required this.reset,
    required this.valid,
    required this.type,
    required this.src,
    required this.dst,
    required this.payload,
    required this.ready,
    required this.onSent,
  });

  @override
  Future<void> run(Phase phase) async {
    unawaited(super.run(phase));

    sequencer.stream.listen((item) {
      _pending.addLast(item);
    });

    while (true) {
      await clk.nextPosedge;
      if (reset.value.toInt() != 0 || _pending.isEmpty) {
        valid.put(0);
        continue;
      }

      final item = _pending.first;
      valid.put(1);
      type.put(item.type);
      src.put(item.src);
      dst.put(item.dst);
      payload.put(item.payload);

      if (ready.value.toInt() == 1) {
        onSent(_pending.removeFirst());
      }
    }
  }
}

class _MeshEastMonitor extends Monitor<_FlitItem> {
  final Logic clk;
  final Logic reset;
  final Logic valid;
  final Logic type;
  final Logic src;
  final Logic dst;
  final Logic payload;
  final Logic ready;

  _MeshEastMonitor(
    super.name,
    super.parent, {
    required this.clk,
    required this.reset,
    required this.valid,
    required this.type,
    required this.src,
    required this.dst,
    required this.payload,
    required this.ready,
  });

  @override
  Future<void> run(Phase phase) async {
    unawaited(super.run(phase));
    while (true) {
      await clk.nextPosedge;
      if (reset.value.toInt() != 0) continue;
      if (valid.value.toInt() == 1 && ready.value.toInt() == 1) {
        add(_FlitItem(
          src: src.value.toInt(),
          dst: dst.value.toInt(),
          type: type.value.toInt(),
          payload: payload.value.toInt(),
        ));
      }
    }
  }
}

class _MeshScoreboard extends Component {
  final Stream<_FlitItem> receivedStream;
  final Queue<_FlitItem> _expected = Queue<_FlitItem>();
  int matchedCount = 0;
  int mismatchCount = 0;
  int unexpectedCount = 0;

  _MeshScoreboard(
    super.name,
    super.parent, {
    required this.receivedStream,
  });

  void expectFlit(_FlitItem flit) {
    _expected.addLast(flit);
  }

  @override
  Future<void> run(Phase phase) async {
    unawaited(super.run(phase));
    receivedStream.listen((actual) {
      if (_expected.isEmpty) {
        unexpectedCount++;
        return;
      }
      final exp = _expected.removeFirst();
      if (actual.src == exp.src &&
          actual.dst == exp.dst &&
          actual.type == exp.type &&
          actual.payload == exp.payload) {
        matchedCount++;
      } else {
        mismatchCount++;
      }
    });
  }

  bool get isClean =>
      _expected.isEmpty && mismatchCount == 0 && unexpectedCount == 0;
}

class _MeshRouterVfEnv extends Env {
  late final Sequencer<_FlitItem> sequencer;
  late final _MeshWestDriver driver;
  late final _MeshEastMonitor monitor;
  late final _MeshScoreboard scoreboard;

  _MeshRouterVfEnv({
    required Logic clk,
    required Logic reset,
    required Logic wInValid,
    required Logic wInType,
    required Logic wInSrc,
    required Logic wInDst,
    required Logic wInPayload,
    required Logic wInReady,
    required Logic eOutValid,
    required Logic eOutType,
    required Logic eOutSrc,
    required Logic eOutDst,
    required Logic eOutPayload,
    required Logic eOutReady,
  }) : super('mesh_router_vf_env', null) {
    sequencer = Sequencer<_FlitItem>('west_seq', this);
    monitor = _MeshEastMonitor(
      'east_mon',
      this,
      clk: clk,
      reset: reset,
      valid: eOutValid,
      type: eOutType,
      src: eOutSrc,
      dst: eOutDst,
      payload: eOutPayload,
      ready: eOutReady,
    );
    scoreboard = _MeshScoreboard(
      'scoreboard',
      this,
      receivedStream: monitor.stream,
    );
    driver = _MeshWestDriver(
      'west_drv',
      this,
      sequencer: sequencer,
      clk: clk,
      reset: reset,
      valid: wInValid,
      type: wInType,
      src: wInSrc,
      dst: wInDst,
      payload: wInPayload,
      ready: wInReady,
      onSent: scoreboard.expectFlit,
    );
  }
}

void main() {
  test('ROHD-VF: Mr4MeshRouter lossless West->East under backpressure',
      () async {
    const numFlits = 64;
    const meshCols = 4;
    const meshRows = 4;
    const idWidth = 4;
    const tile11 = (1 << 2) | 1; // (x=1, y=1)
    const srcWest = (1 << 2) | 0; // (x=0, y=1)
    const dstEast = (1 << 2) | 3; // (x=3, y=1)

    final clk = SimpleClockGenerator(10).clk;
    final reset = Logic(name: 'reset');
    final tileId = Logic(name: 'tile_id', width: idWidth);

    final zero1 = Const(0);
    final zeroId = Const(0, width: idWidth);
    final zeroData = Const(0, width: 16);
    final one1 = Const(1);

    final wInValid = Logic(name: 'w_in_valid');
    final wInType = Logic(name: 'w_in_type');
    final wInSrc = Logic(name: 'w_in_src', width: idWidth);
    final wInDst = Logic(name: 'w_in_dst', width: idWidth);
    final wInPayload = Logic(name: 'w_in_payload', width: 16);
    final eOutReady = Logic(name: 'e_out_ready');

    final dut = Mr4MeshRouter(
      clk: clk,
      reset: reset,
      tileId: tileId,
      nInValid: zero1,
      nInType: zero1,
      nInSrc: zeroId,
      nInDst: zeroId,
      nInPayload: zeroData,
      nOutReady: one1,
      sInValid: zero1,
      sInType: zero1,
      sInSrc: zeroId,
      sInDst: zeroId,
      sInPayload: zeroData,
      sOutReady: one1,
      eInValid: zero1,
      eInType: zero1,
      eInSrc: zeroId,
      eInDst: zeroId,
      eInPayload: zeroData,
      eOutReady: eOutReady,
      wInValid: wInValid,
      wInType: wInType,
      wInSrc: wInSrc,
      wInDst: wInDst,
      wInPayload: wInPayload,
      wOutReady: one1,
      lInValid: zero1,
      lInType: zero1,
      lInDst: zeroId,
      lInPayload: zeroData,
      lOutReady: one1,
      meshCols: meshCols,
      meshRows: meshRows,
      pipelineRouter: true,
    );
    await dut.build();

    final env = _MeshRouterVfEnv(
      clk: clk,
      reset: reset,
      wInValid: wInValid,
      wInType: wInType,
      wInSrc: wInSrc,
      wInDst: wInDst,
      wInPayload: wInPayload,
      wInReady: dut.wInReady,
      eOutValid: dut.eOutValid,
      eOutType: dut.eOutType,
      eOutSrc: dut.eOutSrc,
      eOutDst: dut.eOutDst,
      eOutPayload: dut.eOutPayload,
      eOutReady: eOutReady,
    );

    // Initialize inputs before starting simulator
    reset.put(1);
    tileId.put(tile11);
    wInValid.put(0);
    wInType.put(0);
    wInSrc.put(0);
    wInDst.put(0);
    wInPayload.put(0);
    eOutReady.put(0);

    unawaited(env.run(Phase()));
    unawaited(Simulator.run());
    try {
      await clk.nextPosedge;
      await clk.nextPosedge;
      reset.put(0);

      for (var i = 0; i < numFlits; i++) {
        env.sequencer.add(_FlitItem(
          src: srcWest,
          dst: dstEast,
          type: i & 1,
          payload: 0xA000 | i,
        ));
      }

      // Deterministic pseudo-random downstream backpressure on East port
      final rng = Random(0x256);
      var cycles = 0;
      while (env.scoreboard.matchedCount < numFlits && cycles < 500) {
        eOutReady.put(rng.nextBool() ? 1 : 0);
        await clk.nextPosedge;
        cycles++;
      }

      // Drain 2 extra idle cycles to catch any spurious duplicate flits
      eOutReady.put(1);
      await clk.nextPosedge;
      await clk.nextPosedge;

      expect(env.scoreboard.matchedCount, equals(numFlits));
      expect(env.scoreboard.mismatchCount, equals(0));
      expect(env.scoreboard.unexpectedCount, equals(0));
      expect(env.scoreboard.isClean, isTrue);
    } finally {
      await Simulator.endSimulation();
    }
  });
}
