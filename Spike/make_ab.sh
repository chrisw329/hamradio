#!/usr/bin/env bash
# Copyright (C) 2026 the Radio Monitor authors.
# SPDX-License-Identifier: GPL-3.0-or-later
# Task 4 Step 1: run each voice fixture through NNR and build A/B listening files.
# For every fixture, model (0 Standard, 1 Premium) and mask floor (-15, -25, -40 dB):
#   Spike/out/<fixture>.m<model>.f<floor>.wav     filtered audio
#   Spike/out/<fixture>.m<model>.f<floor>.ab.wav  8 s raw, then the SAME 8 s filtered, repeating (starts with RAW);
#                                                  filtered is shifted by delay_frames so the words line up
# Also prints one line per run: fixture model floor create_ms delay_frames rtf
set -euo pipefail
cd "$(dirname "$0")/.."
TOOL=Spike/build/nnr-spike
[[ -x $TOOL ]] || { echo "build Spike first: cmake -S Spike -B Spike/build && cmake --build Spike/build" >&2; exit 1; }
mkdir -p Spike/out
SEG=8
for fx in "$@"; do
  in=Fixtures/raw/$fx.wav
  [[ -f $in ]] || { echo "missing $in" >&2; continue; }
  dur=$(soxi -D "$in")
  for m in 0 1; do
    for fl in -15 -25 -40; do
      base=Spike/out/$fx.m$m.f${fl#-}
      out=$($TOOL "$in" "$base.wav" --model $m --floor $fl 2>/dev/null)
      delay=$(echo "$out" | awk -F= '/delay_frames/{print $2}')
      echo "$fx m$m f$fl $(echo "$out" | tr '\n' ' ')"
      # align: drop the filter's delay from the front, pad the end back to full length
      sox "$base.wav" "$base.aligned.wav" trim ${delay}s pad 0 1 trim 0 "$dur"
      parts=()
      t=0
      while (( $(echo "$t + $SEG <= $dur" | bc) )); do
        sox "$in" "$base.r$t.wav" trim "$t" "$SEG"
        sox "$base.aligned.wav" "$base.f$t.wav" trim "$t" "$SEG"
        parts+=("$base.r$t.wav" "$base.f$t.wav")
        t=$(echo "$t + $SEG" | bc)
      done
      sox "${parts[@]}" "$base.ab.wav"
      rm -f "${parts[@]}" "$base.aligned.wav"
    done
  done
done
