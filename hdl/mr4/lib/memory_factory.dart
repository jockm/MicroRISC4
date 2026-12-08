// ==============================================================================
// FILE: hdl/mr4/lib/memory_factory.dart
// Target-Selectable Memory Abstraction & Synthesizable ASIC Boot ROM (Track D.1)
//
// Decouples CpuCore, ICache/DCache, and NocRouterNi from FPGA-only TdpBram /
// (* ram_style *) / $readmemh while preserving 100% bit-for-bit ULX3S ECP5
// behavior when MemoryTarget.fpgaEcp5 (the default) is selected.
// ==============================================================================

import 'dart:io';
import 'dart:typed_data';
import 'package:rohd/rohd.dart';
import 'cache_controllers.dart';
import 'multicycle_sram.dart';
import 'noc_router.dart';
import 'tdp_bram.dart';

/// Target memory implementation technology for MicroRISC4 RTL generation.
enum MemoryTarget {
  /// Lattice ECP5 FPGA: banked DP16KD TdpBram, (* ram_style *), and $readmemh.
  fpgaEcp5,

  /// ASIC compiled True Dual-Port (2P) SRAM macro wrappers (clean foundry
  /// black-box in SYNTHESIS + behavioral simulation body; zero FPGA attributes).
  asicSram,

  /// ASIC compiled Single-Port (1P) SRAM macro wrappers via
  /// [AsicSinglePortSramAdapter] (single-bank Port-B-priority with 1-cycle
  /// Port-A stall or 2-bank even/odd interleaved; e.g. IHP RM_IHPSG13_1P_*).
  asicSram1p,

  /// ASIC pure standard-cell flip-flop arrays (zero black-boxes; synthesizes
  /// standalone on any public PDK / OpenROAD flow without an SRAM compiler).
  asicFlop,
}

/// Target foundry SRAM macro library binding for ASIC RTL generation (Track E.2.2).
enum SramPdk {
  /// Generic `mr4_sram_{dp,sp}_<depth>x<width>` blackbox (PDK-agnostic).
  generic,

  /// IHP 130 nm SG13G2 foundry 1P SRAM (`RM_IHPSG13_1P_1024x16_c2_bm_bist` /
  /// `RM_IHPSG13_1P_4096x16_c3_bm_bist`) via `MemoryTarget.asicSram1p`.
  ihpSg13g2,

  /// SkyWater 130 nm OpenRAM 1RW+1R dual-port SRAM
  /// (`sky130_sram_2kbyte_1rw1r_32x512_8`) via `MemoryTarget.asicSram`.
  sky130Openram,

  /// Nangate 45 nm ORFS FakeRAM single-port macro (`fakeram45_1024x32`)
  /// via `MemoryTarget.asicSram1p` (Track G.1, 1+ GHz 2-cycle pipelined SRAM).
  fakeram45,

  /// ASAP7 7 nm ORFS FakeRAM single-port macro (`fakeram7_2048x39`)
  /// via `MemoryTarget.asicSram1p` (Track G.1, 2.5-3+ GHz 2-cycle pipelined SRAM).
  fakeram7;

  static SramPdk parse(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'generic':
      case 'none':
      case '':
        return SramPdk.generic;
      case 'ihp':
      case 'ihp-sg13g2':
      case 'ihp_sg13g2':
      case 'sg13g2':
        return SramPdk.ihpSg13g2;
      case 'sky130':
      case 'sky130hd':
      case 'sky130hs':
      case 'sky130_openram':
      case 'sky130-openram':
      case 'openram':
        return SramPdk.sky130Openram;
      case 'nangate45':
      case 'fakeram45':
      case 'ng45':
        return SramPdk.fakeram45;
      case 'asap7':
      case 'fakeram7':
        return SramPdk.fakeram7;
      default:
        throw ArgumentError(
          'Unknown SRAM PDK "$raw" '
          '(expected: generic, ihp-sg13g2, sky130hd, nangate45, asap7)',
        );
    }
  }
}

/// Common interface shared by [TdpBram], [AsicDualPortSram],
/// [AsicSinglePortSramAdapter], and [DualPortRamWithBootRom] so [CpuCore] and
/// tests remain target-agnostic.
abstract interface class DualPortMemory {
  Uint16List get mem;
  Logic get portARdata;
  Logic get portBRdata;

  /// Optional combinational Port A stall asserted when a single-port (1P) SRAM
  /// bank is temporarily owned by Port B or refilling the L0 buffer.
  Logic? get portAStall;

  /// Optional combinational Port B stall asserted when a multi-cycle decoupled
  /// SRAM (`sramDiv > 1`) is completing a slow SRAM read or write.
  Logic? get portBStall;

  /// Optional 1-cycle registered Port A L0-miss replay pulse (Phase 5 Q.1c).
  /// When non-null, `portAStall` is a pure FF (`l0BusyQ`) and an L0 miss on
  /// Cycle T asserts `portAReplay` + `portAReplayAddr` on Cycle T+1 to squash
  /// the speculative miss word and redirect `portAAddr` cleanly with zero
  /// combinational L0 logic in the `portAAddr` / `btb_idx` critical path!
  Logic? get portAReplay;

  /// Registered missed Port A word address paired with [portAReplay].
  Logic? get portAReplayAddr;
}

/// Foundry-ready 1-cycle True Dual-Port SRAM macro wrapper
/// (`mr4_sram_dp_<depth>x<dataWidth>`).
///
/// Under `SYNTHESIS`, emits a clean `(* blackbox *)` macro declaration ready
/// for Liberty/LEF binding in OpenROAD / Yosys. Outside `SYNTHESIS`, includes
/// a cycle-accurate behavioral array for Verilator/Icarus simulation.
class AsicSramDpMacro extends Module with SystemVerilog {
  final int depth;
  final int dataWidth;
  final int addrWidth;
  final String macroName;
  final SramPdk sramPdk;
  final Uint16List mem;

  AsicSramDpMacro({
    required Logic clk,
    required Logic portAAddr,
    required Logic portAEn,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    required this.depth,
    this.dataWidth = 16,
    String? macroName,
    this.sramPdk = SramPdk.generic,
    Map<int, int>? initialMemory,
    super.name = 'asic_sram_dp_macro',
  })  : addrWidth = (depth <= 1) ? 1 : (depth - 1).bitLength,
        macroName = macroName ??
            (sramPdk == SramPdk.sky130Openram
                ? 'mr4_sky130_sram_dp_${depth}x$dataWidth'
                : 'mr4_sram_dp_${depth}x$dataWidth'),
        mem = Uint16List(depth) {
    if (sramPdk == SramPdk.sky130Openram) {
      if (dataWidth != 16 || (depth != 1024 && depth != 2048)) {
        throw ArgumentError(
          'SramPdk.sky130Openram supports 1024x16 (1x 2KB macro) or '
          '2048x16 (2x 2KB macros), got ${depth}x$dataWidth',
        );
      }
    }
    if (initialMemory != null) {
      initialMemory.forEach((addr, val) {
        if (addr >= 0 && addr < depth) {
          mem[addr] = val & 0xFFFF;
        }
      });
    }

    clk = addInput('clk', clk);
    portAAddr = addInput('port_a_addr', portAAddr, width: addrWidth);
    portAEn = addInput('port_a_en', portAEn);
    portBAddr = addInput('port_b_addr', portBAddr, width: addrWidth);
    portBWdata = addInput('port_b_wdata', portBWdata, width: dataWidth);
    portBWe = addInput('port_b_we', portBWe);
    portBEn = addInput('port_b_en', portBEn);

    final portARdata = addOutput('port_a_rdata', width: dataWidth);
    final portBRdata = addOutput('port_b_rdata', width: dataWidth);

    final aComb = Logic(name: 'a_comb_sim', width: dataWidth);
    final bComb = Logic(name: 'b_comb_sim', width: dataWidth);
    final wrFireQ = Logic(name: 'wr_fire_q_sim');
    final wrAddrQ = Logic(name: 'wr_addr_q_sim', width: addrWidth);
    final wrDataQ = Logic(name: 'wr_data_q_sim', width: dataWidth);

    void refreshReads() {
      final a = portAAddr.value.isValid ? portAAddr.value.toInt() : 0;
      final b = portBAddr.value.isValid ? portBAddr.value.toInt() : 0;
      aComb.put(a < depth ? mem[a] : 0);
      bComb.put(b < depth ? mem[b] : 0);
    }

    aComb.put(0);
    bComb.put(0);
    portARdata.put(0);
    portBRdata.put(0);
    wrFireQ.put(0);
    wrAddrQ.put(0);
    wrDataQ.put(0);

    portAAddr.changed.listen((_) => refreshReads());
    portBAddr.changed.listen((_) => refreshReads());

    Sequential(clk, [
      If(portAEn, then: [portARdata < aComb]),
      If(portBEn & ~portBWe, then: [portBRdata < bComb]),
      wrFireQ < (portBEn & portBWe),
      wrAddrQ < portBAddr,
      wrDataQ < portBWdata,
    ]);

    clk.posedge.listen((_) {
      Simulator.postTick.first.then(
        (_) {
          if (wrFireQ.value.isValid && wrFireQ.value.toBool()) {
            final wa = wrAddrQ.value.isValid ? wrAddrQ.value.toInt() : 0;
            final wd = wrDataQ.value.isValid ? wrDataQ.value.toInt() : 0;
            if (wa < depth) {
              mem[wa] = wd & 0xFFFF;
            }
          }
          refreshReads();
        },
        onError: (_) {},
      );
    });
  }

  Logic get portARdata => output('port_a_rdata');
  Logic get portBRdata => output('port_b_rdata');

  @override
  String get definitionName => macroName;

