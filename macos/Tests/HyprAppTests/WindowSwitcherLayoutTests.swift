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
            for shelfRows in [0, 1, 3, 12] {
                let cards = SwitcherLayout.cards(rows: rows, shelfRows: shelfRows, aspect: screen.width / screen.height, screen: screen)
                let margins = SwitcherLayout.screenMargin + SwitcherLayout.padding * 2
                for row in rows { #expect(cards.rowWidth(row) <= screen.width - margins) }
                let height = CGFloat(rows.count) * cards.height + CGFloat(rows.count - 1) * SwitcherLayout.gap
                #expect(height + SwitcherLayout.chromeHeight <= screen.height - SwitcherLayout.screenMargin + 0.01)
            }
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
        func rect(_ frame: CGRect, _ stowed: SwitcherSnapshot.Stowed?) -> CGRect {
            let window = SwitcherSnapshot.Window(ref: HyprPlatform.WindowRef(pid: 1, windowID: 1), app: "A", title: "",
                                                 frame: frame, stowed: stowed)
            return SwitcherLayout.tileRect(window, shelfRows: 2, shelfRow: 30, in: size)
        }
        let tiled = rect(CGRect(x: 0, y: 0, width: 1, height: 1), nil)
        let first = rect(CGRect(x: 0, y: 1, width: 0.25, height: 0.2), .hidden)
        let below = rect(CGRect(x: 0, y: 1.2, width: 0.25, height: 0.2), .minimized)
        #expect(tiled.maxY <= first.minY && first.maxY <= below.minY && below.maxY <= size.height)
    }

    @Test func stowedWindowsMakeCardsTallerNotWider() {
        func desktop(showing: Int, stowed: Int) -> SwitcherSnapshot.Desktop {
            let windows = (0..<showing + stowed).map { i in
                SwitcherSnapshot.Window(ref: HyprPlatform.WindowRef(pid: 1, windowID: CGWindowID(i)), app: "A", title: "",
                                        frame: CGRect(x: 0, y: i < showing ? 0 : 1, width: 1, height: 0.2),
                                        stowed: i < showing ? nil : .minimized)
            }
            return SwitcherSnapshot.Desktop(id: 1, number: 1, aspect: 1.6, windows: windows)
        }
        let counts = [(0, 0), (0, 4), (1, 0), (1, 9), (3, 2)].map {
            SwitcherLayout.windowsForWidth(desktop(showing: $0.0, stowed: $0.1))
        }
        #expect(counts == [0, 1, 1, 1, 3])
        let heights = [0, 1, 2].map {
            SwitcherLayout.cards(rows: [[1, 1]], shelfRows: $0, aspect: 1.6, screen: CGSize(width: 1440, height: 900)).height
        }
        #expect(abs(heights[1] - heights[0] - SwitcherLayout.shelfRow) < 0.01 && abs(heights[2] - heights[1] - SwitcherLayout.shelfRow) < 0.01)
    }

    @Test func tilesStayInsideTheViewport() {
        let size = CGSize(width: 200, height: 120)
        let tile = SwitcherLayout.tileRect(CGRect(x: 0.99, y: 0.99, width: 0.01, height: 0.01), in: size)
        #expect(tile.size == SwitcherLayout.minTile)
        #expect(tile.maxX <= size.width && tile.maxY <= size.height)
    }
}
