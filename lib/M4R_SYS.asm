; ==============================================================================
; FILE: lib/M4R_SYS.asm
; Resident ACT4C.PRG Built-In Syscall Runtime Library (/LIB/M4R_SYS.ASM)
;
; Matches lib/sys.a4 ABI 100% (worker_stub.asm 3-class Trap 1 protocol).
; Arguments are passed in _sys_a0.._sys_a3; primary return value in R1.
; ==============================================================================

; @SEC _str_word_len
.align
; _str_word_len(_sys_a0 = s) -> R1 = (strlen(s) >> 1) + 1
_str_word_len:
    RPUSH   R0
    LOAD16  R0, _sys_a0
    LD      R2, (R0)
    LD0     R3                      ; word count = 0
_sys_swl_loop:
    LD      R1, (R2)                ; load packed word [hi:lo]
    INC     R2
    INC     R3
    LOAD16  R0, 0x00FF
    AND     R0, R1
    LOAD16  R1, _sys_swl_done
    JMP.Z   R1, R0                  ; low byte == 0 -> done
    DEC     R2
    LD      R1, (R2)
    INC     R2
    LOAD16  R0, 0xFF00
    AND     R0, R1
    LOAD16  R1, _sys_swl_done
    JMP.Z   R1, R0                  ; high byte == 0 -> done
    LOAD16  R0, _sys_swl_loop
    JMP     R0
_sys_swl_done:
    LD      R1, R3
    RRET

; Helper: _sys_str_trap (R2 = extra, R3 = syscall_id; _sys_a0 = str) -> R1=stat, R2=res
; Note: called via inline stubs below since TRAP imm8 is immediate.

; @SEC _sys_exit
.align
; void sys_exit(u16 code)
_sys_exit:
    RPUSH   R0
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LD0     R0
    INC     R0
    TRAP    R0, 0x01
    RRET

; @SEC _sys_putc
.align
; u16 sys_putc(u16 ch)
_sys_putc:
    RPUSH   R0
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LD0     R2
    LD0     R0
    INC     R0
    TRAP    R0, 0x02
    RRET

; @SEC _sys_getc
.align
; u16 sys_getc(u16 *out_ch)
_sys_getc:
    RPUSH   R0
    LD0     R1
    LD0     R2
    LD0     R0
    INC     R0
    TRAP    R0, 0x03
    LOAD16  R0, _sys_a0
    LD      R0, (R0)
    LD      (R0), R2
    RRET

; @SEC _sys_close
.align
; u16 sys_close(u16 fd)
_sys_close:
    RPUSH   R0
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LD0     R2
    LD0     R0
    INC     R0
    TRAP    R0, 0x05
    RRET

; @SEC _sys_puts
.align
; u16 sys_puts(u16 *s)
_sys_puts:
    RPUSH   R0
    RCALL   _str_word_len
    LD      R2, R1                  ; R2 = word_len
    LOAD16  R0, _sys_a0
    LD      R1, (R0)                ; R1 = s
    LD0     R3
    LD0     R0
    INC     R0
    TRAP    R0, 0x10
    RRET

; @SEC _sys_spawn
.align
; u16 sys_spawn(u16 *filename, u16 *out_pid)
_sys_spawn:
    RPUSH   R0
    RCALL   _str_word_len
    LD      R2, R1
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LD0     R3
    LD0     R0
    INC     R0
    TRAP    R0, 0x11
    LOAD16  R0, _sys_a1
    LD      R0, (R0)
    LD      (R0), R2
    RRET

; @SEC _sys_open
.align
; u16 sys_open(u16 *path, u16 mode, u16 *out_fd)
_sys_open:
    RPUSH   R0
    RCALL   _str_word_len
    LD      R2, R1
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LOAD16  R0, _sys_a1
    LD      R3, (R0)
    LD0     R0
    INC     R0
    TRAP    R0, 0x12
    LOAD16  R0, _sys_a2
    LD      R0, (R0)
    LD      (R0), R2
    RRET

; @SEC _sys_write
.align
; u16 sys_write(u16 fd, u16 *src_buf, u16 byte_len, u16 *out_written)
_sys_write:
    RPUSH   R0
    LOAD16  R0, _sys_a2
    LD      R2, (R0)                ; byte_len
    LOAD16  R3, 512
    SUB     R3, R2
    LOAD16  R0, _sys_wr_ok
    JMP.M   R0, R3                  ; if 512 - byte_len < 0 -> clamp to 512
    LOAD16  R0, _sys_wr_pack
    JMP     R0
_sys_wr_ok:
    LOAD16  R2, 512
