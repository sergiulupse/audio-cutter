# Audio Cutter · Progress

Next session: Audio Cutter-02-Video Follow Export
Updated: 2026-12-08 11:21 (Bucharest time)

## Where we are
v0.2.0 is public on GitHub (sergiulupse/audio-cutter) with a DMG release, CI green, installed in /Applications.
Audio-only app: waveform, drag-select with scrub, Keep/Delete, regions, lossless MP3/M4A cut via ffmpeg, J/K/L, speed 0.25x-4x.
Nothing is broken that is known. The scrub engine is the least verified part (only listened at 44.1 kHz stereo).

## Next up
1. Sergiu's message, word for word: "Can you add videos so I can follow the audio with it and let me select an In and Out and export only the Audio from that, but keep the rest so I can move the in and Out to other part and so on?"
   Ask clarifying questions first (per his rules): which video formats, video panel layout, is In/Out a non-destructive marker pair separate from Keep/Delete, export audio-only format, keyboard keys for In/Out (I and O are the NLE convention).
   Likely shape: AVPlayer video view synced to the playhead, AVFoundation already decodes the audio track of MOV/MP4; In/Out markers export the range without editing the source. Lossless audio-from-video path possible with ffmpeg -vn -c copy.
2. Bump version, tag a release (git tag vX && git push origin vX triggers the DMG build).

## Done this session
- Built the whole app, tests, icon, CI and release pipeline; see README.md and DESIGN-NOTES.md.

## Key files (cumulative, carry every line forward)
- `Sources/AudioCutter/AudioClip.swift`: audio in memory, edits, undo, waveform summary
- `Sources/AudioCutter/PlaybackEngine.swift`: playback, reverse, speed, scrub, generation stamp
- `Sources/AudioCutter/WaveformView.swift`: drawing and all mouse handling (single gesture)
- `Sources/AudioCutter/EditorView.swift`: window, toolbar, actions, follow-playhead
- `Sources/AudioCutter/InputMonitors.swift`: scroll wheel and bare keys via AppKit monitors
- `Sources/AudioCutter/Exporter.swift`: native export, MP3 and lossless cut via ffmpeg
- `build.sh`: build .app (Xcode toolchain), `--dmg` for release
- `Tests/HeadlessCheck/run.sh`, `Tests/TransportCheck/run.sh`: test suites
- `.github/workflows/ci.yml`, `release.yml`: CI and tag-triggered release

## Open questions for Sergiu
- Notarization ($99/yr) if the app gets an audience.

## Session log (cumulative, carry every line forward)
- Audio Cutter-01-Build And Publish (2026-12-08): research, full build, fixes, public repo and v0.2.0 release.

## Where to dig deeper
- Decisions, word for word and add-only: DECISIONS.md
- Every conversation, word for word: .handoff/sessions/ (written by the script, never by Claude)
- Every earlier handoff, word for word: Second Brain archive folder for this project, Handoffs/
- Code at each split: git log, commits named "Handoff: ..."
