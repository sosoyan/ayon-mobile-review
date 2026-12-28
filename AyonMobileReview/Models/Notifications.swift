import OSLog
import UIKit
import UserNotifications

/// Registers this iPhone with the Ayon Mobile Review server addon, and opens what a tapped notification is about.
@Observable
final class Notifications: NSObject {
    static let shared = Notifications()

    nonisolated struct Link: Equatable, Sendable {
        let project: String
        /// Missing when the notification covers several products or versions.
        let product: String?
        /// Set when the notification is about a new version of the product.
        let version: String?

        init?(_ userInfo: [AnyHashable: Any]) {
            guard let project = userInfo["project"] as? String else { return nil }
            self.project = project
            product = userInfo["product"] as? String
            version = userInfo["version"] as? String
        }
    }

    /// The tapped notification, until the app has opened it.
    var link: Link?
    /// Goes up when a notification arrives while the app is open.
    fileprivate(set) var arrivals = 0

    @ObservationIgnored private var client: AyonClient?
    @ObservationIgnored private var addonVersion: String?
    @ObservationIgnored private var deviceToken: String?
    fileprivate static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Ayon", category: "notifications")

    /// Asks for permission only when the server can send notifications.
    func start(_ client: AyonClient) async {
        do {
            guard let version = try await client.notificationAddonVersion() else { return }
            self.client = client
            addonVersion = version
            guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else { return }
            UIApplication.shared.registerForRemoteNotifications()
        } catch {
            Self.log.error("Could not set up notifications: \(error)")
        }
    }

    /// iOS may hand out a new token at any launch, so it is always sent again.
    fileprivate func register(_ token: String) {
        deviceToken = token
        guard let client, let addonVersion else { return }
        Task {
            do {
                try await client.addDevice(token, environment: Self.environment, addonVersion: addonVersion)
            } catch {
                Self.log.error("Could not register for notifications: \(error)")
            }
        }
    }

    /// Call before logging out, because it needs the login.
    func stop(_ client: AyonClient) async {
        guard client === self.client, let deviceToken, let addonVersion else { return }
        self.client = nil
        try? await client.removeDevice(deviceToken, addonVersion: addonVersion)
    }

    /// Apps installed from Xcode get their notifications from Apple's development servers.
    private static let environment: String = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url)
        else {
            #if targetEnvironment(simulator)
            return "development"
            #else
            return "production"
            #endif
        }
        let profile = String(decoding: data, as: UTF8.self)
        let isDevelopment = profile.contains(/<key>aps-environment<\/key>\s*<string>development<\/string>/)
        return isDevelopment ? "development" : "production"
    }()
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Notifications.shared.register(deviceToken.map { String(format: "%02x", $0) }.joined())
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Notifications.log.error("No device token: \(error)")
    }

    // iOS calls these on the main thread and needs the answer there too. The async variants answer from
    // another thread, which crashes the app when a notification is tapped.

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        Notifications.shared.arrivals += 1
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Notifications.shared.link = Notifications.Link(response.notification.request.content.userInfo)
        completionHandler()
    }
}
