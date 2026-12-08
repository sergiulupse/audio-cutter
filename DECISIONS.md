# Audio Cutter · Decisions

Add-only. Never edit or delete an entry, not even a typo. To change or undo a decision,
add a new entry with `Replaces: D-007`. The handoff script refuses to commit if any
earlier line changed. An entry with `By: user` must quote the user's exact words.

## D-001
Session: 01 · 2026-08-13
Kind: decision
By: Claude
Decision: Build natively in Swift and SwiftUI with no external libraries (AVFoundation only); ffmpeg is optional, shelled out to for MP3, never linked.
Why: Instant launch and small app. Proposed by Claude as the recommended option, approved by Sergiu in the stack question.

## D-002
Session: 01 · 2026-08-13
Kind: decision
By: Claude
Decision: v1 scope is all four offered options: core cut/export, scrub-to-hear, fades and normalize, multi-region.
Why: Sergiu selected all four in the scope question.

## D-003
Session: 01 · 2026-08-13
Kind: rule
By: user
Decision: J/K/L shuttle keys and Space must work; K pauses.
Why: Standard editor transport.
Quote: "K should be pause"

## D-004
Session: 01 · 2026-08-13
Kind: decision
By: user
Decision: Double-click on the waveform selects the whole clip.
Why: Requested after it was broken.
Quote: "Double clicking in the window doesnt select all the audio"

## D-005
Session: 01 · 2026-08-13
Kind: decision
By: user
Decision: Repo is public and free; personal info scrubbed from contents (bundle id is com.audiocutter.app).
Why: Make it usable by anyone.
Quote: "remove personal info"

## D-006
Session: 01 · 2026-08-13
Kind: decision
By: Claude
Decision: Commits are authored by Sergiu with Claude Code as co-author, using his GitHub noreply email, never the Gmail.
Why: Sergiu asked mid-session to be co-author with Claude Code.

## D-007
Session: 01 · 2026-08-13
Kind: decision
By: Claude
Decision: Windows/Linux is explored later on a separate branch, not now. It would be a rewrite, not a port.
Why: Sergiu said mid-session he wants to explore it on other branches after the git commit.

## D-008
Session: 01 · 2026-10-23
Kind: rule
By: user
Decision: README and release notes stay minimal and factual, keeping the four install screenshots. Credit line is Sergiu's exact sentence.
Why: Cut wording fat and invented claims.
Quote: "minimal and facts based"

## D-009
Session: 01 · 2026-08-13
Kind: gotcha
By: Claude
Decision: Several SwiftUI gestures on one view fight over the same mouse event. Clicks, double-clicks and drags on the waveform are all handled by one drag gesture that counts clicks itself.
Why: Caused the tiny-selection bug and the double-click bug.

## D-010
Session: 01 · 2026-08-13
Kind: gotcha
By: Claude
Decision: Every playback pass carries a generation stamp; stale completion handlers are ignored.
Why: player.stop() fires the old buffer's handler, which tore down the new playback (cursor vanished, audio kept playing). Regression test in Tests/TransportCheck.

## D-011
Session: 01 · 2026-08-13
Kind: gotcha
By: Claude
Decision: Undo history is capped at 1.5 GB as well as 24 steps.
Why: Each undo step is a full copy of the audio (~21 MB per stereo minute); count-only capping could reach tens of GB.

## D-012
Session: 01 · 2026-08-13
Kind: gotcha
By: Claude
Decision: Install docs use System Settings > Privacy & Security > Open Anyway. Right-click > Open was removed in macOS 15. Only notarization ($99/yr) removes the warning.
Why: Verified online and against Sergiu's screenshots.

## D-013
Session: 01 · 2026-08-13
Kind: gotcha
By: Claude
Decision: The released app is Apple Silicon only (arm64); do not claim Intel support.
Why: Built on an arm64 CI runner with default architecture.
