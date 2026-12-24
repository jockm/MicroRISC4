# MicroRISC4 & ACT4 Agent Specification (`SPEC.md`)

> **LLM Agent Directive:** This is the single source of truth for the **MicroRISC4** processor, **ACT4** language (`act4c.py`), **MicroRISC4 Assembler** (`mr4asm.py`), **Mr OS**, and **Intel ROHD** hardware modules. **Rely strictly on the explicit rules below—do not assume C, byte-addressed, stack-frame, or Verilog-first priors.**

## 1. Anti-Prior Guardrails (Read First)

1. **Word-Addressed Memory:** Every address points to a **16-bit word** (`0x0000`–`0xFFFF` = 64K words / 128 KB). PC, pointers, `.org`, and `sizeof()` are strictly in **words**, never bytes.
2. **Dual-Slot Packing:** Each 16-bit instruction word holds two 8-bit slots: **Slot 0 = bits `[7:0]`** (executed first), **Slot 1 = bits `[15:8]`** (executed second).
3. **Word-Aligned Instructions:** `PUSH8`, `LINK`, and `TRAP` **must** start in Slot 0. If in Slot 1, `mr4asm.py` auto-inserts `NOP` (`0x00`) in Slot 1 of the previous word.
4. **No Flags / Indirect Branches Only:** There are no Carry/Zero/Overflow flags. Branches are strictly register-indirect (`JMP.Z Rr, Rl`, `JMP.M Rr, Rl`, `JMP Rr`).
5. **No Byte Type or Signed Int in ACT4:** ACT4 only has `u16` (unsigned 16-bit), `f16` (IEEE-754 binary16), `fp4`/`fp4x4` (OCP MXFP4 E2M1), `fp8`/`fp8x2` (OCP E4M3FN/E5M2), `bf16` (Brain Float16), `chan`, and `void`. Strings are packed 2 bytes/word (little-endian: even index = low byte `[7:0]`, odd index = high byte `[15:8]`).
6. **Action!-Style Static Locals (Non-Recursive):** ACT4 functions allocate parameters and local variables as **static `.word` cells in RAM**, never stack frames. Do **not** recurse, and do **not** call `fiber_yield()` inside a shared helper with locals.
7. **ROHD Only for RTL:** Hardware development is strictly **Dart / Intel ROHD** (`hdl/rohd/` / `hdl/mr4/`). Do not write hand-coded Verilog modules.
8. **No `0x000A`/`0x000B` FIFOs in Hardware:** `0x000A`/`0x000B` are simulator-only (`mr4sim.py`) FIFOs. In ROHD hardware, they are ordinary RAM; multi-core IPC uses the **Lean Ring NoC MMIO (`0x0020`–`0x002A`)**.

### Manifest Constants Rule (All Languages)
- **No magic numbers or hardcoded constants.** Replace raw literals (addresses, opcodes, bitmasks, offsets, buffer sizes, widths, timeouts, status codes, trap vectors, etc.) with meaningfully named manifest constants using the idiom of the language:
  - **ACT4 (`.a4`):** `const u16 NAME = <expr>;` (or `enum`)
  - **MicroRISC4 Assembly (`.asm` / `.inc`):** `.define NAME <expr>`
  - **ROHD / Dart (`.dart`):** `static const int name = ...;` (centralized in `constants.dart` / `CpuConfig`)
  - **Verilog / SystemVerilog (`.v` / `.sv`):** `localparam` (module-scoped) or `parameter` (configurable)
  - **Python / Shell:** `UPPER_SNAKE_CASE` module-level constants / `readonly` variables
- Only trivial structural literals (`0`, `1`, loop increments, obvious identity values) are exempt unless they represent a domain value (such as a status code, register ID, or flag bit), in which case name them too.

## 2. CPU Architecture & ISA Map

### 2.1 Registers

