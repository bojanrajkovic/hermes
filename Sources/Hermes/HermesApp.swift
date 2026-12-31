import AppKit
import DiffUI
import GitHubKit
import HermesUI
import SessionsUI
import StateKit
import os
import SwiftUI
import UserNotifications

@main
@MainActor
enum Main {
    static func main() {
        // A developer tool: renders the app's screens to PNG files and exits.
        if let directory = ProcessInfo.processInfo.environment["HERMES_SNAPSHOT_DIR"] {
            Snapshots.run(into: URL(fileURLWithPath: directory, isDirectory: true))
        } else {
            HermesApp.main()
        }
    }
}

/// Owns the app's state, so it can ask before a quit ends running sessions,
/// and sends each link and each clicked notification to a window.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Whether Hermes runs from its app bundle. `UNUserNotificationCenter.current()` crashes outside a bundle.
    private static let isInBundle = Bundle.main.bundleIdentifier != nil
    let store = AppStore(cloud: NSUbiquitousKeyValueStore.default, canNotify: isInBundle)

    /// Asks before quitting while Claude sessions run: they do not survive it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = store.sessions.sessions.count { $0.state == .running }
        guard running > 0 else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = running == 1
            ? "Quit Hermes and end 1 running Claude session?"
            : "Quit Hermes and end \(running) running Claude sessions?"
        alert.informativeText = "Sessions do not survive quitting. Their worktrees stay on disk."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    /// Restores the store's snapshot before windows open, so their first frame shows the lists. Sets the
    /// notification center's delegate here too: if it's set later, macOS drops the click that launched Hermes.
    func applicationWillFinishLaunching(_ notification: Notification) {
        store.github.restore(from: StoreSnapshot.url)
        if Self.isInBundle { UNUserNotificationCenter.current().delegate = self }
    }

    /// Comes to the front: launched by `open` from a background process, macOS can leave the app behind.
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await saveSnapshots() }
        NSApp.activate()
        // Even with webhooks off, because a crash while they were on leaves forwarders running.
        WebhookForwarder.endLeftovers()
        store.relays.sync()
        Task { await store.keepForwardersInSync() }
        Task { await store.notifier.keepRelaysUpdated() }
        Task { await store.notifier.watchStates() }
        Task { await store.askAboutNotifications() }
        #if DEBUG
        Task { await receiveTestFrame() }
        #endif
    }

    #if DEBUG
    /// Reads a relay message from the file at the path in `HERMES_RELAY_FRAME`, and handles it as if a relay had
    /// sent it. It waits five seconds first, so a developer can bring another app to the front.
    private func receiveTestFrame() async {
        guard let path = ProcessInfo.processInfo.environment["HERMES_RELAY_FRAME"],
              let frame = try? Data(contentsOf: URL(fileURLWithPath: path)),
              case .event(let event) = RelayMessage(frame: frame) else { return }
        try? await Task.sleep(for: .seconds(5))
        store.relays.onEvent(event)
    }
    #endif

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await store.checkOrganizationHookScope() }
        Task { await store.notifier.updatePermission() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.forwarders.stopAll()
        store.relays.stopAll()
        Self.write(store.github.snapshot())
    }

    /// Saves the store's snapshot every 2 minutes, so a crash loses little. Encoding and
    /// writing run off the main actor.
    private func saveSnapshots() async {
        while (try? await Task.sleep(for: .seconds(120))) != nil {
            let snapshot = store.github.snapshot()
            await Task.detached(priority: .utility) { Self.write(snapshot) }.value
        }
    }

    nonisolated private static func write(_ snapshot: StoreSnapshot) {
        do {
            try snapshot.write(to: StoreSnapshot.url)
        } catch {
            Logger(subsystem: "com.coderinserepeat.hermes", category: "store")
                .error("snapshot not saved: \(error, privacy: .public)")
        }
    }

    /// A link opens in the frontmost window, or in a new one when it asks for one with `?window=new`.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { store.open(url) }
    }
}

