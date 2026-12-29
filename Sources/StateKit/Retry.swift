import Foundation

/// How long a webhook forwarder or a relay connection waits before it starts again after it ends.
public enum Retry {
    /// One that ran this long was working, so its end is not counted with earlier ones.
    public static let settledAfter: TimeInterval = 300

    /// The wait after `failures` ends in a row: 30 seconds, doubling to 30 minutes at most.
    public static func delay(afterFailures failures: Int) -> TimeInterval {
        min(30 * pow(2, Double(max(failures, 1) - 1)), 1800)
    }
}
