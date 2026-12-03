# Sprzętowa FFT na Zynq-7000 (PYNQ-Z2): od RTL do aplikacji w PetaLinuxie

Dokument opisuje cały projekt: architekturę bloku FFT w Verilogu, weryfikację względem modelu bit-exact, integrację z torem akwizycji XADC w Vivado, pierwsze uruchomienie przez XSDB, aplikację w C, obraz PetaLinux i testy na płytce z sygnałem z Analog Discovery 2. Na końcu jest porównanie FFT liczonej w PL z FFT liczoną programowo na ARM.

---

## 1. Cel i założenia

**Cel:** zaprojektować własny blok FFT w RTL, wpiąć go w gotowy tor akwizycji (XADC → BRAM → „blok studenta” → BRAM) na PYNQ-Z2 i zbudować system Linux z aplikacją, która:
1. uruchamia akwizycję i FFT w PL,
2. odczytuje widmo,
3. wyznacza częstotliwość (i amplitudę) sygnału z generatora.

**Platforma i narzędzia**

| element | wersja / parametr |
|---|---|
| Płytka | PYNQ-Z2, Zynq-7000 **xc7z020** (2× Cortex-A9 @ 650 MHz + PL) |
| Generator | Digilent Analog Discovery 2 (WaveForms), sygnał na wejście VP/VN XADC |
| Vivado | 2025.2 |
| PetaLinux | 2025.2, czyli ta sama wersja co Vivado (2022.1 została odinstalowana) |
| Symulacja | xsim (Vivado 2025.2) oraz Icarus Verilog |
| Model / analiza | Python 3, numpy, pytest |
| Host | Ubuntu 22.04.5 |

**Interfejs „bloku studenta”** (`Vivado/src/student_block.v`, ID otoczki `0xCAFE000A`) jest narzucony i nie wolno zmieniać jego portów:
- `clk` 100 MHz, `resetn` synchroniczny, `start` (impuls nowej ramki), `n_samples[12:0]`,
- `s_axis` (16 bit: int12 rozszerzony znakowo, TLAST na ostatniej próbce),
- `m_axis` (słowa 16 bit, TLAST obowiązkowy na ostatnim słowie).

W miejsce passthrough wstawiono `fft_v1`.

---

## 2. Struktura repozytorium

```
ZAMPF_fft/
├── README.md                 strona główna, szybki start
├── sourceme.sh               środowisko: Vivado / PetaLinux, zmienne ZAMPF_*, skróty zampf-*
├── docs/PROCES_PROJEKTU.md   ten dokument
├── python/                   model bit-exact, testy, generatory wektorów, fft_freq.py
├── RTL/
│   ├── design/               fft_v1 i podmoduły (jedyna kopia, używana też przez Vivado)
│   ├── verif/                tb_fft_v1.sv, tb_fft_bfly.sv, tb_fft_agu.sv
│   ├── scripts/run_sim.sh    generacja wektorów + symulacja
│   └── work/                 (generowane) wektory, .mem, pliki symulatora
├── Vivado/
│   ├── src/                  moduły systemowe (XADC, capture/replay, BRAM, ctrl, write_fsm)
│   ├── sim/                  testbench toru XADC
│   ├── bd/pynq_ad2_hw.tcl    block design jako skrypt Tcl
│   ├── scripts/              create_project.tcl, build.tcl, xsdb_test.tcl
│   └── build/                (generowane) projekt .xpr, runy, .xsa
├── app/fftfreq/              aplikacja C (fftfreq.c, Makefile)
└── Linux/
    ├── fft_plnx/             projekt PetaLinux 2025.2 (w gicie tylko project-spec + metadata)
    ├── build.sh              import XSA + petalinux-build + BOOT.BIN
    └── deploy_sd.sh          kopiowanie na kartę SD z weryfikacją md5
```

Sposób, w jaki projekt odtwarza się ze źródeł, opisuje rozdz. 16.

---

## 3. Architektura bloku FFT (`fft_v1`)

### 3.1 Algorytm i parametry

- **Radix-2 DIT (decimation in time), iteracyjny, jeden motylek** współdzielony przez wszystkie etapy.
- **N = 512** (`LOG2N = 9`). Kod jest sparametryzowany i przetestowany też dla N = 256.
- Wejście jest w kolejności **bit-reversed** (przestawiane przy zapisie), a wyjście w **kolejności naturalnej**.
- Dwa bufory **ping-pong A/B**: etapy nieparzyste czytają A i piszą B, parzyste odwrotnie. Przy nieparzystym `LOG2N = 9` wynik końcowy jest w buforze **B** (`FINAL_B = LOG2N % 2`).

| parametr | wartość | znaczenie |
|---|---|---|
| `LOG2N` | 9 | N = 512 |
| `W_IN` | 12 | próbka wejściowa saturowana do int12 |
| `W_D` | 24 | szerokość re/im w RAM i motylku (pełny przyrost bitów) |
| `W_TW` | 18 | twiddle w formacie **Q1.17** |
| `SHIFT` | 4 | skalowanie wyjścia: X / 2⁴, potem saturacja do int16 |
| `MEMFILE` | `twiddle_N512.mem` | zawartość ROM twiddli (generowana przez model) |

### 3.2 Arytmetyka stałoprzecinkowa

- **Przyrost bitów:** wejście int12 (|x| ≤ 2¹¹). Po 9 etapach |X| ≤ N·2¹¹ = 2²⁰, co mieści się w 21 bitach ze znakiem. `W_D = 24` daje zapas, więc **w środku nie ma skalowania ani saturacji**. Model sprawdza to asercją po każdym etapie.
- **Twiddle:** W^k = cos(2πk/N) − j·sin(2πk/N) dla k = 0..N/2−1, kwantyzowane do Q1.17 z zaokrągleniem od zera. Wartość +1.0 nie mieści się w Q1.17, dlatego dla **k = 0 motylek ma bypass** (`byp`): t = b dokładnie.
- **Zaokrąglenie:** jedno zaokrąglenie po sumie iloczynów, **round half to even** (konwergentne), co eliminuje systematyczny bias.
- **Wyjście:** `y = sat16(round_conv(X, SHIFT))`. Dla sinusa o amplitudzie A pik ma |X| ≈ A·N/2 / 16 = 16·A, więc nawet A = 2047 (pełna skala) daje 32 752 i mieści się w int16. Saturacja może wystąpić tylko dla dużej składowej stałej (test `dc_full`).

### 3.3 Schemat blokowy