  @override
  String definitionVerilog(String definitionType) {
    if (sramPdk == SramPdk.sky130Openram) {
      final isTwoBank = depth == 2048;
      final synthBody = isTwoBank
          ? '''
  // 2x SkyWater 130 nm OpenRAM 2KB 1RW+1R macros (512x32 each = 2048x16 total)
  // addr[10] selects bank 0/1, addr[9:1] selects 32-bit row, addr[0] selects half-word.
  logic [31:0] b0_dout0, b0_dout1, b1_dout0, b1_dout1;
  logic a_bank_q, a_hi_q, b_bank_q, b_hi_q;

  wire a_sel0 = port_a_en & ~port_a_addr[10];
  wire a_sel1 = port_a_en &  port_a_addr[10];
  wire b_sel0 = port_b_en & ~port_b_addr[10];
  wire b_sel1 = port_b_en &  port_b_addr[10];
  wire [3:0] b_wmask = port_b_addr[0] ? 4'b1100 : 4'b0011;

  sky130_sram_2kbyte_1rw1r_32x512_8 u_sram_b0 (
    .clk0   (clk),
    .csb0   (~b_sel0),
    .web0   (~port_b_we),
    .wmask0 (b_wmask),
    .addr0  (port_b_addr[9:1]),
    .din0   ({port_b_wdata, port_b_wdata}),
    .dout0  (b0_dout0),
    .clk1   (clk),
    .csb1   (~a_sel0),
    .addr1  (port_a_addr[9:1]),
    .dout1  (b0_dout1)
  );

  sky130_sram_2kbyte_1rw1r_32x512_8 u_sram_b1 (
    .clk0   (clk),
    .csb0   (~b_sel1),
    .web0   (~port_b_we),
    .wmask0 (b_wmask),
    .addr0  (port_b_addr[9:1]),
    .din0   ({port_b_wdata, port_b_wdata}),
    .dout0  (b1_dout0),
    .clk1   (clk),
    .csb1   (~a_sel1),
    .addr1  (port_a_addr[9:1]),
    .dout1  (b1_dout1)
  );

  always_ff @(posedge clk) begin
    if (port_a_en) begin
      a_bank_q <= port_a_addr[10];
      a_hi_q   <= port_a_addr[0];
    end
    if (port_b_en && !port_b_we) begin
      b_bank_q <= port_b_addr[10];
      b_hi_q   <= port_b_addr[0];
    end
  end

  wire [31:0] a_row = a_bank_q ? b1_dout1 : b0_dout1;
  wire [31:0] b_row = b_bank_q ? b1_dout0 : b0_dout0;
  assign port_a_rdata = a_hi_q ? a_row[31:16] : a_row[15:0];
  assign port_b_rdata = b_hi_q ? b_row[31:16] : b_row[15:0];'''
          : '''
  // 1x SkyWater 130 nm OpenRAM 2KB 1RW+1R macro (512x32 = 1024x16)
  // addr[9:1] selects 32-bit row, addr[0] selects lower/upper 16-bit half-word.
  logic [31:0] sram_dout0, sram_dout1;
  logic a_hi_q, b_hi_q;

  wire [3:0] b_wmask = port_b_addr[0] ? 4'b1100 : 4'b0011;

  sky130_sram_2kbyte_1rw1r_32x512_8 u_sram (
    .clk0   (clk),
    .csb0   (~port_b_en),
    .web0   (~port_b_we),
    .wmask0 (b_wmask),
    .addr0  (port_b_addr[9:1]),
    .din0   ({port_b_wdata, port_b_wdata}),
    .dout0  (sram_dout0),
    .clk1   (clk),
    .csb1   (~port_a_en),
    .addr1  (port_a_addr[9:1]),
    .dout1  (sram_dout1)
  );

  always_ff @(posedge clk) begin
    if (port_a_en) begin
      a_hi_q <= port_a_addr[0];
    end
    if (port_b_en && !port_b_we) begin
      b_hi_q <= port_b_addr[0];
    end
  end

  assign port_a_rdata = a_hi_q ? sram_dout1[31:16] : sram_dout1[15:0];
  assign port_b_rdata = b_hi_q ? sram_dout0[31:16] : sram_dout0[15:0];''';

      return '''
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] port_a_addr,
  input  logic port_a_en,
  output logic [${dataWidth - 1}:0] port_a_rdata,
  input  logic [${addrWidth - 1}:0] port_b_addr,
  input  logic [${dataWidth - 1}:0] port_b_wdata,
  input  logic port_b_we,
  input  logic port_b_en,
  output logic [${dataWidth - 1}:0] port_b_rdata
);
`ifdef SYNTHESIS
$synthBody
`else
  logic [${dataWidth - 1}:0] mem [0:${depth - 1}];
  integer _init_i;
  initial begin
    for (_init_i = 0; _init_i < $depth; _init_i = _init_i + 1) begin
      mem[_init_i] = $dataWidth'd0;
    end
  end
  always_ff @(posedge clk) begin
    if (port_a_en) begin
      port_a_rdata <= mem[port_a_addr];
    end
    if (port_b_en) begin
      if (port_b_we) begin
        mem[port_b_addr] <= port_b_wdata;
      end else begin
        port_b_rdata <= mem[port_b_addr];
      end
    end
  end
`endif
endmodule
''';
    }

    return '''
`ifdef SYNTHESIS
(* blackbox *)
`endif
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] port_a_addr,
  input  logic port_a_en,
  output logic [${dataWidth - 1}:0] port_a_rdata,
  input  logic [${addrWidth - 1}:0] port_b_addr,
  input  logic [${dataWidth - 1}:0] port_b_wdata,
  input  logic port_b_we,
  input  logic port_b_en,
  output logic [${dataWidth - 1}:0] port_b_rdata
);
`ifndef SYNTHESIS
  logic [${dataWidth - 1}:0] mem [0:${depth - 1}];
  integer _init_i;
  initial begin
    for (_init_i = 0; _init_i < $depth; _init_i = _init_i + 1) begin
      mem[_init_i] = $dataWidth'd0;
    end
  end
  always_ff @(posedge clk) begin
    if (port_a_en) begin
      port_a_rdata <= mem[port_a_addr];
    end
    if (port_b_en) begin
      if (port_b_we) begin
        mem[port_b_addr] <= port_b_wdata;
      end else begin
        port_b_rdata <= mem[port_b_addr];
      end
    end
  end
`endif
endmodule
''';
  }
}

/// Target-clean ASIC True Dual-Port SRAM supporting both 1-cycle and 2-cycle
/// read latency in either foundry macro (`useMacroBlackbox = true`) or pure
/// standard-cell flip-flop (`useMacroBlackbox = false`) mode.
class AsicDualPortSram extends Module implements DualPortMemory {
  final int depth;
  final int dataWidth;
  final int addrWidth;
  final int readLatency;
  final bool useMacroBlackbox;
  late final Uint16List _mem;

  AsicDualPortSram({
    required Logic clk,
    required Logic portAAddr,
    required Logic portAEn,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    this.depth = 2048,
    this.dataWidth = 16,
    this.readLatency = 1,
    this.useMacroBlackbox = true,
    String? macroName,
    SramPdk sramPdk = SramPdk.generic,
    Map<int, int>? initialMemory,
    super.name = 'asic_dp_sram',
  }) : addrWidth = (depth <= 1) ? 1 : (depth - 1).bitLength {
    assert(readLatency == 1 || readLatency == 2,
        'AsicDualPortSram readLatency must be 1 or 2');

    clk = addInput('clk', clk);
    portAAddr = addInput('port_a_addr', portAAddr, width: addrWidth);
    portAEn = addInput('port_a_en', portAEn);
    portBAddr = addInput('port_b_addr', portBAddr, width: addrWidth);
    portBWdata = addInput('port_b_wdata', portBWdata, width: dataWidth);
    portBWe = addInput('port_b_we', portBWe);
    portBEn = addInput('port_b_en', portBEn);

    final portARdataOut = addOutput('port_a_rdata', width: dataWidth);
    final portBRdataOut = addOutput('port_b_rdata', width: dataWidth);

    late final Logic rawA;
    late final Logic rawB;

    if (useMacroBlackbox) {
      final macro = AsicSramDpMacro(
        clk: clk,
        portAAddr: portAAddr,
        portAEn: portAEn,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
        depth: depth,
        dataWidth: dataWidth,
        macroName: macroName,
        sramPdk: sramPdk,
        initialMemory: initialMemory,
        name: '${name}_macro',
      );
      _mem = macro.mem;
      rawA = macro.portARdata;
      rawB = macro.portBRdata;
    } else {
      final flopArray = _AsicFlopDpArray(
        clk: clk,
        portAAddr: portAAddr,
        portAEn: portAEn,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
        depth: depth,
        dataWidth: dataWidth,
        initialMemory: initialMemory,
        name: '${name}_flops',
      );
      _mem = flopArray.mem;
      rawA = flopArray.portARdata;
      rawB = flopArray.portBRdata;
    }

    if (readLatency == 1) {
      portARdataOut <= rawA;
      portBRdataOut <= rawB;
    } else {
      final aPipeQ = Logic(name: 'a_pipe_q', width: dataWidth);
      final bPipeQ = Logic(name: 'b_pipe_q', width: dataWidth);
      Sequential(clk, [
        aPipeQ < rawA,
        bPipeQ < rawB,
      ]);
      portARdataOut <= aPipeQ;
      portBRdataOut <= bPipeQ;
    }
  }

  @override
  Uint16List get mem => _mem;

  @override
  Logic get portARdata => output('port_a_rdata');

  @override
  Logic get portBRdata => output('port_b_rdata');

  @override
  Logic? get portAStall => null;

  @override
  Logic? get portBStall => null;
  @override
  Logic? get portAReplay => null;
  @override
  Logic? get portAReplayAddr => null;
}

/// Pure standard-cell flip-flop 1-cycle True Dual-Port RAM (zero FPGA
/// attributes, zero black-boxes) for compact standalone ASIC/ORFS builds.
class _AsicFlopDpArray extends Module with SystemVerilog {
  final int depth;
  final int dataWidth;
  final int addrWidth;
  final Uint16List mem;

  _AsicFlopDpArray({
    required Logic clk,
    required Logic portAAddr,
    required Logic portAEn,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    required this.depth,
    this.dataWidth = 16,
    Map<int, int>? initialMemory,
    super.name = 'asic_flop_dp_array',
  })  : addrWidth = (depth <= 1) ? 1 : (depth - 1).bitLength,
        mem = Uint16List(depth) {
    if (initialMemory != null) {
      initialMemory.forEach((addr, val) {
        if (addr >= 0 && addr < depth) {
          mem[addr] = val & 0xFFFF;
        }
      });
    }

    clk = addInput('clk', clk);
    portAAddr = addInput('port_a_addr', portAAddr, width: addrWidth);
    portAEn = addInput('port_a_en', portAEn);
    portBAddr = addInput('port_b_addr', portBAddr, width: addrWidth);
    portBWdata = addInput('port_b_wdata', portBWdata, width: dataWidth);
    portBWe = addInput('port_b_we', portBWe);
    portBEn = addInput('port_b_en', portBEn);

    final portARdata = addOutput('port_a_rdata', width: dataWidth);
    final portBRdata = addOutput('port_b_rdata', width: dataWidth);

    final aComb = Logic(name: 'a_comb_sim', width: dataWidth);
    final bComb = Logic(name: 'b_comb_sim', width: dataWidth);
    final wrFireQ = Logic(name: 'wr_fire_q_sim');
    final wrAddrQ = Logic(name: 'wr_addr_q_sim', width: addrWidth);
    final wrDataQ = Logic(name: 'wr_data_q_sim', width: dataWidth);

    void refreshReads() {
      final a = portAAddr.value.isValid ? portAAddr.value.toInt() : 0;
      final b = portBAddr.value.isValid ? portBAddr.value.toInt() : 0;
      aComb.put(a < depth ? mem[a] : 0);
      bComb.put(b < depth ? mem[b] : 0);
    }

    aComb.put(0);
    bComb.put(0);
    portARdata.put(0);
    portBRdata.put(0);
    wrFireQ.put(0);
    wrAddrQ.put(0);
    wrDataQ.put(0);

    portAAddr.changed.listen((_) => refreshReads());
    portBAddr.changed.listen((_) => refreshReads());

    Sequential(clk, [
      If(portAEn, then: [portARdata < aComb]),
      If(portBEn & ~portBWe, then: [portBRdata < bComb]),
      wrFireQ < (portBEn & portBWe),
      wrAddrQ < portBAddr,
      wrDataQ < portBWdata,
    ]);

    clk.posedge.listen((_) {
      Simulator.postTick.first.then(
        (_) {
          if (wrFireQ.value.isValid && wrFireQ.value.toBool()) {
            final wa = wrAddrQ.value.isValid ? wrAddrQ.value.toInt() : 0;
            final wd = wrDataQ.value.isValid ? wrDataQ.value.toInt() : 0;
            if (wa < depth) {
              mem[wa] = wd & 0xFFFF;
            }
          }
          refreshReads();
        },
        onError: (_) {},
      );
    });
  }

