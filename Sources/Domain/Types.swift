import Foundation

/// Stable account identity (UUID).
typealias AccountID = UUID

/// Vendor key, e.g. `"claude"`, `"codex"`, `"grok"`, `"agy"`.
typealias VendorID = String

/// Opaque credential handle — directory name under Application Support accounts root.
typealias CredentialRef = String

/// Brand tint token for widget chrome (presentation maps to colors).
enum VendorTint: String, Equatable, Sendable {
    case claude
    case codex
    case grok
    case agy
    case neutral
}

extension Dictionary {
    /// Drop every entry whose key is not in `keys`.
    mutating func keep(_ keys: Set<Key>) { self = filter { keys.contains($0.key) } }
}

extension Timer {
    /// Repeating timer that keeps firing while menus and drags track the mouse.
    @MainActor
    static func onMain(every seconds: TimeInterval, _ tick: @escaping @MainActor @Sendable () async -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: true) { _ in
            Task { @MainActor in await tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

/// Read off the main actor. Cancelling the caller, such as a closed view, stops the read.
func detachedRead<Value: Sendable>(_ read: @escaping @Sendable () async -> Value) async -> Value {
    let task = Task.detached(priority: .utility) { await read() }
    return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
}
