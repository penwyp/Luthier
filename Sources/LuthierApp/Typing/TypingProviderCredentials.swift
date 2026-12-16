import Foundation
import Security

extension TypingProvider {
    enum Role: String, Sendable { case model, search }

    /// Use the same canonical URL for the outgoing request and for credential lookup.
    /// Leave the search path (including its trailing slash) intact; it's a complete URL.
    static func normalizeURL(_ raw: String, role: Role) throws -> String {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.utf8.count <= 2_048, !input.contains("%"), !input.contains("\\"),
              var parts = URLComponents(string: input, encodingInvalidCharacters: false),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              parts.port.map({ (1...65_535).contains($0) }) ?? true
        else { throw Failure("请输入完整地址，不能含账号、密码、查询参数或片段。") }
        let local = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        guard scheme == "https" || (scheme == "http" && local) else {
            throw Failure("远程服务请使用 HTTPS。仅本机回环地址允许 HTTP。")
        }
        parts.scheme = scheme
        if !host.contains(":") { parts.host = host }
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        if role == .model {
            var path = parts.path
            while path.hasSuffix("/") { path.removeLast() }
            guard !path.hasSuffix("/models"), !path.hasSuffix("/chat/completions") else {
                throw Failure("请填写模型服务的基础地址，例如 https://example.org/v1。")
            }
            parts.path = path
        }
        guard let url = parts.url, url.host != nil else { throw Failure("服务地址不可用。") }
        return url.absoluteString
    }

    static func validatedKey(_ raw: String) throws -> String {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.utf8.count <= 4_096,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure("请输入单行 API Key，无需 Bearer 前缀。")
        }
        return token
    }

    // Callers perform these synchronous Keychain operations off the main actor.
    // The password never enters the saved configuration or any JS response.
    private static func keyQuery(_ role: Role, url: String) throws -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Luthier.Typing.\(role.rawValue)",
            kSecAttrAccount as String: try normalizeURL(url, role: role)
        ]
    }

    static func hasKey(_ role: Role, url: String) -> Bool {
        guard var query = try? keyQuery(role, url: url) else { return false }
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        var attributes: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &attributes) == errSecSuccess
    }

    static func saveKey(_ raw: String, for role: Role, url: String) throws {
        let query = try keyQuery(role, url: url)
        let value = Data(try validatedKey(raw).utf8)
        var add = query
        add[kSecValueData as String] = value
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update = [kSecValueData as String: value]
            status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure("保存失败，请检查登录钥匙串权限。") }
    }

    static func deleteKey(_ role: Role, url: String) throws {
        let query = try keyQuery(role, url: url)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure("无法删除此地址的密钥，请检查登录钥匙串权限。")
        }
    }

    static func readKey(_ role: Role, url: String) throws -> String? {
        var query = try keyQuery(role, url: url)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let token = String(data: data, encoding: .utf8) else {
            throw Failure("无法读取 API Key，请检查登录钥匙串权限。")
        }
        return try validatedKey(token)
    }
}
