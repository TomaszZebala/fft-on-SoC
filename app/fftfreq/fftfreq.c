// fftfreq.c -- PetaLinux: akwizycja z XADC -> fft_v1 (PL) -> wyznaczenie czestotliwosci.
// Odpowiednik sekwencji XSDB:
//   mwr 0x40000004 512 ; mwr 0x40000000 1 ; mrd 0x40000008 ; mrd 0x40004000 512
//
// Mapa (pynq_ad2_hw.hwh / axis_ctrl_v1_0_S00_AXI.v):
//   0x4000_0000 axis_ctrl : 0x00 CTRL  [0] START (W1P), [1] TEST_MODE, [2] ABORT (W1P)
//                           0x04 COUNT [24:0] liczba probek
//                           0x08 STATUS [0] running, [1] done, [2] overflow, [3] cap_err, [16:4] out_count
//                           0x0C ID = 0xCAFE000A
//                           0x10 DIAG
//   0x4000_2000 BRAM_IN  : probki int16, 2 na slowo 32b (mlodsza = wczesniejsza)
//   0x4000_4000 BRAM_OUT : slowa FFT int16, 2 na slowo 32b -> {im[31:16], re[15:0]} = 1 bin
//
// Uzycie:
//   fftfreq [-k peaks] [-f fs_hz] [-t] [-l loops] [-d dir] [-q]
//   fftfreq -i fft_out.bin [...]      tryb offline (bez sprzetu, np. na PC)

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#define BASE_ADDR   0x40000000u
#define MAP_SIZE    0x6000u
#define OFF_CTRL    0x0000u
#define OFF_BRAM_IN 0x2000u
#define OFF_BRAM_OUT 0x4000u

#define REG_CTRL    0x00u
#define REG_COUNT   0x04u
#define REG_STATUS  0x08u
#define REG_ID      0x0Cu
#define REG_DIAG    0x10u

#define CTRL_START  (1u << 0)
#define CTRL_TEST   (1u << 1)
#define CTRL_ABORT  (1u << 2)

#define ST_RUNNING  (1u << 0)
#define ST_DONE     (1u << 1)
#define ST_OVF      (1u << 2)
#define ST_CAPERR   (1u << 3)
#define ST_OUTCNT(s) (((s) >> 4) & 0x1FFFu)

#define EXPECTED_ID 0xCAFE000Au

#define N           512                 // fft_v1: LOG2N = 9
#define SHIFT       4                   // fft_unloader: SHIFT
#define FS_DEFAULT  98619.32938856016   // XADC C_SAMPLING_RATE (hwh)
#define LOG2N       9
#define TIMEOUT_MS  200
#define MAX_PEAKS   32
#define CLK_HZ      100e6               // zegar PL (FCLK0)
// Latencja HW po ostatniej probce (load idzie rownolegle z akwizycja):
//   LOG2N etapow x (N/2 motylkow + AGU 2 + RAM 1 + bfly 5 + FSM ~2) + unload 2 takty/bin
#define HW_FFT_CYCLES (LOG2N * (N / 2 + 10) + 2 * N)

typedef struct {
    int    bin;
    double mag;      // |X[k]|
    double frac;     // przesuniecie ulamkowe (-0.5..0.5)
    double freq;     // Hz
    double amp;      // amplituda sinusa w LSB ADC
} peak_t;

static double now_us(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1e6 + ts.tv_nsec / 1e3;
}

static inline uint32_t rd32(volatile uint8_t *b, uint32_t off)
{
    return *(volatile uint32_t *)(b + off);
}

static inline void wr32(volatile uint8_t *b, uint32_t off, uint32_t v)
{
    *(volatile uint32_t *)(b + off) = v;
}

static int cmp_peak(const void *a, const void *b)
{
    double d = ((const peak_t *)b)->mag - ((const peak_t *)a)->mag;
    return (d > 0) - (d < 0);
}

