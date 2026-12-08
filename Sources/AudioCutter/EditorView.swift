//
//  EditorView.swift
//  The window: toolbar, waveform, status line, and every action wired up.
//

import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct EditorView: View {

    @StateObject private var clip = AudioClip()
    @StateObject private var engine = PlaybackEngine()
    /// Raw keyboard and scroll-wheel events. See InputMonitors.swift for why
    /// these cannot be done with SwiftUI alone.
    @StateObject private var input = InputMonitors()
    /// The picture, for video files. Stays empty for audio files.
    @StateObject private var video = VideoFollower()

    /// The live selection, in samples. `nil` means nothing is selected, which
    /// is what makes every action fall back to "the whole clip".
    @State private var selection: Range<Int>?
    /// Extra regions the user has marked with ⌘M.
    @State private var marked: [Range<Int>] = []

    /// The In and Out points, in samples. Unlike the selection these are not
    /// cleared by a click, and unlike the Keep and Delete buttons they never
    /// change the audio. They are two flags you leave standing, move around,
    /// and export between, as often as you like.
    @State private var inPoint: Int?
    @State private var outPoint: Int?

    @State private var transform = WaveTransform()
    @State private var viewWidth: CGFloat = 800
    /// Where the waveform sits inside the window, in window coordinates.
    /// Needed because scroll events arrive from AppKit with window coordinates
    /// and have to be turned back into a sample position.
    @State private var waveFrame: CGRect = .zero

    @State private var snapToZero = true
    /// Prefer copying compressed audio out untouched over re-encoding it.
    @State private var preferLossless = true
    @State private var loop = false
    @State private var exportFormat: ExportFormat = .wav

    /// Keep a 2x or 4x speed after clicking somewhere new. Off by default:
    /// moving the playhead by hand returns to normal speed. Remembered
    /// between launches.
    @AppStorage("keepSpeed") private var keepSpeed = false

    /// The whole clip's loudness in LUFS, measured in the background after
    /// every change. nil while measuring, or for silence.
    @State private var clipLoudness: Double?
    @State private var showLoudness = false
    @State private var showSpans = true
    /// True between a middle-button press on the waveform and its release.
    @State private var middlePanning = false

    @State private var busy: String?
    @State private var error: String?
    @State private var toast: String?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(Theme.laneDivider)

            // A video file gets its picture above the waveform, with a
            // divider you can drag to share the height between them. An
            // audio file gets the waveform alone, exactly as before.
            HStack(spacing: 0) {
                Group {
                    if let player = video.player {
                        VSplitView {
                            VideoSurface(player: player)
                                .frame(minHeight: 120, idealHeight: 320)
                            waveSection
                                .frame(minHeight: 200)
                        }
                    } else {
                        waveSection
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    if let first = urls.first { load(url: first) }
                    return true
                }

                // The saved spans, down the right-hand side. Appears with
                // the first span, and can be hidden from the Regions menu.
                if showSpans, !clip.spans.isEmpty {
                    Divider().overlay(Theme.laneDivider)
                    SpansPanel(
                        spans: $clip.spans,
                        sampleRate: clip.sampleRate,
                        onRecall: recall,
                        onExport: { exportSpan($0) },
                        onExportAll: exportAllSpans
                    )
                    .frame(width: 230)
                }
            }

            Divider().overlay(Theme.laneDivider)
            statusBar
        }
        .background(Theme.background)
        // Wide enough that the toolbar never has to truncate a label. Measured
        // against the real control widths rather than guessed. Taller when a
        // video is open, so the picture is not squeezed to a strip.
        .frame(minWidth: 1040, minHeight: video.player == nil ? 420 : 560)
        .overlay(alignment: .top) { toastView }
        .overlay { busyView }
        .alert(
            "Audio Cutter",
            isPresented: Binding(
                get: { error != nil },
                set: { if !$0 { error = nil } }
            )
        ) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
        // Invisible buttons purely to own keyboard shortcuts.
        .background(shortcuts)
        .onChange(of: loop) { _, value in engine.loop = value }
        // Keep the playhead on screen while it moves. Without this, playing a
        // zoomed-in clip walks the cursor off the right edge and it never comes
        // back, which reads as "the cursor disappeared".
        .onChange(of: engine.playhead) { _, _ in
            followPlayhead()
            followVideo()
        }
        // The picture also has to hear about play, pause and speed changes
        // that happen without the playhead moving.
        .onChange(of: engine.isPlaying) { _, _ in followVideo() }
        .onChange(of: engine.rate) { _, _ in followVideo() }
        .onChange(of: engine.playingBackwards) { _, _ in followVideo() }
        .onChange(of: clip.revision) { _, _ in
            followVideo()
            measureLoudness()
        }
        .onChange(of: keepSpeed) { _, value in engine.keepSpeed = value }
        // The video panel arrives a moment after the audio, and while the
        // split view settles the waveform is briefly squeezed to a sliver,
        // which the resize logic reads as "zoom in". Fit again once the
        // layout has settled, so a new video opens showing the whole clip.
        .onChange(of: video.player != nil) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { fitAll() }
        }
        .sheet(isPresented: $showLoudness) {
            LoudnessPanel(
                clip: clip,
                range: loudnessRange,
                clipLoudness: clipLoudness,
                onApply: { gain in
                    guard let range = loudnessRange else { return }
                    clip.applyGain(range, dB: gain)
                    afterEdit(keepSelection: true)
                    show(String(format: "Gain %+.1f dB", gain))
                }
            )
        }
        // Files opened from Finder, the Dock, or the `open` command.
        .onReceive(NotificationCenter.default.publisher(for: .audioCutterOpenURL)) { note in
            if let url = note.userInfo?["url"] as? URL { load(url: url) }
        }
        .onAppear {
            // Bare keys and the scroll wheel, which SwiftUI cannot give us.
            input.onKeyDown = handleKey
            input.onScroll = handleScroll
            input.onRightMouseDown = handleRightMouseDown
            input.onOtherMouse = handleOtherMouse
            input.start()
            engine.keepSpeed = keepSpeed

            // A file that arrived while the window was still being created.
            if let pending = AppDelegate.pending {
                AppDelegate.pending = nil
                load(url: pending)
            }
        }
        .onDisappear { input.stop() }
    }

    /// The waveform and the pan slider under it: the whole editing surface.
    private var waveSection: some View {
        VStack(spacing: 0) {
            WaveformView(
                clip: clip,
                engine: engine,
                selection: $selection,
                transform: $transform,
                marked: marked,
                snapToZero: snapToZero,
                inPoint: $inPoint,
                outPoint: $outPoint,
                savedSpans: clip.spans.map(\.range),
                onOptionClick: { setIn(at: $0) }
            )
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            viewWidth = geo.size.width
                            waveFrame = geo.frame(in: .global)
                        }
                        // Resizing the window keeps the waveform filling it:
                        // fully zoomed out stays fully fitted, zoomed in keeps
                        // the same stretch of time on screen.
                        .onChange(of: geo.size.width) { oldWidth, newWidth in
                            transform = transform
                                .refitted(fromWidth: oldWidth, toWidth: newWidth)
                                .clamped(frameCount: clip.frameCount, width: newWidth)
                            viewWidth = newWidth
                            waveFrame = geo.frame(in: .global)
                        }
                        .onChange(of: geo.frame(in: .global)) { _, frame in
                            waveFrame = frame
                        }
                }
            )

            if clip.frameCount > 0 {
                panStrip
            }
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                openFile()
            } label: {
                Label("Open", systemImage: "folder")
            }
            .help("Open an audio file (⌘O)")

            divider

            // Transport. The layout matches the J / K / L keys underneath it:
            // rewind, play-pause, fast forward.
            HStack(spacing: 4) {
                iconButton("backward.end.fill", help: "Back to start (Return)") {
                    engine.stop()
                    engine.playheadMoved()
                    engine.playhead = selection?.lowerBound ?? 0
                }
                iconButton(
                    "backward.fill",
                    help: "Play backwards, press again for 2x then 4x (J)"
                ) {
                    engine.shuttleBackward(range: selection ?? 0..<clip.frameCount)
                }
                iconButton(
                    engine.isPlaying ? "pause.fill" : "play.fill",
                    help: engine.isPlaying ? "Pause (Space or K)" : "Play (Space or K)",
                    prominent: true
                ) {
                    togglePlay()
                }
                iconButton(
                    "forward.fill",
                    help: "Play forwards, press again for 2x then 4x (L)"
                ) {
                    engine.shuttleForward(range: selection ?? 0..<clip.frameCount)
                }

                // The quick double-speed toggle, and a menu for everything else.
                // fixedSize on both: without it a crowded toolbar shrinks the
                // labels to nothing and you get a blank button.
                Button("2x") {
                    engine.setRate(engine.rate == 2 ? 1 : 2)
                }
                .help("Jump between normal speed and double speed")
                .tint(engine.rate == 2 ? Theme.accent : nil)
                .fixedSize()

                Menu {
                    ForEach(PlaybackEngine.rateLadder, id: \.self) { rate in
                        Button(rateLabel(rate)) { engine.setRate(rate) }
                    }
                    Divider()
                    Toggle("Keep speed when moving the playhead", isOn: $keepSpeed)
                } label: {
                    Text(rateLabel(engine.rate))
                        .monospacedDigit()
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Playback speed. This is tape speed, so pitch moves with it.")

                Toggle(isOn: $loop) {
                    Image(systemName: "repeat")
                }
                .toggleStyle(.button)
                .help("Loop the played range")
            }
            .disabled(clip.isEmpty)

            divider

            // The two operations the app exists for.
            Button {
                keepSelection()
            } label: {
                Label("Keep", systemImage: "scissors")
            }
            .help("Throw away everything outside the selection (⌘K)")
            .disabled(selection == nil)
            .fixedSize()

            Button {
                deleteSelection()
            } label: {
                Label("Delete", systemImage: "delete.left")
            }
            .help("Remove the selection and close the gap (Delete)")
            .disabled(selection == nil)
            .fixedSize()

            divider

            // Marking lives inside the Regions menu rather than as its own
            // button. It belongs with the other region actions, and the toolbar
            // has no width to spare.
            Menu {
                Button("Set In at playhead  (I)") { setIn() }
                Button("Set Out at playhead  (O)") { setOut() }
                Button("Go to In  (⇧I)") { goTo(inPoint) }
                    .disabled(inPoint == nil)
                Button("Go to Out  (⇧O)") { goTo(outPoint) }
                    .disabled(outPoint == nil)
                Button("Clear In and Out  (⌥X)") { clearInOut() }
                    .disabled(inPoint == nil && outPoint == nil)
                Divider()
                Button("Save span  (M)") { saveSpan() }
                    .disabled(inOutRange == nil && selection == nil)
                Toggle("Show spans list", isOn: $showSpans)
                    .disabled(clip.spans.isEmpty)
                Divider()
                Button("Mark this selection") { markSelection() }
                    .disabled(selection == nil)
                Divider()
                Button("Delete all \(marked.count) marked regions") {
                    deleteMarked()
                }
                .disabled(marked.isEmpty)
                Button("Export each marked region as a file…") {
                    exportEachMarked()
                }
                .disabled(marked.isEmpty)
                Divider()
                Button("Clear marks") { marked = [] }
                    .disabled(marked.isEmpty)
            } label: {
                Text(clip.spans.isEmpty ? "Regions" : "Regions (\(clip.spans.count))")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(clip.isEmpty)

            divider

            Menu {
                Button("Normalize peak") { clip.normalize(); afterEdit(keepSelection: true) }
                Button("Match loudness…") { showLoudness = true }
                    .disabled(loudnessRange == nil)
                Button("Fade in over selection") { applyFade(fadingIn: true) }
                    .disabled(selection == nil)
                Button("Fade out over selection") { applyFade(fadingIn: false) }
                    .disabled(selection == nil)
                Button("Silence selection") {
                    guard let s = snappedSelection() else { return }
                    clip.silence(s)
                    afterEdit(keepSelection: true)
                }
                .disabled(selection == nil)
                Button("Reverse selection") {
                    clip.reverse(snappedSelection())
                    afterEdit(keepSelection: true)
                }
                Divider()
                Button("Trim silence from both ends") { trimSilence() }
                Divider()
                Toggle("Snap edits to zero crossings", isOn: $snapToZero)
                Toggle("Lossless cut when possible", isOn: $preferLossless)
            } label: {
                Label("Clean up", systemImage: "wand.and.stars")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(clip.isEmpty)

            Spacer()

            zoomControls

            divider

            Picker("", selection: $exportFormat) {
                ForEach(ExportFormat.allCases) { fmt in
                    Text(fmt.rawValue).tag(fmt)
                }
            }
            .frame(width: 78)
            .help(exportFormat.subtitle)

            Button {
                exportSelectionOrAll()
            } label: {
                Label(exportLabel, systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .help("Write to disk (⌘E). Exports the selection if there is one, otherwise In to Out, otherwise the whole clip.")
            .disabled(clip.isEmpty)
            .fixedSize()   // never truncate the one label that must be read
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.chrome)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .labelStyle(.titleAndIcon)
        .tint(Theme.accent)
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.laneDivider)
            .frame(width: 1, height: 18)
    }

    private func iconButton(
        _ systemName: String,
        help: String,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .frame(width: 16)
        }
        .help(help)
        .buttonStyle(.bordered)
        .tint(prominent ? Theme.accent : nil)
    }

    private var zoomControls: some View {
        HStack(spacing: 4) {
            iconButton("minus.magnifyingglass", help: "Zoom out") {
                transform.framesPerPoint = min(
                    transform.framesPerPoint * 2,
                    max(Double(clip.frameCount), 1)
                )
                clampTransform()
            }
            iconButton("plus.magnifyingglass", help: "Zoom in") {
                transform.framesPerPoint = max(transform.framesPerPoint / 2, 0.02)
                clampTransform()
            }
            // fixedSize so these never shrink into an ellipsis.
            Button("Fit") { fitAll() }
                .help("Show the whole clip (⌘0)")
                .fixedSize()
            Button("Sel") { fitSelection() }
                .help("Zoom to the selection")
                .disabled(selection == nil)
                .fixedSize()
        }
        .disabled(clip.isEmpty)
    }

    /// A slider to move along the clip once you are zoomed in past the window.
    private var panStrip: some View {
        let visible = Double(viewWidth) * transform.framesPerPoint
        let maxStart = max(Double(clip.frameCount) - visible, 0)
        return Group {
            if maxStart > 1 {
                Slider(
                    value: Binding(
                        get: { min(Double(transform.startFrame), maxStart) },
                        set: { transform.startFrame = Int($0) }
                    ),
                    in: 0...maxStart
                )
                .controlSize(.mini)
                .tint(Theme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Theme.chrome)
            }
        }
    }

    // MARK: - Status bar

    private var statusBar: some View {
        HStack(spacing: 14) {
            if clip.isEmpty {
                Text("No file open")
                    .foregroundColor(Theme.textDim)
            } else {
                Text(clip.sourceURL?.lastPathComponent ?? "Untitled")
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                Text(clip.sourceDescription)
                    .foregroundColor(Theme.textDim)
                Text("length \(formatTime(clip.duration))")
                    .foregroundColor(Theme.textDim)
                Text(clipLoudness.map { String(format: "%.1f LUFS", $0) } ?? "– LUFS")
                    .foregroundColor(Theme.textDim)
                    .help("The whole clip's average loudness, as Premiere, Resolve and YouTube measure it. Clean up > Match loudness brings a selection to it.")
                if let selection {
                    Text(
                        "selection \(formatTime(Double(selection.count) / clip.sampleRate))"
                            + "  ·  \(formatTime(Double(selection.lowerBound) / clip.sampleRate))"
                            + " → \(formatTime(Double(selection.upperBound) / clip.sampleRate))"
                    )
                    .foregroundColor(Theme.accent)
                }
                if let io = inOutRange {
                    Text(
                        "in→out \(formatTime(Double(io.count) / clip.sampleRate))"
                            + "  ·  \(formatTime(Double(io.lowerBound) / clip.sampleRate))"
                            + " → \(formatTime(Double(io.upperBound) / clip.sampleRate))"
                    )
                    .foregroundColor(Theme.inOutText)
                }
            }
            Spacer()
            // Undo history is capped by memory, not just by count, so on a long
            // recording you genuinely get fewer steps. Say so rather than
            // letting ⌘Z quietly run out.
            if clip.undoDepth > 0 {
                Text("undo \(clip.undoDepth)")
                    .foregroundColor(Theme.textDim)
                    .help("Undo steps available. Long files hold fewer, because each step is a full copy of the audio.")
            }
            if !clip.isEmpty {
                Text("playhead \(formatTime(Double(engine.playhead) / clip.sampleRate))")
                    .foregroundColor(Theme.textDim)
            }
            if losslessPossible {
                Text("lossless ready")
                    .foregroundColor(Theme.accent)
                    .help("This selection can be exported without re-encoding, so no quality is lost. The cut lands on the nearest compressed frame, within about 26 ms.")
            }
            if !Exporter.mp3Available {
                Text("MP3 unavailable")
                    .foregroundColor(Theme.textDim)
                    .help("Install ffmpeg or lame to export MP3.")
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.chrome)
    }

    private var toastView: some View {
        Group {
            if let toast {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Theme.accent.opacity(0.95))
                    )
                    .foregroundColor(.black)
                    .padding(.top, 46)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: toast)
    }

    private var busyView: some View {
        Group {
            if let busy {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(busy).font(.system(size: 12))
                }
                .padding(22)
                .background(
                    RoundedRectangle(cornerRadius: 10).fill(Theme.chrome)
                )
                .shadow(radius: 20)
            }
        }
    }

    // MARK: - Keyboard

    /// The command-key shortcuts. These are safe to leave to SwiftUI, because
    /// nothing else in the window competes for them.
    private var shortcuts: some View {
        Group {
            Button("") { openFile() }
                .keyboardShortcut("o", modifiers: .command)
            Button("") { keepSelection() }
                .keyboardShortcut("k", modifiers: .command)
            Button("") { deleteSelection() }
                .keyboardShortcut(.delete, modifiers: .command)
            Button("") { markSelection() }
                .keyboardShortcut("m", modifiers: .command)
            Button("") { exportSelectionOrAll() }
                .keyboardShortcut("e", modifiers: .command)
            Button("") { clip.undo(); afterEdit(keepSelection: false) }
                .keyboardShortcut("z", modifiers: .command)
            Button("") { selection = 0..<clip.frameCount }
                .keyboardShortcut("a", modifiers: .command)
            Button("") { fitAll() }
                .keyboardShortcut("0", modifiers: .command)
            // Option-X clears In and Out, as in Premiere and Final Cut.
            Button("") { clearInOut() }
                .keyboardShortcut("x", modifiers: .option)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
    }

    /// The bare keys: Space, Delete, J / K / L, Return, Escape, arrows.
    ///
    /// These go through an AppKit event monitor rather than SwiftUI shortcuts,
    /// because a hidden button holding a modifier-free key loses to whatever
    /// control has focus. Returning true swallows the key.
    private func handleKey(_ event: NSEvent) -> Bool {
        // Anything with command, option or control belongs to the menus above.
        guard event.hasNoCommandModifiers else { return false }

        let whole = selection ?? 0..<clip.frameCount

        switch event.keyCode {
        case KeyCode.space:
            guard !clip.isEmpty else { return false }
            togglePlay()
            return true

        case KeyCode.delete, KeyCode.forwardDelete:
            // Plain Delete removes the selection. With nothing selected, let
            // the key through rather than wiping the whole file by accident.
            guard selection != nil else { return false }
            deleteSelection()
            return true

        case KeyCode.returnKey:
            guard !clip.isEmpty else { return false }
            engine.stop()
            engine.playheadMoved()
            engine.playhead = selection?.lowerBound ?? 0
            return true

        case KeyCode.escape:
            selection = nil
            engine.playheadMoved()      // deselecting also drops back to 1x
            return true

        case KeyCode.leftArrow, KeyCode.rightArrow:
            guard !clip.isEmpty else { return false }
            // Nudge the playhead: a tenth of a second, or a whole second with
            // shift held.
            let step = event.modifierFlags.contains(.shift) ? 1.0 : 0.1
            let frames = Int(step * clip.sampleRate)
            let direction = event.keyCode == KeyCode.leftArrow ? -1 : 1
            engine.playheadMoved()
            engine.playhead = max(0, min(
                engine.playhead + frames * direction,
                max(clip.frameCount - 1, 0)
            ))
            return true

        default:
            break
        }

        // J / K / L: the shuttle keys every editor shares.
        switch event.plainCharacter {
        case "j":
            guard !clip.isEmpty else { return false }
            engine.shuttleBackward(range: whole)
            return true
        case "k":
            guard !clip.isEmpty else { return false }
            engine.pause()
            return true
        case "l":
            guard !clip.isEmpty else { return false }
            engine.shuttleForward(range: whole)
            return true

        // I and O: the In and Out keys every editor shares. With shift they
        // jump the playhead to the point instead of setting it.
        case "i":
            guard !clip.isEmpty else { return false }
            if event.modifierFlags.contains(.shift) { goTo(inPoint) } else { setIn() }
            return true
        case "o":
            guard !clip.isEmpty else { return false }
            if event.modifierFlags.contains(.shift) { goTo(outPoint) } else { setOut() }
            return true
        case "m":
            guard !clip.isEmpty else { return false }
            saveSpan()
            return true
        default:
            return false
        }
    }

    // MARK: - In and Out

    /// The span between In and Out, or nil when neither is set. A lone In
    /// runs to the end, a lone Out starts at the beginning.
    private var inOutRange: Range<Int>? {
        guard inPoint != nil || outPoint != nil, !clip.isEmpty else { return nil }
        let lo = max(0, inPoint ?? 0)
        let hi = min(outPoint ?? clip.frameCount, clip.frameCount)
        return hi > lo ? lo..<hi : nil
    }

    /// Set In at the playhead. If that puts it at or past Out, the old Out is
    /// dropped, the way editors do: you are starting a new span, so set its
    /// end next.
    private func setIn(at frame: Int? = nil) {
        guard !clip.isEmpty else { return }
        let at = min(frame ?? engine.playhead, clip.frameCount - 1)
        inPoint = at
        if let out = outPoint, out <= at { outPoint = nil }
        show("In  \(formatTime(Double(at) / clip.sampleRate))")
    }

    /// Set Out at the playhead. The mirror image of setIn.
    private func setOut(at frame: Int? = nil) {
        guard !clip.isEmpty else { return }
        let at = min(max(frame ?? engine.playhead, 1), clip.frameCount)
        outPoint = at
        if let start = inPoint, start >= at { inPoint = nil }
        show("Out  \(formatTime(Double(at) / clip.sampleRate))")
    }

    private func goTo(_ point: Int?) {
        guard let point, !clip.isEmpty else { return }
        engine.stop()
        engine.playheadMoved()
        engine.playhead = min(point, clip.frameCount - 1)
    }

    private func clearInOut() {
        guard inPoint != nil || outPoint != nil else { return }
        inPoint = nil
        outPoint = nil
        show("In and Out cleared")
    }

    // MARK: - Mouse buttons SwiftUI cannot see

    /// Where an AppKit mouse event landed inside the waveform, in the
    /// waveform's own coordinates, or nil when it landed somewhere else.
    ///
    /// AppKit counts y from the bottom of the window, SwiftUI from the top,
    /// so the point goes through the window's content view to be turned the
    /// right way up before it is compared with the waveform's frame.
    private func waveLocation(_ event: NSEvent) -> CGPoint? {
        guard let view = event.window?.contentView else { return nil }
        let p = view.convert(event.locationInWindow, from: nil)
        let y = view.isFlipped ? p.y : view.bounds.height - p.y
        let local = CGPoint(x: p.x - waveFrame.minX, y: y - waveFrame.minY)
        guard local.x >= 0, local.x <= waveFrame.width,
              local.y >= 0, local.y <= waveFrame.height else { return nil }
        return local
    }

    /// Option + right click on the waveform sets Out there. A plain right
    /// click is left alone.
    private func handleRightMouseDown(_ event: NSEvent) -> Bool {
        guard !clip.isEmpty,
              event.modifierFlags.contains(.option),
              let point = waveLocation(event) else { return false }
        let frame = max(0, min(transform.frame(forX: point.x), clip.frameCount))
        setOut(at: frame)
        return true
    }

    /// Middle-button drag pans along the clip, like grabbing the tape and
    /// sliding it. Starts only on the waveform, but keeps going wherever the
    /// mouse wanders until the button comes up.
    private func handleOtherMouse(_ event: NSEvent) -> Bool {
        guard !clip.isEmpty, event.buttonNumber == 2 else { return false }
        switch event.type {
        case .otherMouseDown:
            middlePanning = waveLocation(event) != nil
            return middlePanning
        case .otherMouseDragged:
            guard middlePanning else { return false }
            // Dragging right pulls earlier audio into view, as with a hand.
            transform.startFrame -= Int(Double(event.deltaX) * transform.framesPerPoint)
            clampTransform()
            return true
        case .otherMouseUp:
            defer { middlePanning = false }
            return middlePanning
        default:
            return false
        }
    }

    // MARK: - Saved spans

    /// Save the In to Out span, or the selection if there is no In or Out.
    private func saveSpan() {
        guard let range = inOutRange ?? selection else {
            show("Set In and Out, or select something, first")
            return
        }
        let name = "Span \(clip.spans.count + 1)"
        clip.spans.append(SavedSpan(name: name, range: range))
        clip.spans.sort { $0.range.lowerBound < $1.range.lowerBound }
        showSpans = true
        show("Saved \(name)")
    }

    /// Bring a saved span back as In and Out, put the playhead on its In,
    /// and make sure it is on screen without changing the zoom unless it
    /// does not fit.
    private func recall(_ span: SavedSpan) {
        let r = span.range
        inPoint = r.lowerBound
        outPoint = r.upperBound
        selection = nil
        engine.stop()
        engine.playheadMoved()
        engine.playhead = r.lowerBound

        let visible = Int(Double(viewWidth) * transform.framesPerPoint)
        if r.count > visible {
            let pad = r.count / 12
            transform = WaveTransform(
                framesPerPoint: max(Double(r.count + 2 * pad) / Double(max(viewWidth, 1)), 0.02),
                startFrame: max(0, r.lowerBound - pad)
            )
        } else if r.lowerBound < transform.startFrame
                    || r.upperBound > transform.startFrame + visible {
            // Centre it at the current zoom.
            transform.startFrame = r.lowerBound + r.count / 2 - visible / 2
        }
        clampTransform()
    }

    // MARK: - Loudness

    /// What Match loudness acts on: the selection, else In to Out.
    private var loudnessRange: Range<Int>? {
        snappedSelection() ?? inOutRange
    }

    /// Re-measure the whole clip in the background. A newer measurement that
    /// finishes first wins; a stale one is thrown away.
    private func measureLoudness() {
        guard !clip.isEmpty else { clipLoudness = nil; return }
        let revision = clip.revision
        let channels = clip.channels
        let rate = clip.sampleRate
        let whole = 0..<clip.frameCount
        Task {
            let value = await Task.detached(priority: .utility) {
                Loudness.integrated(channels: channels, range: whole, sampleRate: rate)
            }.value
            if clip.revision == revision { clipLoudness = value }
        }
    }

    /// Tell the picture where the sound is. See VideoFollower.swift.
    private func followVideo() {
        video.follow(
            playhead: engine.playhead,
            clip: clip,
            isPlaying: engine.isPlaying,
            backwards: engine.playingBackwards,
            rate: engine.rate
        )
    }

    // MARK: - Scroll wheel

    /// Wheel or two-finger scroll over the waveform: zoom around the pointer.
    /// Horizontal scrolling pans instead.
    private func handleScroll(_ event: NSEvent) -> Bool {
        guard !clip.isEmpty else { return false }

        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        guard dx != 0 || dy != 0 else { return false }

        // AppKit gives the pointer in window coordinates, whose x axis matches
        // SwiftUI's global space, so x needs no conversion. Only x matters here.
        let pointerX = event.locationInWindow.x - waveFrame.minX
        let clampedX = max(0, min(pointerX, waveFrame.width))
        let anchor = max(0, min(
            transform.frame(forX: clampedX),
            max(clip.frameCount - 1, 0)
        ))

        if abs(dx) > abs(dy) {
            // Pan. framesPerPoint converts screen travel into samples.
            transform.startFrame -= Int(Double(dx) * transform.framesPerPoint)
        } else {
            // Zoom. A trackpad sends many small precise deltas, a wheel sends
            // one chunky notch, so they need different sensitivities or the
            // trackpad flies off the scale.
            let factor: Double
            if event.hasPreciseScrollingDeltas {
                factor = pow(1.004, -Double(dy))
            } else {
                factor = dy > 0 ? 1 / 1.3 : 1.3
            }
            transform = transform.zoomed(
                by: factor,
                around: anchor,
                limit: clip.frameCount
            )
        }

        clampTransform()
        return true
    }

    /// "1x", "0.5x", "2x". Trailing zeros dropped, because "1.0x" reads worse.
    private func rateLabel(_ rate: Float) -> String {
        rate == rate.rounded()
            ? String(format: "%.0fx", rate)
            : String(format: "%.2gx", rate)
    }

    // MARK: - Opening

    private func openFile() {
        let panel = NSOpenPanel()
        // Video too: the sound is read out of it, and the picture is shown
        // above the waveform. MOV, MP4 and M4V are what macOS plays natively.
        panel.allowedContentTypes = [
            .audio, .mp3, .wav, .aiff, .mpeg4Audio,
            .quickTimeMovie, .mpeg4Movie, .appleProtectedMPEG4Video, .movie
        ]
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url {
            load(url: url)
        }
    }

    private func load(url: URL) {
        busy = "Reading \(url.lastPathComponent)…"
        Task {
            do {
                let decoded = try await Task.detached(priority: .userInitiated) {
                    try AudioClip.decode(url: url)
                }.value
                clip.adopt(decoded)
                engine.prepare(for: clip)
                engine.playhead = 0
                selection = nil
                marked = []
                inPoint = nil
                outPoint = nil
                // Looks for a picture; audio files leave the panel hidden.
                video.load(url: url)
                measureLoudness()
                fitAll()
                busy = nil
            } catch {
                busy = nil
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: - Transport

    private func togglePlay() {
        guard !clip.isEmpty else { return }
        if engine.isPlaying {
            engine.pause()
            return
        }
        let range = selection ?? 0..<clip.frameCount
        let from = range.contains(engine.playhead) ? engine.playhead : range.lowerBound
        engine.play(range: range, from: from, backwards: false)
    }

    // Backwards playback now goes through engine.shuttleBackward, so that
    // pressing J or the rewind button a second time steps up the speed instead
    // of restarting. The old playBackwards() helper was removed.

    // MARK: - Edits

    /// The selection with zero-crossing snapping applied, which is what every
    /// destructive action should actually use.
    private func snappedSelection() -> Range<Int>? {
        guard let selection else { return nil }
        return clip.snapped(selection, enabled: snapToZero)
    }

    private func keepSelection() {
        guard let range = snappedSelection() else { return }
        engine.stop()
        clip.keep(range)
        selection = nil
        marked = []
        // The timeline just changed length, so the old In and Out no longer
        // point at the same moments. Dropping them beats leaving them wrong.
        inPoint = nil
        outPoint = nil
        engine.playhead = 0
        engine.prepare(for: clip)
        fitAll()
        show("Kept \(formatTime(clip.duration))")
    }

    private func deleteSelection() {
        guard let range = snappedSelection() else { return }
        engine.stop()
        let removed = Double(range.count) / clip.sampleRate
        clip.delete(range)
        selection = nil
        marked = []
        // The timeline just changed length, so the old In and Out no longer
        // point at the same moments. Dropping them beats leaving them wrong.
        inPoint = nil
        outPoint = nil
        engine.playhead = min(range.lowerBound, max(clip.frameCount - 1, 0))
        engine.prepare(for: clip)
        // Stay where you were, at the same zoom. Jumping out to the whole
        // clip after every delete loses your place.
        clampTransform()
        show("Removed \(formatTime(removed))")
    }

    private func markSelection() {
        guard let range = snappedSelection() else { return }
        marked.append(range)
        marked.sort { $0.lowerBound < $1.lowerBound }
        selection = nil
        show("\(marked.count) region\(marked.count == 1 ? "" : "s") marked")
    }

    private func deleteMarked() {
        guard !marked.isEmpty else { return }
        engine.stop()
        let count = marked.count
        clip.delete(ranges: marked)
        marked = []
        // The timeline just changed length, so the old In and Out no longer
        // point at the same moments. Dropping them beats leaving them wrong.
        inPoint = nil
        outPoint = nil
        selection = nil
        engine.playhead = 0
        engine.prepare(for: clip)
        clampTransform()
        show("Removed \(count) regions")
    }

    private func applyFade(fadingIn: Bool) {
        guard let range = snappedSelection() else { return }
        clip.fade(range, fadingIn: fadingIn)
        afterEdit(keepSelection: true)
        show(fadingIn ? "Faded in" : "Faded out")
    }

    /// True when the current selection could be copied out without re-encoding.
    private var losslessPossible: Bool {
        preferLossless && Exporter.canCutLosslessly(
            source: clip.sourceURL,
            isPristine: clip.isPristine,
            format: exportFormat,
            codec: clip.sourceCodec
        )
    }

    /// What the export button will write, in its own words.
    private var exportLabel: String {
        if selection != nil { return "Export Selection" }
        if inOutRange != nil { return "Export In→Out" }
        return "Export"
    }

    private func trimSilence() {
        engine.stop()
        let removed = clip.trimSilence()
        selection = nil
        marked = []
        // The timeline just changed length, so the old In and Out no longer
        // point at the same moments. Dropping them beats leaving them wrong.
        inPoint = nil
        outPoint = nil
        engine.playhead = 0
        engine.prepare(for: clip)
        fitAll()
        show(removed > 0
             ? "Trimmed \(formatTime(removed)) of silence"
             : "No silence to trim")
    }

    /// Housekeeping after an edit that did not change the clip's length.
    private func afterEdit(keepSelection: Bool) {
        if !keepSelection { selection = nil }
        if clip.frameCount == 0 { marked = [] }
        engine.playhead = min(engine.playhead, max(clip.frameCount - 1, 0))
        // Undo can shorten the clip; never leave a flag standing past the end.
        if let i = inPoint, i >= clip.frameCount { inPoint = nil }
        if let o = outPoint, o > clip.frameCount { outPoint = nil }
    }

    // MARK: - Export

    private func exportSelectionOrAll() {
        guard !clip.isEmpty else { return }
        if exportFormat == .mp3, !Exporter.mp3Available {
            error = "MP3 export needs ffmpeg or lame installed.\nTry: brew install ffmpeg"
            return
        }

        // What to write, in order of how deliberate it is: a live selection
        // first, then the standing In and Out, then everything.
        let range: Range<Int>
        let suffix: String
        if let picked = snappedSelection() {
            range = picked
            suffix = "Cut"
        } else if let io = inOutRange {
            range = clip.snapped(io, enabled: snapToZero)
            suffix = Exporter.rangeSuffix(
                startSeconds: Double(io.lowerBound) / clip.sampleRate,
                endSeconds: Double(io.upperBound) / clip.sampleRate
            )
        } else {
            range = 0..<clip.frameCount
            suffix = ""
        }
        export(range, suffix: suffix)
    }

    /// Ask where to save, then write `range`. Shared by the Export button and
    /// the export button on each saved span.
    private func export(_ range: Range<Int>, suffix: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Exporter.suggestedName(
            from: clip.sourceURL,
            suffix: suffix,
            format: exportFormat
        )
        if let dir = clip.sourceURL?.deletingLastPathComponent() {
            panel.directoryURL = dir
        }
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let job = writeJob(range, to: url)
        let lossless = losslessPossible
        busy = "Writing \(url.lastPathComponent)…"

        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try job() }.value
                busy = nil
                show(lossless
                     ? "Exported losslessly, no re-encode"
                     : "Exported \(url.lastPathComponent)")
            } catch {
                busy = nil
                self.error = error.localizedDescription
            }
        }
    }

    /// Everything needed to write `range` to `url`, packed into a closure
    /// that can run on a background thread: either a lossless copy straight
    /// out of the source file, or the samples encoded in the chosen format.
    private func writeJob(_ range: Range<Int>, to url: URL) -> @Sendable () throws -> Void {
        let data = clip.slice(range)
        let rate = clip.sampleRate
        let format = exportFormat
        let lossless = losslessPossible
        let source = clip.sourceURL
        let startSeconds = Double(range.lowerBound) / rate
        let durationSeconds = Double(range.count) / rate
        return {
            if lossless, let source {
                // Copy the encoded frames straight across: no decode, no
                // re-encode, no quality lost.
                try Exporter.losslessCut(
                    source: source,
                    startSeconds: startSeconds,
                    durationSeconds: durationSeconds,
                    to: url
                )
            } else {
                try Exporter.write(channels: data, sampleRate: rate, to: url, format: format)
            }
        }
    }

    private func exportSpan(_ span: SavedSpan) {
        guard checkEncoder() else { return }
        export(clip.snapped(span.range, enabled: snapToZero), suffix: safeName(span.name))
    }

    /// Every saved span into one folder, one file each, named after the span.
    private func exportAllSpans() {
        guard !clip.spans.isEmpty, checkEncoder() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        if let dir = clip.sourceURL?.deletingLastPathComponent() {
            panel.directoryURL = dir
        }
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let jobs = clip.spans.map { span in
            writeJob(
                clip.snapped(span.range, enabled: snapToZero),
                to: folder.appendingPathComponent(Exporter.suggestedName(
                    from: clip.sourceURL, suffix: safeName(span.name), format: exportFormat
                ))
            )
        }
        busy = "Writing \(jobs.count) files…"
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    for job in jobs { try job() }
                }.value
                busy = nil
                show("Exported \(jobs.count) spans")
            } catch {
                busy = nil
                self.error = error.localizedDescription
            }
        }
    }

    /// False (with a message) when MP3 is chosen and nothing can encode it.
    private func checkEncoder() -> Bool {
        if exportFormat == .mp3, !Exporter.mp3Available {
            error = "MP3 export needs ffmpeg or lame installed.\nTry: brew install ffmpeg"
            return false
        }
        return true
    }

    /// A span name made safe for a file name: Finder forbids : and / .
    private func safeName(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Span" : cleaned
    }

    private func exportEachMarked() {
        guard !marked.isEmpty else { return }
        if exportFormat == .mp3, !Exporter.mp3Available {
            error = "MP3 export needs ffmpeg or lame installed.\nTry: brew install ffmpeg"
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        if let dir = clip.sourceURL?.deletingLastPathComponent() {
            panel.directoryURL = dir
        }
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let base = clip.sourceURL?.deletingPathExtension().lastPathComponent ?? "Audio"
        let pieces = marked.map { clip.slice($0) }
        let rate = clip.sampleRate
        let format = exportFormat
        busy = "Writing \(pieces.count) files…"

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    for (index, data) in pieces.enumerated() {
                        let name = String(format: "%@ %02d.%@",
                                          base, index + 1, format.fileExtension)
                        try Exporter.write(
                            channels: data,
                            sampleRate: rate,
                            to: folder.appendingPathComponent(name),
                            format: format
                        )
                    }
                }.value
                busy = nil
                show("Exported \(pieces.count) files")
            } catch {
                busy = nil
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: - View helpers

    private func fitAll() {
        guard clip.frameCount > 0 else { return }
        transform = .fitting(frameCount: clip.frameCount, width: viewWidth)
    }

    private func fitSelection() {
        guard let selection, selection.count > 1 else { return }
        // A little air on each side so the edges are visible.
        let pad = selection.count / 12
        let lo = max(0, selection.lowerBound - pad)
        let hi = min(clip.frameCount, selection.upperBound + pad)
        transform = WaveTransform(
            framesPerPoint: max(Double(hi - lo) / Double(max(viewWidth, 1)), 0.02),
            startFrame: lo
        )
    }

    /// Scroll the view when the playhead reaches its edge, the way a tape
    /// machine's window follows the tape.
    ///
    /// Only while playing, so it never fights you when you are panning by hand,
    /// and only when zoomed in far enough that some of the clip is off screen.
    private func followPlayhead() {
        guard engine.isPlaying, clip.frameCount > 0, viewWidth > 1 else { return }

        let visible = Int(Double(viewWidth) * transform.framesPerPoint)
        // The whole clip already fits: there is nothing to follow.
        guard visible > 0, visible < clip.frameCount else { return }

        let head = engine.playhead
        let left = transform.startFrame
        let right = left + visible
        // A margin of a tenth of the window, so the playhead does not sit
        // exactly on the edge before the view moves.
        let margin = max(visible / 10, 1)

        guard head < left + margin || head > right - margin else { return }

        // Land the playhead a tenth of the way in from the edge it is heading
        // away from, which leaves the most of what is coming next visible.
        let lead = engine.playingBackwards
            ? Int(Double(visible) * 0.9)
            : Int(Double(visible) * 0.1)
        transform.startFrame = max(0, min(head - lead, clip.frameCount - visible))
    }

    private func clampTransform() {
        transform = transform.clamped(frameCount: clip.frameCount, width: viewWidth)
    }

    private func show(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if toast == message { toast = nil }
        }
    }
}
