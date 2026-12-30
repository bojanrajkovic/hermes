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
            // SwiftUI shows a second alert only after it draws the view with `isShown` set to false. The task delays the next question until then.
            .onChange(of: next, initial: true) { Task { showNext() } }
            .onChange(of: isShown) { Task { showNext() } }
    }

    private var next: RelayOffer? { isCovered ? nil : model.offer }

    /// Shows the next question, unless one is on screen. A join link can arrive while the user reads a question. If the
    /// question changed then, the user could join the wrong tenant.
    private func showNext() {
        guard !isShown, let next else { return }
        shown = next
        isShown = true
    }
}
#endif
