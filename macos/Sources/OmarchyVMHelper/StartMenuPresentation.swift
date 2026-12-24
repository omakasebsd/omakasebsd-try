import Foundation

enum StartMenuPermissionAction: Equatable {
    case request
    case openSettings
}

struct StartMenuPermissionPresentation: Equatable {
    let detail: String
    let isGranted: Bool
    let actionTitle: String?
    let action: StartMenuPermissionAction?
}

struct StartMenuMemoryPresentation: Equatable {
    let detail: String
    /// The MiB value behind each popup entry, in display order.
    let choicesMiB: [Int]
    let choiceTitles: [String]
    let selectedIndex: Int
    /// False when this Mac's RAM fits only the default, so the popup renders
    /// disabled rather than offering a single-item "choice".
    let isAdjustable: Bool
}

struct StartMenuUSBDevicePresentation: Equatable {
    let detail: String
    let compactDetailLines: [String]?
    let isGranted: Bool
    let toggleActionTitle: String?
    /// False while the environment owns the choice, so the buttons that would
    /// change it render disabled rather than quietly doing nothing.
    let actionsEnabled: Bool
}

struct StartMenuPortForwardingPresentation: Equatable {
    let detail: String
    let compactDetailLines: [String]?
    let isGranted: Bool
    let grantedStatusLabel: String
}

/// Pure presentation rules for the start menu. Keeping user-visible state out
/// of AppKit makes the important behavior testable without relying on window
/// positions, font metrics, run-loop timing, or the current display size.
enum StartMenuPresentation {
    static func resources(_ resources: VMResources) -> String {
        "\(resources.cpuCount) processor cores · \(resources.memoryGiB) GiB memory"
            + (resources.diskGiB.map { " · \($0) GiB disk" } ?? "")
    }

    static func usbDevice(
        state: USBDeviceMenuState
    ) -> StartMenuUSBDevicePresentation {
        if let override = state.environmentOverride {
            return StartMenuUSBDevicePresentation(
                detail: "Set by \(USBPassthroughPolicy.environmentKey): \(override)",
                compactDetailLines: [
                    "Set by \(USBPassthroughPolicy.environmentKey)",
                    override,
                ],
                isGranted: true,
                toggleActionTitle: nil,
                actionsEnabled: false
            )
        }
        guard let device = state.device else {
            return StartMenuUSBDevicePresentation(
                detail: "Optional. Pass one connected Mac USB device to OmakaseBSD. macOS keeps most devices for itself.",
                compactDetailLines: nil,
                isGranted: false,
                toggleActionTitle: nil,
                actionsEnabled: true
            )
        }
        let detail: String
        let compactDetailLines: [String]
        if !state.isEnabled {
            detail = "Mac device: \(device.displayName). In OmakaseBSD: Off."
            compactDetailLines = [
                "Mac device: \(device.displayName)",
                "In OmakaseBSD: Off",
            ]
        } else if state.hasUnsafeLocation {
            detail = "OmakaseBSD cannot safely select the USB port for \(device.displayName). Connect it to another port and choose it again. OmakaseBSD will start without it."
            compactDetailLines = [
                "Cannot safely select this USB port",
                "Connect to another port and choose again",
            ]
        } else if state.isConnected {
            detail = "Mac device: \(device.displayName). It appears in OmakaseBSD, but macOS keeps its data."
            compactDetailLines = [
                "Mac device: \(device.displayName)",
                "Appears in OmakaseBSD; macOS keeps its data",
            ]
        } else {
            detail = "\(device.displayName) is not plugged in at the selected USB port. Reconnect it there or choose it again. OmakaseBSD will start without it."
            compactDetailLines = [
                "Not connected at the selected USB port",
                "OmakaseBSD will start without it",
            ]
        }
        return StartMenuUSBDevicePresentation(
            detail: detail,
            compactDetailLines: compactDetailLines,
            isGranted: state.isEnabled && state.isConnected && !state.hasUnsafeLocation,
            toggleActionTitle: state.isEnabled ? "Turn Off" : "Turn On",
            actionsEnabled: true
        )
    }

