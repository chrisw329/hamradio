/* RadioNNR: WDSP's neural noise reduction (NNR) as an rdsp_nr_engine.
 *
 * Copyright (C) 2026 the Radio Monitor authors.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * This program is free software: you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation, either version 3 of the License, or (at your option)
 * any later version. It links WDSP (GPL-2.0-or-later) and the AetherSDR port
 * layer (GPL-3.0); see Vendor/README.md.
 */
#ifndef RADIONNR_H
#define RADIONNR_H

/* The generated module map for RadioDSP names its umbrella header "RadioDSP.h";
   on this case-insensitive file system that is radiodsp.h, and clang warns
   that the two spellings differ. */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnonportable-include-path"
#include "radiodsp.h"
#pragma clang diagnostic pop

#ifdef __cplusplus
extern "C" {
#endif

/* Model slots. The CW slots (2, 3) are not used. */
#define RDSP_NNR_STANDARD 0
#define RDSP_NNR_PREMIUM  1

/* A malloc'd engine running NNR model `model` on RDSP_BLOCK-frame blocks at
   RDSP_RATE; free it with rdsp_nr_engine_free. Returns NULL if `model` is not
   RDSP_NNR_STANDARD or RDSP_NNR_PREMIUM, allocation fails, WDSP cannot build
   the block, or the build does not hold `model`. set_strength treats NaN as
   the default (38) and clamps to 0..100.
   Slow (tens of ms: it plans FFTs and loads every model), so never call it
   on the worker. Creation and destruction hold one process-wide lock, since
   FFTW's planner is not thread-safe; both are safe from any non-worker
   thread.
   Model override: on every create, WDSP looks for wdsp_nnr_0.bin through
   wdsp_nnr_3.bin in the process's current working directory and prefers each
   file it finds over the built-in model for that slot. The app runs with cwd
   "/", so normally none is found; a command-line tool started from a
   directory holding such files loads them instead. */
rdsp_nr_engine *rdsp_nnr_create(int model);

#ifdef __cplusplus
}
#endif

#endif
