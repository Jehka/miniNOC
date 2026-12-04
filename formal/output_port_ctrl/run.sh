#!/bin/bash
# Formal check of the v0.4 miniNOC output_port_ctrl (N=9, 4 credits):
# BMC from reset + k-induction.
# Needs:  pip install yowasp-yosys yices-solver
# Usage:  bash run.sh [RTL_DIR] [DEPTH]        DUT=<file> EXTRA=-DNO_HELPER bash run.sh  -> a bug
#         EXTRA=-DCOVER bash run.sh cover      -> reachability (the fairness bound is tight)
set -e
RTL=../../rtl; [ -n "$1" ] && [ "$1" != "cover" ] && RTL=$1
D=${2:-12}
cd "$(dirname "$0")"
DUT=${DUT:-$RTL/output_port_ctrl.sv}

# Yosys-compatible copies: package import moved to file scope, package helper
# function (unused here) dropped. -DSYNTHESIS hides the RTL's own assert/$error.
sed '/function automatic/,/endfunction/d' "$RTL/noc_pkg.sv" > pkg_fv.sv
{ echo 'import noc_pkg::*;'; sed '/^  import noc_pkg::\*;/d' "$DUT"; } > opc_fv.sv

# Helpers read the pointer and credit counter through wires tied after flatten.
CONNECT="connect -set ptr dut.ptr_q; connect -set cnt dut.g_cnt.cnt_q;"
[[ "$EXTRA" == *NO_HELPER* ]] && CONNECT=""
rm -f model.smt2
yowasp-yosys -q -p "read_verilog -sv -formal -DSYNTHESIS pkg_fv.sv opc_fv.sv; \
  read_verilog -sv -formal $EXTRA fv_output_port_ctrl.sv; prep -top fv_output_port_ctrl; \
  flatten; $CONNECT async2sync; chformal -lower; opt_clean; \
  dffunmap; write_smt2 -wires model.smt2" 2> >(grep -v "no driver" >&2)
[ -s model.smt2 ] || { echo "model build failed"; exit 1; }

if [ "$1" = "cover" ]; then
  echo "== cover reachability"
  yowasp-yosys-smtbmc -s yices -c -t 30 model.smt2 | grep -E "Reached cover|Status"
  exit 0
fi
echo "== BMC from reset, depth $D"
yowasp-yosys-smtbmc -s yices -t $D model.smt2 | grep -E "Status|Assert failed"
echo "== k-induction, depth $D"
yowasp-yosys-smtbmc -s yices -i -t $D model.smt2 | grep -E "Status|Assert failed"
