import DiffKit
import Foundation
import GitHubKit
import Network
import Observation
import os
import RepoKit
import StateKit
import SwiftUI
import SyntaxKit

/// Whether a comment counts as new: somebody else wrote it after the user's last visit.
///
/// - Parameters:
///   - lastVisit: When the user last opened the pull request's files. Nil on a first visit,
///     when no comment is new.
///   - viewer: The signed-in user's login. The user's own comments are never new.
func isNew(_ comment: Comment, since lastVisit: Date?, viewer: String?) -> Bool {
    guard let lastVisit, comment.createdAt > lastVisit else { return false }
    return comment.author?.login != viewer
}

extension ReviewLayout {
    /// The comments of the threads that a file's diff shows. A thread that GitHub marks as
    /// outdated has no line in the diff, so its comments are left out.
    func comments(in file: FileDiff.ID) -> [Comment] {
        (lines[file] ?? [:]).values.flatMap { $0.threads.flatMap(\.comments) }
    }

    /// The lines of a file that have a thread with a comment for which `isNew` returns true.
    func lines(in file: FileDiff.ID, withCommentWhere isNew: (Comment) -> Bool) -> Set<DiffLine.Numbers> {
        Set((lines[file] ?? [:]).filter { $0.value.threads.contains { $0.comments.contains(where: isNew) } }.keys)
    }
}

/// A file's name and its directory, as the iOS file list shows them. The directory is nil for
/// a file at the repository's root.
func nameAndDirectory(of path: String) -> (name: String, directory: String?) {
    guard let slash = path.lastIndex(of: "/") else { return (path, nil) }
    return (String(path[path.index(after: slash)...]), String(path[..<slash]))
}

/// Builds a tree from the lines of each changed file's new version that a diff shows. Go to
/// Definition can search the tree before the app has the repository's files. Each line is at
/// its own line number, and the lines that the diff leaves out are empty. The tree omits
/// deleted files and binary files.
func shownLinesTree(of files: [FileDiff]) -> MemoryTree {
    var texts: [String: String] = [:]
    for file in files {
        guard let path = file.newPath else { continue }
        var lines: [String] = []
        for line in file.hunks.flatMap(\.lines) {
            guard let number = line.newNumber, number > lines.count else { continue }
            lines += Array(repeating: "", count: number - 1 - lines.count)
            lines.append(line.text)
        }
        if !lines.isEmpty { texts[path] = lines.joined(separator: "\n") }
    }
    return MemoryTree(files: texts, isPartial: true)
}

/// Builds the tree that Go to Definition searches before the app has the repository's files.
/// The tree has the whole text of each file in `shown`, read from `tree`. For a file that
/// `tree` can't read, it has only the lines that the diff shows.
@MainActor
func changedFilesTree(shown: MemoryTree, readingFrom tree: any SourceTree) async -> MemoryTree {
    var files = shown.files
    // Without the archive, each read is a request to GitHub.
    await forEachConcurrently(Array(files.keys), limit: 8) { path in
        try? await tree.readFile(path)
    } receive: { path, text in
        if let text { files[path] = text }
    }
    return MemoryTree(files: files, isPartial: true)
}

/// An identifier that the diff marks: the one whose definition is shown, or the one that
/// "Show in Diff" scrolled to.
struct SymbolMark: Equatable {
    let file: FileDiff.ID
    let line: DiffLine.Numbers
    /// The half of a split row that has the mark. Both halves of a split row can show `line`.
    let side: DiffKit.DiffSide
    /// UTF-16 offsets in the line's text.
    let range: Range<Int>
}

#if os(iOS)
private let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "archive")

/// A file that the app shows whole, as it is at a pull request's head commit.
public struct OpenedFile: Hashable, Sendable {
    /// The file's path, relative to the repository's root.
    let path: String
    /// The zero-based line that the page scrolls to and marks.
    let line: Int
}

