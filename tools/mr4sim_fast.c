/*
 * tools/mr4sim_fast.c - Native C99 batch-execution accelerator for tools/mr4sim.py.
 *
 * Mirrors MicroRISC4Sim.step(), read_mem(), write_mem(), SpiSdCard, and
 * LeanNocNI/LeanNocFabric with 100% cycle- and state-exact parity.
 * Compiled on demand by tools/mr4sim_accel.py into build/libmr4sim.{dylib,so,dll}.
 */

#include <stdint.h>
#include <stddef.h>
#include <string.h>

#ifdef _WIN32
#define MR4_EXPORT __declspec(dllexport)
#else
#define MR4_EXPORT __attribute__((visibility("default")))
#endif

#define MR4_MEM_WORDS      65536
#define MR4_MAX_CORES      16
#define MR4_NOC_FIFO_CAP   256
#define MR4_TRAP_Q_CAP     16
#define MR4_SD_TX_CAP      520
#define MR4_SD_WR_CAP      514

/* MMIO addresses */
#define ADDR_UART_RX       0x000E
#define ADDR_UART_TX       0x000F
#define ADDR_CPU_VER       0x001B
#define ADDR_CPU_CAPS      0x001C
#define ADDR_CPU_CAPS2     0x001D
#define ADDR_EPC           0x001E
#define ADDR_NOC_TX_DATA   0x0020
#define ADDR_NOC_SEL_CH    0x0021
#define ADDR_NOC_RX_DATA   0x0022
#define ADDR_NOC_RX_STAT   0x0023
#define ADDR_NOC_RX_TRYR   0x0024
#define ADDR_NOC_MBOX_SEND 0x0025
#define ADDR_NOC_MBOX_DATA 0x0026
#define ADDR_NOC_MBOX_SRC  0x0027
#define ADDR_NOC_CFG_CH_IDX 0x0028
#define ADDR_NOC_CFG_CH_MAP 0x0029
#define ADDR_NOC_INFO      0x002A

#define CPU_VERSION_WORD   0x0001
#define CAP_SHADOW_REGS    (1u << 0)
#define CAP_CPUID          (1u << 1)
#define CAP_UART           (1u << 2)
#define CAP_MATH_ACCEL     (1u << 3)
#define CAP_FPU            (1u << 4)
#define CAP_SPI            (1u << 5)
#define CAP_NOC            (1u << 6)
#define CAP_CROSS_TRAPS    (1u << 7)
#define CAP_EPC_ERET       (1u << 8)
#define CAP_SDRAM_CACHE    (1u << 9)
#define CAP_PIPELINED      (1u << 10)
#define CAP_FP4            (1u << 11)
#define CAP_VEC            (1u << 12)

/* Return codes for mr4_run_until_prompt / mr4_step_n */
#define MR4_RC_MAX_STEPS   0
#define MR4_RC_PROMPT      1
#define MR4_RC_HALTED      2
#define MR4_RC_TX_FULL     3
#define MR4_RC_BADWR_FULL  4
#define MR4_RC_NEWLINE     5

typedef struct {
    uint64_t cycles;
    uint16_t pc;
    uint16_t addr;
    uint16_t val;
    uint16_t core_id;
} FastBadWrite;

typedef struct {
    uint8_t *image;
    uint32_t img_len;
    uint8_t  cs_n;
    uint8_t  fast_clk;
    uint8_t  app_cmd;
    uint8_t  write_state;
    uint32_t write_lba;
    uint8_t  cmd_buf[6];
    uint8_t  cmd_len;
    uint8_t  last_rx;
    uint16_t tx_pos;
    uint16_t tx_len;
    uint8_t  tx_buf[MR4_SD_TX_CAP];
    uint16_t write_len;
    uint8_t  write_buf[MR4_SD_WR_CAP];
} FastSdCard;

typedef struct {
    uint8_t  is_lean;        /* 1 = LeanNocNI, 0 = CoreNetworkInterface stub */
    uint16_t num_cores;
    uint16_t num_ch;
    uint16_t fifo_depth;
    uint16_t mesh_w;
    uint16_t mesh_h;
    uint16_t dst_core;
    uint16_t dst_mask;
    uint8_t  dst_valid;
    uint8_t  cfg_ch_idx;
    /* RX FIFO ring buffer */
    uint16_t rx_fifo[MR4_NOC_FIFO_CAP];
    uint16_t rx_head;
    uint16_t rx_count;
    /* 1-entry TX holding register */
    uint8_t  has_tx_pending;
    uint8_t  tx_is_mbox;
    uint16_t tx_dst;
    uint16_t tx_payload;
    /* 1-entry MBOX doorbell */
    uint8_t  mbox_valid;
    uint8_t  mbox_trap_inflight;
    uint16_t mbox_data;
    uint16_t last_mbox_src;
} FastNocNI;

typedef struct {
    uint16_t *mem;           /* points to 65536-word array (or mem_words) */
    uint32_t  mem_words;
    uint16_t  r[4];
    uint16_t  shadow_r[4];
    uint16_t  pc;
    uint16_t  epc;
    uint16_t  trap_base;
    uint16_t  core_id;
    uint8_t   slot;
    uint8_t   halted;
    uint8_t   safe_trap_boundary;
    uint8_t   enable_cpuid;
    uint8_t   enable_uart;
    uint8_t   enable_math;
    uint8_t   enable_fpu;
    uint8_t   enable_fp4;
    uint8_t   enable_vec;
    uint8_t   has_sd;
    uint8_t   watch_low_mem;
    uint8_t   capture_uart;
    uint64_t  cycles;

    /* Pending traps ring */
    uint8_t   pending_traps[MR4_TRAP_Q_CAP];
    uint8_t   trap_head;
    uint8_t   trap_count;

    /* Math accelerator */
    uint16_t  math_a_lo;
    uint16_t  math_a_hi;
    uint16_t  math_b_lo;
    uint16_t  math_b_hi;
    uint16_t  math_res_lo;
    uint16_t  math_res_hi;
    uint8_t   math_div_by_zero;

    /* OCP MXFP4 (E2M1) fp4x4 accelerator */
    uint16_t  fp4_a;
    uint16_t  fp4_b;
    uint16_t  fp4_res;
    uint16_t  fp4_acc;

    /* SRAM-streaming VectorEngine DMA (0x0040 - 0x0047) */
    uint16_t  vec_dst;
    uint16_t  vec_src_a;
    uint16_t  vec_src_b;
    uint16_t  vec_len;
    uint16_t  vec_acc;
    uint16_t  vec_stride;
    uint16_t  vec_dst_stride;

    /* UART RX queue */
    uint8_t  *rx_buf;
    uint32_t  rx_pos;
    uint32_t  rx_len;

    /* UART TX capture buffer (shared or per-core) */
    uint8_t  *tx_buf;
    uint32_t  tx_len;
    uint32_t  tx_cap;

    /* Low-memory watchpoint violations */
    FastBadWrite *bad_writes;
    uint32_t  bad_write_len;
    uint32_t  bad_write_cap;

    /* Per-core SPI SD card & NoC NI */
    FastSdCard sd;
    FastNocNI  ni;
} FastCore;

typedef struct {
    FastCore *cores;
    uint32_t  num_cores;
    uint8_t   tx_overflow;
    uint8_t   badwr_overflow;
} FastSystem;

/* -------------------------------------------------------------------------- */
/* SPI SDHC/SDv2 Block Device                                                 */
/* -------------------------------------------------------------------------- */

static inline void sd_set_ctrl(FastSdCard *sd, uint16_t val) {
    uint8_t prev_cs = sd->cs_n;
    sd->cs_n = (uint8_t)(val & 1u);
    sd->fast_clk = (uint8_t)((val >> 1) & 1u);
    if (sd->cs_n == 1 && prev_cs == 0) {
        sd->cmd_len = 0;
        sd->tx_pos = 0;
        sd->tx_len = 0;
        sd->write_state = 0;
        sd->write_len = 0;
    }
}

