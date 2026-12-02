/* DiagPC - estresse de CPU com AVX2/FMA (ou AVX/SSE2) e verificacao de calculo.
   Uso: avx_stress.exe <segundos> [threads]
   Saida (1x por segundo): "it=<iteracoes> err=<erros> modo=<avx2|avx|sse2> threads=<n>"
   feito para o DiagPC (Danilo Americo) */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <immintrin.h>

static volatile LONG g_run = 1;
static volatile LONG64 g_it = 0, g_err = 0;
static int g_modo = 0; /* 2=avx2+fma, 1=avx, 0=sse2 */

#define BUF 2048 /* 16 KB de doubles por thread (cabe na L1/L2) */

__attribute__((target("avx2,fma"), noinline, noipa))
static double kernel_avx2(const double *b) {
    __m256d a0 = _mm256_set1_pd(1.0), a1 = _mm256_set1_pd(1.1), a2 = _mm256_set1_pd(1.2), a3 = _mm256_set1_pd(1.3);
    __m256d a4 = _mm256_set1_pd(1.4), a5 = _mm256_set1_pd(1.5), a6 = _mm256_set1_pd(1.6), a7 = _mm256_set1_pd(1.7);
    const __m256d m = _mm256_set1_pd(0.999999), c = _mm256_set1_pd(1e-7);
    for (int r = 0; r < 64; r++) {
        for (int i = 0; i < BUF; i += 8) {
            __m256d x = _mm256_loadu_pd(b + i), y = _mm256_loadu_pd(b + i + 4);
            a0 = _mm256_fmadd_pd(a0, m, _mm256_mul_pd(x, c)); a1 = _mm256_fmadd_pd(a1, m, _mm256_mul_pd(y, c));
            a2 = _mm256_fmadd_pd(a2, x, c); a3 = _mm256_fmadd_pd(a3, y, c);
            a4 = _mm256_fmsub_pd(a4, m, c); a5 = _mm256_fmadd_pd(a5, m, x);
            a6 = _mm256_fnmadd_pd(a6, c, a6); a7 = _mm256_fmadd_pd(a7, m, y);
            a2 = _mm256_mul_pd(a2, m); a3 = _mm256_mul_pd(a3, m); a5 = _mm256_mul_pd(a5, c); a7 = _mm256_mul_pd(a7, c);
        }
    }
    __m256d s = _mm256_add_pd(_mm256_add_pd(_mm256_add_pd(a0, a1), _mm256_add_pd(a2, a3)), _mm256_add_pd(_mm256_add_pd(a4, a5), _mm256_add_pd(a6, a7)));
    double o[4]; _mm256_storeu_pd(o, s);
    return o[0] + o[1] + o[2] + o[3];
}

__attribute__((target("avx"), noinline, noipa))
static double kernel_avx(const double *b) {
    __m256d a0 = _mm256_set1_pd(1.0), a1 = _mm256_set1_pd(1.1), a2 = _mm256_set1_pd(1.2), a3 = _mm256_set1_pd(1.3);
    const __m256d m = _mm256_set1_pd(0.999999), c = _mm256_set1_pd(1e-7);
    for (int r = 0; r < 64; r++) {
        for (int i = 0; i < BUF; i += 8) {
            __m256d x = _mm256_loadu_pd(b + i), y = _mm256_loadu_pd(b + i + 4);
            a0 = _mm256_add_pd(_mm256_mul_pd(a0, m), _mm256_mul_pd(x, c));
            a1 = _mm256_add_pd(_mm256_mul_pd(a1, m), _mm256_mul_pd(y, c));
            a2 = _mm256_add_pd(_mm256_mul_pd(a2, x), c);
            a3 = _mm256_add_pd(_mm256_mul_pd(a3, y), c);
            a2 = _mm256_mul_pd(a2, m); a3 = _mm256_mul_pd(a3, m);
        }
    }
    __m256d s = _mm256_add_pd(_mm256_add_pd(a0, a1), _mm256_add_pd(a2, a3));
    double o[4]; _mm256_storeu_pd(o, s);
    return o[0] + o[1] + o[2] + o[3];
}

