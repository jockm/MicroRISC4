# Road to the MicroRISC4 Pocket Supercomputer: Mesh of Meshes (256 → 65,536 → 16.7M → 4.29B Cores)

> **Status:** Living Architectural Blueprint (Phase 4 Track M builds Tier 1 — the 256-core **MR4 Node**; Phase 5+ builds Tier 2 **Clusters** and Tier 3 **Mega Clusters**; Tier 4 **Giga Clusters** are a future horizon note outside current implementation scope).
> **Related Documents:** [Roadmap_Phase4.md](Roadmap_Phase4.md) (Phase 4 Track M) · [microrisc4_spec.md](microrisc4_spec.md) · [Engineering_Playbook.md](Engineering_Playbook.md)

---

## 1. Vision: A Thinking Machines CM-1/CM-2 in Your Pocket

In 1985, Danny Hillis and Thinking Machines built the **Connection Machine CM-1** — a room-sized, multi-million-dollar cube housing **65,536** tiny bit-serial processors connected in a scalable message-passing hypercube/mesh.

MicroRISC4 is uniquely positioned to realize the modern spiritual successor to the Connection Machine and the INMOS Transputer: a **Pocket Supercomputer** built from ultra-lean, 4-register, 16-bit CSP message-passing cores where each tile occupies **~0.02 mm²** at 7 nm (`mr4_mesh_tile_asap7`: `96 × 215 µm`, `4 KB` local SRAM, 5-port XY router, `1.64 GHz` verified in Phase 3!).

Because every MicroRISC4 core is strictly **distributed-memory** (private local SRAM, zero cache-coherency directory overhead, zero global bus contention) and communicates via hardware **CSP channels + Trap 14 doorbells**, the architecture has **no shared-memory scaling wall**. Scaling from 16 cores to **65,536** (and beyond to **16.7 million**) becomes a clean problem of **hierarchical addressing, boundary gateway routers, credit-based off-chip links, broadcast boot, and fault tolerance**.

---

## 2. The Hierarchical "Mesh of Meshes" Scaling Ladder

```text
Tier 0: MR4 Tile         1 core          (1 × 1)          4–8 KB L1 SRAM  + 128 KB DRAM   ~0.02 mm² @ 7nm
   │  (16 × 16 on-die 2D Mesh/Torus)
   ▼
Tier 1: MR4 Node       256 cores        (16 × 16 tiles)   1–2 MB L1 SRAM  +  32 MB DRAM   ~8.4 mm² die @ 7nm
   │  (16 × 16 off-chip SerDes/UCIe 2D Torus or Dragonfly)
   ▼
Tier 2: MR4 Cluster  65,536 cores       (256 Nodes)      256–512 MB SRAM  +   8 GB DRAM   Pocket / Paperback Board
   │  (256 Clusters via optical / backplane Dragonfly / 3D Torus)
   ▼
Tier 3: Mega Cluster 16,777,216 cores   (256 Clusters)    64–128 GB SRAM  +   2 TB DRAM   Desktop Cube / Rack
   │  (Future Horizon — out of current scope: 256 Mega Clusters via optical fabric)
   ▼
Tier 4: Giga Cluster 4,294,967,296 cores (256 Mega Cl.)    16–32 TB SRAM  + 512 TB DRAM   Exascale Room / Datacenter
```

### Scale & Extrapolated Silicon Projections (Anchored to Phase 3 7 nm ASAP7 Measurements)

> *Baseline anchor:* Our verified Phase 4 7 nm ASAP7 256-core **`mr4_node256_top`** (`16×16 = 256` tiles, `1 MB` SRAM) closed 2-level hierarchical RTL-to-GDSII (`273 MB`, **`0` DRC**, **`0` antenna**, **`6_final_lec` PASS**) at **`9.15 mm²`**, **`2.48 GHz` tile / `962 MHz` chip** (`246.4 GIPS` @ **`2.45 W`** = **`100.6 GIPS/W`**, `0.27 W/mm²`; **`6.30 W`** @ `2.48 GHz` = `0.69 W/mm²`), building on Phase 3's 16-tile `0.52 mm²` `mr4_mesh16_top_asap7`. Under Phase 5 Track Q (`2.5–3.5 GHz` inter-supertile closure) or low-voltage DVFS (`0.55 V` efficiency mode):

