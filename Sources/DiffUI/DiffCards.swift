#if os(iOS)
import MarkdownUI
import SwiftUI
import UIKit

/// The review cards of the iOS diff that have a view. A card has a web view for each comment, and a web view
/// loads its page each time it is created. So a card keeps its view after its row scrolls off the
/// screen, until the row is more than one screen height away.
@MainActor
final class DiffCards {
    /// The values that the cards read from the SwiftUI environment, such as the action that opens a link. A
    /// hosting controller in a cell doesn't inherit them.
    var environment = EnvironmentValues()
    let scroll = CardScroll()
    private let webViews = MarkdownWebViewPool()
    private var controllers: [RowID: UIHostingController<AnyView>] = [:]

    /// Shows a card in a cell. Reuses the card's view when it has one.
    func show(_ card: ReviewCardView, of row: RowID, in cell: CardCell, under parent: UIViewController?) {
        // Until the layout has the card's measured height, the row can be taller or shorter than the card. With
        // the zero minimum, a card that is too tall extends past the bottom of its row only.
        let root = AnyView(card.frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .environment(\.markdownWebViewPool, webViews)
            .environment(\.openURL, environment.openURL).environment(\.signImageURL, environment.signImageURL))
        let controller: UIHostingController<AnyView>
        if let shown = controllers[row] {
            controller = shown
            controller.rootView = root
        } else {
            controller = UIHostingController(rootView: root)
            // The tab bar's safe area would move the content of a card at the bottom of the screen.
            controller.safeAreaRegions = []
            controller.view.backgroundColor = .clear
            controllers[row] = controller
            parent?.addChild(controller)
        }
        cell.show(controller.view)
        if controller.parent != nil { controller.didMove(toParent: controller.parent) }
    }

    /// Releases the views of the cards for which `isFar` returns true.
    func release(where isFar: (RowID) -> Bool) {
        for (row, controller) in controllers where isFar(row) {
            controller.willMove(toParent: nil)
            controller.view.removeFromSuperview()
            controller.removeFromParent()
            controllers[row] = nil
        }
    }

    func releaseAll() { release { _ in true } }
}

/// A cell that shows the view of a review card.
final class CardCell: UICollectionViewCell {
    private weak var card: UIView?

    func show(_ view: UIView) {
        guard view.superview !== contentView else { return }
        // Another cell may show the old card's view by now.
        if card?.superview === contentView { card?.removeFromSuperview() }
        card = view
        contentView.addSubview(view)
        contentView.clipsToBounds = true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let card, card.superview === contentView { card.frame = contentView.bounds }
    }
}
#endif
