import Foundation
import Security

/// API 키를 macOS Keychain에만 저장한다.
public enum KeychainStore {
    private static let service = "MangaLensStudio API key"

    private static func query(_ providerID: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: providerID,
        ]
    }

    public static func read(_ providerID: String) -> String? {
        var item: CFTypeRef?
        let request = query(providerID).merging([
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]) { $1 }
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func save(_ key: String, for providerID: String) throws {
        try delete(providerID)
        let item = query(providerID).merging([
            kSecValueData: Data(key.utf8),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]) { $1 }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "KeychainStore", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Keychain에 키를 저장하지 못했습니다. (OSStatus \(status))",
            ])
        }
    }

    public static func delete(_ providerID: String) throws {
        let status = SecItemDelete(query(providerID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: "KeychainStore", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Keychain에서 키를 삭제하지 못했습니다. (OSStatus \(status))",
            ])
        }
    }
}
