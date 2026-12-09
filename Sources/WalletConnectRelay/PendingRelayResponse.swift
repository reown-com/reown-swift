import Foundation
import Combine

/// Holds the relay's response to one request from the moment it is created.
///
/// Create it before the request is sent. The relay can answer before the send returns,
/// and a listener attached only after the send misses that response and times out.
final class PendingRelayResponse<Output> {
    private let lock = NSLock()
    private var response: Output?
    private var continuation: CheckedContinuation<Output, Error>?
    private var listener: AnyCancellable?

    init<P: Publisher>(_ publisher: P) where P.Output == Output, P.Failure == Never {
        listener = publisher
            .first()
            .sink { [weak self] in self?.resume(with: .success($0)) }
    }

    /// Returns the response, waiting up to `timeout` from this call if it has not arrived yet.
    /// Call it at most once.
    func value(timeout: DispatchTimeInterval, queue: DispatchQueue) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let response = response {
                lock.unlock()
                continuation.resume(returning: response)
                return
            }
            self.continuation = continuation
            lock.unlock()

            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.resume(with: .failure(RelayError.requestTimeout))
            }
        }
    }

    func cancel() {
        listener?.cancel()
    }

    /// Hands the result to the waiting caller, or keeps a response until the caller asks for it.
    private func resume(with result: Result<Output, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        if continuation == nil, case .success(let response) = result {
            self.response = response
        }
        lock.unlock()
        continuation?.resume(with: result)
    }
}
