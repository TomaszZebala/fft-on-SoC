# create_project.tcl -- odtwarza projekt Vivado pynq_ad2 ze zrodel w repo.
#
#   vivado -mode batch -source Vivado/scripts/create_project.tcl [-tclargs <katalog_wyjsciowy>]
#
# Katalog wyjsciowy: argument, albo $ZAMPF_VIVADO_BUILD (sourceme.sh), albo <repo>/Vivado/build.
# Powstaje <out>/pynq_ad2/pynq_ad2.xpr. Istniejacy projekt nie jest nadpisywany.
#
# Zrodla:
#   RTL/design/*.v        blok FFT (fft_v1 i podmoduly)
#   Vivado/src/*.v        tor XADC, BRAM-y, rejestry sterujace, write_fsm
#   Vivado/bd/*.tcl       block design (write_bd_tcl -no_ip_version)
#   twiddle_N512.mem      generowany z python/fft_model.py (jedno zrodlo prawdy z modelem)

set script_dir [file normalize [file dirname [info script]]]
set viv_dir    [file dirname $script_dir]
set root       [file dirname $viv_dir]

set proj_name  pynq_ad2
set bd_name    pynq_ad2_hw
set part       xc7z020clg400-1
set board      tul.com.tw:pynq-z2:part0:1.0
set log2n      9

if {[llength $argv] > 0} {
    set out_dir [file normalize [lindex $argv 0]]
} elseif {[info exists ::env(ZAMPF_VIVADO_BUILD)]} {
    set out_dir [file normalize $::env(ZAMPF_VIVADO_BUILD)]
} else {
    set out_dir $viv_dir/build
}
set proj_dir $out_dir/$proj_name

if {[file exists $proj_dir/$proj_name.xpr]} {
    error "Projekt juz istnieje: $proj_dir/$proj_name.xpr (usun katalog albo podaj inny)"
}
file mkdir $out_dir

# ------------------------------------------------------------------ projekt
# repoPaths musi byc ustawione przed create_project
# Pliki plytki: $ZAMPF_BOARD_REPO albo standardowe miejsce Vivado Store (~/.Xilinx/...)
set store $::env(HOME)/.Xilinx/Vivado/[version -short]/xhub/board_store/xilinx_board_store
if {[info exists ::env(ZAMPF_BOARD_REPO)]} {
    set_param board.repoPaths [list $::env(ZAMPF_BOARD_REPO)]
} elseif {[file isdirectory $store]} {
    set_param board.repoPaths [list $store]
}
create_project $proj_name $proj_dir -part $part

if {[llength [get_board_parts -quiet $board]] > 0} {
    set_property board_part $board [current_project]
} else {
    puts "WARNING: brak plikow plytki $board (Vivado: Tools -> Vivado Store -> Boards -> PYNQ-Z2)."
    puts "         Projekt powstaje na samym parcie $part; konfiguracja PS7 i tak jest w BD."
}
set_property target_language Verilog [current_project]

# ------------------------------------------------------------------ ROM twiddli z modelu
set mem_dir $out_dir/mem
file mkdir $mem_dir
set mem_file $mem_dir/twiddle_N[expr {1 << $log2n}].mem
# (nie $PYTHON: settings64.sh Vivado ustawia ja na swoj katalog)
set py [expr {[info exists ::env(ZAMPF_PYTHON)] ? $::env(ZAMPF_PYTHON) : "python3"}]
set pycode "import sys; sys.path.insert(0, r'$root/python'); \
from fft_model import write_twiddle_mem; write_twiddle_mem(r'$mem_file', $log2n)"
if {[catch {exec $py -c $pycode} err]} {
    error "Nie udalo sie wygenerowac $mem_file ($py): $err"
}

# ------------------------------------------------------------------ zrodla
add_files -norecurse [glob $root/RTL/design/*.v]
add_files -norecurse [glob $viv_dir/src/*.v]
add_files -norecurse $mem_file
set_property file_type {Memory Initialization Files} [get_files $mem_file]
update_compile_order -fileset sources_1

# ------------------------------------------------------------------ block design
source $viv_dir/bd/$bd_name.tcl
set bd_file [get_files $bd_name.bd]
# Synteza Global (nie OOC per IP): tylko wtedy synth_1 dostaje read_mem twiddle_N512.mem.
# W trybie OOC ROM twiddli jest pusty (Synth 8-4445), patrz docs/PROCES_PROJEKTU.md.
set_property synth_checkpoint_mode None $bd_file
validate_bd_design
save_bd_design
generate_target all $bd_file

set wrapper [make_wrapper -files $bd_file -top]
add_files -norecurse $wrapper
set_property top ${bd_name}_wrapper [current_fileset]
update_compile_order -fileset sources_1

puts "OK: $proj_dir/$proj_name.xpr"
close_project
