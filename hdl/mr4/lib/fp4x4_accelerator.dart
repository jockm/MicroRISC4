// ==============================================================================
// FILE: hdl/mr4/lib/fp4x4_accelerator.dart
// Phase 5 Track R.1: Optional OCP MXFP4 (E2M1) 4-Lane SIMD & Fused Dot-Product
// Hardware Accelerator (`fp4` / `fp4x4`)
//
// MMIO Range: 0x0038 - 0x003C (CPU_CAPS.b11 = 0x0800, OFF by default)
//   0x0038 FP4_A        (R/W): Packed fp4x4 operand A (or f16 for F16_TO_FP4/PACK)
//   0x0039 FP4_B        (R/W): Packed fp4x4 operand B (or lane idx [1:0])
//   0x003A FP4_CMD_STAT (R/W): W = {lane[1:0] @ [5:4], cmd[3:0]}; R = {15'b0, busy}
//   0x003B FP4_RES      (R)  : 16-bit result (fp4x4, scalar fp4 in [3:0], or f16)
//   0x003C FP4_ACC      (R/W): Running IEEE-754 f16 accumulator for DOT_ACC
//
// Format (OCP MXFP4 E2M1, {s[3], e[2:1], m[0]}, finite saturating, no NaN/Inf):
//   0x0=+0.0, 0x1=+0.5, 0x2=+1.0, 0x3=+1.5, 0x4=+2.0, 0x5=+3.0, 0x6=+4.0, 0x7=+6.0
//   0x8=-0.0, 0x9=-0.5, 0xA=-1.0, 0xB=-1.5, 0xC=-2.0, 0xD=-3.0, 0xE=-4.0, 0xF=-6.0
// Scalar `fp4` is defined as lane 0 in bits [3:0] with upper bits [15:4] = 0.
//
// Zero DSPs: pure LUT4 combinational E2M1 tables + 1-cycle 4-lane fused dot
// product (`dot4` exact in quarter-integers -> exact f16) + pipelined 2-cycle
// IEEE-754 RNE f16 accumulator (`DOT_ACC`) so CpuCore Fmax is unaffected.
// ==============================================================================

import 'package:rohd/rohd.dart';

class Fp4x4Accelerator extends Module {
  final int baseAddr;

  // Opcodes (FP4_CMD_STAT[3:0])
  static const int cmdAdd      = 0x0; // 4-lane fp4x4 A + B (RNE, sat) [1 cyc]
  static const int cmdSub      = 0x1; // 4-lane fp4x4 A - B (RNE, sat) [1 cyc]
  static const int cmdMul      = 0x2; // 4-lane fp4x4 A * B (RNE, sat) [1 cyc]
  static const int cmdMin      = 0x3; // 4-lane fp4x4 min(A, B)        [1 cyc]
  static const int cmdMax      = 0x4; // 4-lane fp4x4 max(A, B)        [1 cyc]
  static const int cmdAbs      = 0x5; // 4-lane fp4x4 |A|              [1 cyc]
  static const int cmdNeg      = 0x6; // 4-lane fp4x4 -A               [1 cyc]
  static const int cmdDot      = 0x7; // 4-lane exact dot(A, B) -> f16 [1 cyc]
  static const int cmdDotAcc   = 0x8; // FP4_ACC += dot(A, B) (f16 RNE)[2 cyc]
  static const int cmdF16ToFp4 = 0x9; // f16(A) -> scalar fp4 in [3:0] [1 cyc]
  static const int cmdFp4ToF16 = 0xA; // lane B[1:0] of A -> exact f16 [1 cyc]
  static const int cmdPackF16  = 0xB; // quantize f16(A) -> RES lane wdata[5:4]
  static const int cmdExtract  = 0xC; // lane B[1:0] of A -> scalar fp4 [3:0]

  static const int qNaN = 0x7E00;

  /// Exact E2M1 magnitudes in 0.5-unit (x2) integers for codes 0..7.
  static const List<int> e2m1Mag2Table = [0, 1, 2, 3, 4, 6, 8, 12];

  /// Exact IEEE-754 binary16 positive bit patterns for E2M1 codes 0..7.
  static const List<int> e2m1F16PosTable = [
    0x0000, // 0.0
    0x3800, // 0.5
    0x3C00, // 1.0
    0x3E00, // 1.5
    0x4000, // 2.0
    0x4200, // 3.0
    0x4400, // 4.0
    0x4600, // 6.0
  ];