  Logic get portARdata => output('port_a_rdata');
  Logic get portBRdata => output('port_b_rdata');

  @override
  String definitionVerilog(String definitionType) => '''
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] port_a_addr,
  input  logic port_a_en,
  output logic [${dataWidth - 1}:0] port_a_rdata,
  input  logic [${addrWidth - 1}:0] port_b_addr,
  input  logic [${dataWidth - 1}:0] port_b_wdata,
  input  logic port_b_we,
  input  logic port_b_en,
  output logic [${dataWidth - 1}:0] port_b_rdata
);
  logic [${dataWidth - 1}:0] mem [0:${depth - 1}];
`ifndef SYNTHESIS
  integer _init_i;
  initial begin
    for (_init_i = 0; _init_i < $depth; _init_i = _init_i + 1) begin
      mem[_init_i] = $dataWidth'd0;
    end
  end
`endif
  always_ff @(posedge clk) begin
    if (port_a_en) begin
      port_a_rdata <= mem[port_a_addr];
    end
    if (port_b_en) begin
      if (port_b_we) begin
        mem[port_b_addr] <= port_b_wdata;
      end else begin
        port_b_rdata <= mem[port_b_addr];
      end
    end
  end
endmodule
''';
}

/// Synthesizable ASIC Mask-ROM for cold-start instruction & constant fetch on
/// manufactured silicon (zero `$readmemh`, zero uninitialized SRAM dependency).
///
/// Emits pure standard-cell `case (addr)` read-only logic with 1- or 2-cycle
/// registered output matching the CPU's [readLatency].
class AsicBootRom extends Module with SystemVerilog {
  final int romWords;
  final int dataWidth;
  final int addrWidth;
  final int readLatency;
  final bool enablePortB;
  final Uint16List romData;

  AsicBootRom({
    required Logic clk,
    required Logic portAAddr,
    required Logic portAEn,
    required Logic portBAddr,
    required Logic portBEn,
    required List<int> words,
    this.readLatency = 1,
    this.dataWidth = 16,
    this.enablePortB = true,
    super.name = 'asic_boot_rom',
  })  : romWords = words.isEmpty ? 2 : words.length,
        addrWidth = (words.length <= 1) ? 1 : (words.length - 1).bitLength,
        romData = Uint16List(words.isEmpty ? 2 : words.length) {
    assert(readLatency == 1 || readLatency == 2,
        'AsicBootRom readLatency must be 1 or 2');
    for (var i = 0; i < words.length; i++) {
      romData[i] = words[i] & 0xFFFF;
    }

    clk = addInput('clk', clk);
    portAAddr = addInput('port_a_addr', portAAddr, width: addrWidth);
    portAEn = addInput('port_a_en', portAEn);
    portBAddr = addInput('port_b_addr', portBAddr, width: addrWidth);
    portBEn = addInput('port_b_en', portBEn);

    final portARdata = addOutput('port_a_rdata', width: dataWidth);
    final portBRdata = addOutput('port_b_rdata', width: dataWidth);

    final aComb = Logic(name: 'rom_a_comb_sim', width: dataWidth);
    final bComb = Logic(name: 'rom_b_comb_sim', width: dataWidth);
    final aRaw = Logic(name: 'rom_a_raw_sim', width: dataWidth);
    final bRaw = Logic(name: 'rom_b_raw_sim', width: dataWidth);

    void refreshReads() {
      final a = portAAddr.value.isValid ? portAAddr.value.toInt() : 0;
      aComb.put(a < romData.length ? romData[a] : 0);
      if (enablePortB) {
        final b = portBAddr.value.isValid ? portBAddr.value.toInt() : 0;
        bComb.put(b < romData.length ? romData[b] : 0);
      }
    }

    aComb.put(0);
    bComb.put(0);
    aRaw.put(0);
    bRaw.put(0);
    portARdata.put(0);
    portBRdata.put(0);

    portAAddr.changed.listen((_) => refreshReads());
    if (enablePortB) {
      portBAddr.changed.listen((_) => refreshReads());
    } else {
      portBRdata <= Const(0, width: dataWidth);
    }

    if (readLatency == 1) {
      Sequential(clk, [
        portARdata < aComb,
        if (enablePortB) If(portBEn, then: [portBRdata < bComb]),
      ]);
    } else {
      Sequential(clk, [
        aRaw < aComb,
        portARdata < aRaw,
        if (enablePortB) If(portBEn, then: [bRaw < bComb]),
        if (enablePortB) portBRdata < bRaw,
      ]);
    }
  }

  Logic get portARdata => output('port_a_rdata');
  Logic get portBRdata => output('port_b_rdata');

