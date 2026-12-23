// ==============================================================================
// FILE: hdl/mr4/test/sleep_wake_test.dart
// Track 7.1b: Opt-in Core Sleep (PWR_CTRL @ 0x001F), Wake Sources & ClockGate
// ==============================================================================

import 'dart:async';
import 'package:microrisc4_rohd/clock_gate.dart';
import 'package:microrisc4_rohd/constants.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/cpu_core.dart';
import 'package:microrisc4_rohd/memory_factory.dart';
import 'package:microrisc4_rohd/mesh_router.dart';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';

int _pack(int b0, [int b1 = 0]) => (b0 & 0xFF) | ((b1 & 0xFF) << 8);
int _ldImm4(int imm) => (MicroRISC4Constants.opLdImm4 << 4) | (imm & 0xF);
int _ldReg(int dst, int src) =>
    (MicroRISC4Constants.opLdReg << 4) | ((dst & 3) << 2) | (src & 3);
int _ldPeek(int dst, int src) =>
    (MicroRISC4Constants.opLdPeek << 4) | ((dst & 3) << 2) | (src & 3);
int _ldPoke(int dst, int src) =>
    (MicroRISC4Constants.opLdPoke << 4) | ((dst & 3) << 2) | (src & 3);
int _shiftL(int r) =>
    (MicroRISC4Constants.opShift << 4) |
    (MicroRISC4Constants.subShiftL << 2) |
    (r & 3);
int _or(int dst, int src) =>
    (MicroRISC4Constants.opOr << 4) | ((dst & 3) << 2) | (src & 3);
int _jmp(int r) =>
    (MicroRISC4Constants.opJmpSpecial << 4) |
    (MicroRISC4Constants.subJmp << 2) |
    (r & 3);

