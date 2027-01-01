import Foundation
import SwiftTreeSitter

/// Syntax highlighting, identifier lookup, and definition search, built on tree-sitter.
///
/// Every function is synchronous, keeps no state between calls except compiled
/// queries, and is safe to call from any task or thread.
///
/// ## Lines and columns
///
/// Lines are the pieces of the source between line feeds (U+000A), so a result has
/// one entry per element of `source.components(separatedBy: "\n")`. A source that
/// ends in a line feed has an empty last line. In a CRLF file the carriage return is
/// the last code unit of its line. Do not count lines with `String.split`: Swift
/// treats `"\r\n"` as one `Character`, which is not equal to `"\n"`.
///
/// Line indexes and columns are zero-based. Columns and ranges count UTF-16 code units
/// from the start of the line, which matches `NSString` and `NSAttributedString`.
///
/// ## Fragments
///
/// The source does not have to be a whole file. Tree-sitter recovers from syntax
/// errors, so a diff hunk still gets tokens for the parts it can recognize. Recovery
/// is approximate: a hunk that starts inside a function can lose a keyword or two
/// near its edges. Highlight the whole file when it is available.
///
/// ## Limits
///
/// Sources larger than ``maximumSourceBytes`` or with a line longer than
/// ``maximumLineLength`` (minified code) are not parsed. They highlight as plain
/// text and have no identifiers or definitions.
///
/// ## Resources
///
/// The queries live in SwiftPM resource bundles: one per grammar package plus
/// `Hermes_SyntaxKit.bundle`. They are found next to the test bundle under `swift test`
/// and in `Contents/Resources` of the running app, so the app bundle must contain
/// every `*.bundle` directory from the build's products directory. When a bundle is
/// missing, the affected language highlights as plain text and an error is logged
/// under the `SyntaxKit` subsystem.
public enum Syntax {
    /// Sources with more UTF-8 bytes than this are not parsed.
    public static let maximumSourceBytes = 1_000_000
    /// Sources with a line of more UTF-16 code units than this are not parsed.
    public static let maximumLineLength = 5_000

    /// Splits each line of `source` into tokens.
    ///
    /// - Parameters:
    ///   - source: A whole file or a fragment of one.
    ///   - language: The language to parse as, usually from ``Language/init(path:firstLine:)``.
    /// - Returns: One array per line. A line's tokens are in order and cover it
    ///   completely, with ``TokenKind/plain`` filling whatever has no highlight, so an
    ///   empty line has no tokens. Plain-text and over-limit sources yield one plain
    ///   token per non-empty line.
    public static func highlight(_ source: String, language: Language) -> [[Token]] {
        let text = SourceText(source)
        var paint = [UInt8](repeating: TokenKind.plain.rawValue, count: text.units.count)

        if text.isParseable, let highlights = Grammar.highlights(for: language),
            let tree = parse(source, as: language)
        {
            var captures: [(range: NSRange, kind: TokenKind, pattern: Int)] = []
            let context = text.predicateContext
            for match in highlights.query.execute(in: tree) where match.allowed(in: context) {
                // Ruby captures every identifier as a method call unless it is a local
                // variable. Locals are not tracked, so such a pattern never applies.
                // shortcut: a bare call such as `name` highlights as a variable; run
                // locals.scm to tell the two apart.
                if !match.predicates.isEmpty, match.predicates.allSatisfy({ if case .isNot = $0 { true } else { false } }) {
                    continue
                }
                for capture in match.captures {
                    guard var kind = highlights.kinds[capture.index] else { continue }
                    // After a syntax error a Swift keyword can come back as an identifier.
                    if kind == .variable, language == .swift, capture.range.length <= 14,
                        capture.range.upperBound <= text.units.count,
                        swiftReservedWords.contains(text.string(in: capture.range))
                    {
                        kind = .keyword
                    }
                    captures.append((capture.range, kind, match.patternIndex))
                }
            }
            // Paint outer nodes first so the nodes inside them show through, and for
            // captures of one node paint the winner last.
            captures.sort {
                ($1.range.length, $0.kind.rank, $0.pattern) < ($0.range.length, $1.kind.rank, $1.pattern)
            }
            for capture in captures {
                let end = min(capture.range.upperBound, paint.count)
                for index in capture.range.location..<max(end, capture.range.location) {
                    paint[index] = capture.kind.rawValue
                }
            }
            if let root = tree.rootNode, root.hasError {
                paintStrayKeywords(under: root, into: &paint)
            }
        }

        return text.lineStarts.indices.map { index in
            let line = text.lineRange(index)
            var tokens: [Token] = []
            var start = line.lowerBound
            for index in line where index + 1 == line.upperBound || paint[index + 1] != paint[start] {
                // Every value in `paint` came from a TokenKind raw value.
                let kind = TokenKind(rawValue: paint[start]) ?? .plain
                tokens.append(Token(range: (start - line.lowerBound)..<(index + 1 - line.lowerBound), kind: kind))
                start = index + 1
            }
            return tokens
        }
    }

