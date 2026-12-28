// ==============================================================================
// FILE: hdl/mr4/lib/cpu_core.dart
// MicroRISC4 16-Bit CPU Core Architecture (Track C.3: 4-Stage In-Order Pipeline)
// Stages: IF (Prefetch Ring) -> ID/RF (Decode + WB->ID) -> EX (WB->EX + ALU) -> WB
// Parallel Non-Blocking Port B Memory/MMIO/DCache Unit + Configurable Latency
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'clock_gate.dart';
import 'constants.dart';
import 'cpu_config.dart';
import 'fpu16_accelerator.dart';
import 'fp4x4_accelerator.dart';
import 'fp8x2_accelerator.dart';
import 'bf16_accelerator.dart';
import 'vector_engine.dart';
import 'math_accelerator.dart';
import 'memory_factory.dart';
import 'prefix_adder.dart';
import 'reset_repeater.dart';
import 'spi_master.dart';

class CpuCore extends Module {
  final CpuConfig config;
  late final DualPortMemory ram;

  // Parallel Memory / MMIO / DCache Unit States
  static const int _memIdle = 0;
  static const int _memWait1 = 1;
  static const int _memWait2 = 2;
  static const int _memWb = 3;

  // External SDRAM I-Cache Fetch States
  static const int _extIfIdle = 0;
  static const int _extIfReq = 1;
  static const int _extIfWait = 2;

