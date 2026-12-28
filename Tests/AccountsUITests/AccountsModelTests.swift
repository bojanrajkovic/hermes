import Foundation
import GitHubKit
import Testing
import TestSupport
@testable import AccountsUI

/// A storage whose reads fail, as a Keychain read can.
private struct UnreadableStorage: SignInStorage {
    func all() throws -> [SignIn] { throw CocoaError(.fileReadUnknown) }
    func save(_ signIn: SignIn) {}
    func remove(login: String) {}
}

@MainActor struct AccountsModelTests {
    /// A `UserDefaults` suite that only this test uses.
    private let defaults = UserDefaults(suiteName: "AccountsModelTests-\(UUID().uuidString)")!

    private func model(_ signIns: [SignIn]) -> AccountsModel {
        AccountsModel(storage: MemoryStorage(signIns), defaults: defaults)
    }

    @Test func nobodyIsShownWhileNobodyIsSignedIn() {
        let model = model([])

        #expect(model.current == nil)
        #expect(model.client == nil)
    }

    @Test func theFirstUserIsShownUntilAnotherIsPicked() {
        let model = model([signIn("octocat"), signIn("monalisa")])
        #expect(model.signIns.map(\.login) == ["monalisa", "octocat"])
        #expect(model.currentLogin == "monalisa")

        model.show("octocat")

        #expect(model.currentLogin == "octocat")
        #expect(model.client != nil)
    }

    @Test func thePickedUserIsShownAgainAtTheNextLaunch() {
        let signIns = [signIn("monalisa"), signIn("octocat")]
        model(signIns).show("octocat")

        #expect(model(signIns).currentLogin == "octocat")
    }

    @Test func theFirstUserIsShownWhenTheStoredUserIsNoLongerSignedIn() {
        model([signIn("monalisa"), signIn("octocat")]).show("octocat")

        #expect(model([signIn("monalisa")]).currentLogin == "monalisa")
    }

    @Test func aFailedReadOfTheSignInsLeavesTheStoredUserUnchanged() {
        let signIns = [signIn("monalisa"), signIn("octocat")]
        model(signIns).show("octocat")

        let unreadable = AccountsModel(storage: UnreadableStorage(), defaults: defaults)

        #expect(unreadable.current == nil)
        #expect(model(signIns).currentLogin == "octocat")
    }

    @Test func signingOutTheCurrentUserShowsTheNextUser() async {
        let model = model([signIn("monalisa"), signIn("octocat")])

        await model.signOut("monalisa")
        #expect(model.signIns.map(\.login) == ["octocat"])
        #expect(model.currentLogin == "octocat")

        await model.signOut("octocat")
        #expect(model.current == nil)
        #expect(model.client == nil)
    }

    @Test func aUserWhoseRefreshTokenExpiredIsRemovedFromTheList() async throws {
        let model = model([signIn("monalisa", expiresIn: -60, refreshExpiresIn: -1), signIn("octocat")])

        await model.refreshCurrent()
        // The store reports the sign-out on a stream, which the model reads in its own task.
        for _ in 0..<1000 where model.signIns.count == 2 { try await Task.sleep(for: .milliseconds(1)) }

        #expect(model.signIns.map(\.login) == ["octocat"])
        #expect(model.currentLogin == "octocat")
    }
}
