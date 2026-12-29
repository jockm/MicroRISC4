// ==============================================================================
// FILE: hdl/mr4/lib/cl5_top.dart
// Colorlight 5A-75B rev 8.0 (LFE5U-25F-6BG256C) Board Top-Level Wrapper (ROHD)
//
// J19 Header USB-UART Wiring (ESP-Prog / FT2232 Channel B):
//   - clk_25mhz : pin P6 (25 MHz onboard oscillator -> ECP5 EHXPLLL)
//   - uart_txd  : pin T6 (J19 DATA_LED-, also drives onboard active-low LED)
//   - uart_rxd  : pin R7 (J19 KEY+, pull-up)
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'audio_out.dart';
import 'cache_subsystem_top.dart';
import 'constants.dart';
import 'cpu_config.dart';
import 'cpu_core.dart';
import 'ecp5_pll.dart';
import 'noc_cache_wrapper.dart';
import 'noc_router.dart';
import 'reset_repeater.dart';
import 'rgmii_eth_mac.dart';
import 'uart.dart';

class Cl5Top extends Module {
  late final CpuCore cpu;
  late final List<CpuCore> cores;
  late final bool hasSdram;
  late final bool hasEth;
  late final bool hasAudio;
  late final bool hasAudioPwm;
  LogicNet? sdramDNet;
  LogicNet? ethMdioNet;
  Logic? sdramDqOutDebug;
  Logic? sdramDqOeDebug;
  final int clkFreqMhz;
  final int uartBaud;
  final int uartDivisor;

  /// Computes a `Uart` clock divisor rounded to the nearest multiple of 4
  /// (`>= 4`) so `UartRx` (`divisor ~/ 4`, 4x oversampling) matches `UartTx`
  /// with minimal baud error across all supported ECP5 PLL frequencies.
  static int computeUartDivisor(int clkFreqMhz, int baud) {
    if (baud <= 0) {
      throw ArgumentError.value(baud, 'uartBaud', 'must be > 0');
    }
    final clkHz = clkFreqMhz * 1000000;
    final quarter = (clkHz / (4.0 * baud)).round();
    final clampedQuarter = quarter < 1 ? 1 : quarter;
    return clampedQuarter * 4;
  }

