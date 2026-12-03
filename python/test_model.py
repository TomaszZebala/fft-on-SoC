"""
test_model.py -- sprawdzenie samego modelu (python3 -m pytest -q).

Model sluzy jako wzorzec dla RTL, wiec tu sprawdzam, ze faktycznie liczy FFT
(znane widma + porownanie z numpy) i ze zaokraglanie / ramkowanie dziala jak trzeba.
"""
import math
import random

import numpy as np
import pytest

from fft_model import fft_fixed, fft_raw, round_conv

LOG2NS = (8, 9)


@pytest.mark.parametrize("p,f,exp", [
    (0b1000, 4, 0),     # 0.5  -> 0
    (0b11000, 4, 2),    # 1.5  -> 2
    (0b101000, 4, 2),   # 2.5  -> 2
    (-0b1000, 4, 0),    # -0.5 -> 0
    (-0b11000, 4, -2),  # -1.5 -> -2
    (0b1001, 4, 1),     # 0.5625 -> 1
    (-0b1001, 4, -1),
])
def test_round_conv(p, f, exp):
    assert round_conv(p, f) == exp


@pytest.mark.parametrize("log2n", LOG2NS)
def test_known_spectra(log2n):
    n = 1 << log2n
    # impuls w 0 -> plaskie widmo
    assert fft_raw([2047] + [0] * (n - 1), log2n) == [(2047, 0)] * n
    # stala -> wszystko w binie 0 (najwiekszy przyrost bitow)
    X = fft_raw([-2048] * n, log2n)
    assert X[0] == (-2048 * n, 0)
    assert all(v == (0, 0) for v in X[1:])


@pytest.mark.parametrize("log2n", LOG2NS)
def test_zeropad_and_drain(log2n):
    n = 1 << log2n
    rng = random.Random(7)
    s = [rng.randint(-2048, 2047) for _ in range(2 * n)]
    short = s[: n // 2]
    assert fft_fixed(short, log2n) == fft_fixed(short + [0] * (n - n // 2), log2n)
    assert fft_fixed(s, log2n) == fft_fixed(s[:n], log2n)


@pytest.mark.parametrize("log2n", LOG2NS)
def test_vs_numpy(log2n):
    """Blad wzgledem numpy.fft (surowe X przed SHIFT, w LSB):
    max <= sqrt(N), RMS <= sqrt(N)/4, SNR >= 72 dB."""
    n = 1 << log2n
    rng = random.Random(2)
    errs = []
    refs = []
    for _ in range(200):
        x = [rng.randint(-2048, 2047) for _ in range(n)]
        R = np.fft.fft(x)
        X = np.array([complex(r, i) for r, i in fft_raw(x, log2n)])
        errs.append(X - R)
        refs.append(R)
    e = np.concatenate(errs)
    r = np.concatenate(refs)
    max_c = max(np.max(np.abs(e.real)), np.max(np.abs(e.imag)))
    rms = np.sqrt(np.mean(np.abs(e) ** 2))
    snr = 10 * np.log10(np.mean(np.abs(r) ** 2) / np.mean(np.abs(e) ** 2))
    print(f"\nN={n}: max|err|={max_c:.2f} LSB, rms={rms:.2f} LSB, SNR={snr:.1f} dB")
    assert max_c <= math.sqrt(n)
    assert rms <= math.sqrt(n) / 4
    assert snr >= 72
