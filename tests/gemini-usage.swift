import Foundation

@main
struct GeminiQuotaChecks {
    static func main() {
        let payload = #"{"buckets":[{"modelId":"gemini-pro","remainingFraction":0.9},{"modelId":"gemini-pro","remainingFraction":0.2,"resetTime":"2026-12-01T00:00:00.000Z"},{"modelId":"gemini-flash","remainingFraction":0},{"modelId":"unknown"},{"modelId":"bad","remainingFraction":1.5}]}"#
        let snapshot = QuotaSource.parseGeminiQuota(Data(payload.utf8))!
        precondition(snapshot.windows.count == 2)
        precondition(snapshot.windows.first { $0.label == "gemini-pro" }?.percent == 80)
        precondition(snapshot.windows.first { $0.label == "gemini-pro" }?.reset != nil)
        precondition(snapshot.windows.first { $0.label == "gemini-flash" }?.percent == 100)
        precondition(QuotaSource.parseGeminiQuota(Data(#"{"buckets":[]}"#.utf8)) == nil)
        print("Gemini quota mapping preserves exhausted, unknown and per-model limits.")
    }
}
