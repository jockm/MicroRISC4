// ==============================================================================
// FILE: hdl/mr4/lib/vector_engine.dart
// Phase 5 Track R.3a: Optional SRAM-Streaming Vector Engine (Option B+C)
//
// Streams `fp4x4` (4 lanes/word) and IEEE-754 `f16` (1 lane/word) vectors of
// arbitrary length directly through CpuCore Port B SRAM with zero CPU loop
// overhead and zero ISA opcode pressure. Supports arbitrary strides on A, B,
// and DST so Track R.4 matrix transpose/column-gather/GEMM run natively!
//
// MMIO Range: 0x0040 - 0x0047 (CPU_CAPS.b12 = 0x1000, OFF by default)
//   0x0040 VEC_DST        (R/W): Destination SRAM word address
//   0x0041 VEC_SRC_A      (R/W): Source A SRAM word address
//   0x0042 VEC_SRC_B      (R/W): Source B SRAM word address (or scalar operand)
//   0x0043 VEC_LEN        (R/W): Vector length in words (0 = no-op)
//   0x0044 VEC_CMD_STAT   (R/W): W: {clr_acc@15, cmd[3:0]}; R: {15'b0, busy}
//   0x0045 VEC_ACC        (R/W): IEEE-754 f16 accumulator (DOT result / bias)
//   0x0046 VEC_STRIDE     (R/W): {stride_b[7:0], stride_a[7:0]} (reset 0x0101)
//   0x0047 VEC_DST_STRIDE (R/W): Destination stride[7:0] (reset 0x0001)
//
// Opcodes (VEC_CMD_STAT[3:0]):
//   0x0 VEC_FP4_ADD         : dst[i] = fp4x4_add(A[i], B[i])
//   0x1 VEC_FP4_SUB         : dst[i] = fp4x4_sub(A[i], B[i])
//   0x2 VEC_FP4_MUL         : dst[i] = fp4x4_mul(A[i], B[i])
//   0x3 VEC_FP4_MIN         : dst[i] = fp4x4_min(A[i], B[i])
//   0x4 VEC_FP4_MAX         : dst[i] = fp4x4_max(A[i], B[i])
//   0x5 VEC_FP4_SCALE       : dst[i] = fp4x4_mul(A[i], VEC_SRC_B)
//   0x6 VEC_FP4_DOT         : VEC_ACC += sum_i dot4(A[i], B[i]) (f16 RNE)
//   0x7 VEC_FP4_RELU        : dst[i] = fp4x4_max(A[i], 0x0000)
//   0x8 VEC_F16_ADD         : dst[i] = f16_add_rne(A[i], B[i])
//   0x9 VEC_F16_SUB         : dst[i] = f16_sub_rne(A[i], B[i])
//   0xA VEC_F16_MUL         : dst[i] = f16_mul_rne(A[i], B[i])
//   0xB VEC_F16_SCALE       : dst[i] = f16_mul_rne(A[i], VEC_SRC_B)
//   0xC VEC_F16_DOT         : VEC_ACC += sum_i f16_mul_rne(A[i], B[i])
//   0xD VEC_F16_RELU        : dst[i] = (A[i][15] ? 0x0000 : A[i])
//   0xE VEC_F16_QUANT_FP4   : dst[i] = pack4(f16_to_fp4(A[4i..4i+3]))
//   0xF VEC_FP4_DEQUANT_F16 : dst[4i..4i+3] = fp4_to_f16(A[i], 0..3)
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'fp4x4_accelerator.dart';

class VectorEngine extends Module {
  final int baseAddr;
  final int memReadLatency;

  // Opcodes (VEC_CMD_STAT[3:0])
  static const int cmdFp4Add     = 0x0;
  static const int cmdFp4Sub     = 0x1;
  static const int cmdFp4Mul     = 0x2;
  static const int cmdFp4Min     = 0x3;
  static const int cmdFp4Max     = 0x4;
  static const int cmdFp4Scale   = 0x5;
  static const int cmdFp4Dot     = 0x6;
  static const int cmdFp4Relu    = 0x7;
  static const int cmdF16Add     = 0x8;
  static const int cmdF16Sub     = 0x9;
  static const int cmdF16Mul     = 0xA;
  static const int cmdF16Scale   = 0xB;
  static const int cmdF16Dot     = 0xC;
  static const int cmdF16Relu    = 0xD;
  static const int cmdF16Quant   = 0xE;
  static const int cmdFp4Dequant = 0xF;

