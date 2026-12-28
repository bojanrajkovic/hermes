import Testing
@testable import MobileShell

@Suite struct ListPaneTests {
    @Test(arguments: [true, false], [nil, true, false])
    func thePaneShowsWhileNothingIsOpen(isPortrait: Bool, userHidIt: Bool?) {
        #expect(!ListPane.isHidden(isPortrait: isPortrait, hasOpenItem: false, userHidIt: userHidIt))
    }

    @Test func anOpenItemHidesThePaneOnlyInPortrait() {
        #expect(ListPane.isHidden(isPortrait: true, hasOpenItem: true, userHidIt: nil))
        #expect(!ListPane.isHidden(isPortrait: false, hasOpenItem: true, userHidIt: nil))
    }

    @Test(arguments: [true, false], [true, false])
    func theUsersChoiceOverridesTheWindowShapeWhileAnItemIsOpen(isPortrait: Bool, userHidIt: Bool) {
        #expect(ListPane.isHidden(isPortrait: isPortrait, hasOpenItem: true, userHidIt: userHidIt) == userHidIt)
    }
}
