import Foundation
import Combine

enum AccountsPersistenceSuite {
    @MainActor static func run() -> Int {
        print("AccountsPersistence")
        var failures = 0

        failures += checkInTempDir("round-trip save/load preserves accounts") { dir in

            let fileURL = dir.appendingPathComponent("accounts.json")
            let persistence = AccountsPersistence(fileURL: fileURL)

            let id1 = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
            let id2 = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
            let created = Date(timeIntervalSince1970: 1_700_000_000)
            let auth = Date(timeIntervalSince1970: 1_700_000_100)

            let original: [Account] = [
                .fixture("Fake A", id: id1, createdAt: created, lastAuthenticatedAt: auth),
                .fixture("Fake B", id: id2, index: 1, createdAt: created),
            ]

            try persistence.save(original)
            let loaded = try persistence.load()

            try assertEqual(loaded.count, 2)
            try assertEqual(loaded[0].id, id1)
            try assertEqual(loaded[0].vendorID, "fake")
            try assertEqual(loaded[0].label, "Fake A")
            try assertEqual(loaded[0].credentialRef, id1.uuidString)
            try assertEqual(loaded[0].sortIndex, 0)
            try assertEqual(loaded[0].createdAt.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 0.5)
            try assertEqual(loaded[0].lastAuthenticatedAt!.timeIntervalSince1970, auth.timeIntervalSince1970, accuracy: 0.5)
            try assertEqual(loaded[1].id, id2)
            try assertEqual(loaded[1].lastAuthenticatedAt == nil, true)
        }

        failures += checkInTempDir("missing file loads as empty list") { dir in
            let persistence = AccountsPersistence(
                fileURL: dir.appendingPathComponent("accounts.json")
            )
            let loaded = try persistence.load()
            try assertEqual(loaded.count, 0)
        }

        failures += checkInTempDir("one bad accounts.json row is skipped and backed up, not the whole list") { dir in
            let fileURL = dir.appendingPathComponent("accounts.json")
            // Row 2 lacks vendorID; row 3 carries a future field and omits an optional one.
            let json = """
            [
              {"id":"AAAAAAAA-0000-0000-0000-000000000001","vendorID":"fake","label":"Kept A",
               "credentialRef":"a","sortIndex":0,"createdAt":"2026-01-01T00:00:00Z"},
              {"id":"BBBBBBBB-0000-0000-0000-000000000002","label":"Broken",
               "credentialRef":"b","sortIndex":1,"createdAt":"2026-01-01T00:00:00Z"},
              {"id":"CCCCCCCC-0000-0000-0000-000000000003","vendorID":"fake","label":"Kept C",
               "credentialRef":"c","sortIndex":2,"createdAt":"2026-01-01T00:00:00Z","futureField":true}
            ]
            """
            try Data(json.utf8).write(to: fileURL)
            let loaded = try AccountsPersistence(fileURL: fileURL).load()
            try assertEqual(loaded.map(\.label), ["Kept A", "Kept C"])
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            try assertTrue(names.contains { $0.hasPrefix("accounts.corrupt.") }, "backup missing: \(names)")
            try assertEqual(try String(contentsOf: fileURL, encoding: .utf8), json)
        }

        failures += checkInTempDir("accounts.json with no readable row still throws") { dir in
            let fileURL = dir.appendingPathComponent("accounts.json")
            try Data(#"[{"label":"only garbage"}]"#.utf8).write(to: fileURL)
            var threw = false
            do { _ = try AccountsPersistence(fileURL: fileURL).load() } catch { threw = true }
            try assertTrue(threw, "an all-bad list must let AccountStore fall back")
        }

        failures += checkInTempDir("AccountStore rejects add beyond maxAccounts") { dir in
            let store = openStore(dir)
            for i in 0..<AccountStore.maxAccounts { try store.add(.fixture("A\(i)", index: i)) }
            try assertEqual(store.accounts.count, AccountStore.maxAccounts)

            try assertThrows(AccountStoreError.maxAccountsReached) {
                try store.add(.fixture("overflow", index: 99))
            }
            try assertEqual(store.accounts.count, AccountStore.maxAccounts)

            try assertEqual(openStore(dir).accounts.map(\.id), store.accounts.map(\.id))
        }

        failures += checkInTempDir("AccountStore load after save restores list") { dir in
            let id = UUID()
            try openStore(dir).add(.fixture("Persisted", id: id, createdAt: Date(timeIntervalSince1970: 1_700_000_000)))
            let reloaded = openStore(dir)
            try assertEqual(reloaded.accounts.count, 1)
            try assertEqual(reloaded.accounts[0].id, id)
            try assertEqual(reloaded.accounts[0].label, "Persisted")
        }

        failures += check("FakeAdapter fraction is deterministic for a ref") {
            let ref = "DEADBEEF-0000-0000-0000-000000000001"
            let a = FakeAdapter.fraction(from: ref)
            let b = FakeAdapter.fraction(from: ref)
            try assertEqual(a, b, accuracy: 0)
            try assertTrue(a >= 0 && a < 1, "fraction in 0..<1, got \(a)")
            let other = FakeAdapter.fraction(from: "other-ref")
            try assertTrue(other >= 0 && other < 1, "fraction in 0..<1, got \(other)")
        }

        failures += checkInTempDir("AccountStore applyOrder reorders and persists") { dir in
            let idA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
            let idB = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
            let idC = UUID(uuidString: "CCCCCCCC-0000-0000-0000-000000000003")!

            let store = openStore(dir)
            for (i, (label, id)) in [("A", idA), ("B", idB), ("C", idC)].enumerated() {
                try store.add(.fixture(label, id: id, index: i))
            }
            var publications: [[Account]] = []
            let subscription = store.$accounts.dropFirst().sink { publications.append($0) }
            defer { subscription.cancel() }
            // Repeated and stale drag IDs must not duplicate or lose accounts.
            try store.applyOrder([idC, idC, UUID(), idA])
            try assertEqual(store.accounts.map(\.id), [idC, idA, idB])
            try assertEqual(store.accounts.map(\.sortIndex), [0, 1, 2])
            try assertEqual(publications.count, 1)
            try assertEqual(publications[0], store.accounts)

            try assertEqual(openStore(dir).accounts.map(\.id), [idC, idA, idB])
        }

        failures += checkInTempDir("failed account saves leave published state unchanged") { dir in
            let file = dir.appendingPathComponent("accounts.json")
            let store = openStore(dir)
            for label in ["A", "B"] { try store.add(.fixture(label)) }
            let original = store.accounts
            // A directory at the destination makes atomic file writes fail.
            try FileManager.default.removeItem(at: file)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            var publications = 0
            let subscription = store.$accounts.dropFirst().sink { _ in publications += 1 }
            defer { subscription.cancel() }
            let mutations: [() throws -> Void] = [
                { try store.rename(id: original[0].id, label: "Changed") },
                { try store.move(id: original[0].id, toIndex: 1) },
                { try store.applyOrder(original.reversed().map(\.id)) },
                { try store.markAuthenticated(id: original[0].id, credentialRef: "changed") },
                { try store.remove(id: original[0].id) },
                { try store.add(.fixture("New", ref: "new")) }
            ]
            for mutation in mutations {
                var failed = false
                do { try mutation() } catch { failed = true }
                try assertTrue(failed, "save must report its failure")
                try assertEqual(store.accounts, original)
            }
            try assertEqual(publications, 0)
        }
        return failures
    }

    /// The store over `dir`, as a new launch reads it.
    @MainActor private static func openStore(_ dir: URL) -> AccountStore {
        let file = dir.appendingPathComponent("accounts.json")
        let store = AccountStore(persistence: AccountsPersistence(fileURL: file))
        store.load()
        return store
    }
}
