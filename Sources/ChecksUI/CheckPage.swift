#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// Shows one check's name, state, and duration above its log, steps, or summary. ``ChecksList``
/// pushes this page.
struct CheckPage: View {
    /// The check that the user opened, and the commit that it ran on. The page stays on this commit
    /// when someone pushes a new commit to the pull request.
    struct Target: Hashable {
        let check: Check
        let commit: CommitKey
    }

    let target: Target
    let store: GitHubStore
    @State private var model = ChecksModel()

    var body: some View {
        // After a re-run, the page follows the new attempt.
        let check = CheckList.current(target.check, in: store.checks[target.commit]?.checks ?? [])
        CheckDetailView(check: check, repository: target.commit.repository, client: store.client) {
            header(of: check)
        }
        .showing(.checks(target.commit), in: store)
        .rerunAlert(model)
        .navigationTitle(check.run?.workflow?.name ?? check.appName ?? "Check")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func header(of check: Check) -> some View {
        VStack(alignment: .leading, spacing: Theme.rowGlyphSpacing) {
            CheckPageTitle(check: check)
            if check.canRerun, let job = check.jobID {
                RerunButton(title: "Re-run Job") { await model.rerun(.job(job), on: target.commit, in: store) }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, Theme.rowGlyphSpacing)
    }
}

/// A check's glyph, name, state, and duration, and the button that opens its page in the browser.
private struct CheckPageTitle: View {
    let check: Check
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: Theme.rowGlyphSpacing) {
            StatusGlyph(state: check.state).font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(check.name)
                    .font(Theme.Fonts.paneHeading)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .truncationMode(.tail)
                FlowLayout(spacing: Theme.rowDetailSpacing) {
                    // `TimingText` shows "running for" on a running check, so the state label would repeat it.
                    if check.state != .running { Text(check.state.label) }
                    if check.duration != nil { Text("·") }
                    if check.state == .running || check.duration != nil { TimingText(check: check) }
                }
                .font(Theme.Fonts.meta)
                .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: Theme.rowGlyphSpacing)
            if let url = check.url {
                Button { openURL(url) } label: {
                    Label(check.linkTitle, systemImage: "arrow.up.forward.square")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: Theme.tapSize, minHeight: Theme.tapSize)
                        .contentShape(.rect)
                }
            }
        }
    }
}

/// A button that asks GitHub to run jobs again. After a tap, it shows a spinner and stays disabled
/// until the checks have reloaded.
struct RerunButton: View {
    let title: String
    let rerun: () async -> Void
    @State private var isRunning = false

    var body: some View {
        Button {
            // Leaving the page doesn't cancel this task, so the checks still reload.
            Task {
                isRunning = true
                await rerun()
                isRunning = false
            }
        } label: {
            HStack(spacing: Theme.rowGlyphSpacing) {
                if isRunning {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.clockwise").accessibilityHidden(true)
                }
                Text(title)
            }
        }
        .disabled(isRunning)
    }
}
#endif