| Tier | Topology | Total Cores | On-Die L1 SRAM | Full 64K-Word Backing DRAM | Est. Silicon / Form Factor (7 nm) | Est. Peak Throughput (`1.0 GHz` / `0.55 V` eff.) | Est. Power (DVFS `0.55 V` eff.) |
| :--- | :--- | ---: | ---: | ---: | :--- | ---: | ---: |
| **Tier 0: MR4 Tile** | 5-port XY Router | **1** | `4–8 KB` | **`128 KB`** (`64K` words) | `0.021 mm²` | `1.0 GIPS` | `~5 mW` |
| **Tier 1: MR4 Node** | `16×16` 2D Mesh/Torus (1 die) | **256** | `1–2 MB` | **`32 MB`** (1× LPDDR4X/5 or HyperRAM) | **`~8.4 mm²`** (`2.1 × 4.0 mm` die) | **`256 GIPS`** (`0.25 TIPS`) | **`~1.5 W`** *(typ `~5 W` @ `0.77 V`)* |
| **Tier 2: MR4 Cluster** | `16×16` Nodes (4× 64-Node chiplets / interposer or 4 stacked PCBs) | **65,536** | `256–512 MB` | **`8 GB`** (smartphone-class LPDDR5 / HBM2E) | **`~21.5 cm²`** silicon (pocket / paperback chassis) | **`65.5 TIPS`** | **`~100–350 W`** *(compact vapor-chamber / liquid)* |
| **Tier 3: Mega Cluster** | `256` Clusters (Dragonfly / Optical Torus) | **16,777,216** | `64–128 GB` | **`2 TB`** (`256 × 8 GB` DRAM) | `1–2` standard 42U racks (or desktop 16-Cluster mini-cube = `1M` cores!) | **`16.8 PIPS`** | `~25–85 kW` |
| **Tier 4: Giga Cluster** *(Future Horizon)* | `256` Mega Clusters *(out of current scope)* | **4,294,967,296** (`2^32`) | `16–32 TB` | **`512 TB`** (`256 × 2 TB` DRAM) | Multi-rack / exascale hall | **`4.29 EIPS`** | `~6–20 MW` |

*(Note: At 130 nm `ihp-sg13g2`, 1 tile with `4 KB` real hard SRAM is `0.64 mm²`, so a single `10 × 10 mm` 130 nm shuttle reticle fits ~`100–128` tiles, and a `2×2` or `4×4` board of 130 nm chiplets makes an accessible real-silicon multi-Node demonstrator!)*

---

## 3. Solving the 255-Node Addressing Ceiling: Hierarchical Addressing

Today, `NOC_DST_CORE` (`0x0021`) uses an 8-bit core ID (`0..255`), which happens to be **the exact natural size of a Tier 1 `16×16` MR4 Node (`{tile_y[3:0], tile_x[3:0]}`)**!

To scale beyond 256 cores **without breaking MicroRISC4's 16-bit minimalist ISA**, we extend addressing cleanly in three nested tiers:

### 3.1 Tier 1 — Intra-Node (`256` Cores, 8-Bit Fast Path)
```text
dst_local[7:0] = { tile_y[3:0], tile_x[3:0] }
```
- **Zero ISA changes.** Every tile inside an MR4 Node is addressed by 1 byte (`0x00..0xFF`).
- On-die 5-port `Mr4MeshRouter` routes purely on `tile_x` then `tile_y` (dimension-ordered XY, 1 cycle/hop, max 30 hops corner-to-corner on Mesh, max 16 hops on Torus).
- `tile_id = 0xFF` *(or a dedicated `NOC_CTRL.b0` multicast bit so tile `(15, 15)` remains individually addressable!)* enables hardware broadcast waves.

### 3.2 Tier 2 — Intra-Cluster (`65,536` Cores, Single 16-Bit Word!)
**The Architectural Sweet Spot:** `256 Nodes × 256 Cores = 65,536 Cores = 2^16` — **a full Cluster address fits inside ONE native 16-bit MicroRISC4 register!**

```text
NOC_DST_CORE (0x0021) [15:0]:
┌───────────────────────┬───────────────────────┐
│   node_id [15:8]      │   tile_id [7:0]       │
│ node_y[3:0] node_x[3:0]│ tile_y[3:0] tile_x[3:0]│
└───────────────────────┴───────────────────────┘
```
- **Local vs. Remote Check (1 Comparator!):** Every tile knows its own `my_node_id[7:0]` (strapped at chip pins or programmed during Cluster boot).
  - If `dst[15:8] == my_node_id` (or `dst[15:8] == 0x00` in single-Node compatibility mode): route normally inside the local `16×16` Node!
  - If `dst[15:8] != my_node_id`: the on-die router routes the packet to the **Edge Gateway Port** matching the inter-Node XY direction (`node_x` first → East/West die edge, then `node_y` → North/South die edge)!
