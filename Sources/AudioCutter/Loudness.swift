//
//  Loudness.swift
//  How loud something sounds, measured in LUFS.
//
//  WHY NOT JUST THE PEAK, OR THE PLAIN AVERAGE
//  --------------------------------------------------------------------------
//  The existing Normalize looks at the single loudest sample. That says how
//  close to distortion a file is, not how loud it sounds: one door slam sets
//  the peak while the voice around it stays quiet.
//
//  A plain average (RMS) is closer, but it hears like a microphone, not like
//  a person. Our ears are deaf to deep bass and extra sensitive around the
//  presence range where consonants live, so a bass-heavy passage reads loud
//  on RMS and sounds quiet in the room.
//
//  LUFS (Loudness Units relative to Full Scale, ITU-R BS.1770) fixes both.
//  It is what Premiere, Resolve, YouTube and every broadcaster use:
//
//    1. K-weighting. Two filters shape the audio the way the ear hears it:
//       a gentle shelf that lifts the top end by about 4 dB, and a high-pass
//       that ignores the rumble under 40 Hz.
//
//    2. Blocks. The weighted audio is cut into 400 ms windows, each one
//       overlapping the last by three quarters, and the energy of each
//       window is measured.
//
//    3. Gating. Pauses would drag the average down, so windows quieter than
//       -70 LUFS are thrown out, and then anything 10 LU below the average of
//       what is left. What remains is "the loudness while something is being
//       said", which is the number you actually care about.
//
//  One LU is one dB, so matching two pieces is simple arithmetic: if the clip
//  sits at -18 LUFS and the selection at -24, the selection needs +6 dB.
//

import Foundation

enum Loudness {

    /// The integrated loudness of `range`, in LUFS, or nil when there is
    /// nothing above the -70 LUFS floor (silence).
    ///
    /// Pure function, no main actor: call it from a background task for
    /// anything long. A two-hour stereo file takes about a second.
    static func integrated(
        channels: [[Float]],
        range: Range<Int>,
        sampleRate: Double
    ) -> Double? {
        guard sampleRate > 0, !channels.isEmpty else { return nil }
        let lo = max(0, range.lowerBound)
        let hi = min(range.upperBound, channels[0].count)
        guard hi - lo > 1 else { return nil }

        // Energy per 100 ms step, summed across channels. Four steps make one
        // 400 ms block, and sliding one step at a time is the 75% overlap.
        let stepLength = max(Int(sampleRate * 0.1), 1)
        let stepCount = (hi - lo) / stepLength
        var steps = [Double](repeating: 0, count: max(stepCount, 1))
        // Anything shorter than one step still gets a reading, as one block.
        let shortTotal = stepCount == 0

        for channel in channels {
            var filter = KWeighting(sampleRate: sampleRate)
            channel.withUnsafeBufferPointer { buf in
                for i in lo..<hi {
                    let y = filter.process(Double(buf[i]))
                    let step = shortTotal ? 0 : (i - lo) / stepLength
                    if step < steps.count { steps[step] += y * y }
                }
            }
            // Front left and right, and mono, all carry a weight of 1.0 in
            // the standard. Surround channels would differ; this app only
            // ever shows one or two.
        }

        // Mean square of each 400 ms block.
        var blocks: [Double] = []
        if stepCount >= 4 {
            blocks.reserveCapacity(stepCount - 3)
            var running = steps[0] + steps[1] + steps[2]
            for k in 3..<stepCount {
                running += steps[k]
                blocks.append(running / Double(4 * stepLength))
                running -= steps[k - 3]
            }
        } else {
            // Shorter than one block: no meaningful gating, so measure the
            // whole thing as one. Good enough for a word or a breath.
            let used = shortTotal ? (hi - lo) : stepCount * stepLength
            blocks = [steps.reduce(0, +) / Double(max(used, 1))]
        }

        // Absolute gate: -70 LUFS, below which nothing counts.
        let absoluteGate = energy(forLUFS: -70)
        let audible = blocks.filter { $0 > absoluteGate }
        guard !audible.isEmpty else { return nil }

        // Relative gate: 10 LU under the average of the audible blocks.
        let firstPass = audible.reduce(0, +) / Double(audible.count)
        let relativeGate = firstPass * pow(10, -10.0 / 10)
        let kept = audible.filter { $0 > relativeGate }
        guard !kept.isEmpty else { return nil }

        return lufs(forEnergy: kept.reduce(0, +) / Double(kept.count))
    }

