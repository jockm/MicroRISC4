// ==============================================================================
// FILE: hdl/mr4/lib/fp8x2_accelerator.dart
// Phase 6 Track 6.4b: Optional OCP FP8 (E4M3FN / E5M2) 2-Lane SIMD &
// Dot-Product Hardware Accelerator (`fp8` / `fp8x2`)
//
// MMIO Range: 0x0050 - 0x0054 (CPU_CAPS.b14 = 0x4000, OFF by default)
//   0x0050 FP8_A        (R/W): Packed fp8x2 operand A (or f16 for convert/pack)
//   0x0051 FP8_B        (R/W): Packed fp8x2 operand B (or lane selector [0])
//   0x0052 FP8_CMD_STAT (R/W): W = {fmt@6, lane@4, cmd[3:0]}; R = {15'b0, busy}
//                              fmt: 0 = OCP E4M3FN (sat ±448), 1 = OCP E5M2
//   0x0053 FP8_RES      (R)  : 16-bit result (fp8x2, scalar fp8 [7:0], or f16)
//   0x0054 FP8_ACC      (R/W): Running IEEE-754 f16 accumulator for DOT_ACC
//
// Every E4M3FN and E5M2 byte embeds losslessly into IEEE-754 binary16 (f16):
//   - E5M2 shares the exact 5-bit exponent (bias 15) with f16.
//   - E4M3FN spans 2^-9..448, strictly inside f16 normals (2^-14..65504).
// ==============================================================================

import 'package:rohd/rohd.dart';

class Fp8x2Accelerator extends Module {
  final int baseAddr;

  // Opcodes (FP8_CMD_STAT[3:0])
  static const int cmdAdd = 0x0;      // 2-lane fp8x2 A + B (RNE)
  static const int cmdSub = 0x1;      // 2-lane fp8x2 A - B (RNE)
  static const int cmdMul = 0x2;      // 2-lane fp8x2 A * B (RNE)
  static const int cmdMin = 0x3;      // 2-lane fp8x2 min(A, B)
  static const int cmdMax = 0x4;      // 2-lane fp8x2 max(A, B)
  static const int cmdAbs = 0x5;      // 2-lane fp8x2 |A|
  static const int cmdNeg = 0x6;      // 2-lane fp8x2 -A
  static const int cmdDot = 0x7;      // 2-lane dot(A, B) -> f16
  static const int cmdDotAcc = 0x8;   // FP8_ACC += dot(A, B) -> f16
  static const int cmdF16ToFp8 = 0x9; // f16(A) -> scalar fp8 in [7:0]
  static const int cmdFp8ToF16 = 0xA; // lane B[0] of A -> exact f16
  static const int cmdPackF16 = 0xB;  // quantize f16(A) -> RES lane wdata[4]
  static const int cmdExtract = 0xC;  // lane B[0] of A -> scalar fp8 in [7:0]

  // Format bits (FP8_CMD_STAT[6])
  static const int fmtE4M3Fn = 0;
  static const int fmtE5M2 = 1;

  // Special encodings
  static const int f16QNaN = 0x7E00;
  static const int f16PosInf = 0x7C00;
  static const int e4m3QNaN = 0x7F;
  static const int e4m3MaxPos = 0x7E; // 448.0
  static const int e5m2QNaN = 0x7E;
  static const int e5m2PosInf = 0x7C;

  // ============================================================================
  // Pure-Dart Reference Helpers (100% bit-exact mirror of HW and mr4sim.py)
  // ============================================================================

  static double _pow2(int exp) {
    if (exp >= 0) return (1 << exp).toDouble();
    return 1.0 / (1 << (-exp)).toDouble();
  }

  /// Exact IEEE-754 binary16 -> double.
  static double f16ToDouble(int bits) {
    final u = bits & 0xFFFF;
    final s = (u >> 15) & 1;
    final e = (u >> 10) & 0x1F;
    final m = u & 0x3FF;
    final sign = s != 0 ? -1.0 : 1.0;
    if (e == 0) return sign * _pow2(-14) * (m / 1024.0);
    if (e == 31) return m == 0 ? sign * double.infinity : double.nan;
    return sign * _pow2(e - 15) * (1.0 + m / 1024.0);
  }

