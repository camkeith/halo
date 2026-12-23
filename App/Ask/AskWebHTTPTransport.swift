import Foundation

nonisolated enum AskWebHTTPTransport {
    static let maximumBodyBytes = 256 * 1_024

    /// The authorizer calls resume synchronously while admission is still valid.
    typealias Start = @Sendable (_ resume: @Sendable () -> Void) -> Bool

    enum Failure: Error, Equatable {
        case rejected(status: Int)
        case invalidResponse
        case responseTooLarge
    }

    /// One answer as it arrives. `body` ends with the answer, and it throws once it is larger than the limit.
    struct Answer: Sendable {
        let response: HTTPURLResponse
        let body: AsyncThrowingStream<Data, any Error>

        var status: Int { response.statusCode }
    }

    // URLSession uses a serial delegate queue. Only delegate callbacks touch the size.
    final class ReceiveResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let answers: AsyncThrowingStream<Answer, any Error>
        private let answer: AsyncThrowingStream<Answer, any Error>.Continuation
        private let body = AsyncThrowingStream<Data, any Error>.makeStream()
        private let maximumBytes: Int
        private var size = 0

        init(maximumBytes: Int) {
            self.maximumBytes = maximumBytes
            (answers, answer) = AsyncThrowingStream.makeStream()
        }

        /// A redirect is never followed, so nothing sent with the request reaches another host.
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                answer.finish(throwing: Failure.invalidResponse)
                return completionHandler(.cancel)
            }
            let isTooLarge = response.expectedContentLength > maximumBytes
            if isTooLarge { body.continuation.finish(throwing: Failure.responseTooLarge) }
            answer.yield(Answer(response: http, body: body.stream))
            answer.finish()
            completionHandler(isTooLarge ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard data.count <= maximumBytes - size else {
                body.continuation.finish(throwing: Failure.responseTooLarge)
                dataTask.cancel()
                return
            }
            size += data.count
            body.continuation.yield(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            answer.finish(throwing: error ?? Failure.invalidResponse)
            body.continuation.finish(throwing: error)
        }
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        return configuration
    }

    /// Sends one request and hands its answer to `read` as it arrives. The request ends when this call does.
    static func answer<Value>(
        to request: URLRequest, configuration: URLSessionConfiguration = configuration(),
        maximumBytes: Int = maximumBodyBytes, start: Start, read: (Answer) async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let receiver = ReceiveResponse(maximumBytes: maximumBytes)
        let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let task = session.dataTask(with: request)
        guard start({ if !Task.isCancelled { task.resume() } }) else { throw CancellationError() }
        try Task.checkCancellation()

        var iterator = receiver.answers.makeAsyncIterator()
        let answer = try await iterator.next()
        try Task.checkCancellation()
        guard let answer else { throw Failure.invalidResponse }
        let value = try await read(answer)
        try Task.checkCancellation()
        return value
    }

    /// The whole body of an answer that succeeded.
    static func body(
        for request: URLRequest, configuration: URLSessionConfiguration = configuration(), start: Start
    ) async throws -> Data {
        try await answer(to: request, configuration: configuration, start: start) { answer in
            guard (200..<300).contains(answer.status) else { throw Failure.rejected(status: answer.status) }
            var body = Data()
            for try await data in answer.body { body += data }
            return body
        }
    }
}
