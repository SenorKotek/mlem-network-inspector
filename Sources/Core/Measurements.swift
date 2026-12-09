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
