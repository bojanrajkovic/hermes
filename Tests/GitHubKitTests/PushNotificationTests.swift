import Foundation
import os
import Testing
import TestSupport
import UserNotifications
@testable import GitHubKit

/// The hash of the ID 583231, from `printf 'user:583231' | shasum -a 256`.
private let octocat = "8634c6ac68be1be77cfc0eb02af47106fbe50a425a9cb42e36c4684fe32c934d"

/// A push's payload, as iOS delivers it.
private func userInfo(_ hermes: String) throws -> [AnyHashable: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(#"{"aps": {}, "hermes": \#(hermes)}"#.utf8)) as? [AnyHashable: Any])
}

@Suite struct PushAlertTests {
    @Test func eachKindOfRemarkIsReadFromItsOwnField() throws {
        func remark(_ field: String) throws -> PushAlert.Remark? {
            try PushAlert(userInfo: userInfo(#"{"repository": 1234, "number": 56, "reason": "mention"\#(field), "user": "\#(octocat)"}"#))?.remark
        }

        #expect(try remark(#", "comment": 789"#) == .comment(789))
        #expect(try remark(#", "reviewComment": 789"#) == .reviewComment(789))
        #expect(try remark(#", "review": 789"#) == .review(789))
        #expect(try remark("") == nil)
    }

    @Test func everyReasonThatTheRelaySendsIsRead() throws {
        for code in ["review_requested", "team_review_requested", "review", "comment", "mention", "checks_failed"] {
            let alert = try #require(PushAlert(userInfo: try userInfo(#"{"repository": 1234, "number": 56, "reason": "\#(code)", "user": "\#(octocat)"}"#)))
            #expect(alert.repository == 1234)
            #expect(alert.number == 56)
            #expect(alert.reason.rawValue == code)
        }
    }

    @Test func aPushWithoutAKnownReasonIsNotAnAlert() throws {
        #expect(PushAlert(userInfo: try userInfo(#"{"repository": 1, "number": 2, "reason": "ready_to_merge", "user": "\#(octocat)"}"#)) == nil)
        #expect(PushAlert(userInfo: [:]) == nil)

        // A silent push has only the user.
        let silent = try userInfo(#"{"user": "\#(octocat)"}"#)
        #expect(PushAlert(userInfo: silent) == nil)
        #expect(PushAlert.user(in: silent) == octocat)
    }

    /// The expected values are from `shasum -a 256`.
    @Test func aNameHashesToTheSameValueAsInTheRelay() {
        #expect(RelayName.user(583231).hash == octocat)
        #expect(RelayName.login("Octocat").hash == "b171edb74f2d83221a33c3adf81e329f076260ab04d53f5bf4304d4670f03bf8")
        #expect(RelayName.team(organization: "Acme", slug: "reviewers").hash == "cf356384cd0e71aacf27fab41e3e08766eab28dc484369bc10e5208547b68ae9")
    }

    @Test func aPushBelongsToTheSignInWithTheSameUserID() {
        let signIns = [signIn("hubot", userID: nil), signIn("monalisa", userID: 2), signIn("octocat", userID: 583231)]

        #expect(signIns.user(withHash: octocat)?.login == "octocat")
        #expect(signIns.user(withHash: "another hash") == nil)
    }
}

@Suite struct NotificationTextTests {
    private let item = RESTItem(
        title: "Sign each delivery", body: "@octocat, is this **enough**?", html_url: URL(string: "https://github.com/acme/site/pull/56")!,
        user: RESTActor(login: "bob")
    )

    private func remark(_ body: String?, state: String? = nil, by login: String? = "alice") -> RESTRemark {
        RESTRemark(
            body: body, html_url: URL(string: "https://github.com/acme/site/pull/56#issuecomment-789")!,
            user: login.map(RESTActor.init), state: state
        )
    }

    private func body(_ reason: AlertReason, _ remark: RESTRemark? = nil) throws -> String {
        try NotificationText(reason: reason, item: item, remark: remark).body
    }

    @Test func eachReasonHasItsOwnSentence() throws {
        #expect(try body(.reviewRequested) == "Your review was requested.")
        #expect(try body(.teamReviewRequested) == "A team you're on was asked to review.")
        #expect(try body(.checksFailed) == "Checks failed.")
        #expect(try body(.comment, remark("Looks _good_.")) == "alice: Looks good.")
        #expect(try body(.mention, remark("@octocat, thoughts?")) == "alice mentioned you: @octocat, thoughts?")
    }

    @Test func aReviewsSentenceSaysItsVerdict() throws {
        #expect(try body(.review, remark("Nice.", state: "APPROVED")) == "alice approved.")
        #expect(try body(.review, remark("See below.", state: "CHANGES_REQUESTED")) == "alice requested changes.")
        #expect(try body(.review, remark("One question.", state: "COMMENTED")) == "alice: One question.")
        // When somebody comments on the diff, GitHub creates a review with an empty body.
        #expect(try body(.review, remark(nil, state: "COMMENTED")) == "alice commented.")
    }

    @Test func aMentionInADescriptionNamesThePullRequestsAuthor() throws {
        #expect(try body(.mention) == "bob mentioned you: @octocat, is this enough?")
    }

    @Test func aCommentFromADeletedAccountIsFromSomeone() throws {
        #expect(try body(.comment, remark("Done.", by: nil)) == "Someone: Done.")
    }

    @Test func theNotificationOpensTheCommentAndGroupsByPullRequest() throws {
        let content = UNMutableNotificationContent()
        #expect(content.page == nil)
        #expect(content.item == nil)

        content.show(try NotificationText(reason: .comment, item: item, remark: remark("Done.")))

        #expect(content.title == "Sign each delivery")
        #expect(content.subtitle == "acme/site #56")
        #expect(content.body == "alice: Done.")
        #expect(content.threadIdentifier == "acme/site#56")
        #expect(content.page == URL(string: "https://github.com/acme/site/pull/56#issuecomment-789"))
        #expect(content.item == ItemKey(repository: RepositoryRef(owner: "acme", name: "site"), number: 56))
    }

    // MARK: Excerpts

    @Test func anExcerptLeavesOutQuotesCodeAndMarkup() {
        let comment = """
            > Should this wait?

            No, see [the docs](https://example.com) and `retry_count`.
            <!-- a hidden note -->

            ```swift
            let x = 1
            ```
            ## Next
            - **one**
            - <kbd>two</kbd> ![a chart](https://example.com/chart.png)
            """

        #expect(NotificationText.excerpt(of: comment) == "No, see the docs and retry_count. Next one two a chart")
    }

    @Test func aLongExcerptEndsAtAWord() {
        let excerpt = NotificationText.excerpt(of: String(repeating: "word ", count: 100))

        #expect(excerpt.hasSuffix("word…"))
        #expect(excerpt.count <= 151)
        #expect(NotificationText.excerpt(of: String(repeating: "x", count: 200)) == String(repeating: "x", count: 150) + "…")
    }
}

// These tests share `StubProtocol`'s static state with `ClientTests`, so they run in its serialized suite.
extension ClientTests {
    @Test(arguments: [
        ("comment", "issues/comments/789"), ("reviewComment", "pulls/comments/789"), ("review", "pulls/56/reviews/789"),
    ])
    func aNotificationLoadsTheItemAndItsRemarkAsTheAlertsUser(field: String, path: String) async throws {
        StubProtocol.requests.withLock { $0 = [] }
        StubProtocol.respond.withLock {
            $0 = { request in
                request.path == "/repositories/1234/issues/56"
                    ? .init(body: #"{"title": "Sign each delivery", "html_url": "https://github.com/acme/site/pull/56", "user": {"login": "bob"}}"#)
                    : .init(body: #"{"body": "Done.", "html_url": "https://github.com/acme/site/pull/56#x", "user": {"login": "alice"}}"#)
            }
        }
        let alert = try #require(PushAlert(userInfo: try userInfo(
            #"{"repository": 1234, "number": 56, "reason": "mention", "\#(field)": 789, "user": "\#(octocat)"}"#
        )))
        let storage = MemoryStorage([signIn("monalisa", userID: 2), signIn("octocat", userID: 583231)])

        let text = try await NotificationText.load(for: alert, user: octocat, storage: storage, session: StubProtocol.session())

        #expect(text.title == "Sign each delivery")
        #expect(text.body == "alice mentioned you: Done.")
        let requests = StubProtocol.requests.withLock { $0 }
        #expect(Set(requests.map(\.path)) == ["/repositories/1234/issues/56", "/repositories/1234/\(path)"])
        #expect(Set(requests.map(\.authorization)) == ["Bearer access-octocat"])
    }

    @Test func anAlertForAUserWhoIsNotSignedInLoadsNothing() async throws {
        StubProtocol.requests.withLock { $0 = [] }
        let alert = try #require(PushAlert(userInfo: try userInfo(
            #"{"repository": 1234, "number": 56, "reason": "checks_failed", "user": "\#(octocat)"}"#
        )))

        await #expect(throws: GitHubError.signedOut) {
            let storage = MemoryStorage([signIn("monalisa", userID: 2)])
            return try await NotificationText.load(for: alert, user: octocat, storage: storage, session: StubProtocol.session())
        }
        #expect(StubProtocol.requests.withLock { $0.isEmpty })
    }
}
