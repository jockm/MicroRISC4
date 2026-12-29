// ==============================================================================
// FILE: hdl/mr4/lib/cpu_config.dart
// MicroRISC4 Modular Hardware Configuration Object
// ==============================================================================

import 'constants.dart';
import 'memory_factory.dart';

class CpuConfig {
  final int coreId;
  final bool enableCpuid;
  final bool enableCpuInfo;
  final bool enableUart;
  final bool enableCrossTraps;
  final bool? enableEpc;
  final bool enableShadowRegs;
  final bool enableMathAccel;
  final bool enableFpu;
  final bool enableFp4;
  final bool enableFp8;
  final bool enableBf16;
  final bool enableVec;
  final bool enableEth;
  final bool enableSpi;
  final bool enableNoc;
  final bool enableSleep;
  final bool enableLowPower;
  final bool enableConveyor;
  final int conveyorWords;
  final bool enableBanking;
  final int bankCount;
  final bool enableAudioOut;
  final bool enableAudioPwm;
  final int? audioFifoDepth;
  final bool? audioUseBram;
  final bool enableSdramCache;
  final bool isPipelined;
  final bool enable5Stage;
  final int pipelineDepth;
  final int btbEntries;
  final bool? usePrefixAdder;
  final int memReadLatency;
  final MemoryTarget memoryTarget;
  final int bootRomBase;
  final List<int>? bootRomWords;
  final String? sramMacroName;
  final SramPdk sramPdk;
  final bool sramInterleaved;
  final int sramDiv;
  final int l0BufferWords;
  final int clkFreqMhz;
  final int cpuVersionMajor;
  final int cpuVersionMinor;
  final int cpuCaps2;
  final int cacheLines;
  final int cacheLineWords;
  final int nocChannels;
  final int nocFifoDepth;
  final int trapTableBase;
  final int memWords;
  final int? localRamWords;
  final int iqAddrWidth;
  final bool bootRomPortBRead;

  const CpuConfig({
    this.coreId = 0,
    this.enableCpuid = true,
    this.enableCpuInfo = true,
    this.enableUart = true,
    this.enableCrossTraps = false,
    this.enableEpc,
    this.enableShadowRegs = true,
    this.enableMathAccel = false,
    this.enableFpu = false,
    this.enableFp4 = false,
    this.enableFp8 = false,
    this.enableBf16 = false,
    this.enableVec = false,
    this.enableEth = false,
    this.enableSpi = false,
    this.enableNoc = false,
    this.enableSleep = false,
    this.enableLowPower = false,
    this.enableConveyor = false,
    this.conveyorWords = MicroRISC4Constants.defaultConveyorWords,
    this.enableBanking = false,
    this.bankCount = MicroRISC4Constants.defaultBankCount,
    this.enableAudioOut = false,
    this.enableAudioPwm = false,
    this.audioFifoDepth,
    this.audioUseBram,
    this.enableSdramCache = false,
    this.isPipelined = true,
    this.enable5Stage = false,
    this.pipelineDepth = 4,
    this.btbEntries = 0,
    this.usePrefixAdder,
    this.memReadLatency = 2,
    this.memoryTarget = MemoryTarget.fpgaEcp5,
    this.bootRomBase = 0x0100,
    this.bootRomWords,
    this.sramMacroName,
    this.sramPdk = SramPdk.generic,
    this.sramInterleaved = false,
    this.sramDiv = 1,
    this.l0BufferWords = 16,
    this.clkFreqMhz = 48,
    this.cpuVersionMajor = MicroRISC4Constants.cpuVersionMajor,
    this.cpuVersionMinor = MicroRISC4Constants.cpuVersionMinor,
    this.cpuCaps2 = 0,
    this.cacheLines = 64,
    this.cacheLineWords = 8,
    this.nocChannels = 8,
    this.nocFifoDepth = 32,
    this.trapTableBase = 0x0100,
    this.memWords = 65536,
    this.localRamWords,
    this.iqAddrWidth = 3,
    this.bootRomPortBRead = true,
  });

