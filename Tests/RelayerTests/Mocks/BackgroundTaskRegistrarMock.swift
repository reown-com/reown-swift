import Foundation
@testable import WalletConnectRelay

class BackgroundTaskRegistrarMock: BackgroundTaskRegistering {
    var completion: (() -> Void)?
    var registerCallCount = 0
    var invalidateCallCount = 0

    func register(name: String, completion: @escaping () -> Void) {
        registerCallCount += 1
        self.completion = completion
    }

    func invalidate() {
        invalidateCallCount += 1
    }
}
