import CoreGraphics
import Foundation
import Testing
@testable import MacroMaker

/// Pure logic for playing a recorded macro into a browser tab: the screen→viewport
/// conversion and the CDP key-name tables.
@Suite struct PlayIntoTabTests {

    @Test func convertsAScreenPointIntoViewportCoordinates() {
        // Recorded at screen (250, 400); the tab's content starts at (50, 100), dpr 1.
        let point = PlayIntoTab.viewportPoint(screenX: 250, screenY: 400,
                                              originX: 50, originY: 100,
                                              dpr: 1, width: 1000, height: 800)
        #expect(point?.x == 200)
        #expect(point?.y == 300)
    }

    @Test func appliesTheDevicePixelRatio() {
        // On a 2× display a point 200 screen px from the origin is 100 CSS px in the page.
        let point = PlayIntoTab.viewportPoint(screenX: 250, screenY: 400,
                                              originX: 50, originY: 100,
                                              dpr: 2, width: 1000, height: 800)
        #expect(point?.x == 100)
        #expect(point?.y == 150)
    }

    @Test func refusesAPointOutsideThePage() {
        #expect(PlayIntoTab.viewportPoint(screenX: 10, screenY: 400, originX: 50, originY: 100,
                                         dpr: 1, width: 1000, height: 800) == nil)
        #expect(PlayIntoTab.viewportPoint(screenX: 250, screenY: 40, originX: 50, originY: 100,
                                         dpr: 1, width: 1000, height: 800) == nil)
    }

    @Test func namesCommonKeysForCDP() {
        #expect(PlayIntoTab.name(for: 36) == "Enter")
        #expect(PlayIntoTab.name(for: 49) == " ")
        #expect(PlayIntoTab.name(for: 53) == "Escape")
        #expect(PlayIntoTab.code(for: 36) == "Enter")
    }

    @Test func namesLetterAndDigitKeys() {
        // CGKeyCode 0 is A, 18 is 1 on every layout this app supports.
        #expect(PlayIntoTab.name(for: 0) == "a")
        #expect(PlayIntoTab.code(for: 0) == "KeyA")
        #expect(PlayIntoTab.name(for: 18) == "1")
        #expect(PlayIntoTab.code(for: 18) == "Digit1")
    }

    @Test func aTabTargetHasItsOwnBundleID() {
        // A tab target must NOT look like an app target, or app window anchors would shift
        // its clicks by the window's movement.
        let tab = PlayIntoTab(tabID: 7, server: BrowserBridgeServer())
        #expect(tab.bundleID.hasPrefix("tab:"))
        #expect(tab.bundleID.contains("7"))
    }
}
