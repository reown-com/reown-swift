import Combine
import Foundation

class SessionRequestsProvider {
    private let historyService: HistoryServiceProtocol
    private var sessionRequestPublisherSubject = PassthroughSubject<(request: Request, context: VerifyContext?), Never>()
    private var lastEmitTime: Date?
    private let debounceInterval: TimeInterval = 0.4

    public var sessionRequestPublisher: AnyPublisher<(request: Request, context: VerifyContext?), Never> {
        sessionRequestPublisherSubject.eraseToAnyPublisher()
    }

    init(historyService: HistoryServiceProtocol) {
        self.historyService = historyService
    }

    func emitRequestIfPending() {
        let now = Date()
        if let lastEmitTime = lastEmitTime, now.timeIntervalSince(lastEmitTime) < debounceInterval {
            return
        }

        guard let oldestRequest = historyService.getPendingRequestsSortedByTimestamp().first else {
            // Nothing was emitted, so this call must not debounce the next one. Otherwise a request
            // that arrives within the debounce interval of an empty check is never delivered.
            return
        }

        lastEmitTime = now
        sessionRequestPublisherSubject.send(oldestRequest)
    }
}