    /// Paints the keywords the highlight query missed because of a syntax error.
    ///
    /// Most highlight patterns name a keyword inside its statement, such as
    /// `(if_statement "if")`. In a fragment the statement often fails to parse, which
    /// leaves the keyword as a bare token no pattern matches. A keyword is an
    /// anonymous token spelled in lowercase letters; only unpainted ones change.
    private static func paintStrayKeywords(under root: Node, into paint: inout [UInt8]) {
        let cursor = root.treeCursor
        walk: while true {
            guard let node = cursor.currentNode else { break }
            if node.childCount == 0, !node.isNamed, !node.isMissing {
                let range = node.range
                if range.length > 1, range.upperBound <= paint.count,
                    paint[range.location..<range.upperBound].allSatisfy({ $0 == TokenKind.plain.rawValue }),
                    node.nodeType?.utf8.allSatisfy({ (0x61...0x7A).contains($0) }) == true
                {
                    for index in range.location..<range.upperBound { paint[index] = TokenKind.keyword.rawValue }
                }
            }
            // Subtrees without errors were matched by the query as usual.
            if node.hasError, cursor.goToFirstChild() { continue }
            while !cursor.gotoNextSibling() {
                if !cursor.gotoParent() { break walk }
            }
        }
    }

    /// Words Swift reserves, so none of them can be a variable name without backticks.
    private static let swiftReservedWords: Set<String> = [
        "associatedtype", "class", "deinit", "enum", "extension", "fileprivate", "func", "import",
        "init", "inout", "internal", "let", "private", "protocol", "public", "rethrows", "static",
        "struct", "subscript", "typealias", "var", "break", "case", "catch", "continue", "default",
        "defer", "do", "else", "fallthrough", "for", "guard", "if", "in", "repeat", "return", "throw",
        "switch", "where", "while", "as", "is", "throws", "try",
    ]

    /// Finds the identifiers go-to-definition can start from: names of functions,
    /// types, variables, and properties. Keywords, literals, and comments are excluded.
    ///
    /// - Returns: One entry per line. Every line is empty for languages without
    ///   definition support (JSON, YAML, TOML, HTML, CSS, plain text) and for
    ///   over-limit sources.
    public static func identifiers(in source: String, language: Language) -> IdentifierMap {
        parsedIdentifiers(in: source, language: language)
            ?? IdentifierMap(lines: Array(repeating: [], count: SourceText(source).lineStarts.count))
    }

    /// Finds the lines that use `name` as an identifier. It matches identifier nodes
    /// only, so it skips comments, strings, and other text that contains the word.
    /// A definition counts as a use.
    ///
    /// - Parameters:
    ///   - name: The exact, case-sensitive identifier.
    ///   - source: A whole source file.
    ///   - language: The file's language.
    /// - Returns: Zero-based line indexes in ascending order, without duplicates.
    ///   `nil` when the source can't be parsed: the language has no definition
    ///   support, or the source is over the size limits.
    public static func references(named name: String, in source: String, language: Language) -> [Int]? {
        guard let map = parsedIdentifiers(in: source, language: language) else { return nil }
        return map.lines.indices.filter { line in map.lines[line].contains { $0.name == name } }
    }

