#if os(iOS)
import SwiftUI

/// The layout of a pull request's or an issue's row on iOS. The title and the details are on the
/// left, and the status icon is on the right with the item's age under it. Details that don't fit
/// on one line wrap onto the next.
///
/// At an accessibility text size, the icon and the age move under the title, before the details.
/// Beside the title, they would leave too little width for one word in the list pane.
public struct ItemRow<Icon: View, Details: View>: View {
    private let title: String
    private let updatedAt: Date
    private let icon: Icon
    private let details: Details
    /// The minimum width of the right column. Every row uses it, so the icons line up from row to row.
    @ScaledMetric(relativeTo: .caption) private var statusWidth = Theme.rowStatusWidth
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(title: String, updatedAt: Date, @ViewBuilder icon: () -> Icon, @ViewBuilder details: () -> Details) {
        self.title = title
        self.updatedAt = updatedAt
        self.icon = icon()
        self.details = details()
    }

    public var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                text {
                    HStack(spacing: Theme.rowMetaSpacing) { status }
                    details
                }
            } else {
                HStack(alignment: .top, spacing: Theme.rowStatusSpacing) {
                    text { details }
                    Spacer(minLength: 0)
                    VStack(spacing: Theme.rowDetailSpacing) { status }
                        .fixedSize()
                        .frame(minWidth: statusWidth)
                }
            }
        }
        .padding(.vertical, Theme.rowVerticalPadding)
    }

    /// Stacks the title above `lines`.
    private func text(@ViewBuilder lines: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.rowDetailSpacing) {
            Text(title)
                .font(Theme.Fonts.rowTitle.weight(.semibold))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            FlowLayout(spacing: Theme.rowMetaSpacing) { lines() }
                .font(Theme.Fonts.rowMeta)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var status: some View {
        icon.font(Theme.Fonts.rowStatus)
        RelativeTime(updatedAt).font(Theme.Fonts.rowMeta).foregroundStyle(.secondary)
    }
}
#endif
