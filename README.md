# FormatChef

![Five files being converted: the bar of each new file fills below that of its original, and 392.9 MB become 108.5 MB (sped up)](docs/screenshots/convert-queue.webp)

Turns video, sound and pictures into files that work where you need them. A native macOS app
(Swift, SwiftUI) with a queue, presets named after what they are for, and ffmpeg inside: nothing
else to install, and nothing leaves your Mac.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/working-dark.webp"><img src="docs/screenshots/working-light.webp" alt="The queue at work: the time left, the size before and after for all files and for each, and the settings of the chosen file on the right"></picture>

## What it does

- **Reads almost anything.** MP4, MOV, MKV, WebM, AVI, WMV, FLV, MPEG, camera and phone video,
  music in every common format, pictures macOS can open, SVG drawings, QOI, PCX, and subtitles. Drop
  files or whole folders on the window or the Dock icon, or use Open With in Finder.
- **Converts without opening it.** Choose FormatChef under Quick Actions in Finder, or drop files on the
  icon in the menu bar: a small panel offers what these files can become, one click converts them, and
  it shows the new file when it is there.
- **Shows what you gain.** Each file has two bars: the original above, the new file below, on the
  same scale. For video and most sound the size is estimated before you start, and the lower bar fills
  as the file is written.
- **Presets by purpose.** Plays everywhere, smaller, smallest, for older devices, for editing, for
  the web, for old players, under 10, 25, 50 or 100 MB, or only another container. Keep your own
  settings as presets and share them as a file.
- **Under a size, for real.** Say how many megabytes and the new file is never larger. When the
  picture has to get smaller for that, FormatChef picks the size by trying a few seconds first. Photos
  too: under 200 KB, 500 KB or what you type, at the best quality that fits.
- **Encodes only when it has to.** A file that already is what you asked for is only repacked, in
  seconds and without losing anything.
- **Cuts.** Pick the part to keep on a strip of the film: to the frame, or fast without encoding,
  where it shows the key frame the cut will really start at. Keep several parts and leave out what is
  between them, as one file or as a file for each. Or divide a long recording into equal parts, or
  into one file every so many minutes.
- **Crops.** Draw a frame over the picture, free or in a shape such as 1 : 1 or 9 : 16, or type the
  pixels. For films, moving pictures and photos.
- **Joins.** Several films or sounds into one, each as it was cut and cropped. Films of another
  shape get black edges, and a film without sound gets silence.
- **Speed.** From a quarter to four times. Voices keep their pitch.
- **Sound.** To MP3, M4A (AAC or ALAC), Opus, FLAC, WAV, AIFF, OGG, WavPack, AC3 and ringtones for
  iPhone. Change or remove the cover of a song without encoding its sound again. In a video, keep
  every track, one of them, none, or put another file's sound in. Quiet and loud files can be brought
  to the same loudness: −14, −16 or −23 LUFS. Sound for 7.1 speakers becomes 5.1 in AAC and ALAC,
  which have no place for speakers at the sides; Opus, OGG, FLAC and WavPack keep all eight.
- **Subtitles.** Add SRT, ASS or VTT as a track, or draw it onto the picture. Turn one into another, or
  take them out of a film. Old encodings of Vietnamese are recognised.
- **Moving and still pictures.** Parts of a video as GIF, animated WebP or APNG. Pictures in batches
  to JPEG, PNG, HEIC, AVIF, WebP, JPEG XL, TIFF, PDF, JPEG 2000, PSD and BMP, resized, with or without
  the camera and place in them. Icons for Windows, the web and Mac apps (ICO, ICNS) with every size
  inside.
- **A picture and a song to a video.** The picture stands still while the sound plays, for sites that only
  take videos.
- **Pictures to a video.** A folder of pictures becomes one film: a time-lapse, rendered frames, a
  slide show. Any kind macOS can open, RAW too, mixed sizes and shapes, by name or by the date taken.
  Say how many pictures a second, how long each one stays, or how long the film should be. None is left
  out: missing numbers are listed, a damaged picture is named, and the frames of the new film are
  counted. Transparency stays in GIF, animated WebP, APNG, WebM and ProRes 4444.
- **A video to pictures.** Every frame, one in so many, so many a second, the key frames, one for each
  scene, or the one at a moment, as PNG, JPEG, TIFF or WebP in a folder of their own. How many there
  will be and how much room they take is shown first, and more than 5,000 are only written once you
  agree.
- **JPEG XL without loss.** A JPEG is packed about a fifth smaller, and FormatChef can give the very
  same file back, byte for byte; it checks that before it says it is done.
