#if os(iOS)
import DiffUI
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// A tab's access to its changed files. The tab's pages read it from the environment to open
/// and show the files.
struct TabFiles {
    let user: UserModel
    let tab: AppTab

    /// The files that the tab shows. Nil while the tab shows none.
    @MainActor var shown: ChangedFiles? { user.files[tab] }
    /// The files of the pull request that the tab has open, whether or not the tab shows them.
    @MainActor var open: ChangedFiles? { user.openFiles[tab] }

    @MainActor func show(_ pullRequest: PullRequest) { user.showFiles(of: pullRequest, in: tab) }
}

extension EnvironmentValues {
    /// The changed files of the tab that this view is in.
    @Entry var tabFiles: TabFiles?
}

/// The page that shows the diffs of a pull request's changed files. A tap on an identifier shows
/// its definition in a sheet, and `FilesDiffView` shows its own sheets and pages.
struct FilesChangedPage: View {
    @Bindable var files: ChangedFiles
    let store: GitHubStore

    var body: some View {
        FilesDiffView(files: files)
            // A link in one pull request's files can open another pull request's files on this page. The
            // diff's collection view always shows the files that it was created with, so the new ID
            // makes SwiftUI create the view again.
            .id(ObjectIdentifier(files))
            .archiveProgress(of: files)
            .showing(.pullRequest(files.pullRequest), in: store)
            .sheet(isPresented: $files.showsDefinition) { DefinitionSheet(files: files) }
            #if DEBUG
            // A thread has a line only after the diff loads, so the demo opens its sheets then.
            .task(id: files.hasLoaded) {
                guard files.hasLoaded else { return }
                if Demo.screen == "jump" { files.showsFileList = true }
                guard let thread = store.details[files.pullRequest]?.reviewThreads.first(where: { $0.path == Demo.file && !$0.isResolved })
                else { return }
                if Demo.screen == "threads" { files.showComments(ofThread: thread.id) }
                if Demo.screen == "composer" { files.startInventedReply(toThread: thread.id, text: Demo.reply) }
            }
            #endif
    }
}
#endif
