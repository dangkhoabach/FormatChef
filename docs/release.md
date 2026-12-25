# Releasing FormatChef

Everything runs locally on one Mac: no CI secrets. Build and sign here, upload by hand to
admin.dangkhoabach.vn, and Sparkle inside the installed app picks the new version up from
`updates.dangkhoabach.vn/formatchef/appcast.xml`.

Builds are signed with an **Apple Development** certificate (a free Personal Team, Team ID
`83829K9Z69`), not Developer ID, and are not notarized. On another Mac the first launch needs
System Settings › Privacy & Security › **Open Anyway**.

An Apple Development certificate is valid for one year. Before it expires, make a new one in
Xcode › Settings › Accounts › the Personal Team › Manage Certificates › **+ Apple Development**,
and put its name in `Local.xcconfig`. The Team ID stays the same, and `release.sh` checks it.

## One-time setup

1. **Signing** — `Local.xcconfig` (gitignored) with `CODE_SIGN_IDENTITY = Apple Development: …`
   and `DEVELOPMENT_TEAM = 83829K9Z69`; see `Local.xcconfig.example`.
2. **Sparkle EdDSA key pair** — already generated under the `formatchef` Keychain account;
   `SUPublicEDKey` in `FormatChefApp/Info.plist` is its public half. Only if it ever has to be
   regenerated (the first `release.sh` run downloads the tools):
   ```bash
   .sparkle-tools/2.11.1/bin/generate_keys --account formatchef
   ```
   `--account` is required: without it the tools fall back to the default account and sign with
   another app's key. A new key pair means every installed copy rejects the next update.
3. **`create-dmg`** — `brew install create-dmg`.

## ffmpeg

`scripts/build-ffmpeg.sh` builds `ffmpeg` and `ffprobe`, and libjxl's `cjxl` and `djxl`, for both
chips into `vendor/binaries/` (gitignored) from the sources pinned in `scripts/media-pins.sh`. The first build takes about
ten minutes on Apple silicon; afterwards it does nothing until the pins or the script change. It stops if a GPL or
nonfree part, a network protocol, a library that isn't part of macOS, or a path of this Mac got in.

To move to a newer FFmpeg or library:

1. Set its version, URL and SHA-256 in `scripts/media-pins.sh`.
2. Change the version and, if it changed, the licence text in `THIRD-PARTY-NOTICES.md`. A test
   fails while a pinned version is missing there.
3. Run `scripts/build-ffmpeg.sh`, then all tests. They convert with these programs.

A security fix in a decoder is a reason for a release of its own: the app opens files from
anywhere.

**ffmpeg's options and filters are listed by name** in
`FormatChefCore/Sources/FormatChefCore/Plan/ExtraArguments.swift`, for the arguments people add
themselves. Two tests ask the built ffmpeg and fail when a new version has an option nobody has
looked at, or when an allowed filter can name a file.

**Every release carries the sources.** ffmpeg is under the LGPL, so `scripts/pack-ffmpeg-sources.sh`
packs the pinned tarballs with the build scripts into `FormatChef-ffmpeg-sources-<version>.tar`,
which is attached to the GitHub release beside the disk images.

## Cutting a release

The installed FormatChef can stay open: Debug builds have the bundle ID `com.dangkhoabach.formatchef.debug`
and settings of their own, so the app tests never touch it.

```bash
./scripts/release.sh
```

It prompts for the version (Enter keeps the current one) and writes it into
`CFBundleShortVersionString` and `CFBundleVersion` of the app and of its Quick Action. Then it runs: ffmpeg → `swift test` (Core) →
app tests → Release build (universal, temporary DerivedData) → checks of the signatures, Hardened
Runtime, Team ID, entitlements, notices and architectures → one copy per chip (`ditto --arch`,
signed again because the bundled programs were thinned) → a DMG and a Sparkle signature for each →
the archive of sources. Output lands in `release-output/<version>/` (gitignored), with the
universal `.app` for `scripts/install-local.sh`.

The version must be `MAJOR.MINOR.PATCH` and not lower than the current one, since Sparkle never
offers a lower one. If anything fails after the version was written, both `Info.plist` files are restored.
Commit the version change afterwards and tag that commit.

The Intel copy can only be tried under Rosetta on an Apple silicon Mac:
`arch -x86_64 FormatChef.app/Contents/MacOS/FormatChef`. That shows that it runs and writes correct
files, not how fast or how well the video encoder of an Intel Mac works. Say so in the notes.

## Build settings worth knowing

- `Local.xcconfig` is the base configuration of both build configurations, so the build fails
  until it exists rather than silently picking an identity.
- `ENABLE_HARDENED_RUNTIME` is `YES` for Release only: Debug builds link the app through a
  generated `<App>.debug.dylib`, and a test host hangs under Hardened Runtime.
- `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` for Release: Xcode otherwise injects
  `get-task-allow` into Manual-signed builds.
- Entitlements: `app-sandbox` false and `cs.disable-library-validation` true, nothing else. The
  sandbox would not let the app write a new file beside the original. Library validation is lifted
  so that a build signed ad-hoc can still load Sparkle.
- **`FormatChefAction`** is Finder's Quick Action, an extension inside the app. macOS runs it only in
  the sandbox, so it has entitlements of its own and converts nothing: it hands the files to the app
  it is in. To try a Debug build of it, register the copy:
  `pluginkit -a <app>/Contents/PlugIns/FormatChefAction.appex`, and `pluginkit -r` when done.
- `ENABLE_USER_SCRIPT_SANDBOXING = NO`: the build phase that copies ffmpeg and ffprobe into the
  app also signs them, which the sandbox of build scripts does not allow.
- **Sparkle and libwebp are pinned to exact versions**, and `Package.resolved` is committed.
  Bumping Sparkle also means updating `SPARKLE_VERSION` and `SPARKLE_SHA256` in `release.sh`.

## Uploading a release

Go to **admin.dangkhoabach.vn → Apps**, use "Publish new app" for the first release (slug
`formatchef`) or "Republish" afterwards, tick macOS (Apple Silicon) and macOS (Intel), then upload:

| Platform | Installer file | Sparkle signature (.sig) |
|---|---|---|
| macOS (Apple Silicon) | `FormatChef-<version>-AppleSilicon.dmg` | `FormatChef-<version>-AppleSilicon.dmg.sig` |
| macOS (Intel) | `FormatChef-<version>-Intel.dmg` | `FormatChef-<version>-Intel.dmg.sig` |

Leave the Tauri-format "Updater bundle"/"Signature" fields empty. Compare the SHA-256 the script
printed with the uploaded file: the DMG and the signature are two separate fields, and a mismatch
makes every client reject the update.

## Tag and GitHub release

Tag the commit that set the version, never a later one, and publish a GitHub release from that tag:

```bash
git tag v<version> <commit>
git push origin v<version>
```

Title it `FormatChef <version>`, write the notes in English with an Install paragraph (**Open
Anyway** on first launch), and attach the same two DMGs that went to the admin panel and
`FormatChef-ffmpeg-sources-<version>.tar`. Check that the SHA-256 GitHub shows for each matches.

## Installing locally

```bash
./scripts/install-local.sh            # newest release-output/<version>
```
