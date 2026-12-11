import UserNotifications
import FirebaseMessaging

/// Rich pushes on iPhone (M8): downloads the picture FCM sends in `fcm_options.image` (product pushes, campaigns)
/// and attaches it to the notification. The API sets `mutable-content: 1` on every push so this extension runs.
/// Setup (once, on a Mac): see docs/CONFIGURATION.md → "Rich push on iPhone".
class NotificationService: UNNotificationServiceExtension {
  private var contentHandler: ((UNNotificationContent) -> Void)?
  private var bestAttempt: UNMutableNotificationContent?

  override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    self.contentHandler = contentHandler
    bestAttempt = request.content.mutableCopy() as? UNMutableNotificationContent
    guard let content = bestAttempt else { return contentHandler(request.content) }
    Messaging.serviceExtension().populateNotificationContent(content, withContentHandler: contentHandler)
  }

  override func serviceExtensionTimeWillExpire() {
    // Out of time (slow network): show the text without the picture rather than nothing.
    if let handler = contentHandler, let content = bestAttempt { handler(content) }
  }
}