  @override
  String definitionVerilog(String definitionType) {
    // Phase 5 Q.1d / Q.1f: When readLatency == 2 and ROM has >= 64 words, split
    // BOTH Port A and Port B combinational ROM lookups across BOTH pipeline stages:
    //   Stage 1: 8 tiny (depth/8)-word sub-banks indexed by lower address bits
    //            (empty banks constant-fold to 0 with zero FFs; unconditional capture!)
    //   Stage 2: 3-bit 8:1 mux from registered sub-bank outputs -> port_{a,b}_rdata
    // Cuts AsicBootRom Port A & Port B critical path delay roughly in half!
    final useBankedPipe = readLatency == 2 && addrWidth >= 6;
    if (useBankedPipe) {
      const bankBits = 3; // 8 sub-banks
      const numBanks = 1 << bankBits;
      final subBits = addrWidth - bankBits;
      final subDepth = 1 << subBits;

      final bankCasesA = List.generate(numBanks, (_) => StringBuffer());
      final bankCasesB = List.generate(numBanks, (_) => StringBuffer());
      final bankNonEmpty = List<bool>.filled(numBanks, false);
      for (var i = 0; i < romData.length; i++) {
        final w = romData[i] & 0xFFFF;
        if (w == 0) continue;
        final bank = (i >> subBits) & (numBanks - 1);
        final sub = i & (subDepth - 1);
        final hexSub = sub.toRadixString(16);
        final hexVal = w.toRadixString(16).padLeft(4, '0');
        bankNonEmpty[bank] = true;
        bankCasesA[bank]
            .writeln("      $subBits'h$hexSub: a_bank_comb_$bank = $dataWidth'h$hexVal;");
        if (enablePortB) {
          bankCasesB[bank]
              .writeln("      $subBits'h$hexSub: b_bank_comb_$bank = $dataWidth'h$hexVal;");
        }
      }

      final sb = StringBuffer();
      sb.writeln('''
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] port_a_addr,
  input  logic port_a_en,
  output logic [${dataWidth - 1}:0] port_a_rdata,
  input  logic [${addrWidth - 1}:0] port_b_addr,
  input  logic port_b_en,
  output logic [${dataWidth - 1}:0] port_b_rdata
);
  logic [${bankBits - 1}:0] a_sel_q;
  logic [${subBits - 1}:0] a_sub_addr;
  assign a_sub_addr = port_a_addr[${subBits - 1}:0];''');
      for (var b = 0; b < numBanks; b++) {
        if (bankNonEmpty[b]) {
          sb.writeln(
              '  logic [${dataWidth - 1}:0] a_bank_comb_$b, a_bank_q_$b;');
        }
      }
      for (var b = 0; b < numBanks; b++) {
        if (!bankNonEmpty[b]) continue;
        sb.writeln('  always_comb begin');
        sb.writeln("    a_bank_comb_$b = $dataWidth'h0000;");
        sb.writeln('    case (a_sub_addr)');
        sb.write(bankCasesA[b].toString());
        sb.writeln("      default: a_bank_comb_$b = $dataWidth'h0000;");
        sb.writeln('    endcase');
        sb.writeln('  end');
      }
      sb.writeln('  logic [${dataWidth - 1}:0] a_mux_stage2;');
      sb.writeln('  always_comb begin');
      sb.writeln('    case (a_sel_q)');
      for (var b = 0; b < numBanks; b++) {
        final expr = bankNonEmpty[b] ? 'a_bank_q_$b' : "$dataWidth'h0000";
        sb.writeln("      $bankBits'd$b: a_mux_stage2 = $expr;");
      }
      sb.writeln("      default: a_mux_stage2 = $dataWidth'h0000;");
      sb.writeln('    endcase');
      sb.writeln('  end');
      if (enablePortB) {
        sb.writeln('  logic [${bankBits - 1}:0] b_sel_q;');
        sb.writeln('  logic [${subBits - 1}:0] b_sub_addr;');
        sb.writeln('  assign b_sub_addr = port_b_addr[${subBits - 1}:0];');
        for (var b = 0; b < numBanks; b++) {
          if (bankNonEmpty[b]) {
            sb.writeln(
                '  logic [${dataWidth - 1}:0] b_bank_comb_$b, b_bank_q_$b;');
          }
        }
        for (var b = 0; b < numBanks; b++) {
          if (!bankNonEmpty[b]) continue;
          sb.writeln('  always_comb begin');
          sb.writeln("    b_bank_comb_$b = $dataWidth'h0000;");
          sb.writeln('    case (b_sub_addr)');
          sb.write(bankCasesB[b].toString());
          sb.writeln("      default: b_bank_comb_$b = $dataWidth'h0000;");
          sb.writeln('    endcase');
          sb.writeln('  end');
        }
        sb.writeln('  logic [${dataWidth - 1}:0] b_mux_stage2;');
        sb.writeln('  always_comb begin');
        sb.writeln('    case (b_sel_q)');
        for (var b = 0; b < numBanks; b++) {
          final expr = bankNonEmpty[b] ? 'b_bank_q_$b' : "$dataWidth'h0000";
          sb.writeln("      $bankBits'd$b: b_mux_stage2 = $expr;");
        }
        sb.writeln("      default: b_mux_stage2 = $dataWidth'h0000;");
        sb.writeln('    endcase');
        sb.writeln('  end');
      }
      sb.writeln('  always_ff @(posedge clk) begin');
      sb.writeln('    a_sel_q <= port_a_addr[${addrWidth - 1}:$subBits];');
      for (var b = 0; b < numBanks; b++) {
        if (bankNonEmpty[b]) {
          sb.writeln('    a_bank_q_$b <= a_bank_comb_$b;');
        }
      }
      sb.writeln('    port_a_rdata <= a_mux_stage2;');
      if (enablePortB) {
        sb.writeln('    b_sel_q <= port_b_addr[${addrWidth - 1}:$subBits];');
        for (var b = 0; b < numBanks; b++) {
          if (bankNonEmpty[b]) {
            sb.writeln('    b_bank_q_$b <= b_bank_comb_$b;');
          }
        }
        sb.writeln('    port_b_rdata <= b_mux_stage2;');
      }
      sb.writeln('  end');
      if (!enablePortB) {
        sb.writeln("  assign port_b_rdata = $dataWidth'h0000;");
      }
      sb.writeln('endmodule');
      return sb.toString();
    }

    final aCases = StringBuffer();
    final bCases = StringBuffer();
    for (var i = 0; i < romData.length; i++) {
      final w = romData[i] & 0xFFFF;
      if (w == 0) continue; // Default branch returns 0 for compact LUT synthesis
      final hexAddr = i.toRadixString(16);
      final hexVal = w.toRadixString(16).padLeft(4, '0');
      aCases.writeln("      $addrWidth'h$hexAddr: a_comb = $dataWidth'h$hexVal;");
      if (enablePortB) {
        bCases.writeln("      $addrWidth'h$hexAddr: b_comb = $dataWidth'h$hexVal;");
      }
    }

    if (!enablePortB) {
      final seqBlockA = readLatency == 1
          ? '''
  always_ff @(posedge clk) begin
    port_a_rdata <= a_comb;
  end'''
          : '''
  logic [${dataWidth - 1}:0] a_raw;
  always_ff @(posedge clk) begin
    a_raw <= a_comb;
    port_a_rdata <= a_raw;
  end''';
      return '''
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] port_a_addr,
  input  logic port_a_en,
  output logic [${dataWidth - 1}:0] port_a_rdata,
  input  logic [${addrWidth - 1}:0] port_b_addr,
  input  logic port_b_en,
  output logic [${dataWidth - 1}:0] port_b_rdata
);
  logic [${dataWidth - 1}:0] a_comb;
  always_comb begin
    a_comb = $dataWidth'h0000;
    case (port_a_addr)
${aCases.toString()}      default: a_comb = $dataWidth'h0000;
    endcase
  end
$seqBlockA
  assign port_b_rdata = $dataWidth'h0000;
endmodule
''';
    }

    final seqBlock = readLatency == 1
        ? '''
  always_ff @(posedge clk) begin
    port_a_rdata <= a_comb;
    if (port_b_en) port_b_rdata <= b_comb;
  end'''
        : '''
  logic [${dataWidth - 1}:0] a_raw, b_raw;
  always_ff @(posedge clk) begin
    a_raw <= a_comb;
    port_a_rdata <= a_raw;
    if (port_b_en) b_raw <= b_comb;
    port_b_rdata <= b_raw;
  end''';

    return '''
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] port_a_addr,
  input  logic port_a_en,
  output logic [${dataWidth - 1}:0] port_a_rdata,
  input  logic [${addrWidth - 1}:0] port_b_addr,
  input  logic port_b_en,
  output logic [${dataWidth - 1}:0] port_b_rdata
);
  logic [${dataWidth - 1}:0] a_comb, b_comb;
  always_comb begin
    a_comb = $dataWidth'h0000;
    case (port_a_addr)
${aCases.toString()}      default: a_comb = $dataWidth'h0000;
    endcase
  end
  always_comb begin
    b_comb = $dataWidth'h0000;
    case (port_b_addr)
${bCases.toString()}      default: b_comb = $dataWidth'h0000;
    endcase
  end
$seqBlock
endmodule
''';
  }
}

/// ASIC Dual-Port SRAM overlaid with a write-protected synthesizable
/// [AsicBootRom] at `[bootRomBase, bootRomBase + bootRomWords)`.
///
/// Allows an ASIC core to cold-boot deterministically from reset vector
/// `0x0100` (Trap Vector Table + UART/SPI bootloader or firmware) even when
/// on-chip SRAM powers up uninitialized, while keeping scratchpad
/// (`0x0000`–`0x00FF`) and upper RAM/stacks fully writable in SRAM.
class DualPortRamWithBootRom extends Module implements DualPortMemory {
  final int depth;
  final int sramDepth;
  final int bootRomBase;
  final int bootRomWords;
  final int readLatency;
  late final Uint16List _mem;
  late final AsicBootRom bootRom;
  Logic? _portAStallOut;
  Logic? _portBStallOut;
  Logic? _portAReplayOut;
  Logic? _portAReplayAddrOut;