/// Whether the app has the files that Go to Definition searches, which are the repository's
/// files at a pull request's head commit.
public enum ArchiveStatus: Equatable, Sendable {
    /// The app is waiting for a network that allows the download.
    case waiting(ArchiveDownloadDecision.Reason)
    /// The archive is downloading or unpacking.
    case inProgress(ArchiveProgress)
    case ready
    /// The download or the unpacking failed. The string is the error's message.
    case failed(String)
}

/// The changed files of one pull request in the iOS app: the diff's model, where the diff is
/// scrolled to, the pages and sheets over it, and the repository's files at the head commit.
/// Go to Definition searches those files, and the diff reads hidden lines, Markdown files, and
/// whole files from them.
@Observable @MainActor
public final class ChangedFiles {
    /// The pull request that the files belong to.
    public let pullRequest: ItemKey
    /// The files open on whole-file pages, in the order that the user opened them. The first page is over
    /// the diff, and each later page is over the previous page. Empty when no whole file is open.
    private(set) var openedFiles: [OpenedFile] = []
    /// Whether the sheet that lists the files shows over the diff.
    public var showsFileList = false
    /// Whether the app has the repository's files at the head commit.
    public private(set) var archive = ArchiveStatus.waiting(.offline)
    #if DEBUG
    /// Diff text to show in place of a load from GitHub. The app's demo mode sets it before
    /// `run()`, because GitHub rejects the demo users' tokens.
    @ObservationIgnored public var inventedDiff: String?
    /// Files that stand in for the repository's archive, by path. `inventedDiff` must be set
    /// too. When this is nil, a lookup searches only the invented diff's lines.
    @ObservationIgnored public var inventedFiles: [String: String]?
    /// Progress that the model shows as if the archive were downloading or unpacking. `inventedDiff` must be set too.
    @ObservationIgnored public var inventedProgress: ArchiveProgress?
    /// The path of the file that the demo scrolls to once the invented diff shows. `inventedLookup`
    /// and `inventedView` also apply to this file.
    @ObservationIgnored public var inventedFile: String?
    /// An identifier of the invented file's diff to look up once the invented diff shows, and
    /// whether to list its references instead of its definition.
    @ObservationIgnored public var inventedLookup: (name: String, references: Bool)?
    /// Pending comments to add once the invented diff shows, for the app's demo mode. Each one
    /// is a new thread on a line of the head version of the file at `path`.
    @ObservationIgnored public var inventedDrafts: [(path: String, line: Int, body: String)] = []
    /// The page that the demo opens over the diff, once the invented diff shows.
    @ObservationIgnored public var inventedView: InventedView?

    public enum InventedView {
        /// The whole file, at its first change.
        case wholeFile
        /// The rendered diff of a Markdown file.
        case rendered
    }
    #endif

    let model: DiffModel
    /// The row at the top of the diff when the user last scrolled it. A diff that is shown again,
    /// such as after the user unfolds the phone, starts there.
    @ObservationIgnored var topRow: RowID?
    /// The `serial` of the last scroll request that the diff has followed.
    @ObservationIgnored var followedRequest = 0
    /// The heights of the review cards on the diff and on the whole-file pages.
    @ObservationIgnored let cardHeights = CardHeights()
    /// The identifier that the diff marks.
    private(set) var mark: SymbolMark?

    @ObservationIgnored private let store: GitHubStore
    /// When the user last opened this pull request's files. A comment that somebody else added
    /// later is marked as new. Nil on a first visit.
    @ObservationIgnored public var lastVisit: Date?
    @ObservationIgnored private let archives: ArchiveCache
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let repository: RepoID
    /// The pull request's head commit. The archive has this commit's files.
    @ObservationIgnored private var head: String
    @ObservationIgnored private var network: NetworkConditions?
    /// Whether the user asked to search the whole repository. A search then waits for the download.
    private(set) var wantsWholeRepository = false

