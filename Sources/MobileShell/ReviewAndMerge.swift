#if os(iOS)
import DiffUI
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The Review button and the Merge menu of an open pull request, side by side under its badges.
/// At an accessibility text size, the menu is under the button.
///
/// The Review button opens the sheet that submits the review, and its title shows the number
/// of pending comments. The Merge menu offers the Mac's choices, from `MergeChoices`: the merge methods
/// that the repository allows, merging past unmet requirements, and auto-merge. A draft shows
/// a Ready for Review button in the menu's place. A line under the buttons says why the pull
/// request can't merge.
struct ReviewAndMerge: View {
    let pullRequest: PullRequest
    let store: GitHubStore
    @Environment(\.tabFiles) private var files
    @Environment(\.isDemo) private var isDemo
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isFinishingReview = Demo.screen == "review"
    /// The merge that the user is asked to confirm.
    @State private var pending: PendingMerge?
    @State private var isBusy = false
    @State private var failure: Failure?

    private struct PendingMerge: Hashable {
        let method: MergeMethod
        /// Whether the merge bypasses unmet requirements. GitHub allows that only for a viewer who has the bypass permission.
        let bypassing: Bool
    }

    private struct Failure {
        let title: String
        let message: String
    }

    private var key: ItemKey { pullRequest.key }
    /// The store loads the readiness while the pull request's page is on screen.
    private var readiness: MergeReadiness? { store.readiness[key] }
    private var choices: MergeChoices { MergeChoices(readiness: readiness, pullRequest: pullRequest) }
    private var canMarkReady: Bool { pullRequest.isDraft && readiness?.viewerCanPush == true }

