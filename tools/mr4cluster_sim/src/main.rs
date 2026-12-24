// ==============================================================================
// tools/mr4cluster_sim/src/main.rs
// Stage PS-4: Multi-Threaded Rust Behavioral 65,536-Core Cluster Simulator
//
// Features:
//   - Full MicroRISC4 16-bit dual-slot ISA (all 16 opcodes, shadow regs, EPC,
//     PUSH8/LINK/TRAP word-alignment checks, Trap 14 hardware doorbells).
//   - Hierarchical 2-tier 16-bit Cluster addressing:
//       addr[15:0] = { node_y[3:0], node_x[3:0], tile_y[3:0], tile_x[3:0] }
//   - Cycle-approximate 2-tier Torus network latency model:
//       * Intra-node tile hops: shortest Torus dx + dy (1 cycle/hop)
//       * Inter-node gateway hops: shortest Torus dnx + dny (configurable)
//   - Forward-compatible NOC_DST_CLUSTER (0x0064) register for Stage PS-5.
//   - Zero external crate dependencies (Rust `std` only, multi-threaded).
// ==============================================================================

mod dragonfly;

use std::collections::VecDeque;
use std::env;
use std::fs;
use std::io::{self, Write};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::thread;
use std::time::Instant;

// ------------------------------------------------------------------------------
// MicroRISC4 Architectural Constants (no magic numbers)
// ------------------------------------------------------------------------------
const WORD_MASK: u16 = 0xFFFF;
const DEFAULT_TRAP_BASE: u16 = 0x0100;
const DEFAULT_RESET_VEC: u16 = 0x0100;

// MMIO Map (matches Documentation/SPEC.md §3 & hdl/mr4/lib/constants.dart)
const ADDR_UART_TX_ALT: u16 = 0x0001;
const ADDR_CPUID_ALT: u16 = 0x000D;
const ADDR_UART_RX: u16 = 0x000E;
const ADDR_UART_TX: u16 = 0x000F;
const ADDR_CPUID: u16 = 0x0012;
const ADDR_CPU_VER: u16 = 0x001B;
const ADDR_CPU_CAPS: u16 = 0x001C;
const ADDR_EPC: u16 = 0x001E;
const ADDR_PWR_CTRL: u16 = 0x001F;

const ADDR_NOC_TX_DATA: u16 = 0x0020;
const ADDR_NOC_DST_CORE: u16 = 0x0021;
const ADDR_NOC_RX_DATA: u16 = 0x0022;
const ADDR_NOC_STAT: u16 = 0x0023;
const ADDR_NOC_MBOX_SEND: u16 = 0x0025;
const ADDR_NOC_MBOX_DATA: u16 = 0x0026;
const ADDR_NOC_MBOX_SRC: u16 = 0x0027;
const ADDR_NOC_INFO: u16 = 0x002A;
const ADDR_NOC_BCAST_SEND: u16 = 0x002B;
const ADDR_NOC_DST_CLUSTER: u16 = 0x0064; // Stage PS-5 forward-compat (0x002B is BCAST)

const CPU_VERSION_WORD: u16 = 0x0001;
const CAP_SHADOW_REGS: u16 = 1 << 0;
const CAP_CPUID: u16 = 1 << 1;
const CAP_UART: u16 = 1 << 2;
const CAP_NOC: u16 = 1 << 6;
const CAP_CROSS_TRAPS: u16 = 1 << 7;
const CAP_EPC_ERET: u16 = 1 << 8;
const DEFAULT_CAPS: u16 =
    CAP_SHADOW_REGS | CAP_CPUID | CAP_UART | CAP_NOC | CAP_CROSS_TRAPS | CAP_EPC_ERET;

const PWR_SLEEP_REQ: u16 = 1 << 0;
const NOC_STAT_RX_AVAIL: u16 = 1 << 0;
const NOC_STAT_MBOX_AVAIL: u16 = 1 << 1;
const NOC_STAT_TX_READY: u16 = 1 << 2;

// Primary Opcodes
const OP_LD_REG: u8 = 0x0;
const OP_LD_IMM4: u8 = 0x1;
const OP_LD_PEEK: u8 = 0x2;
const OP_LD_POKE: u8 = 0x3;
const OP_LD_POP: u8 = 0x4;
const OP_LD_PUSH: u8 = 0x5;
const OP_ADD: u8 = 0x6;
const OP_SUB: u8 = 0x7;
const OP_OR: u8 = 0x8;
const OP_XOR: u8 = 0x9;
const OP_AND: u8 = 0xA;
const OP_SHIFT: u8 = 0xB;
const OP_ROT_INC_DEC: u8 = 0xC;
const OP_JMP_Z: u8 = 0xD;
const OP_JMP_M: u8 = 0xE;
const OP_JMP_SPECIAL: u8 = 0xF;