static inline uint8_t sd_xfer(FastSdCard *sd, uint16_t byte_val) {
    uint8_t b = (uint8_t)(byte_val & 0xFFu);
    if (sd->cs_n == 1) {
        return 0xFFu;
    }

    if (sd->write_state == 1) {
        if (sd->tx_pos < sd->tx_len) {
            return sd->tx_buf[sd->tx_pos++];
        }
        if (b == 0xFEu) {
            sd->write_state = 2;
            sd->write_len = 0;
        }
        return 0xFFu;
    }

    if (sd->write_state == 2) {
        if (sd->write_len < MR4_SD_WR_CAP) {
            sd->write_buf[sd->write_len++] = b;
        }
        if (sd->write_len == 514) {
            uint64_t off = (uint64_t)sd->write_lba * 512u;
            if (sd->image != NULL && off + 512u <= (uint64_t)sd->img_len) {
                memcpy(sd->image + off, sd->write_buf, 512);
            }
            sd->write_state = 0;
            sd->write_len = 0;
            sd->tx_buf[0] = 0x05u;
            sd->tx_buf[1] = 0xFFu;
            sd->tx_pos = 0;
            sd->tx_len = 2;
        }
        return 0xFFu;
    }

    if (sd->cmd_len == 0) {
        if ((b & 0xC0u) == 0x40u) {
            sd->cmd_buf[0] = b;
            sd->cmd_len = 1;
            return 0xFFu;
        }
        if (sd->tx_pos < sd->tx_len) {
            return sd->tx_buf[sd->tx_pos++];
        }
        return 0xFFu;
    }

    sd->cmd_buf[sd->cmd_len++] = b;
    if (sd->cmd_len < 6) {
        return 0xFFu;
    }

    uint8_t cmd = sd->cmd_buf[0] & 0x3Fu;
    uint32_t arg = ((uint32_t)sd->cmd_buf[1] << 24) |
                   ((uint32_t)sd->cmd_buf[2] << 16) |
                   ((uint32_t)sd->cmd_buf[3] << 8)  |
                   ((uint32_t)sd->cmd_buf[4]);
    sd->cmd_len = 0;
    sd->tx_pos = 0;

    if (cmd == 0) {
        sd->app_cmd = 0;
        sd->tx_buf[0] = 0x01u;
        sd->tx_len = 1;
    } else if (cmd == 8) {
        sd->app_cmd = 0;
        sd->tx_buf[0] = 0x01u;
        sd->tx_buf[1] = 0x00u;
        sd->tx_buf[2] = 0x00u;
        sd->tx_buf[3] = 0x01u;
        sd->tx_buf[4] = (uint8_t)(arg & 0xFFu);
        sd->tx_len = 5;
    } else if (cmd == 55) {
        sd->app_cmd = 1;
        sd->tx_buf[0] = 0x01u;
        sd->tx_len = 1;
    } else if (cmd == 41 && sd->app_cmd) {
        sd->app_cmd = 0;
        sd->tx_buf[0] = 0x00u;
        sd->tx_len = 1;
    } else if (cmd == 17) {
        sd->app_cmd = 0;
        uint64_t off = (uint64_t)arg * 512u;
        sd->tx_buf[0] = 0x00u;
        sd->tx_buf[1] = 0xFFu;
        sd->tx_buf[2] = 0xFEu;
        if (sd->image != NULL && off < (uint64_t)sd->img_len) {
            uint32_t avail = (uint32_t)((uint64_t)sd->img_len - off);
            if (avail >= 512u) {
                memcpy(sd->tx_buf + 3, sd->image + off, 512);
            } else {
                memcpy(sd->tx_buf + 3, sd->image + off, avail);
                memset(sd->tx_buf + 3 + avail, 0, 512 - avail);
            }
        } else {
            memset(sd->tx_buf + 3, 0, 512);
        }
        sd->tx_buf[515] = 0xFFu;
        sd->tx_buf[516] = 0xFFu;
        sd->tx_len = 517;
    } else if (cmd == 24) {
        sd->app_cmd = 0;
        sd->write_lba = arg;
        sd->write_state = 1;
        sd->write_len = 0;
        sd->tx_buf[0] = 0x00u;
        sd->tx_len = 1;
    } else {
        sd->app_cmd = 0;
        sd->tx_buf[0] = 0x00u;
        sd->tx_len = 1;
    }
    return 0xFFu;
}

/* -------------------------------------------------------------------------- */
/* Lean Elastic Ring NoC Fabric                                               */
/* -------------------------------------------------------------------------- */

static inline FastCore *find_core_by_id(FastSystem *sys, uint16_t cid) {
    for (uint32_t i = 0; i < sys->num_cores; i++) {
        if (sys->cores[i].core_id == cid) {
            return &sys->cores[i];
        }
    }
    return NULL;
}

static int noc_deliver(FastSystem *sys, uint16_t src_cid, uint16_t dst_cid,
                       uint8_t is_mbox, uint16_t payload) {
    FastCore *dst = find_core_by_id(sys, dst_cid);
    if (dst == NULL) {
        return 1; /* Drop unpopulated core ID cleanly */
    }
    FastNocNI *ni = &dst->ni;
    if (is_mbox) {
        if (ni->mbox_valid) {
            return 0;
        }
        ni->mbox_valid = 1;
        ni->mbox_data = payload;
        ni->last_mbox_src = src_cid;
        if (!dst->halted && !ni->mbox_trap_inflight) {
            ni->mbox_trap_inflight = 1;
            if (dst->trap_count < MR4_TRAP_Q_CAP) {
                uint8_t tail = (uint8_t)((dst->trap_head + dst->trap_count) & (MR4_TRAP_Q_CAP - 1));
                dst->pending_traps[tail] = 14;
                dst->trap_count++;
            }
        }
        return 1;
    }
    if (ni->rx_count >= ni->fifo_depth || ni->rx_count >= MR4_NOC_FIFO_CAP) {
        return 0;
    }
    uint16_t tail = (uint16_t)((ni->rx_head + ni->rx_count) & (MR4_NOC_FIFO_CAP - 1));
    ni->rx_fifo[tail] = payload;
    ni->rx_count++;
    return 1;
}

static void noc_flush_pending(FastSystem *sys) {
    int progressed = 1;
    while (progressed) {
        progressed = 0;
        for (uint32_t i = 0; i < sys->num_cores; i++) {
            FastCore *c = &sys->cores[i];
            FastNocNI *ni = &c->ni;
            if (ni->is_lean && ni->has_tx_pending) {
                if (noc_deliver(sys, c->core_id, ni->tx_dst, ni->tx_is_mbox, ni->tx_payload)) {
                    ni->has_tx_pending = 0;
                    progressed = 1;
                }
            }
        }
    }
}

static inline uint16_t noc_rx_stat(FastSystem *sys, FastCore *c) {
    FastNocNI *ni = &c->ni;
    if (!ni->is_lean) {
        /* CoreNetworkInterface single-core stub (empty FIFO, tx_ready=1) */
        return 0x0004u;
    }
    if (ni->has_tx_pending) {
        if (noc_deliver(sys, c->core_id, ni->tx_dst, ni->tx_is_mbox, ni->tx_payload)) {
            ni->has_tx_pending = 0;
        }
    }
    uint16_t rx_not_empty = (ni->rx_count > 0) ? 1u : 0u;
    uint16_t rx_full = (ni->rx_count >= ni->fifo_depth) ? 1u : 0u;
    uint16_t tx_empty = ni->has_tx_pending ? 0u : 1u;
    uint16_t tx_ready = tx_empty;
    uint16_t mbox_v = ni->mbox_valid ? 1u : 0u;
    uint16_t cnt = (ni->rx_count > 255u ? 255u : ni->rx_count) << 8;
    return (uint16_t)(cnt | (mbox_v << 4) | (tx_empty << 3) | (tx_ready << 2) | (rx_full << 1) | rx_not_empty);
}

static inline uint16_t noc_fifo_r(FastSystem *sys, FastCore *c) {
    FastNocNI *ni = &c->ni;
    if (!ni->is_lean) {
        return 0x0000u;
    }
    uint16_t val = 0x0000u;
    if (ni->rx_count > 0) {
        val = ni->rx_fifo[ni->rx_head];
        ni->rx_head = (uint16_t)((ni->rx_head + 1u) & (MR4_NOC_FIFO_CAP - 1));
        ni->rx_count--;
    }
    noc_flush_pending(sys);
    return val;
}

static inline uint16_t noc_pop_mbox(FastSystem *sys, FastCore *c) {
    FastNocNI *ni = &c->ni;
    if (!ni->is_lean) {
        return 0x0000u;
    }
    uint16_t val = ni->mbox_valid ? ni->mbox_data : 0x0000u;
    ni->mbox_valid = 0;
    ni->mbox_trap_inflight = 0;
    noc_flush_pending(sys);
    return val;
}

