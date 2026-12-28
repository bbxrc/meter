import Foundation
import Darwin

struct QuotaWindow: Codable {
    let usedPercent: Double
    let windowDurationMins: Int
    let resetsAt: Double?
    var label: String? = nil

    var percent: Int { Int(usedPercent.clamped(to: 0...100).rounded()) }
    var title: String {
        if let label { return label }
        switch windowDurationMins {
        case 300: return "5 hours"
        case 10080: return "Weekly"
        default: return "\(windowDurationMins) min"
        }
    }

    var reset: Date? { resetsAt.map(Date.init(timeIntervalSince1970:)) }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

struct QuotaSnapshot: Codable {
    let windows: [QuotaWindow]
    let captured: Date
    var plan: String? = nil
}

enum QuotaSource {
    static var claudeFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Meter/claude-usage.json")
    }

    static func claudeSnapshot() -> QuotaSnapshot? {
        guard let data = try? Data(contentsOf: claudeFile) else { return nil }
        return try? JSONDecoder().decode(QuotaSnapshot.self, from: data)
    }

    static func captureClaude(to destination: URL = claudeFile) {
        struct Input: Decodable {
            struct Window: Decodable {
                let used_percentage: Double
                let resets_at: Double?
            }
            struct Limits: Decodable {
                let five_hour: Window?
                let seven_day: Window?
            }
            let rate_limits: Limits?
        }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let input = try? JSONDecoder().decode(Input.self, from: data) else { return }
        let windows = [(input.rate_limits?.five_hour, 300), (input.rate_limits?.seven_day, 10080)].compactMap { window, minutes -> QuotaWindow? in
            guard let value = window, value.used_percentage.isFinite else { return nil }
            return QuotaWindow(usedPercent: value.used_percentage, windowDurationMins: minutes, resetsAt: value.resets_at)
        }
        guard !windows.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let snapshot = QuotaSnapshot(windows: windows, captured: Date())
            try JSONEncoder().encode(snapshot).write(to: destination, options: .atomic)
            print(windows.map { "\($0.title) \($0.percent)%" }.joined(separator: " · "))
        } catch {
            fputs("Meter could not save Claude usage.\n", stderr)
        }
    }

    static func claudeExecutables(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        let files = FileManager.default
        var paths = [home.appendingPathComponent(".local/bin/claude"),
                     home.appendingPathComponent(".claude/local/claude"),
                     home.appendingPathComponent(".bun/bin/claude"),
                     URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
                     URL(fileURLWithPath: "/usr/local/bin/claude")]
        for path in (environment["PATH"] ?? "").split(separator: ":") where path.hasPrefix("/") {
            paths.append(URL(fileURLWithPath: String(path)).appendingPathComponent("claude"))
        }
        let roots = [
            ("Library/Application Support/Claude/claude-code", "/claude.app/Contents/MacOS/claude"),
            (".vscode/extensions", "/resources/native-binary/claude"),
            (".cursor/extensions", "/resources/native-binary/claude"),
            (".nvm/versions/node", "/bin/claude"),
            (".local/share/fnm/node-versions", "/installation/bin/claude"),
            (".npm-global", "/bin/claude"),
            (".volta/bin", "/claude")
        ]
        for (root, suffix) in roots {
            let found = files.enumerator(at: home.appendingPathComponent(root),
                                         includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }
                .filter { $0.path.hasSuffix(suffix) && files.isExecutableFile(atPath: $0.path) }
                .sorted { $0.path.compare($1.path, options: .numeric) == .orderedDescending } ?? []
            paths.append(contentsOf: found)
        }
        var seen = Set<String>()
        return paths.filter {
            files.isExecutableFile(atPath: $0.path) && seen.insert($0.resolvingSymlinksInPath().path).inserted
        }
    }

    struct ClaudeResult {
        let snapshot: QuotaSnapshot?
        let message: String?
    }

    static func refreshClaude() -> QuotaSnapshot? {
        claudeUsage().snapshot
    }

    static func claudeUsage(executables: [URL]? = nil) -> ClaudeResult {
        let candidates = executables ?? claudeExecutables()
        guard !candidates.isEmpty else {
            return ClaudeResult(snapshot: nil, message: "Install Claude Code, then sign in on this Mac. Claude chat alone does not provide Meter with a usage reader.")
        }
        var environment = ProcessInfo.processInfo.environment
        let directories = candidates.map { $0.deletingLastPathComponent().path } +
            ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        environment["PATH"] = (directories + [environment["PATH"] ?? ""]).joined(separator: ":")
        // Each CLI authenticates through its own supported sign-in.
        let deadline = Date().addingTimeInterval(45)
        var failure = "Claude Code did not return readable subscription quotas. Meter will retry automatically. Check that Claude Code is up to date and signed in to a Claude subscription on this Mac."
        for executable in candidates.prefix(4) {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            let process = Process()
            process.executableURL = executable
            process.environment = environment
            process.currentDirectoryURL = FileManager.default.temporaryDirectory
            process.arguments = ["--strict-mcp-config", "--settings",
                                 #"{"remoteControlAtStartup":false,"disableAllHooks":true}"#,
                                 "--tools", "", "--no-session-persistence", "-p", "/usage"]
            process.standardInput = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            // Drain both streams together so a CLI error cannot block on a full stderr pipe.
            process.standardError = output
            guard (try? process.run()) != nil else { continue }
            let timeout = DispatchWorkItem {
                if process.isRunning { process.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + min(20, remaining), execute: timeout)
            let data = output.fileHandleForReading.readDataToEndOfFile()
            timeout.cancel()
            process.waitUntilExit()
            let report = String(data: data, encoding: .utf8) ?? ""
            if process.terminationStatus == 0,
               let snapshot = parseClaudeUsage(report, captured: Date()) {
                return ClaudeResult(snapshot: snapshot, message: nil)
            }
            // Never display raw CLI output: it can contain account details or sign-in URLs.
            let status = report.lowercased()
            if ["not logged in", "please log in", "please sign in", "authentication required", "run /login"].contains(where: status.contains) {
                failure = "Claude Code needs sign-in on this Mac. Sign in once in Claude Code; Meter will reconnect automatically."
            } else if status.contains("unknown option") || status.contains("unknown command") {
                failure = "This Claude Code version cannot provide background usage. Update Claude Code on this Mac; Meter will reconnect automatically."
            } else if process.terminationReason == .uncaughtSignal {
                failure = "Claude Code’s usage request timed out or stopped. Meter will retry automatically, including after network reconnection."
            }
        }
        return ClaudeResult(snapshot: nil, message: failure)
    }

    static func parseClaudeUsage(_ report: String, captured: Date) -> QuotaSnapshot? {
        let pattern = #"(?mi)^\h*Current\h+(session|week)(?: \(([^)]+)\))?:\h*([0-9]+(?:\.[0-9]+)?)% used(?: · resets ([^\r\n]+))?"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        let report = report.replacingOccurrences(of: "\u{1B}" + #"\[[0-9;]*m"#, with: "", options: .regularExpression)
        let source = report as NSString
        let windows = expression.matches(in: report, range: NSRange(location: 0, length: source.length))
            .compactMap { match -> QuotaWindow? in
                func field(_ index: Int) -> String? {
                    let range = match.range(at: index)
                    return range.location == NSNotFound ? nil : source.substring(with: range)
                }
                guard let value = field(3).flatMap(Double.init), value.isFinite else { return nil }
                let minutes = field(1) == "session" ? 300 : 10080
                let model = field(2).flatMap { $0.lowercased() == "all models" ? nil : $0 }
                let reset = field(4).flatMap { parseClaudeReset($0, captured: captured) }
                return QuotaWindow(usedPercent: value, windowDurationMins: minutes,
                                   resetsAt: reset?.timeIntervalSince1970,
                                   label: model.map { "Weekly · \($0)" })
            }
        return windows.isEmpty ? nil : QuotaSnapshot(windows: windows, captured: captured)
    }

    private static func parseClaudeReset(_ text: String, captured: Date) -> Date? {
        let parts = text.components(separatedBy: " (")
        let zone = parts.dropFirst().first.flatMap { TimeZone(identifier: String($0.dropLast())) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .autoupdatingCurrent
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let year = calendar.component(.year, from: captured)
        for format in ["yyyy MMM d 'at' ha", "yyyy MMM d 'at' h:mma", "yyyy MMM d 'at' HH:mm",
                       "yyyy MMM d, ha", "yyyy MMM d, h:mma", "yyyy MMM d, HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: "\(year) \(parts[0])") {
                if date.timeIntervalSince(captured) < -180 * 86400 {
                    return calendar.date(byAdding: .year, value: 1, to: date)
                }
                return date
            }
        }
        return nil
    }

    static func codexSnapshot() -> QuotaSnapshot? {
        struct Reply: Decodable {
            struct Limits: Decodable {
                struct Windows: Decodable {
                    let primary: QuotaWindow?
                    let secondary: QuotaWindow?
                    let planType: String?
                }
                let rateLimits: Windows?
            }
            let id: Int?
            let result: Limits?
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                          "/Applications/Codex.app/Contents/Resources/codex",
                          home + "/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        guard let executable = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server", "--listen", "stdio://"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
            defer {
                timeout.cancel()
                try? input.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
            }
            func send(_ line: String) throws {
                try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
            }
            try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"meter","version":"0.1.0"}}}"#)
            var pending = Data()
            while true {
                let bytes = output.fileHandleForReading.availableData
                guard !bytes.isEmpty else { return nil }
                pending.append(bytes)
                while let end = pending.firstIndex(of: 10) {
                    let line = pending.prefix(upTo: end)
                    pending.removeSubrange(...end)
                    guard let reply = try? JSONDecoder().decode(Reply.self, from: line) else { continue }
                    switch reply.id {
                    case 1:
                        try send(#"{"method":"initialized"}"#)
                        try send(#"{"id":2,"method":"account/rateLimits/read"}"#)
                    case 2:
                        guard let limits = reply.result?.rateLimits else { return nil }
                        let windows = [limits.primary, limits.secondary].compactMap { $0 }
                        return windows.isEmpty ? nil : QuotaSnapshot(windows: windows, captured: Date(), plan: limits.planType?.capitalized)
                    default: break
                    }
                }
                guard pending.count < 2_000_000 else { return nil }
            }
        } catch {
            return nil
        }
    }
}

extension QuotaSnapshot {
    func tightestWindow(at now: Date) -> QuotaWindow? {
        windows.filter { ($0.reset ?? .distantFuture) > now }
            .max { $0.usedPercent < $1.usedPercent }
    }

    func recentUsage(for window: QuotaWindow, history: [QuotaSnapshot]) -> (points: Int, minutes: Int)? {
        guard let reset = window.reset, reset > captured else { return nil }
        for sample in history {
            let age = captured.timeIntervalSince(sample.captured)
            guard (15 * 60...60 * 60).contains(age),
                  let earlier = sample.windows.first(where: {
                      $0.title == window.title && $0.windowDurationMins == window.windowDurationMins &&
                          $0.resetsAt == window.resetsAt
                  }) else { continue }
            let change = Int((window.usedPercent - earlier.usedPercent).rounded())
            guard change > 0 else { return nil }
            return (change, Int((age / 60).rounded()))
        }
        return nil
    }
}
