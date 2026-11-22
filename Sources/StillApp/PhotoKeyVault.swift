import Foundation
import StillCore
#if canImport(Security)
import Security
#endif

/// A paired photo key as it's kept: the key token it releases (the same kind of random token an
/// NFC tag or a QR carries) and the feature prints of the paired views. No photo.
struct PhotoKeyItem: Codable, Equatable {
    var token: String
    var template: PhotoKeyTemplate
}

/// A stored photo key as far as it can be read: always its account and token; its item only when
/// the whole thing decodes. An item from another format (a later template version, say) still gives
/// its token, so it still counts as a paired key and is still tidied away, but it's never matched.
struct StoredPhotoKey {
    let account: String
    let token: String
    let item: PhotoKeyItem?
}

/// Photo keys in the Keychain, this device only (docs/PHOTO-KEY.md, "What's stored"): encrypted by
/// Data Protection, never in iCloud Keychain, never moved to another phone. Each item sits under its
/// own random account in a service of its own, beside the key tokens PhysicalKeyStore keeps.
@MainActor enum PhotoKeyVault {
    private static let service = (Bundle.main.bundleIdentifier ?? "dev.openbrick.still") + ".photo-key"

    /// Every stored photo key, or nil when the Keychain can't be read or an item's token can't be:
    /// an item whose token is unreadable might be the spare, so it isn't skipped.
    static func stored() -> [StoredPhotoKey]? {
        #if canImport(Security)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true, kSecReturnData as String: true]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = result as? [[String: Any]] else { return nil }
        struct TokenOnly: Decodable { let token: String }
        var keys: [StoredPhotoKey] = []
        for row in rows {
            guard let account = row[kSecAttrAccount as String] as? String, let data = row[kSecValueData as String] as? Data,
                  let token = try? JSONDecoder().decode(TokenOnly.self, from: data).token else { return nil }
            keys.append(StoredPhotoKey(account: account, token: token, item: try? JSONDecoder().decode(PhotoKeyItem.self, from: data)))
        }
        return keys.sorted { $0.account < $1.account }
        #else
        return nil
        #endif
    }

    /// Stores a new photo key and returns its account, or nil when it wasn't stored.
    static func add(_ item: PhotoKeyItem) -> String? {
        #if canImport(Security)
        guard let data = try? JSONEncoder().encode(item) else { return nil }
        let account = "photo-key." + UUID().uuidString
        let attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                         kSecAttrAccount as String: account, kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess ? account : nil
        #else
        return nil
        #endif
    }

    @discardableResult
    static func remove(_ account: String) -> Bool {
        #if canImport(Security)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
        #else
        return false
        #endif
    }

    /// The photo keys whose token is still paired. The rest (a key removed, replaced, or a pairing
    /// that didn't finish) are deleted, so their feature prints don't outlive the key. With no
    /// check (the key set couldn't be read), nothing is deleted and nothing is offered: a read error
    /// must never cost a photo key that is still paired.
    /// One from another format is deleted the same way when its key is gone, and while its key is
    /// paired it stays but is never offered: it can't be matched, and the tag or QR still works.
    static func paired(_ isPaired: ((String) -> Bool)?) -> [PhotoKeyItem]? {
        guard let isPaired, let keys = stored() else { return nil }
        var kept: [PhotoKeyItem] = []
        for key in keys {
            if !isPaired(key.token) { remove(key.account) } else if let item = key.item { kept.append(item) }
        }
        return kept
    }
}
