import Foundation
import GitHubKit
import TestSupport
import Testing
@testable import StateKit

@MainActor
struct CommentDraftTests {
    private let stub = StubHTTP()
    private let root = FileManager.default.temporaryDirectory.appending(path: "drafts-\(UUID().uuidString)")
    private let key = ItemKey(repository: airway, number: 1)
    private let added = #"{"addComment":{"commentEdge":{"node":{"id":"IC_9","databaseId":9,"author":null,"body":"Looks good","createdAt":"2026-11-23T12:00:00Z","reactionGroups":[]}}}}"#

    private func draft(_ text: String) -> CommentDraft {
        let draft = CommentDraft(key: key, subjectID: "PR_1", store: GitHubStore(client: stub.client), root: root)
        draft.text = text
        draft.save()
        return draft
    }

    @Test func aSentCommentClearsTheTextAndTheSavedCopy() async {
        let draft = draft("Looks good")
        stub.enqueue(added)

        await draft.send()

        #expect(draft.text.isEmpty)
        #expect(draft.failure == nil)
        #expect(Drafts.comment(root: root, key: key).isEmpty)
    }

    @Test func aRejectedCommentKeepsTheTextAndSetsTheFailure() async {
        let draft = draft("Looks good")
        stub.enqueue(#"null, "errors":[{"message":"Unable to create comment because issue is locked."}]"#)

        await draft.send()

        #expect(draft.text == "Looks good")
        #expect(draft.failure?.contains("locked") == true)
        #expect(Drafts.comment(root: root, key: key) == "Looks good")
        #expect(draft.canSend)
    }

    @Test func textSavedDuringTheRequestIsKept() async throws {
        let draft = draft("Looks good")
        stub.enqueue(added, delay: 0.3)

        async let sent: Void = draft.send()
        while !draft.isSending { await Task.yield() }
        try Drafts.saveComment("A second thought", root: root, key: key)
        await sent

        #expect(Drafts.comment(root: root, key: key) == "A second thought")
    }

    @Test func blankTextCannotBeSent() {
        #expect(!draft(" \n").canSend)
    }
}