  CpuCore({
    required Logic clk,
    required Logic rstN,
    Logic? mmioRxData,
    Logic? mmioTxStatus,
    Logic? extTrapReq,
    Logic? extTrapNum,
    Logic? spiMiso,
    Logic? nocRdata,
    Logic? ethRdata,
    Logic? audioRdata,
    Logic? wakeNocRx,
    Logic? wakeTimer,
    Logic? icReqReady,
    Logic? icRespValid,
    Logic? icRespData,
    Logic? dcReqReady,
    Logic? dcRespValid,
    Logic? dcRespData,
    Logic? coreIdIn,
    this.config = const CpuConfig(),
    String? initHexFile,
    Map<int, int>? initialMemory,
    bool enableIqBypass = true,
    super.name = 'cpu_core',
  }) {
    assert(config.memReadLatency == 1 || config.memReadLatency == 2,
        'memReadLatency must be 1 (ASIC SRAM) or 2 (ECP5 TdpBram)');
    assert(
        config.pipelineDepth == 4 ||
            config.pipelineDepth == 5 ||
            config.pipelineDepth == 7 ||
            config.pipelineDepth == 8,
        'pipelineDepth must be 4, 5, 7, or 8');
    assert(
        config.btbEntries == 0 ||
            config.btbEntries == 16 ||
            config.btbEntries == 32,
        'btbEntries must be 0 (disabled), 16, or 32');

    final use5Stage = config.use5Stage;
    final use7Stage = config.use7Stage;
    final use8Stage = config.use8Stage;
    final usePrefix = config.hasPrefixAdder;
    final useBtb = config.btbEntries > 0;
    final btbEntries = config.btbEntries;
    final btbAw = btbEntries == 32 ? 5 : 4;
    final btbTagHi = (config.enableSdramCache && config.memWords < 65536)
        ? 15
        : (config.addrWidth > btbAw ? config.addrWidth - 1 : btbAw);
    final btbTagWidth = btbTagHi - btbAw + 1;
    // BTB SmallRam entry layout: {target[15:0], slot[0], tag[btbTagWidth-1:0]}
    final btbEntryWidth = 16 + 1 + btbTagWidth;

    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    final Logic? coreIdPort = coreIdIn != null
        ? addInput('core_id_in', coreIdIn, width: coreIdIn.width)
        : null;

    // Conditional Peripheral Inputs
    final Logic rxData;
    final Logic txStatus;
    if (config.enableUart) {
      rxData = addInput('mmio_rx_data', mmioRxData ?? Const(0, width: 16),
          width: 16);
      txStatus = addInput('mmio_tx_status', mmioTxStatus ?? Const(0, width: 16),
          width: 16);
    } else {
      rxData = Const(0, width: 16);
      txStatus = Const(0, width: 16);
    }

    final Logic crossTrapReq;
    final Logic crossTrapNum;
    if (config.enableCrossTraps) {
      crossTrapReq = addInput('ext_trap_req', extTrapReq ?? Const(0));
      crossTrapNum =
          addInput('ext_trap_num', extTrapNum ?? Const(0, width: 4), width: 4);
    } else {
      crossTrapReq = Const(0);
      crossTrapNum = Const(0, width: 4);
    }

    final Logic spiMisoIn;
    if (config.enableSpi) {
      spiMisoIn = addInput('spi_miso', spiMiso ?? Const(1));
    } else {
      spiMisoIn = Const(1);
    }

    final Logic nocRdataIn;
    if (config.enableNoc) {
      nocRdataIn = addInput('mmio_noc_rdata', nocRdata ?? Const(0, width: 16),
          width: 16);
    } else {
      nocRdataIn = Const(0, width: 16);
    }

    final Logic ethRdataIn;
    if (config.enableEth) {
      ethRdataIn = addInput('mmio_eth_rdata', ethRdata ?? Const(0, width: 16),
          width: 16);
    } else {
      ethRdataIn = Const(0, width: 16);
    }

    final Logic audioRdataIn;
    if (config.enableAudioOut) {
      audioRdataIn = addInput(
          'mmio_audio_rdata', audioRdata ?? Const(0, width: 16),
          width: 16);
    } else {
      audioRdataIn = Const(0, width: 16);
    }

    final useExtCache = config.enableSdramCache && config.memWords < 65536;
    final Logic icReqReadyIn;
    final Logic icRespValidIn;
    final Logic icRespDataIn;
    final Logic dcReqReadyIn;
    final Logic dcRespValidIn;
    final Logic dcRespDataIn;
    final Logic? icReqValidOut;
    final Logic? icReqAddrOut;
    final Logic? dcReqValidOut;
    final Logic? dcReqWeOut;
    final Logic? dcReqAddrOut;
    final Logic? dcReqWdataOut;
    if (useExtCache) {
      icReqReadyIn = addInput('ic_req_ready', icReqReady ?? Const(1));
      icRespValidIn = addInput('ic_resp_valid', icRespValid ?? Const(0));
      icRespDataIn = addInput(
          'ic_resp_data', icRespData ?? Const(0, width: 16),
          width: 16);
      dcReqReadyIn = addInput('dc_req_ready', dcReqReady ?? Const(1));
      dcRespValidIn = addInput('dc_resp_valid', dcRespValid ?? Const(0));
      dcRespDataIn = addInput(
          'dc_resp_data', dcRespData ?? Const(0, width: 16),
          width: 16);
      icReqValidOut = addOutput('ic_req_valid');
      icReqAddrOut = addOutput('ic_req_addr', width: 16);
      dcReqValidOut = addOutput('dc_req_valid');
      dcReqWeOut = addOutput('dc_req_we');
      dcReqAddrOut = addOutput('dc_req_addr', width: 16);
      dcReqWdataOut = addOutput('dc_req_wdata', width: 16);
    } else {
      icReqReadyIn = Const(1);
      icRespValidIn = Const(0);
      icRespDataIn = Const(0, width: 16);
      dcReqReadyIn = Const(1);
      dcRespValidIn = Const(0);
      dcRespDataIn = Const(0, width: 16);
      icReqValidOut = null;
      icReqAddrOut = null;
      dcReqValidOut = null;
      dcReqWeOut = null;
      dcReqAddrOut = null;
      dcReqWdataOut = null;
    }

    final spiSck = config.enableSpi ? addOutput('spi_sck') : null;
    final spiMosi = config.enableSpi ? addOutput('spi_mosi') : null;
    final spiCsN = config.enableSpi ? addOutput('spi_cs_n') : null;

    // Optional Sleep / Wake Interface (Track 7.1b, gated by CpuConfig.enableSleep)
    final Logic wakeNocRxIn = config.enableSleep
        ? addInput('wake_noc_rx', wakeNocRx ?? Const(0))
        : Const(0);
    final Logic wakeTimerIn = config.enableSleep
        ? addInput('wake_timer', wakeTimer ?? Const(0))
        : Const(0);
    final Logic? sleepingOut =
        config.enableSleep ? addOutput('sleeping') : null;

    // Module Outputs
    final rxPop = addOutput('mmio_rx_pop');
    final txData = addOutput('mmio_tx_data', width: 8);
    final txStrobe = addOutput('mmio_tx_strobe');
    final extTrapAckOut = addOutput('ext_trap_ack');
    final debugPc = addOutput('debug_pc', width: 16);

    // =========================================================================
    // Architectural & Shadow Registers (committed in WB stage)
    // =========================================================================
    final r = List.generate(4, (i) => Logic(name: 'r$i', width: 16));
    final shadowR =
        List.generate(4, (i) => Logic(name: 'shadow_r$i', width: 16));
    final epcQ = Logic(name: 'epc_q', width: 16);

    // Dual-Port Memory Interface Signals (registered at IF / EX->MEM boundaries)
    final portAAddr = Logic(name: 'port_a_addr', width: 16);
    final portAEn = Logic(name: 'port_a_en');
    final portARdata = Logic(name: 'port_a_rdata', width: 16);

    final portBAddr = Logic(name: 'port_b_addr', width: 16);
    final portBWdata = Logic(name: 'port_b_wdata', width: 16);
    final portBWe = Logic(name: 'port_b_we');
    final portBEn = Logic(name: 'port_b_en');
    final portBRdata = Logic(name: 'port_b_rdata', width: 16);

    // Expose Port B bus for external peripherals / multi-core glue
    final portBAddrOut = addOutput('port_b_addr_out', width: 16);
    final portBWdataOut = addOutput('port_b_wdata_out', width: 16);
    final portBWeOut = addOutput('port_b_we_out');
    final portBEnOut = addOutput('port_b_en_out');
    portBAddrOut <= portBAddr;
    portBWdataOut <= portBWdata;
    portBWeOut <= portBWe;
    portBEnOut <= portBEn;

    // =========================================================================
    // Low MMIO Decodes (shared upper-10-bit zero check -> 2 LUT4 levels)
    // =========================================================================
    final isMmioPage = portBAddr.slice(15, 6).eq(Const(0, width: 10));
    final mmioOff = portBAddr.slice(5, 0);
    final isMmioCpuid = config.enableCpuid
        ? (isMmioPage & mmioOff.eq(Const(0x0D, width: 6)))
        : Const(0);
    final isMmioRx = config.enableUart
        ? (isMmioPage &
            mmioOff.eq(Const(MicroRISC4Constants.addrUartRx, width: 6)))
        : Const(0);
    final isMmioTx = config.enableUart
        ? (isMmioPage &
            mmioOff.eq(Const(MicroRISC4Constants.addrUartTx, width: 6)))
        : Const(0);
    final hasEpc = config.hasEpc;
    final isMmioCpuVer = config.enableCpuInfo
        ? (isMmioPage &
            mmioOff.eq(Const(MicroRISC4Constants.addrCpuVer, width: 6)))
        : Const(0);
    final isMmioCpuCaps = config.enableCpuInfo
        ? (isMmioPage &
            mmioOff.eq(Const(MicroRISC4Constants.addrCpuCaps, width: 6)))
        : Const(0);
    final isMmioCpuCaps2 = config.enableCpuInfo
        ? (isMmioPage &
            mmioOff.eq(Const(MicroRISC4Constants.addrCpuCaps2, width: 6)))
        : Const(0);
    final isMmioEpc = hasEpc
        ? (isMmioPage &
            mmioOff.eq(Const(MicroRISC4Constants.addrEpc, width: 6)))
        : Const(0);
    final isMmioPwrCtrl = config.enableSleep
        ? (isMmioPage &
            mmioOff.eq(Const(MicroRISC4Constants.addrPwrCtrl, width: 6)))
        : Const(0);

    // Always-On Core Sleep & Wake Controller (Track 7.1b)
    final resetActive = ~rstN;
    final Logic sleepQ = config.enableSleep ? Logic(name: 'sleep_q') : Const(0);
    final Logic pwrCtrlRdata;
    if (config.enableSleep) {
      final wakeMaskQ = Logic(name: 'wake_mask_q', width: 4);
      final lastWakeSrcQ = Logic(name: 'last_wake_src_q', width: 4);
      final pwrCtrlWr = portBEn & portBWe & isMmioPwrCtrl;
      final effWakeMask = mux(pwrCtrlWr, portBWdata.slice(4, 1), wakeMaskQ);
      final rawWakeUartRx =
          config.enableUart ? rxData.slice(15, 15) : Const(0);
      final wakeVector = [
        effWakeMask[3] & wakeTimerIn,
        effWakeMask[2] & rawWakeUartRx,
        effWakeMask[1] & crossTrapReq,
        effWakeMask[0] & wakeNocRxIn,
      ].swizzle();
      final anyWake = wakeVector.neq(Const(0, width: 4));

      Sequential(
        clk,
        reset: resetActive,
        resetValues: {
          sleepQ: Const(0, width: 1),
          wakeMaskQ: Const(0, width: 4),
          lastWakeSrcQ: Const(0, width: 4),
        },
        [
          If(pwrCtrlWr, then: [
            wakeMaskQ < portBWdata.slice(4, 1),
          ]),
          If(sleepQ, then: [
            If(anyWake, then: [
              sleepQ < 0,
              lastWakeSrcQ < wakeVector,
            ]),
          ], orElse: [
            If(pwrCtrlWr & portBWdata[0], then: [
              If(anyWake, then: [
                lastWakeSrcQ < wakeVector,
              ], orElse: [
                sleepQ < 1,
              ]),
            ]),
          ]),
        ],
      );

      pwrCtrlRdata = [
        Const(0, width: 4),
        lastWakeSrcQ,
        Const(0, width: 3),
        wakeMaskQ,
        Const(0, width: 1),
      ].swizzle();
      sleepingOut! <= sleepQ;
    } else {
      pwrCtrlRdata = Const(0, width: 16);
    }

    // Glitch-free gated core clock when enableSleep=true; plain clk when false
    final Logic coreClk = config.enableSleep
        ? ClockGate(
            clk: clk,
            en: resetActive | (~sleepQ),
            name: '${name}_core_icg',
          ).gclk
        : clk;

    // Helper for opt-in event-driven accelerator clock gating (Track 7.1b)
    Logic gateAccelClk(String tag, Logic addrSel, {Logic? busy}) {
      if (!config.enableSleep) return clk;
      final active = (portBEn & addrSel) | (busy ?? Const(0));
      return ClockGate(
        clk: clk,
        en: resetActive | ((~sleepQ) & active),
        name: '${name}_${tag}_icg',
      ).gclk;
    }

    // Math Accelerator Conditional Instantiation
    Logic? mathRdata;
    Logic? mathMatch;
    if (config.enableMathAccel) {
      final mathBusyWire = Logic(name: 'math_busy_wire');
      final mathAddrSel = isMmioPage &
          mmioOff.gte(Const(0x10, width: 6)) &
          mmioOff.lte(Const(0x16, width: 6));
      final mathUnit = MathAccelerator(
        clk: gateAccelClk('math', mathAddrSel, busy: mathBusyWire),
        rstN: rstN,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
      );
      mathBusyWire <= mathUnit.busy;
      mathRdata = mathUnit.rdata;
      mathMatch = mathUnit.match;
    }
    final isMathMatch =
        (config.enableMathAccel && mathMatch != null) ? mathMatch : Const(0);

    // Compact IEEE-754 binary16 (fp16) FPU Conditional Instantiation (0x0030-0x0034)
    Logic? fpuRdata;
    Logic? fpuMatch;
    if (config.enableFpu) {
      final fpuBusyWire = Logic(name: 'fpu_busy_wire');
      final fpuAddrSel = isMmioPage &
          mmioOff.gte(Const(MicroRISC4Constants.addrFpuA, width: 6)) &
          mmioOff.lte(Const(MicroRISC4Constants.addrFpuFlags, width: 6));
      final fpuUnit = Fpu16Accelerator(
        clk: gateAccelClk('fpu16', fpuAddrSel, busy: fpuBusyWire),
        rstN: rstN,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
      );
      fpuBusyWire <= fpuUnit.busy;
      fpuRdata = fpuUnit.rdata;
      fpuMatch = fpuUnit.match;
    }
    final isFpuMatch =
        (config.enableFpu && fpuMatch != null) ? fpuMatch : Const(0);

    // OCP MXFP4 (E2M1) 4-Lane SIMD & Fused Dot-Product Unit (0x0038-0x003C)
    Logic? fp4Rdata;
    Logic? fp4Match;
    if (config.enableFp4) {
      final fp4AddrSel = isMmioPage &
          mmioOff.gte(Const(MicroRISC4Constants.addrFp4A, width: 6)) &
          mmioOff.lte(Const(MicroRISC4Constants.addrFp4Acc, width: 6));
      final fp4Unit = Fp4x4Accelerator(
        clk: gateAccelClk('fp4', fp4AddrSel),
        rstN: rstN,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
      );
      fp4Rdata = fp4Unit.rdata;
      fp4Match = fp4Unit.match;
    }
    final isFp4Match =
        (config.enableFp4 && fp4Match != null) ? fp4Match : Const(0);

    // OCP FP8 (E4M3FN / E5M2) 2-Lane SIMD & Dot-Product Unit (0x0050-0x0054)
    Logic? fp8Rdata;
    Logic? fp8Match;
    if (config.enableFp8) {
      final fp8AddrSel = portBAddr.slice(15, 3).eq(
          Const((MicroRISC4Constants.addrFp8A >> 3) & 0x1FFF, width: 13));
      final fp8Unit = Fp8x2Accelerator(
        clk: gateAccelClk('fp8', fp8AddrSel),
        rstN: rstN,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
      );
      fp8Rdata = fp8Unit.rdata;
      fp8Match = fp8Unit.match;
    }
    final isFp8Match =
        (config.enableFp8 && fp8Match != null) ? fp8Match : Const(0);

    // Brain Float16 (BF16) Coprocessor (0x0058-0x005C)
    Logic? bf16Rdata;
    Logic? bf16Match;
    if (config.enableBf16) {
      final bf16AddrSel = portBAddr.slice(15, 3).eq(
          Const((MicroRISC4Constants.addrBf16A >> 3) & 0x1FFF, width: 13));
      final bf16Unit = Bf16Accelerator(
        clk: gateAccelClk('bf16', bf16AddrSel),
        rstN: rstN,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
      );
      bf16Rdata = bf16Unit.rdata;
      bf16Match = bf16Unit.match;
    }
    final isBf16Match =
        (config.enableBf16 && bf16Match != null) ? bf16Match : Const(0);

    // SRAM-Streaming Vector Engine Conditional Instantiation (0x0040-0x0047)
    Logic? vecRdata;
    Logic? vecMatch;
    Logic? vecDmaEn;
    Logic? vecDmaWe;
    Logic? vecDmaAddr;
    Logic? vecDmaWdata;
    final vecDmaGrantSig = config.enableVec ? Logic(name: 'vec_dma_grant') : null;
    if (config.enableVec) {
      final vecBusyWire = Logic(name: 'vec_busy_wire');
      final vecAddrSel = portBAddr.slice(15, 3).eq(
          Const((MicroRISC4Constants.addrVecDst >> 3) & 0x1FFF, width: 13));
      final vecUnit = VectorEngine(
        clk: gateAccelClk('vec', vecAddrSel, busy: vecBusyWire),
        rstN: rstN,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
        dmaGrant: vecDmaGrantSig!,
        dmaRdata: portBRdata,
        memReadLatency: config.memReadLatency,
      );
      vecBusyWire <= vecUnit.busy;
      vecRdata = vecUnit.rdata;
      vecMatch = vecUnit.match;
      vecDmaEn = vecUnit.dmaEn;
      vecDmaWe = vecUnit.dmaWe;
      vecDmaAddr = vecUnit.dmaAddr;
      vecDmaWdata = vecUnit.dmaWdata;
    }
    final isVecMatch =
        (config.enableVec && vecMatch != null) ? vecMatch : Const(0);

    // SPI Master Conditional Instantiation
    Logic? spiRdata;
    Logic? spiMatch;
    if (config.enableSpi) {
      final spiUnit = SpiMaster(
        clk: clk,
        rstN: rstN,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
        spiMiso: spiMisoIn,
        slowHalfDiv: SpiMaster.slowHalfDivForMhz(config.clkFreqMhz),
        fastHalfDiv: SpiMaster.fastHalfDivForMhz(config.clkFreqMhz),
      );
      spiRdata = spiUnit.rdata;
      spiMatch = spiUnit.match;
      spiSck! <= spiUnit.spiSck;
      spiMosi! <= spiUnit.spiMosi;
      spiCsN! <= spiUnit.spiCsN;
    }
    final isSpiMatch =
        (config.enableSpi && spiMatch != null) ? spiMatch : Const(0);

    final isNocMatch = config.enableNoc
        ? (isMmioPage &
            mmioOff.gte(Const(MicroRISC4Constants.addrNocTxData, width: 6)) &
            mmioOff.lte(Const(MicroRISC4Constants.addrNocBcastSend, width: 6)))
        : Const(0);

    final isEthMatch = config.enableEth
        ? portBAddr.slice(15, 3).eq(Const(
            (MicroRISC4Constants.addrEthCtrlStat >> 3) & 0x1FFF,
            width: 13))
        : Const(0);
    final isAudioMatch = config.enableAudioOut
        ? portBAddr.slice(15, 2).eq(Const(
            (MicroRISC4Constants.addrAudioData >> 2) & 0x3FFF,
            width: 14))
        : Const(0);

    final isMmio = isMmioCpuid |
        isMmioRx |
        isMmioTx |
        isMmioCpuVer |
        isMmioCpuCaps |
        isMmioCpuCaps2 |
        isMmioEpc |
        isMmioPwrCtrl |
        isMathMatch |
        isFpuMatch |
        isFp4Match |
        isVecMatch |
        isSpiMatch |
        isNocMatch |
        isEthMatch |
        isAudioMatch;

    // Pre-registered MMIO flag for 5/7-stage mode (Track I.3b): removes 10 gates
    // of portBAddr MMIO decode from ramBEn/ramBWe -> portAStall -> portAAddr!
    Logic computeIsMmio(Logic addr) {
      final pg = addr.slice(15, 6).eq(Const(0, width: 10));
      final off = addr.slice(5, 0);
      Logic m = Const(0);
      if (config.enableCpuid) m = m | off.eq(Const(0x0D, width: 6));
      if (config.enableUart) {
        m = m |
            off.eq(Const(MicroRISC4Constants.addrUartRx, width: 6)) |
            off.eq(Const(MicroRISC4Constants.addrUartTx, width: 6));
      }
      if (config.enableMathAccel) {
        m = m | (off.gte(Const(0x10, width: 6)) & off.lte(Const(0x16, width: 6)));
      }
      if (config.enableSpi) {
        m = m | (off.gte(Const(0x18, width: 6)) & off.lte(Const(0x1A, width: 6)));
      }
      if (config.enableCpuInfo) {
        m = m |
            off.eq(Const(MicroRISC4Constants.addrCpuVer, width: 6)) |
            off.eq(Const(MicroRISC4Constants.addrCpuCaps, width: 6)) |
            off.eq(Const(MicroRISC4Constants.addrCpuCaps2, width: 6));
      }
      if (hasEpc) {
        m = m | off.eq(Const(MicroRISC4Constants.addrEpc, width: 6));
      }
      if (config.enableSleep) {
        m = m | off.eq(Const(MicroRISC4Constants.addrPwrCtrl, width: 6));
      }
      if (config.enableNoc) {
        m = m |
            (off.gte(Const(MicroRISC4Constants.addrNocTxData, width: 6)) &
                off.lte(Const(MicroRISC4Constants.addrNocBcastSend, width: 6)));
      }
      if (config.enableFpu) {
        m = m |
            (off.gte(Const(MicroRISC4Constants.addrFpuA, width: 6)) &
                off.lte(Const(MicroRISC4Constants.addrFpuFlags, width: 6)));
      }
      if (config.enableFp4) {
        m = m |
            (off.gte(Const(MicroRISC4Constants.addrFp4A, width: 6)) &
                off.lte(Const(MicroRISC4Constants.addrFp4Acc, width: 6)));
      }
      Logic effMmio = pg & m;
      if (config.enableVec) {
        effMmio = effMmio |
            addr.slice(15, 3).eq(
                Const((MicroRISC4Constants.addrVecDst >> 3) & 0x1FFF, width: 13));
      }
      if (config.enableEth) {
        effMmio = effMmio |
            addr.slice(15, 3).eq(Const(
                (MicroRISC4Constants.addrEthCtrlStat >> 3) & 0x1FFF,
                width: 13));
      }
      if (config.enableFp8) {
        effMmio = effMmio |
            addr.slice(15, 3).eq(Const(
                (MicroRISC4Constants.addrFp8A >> 3) & 0x1FFF,
                width: 13));
      }
      if (config.enableBf16) {
        effMmio = effMmio |
            addr.slice(15, 3).eq(Const(
                (MicroRISC4Constants.addrBf16A >> 3) & 0x1FFF,
                width: 13));
      }
      if (config.enableAudioOut) {
        effMmio = effMmio |
            addr.slice(15, 2).eq(Const(
                (MicroRISC4Constants.addrAudioData >> 2) & 0x3FFF,
                width: 14));
      }
      return effMmio;
    }

    final portBIsMmioQ = use5Stage ? Logic(name: 'port_b_is_mmio_q') : null;
    final ramIsMmio = use5Stage ? portBIsMmioQ! : isMmio;

    // External SDRAM-cached address detector (zero carry chain)
    final addrHigh = config.addrWidth - 1;
    Logic isExtAddr(Logic addr) => ~addr
        .slice(15, config.addrWidth)
        .eq(Const(0, width: 16 - config.addrWidth));
    final isExtPortB = useExtCache ? isExtAddr(portBAddr) : Const(0);
    final ramBEn = useExtCache
        ? (portBEn & (~ramIsMmio) & (~isExtPortB))
        : (portBEn & (~ramIsMmio));
    final ramBWe = useExtCache
        ? (portBWe & ~ramIsMmio & ~isExtPortB)
        : (portBWe & ~ramIsMmio);

    final portACancelSig =
        config.sramDiv > 1 ? Logic(name: 'port_a_cancel') : null;
    final portAFlushSig = (config.memReadLatency == 2 && config.sramDiv > 1)
        ? Logic(name: 'port_a_flush')
        : null;

    final effRamBAddr =
        config.enableVec ? mux(vecDmaEn!, vecDmaAddr!, portBAddr) : portBAddr;
    final effRamBWdata =
        config.enableVec ? mux(vecDmaEn!, vecDmaWdata!, portBWdata) : portBWdata;
    final effRamBWe =
        config.enableVec ? mux(vecDmaEn!, vecDmaWe!, ramBWe) : ramBWe;
    final effRamBEn = config.enableVec ? (ramBEn | vecDmaEn!) : ramBEn;
    final sleepRamAEn =
        config.enableSleep ? (portAEn & (~sleepQ)) : portAEn;
    final sleepRamBEn =
        config.enableSleep ? (effRamBEn & (~sleepQ)) : effRamBEn;

    // Fanout-isolated mirror register (KeepConstSyncReg) for main RAM / L0
    // banked data RAM reads so `port_a_addr[1]` never drives both the 4×16-bit
    // L0 read muxes and BTB/PC-incrementer/control logic on the same FF pin.
    final useRamPortAAddrMirror = use7Stage &&
        useBtb &&
        !useExtCache &&
        config.sramDiv > 1 &&
        config.memReadLatency == 2 &&
        config.memoryTarget != MemoryTarget.fpgaEcp5;
    final ramPortAAddrNextSig = useRamPortAAddrMirror
        ? Logic(name: 'ram_port_a_addr_next', width: addrHigh + 1)
        : null;
    final ramPortAAddrReg = useRamPortAAddrMirror
        ? KeepConstSyncReg(
            clk: coreClk,
            reset: resetActive,
            d: ramPortAAddrNextSig!,
            width: addrHigh + 1,
            resetValue: config.trapTableBase & ((1 << (addrHigh + 1)) - 1),
            name: '${name}_ram_pa_addr',
          )
        : null;

    // Instantiate Target-Selectable Main Memory (ECP5 BRAM, ASIC 2P/1P SRAM, or Flop + Boot ROM)
    ram = MemoryFactory.createMainRam(
      target: config.memoryTarget,
      clk: clk,
      reset: resetActive,
      portAAddr: ramPortAAddrReg != null
          ? ramPortAAddrReg.q
          : portAAddr.slice(addrHigh, 0),
      portAEn: portACancelSig != null
          ? (sleepRamAEn & (~portACancelSig))
          : sleepRamAEn,
      portAFlush: portAFlushSig,
      portBAddr: effRamBAddr.slice(addrHigh, 0),
      portBWdata: effRamBWdata,
      portBWe: effRamBWe,
      portBEn: sleepRamBEn,
      depth: config.memWords,
      dataWidth: 16,
      readLatency: config.memReadLatency,
      initHexFile: initHexFile,
      initialMemory: initialMemory,
      bootRomBase: config.bootRomBase,
      bootRomWords: config.bootRomWords,
      bootRomPortBRead: config.bootRomPortBRead,
      sramDepth: config.localRamWords,
      sramMacroName: config.sramMacroName,
      sramPdk: config.sramPdk,
      sramInterleaved: config.sramInterleaved,
      sramDiv: config.sramDiv,
      l0BufferWords: config.l0BufferWords,
      name: '${name}_ram',
    );
    portARdata <= ram.portARdata;
    portBRdata <= ram.portBRdata;
    final ramPortAStall = ram.portAStall;
    final ramPortBStall = ram.portBStall;
    final ramPortAReplay = ram.portAReplay;
    final ramPortAReplayAddr16 = ram.portAReplayAddr != null
        ? (ram.portAReplayAddr!.width < 16
            ? [
                Const(0, width: 16 - ram.portAReplayAddr!.width),
                ram.portAReplayAddr!,
              ].swizzle()
            : ram.portAReplayAddr!)
        : null;

    // Direct Stride Vector Table Constants (default 0x0100, stride 16 words)
    final trapTableBaseConst = Const(config.trapTableBase, width: 16);
    final trapAlignFaultConst =
        Const(config.trapTableBase + (15 << 4), width: 16);
    final trapTableAligned256 = (config.trapTableBase & 0xFF) == 0;
    Logic computeTrapTarget(Logic vec4) {
      if (trapTableAligned256) {
        return [
          Const((config.trapTableBase >> 8) & 0xFF, width: 8),
          vec4,
          Const(0, width: 4),
        ].swizzle();
      }
      return trapTableBaseConst +
          [Const(0, width: 8), vec4, Const(0, width: 4)].swizzle();
    }

    // Pre-muxed peripheral/MMIO read bus (excludes wide BRAM output)
    final mmioOnlyData = mux(
      isMmioCpuid,
      coreIdPort != null
          ? coreIdPort.zeroExtend(16)
          : Const(config.coreId, width: 16),
      mux(
        isMmioRx,
        rxData,
        mux(
          isMmioTx,
          txStatus,
          mux(
            isMmioCpuVer,
            Const(config.cpuVersionWord, width: 16),
            mux(
              isMmioCpuCaps,
              Const(config.cpuCapsWord, width: 16),
              mux(
                isMmioCpuCaps2,
                Const(config.cpuCaps2Word, width: 16),
                mux(
                  isMmioEpc,
                  epcQ,
                  mux(
                    isMmioPwrCtrl,
                    pwrCtrlRdata,
                    mux(
                      isMathMatch,
                    mathRdata ?? Const(0, width: 16),
                    mux(
                      isFpuMatch,
                      fpuRdata ?? Const(0, width: 16),
                      mux(
                        isFp4Match,
                        fp4Rdata ?? Const(0, width: 16),
                        mux(
                          isFp8Match,
                          fp8Rdata ?? Const(0, width: 16),
                          mux(
                            isBf16Match,
                            bf16Rdata ?? Const(0, width: 16),
                            mux(
                              isVecMatch,
                              vecRdata ?? Const(0, width: 16),
                              mux(
                                isSpiMatch,
                                spiRdata ?? Const(0, width: 16),
                                mux(
                                  isNocMatch,
                                  nocRdataIn,
                                  mux(
                                    isEthMatch,
                                    ethRdataIn,
                                    mux(
                                      isAudioMatch,
                                      audioRdataIn,
                                      Const(0, width: 16),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final mmioRdataReg = Logic(name: 'mmio_rdata_reg', width: 16);
    final isMmioRdReg = Logic(name: 'is_mmio_rd_reg');
    final effectivePortBData = mux(isMmioRdReg, mmioRdataReg, portBRdata);

    // =========================================================================
    // Pipeline State Registers (IF, ID/EX, WB, and Parallel MEM Unit)
    // =========================================================================
    // Stage 1 (IF): Parameterized 4- or 8-entry prefetch queue + pure-FF FWFT head
    assert(config.iqAddrWidth == 2 || config.iqAddrWidth == 3,
        'iqAddrWidth must be 2 (4-entry) or 3 (8-entry)');
    assert(config.iqAddrWidth == 3 || config.memReadLatency == 1,
        'iqAddrWidth == 2 requires memReadLatency == 1');
    final iqAw = config.iqAddrWidth;
    final iqDepth = 1 << iqAw;
    // Phase 5 Q.3a-revisit: Fanout-isolated one-hot prefetch queue for ASICs.
    // Replaces 136-load binary read-pointer + 3-stage MUX2_X1 tree with rotated
    // one-hot pointers (`KeepSyncReg` word/pred mirrors) + 2-level OR-AND read.
    final useFastAsicIq = config.memoryTarget != MemoryTarget.fpgaEcp5;
    final iqWrPtrQ =
        useFastAsicIq ? null : Logic(name: 'iq_wr_ptr_q', width: iqAw);
    final iqRdPtrQ =
        useFastAsicIq ? null : Logic(name: 'iq_rd_ptr_q', width: iqAw);
    final iqWrOhQ =
        useFastAsicIq ? Logic(name: 'iq_wr_oh_q', width: iqDepth) : null;
    final iqRdOhNextSig =
        useFastAsicIq ? Logic(name: 'iq_rd_oh_next', width: iqDepth) : null;
    final iqWordEntries = useFastAsicIq
        ? List.generate(iqDepth, (i) => Logic(name: 'iq_w_e_$i', width: 17))
        : const <Logic>[];
    final iqPredEntries = (useFastAsicIq && useBtb)
        ? List.generate(iqDepth, (i) => Logic(name: 'iq_p_e_$i', width: 18))
        : const <Logic>[];
    // Thermometer shift-register count (Track I.2b): iqThermQ[k] == (count > k).
    // Eliminates 4-bit +/-1 adder & ==0 comparator on the late iqPop path!
    final iqThermQ = Logic(name: 'iq_therm_q', width: iqDepth);
    final idValidQ = Logic(name: 'id_valid_q');
    final idWordQ = Logic(name: 'id_word_q', width: 16);
    final idWordIsPush8Q = Logic(name: 'id_word_is_push8_q');
    final idConsumesWordQ = Logic(name: 'id_consumes_word_q');
    final paV1Q = Logic(name: 'pa_v1_q');
    final paV2Q = Logic(name: 'pa_v2_q');
    final idPcQ = Logic(name: 'id_pc_q', width: 16);
    final idSlotQ = Logic(name: 'id_slot_q');

    // Optional Compact IF-BTB + 2-Bit Saturating Branch Predictor (Track G.2)
    // In 7-stage mode (Track I.2), IF1->IF2 registers BTB lookup outputs into
    // pure FFs (if2Btb*Q) so BTB CAM/muxes are completely off portAAddr/SRAM!
    // On ASIC targets (Track I.2b), isolate BTB read-index FFs via KeepSyncReg
    // and split target Lo/Hi + parallel tag match to cut portAAddr fanout & depth.
    final useFastAsicBtb =
        use7Stage && useBtb && config.memoryTarget != MemoryTarget.fpgaEcp5;
    final if2BtbHitQ = (use7Stage && useBtb) ? Logic(name: 'if2_btb_hit_q') : null;
    final if2BtbSlotQ =
        (use7Stage && useBtb) ? Logic(name: 'if2_btb_slot_q') : null;
    final if2BtbTargetQ =
        (use7Stage && useBtb) ? Logic(name: 'if2_btb_target_q', width: 16) : null;
    if (use7Stage && useBtb) {
      if2BtbSlotQ!.put(0);
      if2BtbTargetQ!.put(0);
    }
    final paPred1Q = useBtb ? Logic(name: 'pa_pred1_q', width: 18) : null;
    final paPred2Q = (useBtb && config.memReadLatency == 2)
        ? Logic(name: 'pa_pred2_q', width: 18)
        : null;
    final extIfPredQ =
        (useBtb && useExtCache) ? Logic(name: 'ext_if_pred_q', width: 18) : null;
    final idPredTakenQ = useBtb ? Logic(name: 'id_pred_taken_q') : null;
    final idPredSlotQ = useBtb ? Logic(name: 'id_pred_slot_q') : null;
    final idPredTargetQ =
        useBtb ? Logic(name: 'id_pred_target_q', width: 16) : null;
    final suppressNextBtbQ = useBtb ? Logic(name: 'suppress_next_btb_q') : null;
    final btbValid = useBtb
        ? List.generate(btbEntries, (i) => Logic(name: 'btb_valid_$i'))
        : const <Logic>[];
    final btbCnt = useBtb
        ? List.generate(btbEntries, (i) => Logic(name: 'btb_cnt_$i', width: 2))
        : const <Logic>[];
    final btbTagRegs = useFastAsicBtb
        ? List.generate(
            btbEntries, (i) => Logic(name: 'btb_tag_$i', width: btbTagWidth))
        : const <Logic>[];
    final nextPortAIdx =
        useFastAsicBtb ? Logic(name: 'next_port_a_idx', width: btbAw) : null;
    final btbRamWeSig = useBtb ? Logic(name: 'btb_ram_we') : null;
    final btbRamWaddrSig =
        useBtb ? Logic(name: 'btb_ram_waddr', width: btbAw) : null;
    final btbRamWdataSig =
        (useBtb && !useFastAsicBtb)
            ? Logic(name: 'btb_ram_wdata', width: btbEntryWidth)
            : null;

    // External I-Cache fetch FSM (when useExtCache == true)
    final extIfStQ = Logic(name: 'ext_if_st_q', width: 2);
    final extIfAddrQ = Logic(name: 'ext_if_addr_q', width: 16);
    final extIfDropQ = Logic(name: 'ext_if_drop_q');

    // Optional Stage 3 -> Stage 4 (ID -> RF/FWD Pipeline Registers, Track I.2)
    // Decouples instruction decode (slot mux + opcode decode) from Register File
    // read, M/WB bypass muxes, and EX pre-adder setup!
    final rfValidQ = use7Stage ? Logic(name: 'rf_valid_q') : null;
    final rfPcQ = use7Stage ? Logic(name: 'rf_pc_q', width: 16) : null;
    final rfPcPlus1Q = use7Stage ? Logic(name: 'rf_pc_plus1_q', width: 16) : null;
    final rfSlotQ = use7Stage ? Logic(name: 'rf_slot_q') : null;
    final rfPredTakenQ =
        (use7Stage && useBtb) ? Logic(name: 'rf_pred_taken_q') : null;
    final rfPredTargetQ =
        (use7Stage && useBtb) ? Logic(name: 'rf_pred_target_q', width: 16) : null;
    final rfOpQ = use7Stage ? Logic(name: 'rf_op_q', width: 4) : null;
    final rfRrQ = use7Stage ? Logic(name: 'rf_rr_q', width: 2) : null;
    final rfRlQ = use7Stage ? Logic(name: 'rf_rl_q', width: 2) : null;
    final rfRrOhQ = use7Stage ? Logic(name: 'rf_rr_oh_q', width: 4) : null;
    final rfRlOhQ = use7Stage ? Logic(name: 'rf_rl_oh_q', width: 4) : null;
    final rfAddAIdxQ = use7Stage ? Logic(name: 'rf_add_a_idx_q', width: 2) : null;
    final rfAddAOhQ = use7Stage ? Logic(name: 'rf_add_a_oh_q', width: 4) : null;
    final rfImm4Q = use7Stage ? Logic(name: 'rf_imm4_q', width: 4) : null;
    final rfImm8Q = use7Stage ? Logic(name: 'rf_imm8_q', width: 8) : null;
    final rfUseRegLAsAddAQ =
        use7Stage ? Logic(name: 'rf_use_regl_add_a_q') : null;
    final rfUseOneAsAddBQ =
        use7Stage ? Logic(name: 'rf_use_one_add_b_q') : null;
    final rfArithSubQ = use7Stage ? Logic(name: 'rf_arith_sub_q') : null;
    final rfIsArithQ = use7Stage ? Logic(name: 'rf_is_arith_q') : null;
    final rfIsLoadQ = use7Stage ? Logic(name: 'rf_is_load_q') : null;
    final rfIsStoreQ = use7Stage ? Logic(name: 'rf_is_store_q') : null;
    final rfIsPushQ = use7Stage ? Logic(name: 'rf_is_push_q') : null;
    final rfIsXchgQ = use7Stage ? Logic(name: 'rf_is_xchg_q') : null;
    final rfIsEretQ = use7Stage ? Logic(name: 'rf_is_eret_q') : null;
    final rfIsJmpQ = use7Stage ? Logic(name: 'rf_is_jmp_q') : null;
    final rfIsLinkQ = use7Stage ? Logic(name: 'rf_is_link_q') : null;
    final rfIsPush8Q = use7Stage ? Logic(name: 'rf_is_push8_q') : null;
    final rfIsTrapQ = use7Stage ? Logic(name: 'rf_is_trap_q') : null;
    final rfIsJmpZQ = use7Stage ? Logic(name: 'rf_is_jmpz_q') : null;
    final rfIsJmpMQ = use7Stage ? Logic(name: 'rf_is_jmpm_q') : null;
    final rfIllegalSlot1Q =
        use7Stage ? Logic(name: 'rf_illegal_slot1_q') : null;
    final rfRegMaskQ = use7Stage ? Logic(name: 'rf_reg_mask_q', width: 4) : null;
    final rfWbEnQ = use7Stage ? Logic(name: 'rf_wb_en_q') : null;
    final rfWbIdxQ = use7Stage ? Logic(name: 'rf_wb_idx_q', width: 2) : null;
    final rfNeedsMemIdleQ =
        use7Stage ? Logic(name: 'rf_needs_mem_idle_q') : null;

    // Stage 2/4 -> Stage 3/5 (ID/RF -> EX Pipeline Registers)
    final exValidQ = Logic(name: 'ex_valid_q');
    final exPcQ = Logic(name: 'ex_pc_q', width: 16);
    final exPcPlus1Q = Logic(name: 'ex_pc_plus1_q', width: 16);
    final exSlotQ = Logic(name: 'ex_slot_q');
    final exPredTakenQ = useBtb ? Logic(name: 'ex_pred_taken_q') : null;
    final exPredTargetQ =
        useBtb ? Logic(name: 'ex_pred_target_q', width: 16) : null;
    final exOpQ = Logic(name: 'ex_op_q', width: 4);
    final exRrQ = Logic(name: 'ex_rr_q', width: 2);
    final exRlQ = Logic(name: 'ex_rl_q', width: 2);
    final exImm4Q = Logic(name: 'ex_imm4_q', width: 4);
    final exImm8Q = Logic(name: 'ex_imm8_q', width: 8);
    final exValRQ = Logic(name: 'ex_val_r_q', width: 16);
    final exValLQ = Logic(name: 'ex_val_l_q', width: 16);
    final exShadowLQ = Logic(name: 'ex_shadow_l_q', width: 16);
    // Pre-selected adder operands & pure-FF forwarding selects (1 LUT4 before adder!)
    final exAddAQ = Logic(name: 'ex_add_a_q', width: 16);
    final exAddBQ = Logic(name: 'ex_add_b_q', width: 16);
    final exFwdRQ = Logic(name: 'ex_fwd_r_q');
    final exFwdLQ = Logic(name: 'ex_fwd_l_q');
    final exFwdShadowLQ = Logic(name: 'ex_fwd_shadow_l_q');
    final exFwdAddAQ = Logic(name: 'ex_fwd_add_a_q');
    // Strictly one-hot 3-way select for addBInv (1 flat AO222 level before adder!)
    final exFwdAddBPosQ = Logic(name: 'ex_fwd_add_b_pos_q');
    final exFwdAddBNegQ = Logic(name: 'ex_fwd_add_b_neg_q');
    final exFwdAddBNoneQ = Logic(name: 'ex_fwd_add_b_none_q');

    // Pre-decoded EX control flags (pure FFs -> zero decode LUTs before ALU/stall!)
    final exUseRegLAsAddAQ = Logic(name: 'ex_use_regl_add_a_q');
    final exUseOneAsAddBQ = Logic(name: 'ex_use_one_add_b_q');
    final exArithSubQ = Logic(name: 'ex_arith_sub_q');
    final exIsArithQ = Logic(name: 'ex_is_arith_q');
    final exIsLoadQ = Logic(name: 'ex_is_load_q');
    final exIsStoreQ = Logic(name: 'ex_is_store_q');
    final exIsPushQ = Logic(name: 'ex_is_push_q');
    final exIsXchgQ = Logic(name: 'ex_is_xchg_q');
    final exIsEretQ = Logic(name: 'ex_is_eret_q');
    final exIsJmpQ = Logic(name: 'ex_is_jmp_q');
    final exIsLinkQ = Logic(name: 'ex_is_link_q');
    final exIsPush8Q = Logic(name: 'ex_is_push8_q');
    final exIsTrapQ = Logic(name: 'ex_is_trap_q');
    final exIsJmpZQ = Logic(name: 'ex_is_jmpz_q');
    final exIsJmpMQ = Logic(name: 'ex_is_jmpm_q');
    final exIllegalSlot1Q = Logic(name: 'ex_illegal_slot1_q');
    // 4-bit one-hot mask of all registers read/written by EX (1-PFUMX loadHazard!)
    final exRegMaskQ = Logic(name: 'ex_reg_mask_q', width: 4);
    final exWbEnQ = Logic(name: 'ex_wb_en_q');
    final exWbIdxQ = Logic(name: 'ex_wb_idx_q', width: 2);
    final exNeedsMemIdleQ = Logic(name: 'ex_needs_mem_idle_q');
    // Phase 5 Q.3c: Pre-computed 1-bit registered RAW/load hazard flag for 8-stage mode!
    // Moves the 3-way mask OR (ex2DestMaskQ | mLoadDestMaskQ | memDestMaskQ) +
    // 4-bit AND-OR compare one cycle earlier into RF/EX1 so exHold is strictly
    // 2-3 gates from pure FFs (0 extra cycles, 100% cycle-identical!).
    final exLoadHazQ = use8Stage ? Logic(name: 'ex_load_haz_q') : null;

    // Optional Stage 5 -> Stage 6 (EX1 -> EX2 Pipeline Registers, Phase 5 Q.1, 8-stage mode)
    // Splits 16-bit Kogge-Stone EX stage into balanced ~8-9 FO4 EX1 (Fwd + KS0-1)
    // and EX2 (KS2-4 + result mux) stages; all wide datapath FFs omit sync-reset!
    final ex2ValidQ = use8Stage ? Logic(name: 'ex2_valid_q') : null;
    final ex2IsArithQ = use8Stage ? Logic(name: 'ex2_is_arith_q') : null;
    final ex2CinQ = use8Stage ? Logic(name: 'ex2_cin_q') : null;
    final ex2G1Q = use8Stage ? Logic(name: 'ex2_g1_q', width: 16) : null;
    final ex2P1Q = use8Stage ? Logic(name: 'ex2_p1_q', width: 16) : null;
    final ex2PSumQ = use8Stage ? Logic(name: 'ex2_p_sum_q', width: 16) : null;
    final ex2PSumInvQ =
        use8Stage ? Logic(name: 'ex2_p_sum_inv_q', width: 16) : null;
    // Phase 5 Q.1i: Carry zero-effL/effR constant/imm word + decoded fast-ALU
    // selects into EX2 so shift/rot/bitwise/push8 execute from pure FFs
    // (ex2_eff_r_q / ex2_eff_l_q) with zero ex_fwd_r_q/ex_fwd_l_q fanout in EX1!
    final ex2ConstOrImmQ =
        use8Stage ? Logic(name: 'ex2_const_imm_q', width: 16) : null;
    final ex2ShadowLQ = (use8Stage && config.enableShadowRegs)
        ? Logic(name: 'ex2_shadow_l_q', width: 16)
        : null;
    final ex2IsShiftQ = use8Stage ? Logic(name: 'ex2_is_shift_q') : null;
    final ex2IsRotQ = use8Stage ? Logic(name: 'ex2_is_rot_q') : null;
    final ex2IsBitwiseQ = use8Stage ? Logic(name: 'ex2_is_bitwise_q') : null;
    final ex2IsPush8Q = use8Stage ? Logic(name: 'ex2_is_push8_q') : null;
    final ex2IsLdRegQ = use8Stage ? Logic(name: 'ex2_is_ld_reg_q') : null;
    final ex2IsConstQ = use8Stage ? Logic(name: 'ex2_is_const_q') : null;
    final ex2BitwiseOpQ =
        use8Stage ? Logic(name: 'ex2_bitwise_op_q', width: 2) : null;
    final ex2WbEnQ = use8Stage ? Logic(name: 'ex2_wb_en_q') : null;
    final ex2WbIdxQ = use8Stage ? Logic(name: 'ex2_wb_idx_q', width: 2) : null;
    final ex2DestMaskQ =
        use8Stage ? Logic(name: 'ex2_dest_mask_q', width: 4) : null;
    final ex2IsXchgQ = (use8Stage && config.enableShadowRegs)
        ? Logic(name: 'ex2_is_xchg_q')
        : null;
    final ex2IsLoadQ = use8Stage ? Logic(name: 'ex2_is_load_q') : null;
    final ex2IsStoreQ = use8Stage ? Logic(name: 'ex2_is_store_q') : null;
    final ex2IsMemOpQ = (use8Stage && ramPortBStall != null)
        ? Logic(name: 'ex2_is_mem_op_q')
        : null;
    final ex2IsPushQ = use8Stage ? Logic(name: 'ex2_is_push_q') : null;
    final ex2RrQ = use8Stage ? Logic(name: 'ex2_rr_q', width: 2) : null;
    final ex2EffRQ = use8Stage ? Logic(name: 'ex2_eff_r_q', width: 16) : null;
    final ex2EffLQ = use8Stage ? Logic(name: 'ex2_eff_l_q', width: 16) : null;
    final ex2IsExtStoreQ =
        (use8Stage && useExtCache) ? Logic(name: 'ex2_is_ext_store_q') : null;
    // Phase 5 Q.1e: Carry raw branch control + precomputed fallthrough/pred target
    // into EX2 so branch zero-detect, target-mismatch, and redirect-target mux run
    // from pure FFs (ex2_eff_l_q / ex2_eff_r_q) with zero forwarding-mux overhead!
    final ex2IsJmpQ = use8Stage ? Logic(name: 'ex2_is_jmp_q') : null;
    final ex2IsLinkQ = use8Stage ? Logic(name: 'ex2_is_link_q') : null;
    final ex2IsJmpZQ = use8Stage ? Logic(name: 'ex2_is_jmpz_q') : null;
    final ex2IsJmpMQ = use8Stage ? Logic(name: 'ex2_is_jmpm_q') : null;
    final ex2IsEretQ =
        (use8Stage && hasEpc) ? Logic(name: 'ex2_is_eret_q') : null;
    final ex2IllegalSlot1Q =
        use8Stage ? Logic(name: 'ex2_illegal_slot1_q') : null;
    final ex2IsTrapQ = use8Stage ? Logic(name: 'ex2_is_trap_q') : null;
    final ex2PcPlus1Q =
        (use8Stage && hasEpc) ? Logic(name: 'ex2_pc_plus1_q', width: 16) : null;
    final ex2FallthroughSlotQ =
        (use8Stage && useBtb) ? Logic(name: 'ex2_ft_slot_q') : null;
    final ex2FallthroughTargetQ = (use8Stage && useBtb)
        ? Logic(name: 'ex2_ft_target_q', width: 16)
        : null;
    final ex2PredTargetQ = (use8Stage && useBtb)
        ? Logic(name: 'ex2_pred_target_q', width: 16)
        : null;
    final ex2BtbUpdPredTakenQ =
        (use8Stage && useBtb) ? Logic(name: 'ex2_btb_upd_pred_q') : null;
    final ex2BtbUpdIdxQ = (use8Stage && useBtb)
        ? Logic(name: 'ex2_btb_upd_idx_q', width: btbAw)
        : null;
    final ex2BtbUpdTagQ = (use8Stage && useBtb)
        ? Logic(name: 'ex2_btb_upd_tag_q', width: btbTagWidth)
        : null;
    final ex2BtbUpdSlotQ =
        (use8Stage && useBtb) ? Logic(name: 'ex2_btb_upd_slot_q') : null;

    // Optional Stage 3 -> Stage 4 (EX -> BR/MEM Pipeline Registers, Track G.2)
    // Decouples 16-bit EX adder from Port B launch, Branch/Flush fanout, and RF commit!
    final mValidQ = use5Stage ? Logic(name: 'm_valid_q') : null;
    final mWbEnQ = use5Stage ? Logic(name: 'm_wb_en_q') : null;
    final mWbIdxQ = use5Stage ? Logic(name: 'm_wb_idx_q', width: 2) : null;
    final mDataQ = use5Stage ? Logic(name: 'm_data_q', width: 16) : null;
    final mDataInvQ = use5Stage ? Logic(name: 'm_data_inv_q', width: 16) : null;
    final mXchgQ = (use5Stage && config.enableShadowRegs)
        ? Logic(name: 'm_xchg_q')
        : null;
    final mShadowDataQ = (use5Stage && config.enableShadowRegs)
        ? Logic(name: 'm_shadow_data_q', width: 16)
        : null;
    final mIsLoadQ = use5Stage ? Logic(name: 'm_is_load_q') : null;
    final mIsStoreQ = use5Stage ? Logic(name: 'm_is_store_q') : null;
    final mIsMemOpQ = (use5Stage && ramPortBStall != null)
        ? Logic(name: 'm_is_mem_op_q')
        : null;
    final mIsPushQ = use5Stage ? Logic(name: 'm_is_push_q') : null;
    final mLoadDestQ =
        use5Stage ? Logic(name: 'm_load_dest_q', width: 2) : null;
    final mLoadDestMaskQ =
        use5Stage ? Logic(name: 'm_load_dest_mask_q', width: 4) : null;
    final mEffRQ = use5Stage ? Logic(name: 'm_eff_r_q', width: 16) : null;
    final mEffLQ = use5Stage ? Logic(name: 'm_eff_l_q', width: 16) : null;
    final mIsExtStoreQ =
        (use5Stage && useExtCache) ? Logic(name: 'm_is_ext_store_q') : null;
    final mBrMispredictQ =
        use5Stage ? Logic(name: 'm_br_mispredict_q') : null;
    final mBrTargetQ =
        use5Stage ? Logic(name: 'm_br_target_q', width: 16) : null;
    final mBrSlotQ =
        (use5Stage && useBtb) ? Logic(name: 'm_br_slot_q') : null;
    final mIsTrapOrIllegalQ = (use5Stage && hasEpc)
        ? Logic(name: 'm_is_trap_or_illegal_q')
        : null;
    final mPcPlus1Q =
        (use5Stage && hasEpc) ? Logic(name: 'm_pc_plus1_q', width: 16) : null;
    final mBtbUpdEnQ =
        (use5Stage && useBtb) ? Logic(name: 'm_btb_upd_en_q') : null;
    final mBtbUpdIsBranchQ =
        (use5Stage && useBtb) ? Logic(name: 'm_btb_upd_is_br_q') : null;
    final mBtbUpdTakenQ =
        (use5Stage && useBtb) ? Logic(name: 'm_btb_upd_taken_q') : null;
    final mBtbUpdPredTakenQ =
        (use5Stage && useBtb) ? Logic(name: 'm_btb_upd_pred_q') : null;
    final mBtbUpdTargetMismatchQ =
        (use5Stage && useBtb) ? Logic(name: 'm_btb_upd_tmis_q') : null;
    final mBtbUpdIdxQ = (use5Stage && useBtb)
        ? Logic(name: 'm_btb_upd_idx_q', width: btbAw)
        : null;
    final mBtbUpdTagQ = (use5Stage && useBtb)
        ? Logic(name: 'm_btb_upd_tag_q', width: btbTagWidth)
        : null;
    final mBtbUpdSlotQ =
        (use5Stage && useBtb) ? Logic(name: 'm_btb_upd_slot_q') : null;
    final mBtbUpdTargetQ = (use5Stage && useBtb)
        ? Logic(name: 'm_btb_upd_target_q', width: 16)
        : null;

    // Final Stage Pipeline Registers (WB: commits to architectural & shadow RF)
    final wbValidQ = Logic(name: 'wb_valid_q');
    final wbWbEnQ = Logic(name: 'wb_wb_en_q');
    final wbWbIdxQ = Logic(name: 'wb_wb_idx_q', width: 2);
    final wbDataQ = Logic(name: 'wb_data_q', width: 16);
    final wbDataInvQ = use5Stage ? null : Logic(name: 'wb_data_inv_q', width: 16);
    final wbXchgQ = Logic(name: 'wb_xchg_q');
    final wbShadowDataQ = Logic(name: 'wb_shadow_data_q', width: 16);

    // Parallel Non-Blocking Port B Memory Unit Registers
    final memStQ = Logic(name: 'mem_st_q', width: 2);
    final memBusyQ = Logic(name: 'mem_busy_q');
    final memIsWbQ = Logic(name: 'mem_is_wb_q');
    final memDestQ = Logic(name: 'mem_dest_q', width: 2);
    final memDestMaskQ = Logic(name: 'mem_dest_mask_q', width: 4);
    final memIsExtWrQ = Logic(name: 'mem_is_ext_wr_q');
    final memIsLocalWrQ =
        ramPortBStall != null ? Logic(name: 'mem_is_local_wr_q') : null;

    debugPc <= exPcQ;

    // =========================================================================
    // Parallel Memory / Hazard / Stall Logic (2 LUT4 levels from pure FFs!)
    // =========================================================================
    final memBusy = memBusyQ;
    if (config.enableVec) {
      final cpuRamRdBusy = memBusy & (~ramIsMmio);
      final baseGrant = (~ramBEn) & (~cpuRamRdBusy);
      vecDmaGrantSig! <= (ramPortBStall != null
          ? (baseGrant & (~ramPortBStall))
          : baseGrant);
    }
    final memIsWait1 = memStQ.eq(Const(_memWait1, width: 2));
    final memIsWait2 = memStQ.eq(Const(_memWait2, width: 2));
    final memIsWb = memIsWbQ;

    // In 5/7-stage mode, a Load in Stage M has not yet raised memBusyQ /
    // memDestMaskQ, so we OR mLoadDestMaskQ into activeLoadMask.
    // In 8-stage mode, EX2's pending destination mask (`ex2DestMaskQ`) is also
    // OR'd into activeLoadMask so back-to-back EX2->EX1 RAW hazards cleanly
    // stall 1 cycle and forward from M (`mDataQ`) on the next cycle!
    final baseLoadMask =
        use5Stage ? (memDestMaskQ | mLoadDestMaskQ!) : memDestMaskQ;
    final activeLoadMask =
        use8Stage ? (baseLoadMask | ex2DestMaskQ!) : baseLoadMask;
    final loadHaz01 = (exRegMaskQ[0] & activeLoadMask[0]) |
        (exRegMaskQ[1] & activeLoadMask[1]);
    final loadHaz23 = (exRegMaskQ[2] & activeLoadMask[2]) |
        (exRegMaskQ[3] & activeLoadMask[3]);
    final ex2PendingMemBlock = use8Stage
        ? (ramPortBStall != null
            ? ex2IsMemOpQ!
            : (ex2IsLoadQ! |
                (useExtCache ? ex2IsExtStoreQ! : Const(0)) |
                (ex2IsStoreQ! &
                    ((hasEpc ? exIsEretQ : Const(0)) |
                        exIsTrapQ |
                        exIllegalSlot1Q))))
        : Const(0);
    final mPendingMemBlock = use5Stage
        ? (ramPortBStall != null
            ? (mIsMemOpQ! | ex2PendingMemBlock)
            : (mIsLoadQ! |
                ex2PendingMemBlock |
                (useExtCache ? mIsExtStoreQ! : Const(0)) |
                (mIsStoreQ! &
                    ((hasEpc ? exIsEretQ : Const(0)) |
                        exIsTrapQ |
                        exIllegalSlot1Q))))
        : Const(0);
    final ex2Hold = use8Stage ? (ex2ValidQ! & memIsWb) : Const(0);
    // Phase 5 Q.1f / Q.3c: exRegMaskQ and exNeedsMemIdleQ are pre-gated by
    // exValidQ at latch time (zero when exValidQ==0); in 8-stage mode,
    // exLoadHazQ pre-computes |(exRegMaskQ & activeLoadMask) one cycle earlier!
    final exHold = use8Stage
        ? (exLoadHazQ! |
            (exValidQ & memIsWb) |
            ((memBusy | mPendingMemBlock) & exNeedsMemIdleQ))
        : (loadHaz01 |
            loadHaz23 |
            (exValidQ & memIsWb) |
            ((memBusy | mPendingMemBlock) & exNeedsMemIdleQ));

    // In 5-stage mode, branch flush comes strictly from pure FF mBrMispredictQ!
    final mBrFlush = use5Stage ? mBrMispredictQ! : Const(0);

    // Async Hardware Trap 14 (taken cleanly at a Slot-0 EX boundary when mem & EX2 idle)
    final crossTrapTake = config.enableCrossTraps
        ? (crossTrapReq &
            (~memBusy) &
            (use5Stage ? ((~mIsLoadQ!) & (~mIsStoreQ!) & (~mBrFlush)) : Const(1)) &
            (use8Stage ? (~ex2ValidQ!) : Const(1)) &
            exValidQ &
            (~exSlotQ))
        : Const(0);
    extTrapAckOut <= crossTrapTake;

    final exFire = exValidQ & (~exHold) & (~crossTrapTake) & (~mBrFlush);
    final ex2Fire =
        use8Stage ? (ex2ValidQ! & (~memIsWb) & (~crossTrapTake) & (~mBrFlush)) : exFire;

    // Pre-computed next-cycle load/EX2 RAW hazard (8-stage mode, Phase 5 Q.3c):
    // Evaluates both exHold=0 (RF->EX1) and exHold=1 (EX1 holds) from pure FFs
    // so late exHold sees strictly ONE 2:1 MUX into 1-bit FF exLoadHazQ!
    Logic? exLoadHazIfGo;
    Logic? exLoadHazIfHold;
    if (use8Stage) {
      final ex1DestIdx = mux(exIsLoadQ, exRrQ, exWbIdxQ);
      final ex1DestMaskIfGo = mux(
        exValidQ & (exWbEnQ | exIsLoadQ),
        [
          ex1DestIdx.eq(Const(3, width: 2)),
          ex1DestIdx.eq(Const(2, width: 2)),
          ex1DestIdx.eq(Const(1, width: 2)),
          ex1DestIdx.eq(Const(0, width: 2)),
        ].swizzle(),
        Const(0, width: 4),
      );
      final nextEx2MaskIfGo = mux(ex2Hold, ex2DestMaskQ!, ex1DestMaskIfGo);
      final nextEx2MaskIfHold =
          mux(ex2Hold, ex2DestMaskQ, Const(0, width: 4));
      final nextMLoadMask = mux(
        ex2ValidQ! & (~memIsWb) & ex2IsLoadQ!,
        [
          ex2RrQ!.eq(Const(3, width: 2)),
          ex2RrQ.eq(Const(2, width: 2)),
          ex2RrQ.eq(Const(1, width: 2)),
          ex2RrQ.eq(Const(0, width: 2)),
        ].swizzle(),
        Const(0, width: 4),
      );
      final nextMemMask = mux(
        memIsWb,
        Const(0, width: 4),
        mux(
          memBusy,
          memDestMaskQ,
          mux(mIsLoadQ!, mLoadDestMaskQ!, Const(0, width: 4)),
        ),
      );
      final nextBaseMask = nextMLoadMask | nextMemMask;
      final nextActiveIfGo = nextEx2MaskIfGo | nextBaseMask;
      final nextActiveIfHold = nextEx2MaskIfHold | nextBaseMask;
      exLoadHazIfGo = rfValidQ! & (rfRegMaskQ! & nextActiveIfGo).or();
      exLoadHazIfHold = (exRegMaskQ & nextActiveIfHold).or();
    }
    // When memBusy == 0 (_memIdle) in 4-stage mode, memIsWb == 0 and memDestMaskQ == 0,
    // so exStall is identically 0 -> bypasses exStall off _memIdle and exTakeBranch!
    final exFireIdle = exValidQ & (~crossTrapTake);

    // Pulse UART RX Pop on the exact cycle Port B latches a valid rxData
    final memRxLatchState =
        (config.memReadLatency == 1) ? memIsWait1 : memIsWait2;
    rxPop <= (memRxLatchState & (~isExtPortB) & isMmioRx & rxData[15]);

    // External Cache Interfaces (strictly registered sources!)
    if (useExtCache) {
      icReqValidOut! <= extIfStQ.eq(Const(_extIfReq, width: 2));
      icReqAddrOut! <= extIfAddrQ;
      dcReqValidOut! <= memIsWait1 & isExtPortB;
      dcReqWeOut! <= portBWe;
      dcReqAddrOut! <= portBAddr;
      dcReqWdataOut! <= portBWdata;
    }

    // =========================================================================
    // Stage 3 (EX): Pure-FF Single-Source Forwarding + 16-bit ALU + Branch Eval
    //   - 4-stage: forwards from wbDataQ (Stage 4 WB)
    //   - 5-stage: forwards from mDataQ  (Stage 4 BR/MEM), with mDataInvQ pre-inverted!
    // =========================================================================
    final exFwdSrcData = use5Stage ? mDataQ! : wbDataQ;
    final exFwdSrcDataInv = use5Stage ? mDataInvQ! : wbDataInvQ!;
    final exFwdSrcShadow = use5Stage
        ? (config.enableShadowRegs ? mShadowDataQ! : mDataQ!)
        : wbShadowDataQ;
    final wbFwdValid = wbValidQ & wbWbEnQ;
    final mFwdValid = use5Stage ? (mValidQ! & mWbEnQ!) : Const(0);
    final effR = mux(exFwdRQ, exFwdSrcData, exValRQ);
    final effL = mux(exFwdLQ, exFwdSrcData, exValLQ);
    final effShadowL = config.enableShadowRegs
        ? mux(exFwdShadowLQ, exFwdSrcShadow, exShadowLQ)
        : effL;
    final effEpc = hasEpc
        ? mux(portBEn & portBWe & isMmioEpc, portBWdata, epcQ)
        : Const(0, width: 16);

    // ALU Helpers
    Logic rotl1(Logic v) => [v.slice(14, 0), v[15]].swizzle();
    Logic rotr1(Logic v) => [v[0], v.slice(15, 1)].swizzle();
    Logic asr1(Logic v) => [v[15], v.slice(15, 1)].swizzle();
    Logic mask16(Logic bit) => List<Logic>.filled(16, bit).swizzle();

    // Unified 16-bit Add/Sub (Track I.1) + opt-in Operand Isolation (Track 7.2b)
    final addA = mux(exFwdAddAQ, exFwdSrcData, exAddAQ);
    final addBInv = (mask16(exFwdAddBPosQ) & exFwdSrcData) |
        (mask16(exFwdAddBNegQ) & exFwdSrcDataInv) |
        (mask16(exFwdAddBNoneQ) & exAddBQ);
    final aluAddA =
        config.enableLowPower ? (mask16(exIsArithQ) & addA) : addA;
    final aluAddB =
        config.enableLowPower ? (mask16(exIsArithQ) & addBInv) : addBInv;
    final aluSub =
        config.enableLowPower ? (exIsArithQ & exArithSubQ) : exArithSubQ;
    final Logic arithRes;
    final Logic arithResInv;
    KoggeStoneHalf1? ksHalf1;
    if (use8Stage) {
      ksHalf1 = KoggeStoneHalf1(
        aluAddA,
        aluAddB,
        aluSub,
        name: '${name}_ks_half1',
      );
      final ksHalf2 = KoggeStoneHalf2(
        ex2G1Q!,
        ex2P1Q!,
        ex2PSumQ!,
        ex2PSumInvQ!,
        ex2CinQ!,
        name: '${name}_ks_half2',
      );
      arithRes = ksHalf2.sum;
      arithResInv = ksHalf2.sumInv;
    } else if (usePrefix) {
      final ksAdder = KoggeStoneAdder16(
        aluAddA,
        aluAddB,
        aluSub,
        name: '${name}_ks_adder16',
      );
      arithRes = ksAdder.sum;
      arithResInv = ksAdder.sumInv;
    } else {
      final arithSum17 =
          [aluAddA, aluSub].swizzle() + [aluAddB, aluSub].swizzle();
      arithRes = arithSum17.slice(16, 1);
      arithResInv = ~arithRes;
    }

    // Fast (non-adder) EX results computed in parallel with 16-bit adder
    //   - 4/5/7-stage: evaluated in EX from forwarded effL / effR
    //   - 8-stage (Phase 5 Q.1i): evaluated in EX2 from pure FFs (ex2EffLQ / ex2EffRQ),
    //     removing shift/rot/bitwise/mux depth from EX1 (0 extra cycles!).
    final isExLdReg = exOpQ.eq(Const(MicroRISC4Constants.opLdReg, width: 4));
    final isExLdImm4 = exOpQ.eq(Const(MicroRISC4Constants.opLdImm4, width: 4));
    final isExOr = exOpQ.eq(Const(MicroRISC4Constants.opOr, width: 4));
    final isExXor = exOpQ.eq(Const(MicroRISC4Constants.opXor, width: 4));
    final isExAnd = exOpQ.eq(Const(MicroRISC4Constants.opAnd, width: 4));
    final isExShift = exOpQ.eq(Const(MicroRISC4Constants.opShift, width: 4));
    final isExRotIncDec =
        exOpQ.eq(Const(MicroRISC4Constants.opRotIncDec, width: 4));

    final exConstOrImm = mux(
      exIsPush8Q & (~exIllegalSlot1Q),
      [Const(0, width: 8), exImm8Q].swizzle(),
      mux(
        isExLdImm4 & (~exIllegalSlot1Q),
        [Const(0, width: 12), exImm4Q].swizzle(),
        exPcPlus1Q,
      ),
    );

    final fastEffL = use8Stage ? ex2EffLQ! : effL;
    final fastEffR = use8Stage ? ex2EffRQ! : effR;
    final fastShadowL = config.enableShadowRegs
        ? (use8Stage ? ex2ShadowLQ! : effShadowL)
        : fastEffL;
    final fastRr = use8Stage ? ex2RrQ! : exRrQ;
    final fastBitwiseOp = use8Stage ? ex2BitwiseOpQ! : exOpQ.slice(1, 0);

    final shiftRes = mux(
      fastRr[1],
      mux(
        fastRr[0],
        fastShadowL,
        asr1(fastEffL),
      ),
      mux(
        fastRr[0],
        [Const(0, width: 1), fastEffL.slice(15, 1)].swizzle(),
        [fastEffL.slice(14, 0), Const(0, width: 1)].swizzle(),
      ),
    );
    final rotRes = mux(fastRr[0], rotr1(fastEffL), rotl1(fastEffL));
    final bitwiseRes = mux(
      fastBitwiseOp[1],
      fastEffR & fastEffL,
      mux(fastBitwiseOp[0], fastEffR ^ fastEffL, fastEffR | fastEffL),
    );
    // Phase 5 Q.2c: Flat 2-gate one-hot OR-of-ANDs replaces the 5-deep serial
    // priority mux chain on ex2_is_ld_reg_q -> m_data_inv_q (~0.25 ns saved on IHP 130 nm!).
    final stageFastData = use8Stage
        ? ((mask16(ex2IsShiftQ!) & shiftRes) |
            (mask16(ex2IsRotQ!) & rotRes) |
            (mask16(ex2IsBitwiseQ!) & bitwiseRes) |
            (mask16(ex2IsPush8Q!) &
                [fastEffL.slice(7, 0), ex2ConstOrImmQ!.slice(7, 0)].swizzle()) |
            (mask16(ex2IsLdRegQ!) & fastEffL) |
            (mask16(ex2IsConstQ!) & ex2ConstOrImmQ))
        : mux(
            exIllegalSlot1Q,
            exPcPlus1Q,
            mux(
              isExShift,
              shiftRes,
              mux(
                isExRotIncDec,
                rotRes,
                mux(
                  isExOr | isExXor | isExAnd,
                  bitwiseRes,
                  mux(
                    isExLdImm4,
                    [Const(0, width: 12), exImm4Q].swizzle(),
                    mux(
                      exIsPush8Q,
                      [fastEffL.slice(7, 0), exImm8Q].swizzle(),
                      mux(isExLdReg, fastEffL, exPcPlus1Q),
                    ),
                  ),
                ),
              ),
            ),
          );

    // Late-select Stage-4 (M) result: arithRes passes through strictly ONE 2:1 mux!
    final crossTrapClobbersR0 = hasEpc ? Const(0) : crossTrapTake;
    final stageIsArith = use8Stage ? ex2IsArithQ! : exIsArithQ;
    final stageWbEn = use8Stage ? ex2WbEnQ! : exWbEnQ;
    final stageWbIdx = use8Stage ? ex2WbIdxQ! : exWbIdxQ;
    final stageIsXchg =
        config.enableShadowRegs ? (use8Stage ? ex2IsXchgQ! : exIsXchgQ) : Const(0);
    final stageIllegalSlot1 = use8Stage ? ex2IllegalSlot1Q! : exIllegalSlot1Q;

    final nonArithWbData = mux(
      memIsWb,
      effectivePortBData,
      mux(crossTrapClobbersR0, exPcQ, stageFastData),
    );
    final useArithWb = (~memIsWb) & (~crossTrapClobbersR0) & stageIsArith;
    final nextWbData = mux(useArithWb, arithRes, nonArithWbData);
    final nextWbDataInv = (usePrefix || use8Stage)
        ? mux(useArithWb, arithResInv, ~nonArithWbData)
        : ~nextWbData;

    // Next-cycle Stage-4 (M in 5/7/8-stage, WB in 4-stage) forwarding metadata
    final nextWbEn = memIsWb | crossTrapClobbersR0 | (ex2Fire & stageWbEn);
    final nextWbIdx = mux(
      memIsWb,
      memDestQ,
      mux(crossTrapClobbersR0, Const(0, width: 2), stageWbIdx),
    );
    final nextWbXchg = config.enableShadowRegs
        ? ((~memIsWb) &
            (~crossTrapClobbersR0) &
            ex2Fire &
            stageIsXchg &
            (~stageIllegalSlot1))
        : Const(0);

    // Branch / Jump / Trap / ERET Resolution & BTB Misprediction Check
    //   - 4/5/7-stage: evaluated in EX from forwarded effL / effR
    //   - 8-stage (Phase 5 Q.1e): evaluated in EX2 from pure FFs (ex2EffLQ / ex2EffRQ),
    //     removing 16-bit zero-detect, target-mismatch, and redirect-target MUX from EX1
    //     with ZERO extra latency (still latches into M on the exact same cycle!).
    final exFallthroughSlot = (~exSlotQ) & (~exIsPush8Q);
    final exFallthroughTarget = mux(exFallthroughSlot, exPcQ, exPcPlus1Q);

    final brEffL = use8Stage ? ex2EffLQ! : effL;
    final brEffR = use8Stage ? ex2EffRQ! : effR;
    final brIllegalSlot1 = use8Stage ? ex2IllegalSlot1Q! : exIllegalSlot1Q;
    final brIsTrap = use8Stage ? ex2IsTrapQ! : exIsTrapQ;
    final brIsEretFire = hasEpc
        ? (use8Stage ? ex2IsEretQ! : exIsEretQ)
        : Const(0);
    final brIsJmp = use8Stage ? ex2IsJmpQ! : exIsJmpQ;
    final brIsLink = use8Stage ? ex2IsLinkQ! : exIsLinkQ;
    final brIsJmpZ = use8Stage ? ex2IsJmpZQ! : exIsJmpZQ;
    final brIsJmpM = use8Stage ? ex2IsJmpMQ! : exIsJmpMQ;
    final brPredTaken = useBtb
        ? (use8Stage ? ex2BtbUpdPredTakenQ! : exPredTakenQ!)
        : Const(0);
    final brPredTarget = useBtb
        ? (use8Stage ? ex2PredTargetQ! : exPredTargetQ!)
        : Const(0, width: 16);
    final brFallthroughSlot = useBtb
        ? (use8Stage ? ex2FallthroughSlotQ! : exFallthroughSlot)
        : Const(0);
    final brFallthroughTarget = useBtb
        ? (use8Stage ? ex2FallthroughTargetQ! : exFallthroughTarget)
        : Const(0, width: 16);

    final effLZero = brEffL.eq(Const(0, width: 16));
    final exIsSpecialRedirect = brIllegalSlot1 | brIsEretFire | brIsTrap;
    final exIsBtbBranch = brIsJmp | brIsLink | brIsJmpZ | brIsJmpM;
    final exActualTaken = exIsSpecialRedirect |
        brIsJmp |
        brIsLink |
        (brIsJmpZ & effLZero) |
        (brIsJmpM & brEffL[15]);

    final exTrapTarget = computeTrapTarget(brEffL.slice(3, 0));
    final crossTrapTarget = computeTrapTarget(crossTrapNum);
    final exRegBranchTarget = mux(brIsJmpZ | brIsJmpM, brEffR, brEffL);
    final exBranchTarget = mux(
      brIllegalSlot1,
      trapAlignFaultConst,
      mux(
        brIsEretFire,
        effEpc,
        mux(
          brIsTrap,
          exTrapTarget,
          exRegBranchTarget,
        ),
      ),
    );

    // When BTB is enabled, compare actual (taken, target) against predicted:
    //   - pred=1, actual=0 at slot 0 non-PUSH8 -> redirect to (exPcQ, slot 1)!
    //   - pred=1, actual=0 at slot 1 or PUSH8  -> redirect to (exPcPlus1Q, slot 0)
    //   - pred=0, actual=1 (or target mismatch)-> redirect to (exBranchTarget, slot 0)
    final exTargetMismatch =
        useBtb ? (~exRegBranchTarget.eq(brPredTarget)) : Const(0);
    final exMispredict = useBtb
        ? (exIsSpecialRedirect |
            (exActualTaken ^ brPredTaken) |
            (exActualTaken & brPredTaken & exTargetMismatch))
        : exActualTaken;
    final exRedirectTarget = useBtb
        ? mux(exActualTaken, exBranchTarget, brFallthroughTarget)
        : exBranchTarget;
    final exRedirectSlot =
        useBtb ? ((~exActualTaken) & brFallthroughSlot) : Const(0);

    // 4-stage resolves flush/redirect combinationally in EX;
    // 5-stage registers exMispredict/exRedirectTarget into pure FFs for Stage 4 (BR/MEM)!
    final exTakeBranch = exFireIdle & (~memBusy) & exMispredict;
    final flush = use5Stage
        ? (mBrFlush | crossTrapTake)
        : (crossTrapTake | exTakeBranch);
    final redirectTarget = use5Stage
        ? mux(crossTrapTake, crossTrapTarget, mBrTargetQ!)
        : mux(crossTrapTake, crossTrapTarget, exRedirectTarget);
    final redirectSlot = useBtb
        ? (use5Stage
            ? ((~crossTrapTake) & mBrSlotQ!)
            : ((~crossTrapTake) & exRedirectSlot))
        : Const(0);

    // BTB update controls (from Stage 4 pure FFs in 5-stage, or EX in 4-stage)
    final btbUpdEn = useBtb
        ? (use5Stage
            ? mBtbUpdEnQ!
            : (exFireIdle & (~memBusy) & (exIsBtbBranch | exPredTakenQ!)))
        : Const(0);
    final btbUpdIsBranch =
        useBtb ? (use5Stage ? mBtbUpdIsBranchQ! : exIsBtbBranch) : Const(0);
    final btbUpdTaken =
        useBtb ? (use5Stage ? mBtbUpdTakenQ! : exActualTaken) : Const(0);
    final btbUpdPredTaken =
        useBtb ? (use5Stage ? mBtbUpdPredTakenQ! : exPredTakenQ!) : Const(0);
    final btbUpdTargetMismatch = useBtb
        ? (use5Stage ? mBtbUpdTargetMismatchQ! : exTargetMismatch)
        : Const(0);
    final btbUpdIdx = useBtb
        ? (use5Stage ? mBtbUpdIdxQ! : exPcQ.slice(btbAw - 1, 0))
        : Const(0, width: btbAw);
    final btbUpdTag = useBtb
        ? (use5Stage ? mBtbUpdTagQ! : exPcQ.slice(btbTagHi, btbAw))
        : Const(0, width: btbTagWidth);
    final btbUpdSlot =
        useBtb ? (use5Stage ? mBtbUpdSlotQ! : exSlotQ) : Const(0);
    final btbUpdTarget = useBtb
        ? (use5Stage ? mBtbUpdTargetQ! : exRegBranchTarget)
        : Const(0, width: 16);

    // External SDRAM-cached store detector (checks effR BEFORE 16-bit adder!)
    final isExtPoke = useExtCache ? isExtAddr(effR) : Const(0);
    final isExtPredec = useExtCache
        ? (isExtAddr(effR) | effR.eq(Const(0, width: 16)))
        : Const(0);
    final exIsExtStore = useExtCache
        ? mux(exIsPushQ, isExtPredec, isExtPoke)
        : Const(0);

    // =========================================================================
    // Stage 1 (IF) & Stage 2 (ID/RF): Prefetch Queue + Optional IF-BTB
    // =========================================================================
    // Thermometer count flags (ZERO adder/comparator delay!):
    //   iqEmpty   = ~iqThermQ[0]
    //   iqHasRoom = (count < depth/2) = ~iqThermQ[(depth/2) - 1]
    final iqEmpty = ~iqThermQ[0];
    final iqNotEmpty = iqThermQ[0];
    final iqHasRoom = ~iqThermQ[(iqDepth >> 1) - 1];

    // Compact IF-BTB Lookup (1W1R DPR16X4 / AsicSmallRam + valid/2-bit cnt FFs)
    Logic btbHit = Const(0);
    Logic btbRdSlot = Const(0);
    Logic btbRdTarget = Const(0, width: 16);
    if (useBtb) {
      btbRamWeSig! <=
          (btbUpdEn &
              btbUpdIsBranch &
              btbUpdTaken &
              ((~btbUpdPredTaken) | btbUpdTargetMismatch));
      btbRamWaddrSig! <= btbUpdIdx;
      if (useFastAsicBtb) {
        // Fanout-isolated 4-bit mirror registers (KeepConstSyncReg) so portAAddr[3:0]
        // never drives both giant SRAM macros and the 464-bit BTB read mux tree!
        final idxRstVal = config.trapTableBase & ((1 << btbAw) - 1);
        final btbIdxTagReg = KeepConstSyncReg(
          clk: clk,
          reset: resetActive,
          d: nextPortAIdx!,
          width: btbAw,
          resetValue: idxRstVal,
          name: '${name}_btb_idx_tag',
        );
        final btbIdxTgtLoReg = KeepConstSyncReg(
          clk: clk,
          reset: resetActive,
          d: nextPortAIdx,
          width: btbAw,
          resetValue: idxRstVal,
          name: '${name}_btb_idx_tgt_lo',
        );
        final btbIdxTgtHiReg = KeepConstSyncReg(
          clk: clk,
          reset: resetActive,
          d: nextPortAIdx,
          width: btbAw,
          resetValue: idxRstVal,
          name: '${name}_btb_idx_tgt_hi',
        );
        final btbTgtLoRdata = MemoryFactory.createSmallRam(
          target: config.memoryTarget,
          clk: clk,
          waddr: btbRamWaddrSig,
          wdata: btbUpdTarget.slice(7, 0),
          we: btbRamWeSig,
          raddr: btbIdxTgtLoReg.q,
          addrWidth: btbAw,
          dataWidth: 8,
          name: '${name}_btb_tgt_lo_ram',
        );
        final btbTgtHiRdata = MemoryFactory.createSmallRam(
          target: config.memoryTarget,
          clk: clk,
          waddr: btbRamWaddrSig,
          wdata: [btbUpdSlot, btbUpdTarget.slice(15, 8)].swizzle(),
          we: btbRamWeSig,
          raddr: btbIdxTgtHiReg.q,
          addrWidth: btbAw,
          dataWidth: 9,
          name: '${name}_btb_tgt_hi_ram',
        );
        btbRdSlot = btbTgtHiRdata[8];
        btbRdTarget = [btbTgtHiRdata.slice(7, 0), btbTgtLoRdata].swizzle();
        // Parallel tag/valid/cnt match + 1-bit 16:1 mux (fanout = 8 on idxTag!)
        final curTag = portAAddr.slice(btbTagHi, btbAw);
        final btbEntryHits = [
          for (var i = 0; i < btbEntries; i++)
            btbValid[i] & btbCnt[i][1] & btbTagRegs[i].eq(curTag),
        ];
        btbHit = (~suppressNextBtbQ!) & _muxTree(btbIdxTagReg.q, btbEntryHits);
      } else {
        final btbRdIdx = portAAddr.slice(btbAw - 1, 0);
        btbRamWdataSig! <= [btbUpdTarget, btbUpdSlot, btbUpdTag].swizzle();
        final btbRamRdata = MemoryFactory.createSmallRam(
          target: config.memoryTarget,
          clk: clk,
          waddr: btbRamWaddrSig,
          wdata: btbRamWdataSig,
          we: btbRamWeSig,
          raddr: btbRdIdx,
          addrWidth: btbAw,
          dataWidth: btbEntryWidth,
          name: '${name}_btb_ram',
        );
        final btbRdTag = btbRamRdata.slice(btbTagWidth - 1, 0);
        btbRdSlot = btbRamRdata[btbTagWidth];
        btbRdTarget =
            btbRamRdata.slice(btbTagWidth + 16, btbTagWidth + 1);
        final btbRdValid = _muxTree(btbRdIdx, btbValid);
        final btbRdTaken = _muxTree(btbRdIdx, [for (final c in btbCnt) c[1]]);
        btbHit = (~suppressNextBtbQ!) &
            btbRdValid &
            btbRdTaken &
            btbRdTag.eq(portAAddr.slice(btbTagHi, btbAw));
      }
    }
    final btbFetchBundle =
        useBtb ? [btbHit, btbRdSlot, btbRdTarget].swizzle() : null;
    final if2BtbBundleQ = (use7Stage && useBtb)
        ? [if2BtbHitQ!, if2BtbSlotQ!, if2BtbTargetQ!].swizzle()
        : null;

    final if2BtbHitEff = (use7Stage && useBtb)
        ? (ramPortAReplay != null
            ? (if2BtbHitQ! & (~ramPortAReplay))
            : if2BtbHitQ!)
        : Const(0);
    if (portACancelSig != null) {
      portACancelSig <= (flush | if2BtbHitEff);
    }
    if (portAFlushSig != null) {
      portAFlushSig <= flush;
    }

    // Note: If(flush, ...) directly clears iqCntQ/iqWrPtrQ/iqRdPtrQ/idValidQ,
    // so paRespValid/icRespPush/idAdvance/iqPop do NOT need ~flush in their cones!
    // Under pipelined L0 miss replay (Phase 5 Q.1c / Q.1h):
    //   - readLatency == 1: ramPortAReplay squashes the 1 missed fetch in paV1Q.
    //   - readLatency == 2 (2-stage L0 tag check): ramPortAReplay fires at Cycle T+2,
    //     squashing the missed fetch at paV2Q AND the younger fetch at paV1Q!
    final paV1Valid =
        ramPortAReplay != null ? (paV1Q & (~ramPortAReplay)) : paV1Q;
    final paRespValid = config.memReadLatency == 2
        ? (ramPortAReplay != null ? (paV2Q & (~ramPortAReplay)) : paV2Q)
        : paV1Valid;
    final paRespPred = useBtb
        ? (config.memReadLatency == 2
            ? paPred2Q!
            : (use7Stage ? if2BtbBundleQ! : paPred1Q!))
        : null;
    final extIfIsIdle = extIfStQ.eq(Const(_extIfIdle, width: 2));
    final extIfIsReq = extIfStQ.eq(Const(_extIfReq, width: 2));
    final extIfIsWait = extIfStQ.eq(Const(_extIfWait, width: 2));
    final extIfActive = useExtCache ? (~extIfIsIdle) : Const(0);
    final icRespPush = useExtCache
        ? (extIfIsWait & icRespValidIn & (~extIfDropQ))
        : Const(0);
    final ifPushValid = paRespValid | icRespPush;
    final ifPushData =
        useExtCache ? mux(icRespPush, icRespDataIn, portARdata) : portARdata;
    final ifPushPred = useBtb
        ? (useExtCache ? mux(icRespPush, extIfPredQ!, paRespPred!) : paRespPred!)
        : null;

    // 8x16 1W1R Backing Prefetch Queue (DPR16X4 on ECP5, one-hot KeepConstSyncReg FFs on ASIC)
    final iqPushSig = Logic(name: 'iq_push');
    final ifPushIsPush8 = ifPushData.slice(7, 2).eq(Const(0x3E, width: 6));
    KeepConstSyncReg? iqRdOhWordReg;
    KeepConstSyncReg? iqRdOhPredReg;
    final Logic iqRamRdata;
    final Logic iqRamIsPush8;
    final Logic? iqPredRdata;
    if (useFastAsicIq) {
      iqRdOhWordReg = KeepConstSyncReg(
        clk: clk,
        reset: resetActive | flush,
        d: iqRdOhNextSig!,
        width: iqDepth,
        resetValue: 1,
        name: '${name}_iq_rd_oh_w',
      );
      if (useBtb) {
        iqRdOhPredReg = KeepConstSyncReg(
          clk: clk,
          reset: resetActive | flush,
          d: iqRdOhNextSig,
          width: iqDepth,
          resetValue: 1,
          name: '${name}_iq_rd_oh_p',
        );
      }
      for (final e in iqWordEntries) {
        e.put(0);
      }
      for (final e in iqPredEntries) {
        e.put(0);
      }
      Sequential(coreClk, [
        for (var k = 0; k < iqDepth; k++)
          If(iqPushSig & iqWrOhQ![k], then: [
            iqWordEntries[k] < [ifPushIsPush8, ifPushData].swizzle(),
            if (useBtb) iqPredEntries[k] < ifPushPred!,
          ]),
      ]);
      final iqWordOut = _oneHotRead(iqRdOhWordReg.q, iqWordEntries);
      iqRamRdata = iqWordOut.slice(15, 0);
      iqRamIsPush8 = iqWordOut[16];
      iqPredRdata =
          useBtb ? _oneHotRead(iqRdOhPredReg!.q, iqPredEntries) : null;
    } else {
      final rawIqRdata = MemoryFactory.createSmallRam(
        target: config.memoryTarget,
        clk: clk,
        waddr: iqWrPtrQ!,
        wdata: ifPushData,
        we: iqPushSig,
        raddr: iqRdPtrQ!,
        addrWidth: iqAw,
        dataWidth: 16,
        name: '${name}_iq_ram',
      );
      iqRamRdata = rawIqRdata;
      iqRamIsPush8 = rawIqRdata.slice(7, 2).eq(Const(0x3E, width: 6));
      iqPredRdata = useBtb
          ? MemoryFactory.createSmallRam(
              target: config.memoryTarget,
              clk: clk,
              waddr: iqWrPtrQ,
              wdata: ifPushPred!,
              we: iqPushSig,
              raddr: iqRdPtrQ,
              addrWidth: iqAw,
              dataWidth: 18,
              name: '${name}_iq_pred_ram',
            )
          : null;
    }

    // ID decodes strictly from pure flip-flop idWordQ (ZERO DPR16X4 on ID path!)
    // In 7-stage mode, ID only stalls when BOTH RF is occupied AND EX is stalled.
    final idHold = use7Stage ? (rfValidQ! & exHold) : exHold;
    final idAdvance = idValidQ & (~idHold);
    final idByte = mux(idSlotQ, idWordQ.slice(15, 8), idWordQ.slice(7, 0));
    final idOp = idByte.slice(7, 4);
    final idRr = idByte.slice(3, 2);
    final idRl = idByte.slice(1, 0);
    final idImm4 = idByte.slice(3, 0);
    final idImm8 = idWordQ.slice(15, 8);
    final idPcPlus1 = usePrefix
        ? PrefixIncrementer16(idPcQ, name: '${name}_id_pc_inc').sum
        : (idPcQ + 1);

    // ID Pre-Decode
    final idIsLdReg = idOp.eq(Const(MicroRISC4Constants.opLdReg, width: 4));
    final idIsLdImm4 = idOp.eq(Const(MicroRISC4Constants.opLdImm4, width: 4));
    final idIsPeek = idOp.eq(Const(MicroRISC4Constants.opLdPeek, width: 4));
    final idIsPoke = idOp.eq(Const(MicroRISC4Constants.opLdPoke, width: 4));
    final idIsPop = idOp.eq(Const(MicroRISC4Constants.opLdPostinc, width: 4));
    final idIsPush = idOp.eq(Const(MicroRISC4Constants.opLdPredec, width: 4));
    final idIsAdd = idOp.eq(Const(MicroRISC4Constants.opAdd, width: 4));
    final idIsSub = idOp.eq(Const(MicroRISC4Constants.opSub, width: 4));
    final idIsOr = idOp.eq(Const(MicroRISC4Constants.opOr, width: 4));
    final idIsXor = idOp.eq(Const(MicroRISC4Constants.opXor, width: 4));
    final idIsAnd = idOp.eq(Const(MicroRISC4Constants.opAnd, width: 4));
    final idIsShift = idOp.eq(Const(MicroRISC4Constants.opShift, width: 4));
    final idIsRotIncDec =
        idOp.eq(Const(MicroRISC4Constants.opRotIncDec, width: 4));
    final idIsJmpZ = idOp.eq(Const(MicroRISC4Constants.opJmpZ, width: 4));
    final idIsJmpM = idOp.eq(Const(MicroRISC4Constants.opJmpM, width: 4));
    final idIsSpecial =
        idOp.eq(Const(MicroRISC4Constants.opJmpSpecial, width: 4));

    final idIsEret = hasEpc
        ? idByte.eq(Const(MicroRISC4Constants.opEretByte, width: 8))
        : Const(0);
    final idIsNop = (~idIsEret) & idIsLdReg & idRr.eq(idRl);
    final idIsXchg = idIsShift &
        idRr.eq(Const(MicroRISC4Constants.subShiftXchg, width: 2));
    final idIsInc =
        idIsRotIncDec & idRr.eq(Const(MicroRISC4Constants.subInc, width: 2));
    final idIsDec =
        idIsRotIncDec & idRr.eq(Const(MicroRISC4Constants.subDec, width: 2));
    final idIsJmp =
        idIsSpecial & idRr.eq(Const(MicroRISC4Constants.subJmp, width: 2));
    final idIsLink =
        idIsSpecial & idRr.eq(Const(MicroRISC4Constants.subLink, width: 2));
    // Pre-decoded PUSH8 bit from pure FF idWordIsPush8Q (ZERO idByte/opcode decode!)
    final idIsPush8 = (~idSlotQ) & idWordIsPush8Q;
    final idIsTrap =
        idIsSpecial & idRr.eq(Const(MicroRISC4Constants.subTrap, width: 2));
    final idIllegalSlot1 = idSlotQ & idIsSpecial & (idRr[1] | idRr[0]);

    // FWFT refill control for idWordQ / iqRam:
    // bypassDirect & iqPush depend ONLY on pure IF FFs (ZERO EX/exHold path into DPR16X4.WRE!)
    final idInstPredTaken = useBtb
        ? (idPredTakenQ! & (idSlotQ.eq(idPredSlotQ!) | idIsPush8))
        : Const(0);
    // Phase 5 Q.1f / Q.3a: Registered 1-bit idConsumesWordQ allows iqPop & idNeedsRefill
    // to collapse into a single OAI21 gate pair directly before the late exHold MUX2!
    final idRefillIfGo = (~idValidQ) | idConsumesWordQ;
    final idRefillIfHold = use7Stage
        ? ((~idValidQ) | (idConsumesWordQ & (~rfValidQ!)))
        : (~idValidQ);
    final idNeedsRefill = mux(exHold, idRefillIfHold, idRefillIfGo);
    final bypassDirect = (~idValidQ) & iqEmpty & ifPushValid;
    final iqPopIfGo = iqNotEmpty & idRefillIfGo;
    final iqPopIfHold = iqNotEmpty & idRefillIfHold;
    final iqPush = ifPushValid & (~bypassDirect);
    iqPushSig <= iqPush;

    // Pre-select thermometer, rdPtr, idPcQ, and idSlotQ for exHold=1 vs exHold=0
    // from 100% pure FFs so late exHold passes through strictly ONE 2:1 MUX!
    final iqThermUp =
        [iqThermQ.slice(iqDepth - 2, 0), Const(1, width: 1)].swizzle();
    final iqThermDn =
        [Const(0, width: 1), iqThermQ.slice(iqDepth - 1, 1)].swizzle();
    final iqThermIfNoPop = mux(iqPush, iqThermUp, iqThermQ);
    final iqThermIfPop = mux(iqPush, iqThermQ, iqThermDn);
    final iqThermIfExHold = mux(iqPopIfHold, iqThermIfPop, iqThermIfNoPop);
    final iqThermIfNoExHold = mux(iqPopIfGo, iqThermIfPop, iqThermIfNoPop);
    Logic? iqRdPtrIfExHold;
    Logic? iqRdPtrIfNoExHold;
    if (useFastAsicIq) {
      final iqRdOhCur = iqRdOhWordReg!.q;
      final iqRdOhRot =
          [iqRdOhCur.slice(iqDepth - 2, 0), iqRdOhCur[iqDepth - 1]].swizzle();
      final iqRdOhIfExHold = mux(iqPopIfHold, iqRdOhRot, iqRdOhCur);
      final iqRdOhIfNoExHold = mux(iqPopIfGo, iqRdOhRot, iqRdOhCur);
      iqRdOhNextSig! <= mux(exHold, iqRdOhIfExHold, iqRdOhIfNoExHold);
    } else {
      final iqRdPtrPlus1 = iqRdPtrQ! + Const(1, width: iqAw);
      iqRdPtrIfExHold = mux(iqPopIfHold, iqRdPtrPlus1, iqRdPtrQ);
      iqRdPtrIfNoExHold = mux(iqPopIfGo, iqRdPtrPlus1, iqRdPtrQ);
    }
    final idNextPc =
        useBtb ? mux(idInstPredTaken, idPredTargetQ!, idPcPlus1) : idPcPlus1;
    final idPcStep = idValidQ & idConsumesWordQ;
    final idPcIfGo = mux(idPcStep, idNextPc, idPcQ);
    final idPcIfHold =
        use7Stage ? mux(idPcStep & (~rfValidQ!), idNextPc, idPcQ) : idPcQ;
    final idSlotIfGo = mux(idValidQ, ~idConsumesWordQ, idSlotQ);
    final idSlotIfHold =
        use7Stage ? mux(idValidQ & (~rfValidQ!), ~idConsumesWordQ, idSlotQ) : idSlotQ;
    final nextSlotOnRefill = (~idValidQ) & idSlotQ;
    final iqConsumesNext = nextSlotOnRefill |
        iqRamIsPush8 |
        (useBtb ? (iqPredRdata![17] & (~iqPredRdata[16])) : Const(0));
    final bypassConsumesNext = nextSlotOnRefill |
        ifPushIsPush8 |
        (useBtb ? (ifPushPred![17] & (~ifPushPred[16])) : Const(0));

    final idUseRegLAsAddA = idIsPop | idIsRotIncDec;
    final idUseOneAsAddB = idIsPop | idIsPush | idIsRotIncDec;
    final idArithSub = idIsSub | idIsPush | idIsDec;
    final idIsArith = (~idIllegalSlot1) &
        (idIsPop | idIsPush | idIsAdd | idIsSub | idIsInc | idIsDec);
    final idIsLoad = (~idIllegalSlot1) & (idIsPeek | idIsPop);
    final idIsStore = (~idIllegalSlot1) & (idIsPoke | idIsPush);
    final idIsCtrlFlow =
        idIsJmpZ | idIsJmpM | (idIsSpecial & (~idIsPush8)) | idIsEret;
    final idNeedsMemIdle = idIllegalSlot1 |
        idIsLoad |
        idIsStore |
        idIsCtrlFlow |
        (useBtb ? idInstPredTaken : Const(0));

    // Balanced binary-tree OR for idNormalWbEn (4 OR levels instead of 14 serial!)
    final idWbGrp0 =
        (idIsLdReg & (~idIsEret) & (~idIsNop)) | idIsLdImm4 | idIsPop | idIsPush;
    final idWbGrp1 = idIsAdd | idIsSub | idIsOr | idIsXor;
    final idWbGrp2 = idIsAnd |
        (config.enableShadowRegs ? idIsShift : (idIsShift & (~idIsXchg))) |
        idIsRotIncDec;
    final idWbGrp3 = idIsLink | idIsPush8 | idIsTrap;
    final idNormalWbEn = (idWbGrp0 | idWbGrp1) | (idWbGrp2 | idWbGrp3);
    final idWbEn = idIllegalSlot1 | idNormalWbEn;
    final idWbForceR0 = idIllegalSlot1 | idIsLdImm4 | idIsLink | idIsTrap;
    final idWbUseRl = idIsPop | idIsShift | idIsRotIncDec | idIsPush8;
    final idWbIdx = mux(
      idWbForceR0,
      Const(0, width: 2),
      mux(idWbUseRl, idRl, idRr),
    );
    // Pre-decoded 4-bit one-hot register usage mask for 1-PFUMX loadHazard in EX.
    // Computed directly per slot from `idWordQ` so late `idSlotQ` traverses strictly
    // ONE 2:1 mux instead of `idByte -> opcode decode -> idNormalWbEn -> idWbIdx`.
    Logic buildSlotRegMask(Logic byte, {required bool isSlot1}) {
      final op = byte.slice(7, 4);
      final rr = byte.slice(3, 2);
      final rl = byte.slice(1, 0);
      final isLdReg = op.eq(Const(MicroRISC4Constants.opLdReg, width: 4));
      final isLdImm4 = op.eq(Const(MicroRISC4Constants.opLdImm4, width: 4));
      final isSpecial =
          op.eq(Const(MicroRISC4Constants.opJmpSpecial, width: 4));
      final rrEqRl = rr.eq(rl);
      final isNopOrEret = isLdReg & rrEqRl;
      final isIllegalSlot1 =
          isSlot1 ? (isSpecial & (rr[1] | rr[0])) : Const(0, width: 1);
      final touchRr = (isLdReg & (~rrEqRl)) |
          op.eq(Const(MicroRISC4Constants.opLdPoke, width: 4)) |
          op.eq(Const(MicroRISC4Constants.opLdPredec, width: 4)) |
          op.eq(Const(MicroRISC4Constants.opAdd, width: 4)) |
          op.eq(Const(MicroRISC4Constants.opSub, width: 4)) |
          op.eq(Const(MicroRISC4Constants.opOr, width: 4)) |
          op.eq(Const(MicroRISC4Constants.opXor, width: 4)) |
          op.eq(Const(MicroRISC4Constants.opAnd, width: 4)) |
          op.eq(Const(MicroRISC4Constants.opJmpZ, width: 4)) |
          op.eq(Const(MicroRISC4Constants.opJmpM, width: 4));
      final touchRl = (~isLdImm4) & (~isNopOrEret) & (~isIllegalSlot1);
      // Force R0 on LD_IMM4, LINK (sub=1), TRAP (sub=3), and slot-1 illegal trap.
      final forceR0 =
          isLdImm4 | (isSpecial & (isSlot1 ? (rr[1] | rr[0]) : rr[0]));
      return [
        for (var k = 3; k >= 0; k--)
          (touchRr & rr.eq(Const(k, width: 2))) |
              (touchRl & rl.eq(Const(k, width: 2))) |
              (k == 0 ? forceR0 : Const(0, width: 1)),
      ].swizzle();
    }

    final idRegMask = mux(
      idSlotQ,
      buildSlotRegMask(idWordQ.slice(15, 8), isSlot1: true),
      buildSlotRegMask(idWordQ.slice(7, 0), isSlot1: false),
    );

    // Stage 4 (RF/FWD) operand sources: pure FFs (rf*Q) in 7-stage mode, or ID wires in 4/5-stage!
    final rfRrSrc = use7Stage ? rfRrQ! : idRr;
    final rfRlSrc = use7Stage ? rfRlQ! : idRl;
    final rfUseRegLAsAddASrc = use7Stage ? rfUseRegLAsAddAQ! : idUseRegLAsAddA;
    final rfUseOneAsAddBSrc = use7Stage ? rfUseOneAsAddBQ! : idUseOneAsAddB;
    final rfArithSubSrc = use7Stage ? rfArithSubQ! : idArithSub;

    // Flattened one-hot Register-File Read + Pure-FF M->RF & WB->RF Bypass
    // Removes serial `getReg(4:1) -> WB mux -> M mux -> useOne mux -> sub xor`
    // and breaks up `rf_rl_q[0]` fanout via pre-decoded one-hot `rfRlOhQ`/`rfRrOhQ`.
    Logic readRfFlat(Logic idx, Logic? oh) {
      final eqM = use5Stage ? (mFwdValid & mWbIdxQ!.eq(idx)) : Const(0);
      final eqWb = (~eqM) & wbFwdValid & wbWbIdxQ.eq(idx);
      final fromRf = (~eqM) & (~eqWb);
      final sel0 = fromRf & (oh != null ? oh[0] : ((~idx[1]) & (~idx[0])));
      final sel1 = fromRf & (oh != null ? oh[1] : ((~idx[1]) & idx[0]));
      final sel2 = fromRf & (oh != null ? oh[2] : (idx[1] & (~idx[0])));
      final sel3 = fromRf & (oh != null ? oh[3] : (idx[1] & idx[0]));
      final rfVal = (mask16(sel0) & r[0]) |
          (mask16(sel1) & r[1]) |
          (mask16(sel2) & r[2]) |
          (mask16(sel3) & r[3]);
      final wbTerm = mask16(eqWb) & wbDataQ;
      return use5Stage ? ((mask16(eqM) & mDataQ!) | wbTerm | rfVal) : (wbTerm | rfVal);
    }
    Logic getShadowReg(Logic idx) => mux(
          idx[1],
          mux(idx[0], shadowR[3], shadowR[2]),
          mux(idx[0], shadowR[1], shadowR[0]),
        );
    final rfRegR = readRfFlat(rfRrSrc, rfRrOhQ);
    final rfRegL = readRfFlat(rfRlSrc, rfRlOhQ);
    final rfShadowLWb = config.enableShadowRegs
        ? mux(wbValidQ & wbXchgQ & wbWbIdxQ.eq(rfRlSrc), wbShadowDataQ,
            getShadowReg(rfRlSrc))
        : Const(0, width: 16);
    final rfShadowL = (use5Stage && config.enableShadowRegs)
        ? mux(mValidQ! & mXchgQ! & mWbIdxQ!.eq(rfRlSrc), mShadowDataQ!,
            rfShadowLWb)
        : rfShadowLWb;

    // Pre-selected adder operands & pure-FF forwarding flags latched into RF/EX
    // In 7/8-stage mode, `rfAddAIdxQ`/`rfAddAOhQ` are registered in ID->RF so
    // `rfAddA` reads in parallel with `rfRegR`/`rfRegL` (zero post-RF mux!).
    final rfAddAIdx = use7Stage
        ? rfAddAIdxQ!
        : mux(rfUseRegLAsAddASrc, rfRlSrc, rfRrSrc);
    final rfAddA = use7Stage
        ? readRfFlat(rfAddAIdxQ!, rfAddAOhQ)
        : mux(rfUseRegLAsAddASrc, rfRegL, rfRegR);
    // Flat parallel select removes serial `rfUseOneAsAddBSrc` mux before `~`.
    final rfAddBConstOne = mux<Logic>(
      rfArithSubSrc,
      Const(0xFFFE, width: 16),
      Const(0x0001, width: 16),
    );
    final rfAddB = (mask16((~rfUseOneAsAddBSrc) & (~rfArithSubSrc)) & rfRegL) |
        (mask16((~rfUseOneAsAddBSrc) & rfArithSubSrc) & (~rfRegL)) |
        (mask16(rfUseOneAsAddBSrc) & rfAddBConstOne);
    final rfFwdR = nextWbEn & nextWbIdx.eq(rfRrSrc);
    final rfFwdL = nextWbEn & nextWbIdx.eq(rfRlSrc);
    final rfFwdShadowL = nextWbXchg & nextWbIdx.eq(rfRlSrc);
    final rfFwdAddA = nextWbEn & nextWbIdx.eq(rfAddAIdx);
    final rfFwdAddB = (~rfUseOneAsAddBSrc) & nextWbEn & nextWbIdx.eq(rfRlSrc);
    final rfFwdAddBPos = rfFwdAddB & (~rfArithSubSrc);
    final rfFwdAddBNeg = rfFwdAddB & rfArithSubSrc;
    final rfFwdAddBNone = ~rfFwdAddB;
    final exAddAIdx = mux(exUseRegLAsAddAQ, exRlQ, exRrQ);

    // IF Address Sequencing Helpers (zero +1 adder on flush; in 7-stage BTB is
    // pipelined into IF2 so portAAddr only sees PrefixIncrementer16!)
    final portAAddrPlus1 = usePrefix
        ? PrefixIncrementer16(portAAddr, name: '${name}_if_pc_inc').sum
        : (portAAddr + 1);
    final nextPortAAddr = (useBtb && !use7Stage)
        ? mux(btbHit, btbRdTarget, portAAddrPlus1)
        : portAAddrPlus1;
    final isExtPortA = useExtCache ? isExtAddr(portAAddr) : Const(0);
    final isExtNextPortA = useExtCache ? isExtAddr(nextPortAAddr) : Const(0);
    final isExtIf2BtbTarget = (useExtCache && use7Stage && useBtb)
        ? isExtAddr(if2BtbTargetQ!)
        : Const(0);
    final isExtRedirect = useExtCache ? isExtAddr(redirectTarget) : Const(0);
    final paRawLaunch =
        ramPortAStall != null ? (portAEn & (~ramPortAStall)) : portAEn;
    final paLaunch =
        (use7Stage && useBtb) ? ((~if2BtbHitEff) & paRawLaunch) : paRawLaunch;
    final localInFlight = portAEn |
        paV1Q |
        (config.memReadLatency == 2 ? paV2Q : Const(0));
    final extIfWillBeIdleOnFlush = useExtCache
        ? (extIfIsIdle |
            (extIfIsReq & (~icReqReadyIn)) |
            (extIfIsWait & icRespValidIn))
        : Const(1);

    // Track I.3b: When 7-stage+BTB+1P-SRAM without ext-cache, pre-select
    // flush/BTB/inc targets from pure FFs so late ramPortAStall sits on ONE
    // outermost 2:1 MUX directly into portAAddr & KeepSyncReg btb_idx!
    final useFastFlatPortA =
        use7Stage && useBtb && !useExtCache && ramPortAStall != null;
    Logic? fastPortANext;
    if (useFastFlatPortA) {
      final btbOrNext = mux(if2BtbHitEff, if2BtbTargetQ!, nextPortAAddr);
      final replayOrBtb = ramPortAReplay != null
          ? mux(ramPortAReplay, ramPortAReplayAddr16!, btbOrNext)
          : btbOrNext;
      final preTarget = mux(flush, redirectTarget, replayOrBtb);
      final hasRedirect = ramPortAReplay != null
          ? (flush | ramPortAReplay | if2BtbHitEff)
          : (flush | if2BtbHitEff);
      // Late-select `ramPortAStall` (pure FF `l0BusyQ` when pipelined L0 active):
      final nonStallNext = mux(hasRedirect | portAEn, preTarget, portAAddr);
      final stallHoldNext = mux(hasRedirect, preTarget, portAAddr);
      fastPortANext = mux(ramPortAStall, stallHoldNext, nonStallNext);
      if (ramPortAAddrNextSig != null) {
        ramPortAAddrNextSig <= fastPortANext.slice(addrHigh, 0);
      }
    }

    if (useFastAsicBtb) {
      if (useFastFlatPortA) {
        nextPortAIdx! <= fastPortANext!.slice(btbAw - 1, 0);
      } else {
        final extIfBtbLaunch = useExtCache
            ? ((~portAEn) &
                (~extIfActive) &
                iqHasRoom &
                isExtPortA &
                (~localInFlight))
            : Const(0);
        final nextPortAIdxNormal = mux(
          if2BtbHitQ!,
          if2BtbTargetQ!.slice(btbAw - 1, 0),
          mux(
            paRawLaunch,
            nextPortAAddr.slice(btbAw - 1, 0),
            useExtCache
                ? mux(
                    extIfBtbLaunch,
                    mux(btbHit, btbRdTarget, portAAddrPlus1)
                        .slice(btbAw - 1, 0),
                    portAAddr.slice(btbAw - 1, 0),
                  )
                : portAAddr.slice(btbAw - 1, 0),
          ),
        );
        nextPortAIdx! <= mux(
          flush,
          redirectTarget.slice(btbAw - 1, 0),
          nextPortAIdxNormal,
        );
      }
    }

    // =========================================================================
    // Unconditional Non-Reset Datapath Latches (Track I.2b, I.3c & Phase 5 Q.1)
    // Removes sync-reset gates & cuts rst_n fanout across ~412 pure datapath
    // FFs (all consumers are strictly gated by reset-to-0 valid/en/fwd FFs).
    // =========================================================================
    exValRQ.put(0);
    exValLQ.put(0);
    if (config.enableShadowRegs) exShadowLQ.put(0);
    exAddAQ.put(0);
    exAddBQ.put(0);
    exImm4Q.put(0);
    exImm8Q.put(0);
    if (useBtb) exPredTargetQ!.put(0);
    exPcPlus1Q.put(0);
    Sequential(coreClk, [
      If(exHold, then: [
        // Capture any active Stage-4->EX forwarded values while EX is stalled
        // so retiring M/WB data is never lost across stall cycles!
        exValRQ < effR,
        exValLQ < effL,
        if (config.enableShadowRegs) exShadowLQ < effShadowL,
        exAddAQ < addA,
        exAddBQ < addBInv,
      ], orElse: [
        exPcPlus1Q < (use7Stage ? rfPcPlus1Q! : idPcPlus1),
        if (useBtb) exPredTargetQ! < (use7Stage ? rfPredTargetQ! : idPredTargetQ!),
        exImm4Q < (use7Stage ? rfImm4Q! : idImm4),
        exImm8Q < (use7Stage ? rfImm8Q! : idImm8),
        exValRQ < rfRegR,
        exValLQ < rfRegL,
        if (config.enableShadowRegs) exShadowLQ < rfShadowL,
        exAddAQ < rfAddA,
        exAddBQ < rfAddB,
      ]),
    ]);

    if (useFastAsicBtb) {
      for (final t in btbTagRegs) {
        t.put(0);
      }
      Sequential(coreClk, [
        for (var k = 0; k < btbEntries; k++)
          If(
            btbUpdEn &
                btbUpdIdx.eq(Const(k, width: btbAw)) &
                btbUpdIsBranch &
                btbUpdTaken &
                ((~btbUpdPredTaken) | btbUpdTargetMismatch),
            then: [btbTagRegs[k] < btbUpdTag],
          ),
      ]);
    }

    if (use8Stage) {
      ex2G1Q!.put(0);
      ex2P1Q!.put(0);
      ex2PSumQ!.put(0);
      ex2PSumInvQ!.put(0);
      ex2ConstOrImmQ!.put(0);
      if (config.enableShadowRegs) ex2ShadowLQ!.put(0);
      ex2IsShiftQ!.put(0);
      ex2IsRotQ!.put(0);
      ex2IsBitwiseQ!.put(0);
      ex2IsPush8Q!.put(0);
      ex2IsLdRegQ!.put(0);
      ex2IsConstQ!.put(0);
      ex2BitwiseOpQ!.put(0);
      ex2EffRQ!.put(0);
      ex2EffLQ!.put(0);
      if (hasEpc) ex2PcPlus1Q!.put(0);
      if (useBtb) {
        ex2FallthroughTargetQ!.put(config.trapTableBase & 0xFFFF);
        ex2PredTargetQ!.put(0);
        ex2BtbUpdIdxQ!.put(0);
        ex2BtbUpdTagQ!.put(0);
      }
      Sequential(coreClk, [
        If(~ex2Hold, then: [
          ex2G1Q < ksHalf1!.g1,
          ex2P1Q < ksHalf1.p1,
          ex2PSumQ < ksHalf1.pSum,
          ex2PSumInvQ < ksHalf1.pSumInv,
          ex2ConstOrImmQ < exConstOrImm,
          if (config.enableShadowRegs) ex2ShadowLQ! < effShadowL,
          ex2IsShiftQ < ((~exIllegalSlot1Q) & isExShift),
          ex2IsRotQ < ((~exIllegalSlot1Q) & isExRotIncDec),
          ex2IsBitwiseQ < ((~exIllegalSlot1Q) & (isExOr | isExXor | isExAnd)),
          ex2IsPush8Q < ((~exIllegalSlot1Q) & exIsPush8Q),
          ex2IsLdRegQ < ((~exIllegalSlot1Q) & isExLdReg),
          ex2IsConstQ <
              (exIllegalSlot1Q |
                  (~(isExShift |
                      isExRotIncDec |
                      isExOr |
                      isExXor |
                      isExAnd |
                      exIsPush8Q |
                      isExLdReg))),
          ex2BitwiseOpQ < exOpQ.slice(1, 0),
          ex2EffRQ < effR,
          ex2EffLQ < effL,
          if (hasEpc) ex2PcPlus1Q! < exPcPlus1Q,
          if (useBtb) ...[
            ex2FallthroughTargetQ! < exFallthroughTarget,
            ex2PredTargetQ! < exPredTargetQ!,
            ex2BtbUpdIdxQ! < exPcQ.slice(btbAw - 1, 0),
            ex2BtbUpdTagQ! < exPcQ.slice(btbTagHi, btbAw),
          ],
        ]),
      ]);
    }

    if (use5Stage) {
      mDataQ!.put(0);
      mDataInvQ!.put(0);
      if (config.enableShadowRegs) mShadowDataQ!.put(0);
      mEffRQ!.put(0);
      mEffLQ!.put(0);
      mBrTargetQ!.put(config.trapTableBase & 0xFFFF);
      if (hasEpc) mPcPlus1Q!.put(0);
      if (useBtb) {
        mBtbUpdIdxQ!.put(0);
        mBtbUpdTagQ!.put(0);
        mBtbUpdTargetQ!.put(0);
      }
      wbDataQ.put(0);
      if (config.enableShadowRegs) wbShadowDataQ.put(0);
      Sequential(coreClk, [
        wbDataQ < mDataQ,
        if (config.enableShadowRegs) wbShadowDataQ < mShadowDataQ!,
        mDataQ < nextWbData,
        mDataInvQ < nextWbDataInv,
        if (config.enableShadowRegs) mShadowDataQ! < (use8Stage ? ex2EffLQ! : effL),
        mEffRQ < (use8Stage ? ex2EffRQ! : effR),
        mEffLQ < (use8Stage ? ex2EffLQ! : effL),
        mBrTargetQ < exRedirectTarget,
        if (hasEpc) mPcPlus1Q! < (use8Stage ? ex2PcPlus1Q! : exPcPlus1Q),
        if (useBtb) ...[
          mBtbUpdIdxQ! < (use8Stage ? ex2BtbUpdIdxQ! : exPcQ.slice(btbAw - 1, 0)),
          mBtbUpdTagQ! < (use8Stage ? ex2BtbUpdTagQ! : exPcQ.slice(btbTagHi, btbAw)),
          mBtbUpdTargetQ! < exRegBranchTarget,
        ],
      ]);
    } else {
      wbDataQ.put(0);
      wbDataInvQ!.put(0);
      if (config.enableShadowRegs) wbShadowDataQ.put(0);
      Sequential(coreClk, [
        wbDataQ < nextWbData,
        wbDataInvQ < nextWbDataInv,
        if (config.enableShadowRegs) wbShadowDataQ < effL,
      ]);
    }
    if (use7Stage && useBtb) {
      Sequential(coreClk, [
        if2BtbSlotQ! < btbRdSlot,
        if2BtbTargetQ! < btbRdTarget,
      ]);
    }

    // Pure datapath IF2/ID/RF registers omit synchronous reset (qualified by
    // paV2Q / idValidQ / idPredTakenQ / rfValidQ / rfPredTakenQ).
    idWordQ.put(0);
    if (useBtb) {
      idPredSlotQ!.put(0);
      idPredTargetQ!.put(0);
    }
    if (useBtb && config.memReadLatency == 2) {
      paPred2Q!.put(0);
    }
    if (use7Stage) {
      rfPcQ!.put(config.trapTableBase & 0xFFFF);
      rfPcPlus1Q!.put((config.trapTableBase + 1) & 0xFFFF);
      if (useBtb) rfPredTargetQ!.put(0);
      rfImm4Q!.put(0);
      rfImm8Q!.put(0);
    }
    Sequential(coreClk, [
      if (useBtb && config.memReadLatency == 2)
        paPred2Q! < (use7Stage ? if2BtbBundleQ! : paPred1Q!),
      If(idNeedsRefill, then: [
        idWordQ < mux(iqNotEmpty, iqRamRdata, ifPushData),
        if (useBtb)
          idPredSlotQ! < mux(iqNotEmpty, iqPredRdata![16], ifPushPred![16]),
        if (useBtb)
          idPredTargetQ! <
              mux(iqNotEmpty, iqPredRdata!.slice(15, 0), ifPushPred!.slice(15, 0)),
      ]),
      if (use7Stage)
        If(~idHold, then: [
          rfPcQ! < idPcQ,
          rfPcPlus1Q! < idPcPlus1,
          if (useBtb) rfPredTargetQ! < idPredTargetQ!,
          rfImm4Q! < idImm4,
          rfImm8Q! < idImm8,
        ]),
    ]);

    // =========================================================================
    // Sequential Pipeline & Memory State Updates
    // =========================================================================
    Sequential(coreClk, reset: resetActive, resetValues: {
      // Register file & EPC
      for (final reg in r) reg: Const(0, width: 16),
      for (final sreg in shadowR) sreg: Const(0, width: 16),
      if (hasEpc) epcQ: Const(0, width: 16),
      // IF stage
      portAAddr: trapTableBaseConst,
      portAEn: Const(0, width: 1),
      paV1Q: Const(0, width: 1),
      if (config.memReadLatency == 2) paV2Q: Const(0, width: 1),
      if (use7Stage && useBtb) if2BtbHitQ!: Const(0, width: 1),
      if (useBtb && !use7Stage) paPred1Q!: Const(0, width: 18),
      if (useBtb && useExtCache) extIfPredQ!: Const(0, width: 18),
      if (useBtb) idPredTakenQ!: Const(0, width: 1),
      if (useBtb) suppressNextBtbQ!: Const(0, width: 1),
      if (useBtb)
        for (final v in btbValid) v: Const(0, width: 1),
      if (useBtb)
        for (final c in btbCnt) c: Const(0, width: 2),
      if (useFastAsicIq) iqWrOhQ!: Const(1, width: iqDepth),
      if (!useFastAsicIq) iqWrPtrQ!: Const(0, width: iqAw),
      if (!useFastAsicIq) iqRdPtrQ!: Const(0, width: iqAw),
      iqThermQ: Const(0, width: iqDepth),
      idValidQ: Const(0, width: 1),
      idWordIsPush8Q: Const(0, width: 1),
      idConsumesWordQ: Const(0, width: 1),
      idPcQ: trapTableBaseConst,
      idSlotQ: Const(MicroRISC4Constants.slotByte0, width: 1),
      if (useExtCache) extIfStQ: Const(_extIfIdle, width: 2),
      if (useExtCache) extIfAddrQ: Const(0, width: 16),
      if (useExtCache) extIfDropQ: Const(0, width: 1),
      // Optional ID -> RF/FWD pipeline registers (Track I.2, 7-stage mode)
      if (use7Stage) rfValidQ!: Const(0, width: 1),
      if (use7Stage) rfSlotQ!: Const(0, width: 1),
      if (use7Stage && useBtb) rfPredTakenQ!: Const(0, width: 1),
      if (use7Stage) rfOpQ!: Const(0, width: 4),
      if (use7Stage) rfRrQ!: Const(0, width: 2),
      if (use7Stage) rfRlQ!: Const(0, width: 2),
      if (use7Stage) rfRrOhQ!: Const(0, width: 4),
      if (use7Stage) rfRlOhQ!: Const(0, width: 4),
      if (use7Stage) rfAddAIdxQ!: Const(0, width: 2),
      if (use7Stage) rfAddAOhQ!: Const(0, width: 4),
      if (use7Stage) rfUseRegLAsAddAQ!: Const(0, width: 1),
      if (use7Stage) rfUseOneAsAddBQ!: Const(0, width: 1),
      if (use7Stage) rfArithSubQ!: Const(0, width: 1),
      if (use7Stage) rfIsArithQ!: Const(0, width: 1),
      if (use7Stage) rfIsLoadQ!: Const(0, width: 1),
      if (use7Stage) rfIsStoreQ!: Const(0, width: 1),
      if (use7Stage) rfIsPushQ!: Const(0, width: 1),
      if (use7Stage && config.enableShadowRegs) rfIsXchgQ!: Const(0, width: 1),
      if (use7Stage && hasEpc) rfIsEretQ!: Const(0, width: 1),
      if (use7Stage) rfIsJmpQ!: Const(0, width: 1),
      if (use7Stage) rfIsLinkQ!: Const(0, width: 1),
      if (use7Stage) rfIsPush8Q!: Const(0, width: 1),
      if (use7Stage) rfIsTrapQ!: Const(0, width: 1),
      if (use7Stage) rfIsJmpZQ!: Const(0, width: 1),
      if (use7Stage) rfIsJmpMQ!: Const(0, width: 1),
      if (use7Stage) rfIllegalSlot1Q!: Const(0, width: 1),
      if (use7Stage) rfRegMaskQ!: Const(0, width: 4),
      if (use7Stage) rfWbEnQ!: Const(0, width: 1),
      if (use7Stage) rfWbIdxQ!: Const(0, width: 2),
      if (use7Stage) rfNeedsMemIdleQ!: Const(0, width: 1),
      // ID/EX pipeline registers (pure datapath regs live in non-reset Sequential above)
      exValidQ: Const(0, width: 1),
      exPcQ: trapTableBaseConst,
      exSlotQ: Const(0, width: 1),
      if (useBtb) exPredTakenQ!: Const(0, width: 1),
      exOpQ: Const(0, width: 4),
      exRrQ: Const(0, width: 2),
      exRlQ: Const(0, width: 2),
      exFwdRQ: Const(0, width: 1),
      exFwdLQ: Const(0, width: 1),
      if (config.enableShadowRegs) exFwdShadowLQ: Const(0, width: 1),
      exFwdAddAQ: Const(0, width: 1),
      exFwdAddBPosQ: Const(0, width: 1),
      exFwdAddBNegQ: Const(0, width: 1),
      exFwdAddBNoneQ: Const(1, width: 1),
      exUseRegLAsAddAQ: Const(0, width: 1),
      exUseOneAsAddBQ: Const(0, width: 1),
      exArithSubQ: Const(0, width: 1),
      exIsArithQ: Const(0, width: 1),
      exIsLoadQ: Const(0, width: 1),
      exIsStoreQ: Const(0, width: 1),
      exIsPushQ: Const(0, width: 1),
      if (config.enableShadowRegs) exIsXchgQ: Const(0, width: 1),
      if (hasEpc) exIsEretQ: Const(0, width: 1),
      exIsJmpQ: Const(0, width: 1),
      exIsLinkQ: Const(0, width: 1),
      exIsPush8Q: Const(0, width: 1),
      exIsTrapQ: Const(0, width: 1),
      exIsJmpZQ: Const(0, width: 1),
      exIsJmpMQ: Const(0, width: 1),
      exIllegalSlot1Q: Const(0, width: 1),
      exRegMaskQ: Const(0, width: 4),
      exWbEnQ: Const(0, width: 1),
      exWbIdxQ: Const(0, width: 2),
      exNeedsMemIdleQ: Const(0, width: 1),
      if (use8Stage) exLoadHazQ!: Const(0, width: 1),
      // Optional Stage 5 -> Stage 6 (EX1 -> EX2) control registers (8-stage mode)
      if (use8Stage) ex2ValidQ!: Const(0, width: 1),
      if (use8Stage) ex2IsArithQ!: Const(0, width: 1),
      if (use8Stage) ex2CinQ!: Const(0, width: 1),
      if (use8Stage) ex2WbEnQ!: Const(0, width: 1),
      if (use8Stage) ex2WbIdxQ!: Const(0, width: 2),
      if (use8Stage) ex2DestMaskQ!: Const(0, width: 4),
      if (use8Stage && config.enableShadowRegs) ex2IsXchgQ!: Const(0, width: 1),
      if (use8Stage) ex2IsLoadQ!: Const(0, width: 1),
      if (use8Stage) ex2IsStoreQ!: Const(0, width: 1),
      if (use8Stage && ramPortBStall != null) ex2IsMemOpQ!: Const(0, width: 1),
      if (use8Stage) ex2IsPushQ!: Const(0, width: 1),
      if (use8Stage) ex2RrQ!: Const(0, width: 2),
      if (use8Stage && useExtCache) ex2IsExtStoreQ!: Const(0, width: 1),
      if (use8Stage) ex2IsJmpQ!: Const(0, width: 1),
      if (use8Stage) ex2IsLinkQ!: Const(0, width: 1),
      if (use8Stage) ex2IsJmpZQ!: Const(0, width: 1),
      if (use8Stage) ex2IsJmpMQ!: Const(0, width: 1),
      if (use8Stage && hasEpc) ex2IsEretQ!: Const(0, width: 1),
      if (use8Stage) ex2IllegalSlot1Q!: Const(0, width: 1),
      if (use8Stage) ex2IsTrapQ!: Const(0, width: 1),
      if (use8Stage && useBtb) ex2FallthroughSlotQ!: Const(0, width: 1),
      if (use8Stage && useBtb) ex2BtbUpdPredTakenQ!: Const(0, width: 1),
      if (use8Stage && useBtb) ex2BtbUpdSlotQ!: Const(0, width: 1),
      // Optional Stage 4 (BR/MEM) pipeline registers (mDataQ/mDataInvQ/mShadowDataQ
      // omit sync-reset just like wbDataQ to keep 1 single mux after the 16-bit adder!)
      if (use5Stage) mValidQ!: Const(0, width: 1),
      if (use5Stage) mWbEnQ!: Const(0, width: 1),
      if (use5Stage) mWbIdxQ!: Const(0, width: 2),
      if (use5Stage && config.enableShadowRegs) mXchgQ!: Const(0, width: 1),
      if (use5Stage) mIsLoadQ!: Const(0, width: 1),
      if (use5Stage) mIsStoreQ!: Const(0, width: 1),
      if (use5Stage && ramPortBStall != null) mIsMemOpQ!: Const(0, width: 1),
      if (use5Stage) mIsPushQ!: Const(0, width: 1),
      if (use5Stage) mLoadDestQ!: Const(0, width: 2),
      if (use5Stage) mLoadDestMaskQ!: Const(0, width: 4),
      if (use5Stage && useExtCache) mIsExtStoreQ!: Const(0, width: 1),
      if (use5Stage) mBrMispredictQ!: Const(0, width: 1),
      if (use5Stage && useBtb) mBrSlotQ!: Const(0, width: 1),
      if (use5Stage && hasEpc) mIsTrapOrIllegalQ!: Const(0, width: 1),
      if (use5Stage && useBtb) mBtbUpdEnQ!: Const(0, width: 1),
      if (use5Stage && useBtb) mBtbUpdIsBranchQ!: Const(0, width: 1),
      if (use5Stage && useBtb) mBtbUpdTakenQ!: Const(0, width: 1),
      if (use5Stage && useBtb) mBtbUpdPredTakenQ!: Const(0, width: 1),
      if (use5Stage && useBtb) mBtbUpdTargetMismatchQ!: Const(0, width: 1),
      if (use5Stage && useBtb) mBtbUpdSlotQ!: Const(0, width: 1),
      // WB stage registers (wbDataQ / wbShadowDataQ are gated by wbValidQ/wbWbEnQ/exFwd*Q
      // which all reset to 0, avoiding a sync-reset LUT after the 16-bit adder!)
      wbValidQ: Const(0, width: 1),
      wbWbEnQ: Const(0, width: 1),
      wbWbIdxQ: Const(0, width: 2),
      if (config.enableShadowRegs) wbXchgQ: Const(0, width: 1),
      // Parallel MEM unit & Port B
      memStQ: Const(_memIdle, width: 2),
      memBusyQ: Const(0, width: 1),
      memIsWbQ: Const(0, width: 1),
      memDestQ: Const(0, width: 2),
      memDestMaskQ: Const(0, width: 4),
      if (useExtCache) memIsExtWrQ: Const(0, width: 1),
      if (ramPortBStall != null) memIsLocalWrQ!: Const(0, width: 1),
      if (use5Stage) portBIsMmioQ!: Const(0, width: 1),
      portBAddr: Const(0, width: 16),
      portBWdata: Const(0, width: 16),
      portBWe: Const(0, width: 1),
      portBEn: Const(0, width: 1),
      mmioRdataReg: Const(0, width: 16),
      isMmioRdReg: Const(0, width: 1),
      txData: Const(0, width: 8),
      txStrobe: Const(0, width: 1),
    }, [
      // Default single-cycle strobe
      txStrobe < 0,

      // =======================================================================
      // Final Stage (WB): Commit Architectural & Shadow Register File (1 LUT4!)
      // =======================================================================
      If(wbValidQ & wbWbEnQ, then: [
        ..._writeReg(r, wbWbIdxQ, wbDataQ),
      ]),
      if (config.enableShadowRegs)
        If(wbValidQ & wbXchgQ, then: [
          ..._writeReg(shadowR, wbWbIdxQ, wbShadowDataQ),
        ]),

      // Dedicated hardware EPC (0x001E) updates
      if (hasEpc)
        If(crossTrapTake, then: [
          epcQ < exPcQ,
        ], orElse: [
          If(
            use5Stage
                ? mIsTrapOrIllegalQ!
                : (exFire & (exIllegalSlot1Q | exIsTrapQ)),
            then: [
              epcQ < (use5Stage ? mPcPlus1Q! : exPcPlus1Q),
            ],
            orElse: [
              If(portBEn & portBWe & isMmioEpc, then: [
                epcQ < portBWdata,
              ]),
            ],
          ),
        ]),

      // =======================================================================
      // Stage 3 -> Stage 4 (-> Stage 5 in 5-stage mode) Pipeline Latches
      // =======================================================================
      if (use5Stage) ...[
        // Stage 4 (M) -> Stage 5 (WB) control advance (data regs in non-reset Sequential)
        wbValidQ < mValidQ!,
        wbWbEnQ < mWbEnQ!,
        wbWbIdxQ < mWbIdxQ!,
        if (config.enableShadowRegs) wbXchgQ < mXchgQ!,

        // Optional Stage 5 (EX1) -> Stage 6 (EX2) control latch (8-stage mode)
        if (use8Stage)
          If(flush, then: [
            ex2ValidQ! < 0,
            ex2DestMaskQ! < 0,
            ex2IsLoadQ! < 0,
            ex2IsStoreQ! < 0,
            if (ramPortBStall != null) ex2IsMemOpQ! < 0,
          ], orElse: [
            If(~ex2Hold, then: [
              ex2ValidQ < exFire,
              ex2IsArithQ! < exIsArithQ,
              ex2CinQ! < exArithSubQ,
              ex2WbEnQ! < exWbEnQ,
              ex2WbIdxQ! < exWbIdxQ,
              ex2DestMaskQ <
                  mux(
                    exFire & (exWbEnQ | exIsLoadQ),
                    [
                      mux(exIsLoadQ, exRrQ, exWbIdxQ).eq(Const(3, width: 2)),
                      mux(exIsLoadQ, exRrQ, exWbIdxQ).eq(Const(2, width: 2)),
                      mux(exIsLoadQ, exRrQ, exWbIdxQ).eq(Const(1, width: 2)),
                      mux(exIsLoadQ, exRrQ, exWbIdxQ).eq(Const(0, width: 2)),
                    ].swizzle(),
                    Const(0, width: 4),
                  ),
              if (config.enableShadowRegs) ex2IsXchgQ! < exIsXchgQ,
              ex2IsLoadQ < (exFire & exIsLoadQ),
              ex2IsStoreQ < (exFire & exIsStoreQ),
              if (ramPortBStall != null)
                ex2IsMemOpQ! < (exFire & (exIsLoadQ | exIsStoreQ)),
              ex2IsPushQ! < exIsPushQ,
              ex2RrQ! < exRrQ,
              if (useExtCache) ex2IsExtStoreQ! < (exFire & exIsStoreQ & exIsExtStore),
              ex2IsJmpQ! < exIsJmpQ,
              ex2IsLinkQ! < exIsLinkQ,
              ex2IsJmpZQ! < exIsJmpZQ,
              ex2IsJmpMQ! < exIsJmpMQ,
              if (hasEpc) ex2IsEretQ! < exIsEretQ,
              ex2IllegalSlot1Q! < exIllegalSlot1Q,
              ex2IsTrapQ! < exIsTrapQ,
              if (useBtb) ...[
                ex2FallthroughSlotQ! < exFallthroughSlot,
                ex2BtbUpdPredTakenQ! < exPredTakenQ!,
                ex2BtbUpdSlotQ! < exSlotQ,
              ],
            ]),
          ]),

        // Stage EX (or EX2 in 8-stage) / memIsWb / crossTrap -> Stage M control latch
        mValidQ < (memIsWb | crossTrapClobbersR0 | ex2Fire),
        mWbEnQ < nextWbEn,
        mWbIdxQ < nextWbIdx,
        if (config.enableShadowRegs) mXchgQ! < nextWbXchg,

        // Port B & Branch control registered cleanly for Stage M (BR/MEM)
        mIsLoadQ! < (ex2Fire & (use8Stage ? ex2IsLoadQ! : exIsLoadQ)),
        mIsStoreQ! < (ex2Fire & (use8Stage ? ex2IsStoreQ! : exIsStoreQ)),
        if (ramPortBStall != null)
          mIsMemOpQ! <
              (ex2Fire &
                  (use8Stage ? ex2IsMemOpQ! : (exIsLoadQ | exIsStoreQ))),
        mIsPushQ! < (use8Stage ? ex2IsPushQ! : exIsPushQ),
        mLoadDestQ! < (use8Stage ? ex2RrQ! : exRrQ),
        mLoadDestMaskQ! <
            mux(
              ex2Fire & (use8Stage ? ex2IsLoadQ! : exIsLoadQ),
              [
                (use8Stage ? ex2RrQ! : exRrQ).eq(Const(3, width: 2)),
                (use8Stage ? ex2RrQ! : exRrQ).eq(Const(2, width: 2)),
                (use8Stage ? ex2RrQ! : exRrQ).eq(Const(1, width: 2)),
                (use8Stage ? ex2RrQ! : exRrQ).eq(Const(0, width: 2)),
              ].swizzle(),
              Const(0, width: 4),
            ),
        if (useExtCache)
          mIsExtStoreQ! <
              (ex2Fire &
                  (use8Stage
                      ? ex2IsExtStoreQ!
                      : (exIsStoreQ & exIsExtStore))),
        mBrMispredictQ! < (ex2Fire & exMispredict),
        if (useBtb) mBrSlotQ! < exRedirectSlot,
        if (hasEpc)
          mIsTrapOrIllegalQ! < (ex2Fire & (brIllegalSlot1 | brIsTrap)),
        if (useBtb) ...[
          mBtbUpdEnQ! < (ex2Fire & (exIsBtbBranch | brPredTaken)),
          mBtbUpdIsBranchQ! < exIsBtbBranch,
          mBtbUpdTakenQ! < exActualTaken,
          mBtbUpdPredTakenQ! < brPredTaken,
          mBtbUpdTargetMismatchQ! < exTargetMismatch,
          mBtbUpdSlotQ! < (use8Stage ? ex2BtbUpdSlotQ! : exSlotQ),
        ],
      ] else ...[
        // 4-stage: Stage 3 (EX / MEM) -> Stage 4 (WB) control latch
        wbValidQ < (memIsWb | crossTrapClobbersR0 | exFire),
        wbWbEnQ < nextWbEn,
        wbWbIdxQ < nextWbIdx,
        if (config.enableShadowRegs) wbXchgQ < nextWbXchg,
      ],

      // Compact BTB Valid + 2-Bit Saturating Counter Updates (Track G.2)
      if (useBtb)
        for (var k = 0; k < btbEntries; k++)
          If(btbUpdEn & btbUpdIdx.eq(Const(k, width: btbAw)), then: [
            If(btbUpdIsBranch, then: [
              If(btbUpdTaken, then: [
                btbValid[k] < 1,
                btbCnt[k] <
                    mux<Logic>(
                      btbUpdPredTaken,
                      Const(3, width: 2), // saturate to strong taken (2'b11)
                      Const(2, width: 2), // allocate / promote to weak taken (2'b10)
                    ),
              ], orElse: [
                If(btbUpdPredTaken, then: [
                  btbCnt[k] <
                      mux<Logic>(
                        btbCnt[k].eq(Const(3, width: 2)),
                        Const(2, width: 2), // 11 -> 10 (keeps loop re-entry predicted!)
                        Const(1, width: 2), // 10 -> 01 (demote to weak not-taken)
                      ),
                ]),
              ]),
            ], orElse: [
              // Stale non-branch BTB hit (e.g. self-modifying code) -> invalidate
              If(btbUpdPredTaken, then: [
                btbValid[k] < 0,
                btbCnt[k] < Const(0, width: 2),
              ]),
            ]),
          ]),

      // =======================================================================
      // Parallel Non-Blocking Port B Memory / MMIO / DCache State Machine
      //   - 4-stage: launches from EX (arithRes for PUSH)
      //   - 5-stage: launches strictly from Stage 4 pure FFs (ZERO EX adder!)
      // =======================================================================
      Case(memStQ, [
        CaseItem(Const(_memIdle, width: 2), [
          if (use5Stage)
            If(mIsLoadQ!, then: [
              portBAddr < mEffLQ!,
              portBIsMmioQ! < computeIsMmio(mEffLQ),
              portBWe < 0,
              portBEn < 1,
              memDestQ < mLoadDestQ!,
              memDestMaskQ < mLoadDestMaskQ!,
              if (useExtCache) memIsExtWrQ < 0,
              if (ramPortBStall != null) memIsLocalWrQ! < 0,
              memStQ < Const(_memWait1, width: 2),
              memBusyQ < 1,
              memIsWbQ < 0,
            ], orElse: [
              If(mIsStoreQ!, then: [
                portBAddr < mux(mIsPushQ!, mDataQ!, mEffRQ!),
                portBIsMmioQ < computeIsMmio(mux(mIsPushQ, mDataQ, mEffRQ)),
                portBWdata < mEffLQ,
                portBWe < 1,
                portBEn < 1,
                if (config.enableUart)
                  If(
                    mux(
                      mIsPushQ,
                      mEffRQ.eq(Const(0x0010, width: 16)),
                      mEffRQ.eq(
                          Const(MicroRISC4Constants.addrUartTx, width: 16)),
                    ),
                    then: [
                      txData < mEffLQ.slice(7, 0),
                      txStrobe < 1,
                    ],
                  ),
                if (useExtCache)
                  If(mIsExtStoreQ!, then: [
                    memIsExtWrQ < 1,
                    if (ramPortBStall != null) memIsLocalWrQ! < 0,
                    memDestMaskQ < Const(0, width: 4),
                    memStQ < Const(_memWait1, width: 2),
                    memBusyQ < 1,
                    memIsWbQ < 0,
                  ], orElse: [
                    if (ramPortBStall != null) ...[
                      memIsExtWrQ < 0,
                      memIsLocalWrQ! < 1,
                      memDestMaskQ < Const(0, width: 4),
                      memStQ < Const(_memWait1, width: 2),
                      memBusyQ < 1,
                      memIsWbQ < 0,
                    ],
                  ])
                else if (ramPortBStall != null) ...[
                  memIsLocalWrQ! < 1,
                  memDestMaskQ < Const(0, width: 4),
                  memStQ < Const(_memWait1, width: 2),
                  memBusyQ < 1,
                  memIsWbQ < 0,
                ],
              ], orElse: [
                portBEn < 0,
                portBWe < 0,
              ]),
            ])
          else
            If(exFireIdle & exIsLoadQ, then: [
              portBAddr < effL,
              portBWe < 0,
              portBEn < 1,
              memDestQ < exRrQ,
              memDestMaskQ < [
                exRrQ.eq(Const(3, width: 2)),
                exRrQ.eq(Const(2, width: 2)),
                exRrQ.eq(Const(1, width: 2)),
                exRrQ.eq(Const(0, width: 2)),
              ].swizzle(),
              if (useExtCache) memIsExtWrQ < 0,
              if (ramPortBStall != null) memIsLocalWrQ! < 0,
              memStQ < Const(_memWait1, width: 2),
              memBusyQ < 1,
              memIsWbQ < 0,
            ], orElse: [
              If(exFireIdle & exIsStoreQ, then: [
                portBAddr < mux(exIsPushQ, arithRes, effR),
                portBWdata < effL,
                portBWe < 1,
                portBEn < 1,
                if (config.enableUart)
                  If(
                    mux(
                      exIsPushQ,
                      effR.eq(Const(0x0010, width: 16)),
                      effR.eq(Const(MicroRISC4Constants.addrUartTx, width: 16)),
                    ),
                    then: [
                      txData < effL.slice(7, 0),
                      txStrobe < 1,
                    ],
                  ),
                if (useExtCache)
                  If(exIsExtStore, then: [
                    memIsExtWrQ < 1,
                    if (ramPortBStall != null) memIsLocalWrQ! < 0,
                    memDestMaskQ < Const(0, width: 4),
                    memStQ < Const(_memWait1, width: 2),
                    memBusyQ < 1,
                    memIsWbQ < 0,
                  ], orElse: [
                    if (ramPortBStall != null) ...[
                      memIsExtWrQ < 0,
                      memIsLocalWrQ! < 1,
                      memDestMaskQ < Const(0, width: 4),
                      memStQ < Const(_memWait1, width: 2),
                      memBusyQ < 1,
                      memIsWbQ < 0,
                    ],
                  ])
                else if (ramPortBStall != null) ...[
                  memIsLocalWrQ! < 1,
                  memDestMaskQ < Const(0, width: 4),
                  memStQ < Const(_memWait1, width: 2),
                  memBusyQ < 1,
                  memIsWbQ < 0,
                ],
              ], orElse: [
                portBEn < 0,
                portBWe < 0,
              ]),
            ]),
        ]),

        // _memWait1: Cycle 1 of Port B BRAM read (or DCache/Multi-Cycle SRAM handshake)
        CaseItem(Const(_memWait1, width: 2), [
          if (useExtCache)
            If(isExtPortB, then: [
              If(dcReqReadyIn, then: [
                portBEn < 0,
                portBWe < 0,
                memStQ < Const(_memWait2, width: 2),
              ]),
            ], orElse: [
              if (ramPortBStall != null)
                If(~ramPortBStall, then: [
                  portBEn < 0,
                  portBWe < 0,
                  If(memIsExtWrQ | memIsLocalWrQ!, then: [
                    memIsExtWrQ < 0,
                    memIsLocalWrQ < 0,
                    memDestMaskQ < Const(0, width: 4),
                    memStQ < Const(_memIdle, width: 2),
                    memBusyQ < 0,
                    memIsWbQ < 0,
                  ], orElse: [
                    if (config.memReadLatency == 1) ...[
                      mmioRdataReg < mmioOnlyData,
                      isMmioRdReg < isMmio,
                      memStQ < Const(_memWb, width: 2),
                      memIsWbQ < 1,
                    ] else
                      memStQ < Const(_memWait2, width: 2),
                  ]),
                ])
              else ...[
                portBEn < 0,
                portBWe < 0,
                If(memIsExtWrQ, then: [
                  // Boundary case: pre-decrement crossed memWords -> memWords-1 (local BRAM)
                  memIsExtWrQ < 0,
                  memDestMaskQ < Const(0, width: 4),
                  memStQ < Const(_memIdle, width: 2),
                  memBusyQ < 0,
                  memIsWbQ < 0,
                ], orElse: [
                  if (config.memReadLatency == 1) ...[
                    mmioRdataReg < mmioOnlyData,
                    isMmioRdReg < isMmio,
                    memStQ < Const(_memWb, width: 2),
                    memIsWbQ < 1,
                  ] else
                    memStQ < Const(_memWait2, width: 2),
                ]),
              ],
            ])
          else if (ramPortBStall != null)
            If(~ramPortBStall, then: [
              portBEn < 0,
              portBWe < 0,
              If(memIsLocalWrQ!, then: [
                memIsLocalWrQ < 0,
                memDestMaskQ < Const(0, width: 4),
                memStQ < Const(_memIdle, width: 2),
                memBusyQ < 0,
                memIsWbQ < 0,
              ], orElse: [
                if (config.memReadLatency == 1) ...[
                  mmioRdataReg < mmioOnlyData,
                  isMmioRdReg < isMmio,
                  memStQ < Const(_memWb, width: 2),
                  memIsWbQ < 1,
                ] else
                  memStQ < Const(_memWait2, width: 2),
              ]),
            ])
          else ...[
            portBEn < 0,
            portBWe < 0,
            if (config.memReadLatency == 1) ...[
              mmioRdataReg < mmioOnlyData,
              isMmioRdReg < isMmio,
              memStQ < Const(_memWb, width: 2),
              memIsWbQ < 1,
            ] else
              memStQ < Const(_memWait2, width: 2),
          ],
        ]),

        // _memWait2: Cycle 2 of Port B BRAM read (or wait for DCache resp)
        CaseItem(Const(_memWait2, width: 2), [
          portBEn < 0,
          portBWe < 0,
          if (useExtCache)
            If(isExtPortB, then: [
              If(dcRespValidIn, then: [
                If(memIsExtWrQ, then: [
                  memIsExtWrQ < 0,
                  memDestMaskQ < Const(0, width: 4),
                  memStQ < Const(_memIdle, width: 2),
                  memBusyQ < 0,
                  memIsWbQ < 0,
                ], orElse: [
                  mmioRdataReg < dcRespDataIn,
                  isMmioRdReg < 1,
                  memStQ < Const(_memWb, width: 2),
                  memIsWbQ < 1,
                ]),
              ]),
            ], orElse: [
              mmioRdataReg < mmioOnlyData,
              isMmioRdReg < isMmio,
              memStQ < Const(_memWb, width: 2),
              memIsWbQ < 1,
            ])
          else ...[
            mmioRdataReg < mmioOnlyData,
            isMmioRdReg < isMmio,
            memStQ < Const(_memWb, width: 2),
            memIsWbQ < 1,
          ],
        ]),

        // _memWb: Load word captured into WB/M stage; return to IDLE
        CaseItem(Const(_memWb, width: 2), [
          portBEn < 0,
          portBWe < 0,
          memDestMaskQ < Const(0, width: 4),
          memStQ < Const(_memIdle, width: 2),
          memBusyQ < 0,
          memIsWbQ < 0,
        ]),
      ]),

      // =======================================================================
      // Optional Stage 3 -> Stage 4 (ID -> RF/FWD Pipeline Latch, Track I.2)
      // Only 1-bit rfValidQ sees flush; decoded fields advance whenever ~idHold.
      // =======================================================================
      if (use7Stage) ...[
        If(flush, then: [
          rfValidQ! < 0,
        ], orElse: [
          If(~idHold, then: [
            rfValidQ < idValidQ,
          ]),
        ]),
        If(~idHold, then: [
          rfSlotQ! < idSlotQ,
          if (useBtb) rfPredTakenQ! < idInstPredTaken,
          rfOpQ! < idOp,
          rfRrQ! < idRr,
          rfRlQ! < idRl,
          rfRrOhQ! < [
            for (var k = 3; k >= 0; k--) idRr.eq(Const(k, width: 2)),
          ].swizzle(),
          rfRlOhQ! < [
            for (var k = 3; k >= 0; k--) idRl.eq(Const(k, width: 2)),
          ].swizzle(),
          rfAddAIdxQ! < mux(idUseRegLAsAddA, idRl, idRr),
          rfAddAOhQ! < [
            for (var k = 3; k >= 0; k--)
              mux(idUseRegLAsAddA, idRl, idRr).eq(Const(k, width: 2)),
          ].swizzle(),
          rfUseRegLAsAddAQ! < idUseRegLAsAddA,
          rfUseOneAsAddBQ! < idUseOneAsAddB,
          rfArithSubQ! < idArithSub,
          rfIsArithQ! < idIsArith,
          rfIsLoadQ! < idIsLoad,
          rfIsStoreQ! < idIsStore,
          rfIsPushQ! < idIsPush,
          if (config.enableShadowRegs) rfIsXchgQ! < idIsXchg,
          if (hasEpc) rfIsEretQ! < idIsEret,
          rfIsJmpQ! < idIsJmp,
          rfIsLinkQ! < idIsLink,
          rfIsPush8Q! < idIsPush8,
          rfIsTrapQ! < idIsTrap,
          rfIsJmpZQ! < idIsJmpZ,
          rfIsJmpMQ! < idIsJmpM,
          rfIllegalSlot1Q! < idIllegalSlot1,
          rfRegMaskQ! < idRegMask,
          rfWbEnQ! < idWbEn,
          rfWbIdxQ! < idWbIdx,
          rfNeedsMemIdleQ! < idNeedsMemIdle,
        ]),
      ],

      // =======================================================================
      // Stage 2/4 -> Stage 3/5 (ID/RF -> EX Pipeline Latch & Stall Forward Capture)
      // Decoupled: ONLY 1-bit exValidQ sees flush; all data/ctrl FFs depend
      // strictly on local 1-bit exHold (zero flush/crossTrap/idValid on CE!).
      // =======================================================================
      If(flush, then: [
        exValidQ < 0,
        exRegMaskQ < Const(0, width: 4),
        exNeedsMemIdleQ < 0,
        if (use8Stage) exLoadHazQ! < 0,
      ], orElse: [
        if (use8Stage) exLoadHazQ! < mux(exHold, exLoadHazIfHold!, exLoadHazIfGo!),
        If(~exHold, then: [
          exValidQ < (use7Stage ? rfValidQ! : idValidQ),
          exRegMaskQ <
              mux(
                use7Stage ? rfValidQ! : idValidQ,
                use7Stage ? rfRegMaskQ! : idRegMask,
                Const(0, width: 4),
              ),
          exNeedsMemIdleQ <
              ((use7Stage ? rfValidQ! : idValidQ) &
                  (use7Stage ? rfNeedsMemIdleQ! : idNeedsMemIdle)),
        ]),
      ]),

      If(exHold, then: [
        // Pure datapath capture (exValRQ/exValLQ/exAddAQ/exAddBQ) lives in the
        // non-reset Sequential above; update forwarding flags here.
        exFwdRQ < (nextWbEn & nextWbIdx.eq(exRrQ)),
        exFwdLQ < (nextWbEn & nextWbIdx.eq(exRlQ)),
        if (config.enableShadowRegs)
          exFwdShadowLQ < (nextWbXchg & nextWbIdx.eq(exRlQ)),
        exFwdAddAQ < (nextWbEn & nextWbIdx.eq(exAddAIdx)),
        exFwdAddBPosQ <
            ((~exUseOneAsAddBQ) &
                (~exArithSubQ) &
                nextWbEn &
                nextWbIdx.eq(exRlQ)),
        exFwdAddBNegQ <
            ((~exUseOneAsAddBQ) & exArithSubQ & nextWbEn & nextWbIdx.eq(exRlQ)),
        exFwdAddBNoneQ < (~((~exUseOneAsAddBQ) & nextWbEn & nextWbIdx.eq(exRlQ))),
      ], orElse: [
        exPcQ < (use7Stage ? rfPcQ! : idPcQ),
        exSlotQ < (use7Stage ? rfSlotQ! : idSlotQ),
        if (useBtb) exPredTakenQ! < (use7Stage ? rfPredTakenQ! : idInstPredTaken),
        exOpQ < (use7Stage ? rfOpQ! : idOp),
        exRrQ < (use7Stage ? rfRrQ! : idRr),
        exRlQ < (use7Stage ? rfRlQ! : idRl),
        exFwdRQ < rfFwdR,
        exFwdLQ < rfFwdL,
        if (config.enableShadowRegs) exFwdShadowLQ < rfFwdShadowL,
        exFwdAddAQ < rfFwdAddA,
        exFwdAddBPosQ < rfFwdAddBPos,
        exFwdAddBNegQ < rfFwdAddBNeg,
        exFwdAddBNoneQ < rfFwdAddBNone,
        exUseRegLAsAddAQ < (use7Stage ? rfUseRegLAsAddAQ! : idUseRegLAsAddA),
        exUseOneAsAddBQ < (use7Stage ? rfUseOneAsAddBQ! : idUseOneAsAddB),
        exArithSubQ < (use7Stage ? rfArithSubQ! : idArithSub),
        exIsArithQ < (use7Stage ? rfIsArithQ! : idIsArith),
        exIsLoadQ < (use7Stage ? rfIsLoadQ! : idIsLoad),
        exIsStoreQ < (use7Stage ? rfIsStoreQ! : idIsStore),
        exIsPushQ < (use7Stage ? rfIsPushQ! : idIsPush),
        if (config.enableShadowRegs)
          exIsXchgQ < (use7Stage ? rfIsXchgQ! : idIsXchg),
        if (hasEpc) exIsEretQ < (use7Stage ? rfIsEretQ! : idIsEret),
        exIsJmpQ < (use7Stage ? rfIsJmpQ! : idIsJmp),
        exIsLinkQ < (use7Stage ? rfIsLinkQ! : idIsLink),
        exIsPush8Q < (use7Stage ? rfIsPush8Q! : idIsPush8),
        exIsTrapQ < (use7Stage ? rfIsTrapQ! : idIsTrap),
        exIsJmpZQ < (use7Stage ? rfIsJmpZQ! : idIsJmpZ),
        exIsJmpMQ < (use7Stage ? rfIsJmpMQ! : idIsJmpM),
        exIllegalSlot1Q < (use7Stage ? rfIllegalSlot1Q! : idIllegalSlot1),
        exWbEnQ < (use7Stage ? rfWbEnQ! : idWbEn),
        exWbIdxQ < (use7Stage ? rfWbIdxQ! : idWbIdx),
      ]),

      // =======================================================================
      // Stage 1 (IF): Prefetch Queue, Pure-FF FWFT Head & Port A Sequencer
      // =======================================================================
      if (useFastFlatPortA) portAAddr < fastPortANext!,
      If(flush, then: [
        if (useFastAsicIq)
          iqWrOhQ! < Const(1, width: iqDepth)
        else ...[
          iqWrPtrQ! < Const(0, width: iqAw),
          iqRdPtrQ! < Const(0, width: iqAw),
        ],
        iqThermQ < Const(0, width: iqDepth),
        idValidQ < 0,
        idWordIsPush8Q < 0,
        idConsumesWordQ <
            (useBtb
                ? redirectSlot
                : Const(0, width: 1)),
        if (useBtb) idPredTakenQ! < 0,
        if (useBtb) suppressNextBtbQ! < redirectSlot,
        idPcQ < redirectTarget,
        idSlotQ <
            (useBtb
                ? redirectSlot
                : Const(MicroRISC4Constants.slotByte0, width: 1)),
        paV1Q < 0,
        if (config.memReadLatency == 2) paV2Q < 0,
        if (use7Stage && useBtb) if2BtbHitQ! < 0,
        if (!useFastFlatPortA) portAAddr < redirectTarget,
        portAEn < (extIfWillBeIdleOnFlush & (~isExtRedirect)),
        if (useExtCache)
          Case(extIfStQ, [
            CaseItem(Const(_extIfIdle, width: 2), [
              extIfDropQ < 0,
            ]),
            CaseItem(Const(_extIfReq, width: 2), [
              If(icReqReadyIn, then: [
                // I-Cache accepted old request on this edge; must drop its response
                extIfStQ < Const(_extIfWait, width: 2),
                extIfDropQ < 1,
              ], orElse: [
                extIfStQ < Const(_extIfIdle, width: 2),
                extIfDropQ < 0,
              ]),
            ]),
            CaseItem(Const(_extIfWait, width: 2), [
              If(icRespValidIn, then: [
                extIfStQ < Const(_extIfIdle, width: 2),
                extIfDropQ < 0,
              ], orElse: [
                extIfDropQ < 1,
              ]),
            ]),
          ]),
      ], orElse: [
        // Local BRAM/SRAM Port A pipeline valid shift register
        // (When a 1P SRAM bank is temporarily owned by Port B, ramPortAStall=1
        // suppresses paV1Q and holds portAAddr/portAEn=1 to retry next cycle.
        // In 7-stage+BTB mode, if2BtbHitQ squashes the speculative +1 word!)
        paV1Q < paLaunch,
        if (config.memReadLatency == 2) paV2Q < paV1Valid,
        if (useBtb && use7Stage) ...[
          if2BtbHitQ! < (paLaunch & btbHit),
        ] else if (useBtb) ...[
          If(
            paLaunch,
            then: [
              paPred1Q! < btbFetchBundle!,
            ],
          ),
        ],

        // Prefetch Queue pointers & thermometer count (1 MUX2 after late exHold!)
        If(iqPush, then: [
          if (useFastAsicIq)
            iqWrOhQ! <
                [iqWrOhQ.slice(iqDepth - 2, 0), iqWrOhQ[iqDepth - 1]].swizzle()
          else
            iqWrPtrQ! < iqWrPtrQ + Const(1, width: iqAw),
        ]),
        if (!useFastAsicIq)
          iqRdPtrQ! < mux(exHold, iqRdPtrIfExHold!, iqRdPtrIfNoExHold!),
        iqThermQ < mux(exHold, iqThermIfExHold, iqThermIfNoExHold),

        // Pure-FF FWFT Head Register Refill (control validity only; wide payloads above)
        If(idNeedsRefill, then: [
          If(iqNotEmpty, then: [
            idWordIsPush8Q < iqRamIsPush8,
            idValidQ < 1,
            idConsumesWordQ < iqConsumesNext,
            if (useBtb) idPredTakenQ! < iqPredRdata![17],
          ], orElse: [
            If(bypassDirect, then: [
              idWordIsPush8Q < ifPushIsPush8,
              idValidQ < 1,
              idConsumesWordQ < bypassConsumesNext,
              if (useBtb) idPredTakenQ! < ifPushPred![17],
            ], orElse: [
              idValidQ < 0,
              idWordIsPush8Q < 0,
              idConsumesWordQ < nextSlotOnRefill,
              if (useBtb) idPredTakenQ! < 0,
            ]),
          ]),
        ], orElse: [
          If(idAdvance, then: [
            idConsumesWordQ < 1,
          ]),
        ]),

        // ID PC & Slot progression (1 MUX2 after late exHold!)
        idPcQ < mux(exHold, idPcIfHold, idPcIfGo),
        idSlotQ < mux(exHold, idSlotIfHold, idSlotIfGo),

        // External I-Cache fetch FSM progression
        if (useExtCache)
          Case(extIfStQ, [
            CaseItem(Const(_extIfReq, width: 2), [
              If(icReqReadyIn, then: [
                extIfStQ < Const(_extIfWait, width: 2),
              ]),
            ]),
            CaseItem(Const(_extIfWait, width: 2), [
              If(icRespValidIn, then: [
                extIfStQ < Const(_extIfIdle, width: 2),
                extIfDropQ < 0,
              ]),
            ]),
          ]),

        // Port A / Fetch Address Invariant:
        //  - In 7-stage+BTB mode, if2BtbHitQ redirects portAAddr strictly from
        //    pure FF if2BtbTargetQ (zero BTB CAM on portAAddr/SRAM!) and squashes
        //    the 1 speculative sequential word launched on Cycle T+1.
        //  - portAEn == 1: portAAddr is being read now -> next un-fetched is
        //                  nextPortAAddr, unless ramPortAStall == 1 (retry)
        //  - portAEn == 0: portAAddr IS the next un-fetched PC
        if (use7Stage && useBtb)
          If(ramPortAReplay ?? Const(0), then: [
            if (!useFastFlatPortA && ramPortAReplayAddr16 != null)
              portAAddr < ramPortAReplayAddr16,
            portAEn < 1,
            suppressNextBtbQ! < 0,
          ], orElse: [
            If(if2BtbHitEff, then: [
              if (!useFastFlatPortA) portAAddr < if2BtbTargetQ!,
              portAEn < ((~extIfActive) & (~isExtIf2BtbTarget) & iqHasRoom),
              suppressNextBtbQ < 0,
            ], orElse: [
              If(portAEn, then: [
                if (ramPortAStall != null)
                  If(~ramPortAStall, then: [
                    if (!useFastFlatPortA) portAAddr < nextPortAAddr,
                    portAEn < ((~extIfActive) & (~isExtNextPortA) & iqHasRoom),
                    suppressNextBtbQ < 0,
                  ])
                else ...[
                  portAAddr < nextPortAAddr,
                  portAEn < ((~extIfActive) & (~isExtNextPortA) & iqHasRoom),
                  suppressNextBtbQ < 0,
                ],
              ], orElse: [
                If((~extIfActive) & iqHasRoom, then: [
                  if (useExtCache)
                    If(isExtPortA, then: [
                      If(~localInFlight, then: [
                        extIfAddrQ < portAAddr,
                        extIfPredQ! < btbFetchBundle!,
                        suppressNextBtbQ < 0,
                        extIfStQ < Const(_extIfReq, width: 2),
                        extIfDropQ < 0,
                        portAAddr < mux(btbHit, btbRdTarget, portAAddrPlus1),
                        portAEn < 0,
                      ]),
                    ], orElse: [
                      portAEn < 1,
                    ])
                  else
                    portAEn < 1,
                ], orElse: [
                  portAEn < 0,
                ]),
              ]),
            ]),
          ])
        else
          If(ramPortAReplay ?? Const(0), then: [
            if (ramPortAReplayAddr16 != null) portAAddr < ramPortAReplayAddr16,
            portAEn < 1,
            if (useBtb) suppressNextBtbQ! < 0,
          ], orElse: [
            If(portAEn, then: [
              if (ramPortAStall != null)
                If(~ramPortAStall, then: [
                  portAAddr < nextPortAAddr,
                  portAEn < ((~extIfActive) & (~isExtNextPortA) & iqHasRoom),
                  if (useBtb) suppressNextBtbQ! < 0,
                ])
              else ...[
                portAAddr < nextPortAAddr,
                portAEn < ((~extIfActive) & (~isExtNextPortA) & iqHasRoom),
                if (useBtb) suppressNextBtbQ! < 0,
              ],
            ], orElse: [
              If((~extIfActive) & iqHasRoom, then: [
                if (useExtCache)
                  If(isExtPortA, then: [
                    If(~localInFlight, then: [
                      extIfAddrQ < portAAddr,
                      if (useBtb) extIfPredQ! < btbFetchBundle!,
                      if (useBtb) suppressNextBtbQ! < 0,
                      extIfStQ < Const(_extIfReq, width: 2),
                      extIfDropQ < 0,
                      portAAddr < nextPortAAddr,
                      portAEn < 0,
                    ]),
                  ], orElse: [
                    portAEn < 1,
                  ])
                else
                  portAEn < 1,
              ], orElse: [
                portAEn < 0,
              ]),
            ]),
          ]),
      ]),
    ]);
  }

  /// Balanced binary OR-tree read over one-hot selected entries (`AOI22`/`NAND4`).
  static Logic _oneHotRead(Logic oh, List<Logic> entries) {
    final w = entries[0].width;
    Logic maskW(Logic bit) => List<Logic>.filled(w, bit).swizzle();
    var cur = <Logic>[
      for (var i = 0; i < entries.length; i++) maskW(oh[i]) & entries[i],
    ];
    while (cur.length > 1) {
      final next = <Logic>[];
      for (var i = 0; i < cur.length; i += 2) {
        next.add(i + 1 < cur.length ? (cur[i] | cur[i + 1]) : cur[i]);
      }
      cur = next;
    }
    return cur[0];
  }

  /// Balanced binary mux tree selecting one element from a power-of-2 list.
  static Logic _muxTree(Logic sel, List<Logic> items) {
    if (items.length == 1) return items[0];
    var cur = items;
    for (var bit = 0; bit < sel.width; bit++) {
      final next = <Logic>[];
      for (var i = 0; i < cur.length; i += 2) {
        next.add(mux(sel[bit], cur[i + 1], cur[i]));
      }
      cur = next;
    }
    return cur[0];
  }

  static List<Conditional> _writeReg(
    List<Logic> r,
    Logic regIdx,
    Logic value,
  ) {
    final idx0 = regIdx[0];
    final idx1 = regIdx[1];
    final sel0 = ~idx1 & ~idx0;
    final sel1 = ~idx1 & idx0;
    final sel2 = idx1 & ~idx0;
    final sel3 = idx1 & idx0;
    final sels = [sel0, sel1, sel2, sel3];
    return [
      for (int i = 0; i < r.length; i++)
        If(sels[i], then: [r[i] < value]),
    ];
  }

  Logic get rxPop => output('mmio_rx_pop');
  Logic get txData => output('mmio_tx_data');
  Logic get txStrobe => output('mmio_tx_strobe');
  Logic get extTrapAck => output('ext_trap_ack');
  Logic get debugPc => output('debug_pc');
  Logic get portBAddr => output('port_b_addr_out');
  Logic get portBWdata => output('port_b_wdata_out');
  Logic get portBWe => output('port_b_we_out');
  Logic get portBEn => output('port_b_en_out');
  Logic get sleeping => output('sleeping');
}
