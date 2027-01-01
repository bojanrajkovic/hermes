#if os(iOS)
import MarkdownUI
import SwiftUI
import UIKit

/// Stores the views of the review cards near the screen. A card has a web view for each comment, and a new
/// web view has to load its page and render the comment. So `DiffCards` creates a card's view before the card
/// scrolls into view, and keeps the view until the card is far from the screen.
@MainActor
final class DiffCards {
    /// The values that the cards read from the SwiftUI environment, such as the action that opens a link. A
    /// hosting controller in a cell doesn't inherit them.
    var environment = EnvironmentValues()
    let scroll = CardScroll()
    private let webViews = MarkdownWebViewPool()
    private var controllers: [RowID: UIHostingController<AnyView>] = [:]
    /// Contains each prepared card's view until a cell shows it. WebKit draws a page only when the web view is
    /// in the window and isn't hidden, so the holder is in the window and transparent.
    let holder: UIView = {
        let view = UIView()
        view.alpha = 0
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }()

    func hasView(of row: RowID) -> Bool { controllers[row] != nil }

    /// Creates a card's view at the width of its row and adds the view to `holder`, so the comments can render
    /// before the card is on the screen.
    func prepare(_ card: ReviewCardView, of row: RowID, height: CGFloat, under parent: UIViewController?) {
        let controller = controller(showing: card, of: row, under: parent)
        controller.view.frame = CGRect(x: 0, y: 0, width: card.place.rowWidth, height: height)
        holder.addSubview(controller.view)
        if controller.parent != nil { controller.didMove(toParent: controller.parent) }
    }

    /// Shows a card in a cell. Reuses the card's view when it has one.
    func show(_ card: ReviewCardView, of row: RowID, in cell: CardCell, under parent: UIViewController?) {
        let controller = controller(showing: card, of: row, under: parent)
        cell.show(controller.view)
        if controller.parent != nil { controller.didMove(toParent: controller.parent) }
    }

    /// Updates the content of the card's controller and returns the controller. Creates the controller if it
    /// doesn't exist yet.
    private func controller(showing card: ReviewCardView, of row: RowID, under parent: UIViewController?) -> UIHostingController<AnyView> {
        // Until the layout has the card's measured height, the row can be taller or shorter than the card. With
        // the zero minimum, a card that is too tall extends past only the bottom of its row.
        let root = AnyView(card.frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .environment(\.markdownWebViewPool, webViews)
            .environment(\.openURL, environment.openURL).environment(\.signImageURL, environment.signImageURL))
        if let controller = controllers[row] {
            controller.rootView = root
            return controller
        }
        let controller = UIHostingController(rootView: root)
        // The tab bar's safe area would move the content of a card at the bottom of the screen.
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
        controllers[row] = controller
        parent?.addChild(controller)
        return controller
    }

    /// Releases the views that are still in the holder. Call it when the rows' width or text size changes,
    /// because those views still use the old width or text size.
    func releasePrepared() { release { controllers[$0]?.view.superview === holder } }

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
