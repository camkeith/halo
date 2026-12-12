#if DEBUG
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

        // URLSession uses a serial delegate queue. Only delegate callbacks touch the body.
        final class ReceiveResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
            private let result: AsyncThrowingStream<Data, Error>.Continuation
            private var body: Data?

            init(_ result: AsyncThrowingStream<Data, Error>.Continuation) {
                self.result = result
            }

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
                let failure: Failure?
                if let http = response as? HTTPURLResponse {
                    if !(200..<300).contains(http.statusCode) {
                        failure = .rejected(status: http.statusCode)
                    } else if response.expectedContentLength > maximumBodyBytes {
                        failure = .responseTooLarge
                    } else {
                        failure = nil
                    }
                } else {
                    failure = .invalidResponse
                }
                if let failure {
                    result.finish(throwing: failure)
                    completionHandler(.cancel)
                } else {
                    body = Data()
                    completionHandler(.allow)
                }
            }

            func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
                guard let size = body?.count else { return }
                guard data.count <= maximumBodyBytes - size else {
                    body = nil
                    result.finish(throwing: Failure.responseTooLarge)
                    dataTask.cancel()
                    return
                }
                body?.append(data)
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
                if let error {
                    result.finish(throwing: error)
                } else if let body {
                    result.yield(body)
                    result.finish()
                } else {
                    result.finish(throwing: Failure.invalidResponse)
                }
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

        static func body(
            for request: URLRequest, configuration: URLSessionConfiguration = configuration(), start: Start
        ) async throws -> Data {
            try Task.checkCancellation()
            let (bodies, result) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
            let session = URLSession(
                configuration: configuration, delegate: ReceiveResponse(result), delegateQueue: nil)
            defer { session.invalidateAndCancel() }

            let task = session.dataTask(with: request)
            guard start({ if !Task.isCancelled { task.resume() } }) else { throw CancellationError() }
            try Task.checkCancellation()

            var iterator = bodies.makeAsyncIterator()
            let body = try await iterator.next()
            try Task.checkCancellation()
            guard let body else { throw Failure.invalidResponse }
            return body
        }
    }
#endif