    /// - Parameters:
    ///   - store: The app's store. The model reads the pull request's viewed files and
    ///     review threads from it.
    ///   - lastVisit: The first value of `lastVisit`.
    ///   - archives: The app's cache of unpacked repository archives.
    ///   - defaults: Stores the setting that allows a download over cellular data.
    ///   - draftsRoot: The directory that contains the `drafts` directory, where the review's
    ///     pending comments are saved.
    public init(
        pullRequest: PullRequest, store: GitHubStore, lastVisit: Date?, archives: ArchiveCache, defaults: UserDefaults = .standard,
        draftsRoot: URL = Drafts.defaultRoot
    ) {
        self.pullRequest = pullRequest.key
        self.store = store
        self.lastVisit = lastVisit
        self.archives = archives
        self.defaults = defaults
        repository = RepoID(owner: pullRequest.repository.owner, name: pullRequest.repository.name)
        head = pullRequest.headOID
        // `RepoCache` is an empty type on iOS, so the model reads files through `headTree`.
        model = DiffModel(
            source: .pullRequest(pullRequest), store: store, client: store.client, repoCache: RepoCache(), draftsRoot: draftsRoot
        )
        model.listKeepsPlace = true
        model.headTree = { [weak self] commit in self?.files(at: commit) }
        model.definitions.tree = { [weak self] in
            guard let self else { throw DefinitionError.noSourceTree }
            return try await searchTree()
        }
    }

    /// Loads the diff, then reloads it when the pull request's head commit changes. At the
    /// same time, it downloads the archive of each head commit when the network allows it. It runs
    /// until its task is cancelled.
    public func run() async {
        #if DEBUG
        if let inventedDiff {
            archive = inventedProgress.map(ArchiveStatus.inProgress) ?? (inventedFiles == nil ? .waiting(.cellular) : .ready)
            await model.showInvented(text: inventedDiff)
            if let file = model.files.first(where: { $0.diff.path == inventedFile }) { showInvented(file) }
            return addInventedDrafts()
        }
        #endif
        async let diff: Void = model.run()
        await followArchive()
        await diff
    }

    /// Downloads the archive of each head commit while the pull request's page is open, before the
    /// user opens the files. It downloads only when the repository's `downloadsArchiveEarly` is true
    /// and the network allows a download. It runs until its task is cancelled. `run()` may download
    /// the same commit at the same time, and the cache then runs one download for both.
    public func followArchiveEarly() async {
        #if DEBUG
        if inventedDiff != nil { return }
        #endif
        // shortcut: this reads the repository from the store once. If the page opens before the store
        // has loaded the repository, the download starts when the files open. Observe the store
        // instead if that happens often.
        guard store.repositories[pullRequest.repository]?.value.downloadsArchiveEarly == true else { return }
        await followArchive()
    }

    /// True once the diff has loaded and the files show.
    public var hasLoaded: Bool { model.phase == .loaded }

    /// Closes every page and sheet over the diff. Call it when the user opens the files. Otherwise,
    /// the pages and sheets that were open when the user left the files show again.
    public func closePages() {
        showsDefinition = false
        showsFileList = false
        openedFiles = []
        renderedFile = nil
        review?.focusedLine = nil
    }

    /// Scrolls the diff to the file, line, or review comment that a link points to. If the diff
    /// hasn't loaded, it scrolls after the load.
    /// For a review comment on a line of the diff, it scrolls to the comment's thread, and expands a
    /// resolved thread.
    public func show(_ target: DeepLink.PullRequestTarget) {
        model.pendingTarget = target
    }

    /// Whether somebody else added `comment` since the user's last visit.
    public func isNew(_ comment: Comment) -> Bool {
        DiffUI.isNew(comment, since: lastVisit, viewer: store.viewer)
    }

    /// The Markdown file whose rendered diff shows, on a page over the diff. Nil when none does.
    var renderedFile: FileModel? {
        get { model.files.first { $0.showsRendered } }
        set {
            if let renderedFile, renderedFile !== newValue { model.setRendered(false, for: renderedFile) }
            // The rendered page shows the focused line's comments in a sheet. Clear the focus, so the page opens
            // without the sheet.
            review?.focusedLine = nil
            if let newValue { model.setRendered(true, for: newValue) }
        }
    }

    /// Scrolls the diff to a file, and expands the file when it is collapsed.
    func jump(to file: FileModel) {
        file.isCollapsed = false
        model.scroll.scroll(to: file.id)
    }

