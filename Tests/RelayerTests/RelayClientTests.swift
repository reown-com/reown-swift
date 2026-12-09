import WalletConnectUtils
import Foundation
import Combine
import JSONRPC
import XCTest
@testable import WalletConnectRelay

final class RelayClientTests: XCTestCase {

    var sut: RelayClient!
    var dispatcher: DispatcherMock!
    var publishers = Set<AnyCancellable>()
    var subscriptionsTracker: SubscriptionsTrackerMock!

    override func setUp() {
        dispatcher = DispatcherMock()
        let logger = ConsoleLogger()
        let clientIdStorage = ClientIdStorageMock()
        let rpcHistory = RPCHistoryFactory.createForRelay(keyValueStorage: RuntimeKeyValueStorage())
        let topicsTracker = TopicsTrackerMock()

        subscriptionsTracker = SubscriptionsTrackerMock()
        sut = RelayClient(dispatcher: dispatcher, logger: logger, rpcHistory: rpcHistory, clientIdStorage: clientIdStorage, subscriptionsTracker: subscriptionsTracker, topicsTracker: topicsTracker)
    }

    override func tearDown() {
        Thread.sleep(forTimeInterval: 0.2)
        sut = nil
        dispatcher = nil
        super.tearDown()
    }

    func testNotifyOnSubscriptionRequest() {
        let expectation = expectation(description: "Relay must notify listener on a Subscription request")
        let topic = "0987"
        let message = "qwerty"
        let subscriptionId = "sub-id"
        let subscription = Subscription(id: subscriptionId, topic: topic, message: message, attestation: nil)
        let request = subscription.asRPCRequest()

        sut.messagePublisher.sink { (subscriptionTopic, subscriptionMessage, _, _) in
            XCTAssertEqual(subscriptionMessage, message)
            XCTAssertEqual(subscriptionTopic, topic)
            expectation.fulfill()
        }.store(in: &publishers)

        dispatcher.onMessage?(try! request.asJSONEncodedString())
        waitForExpectations(timeout: 0.001, handler: nil)
    }

    func testUnsubscribeRequest() {
        let topic = String.randomTopic()
        subscriptionsTracker.setSubscription(for: topic, id: "")
        sut.unsubscribe(topic: topic) { error in
            XCTAssertNil(error)
        }
        let request = dispatcher.getLastRequestSent()
        XCTAssertNotNil(request)
    }

    func testSubscriptionRequestDeliveredOnce() {
        let expectation = expectation(description: "Duplicate Subscription requests must notify only the first time")
        let request = Subscription.init(id: "sub_id", topic: "topic", message: "message").asRPCRequest()
        
        sut.messagePublisher.sink { (_, _, _, _) in
            expectation.fulfill()
        }.store(in: &publishers)

        dispatcher.onMessage?(try! request.asJSONEncodedString())
        dispatcher.onMessage?(try! request.asJSONEncodedString())
        waitForExpectations(timeout: 0.1, handler: nil)
    }

    func testSendOnUnsubscribe() {
        let topic = "123"
        subscriptionsTracker.setSubscription(for: topic, id: "")
        sut.unsubscribe(topic: topic) {_ in }
        XCTAssertTrue(dispatcher.sent)
    }

    // The dispatcher mock delivers the relay response before `protectedSend` returns,
    // so these fail unless the client is already listening when the request is sent.

    func testPublishCompletesWhenAcknowledgedBeforeSendReturns() {
        let published = expectation(description: "Publish completes")
        Task {
            try await sut.publish(topic: "topic", payload: "payload", tag: 0, prompt: false, ttl: 60, tvfData: nil, coorelationId: nil)
            published.fulfill()
        }
        wait(for: [published], timeout: 2)
    }

    func testSubscribeCompletesWhenRespondedBeforeSendReturns() {
        let topic = String.randomTopic()
        let subscribed = expectation(description: "Subscribe completes")
        Task {
            try await sut.subscribe(topic: topic)
            subscribed.fulfill()
        }
        wait(for: [subscribed], timeout: 2)
        XCTAssertEqual(subscriptionsTracker.getSubscription(for: topic), DispatcherMock.subscriptionId(for: topic))
    }

    func testBatchSubscribeCompletesWhenRespondedBeforeSendReturns() {
        let topics = [String.randomTopic(), String.randomTopic()]
        let subscribed = expectation(description: "Batch subscribe completes")
        Task {
            try await sut.batchSubscribe(topics: topics)
            subscribed.fulfill()
        }
        wait(for: [subscribed], timeout: 2)
        XCTAssertEqual(topics.map { subscriptionsTracker.getSubscription(for: $0) }, topics.map(DispatcherMock.subscriptionId))
    }

