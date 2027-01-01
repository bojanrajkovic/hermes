import DiffKit
import Foundation
import GitHubKit
import Observation
import RepoKit
import StateKit

/// One file of the diff and its view state.
///
/// The object lives as long as the file stays in the diff. A reload that
/// leaves the file's diff alone keeps `isCollapsed` and `isViewed`.
@Observable @MainActor
final class FileModel: Identifiable {
    nonisolated let id: FileDiff.ID
    private(set) var diff: FileDiff
    /// What the list shows for this file. Rebuilt whenever an input changes.
    private(set) var rows: [DiffRow] = []
    var isCollapsed = false
    private(set) var isViewed = false
    /// Whether the unchanged lines around the hunks are known, so the expanders work.
    private(set) var hasRegions = false
    /// Whether syntax colors and intraline emphasis have been applied.
    private(set) var isStyled = false

    var layout: DiffLayout {
        didSet { if layout != oldValue { rebuildRows() } }
    }

    /// The old and new text of a Markdown file, for its rendered diff.
    enum Markdown: Equatable {
        case loading
        case loaded(old: String, new: String)
        case failed(String)
    }

    /// Whether a Markdown file shows its rendered diff in place of its lines. On iOS, the
    /// rendered diff is a page over the lines.
    var showsRendered = false
    var markdown: Markdown?

    /// Whether the rendered diff is shown and its text is not loaded or loading.
    /// A failed load counts, so the next attempt can replace the error.
    var needsMarkdown: Bool {
        guard showsRendered else { return false }
        if case .failed = markdown { return true }
        return markdown == nil
    }

    var isMarkdown: Bool {
        ["md", "markdown"].contains(diff.path.split(separator: ".").last?.lowercased() ?? "") && diff.isText
    }

    @ObservationIgnored private var expansion = FileExpansion()
    @ObservationIgnored private var styled: [DiffLine.Numbers: AttributedString] = [:]
    @ObservationIgnored private var showsLargeDiff = false
    /// Whether `DiffModel.loadContents(of:)` is running for the file.
    @ObservationIgnored fileprivate var isLoadingContents = false

    init(diff: FileDiff, layout: DiffLayout) {
        id = diff.id
        self.diff = diff
        self.layout = layout
        rebuildRows()
    }

    /// Whether the diff is long enough to wait behind the "Load diff" button.
    var isHeldBack: Bool {
        !showsLargeDiff && diff.hunks.reduce(0) { $0 + $1.lines.count } > largeFileLineLimit
    }

    /// Whether the file has unchanged lines that could be read from the source tree.
    var wantsRegions: Bool {
        guard !hasRegions, diff.isText, diff.newPath != nil else { return false }
        if case .added = diff.change { return false }
        return true
    }

    /// The widest line number the gutter has to fit, in digits. At least 3,
    /// so most files share one gutter width.
    var gutterDigits: Int {
        let last = diff.hunks.last.map { max($0.oldStart + $0.oldCount, $0.newStart + $0.newCount) } ?? 0
        return max(3, String(max(last, lastRevealedLine)).count)
    }

    @ObservationIgnored private var lastRevealedLine = 0

    /// Marked viewed on GitHub while the user was reading it or commenting on
    /// it. It collapses once they move on.
    private(set) var collapsesWhenLeft = false

    func setViewed(_ viewed: Bool) {
        isViewed = viewed
        isCollapsed = viewed
        collapsesWhenLeft = false
    }

    /// Ticks the file's checkbox and leaves it open until the user moves on.
    func setViewedKeepingOpen() {
        isViewed = true
        collapsesWhenLeft = true
    }

    /// Replaces the file's diff after a reload. Styling and expansion start over,
    /// and the file opens unviewed, because it has changes the user has not read.
    func replace(_ diff: FileDiff) {
        self.diff = diff
        isViewed = false
        isCollapsed = false
        collapsesWhenLeft = false
        expansion = FileExpansion()
        styled = [:]
        hasRegions = false
        isStyled = false
        lastRevealedLine = 0
        markdown = nil
        rebuildRows()
    }

    func showLargeDiff() {
        showsLargeDiff = true
        rebuildRows()
    }

    /// Stores styled text computed for `diff`. Ignored when the file has changed since.
    func apply(styled: [DiffLine.Numbers: AttributedString], for diff: FileDiff, isHunkText: Bool = true) {
        guard diff == self.diff else { return }
        self.styled.merge(styled) { _, new in new }
        if isHunkText { isStyled = true }
        rebuildRows()
    }

    func apply(regions: [HiddenRegion], for diff: FileDiff) {
        guard diff == self.diff, !hasRegions else { return }
        expansion = FileExpansion(regions: regions)
        hasRegions = true
        lastRevealedLine = regions.last?.lines.last?.newNumber ?? 0
        rebuildRows()
    }