    /// The loudest absolute sample in `range`, 0...1.
    static func peak(channels: [[Float]], range: Range<Int>) -> Float {
        var top: Float = 0
        for channel in channels {
            let lo = max(0, range.lowerBound)
            let hi = min(range.upperBound, channel.count)
            guard hi > lo else { continue }
            channel.withUnsafeBufferPointer { buf in
                for i in lo..<hi { top = max(top, abs(buf[i])) }
            }
        }
        return top
    }

    /// The gain, in dB, that takes `current` LUFS to `target` LUFS without
    /// letting `peak` go over the ceiling. Returns the gain to apply and how
    /// far short of the target it had to stop (0 when it got there).
    ///
    /// The ceiling is -0.3 dBFS, the same headroom Normalize leaves, so the
    /// result survives MP3 and AAC encoding without clipping.
    static func matchGain(
        current: Double,
        target: Double,
        peak: Float
    ) -> (gainDB: Double, shortByDB: Double) {
        let wanted = target - current
        guard wanted > 0, peak > 0 else { return (wanted, 0) }
        let ceiling = 20 * log10(0.9660 / Double(peak))
        let gain = min(wanted, max(ceiling, 0))
        return (gain, wanted - gain)
    }

    // MARK: - Units

    /// BS.1770: loudness = -0.691 + 10 log10(mean square of K-weighted audio).
    static func lufs(forEnergy z: Double) -> Double {
        -0.691 + 10 * log10(max(z, 1e-12))
    }

    static func energy(forLUFS l: Double) -> Double {
        pow(10, (l + 0.691) / 10)
    }
}

/// The two K-weighting filters, run one after the other, for one channel.
///
/// The standard publishes coefficients for 48 kHz only. These formulas, the
/// ones libebur128 uses, rebuild the same two filters at any sample rate from
/// their centre frequencies and Q, so 44.1 kHz files are measured correctly
/// too.
private struct KWeighting {
    // Stage 1, the high shelf.
    private var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    // Stage 2, the high-pass.
    private var c0 = 1.0, c1 = -2.0, c2 = 1.0, d1 = 0.0, d2 = 0.0
    // Filter memory (direct form I), one pair per stage.
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    private var u1 = 0.0, u2 = 0.0, v1 = 0.0, v2 = 0.0

    init(sampleRate fs: Double) {
        do {
            let f0 = 1681.974450955533
            let gain = 3.999843853973347
            let q = 0.7071752369554196
            let k = tan(.pi * f0 / fs)
            let vh = pow(10, gain / 20)
            let vb = pow(vh, 0.4996667741545416)
            let a0 = 1 + k / q + k * k
            b0 = (vh + vb * k / q + k * k) / a0
            b1 = 2 * (k * k - vh) / a0
            b2 = (vh - vb * k / q + k * k) / a0
            a1 = 2 * (k * k - 1) / a0
            a2 = (1 - k / q + k * k) / a0
        }
        do {
            let f0 = 38.13547087602444
            let q = 0.5003270373238773
            let k = tan(.pi * f0 / fs)
            let a0 = 1 + k / q + k * k
            d1 = 2 * (k * k - 1) / a0
            d2 = (1 - k / q + k * k) / a0
        }
    }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x
        y2 = y1; y1 = y
        let v = c0 * y + c1 * u1 + c2 * u2 - d1 * v1 - d2 * v2
        u2 = u1; u1 = y
        v2 = v1; v1 = v
        return v
    }
}
