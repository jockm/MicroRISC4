// ==============================================================================
// FILE: hdl/mr4/lib/conveyor_unit.dart
// Phase 8 Track 8.1b: Per-Core Memory Conveyor MMIO + Wired-AND Ring Barrier
//
// Exposes MMIO 0x002C-0x002F (CPU_CAPS2.b1, SDRAM-cached cores only):
//   0x002C CONV_CTRL  (W): b0=READY, b1=FLUSH, b2=ABORT/RESET
//   0x002D CONV_STAT  (R): b0=READY_Q, b1=BUSY, b2=STEP_PULSE, [15:8]=SLOT_IDX
//   0x002E CONV_BASE  (R): logical window base (0x10000 - conveyorWords)
//   0x002F CONV_EPOCH (R): monotonic 16-bit step epoch counter
//
// Window [CONV_BASE .. 0xFFFF] is always pinned and excluded from bank switching.
// `convReady` asserts only when `readyQ == 1`, `flushBusy == 0`, and `vecBusy == 0`.
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'constants.dart';

class ConveyorUnit extends Module {
  final int ringId;
  final int ringSize;
  final int conveyorWords;
  final int convBase;

  Logic get rdata => output('rdata');
  Logic get match => output('match');
  Logic get convReady => output('conv_ready');
  Logic get slotIdx => output('slot_idx');
  Logic get epoch => output('epoch');
  Logic get flushReq => output('flush_req');

  ConveyorUnit({
    required Logic clk,
    required Logic rstN,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    required Logic convStep,
    required Logic flushDone,
    required Logic vecBusy,
    this.ringId = 0,
    this.ringSize = 4,
    this.conveyorWords = MicroRISC4Constants.defaultConveyorWords,
    super.name = 'conveyor_unit',
  })  : assert(ringSize >= 2 && ringSize <= 256),
        assert(conveyorWords >= 8 && (conveyorWords & (conveyorWords - 1)) == 0),
        convBase = MicroRISC4Constants.memDepth - conveyorWords {
    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    portBAddr = addInput('port_b_addr', portBAddr, width: 16);
    portBWdata = addInput('port_b_wdata', portBWdata, width: 16);
    portBWe = addInput('port_b_we', portBWe);
    portBEn = addInput('port_b_en', portBEn);
    convStep = addInput('conv_step', convStep);
    flushDone = addInput('flush_done', flushDone);
    vecBusy = addInput('vec_busy', vecBusy);

    final rdataOut = addOutput('rdata', width: 16);
    final matchOut = addOutput('match');
    final convReadyOut = addOutput('conv_ready');
    final slotIdxOut = addOutput('slot_idx', width: 8);
    final epochOut = addOutput('epoch', width: 16);
    final flushReqOut = addOutput('flush_req');

    final isMatch = portBAddr
        .slice(15, 2)
        .eq(Const(MicroRISC4Constants.addrConvCtrl >> 2, width: 14));
    final off = portBAddr.slice(1, 0);
    final wr = portBEn & portBWe & isMatch & off.eq(Const(0, width: 2));

    final readyQ = Logic(name: 'ready_q');
    final flushBusyQ = Logic(name: 'flush_busy_q');
    final stepPulseQ = Logic(name: 'step_pulse_q');
    final slotQ = Logic(name: 'slot_q', width: 8);
    final epochQ = Logic(name: 'epoch_q', width: 16);

    final nextSlot = mux(
      slotQ.eq(Const(0, width: 8)),
      Const(ringSize - 1, width: 8),
      slotQ - Const(1, width: 8),
    );
    final rdStat = portBEn & (~portBWe) & isMatch & off.eq(Const(1, width: 2));
    final resetActive = ~rstN;

    Sequential(
      clk,
      reset: resetActive,
      resetValues: {
        readyQ: Const(0, width: 1),
        flushBusyQ: Const(0, width: 1),
        stepPulseQ: Const(0, width: 1),
        slotQ: Const(ringId & 0xFF, width: 8),
        epochQ: Const(0, width: 16),
      },
      [
        If(convStep, then: [
          readyQ < Const(0, width: 1),
          flushBusyQ < Const(0, width: 1),
          stepPulseQ < Const(1, width: 1),
          slotQ < nextSlot,
          epochQ < epochQ + Const(1, width: 16),
        ], orElse: [
          If(flushBusyQ & flushDone, then: [
            flushBusyQ < Const(0, width: 1),
          ]),
          If(rdStat, then: [
            stepPulseQ < Const(0, width: 1),
          ]),
          If(wr, then: [
            If(portBWdata[2], then: [
              readyQ < Const(0, width: 1),
              flushBusyQ < Const(0, width: 1),
              stepPulseQ < Const(0, width: 1),
              slotQ < Const(ringId & 0xFF, width: 8),
              epochQ < Const(0, width: 16),
            ], orElse: [
              If(portBWdata[1], then: [
                flushBusyQ < Const(1, width: 1),
              ]),
              If(portBWdata[0], then: [
                readyQ < Const(1, width: 1),
                flushBusyQ < Const(1, width: 1),
              ]),
            ]),
          ]),
        ]),
      ],
    );

    final busy = flushBusyQ | vecBusy;
    final statWord = [
      slotQ,
      Const(0, width: 5),
      stepPulseQ,
      busy,
      readyQ,
    ].concat();

    rdataOut <= mux(
      off.eq(Const(1, width: 2)),
      statWord,
      mux(
        off.eq(Const(2, width: 2)),
        Const(convBase & 0xFFFF, width: 16),
        mux(
          off.eq(Const(3, width: 2)),
          epochQ,
          Const(0, width: 16),
        ),
      ),
    );
    matchOut <= isMatch;
    convReadyOut <= readyQ & (~busy);
    slotIdxOut <= slotQ;
    epochOut <= epochQ;
    flushReqOut <= flushBusyQ;
  }
}

/// Top-level wired-AND global quiescence barrier across `N` participating cores.
class ConveyorBarrier extends Module {
  Logic get stepPulse => output('step_pulse');

  ConveyorBarrier({
    required List<Logic> coreReady,
    super.name = 'conveyor_barrier',
  }) : assert(coreReady.length >= 2) {
    final inputs = [
      for (var i = 0; i < coreReady.length; i++)
        addInput('ready_$i', coreReady[i]),
    ];
    final out = addOutput('step_pulse');
    Logic all = inputs[0];
    for (var i = 1; i < inputs.length; i++) {
      all = all & inputs[i];
    }
    out <= all;
  }
}
