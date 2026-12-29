#if os(iOS) && DEBUG
import Foundation

/// Returns invented steps, logs, and a summary for the requests that a check's page sends. GitHub
/// would reject the demo users' tokens, and the app would then sign the user out. Register this class
/// with `URLProtocol.registerClass(_:)`, so the shared session uses it.
final class DemoChecks: URLProtocol {
    /// The IDs of the invented failed, running, and queued jobs.
    static let failedJob = 101, runningJob = 102, queuedJob = 103
    /// How long the running job has run.
    static let runningSeconds = 260.0

    override class func canInit(with request: URLRequest) -> Bool {
        request.url.flatMap { response(to: $0.path, method: request.httpMethod) } != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let (status, body) = Self.response(to: url.path, method: request.httpMethod),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// Returns the response to a request about a check, or nil for any other request.
    private static func response(to path: String, method: String?) -> (status: Int, body: String)? {
        let parts = path.split(separator: "/")
        if parts.last?.hasPrefix("rerun") == true { return (403, #"{"message": "Must have admin rights to Repository."}"#) }
        if parts.last == "logs" { return (200, log(fails: parts.contains(Substring(String(failedJob))))) }
        if parts.contains("jobs") { return (200, job(isRunning: parts.last == Substring(String(runningJob)))) }
        if parts.contains("check-runs") { return (200, summary) }
        return nil
    }

    /// Builds a job's JSON in GitHub's format. A queued job has no steps yet.
    private static func job(isRunning: Bool) -> String {
        guard isRunning else { return #"{"status": "queued", "steps": []}"# }
        let steps: [(name: String, seconds: Double)] = [
            ("Set up job", 3), ("Check out the repository", 6), ("Restore the build cache", 21), ("Compile", 164),
        ]
        var start = Date.now.addingTimeInterval(-runningSeconds)
        var json = steps.enumerated().map { index, step in
            let end = start.addingTimeInterval(step.seconds)
            defer { start = end }
            return #"{"number": \#(index + 1), "name": "\#(step.name)", "status": "completed", "conclusion": "success", "#
                + #""started_at": "\#(start.formatted(.iso8601))", "completed_at": "\#(end.formatted(.iso8601))"}"#
        }
        json.append(#"{"number": 5, "name": "Run the tests", "status": "in_progress", "started_at": "\#(start.formatted(.iso8601))"}"#)
        json.append(#"{"number": 6, "name": "Upload the test results", "status": "queued"}"#)
        return #"{"status": "in_progress", "steps": [\#(json.joined(separator: ","))]}"#
    }

    /// The report of the check that isn't a GitHub Actions job.
    private static let summary = #"""
        {"output": {"title": "The app grew by 18 KB", "summary": "| File | Before | After |\n|---|---|---|\n| `Hermes` | 24.1 MB | 24.1 MB |\n| `page.js` | 612 KB | 630 KB |\n\n**630 KB** is under the limit of 700 KB for `page.js`.", "text": "The size is measured after compression."}}
        """#

    /// Builds a job's log in GitHub's format, with a timestamp on every line, groups, and ANSI colors.
    private static func log(fails: Bool) -> String {
        let green = "\u{1B}[32m", red = "\u{1B}[31m", dim = "\u{1B}[2m", bold = "\u{1B}[1m", reset = "\u{1B}[0m"
        func passed(_ test: String, _ milliseconds: Int) -> String {
            "\(green)✔\(reset) Test \(test) passed \(dim)after \(milliseconds) ms\(reset)"
        }
        var lines = [
            "Current runner version: '2.338.2'",
            "##[group]Runner Image", "Image: macos-27", "Version: 20261201.4", "##[endgroup]",
            "##[group]Check out the repository", "[command]/usr/bin/git init /Users/runner/work/hermes/hermes",
            "[command]/usr/bin/git -c protocol.version=2 fetch --no-tags --prune --no-recurse-submodules --depth=1 origin +refs/heads/main:refs/remotes/origin/main",
            "##[endgroup]",
            "##[group]Restore the build cache", "Cache hit for: swift-build-macos-27-5e0d1c", "Cache size: 412 MB", "##[endgroup]",
            "##[group]Compile", "##[command]swift build --build-tests",
        ]
        lines += ["GitHubKit", "StateKit", "DiffKit", "HermesUI", "ChecksUI", "DiffUI", "MobileShell"].enumerated().map {
            "[\(($0 + 1) * 31)/217] Compiling \($1)"
        }
        lines += [
            "##[warning]Sources/StateKit/Polling.swift:41:9: variable 'delay' was never mutated; consider changing to 'let' constant",
            "Build complete! (164.02 sec)", "##[endgroup]",
            "##[group]Run the tests", "##[command]swift test --skip-build", "\(bold)Suite ReviewThreadTests started\(reset)",
            passed("aDeliveryNamesItsThread()", 4), passed("aThreadOffScreenDoesNotReload()", 11),
        ]
        if fails {
            lines += [
                "\(red)✘\(reset) Test aResolvedThreadReloadsOnce() recorded an issue at ReviewThreadTests.swift:88:9",
                "##[error]Tests/StateKitTests/ReviewThreadTests.swift:88:9: Expectation failed: (reloads → 2) == 1. The store reloaded the thread twice, once for the delivery and once for the poll.",
                "\(red)✘\(reset) Test aResolvedThreadReloadsOnce() failed \(dim)after 38 ms with 1 issue\(reset)",
            ]
        } else {
            lines.append(passed("aResolvedThreadReloadsOnce()", 38))
        }
        lines += ["##[endgroup]", "##[group]Upload the test results", "Uploaded results.xml (48 KB)", "##[endgroup]"]
        if fails { lines.append("##[error]Process completed with exit code 1.") }
        lines.append("Cleaning up orphan processes")

        let start = Date.now.addingTimeInterval(-600)
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return lines.enumerated().map { index, line in
            "\(start.addingTimeInterval(Double(index) * 4.127).formatted(format)) \(line)"
        }.joined(separator: "\n") + "\n"
    }
}
#endif
