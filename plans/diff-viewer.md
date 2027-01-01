# Diff viewer

The diff viewer shows every changed file of a diff in one scrolling list, with
a file tree beside it. It takes review comments on a pull request and looks up
definitions and references.

Three targets make it up:

- `DiffKit` parses unified diffs and does the line math. Pure, no UI.
- `SyntaxKit` highlights code and finds definitions and references with tree-sitter. Pure.
- `DiffUI` holds the views and models. Its entry point is `DiffScreen`.

## Sources

`DiffScreen` takes a `DiffSource`:

| Source | Diff comes from | Stays current by | Comments |
|--------|-----------------|------------------|----------|
| `.pullRequest` | GitHub, or the bare clone when GitHub refuses a large diff | The store's revision, which it polls every 10 seconds | Yes |
| `.workingTree` | `git diff` of a worktree against the merge base of a ref, plus untracked files | Watching the worktree's files | No |
| `.localBranch` | `git diff parent...branch` in a checkout | Watching the checkout's refs, which every worktree shares, so a commit from any worktree reloads the diff | No |

## Local stacks

A repository with a checkout in the search folders has a Local tab beside
Pull Requests and Issues. It lists the checkout's branches with commits
beyond the default branch, grouped by the trunk they target. A stacked branch
is indented under its parent. Stacks come from `gh stack` when it tracks the
checkout, and are otherwise inferred from history (see `Checkout.stacks()`).

A branch whose name is an open pull request's head opens that pull request.
Any other branch opens `LocalBranchScreen`: its diff against its parent, read
only. Nothing is written to git or GitHub.

The stack switcher covers both. On a pull request it lists the GitHub stack,
then the local branches built on its top that have no pull request yet. On a
local branch it lists the branch's local stack. ⌥⌘[ and ⌥⌘] move through the
same list. `LocalStacks` caches each repository's stacks for every window and
reads them again when a list or screen that shows them appears.

## From source to rows

```mermaid
flowchart TD
    S[DiffSource] --> L["DiffLoader.fetch: unified diff text"]
    L --> P["DiffKit: Diff(parsing:)"]
    P --> F["One FileModel per file, plain text rows"]
    F --> V["DiffTableView: code lines drawn by AppKit, sticky file headers"]
    F --> H["Background: LineStyler, 8 files at a time"]
    H --> F
    F --> T["Background: SourceTree at the head commit"]
    T --> R["Hidden regions for context expansion"]
    R --> F
    T --> D["Go to definition, find references"]
    P --> RV["ReviewModel: threads and drafts matched to lines"]
    RV --> V
```

1. `DiffLoader.fetch` returns the diff text and, for a pull request, the head
   commit it belongs to and the files the viewer marked viewed on GitHub.
2. `Diff(parsing:)` runs off the main actor.
3. `DiffModel.apply` keeps the `FileModel` of every file that is still in the
   diff. An unchanged file keeps its rows, its collapsed state, and its viewed
   mark. This is what lets a reload happen in place.
4. Rows show at once as plain text. `LineStyler` then adds syntax colors and
   intraline emphasis in the background.
5. The source tree is read next, for context expansion and definitions.

A file with more than 2,000 diff lines waits behind a "Load diff" button.

## Rows

`diffRows` builds a file's rows from its hunks, the revealed context lines,
and the layout. Each row has a `RowID` made of the file and the line numbers,
so the ID is the same after a reload and mostly the same in both layouts.
The list keeps rows, their heights, and the scroll position in place
because of that.

The unified layout puts deletions above the additions that replace them. The
split layout pairs them on one row, old on the left and new on the right.
Paired lines also get intraline emphasis: the changed words inside the line.

## The list

`DiffList` shows the rows in an `NSTableView` (`DiffTableView`). A table is
used because it places rows by height without building them, which a
`LazyVStack` cannot do. Cells are reused as rows scroll in and out.

A code line is drawn by AppKit, in a `NativeLineCell`. Everything else is a
SwiftUI view in a hosting cell: file headers, hunk headers, notices, comments,
rendered Markdown, and the gaps between files. Code lines are nearly all the
rows, and a SwiftUI view per row made each scrolled frame lay out a screenful
of hosting views.

