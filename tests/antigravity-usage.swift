import Foundation

@main
struct AntigravityUsageChecks {
    static func main() {
        let report = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[{"window":"weekly","remaining_fraction":0.86,"reset_time":"2026-12-01T00:00:00Z"},{"window":"5h","remaining_fraction":0},{"window":"5h","remaining_fraction":null},{"window":"5h","remaining_fraction":1.2}]}]}}}"#
        let reading = QuotaSource.parseAntigravity(Data(report.utf8))!
        precondition(reading.windows.count == 2)
        precondition(reading.windows[0].percent == 14)
        precondition(reading.windows[0].windowDurationMins == 10080)
        precondition(reading.windows[0].reset != nil)
        precondition(reading.windows[1].percent == 100)
        precondition(QuotaSource.parseAntigravity(Data(report.replacingOccurrences(of: "SUCCESS", with: "ERROR").utf8)) == nil)
        precondition(QuotaSource.parseAntigravity(Data("{}".utf8)) == nil)
        let unusedPool = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Claude and GPT models","buckets":[{"window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}"#
        let untouched = QuotaSource.parseAntigravity(Data(unusedPool.utf8))!
        precondition(untouched.windows.first?.percent == 0)
        precondition(untouched.windows.first?.reset == nil)
        precondition(untouched.tightestWindow(at: Date()) != nil)
        print("Antigravity structured quota parsing passed.")
    }
}
