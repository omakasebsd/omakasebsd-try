import AppKit
import SwiftUI

/// The app icon (macos/OmakaseBSDIcon.svg, bundled as TryOmakaseBSD.icns),
/// the placeholder pufferfish from the OmakaseBSD website.
enum AppIconImage {
    @MainActor static let image: NSImage = {
        if let url = Bundle.main.url(forResource: "TryOmakaseBSD", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSApplication.shared.applicationIconImage ?? NSImage()
    }()
}

/// The app icon tile.
struct AppIconTile: View {
    var size: CGFloat

    var body: some View {
        Image(nsImage: AppIconImage.image)
            .resizable()
            .interpolation(.none)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.18), radius: size / 24, y: size / 48)
    }
}

/// A System Settings–style icon: a white glyph on a small colored tile.
struct SettingIcon: View {
    enum Glyph {
        case symbol(String)
        case appIcon
    }

    let glyph: Glyph
    let color: Color

    init(_ symbol: String, _ color: Color) {
        glyph = .symbol(symbol)
        self.color = color
    }

    private init(glyph: Glyph, color: Color) {
        self.glyph = glyph
        self.color = color
    }

    static let appIcon = SettingIcon(glyph: .appIcon, color: .black)

    @Environment(\.settingIconSize) private var size

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
            .fill(color.gradient)
            .overlay {
                switch glyph {
                case .symbol(let name):
                    Image(systemName: name)
                        .font(.system(size: size * 0.5, weight: .semibold))
                        .foregroundStyle(.white)
                case .appIcon:
                    Image(nsImage: AppIconImage.image)
                        .resizable()
                        .interpolation(.none)
                }
            }
            .frame(width: size, height: size)
    }
}

extension EnvironmentValues {
    @Entry var settingIconSize: CGFloat = 26
}

/// One settings row: icon, title with an optional badge, secondary detail
/// lines, and trailing controls.
struct SettingRow<Trailing: View>: View {
    let icon: SettingIcon
    let title: String
    var badge: String?
    var detail: [String]
    var warning: String?
    var trailing: Trailing

    init(
        icon: SettingIcon,
        title: String,
        badge: String? = nil,
        detail: [String],
        warning: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.icon = icon
        self.title = title
        self.badge = badge
        self.detail = detail
        self.warning = warning
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                    if let badge { Badge(text: badge) }
                }
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                        .labelStyle(CompactLabelStyle())
                }
                ForEach(detail, id: \.self) { line in
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            HStack(spacing: 8) { trailing }
                .fixedSize()
        }
        .padding(.vertical, 2)
    }
}

struct Badge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(.quaternary))
    }
}

/// A trailing status such as "Allowed" or "Up to Date".
struct StatusLabel: View {
    let text: String
    let symbol: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).foregroundStyle(.secondary)
        }
    }
}

struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// Secondary text under a grouped section, aligned with the rows above it.
struct SectionNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
