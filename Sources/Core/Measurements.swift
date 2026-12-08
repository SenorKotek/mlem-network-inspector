import Foundation

struct ServiceChecker: Sendable {
    let transport: HTTPTransport
    var allowsFamilyProbes = true

    func check(_ services: [Service], deep: Bool,
               update: @Sendable @escaping (Probe) async -> Void) async {
        let jobs = services.filter(\.enabled).flatMap { service in
            service.endpoints.map { (service, $0) }
        }
        var pending = jobs.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                guard let job = pending.next() else { break }
                group.addTask { await check(job.0, job.1, deep: deep, update: update) }
            }
            while await group.next() != nil {
                guard !Task.isCancelled, let job = pending.next() else { continue }
                group.addTask { await check(job.0, job.1, deep: deep, update: update) }
            }
        }
    }

    private func check(_ service: Service, _ endpoint: Endpoint, deep: Bool,
                       update: @Sendable @escaping (Probe) async -> Void) async {
        for attempt in 0..<(deep ? 3 : 1) {
            guard !Task.isCancelled else { return }
            let date = Date()
            let reply = await transport.request(endpoint.url, method: endpoint.method.rawValue,
                timeout: endpoint.timeout, limit: 32_768, redirects: endpoint.followRedirects, permitTruncation: true)
            guard !Task.isCancelled else { return }
            let outcome = DiagnosticEngine.outcome(reply, expected: endpoint.expected)
            var probe = Probe(date: date, serviceID: service.id, serviceName: service.name, endpointID: endpoint.id,
                url: endpoint.url, method: endpoint.method, expectedCodes: endpoint.expected.sorted(),
                timeout: endpoint.timeout, followsRedirects: endpoint.followRedirects, state: outcome.0,
                statusCode: reply.status, metrics: reply.metrics, failure: outcome.1)

            if deep, attempt == 0, allowsFamilyProbes, transport.proxy == nil, !reply.metrics.proxied,
               let host = endpoint.url.host(percentEncoded: false) {
                let port = UInt16(endpoint.url.port ?? 443)
                let timeout = min(endpoint.timeout, 5)
                // Run the two family probes in sequence to keep the global worker ceiling.
                for version in [4, 6] where !Task.isCancelled {
                    let result = await AddressFamilyProbe.check(host: host, port: port, version: version, timeout: timeout)
                    probe.families.append(result)
                }
            }
            await update(probe)
        }
    }
}

struct SpeedTester: Sendable {
    let transport: HTTPTransport

    private struct Latency: Sendable {
        let value: Double?
        let finished: ContinuousClock.Instant
        let failure: DiagnosticFailure?
        let received: Int
    }

