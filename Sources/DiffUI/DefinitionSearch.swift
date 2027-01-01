import DiffKit
import Foundation
import RepoKit
import SyntaxKit

/// A place that defines a name.
struct DefinitionLocation: Hashable, Sendable, Identifiable {
    /// Path relative to the source tree's root.
    let path: String
    /// Zero-based.
    let line: Int
    let kind: DefinitionKind
    let lineText: String

    var id: String { "\(path):\(line)" }
}

/// Where a clicked or tapped identifier is in its file.
struct IdentifierPosition: Sendable {
    /// Zero-based.
    let line: Int
    /// Zero-based UTF-16 offset of the identifier within its line.
    let column: Int
    /// The file's diff when the position is in the file's old version. Nil when it's in the new version.
    let oldVersion: FileDiff?

    init(line: Int, column: Int, oldVersion: FileDiff? = nil) {
        self.line = line
        self.column = column
        self.oldVersion = oldVersion
    }

    /// Creates a position on a line of `diff`. The position is in the old version for a deleted line,
    /// and in the new version for an added line.
    ///
    /// - Parameter side: The version to use for an unchanged line, which is in both versions. Ignored for a
    ///   deleted or an added line.
    init(on line: DiffLine.Numbers, side: DiffSide = .right, column: Int, of diff: FileDiff) {
        switch line {
        case .context(let old, _) where side == .left, .deletion(let old): self.init(line: old - 1, column: column, oldVersion: diff)
        case .context(_, let new), .addition(let new): self.init(line: new - 1, column: column)
        }
    }
}

extension Language {
    /// Whether SyntaxKit can find definitions in the language.
    var hasDefinitions: Bool {
        switch self {
        case .json, .yaml, .toml, .html, .css, .plainText: false
        default: true
        }
    }
}

extension DefinitionKind {
    var label: String {
        switch self {
        case .function: "Function"
        case .method: "Method"
        case .type: "Type"
        case .constant: "Constant"
        case .variable: "Variable"
        case .parameter: "Parameter"
        case .property: "Property"
        case .module: "Module"
        case .import: "Import"
        }
    }

    var symbol: String {
        switch self {
        case .function, .method: "function"
        case .type: "t.square"
        case .constant: "c.square"
        case .variable: "v.square"
        case .property, .parameter: "p.square"
        case .module: "shippingbox"
        case .import: "arrow.down.square"
        }
    }
}

/// Finds definitions in a source tree. Nothing here touches the main actor.
enum DefinitionSearch {
    enum Outcome: Hashable, Sendable {
        /// The name is a local variable or parameter. `source` is the text of the file. For an
        /// identifier on a deleted line, it's the text of the old version.
        case local(DefinitionLocation, source: String)
        case found([DefinitionLocation])
        case notFound
        /// The name appears in this many files, none in a language with definition support.
        case unsupported(files: Int)
    }

    /// The most files that are read and parsed for one lookup.
    static let candidateLimit = 40

    /// Picks the files to look for a definition in, most likely first: the
    /// file the name was clicked in, then files in its directory, then files
    /// in its language, then the rest. Files in languages without definition
    /// support are dropped.
    ///
    /// - Parameters:
    ///   - paths: Files that contain the name, in any order, possibly repeated.
    ///   - origin: The file the name was clicked in.
    static func candidates(among paths: [String], origin: String, limit: Int = candidateLimit) -> [String] {
        Array(ranked(paths, origin: origin).lazy.filter { Language(path: $0).hasDefinitions }.prefix(limit))
    }

    /// Removes duplicate paths and orders the rest by closeness to `origin`:
    /// `origin` itself, files in its directory, files in its language, then the rest.
    static func ranked(_ paths: [String], origin: String) -> [String] {
        func directory(_ path: String) -> Substring { path[..<(path.lastIndex(of: "/") ?? path.startIndex)] }
        let language = Language(path: origin)
        return Set(paths)
            .map { path -> (rank: Int, path: String) in
                if path == origin { return (0, path) }
                if directory(path) == directory(origin) { return (1, path) }
                return (Language(path: path) == language ? 2 : 3, path)
            }
            .sorted { ($0.rank, $0.path) < ($1.rank, $1.path) }
            .map(\.path)
    }

