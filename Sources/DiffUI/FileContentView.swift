#if os(iOS)
import HermesUI
import SwiftUI

/// A whole file as it is at the pull request's head commit, pushed over the diff. The page
/// scrolls to one line and marks it.
struct FileContentView: View {
    let files: ChangedFiles
    let opened: OpenedFile
    @State private var phase = Phase.loading
    /// The code font follows the system's text size. Reading the size here makes SwiftUI draw the
    /// code again when the size changes.
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Phase {
        case loading
        case loaded(CodeFile)
        case failed(String)
    }

    var body: some View {
        let path = nameAndDirectory(of: opened.path)
        _ = typeSize
        return Group {
            switch phase {
            case .loading:
                ProgressView("Loading…")
            case .loaded(let file) where file.lines.isEmpty:
                ContentUnavailableView("The File Is Empty", systemImage: "doc")
            case .loaded(let file):
                FileLines(file: file, line: opened.line)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't Load the File", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            }
        }
        .environment(\.diffMetrics, DiffMetrics())
        .navigationTitle(path.name)
        .navigationSubtitle(path.directory ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        // The task runs each time the page appears. It returns early when the file has loaded.
        if case .loaded = phase { return }
        phase = .loading
        do {
            phase = .loaded(try await files.content(of: opened.path))
        } catch {
            phase = .failed(DiffLoader.message(for: error))
        }
    }
}

/// The lines of a file, scrolled to one line.
private struct FileLines: View {
    let file: CodeFile
    /// The zero-based line to mark.
    let line: Int
    /// The page appears again each time the user returns to its tab. It scrolls to the line
    /// only the first time.
    @State private var hasScrolled = false

    var body: some View {
        let digits = String(file.lines.count).count
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(file.lines) { CodeLineRow(line: $0, digits: digits, isMarked: $0.id == line) }
                }
                .padding(.vertical, DiffMetrics.hunkPadding)
            }
            .onAppear {
                if !hasScrolled { proxy.scrollTo(line, anchor: .center) }
                hasScrolled = true
            }
        }
    }
}

/// One line of a file: its number, an arrow when the line is marked, and its code.
struct CodeLineRow: View {
    let line: CodeFile.Line
    /// The width of the widest line number, in digits.
    let digits: Int
    let isMarked: Bool
    @Environment(\.diffMetrics) private var metrics

    var body: some View {
        let number = String(line.id + 1)
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            // The arrow marks the line for readers who can't tell the tint apart.
            Text(verbatim: String(repeating: " ", count: max(digits - number.count, 0)) + number + (isMarked ? " ▸ " : "   "))
                .foregroundStyle(isMarked ? .primary : .secondary)
                .accessibilityLabel(isMarked ? "Line \(number), marked" : "Line \(number)")
            Text(line.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(metrics.font)
        .padding(.horizontal, DiffMetrics.gutterPadding)
        .padding(.vertical, DiffMetrics.rowPadding)
        .background(isMarked ? Color.accentColor.opacity(0.18) : .clear)
        .accessibilityElement(children: .combine)
    }
}
#endif
