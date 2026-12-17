import CoreGraphics
import Testing
@testable import StryvCore

struct BlockedPageCoverTests {
    // Zen in compact mode, as Accessibility reports it: a 1512×949 window, the page inset
    // by 8 points, and the sidebar parked off the left edge until you hover there.
    let window = CGRect(x: 0, y: 33, width: 1512, height: 949)
    let page = CGRect(x: 8, y: 41, width: 1496, height: 933)

    @Test func keepsTheMainCoverStillDuringTheCompactSlide() throws {
        let hiddenSidebar = CGRect(x: -242, y: 37, width: 247, height: 941)
        let slidingSidebar = CGRect(x: -80, y: 37, width: 247, height: 941)
        let openSidebar = CGRect(x: 4, y: 37, width: 247, height: 941)
        let layout = try #require(BlockedPageCover.compactSidebar(page: page, window: window, chrome: hiddenSidebar))
        #expect(BlockedPageCover.compactSidebar(page: page, window: window, chrome: slidingSidebar) == layout)
        #expect(BlockedPageCover.compactSidebar(page: page, window: window, chrome: openSidebar) == layout)
        #expect(layout.main.union(layout.strip) == page)
        #expect(layout.main.minX >= openSidebar.maxX)
        #expect(layout.revealEdge.minX == window.minX)
        #expect(layout.revealEdge.contains(CGPoint(x: 2, y: 500)))
    }

    @Test func reservesTheMirroredCompactSidebar() throws {
        let hiddenSidebar = CGRect(x: 1507, y: 37, width: 247, height: 941)
        let openSidebar = CGRect(x: 1261, y: 37, width: 247, height: 941)
        let layout = try #require(BlockedPageCover.compactSidebar(page: page, window: window, chrome: hiddenSidebar))
        #expect(BlockedPageCover.compactSidebar(page: page, window: window, chrome: openSidebar) == layout)
        #expect(layout.main.union(layout.strip) == page)
        #expect(layout.main.maxX <= openSidebar.minX)
        #expect(layout.revealEdge.maxX == window.maxX)
        #expect(layout.revealEdge.contains(CGPoint(x: 1510, y: 500)))
    }

    @Test func aRegularSidebarAndTopToolbarDoNotReserveACompactStrip() {
        let normalSidebar = CGRect(x: 4, y: 37, width: 247, height: 941)
        let narrowerPage = CGRect(x: 255, y: 41, width: 1249, height: 933)
        #expect(BlockedPageCover.compactSidebar(page: narrowerPage, window: window, chrome: normalSidebar) == nil)

        let toolbar = CGRect(x: 0, y: 33, width: 1512, height: 45)
        #expect(BlockedPageCover.compactSidebar(page: page, window: window, chrome: toolbar) == nil)
    }

    @Test func leavesTheSidebarUsableWhenItSlidesOverThePage() {
        let leftSidebar = CGRect(x: 8, y: 37, width: 247, height: 941)
        #expect(BlockedPageCover.area(page: page, window: window, chrome: leftSidebar)
            == CGRect(x: 255, y: 41, width: 1249, height: 933))

        let rightSidebar = CGRect(x: 1257, y: 37, width: 247, height: 941)
        #expect(BlockedPageCover.area(page: page, window: window, chrome: rightSidebar)
            == CGRect(x: 8, y: 41, width: 1249, height: 933))
    }

    @Test func aToolbarAboveThePageChangesNothingAndOneOverItIsLeftClear() {
        let chromeWindow = CGRect(x: 0, y: 33, width: 1512, height: 944)
        let chromePage = CGRect(x: 0, y: 120, width: 1512, height: 857)
        let toolbar = CGRect(x: 0, y: 73, width: 1512, height: 46)
        #expect(BlockedPageCover.area(page: chromePage, window: chromeWindow, chrome: toolbar) == chromePage)

        let floatingToolbar = CGRect(x: 0, y: 110, width: 1512, height: 50)
        #expect(BlockedPageCover.area(page: chromePage, window: chromeWindow, chrome: floatingToolbar)
            == CGRect(x: 0, y: 160, width: 1512, height: 817))
    }

    @Test func fallsBackToBelowTheToolbarAndSkipsSlivers() {
        #expect(BlockedPageCover.area(page: nil, window: window, chrome: nil)
            == CGRect(x: 0, y: 121, width: 1512, height: 861))
        // Zen's sidebar beside the page, with no page area exposed: the sidebar stays clear.
        let sidebar = CGRect(x: 0, y: 33, width: 250, height: 949)
        #expect(BlockedPageCover.area(page: nil, window: window, chrome: sidebar)
            == CGRect(x: 250, y: 121, width: 1262, height: 861))
        #expect(BlockedPageCover.area(page: CGRect(x: 0, y: 40, width: 100, height: 900), window: window, chrome: nil) == nil)
    }
}
