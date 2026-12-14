; ==============================================================================
; FILE: mr4src/asm/bootos_thin.asm
; Mr OS Stage-1 Bootloader ("BootOS-Thin") for Colorlight 5A-75B 2K Local BRAM
; (Track S.5 + Track W.1)
;
; Fits strictly inside Core 0's 2,048-word local BRAM (0x0100..0x07FF) on
; `cl5-sdram-8core` (8 full 64K-word SDRAM cores on LFE5U-25F).
;
; Self-relocates at reset from 0x0122+ -> 0xEE00 (in Core 0's SDRAM slice),
; keeping a resident "BOOT" magic header at 0xEE03..0xEE04 so `SYS_REBOOT`
; can perform a true cold reload of an updated `/MR.OS` from ThinServer!
;
; Memory Map:
;   0x0100..0x07FF : Initial BRAM load image (strictly < 2,048 words)
;   0x0100..0xEDFF : Target RAM/SDRAM window for loaded `/MR.OS` (up to 121 KB)
;   0xEE00..0xF6FF : Resident relocated BootOS-Thin code + 320B packet buffers
;   0xFAFF / 0xFEFF: Argument / Return stacks during BootOS
;
; Optional assembler `-D BOOT_DELAY=N` controls menu countdown ticks (default 2).
; ==============================================================================

.include "common.inc"

.ifndef BOOT_DELAY
    .define BOOT_DELAY 2
.endif

.define BT_RELOC_BASE    0xEE00
.define BT_MAX_HI        0x0001     ; Max file size = 0x0001DC00 bytes = 0xEE00 words
.define BT_MAX_LO        0xDC00

; ThinServer v1 opcodes
.define TS_SESS_OPEN     0x10
.define TS_SESS_RESP     0x11
.define TS_SESS_CLOSE    0x12
.define TS_FILE_OPEN     0x40
.define TS_FILE_OPEN_R   0x41
.define TS_FILE_CLOSE    0x42
.define TS_FILE_READ     0x45
.define TS_FILE_READ_R   0x46

; Compact return macro (3 words vs 9 words for inline RRET)
.macro FRET
    LOAD16  R0, _bt_rret
    JMP     R0
.endmacro

; Compact jump macro
.macro GOTO label
    LOAD16  R0, %label
    JMP     R0
.endmacro

; ==============================================================================
; STAGE 0: Reset Vector & Self-Relocating Copy Stub (Physical BRAM 0x0100..0x0124)
; ==============================================================================
.org 0x0100
_bt_reset:
    GOTO    _bt_reloc

.org 0x0110
_bt_reloc:
    LOAD16  R1, _bt_reloc_src       ; R1 = physical source address in BRAM
    LOAD16  R2, BT_RELOC_BASE       ; R2 = runtime destination in high SDRAM
    LOAD16  R3, _bt_bss_start       ; R3 = runtime end of code+rodata
    SUB     R3, R2                  ; R3 = word count to copy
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
; STAGE 1: Relocated BootOS-Thin (Runtime 0xEE00+)
; ==============================================================================
.phase BT_RELOC_BASE

; --- Cold Entry & Resident Magic Header (0xEE00..0xEE04) ---
_bt_entry:                          ; 0xEE00: Cold boot / SYS_REBOOT entry
    GOTO    _bt_cold
.align
_bt_magic:                          ; 0xEE03..0xEE04: "BOOT" signature
    .word   0x424F                  ; 'B','O'
    .word   0x4F54                  ; 'O','T'

; Shared R-stack return trampoline (called via FRET)
_bt_rret:
    RRET

_bt_cold:
    ; Initialize Return Stack (0xFEFF) and Argument Stack (0xFAFF)
    LD      R0, 4
    LOAD16  R1, 0xFEFF
    LD      (R0), R1
    INC     R0
    LOAD16  R1, 0xFAFF
    LD      (R0), R1

    ; Reset ThinServer state
    LD0     R1
    LOAD16  R0, bt_conn
    LD      (R0), R1
    INC     R1                      ; R1 = 1
    LOAD16  R0, bt_seq
    LD      (R0), R1

    LOAD16  R1, msg_banner
    RCALL   bt_puts

_bt_auto_loop:
    RCALL   bt_set_default_path

    ; Brief interactive boot-config countdown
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
    RCALL   bt_poll_getc            ; Leaf: preserves R2, R3!
    INC     R1                      ; 0xFFFF -> 0x0000
    LOAD16  R0, _bt_wait_no_key
    JMP.Z   R0, R1
    DEC     R1                      ; Restore key byte
    ; CR (13) or LF (10) -> auto-boot immediately
    LD      R0, R1
    PUSH8   R2, 0
    PUSH8   R2, 13
    SUB     R0, R2
    LOAD16  R2, _bt_do_autoboot
    JMP.Z   R2, R0
    LD      R0, R1
    PUSH8   R2, 0
    PUSH8   R2, 10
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
    ; Boot failed -> fall through into interactive menu

; --- Interactive Boot Menu ---
_bt_menu:
    LOAD16  R1, msg_menu
    RCALL   bt_puts
    RCALL   bt_getc                 ; R1 = char
    RCALL   bt_upper                ; R1 = uppercase (leaf, preserves R2,R3)
    LOAD16  R0, bt_menu_ch
    LD      (R0), R1
    RCALL   bt_putc                 ; Echo (leaf, preserves R1)
    RCALL   bt_nl
    LOAD16  R0, bt_menu_ch
    LD      R1, (R0)

    ; '1' (49): Boot MR.OS
    LD      R2, R1
    LOAD16  R0, 49
    SUB     R2, R0
    LOAD16  R0, _bt_opt_1
    JMP.Z   R0, R2

    ; '2' (50): Custom filename
    LD      R2, R1
    LOAD16  R0, 50
    SUB     R2, R0
    LOAD16  R0, _bt_opt_2
    JMP.Z   R0, R2

    ; 'R' (82): Retry auto-boot
    LD      R2, R1
    LOAD16  R0, 82
    SUB     R2, R0
    LOAD16  R0, _bt_auto_loop
    JMP.Z   R0, R2

    LOAD16  R1, msg_bad_opt
    RCALL   bt_puts
    GOTO    _bt_menu

_bt_opt_1:
    RCALL   bt_set_default_path
    RCALL   bt_try_load
    GOTO    _bt_menu

_bt_opt_2:
    LOAD16  R1, msg_path_prompt
    RCALL   bt_puts
    RCALL   bt_readline             ; Reads into bt_path -> R1 = length
    LOAD16  R0, _bt_menu
    JMP.Z   R0, R1
    RCALL   bt_try_load
    GOTO    _bt_menu

; ==============================================================================
; ThinServer Image Loader: Load `bt_path` into 0x0100.. & Jump on Success
; ==============================================================================
bt_try_load:
    RPUSH   R0
    LOAD16  R1, msg_loading
    RCALL   bt_puts
    LOAD16  R1, bt_path
    RCALL   bt_puts
    LOAD16  R1, 32
    RCALL   bt_putc

    ; 1. SESSION_OPEN (0x10): [0, 800, 600, 12, "Mr OS BootOS"]
    LOAD16  R2, bt_tx_buf
    LOAD16  R0, 6
    ADD     R2, R0
    LD0     R1
    LD      (R2), R1                ; [6] flags = 0
    INC     R2
    LOAD16  R1, 800
    LD      (R2), R1                ; [7] win_w = 800
    INC     R2
    LOAD16  R1, 600
    LD      (R2), R1                ; [8] win_h = 600
    INC     R2
    LOAD16  R1, 12
    LD      (R2), R1                ; [9] title_len = 12
    INC     R2
    LOAD16  R1, str_title
    LD      R0, 6
    LD      R3, R0
_bt_cp_title:
    LOAD16  R0, _bt_cp_title_dn
    JMP.Z   R0, R3
    LD      R0, (R1++)
    LD      (R2), R0
    INC     R2
    DEC     R3
    GOTO    _bt_cp_title
_bt_cp_title_dn:
    LOAD16  R1, TS_SESS_OPEN
    LOAD16  R2, 20
    LOAD16  R3, 12
    RCALL   ts_rpc
    LOAD16  R0, _bt_sess_ok
    JMP.Z   R0, R1
_bt_err_srv:
    LOAD16  R1, msg_err_srv
    RCALL   bt_puts
    FRET
_bt_sess_ok:
    LOAD16  R0, bt_rx_buf
    LD      R1, (R0)
    RCALL   bt_shr8
    LOAD16  R0, TS_SESS_RESP
    SUB     R1, R0
    LOAD16  R0, _bt_sess_conn
    JMP.Z   R0, R1
    GOTO    _bt_err_srv
_bt_sess_conn:
    LD      R0, 1
    LOAD16  R1, bt_conn
    LD      (R1), R0

    ; 2. FILE_OPEN (0x40): [1, plen, rel_path]
    RCALL   bt_pack_open_path       ; Returns R1 = plen
    LOAD16  R0, _bt_err_open
    JMP.Z   R0, R1
    INC     R1
    LOAD16  R0, 0xFFFE
    AND     R1, R0
    LOAD16  R0, 4
    ADD     R1, R0
    LD      R2, R1
    LOAD16  R1, TS_FILE_OPEN
    LOAD16  R3, 20
    RCALL   ts_rpc
    LOAD16  R0, _bt_open_chk
    JMP.Z   R0, R1
_bt_err_open:
    LOAD16  R1, msg_err_open
    RCALL   bt_puts
    RCALL   ts_close_sess
    FRET
_bt_open_chk:
    LOAD16  R0, bt_rx_buf
    LD      R1, (R0)
    RCALL   bt_shr8
    LOAD16  R0, TS_FILE_OPEN_R
    SUB     R1, R0
    LOAD16  R0, _bt_open_ok
    JMP.Z   R0, R1
    GOTO    _bt_err_open

_bt_open_ok:
    LOAD16  R2, bt_rx_buf
    LOAD16  R0, 6
    ADD     R2, R0
    LD      R1, (R2)
    LOAD16  R0, bt_handle
    LD      (R0), R1
    INC     R2
    INC     R2
    LD      R1, (R2)                ; size_lo
    LOAD16  R0, bt_sz_lo
    LD      (R0), R1
    INC     R2
    LD      R3, (R2)                ; size_hi
    LOAD16  R0, bt_sz_hi
    LD      (R0), R3

    ; Validate size: > 512 and <= 0x0001DC00 (0xEE00 words)
    LD      R2, R3
    LOAD16  R0, _bt_sz_hi0
    JMP.Z   R0, R2
    DEC     R2
    LOAD16  R0, _bt_sz_hi1
    JMP.Z   R0, R2
    GOTO    _bt_err_size
_bt_sz_hi1:
    LOAD16  R2, BT_MAX_LO
    RCALL   bt_ule                  ; R1 <= 0xDC00 ?
    LOAD16  R0, _bt_err_size
    JMP.Z   R0, R1
    GOTO    _bt_sz_ok
_bt_sz_hi0:
    LOAD16  R2, 512
    RCALL   bt_ule                  ; R1 <= 512 ?
    LOAD16  R0, _bt_sz_ok
    JMP.Z   R0, R1
_bt_err_size:
    LOAD16  R1, msg_err_size
    RCALL   bt_puts
    RCALL   ts_close_file_and_sess
    FRET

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

    ; 3. Stream FILE_READ (0x45) chunks (256B = 128w each)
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
    LOAD16  R2, bt_tx_buf
    LOAD16  R0, 6
    ADD     R2, R0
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
    LOAD16  R2, 8
    LOAD16  R3, 25
    RCALL   ts_rpc
    LOAD16  R0, _bt_read_ok
    JMP.Z   R0, R1
_bt_err_read:
    LOAD16  R1, msg_err_read
    RCALL   bt_puts
    RCALL   ts_close_file_and_sess
    FRET
_bt_read_ok:
    LOAD16  R0, bt_rx_buf
    LD      R1, (R0)
    RCALL   bt_shr8
    LOAD16  R0, TS_FILE_READ_R
    SUB     R1, R0
    LOAD16  R0, _bt_read_copy
    JMP.Z   R0, R1
    GOTO    _bt_err_read

_bt_read_copy:
    LOAD16  R0, bt_rx_buf
    LOAD16  R2, 7
    ADD     R0, R2
    LD      R3, (R0)                ; R3 = dlen
    LOAD16  R0, _bt_read_done
    JMP.Z   R0, R3
    LOAD16  R0, bt_tmp1
    LD      (R0), R3                ; Save dlen

    ; Advance 32-bit bt_pos += dlen
    LOAD16  R0, bt_pos_lo
    LD      R1, (R0)                ; R1 = old_lo
    LD      R2, R1
    ADD     R2, R3                  ; R2 = new_lo
    LD      (R0), R2
    RCALL   bt_ule                  ; R1 = (old_lo <= new_lo) ? 1 : 0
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
    SHIFT.R R3                      ; R3 = nw = dlen >> 1

    ; Copy nw words from &bt_rx_buf[10] -> bt_dst
    LOAD16  R1, bt_rx_buf
    LOAD16  R0, 10
    ADD     R1, R0
    LOAD16  R0, bt_dst
    LD      R2, (R0)
_bt_cp_chunk:
    LOAD16  R0, _bt_cp_chunk_dn
    JMP.Z   R0, R3
    LD      R0, (R1++)
    LD      (R2), R0
    INC     R2
    DEC     R3
    GOTO    _bt_cp_chunk
_bt_cp_chunk_dn:
    LOAD16  R0, bt_dst
    LD      (R0), R2

    ; Print '.' every 64 chunks (16 KB)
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
    LOAD16  R0, _bt_err_badimg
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

    ; Transfer control cleanly into loaded /MR.OS at 0x0100!
    LOAD16  R0, 0x0100
    JMP     R0

_bt_err_badimg:
    LOAD16  R1, msg_err_size
    RCALL   bt_puts
    FRET

; ==============================================================================
; ThinServer Close & RPC Helpers
; ==============================================================================
ts_close_file_and_sess:
    RPUSH   R0
    LOAD16  R2, bt_tx_buf
    LOAD16  R0, 6
    ADD     R2, R0
    LOAD16  R0, bt_handle
    LD      R1, (R0)
    LD      (R2), R1
    LOAD16  R1, TS_FILE_CLOSE
    LOAD16  R2, 2
    LOAD16  R3, 10
    RCALL   ts_rpc
    RCALL   ts_close_sess
    FRET

ts_close_sess:
    RPUSH   R0
    LOAD16  R0, bt_conn
    LD      R1, (R0)
    LOAD16  R0, _ts_cs_ret
    JMP.Z   R0, R1
    LD0     R1
    LOAD16  R0, bt_conn
    LD      (R0), R1
    LOAD16  R1, TS_SESS_CLOSE
    LD0     R2
    LOAD16  R3, 10
    RCALL   ts_rpc
_ts_cs_ret:
    FRET

; ts_rpc(R1=mtype, R2=plen_bytes, R3=timeout_outer) -> R1=0 if reply & status==0
ts_rpc:
    RPUSH   R0
    LOAD16  R0, bt_rpc_to
    LD      (R0), R3                ; Save timeout_outer
    ; Populate 6-word header in bt_tx_buf
    RCALL   bt_shl8                 ; R1 = mtype << 8 (leaf, preserves R2, R3)
    INC     R1                      ; | THINS_VER (1)
    LOAD16  R3, bt_tx_buf
    LD      (R3), R1                ; [0]
    INC     R3
    LD0     R0
    LD      (R3), R0                ; [1] flags = 0
    INC     R3
    INC     R0
    LD      (R3), R0                ; [2] session_id = 1
    INC     R3
    ; [3] seq = bt_seq++ (skip 0)
    LOAD16  R0, bt_seq
    LD      R1, (R0)
    LD      (R3), R1                ; [3] seq
    LOAD16  R0, bt_exp_seq
    LD      (R0), R1
    INC     R1
    LOAD16  R0, _ts_seq_wrap
    JMP.Z   R0, R1
    GOTO    _ts_seq_st
_ts_seq_wrap:
    INC     R1
_ts_seq_st:
    LOAD16  R0, bt_seq
    LD      (R0), R1
    INC     R3
    LD      (R3), R2                ; [4] payload_len
    INC     R3
    LD0     R0
    LD      (R3), R0                ; [5] status = 0

    ; Send frame: nwords = 6 + ((plen + 1) >> 1)
    INC     R2
    SHIFT.R R2
    LOAD16  R0, 6
    ADD     R2, R0
    LOAD16  R1, bt_tx_buf
    RCALL   ts_send_frame

    ; Reset RX state machine
    LD0     R0
    LOAD16  R1, bt_rx_state
    LD      (R1), R0
    LOAD16  R1, bt_rx_ready
    LD      (R1), R0

    ; Wait loop
_ts_wait_outer:
    LOAD16  R0, bt_rpc_to
    LD      R2, (R0)
    LOAD16  R0, _ts_rpc_timeout
    JMP.Z   R0, R2
    DEC     R2
    LOAD16  R0, bt_rpc_to
    LD      (R0), R2
    LOAD16  R3, 8000
_ts_wait_inner:
    LOAD16  R0, _ts_wait_outer
    JMP.Z   R0, R3
    DEC     R3
    RCALL   bt_poll_getc            ; Leaf: preserves R3!
    INC     R1
    LOAD16  R0, _ts_wait_inner
    JMP.Z   R0, R1
    DEC     R1
    LOAD16  R0, bt_tmp0
    LD      (R0), R3                ; Save inner counter across ts_feed_byte
    RCALL   ts_feed_byte
    LOAD16  R0, bt_tmp0
    LD      R3, (R0)
    LOAD16  R0, bt_rx_ready
    LD      R1, (R0)
    LOAD16  R0, _ts_wait_inner
    JMP.Z   R0, R1
    ; Frame ready!
    LD0     R1
    LOAD16  R0, bt_rx_ready
    LD      (R0), R1
    LOAD16  R0, bt_rx_buf
    LOAD16  R1, 3
    ADD     R0, R1
    LD      R1, (R0)                ; rx[3] = seq
    LOAD16  R0, bt_exp_seq
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _ts_rpc_got_reply
    JMP.Z   R0, R1
    GOTO    _ts_wait_inner

_ts_rpc_got_reply:
    LOAD16  R0, bt_rx_buf
    LOAD16  R1, 5
    ADD     R0, R1
    LD      R1, (R0)                ; Return status (0 = OK)
    FRET

_ts_rpc_timeout:
    LD0     R1
    INC     R1
    FRET

; ULTRA-CLEAN leaf ts_checksum_words(R1=ptr, R2=nwords) -> R1 = s1 ^ s2
; Shadow regs: R0'=ret, R2'=s1. Active: R1=ptr, R2=count, R3=s2, R0=scratch!
ts_checksum_words:
    XCHG    R0                      ; R0' = return addr
    LD      R0, R2
    SHIFT.L R0                      ; s1 = nwords << 1
    XCHG    R2                      ; R2' = count (temp)
    LD      R2, R0                  ; R2 = s1
    XCHG    R2                      ; R2' = s1, R2 = count
    LOAD16  R3, 0x5A3C              ; R3 = s2
_tcw_lp:
    LOAD16  R0, _tcw_dn
    JMP.Z   R0, R2
    LD      R0, (R1++)              ; R0 = pkt[i]
    DEC     R2
    XCHG    R2                      ; R2 = s1, R2' = count
    ADD     R2, R0                  ; s1 += pkt[i]
    ADD     R3, R2                  ; s2 += s1
    XCHG    R2                      ; R2 = count, R2' = s1
    GOTO    _tcw_lp
_tcw_dn:
    XCHG    R2                      ; R2 = s1
    LD      R1, R2
    XOR     R1, R3                  ; R1 = s1 ^ s2
    XCHG    R0                      ; R0 = return addr
    JMP     R0

; ts_send_frame(R1=pkt_ptr, R2=nwords)
ts_send_frame:
    RPUSH   R0
    LOAD16  R0, bt_sf_ptr
    LD      (R0), R1
    LOAD16  R0, bt_sf_nw
    LD      (R0), R2
    RCALL   ts_checksum_words       ; R1 = chk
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
    RCALL   bt_putw                 ; Preserves R2, R3!
    DEC     R2
    GOTO    _ts_sf_lp
_ts_sf_dn:
    LOAD16  R0, bt_sf_chk
    LD      R1, (R0)
    RCALL   bt_putw
    FRET

; ts_feed_byte(R1=byte)
ts_feed_byte:
    RPUSH   R0
    LOAD16  R0, bt_rx_state
    LD      R2, (R0)
    LOAD16  R0, _tf_s0
    JMP.Z   R0, R2
    DEC     R2
    LOAD16  R0, _tf_s1
    JMP.Z   R0, R2
    DEC     R2
    LOAD16  R0, _tf_s2
    JMP.Z   R0, R2
    DEC     R2
    LOAD16  R0, _tf_s3
    JMP.Z   R0, R2
    DEC     R2
    LOAD16  R0, _tf_s4
    JMP.Z   R0, R2
    DEC     R2
    LOAD16  R0, _tf_s5
    JMP.Z   R0, R2

    ; State 6: chk_hi -> verify
    LD0     R0
    LOAD16  R2, bt_rx_state
    LD      (R2), R0
    RCALL   bt_shl8
    LOAD16  R0, bt_rx_chk_lo
    LD      R2, (R0)
    OR      R1, R2
    LOAD16  R0, bt_tmp1
    LD      (R0), R1                ; Save received chk
    LOAD16  R0, bt_rx_exp
    LD      R2, (R0)
    SHIFT.R R2
    LOAD16  R1, bt_rx_buf
    RCALL   ts_checksum_words       ; R1 = computed chk
    LOAD16  R0, bt_tmp1
    LD      R2, (R0)
    SUB     R1, R2
    LOAD16  R0, _tf_ok
    JMP.Z   R0, R1
    FRET
_tf_ok:
    LD      R0, 1
    LOAD16  R1, bt_rx_ready
    LD      (R1), R0
    FRET

_tf_s0:
    LOAD16  R0, 0x00FE
    SUB     R1, R0
    LOAD16  R0, _tf_s0_hit
    JMP.Z   R0, R1
    FRET
_tf_s0_hit:
    LD      R0, 1
    LOAD16  R1, bt_rx_state
    LD      (R1), R0
    FRET

_tf_s1:
    LOAD16  R0, 0x00CA
    SUB     R1, R0
    LOAD16  R0, _tf_s1_hit
    JMP.Z   R0, R1
_tf_reset:
    LD0     R0
    LOAD16  R1, bt_rx_state
    LD      (R1), R0
    FRET
_tf_s1_hit:
    LD      R0, 2
    LOAD16  R1, bt_rx_state
    LD      (R1), R0
    FRET

_tf_s2:
    LOAD16  R0, bt_rx_exp
    LD      (R0), R1
    LD      R0, 3
    LOAD16  R1, bt_rx_state
    LD      (R1), R0
    FRET

_tf_s3:
    RCALL   bt_shl8
    LOAD16  R0, bt_rx_exp
    LD      R2, (R0)
    OR      R1, R2
    LD      (R0), R1
    ; Reject if odd, < 12, or > 320
    LD      R2, R1
    LD      R0, 1
    AND     R2, R0
    LOAD16  R0, _tf_s3_even
    JMP.Z   R0, R2
    GOTO    _tf_reset
_tf_s3_even:
    LOAD16  R0, bt_tmp1
    LD      (R0), R1
    LOAD16  R2, 11
    RCALL   bt_ule                  ; 1 if len <= 11
    LOAD16  R0, _tf_s3_ge12
    JMP.Z   R0, R1
    GOTO    _tf_reset
_tf_s3_ge12:
    LOAD16  R0, bt_tmp1
    LD      R1, (R0)
    LOAD16  R2, 320
    RCALL   bt_ule                  ; 1 if len <= 320
    LOAD16  R0, _tf_reset
    JMP.Z   R0, R1
    LD0     R0
    LOAD16  R1, bt_rx_pos
    LD      (R1), R0
    LD      R0, 4
    LOAD16  R1, bt_rx_state
    LD      (R1), R0
    FRET

_tf_s4:
    LOAD16  R0, bt_rx_pos
    LD      R2, (R0)
    LD      R3, R2
    LD      R0, 1
    AND     R3, R0
    LOAD16  R0, _tf_s4_lo
    JMP.Z   R0, R3
    RCALL   bt_shl8
    LOAD16  R0, bt_rx_lo
    LD      R3, (R0)
    OR      R1, R3
    LD      R3, R2
    SHIFT.R R3
    LOAD16  R0, bt_rx_buf
    ADD     R0, R3
    LD      (R0), R1
    GOTO    _tf_s4_inc
_tf_s4_lo:
    LOAD16  R0, bt_rx_lo
    LD      (R0), R1
_tf_s4_inc:
    INC     R2
    LOAD16  R0, bt_rx_pos
    LD      (R0), R2
    LOAD16  R0, bt_rx_exp
    LD      R3, (R0)
    SUB     R2, R3
    LOAD16  R0, _tf_s4_dn
    JMP.Z   R0, R2
    FRET
_tf_s4_dn:
    LD      R0, 5
    LOAD16  R1, bt_rx_state
    LD      (R1), R0
    FRET

_tf_s5:
    LOAD16  R0, bt_rx_chk_lo
    LD      (R0), R1
    LD      R0, 6
    LOAD16  R1, bt_rx_state
    LD      (R1), R0
    FRET

; ==============================================================================
; Leaf Utilities (Zero RPUSH/RPOP! Return address kept in shadow R0')
; ==============================================================================

; Leaf: bt_shl8 (R1 = (R1 & 0xFF) << 8; preserves R2, R3)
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

; Leaf: bt_shr8 (R1 = (R1 >> 8) & 0xFF; preserves R2, R3)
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

; Leaf: bt_ule(R1, R2) -> R1 = 1 if unsigned R1 <= R2 else 0 (clobbers R0, R2, R3)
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

; Leaf: bt_set_default_path ("MR.OS" -> bt_path)
bt_set_default_path:
    XCHG    R0
    LOAD16  R1, str_mros
    LOAD16  R2, bt_path
    LD      R0, (R1++)
    LD      (R2), R0
    INC     R2
    LD      R0, (R1++)
    LD      (R2), R0
    INC     R2
    LD      R0, (R1++)
    LD      (R2), R0
    XCHG    R0
    JMP     R0

; Leaf: bt_putc(R1 = byte) — preserves R1, R2, R3!
bt_putc:
    XCHG    R0
    XCHG    R2
    XCHG    R3
    LD      R0, 15
_bpc_wait:
    LD      R2, (R0)
    LOAD16  R3, _bpc_go
    JMP.Z   R3, R2
    LOAD16  R3, _bpc_wait
    JMP     R3
_bpc_go:
    LD      (R0), R1
    XCHG    R3
    XCHG    R2
    XCHG    R0
    JMP     R0

; bt_putw(R1 = u16) — preserves R2, R3!
bt_putw:
    RPUSH   R0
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
    RPUSH   R0
    LOAD16  R1, 13
    RCALL   bt_putc
    LOAD16  R1, 10
    RCALL   bt_putc
    FRET

bt_puts:
    RPUSH   R0
    LD      R3, R1
_bps_lp:
    LD      R2, (R3++)              ; R2 = packed word (bt_putc preserves R2, R3!)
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

; Leaf: bt_poll_getc -> R1 = 0x00..0xFF or 0xFFFF (preserves R2, R3!)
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
    RPUSH   R0
_bgc_lp:
    RCALL   bt_poll_getc
    LD      R2, R1
    INC     R2
    LOAD16  R0, _bgc_lp
    JMP.Z   R0, R2
    FRET

; Leaf: bt_upper(R1) -> R1 uppercase (preserves R2, R3!)
bt_upper:
    XCHG    R0
    XCHG    R2
    XCHG    R3
    ; Check R1 >= 97 && R1 <= 122: subtract 97, check < 26
    LD      R2, R1
    LOAD16  R0, 97
    SUB     R2, R0                  ; R2 = ch - 97 (if ch < 97 -> bit15=1)
    LOAD16  R3, _bup_ret
    JMP.M   R3, R2
    LOAD16  R0, 26
    SUB     R2, R0                  ; if (ch - 97) < 26 -> bit15=1!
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

; bt_put_hex16(R1 = u16)
bt_put_hex16:
    RPUSH   R0
    LD      R3, R1
    LD      R0, 4
    LD      R2, R0                  ; R2 = 4 nibbles (bt_putc preserves R2, R3!)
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
    AND     R1, R0                  ; R1 = nibble (0..15)
    ; Test R1 < 10 using R1' = R1 - 10
    LD      R0, R1
    XCHG    R1                      ; Save nibble in R1'
    LD      R1, R0
    LOAD16  R0, 10
    SUB     R1, R0                  ; R1 = nibble - 10 (bit15=1 iff nibble < 10)
    LOAD16  R0, _bph_dig
    JMP.M   R0, R1
    XCHG    R1                      ; Restore nibble
    LOAD16  R0, 55
    ADD     R1, R0
    GOTO    _bph_out
_bph_dig:
    XCHG    R1                      ; Restore nibble
    LOAD16  R0, 48
    ADD     R1, R0
_bph_out:
    RCALL   bt_putc
    GOTO    _bph_lp
_bph_dn:
    FRET

; Leaf: bt_get_path_byte(R1 = byte_idx) -> R1 = byte (preserves R2, R3!)
bt_get_path_byte:
    XCHG    R0
    XCHG    R2
    LD      R2, R1
    SHIFT.R R1
    LOAD16  R0, bt_path
    ADD     R0, R1
    LD      R1, (R0)
    LD      R0, 1
    AND     R2, R0
    LOAD16  R0, _bgpb_lo
    JMP.Z   R0, R2
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
    ROT.R   R1
_bgpb_lo:
    LOAD16  R0, 0x00FF
    AND     R1, R0
    XCHG    R2
    XCHG    R0
    JMP     R0

; Pack bt_path (stripping leading '/') into bt_tx_buf[8..], [6]=1, [7]=plen -> R1=plen
bt_pack_open_path:
    RPUSH   R0
    LD0     R2                      ; src idx
_bpo_skip:
    LD      R1, R2
    RCALL   bt_get_path_byte        ; Leaf: preserves R2, R3
    LOAD16  R0, 47
    SUB     R1, R0
    LOAD16  R0, _bpo_skip_inc
    JMP.Z   R0, R1
    GOTO    _bpo_cp_init
_bpo_skip_inc:
    INC     R2
    GOTO    _bpo_skip
_bpo_cp_init:
    LD0     R3                      ; dst len
_bpo_cp_lp:
    LD      R1, R2
    RCALL   bt_get_path_byte
    LOAD16  R0, _bpo_cp_dn
    JMP.Z   R0, R1
    ; Write byte R1 into bt_tx_buf[8 + (R3 >> 1)]
    LOAD16  R0, bt_tmp0
    LD      (R0), R2                ; Save src idx
    LD      R2, R3
    LD      R0, 1
    AND     R2, R0
    LOAD16  R0, _bpo_lo
    JMP.Z   R0, R2
    RCALL   bt_shl8                 ; Preserves R3!
    LD      R2, R3
    SHIFT.R R2
    LOAD16  R0, bt_tx_buf
    ADD     R0, R2
    LOAD16  R2, 8
    ADD     R0, R2
    LD      R2, (R0)
    OR      R2, R1
    LD      (R0), R2
    GOTO    _bpo_nx
_bpo_lo:
    LD      R2, R3
    SHIFT.R R2
    LOAD16  R0, bt_tx_buf
    ADD     R0, R2
    LOAD16  R2, 8
    ADD     R0, R2
    LD      (R0), R1
_bpo_nx:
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
    LOAD16  R0, bt_tx_buf
    LOAD16  R1, 6
    ADD     R0, R1
    LD0     R1
    INC     R1
    LD      (R0), R1                ; [6] = 1 (THINS_OPEN_READ)
    INC     R0
    LD      (R0), R3                ; [7] = plen
    LD      R1, R3
    FRET

; Read line (up to 31 chars) into bt_path -> R1 = length
bt_readline:
    RPUSH   R0
    LD0     R3                      ; len = 0
_brl_lp:
    LOAD16  R0, bt_tmp0
    LD      (R0), R3
    RCALL   bt_getc                 ; R1 = ch
    LOAD16  R0, bt_tmp0
    LD      R3, (R0)
    ; CR (13) or LF (10)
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
    ; BS (8 or 127)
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
    ; Printable >= 32 and len < 31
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
    RCALL   bt_putc                 ; Echo (preserves R1, R3)
    RCALL   bt_put_path_ch          ; Store R1 at bt_path[R3] (preserves R3)
    INC     R3
    GOTO    _brl_lp
_brl_bs:
    LOAD16  R0, _brl_lp
    JMP.Z   R0, R3
    DEC     R3
    LOAD16  R1, 8
    RCALL   bt_putc
    LOAD16  R1, 32
    RCALL   bt_putc
    LOAD16  R1, 8
    RCALL   bt_putc
    GOTO    _brl_lp
_brl_end:
    LD0     R1
    RCALL   bt_put_path_ch
    LOAD16  R0, bt_tmp0
    LD      (R0), R3
    RCALL   bt_nl
    LOAD16  R0, bt_tmp0
    LD      R1, (R0)
    FRET

; Leaf: bt_put_path_ch(R1 = byte, R3 = idx) — preserves R3!
bt_put_path_ch:
    XCHG    R0                      ; R0' = ret
    LOAD16  R0, bt_tmp1
    LD      (R0), R3                ; Save idx
    LD      R2, R3
    SHIFT.R R2
    LOAD16  R0, bt_path
    ADD     R2, R0                  ; R2 = &bt_path[idx >> 1]
    LD      R0, 1
    AND     R3, R0
    LOAD16  R0, _bppc_lo
    JMP.Z   R0, R3
    ; High byte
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
    GOTO    _bppc_ret
_bppc_lo:
    LD      R3, (R2)
    LOAD16  R0, 0xFF00
    AND     R3, R0
    OR      R3, R1
    LD      (R2), R3
_bppc_ret:
    LOAD16  R0, bt_tmp1
    LD      R3, (R0)
    XCHG    R0
    JMP     R0

; ==============================================================================
; Read-Only Strings
; ==============================================================================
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
.align
str_title:       .asciz "Mr OS BootOS"
.align
str_mros:        .asciz "MR.OS"

; ==============================================================================
; Uninitialized BSS (High SDRAM only — 0 words in BRAM!)
; ==============================================================================
.align
_bt_bss_start:
bt_rx_buf:       .resw 160          ; 320-byte ThinServer RX packet buffer
bt_tx_buf:       .resw 32           ; 64-byte ThinServer TX packet buffer
bt_path:         .resw 20           ; 40-byte boot path string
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
bt_menu_ch:      .resw 1
bt_rx_state:     .resw 1
bt_rx_exp:       .resw 1
bt_rx_pos:       .resw 1
bt_rx_lo:        .resw 1
bt_rx_chk_lo:    .resw 1
bt_rx_ready:     .resw 1
bt_tmp0:         .resw 1
bt_tmp1:         .resw 1
_bt_bss_end:
.dephase
