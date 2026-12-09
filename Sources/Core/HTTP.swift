import os
import Foundation
import Network
import Security
import Darwin

struct HTTPResult: Sendable {
    var status: Int?
    var body = Data()
    var metrics = HTTPMetrics()
    var failure: DiagnosticFailure?
    var receivedBytes = 0
    var sentBytes = 0
    var seconds: Double = 0
    var downloadWindow: DateInterval?
    var uploadWindow: DateInterval?
}

struct HTTPTransport: Sendable {
    var proxy: Proxy?
    var credentials: Credentials?
    var protocolClasses: [AnyClass] = []

    func request(_ url: URL, method: String = "GET", body: Data? = nil, timeout: Double = 8,
                 limit: Int = 1024, storeBody: Bool = false, redirects: Bool = false,
                 permitTruncation: Bool = false, cacheBust: Bool = false, identityEncoding: Bool = false) async -> HTTPResult {
        guard url.isDiagnosticHTTPS else {
            return HTTPResult(failure: .init(kind: .unexpected, domain: "MlemURL", code: 1))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        if !protocolClasses.isEmpty { configuration.protocolClasses = protocolClasses }

        if let proxy {
            guard proxy.isValid, let port = NWEndpoint.Port(rawValue: proxy.port) else {
                return HTTPResult(failure: .init(kind: .unexpected, domain: "MlemProxy", code: 1))
            }
            let endpoint = NWEndpoint.hostPort(host: .init(proxy.host), port: port)
            let options = proxy.kind == .https ? NWProtocolTLS.Options() : nil
            var config = proxy.kind == .socks
                ? ProxyConfiguration(socksv5Proxy: endpoint)
                : ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: options)
            config.allowFailover = false
            if let credentials { config.applyCredential(username: credentials.username, password: credentials.password) }
            configuration.proxyConfigurations = [config]
        }

        var requestURL = url
        if cacheBust, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = (components.queryItems ?? []) + [.init(name: "mlem", value: UUID().uuidString)]
            requestURL = components.url ?? url
        }
        var request = URLRequest(url: requestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        if identityEncoding { request.setValue("identity", forHTTPHeaderField: "Accept-Encoding") }
        if body != nil { request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type") }

        let (stream, continuation) = AsyncStream<HTTPResult>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let delegate = RequestDelegate(limit: limit, storeBody: storeBody, redirects: redirects,
                                       permitTruncation: permitTruncation, continuation: continuation)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        let watchdog = Task {
            try await Task.sleep(for: .seconds(timeout))
            delegate.expire(task)
        }
        defer {
            watchdog.cancel()
            session.finishTasksAndInvalidate()
        }
        return await withTaskCancellationHandler {
            task.resume()
            for await result in stream { return result }
            return HTTPResult(failure: .init(kind: .cancelled, domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        } onCancel: {
            task.cancel()
        }
    }
}

private final class RequestDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // Foundation delivers delegate callbacks on its serial delegate queue. The deadline only
    // touches the task and this separate synchronized flag.
    private let expired = OSAllocatedUnfairLock(initialState: false)
    private let limit: Int
    private let storeBody: Bool
    private let redirects: Bool
    private let permitTruncation: Bool
    private let continuation: AsyncStream<HTTPResult>.Continuation
    private let start = ContinuousClock.now
    private var result = HTTPResult()
    private var redirectCount = 0
    private var redirectError: DiagnosticFailure?
    private var capped = false

    init(limit: Int, storeBody: Bool, redirects: Bool, permitTruncation: Bool,
         continuation: AsyncStream<HTTPResult>.Continuation) {
        self.limit = limit
        self.storeBody = storeBody
        self.redirects = redirects
        self.permitTruncation = permitTruncation
        self.continuation = continuation
    }

    func expire(_ task: URLSessionTask) {
        expired.withLock { $0 = true }
        task.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        result.status = (response as? HTTPURLResponse)?.statusCode
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let remaining = max(0, limit - result.receivedBytes)
        result.receivedBytes += data.count
        if storeBody { result.body.append(data.prefix(remaining)) }
        if data.count > remaining {
            capped = true
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard redirects else { completionHandler(nil); return }
        guard redirectCount < 5, request.url?.isDiagnosticHTTPS == true else {
            redirectError = .init(kind: redirectCount >= 5 ? .redirects : .unexpected,
                                  domain: "MlemRedirect", code: response.statusCode)
            completionHandler(nil)
            return
        }
        redirectCount += 1
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last else { return }
        let cached = last.resourceFetchType == .localCache
        let reused = last.isReusedConnection
        let tcp: Double? = (cached || reused || last.networkProtocolName?.hasPrefix("h3") == true)
            ? nil : Self.ms(last.connectStartDate, last.secureConnectionStartDate ?? last.connectEndDate)
        if !cached {
            result.downloadWindow = Self.interval(last.responseStartDate, last.responseEndDate)
            if let requestEnd = last.requestEndDate, let responseStart = last.responseStartDate, requestEnd <= responseStart {
                result.uploadWindow = Self.interval(last.requestStartDate, responseStart)
            }
        }
        result.metrics = HTTPMetrics(
            dns: cached || reused ? nil : Self.ms(last.domainLookupStartDate, last.domainLookupEndDate),
            tcp: tcp,
            tls: cached || reused ? nil : Self.ms(last.secureConnectionStartDate, last.secureConnectionEndDate),
            ttfb: cached ? nil : Self.ms(last.requestStartDate, last.responseStartDate),
            total: metrics.taskInterval.duration * 1000,
            httpVersion: last.networkProtocolName,
            tlsVersion: Self.tlsName(last.negotiatedTLSProtocolVersion),
            remoteIP: last.remoteAddress,
            bytes: cached || last.responseEndDate == nil ? nil : Int(last.countOfResponseBodyBytesReceived),
            reused: reused, cached: cached, proxied: last.isProxyConnection, redirected: metrics.redirectCount
        )
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        result.status = (task.response as? HTTPURLResponse)?.statusCode ?? result.status
        let duration = start.duration(to: ContinuousClock.now).components
        result.seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        result.metrics.total = capped ? nil : result.metrics.total ?? result.seconds * 1000
        result.metrics.truncated = capped
        result.metrics.redirected = redirectCount
        result.sentBytes = Int(max(0, task.countOfBytesSent))
        if let redirectError {
            result.failure = redirectError
        } else if expired.withLock({ $0 }) {
            result.failure = .init(kind: .timeout, domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        } else if capped {
            if !permitTruncation {
                result.failure = .init(kind: .responseLimit, domain: "MlemHTTP", code: limit)
            }
        } else if let error {
            result.failure = DiagnosticEngine.classify(error)
        }
        if result.status == nil && result.failure == nil {
            result.failure = .init(kind: .unexpected, domain: "MlemHTTP", code: 1)
        }
        continuation.yield(result)
        continuation.finish()
    }

    private static func interval(_ start: Date?, _ end: Date?) -> DateInterval? {
        guard let start, let end, end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    private static func ms(_ start: Date?, _ end: Date?) -> Double? {
        guard let start, let end, end >= start else { return nil }
        return end.timeIntervalSince(start) * 1000
    }

    private static func tlsName(_ version: tls_protocol_version_t?) -> String? {
        guard let version else { return nil }
        switch version {
        case .TLSv10: return "TLS 1.0"
        case .TLSv11: return "TLS 1.1"
        case .TLSv12: return "TLS 1.2"
        case .TLSv13: return "TLS 1.3"
        default: return String(format: "0x%04X", version.rawValue)
        }
    }
}

enum DiagnosticEngine {
    static func classify(_ error: any Error) -> DiagnosticFailure {
        let error = error as NSError
        var kind: FailureKind = .other
        if error.domain == NSURLErrorDomain {
            switch error.code {
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: kind = .dns
            case NSURLErrorCannotConnectToHost: kind = .tcp
            case NSURLErrorNetworkConnectionLost: kind = .tcp
            case NSURLErrorSecureConnectionFailed, NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired: kind = .tls
            case NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid: kind = .certificate
            case NSURLErrorTimedOut: kind = .timeout
            case NSURLErrorNotConnectedToInternet: kind = .offline
            case NSURLErrorHTTPTooManyRedirects, NSURLErrorRedirectToNonExistentLocation: kind = .redirects
            case NSURLErrorBadServerResponse, NSURLErrorCannotParseResponse: kind = .unexpected
            case NSURLErrorCancelled: kind = .cancelled
            default: break
            }
        }
        if kind != .tls, kind != .certificate, let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError,
           cause.domain == NSPOSIXErrorDomain {
            return posix(cause.code)
        }
        return error.domain == NSPOSIXErrorDomain
            ? posix(error.code) : .init(kind: kind, domain: error.domain, code: error.code)
    }

    static func posix(_ code: Int, phase: FailureKind = .tcp) -> DiagnosticFailure {
        let kind: FailureKind
        switch Int32(code) {
        case ECONNREFUSED: kind = .refused
        case ECONNRESET: kind = .reset
        case ENETUNREACH, ENETDOWN: kind = .networkUnreachable
        case EHOSTUNREACH, EHOSTDOWN: kind = .hostUnreachable
        case ETIMEDOUT: kind = phase == .dns ? .dnsTimeout : .tcpTimeout
        default: kind = phase
        }
        return .init(kind: kind, domain: NSPOSIXErrorDomain, code: code)
    }

    static func outcome(_ reply: HTTPResult, expected: [Int]) -> (ServiceState, DiagnosticFailure?) {
        if let failure = reply.failure { return (.down, failure) }
        guard let code = reply.status else { return (.down, .init(kind: .unexpected, domain: "HTTP", code: 0)) }
        if expected.contains(code) { return (.ready, nil) }
        return (.partial, .init(kind: (400...599).contains(code) ? .http : .unexpected, domain: "HTTP", code: code))
    }
}
