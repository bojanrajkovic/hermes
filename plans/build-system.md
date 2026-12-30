# Build system

Hermes is a Swift package. `swift build` compiles it, `build.sh` assembles and
signs the Mac app bundle, and `make` drives both. The Mac app has no Xcode
project. Xcode only provides the tools: `swift`, `codesign`, `iconutil`,
`notarytool`, and `stapler`.

The iPhone and iPad app builds with `xcodebuild`, from an Xcode project that
XcodeGen writes and git ignores. [ios.md](ios.md#building-for-ios) describes
signing, TestFlight uploads, and the commands that build the app.

```mermaid
flowchart LR
    make["make build"] --> deps["deps: macOS 26, swift, build.sh"]
    make --> icon["make-icon.swift, iconutil"]
    icon --> icns["build/AppIcon.icns"]
    make --> sh["build.sh"]
    sh --> swift["swift build"]
    swift --> bin[".build/.../Hermes and *.bundle"]
    bin --> app["build/Hermes.app"]
    icns --> app
    plist["Resources/Info.plist"] --> app
    app --> sign["codesign with Hermes.entitlements"]
```

## Everyday commands

| Command | What it does |
|---------|--------------|
| `make build` (or `make`) | Debug build into `build/Hermes.app`, signed with the identity in `DEV_IDENTITY`, or ad hoc when it's unset. [relay-client.md](relay-client.md#the-refresh-token) explains why a Developer ID stops Keychain prompts. |
| `make run` | Release build, then opens the app. A debug build scrolls the diff noticeably slower. |
| `make test` | Runs `swift test`. |
| `make check` | Runs `swift build` only. No bundle and no signing. |
| `make ios-check` | Compiles the `HermesShared` targets for the iOS simulator and writes to `build/ios`. See [ios.md](ios.md). |
| `make ios` | Builds the iPhone and iPad app for the simulator. Needs mise. |
| `make ios-project` | Writes `Mobile/HermesMobile.xcodeproj`, which you can open in Xcode. Needs mise. |
| `make testflight` | Archives the iPhone and iPad app, signs it with the Apple account that is signed in to Xcode, and uploads it to App Store Connect. `make ios-archive` stops after the archive. |
| `make release` | Release build into `build/Hermes.app`. `build.sh` strips the local symbols from a release executable. `.build/release/Hermes.dSYM` contains every symbol, so use it to symbolicate a crash report from that build. |
| `make packages` | Run after a version change in `Package.swift`. Resolves the packages and re-copies the four grammar scanners in `Sources/TreeSitterScanners`. After a hand edit to `Package.swift`, it fails until `Package.resolved` has the new hash. See [PROBLEMS.md](../PROBLEMS.md). |
| `make icon` | Draws both apps' icons. |
| `make install` | Copies the app to `/Applications` and registers it with LaunchServices. |
| `make clean` | Removes `build/`, `.build/`, and `dist/`. |
| `make help` | Lists every target. |

A change must pass `make check` and `make test`. A change to a target that
builds for iOS must also pass `make ios-check`, and a change under `Mobile/`
must pass `make ios`. Look at a UI change in the
running app too, because a view can compile and still lay out wrong.

## Tool versions

`mise.toml` at the repository root pins the tools that [mise](https://mise.jdx.dev)
installs. `mise install` installs them, and a shell with mise activated puts
them on `PATH` anywhere in the repository.

| Tool | Used by |
|------|---------|
| Node | The relay in `relay/`: its checks, its deploy, and the scripts that verify the deployed Worker. |
| pnpm | The relay's package manager. [relay.md](relay.md#packages) describes its settings. |
| XcodeGen | `make ios-project`, which writes the iPhone and iPad app's Xcode project. |

`make relay-check` and the iOS `make` targets run these tools through mise, and the
workflows install the same versions with `jdx/mise-action`, so a version
changes in one place.

Swift comes from Xcode, and `mise.toml` doesn't pin it. mise can install a
swift.org toolchain, and that toolchain compiles the package and passes the
tests. It can't run `scripts/make-icon.swift`, which `make build` needs: its
script interpreter doesn't load AppKit. The macOS SDK, `codesign`, and
`iconutil` come from Xcode either way, so the Xcode version decides what
builds.

`.xcode-version` names that Xcode. Three things read it:

- **[xcodes](https://github.com/XcodesOrg/xcodes).** `xcodes install` with no
  argument installs the version in the file.
- **The Makefile.** It looks for that version in `/Applications`, under the
  name xcodes gives it (`Xcode-<version>.0.app`) or the name GitHub's runners
  give it (`Xcode_<version>.app`). When it finds one, it sets
  `DEVELOPER_DIR`, so every command `make` runs uses that Xcode. The machine's
  `xcode-select` choice stays as it is, so other projects keep using the Xcode
  it points at.
- **`make deps`.** It fails when `xcodebuild -version` reports another
  version, and says to run `xcodes install`.

`swift build` run outside `make` uses whatever `xcode-select` points at.
The setting lives in the Makefile and not in `mise.toml`: `git` on macOS
runs through Xcode too, so a `DEVELOPER_DIR` that mise set for a version not
yet installed would stop `git` working in this directory.

## Dependency updates

[Renovate](https://docs.renovatebot.com) opens pull requests for dependency
updates. `renovate.json` extends a shared preset,
`github>bojanrajkovic/renovate-config`, and adds the rules this repository
needs. The preset merges minor, patch, and digest updates once their checks
pass, and leaves majors and 0.x minors for a person.

| Dependency | File | Merges on its own |
|------------|------|-------------------|
| Node and pnpm | `mise.toml` | Minor and patch |
| The relay's lint, format, test, and type packages | `relay/package.json` | Minor and patch, once CI passes |
| The packages the relay imports, and Wrangler | `relay/package.json` | No |
| The relay's weekly lockfile refresh | `relay/pnpm-lock.yaml` | No |
| Actions | `.github/workflows/` | No |
| Swift packages | `Package.swift` | No |
| Xcode | `.xcode-version` | No |

A merge under `relay/` deploys the relay. So nothing that changes its bundle,
or the workflows that build, attest, and check it, merges without a person.
The lockfile refresh counts, because it moves the packages that the relay's
own packages depend on.

Renovate reads `.package(url:)` calls, so `Package.swift` writes each
dependency that way and has no helper function for them. A Swift update
changes `Package.swift` only: Renovate doesn't write `Package.resolved` for
packages named by URL, and four grammars have a copied scanner that must
match their version ([PROBLEMS.md](../PROBLEMS.md)).

`scripts/renovate/swift-packages.sh` finishes the update. Renovate runs it as
a post-upgrade task, in the same commit as the version change.

```mermaid
sequenceDiagram
    participant R as Renovate's worker
    participant G as The package's repository
    participant P as Pull request branch
    participant C as CI: Compile and test (macOS)
    Note over R: Changes a version in Package.swift
    R->>G: which commit is the new tag?
    R->>G: the scanner files at that commit
    Note over R: Writes Package.resolved and the copied scanner
    R->>P: one commit
    P->>C: starts
    Note over C: make packages, then fail if anything changed
```

- **The script runs no Swift and no package code.** `swift package resolve`
  would run the manifest of the version just brought in, and the worker holds
  a key that can write to every repository. The script only asks `git` for a
  tag's commit and fetches files.
- **It writes what SwiftPM would.** `Package.resolved` carries the SHA-256 of
  `Package.swift`, so the script can stamp it without SwiftPM.
- **It can't follow a package `Package.swift` doesn't name.** An update to
  `swift-tree-sitter` or `libghostty-spm` can move `tree-sitter` or
  `DisplayLink`, which only they depend on. The `Compile and
  test` job runs `make packages` first and fails if that changes any file. Run `make packages` on the branch
  and push the result.

Renovate learns of a new Xcode from `xcodereleases.com`, the feed xcodes
itself uses, and offers releases only, not betas or release candidates. A
`customDatasources` entry in `renovate.json` reads the feed. Install the new
Xcode before merging its update, or `make deps` fails.

Update pull requests are titled as plain sentences, such as "Update
dependency hono to v4.14.0", like the rest of this repository's commits. The
preset's `chore(deps):` prefixes are off.

## The package

`Package.swift` uses tools version 6.2, targets macOS 26 and iOS 27.1, and
compiles every Swift target in Swift 6 language mode.

- The library targets and the `Hermes` executable.
  [architecture.md](architecture.md) describes them.
- `HermesShared`, a library product of the targets that build for iOS.
  `make ios-check` builds it, and the iPhone and iPad app links it.
  [ios.md](ios.md) lists the targets.
- `TreeSitterScanners` is a C target. It holds scanner sources that four
  grammar packages do not compile when used as dependencies.
- Test targets under `Tests/`, named for the target they test:
  `DiffKitTests` for `DiffKit`, `HermesTests` for the app. A target gets a
  test target only when it has tests.
- `TestSupport`, a library target in `Tests/TestSupport`, holds helpers that
  several test targets share.
- Dependencies: `swift-tree-sitter`, the tree-sitter grammars,
  `libghostty-spm` for the terminal, and ZIPFoundation, which unpacks a
  repository's archive in the iOS app.

[PROBLEMS.md](../PROBLEMS.md) explains the pinned versions and the
scanner target.

## What `build.sh` does

`./build.sh [debug|release]` runs these steps:

1. `swift build -c <config>`.
2. Creates `build/Hermes.app` and copies the executable into `Contents/MacOS`.
3. Writes `Contents/Info.plist` from `Resources/Info.plist`, replacing
   `__SHORT_VERSION__` with the version and `__BUILD_VERSION__` with a
   timestamp, and writes `Contents/PkgInfo`.
4. Copies every SwiftPM resource bundle into `Contents/Resources`, except
   bundles whose name ends in `Tests.bundle`. The app needs these bundles for
   tree-sitter queries, the Markdown renderer, and the terminal's resources.
5. Copies `build/AppIcon.icns` when it exists.
6. When `PROVISION_PROFILE` is set to a file that exists, copies that file to
   `Contents/embedded.provisionprofile`.
7. Signs the app with `Hermes/Hermes.entitlements`. If the identity in
   `SIGN_IDENTITY` is not available, it signs ad hoc.

The entitlements file turns the App Sandbox off. Hermes runs `gh`, `git`, and
`claude`, and reads checkouts outside its container. For a release,
`make sign` signs the app again with `Hermes/Release.entitlements`. See
[iCloud and the provisioning profile](#icloud-and-the-provisioning-profile).

## App icon

`scripts/make-icon.swift` draws the icon with Core Graphics: a pull request
mark with a gold wing on a dark blue tile. It writes PNGs for every size to
`build/AppIcon.iconset`, and `iconutil` packs them into `build/AppIcon.icns`.
The same run writes the iPhone and iPad app's icon, one opaque 1024-pixel
square, into `Mobile/App/Assets.xcassets`. `make` regenerates the icons when
the script changes. No icon file is checked in.

## Version

`make` picks the version from the first of these that exists:

1. `VERSION=` on the command line.
2. An exact `vX.Y.Z` git tag at `HEAD`.
3. The `VERSION` file.

`make print-version` shows the result and where it came from. The iPhone and
iPad app has the same version, and [ios.md](ios.md#versions) says how its build
number is set.

## Tests

`make test` runs the tests that need nothing but the machine.

The CI workflow, `.github/workflows/ci.yml`, runs on every pull request and
every push to `main`. The first job lists the changed paths. Each check job
runs only when the change touches that job's paths. The last job, `Check`, is
the only status check that `main` requires. It fails when any earlier job
failed or was cancelled. It passes when every earlier job passed or was
skipped. CI filters paths in a job instead of with a workflow-level `paths:`
filter. When `paths:` skips a workflow, GitHub leaves that workflow's
required checks pending, so the pull request can't merge.

```mermaid
flowchart LR
    C[Find changed paths] --> S[Compile and test]
    C --> R[Lint, test, and bundle]
    C --> Z[zizmor]
    C --> K[Check]
    S --> K
    R --> K
    Z --> K
```

CI's `Compile and test` job runs `make check`, `make test`, and `make ios` on
GitHub's Xcode 27 image. It runs for a pull request or a push to `main` that
changes any of these:

- `Package.swift` or `Package.resolved`
- `Sources/`, `Tests/`, or `Mobile/`
- `scripts/make-icon.swift`
- `.xcode-version` or `mise.toml`
- the Makefile
- `ci.yml`

It first runs `make packages` and fails if that changes `Package.resolved` or
a copied scanner. `make ios` builds the iPhone and iPad app for the simulator.
CI never signs that app for distribution or uploads it.

Other tests run only when an environment variable is set:

| Variable | What runs |
|----------|-----------|
| `HERMES_LIVE=1` | Read-only calls to github.com in `GitHubKitTests`, and a fetch from github.com in `RepoKitTests`. |
| `HERMES_LIVE_WEBHOOKS=1` | The `WebhookForwarderTests` test that forwards `bojanrajkovic/hermes-playground` and comments on a pull request there. Needs the `cli/gh-webhook` extension. |
| `HERMES_LIVE_RELAY=<url>` | The `RelayLiveTests` in `GitHubKitTests`: a relay's `/version`, and a connection to a tenant it does not have. They sign in to nothing and store nothing on the relay. |
| `HERMES_LIVE_DIR=<dir>` | `SessionsUITests` that start real terminals and write PNGs. `HERMES_LIVE_CLAUDE=1` adds the ones that start `claude`. |
| `HERMES_SNAPSHOT_DIR=<dir>` | `ChecksUITests` snapshots written as PNGs. |
| `HERMES_SNAPSHOT_COMMIT=owner/name@sha[#check-id]` | With `HERMES_SNAPSHOT_DIR`, a snapshot of the checks screen for that commit, with check run `check-id` selected. `HERMES_SNAPSHOT_SETTLE=<seconds>` sets how long the app waits before the snapshot, 6 seconds by default. Reads only. |
| `DIFFUI_RENDER=<dir>` | `RenderTests` in `DiffUITests`: renders of the diff viewer written as PNGs, a scroll timing, and a check that the list keeps its scroll position through a reload. The table below lists its inputs. |
| `HERMES_SHOW_IGNORED=1` | Run the Mac or iOS app with the ignore list switched off, so ignored repositories such as `hermes-playground` show again. The saved list doesn't change. |
| `HERMES_DEMO=1`, `HERMES_SCREEN=<screen>` | Read by a debug build of the iPhone and iPad app. See [ios.md](ios.md#building-for-ios). |
| `HERMES_TOKEN=<token>` | A debug build of the iPhone and iPad app signs in with this GitHub token, keeps the sign-in in memory instead of the Keychain, and loads its lists from GitHub. The app writes to GitHub as that user. See [ios.md](ios.md#building-for-ios). |
| `HERMES_LIVE_ARCHIVE=<owner>/<name>@<commit>`, `HERMES_LIVE_SYMBOL=<name>` | Read by `swift test --filter DiffUITests.LiveArchiveTests`. The test downloads that commit's archive from GitHub, unpacks it, and searches it for the symbol. It prints the archive's size, the unpacked size, how long each step took, and the Mac's load average. |
| `HERMES_LIVE_ZIP=<file>`, `HERMES_LIVE_ROUNDS=<count>` | Read by the same test. With `HERMES_LIVE_ZIP`, the test saves the downloaded archive to the file, and a later run unpacks the file instead of downloading. With `HERMES_LIVE_ROUNDS`, the test runs the searches that many times, so a profiler has time to sample them. |
| `HERMES_SCROLL_BENCH=<file>` | Run the app's executable with this set to `$TMPDIR/bench.txt`, open a diff, and run `scripts/scroll-bench.sh <name>`. The diff scrolls down and up for six seconds; step times go to the file and a time profile to `$TMPDIR/<name>.trace`. `scripts/profile-hot.py <xml>` totals the profile by function. |
| `MARKDOWNUI_SNAPSHOT_DIR=<dir>` | Renders every `*.md` file in the directory in light and dark. |
| `DIFFUI_SUBMIT=<number>` | Submits a real review to that pull request in `bojanrajkovic/hermes-playground`. |
| `DIFFUI_WATCH=<number>` | Watches that playground pull request's threads for a minute. Reads only. |
| `DIFFUI_VIEWED=<number>` | Marks two files of that playground pull request viewed, one from Hermes and one through the API, checks each side sees the other's mark, then unmarks both. Takes about 40 seconds. |

These choose what `DIFFUI_RENDER` renders. Each needs `DIFFUI_RENDER` set.

| Variable | What it does |
|----------|--------------|
| `DIFFUI_DIFF=<file>` | The diff to render. The scroll timing fails without it, and the scroll-position check runs only when it is set. That check needs at least three files, each taller than the window. |
| `DIFFUI_PR=owner/name#number` | Renders that open pull request instead of `DIFFUI_DIFF`. |
| `DIFFUI_TREE=<dir>` | Renders a working tree against `DIFFUI_BASE=<ref>`, `HEAD` by default. |
| `DIFFUI_BRANCH=<checkout>#<branch>` | Renders one branch of the checkout's local stacks. |
| `DIFFUI_NAME=<name>` | The start of each PNG's file name, `diff` by default. |
| `DIFFUI_FONT=<points>` | The code font size. |
| `DIFFUI_EXPAND=<n>` | Reveals 20 lines of hidden region `n` in the first file that has hidden lines. |
| `DIFFUI_SCROLL=<n>` | Scrolls to file `n` before each render. |
| `DIFFUI_VIEWED=<number>` | When set, marks the first file viewed before the renders. The same variable runs the viewed-marks test in the table above. |
| `DIFFUI_REFERENCES=<name>` | Also renders the references to `name` in the docked pane. |
| `DIFFUI_FIND=<query>` | Also renders the find bar with the query's first match on screen. |
| `DIFFUI_REVIEW=1` | Renders the review views on `DIFFUI_PR`: comment popovers, Finish Review, and Outdated Comments. Drafts go to a temporary folder, and nothing is sent to GitHub. |
| `DIFFUI_DEFINE=<name>` | With `DIFFUI_REVIEW`, also renders a definition lookup of `name`. `DIFFUI_DEFINE_FROM=<path>` sets the file it starts from. |
| `DIFFUI_MARKDOWN=<text>` | With `DIFFUI_REVIEW`, picks the Markdown file shown as rendered Markdown: the first whose path contains the text. Without it, the review renders the first Markdown file. |
| `DIFFUI_LAYOUT=split` | Uses the split layout for the review renders and the scroll timing. Without it, both use the unified layout. |
| `DIFFUI_DARK` | When set, renders the review and `DIFFUI_LIVE_TREE` in dark mode. |
| `DIFFUI_AS_PR` | When set, times the scroll with the review views in the rows. |
| `DIFFUI_EXACT_HEIGHTS` | When set, times the scroll with exact row heights, as the app does. |
| `DIFFUI_PASSES=<n>` | Scrolls down and back up `n` times during the timing, for a profiler. |
| `DIFFUI_LIVE_PR=owner/name#number` | Watches that open pull request for two minutes and prints each reload. Push to its branch while it runs. Reads only. |
| `DIFFUI_LIVE_TREE=<dir>` | Watches a Hermes checkout's working tree, appends lines to `Sources/DiffKit/Notes.swift`, and writes PNGs that show whether the list kept its scroll position through the reload. Puts the file back afterwards. |

The app executable also renders its own screens. Run
`build/Hermes.app/Contents/MacOS/Hermes` with `HERMES_SNAPSHOT_DIR=<dir>` to
write PNGs of each screen in light and dark, with live GitHub data, and exit.
It only reads from GitHub, and it keeps its settings in a separate
`hermes-snapshots` defaults suite, so your saved settings stay untouched.
These variables add or limit
scenes:

| Variable | What it does |
|----------|--------------|
| `HERMES_SNAPSHOT_SCENES=<prefixes>` | Renders only the scenes whose names start with one of these comma-separated prefixes. |
| `HERMES_SNAPSHOT_ORG=<login>` | Adds two scenes for that organization: its inbox, and the issues of its repository with the most open issues. The organization must be one of the viewer's accounts. Without this variable, the snapshots leave out those scenes. |
| `HERMES_SNAPSHOT_LOCAL=owner/name` | Adds the repository's Local tab, opened on a branch with no pull request. |
| `HERMES_SNAPSHOT_MERGED=owner/name#number` | Adds that pull request, loaded by number, on its Conversation tab. |
| `HERMES_SNAPSHOT_CLOSED=owner/name#number` | Adds that issue, loaded by number. |

To test a notification on the Mac without a relay, run a debug build of
`build/Hermes.app` with `HERMES_RELAY_FRAME=<file>`. The file contains one
JSON event message, in the format that [relay.md](relay.md) describes. Five
seconds after launch, Hermes handles it as if a relay had sent it. The event
needs a `notify` object, and Allow Notifications must be on in Settings.

## Release

To cut a release, bump `VERSION` on `main`, then publish a release on GitHub
with a new tag `vX.Y.Z` and the release notes. Publishing creates the tag, and
`.github/workflows/release.yml` builds, signs, notarizes, and attests the app,
then attaches `Hermes-X.Y.Z-macos-arm64.zip`, its `.sha256`, and
`Hermes-X.Y.Z.dSYM.zip` to the release.
A tag ruleset lets only admins and the owner's GitHub App for releases create
tags. Publishing a release creates a tag, so only they can publish one.

The `release-notes` Claude skill prepares a release. It drafts the release
notes from the PRs merged since the last tag, opens a PR that bumps `VERSION`,
and creates a draft release for you to publish.

```mermaid
sequenceDiagram
    actor You
    participant GitHub
    participant Job as release.yml (xcode-27, environment "release")
    participant Apple as Apple notary service
    You->>GitHub: Publish release vX.Y.Z
    GitHub->>GitHub: Create tag vX.Y.Z
    GitHub->>Job: release published
    Job->>Job: Import certificate and notary key into a temporary keychain
    Job->>Job: make dist (check-version, build, sign)
    Job->>Apple: notarytool submit --wait
    Apple-->>Job: Accepted
    Job->>Job: Staple, zip, checksum, verify
    Job->>GitHub: Attest the zip's build provenance
    Job->>GitHub: make github-release (upload zip, .sha256, and dSYM zip)
```

The `release` environment holds these secrets and runs only from `v*` tags:

| Secret | Holds |
|---|---|
| `BUILD_CERTIFICATE_BASE64` | The Developer ID Application certificate and key, as a base64 `.p12` |
| `P12_PASSWORD` | The `.p12` password |
| `NOTARY_KEY_P8` | The App Store Connect API key that notarizes |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | That key's ID and issuer |
| `PROVISION_PROFILE_BASE64` | The Developer ID provisioning profile, in base64 |

The job creates a temporary keychain with a random password, and deletes it at
the end. It writes the provisioning profile to a file in the runner's temporary
directory and passes the path to `make dist` as `PROVISION_PROFILE`. The
job reads the signing identity from the certificate, and `make sign` reads the
team ID from the profile.

Immutable releases stay off: the job uploads the zip after the release is
published, and an immutable release refuses new assets. If the job fails, the
release stays published without assets. Re-run the job, or upload from a local
build (below). `make github-release` replaces assets an earlier attempt left.

### make dist

`make dist` runs the pipeline. It needs an exact `vX.Y.Z` tag at `HEAD` that
matches the `VERSION` file, a Developer ID certificate in a keychain
(`TEAM_ID` or `CERT_NAME`), the Developer ID provisioning profile
(`PROVISION_PROFILE`), and the notary API key stored once with
`make notary-setup NOTARY_KEY=<.p8> NOTARY_KEY_ID=<id> NOTARY_ISSUER_ID=<uuid>`.

```
check-version → clean → release → sign → zip-notary → notarize → staple → zip-release → checksum → zip-dsym → check-launch → verify-release
```

Apple's notary service takes a zip, and stapling writes the ticket into the
app. So the zip that ships is made after stapling, not the one that was
notarized. The shipped zip leaves out resource forks and extended attributes.
`ditto` would store them as `._` files, which unzip tools other than Archive
Utility write into the bundle, and those break its signature. `make
github-release` uploads the zip, its checksum, and the dSYM zip to the
published release.

`build.sh` strips the release executable, so a crash report from a release
shows addresses where most function names would be. `Hermes-X.Y.Z.dSYM.zip`
contains that release's symbols. To turn an address into a name, unzip the
dSYM zip and pass `atos` the executable's load address and the address, both
from the crash report:

```sh
atos -o Hermes.dSYM/Contents/Resources/DWARF/Hermes -arch arm64 -l <load address> <address>
```

### iCloud and the provisioning profile

The ignore list syncs through iCloud's key-value store, which needs an
entitlement. At launch, macOS terminates an app that has this entitlement
unless the app is signed with a Developer ID certificate and contains a
provisioning profile that allows the entitlement. So the Mac app has two entitlements files:

| Build | Entitlements | Signature | Syncs |
|---|---|---|---|
| `make build`, `make run`, `make install` | `Hermes/Hermes.entitlements` | Ad hoc, or `DEV_IDENTITY` | No |
| `make sign`, `make dist` | `Hermes/Release.entitlements` | Developer ID, with the profile embedded | Yes |

`build.sh` copies the profile into the app. `make sign` then replaces
`__TEAM_ID__` in the release entitlements with the team ID from the profile, and
signs the app. It fails when `PROVISION_PROFILE` is empty, or when the file is
missing or empty.

`make check-launch` starts the app's executable, checks that it's still
running after five seconds, and stops it. `make verify-release` runs this check
because `codesign --verify` passes even when macOS would terminate the app at
launch over its entitlements.

### Releasing from your Mac

To release from your Mac instead of CI:

```sh
git fetch --tags && git checkout vX.Y.Z
make dist github-release TEAM_ID=XXXXXXXXXX PROVISION_PROFILE=<file>
```

### Checking a release

The attestation ties the zip to the workflow run that built it:

```sh
gh attestation verify Hermes-X.Y.Z-macos-arm64.zip --repo bojanrajkovic/hermes
```

mise's `github` backend checks the attestation itself when it installs Hermes.
