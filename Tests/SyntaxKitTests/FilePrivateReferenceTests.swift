import Testing

@testable import SyntaxKit

@Suite struct FilePrivateReferences {
    private func lines(_ name: String, in source: String, _ language: Language) -> [Int]? {
        Syntax.filePrivateReferences(named: name, in: source, language: language)
    }

    // MARK: TypeScript and JavaScript

    private static let module = """
        import { load } from "./load";
        const limit = 10;
        function helper(n: number) {
          return n > limit;
        }
        export function run(count: number) {
          const limit = 3;
          return helper(limit) && load(count);
        }
        export const shown = limit;
        interface Props { max: number }
        const props: Props = { max: limit };
        """

    @Test func aTopLevelNameWithoutExportIsFilePrivate() {
        #expect(lines("helper", in: Self.module, .typescript) == [2, 7])
        #expect(lines("Props", in: Self.module, .typescript) == [10, 11])
        #expect(lines("props", in: Self.module, .typescript) == [11])
    }

    @Test func referencesLeaveOutUsesOfALocalWithTheSameName() {
        // Lines 6 and 7 use the local that `run` declares.
        #expect(lines("limit", in: Self.module, .typescript) == [1, 3, 9, 11])
    }

    @Test func anExportedOrImportedNameIsNotFilePrivate() {
        #expect(lines("run", in: Self.module, .typescript) == nil)
        #expect(lines("shown", in: Self.module, .typescript) == nil)
        #expect(lines("load", in: Self.module, .typescript) == nil)
        #expect(lines("count", in: Self.module, .typescript) == nil)
        #expect(lines("missing", in: Self.module, .typescript) == nil)
    }

    @Test(arguments: [
        "const a = 1;\nexport { a };",
        "const a = 1;\nexport { a as b };",
        "const a = 1;\nexport default a;",
        "const a = 1;\nmodule.exports = a;",
        "const a = 1;\nmodule.exports = { a };",
        "const a = 1;\nmodule.exports = { b: a };",
        "const a = 1;\nexports.b = a;",
        "const a = 1;\nexport class B { a = 2; }",
    ])
    func aNameThatAnotherStatementExportsOrDeclaresAgainIsNotFilePrivate(source: String) {
        #expect(lines("a", in: source, .javascript) == nil)
        #expect(lines("a", in: source, .typescript) == nil)
    }

    @Test func aTopLevelNameInJavaScriptAndTSXIsFilePrivate() {
        #expect(lines("a", in: "const a = 1;\nexport const b = a;", .javascript) == [0, 1])
        #expect(lines("Row", in: "function Row() { return <li /> }\nexport const List = () => <Row />;", .tsx) == [0, 1])
    }

    // MARK: Swift

    private static let swift = """
        private let limit = 10
        struct Cart {
            private var items: [Int] = []
            fileprivate func total() -> Int {
                items.count + limit
            }
            private(set) var count = 0
            func size() -> Int { total() }
        }
        private struct Helper {}
        let helper = Helper()
        """

    @Test func aPrivateOrFileprivateDeclarationIsFilePrivate() {
        #expect(lines("limit", in: Self.swift, .swift) == [0, 4])
        #expect(lines("items", in: Self.swift, .swift) == [2, 4])
        #expect(lines("total", in: Self.swift, .swift) == [3, 7])
        #expect(lines("Helper", in: Self.swift, .swift) == [9, 10])
    }

    @Test func anInternalDeclarationIsNotFilePrivate() {
        #expect(lines("count", in: Self.swift, .swift) == nil)
        #expect(lines("size", in: Self.swift, .swift) == nil)
        #expect(lines("Cart", in: Self.swift, .swift) == nil)
        #expect(lines("helper", in: Self.swift, .swift) == nil)
    }

    @Test func aNameWithAPrivateAndAnInternalDeclarationIsNotFilePrivate() {
        let source = "struct A {\n    private func total() {}\n}\nstruct B {\n    func total() {}\n}"
        #expect(lines("total", in: source, .swift) == nil)
    }

    @Test func aNameInALanguageWithoutAVisibilityQueryIsNotFilePrivate() {
        #expect(lines("total", in: "_total = 1\nprint(_total)", .python) == nil)
        #expect(lines("total", in: "var total = 1", .go) == nil)
    }
}
