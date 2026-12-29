#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

extension View {
    /// Adds a box under a pull request's or an issue's page for a comment that isn't part of a
    /// review. The box stays at the bottom of the page while the page scrolls, and moves up with the keyboard.
    /// - Parameter subjectID: The node ID of the pull request or issue.
    func commentBox(on key: ItemKey, subjectID: String) -> some View {
        modifier(CommentBoxModifier(key: key, subjectID: subjectID))
    }
}

private struct CommentBoxModifier: ViewModifier {
    let key: ItemKey
    let subjectID: String
    @Environment(\.tabFiles) private var files

    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom) {
                if let user = files?.user { CommentBox(draft: user.commentDraft(on: key, subjectID: subjectID)) }
            }
    }
}

/// A text field that grows with its text, and a Send button.
private struct CommentBox: View {
    @Bindable var draft: CommentDraft
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            TextField("Leave a comment", text: $draft.text, axis: .vertical)
                .lineLimit(1...Theme.commentBoxMaxLines)
                .focused($isFocused)
                .disabled(draft.isSending)
                .accessibilityLabel("New comment")
                .padding(.vertical, Theme.cardPadding)
                .padding(.leading, Theme.cardPadding)
            Button(action: send) {
                Group {
                    if draft.isSending {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.up.circle.fill").font(.title2)
                    }
                }
                .frame(minWidth: Theme.tapSize, minHeight: Theme.tapSize)
                .contentShape(.rect)
            }
            .disabled(!draft.canSend)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityLabel("Send Comment")
        }
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Theme.tapSize / 2))
        .padding(.horizontal)
        .padding(.vertical, Theme.rowGlyphSpacing)
        .frame(maxWidth: Theme.conversationMaxWidth)
        .onChange(of: draft.text) { draft.save() }
        .alert("Could Not Comment", isPresented: Binding { draft.failure != nil } set: { if !$0 { draft.failure = nil } }) {
            Button("OK") {}
        } message: {
            Text(draft.failure ?? "")
        }
    }

    /// Sends the comment, and closes the keyboard once GitHub has accepted it, so the page shows the comment.
    private func send() {
        Task {
            await draft.send()
            if draft.failure == nil { isFocused = false }
        }
    }
}
#endif