static inline void noc_send(FastSystem *sys, FastCore *c, uint8_t is_mbox, uint16_t payload) {
    FastNocNI *ni = &c->ni;
    if (!ni->is_lean) {
        return;
    }
    if (ni->has_tx_pending) {
        if (!noc_deliver(sys, c->core_id, ni->tx_dst, ni->tx_is_mbox, ni->tx_payload)) {
            return; /* Dropped when tx_ready == 0 */
        }
        ni->has_tx_pending = 0;
    }
    if (!ni->dst_valid) {
        return;
    }
    if (noc_deliver(sys, c->core_id, ni->dst_core, is_mbox, payload)) {
        return;
    }
    ni->has_tx_pending = 1;
    ni->tx_is_mbox = is_mbox;
    ni->tx_dst = ni->dst_core;
    ni->tx_payload = payload;
}

static inline void noc_set_sel(FastCore *c, uint16_t val) {
    FastNocNI *ni = &c->ni;
    if (!ni->is_lean) {
        ni->dst_core = (ni->num_ch > 0) ? (uint16_t)(val % ni->num_ch) : 0;
        return;
    }
    ni->dst_valid = (val < ni->num_cores) ? 1u : 0u;
    ni->dst_core = (uint16_t)(val & ni->dst_mask);
}

/* -------------------------------------------------------------------------- */
/* 32-bit Hardware Math Accelerator (0x0010-0x0016)                           */
/* -------------------------------------------------------------------------- */

static void exec_math_cmd(FastCore *c, uint16_t cmd_word) {
    uint8_t cmd = (uint8_t)(cmd_word & 0x0Fu);
    uint32_t a_u = ((uint32_t)c->math_a_hi << 16) | (uint32_t)c->math_a_lo;
    uint32_t b_u = ((uint32_t)c->math_b_hi << 16) | (uint32_t)c->math_b_lo;
    int32_t a_s = (int32_t)a_u;
    int32_t b_s = (int32_t)b_u;
    uint32_t shamt = (uint32_t)(c->math_b_lo & 0x1Fu);
    uint32_t res = 0;
    c->math_div_by_zero = 0;

    switch (cmd) {
        case 0x0: /* MUL */
            res = (uint32_t)((uint64_t)a_u * (uint64_t)b_u);
            break;
        case 0x1: /* MULH */
            res = (uint32_t)(((uint64_t)((int64_t)a_s * (int64_t)b_s)) >> 32);
            break;
        case 0x2: /* MULHU */
            res = (uint32_t)(((uint64_t)a_u * (uint64_t)b_u) >> 32);
            break;
        case 0x3: /* MULHSU */
            res = (uint32_t)(((uint64_t)((int64_t)a_s * (int64_t)(uint64_t)b_u)) >> 32);
            break;
        case 0x4: /* DIVU */
            if (b_u == 0) {
                c->math_div_by_zero = 1;
                res = 0xFFFFFFFFu;
            } else {
                res = a_u / b_u;
            }
            break;
        case 0x5: /* REMU */
            if (b_u == 0) {
                c->math_div_by_zero = 1;
                res = a_u;
            } else {
                res = a_u % b_u;
            }
            break;
        case 0x6: /* DIV (signed, trunc toward 0) */
            if (b_s == 0) {
                c->math_div_by_zero = 1;
                res = 0xFFFFFFFFu;
            } else if (a_u == 0x80000000u && b_s == -1) {
                res = 0x80000000u;
            } else {
                res = (uint32_t)(a_s / b_s);
            }
            break;
        case 0x7: /* REM (signed, sign matches dividend A) */
            if (b_s == 0) {
                c->math_div_by_zero = 1;
                res = a_u;
            } else if (a_u == 0x80000000u && b_s == -1) {
                res = 0;
            } else {
                res = (uint32_t)(a_s % b_s);
            }
            break;
        case 0x8: /* SLL */
            res = a_u << shamt;
            break;
        case 0x9: /* SRL */
            res = a_u >> shamt;
            break;
        case 0xA: /* SRA */
            if (shamt == 0) {
                res = a_u;
            } else if (a_s < 0) {
                res = ~((~a_u) >> shamt);
            } else {
                res = a_u >> shamt;
            }
            break;
        default:
            res = 0;
            break;
    }

    c->math_res_lo = (uint16_t)(res & 0xFFFFu);
    c->math_res_hi = (uint16_t)((res >> 16) & 0xFFFFu);
}

/* -------------------------------------------------------------------------- */
/* OCP MXFP4 (E2M1) fp4x4 Accelerator (0x0038 - 0x003C, CAP_FP4 = b11)        */
/* -------------------------------------------------------------------------- */

static inline uint8_t fp4_quant_mag4_rne(uint16_t m4) {
    if (m4 <= 1u)  return 0u;
    if (m4 <= 2u)  return 1u;
    if (m4 <= 5u)  return 2u;
    if (m4 <= 6u)  return 3u;
    if (m4 <= 10u) return 4u;
    if (m4 <= 13u) return 5u;
    if (m4 <= 20u) return 6u;
    return 7u;
}

static inline uint8_t fp4_f16_to_nib(uint16_t f16) {
    uint8_t sgn = (uint8_t)((f16 >> 15) & 1u);
    uint16_t abs15 = (uint16_t)(f16 & 0x7FFFu);
    uint8_t mag;
    if (abs15 > 0x7C00u) return 0u; /* NaN -> +0.0 */
    if      (abs15 <= 0x3400u) mag = 0u;
    else if (abs15 <  0x3A00u) mag = 1u;
    else if (abs15 <= 0x3D00u) mag = 2u;
    else if (abs15 <  0x3F00u) mag = 3u;
    else if (abs15 <= 0x4100u) mag = 4u;
    else if (abs15 <  0x4300u) mag = 5u;
    else if (abs15 <= 0x4500u) mag = 6u;
    else                       mag = 7u;
    return (uint8_t)((sgn << 3) | mag);
}

static inline uint16_t fp4_dot4_to_f16(int32_t dot4) {
    if (dot4 == 0) return 0x0000u;
    uint16_t sgn = (dot4 < 0) ? 1u : 0u;
    uint32_t mag = (uint32_t)(sgn ? -dot4 : dot4); /* 1..576 */
    int k = 0;
    uint32_t tmp = mag;
    while (tmp > 1u) { tmp >>= 1; k++; }
    uint16_t exp_val = (uint16_t)(13 + k);
    uint16_t frac10 = (k > 0) ? (uint16_t)((mag & ((1u << k) - 1u)) << (10 - k)) : 0u;
    return (uint16_t)((sgn << 15) | (exp_val << 10) | frac10);
}

