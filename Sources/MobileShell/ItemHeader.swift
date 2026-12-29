#if os(iOS)
import GitHubKit
import HermesUI
import SwiftUI

/// The header of a pull request's or an issue's page. It shows the title and number, then the
/// repository, the author, and the time of the last update, and then `badges`, which wrap onto
/// as many rows as they need.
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

            HStack(spacing: Theme.rowMetaSpacing) {
                Text(key.repository.description).truncationMode(.middle)
                Text(verbatim: "·")
                AvatarView(url: author?.avatarURL)
                Text(author?.login ?? "ghost")
                Text(verbatim: "·")
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text("updated \(updatedAt.formatted(.relative(presentation: .named, unitsStyle: .narrow)))")
                }
                .layoutPriority(1)
            }
            .lineLimit(1)
            .font(Theme.Fonts.pageMeta)
            .foregroundStyle(.secondary)

            FlowLayout(spacing: Theme.rowMetaSpacing) { badges }
        }
    }
}
#endif
