import Foundation

@main
struct CloudUpdateChecks {
    static func main() throws {
        let digest = "sha256:" + String(repeating: "a", count: 64)
        func metadata(_ tag: String = "v9.2.1", digest: String? = digest,
                      asset: String = "Meter-9.2.1-universal.dmg") throws -> Data {
            var record: [String: Any] = ["name": asset]
            if let digest { record["digest"] = digest }
            return try JSONSerialization.data(withJSONObject: ["tag_name": tag, "assets": [record]])
        }
        let release = try CloudUpdates.selectRelease(metadata(), current: "9.2.0")
        precondition(release?.version == "9.2.1" && release?.digest == digest)
        let sameVersion = try CloudUpdates.selectRelease(metadata(), current: "9.2.1")
        let newerInstalled = try CloudUpdates.selectRelease(metadata(), current: "10.0.0")
        precondition(sameVersion == nil && newerInstalled == nil)
        for fixture in [try metadata("v../9.2.1"), try metadata(digest: nil),
                        try metadata(digest: "sha256:bad"), try metadata(asset: "../../Meter.app")] {
            do {
                _ = try CloudUpdates.selectRelease(fixture, current: "0.0.0")
                fatalError("Invalid release was accepted")
            } catch {}
        }
        for address in ["https://api.github.com/repos/bbxrc/meter/releases/latest",
                        "https://github.com/bbxrc/meter/releases/download/v9.2.1/Meter-9.2.1-arm64.dmg",
                        "https://release-assets.githubusercontent.com/example"] {
            precondition(CloudUpdates.trustedUpdateURL(URL(string: address)!))
        }
        for address in ["http://github.com/example", "https://github.com.evil.example/file",
                        "https://evil.example/file", "https://token@github.com/file",
                        "https://github.com:8443/file", "file:///tmp/installer.dmg"] {
            precondition(!CloudUpdates.trustedUpdateURL(URL(string: address)!))
        }
        print("Update version, checksum metadata, architecture and redirect policy checks passed.")

        if CommandLine.arguments.contains("--live") {
            guard let latest = try CloudUpdates.check(current: "0.0.0") else {
                fatalError("Public update check returned no release")
            }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("meter-ota-test-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let target = directory.appendingPathComponent("Meter.app")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/Applications/Meter.app"), to: target)
            let executable = target.appendingPathComponent("Contents/MacOS/Meter")
            let original = try Data(contentsOf: executable)
            do {
                let corrupt = MeterRelease(version: latest.version, asset: latest.asset,
                                           digest: "sha256:" + String(repeating: "0", count: 64))
                try CloudUpdates.install(corrupt, into: target, relaunch: false)
                fatalError("A mismatched installer checksum was accepted")
            } catch {
                guard error.localizedDescription.contains("checksum did not match") else { throw error }
                let unchanged = try Data(contentsOf: executable)
                precondition(unchanged == original)
                print("Mismatched checksum rejected without changing the app.")
            }
            try CloudUpdates.install(latest, into: target, relaunch: false)
            let info = try PropertyListSerialization.propertyList(
                from: Data(contentsOf: target.appendingPathComponent("Contents/Info.plist")), format: nil
            ) as! [String: Any]
            precondition(info["CFBundleShortVersionString"] as? String == latest.version)
            print("Unauthenticated update check, DMG download, checksum, Developer ID, Gatekeeper and isolated replacement passed for \(latest.version).")
        }
    }
}
