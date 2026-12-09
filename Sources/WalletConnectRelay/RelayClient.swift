import Foundation
import Combine

public enum SocketConnectionStatus {
    case connected
    case disconnected
}

/// WalletConnect Relay Client
///
/// Should not be instantiated outside of the SDK
///
/// Access via `Relay.instance`
public final class RelayClient {

    #if DEBUG
    var blockPublishing: Bool = false
    #endif
    enum Errors: Error {
        case subscriptionIdNotFound
    }

    public var isSocketConnected: Bool {
        return dispatcher.isSocketConnected
    }

    public var messagePublisher: AnyPublisher<(topic: String, message: String, publishedAt: Date, attestation: String?), Never> {
        messagePublisherSubject.eraseToAnyPublisher()
    }

    public var socketConnectionStatusPublisher: AnyPublisher<SocketConnectionStatus, Never> {
        dispatcher.socketConnectionStatusPublisher
    }

    public var networkConnectionStatusPublisher: AnyPublisher<NetworkConnectionStatus, Never> {
        dispatcher.networkConnectionStatusPublisher
    }

    private let messagePublisherSubject = PassthroughSubject<(topic: String, message: String, publishedAt: Date, attestation: String?), Never>()

    private let subscriptionResponsePublisherSubject = PassthroughSubject<(RPCID?, [String]), Never>()
    private var subscriptionResponsePublisher: AnyPublisher<(RPCID?, [String]), Never> {
        subscriptionResponsePublisherSubject.eraseToAnyPublisher()
    }

    private let requestAcknowledgePublisherSubject = PassthroughSubject<RPCID?, Never>()
    private var requestAcknowledgePublisher: AnyPublisher<RPCID?, Never> {
        requestAcknowledgePublisherSubject.eraseToAnyPublisher()
    }
    private var publishers = [AnyCancellable]()

    private let clientIdStorage: ClientIdStoring

    private var dispatcher: Dispatching
    private let rpcHistory: RPCHistory
    private let logger: ConsoleLogging
    private let subscriptionsTracker: SubscriptionsTracking
    private let topicsTracker: TopicsTracking


    private let concurrentQueue = DispatchQueue(label: "com.walletconnect.sdk.relay_client", qos: .utility, attributes: .concurrent)

    /// A subscribe request that has not been written to the socket yet, typically because the socket is still connecting.
    private struct UnsentSubscribe {
        let id: UUID
        let connectUnconditionally: Bool
        let task: Task<Void, Error>
    }
    private var unsentSubscribes = [String: UnsentSubscribe]()
    private let unsentSubscribesLock = NSLock()

    public var logsPublisher: AnyPublisher<Log, Never> {
        logger.logsPublisher
            .eraseToAnyPublisher()
    }

    // MARK: - Initialization

    init(
        dispatcher: Dispatching,
        logger: ConsoleLogging,
        rpcHistory: RPCHistory,
        clientIdStorage: ClientIdStoring,
        subscriptionsTracker: SubscriptionsTracking,
        topicsTracker: TopicsTracking
    ) {
        self.logger = logger
        self.dispatcher = dispatcher
        self.rpcHistory = rpcHistory
        self.clientIdStorage = clientIdStorage
        self.subscriptionsTracker = subscriptionsTracker
        self.topicsTracker = topicsTracker
        setUpBindings()
        setupConnectionSubscriptions()
    }

    private func setUpBindings() {
        dispatcher.onMessage = { [weak self] payload in
            self?.handlePayloadMessage(payload)
        }
    }

    private func setupConnectionSubscriptions() {
        socketConnectionStatusPublisher
            .sink { [weak self] status in
                guard let self = self else { return }
                guard status == .connected else { return }
                let topics = self.topicsTracker.getAllTopics()
                Task(priority: .high) {
                    try await self.batchSubscribe(topics: topics)
                }
            }
            .store(in: &publishers)
    }

    public func setLogging(level: LoggingLevel) {
        logger.setLogging(level: level)
    }

