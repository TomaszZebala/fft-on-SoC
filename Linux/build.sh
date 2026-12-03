#!/usr/bin/env bash
# build.sh -- build obrazu PetaLinux i BOOT.BIN.
#
#   source sourceme.sh petalinux
#   Linux/build.sh [-x xsa] [-c] [-a]
#     -x  plik XSA (domyslnie $ZAMPF_XSA)
#     -c  wymus import XSA (petalinux-config --get-hw-description)
#     -a  zbuduj tylko aplikacje fftfreq (szybki test kompilacji)
#
# XSA jest importowany automatycznie, gdy projekt nie ma jeszcze hw-description
# (swiezy klon repo) albo gdy XSA jest nowszy niz zaimportowany.
# Wynik: $ZAMPF_PLNX/images/linux/{BOOT.BIN,image.ub,boot.scr}
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
PLNX=${ZAMPF_PLNX:-$HERE/fft_plnx}
XSA=${ZAMPF_XSA:-$ROOT/Vivado/build/pynq_ad2_hw_wrapper.xsa}
FORCE=0
APP_ONLY=0

while getopts "x:cah" o; do
    case $o in
        x) XSA=$(readlink -f "$OPTARG") ;;
        c) FORCE=1 ;;
        a) APP_ONLY=1 ;;
        *) sed -n '2,12p' "$0"; exit 0 ;;
    esac
done

command -v petalinux-build >/dev/null || { echo "brak PetaLinuxa w PATH: source sourceme.sh petalinux" >&2; exit 1; }

cd "$PLNX"
HWD=project-spec/hw-description/system.xsa
if [ $FORCE = 1 ] || [ ! -f $HWD ] || [ "$XSA" -nt $HWD ]; then
    [ -f "$XSA" ] || { echo "brak XSA: $XSA (zbuduj Vivado/scripts/build.tcl)" >&2; exit 1; }
    echo ">>> import XSA: $XSA"
    petalinux-config --get-hw-description="$XSA" --silentconfig
fi

if [ $APP_ONLY = 1 ]; then
    petalinux-build -c fftfreq
    exit 0
fi

petalinux-build
cd images/linux
petalinux-package boot --fsbl zynq_fsbl.elf --fpga system.bit --u-boot --force
ls -l BOOT.BIN image.ub boot.scr
