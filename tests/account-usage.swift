import Foundation

@main
struct AccountUsageChecks {
    static func main() {
        func data(_ text: String) -> Data { Data(text.utf8) }
        let cursor = QuotaSource.parseCursor(data(#"{"billingCycleEnd":"2026-12-01T00:00:00Z","individualUsage":{"plan":{"used":5,"limit":20,"autoPercentUsed":0.36}}}"#))!
        precondition(cursor.windows.count == 2)
        precondition(cursor.windows[0].percent == 25)
        precondition(cursor.windows[1].usedPercent == 0.36)
        precondition(QuotaSource.parseCursor(data(#"{"individualUsage":{"plan":{"used":0,"limit":0}}}"#)) == nil)
        let grok = QuotaSource.parseGrok(data(#"{"config":{"creditUsagePercent":0,"billingPeriodEnd":"2026-12-01T00:00:00Z"}}"#))!
        precondition(grok.windows.first?.percent == 0)
        precondition(QuotaSource.parseGrok(data(#"{"config":{"currentPeriod":{"end":"2026-12-01T00:00:00Z"}}}"#)) == nil)
        precondition(QuotaSource.cursorCookie("cursor-safe-storage:v1:encrypted") == nil)
        func jwt(expiry: Double) -> String {
            let payload = data("{\"sub\":\"auth0|user_123\",\"exp\":\(expiry)}")
                .base64EncodedString().replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            return "header." + payload + ".signature"
        }
        precondition(QuotaSource.cursorCookie(jwt(expiry: 1)) == nil)
        precondition(QuotaSource.cursorCookie(jwt(expiry: Date().timeIntervalSince1970 + 3600))?.hasPrefix("WorkosCursorSessionToken=user_123%3A%3A") == true)
        print("Cursor and Grok quota and session checks passed.")
    }
}
