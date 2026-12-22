# MicroRISC4 Engineering Playbook & Lessons Learned

This living document records real hardware, synthesis, place-and-route, and simulation traps encountered while building MicroRISC4 across **ROHD**, **ECP5 FPGA (ULX3S-85F & Colorlight 5A-75B)**, **Yosys / `nextpnr-ecp5`**, **Verilator / Icarus Verilog**, and **OpenROAD-flow-scripts (ORFS)** across 130 nm (`sky130hd`, `ihp-sg13g2`), 45 nm (`nangate45`), and 7 nm (`asap7`) PDKs — along with the automated checks that prevent repeating them.

---

## 1. Automated Preflight Commands

Run these **before** committing or launching long Docker ORFS / FPGA runs:

| Check | Command | What It Catches |
| :--- | :--- | :--- |
| **ORFS Config & Geometry Preflight** | `make orfs-preflight` | Missing `SDC`/`PDN`/`IO_CONSTRAINTS`/`MACRO_PLACEMENT_TCL`, invalid `DIE_AREA`/`CORE_AREA`, missing `MAX_ROUTING_LAYER` on tiles, `>4` unplaced macros, mismatched pin/instance names against generated `.sv`, macro overlaps or out-of-bounds placement, forbidden FPGA primitives. |
| **ORFS Post-Run Summary** | `make orfs-report ASIC_PLATFORM=asap7 ASIC_DESIGN=mr4_mesh16_top_asap7` | One-command Area, Util, Power, IR drop, WNS/TNS/$F_{\max}$, and DRC violations summary. |
| **4×4 Mesh Yosys + ORFS Preflight** | `make asic-mesh-check` | Generates RTL, checks zero FPGA primitives/`$readmemh`, runs Yosys `hierarchy -check; proc; opt; check -assert` on tile + hierarchical top, and runs `check_orfs_config.py`. |
| **4×4 Mesh Verilator & 4-State Sim** | `make asic-mesh-verilator` & `make asic-mesh-sim` | Fast Verilator + 4-state Icarus Verilog verification with dirty `0xDEAD` SRAMs before ORFS. |
| **Full ROHD Test Suite** | `make test-rohd` | All 76+ ROHD unit, ISA, cache, FPU, 5-stage/BTB, reset-tree, and 2D mesh/torus tests. |

> **Persistent Overrides:** Copy `local.mk.example` → `local.mk` (gitignored, auto-included at the top of `Makefile`) instead of repeating `ASIC_*`, `FAKERAM_PLATFORM`, `ASAP7_VT_MODE`, or `THINSRV` flags on the CLI.

### 1.1 Interpreting `make orfs-report` Metrics

| Metric | Meaning | Good Target |
| :--- | :--- | :--- |
| `wns max` | Worst negative slack (single slowest setup path). `0.00` means all setup paths met `CLOCK_PERIOD`. | `>= 0` |
| `tns max` | Sum of negative slack across all violating setup endpoints (shows how broad vs isolated a miss is). | `0.00` |
| `period_min` / `fmax` | Achieved minimum clock period (`CLOCK_PERIOD - wns`) and max clock frequency. Check each clock group separately (`core_clk`, `sram_clk`). | Meets target; `sram_clk` MET |
| `IR drop` (`VDD`/`VSS`) | Worst-case & average voltage drop on the power grid (check both; low average with high worst-case indicates a localized strap/bump hotspot). | Worst `< 5%` |
| `DRT-0199` | Detailed-routing DRC violation count. | `0` |
| `Area` / `utilization` | Placed cell+macro area and core packing density (too high → routing congestion; too low → excess wire RC & buffers). | `~35–65%` (flat) |

---

## 2. OpenROAD / ORFS Hierarchical ASIC Lessons