  /// Exact RNE quantization from x4 magnitude (0..144) to 3-bit E2M1 code (0..7).
  static int quantizeMag4Rne(int m4) {
    if (m4 <= 1) return 0; // 0.0, 0.25 -> 0.0 (even)
    if (m4 <= 2) return 1; // 0.5
    if (m4 <= 5) return 2; // 0.75 -> 1.0 (even), 1.0, 1.25 -> 1.0 (even)
    if (m4 <= 6) return 3; // 1.5
    if (m4 <= 10) return 4; // 1.75 -> 2.0 (even), 2.0, 2.25, 2.5 -> 2.0 (even)
    if (m4 <= 13) return 5; // 3.0
    if (m4 <= 20) return 6; // 3.5 -> 4.0 (even), 4.0, 4.5, 5.0 -> 4.0 (even)
    return 7; // >= 5.25 saturates to 6.0
  }

  /// Exact RNE quantization from x2 magnitude (0..24) to 3-bit E2M1 code (0..7).
  static int quantizeMag2Rne(int m2) => quantizeMag4Rne(m2 * 2);

  /// Pure-Dart reference: decode 4-bit E2M1 nibble to exact double.
  static double decodeE2m1(int nib) {
    final n = nib & 0xF;
    final mag = e2m1Mag2Table[n & 7] * 0.5;
    return (n & 8) != 0 ? -mag : mag;
  }

