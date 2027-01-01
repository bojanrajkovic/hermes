#if os(iOS)
import DiffKit
import HermesUI
import MarkdownUI
import SwiftUI
import SyntaxKit

/// A whole file as it is at the pull request's head commit, on a page over the diff. The page
/// scrolls to one line and marks it.
///
/// A bar in the gutter marks each line that the pull request added or changed. The rest
/// works as in the diff:
/// - A line's review threads and pending comments are cards under the line. A note at the top
///   shows how many are on deleted lines, because the page shows only the new version of the file.
/// - A tap on an identifier looks up its definition.
/// - A tap on a line's comment badge, or a long press on a line of the diff, starts a comment.
struct FileContentView: View {
    let files: ChangedFiles
    let opened: OpenedFile
    /// The page's index in `ChangedFiles.openedFiles`.
    let depth: Int
    @State private var phase = Phase.loading
    /// The code font follows the system's text size. Reading the size here makes SwiftUI draw the
    /// code again when the size changes.
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Phase {
        case loading
        /// `diff` is the file's diff at the time that the page read the file. Nil for a file that the pull request doesn't change.
        case loaded(CodeFile, diff: FileDiff?)
        case failed(String)
    }

    /// The file's diff. A new head commit can change it.
    private var diff: FileDiff? { files.model.files.first { $0.diff.newPath == opened.path }?.diff }

