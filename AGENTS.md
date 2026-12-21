# Project Rules & Commands

- **Working Directory:** Always run commands from the repo root (`MicroRISC4`).
- **Task Tracking (Token Hygiene):**
  - Read ONLY `Documentation/ACTIVE.md` for current task state and scope.
  - Never read `Documentation/ROADMAP.md` or `Documentation/Archived/*` unless explicitly instructed.
  - Keep `Documentation/ACTIVE.md` under ~80 lines and scoped to one active step.
  - On step completion, append a 2-3 line summary (step ID, commit hash, key result/metric) to `Documentation/Archived/Roadmap_Phase<N>_Log.md`; never paste raw terminal logs or full reports.
- **Build & Test Priority:**
  1. Use root **`Makefile`** targets first (overrides go in git-ignored `local.mk`, copied from `local.mk.example`).
  2. Use **`./mbuild`** for standalone `.a4`/`.asm` builds instead of calling `tools/act4c.py`, `tools/mr4asm.py`, or `tools/mr4sim.py` directly.
- **Key Commands:**
  - **ROHD / Hardware:** `make analyze`, `make test-rohd`
  - **ACT4 Compiler:** `make test-act4c`, `make test-act4c-opt`, `make test-act4-v3`, `make test-stdlib`
  - **Mr OS & Apps:** `make os-build sd-img`, `make sim-os`, `make test-os`, `make test-thinsrv`, `make test-eth`
  - **ASIC / FPGA Preflight:** `make orfs-preflight`, `make asic-mesh-check`, `make asic-mesh-sim`
  - **Standalone Build:** `./mbuild -v --org 0x0400 --nopreamble --format sparsebin -o build/os/app.prg mr4src/act4/apps/app.a4`
- **No Magic Numbers:** Always use named manifest constants (`const u16`/`enum` in ACT4, `.define` in `.asm`/`.inc`, `static const int` in Dart/ROHD, `localparam`/`parameter` in SV/Verilog, `UPPER_SNAKE_CASE` in Python/Shell).
- **ROHD Rules:** RTL is strictly Dart/Intel ROHD (`hdl/mr4/`). Use `Logic` types, parameterize via `CpuConfig`, never share a `List<Conditional>` across `CaseItem`/`defaultItem`, and annotate replicated modules with `(* keep_hierarchy = "true" *)`. In async tests, start `unawaited(Simulator.run())` before `await clk.nextPosedge` and close with `finally { await Simulator.endSimulation(); }`.
- **Workflow Hygiene:** Read target files before editing. Run `dot_clean .` before commits on macOS external volumes, check `git status -s`, and commit explicit paths only.

# Architecture & Specs

Read the relevant section before changing hardware, compiler, assembler, or OS interfaces:

- **Guardrails & Manifest Constants:** `Documentation/SPEC.md` §1 (16-bit word-addressed, dual-slot packing, word-aligned `PUSH8`/`LINK`/`TRAP`, indirect-only branches, ACT4 unsigned-only + non-recursive static locals)
- **CPU Registers & Opcodes:** `Documentation/SPEC.md` §2 (`Documentation/microrisc4_spec.md`)
- **Memory Map & NoC MMIO:** `Documentation/SPEC.md` §3 (`0x000A`/`0x000B` are sim-only; hardware multi-core IPC uses Lean Ring NoC at `0x0020`–`0x002A`)
- **ACT4 EBNF Grammar:** `Documentation/SPEC.md` §4 (`Documentation/act4_language_compiler_reference_manual.md`)
- **ACT4, Assembly & Mr OS Rules:** `Documentation/SPEC.md` §5 (`Documentation/microrisc4_assembler_reference_manual.md`, `Documentation/mr4os_guide.md`)
- **Build Workflow (`./mbuild`, `Makefile`, `local.mk`):** `Documentation/SPEC.md` §6
- **ROHD Conventions:** `Documentation/SPEC.md` §7 (`Documentation/Engineering_Playbook.md`)