    #if DEBUG
    /// Shows `inventedLookup` or `inventedView` for a file. Without either, it scrolls to the
    /// middle of the file, so the file's header is stuck to the top.
    private func showInvented(_ file: FileModel) {
        jump(to: file)
        if let inventedLookup {
            let lines = file.rows.map { $0.cells.last?.line }
            guard let index = lines.firstIndex(where: { $0?.text.contains(inventedLookup.name) == true }), let line = lines[index] else { return }
            mark = mark(of: inventedLookup.name, on: line, in: file)
            // The marked line shows above the sheet, as it does after a tap.
            model.scroll.scroll(to: file.rows[max(index - 3, 0)].id)
            model.definitions.lookUp(
                inventedLookup.references ? .references : .definition, name: inventedLookup.name, from: file.diff.path,
                at: mark.flatMap(position)
            )
        } else {
            switch inventedView {
            case .wholeFile: openFile(of: file)
            case .rendered: renderedFile = file
            case nil: model.scroll.scroll(to: file.rows[file.rows.count / 2].id)
            }
        }
    }
    #endif

    // MARK: Go to Definition

    /// Whether the definition sheet shows. Setting it to false closes the sheet, clears its
    /// pages, and removes the diff's mark.
    var showsDefinition: Bool {
        get { model.definitions.isOpen }
        set {
            // After "Show in Diff", SwiftUI sets this to false when it dismisses the sheet. The
            // model is already closed by then, and the mark stays.
            guard !newValue, model.definitions.isOpen else { return }
            model.definitions.reset()
            mark = nil
        }
    }

    /// Looks up the definition of an identifier that the user tapped in the diff, and marks the identifier.
    ///
    /// - Parameter side: The side that the user tapped. The old side's lines are in the file's old version.
    func lookUp(_ identifier: Identifier, on line: DiffLine.Numbers, side: DiffKit.DiffSide, of file: FileDiff) {
        let mark = SymbolMark(file: file.id, line: line, side: side, range: identifier.range)
        self.mark = mark
        model.definitions.lookUp(name: identifier.name, from: file.path, at: position(of: mark))
    }

    /// Returns where a marked identifier is in its file.
    private func position(of mark: SymbolMark) -> IdentifierPosition? {
        guard let file = model.files.first(where: { $0.id == mark.file }) else { return nil }
        return IdentifierPosition(on: mark.line, side: mark.side, column: mark.range.lowerBound, of: file.diff)
    }

    /// Looks up the definition of an identifier that the user tapped on the whole-file page of `path`.
    ///
    /// - Parameter line: The zero-based line that the identifier is on.
    func lookUp(_ identifier: Identifier, onLine line: Int, of path: String) {
        mark = nil
        model.definitions.lookUp(
            name: identifier.name, from: path, at: IdentifierPosition(line: line, column: identifier.range.lowerBound)
        )
    }

    /// Downloads the repository's archive, whatever the network, and runs the sheet's search
    /// again over the whole repository.
    func searchWholeRepository() {
        wantsWholeRepository = true
        model.definitions.searchAgain()
    }

    /// Closes the definition sheet and every whole-file page, scrolls the diff to a line, and marks
    /// `name` on the line. Expands the line's file if the file is collapsed.
    ///
    /// - Parameter row: The ID that the line's row has in the unified layout.
    func showInDiff(_ row: RowID, name: String) {
        guard case .line(let numbers) = row.item, let file = model.files.first(where: { $0.id == row.file }) else { return }
        // The app holds back a large file's rows until the user asks for them. Load them now.
        if file.rows.firstIndex(showing: row) == nil { model.showLargeDiff(file) }
        guard let index = file.rows.firstIndex(showing: row),
              let line = file.rows[index].cells.first(where: { $0.line.numbers == numbers })?.line
        else { return }
        mark = mark(of: name, on: line, in: file)
        model.reveal(row)
        model.definitions.reset()
        openedFiles = []
    }

