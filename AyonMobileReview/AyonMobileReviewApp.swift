import SwiftUI

@main
struct AyonMobileReviewApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var session = Session()
    @State private var appearance = Appearance()

    init() {
        AudioFocus.prepare()
        AyonClient.deleteTemporaryFiles()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let connection = session.connection {
                    BrowserView(connection: connection)
                        .id(ObjectIdentifier(connection))
                } else {
                    LoginView()
                }
            }
            .background { WindowTint(color: appearance.accent) }
            .environment(session)
            .environment(appearance)
            .preferredColorScheme(.dark)
        }
    }
}
