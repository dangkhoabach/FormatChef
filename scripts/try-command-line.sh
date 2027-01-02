#!/usr/bin/env bash
# Tries a built FormatChef the way somebody would in Terminal: draws a few
# small files with the ffmpeg inside the app, converts them with
# Contents/Resources/formatchef, and looks at what comes out.
#
# CI runs it on the Macs that did not build the app, with another macOS and
# the other chip. It works on any Mac, and changes nothing outside a folder of
# its own, which it removes again.
#
#   scripts/try-command-line.sh path/to/FormatChef.app
set -uo pipefail

APP=$(cd "${1:?Usage: try-command-line.sh path/to/FormatChef.app}" && pwd)
FORMATCHEF="$APP/Contents/Resources/formatchef"
FFMPEG="$APP/Contents/Resources/bin/ffmpeg"
FFPROBE="$APP/Contents/Resources/bin/ffprobe"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/formatchef-try.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
cd "$WORK" || exit 1
mkdir new

echo "$(sw_vers -productName) $(sw_vers -productVersion), $(uname -m)"
"$FORMATCHEF" --version || { echo "The app doesn't start."; exit 1; }

draw() { "$FFMPEG" -nostdin -v error -y "$@" || { echo "ffmpeg could not draw ${*: -1}"; exit 1; }; }
draw -f lavfi -i testsrc2=s=640x360:r=25:d=3 -f lavfi -i sine=440:d=3 -c:v mpeg4 -q:v 3 -c:a pcm_s16le film.mov
draw -f lavfi -i sine=440:d=3 -ac 2 song.wav
draw -f lavfi -i testsrc2=s=1600x1200 -frames:v 1 photo.png
draw -f lavfi -i testsrc2=s=320x240:r=10:d=2 moving.gif
draw -f lavfi -i testsrc2=s=400x300 -vf "format=rgba,colorchannelmixer=aa=0.5" -frames:v 1 glass.png
draw -f lavfi -i testsrc2=s=400x300 -vf "format=rgb24,crop=301:1:0:0" -frames:v 1 line.png
printf '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 400"><rect width="100" height="400" fill="#c00"/></svg>' > drawing.svg
printf '1\n00:00:01,000 --> 00:00:02,000\nXin ch\303\240o\n' > words.srt

FAILED=0
# try <what it must be> <file> <arguments of formatchef…>: codecs as ffprobe names them, pictures as width x height,
# or see-through for one that has to stay so.
try() {
  local wanted=$1 file=$2 out found
  shift 2
  # Only what it names as written: the Mac's own encoders say things of their own on a Mac without the chip for them.
  if ! out=$("$FORMATCHEF" "$file" --output new "$@" 2> said) || [ ! -s "$out" ]; then
    echo "FAILED  $file $*: $out $(cat said)"
    FAILED=$((FAILED + 1))
    return
  fi
  case $wanted in
    text) found=$(head -c 6 "$out" | tr -d '\n') ; wanted=WEBVTT ;;
    see-through) found=$(sips -g hasAlpha "$out" 2>/dev/null | awk '/hasAlpha/ { print $2 }') ; wanted=yes ;;
    *x*) found=$(sips -g pixelWidth -g pixelHeight "$out" 2>/dev/null | awk '/pixel/ { printf "%s%s", sep, $2; sep = "x" }') ;;
    *) found=$("$FFPROBE" -v error -show_entries stream=codec_name -of csv=p=0 "$out" | paste -sd+ -) ;;
  esac
  if [ "$found" = "$wanted" ]; then
    echo "ok      $file $* -> $(basename "$out") ($found)"
  else
    echo "FAILED  $file $*: $(basename "$out") is $found, not $wanted"
    FAILED=$((FAILED + 1))
  fi
}

# What the Mac's own encoders make, and what the programs in the app make.
try h264+aac film.mov
try hevc+aac film.mov --preset smaller
try av1+aac film.mov --preset smallest
try vp9+opus film.mov --to webm
try prores+pcm_s16le film.mov --preset editing
try h264+aac film.mov --under 300KB
try gif film.mov --to gif
try mp3 film.mov --to mp3
try 640x360 film.mov --to jpg --at 1
try 320x240 moving.gif --to png
try aac song.wav --to m4a
try flac song.wav --to flac
try opus song.wav --to opus
try vorbis song.wav --to ogg
try 1600x1200 photo.png --to jpg
try 1600x1200 photo.png --to heic
try 1600x1200 photo.png --to avif
try see-through glass.png --to avif
try 301x1 line.png --to avif
try 1600x1200 photo.png --to webp
try 1600x1200 photo.png --to jxl
try 800x600 photo.png --to tiff --size 800
try 256x256 photo.png --to ico
try 256x1024 drawing.svg --to png
try text words.srt --to vtt

# Something typed wrong ends with 2, a file that can't be read with 1.
"$FORMATCHEF" photo.png --to docx >/dev/null 2>&1
[ $? -eq 2 ] || { echo "FAILED  a format nobody knows should end with 2"; FAILED=$((FAILED + 1)); }
printf 'not a film' > broken.mov
"$FORMATCHEF" broken.mov --to mp4 >/dev/null 2>&1
[ $? -eq 1 ] || { echo "FAILED  a broken file should end with 1"; FAILED=$((FAILED + 1)); }

if [ "$FAILED" -gt 0 ]; then
  echo "$FAILED failed."
  exit 1
fi
echo "Everything came out as it should."
