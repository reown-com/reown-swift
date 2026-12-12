import Security
import XCTest
@testable import TestingUtils
@testable import WalletConnectKMS
@testable import WalletConnectRelay
@testable import WalletConnectSign
@testable import WalletConnectUtils

final class SignCleanupClientIdentityTests: XCTestCase {

    private static let relayURL = "wss://relay.walletconnect.org"

    private var keychainService: KeychainServiceFake!
    private var defaults: RuntimeKeyValueStorage!
    private var kms: KeyManagementService!
    private var cleanupService: SignCleanupService!

    override func setUp() {
        super.setUp()
        keychainService = KeychainServiceFake()
        defaults = RuntimeKeyValueStorage()
        kms = KeyManagementService(keychain: ClientIdStorage.makeKMSKeychain(
            defaults: defaults, accessGroup: "", keychainService: keychainService
        ))
        cleanupService = SignCleanupService(
            pairingStore: WCPairingStorageMock(),
            sessionStore: WCSessionStorageMock(),
            kms: kms,
            sessionTopicToProposal: CodableStore(defaults: defaults, identifier: "sessionTopicToProposal"),
            networkInteractor: NetworkingInteractorMock(),
            rpcHistory: RPCHistoryFactory.createForNetwork(keyValueStorage: defaults)
        )
    }

    override func tearDown() {
        cleanupService = nil
        kms = nil
        defaults = nil
        keychainService = nil
        super.tearDown()
    }

    func testCleanupKeepsClientId() async throws {
        let clientIdStorage = makeClientIdStorage()
        let clientIdBefore = try clientIdStorage.getOrCreateKeyPair().publicKey.did
        let kmsPublicKey = try kms.createX25519KeyPair()

        try await cleanupService.cleanup()

        XCTAssertNil(try kms.getPrivateKey(for: kmsPublicKey))
        XCTAssertEqual(try clientIdStorage.getClientId(), clientIdBefore)
        XCTAssertEqual(try makeClientIdStorage().getClientId(), clientIdBefore)
    }

    func testRelayAuthTokenAfterCleanupUsesSameIdentity() async throws {
        let authenticator = ClientIdAuthenticator(clientIdStorage: makeClientIdStorage(), logger: ConsoleLoggerMock())
        let issuerBefore = try issuer(of: authenticator.createAuthToken(url: Self.relayURL))

        try await cleanupService.cleanup()

        let issuerAfter = try issuer(of: authenticator.createAuthToken(url: Self.relayURL))
        XCTAssertEqual(issuerAfter, issuerBefore)
    }

    func testCleanupKeepsClientIdStoredByPreviousVersion() async throws {
        let previousVersionStorage = ClientIdStorage(
            defaults: defaults,
            keychain: makeKeychain(service: ClientIdStorage.legacyKeychainServiceIdentifier),
            logger: ConsoleLoggerMock()
        )
        let clientIdBefore = try previousVersionStorage.getOrCreateKeyPair().publicKey.did
        XCTAssertEqual(try makeClientIdStorage().getClientId(), clientIdBefore)

        try await cleanupService.cleanup()

        XCTAssertTrue(keychainService.accounts(inService: ClientIdStorage.legacyKeychainServiceIdentifier).isEmpty)
        XCTAssertEqual(try makeClientIdStorage().getClientId(), clientIdBefore)
    }

    func testCleanupKeepsPreviousClientIdWhenCopyFails() async throws {
        let legacyService = ClientIdStorage.legacyKeychainServiceIdentifier
        let destinationService = ClientIdStorage.keychainServiceIdentifier
        let legacyStorage = ClientIdStorage(
            defaults: defaults,
            keychain: makeKeychain(service: legacyService),
            logger: ConsoleLoggerMock()
        )
        let previousID = try legacyStorage.getOrCreateKeyPair().publicKey.did
        let kmsPublicKey = try kms.createX25519KeyPair()
        try kms.setTopic("pairing topic", for: "pairing record")
        let otherGroup = KeychainStorage(keychainService: keychainService, serviceIdentifier: legacyService, accessGroup: "another.group")
        try otherGroup.add("other group record", forKey: "pairing record")
        keychainService.addErrorStatusByService[destinationService] = errSecNotAvailable

        let authenticator = ClientIdAuthenticator(clientIdStorage: makeClientIdStorage(), logger: ConsoleLoggerMock())
        XCTAssertTrue(try issuer(of: authenticator.createAuthToken(url: Self.relayURL)) == previousID)
        XCTAssertTrue(keychainService.accounts(inService: destinationService).isEmpty)

        try await cleanupService.cleanup()
        XCTAssertNil(try kms.getPrivateKey(for: kmsPublicKey))
        XCTAssertNil(kms.getTopic(for: "pairing record"))
        XCTAssertEqual(try otherGroup.read(key: "pairing record") as String, "other group record")
        keychainService.addErrorStatusByService[destinationService] = nil

        let restartedAuthenticator = ClientIdAuthenticator(clientIdStorage: makeClientIdStorage(), logger: ConsoleLoggerMock())
        let restartedID = try issuer(of: restartedAuthenticator.createAuthToken(url: Self.relayURL))
        XCTAssertTrue(restartedID == previousID, "Relay identity changed after cleanup while the migration write failed")
    }

    func testCleanupKeepsOriginalClientIdWhenCopyFailsBeforePublicKeyMigration() async throws {
        let originalKey = SigningPrivateKey()
        let legacyService = ClientIdStorage.legacyKeychainServiceIdentifier
        let destinationService = ClientIdStorage.keychainServiceIdentifier
        try makeKeychain(service: legacyService).add(originalKey, forKey: "com.walletconnect.iridium.client_id")
        keychainService.addErrorStatusByService[destinationService] = errSecNotAvailable

        XCTAssertEqual(try makeClientIdStorage().getClientId(), originalKey.publicKey.did)
        try await cleanupService.cleanup()

        keychainService.addErrorStatusByService[destinationService] = nil
        XCTAssertEqual(try makeClientIdStorage().getClientId(), originalKey.publicKey.did)
        XCTAssertTrue(keychainService.accounts(inService: legacyService).isEmpty)
    }

    private func makeKeychain(service: String) -> KeychainStorage {
        KeychainStorage(keychainService: keychainService, serviceIdentifier: service, accessGroup: "")
    }

    private func makeClientIdStorage() -> ClientIdStorage {
        ClientIdStorage(
            defaults: defaults,
            keychain: makeKeychain(service: ClientIdStorage.keychainServiceIdentifier),
            legacyKeychain: makeKeychain(service: ClientIdStorage.legacyKeychainServiceIdentifier),
            logger: ConsoleLoggerMock()
        )
    }

    private func issuer(of token: String) throws -> String {
        let (_, claims) = try RelayAuthPayload.decodeAndVerify(from: RelayAuthPayload.Wrapper(jwtString: token))
        return claims.iss
    }
}
