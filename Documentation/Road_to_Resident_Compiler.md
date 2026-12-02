# Road to a Resident ACT4 Compiler

## Purpose

This document defines a specification and staged plan for an ACT4 compiler that
runs as a resident Mr4OS application. Its implementation language will be ACT4,
and its primary target will be MicroRISC4 assembly accepted by the project
assembler.

The goal is to preserve as much of the behavior and language coverage of the
host compiler, [`tools/act4c.py`](../tools/act4c.py), as the resident memory and
I/O environment permits. The host compiler remains the bootstrap tool and
reference implementation until the resident compiler is proven.

There are two distinct completion goals:

1. **Resident compilation:** `ACT4C.PRG` runs under Mr4OS, reads ACT4 source,
   and writes assembly.
2. **Resident build workflow:** the resident assembler can assemble that output
   into a runnable program, without host-side preprocessing or assembly.

The first goal does not depend on solving every assembler/runtime integration
issue. The second does, and is a later milestone.

## Design principles

### Preserve ACT4's allocation model

ACT4's static allocation of function locals and parameters is an intentional
fit for MicroRISC4 and its Action!-inspired calling model. This project does
not require converting ACT4 programs to dynamic stack frames.

The resident compiler must, however, manage its *own* nested work safely.
Compiler routines should not assume that ordinary function-local variables
survive a nested call. Use explicit state where nesting is required:

- Per-invocation frame arrays and a frame pointer for recursive parser or
  emitter routines.
- Explicit operator, expression, and block stacks where an iterative
  algorithm is simpler.
- Fixed maximum depths with clear diagnostics when exceeded.

These are implementation techniques, not restrictions on the ACT4 language.
The host compiler's existing call and storage semantics remain the language
baseline; recursion and re-entrant user code must not be silently changed by
the resident port.

### Bounded resources, explicit failures

The compiler will use declared fixed capacities for source buffers, tokens,
AST nodes, symbols, strings, import nesting, parser frames, and output buffers.
Every capacity must be checked before writing. A limit must produce a
file-and-line diagnostic where possible; it must never silently truncate or
emit success-shaped partial output.

The OS loader currently defines `APP_MAX_WORDS` as `0xF600` words in
[`os_proc.a4`](../mr4src/act4/os/os_proc.a4), and the OS syscall transfer buffer
is 64 words in [`os_main.a4`](../mr4src/act4/os/os_main.a4). These are important
constraints, not a target allocation for the compiler. Measure the executable,
static work areas, and worst-case temporary use on the actual OS build.
File I/O must work in chunks rather than assuming a source file fits in one
syscall buffer.

### Maintain a host oracle

During development, compile the same test inputs with the host compiler and
resident compiler. Compare diagnostics, normalized assembly, assembled
binaries, and runtime behavior as appropriate. Do not remove or replace the
host compiler until the resident compiler has a stable, reproducible
bootstrap.

## Compatibility target

The host compiler and
[`ACT4 language/compiler reference manual`](act4_language_compiler_reference_manual.md)
define the intended language. Before porting a feature, record its actual
behavior in `act4c.py` and tests; resolve any manual/compiler discrepancies
rather than accidentally choosing one.

The parity target includes:

| Area | Target coverage |
| --- | --- |
| Types and declarations | `u16`, `void`, pointers, fixed and inferred-size arrays, array initializers, `const`, globals, locals, and `@` fixed-address declarations |
| Aggregate and indirect types | `type` structures, member and pointer-member access, function-pointer declarations, assignment, and calls |
| Functions and storage | Function definitions, parameters, return values, static local/parameter storage, direct calls, function pointers, and the existing calling convention |
| Statements | Blocks, expression/assignment statements, `if`/`else`, `while`, `break`, `continue`, `return`, inline assembly, and trap statements |
| Expressions | Literal forms, string deduplication, unary and binary operators, precedence, short-circuit logical operations, comparisons, shifts, indexing, member access, calls, `sizeof`, `getbyte`, and `setbyte` |
| Trap support | Runtime traps and functions bound to trap vectors, including their validation and vector-table output |
| Imports | Relative and `-I` search, nested imports, duplicate suppression, shared constants/types, and useful missing-file diagnostics |
| Code generation | Startup/vector preamble, `--org`, `--nopreamble`, BSS initialization, data/strings, dead-function elimination, and optional `--hw-math` lowering/guard |
| Output | Deterministic assembly, matching the host compiler's target ABI and accepted by the selected assembler path |