    func measure(server: SpeedServer, mib: Int, seconds: Int, allowsEcho: Bool = false,
                 update: @escaping @Sendable (SpeedResult) async -> Void) async -> SpeedResult {
        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start.advanced(by: .seconds(seconds))
        var result = SpeedResult(server: server, plannedMiB: mib, limitSeconds: seconds,
            samples: [], idle: [], loaded: [], transferredBytes: 0, duration: 0, failures: [])
        guard server.isValid, (4...64).contains(mib), (8...60).contains(seconds) else {
            result.failures.append(.init(kind: .unexpected, domain: "MlemSpeed", code: 1))
            return result
        }
        async let echo = measureEcho(allowed: allowsEcho, target: server.echoTarget)
        for _ in 0..<3 where !Task.isCancelled {
            guard let remaining = Self.remaining(until: deadline) else { break }
            let reply = await latency(server.download, timeout: min(remaining, 2))
            if let value = reply.value { result.idle.append(value) }
            if let failure = reply.failure { result.failures.append(failure) }
            result.transferredBytes += reply.received
        }

        // Divide the fixed payload budget between directions and three independent samples.
        let perDirection = mib * 1_048_576 / 2
        let sampleSizes = [perDirection / 8, perDirection * 3 / 8, perDirection / 2]
        let payload = Self.payload(length: sampleSizes.last ?? 0)
        var budget = mib * 1_048_576 - result.transferredBytes
        for size in sampleSizes {
            for direction in ThroughputSample.Direction.allCases {
                guard !Task.isCancelled, let remaining = Self.remaining(until: deadline), budget > 1024 else { break }
                let requested = min(size, budget - 1024)
                let target = direction == .download ? Self.downloadURL(server.download, bytes: requested) : server.upload
                let plannedBody = direction == .upload ? payload.prefix(requested) : nil
                let transferStart = clock.now
                async let loadedRequest = loadedLatency(server.download, timeout: min(remaining, 2))
                let reply = await transport.request(target, method: direction == .download ? "GET" : "POST",
                    body: plannedBody, timeout: min(remaining, 8), limit: direction == .download ? requested : 512,
                    cacheBust: true)
                let transferEnd = clock.now
                let loaded = await loadedRequest
                if let loaded, let value = loaded.value, loaded.finished <= transferEnd {
                    result.loaded.append(value)
                }
                let bytes = direction == .download ? reply.receivedBytes : reply.sentBytes
                let sent = max(0, reply.sentBytes)
                let spent = reply.receivedBytes + (direction == .upload ? max(sent, requested) : sent) + (loaded?.received ?? 0)
                budget -= spent
                result.transferredBytes += reply.receivedBytes + reply.sentBytes + (loaded?.received ?? 0)
                if let failure = reply.failure {
                    if failure.kind != .cancelled { result.failures.append(failure) }
                } else if let code = reply.status, (200...299).contains(code), bytes == requested, reply.seconds > 0 {
                    result.samples.append(ThroughputSample(direction: direction, elapsed: Self.seconds(start.duration(to: transferStart)),
                        duration: reply.seconds, bytes: bytes))
                } else {
                    result.failures.append(.init(kind: .unexpected, domain: "MlemSpeed", code: reply.status ?? 0))
                }
                result.duration = Self.seconds(start.duration(to: clock.now))
                await update(result)
            }
        }
        result.echo = await echo
        result.duration = Self.seconds(start.duration(to: clock.now))
        return result
    }

    private func measureEcho(allowed: Bool, target: String?) async -> EchoResult? {
        guard allowed, let target else { return nil }
        return await PacketLoss.measure(target)
    }

    private func loadedLatency(_ url: URL, timeout: Double) async -> Latency? {
        guard timeout > 0.06 else { return nil }
        do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
        return await latency(url, timeout: timeout - 0.05)
    }

    private func latency(_ url: URL, timeout: Double) async -> Latency {
        let result = await transport.request(Self.downloadURL(url, bytes: 0), timeout: timeout,
            limit: 512, cacheBust: true)
        let valid = result.status.map { (200...299).contains($0) } == true && result.failure == nil
        let failure = result.failure ?? (valid ? nil : .init(kind: .http, domain: "HTTP", code: result.status ?? 0))
        return Latency(value: valid ? result.metrics.ttfb : nil,
            finished: ContinuousClock().now, failure: failure, received: result.receivedBytes)
    }

    private static func downloadURL(_ url: URL, bytes: Int) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.queryItems = (components.queryItems ?? []).filter { $0.name != "bytes" }
            + [URLQueryItem(name: "bytes", value: String(bytes))]
        return components.url ?? url
    }

    private static func remaining(until deadline: ContinuousClock.Instant) -> Double? {
        let seconds = seconds(ContinuousClock().now.duration(to: deadline))
        return seconds > 0.1 ? seconds : nil
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private static func payload(length: Int) -> Data {
        // The payload contains random bytes only, with no user or device data.
        var data = Data(count: length)
        data.withUnsafeMutableBytes { rawBuffer in
            guard let address = rawBuffer.baseAddress else { return }
            arc4random_buf(address, length)
        }
        return data
    }
}
