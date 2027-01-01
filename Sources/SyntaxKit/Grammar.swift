import Foundation
import SwiftTreeSitter
import Synchronization
import TreeSitterBash
import TreeSitterCSS
import TreeSitterCSharp
import TreeSitterGo
import TreeSitterHCL
import TreeSitterHTML
import TreeSitterJSON
import TreeSitterJavaScript
import TreeSitterPython
import TreeSitterRuby
import TreeSitterRust
import TreeSitterSwift
import TreeSitterTOML
import TreeSitterTSX
import TreeSitterTypeScript
import TreeSitterYAML
import os

/// A `.scm` query file inside a SwiftPM resource bundle.
struct QueryFile: Sendable, Hashable {
    /// Bundle name without the `.bundle` extension. SwiftPM names it `<Package>_<Target>`.
    let bundle: String
    /// Path below the bundle's resource directory.
    let path: String

    /// A query shipped by a grammar package.
    static func grammar(_ target: String, _ file: String, package: String? = nil) -> QueryFile {
        QueryFile(bundle: "\(package ?? target)_\(target)", path: "queries/\(file).scm")
    }

    /// A query shipped in SyntaxKit's own resources.
    static func own(_ file: String) -> QueryFile {
        QueryFile(bundle: "Hermes_SyntaxKit", path: "Queries/\(file).scm")
    }
}

/// Reads query files from resource bundles found under a list of directories.
struct QueryStore: Sendable {
    /// Directories that may contain the `*.bundle` directories, searched in order.
    let roots: [URL]

    /// Searches the places SwiftPM resource bundles end up:
    /// - `Hermes.app/Contents/Resources`, where `build.sh` copies them (`Bundle.main.resourceURL`);
    /// - next to a command-line executable (`Bundle.main.bundleURL`);
    /// - next to the `.xctest` bundle under `swift test`. There `Bundle.main` is the
    ///   test runner, so the store walks up from the binary that contains this code.
    static let standard: QueryStore = {
        var roots = [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap { $0 }
        var info = Dl_info()
        if dladdr(#dsohandle, &info) != 0, let path = info.dli_fname {
            var url = URL(fileURLWithPath: String(cString: path))
            // X.xctest/Contents/MacOS/X -> the directory holding X.xctest.
            for _ in 0..<4 {
                url.deleteLastPathComponent()
                roots.append(url)
            }
        }
        return QueryStore(roots: roots)
    }()

    /// Returns the file's text, or `nil` when no root has the bundle or the file.
    func text(of file: QueryFile) -> String? {
        for root in roots {
            let bundle = root.appendingPathComponent("\(file.bundle).bundle")
            // The swiftbuild backend nests resources under Contents/Resources; the
            // native SwiftPM build system puts them at the bundle root.
            for directory in ["Contents/Resources", ""] {
                let url = bundle.appendingPathComponent(directory).appendingPathComponent(file.path)
                if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
            }
        }
        return nil
    }
}

extension Language {
    /// The tree-sitter parser table, or `nil` for plain text.
    var treeSitter: SwiftTreeSitter.Language? {
        switch self {
        case .swift: .init(tree_sitter_swift())
        case .typescript: .init(tree_sitter_typescript())
        case .tsx: .init(tree_sitter_tsx())
        case .javascript: .init(tree_sitter_javascript())
        case .go: .init(tree_sitter_go())
        case .rust: .init(tree_sitter_rust())
        case .csharp: .init(tree_sitter_c_sharp())
        case .python: .init(tree_sitter_python())
        case .ruby: .init(tree_sitter_ruby())
        case .json: .init(tree_sitter_json())
        case .bash: .init(tree_sitter_bash())
        case .hcl: .init(tree_sitter_hcl())
        case .yaml: .init(tree_sitter_yaml())
        case .toml: .init(tree_sitter_toml())
        case .html: .init(tree_sitter_html())
        case .css: .init(tree_sitter_css())
        case .plainText: nil
        }
    }

