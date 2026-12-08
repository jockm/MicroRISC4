// ==============================================================================
// FILE: hdl/mr4/lib/multicycle_sram.dart
// Track I.3: Decoupled Multi-Cycle Hard SRAM Controller + Coherent Flop L0
// Instruction/Loop Buffer (`sramDiv = 2 | 3 | 4`)
//
// Breaks the ~200 MHz foundry 130 nm SRAM speed wall (e.g. IHP SG13G2
// `RM_IHPSG13_1P_1024x16_c2_bm_bist` ~4.8 ns clk->Q) and 7 nm FakeRAM wall so
// the 7-stage + Kogge-Stone core runs at 500-600 MHz @ 130 nm (and 4+ GHz @ 7nm):
//   - Glitch-free synchronous FF clock divider (`sram_clk_q`, `clk / sramDiv`)
//     satisfying SRAM `min_period` / `min_pulse_width` with `sramDiv` full core
//     cycles for `A_CLK -> A_DOUT` and `>= 1-2` full cycles of input setup/hold.
//   - Compact coherent Flop L0 Instruction/Loop Buffer (default 16 words = 32
//     instructions; 2-word / 32-bit dual-bank line refill when `interleaved: true`
//     so even cold straight-line misses fetch 4 instructions per slow SRAM read!).
//   - 100% hardware-coherent: any Port B write invalidates the matching L0 line
//     immediately on the same cycle (safe for boot self-tests & self-modifying code).
// ==============================================================================

import 'dart:typed_data';
import 'package:rohd/rohd.dart';
import 'memory_factory.dart';

class AsicMultiCycleSramAdapter extends Module implements DualPortMemory {
  final int depth;
  final int dataWidth;
  final int addrWidth;
  final int readLatency;
  final int sramDiv;
  final int l0BufferWords;
  final bool interleaved;
  late final Uint16List _mem;

  static const int _stIdle = 0;
  static const int _stWaitRise = 1;
  static const int _stWaitReadCap = 2;
  static const int _stWaitWriteHold = 3;

  static const int _ownerARefill = 0;
  static const int _ownerBRead = 1;
  static const int _ownerBWrite = 2;

  static Logic _muxTree(Logic sel, List<Logic> items) {
    assert(items.isNotEmpty);
    if (items.length == 1) return items[0];
    var cur = items;
    var bit = 0;
    while (cur.length > 1) {
      final next = <Logic>[];
      for (var i = 0; i < cur.length; i += 2) {
        if (i + 1 < cur.length) {
          next.add(mux(sel[bit], cur[i + 1], cur[i]));
        } else {
          next.add(cur[i]);
        }
      }
      cur = next;
      bit++;
    }
    return cur[0];
  }

