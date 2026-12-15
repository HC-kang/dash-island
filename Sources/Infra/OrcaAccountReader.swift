import Foundation

/// An on-demand snapshot. Keep only Dash Island keys once the local join finishes.
/// No account switch, agent transcript, token file or provider request.
enum OrcaAccountReader {
    enum Failure: Error { case unavailable, missingData }

    static func load(includeAgents: Bool = true) async throws -> OrcaPreflight {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let root = CredentialStore.appSupportURL.deletingLastPathComponent()
                    let dash = root.appendingPathComponent("DashIsland")
                    let activity = includeAgents ? (try? query(["agent", "list", "--environment", "local"])).flatMap(counts) : nil
                    let bytes = try query(["account", "list"])
                    guard let readings = DashboardReadings.load(root: dash) else { throw Failure.missingData }
                    let links = try join(bytes, accounts: readings.accounts, dash: dash, support: root)
                    continuation.resume(returning: OrcaPreflight(readings: readings, links: links, checked: Date(), activity: activity))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    static func counts(_ data: Data) -> [String: OrcaPreflight.Activity]? {
        guard let response = try? JSONSerialization.jsonObject(with: data) as? Object,
              let result = response["result"] as? Object, result["truncated"] as? Bool == false,
              let agents = result["agents"] as? [Object] else { return nil }
        var counts = [String: OrcaPreflight.Activity]()
        for item in agents {
            guard let service = item["agent"] as? String, OrcaPreflight.services.contains(service) else { continue }
            switch item["state"] as? String {
            case "working": counts[service, default: .init()].working += 1
            case "blocked", "waiting": counts[service, default: .init()].waiting += 1
            default: break
            }
        }
        return counts
    }

    private static func query(_ args: [String]) throws -> Data {
        let cli = URL(fileURLWithPath: "/Applications/Orca.app/Contents/Resources/bin/orca")
        guard FileManager.default.isExecutableFile(atPath: cli.path) else { throw Failure.unavailable }
        let process = Process()
        process.executableURL = cli
        // Never inherit a terminal's paired environment or an alternate CLI handoff.
        var env = ProcessInfo.processInfo.environment
        for key in ["ORCA_ENVIRONMENT", "ORCA_PAIRING_CODE", "ORCA_CLI_COMMAND"] { env[key] = nil }
        process.environment = env
        process.arguments = args + ["--json"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let timer = DispatchWorkItem { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timer)
        defer {
            timer.cancel()
            if process.isRunning { process.terminate() }
        }
        var data = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            guard data.count + chunk.count <= 2_000_000 else { throw Failure.unavailable }
            data += chunk
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.unavailable }
        return data
    }

    private typealias Object = [String: Any]

    /// Orca's internal selection ID is distinct from the provider's ID.
    private static func identity(_ item: Object, vendor: String, support: URL) -> String? {
        if vendor == "codex" {
            guard item["managedHomeRuntime"] as? String == "host",
                  let id = item["providerAccountId"] as? String, !id.isEmpty,
                  let workspace = item["workspaceAccountId"] as? String, workspace == id else { return nil }
            return AccountUsageReader.identity(provider: vendor, account: id)
        }
        // Only the profile metadata of this managed host account. Never follow
        // a CLI-provided path, a symlink, or the shared Claude runtime.
        guard item["managedAuthRuntime"] as? String == "host",
              let id = item["id"] as? String, UUID(uuidString: id) != nil,
              let org = item["organizationUuid"] as? String, UUID(uuidString: org) != nil else { return nil }
        let home = support.appendingPathComponent("orca/claude-profiles/\(id)/home")
        let file = home.appendingPathComponent(".claude.json")
        guard item["home"] as? String == home.path,
              file.resolvingSymlinksInPath().path == file.path,
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= 2_000_000,
              let data = try? Data(contentsOf: file),
              let profile = try? JSONSerialization.jsonObject(with: data) as? Object,
              let oauth = profile["oauthAccount"] as? Object,
              let account = oauth["accountUuid"] as? String, UUID(uuidString: account) != nil,
              oauth["organizationUuid"] as? String == org,
              let email = item["email"] as? String, !email.isEmpty,
              oauth["emailAddress"] as? String == email else { return nil }
        return AccountUsageReader.identity(provider: vendor, account: account, organization: org)
    }

    static func join(_ data: Data, accounts: [String: Account], dash: URL, support: URL) throws
        -> [String: OrcaPreflight.Link] {
        guard let response = try JSONSerialization.jsonObject(with: data) as? Object,
              let result = response["result"] as? Object else { throw Failure.unavailable }
        var links = [String: OrcaPreflight.Link]()
        for vendor in OrcaPreflight.services {
            guard let service = result[vendor] as? Object,
                  let host = (service["activeAccountIdsByRuntime"] as? Object)?["host"] as? String,
                  let items = service["accounts"] as? [Object], items.count <= 100,
                  items.filter({ $0["id"] as? String == host }).count == 1 else { continue }
            let candidates = accounts.compactMap { key, account -> (String, Account, Data)? in
                guard account.vendorID == vendor, UUID(uuidString: account.credentialRef) != nil else { return nil }
                let file = dash.appendingPathComponent("accounts/\(account.credentialRef)/usage-match")
                guard file.resolvingSymlinksInPath().path == file.path,
                      let digest = DashboardActivity.currentMatch(file, for: account) else { return nil }
                return (key, account, digest)
            }
            var selected: String?
            var linked = Set<String>()
            for item in items {
                guard let id = item["id"] as? String, !id.isEmpty,
                      let key = identity(item, vendor: vendor, support: support) else { continue }
                let matches = candidates.filter { DashboardActivity.match($0.1, key) == $0.2 }
                guard matches.count == 1, let match = matches.first else { continue }
                linked.insert(match.0)
                if id == host { selected = match.0 }
            }
            if let selected { links[vendor] = .init(selected: selected, available: linked) }
        }
        return links
    }
}