static uint16_t fp4_f16_add_rne(uint16_t a, uint16_t b) {
    uint16_t a_s = (a >> 15) & 1u, a_e = (a >> 10) & 0x1Fu, a_f = a & 0x3FFu;
    uint16_t b_s = (b >> 15) & 1u, b_e = (b >> 10) & 0x1Fu, b_f = b & 0x3FFu;
    int a_z = (a_e == 0u && a_f == 0u), b_z = (b_e == 0u && b_f == 0u);
    int a_inf = (a_e == 31u && a_f == 0u), b_inf = (b_e == 31u && b_f == 0u);
    int a_nan = (a_e == 31u && a_f != 0u), b_nan = (b_e == 31u && b_f != 0u);
    if (a_nan || b_nan) return 0x7E00u;
    if (a_inf && b_inf) return (a_s ^ b_s) ? 0x7E00u : (uint16_t)((a_s << 15) | 0x7C00u);
    if (a_inf) return (uint16_t)((a_s << 15) | 0x7C00u);
    if (b_inf) return (uint16_t)((b_s << 15) | 0x7C00u);
    if (a_z && b_z) return (uint16_t)((a_s & b_s) << 15);
    if (a_z) return b;
    if (b_z) return a;

    uint16_t a_sig = (uint16_t)(((a_e != 0u) ? 0x0400u : 0u) | a_f);
    uint16_t b_sig = (uint16_t)(((b_e != 0u) ? 0x0400u : 0u) | b_f);
    int a_eb = (a_e == 0u) ? 1 : (int)a_e;
    int b_eb = (b_e == 0u) ? 1 : (int)b_e;
    int a_ge_b = (a_eb > b_eb) || (a_eb == b_eb && a_sig >= b_sig);
    uint16_t big_s = a_ge_b ? a_s : b_s;
    int big_e = a_ge_b ? a_eb : b_eb;
    int sml_e = a_ge_b ? b_eb : a_eb;
    uint32_t big_ext = (uint32_t)(a_ge_b ? a_sig : b_sig) << 3;
    uint32_t sml_sig = (uint32_t)(a_ge_b ? b_sig : a_sig);
    uint32_t sml_ext = sml_sig << 3;
    int diff = big_e - sml_e;
    uint32_t sml_al;
    if (diff >= 15) {
        sml_al = sml_sig ? 1u : 0u;
    } else {
        uint32_t lost = (diff > 0 && (sml_ext & ((1u << diff) - 1u)) != 0u) ? 1u : 0u;
        sml_al = (sml_ext >> diff) | lost;
    }
    uint32_t sig;
    if (a_s ^ b_s) {
        if (big_ext == sml_al) return 0x0000u;
        sig = big_ext - sml_al;
    } else {
        sig = big_ext + sml_al;
    }
    int exp_o = big_e;
    while ((sig & 0x4000u) != 0u) {
        sig = (sig >> 1) | (sig & 1u);
        exp_o++;
    }
    while ((sig & 0x2000u) == 0u && exp_o > 1) {
        sig <<= 1;
        exp_o--;
    }
    uint32_t unit = (sig >> 13) & 1u;
    uint32_t frac = (sig >> 3) & 0x3FFu;
    uint32_t g = (sig >> 2) & 1u, r = (sig >> 1) & 1u, s = sig & 1u;
    uint32_t rnd_up = g & (r | s | (frac & 1u));
    uint32_t sum12 = ((unit << 10) | frac) + rnd_up;
    uint32_t carry = (sum12 >> 11) & 1u;
    int exp_cand = exp_o + (int)carry;
    if (exp_cand >= 31) return (uint16_t)((big_s << 15) | 0x7C00u);
    if (carry == 0u && exp_o == 1 && (sum12 & 0x400u) == 0u) {
        return (uint16_t)((big_s << 15) | (sum12 & 0x3FFu));
    }
    uint16_t fin_frac = (uint16_t)(carry ? ((sum12 >> 1) & 0x3FFu) : (sum12 & 0x3FFu));
    return (uint16_t)((big_s << 15) | (((uint16_t)exp_cand & 0x1Fu) << 10) | fin_frac);
}

static void exec_fp4_cmd(FastCore *c, uint16_t cmd_word) {
    static const uint8_t MAG2[8] = {0, 1, 2, 3, 4, 6, 8, 12};
    static const uint16_t F16_POS[8] = {
        0x0000u, 0x3800u, 0x3C00u, 0x3E00u, 0x4000u, 0x4200u, 0x4400u, 0x4600u
    };
    uint8_t cmd = (uint8_t)(cmd_word & 0x0Fu);
    uint8_t pack_lane = (uint8_t)((cmd_word >> 4) & 0x03u);
    uint16_t a = c->fp4_a;
    uint16_t b = c->fp4_b;

    if (cmd <= 0x6u) {
        uint16_t out = 0;
        for (int lane = 0; lane < 4; lane++) {
            uint8_t an = (uint8_t)((a >> (lane * 4)) & 0xFu);
            uint8_t bn = (uint8_t)((b >> (lane * 4)) & 0xFu);
            uint8_t sa = (an >> 3) & 1u, ma = an & 7u;
            uint8_t sb = (bn >> 3) & 1u, mb = bn & 7u;
            uint8_t rn = 0;
            if (cmd == 0x0u || cmd == 0x1u) {
                uint8_t eff_sb = sb ^ ((cmd == 0x1u) ? 1u : 0u);
                uint8_t vma = MAG2[ma], vmb = MAG2[mb];
                uint8_t rs, rm2;
                if (sa == eff_sb) { rs = sa; rm2 = (uint8_t)(vma + vmb); }
                else if (vma > vmb) { rs = sa; rm2 = (uint8_t)(vma - vmb); }
                else if (vmb > vma) { rs = eff_sb; rm2 = (uint8_t)(vmb - vma); }
                else { rs = 0u; rm2 = 0u; }
                rn = (uint8_t)((rs << 3) | fp4_quant_mag4_rne((uint16_t)rm2 * 2u));
            } else if (cmd == 0x2u) {
                uint8_t rs = sa ^ sb;
                rn = (uint8_t)((rs << 3) | fp4_quant_mag4_rne((uint16_t)MAG2[ma] * (uint16_t)MAG2[mb]));
            } else if (cmd == 0x3u || cmd == 0x4u) {
                int a_lt = (sa && !sb) || (!sa && !sb && ma < mb) || (sa && sb && ma > mb);
                rn = (cmd == 0x4u) ? (a_lt ? bn : an) : (a_lt ? an : bn);
            } else if (cmd == 0x5u) {
                rn = ma;
            } else {
                rn = (uint8_t)(an ^ 0x8u);
            }
            out |= (uint16_t)((uint16_t)(rn & 0xFu) << (lane * 4));
        }
        c->fp4_res = out;
    } else if (cmd == 0x7u || cmd == 0x8u) {
        int32_t dot4 = 0;
        for (int lane = 0; lane < 4; lane++) {
            uint8_t an = (uint8_t)((a >> (lane * 4)) & 0xFu);
            uint8_t bn = (uint8_t)((b >> (lane * 4)) & 0xFu);
            int32_t prod = (int32_t)MAG2[an & 7u] * (int32_t)MAG2[bn & 7u];
            if (((an ^ bn) >> 3) & 1u) dot4 -= prod;
            else dot4 += prod;
        }
        uint16_t dot_f16 = fp4_dot4_to_f16(dot4);
        if (cmd == 0x7u) {
            c->fp4_res = dot_f16;
        } else {
            uint16_t acc_new = fp4_f16_add_rne(c->fp4_acc, dot_f16);
            c->fp4_acc = acc_new;
            c->fp4_res = acc_new;
        }
    } else if (cmd == 0x9u) {
        c->fp4_res = (uint16_t)fp4_f16_to_nib(a);
    } else if (cmd == 0xAu) {
        uint8_t nib = (uint8_t)((a >> ((b & 3u) * 4u)) & 0xFu);
        c->fp4_res = (uint16_t)(((uint16_t)(nib & 8u) << 12) | F16_POS[nib & 7u]);
    } else if (cmd == 0xBu) {
        uint16_t nib = (uint16_t)fp4_f16_to_nib(a);
        uint8_t sh = (uint8_t)(pack_lane * 4u);
        c->fp4_res = (uint16_t)((c->fp4_res & ~(0x000Fu << sh)) | (nib << sh));
    } else if (cmd == 0xCu) {
        c->fp4_res = (uint16_t)((a >> ((b & 3u) * 4u)) & 0xFu);
    }
}

/* -------------------------------------------------------------------------- */
/* SRAM-Streaming VectorEngine DMA (0x0040 - 0x0047, CAP_VEC = b12)           */
/* -------------------------------------------------------------------------- */

