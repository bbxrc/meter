import Foundation
import SQLite3

extension QuotaSource {
    static func cursorUsage() -> ClaudeResult {
        let database = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }
            return ClaudeResult(snapshot: nil, message: "Open Cursor and sign in on this Mac to connect its quota.")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM ItemTable WHERE key = 'cursorAuth/accessToken' LIMIT 1",
                                -1, &statement, nil) == SQLITE_OK else {
            return ClaudeResult(snapshot: nil, message: "Cursor’s saved sign-in could not be read.")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
            return ClaudeResult(snapshot: nil, message: "Sign in to Cursor on this Mac, then refresh Meter.")
        }
        let stored = String(cString: text)
        guard let token = CursorSession.decode(stored), let cookie = cursorCookie(token) else {
            return ClaudeResult(snapshot: nil, message: "Cursor’s session is expired or its Keychain item is unavailable to Meter. Open Cursor to renew its sign-in, then refresh Meter.")
        }
        do {
            let data = try ProviderHTTP.request("https://cursor.com/api/usage-summary", headers: ["Cookie": cookie])
            guard let snapshot = parseCursor(data) else {
                return ClaudeResult(snapshot: nil, message: "Cursor returned no measured quota with a numeric limit.")
            }
            return ClaudeResult(snapshot: snapshot, message: nil)
        } catch {
            return ClaudeResult(snapshot: nil, message: "Couldn’t fetch Cursor usage. Check its sign-in and network access.")
        }
    }

    static func cursorCookie(_ token: String, now: Date = Date()) -> String? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, token.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
        }) else { return nil }
        var base64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let bytes = Data(base64Encoded: base64),
              let claims = try? JSONDecoder().decode(CursorClaims.self, from: bytes),
              claims.exp > now.timeIntervalSince1970 + 60,
              let user = claims.sub.split(separator: "|").last, !user.isEmpty,
              user.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-")).contains) else { return nil }
        return "WorkosCursorSessionToken=\(user)%3A%3A\(token)"
    }

    private struct CursorClaims: Decodable { let exp: Double; let sub: String }

    static func parseCursor(_ data: Data, captured: Date = Date()) -> QuotaSnapshot? {
        struct Summary: Decodable {
            struct Individual: Decodable {
                struct Budget: Decodable {
                    let used: Double?
                    let limit: Double?
                    let autoPercentUsed: Double?
                    let apiPercentUsed: Double?
                    let totalPercentUsed: Double?
                }
                let plan: Budget?
                let overall: Budget?
            }
            let billingCycleEnd: String?
            let membershipType: String?
            let individualUsage: Individual?
        }
        guard let summary = try? JSONDecoder().decode(Summary.self, from: data) else { return nil }
        let plan = summary.individualUsage?.plan
        let budget = plan ?? summary.individualUsage?.overall
        let total: Double?
        if let used = budget?.used, let limit = budget?.limit, limit > 0 { total = used / limit * 100 }
        else { total = budget?.totalPercentUsed }
        let reset = summary.billingCycleEnd.flatMap(parseProviderDate)?.timeIntervalSince1970
        let windows = [("Total usage", total), ("Auto usage", plan?.autoPercentUsed),
                       ("Third party", plan?.apiPercentUsed)].compactMap { label, percent -> QuotaWindow? in
            guard let percent, percent.isFinite, percent >= 0 else { return nil }
            return QuotaWindow(usedPercent: percent, windowDurationMins: 0, resetsAt: reset, label: label)
        }
        return windows.isEmpty ? nil : QuotaSnapshot(windows: windows, captured: captured, plan: summary.membershipType)
    }

    static func grokUsage() -> ClaudeResult {
        let environment = ProcessInfo.processInfo.environment
        let root = environment["GROK_HOME"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ??
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok")
        struct Credential: Decodable { let key: String?; let expires_at: String?; let principal_type: String? }
        guard let data = try? Data(contentsOf: root.appendingPathComponent("auth.json")), data.count < 1_048_576,
              let entries = try? JSONDecoder().decode([String: Credential].self, from: data) else {
            return ClaudeResult(snapshot: nil, message: "Sign in with the official Grok CLI on this Mac to connect its quota.")
        }
        let scopes = entries.keys.filter { $0.hasPrefix("https://auth.x.ai::") }.sorted() +
            entries.keys.filter { $0 == "https://accounts.x.ai/sign-in" }.sorted()
        guard let credential = scopes.compactMap({ entries[$0] }).first(where: { !($0.key ?? "").isEmpty }),
              let token = credential.key, !token.contains("\n"), !token.contains("\r") else {
            return ClaudeResult(snapshot: nil, message: "Grok has no usable local CLI sign-in.")
        }
        if let expiry = credential.expires_at.flatMap(parseProviderDate), expiry <= Date() {
            return ClaudeResult(snapshot: nil, message: "Grok’s CLI sign-in has expired. Sign in with Grok again.")
        }
        if credential.principal_type == "team" {
            return ClaudeResult(snapshot: nil, message: "Grok team usage needs a provider-supported team quota endpoint.")
        }
        do {
            let data = try ProviderHTTP.request("https://cli-chat-proxy.grok.com/v1/billing?format=credits",
                                               bearer: token, headers: ["x-xai-token-auth": "xai-grok-cli", "Accept": "application/json"])
            guard let snapshot = parseGrok(data) else {
                return ClaudeResult(snapshot: nil, message: "Grok returned no measured credit usage percentage.")
            }
            return ClaudeResult(snapshot: snapshot, message: nil)
        } catch {
            return ClaudeResult(snapshot: nil, message: "Couldn’t fetch Grok credits. Check its CLI sign-in and network access.")
        }
    }

    static func parseGrok(_ data: Data, captured: Date = Date()) -> QuotaSnapshot? {
        struct Response: Decodable {
            struct Config: Decodable {
                struct Period: Decodable { let start: String?; let end: String? }
                struct Amount: Decodable { let val: Double? }
                let creditUsagePercent: Double?
                let currentPeriod: Period?
                let billingPeriodEnd: String?
                let billingPeriodStart: String?
                let onDemandUsed: Amount?
                let onDemandCap: Amount?
                let subscriptionTier: String?
            }
            let config: Config?
            let subscriptionTier: String?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              let config = response.config else { return nil }
        let percentage: Double?
        if let reported = config.creditUsagePercent { percentage = reported }
        else if let used = config.onDemandUsed?.val, let cap = config.onDemandCap?.val, cap > 0 {
            percentage = used / cap * 100
        } else { percentage = nil }
        guard let percentage, percentage.isFinite, percentage >= 0 else { return nil }
        let periodEnd = config.currentPeriod?.end.flatMap(parseProviderDate)
        let end = periodEnd ?? config.billingPeriodEnd.flatMap(parseProviderDate)
        let start = (periodEnd == nil ? config.billingPeriodStart : config.currentPeriod?.start).flatMap(parseProviderDate)
        let minutes: Int
        if let start, let end, start <= captured, end > start {
            minutes = Int(min(525600, end.timeIntervalSince(start) / 60))
        } else { minutes = 0 }
        return QuotaSnapshot(windows: [QuotaWindow(usedPercent: percentage, windowDurationMins: minutes,
                                                   resetsAt: end?.timeIntervalSince1970, label: "Credits")],
                             captured: captured, plan: config.subscriptionTier ?? response.subscriptionTier)
    }

    private static func parseProviderDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
