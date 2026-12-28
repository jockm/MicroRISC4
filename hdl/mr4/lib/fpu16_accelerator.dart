// ==============================================================================
// FILE: hdl/mr4/lib/fpu16_accelerator.dart
// Compact Optional IEEE-754-2008 Binary16 (fp16) Floating-Point Coprocessor
// MMIO Range: 0x0030 - 0x0034 (CPU_CAPS.b4 = 0x0010, OFF by default)
//
// Zero DSPs (iterative shift-add multiply, restoring divide, digit-by-digit
// sqrt) sharing a unified normalize + Round-to-Nearest-Even (RNE) engine so
// Fmax impact on CpuCore is zero and FPGA/ASIC footprint stays minimal.
// ==============================================================================

import 'package:rohd/rohd.dart';

/// Optional per-core IEEE-754 binary16 (fp16) Coprocessor (`0x0030`–`0x0034`):
///   `0x0030 FPU_A`        (R/W): Operand A (fp16 or 16-bit int for ITOF/UTOF)
///   `0x0031 FPU_B`        (R/W): Operand B (fp16)
///   `0x0032 FPU_CMD_STAT` (R/W):
///       Write: trigger opcode `wdata[3:0]` (if `wdata[15]==1`, also clears sticky flags)
///       Read : `{10'b0, flags[4:0], busy}` where `flags = {NV, DZ, OF, UF, NX}`
///   `0x0033 FPU_RES`      (R)  : 16-bit result (fp16, int16/uint16, or FCMP mask)
///   `0x0034 FPU_FLAGS`    (R/W): Sticky IEEE-754 flags `{11'b0, NV, DZ, OF, UF, NX}`
///
/// Supported Opcodes (`FPU_CMD_STAT[3:0]`):
///   `0x0 FADD`  : A + B (IEEE-754 binary16, RNE)
///   `0x1 FSUB`  : A - B (IEEE-754 binary16, RNE)
///   `0x2 FMUL`  : A * B (iterative 11-bit shift-add, RNE)
///   `0x3 FDIV`  : A / B (iterative 13-bit restoring divider, RNE)
///   `0x4 FSQRT` : sqrt(A) (iterative digit-by-digit sqrt, RNE)
///   `0x5 ITOF`  : int16(A)  -> fp16 (RNE)
///   `0x6 UTOF`  : uint16(A) -> fp16 (RNE)
///   `0x7 FTOI`  : fp16(A)   -> int16 (trunc toward 0, saturating)
///   `0x8 FTOU`  : fp16(A)   -> uint16 (trunc toward 0, saturating)
///   `0x9 FCMP`  : `{12'b0, unordered, gt, eq, lt}` (1 cycle)
///   `0xA FABS`  : `|A|` (1 cycle)
///   `0xB FNEG`  : `-A`  (1 cycle)
///   `0xC FMIN`  : `minNum(A, B)` (1 cycle)
///   `0xD FMAX`  : `maxNum(A, B)` (1 cycle)
///   `0xE FMAC`  : `RES = RES + A * B` (multi-cycle MUL -> ADD into `resQ`)
///   `0xF FSAT`  : symmetric clamp `A` to `[-|B|, +|B|]` (`[-1.0, +1.0]` if `B==0`, 1 cycle)
///
/// Control bits in `FPU_CMD_STAT` write word:
///   `wdata[15]` : clear sticky flags before op
///   `wdata[14]` : `Q1.15` mode (ITOF: `int16/32768.0`, FTOI: `f16*32768.0` saturating)
class Fpu16Accelerator extends Module {
  final int baseAddr;

  // Opcodes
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
  static const int cmdFmac = 0xE;
  static const int cmdFsat = 0xF;
  static const int cmdQ15Bit = 1 << 14; // 0x4000: normalized Q1.15 <-> f16 mode

  // IEEE-754 sticky flag bits (in FPU_FLAGS[4:0] and FPU_CMD_STAT[5:1])
  static const int flagNx = 1 << 0; // Inexact
  static const int flagUf = 1 << 1; // Underflow
  static const int flagOf = 1 << 2; // Overflow
  static const int flagDz = 1 << 3; // Divide by zero
  static const int flagNv = 1 << 4; // Invalid operation

  static const int qNaN = 0x7E00;

  // Multi-cycle FSM states
  static const int _stIdle = 0;
  static const int _stPreNorm = 1;
  static const int _stAddAlign = 2;
  static const int _stAddSum = 3;
  static const int _stMulRun = 4;
  static const int _stDivInit = 5;
  static const int _stDivRun = 6;
  static const int _stSqrtInit = 7;
  static const int _stSqrtRun = 8;
  static const int _stItofNorm = 9;
  static const int _stFtoiShift = 10;
  static const int _stFtoiCommit = 11;
  static const int _stNorm = 12;
  static const int _stRound = 13;

