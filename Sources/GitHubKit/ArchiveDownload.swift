import Foundation

extension GitHubClient {
    /// Downloads a repository's files at a commit as a zip archive. GitHub puts the files
    /// under one top directory, named after the repository and the commit.
    ///
    /// - Parameters:
    ///   - commit: The commit's full object ID.
    ///   - progress: A closure that the client calls as the archive arrives. Its arguments are the
    ///     number of bytes received so far and the archive's size, which is nil when GitHub
    ///     doesn't send it.
    /// - Returns: The archive's URL in the temporary directory. The caller deletes the file.
    /// - Throws: `GitHubError.http` with status 404 when the user can't read the repository
    ///   or it doesn't have the commit.
    public func downloadArchive(
        repository: RepositoryRef, commit: String, progress: @escaping @Sendable (Int64, Int64?) -> Void = { _, _ in }
    ) async throws -> URL {
        // GitHub redirects to a download URL that works for a few minutes, and the session follows the redirect.
        try await download(URLRequest(url: Self.api.appending(path: "repos/\(repository.owner)/\(repository.name)/zipball/\(commit)")), progress: progress)
    }
}

/// The iOS app's setting for downloading a repository's archive.
public enum ArchiveSettings {
    /// The `UserDefaults` key of a Boolean setting. When the setting is true, the app downloads an
    /// archive over cellular data, a personal hotspot, or a network in Low Data Mode. An unset key
    /// reads as false.
    public static let allowsCellularKey = "archive.allowsCellular"
    /// The repository size, in kilobytes, below which the app downloads the archive early. The
    /// value is 100 MB. See `Repository.downloadsArchiveEarly`.
    public static let earlyDownloadLimit = 100_000
}

extension Repository {
    /// Whether the iOS app downloads the repository's archive when the page of one of its pull
    /// requests opens, before the user opens that pull request's files. True when GitHub reports the
    /// repository as smaller than `ArchiveSettings.earlyDownloadLimit`. The size that GitHub reports
    /// includes the history, so the archive of one commit is usually smaller. A larger repository,
    /// or one with no reported size, downloads when the files open.
    public var downloadsArchiveEarly: Bool {
        diskUsage.map { $0 < ArchiveSettings.earlyDownloadLimit } ?? false
    }
}

/// The state of the device's network, as `NWPath` reports it.
public struct NetworkConditions: Equatable, Sendable {
    /// Whether the device can reach the internet.
    public var isOnline: Bool
    /// Whether the network bills by use: cellular data or a personal hotspot.
    public var isExpensive: Bool
    /// Whether the user turned on Low Data Mode for the network.
    public var isConstrained: Bool

    public init(isOnline: Bool, isExpensive: Bool, isConstrained: Bool) {
        self.isOnline = isOnline
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }
}

/// Whether the app downloads a repository's archive when a pull request opens.
public enum ArchiveDownloadDecision: Equatable, Sendable {
    /// Why the app waits for the user to ask for the download.
    public enum Reason: Equatable, Sendable {
        case offline
        /// Cellular data or a personal hotspot.
        case cellular
        case lowDataMode
    }

    case download
    case wait(Reason)

    /// Decides whether the app downloads on `network`. The app downloads on Wi-Fi and Ethernet.
    /// On cellular data, on a personal hotspot, and in Low Data Mode, it downloads only when the
    /// user's setting allows it.
    ///
    /// - Parameter allowsCellular: The setting stored under `ArchiveSettings.allowsCellularKey`.
    public init(network: NetworkConditions, allowsCellular: Bool) {
        if !network.isOnline {
            self = .wait(.offline)
        } else if allowsCellular {
            self = .download
        } else if network.isExpensive {
            self = .wait(.cellular)
        } else if network.isConstrained {
            self = .wait(.lowDataMode)
        } else {
            self = .download
        }
    }
}
