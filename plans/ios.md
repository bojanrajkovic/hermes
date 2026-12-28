# iOS

Hermes for iPhone and iPad will share this package with the Mac app. The iOS
app doesn't exist yet, but the targets that it will use already compile for
iOS, and CI checks that they keep compiling.

## What builds for iOS

`Package.swift` declares macOS 26 and iOS 27.1. Its `HermesShared` library
product lists the targets that build for iOS. `SessionsUI` and the `Hermes`
executable build for macOS only, because sessions, the terminal, and the Mac
app's windows exist only on the Mac.

```mermaid
graph TD
    subgraph shared["HermesShared: macOS and iOS"]
        DiffUI --> DiffKit
        DiffUI --> SyntaxKit
        DiffUI --> RepoKit
        DiffUI --> MarkdownUI
        DiffUI --> HermesUI
        ChecksUI --> MarkdownUI
        ChecksUI --> HermesUI
        HermesUI --> StateKit
        StateKit --> GitHubKit
        SyntaxKit --> TreeSitterScanners
    end
    subgraph mac["macOS only"]
        Hermes --> SessionsUI
    end
    Hermes --> DiffUI
    Hermes --> ChecksUI
    SessionsUI --> HermesUI
```

A target that builds for iOS can still contain code that compiles only on
macOS:

| Target | What compiles on iOS |
|--------|----------------------|
| `DiffKit`, `SyntaxKit`, `TreeSitterScanners`, `StateKit` | Everything. |
| `GitHubKit` | Everything except the code that runs `gh`: reading the token, forwarding webhooks, and merging a whole stack. |
| `RepoKit` | The `SourceTree` protocol and the types it uses. The rest runs `git`. |
| `HermesUI` | Everything except the code built on AppKit. |
| `MarkdownUI` | The bundled page and its scripts, as resources. The views host the page in an AppKit web view, so they are Mac-only. |
| `DiffUI` | The models. The views are Mac-only, and so are the working-tree and local-branch sources. |
| `ChecksUI` | The check list's model and the log parser. The views and the log viewer are Mac-only. The check detail model is Mac-only too, because it stores the log viewer's model. |

On iOS, shared code works differently in these places:

- **`GitHubClient` needs a token function.** The initializer without a
  `token` argument reads the token from `gh`, so it exists on macOS only.
- **`DiffModel` reads only the diff from GitHub.** `RepoCache` is an empty
  type on iOS, because an iOS app can't run `git`. With an empty `RepoCache`,
  the model can't read files at the head commit, so hidden context, rendered
  Markdown, and definition lookups are unavailable on iOS. A diff that GitHub
  rejects as too large fails to load.

## Keeping Mac code out of the iOS build

Mac-only code goes inside `#if os(macOS)`. That covers views built on AppKit,
and code that starts a process, because iOS can't run `gh` or `git`.

- A file that is Mac-only throughout starts with `#if os(macOS)` and ends
  with `#endif`.
- A file with both shared and Mac-only code wraps only its Mac-only
  declarations in `#if os(macOS)`.
- Shared code that needs a platform type uses a small type alias.
  `PlatformImage` in `HermesUI` is `NSImage` or `UIImage`, and the diff's line
  colors use a private alias for `NSColor` or `UIColor`. Add an alias only
  when code on both platforms needs the type.

The tests run on macOS only.

## Building for iOS

```sh
make ios-check
```

`make ios-check` runs `xcodebuild` on the `HermesShared` scheme for the iOS
simulator and writes to `build/ios`. It uses `xcodebuild` because `swift build`
can't build for iOS. Xcode generates the scheme from the library product, so
`xcodebuild` works without an Xcode project. Xcode's iOS platform must be
installed.

The build signs each resource bundle ad hoc, as a simulator build of an app
does, so it fails on a bundle that `codesign` can't sign for iOS. See
[PROBLEMS.md](../PROBLEMS.md).

CI's `Compile and test` job runs `make ios-check` after the tests. Run
`make ios-check` yourself after changing a target that builds for iOS.
