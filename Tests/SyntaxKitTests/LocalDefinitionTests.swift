import Foundation
import Testing

@testable import SyntaxKit

/// A lookup of a local name. In `source`, «» surrounds the tapped name, and ▸ comes before the
/// declaration that the lookup must return. When `source` has no ▸, the lookup must return nil.
private struct Lookup: CustomTestStringConvertible {
    let language: Language
    let testDescription: String
    let kind: DefinitionKind
    let source: String

    /// Creates a lookup that must return a variable, or nil when `source` has no ▸.
    init(_ language: Language, _ description: String, _ source: String) {
        self.init(language, description, .variable, source)
    }

    init(_ language: Language, _ description: String, _ kind: DefinitionKind, _ source: String) {
        self.language = language
        testDescription = "\(language.rawValue): \(description)"
        self.kind = kind
        self.source = source
    }

    /// Removes the marks from the source. Returns the resulting text, the tapped name, and the
    /// positions of the name and the declaration.
    func parsed() -> (source: String, name: String, tap: Position, declaration: Position?) {
        var text = "", name = ""
        var line = 0, column = 0
        var tap = Position(line: 0, column: 0), declaration: Position?
        var isInName = false
        for scalar in source.unicodeScalars {
            switch scalar {
            case "«": (tap, isInName) = (Position(line: line, column: column), true)
            case "»": isInName = false
            case "▸": declaration = Position(line: line, column: column)
            default:
                text.unicodeScalars.append(scalar)
                if isInName { name.unicodeScalars.append(scalar) }
                (line, column) = scalar == "\n" ? (line + 1, 0) : (line, column + scalar.utf16.count)
            }
        }
        return (text, name, tap, declaration)
    }

    struct Position: Equatable {
        let line: Int
        let column: Int
    }
}

@Suite struct LocalDefinitions {
    private static let lookups: [[Lookup]] = [swift, typeScript, javaScript, go, rust, cSharp, python, ruby]

    @Test(arguments: Array(lookups.joined()))
    private func resolves(lookup: Lookup) {
        let (source, name, tap, declaration) = lookup.parsed()
        let found = Syntax.localDefinition(
            named: name, in: source, language: lookup.language, line: tap.line, utf16Column: tap.column)
        #expect(found.map { Lookup.Position(line: $0.line, column: $0.utf16Column) } == declaration)
        if let found {
            #expect(found.kind == lookup.kind)
            #expect(found.lineText == source.components(separatedBy: "\n")[found.line])
        }
    }

    @Test func aPositionWithoutTheNameFindsNothing() {
        let source = "function f() {\n  const total = 1;\n  return total;\n}"
        func find(_ line: Int, _ column: Int) -> Definition? {
            Syntax.localDefinition(named: "total", in: source, language: .typescript, line: line, utf16Column: column)
        }
        #expect(find(2, 9)?.line == 1)
        #expect(find(2, 8) == nil)
        #expect(find(3, 0) == nil)
        #expect(find(9, 0) == nil)
        #expect(find(-1, 9) == nil)
    }

    @Test func aLanguageWithoutLocalLookupFindsNothing() {
        #expect(Syntax.localDefinition(named: "x", in: "x=1\necho $x", language: .bash, line: 1, utf16Column: 6) == nil)
    }

    // MARK: Swift

