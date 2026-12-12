# Run quartus_sta -t scripts/check_iivx_timing.tcl from the project root.
# Diagnostic exceptions apply only to this timing session.
project_open MacIIvi
create_timing_netlist -model slow
read_sdc
set cpu [get_keepers {*TG68KdotC_Kernel*}]
puts "kernel keepers [get_collection_size $cpu]"
set_multicycle_path -setup -end 1 -from $cpu -to $cpu
set_multicycle_path -hold -end 0 -from $cpu -to $cpu
set op [get_registers {*TG68KdotC_Kernel:tg68k|opcode[*]}]

proc report_kernel {d cpu op} {
    update_timing_netlist
    file mkdir $d
    report_timing -setup -from $cpu -to $cpu -npaths [get_collection_size $cpu] -nworst 1 -less_than_slack 0 -detail summary -file $d/ends.txt
    report_timing -setup -from $cpu -to $cpu -npaths 5 -nworst 1 -detail full_path -file $d/full.txt
    foreach {name pat} {exec {exec[*]} opcode {opcode[*]} decode decodeOPC} {
        set dest [get_registers "*TG68KdotC_Kernel:tg68k|$pat"]
        report_timing -setup -from $op -to $dest -npaths 1 -detail full_path -file $d/$name.txt
    }
}

set d scratch/iivx-sta
if {$quartus(args) eq "no_loop"} {
    # Independent diagnostic for the Dec 12 seed-5 routing only.
    set nets [get_nets {emu|tg68k|tg68k|exec~6 emu|tg68k|tg68k|Selector120~0}]
    if {[get_collection_size $nets] != 2} {error "Expected two feedback nets"}
    foreach_in_collection n $nets {puts "NET [get_net_info -name $n]"}
    set_false_path -through $nets
    report_kernel $d/no_loop $cpu $op
    project_close
    return
}
report_kernel $d $cpu $op

# Show the routed inputs of both feedback LUTs on the seed-5 fit.
foreach_in_collection n [get_nodes -nowarn {emu|tg68k|tg68k|exec~6|data* emu|tg68k|tg68k|Selector120~0|data*}] {
    foreach e [get_node_info -synch_edges $n] {
        puts "ARC [get_node_info -name [get_edge_info -src $e]] -> [get_node_info -name $n]"
    }
}

# Cumulative exclusions reveal alternate paths. Never use these for signoff.
foreach {stage pattern} {
    isolated {*PMMU_030*reg_rdat*}
    no_divzero {*set_Z_error*}
} {
    set nets [get_nets $pattern]
    puts "$stage excluding [get_collection_size $nets] nets"
    if {![get_collection_size $nets]} {error "No nets matching $pattern"}
    set_false_path -through $nets
    report_kernel $d/$stage $cpu $op
}
project_close
