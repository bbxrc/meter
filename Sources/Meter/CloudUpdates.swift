import AppKit
import CryptoKit
import Darwin
import Foundation

struct MeterRelease {
    let version: String
    let asset: String
    let digest: String
}

enum CloudUpdates {
    private static let repo = "bbxrc/meter"
    private static let bundleID = "local.meter.app"
    private static let developerTeam = "XGMVRF5MFT"

    static var installedVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static func check(current: String = installedVersion) throws -> MeterRelease? {
        struct Release: Decodable {
            struct Asset: Decodable {
                let name: String
                let digest: String?
            }
            let tag_name: String
            let assets: [Asset]
        }
        let data = try runGitHub(["api", "--hostname", "github.com", "repos/\(repo)/releases/latest"])
        let release = try JSONDecoder().decode(Release.self, from: data)
        let tag = release.tag_name
        let version = String(tag.dropFirst())
        guard tag.hasPrefix("v"), version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else {
            throw UpdateError("The GitHub release has an invalid version.")
        }
        guard version.compare(current, options: .numeric) == .orderedDescending else { return nil }
        #if arch(arm64)
        let names = ["Meter-\(version)-arm64.dmg", "Meter-\(version)-universal.dmg"]
        #else
        let names = ["Meter-\(version)-universal.dmg"]
        #endif
        guard let asset = names.compactMap({ name in release.assets.first { $0.name == name } }).first,
              let digest = asset.digest,
              digest.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil else {
            throw UpdateError("This release has no verified Meter installer for this Mac.")
        }
        return MeterRelease(version: version, asset: asset.name, digest: digest)
    }

    static func install(_ release: MeterRelease, into installed: URL = Bundle.main.bundleURL,
                        relaunch: Bool = true) throws {
        let files = FileManager.default
        let installed = installed.resolvingSymlinksInPath()
        let parent = installed.deletingLastPathComponent()
        guard installed.pathExtension == "app", Bundle(url: installed)?.bundleIdentifier == bundleID,
              files.isWritableFile(atPath: parent.path) else {
            throw UpdateError("Move Meter to a writable Applications folder before updating.")
        }
        let stage = parent.appendingPathComponent(".meter-update-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        var preserveRecoveryCopy = false
        defer { if !preserveRecoveryCopy { try? files.removeItem(at: stage) } }

        _ = try runGitHub(["release", "download", "v\(release.version)", "--repo", "github.com/\(repo)",
                           "--pattern", release.asset, "--dir", stage.path])
        let image = stage.appendingPathComponent(release.asset)
        let checksum = try SHA256.hash(data: Data(contentsOf: image, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        guard "sha256:" + checksum == release.digest else {
            throw UpdateError("The installer checksum did not match GitHub.")
        }

        let mount = stage.appendingPathComponent("volume", isDirectory: true)
        try files.createDirectory(at: mount, withIntermediateDirectories: false)
        _ = try run("/usr/bin/hdiutil", ["attach", image.path, "-readonly", "-nobrowse", "-mountpoint", mount.path])
        let stagedApp = stage.appendingPathComponent("Meter.app")
        do {
            defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path]) }
            try files.copyItem(at: mount.appendingPathComponent("Meter.app"), to: stagedApp)
        }
        guard let bundle = Bundle(url: stagedApp), bundle.bundleIdentifier == bundleID,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == release.version else {
            throw UpdateError("The downloaded app does not match this release.")
        }
        let requirement = "=anchor apple generic and identifier \"\(bundleID)\" and " +
            "certificate leaf[subject.OU] = \"\(developerTeam)\" and " +
            "certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        _ = try run("/usr/bin/codesign", ["--verify", "--strict", "--all-architectures",
                                        "-R", requirement, stagedApp.path])
        _ = try run("/usr/sbin/spctl", ["--assess", "--type", "execute", stagedApp.path])
        try swap(installed, stagedApp)

        if relaunch {
            do {
                let helper = Process()
                helper.executableURL = URL(fileURLWithPath: "/bin/sh")
                helper.arguments = ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open -n "$2""#,
                                    "meter-relaunch", String(ProcessInfo.processInfo.processIdentifier), installed.path]
                helper.standardInput = FileHandle.nullDevice
                helper.standardOutput = FileHandle.nullDevice
                helper.standardError = FileHandle.nullDevice
                try helper.run()
            } catch {
                do {
                    try swap(installed, stagedApp)
                } catch {
                    preserveRecoveryCopy = true
                    throw UpdateError("Meter could not restore the previous app. Its recovery copy is in \(stage.path).")
                }
                throw UpdateError("Meter could not restart after the update.")
            }
        }
    }

    private static func swap(_ first: URL, _ second: URL) throws {
        let result = first.withUnsafeFileSystemRepresentation { from in
            second.withUnsafeFileSystemRepresentation { to in
                renameatx_np(AT_FDCWD, from, AT_FDCWD, to, UInt32(RENAME_SWAP))
            }
        }
        guard result == 0 else {
            throw UpdateError("Meter could not replace the app. Check permissions in its Applications folder.")
        }
    }

    private static func runGitHub(_ arguments: [String]) throws -> Data {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", home + "/.local/bin/gh"]
        guard let gh = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw UpdateError("Install GitHub CLI (gh) and sign in with access to bbxrc/meter.")
        }
        var environment = ProcessInfo.processInfo.environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_HOST"] = "github.com"
        do {
            return try run(gh, arguments, environment: environment, timeout: 60)
        } catch {
            throw UpdateError("Could not reach Meter’s private release. Check your connection and GitHub CLI sign-in.")
        }
    }

    @discardableResult
    private static func run(_ executable: String, _ arguments: [String],
                            environment: [String: String]? = nil, timeout: TimeInterval = 25) throws -> Data {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        let cutoff = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: cutoff)
        defer { cutoff.cancel() }
        let result = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError("Update verification failed at \(URL(fileURLWithPath: executable).lastPathComponent).")
        }
        return result
    }

    private struct UpdateError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