  Fpu16Accelerator({
    required Logic clk,
    required Logic rstN,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    this.baseAddr = 0x0030,
    super.name = 'fpu16_accelerator',
  }) {
    assert((baseAddr & 0xF) == 0,
        'Fpu16Accelerator baseAddr must be 16-word aligned');

    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    final addr = addInput('port_b_addr', portBAddr, width: 16);
    final wdata = addInput('port_b_wdata', portBWdata, width: 16);
    final we = addInput('port_b_we', portBWe);
    final en = addInput('port_b_en', portBEn);

    final rdata = addOutput('rdata', width: 16);
    final busy = addOutput('busy');
    final match = addOutput('match');

    // Fast 2-LUT4 address decode (independent of portBEn so 2-cycle reads work cleanly)
    final isPage = addr.slice(15, 4).eq(Const(baseAddr >> 4, width: 12));
    final off = addr.slice(3, 0);
    match <= isPage & off.lte(Const(4, width: 4));

    // Architectural MMIO Registers
    final opAQ = Logic(name: 'op_a_q', width: 16);
    final opBQ = Logic(name: 'op_b_q', width: 16);
    final resQ = Logic(name: 'res_q', width: 16);
    final flagsQ = Logic(name: 'flags_q', width: 5); // {NV, DZ, OF, UF, NX}

    // Multi-Cycle FSM & Shared Datapath Registers
    final stateQ = Logic(name: 'state_q', width: 4);
    final busyQ = Logic(name: 'busy_q');
    final cmdQ = Logic(name: 'cmd_q', width: 4);
    final q15ModeQ = Logic(name: 'q15_mode_q');
    final fmacQ = Logic(name: 'fmac_q');

    // Unpacked operand registers (signed 8-bit biased exp, 11-bit significand)
    final aSignQ = Logic(name: 'a_sign_q');
    final bSignQ = Logic(name: 'b_sign_q');
    final aExpQ = Logic(name: 'a_exp_q', width: 8);
    final bExpQ = Logic(name: 'b_exp_q', width: 8);
    final aSigQ = Logic(name: 'a_sig_q', width: 11);
    final bSigQ = Logic(name: 'b_sig_q', width: 11);

    // Canonical normalize/round registers:
    //   rSigQ[14:0] = {carry(14), unit(13), frac[9:0](12:3), G(2), R(1), S(0)}
    final rSignQ = Logic(name: 'r_sign_q');
    final rExpQ = Logic(name: 'r_exp_q', width: 8);
    final rSigQ = Logic(name: 'r_sig_q', width: 15);

    // Shared iterative compute registers (ADD align / MUL / DIV / SQRT / ITOF)
    final iterCntQ = Logic(name: 'iter_cnt_q', width: 4);
    final accQ = Logic(name: 'acc_q', width: 26); // ADD bigExt[14:0], MUL prod[21:0], SQRT rad[25:0], ITOF mag[15:0]
    final auxQ = Logic(name: 'aux_q', width: 15); // ADD smlAligned[14:0] / DIV rem[11:0] / SQRT rem[14:0]
    final shiftQ = Logic(name: 'shift_q', width: 14); // MUL bShift[10:0] / DIV quot[12:0] / SQRT root[13:0]
    final addEffSubQ = Logic(name: 'add_eff_sub_q');

    busy <= busyQ;

    // =========================================================================
    // Operand Unpacking & Special-Value Classification (from opAQ / opBQ)
    // =========================================================================
    final aSign = opAQ[15];
    final aExpRaw = opAQ.slice(14, 10);
    final aFrac = opAQ.slice(9, 0);
    final aExpZero = aExpRaw.eq(Const(0, width: 5));
    final aExpAll1 = aExpRaw.eq(Const(31, width: 5));
    final aFracZero = aFrac.eq(Const(0, width: 10));
    final aIsZero = aExpZero & aFracZero;
    final aIsInf = aExpAll1 & aFracZero;
    final aIsNaN = aExpAll1 & (~aFracZero);
    final aIsSNaN = aIsNaN & (~aFrac[9]);
    final aSigInit = [~aExpZero, aFrac].swizzle(); // 11-bit
    final aExpInit = [
      Const(0, width: 3),
      mux(aExpZero, Const(1, width: 5), aExpRaw),
    ].swizzle(); // 8-bit biased exp (subnormal = 1)

    final cmdIn = wdata.slice(3, 0);
    final isSubCmd = cmdIn.eq(Const(cmdFsub, width: 4));
    final bSignRaw = opBQ[15];
    final bSignEff = bSignRaw ^ isSubCmd;
    final bExpRaw = opBQ.slice(14, 10);
    final bFrac = opBQ.slice(9, 0);
    final bExpZero = bExpRaw.eq(Const(0, width: 5));
    final bExpAll1 = bExpRaw.eq(Const(31, width: 5));
    final bFracZero = bFrac.eq(Const(0, width: 10));
    final bIsZero = bExpZero & bFracZero;
    final bIsInf = bExpAll1 & bFracZero;
    final bIsNaN = bExpAll1 & (~bFracZero);
    final bIsSNaN = bIsNaN & (~bFrac[9]);
    final bSigInit = [~bExpZero, bFrac].swizzle(); // 11-bit
    final bExpInit = [
      Const(0, width: 3),
      mux(bExpZero, Const(1, width: 5), bExpRaw),
    ].swizzle();

    // =========================================================================
    // 1-Cycle Ops: FCMP, FABS, FNEG, FMIN, FMAX
    // =========================================================================
    final anyNaN = aIsNaN | bIsNaN;
    final bothZero = aIsZero & bIsZero;
    final aMag15 = opAQ.slice(14, 0);
    final bMag15 = opBQ.slice(14, 0);
    final aMagLtB = aMag15.lt(bMag15);
    final aMagGtB = aMag15.gt(bMag15);
    final cmpEq = (~anyNaN) & (bothZero | opAQ.eq(opBQ));
    final cmpLt = (~anyNaN) &
        (~bothZero) &
        ((aSign & (~bSignRaw)) |
            ((~aSign) & (~bSignRaw) & aMagLtB) |
            (aSign & bSignRaw & aMagGtB));
    final cmpGt = (~anyNaN) & (~cmpEq) & (~cmpLt);
    final fcmpRes = [Const(0, width: 12), anyNaN, cmpGt, cmpEq, cmpLt].swizzle();

    final fminZero = mux<Logic>(aSign | bSignRaw, Const(0x8000, width: 16), Const(0, width: 16));
    final fmaxZero = mux<Logic>(aSign & bSignRaw, Const(0x8000, width: 16), Const(0, width: 16));
    final fminRes = mux(
      aIsNaN & bIsNaN,
      Const(qNaN, width: 16),
      mux(
        aIsNaN,
        opBQ,
        mux(bIsNaN, opAQ, mux(bothZero, fminZero, mux(cmpLt, opAQ, opBQ))),
      ),
    );
    final fmaxRes = mux(
      aIsNaN & bIsNaN,
      Const(qNaN, width: 16),
      mux(
        aIsNaN,
        opBQ,
        mux(bIsNaN, opAQ, mux(bothZero, fmaxZero, mux(cmpGt, opAQ, opBQ))),
      ),
    );

    // =========================================================================
    // FADD / FSUB Datapath (executed in _stAdd on registered unpacked operands)
    // =========================================================================
    final aExpGtB = aExpQ.gt(bExpQ);
    final aExpEqB = aExpQ.eq(bExpQ);
    final aSigGeB = aSigQ.gte(bSigQ);
    final aGeB = aExpGtB | (aExpEqB & aSigGeB);
    final bigSign = mux(aGeB, aSignQ, bSignQ);
    final bigExp = mux(aGeB, aExpQ, bExpQ);
    final bigSig11 = mux(aGeB, aSigQ, bSigQ);
    final smlExp = mux(aGeB, bExpQ, aExpQ);
    final smlSig11 = mux(aGeB, bSigQ, aSigQ);
    final addEffSub = aSignQ ^ bSignQ;
    final expDiff8 = bigExp - smlExp;
    final diffGe15 = expDiff8.gte(Const(15, width: 8));
    final sh4 = expDiff8.slice(3, 0);

    // 15-bit alignment shifter with exact sticky-bit preservation
    Logic shiftRightSticky15(Logic v, int amt, Logic sel) {
      final lost = v.slice(amt - 1, 0).or();
      final shifted = [
        Const(0, width: amt),
        v.slice(14, amt + 1),
        v[amt] | lost,
      ].swizzle();
      return mux(sel, shifted, v);
    }

    final bigExt15 = [Const(0, width: 1), bigSig11, Const(0, width: 3)].swizzle();
    var smlExt15 = [Const(0, width: 1), smlSig11, Const(0, width: 3)].swizzle();
    smlExt15 = shiftRightSticky15(smlExt15, 1, sh4[0]);
    smlExt15 = shiftRightSticky15(smlExt15, 2, sh4[1]);
    smlExt15 = shiftRightSticky15(smlExt15, 4, sh4[2]);
    smlExt15 = shiftRightSticky15(smlExt15, 8, sh4[3]);
    final smlNonZero = ~smlSig11.eq(Const(0, width: 11));
    final smlAligned15 = mux(
      diffGe15,
      [Const(0, width: 14), smlNonZero].swizzle(),
      smlExt15,
    );
    // Stage 2 of FADD/FSUB (_stAddSum): pure-FF 15-bit add/sub into rSigQ!
    final addBigQ15 = accQ.slice(14, 0);
    final addSum15 = addBigQ15 + auxQ;
    final addDiff15 = addBigQ15 - auxQ;
    final addRes15 = mux(addEffSubQ, addDiff15, addSum15);

    // =========================================================================
    // FMUL Iterative Step (11 cycles, 22-bit accumulator in accQ[21:0], 0 DSPs!)
    //   accQ[21:11] accumulates partial sum; shifts right by 1 each cycle.
    // =========================================================================
    final mulSum12 = [Const(0, width: 1), accQ.slice(21, 11)].swizzle() +
        mux(shiftQ[0], [Const(0, width: 1), aSigQ].swizzle(), Const(0, width: 12));
    final mulNextAcc22 = [mulSum12, accQ.slice(10, 1)].swizzle();
    final mulSticky = mulNextAcc22.slice(7, 0).or();
    final mulPacked15 = [mulNextAcc22.slice(21, 8), mulSticky].swizzle();

    // =========================================================================
    // FDIV Iterative Step (13 cycles restoring divider -> 13-bit quot + rem!=0)
    //   auxQ[11:0] holds current 12-bit remainder; shiftQ[12:0] holds quotient.
    // =========================================================================
    final divRem12 = auxQ.slice(11, 0);
    final divDen12 = [Const(0, width: 1), bSigQ].swizzle();
    final divDiff13 =
        [Const(0, width: 1), divRem12].swizzle() -
        [Const(0, width: 1), divDen12].swizzle();
    final divGe = ~divDiff13[12];
    final divSub12 = mux(divGe, divDiff13.slice(11, 0), divRem12);
    final divNextRem12 = [divSub12.slice(10, 0), Const(0, width: 1)].swizzle();
    final divNextQuot13 = [shiftQ.slice(11, 0), divGe].swizzle();
    final divSticky = ~divSub12.eq(Const(0, width: 12));
    final divPacked15 = [Const(0, width: 1), divNextQuot13, divSticky].swizzle();

    // =========================================================================
    // FSQRT Iterative Step (13 cycles digit-by-digit binary sqrt)
    //   accQ[25:0] shifts left 2 bits/cycle; auxQ[14:0] = rem; shiftQ[13:0] = root
    // =========================================================================
    final sqrtRemCand15 = [auxQ.slice(12, 0), accQ.slice(25, 24)].swizzle();
    final sqrtTrial15 = [shiftQ.slice(12, 0), Const(1, width: 2)].swizzle();
    final sqrtDiff16 =
        [Const(0, width: 1), sqrtRemCand15].swizzle() -
        [Const(0, width: 1), sqrtTrial15].swizzle();
    final sqrtGe = ~sqrtDiff16[15];
    final sqrtNextRem15 = mux(sqrtGe, sqrtDiff16.slice(14, 0), sqrtRemCand15);
    final sqrtNextRoot13 = [shiftQ.slice(11, 0), sqrtGe].swizzle();
    final sqrtSticky = ~sqrtNextRem15.eq(Const(0, width: 15));
    final sqrtPacked15 = [Const(0, width: 1), sqrtNextRoot13, sqrtSticky].swizzle();

    // =========================================================================
    // FTOI / FTOU Conversion Datapath (executed in _stFtoi)
    // =========================================================================
    final ftoiSigned = cmdQ.eq(Const(cmdFtoi, width: 4));
    final ftoiQ15Active = ftoiSigned & q15ModeQ;
    final ftoiExpEff6 = [Const(0, width: 1), aExpRaw].swizzle() +
        mux<Logic>(ftoiQ15Active, Const(15, width: 6), Const(0, width: 6));
    final ftoiExpLt15 = ftoiExpEff6.lt(Const(15, width: 6));
    final ftoiOverflowQ15 = ftoiQ15Active & ftoiExpEff6.gte(Const(30, width: 6));
    final ftoiUnbExp = ftoiExpEff6.slice(4, 0) - Const(15, width: 5); // 0..15 when exp in 15..30
    final ftoiShiftLeft = ftoiUnbExp.gte(Const(10, width: 5));
    final ftoiShlAmt = (ftoiUnbExp - Const(10, width: 5)).slice(2, 0); // 0..5
    final ftoiShrAmt = (Const(10, width: 5) - ftoiUnbExp).slice(3, 0); // 1..10
    final ftoiSig16 = [Const(0, width: 5), Const(1, width: 1), aFrac].swizzle();
    final ftoiMagShl = ftoiSig16 << ftoiShlAmt;
    final ftoiMagShr = ftoiSig16 >>> ftoiShrAmt;
    // Detect lost fractional bits when shifting right (e < 10)
    final ftoiMaskShr = (Const(1, width: 16) << ftoiShrAmt) - Const(1, width: 16);
    final ftoiLostBits = (~ftoiShiftLeft) & (~(ftoiSig16 & ftoiMaskShr).eq(Const(0, width: 16)));
    final ftoiMag16 = mux(ftoiShiftLeft, ftoiMagShl, ftoiMagShr);
    final ftoiMagQ16 = accQ.slice(15, 0);
    final ftoiNegMagQ16 = Const(0, width: 16) - ftoiMagQ16;
    final ftoiSmallNonZero = ~aIsZero;

    // 1-cycle symmetric clamp (FSAT: clamp A to [-|B|, +|B|], or [-1.0, +1.0] if B==0)
    final fsatLimMag = mux<Logic>(bIsZero, Const(0x3C00, width: 15), opBQ.slice(14, 0));
    final fsatClamped = mux<Logic>(
      opAQ.slice(14, 0).gt(fsatLimMag),
      [opAQ[15], fsatLimMag].swizzle(),
      opAQ,
    );
    final fsatRes = mux<Logic>(aIsNaN | bIsNaN, Const(qNaN, width: 16), fsatClamped);

    // =========================================================================
    // Shared Normalize & Round-to-Nearest-Even (RNE) Stage (_stNorm / _stRound)
    // =========================================================================
    final rSigZero = rSigQ.eq(Const(0, width: 15));
    final rExpLeZero = rExpQ[7] | rExpQ.eq(Const(0, width: 8));
    // Signed check: rExpQ < -14 (in 8-bit 2's complement: negative & < 0xF2 = 242)
    final rExpLtNeg14 = rExpQ[7] & rExpQ.lt(Const(242, width: 8));
    final rExpGtOne = (~rExpQ[7]) & rExpQ.gt(Const(1, width: 8));
    final rSigShr1 = [
      Const(0, width: 1),
      rSigQ.slice(14, 2),
      rSigQ[1] | rSigQ[0],
    ].swizzle();
    final rSigShl1 = [rSigQ.slice(13, 0), Const(0, width: 1)].swizzle();

    // RNE rounding logic (used in _stRound)
    final rndUnit = rSigQ[13];
    final rndFrac = rSigQ.slice(12, 3);
    final rndG = rSigQ[2];
    final rndR = rSigQ[1];
    final rndS = rSigQ[0];
    final rndInexact = rndG | rndR | rndS;
    final rndUp = rndG & (rndR | rndS | rndFrac[0]);
    final rndSum12 = [Const(0, width: 1), rndUnit, rndFrac].swizzle() +
        [Const(0, width: 11), rndUp].swizzle();
    final rndCarry = rndSum12[11];
    final rndExpInc = rExpQ + Const(1, width: 8);
    final rndExpCand = mux(rndCarry, rndExpInc, rExpQ);
    final rndIsSubnorm = (~rndCarry) & rExpQ.eq(Const(1, width: 8)) & (~rndSum12[10]);
    final rndFinalFrac = mux(rndCarry, rndSum12.slice(10, 1), rndSum12.slice(9, 0));
    final rndOverflow = (~rndExpCand[7]) & rndExpCand.gte(Const(31, width: 8));
    final rndPacked = mux(
      rndOverflow,
      [rSignQ, Const(31, width: 5), Const(0, width: 10)].swizzle(),
      mux(
        rndIsSubnorm,
        [rSignQ, Const(0, width: 5), rndFinalFrac].swizzle(),
        [rSignQ, rndExpCand.slice(4, 0), rndFinalFrac].swizzle(),
      ),
    );
    final rndFlagOf = rndOverflow;
    final rndFlagUf = (~rndOverflow) & rndIsSubnorm & rndInexact;
    final rndFlagNx = rndOverflow | rndInexact;

    // Helpers for ITOF / UTOF magnitude
    final itofSigned = cmdIn.eq(Const(cmdItof, width: 4));
    final itofSign = itofSigned & opAQ[15];
    final itofMag16 = mux(itofSign, Const(0, width: 16) - opAQ, opAQ);

    // Helpers for Pre-Norm (FMUL / FDIV / FSQRT need normalized 11-bit significands)
    final aNeedsPreNorm = ~aSigQ[10];
    final bNeedsPreNorm = (~cmdQ.eq(Const(cmdFsqrt, width: 4))) & (~bSigQ[10]);

    // Helpers for FSQRT initial setup after pre-norm
    // Unbiased exp = aExpQ - 15 (signed 8-bit).
    // Even unbiased exp <=> aExpQ[0] == 1; odd <=> aExpQ[0] == 0.
    final sqrtUnbExp8 = aExpQ - Const(15, width: 8);
    final sqrtHalfExp8 = [sqrtUnbExp8[7], sqrtUnbExp8.slice(7, 1)].swizzle(); // ASR 1
    final sqrtResExp8 = sqrtHalfExp8 + Const(15, width: 8);
    final sqrtOdd = ~aExpQ[0];
    final sqrtRad26 = mux(
      sqrtOdd,
      [aSigQ, Const(0, width: 15)].swizzle(), // (aSig << 1) << 14
      [Const(0, width: 1), aSigQ, Const(0, width: 14)].swizzle(), // aSig << 14
    );

    final wrValid = en & we & isPage;
    final cmdClearFlags = wdata[15];
    final cmdQ15Mode = wdata[14];
    final baseFlags = mux(cmdClearFlags, Const(0, width: 5), flagsQ);
    final statusWord = [Const(0, width: 10), flagsQ, busyQ].swizzle();

    // =========================================================================
    // Sequential FSM & MMIO Register Updates
    // =========================================================================
    Sequential(clk, reset: ~rstN, resetValues: {
      opAQ: Const(0, width: 16),
      opBQ: Const(0, width: 16),
      resQ: Const(0, width: 16),
      flagsQ: Const(0, width: 5),
      stateQ: Const(_stIdle, width: 4),
      busyQ: Const(0, width: 1),
      cmdQ: Const(0, width: 4),
      q15ModeQ: Const(0, width: 1),
      fmacQ: Const(0, width: 1),
      aSignQ: Const(0, width: 1),
      bSignQ: Const(0, width: 1),
      aExpQ: Const(0, width: 8),
      bExpQ: Const(0, width: 8),
      aSigQ: Const(0, width: 11),
      bSigQ: Const(0, width: 11),
      rSignQ: Const(0, width: 1),
      rExpQ: Const(0, width: 8),
      rSigQ: Const(0, width: 15),
      iterCntQ: Const(0, width: 4),
      accQ: Const(0, width: 26),
      auxQ: Const(0, width: 15),
      shiftQ: Const(0, width: 14),
      addEffSubQ: Const(0, width: 1),
    }, [
      // MMIO operand & flag writes
      If(wrValid, then: [
        Case(off, [
          CaseItem(Const(0, width: 4), [opAQ < wdata]),
          CaseItem(Const(1, width: 4), [opBQ < wdata]),
          CaseItem(Const(4, width: 4), [flagsQ < wdata.slice(4, 0)]),
        ]),
      ]),

      Case(stateQ, [
        // ---------------------------------------------------------------------
        // IDLE: decode command on write to FPU_CMD_STAT (offset 2)
        // ---------------------------------------------------------------------
        CaseItem(Const(_stIdle, width: 4), [
          If(busyQ & cmdQ.eq(Const(cmdFadd, width: 4)), then: [
            // Phase 2 of FMAC: opAQ holds product, opBQ holds previous resQ
            ..._startAddSub(
              aSign: aSign,
              bSignEff: bSignRaw,
              aIsNaN: aIsNaN,
              bIsNaN: bIsNaN,
              aIsSNaN: aIsSNaN,
              bIsSNaN: bIsSNaN,
              aIsInf: aIsInf,
              bIsInf: bIsInf,
              aIsZero: aIsZero,
              bIsZero: bIsZero,
              opAQ: opAQ,
              opBQ: opBQ,
              aExpInit: aExpInit,
              bExpInit: bExpInit,
              aSigInit: aSigInit,
              bSigInit: bSigInit,
              baseFlags: flagsQ,
              resQ: resQ,
              flagsQ: flagsQ,
              busyQ: busyQ,
              stateQ: stateQ,
              aSignQ: aSignQ,
              bSignQ: bSignQ,
              aExpQ: aExpQ,
              bExpQ: bExpQ,
              aSigQ: aSigQ,
              bSigQ: bSigQ,
            ),
          ], orElse: [
          If(wrValid & off.eq(Const(2, width: 4)), then: [
            cmdQ < cmdIn,
            q15ModeQ < cmdQ15Mode,
            fmacQ < Const(0, width: 1),
            flagsQ < baseFlags,
            Case(cmdIn, [
              // 0x0 FADD / 0x1 FSUB
              CaseItem(Const(cmdFadd, width: 4), [
                ..._startAddSub(
                  aSign: aSign,
                  bSignEff: bSignEff,
                  aIsNaN: aIsNaN,
                  bIsNaN: bIsNaN,
                  aIsSNaN: aIsSNaN,
                  bIsSNaN: bIsSNaN,
                  aIsInf: aIsInf,
                  bIsInf: bIsInf,
                  aIsZero: aIsZero,
                  bIsZero: bIsZero,
                  opAQ: opAQ,
                  opBQ: opBQ,
                  aExpInit: aExpInit,
                  bExpInit: bExpInit,
                  aSigInit: aSigInit,
                  bSigInit: bSigInit,
                  baseFlags: baseFlags,
                  resQ: resQ,
                  flagsQ: flagsQ,
                  busyQ: busyQ,
                  stateQ: stateQ,
                  aSignQ: aSignQ,
                  bSignQ: bSignQ,
                  aExpQ: aExpQ,
                  bExpQ: bExpQ,
                  aSigQ: aSigQ,
                  bSigQ: bSigQ,
                ),
              ]),
              CaseItem(Const(cmdFsub, width: 4), [
                ..._startAddSub(
                  aSign: aSign,
                  bSignEff: bSignEff,
                  aIsNaN: aIsNaN,
                  bIsNaN: bIsNaN,
                  aIsSNaN: aIsSNaN,
                  bIsSNaN: bIsSNaN,
                  aIsInf: aIsInf,
                  bIsInf: bIsInf,
                  aIsZero: aIsZero,
                  bIsZero: bIsZero,
                  opAQ: opAQ,
                  opBQ: opBQ,
                  aExpInit: aExpInit,
                  bExpInit: bExpInit,
                  aSigInit: aSigInit,
                  bSigInit: bSigInit,
                  baseFlags: baseFlags,
                  resQ: resQ,
                  flagsQ: flagsQ,
                  busyQ: busyQ,
                  stateQ: stateQ,
                  aSignQ: aSignQ,
                  bSignQ: bSignQ,
                  aExpQ: aExpQ,
                  bExpQ: bExpQ,
                  aSigQ: aSigQ,
                  bSigQ: bSigQ,
                ),
              ]),

              // 0x2 FMUL
              CaseItem(Const(cmdFmul, width: 4), [
                If(aIsNaN | bIsNaN, then: [
                  resQ < Const(qNaN, width: 16),
                  flagsQ <
                      (baseFlags |
                          mux<Logic>(aIsSNaN | bIsSNaN, Const(flagNv, width: 5),
                              Const(0, width: 5))),
                  busyQ < 0,
                ], orElse: [
                  If((aIsInf & bIsZero) | (bIsInf & aIsZero), then: [
                    // Inf * 0 -> qNaN + NV
                    resQ < Const(qNaN, width: 16),
                    flagsQ < (baseFlags | Const(flagNv, width: 5)),
                    busyQ < 0,
                  ], orElse: [
                    If(aIsInf | bIsInf, then: [
                      resQ < [aSign ^ bSignRaw, Const(31, width: 5), Const(0, width: 10)].swizzle(),
                      busyQ < 0,
                    ], orElse: [
                      If(aIsZero | bIsZero, then: [
                        resQ < [aSign ^ bSignRaw, Const(0, width: 15)].swizzle(),
                        busyQ < 0,
                      ], orElse: [
                        rSignQ < (aSign ^ bSignRaw),
                        aExpQ < aExpInit,
                        bExpQ < bExpInit,
                        aSigQ < aSigInit,
                        bSigQ < bSigInit,
                        busyQ < 1,
                        stateQ < Const(_stPreNorm, width: 4),
                      ]),
                    ]),
                  ]),
                ]),
              ]),

              // 0x3 FDIV
              CaseItem(Const(cmdFdiv, width: 4), [
                If(aIsNaN | bIsNaN, then: [
                  resQ < Const(qNaN, width: 16),
                  flagsQ <
                      (baseFlags |
                          mux<Logic>(aIsSNaN | bIsSNaN, Const(flagNv, width: 5),
                              Const(0, width: 5))),
                  busyQ < 0,
                ], orElse: [
                  If((aIsZero & bIsZero) | (aIsInf & bIsInf), then: [
                    // 0/0 or Inf/Inf -> qNaN + NV
                    resQ < Const(qNaN, width: 16),
                    flagsQ < (baseFlags | Const(flagNv, width: 5)),
                    busyQ < 0,
                  ], orElse: [
                    If(bIsZero, then: [
                      // finite/0 or Inf/0 -> +/-Inf (+ DZ for finite)
                      resQ < [aSign ^ bSignRaw, Const(31, width: 5), Const(0, width: 10)].swizzle(),
                      flagsQ <
                          (baseFlags |
                              mux<Logic>(aIsInf, Const(0, width: 5),
                                  Const(flagDz, width: 5))),
                      busyQ < 0,
                    ], orElse: [
                      If(aIsInf, then: [
                        resQ < [aSign ^ bSignRaw, Const(31, width: 5), Const(0, width: 10)].swizzle(),
                        busyQ < 0,
                      ], orElse: [
                        If(aIsZero | bIsInf, then: [
                          resQ < [aSign ^ bSignRaw, Const(0, width: 15)].swizzle(),
                          busyQ < 0,
                        ], orElse: [
                          rSignQ < (aSign ^ bSignRaw),
                          aExpQ < aExpInit,
                          bExpQ < bExpInit,
                          aSigQ < aSigInit,
                          bSigQ < bSigInit,
                          busyQ < 1,
                          stateQ < Const(_stPreNorm, width: 4),
                        ]),
                      ]),
                    ]),
                  ]),
                ]),
              ]),

              // 0x4 FSQRT
              CaseItem(Const(cmdFsqrt, width: 4), [
                If(aIsNaN, then: [
                  resQ < Const(qNaN, width: 16),
                  flagsQ <
                      (baseFlags |
                          mux<Logic>(aIsSNaN, Const(flagNv, width: 5),
                              Const(0, width: 5))),
                  busyQ < 0,
                ], orElse: [
                  If(aIsZero, then: [
                    // sqrt(+0)=+0, sqrt(-0)=-0
                    resQ < [aSign, Const(0, width: 15)].swizzle(),
                    busyQ < 0,
                  ], orElse: [
                    If(aSign, then: [
                      // sqrt(negative) -> qNaN + NV
                      resQ < Const(qNaN, width: 16),
                      flagsQ < (baseFlags | Const(flagNv, width: 5)),
                      busyQ < 0,
                    ], orElse: [
                      If(aIsInf, then: [
                        resQ < Const(0x7C00, width: 16),
                        busyQ < 0,
                      ], orElse: [
                        rSignQ < 0,
                        aExpQ < aExpInit,
                        aSigQ < aSigInit,
                        busyQ < 1,
                        stateQ < Const(_stPreNorm, width: 4),
                      ]),
                    ]),
                  ]),
                ]),
              ]),

              // 0x5 ITOF / 0x6 UTOF
              CaseItem(Const(cmdItof, width: 4), [
                If(opAQ.eq(Const(0, width: 16)), then: [
                  resQ < Const(0, width: 16),
                  busyQ < 0,
                ], orElse: [
                  rSignQ < itofSign,
                  rExpQ < mux<Logic>(cmdQ15Mode, Const(15, width: 8), Const(30, width: 8)),
                  accQ < [Const(0, width: 10), itofMag16].swizzle(),
                  busyQ < 1,
                  stateQ < Const(_stItofNorm, width: 4),
                ]),
              ]),
              CaseItem(Const(cmdUtof, width: 4), [
                If(opAQ.eq(Const(0, width: 16)), then: [
                  resQ < Const(0, width: 16),
                  busyQ < 0,
                ], orElse: [
                  rSignQ < 0,
                  rExpQ < Const(30, width: 8),
                  accQ < [Const(0, width: 10), opAQ].swizzle(),
                  busyQ < 1,
                  stateQ < Const(_stItofNorm, width: 4),
                ]),
              ]),

              // 0x7 FTOI / 0x8 FTOU
              CaseItem(Const(cmdFtoi, width: 4), [
                busyQ < 1,
                stateQ < Const(_stFtoiShift, width: 4),
              ]),
              CaseItem(Const(cmdFtou, width: 4), [
                busyQ < 1,
                stateQ < Const(_stFtoiShift, width: 4),
              ]),

              // 0x9..0xD: 1-Cycle Ops (FCMP, FABS, FNEG, FMIN, FMAX)
              CaseItem(Const(cmdFcmp, width: 4), [
                resQ < fcmpRes,
                flagsQ <
                    (baseFlags |
                        mux<Logic>(aIsSNaN | bIsSNaN, Const(flagNv, width: 5),
                            Const(0, width: 5))),
                busyQ < 0,
              ]),
              CaseItem(Const(cmdFabs, width: 4), [
                resQ < [Const(0, width: 1), opAQ.slice(14, 0)].swizzle(),
                busyQ < 0,
              ]),
              CaseItem(Const(cmdFneg, width: 4), [
                resQ < [~opAQ[15], opAQ.slice(14, 0)].swizzle(),
                busyQ < 0,
              ]),
              CaseItem(Const(cmdFmin, width: 4), [
                resQ < fminRes,
                flagsQ <
                    (baseFlags |
                        mux<Logic>(aIsSNaN | bIsSNaN, Const(flagNv, width: 5),
                            Const(0, width: 5))),
                busyQ < 0,
              ]),
              CaseItem(Const(cmdFmax, width: 4), [
                resQ < fmaxRes,
                flagsQ <
                    (baseFlags |
                        mux<Logic>(aIsSNaN | bIsSNaN, Const(flagNv, width: 5),
                            Const(0, width: 5))),
                busyQ < 0,
              ]),
              // 0xE FMAC: RES = RES + A * B (reuses FMUL + ADD via fmacQ)
              CaseItem(Const(cmdFmac, width: 4), [
                fmacQ < Const(1, width: 1),
                rSignQ < aSign ^ bSignRaw,
                aSignQ < aSign,
                bSignQ < bSignRaw,
                aExpQ < aExpInit,
                bExpQ < bExpInit,
                aSigQ < aSigInit,
                bSigQ < bSigInit,
                If(aIsNaN | bIsNaN, then: [
                  resQ < Const(qNaN, width: 16),
                  flagsQ < (baseFlags | mux<Logic>(aIsSNaN | bIsSNaN, Const(flagNv, width: 5), Const(0, width: 5))),
                  fmacQ < Const(0, width: 1),
                  busyQ < 0,
                ], orElse: [
                  If((aIsInf & bIsZero) | (aIsZero & bIsInf), then: [
                    resQ < Const(qNaN, width: 16),
                    flagsQ < (baseFlags | Const(flagNv, width: 5)),
                    fmacQ < Const(0, width: 1),
                    busyQ < 0,
                  ], orElse: [
                    If(aIsInf | bIsInf, then: [
                      resQ < [(aSign ^ bSignRaw), Const(0x7C00, width: 15)].swizzle(),
                      fmacQ < Const(0, width: 1),
                      busyQ < 0,
                    ], orElse: [
                      If(aIsZero | bIsZero, then: [
                        // 0 * B + RES = RES
                        fmacQ < Const(0, width: 1),
                        busyQ < 0,
                      ], orElse: [
                        busyQ < 1,
                        stateQ < Const(_stPreNorm, width: 4),
                      ]),
                    ]),
                  ]),
                ]),
              ]),
              // 0xF FSAT: symmetric clamp A to [-|B|, +|B|] (or [-1.0, +1.0] if B==0)
              CaseItem(Const(cmdFsat, width: 4), [
                resQ < fsatRes,
                flagsQ <
                    (baseFlags |
                        mux<Logic>(aIsSNaN | bIsSNaN, Const(flagNv, width: 5),
                            Const(0, width: 5))),
                busyQ < 0,
              ]),
            ]),
          ]),
          ]),
        ]),

        // ---------------------------------------------------------------------
        // PRE_NORM: normalize subnormal inputs for FMUL / FDIV / FSQRT (0 cycles
        // if normal; up to 10 cycles if subnormal), then dispatch to compute!
        // ---------------------------------------------------------------------
        CaseItem(Const(_stPreNorm, width: 4), [
          If(aNeedsPreNorm, then: [
            aSigQ < [aSigQ.slice(9, 0), Const(0, width: 1)].swizzle(),
            aExpQ < aExpQ - Const(1, width: 8),
          ], orElse: [
            If(bNeedsPreNorm, then: [
              bSigQ < [bSigQ.slice(9, 0), Const(0, width: 1)].swizzle(),
              bExpQ < bExpQ - Const(1, width: 8),
            ], orElse: [
              If(cmdQ.eq(Const(cmdFmul, width: 4)) | cmdQ.eq(Const(cmdFmac, width: 4)), then: [
                rExpQ < (aExpQ + bExpQ - Const(15, width: 8)),
                accQ < Const(0, width: 26),
                shiftQ < [Const(0, width: 3), bSigQ].swizzle(),
                iterCntQ < Const(10, width: 4),
                stateQ < Const(_stMulRun, width: 4),
              ], orElse: [
                If(cmdQ.eq(Const(cmdFdiv, width: 4)), then: [
                  stateQ < Const(_stDivInit, width: 4),
                ], orElse: [
                  stateQ < Const(_stSqrtInit, width: 4),
                ]),
              ]),
            ]),
          ]),
        ]),

        // ---------------------------------------------------------------------
        // ADD_ALIGN -> ADD_SUM: 2-cycle pipelined align + 15-bit add/sub!
        // ---------------------------------------------------------------------
        CaseItem(Const(_stAddAlign, width: 4), [
          rSignQ < bigSign,
          rExpQ < bigExp,
          accQ < [Const(0, width: 11), bigExt15].swizzle(),
          auxQ < smlAligned15,
          addEffSubQ < addEffSub,
          stateQ < Const(_stAddSum, width: 4),
        ]),
        CaseItem(Const(_stAddSum, width: 4), [
          rSigQ < addRes15,
          stateQ < Const(_stNorm, width: 4),
        ]),

        // ---------------------------------------------------------------------
        // MUL_RUN: 11-cycle iterative shift-add (11x11 -> 22 bits, 0 DSPs!)
        // ---------------------------------------------------------------------
        CaseItem(Const(_stMulRun, width: 4), [
          accQ < [Const(0, width: 4), mulNextAcc22].swizzle(),
          shiftQ < [Const(0, width: 1), shiftQ.slice(13, 1)].swizzle(),
          If(iterCntQ.eq(Const(0, width: 4)), then: [
            rSigQ < mulPacked15,
            stateQ < Const(_stNorm, width: 4),
          ], orElse: [
            iterCntQ < iterCntQ - Const(1, width: 4),
          ]),
        ]),

        // ---------------------------------------------------------------------
        // DIV_INIT & DIV_RUN: 13-cycle restoring divider (exact unit+10+G+R+S!)
        // ---------------------------------------------------------------------
        CaseItem(Const(_stDivInit, width: 4), [
          If(aSigQ.lt(bSigQ), then: [
            rExpQ < (aExpQ - bExpQ + Const(14, width: 8)),
            auxQ < [Const(0, width: 3), aSigQ, Const(0, width: 1)].swizzle(),
          ], orElse: [
            rExpQ < (aExpQ - bExpQ + Const(15, width: 8)),
            auxQ < [Const(0, width: 4), aSigQ].swizzle(),
          ]),
          shiftQ < Const(0, width: 14),
          iterCntQ < Const(12, width: 4),
          stateQ < Const(_stDivRun, width: 4),
        ]),
        CaseItem(Const(_stDivRun, width: 4), [
          auxQ < [Const(0, width: 3), divNextRem12].swizzle(),
          shiftQ < [Const(0, width: 1), divNextQuot13].swizzle(),
          If(iterCntQ.eq(Const(0, width: 4)), then: [
            rSigQ < divPacked15,
            stateQ < Const(_stNorm, width: 4),
          ], orElse: [
            iterCntQ < iterCntQ - Const(1, width: 4),
          ]),
        ]),

        // ---------------------------------------------------------------------
        // SQRT_INIT & SQRT_RUN: 13-cycle exact digit-by-digit binary sqrt!
        // ---------------------------------------------------------------------
        CaseItem(Const(_stSqrtInit, width: 4), [
          rExpQ < sqrtResExp8,
          accQ < sqrtRad26,
          auxQ < Const(0, width: 15),
          shiftQ < Const(0, width: 14),
          iterCntQ < Const(12, width: 4),
          stateQ < Const(_stSqrtRun, width: 4),
        ]),
        CaseItem(Const(_stSqrtRun, width: 4), [
          accQ < [accQ.slice(23, 0), Const(0, width: 2)].swizzle(),
          auxQ < sqrtNextRem15,
          shiftQ < [Const(0, width: 1), sqrtNextRoot13].swizzle(),
          If(iterCntQ.eq(Const(0, width: 4)), then: [
            rSigQ < sqrtPacked15,
            stateQ < Const(_stNorm, width: 4),
          ], orElse: [
            iterCntQ < iterCntQ - Const(1, width: 4),
          ]),
        ]),

        // ---------------------------------------------------------------------
        // ITOF_NORM: normalize 16-bit integer magnitude into rSigQ[14:0]
        // ---------------------------------------------------------------------
        CaseItem(Const(_stItofNorm, width: 4), [
          If(accQ[15], then: [
            rSigQ < [
              Const(0, width: 1),
              accQ.slice(15, 3),
              accQ.slice(2, 0).or(),
            ].swizzle(),
            stateQ < Const(_stRound, width: 4),
          ], orElse: [
            accQ < [Const(0, width: 10), accQ.slice(14, 0), Const(0, width: 1)].swizzle(),
            rExpQ < rExpQ - Const(1, width: 8),
          ]),
        ]),

        // ---------------------------------------------------------------------
        // FTOI / FTOU (2-cycle pipelined):
        //   _stFtoiShift  : compute unsigned magnitude + lost-bits into accQ/addEffSubQ
        //   _stFtoiCommit : apply sign negation, saturation & flags into resQ
        // ---------------------------------------------------------------------
        CaseItem(Const(_stFtoiShift, width: 4), [
          accQ < [Const(0, width: 10), ftoiMag16].swizzle(),
          addEffSubQ < ftoiLostBits,
          stateQ < Const(_stFtoiCommit, width: 4),
        ]),
        CaseItem(Const(_stFtoiCommit, width: 4), [
          If(aIsNaN, then: [
            resQ < Const(0, width: 16),
            flagsQ < (flagsQ | Const(flagNv, width: 5)),
          ], orElse: [
            If(aIsInf | ftoiOverflowQ15, then: [
              resQ <
                  mux(
                    ftoiSigned,
                    mux<Logic>(aSign, Const(0x8000, width: 16), Const(0x7FFF, width: 16)),
                    mux<Logic>(aSign, Const(0x0000, width: 16), Const(0xFFFF, width: 16)),
                  ),
              flagsQ < (flagsQ | Const(flagNv, width: 5)),
            ], orElse: [
              If(ftoiExpLt15, then: [
                // |A| < 1.0 -> truncates to 0 (+ NX if non-zero)
                resQ < Const(0, width: 16),
                If(ftoiSmallNonZero, then: [
                  flagsQ < (flagsQ | Const(flagNx, width: 5)),
                ]),
              ], orElse: [
                If(ftoiSigned, then: [
                  If(aSign, then: [
                    If(ftoiMagQ16.gt(Const(0x8000, width: 16)), then: [
                      resQ < Const(0x8000, width: 16),
                      flagsQ < (flagsQ | Const(flagNv, width: 5)),
                    ], orElse: [
                      resQ < ftoiNegMagQ16,
                      If(addEffSubQ, then: [
                        flagsQ < (flagsQ | Const(flagNx, width: 5)),
                      ]),
                    ]),
                  ], orElse: [
                    If(ftoiMagQ16.gt(Const(0x7FFF, width: 16)), then: [
                      resQ < Const(0x7FFF, width: 16),
                      flagsQ < (flagsQ | Const(flagNv, width: 5)),
                    ], orElse: [
                      resQ < ftoiMagQ16,
                      If(addEffSubQ, then: [
                        flagsQ < (flagsQ | Const(flagNx, width: 5)),
                      ]),
                    ]),
                  ]),
                ], orElse: [
                  // FTOU (unsigned): |A| >= 1.0 here, so negative is invalid!
                  If(aSign, then: [
                    resQ < Const(0, width: 16),
                    flagsQ < (flagsQ | Const(flagNv, width: 5)),
                  ], orElse: [
                    resQ < ftoiMagQ16,
                    If(addEffSubQ, then: [
                      flagsQ < (flagsQ | Const(flagNx, width: 5)),
                    ]),
                  ]),
                ]),
              ]),
            ]),
          ]),
          busyQ < 0,
          stateQ < Const(_stIdle, width: 4),
        ]),

        // ---------------------------------------------------------------------
        // NORM: shared carry-shift, subnormal denorm right-shift, and left-norm
        // ---------------------------------------------------------------------
        CaseItem(Const(_stNorm, width: 4), [
          If(rSigZero, then: [
            // Exact zero (for FADD/FSUB cancellation, IEEE-754 RNE mandates +0.0!)
            resQ < [
              mux(
                (cmdQ.eq(Const(cmdFadd, width: 4)) |
                        cmdQ.eq(Const(cmdFsub, width: 4))) &
                    addEffSubQ,
                Const(0, width: 1),
                rSignQ,
              ),
              Const(0, width: 15),
            ].swizzle(),
            busyQ < 0,
            stateQ < Const(_stIdle, width: 4),
          ], orElse: [
            If(rSigQ[14], then: [
              rSigQ < rSigShr1,
              rExpQ < rExpQ + Const(1, width: 8),
            ], orElse: [
              If(rExpLeZero, then: [
                If(rExpLtNeg14, then: [
                  // Deep underflow -> preserve sticky=1 so UF|NX fires in _stRound
                  rSigQ < [Const(0, width: 14), Const(1, width: 1)].swizzle(),
                  rExpQ < Const(1, width: 8),
                  stateQ < Const(_stRound, width: 4),
                ], orElse: [
                  rSigQ < rSigShr1,
                  rExpQ < rExpQ + Const(1, width: 8),
                ]),
              ], orElse: [
                If((~rSigQ[13]) & rExpGtOne, then: [
                  rSigQ < rSigShl1,
                  rExpQ < rExpQ - Const(1, width: 8),
                ], orElse: [
                  stateQ < Const(_stRound, width: 4),
                ]),
              ]),
            ]),
          ]),
        ]),

        // ---------------------------------------------------------------------
        // ROUND: shared exact IEEE-754 Round-to-Nearest-Even & flag commit
        // ---------------------------------------------------------------------
        CaseItem(Const(_stRound, width: 4), [
          If(fmacQ, then: [
            // Phase 1 of FMAC complete: run FADD(rndPacked, resQ) via _stIdle hook
            fmacQ < Const(0, width: 1),
            opAQ < rndPacked,
            opBQ < resQ,
            cmdQ < Const(cmdFadd, width: 4),
            flagsQ <
                (flagsQ |
                    [
                      Const(0, width: 2),
                      rndFlagOf,
                      rndFlagUf,
                      rndFlagNx,
                    ].swizzle()),
            stateQ < Const(_stIdle, width: 4),
            busyQ < 1,
          ], orElse: [
            resQ < rndPacked,
            flagsQ <
                (flagsQ |
                    [
                      Const(0, width: 2),
                      rndFlagOf,
                      rndFlagUf,
                      rndFlagNx,
                    ].swizzle()),
            busyQ < 0,
            stateQ < Const(_stIdle, width: 4),
          ]),
        ]),
      ]),
    ]);

    // Combinational Read MUX (sampled by CpuCore in _memWait1/_memWait2)
    Combinational([
      Case(off, [
        CaseItem(Const(0, width: 4), [rdata < opAQ]),
        CaseItem(Const(1, width: 4), [rdata < opBQ]),
        CaseItem(Const(2, width: 4), [rdata < statusWord]),
        CaseItem(Const(3, width: 4), [rdata < resQ]),
        CaseItem(Const(4, width: 4), [rdata < [Const(0, width: 11), flagsQ].swizzle()]),
      ], defaultItem: [
        rdata < Const(0, width: 16),
      ]),
    ]);
  }

