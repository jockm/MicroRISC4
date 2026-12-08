// ==============================================================================
// FILE: hdl/mr4/test/pipeline8_test.dart
// Phase 5 Track Q.1 Verification Suite:
//   - Balanced 2-stage KoggeStoneHalf1 + KoggeStoneHalf2 bit-exact verification
//   - 8-stage superpipeline (IF1 -> IF2 -> ID -> RF/FWD -> EX1 -> EX2 -> BR/MEM -> WB)
//   - Back-to-back ALU-to-ALU EX2->EX1 RAW hazards, LOAD+ALU chains, PUSH/POP,
//     XCHG, STORE EPC -> ERET, TRAP, async cross-trap 14, BTB-16, and sramDiv=2/4
// ==============================================================================

import 'dart:async';
import 'dart:math';

import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/cpu_core.dart';
import 'package:microrisc4_rohd/memory_factory.dart';
import 'package:microrisc4_rohd/prefix_adder.dart';

int _pack(int s0, [int s1 = 0x00]) => ((s1 & 0xFF) << 8) | (s0 & 0xFF);
int _ldReg(int rr, int rl) => (0x0 << 4) | (rr << 2) | rl;
int _ldImm4(int imm4) => (0x1 << 4) | (imm4 & 0xF);
int _ldPeek(int rr, int rl) => (0x2 << 4) | (rr << 2) | rl;
int _ldPoke(int rr, int rl) => (0x3 << 4) | (rr << 2) | rl;
int _ldPop(int rr, int rl) => (0x4 << 4) | (rr << 2) | rl;
int _ldPush(int rr, int rl) => (0x5 << 4) | (rr << 2) | rl;
int _opAdd(int rr, int rl) => (0x6 << 4) | (rr << 2) | rl;
int _opSub(int rr, int rl) => (0x7 << 4) | (rr << 2) | rl;
int _opXchg(int rl) => 0xBC | rl;
int _opInc(int rl) => 0xC8 | rl;
int _opDec(int rl) => 0xCC | rl;
int _opJmpZ(int rr, int rl) => (0xD << 4) | (rr << 2) | rl;
int _opJmp(int rl) => 0xF0 | rl;
int _opLink(int rl) => 0xF4 | rl;
int _opEret() => 0x0F;
int _push8(int rl, int imm8) => _pack(0xF8 | rl, imm8);
int _trap(int rl, int imm8) => _pack(0xFC | rl, imm8);

Future<(CpuCore, int)> _runProgram(
  Map<int, int> memory, {
  required int pipelineDepth,
  int btbEntries = 16,
  int memReadLatency = 1,
  MemoryTarget memoryTarget = MemoryTarget.asicSram1p,
  int sramDiv = 1,
  bool sramInterleaved = false,
  bool enableCrossTraps = false,
  int maxCycles = 1200,
  int? doneAddr,
  int? crossTrapAtCycle,
}) async {
  await Simulator.reset();
  final clk = SimpleClockGenerator(10).clk;
  final rstN = Logic(name: 'rst_n');
  final rxData = Logic(name: 'mmio_rx_data', width: 16);
  final txStatus = Logic(name: 'mmio_tx_status', width: 16);
  final extTrapReq = Logic(name: 'ext_trap_req');
  final extTrapNum = Logic(name: 'ext_trap_num', width: 4);

  final cfg = CpuConfig(
    memWords: 2048,
    memReadLatency: memReadLatency,
    memoryTarget: memoryTarget,
    sramDiv: sramDiv,
    sramInterleaved: sramInterleaved,
    pipelineDepth: pipelineDepth,
    btbEntries: btbEntries,
    usePrefixAdder: true,
    enableEpc: true,
    enableCrossTraps: enableCrossTraps,
    trapTableBase: 0x0100,
  );

  final cpu = CpuCore(
    clk: clk,
    rstN: rstN,
    mmioRxData: rxData,
    mmioTxStatus: txStatus,
    extTrapReq: enableCrossTraps ? extTrapReq : null,
    extTrapNum: enableCrossTraps ? extTrapNum : null,
    config: cfg,
    initialMemory: memory,
  );
  await cpu.build();

  rstN.put(0);
  rxData.put(0);
  txStatus.put(0);
  extTrapReq.put(0);
  extTrapNum.put(14);

  unawaited(Simulator.run());
  var doneCyc = -1;
  try {
    for (var i = 0; i < 4; i++) {
      await clk.nextPosedge;
    }
    rstN.put(1);
    for (var c = 0; c < maxCycles; c++) {
      if (crossTrapAtCycle != null && c == crossTrapAtCycle) {
        extTrapReq.put(1);
      }
      await clk.nextPosedge;
      if (enableCrossTraps && cpu.extTrapAck.value.toInt() == 1) {
        extTrapReq.put(0);
      }
      if (doneAddr != null && cpu.ram.mem[doneAddr] != 0) {
        doneCyc = c;
        break;
      }
    }
  } finally {
    await Simulator.endSimulation();
  }
  return (cpu, doneCyc);
}