```
                 ┌──────────────────────────── fft_v1 ─────────────────────────────┐
 s_axis ───────► │ fft_loader ──(bitrev addr)──► bufor A ◄──┐       ┌──► bufor B   │
 (int16,TLAST)   │  sat int12, zero-pad/drain     (TDP BRAM)│       │   (TDP BRAM) │
                 │                                   │ │     │       │     │ │      │
                 │ fft_agu ──top,bot──────────────────┴─┴─────┼───────┼─────┴─┘      │
                 │   │  k                                    │       │             │
                 │   ▼                                       │       │             │
                 │ fft_twiddle_rom ──W──► fft_bfly (5 taktów, 4×DSP) ─x0,x1─┘       │
                 │                        tag={last,top,bot} → adresy zapisu        │
                 │                                                                  │
                 │ FSM: IDLE → LOAD → STAGE(1..9) → UNLOAD → IDLE                   │
                 │                                                                  │
 m_axis ◄─────── │ fft_unloader ◄── bufor wynikowy (B)  : re,im,re,im…, SHIFT, sat16│
                 └──────────────────────────────────────────────────────────────────┘
```

### 3.4 Moduły

| plik | rola | szczegóły |
|---|---|---|
| `fft_v1.v` | top + FSM | `IDLE → LOAD → STAGE s=1..LOG2N → UNLOAD`. Etap kończy się, gdy z motylka wyjdzie wynik z tagiem `last` (opróżnienie pipeline'u). `start` w dowolnym stanie zaczyna nową ramkę (restart). `n_samples` nie jest używane: ramkę wyznacza N próbek + TLAST. |
| `fft_loader.v` | AXI-Stream slave → bufor A | saturacja int16 → int12, im = 0, zapis pod `bitrev(n)`. **ZPAD:** TLAST przed N próbkami, więc reszta jest dopełniana zerami. **DRAIN:** N próbek bez TLAST, więc nadmiar jest odrzucany aż do TLAST. |
| `fft_agu.v` | generator adresów | dla etapu s i motylka b: `top` = b z zerem wstawionym na pozycję s−1, `bot = top + 2^(s−1)`, `k = (b mod 2^(s−1)) << (LOG2N − s)`. 1 motylek/takt, N/2 motylków/etap, latencja 2. |
| `fft_twiddle_rom.v` | ROM W^k | 256 × 36 bit (`{re[17:0], im[17:0]}`), `rom_style = "block"`, `$readmemh(MEMFILE)`, odczyt synchroniczny (latencja 1). |
| `fft_bfly.v` | motylek | pipeline bez stalli, **latencja 5**: S0 rejestry wejść, S1 4 iloczyny 24×18 (4× DSP48E1), S2 suma/różnica (43 bit), S3 zaokrąglenie / bypass, S4 a ± t. Rejestry danych bez resetu, żeby weszły do DSP. Tag (adresy zapisu + `last`) idzie przez pipeline razem z danymi. |
| `fft_ram_tdp.v` | bufor | true dual-port BRAM (szablon z UG901, read-first), 512 × 48 bit. Port 1: top / loader / unloader, port 2: bot. Przy `en = 0` trzyma `dout` (wykorzystuje to unloader). |
| `fft_unloader.v` | bufor → AXI-Stream master | kolejność naturalna, **re przed im**, TLAST na im[N−1], 2 takty/bin przy `tready = 1`, obsługa backpressure bez dodatkowego bufora, `abort` od nowego `start`. |

### 3.5 Budżet taktów (100 MHz)

| faza | takty | czas |
|---|---|---|
| LOAD (replay 512 próbek z BRAM_IN, ~2 takty/próbkę) | ~1 024 | ~10 µs |
| 9 etapów × (256 motylków + ~10 taktów latencji AGU/RAM/bfly/FSM) | ~2 394 | ~24 µs |
| UNLOAD (2 takty/bin × 512) | ~1 024 | ~10 µs |
| **razem po ostatniej próbce z ADC** | **~4 440** | **~44 µs** |

> Uwaga do porównania HW/SW (rozdz. 12): aplikacja wypisuje wartość teoretyczną `HW_FFT_CYCLES = 9·(256+10) + 2·512 = 3418` taktów, czyli ~34 µs. Zakłada ona, że ładowanie idzie równolegle z akwizycją. W tym systemie `xadc_capture_reader` najpierw zapisuje całe okno do BRAM_IN, a dopiero potem odtwarza je do FFT (rozdz. 5.2). Trzeba więc doliczyć ~10 µs replayu i realnie wychodzi ~44 µs. To szacunek z analizy RTL, nie z pomiaru.

### 3.6 Zasoby

Implementacja OOC samego `fft_v1` (xc7z020, 100 MHz, N = 512, wg `README.md`):

| | LUT | FF | BRAM (36k) | DSP | WNS |
|---|---|---|---|---|---|
| `fft_v1` | 486 | 408 | 3.5 | 4 | +1.785 ns |

Cały system po implementacji (`impl_1`, raporty `*_utilization_placed.rpt`, `*_timing_summary_routed.rpt`, `*_power_routed.rpt`):

| LUT | FF | BRAM | DSP | XADC | WNS @ 100 MHz | fmax (szac.) | moc całkowita |
|---|---|---|---|---|---|---|---|
| 1455 (2.7%) | 1616 (1.5%) | 7.5 (5.4%) | 4 (1.8%) | 1 (100%) | **+1.383 ns** | ~115 MHz | 1.42 W |

---

## 4. Weryfikacja

### 4.1 Model bit-exact (`python/fft_model.py`)

Model liczy **dokładnie te same operacje na liczbach całkowitych** co RTL, więc wyniki można porównywać co do bitu:

| funkcja | odpowiednik RTL |
|---|---|
| `load_frame()` | `fft_loader` (saturacja, zero-padding, odrzucanie nadmiaru) |
| `twiddles()`, `write_twiddle_mem()` | zawartość `fft_twiddle_rom` (plik `.mem`) |
| `bfly()` | `fft_bfly` (round half to even, bypass k = 0) |
| `agu_stage()` | `fft_agu` (kolejność motylków) |
| `fft_raw()` | cały rdzeń + asercja braku przepełnienia `W_D` po każdym etapie |
| `pack_output()` | `fft_unloader` (SHIFT, sat16, re/im) |
| `fft_fixed()` | cały blok |

Sam model weryfikowany jest testami `test_model.py` (pytest, 13 testów):
- zaokrąglanie `round_conv` na przypadkach brzegowych (±0.5, ±1.5, 2.5, …),
- znane widma: impuls daje płaskie widmo, stała daje wszystko w binie 0 (największy przyrost bitów),
- zero-padding i drain dają ten sam wynik co jawne dopełnienie / obcięcie,
- **porównanie z `numpy.fft`** na 200 ramkach szumu (surowe X przed SHIFT).

Wynik uruchomienia (2026-11-29):

| N | max \|błąd\| | RMS błędu | SNR |
|---|---|---|---|
| 256 | 9.47 LSB | 2.65 LSB | **77.1 dB** |
| 512 | 14.43 LSB | 3.75 LSB | **77.1 dB** |

Kryteria: max ≤ √N, RMS ≤ √N/4, SNR ≥ 72 dB. Wszystkie spełnione.

### 4.2 Testbenche RTL

Uruchomienie: `RTL/scripts/run_sim.sh all [xsim|iverilog]`. Skrypt generuje wektory i `twiddle_N512.mem` z modelu, kompiluje i odpala symulację.

| testbench | zakres | wynik (Icarus, 2026-11-29) |
|---|---|---|
| `tb_fft_bfly` | ~20 000 losowych motylków + przypadki brzegowe zaokrąglania, losowe przerwy w `in_valid`, kontrola stałej latencji i kolejności (tag) | **PASS: 20 159 motylków bit-exact** |
| `tb_fft_agu` | AGU + ROM: `top`, `bot`, `k`, `byp`, `last`, W dla wszystkich etapów. Niezależnie od modelu: `bot − top = 2^(s−1)`, każdy indeks dokładnie raz na etap, N/2 motylków bez przerw | **PASS: 9 etapów, 2 304 motylki** |
| `tb_fft_v1` | całe FFT przez AXI-Stream, **losowe przerwy w `s_axis_tvalid` (20%) i losowy backpressure na `m_axis_tready` (30%)**, porównanie każdego słowa i TLAST | **PASS: 111 ramek bit-exact + 3 restarty** |

Wektory `tb_fft_v1`:
- `impulse0`, `impulse1`, `dc_full`, `neg_full` (stała ±max, czyli największy przyrost bitów), `nyquist`, `tone26`, `tones3`, `ramp`,
- `zeropad` (ramka krótsza niż N) i `drain` (dłuższa niż N),
- `noise`: 100 ramek szumu jedna po drugiej,
- `insat`: próbki spoza int12 (saturacja na wejściu),
- `start` w trakcie LOAD, liczenia i UNLOAD, a potem poprawna kolejna ramka.

Wszystkie testy przechodzą na xsim i na Icarusie, dla N = 512 i N = 256.

---

## 5. Integracja systemowa (Vivado)

### 5.1 Block design `pynq_ad2_hw`

```
 VP/VN ─► xadc_wiz_0 ──DRP/EOC──► xadc_drp_axis_0 ──AXIS int16──► xadc_capture_reader_0
          (single ch. VP/VN,      (odczyt DRP na EOC,             │  faza 1 CAPTURE ──► BRAM_IN (bram_axil_cap_0)
           continuous, bipolar)    timeout, diagnostyka)          │  faza 2 REPLAY  ◄── BRAM_IN
                                                                  ▼
                                                     fft_v1_0 (start, n_samples, s_axis)
                                                                  │ m_axis
                                                                  ▼
                                                     write_fsm_0 ──► BRAM_OUT (bram_axil_out_0)

 processing_system7_0 (FCLK0 = 100 MHz, M_AXI_GP0) ─► axi_smc ─┬─► axis_ctrl  (0x4000_0000)
                                                               ├─► BRAM_IN    (0x4000_2000)
                                                               └─► BRAM_OUT   (0x4000_4000)
```

Wszystko pracuje w jednej domenie zegarowej `clk_fpga_0` = 100 MHz. Reset idzie z `proc_sys_reset`.

### 5.2 Moduły systemowe (`Vivado/src/`)

| moduł | funkcja |
|---|---|
| `xadc_drp_axis` | na każdy `eoc` czyta wynik przez DRP (`daddr = channel`, VP/VN = 0x03) i wystawia go jako int12 rozszerzony do int16 (bipolar, 1 LSB = 1 V/4096 ≈ 0.244 mV). Ma timeout na zgubione DRDY oraz liczniki diagnostyczne (`DIAG`). |
| `xadc_capture_reader` | **Faza 1 (CAPTURE):** COUNT kolejnych próbek do BRAM_IN, 2 próbki na słowo 32-bit (parzysta w [15:0]). `tready = 1` zawsze, więc okno zaczyna się od świeżej próbki po START. **Faza 2 (REPLAY):** odczyt BRAM_IN i wysłanie do bloku studenta po AXI-Stream z TLAST na próbce COUNT−1. Generuje `stu_start` / `stu_n`. Tryb `TEST` podaje licznik 0, 1, 2… zamiast ADC. Flaga `cap_err` oznacza lukę w danych. |
| `fft_v1` | blok studenta (rozdz. 3) |
| `write_fsm` | `m_axis` bloku studenta → BRAM_OUT, 16 bit na adres próbki, `tready = 1` zawsze, `done` po TLAST, `overflow` przy > 4096 słowach, `out_count` |
| `bram_axil_cap` / `bram_axil_out` | BRAM 2048 × 32 bit: port natywny dla PL i AXI-Lite dla PS (odczyt) |
| `axis_ctrl_v1_0_S00_AXI` | rejestry sterujące (niżej) |

### 5.3 Mapa adresów i rejestry

| adres | blok | opis |
|---|---|---|
| `0x4000_0000` | `axis_ctrl` | rejestry sterujące |
| `0x4000_2000` | `BRAM_IN` | próbki z ADC, 2 × int16 na słowo (młodsza połowa = wcześniejsza próbka) |
| `0x4000_4000` | `BRAM_OUT` | widmo: **jedno słowo 32-bit = jeden bin `{im[31:16], re[15:0]}`**, 512 słów |

| offset | rejestr | bity |
|---|---|---|
| 0x00 | CTRL | [0] START (W1P, samokasujący), [1] TEST_MODE, [2] ABORT (W1P, 3 takty) |
| 0x04 | COUNT | [24:0] liczba próbek (przycinana do 4096) |
| 0x08 | STATUS (RO) | [0] running, [1] done, [2] overflow, [3] cap_err, [16:4] out_count |
| 0x0C | ID (RO) | `0xCAFE000A` |
| 0x10 | DIAG (RO) | [7:0] eoc, [15:8] drdy, [23:16] drp_timeout, [24] rd_busy, [25] dropped |

Po poprawnej ramce N = 512: `STATUS = 0x0000_4002` (done = 1, out_count = 1024 słowa 16-bit).

### 5.4 Konfiguracja XADC i częstotliwość próbkowania

| parametr `xadc_wiz_0` | wartość |
|---|---|
| Interfejs | DRP (bez AXI4-Stream) |
| Tryb | single channel **VP/VN**, sequencer off, continuous, **bipolar** |
| DCLK | 100 MHz |
| ADC_CONVERSION_RATE | 100 kSPS (nominalnie) |
| **C_SAMPLING_RATE** | **98 619.33 Hz** |

Rzeczywiste fs wynika z podziału zegara: ADCCLK = 100 MHz / 39 ≈ 2.564 MHz, a jedna konwersja w trybie ciągłym trwa 26 cykli ADCCLK, więc fs = 100 MHz / (39·26) = **98 619.33 Hz**.

Wynikają z tego:
- rozdzielczość widma Δf = fs/N = **192.62 Hz/bin**,
- Nyquist ≈ 49.3 kHz,
- czas akwizycji okna 512 próbek = **5.19 ms**.

### 5.5 Problem: pusty ROM twiddli (Synth 8-4445)

Przy pierwszym teście na płytce wynik FFT był błędny (rozdz. 6.2). W logu syntezy IP było:
```
CRITICAL WARNING: [Synth 8-4445] could not open $readmem data file 'twiddle_N512.mem' ... ignoring
WARNING: [Synth 8-3848] Net rom in module/entity fft_twiddle_rom does not have driver.
```
Plik `.mem` nie trafił do syntezy, więc ROM był pusty i wszystkie W^k = 0.

Naprawa przebiegała w trzech krokach:
1. **Dodanie `twiddle_N512.mem` do projektu** (Add Sources) i oznaczenie go jako global include **nie wystarczyło**. Warning dalej był, bo implementacja użyła starego `.dcp` z syntezy OOC.
2. **Przyczyna:** block design był w trybie **Out-of-Context per IP**. Każde IP, w tym `fft_v1`, syntezuje się w osobnym runie (`pynq_ad2_hw_fft_v1_0_0_synth_1`), którego skrypt dostaje tylko pliki `.v`, bez `read_mem`. Opcja „global include” działa tylko dla `synth_1`. W działającym wcześniej projekcie `PYNQ_final` BD był w trybie **Global** i Vivado sam dodawał `read_mem` do `synth_1`.
3. **Rozwiązanie:** przełączenie BD na syntezę **Global**, bez ścieżki bezwzględnej w `MEMFILE`:
   ```tcl
   set_property synth_checkpoint_mode None [get_files pynq_ad2_hw.bd]
   generate_target all [get_files pynq_ad2_hw.bd]
   reset_run synth_1
   launch_runs impl_1 -to_step write_bitstream -jobs 8
   ```
   Alternatywa: wyłączyć OOC tylko dla FFT przez `set_property generate_synth_checkpoint false [get_files pynq_ad2_hw_fft_v1_0_0.xci]`.

**Kontrola:** `grep -c 8-4445 pynq_ad2.runs/synth_1/runme.log` daje `0`, a `grep read_mem pynq_ad2.runs/synth_1/*.tcl` pokazuje `twiddle_N512.mem`.

---

## 6. Pierwsze uruchomienie na płytce (XSDB, bez Linuxa)

### 6.1 Sekwencja

Z katalogu projektu Vivado:
```tcl
connect
targets 2
stop
fpga -file pynq_ad2.runs/impl_1/pynq_ad2_hw_wrapper.bit
source tmp/ps7_init.tcl
ps7_init
ps7_post_config

mwr -force 0x40000004 512      ;# COUNT = 512 (N FFT)
mwr -force 0x40000000 0x1      ;# START
mrd -force 0x40000008          ;# STATUS
mrd -force 0x40002000 256      ;# BRAM_IN  (512 próbek, 2 na słowo)
mrd -force 0x40004000 512      ;# BRAM_OUT (512 binów, {im,re} na słowo)

# zrzut do plików binarnych
mrd -force -bin -file /tmp/fft_in.bin  0x40002000 512
mrd -force -bin -file /tmp/fft_out.bin 0x40004000 512
```
COUNT musi wynosić 512. Ramkę FFT wyznacza N próbek + TLAST, a mniejsza wartość zostałaby dopełniona zerami (ZPAD).

Wczytanie zrzutu w Pythonie:
```python
x = np.fromfile("/tmp/fft_in.bin",  dtype="<i2")          # próbki
z = np.fromfile("/tmp/fft_out.bin", dtype="<i2")
X = z[0::2] + 1j * z[1::2]                                # 512 binów
R = np.fft.fft(x[:512]) / 16                              # referencja (SHIFT = 4)
```

### 6.2 Diagnoza: pusty ROM

Sygnał wejściowy był w porządku: sinus ±865 LSB, okres ~9.85 próbki, więc pik powinien wypaść w binie 52. Wyjście było jednak złe: wartości od −100 do 99 powtarzające się co 4 słowa, bez piku. Zgadzał się **tylko bin 0** (np. −100 w HW i w numpy).

To był kluczowy trop. Bin 0 (DC) nie korzysta z ROM, bo dla k = 0 działa bypass. Kolejność próbek i ścieżka danych były więc poprawne, a problem dotyczył twiddli. Doprowadziło to do warningu 8-4445 (rozdz. 5.5).

### 6.3 Wynik po naprawie (sinus 10 kHz z AD2)

| bin | sprzęt | numpy `fft(x)/16` |
|---|---|---|
| 0 (DC) | 346 + 0j | 346.1 + 0j |
| 51 | 1028 − 730j | 1028.3 − 729.3j |
| **52** | **−11309 + 8083j** | **−11308.6 + 8082.7j** |
| 53 | −871 + 625j | −871.2 + 624.7j |
| 256 (Nyquist) | −12 + 0j | −11.8 + 0j |
| 460 (lustro 52) | −11309 − 8083j | −11308.6 − 8082.7j |

Po wszystkich 512 binach: **max błąd 1.05 LSB, średni 0.43 LSB**. To wyłącznie zaokrąglenie wyjścia (SHIFT = 4, int16) względem obliczeń zmiennoprzecinkowych. Lustro w binie 512 − 52 = 460 jest sprzężone, jak powinno być dla sygnału rzeczywistego.

Przy okazji wyszedł prawdziwy format BRAM_OUT: `write_fsm` zapisuje 16 bit na adres, a `bram_axil_out` pakuje 2 wartości w słowo 32-bit, więc **jedno słowo = jeden bin {im, re}** i wystarczy odczytać 512 słów, nie 1024.

---

## 7. Wyznaczanie częstotliwości z widma

Skrypt `fft_freq.py` (prototyp w Pythonie), a później funkcja `find_peaks()` w aplikacji C, robią to samo:

1. **Moduł** |X[k]| dla k = 1..N/2−1. Pomijany jest DC i druga połowa widma, która jest lustrem.
2. **Próg:** 4 × średni moduł w połowie widma, żeby nie raportować szumu.
3. **Detekcja piku:** lokalne maksimum `|X[k]| > |X[k−1]| && |X[k]| ≥ |X[k+1]| && |X[k]| > próg`.
4. **Interpolacja dla okna prostokątnego** (FFT nie ma okna). Do piku bierze się większego sąsiada:
   - δ = |X[k+1]| / (|X[k]| + |X[k+1]|), gdy prawy jest większy,
   - δ = −|X[k−1]| / (|X[k]| + |X[k−1]|), gdy lewy jest większy,
   - **f = (k + δ) · fs / N**.
5. **Amplituda z korekcją scallopingu:** A = |X[k]| · 2^SHIFT · 2/N · (πδ / sin πδ).
6. Sortowanie pików malejąco i wypisanie top-K.

Wynik dla zrzutu z rozdz. 6.3:
```
fs            = 98619.33 Hz,  rozdzielczosc = 192.62 Hz/bin
pik           = bin 52  (|X| = 13901)
f (bin)       = 10016.0 Hz   (+/- 96.3 Hz)
f (interp.)   = 10000.0 Hz   (k = 51.917)
amplituda ~   = 879 LSB
```
Interpolacja daje **10 000.0 Hz** przy rozdzielczości binu 192.6 Hz. Niezależne sprawdzenie metodą przejść przez zero dało ~10 019 Hz. Amplituda 879 LSB zgadza się z ±880 LSB widocznym w próbkach.

---

## 8. Decyzja projektowa: peak finder w PL czy w C?

Rozważono sprzętowy **streamingowy top-K peak finder** wpięty pass-through na `m_axis` między `fft_v1` a `write_fsm`. Miałby liczyć |X|², detekcję lokalnych maksimów w oknie 3 binów i sortowany rejestr przesuwny K pozycji. Koszt: kilkaset LUT i 2 DSP.

Szacunkowy budżet czasu jednej ramki:

| etap | czas |
|---|---|
| akwizycja 512 próbek @ 98.6 kSPS | **~5.2 ms** |
| FFT w PL | ~40 µs |
| odczyt 512 słów BRAM_OUT (`mmap`, AXI GP bez cache) | ~100–250 µs |
| szukanie pików w C | kilka do kilkuset µs |
| odczyt 10 pików z peak findera | ~10–20 µs |

**Wniosek:** wąskim gardłem jest akwizycja (~95% czasu), a nie obliczenia. Peak finder w PL oszczędziłby tylko ~100–200 µs na odczycie po magistrali, czyli kilka procent ramki. Ta oszczędność znika, jeśli aplikacja i tak pokazuje całe widmo. **Wybrano realizację w C.** Jest prostsza, łatwa do debugowania i zmiany (próg, liczba pików, interpolacja). Peak finder ma sens dopiero przy pracy ciągłej bez CPU (przerwanie po przekroczeniu progu), dużo większym N albo szybszym ADC.

---

## 9. Przeniesienie projektu Vivado

Projekt skopiowano z `~/RLS/PYNQ_AD2/pynq_ad2` do `~/STUD/ZAMPF_fft/Vivado/pynq_ad2` (143 MB). Razem z nim przeniesiono `RTL_files/` (52 KB), bo `.xpr` odwołuje się do modułów systemowych względnie (`$PPRDIR/../RTL_files/files/*.v`). Poprawność kopii potwierdził `diff -rq`, a wszystkie 7 plików źródłowych jest tam, gdzie szuka ich projekt. Pliki FFT i `twiddle_N512.mem` są zaimportowane do `pynq_ad2.srcs/`.

W nowej lokalizacji wykonano pełny rebuild i eksport platformy:
```tcl
reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
write_hw_platform -fixed -include_bit -force pynq_ad2_hw_wrapper.xsa
```
Po rebuildzie warning 8-4445 wystąpił 0 razy, a `read_mem` wskazuje na nową ścieżkę. Plik `.xsa` (1.7 MB) zawiera `.bit`, `.hwh` i `ps7_init`.

Później ręcznie utworzony projekt zastąpiono skryptami, które odtwarzają go ze źródeł w repozytorium (rozdz. 16).

---

## 10. Aplikacja `fftfreq` (C, PetaLinux)

`app/fftfreq/fftfreq.c` robi to samo co sekwencja XSDB, ale z przestrzeni użytkownika Linuxa.

### 10.1 Działanie

1. `open("/dev/mem")` i `mmap` jednego okna `0x4000_0000`–`0x4000_5FFF` obejmującego rejestry, BRAM_IN i BRAM_OUT.
2. **Sprawdzenie ID** (`0x0C` = `0xCAFE000A`). Bez wgranego bitstreamu program kończy się czytelnym błędem zamiast zawiesić.
3. `COUNT = 512`, `CTRL = START` (opcjonalnie `| TEST`).
4. Polling `STATUS.done` co 200 µs z **timeoutem 200 ms**. Po timeoucie zapis `ABORT` i diagnostyka (`running`, `out_count`).
5. Ostrzeżenia przy `overflow`, `cap_err` albo `out_count ≠ 1024`.
6. Odczyt 512 słów BRAM_OUT, rozpakowanie re/im, `find_peaks()` (rozdz. 7) i wypis wyników.
7. Pomiar czasów przez `clock_gettime(CLOCK_MONOTONIC)`: akwizycja + FFT, odczyt BRAM, obliczenia.
8. **Tryb `-s`:** odczyt próbek z BRAM_IN, programowa FFT na ARM (radix-2 DIT, float, ta sama skala /16 + sat16), porównanie HW−SW po wszystkich binach i pomiar czasu (średnia z `-r` powtórzeń oraz osobno pierwsze wywołanie, przy zimnym cache).

### 10.2 Opcje

```
fftfreq                  # jedna ramka, top 5 pików
fftfreq -k 10 -l 0       # 10 pików, praca ciągła
fftfreq -q -l 0          # tylko główna częstotliwość, jedna liczba na linię
fftfreq -d /tmp          # dodatkowo zrzut fft_in.bin / fft_out.bin
fftfreq -t               # TEST_MODE (licznik zamiast XADC)
fftfreq -f 98619.33      # inne fs
fftfreq -s [-r 1000]     # porównanie z FFT w software + czasy
fftfreq -i fft_out.bin [-s -I fft_in.bin]   # offline, bez sprzętu (działa też na PC)
```

Tryb offline pozwolił przetestować aplikację na PC na zrzutach z XSDB, zanim powstał obraz Linuxa. Dał ten sam wynik co `fft_freq.py`: 10 000.0 Hz, 879 LSB.

`Makefile` bierze `CC`, `CFLAGS` i `LDFLAGS` ze środowiska (Yocto) i dokłada `-lm`, więc w recipe nic nie trzeba zmieniać.

---

## 11. PetaLinux 2025.2

### 11.1 Instalacja

Zainstalowany był PetaLinux **2022.1**, a Vivado to **2025.2**. Wersje muszą być zgodne, bo inaczej import `.xsa`, generacja device tree i FSBL zwykle się wywracają. Stary PetaLinux usunięto (`rm -rf ~/petalinux/2022.1`, 12 GB; nie miał wpisów w `.bashrc` ani zbudowanych projektów). Zainstalowano 2025.2 tylko dla ARM:
```bash
./petalinux-v2025.2-*-installer.run --dir ~/petalinux/2025.2 --platform "arm"
source ~/petalinux/2025.2/settings.sh
```

### 11.2 Budowa obrazu

```bash
source ~/petalinux/2025.2/settings.sh
cd Linux
petalinux-create project --template zynq --name fft_plnx
cd fft_plnx
petalinux-config --get-hw-description=<ścieżka>/pynq_ad2_hw_wrapper.xsa
#   Subsystem Hardware Settings → Serial Settings: ps7_uart_0, 115200
#   rootfs: INITRD (w image.ub), reszta domyślnie

petalinux-create apps --template c --name fftfreq --enable
cp ../../app/fftfreq/{fftfreq.c,Makefile} project-spec/meta-user/recipes-apps/fftfreq/files/
petalinux-build -c fftfreq          # szybki test kompilacji w Yocto
petalinux-build                     # pełny build

cd images/linux
petalinux-package boot --fsbl zynq_fsbl.elf --fpga system.bit --u-boot --force
```

Najważniejsze ustawienia (`project-spec/configs/config`):

| opcja | wartość |
|---|---|
| maszyna Yocto | `zynq-generic` |
| konsola | `ps7_uart_0` @ 115200 (`console=ttyPS0,115200`) |
| rootfs | `CONFIG_SUBSYSTEM_ROOTFS_INITRD=y`, `root=/dev/ram0` (rootfs w RAM, w `image.ub`) |
| hostname | `fft_plnx` |
| użytkownicy | `CONFIG_ADD_EXTRA_USERS="root:root;petalinux::passwd-expire;"` |

Recipe `recipes-apps/fftfreq/fftfreq.bb`: `SRC_URI = file://fftfreq.c file://Makefile`, `do_compile` przez `oe_runmake`, `do_install` kopiuje binarkę do `${bindir}`. W wersji repozytoryjnej kopia źródeł w `files/` została usunięta. Recipe bierze je wprost z `app/fftfreq` przez `FILESEXTRAPATHS:prepend := "${THISDIR}/../../../../../../app/fftfreq:"`, więc źródło jest jedno.

Zawartość `BOOT.BIN` (`bootgen.bif`):
```
[bootloader] zynq_fsbl.elf
system.bit                    ← bitstream wgrywany przez FSBL przy starcie
u-boot.elf
[load=0x100000] system.dtb
```

### 11.3 Karta SD i uruchomienie

Karta ma jedną partycję FAT32 (`BOOT`). Przy rootfs w `image.ub` więcej nie trzeba.
```bash
cp BOOT.BIN image.ub boot.scr /media/$USER/BOOT/
sync && umount /media/$USER/BOOT
```
Na płytce: zworka JP1 na **SD**, konsola `picocom -b 115200 /dev/ttyUSB1`. Pusty terminal po `Terminal ready` znaczy zwykle, że płytka wystartowała przed otwarciem picocoma, więc trzeba nacisnąć SRST albo Enter. Logowanie jako `petalinux` (hasło ustawiane przy pierwszym logowaniu), aplikacja przez `sudo fftfreq`.

---

## 12. Testy na Linuxie

### 12.1 Problem: Linux przejmuje XADC

Pierwsze uruchomienie pod Linuxem przeszło bez błędów (brak timeoutu, `overflow` i złego `out_count`), ale wynik nie zależał od generatora:
```
fs = 98619.33 Hz, rozdzielczosc = 192.62 Hz/bin, DC = -92.0 LSB
  #   bin      f [Hz]     |X|    ampl [LSB]
  0    57     10955.6    19746    1264.7
  1   228     43829.6    13943    1249.2
  2   114     21916.9    13162     888.4
  3   171     32875.5      9561     712.2
czasy: akwizycja+FFT 7609 us, odczyt BRAM 136 us, obliczenia 185 us
```
Po zmianie generatora na 20 kHz wynik był praktycznie ten sam.

**Diagnoza:**
- Pik w binie 57 = **10 958 Hz = fs / 9** z harmonicznymi 2×, 3× i 4×, a DC ≈ −100 LSB. To okresowy wzór powtarzający się co 9 próbek, bez związku z wejściem.
- Device tree zawierał domyślnie włączony węzeł **PS-XADC** (`adc@f8007100`, `compatible = "xlnx,zynq-xadc-1.00.a"`), a kernel miał wbudowany sterownik `CONFIG_XILINX_XADC=y` (IIO).
- Przy starcie sterownik przez interfejs PS przejmował **ten sam fizyczny blok XADC** i przestawiał sekwencer na kanały wewnętrzne (temperatura, VCCINT, VCCAUX, VCCBRAM, VCCPINT, VCCPAUX, VCCDDR, …). Logika w PL dostawała wtedy na przemian wyniki różnych kanałów zamiast samego VP/VN.
- W XSDB Linuxa nie było, dlatego tam wszystko działało.

**Poprawka** w `project-spec/meta-user/recipes-bsp/device-tree/files/system-user.dtsi` (oryginał w `system-user.dtsi.orig`):
```dts
/include/ "system-conf.dtsi"
/ {
};

/* PS-XADC (sterownik iio xilinx-xadc) przestawia sekwencer XADC na kanaly
 * wewnetrzne (temp, VCC...), co psuje akwizycje z PL przez DRP.
 * XADC obsluguje wylacznie logika w PL. */
&adc {
	status = "disabled";
};
```
Potem `petalinux-build`, `petalinux-package boot …` i ponowne skopiowanie plików na kartę.

### 12.2 Wyniki po poprawce

| generator AD2 | wynik `fftfreq` | bin | amplituda | DC | akwizycja + FFT |
|---|---|---|---|---|---|
| 20 kHz | **19 999.8 Hz** | 104 | 509.5 LSB | 9.4 LSB | 5 396 µs |
| 8 kHz | **8 000.6 Hz** | 42 | 1024.7 LSB | 8.4 LSB | 5 352 µs |
| 8 kHz | **8 000.1 Hz** | 42 | 1024.6 LSB | 13.9 LSB | 5 421 µs |
| 5 kHz | **4 999.8 Hz** | 26 | 1285.0 LSB | 7.0 LSB | 5 436 µs |

- Wynik idzie za generatorem z dokładnością **~1 Hz** (0.005 binu), mimo rozdzielczości 192.6 Hz/bin.
- Widmo ma jeden czysty pik, bez harmonicznych, a DC jest bliskie 0.
- Czas akwizycji z FFT spadł z 7.6 ms do **~5.4 ms**, czyli blisko teoretycznych 5.19 ms. Reszta to polling co 200 µs i scheduler.
- Amplituda maleje z częstotliwością (1285 → 1025 → 509 LSB dla 5 → 8 → 20 kHz). Najbardziej prawdopodobna przyczyna to filtr antyaliasingowy (RC) na wejściu analogowym PYNQ-Z2. To cecha toru analogowego, nie FFT. Nie zostało to zmierzone osobno.

### 12.3 Debug rejestrami z Linuxa (odpowiednik XSDB)

```bash
sudo devmem 0x4000000C            # ID → 0xCAFE000A
sudo devmem 0x40000004 32 512     # COUNT = 512          (mwr 0x40000004 512)
sudo devmem 0x40000000 32 1       # START                (mwr 0x40000000 1)
sudo devmem 0x40000008            # STATUS → 0x00004002  (mrd 0x40000008)
for i in $(seq 0 15); do printf "IN[%2d]  " $i; sudo devmem $((0x40002000 + 4*i)); done
for i in $(seq 0 15); do printf "OUT[%2d] " $i; sudo devmem $((0x40004000 + 4*i)); done
sudo fftfreq -d /tmp              # pełne zrzuty, jak mrd -bin -file
```

---

## 13. Porównanie: FFT w PL a FFT w software na ARM

Pomiar `sudo fftfreq -s` na płytce (sinus 5 kHz):
```
fs = 98619.33 Hz, rozdzielczosc = 192.62 Hz/bin, DC = 7.0 LSB
  #   bin      f [Hz]     |X|    ampl [LSB]
  0    26      4999.8    20499    1285.0
czasy: akwizycja+FFT 5436 us, odczyt BRAM 126 us, obliczenia 42 us
--- software (float, ARM)
pik SW        : bin 26, 4999.8 Hz, ampl 1285.0 LSB
HW vs SW      : max blad 1.41 LSB (bin 54), sredni 0.210 LSB
FFT SW        : 115.1 us (srednia z 1000), pierwsze wywolanie 125.9 us
odczyt BRAM_IN: 55 us
SW razem      : 170 us po akwizycji (odczyt probek + FFT)
HW            : ~34 us po ostatniej probce (3418 taktow @ 100 MHz, teoretycznie)
```

### 13.1 Poprawność

- **Max różnica HW − SW = 1.41 LSB = √2**, czyli ±1 LSB naraz w re i w im. To różnica zaokrągleń między stałym przecinkiem (HW) a floatem (SW). Średnia różnica: 0.21 LSB.
- Pik, częstotliwość i amplituda są identyczne w obu implementacjach.
- **FFT w PL działa poprawnie na rzeczywistych danych z ADC.**

### 13.2 Czasy

| | HW (PL @ 100 MHz) | SW (Cortex-A9 @ 650 MHz) |
|---|---|---|
| samo FFT | ~34 µs (teoria aplikacji) / **~44 µs z replayem** (rozdz. 3.5) | **115 µs** (pomiar, średnia z 1000), 126 µs przy zimnym cache |
| przesłanie danych | odczyt BRAM_OUT: **126 µs** (512 słów) | odczyt BRAM_IN: **55 µs** (256 słów) |
| **razem po akwizycji** | **~160–170 µs** | **~170 µs** |
| udział w ramce (~5.4 ms) | ~3% | ~3% |

**Wnioski:**
- **Samo liczenie w PL jest ~2.6–3.4× szybsze** niż prosty radix-2 we floacie na A9.
- **Na całym torze wychodzi praktycznie remis.** HW zyskuje na obliczeniach tyle, ile traci na magistrali, bo widmo ma 2× więcej danych niż wejście (512 słów {re, im} wobec 256 słów z dwiema próbkami). Odczyt przez AXI-Lite/GP0 kosztuje ~0.25 µs na słowo i to jest wąskie gardło toru HW, a nie sama FFT.
- Oba tory to ~3% czasu ramki. **~95% zajmuje akwizycja** (5.2 ms przy 98.6 kSPS).
- Zalety HW, których czas nie pokazuje: CPU jest wolne podczas liczenia, a czas jest deterministyczny (bez wpływu schedulera i cache).

**Zastrzeżenia:**
- SW FFT nie jest zoptymalizowana. Biblioteki z NEON (Ne10, KissFFT, FFTW) albo trik „real FFT” (512 próbek rzeczywistych jako 256-punktowa FFT zespolona) dałyby zapewne 20–40 µs, i wtedy SW wygrałby cały tor.
- Czasu HW nie da się zmierzyć z Linuxa, bo ginie w 5.2 ms akwizycji i w pollingu. Podany czas wynika z analizy architektury.

### 13.3 Co faktycznie przyspieszyłoby system

| zmiana | efekt | uwagi |
|---|---|---|
| **XADC 1 MSPS** zamiast 100 kSPS | ramka ~0.5 ms zamiast 5.2 ms (**~10×**) | Δf rośnie do ~1953 Hz/bin (interpolacja część odzyska). Pasmo jest ograniczone przez front-end analogowy PYNQ-Z2, a przy 20 kHz amplituda już spada o połowę. Trzeba zmienić fs w aplikacji. |
| **nakładanie ramek** (START kolejnej akwizycji zaraz po `done`) | przepustowość ograniczona tylko akwizycją | wymaga podwójnego bufora w PL albo skopiowania BRAM przed START |
| **odczyt tylko binów 0..255** | −~63 µs w torze HW | druga połowa widma to lustro, a zmiana dotyczy jednej pętli w C |
| **AXI DMA / CDMA (burst)** zamiast AXI-Lite | wielokrotnie szybszy odczyt widma | większa złożoność BD i sterownika |
| optymalizacja C (`-O3`, float, \|X\|² zamiast `sqrt` dla wszystkich binów) | obliczenia z ~100–200 µs do kilkudziesięciu | |
| szybszy zegar PL | ~110 MHz bez zmian RTL (WNS = 1.383 ns, fmax ≈ 115 MHz) | zysk ~3 µs na ramce, czyli pomijalny. XADC też jest taktowany tym zegarem, więc zmieniłoby się fs. |
| 2 motylki równolegle / radix-4, unload 1 takt/bin | FFT ~44 µs → ~15–20 µs | „dla sportu”, bo zysk jest niewidoczny na tle akwizycji |

---

## 14. Napotkane problemy i rozwiązania

| # | objaw | przyczyna | rozwiązanie |
|---|---|---|---|
| 1 | Widmo z XSDB to „śmieci”, poprawny tylko bin 0 | ROM twiddli pusty: Vivado nie znalazł `twiddle_N512.mem` (Synth 8-4445) | rozdz. 5.5 |
| 2 | Po dodaniu `.mem` do projektu bez zmian | synteza OOC per IP nie dostaje `read_mem`, a implementacja wzięła stary `.dcp` | BD w tryb syntezy **Global** (`synth_checkpoint_mode None`) |
| 3 | Odczyt 1024 słów BRAM_OUT, połowa pusta | błędne założenie: 1 wartość na słowo | 1 słowo = 1 bin `{im, re}`, odczyt 512 słów |
| 4 | Projekt po przeniesieniu: ostrzeżenie o board repo | `BoardPartRepoPaths` zapisane względnie | part jest ustawiony w projekcie, ewentualnie wskazać board store ponownie |
| 5 | PetaLinux 2022.1 vs Vivado 2025.2 | niezgodne wersje | instalacja PetaLinux 2025.2 |
| 6 | Pusty terminal picocom | płytka wystartowała przed otwarciem portu | SRST / Enter, ewentualnie `/dev/ttyUSB0` |
| 7 | Pod Linuxem stały pik fs/9 + harmoniczne, niezależny od generatora | sterownik PS-XADC (IIO) przejmuje XADC i włącza sekwencer kanałów wewnętrznych | `&adc { status = "disabled"; }` w `system-user.dtsi` |

---

## 15. Wnioski

1. Iteracyjna FFT radix-2 z jednym motylkiem zajmuje bardzo mało zasobów (~500 LUT, 4 DSP, 3.5 BRAM) i liczy 512 punktów w ~24 µs (~44 µs z wczytaniem i wysłaniem wyniku) przy 100 MHz, z zapasem timingu.
2. **Model bit-exact w Pythonie** był kluczowy. Testbenche porównują każde słowo co do bitu, w tym przy losowych przerwach i backpressure, a na płytce można było natychmiast odróżnić błąd RTL od błędu integracji (pusty ROM).
3. Najtrudniejsze błędy nie leżały w samym RTL, tylko w **narzędziach i systemie**: tryb syntezy OOC w Vivado gubił plik inicjalizacji pamięci, a domyślny device tree PetaLinuxa oddawał XADC sterownikowi Linuxa. Oba dało się zdiagnozować dopiero analizą danych (bin 0 poprawny, pik równy fs/9).
4. System mierzy częstotliwość sinusa z dokładnością ~1 Hz przy rozdzielczości 192.6 Hz/bin dzięki interpolacji między binami.
5. Przy tej konfiguracji (100 kSPS, N = 512, AXI-Lite) **FFT w PL i w C na ARM dają praktycznie ten sam czas całego toru**. Akwizycja dominuje (~95%), a transfer po magistrali zjada przewagę obliczeniową PL. Przyspieszenie sprzętowe ma sens dopiero przy szybszym próbkowaniu i transferze DMA.

---

## 16. Repozytorium i odtwarzalność

Po zakończeniu prac projekt uporządkowano tak, żeby dało się go odtworzyć na innym komputerze z samych źródeł, bez ścieżek bezwzględnych i bez wersjonowania wygenerowanych plików.

**Zasada: jedno źródło dla każdej rzeczy.**

| rzecz | źródło | jak trafia do narzędzi |
|---|---|---|
| RTL FFT | `RTL/design/*.v` | symulacja przez `run_sim.sh`, Vivado przez `add_files` w `create_project.tcl` (bez importu kopii do projektu) |
| ROM twiddli | `python/fft_model.py::write_twiddle_mem()` | generowany przy każdym `run_sim.sh` i `create_project.tcl` |
| block design | `Vivado/bd/pynq_ad2_hw.tcl` (`write_bd_tcl -no_ip_version`) | `source` w `create_project.tcl` |
| aplikacja | `app/fftfreq/` | recipe PetaLinuxa przez `FILESEXTRAPATHS` |
| konfiguracja Linuxa | `Linux/fft_plnx/project-spec/` (config, rootfs_config, `system-user.dtsi`, recipe) | `petalinux-config --get-hw-description` dobiera resztę z XSA |

**Środowisko (`sourceme.sh`):**
- ustala `ZAMPF_ROOT` na podstawie położenia pliku,
- ładuje Vivado (`source sourceme.sh`) albo PetaLinux (`source sourceme.sh petalinux`). Domyślnie nie ładuje obu naraz, bo PetaLinux podmienia `python3` na własny, bez numpy i pytest,
- przyjmuje ścieżki narzędzi i sprzętu z `sourceme.local.sh`, który nie trafia do gita: `XILINX_ROOT`, `PETALINUX_ROOT`, `ZAMPF_SD`, `ZAMPF_SERIAL`, `ZAMPF_JOBS`,
- definiuje skróty `zampf-hw-create`, `zampf-hw-build`, `zampf-hw-gui`, `zampf-sim`, `zampf-linux`, `zampf-sd`, `zampf-console`.

**Vivado:**
- `create_project.tcl` tworzy projekt w `Vivado/build/` i ustawia board part PYNQ-Z2, jeśli pliki płytki są zainstalowane.
- Od razu ustawia **syntezę BD w trybie Global** (`synth_checkpoint_mode None`), czyli rozwiązanie problemu z rozdz. 5.5 jest częścią skryptu.
- `build.tcl` robi syntezę, implementację, bitstream i eksport `.xsa`. **Kończy się błędem, jeśli w logu syntezy jest Synth 8-4445** (pusty ROM twiddli), wypisuje WNS i rozpakowuje XSA do `build/hw/` dla `xsdb_test.tcl`.

**PetaLinux:** w gicie jest tylko `project-spec/` i `.petalinux/metadata`. `Linux/build.sh` przy pierwszym uruchomieniu na świeżym klonie (brak `hw-description`) albo po nowszym XSA sam wywołuje `petalinux-config --get-hw-description --silentconfig`, potem `petalinux-build` i `petalinux-package boot`.

**Poza gitem** (`.gitignore`) zostają: `RTL/work/`, `Vivado/build/`, cały build PetaLinuxa (~21 GB w `build/`, ~400 MB w `components/` i `images/`), `hw-description/` i pliki Kconfig generowane przez `petalinux-config` (zawierają ścieżki bezwzględne).

---

## Załącznik A: szybki przebieg od zera

Szczegóły w rozdz. 16 i w `README.md`.
```bash
# 1. Model i symulacje
(cd python && python3 -m pytest -q)
RTL/scripts/run_sim.sh all iverilog          # albo xsim

# 2. Sprzęt
source sourceme.sh
zampf-hw-create                              # Vivado/build/pynq_ad2/pynq_ad2.xpr
zampf-hw-build                               # Vivado/build/pynq_ad2_hw_wrapper.xsa

# 3. PetaLinux (osobny terminal)
source sourceme.sh petalinux
zampf-linux                                  # import XSA + build + BOOT.BIN
zampf-sd -u                                  # karta SD

# 4. Płytka (JP1 = SD)
zampf-console                                # login: petalinux
#   sudo fftfreq            sudo fftfreq -s            sudo fftfreq -q -l 0
```

## Załącznik B: kluczowe liczby

| wielkość | wartość |
|---|---|
| N | 512 |
| fs | 98 619.33 Hz (100 MHz / 39 / 26) |
| Δf | 192.62 Hz/bin |
| czas okna | 5.19 ms |
| zegar PL | 100 MHz, WNS +1.383 ns |
| FFT w PL (etapy) | ~2 400 taktów ≈ 24 µs |
| FFT w PL (replay + etapy + unload) | ~4 440 taktów ≈ 44 µs |
| FFT SW na A9 (float radix-2) | 115 µs (126 µs przy zimnym cache) |
| odczyt BRAM_OUT / BRAM_IN | 126 µs / 55 µs |
| błąd HW vs numpy (XSDB) | max 1.05 LSB, średnio 0.43 LSB |
| błąd HW vs SW float (Linux) | max 1.41 LSB, średnio 0.21 LSB |
| SNR modelu vs numpy (przed SHIFT) | 77.1 dB |
| dokładność częstotliwości | ~1 Hz (5, 8, 10, 20 kHz) |