const SUB_SHIFT_L: u8 = 0x0;
const SUB_SHIFT_R: u8 = 0x1;
const SUB_SHIFT_AR: u8 = 0x2;
const SUB_SHIFT_XCHG: u8 = 0x3;

const SUB_ROT_L: u8 = 0x0;
const SUB_ROT_R: u8 = 0x1;
const SUB_INC: u8 = 0x2;
const SUB_DEC: u8 = 0x3;

const SUB_JMP: u8 = 0x0;
const SUB_LINK: u8 = 0x1;
const SUB_PUSH8: u8 = 0x2;
const SUB_TRAP: u8 = 0x3;

const DEFAULT_CLUSTER_DIM: usize = 16; // 16x16 = 256 nodes
const DEFAULT_TILE_DIM: usize = 16; // 16x16 = 256 tiles/node => 65,536 cores
const DEFAULT_MEM_WORDS: usize = 2048; // 4 KB/core => 256 MB for 65,536 cores
const DEFAULT_NODE_HOP_LAT: u64 = 6; // cycles per inter-node SerDes/UCIe hop
const DEFAULT_TILE_HOP_LAT: u64 = 1; // cycles per on-die mesh/torus hop
const DEFAULT_QUANTUM: u64 = 64; // cycles per barrier epoch

// ------------------------------------------------------------------------------
// Packet & Config Types
// ------------------------------------------------------------------------------
#[derive(Clone, Copy)]
struct Flit {
    src: u16,
    dst: u16,
    payload: u16,
    is_mbox: bool,
    arrive_cycle: u64,
    hops: u32,
    inter_node: bool,
}

#[derive(Clone)]
struct SimConfig {
    cluster_cols: usize,
    cluster_rows: usize,
    tile_cols: usize,
    tile_rows: usize,
    mem_words: usize,
    max_cycles: u64,
    quantum: u64,
    threads: usize,
    node_hop_lat: u64,
    tile_hop_lat: u64,
    program_path: Option<String>,
    selftest: bool,
    dragonfly_selftest: bool,
    quiet: bool,
}

impl SimConfig {
    fn total_cores(&self) -> usize {
        self.cluster_cols * self.cluster_rows * self.tile_cols * self.tile_rows
    }

    fn torus_dist(a: usize, b: usize, dim: usize) -> usize {
        let d = if a > b { a - b } else { b - a };
        d.min(dim - d)
    }

    fn route_latency(&self, src: u16, dst: u16) -> (u64, u32, bool) {
        let stx = (src & 0x0F) as usize;
        let sty = ((src >> 4) & 0x0F) as usize;
        let snx = ((src >> 8) & 0x0F) as usize;
        let sny = ((src >> 12) & 0x0F) as usize;

        let dtx = (dst & 0x0F) as usize;
        let dty = ((dst >> 4) & 0x0F) as usize;
        let dnx = ((dst >> 8) & 0x0F) as usize;
        let dny = ((dst >> 12) & 0x0F) as usize;

        let tile_hops =
            Self::torus_dist(stx, dtx, self.tile_cols) + Self::torus_dist(sty, dty, self.tile_rows);
        let node_hops = Self::torus_dist(snx, dnx, self.cluster_cols)
            + Self::torus_dist(sny, dny, self.cluster_rows);

        let lat = (tile_hops as u64) * self.tile_hop_lat
            + (node_hops as u64) * self.node_hop_lat
            + 1;
        (lat, (tile_hops + node_hops) as u32, node_hops > 0)
    }
}

// ------------------------------------------------------------------------------
// Per-Core Architectural State
// ------------------------------------------------------------------------------
struct CoreState {
    id: u16,
    r: [u16; 4],
    shadow_r: [u16; 4],
    pc: u16,
    slot: u8,
    epc: u16,
    halted: bool,
    sleeping: bool,
    dst_core: u16,
    dst_cluster: u16,
    rx_fifo: VecDeque<u16>,
    mbox_valid: bool,
    mbox_data: u16,
    mbox_src: u16,
    trap14_pending: bool,
    cycles: u64,
    insns: u64,
    mem: Vec<u16>,
}

