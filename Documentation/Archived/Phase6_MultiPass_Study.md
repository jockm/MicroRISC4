# Phase 6 — Track 6.3: Resident `ASM.PRG` / `ACT4C.PRG` Multi-Pass Refactor Study

## 1. Current Headroom & Limits (`ORG = 0x0400`, `ASP = 0xFAFF`, usable = 63,231 words)

| Binary | File Size | Max `.lst` Addr | Free Below `ASP` | Key Static Caps |
| --- | ---: | :---: | ---: | --- |
| `build/os/asm.prg` | 39,860 B (~19.9K w) | `0xF397` | **1,896 w** (3.7 KB) | `ASM_MAX_SYMBOLS=1152`, `HASH=2048`, `CHUNK=17408 w`, `INCLUDES=4` |
| `build/os/act4c.prg` | **90,254 B** (~45.1K w) | `0xF52D` | **1,490 w** (2.9 KB) | `ACT4C_MAX_SYMBOLS=111`, `SRC=16384 B`, `TOKENS=1920`, `STRINGS=64` |
| `build/os/act4c_sh.prg` | 19,172 B (~9.6K w) | `0xA98C` | **20,851 w** (41.7 KB) | `MAX_SRC=28672`, `MAX_TOK=8192`, `MAX_SYM=160`, `MAX_LOC=128`, `MAX_STR=144` |

## 2. Measured Compile / Assemble Time (`make test-os`, Stage-7 Bootstrap)

| Command | Measured Cycles | Output Size |
| --- | ---: | ---: |
| `! ACT4CSH.PRG --compile SH.A4 SH1.ASM` | 302,903,973 | 150,574 B |
| `! ASM.PRG SH1.ASM SH1.PRG` | 5,094,984,034 | 35,038 B |
| `! SH1.PRG --compile SH.A4 SH2.ASM` | 453,177,985 | 150,574 B (`equal=True`) |
| `! SH1.PRG --compile CORPUS.A4 CORPUS.ASM` | 15,214,141 | — |
| `! ASM.PRG CORPUS.ASM CORPUS.PRG` | 145,728,136 | — |

## 3. Go / No-Go Recommendation

| Binary | Decision | Rationale |
| --- | :---: | --- |
| **`ACT4C.PRG`** | **GO (on-demand)** | Code/data alone consumes **~71%** of usable RAM (90.2 KB), squeezing symbols to **111** and leaving only **1,490 words** free. Splitting into 2 passes (`ACT4C_1.PRG`: lex/parse → temp IR; `ACT4C_2.PRG`: codegen → `.ASM`) reclaims **~20–25K words**, enabling **512+ symbols**, **48 KB+ source**, and room for future resident language features. Implement only when resident `FP8`/`BF16` or larger programs hit the 111-symbol wall. |
| **`ASM.PRG`** | **NO-GO** | Already supports **1,152 symbols** and uses only ~31% of usable RAM for code/data (39.8 KB). Splitting adds temp-file I/O on a pass that already takes **5.09B cycles** for `SH1.ASM` with no immediate feature pressure. |
| **`ACT4CSH.PRG`** | **NO-GO** | Compact (19.2 KB), **20.8K words free**, and passes full Stage-7 bootstrap (`Gen-1 == Gen-2`). |

## 4. Estimated Cost of Splitting `ACT4C.PRG` (when triggered)
- **Gain:** `+20–25K words` BSS/data headroom per pass (`ACT4C_MAX_SYMBOLS: 111 → 512+`, `SOURCE_BYTES: 16 KB → 48 KB+`).
- **Penalty:** 1 extra `spawn` (~2–3M cycles) + 1 temp-file write/read (~5–15M cycles on SD/ThinServer) — **<5%** of typical large compiles, well worth the headroom once triggered.
