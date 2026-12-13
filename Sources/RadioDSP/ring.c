/* Copyright (C) 2026 the Radio Monitor authors.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "radiodsp.h"

#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* SPSC ring. Indices increase monotonically (unsigned wraparound is fine
   because capacity is a power of two dividing 2^32); fill = write - read.
   Each index is stored only by its owner and loaded with acquire by the
   other side; the owner's own index is read relaxed. */
struct rdsp_ring {
    _Alignas(64) atomic_uint widx;   /* stored by the producer only */
    _Alignas(64) atomic_uint ridx;   /* stored by the consumer only */
    unsigned mask;
    float *buf;
};

rdsp_ring *rdsp_ring_create(int capacity_frames)
{
    if (capacity_frames <= 0 || capacity_frames > (1 << 30)) return NULL;
    unsigned cap = 1;
    while (cap < (unsigned)capacity_frames) cap <<= 1;
    rdsp_ring *r = aligned_alloc(64, (sizeof *r + 63) & ~(size_t)63);
    if (!r) return NULL;
    r->buf = malloc((size_t)cap * sizeof(float));
    if (!r->buf) { free(r); return NULL; }
    atomic_init(&r->widx, 0);
    atomic_init(&r->ridx, 0);
    r->mask = cap - 1;
    return r;
}

void rdsp_ring_destroy(rdsp_ring *r)
{
    if (!r) return;
    free(r->buf);
    free(r);
}

int rdsp_ring_write(rdsp_ring *r, const float *src, int frames)
{
    if (frames <= 0) return 0;
    unsigned w = atomic_load_explicit(&r->widx, memory_order_relaxed);
    /* acquire pairs with the consumer's release in read/drop: the consumer
       has finished reading slots before we overwrite them. */
    unsigned rd = atomic_load_explicit(&r->ridx, memory_order_acquire);
    unsigned cap = r->mask + 1;
    unsigned space = cap - (w - rd);
    unsigned n = (unsigned)frames < space ? (unsigned)frames : space;
    if (n == 0) return 0;
    unsigned pos = w & r->mask;
    unsigned first = cap - pos < n ? cap - pos : n;
    memcpy(r->buf + pos, src, (size_t)first * sizeof(float));
    if (n > first) memcpy(r->buf, src + first, (size_t)(n - first) * sizeof(float));
    /* release publishes the copied samples before the new index. */
    atomic_store_explicit(&r->widx, w + n, memory_order_release);
    return (int)n;
}

int rdsp_ring_read(rdsp_ring *r, float *dst, int frames)
{
    if (frames <= 0) return 0;
    unsigned rd = atomic_load_explicit(&r->ridx, memory_order_relaxed);
    /* acquire pairs with the producer's release: samples are visible. */
    unsigned w = atomic_load_explicit(&r->widx, memory_order_acquire);
    unsigned avail = w - rd;
    unsigned n = (unsigned)frames < avail ? (unsigned)frames : avail;
    if (n == 0) return 0;
    unsigned cap = r->mask + 1;
    unsigned pos = rd & r->mask;
    unsigned first = cap - pos < n ? cap - pos : n;
    memcpy(dst, r->buf + pos, (size_t)first * sizeof(float));
    if (n > first) memcpy(dst + first, r->buf, (size_t)(n - first) * sizeof(float));
    /* release hands the slots back only after we finished copying out. */
    atomic_store_explicit(&r->ridx, rd + n, memory_order_release);
    return (int)n;
}

int rdsp_ring_fill(const rdsp_ring *r)
{
    /* Load read index first: it can only grow, so w - rd cannot go negative
       (loading w first could see a stale w behind a newer rd). */
    unsigned rd = atomic_load_explicit(&((rdsp_ring *)r)->ridx, memory_order_acquire);
    unsigned w = atomic_load_explicit(&((rdsp_ring *)r)->widx, memory_order_acquire);
    return (int)(w - rd);
}

void rdsp_ring_drop(rdsp_ring *r, int frames)
{
    if (frames <= 0) return;
    unsigned rd = atomic_load_explicit(&r->ridx, memory_order_relaxed);
    unsigned w = atomic_load_explicit(&r->widx, memory_order_acquire);
    unsigned avail = w - rd;
    unsigned n = (unsigned)frames < avail ? (unsigned)frames : avail;
    if (n) atomic_store_explicit(&r->ridx, rd + n, memory_order_release);
}
