import SwiftUI

/// Centralized layout metrics + type system (SWIFTUI-RULES §2.4, §5.1).
///
/// Two rules keep this honest:
/// - **Scale** comes from semantic SwiftUI text styles only (`.caption` →
///   `.body` → `.title2` → `.largeTitle`), never hardcoded point sizes, so
///   Dynamic Type and OS metric updates keep working.
/// - **Emphasis is weight; de-emphasis is color** (`.secondary` /
///   `.tertiary`), never a lighter font weight.
///
/// When you find yourself typing the same number a third time, it belongs
/// here as a named metric.
public enum Theme {
    // MARK: Window
    public static let windowMinWidth: CGFloat = 900
    public static let windowMinHeight: CGFloat = 520
    public static let windowDefaultWidth: CGFloat = 1360
    public static let windowDefaultHeight: CGFloat = 860
    /// The first-run setup sheet.
    public static let setupWidth: CGFloat = 520
    public static let setupHeight: CGFloat = 420
    /// The Settings window: its smallest size, and the height it opens at.
    public static let settingsMinWidth: CGFloat = 500
    public static let settingsMinHeight: CGFloat = 260
    public static let settingsDefaultHeight: CGFloat = 600

    // MARK: Sidebar
    public static let sidebarMinWidth: CGFloat = 200
    public static let sidebarIdealWidth: CGFloat = 240
    public static let sidebarMaxWidth: CGFloat = 320

    // MARK: List column (the middle column of a three-column layout)
    /// Wide enough for the toolbar above the column to hold the list control, also when the sidebar
    /// is hidden and the window buttons and the sidebar button sit there too.
    public static let listColumnMinWidth: CGFloat = 400
    public static let listColumnIdealWidth: CGFloat = 420
    public static let listColumnMaxWidth: CGFloat = 560
    /// The width of the iOS app's list pane, which is beside the open pull request on an unfolded phone or an iPad.
    public static let listPaneWidth: CGFloat = 320

    // MARK: Motion
    /// Matches the slide of a page that an iOS navigation stack pushes or pops.
    public static let pushSpring = Spring(mass: 3, stiffness: 1000, damping: 500)
    /// How long one page takes to fade into another, in seconds.
    public static let crossfadeDuration = 0.2

    // MARK: Rows
    public static let avatarSize: CGFloat = 16
    /// The author's avatar on a pull request row.
    public static let rowAvatarSize: CGFloat = 14
    /// Vertical padding inside a two-line pull request or issue row.
    public static let rowVerticalPadding: CGFloat = 3
    /// Gap between a row's leading glyph and its text.
    public static let rowGlyphSpacing: CGFloat = 8
    /// Gap between items on a row's metadata line.
    public static let rowMetaSpacing: CGFloat = 6
    /// Gap between the lines of an iOS row, and between its status icon and its age.
    public static let rowDetailSpacing: CGFloat = 4
    /// Gap between an iOS row's text and its status column.
    public static let rowStatusSpacing: CGFloat = 12
    /// The minimum width of an iOS row's status column. `ItemRow` scales it with the text size.
    public static let rowStatusWidth: CGFloat = 30
    /// How far a stack's pull requests sit to the right of the stack's own row.
    public static let stackIndent: CGFloat = 18
    /// The width and height of an iOS button's touch area. Apple's guidelines set this size as the
    /// minimum.
    public static let tapSize: CGFloat = 44
    /// The fill behind an iOS list's row while the row's item is open beside the list.
    public static let openRowFill = Color.accentColor.opacity(0.12)

