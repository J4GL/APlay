#!/bin/bash
# impl: VLC-001 rules 1-4 — vendor libvlc from an installed VLC.app into Vendor/libvlc/
#
# Copies only what Play needs: the two dylibs, the headers, and a curated
# allowlist of plugins (VLC-001 rule 2). An allowlist, not an exclusion list —
# a new VLC release that adds plugins must not silently grow the bundle.
set -euo pipefail

# impl: VLC-001 rule 5b — `--merge-slice` adds the *other* architecture to what
# is already vendored, because VideoLAN ships one VLC.app per architecture and
# AGENTS.md rule 9 requires a universal payload.
#
# Usage: scripts/vendor_libvlc.sh                       # copy from $VLC_APP (arm64 or x86_64)
#        VLC_APP_SLICE=/path/VLC.app \
#          scripts/vendor_libvlc.sh --merge-slice       # lipo that arch into Vendor/libvlc
VLC_APP="${VLC_APP:-/Applications/VLC.app}"
SRC="$VLC_APP/Contents/MacOS"
DEST="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/Vendor/libvlc"

die() { echo "vendor_libvlc: $*" >&2; exit 1; }

vlc_version() {
  # The git hash matters as much as the version: two revisions inside one fat
  # file is a bug that only shows on the architecture nobody develops on.
  "$1/Contents/MacOS/VLC" --version 2>/dev/null | head -1 \
    | sed -n 's/^VLC version \(.*\)$/\1/p'
}

# --- rule 5b: merge the other architecture into an existing Vendor/libvlc ----
if [ "${1:-}" = "--merge-slice" ]; then
  SLICE_APP="${VLC_APP_SLICE:?set VLC_APP_SLICE=/path/to/the-other/VLC.app}"
  SLICE_SRC="$SLICE_APP/Contents/MacOS"
  [ -d "$SLICE_SRC/plugins" ] || die "no plugins dir at $SLICE_SRC/plugins"
  [ -f "$DEST/lib/libvlc.5.dylib" ] || die "nothing vendored yet — run without --merge-slice first"

  slice_ver="$(vlc_version "$SLICE_APP")"
  case "$slice_ver" in
    3.*) ;;
    *) die "unsupported VLC version '${slice_ver:-unknown}' at $SLICE_APP (need 3.x)" ;;
  esac
  # The vendored side has no VLC binary to ask, so its version is read from the
  # headers that were copied with it (rule 1 — they are committed beside them).
  vendored_ver="$(awk '/^# *define LIBVLC_VERSION_(MAJOR|MINOR|REVISION)/ {
      gsub(/[()]/, "", $4); print $4 }' \
    "$DEST/include/vlc/libvlc_version.h" | paste -sd. -)"
  case "$slice_ver" in
    "$vendored_ver"*) ;;
    *) die "version mismatch: vendored $vendored_ver, slice $slice_ver — rule 5b forbids mixing" ;;
  esac

  slice_arch="$(lipo -archs "$SLICE_SRC/lib/libvlc.5.dylib")"
  echo "vendor_libvlc: merging $slice_arch from $SLICE_APP (VLC $slice_ver)"

  merged=0; skipped=0; absent=()
  merge_one() {  # $1 = path under Vendor, $2 = matching path in the slice source
    local dest="$1" src="$2"
    [ -f "$src" ] || { absent+=("$(basename "$dest")"); return; }
    # rule 6 — idempotent: a file that already carries the arch is left alone.
    if lipo -archs "$dest" | tr ' ' '\n' | grep -qx "$slice_arch"; then
      skipped=$((skipped + 1)); return
    fi
    lipo -create "$dest" "$src" -output "$dest.fat" || die "lipo failed for $dest"
    mv "$dest.fat" "$dest"
    merged=$((merged + 1))
  }

  merge_one "$DEST/lib/libvlc.5.dylib"     "$SLICE_SRC/lib/libvlc.5.dylib"
  merge_one "$DEST/lib/libvlccore.9.dylib" "$SLICE_SRC/lib/libvlccore.9.dylib"
  # rule 5b — only what is already vendored: the allowlist stays the one place
  # that decides *which* plugins exist, and a second source cannot add one.
  for f in "$DEST/plugins"/*.dylib; do
    merge_one "$f" "$SLICE_SRC/plugins/$(basename "$f")"
  done

  if [ ${#absent[@]} -gt 0 ]; then
    echo "vendor_libvlc: WARNING ${#absent[@]} vendored file(s) absent from the slice source:" >&2
    printf '  %s\n' "${absent[@]}" >&2
    die "a bundle missing $slice_arch for those files is not universal (AGENTS.md rule 9)"
  fi
  echo "vendor_libvlc: merged $merged file(s), $skipped already had $slice_arch"
  echo "vendor_libvlc: $(lipo -archs "$DEST/lib/libvlc.5.dylib") -> $DEST"
  echo "vendor_libvlc: ok"
  exit 0
fi

# --- rule 3: fail loudly on a bad source ------------------------------------
[ -d "$VLC_APP" ] || die "no VLC.app at $VLC_APP (set VLC_APP=/path/to/VLC.app)"
[ -d "$SRC/plugins" ] || die "no plugins dir at $SRC/plugins"
[ -f "$SRC/lib/libvlc.5.dylib" ] || die "no libvlc.5.dylib at $SRC/lib"
[ -d "$SRC/include/vlc" ] || die "no headers at $SRC/include/vlc"

# impl: VLC-001 rule 5 — either architecture is a valid starting point; the
# other one is added afterwards with --merge-slice (rule 5b).
arch="$(lipo -archs "$SRC/lib/libvlc.5.dylib" 2>/dev/null || echo unknown)"
case "$arch" in
  *arm64*|*x86_64*) ;;
  *) die "libvlc.5.dylib is neither arm64 nor x86_64: $arch" ;;
esac

ver="$("$SRC/../MacOS/VLC" --version 2>/dev/null | head -1 | sed -n 's/^VLC version \([0-9][0-9.]*\).*/\1/p')"
case "$ver" in
  3.*) ;;
  *) die "unsupported VLC version '${ver:-unknown}' (need 3.x)" ;;