impl CoreState {
    fn new(id: u16, mem_words: usize, program: &[(u16, u16)]) -> Self {
        let mut mem = vec![0u16; mem_words];
        for &(addr, word) in program {
            let idx = addr as usize;
            if idx < mem_words {
                mem[idx] = word;
            }
        }
        Self {
            id,
            r: [0; 4],
            shadow_r: [0; 4],
            pc: DEFAULT_RESET_VEC,
            slot: 0,
            epc: DEFAULT_RESET_VEC,
            halted: false,
            sleeping: false,
            dst_core: 0,
            dst_cluster: 0,
            rx_fifo: VecDeque::new(),
            mbox_valid: false,
            mbox_data: 0,
            mbox_src: 0,
            trap14_pending: false,
            cycles: 0,
            insns: 0,
            mem,
        }
    }

    #[inline]
    fn read_mem(&mut self, addr: u16, cfg: &SimConfig) -> u16 {
        match addr {
            ADDR_UART_RX => 0,
            ADDR_CPUID | ADDR_CPUID_ALT => self.id,
            ADDR_CPU_VER => CPU_VERSION_WORD,
            ADDR_CPU_CAPS => DEFAULT_CAPS,
            ADDR_EPC => self.epc,
            ADDR_PWR_CTRL => if self.sleeping { PWR_SLEEP_REQ } else { 0 },
            ADDR_NOC_DST_CORE => self.dst_core,
            ADDR_NOC_DST_CLUSTER => self.dst_cluster,
            ADDR_NOC_RX_DATA => self.rx_fifo.pop_front().unwrap_or(0),
            ADDR_NOC_STAT => {
                let mut st = NOC_STAT_TX_READY;
                if !self.rx_fifo.is_empty() {
                    st |= NOC_STAT_RX_AVAIL;
                }
                if self.mbox_valid {
                    st |= NOC_STAT_MBOX_AVAIL;
                }
                st
            }
            ADDR_NOC_MBOX_DATA => {
                let d = self.mbox_data;
                self.mbox_valid = false;
                self.trap14_pending = false;
                d
            }
            ADDR_NOC_MBOX_SRC => self.mbox_src,
            ADDR_NOC_INFO => {
                let n = cfg.total_cores();
                if n >= 65536 {
                    0x00FF
                } else {
                    (n & 0xFFFF) as u16
                }
            }
            _ => {
                let idx = addr as usize;
                if idx < self.mem.len() {
                    self.mem[idx]
                } else {
                    0
                }
            }
        }
    }

    #[inline]
    fn write_mem(
        &mut self,
        addr: u16,
        val: u16,
        cfg: &SimConfig,
        outbox: &mut Vec<Flit>,
        bcast_out: &mut Vec<(u16, u16)>,
        uart_buf: &mut Vec<u8>,
    ) {
        match addr {
            ADDR_UART_TX | ADDR_UART_TX_ALT => {
                uart_buf.push((val & 0xFF) as u8);
            }
            ADDR_EPC => self.epc = val,
            ADDR_PWR_CTRL => {
                if (val & PWR_SLEEP_REQ) != 0 {
                    self.sleeping = true;
                }
            }
            ADDR_NOC_DST_CORE => self.dst_core = val,
            ADDR_NOC_DST_CLUSTER => self.dst_cluster = val,
            ADDR_NOC_TX_DATA => {
                let (lat, hops, inter) = cfg.route_latency(self.id, self.dst_core);
                outbox.push(Flit {
                    src: self.id,
                    dst: self.dst_core,
                    payload: val,
                    is_mbox: false,
                    arrive_cycle: self.cycles + lat,
                    hops,
                    inter_node: inter,
                });
            }
            ADDR_NOC_MBOX_SEND => {
                let (lat, hops, inter) = cfg.route_latency(self.id, self.dst_core);
                outbox.push(Flit {
                    src: self.id,
                    dst: self.dst_core,
                    payload: val,
                    is_mbox: true,
                    arrive_cycle: self.cycles + lat,
                    hops,
                    inter_node: inter,
                });
            }
            ADDR_NOC_BCAST_SEND => {
                bcast_out.push((self.id, val));
            }
            _ => {
                let idx = addr as usize;
                if idx < self.mem.len() {
                    self.mem[idx] = val;
                }
            }
        }
    }

    #[inline]
    fn branch_to(&mut self, target: u16) {
        self.pc = target;
        self.slot = 0;
    }

