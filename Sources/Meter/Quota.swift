import Foundation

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

    static func refreshClaude() -> QuotaSnapshot? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root = home.appendingPathComponent("Library/Application Support/Claude/claude-code")
        let desktopCLI = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.path.hasSuffix("/claude.app/Contents/MacOS/claude") }
            .sorted { $0.path.compare($1.path, options: .numeric) == .orderedDescending } ?? []
        let candidates = [home.appendingPathComponent(".local/bin/claude"),
                          URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
                          URL(fileURLWithPath: "/usr/local/bin/claude")] + desktopCLI
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            return nil
        }
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.arguments = ["--strict-mcp-config", "--settings",
                             #"{"remoteControlAtStartup":false,"disableAllHooks":true}"#,
                             "--tools", "", "--no-session-persistence", "-p", "/usage"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        guard (try? process.run()) != nil else { return nil }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        timeout.cancel()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let report = String(data: data, encoding: .utf8) else { return nil }
        return parseClaudeUsage(report, captured: Date())
    }

    static func parseClaudeUsage(_ report: String, captured: Date) -> QuotaSnapshot? {
        let pattern = #"(?m)^Current (session|week)(?: \(([^)]+)\))?: ([0-9]+(?:\.[0-9]+)?)% used(?: · resets ([^\r\n]+))?"#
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