| Register | Width | Role | Preserved by Callee? |
| :--- | :--- | :--- | :--- |
| `R0` | 16-bit | Link / immediate (`LD R0, imm4`) / branch target / scratch. Clobbered by `LINK` & `TRAP`. | No |
| `R1` | 16-bit | Primary accumulator / expression LHS / function return value. | No |
| `R2` | 16-bit | Secondary operand / expression RHS / scratch. | No |
| `R3` | 16-bit | Index / base pointer / scratch. | No |
| `shadow_r[0..3]` | 4×16-bit | Hardware shadow bank; single-cycle swap via `XCHG Rr`. | Yes (Trap/Context) |

### 2.2 Complete 8-Bit Slot Opcode Map

| Opcode `[7:4]` | Sub `[3:2]` | Mnemonic | Bitform | Semantics |
| :--- | :--- | :--- | :--- | :--- |
| `0x0` | — | `LD Rr, Rl` | `0000rrll` | `Rr = Rl` (`0x00` = `NOP`) |
| `0x1` | — | `LD R0, imm4` | `0001iiii` | `R0 = imm4` (zero-extended `0..15`) |
| `0x2` | — | `LD Rr, (Rl)` | `0010rrll` | `Rr = mem[Rl]` (peek) |
| `0x3` | — | `LD (Rr), Rl` | `0011rrll` | `mem[Rr] = Rl` (poke) |
| `0x4` | — | `LD Rr, (Rl++)` | `0100rrll` | Pop: `Rr = mem[Rl]; Rl = Rl + 1` |
| `0x5` | — | `LD (--Rr), Rl` | `0101rrll` | Push: `Rr = Rr - 1; mem[Rr] = Rl` |
| `0x6` | — | `ADD Rr, Rl` | `0110rrll` | `Rr = Rr + Rl` |
| `0x7` | — | `SUB Rr, Rl` | `0111rrll` | `Rr = Rr - Rl` |
| `0x8` | — | `OR Rr, Rl` | `1000rrll` | `Rr = Rr \| Rl` |
| `0x9` | — | `XOR Rr, Rl` | `1001rrll` | `Rr = Rr ^ Rl` |
| `0xA` | — | `AND Rr, Rl` | `1010rrll` | `Rr = Rr & Rl` (native 1-cycle AND) |
| `0xB` | `0` | `SHIFT.L Rr` | `101100rr` | `Rr = Rr << 1` (logical) |
| `0xB` | `1` | `SHIFT.R Rr` | `101101rr` | `Rr = Rr >> 1` (logical) |
| `0xB` | `2` | `SHIFT.AR Rr` | `101110rr` | `Rr = Rr >>> 1` (arithmetic, preserves `[15]`) |
| `0xB` | `3` | `XCHG Rr` | `101111rr` | Swap `Rr` ↔ `shadow_r[r]` |
| `0xC` | `0` | `ROT.L Rr` | `110000rr` | Rotate left 1 bit |
| `0xC` | `1` | `ROT.R Rr` | `110001rr` | Rotate right 1 bit |
| `0xC` | `2` | `INC Rr` | `110010rr` | `Rr = Rr + 1` |
| `0xC` | `3` | `DEC Rr` | `110011rr` | `Rr = Rr - 1` |
| `0xD` | — | `JMP.Z Rr, Rl` | `1101rrll` | If `Rl == 0` then `PC = Rr` |
| `0xE` | — | `JMP.M Rr, Rl` | `1110rrll` | If `Rl[15] == 1` then `PC = Rr` |
| `0xF` | `0` | `JMP Rr` | `111100rr` | `PC = Rr` |
| `0xF` | `1` | `LINK Rr, R0` | `111101rr` | **Word-aligned.** `R0 = PC + 1; PC = Rr` |
| `0xF` | `2` | `PUSH8 Rr, imm8` | `111110rr` + `imm8` | **Word-aligned.** `Rr = (Rr << 8) \| imm8` |
| `0xF` | `3` | `TRAP Rr, val8` | `111111rr` + `val8` | **Word-aligned.** `R0 = PC + 1; PC = TRAP_BASE + ((Rr & 0xF) << 4)`. `val8` ignored by CPU (read by `worker_stub.asm` for syscall ID). |