  int get addrWidth => (memWords - 1).bitLength;
  int get memTop => memWords - 1;
  bool get hasEpc => enableEpc ?? enableCrossTraps;
  bool get hasPrefixAdder =>
      usePrefixAdder ?? (memoryTarget != MemoryTarget.fpgaEcp5);
  bool get use5Stage => enable5Stage || pipelineDepth >= 5;
  bool get use7Stage => pipelineDepth >= 7;
  bool get use8Stage => pipelineDepth == 8;

  /// Read-only CPU_VER (0x001B): {major[7:0], minor[7:0]}.
  int get cpuVersionWord =>
      ((cpuVersionMajor & 0xFF) << 8) | (cpuVersionMinor & 0xFF);

  /// Read-only CPU_CAPS (0x001C): primary 16-bit capability flags.
  int get cpuCapsWord =>
      (enableShadowRegs ? MicroRISC4Constants.capShadowRegs : 0) |
      (enableCpuid ? MicroRISC4Constants.capCpuid : 0) |
      (enableUart ? MicroRISC4Constants.capUart : 0) |
      (enableMathAccel ? MicroRISC4Constants.capMathAccel : 0) |
      (enableFpu ? MicroRISC4Constants.capFpu : 0) |
      (enableSpi ? MicroRISC4Constants.capSpi : 0) |
      (enableNoc ? MicroRISC4Constants.capNoc : 0) |
      (enableCrossTraps ? MicroRISC4Constants.capCrossTraps : 0) |
      (hasEpc ? MicroRISC4Constants.capEpcEret : 0) |
      (enableSdramCache ? MicroRISC4Constants.capSdramCache : 0) |
      (isPipelined ? MicroRISC4Constants.capPipelined : 0) |
      (enableFp4 ? MicroRISC4Constants.capFp4 : 0) |
      (enableFp8 ? MicroRISC4Constants.capFp8 : 0) |
      (enableBf16 ? MicroRISC4Constants.capBf16 : 0) |
      (enableVec ? MicroRISC4Constants.capVec : 0) |
      (enableEth ? MicroRISC4Constants.capEth : 0);

  /// Option B (ECP5 DP16KD BRAM, 512w) on FPGA; Option A (64w FF ring) on ASIC.
  bool get effectiveAudioUseBram =>
      audioUseBram ?? (memoryTarget == MemoryTarget.fpgaEcp5);

  /// Target-aware AudioOut TX FIFO depth.
  int get effectiveAudioFifoDepth =>
      audioFifoDepth ??
      (effectiveAudioUseBram
          ? MicroRISC4Constants.defaultAudioFifoDepthFpga
          : MicroRISC4Constants.defaultAudioFifoDepthAsic);

  /// Derived Memory Conveyor logical base (always pinned at top of 64K space).
  int get conveyorBase => MicroRISC4Constants.memDepth - conveyorWords;

  /// Read-only CPU_CAPS2 (0x001D): expansion capability word.
  int get cpuCaps2Word =>
      (cpuCaps2 |
          (enableSleep ? MicroRISC4Constants.cap2Sleep : 0) |
          (enableConveyor ? MicroRISC4Constants.cap2Conveyor : 0) |
          (enableBanking ? MicroRISC4Constants.cap2Banking : 0) |
          (enableAudioOut ? MicroRISC4Constants.cap2AudioI2s : 0)) &
      0xFFFF;

  /// Standalone core with standard peripherals.
  factory CpuConfig.standalone({bool enableMath = true}) => CpuConfig(
        coreId: 0,
        enableCpuid: false,
        enableUart: true,
        enableCrossTraps: false,
        enableMathAccel: enableMath,
      );

  /// Pipelined Compute / ALU Core: Math Accelerator enabled, no UART.
  factory CpuConfig.computeWorker(
          {required int coreId, int memWords = 16384}) =>
      CpuConfig(
        coreId: coreId,
        enableCpuid: true,
        enableUart: false,
        enableCrossTraps: true,
        enableMathAccel: true,
        memWords: memWords,
      );

  /// Lean I/O or Cache Controller Core: Minimal logic, no Math Accelerator.
  factory CpuConfig.leanWorker({required int coreId, int memWords = 1024}) =>
      CpuConfig(
        coreId: coreId,
        enableCpuid: true,
        enableUart: false,
        enableCrossTraps: true,
        enableMathAccel: false,
        memWords: memWords,
      );
}
