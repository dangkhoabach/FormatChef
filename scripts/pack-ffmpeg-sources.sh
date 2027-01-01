#!/usr/bin/env bash
# Packs the sources of the bundled ffmpeg, ffprobe, cjxl and djxl, and of every
# library linked into them, into release-output/FormatChef-ffmpeg-sources-<version>.tar:
# the pinned tarballs as they were published, with the scripts that build them.
# Each release carries it, as the LGPL asks.
#
#   ./scripts/pack-ffmpeg-sources.sh
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=media-pins.sh
source scripts/media-pins.sh

DOWNLOADS=build/ffmpeg/downloads
NAME="FormatChef-ffmpeg-sources-$FFMPEG_VERSION"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$DOWNLOADS" "$STAGE/$NAME/scripts" release-output

# Linked in: these have to be offered. The build tools are downloaded by the script.
for library in FFMPEG LAME DAV1D SVTAV1 VPX OPUS OGG VORBIS WEBP ASS FREETYPE FRIBIDI HARFBUZZ JXL HIGHWAY BROTLI LCMS; do
  url_name="${library}_URL" sha_name="${library}_SHA256" version_name="${library}_VERSION"
  url=${!url_name} sha=${!sha_name}
  file="$DOWNLOADS/$(basename "$url")"
  [ -f "$file" ] || curl -fL --silent --show-error --retry 3 -o "$file" "$url"
  [ "$(shasum -a 256 "$file" | awk '{print $1}')" = "$sha" ] || {
    echo "Error: $file does not match its pinned hash." >&2
    exit 1
  }
  # Some tarballs are named after the version alone.
  name=$(basename "$url")
  case $name in v[0-9]*|[0-9]*) name="$(tr '[:upper:]' '[:lower:]' <<<"$library")-${!version_name}.${name#*"${!version_name}".}" ;; esac
  cp "$file" "$STAGE/$NAME/$name"
done
cp scripts/media-pins.sh scripts/build-ffmpeg.sh "$STAGE/$NAME/scripts/"
cp THIRD-PARTY-NOTICES.md "$STAGE/$NAME/"

# The same sources always give the same archive.
find "$STAGE" -exec touch -h -t 202601010000 {} +
(cd "$STAGE" && find "$NAME" -type f | LC_ALL=C sort | tar --format ustar --uid 0 --gid 0 --uname root --gname wheel -cf - -T -) > "release-output/$NAME.tar"
echo "  release-output/$NAME.tar ($(du -h "release-output/$NAME.tar" | awk '{print $1}'))"