    /// Closes the definition sheet and every whole-file page, and scrolls the diff to the first card on a
    /// deleted line of `file`.
    func showDeletedLineCards(of file: FileDiff) {
        guard let card = review?.layout.cardsOnDeletedLines(of: file).first else { return }
        model.reveal(RowID(file: file.id, item: card.id))
        model.definitions.reset()
        openedFiles = []
    }

    /// Returns the mark for `name` on a line of `file`. It marks the first identifier with that
    /// name. Parsing a line on its own can miss an identifier, so the fallback is the first
    /// occurrence of the name in the line's text.
    private func mark(of name: String, on line: DiffLine, in file: FileModel) -> SymbolMark? {
        func mark(_ range: Range<Int>) -> SymbolMark {
            SymbolMark(file: file.id, line: line.numbers, side: line.numbers.side, range: range)
        }
        let identifiers = Syntax.identifiers(in: line.text, language: Language(path: file.diff.path)).lines.first ?? []
        if let identifier = identifiers.first(where: { $0.name == name }) { return mark(identifier.range) }
        let range = (line.text as NSString).range(of: name)
        return range.location == NSNotFound ? nil : mark(range.location..<NSMaxRange(range))
    }

    // MARK: File contents

    /// Returns the pull request's files at a commit. The diff reads a file's hidden lines, a
    /// Markdown file's text, and a whole file from them. The tree reads a file from the
    /// commit's archive when the app has it, and otherwise from GitHub, one file at a time.
    private func files(at commit: String) -> any SourceTree {
        #if DEBUG
        // GitHub rejects the demo users' tokens, so the invented files are all that a demo can read.
        if inventedDiff != nil { return MemoryTree(files: inventedFiles ?? [:]) }
        #endif
        let (archives, repository, client, reference) = (archives, repository, store.client, pullRequest.repository)
        return RemoteCommitTree(
            archive: { archives.tree(repo: repository, oid: commit) },
            fetch: { try await client.fileText(repository: reference, path: $0, commit: commit) }
        )
    }

    /// Pushes a whole-file page that shows a file at the head commit. The page goes over the diff and
    /// any whole-file pages that are already open. Closes the definition sheet.
    ///
    /// - Parameter line: The zero-based line that the page scrolls to and marks.
    func openFile(_ path: String, line: Int) {
        openedFiles.append(OpenedFile(path: path, line: line))
        showsDefinition = false
    }

    /// Returns a binding to the file at `depth` in the stack of whole-file pages, where 0 is the page
    /// over the diff. SwiftUI sets the binding to nil when the user goes back from that page. The setter
    /// then removes that page and any pages above it, and closes the definition sheet.
    func openedFile(at depth: Int) -> Binding<OpenedFile?> {
        Binding { [self] in
            openedFiles.indices.contains(depth) ? openedFiles[depth] : nil
        } set: { [self] file in
            guard file == nil, openedFiles.count > depth else { return }
            openedFiles = Array(openedFiles.prefix(depth))
            showsDefinition = false
        }
    }

    /// Shows the whole of a changed file at its first change, as the Mac does. A deleted
    /// file has no version at the head commit, so nothing opens.
    func openFile(of file: FileModel) {
        if let path = file.diff.newPath { openFile(path, line: (file.diff.firstChangedLine ?? 1) - 1) }
    }

    /// Reads a file at the head commit and highlights it.
    func content(of path: String) async throws -> CodeFile {
        guard let tree = try await model.sourceTree() else { throw DefinitionError.noSourceTree }
        return try await Task.detached { CodeFile(source: try await tree.readFile(path), path: path) }.value
    }

