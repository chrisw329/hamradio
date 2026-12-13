#!/bin/bash
# Copyright (C) 2026 the Radio Monitor authors.
# SPDX-License-Identifier: GPL-3.0-or-later
# Sanity checks for nnr-spike. Run from repo root: bash Spike/check.sh
cd "$(dirname "$0")/.." || exit 1
BIN=Spike/build/nnr-spike
OUT=Spike/out
if [ ! -x "$BIN" ]; then
    echo "error: $BIN missing; build with: cmake -S Spike -B Spike/build && cmake --build Spike/build" >&2
    exit 1
fi
mkdir -p "$OUT"
rc=0
fail() { echo "FAIL: $1"; rc=1; }
rms() { sox "$1" -n trim 5 stat 2>&1 | awk '/RMS +amplitude/{print $3}'; }

# 1. Engaged
sox -n -r 48000 -c 1 -b 16 "$OUT/tone.wav" synth 10 sine 1000 vol 0.1
sox -n -r 48000 -c 1 -b 16 "$OUT/noise.wav" synth 10 whitenoise vol 0.01
sox -m "$OUT/tone.wav" "$OUT/noise.wav" "$OUT/mix.wav"
if "$BIN" "$OUT/mix.wav" "$OUT/mix_out.wav" --model 0 --floor -40 >"$OUT/mix.log" 2>/dev/null; then
    rin=$(rms "$OUT/mix.wav"); rout=$(rms "$OUT/mix_out.wav")
    if awk -v i="$rin" -v o="$rout" 'BEGIN{exit !(i>0 && o/i<=0.18)}'; then echo PASS
    else fail "engaged: RMS in=$rin out=$rout ratio=$(awk -v i="$rin" -v o="$rout" 'BEGIN{print o/i}') (need <=0.18)"; fi
else fail "engaged: nnr-spike exited non-zero"; fi

# 2. Silence
sox -n -r 48000 -c 1 -b 16 "$OUT/silence.wav" trim 0 5
if "$BIN" "$OUT/silence.wav" "$OUT/silence_out.wav" >/dev/null 2>&1; then
    mx=$(sox "$OUT/silence_out.wav" -n stat 2>&1 | awk '/Maximum +amplitude/{print $3}')
    if awk -v m="$mx" 'BEGIN{exit !(m!="" && m<0.001)}'; then echo PASS
    else fail "silence: max amplitude $mx (need <0.001)"; fi
else fail "silence: nnr-spike exited non-zero"; fi

# 3. Length (use odd-length input so rounding matters)
sox -n -r 48000 -c 1 -b 16 "$OUT/odd.wav" synth 3 sine 500 vol 0.1 trim 0 =100003s 2>/dev/null \
  || sox "$OUT/tone.wav" "$OUT/odd.wav" trim 0 100003s
if "$BIN" "$OUT/odd.wav" "$OUT/odd_out.wav" >/dev/null 2>&1; then
    fin=$(soxi -s "$OUT/odd.wav"); fo=$(soxi -s "$OUT/odd_out.wav")
    want=$(( fin / 256 * 256 ))
    if [ "$fo" = "$want" ]; then echo PASS; else fail "length: in=$fin out=$fo expected=$want"; fi
else fail "length: nnr-spike exited non-zero"; fi
exit $rc