// Lokalne maksima w binach 1..N/2-1, interpolacja dla okna prostokatnego, sortowanie malejaco.
static int find_peaks(const int16_t *re, const int16_t *im, double fs, peak_t *out, int kmax)
{
    static double mag[N / 2];
    static peak_t all[N / 2];
    int n = 0;

    for (int k = 0; k < N / 2; k++)
        mag[k] = sqrt((double)re[k] * re[k] + (double)im[k] * im[k]);

    // prog: 4x srednia modulu w polowie widma, zeby nie raportowac szumu
    double mean = 0;
    for (int k = 1; k < N / 2; k++) mean += mag[k];
    mean /= (N / 2 - 1);
    double thr = 4.0 * mean;

    for (int k = 1; k < N / 2 - 1; k++) {
        if (!(mag[k] > mag[k - 1] && mag[k] >= mag[k + 1] && mag[k] > thr))
            continue;
        double d;
        if (mag[k + 1] >= mag[k - 1])
            d = mag[k + 1] / (mag[k] + mag[k + 1]);
        else
            d = -mag[k - 1] / (mag[k] + mag[k - 1]);
        double corr = (d != 0.0) ? (M_PI * d / sin(M_PI * d)) : 1.0;
        all[n].bin  = k;
        all[n].mag  = mag[k];
        all[n].frac = d;
        all[n].freq = (k + d) * fs / N;
        all[n].amp  = mag[k] * (1 << SHIFT) * 2.0 / N * corr;
        n++;
    }
    qsort(all, n, sizeof(all[0]), cmp_peak);
    if (n > kmax) n = kmax;
    memcpy(out, all, n * sizeof(all[0]));
    return n;
}

// ------------------------------------------------------------- FFT software
// Radix-2 DIT, iteracyjne, float (jak typowa implementacja na ARM, NEON przez kompilator).
// Wynik skalowany jak w HW: X / 2^SHIFT, zaokraglony do int16 z saturacja.
static float tw_re[N / 2], tw_im[N / 2];
static uint16_t brev[N];

static void sw_fft_init(void)
{
    for (int k = 0; k < N / 2; k++) {
        tw_re[k] = (float)cos(2.0 * M_PI * k / N);
        tw_im[k] = (float)-sin(2.0 * M_PI * k / N);
    }
    for (int i = 0; i < N; i++) {
        unsigned r = 0;
        for (int b = 0; b < LOG2N; b++) r |= ((i >> b) & 1u) << (LOG2N - 1 - b);
        brev[i] = (uint16_t)r;
    }
}

static void sw_fft(const int16_t *x, float *re, float *im)
{
    for (int i = 0; i < N; i++) { re[brev[i]] = x[i]; im[brev[i]] = 0.0f; }
    for (int size = 2, step = N / 2; size <= N; size <<= 1, step >>= 1) {
        int half = size >> 1;
        for (int i = 0; i < N; i += size) {
            for (int j = 0; j < half; j++) {
                int a = i + j, b = a + half;
                float wr = tw_re[j * step], wi = tw_im[j * step];
                float tr = wr * re[b] - wi * im[b];
                float ti = wr * im[b] + wi * re[b];
                re[b] = re[a] - tr; im[b] = im[a] - ti;
                re[a] += tr;        im[a] += ti;
            }
        }
    }
}

static int16_t sat16(float v)
{
    long r = lrintf(v);
    return (int16_t)(r > 32767 ? 32767 : r < -32768 ? -32768 : r);
}

static void sw_to_int16(const float *fr, const float *fi, int16_t *re, int16_t *im)
{
    const float s = 1.0f / (1 << SHIFT);
    for (int k = 0; k < N; k++) { re[k] = sat16(fr[k] * s); im[k] = sat16(fi[k] * s); }
}

static void unpack_in(const uint32_t *w, int16_t *x)
{
    for (int k = 0; k < N / 2; k++) {
        x[2 * k]     = (int16_t)(w[k] & 0xFFFF);   // mlodsza polowa = wczesniejsza probka
        x[2 * k + 1] = (int16_t)(w[k] >> 16);
    }
}

// Porownanie HW vs SW + pomiar czasu FFT w software (srednia z reps powtorzen).
static void compare_sw(const int16_t *x, const int16_t *hre, const int16_t *him,
                       double fs, int kpeaks, int reps, double t_rd_in, int quiet)
{
    static float fr[N], fi[N];
    static int16_t sre[N], sim[N];
    peak_t sp[MAX_PEAKS];

    double t0 = now_us();
    sw_fft(x, fr, fi);                        // pierwsze wywolanie: zimny cache
    double t1 = now_us();
    for (int r = 0; r < reps; r++) sw_fft(x, fr, fi);
    double t2 = now_us();
    sw_to_int16(fr, fi, sre, sim);
    int np = find_peaks(sre, sim, fs, sp, kpeaks);

    double emax = 0, esum = 0; int kmax = 0;
    for (int k = 0; k < N; k++) {
        double dr = hre[k] - sre[k], di = him[k] - sim[k];
        double e = sqrt(dr * dr + di * di);
        esum += e;
        if (e > emax) { emax = e; kmax = k; }
    }

    double t_hw = HW_FFT_CYCLES / CLK_HZ * 1e6;
    double t_sw = (t2 - t1) / reps;

    if (quiet) {
        printf("SW %.1f Hz  HW-SW max %.2f LSB  FFT SW %.1f us vs HW ~%.0f us\n",
               np ? sp[0].freq : 0.0, emax, t_sw, t_hw);
        return;
    }
    printf("--- software (float, ARM)\n");
    if (np)
        printf("pik SW        : bin %d, %.1f Hz, ampl %.1f LSB\n", sp[0].bin, sp[0].freq, sp[0].amp);
    printf("HW vs SW      : max blad %.2f LSB (bin %d), sredni %.3f LSB\n", emax, kmax, esum / N);
    printf("FFT SW        : %.1f us (srednia z %d), pierwsze wywolanie %.1f us\n", t_sw, reps, t1 - t0);
    printf("odczyt BRAM_IN: %.0f us\n", t_rd_in);
    printf("SW razem      : %.0f us po akwizycji (odczyt probek + FFT)\n", t_rd_in + t_sw);
    printf("HW            : ~%.0f us po ostatniej probce (%d taktow @ %.0f MHz, teoretycznie)\n",
           t_hw, HW_FFT_CYCLES, CLK_HZ / 1e6);
}

