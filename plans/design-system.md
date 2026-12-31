# Design system

`HermesUI` holds the type scale, the layout metrics, and the small views every
feature shares. It depends on `StateKit` for the `.showing` modifier. The app
and every `*UI` target except `MarkdownUI` depend on it.

## Rules

1. **Sizes come from text styles.** Fonts are SwiftUI text styles such as
   `.body` and `.caption`, not point sizes, so they follow the system's text
   size. The one exception is code in the diff viewer, which has its own
   adjustable size.
2. **Emphasis is weight, de-emphasis is color.** Headings are semibold.
   Quieter text is `.secondary` or `.tertiary`, never a lighter weight.
3. **Shared numbers have names.** A metric that several views use lives in
   `Theme`. A metric only one feature uses lives in that feature.

## Type scale

`Theme.Fonts` in `Sources/HermesUI/Theme.swift`:

| Token | Style | Used for |
|-------|-------|----------|
| `pageTitle` | `.largeTitle` bold | The setup sheet's welcome title and the iOS Inbox title. |
| `signInCode` | `.largeTitle` monospaced semibold | The code that the iOS sign-in sheet shows. |
| `detailTitle` | `.title2` semibold | The title of a pull request or issue pane. |
| `sectionHeading` | `.title2` semibold | The heading of a check's detail. |
| `paneHeading` | `.headline` | Headings inside a pane, such as "Commits", and a session's title. |
| `rowTitle` | `.body` | A pull request or issue title in a list row. Semibold on iOS. |
| `rowStatus` | `.title3` | The status icon at the right of an iOS list row. |
| `tableCell` | `.body` | A check's name in the checks list. |
| `body` | `.body` | Body text in the session launch sheet. |
| `code` | `.callout` monospaced | Branch names and commit SHAs. |
| `chip` | `code` on macOS, `.footnote` monospaced on iOS | A branch name beside the Mac's badges. On iOS, the pull request page's branch line and a review thread's file path. Both use the footnote font, because iOS's callout font is much larger than the text around them. |
| `rowSummary` | `.subheadline` | The status line and the summary at the trailing edge of a row on the iOS pull request page. |
| `pageMeta` | `.footnote` | The line under the title and a card's header line on the iOS pull request page. |
| `rowMeta` | `.caption` | A row's second line: number, author, counts, age. |
| `meta` | `.caption` | Timestamps, counts, and footers outside list rows. |
| `badge` | `.caption` medium | `Badge`, `LabelChip`, and reaction chip text. |

```mermaid
graph TD
    P["pageTitle: largeTitle bold, signInCode: largeTitle monospaced semibold"] --> A
    A["detailTitle, sectionHeading: title2 semibold"] --> B["paneHeading: headline"]
    B --> C["rowTitle, tableCell, body: body"]
    C --> D["code: callout monospaced"]
    D --> E["rowMeta, meta: caption"]
    E --> F["badge: caption medium"]
```

## Metrics

All values are points, from `Theme`.