This is a parity target, not a requirement to implement every feature in the
first resident release. A feature may be marked unavailable at an intermediate
stage, but the final compiler should support it or document a specific
architecture/resource reason why it cannot.

## Proposed implementation architecture

### Front end

Use compact numeric token kinds and indices into fixed storage rather than
allocating one object per token. Preserve source file, line, and column
information so errors remain actionable. The lexer must handle chunk boundaries
inside identifiers, literals, comments, and CR/LF sequences.

Represent symbols and types in indexed tables. Store strings and names in a
bounded pool and use offsets rather than copied, null-terminated buffers for
every record. Intern string literals so duplicate literals retain the host
compiler's behavior.

An indexed AST arena is the recommended starting point: nodes contain a tag
and indices to children or list links. Parse frames and expression/operator
stacks are separate from the AST arena. This supports the current two-stage
parse/codegen design without requiring the whole program's source text to stay
resident. If measurements show the AST is too expensive, evaluate per-function
parse-and-emit with a declaration/call-graph pass before changing the language
semantics.

Imports require a bounded import stack and a set/table of already-seen files.
Preserve the host compiler's relative-path and include-directory rules where
the OS filesystem supports them. Report import cycles or excessive nesting
explicitly; duplicate imports should not duplicate declarations or strings.

### Semantic analysis

Keep parsing, constant evaluation, and code generation as distinct logical
passes, even if they share tables:

1. Collect imports, type declarations, constants, globals, and function
   signatures.
2. Validate declarations, initializers, constant expressions, trap bindings,
   function calls, and type use.
3. Build function references needed for dead-function elimination.
4. Generate code and static storage from validated records.

This ordering preserves forward references and allows errors to be reported
before an output file is treated as complete. Where the host compiler accepts
constructs without full type checking, document and test the behavior before
deciding whether to preserve or tighten it.

### Back end and output

Preserve the host compiler's code-generation conventions, label names where
practical, register/stack use, runtime helper calls, static storage layout,
startup vectors, and entry behavior. Keep the output deterministic to support
differential testing.

Write assembly through a bounded output buffer and chunked file writes. Every
generated source line must fit the resident assembler's current 127-byte line
limit, or the assembler limit must be intentionally raised and tested. Large
array initializers must be split across lines.

The host compiler emits `.include "M4R_LIB.asm"`; the resident assembler
currently rejects general `.INCLUDE` directives and only accepts
`common.inc`. The resident build milestone must choose and test one of these
approaches:

- Add bounded, path-aware include support to the resident assembler and make
  the runtime library available on the SD card.
- Have the compiler emit only the required runtime helpers inline.
- Define another explicit link/runtime mechanism compatible with the resident
  toolchain.

Do not silently treat `M4R_LIB.asm` as an empty include. The resident
assembler's current 384-symbol limit must also be measured against real
compiler output and adjusted if needed.

## Delivery plan

Each stage should leave the repository buildable and keep the existing host
compiler and OS tests passing. The stages are ordered by dependency; exact
source-file organization can be decided during implementation.

### Stage 0: Freeze behavior and establish test oracles

- Inventory the host compiler's accepted syntax, diagnostics, output options,
  runtime dependencies, and known limitations.
- Reconcile the compiler, language manual, and existing tests where their
  behavior differs.
- Create a compact fixture corpus covering each language feature and relevant
  edge cases.
- Record host compiler assembly and assembled-binary baselines where stable.
- Add tests for malformed inputs and host compiler behavior that will serve as
  the compatibility oracle.

**Status: Complete.** The focused host suite is
[`tools/test_act4c.py`](../tools/test_act4c.py), runnable with
`make test-act4c` and included in `make os-test`. It covers deterministic
assembly, assembly acceptance, code-generation options, relative and
include-directory imports, duplicate import suppression, trap payloads, and
source diagnostics. Its default-output fixture pins both assembly and
assembled-binary SHA-256 baselines. `make test-act4c` passed 6/6 fixtures, and
`make os-test` passed all 19 OS regression scenarios. The existing OS suite
remains the runtime oracle.

