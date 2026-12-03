"""
gen_vectors.py -- wektory dla tb_fft_v1 + ROM twiddli.

  python3 gen_vectors.py [--log2n 9] [--shift 4] [--out vectors] [--seed 1]

Pliki w --out:
  twiddle_N{N}.mem   ROM twiddli
  <nazwa>_in.mem     probki wejsciowe wszystkich ramek po kolei (16 bit/linia)
  <nazwa>_out.mem    oczekiwane wyjscie, 2N slow na ramke (re, im, re, im, ...)
  manifest.txt       "<nazwa> <probek_na_ramke> <ramek>"
"""
import argparse
import math
import os
import random

from fft_model import fft_fixed, write_twiddle_mem


def tone(n, k, amp, phase=0.0):
    return [int(round(amp * math.cos(2 * math.pi * k * i / n + phase))) for i in range(n)]


def build_vectors(log2n, seed):
    n = 1 << log2n
    rng = random.Random(seed)
    k1 = 26 * n // 512
    k2 = 62 * n // 512
    k3 = 104 * n // 512
    three = [a + b + c for a, b, c in zip(tone(n, k1, 682), tone(n, k2, 682), tone(n, k3, 682))]
    v = {
        "impulse0": [[2047] + [0] * (n - 1)],
        "impulse1": [[0, 2047] + [0] * (n - 2)],
        "dc_full":  [[2047] * n],
        "neg_full": [[-2048] * n],
        "nyquist":  [[2047 if i % 2 == 0 else -2047 for i in range(n)]],
        "tone26":   [tone(n, k1, 2047)],
        "tones3":   [three],
        "ramp":     [list(range(n))],
        # krotsza ramka (zero-padding) i dluzsza (odrzucenie nadmiaru)
        "zeropad":  [[rng.randint(-2048, 2047) for _ in range(300 * n // 512)]],
        "drain":    [[rng.randint(-2048, 2047) for _ in range(600 * n // 512)]],
        "noise":    [[rng.randint(-2048, 2047) for _ in range(n)] for _ in range(100)],
        # probki spoza int12 (saturacja na wejsciu)
        "insat":    [[rng.choice([-32768, 32767, -2049, 2048, 30000, -30000]) for _ in range(n)]],
    }
    return v


def write_mem16(path, words):
    with open(path, "w") as f:
        for w in words:
            f.write(f"{w & 0xFFFF:04x}\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--log2n", type=int, default=9)
    ap.add_argument("--shift", type=int, default=4)
    ap.add_argument("--out", default="vectors")
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()

    os.makedirs(a.out, exist_ok=True)
    n = 1 << a.log2n
    write_twiddle_mem(os.path.join(a.out, f"twiddle_N{n}.mem"), a.log2n)

    with open(os.path.join(a.out, "manifest.txt"), "w") as man:
        for name, frames in build_vectors(a.log2n, a.seed).items():
            ins = []
            outs = []
            for fr in frames:
                ins += fr
                outs += fft_fixed(fr, a.log2n, a.shift)
            write_mem16(os.path.join(a.out, f"{name}_in.mem"), ins)
            write_mem16(os.path.join(a.out, f"{name}_out.mem"), outs)
            man.write(f"{name} {len(frames[0])} {len(frames)}\n")
    print(f"N={n} SHIFT={a.shift} -> {a.out}/")


if __name__ == "__main__":
    main()