/// macOS calls the notification center's delegate on the main thread, but the protocol isn't marked `@MainActor`,
/// so the conformance is isolated (SWIFTUI-RULES.md §12.1).
extension AppDelegate: @MainActor UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(Notifier.presentation(of: notification.request.content.item, shown: store.frontmost?.destination))
    }

    /// Opens a clicked notification's page as a `hermes://` link.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let url = response.notification.request.content.page.flatMap(DeepLink.appURL(forGitHub:)) { store.open(url) }
        completionHandler()
    }
}

struct HermesApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        // AppKit reads this once, before the first table exists. Without it a table averages the
        // heights of rows it has not shown, and the diff's scroll bar moves as real heights arrive.
        UserDefaults.standard.register(defaults: ["NSTableViewCanEstimateRowHeights": false])
    }

    var body: some Scene {
        let store = delegate.store
        // Each window's value is what it shows. macOS saves it, so windows come back after a relaunch.
        WindowGroup("Hermes", for: WindowState.self) { $state in
            WindowRoot(store: store, state: $state)
                .frame(minWidth: Theme.windowMinWidth, minHeight: Theme.windowMinHeight)
                .environment(\.openURL, store.openURLAction)
        } defaultValue: {
            // A window macOS does not restore opens on the account and place used last.
            WindowState(login: store.lastLogin, url: store.lastPlace)
        }
        // Links go through the app delegate, which picks the window. Without this a window group makes a window per link.
        .handlesExternalEvents(matching: [])
        .defaultSize(width: Theme.windowDefaultWidth, height: Theme.windowDefaultHeight)
        .windowResizability(.contentMinSize)
        .commands {
            HermesCommands(store: store)
            DiffCommands()
        }

        Settings {
            SettingsView().environment(store).environment(\.openURL, store.openURLAction)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: Theme.settingsMinWidth, height: Theme.settingsDefaultHeight)
    }
}

/// One window: its own `WindowModel`, made from the state the window was opened or restored with.
struct WindowRoot: View {
    @Binding var state: WindowState
    @State private var model: WindowModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.controlActiveState) private var activeState

    init(store: AppStore, state: Binding<WindowState>) {
        _state = state
        let model = WindowModel(store: store)
        model.pullRequestTab = state.wrappedValue.tab
        model.expansion = state.wrappedValue.expansion
        _model = State(initialValue: model)
    }

    var body: some View {
        RootView()
            .environment(model)
            .focusedSceneValue(model)
            .task {
                model.store.frontmost = model.store.frontmost ?? model
                if let url = state.url, let link = DeepLink(url: url) { model.pendingLink = link }
                await model.start(login: state.login)
                await model.store.discoverRelays()
            }
            .onChange(of: activeState, initial: true) {
                if activeState == .key {
                    model.store.frontmost = model
                    model.store.lastPlace = state.url
                }
            }
            // Hermes keeps running with no window, so this clears `frontmost` when its window closes. A later
            // link then opens a new window.
            .onDisappear {
                if model.store.frontmost === model { model.store.frontmost = nil }
            }
            // Records history for every way of moving. SwiftUI calls this once per view update, so a
            // move that sets the destination, scope, and tab makes one entry.
            .onChange(of: model.place, initial: true) { model.recordPlace() }
            // Kept current, so a restored window shows its account and what it showed.
            .onChange(of: WindowState(
                id: state.id, login: model.account?.login, url: model.placeURL, tab: model.pullRequestTab, expansion: model.expansion
            )) { _, new in
                state = new
                if activeState == .key { model.store.lastPlace = new.url }
            }
    }
}

/// The menu bar: every action in the window has an entry here with its shortcut.
/// Window commands act on the focused window.
struct HermesCommands: Commands {
    let store: AppStore
    @FocusedValue(WindowModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // A link that launches Hermes arrives before any window is up, and macOS doesn't open a window
        // for that launch. The commands' `openWindow` works before any window opens, so the store opens
        // windows with it.
        let _ = store.openWindow = { openWindow(value: $0) }
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(value: WindowState(login: model?.account?.login)) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Open Link in New Window…") { model?.isOpenLinkShown = true }
                .keyboardShortcut("o", modifiers: [.command, .option])
                .disabled(model?.viewer == nil)
            Divider()
            Button("Start Claude Session…") { model?.launching = model?.launchableOrigin }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(model?.launchableOrigin == nil)
        }