    /// Walks the parse tree and collects each line's identifiers. Returns `nil` when the
    /// language has no identifier grammar or the source can't be parsed.
    private static func parsedIdentifiers(in source: String, language: Language) -> IdentifierMap? {
        let text = SourceText(source)
        var lines = [[Identifier]](repeating: [], count: text.lineStarts.count)
        let symbols = Grammar.identifierSymbols(for: language)
        guard text.isParseable, !symbols.isEmpty, let root = parse(source, as: language)?.rootNode else { return nil }

        let cursor = root.treeCursor
        walk: while true {
            if let node = cursor.currentNode, node.childCount == 0, symbols.contains(node.symbol),
                // In Bash a `word` is only a name where it is the command being run.
                node.nodeType != "word" || node.parent?.nodeType == "command_name"
            {
                let start = node.pointRange.lowerBound
                // Tree-sitter counts columns in bytes of the UTF-16 input.
                let column = Int(start.column) / 2
                let range = node.range
                if range.length > 0, lines.indices.contains(Int(start.row)) {
                    lines[Int(start.row)].append(Identifier(name: text.string(in: range), range: column..<(column + range.length)))
                }
            }
            if cursor.goToFirstChild() { continue }
            while !cursor.gotoNextSibling() {
                if !cursor.gotoParent() { break walk }
            }
        }
        return IdentifierMap(lines: lines)
    }

    /// Finds where `source` defines `name`.
    ///
    /// Definitions are functions, methods, types, type aliases, modules, fields and
    /// properties, enum cases, top-level constants and variables, and in HCL the
    /// `resource`, `data`, `variable`, `output`, `module`, and `locals` entries.
    /// In JavaScript, TypeScript, Python, and Rust, a name that an import brings
    /// into the file is a definition of kind ``DefinitionKind/import``.
    /// Parameters aren't definitions, and neither are local variables in most
    /// languages. To find a parameter or a local variable, use
    /// ``localDefinition(named:in:language:line:utf16Column:)``.
    ///
    /// A file that does not contain `name` returns without being parsed, so this is
    /// cheap to run over every file a repository search turns up.
    ///
    /// - Parameters:
    ///   - name: The exact, case-sensitive identifier.
    ///   - source: A whole source file.
    ///   - language: The file's language.
    /// - Returns: The definitions in source order. Empty when there are none, the
    ///   language has no definition support, or the source is over the limits.
    public static func definitions(named name: String, in source: String, language: Language) -> [Definition] {
        guard !name.isEmpty, source.contains(name), let definitions = Grammar.definitions(for: language) else {
            return []
        }
        let text = SourceText(source)
        guard text.isParseable, let tree = parse(source, as: language) else { return [] }

        let needle = Array(name.utf16)
        let context = text.predicateContext
        var found: [Int: (kind: DefinitionKind, start: Point)] = [:]
        for match in definitions.query.execute(in: tree) {
            guard let nameCapture = match.captures.first(where: { $0.index == definitions.nameCapture }),
                let kind = match.captures.lazy.compactMap({ definitions.kinds[$0.index] }).first
            else { continue }
            var range = nameCapture.range
            var start = nameCapture.node.pointRange.lowerBound
            // A Ruby symbol names a definition without its colon: `attr_reader :size`.
            if nameCapture.node.nodeType == "simple_symbol" {
                range = NSRange(location: range.location + 1, length: range.length - 1)
                // Columns count bytes of the UTF-16 input.
                start = Point(row: Int(start.row), column: Int(start.column) + 2)
            }
            guard range.length == needle.count, text.units[range.location..<range.upperBound].elementsEqual(needle),
                match.allowed(in: context)
            else { continue }
            // Several patterns can match one name. Keep the most specific kind.
            if let existing = found[range.location], existing.kind.specificity >= kind.specificity { continue }
            found[range.location] = (kind, start)
        }

        return found.sorted { $0.key < $1.key }.map { _, definition in
            let line = Int(definition.start.row)
            return Definition(
                line: line,
                utf16Column: Int(definition.start.column) / 2,
                kind: definition.kind,
                lineText: text.string(in: NSRange(text.lineRange(line))).trimmingCharacters(in: ["\r"])
            )
        }
    }

