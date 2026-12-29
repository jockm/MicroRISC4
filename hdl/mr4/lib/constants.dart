// Remove: import 'package:rohd/rohd.dart';

abstract class MicroRISC4Constants {
  // Architectural Dimensions
  static const int dataWidth = 16;
  static const int addrWidth = 16;
  static const int byteWidth = 8;
  static const int regCount = 4;
  static const int regAddrWidth = 2;
  static const int memDepth = 65536;

  // Memory Map & Hardware Addresses
  static const int trapTableBase = 0xFFF0;
  static const int trapAlignAddr = 0xFFFF;
  static const int addrUartRx   = 0x000E;
  static const int addrUartTx   = 0x000F;
  static const int addrCpuVer   = 0x001B; // RO: {major[7:0], minor[7:0]} (v0.1 = 0x0001)
  static const int addrCpuCaps  = 0x001C; // RO: Primary 16-bit CPU capability bitmask
  static const int addrCpuCaps2 = 0x001D; // RO: Expansion capability word (b0 = Sleep/PWR_CTRL)
  static const int addrEpc      = 0x001E; // R/W: Hardware Exception Program Counter (EPC)
  static const int addrPwrCtrl  = 0x001F; // R/W: Power & Sleep Control Register (CPU_CAPS2.b0)
  static const int opEretByte   = 0x0F;   // 1-byte ERET instruction (PC <- EPC, preserves R0..R3)

  // CPU_CAPS2 (0x001D) Expansion Capability Bits
  static const int cap2Sleep    = 1 << 0; // 0x0001: Hardware core sleep (PWR_CTRL) + wake
  static const int cap2Conveyor = 1 << 1; // 0x0002: Zero-copy rotating Memory Conveyor @ 0x002C-0x002F
  static const int cap2Banking  = 1 << 2; // 0x0004: 4x16K-word Bank Switching / Simple MMU @ 0x0060-0x0063
  static const int cap2AudioI2s = 1 << 3; // 0x0008: Audio I2S/PWM TX FIFO @ 0x0068-0x006B (core N-1)

  // PWR_CTRL (0x001F) Bit Definitions
  static const int pwrSleepReq    = 1 << 0; // W: 1 = enter sleep after store (auto-clears on wake)
  static const int pwrWakeNocRx   = 1 << 1; // R/W: 1 = wake on NoC RX FIFO non-empty
  static const int pwrWakeTrap14  = 1 << 2; // R/W: 1 = wake on NoC Mailbox / Trap 14 (ext_trap_req)
  static const int pwrWakeUartRx  = 1 << 3; // R/W: 1 = wake on UART RX valid
  static const int pwrWakeTimer   = 1 << 4; // R/W: 1 = wake on optional external wake_timer pin
  static const int pwrLastWakeShift = 8;    // R: LAST_WAKE_SRC[11:8] (b8=NoC RX, b9=Trap14, b10=UART, b11=Timer)

  // Architectural Version & CPU_CAPS (0x001C) Bit Definitions
  static const int cpuVersionMajor = 0;
  static const int cpuVersionMinor = 1;
  static const int capShadowRegs   = 1 << 0;  // 0x0001: Hardware shadow regs + XCHG
  static const int capCpuid        = 1 << 1;  // 0x0002: Hardware CPUID @ 0x000D
  static const int capUart         = 1 << 2;  // 0x0004: Hardware UART @ 0x000E-0x000F
  static const int capMathAccel    = 1 << 3;  // 0x0008: Integer Math Accelerator @ 0x0010-0x0016
  static const int capFpu          = 1 << 4;  // 0x0010: Hardware Floating-Point Unit (FPU)
  static const int capSpi          = 1 << 5;  // 0x0020: Hardware SPI Master @ 0x0018-0x001A
  static const int capNoc          = 1 << 6;  // 0x0040: Lean Ring NoC @ 0x0020-0x002A
  static const int capCrossTraps   = 1 << 7;  // 0x0080: Async cross-core Trap 14
  static const int capEpcEret      = 1 << 8;  // 0x0100: Hardware EPC (0x001E) + ERET (0x0F)
  static const int capSdramCache   = 1 << 9;  // 0x0200: External SDRAM I/D Cache subsystem
  static const int capPipelined    = 1 << 10; // 0x0400: 4-stage pipelined CpuCore
  static const int capFp4          = 1 << 11; // 0x0800: OCP MXFP4 (E2M1) fp4x4 SIMD & dot-product unit @ 0x0038-0x003C
  static const int capVec          = 1 << 12; // 0x1000: SRAM-Streaming Vector Engine (fp4x4 & f16 DMA) @ 0x0040-0x0047
  static const int capEth          = 1 << 13; // 0x2000: Hardware Ethernet MAC (RGMII + MDIO) @ 0x0048-0x004F
  static const int capFp8          = 1 << 14; // 0x4000: OCP FP8 (E4M3FN/E5M2) fp8x2 SIMD & dot @ 0x0050-0x0054
  static const int capBf16         = 1 << 15; // 0x8000: Brain Float16 (BF16) IEEE RNE unit @ 0x0058-0x005C

