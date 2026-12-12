import Foundation
import XCTest
import TestingUtils
@testable import WalletConnectKMS
@testable import WalletConnectRelay

final class ClientIdStorageTests: XCTestCase {

    var sut: ClientIdStorage!
    var keychain: KeychainStorageMock!
    var standardDefaults = UserDefaults.standard
    var groupDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        keychain = KeychainStorageMock()
        groupDefaults = UserDefaults(suiteName: "group")!
        sut = ClientIdStorage(defaults: groupDefaults, keychain: keychain, logger: ConsoleLoggerMock())
    }

    override func tearDown() {
        super.tearDown()
        groupDefaults.removePersistentDomain(forName: "group")
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
    }

    func testGetOrCreate() throws {
        XCTAssertThrowsError(try keychain.read(key: "com.walletconnect.iridium.client_id") as SigningPrivateKey)

        let saved = try sut.getOrCreateKeyPair()
        let storageId = saved.publicKey.rawRepresentation.sha256().toHexString()
        XCTAssertEqual(saved, try keychain.read(key: storageId))

        let restored = try sut.getOrCreateKeyPair()
        XCTAssertEqual(saved, restored)
    }

    func testGetClientId() throws {
        let didKey = try DIDKey(did: "did:key:z6MkodHZwneVRShtaLf8JKYkxpDGp1vGZnpGmdBpX8M2exxH")

        /// Initial state
        XCTAssertThrowsError(try sut.getClientId())

        let privateKey = try SigningPrivateKey(rawRepresentation: didKey.rawData)

        groupDefaults.set(privateKey.publicKey.rawRepresentation, forKey: "com.walletconnect.iridium.client_id.public")

        /// Private part not found
        XCTAssertThrowsError(try sut.getClientId())

        let storageId = privateKey.publicKey.rawRepresentation.sha256().toHexString()
        try keychain.add(privateKey, forKey: storageId)

        let clientId = try sut.getClientId()
        let didPublicKey = DIDKey(rawData: privateKey.publicKey.rawRepresentation)

        XCTAssertEqual(clientId, didPublicKey.did(variant: .ED25519))
    }

    // This test covers the scenario where both parts of the key are in the keychain, and the public part needs to be moved to the group defaults.
    func testMigrationFromFullKeychain() throws {
        let clientId = SigningPrivateKey()

        try keychain.add(clientId, forKey: "com.walletconnect.iridium.client_id")

        // Migration on init
        let clientIdStorage = ClientIdStorage(defaults: groupDefaults, keychain: keychain, logger: ConsoleLoggerMock())

        let publicPartData = groupDefaults.data(forKey: "com.walletconnect.iridium.client_id.public")!
        let publicPart = try SigningPublicKey(rawRepresentation: publicPartData)

        let privatePartStorageId = publicPart.rawRepresentation.sha256().toHexString()
        let privatePart: SigningPrivateKey = try keychain.read(key: privatePartStorageId)

        XCTAssertEqual(publicPart, clientId.publicKey)
        XCTAssertEqual(privatePart, clientId)

        let oldClientId: SigningPrivateKey? = try? keychain.read(key: "com.walletconnect.iridium.client_id")
        XCTAssertNil(oldClientId)

        let restoredPrivatePart = try clientIdStorage.getOrCreateKeyPair()
        XCTAssertEqual(restoredPrivatePart, clientId)

        let restoredPublicPart = try clientIdStorage.getClientId()
        XCTAssertEqual(restoredPublicPart, DIDKey(rawData: clientId.publicKey.rawRepresentation).did(variant: .ED25519))
    }

    // This test simulates users who were affected by the last migration, where the public part is in the standard UserDefaults and needs to be migrated to the group defaults.
    func testClientsAffectedByKeychainToDefaultsMigration() throws {

        let publicStorageKey = "com.walletconnect.iridium.client_id.public"

        // Setup: Affected by last migration (public key in standard UserDefaults)
        let clientId = SigningPrivateKey()
        standardDefaults.set(clientId.publicKey.rawRepresentation, forKey: publicStorageKey)

        // Migration on init
        let _ = ClientIdStorage(defaults: groupDefaults, keychain: keychain, logger: ConsoleLoggerMock())

        // Validate: Public key should be migrated to group defaults
        let publicPartData = groupDefaults.data(forKey: publicStorageKey)!
        let publicPart = try SigningPublicKey(rawRepresentation: publicPartData)
        XCTAssertEqual(publicPart, clientId.publicKey)
    }

    // This test verifies the scenario where the public part of the key is already in the group defaults and has never been migrated. It checks that no migration occurs and the migration flag remains unset.
    func testNeverMigratedWithPubPartInGroupDefaultsAndCheckMigrationFlag() throws {
        let publicStorageKey = "com.walletconnect.iridium.client_id.public"
        let migrationFlagKey = "com.walletconnect.has_migrated_public_key_to_group"

        // Setup: Public key already in group defaults and no migration flag set
        let clientId = SigningPrivateKey()
        groupDefaults.set(clientId.publicKey.rawRepresentation, forKey: publicStorageKey)
        XCTAssertFalse(groupDefaults.bool(forKey: migrationFlagKey)) // Ensure migration flag is not set

        // Migration on init
        let _ = ClientIdStorage(defaults: groupDefaults, keychain: keychain, logger: ConsoleLoggerMock())

        // Validate: No migration needed, public key remains in group defaults
        let publicPartData = groupDefaults.data(forKey: publicStorageKey)!
        let publicPart = try SigningPublicKey(rawRepresentation: publicPartData)
        XCTAssertEqual(publicPart, clientId.publicKey)

        // Check that the migration flag remains unset, indicating no migration occurred
        XCTAssertFalse(groupDefaults.bool(forKey: migrationFlagKey))
    }

    // This test ensures that for users who have already undergone the migration process, no additional migration occurs. It checks that the existing keys remain unchanged and the migration flag is set.
    func testAlreadyMigrated() throws {
        let publicStorageKey = "com.walletconnect.iridium.client_id.public"
        let migrationFlagKey = "com.walletconnect.has_migrated_public_key_to_group"

        let clientId = SigningPrivateKey()

        let storageId = clientId.publicKey.rawRepresentation.sha256().toHexString()

        try keychain.add(clientId, forKey: storageId)
        groupDefaults.set(clientId.publicKey.rawRepresentation, forKey: publicStorageKey)
        groupDefaults.set(true, forKey: migrationFlagKey)

        // Migration on init
        let _ = ClientIdStorage(defaults: groupDefaults, keychain: keychain, logger: ConsoleLoggerMock())

        // Validate: No change in data, keys remain same
        let publicPartData = groupDefaults.data(forKey: publicStorageKey)!
        let publicPart = try SigningPublicKey(rawRepresentation: publicPartData)
        XCTAssertEqual(publicPart, clientId.publicKey)

        let privatePart: SigningPrivateKey = try keychain.read(key: storageId)
        XCTAssertEqual(privatePart, clientId)
    }

    func testCopiesPrivatePartFromLegacyKeychain() throws {
        let legacyKeychain = KeychainStorageMock()
        let clientId = try ClientIdStorage(defaults: groupDefaults, keychain: legacyKeychain, logger: ConsoleLoggerMock()).getOrCreateKeyPair()
        let storageId = clientId.publicKey.rawRepresentation.sha256().toHexString()

        let sut = ClientIdStorage(defaults: groupDefaults, keychain: keychain, legacyKeychain: legacyKeychain, logger: ConsoleLoggerMock())

        XCTAssertEqual(try sut.getOrCreateKeyPair(), clientId)
        XCTAssertEqual(try keychain.read(key: storageId), clientId)
        XCTAssertEqual(try legacyKeychain.read(key: storageId), clientId)
    }

    func testReturnsLegacyPrivatePartWhenCopyFails() throws {
        let legacyKeychain = KeychainStorageMock()
        let clientId = try ClientIdStorage(defaults: groupDefaults, keychain: legacyKeychain, logger: ConsoleLoggerMock()).getOrCreateKeyPair()
        let failingKeychain = KeychainStorageStub(addError: KeychainError(errSecNotAvailable))

        let sut = ClientIdStorage(defaults: groupDefaults, keychain: failingKeychain, legacyKeychain: legacyKeychain, logger: ConsoleLoggerMock())

        XCTAssertEqual(try sut.getOrCreateKeyPair(), clientId)
        XCTAssertEqual(try sut.getClientId(), clientId.publicKey.did)
    }

    func testLegacyReadErrorDoesNotCreateNewIdentity() throws {
        let clientId = try ClientIdStorage(defaults: groupDefaults, keychain: KeychainStorageMock(), logger: ConsoleLoggerMock()).getOrCreateKeyPair()
        let lockedLegacyKeychain = KeychainStorageStub(readError: KeychainError(errSecInteractionNotAllowed))

        let sut = ClientIdStorage(defaults: groupDefaults, keychain: keychain, legacyKeychain: lockedLegacyKeychain, logger: ConsoleLoggerMock())

        XCTAssertThrowsError(try sut.getOrCreateKeyPair())
        XCTAssertEqual(groupDefaults.data(forKey: "com.walletconnect.iridium.client_id.public"), clientId.publicKey.rawRepresentation)
        XCTAssertTrue(keychain.storage.isEmpty)
    }

    func testCreatesNewIdentityWhenPrivatePartIsInNeitherKeychain() throws {
        let orphanedPublicPart = SigningPrivateKey().publicKey
        groupDefaults.set(orphanedPublicPart.rawRepresentation, forKey: "com.walletconnect.iridium.client_id.public")

        let sut = ClientIdStorage(defaults: groupDefaults, keychain: keychain, legacyKeychain: KeychainStorageMock(), logger: ConsoleLoggerMock())

        let clientId = try sut.getOrCreateKeyPair()
        XCTAssertNotEqual(clientId.publicKey, orphanedPublicPart)
        XCTAssertEqual(try sut.getClientId(), clientId.publicKey.did)
    }

    func testStoragesSharingKeychainsReadOneIdentityAfterMigration() throws {
        let legacyKeychain = KeychainStorageMock()
        let clientId = try ClientIdStorage(defaults: groupDefaults, keychain: legacyKeychain, logger: ConsoleLoggerMock()).getOrCreateKeyPair().publicKey.did
        let relayStorage = ClientIdStorage(defaults: groupDefaults, keychain: keychain, legacyKeychain: legacyKeychain, logger: ConsoleLoggerMock())
        let pushStorage = ClientIdStorage(defaults: groupDefaults, keychain: keychain, legacyKeychain: legacyKeychain, logger: ConsoleLoggerMock())

        XCTAssertEqual(try relayStorage.getClientId(), clientId)
        XCTAssertEqual(try pushStorage.getClientId(), clientId)
        XCTAssertEqual(try pushStorage.getOrCreateKeyPair().publicKey.did, clientId)
    }

    func testMigratesOldStorageKeyFromLegacyKeychain() throws {
        let legacyKeychain = KeychainStorageMock()
        let clientId = SigningPrivateKey()
        try legacyKeychain.add(clientId, forKey: "com.walletconnect.iridium.client_id")

        let sut = ClientIdStorage(defaults: groupDefaults, keychain: keychain, legacyKeychain: legacyKeychain, logger: ConsoleLoggerMock())

        XCTAssertEqual(try sut.getOrCreateKeyPair(), clientId)
        XCTAssertTrue(legacyKeychain.storage.isEmpty)
    }
}

private final class KeychainStorageStub: KeychainStorageProtocol {
    private let storage = KeychainStorageMock()
    private let readError: Error?
    private let addError: Error?

    init(readError: Error? = nil, addError: Error? = nil) {
        self.readError = readError
        self.addError = addError
    }

    func add<T: GenericPasswordConvertible>(_ item: T, forKey key: String) throws {
        if let addError { throw addError }
        try storage.add(item, forKey: key)
    }

    func read<T: GenericPasswordConvertible>(key: String) throws -> T {
        if let readError { throw readError }
        return try storage.read(key: key)
    }

    func delete(key: String) throws {
        try storage.delete(key: key)
    }

    func deleteAll() throws {
        try storage.deleteAll()
    }
}