static uint16_t vec_f16_mul_rne(uint16_t a, uint16_t b) {
    uint16_t a_s = (a >> 15) & 1u, a_e = (a >> 10) & 0x1Fu, a_f = a & 0x3FFu;
    uint16_t b_s = (b >> 15) & 1u, b_e = (b >> 10) & 0x1Fu, b_f = b & 0x3FFu;
    uint16_t sgn = a_s ^ b_s;
    int a_z = (a_e == 0u && a_f == 0u), b_z = (b_e == 0u && b_f == 0u);
    int a_inf = (a_e == 31u && a_f == 0u), b_inf = (b_e == 31u && b_f == 0u);
    int a_nan = (a_e == 31u && a_f != 0u), b_nan = (b_e == 31u && b_f != 0u);
    if (a_nan || b_nan || (a_z && b_inf) || (b_z && a_inf)) return 0x7E00u;
    if (a_inf || b_inf) return (uint16_t)((sgn << 15) | 0x7C00u);
    if (a_z || b_z) return (uint16_t)(sgn << 15);

    uint32_t sig_a = ((a_e != 0u) ? 0x400u : 0u) | a_f;
    uint32_t sig_b = ((b_e != 0u) ? 0x400u : 0u) | b_f;
    int eff_ea = (a_e == 0u) ? 1 : (int)a_e;
    int eff_eb = (b_e == 0u) ? 1 : (int)b_e;
    uint32_t prod = sig_a * sig_b;
    int msb = 0;
    uint32_t tmp = prod;
    while (tmp > 1u) { tmp >>= 1; msb++; }
    int exp_b = eff_ea + eff_eb + msb - 35;
    uint32_t norm22 = prod << (21 - msb);
    uint32_t sig14 = (((norm22 >> 9) & 0x1FFFu) << 1) | ((norm22 & 0x1FFu) ? 1u : 0u);

    int exp_o = exp_b;
    if (exp_o <= 0) {
        int sh = 1 - exp_o;
        if (sh >= 14) {
            sig14 = sig14 ? 1u : 0u;
        } else {
            uint32_t lost = (sig14 & ((1u << sh) - 1u)) ? 1u : 0u;
            sig14 = (sig14 >> sh) | lost;
        }
        exp_o = 1;
    }
    uint32_t unit = (sig14 >> 13) & 1u;
    uint32_t frac = (sig14 >> 3) & 0x3FFu;
    uint32_t g = (sig14 >> 2) & 1u, r = (sig14 >> 1) & 1u, s = sig14 & 1u;
    uint32_t rnd_up = g & (r | s | (frac & 1u));
    uint32_t sum12 = ((unit << 10) | frac) + rnd_up;
    uint32_t carry = (sum12 >> 11) & 1u;
    int exp_cand = exp_o + (int)carry;
    if (exp_cand >= 31) return (uint16_t)((sgn << 15) | 0x7C00u);
    if (carry == 0u && exp_o == 1 && (sum12 & 0x400u) == 0u) {
        return (uint16_t)((sgn << 15) | (sum12 & 0x3FFu));
    }
    uint16_t fin_frac = (uint16_t)(carry ? ((sum12 >> 1) & 0x3FFu) : (sum12 & 0x3FFu));
    return (uint16_t)((sgn << 15) | (((uint16_t)exp_cand & 0x1Fu) << 10) | fin_frac);
}

static uint16_t vec_fp4_elem(uint8_t cmd, uint16_t a, uint16_t b) {
    static const uint8_t MAG2[8] = {0, 1, 2, 3, 4, 6, 8, 12};
    uint16_t out = 0;
    for (int lane = 0; lane < 4; lane++) {
        uint8_t an = (uint8_t)((a >> (lane * 4)) & 0xFu);
        uint8_t bn = (uint8_t)((b >> (lane * 4)) & 0xFu);
        uint8_t sa = (an >> 3) & 1u, ma = an & 7u;
        uint8_t sb = (bn >> 3) & 1u, mb = bn & 7u;
        uint8_t rn = 0;
        if (cmd == 0x0u || cmd == 0x1u) {
            uint8_t eff_sb = sb ^ ((cmd == 0x1u) ? 1u : 0u);
            uint8_t vma = MAG2[ma], vmb = MAG2[mb];
            uint8_t rs, rm2;
            if (sa == eff_sb) { rs = sa; rm2 = (uint8_t)(vma + vmb); }
            else if (vma > vmb) { rs = sa; rm2 = (uint8_t)(vma - vmb); }
            else if (vmb > vma) { rs = eff_sb; rm2 = (uint8_t)(vmb - vma); }
            else { rs = 0u; rm2 = 0u; }
            rn = (uint8_t)((rs << 3) | fp4_quant_mag4_rne((uint16_t)rm2 * 2u));
        } else if (cmd == 0x2u || cmd == 0x5u) {
            uint8_t rs = sa ^ sb;
            rn = (uint8_t)((rs << 3) | fp4_quant_mag4_rne((uint16_t)MAG2[ma] * (uint16_t)MAG2[mb]));
        } else {
            int a_lt = (sa && !sb) || (!sa && !sb && ma < mb) || (sa && sb && ma > mb);
            rn = (cmd == 0x3u) ? (a_lt ? an : bn) : (a_lt ? bn : an);
        }
        out |= (uint16_t)((uint16_t)(rn & 0xFu) << (lane * 4));
    }
    return out;
}

static void exec_vec_cmd(FastCore *c, uint16_t cmd_word) {
    static const uint8_t MAG2[8] = {0, 1, 2, 3, 4, 6, 8, 12};
    static const uint16_t F16_POS[8] = {
        0x0000u, 0x3800u, 0x3C00u, 0x3E00u, 0x4000u, 0x4200u, 0x4400u, 0x4600u
    };
    if (cmd_word & 0x8000u) {
        c->vec_acc = 0u;
    }
    uint16_t length = c->vec_len;
    if (length == 0u) return;

    uint8_t cmd = (uint8_t)(cmd_word & 0x0Fu);
    uint16_t ptr_a = c->vec_src_a;
    uint16_t ptr_b = c->vec_src_b;
    uint16_t ptr_d = c->vec_dst;
    uint16_t st_a = (uint16_t)(c->vec_stride & 0xFFu);
    uint16_t st_b = (uint16_t)((c->vec_stride >> 8) & 0xFFu);
    uint16_t st_d = (uint16_t)(c->vec_dst_stride & 0xFFu);
    uint32_t mw = c->mem_words;

    for (uint16_t i = 0; i < length; i++) {
        if (cmd == 0xEu) {
            uint16_t packed = 0u;
            for (int lane = 0; lane < 4; lane++) {
                uint16_t h = c->mem[ptr_a % mw];
                ptr_a = (uint16_t)(ptr_a + st_a);
                packed |= (uint16_t)((uint16_t)fp4_f16_to_nib(h) << (lane * 4));
            }
            c->mem[ptr_d % mw] = packed;
            ptr_d = (uint16_t)(ptr_d + st_d);
            continue;
        }
        if (cmd == 0xFu) {
            uint16_t w = c->mem[ptr_a % mw];
            ptr_a = (uint16_t)(ptr_a + st_a);
            for (int lane = 0; lane < 4; lane++) {
                uint8_t nib = (uint8_t)((w >> (lane * 4)) & 0xFu);
                c->mem[ptr_d % mw] = (uint16_t)(((uint16_t)(nib & 8u) << 12) | F16_POS[nib & 7u]);
                ptr_d = (uint16_t)(ptr_d + st_d);
            }
            continue;
        }
        uint16_t va = c->mem[ptr_a % mw];
        ptr_a = (uint16_t)(ptr_a + st_a);
        uint16_t vb = 0u;
        if (cmd <= 0x4u || cmd == 0x6u || cmd == 0x8u || cmd == 0x9u || cmd == 0xAu || cmd == 0xCu) {
            vb = c->mem[ptr_b % mw];
            ptr_b = (uint16_t)(ptr_b + st_b);
        } else if (cmd == 0x5u || cmd == 0xBu) {
            vb = c->vec_src_b;
        }
        if (cmd <= 0x5u || cmd == 0x7u) {
            c->mem[ptr_d % mw] = vec_fp4_elem(cmd, va, vb);
            ptr_d = (uint16_t)(ptr_d + st_d);
        } else if (cmd == 0x6u) {
            int32_t dot4 = 0;
            for (int lane = 0; lane < 4; lane++) {
                uint8_t an = (uint8_t)((va >> (lane * 4)) & 0xFu);
                uint8_t bn = (uint8_t)((vb >> (lane * 4)) & 0xFu);
                int32_t prod = (int32_t)MAG2[an & 7u] * (int32_t)MAG2[bn & 7u];
                if (((an ^ bn) >> 3) & 1u) dot4 -= prod;
                else dot4 += prod;
            }
            c->vec_acc = fp4_f16_add_rne(c->vec_acc, fp4_dot4_to_f16(dot4));
        } else if (cmd == 0x8u) {
            c->mem[ptr_d % mw] = fp4_f16_add_rne(va, vb);
            ptr_d = (uint16_t)(ptr_d + st_d);
        } else if (cmd == 0x9u) {
            c->mem[ptr_d % mw] = fp4_f16_add_rne(va, (uint16_t)(vb ^ 0x8000u));
            ptr_d = (uint16_t)(ptr_d + st_d);
        } else if (cmd == 0xAu || cmd == 0xBu) {
            c->mem[ptr_d % mw] = vec_f16_mul_rne(va, vb);
            ptr_d = (uint16_t)(ptr_d + st_d);
        } else if (cmd == 0xCu) {
            c->vec_acc = fp4_f16_add_rne(c->vec_acc, vec_f16_mul_rne(va, vb));
        } else if (cmd == 0xDu) {
            c->mem[ptr_d % mw] = (va & 0x8000u) ? 0x0000u : va;
            ptr_d = (uint16_t)(ptr_d + st_d);
        }
    }
}

