#if os(iOS)
import GitHubKit
import HermesUI
import SwiftUI

/// The header of a pull request's or an issue's page. It shows the title and number, then the
/// repository, the author, and the time of the last update, and then `badges`. Text and badges
/// that don't fit on one line wrap onto the next.
struct ItemHeader<Badges: View>: View {
    let key: ItemKey
    let title: String
    let author: User?
    let updatedAt: Date
    @ViewBuilder let badges: Badges

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.rowGlyphSpacing) {
            Text("\(Text(title)) \(Text(verbatim: "#\(key.number)").foregroundStyle(.secondary))")
                .font(Theme.Fonts.detailTitle)
                .textSelection(.enabled)

            // Each dot is part of the text before it, so a new line never starts with a dot.
            FlowLayout(spacing: Theme.rowMetaSpacing) {
                Text(verbatim: "\(key.repository) ·")
                HStack(spacing: Theme.rowMetaSpacing) {
                    AvatarView(url: author?.avatarURL)
                    Text(verbatim: "\(author?.login ?? "ghost") ·")
                }
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text("updated \(updatedAt.formatted(.relative(presentation: .named, unitsStyle: .narrow)))")
                }
            }
            .font(Theme.Fonts.pageMeta)
            .foregroundStyle(.secondary)

            FlowLayout(spacing: Theme.rowMetaSpacing) { badges }
        }
    }
}
#endif