*(Note: Optional `ERET` (`0x0F`) returns `PC ← EPC` preserving `R0`–`R3` when `enableCrossTraps`/`enableEpc` is active.)*

## 3. Unified Memory Map (16-Bit Word Addresses)

| Address | Size | Name / Role |
| :--- | :--- | :--- |
| `0x0000`–`0x0003` | 4 w | Scratchpad RAM (`SAVEALL` / `LOADALL`). |
| `0x0004` | 1 w | **RSP** — Return Stack Pointer (Full Descending, default `0xFEFF` / `MEM_WORDS - 0x0101`). |
| `0x0005` | 1 w | **ASP** — Argument Stack Pointer (Full Descending, default `0xFAFF` / `MEM_WORDS - 0x0501`). |
| `0x0006`–`0x0009` | 4 w | ACT4 compiler scratchpad (`_act4_t0`–`_act4_t3`). |
| `0x000A`–`0x000B` | 2 w | **Sim-only** `FIFO_IN` / `FIFO_OUT` (`mr4sim.py`). Ordinary RAM in ROHD hardware. |
| `0x000C` | 1 w | `MAILBOX` (RAM in `CpuCore`; observed by `CacheSubsystemTop` / sim glue for `(coreId << 8) \| trapVec`). |
| `0x000D` | 1 w | **CPUID** (RO hardware `coreId`, or RAM if disabled). |
| `0x000E` | 1 w | **UART_RX** (Read: bit 15 = valid, `[7:0]` = byte; pops RX FIFO). |
| `0x000F` | 1 w | **UART_TX** (Read: `0` = idle; Write: `[7:0]` transmits byte). |
| `0x0010`–`0x0016` | 7 w | Optional **Math Accel** (`A_LO`, `A_HI`, `B_LO`, `B_HI`, `CMD_STAT`, `RES_LO`, `RES_HI`). |
| `0x0018`–`0x001A` | 3 w | Optional **SPI** (`CTRL`, `STAT`, `DATA`). |
| `0x001B`–`0x001D` | 3 w | RO **CPU Info**: `CPU_VER` (`0x0001`), `CPU_CAPS` bitmask, `CPU_CAPS2` (`b0`=Sleep `0x0001`, `b1`=Conveyor `0x0002`, `b2`=Banking `0x0004`). |
| `0x001E` | 1 w | **EPC** (Exception Program Counter; latched on Trap 14/15/`TRAP`). |
| `0x001F` | 1 w | Optional **PWR_CTRL** (`enableSleep`, `CPU_CAPS2.b0`; idle clock-gating & wake source control). |
| `0x0020`–`0x002A` | 11 w | Optional **Lean Ring NoC**: `0x0020` `TX_DATA` (W), `0x0021` `DST_CORE` (R/W), `0x0022` `RX_DATA` (R), `0x0023` `STAT` (R), `0x0024` `RX_TRYR` (R), `0x0025` `MBOX_SEND` (W, fires Trap 14), `0x0026` `MBOX_DATA` (R), `0x0027` `MBOX_SRC` (R), `0x002A` `INFO` (R: `{fifoDepth, numCores}`). |
| `0x002C`–`0x002F` | 4 w | Optional **Memory Conveyor** (`enableConveyor`, `CPU_CAPS2.b1`): `CONV_CTRL`, `CONV_STAT`, `CONV_BASE`, `CONV_EPOCH` (pinned `0xFC00`–`0xFFFF`). |
| `0x0030`–`0x0034` | 5 w | Optional **IEEE-754 binary16 FPU** (`--hw-fpu`). |
| `0x0038`–`0x003C` | 5 w | Optional **OCP MXFP4 Accelerator** (`--hw-fp4`, `CPU_CAPS.b11`). |
| `0x0048`–`0x004F` | 8 w | Optional **Ethernet MAC + MDIO** (`CPU_CAPS.b13`): `CTRL_STAT`, `RX_LEN`, `DATA`, `TX_LEN`, `MAC0..2`, `MDIO`. |
| `0x0050`–`0x0054` | 5 w | Optional **OCP FP8x2 Accelerator** (`--hw-fp8`, `CPU_CAPS.b14`, `E4M3FN`/`E5M2`). |
| `0x0058`–`0x005C` | 5 w | Optional **BF16 Accelerator** (`--hw-bf16`, `CPU_CAPS.b15`, IEEE RNE). |
| `0x0060`–`0x0063` | 4 w | Optional **Bank Switching MMU** (`enableBanking`, `CPU_CAPS2.b2`): `BANK_SEL0..3` (`4 × 16K` windows; reset `0,1,2,3`; low MMIO `0x0000`–`0x01FF` & conveyor `0xFC00`–`0xFFFF` always pinned). |
| `0x0100`–`0x01FF` | 256 w | **Direct Stride Vector Table**: 16 slots × 16 words (`PC = 0x0100 + (vec << 4)`). Trap 0 = Reset (≤ 16 words!). Trap 14 = NoC MBOX. Trap 15 = Slot-1 align fault. |
| `0x0200`–`TOP` | var | Application code, strings, static data (`--org 0x0200` default; Mr OS userland `.PRG` uses `--org 0x0400 --nopreamble`). |

