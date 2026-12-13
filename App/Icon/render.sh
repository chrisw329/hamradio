#!/bin/sh
# Copyright (C) 2026 the Radio Monitor authors.
# SPDX-License-Identifier: GPL-3.0-or-later
# Renders AppIcon.svg into the app's asset catalog. Needs rsvg-convert (brew install librsvg).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out="$here/../RadioMonitor/Assets.xcassets/AppIcon.appiconset"
mkdir -p "$out"
for pt in 16 32 128 256 512; do
  rsvg-convert -w "$pt" -h "$pt" "$here/AppIcon.svg" -o "$out/icon_${pt}x${pt}.png"
  rsvg-convert -w $((pt * 2)) -h $((pt * 2)) "$here/AppIcon.svg" -o "$out/icon_${pt}x${pt}@2x.png"
done
{
  printf '{\n  "images" : [\n'
  sep=''
  for pt in 16 32 128 256 512; do
    for s in 1 2; do
      suffix=''; [ "$s" = 2 ] && suffix='@2x'
      printf '%s    { "filename" : "icon_%sx%s%s.png", "idiom" : "mac", "scale" : "%sx", "size" : "%sx%s" }' \
        "$sep" "$pt" "$pt" "$suffix" "$s" "$pt" "$pt"
      sep=',
'
    done
  done
  printf '\n  ],\n  "info" : { "author" : "xcode", "version" : 1 }\n}\n'
} > "$out/Contents.json"
printf '{\n  "info" : { "author" : "xcode", "version" : 1 }\n}\n' > "$out/../Contents.json"
echo "Rendered into $out"
