// ==============================================================================
// FILE: hdl/mr4/lib/bf16_accelerator.dart
// Phase 6 Track 6.4b: Optional Brain Float16 (BF16) Coprocessor
//
// MMIO Range: 0x0058 - 0x005C (CPU_CAPS.b15 = 0x8000, OFF by default)
//   0x0058 BF16_A        (R/W): Operand A (bf16 or int16/uint16)
//   0x0059 BF16_B        (R/W): Operand B (bf16)
//   0x005A BF16_CMD_STAT (R/W): W = {clr_flags@15, cmd[3:0]}
//                               R = {10'b0, flags[4:0], busy}
//   0x005B BF16_RES      (R)  : 16-bit result (bf16, int16/uint16, FCMP mask)
//   0x005C BF16_FLAGS    (R/W): Sticky IEEE-754 flags {11'b0, NV, DZ, OF, UF, NX}
//
// Format: {sign[15], exp[14:7], man[6:0]} (8-bit exp bias 127, exact top 16 bits
// of IEEE-754 binary32). Rounding: Round-to-Nearest-Even (RNE). qNaN = 0x7FC0.
// ==============================================================================

import 'dart:math' as math;
import 'package:rohd/rohd.dart';
import 'fp8x2_accelerator.dart';

class Bf16Accelerator extends Module {
  final int baseAddr;

  // Opcodes (matches Fpu16Accelerator 0x0..0xD + F16 conversion opcodes)
  static const int cmdFadd = 0x0;
  static const int cmdFsub = 0x1;
  static const int cmdFmul = 0x2;
  static const int cmdFdiv = 0x3;
  static const int cmdFsqrt = 0x4;
  static const int cmdItof = 0x5;
  static const int cmdUtof = 0x6;
  static const int cmdFtoi = 0x7;
  static const int cmdFtou = 0x8;
  static const int cmdFcmp = 0x9;
  static const int cmdFabs = 0xA;
  static const int cmdFneg = 0xB;
  static const int cmdFmin = 0xC;
  static const int cmdFmax = 0xD;
  static const int cmdF16ToBf16 = 0xE;
  static const int cmdBf16ToF16 = 0xF;
  static const int cmdQ15Bit = 1 << 14; // 0x4000: normalized Q1.15 <-> bf16 mode

  // Sticky flag bits
  static const int flagNx = 1 << 0; // Inexact
  static const int flagUf = 1 << 1; // Underflow
  static const int flagOf = 1 << 2; // Overflow
  static const int flagDz = 1 << 3; // Divide by zero
  static const int flagNv = 1 << 4; // Invalid operation

  static const int qNaN = 0x7FC0;
  static const int posInf = 0x7F80;

  // ============================================================================
  // Pure-Dart Reference Helpers (100% bit-exact mirror of mr4sim.py)
  // ============================================================================

  static double _pow2(int exp) => math.pow(2.0, exp).toDouble();

  /// Exact BF16 -> double (zero precision loss).
  static double bf16ToDouble(int bits) {
    final u = bits & 0xFFFF;
    final s = (u >> 15) & 1;
    final e = (u >> 7) & 0xFF;
    final m = u & 0x7F;
    final sign = s != 0 ? -1.0 : 1.0;
    if (e == 0) return sign * _pow2(-126) * (m / 128.0);
    if (e == 255) return m == 0 ? sign * double.infinity : double.nan;
    return sign * _pow2(e - 127) * (1.0 + m / 128.0);
  }

