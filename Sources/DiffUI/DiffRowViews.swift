#if os(macOS)
import AppKit
import DiffKit
import HermesUI
import SwiftUI

struct HunkHeaderRow: View {
    let header: HunkHeader
    let file: FileModel
    @Environment(\.diffMetrics) private var metrics

    var body: some View {
        HStack(spacing: 6) {
            ForEach(header.expanders, id: \.self) { expander in
                Button(expander.title, systemImage: expander.symbol) { file.expand(region: header.region, expander.amount) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help(expander.title)
            }
            Text(verbatim: label)
                .font(metrics.font)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DiffMetrics.gutterPadding)
        .padding(.vertical, DiffMetrics.hunkPadding)
        .background(Color.accentColor.opacity(0.08))
    }

    private var label: String {
        [header.range, header.heading, header.hiddenLabel].filter { !$0.isEmpty }.joined(separator: "  ")
    }
}
#endif
