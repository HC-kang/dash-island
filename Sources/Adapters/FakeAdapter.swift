import Foundation

/// Offline-friendly adapter for UI development and tests.
///
/// - `beginAdd` creates `accounts/<uuid>/` + a dummy `token` file.
/// - `fetchUsage` returns a deterministic used-fraction derived from `hash(ref)`.
struct FakeAdapter: VendorAdapter {
    let id: VendorID = "fake"
    let displayName = "Fake"
    let minPollSeconds = 300

    func beginAdd() async throws -> AddAccountResult {
        try await addAccount { dir, short in
            try Self.writeToken("fake-token", in: dir)
            return "Fake \(short)"
        }
    }

    func fetchUsage(_ ref: CredentialRef) async -> UsageSnapshot {
        let primary = Self.fraction(from: ref)
        let secondary = Self.fraction(from: ref + ":weekly")
        let now = Date()
        return UsageSnapshot(
            primary: WindowUsage(
                usedFraction: primary,
                resetAt: now.addingTimeInterval(5 * 3600),
                usedTokens: Int64((primary * 100_000).rounded()),
                limitTokens: 100_000,
                kind: .fiveHour
            ),
            secondary: WindowUsage(
                usedFraction: secondary,
                resetAt: now.addingTimeInterval(7 * 24 * 3600),
                usedTokens: nil,
                limitTokens: nil,
                kind: .weekly
            ),
            plan: "fake-pro",
            fetchedAt: now,
            error: nil
        )
    }

    func reauthenticate(_ ref: CredentialRef) async throws -> CredentialRef {
        try Self.writeToken("fake-token-reauth", in: CredentialStore.createDirectory(for: ref))
        return ref
    }

    private static func writeToken(_ token: String, in folder: URL) throws {
        try Data(token.utf8).write(to: folder.appendingPathComponent("token", isDirectory: false), options: .atomic)
    }

    /// Stable FNV-1a style fraction in `0..<1` from an opaque string.
    static func fraction(from seed: String) -> Double {
        var hash: UInt64 = 2_166_136_261
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 16_777_619
        }
        return Double(hash % 1_000) / 1_000.0
    }
}
