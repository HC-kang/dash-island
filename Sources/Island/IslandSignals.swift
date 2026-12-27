import SwiftUI

/// On/off states the island's windows tell each other, such as "a dialog is open".
extension Notification {
    var isOn: Bool { (object as? Bool) ?? false }
}

extension NotificationCenter {
    func post(_ name: Notification.Name, _ on: Bool) { post(name: name, object: on) }
}

extension View {
    func onSignal(_ name: Notification.Name, _ change: @escaping (Bool) -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: name)) { change($0.isOn) }
    }
}
