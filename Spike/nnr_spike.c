/* Copyright (C) 2026 the Radio Monitor authors.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
/* nnr-spike: WAV in -> WAV out through WDSP NNR (throwaway spike). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sndfile.h>
#include "aether_wdsp.h"

#define BLOCK 256
#define RATE 48000

static double now_s(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec * 1e-9;
}

int main(int argc, char** argv)
{
    const char* inpath = NULL;
    const char* outpath = NULL;
    int model = 0;
    double floor_db = -25.0;
    int npos = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--model") && i + 1 < argc) model = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--floor") && i + 1 < argc) floor_db = atof(argv[++i]);
        else if (npos == 0) { inpath = argv[i]; npos++; }
        else if (npos == 1) { outpath = argv[i]; npos++; }
        else { npos = 99; }
    }
    if (npos != 2 || (model != 0 && model != 1)) {
        fprintf(stderr, "usage: %s <in.wav> <out.wav> [--model 0|1] [--floor <dB>]\n", argv[0]);
        return 1;
    }

    SF_INFO si;
    memset(&si, 0, sizeof si);
    SNDFILE* in = sf_open(inpath, SFM_READ, &si);
    if (!in) { fprintf(stderr, "cannot open %s: %s\n", inpath, sf_strerror(NULL)); return 1; }
    if (si.samplerate != RATE || si.channels != 1) {
        fprintf(stderr, "input must be 48 kHz mono (got %d Hz, %d ch)\n", si.samplerate, si.channels);
        sf_close(in);
        return 2;
    }

    sf_count_t frames = si.frames;
    sf_count_t nblocks = frames / BLOCK;
    SF_INFO so = si;
    so.frames = 0;
    SNDFILE* out = sf_open(outpath, SFM_WRITE, &so);
    if (!out) { fprintf(stderr, "cannot open %s: %s\n", outpath, sf_strerror(NULL)); sf_close(in); return 1; }

    double* bin = calloc(BLOCK * 2, sizeof(double));
    double* bout = calloc(BLOCK * 2, sizeof(double));
    float* fbuf = calloc(BLOCK, sizeof(float));
    if (!bin || !bout || !fbuf) { fprintf(stderr, "out of memory\n"); return 1; }

    double t0 = now_s();
    NNR nnr = create_nnr(1, 0, BLOCK, bin, bout, RATE, floor_db, 1);
    double create_ms = (now_s() - t0) * 1000.0;
    if (!nnr) { fprintf(stderr, "create_nnr failed\n"); return 1; }
    setModel_nnr(nnr, model);
    int got_model = getModel_nnr(nnr);
    int delay = getDelay_nnr(nnr);

    double proc = 0.0;
    for (sf_count_t b = 0; b < nblocks; b++) {
        if (sf_readf_float(in, fbuf, BLOCK) != BLOCK) { fprintf(stderr, "short read\n"); return 1; }
        for (int i = 0; i < BLOCK; i++) { bin[2 * i] = fbuf[i]; bin[2 * i + 1] = 0.0; }
        double t1 = now_s();
        xnnr(nnr, 0);
        proc += now_s() - t1;
        for (int i = 0; i < BLOCK; i++) fbuf[i] = (float)bout[2 * i];
        if (sf_writef_float(out, fbuf, BLOCK) != BLOCK) { fprintf(stderr, "write failed\n"); return 1; }
    }

    destroy_nnr(nnr);
    sf_close(in);
    sf_close(out);
    free(bin); free(bout); free(fbuf);

    double audio_s = (double)(nblocks * BLOCK) / RATE;
    printf("model=%d\n", got_model);
    printf("create_ms=%.3f\n", create_ms);
    printf("delay_frames=%d\n", delay);
    printf("rtf=%.5f\n", audio_s > 0 ? proc / audio_s : 0.0);
    return 0;
}
