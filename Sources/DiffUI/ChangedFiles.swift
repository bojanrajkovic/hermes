import DiffKit
import Foundation
import GitHubKit
import Network
import Observation
import os
import RepoKit
import StateKit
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

/// An identifier that the diff marks: the one whose definition is shown, or the one that
/// "Show in Diff" scrolled to.
struct SymbolMark: Equatable {
    let row: RowID
    /// UTF-16 offsets in the line's text.
    let range: Range<Int>
}

#if os(iOS)
private let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "archive")

/// Whether the app has the files that Go to Definition searches, which are the repository's
/// files at a pull request's head commit.
public enum ArchiveStatus: Equatable, Sendable {
    /// The app is waiting for a network that allows the download.
    case waiting(ArchiveDownloadDecision.Reason)
    case downloading
    case ready
    /// The download or the unpacking failed. The string is the error's message.
    case failed(String)
}

/// The changed files of one pull request in the iOS app: the diff's model, which file's diff
/// is open, and the archive of the repository's files that Go to Definition searches. The
/// file list and the diff read the same instance, so both can be on screen at once.
@Observable @MainActor
public final class ChangedFiles {
    /// The pull request that the files belong to.
    public let pullRequest: ItemKey
    /// The ID of the file whose diff is open. Nil while only the file list shows.
    public var selection: FileDiff.ID? {
        // The definition sheet belongs to the open diff, so it closes with the diff.
        didSet { if selection == nil { showsDefinition = false } }
    }
    /// Whether the app has the repository's files at the head commit.
    public private(set) var archive = ArchiveStatus.waiting(.offline)
    #if DEBUG
    /// Diff text to show in place of a load from GitHub. The app's demo mode sets it before
    /// `run()`, because GitHub rejects the demo users' tokens.
    @ObservationIgnored public var inventedDiff: String?
    /// Files that stand in for the repository's archive, by path. `inventedDiff` must be set
    /// too. When this is nil, a lookup searches only the invented diff's lines, as it does on
    /// cellular data.
    @ObservationIgnored public var inventedFiles: [String: String]?
    /// An identifier of the open file's diff to look up once the invented diff shows, and
    /// whether to list its references instead of its definition.
    @ObservationIgnored public var inventedLookup: (name: String, references: Bool)?
    /// Pending comments to add once the invented diff shows, for the app's demo mode. Each one
    /// is a new thread on a line of the head version of the file at `path`.
    @ObservationIgnored public var inventedDrafts: [(path: String, line: Int, body: String)] = []
    #endif

