import Foundation
@testable import WalletConnectKMS

final public class KeychainServiceFake: KeychainServiceProtocol {

    private struct ItemKey: Hashable {
        let service: String?
        let accessGroup: String?
        let account: String
    }

    public var errorStatus: OSStatus?
    public var addErrorStatusByService: [String: OSStatus] = [:]

    private var storage: [ItemKey: Data]
    private var addedAttributes: [ItemKey: NSDictionary]

    public init() {
        self.storage = [:]
        self.addedAttributes = [:]
    }

    public func accounts(inService service: String) -> [String] {
        storage.keys.filter { $0.service == service }.map(\.account)
    }

    public func attributes(service: String, account: String) -> NSDictionary? {
        addedAttributes.first { $0.key.service == service && $0.key.account == account }?.value
    }

    public func add(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        if let forceError = errorStatus {
            return forceError
        }
        let dict = attributes as NSDictionary
        guard let key = itemKey(from: dict), let data = dict[kSecValueData] as? Data else {
            return errSecInternalError
        }
        if let service = key.service, let status = addErrorStatusByService[service] {
            return status
        }
        guard storage[key] == nil else {
            return errSecDuplicateItem
        }
        storage[key] = data
        addedAttributes[key] = dict
        return errSecSuccess
    }

    public func copyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        if let forceError = errorStatus {
            return forceError
        }
        let dict = query as NSDictionary
        if dict[kSecReturnAttributes] as? Bool == true {
            let accounts = storage.keys.filter { matches($0, query: dict) }
            guard !accounts.isEmpty else { return errSecItemNotFound }
            result?.pointee = accounts.map { [kSecAttrAccount as String: $0.account] } as CFArray
            return errSecSuccess
        }
        guard let key = itemKey(from: dict) else {
            return errSecInternalError
        }
        guard let data = storage[key] else {
            return errSecItemNotFound
        }
        result?.pointee = data as CFTypeRef
        return errSecSuccess
    }

    public func update(_ query: CFDictionary, _ attributesToUpdate: CFDictionary) -> OSStatus {
        if let forceError = errorStatus {
            return forceError
        }
        guard let key = itemKey(from: query as NSDictionary),
              let newData = (attributesToUpdate as NSDictionary)[kSecValueData] as? Data else {
            return errSecInternalError
        }
        guard storage[key] != nil else {
            return errSecItemNotFound
        }
        storage[key] = newData
        return errSecSuccess
    }

    public func delete(_ query: CFDictionary) -> OSStatus {
        if let forceError = errorStatus {
            return forceError
        }
        let dict = query as NSDictionary
        if let key = itemKey(from: dict) {
            guard storage.removeValue(forKey: key) != nil else {
                return errSecItemNotFound
            }
            addedAttributes[key] = nil
            return errSecSuccess
        }
        let matching = storage.keys.filter { matches($0, query: dict) }
        guard !matching.isEmpty else {
            return errSecItemNotFound
        }
        matching.forEach {
            storage[$0] = nil
            addedAttributes[$0] = nil
        }
        return errSecSuccess
    }

    private func itemKey(from dict: NSDictionary) -> ItemKey? {
        guard let account = dict[kSecAttrAccount] as? String else { return nil }
        return ItemKey(service: dict[kSecAttrService] as? String, accessGroup: dict[kSecAttrAccessGroup] as? String, account: account)
    }

    private func matches(_ key: ItemKey, query: NSDictionary) -> Bool {
        let service = query[kSecAttrService] as? String
        let accessGroup = query[kSecAttrAccessGroup] as? String
        return (service == nil || key.service == service) && (accessGroup == nil || key.accessGroup == accessGroup)
    }
}