/* -------------------------------------------------------------------------- */
/* Memory Read / Write                                                        */
/* -------------------------------------------------------------------------- */

static uint16_t core_read_mmio(FastSystem *sys, FastCore *c, uint16_t addr) {
    switch (addr) {
        case ADDR_UART_RX:
            if (c->rx_pos < c->rx_len) {
                return (uint16_t)(0x8000u | (uint16_t)c->rx_buf[c->rx_pos++]);
            }
            return 0x0000u;
        case ADDR_UART_TX:
            return 0x0000u;
        case 0x000D:
            if (c->enable_cpuid) return c->core_id;
            break;
        case 0x0010: if (c->enable_math) return c->math_a_lo; break;
        case 0x0011: if (c->enable_math) return c->math_a_hi; break;
        case 0x0012: if (c->enable_math) return c->math_b_lo; break;
        case 0x0013: if (c->enable_math) return c->math_b_hi; break;
        case 0x0014: if (c->enable_math) return (uint16_t)((c->math_div_by_zero & 1u) << 1); break;
        case 0x0015: if (c->enable_math) return c->math_res_lo; break;
        case 0x0016: if (c->enable_math) return c->math_res_hi; break;
        case 0x0018:
            if (c->has_sd) return (uint16_t)((c->sd.cs_n ? 1u : 0u) | ((c->sd.fast_clk ? 1u : 0u) << 1));
            break;
        case 0x0019:
            if (c->has_sd) return 0x0000u;
            break;
        case 0x001A:
            if (c->has_sd) {
                uint8_t v = c->sd.last_rx;
                c->sd.last_rx = 0xFFu;
                return (uint16_t)v;
            }
            break;
        case ADDR_CPU_VER:
            return CPU_VERSION_WORD;
        case ADDR_CPU_CAPS: {
            uint16_t caps = CAP_SHADOW_REGS | CAP_NOC | CAP_CROSS_TRAPS | CAP_EPC_ERET;
            if (c->enable_cpuid) caps |= CAP_CPUID;
            if (c->enable_uart)  caps |= CAP_UART;
            if (c->enable_math)  caps |= CAP_MATH_ACCEL;
            if (c->enable_fpu)   caps |= CAP_FPU;
            if (c->enable_fp4)   caps |= CAP_FP4;
            if (c->enable_vec)   caps |= CAP_VEC;
            if (c->has_sd)       caps |= CAP_SPI;
            return caps;
        }
        case ADDR_CPU_CAPS2:
            return 0x0000u;
        case ADDR_EPC:
            return c->epc;
        case ADDR_NOC_SEL_CH:
            return c->ni.dst_core;
        case ADDR_NOC_RX_DATA:
        case ADDR_NOC_RX_TRYR:
            return noc_fifo_r(sys, c);
        case ADDR_NOC_RX_STAT:
            return noc_rx_stat(sys, c);
        case ADDR_NOC_MBOX_DATA:
            return noc_pop_mbox(sys, c);
        case ADDR_NOC_MBOX_SRC:
            return c->ni.last_mbox_src;
        case ADDR_NOC_CFG_CH_IDX:
            return (uint16_t)c->ni.cfg_ch_idx;
        case ADDR_NOC_CFG_CH_MAP:
            return (uint16_t)((c->ni.dst_core & 0xFFu) << 8);
        case ADDR_NOC_INFO:
            if (c->ni.is_lean) {
                if (c->ni.mesh_w >= 2 && c->ni.mesh_h >= 2) {
                    return (uint16_t)(((c->ni.mesh_h & 0x0Fu) << 12) | ((c->ni.mesh_w & 0x0Fu) << 8) | (c->ni.num_cores & 0xFFu));
                }
                return (uint16_t)(((c->ni.fifo_depth & 0xFFu) << 8) | (c->ni.num_cores & 0xFFu));
            } else {
                return (uint16_t)(((c->ni.num_ch & 0xFFu) << 8) | (c->ni.num_cores & 0xFFu));
            }
        case 0x0038: if (c->enable_fp4) return c->fp4_a; break;
        case 0x0039: if (c->enable_fp4) return c->fp4_b; break;
        case 0x003A: if (c->enable_fp4) return 0x0000u; break;
        case 0x003B: if (c->enable_fp4) return c->fp4_res; break;
        case 0x003C: if (c->enable_fp4) return c->fp4_acc; break;
        case 0x0040: if (c->enable_vec) return c->vec_dst; break;
        case 0x0041: if (c->enable_vec) return c->vec_src_a; break;
        case 0x0042: if (c->enable_vec) return c->vec_src_b; break;
        case 0x0043: if (c->enable_vec) return c->vec_len; break;
        case 0x0044: if (c->enable_vec) return 0x0000u; break;
        case 0x0045: if (c->enable_vec) return c->vec_acc; break;
        case 0x0046: if (c->enable_vec) return c->vec_stride; break;
        case 0x0047: if (c->enable_vec) return c->vec_dst_stride; break;
        default:
            break;
    }
    return c->mem[addr % c->mem_words];
}

static inline uint16_t core_read_mem(FastSystem *sys, FastCore *c, uint16_t addr) {
    if (__builtin_expect(addr > 0x0047u, 1)) {
        return (c->mem_words == MR4_MEM_WORDS) ? c->mem[addr] : c->mem[addr % c->mem_words];
    }
    if (addr < 0x000Du) {
        return c->mem[addr];
    }
    return core_read_mmio(sys, c, addr);
}

static void core_write_mmio(FastSystem *sys, FastCore *c, uint16_t addr, uint16_t val) {
    if (addr == ADDR_UART_TX) {
        if (c->capture_uart && c->tx_buf != NULL) {
            if (c->tx_len < c->tx_cap) {
                c->tx_buf[c->tx_len++] = (uint8_t)(val & 0xFFu);
                if (c->tx_len + 16u >= c->tx_cap) {
                    sys->tx_overflow = 1;
                }
            } else {
                sys->tx_overflow = 1;
            }
        }
        return;
    }

    if (addr <= 0x0009u) {
        if (c->watch_low_mem) {
            int bad = 0;
            if (addr == 0x0004u || addr == 0x0005u) {
                if (val < 0xE000u) bad = 1;
            } else {
                bad = 1;
            }
            if (bad) {
                if (c->bad_writes != NULL && c->bad_write_len < c->bad_write_cap) {
                    FastBadWrite *bw = &c->bad_writes[c->bad_write_len++];
                    bw->cycles = c->cycles;
                    bw->pc = c->pc;
                    bw->addr = addr;
                    bw->val = val;
                    bw->core_id = c->core_id;
                    if (c->bad_write_len + 8u >= c->bad_write_cap) {
                        sys->badwr_overflow = 1;
                    }
                } else {
                    sys->badwr_overflow = 1;
                }
            }
        }
        c->mem[addr] = val;
        return;
    }

    switch (addr) {
        case 0x0010: if (c->enable_math) { c->math_a_lo = val; return; } break;
        case 0x0011: if (c->enable_math) { c->math_a_hi = val; return; } break;
        case 0x0012: if (c->enable_math) { c->math_b_lo = val; return; } break;
        case 0x0013: if (c->enable_math) { c->math_b_hi = val; return; } break;
        case 0x0014: if (c->enable_math) { exec_math_cmd(c, val); return; } break;
        case 0x0015:
        case 0x0016: if (c->enable_math) { return; } break;
        case 0x0018:
            if (c->has_sd) {
                sd_set_ctrl(&c->sd, val);
                c->mem[addr] = val;
                return;
            }
            break;
        case 0x001A:
            if (c->has_sd) {
                c->sd.last_rx = sd_xfer(&c->sd, val);
                return;
            }
            break;
        case ADDR_CPU_VER:
        case ADDR_CPU_CAPS:
        case ADDR_CPU_CAPS2:
            return;
        case ADDR_EPC:
            c->epc = val;
            c->mem[addr] = val;
            return;
        case ADDR_NOC_TX_DATA:
            noc_send(sys, c, 0, val);
            c->mem[addr] = val;
            return;
        case ADDR_NOC_SEL_CH:
            noc_set_sel(c, val);
            c->mem[addr] = c->ni.dst_core;
            return;
        case ADDR_NOC_MBOX_SEND:
            noc_send(sys, c, 1, val);
            c->mem[addr] = val;
            return;
        case ADDR_NOC_CFG_CH_IDX:
            c->ni.cfg_ch_idx = (c->ni.num_ch > 0) ? (uint8_t)(val % c->ni.num_ch) : 0;
            c->mem[addr] = c->ni.cfg_ch_idx;
            return;
        case ADDR_NOC_CFG_CH_MAP:
            c->mem[addr] = val;
            return;
        case 0x0038: if (c->enable_fp4) { c->fp4_a = val; return; } break;
        case 0x0039: if (c->enable_fp4) { c->fp4_b = val; return; } break;
        case 0x003A: if (c->enable_fp4) { exec_fp4_cmd(c, val); return; } break;
        case 0x003B: if (c->enable_fp4) { return; } break;
        case 0x003C: if (c->enable_fp4) { c->fp4_acc = val; return; } break;
        case 0x0040: if (c->enable_vec) { c->vec_dst = val; return; } break;
        case 0x0041: if (c->enable_vec) { c->vec_src_a = val; return; } break;
        case 0x0042: if (c->enable_vec) { c->vec_src_b = val; return; } break;
        case 0x0043: if (c->enable_vec) { c->vec_len = val; return; } break;
        case 0x0044: if (c->enable_vec) { exec_vec_cmd(c, val); return; } break;
        case 0x0045: if (c->enable_vec) { c->vec_acc = val; return; } break;
        case 0x0046: if (c->enable_vec) { c->vec_stride = val; return; } break;
        case 0x0047: if (c->enable_vec) { c->vec_dst_stride = val; return; } break;
        default:
            break;
    }

    c->mem[addr % c->mem_words] = val;
}