    /// Reveals hidden lines of a region. The lines show at once as plain
    /// text and get their syntax colors a moment later.
    func expand(region: Int, _ amount: Expansion) {
        let revealed = expansion.expand(region: region, amount)
        guard !revealed.isEmpty else { return }
        rebuildRows()
        // Lines styled from the whole file already have their colors.
        guard revealed.contains(where: { styled[$0.numbers] == nil }) else { return }
        let diff = diff
        Task {
            let styled = await Task.detached { LineStyler.style(context: revealed, path: diff.path) }.value
            apply(styled: styled, for: diff, isHunkText: false)
        }
    }

    private func rebuildRows() {
        rows = diffRows(file: diff, expansion: expansion, layout: layout, showsLargeDiff: showsLargeDiff) { [styled] line in
            styled[line.numbers] ?? LineStyler.plain(line)
        }
    }
}

/// Where the diff list is scrolled to. Kept apart from ``DiffModel`` so that
/// scrolling only re-evaluates the views that show the current file.
@Observable @MainActor
final class DiffScrollState {
    struct Request: Equatable {
        /// Where in the list the row goes.
        enum Anchor {
            /// At the top, below the file's pinned header.
            case top
            /// In the middle, for a line the user asked to see with the code around it.
            case center
        }

        let row: RowID
        let anchor: Anchor
        /// The name the user came for, when the row was revealed for one. The list marks it on the line.
        let symbol: String?
        /// Makes two requests for the same row distinct.
        let serial: Int
    }

    /// The file at the top of the list.
    private(set) var currentFile: FileDiff.ID?
    /// The row to bring to the top next. The list scrolls when this changes.
    private(set) var request: Request?
    /// The rows on screen, in no particular order. Not observed: it changes on every scrolled row.
    @ObservationIgnored private(set) var visible: [RowID] = []

    /// Whether `currentFile` was asked for by `scroll(to:)` and has been on screen since.
    @ObservationIgnored private var isRequested = false

    func scroll(to row: RowID, anchor: Request.Anchor = .top, symbol: String? = nil) {
        request = Request(row: row, anchor: anchor, symbol: symbol, serial: (request?.serial ?? 0) + 1)
        if currentFile != row.file { currentFile = row.file }
        isRequested = true
    }

    func scroll(to file: FileDiff.ID) {
        scroll(to: RowID(file: file, item: .header))
    }

    /// Records the rows on screen. `currentFile` becomes the first of their files in `order`.
    ///
    /// A file that `scroll(to:)` asked for stays current while any of its rows
    /// is on screen. The list cannot bring a short file near the end to the
    /// top, so the first file on screen would be an earlier one.
    ///
    /// This runs for every row that scrolls in or out, so it looks a file up
    /// only when the file differs from the row before.
    func setVisible(_ rows: [RowID], order: [FileDiff.ID: Int]) {
        visible = rows
        if isRequested {
            if rows.contains(where: { $0.file == currentFile }) { return }
            isRequested = false
        }
        var top: (file: FileDiff.ID, index: Int)?
        var previous: FileDiff.ID?
        for row in rows where row.file != previous {
            previous = row.file
            if let index = order[row.file], index < top?.index ?? .max { top = (row.file, index) }
        }
        if let top, top.file != currentFile { currentFile = top.file }
    }
}

/// Loads one ``DiffSource`` and keeps it current.
@Observable @MainActor
final class DiffModel {
    enum Phase: Equatable {
        case loading
        case failed(String)
        case loaded
    }

    let source: DiffSource
    private(set) var phase = Phase.loading
    /// The changed files in diff order.
    private(set) var files: [FileModel] = []
    /// When a reload last changed what is shown. `nil` until then.
    private(set) var updatedAt: Date?
    /// Why the last reload failed while older content stays on screen.
    private(set) var refreshError: String?
    /// Why GitHub refused the last viewed mark. Cleared after a few seconds,
    /// because the mark was already put back.
    private(set) var viewedError: String?
    let scroll = DiffScrollState()
    /// Review comments. `nil` for local sources, which are read-only.
    let review: ReviewModel?
    /// The definition pane docked under the list.
    let definitions: DefinitionModel
    /// The definition popover over a clicked identifier. It reads the same source tree as the pane.
    let peek: DefinitionModel
    /// The find bar over the list.
    let find = DiffFind()
    /// A "+" was clicked in a rendered Markdown file of a source that takes no comments.
    var isReadOnlyNoticeShown = false

    var layout: DiffLayout {
        didSet {
            guard layout != oldValue else { return }
            // The layouts differ in height, so hold on to the rows on screen.
            let anchors = visibleLineRows()
            files.forEach { $0.layout = layout }
            restoreScroll(to: anchors)
        }
    }

