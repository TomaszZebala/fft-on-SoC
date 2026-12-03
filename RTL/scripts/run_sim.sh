#!/usr/bin/env bash
# run_sim.sh -- generuje wektory z modelu i uruchamia testbench.
#   ./run_sim.sh <test> [xsim|iverilog] [opcje]
#     v1   [LOG2N=9] [GAP%=20] [RGAP%=30]   cale FFT (tb_fft_v1)
#     bfly [GAP%=25]                        motylek (tb_fft_bfly)
#     agu  [LOG2N=9]                        AGU + ROM twiddli (tb_fft_agu)
#     all  [LOG2N=9]                        bfly + agu + v1
# Wyniki w RTL/work/<test>.
set -euo pipefail
TEST=${1:?uzycie: $0 <v1|bfly|agu|all> [xsim|iverilog] [opcje]}
SIM=${2:-xsim}
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
DESIGN=$ROOT/design
VERIF=$ROOT/verif
MODEL_DIR=$(cd "$ROOT/../python" && pwd)

if [ "$TEST" = all ]; then
    LOG2N=${3:-9}
    for t in bfly agu v1; do
        echo "================ $t ================"
        if [ $t = bfly ]; then
            "$0" bfly "$SIM"
        else
            "$0" $t "$SIM" "$LOG2N"
        fi
    done
    exit 0
fi

WORK=$ROOT/work/$TEST
mkdir -p "$WORK"
py() { PYTHONPATH="$MODEL_DIR" python3 "$@"; }

PARAMS=()
PLUS=()
case $TEST in
  bfly)
    GAP=${3:-25}
    SRCS=("$DESIGN/fft_bfly.v")
    TOP=tb_fft_bfly
    py "$MODEL_DIR/gen_bfly_vectors.py" --out "$WORK/bfly_vectors.mem"
    PLUS=("VEC=$WORK/bfly_vectors.mem" "GAP=$GAP")
    ;;
  agu)
    LOG2N=${3:-9}
    SRCS=("$DESIGN/fft_agu.v" "$DESIGN/fft_twiddle_rom.v")
    TOP=tb_fft_agu
    py "$MODEL_DIR/gen_agu_vectors.py" --log2n "$LOG2N" --out "$WORK"
    PARAMS=("LOG2N=$LOG2N")
    ;;
  v1)
    LOG2N=${3:-9}
    GAP=${4:-20}
    RGAP=${5:-30}
    SRCS=("$DESIGN/fft_ram_tdp.v"
          "$DESIGN/fft_bfly.v"
          "$DESIGN/fft_agu.v"
          "$DESIGN/fft_twiddle_rom.v"
          "$DESIGN/fft_loader.v"
          "$DESIGN/fft_unloader.v"
          "$DESIGN/fft_v1.v")
    TOP=tb_fft_v1
    py "$MODEL_DIR/gen_vectors.py" --log2n "$LOG2N" --out "$WORK"
    PARAMS=("LOG2N=$LOG2N")
    PLUS=("GAP=$GAP" "RGAP=$RGAP")
    ;;
  *) echo "Nieznany test: $TEST"; exit 1 ;;
esac

cd "$WORK"     # pliki .mem czytane wzgledem katalogu uruchomienia
case $SIM in
  xsim)
    xvlog "${SRCS[@]}"
    xvlog -sv "$VERIF/$TOP.sv"
    GEN=()
    for p in "${PARAMS[@]}"; do GEN+=(--generic_top "$p"); done
    xelab -debug typical "${GEN[@]}" "$TOP" -s "$TOP"
    ARGS=()
    for p in "${PLUS[@]}"; do ARGS+=(-testplusarg "$p"); done
    xsim "$TOP" -R "${ARGS[@]}"
    ;;
  iverilog)
    GEN=()
    for p in "${PARAMS[@]}"; do GEN+=(-P "$TOP.$p"); done
    iverilog -g2012 "${GEN[@]}" -o "$TOP" "${SRCS[@]}" "$VERIF/$TOP.sv"
    ARGS=()
    for p in "${PLUS[@]}"; do ARGS+=("+$p"); done
    vvp -n "$TOP" "${ARGS[@]}"
    ;;
  *) echo "Nieznany symulator: $SIM"; exit 1 ;;
esac
