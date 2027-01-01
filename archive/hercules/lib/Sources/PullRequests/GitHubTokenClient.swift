import Dependencies
import DependenciesMacros
import Foundation
import Security

/// The user's optional personal access token for github.com, kept only in the macOS Keychain. Without
/// one, `gh` acts as whatever account it is logged in as. GitHub Enterprise Server hosts always use
/// that login: the token is never given as `GH_ENTERPRISE_TOKEN`.
@DependencyClient
public struct GitHubTokenClient: Sendable {
    /// The saved token, or `nil` when there is none or the Keychain can't be read.
    public var token: @Sendable () -> String? = { nil }
    /// Saves `token` over any saved one, or removes it with `nil`.
    public var setToken: @Sendable (_ token: String?) throws -> Void
}

extension GitHubTokenClient {
    /// The environment that gives a process Hercules's GitHub identity: `GH_TOKEN` when a token is
    /// saved, otherwise nothing, so `gh` uses its own login. The one place that identity is built.
    public func environment() -> [String: String] {
        guard let token = token() else { return [:] }
        return ["GH_TOKEN": token]
    }
}

extension GitHubTokenClient: DependencyKey {
    public static let liveValue = GitHubTokenClient(
        token: { Keychain.read() },
        setToken: { token in
            if let token { try Keychain.write(token) } else { try Keychain.delete() }
        }
    )

    /// Has no token, so `gh` runs as its own login.
    public static let testValue = GitHubTokenClient(
        token: { nil },
        setToken: { _ in }
    )

    public static let previewValue = testValue
}

extension DependencyValues {
    public var gitHubTokenClient: GitHubTokenClient {
        get { self[GitHubTokenClient.self] }
        set { self[GitHubTokenClient.self] = newValue }
    }
}

/// The token's generic-password item in the user's login Keychain.
private enum Keychain {
    static var item: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.kerador.hercules.github-token",
            kSecAttrAccount: "github.com",
        ]
    }

    static func read() -> String? {
        var query = item
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ token: String) throws {
        let data = Data(token.utf8)
        let status = SecItemUpdate(item as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        var attributes = item
        attributes[kSecValueData] = data
        attributes[kSecAttrLabel] = "Hercules GitHub token"
        try check(SecItemAdd(attributes as CFDictionary, nil))
    }

    static func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status != errSecItemNotFound else { return }
        try check(status)
    }

    private static func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        throw KeychainError(status: status)
    }
}

/// A Keychain call that failed.
public struct KeychainError: Error, LocalizedError, Equatable {
    public var status: OSStatus

    public var errorDescription: String? {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)."
        return "The Keychain refused: \(reason)"
    }
}
