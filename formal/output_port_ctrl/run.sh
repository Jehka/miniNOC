#!/bin/bash
# Formal check of miniNOC output_port_ctrl (N=9): BMC from reset + k-induction.
# Needs:  pip install yowasp-yosys z3-solver
# Usage:  ./run.sh [RTL_DIR] [DEPTH]          DUT=<file> ./run.sh  checks a mutant
set -e
RTL=${1:-../../rtl}
D=${2:-12}
DUT=${DUT:-$RTL/output_port_ctrl.sv}

# Open-source Yosys does not accept `import pkg::*;` in a module header, so make a
# copy without it (the only package item used is N_IN = 9, set explicitly here).
# -DSYNTHESIS hides the RTL's own `assert ... else $error` lines; P1 restates them.
sed -e '/^  import noc_pkg::\*;/d' -e 's/parameter int N  = N_IN/parameter int N  = 9/' "$DUT" > opc_fv.sv

# The helper invariant reads the arbiter pointer through wire "ptr", tied to
# dut.u_arb.rr_ptr after flatten. EXTRA=-DNO_HELPER drops it (core properties only).
CONNECT="connect -set ptr dut.u_arb.rr_ptr;"
[[ "$EXTRA" == *NO_HELPER* ]] && CONNECT=""
rm -f model.smt2
yowasp-yosys -q -p "read_verilog -sv -formal -DSYNTHESIS $RTL/rr_arbiter.sv opc_fv.sv; \
  read_verilog -sv -formal $EXTRA fv_output_port_ctrl.sv; prep -top fv_output_port_ctrl; \
  flatten; $CONNECT async2sync; chformal -lower; opt_clean; \
  dffunmap; write_smt2 -wires model.smt2" 2> >(grep -v "no driver" >&2)
[ -s model.smt2 ] || { echo "model build failed"; exit 1; }

echo "== BMC from reset, depth $D"
yowasp-yosys-smtbmc -s z3 -t $D model.smt2 | grep -E "Status|Assert failed"
echo "== k-induction, depth $D"
yowasp-yosys-smtbmc -s z3 -i -t $D model.smt2 | grep -E "Status|Assert failed"
