// ==============================================================================
// FILE: hdl/mr4/lib/clock_gate.dart
// Glitch-Free Integrated Clock Gate (ICG) Helper for Opt-In Low-Power / Sleep
//
// Samples enable on the falling edge of clk (~clk) and ANDs with clk so the
// gated clock output is strictly glitch-free during the high phase in ROHD
// simulation, Icarus/Verilator, Yosys/ECP5, and ASIC flows.
// ==============================================================================

import 'package:rohd/rohd.dart';

class ClockGate extends Module {
  Logic get gclk => output('gclk');

  ClockGate({
    required Logic clk,
    required Logic en,
    super.name = 'clock_gate',
  }) {
    final clkIn = addInput('clk', clk);
    final enIn = addInput('en', en);
    final gclkOut = addOutput('gclk');

    final enLat = Logic(name: 'en_lat');
    Sequential(
      ~clkIn,
      [
        enLat < enIn,
      ],
    );

    gclkOut <= clkIn & enLat;
  }
}
