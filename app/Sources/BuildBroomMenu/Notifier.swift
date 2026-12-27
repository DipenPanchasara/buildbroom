import Foundation
import UserNotifications

/// `BuildBroom --notify "title" "message"`: the scripts send notifications through the app, so they carry its icon.
/// Exit 0 when macOS accepted it. Anything else makes the script send it the plain way.
enum Notifier {
    static func send(title: String, message: String) -> Never {
        // Never hold up a cleanup: give up if macOS has not answered, for example while it asks for permission.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { exit(2) }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { exit(1) }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = message
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in exit(error == nil ? 0 : 1) }
        }
        dispatchMain()
    }
}
