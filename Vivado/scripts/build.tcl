# build.tcl -- synteza, implementacja, bitstream i eksport XSA.
#
#   vivado -mode batch -source Vivado/scripts/build.tcl [-tclargs <katalog_wyjsciowy>]
#
# Katalog jak w create_project.tcl. Wynik:
#   <out>/pynq_ad2_hw_wrapper.xsa   platforma dla PetaLinuxa (z bitstreamem)
#   <out>/hw/                       rozpakowany XSA (.bit, ps7_init.tcl) dla XSDB
# Liczba watkow: $ZAMPF_JOBS (domyslnie 8).

set script_dir [file normalize [file dirname [info script]]]
set viv_dir    [file dirname $script_dir]

if {[llength $argv] > 0} {
    set out_dir [file normalize [lindex $argv 0]]
} elseif {[info exists ::env(ZAMPF_VIVADO_BUILD)]} {
    set out_dir [file normalize $::env(ZAMPF_VIVADO_BUILD)]
} else {
    set out_dir $viv_dir/build
}
set xpr $out_dir/pynq_ad2/pynq_ad2.xpr
if {![file exists $xpr]} {
    error "Brak projektu $xpr -- najpierw create_project.tcl"
}
set jobs [expr {[info exists ::env(ZAMPF_JOBS)] ? $::env(ZAMPF_JOBS) : 8}]

open_project $xpr

reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs $jobs
wait_on_run impl_1

if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "impl_1 nie zakonczyl sie poprawnie: [get_property STATUS [get_runs impl_1]]"
}

# ROM twiddli musi byc wczytany (inaczej FFT liczy smieci, poprawny jest tylko bin 0)
set synth_log [get_property DIRECTORY [get_runs synth_1]]/runme.log
set fh [open $synth_log r]; set txt [read $fh]; close $fh
if {[string first "Synth 8-4445" $txt] >= 0} {
    error "Synth 8-4445: nie wczytano twiddle_N512.mem -- ROM twiddli jest pusty"
}

open_run impl_1
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "WNS = $wns ns"
if {$wns < 0} { puts "WARNING: timing nie jest spelniony" }

set xsa $out_dir/pynq_ad2_hw_wrapper.xsa
write_hw_platform -fixed -include_bit -force $xsa

file delete -force $out_dir/hw
file mkdir $out_dir/hw
if {[catch {exec unzip -o -q $xsa -d $out_dir/hw} err]} {
    puts "WARNING: nie rozpakowano XSA ($err) -- xsdb_test.tcl tego wymaga"
}

puts "OK: $xsa"
close_project