- **Zero CPU Datapath Widening:** `NOC_DST_CORE` is ALREADY a 16-bit MMIO register (`0x0021`)! Existing 16-bit pointers/words hold a full 65,536-core destination directly.
- **Clean `chan` Handle Evolution for ACT4:**
  - Today `chan` uses bit 15 to distinguish data FIFO vs. MBOX Trap 14.
  - For 65,536-core Clusters, move the MBOX flag out of the 16-bit address into a separate send opcode/MMIO (`NOC_MBOX_SEND` `0x0025` already exists as a separate MMIO port!) or represent a cluster channel as a 2-word `type cchan { u16 dst; u16 flags; }` (or keep 1-word `chan` for 65K data channels + `send_mbox(ch, val)` for Trap 14 doorbells — **zero bit-stealing, full 65,536 addresses in 1 word!**).

### 3.3 Tier 3 & Tier 4 — Mega Cluster (`16.7M` Cores) & Future Giga Cluster (`4.29B` Cores, Exact 32-Bit Two-Word Addressing!)
Beyond `65,536` cores, a flat single-word address is no longer enough. Rather than widening every on-die router wire to 32+ bits (which would bloat the tiny `0.02 mm²` tiles!), Mega Clusters — and eventually **Giga Clusters** (`256` Mega Clusters = `256^4` = **`4,294,967,296` cores = exact `2^32`**!) — share one clean 2-word (32-bit) **Hierarchical Domain Wormhole Encapsulation**:

```text
NOC_DST_CLUSTER (0x0064) [15:0]:   { mega_id[7:0],    cluster_id[7:0] }
NOC_DST_CORE    (0x0021) [15:0]:   { node_id[7:0],    tile_id[7:0]    }
                                   ─────────────────────────────────────
Full 32-bit Giga-Cluster address:  4 bytes = 4,294,967,296 unique MR4 cores!
```

1. **On-Die Tiles stay 16-bit!** Add a single optional MMIO register **`NOC_DST_CLUSTER` (`0x0064`, 16-bit)** (default `{my_mega_id, my_cluster_id}`; placed at `0x0064` because `0x002B` is assigned to `NOC_BCAST_SEND` and `0x002C–0x002F` to Memory Conveyor `CONV_*`).
2. **Header-Flit Injection Only on Cross-Cluster / Cross-Mega-Cluster Traffic:**
   - Intra-Node & Intra-Cluster traffic (`NOC_DST_CLUSTER == {my_mega_id, my_cluster_id}`): **1-flit zero-overhead packets** (identical to Tier 1/2!).
   - Cross-Cluster / Cross-Mega-Cluster traffic: the tile's NI emits a **2-flit wormhole packet** (`NOC_DST_CLUSTER` + `NOC_DST_CORE` + payload):
     - Local Node routes the packet to the **Cluster Border Gateway**.
     - **Cluster Border Gateway** routes on `cluster_id[7:0]` inside the Mega Cluster (or forwards to the **Mega-Cluster Optical Gateway** if `mega_id[7:0] != my_mega_id` in a future Giga Cluster), stripping each outer domain header on arrival so the receiving Node sees a standard Tier-2 packet!
3. **Future Horizon Note (Giga Clusters — Out of Current Scope):** While Giga Clusters (`256` Mega Clusters = `4.29B` cores, `512 TB` private backing DRAM, `4.29 EIPS` @ 1 GHz) are explicitly outside immediate implementation scope, splitting `NOC_DST_CLUSTER` (`0x0064`) into `{mega_id[7:0], cluster_id[7:0]}` from day one means the register ABI and packet format scale all the way to **4.29 billion cores** with **zero future breaking changes**!

---

## 4. Full 64K-Word (`128 KB`) Private Memory Architecture per Core (L1 Cache + Backing DRAM)

**Design Guarantee:** Every single MicroRISC4 core — whether inside a 256-core Node, a 65,536-core Cluster, or a 16.7M-core Mega Cluster — retains access to its **full architectural 64K-word (`128 KB`, `0x0000–0xFFFF`) private address space**, preserving 100% binary compatibility with Mr OS, `worker_stub.asm` (`RSP = 0xFEFF`, `ASP = 0xFAFF`), `XI.PRG`, `ASM.PRG`, `ACT4C.PRG`, and all ACT4 userland apps.

### 4.1 Why Full `128 KB` per Core Scales Effortlessly
- **Per Tile (`1` core):** `65,536 words × 2 bytes = 128 KB`.
- **Per Node (`256` cores):** `256 × 128 KB = 32 MB` exact!
  - Physical DRAM address inside a Node is a simple concatenation with **zero page-table or TLB overhead**:
    ```text
    dram_word_addr[23:0] = { tile_id[7:0], cpu_word_addr[15:0] }  // 16M words = 32 MB
    ```
  - Because each tile owns a strictly disjoint `128 KB` partition in DRAM, **zero cross-core cache coherency protocol is needed** — just like our hardware-proven `SdramCacheCluster` (`hdl/mr4/lib/cache_controllers.dart`) on ULX3S-85F!
