#if os(macOS)
import AppKit
#endif
import DiffKit
import Foundation
import Observation
import RepoKit
import SyntaxKit

/// The definition pane: what it shows and the pages visited before it.
@Observable @MainActor
final class DefinitionModel {
    /// One stop in the pane's history.
    struct Page: Identifiable {
        enum Phase {
            /// Working, with a line that says on what.
            case searching(String)
            /// Nothing to show, and why.
            case message(title: String, detail: String)
            /// Several definitions to pick from.
            case choices([DefinitionLocation])
            /// The lines that use the name. `isTruncated` is true when the search stopped before the last match.
            case references([ReferenceLocation], isTruncated: Bool)
            /// A file, at a zero-based line that is marked.
            case file(path: String, line: Int, CodeFile)
        }

        var id: Int
        /// The identifier that was looked up, or the file that was opened.
        let name: String
        /// The file that the lookup started from, or the file that was opened.
        let origin: String
        /// The search that made the page. Nil for a page that was made by opening a file.
        var lookup: Lookup?
        /// Where the identifier is in `origin`. Nil when only its name is known.
        var position: IdentifierPosition?
        var phase: Phase
        /// What kind of definition the `file` phase shows. Nil when the file was opened for another reason.
        var kind: DefinitionKind?
        /// The file's diff when the `file` phase shows the file's old version.
        var oldVersion: FileDiff?
        /// Whether the search covered only some of the repository's files.
        var isPartial = false
    }

    private(set) var pages: [Page] = []
    /// The index of the page on screen.
    private(set) var index = 0
    var isOpen = false

    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The files to search. Fetching a pull request's commit can take a while.
    @ObservationIgnored var tree: @MainActor () async throws -> any SourceTree = { throw DefinitionError.noSourceTree }
    @ObservationIgnored private let fetchStatus: String

    /// - Parameter fetchStatus: What the pane says while `tree` runs.
    init(fetchStatus: String) {
        self.fetchStatus = fetchStatus
    }