  static List<Conditional> _startAddSub({
    required Logic aSign,
    required Logic bSignEff,
    required Logic aIsNaN,
    required Logic bIsNaN,
    required Logic aIsSNaN,
    required Logic bIsSNaN,
    required Logic aIsInf,
    required Logic bIsInf,
    required Logic aIsZero,
    required Logic bIsZero,
    required Logic opAQ,
    required Logic opBQ,
    required Logic aExpInit,
    required Logic bExpInit,
    required Logic aSigInit,
    required Logic bSigInit,
    required Logic baseFlags,
    required Logic resQ,
    required Logic flagsQ,
    required Logic busyQ,
    required Logic stateQ,
    required Logic aSignQ,
    required Logic bSignQ,
    required Logic aExpQ,
    required Logic bExpQ,
    required Logic aSigQ,
    required Logic bSigQ,
  }) =>
      [
        If(aIsNaN | bIsNaN, then: [
          resQ < Const(qNaN, width: 16),
          flagsQ <
              (baseFlags |
                  mux<Logic>(aIsSNaN | bIsSNaN, Const(flagNv, width: 5),
                      Const(0, width: 5))),
          busyQ < 0,
        ], orElse: [
          If(aIsInf & bIsInf, then: [
            If(aSign ^ bSignEff, then: [
              // +Inf + (-Inf) -> qNaN + NV
              resQ < Const(qNaN, width: 16),
              flagsQ < (baseFlags | Const(flagNv, width: 5)),
            ], orElse: [
              resQ < [aSign, Const(31, width: 5), Const(0, width: 10)].swizzle(),
            ]),
            busyQ < 0,
          ], orElse: [
            If(aIsInf, then: [
              resQ < [aSign, Const(31, width: 5), Const(0, width: 10)].swizzle(),
              busyQ < 0,
            ], orElse: [
              If(bIsInf, then: [
                resQ < [bSignEff, Const(31, width: 5), Const(0, width: 10)].swizzle(),
                busyQ < 0,
              ], orElse: [
                If(aIsZero & bIsZero, then: [
                  // IEEE-754 RNE: (-0) + (-0) = -0; (+0) + (-0) = +0
                  resQ < [aSign & bSignEff, Const(0, width: 15)].swizzle(),
                  busyQ < 0,
                ], orElse: [
                  If(aIsZero, then: [
                    resQ < [bSignEff, opBQ.slice(14, 0)].swizzle(),
                    busyQ < 0,
                  ], orElse: [
                    If(bIsZero, then: [
                      resQ < opAQ,
                      busyQ < 0,
                    ], orElse: [
                      aSignQ < aSign,
                      bSignQ < bSignEff,
                      aExpQ < aExpInit,
                      bExpQ < bExpInit,
                      aSigQ < aSigInit,
                      bSigQ < bSigInit,
                      busyQ < 1,
                      stateQ < Const(_stAddAlign, width: 4),
                    ]),
                  ]),
                ]),
              ]),
            ]),
          ]),
        ]),
      ];

  Logic get rdata => output('rdata');
  Logic get match => output('match');
  Logic get busy => output('busy');
}
