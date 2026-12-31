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

    /// - Parameter readiness: What GitHub says about merging the pull request. Nil until it loads.
    public init(readiness: MergeReadiness?, pullRequest: PullRequest) {
        let isStacked = pullRequest.stack != nil
        self.pullRequest = pullRequest
        isLoaded = readiness != nil
        methods = readiness?.allowedMethods ?? []
        defaultMethod = readiness?.defaultMethod
        hasUnfinishedCheck = readiness?.state == .unstable

        canMerge = readiness?.canMerge == true
        // The bypass and auto-merge are off for a stacked pull request. GitHub doesn't auto-merge
        // a stack, and it bypasses rules only when the stack's bottom pull request merges alone.
        canBypass = readiness?.canBypass == true && !isStacked
        canEnableAutoMerge = readiness?.canEnableAutoMerge == true && !isStacked && pullRequest.autoMergeMethod == nil
        canDisableAutoMerge = pullRequest.autoMergeMethod != nil && readiness?.viewerCanDisableAutoMerge == true
        blocker = readiness?.blocker
    }

    /// Whether the control has a choice to offer.
    public var hasChoice: Bool { canMerge || canBypass || canEnableAutoMerge || canDisableAutoMerge }

    /// One thing that the Merge control can do.
    public enum Choice: Hashable, Sendable {
        case merge(MergeMethod)
        /// Merges past unmet requirements.
        case mergeWithoutRequirements(MergeMethod)
        case enableAutoMerge(MergeMethod)
        case disableAutoMerge

        /// The choice's title on a button.
        public var title: String {
            switch self {
            case .merge(let method): method.title
            case .mergeWithoutRequirements: "Merge Without Requirements"
            case .enableAutoMerge: "Enable Auto-Merge"
            case .disableAutoMerge: "Disable Auto-Merge"
            }
        }
    }

    /// The control's only choice, or nil when the control has several choices or none. A view can
    /// show that choice as a button instead of a menu.
    public var onlyChoice: Choice? {
        var all: [Choice] = []
        if canMerge { all += methods.map(Choice.merge) } else if canBypass { all += methods.map(Choice.mergeWithoutRequirements) }
        if canEnableAutoMerge { all += methods.map(Choice.enableAutoMerge) } else if canDisableAutoMerge { all.append(.disableAutoMerge) }
        return all.count == 1 ? all[0] : nil
    }

    /// One sentence about what the control does now, or why it does nothing.
    public var help: String {
        guard isLoaded else { return "Checking whether this can merge…" }
        guard let blocker else { return defaultMethod.map { "\($0.title) (the repository's default)" } ?? "" }
        // The control is a button when it has exactly one choice, so the help text omits "from this menu".
        let place = onlyChoice == nil ? " from this menu" : ""
        if canBypass { return "\(blocker) You can merge anyway\(place)." }
        if canEnableAutoMerge { return "\(blocker) You can turn on auto-merge\(place)." }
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

extension PullRequest {
    /// Returns the pull requests that merge when this pull request merges, bottom first.
    /// For a stacked pull request, they are the open stack members below it and then the pull
    /// request itself. Any other pull request merges alone.
    ///
    /// - Parameter pullRequests: The open pull requests to search for the stack's members.
    public func mergeSet(among pullRequests: [PullRequest]) -> [PullRequest] {
        guard let entry = stack else { return [self] }
        let below = pullRequests
            .filter { $0.stack?.stackID == entry.stackID && ($0.stack?.position ?? 0) < entry.position }
            .sorted { ($0.stack?.position ?? 0) < ($1.stack?.position ?? 0) }
        return below + [self]
    }
}