- **Per Cluster (`65,536` cores):** `65,536 × 128 KB = 8 GB` total backing DRAM — equivalent to a single smartphone's LPDDR5 package or a single HBM2E stack!
- **Per Mega Cluster (`16,777,216` cores):** `16,777,216 × 128 KB = 2 TB` total DRAM (`256 × 8 GB`), completely standard for a modern 1-rack system.

### 4.2 Tile Memory Hierarchy & Perimeter Memory Controllers
Each tile's on-die `4–8 KB` SRAM operates in **hybrid scratchpad + write-back L1 cache** mode (extending our existing `ICache` + `DCache` design):
1. **Zero-Wait Local Low RAM (`0x0000–0x03FF` = `2 KB`):** Direct-mapped in tile SRAM (vectors, `RSP`/`ASP` fast area, `worker_stub`, hot scratchpad).
2. **Write-Back L1 I/D-Cache (`2–6 KB` of tile SRAM, 8–16 word cache lines):** Absorbs `95–99.5%` of instruction fetches and data accesses to `0x0400–0xFFFF` at full core clock (`1–2+ GHz`).
3. **Quadrant Perimeter DRAM Controllers (`N`, `S`, `E`, `W` edges of each Node):**
   - Each of the 4 die edges hosts a lightweight memory gateway serving its nearest **`64`-core quadrant (`8 MB` slice)** over a dedicated mesh virtual channel **`VC_MEM`** (strictly separate from `VC_DATA` and `VC_CTRL` so DRAM refills can never deadlock against CSP traffic).
   - Average L1-miss round-trip inside a Node is only **`~4` mesh hops** + DRAM latency.
   - **Technology options per Node:**
     - *Low-cost / PCB prototype:* 1× 16-bit **LPDDR4X** (`6.4–8.5 GB/s`, `256 MB–2 GB`) or 2–4× **Octal HyperRAM / PSRAM** (`1–2 GB/s`, ultra-low pin count!).
     - *High-bandwidth Pocket Supercomputer:* 2–4× **LPDDR5 / LPDDR5X** channels (`50–100 GB/s`) or 2.5D-interposer **HBM2E/HBM3** (`400+ GB/s` shared across a 16-Node or 64-Node interposer!).