    @ObservationIgnored private let client: GitHubClient
    /// Where a pull request's revision, viewed files, and threads live.
    @ObservationIgnored private let store: GitHubStore
    @ObservationIgnored private let repoCache: RepoCache
    @ObservationIgnored private var loadedText: String?
    @ObservationIgnored private var diff = Diff(parsing: "")
    @ObservationIgnored private var head: String?
    /// How many reloads in a row returned the old diff for a new head.
    @ObservationIgnored private var staleFetches = 0
    @ObservationIgnored private var tree: (any SourceTree)?
    @ObservationIgnored private var treeHead: String?
    /// Returns the files of a pull request at a head commit, in place of the repository cache.
    /// The iOS app sets this closure, because the app can't clone a repository. When the closure
    /// is set, the model reads and highlights only the files in `nearFiles`. Otherwise it reads
    /// and highlights every file after a load.
    @ObservationIgnored var headTree: (@MainActor (String) -> (any SourceTree)?)?
    /// The files on the screen or within a screen's height of it, without the collapsed ones. The
    /// iOS list sets it when a scroll settles. The model then loads the files' colors and hidden lines.
    @ObservationIgnored var nearFiles: [FileDiff.ID] = [] {
        didSet { loadNearFiles() }
    }
    /// Whether the list keeps the rows on screen in place by itself when the rows above them
    /// change. The iOS list does. The model then asks the list to scroll only when the user goes
    /// to a file or a row.
    @ObservationIgnored var listKeepsPlace = false
    /// Whether the source tree could not be read after the last load, so the next reload tries again.
    @ObservationIgnored private var treeFailed = false
    @ObservationIgnored private var fileOrder: [FileDiff.ID: Int] = [:]
    @ObservationIgnored private var viewedErrorExpiry: Task<Void, Never>?
    /// Highlighting and file reads that follow a load. Tests await it.
    @ObservationIgnored private(set) var background: Task<Void, Never>?

    /// - Parameter store: The app's store. Nil makes one of the model's own, for local sources and tests.
    init(
        source: DiffSource, store: GitHubStore? = nil, client: GitHubClient, repoCache: RepoCache, layout: DiffLayout = .unified,
        draftsRoot: URL = Drafts.defaultRoot
    ) {
        let store = store ?? GitHubStore(client: client)
        self.source = source
        self.store = store
        self.client = client
        self.repoCache = repoCache
        self.layout = layout
        if case .pullRequest(let pullRequest) = source {
            review = ReviewModel(pullRequest: pullRequest, store: store, draftsRoot: draftsRoot)
        } else {
            review = nil
        }
        #if os(macOS)
        let fetchStatus = review == nil ? "Reading the files…" : "Fetching the commit from GitHub…"
        #else
        // On iOS, a lookup shows this status while the app downloads the archive that the user
        // asked for, and while it fetches the changed files when it has no archive.
        let fetchStatus = "Loading the files from GitHub…"
        #endif
        definitions = DefinitionModel(fetchStatus: fetchStatus)
        peek = DefinitionModel(fetchStatus: fetchStatus)
        let tree: @MainActor () async throws -> any SourceTree = { [weak self] in
            guard let tree = try await self?.sourceTree() else { throw DefinitionError.noSourceTree }
            return tree
        }
        definitions.tree = tree
        peek.tree = tree
        review?.reloadDiff = { [weak self] in await self?.reload() }
    }

    var additions: Int { files.reduce(0) { $0 + $1.diff.additions } }
    var deletions: Int { files.reduce(0) { $0 + $1.diff.deletions } }
    var viewedCount: Int { files.count { $0.isViewed } }

    /// The one warning the summary bar shows. A failed reload comes first,
    /// because it means the diff on screen may be out of date.
    var warning: (title: String, detail: String)? {
        if let refreshError { return ("Couldn't refresh", refreshError) }
        if let viewedError { return ("Couldn't mark as viewed", viewedError) }
        return nil
    }

    /// The file at the top of the list.
    var currentFile: FileModel? {
        files.first { $0.id == scroll.currentFile } ?? files.first
    }

    // MARK: Loading

