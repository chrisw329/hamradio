/* CWDSP: build wrapper for WDSP's upstream/main.c.
 *
 * Copyright (C) 2026 the RadioCore authors.
 * SPDX-License-Identifier: GPL-2.0-or-later
 *
 * This file includes Vendor/wdsp/upstream/main.c (WDSP, Copyright (C) 2013
 * Warren Pratt, NR0V, GPL-2.0-or-later) and is distributed under the same
 * licence. The AetherSDR port layer it is compiled with is GPL-3.0; see
 * Vendor/README.md.
 *
 * SwiftPM treats any target with a source file named main.c as an
 * executable, so Package.swift excludes that file and builds it through this
 * wrapper instead; the verbatim copy stays untouched. Its quoted includes
 * still resolve from its own directory.
 */
#include "wdsp/upstream/main.c"
