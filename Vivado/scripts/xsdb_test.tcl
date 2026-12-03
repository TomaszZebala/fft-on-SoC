# xsdb_test.tcl -- test FFT bez Linuxa: wgranie bitstreamu przez JTAG, jedna ramka, zrzut do plikow.
#
#   xsdb Vivado/scripts/xsdb_test.tcl [katalog_hw] [katalog_zrzutow]
#
# katalog_hw : rozpakowany XSA z build.tcl (domyslnie $ZAMPF_VIVADO_BUILD/hw albo Vivado/build/hw)
# zrzuty     : fft_in.bin, fft_out.bin (domyslnie /tmp)
# Analiza:     python3 python/fft_freq.py /tmp/fft_out.bin /tmp/fft_in.bin
#
# Plytka: zworka JP1 na JTAG (albo dowolny boot zatrzymany przez 'stop').

set script_dir [file normalize [file dirname [info script]]]
if {[llength $argv] > 0} {
    set hw [file normalize [lindex $argv 0]]
} elseif {[info exists ::env(ZAMPF_VIVADO_BUILD)]} {
    set hw [file normalize $::env(ZAMPF_VIVADO_BUILD)/hw]
} else {
    set hw [file dirname $script_dir]/build/hw
}
set out [expr {[llength $argv] > 1 ? [lindex $argv 1] : "/tmp"}]

set bit [lindex [glob -nocomplain $hw/*.bit] 0]
if {$bit eq "" || ![file exists $hw/ps7_init.tcl]} {
    error "W $hw brak .bit albo ps7_init.tcl -- uruchom build.tcl"
}

set CTRL     0x40000000
set COUNT    0x40000004
set STATUS   0x40000008
set ID       0x4000000C
set BRAM_IN  0x40002000
set BRAM_OUT 0x40004000
set N        512

connect
targets -set -filter {name =~ "ARM*#0"}
stop
fpga -file $bit
source $hw/ps7_init.tcl
ps7_init
ps7_post_config

set id [mrd -force -value $ID]
puts [format "ID     = 0x%08X" $id]
if {$id != 0xCAFE000A} { error "zle ID -- bitstream nie wgrany?" }

mwr -force $COUNT $N
mwr -force $CTRL 1
after 50
set st [mrd -force -value $STATUS]
puts [format "STATUS = 0x%08X (done=%d out_count=%d)" $st [expr {($st >> 1) & 1}] [expr {($st >> 4) & 0x1FFF}]]

mrd -force -bin -file $out/fft_in.bin  $BRAM_IN  [expr {$N / 2}]
mrd -force -bin -file $out/fft_out.bin $BRAM_OUT $N
puts "zapisano $out/fft_in.bin, $out/fft_out.bin"