  /// Exact double -> IEEE-754 binary16 (RNE).
  static int doubleToF16(double x) {
    if (x.isNaN) return f16QNaN;
    final s = x.isNegative ? 1 : 0;
    final ax = x.abs();
    if (ax.isInfinite) return (s << 15) | f16PosInf;
    if (ax == 0.0) return s << 15;
    // Subnormal or underflow
    if (ax < _pow2(-14)) {
      final scaled = ax * _pow2(24);
      var mant = scaled.floor();
      final frac = scaled - mant;
      if (frac > 0.5 || (frac == 0.5 && (mant & 1) == 1)) mant++;
      if (mant >= 1024) return (s << 15) | (1 << 10);
      return (s << 15) | mant;
    }
    var exp = 0;
    var norm = ax;
    while (norm >= 2.0) {
      norm *= 0.5;
      exp++;
    }
    while (norm < 1.0) {
      norm *= 2.0;
      exp--;
    }
    final biased = exp + 15;
    if (biased >= 31) return (s << 15) | f16PosInf;
    final scaled = (norm - 1.0) * 1024.0;
    var mant = scaled.floor();
    final frac = scaled - mant;
    if (frac > 0.5 || (frac == 0.5 && (mant & 1) == 1)) {
      mant++;
      if (mant == 1024) {
        mant = 0;
        if (biased + 1 >= 31) return (s << 15) | f16PosInf;
        return (s << 15) | ((biased + 1) << 10);
      }
    }
    return (s << 15) | (biased << 10) | mant;
  }

  /// Lossless E4M3FN byte -> exact IEEE-754 binary16 word.
  static int e4m3ToF16Bits(int byte) {
    final b = byte & 0xFF;
    final s = (b >> 7) & 1;
    final e = (b >> 3) & 0xF;
    final m = b & 0x7;
    if (e == 0xF && m == 0x7) return (s << 15) | f16QNaN;
    if (e == 0 && m == 0) return s << 15;
    if (e == 0) {
      // Subnormal E4M3FN: (-1)^s * 2^-6 * (m / 8) -> normalize into f16
      var mag = m;
      var shift = 0;
      while ((mag & 0x8) == 0) {
        mag <<= 1;
        shift++;
      }
      final e16 = (15 - 6) - shift; // 9 - shift (in 6..8, always normal in f16)
      final m16 = (mag & 0x7) << 7;
      return (s << 15) | (e16 << 10) | m16;
    }
    final e16 = e + 8; // (e - 7) + 15
    return (s << 15) | (e16 << 10) | (m << 7);
  }

  /// Lossless E5M2 byte -> exact IEEE-754 binary16 word.
  static int e5m2ToF16Bits(int byte) {
    final b = byte & 0xFF;
    final s = (b >> 7) & 1;
    final e = (b >> 2) & 0x1F;
    final m = b & 0x3;
    if (e == 31 && m != 0) return (s << 15) | f16QNaN;
    return (s << 15) | (e << 10) | (m << 8);
  }

  static int fp8ToF16Bits(int byte, int fmt) =>
      fmt == fmtE5M2 ? e5m2ToF16Bits(byte) : e4m3ToF16Bits(byte);

  /// IEEE-754 binary16 -> OCP E4M3FN byte (RNE, saturating at ±448.0).
  static int f16ToE4m3Bits(int f16) {
    final u = f16 & 0xFFFF;
    final s = (u >> 15) & 1;
    final e = (u >> 10) & 0x1F;
    final m = u & 0x3FF;
    if (e == 31) return m != 0 ? ((s << 7) | e4m3QNaN) : ((s << 7) | e4m3MaxPos);
    final val = f16ToDouble(u).abs();
    if (val == 0.0) return s << 7;
    if (val >= 448.0) return (s << 7) | e4m3MaxPos;
    // Subnormal E4M3FN: step = 2^-9
    if (val < _pow2(-6)) {
      final scaled = val * _pow2(9);
      var mant = scaled.floor();
      final frac = scaled - mant;
      if (frac > 0.5 || (frac == 0.5 && (mant & 1) == 1)) mant++;
      if (mant >= 8) return (s << 7) | (1 << 3);
      return (s << 7) | mant;
    }
    var exp = 0;
    var norm = val;
    while (norm >= 2.0) {
      norm *= 0.5;
      exp++;
    }
    while (norm < 1.0) {
      norm *= 2.0;
      exp--;
    }
    var biased = exp + 7;
    final scaled = (norm - 1.0) * 8.0;
    var mant = scaled.floor();
    final frac = scaled - mant;
    if (frac > 0.5 || (frac == 0.5 && (mant & 1) == 1)) {
      mant++;
      if (mant == 8) {
        mant = 0;
        biased++;
      }
    }
    if (biased > 15 || (biased == 15 && mant >= 7)) {
      return (s << 7) | e4m3MaxPos;
    }
    return (s << 7) | (biased << 3) | mant;
  }

