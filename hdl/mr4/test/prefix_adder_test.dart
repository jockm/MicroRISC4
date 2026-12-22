// ==============================================================================
// FILE: hdl/mr4/test/prefix_adder_test.dart
// Phase 4 Track I.1 Verification:
//   1. KoggeStoneAdder16 exact sum, sumInv (~sum), and cout across edge + random
//      vectors (including full 16-bit carry-propagation chains & subtraction).
//   2. PrefixIncrementer16 exact (a + 1) and cout across edge + random vectors.
//   3. CpuCore end-to-end ALU + back-to-back EX forwarding + load-use stall
//      capture verification in BOTH 4-stage and 5-stage+BTB16 modes with
//      usePrefixAdder=true.
// ==============================================================================

import 'dart:async';
import 'dart:math';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import '../lib/constants.dart';
import '../lib/cpu_config.dart';
import '../lib/cpu_core.dart';
import '../lib/memory_factory.dart';
import '../lib/prefix_adder.dart';

int _packWord(int slot0, int slot1) => ((slot1 & 0xFF) << 8) | (slot0 & 0xFF);
int _ldImm4(int imm) => (MicroRISC4Constants.opLdImm4 << 4) | (imm & 0xF);
int _ldReg(int rr, int rl) =>
    (MicroRISC4Constants.opLdReg << 4) | ((rr & 3) << 2) | (rl & 3);
int _ldPeek(int rr, int rl) =>
    (MicroRISC4Constants.opLdPeek << 4) | ((rr & 3) << 2) | (rl & 3);
int _ldPoke(int rr, int rl) =>
    (MicroRISC4Constants.opLdPoke << 4) | ((rr & 3) << 2) | (rl & 3);
int _add(int rr, int rl) =>
    (MicroRISC4Constants.opAdd << 4) | ((rr & 3) << 2) | (rl & 3);
int _sub(int rr, int rl) =>
    (MicroRISC4Constants.opSub << 4) | ((rr & 3) << 2) | (rl & 3);
int _inc(int rl) =>
    (MicroRISC4Constants.opRotIncDec << 4) |
    (MicroRISC4Constants.subInc << 2) |
    (rl & 3);
int _dec(int rl) =>
    (MicroRISC4Constants.opRotIncDec << 4) |
    (MicroRISC4Constants.subDec << 2) |
    (rl & 3);
int _jmp(int rl) =>
    (MicroRISC4Constants.opJmpSpecial << 4) |
    (MicroRISC4Constants.subJmp << 2) |
    (rl & 3);
