import SwiftUI

/// Stores the measured heights of rendered Markdown, and estimates the heights that haven't been measured. A
/// web view renders the Markdown, so its height is unknown until the render finishes.
@MainActor
public final class MarkdownHeights {
    private struct Key: Hashable {
        let markdown: String
        let width: CGFloat
    }

    private var heights: [Key: CGFloat] = [:]

    public init() {}

    /// Reads or sets the measured height of `markdown` at a width. The value is nil until the height is measured.
    subscript(markdown: String, width width: CGFloat) -> CGFloat? {
        get { heights[Key(markdown: markdown, width: width)] }
        set { heights[Key(markdown: markdown, width: width)] = newValue }
    }

    /// Returns the measured height of `markdown`. If it hasn't been measured, estimates the height from the
    /// text's length.
    public func height(of markdown: String, width: CGFloat) -> CGFloat {
        if let height = self[markdown, width: width] { return height }
        // The page's font size is always 14 points, so a character is about 7 points wide. A line is 21 points high.
        let columns = max(width / 7, 1)
        return markdown.split(whereSeparator: \.isNewline).reduce(0) { $0 + max((CGFloat($1.count) / columns).rounded(.up), 1) * 21 }
    }
}

/// A `MarkdownView` for a list that creates its rows during a scroll. It uses the height from its last render,
/// or an estimate, so the rows under it move at most once. If the page is slow to render, the view shows the
/// Markdown source until the render finishes.
public struct EstimatedMarkdownView: View {
    private let markdown: String
    private let baseURL: URL?
    private let heights: MarkdownHeights
    private let width: CGFloat
    private let isScrollFast: Bool
    /// Whether the web view exists. Creating one during a fast scroll drops frames.
    @State private var isLoaded = false
    @State private var isRendered = false
    /// Whether the view shows the Markdown source. The view sets this if the page hasn't rendered after 100 ms.
    /// Most pages render faster than that, and laying out their source would slow the scroll.
    @State private var showsSource = false

    /// - Parameters:
    ///   - width: The width available to the view.
    ///   - isScrollFast: Whether the list is scrolling too fast to render Markdown. The view renders its
    ///     Markdown the first time that this is false.
    public init(markdown: String, baseURL: URL?, heights: MarkdownHeights, width: CGFloat, isScrollFast: Bool = false) {
        self.markdown = markdown
        self.baseURL = baseURL
        self.heights = heights
        self.width = width
        self.isScrollFast = isScrollFast
    }

    public var body: some View {
        let height = heights.height(of: markdown, width: width)
        ZStack(alignment: .topLeading) {
            if isLoaded {
                MarkdownView(markdown: markdown, baseURL: baseURL, sizing: .fitContent, initialHeight: height) {
                    heights[markdown, width: width] = $0
                    isRendered = true
                }
            }
            if !isRendered {
                Color.clear
                    .frame(height: height)
                    .overlay(alignment: .topLeading) { if showsSource { Text(verbatim: markdown) } }
                    .clipped()
            }
        }
        .onChange(of: isScrollFast, initial: true) { _, isFast in
            if !isFast { isLoaded = true }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(100))
            if !isRendered { showsSource = true }
        }
    }
}