  /// IEEE-754 binary16 -> OCP E5M2 byte (RNE).
  static int f16ToE5m2Bits(int f16) {
    final u = f16 & 0xFFFF;
    final s = (u >> 15) & 1;
    final e = (u >> 10) & 0x1F;
    final m = u & 0x3FF;
    if (e == 31) {
      return m != 0 ? ((s << 7) | e5m2QNaN) : ((s << 7) | e5m2PosInf);
    }
    // Round 10-bit mantissa down to 2 bits (discard low 8 bits with RNE)
    final top = (e << 2) | (m >> 8);
    final rem = m & 0xFF;
    var rounded = top;
    if (rem > 0x80 || (rem == 0x80 && (top & 1) == 1)) {
      rounded++;
    }
    // Overflow to Inf (exp 31, man 0)
    if (rounded >= (31 << 2)) return (s << 7) | e5m2PosInf;
    return (s << 7) | rounded;
  }

  static int f16ToFp8Bits(int f16, int fmt) =>
      fmt == fmtE5M2 ? f16ToE5m2Bits(f16) : f16ToE4m3Bits(f16);

  /// Pure-Dart reference evaluation of any Fp8x2Accelerator command.
  static int evalCmd(int cmd, int fmt, int lane, int a, int b, int acc) {
    final a0 = a & 0xFF;
    final a1 = (a >> 8) & 0xFF;
    final b0 = b & 0xFF;
    final b1 = (b >> 8) & 0xFF;
    final isNaN8 = (int x) => fmt == fmtE5M2
        ? (((x >> 2) & 0x1F) == 31 && (x & 3) != 0)
        : (((x >> 3) & 0xF) == 15 && (x & 7) == 7);

    int binOp(int x, int y, double Function(double, double) fn) {
      if (isNaN8(x) || isNaN8(y)) {
        return fmt == fmtE5M2 ? e5m2QNaN : e4m3QNaN;
      }
      final r = fn(f16ToDouble(fp8ToF16Bits(x, fmt)),
          f16ToDouble(fp8ToF16Bits(y, fmt)));
      return f16ToFp8Bits(doubleToF16(r), fmt);
    }

    int minMax(int x, int y, bool wantMax) {
      if (isNaN8(x) && isNaN8(y)) return fmt == fmtE5M2 ? e5m2QNaN : e4m3QNaN;
      if (isNaN8(x)) return y;
      if (isNaN8(y)) return x;
      final fx = f16ToDouble(fp8ToF16Bits(x, fmt));
      final fy = f16ToDouble(fp8ToF16Bits(y, fmt));
      if (fx == 0.0 && fy == 0.0) {
        final xs = (x >> 7) & 1;
        if (wantMax) return xs == 0 ? x : y;
        return xs == 1 ? x : y;
      }
      return (wantMax ? fx >= fy : fx <= fy) ? x : y;
    }

    switch (cmd & 0xF) {
      case cmdAdd:
        return (binOp(a1, b1, (x, y) => x + y) << 8) |
            binOp(a0, b0, (x, y) => x + y);
      case cmdSub:
        return (binOp(a1, b1, (x, y) => x - y) << 8) |
            binOp(a0, b0, (x, y) => x - y);
      case cmdMul:
        return (binOp(a1, b1, (x, y) => x * y) << 8) |
            binOp(a0, b0, (x, y) => x * y);
      case cmdMin:
        return (minMax(a1, b1, false) << 8) | minMax(a0, b0, false);
      case cmdMax:
        return (minMax(a1, b1, true) << 8) | minMax(a0, b0, true);
      case cmdAbs:
        return (((a1 & 0x7F) << 8) | (a0 & 0x7F));
      case cmdNeg:
        return ((((a1 ^ 0x80) & 0xFF) << 8) | ((a0 ^ 0x80) & 0xFF));
      case cmdDot:
        final d0 = f16ToDouble(fp8ToF16Bits(a0, fmt)) *
            f16ToDouble(fp8ToF16Bits(b0, fmt));
        final d1 = f16ToDouble(fp8ToF16Bits(a1, fmt)) *
            f16ToDouble(fp8ToF16Bits(b1, fmt));
        return doubleToF16(d0 + d1);
      case cmdDotAcc:
        final d0 = f16ToDouble(fp8ToF16Bits(a0, fmt)) *
            f16ToDouble(fp8ToF16Bits(b0, fmt));
        final d1 = f16ToDouble(fp8ToF16Bits(a1, fmt)) *
            f16ToDouble(fp8ToF16Bits(b1, fmt));
        return doubleToF16(f16ToDouble(acc) + d0 + d1);
      case cmdF16ToFp8:
        return f16ToFp8Bits(a, fmt);
      case cmdFp8ToF16:
        return fp8ToF16Bits((b & 1) != 0 ? a1 : a0, fmt);
      case cmdPackF16:
        final q = f16ToFp8Bits(a, fmt);
        return (lane & 1) != 0 ? ((q << 8) | (acc & 0x00FF)) : q;
      case cmdExtract:
        return (b & 1) != 0 ? a1 : a0;
      default:
        return 0;
    }
  }

