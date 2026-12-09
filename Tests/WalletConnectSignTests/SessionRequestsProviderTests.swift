import XCTest
import Combine
@testable import WalletConnectSign

final class SessionRequestsProviderTests: XCTestCase {

    private var historyService: MockHistoryService!
    private var sut: SessionRequestsProvider!
    private var emitted = [Request]()
    private var publishers = Set<AnyCancellable>()

    override func setUp() {
        historyService = MockHistoryService()
        sut = SessionRequestsProvider(historyService: historyService)
        emitted = []
        sut.sessionRequestPublisher
            .sink { [unowned self] in emitted.append($0.request) }
            .store(in: &publishers)
    }

    override func tearDown() {
        publishers.removeAll()
        sut = nil
        historyService = nil
    }

    func testEmitsOldestPendingRequest() throws {
        let request = try makeRequest()
        historyService.pendingRequests = [(request, nil)]

        sut.emitRequestIfPending()

        XCTAssertEqual(emitted, [request])
    }

    func testEmptyCheckDoesNotDebounceTheNextRequest() throws {
        // The session engine checks for pending requests one second after start-up.
        sut.emitRequestIfPending()
        XCTAssertTrue(emitted.isEmpty)

        let request = try makeRequest()
        historyService.pendingRequests = [(request, nil)]
        sut.emitRequestIfPending()

        XCTAssertEqual(emitted, [request])
    }

    func testSecondEmitWithinDebounceIntervalIsSkipped() throws {
        let request = try makeRequest()
        historyService.pendingRequests = [(request, nil)]

        sut.emitRequestIfPending()
        sut.emitRequestIfPending()

        XCTAssertEqual(emitted, [request])
    }

    private func makeRequest() throws -> Request {
        try Request(topic: "topic", method: "method", params: AnyCodable("params"), chainId: Blockchain("eip155:1")!, ttl: 300)
    }
}
