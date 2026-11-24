import Foundation

@main
struct ProviderConnectionChecks {
    static func main() throws {
        let hex = "763130d84c49776efd42b69735e28d7ce6172d1f48470a28e9632348576b5c7eee0ea5"
        let characters = Array(hex)
        let bytes = stride(from: 0, to: characters.count, by: 2).map {
            UInt8(String(characters[$0...$0 + 1]), radix: 16)!
        }
        let decrypted = CursorSession.decrypt(Data(bytes), password: Data("meter-test-password".utf8))
        precondition(decrypted == Data("meter-test-session".utf8))
        precondition(CursorSession.decrypt(Data("v11invalid".utf8), password: Data()) == nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = root.appendingPathComponent("agy")
        let old = "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 1.1.0; exit 0; fi\nexit 99\n"
        try Data(old.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let rejected = QuotaSource.antigravityUsage(executableOverride: cli.path)
        precondition(rejected.snapshot == nil && rejected.message?.contains("1.1.11") == true)
        let payload = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[{"window":"weekly","remaining_fraction":0.75}]}]}}}"#
        let current = "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 1.2.11; exit 0; fi\n" +
            "test \"$1\" = -p && test \"$2\" = /usage || exit 98\n" +
            "printf '%s' '" + payload + "'\n"
        try Data(current.utf8).write(to: cli)
        let accepted = QuotaSource.antigravityUsage(executableOverride: cli.path)
        precondition(accepted.snapshot?.windows.first?.percent == 25 && accepted.message == nil)
        print("Cursor encrypted-session fixture and Antigravity version/report subprocess checks passed.")
    }
}
