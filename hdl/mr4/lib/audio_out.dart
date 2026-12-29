// ==============================================================================
// FILE: hdl/mr4/lib/audio_out.dart
// Phase S2: Optional Audio Output Peripheral (I2S Master TX + optional PWM/SD)
//
// MMIO Range: 0x0068 - 0x006B (CPU_CAPS2.b3 = 0x0008, attached to core N-1 only)
//   0x0068 AUDIO_DATA (W)    : Push mono or interleaved L/R 16-bit PCM sample
//   0x0069 AUDIO_CTRL (R/W)  : b0=EN, b1=STEREO, b2=OFFSET_BIN, b3=WM_IRQ, b4=RESET
//   0x006A AUDIO_STAT (R/W1C): [8:0]=fill, b12=EMPTY, b13=FULL, b14=WM, b15=UNDERRUN
//   0x006B AUDIO_DIV  (R/W)  : Half-BCLK clock divider (0 uses defaultAudioDiv)
//
// I2S Framing (Philips standard, 16-bit stereo, 32 BCLKs per LRCLK frame):
//   - LRCLK = 0: Left channel,  LRCLK = 1: Right channel
//   - 1-BCLK delay after LRCLK transition before MSB (bit 15) shifts out
//   - SDATA updates on falling edge of BCLK (sampled by DAC on rising edge)
//   - In mono mode (STEREO=0), each FIFO sample drives both L and R channels.
//   - In offset-binary mode (OFFSET_BIN=1), bit 15 is XORed on pop.
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'constants.dart';
import 'tdp_bram.dart';

class AudioOut extends Module {
  final int baseAddr;
  final int fifoDepth;
  final bool enablePwm;
  final bool useBram;

  Logic get rdata => output('rdata');
  Logic get match => output('match');
  Logic get i2sBclk => output('i2s_bclk');
  Logic get i2sLrclk => output('i2s_lrclk');
  Logic get i2sSdata => output('i2s_sdata');
  Logic get wmIrq => output('wm_irq');
  Logic get audioPwmL => output('audio_pwm_l');
  Logic get audioPwmR => output('audio_pwm_r');

