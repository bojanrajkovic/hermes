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
    /// The files of the pull request that the tab has open, whether or not the tab shows them.
    @MainActor var open: ChangedFiles? { user.openFiles[tab] }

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
            .archiveProgress(of: files)
            .showing(.pullRequest(files.pullRequest), in: store)
            .navigationDestination(isPresented: isDiffPushed) { FileDiffPage(files: files, store: store) }
    }
}

/// The page that shows one file's diff. A tap on an identifier shows its definition in a
/// sheet, and `FileDiffView` shows a line's comments in a sheet.
struct FileDiffPage: View {
    @Bindable var files: ChangedFiles
    let store: GitHubStore

    var body: some View {
        FileDiffView(files: files)
            .archiveProgress(of: files)
            .showing(.pullRequest(files.pullRequest), in: store)
            .sheet(isPresented: $files.showsDefinition) { DefinitionSheet(files: files) }
            #if DEBUG
            // A thread has a line only after the diff loads, so the demo opens its sheets then.
            .task(id: files.hasLoaded) {
                guard files.hasLoaded, let threads = store.details[files.pullRequest]?.reviewThreads,
                      let thread = threads.first(where: { $0.path == files.selection && !$0.isResolved })
                else { return }
                if Demo.screen == "threads" { files.showComments(ofThread: thread.id) }
                if Demo.screen == "composer" { files.startInventedReply(toThread: thread.id, text: Demo.reply) }
            }
            #endif
    }
}
#endif
