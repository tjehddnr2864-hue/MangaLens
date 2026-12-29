import Foundation
import SafariServices

/// background.js의 sendNativeMessage를 받는다. 요청 하나에 응답 하나를 돌려준다.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]

        Task.detached(priority: .userInitiated) {
            let reply: [String: Any]
            do { reply = try await Self.respond(to: message) } catch { reply = ["error": error.localizedDescription] }
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: reply]
            context.completeRequest(returningItems: [response], completionHandler: nil)
        }
    }

    private static func respond(to message: [String: Any]) async throws -> [String: Any] {
        func text(_ name: String) throws -> String {
            guard let value = message[name] as? String, !value.isEmpty else { throw HandlerError("요청에 \(name)이(가) 없습니다.") }
            return value
        }
        switch message["action"] as? String {
        case "device":
            #if os(macOS)
            let phone = false
            #else
            let phone = true
            #endif
            return ["memoryGB": Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded()), "phone": phone]
        case "keys": // 저장 여부만 알려 준다.
            let custom = (message["custom"] as? [String] ?? []).filter(KeyStore.isCustom)
            return Dictionary(custom.map { ($0, KeyStore.read($0) != nil) }) { first, _ in first }
        case "key":
            return ["key": KeyStore.read(try text("provider")) ?? ""]
        case "saveKey":
            try KeyStore.save(try text("key"), for: try text("provider"))
            return ["ok": true]
        case "deleteKey":
            try KeyStore.delete(try text("provider"))
            return ["ok": true]
        case "read": return try await PageService.read(message)
        case "warm":
            try await PageService.warm()
            return ["ok": true]
        case "erase": return try PageService.erase(message)
        default:
            throw HandlerError("알 수 없는 요청입니다.")
        }
    }
}

struct HandlerError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