```mermaid
flowchart TD
    M["FileModel rows, collapsed, rendered"] --> B["DiffList.body: tableRows(files:)"]
    RV["ReviewModel focusedLine, attachedLines"] -->|"observed by the coordinator"| PO["Popover over the focused line"]
    B --> U["DiffTableView.updateNSView"]
    U --> A["rowChanges: remove and insert row indexes"]
    A --> T[NSTableView]
    T -->|"height of row"| H{"code line?"}
    H -->|yes| L["lineRowHeight: from the text layout"]
    H -->|no| E["measured height, or RowHeightEstimator"]
    T -->|"view for row"| C{"code line?"}
    C -->|yes| N["NativeLineCell draws the row"]
    C -->|no| S["NSHostingView with the row view"]
    S -->|"height after layout"| E
    T -->|"clip view scrolled"| V["DiffModel.visibleRowsChanged"]
    R["DiffScrollState.request"] --> U
    P["Pointer: one tracking area on the table"] --> N
    K["ReviewModel selection, ranges, drag"] -->|"observed by the coordinator"| N
```

- **Rows.** `tableRows(files:)` flattens the files into table rows: per file a
  header, then its diff rows or one row of rendered Markdown, then a spacer. A
  collapsed file has only the header and the spacer. Comments are not rows:
  they open in a popover over their line (see Review comments).
- **Updates.** The table does not observe the models. `DiffList.body` reads
  them and passes the rows in. `rowChanges` compares the old and new row IDs,
  and the table removes and inserts those indexes without animation. It
  reloads everything only when rows changed order. A row that stays and shows
  something else gets its new content in its existing cell.
- **Sticky headers.** The table shows a second copy of the current file's
  header above the rows, at the top of the list. The next file's header pushes
  it out as it arrives. The table's own floating group rows are not used: after
  a jump they keep floating the header of the file the list was on before.
- **Heights.** A code line's height comes from its text: `lineRowHeight`
  wraps the code at the row's width with the string drawing options SwiftUI
  uses for a `Text`. It is exact before the row is on screen, so scrolling
  through code moves nothing. The heights are kept per row until the width or
  the font changes. A hosted row's height is its measured height once it has
  been on screen: the hosted view reports it after every layout. Before that
  it comes from `RowHeightEstimator`, which is exact for a hunk header, a file
  header, and a spacer, and a guess for comments and rendered Markdown.
- **Width.** When the width changes, the heights are redone once a live resize
  is over. During the resize only the rows on screen are redone.
- **Place.** When rows above the visible ones come, go, or change height, the
  table scrolls so the same row stays where it was. A hosted row that scrolls
  in and turns out taller or shorter than its estimate moves the rows toward
  the edge it came from, not the ones being read. At the top or the bottom of
  the list, that edge is held instead.
- **Scroll requests.** `DiffScrollState.request` names a row and where it
  goes. A jump to a file or a line puts it at the top, a line just below its
  file's pinned header. "Show in Diff" puts the line in the middle of the space below the header. The
  table holds the row there while the rows around it get their real heights,
  until the user scrolls. Any scroll the table did not make itself counts as
  the user's.
- **Visible rows.** Each scroll reports the rows on screen to
  `DiffModel.visibleRowsChanged`, which picks the current file. Lines hidden
  under the pinned header are left out.

By default AppKit asks for the heights of rows near the visible ones and
extends their average to the rest, which moves the scroll bar as a long diff
scrolls. `HermesApp` registers the user default
`NSTableViewCanEstimateRowHeights` as `false` at launch, so the table asks
for every row's height and the scroll bar is exact for a diff without
comments. AppKit reads the default once per process and applies it to every
table, including SwiftUI lists, which then build every row to measure it.

### Code lines

`lineSides` gives the geometry of a code-line row: one side as wide as the
row, or the old and new halves of a split row. The height, the drawing, and
the pointer all use it.

`NativeLineCell` draws the row tint, the gutter tint, the line numbers with
the change marker, the code, and the "No newline at end of file" note. It
draws them with `LineRowPainter`, which the iOS diff's cell also uses. The
code is the line's `AttributedString` turned into an `NSAttributedString`
once per row shown, not per draw. Text starts on whole pixels, where SwiftUI
puts it.

