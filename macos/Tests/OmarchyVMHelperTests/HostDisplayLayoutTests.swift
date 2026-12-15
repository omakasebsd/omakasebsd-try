import Foundation
import Testing
@testable import OmarchyVMHelper

@Suite("Host display layout")
struct HostDisplayLayoutTests {
    // A 14-inch MacBook Pro panel, the main display, and a 27-inch display,
    // in points. AppKit puts the main display at the origin with Y pointing up.
    private let panel = HostDisplay(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), isBuiltin: true, isMain: true)

    private func external(x: CGFloat, y: CGFloat, main: Bool = false) -> HostDisplay {
        HostDisplay(frame: CGRect(x: x, y: y, width: 2560, height: 1440), isBuiltin: false, isMain: main)
    }

    @Test("every display's points, the main display first, then left to right")
    func points() {
        let external = external(x: 1512, y: 0)
        #expect(HostDisplayLayout.points([external, panel]) == "1512x982@1 1512x982\n2560x1440@1 2560x1440")
        #expect(HostDisplayLayout.points([external]) == "2560x1440@1 2560x1440")
        let notched = HostDisplay(
            frame: panel.frame, isBuiltin: true, isMain: true, topInset: 38,
            scale: 2, visibleSize: CGSize(width: 1512, height: 905)
        )
        #expect(HostDisplayLayout.points([notched]) == "1512x944@2 1512x905")
        #expect(HostDisplayLayout.points([]) == "")
    }

    @Test("the live sizes are WIDTHxHEIGHT lines, or nothing without a display")
    @MainActor
    func detected() {
        let detected = HostDisplayLayout.detectPoints()
        #expect(detected.isEmpty || detected.range(
            of: "^[0-9]{1,5}x[0-9]{1,5}@[1-9] [0-9]{1,5}x[0-9]{1,5}(\n[0-9]{1,5}x[0-9]{1,5}@[1-9] [0-9]{1,5}x[0-9]{1,5}){0,3}$", options: .regularExpression) != nil)
    }
}
