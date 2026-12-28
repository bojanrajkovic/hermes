#if os(iOS)
import DiffUI
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// A tab's access to its changed files. The tab's pages read it from the environment to open,
/// show, and close the files.
struct TabFiles {
    let user: UserModel
    let tab: AppTab

    /// The files that the tab shows. Nil while the tab shows none.
    @MainActor var shown: ChangedFiles? { user.files[tab] }

    @MainActor func show(_ pullRequest: PullRequest) { user.showFiles(of: pullRequest, in: tab) }
    @MainActor func close() { user.files[tab] = nil }
}

extension EnvironmentValues {
    /// The changed files of the tab that this view is in.
    @Entry var tabFiles: TabFiles?
}

/// The page that lists a pull request's changed files. On a narrow screen, a tap on a file
/// pushes the file's diff. In the list pane, the diff shows beside the pane.
struct FilesChangedPage: View {
    @Bindable var files: ChangedFiles
    let store: GitHubStore
    @Environment(\.isListPane) private var isListPane

    var body: some View {
        // Going back from the diff closes the file. The file stays open when the screen becomes
        // wide and the diff moves beside the pane.
        let isDiffPushed = Binding {
            !isListPane && files.selection != nil
        } set: { isPushed in
            if !isPushed, !isListPane { files.selection = nil }
        }
        ChangedFilesList(files: files, isInListPane: isListPane)
            .showing(.pullRequest(files.pullRequest), in: store)
            .navigationDestination(isPresented: isDiffPushed) { FileDiffPage(files: files, store: store) }
    }
}

/// The page that shows one file's diff. A tap on an identifier shows its definition in a
/// sheet, and a tap elsewhere on a line that has review threads shows the threads in a sheet.
struct FileDiffPage: View {
    @Bindable var files: ChangedFiles
    let store: GitHubStore
    @State private var shownThreads: LineThreads?

    /// The threads of one line, by ID. The sheet reads the threads from the store, so the sheet
    /// shows a reply that arrives while it is open.
    private struct LineThreads: Identifiable {
        let id: [ReviewThread.ID]
    }

    var body: some View {
        FileDiffView(files: files) {
            // The user can tap a line while the definition sheet is open, and a page shows one sheet
            // at a time, so close the definition sheet first.
            files.showsDefinition = false
            shownThreads = LineThreads(id: $0.map(\.id))
        }
            .showing(.pullRequest(files.pullRequest), in: store)
            .sheet(isPresented: $files.showsDefinition) { DefinitionSheet(files: files) }
            .sheet(item: $shownThreads) { shown in
                if let url = store.pullRequest(files.pullRequest)?.url {
                    let threads = store.details[files.pullRequest]?.reviewThreads.filter { shown.id.contains($0.id) } ?? []
                    ThreadsSheet(threads: threads, baseURL: url, isNew: files.isNew)
                }
            }
            #if DEBUG
            .task {
                guard Demo.screen == "threads", let threads = store.details[files.pullRequest]?.reviewThreads else { return }
                shownThreads = LineThreads(id: threads.filter { $0.path == files.selection && !$0.isResolved }.map(\.id))
            }
            #endif
    }
}

/// The review threads of one line of a diff.
private struct ThreadsSheet: View {
    let threads: [ReviewThread]
    /// The pull request's page on github.com. Relative links in a comment resolve against it.
    let baseURL: URL
    let isNew: (Comment) -> Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.cardPadding) {
                    // The user tapped the line to read its threads, so a resolved thread shows its comments too.
                    ForEach(threads) { ThreadCard(thread: $0, baseURL: baseURL, startsExpanded: true, isNew: isNew) }
                }
                .padding()
            }
            .navigationTitle(threads.count == 1 ? "1 Thread" : "\(threads.count) Threads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif
