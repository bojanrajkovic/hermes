import Foundation
import System

/// A lock that two processes share through a file. Only one caller across all processes can hold it at a time.
/// The system releases the lock when the process that holds it ends.
struct FileLock: Sendable {
    let url: URL

    /// The lock that the iOS app and its notification extension take to refresh a user's tokens. It's in
    /// their App Group's container. Nil on the Mac, where one process refreshes the tokens.
    static let tokenRefresh: FileLock? = {
        #if os(iOS)
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.coderinserepeat.hermes")
            .map { FileLock(url: $0.appending(path: "token-refresh.lock")) }
        #else
        nil
        #endif
    }()

    /// Waits for the lock, runs `body`, and releases the lock.
    ///
    /// - Throws: `Errno` when the file can't be opened or locked, and what `body` throws.
    func withLock<T>(isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T) async throws -> T {
        #if os(iOS)
        // If an app holds a lock on a file in a shared container when iOS suspends it, iOS ends the app.
        // The activity keeps the app running until the semaphore is signaled.
        let finished = DispatchSemaphore(value: 0)
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Refresh a GitHub token") { isExpired in
            if !isExpired { finished.wait() }
        }
        defer { finished.signal() }
        #endif

        let file = try FileDescriptor.open(url.path, .readWrite, options: .create, permissions: .ownerReadWrite)
        // Closing the file releases the lock.
        defer { try? file.close() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            // `flock` blocks its thread until the other process releases the lock.
            DispatchQueue.global().async {
                let status = flock(file.rawValue, LOCK_EX)
                continuation.resume(with: status == 0 ? .success(()) : .failure(Errno(rawValue: errno)))
            }
        }
        return try await body()
    }
}