    /// Loads the diff, then reloads it as the source changes: a pull request
    /// follows the store's revision, which the store polls while the pull request
    /// is on screen, a working tree is watched for file changes, and a local
    /// branch for commits. Runs until its task is cancelled.
    ///
    /// A screen calls this each time it appears. If a pull request's diff is already loaded, this
    /// reloads the diff only when the head commit has changed.
    func run() async {
        switch source {
        case .pullRequest(let pullRequest):
            if phase != .loaded { await reload() }
            let key = pullRequest.key
            await withTaskGroup(of: Void.self) { group in
                if let review {
                    group.addTask { [weak self] in await review.followThreads { self?.goToPendingTarget() } }
                }
                group.addTask { [weak self, store] in
                    for await revision in Observations({ @MainActor in store.revisions[key]?.value }) {
                        await self?.follow(revision)
                    }
                }
            }
        #if os(macOS)
        case .workingTree(let directory, _):
            await reload()
            for await _ in WorkingTree(directory: directory).changes() { await reload() }
        case .localBranch(let checkout, _):
            await reload()
            // Branch refs are shared by all of the checkout's worktrees, so watching its main one sees every commit.
            for await _ in WorkingTree(directory: checkout.directory).changes() { await reload() }
        #endif
        }
    }

    /// Reloads the diff for a new head commit, and otherwise makes the viewed marks match GitHub's.
    private func follow(_ revision: PullRequestRevision?) async {
        guard let revision else { return }
        if revision.headOID != head || treeFailed { return await reload() }
        applyViewed(revision.viewedPaths)
    }

    /// Fetches the diff and updates the files in place. Content already on
    /// screen stays there while this runs, and when it fails.
    func reload() async {
        if case .failed = phase { phase = .loading }
        let started = Date.now
        do {
            let fetched = try await DiffLoader.fetch(source, client: client, repoCache: repoCache)
            // The first load gives the store its revision. After that only the store's poll writes
            // it: each write wakes `follow(_:)`, and a reload that wrote would retry a stale diff at once.
            if case .pullRequest(let pullRequest) = source, store.revisions[pullRequest.key] == nil,
               let head = fetched.head, let updatedAt = fetched.updatedAt {
                let revision = PullRequestRevision(headOID: head, updatedAt: updatedAt, viewedPaths: fetched.viewedPaths ?? [])
                store.take(revision, for: pullRequest.key, startedAt: started)
            }
            refreshError = nil
            // For a few seconds after a push, GitHub serves the previous diff.
            // Keeping the old head makes the next poll ask again. A commit that
            // really leaves the diff as it was is accepted after a minute.
            if head != nil, fetched.head != head, fetched.text == loadedText, staleFetches < 6 {
                staleFetches += 1
                return
            }
            staleFetches = 0
            head = fetched.head
            await show(text: fetched.text, viewedPaths: storedViewedPaths)
            // The store loads the threads with the pull request's detail. They are matched against this diff.
            review?.show(diff: diff, head: head)
            goToPendingTarget()
        } catch is CancellationError {
        } catch {
            let message = DiffLoader.message(for: error)
            if phase == .loaded { refreshError = message } else { phase = .failed(message) }
        }
    }

    /// Parses and shows diff text, then starts the background work for it.
    /// Does nothing when the text is what is already shown.
    ///
    /// - Parameters:
    ///   - viewedPaths: The files GitHub has as viewed, applied before the
    ///     files appear so they open already collapsed. `nil` keeps the marks as they are.
    func show(text: String, viewedPaths: Set<String>? = nil) async {
        guard text != loadedText else {
            if let viewedPaths { applyViewed(viewedPaths) }
            phase = .loaded
            if treeFailed { startBackgroundWork() }
            return
        }
        let diff = await Task.detached { Diff(parsing: text) }.value
        self.diff = diff
        let isUpdate = loadedText != nil
        loadedText = text
        let anchors = visibleLineRows()
        let movesContent = changesContent(aboveOrIn: scroll.currentFile, diff)
        apply(diff)
        if let viewedPaths { applyViewed(viewedPaths) }
        phase = .loaded
        if isUpdate {
            updatedAt = .now
            if movesContent { restoreScroll(to: anchors) }
        }
        startBackgroundWork()
    }

    #if DEBUG
    /// Shows `text` as the diff without loading from GitHub, and reads the viewed files and
    /// review threads from the store. The iOS app's demo mode calls it, because GitHub rejects
    /// the demo users' tokens.
    func showInvented(text: String) async {
        if case .pullRequest(let pullRequest) = source { head = pullRequest.headOID }
        await show(text: text, viewedPaths: storedViewedPaths)
        review?.show(diff: diff, head: head)
        goToPendingTarget()
    }
    #endif

    /// Shows a parsed diff. Files that are unchanged keep their model and everything in it.
    private func apply(_ diff: Diff) {
        let existing = Dictionary(files.map { ($0.id, $0) }) { first, _ in first }
        files = diff.files.map { file in
            guard let model = existing[file.id] else { return FileModel(diff: file, layout: layout) }
            if model.diff != file { model.replace(file) }
            return model
        }
        fileOrder = Dictionary(files.enumerated().map { ($0.element.id, $0.offset) }) { first, _ in first }
    }

