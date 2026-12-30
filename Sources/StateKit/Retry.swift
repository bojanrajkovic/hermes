import Foundation

/// How long a webhook forwarder or a relay connection waits before it starts again after it ends.
public enum Retry {
    /// A forwarder or connection that ran this long was working, so the count of failures in a row
    /// starts over when it ends.
    public static let settledAfter: TimeInterval = 300

    /// Returns how long to wait after `failures` failures in a row. The wait starts at 30 seconds
    /// and doubles each time, up to 30 minutes.
    public static func delay(afterFailures failures: Int) -> TimeInterval {
        min(30 * pow(2, Double(max(failures, 1) - 1)), 1800)
    }
}
