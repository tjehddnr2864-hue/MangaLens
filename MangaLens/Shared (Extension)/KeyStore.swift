import Foundation
import Security

/// API 키는 Keychain에만 둔다. 확장의 storage나 웹페이지에는 넘기지 않는다.
enum KeyStore {
    /// 사용자가 요청 코드와 키로 연결한 업체의 이름. background.js가 주소에서 만든다.
    static func isCustom(_ provider: String) -> Bool {
        provider.range(of: "^custom-[a-z0-9]{1,16}$", options: .regularExpression) != nil
    }

    private static func query(_ provider: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "MangaLens API key", kSecAttrAccount: provider]
    }

    static func read(_ provider: String) -> String? {
        var item: CFTypeRef?
        let request = query(provider).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String, for provider: String) throws {
        guard isCustom(provider) else { throw HandlerError("모르는 서비스입니다: \(provider)") }
        try delete(provider)
        let item = query(provider).merging([kSecValueData: Data(key.utf8), kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 }
        try check(SecItemAdd(item as CFDictionary, nil))
    }

    static func delete(_ provider: String) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw HandlerError("키를 저장할 수 없습니다: \(SecCopyErrorMessageString(status, nil) as String? ?? String(status))")
        }
    }
}