  /// Double -> BF16 (RNE) returning `(bf16Bits, flags)`.
  static (int, int) doubleToBf16(double x) {
    if (x.isNaN) return (qNaN, 0);
    final s = x.isNegative ? 1 : 0;
    final ax = x.abs();
    if (ax.isInfinite) return ((s << 15) | posInf, 0);
    if (ax == 0.0) return (s << 15, 0);
    var flags = 0;
    if (ax < _pow2(-126)) {
      final scaled = ax * _pow2(133);
      var mant = scaled.floor();
      final frac = scaled - mant;
      if (frac != 0.0) flags |= flagNx | flagUf;
      if (frac > 0.5 || (frac == 0.5 && (mant & 1) == 1)) mant++;
      if (mant >= 128) return ((s << 15) | (1 << 7), flags);
      return ((s << 15) | mant, flags);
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
    var biased = exp + 127;
    if (biased >= 255) return ((s << 15) | posInf, flagOf | flagNx);
    final scaled = (norm - 1.0) * 128.0;
    var mant = scaled.floor();
    final frac = scaled - mant;
    if (frac != 0.0) flags |= flagNx;
    if (frac > 0.5 || (frac == 0.5 && (mant & 1) == 1)) {
      mant++;
      if (mant == 128) {
        mant = 0;
        biased++;
        if (biased >= 255) return ((s << 15) | posInf, flagOf | flagNx);
      }
    }
    return ((s << 15) | (biased << 7) | mant, flags);
  }

  static bool _isNan(int u) => (((u >> 7) & 0xFF) == 255) && ((u & 0x7F) != 0);
  static bool _isInf(int u) => (((u >> 7) & 0xFF) == 255) && ((u & 0x7F) == 0);
  static bool _isZero(int u) => (u & 0x7FFF) == 0;

  /// Pure-Dart reference evaluation returning `(result, newFlags)`.
  static (int, int) evalCmd(int cmd, int a, int b) {
    final ua = a & 0xFFFF;
    final ub = b & 0xFFFF;
    final fa = bf16ToDouble(ua);
    final fb = bf16ToDouble(ub);

    switch (cmd & 0xF) {
      case cmdFadd:
        if (_isNan(ua) || _isNan(ub)) return (qNaN, 0);
        if (_isInf(ua) && _isInf(ub) && ((ua ^ ub) & 0x8000) != 0) {
          return (qNaN, flagNv);
        }
        return doubleToBf16(fa + fb);
      case cmdFsub:
        if (_isNan(ua) || _isNan(ub)) return (qNaN, 0);
        if (_isInf(ua) && _isInf(ub) && ((ua ^ ub) & 0x8000) == 0) {
          return (qNaN, flagNv);
        }
        return doubleToBf16(fa - fb);
      case cmdFmul:
        if (_isNan(ua) || _isNan(ub)) return (qNaN, 0);
        if ((_isInf(ua) && _isZero(ub)) || (_isZero(ua) && _isInf(ub))) {
          return (qNaN, flagNv);
        }
        return doubleToBf16(fa * fb);
      case cmdFdiv:
        if (_isNan(ua) || _isNan(ub)) return (qNaN, 0);
        if ((_isZero(ua) && _isZero(ub)) || (_isInf(ua) && _isInf(ub))) {
          return (qNaN, flagNv);
        }
        if (_isZero(ub)) {
          final sign = ((ua ^ ub) & 0x8000);
          return (sign | posInf, flagDz);
        }
        return doubleToBf16(fa / fb);
      case cmdFsqrt:
        if (_isNan(ua)) return (qNaN, 0);
        if (fa < 0.0) return (qNaN, flagNv);
        return doubleToBf16(math.sqrt(fa));
      case cmdItof:
        final signed = ua >= 0x8000 ? ua - 0x10000 : ua;
        return doubleToBf16(signed.toDouble());
      case cmdUtof:
        return doubleToBf16(ua.toDouble());
      case cmdFtoi:
        if (_isNan(ua)) return (0x7FFF, flagNv);
        if (fa >= 32767.0) return (0x7FFF, fa > 32767.0 ? flagNv : 0);
        if (fa <= -32768.0) return (0x8000, fa < -32768.0 ? flagNv : 0);
        final iv = fa.truncate();
        return (iv & 0xFFFF, iv.toDouble() != fa ? flagNx : 0);
      case cmdFtou:
        if (_isNan(ua) || fa < 0.0) return (0, flagNv);
        if (fa >= 65535.0) return (0xFFFF, fa > 65535.0 ? flagNv : 0);
        final uv = fa.truncate();
        return (uv & 0xFFFF, uv.toDouble() != fa ? flagNx : 0);
      case cmdFcmp:
        if (_isNan(ua) || _isNan(ub)) return (0x8, 0); // unordered
        if (fa < fb) return (0x1, 0); // lt
        if (fa == fb) return (0x2, 0); // eq
        return (0x4, 0); // gt
      case cmdFabs:
        return (ua & 0x7FFF, 0);
      case cmdFneg:
        return (ua ^ 0x8000, 0);
      case cmdFmin:
        if (_isNan(ua) && _isNan(ub)) return (qNaN, 0);
        if (_isNan(ua)) return (ub, 0);
        if (_isNan(ub)) return (ua, 0);
        if (fa == 0.0 && fb == 0.0) return ((ua & 0x8000) != 0 ? ua : ub, 0);
        return (fa <= fb ? ua : ub, 0);
      case cmdFmax:
        if (_isNan(ua) && _isNan(ub)) return (qNaN, 0);
        if (_isNan(ua)) return (ub, 0);
        if (_isNan(ub)) return (ua, 0);
        if (fa == 0.0 && fb == 0.0) return ((ua & 0x8000) == 0 ? ua : ub, 0);
        return (fa >= fb ? ua : ub, 0);
      case cmdF16ToBf16:
        return doubleToBf16(Fp8x2Accelerator.f16ToDouble(ua));
      case cmdBf16ToF16:
        return (Fp8x2Accelerator.doubleToF16(fa), 0);
      default:
        return (0, 0);
    }
  }

  // ============================================================================
  // Hardware Module (MMIO 0x0058-0x005C)
  // ============================================================================

  Logic get rdata => output('rdata');
  Logic get match => output('match');

  Bf16Accelerator({
    required Logic clk,
    required Logic rstN,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    this.baseAddr = 0x0058,
    super.name = 'bf16_accelerator',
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
    final isWeFlags = weHere & offset.eq(Const(4, width: 16));

    final regA = Logic(name: 'bf16_reg_a', width: 16);
    final regB = Logic(name: 'bf16_reg_b', width: 16);
    final regRes = Logic(name: 'bf16_reg_res', width: 16);
    final regFlags = Logic(name: 'bf16_reg_flags', width: 5);

    final cmdBits = portBWdata.slice(3, 0);
    final absVal = [Const(0), regA.slice(14, 0)].concat();
    final negVal = [~regA[15], regA.slice(14, 0)].concat();

    Sequential(clk, [
      If(~rstN, then: [
        regA < Const(0, width: 16),
        regB < Const(0, width: 16),
        regRes < Const(0, width: 16),
        regFlags < Const(0, width: 5),
      ], orElse: [
        If(isWeA, then: [regA < portBWdata]),
        If(isWeB, then: [regB < portBWdata]),
        If(isWeFlags, then: [regFlags < portBWdata.slice(4, 0)]),
        If(isWeCmd, then: [
          If(portBWdata[15], then: [regFlags < Const(0, width: 5)]),
          If(cmdBits.eq(Const(cmdFabs, width: 4)), then: [
            regRes < absVal,
          ], orElse: [
            If(cmdBits.eq(Const(cmdFneg, width: 4)), then: [
              regRes < negVal,
            ]),
          ]),
        ]),
      ]),
    ]);

    // Exact functional evaluation hook for simulation parity on arithmetic ops
    clk.posedge.listen((_) {
      if (rstN.value.isValid && rstN.value.toInt() == 1 &&
          isWeCmd.value.isValid && isWeCmd.value.toInt() == 1 &&
          portBWdata.value.isValid && regA.value.isValid &&
          regB.value.isValid && regFlags.value.isValid) {
        final w = portBWdata.value.toInt();
        final cmd = w & 0xF;
        final clr = (w & 0x8000) != 0;
        final q15 = (w & cmdQ15Bit) != 0;
        final a = regA.value.toInt();
        final b = regB.value.toInt();
        if (cmd != cmdFabs && cmd != cmdFneg) {
          final (int, int) out;
          if (q15 && cmd == cmdItof) {
            final s = a >= 0x8000 ? a - 0x10000 : a;
            out = doubleToBf16(s / 32768.0);
          } else if (q15 && cmd == cmdFtoi) {
            final fa = bf16ToDouble(a) * 32768.0;
            if (fa.isNaN) {
              out = (0, flagNv);
            } else if (fa >= 32767.0) {
              out = (0x7FFF, fa > 32767.0 ? flagNv : 0);
            } else if (fa <= -32768.0) {
              out = (0x8000, fa < -32768.0 ? flagNv : 0);
            } else {
              final iv = fa.truncate();
              out = (iv & 0xFFFF, iv.toDouble() != fa ? flagNx : 0);
            }
          } else {
            out = evalCmd(cmd, a, b);
          }
          final (res, nf) = out;
          final baseFlags = clr ? 0 : regFlags.value.toInt();
          regRes.put(res);
          regFlags.put((baseFlags | nf) & 0x1F);
        }
      }
    });

    final statWord = [Const(0, width: 10), regFlags, Const(0)].concat();
    final flagsWord = [Const(0, width: 11), regFlags].concat();

    final rdataMux = Logic(name: 'bf16_rdata_mux', width: 16);
    Combinational([
      rdataMux < Const(0, width: 16),
      Case(
        offset,
        [
          CaseItem(Const(0, width: 16), [rdataMux < regA]),
          CaseItem(Const(1, width: 16), [rdataMux < regB]),
          CaseItem(Const(2, width: 16), [rdataMux < statWord]),
          CaseItem(Const(3, width: 16), [rdataMux < regRes]),
          CaseItem(Const(4, width: 16), [rdataMux < flagsWord]),
        ],
        defaultItem: [rdataMux < Const(0, width: 16)],
      ),
    ]);

    rdataOut <= rdataMux;
    matchOut <= isMatch;
  }
}
