#!/usr/bin/env bash
# Draws every page of the window and the menu bar panel to PNG files, light in
# English and dark in Vietnamese. The files in the pictures are clips drawn by
# the bundled ffmpeg, never your own.
#   ./scripts/render-pages.sh <output folder>
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?usage: $0 <output folder>}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
TEST_RUNNER_FORMATCHEF_RENDER_DIR="$OUT" \
  xcodebuild test -project FormatChef.xcodeproj -scheme FormatChefApp -destination "platform=macOS" \
  ${DERIVED_DATA:+-derivedDataPath "$DERIVED_DATA"} -only-testing:FormatChefAppTests/RenderTests -quiet
echo "Pages in $OUT"
