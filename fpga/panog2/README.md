# MicroRISC4 on Pano Logic G2 rev C (Track 7.4a)

Board package targeting the **Pano Logic G2 rev C** (`xc6slx100-3-fgg484`, 63,288 LUTs, 268 `RAMB16BWER` BRAMs) using **ISE 14.7** on the `ise-vm` SSH host, adapted from `Particle`'s proven bring-up flow.

## Files
| File | Purpose |
| :--- | :--- |
| `panog2_mr4.ucf` | Exact rev C pin map & timing constraints (125 MHz `Y13` @ 6.4 ns margin, DVI DDC UART `C14`/`C17`, button `H12`, RGB LED `E12`/`F13`/`H13`, PHY reset `R11`, MII+MDIO, M25P64 SPI flash) |
| `panog2_mr4_top.v` | Verilog-2001 wrapper (`eth_rst_n=1`, `2^22` power-on PLL wait, `PLL_BASE` 125→25/50 MHz, adaptive-polarity button reset, RGB status LEDs) |
| `ise_build.sh` | ISE 14.7 batch flow (`xst → ngdbuild → map → par → trce → bitgen -g StartupClk:JtagClk`) |
| `impact_prog.sh` | iMPACT batch JTAG programmer / chain probe (never touches onboard SPI flash) |
| `vm_check.sh` | Verifies ISE 14.7 CLI tools + JTAG cable on `ise-vm` |

## Remote `ise-vm` Commands (Run by User)

### 1. Verify ISE 14.7 & JTAG cable on `ise-vm`
```sh
scp fpga/panog2/vm_check.sh fpga/panog2/impact_prog.sh ise-vm:/tmp/mr4_pano/
ssh ise-vm 'bash /tmp/mr4_pano/vm_check.sh'
```

### 2. Build bitstream on `ise-vm` (after placing `mr4_panog2_core.v` converted via `sv2v`)
```sh
ssh ise-vm 'mkdir -p /tmp/mr4_pano'
scp fpga/panog2/ise_build.sh fpga/panog2/panog2_mr4.ucf fpga/panog2/panog2_mr4_top.v build/panog2/mr4_panog2_core.v ise-vm:/tmp/mr4_pano/
ssh ise-vm 'cd /tmp/mr4_pano && bash ise_build.sh panog2_mr4_top xc6slx100-3-fgg484 panog2_mr4.ucf panog2_mr4_top.v mr4_panog2_core.v'
```

### 3. Pull reports & load bitstream over JTAG (non-destructive; power cycle restores factory firmware)
```sh
scp ise-vm:/tmp/mr4_pano/panog2_mr4_top.{bit,syr,par,twr} ise-vm:/tmp/mr4_pano/panog2_mr4_top_map.mrp build/panog2/
ssh ise-vm 'cd /tmp/mr4_pano && bash impact_prog.sh panog2_mr4_top.bit'
```

### 4. Serial console (DVI DDC pins, 5 V adapter, 1 Mbaud)
```sh
screen /dev/tty.usbserial-* 1000000
```

## Notes
- **Core count budget (`XC6SLX100-3`, 63,288 LUTs / 268 BRAM16):** At ~3.5–4.5K LUTs/core, target **8–12 cores** on BRAM (sweep in Track 7.4b once `vm_check.sh` passes and `mr4_panog2_core.v` is synthesized).
- **ISE compatibility:** ROHD outputs SystemVerilog; convert via `sv2v` before passing to `ise_build.sh`.
- **Ethernet:** `panog2_mr4.ucf` already pins the full MII + MDIO interface and releases `eth_rst_n` (`R11 = 1`); the Verilog wrapper currently ties unused TX/MDIO safely until the 100 Mbps MII adapter is connected in Track 7.4b.