    // MARK: Scroll position

    /// Called by the list as rows scroll in and out of view.
    func visibleRowsChanged(_ rows: [RowID]) {
        scroll.setVisible(rows, order: fileOrder)
        collapseFilesLeft()
    }

    /// The code lines of the current file that are on screen, top first.
    private func visibleLineRows() -> [RowID] {
        guard let file = files.first(where: { $0.id == scroll.currentFile }) else { return [] }
        let visible = Set(scroll.visible)
        return file.rows.map(\.id).filter { row in
            if case .line = row.item { visible.contains(row) } else { false }
        }
    }

    /// Whether showing `diff` changes any file from the top of the list through `file`.
    /// Changes further down leave the rows on screen where they are.
    private func changesContent(aboveOrIn file: FileDiff.ID?, _ diff: Diff) -> Bool {
        guard let index = files.firstIndex(where: { $0.id == file }) else { return false }
        return files[...index].map(\.diff) != Array(diff.files.prefix(index + 1))
    }

    /// Scrolls the first of `anchors` that still exists back to the top. The
    /// list would otherwise keep its offset in points while the rows above
    /// grow or shrink, which moves what the user is reading.
    private func restoreScroll(to anchors: [RowID]) {
        guard !listKeepsPlace, let first = anchors.first, let file = files.first(where: { $0.id == first.file }) else { return }
        let rows = Set(file.rows.map(\.id))
        scroll.scroll(to: anchors.first(where: rows.contains) ?? RowID(file: file.id, item: .header))
    }

    /// Highlights the files that need it, then reads the source tree for context expansion.
    /// With a `headTree`, it does both only for the files near the screen.
    private func startBackgroundWork() {
        background?.cancel()
        background = Task { [weak self] in
            if self?.headTree == nil { await self?.highlight() }
            await self?.loadRegions()
        }
        if headTree != nil { loadNearFiles() }
    }

    /// Loads the colors and hidden lines of the files near the screen. A file whose text couldn't
    /// be read is read again.
    func loadNearFiles() {
        for file in files where nearFiles.contains(file.id) {
            Task { await loadContents(of: file) }
        }
    }

    private func highlight() async {
        let pending = files.filter { !$0.isStyled && !$0.isHeldBack }
        let models = Dictionary(pending.map { ($0.id, $0) }) { first, _ in first }
        await forEachConcurrently(pending.map(\.diff), limit: 8) { diff in
            LineStyler.style(diff)
        } receive: { diff, styled in
            models[diff.id]?.apply(styled: styled, for: diff)
        }
    }

    /// The files at the diff's new side. Fetched once per head commit.
    func sourceTree() async throws -> (any SourceTree)? {
        if tree == nil || treeHead != head {
            let head = head
            if let headTree {
                tree = head.flatMap(headTree)
            } else {
                tree = try await DiffLoader.tree(for: source, head: head, repoCache: repoCache)
            }
            treeHead = head
        }
        return tree
    }

    private func loadRegions() async {
        // Before the tree is read: a file that can't be loaded shows why, not "Rendering…".
        for file in files where file.needsMarkdown { loadMarkdown(file) }
        guard headTree == nil else { return }
        let tree: (any SourceTree)?
        do {
            tree = try await sourceTree()
            treeFailed = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            treeFailed = true
            refreshError = DiffLoader.message(for: error)
            return
        }
        guard let tree, !Task.isCancelled else { return }
        let pending = files.filter(\.wantsRegions)
        let models = Dictionary(pending.map { ($0.id, $0) }) { first, _ in first }
        await forEachConcurrently(pending.map(\.diff), limit: 8) { diff in
            await DiffLoader.fullFile(of: diff, in: tree)
        } receive: { diff, full in
            guard let full, let model = models[diff.id] else { return }
            model.apply(regions: full.regions, for: diff)
            model.apply(styled: full.styled, for: diff, isHunkText: false)
        }
    }

    /// Colors one file's syntax from the lines of its diff. Then it reads the file's text at the
    /// head commit, loads the file's hidden lines, and colors the syntax again from the whole
    /// text. It skips what the file already has, and a large diff that the user hasn't loaded.
    /// When the read fails, the file's rows don't change, and the next call reads the file again.
    ///
    /// Without the repository's archive, each read is a request to GitHub, so the iOS app calls
    /// this function only for the files near the screen.
    func loadContents(of file: FileModel) async {
        guard !file.isHeldBack, !file.isLoadingContents else { return }
        file.isLoadingContents = true
        defer { file.isLoadingContents = false }
        var diff: FileDiff
        repeat {
            diff = file.diff
            if !file.isStyled {
                let styled = await Task.detached { [diff] in LineStyler.style(diff) }.value
                file.apply(styled: styled, for: diff)
            }
            guard file.wantsRegions, let tree = try? await sourceTree() else { continue }
            if let full = await Task.detached(operation: { [diff] in await DiffLoader.fullFile(of: diff, in: tree) }).value {
                file.apply(regions: full.regions, for: diff)
                file.apply(styled: full.styled, for: diff, isHunkText: false)
            }
            // A reload can replace the file's diff during a load.
        } while file.diff != diff
    }