    var body: some View {
        let path = nameAndDirectory(of: opened.path)
        let isOnTop = files.openedFiles.count == depth + 1
        _ = typeSize
        return VStack(spacing: 0) {
            if let review = files.review, review.reanchoring != nil { MoveDraftBar(review: review) }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(\.diffMetrics, DiffMetrics())
        .navigationTitle(path.name)
        .navigationSubtitle(path.directory ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .commentEditor(in: files, isActive: isOnTop)
        .definitionSheet(in: files, isActive: isOnTop)
        .navigationDestination(item: files.openedFile(at: depth + 1)) {
            FileContentView(files: files, opened: $0, depth: depth + 1)
        }
        // After a push, the diff has the new commit's line numbers, so the page reads the file again.
        .task(id: diff) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView("Loading…")
        case .loaded(let file, _) where file.lines.isEmpty:
            ContentUnavailableView("The File Is Empty", systemImage: "doc")
        case .loaded(let file, let diff):
            FileLines(files: files, file: file, diff: diff, opened: opened)
                // Until the page has read the file again, a comment could go to the wrong line.
                .disabled(diff != self.diff)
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

    private func load() async {
        let diff = diff
        // The task runs each time the page appears. It returns early when the file has loaded.
        if case .loaded(_, diff) = phase { return }
        // After a push, the old text stays on the page until the new text is ready.
        if case .loaded = phase {} else { phase = .loading }
        do {
            let file = try await files.content(of: opened.path)
            if !Task.isCancelled { phase = .loaded(file, diff: diff) }
        } catch {
            if !Task.isCancelled { phase = .failed(DiffLoader.message(for: error)) }
        }
    }
}

/// The badges, marks, and cards on a whole-file page's rows, which can change while the page is open. The
/// rows read them from the environment, because a `LazyVStack` can keep a second copy of a row with the old
/// arguments.
private struct FileMarks: Equatable {
    /// The comment badges, by zero-based line.
    var badges: [Int: LineBadge] = [:]
    /// The review threads and pending comments under each line, by zero-based line.
    var cards: [Int: [ReviewCard]] = [:]
    /// The width of the page's rows. Zero until the first layout.
    var width: CGFloat = 0
    /// The zero-based lines with a comment added since the user's last visit.
    var newLines: Set<Int> = []
    /// The zero-based line of the identifier whose definition the sheet shows.
    var symbolLine: Int?
    /// The identifier's UTF-16 offsets in the line's own text.
    var symbol: Range<Int>?
}

extension EnvironmentValues {
    @Entry fileprivate var fileMarks = FileMarks()
}

/// The lines of a file, scrolled to one line.
private struct FileLines: View {
    let files: ChangedFiles
    let file: CodeFile
    /// Nil for a file that the pull request doesn't change.
    let diff: FileDiff?
    let opened: OpenedFile
    /// The page appears again each time the user returns to its tab. It scrolls to the line
    /// only the first time.
    @State private var hasScrolled = false
    /// The identifier that the user last tapped. The page draws a box around it while the definition sheet is open.
    @State private var tapped: (line: Int, range: Range<Int>)?
    /// The time of the last long press on a line that can't have a comment. Nil when the note isn't on screen.
    @State private var refusal: Date?
    @State private var width: CGFloat = 0
    @State private var webViews = MarkdownWebViewPool()

    private static let refusalText = "GitHub accepts comments only on lines in the diff."

    var body: some View {
        VStack(spacing: 0) {
            if let diff { DeletedLinesNote(files: files, diff: diff) }
            lines
        }
    }

    private var lines: some View {
        let digits = String(file.lines.count).count
        let marks = marks
        let commentCount = files.review?.layout.commentCount(in: marks.cards.values.joined()) ?? 0
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(file.lines) { line in
                        let diffLine = diff?.line(at: DiffPosition(side: .right, line: line.id + 1))
                        CodeLineRow(
                            line: line, digits: digits, isMarked: line.id == opened.line, isChanged: diffLine?.kind == .addition
                        ) { identifier, isLow in
                            lookUp(identifier, on: line)
                            // Scroll after the next view update, because that update adds the room for the sheet.
                            if isLow { Task { withAnimation { proxy.scrollTo(line.id, anchor: UnitPoint(x: 0, y: 0.2)) } } }
                        } onTapBadge: { line in
                            guard let diff, let line = diff.line(at: DiffPosition(side: .right, line: line + 1)) else { return }
                            files.review?.write(on: line, in: diff.id)
                        }
                        .onLongPressGesture { pressed(diffLine) }
                        .accessibilityActions {
                            if let diffLine { Button("Add Comment") { startComment(on: diffLine) } }
                            ForEach(uniqueIdentifiers(of: line), id: \.name) { identifier in
                                Button("Go to Definition of \(identifier.name)") { lookUp(identifier, on: line) }
                            }
                        }
                        LineCards(line: line.id, digits: digits, files: files)
                    }
                    // Room for the definition sheet at half height, so the last lines can scroll above it.
                    if files.showsDefinition { Color.clear.containerRelativeFrame(.vertical) { height, _ in height / 2 } }
                }
                .padding(.vertical, DiffMetrics.hunkPadding)
            }
            .onAppear {
                if !hasScrolled { proxy.scrollTo(opened.line, anchor: .center) }
                hasScrolled = true
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .environment(\.fileMarks, marks)
        .environment(\.markdownWebViewPool, webViews)
        .task(id: commentCount) { await webViews.warm(for: commentCount) }
        .bottomNote(refusal == nil ? nil : Self.refusalText)
        .task(id: refusal) {
            guard refusal != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { refusal = nil }
        }
    }

    private var marks: FileMarks {
        var marks = FileMarks()
        if files.showsDefinition, let tapped { (marks.symbolLine, marks.symbol) = tapped }
        guard let diff, let review = files.review else { return marks }
        for (numbers, badge) in review.layout.badges(writing: review.writingLine)[diff.id] ?? [:] {
            if let line = numbers.newNumber { marks.badges[line - 1] = badge }
        }
        marks.width = width
        for (numbers, cards) in review.layout.cards(in: diff.id, expanded: review.expandedThreads) {
            if let line = numbers.newNumber { marks.cards[line - 1] = cards }
        }
        marks.newLines = Set(review.layout.lines(in: diff.id, withCommentWhere: files.isNew).compactMap { $0.newNumber.map { $0 - 1 } })
        return marks
    }

    private func lookUp(_ identifier: Identifier, on line: CodeFile.Line) {
        tapped = (line.id, identifier.range)
        files.lookUp(identifier, onLine: line.id, of: opened.path)
    }

    /// Starts a comment on the pressed line. If the line isn't in the diff, shows a note instead.
    ///
    /// - Parameter line: The diff's line for the pressed line. Nil when the pressed line is outside every hunk.
    private func pressed(_ line: DiffLine?) {
        guard let line else {
            refusal = .now
            AccessibilityNotification.Announcement(Self.refusalText).post()
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        startComment(on: line)
    }

    private func startComment(on line: DiffLine) {
        if let diff { files.review?.startComment(file: diff.id, from: line, to: line) }
    }

    private func uniqueIdentifiers(of line: CodeFile.Line) -> [Identifier] {
        var seen: Set<String> = []
        return line.identifiers.filter { seen.insert($0.name).inserted }
    }
}

/// The review threads and pending comments of one line, as cards under it.
private struct LineCards: View {
    /// The zero-based line.
    let line: Int
    /// The width of the widest line number, in digits.
    let digits: Int
    let files: ChangedFiles
    @Environment(\.diffMetrics) private var metrics
    @Environment(\.fileMarks) private var marks

    var body: some View {
        if let review = files.review, let cards = marks.cards[line], marks.width > 0 {
            VStack(spacing: 0) {
                ForEach(cards) { card in
                    ReviewCardView(
                        card: card, files: files, review: review,
                        place: CardPlace(rowWidth: marks.width, codeX: CodeLineRow.codeX(digits: digits, metrics: metrics))
                    )
                }
            }
        }
    }
}

/// Shows how many review threads and pending comments are on the lines that the pull request deletes from a
/// file. A tap shows the first one in the diff. The note is hidden when the count is zero.
private struct DeletedLinesNote: View {
    let files: ChangedFiles
    let diff: FileDiff

    var body: some View {
        let count = files.review?.layout.cardsOnDeletedLines(of: diff).count ?? 0
        if count > 0 {
            Button {
                files.showDeletedLineCards(of: diff)
            } label: {
                Text("\(count == 1 ? "1 thread" : "\(count) threads") on deleted lines · \(Text("Show in Diff").foregroundStyle(.tint))")
                    .font(Theme.Fonts.pageMeta)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: Theme.tapSize, alignment: .leading)
                    .padding(.horizontal, Theme.detailInset)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .background(.bar)
        }
    }
}

/// One line of a file: its number, an arrow when the line is marked, and its code.
struct CodeLineRow: View {
    let line: CodeFile.Line
    /// The width of the widest line number, in digits.
    let digits: Int
    let isMarked: Bool
    /// Whether the pull request added or changed the line. If it did, the row has a bar in the gutter.
    var isChanged = false
    /// Runs when the user taps an identifier. The second argument is whether the definition sheet would
    /// cover the row.
    var onTapIdentifier: ((Identifier, _ isLow: Bool) -> Void)?
    /// Runs when the user taps a comment badge. The argument is the badge's zero-based line. A tap at
    /// the end of this row can also count as a tap on the next line's badge, because a line is shorter than
    /// `Theme.tapSize`.
    var onTapBadge: (_ line: Int) -> Void = { _ in }
    @Environment(\.diffMetrics) private var metrics
    @Environment(\.fileMarks) private var marks

    var body: some View {
        let badge = marks.badges[line.id]
        let hasNewComments = marks.newLines.contains(line.id)
        let number = String(line.id + 1)
        let name = isChanged ? "Added line \(number)" : "Line \(number)"
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            // The arrow marks the line for readers who can't tell the tint apart.
            Text(verbatim: String(repeating: " ", count: max(digits - number.count, 0)) + number + (isMarked ? " ▸ " : "   "))
                .foregroundStyle(isMarked ? .primary : .secondary)
                .accessibilityLabel(isMarked ? "\(name), marked" : name)
            Text(line.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if marks.symbolLine == line.id, let symbol = marks.symbol {
                        painted { size in
                            let layout = codeLayout(width: size.width - 2 * Self.markOutset)
                            LineRowPainter.drawMark(
                                of: symbol, in: line.source, layout: layout, at: CGPoint(x: Self.markOutset, y: Self.markOutset)
                            )
                        }
                        .padding(-Self.markOutset)
                    }
                }
                .overlay {
                    if let onTapIdentifier {
                        GeometryReader { geometry in
                            Color.clear.contentShape(.rect).onTapGesture { point in
                                let size = geometry.size
                                if let identifier = codeLayout(width: size.width).tappedIdentifier(at: point, in: line.source, among: line.identifiers) {
                                    onTapIdentifier(identifier, isLow(geometry))
                                } else if marks.badges[line.id + 1] != nil, point.x > size.width - Theme.tapSize,
                                          point.y > size.height - (Theme.tapSize - metrics.lineHeight) {
                                    onTapBadge(line.id + 1)
                                }
                            }
                        }
                        .accessibilityHidden(true)
                    }
                }
                // Leaves room for the badge, so the code wraps before it.
                .padding(.trailing, badge.map { LineRowPainter.badgeRoom(of: $0, metrics: metrics) - DiffMetrics.gutterPadding } ?? 0)
        }
        .font(metrics.font)
        .padding(.horizontal, DiffMetrics.gutterPadding)
        .padding(.vertical, DiffMetrics.rowPadding)
        .background(isMarked ? Color.accentColor.opacity(0.18) : .clear)
        .overlay(alignment: .leading) {
            if isChanged { DiffColors.addedText.frame(width: DiffMetrics.changeBarWidth) }
        }
        .overlay {
            if let badge {
                painted { size in
                    let rect = LineRowPainter.badgeRect(of: badge, rowWidth: size.width, metrics: metrics)
                    LineRowPainter.drawBadge(badge, in: rect, metrics: metrics)
                    if hasNewComments { LineRowPainter.drawNewDot(onBadgeIn: rect) }
                }
                .allowsHitTesting(false)
                .accessibilityLabel(badge.spoken(hasNewComments: hasNewComments) ?? "")
            }
        }
        .contentShape(.rect)
        .overlay(alignment: .trailing) {
            if badge != nil {
                Color.clear.frame(width: Theme.tapSize).contentShape(.rect).onTapGesture { onTapBadge(line.id) }.accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(badge == nil ? "" : "Starts a comment")
        // On a line with a badge, VoiceOver's double tap taps the badge. On any other line, it taps the line
        // number, where a tap does nothing. A tap in the middle of the row could look up an identifier instead.
        .accessibilityActivationPoint(badge == nil ? .leading : UnitPoint(x: 0.98, y: 0.5))
    }

    /// Returns the x position where each line's code starts.
    static func codeX(digits: Int, metrics: DiffMetrics) -> CGFloat {
        // The line number has three characters after it.
        DiffMetrics.gutterPadding + CGFloat(digits + 3) * metrics.characterWidth
    }

    /// How far the box around a marked identifier can reach outside the code.
    private static let markOutset: CGFloat = 3

    private func codeLayout(width: CGFloat) -> CodeLayout {
        CodeLayout(LineRowPainter.codeString(line.text, metrics: metrics), width: width, metrics: metrics)
    }

    /// Returns a canvas that runs `draw` in a UIKit graphics context, so `LineRowPainter` can draw the
    /// diff's badges and marks on this page.
    private func painted(_ draw: @escaping @MainActor (CGSize) -> Void) -> some View {
        Canvas { context, size in
            context.withCGContext { cgContext in
                UIGraphicsPushContext(cgContext)
                defer { UIGraphicsPopContext() }
                draw(size)
            }
        }
    }

    private func isLow(_ geometry: GeometryProxy) -> Bool {
        guard let screen = geometry.bounds(of: .scrollView) else { return false }
        return -screen.minY > screen.height * 0.35
    }
}
#endif
