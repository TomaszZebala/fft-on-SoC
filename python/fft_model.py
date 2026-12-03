"""
fft_model.py -- bit-exact model FFT (to samo co RTL, tylko w Pythonie).

Same operacje na int, wiec wynik ma sie zgadzac z RTL co do bitu.
  load_frame()   wejscie (saturacja, zero-padding / odrzucanie nadmiaru)
  bfly()         motylek
  agu_stage()    kolejnosc motylkow w etapie (jak w fft_agu.v)
  fft_raw()      cale FFT przed SHIFT
  pack_output()  wyjscie (SHIFT, saturacja do int16)
  fft_fixed()    wszystko razem
"""
import math

W_IN  = 12      # efektywna szerokosc probki (int12)
W_D   = 24      # szerokosc re/im w RAM i motylku
W_TW  = 18      # twiddle Q1.17
FRAC  = W_TW - 1
W_OUT = 16


def sat(v, bits):
    lo = -(1 << (bits - 1))
    hi = (1 << (bits - 1)) - 1
    return lo if v < lo else hi if v > hi else v


def fits(v, bits):
    return -(1 << (bits - 1)) <= v <= (1 << (bits - 1)) - 1


def round_conv(p, f):
    """Zaokraglenie do parzystej (round half to even), f bitow ulamkowych."""
    if f == 0:
        return p
    q = p >> f
    r = p & ((1 << f) - 1)
    half = 1 << (f - 1)
    if r > half:
        return q + 1
    if r == half:
        return q + (q & 1)
    return q


def bitrev(n, log2n):
    r = 0
    for _ in range(log2n):
        r = (r << 1) | (n & 1)
        n >>= 1
    return r


# ---------------------------------------------------------------- twiddle
def _q(x):
    """double -> Q1.17, zaokraglenie od zera, z saturacja."""
    v = int(math.floor(abs(x) * (1 << FRAC) + 0.5))
    v = -v if x < 0 else v
    return sat(v, W_TW)


def twiddles(log2n):
    """W^k = cos(2pi k/N) - j sin(2pi k/N), k = 0..N/2-1, jako (re, im)."""
    n = 1 << log2n
    return [(_q(math.cos(2 * math.pi * k / n)), _q(-math.sin(2 * math.pi * k / n)))
            for k in range(n // 2)]


def write_twiddle_mem(path, log2n):
    """Plik dla $readmemh, linia = {re[17:0], im[17:0]}."""
    m = (1 << W_TW) - 1
    with open(path, "w") as f:
        for re, im in twiddles(log2n):
            f.write(f"{((re & m) << W_TW) | (im & m):09x}\n")


# ---------------------------------------------------------------- wejscie
def load_frame(stream, log2n):
    """Probki jednej ramki (int16) -> x[0..N-1].
    Mniej niz N -> dopelnienie zerami, wiecej -> nadmiar odrzucony. Saturacja do int12."""
    n = 1 << log2n
    x = [sat(int(s), W_IN) for s in stream[:n]]
    return x + [0] * (n - len(x))


# ---------------------------------------------------------------- motylek
def bfly(a, b, k, tw):
    """t = round(W^k * b), x0 = a + t, x1 = a - t. Dla k = 0 bypass (t = b)."""
    ar, ai = a
    br, bi = b
    if k == 0:
        tr, ti = br, bi
    else:
        wr, wi = tw[k]
        tr = round_conv(br * wr - bi * wi, FRAC)
        ti = round_conv(br * wi + bi * wr, FRAC)
    return (ar + tr, ai + ti), (ar - tr, ai - ti)


# ---------------------------------------------------------------- AGU
def agu_stage(s, log2n):
    """Motylki etapu s (1..LOG2N) w kolejnosci z fft_agu.v -> (top, bot, k)."""
    span = 1 << (s - 1)
    for b in range(1 << (log2n - 1)):
        j = b & (span - 1)
        top = ((b >> (s - 1)) << s) | j
        yield top, top + span, j << (log2n - s)


# ---------------------------------------------------------------- FFT
def fft_raw(x, log2n):
    """x: N probek (po load_frame) -> X[0..N-1] jako (re, im), przed SHIFT."""
    n = 1 << log2n
    assert len(x) == n
    tw = twiddles(log2n)

    buf = [(0, 0)] * n
    for i, v in enumerate(x):
        buf[bitrev(i, log2n)] = (v, 0)

    for s in range(1, log2n + 1):
        dst = [None] * n
        for top, bot, k in agu_stage(s, log2n):
            dst[top], dst[bot] = bfly(buf[top], buf[bot], k, tw)
        for idx, (re, im) in enumerate(dst):
            assert fits(re, W_D) and fits(im, W_D), \
                f"overflow W_D={W_D}: etap {s}, idx {idx}, ({re}, {im})"
        buf = dst
    return buf


# ---------------------------------------------------------------- wyjscie
def pack_output(X, shift):
    """2N slow int16: [re0, im0, re1, im1, ...]."""
    out = []
    for re, im in X:
        out.append(sat(round_conv(re, shift), W_OUT))
        out.append(sat(round_conv(im, shift), W_OUT))
    return out


def fft_fixed(stream, log2n=9, shift=4):
    """Caly blok: probki jednej ramki -> 2N slow wyjsciowych."""
    return pack_output(fft_raw(load_frame(stream, log2n), log2n), shift)
