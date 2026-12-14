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

    @Test("the first display's pixels come from its points and backing scale, the main display first")
    func pixels() {
        let external = external(x: 1512, y: 0)
        #expect(HostDisplayLayout.pixels([external, panel], scales: [1, 2]) == "3024x1964")
        #expect(HostDisplayLayout.pixels([external], scales: [1]) == "2560x1440")
        #expect(HostDisplayLayout.pixels([external, panel], scales: [1, 2]) == "3024x1964")
        #expect(HostDisplayLayout.pixels([panel], scales: [0]) == "1512x982")
        #expect(HostDisplayLayout.pixels([], scales: []) == "")
        #expect(HostDisplayLayout.pixels([panel], scales: []) == "")
    }

    @Test("the live size is WIDTHxHEIGHT, or nothing without a display")
    @MainActor
    func detected() {
        let detected = HostDisplayLayout.detectPixels()
        #expect(detected.isEmpty || detected.range(of: "^[0-9]{1,5}x[0-9]{1,5}$", options: .regularExpression) != nil)
    }
}