static void unpack(const uint32_t *w, int16_t *re, int16_t *im)
{
    for (int k = 0; k < N; k++) {
        re[k] = (int16_t)(w[k] & 0xFFFF);
        im[k] = (int16_t)(w[k] >> 16);
    }
}

static int dump(const char *dir, const char *name, const void *buf, size_t len)
{
    char path[512];
    snprintf(path, sizeof(path), "%s/%s", dir, name);
    FILE *f = fopen(path, "wb");
    if (!f) { perror(path); return -1; }
    fwrite(buf, 1, len, f);
    fclose(f);
    return 0;
}

static void print_result(const int16_t *re, const peak_t *p, int np, double fs, int quiet)
{
    if (quiet) {
        printf("%.1f\n", np ? p[0].freq : 0.0);
        return;
    }
    printf("fs = %.2f Hz, rozdzielczosc = %.2f Hz/bin, DC = %.1f LSB\n",
           fs, fs / N, re[0] * (double)(1 << SHIFT) / N);
    if (!np) { printf("brak pikow powyzej progu\n"); return; }
    printf("  #   bin      f [Hz]     |X|    ampl [LSB]\n");
    for (int i = 0; i < np; i++)
        printf("%3d  %4d  %10.1f  %7.0f  %8.1f\n",
               i, p[i].bin, p[i].freq, p[i].mag, p[i].amp);
}

static void usage(const char *a0)
{
    fprintf(stderr,
        "uzycie: %s [-k peaks] [-f fs_hz] [-t] [-l loops] [-d dir] [-q]\n"
        "        %s -i fft_out.bin [-k peaks] [-f fs_hz] [-q]   (offline)\n"
        "  -k  liczba raportowanych pikow (domyslnie 5, max %d)\n"
        "  -f  czestotliwosc probkowania (domyslnie %.2f Hz)\n"
        "  -t  TEST_MODE w xadc_capture_reader (CTRL[1])\n"
        "  -l  liczba ramek (0 = bez konca), domyslnie 1\n"
        "  -d  zapisz fft_in.bin / fft_out.bin do katalogu\n"
        "  -q  tylko czestotliwosc glownego piku\n"
        "  -s  porownanie z FFT w software (probki z BRAM_IN) + czasy\n"
        "  -r  liczba powtorzen FFT SW do pomiaru czasu (domyslnie 1000)\n"
        "  -I  fft_in.bin dla -s w trybie offline\n",
        a0, a0, MAX_PEAKS, FS_DEFAULT);
}

