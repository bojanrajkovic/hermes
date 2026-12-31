import Foundation
import Testing
@testable import GitHubKit

private func pullRequest(
    _ number: Int,
    bot: Bool = false,
    checkState: ChecksRollup? = .passed,
    mergeable: MergeableState = .mergeable,
    stack: StackEntry? = nil,
    title: String? = nil,
    autoMerge: MergeMethod? = nil
) -> PullRequest {
    PullRequest(
        id: "PR_\(number)", number: number, title: title ?? "PR \(number)",
        url: URL(string: "https://github.com/o/r/pull/\(number)")!,
        repository: RepositoryRef(owner: "o", name: "r"),
        author: User(login: bot ? "renovate" : "octocat", avatarURL: URL(string: "https://example.com/a.png")!, isBot: bot),
        isDraft: false, createdAt: .distantPast, updatedAt: .distantPast, headRefName: "head", baseRefName: "main",
        headOID: "abc", reviewDecision: nil, additions: 1, deletions: 1, changedFileCount: 1, mergeable: mergeable,
        labels: [], checkState: checkState, stack: stack, closingIssues: [], autoMergeMethod: autoMerge
    )
}

private func entry(_ stackID: String, position: Int) -> StackEntry {
    StackEntry(stackID: stackID, stackNumber: 1, size: 3, baseRefName: "main", position: position)
}

@Suite struct BotFilterTests {
    @Test func pullRequestsByPeopleAreAlwaysShown() {
        #expect(pullRequest(1).isShown(showingAllBots: false))
        #expect(pullRequest(1, checkState: .failed).isShown(showingAllBots: false))
    }

    @Test(arguments: [ChecksRollup.passed, .pending, .missing, nil])
    func healthyBotPullRequestsAreHidden(checkState: ChecksRollup?) {
        #expect(!pullRequest(1, bot: true, checkState: checkState).isShown(showingAllBots: false))
    }

    @Test func botPullRequestsWithUnknownMergeabilityAreHidden() {
        #expect(!pullRequest(1, bot: true, mergeable: .unknown).isShown(showingAllBots: false))
    }

    @Test(arguments: [ChecksRollup.failed, .optionalFailed])
    func botPullRequestsWithFailedChecksAreShown(checkState: ChecksRollup) {
        #expect(pullRequest(1, bot: true, checkState: checkState).isShown(showingAllBots: false))
    }

    @Test func failedChecksCountOnlyWhenRequiredAndWaitForRequiredOnesStillRunning() {
        #expect(ChecksRollup.settled(.failed, required: [.passed, .failed, .pending], isMissingOne: true) == .failed)
        #expect(ChecksRollup.settled(.failed, required: [.passed, .pending], isMissingOne: true) == .pending)
        #expect(ChecksRollup.settled(.failed, required: [.passed, .skipped], isMissingOne: false) == .optionalFailed)
        #expect(ChecksRollup.settled(.failed, required: [], isMissingOne: false) == .optionalFailed)
    }

    @Test func aMissingRequiredCheckCountsOnceTheOthersFinish() {
        #expect(ChecksRollup.settled(.failed, required: [.passed], isMissingOne: true) == .missing)
        #expect(ChecksRollup.settled(.passed, required: [.passed], isMissingOne: true) == .missing)
        #expect(ChecksRollup.settled(nil, required: [], isMissingOne: true) == .missing)
        // With no required check missing, the result is GitHub's rollup, even if a missing review blocks the merge.
        #expect(ChecksRollup.settled(.passed, required: [.passed], isMissingOne: false) == .passed)
        #expect(ChecksRollup.settled(nil, required: [], isMissingOne: false) == nil)
    }

    @Test func aStackedPullRequestFollowsTheRulesOfTheStacksBase() {
        #expect(pullRequest(1).rulesBranch == "main")
        let stacked = StackEntry(stackID: "S_1", stackNumber: 1, size: 2, baseRefName: "release", position: 2)
        #expect(pullRequest(2, stack: stacked).rulesBranch == "release")
    }

