# FFT w PL na Zynq-7000 (PYNQ-Z2)

Sprzętowa FFT 512-punktowa napisana od zera w Verilogu i zweryfikowana co do bitu względem modelu w Pythonie. Blok jest wpięty w tor akwizycji z XADC na PYNQ-Z2 i obsługiwany przez aplikację w C pod PetaLinuxem, która mierzy częstotliwość sygnału z generatora (Analog Discovery 2).

```
VP/VN ─► XADC ─► capture (BRAM_IN) ─► fft_v1 ─► write_fsm (BRAM_OUT) ─► AXI-Lite ─► ARM / Linux: fftfreq
```

| | |
|---|---|
| FFT | radix-2 DIT, iteracyjna, 1 motylek, N = 512 (też 256), int12 → int16, ping-pong BRAM |
| Zasoby `fft_v1` | 486 LUT, 408 FF, 3.5 BRAM, 4 DSP, WNS +1.785 ns @ 100 MHz |
| Czas FFT w PL | ~24 µs (9 etapów), ~44 µs z wczytaniem i wysłaniem wyniku |
| Weryfikacja | model bit-exact, 111 ramek + restarty zgodne co do bitu, SNR modelu vs numpy 77 dB |
| Na płytce | sprzęt vs numpy: max 1.05 LSB, dokładność częstotliwości ~1 Hz przy 192.6 Hz/bin |

Pełny opis projektu, od architektury po testy w Linuxie (baza pod sprawozdanie): **[docs/PROCES_PROJEKTU.md](docs/PROCES_PROJEKTU.md)**.

## Struktura

```
sourceme.sh              środowisko (Vivado / PetaLinux, ścieżki projektu, skróty)
python/
  fft_model.py           model bit-exact (wzorzec dla RTL, źródło ROM twiddli)
  test_model.py          testy modelu (pytest, porównanie z numpy.fft)
  gen_*vectors.py        wektory dla testbenchy
  fft_freq.py            częstotliwość ze zrzutu BRAM_OUT (XSDB)
RTL/
  design/                fft_v1 + loader, agu, twiddle_rom, bfly, ram_tdp, unloader
  verif/                 tb_fft_v1, tb_fft_bfly, tb_fft_agu
  scripts/run_sim.sh     wektory z modelu + symulacja (xsim / Icarus)
Vivado/
  src/                   tor systemowy: XADC→AXIS, capture/replay, BRAM-y, rejestry, write_fsm
  sim/                   testbench toru XADC
  bd/pynq_ad2_hw.tcl     block design (eksport write_bd_tcl)
  scripts/               create_project.tcl, build.tcl, xsdb_test.tcl
app/fftfreq/             aplikacja C: sterowanie, odczyt widma, piki, FFT SW dla porównania
Linux/
  fft_plnx/              projekt PetaLinux 2025.2 (project-spec)
  build.sh               import XSA + build + BOOT.BIN
  deploy_sd.sh           kopiowanie na kartę SD
docs/PROCES_PROJEKTU.md  dokumentacja projektu
```

Generowane i ignorowane przez git: `RTL/work/`, `Vivado/build/`, wszystko z buildu PetaLinuxa.

## Wymagania

- Vivado **2025.2** (z Vitis, jeśli potrzebny jest `xsdb`) oraz pliki płytki PYNQ-Z2 z Vivado Store
- PetaLinux **2025.2**, w tej samej wersji co Vivado
- Python 3 z `numpy` i `pytest`
- opcjonalnie Icarus Verilog ≥ 11

Domyślne ścieżki to `/tools/Xilinx/2025.2` i `~/petalinux/2025.2`. Inne ustawia się w pliku `sourceme.local.sh` (nie trafia do gita):
```bash
XILINX_ROOT=/opt/Xilinx/2025.2
PETALINUX_ROOT=/opt/petalinux/2025.2
ZAMPF_SD=/media/$USER/BOOT        # punkt montowania karty SD
ZAMPF_SERIAL=/dev/ttyUSB1         # konsola PYNQ-Z2
```