    /// Connects web socket
    ///
    /// Use this method for manual socket connection only
    public func connect() throws {
        try dispatcher.connect()
    }

    /// Disconnects web socket
    ///
    /// Use this method for manual socket connection only
    public func disconnect(closeCode: URLSessionWebSocketTask.CloseCode) throws {
        try dispatcher.disconnect(closeCode: closeCode)
    }

    /// Completes with an acknowledgement from the relay network
    public func publish(topic: String, payload: String, tag: Int, prompt: Bool, ttl: Int, tvfData: TVFData?, coorelationId: RPCID?) async throws {
        #if DEBUG
        if blockPublishing {
            logger.debug("[Publish] Publishing is blocked")
            return
        }
        #endif
        let request = Publish(params: .init(topic: topic, message: payload, ttl: ttl, prompt: prompt, tag: tag, correlationId: coorelationId, tvfData: tvfData)).asRPCRequest()
        let message = try request.asJSONEncodedString()
        
        logger.debug("[Publish] Sending payload on topic: \(topic)")

        // Listen before sending: the relay can acknowledge before the send returns.
        let acknowledgement = PendingRelayResponse(requestAcknowledgePublisher.filter { $0 == request.id })
        defer { acknowledgement.cancel() }

        try await dispatcher.protectedSend(message, connectUnconditionally: true)

        do {
            _ = try await acknowledgement.value(timeout: .seconds(60), queue: concurrentQueue)
            logger.debug("[Publish] Published payload on topic: \(topic)")
        } catch {
            logger.debug("[Publish] Relay request timeout for topic: \(topic)")
            throw error
        }
    }

    public func proposeSession(pairingTopic: String, sessionProposal: String, correlationId: RPCID?) async throws {
        let request = ProposeSession(params: .init(pairingTopic: pairingTopic, sessionProposal: sessionProposal, correlationId: correlationId)).asRPCRequest()
        let message = try request.asJSONEncodedString()

        // Listen before sending: the relay can acknowledge before the send returns.
        let acknowledgement = PendingRelayResponse(requestAcknowledgePublisher.filter { $0 == request.id })
        defer { acknowledgement.cancel() }

        try await dispatcher.protectedSend(message, connectUnconditionally: true)

        // Return only once the relay holds the proposal. A wallet that subscribes to the pairing
        // topic while the relay is still handling this request is not sent the proposal.
        do {
            _ = try await acknowledgement.value(timeout: .seconds(60), queue: concurrentQueue)
        } catch {
            logger.debug("[ProposeSession] Relay request timeout for topic: \(pairingTopic)")
            throw error
        }
        topicsTracker.addTopics([pairingTopic])
        subscriptionsTracker.setSubscription(for: pairingTopic, id: UUID().uuidString)
    }
    
    public func approveSession(pairingTopic: String, sessionTopic: String, sessionProposalResponse: String, sessionSettlementRequest: String, correlationId: RPCID?, approvedChains: [String], approvedMethods: [String], approvedEvents: [String]) async throws {
        let params = ApproveSession.Params(
            pairingTopic: pairingTopic,
            sessionTopic: sessionTopic,
            sessionProposalResponse: sessionProposalResponse,
            sessionSettlementRequest: sessionSettlementRequest,
            correlationId: correlationId,
            approvedChains: approvedChains,
            approvedMethods: approvedMethods,
            approvedEvents: approvedEvents
        )
        let request = ApproveSession(params: params).asRPCRequest()
        let message = try request.asJSONEncodedString()
        try await dispatcher.protectedSend(message, connectUnconditionally: true)
        topicsTracker.addTopics([sessionTopic])
        subscriptionsTracker.setSubscription(for: sessionTopic, id: UUID().uuidString)
    }

    public func subscribe(topic: String, connectUnconditionally: Bool = false) async throws {
        topicsTracker.addTopics([topic])
        logger.debug("[Subscribe] Subscribing to topic: \(topic)")

        try await subscribe(topics: [topic], connectUnconditionally: connectUnconditionally, logPrefix: "[Subscribe]") {
            Subscribe(params: .init(topic: $0[0])).asRPCRequest()
        }
    }

