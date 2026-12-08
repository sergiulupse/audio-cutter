//
//  LoudnessPanel.swift
//  Clean up > Match loudness: bring a selection up (or down) to the level of
//  the rest of the clip.
//
//  The panel measures two things in LUFS (see Loudness.swift for what that
//  is): the whole clip, and the selection, or In to Out when nothing is
//  selected. The target starts at the clip's level, since "make this quiet
//  bit sit with the rest" is the usual job, but you can type any value.
//
//  If reaching the target would push the selection's loudest peak past
//  -0.3 dBFS, the gain stops there instead and the panel says how far short
//  it landed. Nothing is ever squashed or distorted to get there.
//

import SwiftUI

struct LoudnessPanel: View {
    @ObservedObject var clip: AudioClip
    let range: Range<Int>?
    let clipLoudness: Double?
    /// Called with the gain in dB to apply to `range`.
    var onApply: (Double) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectionLoudness: Double?
    @State private var selectionPeak: Float = 0
    @State private var measuring = true
    @State private var target: Double = -16

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Match loudness")
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("Whole clip").foregroundColor(.secondary)
                    Text(format(clipLoudness))
                }
                GridRow {
                    Text("Selection").foregroundColor(.secondary)
                    Text(measuring ? "measuring…" : format(selectionLoudness))
                }
                GridRow {
                    Text("Selection peak").foregroundColor(.secondary)
                    Text(selectionPeak > 0
                         ? String(format: "%.1f dBFS", 20 * log10(Double(selectionPeak)))
                         : "–")
                }
            }
            .font(.system(size: 12, design: .monospaced))

            HStack {
                Text("Target")
                TextField("", value: $target, format: .number.precision(.fractionLength(1)))
                    .frame(width: 64)
                    .multilineTextAlignment(.trailing)
                Text("LUFS")
                Stepper("", value: $target, in: -60...0, step: 0.5)
                    .labelsHidden()
                Button("Clip level") {
                    if let clipLoudness { target = clipLoudness }
                }
                .disabled(clipLoudness == nil)
            }

            Text(summary)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 340, alignment: .leading)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    if let gain = plannedGain?.gainDB { onApply(gain) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plannedGain == nil || abs(plannedGain?.gainDB ?? 0) < 0.05)
            }
        }
        .padding(20)
        .frame(width: 380)
        .task { await measure() }
    }

    /// The gain that gets the selection to the target, capped by its peak.
    private var plannedGain: (gainDB: Double, shortByDB: Double)? {
        guard let current = selectionLoudness else { return nil }
        return Loudness.matchGain(current: current, target: target, peak: selectionPeak)
    }

    private var summary: String {
        if measuring { return "Measuring the selection…" }
        guard range != nil else { return "Select something, or set In and Out, first." }
        guard let plan = plannedGain else { return "The selection is silent, so there is nothing to match." }
        var text = String(format: "Applies %+.1f dB to the selection.", plan.gainDB)
        if plan.shortByDB > 0.05 {
            text += String(format: " That is %.1f dB short of the target: going further would push the peaks past -0.3 dBFS and distort them.", plan.shortByDB)
        }
        return text
    }

    private func format(_ lufs: Double?) -> String {
        lufs.map { String(format: "%.1f LUFS", $0) } ?? "–"
    }

    private func measure() async {
        if let clipLoudness { target = (clipLoudness * 10).rounded() / 10 }
        guard let range else { measuring = false; return }
        let channels = clip.channels
        let rate = clip.sampleRate
        let result = await Task.detached(priority: .userInitiated) {
            (Loudness.integrated(channels: channels, range: range, sampleRate: rate),
             Loudness.peak(channels: channels, range: range))
        }.value
        selectionLoudness = result.0
        selectionPeak = result.1
        measuring = false
    }
}