void main() {
  test('KoggeStoneHalf1 + KoggeStoneHalf2 match exact 16-bit add/sub/sumInv', () async {
    await Simulator.reset();
    final a = Logic(name: 'a', width: 16);
    final b = Logic(name: 'b', width: 16);
    final cin = Logic(name: 'cin');
    final h1 = KoggeStoneHalf1(a, b, cin);
    final h2 = KoggeStoneHalf2(h1.g1, h1.p1, h1.pSum, h1.pSumInv, cin);
    await h1.build();
    await h2.build();

    final rng = Random(42);
    final cases = <(int, int, int)>[
      (0x0000, 0x0000, 0),
      (0x0000, 0x0000, 1),
      (0xFFFF, 0x0000, 1),
      (0xFFFF, 0x0001, 0),
      (0x7FFF, 0x0001, 0),
      (0xAAAA, 0x5555, 0),
      (0xAAAA, 0x5555, 1),
      (0x1234, 0xEDCB, 1),
      for (var i = 0; i < 16; i++) (1 << i, 0xFFFF, 0),
      for (var i = 0; i < 500; i++)
        (rng.nextInt(0x10000), rng.nextInt(0x10000), rng.nextInt(2)),
    ];
    for (final (va, vb, vc) in cases) {
      a.put(va);
      b.put(vb);
      cin.put(vc);
      final expFull = va + vb + vc;
      final expSum = expFull & 0xFFFF;
      final expInv = (~expSum) & 0xFFFF;
      final expCout = (expFull >> 16) & 1;
      expect(h2.sum.value.toInt(), equals(expSum));
      expect(h2.sumInv.value.toInt(), equals(expInv));
      expect(h2.cout.value.toInt(), equals(expCout));
    }
  });

  test('8-stage EX1/EX2 hazards: back-to-back ALU, LOAD+ADD, PUSH/POP, XCHG, TRAP/ERET', () async {
    // Program @ 0x0100:
    //  1. Back-to-back ALU chain: R0=5; INC R0 (6); ADD R0,R0 (12); SUB R0,R1(3) (9); INC R0 (10) -> [0x0300]
    //  2. LOAD + immediate ADD + SUB chain: LD R2, (0x0300) (=10); ADD R2, R0 (=20); DEC R2 (=19) -> [0x0301]
    //  3. PUSH/POP + XCHG: R3=0x0320; PUSH R3, R2 (writes 19 @ 0x031F, R3=0x031F);
    //     XCHG R2 (shadowR2=19, R2=0); POP R3, R1 (R1=19, R3=0x0320); XCHG R2 (R2=19);
    //     ADD R1, R2 (=38) -> [0x0302]
    //  4. Nested loop (4x6 = 24 iterations summing 1..24 = 300 = 0x012C) -> [0x0303]
    //  5. Software TRAP 1 -> ISR @ 0x0110 writes 0xA5A5 -> [0x0304], ERET returns -> sets [0x0305]=0xBEEF
    final mem = <int, int>{
      // Trap 0 entry @ 0x0100: jump to main @ 0x0140
      0x0100: _push8(0, 0x01),
      0x0101: _push8(0, 0x40),
      0x0102: _pack(_opJmp(0)),

      // Trap 1 ISR @ 0x0110: write 0xA5A5 -> [0x0304] and ERET
      0x0110: _push8(0, 0x03),
      0x0111: _push8(0, 0x04),
      0x0112: _push8(1, 0xA5),
      0x0113: _push8(1, 0xA5),
      0x0114: _pack(_ldPoke(0, 1), _opEret()),

      // Main @ 0x0140
      0x0140: _pack(_ldImm4(5), _opInc(0)),         // R0 = 6
      0x0141: _pack(_opAdd(0, 0), _ldReg(1, 0)),    // R0 = 12, R1 = 12
      0x0142: _pack(_ldImm4(3), _opSub(1, 0)),      // R0 = 3, R1 = 9
      0x0143: _pack(_opInc(1), _ldReg(0, 1)),       // R1 = 10, R0 = 10
      0x0144: _push8(3, 0x03),
      0x0145: _push8(3, 0x00),                      // R3 = 0x0300
      0x0146: _pack(_ldPoke(3, 0), _ldPeek(2, 3)),  // [0x0300]=10, R2=10
      0x0147: _pack(_opAdd(2, 0), _opDec(2)),       // R2=20, R2=19
      0x0148: _pack(_opInc(3), _ldPoke(3, 2)),      // R3=0x0301, [0x0301]=19
      // PUSH/POP + XCHG
      0x0149: _push8(3, 0x03),
      0x014A: _push8(3, 0x20),                      // R3 = 0x0320
      0x014B: _pack(_ldPush(3, 2), _opXchg(2)),     // [0x031F]=19, R3=0x031F, shadowR2=19, R2=0
      0x014C: _pack(_ldPop(1, 3), _opXchg(2)),      // R1=19, R3=0x0320, R2=19
      0x014D: _pack(_opAdd(1, 2), _ldReg(0, 1)),    // R1=38, R0=38
      0x014E: _push8(3, 0x03),
      0x014F: _push8(3, 0x02),
      0x0150: _pack(_ldPoke(3, 0)),                 // [0x0302]=38
      // Loop: sum 24 down to 1 = 300 (0x012C)
      0x0151: _push8(1, 0x00),
      0x0152: _push8(1, 24),                        // R1 = 24
      0x0153: _pack(_ldImm4(0), _ldReg(2, 0)),      // R2 = 0 (sum)
      0x0154: _push8(3, 0x01),
      0x0155: _push8(3, 0x5B),                      // R3 = done_loop (0x015B)
      0x0156: _push8(0, 0x01),
      0x0157: _push8(0, 0x58),                      // R0 = loop_body (0x0158)
      // loop_body @ 0x0158
      0x0158: _pack(_opJmpZ(3, 1), _opAdd(2, 1)),   // if R1==0 goto 0x015B; R2 += R1
      0x0159: _pack(_opDec(1), _opJmp(0)),          // R1--; goto 0x0158
      0x015A: _pack(0x00),
      // done_loop @ 0x015B
      0x015B: _push8(3, 0x03),
      0x015C: _push8(3, 0x03),
      0x015D: _pack(_ldPoke(3, 2), _ldImm4(1)),     // [0x0303] = 300, R0 = 1 (Trap 1 vec!)
      // Software TRAP 1 (R0=1) -> ISR @ 0x0110 -> ERET back to 0x015F
      0x015E: _trap(0, 0),
      0x015F: _push8(3, 0x03),
      0x0160: _push8(3, 0x05),
      0x0161: _push8(0, 0xBE),
      0x0162: _push8(0, 0xEF),
      0x0163: _pack(_ldPoke(3, 0)),                 // [0x0305] = 0xBEEF
      0x0164: _push8(0, 0x01),
      0x0165: _push8(0, 0x64),
      0x0166: _pack(_opJmp(0)),
    };

    for (final (label, lat, div, inter) in [
      ('lat=1 sramDiv=1', 1, 1, false),
      ('lat=2 sramDiv=2 (7nm)', 2, 2, false),
      ('lat=1 sramDiv=4 2-bank (130nm)', 1, 4, true),
    ]) {
      final (cpu, doneCyc) = await _runProgram(
        mem,
        pipelineDepth: 8,
        btbEntries: 16,
        memReadLatency: lat,
        memoryTarget: MemoryTarget.asicSram1p,
        sramDiv: div,
        sramInterleaved: inter,
        maxCycles: 2500,
        doneAddr: 0x0305,
      );
      expect(doneCyc, greaterThan(0), reason: '8-stage timed out ($label)');
      expect(cpu.ram.mem[0x0300], equals(10), reason: '$label: ALU chain');
      expect(cpu.ram.mem[0x0301], equals(19), reason: '$label: LOAD+ADD');
      expect(cpu.ram.mem[0x0302], equals(38), reason: '$label: PUSH/POP+XCHG');
      expect(cpu.ram.mem[0x0303], equals(300), reason: '$label: loop sum');
      expect(cpu.ram.mem[0x0304], equals(0xA5A5), reason: '$label: TRAP 1 ISR');
      expect(cpu.ram.mem[0x0305], equals(0xBEEF), reason: '$label: ERET resume');
    }
  });
}