The cells have no tracking areas, gestures, or observation of their own. The
table's coordinator has them:

| What | How |
|------|-----|
| "+" on the hovered line | One tracking area on the table. The coordinator tells the cell under the pointer where the pointer is. Only that cell and the one the pointer left redraw. While the list scrolls nothing is hovered. The row under a resting pointer gets its "+" 0.1 seconds after the last scrolled step. |
| Comment on a line or a range | A press on the "+" calls `ReviewModel.beginDrag`. Each drag event finds the row at the pointer's height and calls `drag(over:)` with its lines, so rows that scroll into view during the drag count. The release calls `endDrag`. A shift-click extends the open comment's range. |
| Selection and range marks | The coordinator observes the review's selection, comment ranges, and drag origin, and gives the cells on screen their `LineMarks`. A cell redraws when its marks change. |
| Find matches | The coordinator observes `DiffFind`'s matches and current match, and each cell on screen reads its lines' ranges into `FoundRanges`. The cell fills each match with light yellow behind the text, and the current match with a stronger yellow. A cell redraws when its ranges change. |
| Go to definition | The cell lays the hovered side's code out with a layout manager and finds the character under the pointer. The line is parsed for identifiers when the pointer first reaches it. An identifier under the pointer is underlined, the cursor is a pointing hand, a click looks up its definition, and a ⌘-click looks up its references. |
| Context menu | The cell's `menu(for:)`: Go to Definition and Find References over an identifier, Copy Line, and Add Comment… for a pull request. The cell's `lookUp` closure passes the identifier to the coordinator, which owns the popover. |
| Revealed line | A request that puts a line in the middle (`DiffModel.reveal`) tints its row yellow for 0.3 seconds, then fades the tint over 0.9 seconds. When the request names a symbol, as "Show in Diff" does, its first occurrence on the line is tinted more strongly. With Reduce Motion on, the tint goes away at once instead of fading. A jump from the navigator tints nothing. The tint is a view over the cell, so the row keeps its height. |
| VoiceOver | Each cell is one element. Its label is "Added line 12", "Removed line 7", or "Line 3", then the text. A custom action per line starts a comment on it. |

## Staying current

For a pull request, the store polls the head commit, update time, and viewed
files every 10 seconds while any of the pull request's screens shows (see
[store.md](store.md)). `DiffModel.run` follows the store's revision and
threads:

- A new head commit reloads the diff.
- A new update time makes the store load the pull request's detail, which
  carries the review threads. `ReviewModel` reads the threads from the store
  and matches them against the diff.

GitHub serves the previous diff for a few seconds after a push. When the head
is new but the text is unchanged, the model keeps the old head so the next
poll asks again. After six such polls, about a minute, it accepts that the
commit left the diff as it was.

When a reload changes files at or above the one being read, the model scrolls
back to the first line that was on screen and still exists.

## Syntax highlighting

`SyntaxKit` supports Swift, TypeScript, TSX, JavaScript, Go, Rust, C#, Python,
Ruby, JSON, Bash, HCL, YAML, TOML, HTML, and CSS. `Language(path:)` picks the
language from the file name, the extension, or the shebang. Anything else is
plain text.

Highlighting happens in two passes:

1. **Per hunk.** Each hunk's old side and new side are highlighted as
   fragments, so the diff gets colors right away. A fragment can start
   inside a string or comment. Tree-sitter can't know that, so it can color
   the rest of the hunk wrong.
2. **Whole file.** When the file's new text arrives for context expansion,
   `FileDiff.fullLines` rebuilds the old text from it by swapping each hunk's
   new lines for its old lines. Both sides are then highlighted in full, and
   those colors replace the per-hunk ones, hidden lines included.

The second pass is skipped when the hunks don't match the text, and when a
side is over `Syntax`'s size or line-length limit. In those cases the per-hunk
colors stay. The old side doesn't need a fetch of the base commit: the hunks
hold every line that changed.

## Context expansion

The diff leaves out unchanged lines. Once the file's full text is read from
the source tree, `FileDiff.hiddenRegions` computes those lines, and the hunk
headers get controls that reveal them. For a pull request the text comes from
`RepoCache`, which fetches the head commit into a shallow bare clone under
`~/Library/Caches/Hermes/repos`.

