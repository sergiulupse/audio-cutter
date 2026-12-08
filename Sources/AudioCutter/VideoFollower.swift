//
//  VideoFollower.swift
//  The picture for video files, kept in step with the audio playhead.
//
//  HOW THIS WORKS, in plain language
//  --------------------------------------------------------------------------
//  When a MOV or MP4 is opened, two things read the same file:
//
//    * AudioClip decodes the sound into memory, exactly as for an audio file.
//      Everything you hear still comes from there: playback, J/K/L, scrubbing,
//      export. Nothing about the audio changed to make video work.
//
//    * An AVPlayer, muted, shows the picture.
//
//  The audio is the boss and the video follows it, never the other way round.
//  The audio engine already knows exactly where it is (it counts rendered
//  samples), so the video is simply told to be there too:
//
//    Playing forwards   the player runs at the same speed as the audio. Every
//                       tick we compare where the picture is with where the
//                       sound is, and only if they have drifted apart by more
//                       than two frames do we nudge the picture back. Nudging
//                       on every tick would make it stutter.
//
//    Anything else      paused, playing backwards, scrubbing, dragging In or
//                       Out: the player stands still and we seek it to the
//                       exact frame under the playhead.
//
//  Seeking is the expensive part. A drag can ask for 60 new positions a
//  second, far faster than a long-GOP H.264 file can decode them, and firing
//  them all off just queues up a backlog that makes the picture lag behind
//  the mouse. So we "chase": only one seek is ever in flight. While it runs we
//  just remember the latest position asked for, and when it finishes we go
//  straight there, skipping everything in between. This is the pattern Apple
//  describes in its technical note QA1820 on smooth scrubbing.
//
//  After a cut the audio timeline no longer matches the file, so every
//  position goes through AudioClip.sourceFrame first: the video jumps across
//  the cut exactly where the audio does.
//

import AVFoundation
import AppKit
import Combine
import SwiftUI

@MainActor
final class VideoFollower: ObservableObject {

    /// The player, or nil when the open file has no picture. The view shows
    /// the video panel only while this is set.
    @Published private(set) var player: AVPlayer?
    /// The picture's natural shape, so the panel can letterbox it properly.
    @Published private(set) var aspectRatio: CGFloat = 16.0 / 9.0

    /// How far apart picture and sound may drift during playback before we
    /// correct it. Two frames at 25 fps: too small to see as a sync error,
    /// large enough that ordinary jitter never triggers a seek.
    private let driftTolerance = 0.08

    // The chase: the seek running now, and the one to run when it is done.
    private var seekInFlight = false
    private var pendingTarget: CMTime?

    /// Bumped on every load, so a slow load of a previous file can never
    /// install its player over the current one.
    private var loadGeneration = 0

    // MARK: - Loading

    /// Look for a picture in `url`. Audio-only files, and anything AVFoundation
    /// cannot show, simply leave the panel hidden.
    func load(url: URL) {
        loadGeneration &+= 1
        let thisLoad = loadGeneration
        unload()

        Task {
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let size = try? await track.load(.naturalSize),
                  let transform = try? await track.load(.preferredTransform),
                  thisLoad == loadGeneration
            else { return }

            // Phone footage is often stored sideways with a rotation flag, so
            // apply the flag before measuring the shape.
            let shown = size.applying(transform)
            let w = abs(shown.width), h = abs(shown.height)
            if w > 0, h > 0 { aspectRatio = w / h }

            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            // Muted: the sound comes from our own engine. Two copies of the
            // same audio a few milliseconds apart would sound like a flanger.
            player.isMuted = true
            // A local file never needs buffering, and this setting makes
            // setting a rate start the picture at once instead of waiting.
            player.automaticallyWaitsToMinimizeStalling = false
            player.actionAtItemEnd = .pause
            self.player = player
        }
    }

    func unload() {
        player?.pause()
        player = nil
        seekInFlight = false
        pendingTarget = nil
    }

    // MARK: - Following

    /// Called whenever the playhead moves or the transport changes. Cheap when
    /// nothing needs doing, which is almost every call during playback.
    func follow(
        playhead: Int,
        clip: AudioClip,
        isPlaying: Bool,
        backwards: Bool,
        rate: Float
    ) {
        guard let player, clip.sampleRate > 0 else { return }

        let sourceFrame = clip.sourceFrame(forTimelineFrame: playhead)
        let seconds = Double(sourceFrame) / clip.sampleRate
        let target = CMTime(seconds: seconds, preferredTimescale: 600)

        if isPlaying, !backwards {
            // Rolling forwards: match the speed, and correct only real drift.
            if player.rate != rate {
                player.rate = rate
            }
            let drift = abs(player.currentTime().seconds - seconds)
            if drift > driftTolerance {
                chase(to: target)
            }
        } else {
            // Standing still, or going backwards. Backwards playback is
            // shown as a stream of exact seeks rather than a negative rate:
            // most video files cannot play in reverse smoothly, and a seek
            // per tick through the chase gives the same look reliably.
            if player.rate != 0 {
                player.pause()
            }
            if player.currentTime() != target {
                chase(to: target)
            }
        }
    }

    /// Seek to `target`, or remember it if a seek is already running.
    private func chase(to target: CMTime) {
        guard let player else { return }
        if seekInFlight {
            pendingTarget = target
            return
        }
        seekInFlight = true
        // Zero tolerance means "this exact frame". Slower than letting the
        // player snap to the nearest keyframe, but a keyframe can be seconds
        // away, and then the picture would not match what you hear.
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seekInFlight = false
                if let next = self.pendingTarget {
                    self.pendingTarget = nil
                    self.chase(to: next)
                }
            }
        }
    }
}

// MARK: - The panel

/// Shows an AVPlayer's picture with no controls on top of it.
///
/// SwiftUI's own VideoPlayer always draws a control bar and takes the Space
/// bar for itself, which would fight the editor's transport. A bare
/// AVPlayerLayer in a plain NSView is just the picture.
struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
    }

    final class PlayerLayerView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            // Fit the whole picture inside the panel, with black bars where
            // the shapes differ, rather than cropping any of it.
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            // Without this, resizing the panel animates the picture into
            // place half a second late.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }
}
