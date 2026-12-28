import GitHubKit
import Testing
@testable import MobileShell

@Suite struct TabPageTests {
    private let app = RepositoryRef(owner: "octo", name: "app")
    private var key: ItemKey { ItemKey(repository: app, number: 12) }

    private func path(in repositories: [RepositoryRef] = [], open: ItemKey?, showsFiles: Bool = false, isWide: Bool) -> [TabPage] {
        TabPage.path(repositories: repositories, open: open, showsFiles: showsFiles, isWide: isWide)
    }

    @Test func aNarrowScreenPushesTheItemThenItsFiles() {
        #expect(path(open: nil, isWide: false) == [])
        #expect(path(in: [app], open: key, isWide: false) == [.repository(app), .item(key)])
        #expect(path(in: [app], open: key, showsFiles: true, isWide: false) == [.repository(app), .item(key), .files(key)])
    }

    @Test func theListPanePushesTheItemOnlyWhileItsFilesShow() {
        #expect(path(in: [app], open: key, isWide: true) == [.repository(app)])
        #expect(path(in: [app], open: key, showsFiles: true, isWide: true) == [.repository(app), .item(key)])
    }

    @Test func goingBackOnANarrowScreenClosesThePoppedPage() {
        let files = path(in: [app], open: key, showsFiles: true, isWide: false)
        #expect(TabPage.closed(from: files, to: files.dropLast(), isWide: false) == .files)
        #expect(TabPage.closed(from: files, to: [.repository(app)], isWide: false) == .item)
        #expect(TabPage.closed(from: files, to: [], isWide: false) == .item)
    }

    @Test func goingBackInTheListPaneClosesOnlyTheFiles() {
        let files = path(in: [app], open: key, showsFiles: true, isWide: true)
        #expect(TabPage.closed(from: files, to: [.repository(app)], isWide: true) == .files)
        #expect(TabPage.closed(from: [.repository(app)], to: [], isWide: true) == nil)
    }

    @Test func closedReturnsNilWhenTheUserPushesARepository() {
        #expect(TabPage.closed(from: [], to: [.repository(app)], isWide: false) == nil)
    }
}
