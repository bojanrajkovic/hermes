import DiffKit
import SwiftUI

/// `+12 −3`. The signs carry the meaning; the colors repeat it.
struct ChangeCounts: View {
    let additions: Int
    let deletions: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: "+\(additions)").foregroundStyle(DiffColors.addedText)
            Text(verbatim: "−\(deletions)").foregroundStyle(DiffColors.removedText)
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(additions) additions, \(deletions) deletions")
    }
}

/// The icon for what happened to a file. Each kind has its own shape.
struct ChangeIcon: View {
    let change: FileChange

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(tint)
            .help(label)
            .accessibilityLabel(label)
    }

    private var symbol: String {
        switch change {
        case .added: "plus.square.fill"
        case .deleted: "minus.square.fill"
        case .modified: "dot.square.fill"
        case .renamed: "arrow.right.square.fill"
        case .copied: "plus.square.on.square.fill"
        }
    }

    private var label: String {
        switch change {
        case .added: "Added"
        case .deleted: "Deleted"
        case .modified: "Modified"
        case .renamed: "Renamed"
        case .copied: "Copied"
        }
    }

    private var tint: Color {
        switch change {
        case .added: DiffColors.addedText
        case .deleted: DiffColors.removedText
        case .modified: .orange
        case .renamed: .blue
        case .copied: .teal
        }
    }
}

/// A notice in place of a file's lines, or above them. It says, for example, that the file is
/// binary, that GitHub didn't send the file's diff, or that the diff is too long to show at once.
struct NoticeRow: View {
    let notice: FileNotice
    let loadLargeDiff: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Label(text, systemImage: symbol)
                .foregroundStyle(.secondary)
            if case .large = notice {
                Button("Load Diff", action: loadLargeDiff)
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, DiffMetrics.headerPaddingHorizontal)
        .padding(.vertical, 10)
    }

    private var text: String {
        switch notice {
        case .binary: "Binary file not shown."
        case .omitted: "GitHub didn't send this file's diff. The file is binary, or its diff is too large."
        case .renamed(let from, let to): "Renamed from \(from) to \(to) without changes."
        case .copied(let from, let to): "Copied from \(from) to \(to) without changes."
        case .modeChanged(let old, let new): "File mode changed from \(old) to \(new)."
        case .empty: "Empty file."
        case .large(let lines): "Large diffs are not shown by default (\(lines.formatted()) lines)."
        }
    }

    private var symbol: String {
        switch notice {
        case .binary: "doc.zipper"
        case .omitted: "doc.badge.ellipsis"
        case .renamed: "arrow.right"
        case .copied: "doc.on.doc"
        case .modeChanged: "lock.open"
        case .empty: "doc"
        case .large: "doc.text.magnifyingglass"
        }
    }
}