  DualPortRamWithBootRom({
    required Logic clk,
    Logic? reset,
    required Logic portAAddr,
    required Logic portAEn,
    Logic? portAFlush,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    required List<int> romWords,
    this.depth = 2048,
    int? sramDepth,
    this.bootRomBase = 0x0100,
    this.readLatency = 1,
    int dataWidth = 16,
    bool useMacroBlackbox = true,
    bool useSinglePortSram = false,
    bool sramInterleaved = false,
    int sramDiv = 1,
    int l0BufferWords = 16,
    bool bootRomPortBRead = true,
    String? macroName,
    SramPdk sramPdk = SramPdk.generic,
    Map<int, int>? initialMemory,
    super.name = 'asic_ram_with_bootrom',
  })  : sramDepth = sramDepth ?? depth,
        bootRomWords = romWords.length {
    assert(romWords.isNotEmpty, 'romWords must be non-empty');
    assert(bootRomBase >= 0 && bootRomBase + romWords.length <= depth,
        'Boot ROM [$bootRomBase..${bootRomBase + romWords.length}) exceeds depth $depth');
    assert(this.sramDepth >= 2 && this.sramDepth <= depth,
        'sramDepth (${this.sramDepth}) must be within [2, $depth]');

    final addrWidth = (depth <= 1) ? 1 : (depth - 1).bitLength;
    final sramAddrWidth = (this.sramDepth <= 1) ? 1 : (this.sramDepth - 1).bitLength;
    final romAddrWidth = (romWords.length <= 1) ? 1 : (romWords.length - 1).bitLength;

    clk = addInput('clk', clk);
    final Logic? resetIn = reset != null ? addInput('reset', reset) : null;
    portAAddr = addInput('port_a_addr', portAAddr, width: addrWidth);
    portAEn = addInput('port_a_en', portAEn);
    final Logic? portAFlushIn =
        portAFlush != null ? addInput('port_a_flush', portAFlush) : null;
    portBAddr = addInput('port_b_addr', portBAddr, width: addrWidth);
    portBWdata = addInput('port_b_wdata', portBWdata, width: dataWidth);
    portBWe = addInput('port_b_we', portBWe);
    portBEn = addInput('port_b_en', portBEn);

    final portARdataOut = addOutput('port_a_rdata', width: dataWidth);
    final portBRdataOut = addOutput('port_b_rdata', width: dataWidth);

    final romEnd = bootRomBase + romWords.length;
    final baseConst = Const(bootRomBase, width: addrWidth);
    final endConst = Const(romEnd, width: addrWidth);

    // Phase 5 Q.1: When bootRomBase and romEnd share power-of-two page alignment
    // (e.g., [0x0100, 0x0300) aligned to 256 words), decode ONLY the upper page
    // bits (2-3 gates!) instead of two full 11..16-bit ripple comparators.
    int alignBits = 0;
    while (alignBits < addrWidth) {
      final step = 1 << (alignBits + 1);
      if ((bootRomBase & (step - 1)) == 0 && (romEnd & (step - 1)) == 0) {
        alignBits++;
      } else {
        break;
      }
    }
    final pageCount = (romEnd - bootRomBase) >> alignBits;
    final useFastPageDecode =
        alignBits > 0 && alignBits < addrWidth && pageCount > 0 && pageCount <= 4;

    Logic inRomRange(Logic addr) {
      if (useFastPageDecode) {
        final topW = addrWidth - alignBits;
        final top = addr.slice(addrWidth - 1, alignBits);
        final firstPage = bootRomBase >> alignBits;
        Logic hit = top.eq(Const(firstPage, width: topW));
        for (var p = 1; p < pageCount; p++) {
          hit = hit | top.eq(Const(firstPage + p, width: topW));
        }
        return hit;
      }
      final geBase = bootRomBase == 0 ? Const(1) : addr.gte(baseConst);
      final ltEnd = (romEnd >= depth) ? Const(1) : addr.lt(endConst);
      return geBase & ltEnd;
    }

    Logic romOffset(Logic addr) {
      if (alignBits >= romAddrWidth) {
        return addr.slice(romAddrWidth - 1, 0);
      }
      if (alignBits > 0) {
        final hiW = romAddrWidth - alignBits;
        final hi = addr.slice(romAddrWidth - 1, alignBits) -
            Const((bootRomBase >> alignBits) & ((1 << hiW) - 1), width: hiW);
        return [hi, addr.slice(alignBits - 1, 0)].swizzle();
      }
      return (addr - baseConst).slice(romAddrWidth - 1, 0);
    }

    final inRomA = inRomRange(portAAddr);
    final inRomB = inRomRange(portBAddr);
    final romOffA = romOffset(portAAddr);
    final romOffB = romOffset(portBAddr);

    final isCompactSram = this.sramDepth < depth;
    final sramEndConst = Const(this.sramDepth, width: addrWidth);
    final inSramB = isCompactSram ? portBAddr.lt(sramEndConst) : Const(1);
    final sramAddrB =
        isCompactSram ? portBAddr.slice(sramAddrWidth - 1, 0) : portBAddr;

    bootRom = AsicBootRom(
      clk: clk,
      portAAddr: romOffA,
      portAEn: portAEn & inRomA,
      portBAddr: romOffB,
      portBEn: bootRomPortBRead ? (portBEn & (~portBWe) & inRomB) : Const(0),
      words: romWords,
      readLatency: readLatency,
      dataWidth: dataWidth,
      enablePortB: bootRomPortBRead,
      name: '${name}_rom',
    );

    // Ultra-compact Tiny Tapeout scratchpad mode: Port B-only single-port flop RAM
    // (code never executes from scratchpad 0x0000..sramDepth-1; Port A serves Boot ROM).
    if (isCompactSram && !useMacroBlackbox && readLatency == 1) {
      final spSram = AsicSinglePortFlopRam(
        clk: clk,
        addr: sramAddrB,
        wdata: portBWdata,
        we: portBWe & (~inRomB) & inSramB,
        en: portBEn & (~inRomB) & inSramB,
        depth: this.sramDepth,
        dataWidth: dataWidth,
        name: '${name}_sram',
      );
      _mem = spSram.mem;
      portARdataOut <= bootRom.portARdata;
      if (bootRomPortBRead) {
        final selBQ1 = Logic(name: 'rom_sel_b_q1');
        Sequential(clk, [
          If(portBEn & (~portBWe), then: [selBQ1 < inRomB]),
        ]);
        portBRdataOut <= mux(selBQ1, bootRom.portBRdata, spSram.rdata);
      } else {
        portBRdataOut <= spSram.rdata;
      }
      return;
    }

    final inSramA = isCompactSram ? portAAddr.lt(sramEndConst) : Const(1);
    final sramAddrA =
        isCompactSram ? portAAddr.slice(sramAddrWidth - 1, 0) : portAAddr;

    // Mask writes into the Boot ROM address window; SRAM serves all other addresses
    final DualPortMemory sram;
    if (useSinglePortSram && sramDiv > 1) {
      assert(resetIn != null, 'DualPortRamWithBootRom with sramDiv > 1 requires reset');
      final mcAdapter = AsicMultiCycleSramAdapter(
        clk: clk,
        reset: resetIn!,
        portAAddr: sramAddrA,
        portAEn: portAEn & (~inRomA) & inSramA,
        portAFlush: portAFlushIn,
        portBAddr: sramAddrB,
        portBWdata: portBWdata,
        portBWe: portBWe & (~inRomB) & inSramB,
        portBEn: portBEn & (~inRomB) & inSramB,
        depth: this.sramDepth,
        dataWidth: dataWidth,
        readLatency: readLatency,
        sramDiv: sramDiv,
        l0BufferWords: l0BufferWords,
        interleaved: sramInterleaved,
        useMacroBlackbox: useMacroBlackbox,
        macroName: macroName,
        sramPdk: sramPdk,
        initialMemory: initialMemory,
        name: '${name}_sram',
      );
      sram = mcAdapter;
      _portAStallOut = addOutput('port_a_stall');
      _portAStallOut! <= mcAdapter.portAStall!;
      _portBStallOut = addOutput('port_b_stall');
      _portBStallOut! <= mcAdapter.portBStall!;
      _portAReplayOut = addOutput('port_a_replay');
      _portAReplayOut! <= mcAdapter.portAReplay!;
      _portAReplayAddrOut = addOutput('port_a_replay_addr', width: addrWidth);
      _portAReplayAddrOut! <= (sramAddrWidth < addrWidth
          ? [
              Const(0, width: addrWidth - sramAddrWidth),
              mcAdapter.portAReplayAddr!,
            ].swizzle()
          : mcAdapter.portAReplayAddr!);
    } else if (useSinglePortSram) {
      final spAdapter = AsicSinglePortSramAdapter(
        clk: clk,
        portAAddr: sramAddrA,
        portAEn: portAEn & (~inRomA) & inSramA,
        portBAddr: sramAddrB,
        portBWdata: portBWdata,
        portBWe: portBWe & (~inRomB) & inSramB,
        portBEn: portBEn & (~inRomB) & inSramB,
        depth: this.sramDepth,
        dataWidth: dataWidth,
        readLatency: readLatency,
        interleaved: sramInterleaved,
        useMacroBlackbox: useMacroBlackbox,
        macroName: macroName,
        sramPdk: sramPdk,
        initialMemory: initialMemory,
        name: '${name}_sram',
      );
      sram = spAdapter;
      _portAStallOut = addOutput('port_a_stall');
      _portAStallOut! <= spAdapter.portAStall!;
    } else {
      sram = AsicDualPortSram(
        clk: clk,
        portAAddr: sramAddrA,
        portAEn: portAEn & (~inRomA) & inSramA,
        portBAddr: sramAddrB,
        portBWdata: portBWdata,
        portBWe: portBWe & (~inRomB) & inSramB,
        portBEn: portBEn & (~inRomB) & inSramB,
        depth: this.sramDepth,
        dataWidth: dataWidth,
        readLatency: readLatency,
        useMacroBlackbox: useMacroBlackbox,
        macroName: macroName,
        sramPdk: sramPdk,
        initialMemory: initialMemory,
        name: '${name}_sram',
      );
    }
    _mem = sram.mem;

    // Gate Port A ROM/SRAM mux latch with (~portAStall) when backed by 1P SRAM
    final portAGrant =
        sram.portAStall != null ? (portAEn & (~sram.portAStall!)) : portAEn;

    // Align ROM-select (and optional compact SRAM valid) mux with readLatency
    final selAQ1 = Logic(name: 'rom_sel_a_q1');
    final selBQ1 = Logic(name: 'rom_sel_b_q1');
    final selAQ2 = Logic(name: 'rom_sel_a_q2');
    final selBQ2 = Logic(name: 'rom_sel_b_q2');

    if (isCompactSram) {
      final sramAQ1 = Logic(name: 'sram_sel_a_q1');
      final sramBQ1 = Logic(name: 'sram_sel_b_q1');
      final sramAQ2 = Logic(name: 'sram_sel_a_q2');
      final sramBQ2 = Logic(name: 'sram_sel_b_q2');
      if (readLatency == 1) {
        Sequential(clk, [
          If(portAGrant, then: [selAQ1 < inRomA, sramAQ1 < inSramA]),
          If(portBEn & (~portBWe), then: [selBQ1 < inRomB, sramBQ1 < inSramB]),
        ]);
        portARdataOut <= mux(
          selAQ1,
          bootRom.portARdata,
          mux(sramAQ1, sram.portARdata, Const(0, width: dataWidth)),
        );
        portBRdataOut <= mux(
          selBQ1,
          bootRom.portBRdata,
          mux(sramBQ1, sram.portBRdata, Const(0, width: dataWidth)),
        );
      } else {
        Sequential(clk, [
          If(portAGrant, then: [selAQ1 < inRomA, sramAQ1 < inSramA]),
          selAQ2 < selAQ1,
          sramAQ2 < sramAQ1,
          If(portBEn & (~portBWe), then: [selBQ1 < inRomB, sramBQ1 < inSramB]),
          selBQ2 < selBQ1,
          sramBQ2 < sramBQ1,
        ]);
        portARdataOut <= mux(
          selAQ2,
          bootRom.portARdata,
          mux(sramAQ2, sram.portARdata, Const(0, width: dataWidth)),
        );
        portBRdataOut <= mux(
          selBQ2,
          bootRom.portBRdata,
          mux(sramBQ2, sram.portBRdata, Const(0, width: dataWidth)),
        );
      }
    } else if (readLatency == 1) {
      Sequential(clk, [
        If(portAGrant, then: [selAQ1 < inRomA]),
        If(portBEn & (~portBWe), then: [selBQ1 < inRomB]),
      ]);
      portARdataOut <= mux(selAQ1, bootRom.portARdata, sram.portARdata);
      portBRdataOut <= mux(selBQ1, bootRom.portBRdata, sram.portBRdata);
    } else {
      Sequential(clk, [
        If(portAGrant, then: [selAQ1 < inRomA]),
        selAQ2 < selAQ1,
        If(portBEn & (~portBWe), then: [selBQ1 < inRomB]),
        selBQ2 < selBQ1,
      ]);
      portARdataOut <= mux(selAQ2, bootRom.portARdata, sram.portARdata);
      portBRdataOut <= mux(selBQ2, bootRom.portBRdata, sram.portBRdata);
    }
  }

  @override
  Uint16List get mem => _mem;

  @override
  Logic get portARdata => output('port_a_rdata');

  @override
  Logic get portBRdata => output('port_b_rdata');

  @override
  Logic? get portAStall => _portAStallOut;

  @override
  Logic? get portBStall => _portBStallOut;
  @override
  Logic? get portAReplay => _portAReplayOut;
  @override
  Logic? get portAReplayAddr => _portAReplayAddrOut;
}

/// Pure standard-cell 1W1R flip-flop register file for small ASIC queues/tags
/// (`iqRam`, `ICache`/`DCache` tag arrays, `NocRouterNi` RX FIFO).
/// Zero FPGA `(* ram_style = "distributed" *)` attributes.
class AsicSmallRam extends Module with SystemVerilog {
  final int addrWidth;
  final int dataWidth;
  final int memDepth;
  final List<BigInt> _mem;

  AsicSmallRam({
    required Logic clk,
    required Logic waddr,
    required Logic wdata,
    required Logic we,
    required Logic raddr,
    required this.addrWidth,
    required this.dataWidth,
    super.name = 'asic_small_ram',
  })  : memDepth = 1 << addrWidth,
        _mem = List<BigInt>.filled(1 << addrWidth, BigInt.zero) {
    clk = addInput('clk', clk);
    waddr = addInput('waddr', waddr, width: addrWidth);
    wdata = addInput('wdata', wdata, width: dataWidth);
    we = addInput('we', we);
    raddr = addInput('raddr', raddr, width: addrWidth);

    final rdata = addOutput('rdata', width: dataWidth);

    final wrFireQ = Logic(name: 'wr_fire_q_sim');
    final wrAddrQ = Logic(name: 'wr_addr_q_sim', width: addrWidth);
    final wrDataQ = Logic(name: 'wr_data_q_sim', width: dataWidth);

    void refreshRead() {
      final r = raddr.value.isValid ? raddr.value.toInt() : 0;
      rdata.put(
        r < memDepth ? LogicValue.ofBigInt(_mem[r], dataWidth) : 0,
      );
    }

    wrFireQ.put(0);
    wrAddrQ.put(0);
    wrDataQ.put(0);
    rdata.put(0);

    raddr.changed.listen((_) => refreshRead());

    Sequential(clk, [
      wrFireQ < we,
      wrAddrQ < waddr,
      wrDataQ < wdata,
    ]);

    clk.posedge.listen((_) {
      Simulator.postTick.first.then(
        (_) {
          if (wrFireQ.value.isValid && wrFireQ.value.toBool()) {
            final w = wrAddrQ.value.isValid ? wrAddrQ.value.toInt() : 0;
            final d =
                wrDataQ.value.isValid ? wrDataQ.value.toBigInt() : BigInt.zero;
            if (w < memDepth) {
              _mem[w] = d;
            }
          }
          refreshRead();
        },
        onError: (_) {},
      );
    });
  }