- **Names your way.** Name new files after the original, the date, the size, the codec, the preset or
  a number, such as `{date} {name} ({size})`.
- **More for ffmpeg.** Add arguments and filters of your own to any preset, such as
  `-vf hue=s=0 -metadata title="Summer"`. What could read or write another file is refused, so a preset
  from elsewhere can't do that either.
- **HDR.** Kept where the codec can hold it, turned into ordinary colour where it can't. Photos keep
  their HDR part in JPEG, HEIC and AVIF.
- **Nothing lost in silence.** The day and place of a recording, a film's own subtitles, the fonts in an
  MKV and every page of a TIFF go into the new file. Where it can't hold something, the list says so.
  Leave out the details of a video or photo with one switch; what is made for the web never has them.
- **A queue you can leave alone.** Pause, go on, cancel, try again, change the order. The Mac stays
  awake while it works, and the menu bar shows how long it still takes. What isn't done yet is in
  the list again the next time.
- **By itself.** Watch folders, such as the one your screen recordings go to, and what comes in is
  converted with the preset you chose. In Finder there is a Quick Action, and in the Shortcuts app
  there are the actions Convert Files and Make Video from Pictures.
- **In Terminal.** `formatchef *.heic --to jpg --quality 90` uses the same presets and programs as the
  window, and `formatchef film.mkv --to jpg --at 1:30` takes one picture out of a film. Settings
  shows the one line that puts it in your path, and `formatchef --help` the rest.

Originals are never changed, moved or deleted, and a file that is already there is never replaced:
the new one gets a number. It can have the dates of the original. A damaged original is converted as
far as it can be read, and the list says where it breaks off. Every conversion can show the exact
ffmpeg command and its log.

It runs in English and Vietnamese, light and dark.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/presets-dark.webp"><img src="docs/screenshots/presets-light.webp" alt="The built-in presets for video, each named after what the file is for"></picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/sequence-dark.webp"><img src="docs/screenshots/sequence-light.webp" alt="A folder of 360 pictures about to become one video of 12 seconds: the first and last picture, their order, and how many are shown a second"></picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/cut-dark.webp"><img src="docs/screenshots/cut-light.webp" alt="The cut sheet: a strip of the film with three parts to keep, the start and end of the chosen one, the picture it starts at, and a file for each part"></picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/quick-dark.webp"><img src="docs/screenshots/quick-light.webp" width="372" alt="The quick panel for a film from Finder: one large button for the usual choice, and below it what else the film can become: smaller, under a size, sound only, a moving picture, single frames or its subtitles"></picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menubar-dark.webp"><img src="docs/screenshots/menubar-light.webp" width="360" alt="The menu bar panel: the time left, the size before and after, and what runs and waits"></picture>

## Requirements

macOS 14 Sonoma or later, Apple silicon or Intel.

- Developed and tested on an Apple silicon Mac with macOS 27.3. CI starts every build on macOS 15
  and 26, on Apple silicon and on Intel, and converts a few files of each kind there. macOS 14 has
  not been tried.
- On Intel, H.264 and HEVC are set by bit rate, because Apple's encoder takes a quality only on
  Apple silicon.

No permission is needed to convert. Notifications are asked for if you turn them on, and macOS may ask
before FormatChef looks into a watched folder such as Downloads.

## Install

