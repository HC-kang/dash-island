import Foundation

@main enum ForecastReport {
    static func main() throws {
        guard let readings = DashboardReadings.load(root: CredentialStore.appSupportURL) else {
            throw CocoaError(.fileReadUnknown)
        }
        let now = Date()
        print("서비스,작업 시간(분),소진 관측,여유 관측,결과 미확인,위험 예측,판단 보류,근거 부족,Orca 추가 보류")
        for (vendor, fable) in UsageOverview.services.map({ ($0, false) }) + [("claude", true)] {
            for minutes in WorkForecast.durations {
                var sum = ForecastAudit.Totals()
                for row in readings.report.accounts where row.vendor == vendor {
                    guard let history = readings.history[row.dashboardID], row.uniqueLogin != false else { continue }
                    let counts = ForecastAudit.evaluate(row: row, log: history, minutes: minutes, now: now, fable: fable)
                    sum.early += counts.early
                    sum.observed += counts.observed
                    sum.unknown += counts.unknown
                    sum.atRisk += counts.atRisk
                    sum.held += counts.held
                    sum.noEvidence += counts.noEvidence
                    sum.replayVeto += counts.replayVeto
                }
                let columns = [minutes, sum.early, sum.observed, sum.unknown, sum.atRisk, sum.held, sum.noEvidence]
                let veto = OrcaPreflight.services.contains(vendor) ? String(sum.replayVeto) : ""
                print(([fable ? "Claude Fable" : UsageOverview.name(vendor)] + columns.map(String.init) + [veto]).joined(separator: ","))
            }
        }
    }
}
