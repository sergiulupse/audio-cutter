//
//  SpansPanel.swift
//  The list of saved spans down the right-hand side of the window.
//
//  A span is an In and Out you saved to come back to: press M (or Regions >
//  Save span) and the current In to Out goes on this list. Click a row to
//  get its In and Out back and jump there. Rename it by clicking its name.
//  Each row has its own export button, and Export all writes every span into
//  one folder, one file each, named after the span.
//

import SwiftUI

struct SpansPanel: View {
    @Binding var spans: [SavedSpan]
    var sampleRate: Double
    var onRecall: (SavedSpan) -> Void
    var onExport: (SavedSpan) -> Void
    var onExportAll: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Spans")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.text)
                Spacer()
                Button("Export all", action: onExportAll)
                    .controlSize(.small)
                    .help("Write every span to a folder, one file each")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            Divider().overlay(Theme.laneDivider)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach($spans) { $span in
                        row(span: $span)
                    }
                }
                .padding(6)
            }
        }
        .background(Theme.chrome)
    }

    private func row(span: Binding<SavedSpan>) -> some View {
        let value = span.wrappedValue
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                // Rename in place. Return hands the keyboard back to the
                // editor, so Space and the other bare keys work again.
                TextField("Name", text: span.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.text)
                    .onSubmit { NSApp.keyWindow?.makeFirstResponder(nil) }
                Text("\(formatTime(Double(value.range.lowerBound) / sampleRate))"
                     + " → \(formatTime(Double(value.range.upperBound) / sampleRate))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Theme.textDim)
                    // Clicking the times also goes back to the span. Only
                    // the times, not the whole row, so it never fights the
                    // name field for the click.
                    .onTapGesture { onRecall(value) }
            }
            Spacer(minLength: 0)
            Button {
                onRecall(value)
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .help("Go back to this span: restores its In and Out")
            Button {
                onExport(value)
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .help("Export this span")
            Button {
                spans.removeAll { $0.id == value.id }
            } label: {
                Image(systemName: "trash")
            }
            .help("Remove this span from the list (the audio is not touched)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.laneBackground))
    }
}
