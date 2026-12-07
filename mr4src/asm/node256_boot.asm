; ==============================================================================
; FILE: mr4src/asm/node256_boot.asm
; Architecture: Unified 256-Core (16x16 Mesh/Torus) Cold-Start Boot ROM
;               (0x0100 - 0x02FF, <= 512 words)
;
; Identical ROM image baked into every hardened `mr4_mesh_tile_256` macro.
; Each core discovers its role at runtime via strapped `CPUID` (0x000D):
;   - Core 0 (Master, (0,0)):
;       1. Prints "MR4 NODE256 OK\r\n" on UART.
;       2. Broadcasts 4 firmware/boot words (0xB007, 0x0101, 0x0202, 0x0303)
;          simultaneously to ALL 255 workers via Hardware Boot Broadcast Wave
;          (`NOC_BCAST_SEND @ 0x002B`, O(W+H) = 30 cycles across 16x16!).
;       3. Reads `NOC_INFO` (0x002A); if (N & 0xFF) == 0 -> N = 256 (0x0100).
;       4. Sweeps MBOX Trap-14 doorbells across ALL workers k = 1..N-1:
;            - Sends MBOX doorbell (0x1000 + k) -> triggers worker Trap 14
;            - Verifies reply == (0x1000 + k + 0xB60D) == (0xC60D + k),
;              proving BOTH lossless 4-word Boot Wave reception AND 16x16
;              Trap-14 round-trip for every worker 1..255!
;       5. Writes 0x600D to [0x0303], prints "NODE256 PASS\r\n", enters echo.
;   - Cores 1..255 (Workers):
;       1. Pop 4 broadcast words from RX FIFO (received via Hardware Boot Wave),
;          accumulating checksum (expected 0xB60D) in SCRATCH_BCAST_SUM.
;       2. Service MBOX Trap-14 doorbells: reply = mbox_data + SCRATCH_BCAST_SUM.
; ==============================================================================

.include "common.inc"

.define TILE_RSP_INIT      0x03FF
.define TILE_ASP_INIT      0x03BF
.define SCRATCH_N          0x0300
.define SCRATCH_K          0x0301
.define SCRATCH_EXP        0x0302
.define SCRATCH_OK         0x0303
.define SCRATCH_MBOX_FLAG  0x0304
.define SCRATCH_MBOX_SRC   0x0305
.define SCRATCH_MBOX_DATA  0x0306
.define SCRATCH_BCAST_SUM  0x0307
.define SCRATCH_BCAST_CNT  0x0308

.define NOC_TX_DATA        0x0020
.define NOC_DST_CORE       0x0021
.define NOC_RX_DATA        0x0022
.define NOC_STAT           0x0023
.define NOC_MBOX_SEND      0x0025
.define NOC_MBOX_DATA      0x0026
.define NOC_MBOX_SRC       0x0027
.define NOC_INFO           0x002A
.define NOC_BCAST_SEND     0x002B

; ==============================================================================
; Direct Stride Vector Table (0x0100 - 0x01FF)
; ==============================================================================
.org 0x0100
_trap0_reset:
    LOAD16  R1, TILE_RSP_INIT
    LD      R0, 4                   ; RSP @ 0x0004
    LD      (R0), R1
    LOAD16  R1, TILE_ASP_INIT
    INC     R0                      ; ASP @ 0x0005
    LD      (R0), R1
    LOAD16  R0, _tile_boot_main
    JMP     R0

.org 0x0110
_msg_node0:
    .asciz  "MR4 NODE256 OK\r\n"
_msg_pass:
    .asciz  "NODE256 PASS\r\n"
_msg_fail:
    .asciz  "NODE256 FAIL\r\n"

; 4-word Hardware Boot Broadcast Wave payload (sum = 0xB60D)
_bcast_words:
    .word   0xB007
    .word   0x0101
    .word   0x0202
    .word   0x0303

; ------------------------------------------------------------------------------
; Hardware Trap 14 ISR Body (pops MBOX_SRC + MBOX_DATA to deassert Trap 14)
; ------------------------------------------------------------------------------
_trap14_body:
    XCHG    R1
    XCHG    R2
    LOAD16  R0, NOC_MBOX_SRC
    LD      R2, (R0)
    LOAD16  R0, NOC_MBOX_DATA
    LD      R1, (R0)                ; pops mbox_valid -> clears Trap 14
    LOAD16  R0, SCRATCH_MBOX_SRC
    LD      (R0), R2
    LOAD16  R0, SCRATCH_MBOX_DATA
    LD      (R0), R1
    LOAD16  R0, SCRATCH_MBOX_FLAG
    LOAD16  R1, 1
    LD      (R0), R1
    XCHG    R2
    XCHG    R1
    XCHG    R0
    ERET

