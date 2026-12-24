#!/bin/bash
# ==============================================================================
# File: fpga/panog2/ise_build.sh
# Command-line ISE 14.7 flow for Pano Logic G2 (Spartan-6 xc6slx100-3-fgg484).
# Adapted from Particle's proven ise_build.sh flow for the ise-vm SSH host.
#
# Usage: bash ise_build.sh TOP PART UCF VERILOG...
# Env:
#   PANO_ISE         ISE_DS dir (default /opt/Xilinx/14.7/ISE_DS)
#   PANO_TOP_MODULE  Top module name if different from TOP
#   PANO_GENERICS    Optional XST -generics string
#   PANO_PLACEMENT   Optional map cost table (1..100)
#   PANO_PAR_MINUTES Optional timeout for par
# ==============================================================================
set -e
ISE=${PANO_ISE:-/opt/Xilinx/14.7/ISE_DS}
if [ $# -lt 4 ]; then
    echo "usage: bash ise_build.sh TOP PART UCF VERILOG..." >&2
    exit 2
fi
top=$1
part=$2
ucf=$3
shift 3

if [ ! -f "$ISE/settings64.sh" ]; then
    echo "[FAIL] $ISE/settings64.sh not found (set PANO_ISE)" >&2
    exit 1
fi
load_ise() { . "$ISE/settings64.sh"; }
set +e
load_ise > /dev/null
set -e

rm -rf xst _ngo "$top".bit "$top".ncd "${top}"_map.ncd
mkdir -p xst/tmp
: > "$top.prj"
for f in "$@"; do
    echo "verilog work \"$f\"" >> "$top.prj"
done

cat > "$top.xst" <<EOF
set -tmpdir "xst/tmp"
set -xsthdpdir "xst"
run
-ifn $top.prj
-ifmt mixed
-ofn $top
-ofmt NGC
-p $part
-top ${PANO_TOP_MODULE:-$top}
-opt_mode Speed
-opt_level 1
EOF
if [ -n "$PANO_GENERICS" ]; then
    echo "-generics {$PANO_GENERICS}" >> "$top.xst"
fi
if [ -n "$PANO_DEFINES" ]; then
    echo "-define {$PANO_DEFINES}" >> "$top.xst"
fi

echo "==> XST (log: $top.syr)"
xst -intstyle silent -ifn "$top.xst" -ofn "$top.syr"
echo "==> ngdbuild"
ngdbuild -intstyle silent -dd _ngo -uc "$ucf" -p "$part" "$top.ngc" "$top.ngd" > ngdbuild.log
echo "==> map (report: ${top}_map.mrp)"
map -intstyle silent -w ${PANO_PLACEMENT:+-t "$PANO_PLACEMENT"} -p "$part" -o "${top}_map.ncd" "$top.ngd" "$top.pcf" > map.log
echo "==> par (report: $top.par)"
status=0
${PANO_PAR_MINUTES:+timeout "${PANO_PAR_MINUTES}m"} \
    par -intstyle silent -w "${top}_map.ncd" "$top.ncd" "$top.pcf" > par.log || status=$?
if [ $status -eq 124 ] && [ -n "$PANO_PAR_MINUTES" ]; then
    echo "[FAIL] par timed out after $PANO_PAR_MINUTES minutes" >&2
fi
[ $status -eq 0 ] || exit $status
echo "==> trce (report: $top.twr)"
trce -intstyle silent -v 3 -o "$top.twr" "$top.ncd" "$top.pcf" > trce.log
echo "==> bitgen (JtagClk)"
bitgen -intstyle silent -w -g StartupClk:JtagClk "$top.ncd" "$top.bit" "$top.pcf" > bitgen.log

echo "==> Summary"
grep -E "Number of Slice LUTs|Number of occupied Slices|Number of RAMB16BWERs" "${top}_map.mrp" || true
grep -E "Timing Score|All constraints were met|constraints? (was|were) not met" "$top.par" || true
grep -E "Minimum period" "$top.twr" || true
ls -l "$top.bit"