## 4. ACT4 Grammar (EBNF)

```ebnf
program       ::= { import_stmt | const_decl | enum_decl | type_def | var_decl | func_ptr_decl | func_def } ;

import_stmt   ::= "import" [ "[" [ "!" ] cond_expr "]" ] STR_LIT ";" ;
const_decl    ::= "const" type_name IDENT "=" const_expr ";" ;
enum_decl     ::= "enum" [ IDENT ] "{" enum_item { "," enum_item } [ "," ] "}" ";" ;
enum_item     ::= IDENT [ "=" const_expr ] ;

type_def      ::= "type" IDENT "=" type_name ";"
                | "type" IDENT "{" { field_decl } "}" ";" ;
field_decl    ::= type_name [ "*" ] IDENT [ "[" const_expr "]" ] ";" ;

type_name     ::= "u16" | "f16" | "fp4" | "fp4x4" | "fp8" | "fp8x2" | "bf16" | "chan" | "void" | [ "type" ] IDENT ;
var_decl      ::= [ "const" ] type_name [ "*" ] IDENT
                  [ "[" [ const_expr ] "]" ]
                  [ "@" const_expr | "=" initializer ] ";" ;
initializer   ::= expr | "{" expr { "," expr } [ "," ] "}" ;

func_ptr_decl ::= "func" "(" [ type_list ] ")" ":" type_name "*" IDENT ";" ;
type_list     ::= type_name { "," type_name } ;

func_def      ::= type_name [ "*" ] IDENT "(" [ param_list ] ")"
                  [ "@" "trap" "(" const_expr ")" ] block ;
param_list    ::= "void" | param { "," param } ;
param         ::= type_name [ "*" ] IDENT [ "[" "]" ] ;

block         ::= "{" { stmt } "}" ;
stmt          ::= block
                | var_decl
                | "if" "(" expr ")" block [ "else" ( "if" "(" expr ")" block | block ) ]
                | "while" "(" expr ")" block
                | "for" "(" [ assign_or_decl ] ";" [ expr ] ";" [ step_expr ] ")" block
                | "switch" "(" expr ")" "{" { case_clause } [ default_clause ] "}"
                | "return" [ expr ] ";"
                | "break" ";"
                | "continue" ";"
                | "trap" "(" expr [ "," const_expr ] ")" ";"
                | "asm" "{" RAW_ASM_LINES "}"
                | assign_stmt ";"
                | inc_dec_stmt ";"
                | expr ";" ;

case_clause   ::= "case" const_expr { "," const_expr } ":" { stmt } ;
default_clause::= "default" ":" { stmt } ;
assign_stmt   ::= lvalue ( "=" | "+=" | "-=" | "*=" | "/=" | "%=" | "&=" | "|=" | "^=" | "<<=" | ">>=" ) expr ;
inc_dec_stmt  ::= ( "++" | "--" ) lvalue | lvalue ( "++" | "--" ) ;

expr          ::= log_or ;
log_or        ::= log_and { "||" log_and } ;
log_and       ::= bit_or { "&&" bit_or } ;
bit_or        ::= bit_xor { "|" bit_xor } ;
bit_xor       ::= bit_and { "^" bit_and } ;
bit_and       ::= equality { "&" equality } ;
equality      ::= relational { ( "==" | "!=" ) relational } ;
relational    ::= shift { ( "<" | "<=" | ">" | ">=" ) shift } ;
shift         ::= additive { ( "<<" | ">>" ) additive } ;
additive      ::= term { ( "+" | "-" ) term } ;
term          ::= unary { ( "*" | "/" | "%" ) unary } ;
unary         ::= ( "+" | "-" | "~" | "!" | "&" | "*" | "++" | "--" ) unary | postfix ;
postfix       ::= primary { "[" expr "]" | "." IDENT | "->" IDENT | "(" [ arg_list ] ")" | "++" | "--" } ;
primary       ::= INT_LIT | FLOAT_LIT | CHAR_LIT | STR_LIT | "true" | "false" | IDENT
                | "sizeof" "(" ( type_name | expr ) ")"
                | "getbyte" "(" expr "," expr ")"
                | "setbyte" "(" expr "," expr "," expr ")"
                | "(" expr ")" ;
```

