# Security policy

## Reporting a vulnerability

Please report security issues privately, not in a public issue:

- **GitHub:** Security tab → **Report a vulnerability** on this repository, or
- **Contact form** on [dangkhoabach.vn](https://dangkhoabach.vn), asking for a private channel.

Include the app version (About FormatChef), your macOS version and the steps to reproduce, with
the file that shows it if you may share it. You will get a reply within a week. Please give a
fix the chance to ship before you disclose the issue publicly.

## Supported versions

Only the latest release gets security fixes. It reaches you through **Check for Updates…**, or
download it from [apps.dangkhoabach.vn/formatchef](https://apps.dangkhoabach.vn/formatchef).

## Scope

FormatChef opens files that may come from anywhere and hands them to a bundled ffmpeg, or pictures
to a bundled libjxl, so these are in scope:

- **Files that attack the reader:** a media, subtitle or preset file that makes FormatChef or its
  ffmpeg run code, or read or write any file other than the one it was given and the new one.
- **The network:** a file that makes the bundled ffmpeg connect to anything. It is built without
  network support, and FormatChef tells it to accept files only.
- **The user's files:** an original changed or deleted, or a file that was already there
  replaced by a new one.
- **Command arguments:** a file name, preset or setting that ffmpeg takes for an option or for
  part of a filter. Arguments of one's own are part of a preset and may come with one from
  elsewhere: they must not be able to name a file, open a connection or leave out a check.
- **Updates:** installing an update that is not signed with the release key.

A flaw in FFmpeg, libjxl or a library linked into them belongs to that project first, but tell us too
if it can be reached through FormatChef: the fix ships as a new release with a newer build.

Out of scope:

- A Mac that is already compromised, or someone using it while it is unlocked.
- A broken file that only makes its own conversion fail.