    /// Returns the locations that aren't import lines. When every location is an
    /// import line, returns only the ones in `origin`, the file that contains the
    /// clicked name. A name imported from a relative path is usually defined in
    /// the repository. Dropping its import line leaves only that definition, so
    /// the click opens it without showing a list.
    static func preferred(_ locations: [DefinitionLocation], origin: String) -> [DefinitionLocation] {
        let declared = locations.filter { $0.kind != .import }
        return declared.isEmpty ? locations.filter { $0.path == origin } : declared
    }

    /// Looks for the local variable or parameter that `name` refers to at `position`.
    private static func local(
        name: String, origin: String, at position: IdentifierPosition, in tree: any SourceTree
    ) async -> Outcome? {
        let path: String
        let source: String
        if let diff = position.oldVersion {
            // The tree has only the new version, so undo the diff. For a deleted file, start from empty text.
            path = diff.oldPath ?? origin
            var new = ""
            if let newPath = diff.newPath {
                guard let text = try? await tree.readFile(newPath) else { return nil }
                new = text
            }
            source = oldText(newText: new, hunks: diff.hunks)
        } else {
            path = origin
            guard let text = try? await tree.readFile(path) else { return nil }
            source = text
        }
        return Syntax.localDefinition(
            named: name, in: source, language: Language(path: path), line: position.line, utf16Column: position.column
        ).map {
            .local(DefinitionLocation(path: path, line: $0.line, kind: $0.kind, lineText: $0.lineText), source: source)
        }
    }

    /// Looks for a local declaration of `name` in the clicked file. If `name` isn't a local there,
    /// searches the whole tree for its definitions, in candidate order.
    ///
    /// - Parameter position: Where the identifier is in `origin`. Nil skips the local lookup.
    static func find(
        name: String, origin: String, at position: IdentifierPosition? = nil, in tree: any SourceTree
    ) async throws -> Outcome {
        if let position, let local = await local(name: name, origin: origin, at: position, in: tree) { return local }

        let paths = try await tree.grep(word: name).map(\.path)
        // Grep stops at SourceTreeLimits.matches, possibly before the clicked file and its import line.
        let candidates = candidates(among: paths + [origin], origin: origin)
        guard !candidates.isEmpty else { return paths.isEmpty ? .notFound : .unsupported(files: Set(paths).count) }

        let found = await withTaskGroup(of: (Int, [DefinitionLocation]).self) { group in
            for (index, path) in candidates.enumerated() {
                group.addTask {
                    guard let source = try? await tree.readFile(path) else { return (index, []) }
                    let definitions = Syntax.definitions(named: name, in: source, language: Language(path: path))
                    return (index, definitions.map {
                        DefinitionLocation(path: path, line: $0.line, kind: $0.kind, lineText: $0.lineText)
                    })
                }
            }
            var byIndex: [Int: [DefinitionLocation]] = [:]
            for await (index, locations) in group { byIndex[index] = locations }
            return preferred(candidates.indices.flatMap { byIndex[$0] ?? [] }, origin: origin)
        }
        return found.isEmpty ? .notFound : .found(found)
    }
}

/// A source file prepared for display.
struct CodeFile: Sendable {
    struct Line: Sendable, Identifiable {
        /// Zero-based line index.
        let id: Int
        let source: String
        let text: AttributedString
        let identifiers: [Identifier]
    }

    let lines: [Line]

    /// Highlights a whole file and finds its identifiers.
    init(source: String, path: String) {
        let language = Language(path: path)
        let tokens = Syntax.highlight(source, language: language)
        let identifiers = Syntax.identifiers(in: source, language: language).lines
        var texts = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if texts.last == "" { texts.removeLast() }
        // The highlighter may count lines differently for unusual separators. Then the file shows plain.
        let isAligned = tokens.count >= texts.count && identifiers.count >= texts.count
        lines = texts.enumerated().map { index, text in
            let spans = LineStyler.spans(length: text.utf16.count, tokens: isAligned ? tokens[index] : [], emphasis: [])
            return Line(
                id: index, source: text, text: LineStyler.attributed(text, spans: spans, emphasisColor: .clear),
                identifiers: isAligned ? identifiers[index] : []
            )
        }
    }
}