**Grammar Notes:**
* Only **one variable per declaration** (no `u16 a, b;`).
* Curly braces `{ ... }` and condition parentheses `( ... )` are **mandatory**.
* `switch` is **non-fallthrough** by default; use `continue;` for explicit fallthrough and `break;` for early exit.
* Comments are strictly `// ...` (emitted as `; // ...` in `.asm`).
* `@ trap(N)` requires `void name(void) @ trap(N)` with compile-time constant `N` (`0..15`).
* Structs cannot be copied by value (`p1 = p2;` is forbidden); pass/copy via pointers.

## 5. ACT4 & Assembly Coding Conventions

### 5.1 ACT4 Idioms & Performance Rules
* **Prefer `== 0` / `!= 0` and down-counting loops:** Zero tests are 1-instruction branches; `<`, `<=`, `>`, `>=` invoke `M4R_LIB.asm` helpers (`_CMP_LT`, etc.) (~15–25 cycles).
* **Avoid `*`, `/`, `%` in tight loops:** Unless `--hw-math` is enabled, `*` takes ~60–90 cycles and `/`, `%` take ~90–150 cycles via `ASP`. Use `<<`, `>>`, `&` for powers of 2.
* **Walk pointers instead of indexing:** `*ptr++` avoids recomputing `base + i` each iteration.
* **Function Pointers:** Arguments pass via global slots `_act4_arg0`..`_act4_arg7`.
* **Direct Calls:** Caller stores args into `_callee_param`, executes `RCALL callee` (`LOAD16 R0, _callee; LINK R0, R0`). Callee saves `R0` with `RPUSH R0`, returns value in `R1`, exits with `RRET`.
* **Trap Handlers:** Use `XCHG R0` / `XCHG R1` for zero-spill context save/restore.

### 5.2 Assembly (`mr4asm.py`) Conventions
* Case-insensitive mnemonics/labels; comments use `;` or `//`.
* Byte extraction operators: `>(expr)` (high byte `[15:8]`), `<(expr)` (low byte `[7:0]`).
* Standard directives: `.org`, `.phase`/`.dephase`, `.resw`, `.define`, `.word`, `.byte`, `.asciz`, `.align`, `.include`, `.macro`/`.endmacro` (`%param`, `%` unique local label suffix), `.ifdef`/`.ifndef`/`.else`/`.endif`.
* **Resident `ASM.PRG`:** Supports only the fixed built-in macros from `lib/common.inc` (no user `.macro`, no conditionals, no includes other than `common.inc`, 127-byte line limit).
* **`START_PROGRAM` Constraint:** Must fit within **16 words** (Trap 0 slot `0x0100`–`0x010F`).