4. **Bonus Bulk Shared-Storage Window:** Because modern LPDDR4X/LPDDR5 dies start at `256 MB–4 GB` (8×–128× larger than a Node's `32 MB` private core backing!), the surplus DRAM capacity per Node can optionally be exposed as a **Node-level bulk RAM disk / dataset store** via an MMIO DMA window (`0x0040+`) for huge weights, meshes, or in-memory FAT32 volumes.

---

## 5. Interconnect Architecture: Bridging On-Die Meshes to Multi-Chip Clusters

### 5.1 Node Perimeter Gateway Routers (Edge Concentration)
A `16×16` MR4 Node has `16` mesh links exiting each of its 4 edges (`64` perimeter ports total × ~`40` wires = `2,560` raw wires — far too many pins for a cheap package!).

**Solution: 4-to-1 / 16-to-1 Edge Concentration + High-Speed SerDes / UCIe Links**
- Along each of the 4 die edges (N, S, E, W), a **Perimeter Gateway Ring/Concentrator** multiplexes the 16 edge tile exits onto **2–4 high-speed off-chip lanes** per direction:
  - **Chiplet / Silicon Interposer (Best for Pocket Supercomputer):** **UCIe** or **BoW (Bunch of Wires)** parallel die-to-die links (`16–32 Gbps/mm` shoreline density, `< 0.5 pJ/bit`, `< 5 ns` chip-to-chip latency — nearly indistinguishable from on-die hops!).
  - **Low-Cost PCB / FPGA Prototype:** Differential **LVDS / SerDes** (`1–10 Gbps` per pair, 8b/10b or 64b/66b framing, 4–8 differential pairs per N/S/E/W side = `32–64` signal pins per Node package!).
- **Credit-Based Virtual Channel (VC) Flow Control:**
  - Off-chip links have multi-cycle flight time (`5–30` cycles), so simple 1-cycle `valid/ready` backpressure wastes link bandwidth.
  - Replace perimeter `ready` with **credit counters** (`8–16` flit credits per VC) returned asynchronously in reverse link frames, maintaining **100% full-duplex line rate**.

### 5.2 Topology Trade-Offs by Tier

| Tier | Recommended Topology | Diameter (Hops) | Deadlock Prevention | Why This Topology Wins |
| :--- | :--- | :---: | :--- | :--- |
| **Tier 1 (256-Core Node)** | **16×16 2D Folded Torus** *(or 2D Mesh)* | `16` (Torus) / `30` (Mesh) | **2-VC Dateline** (Torus) or **XY** (Mesh, 1 VC!) | Planar, uniform short wires, `16×` bisection bandwidth, trivial 2-level hierarchical ORFS floorplan (`4×4` of `4×4` super-tiles). |
| **Tier 2 (256-Node Cluster = 65K Cores)** | **16×16 2D Torus** *(4× 64-Node stacked boards)* or **4×4×16 3D Torus** | `16` Node hops (2D) / `12` Node hops (3D) | **2-VC Bubble / Dateline** + Escape VC | 3D Torus maps cleanly onto **4 stacked 8×8 Node PCBs** connected vertically by high-density mezzanine connectors — literally a **pocket cube**! |
| **Tier 3 (256-Cluster Mega Cluster = 16M Cores)** | **Dragonfly** *(all-to-all local groups + optical global links)* | **`<= 3` optical hops** between ANY of 16M cores! | **2–3 VCs** (Minimal + Valiant UGAL adaptive routing) | Avoids long-cable cost of high-dimensional tori; minimizes expensive optical transceivers while delivering full global bisection bandwidth. |

### 5.3 Preventing Deadlock Across Tiers
- **Rule 1 (Strict Hierarchical Acyclicity):** Route strictly `Cluster → Node → Tile` (never re-enter a higher tier once descending into a destination Node!).
- **Rule 2 (Escape Virtual Channel):** Every Torus or adaptive Dragonfly router keeps **VC0 as a strictly ordered Escape VC** (dateline/bubble XY or minimal Dragonfly) so even under 100% saturation, packets can never deadlock.
- **Rule 3 (Protocol-Level Request/Reply Separation):** Separate **Data FIFO (`VC_DATA`)** from **Priority Doorbell/MBOX (`VC_CTRL`)** across gateways so a core blocked trying to send data can STILL receive a Trap 14 control/kill/syscall doorbell!

---

## 6. Physical Packaging, Pinout, Board Layout & Vertical Power Delivery

With the 256-core 7 nm ASAP7 `mr4_node256_top` die physically closed at **`9.152 mm²`** (`2.20 × 4.16 mm`, `0.77 V`, `2.45 W` @ `962 MHz` / `6.30 W` @ `2.48 GHz`) and single-core 7 nm `SLVT` silicon closed past **`5.14 GHz`**, we can size a real cluster-ready packaged chip, its PCB footprint, and its power-delivery network directly from measured post-route silicon numbers.

### 6.1 Cluster-Ready 256-Core Node Pinout (`FBGA-256`)
While the Stage PS-1 standalone test die (`mr4_node256_top`) exposes only **20 signal pins** (`clk`, `rst_n`, `uart_rxd`, `uart_txd`, `debug_pc[15:0]`), a full Stage PS-2 cluster Node with N/S/E/W perimeter SerDes gateways and private backing DRAM fits cleanly in a thumbnail-sized **`FBGA-256` (`16×16` ball grid, `0.65–0.8 mm` pitch = `11×11 mm` to `14×14 mm`)**:

| Ball Group | Ball Count | Placement & Engineering Basis |
| :--- | :---: | :--- |
| **N/S/E/W Node-to-Node Interconnects** | **`32 – 64`** | 2–4 TX + 2–4 RX high-speed differential SerDes/LVDS pairs per edge (`4–10 Gbps/lane`, embedded 8b/10b or 64b/66b clock, credit-based flow control = `~8–32 GB/s` aggregate per Node). Placed strictly on matching N/S/E/W perimeter edges so adjacent BGAs connect **East→West and South→North straight across with zero trace crossings**. |
| **Private Backing DRAM (`32 MB+`)** | **`26 – 38`** | Either 2× Octal HyperRAM/PSRAM channels (`26` pins, `~2 GB/s`) or 1× 16-bit LPDDR4X/LPDDR5 channel (`34–38` pins, `6.4–12.8 GB/s`) backing `128 KB` private RAM per core. |
| **System, Boot & Debug** | **`16 – 22`** | `CLK_IN±` (2, diff ref clock to on-die PLL), `RST_N` (1), `BOOT_MODE[1:0]` (2), `UART_TX/RX` (2), `QSPI` boot flash (6), `JTAG` (`TCK/TMS/TDI/TDO`, 4), optional `NODE_ID` strap or mesh auto-enumeration (0–4). |
| **`VDD_CORE` (`0.77 V`)** | **`40 – 60`** | Checkerboard center grid directly beneath the `9.15 mm²` die (flip-chip C4 bumps feed directly into the `M9` PDN grid; budgeted at `~0.20–0.25 A` per `VDD`/`VSS` pair for `< 2%` `L·di/dt` droop). |
| **`VSS` (Ground)** | **`60 – 85`** | Interleaved in the center core array plus `~1` ground-shield ball per SerDes/DRAM differential pair (`GSSG` / `GSG` return paths). |
| **`VDD_IO` (`1.8 V`) & `VDD_SERDES/PLL`** | **`14 – 20`** | Perimeter I/O rail (`8–12`) plus quiet analog islands (`6–8`) for PLL and SerDes transceivers. |
| **Total Package** | **`~196 – 256` balls** | **`FBGA-256`** (`11×11 mm` to `14×14 mm` — roughly half power/ground, half perimeter signals). |

### 6.2 Packaging & Chip-to-Chip Spacing Options (`16 × 16` = 65,536-Core Cluster)

| Assembly Approach | Die / Package Size | Inter-Chip Gap (Pitch) | `16 × 16` Cluster Footprint (`65,536` Cores) | Key Trade-Offs |
| :--- | :---: | :---: | :---: | :--- |
| **Tight PCB (`FBGA-256` + backside DRAM & PoL)** | `14 × 14 mm` BGA | **`3 – 4 mm`** (`17–18 mm` pitch) | **`~280 × 280 mm`** (`~11" × 11"`, square motherboard) | Shortest SerDes traces; 0201 decoupling caps, backing DRAM (or PoP stacked), and 48 V→0.77 V VRM modules mount directly on the **backside of the PCB**. Meets ≥ 3 mm BGA hot-air rework clearance. |
| **Serviceable PCB (`FBGA-256`, top-side parts)** | `14 × 14 mm` BGA | **`6 – 8 mm`** (`20–22 mm` pitch) | **`~320 × 350 mm`** (`~12.5" × 14"`, 1U blade / E-ATX) | Leaves routing streets for top-side DRAM/inductors, easier probing, and heavy power busbars. |
| **Silicon Interposer / Chiplet (UCIe / BoW)** | `2.2 × 4.16 mm` bare die | **`0.3 – 0.5 mm`** micro-bump gap | **`~42 × 74 mm`** (**smaller than a credit card!**; `4×4` = 4K cores is **`~11 × 19 mm`**!) | True *pocket* supercomputer density (`~160–256` micro-bumps/die, `< 5 ns` chiplet hops, `> 100 GB/s` per edge); higher NRE/packaging cost. |

### 6.3 Cluster Power Scaling & Delivering `4,000 – 5,000 A` at `0.77 V` Without Melting
Scaling our exact OpenROAD `0.77 V` Node measurements (`2.45 W` / `3.2 A` @ `962 MHz`, `6.30 W` / `8.2 A` @ `2.48 GHz`, and `~12.3–15.4 W` / `16–20 A` @ `4–5 GHz SLVT` turbo) across all **`256` Nodes (`65,536` cores)** highlights both the raw current challenge at `0.77 V` and the dramatic `P ∝ C·V²·f` operating envelope of the exact same board:

| Cluster Operating Mode (`256` Nodes = `65,536` Cores) | Per-Node Power / Current (`0.77 V`) | Cluster Core Current (`@ 0.77 V`) | `48 V` Board Input Current | Total Cluster Power | Aggregate Compute | Cooling & Supply Class |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| **`1.0 GHz` RVT** *(efficiency mode)* | `2.45 W` / `3.2 A` | **`~815 A`** | **`~13 A`** | **`~627 W`** | **`65 TIPS`** | Standard air-cooled gaming PC PSU (`~0.8 W/cm²` on `28×28 cm` board) |
| **`2.5 GHz` RVT** *(balanced)* | `6.30 W` / `8.2 A` | **`~2,100 A`** | **`~34 A`** | **`~1.61 kW`** | **`164 TIPS`** | Single 120 V / 15 A wall outlet + flat cold plate (`~2.0 W/cm²`) |
| **`5.0 GHz` SLVT Turbo** *(peak)* | `~15.4 W` / `20 A` | **`~5,120 A`** | **`~82 A`** | **`~3.94 kW`** | **`~327 TIPS`** | 240 V / 20 A feed + liquid cold plate (1U AI server tray, `~5.0 W/cm²`) |

**How real hardware delivers `5,000 A` at `0.77 V` cleanly (same architecture as NVIDIA Blackwell, Google TPU & Cerebras):**
1. **Never route `0.77 V` laterally across the motherboard:** At `5,000 A`, even `0.1 mΩ` of copper plane resistance would drop `0.5 V` and burn `2.5 kW` in the PCB!
2. **Distribute power across the board at `48 V` DC:** Even at full `3.94 kW` turbo, the board input is only **`~82 A` at `48 V`** (two routine 6 AWG cables, minimal `I²R` plane loss).
3. **Vertical Point-of-Load (`48 V → 0.77 V`) conversion directly under the chips:** Compact multi-phase PoL VRM modules mount on the **backside of the PCB** directly beneath each `2×2` or `4×4` group of Nodes. Each high-current `0.77 V` loop travels only **`~2 mm` straight up** through dense stitched PCB power/ground vias directly into the `VDD_CORE`/`VSS` BGA balls above it — eliminating lateral IR drop and inductance.
4. **Uniform low heat flux:** Because power is spread across `256` tiny dies over `~780–1,100 cm²`, even `3.94 kW` turbo is only **`~3.6–5.0 W/cm²`** board-average (far gentler than a `100+ W/cm²` monolithic GPU hotspot), making a single flat vapor-chamber or direct-to-chip liquid cold plate across the array straightforward.

---

## 7. System Mechanics at 65,536+ Cores

### 7.1 Hardware Spanning-Tree Boot Broadcast
Loading a `4 KB` kernel into `65,536` cores sequentially over a single host UART/PCIe link would take `256 MB` of serial traffic.
- **Hardware Multicast Wave (`MCAST` flag):**
  - When a Gateway or Tile receives a packet tagged `BOOT_MCAST`:
    1. It writes the payload word into its own local SRAM loader (via `worker_stub` or hardware DMA loader).
    2. Simultaneously, it forks a copy **East** (if `x < W-1`) and, on column `x == 0`, **South** (if `y < H-1`) — a deterministic zero-duplicate 2D spanning tree!
  - At Cluster level, the same spanning-tree wave broadcasts across all `256` Nodes simultaneously.
  - **Result:** All **65,536 cores** receive an identical `4 KB` SPMD kernel in **`~2,048` payload cycles + `~60` wave-propagation hops = `< 50 µs` @ 100 MHz**!
  - Individual per-core data shards (`scatter`) follow via parallel hierarchical trees.

### 7.2 Hardware Barrier & Collective Reduction Tree
Software point-to-point barriers (`65,535` messages to Core 0) create massive hot-spot congestion.
- **Recursive-Doubling / Tree Collectives:**
  - Each Node elects its local coordinator `(0, 0)` which aggregates all 256 local tiles via an 8-step binary tree inside the Node (`~24` cycles), then participates in an 8-step inter-Node binary tree across the 256-Node Cluster (`~200` cycles).
  - Optional **1-bit Hardware Wired-AND / Tree Barrier Pin** per Node edge completes a full **65,536-core global barrier in `< 100 ns`**!
  - Hardware/firmware collectives exposed in `lib/csp_cluster.a4`: `csp_barrier()`, `csp_bcast(root, val)`, `csp_allreduce_sum(val)`, `csp_allreduce_max(val)`.

### 7.3 Yield, Fault Tolerance & Self-Healing Routing
At `65,536` cores across `256` dies, manufacturing defects and soft errors are inevitable.
1. **Die-Level Spare Column (`17×16` → `16×16` logical):** Adding 1 spare column (+6% area) with eFuse/configuration bypass fuses lets a Node with up to 16 faulty tiles remap cleanly to a perfect logical `16×16` grid — boosting wafer yield dramatically.
2. **Cluster-Level Health Map & Bypass Routing:** During boot, each Node runs a 1 ms self-test (SRAM march + ALU + local mesh loopback) and reports a 16-word health bitmap upstream. Dead Nodes are marked in neighbors' 256-bit bypass tables, and Gateway routers deflect packets around dead Nodes via turn-model adaptive routing.
3. **Lightweight ECC / Parity:** Protect SRAM words (notice `fakeram7_2048x39` ALREADY has 39 bits = `2×16-bit + 7-bit SECDED ECC`!) and CRC-8/16 on off-chip SerDes frames with hardware link-level retry.

---

## 8. Programming Model: Hierarchical CSP & SPMD ACT4

Writing software for `65,536` cores must feel as joyful as writing a 4-core ACT4 program on ULX3S:

```c
import "csp_cluster.a4";

void main(void) {
    u16 nid = csp_node_id();      // 0..255  (Node (nx, ny))
    u16 tid = csp_tile_id();      // 0..255  (Tile (tx, ty))
    u16 gid = (nid << 8) | tid;   // 0..65535 global core ID!

    // Local stencil exchange with 4 neighbors (transparently crosses Node edges!)
    send(chan_east_global(), my_val);
    u16 w = recv(chan_west_global());

    // Global 65,536-core sum reduction in O(log2 65536) = 16 tree steps!
    u16 total = csp_allreduce_sum(my_val + w);
    csp_barrier();
}
```
- **Two Composable Execution Modes:**
  1. **SPMD (Single Program, Multiple Data):** Broadcast 1 kernel to all 65,536 cores via hardware boot wave; cores specialize by `(cluster_id, node_id, tile_id)` for cellular automata, PDE/CFD stencils, neural-net systolic arrays, ray tracing, SAT/combinatorial search, and Monte Carlo simulations.
  2. **Hierarchical Mr OS Super-Cluster:** Node 0 Core 0 runs Mr OS (storage, console, job scheduler); Node coordinators `1..255` act as lightweight sub-schedulers allocating slices of 16, 64, or 256 cores via `spawn_group(n, "/bin/job.prg")`!

---

## 9. Phased Implementation Roadmap (Post-Phase 4)

Each stage is independently verifiable in software/Verilator/FPGA long before taping out a single multi-chip board:

- [x] **Stage PS-1: 256-Core MR4 Node (`16×16`) — *Phase 4 Track M***
  - Built 2-level hierarchical `mr4_mesh_tile_256` → `mr4_supertile_4x4` → `mr4_node256_top`, hardware boot broadcast wave (`30` cycles `(0,0)→(15,15)`), full-chip Verilator 256-core simulation (`PASS`, `160/320 GB/s` bisection), and 7 nm ASAP7 physical closure (`9.15 mm²`, `1 MB` SRAM, `273 MB` `6_final.gds`, **`0` DRC** across all 3 levels, `2.48 GHz` tile / `962 MHz` chip, `2.45 W` @ `962 MHz` = `100.6 GIPS/W` / `6.30 W` @ `2.48 GHz`).
- [x] **Stage PS-2: 16-Bit Hierarchical Cluster Addressing & Gateway Router RTL (`Mr4NodeGateway`)**
  - Extended `Mr4MeshRouter` + `Mr4MeshTile` with opt-in `enableClusterRouting` (`{node_id, tile_id}` XY/Torus routing, auto-widened `CPUID`/`NocRouterNi`), added 2-VC credit-based N/S/E/W `Mr4NodeGateway` edge concentrators with strict `VC_CTRL` priority & pure-XY lane dispatch (`dst_tile_x` on N/S, `dst_tile_y` on E/W), and verified both a 64-router 4-Node fabric (`node_gateway_test.dart` **3/3**) and a **4-Node 16-core full-CPU cluster** (`cluster4_cpu_test.dart` **PASS**, unmodified `node256_boot.asm` → `NODE256 PASS` over UART).
- [x] **Stage PS-3: Multi-FPGA Mini-Cluster Hardware Prototype (Live 4-Board LVDS/SPI-Link Mesh)** *(RTL & Guide Built — Awaiting Hardware)*
  - Built 6-wire CRC-8/ATM framed `Mr4SerialGatewayLink` bridge (`hdl/mr4/lib/mr4_serial_gateway_link.dart`, `serial_gateway_link_test.dart` **3/3** incl. 2-board full-duplex `Mr4NodeGateway` loopback) and [PocketSupercompute_Multi_FPGA_Cluster_Guide.md](PocketSupercompute_Multi_FPGA_Cluster_Guide.md) covering wiring, `node_id` strapping, builds, and bring-up tests for ULX3S-85F / Colorlight 5A-75B boards.
- [x] **Stage PS-4: Fast C++/Rust Behavioral 65,536-Core Cluster Simulator (`mr4cluster_sim`)**
  - Built zero-dependency multi-threaded Rust simulator (`tools/mr4cluster_sim/`) + `lib/csp_cluster.a4` collectives library. Verified at full **65,536-core** scale (`16×16` Nodes × `16×16` Tiles): `1,048,576` insns in `113.8 ms` (`9.2 MIPS`, 8 threads), 4 KB boot wave `2,258` virtual cycles, 16-step `allreduce_sum` **PASS** (`avg_hops=2.13`, `max_hops=8`, `226` cycles).
- [x] **Stage PS-5: Tier 3 Mega-Cluster Wormhole Encapsulation & Dragonfly Simulation**
  - Implemented `NOC_DST_CLUSTER` (`0x0064`) 32-bit `GigaAddr`, 1-flit/2-flit header-stripping Border Gateways, UGAL adaptive Dragonfly routing, and fault bypass in `tools/mr4cluster_sim/src/dragonfly.rs` (`--dragonfly-selftest`). Verified **`200,000/200,000` delivered (`100%`, `0` drops)** across `18/120` killed optical links + `4` dead nodes (`avg_hops=2.33`, `max_hops=3`, `10.5 ms`).
- [x] **Stage PS-6: Pocket Supercomputer Hardware Target (130 nm / 28 nm / Chiplet Demonstrator)** *(v1 Spec Complete)*
  - Published [PocketSupercompute_Carrier_PCB_Spec.md](PocketSupercompute_Carrier_PCB_Spec.md): `2×2` carrier PCB (`~100×100 mm`, 4-layer) hosting 4 packaged open-source **130 nm `IHP SG13G2`** 64-core Nodes (**256 real-silicon cores**), `Mr4SerialGatewayLink` LVCMOS links (6 pins/edge), on-die SRAM + optional Octal HyperRAM (`8–32 MB`/Node), USB-C (`5 V` + UART), microSD, QSPI boot flash, shared JTAG daisy-chain, and upgrade path to `28 nm / 7 nm FBGA-256`.