static inline void core_write_mem(FastSystem *sys, FastCore *c, uint16_t addr, uint16_t val) {
    if (__builtin_expect(addr > 0x0047u, 1)) {
        if (c->mem_words == MR4_MEM_WORDS) {
            c->mem[addr] = val;
        } else {
            c->mem[addr % c->mem_words] = val;
        }
        return;
    }
    core_write_mmio(sys, c, addr, val);
}

/* -------------------------------------------------------------------------- */
/* Core Single-Slot Execution                                                 */
/* -------------------------------------------------------------------------- */

static inline void trigger_trap(FastCore *c, uint8_t vec) {
    uint16_t target_slot = (uint16_t)(c->trap_base + ((uint16_t)(vec & 0x0Fu) << 4));
    uint16_t ret_pc = (c->slot == 0) ? c->pc : (uint16_t)(c->pc + 1u);
    c->epc = ret_pc;
    if ((vec & 0x0Fu) != 14u) {
        c->r[0] = ret_pc;
    }
    c->pc = target_slot;
    c->slot = 0;
}

static inline void core_step(FastSystem *sys, FastCore *c) {
    if (__builtin_expect(c->halted != 0, 0)) {
        return;
    }

    if (__builtin_expect(c->trap_count > 0, 0)) {
        uint8_t next_vec = c->pending_traps[c->trap_head];
        if ((next_vec == 14u && c->slot == 0) || c->safe_trap_boundary) {
            c->trap_head = (uint8_t)((c->trap_head + 1u) & (MR4_TRAP_Q_CAP - 1));
            c->trap_count--;
            c->safe_trap_boundary = 0;
            trigger_trap(c, next_vec);
            return;
        }
    }

    c->safe_trap_boundary = 0;
    uint16_t current_pc = c->pc;
    uint8_t current_slot = c->slot;
    uint16_t word = (c->mem_words == MR4_MEM_WORDS)
                        ? c->mem[current_pc]
                        : c->mem[current_pc % c->mem_words];
    uint8_t instr = (current_slot == 0) ? (uint8_t)(word & 0xFFu) : (uint8_t)((word >> 8) & 0xFFu);

    uint8_t opcode = (uint8_t)(instr >> 4);
    uint8_t arg    = (uint8_t)(instr & 0x0Fu);
    uint8_t rr     = (uint8_t)((arg >> 2) & 0x03u);
    uint8_t rl     = (uint8_t)(arg & 0x03u);

    if (current_slot == 0) {
        c->slot = 1;
    } else {
        c->slot = 0;
        c->pc = (uint16_t)(current_pc + 1u);
    }
    c->cycles++;

    switch (opcode) {
        case 0x0: /* OP_LD_REG / ERET */
            if (rr == 3 && rl == 3) {
                c->pc = c->epc;
                c->slot = 0;
            } else {
                c->r[rr] = c->r[rl];
            }
            break;

        case 0x1: /* OP_LD_IMM4 */
            c->r[0] = (uint16_t)arg;
            break;

        case 0x2: /* OP_LD_PEEK */
            c->r[rr] = core_read_mem(sys, c, c->r[rl]);
            break;

        case 0x3: /* OP_LD_POKE */
            core_write_mem(sys, c, c->r[rr], c->r[rl]);
            break;

        case 0x4: { /* OP_LD_POP: LD Rr, (Rl++) */
            uint16_t ptr = c->r[rl];
            c->r[rr] = core_read_mem(sys, c, ptr);
            c->r[rl] = (uint16_t)(ptr + 1u);
            break;
        }

        case 0x5: { /* OP_LD_PUSH: LD (--Rr), Rl */
            uint16_t ptr = (uint16_t)(c->r[rr] - 1u);
            uint16_t val_to_write = c->r[rl];
            c->r[rr] = ptr;
            core_write_mem(sys, c, ptr, val_to_write);
            break;
        }

        case 0x6: /* OP_ADD */
            c->r[rr] = (uint16_t)(c->r[rr] + c->r[rl]);
            break;

        case 0x7: /* OP_SUB */
            c->r[rr] = (uint16_t)(c->r[rr] - c->r[rl]);
            break;

        case 0x8: /* OP_OR */
            c->r[rr] = (uint16_t)(c->r[rr] | c->r[rl]);
            break;

        case 0x9: /* OP_XOR */
            c->r[rr] = (uint16_t)(c->r[rr] ^ c->r[rl]);
            break;

        case 0xA: /* OP_AND */
            c->r[rr] = (uint16_t)(c->r[rr] & c->r[rl]);
            break;

        case 0xB: /* OP_SHIFT */
            if (rr == 0) {
                c->r[rl] = (uint16_t)(c->r[rl] << 1);
            } else if (rr == 1) {
                c->r[rl] = (uint16_t)(c->r[rl] >> 1);
            } else if (rr == 2) {
                uint16_t sign = (uint16_t)(c->r[rl] & 0x8000u);
                c->r[rl] = (uint16_t)((c->r[rl] >> 1) | sign);
            } else {
                uint16_t tmp = c->r[rl];
                c->r[rl] = c->shadow_r[rl];
                c->shadow_r[rl] = tmp;
            }
            break;

        case 0xC: /* OP_ROT_INC_DEC */
            if (rr == 0) {
                uint16_t msb = (uint16_t)((c->r[rl] >> 15) & 1u);
                c->r[rl] = (uint16_t)((c->r[rl] << 1) | msb);
            } else if (rr == 1) {
                uint16_t lsb = (uint16_t)(c->r[rl] & 1u);
                c->r[rl] = (uint16_t)((c->r[rl] >> 1) | (lsb << 15));
            } else if (rr == 2) {
                c->r[rl] = (uint16_t)(c->r[rl] + 1u);
            } else {
                c->r[rl] = (uint16_t)(c->r[rl] - 1u);
            }
            break;

        case 0xD: /* OP_JMP_Z */
            if (c->r[rl] == 0) {
                c->pc = c->r[rr];
                c->slot = 0;
            }
            break;

        case 0xE: /* OP_JMP_M */
            if ((c->r[rl] & 0x8000u) != 0) {
                c->pc = c->r[rr];
                c->slot = 0;
            }
            break;

        case 0xF: /* OP_JMP_SPECIAL */
            if (current_slot != 0 && rr != 0) {
                /* Slot-1 alignment fault -> Trap 15 */
                c->r[0] = (uint16_t)(current_pc + 1u);
                c->epc = c->r[0];
                c->pc = (uint16_t)(c->trap_base + (15u << 4));
                c->slot = 0;
                return;
            }
            if (rr == 0) { /* SUB_JMP */
                c->pc = c->r[rl];
                c->slot = 0;
                if (rl == 0) {
                    c->safe_trap_boundary = 1;
                }
            } else if (rr == 1) { /* SUB_LINK */
                uint16_t target = c->r[rl];
                c->r[0] = (uint16_t)(current_pc + 1u);
                c->pc = target;
                c->slot = 0;
            } else if (rr == 2) { /* SUB_PUSH8 */
                uint16_t imm8 = (uint16_t)((word >> 8) & 0xFFu);
                c->r[rl] = (uint16_t)((c->r[rl] << 8) | imm8);
                c->pc = (uint16_t)(current_pc + 1u);
                c->slot = 0;
            } else { /* SUB_TRAP */
                uint16_t vec = (uint16_t)(c->r[rl] & 0x0Fu);
                uint16_t target_slot = (uint16_t)(c->trap_base + (vec << 4));
                c->r[0] = (uint16_t)(current_pc + 1u);
                c->epc = c->r[0];
                c->pc = target_slot;
                c->slot = 0;
            }
            break;
    }
}

