#!/usr/bin/env bash
# impl: PLAY-THUMB-006, 010 — the colour bars in every other container Play
# plays, plus an audio-only file.
#
# The source is TEST-001's colorbars-10s-v1.mp4 (scripts/make_fixtures.sh), so
# each copy keeps its one-colour-per-second guarantee and a thumbnail's colour
# still proves which frame it is. Needs ffmpeg (test-only; never bundled).
# Outputs go beside it in the gitignored fixture cache; existing files are kept.
set -euo pipefail
cd "$(dirname "$0")/.."

TIMEOUT="${FIXTURE_TIMEOUT:-120}"
DIR="$HOME/Library/Caches/gl.j4.Play/Fixtures"
SRC="$DIR/colorbars-10s-v1.mp4"

command -v ffmpeg >/dev/null || { echo "container_fixtures: ffmpeg not found" >&2; exit 1; }
[ -f "$SRC" ] || timeout 320 scripts/make_fixtures.sh

make() {  # make <name> <ffmpeg input and output args...>
  local out="$DIR/$1"; shift
  if [ -f "$out" ]; then echo "container_fixtures: cached  $(basename "$out")"; return; fi
  timeout "$TIMEOUT" ffmpeg -nostdin -loglevel error -y "$@" "$out"
  echo "container_fixtures: ok      $(basename "$out") ($(wc -c < "$out" | tr -d ' ') bytes)"
}

# Remuxed: same H.264 stream, different container.
make colorbars-10s.mov -i "$SRC" -c copy
make colorbars-10s.mkv -i "$SRC" -c copy
make colorbars-10s.ts  -i "$SRC" -c copy
# AVI carries MPEG-4 Part 2 (XviD/DivX), as real AVI files do. H.264 with
# B-frames remuxed into AVI has no presentation timestamps, and libvlc drops
# every frame of it as late *in the main player too* (measured: 167 drops in 6 s,
# no hover) — a broken file, not a container to support.
make colorbars-10s.avi -i "$SRC" -c:v mpeg4 -q:v 2 -g 30
# Re-encoded: WebM allows only VP8/VP9/AV1. One keyframe per second keeps a
# precise seek cheap; the colours survive a lossy encode at this bitrate.
make colorbars-10s.webm -i "$SRC" -c:v libvpx-vp9 -b:v 1M -g 30
# PLAY-THUMB-010: audio only, a 10 s 440 Hz tone — in a *video* container,
# because Play opens only video extensions (FormatCatalog); an .m4a is refused
# before it reaches libvlc.
make tone-10s.mkv -f lavfi -i sine=frequency=440:duration=10 -c:a aac
