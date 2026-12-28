#if os(iOS)
import DiffKit
import HermesUI
import SwiftUI

/// The row above a hunk of the iOS diff, and the row after the last hunk. It shows the
/// function heading from the hunk's `@@` line, or the `@@` range when the heading is empty.
///
/// When lines are hidden at the row, the row says how many, and a tap on the row shows all of
/// them. When more than 20 lines are hidden, the row also has buttons at its trailing edge
/// that show 20 lines from either end.
struct HunkRow: View {
    let header: HunkHeader
    let metrics: DiffMetrics
    /// Shows hidden lines at the row.
    let expand: (Expansion) -> Void

    /// The width and the height of a button's touch area. A fingertip needs more room than a line of the code font has.
    private static let buttonSize: CGFloat = 44

    /// Returns the row's height, which the collection view's layout needs before it builds the
    /// row. A row is as tall without buttons as with them, so the rows below it stay in place
    /// when the file's hidden lines load.
    static func height(metrics: DiffMetrics) -> CGFloat {
        max(metrics.lineHeight + 2 * DiffMetrics.headerPaddingVertical, buttonSize)
    }

    var body: some View {
        let expanders = header.expanders
        HStack(spacing: 0) {
            if let all = expanders.last {
                // The button covers the heading too, so the touch area is most of the row.
                Button {
                    expand(all.amount)
                } label: {
                    HStack(spacing: DiffMetrics.gutterPadding) {
                        Text(verbatim: "Show \(header.hiddenLabel)")
                            .font(Theme.Fonts.badge.weight(.semibold))
                            .padding(.horizontal, Theme.badgePaddingHorizontal)
                            .padding(.vertical, Theme.badgePaddingVertical * 2)
                            .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: Theme.badgeCornerRadius))
                            // The heading truncates before the count does.
                            .layoutPriority(1)
                        heading
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DiffMetrics.gutterPadding)
                    .frame(height: Self.buttonSize)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(all.title)
                ForEach(expanders.dropLast(), id: \.self) { expander in
                    Button(expander.title, systemImage: expander.symbol) { expand(expander.amount) }
                        .labelStyle(.iconOnly)
                        .font(.callout)
                        .frame(width: Self.buttonSize, height: Self.buttonSize)
                        .contentShape(Rectangle())
                }
            } else {
                heading
                    .padding(.horizontal, DiffMetrics.gutterPadding)
                Spacer(minLength: 0)
            }
        }
        .lineLimit(1)
        .buttonStyle(.borderless)
        .frame(height: Self.height(metrics: metrics))
        .background(Color.accentColor.opacity(0.08))
    }

    private var heading: some View {
        Text(verbatim: header.heading.isEmpty ? header.range : header.heading)
            .font(metrics.font)
            // Inside the button, the hierarchical style would be a shade of the tint.
            .foregroundStyle(Color.secondary)
            .truncationMode(.tail)
    }
}
#endif