    /// The files that make up the highlight query, concatenated in order.
    var highlightFiles: [QueryFile] {
        let javaScript = QueryFile.grammar("TreeSitterJavaScript", "highlights")
        let jsx = QueryFile.grammar("TreeSitterJavaScript", "highlights-jsx")
        return switch self {
        case .swift: [.grammar("TreeSitterSwift", "highlights")]
        // The TypeScript queries only cover what TypeScript adds to JavaScript.
        case .typescript: [.grammar("TreeSitterTypeScript", "highlights"), javaScript]
        case .tsx: [.grammar("TreeSitterTSX", "highlights", package: "TreeSitterTypeScript"), jsx, javaScript]
        case .javascript: [jsx, .grammar("TreeSitterJavaScript", "highlights-params"), javaScript]
        case .go: [.grammar("TreeSitterGo", "highlights")]
        case .rust: [.grammar("TreeSitterRust", "highlights")]
        case .csharp: [.grammar("TreeSitterCSharp", "highlights")]
        case .python: [.grammar("TreeSitterPython", "highlights")]
        case .ruby: [.grammar("TreeSitterRuby", "highlights")]
        case .json: [.grammar("TreeSitterJSON", "highlights")]
        case .bash: [.grammar("TreeSitterBash", "highlights")]
        // tree-sitter-hcl ships no queries.
        case .hcl: [.own("highlights-hcl")]
        case .yaml: [.grammar("TreeSitterYAML", "highlights")]
        case .toml: [.grammar("TreeSitterTOML", "highlights")]
        case .html: [.grammar("TreeSitterHTML", "highlights")]
        case .css: [.grammar("TreeSitterCSS", "highlights")]
        case .plainText: []
        }
    }

    /// The files that make up the definition query: the grammar's `tags.scm` where
    /// it has one, then SyntaxKit's additions. Empty for languages without definitions.
    var definitionFiles: [QueryFile] {
        let javaScript = QueryFile.grammar("TreeSitterJavaScript", "tags")
        return switch self {
        case .swift: [.grammar("TreeSitterSwift", "tags"), .own("definitions-swift")]
        case .typescript:
            [.grammar("TreeSitterTypeScript", "tags"), javaScript, .own("definitions-typescript")]
        case .tsx:
            [.grammar("TreeSitterTSX", "tags", package: "TreeSitterTypeScript"), javaScript, .own("definitions-typescript")]
        case .javascript: [javaScript, .own("definitions-javascript")]
        case .go: [.grammar("TreeSitterGo", "tags"), .own("definitions-go")]
        case .rust: [.grammar("TreeSitterRust", "tags"), .own("definitions-rust")]
        case .csharp: [.grammar("TreeSitterCSharp", "tags"), .own("definitions-csharp")]
        case .python: [.grammar("TreeSitterPython", "tags"), .own("definitions-python")]
        case .ruby: [.grammar("TreeSitterRuby", "tags"), .own("definitions-ruby")]
        case .bash: [.own("definitions-bash")]
        case .hcl: [.own("definitions-hcl")]
        case .json, .yaml, .toml, .html, .css, .plainText: []
        }
    }

    /// The files that make up the query for local variables and their scopes. Empty for
    /// languages without local lookup. Of the grammars' own `locals.scm` files, only the C#
    /// one is complete enough to use.
    var localFiles: [QueryFile] {
        switch self {
        case .swift: [.own("locals-swift")]
        case .typescript, .tsx: [.own("locals-ecmascript"), .own("locals-typescript")]
        case .javascript: [.own("locals-ecmascript"), .own("locals-javascript")]
        case .go: [.own("locals-go")]
        case .rust: [.own("locals-rust")]
        case .csharp: [.grammar("TreeSitterCSharp", "locals"), .own("locals-csharp")]
        case .python: [.own("locals-python")]
        case .ruby: [.own("locals-ruby")]
        case .bash, .hcl, .json, .yaml, .toml, .html, .css, .plainText: []
        }
    }