  AsicMultiCycleSramAdapter({
    required Logic clk,
    required Logic reset,
    required Logic portAAddr,
    required Logic portAEn,
    Logic? portAFlush,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    required this.depth,
    this.dataWidth = 16,
    this.readLatency = 1,
    this.sramDiv = 3,
    this.l0BufferWords = 16,
    this.interleaved = false,
    bool useMacroBlackbox = false,
    String? macroName,
    SramPdk sramPdk = SramPdk.generic,
    Map<int, int>? initialMemory,
    super.name = 'asic_mc_sram_adapter',
  }) : addrWidth = (depth <= 1) ? 1 : (depth - 1).bitLength {
    assert(sramDiv == 2 || sramDiv == 3 || sramDiv == 4,
        'AsicMultiCycleSramAdapter sramDiv must be 2, 3, or 4 (got $sramDiv)');
    assert(readLatency == 1 || readLatency == 2,
        'AsicMultiCycleSramAdapter readLatency must be 1 or 2');
    assert(l0BufferWords >= 4 && (l0BufferWords & (l0BufferWords - 1)) == 0,
        'l0BufferWords must be a power of 2 >= 4 (got $l0BufferWords)');
    assert(!interleaved || (depth >= 4 && (depth & 1) == 0),
        'Interleaved multi-cycle SRAM requires even depth >= 4 (got $depth)');

    clk = addInput('clk', clk);
    reset = addInput('reset', reset);
    portAAddr = addInput('port_a_addr', portAAddr, width: addrWidth);
    portAEn = addInput('port_a_en', portAEn);
    final Logic portAFlushIn =
        portAFlush != null ? addInput('port_a_flush', portAFlush) : Const(0);
    portBAddr = addInput('port_b_addr', portBAddr, width: addrWidth);
    portBWdata = addInput('port_b_wdata', portBWdata, width: dataWidth);
    portBWe = addInput('port_b_we', portBWe);
    portBEn = addInput('port_b_en', portBEn);

    final portARdataOut = addOutput('port_a_rdata', width: dataWidth);
    final portBRdataOut = addOutput('port_b_rdata', width: dataWidth);
    final portAStallOut = addOutput('port_a_stall');
    final portBStallOut = addOutput('port_b_stall');
    final portAReplayOut = addOutput('port_a_replay');
    final portAReplayAddrOut = addOutput('port_a_replay_addr', width: addrWidth);

    // =========================================================================
    // 1. Synchronous Integer Clock Divider (`sram_clk_q` = clk / sramDiv)
    //    risePhase = sramDiv >> 1:
    //      div=2: risePhase=1 -> 1 cycle low, 1 cycle high (50% duty)
    //      div=3: risePhase=1 -> 1 cycle low, 2 cycles high
    //      div=4: risePhase=2 -> 2 cycles low, 2 cycles high (50% duty)
    // =========================================================================
    final risePhase = sramDiv >> 1;
    final phaseQ = Logic(name: 'phase_q', width: 2);
    final sramClkQ = Logic(name: 'sram_clk_q');
    final ctrlStQ = Logic(name: 'ctrl_st_q', width: 2);
    final ownerQ = Logic(name: 'owner_q', width: 2);
    final bDoneQ = Logic(name: 'b_done_q');
    // Phase 5 Q.1c: Pure-FF Pipelined L0 Miss Replay state!
    // Breaks the combinational port_a_addr -> l0Tag -> port_a_stall -> port_a_addr
    // loop so portAStall, portAReplay, and portAReplayAddr are strictly pure FFs.
    final l0BusyQ = Logic(name: 'l0_busy_q');
    final aMissReplayQ = Logic(name: 'a_miss_replay_q');
    final aMissAddrQ = Logic(name: 'a_miss_addr_q', width: addrWidth);

    final sramAddrQ = Logic(name: 'sram_addr_q', width: addrWidth);
    final sramWdataQ = Logic(name: 'sram_wdata_q', width: dataWidth);
    final sramWeQ = Logic(name: 'sram_we_q');
    final sramEnQ = Logic(name: 'sram_en_q');

    final aRdataQ2 =
        readLatency == 2 ? Logic(name: 'a_rdata_q2', width: dataWidth) : null;
    final bRdataQ = Logic(name: 'b_rdata_q', width: dataWidth);

    phaseQ.put(0);
    sramClkQ.put(0);
    ctrlStQ.put(_stIdle);
    ownerQ.put(_ownerARefill);
    bDoneQ.put(0);
    l0BusyQ.put(0);
    aMissReplayQ.put(0);
    aMissAddrQ.put(0);
    sramAddrQ.put(0);
    sramWdataQ.put(0);
    sramWeQ.put(0);
    sramEnQ.put(0);
    if (aRdataQ2 != null) aRdataQ2.put(0);
    bRdataQ.put(0);

    final atLaunchPhase = phaseQ.eq(Const(0, width: 2));
    final atRisePhase = phaseQ.eq(Const(risePhase, width: 2));
    final nextPhase = mux(
      phaseQ.eq(Const(sramDiv - 1, width: 2)),
      Const(0, width: 2),
      phaseQ + Const(1, width: 2),
    );
    final isARefillOwner = ownerQ.eq(Const(_ownerARefill, width: 2));
    final isBReadOwner = ownerQ.eq(Const(_ownerBRead, width: 2));
    final isBWriteOwner = ownerQ.eq(Const(_ownerBWrite, width: 2));
    final l0RefillFire = ctrlStQ.eq(Const(_stWaitReadCap, width: 2)) &
        atRisePhase &
        isARefillOwner;

    // =========================================================================
    // 2. Hard SRAM Bank(s) Clocked by `sramClkQ`
    //    When `interleaved: true`, Port A L0 refills enable BOTH even & odd
    //    banks simultaneously to refill 2 words (4 instructions) per slow read!
    // =========================================================================
    late final Logic bankBRdata;
    late final Logic refillWord0;
    Logic? refillWord1;

    if (!interleaved) {
      final Logic bankRdata;
      if (useMacroBlackbox) {
        final macro = AsicSramSpMacro(
          clk: sramClkQ,
          addr: sramAddrQ,
          wdata: sramWdataQ,
          we: sramWeQ,
          en: sramEnQ,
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
          clk: sramClkQ,
          addr: sramAddrQ,
          wdata: sramWdataQ,
          we: sramWeQ,
          en: sramEnQ,
          depth: depth,
          dataWidth: dataWidth,
          initialMemory: initialMemory,
          name: '${name}_bank0',
        );
        _mem = flop.mem;
        bankRdata = flop.rdata;
      }
      bankBRdata = bankRdata;
      refillWord0 = bankRdata;
    } else {
      final bankDepth = depth >> 1;
      final subAddrQ = sramAddrQ.slice(addrWidth - 1, 1);
      final bankSelQ = sramAddrQ[0];
      final b0En = sramEnQ & (isARefillOwner | (~bankSelQ));
      final b1En = sramEnQ & (isARefillOwner | bankSelQ);
      final b0We = sramEnQ & sramWeQ & (~bankSelQ);
      final b1We = sramEnQ & sramWeQ & bankSelQ;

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
          clk: sramClkQ,
          addr: subAddrQ,
          wdata: sramWdataQ,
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
          clk: sramClkQ,
          addr: subAddrQ,
          wdata: sramWdataQ,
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
          clk: sramClkQ,
          addr: subAddrQ,
          wdata: sramWdataQ,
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
          clk: sramClkQ,
          addr: subAddrQ,
          wdata: sramWdataQ,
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

      bankBRdata = mux(bankSelQ, b1Rdata, b0Rdata);
      refillWord0 = b0Rdata;
      refillWord1 = b1Rdata;
    }

    // =========================================================================
    // 3. Coherent Ultra-Fast Flop L0 Instruction/Loop Buffer (Full core_clk!)
    // =========================================================================
    final l0Lines = interleaved ? (l0BufferWords >> 1) : l0BufferWords;
    final l0LineAw = (l0Lines <= 1) ? 1 : (l0Lines - 1).bitLength;
    final l0TagLo = interleaved ? (l0LineAw + 1) : l0LineAw;
    final l0TagW = addrWidth - l0TagLo;
    assert(l0TagW >= 1,
        'SRAM depth ($depth) must exceed L0 buffer size ($l0BufferWords)');

    final aL0Idx = interleaved
        ? portAAddr.slice(l0LineAw, 1)
        : portAAddr.slice(l0LineAw - 1, 0);
    final aL0Tag = portAAddr.slice(addrWidth - 1, l0TagLo);
    final bL0Idx = interleaved
        ? portBAddr.slice(l0LineAw, 1)
        : portBAddr.slice(l0LineAw - 1, 0);
    final refillL0Idx = interleaved
        ? sramAddrQ.slice(l0LineAw, 1)
        : sramAddrQ.slice(l0LineAw - 1, 0);
    final refillL0Tag = sramAddrQ.slice(addrWidth - 1, l0TagLo);

    final l0Valid = List.generate(l0Lines, (i) => Logic(name: 'l0_valid_$i'));
    final l0Tag = List.generate(
      l0Lines,
      (i) => Logic(name: 'l0_tag_$i', width: l0TagW),
    );
    for (var i = 0; i < l0Lines; i++) {
      l0Valid[i].put(0);
      l0Tag[i].put(0);
    }

    // Phase 5 Q.1g: When readLatency == 2 and L0 has >= 8 words, split the L0
    // data read across BOTH pipeline stages:
    //   Stage 1: 4 tiny (l0Words/4)-word sub-banks -> 4x 16b FFs + 2-bit sel FF
    //   Stage 2: 4:1 mux -> a_rdata_q2 (zero extra cycles, cuts 16:1 mux in half!)
    final useBankedL0Pipe =
        readLatency == 2 && ((!interleaved && l0LineAw >= 3) || (interleaved && l0LineAw >= 2));
    final aRdataQ1 =
        useBankedL0Pipe ? null : Logic(name: 'a_rdata_q1', width: dataWidth);
    if (aRdataQ1 != null) aRdataQ1.put(0);
    final List<Logic> l0BankRdata = <Logic>[];
    final List<Logic> l0BankQ = <Logic>[];
    Logic? l0BankSelR;
    Logic? l0BankSelQ;
    Logic? l0HitWord;

    if (useBankedL0Pipe) {
      l0BankSelQ = Logic(name: 'l0_bank_sel_q', width: 2);
      l0BankSelQ.put(0);
      for (var b = 0; b < 4; b++) {
        final q = Logic(name: 'l0_bank_q_$b', width: dataWidth);
        q.put(0);
        l0BankQ.add(q);
      }
      if (!interleaved) {
        final subAw = l0LineAw - 2;
        final subRaddr = aL0Idx.slice(subAw - 1, 0);
        final subWaddr = refillL0Idx.slice(subAw - 1, 0);
        l0BankSelR = aL0Idx.slice(l0LineAw - 1, subAw);
        final bankSelW = refillL0Idx.slice(l0LineAw - 1, subAw);
        for (var b = 0; b < 4; b++) {
          final ram = AsicSmallRam(
            clk: clk,
            waddr: subWaddr,
            wdata: refillWord0,
            we: l0RefillFire & bankSelW.eq(Const(b, width: 2)),
            raddr: subRaddr,
            addrWidth: subAw,
            dataWidth: dataWidth,
            name: '${name}_l0_bank${b}_ram',
          );
          l0BankRdata.add(ram.rdata);
        }
      } else {
        final subAw = l0LineAw - 1;
        final subRaddr = aL0Idx.slice(subAw - 1, 0);
        final subWaddr = refillL0Idx.slice(subAw - 1, 0);
        final hiBitR = aL0Idx[l0LineAw - 1];
        final hiBitW = refillL0Idx[l0LineAw - 1];
        l0BankSelR = [hiBitR, portAAddr[0]].swizzle();
        final weLo = l0RefillFire & (~hiBitW);
        final weHi = l0RefillFire & hiBitW;
        final bankSpecs = <(String, Logic, Logic)>[
          ('even0', refillWord0, weLo),
          ('odd0', refillWord1!, weLo),
          ('even1', refillWord0, weHi),
          ('odd1', refillWord1!, weHi),
        ];
        for (final (tag, wdata, we) in bankSpecs) {
          final ram = AsicSmallRam(
            clk: clk,
            waddr: subWaddr,
            wdata: wdata,
            we: we,
            raddr: subRaddr,
            addrWidth: subAw,
            dataWidth: dataWidth,
            name: '${name}_l0_${tag}_ram',
          );
          l0BankRdata.add(ram.rdata);
        }
      }
    } else if (!interleaved) {
      final l0Ram = AsicSmallRam(
        clk: clk,
        waddr: refillL0Idx,
        wdata: refillWord0,
        we: l0RefillFire,
        raddr: aL0Idx,
        addrWidth: l0LineAw,
        dataWidth: dataWidth,
        name: '${name}_l0_data_ram',
      );
      l0HitWord = l0Ram.rdata;
    } else {
      final l0EvenRam = AsicSmallRam(
        clk: clk,
        waddr: refillL0Idx,
        wdata: refillWord0,
        we: l0RefillFire,
        raddr: aL0Idx,
        addrWidth: l0LineAw,
        dataWidth: dataWidth,
        name: '${name}_l0_even_ram',
      );
      final l0OddRam = AsicSmallRam(
        clk: clk,
        waddr: refillL0Idx,
        wdata: refillWord1!,
        we: l0RefillFire,
        raddr: aL0Idx,
        addrWidth: l0LineAw,
        dataWidth: dataWidth,
        name: '${name}_l0_odd_ram',
      );
      l0HitWord = mux(portAAddr[0], l0OddRam.rdata, l0EvenRam.rdata);
    }

    final bWriteSram = portBEn & portBWe;
    final portBReq = portBEn & (~bDoneQ);

    // Phase 5 Q.1h: When readLatency == 2, split L0 tag/valid lookup across BOTH
    // pipeline stages (matching the 2-stage banked L0 data RAM & Boot ROM!):
    //   Stage 1: 4 (or 2) tiny sub-bank tag/valid muxes (2 gates from port_a_addr!)
    //   Stage 2: 4:1 (or 2:1) mux + 7-bit tag compare -> l0_busy_q & a_miss_replay_q
    // Completely eliminates port_a_addr from the tag comparator & l0_busy_q!
    final usePipelinedL0Tag = readLatency == 2;
    final List<Logic> l0TagBankR = <Logic>[];
    final List<Logic> l0ValBankR = <Logic>[];
    final List<Logic> l0TagBankQ = <Logic>[];
    final List<Logic> l0ValBankQ = <Logic>[];
    Logic? aTagS1SelR;
    Logic? aTagS1SelQ;
    Logic? aTagS1TagQ;
    Logic? aTagS1AddrQ;
    Logic? aTagS1ValidQ;
    Logic? aTagS1BWriteQ;
    late final Logic aNewMiss;

    if (usePipelinedL0Tag) {
      final tagBankBits = l0LineAw >= 3 ? 2 : 1;
      final numTagBanks = 1 << tagBankBits;
      final tagSubAw = l0LineAw - tagBankBits;
      final tagSubSize = 1 << tagSubAw;
      final tagSubIdx = aL0Idx.slice(tagSubAw - 1, 0);
      aTagS1SelR = aL0Idx.slice(l0LineAw - 1, tagSubAw);

      aTagS1SelQ = Logic(name: 'a_tag_s1_sel_q', width: tagBankBits);
      aTagS1TagQ = Logic(name: 'a_tag_s1_tag_q', width: l0TagW);
      aTagS1AddrQ = Logic(name: 'a_tag_s1_addr_q', width: addrWidth);
      aTagS1ValidQ = Logic(name: 'a_tag_s1_valid_q');
      aTagS1BWriteQ = Logic(name: 'a_tag_s1_bwr_q');
      aTagS1SelQ.put(0);
      aTagS1TagQ.put(0);
      aTagS1AddrQ.put(0);
      aTagS1ValidQ.put(0);
      aTagS1BWriteQ.put(0);

      for (var b = 0; b < numTagBanks; b++) {
        final lo = b * tagSubSize;
        final hi = lo + tagSubSize;
        l0TagBankR.add(_muxTree(tagSubIdx, l0Tag.sublist(lo, hi)));
        l0ValBankR.add(_muxTree(tagSubIdx, l0Valid.sublist(lo, hi)));
        final tq = Logic(name: 'l0_tag_bank_q_$b', width: l0TagW);
        final vq = Logic(name: 'l0_val_bank_q_$b');
        tq.put(0);
        vq.put(0);
        l0TagBankQ.add(tq);
        l0ValBankQ.add(vq);
      }

      final selL0ValidS2 = _muxTree(aTagS1SelQ, l0ValBankQ);
      final selL0TagS2 = _muxTree(aTagS1SelQ, l0TagBankQ);
      final aL0HitRawS2 = selL0ValidS2 & selL0TagS2.eq(aTagS1TagQ);
      final aL0HitSafeS2 = aL0HitRawS2 & (~aTagS1BWriteQ) & (~bWriteSram);
      aNewMiss = aTagS1ValidQ &
          (~portAFlushIn) &
          (~l0BusyQ) &
          (~aMissReplayQ) &
          (~aL0HitSafeS2);
    } else {
      // Single-cycle (readLatency == 1) L0 tag check
      final selL0Valid = _muxTree(aL0Idx, l0Valid);
      final selL0Tag = _muxTree(aL0Idx, l0Tag);
      final aL0HitRaw = selL0Valid & selL0Tag.eq(aL0Tag);
      final aL0HitSafe = aL0HitRaw & (~bWriteSram);
      aNewMiss = portAEn & (~l0BusyQ) & (~aL0HitSafe);
    }

    // Pure-FF Port A stall & 1-cycle miss replay outputs (0 combinational gates!)
    portAStallOut <= l0BusyQ;
    portBStallOut <= portBReq;
    portAReplayOut <= aMissReplayQ;
    portAReplayAddrOut <= aMissAddrQ;

    // =========================================================================
    // 4. Sequential State Machine & Pipeline Registers (Full core_clk)
    //    Non-reset datapath FFs (l0Tag, aRdataQ1/Q2, aMissAddrQ) are strictly
    //    gated by reset-to-0 l0Valid / paV1Q / paV2Q / aMissReplayQ flags.
    // =========================================================================
    Sequential(clk, [
      if (useBankedL0Pipe) ...[
        for (var b = 0; b < 4; b++) l0BankQ[b] < l0BankRdata[b],
        l0BankSelQ! < l0BankSelR!,
        aRdataQ2! < _muxTree(l0BankSelQ, l0BankQ),
      ] else ...[
        aRdataQ1! < l0HitWord!,
        if (aRdataQ2 != null) aRdataQ2 < aRdataQ1,
      ],
      if (usePipelinedL0Tag) ...[
        for (var b = 0; b < l0TagBankQ.length; b++) ...[
          l0TagBankQ[b] < l0TagBankR[b],
          l0ValBankQ[b] < l0ValBankR[b],
        ],
        aTagS1SelQ! < aTagS1SelR!,
        aTagS1TagQ! < aL0Tag,
        aTagS1AddrQ! < portAAddr,
        aTagS1BWriteQ! < bWriteSram,
      ],
      If(~l0BusyQ, then: [
        aMissAddrQ < (usePipelinedL0Tag ? aTagS1AddrQ! : portAAddr),
      ]),
      for (var i = 0; i < l0Lines; i++)
        If(l0RefillFire & refillL0Idx.eq(Const(i, width: l0LineAw)), then: [
          l0Tag[i] < refillL0Tag,
        ]),
    ]);

    Sequential(clk, reset: reset, resetValues: {
      phaseQ: Const(0, width: 2),
      sramClkQ: Const(0, width: 1),
      ctrlStQ: Const(_stIdle, width: 2),
      ownerQ: Const(_ownerARefill, width: 2),
      bDoneQ: Const(0, width: 1),
      l0BusyQ: Const(0, width: 1),
      aMissReplayQ: Const(0, width: 1),
      if (usePipelinedL0Tag) aTagS1ValidQ!: Const(0, width: 1),
      sramAddrQ: Const(0, width: addrWidth),
      sramWdataQ: Const(0, width: dataWidth),
      sramWeQ: Const(0, width: 1),
      sramEnQ: Const(0, width: 1),
      bRdataQ: Const(0, width: dataWidth),
      for (final v in l0Valid) v: Const(0, width: 1),
    }, [
      // Synchronous clock divider
      phaseQ < nextPhase,
      sramClkQ < phaseQ.gte(Const(risePhase, width: 2)),

      // Default clear 1-cycle Port B completion pulse & Port A replay pulse
      bDoneQ < 0,
      if (usePipelinedL0Tag)
        aTagS1ValidQ! < (portAEn & (~portAFlushIn) & (~l0BusyQ) & (~aNewMiss)),
      aMissReplayQ < aNewMiss,
      If(l0RefillFire, then: [
        l0BusyQ < 0,
      ], orElse: [
        If(aNewMiss, then: [
          l0BusyQ < 1,
        ]),
      ]),

      // Coherent L0 valid maintenance (Port B write invalidation wins!)
      for (var i = 0; i < l0Lines; i++)
        If(bWriteSram & bL0Idx.eq(Const(i, width: l0LineAw)), then: [
          l0Valid[i] < 0,
        ], orElse: [
          If(l0RefillFire & refillL0Idx.eq(Const(i, width: l0LineAw)), then: [
            l0Valid[i] < 1,
          ]),
        ]),

      // Multi-cycle SRAM transaction FSM
      Case(ctrlStQ, [
        CaseItem(Const(_stIdle, width: 2), [
          If(atLaunchPhase, then: [
            If(portBReq, then: [
              sramAddrQ < portBAddr,
              sramWdataQ < portBWdata,
              sramWeQ < portBWe,
              sramEnQ < 1,
              ownerQ <
                  mux(
                    portBWe,
                    Const(_ownerBWrite, width: 2),
                    Const(_ownerBRead, width: 2),
                  ),
              ctrlStQ < Const(_stWaitRise, width: 2),
            ], orElse: [
              If(l0BusyQ, then: [
                sramAddrQ < aMissAddrQ,
                sramWeQ < 0,
                sramEnQ < 1,
                ownerQ < Const(_ownerARefill, width: 2),
                ctrlStQ < Const(_stWaitRise, width: 2),
              ], orElse: [
                sramEnQ < 0,
                sramWeQ < 0,
              ]),
            ]),
          ]),
        ]),

        CaseItem(Const(_stWaitRise, width: 2), [
          If(atRisePhase, then: [
            If(isBWriteOwner, then: [
              ctrlStQ < Const(_stWaitWriteHold, width: 2),
            ], orElse: [
              ctrlStQ < Const(_stWaitReadCap, width: 2),
            ]),
          ]),
        ]),

        CaseItem(Const(_stWaitWriteHold, width: 2), [
          If(atLaunchPhase, then: [
            sramEnQ < 0,
            sramWeQ < 0,
            bDoneQ < 1,
            ctrlStQ < Const(_stIdle, width: 2),
          ]),
        ]),

        CaseItem(Const(_stWaitReadCap, width: 2), [
          If(atLaunchPhase, then: [
            sramEnQ < 0,
            sramWeQ < 0,
          ]),
          If(atRisePhase, then: [
            If(isBReadOwner, then: [
              bRdataQ < bankBRdata,
              bDoneQ < 1,
            ]),
            ctrlStQ < Const(_stIdle, width: 2),
          ]),
        ]),
      ]),
    ]);

    portARdataOut <= (readLatency == 2 ? aRdataQ2! : aRdataQ1!);
    portBRdataOut <= bRdataQ;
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
  Logic? get portBStall => output('port_b_stall');

  @override
  Logic? get portAReplay => output('port_a_replay');

  @override
  Logic? get portAReplayAddr => output('port_a_replay_addr');
}