    public func batchSubscribe(topics: [String]) async throws {
        topicsTracker.addTopics(topics)

        guard !topics.isEmpty else { return }
        logger.debug("[BatchSubscribe] Subscribing to topics: \(topics)")

        try await subscribe(topics: topics, connectUnconditionally: false, logPrefix: "[BatchSubscribe]") {
            BatchSubscribe(params: .init(topics: $0)).asRPCRequest()
        }
    }

    /// Subscribes to `topics` and returns once the relay has confirmed every one of them.
    ///
    /// A topic that already has a request waiting to be sent shares that request. Without this,
    /// a subscribe that opens the socket is sent again by each resubscription that runs on connect.
    private func subscribe(
        topics: [String],
        connectUnconditionally: Bool,
        logPrefix: String,
        makeRequest: @escaping ([String]) -> RPCRequest
    ) async throws {
        let requests = unsentSubscribeRequests(for: topics, connectUnconditionally: connectUnconditionally) { [self] newTopics, sendStarted in
            let request = makeRequest(newTopics)

            // Listen before sending: the relay can respond before the send returns.
            let response = pendingSubscriptionResponse(requestId: request.id)
            defer { response.cancel() }

            do {
                let message = try request.asJSONEncodedString()
                try await dispatcher.protectedSend(message, connectUnconditionally: connectUnconditionally)
            } catch {
                sendStarted()
                throw error
            }
            sendStarted()

            try await waitForSubscriptionResponse(response, topics: newTopics, logPrefix: logPrefix)
        }
        for request in requests {
            try await request.value
        }
    }

    /// Returns the requests that cover `topics`: the ones already waiting to be sent, plus one new
    /// request for the topics that have none. The new request calls `sendStarted` once it stops waiting.
    private func unsentSubscribeRequests(
        for topics: [String],
        connectUnconditionally: Bool,
        send: @escaping (_ topics: [String], _ sendStarted: @escaping () -> Void) async throws -> Void
    ) -> [Task<Void, Error>] {
        unsentSubscribesLock.lock()
        defer { unsentSubscribesLock.unlock() }

        var requests = [Task<Void, Error>]()
        var newTopics = [String]()
        for topic in topics {
            // A request that only sends on an open socket cannot stand in for one that must connect.
            if let unsent = unsentSubscribes[topic], unsent.connectUnconditionally || !connectUnconditionally {
                requests.append(unsent.task)
            } else {
                newTopics.append(topic)
            }
        }
        guard !newTopics.isEmpty else { return requests }

        let id = UUID()
        let task = Task {
            try await send(newTopics) {
                self.forgetUnsentSubscribe(id: id, topics: newTopics)
            }
        }
        let unsent = UnsentSubscribe(id: id, connectUnconditionally: connectUnconditionally, task: task)
        for topic in newTopics {
            unsentSubscribes[topic] = unsent
        }
        requests.append(task)
        return requests
    }

    private func forgetUnsentSubscribe(id: UUID, topics: [String]) {
        unsentSubscribesLock.lock()
        defer { unsentSubscribesLock.unlock() }
        for topic in topics where unsentSubscribes[topic]?.id == id {
            unsentSubscribes[topic] = nil
        }
    }

    private func pendingSubscriptionResponse(requestId: RPCID?) -> PendingRelayResponse<(RPCID?, [String])> {
        PendingRelayResponse(subscriptionResponsePublisher.filter { $0.0 == requestId })
    }

    private func waitForSubscriptionResponse(
        _ response: PendingRelayResponse<(RPCID?, [String])>,
        topics: [String],
        logPrefix: String
    ) async throws {
        let subscriptionIds: [String]
        do {
            // The 30-second timeout starts once the request has been sent
            subscriptionIds = try await response.value(timeout: .seconds(30), queue: concurrentQueue).1
        } catch {
            logger.debug("\(logPrefix) Relay request timeout for topics: \(topics)")
            throw error
        }
        logger.debug("\(logPrefix) Subscribed to topics: \(topics)")

        // Check ID counts, warn if mismatch
        guard topics.count == subscriptionIds.count else {
            logger.warn("\(logPrefix) Number of returned subscription IDs != number of topics")
            return
        }

        // Track each subscription
        for (i, topic) in topics.enumerated() {
            subscriptionsTracker.setSubscription(for: topic, id: subscriptionIds[i])
        }
    }

