#if os(iOS)
import GitHubKit
import HermesUI
import SwiftUI

extension View {
    /// Shows a sheet with the definition of the identifier that the user tapped.
    ///
    /// - Parameter isActive: False while a page covers this view, because the page shows the sheet instead.
    func definitionSheet(in files: ChangedFiles, isActive: Bool) -> some View {
        sheet(isPresented: Binding { isActive && files.showsDefinition } set: { files.showsDefinition = $0 }) {
            DefinitionSheet(files: files)
        }
    }
}

/// The sheet that shows where a tapped identifier is defined. It opens over the diff or a whole-file
/// page, and shows the identifier's name, its kind and place, and the code around the defining line. Its buttons list the lines that
/// use the name, show the definition in the diff, and open the whole file at the definition.
/// For a name with several definitions, the sheet shows a list to pick from.
///
/// Until the app has the repository's archive, a search covers only the pull request's
/// changed files. The sheet then shows a note that the search covered only those files, and
/// offers to download the repository and search again.
private struct DefinitionSheet: View {
    let files: ChangedFiles
    /// The code font follows the system's text size. Reading the size here makes SwiftUI draw the
    /// code again when the size changes.
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let definitions = files.model.definitions
        _ = typeSize
        return VStack(spacing: 0) {
            if let page = definitions.current {
                header(page, definitions)
                Divider()
                if page.isPartial {
                    PartialSearchNote(archive: files.archive) { files.searchWholeRepository() }
                    Divider()
                }
                content(page, definitions)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The buttons act on one definition, so a list of uses hides them. Its rows open the lines.
                if case .references = page.phase {
                } else {
                    Divider()
                    actions(page, definitions)
                }
            }
        }
        .environment(\.diffMetrics, DiffMetrics())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // The user can still tap the code above a half-height sheet to look up another identifier.
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }

    private func header(_ page: DefinitionModel.Page, _ definitions: DefinitionModel) -> some View {
        HStack(alignment: .center, spacing: Theme.rowGlyphSpacing) {
            if definitions.canGoBack {
                Button("Back", systemImage: "chevron.backward") { definitions.goBack() }
                    .labelStyle(.iconOnly)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: page.name)
                    .font(Theme.Fonts.paneHeading.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                if case .file(let path, let line, _) = page.phase {
                    let place = "\(path):\(line + 1)"
                    Text(verbatim: page.kind.map { "\($0.label) · \(place)" } ?? place)
                        .font(Theme.Fonts.pageMeta)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Button("Close", systemImage: "xmark") { files.showsDefinition = false }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
        }
        .padding(.horizontal)
        // Leaves room above for the drag indicator.
        .padding(.top, Theme.detailInset)
        .padding(.bottom, Theme.cardPadding)
    }

    @ViewBuilder
    private func content(_ page: DefinitionModel.Page, _ definitions: DefinitionModel) -> some View {
        switch page.phase {
        case .searching(let status):
            // A search of the whole repository waits for the download, so the sheet shows the
            // download's progress. Any other search reads the changed files, and the sheet shows
            // that search's status even during a download.
            if files.wantsWholeRepository, case .inProgress(let progress) = files.archive {
                ArchiveProgressLine(progress: progress).padding()
            } else {
                ProgressView(status)
            }
        case .message(let title, let detail):
            ContentUnavailableView(title, systemImage: "questionmark.circle", description: Text(detail))
        case .choices(let locations):
            List {
                Section("\(locations.count) definitions") {
                    ForEach(locations) { location in
                        Button {
                            definitions.open(path: location.path, line: location.line, name: page.name, kind: location.kind)
                        } label: {
                            LocationRow(
                                title: "\(location.kind.label) · \(location.path):\(location.line + 1)", lineText: location.lineText
                            )
                        }
                    }
                }
            }
            .listStyle(.plain)
        case .references(let locations, let isTruncated):
            ReferenceList(name: page.name, locations: locations, isTruncated: isTruncated) {
                definitions.open(path: $0.path, line: $0.line, name: page.name)
            }
        case .file(_, let line, let file):
            CodeSnippet(file: file, line: line)
                // A new page starts at its own first line, not where the last one was scrolled to.
                .id(page.id)
        }
    }

    /// The height of a button's title. With a regular button's padding, the button is as tall as a large one.
    private static let buttonTitleHeight: CGFloat = 30

    private func actions(_ page: DefinitionModel.Page, _ definitions: DefinitionModel) -> some View {
        var isSearching = false
        var row: RowID?
        var place: (path: String, line: Int)?
        switch page.phase {
        case .searching: isSearching = true
        case .file(let path, let line, _):
            row = files.model.diffRow(path: path, line: line, side: page.oldVersion == nil ? .right : .left)
            // "Open File" shows the file at the head commit, which doesn't have the old version.
            if page.oldVersion == nil { place = (path, line) }
        case .message, .choices, .references: break
        }
        return HStack(spacing: Theme.rowGlyphSpacing) {
            Button {
                definitions.lookUp(.references, name: page.name, from: page.origin, at: page.position)
            } label: {
                Text("References").frame(maxWidth: .infinity, minHeight: Self.buttonTitleHeight)
            }
            .disabled(isSearching)
            .accessibilityHint("Lists the lines that use \(page.name)")

            Button {
                if let row { files.showInDiff(row, name: page.name) }
            } label: {
                Text("Show in Diff").frame(maxWidth: .infinity, minHeight: Self.buttonTitleHeight)
            }
            // "Show in Diff" needs a line that the diff shows.
            .disabled(row == nil)

            Button {
                if let place { files.openFile(place.path, line: place.line) }
            } label: {
                Text("Open File").frame(maxWidth: .infinity, minHeight: Self.buttonTitleHeight)
            }
            .disabled(place == nil)
            .accessibilityHint("Shows the whole file at this line")
        }
        // Three buttons share a phone's width. A large button's padding leaves too little of
        // it for a title, so the buttons are regular ones with a smaller font. For the largest
        // text sizes, a title shrinks before it truncates.
        .font(Theme.Fonts.rowSummary.weight(.medium))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .buttonStyle(.bordered)
        .padding()
    }
}

/// The note above the results of a search that covered only the changed files, with the
/// button that searches the whole repository.
private struct PartialSearchNote: View {
    let archive: ArchiveStatus
    let searchWholeRepository: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.readingHeadingSpacing) {
            Text(verbatim: ["Searched only this pull request's changed files.", reason].compactMap(\.self).joined(separator: " "))
                .font(Theme.Fonts.pageMeta)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if case .inProgress(let progress) = archive { ArchiveProgressLine(progress: progress) }
            Button("Search Whole Repository", systemImage: "arrow.down.circle", action: searchWholeRepository)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, Theme.cardPadding)
    }

    /// Why the app doesn't have the rest of the repository. Nil during a download, when the
    /// note shows the download's progress instead.
    private var reason: String? {
        switch archive {
        case .waiting(.cellular): "Hermes downloads the rest of a repository on Wi-Fi."
        case .waiting(.lowDataMode): "Low Data Mode is on, so Hermes hasn't downloaded the rest of the repository."
        case .waiting(.offline): "The device is offline, so Hermes hasn't downloaded the rest of the repository."
        case .inProgress: nil
        case .failed(let message): "The rest of the repository didn't download: \(message)"
        case .ready: "The rest of the repository has downloaded since."
        }
    }
}

