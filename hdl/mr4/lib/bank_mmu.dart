// ==============================================================================
// FILE: hdl/mr4/lib/bank_mmu.dart
// Phase 8 Track 8.2: 4 x 16K-Word Bank Switching / Simple MMU (CPU_CAPS2.b2)
//
// MMIO (0x0060-0x0063):
//   BANK_SEL0 @ 0x0060 -> Window 0 (0x0000-0x3FFF), reset 0
//   BANK_SEL1 @ 0x0061 -> Window 1 (0x4000-0x7FFF), reset 1
//   BANK_SEL2 @ 0x0062 -> Window 2 (0x8000-0xBFFF), reset 2
//   BANK_SEL3 @ 0x0063 -> Window 3 (0xC000-0xFFFF), reset 3
//
// Always pinned (unbanked / identity-mapped):
//   - Low MMIO & trap table (0x0000-0x01FF)
//   - Pinned Memory Conveyor window ([conveyorBase .. 0xFFFF]) when enabled
// ==============================================================================

import 'package:rohd/rohd.dart';
import 'constants.dart';

class BankMmu extends Module {
  final int bankCount;
  final int bankBits;
  final bool pinConveyor;
  final int conveyorBase;

  Logic get rdata => output('rdata');
  Logic get match => output('match');
  Logic get physAddr => output('phys_addr');
  Logic get activeBank => output('active_bank');
  Logic get isPinned => output('is_pinned');

  BankMmu({
    required Logic clk,
    required Logic rstN,
    required Logic portBAddr,
    required Logic portBWdata,
    required Logic portBWe,
    required Logic portBEn,
    required Logic xlateAddr,
    this.bankCount = MicroRISC4Constants.defaultBankCount,
    this.pinConveyor = false,
    this.conveyorBase = 0xFC00,
    super.name = 'bank_mmu',
  })  : assert(bankCount >= 4 && (bankCount & (bankCount - 1)) == 0),
        bankBits = (bankCount - 1).bitLength {
    clk = addInput('clk', clk);
    rstN = addInput('rst_n', rstN);
    portBAddr = addInput('port_b_addr', portBAddr, width: 16);
    portBWdata = addInput('port_b_wdata', portBWdata, width: 16);
    portBWe = addInput('port_b_we', portBWe);
    portBEn = addInput('port_b_en', portBEn);
    xlateAddr = addInput('xlate_addr', xlateAddr, width: 16);

    final rdataOut = addOutput('rdata', width: 16);
    final matchOut = addOutput('match');
    final physAddrOut = addOutput('phys_addr', width: bankBits + 14);
    final activeBankOut = addOutput('active_bank', width: bankBits);
    final isPinnedOut = addOutput('is_pinned');

    final isMatch = portBAddr
        .slice(15, 2)
        .eq(Const(MicroRISC4Constants.addrBankSel0 >> 2, width: 14));
    final off = portBAddr.slice(1, 0);
    final wr = portBEn & portBWe & isMatch;
    final resetActive = ~rstN;

    final bankRegs = List.generate(
      4,
      (i) => Logic(name: 'bank_sel_$i', width: bankBits),
    );

    Sequential(
      clk,
      reset: resetActive,
      resetValues: {
        for (var i = 0; i < 4; i++) bankRegs[i]: Const(i, width: bankBits),
      },
      [
        for (var i = 0; i < 4; i++)
          If(wr & off.eq(Const(i, width: 2)), then: [
            bankRegs[i] < portBWdata.slice(bankBits - 1, 0),
          ]),
      ],
    );

    rdataOut <= mux(
      off.eq(Const(0, width: 2)),
      bankRegs[0].zeroExtend(16),
      mux(
        off.eq(Const(1, width: 2)),
        bankRegs[1].zeroExtend(16),
        mux(
          off.eq(Const(2, width: 2)),
          bankRegs[2].zeroExtend(16),
          bankRegs[3].zeroExtend(16),
        ),
      ),
    );
    matchOut <= isMatch;

    // Address translation with always-pinned low MMIO/traps & conveyor window
    final winSel = xlateAddr.slice(15, 14);
    final selectedBank = mux(
      winSel.eq(Const(0, width: 2)),
      bankRegs[0],
      mux(
        winSel.eq(Const(1, width: 2)),
        bankRegs[1],
        mux(
          winSel.eq(Const(2, width: 2)),
          bankRegs[2],
          bankRegs[3],
        ),
      ),
    );

    final lowPinned = xlateAddr.lt(Const(0x0200, width: 16));
    final convPinned = pinConveyor
        ? xlateAddr.gte(Const(conveyorBase & 0xFFFF, width: 16))
        : Const(0, width: 1);
    final pinned = lowPinned | convPinned;
    final effBank = mux(
      pinned,
      winSel.zeroExtend(bankBits),
      selectedBank,
    );

    isPinnedOut <= pinned;
    activeBankOut <= effBank;
    physAddrOut <= [effBank, xlateAddr.slice(13, 0)].concat();
  }
}
