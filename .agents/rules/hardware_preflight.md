---
trigger: always_on
---

# MicroRISC4 Engineering & Hardware Preflight Rules

Before pushing any HDL, FPGA, ASIC/ORFS, or toolchain change, enforce these lessons learned (see `Documentation/Engineering_Playbook.md` for full details):

1. **ORFS / Hierarchical ASIC Preflight (Mandatory before asking user to run Docker):**
   - Always run `make orfs-preflight` (`python3 tools/check_orfs_config.py`) after generating or editing any `asic/*/config.mk`, `io_constraints.tcl`, `macro_placement.tcl`, or `pdn_*.tcl`.
   - Any hierarchical chip with **>4 blackbox macros** MUST include both:
     - `IO_CONSTRAINTS` on the child tile pinning facing bus ports to their cardinal edges (`top:*`, `bottom:*`, `right:*`, `left:*`), and
     - `MACRO_PLACEMENT_TCL` on the top chip placing tiles in an explicit non-overlapping grid inside `CORE_AREA`.
     Never rely on unconstrained `rtl_macro_placer` for 8–64 macro grids (it scrambles wires and causes hour-long `repair_timing` churn).
   - Hardened child tile macros MUST cap `MAX_ROUTING_LAYER` / `MAX_CLK_ROUTING_LAYER` below the top-level PDN layers (e.g., `M6` on ASAP7, `TopMetal1` on IHP SG13G2).
   - For divided/generated SRAM clocks (`create_generated_clock` in `constraint.sdc`), ALWAYS attach the generated clock directly to the sequential divider FF's output pin (`[get_pins -quiet {*sram_clk_q*/Q *sram_clk_q*/QN}]`) with **ZERO `set_dont_touch`** (never `dont_touch` on the FF cell → `CTS-0137`, never `dont_touch` on the net → `ODB-0372` in `repair_clock_inverters` on ASAP7 `DFFHQN`, never on a combinational buffer pin → `STA-0565`, and never on the macro input pin → `RSZ-2006`/`ORD-2057`).
   - Always run Yosys structural check (`*-check`) AND 4-state simulation (`iverilog`/`vvp` with dirty `0xDEAD` SRAM models) before requesting a Docker ORFS run.

2. **Yosys & ECP5 FPGA Rules:**
   - Never rely on `(* keep = "true" *)` on wires/regs alone to prevent Yosys `flatten` + `opt_merge` from deduplicating replicated FFs (such as per-core reset repeaters). Put `(* keep_hierarchy = "true" *)` on the repeater module and verify preserved instance counts in `build/*/yosys.log` + confirm the reset net is off the critical path in `nextpnr.log`.
   - Always verify zero FPGA primitives (`EHXPLLL`, `ODDRX1F`, `ram_style`, `syn_useioff`, `$readmemh`) in ASIC SystemVerilog.
   - Always report exact `LUT4`, `TRELLIS_FF`, `DPR16X4`, `DP16KD`, `IOLOGIC`, and `nextpnr-ecp5` $F_{\max}$ on every FPGA build. Never program a live FPGA board directly.

3. **ROHD & Simulation Pitfalls:**
   - Tests using `await clk.nextPosedge` MUST launch `unawaited(Simulator.run())` and wrap assertions in `try { ... } finally { await Simulator.endSimulation(); }`.
   - Never call `await Simulator.postTick.first` after `.put()` expecting only combinational propagation — it advances to the next simulator tick/clock edge. Combinational updates after `.put()` are synchronous in ROHD.
   - In ROHD `Case(..., defaultItem: ...)`, never reuse the same `List<Conditional>` object already passed to a `CaseItem`; construct fresh conditionals.

4. **Windows/Docker & Git Hygiene:**
   - Never use bare `$(shell find ...)` in `Makefile` (Windows Git Bash hits `C:\Windows\System32\find.exe`). Use Python `os.walk` or GNU Make `$(wildcard ...)`.
   - Pre-create `build/asic/orfs/{logs,objects,reports,results}/<platform>/<design>/base` and stop stale `openroad/orfs` containers in Docker targets so aborted Windows runs don't collide on files.
   - If a Windows Docker command fails with `failed to connect to the docker API at npipe:////./pipe/dockerDesktopLinuxEngine`, remind the user they can start Docker Desktop directly from the command line with `docker desktop start`.
   - Never modify or stage the user's uncommitted WIP files; always run `dot_clean .` and commit explicitly with `git commit --no-verify --only <paths>`.
