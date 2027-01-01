#if os(macOS)
import SwiftUI
import SyntaxKit

/// Every glyph's frame and its UTF-16 offset in the laid-out text.
///
/// - Parameter origin: Where the layout's origin is in the caller's coordinate space.
@MainActor
func glyphFrames(in layout: Text.Layout, origin: CGPoint) -> [(rect: CGRect, offset: Int)] {
    // Character indices are opaque; the first one is the start of the text.
    guard let first = layout.first?.first?.characterIndices.first else { return [] }
    var glyphs: [(CGRect, Int)] = []
    for line in layout {
        for run in line {
            for (slice, index) in zip(run, run.characterIndices) {
                glyphs.append((slice.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y), first.distance(to: index)))
            }
        }
    }
    return glyphs
}

/// One line of code. While the pointer is over the line, its identifiers
/// underline under the pointer. A click on an identifier looks up its
/// definition, and a ⌘-click looks up its references.
struct CodeText: View {
    let text: AttributedString
    /// The line as it is in the file.
    let source: String
    let path: String
    /// The line's zero-based number in the file.
    let line: Int
    /// The line's identifiers when they are known. Otherwise the line is parsed when it is first hovered.
    var identifiers: [Identifier]?
    let isHovered: Bool
    @Environment(DefinitionModel.self) private var definitions: DefinitionModel?

    var body: some View {
        // The layout is read only on the hovered line, so scrolling pays nothing for it.
        if isHovered, let definitions {
            Text(text).overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                if let anchored = layouts.first {
                    GeometryReader { proxy in
                        IdentifierLayer(
                            layout: anchored.layout, origin: proxy[anchored.origin], source: source, path: path, line: line,
                            known: identifiers, definitions: definitions
                        )
                    }
                }
            }
        } else {
            Text(text)
        }
    }
}

private struct IdentifierLayer: View {
    let layout: Text.Layout
    let origin: CGPoint
    let source: String
    let path: String
    let line: Int
    let known: [Identifier]?
    let definitions: DefinitionModel

    @State private var parsed: [Identifier] = []
    @State private var hovered: Identifier?

    private var identifiers: [Identifier] { known ?? parsed }

    var body: some View {
        Path { path in
            guard let hovered else { return }
            let range = displayRange(of: hovered.range, in: source)
            for rect in glyphFrames(in: layout, origin: origin).filter({ range.contains($0.offset) }).map(\.rect) {
                path.move(to: CGPoint(x: rect.minX, y: rect.maxY - 1))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 1))
            }
        }
        .stroke(.primary, lineWidth: 1)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hovered = identifier(at: point)
            case .ended: hovered = nil
            }
        }
        .pointerStyle(hovered == nil ? nil : .link)
        // The click's own position, not the hover state: a click can arrive without a hover before it.
        .onTapGesture { point in
            if let identifier = identifier(at: point) {
                definitions.lookUp(
                    DefinitionModel.Lookup(NSEvent.modifierFlags), name: identifier.name, from: path,
                    at: IdentifierPosition(
                        line: line, column: identifier.range.lowerBound, oldVersion: definitions.current?.oldVersion
                    )
                )
            }
        }
        .task {
            guard known == nil else { return }
            let source = source
            let language = Language(path: path)
            parsed = await Task.detached { Syntax.identifiers(in: source, language: language).lines.first ?? [] }.value
        }
        .accessibilityHidden(true)
    }

    private func identifier(at point: CGPoint) -> Identifier? {
        guard let offset = glyphFrames(in: layout, origin: origin).first(where: { $0.rect.contains(point) })?.offset else { return nil }
        return identifiers.first { displayRange(of: $0.range, in: source).contains(offset) }
    }
}
#endif
