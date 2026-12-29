#!/usr/bin/env bash
# Draws docs/demo.gif. Needs ffmpeg and a release build.
set -euo pipefail
cd "$(dirname "$0")/.."
FRAMES="$(mktemp -d)"
trap 'rm -rf "$FRAMES"' EXIT
mkdir -p docs
.build/release/Drawl --frames "$FRAMES" Sources/DrawlCore/Choreography.swift
ffmpeg -loglevel error -y -framerate 20 -i "$FRAMES/%04d.png" \
    -vf "split[a][b];[a]palettegen=max_colors=96:stats_mode=full[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
    -loop 0 docs/demo.gif
ls -lh docs/demo.gif