    // MARK: Actions

    func showLargeDiff(_ file: FileModel) {
        file.showLargeDiff()
        let diff = file.diff
        Task {
            if headTree != nil { return await loadContents(of: file) }
            let styled = await Task.detached { LineStyler.style(diff) }.value
            file.apply(styled: styled, for: diff)
        }
    }

    /// Scrolls to the file after (`offset` 1) or before (`offset` -1) the current one.
    func selectFile(offset: Int) {
        guard let current = currentFile, let index = files.firstIndex(where: { $0 === current }) else { return }
        let target = min(max(index + offset, 0), files.count - 1)
        scroll.scroll(to: files[target].id)
    }

    func toggleCurrentFileViewed() {
        guard let file = currentFile else { return }
        setViewed(!file.isViewed, for: file)
    }

    /// Marks a file viewed, which collapses it, or unviewed.
    ///
    /// Collapsing the file being read pulls everything after it up past the
    /// top of the list, so the list moves to the top of the next file instead. A list that keeps
    /// its place leaves the collapsed file's header at the top.
    func setViewed(_ viewed: Bool, for file: FileModel) {
        let isCurrent = file === currentFile
        file.setViewed(viewed)
        sendViewed(viewed, for: file)
        guard viewed, isCurrent, !listKeepsPlace, let index = files.firstIndex(where: { $0 === file }) else { return }
        scroll.scroll(to: files[min(index + 1, files.count - 1)].id)
    }

    // MARK: Viewed marks on GitHub

    /// The viewed files the store holds for a pull request. Nil for local sources, whose marks stay in memory.
    private var storedViewedPaths: Set<String>? {
        guard case .pullRequest(let pullRequest) = source else { return nil }
        return store.viewedPaths(of: pullRequest.key)
    }

    /// Sends a pull request file's mark to GitHub through the store, which keeps marks for a
    /// path in order and takes one back when GitHub refuses it. The store's change reaches
    /// the file through `follow(_:)`.
    private func sendViewed(_ viewed: Bool, for file: FileModel) {
        guard case .pullRequest(let pullRequest) = source else { return }
        let path = file.diff.path
        Task { [weak self, store] in
            do {
                try await store.setViewed(viewed, path: path, of: pullRequest)
            } catch {
                self?.showViewedError(DiffLoader.message(for: error))
            }
        }
    }