  // Lean Direct-Addressed NoC Ring & Doorbell MMIO Registers (0x0020-0x002A)
  static const int addrNocTxData    = 0x0020; // W: send 16-bit DATA word to dstCore
  static const int addrNocDstCore   = 0x0021; // R/W: target destination core ID
  static const int addrNocSelCh     = 0x0021; // Legacy alias for addrNocDstCore
  static const int addrNocRxData    = 0x0022; // R: pop word from shared RX FIFO
  static const int addrNocRxStat    = 0x0023; // R: status flags + rx_count[15:8]
  static const int addrNocRxTryR    = 0x0024; // R: non-blocking pop (0 if empty)
  static const int addrNocMboxSend  = 0x0025; // W: send doorbell/MBOX (fires Trap 14)
  static const int addrNocMboxData  = 0x0026; // R: pop doorbell payload (clears trap)
  static const int addrNocMboxSrc   = 0x0027; // R: sender core ID of doorbell
  static const int addrNocChCfg0    = 0x0028; // Reserved (unused in direct ring)
  static const int addrNocChCfg1    = 0x0029; // Reserved (unused in direct ring)
  static const int addrNocInfo      = 0x002A; // R: {fifoDepth[7:0], numCores[7:0]} or {H[3:0], W[3:0], N[7:0]}
  static const int addrNocBcastSend = 0x002B; // W: broadcast 16-bit word via Hardware Boot Wave (Tile 0 -> all workers)

  // Memory Conveyor MMIO Registers (0x002C-0x002F, CPU_CAPS2.b1, SDRAM-cached cores only)
  static const int addrConvCtrl     = 0x002C; // W: b0=READY, b1=FLUSH, b2=ABORT/RESET
  static const int addrConvStat     = 0x002D; // R: b0=READY_Q, b1=BUSY, b2=STEP_PULSE, [15:8]=SLOT_IDX
  static const int addrConvBase     = 0x002E; // R: logical window base (MEM_WORDS - conveyorWords)
  static const int addrConvEpoch    = 0x002F; // R: monotonic 16-bit step epoch counter

  // Bank Switching / Simple MMU MMIO Registers (0x0060-0x0063, CPU_CAPS2.b2)
  static const int addrBankSel0     = 0x0060; // R/W: physical 16K bank for 0x0000-0x3FFF (reset 0)
  static const int addrBankSel1     = 0x0061; // R/W: physical 16K bank for 0x4000-0x7FFF (reset 1)
  static const int addrBankSel2     = 0x0062; // R/W: physical 16K bank for 0x8000-0xBFFF (reset 2)
  static const int addrBankSel3     = 0x0063; // R/W: physical 16K bank for 0xC000-0xFFFF (reset 3)
  static const int bankWindowWords  = 16384;
  static const int defaultBankCount = 16;     // 16 x 16K words = 512 KB/core

