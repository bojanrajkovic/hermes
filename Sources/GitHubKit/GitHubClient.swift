import Foundation
import os

/// A GitHub API client for github.com.
///
/// Create one at launch and share it. The token is read on first use and kept
/// until GitHub rejects it with HTTP 401; the next call reads it again. A client
/// made for a `TokenStore` requests the token from the store before every request,
/// because the store's tokens expire.
///
/// Every method throws `GitHubError`, plus `URLError` for network failures and
/// `CancellationError` when its task is cancelled.
public actor GitHubClient {
    static let api = URL(string: "https://api.github.com")!

    private let session: URLSession
    private let tokenProvider: @Sendable () async throws -> String
    /// Reports a token that GitHub rejected with HTTP 401. When this closure is set, the
    /// client calls `tokenProvider` before every request. When it is nil, the client caches
    /// the token that `tokenProvider` returns.
    private let reportRejected: (@Sendable (String) async -> Void)?
    private var token: Task<String, any Error>?
    /// Set when GitHub asks for a back-off of a few minutes or less. Every request waits for it.
    private var pausedUntil: Date?

    /// - Parameters:
    ///   - session: The session used for every request.
    ///   - token: Returns the token to authenticate with.
    public init(session: URLSession = .shared, token: @escaping @Sendable () async throws -> String) {
        self.session = session
        self.tokenProvider = token
        self.reportRejected = nil
    }

    /// Creates a client that authenticates as a user signed in on this device.
    ///
    /// The client requests an access token from `tokens` before every request, so the
    /// store can refresh a token that is about to expire. When GitHub rejects a token with HTTP 401,
    /// the request fails and the client has the store refresh the user's tokens.
    /// When the store has signed the user out, every request throws
    /// `GitHubError.signedOut`.
    public init(session: URLSession = .shared, login: String, tokens: TokenStore) {
        self.session = session
        self.tokenProvider = { try await tokens.accessToken(for: login) }
        self.reportRejected = { await tokens.replace(rejected: $0, for: login) }
    }

    #if os(macOS)
    /// Creates a client that authenticates with the token from `gh auth token`.
    public init(session: URLSession = .shared) {
        self.init(session: session, token: GitHubAuth.token)
    }
    #endif

    // MARK: REST

    /// Sends a REST `GET` and returns the response body.
    ///
    /// - Parameters:
    ///   - path: Path and query below `https://api.github.com`, such as `/user`.
    ///   - accept: The `Accept` header, which selects the representation.
    /// - Throws: `GitHubError.rateLimited` when the rate limit is used up,
    ///   `GitHubError.http` for any other non-success status.
    public func get(_ path: String, accept: String = "application/vnd.github+json") async throws -> Data {
        guard let url = URL(string: path, relativeTo: Self.api) else {
            throw GitHubError.http(status: 400, message: "Invalid path: \(path)")
        }
        var request = URLRequest(url: url)
        // GitHub marks REST responses cacheable for 60 seconds, which would
        // make a caller that polls for a change see stale data.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(accept, forHTTPHeaderField: "Accept")
        return try await send(request).data
    }

    /// Sends a REST `GET` and decodes the JSON response.
    ///
    /// - Throws: As `get(_:accept:)`, plus `GitHubError.decoding` when the
    ///   response does not match `type`.
    public func get<T: Decodable & Sendable>(_ path: String, as type: T.Type) async throws -> T {
        try Self.decode(type, from: try await get(path))
    }

    /// Sends a REST `POST` with no body and returns the response body.
    ///
    /// - Throws: As `get(_:accept:)`.
    @discardableResult
    public func post(_ path: String) async throws -> Data {
        guard let url = URL(string: path, relativeTo: Self.api) else {
            throw GitHubError.http(status: 400, message: "Invalid path: \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        return try await send(request).data
    }

    /// Sends a REST `POST` with a JSON body and returns the response body.
    ///
    /// - Throws: As `get(_:accept:)`.
    @discardableResult
    public func post(_ path: String, body: some Encodable & Sendable) async throws -> Data {
        try await send("POST", path, body: body)
    }

    /// Sends a REST `PUT` with a JSON body and returns the response body.
    ///
    /// - Throws: As `get(_:accept:)`.
    @discardableResult
    public func put(_ path: String, body: some Encodable & Sendable) async throws -> Data {
        try await send("PUT", path, body: body)
    }

    private func send(_ method: String, _ path: String, body: some Encodable & Sendable) async throws -> Data {
        guard let url = URL(string: path, relativeTo: Self.api) else {
            throw GitHubError.http(status: 400, message: "Invalid path: \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await send(request).data
    }

    // MARK: GraphQL

    /// Runs a GraphQL query or mutation and decodes its `data` object.
    ///
    /// - Parameters:
    ///   - query: The GraphQL document.
    ///   - variables: Values for the document's variables.
    ///   - type: The shape of the response's `data` object.
    /// - Throws: `GitHubError.graphQL` when the response has errors, even
    ///   alongside partial data. `GitHubError.rateLimited`, `GitHubError.http`,
    ///   and `GitHubError.decoding` as for REST.
    public func graphQL<T: Decodable & Sendable>(
        _ query: String,
        variables: [String: JSONValue] = [:],
        as type: T.Type
    ) async throws -> T {
        try await run(GraphQLRequest(query: query, variables: variables))
    }

    func run<T: Decodable & Sendable>(_ graphQLRequest: GraphQLRequest) async throws -> T {
        var request = URLRequest(url: Self.api.appending(path: "graphql"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Sorted, so a request encodes to the same bytes every time: dictionary order varies between encodes.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        request.httpBody = try encoder.encode(graphQLRequest)

        let (data, response) = try await send(request)
        return try Self.decodeGraphQL(T.self, from: data, rateLimitReset: Self.rateLimitReset(response, now: .now))
    }

    // MARK: Transport

    private func send(_ original: URLRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        let (data, response) = try await perform(original) { request in
            let (data, response) = try await self.session.data(for: request)
            return (data, response, data, data.count)
        }
        return (data, response)
    }

    /// Sends a request and saves the response body to a file, for a body too large to hold in memory.
    ///
    /// - Parameter progress: A closure that the client calls as the body arrives. Its arguments
    ///   are the number of bytes received so far and the body's size, which is nil when the
    ///   server doesn't send it.
    /// - Returns: The file's URL in the temporary directory. The caller deletes the file.
    /// - Throws: As `get(_:accept:)`.
    func download(_ original: URLRequest, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL {
        try await perform(original) { request in
            let (file, response) = try await self.session.download(for: request, delegate: DownloadProgress(report: progress))
            // GitHub sends an error as a short JSON body, which `error(for:body:now:)` reads.
            let isError = (response as? HTTPURLResponse).map { !(200..<300).contains($0.statusCode) } ?? true
            defer { if isError { try? FileManager.default.removeItem(at: file) } }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return (file, response, isError ? (try? Data(contentsOf: file)) ?? Data() : Data(), size)
        }.result
    }

    /// Authenticates and sends a request, and handles a rejected token, a rate limit, or an error
    /// status in the response.
    ///
    /// - Parameter transfer: Sends the request. It returns the transfer's result, the response,
    ///   the body for `error(for:body:now:)` to read, and the body's size in bytes. The body can be
    ///   empty when the status is a success.
    private func perform<Result: Sendable>(
        _ original: URLRequest, transfer: (URLRequest) async throws -> (Result, URLResponse, Data, Int)
    ) async throws -> (result: Result, response: HTTPURLResponse) {
        // GitHub asks clients to send nothing until a secondary limit's retry-after passes.
        while let pausedUntil, pausedUntil > .now {
            try await Task.sleep(for: .seconds(pausedUntil.timeIntervalSinceNow))
        }
        var request = original
        let bearer = try await currentToken()
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Hermes", forHTTPHeaderField: "User-Agent")

        let started = ContinuousClock.now
        let result: Result, urlResponse: URLResponse, body: Data, bytes: Int
        do {
            (result, urlResponse, body, bytes) = try await transfer(request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            Self.log.error("\(Self.describe(original), privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        guard let response = urlResponse as? HTTPURLResponse else {
            throw GitHubError.http(status: 0, message: "Not an HTTP response")
        }

        if response.statusCode == 401 {
            token = nil
            await reportRejected?(bearer)
        }
        let error = Self.error(for: response, body: body, now: .now)
        Self.logResponse(original, response, bytes: bytes, elapsed: ContinuousClock.now - started, error: error)
        if case .rateLimited(let resetAt) = error, resetAt.timeIntervalSinceNow <= 300 {
            pausedUntil = max(pausedUntil ?? resetAt, resetAt)
        }
        if let error { throw error }
        return (result, response)
    }

    // MARK: Logging

    private static let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "github")

    /// One line per request: what it was, its status, size, and time, and the rate limit headers.
    /// Watch with `log stream --predicate 'subsystem == "com.coderinserepeat.hermes" AND category == "github"'`.
    private static func logResponse(
        _ request: URLRequest, _ response: HTTPURLResponse, bytes: Int, elapsed: Duration, error: GitHubError?
    ) {
        func header(_ name: String) -> String { response.value(forHTTPHeaderField: name) ?? "-" }
        let milliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        let line = "\(describe(request)) → \(response.statusCode), \(bytes) bytes, \(milliseconds) ms; "
            + "\(header("x-ratelimit-resource")) used \(header("x-ratelimit-used")), remaining \(header("x-ratelimit-remaining"))"
            + (response.value(forHTTPHeaderField: "retry-after").map { ", retry-after \($0)s" } ?? "")
        if let error {
            log.error("\(line, privacy: .public) — \(String(describing: error), privacy: .public)")
        } else {
            log.notice("\(line, privacy: .public)")
        }
    }

    /// The method and path, and for GraphQL the start of the query and its search string or IDs count.
    private static func describe(_ request: URLRequest) -> String {
        let method = request.httpMethod ?? "GET"
        let path = request.url.map { $0.path + ($0.query.map { "?\($0)" } ?? "") } ?? "?"
        guard let body = request.httpBody, let graphQL = try? JSONDecoder().decode(LoggedGraphQL.self, from: body) else {
            return "\(method) \(path)"
        }
        let query = graphQL.query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var detail = String(query.prefix(70))
        if let search = graphQL.variables?.q { detail += " q=\"\(search)\"" }
        if let ids = graphQL.variables?.ids { detail += " ids=\(ids.count)" }
        if let after = graphQL.variables?.after { detail += " after=\(after)" }
        return "GraphQL \(detail)"
    }

    private struct LoggedGraphQL: Decodable {
        struct Variables: Decodable {
            let q: String?
            let ids: [String]?
            let after: String?
        }
        let query: String
        let variables: Variables?
    }

    /// Concurrent first calls share one read of the token: reading it starts
    /// `gh`, and maybe a login shell before it.
    private func currentToken() async throws -> String {
        guard reportRejected == nil else { return try await tokenProvider() }
        if let token { return try await token.value }
        let read = Task { [tokenProvider] in try await tokenProvider() }
        token = read
        do {
            return try await read.value
        } catch {
            if token == read { token = nil }
            throw error
        }
    }

    // MARK: Response handling

    /// The error a response stands for, or nil when it succeeded.
    static func error(for response: HTTPURLResponse, body: Data, now: Date) -> GitHubError? {
        let status = response.statusCode
        guard !(200..<300).contains(status) else { return nil }

        let limited = response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0"
            || response.value(forHTTPHeaderField: "retry-after") != nil
        if (status == 403 || status == 429) && limited {
            return .rateLimited(resetAt: rateLimitReset(response, now: now))
        }

        // GitHub returns an error's reason in a top-level `message`, except for a stack merge
        // request, where the reason is in `details.message`.
        struct Message: Decodable { let message: String }
        struct Detailed: Decodable { let details: Message }
        let message = (try? JSONDecoder().decode(Message.self, from: body))?.message
            ?? (try? JSONDecoder().decode(Detailed.self, from: body))?.details.message
        return .http(status: status, message: message ?? "")
    }

    /// When requests succeed again: `retry-after` for a secondary limit,
    /// `x-ratelimit-reset` for the primary one, a minute from `now` when
    /// GitHub sent neither.
    static func rateLimitReset(_ response: HTTPURLResponse, now: Date) -> Date {
        if let seconds = response.value(forHTTPHeaderField: "retry-after").flatMap(TimeInterval.init) {
            return now.addingTimeInterval(seconds)
        }
        if let epoch = response.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(TimeInterval.init) {
            return Date(timeIntervalSince1970: epoch)
        }
        return now.addingTimeInterval(60)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw GitHubError.decoding(description: String(describing: error))
        }
    }

    /// Decodes the `data` object of a GraphQL response.
    ///
    /// - Parameter rateLimitReset: The reset time to report when the errors
    ///   say the rate limit is used up. GraphQL reports that with HTTP 200.
    static func decodeGraphQL<T: Decodable>(_ type: T.Type, from data: Data, rateLimitReset: Date) throws -> T {
        // Errors first: with partial data, decoding `T` would fail and hide them.
        if let errors = try decode(GraphQLErrors.self, from: data).errors, !errors.isEmpty {
            if errors.contains(where: { $0.type == "RATE_LIMITED" }) {
                throw GitHubError.rateLimited(resetAt: rateLimitReset)
            }
            throw GitHubError.graphQL(errors)
        }
        return try decode(GraphQLData<T>.self, from: data).data
    }
}

/// A GraphQL document with its variables: the body of a GraphQL request.
struct GraphQLRequest: Sendable, Equatable, Encodable {
    let query: String
    let variables: [String: JSONValue]
}

private struct GraphQLErrors: Decodable { let errors: [GraphQLError]? }
private struct GraphQLData<T: Decodable>: Decodable { let data: T }

/// A GraphQL connection, with the parts the queries ask for.
struct Connection<Node: Decodable & Sendable>: Decodable, Sendable {
    struct PageInfo: Codable, Sendable {
        let hasNextPage: Bool
        let endCursor: String?
    }

    let nodes: [Node]
    let pageInfo: PageInfo?
    let totalCount: Int?

    /// Where the next page starts. Nil on the last page.
    var nextCursor: String? { pageInfo?.hasNextPage == true ? pageInfo?.endCursor : nil }
}

/// Models write the GraphQL shape their decoders read, so the store's cache needs no second format.
extension Connection: Encodable where Node: Encodable {
    init(_ nodes: [Node]) {
        self.init(nodes: nodes, pageInfo: nil, totalCount: nil)
    }
}

/// GraphQL's `{ totalCount }`.
struct TotalCount: Codable {
    let totalCount: Int
}

/// Reports how many bytes of a download have arrived. `URLSession.download(for:delegate:)` doesn't
/// call a delegate's download methods, so this observes the task's byte counts instead.
private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Int64, Int64?) -> Void
    /// `urlSession(_:didCreateTask:)` sets this once, before the task starts.
    private var observation: NSKeyValueObservation?

    init(report: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.observe(\.countOfBytesReceived) { [report] task, _ in
            // The expected count is -1 when the server doesn't send a length.
            let total = task.countOfBytesExpectedToReceive
            report(task.countOfBytesReceived, total > 0 ? total : nil)
        }
    }
}
