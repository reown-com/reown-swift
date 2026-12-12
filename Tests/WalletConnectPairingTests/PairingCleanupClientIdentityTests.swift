import Security
import XCTest
@testable import TestingUtils
@testable import WalletConnectKMS
@testable import WalletConnectPairing
@testable import WalletConnectRelay
import WalletConnectUtils

final class PairingCleanupClientIdentityTests: XCTestCase {

    func testCleanupKeepsLegacyClientIdWhenCopyFails() throws {
        let keychainService = KeychainServiceFake()
        let defaults = RuntimeKeyValueStorage()
        let legacyService = ClientIdStorage.legacyKeychainServiceIdentifier
        let destinationService = ClientIdStorage.keychainServiceIdentifier
        let makeKeychain = { (service: String) in
            KeychainStorage(keychainService: keychainService, serviceIdentifier: service, accessGroup: "")
        }
        let legacyStorage = ClientIdStorage(defaults: defaults, keychain: makeKeychain(legacyService), logger: ConsoleLoggerMock())
        let clientIdBefore = try legacyStorage.getOrCreateKeyPair().publicKey.did

        keychainService.addErrorStatusByService[destinationService] = errSecNotAvailable
        let clientIdStorage = ClientIdStorage(
            defaults: defaults,
            keychain: makeKeychain(destinationService),
            legacyKeychain: makeKeychain(legacyService),
            logger: ConsoleLoggerMock()
        )
        let kms = KeyManagementService(keychain: ClientIdStorage.makeKMSKeychain(
            defaults: defaults, accessGroup: "", keychainService: keychainService
        ))
        let cleanupService = PairingCleanupService(
            pairingStore: WCPairingStorageMock(),
            kms: kms,
            networkInteractor: NetworkingInteractorMock()
        )
        XCTAssertEqual(try clientIdStorage.getClientId(), clientIdBefore)
        let kmsPublicKey = try kms.createX25519KeyPair()

        try cleanupService.cleanup()

        XCTAssertNil(try kms.getPrivateKey(for: kmsPublicKey))
        keychainService.addErrorStatusByService[destinationService] = nil
        XCTAssertEqual(try clientIdStorage.getClientId(), clientIdBefore)
    }
}
