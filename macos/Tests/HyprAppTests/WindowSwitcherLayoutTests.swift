import CoreGraphics
import Testing
@testable import HyprApp

struct WindowSwitcherLayoutTests {
    @Test(arguments: [1, 2, 6, 7, 8, 11, 16, 24])
    func cardsFitOnTheScreen(desktops: Int) {
        for screen in [CGSize(width: 1024, height: 640), CGSize(width: 1440, height: 900), CGSize(width: 1080, height: 1920)] {
            let aspect = screen.width / screen.height
            let width = SwitcherLayout.cardWidth(desktops: desktops, aspect: aspect, screen: screen)
            let margins = SwitcherLayout.screenMargin + SwitcherLayout.padding * 2
            #expect(SwitcherLayout.rowsWidth(desktops: desktops, cardWidth: width) <= screen.width - margins)
            #expect(width <= 330)
            let rows: CGFloat = desktops > 6 ? 2 : 1
            let height = rows * SwitcherLayout.cardHeight(width: width, aspect: aspect) + (rows - 1) * SwitcherLayout.gap
            #expect(height + SwitcherLayout.chromeHeight <= screen.height - SwitcherLayout.screenMargin)
        }
    }

    @Test func tilesStayInsideTheViewport() {
        let size = CGSize(width: 200, height: 120)
        let tile = SwitcherLayout.tileRect(CGRect(x: 0.99, y: 0.99, width: 0.01, height: 0.01), in: size)
        #expect(tile.size == SwitcherLayout.minTile)
        #expect(tile.maxX <= size.width && tile.maxY <= size.height)
    }
}