  Fp4x4Accelerator({
    required Logic clk,
    required Logic rstN,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    this.baseAddr = 0x0038,
    super.name = 'fp4x4_accelerator',
  }) {
    assert((baseAddr & 0x7) == 0,
        'Fp4x4Accelerator baseAddr must be 8-word aligned');

    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    final addr = addInput('port_b_addr', portBAddr, width: 16);
    final wdata = addInput('port_b_wdata', portBWdata, width: 16);
    final we = addInput('port_b_we', portBWe);
    final en = addInput('port_b_en', portBEn);

    final rdataOut = addOutput('rdata', width: 16);
    final matchOut = addOutput('match');

    // MMIO Address Decode (0x0038..0x003C)
    final upperMatch =
        addr.slice(15, 3).eq(Const((baseAddr >> 3) & 0x1FFF, width: 13));
    final off = addr.slice(2, 0);
    final isRegA = off.eq(Const(0, width: 3)); // 0x0038 FP4_A
    final isRegB = off.eq(Const(1, width: 3)); // 0x0039 FP4_B
    final isRegCmd = off.eq(Const(2, width: 3)); // 0x003A FP4_CMD_STAT
    final isRegRes = off.eq(Const(3, width: 3)); // 0x003B FP4_RES
    final isRegAcc = off.eq(Const(4, width: 3)); // 0x003C FP4_ACC

    final inRange = upperMatch & off.lte(Const(4, width: 3));
    matchOut <= inRange;

    final wrEn = en & we & upperMatch;

    // Architectural Registers
    final regA = Logic(name: 'fp4_a_q', width: 16);
    final regB = Logic(name: 'fp4_b_q', width: 16);
    final regRes = Logic(name: 'fp4_res_q', width: 16);
    final regAcc = Logic(name: 'fp4_acc_q', width: 16);
    final dotPendQ = Logic(name: 'fp4_dot_pend_q');
    final dotTmpQ = Logic(name: 'fp4_dot_tmp_q', width: 16);

    regA.put(0);
    regB.put(0);
    regRes.put(0);
    regAcc.put(0);
    dotPendQ.put(0);
    dotTmpQ.put(0);

    // =========================================================================
    // 1. Combinational 4-Lane E2M1 SIMD Datapaths (Zero DSPs!)
    // =========================================================================
    final lanesA = [
      regA.slice(3, 0),
      regA.slice(7, 4),
      regA.slice(11, 8),
      regA.slice(15, 12),
    ];
    final lanesB = [
      regB.slice(3, 0),
      regB.slice(7, 4),
      regB.slice(11, 8),
      regB.slice(15, 12),
    ];

    final addLanes = <Logic>[];
    final subLanes = <Logic>[];
    final mulLanes = <Logic>[];
    final minLanes = <Logic>[];
    final maxLanes = <Logic>[];
    final absLanes = <Logic>[];
    final negLanes = <Logic>[];
    final prodSigned = <Logic>[];

    for (var k = 0; k < 4; k++) {
      final a4 = lanesA[k];
      final b4 = lanesB[k];
      addLanes.add(_fp4AddSubLane(a4, b4, sub: false));
      subLanes.add(_fp4AddSubLane(a4, b4, sub: true));
      mulLanes.add(_fp4MulLane(a4, b4));
      minLanes.add(_fp4MinMaxLane(a4, b4, isMax: false));
      maxLanes.add(_fp4MinMaxLane(a4, b4, isMax: true));
      absLanes.add([Const(0, width: 1), a4.slice(2, 0)].swizzle());
      negLanes.add([~a4[3], a4.slice(2, 0)].swizzle());
      prodSigned.add(_fp4ProdSigned11(a4, b4));
    }

    final resAdd = [addLanes[3], addLanes[2], addLanes[1], addLanes[0]].swizzle();
    final resSub = [subLanes[3], subLanes[2], subLanes[1], subLanes[0]].swizzle();
    final resMul = [mulLanes[3], mulLanes[2], mulLanes[1], mulLanes[0]].swizzle();
    final resMin = [minLanes[3], minLanes[2], minLanes[1], minLanes[0]].swizzle();
    final resMax = [maxLanes[3], maxLanes[2], maxLanes[1], maxLanes[0]].swizzle();
    final resAbs = [absLanes[3], absLanes[2], absLanes[1], absLanes[0]].swizzle();
    final resNeg = [negLanes[3], negLanes[2], negLanes[1], negLanes[0]].swizzle();

    // Exact 4-lane fused dot product -> IEEE-754 binary16 (1 cycle!)
    final sum01 = prodSigned[0] + prodSigned[1];
    final sum23 = prodSigned[2] + prodSigned[3];
    final dot4Signed = sum01 + sum23; // 11-bit two's complement in [-576, +576]
    final resDotF16 = _dot4Signed11ToF16(dot4Signed);

    // Quantize f16(regA) -> 4-bit E2M1 (exact RNE, saturating)
    final quantNib = _f16ToFp4(regA);
    final resF16ToFp4 = [Const(0, width: 12), quantNib].swizzle();

    // Dynamic lane extract from regA using regB[1:0]
    final selLaneNib = mux(
      regB[1],
      mux(regB[0], lanesA[3], lanesA[2]),
      mux(regB[0], lanesA[1], lanesA[0]),
    );
    final resExtract = [Const(0, width: 12), selLaneNib].swizzle();
    final resFp4ToF16 = _fp4ToF16(selLaneNib);

    // Pack quantized f16(regA) into lane wdata[5:4] of regRes
    final packLane = wdata.slice(5, 4);
    final resPackF16 = [
      mux(packLane.eq(Const(3, width: 2)), quantNib, regRes.slice(15, 12)),
      mux(packLane.eq(Const(2, width: 2)), quantNib, regRes.slice(11, 8)),
      mux(packLane.eq(Const(1, width: 2)), quantNib, regRes.slice(7, 4)),
      mux(packLane.eq(Const(0, width: 2)), quantNib, regRes.slice(3, 0)),
    ].swizzle();

    // =========================================================================
    // 2. Stage-2 IEEE-754 Binary16 RNE Adder for `DOT_ACC` (regAcc + dotTmpQ)
    // =========================================================================
    final accAddResult = _f16AddRne(regAcc, dotTmpQ);

    // =========================================================================
    // 3. Sequential State & MMIO Control
    // =========================================================================
    final cmd = wdata.slice(3, 0);
    final resetActive = ~rstN;
    Sequential(clk, reset: resetActive, resetValues: {
      regA: Const(0, width: 16),
      regB: Const(0, width: 16),
      regRes: Const(0, width: 16),
      regAcc: Const(0, width: 16),
      dotPendQ: Const(0, width: 1),
      dotTmpQ: Const(0, width: 16),
    }, [
      // Stage 2 completion of DOT_ACC
      If(dotPendQ, then: [
        regAcc < accAddResult,
        regRes < accAddResult,
        dotPendQ < 0,
      ]),

      // MMIO Writes
      If(wrEn, then: [
        If(isRegA, then: [regA < wdata]),
        If(isRegB, then: [regB < wdata]),
        If(isRegAcc, then: [
          regAcc < wdata,
          dotPendQ < 0,
        ]),
        If(isRegCmd, then: [
          Case(cmd, [
            CaseItem(Const(cmdAdd, width: 4), [regRes < resAdd, dotPendQ < 0]),
            CaseItem(Const(cmdSub, width: 4), [regRes < resSub, dotPendQ < 0]),
            CaseItem(Const(cmdMul, width: 4), [regRes < resMul, dotPendQ < 0]),
            CaseItem(Const(cmdMin, width: 4), [regRes < resMin, dotPendQ < 0]),
            CaseItem(Const(cmdMax, width: 4), [regRes < resMax, dotPendQ < 0]),
            CaseItem(Const(cmdAbs, width: 4), [regRes < resAbs, dotPendQ < 0]),
            CaseItem(Const(cmdNeg, width: 4), [regRes < resNeg, dotPendQ < 0]),
            CaseItem(Const(cmdDot, width: 4), [regRes < resDotF16, dotPendQ < 0]),
            CaseItem(Const(cmdDotAcc, width: 4), [
              dotTmpQ < resDotF16,
              dotPendQ < 1,
            ]),
            CaseItem(
                Const(cmdF16ToFp4, width: 4), [regRes < resF16ToFp4, dotPendQ < 0]),
            CaseItem(
                Const(cmdFp4ToF16, width: 4), [regRes < resFp4ToF16, dotPendQ < 0]),
            CaseItem(
                Const(cmdPackF16, width: 4), [regRes < resPackF16, dotPendQ < 0]),
            CaseItem(
                Const(cmdExtract, width: 4), [regRes < resExtract, dotPendQ < 0]),
          ]),
        ]),
      ]),
    ]);

    // Combinational MMIO Read Mux (same contract as MathAccelerator & Fpu16Accelerator)
    final statWord = [Const(0, width: 15), dotPendQ].swizzle();
    rdataOut <= mux(
      isRegA,
      regA,
      mux(
        isRegB,
        regB,
        mux(
          isRegCmd,
          statWord,
          mux(
            isRegRes,
            regRes,
            mux(isRegAcc, regAcc, Const(0, width: 16)),
          ),
        ),
      ),
    );
  }