    @Test func requiredChecksThatNothingReportedAreMissing() {
        let checks = ["build", "lint"].map {
            Check.status(StatusContext(context: $0, state: .failure, targetURL: nil, description: nil))
        }
        let missing = Check.missing(required: ["title", "build", "scan"], from: checks)
        #expect(missing.map(\.name) == ["title", "scan"])
        #expect(missing.map(\.outcome) == [.pending, .pending])
        #expect(Check.missing(required: [], from: checks).isEmpty)
    }

    @Test func botPullRequestsWithConflictsAreShown() {
        #expect(pullRequest(1, bot: true, mergeable: .conflicting).isShown(showingAllBots: false))
    }

    @Test func showingAllBotsShowsHealthyBotPullRequests() {
        #expect(pullRequest(1, bot: true).isShown(showingAllBots: true))
    }

    @Test func pullRequestsByDeletedAccountsAreShown() {
        let ghost = PullRequest(
            id: "PR_1", number: 1, title: "PR", url: URL(string: "https://github.com/o/r/pull/1")!,
            repository: RepositoryRef(owner: "o", name: "r"), author: nil, isDraft: false, createdAt: .distantPast,
            updatedAt: .distantPast, headRefName: "head", baseRefName: "main", headOID: "abc", reviewDecision: nil,
            additions: 0, deletions: 0, changedFileCount: 0, mergeable: .mergeable, labels: [], checkState: nil,
            stack: nil, closingIssues: []
        )
        #expect(ghost.isShown(showingAllBots: false))
    }

    @Test func fixtureHidesTheHealthyBotAndShowsTheFailingOne() throws {
        let pullRequests = try graphQLFixture("pull_requests", as: SearchData<PullRequest>.self).search.nodes
        let shown = pullRequests.filter { $0.isShown(showingAllBots: false) }
        #expect(shown.map(\.number) == [96, 95, 94, 27])
    }
}

@Suite struct StackGroupingTests {
    @Test func stackMembersAreOrderedByPositionWhereTheFirstOneAppeared() {
        let groups = PullRequest.grouped([
            pullRequest(10),
            pullRequest(13, stack: entry("A", position: 3)),
            pullRequest(11, stack: entry("A", position: 1)),
            pullRequest(20),
            pullRequest(12, stack: entry("A", position: 2)),
        ])

        #expect(groups.count == 3)
        #expect(groups[0] == .single(pullRequest(10)))
        guard case .stack(let stack) = groups[1] else {
            Issue.record("Expected a stack")
            return
        }
        #expect(stack.id == "A")
        #expect(stack.size == 3)
        #expect(stack.baseRefName == "main")
        #expect(stack.pullRequests.map(\.number) == [11, 12, 13])
        #expect(groups[2] == .single(pullRequest(20)))
    }

    @Test func differentStacksStaySeparate() {
        let groups = PullRequest.grouped([
            pullRequest(2, stack: entry("A", position: 2)),
            pullRequest(3, stack: entry("B", position: 1)),
            pullRequest(1, stack: entry("A", position: 1)),
        ])

        #expect(groups.map(\.id) == ["A", "B"])
    }

    @Test func aLoneVisibleMemberIsStillAStack() {
        let groups = PullRequest.grouped([pullRequest(2, stack: entry("A", position: 2))])

        guard case .stack(let stack) = groups.first else {
            Issue.record("Expected a stack")
            return
        }
        #expect(stack.pullRequests.map(\.number) == [2])
        #expect(stack.size == 3)
    }

    @Test func noPullRequestsGiveNoGroups() {
        #expect(PullRequest.grouped([]).isEmpty)
    }