; ------------------------------------------------------------------------------
; Print packed NUL-terminated string pointed to by R2 (compact for 512w ROM)
; ------------------------------------------------------------------------------
_rom_puts:
    RPUSH   R0
_rom_puts_loop:
    LD      R3, (R2++)
    BYTE_GET_LO R1, R3
    LOAD16  R0, _rom_puts_done
    JMP.Z   R0, R1
    RCALL   _putc_r1
    BYTE_GET_HI R1, R3
    LOAD16  R0, _rom_puts_done
    JMP.Z   R0, R1
    RCALL   _putc_r1
    LOAD16  R0, _rom_puts_loop
    JMP     R0
_rom_puts_done:
    RRET

_putc_r1:
    RPUSH   R0
    PUTC    R1
    RRET

.org 0x01E0
_trap14_async:
    ; Non-destructive Trap 14 ISR using shadow bank + ERET
    XCHG    R0
    LOAD16  R0, _trap14_body
    JMP     R0

.org 0x01F0
_trap15_fault:
    LOAD16  R0, _trap15_halt
_trap15_halt:
    JMP     R0

; ==============================================================================
; Unified Tile Boot Entry (0x0200 - 0x02FF)
; ==============================================================================
.org 0x0200
_tile_boot_main:
    ; Clear cold-start scratch flags in dirty SRAM
    LOAD16  R0, SCRATCH_MBOX_FLAG
    LD0     R1
    LD      (R0), R1
    LOAD16  R0, SCRATCH_BCAST_SUM
    LD      (R0), R1

    ; Read strapped CPUID (0x000D = 13): Core 0 -> Master, Cores 1..255 -> Worker
    LD      R0, 13
    LD      R1, (R0)
    LOAD16  R0, _master_main
    JMP.Z   R0, R1

; ------------------------------------------------------------------------------
; Worker Cores (CPUID != 0):
;   Phase 1: Receive 4-word Hardware Boot Broadcast Wave into RX FIFO & sum
;   Phase 2: Service MBOX Trap-14 doorbells, replying with data + BCAST_SUM
; ------------------------------------------------------------------------------
    LOAD16  R0, SCRATCH_BCAST_CNT
    LOAD16  R1, 4
    LD      (R0), R1

_worker_bcast_wait:
    LOAD16  R0, NOC_STAT
    LD      R3, (R0)
    LD      R0, 1
    AND     R3, R0
    LOAD16  R0, _worker_bcast_wait
    JMP.Z   R0, R3

    ; Pop broadcast word and add to SCRATCH_BCAST_SUM
    LOAD16  R0, NOC_RX_DATA
    LD      R1, (R0)
    LOAD16  R0, SCRATCH_BCAST_SUM
    LD      R2, (R0)
    ADD     R2, R1
    LD      (R0), R2

    ; Decrement remaining broadcast word count
    LOAD16  R0, SCRATCH_BCAST_CNT
    LD      R1, (R0)
    DEC     R1
    LD      (R0), R1
    LOAD16  R0, _worker_loop
    JMP.Z   R0, R1
    LOAD16  R0, _worker_bcast_wait
    JMP     R0

_worker_loop:
    LOAD16  R0, SCRATCH_MBOX_FLAG
    LD      R1, (R0)
    LOAD16  R0, _worker_loop
    JMP.Z   R0, R1

    ; Clear software flag
    LOAD16  R0, SCRATCH_MBOX_FLAG
    LD0     R1
    LD      (R0), R1

    ; Set destination core to sender
    LOAD16  R0, SCRATCH_MBOX_SRC
    LD      R2, (R0)
    LOAD16  R0, NOC_DST_CORE
    LD      (R0), R2

    ; Wait for TX ready (NOC_STAT bit 2)