    private func showViewedError(_ message: String) {
        viewedError = message
        viewedErrorExpiry?.cancel()
        viewedErrorExpiry = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            self?.viewedError = nil
        }
    }

    /// Makes the marks match the store's, keeping the rows on screen in place. The store
    /// already holds marks on their way to GitHub, so none is skipped.
    private func applyViewed(_ remote: Set<String>) {
        let updates = viewedUpdates(
            files: files.map { ($0.id, $0.diff.path, $0.isViewed) }, remote: remote, held: heldFiles
        )
        guard !updates.isEmpty else { return }
        let models = Dictionary(files.map { ($0.id, $0) }) { first, _ in first }
        keepingRowsOnScreen(resizing: updates.map(\.file)) {
            for update in updates {
                switch update {
                case .mark(let id): models[id]?.setViewed(true)
                case .markKeepingOpen(let id): models[id]?.setViewedKeepingOpen()
                case .unmark(let id): models[id]?.setViewed(false)
                }
            }
        }
    }

    /// Runs `change`, which collapses or opens the files `ids`. When one of
    /// them is above the current file, the rows on screen are put back where they were.
    private func keepingRowsOnScreen(resizing ids: [FileDiff.ID], _ change: () -> Void) {
        guard let current = scroll.currentFile.flatMap({ fileOrder[$0] }),
              ids.contains(where: { fileOrder[$0, default: .max] < current })
        else { return change() }
        let anchors = visibleLineRows()
        change()
        restoreScroll(to: anchors)
    }

    /// The files the user is in: the one being read, and the one with the comment box.
    private var heldFiles: Set<FileDiff.ID> {
        var held: Set<FileDiff.ID> = []
        if let current = scroll.currentFile { held.insert(current) }
        if let path = review?.composerPath, let file = files.first(where: { $0.diff.path == path }) { held.insert(file.id) }
        return held
    }

    /// Collapses the files that GitHub marked viewed while the user was in them, once they have moved on.
    private func collapseFilesLeft() {
        // Runs on every scroll, so it does nothing more unless a file is waiting.
        guard files.contains(where: \.collapsesWhenLeft) else { return }
        let held = heldFiles
        let left = files.filter { $0.collapsesWhenLeft && !held.contains($0.id) }
        guard !left.isEmpty else { return }
        keepingRowsOnScreen(resizing: left.map(\.id)) { left.forEach { $0.setViewed(true) } }
    }

    // MARK: Rendered Markdown

    /// Whether the dock under the list has a composer or a notice to show.
    var hasRenderedDock: Bool {
        guard let review else { return isReadOnlyNoticeShown }
        if review.notice?.line == nil, review.notice != nil { return true }
        guard case .thread(let file, _, _) = review.composer?.target else { return false }
        return files.first { $0.id == file }?.showsRendered == true
    }

    func setRendered(_ rendered: Bool, for file: FileModel) {
        file.showsRendered = rendered
        if file.needsMarkdown { loadMarkdown(file) }
        // The two views differ in height, so without this scroll the list would show a different
        // part of the file. The iOS app shows the rendered file on its own page, so its list
        // doesn't need to scroll.
        if !listKeepsPlace { scroll.scroll(to: file.id) }
    }

    /// Reads the file's new text and derives the old text from the diff.
    private func loadMarkdown(_ file: FileModel) {
        let diff = file.diff
        file.markdown = .loading
        Task {
            let result: FileModel.Markdown
            do {
                guard let tree = try await sourceTree() else { throw DefinitionError.noSourceTree }
                result = try await Task.detached {
                    // A deleted file has no new text. Its old text is what the diff removes.
                    let new = if let path = diff.newPath { try await tree.readFile(path) } else { "" }
                    return .loaded(old: oldText(newText: new, hunks: diff.hunks), new: new)
                }.value
            } catch {
                result = .failed(DiffLoader.message(for: error))
            }
            if file.diff == diff { file.markdown = result }
        }
    }

    /// Returns the URL that relative links and images in a rendered Markdown file resolve
    /// against. For a working tree, that's the file's directory. For a pull request, it's the
    /// file's page on GitHub.
    func baseURL(for file: FileDiff) -> URL? {
        #if os(macOS)
        if case .workingTree(let directory, _) = source {
            return directory.appending(path: file.path).deletingLastPathComponent()
        }
        #endif
        return gitHubURL(path: file.path, line: 0)
    }

    // MARK: Definitions

    /// The location's page on GitHub at the head commit. `nil` for local sources.
    /// The zero-based `line` of the file at `path` on GitHub, at the pull request's head commit.
    func gitHubURL(path: String, line: Int) -> URL? {
        guard case .pullRequest(let pullRequest) = source, let head else { return nil }
        let file = URL(string: "https://github.com/\(pullRequest.repository)/blob/\(head)")?.appending(path: path)
        return file.flatMap { URL(string: "\($0.absoluteString)#L\(line + 1)") }
    }

    /// The diff row that shows the zero-based `line` of the file at `path`, when the diff has that line.
    ///
    /// - Parameter side: The version of the file that `path` and `line` are in.
    func diffRow(path: String, line: Int, side: DiffKit.DiffSide = .right) -> RowID? {
        for file in files where (side == .right ? file.diff.newPath : file.diff.oldPath) == path {
            if let line = file.diff.line(at: DiffPosition(side: side, line: line + 1)) {
                return RowID(file: file.id, item: .line(line.numbers))
            }
        }
        return nil
    }

    /// Where a link asked the diff to go. It is kept until the diff, or for a
    /// review comment the threads, have loaded enough to find it.
    var pendingTarget: DeepLink.PullRequestTarget? {
        didSet { goToPendingTarget() }
    }

    /// Goes to `pendingTarget` once it can be found, and forgets it.
    func goToPendingTarget() {
        guard let target = pendingTarget, phase == .loaded else { return }
        switch target {
        case .files, .comment:
            break
        case .file(let hash, let lines):
            guard let file = files.first(where: { file in
                [file.diff.newPath, file.diff.oldPath].contains { $0.map(DeepLink.pathHash) == hash }
            }) else { break }
            let side: DiffKit.DiffSide = lines?.side == .left ? .left : .right
            if let lines, let line = file.diff.line(at: DiffPosition(side: side, line: lines.end)) {
                reveal(RowID(file: file.id, item: .line(line.numbers)))
            } else {
                file.isCollapsed = false
                scroll.scroll(to: file.id)
            }
        case .reviewComment(let id):
            guard let review, let thread = review.threads.first(where: { $0.comments.contains { $0.databaseID == id } }) else {
                // The threads may not have loaded yet. The next load tries again.
                return
            }
            if let line = review.layout.line(of: thread.id) {
                // On the Mac, the table scrolls to the focused line and shows its popover. On iOS, the list scrolls to
                // the thread's card.
                if listKeepsPlace { revealCard(ofThread: thread.id, in: line.file) } else { review.focusedLine = line }
            } else if let file = files.first(where: { $0.diff.path == thread.path }) {
                // An outdated thread has no line in the diff. Its file is the nearest place.
                scroll.scroll(to: file.id)
            }
        }
        pendingTarget = nil
    }

    /// Scrolls the iOS list to a thread's card, and expands the card when the thread is resolved.
    func revealCard(ofThread id: ReviewThread.ID, in file: FileDiff.ID) {
        review?.expandedThreads.insert(id)
        reveal(RowID(file: file, item: .thread(id)))
    }

    /// Opens the new version of a file in the definition pane, at its first change.
    func openFile(_ file: FileModel) {
        guard let path = file.diff.newPath else { return }
        definitions.openFile(path, line: (file.diff.firstChangedLine ?? 1) - 1)
    }

    /// Scrolls a row to the middle of the list. If the row's file is collapsed, rendered, or too large
    /// to show at once, shows the file's diff first.
    /// The list highlights the line for a moment, and `symbol` on it more strongly.
    func reveal(_ row: RowID, symbol: String? = nil) {
        guard let file = files.first(where: { $0.id == row.file }) else { return }
        file.isCollapsed = false
        file.showsRendered = false
        if file.isHeldBack { showLargeDiff(file) }
        scroll.scroll(to: row, anchor: .center, symbol: symbol)
    }

    /// The inputs that change the find results: the query, the layout, the last reload, and the code
    /// lines each file shows. When the key changes, the find bar's task runs the search again.
    var findKey: [AnyHashable] {
        [find.query, layout, updatedAt] + files.map { [$0.showsRendered, $0.rows.count] as [AnyHashable] }
    }

    /// Finds the query in the code lines shown, off the main actor. Call from a task keyed on
    /// `findKey`, so a newer search cancels this one.
    func search() async {
        let query = find.query
        guard !query.isEmpty else {
            // Clear once, not on every change to the rows.
            if !find.searchedQuery.isEmpty { _ = find.show([], for: "") }
            return
        }
        // Wait out fast typing before scanning a large diff.
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        // Skip files that show rendered Markdown, because they have no code lines.
        let rows = files.filter { !$0.showsRendered }.map(\.rows)
        let found = await Task.detached { DiffSearch.matches(of: query, in: rows) }.value
        guard !Task.isCancelled, let match = find.show(found, for: query) else { return }
        reveal(match.row)
    }

    /// Moves to the next (`1`) or previous (`-1`) find match and scrolls to it.
    func stepFind(by offset: Int) {
        if let match = find.step(by: offset) { reveal(match.row) }
    }

    /// The file's page in the pull request on GitHub. `nil` for local sources.
    func gitHubURL(for file: FileDiff) -> URL? {
        guard case .pullRequest(let pullRequest) = source else { return nil }
        return DiffLoader.gitHubURL(pullRequest: pullRequest.url, path: file.path)
    }
}

