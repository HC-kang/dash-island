import Foundation

/// In-process map of vendor adapters. Layout is unchanged when a vendor ships later.
enum VendorRegistry {
    /// Product vendors shown in Add menus (never includes Fake).
    #if ISLAND_PREVIEW
    static let all: [any VendorAdapter] = [CodexAppServer()]
    #else
    static let all: [any VendorAdapter] = [
        ClaudeAdapter(),
        CodexAdapter(),
        GrokAdapter(),
        AgyAdapter(),
    ]

    #endif

    /// Full set including Fake — for tests / `adapter(for:)` only.
    static let allIncludingDev: [any VendorAdapter] = [
        FakeAdapter(),
    ] + all

    static func adapter(for id: VendorID) -> (any VendorAdapter)? {
        allIncludingDev.first { $0.id == id }
    }

    /// Wipe a managed login and its folder. Keyed by the id, not by a registered
    /// adapter: the preview registers only Codex, but its folders may hold others.
    static func discardSession(_ ref: CredentialRef, vendorID: VendorID) {
        let folder = CredentialStore.directoryURL(for: ref)
        switch vendorID {
        case "claude":
            // A background CLI ping could recreate the folder after deletion,
            // and orphan recovery would then bring the account back.
            ClaudeAdapter.cliPings.cancel(folder.path)
            ClaudeAdapter.clearManagedCredentials(configDir: folder)
        case "codex": CodexAdapter.clearManagedCredentials(codexHome: folder)
        case "grok": GrokAdapter.clearManagedCredentials(grokHome: folder)
        case "agy": AgyAdapter.clearManagedCredentials(home: folder)
        default: break
        }
        try? CredentialStore.removeDirectory(for: ref)
    }
}