    private static let swift = [
        Lookup(.swift, "a local", "func f() {\n    let ▸total = 1\n    print(«total»)\n}"),
        Lookup(.swift, "a tap on the declaration", "func f() {\n    let ▸«total» = 1\n    print(total)\n}"),
        Lookup(.swift, "a parameter", .parameter, "func f(of ▸item: Int) -> Int {\n    «item» + 1\n}"),
        Lookup(.swift, "a closure's parameter", .parameter, "func f() {\n    items.map { ▸item in «item» + 1 }\n}"),
        Lookup(.swift, "a closure's typed parameter", .parameter, "func f() {\n    run { (▸item: Int) -> Int in «item» + 1 }\n}"),
        Lookup(.swift, "an initializer's parameter", .parameter, "struct A {\n    let name: String\n    init(▸name: String) { self.name = «name» }\n}"),
        Lookup(.swift, "shadowing, inner", "func f() {\n    let x = 1\n    if x > 0 {\n        let ▸x = 2\n        print(«x»)\n    }\n}"),
        Lookup(.swift, "shadowing, outer", "func f() {\n    let ▸x = 1\n    if x > 0 {\n        let x = 2\n    }\n    print(«x»)\n}"),
        Lookup(.swift, "if let", "func f(a: Int?) {\n    if let ▸b = a {\n        print(«b»)\n    }\n}"),
        Lookup(.swift, "if let without a value", "func f(a: Int?) {\n    if let ▸a {\n        print(«a»)\n    }\n}"),
        Lookup(.swift, "the value of an if let", .parameter, "func f(▸a: Int?) {\n    if let a = «a» {\n        print(a)\n    }\n}"),
        Lookup(.swift, "a later condition of an if", "func f(x: Int?) {\n    if let ▸a = x, let b = g(«a») {\n        print(b)\n    }\n}"),
        Lookup(.swift, "guard let", "func f(x: Int?) {\n    guard let ▸a = x else { return }\n    print(«a»)\n}"),
        Lookup(.swift, "before a guard let of the same name", .parameter, "func f(▸a: Int?) {\n    print(«a»)\n    guard let a else { return }\n    print(a)\n}"),
        Lookup(.swift, "a tuple", "func f() {\n    let (first, ▸second) = pair()\n    print(«second»)\n}"),
        Lookup(.swift, "a tuple in a loop", "func f() {\n    for (index, ▸item) in items.enumerated() {\n        print(«item»)\n    }\n}"),
        Lookup(.swift, "a loop variable", "func f() {\n    for ▸item in items {\n        print(«item»)\n    }\n}"),
        Lookup(.swift, "a switch case", "func f() {\n    switch value {\n    case .some(let ▸x): print(«x»)\n    default: break\n    }\n}"),
        Lookup(.swift, "a switch case with an outer let", "func f() {\n    switch value {\n    case let .pair(a, ▸b): print(«b»)\n    default: break\n    }\n}"),
        Lookup(.swift, "a caught error", "func f() {\n    do { try g() } catch let ▸problem {\n        print(«problem»)\n    }\n}"),
        Lookup(.swift, "a closure that uses an outer local", "func f() {\n    let ▸total = 1\n    run { print(«total») }\n}"),
        Lookup(.swift, "no declaration", "func f() {\n    print(«total»)\n}"),
        Lookup(.swift, "a member with a local's name", "func f() {\n    let name = user.«name»\n}"),
        Lookup(.swift, "an argument label with a local's name", "func f(name: Int) {\n    g(«name»: name)\n}"),
        Lookup(.swift, "an enum case with a local's name", "func f(name: Int) {\n    g(.«name»)\n}"),
        Lookup(.swift, "a computed property's local", "struct A {\n    var size: Int {\n        let ▸width = 1\n        return «width»\n    }\n}"),
        Lookup(.swift, "a captured value", "func f() {\n    run { [▸size = view.size] in print(«size») }\n}"),
        Lookup(.swift, "a property", "struct A {\n    let size = 1\n    func f() -> Int { «size» }\n}"),
    ]

    // MARK: TypeScript and JavaScript

    /// Lookups in code that is valid in TypeScript, TSX, and JavaScript.
    private static func ecmaScript(_ language: Language) -> [Lookup] {
        [
            Lookup(language, "a local", "function f() {\n  const ▸total = 1;\n  return «total»;\n}"),
            Lookup(language, "a parameter", .parameter, "function f(▸item) {\n  return «item» + 1;\n}"),
            Lookup(language, "a parameter with a default", .parameter, "function f(▸item = 1) {\n  return «item» + 1;\n}"),
            Lookup(language, "a rest parameter", .parameter, "function f(...▸items) {\n  return «items»;\n}"),
            Lookup(language, "an arrow function's parameter", .parameter, "const f = ▸item => «item» + 1;"),
            Lookup(language, "a destructured parameter", .parameter, "const f = ({ from, ▸to }) => from + «to»;"),
            Lookup(language, "shadowing, inner", "function f() {\n  const x = 1;\n  if (x) {\n    const ▸x = 2;\n    g(«x»);\n  }\n}"),
            Lookup(language, "shadowing, outer", "function f() {\n  const ▸x = 1;\n  if (x) {\n    const x = 2;\n  }\n  g(«x»);\n}"),
            Lookup(language, "a var in a block", "function f() {\n  if (a) { var ▸x = 1; }\n  return «x»;\n}"),
            Lookup(language, "a destructured object", "function f(x) {\n  const { from, ▸to } = x;\n  return «to»;\n}"),
            Lookup(language, "a renamed name", "function f(x) {\n  const { to: ▸end } = x;\n  return «end»;\n}"),
            Lookup(language, "a destructured name with a default", "function f(x) {\n  const { ▸to = 1 } = x;\n  return «to»;\n}"),
            Lookup(language, "a destructured array", "function f() {\n  const [state, ▸setState] = useState(0);\n  «setState»(1);\n}"),
            Lookup(language, "a loop variable", "function f(items) {\n  for (const ▸item of items) { g(«item»); }\n}"),
            Lookup(language, "a counted loop's variable", "function f() {\n  for (let ▸i = 0; i < 3; i++) { g(«i»); }\n}"),
            Lookup(language, "a caught error", "function f() {\n  try { g(); } catch (▸error) { h(«error»); }\n}"),
            Lookup(language, "a closure that uses an outer local", "function f() {\n  const ▸total = 1;\n  return () => g(«total»);\n}"),
            Lookup(language, "a closure above the declaration", "function f() {\n  const show = () => g(«total»);\n  const ▸total = 1;\n}"),
            Lookup(language, "no declaration", "function f() {\n  return «total»;\n}"),
            Lookup(language, "a top-level name", "const total = 1;\nfunction f() {\n  return «total»;\n}"),
            Lookup(language, "a member with a local's name", "function f(user) {\n  const name = user.«name»;\n}"),
        ]
    }

