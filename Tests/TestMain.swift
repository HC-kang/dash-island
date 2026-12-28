import Foundation

/// Single entry point for all suites (compiled via `scripts/run-tests.sh`).
@main
struct TestMain {
    static func main() async {
        var failures = 0
        failures += BurnRateSuite.run()
        failures += BurnMotionSuite.run()
        failures += MotionPolicySuite.run()
        failures += IslandClusterLayoutSuite.run()
        failures += IslandGroupScrollSuite.run()
        failures += IslandGeometrySuite.run()
        failures += IslandGlanceSuite.run()
        failures += AlertEngineSuite.run()
        failures += UsagePaceSuite.run()
        failures += CollectorHealthSuite.run()
        failures += StatusExportSuite.run()
        failures += DashboardSuite.run()
        failures += OrcaPreflightSuite.run()
        failures += TaskAllocationSuite.run()
        failures += SessionUsageSuite.run()
        failures += RecentWorkSuite.run()
        failures += UsageImpactSuite.run()
        failures += ImpactEvidenceSuite.run()
        failures += QuotaHistorySuite.run()
        failures += CurrencyDisplaySuite.run()
        failures += CollectorUpdaterSuite.run()
        failures += AccountsPersistenceSuite.run()
        failures += OrchestratorDueSuite.run()
        failures += UsageProjectionSuite.run()
        failures += ClaudeActivitySuite.run()
        failures += PollingPathSuite.run()
        failures += await WorkForecastSuite.run()
        failures += await PollingPathSuite.runAsync()
        failures += ClaudeAdapterSuite.run()
        failures += await ClaudeAdapterSuite.runGate()
        failures += CodexAdapterSuite.run()
        failures += LimitResetSuite.run()
        failures += GrokAdapterSuite.run()
        failures += AgyAdapterSuite.run()
        failures += await AgyAdapterSuite.runLogin()
        failures += await LocalUsageSuite.run()
        failures += LogSuite.run()
        failures += await LoginProcessSuite.run()
        failures += CredentialStoreSuite.run()
        failures += await TokenHostSuite.run()
        failures += await AdapterRefreshSuite.run()
        failures += VendorStatusSuite.run()
        failures += await UsageModelSuite.run()

        if failures == 0 {
            print("✓ All tests passed")
            exit(0)
        } else {
            print("✗ \(failures) test(s) failed")
            exit(1)
        }
    }
}

// MARK: - Mini test helpers (shared)

@discardableResult
func check(_ name: String, body: () throws -> Void) -> Int {
    do {
        try body()
        return report(name, nil)
    } catch {
        return report(name, error)
    }
}

/// Async twin of `check` for suites that await.
func checkAsync(_ name: String, body: () async throws -> Void) async -> Int {
    do {
        try await body()
        return report(name, nil)
    } catch {
        return report(name, error)
    }
}

/// Prints one result and returns how many failures it adds.
private func report(_ name: String, _ error: Error?) -> Int {
    guard let error else {
        print("  ✓ \(name)")
        return 0
    }
    print("  ✗ \(name): \(error)")
    return 1
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

/// A missing value fails, and so does NaN.
func assertEqual(_ actual: Double?, _ expected: Double, accuracy: Double) throws {
    guard let actual, abs(actual - expected) <= accuracy else {
        let got = actual.map { "\($0)" } ?? "nil"
        throw TestFailure(description: "expected \(expected), got \(got) (accuracy \(accuracy))")
    }
}

func assertEqual<T: Equatable>(_ actual: T, _ expected: T) throws {
    if actual != expected {
        throw TestFailure(description: "expected \(expected), got \(actual)")
    }
}

func assertTrue(_ value: Bool, _ message: String = "expected true") throws {
    if !value {
        throw TestFailure(description: message)
    }
}

func assertThrows<E: Error & Equatable>(
    _ expected: E,
    body: () throws -> Void
) throws {
    do {
        try body()
        throw TestFailure(description: "expected throw \(expected), got success")
    } catch let error as E {
        if error != expected {
            throw TestFailure(description: "expected throw \(expected), got \(error)")
        }
    } catch let error as TestFailure {
        throw error
    } catch {
        throw TestFailure(description: "expected throw \(expected), got \(error)")
    }
}