void main() {
  group('Track 7.1b: Core Sleep & Wake-Up', () {
    setUp(Simulator.reset);

    test('CpuConfig default keeps enableSleep=false and CPU_CAPS2.b0=0', () {
      const cfgOff = CpuConfig();
      expect(cfgOff.enableSleep, isFalse);
      expect(cfgOff.cpuCaps2Word & MicroRISC4Constants.cap2Sleep, equals(0));

      const cfgOn = CpuConfig(enableSleep: true);
      expect(cfgOn.enableSleep, isTrue);
      expect(
        cfgOn.cpuCaps2Word & MicroRISC4Constants.cap2Sleep,
        equals(MicroRISC4Constants.cap2Sleep),
      );
    });

    test('ClockGate suppresses rising edges when en=0 and resumes when en=1',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final en = Logic(name: 'en');
      final gate = ClockGate(clk: clk, en: en, name: 'dut_icg');
      await gate.build();

      int gclkRises = 0;
      int prevGclk = 0;
      gate.gclk.changed.listen((_) {
        final cur = gate.gclk.value.isValid ? gate.gclk.value.toInt() : 0;
        if (prevGclk == 0 && cur == 1) gclkRises++;
        prevGclk = cur;
      });

      en.put(1);
      unawaited(Simulator.run());
      try {
        // Warm-up falling edge so enLat latches en=1
        await clk.nextNegedge;
        await clk.nextPosedge;
        await clk.nextNegedge;
        gclkRises = 0;

        // 3 enabled cycles
        for (int i = 0; i < 3; i++) {
          await clk.nextPosedge;
        }
        await clk.nextNegedge;
        expect(gclkRises, equals(3));

        // 4 disabled cycles -> zero rising edges
        en.put(0);
        await clk.nextNegedge;
        final beforeDisabled = gclkRises;
        for (int i = 0; i < 4; i++) {
          await clk.nextPosedge;
        }
        await clk.nextNegedge;
        expect(gclkRises, equals(beforeDisabled));

        // Re-enable -> clocks resume cleanly on next posedge after negedge latch
        en.put(1);
        await clk.nextNegedge;
        final afterReenableLatch = gclkRises;
        await clk.nextPosedge;
        await clk.nextNegedge;
        expect(gclkRises, equals(afterReenableLatch + 1));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('Sleep on PWR_CTRL write, wake on wake_noc_rx, latch LAST_WAKE_SRC',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final wakeNocRx = Logic(name: 'wake_noc_rx');
      final wakeTimer = Logic(name: 'wake_timer');

      // Program at 0x0100:
      //   R0 = 0x001F (PWR_CTRL)
      //   R1 = 0x0003 (SLEEP_REQ | WAKE_EN_NOC_RX)
      //   [0x001F] = R1  (sleep!)
      //   R2 = [0x001F]  (after wake: read PWR_CTRL -> expect 0x0102)
      //   R3 = 0x0200    (result address)
      //   [0x0200] = R2
      //   R0 = 0x0120; JMP R0 (halt spin)
      final mem = <int, int>{
        // R0 = 0x001F: LD R0, 0x1; SHL R0 x4; OR R1.. -> simpler: load from mem[0x0180]
        0x0100: _pack(_ldImm4(0x0), _ldReg(1, 0)),
        0x0101: _pack(_ldImm4(0x8), _shiftL(0)), // R0=0x10
        0x0102: _pack(_shiftL(0), _shiftL(0)), // R0=0x40
        0x0103: _pack(_shiftL(0), _shiftL(0)), // R0=0x100
        0x0104: _pack(_ldImm4(0x8), _shiftL(0)), // wait, simplify using literal pool
      };
      // Actually load constants cleanly from 0x0180..0x0183 using a tiny sequence:
      mem.clear();
      mem[0x0100] = _pack(_ldImm4(0x1), _shiftL(0)); // R0 = 0x0002
      mem[0x0101] = _pack(_shiftL(0), _shiftL(0)); // R0 = 0x0008
      mem[0x0102] = _pack(_shiftL(0), _shiftL(0)); // R0 = 0x0020
      mem[0x0103] = _pack(_shiftL(0), _shiftL(0)); // R0 = 0x0080
      mem[0x0104] = _pack(_shiftL(0), _ldReg(3, 0)); // R3 = 0x0100
      mem[0x0105] = _pack(_ldImm4(0xF), _shiftL(0)); // R0 = 0x001E
      mem[0x0106] = _pack(_ldImm4(0x0), _shiftL(0)); // nop-ish: R0 = 0x0000
      // Better: build 0x0180 in R3, then read literals directly
      mem.clear();
      // R0 = 0x0180
      mem[0x0100] = _pack(_ldImm4(0x3), _shiftL(0)); // R0 = 0x0006
      mem[0x0101] = _pack(_shiftL(0), _shiftL(0)); // R0 = 0x0018
      mem[0x0102] = _pack(_shiftL(0), _shiftL(0)); // R0 = 0x0060
      mem[0x0103] = _pack(_shiftL(0), _shiftL(0)); // R0 = 0x0180
      mem[0x0104] = _pack(_ldPeek(3, 0), _ldReg(2, 0)); // R3 = mem[0x0180]=0x001F, R2=0x0180
      // Load 0x0003 into R1 (SLEEP_REQ | WAKE_EN_NOC_RX)
      mem[0x0105] = _pack(_ldImm4(0x3), _ldReg(1, 0)); // R1 = 0x0003
      // Sleep! ST [R3], R1
      mem[0x0106] = _pack(_ldPoke(3, 1), _ldPeek(1, 3)); // ST [0x001F]=3; LD R1, [0x001F]
      // Write result R1 to mem[0x0181] -> use R2+1 via INC
      mem[0x0107] = _pack(
        (MicroRISC4Constants.opRotIncDec << 4) |
            (MicroRISC4Constants.subInc << 2) |
            2,
        _ldPoke(2, 1),
      );
      // Spin at 0x0108
      mem[0x0108] = _pack(_ldImm4(0x1), _shiftL(0)); // R0 = 0x0002
      mem[0x0109] = _pack(_shiftL(0), _shiftL(0)); // R0 = 0x0008
      mem[0x010A] = _pack(_shiftL(0), _shiftL(0)); // R0 = 0x0020
      mem[0x010B] = _pack(_shiftL(0), _shiftL(0)); // R0 = 0x0080
      mem[0x010C] = _pack(_shiftL(0), _ldReg(1, 0)); // R1 = 0x0100
      mem[0x010D] = _pack(_ldImm4(0x8), _or(0, 1)); // R0 = 0x0108
      mem[0x010E] = _pack(_jmp(0), 0);

      // Literal pool
      mem[0x0180] = MicroRISC4Constants.addrPwrCtrl; // 0x001F
      mem[0x0181] = 0x0000; // Result slot

      // Note: _ldImm4(imm) sets R0 = imm; double-check exact encoding of opLdReg/opLdPeek/opLdPoke:
      // Actually use cpu.ram.mem after wake.
      final core = CpuCore(
        clk: clk,
        rstN: rstN,
        wakeNocRx: wakeNocRx,
        wakeTimer: wakeTimer,
        config: const CpuConfig(
          enableSleep: true,
          enableCpuInfo: true,
          enableCrossTraps: true,
          enableNoc: true,
          memoryTarget: MemoryTarget.fpgaEcp5,
          memReadLatency: 2,
          memWords: 1024,
        ),
        initialMemory: mem,
      );
      await core.build();

      rstN.put(0);
      wakeNocRx.put(0);
      wakeTimer.put(0);
      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        await clk.nextPosedge;
        rstN.put(1);

        // Wait until core enters sleep (up to 60 cycles)
        bool enteredSleep = false;
        for (int i = 0; i < 60; i++) {
          await clk.nextPosedge;
          if (core.sleeping.value.isValid &&
              core.sleeping.value.toInt() == 1) {
            enteredSleep = true;
            break;
          }
        }
        expect(enteredSleep, isTrue, reason: 'Core must assert sleeping=1');

        // Stay asleep for 5 cycles while no wake source is asserted
        for (int i = 0; i < 5; i++) {
          await clk.nextPosedge;
          expect(core.sleeping.value.toInt(), equals(1));
        }

        // Pulse wake_noc_rx -> core wakes on next posedge!
        wakeNocRx.put(1);
        await clk.nextPosedge;
        expect(core.sleeping.value.toInt(), equals(0),
            reason: 'Core must wake on wake_noc_rx');
        wakeNocRx.put(0);

        // Wait for post-wake store to complete at 0x0181
        for (int i = 0; i < 40; i++) {
          await clk.nextPosedge;
          if (core.ram.mem[0x0181] != 0) break;
        }
        // Expect LAST_WAKE_SRC=b8 (0x0100) | WAKE_EN_NOC_RX=b1 (0x0002) = 0x0102
        expect(core.ram.mem[0x0181], equals(0x0102));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('Race-free entry: already-asserted wake source prevents sleep',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final wakeNocRx = Logic(name: 'wake_noc_rx');
      final wakeTimer = Logic(name: 'wake_timer');

      final mem = <int, int>{
        0x0100: _pack(_ldImm4(0x3), _shiftL(0)), // R0 = 0x0006
        0x0101: _pack(_shiftL(0), _shiftL(0)), // R0 = 0x0018
        0x0102: _pack(_shiftL(0), _shiftL(0)), // R0 = 0x0060
        0x0103: _pack(_shiftL(0), _shiftL(0)), // R0 = 0x0180
        0x0104: _pack(_ldPeek(3, 0), _ldReg(2, 0)), // R3 = 0x001F, R2 = 0x0180
        0x0105: _pack(_ldImm4(0x3), _ldReg(1, 0)), // R1 = SLEEP_REQ | WAKE_EN_NOC_RX
        0x0106: _pack(_ldPoke(3, 1), _ldPeek(1, 3)), // Attempt sleep (wake already high!)
        0x0107: _pack(
          (MicroRISC4Constants.opRotIncDec << 4) |
              (MicroRISC4Constants.subInc << 2) |
              2,
          _ldPoke(2, 1),
        ),
        0x0108: _pack(_ldImm4(0x1), _shiftL(0)),
        0x0109: _pack(_shiftL(0), _shiftL(0)),
        0x010A: _pack(_shiftL(0), _shiftL(0)),
        0x010B: _pack(_shiftL(0), _shiftL(0)),
        0x010C: _pack(_shiftL(0), _ldReg(1, 0)),
        0x010D: _pack(_ldImm4(0x8), _or(0, 1)),
        0x010E: _pack(_jmp(0), 0),
        0x0180: MicroRISC4Constants.addrPwrCtrl,
        0x0181: 0x0000,
      };

      final core = CpuCore(
        clk: clk,
        rstN: rstN,
        wakeNocRx: wakeNocRx,
        wakeTimer: wakeTimer,
        config: const CpuConfig(
          enableSleep: true,
          enableCpuInfo: true,
          memoryTarget: MemoryTarget.fpgaEcp5,
          memReadLatency: 2,
          memWords: 1024,
        ),
        initialMemory: mem,
      );
      await core.build();

      rstN.put(0);
      wakeNocRx.put(1); // Already pending before SLEEP_REQ!
      wakeTimer.put(0);
      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        await clk.nextPosedge;
        rstN.put(1);

        for (int i = 0; i < 60; i++) {
          await clk.nextPosedge;
          expect(core.sleeping.value.toInt(), equals(0),
              reason: 'Core must not sleep when wake source is already high');
          if (core.ram.mem[0x0181] != 0) break;
        }
        expect(core.ram.mem[0x0181], equals(0x0102));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('SystemVerilog generation succeeds with enableSleep + all accelerators',
        () async {
      final clk = Logic(name: 'clk');
      final rstN = Logic(name: 'rst_n');
      final core = CpuCore(
        clk: clk,
        rstN: rstN,
        config: const CpuConfig(
          enableSleep: true,
          enableMathAccel: true,
          enableFpu: true,
          enableFp4: true,
          enableFp8: true,
          enableBf16: true,
          enableVec: true,
          memoryTarget: MemoryTarget.fpgaEcp5,
          memReadLatency: 2,
          memWords: 1024,
        ),
      );
      await core.build();
      final sv = core.dumpSystemVerilog();
      expect(sv, contains('ClockGate'));
      expect(sv, contains('sleeping'));
    });

    test('Track 7.2b: enableLowPower defaults false; MeshRouter idle-hold emits hold regs',
        () async {
      expect(const CpuConfig().enableLowPower, isFalse);

      final clk = Logic(name: 'clk');
      final rst = Logic(name: 'rst');
      final zero1 = Const(0, width: 1);
      final zero4 = Const(0, width: 4);
      final zero16 = Const(0, width: 16);
      final one1 = Const(1, width: 1);
      final rtr = Mr4MeshRouter(
        clk: clk,
        reset: rst,
        tileId: zero4,
        nInValid: zero1, nInType: zero1, nInSrc: zero4, nInDst: zero4, nInPayload: zero16, nOutReady: one1,
        sInValid: zero1, sInType: zero1, sInSrc: zero4, sInDst: zero4, sInPayload: zero16, sOutReady: one1,
        eInValid: zero1, eInType: zero1, eInSrc: zero4, eInDst: zero4, eInPayload: zero16, eOutReady: one1,
        wInValid: zero1, wInType: zero1, wInSrc: zero4, wInDst: zero4, wInPayload: zero16, wOutReady: one1,
        lInValid: zero1, lInType: zero1, lInDst: zero4, lInPayload: zero16, lOutReady: one1,
        meshCols: 4,
        meshRows: 4,
        pipelineRouter: true,
        lowPowerIdleHold: true,
      );
      await rtr.build();
      final sv = rtr.dumpSystemVerilog();
      expect(sv, contains('hold_p_'));
    });
  });
}
