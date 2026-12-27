import Foundation

enum CredentialStoreSuite {
    static func run() -> Int {
        print("CredentialStoreSuite")
        var failures = 0
        let fm = FileManager.default

        failures += check("credential ref must be one folder name") {
            try assertTrue(CredentialStore.isValidRef(UUID().uuidString))
            for bad in ["", ".", "..", "a/b", "../x", "/"] {
                try assertTrue(!CredentialStore.isValidRef(bad), "ref \(bad.debugDescription) must be rejected")
            }
        }

        failures += checkInTempDir("remove with an empty or dot ref never deletes the accounts root") { base in
            let root = base.appendingPathComponent("accounts", isDirectory: true)
            let keep = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: keep, withIntermediateDirectories: true)
            for bad in ["", ".", ".."] {
                try assertThrows(CredentialStoreError.invalidRef) {
                    try CredentialStore.removeDirectory(for: bad, root: root)
                }
            }
            try assertTrue(fm.fileExists(atPath: keep.path), "sibling account survives")
            try assertTrue(fm.fileExists(atPath: base.path), "parent survives")
            try CredentialStore.removeDirectory(for: keep.lastPathComponent, root: root)
            try assertTrue(!fm.fileExists(atPath: keep.path))
        }

        failures += checkInTempDir("account folders are owner-only (0700), including old 0755 ones") { root in
            let fresh = try CredentialStore.createDirectory(for: UUID().uuidString, root: root)
            try assertEqual(fileMode(fresh), 0o700)
            let old = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: old, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            _ = try CredentialStore.createDirectory(for: old.lastPathComponent, root: root)
            try assertEqual(fileMode(old), 0o700)
            try assertThrows(CredentialStoreError.invalidRef) {
                _ = try CredentialStore.createDirectory(for: "", root: root)
            }
        }

        failures += checkInTempDir("writeSecret creates 0600 files and reports a failed write") { dir in
            let file = dir.appendingPathComponent("auth.json")
            try CredentialStore.writeSecret(Data("{\"a\":1}".utf8), to: file)
            try assertEqual(fileMode(file), 0o600)
            try assertEqual(try Data(contentsOf: file), Data("{\"a\":1}".utf8))
            try setMode(0o500, dir)
            var threw = false
            do {
                try CredentialStore.writeSecret(Data("x".utf8), to: dir.appendingPathComponent("new.json"))
            } catch {
                threw = true
            }
            try assertTrue(threw, "write into a read-only folder must throw, not pass silently")
        }

        failures += checkInTempDir("prior files: restore brings the old session back and drops the new one") { dir in
            let live = dir.appendingPathComponent("auth.json")
            let nested = dir.appendingPathComponent(".codex/auth.json")
            try Data("old".utf8).write(to: live)
            let prior = CredentialStore.PriorFiles.stash([live, nested])
            try assertTrue(!fm.fileExists(atPath: live.path), "CLI must see no session while logging in")
            try fm.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("rejected".utf8).write(to: nested)
            try Data("rejected".utf8).write(to: live)
            prior.restore()
            try assertEqual(try Data(contentsOf: live), Data("old".utf8))
            try assertTrue(!fm.fileExists(atPath: nested.path), "new session at another path is dropped too")
            try assertTrue(!fm.fileExists(atPath: CredentialStore.PriorFiles.priorURL(for: live).path))
        }

        failures += checkInTempDir("prior files: discard keeps the new session and removes the copy") { dir in
            let live = dir.appendingPathComponent("auth.json")
            try Data("old".utf8).write(to: live)
            let prior = CredentialStore.PriorFiles.stash([live])
            try Data("new".utf8).write(to: live)
            prior.discard()
            try assertEqual(try Data(contentsOf: live), Data("new".utf8))
            try assertTrue(!fm.fileExists(atPath: CredentialStore.PriorFiles.priorURL(for: live).path))
        }

        failures += checkInTempDir("prior files: a copy left by a crashed reauth is restored, not lost") { dir in
            let live = dir.appendingPathComponent("auth.json")
            try Data("old".utf8).write(to: CredentialStore.PriorFiles.priorURL(for: live))
            let prior = CredentialStore.PriorFiles.stash([live])
            prior.restore()
            try assertEqual(try Data(contentsOf: live), Data("old".utf8))
        }

        failures += checkInTempDir("tightenPermissions makes the root and existing account folders 0700") { dir in
            let root = dir.appendingPathComponent("accounts")
            let folders = [root, root.appendingPathComponent("a"), root.appendingPathComponent("b")]
            for folder in folders {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            }
            try Data("x".utf8).write(to: root.appendingPathComponent("a/file"))
            try assertEqual(CredentialStore.tightenPermissions(root: root), 3)
            for folder in folders { try assertEqual(fileMode(folder), 0o700) }
            try assertEqual(CredentialStore.tightenPermissions(root: root), 0)  // idempotent
        }

        failures += checkInTempDir("recoverPriorFiles restores a lone .prior and drops a stale one") { root in
            let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
            // The stash name is spelled out: an older version may have left the file.
            // a: crash mid-reauth left only the stash.
            try writeFile("old-a", to: a.appendingPathComponent("auth.json.prior"))
            // b: the new login landed before the crash; the stash is stale.
            try writeFile("new-b", to: b.appendingPathComponent("auth.json"))
            try writeFile("old-b", to: b.appendingPathComponent("auth.json.prior"))
            try assertEqual(CredentialStore.recoverPriorFiles(root: root), 2)
            for (folder, text) in [(a, "old-a"), (b, "new-b")] {
                try assertEqual(String(contentsOf: folder.appendingPathComponent("auth.json"), encoding: .utf8), text)
                try assertTrue(!fm.fileExists(atPath: folder.appendingPathComponent("auth.json.prior").path))
            }
            try assertEqual(CredentialStore.recoverPriorFiles(root: root), 0)
        }

        return failures
    }
}