__attribute__((noinline, noipa))
static double kernel_sse(const double *b) {
    __m128d a0 = _mm_set1_pd(1.0), a1 = _mm_set1_pd(1.1), a2 = _mm_set1_pd(1.2), a3 = _mm_set1_pd(1.3);
    const __m128d m = _mm_set1_pd(0.999999), c = _mm_set1_pd(1e-7);
    for (int r = 0; r < 64; r++) {
        for (int i = 0; i < BUF; i += 4) {
            __m128d x = _mm_loadu_pd(b + i), y = _mm_loadu_pd(b + i + 2);
            a0 = _mm_add_pd(_mm_mul_pd(a0, m), _mm_mul_pd(x, c));
            a1 = _mm_add_pd(_mm_mul_pd(a1, m), _mm_mul_pd(y, c));
            a2 = _mm_mul_pd(_mm_add_pd(_mm_mul_pd(a2, x), c), m);
            a3 = _mm_mul_pd(_mm_add_pd(_mm_mul_pd(a3, y), c), m);
        }
    }
    __m128d s = _mm_add_pd(_mm_add_pd(a0, a1), _mm_add_pd(a2, a3));
    double o[2]; _mm_storeu_pd(o, s);
    return o[0] + o[1];
}

__attribute__((noinline, noipa)) static double roda(const double *b) {
    if (g_modo == 2) return kernel_avx2(b);
    if (g_modo == 1) return kernel_avx(b);
    return kernel_sse(b);
}

static DWORD WINAPI worker(LPVOID p) {
    (void)p;
    double *b = (double *)_aligned_malloc(BUF * sizeof(double), 64);
    for (int i = 0; i < BUF; i++) b[i] = 0.5 + (double)(i % 97) / 193.0;
    double ref = roda(b);
    while (g_run) {
        double v = roda(b);
        if (memcmp(&v, &ref, sizeof(double)) != 0) InterlockedIncrement64(&g_err);
        InterlockedIncrement64(&g_it);
    }
    _aligned_free(b);
    return 0;
}

int main(int argc, char **argv) {
    int seg = argc > 1 ? atoi(argv[1]) : 60;
    int n = argc > 2 ? atoi(argv[2]) : 0;
    if (n <= 0) n = (int)GetActiveProcessorCount(ALL_PROCESSOR_GROUPS);
    if (n <= 0) n = 1;
    if (n > 256) n = 256;
    __builtin_cpu_init();
    if (__builtin_cpu_supports("avx2") && __builtin_cpu_supports("fma")) g_modo = 2;
    else if (__builtin_cpu_supports("avx")) g_modo = 1;
    const char *nome = g_modo == 2 ? "avx2" : (g_modo == 1 ? "avx" : "sse2");
    setvbuf(stdout, NULL, _IONBF, 0);
    printf("INICIO modo=%s threads=%d\n", nome, n);
    HANDLE *h = (HANDLE *)calloc((size_t)n, sizeof(HANDLE));
    for (int i = 0; i < n; i++) {
        h[i] = CreateThread(NULL, 0, worker, NULL, 0, NULL);
        SetThreadPriority(h[i], THREAD_PRIORITY_BELOW_NORMAL);
    }
    for (int s = 0; s < seg; s++) {
        Sleep(1000);
        printf("it=%lld err=%lld modo=%s threads=%d\n", (long long)g_it, (long long)g_err, nome, n);
    }
    g_run = 0;
    for (int i = 0; i < n; i++) { WaitForSingleObject(h[i], 5000); CloseHandle(h[i]); }
    printf("FIM it=%lld err=%lld modo=%s threads=%d\n", (long long)g_it, (long long)g_err, nome, n);
    return g_err ? 2 : 0;
}