    var current: Page? { pages.indices.contains(index) ? pages[index] : nil }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < pages.count - 1 }

    func goBack() { if canGoBack { index -= 1 } }
    func goForward() { if canGoForward { index += 1 } }

    /// Closes the pane or sheet and clears its pages.
    func reset() {
        work?.cancel()
        pages = []
        index = 0
        isOpen = false
    }

    /// Runs the current page's search again and replaces the page with the result. Call it after `tree` starts
    /// returning more files.
    func searchAgain() {
        guard let page = current, let lookup = page.lookup else { return }
        pages.remove(at: index)
        index -= 1
        lookUp(lookup, name: page.name, from: page.origin, at: page.position)
    }

    /// Whether a click on an identifier looks up its definition or its references.
    enum Lookup {
        case definition
        case references

        #if os(macOS)
        /// Maps ⌘-click to `.references` and a plain click to `.definition`.
        init(_ modifiers: NSEvent.ModifierFlags) {
            self = modifiers.contains(.command) ? .references : .definition
        }
        #endif
    }

    /// Looks up `name`, clicked in the file at `origin`, on a new page.
    ///
    /// - Parameter position: Where the identifier is in the file. Without it, a definition lookup
    ///   can't find a local variable or a parameter.
    func lookUp(_ lookup: Lookup = .definition, name: String, from origin: String, at position: IdentifierPosition? = nil) {
        switch lookup {
        case .definition: findDefinition(of: name, from: origin, at: position)
        case .references: findReferences(to: name, from: origin, at: position)
        }
    }

    private func findDefinition(of name: String, from origin: String, at position: IdentifierPosition?) {
        let page = push(name: name, origin: origin, lookup: .definition, position: position, phase: .searching(fetchStatus))
        run(on: page) { [tree] model in
            let tree = try await tree()
            model.update(page, .searching("Searching for “\(name)”…"), isPartial: tree.isPartial)
            switch try await DefinitionSearch.find(name: name, origin: origin, at: position, in: tree) {
            case .local(let location, let source):
                let phase = await Self.show(source, path: location.path, line: location.line)
                // The rest of the repository can't change the result, so the page isn't partial.
                model.update(page, phase, kind: location.kind, oldVersion: position?.oldVersion, isPartial: false)
            case .found(let locations) where locations.count == 1:
                let phase = try await Self.load(path: locations[0].path, line: locations[0].line, from: tree)
                model.update(page, phase, kind: locations[0].kind)
            case .found(let locations):
                model.update(page, .choices(locations))
            case .notFound:
                model.update(page, .message(
                    title: "No Definition Found",
                    detail: tree.isPartial
                        ? "None of this pull request's changed files defines “\(name)”."
                        : "Nothing in this repository defines “\(name)”. It may come from a library or from generated code."
                ))
            case .unsupported(let files):
                model.update(page, .message(
                    title: "Language Not Supported",
                    detail: "“\(name)” appears in \(files == 1 ? "1 file" : "\(files) files"), but in no language Hermes can find definitions in."
                ))
            }
        }
    }

    private func findReferences(to name: String, from origin: String, at position: IdentifierPosition?) {
        let page = push(name: name, origin: origin, lookup: .references, position: position, phase: .searching(fetchStatus))
        run(on: page, failure: "Couldn't Find References") { [tree] model in
            let tree = try await tree()
            model.update(page, .searching("Searching for uses of “\(name)”…"), isPartial: tree.isPartial)
            let found = try await ReferenceSearch.find(name: name, origin: origin, at: position, in: tree)
            let phase: Page.Phase = found.locations.isEmpty
                ? .message(
                    title: "No References Found",
                    detail: tree.isPartial
                        ? "None of this pull request's changed files uses “\(name)”."
                        : "No code in this repository uses “\(name)”."
                )
                : .references(found.locations, isTruncated: found.isTruncated)
            // Only the clicked file can use the name, so the list is complete even when the tree is partial.
            model.update(page, phase, isPartial: found.isFileOnly ? false : nil)
        }
    }

    /// Opens `path` at `line` on a new page. `name` is the identifier the list of definitions or references was for.
    ///
    /// - Parameter kind: The kind of the definition on the line. Nil when the line uses the name.
    func open(path: String, line: Int, name: String, kind: DefinitionKind? = nil) {
        let page = push(name: name, origin: path, phase: .searching("Opening \(path)…"))
        run(on: page) { [tree] model in
            let tree = try await tree()
            model.update(page, try await Self.load(path: path, line: line, from: tree), kind: kind, isPartial: tree.isPartial)
        }
    }

    /// Opens a whole file on a new page, at a zero-based line.
    func openFile(_ path: String, line: Int) {
        let page = push(name: (path as NSString).lastPathComponent, origin: path, phase: .searching(fetchStatus))
        run(on: page, failure: "Couldn't Open the File") { [tree] model in
            let tree = try await tree()
            model.update(page, try await Self.load(path: path, line: line, from: tree), isPartial: tree.isPartial)
        }
    }

    /// Shows a page from another definition model, such as the popover's, on a new page.
    func show(_ page: Page) {
        var page = page
        page.id = push(name: page.name, origin: page.origin, phase: page.phase)
        pages[index] = page
    }

    private func push(
        name: String, origin: String, lookup: Lookup? = nil, position: IdentifierPosition? = nil, phase: Page.Phase
    ) -> Int {
        nextID += 1
        // A new page replaces whatever was ahead in the history.
        pages = Array(pages.prefix(index + 1))
            + [Page(id: nextID, name: name, origin: origin, lookup: lookup, position: position, phase: phase)]
        index = pages.count - 1
        isOpen = true
        return nextID
    }

    private func run(
        on page: Int, failure: String = "Couldn't Look Up the Definition", _ body: @escaping @MainActor (DefinitionModel) async throws -> Void
    ) {
        work?.cancel()
        work = Task { [weak self] in
            guard let self else { return }
            do {
                try await body(self)
            } catch is CancellationError {
                update(page, .message(title: "Cancelled", detail: "Something else opened before this finished."))
            } catch {
                update(page, .message(title: failure, detail: DiffLoader.message(for: error)))
            }
        }
    }

    private func update(
        _ page: Int, _ phase: Page.Phase, kind: DefinitionKind? = nil, oldVersion: FileDiff? = nil, isPartial: Bool? = nil
    ) {
        guard let index = pages.firstIndex(where: { $0.id == page }) else { return }
        pages[index].phase = phase
        pages[index].kind = kind
        pages[index].oldVersion = oldVersion
        if let isPartial { pages[index].isPartial = isPartial }
    }

    private nonisolated static func load(path: String, line: Int, from tree: any SourceTree) async throws -> Page.Phase {
        await show(try await tree.readFile(path), path: path, line: line)
    }

    /// Highlights a file, and returns the phase that shows it at `line`.
    private nonisolated static func show(_ source: String, path: String, line: Int) async -> Page.Phase {
        .file(path: path, line: line, CodeFile(source: source, path: path))
    }
}
