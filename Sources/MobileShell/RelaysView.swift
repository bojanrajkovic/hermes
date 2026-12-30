#if os(iOS)
import HermesUI
import StateKit
import SwiftUI

/// The sheet that lists the relay tenants. The first section has the tenants that this device uses,
/// with each tenant's state. The Available section has the other tenants that the user's accounts publish.
struct RelaysView: View {
    let model: RelaysModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let memberships = model.relays.memberships
        let available = model.relays.available

        NavigationStack {
            List {
                if !memberships.isEmpty {
                    Section {
                        ForEach(memberships) { row($0) }
                    } footer: {
                        Text("A relay tells Hermes about changes on GitHub within seconds.")
                    }
                }
                if !available.isEmpty {
                    Section("Available") {
                        ForEach(available) { row($0) }
                    }
                }
            }
            .overlay {
                if memberships.isEmpty, available.isEmpty {
                    ContentUnavailableView(
                        "No Relays", systemImage: "dot.radiowaves.left.and.right",
                        description: Text("A relay tells Hermes about changes on GitHub within seconds. To join one, open the link that its owner sent you.")
                    )
                }
            }
            .navigationTitle("Relays")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func row(_ membership: RelayMembership) -> some View {
        let status = model.status(of: membership)
        return row(title: model.relays.title(of: membership), host: membership.tenant.host) {
            if status.needsAttention {
                // In a list, a `Label` would indent the text and the row's separator.
                Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(status.text)").foregroundStyle(.red)
            } else {
                Text(status.text).foregroundStyle(.secondary)
            }
        } buttons: {
            if status.needsAttention {
                Button("Sign In") { model.relays.signIn(membership) }
            }
            Button("Remove", role: .destructive) { model.remove(membership) }
        }
    }

    private func row(_ published: PublishedRelay) -> some View {
        let refusal = model.relays.refusal(of: published.tenant)
        return row(title: published.account, host: published.tenant.host) {
            if let refusal { Text(refusal).foregroundStyle(.secondary) }
        } buttons: {
            if refusal == nil {
                Button("Join") { model.join(published.tenant, organization: published.organization) }
            }
        }
    }

    private func row(
        title: String, host: String, @ViewBuilder status: () -> some View, @ViewBuilder buttons: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.rowGlyphSpacing) {
            VStack(alignment: .leading, spacing: Theme.rowDetailSpacing) {
                Text(title).font(Theme.Fonts.paneHeading)
                Text(host).foregroundStyle(.secondary)
                status()
            }
            .font(Theme.Fonts.rowSummary)
            HStack { buttons() }
                // With a list's default style, a tap anywhere in the row would press every button in it.
                .buttonStyle(.bordered)
        }
        .padding(.vertical, Theme.rowVerticalPadding)
    }
}

/// Asks whether to join the tenant in `RelaysModel.offer`. After the user answers, it asks about the next one.
struct RelayOfferAlert: ViewModifier {
    let model: RelaysModel
    /// Whether a sheet is open. An alert can't open over it, so the question waits until the sheet closes.
    let isCovered: Bool
    @State private var shown: RelayOffer?
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .alert(shown?.title ?? "", isPresented: $isShown, presenting: shown) { offer in
                Button("Join") { model.answer(offer, join: true) }
                Button("Not Now", role: .cancel) { model.answer(offer, join: false) }
            } message: { offer in
                Text("The relay at \(offer.tenant.host) tells Hermes about changes on GitHub within seconds. You'll sign in with GitHub to join it.")
            }
            .task(id: next) { await showNext() }
    }

    /// The question to show next. It's nil while a sheet or another question is on screen. A join link can arrive while
    /// the user reads a question, and if the new question replaced the old one, the user could join the wrong tenant.
    private var next: RelayOffer? { isCovered || isShown ? nil : model.offer }

    /// Waits for the previous alert or sheet to close, and then shows the next question. If `isShown` becomes true while
    /// an alert or sheet is closing, iOS doesn't show the new alert, and `isShown` stays true.
    private func showNext() async {
        guard let next else { return }
        repeat {
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
        } while isPresenting
        shown = next
        isShown = true
    }

    /// Whether an alert or a sheet is on screen, including one that is closing.
    private var isPresenting: Bool {
        UIApplication.shared.connectedScenes.contains {
            ($0 as? UIWindowScene)?.keyWindow?.rootViewController?.presentedViewController != nil
        }
    }
}
#endif