  // Audio Output Peripheral (I2S Master TX + optional PWM/Sigma-Delta, 0x0068-0x006B, CPU_CAPS2.b3)
  static const int addrAudioData       = 0x0068; // W: Push mono or interleaved L/R 16-bit PCM sample
  static const int addrAudioCtrl       = 0x0069; // R/W: b0=EN, b1=STEREO, b2=OFFSET_BIN, b3=WM_IRQ, b4=RESET
  static const int addrAudioStat       = 0x006A; // R/W1C: [8:0]=fill, b12=EMPTY, b13=FULL, b14=WM, b15=UNDERRUN
  static const int addrAudioDiv        = 0x006B; // R/W: Half-BCLK clock divider (0 uses default)
  static const int audioCtrlEn         = 1 << 0;
  static const int audioCtrlStereo     = 1 << 1;
  static const int audioCtrlOffsetBin  = 1 << 2;
  static const int audioCtrlWmIrq      = 1 << 3;
  static const int audioCtrlReset      = 1 << 4;
  static const int audioStatEmpty      = 1 << 12;
  static const int audioStatFull       = 1 << 13;
  static const int audioStatWm         = 1 << 14;
  static const int audioStatUnderrun   = 1 << 15;
  static const int defaultAudioFifoDepth     = 64;  // Portable ASIC/FF fallback default
  static const int defaultAudioFifoDepthAsic = 64;  // Option A: compact FF ring buffer (no SRAM macro)
  static const int defaultAudioFifoDepthFpga = 512; // Option B: 1x ECP5 DP16KD BRAM (16ms mono / 8ms stereo @ 32 kHz)
  static const int defaultAudioDiv           = 24;  // ~31.25 kHz LRCLK @ 48 MHz (32 BCLKs/frame)
  static const int convCtrlReady    = 1 << 0;
  static const int convCtrlFlush    = 1 << 1;
  static const int convCtrlReset    = 1 << 2;
  static const int convStatReady    = 1 << 0;
  static const int convStatBusy     = 1 << 1;
  static const int convStatStep     = 1 << 2;
  static const int convSlotShift    = 8;
  static const int defaultConveyorWords = 1024;

  // Compact IEEE-754 Binary16 (fp16) FPU Accelerator MMIO (0x0030-0x0034, CPU_CAPS.b4)
  static const int addrFpuA         = 0x0030; // R/W: Operand A (fp16 or int16/uint16)
  static const int addrFpuB         = 0x0031; // R/W: Operand B (fp16)
  static const int addrFpuCmdStat   = 0x0032; // W: cmd[3:0] (b15 clears flags); R: {flags[4:0], busy}
  static const int addrFpuRes       = 0x0033; // R:   16-bit result
  static const int addrFpuFlags     = 0x0034; // R/W: sticky flags {NV, DZ, OF, UF, NX}

  // OCP MXFP4 (E2M1) 4-Lane SIMD & Fused Dot-Product Accelerator MMIO (0x0038-0x003C, CPU_CAPS.b11)
  static const int addrFp4A         = 0x0038; // R/W: Packed fp4x4 operand A (or f16 for F16_TO_FP4/PACK)
  static const int addrFp4B         = 0x0039; // R/W: Packed fp4x4 operand B (or lane idx [1:0])
  static const int addrFp4CmdStat   = 0x003A; // W: {lane[1:0]@5:4, cmd[3:0]}; R: {15'b0, busy}
  static const int addrFp4Res       = 0x003B; // R:   16-bit result (fp4x4, scalar fp4, or f16)
  static const int addrFp4Acc       = 0x003C; // R/W: Running IEEE-754 f16 accumulator for DOT_ACC

  // SRAM-Streaming Vector Engine MMIO (0x0040-0x0047, CPU_CAPS.b12)
  static const int addrVecDst       = 0x0040; // R/W: Destination SRAM word address
  static const int addrVecSrcA      = 0x0041; // R/W: Source A SRAM word address
  static const int addrVecSrcB      = 0x0042; // R/W: Source B SRAM word address (or scalar)
  static const int addrVecLen       = 0x0043; // R/W: Vector length in words (0 = no-op)
  static const int addrVecCmdStat   = 0x0044; // W: {clr_acc@15, cmd[3:0]}; R: {15'b0, busy}
  static const int addrVecAcc       = 0x0045; // R/W: IEEE-754 f16 accumulator (DOT result/bias)
  static const int addrVecStride    = 0x0046; // R/W: {stride_b[7:0], stride_a[7:0]} (reset 0x0101)
  static const int addrVecDstStride = 0x0047; // R/W: Destination stride[7:0] (reset 0x0001)

