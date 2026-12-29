import Foundation
import TestSupport
import Testing
@testable import GitHubKit

@Suite struct SignedImageURLTests {
    private let attachment = URL(string: "https://github.com/user-attachments/assets/25addea2")!
    private let repository = RepositoryRef(owner: "octo", name: "demo")

    @Test func readsTheSignedURLFromTheRenderedImage() async throws {
        let stub = StubHTTP()
        stub.enqueue(body: """
            <p dir="auto"><a href="https://private-user-images.githubusercontent.com/1/2.png?jwt=a.b&amp;x=1">\
            <img src="https://private-user-images.githubusercontent.com/1/2.png?jwt=a.b&amp;x=1" alt=""></a></p>
            """)

        let url = try await stub.client.signedImageURL(for: attachment, in: repository)
        #expect(url?.absoluteString == "https://private-user-images.githubusercontent.com/1/2.png?jwt=a.b&x=1")
    }

    @Test func returnsNilWhenGitHubLeavesTheURLUnsigned() async throws {
        let stub = StubHTTP()
        stub.enqueue(body: #"<p><img src="https://github.com/user-attachments/assets/25addea2" alt=""></p>"#)

        #expect(try await stub.client.signedImageURL(for: attachment, in: repository) == nil)
    }
}
