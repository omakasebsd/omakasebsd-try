import Foundation

/// The app a person sees running the VM. The launcher names the guest's
/// window, its Dock entry and its menus after it.
enum ProductName {
    static let environmentKey = "OMAKASEBSD_PRODUCT_NAME"
    /// The guest window's Dock icon.
    static let iconEnvironmentKey = "OMAKASEBSD_PRODUCT_ICON"
    static let defaultName = "Try OmakaseBSD"

    static var current: String {
        ProcessInfo.processInfo.environment[environmentKey].flatMap(validated) ?? defaultName
    }

    static func validated(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard (1...64).contains(trimmed.count), name.utf8.count <= 255, trimmed == name,
              name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return name
    }
}

/// The version the launcher shows, from the bundle's Info.plist.
enum AppVersion {
    static var label: String { label(info: Bundle.main.infoDictionary ?? [:]) }

    static func label(info: [String: Any]) -> String {
        let shortVersion = info["CFBundleShortVersionString"] as? String
        let describe = info["TryOmakaseBSDBuildDescribe"] as? String
        if let shortVersion, let describe, describe == "omakasebsd-v\(shortVersion)" {
            return "Version \(shortVersion)"
        }
        let parts = [shortVersion, describe.map { "(\($0))" }].compactMap { $0 }
        return (["Development build"] + (parts.isEmpty ? [] : [parts.joined(separator: " ")]))
            .joined(separator: " · ")
    }
}