  // RGMII Gigabit/100M Ethernet MAC + MDIO MMIO (0x0048-0x004F, CPU_CAPS.b13)
  static const int addrEthCtrlStat  = 0x0048; // R/W: Control/Status ({speed1000_est@15, ..., tx_busy@4, tx_ovf@3, rx_ovf@2, tx_rdy@1, rx_avail@0})
  static const int addrEthRxLen     = 0x0049; // R: Front RX frame len (bytes); W: pop/discard front RX frame
  static const int addrEthData      = 0x004A; // R: Pop/advance RX word; W: push TX word
  static const int addrEthTxLen     = 0x004B; // W: Trigger TX of frame byte length (14..1514)
  static const int addrEthMac0      = 0x004C; // R/W: MAC bytes [1:0] LE (reset 0x4D02)
  static const int addrEthMac1      = 0x004D; // R/W: MAC bytes [3:2] LE (reset 0x3452)
  static const int addrEthMac2      = 0x004E; // R/W: MAC bytes [5:4] LE (reset 0x0100)
  static const int addrEthMdio      = 0x004F; // W: {mdio_oe@2, mdio_o@1, mdc@0}; R: {mdio_i@15, 12'b0, oe, o, mdc}

  // OCP FP8 (E4M3FN / E5M2) 2-Lane SIMD & Dot-Product Accelerator MMIO (0x0050-0x0054, CPU_CAPS.b14)
  static const int addrFp8A         = 0x0050; // R/W: Packed fp8x2 operand A (or f16 for convert/pack)
  static const int addrFp8B         = 0x0051; // R/W: Packed fp8x2 operand B (or lane selector [0])
  static const int addrFp8CmdStat   = 0x0052; // W: {fmt@6, lane@4, cmd[3:0]}; R: {15'b0, busy}
  static const int addrFp8Res       = 0x0053; // R:   16-bit result (fp8x2, scalar fp8, or f16)
  static const int addrFp8Acc       = 0x0054; // R/W: Running IEEE-754 f16 accumulator for DOT_ACC

  // Brain Float16 (BF16) Accelerator MMIO (0x0058-0x005C, CPU_CAPS.b15)
  static const int addrBf16A        = 0x0058; // R/W: Operand A (bf16 or int16/uint16)
  static const int addrBf16B        = 0x0059; // R/W: Operand B (bf16)
  static const int addrBf16CmdStat  = 0x005A; // W: {clr_flags@15, cmd[3:0]}; R: {10'b0, flags[4:0], busy}
  static const int addrBf16Res      = 0x005B; // R:   16-bit result
  static const int addrBf16Flags    = 0x005C; // R/W: sticky flags {NV, DZ, OF, UF, NX}

  // Primary Opcodes (Bits [7:4])
  static const int opLdReg      = 0x0;
  static const int opLdImm4     = 0x1;
  static const int opLdPeek     = 0x2;
  static const int opLdPoke     = 0x3;
  static const int opLdPostinc  = 0x4;
  static const int opLdPredec   = 0x5;
  static const int opAdd        = 0x6;
  static const int opSub        = 0x7;
  static const int opOr         = 0x8;
  static const int opXor        = 0x9;
  static const int opAnd        = 0xA;
  static const int opShift      = 0xB;
  static const int opRotIncDec  = 0xC;
  static const int opJmpZ       = 0xD;
  static const int opJmpM       = 0xE;
  static const int opJmpSpecial = 0xF;

  // Sub-Opcodes
  static const int subShiftL    = 0x0;
  static const int subShiftR    = 0x1;
  static const int subShiftAr   = 0x2;
  static const int subShiftXchg = 0x3;

  static const int subRotL      = 0x0;
  static const int subRotR      = 0x1;
  static const int subInc       = 0x2;
  static const int subDec       = 0x3;

  static const int subJmp       = 0x0;
  static const int subLink      = 0x1;
  static const int subPush8     = 0x2;
  static const int subTrap      = 0x3;

  // FSM Control States
  static const int stReset      = 0x0;
  static const int stFetch      = 0x1;
  static const int stExec       = 0x2;
  static const int stMemRd      = 0x3;
  static const int stTrapRd     = 0x4;

  // Slot Tracking
  static const int slotByte0    = 0x0;
  static const int slotByte1    = 0x1;
}