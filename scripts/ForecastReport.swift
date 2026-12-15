import Foundation

@main enum ForecastReport {
    static func main() throws {
        guard let readings = DashboardReadings.load(root: CredentialStore.appSupportURL) else {
            throw CocoaError(.fileReadUnknown)
        }
        let now = Date()
        print("서비스,작업 시간(분),소진 관측,여유 관측,결과 미확인,위험 예측,판단 보류,근거 부족,Orca 추가 보류,결과 관측 평일 수,결과 관측 주말 일수,같은 요금제 주간 초기화 2회 이상 관측 계정 수")
        for (vendor, fable) in UsageOverview.services.map({ ($0, false) }) + [("claude", true)] {
            for minutes in WorkForecast.durations {
                var sum = ForecastAudit.Totals()
                var weekly = 0
                for row in readings.report.accounts where row.vendor == vendor {
                    guard let history = readings.history[row.dashboardID], row.uniqueLogin != false else { continue }
                    if !fable, row.plan != nil, readings.accounts[row.dashboardID] != nil,
                       !OrcaPreflight.services.contains(vendor) || row.uniqueLogin == true,
                       let window = row.windows.first(where: { $0.label == "wk" }) {
                        let points = history.comparable(row, window: window, allowLegacy: false)
                        if SubscriptionReview(samples: points, now: now).cycles.count >= 2 { weekly += 1 }
                    }
                    let counts = ForecastAudit.evaluate(row: row, log: history, minutes: minutes, now: now, fable: fable)
                    sum.weekdays.formUnion(counts.weekdays)
                    sum.weekends.formUnion(counts.weekends)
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
                let coverage = [String(sum.weekdays.count), String(sum.weekends.count), fable ? "" : String(weekly)]
                print(([fable ? "Claude Fable" : UsageOverview.name(vendor)] + columns.map(String.init) + [veto] + coverage).joined(separator: ","))
            }
        }
    }
}