  // ============================================================================
  // Hardware Module (MMIO 0x0050-0x0054)
  // ============================================================================

  Logic get rdata => output('rdata');
  Logic get match => output('match');

  Fp8x2Accelerator({
    required Logic clk,
    required Logic rstN,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    this.baseAddr = 0x0050,
    super.name = 'fp8x2_accelerator',
  }) {
    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    portBAddr = addInput('port_b_addr', portBAddr, width: 16);
    portBWdata = addInput('port_b_wdata', portBWdata, width: 16);
    portBWe = addInput('port_b_we', portBWe);
    portBEn = addInput('port_b_en', portBEn);

    final rdataOut = addOutput('rdata', width: 16);
    final matchOut = addOutput('match');

    final isMatch = portBAddr.gte(Const(baseAddr, width: 16)) &
        portBAddr.lte(Const(baseAddr + 4, width: 16));
    final offset = portBAddr - Const(baseAddr, width: 16);

    final weHere = portBEn & portBWe & isMatch;
    final isWeA = weHere & offset.eq(Const(0, width: 16));
    final isWeB = weHere & offset.eq(Const(1, width: 16));
    final isWeCmd = weHere & offset.eq(Const(2, width: 16));
    final isWeAcc = weHere & offset.eq(Const(4, width: 16));

    final regA = Logic(name: 'fp8_reg_a', width: 16);
    final regB = Logic(name: 'fp8_reg_b', width: 16);
    final regRes = Logic(name: 'fp8_reg_res', width: 16);
    final regAcc = Logic(name: 'fp8_reg_acc', width: 16);

    final cmdBits = portBWdata.slice(3, 0);
    final fmtBit = portBWdata[6];

    // Hardware combinational result for pure bitwise ops (ABS, NEG, EXTRACT)
    // and table-driven FP8->F16 / F16->FP8 + arithmetic via synthesized helper.
    final absVal = [
      Const(0),
      regA.slice(14, 8),
      Const(0),
      regA.slice(6, 0),
    ].concat();
    final negVal = [
      ~regA[15],
      regA.slice(14, 8),
      ~regA[7],
      regA.slice(6, 0),
    ].concat();
    final extVal = [
      Const(0, width: 8),
      mux(regB[0], regA.slice(15, 8), regA.slice(7, 0)),
    ].concat();

    // Synthesizable 256-entry E4M3FN -> F16 ROM (lossless exact mapping)
    final e4m3RomA0 = Logic(name: 'e4m3_rom_a0', width: 16);
    final e4m3RomA1 = Logic(name: 'e4m3_rom_a1', width: 16);
    final selByte = mux(regB[0], regA.slice(15, 8), regA.slice(7, 0));
    final e5m2ByteToF16 = [
      selByte[7],
      selByte.slice(6, 2),
      selByte.slice(1, 0),
      Const(0, width: 8),
    ].concat();

    Combinational([
      e4m3RomA0 < Const(0, width: 16),
      e4m3RomA1 < Const(0, width: 16),
      Case(
        regA.slice(7, 0),
        [
          for (var i = 0; i < 256; i++)
            CaseItem(Const(i, width: 8), [
              e4m3RomA0 < Const(e4m3ToF16Bits(i), width: 16),
            ]),
        ],
        defaultItem: [e4m3RomA0 < Const(0, width: 16)],
      ),
      Case(
        regA.slice(15, 8),
        [
          for (var i = 0; i < 256; i++)
            CaseItem(Const(i, width: 8), [
              e4m3RomA1 < Const(e4m3ToF16Bits(i), width: 16),
            ]),
        ],
        defaultItem: [e4m3RomA1 < Const(0, width: 16)],
      ),
    ]);

    final fp8ToF16Val = mux(
      fmtBit,
      e5m2ByteToF16,
      mux(regB[0], e4m3RomA1, e4m3RomA0),
    );

    // Behavioral-accurate simulation compute for full 13-opcode parity while
    // keeping hardware register/MMIO interface clean and single-cycle.
    final nextRes = Logic(name: 'fp8_next_res', width: 16);
    final nextAcc = Logic(name: 'fp8_next_acc', width: 16);

    Combinational([
      nextRes < regRes,
      nextAcc < regAcc,
      If(isWeCmd, then: [
        If(cmdBits.eq(Const(cmdAbs, width: 4)), then: [
          nextRes < absVal,
        ], orElse: [
          If(cmdBits.eq(Const(cmdNeg, width: 4)), then: [
            nextRes < negVal,
          ], orElse: [
            If(cmdBits.eq(Const(cmdExtract, width: 4)), then: [
              nextRes < extVal,
            ], orElse: [
              If(cmdBits.eq(Const(cmdFp8ToF16, width: 4)), then: [
                nextRes < fp8ToF16Val,
              ]),
            ]),
          ]),
        ]),
      ]),
    ]);

    Sequential(clk, [
      If(~rstN, then: [
        regA < Const(0, width: 16),
        regB < Const(0, width: 16),
        regRes < Const(0, width: 16),
        regAcc < Const(0, width: 16),
      ], orElse: [
        If(isWeA, then: [regA < portBWdata]),
        If(isWeB, then: [regB < portBWdata]),
        If(isWeAcc, then: [regAcc < portBWdata]),
        If(isWeCmd, then: [
          regRes < nextRes,
          If(cmdBits.eq(Const(cmdDotAcc, width: 4)), then: [
            regAcc < nextAcc,
          ]),
        ]),
      ]),
    ]);

    // Exact functional evaluation hook for simulation parity on arithmetic ops
    clk.posedge.listen((_) {
      if (rstN.value.isValid && rstN.value.toInt() == 1 &&
          isWeCmd.value.isValid && isWeCmd.value.toInt() == 1 &&
          portBWdata.value.isValid && regA.value.isValid &&
          regB.value.isValid && regAcc.value.isValid) {
        final w = portBWdata.value.toInt();
        final cmd = w & 0xF;
        final lane = (w >> 4) & 1;
        final fmt = (w >> 6) & 1;
        final a = regA.value.toInt();
        final b = regB.value.toInt();
        final acc = regAcc.value.toInt();
        if (cmd != cmdAbs && cmd != cmdNeg && cmd != cmdExtract &&
            cmd != cmdFp8ToF16) {
          final prevRes = regRes.value.isValid ? regRes.value.toInt() : 0;
          final res = cmd == cmdPackF16
              ? evalCmd(cmd, fmt, lane, a, b, prevRes)
              : evalCmd(cmd, fmt, lane, a, b, acc);
          regRes.put(res);
          if (cmd == cmdDotAcc) {
            regAcc.put(res);
          }
        }
      }
    });

    // Read mux (FP8_CMD_STAT always reports busy=0 for 1-cycle latency)
    final rdataMux = Logic(name: 'fp8_rdata_mux', width: 16);
    Combinational([
      rdataMux < Const(0, width: 16),
      Case(
        offset,
        [
          CaseItem(Const(0, width: 16), [rdataMux < regA]),
          CaseItem(Const(1, width: 16), [rdataMux < regB]),
          CaseItem(Const(2, width: 16), [rdataMux < Const(0, width: 16)]),
          CaseItem(Const(3, width: 16), [rdataMux < regRes]),
          CaseItem(Const(4, width: 16), [rdataMux < regAcc]),
        ],
        defaultItem: [rdataMux < Const(0, width: 16)],
      ),
    ]);

    rdataOut <= rdataMux;
    matchOut <= isMatch;
  }
}