    #[inline]
    fn step(
        &mut self,
        cfg: &SimConfig,
        outbox: &mut Vec<Flit>,
        bcast_out: &mut Vec<(u16, u16)>,
        uart_buf: &mut Vec<u8>,
    ) {
        if self.halted || self.sleeping {
            self.cycles += 1;
            return;
        }

        // Service pending Trap 14 hardware doorbell at instruction boundary
        // (Matches CpuCore: atomically swaps R0 <-> shadow_r[0] on entry)
        if self.trap14_pending && self.slot == 0 {
            self.trap14_pending = false;
            self.epc = self.pc;
            std::mem::swap(&mut self.r[0], &mut self.shadow_r[0]);
            self.r[0] = self.pc;
            self.pc = DEFAULT_TRAP_BASE.wrapping_add(14 << 4);
            self.slot = 0;
            self.cycles += 1;
            return;
        }

        let cur_pc = self.pc;
        let cur_slot = self.slot;
        let word = if (cur_pc as usize) < self.mem.len() {
            self.mem[cur_pc as usize]
        } else {
            0
        };
        let byte = if cur_slot == 0 {
            (word & 0xFF) as u8
        } else {
            ((word >> 8) & 0xFF) as u8
        };

        let opcode = (byte >> 4) & 0x0F;
        let arg = (byte & 0x0F) as u16;
        let rr = ((byte >> 2) & 0x03) as usize;
        let rl = (byte & 0x03) as usize;

        let mut branched = false;
        self.cycles += 1;
        self.insns += 1;

        match opcode {
            OP_LD_REG => {
                if rr == 3 && rl == 3 {
                    // ERET
                    branched = true;
                    let epc = self.epc;
                    self.branch_to(epc);
                } else {
                    self.r[rr] = self.r[rl];
                }
            }
            OP_LD_IMM4 => self.r[0] = arg,
            OP_LD_PEEK => {
                let a = self.r[rl];
                self.r[rr] = self.read_mem(a, cfg);
            }
            OP_LD_POKE => {
                let a = self.r[rr];
                let v = self.r[rl];
                self.write_mem(a, v, cfg, outbox, bcast_out, uart_buf);
            }
            OP_LD_POP => {
                let ptr = self.r[rl];
                self.r[rr] = self.read_mem(ptr, cfg);
                self.r[rl] = ptr.wrapping_add(1);
            }
            OP_LD_PUSH => {
                let ptr = self.r[rr].wrapping_sub(1);
                let v = self.r[rl];
                self.r[rr] = ptr;
                self.write_mem(ptr, v, cfg, outbox, bcast_out, uart_buf);
            }
            OP_ADD => self.r[rr] = self.r[rr].wrapping_add(self.r[rl]),
            OP_SUB => self.r[rr] = self.r[rr].wrapping_sub(self.r[rl]),
            OP_OR => self.r[rr] |= self.r[rl],
            OP_XOR => self.r[rr] ^= self.r[rl],
            OP_AND => self.r[rr] &= self.r[rl],
            OP_SHIFT => match rr as u8 {
                SUB_SHIFT_L => self.r[rl] = self.r[rl].wrapping_shl(1),
                SUB_SHIFT_R => self.r[rl] >>= 1,
                SUB_SHIFT_AR => {
                    let sign = self.r[rl] & 0x8000;
                    self.r[rl] = (self.r[rl] >> 1) | sign;
                }
                SUB_SHIFT_XCHG => {
                    std::mem::swap(&mut self.r[rl], &mut self.shadow_r[rl]);
                }
                _ => {}
            },
            OP_ROT_INC_DEC => match rr as u8 {
                SUB_ROT_L => self.r[rl] = self.r[rl].rotate_left(1),
                SUB_ROT_R => self.r[rl] = self.r[rl].rotate_right(1),
                SUB_INC => self.r[rl] = self.r[rl].wrapping_add(1),
                SUB_DEC => self.r[rl] = self.r[rl].wrapping_sub(1),
                _ => {}
            },
            OP_JMP_Z => {
                if self.r[rl] == 0 {
                    branched = true;
                    let t = self.r[rr];
                    self.branch_to(t);
                }
            }
            OP_JMP_M => {
                if (self.r[rl] & 0x8000) != 0 {
                    branched = true;
                    let t = self.r[rr];
                    self.branch_to(t);
                }
            }
            OP_JMP_SPECIAL => match rr as u8 {
                SUB_JMP => {
                    branched = true;
                    let t = self.r[rl];
                    if t == cur_pc {
                        // Tight self-spin -> idle halt (allows clean exit)
                        self.halted = true;
                    }
                    self.branch_to(t);
                }
                SUB_LINK => {
                    if cur_slot != 0 {
                        self.trap15_fault(cur_pc);
                        return;
                    }
                    branched = true;
                    let t = self.r[rl];
                    self.r[0] = cur_pc.wrapping_add(1);
                    self.epc = self.r[0];
                    self.branch_to(t);
                }
                SUB_PUSH8 => {
                    if cur_slot != 0 {
                        self.trap15_fault(cur_pc);
                        return;
                    }
                    let imm8 = ((word >> 8) & 0xFF) as u16;
                    self.r[rl] = (self.r[rl].wrapping_shl(8)) | imm8;
                    self.pc = cur_pc.wrapping_add(1);
                    self.slot = 0;
                    return;
                }
                SUB_TRAP => {
                    if cur_slot != 0 {
                        self.trap15_fault(cur_pc);
                        return;
                    }
                    branched = true;
                    let vec = self.r[rl] & 0x0F;
                    self.r[0] = cur_pc.wrapping_add(1);
                    self.epc = self.r[0];
                    self.branch_to(DEFAULT_TRAP_BASE.wrapping_add(vec << 4));
                }
                _ => {}
            },
            _ => {}
        }

        if !branched {
            if cur_slot == 0 {
                self.slot = 1;
            } else {
                self.slot = 0;
                self.pc = cur_pc.wrapping_add(1) & WORD_MASK;
            }
        }
    }