    private static let typeScript = ecmaScript(.typescript) + ecmaScript(.tsx) + [
        Lookup(.typescript, "a typed parameter", .parameter, "function f(▸item: Item, other?: Item): Item {\n  return «item»;\n}"),
        Lookup(.typescript, "an optional parameter", .parameter, "function f(item: Item, ▸other?: Item) {\n  return «other»;\n}"),
        Lookup(.typescript, "the parameter of a function type", "function f(item: Item) {\n  let g: (total: number) => void;\n  return «total»;\n}"),
        Lookup(
            .tsx, "a const in a component, used in an if below it",
            """
            export function ForecastCard({ forecast }: Props) {
              const ▸isRaining = forecast.sky === Sky.Rain;
              const label = useMemo(() => describe(forecast), [forecast]);

              useEffect(() => {
                track(label);
              }, [label]);

              if («isRaining») {
                return <Umbrella label={label} />;
              }
              return <Sun label={label} />;
            }
            """),
        Lookup(.tsx, "a component's property", .parameter, "function Card({ ▸title }: Props) {\n  return <h1 className=\"x\">{«title»}</h1>;\n}"),
        Lookup(.tsx, "an attribute with a local's name", "function Card({ title }: Props) {\n  return <Header «title»={title} />;\n}"),
    ]

    private static let javaScript = ecmaScript(.javascript)

    // MARK: Go

    private static let go = [
        Lookup(.go, "a local", "package a\nfunc f() int {\n\t▸total := 1\n\treturn «total»\n}"),
        Lookup(.go, "a var", "package a\nfunc f() int {\n\tvar ▸total int\n\treturn «total»\n}"),
        Lookup(.go, "a parameter", .parameter, "package a\nfunc f(▸item int) int {\n\treturn «item»\n}"),
        Lookup(.go, "a receiver", .parameter, "package a\nfunc (▸s *Server) Run() int {\n\treturn «s».port\n}"),
        Lookup(.go, "shadowing, inner", "package a\nfunc f() {\n\tx := 1\n\tif x > 0 {\n\t\t▸x := 2\n\t\tg(«x»)\n\t}\n}"),
        Lookup(.go, "shadowing, outer", "package a\nfunc f() {\n\t▸x := 1\n\tif x > 0 {\n\t\tx := 2\n\t}\n\tg(«x»)\n}"),
        Lookup(.go, "the value of a name that it shadows", .parameter, "package a\nfunc f(▸x int) {\n\tif x := g(«x»); x > 0 {\n\t}\n}"),
        Lookup(.go, "the second of two names", "package a\nfunc f() error {\n\tvalue, ▸err := g(1)\n\treturn «err»\n}"),
        Lookup(.go, "the statement of an if", "package a\nfunc f() {\n\tif ▸err := g(); «err» != nil {\n\t}\n}"),
        Lookup(.go, "a range variable", "package a\nfunc f() {\n\tfor _, ▸item := range items {\n\t\tg(«item»)\n\t}\n}"),
        Lookup(.go, "a counted loop's variable", "package a\nfunc f() {\n\tfor ▸i := 0; i < 3; i++ {\n\t\tg(«i»)\n\t}\n}"),
        Lookup(.go, "a type switch", "package a\nfunc f(v any) {\n\tswitch ▸shape := v.(type) {\n\tcase Circle:\n\t\tg(«shape»)\n\t}\n}"),
        Lookup(.go, "a received value", "package a\nfunc f() {\n\tselect {\n\tcase ▸message := <-messages:\n\t\tg(«message»)\n\t}\n}"),
        Lookup(.go, "a closure that uses an outer local", "package a\nfunc f() {\n\t▸total := 1\n\tgo func() { g(«total») }()\n}"),
        Lookup(.go, "no declaration", "package a\nfunc f() int {\n\treturn «total»\n}"),
        Lookup(.go, "a field with a local's name", "package a\nfunc f(s Server) {\n\tport := s.«port»\n}"),
        Lookup(.go, "a composite literal's key with a local's name", "package a\nfunc f(port int) Server {\n\treturn Server{«port»: port}\n}"),
    ]

