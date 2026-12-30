import Foundation
import GitHubKit
import StateKit
import Testing
@testable import MobileShell

@Suite struct RelayStatusTests {
    @Test func aConnectionThatWorksOrReconnectsNeedsNoAttention() {
        let site = RepositoryRef(owner: "acme", name: "site")
        let api = RepositoryRef(owner: "acme", name: "api")
        #expect(RelayStatus(state: .connected(repositories: [site])).text == "Connected, 1 repository")
        #expect(RelayStatus(state: .connected(repositories: [site, api])).text == "Connected, 2 repositories")
        for state in [nil, .connecting, .connected(repositories: []), .waiting(retryAt: .distantFuture, error: "dropped")] as [RelayState?] {
            #expect(!RelayStatus(state: state).needsAttention)
        }
    }

    @Test func aSignedOutOrDeletedTenantNeedsAttentionAndSaysWhyTheSignInFailed() {
        for state in [RelayState.signedOut, .gone] {
            #expect(RelayStatus(state: state).needsAttention)
            #expect(RelayStatus(state: state, signInError: "The relay refused it.").text == "The relay refused it.")
        }
        #expect(RelayStatus(state: .signedOut).text != RelayStatus(state: .gone).text)
    }
}
