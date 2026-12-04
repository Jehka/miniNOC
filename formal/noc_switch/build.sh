#!/bin/bash
# build.sh <pkg file> <out.smt2> [extra defines]   -- builds the switch proof model
P=$1; OUT=$2; EXTRA=$3
FW=$(( $(grep -oP "DATA_W\s*=\s*\K[0-9]+" $P) + 2 ))
NIN=$(( $(grep -oP 'N_EP\s*=\s*\K[0-9]+' $P) + 1 )); NOUT=$(( NIN + 1 ))
CAP=${CAP:-4}; CW=$(python3 -c "import math;print(math.ceil(math.log2($CAP+1)))")
SINK=$(( NOUT - 1 ))
CON=""
if [[ "$EXTRA" != *NO_HELPER* ]]; then
  CON="connect -set p_hv dut.h_valid; connect -set p_h dut.h_flit; connect -set p_route dut.route;"
  CON+=" connect -set p_lk dut.locked; connect -set p_own dut.owner;"
  IW=$(python3 -c "import math;print(max(1,math.ceil(math.log2($NIN))))")
  for ((o=0;o<NOUT;o++)); do
    CON+=" connect -set p_ptr[$((o*IW+IW-1)):$((o*IW))] \\dut.g_out[$o].u_opc.ptr_q;"
    [ $o -eq $SINK ] && continue
    CON+=" connect -set p_cnt[$((o*CW+CW-1)):$((o*CW))] \\dut.g_out[$o].u_opc.g_cnt.cnt_q;"
  done
  for ((i=0;i<NIN;i++)); do
    CON+=" connect -set p_v1[$i] \\dut.g_in[$i].u_skid.v1; connect -set p_open[$i] \\dut.g_in[$i].u_rd.open_q; connect -set p_d1[$((i*FW+FW-1)):$((i*FW))] \\dut.g_in[$i].u_skid.d1;"
  done
fi
FILES="output_port_ctrl_fv.sv skid_reg_fv.sv route_decode_fv.sv noc_switch_fv.sv"
# MUT=mut/mX_<file> swaps that one file for a bug-injected copy
if [ -n "$MUT" ]; then FILES=$(echo $FILES | sed "s|$(basename $MUT | sed 's/^m[0-9]*_//')|$MUT|"); fi
rm -f $OUT
yowasp-yosys -q -p "read_verilog -sv -formal -DSYNTHESIS $P $FILES; \
  read_verilog -sv -formal -DCAP=$CAP $EXTRA fv_noc_switch.sv; prep -top fv_noc_switch; flatten; $CON \
  async2sync; chformal -lower; opt_clean; dffunmap; write_smt2 -wires $OUT" 2> >(grep -v "no driver" >&2)
[ -s $OUT ] || { echo "build failed"; exit 1; }
