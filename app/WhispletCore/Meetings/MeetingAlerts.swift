import UserNotifications

/// Tells the person that a recording ended without them, even when Whisplet is behind other apps.
/// Neither call is given anything about the meeting, so an alert can't show its title or content.
protocol MeetingAlerting: AnyObject {
    /// Called once a recording is running. Refusing changes nothing about recording.
    func askPermission()
    func recordingStopped()
}

final class MeetingAlerts: NSObject, MeetingAlerting, UNUserNotificationCenterDelegate {
    func askPermission() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func recordingStopped() {
        let content = UNMutableNotificationContent()
        content.title = "Meeting recording stopped"
        content.body = "The audio so far is saved. Open Whisplet to see why."
        content.sound = .default
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Without this, the system stays silent while Whisplet is in front, whatever page it shows.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