Download the latest version from
[apps.dangkhoabach.vn/formatchef](https://apps.dangkhoabach.vn/formatchef) or from
[Releases](https://github.com/dangkhoabach/FormatChef/releases), and drag FormatChef to
Applications.

- The app is signed with an Apple Development certificate, not a Developer ID, and is not
  notarized, so macOS blocks the first launch. Open it once from
  **System Settings → Privacy & Security → Open Anyway**.
- Updates arrive through **Check for Updates…**, signed with the release key.

## Privacy

- Everything is converted on your Mac. No account, no telemetry, no analytics.
- The only connection is the update check (Sparkle) to `updates.dangkhoabach.vn`, which can be
  turned off. The bundled ffmpeg is built without network support.

## Limitations

- H.264 and HEVC are encoded by the Mac's own encoder, which is fast; at the same look its files
  are somewhat larger than those of x264. For the smallest file there is AV1, which takes longer.
- One video is converted at a time: two at once take as long as one after the other.
- No video is downloaded, no copy protection is removed, and DVDs and Blu-rays are not read.
- Dolby Vision and HDR10+ data are not carried over; the HDR10 or HLG picture is.
- A conversion that is stopped, or cut off by quitting, starts over from the beginning.
- The Mac's encoder can lose frames when an H.264 or HEVC conversion is paused while the Mac sleeps.
  FormatChef counts them and then makes the film once more, which takes as long again.
- H.264 goes up to 4096 pixels on the longer side, so larger films get smaller in it. HEVC and AV1 keep
  the size.
- The name of the camera stays in MOV and MKV. MP4 has no place for it that macOS reads.
- Joined files, and parts put together, are always encoded again. Joined files get the picture size
  of the first.
- Films from pictures are in ordinary colour, also when the pictures are HDR, and so are pictures taken
  out of an HDR film. Edits kept in a file beside a picture (`.aae`, `.xmp`) are not applied.
- A film from pictures can't be made to fit under a size, and pictures can't be taken out of joined
  files. WebP pictures are slow to write.
- Drawings (SVG) become pictures, not the other way round. What one loads from the internet is left out.
- JPEG XL opens on macOS 14 and later, and not in every browser and app elsewhere.
- macOS writes AVIF pictures from version 26 on. Before that the AV1 encoder in the app makes them:
  what is see-through, the colours and the details stay, the HDR part of a photo does not, and a
  picture can be 16384 by 8704 pixels at most, whichever way round.
- Folders are watched while FormatChef runs, not the folders inside them. Pictures that come into one
  are converted one by one, not made into a film.

## How it works

- **`FormatChefCore`** (Swift package, no AppKit): reads what a file is, plans the ffmpeg command
  from it and the settings, runs it, watches its progress, finds the picture size for a target,
  hands the pictures of a film to ffmpeg one by one, places the new file, and keeps the queue. It is
  tested headless, whole conversions included.
- **`FormatChefApp`** (SwiftUI and AppKit): the window, the menu bar panel, watched folders, the
  quick panel, the Shortcuts actions, the command line, settings and updates.
- **`FormatChefAction`**: Finder's Quick Action, which only hands the files to the app.
- **ffmpeg and ffprobe** are separate programs inside the app, built from pinned sources by
  [`scripts/build-ffmpeg.sh`](scripts/build-ffmpeg.sh) without GPL or nonfree parts. Still pictures
  go through macOS's ImageIO, libwebp writes WebP, and libjxl's **cjxl and djxl**, built by the same
  script, write JPEG XL.

## Build from source

Requirements: Xcode 26 or later.

```zsh
./scripts/build-ffmpeg.sh                  # about twelve minutes, once
cp Local.xcconfig.example Local.xcconfig   # then pick a signing identity in it
open FormatChef.xcodeproj
```

Tests:

```zsh
cd FormatChefCore && swift test
xcodebuild test -project FormatChef.xcodeproj -scheme FormatChefApp -destination 'platform=macOS'
```

The tests draw their own clips, and work in temporary folders of their own. Without the built
ffmpeg, the ones that need it are skipped.

`./scripts/try-command-line.sh <FormatChef.app>` converts a few files of each kind with a built app,
the way somebody would in Terminal, and looks at what comes out. CI runs it on macOS 15 and on
Intel Macs, which build nothing themselves.

`./scripts/render-pages.sh <folder>` draws every page and the menu bar panel to PNG files, in
English and light and in Vietnamese and dark, with sample clips it makes for the purpose.

The app icon is `FormatChefApp/Resources/AppIcon.icon`, an Icon Composer document with a default,
a dark and a tinted look; Xcode also makes the icon for macOS 14 and 15 from it.
`swift scripts/generate-app-icon.swift` draws the same picture as PNG files, for use outside the
app.

Releases are built, verified and packaged locally: see [docs/release.md](docs/release.md).

## Forking

Change these before you ship your own build, so it doesn't share data or updates with the
official app:

- `PRODUCT_BUNDLE_IDENTIFIER` in the Xcode project, of the app and of the Quick Action, whose
  identifier starts with that of the app.
- `SUFeedURL` and `SUPublicEDKey` in `FormatChefApp/Info.plist`, with your own Sparkle key.

## Security

Please report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md).

## Contributing

Issues are welcome. This is a personal project, so pull requests are read but may not be
merged.

## Credits

The films in the pictures are [Sintel](https://durian.blender.org),
[Big Buck Bunny](https://peach.blender.org) and [Tears of Steel](https://mango.blender.org),
© Blender Foundation, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).

## License

[MIT](LICENSE) for the source code. FFmpeg, libjxl and the libraries in them have licences of their own,
the LGPL among them: see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). The FormatChef name and
app icon are not covered by the license; use your own for a fork.