    /// The files that make up the query for names that only the declaring file can use. Empty for
    /// languages where another file can use any name, such as Go and Python.
    var visibilityFiles: [QueryFile] {
        switch self {
        case .swift: [.own("visibility-swift")]
        case .typescript, .tsx: [.own("visibility-ecmascript"), .own("visibility-typescript")]
        case .javascript: [.own("visibility-ecmascript")]
        case .go, .rust, .csharp, .python, .ruby, .bash, .hcl, .json, .yaml, .toml, .html, .css, .plainText: []
        }
    }
}

/// A compiled highlight query and the token kind of each of its captures.
struct HighlightQuery: Sendable {
    let query: Query
    /// Indexed by capture index.
    let kinds: [TokenKind?]
}

/// A compiled definition query. A match defines something when it has both a
/// `@name` capture and a `@definition.<kind>` capture.
struct DefinitionQuery: Sendable {
    let query: Query
    /// Indexed by capture index.
    let kinds: [DefinitionKind?]
    let nameCapture: Int
}

/// What a capture of a `locals-*.scm` query marks.
enum LocalCapture: String {
    /// A node that hides the names declared inside it from the code outside it.
    case scope = "local.scope"
    /// A scope that is a whole function, or a file or type whose code can declare locals.
    case functionScope = "local.scope.function"
    /// A declared name. It belongs to the innermost scope around it.
    case declaration = "local.definition"
    /// A declared name that belongs to the innermost function around it, such as a JavaScript `var`.
    case hoistedDeclaration = "local.definition.hoisted"
    /// A parameter list. The names that it declares are parameters.
    case parameters = "local.parameters"
    /// The value of a declaration. A name in the value never refers to the variable that the
    /// declaration creates. In Rust's `let x = x.trim()`, the second `x` refers to an earlier `x`.
    case value = "local.value"
    /// A name that is never a local, such as the member `name` in `user.name`.
    case excluded = "local.excluded"
}

/// A compiled query for local variables and their scopes.
struct LocalQuery: Sendable {
    let query: Query
    /// Indexed by capture index.
    let captures: [LocalCapture?]
}

/// A compiled query for the names that only the declaring file can use.
struct VisibilityQuery: Sendable {
    let query: Query
    /// The capture of a declared name that only the declaring file can use, unless a separate statement exports it.
    let privateCapture: Int
    /// The capture of a name that a separate statement exports, such as `a` in `export { a }`.
    let exportedCapture: Int?
}

/// Compiles and caches the per-language queries. Compiling one takes tens of
/// milliseconds, so each is built once per process.
enum Grammar {
    private static let log = Logger(subsystem: "SyntaxKit", category: "queries")

    private struct Cache {
        var highlights: [Language: HighlightQuery?] = [:]
        var definitions: [Language: DefinitionQuery?] = [:]
        var locals: [Language: LocalQuery?] = [:]
        var visibility: [Language: VisibilityQuery?] = [:]
        var identifierSymbols: [Language: Set<Int>] = [:]
    }

    private static let cache = Mutex(Cache())

    static func highlights(for language: Language) -> HighlightQuery? {
        cache.withLock { cache in
            if let cached = cache.highlights[language] { return cached }
            let query = highlights(for: language, store: .standard)
            cache.highlights[language] = .some(query)
            return query
        }
    }

    static func definitions(for language: Language) -> DefinitionQuery? {
        cache.withLock { cache in
            if let cached = cache.definitions[language] { return cached }
            let query = definitions(for: language, store: .standard)
            cache.definitions[language] = .some(query)
            return query
        }
    }

    static func locals(for language: Language) -> LocalQuery? {
        cache.withLock { cache in
            if let cached = cache.locals[language] { return cached }
            let query = locals(for: language, store: .standard)
            cache.locals[language] = .some(query)
            return query
        }
    }