    // MARK: Rust

    private static let rust = [
        Lookup(.rust, "a local", "fn f() -> i32 {\n    let ▸total = 1;\n    «total»\n}"),
        Lookup(.rust, "a mutable local in a macro", "fn f() {\n    let mut ▸total = 1;\n    println!(\"{}\", «total»);\n}"),
        Lookup(.rust, "a parameter", .parameter, "fn f(▸item: i32) -> i32 {\n    «item» + 1\n}"),
        Lookup(.rust, "a closure's parameter", .parameter, "fn f() {\n    items.map(|▸item| «item» + 1);\n}"),
        Lookup(.rust, "shadowing, inner", "fn f() {\n    let x = 1;\n    if x > 0 {\n        let ▸x = 2;\n        g(«x»);\n    }\n}"),
        Lookup(.rust, "shadowing, outer", "fn f() {\n    let ▸x = 1;\n    if x > 0 {\n        let x = 2;\n    }\n    g(«x»);\n}"),
        Lookup(.rust, "the value of a name that it shadows", .parameter, "fn f(▸x: &str) {\n    let x = «x».trim();\n}"),
        Lookup(.rust, "a tuple", "fn f() {\n    let (a, ▸b) = pair();\n    g(«b»);\n}"),
        Lookup(.rust, "a struct pattern", "fn f(p: Point) {\n    let Point { x, y: ▸top } = p;\n    g(«top»);\n}"),
        Lookup(.rust, "a struct pattern's short form", "fn f(p: Point) {\n    let Point { ▸x, .. } = p;\n    g(«x»);\n}"),
        Lookup(.rust, "if let", "fn f(v: Option<i32>) {\n    if let Some(▸x) = v {\n        g(«x»);\n    }\n}"),
        Lookup(.rust, "a match arm", "fn f(v: Option<i32>) -> i32 {\n    match v {\n        Some(▸x) => «x»,\n        None => 0,\n    }\n}"),
        Lookup(.rust, "a match arm's guard", "fn f(v: i32) -> i32 {\n    match v {\n        ▸n if «n» > 0 => n,\n        _ => 0,\n    }\n}"),
        Lookup(.rust, "a variant in a pattern", "fn f(v: Option<i32>) {\n    match v {\n        «None» => 0,\n        _ => 1,\n    };\n}"),
        Lookup(.rust, "a loop variable", "fn f() {\n    for ▸item in items {\n        g(«item»);\n    }\n}"),
        Lookup(.rust, "a closure that uses an outer local", "fn f() {\n    let ▸total = 1;\n    run(|| g(«total»));\n}"),
        Lookup(.rust, "no declaration", "fn f() {\n    g(«total»);\n}"),
        Lookup(.rust, "a field with a local's name", "fn f(user: User) {\n    let name = user.«name»;\n}"),
    ]

    // MARK: C#

    private static func inMethod(_ parameters: String, _ body: String) -> String {
        "class A {\n    void F(\(parameters)) {\n        \(body)\n    }\n}"
    }