The audit found two manual/compiler discrepancies and reconciled them:
`trap(vector)` now emits a zero payload as documented, and the CLI reference
now lists `--hw-math` and accurately describes the default output filename.
The Stage 0 run passed all 19 then-existing OS regression scenarios. Stage 1
adds the resident shell test; the current 20-scenario count is in
[`GettingStarted.md`](../GettingStarted.md).

**Exit criteria:** the intended compatibility target is explicit, tested, and
small enough to run for every resident compiler change.

### Stage 1: Resident application and reliable I/O

- Build a minimal ACT4 compiler shell as `ACT4C.PRG`, bootstrapped with the
  host compiler and added to the Mr4OS application workflow.
- Accept input/output paths. This shell stage has no code-generation options;
  add them as the matching code-generation features arrive.
- Implement chunked source reads, chunked output writes, argument handling,
  clean file closure, and useful OS error reporting.
- Prove that the resident application can read a source file and write a
  complete deterministic output file before adding language support.

**Status: Complete (historical).** This stage established the
[`mr4src/act4/apps/act4c.a4`](../mr4src/act4/apps/act4c.a4) application,
two-path command interface, bounded chunked file I/O, and failure handling.
At the end of Stage 1, the program emitted a smoke artifact that explicitly
said the frontend was not implemented. Stage 2 has since replaced that output
with declaration assembly.

The Stage 1 resident test covered multi-transfer input, deterministic output,
host-assembler acceptance, usage, same-path, and missing-source errors. The
then-current `make os-test` passed all 20 scenarios.

**Exit criteria:** the program runs under Mr4OS, handles files larger than one
syscall transfer, and leaves no partial output presented as a successful
compile after an error.

### Stage 2: Lexer, tables, imports, and declarations

**Status: Complete.** The resident frontend tokenizes bounded
multi-file input with source locations, resolves nested relative imports and
`/LIB` fallback with duplicate suppression, and parses constants, primitive
and aggregate types, global declarations, and function signatures. Constant
expressions cover the current 16-bit arithmetic and bitwise subset. The output
contains constant definitions, initialized data, BSS storage, string literals,
and signature comments. Function bodies are only scanned for balanced braces
and string literals; function code generation is not part of this stage.

The focused resident integration test passes declaration, import, output
assembly, deterministic overwrite, malformed-input and capacity checks, and
host/resident declaration agreement.

Implemented work:

- Bound source, token, file, symbol, initializer, string, and expression-stack
  capacities; report lexical and parse errors with source locations.
- Resolve nested imports relative to the importing source, then through
  `/LIB`, and suppress duplicate imports.
- Parse constants and constant expressions; calculate aggregate sizes and
  global storage sizes; collect function signatures and string literals.
- Emit assembler-compatible constant definitions, initialized words, string
  literals, and zero-initialized storage.

**Exit criteria:** met. Declaration-focused fixtures produce matching
host/resident symbols and data, with explicit diagnostics for malformed syntax
and capacity overflow.

### Stage 3: Core functions and control flow

**Status: Complete.** The resident compiler emits reachable function bodies with
parameters, static scalar locals, calls, returns, assignments, expressions,
`if`/`else`, `while`, `break`, and `continue`. The focused fixture also covers
byte reads and inline assembly. Its resident-generated assembly assembles with
the host assembler and, when run with the normal stack setup, matches the
host-generated program's observable results (`_main_total = 86`,
`_main_count = 4`).

This completes the core fixture, not the full ACT4 language. Constructs outside
the implemented subset remain for later stages.

- Emit function bodies with parameter slots, static scalar locals, direct calls
  and returns, assignments, and core control flow.
- Parse expressions with bounded explicit nesting state; the fixture covers
  nested grouping and operator precedence.
- Preserve the host compiler's calling convention and return-address behavior,
  verified by executing resident- and host-generated binaries.

**Exit criteria: met.** Resident-generated programs for core language fixtures
assemble with the host assembler and match host-generated binaries or
observable behavior.

