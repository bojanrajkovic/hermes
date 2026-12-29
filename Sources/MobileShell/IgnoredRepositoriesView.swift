#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The sheet that manages the ignored repositories. The first section lists the ignored
/// repositories, and the second lists the other repositories that the app has loaded. The user swipes
/// a repository in the first section to stop ignoring it, and taps a repository in the second to
/// ignore it.
struct IgnoredRepositoriesView: View {
    let ignoreList: IgnoreList
    /// Every repository that the app has loaded. `GitHubStore.knownRepositories` sorts them by name.
    let known: [RepositoryRef]
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let ignored = ignoreList.repositories.sorted { $0.description < $1.description }.filter(matches)
        let others = known.filter { !ignoreList.repositories.contains($0) && matches($0) }

        NavigationStack {
            List {
                // A search hides a section that has no match.
                if text.isEmpty || !ignored.isEmpty {
                    Section {
                        if ignored.isEmpty {
                            Text("No repositories are ignored.").foregroundStyle(.secondary)
                        }
                        ForEach(ignored, id: \.self) { repository in
                            Label(repository.description, systemImage: "eye.slash")
                                .listItemTint(.secondary)
                                .swipeActions {
                                    Button("Stop Ignoring", systemImage: "eye") { ignoreList.repositories.remove(repository) }
                                }
                        }
                    } header: {
                        Text("Ignored")
                    } footer: {
                        Text("Hermes hides pull requests and issues in these repositories from every list. You can still open them from a link. Your ignored repositories sync through iCloud to Hermes on your other devices.")
                    }
                }

                if !others.isEmpty {
                    Section("Other Repositories") {
                        ForEach(others, id: \.self) { repository in
                            Button {
                                ignoreList.repositories.insert(repository)
                            } label: {
                                Label(repository.description, systemImage: "plus.circle")
                            }
                            .tint(.primary)
                            .accessibilityHint("Ignores the repository")
                        }
                    }
                }
            }
            .animation(.default, value: ignoreList.repositories)
            .overlay {
                if !text.isEmpty, ignored.isEmpty, others.isEmpty { ContentUnavailableView.search(text: text) }
            }
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Repository")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Ignored Repositories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func matches(_ repository: RepositoryRef) -> Bool {
        text.isEmpty || repository.description.localizedCaseInsensitiveContains(text)
    }
}
#endif
