import Foundation
import Security

public protocol SecretStore: AnyObject {
    func get(_ name: String) -> Data?
    func set(_ name: String, _ value: Data?)
}

public final class KeychainStore: SecretStore {
    private let service = "local.deskbar"
    public init() {}
    private func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
    }
    public func get(_ name: String) -> Data? {
        var q = query(name)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    public func set(_ name: String, _ value: Data?) {
        SecItemDelete(query(name) as CFDictionary)
        guard let value else { return }
        var q = query(name)
        q[kSecValueData] = value
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}

/// For automated tests with DESKBAR_DIR only. The app itself always uses the Keychain.
public final class FileSecretStore: SecretStore {
    private let folder: URL
    public init(_ folder: URL) { self.folder = folder }
    private func url(_ name: String) -> URL { folder.appendingPathComponent("test-secret-" + name) }
    public func get(_ name: String) -> Data? { try? Data(contentsOf: url(name)) }
    public func set(_ name: String, _ value: Data?) {
        if let value { writePrivate(value, to: url(name)) } else { try? FileManager.default.removeItem(at: url(name)) }
    }
}

public func randomBytes(_ count: Int) -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { fatalError("No random numbers") }
    return Data(bytes)
}
