import Foundation

extension QuotaSource {
    static func parseGeminiQuota(_ data: Data, captured: Date = Date()) -> QuotaSnapshot? {
        struct Report: Decodable {
            struct Bucket: Decodable {
                let remainingFraction: Double?
                let resetTime: String?
                let modelId: String?
            }
            let buckets: [Bucket]
        }
        guard let report = try? JSONDecoder().decode(Report.self, from: data) else { return nil }
        var models: [String: QuotaWindow] = [:]
        for bucket in report.buckets {
            guard let fraction = bucket.remainingFraction, fraction.isFinite, (0...1).contains(fraction),
                  let model = bucket.modelId, !model.isEmpty else { continue }
            let date = bucket.resetTime.flatMap { text -> Date? in
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
            }
            let window = QuotaWindow(usedPercent: (1 - fraction) * 100, windowDurationMins: 0,
                                     resetsAt: date?.timeIntervalSince1970, label: model)
            if window.usedPercent >= (models[model]?.usedPercent ?? -1) { models[model] = window }
        }
        let windows = models.keys.sorted().compactMap { models[$0] }
        return windows.isEmpty ? nil : QuotaSnapshot(windows: windows, captured: captured)
    }

    static func geminiUsage() -> ClaudeResult {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let credentials = home.appendingPathComponent(".gemini/oauth_creds.json")
        guard let data = try? Data(contentsOf: credentials), data.count < 65536,
              let token = try? JSONDecoder().decode(GeminiToken.self, from: data) else {
            return ClaudeResult(snapshot: nil, message: "Sign in to Gemini CLI on this Mac to connect its quota. Gemini web-app usage uses a separate sign-in.")
        }
        do {
            var access = token.access_token
            if (token.expiry_date ?? 0) / 1000 < Date().timeIntervalSince1970 + 60 {
                guard let refresh = token.refresh_token, let client = geminiClient(home: home) else {
                    return ClaudeResult(snapshot: nil, message: "Gemini’s local sign-in has expired. Open Gemini CLI to renew it, then refresh Meter.")
                }
                let fields = ["client_id": client.0, "client_secret": client.1,
                              "refresh_token": refresh, "grant_type": "refresh_token"]
                var form = URLComponents()
                form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
                let body = (form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
                let response = try ProviderHTTP.request(
                    "https://oauth2.googleapis.com/token", body: Data(body.utf8),
                    contentType: "application/x-www-form-urlencoded"
                )
                access = try JSONDecoder().decode(GeminiToken.self, from: response).access_token
            }
            let metadata = Data(#"{"metadata":{"ideType":"GEMINI_CLI","pluginType":"GEMINI"}}"#.utf8)
            let profileData = try ProviderHTTP.request(
                "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist", body: metadata, bearer: access
            )
            struct Profile: Decodable {
                struct Tier: Decodable { let name: String?; let id: String? }
                struct Ineligible: Decodable { let reasonCode: String? }
                let cloudaicompanionProject: String?
                let paidTier: Tier?
                let currentTier: Tier?
                let ineligibleTiers: [Ineligible]?
            }
            let profile = try JSONDecoder().decode(Profile.self, from: profileData)
            if profile.currentTier == nil && profile.paidTier?.name == nil &&
                profile.ineligibleTiers?.contains(where: { $0.reasonCode == "UNSUPPORTED_CLIENT" }) == true {
                return ClaudeResult(snapshot: nil, message: "Google no longer serves this consumer account’s Gemini CLI quota. Connect the Antigravity provider for its Gemini allowance.")
            }
            let body = try JSONSerialization.data(withJSONObject: profile.cloudaicompanionProject.map { ["project": $0] } ?? [:])
            let quota = try ProviderHTTP.request(
                "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota", body: body, bearer: access
            )
            guard var snapshot = parseGeminiQuota(quota) else {
                return ClaudeResult(snapshot: nil, message: "Google returned no measured Gemini CLI quotas for this account.")
            }
            snapshot.plan = profile.paidTier?.name ?? profile.currentTier?.name
            return ClaudeResult(snapshot: snapshot, message: nil)
        } catch {
            return ClaudeResult(snapshot: nil, message: "Couldn’t read Gemini CLI quotas. Check its sign-in and network access, then refresh Meter.")
        }
    }

    private struct GeminiToken: Decodable {
        let access_token: String
        let refresh_token: String?
        let expiry_date: Double?
    }

    private static func geminiClient(home: URL) -> (String, String)? {
        let environment = ProcessInfo.processInfo.environment
        if let id = environment["GEMINI_OAUTH_CLIENT_ID"], let secret = environment["GEMINI_OAUTH_CLIENT_SECRET"] {
            return (id, secret)
        }
        let roots = ["/opt/homebrew/lib/node_modules/@google/gemini-cli",
                     "/usr/local/lib/node_modules/@google/gemini-cli",
                     "/opt/homebrew/opt/gemini-cli/libexec/lib/node_modules/@google/gemini-cli",
                     "/usr/local/opt/gemini-cli/libexec/lib/node_modules/@google/gemini-cli",
                     home.appendingPathComponent(".npm-global/lib/node_modules/@google/gemini-cli").path]
        for root in roots {
            let paths = ["node_modules/@google/gemini-cli-core/dist/src/code_assist/oauth2.js",
                         "dist/src/code_assist/oauth2.js"]
            for suffix in paths {
                let file = URL(fileURLWithPath: root).appendingPathComponent(suffix)
                guard let data = try? Data(contentsOf: file), data.count < 2_000_000,
                      let source = String(data: data, encoding: .utf8) else { continue }
                func value(_ key: String) -> String? {
                    let pattern = key + #"\s*=\s*['"]([^'"]+)['"]"#
                    guard let regex = try? NSRegularExpression(pattern: pattern),
                          let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
                          let range = Range(match.range(at: 1), in: source) else { return nil }
                    return String(source[range])
                }
                if let id = value("OAUTH_CLIENT_ID"), let secret = value("OAUTH_CLIENT_SECRET") { return (id, secret) }
            }
        }
        return nil
    }
}

final class ProviderHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    // Never forward a provider credential through an HTTP redirect.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private final class ResultBox: @unchecked Sendable {
        var data: Data?
        var error: Error?
    }

    static func request(_ url: String, body: Data? = nil, bearer: String? = nil,
                        headers: [String: String] = [:],
                        contentType: String = "application/json") throws -> Data {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.timeoutInterval = 15
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: ProviderHTTP(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let signal = DispatchSemaphore(value: 0)
        let result = ResultBox()
        let task = session.dataTask(with: request) { data, response, error in
            if let error { result.error = error }
            else if let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode),
                    let data, data.count <= 2_000_000 {
                result.data = data
            } else {
                result.error = URLError(.badServerResponse)
            }
            signal.signal()
        }
        task.resume()
        guard signal.wait(timeout: .now() + 18) == .success else {
            task.cancel()
            throw URLError(.timedOut)
        }
        if let error = result.error { throw error }
        guard let data = result.data else { throw URLError(.badServerResponse) }
        return data
    }
}