    static func portForwarding(
        mappings: [PortForwardMapping]
    ) -> StartMenuPortForwardingPresentation {
        if mappings.isEmpty {
            return StartMenuPortForwardingPresentation(
                detail: "Optional. Reach services running in OmakaseBSD at localhost on this Mac.",
                compactDetailLines: nil,
                isGranted: false,
                grantedStatusLabel: "●  0 Ports"
            )
        }
        if mappings.count == 1, let mapping = mappings.first {
            return StartMenuPortForwardingPresentation(
                detail: "localhost:\(mapping.hostPort) → "
                    + "OmakaseBSD:\(mapping.guestPort) · \(mapping.protocol.displayName)",
                compactDetailLines: [
                    "Mac: localhost:\(mapping.hostPort)",
                    "OmakaseBSD: port \(mapping.guestPort) · \(mapping.protocol.displayName)",
                ],
                isGranted: true,
                grantedStatusLabel: "●  1 Port"
            )
        }
        return StartMenuPortForwardingPresentation(
            detail: "\(mappings.count) localhost mappings. Available only on this Mac.",
            compactDetailLines: [
                "\(mappings.count) localhost mappings",
                "Available only on this Mac",
            ],
            isGranted: true,
            grantedStatusLabel: "●  \(mappings.count) Ports"
        )
    }

    static func memory(
        preferredMiB: Int,
        hostMemoryMiB: Int
    ) -> StartMenuMemoryPresentation {
        let choices = MemoryPolicy.allowedChoicesMiB(hostMemoryMiB: hostMemoryMiB)
        let selected = MemoryPolicy.resolvedMemoryMiB(
            preferredMiB: preferredMiB,
            hostMemoryMiB: hostMemoryMiB
        )
        let titles = choices.map { choice in
            MemoryPolicy.choiceTitle(memoryMiB: choice, hostMemoryMiB: hostMemoryMiB)
        }
        let isAdjustable = choices.count > 1
        return StartMenuMemoryPresentation(
            detail: isAdjustable
                ? "Higher allocations may affect macOS performance. Applies on the next launch."
                : "This Mac’s memory fits the \(MemoryPolicy.displayLabel(memoryMiB: MemoryPolicy.defaultMemoryMiB)) default.",
            choicesMiB: choices,
            choiceTitles: titles,
            selectedIndex: choices.firstIndex(of: selected) ?? 0,
            isAdjustable: isAdjustable
        )
    }

    static func immersiveDetail(isEnabled: Bool) -> String {
        isEnabled
            ? "OmakaseBSD opens Full Screen with the Mac menu bar and Dock hidden. To leave, rest the pointer at the top edge."
            : "OmakaseBSD opens in a window with the Mac menu bar and Dock available."
    }

    static func clipboardSharingDetail(isEnabled: Bool) -> String {
        isEnabled
            ? "Text you copy on the Mac can be pasted in OmakaseBSD, and the other way round."
            : "The Mac and OmakaseBSD keep separate clipboards."
    }

    static func keyboardRouting(_ preferences: KeyboardRoutingPreferences) -> String {
        let rows: [(String, KeyRoute)] = [
            ("Brightness", preferences.brightness),
            ("Mission Control", preferences.missionControl),
            ("Spotlight", preferences.spotlight),
            ("Dictation", preferences.dictation),
            ("Do Not Disturb", preferences.doNotDisturb),
            ("Media", preferences.media),
        ]
        let shortcuts = preferences.shortcuts.count
        let macOS = rows.filter { $0.1 == .macOS }.map(\.0)
            + (shortcuts == 0 ? [] : ["\(shortcuts) \(shortcuts == 1 ? "shortcut" : "shortcuts")"])
        let omarchy = rows.filter { $0.1 == .omarchy }.map(\.0)
        let staysWithMacOS = "\(macOS.joined(separator: ", ")) \(macOS.count == 1 && shortcuts < 2 ? "stays" : "stay") with macOS"
        let goesToOmarchy = "\(omarchy.joined(separator: ", ")) \(omarchy.count == 1 ? "goes" : "go") to OmakaseBSD"
        switch (macOS.isEmpty, omarchy.isEmpty) {
        case (false, true): return staysWithMacOS + "."
        case (true, false): return goesToOmarchy + "."
        default: return "\(staysWithMacOS) · \(goesToOmarchy)."
        }
    }
}