    // MARK: Detail panes
    public static let detailInset: CGFloat = 20
    public static let cardCornerRadius: CGFloat = 8
    public static let cardPadding: CGFloat = 12
    /// The fill behind a card's header line, such as "octocat commented 2 hours ago".
    public static var cardHeaderFill: some ShapeStyle { .quaternary.opacity(0.5) }
    /// The maximum width of a review thread's card under a line of code on iOS.
    public static let commentCardMaxWidth: CGFloat = 780
    /// The minimum width of an iOS diff in which a card starts where the code starts. In a narrower diff, a card fills the width.
    public static let cardColumnMinWidth: CGFloat = 600
    /// Width cap for a conversation: wider than prose, for code blocks and tables.
    public static let conversationMaxWidth: CGFloat = 860
    /// A comment editor's box: the inset around its text and the box's corner radius.
    public static let editorInset: CGFloat = 6
    public static let editorCornerRadius: CGFloat = 6
    /// A comment editor's height. Past the maximum, its text scrolls.
    public static let composerMinHeight: CGFloat = 90
    public static let composerMaxHeight: CGFloat = 260
    /// The maximum height of the iOS comment box, in lines. Past the maximum, its text scrolls.
    public static let commentBoxMaxLines = 6

    // MARK: Reading column
    /// The padding around the setup sheet's welcome text.
    public static let readingHorizontalInset: CGFloat = 32
    /// Gap between a section heading and the next.
    public static let readingSectionSpacing: CGFloat = 28
    /// Gap between a heading and its body.
    public static let readingHeadingSpacing: CGFloat = 8

    // MARK: Table
    public static let badgeCornerRadius: CGFloat = 4
    public static let badgePaddingHorizontal: CGFloat = 7
    public static let badgePaddingVertical: CGFloat = 2
    /// Vertical padding inside a reaction chip. It's larger than a badge's padding because the chip is a button.
    public static let reactionPaddingVertical: CGFloat = 4
    /// The width and height of the red dot on an iOS control that has something new or needs the user's attention.
    public static let badgeDotSize: CGFloat = 7

    // MARK: Find
    /// The width of the find bar's search field in the log viewer and the diff.
    public static let findFieldWidth: CGFloat = 200

    #if os(iOS)
    // MARK: Code
    /// The font size of a diff's code and a check's log. It's the size of the smallest caption text
    /// style, which grows and shrinks with the system's text size. The size is small because a phone
    /// is narrow, and fewer lines wrap in a small font. It stops growing at 24 points, where about 26
    /// characters fit across a phone.
    public static var codeFontSize: Double { min(UIFont.preferredFont(forTextStyle: .caption2).pointSize, 24) }
    #endif

    // MARK: Type scale
    //
    // The whole app's typography lives here so hierarchy stays consistent and
    // a future restyle lands in one place.
    public enum Fonts {
        /// The setup sheet's welcome title.
        public static let pageTitle = Font.largeTitle.weight(.bold)
        /// A section heading within the reading column.
        public static let sectionHeading = Font.title2.weight(.semibold)
        /// Reading body copy.
        public static let body = Font.body
        /// Metadata: timestamps, counts, the footer line.
        public static let meta = Font.caption

        /// A table cell's primary text.
        public static let tableCell = Font.body
        /// The status badge label.
        public static let badge = Font.caption.weight(.medium)

        /// A pull request or issue title in a list row.
        public static let rowTitle = Font.body
        /// The second line of a list row: number, counts, age.
        public static let rowMeta = Font.caption
        /// The status icon at the right of an iOS list row.
        public static let rowStatus = Font.title3
        /// The title in a detail pane's header.
        public static let detailTitle = Font.title2.weight(.semibold)
        /// A heading inside a detail pane, such as "Commits".
        public static let paneHeading = Font.headline
        /// Branch names and commit SHAs.
        public static let code = Font.callout.monospaced()
        /// A branch name in a chip beside the Mac's badges. On iOS, this is the font of the branch line under
        /// the author and of the file path in a card's header. Both use the footnote font, because iOS's
        /// callout font is much larger than the text around them.
        #if os(macOS)
        public static let chip = code
        #else
        public static let chip = Font.footnote.monospaced()
        #endif
        /// The line under the title and a card's header line on the iOS pull request page.
        public static let pageMeta = Font.footnote
        /// The status line and the summary at the trailing edge of a row on the iOS pull request page.
        public static let rowSummary = Font.subheadline
        /// The smallest size that a button's title shrinks to on the iOS pull request page.
        public static let smallestButtonTitle = Font.footnote
        /// The code that a user copies to GitHub at sign-in.
        public static let signInCode = Font.largeTitle.monospaced().weight(.semibold)
    }
}