    public func unsubscribe(topic: String) async throws {
        return try await withCheckedThrowingContinuation { continuation in
            unsubscribe(topic: topic) { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    public func batchUnsubscribe(topics: [String]) async throws {
        await withThrowingTaskGroup(of: Void.self) { group in
            for topic in topics {
                group.addTask {
                    try await self.unsubscribe(topic: topic)
                }
            }
        }
    }

    public func unsubscribe(topic: String, completion: ((Error?) -> Void)?) {
        logger.debug("Unsubscribing from topic: \(topic)")
        let rpc = Unsubscribe(params: .init(topic: topic))
        let request = rpc.asRPCRequest()
        let message = try! request.asJSONEncodedString()
        rpcHistory.deleteAll(forTopic: topic)
        dispatcher.protectedSend(message) { [weak self] error in
            if let error = error {
                self?.logger.debug("Failed to unsubscribe from topic")
                completion?(error)
            } else {
                self?.subscriptionsTracker.removeSubscription(for: topic)
                self?.topicsTracker.removeTopics([topic])
                completion?(nil)
            }
        }
    }

    public func getClientId() throws -> String {
        try clientIdStorage.getClientId()
    }
    
    public func trackTopics(_ topics: [String]) {
        topicsTracker.addTopics(topics)
    }

    public func getSubscribedTopics() -> [String] {
        return subscriptionsTracker.getTopics()
    }

    // FIXME: Parse data to string once before trying to decode -> respond error on fail
    private func handlePayloadMessage(_ payload: String) {
        if let request = tryDecode(RPCRequest.self, from: payload) {
            if let params = try? request.params?.get(Subscription.Params.self) {
                do {
                    try acknowledgeRequest(request)
                    try rpcHistory.set(request, forTopic: params.data.topic, emmitedBy: .remote, transportType: .relay)
                    logger.debug("received message: \(params.data.message) on topic: \(params.data.topic)")
                    messagePublisherSubject.send((params.data.topic, params.data.message, params.data.publishedAt, params.data.attestation))
                } catch {
                    logger.error("RPC History 'set()' error: \(error)")
                }
            } else {
                logger.error("Unexpected request from network")
            }
        } else if let response = tryDecode(RPCResponse.self, from: payload) {
            switch response.outcome {
            case .response(let anyCodable):
                if let _ = try? anyCodable.get(Bool.self) {
                    requestAcknowledgePublisherSubject.send(response.id)
                } else if let subscriptionId = try? anyCodable.get(String.self) {
                    subscriptionResponsePublisherSubject.send((response.id, [subscriptionId]))
                } else if let subscriptionIds = try? anyCodable.get([String].self) {
                    subscriptionResponsePublisherSubject.send((response.id, subscriptionIds))
                }
            case .error(let rpcError):
                logger.error("Received RPC error from relay network: \(rpcError)")
            }
        } else {
            logger.error("Unexpected request/response from network")
        }
    }

    private func tryDecode<T: Decodable>(_ type: T.Type, from payload: String) -> T? {
        if let data = payload.data(using: .utf8),
           let response = try? JSONDecoder().decode(T.self, from: data) {
            return response
        } else {
            return nil
        }
    }

    private func acknowledgeRequest(_ request: RPCRequest) throws {
        let response = RPCResponse(matchingRequest: request, result: true)
        let message = try response.asJSONEncodedString()
        dispatcher.protectedSend(message) { [unowned self] in
            if let error = $0 {
                logger.debug("Failed to dispatch response: \(response), error: \(error)")
            } else {
                do {
                    try rpcHistory.resolve(response)
                } catch {
                    logger.debug("\(error)")
                }
            }
        }
    }
}
