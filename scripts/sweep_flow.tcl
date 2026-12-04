# sweep_flow.tcl -- one implementation run of zed_top for scripts/timing_sweep.py
# Same flow as fpga/build.tcl (no ILA, no bitstream), with placement/routing
# directives as arguments. Run from the root of the tree being built:
#   vivado -mode batch -source <path>/sweep_flow.tcl -tclargs <outdir> <place_directive> <route_directive>
set outdir    [lindex $argv 0]
set place_dir [lindex $argv 1]
set route_dir [lindex $argv 2]
set part xc7z020clg484-1
file mkdir $outdir

read_verilog -sv {
  rtl/noc_pkg.sv rtl/rr_arbiter.sv rtl/sync_fifo.sv rtl/skid_reg.sv rtl/bram_sdp.sv
  rtl/endpoint_port.sv rtl/route_decode.sv rtl/output_port_ctrl.sv
  rtl/noc_switch.sv rtl/memory_adapter.sv rtl/noc_top.sv
  fpga/ep_traffic.sv fpga/zed_top.sv
}
read_xdc fpga/zedboard.xdc
synth_design -top zed_top -part $part -verilog_define SYNTHESIS
puts "SWEEP_SOURCE [pwd]"

opt_design
place_design -directive $place_dir
phys_opt_design
route_design -directive $route_dir
report_timing_summary -max_paths 5 -file $outdir/timing.rpt
report_utilization -file $outdir/util.rpt

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "SWEEP_WNS $wns"
