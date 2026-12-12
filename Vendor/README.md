# Vendor

## wdsp

- Source repository: https://github.com/aethersdr/AetherSDR, directory `third_party/wdsp/`
- AetherSDR commit: `85f72a3fc42e74830f541f803551fb577b64a9a7`
- WDSP upstream revision: `e69de50d1d702216098019013899ad87534c64e0`
- Licences: WDSP is GPL-2.0-or-later; the AetherSDR port layer is GPL-3.0.
- Do not edit anything under `Vendor/wdsp`. It is a verbatim copy; update it only by re-copying from a new upstream commit.
- AetherSDR's own changes to upstream WDSP are listed in `wdsp/AETHERSDR-PATCHES.md`.

### How the package builds it

`Package.swift` builds WDSP as the C target `CWDSP`, mirroring the non-Windows branch of
`wdsp/CMakeLists.txt`: every `wdsp/upstream/*.c` except `snoop.c`, plus `wdsp/port/wdsp_port.c`,
with `-std=gnu11 -O3 -w -include wdsp_port.h` and the header search paths `wdsp/upstream` and
`wdsp/port/include`. The public header is `wdsp/include/aether_wdsp.h`. FFTW is linked statically
from `/opt/homebrew/lib/libfftw3.a`, so the app carries no Homebrew dylib (Homebrew's `fftw` must
be installed to build).

The target's path is `Vendor`, not `Vendor/wdsp`: SwiftPM treats any target containing a source
file named `main.c` as an executable, so `wdsp/upstream/main.c` is excluded and compiled through
`Vendor/wdsp_main.c`, a one-line wrapper that `#include`s it. Everything under `wdsp/` stays
verbatim.

`Sources/RadioNNR` (GPL-3.0-or-later) wraps WDSP's neural noise reduction as an `rdsp_nr_engine`.
Every NNR create loads `wdsp_nnr_0.bin`…`wdsp_nnr_3.bin` from the process's working directory, when
present, in place of the built-in models (the app runs with cwd `/`); see `radionnr.h`.