    /// Finds the declaration of the local variable or parameter that a use of `name` refers to.
    ///
    /// When the use is itself a declaration, returns that declaration. Otherwise, the lookup takes
    /// the innermost scope around the use that declares the name, and returns one of these:
    ///
    /// 1. The nearest declaration before the use.
    /// 2. If every declaration in the scope comes after the use, the first of them. A closure can
    ///    use a `const` that is declared below it, for example.
    ///
    /// In Swift, Go, and Rust, a name refers to the outer declaration until the line that declares
    /// the name again. For those languages, the lookup considers a declaration after the use only
    /// when no scope around the use has a declaration before it.
    ///
    /// - Parameters:
    ///   - name: The exact, case-sensitive identifier.
    ///   - source: A whole source file.
    ///   - language: The file's language.
    ///   - line: The zero-based line of the use.
    ///   - utf16Column: The zero-based UTF-16 offset of the use within its line.
    /// - Returns: A definition of kind ``DefinitionKind/variable`` or ``DefinitionKind/parameter``.
    ///   Returns `nil` in these cases:
    ///   - `name` isn't at the position.
    ///   - No scope around the use declares `name`.
    ///   - The use can't be a local, such as the member `name` in `user.name`.
    ///   - SyntaxKit has no local lookup for the language.
    ///   - The source is over the limits.
    public static func localDefinition(
        named name: String, in source: String, language: Language, line: Int, utf16Column: Int
    ) -> Definition? {
        guard let locals = localDeclarations(of: name, in: source, language: language),
            let found = locals.declaration(line, utf16Column),
            let line = locals.text.lineStarts.lastIndex(where: { $0 <= found.start })
        else { return nil }
        return Definition(
            line: line,
            utf16Column: found.start - locals.text.lineStarts[line],
            kind: found.isParameter ? .parameter : .variable,
            lineText: locals.text.string(in: NSRange(locals.text.lineRange(line))).trimmingCharacters(in: ["\r"])
        )
    }

    /// Finds the lines that use the local variable or parameter that `name` refers to at a position.
    /// The line that declares it counts as a use. The result leaves out uses of any other declaration
    /// with the same name, such as another function's local or a shadowing declaration.
    ///
    /// - Parameters:
    ///   - name: The exact, case-sensitive identifier.
    ///   - source: A whole source file.
    ///   - language: The file's language.
    ///   - line: The zero-based line of the use.
    ///   - utf16Column: The zero-based UTF-16 offset of the use within its line.
    /// - Returns: Zero-based line indexes in ascending order, without duplicates. Returns `nil` when
    ///   ``localDefinition(named:in:language:line:utf16Column:)`` returns `nil` for the position.
    public static func localReferences(
        named name: String, in source: String, language: Language, line: Int, utf16Column: Int
    ) -> [Int]? {
        guard let locals = localDeclarations(of: name, in: source, language: language),
            let found = locals.declaration(line, utf16Column),
            let map = parsedIdentifiers(in: source, language: language)
        else { return nil }
        return map.lines.indices.filter { line in
            map.lines[line].contains { $0.name == name && locals.declaration(line, $0.range.lowerBound)?.start == found.start }
        }
    }

