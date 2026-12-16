# Non-project Vivado build for the PYNQ-Z2.
#   vivado -mode batch -source scripts/build.tcl
# Writes build/fpga_ai_jam.bit and utilization / timing reports to build/.
# Runs from the repository root so the design finds its .mem tables in mem/.

set root [file normalize [file join [file dirname [info script]] ..]]
cd $root
file mkdir build
set part xc7z020clg400-1

read_verilog [glob rtl/platform/*.v rtl/music/*.v rtl/ml/*.v rtl/video/*.v rtl/top/*.v]
read_mem     [glob mem/*.mem]
read_xdc     constraints/pynq_z2.xdc

synth_design -top pynq_z2_top -part $part
opt_design
place_design
phys_opt_design
route_design

report_utilization    -file build/utilization.rpt
report_timing_summary -file build/timing.rpt
report_clock_interaction -file build/clocks.rpt
write_bitstream -force build/fpga_ai_jam.bit
puts "bitstream: $root/build/fpga_ai_jam.bit"