    /// Chooses the tree that a lookup searches: the repository's archive when the app has it,
    /// and otherwise the changed files, which it fetches from GitHub. While a download that the
    /// user asked for is running, a lookup waits for the archive.
    private func searchTree() async throws -> any SourceTree {
        let shown = shownLinesTree(of: model.files.map(\.diff))
        #if DEBUG
        if let inventedFiles { return MemoryTree(files: shown.files.merging(inventedFiles) { _, invented in invented }) }
        #endif
        if wantsWholeRepository {
            // A request for the whole repository applies to one search. If the download failed, or a
            // new head commit's download has to wait for Wi-Fi, the next lookup searches the changed
            // files and offers the download again.
            defer { wantsWholeRepository = false }
            let asked = head
            do {
                return try await wholeRepository()
            } catch where asked != head && !Task.isCancelled {
                // A new head commit stopped the download, so the search waits for the new commit's files.
                return try await searchTree()
            }
        }
        if let tree = archives.tree(repo: repository, oid: head) { return tree }
        // The user may have allowed cellular downloads since the network last changed.
        downloadIfAllowed()
        guard let tree = try? await model.sourceTree() else { return shown }
        return await changedFilesTree(shown: shown, readingFrom: tree)
    }

    // MARK: Archive

    /// Starts the download when the network changes and when the pull request gets a new head
    /// commit, and stops the downloads of the pull request's earlier head commits.
    private func followArchive() async {
        async let network: Void = followNetwork()
        let (store, key) = (store, pullRequest)
        for await head in Observations({ @MainActor in store.revisions[key]?.value.headOID }) {
            guard let head else { continue }
            let isNew = head != self.head
            // Set `head` before the cancellation, so a download that stops here doesn't show as failed.
            self.head = head
            // Call `cancelDownloads` even when `head` hasn't changed. A download continues after the
            // user leaves the files, so an earlier commit's download may still be running.
            await archives.cancelDownloads(repo: repository, pullRequestNumber: key.number, except: head)
            guard isNew else { continue }
            archive = .waiting(.offline)
            downloadIfAllowed()
        }
        await network
    }

    private func followNetwork() async {
        // The monitor reports the current network first, then each change.
        for await path in NWPathMonitor() {
            network = NetworkConditions(
                isOnline: path.status == .satisfied, isExpensive: path.isExpensive, isConstrained: path.isConstrained
            )
            downloadIfAllowed()
        }
    }

    /// Downloads the head commit's archive when the network and the user's setting allow it.
    private func downloadIfAllowed() {
        guard archives.tree(repo: repository, oid: head) == nil else { return archive = .ready }
        #if DEBUG
        // A simulator is on the Mac's network, so this switch stands in for cellular data.
        if ProcessInfo.processInfo.environment["HERMES_ARCHIVE"] == "wait" { return archive = .waiting(.cellular) }
        #endif
        guard let network else { return }
        let allowsCellular = defaults.bool(forKey: ArchiveSettings.allowsCellularKey)
        switch ArchiveDownloadDecision(network: network, allowsCellular: allowsCellular) {
        case .download:
            Task { _ = try? await wholeRepository() }
        case .wait(let reason):
            if case .inProgress = archive { break }
            archive = .waiting(reason)
        }
    }

    /// Returns the repository's files at the head commit. It downloads and unpacks them first
    /// unless the cache has them.
    private func wholeRepository() async throws -> DirectoryTree {
        let head = head
        if let tree = archives.tree(repo: repository, oid: head) {
            archive = .ready
            return tree
        }
        archive = .inProgress(archives.progress(repo: repository, oid: head) ?? .downloading(bytes: 0, total: nil))
        // The cache may already be running this download for an earlier call, so this task polls
        // the cache for the download's progress.
        let progress = Task {
            while (try? await Task.sleep(for: .milliseconds(200))) != nil {
                if head == self.head, let progress = archives.progress(repo: repository, oid: head) { archive = .inProgress(progress) }
            }
        }
        defer { progress.cancel() }
        do {
            let tree = try await archives.ensureCommit(repo: repository, pullRequestNumber: pullRequest.number, oid: head)
            if head == self.head { archive = .ready }
            return tree
        } catch {
            // A new head commit cancels the old commit's download. Don't report that cancellation as a failure.
            if head == self.head {
                log.error("couldn't get the archive of \(self.repository, privacy: .public) at \(head, privacy: .public): \(error, privacy: .public)")
                archive = .failed(DiffLoader.message(for: error))
            }
            throw error
        }
    }
}
#endif