    private static let cSharp = [
        Lookup(.csharp, "a local", inMethod("", "var ▸total = 1;\n        G(«total»);")),
        Lookup(.csharp, "a top-level statement's local", "var ▸total = 1;\nConsole.WriteLine(«total»);"),
        Lookup(.csharp, "a parameter", .parameter, inMethod("int ▸item", "G(«item»);")),
        Lookup(.csharp, "a lambda's parameter", .parameter, inMethod("", "items.Select(▸item => «item» + 1);")),
        Lookup(.csharp, "a lambda's typed parameter", .parameter, inMethod("", "Run((int a, int ▸b) => «b» + 1);")),
        Lookup(.csharp, "shadowing, inner", inMethod("", "{ var x = 1; G(x); }\n        { var ▸x = 2; G(«x»); }")),
        Lookup(.csharp, "shadowing, outer", inMethod("", "var ▸x = 1;\n        Run(x => x + 1);\n        G(«x»);")),
        Lookup(.csharp, "a deconstructed tuple", inMethod("", "var (first, ▸second) = Pair();\n        G(«second»);")),
        Lookup(.csharp, "a type pattern", inMethod("object o", "if (o is Order ▸order) { G(«order»); }")),
        Lookup(.csharp, "an out variable", inMethod("", "if (TryGet(out var ▸value)) { G(«value»); }")),
        Lookup(.csharp, "a loop variable", inMethod("", "foreach (var ▸item in items) { G(«item»); }")),
        Lookup(.csharp, "a caught exception", inMethod("", "try { G(); } catch (Exception ▸error) { H(«error»); }")),
        Lookup(.csharp, "a lambda that uses an outer local", inMethod("", "var ▸total = 1;\n        Run(() => G(«total»));")),
        Lookup(.csharp, "no declaration", inMethod("", "G(«total»);")),
        Lookup(.csharp, "a member with a local's name", inMethod("User user", "var name = user.«name»;")),
        Lookup(.csharp, "a type parameter", "class A<T> {\n    «T» F() { return null; }\n}"),
    ]

    // MARK: Python

    private static let python = [
        Lookup(.python, "a local", "def f():\n    ▸total = 1\n    return «total»\n"),
        Lookup(.python, "a parameter", .parameter, "def f(▸item):\n    return «item»\n"),
        Lookup(.python, "a typed parameter", .parameter, "def f(▸item: int, other: int = 1):\n    return «item»\n"),
        Lookup(.python, "a parameter with a default", .parameter, "def f(item, ▸other=1, *rest):\n    return «other»\n"),
        Lookup(.python, "a keyword parameter", .parameter, "def f(**▸options):\n    return «options»\n"),
        Lookup(.python, "a lambda's parameter", .parameter, "f = lambda ▸item: «item» + 1\n"),
        Lookup(.python, "shadowing, inner", "def f():\n    x = 1\n    def g():\n        ▸x = 2\n        return «x»\n"),
        Lookup(.python, "shadowing, outer", "def f():\n    ▸x = 1\n    def g():\n        x = 2\n    return «x»\n"),
        Lookup(.python, "the nearest assignment", "def f():\n    x = 1\n    ▸x = 2\n    return «x»\n"),
        Lookup(.python, "the value of a second assignment", "def f():\n    ▸x = 1\n    x = «x» + 1\n"),
        Lookup(.python, "a tuple", "def f():\n    a, ▸b = pair()\n    return «b»\n"),
        Lookup(.python, "a with statement", "def f():\n    with open(p) as ▸file:\n        return «file»\n"),
        Lookup(.python, "a with statement at the top level", "with open(p) as ▸file:\n    print(«file»)\n"),
        Lookup(.python, "a caught error", "def f():\n    try:\n        g()\n    except OSError as ▸error:\n        h(«error»)\n"),
        Lookup(.python, "a loop variable after the loop", "def f():\n    for ▸item in items:\n        pass\n    return «item»\n"),
        Lookup(.python, "a comprehension", "def f():\n    item = 1\n    return [«item» for ▸item in items]\n"),
        Lookup(.python, "a comprehension's variable outside it", "def f():\n    ▸item = 1\n    a = [item for item in items]\n    return «item»\n"),
        Lookup(.python, "a match case", "def f(v):\n    match v:\n        case [first, *▸rest]:\n            return «rest»\n"),
        Lookup(.python, "a named match case", "def f(v):\n    match v:\n        case Point() as ▸point:\n            return «point»\n"),
        Lookup(.python, "a nested function that uses an outer local", "def f():\n    ▸total = 1\n    def g():\n        return «total»\n"),
        Lookup(.python, "no declaration", "def f():\n    return «total»\n"),
        Lookup(.python, "a module's name", "total = 1\ndef f():\n    return «total»\n"),
        Lookup(.python, "a class's name", "class A:\n    size = 1\n    def f(self):\n        return «size»\n"),
        Lookup(.python, "an attribute with a local's name", "def f(user):\n    name = user.«name»\n"),
        Lookup(.python, "a keyword argument with a local's name", "def f(name):\n    g(«name»=name)\n"),
    ]

    // MARK: Ruby

