import GitHubKit
import StateKit
import SwiftUI

/// A description, comment, or review that the viewer can react to.
public struct ReactionSubject {
    /// The node ID of the pull request, issue, comment, or review.
    private let id: String
    /// The pull request or issue that the subject belongs to.
    private let key: ItemKey
    private let store: GitHubStore

    public init(id: String, key: ItemKey, store: GitHubStore) {
        self.id = id
        self.key = key
        self.store = store
    }

    @MainActor fileprivate var reactions: [ReactionGroup] { store.reactions(of: id, in: key) ?? [] }

    /// Adds or removes the viewer's reaction. Sets `failure` to the error's description when the
    /// request fails.
    @MainActor fileprivate func toggle(_ kind: ReactionKind, failure: Binding<String?>) {
        Task {
            do {
                try await store.toggleReaction(kind, on: id, in: key)
            } catch {
                failure.wrappedValue = describe(error)
            }
        }
    }
}

/// The reactions to a description, comment, or review, as a row of chips. Clicking or tapping
/// a chip adds or removes the viewer's reaction. The view is empty when there are no reactions.
public struct ReactionBar: View {
    private let subject: ReactionSubject
    @State private var failure: String?

    public init(_ subject: ReactionSubject) {
        self.subject = subject
    }

    public var body: some View {
        let reactions = subject.reactions
        if !reactions.isEmpty {
            FlowLayout(spacing: Theme.rowMetaSpacing) {
                ForEach(reactions, id: \.kind) { group in
                    Button { subject.toggle(group.kind, failure: $failure) } label: { ReactionChip(group: group) }
                        .buttonStyle(.plain)
                        .help(group.viewerHasReacted ? "Remove your reaction" : "React with \(group.kind.name)")
                        .accessibilityLabel("\(group.kind.name), \(group.count)")
                        .accessibilityHint(group.viewerHasReacted ? "Removes your reaction" : "Adds your reaction")
                        .accessibilityAddTraits(group.viewerHasReacted ? .isSelected : [])
                }
            }
            .reactionFailure($failure)
        }
    }
}

/// An emoji and the number of users who reacted with it. The chip is tinted when the viewer is
/// one of them.
private struct ReactionChip: View {
    let group: ReactionGroup

    var body: some View {
        let tint = group.viewerHasReacted ? Color.accentColor : .secondary
        HStack(spacing: 4) {
            Text(group.kind.emoji)
            Text(group.count, format: .number).monospacedDigit().foregroundStyle(tint)
        }
        .font(Theme.Fonts.badge)
        .padding(.horizontal, Theme.badgePaddingHorizontal)
        .padding(.vertical, Theme.reactionPaddingVertical)
        #if os(iOS)
        .frame(minWidth: Theme.tapSize)
        #endif
        .background(tint.opacity(0.14), in: Capsule())
        .overlay { if group.viewerHasReacted { Capsule().strokeBorder(tint.opacity(0.5)) } }
        #if os(iOS)
        // The chip is shorter than `Theme.tapSize`, so its touch area extends above and below it.
        .contentShape(Rectangle().inset(by: -Theme.cardPadding))
        #else
        .contentShape(Capsule())
        #endif
    }
}

/// The smiley button in a card's header. It opens a menu of GitHub's eight reactions, with a
/// checkmark on the viewer's own.
public struct ReactionButton: View {
    private let subject: ReactionSubject
    @State private var failure: String?

    public init(_ subject: ReactionSubject) {
        self.subject = subject
    }

    public var body: some View {
        let mine = Set(subject.reactions.filter(\.viewerHasReacted).map(\.kind))
        #if os(iOS)
        ReactionMenuButton(mine: mine) { subject.toggle($0, failure: $failure) }
            .frame(width: Theme.tapSize, height: Theme.tapSize)
            // The touch area extends over the header's padding, so the button doesn't make the header taller.
            .padding(.vertical, -Theme.cardPadding)
            .padding(.trailing, -Theme.cardPadding)
            .reactionFailure($failure)
        #else
        Menu {
            ForEach(ReactionKind.allCases, id: \.self) { kind in
                Toggle("\(kind.emoji) \(kind.name)", isOn: Binding { mine.contains(kind) } set: { _ in subject.toggle(kind, failure: $failure) })
            }
        } label: {
            Image(systemName: "face.smiling")
                .foregroundStyle(Color.secondary)
        }
        .menuIndicator(.hidden)
        // A borderless menu on the Mac ignores its label's color.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Add Reaction")
        .accessibilityLabel("Add Reaction")
        .reactionFailure($failure)
        #endif
    }
}

#if os(iOS)
/// The `UIButton` that `ReactionButton` shows on iOS. A list creates a reaction button for each comment during a
/// scroll, and a SwiftUI `Menu` takes longer to create than a `UIButton`.
private struct ReactionMenuButton: UIViewRepresentable {
    /// The viewer's own reactions, which have a checkmark in the menu.
    let mine: Set<ReactionKind>
    let toggle: (ReactionKind) -> Void

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "face.smiling"), for: .normal)
        button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(textStyle: .body), forImageIn: .normal)
        button.tintColor = .secondaryLabel
        button.showsMenuAsPrimaryAction = true
        button.toolTip = "Add Reaction"
        button.accessibilityLabel = "Add Reaction"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        button.menu = UIMenu(children: ReactionKind.allCases.map { kind in
            UIAction(title: "\(kind.emoji) \(kind.name)", state: mine.contains(kind) ? .on : .off) { _ in toggle(kind) }
        })
    }
}
#endif

extension View {
    fileprivate func reactionFailure(_ failure: Binding<String?>) -> some View {
        alert(
            "Could Not Change the Reaction",
            isPresented: Binding { failure.wrappedValue != nil } set: { if !$0 { failure.wrappedValue = nil } }
        ) {
            Button("OK") {}
        } message: {
            Text(failure.wrappedValue ?? "")
        }
    }
}