    var body: some View {
        // Only an open pull request can be reviewed or merged.
        if pullRequest.state == .open {
            let choices = choices
            VStack(alignment: .leading, spacing: Theme.rowGlyphSpacing) {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: Theme.rowGlyphSpacing)) : AnyLayout(HStackLayout(spacing: Theme.rowGlyphSpacing))
                layout {
                    // The review is in the `ChangedFiles` that the tab stores for its open pull request.
                    if let review = files?.open, review.pullRequest == key { reviewButton(review) }
                    mergeControl(choices)
                }
                .controlSize(.large)
                .fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

                if !canMarkReady, !choices.canMerge {
                    Text(choices.help).font(Theme.Fonts.pageMeta).foregroundStyle(.secondary)
                }
            }
            // A sheet inherits its parent's text style, so this sheet is attached outside the stack that sets the buttons' text style.
            .sheet(isPresented: $isFinishingReview) {
                if let review = files?.open {
                    FinishReviewSheet(files: review) { files?.show(pullRequest) }
                        // The review needs the diff to find each pending comment's line, and `MainView` loads the diff only while the files are on screen.
                        .task { if files?.shown == nil { await review.run() } }
                }
            }
            .confirmationDialog(
                pending.map(confirmation(of:))?.title ?? "", isPresented: Binding { pending != nil } set: { if !$0 { pending = nil } },
                titleVisibility: .visible, presenting: pending
            ) { pending in
                Button(confirmation(of: pending).action, role: pending.bypassing ? .destructive : nil) { merge(pending.method) }
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                Text(confirmation(of: pending).message)
            }
            .alert(failure?.title ?? "", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
                Button("OK") {}
            } message: {
                Text(failure?.message ?? "")
            }
        }
    }

    private func reviewButton(_ review: ChangedFiles) -> some View {
        let title = review.pendingCount == 0 ? "Review" : "Review · \(review.pendingCount) pending"
        return Button {
            isFinishingReview = true
        } label: {
            // Beside an open diff, the page is in the narrow list pane, where only the number fits.
            ViewThatFits(in: .horizontal) {
                Text(title)
                Text(verbatim: "Review · \(review.pendingCount)")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private func mergeControl(_ choices: MergeChoices) -> some View {
        if canMarkReady {
            Button(action: markReady) {
                Text(isBusy ? "Marking Ready…" : "Ready for Review").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)
        } else {
            Menu {
                if choices.canMerge {
                    ForEach(choices.methods, id: \.self) { method in
                        Button(method.title) { confirm(PendingMerge(method: method, bypassing: false)) }
                    }
                } else if choices.canBypass {
                    choice("Merge Without Requirements", from: choices.methods) { pending = PendingMerge(method: $0, bypassing: true) }
                }
                // Auto-merge can be turned off before GitHub merges, so neither entry asks first.
                if choices.canEnableAutoMerge {
                    choice("Enable Auto-Merge", from: choices.methods) { setAutoMerge($0) }
                } else if choices.canDisableAutoMerge {
                    Button("Disable Auto-Merge") { setAutoMerge(nil) }
                }
            } label: {
                // The chevron follows the title, as in a pop-up button.
                HStack(spacing: Theme.rowMetaSpacing) {
                    Text(isBusy ? "Merging…" : "Merge")
                    Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!choices.hasChoice || isBusy)
        }
    }

    /// Builds a submenu of merge methods, or a plain button when the repository allows only one method.
    @ViewBuilder
    private func choice(_ title: String, from methods: [MergeMethod], action: @escaping (MergeMethod) -> Void) -> some View {
        if let only = methods.first, methods.count == 1 {
            Button(title) { action(only) }
        } else {
            Menu(title) {
                ForEach(methods, id: \.self) { method in
                    Button(method.title) { action(method) }
                }
            }
        }
    }

    /// Asks the user to confirm a merge. For a stacked pull request it first loads the stack
    /// from GitHub, because the confirmation lists every pull request that merges and the
    /// owner's open list may not have them all.
    private func confirm(_ merge: PendingMerge) {
        Task {
            // The demo's tokens aren't real, so the demo skips this request.
            if !isDemo { await store.loadStack(of: pullRequest) }
            pending = merge
        }
    }

    private func confirmation(of pending: PendingMerge) -> MergeChoices.Confirmation {
        choices.confirmation(of: pending.method, bypassing: pending.bypassing, merging: store.mergeSet(of: pullRequest))
    }

    // MARK: Writing to GitHub

    /// Merges the pull request and, when it's stacked, the stack members below it, then loads
    /// the merged pull requests and the owner's lists again. When the merge fails, an alert
    /// shows GitHub's reason.
    private func merge(_ method: MergeMethod) {
        let merged = store.mergeSet(of: pullRequest)
        run(failureTitle: "Could Not Merge") {
            try await store.client.merge(pullRequest, method: method)
            for member in merged { await store.refetch(member.key) }
            if let owner = files?.user.owner { await store.refresh(owner) }
        }
    }

    /// Turns auto-merge on with `method`, or off when `method` is nil.
    private func setAutoMerge(_ method: MergeMethod?) {
        run(failureTitle: method == nil ? "Could Not Disable Auto-Merge" : "Could Not Enable Auto-Merge") {
            if let method {
                try await store.client.enableAutoMerge(pullRequestID: pullRequest.id, method: method, expectedHeadOID: pullRequest.headOID)
            } else {
                try await store.client.disableAutoMerge(pullRequestID: pullRequest.id)
            }
            await store.refetch(key)
        }
    }

    // Marks the pull request ready without a confirmation, because a pull request can be converted back to a draft on GitHub.
    private func markReady() {
        run(failureTitle: "Could Not Mark Ready for Review") {
            try await store.client.markReadyForReview(pullRequestID: pullRequest.id)
            await store.refetch(key)
        }
    }

    /// Runs one write to GitHub with the controls disabled, and shows the error of a write that
    /// fails. It then loads the readiness again, because the write or its failure can change
    /// what the menu offers.
    private func run(failureTitle: String, _ write: @escaping () async throws -> Void) {
        isBusy = true
        Task {
            do {
                try await write()
            } catch {
                failure = Failure(title: failureTitle, message: describe(error))
            }
            await store.loadReadiness(key)
            isBusy = false
        }
    }
}
#endif
