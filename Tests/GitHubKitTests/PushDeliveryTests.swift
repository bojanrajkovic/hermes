import Foundation
import GitHubKit
import os
import Testing
import UserNotifications

@Test("A push that isn't a relay's alert is delivered once, with its own text")
func deliversTheOriginalOnce() {
    let original = UNMutableNotificationContent()
    original.title = "New comment"
    original.body = "Open Hermes to see it."
    let delivered = OSAllocatedUnfairLock(initialState: [String]())

    let delivery = PushDelivery(of: original) { content in
        let text = "\(content.title): \(content.body)"
        delivered.withLock { $0.append(text) }
    }
    // iOS can report that the extension ran out of time even after the delivery.
    delivery.finish()

    #expect(delivered.withLock { $0 } == ["New comment: Open Hermes to see it."])
}
