import Foundation
import Darwin

extension QuotaSource {
    static func parseAntigravity(_ data: Data, captured: Date = Date()) -> QuotaSnapshot? {
        struct Report: Decodable {
            struct Command: Decodable {
                struct Payload: Decodable {
                    struct Group: Decodable {
                        struct Bucket: Decodable {
                            let name: String?
                            let window: String?
                            let remaining_fraction: Double?
                            let reset_time: String?
                        }
                        let name: String
                        let buckets: [Bucket]
                    }
                    let groups: [Group]
                }
                let name: String
                let data: Payload
            }
            let status: String
            let command: Command
        }
        guard let report = try? JSONDecoder().decode(Report.self, from: data),
              report.status == "SUCCESS", report.command.name == "usage" else { return nil }
        let windows = report.command.data.groups.flatMap { group in
            group.buckets.compactMap { bucket -> QuotaWindow? in
                guard let remaining = bucket.remaining_fraction, remaining.isFinite,
                      (0...1).contains(remaining) else { return nil }
                let minutes: Int
                switch bucket.window?.lowercased() {
                case "weekly", "7d": minutes = 10080
                case "5h", "five_hour": minutes = 300
                default: minutes = 0
                }
                let date = bucket.reset_time.flatMap { text -> Date? in
                    let formatter = ISO8601DateFormatter()
                    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    guard let date = formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text),
                          date.timeIntervalSince1970 > 0 else { return nil }
                    return date
                }
                let cadence = minutes == 10080 ? "Weekly" : minutes == 300 ? "5 hours" : bucket.name ?? "Quota"
                return QuotaWindow(usedPercent: (1 - remaining) * 100, windowDurationMins: minutes,
                                   resetsAt: date?.timeIntervalSince1970, label: group.name + " · " + cadence)
            }
        }
        return windows.isEmpty ? nil : QuotaSnapshot(windows: windows, captured: captured)
    }

    static func antigravityUsage(executableOverride: String? = nil) -> ClaudeResult {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = (executableOverride.map { [$0] } ?? []) + ["/opt/homebrew/bin/agy", "/usr/local/bin/agy",
                     home.appendingPathComponent(".local/bin/agy").path] +
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
                .filter { $0.hasPrefix("/") }.map { String($0) + "/agy" }
        guard let executable = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            return ClaudeResult(snapshot: nil, message: "Install Antigravity CLI and sign in with agy on this Mac, then refresh Meter.")
        }
        let files = FileManager.default
        let temporary = files.temporaryDirectory.appendingPathComponent("meter-agy-" + UUID().uuidString)
        do {
            try files.createDirectory(at: temporary, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: temporary) }
            // An unattended quota refresh must not open a browser sign-in window.
            for name in ["open", "xdg-open", "browser"] {
                let launcher = temporary.appendingPathComponent(name)
                try Data("#!/bin/sh\nexit 1\n".utf8).write(to: launcher)
                try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
            }
            let version = Process()
            version.executableURL = URL(fileURLWithPath: executable)
            version.arguments = ["--version"]
            version.standardInput = FileHandle.nullDevice
            version.standardError = FileHandle.nullDevice
            let versionOutput = Pipe()
            version.standardOutput = versionOutput
            try version.run()
            let versionCutoff = DispatchWorkItem { if version.isRunning { kill(version.processIdentifier, SIGKILL) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: versionCutoff)
            let versionData = versionOutput.fileHandleForReading.readDataToEndOfFile()
            versionCutoff.cancel()
            version.waitUntilExit()
            let text = String(data: versionData, encoding: .utf8) ?? ""
            let pattern = #"\b[0-9]+\.[0-9]+\.[0-9]+\b"#
            guard version.terminationStatus == 0, let range = text.range(of: pattern, options: .regularExpression),
                  String(text[range]).compare("1.1.11", options: .numeric) != .orderedAscending else {
                return ClaudeResult(snapshot: nil, message: "Update Antigravity CLI to 1.1.11 or later for automatic quota reports.")
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["-p", "/usage", "--output-format", "json"]
            process.currentDirectoryURL = temporary
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = temporary.path + ":" + URL(fileURLWithPath: executable).deletingLastPathComponent().path +
                ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            environment["BROWSER"] = temporary.appendingPathComponent("browser").path
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let cutoff = DispatchWorkItem {
                if process.isRunning { process.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: cutoff)
            var bytes = Data()
            while true {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                bytes.append(chunk)
                if bytes.count > 1_048_576 { process.terminate(); break }
            }
            cutoff.cancel()
            if process.isRunning && bytes.count > 1_048_576 { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            if process.terminationStatus == 0, bytes.count <= 1_048_576,
               let snapshot = parseAntigravity(bytes) {
                return ClaudeResult(snapshot: snapshot, message: nil)
            }
        } catch {
            return ClaudeResult(snapshot: nil, message: "Couldn’t start Antigravity’s quota reader.")
        }
        return ClaudeResult(snapshot: nil, message: "Antigravity did not return quotas. Update agy, sign in there, and check /usage before refreshing Meter.")
    }
}
