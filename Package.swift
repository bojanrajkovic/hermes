// swift-tools-version:6.2
import PackageDescription

// This package builds Hermes, a GitHub pull request reviewer for macOS. It
// also builds the library that the iPhone and iPad app links.
//
// Logic lives in small library targets with no UI (the `*Kit` targets), so it
// is testable without a window. Each feature's views live in their own `*UI`
// target. The `Hermes` executable is the shell that wires them together.
let swift6: [SwiftSetting] = [.swiftLanguageMode(.v6)]

let package = Package(
    name: "Hermes",
    platforms: [.macOS(.v26), .iOS("27.1")],
    products: [
        // The targets that build for iOS. `TreeSitterScanners` isn't listed because `SyntaxKit` depends on it.
        .library(
            name: "HermesShared",
            targets: [
                "GitHubKit", "RepoKit", "DiffKit", "SyntaxKit", "StateKit", "HermesUI", "MarkdownUI", "DiffUI", "ChecksUI",
                "AccountsUI", "MobileShell",
            ]
        ),
        // The share extension links this product for the code that turns a github.com link into a `hermes://` link.
        .library(name: "HermesLinks", targets: ["GitHubKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/tree-sitter/swift-tree-sitter", from: "0.25.0"),
        .package(url: "https://github.com/Lakr233/libghostty-spm.git", exact: "2.2.2026122402"),
        // The plain release tags omit the generated parser. These tags include it.
        .package(url: "https://github.com/alex-pinkus/tree-sitter-swift", exact: "0.7.4-with-generated-files"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-typescript", from: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-javascript", exact: "0.25.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-go", from: "0.25.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-rust", from: "0.24.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-c-sharp", from: "0.25.1"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-python", exact: "0.25.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-ruby", from: "0.23.1"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", from: "0.24.8"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-bash", from: "0.25.1"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-hcl", from: "1.2.0"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-yaml", exact: "0.7.2"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-toml", from: "0.7.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-html", from: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-css", exact: "0.25.0"),
        // Reads the zip archive of a repository that the iOS app downloads.
        .package(url: "https://github.com/weichsel/ZIPFoundation", from: "0.9.21"),
    ],
    targets: [
        // GitHub REST/GraphQL client, auth via `gh`, and the domain models.
        .target(name: "GitHubKit", swiftSettings: swift6),
        // Local git clones used to read files at a PR's head commit. On iOS, a downloaded archive of the commit.
        .target(name: "RepoKit", dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")], swiftSettings: swift6),
        // Unified diff parsing and review comment positions.
        .target(name: "DiffKit", swiftSettings: swift6),
        // The CSS, JavaScript, Python, and YAML grammar packages only compile their
        // scanner when built from their own directory, so as dependencies they
        // fail to link. This target holds copies of those four scanner.c files.
        // Keep them in step with the `exact:` versions above.
        .target(name: "TreeSitterScanners", cSettings: [.unsafeFlags(["-w"])]),
        // Tree-sitter syntax highlighting and definition lookup.
        .target(
            name: "SyntaxKit",
            dependencies: [
                "TreeSitterScanners",
                .product(name: "SwiftTreeSitter", package: "swift-tree-sitter"),
                .product(name: "TreeSitterSwift", package: "tree-sitter-swift"),
                .product(name: "TreeSitterTypeScript", package: "tree-sitter-typescript"),
                .product(name: "TreeSitterJavaScript", package: "tree-sitter-javascript"),
                .product(name: "TreeSitterGo", package: "tree-sitter-go"),
                .product(name: "TreeSitterRust", package: "tree-sitter-rust"),
                .product(name: "TreeSitterCSharp", package: "tree-sitter-c-sharp"),
                .product(name: "TreeSitterPython", package: "tree-sitter-python"),
                .product(name: "TreeSitterRuby", package: "tree-sitter-ruby"),
                .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
                .product(name: "TreeSitterBash", package: "tree-sitter-bash"),
                .product(name: "TreeSitterHCL", package: "tree-sitter-hcl"),
                .product(name: "TreeSitterYAML", package: "tree-sitter-yaml"),
                .product(name: "TreeSitterTOML", package: "tree-sitter-toml"),
                .product(name: "TreeSitterHTML", package: "tree-sitter-html"),
                .product(name: "TreeSitterCSS", package: "tree-sitter-css"),
            ],
            resources: [.copy("Queries")],
            swiftSettings: swift6
        ),

        // One store of everything Hermes knows about GitHub. Every screen reads from it.
        .target(name: "StateKit", dependencies: ["GitHubKit"], swiftSettings: swift6),

        // Shared type scale, metrics, and small reusable views.
        .target(name: "HermesUI", dependencies: ["StateKit", "GitHubKit"], swiftSettings: swift6),
        // GitHub-flavored Markdown (with Mermaid) and rendered Markdown diffs, in a web view.
        .target(name: "MarkdownUI", resources: [.copy("Page")], swiftSettings: swift6),
        // The diff viewer: review comments, go-to-definition.
        .target(
            name: "DiffUI",
            dependencies: ["HermesUI", "MarkdownUI", "GitHubKit", "StateKit", "RepoKit", "DiffKit", "SyntaxKit"],
            swiftSettings: swift6
        ),
        // CI check lists and the log viewer.
        .target(name: "ChecksUI", dependencies: ["HermesUI", "MarkdownUI", "GitHubKit", "StateKit"], swiftSettings: swift6),
        // Embedded terminal and Claude Code session launching.
        .target(
            name: "SessionsUI",
            dependencies: [
                "HermesUI", "GitHubKit", "RepoKit",
                .product(name: "GhosttyTerminal", package: "libghostty-spm"),
            ],
            swiftSettings: swift6
        ),
        // The sign-in screens, the account menu, and the model of the users signed in through device sign-in.
        .target(name: "AccountsUI", dependencies: ["HermesUI", "GitHubKit"], swiftSettings: swift6),
        // The iPhone and iPad app's shell. It wires the features together, as `Hermes` does on the Mac.
        .target(
            name: "MobileShell",
            dependencies: ["AccountsUI", "ChecksUI", "DiffUI", "MarkdownUI", "HermesUI", "StateKit", "GitHubKit", "RepoKit"],
            swiftSettings: swift6
        ),

        .executableTarget(
            name: "Hermes",
            dependencies: [
                "HermesUI", "MarkdownUI", "GitHubKit", "StateKit", "RepoKit", "DiffKit", "SyntaxKit", "DiffUI", "ChecksUI",
                "SessionsUI",
            ],
            swiftSettings: swift6
        ),

        .testTarget(name: "GitHubKitTests", dependencies: ["GitHubKit", "DiffKit", "TestSupport"], resources: [.copy("Fixtures")]),
        .testTarget(name: "RepoKitTests", dependencies: ["RepoKit", .product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        .testTarget(name: "DiffKitTests", dependencies: ["DiffKit"], resources: [.copy("Fixtures")]),
        .testTarget(name: "SyntaxKitTests", dependencies: ["SyntaxKit"]),
        .testTarget(name: "MarkdownUITests", dependencies: ["MarkdownUI"]),
        .testTarget(name: "DiffUITests", dependencies: ["DiffUI", "StateKit", "TestSupport"]),
        .testTarget(name: "ChecksUITests", dependencies: ["ChecksUI"], resources: [.copy("Fixtures")]),
        .testTarget(name: "SessionsUITests", dependencies: ["SessionsUI"]),
        .testTarget(name: "AccountsUITests", dependencies: ["AccountsUI", "GitHubKit", "TestSupport"]),
        .testTarget(name: "MobileShellTests", dependencies: ["MobileShell", "GitHubKit", "StateKit"]),
        .testTarget(name: "HermesTests", dependencies: ["Hermes", "HermesUI", "GitHubKit", "StateKit", "TestSupport"]),
        .testTarget(name: "StateKitTests", dependencies: ["StateKit", "GitHubKit", "TestSupport"]),
        // Helpers the test targets share.
        .target(name: "TestSupport", dependencies: ["GitHubKit"], path: "Tests/TestSupport", swiftSettings: swift6),
    ]
)