    // A subscribe that is still waiting to be sent is shared, not sent again.

    func testTopicWithUnsentSubscribeIsNotSentAgain() {
        let topic = String.randomTopic()
        let otherTopic = String.randomTopic()
        dispatcher.holdSends = true

        let subscribed = expectation(description: "Subscribe completes")
        Task {
            try await sut.subscribe(topic: topic, connectUnconditionally: true)
            subscribed.fulfill()
        }
        waitForHeldSends(1)

        let batchSubscribed = expectation(description: "Batch subscribe completes")
        Task {
            try await sut.batchSubscribe(topics: [topic, otherTopic])
            batchSubscribed.fulfill()
        }
        waitForHeldSends(2)

        dispatcher.releaseHeldSends()
        wait(for: [subscribed, batchSubscribed], timeout: 2)

        let requests = dispatcher.getRequestsSent()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.compactMap { try? $0.params?.get(Subscribe.Params.self).topic }, [topic])
        XCTAssertEqual(requests.compactMap { try? $0.params?.get(BatchSubscribe.Params.self).topics }, [[otherTopic]])
        XCTAssertEqual(subscriptionsTracker.getSubscription(for: topic), DispatcherMock.subscriptionId(for: topic))
        XCTAssertEqual(subscriptionsTracker.getSubscription(for: otherTopic), DispatcherMock.subscriptionId(for: otherTopic))
    }

    func testBatchSubscribeSendsNothingWhenEveryTopicHasUnsentSubscribe() {
        let topic = String.randomTopic()
        dispatcher.holdSends = true

        let subscribed = expectation(description: "Subscribe completes")
        Task {
            try await sut.subscribe(topic: topic, connectUnconditionally: true)
            subscribed.fulfill()
        }
        waitForHeldSends(1)

        let batchSubscribed = expectation(description: "Batch subscribe completes")
        batchSubscribed.isInverted = true
        Task {
            try await sut.batchSubscribe(topics: [topic])
            batchSubscribed.fulfill()
        }
        // The batch must wait for the shared request, not return early
        wait(for: [batchSubscribed], timeout: 0.3)
        XCTAssertEqual(dispatcher.heldSendsCount, 1)

        dispatcher.releaseHeldSends()
        wait(for: [subscribed], timeout: 2)
        XCTAssertEqual(dispatcher.getRequestsSent().count, 1)
    }

    func testSubscribeThatMustConnectDoesNotShareOneThatWillNot() {
        let topic = String.randomTopic()
        dispatcher.holdSends = true

        let batchSubscribed = expectation(description: "Batch subscribe completes")
        Task {
            try await sut.batchSubscribe(topics: [topic])
            batchSubscribed.fulfill()
        }
        waitForHeldSends(1)

        let subscribed = expectation(description: "Subscribe completes")
        Task {
            try await sut.subscribe(topic: topic, connectUnconditionally: true)
            subscribed.fulfill()
        }
        waitForHeldSends(2)

        dispatcher.releaseHeldSends()
        wait(for: [batchSubscribed, subscribed], timeout: 2)
        XCTAssertEqual(dispatcher.getRequestsSent().count, 2)
    }

    func testTopicIsSentAgainOnceTheFirstSubscribeWasSent() {
        let topic = String.randomTopic()
        let first = expectation(description: "First subscribe completes")
        Task {
            try await sut.subscribe(topic: topic)
            first.fulfill()
        }
        wait(for: [first], timeout: 2)

        let second = expectation(description: "Second subscribe completes")
        Task {
            try await sut.subscribe(topic: topic)
            second.fulfill()
        }
        wait(for: [second], timeout: 2)
        XCTAssertEqual(dispatcher.getRequestsSent().count, 2)
    }

    func testProposeSessionWaitsForRelayAcknowledgement() {
        dispatcher.respondsToRequests = false

        let proposed = expectation(description: "Propose session completes")
        let notProposedYet = expectation(description: "Propose session completes before the acknowledgement")
        notProposedYet.isInverted = true
        Task {
            try await sut.proposeSession(pairingTopic: String.randomTopic(), sessionProposal: "proposal", correlationId: nil)
            notProposedYet.fulfill()
            proposed.fulfill()
        }
        wait(for: [notProposedYet], timeout: 0.3)
        XCTAssertTrue(dispatcher.sent)

        dispatcher.respondToLastRequest()
        wait(for: [proposed], timeout: 2)
    }

    private func waitForHeldSends(_ count: Int, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(2)
        while dispatcher.heldSendsCount < count, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertEqual(dispatcher.heldSendsCount, count, file: file, line: line)
    }
}
