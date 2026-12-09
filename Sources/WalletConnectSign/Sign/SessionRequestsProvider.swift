import Combine
import Foundation

class SessionRequestsProvider {
    private let historyService: HistoryServiceProtocol
    private var sessionRequestPublisherSubject = PassthroughSubject<(request: Request, context: VerifyContext?), Never>()
    private var lastEmitTime: Date?
    private let debounceInterval: TimeInterval = 0.4
    private let lock = NSLock()

    public var sessionRequestPublisher: AnyPublisher<(request: Request, context: VerifyContext?), Never> {
        sessionRequestPublisherSubject.eraseToAnyPublisher()
    }

    init(historyService: HistoryServiceProtocol) {
        self.historyService = historyService
    }

    func emitRequestIfPending() {
        guard let oldestRequest = nextRequestToEmit() else { return }
        sessionRequestPublisherSubject.send(oldestRequest)
    }

    /// Returns the oldest pending request unless one was emitted within the debounce interval.
    /// Callers come from several threads; the lock keeps two of them from emitting the same request.
    private func nextRequestToEmit() -> (request: Request, context: VerifyContext?)? {
        lock.lock()
        defer { lock.unlock() }

        let now = Date()
        if let lastEmitTime = lastEmitTime, now.timeIntervalSince(lastEmitTime) < debounceInterval {
            return nil
        }

        guard let oldestRequest = historyService.getPendingRequestsSortedByTimestamp().first else {
            // Nothing is emitted, so this call must not debounce the next one. Otherwise a request
            // that arrives within the debounce interval of an empty check is never delivered.
            return nil
        }

        lastEmitTime = now
        return oldestRequest
    }
}