  Logic get rdata => output('rdata');
  Logic get match => output('match');

  // ===========================================================================
  // Helpers: E2M1 Combinational Tables (Zero DSPs!)
  // ===========================================================================

  static Logic _lutTree(Logic sel, List<int> vals, int width) {
    assert(vals.length == (1 << sel.width));
    List<Logic> cur = [for (final v in vals) Const(v, width: width)];
    for (var bit = 0; bit < sel.width; bit++) {
      final next = <Logic>[];
      for (var i = 0; i < cur.length; i += 2) {
        next.add(mux(sel[bit], cur[i + 1], cur[i]));
      }
      cur = next;
    }
    return cur[0];
  }

  static Logic _decodeE2m1Mag2(Logic mag3) => _lutTree(mag3, e2m1Mag2Table, 4);

  static Logic _quantizeMag2Rne(Logic mag5) {
    final table = List<int>.generate(
      32,
      (i) => quantizeMag2Rne(i),
    );
    return _lutTree(mag5, table, 3);
  }

  static Logic _fp4AddSubLane(Logic a4, Logic b4, {required bool sub}) {
    final sa = a4[3];
    final sb = sub ? ~b4[3] : b4[3];
    final ma = _decodeE2m1Mag2(a4.slice(2, 0));
    final mb = _decodeE2m1Mag2(b4.slice(2, 0));
    final ma5 = [Const(0, width: 1), ma].swizzle();
    final mb5 = [Const(0, width: 1), mb].swizzle();

    final sameSign = sa.eq(sb);
    final sumMag = ma5 + mb5; // 0..24
    final aGtB = ma.gt(mb);
    final bGtA = mb.gt(ma);
    final diffMag = mux(aGtB, ma5 - mb5, mb5 - ma5);

    final resMag5 = mux(sameSign, sumMag, diffMag);
    final resSign = mux(
      sameSign,
      sa,
      mux(aGtB, sa, mux(bGtA, sb, Const(0, width: 1))),
    );
    return [resSign, _quantizeMag2Rne(resMag5)].swizzle();
  }