int main(int argc, char **argv)
{
    int kpeaks = 5, test = 0, loops = 1, quiet = 0, swcmp = 0, reps = 1000, opt;
    double fs = FS_DEFAULT;
    const char *dumpdir = NULL, *infile = NULL, *insamp = NULL;

    while ((opt = getopt(argc, argv, "k:f:tl:d:qi:sr:I:h")) != -1) {
        switch (opt) {
        case 's': swcmp = 1; break;
        case 'r': reps = atoi(optarg); if (reps < 1) reps = 1; break;
        case 'I': insamp = optarg; break;
        case 'k': kpeaks = atoi(optarg); break;
        case 'f': fs = atof(optarg); break;
        case 't': test = 1; break;
        case 'l': loops = atoi(optarg); break;
        case 'd': dumpdir = optarg; break;
        case 'q': quiet = 1; break;
        case 'i': infile = optarg; break;
        default: usage(argv[0]); return opt == 'h' ? 0 : 1;
        }
    }
    if (kpeaks < 1) kpeaks = 1;
    if (kpeaks > MAX_PEAKS) kpeaks = MAX_PEAKS;

    static uint32_t wout[N], win[N / 2];
    static int16_t re[N], im[N], xin[N];
    peak_t peaks[MAX_PEAKS];

    if (swcmp) sw_fft_init();

    // ---------------------------------------------------------- offline
    if (infile) {
        FILE *f = fopen(infile, "rb");
        if (!f) { perror(infile); return 1; }
        size_t got = fread(wout, sizeof(uint32_t), N, f);
        fclose(f);
        if (got != N) { fprintf(stderr, "%s: za krotki (%zu slow, trzeba %d)\n", infile, got, N); return 1; }
        unpack(wout, re, im);
        int np = find_peaks(re, im, fs, peaks, kpeaks);
        print_result(re, peaks, np, fs, quiet);
        if (swcmp) {
            if (!insamp) { fprintf(stderr, "-s offline wymaga -I fft_in.bin\n"); return 1; }
            f = fopen(insamp, "rb");
            if (!f) { perror(insamp); return 1; }
            got = fread(win, sizeof(uint32_t), N / 2, f);
            fclose(f);
            if (got != N / 2) { fprintf(stderr, "%s: za krotki\n", insamp); return 1; }
            unpack_in(win, xin);
            compare_sw(xin, re, im, fs, kpeaks, reps, 0.0, quiet);
        }
        return 0;
    }

    // ---------------------------------------------------------- sprzet
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("/dev/mem (uruchom jako root)"); return 1; }
    volatile uint8_t *base = mmap(NULL, MAP_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, BASE_ADDR);
    if (base == MAP_FAILED) { perror("mmap"); close(fd); return 1; }
    volatile uint8_t *ctrl = base + OFF_CTRL;
    volatile uint32_t *bin_ = (volatile uint32_t *)(base + OFF_BRAM_IN);
    volatile uint32_t *bout = (volatile uint32_t *)(base + OFF_BRAM_OUT);

    uint32_t id = rd32(ctrl, REG_ID);
    if (id != EXPECTED_ID) {
        fprintf(stderr, "zle ID: 0x%08X (oczekiwano 0x%08X) -- czy bitstream jest wgrany?\n", id, EXPECTED_ID);
        munmap((void *)base, MAP_SIZE); close(fd);
        return 1;
    }

    int rc = 0;
    for (int it = 0; loops == 0 || it < loops; it++) {
        double t0 = now_us();

        wr32(ctrl, REG_COUNT, N);
        wr32(ctrl, REG_CTRL, CTRL_START | (test ? CTRL_TEST : 0));

        uint32_t st;
        double tstart = now_us();
        for (;;) {
            st = rd32(ctrl, REG_STATUS);
            if (st & ST_DONE) break;
            if (now_us() - tstart > TIMEOUT_MS * 1000.0) {
                fprintf(stderr, "timeout: STATUS = 0x%08X (running=%u out_count=%u) -> ABORT\n",
                        st, st & ST_RUNNING, ST_OUTCNT(st));
                wr32(ctrl, REG_CTRL, CTRL_ABORT);
                rc = 2;
                goto out;
            }
            usleep(200);
        }
        double t1 = now_us();

        if (st & (ST_OVF | ST_CAPERR))
            fprintf(stderr, "uwaga: STATUS = 0x%08X%s%s\n", st,
                    (st & ST_OVF) ? " OVERFLOW" : "", (st & ST_CAPERR) ? " CAP_ERR" : "");
        if (ST_OUTCNT(st) != 2 * N)
            fprintf(stderr, "uwaga: out_count = %u (oczekiwano %d)\n", ST_OUTCNT(st), 2 * N);

        for (int k = 0; k < N; k++) wout[k] = bout[k];
        double t2 = now_us();

        unpack(wout, re, im);
        int np = find_peaks(re, im, fs, peaks, kpeaks);
        double t3 = now_us();

        double t_rd_in = 0.0;
        if (dumpdir || swcmp) {
            double ta = now_us();
            for (int k = 0; k < N / 2; k++) win[k] = bin_[k];
            t_rd_in = now_us() - ta;
        }
        if (dumpdir) {
            dump(dumpdir, "fft_in.bin", win, sizeof(win));
            dump(dumpdir, "fft_out.bin", wout, sizeof(wout));
        }

        if (loops != 1 && !quiet) printf("--- ramka %d\n", it);
        print_result(re, peaks, np, fs, quiet);
        if (!quiet)
            printf("czasy: akwizycja+FFT %.0f us, odczyt BRAM %.0f us, obliczenia %.0f us\n",
                   t1 - t0, t2 - t1, t3 - t2);
        if (swcmp) {
            unpack_in(win, xin);
            compare_sw(xin, re, im, fs, kpeaks, reps, t_rd_in, quiet);
        }
        fflush(stdout);
    }

out:
    munmap((void *)base, MAP_SIZE);
    close(fd);
    return rc;
}
