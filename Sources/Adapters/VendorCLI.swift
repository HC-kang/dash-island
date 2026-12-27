import Foundation

/// A vendor CLI whose own login fills a managed folder: where it is installed,
/// how it is pointed at the folder, and the command a user can run by hand.
struct VendorCLI: Equatable, Sendable {
    /// Short name in copy, e.g. "Claude".
    let name: String
    /// Name in the "not installed" copy, e.g. "Claude Code CLI".
    let product: String
    let binary: String
    /// Install folders in search order. `~` is the home folder.
    let folders: [String]
    /// Environment variable that points the CLI at the managed folder.
    let homeVariable: String
    let loginArguments: [String]
    /// Inherited credentials that would bypass the managed login.
    let blockedKeys: [String]
    /// Copy for a login that ended without a session. The command follows it.
    let noSessionCopy: String

    static let loginTimeout: TimeInterval = 180

    /// LaunchServices gives the app a PATH too stripped for `which`.
    func locate() -> String? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let installed = folders
            .map { ($0.hasPrefix("~") ? home + $0.dropFirst() : $0) + "/" + binary }
            .first(where: fm.isExecutableFile(atPath:))
        if let installed { return installed }
        // nvm keeps one bin folder per Node version. Newest first.
        let nvmRoot = "\(home)/.nvm/versions/node"
        let versions = (try? fm.contentsOfDirectory(atPath: nvmRoot)) ?? []
        return versions.sorted(by: >)
            .map { "\(nvmRoot)/\($0)/bin/\(binary)" }
            .first(where: fm.isExecutableFile(atPath:))
    }

    /// This app's environment with the CLI pointed at `home` and signed in by nothing else.
    func environment(home: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env[homeVariable] = home.path
        for key in blockedKeys { env.removeValue(forKey: key) }
        return env
    }

    /// The login command to run by hand for the managed folder.
    func loginCommand(home: String) -> String {
        "\(homeVariable)='\(home)' \(binary) \(loginArguments.joined(separator: " "))"
    }

    /// Run the CLI's login until `accept` takes a new session.
    /// `accept(true)` is the last look: the CLI ended, or time ran out.
    func signIn(
        home: URL,
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        accept: (_ isLastLook: Bool) -> Bool
    ) async throws {
        guard let path = locate() else { throw VendorLoginError.notInstalled(self) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = loginArguments
        task.environment = environment ?? self.environment(home: home)
        if let currentDirectory { task.currentDirectoryURL = currentDirectory }
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        // Keep stdin open so the CLI does not see immediate EOF.
        task.standardInput = Pipe()

        // Cancelled while we got here: do not open a browser login nobody waits for.
        try Task.checkCancellation()
        do {
            try task.run()
        } catch {
            throw VendorLoginError.spawnFailed(self, error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(Self.loginTimeout)
        // Cancel ends the CLI too. An orphan keeps the callback port, and could
        // still finish sign-in into a folder that was restored or deleted.
        try await LoginProcess.supervise(task) {
            while Date() < deadline {
                try Task.checkCancellation()
                if accept(false) {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    return
                }
                if !task.isRunning {
                    try await Task.sleep(nanoseconds: 500_000_000)
                    if accept(true) { return }
                    throw VendorLoginError.noSession(self, home: home.path)
                }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }

            LoginProcess.terminate(task)
            if accept(true) { return }
            throw VendorLoginError.timedOut(self, home: home.path)
        }
    }

    /// The session a finished login must have left in `home`.
    func require<Session>(_ session: Session?, home: URL) throws -> Session {
        guard let session else { throw VendorLoginError.noSession(self, home: home.path) }
        return session
    }
}

/// Why a CLI login gave no session, worded with the command that fixes it.
enum VendorLoginError: Error, Equatable, LocalizedError {
    case notInstalled(VendorCLI)
    case spawnFailed(VendorCLI, String)
    case timedOut(VendorCLI, home: String)
    case noSession(VendorCLI, home: String)
    case reauthFailed(String)

    /// What a failed reauth shows. Cancel and our own copy pass through.
    static func reauth(_ error: Error) -> Error {
        if error is CancellationError || error is VendorLoginError { return error }
        return VendorLoginError.reauthFailed(error.localizedDescription)
    }

    var errorDescription: String? {
        switch self {
        case .notInstalled(let cli):
            return """
            Could not find the \(cli.product) (`\(cli.binary)`). Install it, then either retry \
            or run login manually with \(cli.homeVariable) pointed at the managed account folder.
            """
        case .spawnFailed(let cli, let message):
            return "Failed to start \(cli.name) login: \(message)"
        case .timedOut(let cli, let home):
            return """
            \(cli.name) login timed out. Complete browser sign-in, or run manually:

              \(cli.loginCommand(home: home))

            Then choose Sign in again (or remove and re-add).
            """
        case .noSession(let cli, let home):
            return """
            \(cli.noSessionCopy)

              \(cli.loginCommand(home: home))
            """
        case .reauthFailed(let message):
            return message
        }
    }
}