int _push8(int rl, int imm8) => _packWord(
    (MicroRISC4Constants.opJmpSpecial << 4) |
        (MicroRISC4Constants.subPush8 << 2) |
        (rl & 3),
    imm8);

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  test('KoggeStoneAdder16 matches exact 16-bit add/sub/carry + sumInv',
      () async {
    final a = Logic(width: 16);
    final b = Logic(width: 16);
    final cin = Logic();
    final dut = KoggeStoneAdder16(a, b, cin);
    await dut.build();

    void checkVec(int av, int bv, int cv) {
      a.put(av & 0xFFFF);
      b.put(bv & 0xFFFF);
      cin.put(cv & 1);
      final full = (av & 0xFFFF) + (bv & 0xFFFF) + (cv & 1);
      final expSum = full & 0xFFFF;
      final expInv = (~expSum) & 0xFFFF;
      final expCout = (full >> 16) & 1;
      expect(dut.sum.value.toInt(), equals(expSum),
          reason: 'sum mismatch for a=0x${av.toRadixString(16)} '
              'b=0x${bv.toRadixString(16)} cin=$cv');
      expect(dut.sumInv.value.toInt(), equals(expInv),
          reason: 'sumInv mismatch for a=0x${av.toRadixString(16)} '
              'b=0x${bv.toRadixString(16)} cin=$cv');
      expect(dut.cout.value.toInt(), equals(expCout),
          reason: 'cout mismatch for a=0x${av.toRadixString(16)} '
              'b=0x${bv.toRadixString(16)} cin=$cv');
    }

    // Corner cases & full 16-bit carry-propagate chains
    final corners = [
      (0x0000, 0x0000, 0),
      (0x0000, 0x0000, 1),
      (0xFFFF, 0x0000, 1),
      (0x0000, 0xFFFF, 1),
      (0xFFFF, 0x0001, 0),
      (0xFFFF, 0xFFFF, 0),
      (0xFFFF, 0xFFFF, 1),
      (0x7FFF, 0x0001, 0),
      (0x8000, 0x8000, 0),
      (0x5555, 0xAAAA, 0),
      (0x5555, 0xAAAA, 1),
      (0x1234, (~0x1234) & 0xFFFF, 1), // exact subtraction to 0
      (0x0000, (~0x0001) & 0xFFFF, 1), // 0 - 1 = 0xFFFF
    ];
    for (final (av, bv, cv) in corners) {
      checkVec(av, bv, cv);
    }

    // Walking-1 single-bit carry propagation across all 16 positions
    for (var bit = 0; bit < 16; bit++) {
      final w = 1 << bit;
      checkVec(0xFFFF, w, 0);
      checkVec(w, (~w) & 0xFFFF, 1);
      checkVec(w, w, 0);
      checkVec(w, w, 1);
    }

    // 500 deterministic pseudo-random vectors
    final rng = Random(0x4D523401);
    for (var i = 0; i < 500; i++) {
      checkVec(rng.nextInt(0x10000), rng.nextInt(0x10000), rng.nextInt(2));
    }
  });

  test('PrefixIncrementer16 matches exact (a + 1) and carry-out', () async {
    final a = Logic(width: 16);
    final dut = PrefixIncrementer16(a);
    await dut.build();

    void checkInc(int av) {
      a.put(av & 0xFFFF);
      final full = (av & 0xFFFF) + 1;
      expect(dut.sum.value.toInt(), equals(full & 0xFFFF));
      expect(dut.cout.value.toInt(), equals((full >> 16) & 1));
    }

    for (final v in [
      0x0000,
      0x0001,
      0x000F,
      0x00FF,
      0x0FFF,
      0x7FFF,
      0x8000,
      0xFFFE,
      0xFFFF
    ]) {
      checkInc(v);
    }
    final rng = Random(0x4D523402);
    for (var i = 0; i < 256; i++) {
      checkInc(rng.nextInt(0x10000));
    }
  });

  for (final enable5Stage in [false, true]) {
    test(
        'CpuCore (${enable5Stage ? "5-stage+BTB16" : "4-stage"}) with '
        'usePrefixAdder=true executes back-to-back ALU/SUB/forwarding/load-use',
        () async {
      // Program at 0x0100: exercises back-to-back forwarded ADD, SUB (Pos/Neg/None),
      // INC, DEC, load-use stall forwarding capture, and stores checksums to [0x0040..0x0043].
      //
      //   R0 = 0x00FF; R1 = 0x0001
      //   R0 = R0 + R1      -> 0x0100 (back-to-back ADD carry across byte boundary)
      //   R2 = R0           -> 0x0100
      //   R2 = R2 - R1      -> 0x00FF (back-to-back SUB with forwarded Pos/Neg!)
      //   R3 = 0x0001
      //   R3 = R3 - R2      -> 0xFF02 (SUB where RHS is just-produced R2 -> tests exFwdAddBNegQ!)
      //   R3++              -> 0xFF03
      //   R3--              -> 0xFF02
      //   Store R3 to [0x0040], load back into R1 (load-use stall), R1 = R1 + R2 -> 0x0001
      //   Store R1 to [0x0041], R1 = R1 - R2 -> 0xFF02, store R1 to [0x0042], halt loop.
      final bootWords = <int>[
        _push8(0, 0x00), // 0x0100: R0 = 0x00FF
        _push8(0, 0xFF), // 0x0101
        _packWord(_ldReg(1, 0), _ldImm4(1)), // 0x0102: R1=0x00FF, R0=1
        _packWord(_add(1, 0), _ldReg(2, 1)), // 0x0103: R1=0x0100, R2=0x0100
        _packWord(_sub(2, 0), _ldReg(3, 0)), // 0x0104: R2=0x00FF, R3=1
        _packWord(_sub(3, 2), _inc(3)), // 0x0105: R3=1-0x00FF=0xFF02 (exFwdAddBNegQ!), R3++=0xFF03
        _packWord(_dec(3), 0x00), // 0x0106: R3--=0xFF02, NOP
        _push8(0, 0x00), // 0x0107: R0 = 0x0040
        _push8(0, 0x40), // 0x0108
        _packWord(_ldPoke(0, 3), _ldPeek(1, 0)), // 0x0109: [0x0040]=0xFF02, R1=[0x0040]
        _packWord(_add(1, 2), _inc(0)), // 0x010A: R1=0xFF02+0x00FF=0x0001 (load-use!), R0=0x0041
        _packWord(_ldPoke(0, 1), _sub(1, 2)), // 0x010B: [0x0041]=0x0001, R1=0x0001-0x00FF=0xFF02
        _packWord(_inc(0), _ldPoke(0, 1)), // 0x010C: R0=0x0042, [0x0042]=0xFF02
        _push8(0, 0x01), // 0x010D: halt loop at 0x010D
        _push8(0, 0x0D), // 0x010E
        _packWord(_jmp(0), 0x00), // 0x010F
      ];

      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final mem = <int, int>{
        for (var i = 0; i < bootWords.length; i++) 0x0100 + i: bootWords[i],
      };
      final config = CpuConfig(
        memWords: 2048,
        memReadLatency: 2,
        memoryTarget: MemoryTarget.fpgaEcp5,
        enable5Stage: enable5Stage,
        btbEntries: enable5Stage ? 16 : 0,
        usePrefixAdder: true,
        enableUart: false,
      );
      final cpu = CpuCore(
        clk: clk,
        rstN: rstN,
        config: config,
        initialMemory: mem,
      );
      await cpu.build();

      rstN.put(0);
      unawaited(Simulator.run());
      try {
        for (var i = 0; i < 4; i++) {
          await clk.nextPosedge;
        }
        rstN.put(1);
        for (var i = 0; i < 120; i++) {
          await clk.nextPosedge;
        }
        // Verify exact stored 16-bit results in RAM after dependent ADD/SUB/INC/DEC/load-use
        expect(cpu.ram.mem[0x0040], equals(0xFF02));
        expect(cpu.ram.mem[0x0041], equals(0x0001));
        expect(cpu.ram.mem[0x0042], equals(0xFF02));
        expect(cpu.debugPc.value.toInt(),
            anyOf(equals(0x010D), equals(0x010E), equals(0x010F)));
      } finally {
        await Simulator.endSimulation();
      }
    });
  }

  test('ASIC CpuCore defaults to KoggeStoneAdder16 & PrefixIncrementer16 in SV',
      () async {
    final clk = Logic(name: 'clk');
    final rstN = Logic(name: 'rst_n');
    final cpu = CpuCore(
      clk: clk,
      rstN: rstN,
      config: const CpuConfig(
        memWords: 256,
        memReadLatency: 1,
        memoryTarget: MemoryTarget.asicFlop,
        enable5Stage: true,
        btbEntries: 16,
        enableUart: false,
      ),
    );
    await cpu.build();
    final sv = cpu.dumpSystemVerilog();
    expect(sv, contains('module KoggeStoneAdder16'));
    expect(sv, contains('module PrefixIncrementer16'));
    expect(sv, contains('ex_fwd_add_b_none_q'));
  });
}
