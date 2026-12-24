# Active Work

**Status:** No active roadmap. Previous tracks are complete and archived in `Documentation/Archived/` (e.g., `Roadmap_Phase7_Log.md`, `Roadmap_Phase8_Log.md`).

## Open Follow-Ups (Unscheduled)
- **Multi-FPGA bring-up:** Pending physical multi-board hardware (ULX3S-85F / Colorlight 5A-75B / Tang Nano 20K). See `Documentation/PocketSupercompute_Multi_FPGA_Cluster_Guide.md` and `Documentation/PocketSupercompute_TangNano20K_Testbed_Spec.md`.
- **`mr4cluster_sim`:** Debug worker 2 stall in `node256_boot.hex` after `k=1` reply (`0xC60E` verified).
- **Carrier PCB / MPW:** Pending future `IHP SG13G2` MPW shuttle submission & KiCad layout once package footprint is assigned (`Documentation/PocketSupercompute_Carrier_PCB_Spec.md`).
- **Cluster supporting gaps (not yet built):** `128 KB`/core Node backing DRAM (`VC_MEM` quadrant controllers + hybrid L1 cache), `17×16 → 16×16` spare column / health bitmap / CRC-8/16 link retry, `FBGA-256` pinout / SerDes or UCIe wrapper.