/// A row in a list of definitions or uses. It shows the line's location above the line's code.
private struct LocationRow: View {
    let title: String
    let lineText: String
    @Environment(\.diffMetrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(Theme.Fonts.pageMeta)
                .foregroundStyle(.secondary)
                .truncationMode(.middle)
            Text(verbatim: lineText.trimmingCharacters(in: .whitespaces))
                .font(metrics.font)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .tint(.primary)
    }
}

/// The lines that use a name, grouped under a header for each file. A tap on a line shows the
/// code around it.
private struct ReferenceList: View {
    let name: String
    let locations: [ReferenceLocation]
    let isTruncated: Bool
    let open: (ReferenceLocation) -> Void
    @Environment(\.diffMetrics) private var metrics

    var body: some View {
        // Each file's lines are adjacent in `locations`, so each location either joins the last group or starts a new group.
        let files = locations.reduce(into: [(path: String, lines: [ReferenceLocation])]()) { files, location in
            if files.last?.path == location.path { files[files.count - 1].lines.append(location) }
            else { files.append((location.path, [location])) }
        }
        List {
            Text(summary(files: files.count))
                .font(Theme.Fonts.pageMeta)
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
            ForEach(files, id: \.path) { file in
                Section {
                    ForEach(file.lines) { location in
                        Button {
                            open(location)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: Theme.rowGlyphSpacing) {
                                Text(verbatim: String(location.line + 1))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                Text(verbatim: location.lineText.trimmingCharacters(in: .whitespaces))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(metrics.font)
                            .lineLimit(1)
                            .contentShape(Rectangle())
                        }
                        .tint(.primary)
                        .accessibilityLabel("Line \(location.line + 1): \(location.lineText)")
                    }
                } header: {
                    Text(verbatim: file.path)
                        .truncationMode(.middle)
                        .lineLimit(1)
                }
            }
        }
        .listStyle(.plain)
    }

    private func summary(files: Int) -> String {
        let uses = locations.count == 1 ? "1 line uses" : "\(locations.count) lines use"
        let place = files == 1 ? "1 file" : "\(files) files"
        let found = "\(uses) “\(name)” in \(place)."
        return isTruncated ? found + " The search stopped early, so there may be more uses." : found
    }
}

/// The code around one line of a file, with that line marked.
private struct CodeSnippet: View {
    let file: CodeFile
    /// The zero-based line to mark.
    let line: Int

    /// How many lines show before and after the marked line.
    private static let linesBefore = 2
    private static let linesAfter = 60

    var body: some View {
        // A new head commit can arrive after the search that found this line, so the file can have
        // fewer lines than the search saw.
        let end = min(line + Self.linesAfter + 1, file.lines.count)
        let shown = file.lines[min(max(line - Self.linesBefore, 0), end)..<end]
        let digits = String((shown.last?.id ?? 0) + 1).count
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { CodeLineRow(line: $0, digits: digits, isMarked: $0.id == line) }
            }
            .padding(.vertical, DiffMetrics.hunkPadding)
        }
    }
}
#endif
