import SwiftUI

/// Renders GitHub-flavored Markdown the way github.com does: tables, task
/// lists, footnotes, alerts (`> [!NOTE]`), emoji shortcodes, highlighted code
/// blocks, and Mermaid diagrams.
///
/// The view follows the system light or dark appearance and has a transparent
/// background, so put it on whatever surface the surrounding UI uses.
///
/// Raw HTML in the Markdown is sanitized, and scripts in it never run.
/// A link opens through SwiftUI's `openURL` action, which opens the default browser unless the
/// app sets its own action. Only `http`, `https`, and `mailto` links open. On the Mac,
/// clicking an image opens it in a window. On iOS, tapping an image opens it in a sheet.
/// Changing `markdown` re-renders in place and keeps the scroll position.
///
/// ```swift
/// ScrollView {
///     ForEach(comments) { comment in
///         MarkdownView(markdown: comment.body, sizing: .fitContent)
///     }
/// }
/// ```
public struct MarkdownView: View {
    /// How the view takes up space.
    public enum Sizing: Sendable, Hashable {
        /// Fills the space it is offered and scrolls its own content.
        case fill
        /// Takes the offered width and is exactly as tall as its content.
        /// It does not scroll; vertical scroll events go to the enclosing
        /// scroll view. The height is `initialHeight` until the first render.
        case fitContent
    }

    private let payload: MarkdownPayload
    private let initialHeight: CGFloat
    private let onHeight: @MainActor (CGFloat) -> Void

    /// - Parameters:
    ///   - markdown: The Markdown source.
    ///   - baseURL: Relative links and image paths resolve against this URL.
    ///     With `nil`, relative links do nothing and relative images do not load.
    ///     With a `file:` directory, relative images load only from inside that directory.
    ///     An image attached in a private repository loads only when `baseURL` is the
    ///     github.com URL of a page in that repository and the app sets the `signImageURL` action.
    ///   - sizing: Whether the view scrolls or sizes itself to its content.
    ///   - initialHeight: The height of a `fitContent` view until its first render.
    ///   - onHeight: Called with the content's height after the first render of a `fitContent` view, and
    ///     each time the height changes.
    public init(
        markdown: String, baseURL: URL? = nil, sizing: Sizing = .fill, initialHeight: CGFloat = 1,
        onHeight: @escaping @MainActor (CGFloat) -> Void = { _ in }
    ) {
        payload = MarkdownPayload(content: .document(markdown: markdown), baseURL: baseURL, sizing: sizing)
        self.initialHeight = initialHeight
        self.onHeight = onHeight
    }

    public var body: some View {
        SizedMarkdownWebView(payload: payload, initialHeight: initialHeight, onHeight: onHeight)
    }
}
