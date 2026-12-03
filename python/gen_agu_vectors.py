"""
gen_agu_vectors.py -- oczekiwana sekwencja AGU + ROM dla tb_fft_agu.

  python3 gen_agu_vectors.py [--log2n 9] [--out .]

Pliki w --out:
  twiddle_N{N}.mem   ROM twiddli
  agu_N{N}.mem       linia (hex): s top bot k byp last w_re w_im, LOG2N * N/2 linii
"""
import argparse
import os

from fft_model import W_TW, agu_stage, twiddles, write_twiddle_mem


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--log2n", type=int, default=9)
    ap.add_argument("--out", default=".")
    a = ap.parse_args()

    n = 1 << a.log2n
    os.makedirs(a.out, exist_ok=True)
    write_twiddle_mem(os.path.join(a.out, f"twiddle_N{n}.mem"), a.log2n)
    tw = twiddles(a.log2n)
    m = (1 << W_TW) - 1
    path = os.path.join(a.out, f"agu_N{n}.mem")
    with open(path, "w") as f:
        for s in range(1, a.log2n + 1):
            seq = list(agu_stage(s, a.log2n))
            for i, (top, bot, k) in enumerate(seq):
                last = int(i == len(seq) - 1)
                f.write(f"{s:x} {top:x} {bot:x} {k:x} {int(k == 0)} {last} "
                        f"{tw[k][0] & m:05x} {tw[k][1] & m:05x}\n")
    print(f"N={n}: {a.log2n * n // 2} motylkow -> {path}")


if __name__ == "__main__":
    main()