  // FSM States
  static const int _stIdle      = 0;
  static const int _stRdA       = 1;
  static const int _stWaitA     = 2;
  static const int _stCapA      = 3;
  static const int _stRdB       = 4;
  static const int _stWaitB     = 5;
  static const int _stCapB      = 6;
  static const int _stExec      = 7;
  static const int _stWrDst     = 8;
  static const int _stWrDequant = 9;
  static const int _stDrainAcc  = 10;

  VectorEngine({
    required Logic clk,
    required Logic rstN,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    required Logic dmaGrant,
    required Logic dmaRdata,
    this.baseAddr = 0x0040,
    this.memReadLatency = 2,
    super.name = 'vector_engine',
  }) {
    assert((baseAddr & 0x7) == 0, 'VectorEngine baseAddr must be 8-word aligned');
    assert(memReadLatency == 1 || memReadLatency == 2,
        'VectorEngine supports memReadLatency 1 or 2');

    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    final addr = addInput('port_b_addr', portBAddr, width: 16);
    final wdata = addInput('port_b_wdata', portBWdata, width: 16);
    final we = addInput('port_b_we', portBWe);
    final en = addInput('port_b_en', portBEn);
    final grant = addInput('dma_grant', dmaGrant);
    final rdataIn = addInput('dma_rdata', dmaRdata, width: 16);

    final rdataOut = addOutput('rdata', width: 16);
    final matchOut = addOutput('match');
    final busyOut = addOutput('busy');
    final dmaEnOut = addOutput('dma_en');
    final dmaWeOut = addOutput('dma_we');
    final dmaAddrOut = addOutput('dma_addr', width: 16);
    final dmaWdataOut = addOutput('dma_wdata', width: 16);

    // MMIO Address Decode (0x0040..0x0047)
    final upperMatch =
        addr.slice(15, 3).eq(Const((baseAddr >> 3) & 0x1FFF, width: 13));
    final off = addr.slice(2, 0);
    final isRegDst       = off.eq(Const(0, width: 3)); // 0x0040
    final isRegSrcA      = off.eq(Const(1, width: 3)); // 0x0041
    final isRegSrcB      = off.eq(Const(2, width: 3)); // 0x0042
    final isRegLen       = off.eq(Const(3, width: 3)); // 0x0043
    final isRegCmd       = off.eq(Const(4, width: 3)); // 0x0044
    final isRegAcc       = off.eq(Const(5, width: 3)); // 0x0045
    final isRegStride    = off.eq(Const(6, width: 3)); // 0x0046
    final isRegDstStride = off.eq(Const(7, width: 3)); // 0x0047

    matchOut <= upperMatch;
    final wrEn = en & we & upperMatch;

    // Architectural MMIO Registers
    final regDst       = Logic(name: 'vec_dst_q', width: 16);
    final regSrcA      = Logic(name: 'vec_src_a_q', width: 16);
    final regSrcB      = Logic(name: 'vec_src_b_q', width: 16);
    final regLen       = Logic(name: 'vec_len_q', width: 16);
    final regAcc       = Logic(name: 'vec_acc_q', width: 16);
    final regStride    = Logic(name: 'vec_stride_q', width: 16);
    final regDstStride = Logic(name: 'vec_dst_stride_q', width: 16);

    // Streaming FSM Working Registers
    final stQ       = Logic(name: 'vec_st_q', width: 4);
    final cmdQ      = Logic(name: 'vec_cmd_q', width: 4);
    final ptrAQ     = Logic(name: 'vec_ptr_a_q', width: 16);
    final ptrBQ     = Logic(name: 'vec_ptr_b_q', width: 16);
    final ptrDstQ   = Logic(name: 'vec_ptr_dst_q', width: 16);
    final remQ      = Logic(name: 'vec_rem_q', width: 16);
    final opAQ      = Logic(name: 'vec_op_a_q', width: 16);
    final opBQ      = Logic(name: 'vec_op_b_q', width: 16);
    final resQ      = Logic(name: 'vec_res_q', width: 16);
    final laneQ     = Logic(name: 'vec_lane_q', width: 2);
    final packQ     = Logic(name: 'vec_pack_q', width: 16);
    final bIssuedQ  = Logic(name: 'vec_b_issued_q');
    final accPendQ  = Logic(name: 'vec_acc_pend_q');
    final dotTmpQ   = Logic(name: 'vec_dot_tmp_q', width: 16);

    regDst.put(0);
    regSrcA.put(0);
    regSrcB.put(0);
    regLen.put(0);
    regAcc.put(0);
    regStride.put(0x0101);
    regDstStride.put(0x0001);
    stQ.put(0);
    cmdQ.put(0);
    ptrAQ.put(0);
    ptrBQ.put(0);
    ptrDstQ.put(0);
    remQ.put(0);
    opAQ.put(0);
    opBQ.put(0);
    resQ.put(0);
    laneQ.put(0);
    packQ.put(0);
    bIssuedQ.put(0);
    accPendQ.put(0);
    dotTmpQ.put(0);

    final isBusy = (~stQ.eq(Const(_stIdle, width: 4))) | accPendQ;
    busyOut <= isBusy;

    // Decode command properties from pure FF `cmdQ`
    final isFp4Add     = cmdQ.eq(Const(cmdFp4Add, width: 4));
    final isFp4Sub     = cmdQ.eq(Const(cmdFp4Sub, width: 4));
    final isFp4Mul     = cmdQ.eq(Const(cmdFp4Mul, width: 4));
    final isFp4Min     = cmdQ.eq(Const(cmdFp4Min, width: 4));
    final isFp4Max     = cmdQ.eq(Const(cmdFp4Max, width: 4));
    final isFp4Scale   = cmdQ.eq(Const(cmdFp4Scale, width: 4));
    final isFp4Dot     = cmdQ.eq(Const(cmdFp4Dot, width: 4));
    final isFp4Relu    = cmdQ.eq(Const(cmdFp4Relu, width: 4));
    final isF16Add     = cmdQ.eq(Const(cmdF16Add, width: 4));
    final isF16Sub     = cmdQ.eq(Const(cmdF16Sub, width: 4));
    final isF16Mul     = cmdQ.eq(Const(cmdF16Mul, width: 4));
    final isF16Scale   = cmdQ.eq(Const(cmdF16Scale, width: 4));
    final isF16Dot     = cmdQ.eq(Const(cmdF16Dot, width: 4));
    final isF16Relu    = cmdQ.eq(Const(cmdF16Relu, width: 4));
    final isF16Quant   = cmdQ.eq(Const(cmdF16Quant, width: 4));
    final isFp4Dequant = cmdQ.eq(Const(cmdFp4Dequant, width: 4));

    final needsB = isFp4Add | isFp4Sub | isFp4Mul | isFp4Min | isFp4Max |
        isFp4Dot | isF16Add | isF16Sub | isF16Mul | isF16Dot;
    final isDotCmd = isFp4Dot | isF16Dot;

    final strideA16 = [Const(0, width: 8), regStride.slice(7, 0)].swizzle();
    final strideB16 = [Const(0, width: 8), regStride.slice(15, 8)].swizzle();
    final strideDst16 = [Const(0, width: 8), regDstStride.slice(7, 0)].swizzle();

    // =========================================================================
    // 1. Combinational Datapath (Pure-FF Inputs opAQ / opBQ -> Result)
    // =========================================================================
    final effB = mux(isFp4Scale | isF16Scale, regSrcB, opBQ);
    final effBFp4MinMax = mux(isFp4Relu, Const(0, width: 16), effB);

    final lanesA = [
      opAQ.slice(3, 0),
      opAQ.slice(7, 4),
      opAQ.slice(11, 8),
      opAQ.slice(15, 12),
    ];
    final lanesB = [
      effB.slice(3, 0),
      effB.slice(7, 4),
      effB.slice(11, 8),
      effB.slice(15, 12),
    ];
    final lanesBMinMax = [
      effBFp4MinMax.slice(3, 0),
      effBFp4MinMax.slice(7, 4),
      effBFp4MinMax.slice(11, 8),
      effBFp4MinMax.slice(15, 12),
    ];

    final fp4AddL = <Logic>[];
    final fp4SubL = <Logic>[];
    final fp4MulL = <Logic>[];
    final fp4MinL = <Logic>[];
    final fp4MaxL = <Logic>[];
    final fp4Prod = <Logic>[];
    for (var k = 0; k < 4; k++) {
      fp4AddL.add(Fp4x4Accelerator.fp4AddSubLane(lanesA[k], lanesB[k], sub: false));
      fp4SubL.add(Fp4x4Accelerator.fp4AddSubLane(lanesA[k], lanesB[k], sub: true));
      fp4MulL.add(Fp4x4Accelerator.fp4MulLane(lanesA[k], lanesB[k]));
      fp4MinL.add(Fp4x4Accelerator.fp4MinMaxLane(lanesA[k], lanesBMinMax[k], isMax: false));
      fp4MaxL.add(Fp4x4Accelerator.fp4MinMaxLane(lanesA[k], lanesBMinMax[k], isMax: true));
      fp4Prod.add(Fp4x4Accelerator.fp4ProdSigned11(lanesA[k], lanesB[k]));
    }
    final resFp4Add = [fp4AddL[3], fp4AddL[2], fp4AddL[1], fp4AddL[0]].swizzle();
    final resFp4Sub = [fp4SubL[3], fp4SubL[2], fp4SubL[1], fp4SubL[0]].swizzle();
    final resFp4Mul = [fp4MulL[3], fp4MulL[2], fp4MulL[1], fp4MulL[0]].swizzle();
    final resFp4Min = [fp4MinL[3], fp4MinL[2], fp4MinL[1], fp4MinL[0]].swizzle();
    final resFp4Max = [fp4MaxL[3], fp4MaxL[2], fp4MaxL[1], fp4MaxL[0]].swizzle();

    final dot4Signed = (fp4Prod[0] + fp4Prod[1]) + (fp4Prod[2] + fp4Prod[3]);
    final resFp4DotF16 = Fp4x4Accelerator.dot4Signed11ToF16(dot4Signed);

    // IEEE-754 binary16 RNE add/sub/mul/relu
    final effBSub = [~effB[15], effB.slice(14, 0)].swizzle();
    final resF16AddSub = Fp4x4Accelerator.f16AddRne(
      opAQ,
      mux(isF16Sub, effBSub, effB),
    );
    final resF16Mul = f16MulRne(opAQ, effB);
    final resF16Relu = mux(opAQ[15], Const(0, width: 16), opAQ);

    // Quantize single f16(opAQ) -> nibble into packQ[laneQ]
    final qNib = Fp4x4Accelerator.f16ToFp4(opAQ);
    final packNext = [
      mux(laneQ.eq(Const(3, width: 2)), qNib, packQ.slice(15, 12)),
      mux(laneQ.eq(Const(2, width: 2)), qNib, packQ.slice(11, 8)),
      mux(laneQ.eq(Const(1, width: 2)), qNib, packQ.slice(7, 4)),
      mux(laneQ.eq(Const(0, width: 2)), qNib, packQ.slice(3, 0)),
    ].swizzle();

    // Dequantize lane `laneQ` of opAQ -> exact f16
    final dqNib = mux(
      laneQ[1],
      mux(laneQ[0], lanesA[3], lanesA[2]),
      mux(laneQ[0], lanesA[1], lanesA[0]),
    );
    final dqF16 = Fp4x4Accelerator.fp4ToF16(dqNib);

    // Unified elementwise writeback mux
    final execRes = mux(
      isFp4Add,
      resFp4Add,
      mux(
        isFp4Sub,
        resFp4Sub,
        mux(
          isFp4Mul | isFp4Scale,
          resFp4Mul,
          mux(
            isFp4Min,
            resFp4Min,
            mux(
              isFp4Max | isFp4Relu,
              resFp4Max,
              mux(
                isF16Add | isF16Sub,
                resF16AddSub,
                mux(
                  isF16Mul | isF16Scale,
                  resF16Mul,
                  mux(isF16Relu, resF16Relu, packNext),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final dotContrib = mux(isFp4Dot, resFp4DotF16, resF16Mul);

    // Stage-2 IEEE-754 RNE accumulator update for DOT_FP4 / DOT_F16
    final accNext = Fp4x4Accelerator.f16AddRne(regAcc, dotTmpQ);

    // =========================================================================
    // 2. Combinational DMA Master Outputs (driven ONLY when granted!)
    // =========================================================================
    final stIsRdA       = stQ.eq(Const(_stRdA, width: 4));
    final stIsWaitA     = stQ.eq(Const(_stWaitA, width: 4));
    final stIsRdB       = stQ.eq(Const(_stRdB, width: 4));
    final stIsWrDst     = stQ.eq(Const(_stWrDst, width: 4));
    final stIsWrDequant = stQ.eq(Const(_stWrDequant, width: 4));

    final overlapRdB = (memReadLatency == 2) ? (stIsWaitA & needsB) : Const(0);
    final wantRdA = stIsRdA;
    final wantRdB = stIsRdB | overlapRdB;
    final wantWr = stIsWrDst | stIsWrDequant;

    dmaEnOut <= grant & (wantRdA | wantRdB | wantWr);
    dmaWeOut <= wantWr;
    dmaAddrOut <= mux(wantWr, ptrDstQ, mux(wantRdB, ptrBQ, ptrAQ));
    dmaWdataOut <= mux(stIsWrDequant, dqF16, resQ);

    // =========================================================================
    // 3. Sequential FSM & MMIO Register File
    // =========================================================================
    final resetActive = ~rstN;
    final remGt1 = remQ.gt(Const(1, width: 16));
    final laneIs3 = laneQ.eq(Const(3, width: 2));

    Sequential(clk, reset: resetActive, resetValues: {
      regDst: Const(0, width: 16),
      regSrcA: Const(0, width: 16),
      regSrcB: Const(0, width: 16),
      regLen: Const(0, width: 16),
      regAcc: Const(0, width: 16),
      regStride: Const(0x0101, width: 16),
      regDstStride: Const(0x0001, width: 16),
      stQ: Const(_stIdle, width: 4),
      cmdQ: Const(0, width: 4),
      ptrAQ: Const(0, width: 16),
      ptrBQ: Const(0, width: 16),
      ptrDstQ: Const(0, width: 16),
      remQ: Const(0, width: 16),
      opAQ: Const(0, width: 16),
      opBQ: Const(0, width: 16),
      resQ: Const(0, width: 16),
      laneQ: Const(0, width: 2),
      packQ: Const(0, width: 16),
      bIssuedQ: Const(0, width: 1),
      accPendQ: Const(0, width: 1),
      dotTmpQ: Const(0, width: 16),
    }, [
      // Stage-2 DOT accumulation runs concurrently with next iteration's RD_A!
      If(accPendQ, then: [
        regAcc < accNext,
        accPendQ < 0,
      ]),

      // Streaming DMA FSM
      Case(stQ, [
        CaseItem(Const(_stRdA, width: 4), [
          If(grant, then: [
            ptrAQ < ptrAQ + strideA16,
            bIssuedQ < 0,
            stQ < Const(memReadLatency == 2 ? _stWaitA : _stCapA, width: 4),
          ]),
        ]),
        CaseItem(Const(_stWaitA, width: 4), [
          // BRAM Stage-1 -> Stage-2 for A; overlap issuing B if granted!
          If(needsB & grant, then: [
            ptrBQ < ptrBQ + strideB16,
            bIssuedQ < 1,
          ]),
          stQ < Const(_stCapA, width: 4),
        ]),
        CaseItem(Const(_stCapA, width: 4), [
          opAQ < rdataIn,
          If(needsB, then: [
            If(bIssuedQ, then: [
              // B was already issued during _stWaitA -> arrives next cycle!
              stQ < Const(_stCapB, width: 4),
            ], orElse: [
              stQ < Const(_stRdB, width: 4),
            ]),
          ], orElse: [
            stQ < Const(_stExec, width: 4),
          ]),
        ]),
        CaseItem(Const(_stRdB, width: 4), [
          If(grant, then: [
            ptrBQ < ptrBQ + strideB16,
            stQ < Const(memReadLatency == 2 ? _stWaitB : _stCapB, width: 4),
          ]),
        ]),
        CaseItem(Const(_stWaitB, width: 4), [
          stQ < Const(_stCapB, width: 4),
        ]),
        CaseItem(Const(_stCapB, width: 4), [
          opBQ < rdataIn,
          stQ < Const(_stExec, width: 4),
        ]),
        CaseItem(Const(_stExec, width: 4), [
          If(isDotCmd, then: [
            dotTmpQ < dotContrib,
            accPendQ < 1,
            remQ < remQ - Const(1, width: 16),
            If(remGt1, then: [
              stQ < Const(_stRdA, width: 4),
            ], orElse: [
              stQ < Const(_stDrainAcc, width: 4),
            ]),
          ], orElse: [
            If(isF16Quant, then: [
              packQ < packNext,
              If(laneIs3, then: [
                resQ < packNext,
                laneQ < Const(0, width: 2),
                stQ < Const(_stWrDst, width: 4),
              ], orElse: [
                laneQ < laneQ + Const(1, width: 2),
                stQ < Const(_stRdA, width: 4),
              ]),
            ], orElse: [
              If(isFp4Dequant, then: [
                laneQ < Const(0, width: 2),
                stQ < Const(_stWrDequant, width: 4),
              ], orElse: [
                resQ < execRes,
                stQ < Const(_stWrDst, width: 4),
              ]),
            ]),
          ]),
        ]),
        CaseItem(Const(_stWrDst, width: 4), [
          If(grant, then: [
            ptrDstQ < ptrDstQ + strideDst16,
            remQ < remQ - Const(1, width: 16),
            If(remGt1, then: [
              stQ < Const(_stRdA, width: 4),
            ], orElse: [
              stQ < Const(_stIdle, width: 4),
            ]),
          ]),
        ]),
        CaseItem(Const(_stWrDequant, width: 4), [
          If(grant, then: [
            ptrDstQ < ptrDstQ + strideDst16,
            If(laneIs3, then: [
              laneQ < Const(0, width: 2),
              remQ < remQ - Const(1, width: 16),
              If(remGt1, then: [
                stQ < Const(_stRdA, width: 4),
              ], orElse: [
                stQ < Const(_stIdle, width: 4),
              ]),
            ], orElse: [
              laneQ < laneQ + Const(1, width: 2),
            ]),
          ]),
        ]),
        CaseItem(Const(_stDrainAcc, width: 4), [
          stQ < Const(_stIdle, width: 4),
        ]),
      ]),

      // MMIO Writes (accepted when idle, or anytime for config regs)
      If(wrEn, then: [
        If(isRegDst, then: [regDst < wdata]),
        If(isRegSrcA, then: [regSrcA < wdata]),
        If(isRegSrcB, then: [regSrcB < wdata]),
        If(isRegLen, then: [regLen < wdata]),
        If(isRegAcc, then: [
          regAcc < wdata,
          accPendQ < 0,
        ]),
        If(isRegStride, then: [regStride < wdata]),
        If(isRegDstStride, then: [regDstStride < wdata]),
        If(isRegCmd, then: [
          If(wdata[15], then: [
            regAcc < Const(0, width: 16),
            accPendQ < 0,
          ]),
          If(regLen.gt(Const(0, width: 16)), then: [
            cmdQ < wdata.slice(3, 0),
            ptrAQ < regSrcA,
            ptrBQ < regSrcB,
            ptrDstQ < regDst,
            remQ < regLen,
            laneQ < Const(0, width: 2),
            packQ < Const(0, width: 16),
            bIssuedQ < 0,
            stQ < Const(_stRdA, width: 4),
          ]),
        ]),
      ]),
    ]);

    // Combinational MMIO Read Mux
    final statWord = [Const(0, width: 15), isBusy].swizzle();
    rdataOut <= mux(
      isRegDst,
      regDst,
      mux(
        isRegSrcA,
        regSrcA,
        mux(
          isRegSrcB,
          regSrcB,
          mux(
            isRegLen,
            regLen,
            mux(
              isRegCmd,
              statWord,
              mux(
                isRegAcc,
                regAcc,
                mux(isRegStride, regStride, regDstStride),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Logic get rdata => output('rdata');
  Logic get match => output('match');
  Logic get busy => output('busy');
  Logic get dmaEn => output('dma_en');
  Logic get dmaWe => output('dma_we');
  Logic get dmaAddr => output('dma_addr');
  Logic get dmaWdata => output('dma_wdata');

  // ===========================================================================
  // Pure Combinational IEEE-754 Binary16 RNE Multiplier (Zero DSPs!)
  // ===========================================================================
  static Logic f16MulRne(Logic a, Logic b) {
    final sa = a[15];
    final sb = b[15];
    final ea = a.slice(14, 10);
    final eb = b.slice(14, 10);
    final fa = a.slice(9, 0);
    final fb = b.slice(9, 0);
    final resSign = sa ^ sb;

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

    final resIsNan = aIsNan | bIsNan | (aIsZero & bIsInf) | (bIsZero & aIsInf);
    final resIsInf = (aIsInf | bIsInf) & (~resIsNan);
    final resIsZero = (aIsZero | bIsZero) & (~resIsNan) & (~resIsInf);

    final effEa = mux(aExpZero, Const(1, width: 5), ea);
    final effEb = mux(bExpZero, Const(1, width: 5), eb);
    final sigA11 = [~aExpZero, fa].swizzle();
    final sigB11 = [~bExpZero, fb].swizzle();

    // 11x11 -> 22-bit unsigned product (zero-extended inputs)
    final a22 = [Const(0, width: 11), sigA11].swizzle();
    final b22 = [Const(0, width: 11), sigB11].swizzle();
    final prod22 = a22 * b22;

    // Leading-one position `msb` in 0..21 (5-bit)
    Logic msb = Const(0, width: 5);
    for (var i = 0; i <= 21; i++) {
      msb = mux(prod22[i], Const(i, width: 5), msb);
    }

    // Offset-40 exponent: expOff7 = effEa + effEb + msb + 5 (range 7..86)
    // Biased exp = expOff7 - 40 (so biased exp 1 -> 41, biased exp 31 -> 71)
    final expOff7 = [Const(0, width: 2), effEa].swizzle() +
        [Const(0, width: 2), effEb].swizzle() +
        [Const(0, width: 2), msb].swizzle() +
        Const(5, width: 7);

    // Left-align prod22 so MSB lands at bit 21: shift = 21 - msb (0..21)
    final lshAmt = Const(21, width: 5) - msb;
    Logic norm22 = prod22;
    for (var sh = 1; sh <= 21; sh++) {
      final shifted = [prod22.slice(21 - sh, 0), Const(0, width: sh)].swizzle();
      norm22 = mux(lshAmt.eq(Const(sh, width: 5)), shifted, norm22);
    }

    // Extract 14-bit {sig[10:0] @ [13:3], G @ [2], R @ [1], S @ [0]}
    final norm14 = [
      norm22.slice(21, 9), // 13 bits: sig[10:0], G, R
      norm22.slice(8, 0).or(), // S
    ].swizzle();

    // Subnormal handling when expOff7 <= 40: right-shift by subRsh = 41 - expOff7
    final isSub = expOff7.lte(Const(40, width: 7));
    final subRsh = Const(41, width: 7) - expOff7; // 1..34 when isSub
    Logic sub14 = Const(0, width: 14);
    Logic subSticky = norm14.or(); // for shift >= 14, any 1 bit -> sticky
    for (var sh = 13; sh >= 1; sh--) {
      final m = subRsh.eq(Const(sh, width: 7));
      final sVal = [Const(0, width: sh), norm14.slice(13, sh)].swizzle();
      final sStky = norm14.slice(sh - 1, 0).or();
      sub14 = mux(m, sVal, sub14);
      subSticky = mux(m, sStky, subSticky);
    }
    final alignedSub14 = [sub14.slice(13, 1), sub14[0] | subSticky].swizzle();

    final pre14 = mux(isSub, alignedSub14, norm14);
    final preExp7 = mux(isSub, Const(40, width: 7), expOff7); // 40 == biased exp 0

    // Round-to-Nearest-Even (RNE)
    final sigPre11 = pre14.slice(13, 3);
    final gBit = pre14[2];
    final rBit = pre14[1];
    final sBit = pre14[0];
    final roundUp = gBit & (rBit | sBit | sigPre11[0]);

    final sigRnd12 = [Const(0, width: 1), sigPre11].swizzle() +
        [Const(0, width: 11), roundUp].swizzle();
    final rndCarry = sigRnd12[11];
    final subRndToNorm = isSub & sigRnd12[10];
    final finExp7 = mux(
      rndCarry | subRndToNorm,
      preExp7 + Const(1, width: 7),
      preExp7,
    );
    final finFrac10 = mux(rndCarry, Const(0, width: 10), sigRnd12.slice(9, 0));

    final overflow = finExp7.gte(Const(71, width: 7)); // biased exp >= 31
    final biasedExp5 = (finExp7 - Const(40, width: 7)).slice(4, 0);
    final normalF16 = mux(
      overflow,
      [resSign, Const(0x7C00, width: 15)].swizzle(),
      [resSign, biasedExp5, finFrac10].swizzle(),
    );

    return mux(
      resIsNan,
      Const(Fp4x4Accelerator.qNaN, width: 16),
      mux(
        resIsInf,
        [resSign, Const(0x7C00, width: 15)].swizzle(),
        mux(
          resIsZero,
          [resSign, Const(0, width: 15)].swizzle(),
          normalF16,
        ),
      ),
    );
  }
}