    @Test func fixtureGroupsTheAirwayStackBottomFirst() throws {
        let pullRequests = try graphQLFixture("pull_requests", as: SearchData<PullRequest>.self).search.nodes
        let groups = PullRequest.grouped(pullRequests)

        #expect(groups.count == 3)
        guard case .stack(let stack) = groups[0] else {
            Issue.record("Expected a stack")
            return
        }
        #expect(stack.number == 97)
        #expect(stack.pullRequests.map(\.number) == [94, 95, 96])
    }
}

@Suite struct MergeReadinessTests {
    private func readiness(_ state: MergeStateStatus, methods: [MergeMethod] = [.squash], canPush: Bool = true) -> MergeReadiness {
        MergeReadiness(state: state, allowedMethods: methods, defaultMethod: methods.first ?? .merge, viewerCanPush: canPush)
    }

    @Test(arguments: [MergeStateStatus.clean, .hasHooks, .unstable])
    func mergesWhenGitHubSaysItCan(state: MergeStateStatus) {
        #expect(readiness(state).canMerge)
    }

    @Test(arguments: [MergeStateStatus.behind, .blocked, .dirty, .draft, .unknown])
    func doesNotMergeOtherwise(state: MergeStateStatus) {
        #expect(readiness(state).blocker != nil)
    }

    @Test func needsPushAccessAndAnAllowedMethod() {
        #expect(!readiness(.clean, canPush: false).canMerge)
        #expect(!readiness(.clean, methods: []).canMerge)
        // GitHub reports a draft as clean.
        #expect(!MergeReadiness(state: .clean, allowedMethods: [.squash], defaultMethod: .squash, viewerCanPush: true, isDraft: true).canMerge)
    }

    @Test(arguments: [MergeStateStatus.blocked, .behind])
    func bypassesAMissingRequirementWhenGitHubAllows(state: MergeStateStatus) {
        let bypassing = MergeReadiness(state: state, allowedMethods: [.squash], defaultMethod: .squash, viewerCanPush: true, viewerCanBypass: true)

        #expect(!bypassing.canMerge)
        #expect(bypassing.canBypass)
        #expect(!readiness(state).canBypass)
    }

    @Test(arguments: [MergeStateStatus.dirty, .draft, .unknown, .clean])
    func neverBypassesConflictsDraftsOrWhatAlreadyMerges(state: MergeStateStatus) {
        #expect(!MergeReadiness(state: state, allowedMethods: [.squash], defaultMethod: .squash, viewerCanPush: true, viewerCanBypass: true).canBypass)
    }

    @Test func neverBypassesADraftReportedAsBlocked() {
        #expect(!MergeReadiness(
            state: .blocked, allowedMethods: [.squash], defaultMethod: .squash, viewerCanPush: true, isDraft: true, viewerCanBypass: true
        ).canBypass)
    }
}

@Suite struct AutoMergeTests {
    private func readiness(
        state: MergeStateStatus = .blocked, allowed: Bool = true, canEnable: Bool = true, methods: [MergeMethod] = [.squash]
    ) -> MergeReadiness {
        MergeReadiness(
            state: state, allowedMethods: methods, defaultMethod: methods.first ?? .merge, viewerCanPush: true,
            autoMergeAllowed: allowed, viewerCanEnableAutoMerge: canEnable
        )
    }

    @Test func offeredWhenTheRepositoryAllowsItAndGitHubLetsTheViewer() {
        #expect(readiness().canEnableAutoMerge)
    }

    @Test func notOfferedWhenTheRepositoryDisallowsIt() {
        #expect(!readiness(allowed: false).canEnableAutoMerge)
    }

    @Test func notOfferedWhenGitHubSaysTheViewerCannot() {
        #expect(!readiness(canEnable: false).canEnableAutoMerge)
    }

    @Test func notOfferedWithoutAMergeMethod() {
        #expect(!readiness(methods: []).canEnableAutoMerge)
    }

    @Test(arguments: [MergeStateStatus.clean, .hasHooks, .unstable])
    func notOfferedWhenThePullRequestCanMergeNow(state: MergeStateStatus) {
        #expect(!readiness(state: state).canEnableAutoMerge)
    }
}

