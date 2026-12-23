#!/bin/bash
# ==============================================================================
# File: fpga/panog2/impact_prog.sh
# Batch-mode iMPACT JTAG programmer / chain probe for Pano Logic G2 on ise-vm.
# ==============================================================================
set -e
ISE=${PANO_ISE:-/opt/Xilinx/14.7/ISE_DS}
if [ ! -f "$ISE/settings64.sh" ]; then
    echo "[FAIL] $ISE/settings64.sh not found (set PANO_ISE)" >&2
    exit 1
fi
load_ise() { . "$ISE/settings64.sh"; }
set +e
load_ise > /dev/null
set -e

if [ "$1" = "--identify" ]; then
    cat > impact_identify.cmd <<EOF
setMode -bs
setCable -port auto
Identify -inferir
quit
EOF
    impact -batch impact_identify.cmd > impact_identify.log 2>&1 || true
    grep -E "[Cc]able|IDCODE|Manufacturer's ID|Added Device|ERROR:" impact_identify.log || true
    if grep -qE "Manufacturer's ID|Added Device" impact_identify.log; then exit 0; fi
    echo "[FAIL] no JTAG chain found (log: impact_identify.log)" >&2
    exit 1
fi

bit=$1
pos=${2:-1}
if [ ! -f "$bit" ]; then
    echo "usage: bash impact_prog.sh BITFILE [POSITION] | --identify" >&2
    exit 2
fi
cat > impact_prog.cmd <<EOF
setMode -bs
setCable -port auto
Identify -inferir
identifyMPM
assignFile -p $pos -file "$bit"
Program -p $pos
quit
EOF
impact -batch impact_prog.cmd > impact_prog.log 2>&1 || true
grep -E "Manufacturer's ID|Programmed successfully|ERROR:" impact_prog.log || true
if grep -q "Programmed successfully" impact_prog.log; then exit 0; fi
echo "[FAIL] programming did not succeed (log: impact_prog.log)" >&2
exit 1
