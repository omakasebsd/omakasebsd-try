import AppKit

/// One of the Mac's displays as AppKit places it, in its global point
/// coordinates, with the Y axis pointing up. The main display is the one
/// with the menu bar, AppKit's first. `topInset` is the camera strip full
/// screen stays out of, which the guest's output then does not cover.
struct HostDisplay: Equatable {
    let frame: CGRect
    let isBuiltin: Bool
    let isMain: Bool
    let topInset: CGFloat
    /// Device pixels per point.
    let scale: Int
    /// The part a window may use, without the menu bar and the Dock.
    let visibleSize: CGSize

    init(
        frame: CGRect, isBuiltin: Bool, isMain: Bool = false, topInset: CGFloat = 0,
        scale: Int = 1, visibleSize: CGSize? = nil
    ) {
        self.frame = frame
        self.isBuiltin = isBuiltin
        self.isMain = isMain
        self.topInset = topInset
        self.scale = max(1, scale)
        self.visibleSize = visibleSize ?? frame.size
    }

    /// The part of the display the guest's output covers.
    var area: CGRect {
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(0, frame.height - topInset))
    }
}

/// The Mac's displays, for the size of the guest's display modes.
enum HostDisplayLayout {
    static let maximumDisplays = 4

    /// The main display first, then the others left to right and top to
    /// bottom. Mirrored displays arrive as one.
    static func chosen(_ displays: [HostDisplay]) -> [HostDisplay] {
        let usable = displays.filter { $0.area.width > 0 && $0.area.height > 0 }
        let main = usable.first(where: \.isMain).map { [$0] } ?? []
        let others = usable.filter { !main.contains($0) }
            .sorted { ($0.area.minX, -$0.area.maxY) < ($1.area.minX, -$1.area.maxY) }
        return Array((main + others).prefix(maximumDisplays))
    }

    /// One line per chosen display, the main display first:
    /// "WIDTHxHEIGHT@SCALE VISIBLE_WIDTHxVISIBLE_HEIGHT", the full-screen area
    /// in points, device pixels per point, and the area a window may use in
    /// points. The launcher sizes the guest's display from them. "" without a
    /// display.
    static func points(_ displays: [HostDisplay]) -> String {
        chosen(displays)
            .map {
                "\(Int($0.area.width.rounded()))x\(Int($0.area.height.rounded()))@\($0.scale) "
                    + "\(Int($0.visibleSize.width.rounded()))x\(Int($0.visibleSize.height.rounded()))"
            }
            .joined(separator: "\n")
    }

    @MainActor
    static func detectPoints() -> String {
        _ = NSApplication.shared
        return points(hostDisplays())
    }

    /// Full screen on the built-in panel stays below the camera strip, so its
    /// output is that much shorter.
    @MainActor
    private static func hostDisplays() -> [HostDisplay] {
        NSScreen.screens.enumerated().map { index, screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let builtin = number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 } ?? false
            let inset = builtin ? max(0, screen.safeAreaInsets.top) : 0
            return HostDisplay(
                frame: screen.frame, isBuiltin: builtin, isMain: index == 0, topInset: inset,
                scale: Int(screen.backingScaleFactor.rounded()), visibleSize: screen.visibleFrame.size
            )
        }
    }
}
