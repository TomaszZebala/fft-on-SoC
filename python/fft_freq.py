#!/usr/bin/env python3
"""Wyznacza czestotliwosc sygnalu z wyniku sprzetowego FFT (fft_v1, N=512).

Uzycie:
    python3 fft_freq.py [fft_out.bin] [fft_in.bin] [--fs HZ]

fft_out.bin : zrzut BRAM_OUT (mrd -bin ... 0x40004000 512), slowo 32b = {im[31:16], re[15:0]}
fft_in.bin  : opcjonalnie zrzut BRAM_IN, do porownania z numpy
fs          : domyslnie C_SAMPLING_RATE z XADC (pynq_ad2_hw.hwh)
"""
import argparse
import numpy as np

N = 512
SHIFT = 4
FS_DEFAULT = 98619.32938856016  # XADC: DCLK 100 MHz, C_SAMPLING_RATE z hwh


def load_spectrum(path):
    z = np.fromfile(path, dtype="<i2")[: 2 * N].astype(float)
    return z[0::2] + 1j * z[1::2]


def peak_freq(X, fs):
    """Pik w polowie widma (bez DC) + interpolacja dla okna prostokatnego."""
    mag = np.abs(X[: N // 2])
    k = int(np.argmax(mag[1:]) + 1)
    # sasiad o wiekszej amplitudzie -> przesuniecie ulamkowe (okno prostokatne)
    if 1 <= k < N // 2 - 1:
        if mag[k + 1] >= mag[k - 1]:
            d = mag[k + 1] / (mag[k] + mag[k + 1])
        else:
            d = -mag[k - 1] / (mag[k] + mag[k - 1])
    else:
        d = 0.0
    return k, d, mag


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out", nargs="?", default="/tmp/fft_out.bin")
    ap.add_argument("inp", nargs="?", default=None)
    ap.add_argument("--fs", type=float, default=FS_DEFAULT)
    a = ap.parse_args()

    X = load_spectrum(a.out)
    k, d, mag = peak_freq(X, a.fs)
    df = a.fs / N
    # amplituda sinusa: |X[k]| * 2^SHIFT * 2 / N (okno prostokatne, z korekta przeciekania)
    corr = np.pi * d / np.sin(np.pi * d) if d else 1.0  # strata scallopingu
    amp = mag[k] * (1 << SHIFT) * 2 / N * corr

    print(f"fs            = {a.fs:.2f} Hz,  rozdzielczosc = {df:.2f} Hz/bin")
    print(f"pik           = bin {k}  (|X| = {mag[k]:.0f})")
    print(f"f (bin)       = {k * df:.1f} Hz   (+/- {df / 2:.1f} Hz)")
    print(f"f (interp.)   = {(k + d) * df:.1f} Hz   (k = {k + d:.3f})")
    print(f"DC            = {X[0].real * (1 << SHIFT) / N:.1f} LSB")
    print(f"amplituda ~   = {amp:.0f} LSB")

    if a.inp:
        x = np.fromfile(a.inp, dtype="<i2")[:N].astype(float)
        R = np.fft.fft(x) / (1 << SHIFT)
        e = np.abs(X - R)
        print(f"vs numpy      : max blad {e.max():.2f} LSB, sredni {e.mean():.2f} LSB")


if __name__ == "__main__":
    main()