    let model: DiffModel
    /// The row at the top of each file's diff when the user last scrolled it. A diff that is
    /// shown again, such as after the user unfolds the phone, starts there.
    @ObservationIgnored var topRows: [FileDiff.ID: RowID] = [:]
    /// The identifier that the diff marks.
    private(set) var mark: SymbolMark?
    /// How many times "Show in Diff" ran. The diff starts again at its saved top row when this changes.
    private(set) var revealCount = 0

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
    @ObservationIgnored private var wantsWholeRepository = false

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
        // `RepoCache` is an empty type on iOS, so the model reads only the diff.
        model = DiffModel(
            source: .pullRequest(pullRequest), store: store, client: store.client, repoCache: RepoCache(), draftsRoot: draftsRoot
        )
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
            archive = inventedFiles == nil ? .waiting(.cellular) : .ready
            await model.showInvented(text: inventedDiff)
            if let inventedLookup, let file = selectedFile,
               let index = file.rows.firstIndex(where: { $0.cells.first?.line.text.contains(inventedLookup.name) == true }) {
                mark = mark(of: inventedLookup.name, on: file.rows[index], in: file)
                // The marked line shows above the sheet, as it does after a tap.
                topRows[file.id] = file.rows[max(index - 3, 0)].id
                revealCount += 1
                model.definitions.lookUp(inventedLookup.references ? .references : .definition, name: inventedLookup.name, from: file.diff.path)
            }
            return addInventedDrafts()
        }
        #endif
        async let diff: Void = model.run()
        await followArchive()
        await diff
    }

    /// True once the diff has loaded and the files show.
    public var hasLoaded: Bool { model.phase == .loaded }

    /// Opens the first file's diff, unless a file's diff is open. The list pane calls this
    /// method, because the pane beside the list pane always shows a diff.
    public func selectFirstFile() {
        if selection == nil { selection = model.files.first?.id }
    }

    /// Whether somebody else added `comment` since the user's last visit.
    public func isNew(_ comment: Comment) -> Bool {
        DiffUI.isNew(comment, since: lastVisit, viewer: store.viewer)
    }

    /// The file whose diff is open. Nil when none is open, or a reload removed the file.
    var selectedFile: FileModel? {
        model.files.first { $0.id == selection }
    }

    // MARK: Go to Definition

    /// Whether the definition sheet shows. Setting it to false closes the sheet, clears its
    /// pages, and removes the diff's mark.
    public var showsDefinition: Bool {
        get { model.definitions.isOpen }
        set {
            // After "Show in Diff", SwiftUI sets this to false when it dismisses the sheet. The
            // model is already closed by then, and the mark stays.
            guard !newValue, model.definitions.isOpen else { return }
            model.definitions.reset()
            mark = nil
        }
    }

    /// Looks up the definition of an identifier that the user tapped in `path`'s diff, and
    /// marks the identifier.
    func lookUp(_ name: String, at mark: SymbolMark, in path: String) {
        self.mark = mark
        model.definitions.lookUp(.definition, name: name, from: path)
    }

    /// Downloads the repository's archive, whatever the network, and runs the sheet's search
    /// again over the whole repository.
    func searchWholeRepository() {
        wantsWholeRepository = true
        model.definitions.searchAgain()
    }

    /// Closes the definition sheet and shows a row of the diff a few rows below the top, with
    /// `name` marked on it.
    func showInDiff(_ row: RowID, name: String) {
        guard let file = model.files.first(where: { $0.id == row.file }) else { return }
        // The app holds back a large file's rows until the user asks for them. Load them now.
        if !file.rows.contains(where: { $0.id == row }) { model.showLargeDiff(file) }
        guard let index = file.rows.firstIndex(where: { $0.id == row }) else { return }
        topRows[file.id] = file.rows[max(index - 3, 0)].id
        mark = mark(of: name, on: file.rows[index], in: file)
        selection = file.id
        revealCount += 1
        model.definitions.reset()
    }

    /// Returns the mark for `name` on a row of `file`. It marks the first identifier with that
    /// name. Parsing a line on its own can miss an identifier, so the fallback is the first
    /// occurrence of the name in the line's text.
    private func mark(of name: String, on row: DiffRow, in file: FileModel) -> SymbolMark? {
        guard let text = row.cells.first?.line.text else { return nil }
        let identifiers = Syntax.identifiers(in: text, language: Language(path: file.diff.path)).lines.first ?? []
        if let identifier = identifiers.first(where: { $0.name == name }) { return SymbolMark(row: row.id, range: identifier.range) }
        let range = (text as NSString).range(of: name)
        return range.location == NSNotFound ? nil : SymbolMark(row: row.id, range: range.location..<NSMaxRange(range))
    }

    /// Chooses the tree that a lookup searches: the repository's archive when the app has it,
    /// and otherwise the lines that the diff shows. While a download that the user asked for is
    /// running, a lookup waits for the archive.
    private func searchTree() async throws -> any SourceTree {
        let shown = shownLinesTree(of: model.files.map(\.diff))
        #if DEBUG
        if let inventedFiles { return MemoryTree(files: shown.files.merging(inventedFiles) { _, invented in invented }) }
        #endif
        if wantsWholeRepository {
            // One request starts one download. After a failure, and after a new head commit on
            // cellular data, a lookup searches the diff's lines and offers the download again.
            defer { wantsWholeRepository = false }
            return try await wholeRepository()
        }
        if let tree = archives.tree(repo: repository, oid: head) { return tree }
        // The user may have allowed cellular downloads since the network last changed.
        downloadIfAllowed()
        return shown
    }

    // MARK: Archive

    /// Starts the download when the network changes and when the pull request gets a new head commit.
    private func followArchive() async {
        async let network: Void = followNetwork()
        let (store, key) = (store, pullRequest)
        for await head in Observations({ @MainActor in store.revisions[key]?.value.headOID }) {
            guard let head, head != self.head else { continue }
            self.head = head
            // A running download is for the previous head commit.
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
        guard let network else { return }
        let allowsCellular = defaults.bool(forKey: ArchiveSettings.allowsCellularKey)
        switch ArchiveDownloadDecision(network: network, allowsCellular: allowsCellular) {
        case .download:
            Task { _ = try? await wholeRepository() }
        case .wait(let reason):
            if archive != .downloading { archive = .waiting(reason) }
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
        archive = .downloading
        do {
            let tree = try await archives.ensureCommit(repo: repository, oid: head)
            if head == self.head { archive = .ready }
            return tree
        } catch {
            log.error("couldn't get the archive of \(self.repository, privacy: .public) at \(head, privacy: .public): \(error, privacy: .public)")
            if head == self.head { archive = .failed(DiffLoader.message(for: error)) }
            throw error
        }
    }
}
#endif
