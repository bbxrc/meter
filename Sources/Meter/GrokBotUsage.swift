import Foundation

extension QuotaSource {
    static func grokBotSnapshot() -> QuotaSnapshot? {
        struct Cache: Decodable {
            struct Value: Decodable {
                struct Reading: Decodable {
                    struct Usage: Decodable {
                        let percentUsed: Double
                        let nextResetMs: Double?
                        let grokPlanLabel: String?
                    }
                    let usage: Usage
                    let readAtMs: Double
                }
                let reading: Reading
                let expiresAtMs: Double
            }
            let value: Value
        }

        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Grok Bot/sand-client-persistence")
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
                                                                        includingPropertiesForKeys: nil) else { return nil }
        let caches = files.filter { file in
            guard file.pathExtension == "blob", let key = decodeBase32(file.deletingPathExtension().lastPathComponent) else {
                return false
            }
            return key.hasPrefix("sand.client.slice.account.") && key.hasSuffix(".weekly-usage.cache")
        }
        // An ambiguous account cache cannot be attributed to the current account.
        guard caches.count == 1, let file = caches.first,
              let data = try? Data(contentsOf: file), data.count < 65536,
              let cache = try? JSONDecoder().decode(Cache.self, from: data),
              cache.value.expiresAtMs / 1000 > Date().timeIntervalSince1970 else { return nil }

        let reading = cache.value.reading
        return QuotaSnapshot(
            windows: [QuotaWindow(usedPercent: reading.usage.percentUsed, windowDurationMins: 10080,
                                  resetsAt: reading.usage.nextResetMs.map { $0 / 1000 })],
            captured: Date(timeIntervalSince1970: reading.readAtMs / 1000),
            plan: reading.usage.grokPlanLabel
        )
    }

    private static func decodeBase32(_ name: String) -> String? {
        var bytes: [UInt8] = []
        var buffer = 0
        var bits = 0
        for byte in name.lowercased().utf8 {
            let value: Int
            switch byte {
            case 97...122: value = Int(byte) - 97
            case 50...55: value = Int(byte) - 24
            default: return nil
            }
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8(buffer >> bits))
                buffer &= (1 << bits) - 1
            }
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}
