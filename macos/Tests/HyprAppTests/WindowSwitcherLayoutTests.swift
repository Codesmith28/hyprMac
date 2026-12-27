import CoreGraphics
import HyprKit
import HyprPlatform
import Testing
@testable import HyprApp

struct WindowSwitcherLayoutTests {
    private let screens = [CGSize(width: 1024, height: 640), CGSize(width: 1440, height: 900), CGSize(width: 1080, height: 1920)]

    /// Window counts per row.
    @Test(arguments: [[[0]], [[3]], [[1, 6]], [[0, 1, 2, 3, 4, 12]], [[9, 9, 9, 9, 9, 9]], [[1, 1, 1, 8], [0, 0, 0]],
                      [[2, 2, 2, 2, 2, 2, 2, 2], [9, 9, 9, 9, 9, 9, 9, 9]]] as [[[Int]]])
    func cardsFitOnTheScreen(rows: [[Int]]) {
        for screen in screens {
            let cards = SwitcherLayout.cards(rows: rows, aspect: screen.width / screen.height, screen: screen)
            let margins = SwitcherLayout.screenMargin + SwitcherLayout.padding * 2
            for row in rows { #expect(cards.rowWidth(row) <= screen.width - margins) }
            let height = CGFloat(rows.count) * cards.height + CGFloat(rows.count - 1) * SwitcherLayout.gap
            #expect(height + SwitcherLayout.chromeHeight <= screen.height - SwitcherLayout.screenMargin + 0.01)
        }
    }

    @Test func moreWindowsMakeAWiderCard() {
        for screen in screens {
            let cards = SwitcherLayout.cards(rows: [[0, 1, 2, 3, 4, 6]], aspect: 1.6, screen: screen)
            let widths = [0, 1, 2, 3, 4, 6].map { cards.width(windows: $0) }
            #expect(zip(widths, widths.dropFirst()).allSatisfy { $0 < $1 })
        }
    }

    @Test func thePanelGrowsAndShrinksWithTheOpenWindows() {
        let screen = CGSize(width: 1440, height: 900)
        func cards(_ row: [Int]) -> (width: CGFloat, height: CGFloat, empty: CGFloat) {
            let c = SwitcherLayout.cards(rows: [row], aspect: 1.6, screen: screen)
            return (c.rowWidth(row), c.height, c.width(windows: 0))
        }
        let few = cards([0, 1, 1]), more = cards([0, 1, 4])
        #expect(few.width < more.width && few.height < more.height)
        #expect(few.empty == more.empty) // the other Desktops keep their width
    }

    @Test func stowedWindowsSitBelowTheMiniature() {
        let size = CGSize(width: 200, height: 120)
        func window(_ frame: CGRect, _ stowed: SwitcherSnapshot.Stowed?) -> SwitcherSnapshot.Window {
            SwitcherSnapshot.Window(ref: HyprPlatform.WindowRef(pid: 1, windowID: 1), app: "A", title: "", frame: frame, stowed: stowed)
        }
        let tiled = SwitcherLayout.tileRect(window(CGRect(x: 0, y: 0, width: 1, height: 1), nil), hasShelf: true, in: size)
        let shelved = SwitcherLayout.tileRect(window(CGRect(x: 0, y: 1, width: 0.25, height: 0.2), .hidden), hasShelf: true, in: size)
        #expect(tiled.maxY <= shelved.minY && shelved.maxY <= size.height)
    }

    @Test func tilesStayInsideTheViewport() {
        let size = CGSize(width: 200, height: 120)
        let tile = SwitcherLayout.tileRect(CGRect(x: 0.99, y: 0.99, width: 0.01, height: 0.01), in: size)
        #expect(tile.size == SwitcherLayout.minTile)
        #expect(tile.maxX <= size.width && tile.maxY <= size.height)
    }
}
