import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// A box at the end of a pull request's or an issue's conversation for a comment that is not
/// part of a review.
///
/// The text loads when the view appears, so callers give each item its own view with `.id(key)`.
struct CommentComposer: View {
    @State private var draft: CommentDraft

    /// - Parameter subjectID: The node ID of the pull request or issue.
    init(key: ItemKey, subjectID: String, store: GitHubStore) {
        _draft = State(initialValue: CommentDraft(key: key, subjectID: subjectID, store: store))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $draft.text)
                .commentEditor(placeholder: "Leave a comment", isEmpty: draft.text.isEmpty)
                .frame(minHeight: Theme.composerMinHeight, maxHeight: Theme.composerMaxHeight)
                .fixedSize(horizontal: false, vertical: true)
                .disabled(draft.isSending)
                .accessibilityLabel("New comment")
            HStack {
                Text("Markdown · ⌘↩ comments")
                    .font(Theme.Fonts.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if draft.isSending { ProgressView().controlSize(.small) }
                Button("Comment") { Task { await draft.send() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .mainAction(isDisabled: !draft.canSend)
            }
        }
        .onAppear { draft.load() }
        .onChange(of: draft.text) { draft.save() }
        .alert("Could Not Comment", isPresented: Binding(get: { draft.failure != nil }, set: { if !$0 { draft.failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(draft.failure ?? "")
        }
    }
}
