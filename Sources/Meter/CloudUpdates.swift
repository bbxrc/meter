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
        let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
        let data = try fetch(url, maximumBytes: 2 * 1024 * 1024)
        return try selectRelease(data, current: current)
    }

    static func selectRelease(_ data: Data, current: String) throws -> MeterRelease? {
        struct Release: Decodable {
            struct Asset: Decodable {
                let name: String
                let digest: String?
            }
            let tag_name: String
            let assets: [Asset]
        }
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

        let image = stage.appendingPathComponent(release.asset)
        guard release.version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              ["Meter-\(release.version)-arm64.dmg", "Meter-\(release.version)-universal.dmg"].contains(release.asset),
              let download = URL(string: "https://github.com/\(repo)/releases/download/v\(release.version)/\(release.asset)") else {
            throw UpdateError("The installer address is invalid.")
        }
        try fetch(download, maximumBytes: 128 * 1024 * 1024).write(to: image, options: .atomic)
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

    static func trustedUpdateURL(_ url: URL) -> Bool {
        let hosts: Set<String> = ["api.github.com", "github.com", "release-assets.githubusercontent.com",
                                  "objects.githubusercontent.com", "github-releases.githubusercontent.com"]
        return url.scheme == "https" && url.user == nil && url.password == nil &&
            (url.port == nil || url.port == 443) && hosts.contains(url.host?.lowercased() ?? "")
    }

    private static func fetch(_ url: URL, maximumBytes: Int) throws -> Data {
        guard trustedUpdateURL(url) else { throw UpdateError("The update address is not trusted.") }
        let receiver = DownloadReceiver(maximumBytes: maximumBytes)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Meter/\(installedVersion)", forHTTPHeaderField: "User-Agent")
        if url.host == "api.github.com" {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        session.dataTask(with: request).resume()
        guard receiver.finished.wait(timeout: .now() + 125) == .success else {
            throw UpdateError("The update download timed out. Check your connection and try again.")
        }
        if let error = receiver.failure { throw error }
        return receiver.data
    }

    private final class DownloadReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let finished = DispatchSemaphore(value: 0)
        let maximumBytes: Int
        // URLSession calls these delegates serially; the semaphore publishes their result.
        var data = Data()
        var failure: Error?
        init(maximumBytes: Int) { self.maximumBytes = maximumBytes }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, CloudUpdates.trustedUpdateURL(url) else {
                failure = UpdateError("GitHub redirected the update to an untrusted address.")
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode
                failure = UpdateError(code == 403 || code == 429
                    ? "GitHub temporarily limited update requests. Try again later."
                    : "Could not download Meter’s public update. Check your connection and try again.")
                completionHandler(.cancel)
                return
            }
            guard response.expectedContentLength <= Int64(maximumBytes) else {
                failure = UpdateError("The update response exceeded the download limit.")
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            guard chunk.count <= maximumBytes - data.count else {
                failure = UpdateError("The update response exceeded the download limit.")
                dataTask.cancel()
                return
            }
            data.append(chunk)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if failure == nil, error != nil {
                failure = UpdateError("Could not reach GitHub for Meter’s update. Check your connection and try again.")
            }
            finished.signal()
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