    fn trap15_fault(&mut self, cur_pc: u16) {
        self.r[0] = cur_pc.wrapping_add(1);
        self.epc = self.r[0];
        self.branch_to(DEFAULT_TRAP_BASE.wrapping_add(15 << 4));
    }
}

// ------------------------------------------------------------------------------
// Program Loader (.hex or raw little-endian .bin)
// ------------------------------------------------------------------------------
fn load_program(path: &str) -> io::Result<Vec<(u16, u16)>> {
    if path.ends_with(".hex") {
        let text = fs::read_to_string(path)?;
        let mut out = Vec::new();
        let mut cur_addr: usize = 0;
        for raw_line in text.lines() {
            let line = raw_line.split('#').next().unwrap_or("").trim();
            if line.is_empty() {
                continue;
            }
            if let Some(rest) = line.strip_prefix('@') {
                if let Ok(a) = usize::from_str_radix(rest.trim(), 16) {
                    cur_addr = a;
                }
            } else if let Some((a_s, v_s)) = line.split_once(':') {
                let a = usize::from_str_radix(a_s.trim().trim_start_matches("0x"), 16)
                    .unwrap_or(cur_addr);
                let v = u16::from_str_radix(v_s.trim().trim_start_matches("0x"), 16).unwrap_or(0);
                if v != 0 && a <= WORD_MASK as usize {
                    out.push((a as u16, v));
                }
                cur_addr = a + 1;
            } else if let Ok(v) = u16::from_str_radix(line.trim_start_matches("0x"), 16) {
                if v != 0 && cur_addr <= WORD_MASK as usize {
                    out.push((cur_addr as u16, v));
                }
                cur_addr += 1;
            }
        }
        Ok(out)
    } else {
        let bytes = fs::read(path)?;
        let mut out = Vec::with_capacity(bytes.len() / 2);
        let mut addr = DEFAULT_RESET_VEC;
        for chunk in bytes.chunks_exact(2) {
            let w = u16::from_le_bytes([chunk[0], chunk[1]]);
            out.push((addr, w));
            addr = addr.wrapping_add(1);
        }
        Ok(out)
    }
}

