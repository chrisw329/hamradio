/* Compiles Vendor/wdsp/upstream/main.c (WDSP's channel thread, GPL-2.0-or-later)
   for the CWDSP target. SwiftPM treats any target with a source file named
   main.c as an executable, so Package.swift excludes that file and builds it
   through this wrapper instead; the verbatim copy stays untouched. Its quoted
   includes still resolve from its own directory. */
#include "wdsp/upstream/main.c"
