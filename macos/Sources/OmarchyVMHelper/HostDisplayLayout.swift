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

    init(frame: CGRect, isBuiltin: Bool, isMain: Bool = false, topInset: CGFloat = 0) {
        self.frame = frame
        self.isBuiltin = isBuiltin
        self.isMain = isMain
        self.topInset = topInset
    }

    /// The part of the display the guest's output covers.
    var area: CGRect {
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(0, frame.height - topInset))
    }
}

/// The Mac's displays, for the size of the guest's first display mode.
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

    /// The first display's size in pixels ("3024x1964"), for the guest's
    /// first mode: the firmware sets the console's mode once at boot, so the
    /// size has to be there before full screen reports it. "" without a
    /// display.
    static func pixels(_ displays: [HostDisplay], scales: [CGFloat]) -> String {
        guard let first = chosen(displays).first, let index = displays.firstIndex(of: first),
              index < scales.count else {
            return ""
        }
        let scale = max(scales[index], 1)
        return "\(Int((first.area.width * scale).rounded()))x\(Int((first.area.height * scale).rounded()))"
    }

    @MainActor
    static func detectPixels() -> String {
        _ = NSApplication.shared
        return pixels(hostDisplays(), scales: NSScreen.screens.map(\.backingScaleFactor))
    }

    /// Full screen on the built-in panel stays below the camera strip, so its
    /// output is that much shorter.
    @MainActor
    private static func hostDisplays() -> [HostDisplay] {
        NSScreen.screens.enumerated().map { index, screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let builtin = number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 } ?? false
            let inset = builtin ? max(0, screen.safeAreaInsets.top) : 0
            return HostDisplay(frame: screen.frame, isBuiltin: builtin, isMain: index == 0, topInset: inset)
        }
    }
}
