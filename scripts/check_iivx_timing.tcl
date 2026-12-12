# Run quartus_sta -t scripts/check_iivx_timing.tcl from the project root.
# Override only the kernel exception in this analysis session.
project_open MacIIvi
create_timing_netlist -model slow
read_sdc
set cpu [get_keepers {*TG68KdotC_Kernel*}]
puts "kernel keepers [get_collection_size $cpu]"
set_multicycle_path -setup -end 1 -from $cpu -to $cpu
set_multicycle_path -hold -end 0 -from $cpu -to $cpu
update_timing_netlist
set d scratch/iivx-sta
file mkdir $d
report_timing -setup -from $cpu -to $cpu -npaths [get_collection_size $cpu] -nworst 1 -less_than_slack 0 -detail summary -file $d/ends.txt
report_timing -setup -from $cpu -to $cpu -npaths 5 -nworst 1 -detail full_path -file $d/full.txt
set op [get_registers {*TG68KdotC_Kernel:tg68k|opcode[*]}]
foreach {name pat} {exec {exec[*]} opcode {opcode[*]} decode decodeOPC} {
    set dest [get_registers "*TG68KdotC_Kernel:tg68k|$pat"]
    report_timing -setup -from $op -to $dest -npaths 1 -detail full_path -file $d/$name.txt
}
project_close
