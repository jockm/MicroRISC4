// ==============================================================================
// FILE: hdl/mr4/test/pipeline5_btb_test.dart
// Track G.2 Verification & CPI Benchmark Suite:
//   - 5-stage pipeline split (IF -> ID/RF -> EX -> BR/MEM -> WB)
//   - Compact 16/32-entry IF-BTB with 2-bit saturating branch predictor
//   - Slot-0 vs Slot-1 branch prediction & slot-0 NT recovery to (PC, slot 1)
//   - Nested loops, indirect target mismatch (LINK/RET from 2 callsites),
//     hazards (M->EX, M->ID, WB->ID, XCHG, load-use, PUSH/POP, STORE EPC->ERET,
//     TRAP, slot-1 fault, 1P SRAM Port A stall), and hardware CPI benchmarks!
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/cpu_core.dart';
import 'package:microrisc4_rohd/memory_factory.dart';

int pack(int s0, [int s1 = 0x00]) => ((s1 & 0xFF) << 8) | (s0 & 0xFF);
int ldReg(int rr, int rl) => (0x0 << 4) | (rr << 2) | rl;
int ldImm4(int imm4) => (0x1 << 4) | (imm4 & 0xF);
int ldPeek(int rr, int rl) => (0x2 << 4) | (rr << 2) | rl;
int ldPoke(int rr, int rl) => (0x3 << 4) | (rr << 2) | rl;
int ldPop(int rr, int rl) => (0x4 << 4) | (rr << 2) | rl;
int ldPush(int rr, int rl) => (0x5 << 4) | (rr << 2) | rl;
int opAdd(int rr, int rl) => (0x6 << 4) | (rr << 2) | rl;
int opSub(int rr, int rl) => (0x7 << 4) | (rr << 2) | rl;
int opOr(int rr, int rl) => (0x8 << 4) | (rr << 2) | rl;
int opXor(int rr, int rl) => (0x9 << 4) | (rr << 2) | rl;
int opAnd(int rr, int rl) => (0xA << 4) | (rr << 2) | rl;
int opXchg(int rl) => 0xBC | rl;
int opInc(int rl) => 0xC8 | rl;
int opDec(int rl) => 0xCC | rl;
int opJmpZ(int rr, int rl) => (0xD << 4) | (rr << 2) | rl;
int opJmpM(int rr, int rl) => (0xE << 4) | (rr << 2) | rl;
int opJmp(int rl) => 0xF0 | rl;
int opLink(int rl) => 0xF4 | rl;
int opEret() => 0x0F;
int push8Word(int rl, int imm8) => pack(0xF8 | rl, imm8);
int trapWord(int rl, int imm8) => pack(0xFC | rl, imm8);

class _RunResult {
  final CpuCore cpu;
  final int cyclesToDone;
  final List<int> txBytes;
  _RunResult(this.cpu, this.cyclesToDone, this.txBytes);
}