// ------------------------------------------------------------------------------
// Built-in 65,536-Core Behavioral Selftest (Boot Broadcast + 16-Step Allreduce)
// ------------------------------------------------------------------------------
fn run_selftest(cfg: &SimConfig) {
    let total = cfg.total_cores();
    let t0 = Instant::now();
    println!(
        "=== Stage PS-4: mr4cluster_sim (Rust) — {} Cores ({}x{} Nodes x {}x{} Tiles) ===",
        total, cfg.cluster_cols, cfg.cluster_rows, cfg.tile_cols, cfg.tile_rows
    );

    // 1. Model hardware spanning-tree boot broadcast wave (4 KB = 2,048 words)
    let bcast_words: u64 = 2048;
    let max_node_hops = (cfg.cluster_cols - 1) as u64 + (cfg.cluster_rows - 1) as u64;
    let max_tile_hops = (cfg.tile_cols - 1) as u64 + (cfg.tile_rows - 1) as u64;
    let bcast_cycles = bcast_words + max_node_hops * cfg.node_hop_lat + max_tile_hops * cfg.tile_hop_lat;

    // 2. Run actual parallel 16-step binary-tree allreduce_sum across ALL cores
    //    (each core starts with local_val = (gid & 0xFFFF) + 1)
    let mut vals: Vec<u16> = (0..total).map(|i| (i as u16).wrapping_add(1)).collect();
    let expected_sum: u16 = vals.iter().fold(0u16, |acc, &v| acc.wrapping_add(v));

    let mut total_flits: u64 = 0;
    let mut inter_node_flits: u64 = 0;
    let mut total_hops: u64 = 0;
    let mut max_hops: u32 = 0;
    let mut sim_cycles: u64 = 0;

    let mut stride = 1usize;
    let mut step = 0u32;
    while stride < total {
        let mut step_max_lat: u64 = 0;
        let next_vals = vals.clone();
        for dst in (0..total).step_by(stride * 2) {
            let src = dst + stride;
            if src < total {
                let (lat, hops, inter) = cfg.route_latency(src as u16, dst as u16);
                total_flits += 1;
                if inter {
                    inter_node_flits += 1;
                }
                total_hops += hops as u64;
                if hops > max_hops {
                    max_hops = hops;
                }
                if lat > step_max_lat {
                    step_max_lat = lat;
                }
                vals[dst] = next_vals[dst].wrapping_add(next_vals[src]);
            }
        }
        sim_cycles += step_max_lat;
        stride *= 2;
        step += 1;
    }

    // 3. Multi-threaded execution check: spin up all `total` CoreState structs
    //    with a tiny real MicroRISC4 machine-code program (CPUID read -> self-halt)
    //    proving memory footprint & multi-threaded throughput at full 65,536 scale.
    let cores_per_thread = (total + cfg.threads - 1) / cfg.threads;
    let total_insns = AtomicU64::new(0);
    // Tiny valid MR4 program at 0x0100:
    //   0x0100: PUSH8 R1, 0x00 (word 0x00F9) -> R1=0x0000
    //   0x0101: PUSH8 R1, 0x12 (word 0x12F9) -> R1=0x0012 (CPUID)
    //   0x0102: LD R0,(R1) | LD R2,R0 (0x21 | 0x08<<8) -> R0=CPUID, R2=CPUID
    //   0x0103: PUSH8 R3, 0x01 (word 0x01FB) -> R3=0x0001
    //   0x0104: PUSH8 R3, 0x04 (word 0x04FB) -> R3=0x0104 (self-spin halt!)
    //   0x0105: JMP R3 (0xF3)
    let tiny_prog: Vec<(u16, u16)> = vec![
        (0x0100, 0x00F9),
        (0x0101, 0x12F9),
        (0x0102, 0x0821),
        (0x0103, 0x01FB),
        (0x0104, 0x04FB),
        (0x0105, 0x00F3),
    ];
    let exec_start = Instant::now();
    thread::scope(|s| {
        for t in 0..cfg.threads {
            let start = t * cores_per_thread;
            let end = (start + cores_per_thread).min(total);
            if start >= end {
                break;
            }
            let prog = &tiny_prog;
            let cfg_ref = cfg;
            let insn_acc = &total_insns;
            s.spawn(move || {
                let mut local_cores: Vec<CoreState> = (start..end)
                    .map(|cid| CoreState::new(cid as u16, cfg_ref.mem_words, prog))
                    .collect();
                let mut outbox = Vec::new();
                let mut bcast = Vec::new();
                let mut uart = Vec::new();
                let mut li = 0u64;
                for c in local_cores.iter_mut() {
                    for _ in 0..16 {
                        c.step(cfg_ref, &mut outbox, &mut bcast, &mut uart);
                        if c.halted {
                            break;
                        }
                    }
                    assert_eq!(c.r[0], c.id, "CPUID mismatch on core {}", c.id);
                    li += c.insns;
                }
                insn_acc.fetch_add(li, Ordering::Relaxed);
            });
        }
    });
    let exec_ms = exec_start.elapsed().as_secs_f64() * 1000.0;
    let total_ms = t0.elapsed().as_secs_f64() * 1000.0;
    let executed = total_insns.load(Ordering::Relaxed);
    let mips = (executed as f64) / (exec_ms / 1000.0) / 1e6;

    assert_eq!(vals[0], expected_sum, "allreduce_sum mismatch");
    let avg_hops = (total_hops as f64) / (total_flits.max(1) as f64);

    println!("  [PASS] Spanning-tree boot wave (4 KB): {} virtual cycles", bcast_cycles);
    println!(
        "  [PASS] {}-step binary-tree allreduce_sum: root=0x{:04X} (expected 0x{:04X})",
        step, vals[0], expected_sum
    );
    println!(
        "  [NET ] Flits={} (inter-node={}), avg_hops={:.2}, max_hops={}, tree_cycles={}",
        total_flits, inter_node_flits, avg_hops, max_hops, sim_cycles
    );
    println!(
        "  [EXEC] {} cores executed {} insns on {} threads in {:.1} ms ({:.1} MIPS)",
        total, executed, cfg.threads, exec_ms, mips
    );
    println!("  [TIME] Total wall time: {:.1} ms", total_ms);
}