  Cl5Top({
    required Logic clk25mhz,
    required Logic uartRxd,
    LogicNet? sdramD,
    Logic? ethRxClk,
    Logic? ethRxCtl,
    Logic? ethRxd,
    LogicNet? ethMdio,
    int ethRxDelayTaps = 0,
    CpuConfig config = const CpuConfig(
      coreId: 0,
      enableCpuid: false,
      enableUart: true,
      enableCrossTraps: false,
      enableMathAccel: false,
      trapTableBase: 0x0100,
      memWords: 32768,
    ),
    int nocCores = 0,
    NocTopology nocTopology = NocTopology.ring1d,
    int meshCols = 0,
    int meshRows = 0,
    bool pipelineRouter = false,
    int workerMemWords = 2048,
    bool enableWorkerMathAccel = false,
    int mboxTrapVec = 0x0E,
    this.clkFreqMhz = 48,
    this.uartBaud = 115200,
    int? uartDivisorOverride,
    int resetHoldBits = 2,
    int? sdramInitWaitCycles,
    int? sdramRefreshCycles,
    String? initHexFile = 'system_image.hex',
    String? workerInitHexFile,
    Map<int, int>? initialMemory,
    List<Map<int, int>?>? workerInitialMemories,
    super.name = 'cl5_top',
  }) : uartDivisor =
            uartDivisorOverride ?? computeUartDivisor(clkFreqMhz, uartBaud) {
    if (uartDivisor < 4 || (uartDivisor % 4) != 0) {
      throw ArgumentError.value(
        uartDivisor,
        'uartDivisor',
        'must be >= 4 and a multiple of 4 for 4x UART RX oversampling',
      );
    }

    clk25mhz = addInput('clk_25mhz', clk25mhz);
    uartRxd = addInput('uart_rxd', uartRxd);
    final uartTxdOut = addOutput('uart_txd');

    // 25 MHz -> clkFreqMhz PLL (48/60/72/84/96 MHz)
    final pll = Ecp5Pll(clkIn: clk25mhz, clkFreqMhz: clkFreqMhz);
    final clkSys = pll.clkOut;
    final sdramExtraReadPipeCycles = clkFreqMhz > 48 ? 1 : 0;

    // 2-FF synchronizer + power-on reset hold counter gated by PLL lock.
    // On ECP5 hardware, GSR initializes all TRELLIS_FFs to 0 and EHXPLLL.LOCK
    // stays low while the VCO locks; seeding the initial FF state to 0 matches
    // ECP5 GSR so ROHD simulation runs the full POR hold sequence cleanly.
    final rstSync0 = Logic(name: 'rst_sync_0');
    final rstSync1 = Logic(name: 'rst_sync_1');
    final rstHoldCnt = Logic(name: 'rst_hold_cnt', width: resetHoldBits);
    final sysRstN = Logic(name: 'sys_rst_n');
    final rstHoldMax = Const((1 << resetHoldBits) - 1, width: resetHoldBits);

    Sequential(clkSys, [
      rstSync0 < pll.locked,
      rstSync1 < rstSync0,
      If(~rstSync1, then: [
        rstHoldCnt < 0,
        sysRstN < 0,
      ], orElse: [
        If(rstHoldCnt.eq(rstHoldMax), then: [
          sysRstN < 1,
        ], orElse: [
          rstHoldCnt < rstHoldCnt + 1,
          sysRstN < 0,
        ]),
      ]),
    ]);
    rstSync0.put(0);
    rstSync1.put(0);
    rstHoldCnt.put(0);
    sysRstN.put(0);
    final uartReset = ~sysRstN;

    // UART MMIO Registers
    final uartRxdLatch = Logic(name: 'uart_rxd_latch', width: 8);
    final uartRxValid = Logic(name: 'uart_rx_valid');
    final txBusyLatch = Logic(name: 'tx_busy_latch');

    final useNoc = nocCores >= 2;
    final coreCount = useNoc ? nocCores : 1;
    final resetTree = PerCoreResetTree.build(
      clk: clkSys,
      rootRstN: sysRstN,
      coreCount: coreCount,
      prefix: 'cl5_rst',
    );
    final useSdramCache = config.enableSdramCache &&
        (config.memWords < 65536 || (useNoc && workerMemWords < 65536));
    hasSdram = useSdramCache;

    final effectiveConfig = CpuConfig(
      coreId: config.coreId,
      enableCpuid: useNoc ? true : config.enableCpuid,
      enableCpuInfo: config.enableCpuInfo,
      enableUart: config.enableUart,
      enableCrossTraps: config.enableCrossTraps,
      enableEpc: config.enableEpc,
      enableShadowRegs: config.enableShadowRegs,
      enableMathAccel: config.enableMathAccel,
      enableFpu: config.enableFpu,
      enableFp4: config.enableFp4,
      enableVec: config.enableVec,
      enableEth: config.enableEth,
      enableAudioOut: useNoc ? false : config.enableAudioOut,
      enableAudioPwm: useNoc ? false : config.enableAudioPwm,
      audioFifoDepth: config.audioFifoDepth,
      enableSpi: false,
      enableNoc: useNoc ? true : config.enableNoc,
      enableSdramCache: useSdramCache && config.memWords < 65536,
      isPipelined: config.isPipelined,
      enable5Stage: config.enable5Stage,
      pipelineDepth: config.pipelineDepth,
      usePrefixAdder: config.usePrefixAdder,
      btbEntries: config.btbEntries,
      memReadLatency: config.memReadLatency,
      clkFreqMhz: clkFreqMhz,
      cpuVersionMajor: config.cpuVersionMajor,
      cpuVersionMinor: config.cpuVersionMinor,
      cpuCaps2: config.cpuCaps2,
      cacheLines: config.cacheLines,
      cacheLineWords: config.cacheLineWords,
      nocChannels: config.nocChannels,
      nocFifoDepth: config.nocFifoDepth,
      trapTableBase: config.trapTableBase,
      memWords: config.memWords,
    );

    final cpuRxData = Logic(name: 'cpu_rx_data', width: 16);
    final cpuTxStatus = Logic(name: 'cpu_tx_status', width: 16);
    final ethRdataSig = effectiveConfig.enableEth
        ? Logic(name: 'eth_rdata_core0', width: 16)
        : null;
    hasEth = effectiveConfig.enableEth;
    hasAudio = config.enableAudioOut;
    hasAudioPwm = config.enableAudioOut && config.enableAudioPwm;
    final audioRdataTail = hasAudio
        ? Logic(name: 'audio_rdata_tail', width: 16)
        : null;
    final nocRdataPerCore = List.generate(
      coreCount,
      (i) => Logic(name: 'noc_rdata_core$i', width: 16),
    );
    final coreExtTrapReq = List.generate(
      coreCount,
      (i) => Logic(name: 'core_ext_trap_req_$i'),
    );
    final icReqReadyPerCore = List.generate(
      coreCount,
      (i) => Logic(name: 'ic_req_ready_core$i'),
    );
    final icRespValidPerCore = List.generate(
      coreCount,
      (i) => Logic(name: 'ic_resp_valid_core$i'),
    );
    final icRespDataPerCore = List.generate(
      coreCount,
      (i) => Logic(name: 'ic_resp_data_core$i', width: 16),
    );
    final dcReqReadyPerCore = List.generate(
      coreCount,
      (i) => Logic(name: 'dc_req_ready_core$i'),
    );
    final dcRespValidPerCore = List.generate(
      coreCount,
      (i) => Logic(name: 'dc_resp_valid_core$i'),
    );
    final dcRespDataPerCore = List.generate(
      coreCount,
      (i) => Logic(name: 'dc_resp_data_core$i', width: 16),
    );
    final mboxTrapVecConst = Const(mboxTrapVec & 0x0F, width: 4);

    cpuRxData <= [uartRxValid, Const(0, width: 7), uartRxdLatch].swizzle();
    cpuTxStatus <= mux<Logic>(txBusyLatch, Const(1, width: 16), Const(0, width: 16));

    // Core 0: Primary UART / Monitor / OS core
    final core0ExtCache =
        effectiveConfig.enableSdramCache && effectiveConfig.memWords < 65536;
    cpu = CpuCore(
      clk: clkSys,
      rstN: resetTree.coreRstN[0],
      mmioRxData: cpuRxData,
      mmioTxStatus: cpuTxStatus,
      extTrapReq: (useNoc && effectiveConfig.enableCrossTraps)
          ? coreExtTrapReq[0]
          : null,
      extTrapNum: (useNoc && effectiveConfig.enableCrossTraps)
          ? mboxTrapVecConst
          : null,
      nocRdata: useNoc ? nocRdataPerCore[0] : null,
      ethRdata: ethRdataSig,
      audioRdata: (!useNoc && hasAudio) ? audioRdataTail : null,
      icReqReady: core0ExtCache ? icReqReadyPerCore[0] : null,
      icRespValid: core0ExtCache ? icRespValidPerCore[0] : null,
      icRespData: core0ExtCache ? icRespDataPerCore[0] : null,
      dcReqReady: core0ExtCache ? dcReqReadyPerCore[0] : null,
      dcRespValid: core0ExtCache ? dcRespValidPerCore[0] : null,
      dcRespData: core0ExtCache ? dcRespDataPerCore[0] : null,
      config: effectiveConfig,
      initHexFile: initHexFile,
      initialMemory: initialMemory,
      name: 'cpu_core',
    );

    final instantiatedCores = <CpuCore>[cpu];

    // Worker Cores 1..N-1 (instantiated whenever nocCores >= 2)
    if (useNoc) {
      final workerExtCache = useSdramCache && workerMemWords < 65536;
      for (var c = 1; c < nocCores; c++) {
        final workerCfg = CpuConfig(
          coreId: c,
          enableCpuid: true,
          enableCpuInfo: effectiveConfig.enableCpuInfo,
          enableUart: false,
          enableCrossTraps: effectiveConfig.enableCrossTraps,
          enableEpc: effectiveConfig.enableEpc,
          enableShadowRegs: effectiveConfig.enableShadowRegs,
          enableMathAccel: enableWorkerMathAccel,
          enableFpu: effectiveConfig.enableFpu,
          enableFp4: effectiveConfig.enableFp4,
          enableVec: effectiveConfig.enableVec,
          enableAudioOut: config.enableAudioOut && (c == nocCores - 1),
          enableAudioPwm: config.enableAudioPwm && (c == nocCores - 1),
          audioFifoDepth: config.audioFifoDepth,
          enableSpi: false,
          enableNoc: true,
          enableSdramCache: workerExtCache,
          isPipelined: effectiveConfig.isPipelined,
          enable5Stage: effectiveConfig.enable5Stage,
          pipelineDepth: effectiveConfig.pipelineDepth,
          usePrefixAdder: effectiveConfig.usePrefixAdder,
          btbEntries: effectiveConfig.btbEntries,
          memReadLatency: effectiveConfig.memReadLatency,
          clkFreqMhz: clkFreqMhz,
          cpuVersionMajor: effectiveConfig.cpuVersionMajor,
          cpuVersionMinor: effectiveConfig.cpuVersionMinor,
          cpuCaps2: effectiveConfig.cpuCaps2,
          cacheLines: effectiveConfig.cacheLines,
          cacheLineWords: effectiveConfig.cacheLineWords,
          nocChannels: effectiveConfig.nocChannels,
          nocFifoDepth: effectiveConfig.nocFifoDepth,
          trapTableBase: effectiveConfig.trapTableBase,
          memWords: workerMemWords,
        );
        final workerMem = (workerInitialMemories != null &&
                (c - 1) < workerInitialMemories.length)
            ? workerInitialMemories[c - 1]
            : null;
        instantiatedCores.add(
          CpuCore(
            clk: clkSys,
            rstN: resetTree.coreRstN[c],
            extTrapReq: effectiveConfig.enableCrossTraps
                ? coreExtTrapReq[c]
                : null,
            extTrapNum: effectiveConfig.enableCrossTraps
                ? mboxTrapVecConst
                : null,
            nocRdata: nocRdataPerCore[c],
            audioRdata: (hasAudio && c == nocCores - 1) ? audioRdataTail : null,
            icReqReady: workerExtCache ? icReqReadyPerCore[c] : null,
            icRespValid: workerExtCache ? icRespValidPerCore[c] : null,
            icRespData: workerExtCache ? icRespDataPerCore[c] : null,
            dcReqReady: workerExtCache ? dcReqReadyPerCore[c] : null,
            dcRespValid: workerExtCache ? dcRespValidPerCore[c] : null,
            dcRespData: workerExtCache ? dcRespDataPerCore[c] : null,
            config: workerCfg,
            initHexFile: workerMem != null ? null : workerInitHexFile,
            initialMemory: workerMem,
            name: 'cpu_worker_$c',
          ),
        );
      }
    }
    cores = List.unmodifiable(instantiatedCores);

    // Phase S2: Attach AudioOut exclusively to highest-numbered core (N-1)
    if (hasAudio && audioRdataTail != null) {
      final tailCore = cores.last;
      final audioOut = AudioOut(
        clk: clkSys,
        rstN: resetTree.coreRstN[coreCount - 1],
        portBAddr: tailCore.output('port_b_addr_out'),
        portBWdata: tailCore.output('port_b_wdata_out'),
        portBWe: tailCore.output('port_b_we_out'),
        portBEn: tailCore.output('port_b_en_out'),
        fifoDepth: config.effectiveAudioFifoDepth,
        enablePwm: config.enableAudioPwm,
        useBram: config.effectiveAudioUseBram,
        name: 'audio_out_core_tail',
      );
      audioRdataTail <= audioOut.rdata;
      addOutput('i2s_bclk') <= audioOut.i2sBclk;
      addOutput('i2s_lrclk') <= audioOut.i2sLrclk;
      addOutput('i2s_sdata') <= audioOut.i2sSdata;
      if (hasAudioPwm) {
        addOutput('audio_pwm_l') <= audioOut.audioPwmL;
        addOutput('audio_pwm_r') <= audioOut.audioPwmR;
      }
    }

    if (useSdramCache) {
      // Colorlight 5A-75B rev 8.0 onboard ESMT M12L64322A (2M x 32-bit SDRAM):
      // 4 banks x 2048 rows (A[10:0]) x 256 cols; CS#/DQM tied GND, CKE tied 3V3.
      // Lower 16 data bits DQ[15:0] provide 2M x 16-bit words (32 x 64K-word slices).
      final sdramClkOut = addOutput('sdram_clk');
      final sdramRasnOut = addOutput('sdram_rasn');
      final sdramCasnOut = addOutput('sdram_casn');
      final sdramWenOut = addOutput('sdram_wen');
      final sdramBaOut = addOutput('sdram_ba', width: 2);
      final sdramAOut = addOutput('sdram_a', width: 11);
      final dqNet = addInOut(
        'sdram_d',
        sdramD ?? LogicNet(name: 'sdram_d_net', width: 16),
        width: 16,
      );
      sdramDNet = dqNet;

      final icReqValidList = <Logic>[];
      final icReqAddrList = <Logic>[];
      final dcReqValidList = <Logic>[];
      final dcReqWeList = <Logic>[];
      final dcReqAddrList = <Logic>[];
      final dcReqWdataList = <Logic>[];

      for (var c = 0; c < coreCount; c++) {
        final core = cores[c];
        final coreHasExt =
            core.config.enableSdramCache && core.config.memWords < 65536;
        if (coreHasExt) {
          icReqValidList.add(core.output('ic_req_valid'));
          icReqAddrList.add(core.output('ic_req_addr'));
          dcReqValidList.add(core.output('dc_req_valid'));
          dcReqWeList.add(core.output('dc_req_we'));
          dcReqAddrList.add(core.output('dc_req_addr'));
          dcReqWdataList.add(core.output('dc_req_wdata'));
        } else {
          icReqValidList.add(Const(0));
          icReqAddrList.add(Const(0, width: 16));
          dcReqValidList.add(Const(0));
          dcReqWeList.add(Const(0));
          dcReqAddrList.add(Const(0, width: 16));
          dcReqWdataList.add(Const(0, width: 16));
        }
      }

      final cacheCluster = SdramCacheCluster(
        clk: clkSys,
        rstN: sysRstN,
        icReqValid: icReqValidList,
        icReqAddr: icReqAddrList,
        dcReqValid: dcReqValidList,
        dcReqWe: dcReqWeList,
        dcReqAddr: dcReqAddrList,
        dcReqWdata: dcReqWdataList,
        sdramDqIn: dqNet,
        numCores: coreCount,
        numLines: effectiveConfig.cacheLines,
        lineWords: effectiveConfig.cacheLineWords,
        clkFreqMhz: clkFreqMhz,
        casLatency: 2,
        extraReadPipeCycles: sdramExtraReadPipeCycles,
        rowBits: 11,
        colBits: 8,
        initWaitCycles: sdramInitWaitCycles,
        refreshCycles: sdramRefreshCycles,
        name: 'cl5_sdram_cluster',
      );

      for (var c = 0; c < coreCount; c++) {
        icReqReadyPerCore[c] <= cacheCluster.output('ic_req_ready_$c');
        icRespValidPerCore[c] <= cacheCluster.output('ic_resp_valid_$c');
        icRespDataPerCore[c] <= cacheCluster.output('ic_resp_data_$c');
        dcReqReadyPerCore[c] <= cacheCluster.output('dc_req_ready_$c');
        dcRespValidPerCore[c] <= cacheCluster.output('dc_resp_valid_$c');
        dcRespDataPerCore[c] <= cacheCluster.output('dc_resp_data_$c');
      }

      if (clkFreqMhz > 48) {
        final sdramOddr =
            Ecp5OddrClkFwd(clkIn: pll.clkSdram, name: 'sdram_clk_oddr');
        sdramClkOut <= sdramOddr.clkOut;
      } else {
        final sdramOddr =
            Ecp5OddrClkInv(clkIn: clkSys, name: 'sdram_clk_oddr');
        sdramClkOut <= sdramOddr.clkOut;
      }
      sdramRasnOut <= cacheCluster.output('sdram_ras_n');
      sdramCasnOut <= cacheCluster.output('sdram_cas_n');
      sdramWenOut <= cacheCluster.output('sdram_we_n');
      sdramBaOut <= cacheCluster.output('sdram_ba');
      sdramAOut <= cacheCluster.output('sdram_a');

      sdramDqOutDebug = cacheCluster.output('sdram_dq_out');
      sdramDqOeDebug = cacheCluster.output('sdram_dq_oe');
      final dqTri = TriStateBuffer(
        cacheCluster.output('sdram_dq_out'),
        enable: cacheCluster.output('sdram_dq_oe'),
        name: 'sdram_dq_tri',
      );
      dqNet <= dqTri.out;
    } else {
      for (var c = 0; c < coreCount; c++) {
        icReqReadyPerCore[c] <= Const(1);
        icRespValidPerCore[c] <= Const(0);
        icRespDataPerCore[c] <= Const(0, width: 16);
        dcReqReadyPerCore[c] <= Const(1);
        dcRespValidPerCore[c] <= Const(0);
        dcRespDataPerCore[c] <= Const(0, width: 16);
      }
    }

    final uart = Uart(
      clk: clkSys,
      reset: uartReset,
      serialRxd: uartRxd,
      txd: cpu.txData,
      txdStrobe: cpu.txStrobe,
      divisor: uartDivisor,
    );

    uartTxdOut <= uart.serialTxd;

    if (effectiveConfig.enableEth) {
      final rxClkIn = addInput('eth_rx_clk', ethRxClk ?? Const(0));
      final rxCtlIn = addInput('eth_rx_ctl', ethRxCtl ?? Const(0));
      final rxdIn = addInput('eth_rxd', ethRxd ?? Const(0, width: 4), width: 4);
      final txClkOut = addOutput('eth_tx_clk');
      final txCtlOut = addOutput('eth_tx_ctl');
      final txdOut = addOutput('eth_txd', width: 4);
      final rstNOut = addOutput('eth_rst_n');
      final mdcOut = addOutput('eth_mdc');
      final mdioNet = addInOut(
        'eth_mdio',
        ethMdio ?? LogicNet(name: 'eth_mdio_net'),
      );
      ethMdioNet = mdioNet;

      final ethPll = Ecp5EthPll(clkIn: clk25mhz, name: 'cl5_eth_pll');
      final ethRxCtlR = Logic(name: 'eth_rx_ctl_r_wire');
      final ethRxCtlF = Logic(name: 'eth_rx_ctl_f_wire');
      final ethRxdR = Logic(name: 'eth_rxd_r_wire', width: 4);
      final ethRxdF = Logic(name: 'eth_rxd_f_wire', width: 4);

      final c0BusEn = cpu.output('port_b_en_out');
      final c0BusWe = cpu.output('port_b_we_out');
      final c0BusAddr = cpu.output('port_b_addr_out');
      final c0BusWdata = cpu.output('port_b_wdata_out');
      final inEthRange = c0BusAddr.slice(15, 3).eq(Const(
          (MicroRISC4Constants.addrEthCtrlStat >> 3) & 0x1FFF,
          width: 13));

      final ethMac = EthMacCore(
        clkSys: clkSys,
        rstN: sysRstN,
        clkTx: ethPll.clk125mhz,
        clkRx: rxClkIn,
        mmioAddr: c0BusAddr,
        mmioWdata: c0BusWdata,
        mmioWe: c0BusEn & c0BusWe & inEthRange,
        mmioRe: c0BusEn & (~c0BusWe) & inEthRange,
        rxCtlR: ethRxCtlR,
        rxCtlF: ethRxCtlF,
        rxdR: ethRxdR,
        rxdF: ethRxdF,
        mdioIn: mdioNet,
        name: 'cl5_eth_mac',
      );
      ethRdataSig! <= ethMac.mmioRdataReg;

      final ethPads = Ecp5RgmiiPads(
        clkTx: ethPll.clk125mhz,
        ethRxClk: rxClkIn,
        ethRxCtl: rxCtlIn,
        ethRxd: rxdIn,
        txcD0: ethMac.txcD0,
        txcD1: ethMac.txcD1,
        txCtlR: ethMac.txCtlR,
        txCtlF: ethMac.txCtlF,
        txdR: ethMac.txdR,
        txdF: ethMac.txdF,
        rxDelayTaps: ethRxDelayTaps,
        name: 'cl5_eth_pads',
      );
      txClkOut <= ethPads.ethTxClk;
      txCtlOut <= ethPads.ethTxCtl;
      txdOut <= ethPads.ethTxd;
      rstNOut <= ethPads.ethRstN;
      ethRxCtlR <= ethPads.rxCtlR;
      ethRxCtlF <= ethPads.rxCtlF;
      ethRxdR <= ethPads.rxdR;
      ethRxdF <= ethPads.rxdF;

      mdcOut <= ethMac.mdcOut;
      final mdioTri = TriStateBuffer(
        ethMac.mdioOut,
        enable: ethMac.mdioOe,
        name: 'eth_mdio_tri',
      );
      mdioNet <= mdioTri.out;
    }

    if (useNoc) {
      final mmioAddr = <Logic>[];
      final mmioWdata = <Logic>[];
      final mmioWe = <Logic>[];
      final mmioRe = <Logic>[];
      final netOutReady = List.generate(nocCores, (i) => Const(1));

      for (var c = 0; c < nocCores; c++) {
        final core = cores[c];
        final busEn = core.output('port_b_en_out');
        final busWe = core.output('port_b_we_out');
        final busAddr = core.output('port_b_addr_out');
        final busWdata = core.output('port_b_wdata_out');
        // Fast 2-LUT decode for 0x0020..0x002A (avoids 16-bit CCU2C comparators)
        final inNocRange = busAddr.slice(15, 4).eq(Const(0x002, width: 12)) &
            busAddr.slice(3, 0).lte(Const(0xA, width: 4));
        mmioAddr.add(busAddr);
        mmioWdata.add(busWdata);
        mmioWe.add(busEn & busWe & inNocRange);
        mmioRe.add(busEn & (~busWe) & inNocRange);
      }

      final srvIdWidth = NocRouterNi.idWidthForCores(nocCores);
      final nocFabric = NocMultiCoreCacheWrapper(
        clk: clkSys,
        reset: uartReset,
        perCoreReset: resetTree.coreReset,
        mmioAddr: mmioAddr,
        mmioWdata: mmioWdata,
        mmioWe: mmioWe,
        mmioRe: mmioRe,
        netOutReady: netOutReady,
        srvInjectValid: Const(0),
        srvInjectType: Const(0),
        srvInjectSrcCore: Const(0, width: srvIdWidth),
        srvInjectDstCore: Const(0, width: srvIdWidth),
        srvInjectPayload: Const(0, width: MicroRISC4Constants.dataWidth),
        numCores: nocCores,
        serverCoreId: 0,
        fifoDepth: effectiveConfig.nocFifoDepth,
        topology: nocTopology,
        meshCols: meshCols,
        meshRows: meshRows,
        pipelineRouter: pipelineRouter,
        name: 'cl5_noc_fabric',
      );

      for (var c = 0; c < nocCores; c++) {
        nocRdataPerCore[c] <= nocFabric.output('mmioRdataReg_$c');
        if (effectiveConfig.enableCrossTraps) {
          // One-shot-per-burst MBOX cross-trap gate: holds ext_trap_req high
          // until CpuCore reaches ST_EXEC and acknowledges (ext_trap_ack),
          // then masks re-entry until software drains the MBOX FIFO.
          final mboxReq = nocFabric.output('mboxTrapReq_$c');
          final inFlightQ = Logic(name: 'mbox_trap_inflight_$c');
          coreExtTrapReq[c] <= mboxReq & (~inFlightQ);
          Sequential(clkSys, reset: resetTree.coreReset[c], resetValues: {
            inFlightQ: 0,
          }, [
            If(~mboxReq, then: [
              inFlightQ < 0,
            ], orElse: [
              If(cores[c].extTrapAck, then: [
                inFlightQ < 1,
              ]),
            ]),
          ]);
        } else {
          coreExtTrapReq[c] <= Const(0);
        }
      }
    } else {
      nocRdataPerCore[0] <= Const(0, width: 16);
      coreExtTrapReq[0] <= Const(0);
    }

    Sequential(clkSys, reset: uartReset, resetValues: {
      uartRxValid: 0,
      uartRxdLatch: 0,
    }, [
      If(uart.rxdStrobe, then: [
        uartRxdLatch < uart.rxd,
        uartRxValid < 1,
      ], orElse: [
        If(cpu.rxPop, then: [
          uartRxValid < 0,
        ]),
      ]),
    ]);

    Sequential(clkSys, reset: uartReset, resetValues: {
      txBusyLatch: 0,
    }, [
      If(cpu.txStrobe, then: [
        txBusyLatch < 1,
      ], orElse: [
        If(uart.txdReady, then: [
          txBusyLatch < 0,
        ]),
      ]),
    ]);
  }

  Logic get uartTxd => output('uart_txd');
  Logic get sdramClk => output('sdram_clk');
  Logic get sdramRasn => output('sdram_rasn');
  Logic get sdramCasn => output('sdram_casn');
  Logic get sdramWen => output('sdram_wen');
  Logic get sdramBa => output('sdram_ba');
  Logic get sdramA => output('sdram_a');
  Logic get ethTxClk => output('eth_tx_clk');
  Logic get ethTxCtl => output('eth_tx_ctl');
  Logic get ethTxd => output('eth_txd');
  Logic get ethRstN => output('eth_rst_n');
  Logic get ethMdc => output('eth_mdc');
}