/// A change a poll makes to one file's viewed mark.
enum ViewedUpdate: Equatable {
    /// Tick the checkbox and collapse the file.
    case mark(FileDiff.ID)
    /// Tick the checkbox, and collapse the file once the user moves on.
    case markKeepingOpen(FileDiff.ID)
    /// Untick the checkbox and open the file.
    case unmark(FileDiff.ID)

    var file: FileDiff.ID {
        switch self {
        case .mark(let id), .markKeepingOpen(let id), .unmark(let id): id
        }
    }
}

/// Compares the files' viewed marks with GitHub's.
///
/// - Parameters:
///   - files: Each file's ID, its path on GitHub, and whether it is marked viewed.
///   - remote: The paths the store has as viewed, marks on their way to GitHub included.
///   - held: The files the user is in. A file marked viewed there stays open.
func viewedUpdates(
    files: [(id: FileDiff.ID, path: String, isViewed: Bool)], remote: Set<String>, held: Set<FileDiff.ID>
) -> [ViewedUpdate] {
    files.compactMap { file in
        let isViewed = remote.contains(file.path)
        guard isViewed != file.isViewed else { return nil }
        if !isViewed { return .unmark(file.id) }
        return held.contains(file.id) ? .markKeepingOpen(file.id) : .mark(file.id)
    }
}

enum DefinitionError: LocalizedError {
    case noSourceTree

    var errorDescription: String? {
        "The files of this branch can't be read. Check the branch out in a worktree to browse its code."
    }
}