## Od zera do działającej płytki

```bash
git clone <repo> ZAMPF_fft && cd ZAMPF_fft
```

**1. Model i symulacje**
```bash
cd python && python3 -m pytest -q && cd ..
RTL/scripts/run_sim.sh all iverilog          # albo: source sourceme.sh && zampf-sim all
```

**2. Sprzęt: projekt Vivado, bitstream, XSA**
```bash
source sourceme.sh                           # Vivado
zampf-hw-create                              # -> Vivado/build/pynq_ad2/pynq_ad2.xpr
zampf-hw-build                               # -> Vivado/build/pynq_ad2_hw_wrapper.xsa (+ hw/)
zampf-hw-gui                                 # opcjonalnie: projekt w GUI
```
`build.tcl` kończy się błędem, jeśli ROM twiddli nie został wczytany (Synth 8-4445). Opis problemu jest w dokumentacji, rozdz. 5.5.

**3. (opcjonalnie) Test bez Linuxa, przez JTAG**
```bash
xsdb Vivado/scripts/xsdb_test.tcl            # zworka JP1 = JTAG; zrzut do /tmp
python3 python/fft_freq.py /tmp/fft_out.bin /tmp/fft_in.bin
```

**4. PetaLinux** (najlepiej w osobnym terminalu, bo PetaLinux podmienia `python3`)
```bash
source sourceme.sh petalinux
zampf-linux                                  # import XSA (przy pierwszym razie) + build + BOOT.BIN
zampf-sd -u                                  # BOOT.BIN, image.ub, boot.scr na kartę + umount
```
Pierwszy build trwa ponad godzinę i zajmuje ~20 GB w `Linux/fft_plnx/build`.

**5. Płytka** (JP1 = SD)
```bash
zampf-console                                # picocom 115200; login: petalinux (hasło przy 1. logowaniu)
sudo fftfreq                                 # jedna ramka, top 5 pików
sudo fftfreq -q -l 0                         # ciągły pomiar częstotliwości
sudo fftfreq -s                              # porównanie z FFT na ARM + czasy
```

## Mapa rejestrów (AXI-Lite, GP0)

| adres | blok | zawartość |
|---|---|---|
| `0x4000_0000` | ctrl | `+0x00` CTRL ([0] START, [1] TEST, [2] ABORT), `+0x04` COUNT, `+0x08` STATUS ([0] running, [1] done, [2] overflow, [3] cap_err, [16:4] out_count), `+0x0C` ID = `0xCAFE000A`, `+0x10` DIAG |
| `0x4000_2000` | BRAM_IN | próbki int16, 2 na słowo (młodsza = wcześniejsza) |
| `0x4000_4000` | BRAM_OUT | 1 słowo = 1 bin `{im[31:16], re[15:0]}`, 512 słów |

## Blok FFT w skrócie

- **Wejście:** int16 saturowane do int12 i zapisywane w kolejności bit-reversed. Ramka krótsza niż N jest dopełniana zerami, nadmiar ponad N jest odrzucany.
- **Rdzeń:** jedno zaokrąglenie na motylek (round half to even), twiddle w Q1.17, `W_D = 24` bez saturacji wewnątrz.
- **Motylek:** pipeline 5-taktowy, 4 × DSP48. Dla k = 0 działa bypass, bo +1.0 nie mieści się w Q1.17.
- **Wyjście:** kolejność naturalna, re i im naprzemiennie, `SHIFT = 4`, sat16, obsługa backpressure.

Testy:
- **`tb_fft_v1`:** impulsy, ±max DC, Nyquist, tony, rampa, zero-padding, drain, 100 ramek szumu, saturacja wejścia, `start` w trakcie każdej fazy. Losowe przerwy w `tvalid` i losowy backpressure na `tready`.
- **`tb_fft_bfly`:** ~20 000 motylków.
- **`tb_fft_agu`:** adresy, indeksy twiddli i zawartość ROM.

Wszystko przechodzi na xsim i na Icarusie, dla N = 512 i N = 256.
