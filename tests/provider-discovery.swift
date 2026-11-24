import Foundation

@main
struct ProviderDiscoveryChecks {
    static func main() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let paths = [".gemini/oauth_creds.json", ".grok/auth.json",
                     "Library/Application Support/Cursor/User/globalStorage/state.vscdb"]
        for path in paths {
            let url = home.appendingPathComponent(path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: url)
        }
        let detected = ProviderDiscovery.availableIDs(home: home, environment: [:])
        for id in ["Gemini", "Grok", "Cursor"] { precondition(detected.contains(id)) }
        precondition(ProviderDiscovery.newlyDetected(["Gemini", "Cursor", "Gemini"], seen: ["Gemini"]) == ["Cursor"])
        precondition(ProviderDiscovery.newlyDetected(detected, seen: Set(detected)).isEmpty)
        print("Local provider discovery and disabled-provider preservation passed.")
    }
}