    /// Finds the lines that use `name` when only this file can use it. Only the declaring file can
    /// use a Swift declaration marked `private` or `fileprivate`, or a name that a JavaScript or
    /// TypeScript module declares at its top level without exporting it. The result leaves out uses
    /// of a local variable or a parameter with the same name.
    ///
    /// - Parameters:
    ///   - name: The exact, case-sensitive identifier.
    ///   - source: A whole source file.
    ///   - language: The file's language.
    /// - Returns: Zero-based line indexes in ascending order, without duplicates. Returns `nil` in
    ///   these cases:
    ///   - The file doesn't define `name`, or it imports `name`.
    ///   - Another file can use one of the file's definitions of `name`.
    ///   - The language's `visibilityFiles` list is empty.
    ///   - The source is over the limits.
    public static func filePrivateReferences(named name: String, in source: String, language: Language) -> [Int]? {
        guard let visibility = Grammar.visibility(for: language) else { return nil }
        let definitions = definitions(named: name, in: source, language: language)
        let text = SourceText(source)
        guard !definitions.isEmpty, let tree = parse(source, as: language) else { return nil }

        let needle = Array(name.utf16)
        let context = text.predicateContext
        var privateStarts: Set<Int> = []
        for match in visibility.query.execute(in: tree) {
            for capture in match.captures where capture.index == visibility.privateCapture || capture.index == visibility.exportedCapture {
                let range = capture.range
                guard range.length == needle.count, text.units[range.location..<range.upperBound].elementsEqual(needle),
                    match.allowed(in: context)
                else { continue }
                if capture.index == visibility.exportedCapture { return nil }
                privateStarts.insert(range.location)
            }
        }
        let starts = Set(definitions.map { text.lineStarts[$0.line] + $0.utf16Column })
        guard starts.isSubset(of: privateStarts), let map = parsedIdentifiers(in: source, language: language) else { return nil }

        // Skip a use that refers to a local variable or a parameter with the same name.
        let locals = localDeclarations(of: name, in: source, language: language)
        return map.lines.indices.filter { line in
            map.lines[line].contains { identifier in
                guard identifier.name == name else { return false }
                guard let local = locals?.declaration(line, identifier.range.lowerBound) else { return true }
                return starts.contains(local.start)
            }
        }
    }

    /// Where a local's declared name starts, the scope that it belongs to, and whether it is a parameter.
    private typealias LocalDeclaration = (start: Int, scope: NSRange, isParameter: Bool)

    /// Parses `source` and collects its scopes and every declaration of `name`.
    ///
    /// - Returns: The source's text, and a function that takes the zero-based line and UTF-16 column
    ///   of a use of `name` and returns the declaration that the use refers to. Returns `nil` when
    ///   SyntaxKit has no local lookup for the language, or when the source is over the limits.
    private static func localDeclarations(
        of name: String, in source: String, language: Language
    ) -> (text: SourceText, declaration: (_ line: Int, _ utf16Column: Int) -> LocalDeclaration?)? {
        guard !name.isEmpty, let locals = Grammar.locals(for: language) else { return nil }
        let text = SourceText(source)
        let needle = Array(name.utf16)
        func isName(at range: NSRange) -> Bool {
            range.length == needle.count && range.upperBound <= text.units.count
                && text.units[range.location..<range.upperBound].elementsEqual(needle)
        }
        guard text.isParseable, let tree = parse(source, as: language) else { return nil }

        var scopes: [(range: NSRange, isFunction: Bool)] = []
        var parameterLists: [NSRange] = []
        var values: [(range: NSRange, declaration: NSRange)] = []
        var excluded: Set<Int> = []
        var declared: [Int: Bool] = [:]  // Where each declared name starts, and whether it is hoisted.
        let context = text.predicateContext
        for match in locals.query.execute(in: tree) {
            for capture in match.captures {
                let range = capture.range
                switch locals.captures[capture.index] {
                case .scope: scopes.append((range, false))
                case .functionScope: scopes.append((range, true))
                case .parameters: parameterLists.append(range)
                case .value: if let parent = capture.node.parent { values.append((range, parent.range)) }
                case .excluded: if isName(at: range) { excluded.insert(range.location) }
                case .declaration: if isName(at: range), match.allowed(in: context) { declared[range.location] = false }
                case .hoistedDeclaration: if isName(at: range), match.allowed(in: context) { declared[range.location] = true }
                case nil: break
                }
            }
        }

        return (text, { line, utf16Column in
            guard text.lineStarts.indices.contains(line), utf16Column >= 0 else { return nil }
            let use = text.lineStarts[line] + utf16Column
            guard isName(at: NSRange(location: use, length: needle.count)), !excluded.contains(use) else { return nil }

            /// Whether the use is in the value of the declaration that declares the name at `start`.
            func isInOwnValue(_ start: Int) -> Bool {
                values.contains { value in
                    value.range.contains(use) && value.declaration.contains(start) && start < value.range.location
                        // In `if let a = x, let b = a`, the value of `a` lies between `a` and the use.
                        && !values.contains { $0.range.location > start && $0.range.location < value.range.location }
                }
            }

            let candidates = declared.compactMap { start, isHoisted -> (start: Int, scope: NSRange)? in
                let scope = scopes.filter { $0.range.contains(start) && ($0.isFunction || !isHoisted) }
                    .min { $0.range.length < $1.range.length }?.range
                guard let scope, scope.contains(use), !excluded.contains(start), !isInOwnValue(start) else { return nil }
                return (start, scope)
            }
            let earlier = candidates.filter { $0.start < use }
            let visible = language.declaresLocalsInOrder && !earlier.isEmpty ? earlier : candidates
            let innermost = visible.map(\.scope.length).min()
            let inScope = visible.filter { $0.scope.length == innermost }
            let found = candidates.first { $0.start == use }
                ?? inScope.filter { $0.start < use }.max { $0.start < $1.start }
                ?? inScope.min { $0.start < $1.start }
            guard let found else { return nil }

            // A name in a closure inside a parameter list belongs to the closure, not to the list.
            let isParameter = parameterLists.contains {
                $0.contains(found.start) && found.scope.location <= $0.location && $0.upperBound <= found.scope.upperBound
            }
            return (found.start, found.scope, isParameter)
        })
    }

