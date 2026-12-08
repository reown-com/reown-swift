import Foundation

public protocol ClientIdStoring {
    func getOrCreateKeyPair() throws -> SigningPrivateKey
    func getClientId() throws -> String
}

public struct ClientIdStorage: ClientIdStoring {
    public static let keychainServiceIdentifier = "com.walletconnect.sdk.client_id"
    /// Shared with the key management service on installs predating the dedicated service.
    public static let legacyKeychainServiceIdentifier = "com.walletconnect.sdk"

    private static let oldStorageKey = "com.walletconnect.iridium.client_id"
    private static let publicStorageKey = "com.walletconnect.iridium.client_id.public"
    private static let migrationQueue = DispatchQueue(label: "com.walletconnect.iridium.clientIdStorageMigration")

    private let defaults: KeyValueStorage
    private let keychain: KeychainStorageProtocol
    private let legacyKeychain: KeychainStorageProtocol?
    private let logger: ConsoleLogging

    public init(defaults: KeyValueStorage, keychain: KeychainStorageProtocol, logger: ConsoleLogging) {
        self.init(defaults: defaults, keychain: keychain, legacyKeychain: nil, logger: logger)
    }

    public init(defaults: KeyValueStorage, keychain: KeychainStorageProtocol, legacyKeychain: KeychainStorageProtocol?, logger: ConsoleLogging) {
        self.defaults = defaults
        self.keychain = keychain
        self.legacyKeychain = legacyKeychain
        self.logger = logger

        migrateIfNeeded()
    }

    public func getOrCreateKeyPair() throws -> SigningPrivateKey {
        try Self.migrationQueue.sync {
            if let existingKey = try getStoredKeyPair() { return existingKey }
            let privateKey = SigningPrivateKey()
            try setPrivatePart(privateKey)
            setPublicPart(privateKey.publicKey)
            return privateKey
        }
    }

    public func getClientId() throws -> String {
        try Self.migrationQueue.sync {
            guard let key = try getStoredKeyPair() else { throw Errors.privatePartNotFound }
            return key.publicKey.did
        }
    }

    public static func makeKMSKeychain(
        defaults: KeyValueStorage,
        accessGroup: String,
        keychainService: KeychainServiceProtocol = KeychainServiceWrapper()
    ) -> KeychainStorage {
        let identityKeychain = KeychainStorage(keychainService: keychainService, serviceIdentifier: keychainServiceIdentifier, accessGroup: accessGroup)
        return KeychainStorage(
            keychainService: keychainService,
            serviceIdentifier: legacyKeychainServiceIdentifier,
            accessGroup: accessGroup,
            accountsToPreserve: {
                var accounts: Set<String> = [Self.oldStorageKey]
                // Read standard first because the group migration writes to the group before removing the original.
                let publicKeys = [UserDefaults.standard.data(forKey: Self.publicStorageKey), defaults.data(forKey: Self.publicStorageKey)]
                for publicKey in publicKeys.compactMap({ $0 }) {
                    let account = publicKey.sha256().toHexString()
                    let copy: SigningPrivateKey? = try? identityKeychain.read(key: account)
                    if copy?.publicKey.rawRepresentation != publicKey {
                        accounts.insert(account)
                    }
                }
                return accounts
            }
        )
    }
}

private extension ClientIdStorage {

    enum Errors: Error {
        case publicPartNotFound
        case privatePartNotFound
    }

    func getStoredKeyPair() throws -> SigningPrivateKey? {
        do {
            return try getPrivatePart(for: getPublicPart())
        } catch Errors.publicPartNotFound, Errors.privatePartNotFound {
            // An older install can still have the original key if the migration write failed.
            do {
                return try (legacyKeychain ?? keychain).read(key: Self.oldStorageKey)
            } catch KeychainError.itemNotFound {
                return nil
            }
        }
    }

    func migrateIfNeeded() {
        ClientIdStorage.migrationQueue.sync {
            migratePublicKeyToGroupUserDefaultsIfNeeded()
            migrateFromKeychainToKeyValueStorageIfNeeded()
        }
    }

    func migrateFromKeychainToKeyValueStorageIfNeeded() {
        let oldKeychain = legacyKeychain ?? keychain
        guard let privateKey: SigningPrivateKey = try? oldKeychain.read(key: Self.oldStorageKey) else {
            return
        }
        do {
            try setPrivatePart(privateKey)
            setPublicPart(privateKey.publicKey)
            try oldKeychain.delete(key: Self.oldStorageKey)
            logger.debug("Keychain data migrated to group UserDefaults")
        } catch {
            logger.debug("ClientID migration failed with: \(error.localizedDescription)")
        }
    }

    private func migratePublicKeyToGroupUserDefaultsIfNeeded() {
        let migrationKey = "com.walletconnect.has_migrated_public_key_to_group"
        guard let groupDefaults = defaults as? UserDefaults,
              groupDefaults != UserDefaults.standard,
              !groupDefaults.bool(forKey: migrationKey),
              let pubKeyRaw = UserDefaults.standard.data(forKey: Self.publicStorageKey) else {
            return
        }

        groupDefaults.set(pubKeyRaw, forKey: Self.publicStorageKey)
        groupDefaults.set(true, forKey: migrationKey)
        UserDefaults.standard.removeObject(forKey: Self.publicStorageKey)
        logger.debug("Public key migrated to group UserDefaults")
    }

    func getPublicPart() throws -> SigningPublicKey {
        guard let data = defaults.data(forKey: Self.publicStorageKey) else {
            throw Errors.publicPartNotFound
        }
        return try SigningPublicKey(rawRepresentation: data)
    }

    func setPublicPart(_ newValue: SigningPublicKey) {
        defaults.set(newValue.rawRepresentation, forKey: Self.publicStorageKey)
    }

    func getPrivatePart(for publicPart: SigningPublicKey) throws -> SigningPrivateKey {
        do {
            return try keychain.read(key: publicPart.storageId)
        } catch KeychainError.itemNotFound {
            guard let privateKey = try migratePrivatePartFromLegacyKeychain(for: publicPart) else {
                throw Errors.privatePartNotFound
            }
            return privateKey
        } catch {
            throw error
        }
    }

    func migratePrivatePartFromLegacyKeychain(for publicPart: SigningPublicKey) throws -> SigningPrivateKey? {
        guard let legacyKeychain else { return nil }
        let key = publicPart.storageId
        let privateKey: SigningPrivateKey
        do {
            privateKey = try legacyKeychain.read(key: key)
        } catch KeychainError.itemNotFound {
            return nil
        }
        do {
            try keychain.add(privateKey, forKey: key)
            logger.debug("Client identity copied to its own keychain service")
        } catch {
            logger.debug("Client identity copy failed with: \(error.localizedDescription)")
        }
        return privateKey
    }

    func setPrivatePart(_ newValue: SigningPrivateKey) throws {
        try keychain.add(newValue, forKey: newValue.publicKey.storageId)
    }
}

private extension SigningPublicKey {

    var storageId: String {
        return rawRepresentation.sha256().toHexString()
    }
}
