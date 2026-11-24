import Foundation

enum ProviderDiscovery {
    static func availableIDs(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                             environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let files = FileManager.default
        var providers: [String] = []
        if files.isReadableFile(atPath: home.appendingPathComponent(".gemini/oauth_creds.json").path) {
            providers.append("Gemini")
        }
        let grokHome = environment["GROK_HOME"].map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
        } ?? home.appendingPathComponent(".grok")
        if files.isReadableFile(atPath: grokHome.appendingPathComponent("auth.json").path) {
            providers.append("Grok")
        }
        if files.isReadableFile(atPath: home.appendingPathComponent(
            "Library/Application Support/Cursor/User/globalStorage/state.vscdb").path) {
            providers.append("Cursor")
        }
        let executablePaths = [home.appendingPathComponent(".local/bin/agy").path,
                               "/opt/homebrew/bin/agy", "/usr/local/bin/agy"] +
            (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { String($0) + "/agy" }
        if executablePaths.contains(where: files.isExecutableFile(atPath:)) {
            providers.append("Antigravity")
        }
        return providers
    }

    static func newlyDetected(_ detected: [String], seen: Set<String>) -> [String] {
        var unique = seen
        return detected.filter { unique.insert($0).inserted }
    }
}