    static func visibility(for language: Language) -> VisibilityQuery? {
        cache.withLock { cache in
            if let cached = cache.visibility[language] { return cached }
            let query = visibility(for: language, store: .standard)
            cache.visibility[language] = .some(query)
            return query
        }
    }

    /// The node symbols that are identifiers in `language`: every leaf node type
    /// named `identifier` or `*_identifier`, plus Bash variable and command names and
    /// Ruby constants and instance variables.
    static func identifierSymbols(for language: Language) -> Set<Int> {
        cache.withLock { cache in
            if let cached = cache.identifierSymbols[language] { return cached }
            var symbols = Set<Int>()
            if let grammar = language.treeSitter, !language.definitionFiles.isEmpty {
                for symbol in 0..<grammar.symbolCount {
                    guard let name = grammar.symbolName(for: symbol) else { continue }
                    let isIdentifier = name == "identifier"
                        || (name.hasSuffix("_identifier") && name != "heredoc_identifier")
                        || (language == .bash && (name == "variable_name" || name == "word"))
                        || (language == .ruby && (name == "constant" || name == "instance_variable"))
                    if isIdentifier { symbols.insert(symbol) }
                }
            }
            cache.identifierSymbols[language] = symbols
            return symbols
        }
    }

    static func highlights(for language: Language, store: QueryStore) -> HighlightQuery? {
        guard let query = compile(language.highlightFiles, for: language, store: store) else { return nil }
        let kinds = (0..<query.captureCount).map { index in
            query.captureName(for: index).flatMap(TokenKind.init(captureName:))
        }
        return HighlightQuery(query: query, kinds: kinds)
    }

    static func definitions(for language: Language, store: QueryStore) -> DefinitionQuery? {
        guard let query = compile(language.definitionFiles, for: language, store: store) else { return nil }
        let names = (0..<query.captureCount).map { query.captureName(for: $0) ?? "" }
        guard let nameCapture = names.firstIndex(of: "name") else { return nil }
        let kinds = names.map { name in
            name.hasPrefix("definition.") ? DefinitionKind(tagName: name.dropFirst("definition.".count)) : nil
        }
        return DefinitionQuery(query: query, kinds: kinds, nameCapture: nameCapture)
    }

    static func locals(for language: Language, store: QueryStore) -> LocalQuery? {
        guard let query = compile(language.localFiles, for: language, store: store) else { return nil }
        let captures = (0..<query.captureCount).map { index in
            query.captureName(for: index).flatMap(LocalCapture.init(rawValue:))
        }
        return LocalQuery(query: query, captures: captures)
    }

    static func visibility(for language: Language, store: QueryStore) -> VisibilityQuery? {
        guard let query = compile(language.visibilityFiles, for: language, store: store) else { return nil }
        let names = (0..<query.captureCount).map { query.captureName(for: $0) }
        guard let privateCapture = names.firstIndex(of: "private") else { return nil }
        return VisibilityQuery(query: query, privateCapture: privateCapture, exportedCapture: names.firstIndex(of: "exported"))
    }

    /// Concatenates `files` and compiles them for `language`. Returns `nil`, and logs
    /// why, when a file cannot be found or the query does not compile.
    private static func compile(_ files: [QueryFile], for language: Language, store: QueryStore) -> Query? {
        guard let grammar = language.treeSitter, !files.isEmpty else { return nil }
        var source = ""
        for file in files {
            guard let text = store.text(of: file) else {
                log.error("Missing query \(file.bundle).bundle/\(file.path) for \(language.rawValue). Searched \(store.roots.map(\.path))")
                return nil
            }
            source += text + "\n"
        }
        do {
            return try Query(language: grammar, data: Data(source.utf8))
        } catch {
            log.error("Query for \(language.rawValue) does not compile: \(String(describing: error))")
            return nil
        }
    }
}
