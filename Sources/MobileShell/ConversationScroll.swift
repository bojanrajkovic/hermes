#if os(iOS)
import HermesUI
import MarkdownUI
import SwiftUI

/// The scroll view of a pull request page or an issue page. It creates its rows lazily, so a comment takes a web
/// view from the pool only when the comment is near the screen. All the comments on a page share one pool.
struct ConversationScroll<Content: View>: View {
    /// How many comments the page has, including the description.
    let commentCount: Int
    @ViewBuilder let content: Content
    /// The width of the rows. Zero until the first layout.
    @State private var width: CGFloat = 0
    @State private var heights = MarkdownHeights()
    @State private var webViews = MarkdownWebViewPool()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.cardPadding) {
                // The estimated height of a comment depends on the width.
                if width > 0 { content }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding()
            .frame(maxWidth: Theme.conversationMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .environment(\.conversationText, ConversationTextSpace(heights: heights, width: width - 2 * Theme.cardPadding))
        .environment(\.markdownWebViewPool, webViews)
        .task(id: commentCount) { await webViews.warm(for: commentCount) }
    }
}

/// The width of the comments' text on a page, and the measured heights of that text.
private struct ConversationTextSpace {
    let heights: MarkdownHeights
    let width: CGFloat
}

extension EnvironmentValues {
    @Entry fileprivate var conversationText: ConversationTextSpace?
}

/// The Markdown of a description or a comment in a `ConversationScroll`, inside a card's padding.
struct ConversationText: View {
    let markdown: String
    let baseURL: URL
    @Environment(\.conversationText) private var space

    var body: some View {
        if let space {
            EstimatedMarkdownView(markdown: markdown, baseURL: baseURL, heights: space.heights, width: space.width)
                .font(Theme.Fonts.rowSummary)
        }
    }
}
#endif
