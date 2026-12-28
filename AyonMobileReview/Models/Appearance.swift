import ImageIO
import SwiftUI

/// The logo and the accent color someone chose for the app. They stay on the phone, also after logout.
@Observable
final class Appearance {
    /// The green of the app. The asset catalog has the same one, for the time before the app has started.
    nonisolated static let green = 0x59CCB8
    nonisolated static let choices = [green, 0x5CADFF, 0x8085FF, 0xC280FF, 0xFF78A8, 0xFF6E66, 0xFF9E42, 0xFAD44D]

    /// A picture for the login page and the side menu.
    enum Logo: String {
        /// From someone's photos or files.
        case picked
        /// The app was built with these two, the first only if there is a logo.png in the Logo folder.
        case own, example

        var title: String {
            switch self {
            case .picked: "Picked"
            case .own: "Yours"
            case .example: "Example"
            }
        }
    }

    private var picked: UIImage?
    private var choice: Logo?
    /// As red, green and blue in hexadecimal.
    private(set) var accent: Int

    var accentColor: Color { Color(uiColor: Self.uiColor(accent)) }

    init() {
        accent = UserDefaults.standard.object(forKey: "accentColor") as? Int ?? Self.green
        picked = (try? Data(contentsOf: Self.logoFile)).flatMap(UIImage.init)
        choice = UserDefaults.standard.string(forKey: "logo").flatMap(Logo.init)
    }

    var logos: [Logo] { [.picked, .own, .example].filter { image($0) != nil } }

    /// The chosen one, or else the first there is.
    var logo: Logo { choice.flatMap { logos.contains($0) ? $0 : nil } ?? logos.first ?? .example }

    func image(_ logo: Logo) -> UIImage? {
        switch logo {
        case .picked: picked
        case .own: UIImage(named: "OwnLogo")
        case .example: UIImage(named: "ExampleLogo")
        }
    }

    func choose(_ logo: Logo) {
        choice = logo
        UserDefaults.standard.set(logo.rawValue, forKey: "logo")
    }

    func setAccent(_ color: Int) {
        accent = Self.readable(color)
        UserDefaults.standard.set(accent, forKey: "accentColor")
    }

    func setLogo(_ data: Data) async throws {
        let png = try await Self.shrink(data)
        try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try png.write(to: Self.logoFile, options: .atomic)
        picked = UIImage(data: png)
        choose(.picked)
    }

    func removePickedLogo() {
        try? FileManager.default.removeItem(at: Self.logoFile)
        picked = nil
    }

    // MARK: Helpers

    private static let logoFile = URL.applicationSupportDirectory.appending(path: "logo.png")

    private struct UnreadableImage: LocalizedError {
        var errorDescription: String? { "The app cannot read this image. Choose a PNG or JPEG." }
    }

    /// Makes a PNG, which keeps transparent parts, that is not larger than the app ever shows it.
    @concurrent
    nonisolated private static func shrink(_ data: Data) async throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 900,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let png = UIImage(cgImage: image).pngData()
        else { throw UnreadableImage() }
        return png
    }

    /// Makes dark colors brighter and then mixes them with white, because the app is black.
    nonisolated static func readable(_ color: Int) -> Int {
        var parts = [16, 8, 0].map { Double(color >> $0 & 255) / 255 }
        while brightness(parts) < 0.5 {
            let strongest = parts.max() ?? 0
            parts = strongest > 0 && strongest < 1
                ? parts.map { $0 * min(1.05, 1 / strongest) } : parts.map { $0 + (1 - $0) * 0.05 }
        }
        return parts.reduce(0) { $0 << 8 | Int(($1 * 255).rounded()) }
    }

    nonisolated static func brightness(_ parts: [Double]) -> Double {
        zip(parts, [0.299, 0.587, 0.114]).reduce(0) { $0 + $1.0 * $1.1 }
    }

    nonisolated static func uiColor(_ color: Int) -> UIColor {
        UIColor(
            red: Double(color >> 16 & 255) / 255, green: Double(color >> 8 & 255) / 255, blue: Double(color & 255) / 255, alpha: 1)
    }

    /// The color someone picked, limited to what fits into two digits for each part.
    static func hex(_ color: Color) -> Int {
        let color = color.resolve(in: EnvironmentValues())
        return [color.red, color.green, color.blue].reduce(0) { $0 << 8 | Int((min(max($1, 0), 1) * 255).rounded()) }
    }
}

/// Gives the whole window the accent color, with its sheets, alerts and menus. `tint` would also color buttons that are white.
struct WindowTint: UIViewRepresentable {
    let color: Int

    final class TintView: UIView {
        var color = UIColor.clear { didSet { window?.tintColor = color } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.tintColor = color
        }
    }

    func makeUIView(context: Context) -> TintView {
        let view = TintView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: TintView, context: Context) { view.color = Appearance.uiColor(color) }
}
