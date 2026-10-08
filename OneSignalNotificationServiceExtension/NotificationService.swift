import UserNotifications
import OneSignalFramework

class NotificationService: UNNotificationServiceExtension {

    var contentHandler: ((UNNotificationContent) -> Void)?
    var receivedRequest: UNNotificationRequest!
    var bestAttemptContent: UNMutableNotificationContent?

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        self.receivedRequest = request
        self.contentHandler = contentHandler
        self.bestAttemptContent = (request.content.mutableCopy() as? UNMutableNotificationContent)

        guard let bestAttemptContent else {
            contentHandler(request.content)
            return
        }

        // Push APNs directs Bus Connect (trafic, retards…) : ne pas passer par OneSignal,
        // sinon le NSE peut retarder / avaler la bannière. OneSignal = payload `custom` / `os_data`.
        if !Self.isOneSignalPayload(request.content.userInfo) {
            contentHandler(bestAttemptContent)
            return
        }

        OneSignal.didReceiveNotificationExtensionRequest(
            self.receivedRequest,
            with: bestAttemptContent,
            withContentHandler: self.contentHandler
        )
    }

    override func serviceExtensionTimeWillExpire() {
        if let contentHandler, let bestAttemptContent {
            if Self.isOneSignalPayload(receivedRequest.content.userInfo) {
                OneSignal.serviceExtensionTimeWillExpireRequest(
                    self.receivedRequest,
                    with: self.bestAttemptContent
                )
            }
            contentHandler(bestAttemptContent)
        }
    }

    private static func isOneSignalPayload(_ userInfo: [AnyHashable: Any]) -> Bool {
        if userInfo["os_data"] != nil { return true }
        if userInfo["custom"] != nil { return true }
        if userInfo["onesignal_data"] != nil { return true }
        return false
    }
}