  static Logic _fp4MulLane(Logic a4, Logic b4) {
    final resSign = a4[3] ^ b4[3];
    final idx6 = [a4.slice(2, 0), b4.slice(2, 0)].swizzle();
    final table = List<int>.generate(64, (idx) {
      final ma = e2m1Mag2Table[(idx >> 3) & 7];
      final mb = e2m1Mag2Table[idx & 7];
      return quantizeMag4Rne(ma * mb);
    });
    return [resSign, _lutTree(idx6, table, 3)].swizzle();
  }

  static Logic _fp4MinMaxLane(Logic a4, Logic b4, {required bool isMax}) {
    final sa = a4[3];
    final sb = b4[3];
    final ma = a4.slice(2, 0);
    final mb = b4.slice(2, 0);
    // Strict total order where -0.0 < +0.0 (matching IEEE-754 minNum/maxNum)
    final aLtB = (sa & (~sb)) |
        ((~sa) & (~sb) & ma.lt(mb)) |
        (sa & sb & ma.gt(mb));
    return isMax ? mux(aLtB, b4, a4) : mux(aLtB, a4, b4);
  }

  static Logic _fp4ProdSigned11(Logic a4, Logic b4) {
    final prodSign = a4[3] ^ b4[3];
    final idx6 = [a4.slice(2, 0), b4.slice(2, 0)].swizzle();
    final magTable = List<int>.generate(64, (idx) {
      final ma = e2m1Mag2Table[(idx >> 3) & 7];
      final mb = e2m1Mag2Table[idx & 7];
      return ma * mb; // 0..144 (fits in 8 bits)
    });
    final mag8 = _lutTree(idx6, magTable, 8);
    final pos11 = [Const(0, width: 3), mag8].swizzle();
    final neg11 = (~pos11) + Const(1, width: 11);
    return mux(prodSign, neg11, pos11);
  }

  static Logic _fp4ToF16(Logic a4) {
    final posF16 = _lutTree(a4.slice(2, 0), e2m1F16PosTable, 16);
    return [a4[3], posF16.slice(14, 0)].swizzle();
  }