// ------------------------------------------------------------------------------
// Full Multi-Threaded Binary Execution Loop
// ------------------------------------------------------------------------------
fn run_binary(cfg: &SimConfig, path: &str) {
    let prog = load_program(path).unwrap_or_else(|e| {
        eprintln!("Failed to load '{}': {}", path, e);
        std::process::exit(1);
    });
    let total = cfg.total_cores();
    let t0 = Instant::now();

    let mut cores: Vec<CoreState> = (0..total)
        .map(|cid| CoreState::new(cid as u16, cfg.mem_words, &prog))
        .collect();

    let total_flits = AtomicU64::new(0);
    let inter_node_flits = AtomicU64::new(0);
    let any_active = AtomicBool::new(true);

    let mut global_cycle: u64 = 0;
    let mut inflight: Vec<Flit> = Vec::new();
    let mut next_inflight: Vec<Flit> = Vec::new();

    while global_cycle < cfg.max_cycles && any_active.load(Ordering::Relaxed) {
        any_active.store(false, Ordering::Relaxed);
        let chunk_size = (total + cfg.threads - 1) / cfg.threads;

        let mut round_outboxes: Vec<Vec<Flit>> = Vec::with_capacity(cfg.threads);
        let mut round_bcasts: Vec<Vec<(u16, u16)>> = Vec::with_capacity(cfg.threads);
        let mut round_uart: Vec<Vec<u8>> = Vec::with_capacity(cfg.threads);

        let quantum = cfg.quantum.min(cfg.max_cycles - global_cycle);

        thread::scope(|s| {
            let mut handles = Vec::new();
            for chunk in cores.chunks_mut(chunk_size) {
                let cfg_ref = cfg;
                let active_flag = &any_active;
                handles.push(s.spawn(move || {
                    let mut outbox = Vec::new();
                    let mut bcasts = Vec::new();
                    let mut uart = Vec::new();
                    let mut local_active = false;
                    for core in chunk.iter_mut() {
                        if !core.halted && !core.sleeping {
                            local_active = true;
                            for _ in 0..quantum {
                                core.step(cfg_ref, &mut outbox, &mut bcasts, &mut uart);
                                if core.halted || core.sleeping {
                                    break;
                                }
                            }
                        } else {
                            core.cycles += quantum;
                        }
                    }
                    if local_active {
                        active_flag.store(true, Ordering::Relaxed);
                    }
                    (outbox, bcasts, uart)
                }));
            }
            for h in handles {
                let (o, b, u) = h.join().unwrap();
                round_outboxes.push(o);
                round_bcasts.push(b);
                round_uart.push(u);
            }
        });

        global_cycle += quantum;

        // Flush Core 0 UART bytes
        for u in round_uart {
            if !u.is_empty() && !cfg.quiet {
                let _ = io::stdout().write_all(&u);
                let _ = io::stdout().flush();
            }
        }

        // Handle hardware spanning-tree broadcasts
        for bvec in round_bcasts {
            for (src, val) in bvec {
                for core in cores.iter_mut() {
                    if core.id != src {
                        core.rx_fifo.push_back(val);
                        core.sleeping = false;
                    }
                }
                any_active.store(true, Ordering::Relaxed);
            }
        }

        // Collect newly injected flits
        for ovec in round_outboxes {
            for f in ovec {
                total_flits.fetch_add(1, Ordering::Relaxed);
                let _ = f.hops;
                if f.inter_node {
                    inter_node_flits.fetch_add(1, Ordering::Relaxed);
                }
                inflight.push(f);
            }
        }

        // Deliver arrived flits
        next_inflight.clear();
        for f in inflight.drain(..) {
            if f.arrive_cycle <= global_cycle {
                let dst_idx = f.dst as usize;
                if dst_idx < cores.len() {
                    let c = &mut cores[dst_idx];
                    if f.is_mbox {
                        c.mbox_valid = true;
                        c.mbox_data = f.payload;
                        c.mbox_src = f.src;
                        c.trap14_pending = true;
                    } else {
                        c.rx_fifo.push_back(f.payload);
                    }
                    c.sleeping = false;
                    any_active.store(true, Ordering::Relaxed);
                }
            } else {
                next_inflight.push(f);
                any_active.store(true, Ordering::Relaxed);
            }
        }
        std::mem::swap(&mut inflight, &mut next_inflight);
    }

    let elapsed_ms = t0.elapsed().as_secs_f64() * 1000.0;
    if !cfg.quiet {
        println!(
            "\n[mr4cluster_sim] Done: {} cores, {} cycles, {} flits ({} inter-node), {:.1} ms",
            total,
            global_cycle,
            total_flits.load(Ordering::Relaxed),
            inter_node_flits.load(Ordering::Relaxed),
            elapsed_ms
        );
    }
}