    private static let ruby = [
        Lookup(.ruby, "a local", "def f\n  ▸total = 1\n  puts «total»\nend"),
        Lookup(.ruby, "a script's local", "▸total = 1\nputs «total»"),
        Lookup(.ruby, "a parameter", .parameter, "def f(▸item)\n  puts «item»\nend"),
        Lookup(.ruby, "a class method's keyword parameter", .parameter, "def self.f(▸item: 1)\n  puts «item»\nend"),
        Lookup(.ruby, "a block's parameter", .parameter, "def f\n  items.each { |▸item| puts «item» }\nend"),
        Lookup(.ruby, "a lambda's parameter", .parameter, "def f\n  ->(▸item) { puts «item» }\nend"),
        Lookup(.ruby, "shadowing, inner", .parameter, "def f\n  x = 1\n  items.each do |▸x|\n    puts «x»\n  end\nend"),
        Lookup(.ruby, "shadowing, outer", "def f\n  ▸x = 1\n  items.each do |x|\n    puts x\n  end\n  puts «x»\nend"),
        Lookup(.ruby, "a local of another method", "def f\n  total = 1\nend\n\ndef g\n  puts «total»\nend"),
        Lookup(.ruby, "two assigned names", "def f\n  a, ▸b = pair\n  puts «b»\nend"),
        Lookup(.ruby, "a destructured parameter", .parameter, "def f\n  pairs.each { |(a, ▸b)| puts «b» }\nend"),
        Lookup(.ruby, "a pattern", "def f(v)\n  case v\n  in { name: ▸label }\n    puts «label»\n  end\nend"),
        Lookup(.ruby, "a rescued error", "def f\n  g\nrescue IOError => ▸error\n  puts «error»\nend"),
        Lookup(.ruby, "a block that uses an outer local", "def f\n  ▸total = 1\n  items.each { |i| puts «total» }\nend"),
        Lookup(.ruby, "a block that changes an outer local", "def f\n  ▸total = 0\n  items.each { |i| «total» += i }\nend"),
        Lookup(.ruby, "no declaration", "def f\n  puts «total»\nend"),
        Lookup(.ruby, "a method with a local's name", "def f(user)\n  name = user.«name»\nend"),
    ]
}

@Suite struct LocalReferences {
    private static let typeScript = """
        function clear(items: Item[]) {
          const purchased = items.filter((item) => item.purchased);
          if (purchased.length === 0) {
            return { purchased: false };
          }
          return purchased.map((item) => item.uid);
        }
        function other() {
          const purchased = 1;
          return purchased;
        }
        """

    private func lines(_ name: String, in source: String, _ language: Language, line: Int, column: Int) -> [Int]? {
        Syntax.localReferences(named: name, in: source, language: language, line: line, utf16Column: column)
    }

    @Test func aLocalsReferencesAreOnlyInItsScope() {
        // The member on line 1 and the object key on line 3 have the local's name, but neither is a use of the local.
        #expect(lines("purchased", in: Self.typeScript, .typescript, line: 2, column: 6) == [1, 2, 5])
        #expect(lines("purchased", in: Self.typeScript, .typescript, line: 9, column: 9) == [8, 9])
    }

    @Test func aPositionOnTheDeclarationFindsEveryUse() {
        #expect(lines("purchased", in: Self.typeScript, .typescript, line: 1, column: 8) == [1, 2, 5])
    }

    @Test func referencesLeaveOutUsesOfAShadowingDeclaration() {
        let source = "func f() {\n    let x = 1\n    if x > 0 {\n        let x = 2\n        print(x)\n    }\n    print(x)\n}"
        #expect(lines("x", in: source, .swift, line: 6, column: 10) == [1, 2, 6])
        #expect(lines("x", in: source, .swift, line: 4, column: 14) == [3, 4])
    }

    @Test func aParametersReferencesIncludeItsDeclaration() {
        let source = "func f(of item: Int) -> Int {\n    let twice = item * 2\n    return twice + item\n}\nlet item = 3"
        #expect(lines("item", in: source, .swift, line: 2, column: 19) == [0, 1, 2])
    }

    @Test func aNameThatIsNotALocalFindsNothing() {
        #expect(lines("purchased", in: Self.typeScript, .typescript, line: 1, column: 48) == nil)
        #expect(lines("clear", in: Self.typeScript, .typescript, line: 0, column: 9) == nil)
        #expect(lines("x", in: "x=1\necho $x", .bash, line: 1, column: 6) == nil)
    }
}
