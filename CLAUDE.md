# Working in this repository

Hermes is a Mac app, and an iPhone and iPad app, for reviewing GitHub pull
requests. Both build from one Swift package in Swift 6 language mode. The Mac
app needs macOS 26 or newer and has no Xcode project. The iOS app needs iOS
27.1 or newer, and its Xcode project is generated, not checked in.

Read [PLAN.md](PLAN.md) and [PROGRESS.md](PROGRESS.md) first. Read
[plans/architecture.md](plans/architecture.md) before changing code.

## Documentation

* Keep PLAN.md as the index to the documentation for this codebase.

* Store specific in-depth documentation in plans/whatever.md.

* Record progress in PROGRESS.md. I should be able to tell a future agent "read PLAN.md and
  PROGRESS.md" and trust it's up to speed with this codebase.

* Documents describe the code as it is. When a fact changes, replace the stale lines.

## Pull requests

* You may push branches, open PRs, and merge a PR when the user says to merge it.

* This repository is public. Screenshots, fixtures, docs, code comments, commit messages, and PR
  text must not show or name the user's private repositories or organizations. Black out private sidebar rows and Inbox filter counts.

## Testing against GitHub

* When you exercise Hermes, the only repository it may write to is
  `bojanrajkovic/hermes-playground`. That covers `gh api` with POST, PATCH, PUT, or DELETE,
  reviews, comments, pushes, and any test that submits a review.

* Every other repository Hermes shows while you test it is read-only.

* The user ignores `hermes-playground` in Settings, so it doesn't show in their lists. To test
  against it, launch the app with `HERMES_SHOW_IGNORED=1`, which switches the ignore list off for
  that run without changing the saved setting.

## Target layout

* Logic goes in a `*Kit` target with no UI, so it is testable without a window.

* Each feature's views and models go in its own `*UI` target.

* A `*UI` target never imports another feature's `*UI` target. `MarkdownUI` and `HermesUI`
  are the exceptions: any `*UI` target may import them.

* The `Hermes` executable target is the only place features meet on the Mac. Navigation, the
  lists, and the wiring between features live there. On iOS that place is the `MobileShell`
  target. The Xcode app target in `Mobile/` contains only the entry point and assets.

* Mac-only code goes inside `#if os(macOS)`, and iOS views go inside `#if os(iOS)` in a `*UI`
  target or `MobileShell`. [plans/ios.md](plans/ios.md) says which targets build for iOS.

* Models are `@Observable @MainActor` classes. `GitHubClient` and `RepoCache` are actors.
  There is no `ObservableObject`.

* GitHub state has one home: `GitHubStore` in `StateKit`. Views and models read it and never keep
  their own copy. When two views disagree, remove the second source instead of syncing it.
  [plans/store.md](plans/store.md) describes the store.

## Build and test

* `make check` compiles. `make test` runs the tests. Run both after every change.

* `make build` assembles and signs `build/Hermes.app`. `make run` builds the optimized
  app and opens it.

* `make ios-check` compiles the targets that build for iOS. Run it after changing one of them.

* `make ios` builds the iPhone and iPad app for the simulator. Run it after a change under
  `Mobile/`. `make ios-project` writes the Xcode project, which you can open in Xcode.

* `make testflight` archives the app and uploads it from a developer's Mac. `make ios-archive`
  builds the archive without uploading it. Run either only when the user asks. CI never uploads
  a build.

* `relay/` is a Cloudflare Worker in TypeScript. After a change under `relay/`, run
  `make relay-check`, which also runs its tests. [plans/relay.md](plans/relay.md) describes it.

* `mise.toml` pins Node, pnpm, and XcodeGen. The relay uses pnpm, never npm: run its scripts from `relay/`
  with `mise x -- pnpm <script>`, and add a package with `mise x -- pnpm add`.

* For a UI change, also look at the result. Run the built executable with
  `HERMES_SNAPSHOT_DIR=<directory>` to write PNGs of every screen without opening the app.
  [plans/build-system.md](plans/build-system.md) lists the other test switches.

* Tests go where logic can be wrong: parsing, line math, command lines, GitHub decoding.
  Use swift-testing (`@Test`, `#expect`).

## UI

* Fonts and shared metrics come from `Theme` in `Sources/HermesUI/Theme.swift`. Add a token
  there before repeating a literal. [plans/design-system.md](plans/design-system.md) has the
  type scale. Pay attention to type weight and emphasis.

* The UI should make sense as a modern macOS app, with modern professional macOS idioms.
  Keep things simple.

* iOS screens follow modern iOS idioms. They must work on a folding iPhone both folded and
  unfolded, and on an iPad.

* When a feature adds a setting or needs setup, add it to the first-run setup wizard
  (`SetupSheet`) and its snapshot scenes in the same change, not only to Settings. On iOS,
  first-run setup is the sign-in flow.

* Follow [SWIFTUI-RULES.md](SWIFTUI-RULES.md). Code comments cite its section numbers.

## Dependencies

* Read [PROBLEMS.md](PROBLEMS.md) before changing a dependency version in `Package.swift`.
  Several grammar versions are tied to files in `Sources/TreeSitterScanners`.