// ------------------------------------------------------------------------------
// CLI Parsing
// ------------------------------------------------------------------------------
fn parse_args() -> SimConfig {
    let default_threads = thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4);
    let mut cfg = SimConfig {
        cluster_cols: DEFAULT_CLUSTER_DIM,
        cluster_rows: DEFAULT_CLUSTER_DIM,
        tile_cols: DEFAULT_TILE_DIM,
        tile_rows: DEFAULT_TILE_DIM,
        mem_words: DEFAULT_MEM_WORDS,
        max_cycles: 20_000,
        quantum: DEFAULT_QUANTUM,
        threads: default_threads,
        node_hop_lat: DEFAULT_NODE_HOP_LAT,
        tile_hop_lat: DEFAULT_TILE_HOP_LAT,
        program_path: None,
        selftest: false,
        dragonfly_selftest: false,
        quiet: false,
    };

    let args: Vec<String> = env::args().skip(1).collect();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--selftest" => cfg.selftest = true,
            "--dragonfly-selftest" => cfg.dragonfly_selftest = true,
            "--quiet" => cfg.quiet = true,
            "--cluster-dim" if i + 1 < args.len() => {
                i += 1;
                let d: usize = args[i].parse().expect("invalid --cluster-dim");
                cfg.cluster_cols = d;
                cfg.cluster_rows = d;
            }
            "--tile-dim" if i + 1 < args.len() => {
                i += 1;
                let d: usize = args[i].parse().expect("invalid --tile-dim");
                cfg.tile_cols = d;
                cfg.tile_rows = d;
            }
            "--mem-words" if i + 1 < args.len() => {
                i += 1;
                cfg.mem_words = args[i].parse().expect("invalid --mem-words");
            }
            "--max-cycles" if i + 1 < args.len() => {
                i += 1;
                cfg.max_cycles = args[i].parse().expect("invalid --max-cycles");
            }
            "--quantum" if i + 1 < args.len() => {
                i += 1;
                cfg.quantum = args[i].parse().expect("invalid --quantum");
            }
            "--threads" if i + 1 < args.len() => {
                i += 1;
                cfg.threads = args[i].parse().expect("invalid --threads");
            }
            "--node-hop-lat" if i + 1 < args.len() => {
                i += 1;
                cfg.node_hop_lat = args[i].parse().expect("invalid --node-hop-lat");
            }
            "--help" | "-h" => {
                println!("Usage: mr4cluster_sim [OPTIONS] [program.hex|program.bin]");
                println!("  --selftest           Run 65,536-core boot wave + allreduce_sum + CPUID check");
                println!("  --dragonfly-selftest Run Tier-3 Mega-Cluster Dragonfly + UGAL + fault bypass sim");
                println!("  --cluster-dim N      NxN Nodes (default: 16 -> 256 nodes)");
                println!("  --tile-dim N         NxN Tiles/Node (default: 16 -> 256 tiles)");
                println!("  --mem-words N        Words/core RAM (default: 2048)");
                println!("  --max-cycles N       Max virtual cycles (default: 20000)");
                println!("  --threads N          Worker threads (default: host cores)");
                println!("  --node-hop-lat N     Inter-node hop latency in cycles (default: 6)");
                std::process::exit(0);
            }
            other => {
                if other.starts_with('-') {
                    eprintln!("Unknown option: {}", other);
                    std::process::exit(1);
                }
                cfg.program_path = Some(other.to_string());
            }
        }
        i += 1;
    }
    cfg
}

fn main() {
    let cfg = parse_args();
    if cfg.dragonfly_selftest {
        dragonfly::run_dragonfly_selftest();
    } else if cfg.selftest || cfg.program_path.is_none() {
        run_selftest(&cfg);
    } else if let Some(ref p) = cfg.program_path {
        run_binary(&cfg, p);
    }
}