### 5.3 Mr OS Userland App Rules
* Apps live in `mr4src/act4/apps/`, `import "sys.a4";`, compile with `--org 0x0400 --nopreamble`, assemble with `--sparsebin`.
* Syscalls use `TRAP R0, <id>` (`R0=1`): Class A (`0x00–0x0F`, scalar), Class B (`0x10–0x1F`, buffer out), Class C (`0x20–0x2F`, buffer in).

## 6. Build & Simulation Workflow (`./mbuild` & `Makefile`)

### 6.1 Standalone Builds: Always Use `./mbuild`
For standalone `.a4` and `.asm` builds, use `./mbuild` from the repository root rather than invoking `tools/act4c.py`, `tools/mr4asm.py`, or `tools/mr4sim.py` directly.

```bash
./mbuild [options] <source-file> [source-files...]
```

| Flag | Description |
| :--- | :--- |
| `-o, --output <file>` | Output binary path (default: `build/<name>.<ext>`) |
| `-l, --listing <file>` | Output listing path (default: `build/<name>.lst`) |
| `--no-listing` | Do not generate an assembly listing file |
| `-I, --include <dir>` | Additional include search directory (repeatable; `lib/` and source dir are added automatically) |
| `--format <fmt>` | Output format: `bin`, `fullbin`, `sparsebin`, or `hex` (default: `bin`) |
| `--org <addr>` | Code origin address for ACT4 (default: `0x0200`) |
| `--nopreamble` | Omit ACT4 startup vector and stack preamble |
| `--trap-base <addr>` | Pass `--trap-base <addr>` to `mr4asm.py` |
| `--sim` | Run `tools/mr4sim.py` after a successful build |
| `--trace` | Pass `--trace` to `mr4sim.py` when running with `--sim` |
| `--startaddr <addr>` | Pass `--startaddr <addr>` to `mr4sim.py` (default: `0x0100`) |
| `-v, --verbose` | Verbose output |
| `-h, --help` | Show help message and exit |

```bash
# OS kernel (default origin 0x0200 with vector preamble)
./mbuild -v -o build/os/os_main.bin mr4src/act4/os/os_main.a4

# Standalone assembly stub
./mbuild -v -o build/os/worker_stub.bin mr4src/asm/worker_stub.asm

# Mr OS userland app (load origin 0x0400, no boot preamble, sparse binary)
./mbuild -v --org 0x0400 --nopreamble --format sparsebin -o build/os/ls.prg mr4src/act4/apps/ls.a4

# Build and run in simulator with trace
./mbuild --sim --trace --startaddr 0x0100 mr4src/act4/monitor.a4
```