@Suite struct MergeChoicesTests {
    private let stacked = StackEntry(stackID: "S_1", stackNumber: 1, size: 2, baseRefName: "main", position: 2)

    private func readiness(
        _ state: MergeStateStatus = .clean, methods: [MergeMethod] = [.merge, .squash], canBypass: Bool = false,
        autoMerge: Bool = false, canDisableAutoMerge: Bool = false
    ) -> MergeReadiness {
        MergeReadiness(
            state: state, allowedMethods: methods, defaultMethod: methods.last ?? .merge, viewerCanPush: true,
            viewerCanBypass: canBypass, autoMergeAllowed: autoMerge, viewerCanEnableAutoMerge: autoMerge,
            viewerCanDisableAutoMerge: canDisableAutoMerge
        )
    }

    private func choices(_ readiness: MergeReadiness?, _ pullRequest: PullRequest) -> MergeChoices {
        MergeChoices(readiness: readiness, pullRequest: pullRequest)
    }

    @Test func aPullRequestThatCanMergeOffersTheMethodsThatTheRepositoryAllows() {
        let offered = choices(readiness(), pullRequest(7))
        #expect(offered.canMerge)
        #expect(offered.methods == [.merge, .squash])
        #expect(offered.defaultMethod == .squash)
        #expect(offered.blocker == nil)
        #expect(!offered.canBypass && !offered.canEnableAutoMerge && !offered.canDisableAutoMerge)
    }

    @Test func nothingIsOfferedUntilTheReadinessLoads() {
        let offered = choices(nil, pullRequest(7))
        #expect(!offered.hasChoice)
        #expect(offered.methods.isEmpty)
        #expect(offered.help == "Checking whether this can merge…")
    }

    @Test func aBlockedPullRequestOffersTheBypassOnlyWhenGitHubAllowsIt() {
        #expect(!choices(readiness(.blocked), pullRequest(7)).hasChoice)
        let bypassing = choices(readiness(.blocked, canBypass: true), pullRequest(7))
        #expect(!bypassing.canMerge)
        #expect(bypassing.canBypass)
        #expect(bypassing.help == "A required review or check is missing. You can merge anyway from this menu.")
    }

    @Test func theHelpOmitsTheMenuWhenTheControlHasOneChoice() {
        let bypassing = choices(readiness(.blocked, methods: [.squash], canBypass: true), pullRequest(7))
        #expect(bypassing.help == "A required review or check is missing. You can merge anyway.")
        let autoMerge = choices(readiness(.blocked, methods: [.squash], autoMerge: true), pullRequest(7))
        #expect(autoMerge.help == "A required review or check is missing. You can turn on auto-merge.")
    }

    @Test func aBlockedPullRequestOffersToEnableAutoMergeOrToDisableItOnceItIsOn() {
        let blocked = readiness(.blocked, autoMerge: true, canDisableAutoMerge: true)
        let off = choices(blocked, pullRequest(7))
        #expect(off.canEnableAutoMerge && !off.canDisableAutoMerge)
        let on = choices(blocked, pullRequest(7, autoMerge: .squash))
        #expect(!on.canEnableAutoMerge && on.canDisableAutoMerge)
    }

    @Test func aStackedPullRequestThatCanMergeOffersTheMethodsThatTheRepositoryAllows() {
        let offered = choices(readiness(), pullRequest(7, stack: stacked))
        #expect(offered.canMerge)
        #expect(offered.methods == [.merge, .squash])
        #expect(offered.blocker == nil)
    }

    @Test func aStackedPullRequestOffersNeitherTheBypassNorAutoMerge() {
        let offered = choices(readiness(.blocked, canBypass: true, autoMerge: true), pullRequest(7, stack: stacked))
        #expect(!offered.hasChoice)
        #expect(offered.blocker == "A required review or check is missing.")
    }