  Logic get rdata => output('rdata');

  @override
  String definitionVerilog(String definitionType) => '''
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] waddr,
  input  logic [${dataWidth - 1}:0] wdata,
  input  logic we,
  input  logic [${addrWidth - 1}:0] raddr,
  output logic [${dataWidth - 1}:0] rdata
);
  logic [${dataWidth - 1}:0] mem [0:${memDepth - 1}];
`ifndef SYNTHESIS
  integer _init_i;
  initial begin
    for (_init_i = 0; _init_i < $memDepth; _init_i = _init_i + 1) begin
      mem[_init_i] = $dataWidth'd0;
    end
  end
`endif
  always_ff @(posedge clk) begin
    if (we) begin
      mem[waddr] <= wdata;
    end
  end
  assign rdata = mem[raddr];
endmodule
''';
}

/// Foundry-ready Single-Port SRAM macro wrapper (`mr4_sram_sp_<depth>x<dataWidth>`)
/// for ASIC `ICache` / `DCache` data arrays.
class AsicSramSpMacro extends Module with SystemVerilog {
  final int depth;
  final int dataWidth;
  final int addrWidth;
  final String macroName;
  final SramPdk sramPdk;
  final String? foundryCellName;
  final Uint16List mem;

  static String resolveFoundryCell(SramPdk pdk, int depth, int dataWidth) {
    if (pdk == SramPdk.ihpSg13g2) {
      if (dataWidth == 16 && depth == 1024) {
        return 'RM_IHPSG13_1P_1024x16_c2_bm_bist';
      }
      if (dataWidth == 16 && depth == 4096) {
        return 'RM_IHPSG13_1P_4096x16_c3_bm_bist';
      }
      throw ArgumentError(
        'SramPdk.ihpSg13g2 supports 1024x16 or 4096x16, got ${depth}x$dataWidth',
      );
    }
    if (pdk == SramPdk.fakeram45) {
      if (dataWidth == 16 && depth == 1024) {
        return 'fakeram45_1024x32';
      }
      throw ArgumentError(
        'SramPdk.fakeram45 supports 1024x16 (wrapped on fakeram45_1024x32; '
        'use interleaved=true for 2048x16), got ${depth}x$dataWidth',
      );
    }
    if (pdk == SramPdk.fakeram7) {
      if (dataWidth == 16 && depth == 2048) {
        return 'fakeram7_2048x39';
      }
      throw ArgumentError(
        'SramPdk.fakeram7 supports 2048x16 (wrapped on fakeram7_2048x39), '
        'got ${depth}x$dataWidth',
      );
    }
    throw ArgumentError('No foundry 1P cell mapping for $pdk');
  }

  static String _wrapperName(SramPdk pdk, int depth, int dataWidth, String? override) {
    switch (pdk) {
      case SramPdk.ihpSg13g2:
        return 'mr4_ihp_sram_sp_${depth}x$dataWidth';
      case SramPdk.fakeram45:
        return 'mr4_fakeram45_sp_${depth}x$dataWidth';
      case SramPdk.fakeram7:
        return 'mr4_fakeram7_sp_${depth}x$dataWidth';
      case SramPdk.generic:
      case SramPdk.sky130Openram:
        return override ?? 'mr4_sram_sp_${depth}x$dataWidth';
    }
  }

  AsicSramSpMacro({
    required Logic clk,
    required Logic addr,
    required Logic wdata,
    required Logic we,
    required Logic en,
    required this.depth,
    this.dataWidth = 16,
    String? macroName,
    this.sramPdk = SramPdk.generic,
    Map<int, int>? initialMemory,
    void Function(int addr, int data)? onWrite,
    super.name = 'asic_sram_sp_macro',
  })  : addrWidth = (depth <= 1) ? 1 : (depth - 1).bitLength,
        foundryCellName = (sramPdk == SramPdk.ihpSg13g2 ||
                sramPdk == SramPdk.fakeram45 ||
                sramPdk == SramPdk.fakeram7)
            ? (macroName ?? resolveFoundryCell(sramPdk, depth, dataWidth))
            : null,
        macroName = _wrapperName(sramPdk, depth, dataWidth, macroName),
        mem = Uint16List(depth) {
    if (initialMemory != null) {
      initialMemory.forEach((a, v) {
        if (a >= 0 && a < depth) {
          mem[a] = v & 0xFFFF;
        }
      });
    }
    clk = addInput('clk', clk);
    addr = addInput('addr', addr, width: addrWidth);
    wdata = addInput('wdata', wdata, width: dataWidth);
    we = addInput('we', we);
    en = addInput('en', en);

    final rdata = addOutput('rdata', width: dataWidth);
    final readComb = Logic(name: 'read_comb_sim', width: dataWidth);

    void refreshRead() {
      final a = addr.value.isValid ? addr.value.toInt() : 0;
      readComb.put(a < depth ? mem[a] : 0);
    }

    readComb.put(mem.isNotEmpty ? mem[0] : 0);
    rdata.put(0);

    addr.glitch.listen((_) => refreshRead());
    en.glitch.listen((_) => refreshRead());

    Sequential(clk, [
      If(en & ~we, then: [rdata < readComb]),
    ]);

    clk.posedge.listen((_) {
      if (en.value.isValid &&
          en.value.toBool() &&
          we.value.isValid &&
          we.value.toBool()) {
        final a = addr.value.isValid ? addr.value.toInt() : 0;
        final d = wdata.value.isValid ? wdata.value.toInt() : 0;
        if (a < depth) {
          mem[a] = d & 0xFFFF;
          onWrite?.call(a, d & 0xFFFF);
        }
        refreshRead();
      }
    });
  }

  Logic get rdata => output('rdata');

  @override
  String get definitionName => macroName;

  @override
  String definitionVerilog(String definitionType) {
    if (sramPdk == SramPdk.fakeram45) {
      final cell = foundryCellName!;
      return '''
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] addr,
  input  logic [${dataWidth - 1}:0] wdata,
  input  logic we,
  input  logic en,
  output logic [${dataWidth - 1}:0] rdata
);
`ifdef SYNTHESIS
  // Nangate 45 nm ORFS FakeRAM single-port macro ($cell)
  logic [31:0] rd_wide;
  $cell u_sram (
    .clk       (clk),
    .ce_in     (en),
    .we_in     (we),
    .addr_in   (addr),
    .wd_in     ({16'd0, wdata}),
    .w_mask_in (32'h0000_FFFF),
    .rd_out    (rd_wide)
  );
  assign rdata = rd_wide[15:0];
`else
  logic [${dataWidth - 1}:0] mem [0:${depth - 1}];
  integer _init_i;
  initial begin
    for (_init_i = 0; _init_i < $depth; _init_i = _init_i + 1) begin
      mem[_init_i] = $dataWidth'd0;
    end
  end
  always_ff @(posedge clk) begin
    if (en) begin
      if (we) begin
        mem[addr] <= wdata;
      end else begin
        rdata <= mem[addr];
      end
    end
  end
`endif
endmodule
''';
    }

    if (sramPdk == SramPdk.fakeram7) {
      final cell = foundryCellName!;
      return '''
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] addr,
  input  logic [${dataWidth - 1}:0] wdata,
  input  logic we,
  input  logic en,
  output logic [${dataWidth - 1}:0] rdata
);
`ifdef SYNTHESIS
  // ASAP7 7 nm ORFS FakeRAM single-port macro ($cell)
  logic [38:0] rd_wide;
  $cell u_sram (
    .clk     (clk),
    .ce_in   (en),
    .we_in   (we),
    .addr_in (addr),
    .wd_in   ({23'd0, wdata}),
    .rd_out  (rd_wide)
  );
  assign rdata = rd_wide[15:0];
`else
  logic [${dataWidth - 1}:0] mem [0:${depth - 1}];
  integer _init_i;
  initial begin
    for (_init_i = 0; _init_i < $depth; _init_i = _init_i + 1) begin
      mem[_init_i] = $dataWidth'd0;
    end
  end
  always_ff @(posedge clk) begin
    if (en) begin
      if (we) begin
        mem[addr] <= wdata;
      end else begin
        rdata <= mem[addr];
      end
    end
  end
`endif
endmodule
''';
    }

    if (sramPdk == SramPdk.ihpSg13g2) {
      final cell = foundryCellName!;
      final bmAllOnes = "$dataWidth'h${'F' * ((dataWidth + 3) ~/ 4)}";
      return '''
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] addr,
  input  logic [${dataWidth - 1}:0] wdata,
  input  logic we,
  input  logic en,
  output logic [${dataWidth - 1}:0] rdata
);
`ifdef SYNTHESIS
  // IHP 130 nm SG13G2 Foundry 1P SRAM Macro ($cell)
  // A_DLY must be tied high (1'b1) per IHP datasheet; BIST pins tied low.
  $cell u_sram (
    .A_CLK       (clk),
    .A_MEN       (en),
    .A_WEN       (we),
    .A_REN       (en & ~we),
    .A_ADDR      (addr),
    .A_DIN       (wdata),
    .A_DOUT      (rdata),
    .A_BM        ($bmAllOnes),
    .A_DLY       (1'b1),
    .A_BIST_CLK  (1'b0),
    .A_BIST_EN   (1'b0),
    .A_BIST_MEN  (1'b0),
    .A_BIST_WEN  (1'b0),
    .A_BIST_REN  (1'b0),
    .A_BIST_ADDR ($addrWidth'd0),
    .A_BIST_DIN  ($dataWidth'd0),
    .A_BIST_BM   ($dataWidth'd0)
  );
`else
  logic [${dataWidth - 1}:0] mem [0:${depth - 1}];
  integer _init_i;
  initial begin
    for (_init_i = 0; _init_i < $depth; _init_i = _init_i + 1) begin
      mem[_init_i] = $dataWidth'd0;
    end
  end
  always_ff @(posedge clk) begin
    if (en) begin
      if (we) begin
        mem[addr] <= wdata;
      end else begin
        rdata <= mem[addr];
      end
    end
  end
`endif
endmodule
''';
    }

    return '''
`ifdef SYNTHESIS
(* blackbox *)
`endif
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] addr,
  input  logic [${dataWidth - 1}:0] wdata,
  input  logic we,
  input  logic en,
  output logic [${dataWidth - 1}:0] rdata
);
`ifndef SYNTHESIS
  logic [${dataWidth - 1}:0] mem [0:${depth - 1}];
  integer _init_i;
  initial begin
    for (_init_i = 0; _init_i < $depth; _init_i = _init_i + 1) begin
      mem[_init_i] = $dataWidth'd0;
    end
  end
  always_ff @(posedge clk) begin
    if (en) begin
      if (we) begin
        mem[addr] <= wdata;
      end else begin
        rdata <= mem[addr];
      end
    end
  end
`endif
endmodule
''';
  }
}

