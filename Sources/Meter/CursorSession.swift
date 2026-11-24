import Foundation
import CommonCrypto
import Security
import LocalAuthentication

enum CursorSession {
    static func decode(_ stored: String) -> String? {
        let prefix = "cursor-safe-storage:v1:"
        guard stored.hasPrefix(prefix) else { return stored }
        guard let encrypted = Data(base64Encoded: String(stored.dropFirst(prefix.count))) else { return nil }
        for account in ["Cursor Key", "Cursor"] {
            let context = LAContext()
            context.interactionNotAllowed = true
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "Cursor Safe Storage",
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
                kSecUseAuthenticationContext as String: context
            ]
            var value: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
                  let password = value as? Data,
                  let plain = decrypt(encrypted, password: password),
                  let token = String(data: plain, encoding: .utf8) else { continue }
            return token
        }
        return nil
    }

    static func decrypt(_ encrypted: Data, password: Data) -> Data? {
        guard encrypted.starts(with: Data("v10".utf8)), encrypted.count > 3,
              (encrypted.count - 3).isMultiple(of: kCCBlockSizeAES128) else { return nil }
        let salt = Data("saltysalt".utf8)
        var key = Data(count: kCCKeySizeAES128)
        let keyLength = key.count
        let derived = key.withUnsafeMutableBytes { output in
            password.withUnsafeBytes { input in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                        input.bindMemory(to: Int8.self).baseAddress, password.count,
                                        saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                        output.bindMemory(to: UInt8.self).baseAddress, keyLength)
                }
            }
        }
        guard derived == kCCSuccess else { return nil }
        let payload = Data(encrypted.dropFirst(3))
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var result = Data(count: payload.count + kCCBlockSizeAES128)
        let capacity = result.count
        var length = 0
        let status = result.withUnsafeMutableBytes { output in
            payload.withUnsafeBytes { input in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, keyLength, ivBytes.baseAddress, input.baseAddress,
                                payload.count, output.baseAddress, capacity, &length)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        result.count = length
        return result
    }
}