  static Logic _f16ToFp4(Logic f16) {
    final sign = f16[15];
    final abs15 = f16.slice(14, 0);
    final isNan = abs15.gt(Const(0x7C00, width: 15));
    // Exact RNE thresholds for E2M1 {0, 0.5, 1, 1.5, 2, 3, 4, 6}:
    //   0.25=0x3400 (even 0), 0.75=0x3A00 (even 2), 1.25=0x3D00 (even 2),
    //   1.75=0x3F00 (even 4), 2.50=0x4100 (even 4), 3.50=0x4300 (even 6),
    //   5.00=0x4500 (even 6).
    final mag3 = mux(
      abs15.lte(Const(0x3400, width: 15)),
      Const(0, width: 3),
      mux(
        abs15.lt(Const(0x3A00, width: 15)),
        Const(1, width: 3),
        mux(
          abs15.lte(Const(0x3D00, width: 15)),
          Const(2, width: 3),
          mux(
            abs15.lt(Const(0x3F00, width: 15)),
            Const(3, width: 3),
            mux(
              abs15.lte(Const(0x4100, width: 15)),
              Const(4, width: 3),
              mux(
                abs15.lt(Const(0x4300, width: 15)),
                Const(5, width: 3),
                mux(
                  abs15.lte(Const(0x4500, width: 15)),
                  Const(6, width: 3),
                  Const(7, width: 3),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return mux(isNan, Const(0, width: 4), [sign, mag3].swizzle());
  }

  /// Exact conversion of 11-bit signed quarter-integer (`[-576, +576]`) to
  /// IEEE-754 binary16 (100% lossless — zero rounding error!).
  static Logic _dot4Signed11ToF16(Logic dot11) {
    final sign = dot11[10];
    final neg11 = (~dot11) + Const(1, width: 11);
    final abs10 = mux(sign, neg11, dot11).slice(9, 0); // 0..576

    // Priority encoder for MSB position k in 9..0 -> exp = 13 + k, frac = (abs << (10-k))[9:0]
    Logic result = Const(0, width: 16); // abs10 == 0 -> +0.0
    for (var k = 0; k <= 9; k++) {
      final expVal = 13 + k; // k=0 (0.25=2^-2) -> 13; k=9 (128=2^7) -> 22
      final Logic frac10;
      if (k == 0) {
        frac10 = Const(0, width: 10);
      } else {
        // Lower k bits of abs10 left-aligned into 10-bit fraction
        final loBits = abs10.slice(k - 1, 0);
        final pad = 10 - k;
        frac10 = pad == 0
            ? loBits
            : [loBits, Const(0, width: pad)].swizzle();
      }
      final cand = [sign, Const(expVal, width: 5), frac10].swizzle();
      result = mux(abs10[k], cand, result);
    }
    return result;
  }

  // ===========================================================================
  // Pure Combinational IEEE-754 Binary16 RNE Adder (Stage 2 of DOT_ACC)
  // ===========================================================================
  static Logic _f16AddRne(Logic a, Logic b) {
    final sa = a[15];
    final sb = b[15];
    final ea = a.slice(14, 10);
    final eb = b.slice(14, 10);
    final fa = a.slice(9, 0);
    final fb = b.slice(9, 0);

    final aExpAll1 = ea.eq(Const(31, width: 5));
    final bExpAll1 = eb.eq(Const(31, width: 5));
    final aExpZero = ea.eq(Const(0, width: 5));
    final bExpZero = eb.eq(Const(0, width: 5));
    final aFracZero = fa.eq(Const(0, width: 10));
    final bFracZero = fb.eq(Const(0, width: 10));

    final aIsNan = aExpAll1 & (~aFracZero);
    final bIsNan = bExpAll1 & (~bFracZero);
    final aIsInf = aExpAll1 & aFracZero;
    final bIsInf = bExpAll1 & bFracZero;
    final aIsZero = aExpZero & aFracZero;
    final bIsZero = bExpZero & bFracZero;

    // Effective unbiased-offset exponents (subnormals have effective exp = 1)
    final effEa = mux(aExpZero, Const(1, width: 5), ea);
    final effEb = mux(bExpZero, Const(1, width: 5), eb);
    final sigA11 = [~aExpZero, fa].swizzle();
    final sigB11 = [~bExpZero, fb].swizzle();

    // Order so big >= small by magnitude (compare {effE, sig})
    final magA = [effEa, sigA11].swizzle();
    final magB = [effEb, sigB11].swizzle();
    final bLarger = magB.gt(magA);

    final bigS = mux(bLarger, sb, sa);
    final bigE = mux(bLarger, effEb, effEa);
    final smlE = mux(bLarger, effEa, effEb);
    final bigSig11 = mux(bLarger, sigB11, sigA11);
    final smlSig11 = mux(bLarger, sigA11, sigB11);

    final expDiff = bigE - smlE; // 0..30 (5-bit unsigned)
    final effSub = sa ^ sb;

    // Align smaller significand with 3 extra bits: {sig[10:0], G, R, S} = 14 bits
    // Shift by expDiff (capped at 14; bits shifted off OR'd into sticky bit S)
    final big14 = [bigSig11, Const(0, width: 3)].swizzle();
    final smlExt14 = [smlSig11, Const(0, width: 3)].swizzle();

    Logic shifted14 = Const(0, width: 14);
    Logic stickyBit = smlSig11.or(); // for shift >= 14, any 1 bit becomes sticky
    for (var sh = 13; sh >= 0; sh--) {
      final matchSh = expDiff.eq(Const(sh, width: 5));
      final Logic sVal;
      final Logic sStky;
      if (sh == 0) {
        sVal = smlExt14;
        sStky = Const(0, width: 1);
      } else {
        sVal = [Const(0, width: sh), smlExt14.slice(13, sh)].swizzle();
        sStky = smlExt14.slice(sh - 1, 0).or();
      }
      shifted14 = mux(matchSh, sVal, shifted14);
      stickyBit = mux(matchSh, sStky, stickyBit);
    }
    final alignedSml14 = [shifted14.slice(13, 1), shifted14[0] | stickyBit].swizzle();

    // 15-bit add/sub
    final big15 = [Const(0, width: 1), big14].swizzle();
    final sml15 = [Const(0, width: 1), alignedSml14].swizzle();
    final sum15 = mux(effSub, big15 - sml15, big15 + sml15);

    // Leading-one detection on sum15[14:0] (bit 14 = carry out, bit 13 = normal 1.x)
    final isExactZero = sum15.eq(Const(0, width: 15));
    // Find highest set bit pos in 0..14
    Logic msbPos = Const(0, width: 4);
    for (var i = 0; i <= 14; i++) {
      msbPos = mux(sum15[i], Const(i, width: 4), msbPos);
    }

    // Two cases:
    //  1) Carry out (sum15[14] == 1): shift right by 1, exp = bigE + 1
    //  2) No carry (msbPos <= 13): need left shift by (13 - msbPos),
    //     clamped to (bigE - 1) so subnormals keep exp = 0!
    final carryOut = sum15[14];
    final needLsh = Const(13, width: 4) - msbPos; // 0..13
    final bigEMinus1 = [Const(0, width: 1), bigE].swizzle() - Const(1, width: 6); // 0..29
    final needLsh6 = [Const(0, width: 2), needLsh].swizzle();
    final canNorm = (~carryOut) & bigEMinus1.gte(needLsh6);

    // Actual left shift amount when !carryOut: min(needLsh, bigE - 1) (fits in 4 bits: 0..13)
    final actLsh = mux(canNorm, needLsh, bigEMinus1.slice(3, 0));

    // Left-shift sum15[13:0] by actLsh (0..13)
    Logic lsh14 = sum15.slice(13, 0);
    for (var sh = 1; sh <= 13; sh++) {
      final shifted = [sum15.slice(13 - sh, 0), Const(0, width: sh)].swizzle();
      lsh14 = mux(actLsh.eq(Const(sh, width: 4)), shifted, lsh14);
    }

    // Right-shift-by-1 for carryOut: preserve sticky bit in bit 0
    final rsh14 = [sum15.slice(14, 2), sum15[1] | sum15[0]].swizzle();

    final norm14 = mux(carryOut, rsh14, lsh14);
    final exp6Carry = [Const(0, width: 1), bigE].swizzle() + Const(1, width: 6);
    final exp6Norm = [Const(0, width: 1), bigE].swizzle() - needLsh6;
    // If result is subnormal (!carryOut && !canNorm), exponent is 0 (unless
    // norm14[13] == 1, which happens when bigE==1 and two subnormals summed >= 1.0!)
    final subCarryToNorm = (~carryOut) & (~canNorm) & norm14[13];
    final preExp6 = mux(
      carryOut,
      exp6Carry,
      mux(
        canNorm,
        exp6Norm,
        mux(subCarryToNorm, Const(1, width: 6), Const(0, width: 6)),
      ),
    );

    // Round-to-Nearest-Even (RNE) on norm14 = {sig[10:0] @ [13:3], G @ [2], R @ [1], S @ [0]}
    final sigPre11 = norm14.slice(13, 3);
    final gBit = norm14[2];
    final rBit = norm14[1];
    final sBit = norm14[0];
    final lsbBit = sigPre11[0];
    final roundUp = gBit & (rBit | sBit | lsbBit);

    final sigRnd12 = [Const(0, width: 1), sigPre11].swizzle() +
        [Const(0, width: 11), roundUp].swizzle();
    final rndCarry = sigRnd12[11];
    // Subnormal rounding up to smallest normal (0x0400 -> exp=1, frac=0)
    final subRndToNorm = preExp6.eq(Const(0, width: 6)) & sigRnd12[10];
    final finExp6 = mux(
      rndCarry | subRndToNorm,
      preExp6 + Const(1, width: 6),
      preExp6,
    );
    final finFrac10 = mux(rndCarry, Const(0, width: 10), sigRnd12.slice(9, 0));

    final overflow = finExp6.gte(Const(31, width: 6));
    final normalF16 = mux(
      overflow,
      [bigS, Const(0x7C00, width: 15)].swizzle(), // ±Inf
      [bigS, finExp6.slice(4, 0), finFrac10].swizzle(),
    );

    // Exact IEEE-754 special cases
    final bothInfDiffSign = aIsInf & bIsInf & (sa ^ sb);
    final resIsNan = aIsNan | bIsNan | bothInfDiffSign;
    final resIsInf = (aIsInf | bIsInf) & (~resIsNan);
    final infSign = mux(aIsInf, sa, sb);
    final bothNegZero = aIsZero & bIsZero & sa & sb;

    return mux(
      resIsNan,
      Const(qNaN, width: 16),
      mux(
        resIsInf,
        [infSign, Const(0x7C00, width: 15)].swizzle(),
        mux(
          isExactZero,
          [bothNegZero, Const(0, width: 15)].swizzle(),
          normalF16,
        ),
      ),
    );
  }
}
