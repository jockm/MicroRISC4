# Track 7.5 — Memory Conveyor Scoping & Feasibility Memo (for Phase 8)

> **Reference:** `Documentation/road_to_memory_conveyor.md`
> **Recommendation:** **GO for Phase 8** as an **opt-in** feature (`CpuConfig.enableConveyor = false`) restricted to SDRAM-cached worker cores (`enableSdramCache = true`), using **zero-copy SDRAM slot-offset remapping** with a **1K-word (2 KB) window** at `0xFC00–0xFFFF` and a **hardware wired-AND quiescence barrier**.

---

## 1. Grounded Codebase Check (Current Baseline)
- **D-Cache (`hdl/mr4/lib/cache_controllers.dart`):** Direct-mapped **write-back, write-allocate** with per-line `validVec[]` / `dirtyVec[]` and 8-word burst writeback. Rotating the logical SDRAM mapping *must* flush dirty lines in the conveyor range before flipping the epoch/offset.
- **Worker stacks (`mr4src/asm/worker_stub.asm`):** Currently anchored at `RSP = 0xFEFF`, `ASP = 0xFAFF`. A top-of-memory `1K`-word conveyor window (`0xFC00–0xFFFF`) **collides with `RSP`**, so conveyor-enabled cores must shift stacks to `RSP = 0xFBFF`, `ASP = 0xF7FF`.
- **Capability & MMIO space (`hdl/mr4/lib/constants.dart`):**
  - `CPU_CAPS2.b1` (`0x0002`) is free immediately after `b0 = Sleep` (Track 7.1b).
  - `0x002C–0x002F` (4 words inside the shared `isMmioPage` `0x0000–0x003F` decode) are free for conveyor control/status MMIO (`CONV_CTRL`, `CONV_STAT`, `CONV_BASE`, `CONV_EPOCH`).

---

## 2. Proposed Minimal Hardware Interface (Phase 8 Target)

### Config & Capability
- `CpuConfig.enableConveyor` (default `false`; requires `enableSdramCache == true`)
- `CpuConfig.conveyorWords` (default `1024`, 8-word aligned, power of 2: `512` / `1024` / `2048` / `4096`)
- `CPU_CAPS2.b1` (`cap2Conveyor = 1 << 1`): `0x0002`

### MMIO Block (`0x002C–0x002F`, opt-in)
| Addr | Name | Access | Purpose |
| :--- | :--- | :--- | :--- |
| `0x002C` | `CONV_CTRL` | W | `b0 = READY` (request step / mark slice done), `b1 = FLUSH` (drain dirty conveyor lines), `b2 = ABORT/RESET` |
| `0x002D` | `CONV_STAT` | R | `b0 = READY_Q`, `b1 = BUSY` (cache/DMA/flush active), `b2 = GLOBAL_STEP_PULSE`, `b15:b8 = SLOT_IDX` |
| `0x002E` | `CONV_BASE` | R | Logical window base (`MEM_WORDS - conveyorWords`, e.g. `0xFC00`) |
| `0x002F` | `CONV_EPOCH` | R | Monotonic 16-bit step counter incremented on every global rotation |

### Zero-Copy Rotation Mechanics (Recommended)
1. Software writes slice data inside `[CONV_BASE .. 0xFFFF]` and sets `CONV_CTRL.READY = 1`.
2. Hardware automatically drains any **dirty D-cache lines** covering the conveyor index range to SDRAM (128 × 8-word bursts worst case for 1K words, typically much fewer if only a sub-window is dirty), invalidates those conveyor lines, and asserts local `conv_ready`.
3. Top-level **wired-AND reduction** (`all_conv_ready = &ready[0..N-1]`) fires a 1-cycle synchronous **global step pulse**:
   - Each participating core advances `slot_idx = (slot_idx + 1) % N` (which rotates its SDRAM address adder for `[CONV_BASE .. 0xFFFF]`, **zero bulk copy!**) and increments `CONV_EPOCH`.
   - Optionally wakes sleeping workers via `PWR_CTRL` (`Track 7.1` synergy!).

---

## 3. Hazards & Mitigations
| Hazard | Risk | Mitigation |
| :--- | :--- | :--- |
| **Dirty D-cache aliasing** | High | Flush+invalidate all dirty lines in `[CONV_BASE .. 0xFFFF]` **before** asserting `conv_ready`. |
| **In-flight `VectorEngine` DMA** | High | Gate `conv_ready` on `~vec_busy` (already exposed as `VectorEngine.busy`). |
| **Stack collision (`RSP = 0xFEFF`)** | High | Anchor conveyor-worker stacks at `RSP = CONV_BASE - 1` (`0xFBFF`), `ASP = CONV_BASE - 0x0401` (`0xF7FF`). |
| **NoC + Barrier deadlock** | Medium | Never spin inside `conv_ready` while holding a blocking NoC FIFO read; keep barrier timeout + `MBOX` abort in OS. |
| **Core 0 role** | Low | Keep `Core 0` outside the compute ring by default (acts as ring feeder/sink or participates via opt-in bit). |

---

## 4. Estimated Hardware Cost (per participating core)
- **Flip-flops:** ~40–50 FFs (`slot_idx`, `epoch`, `ready_q`, `flush_fsm`, `flush_line_idx`).
- **Combinational logic:** 1 address-window comparator (`addr >= CONV_BASE`) + 1 small slot-offset adder on SDRAM request path (**zero** impact on L0/cache-hit critical path).
- **BRAM:** **0 extra BRAM** (reuses existing D-cache and external SDRAM).
- **Top-level wiring:** 1 wired-AND tree (`all_conv_ready`) + 1 broadcast pulse (`conv_step`).

---

## 5. Phase 8 Go / No-Go & Sequencing
- **Decision: GO** (scoped strictly to SDRAM-cached multi-core targets such as Colorlight 5A-75B / ULX3S / Pano G2, **not** all-BRAM ASIC tiles).
- **Suggested Phase 8 Sequence:**
  1. `8.1a`: Add `CpuConfig.enableConveyor`, `CPU_CAPS2.b1`, and `mr4sim.py --enable-conveyor` behavioral model.
  2. `8.1b`: Add dirty-range flush trigger to `DataCache` + `CONV_*` MMIO + `all_conv_ready` barrier in multi-core top.
  3. `8.1c`: End-to-end 4-core `fp4x4`/`fp16` tiled pipeline benchmark vs. Lean Ring NoC FIFO message-passing baseline.
