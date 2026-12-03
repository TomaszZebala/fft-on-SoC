# sourceme.sh -- srodowisko projektu ZAMPF_fft.
#
#   source sourceme.sh              # zmienne projektu + Vivado/Vitis (domyslnie)
#   source sourceme.sh petalinux    # zmienne projektu + PetaLinux
#   source sourceme.sh all          # wszystko
#   source sourceme.sh none         # tylko zmienne projektu
#
# Sciezki narzedzi mozna nadpisac zmiennymi srodowiskowymi albo w pliku
# sourceme.local.sh (nie trafia do gita), np.:
#   XILINX_ROOT=/opt/Xilinx/2025.2
#   PETALINUX_ROOT=/opt/petalinux/2025.2
#   ZAMPF_SD=/media/$USER/BOOT
#
# PetaLinux podmienia python3 w PATH na wlasny (bez numpy/pytest), dlatego domyslnie
# nie jest ladowany razem z Vivado. Do testow modelu najlepiej osobny terminal.
#
# Wymaga bash (BASH_SOURCE).

if [ -z "${BASH_VERSION:-}" ]; then
    echo "sourceme.sh: uzyj bash" >&2
    return 1 2>/dev/null || exit 1
fi
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "uzycie: source ${0##*/} [vivado|petalinux|all|none]" >&2
    exit 1
fi

ZAMPF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export ZAMPF_ROOT

[ -f "$ZAMPF_ROOT/sourceme.local.sh" ] && . "$ZAMPF_ROOT/sourceme.local.sh"

# ---------------------------------------------------------------- narzedzia
: "${ZAMPF_TOOLS_VER:=2025.2}"
: "${XILINX_ROOT:=/tools/Xilinx/$ZAMPF_TOOLS_VER}"
: "${PETALINUX_ROOT:=$HOME/petalinux/$ZAMPF_TOOLS_VER}"

# ---------------------------------------------------------------- projekt
export ZAMPF_VIVADO_BUILD="${ZAMPF_VIVADO_BUILD:-$ZAMPF_ROOT/Vivado/build}"
export ZAMPF_XSA="${ZAMPF_XSA:-$ZAMPF_VIVADO_BUILD/pynq_ad2_hw_wrapper.xsa}"
export ZAMPF_PLNX="${ZAMPF_PLNX:-$ZAMPF_ROOT/Linux/fft_plnx}"
export ZAMPF_SD="${ZAMPF_SD:-/media/$USER/BOOT}"
export ZAMPF_SERIAL="${ZAMPF_SERIAL:-/dev/ttyUSB1}"
export ZAMPF_JOBS="${ZAMPF_JOBS:-$(nproc 2>/dev/null || echo 4)}"

_zampf_src() {   # _zampf_src <nazwa> <plik>
    local name="$1" file="$2"
    # settings.sh PetaLinuxa traktuje $1 jako katalog instalacji -> source bez argumentow
    shift 2
    if [ -f "$file" ]; then
        # settings*.sh potrafia zwrocic != 0 przy ostrzezeniach -- nie przerywamy
        . "$file" >/dev/null || true
        echo "  $name: $file"
    else
        echo "  $name: BRAK $file (ustaw sciezke w sourceme.local.sh)" >&2
    fi
}

echo "ZAMPF_ROOT = $ZAMPF_ROOT"
case "${1:-vivado}" in
    vivado)    _zampf_src Vivado "$XILINX_ROOT/Vivado/settings64.sh" ;;
    petalinux) _zampf_src PetaLinux "$PETALINUX_ROOT/settings.sh" ;;
    all)       _zampf_src Vivado "$XILINX_ROOT/Vivado/settings64.sh"
               _zampf_src PetaLinux "$PETALINUX_ROOT/settings.sh" ;;
    none)      ;;
    *)         echo "nieznany tryb: $1 (vivado|petalinux|all|none)" >&2 ;;
esac
unset -f _zampf_src

# ---------------------------------------------------------------- skroty
# Vivado: odtworzenie projektu / build + XSA / otwarcie GUI
zampf-hw-create() { (cd "$ZAMPF_ROOT" && vivado -mode batch -nojournal -nolog -source Vivado/scripts/create_project.tcl); }
zampf-hw-build()  { (cd "$ZAMPF_ROOT" && vivado -mode batch -nojournal -nolog -source Vivado/scripts/build.tcl); }
zampf-hw-gui()    { vivado "$ZAMPF_VIVADO_BUILD/pynq_ad2/pynq_ad2.xpr" & }
# Symulacje i model
zampf-sim()       { "$ZAMPF_ROOT/RTL/scripts/run_sim.sh" "${@:-all}"; }
# PetaLinux / karta SD
zampf-linux()     { "$ZAMPF_ROOT/Linux/build.sh" "$@"; }
zampf-sd()        { "$ZAMPF_ROOT/Linux/deploy_sd.sh" "$@"; }
zampf-console()   { picocom -b 115200 "$ZAMPF_SERIAL"; }
