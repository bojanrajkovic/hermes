import Foundation

/// What the Merge control offers for one open pull request: merging now, merging past unmet
/// requirements, and turning auto-merge on or off. The Mac's Merge button and the iOS Merge
/// menu both show these choices.
public struct MergeChoices: Hashable, Sendable {
    /// The merge methods that the repository allows, in GitHub's order. Empty until the
    /// readiness loads.
    public let methods: [MergeMethod]
    /// The method that GitHub preselects for the viewer. Nil until the readiness loads.
    public let defaultMethod: MergeMethod?
    /// Whether the pull request can merge now with one of `methods`.
    public let canMerge: Bool
    /// Whether the viewer can merge past a missing review or check, or a branch behind its base.
    public let canBypass: Bool
    public let canEnableAutoMerge: Bool
    public let canDisableAutoMerge: Bool
    /// Why the pull request can't merge now. Nil when it can, and until the readiness loads.
    public let blocker: String?

    private let isLoaded: Bool
    private let pullRequest: PullRequest
    /// True when a check that isn't required is failing or still running. GitHub allows the merge anyway.
    private let hasUnfinishedCheck: Bool

    /// - Parameters:
    ///   - readiness: What GitHub says about merging the pull request. Nil until it loads.
    ///   - mergesStacks: Whether this app can merge a stacked pull request. GitHub refuses the
    ///     ordinary merge call for a stacked pull request, and only the Mac can run `gh stack merge`.
    public init(readiness: MergeReadiness?, pullRequest: PullRequest, mergesStacks: Bool) {
        let isStacked = pullRequest.stack != nil
        self.pullRequest = pullRequest
        isLoaded = readiness != nil
        methods = readiness?.allowedMethods ?? []
        defaultMethod = readiness?.defaultMethod
        hasUnfinishedCheck = readiness?.state == .unstable

        let needsMac = isStacked && !mergesStacks
        canMerge = readiness?.canMerge == true && !needsMac
        // `gh stack merge` can't bypass a rule or wait until a rule is met, so a stacked pull request offers no bypass and no auto-merge.
        canBypass = readiness?.canBypass == true && !isStacked
        canEnableAutoMerge = readiness?.canEnableAutoMerge == true && !isStacked && pullRequest.autoMergeMethod == nil
        canDisableAutoMerge = pullRequest.autoMergeMethod != nil && readiness?.viewerCanDisableAutoMerge == true
        blocker = readiness?.blocker ?? (needsMac && isLoaded ? "Only Hermes on a Mac can merge a stacked pull request." : nil)
    }

    /// Whether the control has a choice to offer.
    public var hasChoice: Bool { canMerge || canBypass || canEnableAutoMerge || canDisableAutoMerge }

    /// One sentence about what the control does now, or why it does nothing.
    public var help: String {
        guard isLoaded else { return "Checking whether this can merge…" }
        guard let blocker else { return defaultMethod.map { "\($0.title) (the repository's default)" } ?? "" }
        if canBypass { return "\(blocker) You can merge anyway from this menu." }
        if canEnableAutoMerge { return "\(blocker) You can turn on auto-merge from this menu." }
        return blocker
    }

    /// The question that the app asks before it merges, because a merge can't be undone.
    public struct Confirmation: Hashable, Sendable {
        public let title: String
        public let message: String
        /// The label of the button that merges.
        public let action: String
    }

    /// Returns the confirmation for a merge with `method`.
    ///
    /// - Parameters:
    ///   - bypassing: Whether the merge goes past unmet requirements.
    ///   - merged: The pull requests that merge together, bottom of the stack first. For a
    ///     stacked pull request, they are the stack's lower members and then the pull request
    ///     itself. For any other pull request, they are only that pull request.
    public func confirmation(of method: MergeMethod, bypassing: Bool, merging merged: [PullRequest]) -> Confirmation {
        if bypassing {
            let reason = blocker.map { "\($0) " } ?? ""
            return Confirmation(
                title: "Merge #\(pullRequest.number) without its requirements?",
                message: "\(reason)You can bypass this repository's rules, so “\(pullRequest.title)” will be merged anyway. This can't be undone.",
                action: "\(method.title) Anyway"
            )
        }
        let warning = hasUnfinishedCheck ? " A check is failing or still running." : ""
        guard merged.count > 1 else {
            return Confirmation(
                title: "Merge #\(pullRequest.number) into \(pullRequest.baseRefName)?",
                message: "“\(pullRequest.title)” will be merged. This can't be undone.\(warning)",
                action: method.title
            )
        }
        let numbers = merged.map { "#\($0.number)" }.formatted(.list(type: .and))
        return Confirmation(
            title: "Merge \(merged.count) pull requests into \(merged[0].baseRefName)?",
            message: "This pull request is part of a stack. \(numbers) will be merged together, all or nothing. This can't be undone.\(warning)",
            action: method.title
        )
    }
}
