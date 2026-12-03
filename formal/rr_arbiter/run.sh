#!/bin/bash
# Formal check of miniNOC rr_arbiter (N=9): BMC from reset + k-induction (unbounded proof).
# Needs:  pip install yowasp-yosys z3-solver
# Usage:  ./run.sh [RTL_DIR] [DEPTH]      (defaults: ../../rtl, 12)
set -e
RTL=${1:-../../rtl}
D=${2:-12}
DUT=${DUT:-$RTL/rr_arbiter.sv}     # DUT=mut/m1.sv ./run.sh  to check a mutant

# -DSYNTHESIS hides the RTL's own `assert ... else $error` lines, which the
# open-source Yosys parser does not accept. The harness restates them as P1-P3.
# The helper invariant reads the pointer through wire "ptr", tied to dut.rr_ptr
# after flatten. EXTRA=-DNO_HELPER drops it (core properties only).
CONNECT="connect -set ptr dut.rr_ptr;"
[[ "$EXTRA" == *NO_HELPER* ]] && CONNECT=""
rm -f model.smt2
yowasp-yosys -q -p "read_verilog -sv -formal -DSYNTHESIS $DUT; \
  read_verilog -sv -formal $EXTRA fv_rr_arbiter.sv; prep -top fv_rr_arbiter; \
  flatten; $CONNECT async2sync; chformal -lower; opt_clean; \
  dffunmap; write_smt2 -wires model.smt2" 2> >(grep -v "no driver" >&2)
[ -s model.smt2 ] || { echo "model build failed"; exit 1; }

echo "== BMC from reset, depth $D"
yowasp-yosys-smtbmc -s z3 -t $D model.smt2 | grep -E "Status|Assert failed"
echo "== k-induction, depth $D"
yowasp-yosys-smtbmc -s z3 -i -t $D model.smt2 | grep -E "Status|Assert failed"
