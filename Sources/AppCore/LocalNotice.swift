import UserNotifications

/// macOS notifications this app posts about itself: the permission, the request,
/// and the payload keys `AppDelegate` reads when one is opened.
enum LocalNotice {
    enum Key {
        /// Account to open (UUID string).
        static let account = "account"
        /// The notice named a risk, so opening it may lead to a backup account.
        static let risk = "risk"
        static let test = "warningTest"
        static let globalReset = "globalReset"
    }

    /// Asks once; later calls return the standing answer.
    static func authorize() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    static func request(
        _ id: String,
        title: String = "Dash Island",
        body: String,
        sound: Bool = false,
        info: [String: Any]
    ) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = info
        if sound { content.sound = .default }
        return UNNotificationRequest(identifier: id, content: content, trigger: nil)
    }
}
