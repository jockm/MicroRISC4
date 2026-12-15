; ==============================================================================
; FILE: mr4src/asm/bootos_thin.asm
; Mr OS Stage-1 Bootloader ("BootOS-Thin") for Colorlight 5A-75B 4K Local BRAM
; (Track S.5 + Track W.1 + Track S.7c RGMII Ethernet UDP)
;
; Fits strictly inside Core 0's 4,096-word local BRAM (0x0100..0x0FFF) on
; `cl5-sdram-8core` (8 full 64K-word SDRAM cores on LFE5U-25F).
;
; Self-relocates at reset from BRAM -> 0xE000 (in Core 0's SDRAM slice),
; installing a 5-word "BOOT" trampoline at 0xEE00..0xEE04 so `SYS_REBOOT`
; can perform a true cold reload of an updated `/MR.OS` from ThinServer!
; ==============================================================================

.include "common.inc"

.ifndef BOOT_DELAY
    .define BOOT_DELAY 2
.endif

.define BT_RELOC_BASE    0xE000
.define BT_MAX_HI        0x0001     ; Max image = 0x0001C000 bytes = 0xE000 words
.define BT_MAX_LO        0xC000

; Hardware MMIO Registers
.define CPU_CAPS_ADDR    0x001C
.define CAP_ETH_MASK     0x2000
.define ETH_CTRL_STAT    0x0048
.define ETH_RX_LEN       0x0049
.define ETH_DATA         0x004A
.define ETH_TX_LEN       0x004B
.define ETH_MAC0         0x004C
.define ETH_MDIO         0x004F

; ThinServer v1 opcodes
.define TS_SESS_OPEN     0x10
.define TS_SESS_RESP     0x11
.define TS_SESS_CLOSE    0x12
.define TS_FILE_OPEN     0x40
.define TS_FILE_OPEN_R   0x41
.define TS_FILE_CLOSE    0x42
.define TS_FILE_READ     0x45
.define TS_FILE_READ_R   0x46

; Compact subroutine entry (4.5 words vs 8 words for RPUSH R0).
; Preserves R1, R2, R3; saves R0 (return addr) onto Return Stack [0x0004].
.macro BENTRY
    XCHG    R0
    LD      R0, 4
    XCHG    R2
    LD      R2, (R0)
    XCHG    R0
    LD      (--R2), R0
    XCHG    R0
    LD      (R0), R2
    XCHG    R2
.endmacro

.macro IMM4 reg, val
    LD      R0, %val
    LD      %reg, R0
.endmacro

.macro FRET
    LOAD16  R0, _bt_rret
    JMP     R0
.endmacro

.macro GOTO label
    LOAD16  R0, %label
    JMP     R0
.endmacro

; ==============================================================================
; STAGE 0: Reset Vector & Self-Relocating Copy Stub (Physical BRAM 0x0100+)
; ==============================================================================
.org 0x0100
_bt_reloc:
    LOAD16  R1, _bt_reloc_src
    LOAD16  R2, BT_RELOC_BASE
    LOAD16  R3, _bt_reloc_end
    SUB     R3, R2
_bt_reloc_loop:
    LOAD16  R0, _bt_reloc_done
    JMP.Z   R0, R3
    LD      R0, (R1++)
    LD      (R2), R0
    INC     R2
    DEC     R3
    GOTO    _bt_reloc_loop
_bt_reloc_done:
    GOTO    _bt_entry

.align
_bt_reloc_src:

; ==============================================================================
; STAGE 1: Relocated BootOS-Thin (Runtime 0xE000+)
; ==============================================================================
.phase BT_RELOC_BASE

_bt_entry:                          ; 0xE000: Boot / cold restart entry
    GOTO    _bt_cold

_bt_rret:
    RRET

_bt_cold:
    LD      R0, 4
    LOAD16  R1, 0xFEFF
    LD      (R0), R1
    INC     R0
    LOAD16  R1, 0xFAFF
    LD      (R0), R1

    LOAD16  R1, _bt_bss_start
    LOAD16  R2, _bt_bss_end
    SUB     R2, R1
    RCALL   bt_memzero

    ; Install resident SYS_REBOOT "BOOT" trampoline at 0xEE00..0xEE04
    LOAD16  R1, tbl_reboot_hdr
    LOAD16  R2, 0xEE00
    IMM4    R3, 5
    RCALL   bt_memcpy

    LD0     R1
    INC     R1
    LOAD16  R0, bt_seq
    LD      (R0), R1
    LOAD16  R0, bt_ip_id
    LD      (R0), R1
    LOAD16  R1, 9000
    LOAD16  R0, bt_srv_port
    LD      (R0), R1

    LOAD16  R1, msg_banner
    RCALL   bt_puts

_bt_auto_loop:
    RCALL   bt_set_mros
    LOAD16  R1, msg_wait
    RCALL   bt_puts
    LOAD16  R2, BOOT_DELAY
_bt_wait_outer:
    LOAD16  R0, _bt_do_autoboot
    JMP.Z   R0, R2
    LOAD16  R3, 4000
_bt_wait_inner:
    LOAD16  R0, _bt_wait_next
    JMP.Z   R0, R3
    RCALL   bt_poll_getc
    INC     R1
    LOAD16  R0, _bt_wait_no_key
    JMP.Z   R0, R1
    DEC     R1
    LD      R0, R1
    LOAD16  R2, 13
    SUB     R0, R2
    LOAD16  R2, _bt_do_autoboot
    JMP.Z   R2, R0
    LD      R0, R1
    LOAD16  R2, 10
    SUB     R0, R2
    LOAD16  R2, _bt_do_autoboot
    JMP.Z   R2, R0
    GOTO    _bt_menu
_bt_wait_no_key:
    DEC     R3
    GOTO    _bt_wait_inner
_bt_wait_next:
    DEC     R2
    GOTO    _bt_wait_outer

_bt_do_autoboot:
    RCALL   bt_try_load

; --- Interactive Boot Menu ---
_bt_menu:
    LOAD16  R1, msg_menu
    RCALL   bt_puts
    RCALL   bt_getc
    RCALL   bt_upper
    LOAD16  R0, bt_tmp0
    LD      (R0), R1
    RCALL   bt_putc
    RCALL   bt_nl
    LOAD16  R0, bt_tmp0
    LD      R1, (R0)

    LD      R2, R1
    LOAD16  R0, 49                  ; '1'
    SUB     R2, R0
    LOAD16  R0, _bt_opt_1
    JMP.Z   R0, R2
    LD      R2, R1
    LOAD16  R0, 50                  ; '2'
    SUB     R2, R0
    LOAD16  R0, _bt_opt_2
    JMP.Z   R0, R2
    LD      R2, R1
    LOAD16  R0, 82                  ; 'R'
    SUB     R2, R0
    LOAD16  R0, _bt_auto_loop
    JMP.Z   R0, R2
    LOAD16  R1, msg_bad_opt
    RCALL   bt_puts
    GOTO    _bt_menu

_bt_opt_1:
    RCALL   bt_set_mros
    RCALL   bt_try_load
    GOTO    _bt_menu

_bt_opt_2:
    LOAD16  R1, msg_path_prompt
    RCALL   bt_puts
    RCALL   bt_readline
    LOAD16  R0, _bt_menu
    JMP.Z   R0, R1
    RCALL   bt_try_load
    GOTO    _bt_menu

; ==============================================================================
; ThinServer Image Loader: Ethernet Bring-Up + /MR.OS Streaming -> 0x0100
; ==============================================================================
bt_try_load:
    BENTRY
    LD0     R1
    LOAD16  R0, bt_handle
    LD      (R0), R1
    RCALL   bt_eth_prepare

    LOAD16  R1, msg_loading
    RCALL   bt_puts
    LOAD16  R1, bt_path
    RCALL   bt_puts
    LOAD16  R1, 32
    RCALL   bt_putc

    ; 1. SESSION_OPEN (0x10)
    LOAD16  R1, tbl_sess_open
    LOAD16  R2, bt_tx_buf + 6
    IMM4    R3, 10
    RCALL   bt_memcpy
    LOAD16  R1, TS_SESS_OPEN
    LOAD16  R2, 20
    IMM4    R3, 12
    RCALL   ts_rpc_chk
    LOAD16  R0, TS_SESS_RESP
    SUB     R1, R0
    LOAD16  R0, _bt_sess_conn
    JMP.Z   R0, R1
    LOAD16  R1, msg_err_srv
_bt_fail:
    RCALL   bt_puts
    RCALL   ts_close_file_and_sess
    FRET
_bt_sess_conn:
    LD      R0, 1
    LOAD16  R1, bt_conn
    LD      (R1), R0

    ; 2. FILE_OPEN (0x40): [1, plen, rel_path]
    RCALL   bt_pack_open_path
    LOAD16  R0, _bt_eopen
    JMP.Z   R0, R1
    INC     R1
    LOAD16  R0, 0xFFFE
    AND     R1, R0
    LD      R0, 4
    ADD     R1, R0
    LD      R2, R1
    LOAD16  R1, TS_FILE_OPEN
    LOAD16  R3, 20
    RCALL   ts_rpc_chk
    LOAD16  R0, TS_FILE_OPEN_R
    SUB     R1, R0
    LOAD16  R0, _bt_open_ok
    JMP.Z   R0, R1
_bt_eopen:
    LOAD16  R1, msg_err_open
    GOTO    _bt_fail

_bt_open_ok:
    LOAD16  R2, bt_rx_buf + 6
    LD      R1, (R2++)
    LOAD16  R0, bt_handle
    LD      (R0), R1
    INC     R2                        ; skip [7]
    LD      R1, (R2++)                ; [8] size_lo
    LOAD16  R0, bt_sz_lo
    LD      (R0), R1
    LD      R3, (R2)                  ; [9] size_hi
    LOAD16  R0, bt_sz_hi
    LD      (R0), R3

    ; Validate size: > 512 and <= 0x0001DC00 (0xEE00 words)
    LD      R2, R3
    LOAD16  R0, _bt_sz_hi0
    JMP.Z   R0, R2
    DEC     R2
    LOAD16  R0, _bt_sz_hi1
    JMP.Z   R0, R2
_bt_esize:
    LOAD16  R1, msg_err_size
    GOTO    _bt_fail
_bt_sz_hi1:
    LOAD16  R2, BT_MAX_LO
    RCALL   bt_ule
    LOAD16  R0, _bt_esize
    JMP.Z   R0, R1
    GOTO    _bt_sz_ok
_bt_sz_hi0:
    LOAD16  R2, 512
    RCALL   bt_ule
    LOAD16  R0, _bt_esize
    JMP.Z   R0, R1

_bt_sz_ok:
    LOAD16  R1, 512
    LOAD16  R0, bt_pos_lo
    LD      (R0), R1
    LD0     R1
    LOAD16  R0, bt_pos_hi
    LD      (R0), R1
    LOAD16  R0, bt_dots
    LD      (R0), R1
    LOAD16  R1, 0x0100
    LOAD16  R0, bt_dst
    LD      (R0), R1

_bt_read_loop:
    LOAD16  R0, bt_pos_hi
    LD      R1, (R0)
    LOAD16  R0, bt_sz_hi
    LD      R2, (R0)
    LD      R3, R1
    SUB     R3, R2
    LOAD16  R0, _bt_chk_lo
    JMP.Z   R0, R3
    LOAD16  R0, _bt_do_read
    JMP.Z   R0, R1
    GOTO    _bt_read_done
_bt_chk_lo:
    LOAD16  R0, bt_sz_lo
    LD      R1, (R0)
    LOAD16  R0, bt_pos_lo
    LD      R2, (R0)
    RCALL   bt_ule
    LOAD16  R0, _bt_do_read
    JMP.Z   R0, R1
    GOTO    _bt_read_done

_bt_do_read:
    LOAD16  R2, bt_tx_buf + 6
    LOAD16  R0, bt_handle
    LD      R1, (R0)
    LD      (R2), R1
    INC     R2
    LOAD16  R1, 256
    LD      (R2), R1
    INC     R2
    LOAD16  R0, bt_pos_lo
    LD      R1, (R0)
    LD      (R2), R1
    INC     R2
    LOAD16  R0, bt_pos_hi
    LD      R1, (R0)
    LD      (R2), R1

    LOAD16  R1, TS_FILE_READ
    IMM4    R2, 8
    LOAD16  R3, 25
    RCALL   ts_rpc_chk
    LOAD16  R0, TS_FILE_READ_R
    SUB     R1, R0
    LOAD16  R0, _bt_read_copy
    JMP.Z   R0, R1
    LOAD16  R1, msg_err_read
    GOTO    _bt_fail

_bt_read_copy:
    LOAD16  R0, bt_rx_buf + 7
    LD      R3, (R0)
    LOAD16  R0, _bt_read_done
    JMP.Z   R0, R3
    LOAD16  R0, bt_tmp1
    LD      (R0), R3

    LOAD16  R0, bt_pos_lo
    LD      R1, (R0)
    LD      R2, R1
    ADD     R2, R3
    LD      (R0), R2
    RCALL   bt_ule
    LOAD16  R0, _bt_pos_carry
    JMP.Z   R0, R1
    GOTO    _bt_pos_done
_bt_pos_carry:
    LOAD16  R0, bt_pos_hi
    LD      R1, (R0)
    INC     R1
    LD      (R0), R1
_bt_pos_done:
    LOAD16  R0, bt_tmp1
    LD      R3, (R0)
    SHIFT.R R3
    LOAD16  R1, bt_rx_buf + 10
    LOAD16  R0, bt_dst
    LD      R2, (R0)
    RCALL   bt_memcpy
    LOAD16  R0, bt_dst
    LD      (R0), R2

    LOAD16  R0, bt_dots
    LD      R1, (R0)
    INC     R1
    LD      (R0), R1
    LOAD16  R0, 0x003F
    AND     R1, R0
    LOAD16  R0, _bt_dot
    JMP.Z   R0, R1
    GOTO    _bt_read_loop
_bt_dot:
    LOAD16  R1, 46
    RCALL   bt_putc
    GOTO    _bt_read_loop

_bt_read_done:
    RCALL   ts_close_file_and_sess
    RCALL   bt_nl
    LOAD16  R0, 0x0100
    LD      R1, (R0)
    LOAD16  R0, _bt_esize
    JMP.Z   R0, R1
    LOAD16  R1, msg_booting
    RCALL   bt_puts
    LOAD16  R0, bt_dst
    LD      R1, (R0)
    LOAD16  R0, 0x0100
    SUB     R1, R0
    RCALL   bt_put_hex16
    LOAD16  R1, msg_booting2
    RCALL   bt_puts
    LOAD16  R0, 0x0100
    JMP     R0

; ==============================================================================
; Dual-Transport ThinServer RPC
; ==============================================================================
ts_close_file_and_sess:
    BENTRY
    LOAD16  R0, bt_handle
    LD      R1, (R0)
    LOAD16  R0, _tcfs_sess
    JMP.Z   R0, R1
    LOAD16  R0, bt_tx_buf + 6
    LD      (R0), R1
    LOAD16  R1, TS_FILE_CLOSE
    IMM4    R2, 2
    IMM4    R3, 10
    RCALL   ts_rpc
_tcfs_sess:
    LOAD16  R0, bt_conn
    LD      R1, (R0)
    LOAD16  R0, _tcs_ret
    JMP.Z   R0, R1
    LD0     R1
    LOAD16  R0, bt_conn
    LD      (R0), R1
    LOAD16  R1, TS_SESS_CLOSE
    LD0     R2
    IMM4    R3, 10
    RCALL   ts_rpc
_tcs_ret:
    FRET

; ts_rpc_chk(...) -> R1 = reply msg_type (or 0xFFFF on timeout/bad status)
ts_rpc_chk:
    BENTRY
    RCALL   ts_rpc
    LOAD16  R0, _trc_bad
    JMP.Z   R0, R1
    LOAD16  R1, 0xFFFF
    FRET
_trc_bad:
    LOAD16  R0, bt_rx_buf
    LD      R1, (R0)
    RCALL   bt_shr8
    FRET

; bt_next_seq() -> R1 = seq
bt_next_seq:
    XCHG    R0
    LOAD16  R2, bt_seq
    LD      R1, (R2)
    LD      R3, R1
    INC     R3
    LOAD16  R0, _bns_st
    JMP.Z   R0, R3
    GOTO    _bns_ok
_bns_st:
    INC     R3
_bns_ok:
    LD      (R2), R3
    LOAD16  R0, bt_exp_seq
    LD      (R0), R1
    XCHG    R0
    JMP     R0

; ts_rpc(R1=mtype, R2=plen_bytes, R3=timeout_outer) -> R1=0 on OK
ts_rpc:
    BENTRY
    LOAD16  R0, bt_rpc_to
    LD      (R0), R3
    RCALL   bt_shl8
    INC     R1
    LOAD16  R0, bt_tmp0
    LD      (R0), R2                ; save plen
    LOAD16  R0, bt_tmp1
    LD      (R0), R1                ; save (mtype << 8) | 1
    RCALL   bt_next_seq             ; R1 = seq (saved in bt_exp_seq)
    LOAD16  R3, bt_tx_buf
    LOAD16  R0, bt_tmp1
    LD      R2, (R0)
    LD      (R3), R2                ; [0] (mtype << 8) | 1
    INC     R3
    LD0     R0
    LD      (R3), R0                ; [1] flags = 0
    INC     R3
    INC     R0
    LD      (R3), R0                ; [2] session_id = 1
    INC     R3
    LD      (R3), R1                ; [3] seq
    INC     R3
    LOAD16  R0, bt_tmp0
    LD      R2, (R0)
    LD      (R3), R2                ; [4] plen
    INC     R3
    LD0     R0
    LD      (R3), R0                ; [5] status = 0

    INC     R2
    SHIFT.R R2
    LD      R0, 6
    ADD     R2, R0
    LOAD16  R0, bt_sf_nw
    LD      (R0), R2

    LOAD16  R0, bt_use_eth
    LD      R1, (R0)
    LOAD16  R0, _ts_rpc_uart
    JMP.Z   R0, R1

    ; Ethernet UDP RPC (3 retransmit attempts with identical seq)
_ts_eth_start:
    LD      R0, 3
    LOAD16  R1, bt_eth_try
    LD      (R1), R0
_ts_eth_retry:
    LOAD16  R0, bt_eth_try
    LD      R1, (R0)
    LOAD16  R0, _ts_eth_fail
    JMP.Z   R0, R1
    DEC     R1
    LOAD16  R0, bt_eth_try
    LD      (R0), R1
    LOAD16  R1, bt_tx_buf
    LOAD16  R0, bt_sf_nw
    LD      R2, (R0)
    RCALL   eth_send_thins_udp
    LOAD16  R0, bt_rpc_to
    LD      R3, (R0)
_ts_eth_outer:
    LOAD16  R0, _ts_eth_retry
    JMP.Z   R0, R3
    DEC     R3
    LOAD16  R2, 1500
_ts_eth_inner:
    LOAD16  R0, _ts_eth_outer
    JMP.Z   R0, R2
    DEC     R2
    LOAD16  R0, bt_tmp0
    LD      (R0), R2
    LOAD16  R0, bt_tmp1
    LD      (R0), R3
    RCALL   eth_poll_frame
    LD      R0, 2
    SUB     R1, R0
    LOAD16  R0, _ts_eth_hit
    JMP.Z   R0, R1
_ts_eth_next:
    LOAD16  R0, bt_tmp0
    LD      R2, (R0)
    LOAD16  R0, bt_tmp1
    LD      R3, (R0)
    GOTO    _ts_eth_inner
_ts_eth_hit:
    LOAD16  R0, bt_eth_rx + 13
    LD      R1, (R0)
    LOAD16  R0, bt_srv_ip
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _ts_eth_src1
    JMP.Z   R0, R1
    GOTO    _ts_eth_next
_ts_eth_src1:
    LOAD16  R0, bt_eth_rx + 14
    LD      R1, (R0)
    LOAD16  R0, bt_srv_ip + 1
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _ts_eth_seqchk
    JMP.Z   R0, R1
    GOTO    _ts_eth_next
_ts_eth_seqchk:
    LOAD16  R0, bt_eth_rx + 24
    LD      R1, (R0)
    LOAD16  R0, bt_exp_seq
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _ts_eth_copy
    JMP.Z   R0, R1
    GOTO    _ts_eth_next
_ts_eth_copy:
    LOAD16  R0, bt_eth_udp_len
    LD      R3, (R0)
    INC     R3
    SHIFT.R R3
    LOAD16  R0, bt_tmp0
    LD      (R0), R3
    LD      R1, R3
    LOAD16  R2, 160
    RCALL   bt_ule
    LOAD16  R0, _ts_eth_do_cp
    JMP.Z   R0, R1
    LOAD16  R0, bt_tmp0
    LD      R3, (R0)
    GOTO    _ts_eth_do_cp2
_ts_eth_do_cp:
    LOAD16  R3, 160
_ts_eth_do_cp2:
    LOAD16  R1, bt_eth_rx + 21
    LOAD16  R2, bt_rx_buf
    RCALL   bt_memcpy
    GOTO    _ts_rpc_got_reply

_ts_eth_fail:
    LD0     R0
    LOAD16  R1, bt_use_eth
    LD      (R1), R0
_ts_rpc_timeout:
    LD0     R1
    INC     R1
    FRET

_ts_rpc_uart:
    LOAD16  R1, bt_tx_buf
    LOAD16  R0, bt_sf_nw
    LD      R2, (R0)
    RCALL   ts_send_frame
_tsu_scan:
    RCALL   bt_ugetb
    INC     R1
    LOAD16  R0, _ts_rpc_timeout
    JMP.Z   R0, R1
    DEC     R1
_tsu_fe:
    LOAD16  R0, 0x00FE
    SUB     R1, R0
    LOAD16  R0, _tsu_got_fe
    JMP.Z   R0, R1
    GOTO    _tsu_scan
_tsu_got_fe:
    RCALL   bt_ugetb
    INC     R1
    LOAD16  R0, _ts_rpc_timeout
    JMP.Z   R0, R1
    DEC     R1
    LD      R2, R1
    LOAD16  R0, 0x00CA
    SUB     R2, R0
    LOAD16  R0, _tsu_got_ca
    JMP.Z   R0, R2
    GOTO    _tsu_fe
_tsu_got_ca:
    RCALL   bt_ugetw
    LOAD16  R0, _tsu_hdr_ok
    JMP.Z   R0, R1
    GOTO    _ts_rpc_timeout
_tsu_hdr_ok:
    ; Validate even, >= 12, <= 320
    LD      R1, R2
    LD      R0, 1
    AND     R1, R0
    LOAD16  R0, _tsu_even
    JMP.Z   R0, R1
    GOTO    _tsu_scan
_tsu_even:
    LOAD16  R0, bt_rx_exp
    LD      (R0), R2
    LD      R1, R2
    LOAD16  R2, 11
    RCALL   bt_ule
    LOAD16  R0, _tsu_ge12
    JMP.Z   R0, R1
    GOTO    _tsu_scan
_tsu_ge12:
    LOAD16  R0, bt_rx_exp
    LD      R1, (R0)
    LOAD16  R2, 320
    RCALL   bt_ule
    LOAD16  R0, _tsu_scan
    JMP.Z   R0, R1

    LOAD16  R0, bt_rx_exp
    LD      R3, (R0)
    SHIFT.R R3
    LOAD16  R2, bt_rx_buf
_tsu_rd_lp:
    LOAD16  R0, _tsu_rd_chk
    JMP.Z   R0, R3
    LOAD16  R0, bt_tmp0
    LD      (R0), R2
    LOAD16  R0, bt_tmp1
    LD      (R0), R3
    RCALL   bt_ugetw
    LOAD16  R0, _tsu_w_ok
    JMP.Z   R0, R1
    GOTO    _ts_rpc_timeout
_tsu_w_ok:
    LOAD16  R0, bt_tmp0
    LD      R3, (R0)
    LD      (R3), R2
    INC     R3
    LD      R2, R3
    LOAD16  R0, bt_tmp1
    LD      R3, (R0)
    DEC     R3
    GOTO    _tsu_rd_lp

_tsu_rd_chk:
    RCALL   bt_ugetw
    LOAD16  R0, _tsu_chk_ok
    JMP.Z   R0, R1
    GOTO    _ts_rpc_timeout
_tsu_chk_ok:
    LOAD16  R0, bt_tmp0
    LD      (R0), R2
    LOAD16  R1, bt_rx_buf
    LOAD16  R0, bt_rx_exp
    LD      R2, (R0)
    SHIFT.R R2
    RCALL   ts_checksum_words
    LOAD16  R0, bt_tmp0
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _tsu_seq_chk
    JMP.Z   R0, R1
    GOTO    _tsu_scan
_tsu_seq_chk:
    LOAD16  R0, bt_rx_buf + 3
    LD      R1, (R0)
    LOAD16  R0, bt_exp_seq
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _ts_rpc_got_reply
    JMP.Z   R0, R1
    GOTO    _tsu_scan

_ts_rpc_got_reply:
    LOAD16  R0, bt_rx_buf + 5
    LD      R1, (R0)
    FRET

bt_ugetb:
    BENTRY
_bugb_reload:
    LOAD16  R3, 8000
_bugb_i:
    LOAD16  R0, _bugb_o
    JMP.Z   R0, R3
    DEC     R3
    RCALL   bt_poll_getc
    LD      R2, R1
    INC     R2
    LOAD16  R0, _bugb_i
    JMP.Z   R0, R2
    FRET
_bugb_o:
    LOAD16  R0, bt_rpc_to
    LD      R2, (R0)
    LOAD16  R0, _bugb_to
    JMP.Z   R0, R2
    DEC     R2
    LOAD16  R0, bt_rpc_to
    LD      (R0), R2
    GOTO    _bugb_reload
_bugb_to:
    LOAD16  R1, 0xFFFF
    FRET

bt_ugetw:
    BENTRY
    RCALL   bt_ugetb
    LD      R2, R1
    INC     R2
    LOAD16  R0, _bugw_to
    JMP.Z   R0, R2
    LOAD16  R0, bt_pw_tmp
    LD      (R0), R1
    RCALL   bt_ugetb
    LD      R2, R1
    INC     R2
    LOAD16  R0, _bugw_to
    JMP.Z   R0, R2
    RCALL   bt_shl8
    LOAD16  R0, bt_pw_tmp
    LD      R2, (R0)
    OR      R2, R1
    LD0     R1
    FRET
_bugw_to:
    LD0     R1
    INC     R1
    FRET

; Leaf: ts_checksum_words(R1=ptr, R2=nwords) -> R1 = s1 ^ s2
ts_checksum_words:
    XCHG    R0
    LD      R0, R2
    SHIFT.L R0
    XCHG    R2
    LD      R2, R0
    XCHG    R2
    LOAD16  R3, 0x5A3C
_tcw_lp:
    LOAD16  R0, _tcw_dn
    JMP.Z   R0, R2
    LD      R0, (R1++)
    DEC     R2
    XCHG    R2
    ADD     R2, R0
    ADD     R3, R2
    XCHG    R2
    GOTO    _tcw_lp
_tcw_dn:
    XCHG    R2
    LD      R1, R2
    XOR     R1, R3
    XCHG    R0
    JMP     R0

; ts_send_frame(R1=pkt_ptr, R2=nwords)
ts_send_frame:
    BENTRY
    LOAD16  R0, bt_sf_ptr
    LD      (R0), R1
    LOAD16  R0, bt_sf_nw
    LD      (R0), R2
    RCALL   ts_checksum_words
    LOAD16  R0, bt_sf_chk
    LD      (R0), R1
    LOAD16  R1, 0x00FE
    RCALL   bt_putc
    LOAD16  R1, 0x00CA
    RCALL   bt_putc
    LOAD16  R0, bt_sf_nw
    LD      R1, (R0)
    SHIFT.L R1
    RCALL   bt_putw
    LOAD16  R0, bt_sf_nw
    LD      R2, (R0)
    LOAD16  R0, bt_sf_ptr
    LD      R3, (R0)
_ts_sf_lp:
    LOAD16  R0, _ts_sf_dn
    JMP.Z   R0, R2
    LD      R1, (R3++)
    RCALL   bt_putw
    DEC     R2
    GOTO    _ts_sf_lp
_ts_sf_dn:
    LOAD16  R0, bt_sf_chk
    LD      R1, (R0)
    RCALL   bt_putw
    FRET

; ==============================================================================
; Compact Clause-22 MDIO & Native RGMII Ethernet Driver
; ==============================================================================

; Pure Leaf: eth_mdio_shift(R1=msb_val, R2=nbits) — clobbers R0, R1, R2, preserves R3!
eth_mdio_shift:
    XCHG    R0
    XCHG    R3
    LOAD16  R3, ETH_MDIO
_ems_lp:
    LOAD16  R0, _ems_dn
    JMP.Z   R0, R2
    DEC     R2
    ROT.L   R1                      ; bit15 -> bit0 (and next bits shift up!)
    LD      R0, R1
    XCHG    R1                      ; save rotated R1 in R1'
    LD      R1, R0
    LD      R0, 1
    AND     R1, R0
    SHIFT.L R1
    LD      R0, 4
    OR      R1, R0                  ; mdio_oe=1, mdio_o=bit, mdc=0
    LD      (R3), R1
    LD      R0, 1
    OR      R1, R0                  ; mdc=1
    LD      (R3), R1
    XCHG    R1                      ; restore rotated R1
    GOTO    _ems_lp
_ems_dn:
    XCHG    R3
    XCHG    R0
    JMP     R0

; Pure Leaf: eth_mdio_bit_in -> R1 = 0/1 (preserves R2, R3)
eth_mdio_bit_in:
    XCHG    R0
    LOAD16  R0, ETH_MDIO
    LD0     R1
    LD      (R0), R1
    INC     R1
    LD      (R0), R1
    LD      R1, (R0)
    ROT.L   R1
    LD      R0, 1
    AND     R1, R0
    XCHG    R0
    JMP     R0

; eth_mdio_rw(R1=reg, R2=val_or_0, R3=is_write) -> R1 = read_val
eth_mdio_rw:
    BENTRY
    LOAD16  R0, bt_eth_mval
    LD      (R0), R2
    LOAD16  R0, bt_eth_op
    LD      (R0), R3
    ; Compute 14-bit header: 0x4000 | (is_write ? 0x1000 : 0x2000) | (phy << 7) | (reg << 2)
    SHIFT.L R1
    SHIFT.L R1
    LOAD16  R0, 0x007C
    AND     R1, R0
    LOAD16  R2, 0x2000
    LOAD16  R0, _emrw_op
    JMP.Z   R0, R3
    LOAD16  R2, 0x1000
_emrw_op:
    LOAD16  R0, 0x4000
    OR      R1, R0
    OR      R1, R2
    LOAD16  R0, bt_phy_addr
    LD      R2, (R0)                ; phy << 7 = (phy << 8) >> 1
    LOAD16  R0, bt_tmp0
    LD      (R0), R1
    LD      R1, R2
    RCALL   bt_shl8
    SHIFT.R R1
    LOAD16  R0, bt_tmp0
    LD      R2, (R0)
    OR      R1, R2
    LD      (R0), R1                ; bt_tmp0 = hdr14 in bits[15:2]

    LOAD16  R1, 0xFFFF
    LOAD16  R2, 16
    RCALL   eth_mdio_shift          ; 16 ones preamble
    LOAD16  R0, bt_tmp0
    LD      R1, (R0)
    LOAD16  R2, 14
    RCALL   eth_mdio_shift          ; ST + OP + PHY + REG

    LOAD16  R0, bt_eth_op
    LD      R3, (R0)
    LOAD16  R0, _emrw_rd
    JMP.Z   R0, R3
    ; Write path: TA=10 (0x8000, 2b), val (16b)
    LOAD16  R1, 0x8000
    IMM4    R2, 2
    RCALL   eth_mdio_shift
    LOAD16  R0, bt_eth_mval
    LD      R1, (R0)
    LOAD16  R2, 16
    RCALL   eth_mdio_shift
    LD0     R2
    GOTO    _emrw_end
_emrw_rd:
    RCALL   eth_mdio_bit_in
    RCALL   eth_mdio_bit_in
    LD0     R2
    LOAD16  R3, 16
_emrw_lp:
    LOAD16  R0, _emrw_end
    JMP.Z   R0, R3
    SHIFT.L R2
    RCALL   eth_mdio_bit_in
    OR      R2, R1
    DEC     R3
    GOTO    _emrw_lp
_emrw_end:
    LOAD16  R0, ETH_MDIO
    LD0     R1
    LD      (R0), R1
    LD      R1, R2
    FRET

; eth_send_tx(R1 = frame_bytes) — transmits bt_eth_tx
eth_send_tx:
    BENTRY
    LOAD16  R0, bt_eth_txlen
    LD      (R0), R1
_est_wait:
    LOAD16  R0, ETH_CTRL_STAT
    LD      R1, (R0)
    LOAD16  R0, 0x0010
    AND     R1, R0
    LOAD16  R0, _est_go
    JMP.Z   R0, R1
    GOTO    _est_wait
_est_go:
    LOAD16  R0, bt_eth_txlen
    LD      R3, (R0)
    INC     R3
    SHIFT.R R3
    LOAD16  R1, bt_eth_tx
    LOAD16  R2, ETH_DATA
_est_lp:
    LOAD16  R0, _est_dn
    JMP.Z   R0, R3
    LD      R0, (R1++)
    LD      (R2), R0
    DEC     R3
    GOTO    _est_lp
_est_dn:
    LOAD16  R0, bt_eth_txlen
    LD      R1, (R0)
    LOAD16  R0, ETH_TX_LEN
    LD      (R0), R1
    FRET

; Compute 16-bit IPv4 checksum over bt_eth_tx[7..16] -> R1
eth_ip_csum:
    BENTRY
    LD0     R3
    LD0     R2
_eic_lp:
    IMM4    R1, 10
    SUB     R1, R2
    LOAD16  R0, _eic_dn
    JMP.Z   R0, R1
    LOAD16  R0, bt_eth_op
    LD      (R0), R2
    LOAD16  R0, bt_eth_tx + 7
    ADD     R0, R2
    LD      R1, (R0)
    ADD     R3, R1
    LOAD16  R0, bt_eth_reg
    LD      (R0), R3
    LD      R2, R3
    RCALL   bt_ule                  ; 1 iff w <= sum (no carry)
    LOAD16  R0, bt_eth_reg
    LD      R3, (R0)
    LOAD16  R0, _eic_noc
    JMP.Z   R0, R1
    GOTO    _eic_nx
_eic_noc:
    INC     R3
_eic_nx:
    LOAD16  R0, bt_eth_op
    LD      R2, (R0)
    INC     R2
    GOTO    _eic_lp
_eic_dn:
    LD      R1, R3
    LOAD16  R0, 0xFFFF
    XOR     R1, R0
    FRET

; Build UDP frame & transmit
; eth_send_udp(R1=dst_mac, R2=dst_ip, R3=pay_bytes) with bt_udp_sp, bt_udp_dp
eth_send_udp:
    BENTRY
    LOAD16  R0, bt_tmp0
    LD      (R0), R2
    LOAD16  R0, bt_tmp1
    LD      (R0), R3
    LOAD16  R2, bt_eth_tx
    IMM4    R3, 3
    RCALL   bt_memcpy
    LOAD16  R1, bt_mac
    LOAD16  R2, bt_eth_tx + 3
    IMM4    R3, 3
    RCALL   bt_memcpy
    LOAD16  R1, tbl_ip_udp
    LOAD16  R2, bt_eth_tx + 6
    IMM4    R3, 7
    RCALL   bt_memcpy
    LOAD16  R0, bt_tmp1
    LD      R1, (R0)
    LOAD16  R2, 28
    ADD     R1, R2
    RCALL   bt_bswap
    LOAD16  R0, bt_eth_tx + 8
    LD      (R0), R1
    LOAD16  R0, bt_ip_id
    LD      R1, (R0)
    LD      R2, R1
    INC     R2
    LD      (R0), R2
    RCALL   bt_bswap
    LOAD16  R0, bt_eth_tx + 9
    LD      (R0), R1
    LOAD16  R1, bt_ip
    LOAD16  R2, bt_eth_tx + 13
    IMM4    R3, 2
    RCALL   bt_memcpy
    LOAD16  R0, bt_tmp0
    LD      R1, (R0)
    LOAD16  R2, bt_eth_tx + 15
    IMM4    R3, 2
    RCALL   bt_memcpy
    RCALL   eth_ip_csum
    LOAD16  R0, bt_eth_tx + 12
    LD      (R0), R1
    LOAD16  R0, bt_udp_sp
    LD      R1, (R0)
    RCALL   bt_bswap
    LOAD16  R0, bt_eth_tx + 17
    LD      (R0), R1
    LOAD16  R0, bt_udp_dp
    LD      R1, (R0)
    RCALL   bt_bswap
    LOAD16  R0, bt_eth_tx + 18
    LD      (R0), R1
    LOAD16  R0, bt_tmp1
    LD      R1, (R0)
    LD      R0, 8
    ADD     R1, R0
    RCALL   bt_bswap
    LOAD16  R0, bt_eth_tx + 19
    LD      (R0), R1
    LOAD16  R0, bt_eth_tx + 20
    LD0     R1
    LD      (R0), R1
    LOAD16  R0, bt_tmp1
    LD      R1, (R0)
    LOAD16  R0, 42
    ADD     R1, R0
    RCALL   eth_send_tx
    FRET

eth_send_thins_udp:
    BENTRY
    LOAD16  R0, bt_sf_nw
    LD      (R0), R2
    LOAD16  R2, bt_eth_tx + 21
    LD      R3, R2
    LOAD16  R0, bt_sf_nw
    LD      R3, (R0)
    RCALL   bt_memcpy
    LOAD16  R1, 49152
    LOAD16  R0, bt_udp_sp
    LD      (R0), R1
    LOAD16  R0, bt_srv_port
    LD      R1, (R0)
    LOAD16  R0, bt_udp_dp
    LD      (R0), R1
    LOAD16  R1, bt_srv_mac
    LOAD16  R2, bt_srv_ip
    LOAD16  R0, bt_sf_nw
    LD      R3, (R0)
    SHIFT.L R3
    RCALL   eth_send_udp
    FRET

; eth_poll_frame() -> R1 = 0 (none/ARP), 1 (DHCP), 2 (ThinServer)
eth_poll_frame:
    BENTRY
    LOAD16  R0, ETH_CTRL_STAT
    LD      R1, (R0)
    LD      R0, 1
    AND     R1, R0
    LOAD16  R0, _epf_read
    JMP.Z   R0, R1
    GOTO    _epf_has
_epf_read:
    LD0     R1
    FRET
_epf_has:
    LOAD16  R0, ETH_RX_LEN
    LD      R1, (R0)
    LOAD16  R0, bt_eth_rxlen
    LD      (R0), R1
    LOAD16  R0, 14
    SUB     R1, R0
    LOAD16  R0, _epf_len_bad
    JMP.M   R0, R1
    GOTO    _epf_len_ok
_epf_len_bad:
    LOAD16  R0, ETH_RX_LEN
    LD0     R1
    INC     R1
    LD      (R0), R1
    LD0     R1
    FRET
_epf_len_ok:
    LOAD16  R0, bt_eth_rxlen
    LD      R2, (R0)
    INC     R2
    SHIFT.R R2
    LOAD16  R0, bt_eth_fnw
    LD      (R0), R2
    LOAD16  R3, 200
    LD      R1, R3
    SUB     R1, R2
    LOAD16  R0, _epf_cpy_set
    JMP.M   R0, R1
    LD      R3, R2
_epf_cpy_set:
    LOAD16  R0, bt_eth_cpy
    LD      (R0), R3
    LOAD16  R1, ETH_DATA
    LOAD16  R2, bt_eth_rx
_epf_pop:
    LOAD16  R0, _epf_pop_dn
    JMP.Z   R0, R3
    LD      R0, (R1)
    LD      (R2), R0
    INC     R2
    DEC     R3
    GOTO    _epf_pop
_epf_pop_dn:
    LOAD16  R0, bt_eth_fnw
    LD      R1, (R0)
    LOAD16  R0, bt_eth_cpy
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _epf_disp
    JMP.Z   R0, R1
    LOAD16  R0, ETH_RX_LEN
    LD0     R1
    INC     R1
    LD      (R0), R1
_epf_disp:
    ; Signed flen < 42 check (safe since flen >= 14 <= 1514)
    LOAD16  R0, bt_eth_rxlen
    LD      R1, (R0)
    LOAD16  R0, 42
    SUB     R1, R0
    LOAD16  R0, _epf_ret0
    JMP.M   R0, R1

    LOAD16  R0, bt_eth_rx + 6
    LD      R1, (R0)
    LOAD16  R0, 0x0608
    SUB     R1, R0
    LOAD16  R0, _epf_arp
    JMP.Z   R0, R1
    LOAD16  R0, bt_eth_rx + 6
    LD      R1, (R0)
    LOAD16  R0, 0x0008
    SUB     R1, R0
    LOAD16  R0, _epf_ip
    JMP.Z   R0, R1
_epf_ret0:
    LD0     R1
    FRET

_epf_arp:
    LOAD16  R0, bt_eth_rx + 10
    LD      R1, (R0)
    LOAD16  R0, 0x0100
    SUB     R1, R0
    LOAD16  R0, _epf_arp_go
    JMP.Z   R0, R1
    GOTO    _epf_ret0
_epf_arp_go:
    LOAD16  R0, bt_ip
    LD      R1, (R0++)
    LD      R2, (R0)
    OR      R1, R2
    LOAD16  R0, _epf_ret0
    JMP.Z   R0, R1
    LOAD16  R0, bt_eth_rx + 19
    LD      R1, (R0)
    LOAD16  R0, bt_ip
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _epf_a1
    JMP.Z   R0, R1
    GOTO    _epf_ret0
_epf_a1:
    LOAD16  R0, bt_eth_rx + 20
    LD      R1, (R0)
    LOAD16  R0, bt_ip + 1
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _epf_arep
    JMP.Z   R0, R1
    GOTO    _epf_ret0
_epf_arep:
    LOAD16  R1, bt_eth_rx + 11
    LOAD16  R2, bt_eth_tx
    IMM4    R3, 3
    RCALL   bt_memcpy
    LOAD16  R1, bt_mac
    LOAD16  R2, bt_eth_tx + 3
    IMM4    R3, 3
    RCALL   bt_memcpy
    LOAD16  R1, tbl_arp_hdr
    LOAD16  R2, bt_eth_tx + 6
    IMM4    R3, 5
    RCALL   bt_memcpy
    LOAD16  R1, bt_mac
    LOAD16  R2, bt_eth_tx + 11
    IMM4    R3, 3
    RCALL   bt_memcpy
    LOAD16  R1, bt_ip
    LOAD16  R2, bt_eth_tx + 14
    IMM4    R3, 2
    RCALL   bt_memcpy
    LOAD16  R1, bt_eth_rx + 11
    LOAD16  R2, bt_eth_tx + 16
    IMM4    R3, 5
    RCALL   bt_memcpy
    LOAD16  R1, 42
    RCALL   eth_send_tx
    GOTO    _epf_ret0

_epf_ip:
    LOAD16  R0, bt_eth_rx + 7
    LD      R1, (R0)
    LOAD16  R0, 0x00FF
    AND     R1, R0
    LOAD16  R0, 0x0045
    SUB     R1, R0
    LOAD16  R0, _epf_v45
    JMP.Z   R0, R1
    GOTO    _epf_ret0
_epf_v45:
    LOAD16  R0, bt_eth_rx + 11
    LD      R1, (R0)
    RCALL   bt_shr8
    LOAD16  R0, 17
    SUB     R1, R0
    LOAD16  R0, _epf_udp
    JMP.Z   R0, R1
    GOTO    _epf_ret0
_epf_udp:
    LOAD16  R0, bt_eth_rx + 8
    LD      R1, (R0)
    RCALL   bt_bswap
    LOAD16  R0, bt_eth_rxlen
    LD      R2, (R0)
    LOAD16  R0, 14
    ADD     R1, R0
    RCALL   bt_ule
    LOAD16  R0, _epf_ret0
    JMP.Z   R0, R1
    LOAD16  R0, bt_eth_rx + 19
    LD      R1, (R0)
    RCALL   bt_bswap
    LOAD16  R0, bt_tmp0
    LD      (R0), R1
    IMM4    R2, 7
    RCALL   bt_ule
    LOAD16  R0, _epf_ulen
    JMP.Z   R0, R1
    GOTO    _epf_ret0
_epf_ulen:
    LOAD16  R0, bt_tmp0
    LD      R1, (R0)
    LD      R0, 8
    SUB     R1, R0
    LOAD16  R0, bt_eth_udp_len
    LD      (R0), R1
    LOAD16  R0, bt_eth_rx + 18
    LD      R1, (R0)
    RCALL   bt_bswap
    LD      R2, R1
    LOAD16  R0, 68
    SUB     R2, R0
    LOAD16  R0, _epf_r1
    JMP.Z   R0, R2
    LOAD16  R0, 49152
    SUB     R1, R0
    LOAD16  R0, _epf_r2
    JMP.Z   R0, R1
    GOTO    _epf_ret0
_epf_r1:
    LD0     R1
    INC     R1
    FRET
_epf_r2:
    IMM4    R1, 2
    FRET

; eth_send_dhcp(R1 = msg_type 1 or 3)
eth_send_dhcp:
    BENTRY
    LOAD16  R0, bt_dhcp_mtype
    LD      (R0), R1
    LOAD16  R1, bt_eth_tx + 21
    LOAD16  R2, 130
    RCALL   bt_memzero
    LOAD16  R0, bt_eth_tx + 21
    LOAD16  R1, 0x0101
    LD      (R0), R1
    INC     R0
    LOAD16  R1, 0x0006
    LD      (R0), R1
    INC     R0
    LOAD16  R1, 0x524D
    LD      (R0), R1
    INC     R0
    LOAD16  R1, 0x0134
    LD      (R0), R1
    LOAD16  R0, bt_eth_tx + 26
    LOAD16  R1, 0x0080
    LD      (R0), R1
    LOAD16  R1, bt_mac
    LOAD16  R2, bt_eth_tx + 35
    IMM4    R3, 3
    RCALL   bt_memcpy
    LOAD16  R0, bt_eth_tx + 139
    LOAD16  R1, 0x8263
    LD      (R0), R1
    INC     R0
    LOAD16  R1, 0x6353
    LD      (R0), R1
    ; Word-aligned DHCP options using 0x00 PAD byte at byte 285
    INC     R0
    LOAD16  R1, 0x0135              ; [141] opt 53, len 1
    LD      (R0), R1
    INC     R0
    LOAD16  R2, bt_dhcp_mtype
    LD      R1, (R2)                ; [142] mtype, PAD(0)
    LD      (R0), R1
    INC     R0
    LD      R2, R0                  ; R2 = &tx[143]
    LOAD16  R0, 3
    SUB     R1, R0
    LOAD16  R0, _esd_req
    JMP.Z   R0, R1
    LOAD16  R1, 0x00FF              ; [143] END
    LD      (R2), R1
    GOTO    _esd_go
_esd_req:
    LOAD16  R1, 0x0432              ; [143] opt 50, len 4
    LD      (R2), R1
    INC     R2
    LOAD16  R1, bt_off_ip
    LD      R0, (R1++)
    LD      (R2), R0                ; [144]
    INC     R2
    LD      R0, (R1)
    LD      (R2), R0                ; [145]
    INC     R2
    LOAD16  R1, 0x0436              ; [146] opt 54, len 4
    LD      (R2), R1
    INC     R2
    LOAD16  R1, bt_off_srv
    LD      R0, (R1++)
    LD      (R2), R0                ; [147]
    INC     R2
    LD      R0, (R1)
    LD      (R2), R0                ; [148]
    INC     R2
    LOAD16  R1, 0x00FF              ; [149] END
    LD      (R2), R1
_esd_go:
    LOAD16  R1, 68
    LOAD16  R0, bt_udp_sp
    LD      (R0), R1
    LOAD16  R1, 67
    LOAD16  R0, bt_udp_dp
    LD      (R0), R1
    LOAD16  R1, tbl_bcast
    LOAD16  R2, tbl_bcast
    LOAD16  R3, 260
    RCALL   eth_send_udp
    FRET

; eth_parse_dhcp() -> R1 = mtype (2=OFFER, 5=ACK) or 0
eth_parse_dhcp:
    BENTRY
    LOAD16  R0, bt_eth_udp_len
    LD      R1, (R0)
    LOAD16  R0, 244
    SUB     R1, R0
    LOAD16  R0, _epd_0
    JMP.M   R0, R1
    LOAD16  R0, bt_eth_rx + 21
    LD      R1, (R0)
    LOAD16  R0, 0x0102
    SUB     R1, R0
    LOAD16  R0, _epd_opok
    JMP.Z   R0, R1
_epd_0:
    LD0     R1
    FRET
_epd_opok:
    LOAD16  R0, bt_eth_rx + 23
    LD      R1, (R0)
    LOAD16  R0, 0x524D
    SUB     R1, R0
    LOAD16  R0, _epd_x1
    JMP.Z   R0, R1
    GOTO    _epd_0
_epd_x1:
    LOAD16  R0, bt_eth_rx + 24
    LD      R1, (R0)
    LOAD16  R0, 0x0134
    SUB     R1, R0
    LOAD16  R0, _epd_x2
    JMP.Z   R0, R1
    GOTO    _epd_0
_epd_x2:
    LOAD16  R0, bt_eth_rx + 139
    LD      R1, (R0)
    LOAD16  R0, 0x8263
    SUB     R1, R0
    LOAD16  R0, _epd_ck1
    JMP.Z   R0, R1
    GOTO    _epd_0
_epd_ck1:
    LOAD16  R0, bt_eth_rx + 140
    LD      R1, (R0)
    LOAD16  R0, 0x6353
    SUB     R1, R0
    LOAD16  R0, _epd_ck
    JMP.Z   R0, R1
    GOTO    _epd_0
_epd_ck:
    LOAD16  R1, bt_eth_rx + 29
    LOAD16  R2, bt_off_ip
    IMM4    R3, 2
    RCALL   bt_memcpy
    LOAD16  R1, bt_eth_rx + 31
    LOAD16  R2, bt_off_srv
    IMM4    R3, 2
    RCALL   bt_memcpy

    LD0     R1
    LOAD16  R0, bt_dhcp_mtype
    LD      (R0), R1
    LOAD16  R0, bt_eth_udp_len
    LD      R1, (R0)
    LOAD16  R0, 42
    ADD     R1, R0
    LOAD16  R2, 400
    SUB     R2, R1
    LOAD16  R0, _epd_end_ok
    JMP.M   R0, R2
    GOTO    _epd_cap_done
_epd_end_ok:
    LOAD16  R1, 400
_epd_cap_done:
    LOAD16  R0, bt_tmp1
    LD      (R0), R1                ; end_off <= 400
    LOAD16  R2, 282
_epd_lp:
    LOAD16  R0, bt_tmp1
    LD      R1, (R0)
    SUB     R1, R2
    LOAD16  R0, _epd_dn
    JMP.Z   R0, R1
    JMP.M   R0, R1
    LOAD16  R1, bt_eth_rx
    RCALL   bt_getb
    LD      R3, R1
    LOAD16  R0, 255
    SUB     R3, R0
    LOAD16  R0, _epd_dn
    JMP.Z   R0, R3
    LOAD16  R0, _epd_pad
    JMP.Z   R0, R1
    LOAD16  R0, bt_dhcp_op
    LD      (R0), R1
    INC     R2
    LOAD16  R0, bt_tmp1
    LD      R1, (R0)
    SUB     R1, R2
    LOAD16  R0, _epd_dn
    JMP.Z   R0, R1
    JMP.M   R0, R1
    LOAD16  R1, bt_eth_rx
    RCALL   bt_getb                 ; olen
    INC     R2                      ; data_start = pos + 2
    LOAD16  R0, bt_eth_cpy
    LD      (R0), R1
    LOAD16  R0, bt_tmp1
    LD      R3, (R0)                ; end_off
    SUB     R3, R2
    SUB     R3, R1                  ; end_off - (pos + 2 + olen)
    LOAD16  R0, _epd_dn
    JMP.M   R0, R3
    LOAD16  R0, bt_dhcp_op
    LD      R1, (R0)
    LOAD16  R0, 53
    SUB     R1, R0
    LOAD16  R0, _epd_53
    JMP.Z   R0, R1
    LOAD16  R0, bt_dhcp_op
    LD      R1, (R0)
    LOAD16  R0, 54
    SUB     R1, R0
    LOAD16  R0, _epd_54
    JMP.Z   R0, R1
_epd_nx:
    LOAD16  R0, bt_eth_cpy
    LD      R1, (R0)
    ADD     R2, R1
    GOTO    _epd_lp
_epd_pad:
    INC     R2
    GOTO    _epd_lp
_epd_53:
    LOAD16  R0, bt_eth_cpy
    LD      R1, (R0)
    LOAD16  R0, _epd_nx
    JMP.Z   R0, R1
    LOAD16  R1, bt_eth_rx
    RCALL   bt_getb
    LOAD16  R0, bt_dhcp_mtype
    LD      (R0), R1
    GOTO    _epd_nx
_epd_54:
    LOAD16  R0, bt_eth_cpy
    LD      R1, (R0)
    LD      R0, 4
    SUB     R1, R0
    LOAD16  R0, _epd_nx
    JMP.M   R0, R1
    LD0     R3
_epd_54l:
    LD      R0, 4
    LD      R1, R0
    SUB     R1, R3
    LOAD16  R0, _epd_nx_r
    JMP.Z   R0, R1
    LOAD16  R1, bt_eth_rx
    RCALL   bt_getb
    LOAD16  R0, bt_tmp0
    LD      (R0), R2
    LOAD16  R2, bt_off_srv
    RCALL   bt_setb
    LOAD16  R0, bt_tmp0
    LD      R2, (R0)
    INC     R2
    INC     R3
    GOTO    _epd_54l
_epd_nx_r:
    ; R2 already advanced by 4; subtract 4 or jump to _epd_nx with olen-4!
    ; Even simpler: don't increment R2 or reload?Wait: R2 advanced by 4, need + (olen - 4):
    LOAD16  R0, bt_eth_cpy
    LD      R1, (R0)
    LD      R0, 4
    SUB     R1, R0
    ADD     R2, R1
    GOTO    _epd_lp
_epd_dn:
    LOAD16  R0, bt_dhcp_mtype
    LD      R1, (R0)
    FRET

bt_eth_prepare:
    BENTRY
    LOAD16  R0, CPU_CAPS_ADDR
    LD      R1, (R0)
    LOAD16  R0, CAP_ETH_MASK
    AND     R1, R0
    LOAD16  R0, _bep_0
    JMP.Z   R0, R1
    LOAD16  R0, bt_use_eth
    LD      R1, (R0)
    LOAD16  R0, _bep_go
    JMP.Z   R0, R1
    FRET
_bep_0:
    LD0     R1
    LOAD16  R0, bt_use_eth
    LD      (R0), R1
    FRET

_bep_go:
    LOAD16  R1, ETH_MAC0
    LOAD16  R2, bt_mac
    IMM4    R3, 3
    RCALL   bt_memcpy

    ; Probe PHY 1..7 then 0
    LD0     R3
    INC     R3
_bep_pr:
    IMM4    R1, 8
    SUB     R1, R3
    LOAD16  R0, _bep_p0
    JMP.Z   R0, R1
    LOAD16  R0, bt_phy_addr
    LD      (R0), R3
    IMM4    R1, 2
    LD0     R3
    RCALL   eth_mdio_rw             ; R1 = id1
    LD      R0, R1
    LOAD16  R2, _bep_pnx
    JMP.Z   R2, R0
    INC     R0
    JMP.Z   R2, R0
    GOTO    _bep_found
_bep_pnx:
    LOAD16  R0, bt_phy_addr
    LD      R3, (R0)
    INC     R3
    GOTO    _bep_pr
_bep_p0:
    LD0     R3
    LOAD16  R0, bt_phy_addr
    LD      (R0), R3
    IMM4    R1, 2
    RCALL   eth_mdio_rw
_bep_found:
    LOAD16  R0, bt_tmp0
    LD      (R0), R1
    LOAD16  R0, 0x001C
    SUB     R1, R0
    LOAD16  R0, _bep_rtl
    JMP.Z   R0, R1
    GOTO    _bep_gen

_bep_rtl:
    ; Table-driven RTL8211FD RGMII-ID delay + PHYSR select
    LOAD16  R3, tbl_rtl_seq
_bep_rt_lp:
    LD      R1, (R3++)
    LOAD16  R0, _bep_rt_dn
    JMP.Z   R0, R1
    LD      R2, (R3++)
    LOAD16  R0, bt_tmp1
    LD      (R0), R3
    LOAD16  R0, bt_eth_reg
    LD      (R0), R1
    LOAD16  R0, bt_eth_mval
    LD      (R0), R2
    LOAD16  R0, 0x8000
    AND     R1, R0
    LOAD16  R0, _bep_rt_wr
    JMP.Z   R0, R1
    LOAD16  R0, bt_eth_reg
    LD      R1, (R0)
    LOAD16  R0, 0x001F
    AND     R1, R0
    LD0     R3
    RCALL   eth_mdio_rw
    LOAD16  R0, bt_eth_mval
    LD      R2, (R0)
    OR      R2, R1
    LD      (R0), R2
_bep_rt_wr:
    LOAD16  R0, bt_eth_reg
    LD      R1, (R0)
    LOAD16  R0, 0x001F
    AND     R1, R0
    LOAD16  R0, bt_eth_mval
    LD      R2, (R0)
    LD0     R3
    INC     R3
    RCALL   eth_mdio_rw
    LOAD16  R0, bt_tmp1
    LD      R3, (R0)
    GOTO    _bep_rt_lp
_bep_gen:
    ; Generic or no-PHY fallback
    LOAD16  R0, bt_tmp0
    LD      R1, (R0)
    LD      R0, R1
    LOAD16  R2, _bep_nophy
    JMP.Z   R2, R0
    INC     R0
    JMP.Z   R2, R0
    LD0     R3
    LD0     R1
    INC     R1
    RCALL   eth_mdio_rw
    LD0     R3
    LD0     R1
    INC     R1
    RCALL   eth_mdio_rw
    LD      R0, 4
    AND     R1, R0
    LOAD16  R0, bt_eth_link
    LD      (R0), R1
    LD0     R3
    IMM4    R1, 10
    RCALL   eth_mdio_rw
    LOAD16  R0, 0x0C00
    AND     R1, R0
    LOAD16  R0, _bep_s100
    JMP.Z   R0, R1
    IMM4    R1, 3
    GOTO    _bep_mac
_bep_nophy:
    LD0     R1
    INC     R1
    LOAD16  R0, bt_eth_link
    LD      (R0), R1
    LOAD16  R0, ETH_CTRL_STAT
    LD      R1, (R0)
    LOAD16  R0, 0x8000
    AND     R1, R0
    LOAD16  R0, _bep_s100
    JMP.Z   R0, R1
    IMM4    R1, 3
    GOTO    _bep_mac
_bep_rt_dn:
    ; Read PHYSR (reg 26) then restore page 0 (reg 31 = 0)
    LOAD16  R1, 26
    LD0     R3
    RCALL   eth_mdio_rw
    LOAD16  R0, bt_tmp1
    LD      (R0), R1
    LOAD16  R1, 31
    LD0     R2
    LD0     R3
    INC     R3
    RCALL   eth_mdio_rw
    LOAD16  R0, bt_tmp1
    LD      R1, (R0)
    LD      R0, 4
    AND     R1, R0
    LOAD16  R0, bt_eth_link
    LD      (R0), R1
    LOAD16  R0, bt_tmp1
    LD      R1, (R0)
    LOAD16  R0, 0x0030
    AND     R1, R0
    LOAD16  R0, 0x0010
    SUB     R1, R0
    LOAD16  R0, _bep_s100
    JMP.Z   R0, R1
    IMM4    R1, 3
    GOTO    _bep_mac
_bep_s100:
    LD0     R1
    INC     R1
_bep_mac:
    LOAD16  R0, ETH_CTRL_STAT
    LOAD16  R2, 0x8000
    OR      R2, R1
    LD      (R0), R2
    LD      (R0), R1
    LOAD16  R0, bt_eth_link
    LD      R1, (R0)
    LOAD16  R0, _bep_nolink
    JMP.Z   R0, R1

    ; DHCP (2 attempts) + static fallback
    LD0     R1
    LOAD16  R0, bt_ip
    LD      (R0), R1
    INC     R0
    LD      (R0), R1
    LD      R0, 2
    LOAD16  R1, bt_eth_try
    LD      (R1), R0
_bep_dhlp:
    LOAD16  R0, bt_eth_try
    LD      R1, (R0)
    LOAD16  R0, _bep_stat
    JMP.Z   R0, R1
    DEC     R1
    LOAD16  R0, bt_eth_try
    LD      (R0), R1
    LD0     R1
    INC     R1
    RCALL   eth_send_dhcp
    LOAD16  R3, 8000
_bep_dho:
    LOAD16  R0, _bep_dhlp
    JMP.Z   R0, R3
    DEC     R3
    LOAD16  R0, bt_tmp1
    LD      (R0), R3
    RCALL   eth_poll_frame
    DEC     R1
    LOAD16  R0, _bep_dho1
    JMP.Z   R0, R1
_bep_dho_nx:
    LOAD16  R0, bt_tmp1
    LD      R3, (R0)
    GOTO    _bep_dho
_bep_dho1:
    RCALL   eth_parse_dhcp
    LD      R0, 2
    SUB     R1, R0
    LOAD16  R0, _bep_goff
    JMP.Z   R0, R1
    GOTO    _bep_dho_nx
_bep_goff:
    IMM4    R1, 3
    RCALL   eth_send_dhcp
    LOAD16  R3, 8000
_bep_dha:
    LOAD16  R0, _bep_dhlp
    JMP.Z   R0, R3
    DEC     R3
    LOAD16  R0, bt_tmp1
    LD      (R0), R3
    RCALL   eth_poll_frame
    DEC     R1
    LOAD16  R0, _bep_dha1
    JMP.Z   R0, R1
_bep_dha_nx:
    LOAD16  R0, bt_tmp1
    LD      R3, (R0)
    GOTO    _bep_dha
_bep_dha1:
    RCALL   eth_parse_dhcp
    LD      R0, 5
    SUB     R1, R0
    LOAD16  R0, _bep_gack
    JMP.Z   R0, R1
    GOTO    _bep_dha_nx
_bep_gack:
    LOAD16  R1, bt_off_ip
    LOAD16  R2, bt_ip
    IMM4    R3, 2
    RCALL   bt_memcpy
    GOTO    _bep_disc

_bep_stat:
    LOAD16  R0, bt_ip
    LOAD16  R1, 0xA8C0
    LD      (R0), R1
    INC     R0
    LOAD16  R1, 0x3201
    LD      (R0), R1

_bep_disc:
    LD      R0, 2
    LOAD16  R1, bt_eth_try
    LD      (R1), R0
_bep_dlp:
    LOAD16  R0, bt_eth_try
    LD      R1, (R0)
    LOAD16  R0, _bep_nosrv
    JMP.Z   R0, R1
    DEC     R1
    LOAD16  R0, bt_eth_try
    LD      (R0), R1
    LOAD16  R1, bt_tx_buf
    IMM4    R2, 6
    RCALL   bt_memzero
    RCALL   bt_next_seq
    LOAD16  R0, bt_tx_buf
    LOAD16  R2, 0x0101
    LD      (R0), R2
    LOAD16  R0, bt_tx_buf + 3
    LD      (R0), R1
    LOAD16  R1, tbl_bcast
    LOAD16  R2, bt_srv_mac
    IMM4    R3, 3
    RCALL   bt_memcpy
    LOAD16  R1, tbl_bcast
    LOAD16  R2, bt_srv_ip
    IMM4    R3, 2
    RCALL   bt_memcpy
    LOAD16  R1, 9000
    LOAD16  R0, bt_srv_port
    LD      (R0), R1
    LOAD16  R1, bt_tx_buf
    IMM4    R2, 6
    RCALL   eth_send_thins_udp

    LOAD16  R3, 8000
_bep_dw:
    LOAD16  R0, _bep_dlp
    JMP.Z   R0, R3
    DEC     R3
    LOAD16  R0, bt_tmp1
    LD      (R0), R3
    RCALL   eth_poll_frame
    LD      R0, 2
    SUB     R1, R0
    LOAD16  R0, _bep_dhit
    JMP.Z   R0, R1
_bep_dnx:
    LOAD16  R0, bt_tmp1
    LD      R3, (R0)
    GOTO    _bep_dw
_bep_dhit:
    LOAD16  R0, bt_eth_rx + 21
    LD      R1, (R0)
    RCALL   bt_shr8
    LD      R0, 2
    SUB     R1, R0
    LOAD16  R0, _bep_dsq
    JMP.Z   R0, R1
    GOTO    _bep_dnx
_bep_dsq:
    LOAD16  R0, bt_eth_rx + 24
    LD      R1, (R0)
    LOAD16  R0, bt_exp_seq
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _bep_dst
    JMP.Z   R0, R1
    GOTO    _bep_dnx
_bep_dst:
    LOAD16  R0, bt_eth_rx + 26
    LD      R1, (R0)
    LOAD16  R0, _bep_dok
    JMP.Z   R0, R1
    GOTO    _bep_dnx
_bep_dok:
    LOAD16  R1, bt_eth_rx + 3
    LOAD16  R2, bt_srv_mac
    IMM4    R3, 3
    RCALL   bt_memcpy
    LOAD16  R1, bt_eth_rx + 13
    LOAD16  R2, bt_srv_ip
    IMM4    R3, 2
    RCALL   bt_memcpy
    LOAD16  R0, bt_eth_rx + 29
    LD      R1, (R0)
    LD      R0, R1
    LOAD16  R2, _bep_pdef
    JMP.Z   R2, R0
    GOTO    _bep_pset
_bep_pdef:
    LOAD16  R1, 9000
_bep_pset:
    LOAD16  R0, bt_srv_port
    LD      (R0), R1
    LD      R0, 1
    LOAD16  R1, bt_use_eth
    LD      (R1), R0
    LOAD16  R1, msg_eth_ok
    RCALL   bt_puts
    FRET

_bep_nolink:
    LOAD16  R1, msg_eth_nolink
    GOTO    _bep_failmsg
_bep_nosrv:
    LOAD16  R1, msg_eth_nosrv
_bep_failmsg:
    RCALL   bt_puts
    GOTO    _bep_0

; ==============================================================================
; Leaf & Small Shared Utilities
; ==============================================================================

bt_set_mros:
    BENTRY
    LOAD16  R1, str_mros
    LOAD16  R2, bt_path
    IMM4    R3, 3
    RCALL   bt_memcpy
    FRET

bt_memcpy:
    XCHG    R0
_bmc_lp:
    LOAD16  R0, _bmc_dn
    JMP.Z   R0, R3
    LD      R0, (R1++)
    LD      (R2), R0
    INC     R2
    DEC     R3
    GOTO    _bmc_lp
_bmc_dn:
    XCHG    R0
    JMP     R0

bt_memzero:
    XCHG    R0
    LD0     R3
_bmz_lp:
    LOAD16  R0, _bmz_dn
    JMP.Z   R0, R2
    LD      (R1), R3
    INC     R1
    DEC     R2
    GOTO    _bmz_lp
_bmz_dn:
    XCHG    R0
    JMP     R0

bt_bswap:
    XCHG    R0
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    XCHG    R0
    JMP     R0

bt_shl8:
    XCHG    R0
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    LOAD16  R0, 0xFF00
    AND     R1, R0
    XCHG    R0
    JMP     R0

bt_shr8:
    XCHG    R0
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    LOAD16  R0, 0x00FF
    AND     R1, R0
    XCHG    R0
    JMP     R0

bt_ule:
    XCHG    R0
    LD      R0, R1
    XOR     R0, R2
    LOAD16  R3, _bule_diff
    JMP.M   R3, R0
    SUB     R2, R1
    LOAD16  R3, _bule_no
    JMP.M   R3, R2
_bule_yes:
    LD0     R1
    INC     R1
    XCHG    R0
    JMP     R0
_bule_diff:
    LOAD16  R3, _bule_no
    JMP.M   R3, R1
    GOTO    _bule_yes
_bule_no:
    LD0     R1
    XCHG    R0
    JMP     R0

bt_getb:
    XCHG    R0
    XCHG    R3
    LD      R3, R2
    SHIFT.R R3
    ADD     R1, R3
    LD      R1, (R1)
    LD      R3, R2
    LD      R0, 1
    AND     R3, R0
    LOAD16  R0, _bgb_lo
    JMP.Z   R0, R3
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
_bgb_lo:
    LOAD16  R0, 0x00FF
    AND     R1, R0
    XCHG    R3
    XCHG    R0
    JMP     R0

bt_setb:
    XCHG    R0
    LD      R0, R2
    XCHG    R2
    LD      R2, R3
    XCHG    R3
    LD      R3, R2
    SHIFT.R R2
    ADD     R2, R0
    LD      R0, 1
    AND     R3, R0
    LOAD16  R0, _bsb_lo
    JMP.Z   R0, R3
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    ROT.L   R1
    LOAD16  R0, 0xFF00
    AND     R1, R0
    LD      R3, (R2)
    LOAD16  R0, 0x00FF
    AND     R3, R0
    OR      R3, R1
    LD      (R2), R3
    GOTO    _bsb_ret
_bsb_lo:
    LOAD16  R0, 0x00FF
    AND     R1, R0
    LD      R3, (R2)
    LOAD16  R0, 0xFF00
    AND     R3, R0
    OR      R3, R1
    LD      (R2), R3
_bsb_ret:
    XCHG    R3
    XCHG    R2
    XCHG    R0
    JMP     R0

bt_putc:
    XCHG    R0
    XCHG    R2
    XCHG    R3
    LD      R0, 15
_bpc_wait:
    LD      R2, (R0)
    LOAD16  R3, _bpc_go
    JMP.Z   R3, R2
    GOTO    _bpc_wait
_bpc_go:
    LD      (R0), R1
    XCHG    R3
    XCHG    R2
    XCHG    R0
    JMP     R0

bt_putw:
    BENTRY
    LOAD16  R0, bt_pw_tmp
    LD      (R0), R1
    LOAD16  R0, 0x00FF
    AND     R1, R0
    RCALL   bt_putc
    LOAD16  R0, bt_pw_tmp
    LD      R1, (R0)
    RCALL   bt_shr8
    RCALL   bt_putc
    FRET

bt_nl:
    BENTRY
    IMM4    R1, 13
    RCALL   bt_putc
    IMM4    R1, 10
    RCALL   bt_putc
    FRET

bt_puts:
    BENTRY
    LD      R3, R1
_bps_lp:
    LD      R2, (R3++)
    LD      R1, R2
    LOAD16  R0, 0x00FF
    AND     R1, R0
    LOAD16  R0, _bps_dn
    JMP.Z   R0, R1
    RCALL   bt_putc
    LD      R1, R2
    RCALL   bt_shr8
    LOAD16  R0, _bps_dn
    JMP.Z   R0, R1
    RCALL   bt_putc
    GOTO    _bps_lp
_bps_dn:
    FRET

bt_poll_getc:
    XCHG    R0
    LD      R0, 14
    LD      R1, (R0)
    LOAD16  R0, _bpg_hit
    JMP.M   R0, R1
    LOAD16  R1, 0xFFFF
    XCHG    R0
    JMP     R0
_bpg_hit:
    LOAD16  R0, 0x00FF
    AND     R1, R0
    XCHG    R0
    JMP     R0

bt_getc:
    BENTRY
_bgc_lp:
    RCALL   bt_poll_getc
    LD      R2, R1
    INC     R2
    LOAD16  R0, _bgc_lp
    JMP.Z   R0, R2
    FRET

bt_upper:
    XCHG    R0
    XCHG    R2
    XCHG    R3
    LD      R2, R1
    LOAD16  R0, 97
    SUB     R2, R0
    LOAD16  R3, _bup_ret
    JMP.M   R3, R2
    LOAD16  R0, 26
    SUB     R2, R0
    LOAD16  R3, _bup_sub
    JMP.M   R3, R2
    GOTO    _bup_ret
_bup_sub:
    LOAD16  R0, 32
    SUB     R1, R0
_bup_ret:
    XCHG    R3
    XCHG    R2
    XCHG    R0
    JMP     R0

bt_put_hex16:
    BENTRY
    LD      R3, R1
    IMM4    R2, 4
_bph_lp:
    LOAD16  R0, _bph_dn
    JMP.Z   R0, R2
    DEC     R2
    ROT.L   R3
    ROT.L   R3
    ROT.L   R3
    ROT.L   R3
    LD      R1, R3
    LD      R0, 15
    AND     R1, R0
    LD      R0, R1
    XCHG    R1
    LD      R1, R0
    LD      R0, 10
    SUB     R1, R0
    LOAD16  R0, _bph_dig
    JMP.M   R0, R1
    XCHG    R1
    LOAD16  R0, 55
    ADD     R1, R0
    GOTO    _bph_out
_bph_dig:
    XCHG    R1
    LOAD16  R0, 48
    ADD     R1, R0
_bph_out:
    RCALL   bt_putc
    GOTO    _bph_lp
_bph_dn:
    FRET

bt_pack_open_path:
    BENTRY
    LD0     R2
_bpo_skip:
    LOAD16  R1, bt_path
    RCALL   bt_getb
    LOAD16  R0, 47
    SUB     R1, R0
    LOAD16  R0, _bpo_skip_inc
    JMP.Z   R0, R1
    GOTO    _bpo_cp_init
_bpo_skip_inc:
    INC     R2
    GOTO    _bpo_skip
_bpo_cp_init:
    LD0     R3
_bpo_cp_lp:
    LOAD16  R1, bt_path
    RCALL   bt_getb
    LOAD16  R0, _bpo_cp_dn
    JMP.Z   R0, R1
    LOAD16  R0, bt_tmp0
    LD      (R0), R2
    LOAD16  R2, bt_tx_buf + 8
    RCALL   bt_setb
    LOAD16  R0, bt_tmp0
    LD      R2, (R0)
    INC     R2
    INC     R3
    LD      R1, R3
    LOAD16  R0, 31
    SUB     R1, R0
    LOAD16  R0, _bpo_cp_dn
    JMP.Z   R0, R1
    GOTO    _bpo_cp_lp
_bpo_cp_dn:
    LD      R1, R3
    LD      R0, 1
    AND     R1, R0
    LOAD16  R0, _bpo_even
    JMP.Z   R0, R1
    LD0     R1
    LOAD16  R2, bt_tx_buf + 8
    RCALL   bt_setb
_bpo_even:
    LOAD16  R0, bt_tx_buf + 6
    LD0     R1
    INC     R1
    LD      (R0), R1
    INC     R0
    LD      (R0), R3
    LD      R1, R3
    FRET

bt_readline:
    BENTRY
    LD0     R3
_brl_lp:
    LOAD16  R0, bt_tmp0
    LD      (R0), R3
    RCALL   bt_getc
    LOAD16  R0, bt_tmp0
    LD      R3, (R0)
    LD      R2, R1
    LOAD16  R0, 13
    SUB     R2, R0
    LOAD16  R0, _brl_end
    JMP.Z   R0, R2
    LD      R2, R1
    LOAD16  R0, 10
    SUB     R2, R0
    LOAD16  R0, _brl_end
    JMP.Z   R0, R2
    LD      R2, R1
    LOAD16  R0, 8
    SUB     R2, R0
    LOAD16  R0, _brl_bs
    JMP.Z   R0, R2
    LD      R2, R1
    LOAD16  R0, 127
    SUB     R2, R0
    LOAD16  R0, _brl_bs
    JMP.Z   R0, R2
    LD      R2, R1
    LOAD16  R0, 32
    SUB     R2, R0
    LOAD16  R0, _brl_lp
    JMP.M   R0, R2
    LD      R2, R3
    LOAD16  R0, 31
    SUB     R2, R0
    LOAD16  R0, _brl_lp
    JMP.Z   R0, R2
    RCALL   bt_putc
    LOAD16  R2, bt_path
    RCALL   bt_setb
    INC     R3
    GOTO    _brl_lp
_brl_bs:
    LOAD16  R0, _brl_lp
    JMP.Z   R0, R3
    DEC     R3
    LOAD16  R1, msg_bs
    RCALL   bt_puts
    GOTO    _brl_lp
_brl_end:
    LD0     R1
    LOAD16  R2, bt_path
    RCALL   bt_setb
    LOAD16  R0, bt_tmp0
    LD      (R0), R3
    RCALL   bt_nl
    LOAD16  R0, bt_tmp0
    LD      R1, (R0)
    FRET

; ==============================================================================
; Read-Only Tables & Strings
; ==============================================================================
.align
tbl_reboot_hdr:
    GOTO    _bt_cold
.align
    .word   0x424F
    .word   0x4F54
.align
tbl_sess_open:
    .word   0, 800, 600, 12
str_title:
    .asciz  "Mr OS BootOS"
.align
tbl_arp_hdr:
    .word   0x0608, 0x0100, 0x0008, 0x0406, 0x0200
tbl_ip_udp:
    .word   0x0008, 0x0045, 0, 0, 0x0040, 0x1140, 0
tbl_rtl_seq:
    .word   31, 0x0D08, 0x8011, 0x0100, 0x8015, 0x0008, 31, 0x0A43, 0
tbl_bcast:
    .word   0xFFFF, 0xFFFF, 0xFFFF
.align
msg_banner:      .asciz "\r\nMr OS BootOS v0.2 (ThinServer)\r\n"
msg_wait:        .asciz "Key for menu...\r\n"
msg_menu:        .asciz "\r\n[1] ThinServer MR.OS  [2] Custom  [R] Retry\r\nboot> "
msg_bad_opt:     .asciz "?\r\n"
msg_path_prompt: .asciz "Path: "
msg_loading:     .asciz "ThinServer "
msg_err_srv:     .asciz "ERR: ThinServer\r\n"
msg_err_open:    .asciz "ERR: open\r\n"
msg_err_size:    .asciz "ERR: size\r\n"
msg_err_read:    .asciz "\r\nERR: read\r\n"
msg_booting:     .asciz "Loaded 0x"
msg_booting2:    .asciz " words -> 0x0100\r\n"
msg_eth_ok:      .asciz "ETH: OK\r\n"
msg_eth_nolink:  .asciz "ETH: no link -> UART\r\n"
msg_eth_nosrv:   .asciz "ETH: no srv -> UART\r\n"
msg_bs:          .byte  8, 32, 8, 0
.align
str_mros:        .asciz "MR.OS"

; ==============================================================================
; Uninitialized BSS (High SDRAM only — 0 words in BRAM!)
; ==============================================================================
.align
_bt_reloc_end:
bt_pad_to_ee08:  .resw (0xEE08 - _bt_reloc_end)
_bt_bss_start:
bt_rx_buf:       .resw 160          ; 320B ThinServer RX packet buffer
bt_tx_buf:       .resw 32           ; 64B ThinServer TX packet buffer
bt_eth_rx:       .resw 200          ; 400B Ethernet RX frame buffer
bt_eth_tx:       .resw 156          ; 312B Ethernet TX frame buffer
bt_path:         .resw 20
bt_mac:          .resw 3
bt_ip:           .resw 2
bt_srv_mac:      .resw 3
bt_srv_ip:       .resw 2
bt_srv_port:     .resw 1
bt_off_ip:       .resw 2
bt_off_srv:      .resw 2
bt_use_eth:      .resw 1
bt_eth_link:     .resw 1
bt_eth_try:      .resw 1
bt_eth_txlen:    .resw 1
bt_eth_rxlen:    .resw 1
bt_eth_fnw:      .resw 1
bt_eth_cpy:      .resw 1
bt_eth_udp_len:  .resw 1
bt_eth_op:       .resw 1
bt_eth_reg:      .resw 1
bt_eth_mval:     .resw 1
bt_phy_addr:     .resw 1
bt_udp_sp:       .resw 1
bt_udp_dp:       .resw 1
bt_dhcp_mtype:   .resw 1
bt_dhcp_op:      .resw 1
bt_ip_id:        .resw 1
bt_seq:          .resw 1
bt_conn:         .resw 1
bt_handle:       .resw 1
bt_sz_lo:        .resw 1
bt_sz_hi:        .resw 1
bt_pos_lo:       .resw 1
bt_pos_hi:       .resw 1
bt_dst:          .resw 1
bt_dots:         .resw 1
bt_exp_seq:      .resw 1
bt_rpc_to:       .resw 1
bt_sf_ptr:       .resw 1
bt_sf_nw:        .resw 1
bt_sf_chk:       .resw 1
bt_pw_tmp:       .resw 1
bt_rx_exp:       .resw 1
bt_tmp0:         .resw 1
bt_tmp1:         .resw 1
_bt_bss_end:
.dephase
