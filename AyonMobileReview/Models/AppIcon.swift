import UIKit

/// An icon for the Home Screen. The build makes them from the pictures in the Logo folder.
nonisolated struct AppIcon: Identifiable, Equatable {
    /// The name iOS knows the icon by, or nothing for the one the app starts with.
    let name: String?
    let title: String

    var id: String { name ?? "AppIcon" }
    var preview: String { "Preview-" + id }

    /// The example is only a second icon when the app was built with an own one.
    static func choices(alternates: some Collection<String>) -> [AppIcon] {
        alternates.contains("ExampleIcon")
            ? [AppIcon(name: nil, title: "Yours"), AppIcon(name: "ExampleIcon", title: "Example")]
            : [AppIcon(name: nil, title: "Example")]
    }

    static let all: [AppIcon] = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        return choices(alternates: (icons?["CFBundleAlternateIcons"] as? [String: Any] ?? [:]).keys)
    }()

    /// The one on the Home Screen. An icon that this build no longer has counts as the first.
    @MainActor static var current: AppIcon {
        all.first { $0.name == UIApplication.shared.alternateIconName } ?? all[0]
    }
}
