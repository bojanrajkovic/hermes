import Foundation
import GitHubKit
import Observation

/// The text of a conversation comment that the user is writing on a pull request or an issue,
/// and the request that sends it. The Mac's and the iOS app's comment boxes share this model.
///
/// The text is saved in the item's drafts folder (`Drafts`), so it survives switching items and
/// quitting. The file is removed once the text is sent or emptied.
@Observable @MainActor
public final class CommentDraft {
    public var text = ""
    public private(set) var isSending = false
    /// Why the last comment wasn't sent. Nil when it was, and once the user has read the reason.
    public var failure: String?

    private let key: ItemKey
    private let subjectID: String
    private let store: GitHubStore
    private let root: URL

    public var canSend: Bool { !isSending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// - Parameters:
    ///   - subjectID: The node ID of the pull request or issue.
    ///   - root: The directory that contains the drafts folder.
    public init(key: ItemKey, subjectID: String, store: GitHubStore, root: URL = Drafts.defaultRoot) {
        self.key = key
        self.subjectID = subjectID
        self.store = store
        self.root = root
    }

    /// Reads the saved text.
    public func load() { text = Drafts.comment(root: root, key: key) }

    /// Saves the text. Call it when the text changes.
    // shortcut: writes on the main thread at each keystroke; fine for a comment's few KB.
    public func save() { try? Drafts.saveComment(text, root: root, key: key) }

    /// Sends the text as a comment, and clears it when GitHub accepts the comment. When GitHub
    /// refuses it, the text stays and `failure` says why.
    public func send() async {
        guard canSend else { return }
        let sent = text
        isSending = true
        defer { isSending = false }
        do {
            try await store.addComment(sent, subjectID: subjectID, to: key)
            text = ""
            // The comment box may be gone if the user moved on while it sent. Remove the saved text
            // unless a new box for this item has saved something else since.
            if Drafts.comment(root: root, key: key) == sent { try? Drafts.saveComment("", root: root, key: key) }
        } catch {
            failure = describe(error)
        }
    }
}
