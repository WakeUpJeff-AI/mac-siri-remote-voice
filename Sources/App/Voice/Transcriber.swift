//
//  Transcriber.swift — sends one request built by TranscriptionRequest (SRVCore) and returns
//  the text on the main thread. Ephemeral session: nothing cached on disk; redirects are followed
//  only to https on the same host. One automatic retry on a connection-level network error (not
//  on HTTP errors or a 30 s timeout).
//
import Foundation

enum Transcriber {
    private static let session = URLSession(configuration: .ephemeral, delegate: RedirectGuard(),
                                            delegateQueue: nil)

    /// The request carries the API key: never follow a redirect off https or to another host.
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            let from = task.originalRequest?.url
            let to = request.url
            let allowed = to?.scheme?.lowercased() == "https" && to?.host?.lowercased() == from?.host?.lowercased()
            if !allowed { Log.error("transcribe: refused redirect (HTTP \(response.statusCode))") }
            completionHandler(allowed ? request : nil)
        }
    }

    private static let retryableCodes: Set<URLError.Code> = [
        .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
        .cannotFindHost, .dnsLookupFailed,
    ]

    static func send(_ request: URLRequest, retriesLeft: Int = 1,
                     completion: @escaping (Result<String, Error>) -> Void) {
        session.dataTask(with: request) { data, response, error in
            if let error {
                if let urlError = error as? URLError, retryableCodes.contains(urlError.code), retriesLeft > 0 {
                    Log.info("transcribe: network error \(urlError.code.rawValue), retrying")
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                        send(request, retriesLeft: retriesLeft - 1, completion: completion)
                    }
                    return
                }
                return DispatchQueue.main.async { completion(.failure(error)) }
            }
            guard let http = response as? HTTPURLResponse, let data else {
                return DispatchQueue.main.async { completion(.failure(TranscriptionRequest.Failure.badResponse)) }
            }
            let result = TranscriptionRequest.parse(status: http.statusCode, body: data).mapError { $0 as Error }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    /// Chinese message for the HUD. Never contains the key or the transcript.
    static func describe(_ error: Error) -> String {
        if let failure = error as? TranscriptionRequest.Failure {
            switch failure {
            case .insecureEndpoint: return "转写地址必须是 https:// 开头，请检查设置"
            case .badResponse: return "OpenAI 的返回内容看不懂"
            case .http(401, _): return "OpenAI 拒绝了 API key（401），请在设置里检查"
            case .http(429, let message): return "OpenAI 限流或额度不足（429）：\(message)"
            case .http(let status, let message): return "OpenAI 返回 HTTP \(status)：\(message)"
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "转文字超时（30 秒），请重试"
            case .notConnectedToInternet, .networkConnectionLost: return "网络未连接，转文字失败"
            default: return "网络错误，转文字失败（\(urlError.code.rawValue)）"
            }
        }
        return "转文字失败：\(error.localizedDescription)"
    }
}