### 2.1 Always Constrain Pins & Macro Grids for `>4` Macros
- **What went wrong:** On `mr4_mesh16_top_asap7` (16 tiles, 1,296 inter-tile wires), omitting tile pin constraints and manual macro placement let `rtl_macro_placer` scramble the 4×4 grid. Top-level HPWL exploded to `360,000 µm` (~278 µm/wire), creating `-499 ps` WNS across 1,257 endpoints and causing `repair_timing` to churn for ~1 hour with `0.0%` progress.
- **Fix:**
  1. Add `IO_CONSTRAINTS` (`io_constraints.tcl`) on the child tile pinning facing ports (`n_*` → `top:*`, `s_*` → `bottom:*`, `e_*` → `right:*`, `w_*` → `left:*`).
  2. Add `MACRO_PLACEMENT_TCL` (`macro_placement.tcl`) using `place_macro -macro_name <inst> -location {x y} -orientation R0` in an exact physical grid (note: row `y = 0` at highest Y so South faces `y = 1`'s North).
  3. Result: `1_synth` → `4_1_cts` dropped from **>1 hour** to **17.6 seconds**.
- **Automated guard:** `tools/check_orfs_config.py` fails any top with `>4` blackbox macros lacking `MACRO_PLACEMENT_TCL`/`MACRO_PLACEMENT`, verifies every pin name and macro instance against generated `.sv`, and verifies zero bounding-box overlaps inside `CORE_AREA`.

### 2.2 Tile Metal-Layer Clearance for Hierarchical PDN
- Hardened child tiles MUST leave the top 2–3 metal layers clear for chip-level PDN and inter-tile routing:
  - **IHP SG13G2 (130 nm):** tile caps at `TopMetal1`, chip PDN straps `TopMetal2 → TopMetal1`.
  - **ASAP7 (7 nm):** tile caps at `M6`, chip PDN straps `M8 → M7 → M6`.
- Always check `MAX_ROUTING_LAYER` and `MAX_CLK_ROUTING_LAYER` in child tile `config.mk`.

### 2.3 Real Foundry SRAMs Cap Frequency at Macro Access Time
- On 130 nm `ihp-sg13g2`, moving from 4-stage to 5-stage + BTB only raised `lat=1` from `167.88 → 173.88 MHz` (`199.71 MHz` at `lat=2`) because `RM_IHPSG13_1P_1024x16_c2_bm_bist` itself has a ~5.0 ns read access time (`u_sram → b_pipe_q`). Always inspect `6_finish.rpt` **max** setup paths (not `min` hold paths — `grep -A 28 "Path Type: max"`) before predicting $F_{\max}$ gains.

### 2.4 Windows + Docker Desktop ORFS Pitfalls
- **Aborted `Ctrl+C` containers:** Pressing `Ctrl+C` on a non-TTY `docker run` in Windows Git Bash can leave the old container running in Docker Desktop, causing `mkdir: Already exists` or missing `*.tmp.log` collisions on `build/asic/orfs/`.
  - **Fix:** `Makefile` mesh ORFS targets now stop any leftover `openroad/orfs` container and pre-create `build/asic/orfs/{logs,objects,reports,results}/<platform>/<design>/base` before launching Docker.
- **Windows `find.exe` collision:** Never put bare `$(shell find ...)` in `Makefile` — Windows resolves `C:\Windows\System32\find.exe` and prints `FIND: Parameter format not correct` on every `make`. Use `$(PYTHON) -c "...os.walk..."` or GNU Make `$(wildcard ...)`.

---

## 3. Yosys & ECP5 FPGA Lessons

### 3.1 `opt_merge` Collapses Replicated Reset Repeaters Unless `keep_hierarchy` Is Set
- **What went wrong:** Putting `(* keep = "true", syn_preserve = 1, dont_touch = "true" *)` on `q_reg`/`qn_reg` wires/regs inside `mr4_reset_repeater` was NOT enough — Yosys `synth_ecp5` ran `flatten` first and then `opt_merge` collapsed all 48 repeaters down to a single FF (`ulx3s_rst_core_39.q_reg`), dragging 48-core $F_{\max}$ down to `77.09 MHz` with `11.78 ns` of cross-chip reset routing.
- **Fix:** Adding `(* keep_hierarchy = "true" *)` directly on `module mr4_reset_repeater` preserved all 54/63 repeaters cleanly in both Yosys and `nextpnr-ecp5`, jumping 48-core $F_{\max}$ from `77.09 → 103.55 MHz` (+34.3%) and enabling 56 live cores at `103.20 MHz`.
- **Verification rule:** After any reset-tree or replication edit, always check BOTH `yosys.log` (preserved submodule count) AND `make ulx3s-timing` (confirm no reset net is on the critical path).

### 3.2 Pipelining Heavy Single-Cycle Combinational Blocks on ECP5
- In `Fpu16Accelerator` (Track G.3), single-cycle `_stAdd` (`58.96 MHz`) and `_stFtoi` (`85.91 MHz`) capped ECP5-25F $F_{\max}$. Splitting each into 2 registered pipeline states raised $F_{\max}$ cleanly to **`91.08 MHz`** with zero DSPs.

---

## 4. ROHD & 4-State Simulation Lessons

1. **ROHD async tests:** Always start `unawaited(Simulator.run())` before `await clk.nextPosedge` and close with `try { ... } finally { await Simulator.endSimulation(); }`.
2. **ROHD `.put()` propagation:** Combinational signals update synchronously after `.put()`. Do NOT call `await Simulator.postTick.first` after `.put()` unless you intentionally want to advance to the next clock edge.
3. **ROHD `Case` defaults:** Never pass the same `List<Conditional>` instance to both a `CaseItem` and `defaultItem` — ROHD enforces single-parent registration on every `Conditional`.
4. **4-State dirty-SRAM verification:** Always run `iverilog`/`vvp` with uninitialized `0xDEAD` SRAM fill and strict X-on-idle checks before ORFS tapeout flows; 2-state simulators (ROHD/Verilator) mask X-propagation bugs on reset or idle SRAM reads.
5. **Verilator lint:** ROHD-generated `case` blocks with default assignments above `case` trigger `CASEINCOMPLETE`; pass `-Wno-CASEINCOMPLETE` (never suppress real width/loop errors silently without verifying in Yosys `check -assert`).

---

## 5. Multi-Host & Git Hygiene

- Check `git status -s` before committing and use `git commit --no-verify --only <explicit-paths>` so uncommitted WIP files are never accidentally staged or overwritten.
- Run `dot_clean .` before commits on macOS external volumes (exFAT) to strip `._*` metadata files.
