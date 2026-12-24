# Road to the Memory Conveyor

## 1. Concept Overview

Currently, MiniRISC4 (MR4) cores operate with isolated local address spaces and communicate primarily in a CSP-like style over the Network-on-Chip (NoC) using streaming FIFOs (`0x000A` / `0x000B`), channel tables, and priority Mailbox (`MBOX`) traps (`0x000C`).

The **Memory Conveyor** introduces a structured, ring-oriented data-handoff model across participating cores:

* **Rotating Address Window:** Each participating core designates a fixed top region of its address space (e.g., the top `1K`, `2K`, or `4K` 16-bit words) as its **conveyor window**.
* **Step & Wrap-Around:** When a conveyor-advance event fires, each core's conveyor window shifts to the next core in the ring:
  $$\text{Core } i \longrightarrow \text{Core } (i + 1) \bmod N$$
  with the last core (`Core N - 1`) wrapping back around to `Core 0`.
* **Batched Pipeline Handoffs:** Rather than serializing every individual word through point-to-point FIFO messages, cores operate on their local conveyor slice in parallel and advance the entire slice across stages on synchronized step boundaries.

---

## 2. Architectural Guard Rails

To keep the Memory Conveyor physically practical, synthesis-friendly, and free of mid-transaction corruption, two mandatory guard rails apply:

### Guard Rail 1: External SDRAM/DDR + BRAM I/D Caches Only
* **Eligibility:** The Memory Conveyor is **only** enabled on cores that do **not** hold all of their main memory in local Block RAM (BRAM).
* **Target Configuration:** Participating cores use small local BRAM for **I-Cache and D-Cache** (for example, 512 B–1 KB direct-mapped caches with 8-word burst lines) backed by external **SDRAM/DDR** main memory.
* **Why This Matters:** All-BRAM cores (up to the 64K-word / 128 KB per-core cap) would require physically copying or muxing massive BRAM banks to shift windows. Restricting the conveyor to cached SDRAM/DDR-backed cores turns the conveyor into a lightweight window/mapping rotation over a small cached slice rather than bulk on-chip BRAM movement.

### Guard Rail 2: Global Quiescent ("Not Mid-Operation") Condition
* **Step Gating:** The conveyor **cannot** advance while any participating core or cache/SDRAM path is in the middle of an operation on the conveyor region.
* **What Quiescence Covers:**
  * No active multi-word core load/store sequences in the conveyor window.
  * No in-flight cache misses or pending line refills touching the conveyor range.
  * No active SDRAM burst transactions (`cmd_req` / `busy`) or un-drained write-behind buffer entries targeting the conveyor region.
  * No in-progress vector/matrix coprocessor operations reading from or writing to the conveyor window.

---

## 3. Architectural Precedent

While the term **"Memory Conveyor"** is specific to MR4, the mechanism combines several well-established hardware and parallel-computing patterns:

1. **Rotating Buffer Rings & Circular Pipelines:** Used in DSP, packet processing, and streaming engines where ownership of fixed-size buffer stages rotates around a ring (`(i + 1) % N`) at barrier ticks without per-word message framing.
2. **Windowed / Banked Address Remapping:** Similar to bank-switched windows and segment/TLB base remapping over external DRAM, where a small fixed logical address range maps to different backing slices over time.
3. **Barrier-Gated / Epoch-Based Transitions:** Gating window rotation on a global "not mid-operation" condition mirrors hardware barrier synchronization and epoch transitions, preventing torn reads/writes or stale cache tags across phase boundaries.
4. **Systolic / Wavefront Ring Fabrics:** Stepping structured data blocks from stage to stage along a deterministic ring topology on synchronized advance events.

**The MR4 Twist:** Combining a **top-of-address-space logical window** per core, **closed ring rotation (`N-1 -> 0`)**, **cached SDRAM/DDR backing**, and a **global quiescence gate** tailored to MR4's heterogeneous NoC and priority `MBOX` trap architecture.