/// Pure standard-cell single-port flop RAM (zero FPGA attributes, zero blackbox)
/// for compact ASIC cache builds.
class AsicSinglePortFlopRam extends Module with SystemVerilog {
  final int depth;
  final int dataWidth;
  final int addrWidth;
  final Uint16List mem;

  AsicSinglePortFlopRam({
    required Logic clk,
    required Logic addr,
    required Logic wdata,
    required Logic we,
    required Logic en,
    required this.depth,
    this.dataWidth = 16,
    Map<int, int>? initialMemory,
    void Function(int addr, int data)? onWrite,
    super.name = 'asic_sp_flop_ram',
  })  : addrWidth = (depth <= 1) ? 1 : (depth - 1).bitLength,
        mem = Uint16List(depth) {
    if (initialMemory != null) {
      initialMemory.forEach((a, v) {
        if (a >= 0 && a < depth) {
          mem[a] = v & 0xFFFF;
        }
      });
    }
    clk = addInput('clk', clk);
    addr = addInput('addr', addr, width: addrWidth);
    wdata = addInput('wdata', wdata, width: dataWidth);
    we = addInput('we', we);
    en = addInput('en', en);

    final rdata = addOutput('rdata', width: dataWidth);
    final readComb = Logic(name: 'read_comb_sim', width: dataWidth);

    void refreshRead() {
      final a = addr.value.isValid ? addr.value.toInt() : 0;
      readComb.put(a < depth ? mem[a] : 0);
    }

    readComb.put(mem.isNotEmpty ? mem[0] : 0);
    rdata.put(0);

    addr.glitch.listen((_) => refreshRead());
    en.glitch.listen((_) => refreshRead());

    Sequential(clk, [
      If(en & ~we, then: [rdata < readComb]),
    ]);

    clk.posedge.listen((_) {
      if (en.value.isValid &&
          en.value.toBool() &&
          we.value.isValid &&
          we.value.toBool()) {
        final a = addr.value.isValid ? addr.value.toInt() : 0;
        final d = wdata.value.isValid ? wdata.value.toInt() : 0;
        if (a < depth) {
          mem[a] = d & 0xFFFF;
          onWrite?.call(a, d & 0xFFFF);
        }
        refreshRead();
      }
    });
  }

  Logic get rdata => output('rdata');

  @override
  String definitionVerilog(String definitionType) => '''
module $definitionType (
  input  logic clk,
  input  logic [${addrWidth - 1}:0] addr,
  input  logic [${dataWidth - 1}:0] wdata,
  input  logic we,
  input  logic en,
  output logic [${dataWidth - 1}:0] rdata
);
  logic [${dataWidth - 1}:0] mem [0:${depth - 1}];
`ifndef SYNTHESIS
  integer _init_i;
  initial begin
    for (_init_i = 0; _init_i < $depth; _init_i = _init_i + 1) begin
      mem[_init_i] = $dataWidth'd0;
    end
  end
`endif
  always_ff @(posedge clk) begin
    if (en) begin
      if (we) begin
        mem[addr] <= wdata;
      end else begin
        rdata <= mem[addr];
      end
    end
  end
endmodule
''';
}

/// Single-Port (`1P`) Foundry SRAM Adapter (`DualPortMemory`, Track E.2.1).
///
/// Wraps one or two foundry single-port (`1P`) SRAM macros (such as IHP's
/// `RM_IHPSG13_1P_1024x16_c2_bm_bist` / `4096x16`) into MicroRISC4's dual-port
/// CPU interface with zero ISA changes:
///   - **`interleaved: false` (Single-Bank 1P):** Port B (data load/store) has
///     priority over Port A (instruction fetch); simultaneous accesses assert
///     `port_a_stall = port_a_en & port_b_en` so `CpuCore` retries Port A on the
///     next cycle cleanly.
///   - **`interleaved: true` (2-Bank Even/Odd Interleaved):** Splits `depth`
///     into two `depth/2` 1P banks keyed by `addr[0]` (even = bank 0, odd = bank 1).
///     Opposite-bank Port A + Port B accesses complete simultaneously with ZERO
///     stall; same-bank collisions grant Port B and assert `port_a_stall = 1`.
///
/// Supports both `readLatency == 1` and `readLatency == 2` with collision-safe
/// pipeline registers so Port B reads never clobber an in-flight Port A read.
class AsicSinglePortSramAdapter extends Module implements DualPortMemory {
  final int depth;
  final int dataWidth;
  final int addrWidth;
  final int readLatency;
  final bool interleaved;
  final bool useMacroBlackbox;
  late final Uint16List _mem;

  AsicSinglePortSramAdapter({
    required Logic clk,
    required Logic portAAddr,
    required Logic portAEn,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    required this.depth,
    this.dataWidth = 16,
    this.readLatency = 1,
    this.interleaved = false,
    this.useMacroBlackbox = true,
    String? macroName,
    SramPdk sramPdk = SramPdk.generic,
    Map<int, int>? initialMemory,
    super.name = 'asic_sram_1p_adapter',
  }) : addrWidth = (depth <= 1) ? 1 : (depth - 1).bitLength {
    assert(readLatency == 1 || readLatency == 2,
        'AsicSinglePortSramAdapter readLatency must be 1 or 2');
    assert(!interleaved || (depth >= 4 && (depth & 1) == 0),
        'Interleaved 1P SRAM requires even depth >= 4 (got $depth)');

    clk = addInput('clk', clk);
    portAAddr = addInput('port_a_addr', portAAddr, width: addrWidth);
    portAEn = addInput('port_a_en', portAEn);
    portBAddr = addInput('port_b_addr', portBAddr, width: addrWidth);
    portBWdata = addInput('port_b_wdata', portBWdata, width: dataWidth);
    portBWe = addInput('port_b_we', portBWe);
    portBEn = addInput('port_b_en', portBEn);

    final portARdataOut = addOutput('port_a_rdata', width: dataWidth);
    final portBRdataOut = addOutput('port_b_rdata', width: dataWidth);
    final portAStallOut = addOutput('port_a_stall');

    Logic rawA;
    Logic rawB;
    Logic stallSig;
    Logic aGrant;
    final bRead = portBEn & (~portBWe);

    if (!interleaved) {
      // Single-bank 1P SRAM: Port B wins unconditionally on collision
      stallSig = portAEn & portBEn;
      aGrant = portAEn & (~portBEn);

      final sramAddr = mux(portBEn, portBAddr, portAAddr);
      final sramWe = portBEn & portBWe;
      final sramEn = portBEn | portAEn;

      final Logic bankRdata;
      if (useMacroBlackbox) {
        final macro = AsicSramSpMacro(
          clk: clk,
          addr: sramAddr,
          wdata: portBWdata,
          we: sramWe,
          en: sramEn,
          depth: depth,
          dataWidth: dataWidth,
          macroName: macroName,
          sramPdk: sramPdk,
          initialMemory: initialMemory,
          name: '${name}_bank0',
        );
        _mem = macro.mem;
        bankRdata = macro.rdata;
      } else {
        final flop = AsicSinglePortFlopRam(
          clk: clk,
          addr: sramAddr,
          wdata: portBWdata,
          we: sramWe,
          en: sramEn,
          depth: depth,
          dataWidth: dataWidth,
          initialMemory: initialMemory,
          name: '${name}_bank0',
        );
        _mem = flop.mem;
        bankRdata = flop.rdata;
      }

      rawA = bankRdata;
      rawB = bankRdata;
    } else {
      // 2-bank even/odd interleaved 1P SRAM (addr[0] selects bank 0 vs bank 1)
      final bankDepth = depth >> 1;
      final aBankSel = portAAddr[0];
      final bBankSel = portBAddr[0];
      final aSubAddr = portAAddr.slice(addrWidth - 1, 1);
      final bSubAddr = portBAddr.slice(addrWidth - 1, 1);

      final aReq0 = portAEn & (~aBankSel);
      final aReq1 = portAEn & aBankSel;
      final bReq0 = portBEn & (~bBankSel);
      final bReq1 = portBEn & bBankSel;

      stallSig = (aReq0 & bReq0) | (aReq1 & bReq1);
      aGrant = portAEn & (~stallSig);

      final b0Addr = mux(bReq0, bSubAddr, aSubAddr);
      final b0We = bReq0 & portBWe;
      final b0En = bReq0 | aReq0;

      final b1Addr = mux(bReq1, bSubAddr, aSubAddr);
      final b1We = bReq1 & portBWe;
      final b1En = bReq1 | aReq1;

      final initEven = <int, int>{};
      final initOdd = <int, int>{};
      _mem = Uint16List(depth);
      if (initialMemory != null) {
        initialMemory.forEach((a, v) {
          if (a >= 0 && a < depth) {
            final w = v & 0xFFFF;
            _mem[a] = w;
            if ((a & 1) == 0) {
              initEven[a >> 1] = w;
            } else {
              initOdd[a >> 1] = w;
            }
          }
        });
      }

      final Logic b0Rdata;
      final Logic b1Rdata;
      if (useMacroBlackbox) {
        final b0 = AsicSramSpMacro(
          clk: clk,
          addr: b0Addr,
          wdata: portBWdata,
          we: b0We,
          en: b0En,
          depth: bankDepth,
          dataWidth: dataWidth,
          macroName: macroName,
          sramPdk: sramPdk,
          initialMemory: initEven,
          onWrite: (a, d) {
            final fullAddr = a << 1;
            if (fullAddr < depth) _mem[fullAddr] = d;
          },
          name: '${name}_bank0',
        );
        final b1 = AsicSramSpMacro(
          clk: clk,
          addr: b1Addr,
          wdata: portBWdata,
          we: b1We,
          en: b1En,
          depth: bankDepth,
          dataWidth: dataWidth,
          macroName: macroName,
          sramPdk: sramPdk,
          initialMemory: initOdd,
          onWrite: (a, d) {
            final fullAddr = (a << 1) | 1;
            if (fullAddr < depth) _mem[fullAddr] = d;
          },
          name: '${name}_bank1',
        );
        b0Rdata = b0.rdata;
        b1Rdata = b1.rdata;
      } else {
        final b0 = AsicSinglePortFlopRam(
          clk: clk,
          addr: b0Addr,
          wdata: portBWdata,
          we: b0We,
          en: b0En,
          depth: bankDepth,
          dataWidth: dataWidth,
          initialMemory: initEven,
          onWrite: (a, d) {
            final fullAddr = a << 1;
            if (fullAddr < depth) _mem[fullAddr] = d;
          },
          name: '${name}_bank0',
        );
        final b1 = AsicSinglePortFlopRam(
          clk: clk,
          addr: b1Addr,
          wdata: portBWdata,
          we: b1We,
          en: b1En,
          depth: bankDepth,
          dataWidth: dataWidth,
          initialMemory: initOdd,
          onWrite: (a, d) {
            final fullAddr = (a << 1) | 1;
            if (fullAddr < depth) _mem[fullAddr] = d;
          },
          name: '${name}_bank1',
        );
        b0Rdata = b0.rdata;
        b1Rdata = b1.rdata;
      }

      final aBankQ1 = Logic(name: 'a_bank_q1');
      final bBankQ1 = Logic(name: 'b_bank_q1');
      aBankQ1.put(0);
      bBankQ1.put(0);
      Sequential(clk, [
        If(aGrant, then: [aBankQ1 < aBankSel]),
        If(bRead, then: [bBankQ1 < bBankSel]),
      ]);
      rawA = mux(aBankQ1, b1Rdata, b0Rdata);
      rawB = mux(bBankQ1, b1Rdata, b0Rdata);
    }

    portAStallOut <= stallSig;

    if (readLatency == 1) {
      portARdataOut <= rawA;
      portBRdataOut <= rawB;
    } else {
      // Gated 2nd-stage pipeline registers: Port B read on cycle T never
      // clobbers Port A's cycle T-1 read captured in aPipeQ.
      final aGrantQ1 = Logic(name: 'a_grant_q1');
      final bReadQ1 = Logic(name: 'b_read_q1');
      final aPipeQ = Logic(name: 'a_pipe_q', width: dataWidth);
      final bPipeQ = Logic(name: 'b_pipe_q', width: dataWidth);
      aGrantQ1.put(0);
      bReadQ1.put(0);
      aPipeQ.put(0);
      bPipeQ.put(0);
      Sequential(clk, [
        aGrantQ1 < aGrant,
        bReadQ1 < bRead,
        If(aGrantQ1, then: [aPipeQ < rawA]),
        If(bReadQ1, then: [bPipeQ < rawB]),
      ]);
      portARdataOut <= aPipeQ;
      portBRdataOut <= bPipeQ;
    }
  }