## Review comments

`ReviewModel` holds a pull request's threads from GitHub, the user's drafts,
and the one comment being written.

- A line with threads or drafts has a badge at the end of its row: blue for
  an unresolved thread, gray when every thread is resolved, orange when it has
  a draft of the user's or the comment being written. `ReviewLayout.badges`
  works them out, and `NativeLineCell` draws them.
- The line's threads, drafts, notice, and composer open in a popover over the
  line. `ReviewModel.focusedLine` is the line the popover shows: a click on a
  badge sets it, and so do starting a comment and a notice. The table watches
  it and shows or closes the popover. Closing the popover keeps the comment
  being written, which is saved with the drafts.
- A comment in a thread shows its reactions and a smiley button that adds or
  removes the user's reaction. `ReactionBar` and `ReactionButton` read and
  change the reactions in the store, not in `ReviewModel`. A draft's card omits
  both views, because the draft isn't on GitHub yet.
- Dragging in the gutter selects a range. GitHub accepts a range only when
  both ends are lines of the same hunk. Other selections show the reason in
  the popover.
- A finished comment becomes a `DraftComment`. Drafts and the review summary
  are saved to
  `~/Library/Application Support/Hermes/drafts/<owner>/<repo>/<number>.json`.
  `Drafts` in `StateKit` owns that folder. The conversation's comment box
  saves its unsent text beside the review as `<number>.comment.md`. Each file
  has one writer: `ReviewModel` rewrites the whole `.json` on each change, so
  the comment box keeps its own file rather than sharing it.
- A draft in the popover has Edit and Delete buttons. Edit opens the composer
  on the draft's text, and Update Comment saves the change. Delete asks
  "Delete this pending comment?" first, because a draft was never sent and
  can't be restored. The delete runs in a `Task` after the confirmation sheet
  closes, because a popover that resizes while the sheet is still animating
  out makes AppKit's layout pass recurse until the stack overflows.
- `ReviewLayout` matches threads and drafts against the current diff. A draft
  whose line left the diff is outdated. It stays in the Outdated Comments
  list, where it can be moved to a new line or deleted, and it is left out of
  a submission.
- Finish Review sends every draft that still has a place as one review, with
  the Comment, Approve, or Request Changes verdict. Approve and Request
  Changes are disabled on the viewer's own pull request.
- Before Hermes sends the review, it asks GitHub for the pull request's head
  commit. If someone has pushed since the diff loaded, Hermes reloads the diff
  and sends the review on the new commit. The review omits any draft whose
  lines are gone from the new diff. If the review is then empty, Hermes doesn't
  send it.
- GitHub serves the previous diff for a few seconds after a push. During that
  time, a review with line comments fails with a message to try again. A review
  without line comments goes to the new commit.
- GitHub also takes a second or two to report a new head commit. Until GitHub
  reports it, Hermes sends reviews on the previous commit.

GitHub's `addPullRequestReview` mutation cannot reply to existing threads. A
review without replies is one request. A review with replies takes three
steps: create a pending review with the new threads, add each reply, then
submit. If a step fails, Hermes deletes the pending review, so a retry starts
clean.

GitHub allows one pending review per user and pull request. When the viewer
already has one, for example started on github.com, Hermes adds its threads
and replies to that review and submits it. If a step fails there, Hermes
deletes only the comments it added and keeps the review.

## File navigator

The navigator lists the changed files as a directory tree, one list row per
visible node, indented by depth. A chain of directories with one child each
is one row (`packages/contract`). A lock file sits under its manifest when
both changed in the same directory: `pnpm-lock.yaml` under `package.json`,
`Cargo.lock` under `Cargo.toml`. `lockFileManifests` in
`Sources/DiffUI/FileTree.swift` holds the pairs.

## Rendered Markdown

A Markdown file has a Source and Rendered switch. Rendered shows the new
version with the changes marked on the rendered blocks. The new text comes
from the source tree, and the old text is rebuilt by undoing the hunks. A "+"
button on a block starts a comment on the block's lines that are in the diff.