        CommandGroup(before: .sidebar) {
            ForEach(PullRequestTab.allCases) { tab in
                Button(tab.title) { model?.pullRequestTab = tab }
                    .keyboardShortcut(KeyEquivalent(Character("\(tab.rawValue + 1)")), modifiers: .command)
                    .disabled(model?.isShowingPullRequest != true || (tab == .sessions && model?.openPullRequestHasSessions != true))
            }
            Divider()
            Toggle("Show All Bot Pull Requests", isOn: Binding { store.showingAllBots } set: { store.showingAllBots = $0 })
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Button("Refresh") { Task { await model?.refresh() } }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model == nil)
            Divider()
        }

        CommandMenu("Go") {
            Button("Back") { model?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(model?.canGoBack != true)
            Button("Forward") { model?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(model?.canGoForward != true)
            Divider()
            Button("Command Palette…") { model?.isPaletteShown.toggle() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(model?.viewer == nil)
            Divider()
            Button("Down the Stack") { model?.moveInStack(by: -1) }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(model?.canMoveDownStack != true)
            Button("Up the Stack") { model?.moveInStack(by: 1) }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(model?.canMoveUpStack != true)
            Divider()
            Button("Open on GitHub") {
                if let url = model?.destinationURL { store.openInBrowser(url) }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(model?.destinationURL == nil)
        }

        CommandMenu("Account") {
            ForEach(model?.viewer?.accounts ?? []) { account in
                Toggle(
                    account.name ?? account.login,
                    isOn: Binding(get: { model?.account == account }, set: { _ in model?.select(account) })
                )
            }
        }
    }
}

extension WindowModel {
    var isShowingPullRequest: Bool {
        if case .pullRequest = destination { true } else { false }
    }

    var openPullRequestHasSessions: Bool {
        guard case .pullRequest(let key) = destination else { return false }
        return !sessions(startedFrom: key, isPullRequest: true).isEmpty
    }
}

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    /// `WebBrowser.apps()` queries LaunchServices, so it's too slow to call on every redraw.
    @State private var browsers = WebBrowser.apps()

    var body: some View {
        @Bindable var model = store
        TabView {
            Tab("General", systemImage: "gearshape") {
                Form {
                    Picker(selection: $model.refreshInterval) {
                        Text("30 seconds").tag(TimeInterval(30))
                        Text("1 minute").tag(TimeInterval(60))
                        Text("2 minutes").tag(TimeInterval(120))
                        Text("5 minutes").tag(TimeInterval(300))
                    } label: {
                        Text("Refresh in the background every")
                        Text("While Hermes is in front, the lists refresh every 15 seconds.")
                    }
                    Toggle(isOn: $model.showingAllBots) {
                        Text("Show all bot pull requests")
                        Text("When off, a bot's pull request shows only if its checks fail or it has merge conflicts.")
                    }
                    Picker(selection: $model.webBrowser) {
                        Text("Default browser").tag(String?.none)
                        ForEach(browsers) { app in
                            Text(app.name).tag(Optional(app.id))
                        }
                    } label: {
                        Text("Open web pages in")
                        Text("If your default browser is a link router such as Switchbar, pick a browser here. Otherwise Open on GitHub sends you back to Hermes.")
                    }
                    WebhooksSection()
                    RelaySection()
                    IgnoredRepositoriesSection()
                }
                .formStyle(.grouped)
            }
            Tab("Notifications", systemImage: "bell") {
                NotificationSettingsView()
            }
            Tab("Sessions", systemImage: "terminal") {
                SessionSettingsView()
            }
        }
        .frame(
            minWidth: Theme.settingsMinWidth, idealWidth: Theme.settingsMinWidth,
            minHeight: Theme.settingsMinHeight, idealHeight: Theme.settingsDefaultHeight
        )
        .background(ResizableWindow())
    }
}

/// Lets the user resize the window it is in. A `Settings` scene's window has a fixed size,
/// and `windowResizability` does not change that.
private struct ResizableWindow: NSViewRepresentable {
    final class View: NSView {
        override func viewDidMoveToWindow() {
            window?.styleMask.insert(.resizable)
        }
    }

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {}
}

/// The switch for webhook forwarders, with what they are doing and a way to install the extension they need.
struct WebhooksSection: View {
    @Environment(AppStore.self) private var store
    @State private var isInstalled = WebhookForwarder.binary != nil
    @State private var isInstalling = false
    @State private var installError: String?

    var body: some View {
        @Bindable var model = store
        Section {
            Toggle(isOn: $model.usesWebhooks) {
                Text("Get changes as they happen")
                Text("Adds a webhook named \"cli\" to up to 20 of your own repositories, the ones with pull requests on screen, and to the organizations you pick. GitHub removes it when Hermes quits. Other repositories refresh on the timer.")
            }
            if store.usesWebhooks, !isInstalled {
                LabeledContent {
                    Button(isInstalling ? "Installing…" : "Install") { install() }
                        .disabled(isInstalling)
                } label: {
                    Text("Needs the gh webhook extension")
                    Text(verbatim: installError ?? "gh extension install cli/gh-webhook")
                        .foregroundStyle(installError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                }
            } else if store.usesWebhooks {
                LabeledContent("Forwarders running", value: store.forwarders.running.count, format: .number)
                ForEach(store.ownedOrganizations, id: \.self) { organization in
                    Toggle(isOn: Binding {
                        store.forwardedOrganizations.contains(organization)
                    } set: { isOn in
                        if isOn { store.forwardedOrganizations.insert(organization) } else { store.forwardedOrganizations.remove(organization) }
                    }) {
                        Text(verbatim: "Include \(organization)")
                        Text("While a window shows this organization, one webhook on it covers all its repositories. Its other owners see it.")
                    }
                }
                if !store.forwardedOrganizations.isEmpty, store.hasOrganizationHookScope == false {
                    let command = "gh auth refresh -h github.com -s \(WebhookForwarder.organizationScope)"
                    LabeledContent {
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                        }
                    } label: {
                        Text("Organizations need one more permission")
                        Text("Run this in a terminal, then come back to Hermes.")
                        Text(verbatim: command).font(.body.monospaced()).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func install() {
        isInstalling = true
        Task {
            do {
                try await WebhookForwarder.install()
                installError = nil
                await store.syncForwarders()
            } catch GitHubError.commandFailed(let message) {
                installError = message
            } catch {
                installError = "The GitHub CLI was not found."
            }
            isInstalled = WebhookForwarder.binary != nil
            isInstalling = false
        }
    }
}

/// The repositories left out of the lists, with a menu of every repository Hermes has loaded to add one.
struct IgnoredRepositoriesSection: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let addable = store.knownRepositories.filter { !store.ignoredRepositories.contains($0) }
        Section {
            if store.ignoredRepositories.isEmpty {
                Text("No repositories are ignored.")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.ignoredRepositories.sorted { $0.description < $1.description }, id: \.self) { repository in
                HStack(spacing: 8) {
                    Image(systemName: "eye.slash")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(repository.description)
                    Spacer(minLength: 8)
                    Button(role: .destructive) {
                        store.ignoredRepositories.remove(repository)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Stop ignoring \(repository.description)")
                    .accessibilityLabel("Stop ignoring \(repository.description)")
                }
            }
            Menu("Ignore a Repository") {
                ForEach(Dictionary(grouping: addable, by: \.owner).sorted { $0.key < $1.key }, id: \.key) { owner, repositories in
                    Section(owner) {
                        ForEach(repositories, id: \.self) { repository in
                            Button(repository.name) { store.ignoredRepositories.insert(repository) }
                        }
                    }
                }
            }
            .disabled(addable.isEmpty)
            .fixedSize()
        } header: {
            Text("Ignored Repositories")
        } footer: {
            Text("Their pull requests and issues leave the sidebar, every list, and ⌘K. A link still opens them.")
                .foregroundStyle(.secondary)
        }
    }
}