### Stage 4: Full language semantics

**Status: Complete.** The resident compiler now covers the full ACT4 Stage 4
language surface: scalar, pointer, and general expression-indexed array
operations (globals, pointers, and static locals); `sizeof` and complete
`getbyte`/`setbyte` operations; arbitrarily nested structure member access
(`.` and `->`), local structs/arrays, struct pointer parameters, and
aggregate array indexing; re-entrant nested expressions and calls plus
`else if` chains; function-pointer declarations (global, local, and
parameter), assignments, indirect calls (`_act4_arg0..7` + `LINK R2, R0`),
and callability validation; inline `asm { ... }` blocks; runtime
`trap(vec[, data])` statements with 0–255 payload validation; `@ trap(N)`
interrupt service routines with duplicate-vector validation and 16-word
Direct Stride Vector Table generation (`0x0100–0x01FF`); and host-compatible
`FILE:line:col:` diagnostics.

- [x] Scalar compound assignments, scalar prefix/postfix increment and
  decrement, and short-circuit logical operators.
- [x] Reads and simple assignments for global `u16` arrays with a single-token
  scalar index.
- [x] Indexed compound assignments and prefix/postfix increment/decrement.
- [x] Address-of scalar variables and scalar-pointer dereference reads.
- [x] Simple assignments through scalar pointer dereferences.
- [x] Compound assignments through scalar pointer dereferences.
- [x] Prefix/postfix updates through simple pointer dereferences (`++*p`,
  `(*p)--`).
- [x] Pointer arithmetic and expression-based pointer lvalues.
  - [x] Parenthesized pointer expressions on dereference assignment targets,
    including simple and compound assignments (`*(p + n) = value`).
  - [x] Prefix/postfix increment and decrement through parenthesized pointer
    expressions (`++*(p + n)`, `(*(p + n))--`).
  - [x] Pointer-variable arithmetic and updates (`p++`, `p--`, `p += n`,
    `p -= n`) and expression-based pointer lvalue validation.
- [x] General index expressions; pointer and local-array indexing. This
  depends on the pointer slice.
  - [x] General expression indices for global u16 arrays, including reads,
    assignments, compound assignments, and prefix/postfix updates
    (`values[index - 1]`).
  - [x] Static local u16 array declarations and expression-indexed reads,
    assignments, compound assignments, and prefix/postfix updates.
  - [x] Pointer indexing (`p[i]`) and pointer index expressions.
- [x] `sizeof` and complete byte-operation support (`getbyte` has basic
  coverage; add `setbyte` and edge cases).
  - [x] Runtime `sizeof(u16)` and `sizeof(u16 *)` expressions.
  - [x] `setbyte` statements and low/high-byte `getbyte` edge coverage.
- [x] Structure member access (`.` and `->`) and aggregate array indexing.
- [x] Function-pointer assignment, calls, and validation.
- [x] Complete inline-assembly coverage, then runtime traps, trap-bound
  functions, and vector-table generation.
- [x] Host-compatible compile-time checks and negative/edge-case diagnostics,
  including the `FILE:line:col:` lexical error format.

**Validation:** [`os_resident_compiler_array_smoke`](../tools/test_os.py)
verifies 31/31 array, pointer, `sizeof`, and `getbyte`/`setbyte` results match
host `tools/act4c.py`; [`os_resident_compiler_stage4_smoke`](../tools/test_os.py)
verifies nested structs, aggregate array indexing, local structs/arrays,
nested calls, `else if`, global/local/param function pointers, inline `asm`,
`trap(vec[, data])` + `@ trap(N)` ISRs + vector table (`9/9` resident == host),
and 4 negative diagnostic fixtures (`DUPTRAP`, `BADTRAP`, `NOCALL`, `NOBRACE`).

**Exit criteria: met.** Every Stage 4 language feature in the compatibility
table has positive differential host/resident fixtures and negative
compile-time diagnostic coverage.

### Stage 5: Code-generation and command-line parity