---

## 4. Window Size Analysis & Compromise Recommendation

Because workloads are not known when the core hardware configurations are defined, the window size must balance synchronization frequency against per-core BRAM/cache overhead.

### Trade-Off Matrix

| Window Size (16-bit Words) | Byte Size | Strengths | Weaknesses |
| :--- | :--- | :--- | :--- |
| **256–512 words** | 512 B–1 KB | Very small local cache/BRAM footprint; fast to flush or step; low per-step drain cost. | Fills quickly on batch/vector workloads, forcing frequent global quiescence checks. |
| **1K words (Recommended)** | **2 KB** | **Best general compromise:** holds meaningful numerical/data batches while leaving ample local BRAM for I/D caches, stacks, and NoC FIFOs. Aligns cleanly to 8-word bursts (128 lines). | Requires modest cache/write-behind coordination on step. |
| **2K words** | 4 KB | Holds larger tiles/frames per step; amortizes barrier/quiescence overhead well. | Consumes a significant fraction of a lean core's local memory/cache budget. |
| **4K+ words** | 8 KB+ | Coarse-grained batches; infrequent conveyor steps. | Too heavy for high-density multi-core builds; higher dirty-state flush/drain latency per step. |

### Recommended Compromise: `1K Words` (2 KB) with Configurable Active Slice
* **Default Window Size:** **1,024 words (2 KB)** at the top of the participating core's address space, aligned to an **8-word (`BL = 8`) cache/SDRAM burst boundary**.
* **Parameterization:** Keep the window size configurable (`CONVEYOR_WORDS`, e.g., `0` = disabled, `512`, `1024`, `2048`, `4096`) alongside `MEM_WORDS` and cache line parameters.
* **Sub-Window Usage:** Software/firmware can treat a smaller active sub-range as valid data on light workloads while keeping the full 1K-word hardware window available for heavier batch workloads.

---

## 5. High-Value Use Cases with FP16, FP4 / FP4x4, and Vector/Matrix Ops

With **FP16** (1 element per 16-bit word), **FP4 / FP4x4** (four 4-bit E2M1 floats packed into one 16-bit word), and **vector/matrix operations** available in MR4, a 1K-word conveyor window carries dense numerical payloads per step:

* **1K-word capacity:** `1,024` FP16 elements or `4,096` FP4 elements (`1,024` `fp4x4` words).

### Primary Workloads

1. **Tiled Matrix Multiply & GEMM Pipelines:**
   * Weight tiles, activation tiles, or partial-product tiles rotate around a ring of cores.
   * Each core executes local vector/matrix dot-product or MAC operations on its current tile while the next tile is staged, advancing on the global quiescent barrier.
2. **Quantized Tiny-ML / Multi-Layer Neural Inference:**
   * `fp4x4` packs 4× as many values per 16-bit word as FP16, maximizing payload density per conveyor step.
   * Each core in the ring can represent a layer or sub-stage: reading `fp4x4` weights/activations, widening into FP16 or 32-bit accumulators for vector/matrix math, and passing results forward.
3. **Mixed-Precision Promotion / Demotion Stages:**
   * Stage $A$ ingests dense `fp4x4` blocks from SDRAM/NoC; Stage $B$ promotes to **FP16** for higher-dynamic-range vector/matrix math; Stage $C$ narrows/repacks back to `fp4x4` or commits final FP16 results to SDRAM.
4. **Streaming DSP, Filter Banks & Multi-Pass Frame Transforms:**
   * Audio, sensor, or signal frames step around a ring where each core applies a vector FIR pass, windowing function, or spectral stage before shifting the frame to the next core.
5. **Distributed Vector/Matrix Reductions:**
   * Cores accumulate partial vector or matrix reductions into their conveyor slice and rotate the slice around the ring so each core folds in its local contribution at clean quiescent boundaries.

---

## 6. Proposed Configuration Options