Future<_RunResult> _runCfg(
  Map<int, int> memory, {
  required bool enable5Stage,
  required int btbEntries,
  int memReadLatency = 2,
  MemoryTarget memoryTarget = MemoryTarget.fpgaEcp5,
  bool sramInterleaved = false,
  bool enableEpc = true,
  bool enableCrossTraps = false,
  int maxCycles = 500,
  int? doneAddr,
  int? crossTrapAtCycle,
  int crossTrapVec = 14,
}) async {
  await Simulator.reset();
  final clk = SimpleClockGenerator(10).clk;
  final rstN = Logic(name: 'rst_n');
  final rxData = Logic(name: 'mmio_rx_data', width: 16);
  final txStatus = Logic(name: 'mmio_tx_status', width: 16);
  final extTrapReq = Logic(name: 'ext_trap_req');
  final extTrapNum = Logic(name: 'ext_trap_num', width: 4);

  final cpu = CpuCore(
    clk: clk,
    rstN: rstN,
    mmioRxData: rxData,
    mmioTxStatus: txStatus,
    extTrapReq: enableCrossTraps ? extTrapReq : null,
    extTrapNum: enableCrossTraps ? extTrapNum : null,
    config: CpuConfig(
      coreId: 0,
      enableCpuid: false,
      enableUart: true,
      enableCrossTraps: enableCrossTraps,
      enableEpc: enableEpc,
      enableMathAccel: false,
      enable5Stage: enable5Stage,
      btbEntries: btbEntries,
      memReadLatency: memReadLatency,
      memoryTarget: memoryTarget,
      sramInterleaved: sramInterleaved,
      trapTableBase: 0x0100,
      memWords: 2048,
    ),
    initialMemory: memory,
  );

  await cpu.build();

  rstN.put(0);
  rxData.put(0);
  txStatus.put(0);
  extTrapReq.put(0);
  extTrapNum.put(crossTrapVec);

  final txBytes = <int>[];
  var cycle = 0;
  var doneCycle = -1;
  var trapInjected = false;

  clk.posedge.listen((_) {
    if (rstN.value.isValid && rstN.value.toBool()) {
      cycle++;
      if (cpu.txStrobe.value.isValid && cpu.txStrobe.value.toBool()) {
        txBytes.add(cpu.txData.value.toInt() & 0xFF);
      }
      if (enableCrossTraps && crossTrapAtCycle != null) {
        if (trapInjected &&
            cpu.extTrapAck.value.isValid &&
            cpu.extTrapAck.value.toBool()) {
          Simulator.registerAction(Simulator.time + 2, () => extTrapReq.put(0));
        } else if (!trapInjected && cycle == crossTrapAtCycle) {
          Simulator.registerAction(Simulator.time + 2, () => extTrapReq.put(1));
          trapInjected = true;
        }
      }
      if (doneAddr != null &&
          doneCycle < 0 &&
          cpu.ram.mem[doneAddr] != 0) {
        doneCycle = cycle;
      }
    }
  });

  Simulator.registerAction(22, () => rstN.put(1));
  Simulator.setMaxSimTime(25 + maxCycles * 10);
  await Simulator.run();
  return _RunResult(cpu, doneCycle, txBytes);
}

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  // ---------------------------------------------------------------------------
  // 1. Exhaustive Pipeline Hazard & ISA Correctness across 4-stage / 5-stage + BTB
  // ---------------------------------------------------------------------------
  test('5-stage + BTB16/32: RAW/WAW/XCHG/load-use/PUSH/POP/EPC->ERET/TRAP/fault', () async {
    // Tests:
    //  - Distance 1, 2, 3, 4 ALU RAW forwarding (M->EX, M->ID, WB->ID, RF)
    //  - Back-to-back SUB forwarding (exercises mDataInvQ / exFwdAddBNegQ!)
    //  - XCHG shadow register forwarding across distance 1 & 2
    //  - Back-to-back PUSH; PUSH and immediate POP + load-use stall
    //  - STORE EPC (0x001E) followed immediately by ERET (0x0F)
    //  - Software TRAP 2 + Slot-1 alignment fault (TRAP 15 @ 0x01F0)
    final mem = <int, int>{
      // 0x0100: ALU forwarding chain (ADD & SUB back-to-back!)
      0x0100: pack(ldImm4(10), ldReg(1, 0)),       // R0=10, R1=10
      0x0101: pack(opAdd(1, 0), ldImm4(3)),        // R1=20 (M->EX), R0=3
      0x0102: pack(opSub(1, 0), opSub(1, 0)),      // R1=17, R1=14 (back-to-back SUB!)
      0x0103: pack(opInc(1), opDec(0)),            // R1=15, R0=2
      0x0104: pack(opSub(1, 0), opXchg(1)),        // R1=13, shadow_r1=13, R1=0
      0x0105: pack(ldImm4(7), opAdd(1, 0)),        // R0=7, R1=7
      0x0106: pack(opXchg(1), ldReg(2, 1)),        // R1=13 (shadow=7), R2=13 (M->EX)
      0x0107: pack(opXchg(1), opAdd(2, 1)),        // R1=7, R2=20 (0x0014)

      // Store ALU/XCHG result (expected 20) at mem[0x0500]
      0x0108: push8Word(3, 0x05),
      0x0109: push8Word(3, 0x00),
      0x010A: pack(ldPoke(3, 2), 0x00),            // mem[0x0500] = 20

      // Back-to-back PUSH; PUSH and POP + immediate load-use ADD
      0x010B: push8Word(3, 0x06),
      0x010C: push8Word(3, 0x00),                  // SP (R3) = 0x0600
      0x010D: pack(ldImm4(11), ldReg(1, 0)),       // R1 = 11
      0x010E: pack(ldImm4(5), ldReg(2, 0)),        // R2 = 5
      0x010F: pack(ldPush(3, 1), ldPush(3, 2)),    // mem[0x05FF]=11, mem[0x05FE]=5, R3=0x05FE
      0x0110: pack(ldPop(0, 3), opAdd(0, 1)),      // pop R0=5, immediately R0 += R1(11) -> 16!
      0x0111: pack(ldPop(2, 3), opAdd(0, 2)),      // pop R2=11, immediately R0 += R2(11) -> 27!
      0x0112: push8Word(1, 0x05),
      0x0113: push8Word(1, 0x01),
      0x0114: pack(ldPoke(1, 0), opInc(1)),        // mem[0x0501] = 27
      0x0115: pack(ldPoke(1, 3), 0x00),            // mem[0x0502] = 0x0600 (SP restored)

      // STORE EPC (0x001E) immediately followed by ERET -> jumps to 0x0140!
      0x0116: push8Word(1, 0x00),
      0x0117: push8Word(1, 0x1E),                  // R1 = 0x001E (EPC)
      0x0118: push8Word(2, 0x01),
      0x0119: push8Word(2, 0x40),                  // R2 = 0x0140
      0x011A: pack(ldPoke(1, 2), opEret()),        // POKE EPC, 0x0140; immediately ERET!
      0x011B: pack(ldImm4(0xF), ldPoke(1, 0)),     // MUST NOT EXECUTE!

      // TRAP 2 handler at 0x0120: store 0xCAFE to mem[0x0503], ERET!
      0x0120: push8Word(1, 0x05),
      0x0121: push8Word(1, 0x03),
      0x0122: push8Word(2, 0xCA),
      0x0123: push8Word(2, 0xFE),
      0x0124: pack(ldPoke(1, 2), opEret()),

      // 0x0140 (ERET target): invoke TRAP 2, then trigger Slot-1 illegal LINK fault!
      0x0140: pack(ldImm4(2), 0x00),
      0x0141: trapWord(0, 0x00),                   // TRAP 2 -> 0x0120, returns to 0x0142
      0x0142: pack(0x00, opLink(1)),               // Slot-1 illegal -> TRAP 15 (0x01F0)

      // TRAP 15 handler at 0x01F0: store 0x5A5A to mem[0x0504], halt!
      0x01F0: push8Word(1, 0x05),
      0x01F1: push8Word(1, 0x04),
      0x01F2: push8Word(2, 0x5A),
      0x01F3: push8Word(2, 0x5A),
      0x01F4: pack(ldPoke(1, 2), 0x00),
      0x01F5: push8Word(3, 0x01),
      0x01F6: push8Word(3, 0xF7),
      0x01F7: pack(opJmp(3), 0x00),
    };

    for (final cfg in [
      (enable5: false, btb: 0, lat: 2, target: MemoryTarget.fpgaEcp5),
      (enable5: true, btb: 0, lat: 2, target: MemoryTarget.fpgaEcp5),
      (enable5: true, btb: 16, lat: 2, target: MemoryTarget.fpgaEcp5),
      (enable5: true, btb: 32, lat: 1, target: MemoryTarget.asicSram),
      (enable5: true, btb: 16, lat: 2, target: MemoryTarget.asicSram1p),
    ]) {
      final res = await _runCfg(
        mem,
        enable5Stage: cfg.enable5,
        btbEntries: cfg.btb,
        memReadLatency: cfg.lat,
        memoryTarget: cfg.target,
        maxCycles: 260,
        doneAddr: 0x0504,
      );
      expect(res.cpu.ram.mem[0x0500], equals(20), reason: 'ALU/XCHG $cfg');
      expect(res.cpu.ram.mem[0x0501], equals(27), reason: 'PUSH/POP/load-use $cfg');
      expect(res.cpu.ram.mem[0x0502], equals(0x0600), reason: 'SP restored $cfg');
      expect(res.cpu.ram.mem[0x0503], equals(0xCAFE), reason: 'TRAP 2 + ERET $cfg');
      expect(res.cpu.ram.mem[0x0504], equals(0x5A5A), reason: 'Slot-1 fault $cfg');
    }
  });

  // ---------------------------------------------------------------------------
  // 2. Slot-0 Branch Prediction & Slot-0 Not-Taken Recovery to (PC, Slot 1)!
  // ---------------------------------------------------------------------------
  test('BTB Slot-0 predicted-taken -> NOT-TAKEN recovery executes Slot 1 cleanly', () async {
    // Critical 2-slot packed ISA corner case:
    //   0x0106: [Slot 0: JMP.M R2, R1] [Slot 1: INC R3]
    // R1 starts at 0xFFFC (-4) and counts up: -4, -3, -2, -1 (taken 4x -> BTB
    // saturates to strong taken at slot 0!), then R1=0 -> NOT TAKEN!
    // Recovery MUST resume at (0x0106, slot 1) so `INC R3` executes (R3 becomes 1),
    // and then falls through to 0x0107!
    final mem = <int, int>{
      0x0100: push8Word(1, 0xFF),
      0x0101: push8Word(1, 0xFB),                  // R1 = -5 (will INC to -4 before first check)
      0x0102: push8Word(2, 0x01),
      0x0103: push8Word(2, 0x05),                  // R2 = loop head 0x0105
      0x0104: pack(ldImm4(0), ldReg(3, 0)),        // R3 = 0 (sentinel for slot-1 execution!)
      // Loop at 0x0105:
      0x0105: pack(opInc(1), opInc(0)),            // R1++; R0++ (iteration counter -> 5)
      0x0106: pack(opJmpM(2, 1), opInc(3)),        // Slot 0: JMP.M 0x0105 if R1<0; Slot 1: R3++!
      // Post-loop at 0x0107: store R0 (iterations=5) and R3 (must be 1!)
      0x0107: push8Word(2, 0x05),
      0x0108: push8Word(2, 0x10),
      0x0109: pack(ldPoke(2, 0), opInc(2)),        // mem[0x0510] = 5
      0x010A: pack(ldPoke(2, 3), 0x00),            // mem[0x0511] = 1
      0x010B: push8Word(2, 0x01),
      0x010C: push8Word(2, 0x0D),
      0x010D: pack(opJmp(2), 0x00),
    };

    for (final cfg in [
      (enable5: false, btb: 16),
      (enable5: true, btb: 16),
      (enable5: true, btb: 32),
    ]) {
      final res = await _runCfg(
        mem,
        enable5Stage: cfg.enable5,
        btbEntries: cfg.btb,
        maxCycles: 180,
        doneAddr: 0x0511,
      );
      expect(res.cpu.ram.mem[0x0510], equals(5), reason: 'loop count $cfg');
      expect(res.cpu.ram.mem[0x0511], equals(1),
          reason: 'slot-1 INC R3 after slot-0 NT mispredict $cfg');
    }
  });

  // ---------------------------------------------------------------------------
  // 3. Indirect Target Mismatch: LINK/RET subroutine called from TWO callsites
  // ---------------------------------------------------------------------------
  test('BTB detects indirect target mismatch on shared subroutine return (JMP R0)', () async {
    // Calls sub_add3 (0x0130) twice from two different sites (0x0104 and 0x0107):
    // First call trains BTB at `JMP R0` (0x0130 slot 1) with return address 0x0105.
    // Second call returns to 0x0108 -> BTB target mismatch MUST flush to 0x0108!
    final mem = <int, int>{
      0x0100: pack(ldImm4(1), ldReg(1, 0)),        // R1 = 1
      0x0101: push8Word(2, 0x01),
      0x0102: push8Word(2, 0x30),                  // R2 = 0x0130 (sub_add3)
      0x0103: pack(0x00, 0x00),
      0x0104: pack(opLink(2), 0x00),               // Call 1 -> R0=0x0105, R1 becomes 4
      0x0105: pack(opInc(1), 0x00),                // R1 becomes 5
      0x0106: pack(0x00, 0x00),
      0x0107: pack(opLink(2), 0x00),               // Call 2 -> R0=0x0108, R1 becomes 8
      0x0108: push8Word(3, 0x05),
      0x0109: push8Word(3, 0x20),
      0x010A: pack(ldPoke(3, 1), 0x00),            // mem[0x0520] = 8
      0x010B: push8Word(3, 0x01),
      0x010C: push8Word(3, 0x0D),
      0x010D: pack(opJmp(3), 0x00),

      // sub_add3 at 0x0130: R1 += 3; JMP R0
      0x0130: pack(opInc(1), opInc(1)),
      0x0131: pack(opInc(1), opJmp(0)),
    };

    for (final cfg in [
      (enable5: false, btb: 16),
      (enable5: true, btb: 16),
    ]) {
      final res = await _runCfg(
        mem,
        enable5Stage: cfg.enable5,
        btbEntries: cfg.btb,
        maxCycles: 160,
        doneAddr: 0x0520,
      );
      expect(res.cpu.ram.mem[0x0520], equals(8), reason: 'indirect return $cfg');
    }
  });

  // ---------------------------------------------------------------------------
  // 4. Async Cross-Core Trap 14 under 5-stage + BTB16
  // ---------------------------------------------------------------------------
  test('5-stage + BTB16 handles async Hardware Cross-Trap 14 + ERET cleanly', () async {
    final mem = <int, int>{
      0x0100: push8Word(1, 0xFF),
      0x0101: push8Word(1, 0xF0),                  // R1 = -16
      0x0102: push8Word(2, 0x01),
      0x0103: push8Word(2, 0x04),                  // R2 = loop head 0x0104
      0x0104: pack(opInc(1), opJmpM(2, 1)),        // tight 1-word loop!
      0x0105: push8Word(3, 0x05),
      0x0106: push8Word(3, 0x30),
      0x0107: pack(ldPoke(3, 0), 0x00),            // mem[0x0530] = R0 (preserved = 0)
      0x0108: push8Word(3, 0x01),
      0x0109: push8Word(3, 0x0A),
      0x010A: pack(opJmp(3), 0x00),

      // Hardware Trap 14 handler at 0x01E0: mark mem[0x0531] = 0x1414, preserve R1/R2, ERET!
      0x01E0: push8Word(3, 0x05),
      0x01E1: push8Word(3, 0x31),
      0x01E2: push8Word(0, 0x14),
      0x01E3: push8Word(0, 0x14),
      0x01E4: pack(ldPoke(3, 0), ldImm4(0)),       // restore R0=0
      0x01E5: pack(opEret(), 0x00),
    };

    final res = await _runCfg(
      mem,
      enable5Stage: true,
      btbEntries: 16,
      enableCrossTraps: true,
      crossTrapAtCycle: 25,
      maxCycles: 220,
      doneAddr: 0x0531,
    );
    expect(res.cpu.ram.mem[0x0531], equals(0x1414));
  });

  // ---------------------------------------------------------------------------
  // 5. Hardware CPI Benchmark: 4-stage vs 5-stage vs 5-stage + BTB16
  // ---------------------------------------------------------------------------
  test('CPI Benchmark: 5-stage + BTB16 beats baseline 4-stage on loop-heavy workload', () async {
    // Outer loop runs 4 times; inner loop runs 12 times (48 inner iterations total).
    // Expected R3 = 4 * 12 = 48 (0x0030), stored to mem[0x0540].
    final mem = <int, int>{
      0x0100: pack(ldImm4(0), ldReg(3, 0)),        // R3 = 0 (accumulator)
      0x0101: push8Word(0, 0xFF),
      0x0102: push8Word(0, 0xFC),                  // R0 = -4 (outer counter)
      0x0103: push8Word(2, 0x01),
      0x0104: push8Word(2, 0x08),                  // R2 = inner loop target (0x0108)
      // Outer loop head (0x0105):
      0x0105: push8Word(1, 0xFF),
      0x0106: push8Word(1, 0xF4),                  // R1 = -12 (inner counter)
      0x0107: pack(0x00, 0x00),
      // Inner loop body (0x0108): 4 instructions/iter (INC R3, INC R1, NOP, JMP.M R2, R1)
      0x0108: pack(opInc(3), opInc(1)),
      0x0109: pack(0x00, opJmpM(2, 1)),
      // Outer loop tail (0x010A): R0++; if R0 < 0 jump to 0x0105
      0x010A: push8Word(1, 0x01),
      0x010B: push8Word(1, 0x05),                  // R1 = outer loop head (0x0105)
      0x010C: pack(opInc(0), opJmpM(1, 0)),
      // Done: store R3 (48) to mem[0x0540]
      0x010D: push8Word(1, 0x05),
      0x010E: push8Word(1, 0x40),
      0x010F: pack(ldPoke(1, 3), 0x00),
      0x0110: push8Word(2, 0x01),
      0x0111: push8Word(2, 0x12),
      0x0112: pack(opJmp(2), 0x00),
    };

    // Dynamic instructions before done store:
    //   Setup: 5 insts
    //   Outer (4x): 4 (head) + 12 * 4 (inner) + 4 (tail) = 56 * 4 = 224
    //   Done store: 3 insts -> 232 dynamic instructions total
    const dynInsts = 232;

    final r4NoBtb = await _runCfg(mem,
        enable5Stage: false, btbEntries: 0, memReadLatency: 2, maxCycles: 650, doneAddr: 0x0540);
    final r4Btb16 = await _runCfg(mem,
        enable5Stage: false, btbEntries: 16, memReadLatency: 2, maxCycles: 450, doneAddr: 0x0540);
    final r5NoBtb = await _runCfg(mem,
        enable5Stage: true, btbEntries: 0, memReadLatency: 2, maxCycles: 700, doneAddr: 0x0540);
    final r5Btb16 = await _runCfg(mem,
        enable5Stage: true, btbEntries: 16, memReadLatency: 2, maxCycles: 450, doneAddr: 0x0540);
    final r5Btb16Lat1 = await _runCfg(mem,
        enable5Stage: true, btbEntries: 16, memReadLatency: 1, memoryTarget: MemoryTarget.asicSram, maxCycles: 450, doneAddr: 0x0540);

    for (final r in [r4NoBtb, r4Btb16, r5NoBtb, r5Btb16, r5Btb16Lat1]) {
      expect(r.cpu.ram.mem[0x0540], equals(48));
      expect(r.cyclesToDone, greaterThan(0));
    }

    print(
      'Track G.2 Hardware CPI Benchmark (nested 4x12 loop, ~$dynInsts dynamic insts, lat=2):\n'
      '  4-stage (no BTB)   : ${r4NoBtb.cyclesToDone} cycles (CPI ${(r4NoBtb.cyclesToDone / dynInsts).toStringAsFixed(3)})\n'
      '  4-stage + BTB16    : ${r4Btb16.cyclesToDone} cycles (CPI ${(r4Btb16.cyclesToDone / dynInsts).toStringAsFixed(3)})\n'
      '  5-stage (no BTB)   : ${r5NoBtb.cyclesToDone} cycles (CPI ${(r5NoBtb.cyclesToDone / dynInsts).toStringAsFixed(3)})\n'
      '  5-stage + BTB16    : ${r5Btb16.cyclesToDone} cycles (CPI ${(r5Btb16.cyclesToDone / dynInsts).toStringAsFixed(3)})\n'
      '  5-stage + BTB16(l1): ${r5Btb16Lat1.cyclesToDone} cycles (CPI ${(r5Btb16Lat1.cyclesToDone / dynInsts).toStringAsFixed(3)})',
    );

    // 5-stage + BTB16 MUST eliminate branch flushes and beat baseline 4-stage by a wide margin!
    expect(r5Btb16.cyclesToDone, lessThan(r4NoBtb.cyclesToDone - 120));
    expect(r5Btb16.cyclesToDone, lessThan(r5NoBtb.cyclesToDone - 160));
  }, timeout: const Timeout(Duration(seconds: 90)));
}
