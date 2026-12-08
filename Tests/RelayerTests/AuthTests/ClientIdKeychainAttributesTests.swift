import XCTest
@testable import TestingUtils
@testable import WalletConnectKMS
@testable import WalletConnectRelay
import WalletConnectUtils

final class ClientIdKeychainAttributesTests: XCTestCase {

    private static let accessGroup = "group.com.example.wallet"

    func testIdentityPrivateKeyIsStoredDeviceOnlyInDataProtectionKeychain() throws {
        let fake = KeychainServiceFake()
        let makeKeychain = { (service: String) in
            KeychainStorage(keychainService: fake, serviceIdentifier: service, accessGroup: Self.accessGroup)
        }
        let sut = ClientIdStorage(
            defaults: RuntimeKeyValueStorage(),
            keychain: makeKeychain(ClientIdStorage.keychainServiceIdentifier),
            legacyKeychain: makeKeychain(ClientIdStorage.legacyKeychainServiceIdentifier),
            logger: ConsoleLoggerMock()
        )

        _ = try sut.getOrCreateKeyPair()

        XCTAssertTrue(fake.accounts(inService: ClientIdStorage.legacyKeychainServiceIdentifier).isEmpty)
        let accounts = fake.accounts(inService: ClientIdStorage.keychainServiceIdentifier)
        XCTAssertEqual(accounts.count, 1)
        let attributes = try XCTUnwrap(fake.attributes(service: ClientIdStorage.keychainServiceIdentifier, account: try XCTUnwrap(accounts.first)))
        XCTAssertEqual(attributes[kSecAttrAccessible] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(attributes[kSecUseDataProtectionKeychain] as? Bool, true)
        XCTAssertEqual(attributes[kSecAttrAccessGroup] as? String, Self.accessGroup)
        XCTAssertNil(attributes[kSecAttrSynchronizable])
    }
}