| Group | Metric | Value |
|-------|--------|-------|
| Window | minimum size | 900 × 520 |
| Window | default size | 1360 × 860 |
| Setup sheet | `setupWidth` × `setupHeight` | 520 × 420 |
| Setup sheet | `readingHorizontalInset` (padding around the welcome text) | 32 |
| Settings | `settingsMinWidth` × `settingsMinHeight` | 500 × 260 |
| Settings | `settingsDefaultHeight` (height it opens at) | 600 |
| Sidebar | min, ideal, max width | 200, 240, 320 |
| List column | min, ideal, max width | 400, 420, 560 |
| Rows | `avatarSize` | 16 |
| Rows | `rowAvatarSize` (the author's avatar on a pull request row; scales with the text on iOS) | 14 |
| Rows | `rowVerticalPadding` | 3 |
| Rows | `rowGlyphSpacing` (glyph to text) | 8 |
| Rows | `rowMetaSpacing` (items on the second line) | 6 |
| iOS rows | `rowDetailSpacing` (between the lines, and icon to age) | 4 |
| iOS rows | `rowStatusSpacing` (text to the status column) | 12 |
| iOS rows | `rowStatusWidth` (minimum width of the status column; scales with the text) | 30 |
| Rows | `stackIndent` (a stack's pull requests under its row) | 18 |
| Rows | `tapSize` (an iOS button's touch area) | 44 |
| iOS list pane | `listPaneWidth` (the lists beside an open pull request) | 320 |
| iOS list pane | `openRowFill` (behind the row of the open item) | accent color at 12% |
| Detail panes | `detailInset` | 20 |
| Detail panes | `cardCornerRadius`, `cardPadding` | 8, 12 |
| Detail panes | `conversationMaxWidth` | 860 |
| Comment editors | `composerMinHeight`, `composerMaxHeight` | 90, 260 |
| Comment editors | `editorInset`, `editorCornerRadius` | 6, 6 |
| iOS comment cards | `commentCardMaxWidth` | 780 |
| iOS comment cards | `cardColumnMinWidth` (the row width from which a card starts where the code starts) | 600 |
| Detail panes | `readingSectionSpacing` (between sections) | 28 |
| Detail panes | `readingHeadingSpacing` (heading to body) | 8 |
| Badges | corner radius, horizontal and vertical padding | 4, 7, 2 |
| Reaction chips | `reactionPaddingVertical` | 4 |
| Find bar | `findFieldWidth` | 200 |

`Theme` has two tokens for the iOS app's animations. `pushSpring` matches the
animation that a navigation stack uses to push a page, and `crossfadeDuration`
is 0.2 seconds.

The conversation is capped at 860 points, wider than a
prose column, to fit code blocks and tables.

## Feature metrics

- **Diff viewer.** `DiffMetrics` in `Sources/DiffUI/DiffMetrics.swift` derives
  the gutter and marker widths from the code font. The code font is the
  system monospaced font at 12 points by default, adjustable from 9 to 24
  with ⌘+ and ⌘-. The size is stored in user defaults. On iOS,
  a diff's code and a check's log both use `Theme.codeFontSize`. That's the size
  of the `caption2` text style, up to 24 points, so only the system's text size
  changes it.
- **Checks.** `Metrics` in `Sources/ChecksUI/CheckListViews.swift` holds the
  list and detail widths of the checks screen. `StatusRow` draws the row of a
  check or a step on both platforms.

## Shared views

| View | What it shows |
|------|---------------|
| `StatusGlyph` | A CI state as a symbol with a tint: passed, failed, warning (only optional checks failed), pending, or none. Each state has its own shape, so color is never the only signal. |
| `Badge` | A short label in a tinted capsule, such as "Draft" or "Running". |
| `LabelChip` | A GitHub label in its own color, adjusted to stay legible in light and dark. |
| `ReactionBar` | A row of chips for the reactions to a description, comment, or review. Each chip has an emoji and a count, and is tinted when the user has reacted. Clicking or tapping a chip adds or removes the user's reaction. The view is empty when there are no reactions. |
| `ReactionButton` | The smiley button in the header of a comment's card. Its menu lists GitHub's eight reactions, with a checkmark on the user's own. This view and `ReactionBar` show an alert when GitHub refuses a change. |
| `AvatarView` | A round avatar, loaded once per URL through `AvatarCache`. |
| `RelativeTime` | A compact age such as `5m` or `17h`. |
| `PullRequestRow` | A pull request in a list: its checks, title, and age, then the author, number, attention reason, and line counts. On iOS, `ItemRow` puts the checks and the age on the right. |
| `StackRow` | A stack's row above its pull requests: the size, the base branch, and each pull request's checks. |
| `IssueRow` | An issue in a list: its state, title, and age, then the number, labels, linked pull requests, and comment count. On iOS, `ItemRow` puts the state and the age on the right. |
| `RepositoryRow` | A repository in a list, with its counts of open pull requests and open issues. |
| `PullRequestBadges` | The badges of a pull request's header on the Mac: its state, its branches as `BranchChips`, the review decision, and whether it can merge. `body` returns sibling views, and the parent view lays them out. |
| `FlowLayout` | A layout that puts views in a row and starts a new row when the next view doesn't fit. The iOS list rows use it for their details, the iOS issue page for its labels, and `ReactionBar` for its chips. |
| `FindField` | The search part of a find bar: a field, "3 of 12", and previous and next buttons on ⇧⌘G and ⌘G. The log viewer and the diff use it. |
| `mainAction(isDisabled:)` | A modifier for a form's main button: prominent while it can be pressed, an ordinary disabled button otherwise, so a disabled one doesn't read as the thing to press. |
| `commentEditor(placeholder:isEmpty:)` | A modifier for a comment's `TextEditor`: inset body text in a bordered box, with a placeholder while empty. The review summary, the line comment composer, and the conversation's comment box use it. |

## macOS idioms in use

- `NavigationSplitView` with three columns: sidebar, list, detail.
- A `WindowGroup` scene, a `Settings` scene, and a menu bar entry with a shortcut
  for every action in the window.
- `ContentUnavailableView` for empty, loading-failed, and no-selection states.
- System colors and materials only (`.secondary`, `.bar`, the accent color),
  so light and dark need no second palette. Diff and syntax colors are the
  exception: `DiffColors` in `Sources/DiffUI/LineStyler.swift` defines a light
  and a dark value for each.
- Counts on a selected row take the row's text color, because green and red
  do not read on the accent color.
