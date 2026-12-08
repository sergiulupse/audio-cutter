# Audio Cutter

Open an audio or video file, select the part you want, export the audio.

A free, open-source audio editor for macOS. Built with Claude Code.

If it helps you - great! I will add more features in the future, you don't have to credit anybody.

## Install

Requires macOS 14 or later on Apple Silicon.

Download the `.dmg` from [Releases](../../releases), open it, drag **Audio Cutter** to Applications.

### First launch

The app is not notarized by Apple, so macOS blocks the first launch.

<img src="docs/install-1-blocked.jpg" alt="Audio Cutter.app Not Opened dialog" width="280">

1. Click **Done**.
2. Open **System Settings > Privacy & Security**, scroll to **Security**, click **Open Anyway**.

<img src="docs/install-2-open-anyway.jpg" alt="Open Anyway button in Privacy & Security" width="470">

3. Click **Open Anyway** again.

<img src="docs/install-3-confirm.jpg" alt="Open Audio Cutter.app confirmation dialog" width="280">

4. Enter your administrator password, click **OK**.

<img src="docs/install-4-password.jpg" alt="Administrator password prompt" width="280">

This is only needed once. The **Open Anyway** button disappears about an hour after the warning; if it is missing, open the app again. On macOS 15 and later, right-click > Open no longer works.

To skip the warning, build from source (below), or run:

```bash
xattr -dr com.apple.quarantine "/Applications/Audio Cutter.app"
```

### MP3 support (optional)

```bash
brew install ffmpeg
```

Needed for MP3 export and lossless MP3 cutting. Everything else works without it.

## Features

- Opens MP3, WAV, FLAC, AIFF, M4A/AAC, CAF, and the audio of MOV, MP4, M4V
- Video plays above the waveform, in sync with the audio, including after cuts
- In and Out points (I, O, or Option-click / Option-right-click) export only the audio between them
- Saved spans (M): a named list of In/Out ranges to return to and export one by one or all at once
- Drag to select, with audio scrubbing while you drag. Double-click selects all
- **Keep** (⌘K) removes everything outside the selection. **Delete** removes the selection
- Mark multiple regions (⌘M), then delete them all or export each as a separate file
- Export WAV, AIFF (24-bit), FLAC, M4A, MP3
- Lossless cutting for MP3/M4A when the audio is unedited. Cuts land on the nearest frame (about 26 ms)
- Normalize, fade in/out, silence, reverse, trim silence from both ends
- Loudness in LUFS for the whole clip; Match loudness raises a selection to it, stopping before the peaks clip
- Playback from 0.25x to 4x (pitch changes with speed)
- Cuts snap to zero crossings (max 8 ms) with a 4 ms fade, to prevent clicks
- Stereo shown as separate L and R lanes
- Scroll wheel zooms at the pointer, middle-mouse drag pans; the view follows the playhead
- Clicking while playing jumps playback there. Moving the playhead resets speed to 1x (optional)

## Keyboard

| Key | Action |
|---|---|
| Space | play / pause |
| J / K / L | play backwards / pause / play forwards (press J or L again for 2x, 4x) |
| I / O | set In / Out at the playhead |
| Shift I / Shift O | go to In / Out |
| ⌥X | clear In and Out |
| M | save In→Out as a span |
| Shift-click | select from the playhead to the click |
| Delete | delete selection |
| ← → | move playhead 0.1 s (1 s with Shift) |
| Return | back to start |
| Esc | clear selection |
| ⌘O | open |
| ⌘K | keep selection |
| ⌘E | export |
| ⌘M | mark region |
| ⌘A | select all |
| ⌘Z | undo |
| ⌘0 | fit to window |

## Build from source

Requires macOS 14+ and Xcode or the Command Line Tools.

```bash
git clone https://github.com/sergiulupse/audio-cutter.git
cd audio-cutter && ./build.sh
```

Options: `debug`, `--no-run`, `--icon`, `--dmg`.

Tests:

```bash
./Tests/HeadlessCheck/run.sh
./Tests/TransportCheck/run.sh
```

## Known limits

- Undo history is capped at 1.5 GB, so long files get fewer undo steps
- Edits apply to both channels
- No auto-split on silence
- No noise reduction
- One file at a time
- macOS only

Details in [DESIGN-NOTES.md](DESIGN-NOTES.md).

## License

MIT. See [LICENSE](LICENSE). Bug reports welcome, see [CONTRIBUTING.md](CONTRIBUTING.md).
