import Intents
import UIKit
import UserNotifications

/// Puts the thumbnail of the product where a notification normally has the app icon.
/// iOS then shows the app icon small in its corner, as it does for messages from people.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let content = request.content
        guard let url = Self.imageURL(content.userInfo) else { return contentHandler(content) }
        // iOS gives up after 30 seconds.
        let session = URLSession(configuration: .ephemeral)
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        // Both are only used once more, when the download ends.
        nonisolated(unsafe) let original = content
        nonisolated(unsafe) let deliver = contentHandler
        session.dataTask(with: request) { data, response, _ in
            let isImage = (response as? HTTPURLResponse)?.statusCode == 200
            deliver(data.flatMap { isImage ? Self.add($0, to: original) : nil } ?? original)
        }.resume()
        session.finishTasksAndInvalidate()
    }

    /// The addon sends a path that works for a day without a login, so the login never has to be used in the background.
    private static func imageURL(_ userInfo: [AnyHashable: Any]) -> URL? {
        guard let path = userInfo["image"] as? String, path.hasPrefix("/api/addons/ayon_mobile_review/"),
              let server = Keychain.server.flatMap(URL.init) else { return nil }
        return server.appending(path: path)
    }

    private static func add(_ data: Data, to content: UNNotificationContent) -> UNNotificationContent? {
        guard let image = square(data) else { return nil }
        // Only messages can have a picture of their own, so the title becomes the name of the sender.
        let sender = INPerson(
            personHandle: INPersonHandle(value: content.title, type: .unknown), nameComponents: nil,
            displayName: content.title, image: INImage(imageData: image), contactIdentifier: nil, customIdentifier: nil)
        let intent = INSendMessageIntent(
            recipients: nil, outgoingMessageType: .outgoingMessageText, content: content.body, speakableGroupName: nil,
            conversationIdentifier: content.threadIdentifier, serviceName: nil, sender: sender, attachments: nil)
        return try? content.updating(from: intent)
    }

    /// The middle of the thumbnail, because iOS shows it as a circle.
    private static func square(_ data: Data) -> Data? {
        guard let image = UIImage(data: data), image.size.width > 1, image.size.height > 1 else { return nil }
        let side: CGFloat = 192
        let scale = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            image.draw(in: CGRect(
                x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
    }
}
