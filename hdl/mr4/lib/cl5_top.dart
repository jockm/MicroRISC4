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
import 'constants.dart';
import 'cpu_config.dart';
import 'cpu_core.dart';
import 'ecp5_pll.dart';
import 'noc_cache_wrapper.dart';
import 'noc_router.dart';
import 'reset_repeater.dart';
import 'uart.dart';

class Cl5Top extends Module {
  late final CpuCore cpu;
  late final List<CpuCore> cores;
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
    int workerMemWords = 2048,
    bool enableWorkerMathAccel = false,
    int mboxTrapVec = 0x0E,
    this.clkFreqMhz = 48,
    this.uartBaud = 115200,
    int? uartDivisorOverride,
    int resetHoldBits = 2,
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
      enableSpi: false,
      enableNoc: useNoc ? true : config.enableNoc,
      enableSdramCache: false,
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
    final nocRdataPerCore = List.generate(
      coreCount,
      (i) => Logic(name: 'noc_rdata_core$i', width: 16),
    );
    final coreExtTrapReq = List.generate(
      coreCount,
      (i) => Logic(name: 'core_ext_trap_req_$i'),
    );
    final mboxTrapVecConst = Const(mboxTrapVec & 0x0F, width: 4);

    cpuRxData <= [uartRxValid, Const(0, width: 7), uartRxdLatch].swizzle();
    cpuTxStatus <= mux(txBusyLatch, Const(1, width: 16), Const(0, width: 16));

    // Core 0: Primary UART / Monitor / OS core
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
      config: effectiveConfig,
      initHexFile: initHexFile,
      initialMemory: initialMemory,
      name: 'cpu_core',
    );

    final instantiatedCores = <CpuCore>[cpu];

    // Worker Cores 1..N-1 (instantiated whenever nocCores >= 2)
    if (useNoc) {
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
          enableSpi: false,
          enableNoc: true,
          enableSdramCache: false,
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
            config: workerCfg,
            initHexFile: workerMem != null ? null : workerInitHexFile,
            initialMemory: workerMem,
            name: 'cpu_worker_$c',
          ),
        );
      }
    }
    cores = List.unmodifiable(instantiatedCores);

    final uart = Uart(
      clk: clkSys,
      reset: uartReset,
      serialRxd: uartRxd,
      txd: cpu.txData,
      txdStrobe: cpu.txStrobe,
      divisor: uartDivisor,
    );

    uartTxdOut <= uart.serialTxd;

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
}
