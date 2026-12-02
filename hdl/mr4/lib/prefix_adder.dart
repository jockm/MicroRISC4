// ==============================================================================
// FILE: hdl/mr4/lib/prefix_adder.dart
// 16-Bit Kogge-Stone Parallel-Prefix Adder & Incrementer (Phase 4 Track I.1)
//
// Replaces Yosys's inferred 16-stage ripple/LCU chain on ASIC stdcell targets
// with a strictly 4-level log2(16) parallel-prefix carry network while
// simultaneously emitting sum and ~sum (for pre-inverted forwarding latches)
// with zero trailing inverter delay.
// ==============================================================================

import 'package:rohd/rohd.dart';

/// 16-bit Kogge-Stone parallel-prefix adder computing:
///   sum    = (a + b + cin) & 0xFFFF
///   sumInv = ~sum  (computed in parallel via XNOR, zero extra inverter level)
///   cout   = carry out of bit 15
class KoggeStoneAdder16 extends Module {
  Logic get sum => output('sum');
  Logic get sumInv => output('sum_inv');
  Logic get cout => output('cout');

  KoggeStoneAdder16(
    Logic a,
    Logic b,
    Logic cin, {
    super.name = 'kogge_stone_adder16',
  }) {
    final inA = addInput('a', a, width: 16);
    final inB = addInput('b', b, width: 16);
    final inCin = addInput('cin', cin);

    final outSum = addOutput('sum', width: 16);
    final outSumInv = addOutput('sum_inv', width: 16);
    final outCout = addOutput('cout');

    // Stage 0: Fast OR-propagate (pCarry) for the carry tree (1 gate vs 3-gate XOR!),
    // Generate (g0), and XOR-propagate (pSum) computed in parallel for final sum.
    final pSum = List<Logic>.generate(16, (i) => inA[i] ^ inB[i]);
    final pCarry = List<Logic>.generate(16, (i) => inA[i] | inB[i]);
    final g0 = List<Logic>.generate(16, (i) => inA[i] & inB[i]);

    // Effective stage-0 prefix vectors (bit 0 folds cin directly into G_0).
    var gCur = List<Logic>.generate(
      16,
      (i) => i == 0 ? (g0[0] | (pCarry[0] & inCin)) : g0[i],
    );
    var pCur = List<Logic>.generate(
      16,
      (i) => i == 0 ? Const(0) : pCarry[i],
    );

    // Stages 1..4: Kogge-Stone prefix doubling (d = 1, 2, 4, 8).
    // Dead p-terms for bits i < 2*d (and all of stage 4) are omitted.
    for (var stage = 0; stage < 4; stage++) {
      final d = 1 << stage;
      final nextD = d << 1;
      final gNext = List<Logic>.filled(16, Const(0));
      final pNext = List<Logic>.filled(16, Const(0));

      for (var i = 0; i < 16; i++) {
        if (i < d) {
          gNext[i] = gCur[i];
          pNext[i] = pCur[i];
        } else {
          gNext[i] = gCur[i] | (pCur[i] & gCur[i - d]);
          if (stage < 3 && i >= nextD) {
            pNext[i] = pCur[i] & pCur[i - d];
          }
        }
      }

      gCur = gNext;
      pCur = pNext;
    }

    // Final sum & inverted sum in parallel (1 XOR/XNOR level after G_4).
    final sumBits = <Logic>[];
    final sumInvBits = <Logic>[];
    for (var i = 15; i >= 0; i--) {
      final cInBit = i == 0 ? inCin : gCur[i - 1];
      final sBit = pSum[i] ^ cInBit;
      sumBits.add(sBit);
      sumInvBits.add(~sBit);
    }

    outSum <= sumBits.swizzle();
    outSumInv <= sumInvBits.swizzle();
    outCout <= gCur[15];
  }
}

/// 16-bit Kogge-Stone parallel-prefix incrementer computing (a + 1) & 0xFFFF
/// in 4 AND-prefix levels + 1 XOR level (used for PC+1 on ASIC targets).
class PrefixIncrementer16 extends Module {
  Logic get sum => output('sum');
  Logic get cout => output('cout');

  PrefixIncrementer16(
    Logic a, {
    super.name = 'prefix_incrementer16',
  }) {
    final inA = addInput('a', a, width: 16);
    final outSum = addOutput('sum', width: 16);
    final outCout = addOutput('cout');

    var cCur = List<Logic>.generate(16, (i) => inA[i]);
    for (var stage = 0; stage < 4; stage++) {
      final d = 1 << stage;
      final cNext = List<Logic>.filled(16, Const(0));
      for (var i = 0; i < 16; i++) {
        cNext[i] = i < d ? cCur[i] : (cCur[i] & cCur[i - d]);
      }
      cCur = cNext;
    }

    final sumBits = <Logic>[];
    for (var i = 15; i >= 0; i--) {
      sumBits.add(i == 0 ? ~inA[0] : (inA[i] ^ cCur[i - 1]));
    }

    outSum <= sumBits.swizzle();
    outCout <= cCur[15];
  }
}
