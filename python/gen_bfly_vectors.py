"""
gen_bfly_vectors.py -- wektory dla tb_fft_bfly (wynik z fft_model.bfly()).

  python3 gen_bfly_vectors.py [--n 20000] [--seed 1] [--out bfly_vectors.mem]

Linia (hex): a_re a_im b_re b_im w_re w_im byp x0_re x0_im x1_re x1_im

Operandy ograniczone do |re|, |im| <= 3*2^20, wtedy |a| + sqrt(2)|b| < 2^23
i wynik miesci sie w W_D = 24 bitach.
"""
import argparse
import os
import random

from fft_model import W_D, W_TW, bfly, twiddles

LIM = 3 << 20


def h(v, bits):
    return f"{v & ((1 << bits) - 1):0{(bits + 3) // 4}x}"


def line(a, b, w, byp):
    x0, x1 = bfly(a, b, 0 if byp else 1, [(0, 0), w])
    f = [h(a[0], W_D), h(a[1], W_D), h(b[0], W_D), h(b[1], W_D),
         h(w[0], W_TW), h(w[1], W_TW), str(int(byp)),
         h(x0[0], W_D), h(x0[1], W_D), h(x1[0], W_D), h(x1[1], W_D)]
    return " ".join(f)


def directed():
    out = []
    zero = (0, 0)
    # remisy przy zaokraglaniu: W = +-0.5, +-0.5j i nieparzyste b
    for w in [(1 << 16, 0), (0, 1 << 16), (-(1 << 16), 0), (0, -(1 << 16))]:
        for v in [1, -1, 3, -3, 5, -5, 2, -2, 0, LIM - 1, -LIM + 1]:
            out.append((zero, (v, 0), w, False))
            out.append((zero, (0, v), w, False))
            out.append(((7, -7), (v, -v), w, False))
    # charakterystyczne twiddle i duze wartosci
    tw = twiddles(9)
    for w in [tw[0], tw[128], tw[64], tw[192], tw[1], tw[255]]:
        for a, b in [((LIM, -LIM), (LIM, LIM)), ((-LIM, LIM), (-LIM, -LIM)),
                     ((0, 0), (LIM, -LIM)), ((1, -1), (-1, 1))]:
            out.append((a, b, w, False))
    # bypass
    for a, b in [((LIM, -LIM), (LIM, -LIM)), ((-LIM, 0), (0, -LIM)), ((5, 6), (-7, 8))]:
        out.append((a, b, tw[0], True))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, default=20000)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", default="bfly_vectors.mem")
    a = ap.parse_args()

    rng = random.Random(a.seed)
    tw = twiddles(9)
    cases = directed()
    for _ in range(a.n):
        byp = rng.random() < 1 / 16
        k = 0 if byp else rng.randint(1, 255)
        av = (rng.randint(-LIM, LIM), rng.randint(-LIM, LIM))
        bv = (rng.randint(-LIM, LIM), rng.randint(-LIM, LIM))
        cases.append((av, bv, tw[k], byp))

    os.makedirs(os.path.dirname(a.out) or ".", exist_ok=True)
    with open(a.out, "w") as f:
        for c in cases:
            f.write(line(*c) + "\n")
    print(f"{len(cases)} wektorow -> {a.out}")


if __name__ == "__main__":
    main()