To fit cleanly into MR4's per-core configuration model (`CpuConfig` in ROHD/Dart, module parameters in Verilog, and `mr4sim.py`), the Memory Conveyor can be parameterized as follows:

| Parameter | Type / Range | Default | Description |
| :--- | :--- | :--- | :--- |
| `enableConveyor` / `ENABLE_CONVEYOR` | `bool` / `0..1` | `false` / `0` | Enables conveyor participation for the core. **Requires** cached SDRAM/DDR backing mode (disallowed on pure all-BRAM cores). |
| `conveyorWords` / `CONVEYOR_WORDS` | `int` (power of 2, 8-word aligned) | `1024` | Size of the top-of-memory conveyor window in 16-bit words (`512`, `1024`, `2048`, `4096`). |
| `conveyorRingId` / `CONVEYOR_RING_ID` | `int` (`0..N-1`) | `coreId` | Logical position in the conveyor ring (`0` through `N-1`), determining the `i -> (i + 1) % N` neighbor mapping. |
| `conveyorRingSize` / `CONVEYOR_RING_SIZE` | `int` (`>= 2`) | `0` | Total number of cores $N$ in the conveyor ring (`N-1` wraps to `0`). |
| `conveyorTriggerMode` / `CONVEYOR_TRIG_MODE` | enum (`MBOX`, `BARRIER`, `BOTH`) | `BOTH` | Selects how conveyor step requests are initiated (priority `MBOX` trap, global ready/barrier register, or both). |
| `conveyorQuiesceMask` / `CONVEYOR_QUIESCE_MASK` | bitmask | All active units | Selects which local subsystems (core LSU, I/D cache controller, write-behind queue, vector/matrix engine) must report idle before asserting local `conveyor_ready`. |

### Derived Address Constants
* **Conveyor Base Address:** $\text{CONVEYOR\_BASE} = \text{MEM\_WORDS} - \text{CONVEYOR\_WORDS}$ (or logical top of the core's mapped address space).
* **Conveyor Top Address:** $\text{CONVEYOR\_TOP} = \text{MEM\_WORDS} - 1$.

---

## 7. Open Questions & Design Decisions to Resolve

1. **Physical Backing & Coherency Mechanics on Step:**
   * When the belt advances, does the conveyor rotate **logical base offsets in SDRAM** (zero-copy remapping via the cache/SDRAM controller, requiring dirty D-cache lines in the conveyor range to be invalidated/flushed on step), or does it physically copy/swap cached lines?
2. **Dirty Line Policy at Step Boundary:**
   * If a core writes to its conveyor window in D-cache before a step, must dirty lines in `[CONVEYOR_BASE .. CONVEYOR_TOP]` drain through the write-behind queue to SDRAM before `conveyor_ready` asserts, or can dirty ownership transfer directly?
3. **Global Quiescence Protocol & Deadlock Avoidance:**
   * How is the global "not mid-operation" signal aggregated across the ring—via a dedicated wired `AND` reduction (`all_cores_quiescent`) in top-level RTL, or via a coordinator core / priority `MBOX` barrier protocol?
   * What prevents circular waits if Core $A$ is stalled waiting on a NoC FIFO from Core $B$ while Core $B$ is waiting for the conveyor to advance?
4. **Core 0 Wrap-Around Role (`N-1 -> 0`):**
   * In systems where `Core 0` acts as a coordinator, host/UART bridge, or SDRAM/cache manager, is `Core 0` a full compute stage in the ring or a producer/sink endpoint for the belt?
5. **Stack Placement Interaction:**
   * Standard MR4 software conventions place `RSP` and `ASP` near `MEM_WORDS - 1`. On conveyor-enabled cores, stacks must be anchored below `CONVEYOR_BASE` (`CONVEYOR_BASE - 1`) so stack pushes never collide with the rotating conveyor window.
6. **Multiple Independent Rings:**
   * Should a multi-core SoC support only one global conveyor ring, or allow multiple independent rings (e.g., separate rings for weights vs. activations, or separate sub-clusters)?