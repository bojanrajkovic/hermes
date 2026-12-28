import DiffKit
import Foundation
import GitHubKit
import Observation
import RepoKit
import StateKit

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

#if os(iOS)
/// The changed files of one pull request in the iOS app: the diff's model, and which file's
/// diff is open. The file list and the diff read the same instance, so both can be on screen at once.
@Observable @MainActor
public final class ChangedFiles {
    /// The pull request that the files belong to.
    public let pullRequest: ItemKey
    /// The ID of the file whose diff is open. Nil while only the file list shows.
    public var selection: FileDiff.ID?
    #if DEBUG
    /// Diff text to show in place of a load from GitHub. The app's demo mode sets it before
    /// `run()`, because GitHub rejects the demo users' tokens.
    @ObservationIgnored public var inventedDiff: String?
    #endif

    let model: DiffModel
    /// The row at the top of each file's diff when the user last scrolled it. A diff that is
    /// shown again, such as after the user unfolds the phone, starts there.
    @ObservationIgnored var topRows: [FileDiff.ID: RowID] = [:]

    @ObservationIgnored private let store: GitHubStore
    @ObservationIgnored private let lastVisit: Date?

    /// - Parameters:
    ///   - store: The app's store. The model reads the pull request's viewed files and
    ///     review threads from it.
    ///   - lastVisit: When the user last opened this pull request's files. A comment that
    ///     somebody else added later is marked as new. Nil on a first visit.
    public init(pullRequest: PullRequest, store: GitHubStore, lastVisit: Date?) {
        self.pullRequest = pullRequest.key
        self.store = store
        self.lastVisit = lastVisit
        // `RepoCache` is an empty type on iOS, so the model reads only the diff.
        model = DiffModel(source: .pullRequest(pullRequest), store: store, client: store.client, repoCache: RepoCache())
    }

    /// Loads the diff, then reloads it when the pull request's head commit changes. It runs
    /// until its task is cancelled.
    public func run() async {
        #if DEBUG
        if let inventedDiff { return await model.showInvented(text: inventedDiff) }
        #endif
        await model.run()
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
}
#endif