/* -------------------------------------------------------------------------- */
/* Prompt Detection Helper                                                    */
/* -------------------------------------------------------------------------- */

static int tx_ends_with_prompt(const uint8_t *buf, uint32_t start, uint32_t len) {
    if (len < start + 6u) {
        return 0;
    }
    if (buf[len - 1] != ' ' || buf[len - 2] != '>') {
        return 0;
    }
    /* Scan back to last '\n' or start */
    uint32_t line_start = len;
    while (line_start > start && buf[line_start - 1] != '\n') {
        line_start--;
    }
    if (len - line_start < 6u) {
        return 0;
    }
    /* Search for "mr4:" inside buf[line_start .. len-2] */
    for (uint32_t i = line_start; i + 4u <= len - 2u; i++) {
        if (buf[i] == 'm' && buf[i + 1] == 'r' && buf[i + 2] == '4' && buf[i + 3] == ':') {
            return 1;
        }
    }
    return 0;
}

/* -------------------------------------------------------------------------- */
/* Exported Batch-Execution API                                               */
/* -------------------------------------------------------------------------- */

MR4_EXPORT int mr4_run_until_prompt(FastSystem *sys, uint64_t max_steps,
                                    uint64_t *steps_executed) {
    if (sys == NULL || sys->num_cores == 0) {
        if (steps_executed) *steps_executed = 0;
        return MR4_RC_MAX_STEPS;
    }
    FastCore *c0 = &sys->cores[0];
    uint32_t tx_start = c0->tx_len;
    uint32_t ncores = sys->num_cores;
    sys->tx_overflow = 0;
    sys->badwr_overflow = 0;

    if (ncores == 2) {
        /* Hot specialization for OS (Core 0) + 1 Worker (Core 1) */
        FastCore *c1 = &sys->cores[1];
        for (uint64_t s = 0; s < max_steps; s++) {
            uint32_t prev_tx = c0->tx_len;
            core_step(sys, c0);
            core_step(sys, c1);
            if (__builtin_expect(c0->halted != 0, 0)) {
                if (steps_executed) *steps_executed = s + 1;
                return MR4_RC_HALTED;
            }
            if (__builtin_expect(c0->tx_len != prev_tx, 0)) {
                if (c0->tx_buf[c0->tx_len - 1] == ' ' &&
                    tx_ends_with_prompt(c0->tx_buf, tx_start, c0->tx_len)) {
                    if (steps_executed) *steps_executed = s + 1;
                    return MR4_RC_PROMPT;
                }
            }
            if (__builtin_expect(sys->tx_overflow != 0, 0)) {
                if (steps_executed) *steps_executed = s + 1;
                return MR4_RC_TX_FULL;
            }
            if (__builtin_expect(sys->badwr_overflow != 0, 0)) {
                if (steps_executed) *steps_executed = s + 1;
                return MR4_RC_BADWR_FULL;
            }
        }
    } else if (ncores == 1) {
        for (uint64_t s = 0; s < max_steps; s++) {
            uint32_t prev_tx = c0->tx_len;
            core_step(sys, c0);
            if (__builtin_expect(c0->halted != 0, 0)) {
                if (steps_executed) *steps_executed = s + 1;
                return MR4_RC_HALTED;
            }
            if (__builtin_expect(c0->tx_len != prev_tx, 0)) {
                if (c0->tx_buf[c0->tx_len - 1] == ' ' &&
                    tx_ends_with_prompt(c0->tx_buf, tx_start, c0->tx_len)) {
                    if (steps_executed) *steps_executed = s + 1;
                    return MR4_RC_PROMPT;
                }
            }
            if (__builtin_expect(sys->tx_overflow != 0, 0)) {
                if (steps_executed) *steps_executed = s + 1;
                return MR4_RC_TX_FULL;
            }
            if (__builtin_expect(sys->badwr_overflow != 0, 0)) {
                if (steps_executed) *steps_executed = s + 1;
                return MR4_RC_BADWR_FULL;
            }
        }
    } else {
        for (uint64_t s = 0; s < max_steps; s++) {
            uint32_t prev_tx = c0->tx_len;
            for (uint32_t i = 0; i < ncores; i++) {
                core_step(sys, &sys->cores[i]);
            }
            if (__builtin_expect(c0->halted != 0, 0)) {
                if (steps_executed) *steps_executed = s + 1;
                return MR4_RC_HALTED;
            }
            if (__builtin_expect(c0->tx_len != prev_tx, 0)) {
                if (c0->tx_buf[c0->tx_len - 1] == ' ' &&
                    tx_ends_with_prompt(c0->tx_buf, tx_start, c0->tx_len)) {
                    if (steps_executed) *steps_executed = s + 1;
                    return MR4_RC_PROMPT;
                }
            }
            if (__builtin_expect(sys->tx_overflow != 0, 0)) {
                if (steps_executed) *steps_executed = s + 1;
                return MR4_RC_TX_FULL;
            }
            if (__builtin_expect(sys->badwr_overflow != 0, 0)) {
                if (steps_executed) *steps_executed = s + 1;
                return MR4_RC_BADWR_FULL;
            }
        }
    }

    if (steps_executed) *steps_executed = max_steps;
    return MR4_RC_MAX_STEPS;
}

MR4_EXPORT int mr4_step_n(FastSystem *sys, uint64_t max_steps,
                          uint8_t stop_on_newline, uint64_t *steps_executed) {
    if (sys == NULL || sys->num_cores == 0) {
        if (steps_executed) *steps_executed = 0;
        return MR4_RC_MAX_STEPS;
    }
    FastCore *c0 = &sys->cores[0];
    uint32_t ncores = sys->num_cores;
    sys->tx_overflow = 0;
    sys->badwr_overflow = 0;

    for (uint64_t s = 0; s < max_steps; s++) {
        uint32_t prev_tx = c0->tx_len;
        for (uint32_t i = 0; i < ncores; i++) {
            core_step(sys, &sys->cores[i]);
        }
        if (__builtin_expect(c0->halted != 0, 0)) {
            if (steps_executed) *steps_executed = s + 1;
            return MR4_RC_HALTED;
        }
        if (stop_on_newline && __builtin_expect(c0->tx_len != prev_tx, 0)) {
            if (c0->tx_buf[c0->tx_len - 1] == '\n') {
                if (steps_executed) *steps_executed = s + 1;
                return MR4_RC_NEWLINE;
            }
        }
        if (__builtin_expect(sys->tx_overflow != 0, 0)) {
            if (steps_executed) *steps_executed = s + 1;
            return MR4_RC_TX_FULL;
        }
        if (__builtin_expect(sys->badwr_overflow != 0, 0)) {
            if (steps_executed) *steps_executed = s + 1;
            return MR4_RC_BADWR_FULL;
        }
    }

    if (steps_executed) *steps_executed = max_steps;
    return MR4_RC_MAX_STEPS;
}