### 6.2 `Makefile` & `local.mk` Conventions
Multi-target builds, FPGA synthesis, ASIC/ORFS flows, and test suites are driven by the root `Makefile`.
- **Per-machine overrides (`local.mk`):** Copy `local.mk.example` to `local.mk` (git-ignored). Precedence is: **command line (`make VAR=val`) > `local.mk` > `Makefile` defaults**.
- **Key `local.mk` variables:** `DART`, `PYTHON`, `YOSYS`, `IVERILOG`, `VVP`, `VERILATOR`, `NEXTPNR_ECP5`, `ECPPACK`, `OPENFPGALOADER`, `SIM_PROGRAM`, `THINSRV`, `THIN_CONFIG`, `ULX3S_PORT`/`ULX3S_BAUD`/`ULX3S_CLOCK_MHZ`, `CL5_CABLE`/`CL5_PORT`/`CL5_BAUD`/`CL5_CLOCK_MHZ`, `ASIC_PLATFORM`, `ORFS_USE_DOCKER`, `ORFS_DOCKER_IMAGE`, `ORFS_ROOT`, `TAPEOUT_TARGET`, `OS_SRC_DIR`, `OS_BUILD`, `SD_SRC_DIR`, `SD_DATA_DIR`, `SD_IMG`, `THIN_ROOT_DIR`, `ETH_THINSRV_UDP`.
- **Common `Makefile` Targets:**
  - **General & Tests:** `make setup`, `make analyze`, `make build`, `make apps`, `make test` (`test-rohd`), `make test-act4c`, `make test-act4c-opt`, `make test-csp`, `make test-fp16`, `make test-fp4`, `make test-vec`, `make test-mat`, `make test-mesh2d`, `make test-xi`, `make test-asm`.
  - **Mr OS & ThinServer:** `make os-build`, `make sd-img`, `make thin-root`, `make sim-os`, `make sim-bootos`, `make sim-eth-mock`, `make sim-eth-thinsrv`, `make run-thinsrv`, `make test-os`, `make test-thinsrv`, `make test-eth`, `make test-lfn`, `make test-bootos`, `make test-shell2`, `make test-softtools`, `make test-stdlib`, `make test-act4-v3`.
  - **ULX3S-85F FPGA:** `make generate-ulx3s`, `make ulx3s-bit`, `make ulx3s-mr4os`, `make ulx3s-mr4os-bootos`, `make ulx3s-mesh16-mr4os`, `make ulx3s-timing`, `make ulx3s-prog`, `make ulx3s-flash`, `make ulx3s-term`.
  - **Colorlight 5A-75B FPGA:** `make cl5-detect`, `make cl5-blinky`, `make cl5-uart-test`, `make generate-cl5`, `make cl5-bit`, `make cl5-mr4os`, `make cl5-sdram-8core`, `make cl5-timing`, `make cl5-prog`, `make cl5-flash`, `make cl5-term`.
  - **ASIC / ORFS Preflight & Flows:** `make orfs-preflight`, `make orfs-report`, `make asic-check`, `make asic-flow`, `make asic-tile-check`, `make asic-mesh-check`, `make asic-mesh-sim`, `make asic-mesh-verilator`, `make asic-node256-check`, `make asic-node256-verilator`, `make tiny-check`, `make tiny-sim`, `make tiny-flow`, `make tapeout-verify`, `make asic-clean`.
  - **Maintenance:** `make dot-clean`, `make clean`, `make clean-os`, `make install-hooks`.

## 7. Intel ROHD Component Conventions (`hdl/rohd/`, `hdl/mr4/`)

* **Language & Version:** Dart / `rohd` (0.6.x). Match port names symmetrically with generated SystemVerilog (`clk`, `rst_n`, `mmio_rx_data`, etc.). No `inout`/tri-state ports on cores.
* **Configuration Object:** Parameterize cores via immutable `CpuConfig` (`coreId`, `memWords`, `enableCpuid`, `enableUart`, `enableCrossTraps`, `enableShadowRegs`, `enableNoc`, `nocFifoDepth`, `enableSdramCache`, `trapTableBase`). Address width is derived: `(memWords - 1).bitLength`.
* **Sequential & Conditional Rules:**
  * Never pass the same `List<Conditional>` instance to both a `CaseItem` and `defaultItem` (ROHD enforces single-parent registration).
  * Use `mux(cond, d1, d0)`, `If(..., then: [...], orElse: [...])`, and `Sequential(clk, [...])`.
* **Reset Repeaters / Hierarchy:** Use `(* keep_hierarchy = "true" *)` on replicated modules like `mr4_reset_repeater` so Yosys `opt_merge` does not collapse them.
* **Async ROHD Tests:** Always start `unawaited(Simulator.run())` **before** `await clk.nextPosedge`, and clean up with `try { ... } finally { await Simulator.endSimulation(); }`. Do not call `await Simulator.postTick.first` after `.put()` unless advancing a clock edge.
* **Preflight & Sim Gates:** Run `make test-rohd`, `make orfs-preflight`, and 4-state dirty-SRAM (`0xDEAD`) `iverilog`/`vvp` sim (`make asic-mesh-sim`) before long synthesis/ORFS runs.