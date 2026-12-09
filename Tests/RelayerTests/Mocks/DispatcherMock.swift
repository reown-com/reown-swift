import Foundation
import JSONRPC
import Combine
@testable import WalletConnectRelay

class DispatcherMock: Dispatching {
    var isSocketConnected: Bool = true
    

    private var publishers = Set<AnyCancellable>()
    private let socketConnectionStatusPublisherSubject = CurrentValueSubject<SocketConnectionStatus, Never>(.disconnected)
    var socketConnectionStatusPublisher: AnyPublisher<SocketConnectionStatus, Never> {
        return socketConnectionStatusPublisherSubject.eraseToAnyPublisher()
    }
    var networkConnectionStatusPublisher: AnyPublisher<NetworkConnectionStatus, Never> {
        return Just(.connected).eraseToAnyPublisher()
    }

    var sent = false
    var lastMessage: String = ""
    var onMessage: ((String) -> Void)?
    var lastConnectUnconditionally: Bool?
    /// Every message handed to the socket, in order.
    private(set) var sentMessages = [String]()
    /// While true, async sends wait for `releaseHeldSends()`, like a send waiting for the socket to connect.
    var holdSends = false
    private var heldSends = [CheckedContinuation<Void, Never>]()
    private let lock = NSLock()

    var heldSendsCount: Int {
        lock.lock(); defer { lock.unlock() }
        return heldSends.count
    }

    func releaseHeldSends() {
        lock.lock()
        let held = heldSends
        heldSends = []
        holdSends = false
        lock.unlock()
        held.forEach { $0.resume() }
    }

    /// While false, the simulated relay does not respond; deliver a response with `respondToLastRequest()`.
    var respondsToRequests = true

    func respondToLastRequest() {
        respond(to: lastMessage)
    }

    static func subscriptionId(for topic: String) -> String { "sub-id-\(topic)" }

    func protectedSend(_ string: String, connectUnconditionally: Bool, completion: @escaping (Error?) -> Void) {
        lastConnectUnconditionally = connectUnconditionally
        send(string, completion: completion)
    }
    
    // Keep the old signature for backward compatibility
    func protectedSend(_ string: String, completion: @escaping (Error?) -> Void) {
        protectedSend(string, connectUnconditionally: false, completion: completion)
    }

    func protectedSend(_ string: String) async throws {
        try await protectedSend(string, connectUnconditionally: false)
    }

    func protectedSend(_ string: String, connectUnconditionally: Bool) async throws {
        lastConnectUnconditionally = connectUnconditionally
        if holdSends {
            await withCheckedContinuation { continuation in
                lock.lock()
                heldSends.append(continuation)
                lock.unlock()
            }
        }
        try await send(string)
    }

    func connect() {
        socketConnectionStatusPublisherSubject.send(.connected)
    }

    func disconnect(closeCode: URLSessionWebSocketTask.CloseCode) {
        socketConnectionStatusPublisherSubject.send(.disconnected)
    }

    func send(_ string: String, completion: @escaping (Error?) -> Void) {
        sent = true
        lastMessage = string
        lock.lock()
        sentMessages.append(string)
        lock.unlock()

        usleep(20)
        if respondsToRequests {
            respond(to: string)
        }
    }

    private func respond(to string: String) {
        if let data = string.data(using: .utf8),
           let request = try? JSONDecoder().decode(RPCRequest.self, from: data) {
            // Simulate the response: subscription ids for subscribes, an acknowledgement otherwise
            let result: AnyCodable
            if let params = try? request.params?.get(BatchSubscribe.Params.self) {
                result = AnyCodable(params.topics.map(Self.subscriptionId))
            } else if request.method == Subscribe(params: .init(topic: "")).method, let params = try? request.params?.get(Subscribe.Params.self) {
                result = AnyCodable(Self.subscriptionId(for: params.topic))
            } else {
                result = AnyCodable(true)
            }
            let response = RPCResponse(matchingRequest: request, result: result)
            // Trigger the onMessage with the response to simulate an instant acknowledgment
            if let jsonResponse = try? response.asJSONEncodedString() {
                self.onMessage?(jsonResponse)
            }
        }
    }
    func send(_ string: String) async throws {
        send(string, completion: { _ in })
    }
}

extension DispatcherMock {

    func getRequestsSent() -> [RPCRequest] {
        lock.lock(); defer { lock.unlock() }
        return sentMessages.compactMap { try? JSONDecoder().decode(RPCRequest.self, from: Data($0.utf8)) }
    }

    func getLastRequestSent() -> RPCRequest {
        let data = lastMessage.data(using: .utf8)!
        return try! JSONDecoder().decode(RPCRequest.self, from: data)
    }
}
