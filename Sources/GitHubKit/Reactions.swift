import Foundation

/// The eight reactions that GitHub supports, in GitHub's order.
public enum ReactionKind: String, Sendable, Hashable, Codable, CaseIterable {
    case thumbsUp = "THUMBS_UP"
    case thumbsDown = "THUMBS_DOWN"
    case laugh = "LAUGH"
    case hooray = "HOORAY"
    case confused = "CONFUSED"
    case heart = "HEART"
    case rocket = "ROCKET"
    case eyes = "EYES"

    public var emoji: String {
        switch self {
        case .thumbsUp: "👍"
        case .thumbsDown: "👎"
        case .laugh: "😄"
        case .hooray: "🎉"
        case .confused: "😕"
        case .heart: "❤️"
        case .rocket: "🚀"
        case .eyes: "👀"
        }
    }

    /// The name for menus, tooltips, and VoiceOver.
    public var name: String {
        switch self {
        case .thumbsUp: "Thumbs Up"
        case .thumbsDown: "Thumbs Down"
        case .laugh: "Laugh"
        case .hooray: "Hooray"
        case .confused: "Confused"
        case .heart: "Heart"
        case .rocket: "Rocket"
        case .eyes: "Eyes"
        }
    }
}

/// The reactions of one kind on a description, a comment, or a review.
public struct ReactionGroup: Sendable, Hashable {
    public let kind: ReactionKind
    /// The number of users who reacted, including the viewer.
    public var count: Int
    public var viewerHasReacted: Bool

    public init(kind: ReactionKind, count: Int, viewerHasReacted: Bool) {
        self.kind = kind
        self.count = count
        self.viewerHasReacted = viewerHasReacted
    }
}

extension ReactionGroup: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind = "content"
        case viewerHasReacted, reactors
    }

    private struct Reactors: Codable { let totalCount: Int }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(ReactionKind.self, forKey: .kind)
        count = try container.decode(Reactors.self, forKey: .reactors).totalCount
        viewerHasReacted = try container.decode(Bool.self, forKey: .viewerHasReacted)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(Reactors(totalCount: count), forKey: .reactors)
        try container.encode(viewerHasReacted, forKey: .viewerHasReacted)
    }
}

extension [ReactionGroup] {
    /// Returns the groups with the viewer's `toggled` reaction added, or removed if the viewer
    /// already has it. The result omits groups with a count of 0 and is in GitHub's order.
    public func toggling(_ toggled: ReactionKind) -> [ReactionGroup] {
        ReactionKind.allCases.compactMap { kind in
            var group = first { $0.kind == kind } ?? ReactionGroup(kind: kind, count: 0, viewerHasReacted: false)
            if kind == toggled {
                group.viewerHasReacted.toggle()
                group.count += group.viewerHasReacted ? 1 : -1
            }
            return group.count > 0 ? group : nil
        }
    }
}

extension KeyedDecodingContainer {
    /// Decodes a `reactionGroups` field. GitHub returns a group for each of the eight kinds, so
    /// this drops the groups with a count of 0. It decodes null as an empty array, because
    /// GitHub's schema allows null for the field.
    func decodeReactions(forKey key: Key) throws -> [ReactionGroup] {
        (try decode([ReactionGroup]?.self, forKey: key) ?? []).filter { $0.count > 0 }
    }
}

extension GitHubClient {
    /// Adds the viewer's reaction to a pull request, an issue, a comment, or a review. If the
    /// viewer already has that reaction, nothing changes.
    ///
    /// - Parameter subjectID: The node ID of the pull request, issue, comment, or review.
    /// - Returns: The subject's reactions as GitHub stored them.
    /// - Throws: `GitHubError.graphQL` when GitHub refuses the reaction. Other `GitHubError`
    ///   cases as for any request.
    public func addReaction(_ kind: ReactionKind, to subjectID: String) async throws -> [ReactionGroup] {
        try await changeReaction("addReaction", input: "AddReactionInput", kind, on: subjectID)
    }

    /// Removes the viewer's reaction from a pull request, an issue, a comment, or a review.
    ///
    /// - Parameter subjectID: The node ID of the pull request, issue, comment, or review.
    /// - Returns: The subject's reactions as GitHub stored them.
    /// - Throws: `GitHubError.graphQL` when GitHub refuses the removal, for example because the
    ///   viewer doesn't have that reaction. Other `GitHubError` cases as for any request.
    public func removeReaction(_ kind: ReactionKind, from subjectID: String) async throws -> [ReactionGroup] {
        try await changeReaction("removeReaction", input: "RemoveReactionInput", kind, on: subjectID)
    }

    private func changeReaction(
        _ mutation: String, input type: String, _ kind: ReactionKind, on subjectID: String
    ) async throws -> [ReactionGroup] {
        let query = "mutation($input: \(type)!) { result: \(mutation)(input: $input) { \(reactionFields) } }"
        let input: JSONValue = .object(["subjectId": .string(subjectID), "content": .string(kind.rawValue)])
        return try await graphQL(query, variables: ["input": input], as: Changed.self).result.reactions
    }

    private struct Changed: Decodable, Sendable {
        struct Result: Decodable, Sendable {
            let reactions: [ReactionGroup]

            private enum CodingKeys: String, CodingKey { case reactionGroups }

            init(from decoder: any Decoder) throws {
                reactions = try decoder.container(keyedBy: CodingKeys.self).decodeReactions(forKey: .reactionGroups)
            }
        }
        let result: Result
    }
}