  AudioOut({
    required Logic clk,
    required Logic rstN,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    this.baseAddr = MicroRISC4Constants.addrAudioData,
    this.fifoDepth = MicroRISC4Constants.defaultAudioFifoDepth,
    this.enablePwm = false,
    this.useBram = false,
    super.name = 'audio_out',
  }) {
    if (fifoDepth < 2 || (fifoDepth & (fifoDepth - 1)) != 0) {
      throw ArgumentError('fifoDepth must be a power of 2 >= 2, got $fifoDepth');
    }

    final ptrWidth = (fifoDepth - 1).bitLength;
    final countWidth = fifoDepth.bitLength; // 0..fifoDepth
    final wmThreshold = fifoDepth >> 2; // 25% watermark

    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    portBAddr = addInput('port_b_addr', portBAddr, width: 16);
    portBWdata = addInput('port_b_wdata', portBWdata, width: 16);
    portBWe = addInput('port_b_we', portBWe);
    portBEn = addInput('port_b_en', portBEn);

    final rdataOut = addOutput('rdata', width: 16);
    final matchOut = addOutput('match');
    final bclkOut = addOutput('i2s_bclk');
    final lrclkOut = addOutput('i2s_lrclk');
    final sdataOut = addOutput('i2s_sdata');
    final wmIrqOut = addOutput('wm_irq');
    final pwmLOut = addOutput('audio_pwm_l');
    final pwmROut = addOutput('audio_pwm_r');

    final resetActive = ~rstN;

    // Zero-carry 4-word aligned MMIO decode (0x0068..0x006B)
    final isMatch = portBAddr.slice(15, 2).eq(
          Const((baseAddr >> 2) & 0x3FFF, width: 14),
        );
    final regOff = portBAddr.slice(1, 0);
    matchOut <= isMatch;

    final isDataSel = isMatch & regOff.eq(Const(0, width: 2));
    final isCtrlSel = isMatch & regOff.eq(Const(1, width: 2));
    final isStatSel = isMatch & regOff.eq(Const(2, width: 2));
    final isDivSel = isMatch & regOff.eq(Const(3, width: 2));

    final wrEn = portBEn & portBWe;
    final wrData = wrEn & isDataSel;
    final wrCtrl = wrEn & isCtrlSel;
    final wrStat = wrEn & isStatSel;
    final wrDiv = wrEn & isDivSel;

    // Control & divider registers
    final ctrlQ = Logic(name: 'audio_ctrl_q', width: 16);
    final divQ = Logic(name: 'audio_div_q', width: 16);
    final underrunQ = Logic(name: 'audio_underrun_q');

    final en = ctrlQ[0];
    final stereo = ctrlQ[1];
    final offsetBin = ctrlQ[2];
    final wmIrqEn = ctrlQ[3];
    final softReset = wrCtrl & portBWdata[4];

    // TX FIFO storage:
    //   - useBram == true  (Option B, FPGA ECP5): 1x TdpBram (DP16KD), ~0 FFs
    //   - useBram == false (Option A, ASIC/FF)  : compact FF ring buffer
    final wrPtrQ = Logic(name: 'fifo_wr_ptr_q', width: ptrWidth);
    final rdPtrQ = Logic(name: 'fifo_rd_ptr_q', width: ptrWidth);
    final countQ = Logic(name: 'fifo_count_q', width: countWidth);
    final List<Logic> mem = useBram
        ? const <Logic>[]
        : List<Logic>.generate(
            fifoDepth,
            (i) => Logic(name: 'fifo_mem_$i', width: 16),
          );

    final isEmpty = countQ.eq(Const(0, width: countWidth));
    final isFull = countQ.eq(Const(fifoDepth, width: countWidth));
    final isWm = countQ.lte(Const(wmThreshold, width: countWidth));

    // Clock divider for half-BCLK period
    final divCntQ = Logic(name: 'bclk_div_cnt_q', width: 16);
    final effDiv = mux(
      divQ.eq(Const(0, width: 16)),
      Const(MicroRISC4Constants.defaultAudioDiv, width: 16),
      divQ,
    );
    final divHit = divCntQ.gte(effDiv - Const(1, width: 16));

    // I2S shift state:
    //   bclkQ  : current BCLK level (0 or 1)
    //   bitPosQ: 0..31 within stereo frame
    //            0..15  = Left channel  (LRCLK=0 on bit 0..15; Philips 1-BCLK delay:
    //                     bit 0..14 drive MSB..bit1? Wait: shift out on falling BCLK
    //                     with LRCLK transitioning 1 BCLK ahead of MSB!)
    final bclkQ = Logic(name: 'i2s_bclk_q');
    final lrclkQ = Logic(name: 'i2s_lrclk_q');
    final sdataQ = Logic(name: 'i2s_sdata_q');
    final bitPosQ = Logic(name: 'i2s_bit_pos_q', width: 5); // 0..31
    final curLeftQ = Logic(name: 'cur_left_q', width: 16);
    final curRightQ = Logic(name: 'cur_right_q', width: 16);
    final shiftQ = Logic(name: 'i2s_shift_q', width: 16);

    // Next falling edge of BCLK occurs when enabled, divHit, and bclkQ == 1
    final bclkFall = en & divHit & bclkQ;

    // On bitPosQ == 31 falling edge, we wrap to bit 0 (start of Left channel,
    // LRCLK goes 0 at bit 0, and MSB of Left shifts out at bit 1 — Philips I2S).
    // On bitPosQ == 15 falling edge, LRCLK goes 1 at bit 16, and MSB of Right
    // shifts out at bit 17.
    final nextPos = bitPosQ + Const(1, width: 5);
    final loadLeft = bclkFall & nextPos.eq(Const(0, width: 5));
    final loadRight = bclkFall & nextPos.eq(Const(16, width: 5));

    // FIFO push/pop control
    final needPop = loadLeft | (loadRight & stereo);
    final fifoPush = wrData & ~isFull & ~softReset;
    final fifoPop = needPop & ~isEmpty & ~softReset;
    final underrunEvt = needPop & isEmpty & ~softReset;

    // FIFO read data (BRAM continuous prefetch on Port A vs FF combinational mux)
    Logic fifoReadVal;
    if (useBram) {
      final bram = TdpBram(
        clk: clk,
        depth: fifoDepth,
        dataWidth: 16,
        portAAddr: rdPtrQ,
        portAEn: Const(1),
        portBAddr: wrPtrQ,
        portBWdata: portBWdata,
        portBWe: fifoPush,
        portBEn: fifoPush,
        name: 'audio_fifo_bram',
      );
      fifoReadVal = bram.portARdata;
    } else {
      fifoReadVal = mem[0];
      for (var i = 1; i < fifoDepth; i++) {
        fifoReadVal = mux(
          rdPtrQ.eq(Const(i, width: ptrWidth)),
          mem[i],
          fifoReadVal,
        );
      }
    }
    final poppedSample = mux(
      offsetBin,
      fifoReadVal ^ Const(0x8000, width: 16),
      fifoReadVal,
    );

    final nextLeft = mux(isEmpty, Const(0, width: 16), poppedSample);
    final nextRight = mux(
      stereo,
      mux(isEmpty, Const(0, width: 16), poppedSample),
      curLeftQ,
    );

    // Register updates (empty for BRAM mode since TdpBram handles writes on Port B)
    final memUpdates = <Conditional>[];
    if (!useBram) {
      for (var i = 0; i < fifoDepth; i++) {
        memUpdates.add(
          If(fifoPush & wrPtrQ.eq(Const(i, width: ptrWidth)), then: [
            mem[i] < portBWdata,
          ]),
        );
      }
    }

    final fillPlusOne = countQ + Const(1, width: countWidth);
    final fillMinusOne = countQ - Const(1, width: countWidth);

    final resetValues = <Logic, Logic>{
      ctrlQ: Const(0, width: 16),
      divQ: Const(0, width: 16),
      underrunQ: Const(0),
      wrPtrQ: Const(0, width: ptrWidth),
      rdPtrQ: Const(0, width: ptrWidth),
      countQ: Const(0, width: countWidth),
      divCntQ: Const(0, width: 16),
      bclkQ: Const(0),
      lrclkQ: Const(1),
      sdataQ: Const(0),
      bitPosQ: Const(30, width: 5),
      curLeftQ: Const(0, width: 16),
      curRightQ: Const(0, width: 16),
      shiftQ: Const(0, width: 16),
    };
    if (!useBram) {
      for (var i = 0; i < fifoDepth; i++) {
        resetValues[mem[i]] = Const(0, width: 16);
      }
    }

    Sequential(
      clk,
      reset: resetActive,
      resetValues: resetValues,
      [
        // MMIO register writes
        If(wrCtrl, then: [
          ctrlQ < (portBWdata & Const((~MicroRISC4Constants.audioCtrlReset) & 0xFFFF, width: 16)),
        ]),
        If(wrDiv, then: [
          divQ < portBWdata,
        ]),
        If(wrStat & portBWdata[15], then: [
          underrunQ < 0,
        ], orElse: [
          If(underrunEvt, then: [
            underrunQ < 1,
          ]),
        ]),

        // Soft reset clears FIFO and I2S framing
        If(softReset, then: [
          wrPtrQ < Const(0, width: ptrWidth),
          rdPtrQ < Const(0, width: ptrWidth),
          countQ < Const(0, width: countWidth),
          underrunQ < 0,
          divCntQ < Const(0, width: 16),
          bclkQ < 0,
          lrclkQ < 1,
          sdataQ < 0,
          bitPosQ < Const(30, width: 5),
          curLeftQ < Const(0, width: 16),
          curRightQ < Const(0, width: 16),
          shiftQ < Const(0, width: 16),
        ], orElse: [
          // FIFO writes & pointers
          ...memUpdates,
          If(fifoPush, then: [
            wrPtrQ < wrPtrQ + Const(1, width: ptrWidth),
          ]),
          If(fifoPop, then: [
            rdPtrQ < rdPtrQ + Const(1, width: ptrWidth),
          ]),
          If(fifoPush & ~fifoPop, then: [
            countQ < fillPlusOne,
          ], orElse: [
            If(~fifoPush & fifoPop, then: [
              countQ < fillMinusOne,
            ]),
          ]),

          // I2S clock divider & shift engine
          If(~en, then: [
            divCntQ < Const(0, width: 16),
            bclkQ < 0,
            sdataQ < 0,
          ], orElse: [
            If(divHit, then: [
              divCntQ < Const(0, width: 16),
              bclkQ < ~bclkQ,
              If(bclkQ, then: [
                // Falling edge of BCLK: advance bit position and update LRCLK/SDATA
                bitPosQ < nextPos,
                If(loadLeft, then: [
                  // Start of Left word: LRCLK transitions 1->0 (1 BCLK ahead of MSB)
                  lrclkQ < 0,
                  curLeftQ < nextLeft,
                  shiftQ < nextLeft,
                  sdataQ < shiftQ[15], // Trailing LSB of previous Right word
                ], orElse: [
                  If(loadRight, then: [
                    // Start of Right word: LRCLK transitions 0->1 (1 BCLK ahead of MSB)
                    lrclkQ < 1,
                    curRightQ < nextRight,
                    shiftQ < nextRight,
                    sdataQ < shiftQ[15], // Trailing LSB of Left word
                  ], orElse: [
                    // Shift MSB first on bits 1..15 (L) and 17..31 (R)
                    sdataQ < shiftQ[15],
                    shiftQ < [shiftQ.slice(14, 0), Const(0)].swizzle(),
                  ]),
                ]),
              ]),
            ], orElse: [
              divCntQ < divCntQ + Const(1, width: 16),
            ]),
          ]),
        ]),
      ],
    );

    // Optional 1-bit first-order Sigma-Delta / PWM DAC fallback
    if (enablePwm) {
      final pwmAccL = Logic(name: 'pwm_acc_l', width: 17);
      final pwmAccR = Logic(name: 'pwm_acc_r', width: 17);
      // Convert signed PCM [-32768, 32767] to unsigned [0, 65535]
      final unsL = curLeftQ ^ Const(0x8000, width: 16);
      final unsR = curRightQ ^ Const(0x8000, width: 16);
      final sumL = [Const(0), pwmAccL.slice(15, 0)].swizzle() +
          [Const(0), unsL].swizzle();
      final sumR = [Const(0), pwmAccR.slice(15, 0)].swizzle() +
          [Const(0), unsR].swizzle();

      Sequential(
        clk,
        reset: resetActive,
        resetValues: {
          pwmAccL: Const(0, width: 17),
          pwmAccR: Const(0, width: 17),
        },
        [
          If(~en | softReset, then: [
            pwmAccL < Const(0, width: 17),
            pwmAccR < Const(0, width: 17),
          ], orElse: [
            pwmAccL < sumL,
            pwmAccR < sumR,
          ]),
        ],
      );
      pwmLOut <= (en & pwmAccL[16]);
      pwmROut <= (en & pwmAccR[16]);
    } else {
      pwmLOut <= Const(0);
      pwmROut <= Const(0);
    }

    // Status word: {underrun@15, wm@14, full@13, empty@12, 3'b0, fill[8:0]}
    final Logic fill9;
    if (countWidth >= 9) {
      fill9 = countQ.slice(8, 0);
    } else {
      fill9 = [Const(0, width: 9 - countWidth), countQ].swizzle();
    }
    final statWord = [
      underrunQ,
      isWm,
      isFull,
      isEmpty,
      Const(0, width: 3),
      fill9,
    ].swizzle();

    // MMIO read mux
    rdataOut <= mux(
      isCtrlSel,
      ctrlQ,
      mux(
        isStatSel,
        statWord,
        mux(
          isDivSel,
          divQ,
          Const(0, width: 16),
        ),
      ),
    );

    bclkOut <= bclkQ;
    lrclkOut <= lrclkQ;
    sdataOut <= sdataQ;
    wmIrqOut <= en & wmIrqEn & isWm;
  }
}