_sys_wr_pack:
    ; R3 = (byte_len << 4) | (fd & 0x0F)
    LD      R3, R2
    SHIFT.L R3
    SHIFT.L R3
    SHIFT.L R3
    SHIFT.L R3
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LOAD16  R0, 0x000F
    AND     R1, R0
    OR      R3, R1
    ; R2 = (byte_len + 1) >> 1
    INC     R2
    SHIFT.R R2
    LOAD16  R0, _sys_a1
    LD      R1, (R0)                ; src_buf
    LD0     R0
    INC     R0
    TRAP    R0, 0x13
    LOAD16  R0, _sys_a3
    LD      R0, (R0)
    LD      (R0), R2
    RRET

; @SEC _sys_opendir
.align
; u16 sys_opendir(u16 *path, u16 *out_fd)
_sys_opendir:
    RPUSH   R0
    RCALL   _str_word_len
    LD      R2, R1
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LD0     R3
    LD0     R0
    INC     R0
    TRAP    R0, 0x14
    LOAD16  R0, _sys_a1
    LD      R0, (R0)
    LD      (R0), R2
    RRET

; @SEC _sys_unlink
.align
; u16 sys_unlink(u16 *path)
_sys_unlink:
    RPUSH   R0
    RCALL   _str_word_len
    LD      R2, R1
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LD0     R3
    LD0     R0
    INC     R0
    TRAP    R0, 0x15
    RRET

; @SEC _sys_mkdir
.align
; u16 sys_mkdir(u16 *path)
_sys_mkdir:
    RPUSH   R0
    RCALL   _str_word_len
    LD      R2, R1
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LD0     R3
    LD0     R0
    INC     R0
    TRAP    R0, 0x16
    RRET

; @SEC _sys_rmdir
.align
; u16 sys_rmdir(u16 *path)
_sys_rmdir:
    RPUSH   R0
    RCALL   _str_word_len
    LD      R2, R1
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LD0     R3
    LD0     R0
    INC     R0
    TRAP    R0, 0x17
    RRET

; @SEC _sys_chdir
.align
; u16 sys_chdir(u16 *path)
_sys_chdir:
    RPUSH   R0
    RCALL   _str_word_len
    LD      R2, R1
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LD0     R3
    LD0     R0
    INC     R0
    TRAP    R0, 0x18
    RRET

; @SEC _sys_read
.align
; u16 sys_read(u16 fd, u16 *dst_buf, u16 max_words, u16 *out_words)
_sys_read:
    RPUSH   R0
    LOAD16  R0, _sys_a1
    LD      R1, (R0)                ; dst_buf
    LOAD16  R0, _sys_a2
    LD      R2, (R0)                ; max_words
    LOAD16  R0, _sys_a0
    LD      R3, (R0)                ; fd
    LD0     R0
    INC     R0
    TRAP    R0, 0x20
    LOAD16  R0, _sys_a3
    LD      R0, (R0)
    LD      (R0), R2
    RRET

; @SEC _sys_readdir
.align
; u16 sys_readdir(u16 dir_fd, DirEntry *ent)
_sys_readdir:
    RPUSH   R0
    LOAD16  R0, _sys_a1
    LD      R1, (R0)                ; ent
    LOAD16  R2, 11
    LOAD16  R0, _sys_a0
    LD      R3, (R0)                ; dir_fd
    LD0     R0
    INC     R0
    TRAP    R0, 0x21
    RRET

; @SEC _sys_ps
.align
; u16 sys_ps(u16 idx, ProcEntry *out_proc)
_sys_ps:
    RPUSH   R0
    LOAD16  R0, _sys_a1
    LD      R1, (R0)
    LOAD16  R2, 10
    LOAD16  R0, _sys_a0
    LD      R3, (R0)
    LD0     R0
    INC     R0
    TRAP    R0, 0x22
    RRET

; @SEC _sys_getargs
.align
; u16 sys_getargs(u16 *dst_buf, u16 max_words)
_sys_getargs:
    RPUSH   R0
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LOAD16  R0, _sys_a1
    LD      R2, (R0)
    LD0     R3
    LD0     R0
    INC     R0
    TRAP    R0, 0x23
    RRET

; @SEC _sys_getcwd
.align
; u16 sys_getcwd(u16 *dst_buf, u16 max_words)
_sys_getcwd:
    RPUSH   R0
    LOAD16  R0, _sys_a0
    LD      R1, (R0)
    LOAD16  R0, _sys_a1
    LD      R2, (R0)
    LD0     R3
    LD0     R0
    INC     R0
    TRAP    R0, 0x25
    RRET

; @SEC _sys_bss
.align
_sys_a0: .resw 1
_sys_a1: .resw 1
_sys_a2: .resw 1
_sys_a3: .resw 1