  @override
  Uint16List get mem => _mem;

  @override
  Logic get portARdata => output('port_a_rdata');

  @override
  Logic get portBRdata => output('port_b_rdata');

  @override
  Logic? get portAStall => output('port_a_stall');

  @override
  Logic? get portBStall => null;
  @override
  Logic? get portAReplay => null;
  @override
  Logic? get portAReplayAddr => null;
}

/// Central target-selectable memory factory decoupling shared RTL (`CpuCore`,
/// `ICache`/`DCache`, `NocRouterNi`) from FPGA-only primitives.
class MemoryFactory {
  /// Extract a contiguous slice of Boot ROM words `[baseAddr, baseAddr + wordCount)`
  /// from an assembled `.hex` file (or return zeros if the file does not exist).
  static List<int> loadBootRomFromHex(
    String hexPath, {
    int baseAddr = 0x0100,
    required int wordCount,
  }) {
    final full = TdpBram.parseHexFile(hexPath, baseAddr + wordCount);
    return List<int>.generate(wordCount, (i) => full[baseAddr + i]);
  }

  /// Extract a contiguous slice of Boot ROM words from a sparse word map.
  static List<int> loadBootRomFromMap(
    Map<int, int> words, {
    int baseAddr = 0x0100,
    required int wordCount,
  }) {
    return List<int>.generate(
      wordCount,
      (i) => (words[baseAddr + i] ?? 0) & 0xFFFF,
    );
  }

  /// Instantiate main True Dual-Port CPU memory for [target].
  static DualPortMemory createMainRam({
    required MemoryTarget target,
    required Logic clk,
    Logic? reset,
    required Logic portAAddr,
    required Logic portAEn,
    Logic? portAFlush,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    required int depth,
    int dataWidth = 16,
    int readLatency = 2,
    String? initHexFile,
    Map<int, int>? initialMemory,
    int bootRomBase = 0x0100,
    List<int>? bootRomWords,
    bool bootRomPortBRead = true,
    int? sramDepth,
    String? sramMacroName,
    SramPdk sramPdk = SramPdk.generic,
    bool sramInterleaved = false,
    int sramDiv = 1,
    int l0BufferWords = 16,
    String name = 'tdp_bram',
  }) {
    if (target == MemoryTarget.fpgaEcp5) {
      return TdpBram(
        clk: clk,
        portAAddr: portAAddr,
        portAEn: portAEn,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
        depth: depth,
        dataWidth: dataWidth,
        initHexFile: initHexFile,
        initialMemory: initialMemory,
        name: name,
      );
    }

    final useMacro =
        target == MemoryTarget.asicSram || target == MemoryTarget.asicSram1p;
    final useSinglePort = target == MemoryTarget.asicSram1p;
    List<int>? resolvedRom = bootRomWords;
    if (resolvedRom == null &&
        initHexFile != null &&
        initHexFile.isNotEmpty &&
        File(initHexFile).existsSync()) {
      // Optional convenience: if caller provided a hex file without explicit
      // bootRomWords, keep SRAM clean unless bootRomWords is explicitly passed.
      resolvedRom = null;
    }

    if (resolvedRom != null && resolvedRom.isNotEmpty) {
      return DualPortRamWithBootRom(
        clk: clk,
        reset: reset,
        portAAddr: portAAddr,
        portAEn: portAEn,
        portAFlush: portAFlush,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
        romWords: resolvedRom,
        depth: depth,
        sramDepth: sramDepth,
        bootRomBase: bootRomBase,
        readLatency: readLatency,
        dataWidth: dataWidth,
        useMacroBlackbox: useMacro,
        useSinglePortSram: useSinglePort,
        sramInterleaved: sramInterleaved,
        sramDiv: sramDiv,
        l0BufferWords: l0BufferWords,
        bootRomPortBRead: bootRomPortBRead,
        macroName: sramMacroName,
        sramPdk: sramPdk,
        initialMemory: initialMemory,
        name: name,
      );
    }

    if (useSinglePort && sramDiv > 1) {
      assert(reset != null, 'createMainRam with sramDiv > 1 requires reset');
      return AsicMultiCycleSramAdapter(
        clk: clk,
        reset: reset!,
        portAAddr: portAAddr,
        portAEn: portAEn,
        portAFlush: portAFlush,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
        depth: depth,
        dataWidth: dataWidth,
        readLatency: readLatency,
        sramDiv: sramDiv,
        l0BufferWords: l0BufferWords,
        interleaved: sramInterleaved,
        useMacroBlackbox: useMacro,
        macroName: sramMacroName,
        sramPdk: sramPdk,
        initialMemory: initialMemory,
        name: name,
      );
    }

    if (useSinglePort) {
      return AsicSinglePortSramAdapter(
        clk: clk,
        portAAddr: portAAddr,
        portAEn: portAEn,
        portBAddr: portBAddr,
        portBWdata: portBWdata,
        portBWe: portBWe,
        portBEn: portBEn,
        depth: depth,
        dataWidth: dataWidth,
        readLatency: readLatency,
        interleaved: sramInterleaved,
        useMacroBlackbox: useMacro,
        macroName: sramMacroName,
        sramPdk: sramPdk,
        initialMemory: initialMemory,
        name: name,
      );
    }

    return AsicDualPortSram(
      clk: clk,
      portAAddr: portAAddr,
      portAEn: portAEn,
      portBAddr: portBAddr,
      portBWdata: portBWdata,
      portBWe: portBWe,
      portBEn: portBEn,
      depth: depth,
      dataWidth: dataWidth,
      readLatency: readLatency,
      useMacroBlackbox: useMacro,
      macroName: sramMacroName,
      sramPdk: sramPdk,
      initialMemory: initialMemory,
      name: name,
    );
  }

  /// Instantiate small 1W1R RAM for `iqRam`, cache `tagRam`, or `NocRouterNi`
  /// RX FIFO (`NocFifoRam` on ECP5 FPGA, pure flop `AsicSmallRam` on ASIC).
  static Logic createSmallRam({
    required MemoryTarget target,
    required Logic clk,
    required Logic waddr,
    required Logic wdata,
    required Logic we,
    required Logic raddr,
    required int addrWidth,
    required int dataWidth,
    String name = 'small_ram',
  }) {
    if (target == MemoryTarget.fpgaEcp5) {
      return NocFifoRam(
        clk: clk,
        waddr: waddr,
        wdata: wdata,
        we: we,
        raddr: raddr,
        addrWidth: addrWidth,
        dataWidth: dataWidth,
        name: name,
      ).rdata;
    }
    return AsicSmallRam(
      clk: clk,
      waddr: waddr,
      wdata: wdata,
      we: we,
      raddr: raddr,
      addrWidth: addrWidth,
      dataWidth: dataWidth,
      name: name,
    ).rdata;
  }

  /// Instantiate single-port cache data array (`CacheDataBram` on ECP5 FPGA,
  /// `AsicSramSpMacro` or `AsicSinglePortFlopRam` on ASIC).
  static Logic createCacheDataRam({
    required MemoryTarget target,
    required Logic clk,
    required Logic addr,
    required Logic wdata,
    required Logic we,
    required Logic en,
    required int depth,
    int dataWidth = 16,
    String? sramMacroName,
    String name = 'cache_data_ram',
  }) {
    if (target == MemoryTarget.fpgaEcp5) {
      return CacheDataBram(
        clk: clk,
        addr: addr,
        wdata: wdata,
        we: we,
        en: en,
        depth: depth,
        dataWidth: dataWidth,
        name: name,
      ).rdata;
    }
    if (target == MemoryTarget.asicSram || target == MemoryTarget.asicSram1p) {
      return AsicSramSpMacro(
        clk: clk,
        addr: addr,
        wdata: wdata,
        we: we,
        en: en,
        depth: depth,
        dataWidth: dataWidth,
        macroName: sramMacroName,
        name: name,
      ).rdata;
    }
    return AsicSinglePortFlopRam(
      clk: clk,
      addr: addr,
      wdata: wdata,
      we: we,
      en: en,
      depth: depth,
      dataWidth: dataWidth,
      name: name,
    ).rdata;
  }
}