**Status: Complete.** The resident compiler supports CLI flags (`-o <out>`,
`-I <dir>` up to 4 include directories, `--org <addr>`, `--nopreamble`,
`--preamble`, `--hw-math`, and default `<stem>.ASM` output when flags are
supplied), matches host startup/vector generation, BSS zeroing, dead-function
elimination, `--hw-math` MMIO `0x0010–0x0016` lowering + `CPU_CAPS.b3`
startup guard, and Phase 3 CSP primitives (`chan`, `mbox`, `send`, `recv`,
`spawn`, `select` with lazy `_ACT4_CSP_*` helper emission). Emitted `.include`
directives use double quotes (`"common.inc"`, `"M4R_LIB.asm"`), and safe
single-atom expression and compact `0`/`1`/`0xFFFF` lowering keep output
compact.

- [x] Match startup/vector generation and the `--org` and `--nopreamble`/`--preamble` modes.
- [x] Match BSS zeroing, runtime helper use, dead-function elimination, and
  `--hw-math` behavior (including `CPU_CAPS.b3` startup guard).
- [x] Match output path defaults, `-I` import search ordering, and error exit behavior.
- [x] Support Phase 3 CSP primitives (`chan`, `mbox`, `send`, `recv`, `spawn`,
  `select`) with lazy `_ACT4_CSP_*` helper emission.

**Validation:** [`os_resident_compiler_stage5_smoke`](../tools/test_os.py)
verifies `-I`, `--org 0x500`, `--preamble`, `--nopreamble`, `-o`, default
`<stem>.ASM` output, `--hw-math` execution (`60 == 60` vs host) and
`CPU_CAPS.b3=0` guard halt, 2-core NoC CSP execution (`(1, 25, 115)` vs host),
lazy helper omission, and invalid option rejection.

**Exit criteria: met.** Host and resident outputs match across the Stage 3–5
compatibility corpus.

### Stage 6: Resident assembler and runtime integration

**Status: Complete.** The resident assembler ([`mr4src/act4/apps/asm.a4`](../mr4src/act4/apps/asm.a4)) now supports bounded 4-deep `.INCLUDE` resolution (`ASM_MAX_INCLUDES = 4`, relative to the including file with `/LIB/` fallback, skipping built-in `common.inc`), an O(1) hashed symbol table (`ASM_MAX_SYMBOLS = 1152`, `ASM_SYMBOL_HASH_SLOTS = 2048`), and a `17,408`-word image emission chunk (`_act4_bss_end = 0xF319`, `2,022` words free below `ASP = 0xFAFF`). `Makefile` packages [`lib/M4R_LIB.asm`](../lib/M4R_LIB.asm) onto the Mr4OS SD image at `/LIB/M4R_LIB.asm`, so `ACT4C.PRG` assembly output assembles directly with `ASM.PRG` on Mr4OS with zero host intervention.

- [x] Implement bounded path-aware `.INCLUDE` support in `ASM.PRG` and install `/LIB/M4R_LIB.asm` on the SD image.
- [x] Validate emitted directives, macro expansions, expressions, labels, and line lengths against `ASM.PRG` (also fixing a word-boundary bug in `tools/mr4asm.py` where `0[bB][01]+` matched inside `_L00B0`).
- [x] Scale symbol (`1152` symbols, `2048` hash slots) and image chunk (`17,408` words) capacities against real compiler output.
- [x] Add end-to-end on-board toolchain test [`os_resident_toolchain_e2e`](../tools/test_os.py) (`! ACT4C.PRG APP.A4 APP.ASM` → `! ASM.PRG APP.ASM APP.PRG` → `! APP.PRG` → `E2E 42`).

**Exit criteria: met.** The resident compiler and resident assembler produce runnable Mr4OS programs end-to-end without host-side transformation.

### Stage 7: Bootstrap and maintenance workflow

**Status: Complete.** Because the full Stage 1–5 compiler (`act4c.a4`, `~172 KB` source / `~37,000` tokens) exceeds a single worker core's 64K-word (`128 KB`) virtual address space for holding its own entire source + token stream simultaneously, Stage 7 ships a dedicated, compact self-hosting ACT4 compiler [`mr4src/act4/apps/act4c_sh.a4`](../mr4src/act4/apps/act4c_sh.a4) (`BIN/SH.PRG`, `25.2 KB` / `6,765` tokens, binary `19.5 KB`, `_act4_bss_end = 0xAA42` with `20,669` words headroom below `ASP`) alongside full-feature `BIN/ACT4C.PRG`.