_worker_tx_wait:
    LOAD16  R0, NOC_STAT
    LD      R3, (R0)
    LD      R0, 4
    AND     R3, R0
    LOAD16  R0, _worker_tx_wait
    JMP.Z   R0, R3

    ; Reply = mbox_data + SCRATCH_BCAST_SUM (expected: 0x1000 + k + 0xB60D = 0xC60D + k)
    LOAD16  R0, SCRATCH_MBOX_DATA
    LD      R1, (R0)
    LOAD16  R0, SCRATCH_BCAST_SUM
    LD      R2, (R0)
    ADD     R1, R2
    LOAD16  R0, NOC_TX_DATA
    LD      (R0), R1

    ; Mark worker healthy sentinel
    LOAD16  R0, SCRATCH_OK
    LOAD16  R1, 0x600D
    LD      (R0), R1

    LOAD16  R0, _worker_loop
    JMP     R0

; ------------------------------------------------------------------------------
; Master Core 0: Banner -> Hardware Boot Broadcast Wave -> 255-Worker Trap-14 Sweep
; ------------------------------------------------------------------------------
_master_main:
    LOAD16  R2, _msg_node0
    RCALL   _rom_puts

    ; Emit 4-word Hardware Boot Broadcast Wave to ALL 255 workers simultaneously!
    LOAD16  R2, _bcast_words
    LOAD16  R3, 4
    LOAD16  R0, NOC_BCAST_SEND
_master_bcast_loop:
    LD      R1, (R2++)
    LD      (R0), R1                ; 1-cycle write -> O(W+H)=30c wave across 16x16!
    DEC     R3
    LOAD16  R1, _master_bcast_done
    JMP.Z   R1, R3
    LOAD16  R1, _master_bcast_loop
    JMP     R1
_master_bcast_done:

    ; Discover N = NOC_INFO & 0xFF (0 encodes 256 = 0x0100)
    LOAD16  R0, NOC_INFO
    LD      R1, (R0)
    LOAD16  R2, 0x00FF
    AND     R1, R2
    LOAD16  R0, _master_n_256
    JMP.Z   R0, R1
    LOAD16  R0, _master_n_store
    JMP     R0
_master_n_256:
    LOAD16  R1, 0x0100
_master_n_store:
    LOAD16  R0, SCRATCH_N
    LD      (R0), R1

    ; k = 1
    LOAD16  R1, 1
    LOAD16  R0, SCRATCH_K
    LD      (R0), R1

_master_ping_loop:
    ; Check if k >= N (N - k == 0 -> all workers verified!)
    LOAD16  R0, SCRATCH_K
    LD      R1, (R0)
    LOAD16  R0, SCRATCH_N
    LD      R2, (R0)
    SUB     R2, R1
    LOAD16  R0, _master_node_pass
    JMP.Z   R0, R2

    ; Select destination core k
    LOAD16  R0, NOC_DST_CORE
    LD      (R0), R1

    ; Wait for TX ready
_master_tx_wait:
    LOAD16  R0, NOC_STAT
    LD      R3, (R0)
    LD      R0, 4
    AND     R3, R0
    LOAD16  R0, _master_tx_wait
    JMP.Z   R0, R3

    ; Send MBOX doorbell (0x1000 + k)
    LOAD16  R2, 0x1000
    ADD     R1, R2
    LOAD16  R0, NOC_MBOX_SEND
    LD      (R0), R1

    ; Expected reply = (0x1000 + k) + 0xB60D = 0xC60D + k
    LOAD16  R2, 0xB60D
    ADD     R1, R2
    LOAD16  R0, SCRATCH_EXP
    LD      (R0), R1

    ; Wait for RX FIFO non-empty (NOC_STAT bit 0)
_master_rx_wait:
    LOAD16  R0, NOC_STAT
    LD      R3, (R0)
    LD      R0, 1
    AND     R3, R0
    LOAD16  R0, _master_rx_wait
    JMP.Z   R0, R3

    ; Pop reply and verify == SCRATCH_EXP
    LOAD16  R0, NOC_RX_DATA
    LD      R1, (R0)
    LOAD16  R0, SCRATCH_EXP
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _master_next_k
    JMP.Z   R0, R1

    ; Mismatch -> print FAIL and halt
    LOAD16  R2, _msg_fail
    RCALL   _rom_puts
_master_halt:
    LOAD16  R0, _master_halt
    JMP     R0

_master_next_k:
    LOAD16  R0, SCRATCH_K
    LD      R1, (R0)
    INC     R1
    LD      (R0), R1
    LOAD16  R0, _master_ping_loop
    JMP     R0

_master_node_pass:
    LOAD16  R0, SCRATCH_OK
    LOAD16  R1, 0x600D
    LD      (R0), R1
    LOAD16  R2, _msg_pass
    RCALL   _rom_puts

_done_halt:
    LOAD16  R0, _done_halt
    JMP     R0
