import Foundation

@main
struct ClaudeUsageChecks {
    static func main() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let installations = [
            ".vscode/extensions/anthropic.claude-code-2.1.300/resources/native-binary/claude",
            ".cursor/extensions/anthropic.claude-code-2.1.301/resources/native-binary/claude",
            ".nvm/versions/node/v22.0.0/bin/claude",
            ".npm-global/bin/claude",
            ".claude/local/claude",
            ".bun/bin/claude",
            ".local/share/fnm/node-versions/v22.0.0/installation/bin/claude",
            "custom/bin/claude"
        ]
        for path in installations {
            let file = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let discovered = QuotaSource.claudeExecutables(
            home: home, environment: ["PATH": home.appendingPathComponent("custom/bin").path]
        ).map { $0.resolvingSymlinksInPath().path }
        for path in installations {
            precondition(discovered.contains(home.appendingPathComponent(path).resolvingSymlinksInPath().path), "Missed \(path)")
        }
        let captured = ISO8601DateFormatter().date(from: "2026-11-20T01:00:00Z")!
        let reports = [
            "Current week (all models): 12% used · resets Nov 22 at 9pm (Asia/Manila)",
            "\u{1B}[32m  Current week (all models): 12% used · resets Nov 22 at 9pm (Asia/Manila)\u{1B}[0m",
            "Current session: 5.5% used\nCurrent week (Fable): 13% used"
        ]
        for report in reports {
            precondition(QuotaSource.parseClaudeUsage(report, captured: captured) != nil)
        }
        precondition(QuotaSource.parseClaudeUsage("Please sign in", captured: captured) == nil)
        precondition(QuotaSource.parseClaudeUsage("Last 7d · 30 requests", captured: captured) == nil)
        let failing = home.appendingPathComponent("failing-claude")
        let working = home.appendingPathComponent("working-claude")
        try Data("#!/bin/sh\necho 'Not logged in: secret-account-url' >&2\nexit 1\n".utf8).write(to: failing)
        try Data("#!/bin/sh\necho 'Current session: 17% used'\necho 'Current week (all models): 42% used'\n".utf8).write(to: working)
        for file in [failing, working] {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let disconnected = QuotaSource.claudeUsage(executables: [failing])
        precondition(disconnected.snapshot == nil)
        precondition(disconnected.message?.contains("reconnect automatically") == true)
        precondition(disconnected.message?.contains("secret-account-url") == false)
        let recovered = QuotaSource.claudeUsage(executables: [failing, working])
        precondition(recovered.message == nil)
        precondition(recovered.snapshot?.windows.map(\.percent) == [17, 42])
        print("Claude install discovery and usage parsing passed.")
    }
}