- [x] Compile `act4c_sh.a4` with the host compiler (`make os-build`), assemble it, and install `BIN/SH.PRG` alongside `BIN/ACT4C.PRG` and `BIN/ASM.PRG` on the SD image.
- [x] Run Gen-0 `SH.PRG` under Mr4OS on its own source (`SH.A4` → `SH1.ASM`, `145,348` bytes) and assemble it on-board with resident `ASM.PRG` (`SH1.ASM` → `SH1.PRG`, `33,768` bytes — byte-for-byte identical to host `mr4asm.py`).
- [x] Run Gen-1 `SH1.PRG` on `SH.A4` → `SH2.ASM` (`145,348` bytes) and verify the **bit-exact fixed point** (`SH2.ASM == SH1.ASM`).
- [x] Compile and execute a corpus program (`CORPUS.A4` → `SH1.PRG` → `ASM.PRG` → `! CORPUS.PRG` → `BOOT 55`) with zero low-memory violations.
- [x] Automate the entire Generation-2 bootstrap in [`os_resident_self_hosting_bootstrap`](../tools/test_os.py) (accelerated >120× by `tools/mr4sim_fast.c` + `tools/mr4sim_accel.py` and the 1-sector FAT32 LBA cache in `mr4src/act4/os/os_fat32.a4`, completing in ~55s).

**Bootstrap maintenance workflow:**
1. Edit [`mr4src/act4/apps/act4c.a4`](../mr4src/act4/apps/act4c.a4), [`mr4src/act4/apps/act4c_sh.a4`](../mr4src/act4/apps/act4c_sh.a4), or [`mr4src/act4/apps/asm.a4`](../mr4src/act4/apps/asm.a4).
2. Run `make os-build` to rebuild `os_main.bin`, `act4c.prg`, `act4c_sh.prg`, and `asm.prg` and verify `_act4_bss_end < 0xFAFF` in `build/os/*.lst`.
3. Run `make test-act4c && make test-asm && make os-test` (covering all differential host-vs-resident suites, Stage 6 `os_resident_toolchain_e2e`, and Stage 7 `os_resident_self_hosting_bootstrap`).

**Exit criteria: met.** A clean checkout reproduces the full Generation-2 self-hosting bootstrap automatically and passes all host-vs-resident differential and runtime suites.

## Verification strategy

Use several levels of evidence rather than relying on successful compilation
alone:

1. **Front-end fixtures:** token boundaries, precedence, constants, imports,
   strings, nested syntax, diagnostics, and every capacity boundary.
2. **Differential tests:** compile the same source with host and resident
   compilers; compare normalized assembly and, where possible, assembled
   binaries.
3. **Runtime tests:** execute representative generated programs under the
   simulator and Mr4OS, including file I/O, strings, arrays, calls, traps, and
   imports.
4. **Assembler compatibility tests:** exercise maximum line length, symbol
   count, include behavior, and large initializers.
5. **Bootstrap tests:** build compiler generation N with generation N-1, run
   generation N on the same fixtures, and confirm stable output and behavior.
6. **Failure tests:** invalid syntax, missing imports, bad constant
   expressions, malformed assembly blocks, file errors, and every configured
   resource limit must fail clearly and close open files.

The OS integration tests should be added to the existing test workflow in
[`tools/test_os.py`](../tools/test_os.py). The resident build work also advances
the on-board development goal in
[`Roadmap_Phase3.md`](Roadmap_Phase3.md), Track H.3.

## Completion definition

The project is complete when the compiler:

- Runs as an Mr4OS application and has documented, measured resource limits.
- Supports the compatibility target or lists precisely justified exceptions.
- Produces deterministic, diagnosable output without silent truncation.
- Can use the resident assembler to produce runnable applications.
- Can be rebuilt and bootstrapped from a clean checkout with automated tests.

Static locals and the absence of implicit per-call frames are architectural
choices to preserve. Compiler-internal nesting is handled with explicit
bounded state, not by weakening the language target.