esac

# --- rule 2: the plugin allowlist -------------------------------------------
# Grouped by VLC module category. Every entry earns its place for LOCAL FILE
# playback of the containers in FormatCatalog (MEDIA-002 rule 2), plus
# subtitles (TRACK-001) and audio track selection (TRACK-003).
#
# To add one back: put it in the right group with a comment saying which file
# or feature needed it, and re-run VLC-001-H4.
PLUGINS=(
  # access — local files only. No network, no optical disc, no capture.
  filesystem imem

  # stream_filter — read caching and container preprocessing
  cache_read cache_block prefetch skiptags inflate decomp record

  # demux — the containers Play declares it can open
  mp4 mkv avi asf ps ts es ogg flacsys h26x mpgv nsv nuv pva ty
  rawvid rawaud rawdv wav aiff au caf voc xa mjpeg image diracsys
  subtitle directory_demux playlist adf demux_stl es

  # codec — video. avcodec covers the great majority; the rest are formats
  # avcodec declines or that macOS accelerates.
  avcodec videotoolbox dav1d cvpx jpeg png rawvideo cdg

  # codec — audio. A52/DTS/AAC decoding lives inside avcodec in VLC 3.0.x;
  # only their packetizers exist as standalone plugins (see below).
  faad flac opus vorbis speex mpg123 adpcm araw g711 lpcm
  uleaddvaudio aes3

  # codec — subtitles. Every renderer FormatCatalog's sidecar list implies.
  subsdec subsusf subsdelay webvtt ttml substx3g spudec dvbsub svcdsub
  cvdsub textst stl kate aribsub cc scte18 scte27 telx

  # packetizer — required between demuxer and decoder; all small
  packetizer_copy packetizer_h264 packetizer_hevc packetizer_mpeg4video
  packetizer_mpeg4audio packetizer_mpegvideo packetizer_mpegaudio
  packetizer_a52 packetizer_dts packetizer_flac packetizer_mlp
  packetizer_vc1 packetizer_av1 packetizer_dirac h26x

  # video_output — macOS. caopengllayer is what set_nsobject renders into.
  vout_macosx caopengllayer glconv_cvpx vdummy
  # vmem — memory output behind libvlc_video_set_callbacks: the seek-bar
  # thumbnail decoder (PLAY-THUMB-006) renders frames into a buffer with it.
  vmem

  # video_chroma / video_filter — format conversion and rotation metadata
  swscale i420_rgb i420_yuy2 i422_i420 i422_yuy2 yuy2_i420 yuy2_i422
  i420_nv12 i420_10_p010 grey_yuv rv32 yuvp chain scale
  deinterlace transform

  # text_renderer — subtitle rendering. libass honours ASS/SSA styling.
  freetype libass

  # audio_output — CoreAudio
  auhal adummy

  # audio_filter — mixing, resampling, format conversion
  audio_format float_mixer integer_mixer simple_channel_mixer
  trivial_channel_mixer dolby_surround_decoder headphone_channel_mixer
  mono remap scaletempo speex_resampler ugly_resampler tospdif spdif gain

  # misc — xml is required by the TTML/USF subtitle parsers
  xml
)

# --- copy --------------------------------------------------------------------
echo "vendor_libvlc: source $VLC_APP (VLC $ver, $arch)"
rm -rf "$DEST/lib" "$DEST/plugins"
mkdir -p "$DEST/lib" "$DEST/plugins" "$DEST/include"

# headers (committed to git)
rm -rf "$DEST/include/vlc"
cp -R "$SRC/include/vlc" "$DEST/include/vlc"

# dylibs, preserving the versioned symlinks
cp -a "$SRC/lib/libvlc.5.dylib" "$SRC/lib/libvlccore.9.dylib" "$DEST/lib/"
ln -sf libvlc.5.dylib     "$DEST/lib/libvlc.dylib"
ln -sf libvlccore.9.dylib "$DEST/lib/libvlccore.dylib"

copied=0
missing=()
for p in "${PLUGINS[@]}"; do
  f="$SRC/plugins/lib${p}_plugin.dylib"
  if [ -f "$f" ]; then
    # Some names appear twice across groups (h26x, es); skip if already copied.
    [ -f "$DEST/plugins/lib${p}_plugin.dylib" ] && continue
    cp "$f" "$DEST/plugins/"
    copied=$((copied + 1))
  else
    missing+=("$p")
  fi
done

# rule 2: these must never be copied, whatever the allowlist says
for banned in macosx osx_notifications; do
  rm -f "$DEST/plugins/lib${banned}_plugin.dylib"
done
rm -f "$DEST/plugins/plugins.dat"

if [ ${#missing[@]} -gt 0 ]; then
  echo "vendor_libvlc: WARNING ${#missing[@]} allowlisted plugin(s) not found in this VLC:" >&2
  printf '  %s\n' "${missing[@]}" >&2
fi

size_mb=$(( $(find "$DEST/plugins" "$DEST/lib" -type f -exec wc -c {} + | tail -1 | awk '{print $1}') / 1048576 ))
echo "vendor_libvlc: copied $copied plugins + 2 dylibs = ${size_mb} MB -> $DEST"
echo "vendor_libvlc: ok"
