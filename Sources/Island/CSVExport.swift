import AppKit
import UniformTypeIdentifiers

/// Save sheet of a CSV report, attached to the dashboard window.
@MainActor
enum CSVExport {
    static func save(named name: String, message: String? = nil, _ data: @escaping () -> Data,
                     failed: @escaping () -> Void) {
        guard let window = UsageOverviewWindow.shared.window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = name
        if let message { panel.message = message }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do { try data().write(to: url, options: .atomic) } catch { failed() }
        }
    }
}
