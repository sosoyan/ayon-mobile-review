import CoreText
import CryptoKit
import SwiftUI

/// An authenticated image that fills its frame, with a placeholder until it is there.
struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    let maxPixels: Int
    /// Whether all of the image shows, on black.
    var fits = false
    @ViewBuilder let placeholder: Placeholder

    @Environment(Connection.self) private var connection
    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        let image = url.flatMap { url in
            connection.images.cached(url, maxPixels: maxPixels) ?? (loaded?.url == url ? loaded?.image : nil)
        }
        ZStack {
            if fits { Color.black } else { Color(.quaternaryLabel) }
            if let image, fits {
                Image(uiImage: image).resizable().scaledToFit()
            } else if let image {
                Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.clipped()
            } else {
                placeholder
            }
        }
        .task(id: url) {
            guard image == nil, let url,
                  let result = try? await connection.images.image(url, maxPixels: maxPixels) else { return }
            loaded = (url, result)
        }
    }
}

/// The status of a version, and a menu to change it.
struct VersionStatusMenu: View {
    let store: ProjectStore
    let status: String
    let select: (String) -> Void

    var body: some View {
        Menu {
            Picker("Status", selection: Binding { status } set: { if $0 != status { select($0) } }) {
                ForEach(store.versionStatuses, id: \.name) { status in
                    Label { Text(status.name) } icon: { Image(uiImage: .dot(status.color)) }.tag(status.name)
                }
            }
        } label: {
            HStack(spacing: 4) {
                StatusLabel(name: status, color: store.color(ofStatus: status))
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .glass()
            .contentShape(.capsule)
        }
        .disabled(store.versionStatuses.isEmpty)
        .accessibilityLabel(status)
    }
}

struct StatusLabel: View {
    let name: String
    let color: String?

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(Color(hex: color) ?? .secondary).frame(width: 6, height: 6)
            Text(name).font(.caption2)
        }
    }
}

/// A version with the color of its status, at the end of a line.
struct VersionLabel: View {
    let name: String
    let color: String?

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Color(hex: color) ?? .secondary).frame(width: 8, height: 8)
            Text(name).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
        }
    }
}

/// One of the icons the web app uses, by its name in AYON.
struct MaterialSymbol: View {
    let name: String
    var size: CGFloat = 17

    private static let font = "MaterialSymbolsOutlined-Regular"
    private static var known: [String: Bool] = [:]

    var body: some View {
        // The font turns the name into the icon.
        Text(verbatim: Self.exists(name) ? name : "folder")
            .font(.custom(Self.font, fixedSize: size))
            .fixedSize()
            .accessibilityHidden(true)
    }

    /// Names that the font does not have would show up as text.
    static func exists(_ name: String) -> Bool {
        if let result = known[name] { return result }
        let text = NSAttributedString(string: name, attributes: [.font: UIFont(name: font, size: 20) as Any])
        let result = CTLineGetGlyphCount(CTLineCreateWithAttributedString(text)) == 1
        known[name] = result
        return result
    }
}

/// The picture of a user, or their initials like in the web app.
struct Avatar: View {
    let user: String
    let fullName: String?
    var size: CGFloat = 26

    @Environment(Connection.self) private var connection

    var body: some View {
        // The server draws initials as an SVG, which iOS cannot load, so they stay.
        RemoteImage(url: connection.client.avatarURL(user: user), maxPixels: 140) {
            ZStack {
                Self.color(user: user, fullName: fullName)
                Text(Self.initials(user: user, fullName: fullName))
                    .font(.system(size: size * 0.4, weight: .medium))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }

    static func initials(user: String, fullName: String?) -> String {
        let words = (fullName.nonEmpty ?? user.replacing(/[_.-]/, with: " ")).split(separator: " ")
        return String(words.prefix(2).compactMap(\.first)).uppercased()
    }

    /// The same color for a user as in the web app.
    static func color(user: String, fullName: String?) -> Color {
        let hue = Double(hue(user: user, fullName: fullName)) / 360
        // Saturation 0.25 and lightness 0.38, as brightness.
        return Color(hue: hue, saturation: 0.4, brightness: 0.475)
    }

    static func hue(user: String, fullName: String?) -> Int {
        Int(Array(SHA256.hash(data: Data((user + (fullName ?? "")).utf8)))[0]) * 360 / 256
    }
}

struct LoadFailure: View {
    let message: String
    let retry: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Could Not Load", systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") { Task { await retry() } }
        }
    }
}

extension UIImage {
    /// A status color for menus, which would otherwise draw every symbol in the same color.
    static func dot(_ hex: String?) -> UIImage {
        let color = Color(hex: hex).map(UIColor.init) ?? .secondaryLabel
        return UIImage(systemName: "circle.fill")?.withTintColor(color, renderingMode: .alwaysOriginal) ?? UIImage()
    }
}

extension Color {
    init?(hex: String?) {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        self.init(
            red: Double(value >> 16 & 0xFF) / 255,
            green: Double(value >> 8 & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

enum Symbols {
    static func product(_ type: String) -> String {
        switch type.lowercased() {
        case "render", "prerender", "image", "online": "photo.on.rectangle"
        case "plate": "film"
        case "review": "play.rectangle"
        case "model", "usd": "cube"
        case "rig": "figure.stand"
        case "look", "texture": "paintpalette"
        case "animation", "pointcache", "vdbcache": "wind"
        case "camera": "video"
        case "audio": "speaker.wave.2"
        case "workfile": "doc"
        default: "shippingbox"
        }
    }
}

extension Bundle {
    /// Like "Version 0.3.0 (4)", with the build number at the end.
    var appVersion: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (\(build))"
    }
}
