import Testing
@testable import GitHubKit

@Suite struct ReactionTests {
    private let groups = [
        ReactionGroup(kind: .thumbsUp, count: 2, viewerHasReacted: false),
        ReactionGroup(kind: .eyes, count: 1, viewerHasReacted: true),
    ]

    @Test func addingToAUsedKindRaisesItsCount() {
        #expect(groups.toggling(.thumbsUp) == [ReactionGroup(kind: .thumbsUp, count: 3, viewerHasReacted: true), groups[1]])
    }

    @Test func addingANewKindInsertsItInGitHubsOrder() {
        #expect(groups.toggling(.heart) == [groups[0], ReactionGroup(kind: .heart, count: 1, viewerHasReacted: true), groups[1]])
    }

    @Test func removingTheLastReactionOfAKindDropsTheGroup() {
        #expect(groups.toggling(.eyes) == [groups[0]])
    }

    @Test func removingOneOfSeveralReactionsLowersTheCount() {
        let shared = [ReactionGroup(kind: .rocket, count: 4, viewerHasReacted: true)]
        #expect(shared.toggling(.rocket) == [ReactionGroup(kind: .rocket, count: 3, viewerHasReacted: false)])
    }
}
