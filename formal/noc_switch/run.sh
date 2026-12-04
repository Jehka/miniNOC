#!/bin/bash
# Formal check of the full miniNOC v0.4 noc_switch: base case (BMC from reset, depth 3)
# + k-induction (k = 2) => the properties hold for all time.
# Needs:  pip install yowasp-yosys yices-solver      (Yices: z3 is far too slow here)
# Usage:  bash run.sh [RTL_DIR]          SIZE=small bash run.sh   -> 3x4 instance (fast)
#         SIZE=mid bash run.sh   -> 5x6 (about a minute)    CAP=16 ... -> 16-entry consumers
#         MUT=mut/m1_output_port_ctrl_fv.sv EXTRA=-DNO_HELPER SIZE=small bash run.sh  -> a bug
#         EXTRA=-DCOVER SIZE=small bash run.sh cover                             -> reachability
set -e
RTL=${1:-../../rtl}
[ "$1" = "cover" ] && RTL=../../rtl
cd "$(dirname "$0")"

# Copies of the RTL that open-source Yosys accepts: the package import moves from the
# module header to file scope; the package's helper function (unused here) is dropped.
for f in output_port_ctrl skid_reg route_decode noc_switch; do
  { echo 'import noc_pkg::*;'; sed '/^  import noc_pkg::\*;/d' "$RTL/$f.sv"; } > ${f}_fv.sv
done
# FORMAL ABSTRACTION: the switch only looks at sop, eop and DST; all other payload bits
# are carried unchanged. So prove it with 16-bit data and DST at [15:12].
sed -e '/function automatic/,/endfunction/d' \
    -e 's/localparam int DATA_W    = 64;/localparam int DATA_W    = 16;/' \
    -e 's/localparam int H_DST_HI  = 55, H_DST_LO  = 52;/localparam int H_DST_HI  = 15, H_DST_LO  = 12;/' \
    "$RTL/noc_pkg.sv" > pkg_fv.sv
grep -q "DATA_W    = 16" pkg_fv.sv && grep -q "H_DST_HI  = 15" pkg_fv.sv || { echo "package narrowing failed"; exit 1; }
# Small instance: 2 endpoints -> 3 inputs x 4 outputs (same RTL, smaller N_EP)
sed -e 's/localparam int N_EP      = 8; /localparam int N_EP      = 2; /' \
    -e 's/localparam int MEM_PORT  = 8;/localparam int MEM_PORT  = N_EP;/' \
    -e 's/localparam int SINK_PORT = 9;/localparam int SINK_PORT = N_EP + 1;/' pkg_fv.sv > pkg_ep2.sv

# Mid instance: 4 endpoints -> 5 inputs x 6 outputs
sed -e 's/localparam int N_EP      = 2; /localparam int N_EP      = 4; /' pkg_ep2.sv > pkg_ep4.sv

PKG=pkg_fv.sv; [ "$SIZE" = "small" ] && PKG=pkg_ep2.sv; [ "$SIZE" = "mid" ] && PKG=pkg_ep4.sv
bash build.sh $PKG model.smt2 "$EXTRA"

if [ "$1" = "cover" ]; then
  echo "== cover reachability ($PKG)"
  yowasp-yosys-smtbmc -s yices -c -t 16 model.smt2 | grep -E "Reached cover|Status"
  exit 0
fi
echo "== BMC from reset, depth 3 ($PKG)"
yowasp-yosys-smtbmc -s yices -t 3 model.smt2 | grep -E "Status|Assert failed"
[[ "$EXTRA" == *NO_HELPER* ]] && { echo "== BMC depth 12 (bug check)"; yowasp-yosys-smtbmc -s yices -t 12 model.smt2 | grep -E "Status|Assert failed"; exit 0; }
echo "== k-induction, k = 2 ($PKG)   [full size: several minutes]"
yowasp-yosys-smtbmc -s yices -i -t 2 model.smt2 | grep -E "Status|Assert failed"