    @Test func onlyChoiceReturnsTheChoiceWhenTheControlHasExactlyOne() {
        #expect(choices(readiness(methods: [.squash]), pullRequest(7)).onlyChoice == .merge(.squash))
        #expect(choices(readiness(.blocked, methods: [.squash], canBypass: true), pullRequest(7)).onlyChoice == .mergeWithoutRequirements(.squash))
        let autoMerge = readiness(.blocked, methods: [.squash], autoMerge: true, canDisableAutoMerge: true)
        #expect(choices(autoMerge, pullRequest(7)).onlyChoice == .enableAutoMerge(.squash))
        // Disable Auto-Merge is one choice however many methods the repository allows.
        let twoMethods = readiness(.blocked, autoMerge: true, canDisableAutoMerge: true)
        #expect(choices(twoMethods, pullRequest(7, autoMerge: .squash)).onlyChoice == .disableAutoMerge)
    }

    @Test func onlyChoiceReturnsNilWhenTheControlHasSeveralChoicesOrNone() {
        #expect(choices(readiness(), pullRequest(7)).onlyChoice == nil)
        #expect(choices(readiness(.blocked, autoMerge: true), pullRequest(7)).onlyChoice == nil)
        // The bypass and auto-merge are two choices, even with one method.
        #expect(choices(readiness(.blocked, methods: [.squash], canBypass: true, autoMerge: true), pullRequest(7)).onlyChoice == nil)
        #expect(choices(readiness(.blocked), pullRequest(7)).onlyChoice == nil)
        #expect(choices(nil, pullRequest(7)).onlyChoice == nil)
    }

    @Test func theConfirmationShowsThePullRequestsNumberAndTitleAndSaysTheMergeCantBeUndone() {
        let one = pullRequest(7, title: "Fix the gutter")
        let asked = choices(readiness(.unstable), one).confirmation(of: .squash, bypassing: false, merging: [one])
        #expect(asked.title == "Merge #7 into main?")
        #expect(asked.message == "“Fix the gutter” will be merged. This can't be undone. A check is failing or still running.")
        #expect(asked.action == "Squash and Merge")
    }

    @Test func theConfirmationOfABypassSaysWhatIsUnmet() {
        let one = pullRequest(7, title: "Fix the gutter")
        let asked = choices(readiness(.blocked, canBypass: true), one).confirmation(of: .merge, bypassing: true, merging: [one])
        #expect(asked.title == "Merge #7 without its requirements?")
        #expect(asked.message.hasPrefix("A required review or check is missing. You can bypass this repository's rules"))
        #expect(asked.action == "Create a Merge Commit Anyway")
    }

    @Test func theConfirmationOfAStackListsEveryPullRequestThatMerges() {
        let top = pullRequest(8, stack: stacked)
        let asked = choices(readiness(), top).confirmation(of: .squash, bypassing: false, merging: [pullRequest(7), top])
        #expect(asked.title == "Merge 2 pull requests into main?")
        #expect(asked.message.contains("#7 and #8 will be merged together, all or nothing."))
    }
}

@Suite struct MergeSetTests {
    private func stacked(_ number: Int, position: Int, stack: String = "S1") -> PullRequest {
        pullRequest(number, stack: entry(stack, position: position))
    }

    @Test func aStackedPullRequestMergesWithTheOnesBelowIt() {
        let all = [stacked(12, position: 3), stacked(10, position: 1), stacked(11, position: 2), stacked(20, position: 1, stack: "S2"), pullRequest(30)]
        #expect(all[2].mergeSet(among: all).map(\.number) == [10, 11])
        #expect(all[0].mergeSet(among: all).map(\.number) == [10, 11, 12])
        #expect(all[1].mergeSet(among: all).map(\.number) == [10])
    }

    @Test func aPullRequestOutsideAStackMergesAlone() {
        let single = pullRequest(30)
        #expect(single.mergeSet(among: [single, stacked(10, position: 1)]).map(\.number) == [30])
    }
}