    /// Parses with a fresh parser. Parsers are cheap to create and not thread-safe.
    private static func parse(_ source: String, as language: Language) -> MutableTree? {
        guard let grammar = language.treeSitter else { return nil }
        let parser = Parser()
        do {
            try parser.setLanguage(grammar)
        } catch {
            return nil
        }
        return parser.parse(source)
    }
}

extension DefinitionKind {
    /// Ranks kinds for a name that matched more than one pattern. A Rust function
    /// in an `impl` matches as both function and method; a TypeScript
    /// `const f = () => {}` matches as both function and constant.
    fileprivate var specificity: Int {
        switch self {
        case .method: 2
        case .function: 1
        default: 0
        }
    }
}

extension Language {
    /// Whether a name refers to the outer declaration until the line that declares the name again,
    /// as the first `user` does in `print(user); guard let user else { return }`.
    fileprivate var declaresLocalsInOrder: Bool {
        switch self {
        case .swift, .go, .rust: true
        default: false
        }
    }
}

/// A source string as UTF-16, with its line boundaries.
private struct SourceText {
    let units: [UInt16]
    /// Offset of the first code unit of each line.
    let lineStarts: [Int]
    /// False when the source is over the size or line-length limit.
    let isParseable: Bool

    init(_ source: String) {
        units = Array(source.utf16)
        var starts = [0]
        var longest = 0
        for (index, unit) in units.enumerated() where unit == 0x0A {
            longest = max(longest, index - starts[starts.count - 1])
            starts.append(index + 1)
        }
        longest = max(longest, units.count - starts[starts.count - 1])
        lineStarts = starts
        isParseable = source.utf8.count <= Syntax.maximumSourceBytes && longest <= Syntax.maximumLineLength
    }

    /// The range of a line, without its `"\n"`.
    func lineRange(_ line: Int) -> Range<Int> {
        lineStarts[line]..<(line + 1 < lineStarts.count ? lineStarts[line + 1] - 1 : units.count)
    }

    func string(in range: NSRange) -> String {
        String(decoding: units[range.location..<range.upperBound], as: UTF16.self)
    }

    /// Gives query predicates such as `#match?` the text of a node.
    var predicateContext: SwiftTreeSitter.Predicate.Context {
        SwiftTreeSitter.Predicate.Context(textProvider: { range, _ in
            range.upperBound <= units.count ? string(in: range) : nil
        })
    }
}