For a pull request, a relative link opens the file on github.com at the head
commit. For a local source, relative images load from the working tree.
[Images attached on github.com](github.md#images-attached-on-githubcom)
describes how an attached image loads.

## Find in the diff

⌘F shows a find bar under the summary bar. It uses the shared `FindField`, as
the log viewer does. Return and ⌘G move to the next match, ⇧⌘G to the
previous one, and Escape or Done clears the query and hides the bar.

`DiffSearch.matches` looks for the query in the code lines of every file's
rows, ignoring case and diacritics. That covers hunk lines and expanded
context, in collapsed files too. It leaves out unexpanded context, which has no
rows, and files that show rendered Markdown. A context line that a split row
shows on both sides counts once. A `DiffMatch` stores the ID of the row that
shows the line, so the list can scroll to it. In a split row, that ID can name
the line on the other side.

```mermaid
flowchart LR
    Q[Query or rows change] --> W["Wait 120 ms"]
    W --> S["DiffSearch.matches, off the main actor"]
    S --> F["DiffFind.show"]
    F -- "new query" --> R["reveal the first match"]
    F -- "same query" --> K["keep the current match"]
    F --> C["Cells draw their ranges"]
```

`DiffModel.search` runs from a task on the find bar, keyed on `findKey`: the
query, the layout, the last reload, each file's row count, and whether each
file shows rendered Markdown. The bar owns the task, so the screen observes the
rows only while the bar is visible. A new query moves to its first match. When
the same query runs again after a context expansion or a reload, the current
match stays current if it still exists.
`DiffModel.stepFind` moves through the matches with `reveal`, which opens a
collapsed file and tints the row for a moment.

## Go to definition

Clicking an identifier in the diff or in the definition pane looks it up.
`DefinitionSearch.find` first looks for a [local variable or
parameter](#local-variables-and-parameters) in the clicked file. When the name
isn't a local, it searches the repository:

1. `git grep` finds the files that contain the name as a whole word.
2. `DefinitionSearch.candidates` ranks them: the file that was clicked, files
   in its directory, files in its language, then the rest. It keeps the first
   40. The clicked file is always a candidate, even when grep stops at its
   500-line limit before reaching it.
3. `Syntax.definitions` parses each candidate and returns the places that
   define the name.
4. In JavaScript, TypeScript, Python, and Rust, `Syntax.definitions` also
   returns each name that an import brings in. `DefinitionSearch.preferred`
   keeps an import line only when it's in the clicked file and nothing else
   defines the name. Clicking a name from a library then shows its import
   line instead of "not found". A name imported from a relative path is
   usually defined in the repository. Dropping its import line leaves only
   that definition, so the click opens it without showing a list.

A click in the diff shows the result in a popover over the identifier. One
result opens the file at the definition, and several show a list. Identifiers
clicked inside the popover are looked up in the popover, which keeps a back and
forward history. The popover's pane button moves the page on screen into the
definition pane docked under the diff.

The pane and the popover are two `DefinitionModel`s: `DiffModel.definitions`
and `DiffModel.peek`. They share the source tree. `LinePopover` shows the
popover, anchored to the table rather than a cell because the table reuses
cells as it scrolls.

```mermaid
graph LR
    D[Identifier in the diff] --> P[peek: popover]
    P -- identifier --> P
    P -- Open in Pane --> Q[definitions: docked pane]
    Q -- identifier --> Q
    H[File name in a header] --> Q
```

### Local variables and parameters

`Syntax.localDefinition` takes a file's text, a name, and the clicked position,
and returns the declaration that the name refers to there. It works in Swift,
TypeScript, TSX, JavaScript, Go, Rust, C#, Python, and Ruby. It finds variables,
parameters, loop and catch variables, and the names in a destructuring or a
pattern.

```mermaid
flowchart TD
    C["Clicked name and its position"] --> E{"Can the name be a local?"}
    E -- "no: user.name" --> R["Search the repository"]
    E -- yes --> S["Find the scopes around the click that declare the name"]
    S -- none --> R
    S --> I["Take the innermost scope"]
    I --> N["Take the nearest declaration before the click, or else the first one after it"]
```

- **Order.** In Swift, Go, and Rust, a declaration after the click counts only
  when no scope around the click has a declaration before it. In
  `print(user); guard let user else { return }`, the first `user` is the function's
  parameter.
- **Values.** In Swift, Go, Rust, Python, and Ruby, the lookup skips a declaration
  when the click is inside that declaration's value. In Rust's
  `let x = x.trim()`, a click on the second `x` finds the `x` declared before this
  statement.
- **Top-level names.** A name that a file declares outside every function is not
  a local, so the repository search finds it. Ruby scripts, C# top-level
  statements, and a Python module's `for` and `with` are exceptions, because the
  definition queries don't cover their variables.

Each language has a query for this in `Sources/SyntaxKit/Queries/locals-*.scm`,
and `LocalCapture` describes the captures. C# also uses its grammar's own
`locals.scm`. The `locals.scm` files in the Swift, TypeScript, JavaScript, and
Ruby grammars leave out declarations or put them in the wrong scope. The Go,
Rust, and Python grammars don't include a `locals.scm`.

For a click on a deleted line, `DefinitionSearch` searches the file's old
version, which `oldText` rebuilds from the new version and the diff. The popover
shows that old version and hides the GitHub link, because the link opens the head
commit.

Some lookups find the wrong line, or nothing:

- In a Python function that assigns a `global` or `nonlocal` name, a click on the
  name finds the assignment in that function.
- In a Python or Ruby function, the lookup misses a lambda's recursive call to
  itself. In Python's `fact = lambda n: n * fact(n - 1)`, a click on the second
  `fact` doesn't find the first.
- In Swift and Rust, a click on a name in the `else` branch of an `if let` can
  find the variable that the `if let` declares.
- In JavaScript and TypeScript, an assignment such as `[a, b] = [b, a]` counts
  as a declaration of both names.

## Find references

⌘-clicking an identifier, or choosing Find References from a code line's
right-click menu, lists the lines that use it. The list opens as a page in the
popover or pane that shows definitions, so Back and Forward move between
reference lists and definitions.

When the clicked name is a local variable or a parameter,
`Syntax.localReferences` returns the lines of the clicked file that use that
local, and the search stops there. The list leaves out anything else with that
name: another function's local, an object key, or a member such as
`item.total`. For a local on a deleted line, the search covers the repository
instead, because a reference row opens the file's new version.

The search also stops at the clicked file when only that file can use the name.
`Syntax.filePrivateReferences` finds these names from the clicked file's text alone:

| Language | A name that only its file can use |
| --- | --- |
| Swift | A declaration marked `private` or `fileprivate`. Other files can still read a `private(set)` property. |
| TypeScript, TSX, JavaScript | A function, class, variable, interface, type alias, or enum at the file's top level without `export`. An export clause such as `export { a }`, a default export, or an assignment to `module.exports` or `exports` makes it public. |

Every definition of the name in the file must be private. When a file has a
private `total()` in one type and an internal `total()` in another, the search
covers the repository. It also covers the repository for a name that the file
imports, and in every other language:

- In Go and Rust, other files can use an unexported name.
- In C#, the other parts of a partial class can use a private member.
- In Python and Ruby, other files can use every top-level name.

A JavaScript file that a page loads as a plain script shares its top-level names
with the page's other scripts. The search treats those names as private to the
file.

For any other name, the search covers the repository:

1. `git grep` finds the lines that contain the name as a whole word. It
   searches files in path order and stops at 500 lines
   (`SourceTreeLimits.matches`). When it stops
   before reaching the clicked file, `ReferenceSearch` reads that file whole.
2. `DefinitionSearch.ranked` orders the matching files the same way it orders
   definition candidates. `ReferenceSearch` reads the first 100 files.
3. `Syntax.references` parses each file and returns the lines where the name is
   an identifier. `ReferenceSearch` keeps only those lines, so the list leaves
   out comments and strings that mention the name. A definition counts as a use.
4. For a file that tree-sitter can't parse, `ReferenceSearch` keeps every line
   that grep found. These are files in languages without definition support,
   such as Markdown or YAML, and files over `Syntax`'s size limits.

```mermaid
flowchart LR
    C["⌘-click 'total'"] --> G["git grep -w total"]
    G --> R["Rank files, read the first 100"]
    R --> Q{"Syntax.references"}
    Q -- "lines" --> K["Keep grep lines tree-sitter confirms"]
    Q -- "nil: can't parse" --> A["Keep every grep line"]
    K --> L["List grouped by file"]
    A --> L
```

The list groups lines by file, closest file first. A click on a line opens the
file at that line. When grep stops at its limit or `ReferenceSearch` skips
files past the first 100, the list says the search stopped early.

The search reads the same source tree as definitions: the head commit for a
pull request, the working directory for a local diff. That tree holds the new
side of the diff, so the list leaves out a use that the diff deletes.

A local branch has a source tree only while one of the checkout's worktrees
has it checked out. The source tree is then that worktree's directory. When no
worktree has the branch checked out, context expansion can't reveal hidden
lines, and go to definition, find references, and rendered Markdown report
that the branch's files can't be read.

## Opening a file

A file header's name is a link. It opens the new version of the file in the
definition pane at its first changed line (`FileDiff.firstChangedLine`). A
deleted file's name is plain text, because the pane reads the head commit,
where the file no longer exists.

Definitions work for Swift, TypeScript, TSX, JavaScript, Go, Rust, C#, Python,
Ruby, Bash, and HCL. The repository search is by name, not by type, so two
unrelated symbols with one name both show up.

## Commands and settings

`DiffCommands` adds the Diff menu: next and previous file, mark as viewed,
layout, and code size. It reaches the visible diff through the
`diffModel` focused value. The layout and the code font size are stored in
user defaults under `DiffUI.layout` and `DiffUI.codeFontSize`.

Marking a file viewed collapses it. When it is the file being read, the
collapse would pull everything after it up past the top of the list, so
`DiffModel.setViewed(_:for:)` scrolls to the next file's header instead. A file
marked viewed elsewhere collapses in place.

### Viewed marks on GitHub

A pull request's viewed marks are GitHub's, the same ones as the checkboxes on
its Files tab. Working-tree and branch diffs keep their marks in memory.

```mermaid
sequenceDiagram
    participant U as User
    participant M as DiffModel
    participant S as GitHubStore
    participant G as GitHub
    U->>M: toggle viewed
    M->>M: update the file now
    M->>S: setViewed
    S->>S: update the viewed paths now
    S->>G: markFileAsViewed / unmarkFileAsViewed
    G-->>S: refused
    S->>S: take the mark back
    S-->>M: throws, show "Couldn't mark as viewed" for 3 s
    loop every 10 seconds
        S->>G: pullRequestRevision (head, update time, files' viewed state)
        G-->>S: viewed paths
    end
    S-->>M: viewed paths changed
    M->>M: viewedUpdates(), then keep the rows on screen in place
```

- **Reading.** `pullRequestRevision` reads each file's `viewerViewedState`,
  100 files per request. Only `VIEWED` counts. GitHub sets `DISMISSED` when a
  push changes a file after it was viewed, which matches a reload opening a
  changed file unviewed. The initial load applies the marks before the files
  appear, so viewed files open collapsed.
- **Polling.** The poll reads the marks every 10 seconds even when the head is
  unchanged, because marking a file viewed changes neither the head nor the
  update time. Marks made in a browser show up within one poll.
- **Writing.** A toggle updates the file at once, and `GitHubStore.setViewed`
  updates the store's viewed paths and sends the mutation. A path's mutations
  go one at a time, so a quick mark and unmark reach GitHub in that order. When
  GitHub refuses, the store takes the mark back, unless the user toggled it
  again since, and the summary bar shows "Couldn't mark as viewed" for 3
  seconds. "Couldn't refresh" takes its place while a reload is failing.
- **Marks GitHub may not have seen.** The store keeps the revision with the
  start time of the fetch or mark that wrote it. A poll that asked GitHub
  before a click answers with older marks, and the store drops that answer.
  A poll that asks while the mutation is still on its way gets the mark laid
  over its answer, until GitHub confirms or refuses it.
- **The file the user is in.** A browser mark on the file being read, or on
  the file with the comment box, ticks the checkbox but leaves the file open.
  It collapses once the user scrolls to another file. Collapses above the
  visible rows keep those rows in place.

`viewedUpdates(files:remote:held:)` makes the decision and is tested
without a view.
