import AppKit
import Foundation
import Observation
import ServiceManagement
import UserNotifications

@MainActor @Observable
final class AppModel {
    var preferences: Preferences { didSet { persist(preferences, key: "preferences") } }
    private(set) var profiles: [Profile] { didSet { persist(profiles, key: "profiles") } }
    private(set) var globalCatalog: Catalog { didSet { persist(globalCatalog, key: "catalog") } }
    private(set) var runs: [Run] = []
    private(set) var events: [NetworkEvent] = []
    private(set) var snapshot: NetworkSnapshot?
    private(set) var publicNetwork: PublicNetwork?
    private(set) var previousPublicNetwork: PublicNetwork?
    private(set) var observedDNS: ObservedDNS?
    private(set) var liveRun: Run?
    private(set) var expectedProbes = 0
    private(set) var pendingServiceIDs: Set<UUID> = []
    private(set) var cancelling = false
    private(set) var notificationsAllowed = false
    private(set) var loginStatus: SMAppService.Status = .notRegistered
    var notice: AppNotice?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storage: HistoryStorage
    @ObservationIgnored private let inspector = NetworkInspector()
    @ObservationIgnored private let builtIn: Catalog
    @ObservationIgnored private var path = PathState()
    @ObservationIgnored private var pathTask: Task<Void, Never>?
    @ObservationIgnored private var snapshotTask: Task<Void, Never>?
    @ObservationIgnored private var configurationTask: Task<Void, Never>?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: [NSObjectProtocol] = []
    @ObservationIgnored private var notificationDates: [String: Date] = [:]
    @ObservationIgnored private var pausedForSleep = false
    @ObservationIgnored private var lastPrune = Date.distantPast
    @ObservationIgnored private let notificationDelegate = ForegroundNotifications()
    @ObservationIgnored private var clearing = false
    @ObservationIgnored private let isolated: Bool

    init(isolated testIsolation: Bool? = nil) {
        let process = ProcessInfo.processInfo
        let demoAutomation = testIsolation ?? (process.environment["MLEM_UI_TESTING"] == "1"
            || process.arguments.contains("--ui-testing")
            || process.environment["XCTestConfigurationFilePath"] != nil)
        isolated = demoAutomation
        let selectedDefaults = demoAutomation ? UserDefaults(suiteName: "mlem-tests-\(UUID())")! : .standard
        defaults = selectedDefaults
        let support = demoAutomation
            ? FileManager.default.temporaryDirectory.appendingPathComponent("mlem-tests-\(UUID())")
            : URL.applicationSupportDirectory.appendingPathComponent("Mlem Network Inspector")
        storage = HistoryStorage(url: support.appendingPathComponent("History.sqlite"))
        let decoder = JSONDecoder()
        func load<T: Decodable>(_ key: String, as type: T.Type) -> T? {
            selectedDefaults.data(forKey: key).flatMap { try? decoder.decode(type, from: $0) }
        }
        let source = try? Catalog.bundled()
        builtIn = source ?? Catalog(services: [])
        let savedCatalog = load("catalog", as: Catalog.self)
        globalCatalog = savedCatalog?.removingRetiredServices() ?? builtIn
        let savedProfiles = load("profiles", as: [Profile].self)
        profiles = savedProfiles?.map { $0.removingRetiredServices() } ?? [Profile(id: Profile.systemID)]
        var storedPreferences = load("preferences", as: Preferences.self) ?? .init()
        let needsSpeedDefaults = storedPreferences.speedDefaultsUpdated != true
        if needsSpeedDefaults && storedPreferences.speedServer == .cloudflare
            && storedPreferences.speedMiB == 24 && storedPreferences.speedSeconds == 20 {
            let limits = SpeedBudget.standard.limits!
            storedPreferences.speedMiB = limits.mib
            storedPreferences.speedSeconds = limits.seconds
        }
        storedPreferences.speedDefaultsUpdated = true
        if demoAutomation { storedPreferences.onboarding = false }
        preferences = storedPreferences
        if let savedCatalog, savedCatalog.services.count != globalCatalog.services.count {
            persist(globalCatalog, key: "catalog")
        }
        if let savedProfiles, zip(savedProfiles, profiles).contains(where: {
            $0.monitor.serviceIDs != $1.monitor.serviceIDs || $0.catalog?.services.count != $1.catalog?.services.count
        }) {
            persist(profiles, key: "profiles")
        }
        if needsSpeedDefaults && !demoAutomation { persist(preferences, key: "preferences") }
        if source == nil { notice = .init(key: "error.bundle") }
    }

    var l: Localization { Localization(preferences.language) }
    var profile: Profile {
        profiles.first { $0.id == preferences.activeProfileID } ?? Profile(id: Profile.systemID)
    }
    var catalog: Catalog { profile.catalog ?? globalCatalog }
    var running: Bool { runTask != nil }
    var lastRun: Run? { runs.first { $0.profileID == profile.id && !$0.probes.isEmpty } }
    var latestSpeed: SpeedResult? {
        if let run = liveRun, run.mode == .speed || run.speed != nil { return run.speed }
        return runs.first { $0.profileID == profile.id && $0.speed != nil }?.speed
    }
    var integrity: [IntegrityFinding] {
        ConnectionIntegrity.findings(snapshot: snapshot, publicNetwork: publicNetwork, profile: profile,
            previous: previousPublicNetwork, detectsPublicIP: preferences.externalIP, observedDNS: observedDNS)
    }

    func startApplication() {
        guard pathTask == nil else { return }
        pathTask = Task { [weak self, inspector] in
            for await path in inspector.updates() {
                guard let self, !Task.isCancelled else { break }
                self.path = path
                await refreshSnapshot()
            }
        }
        configurationTask = Task { [weak self, inspector] in
            for await _ in inspector.configurationChanges() {
                guard let self, !Task.isCancelled else { break }
                if !pausedForSleep { await refreshSnapshot() }
            }
        }
        snapshotTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard let self else { return }
                if !pausedForSleep { await refreshSnapshot() }
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        subscriptions.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
            [weak self] _ in Task { @MainActor in await self?.handleSleep() }
        })
        subscriptions.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
            [weak self] _ in Task { @MainActor in await self?.handleWake() }
        })
        if !isolated {
            loginStatus = SMAppService.mainApp.status
            UNUserNotificationCenter.current().delegate = notificationDelegate
        }
        Task { await prune(); await refreshNotificationPermission() }
        schedule()
    }

    func changeProfile(_ id: UUID) {
        guard !running, id != preferences.activeProfileID, profiles.contains(where: { $0.id == id }) else { return }
        preferences.activeProfileID = id
        publicNetwork = nil
        previousPublicNetwork = nil
        schedule()
        Task { await loadPublicHistory() }
    }

    func saveProfile(_ profile: Profile, credentials: CredentialsUpdate = .unchanged) throws {
        guard !running else { throw InputError.invalidValue }
        guard profile.isValid else { throw InputError.invalidValue }
        let monitor = profile.monitor
        guard (1...1440).contains(monitor.intervalMinutes), (1...60_000).contains(monitor.latencyThreshold),
              [.mlem, .blep].contains(monitor.mode), monitor.serviceIDs.count <= 20 else { throw InputError.invalidValue }
        guard !profiles.contains(where: { $0.id != profile.id && !$0.name.isEmpty
            && $0.name.localizedCaseInsensitiveCompare(profile.name) == .orderedSame }) else { throw InputError.duplicateName }
        if profile.proxy == nil {
            if profiles.first(where: { $0.id == profile.id })?.proxy != nil {
                try SecureStorage.set(nil, for: profile.id)
            }
        } else {
            switch credentials {
            case .unchanged: break
            case .remove: try SecureStorage.set(nil, for: profile.id)
            case .replace(let value): try SecureStorage.set(value, for: profile.id)
            }
        }
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        if self.profile.id == profile.id { schedule() }
    }

    enum CredentialsUpdate { case unchanged, remove, replace(Credentials) }

    func deleteProfile(_ profile: Profile) {
        guard !running, profile.id != Profile.systemID else { return }
        do {
            if profile.proxy != nil { try SecureStorage.set(nil, for: profile.id) }
            profiles.removeAll { $0.id == profile.id }
            if self.profile.id == Profile.systemID && preferences.activeProfileID == profile.id {
                changeProfile(Profile.systemID)
            }
        } catch { report(error, key: "error.keychain") }
    }

    func saveCatalog(_ catalog: Catalog) throws {
        let catalog = try catalog.removingRetiredServices().validated()
        if profile.catalog != nil {
            var profile = self.profile
            profile.catalog = catalog
            try saveProfile(profile)
        } else {
            globalCatalog = catalog
        }
    }

    func resetCatalog() throws { try saveCatalog(builtIn) }

    func useSpeedServer(_ server: SpeedServer) {
        guard !running else { return }
        let current = preferences.speedServer
        if current != .cloudflare && current != .cloudflareH3 {
            preferences.alternateSpeedServer = current
        }
        preferences.speedServer = server
        if server != .cloudflare && server != .cloudflareH3 {
            preferences.alternateSpeedServer = server
        }
    }


    func setMonitoring(_ enabled: Bool) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index].monitor.enabled = enabled
        }
        schedule()
    }

    func displayStatus(for service: Service, summary: ServiceSummary) -> (state: ServiceState, isSlow: Bool) {
        let state: ServiceState = pendingServiceIDs.contains(service.id) ? .checking : summary.state
        let isSlow = state == .ready && summary.latency.median.map { $0 >= profile.monitor.latencyThreshold } == true
        return (state, isSlow)
    }

    func state(for service: Service) -> ServiceSummary {
        let live = liveRun?.probes.filter { $0.serviceID == service.id } ?? []
        if !live.isEmpty { return ServiceSummary(probes: live) }
        let recent = runs.first { run in
            run.profileID == profile.id && run.probes.contains { $0.serviceID == service.id }
        }
        return ServiceSummary(probes: recent?.probes.filter { $0.serviceID == service.id } ?? [])
    }

    func start(_ mode: TestMode, services forcedIDs: Set<UUID>? = nil, automated: Bool = false,
               speedConsent: Bool = false, snapshotOnly: Bool = false, resolverConsent: Bool = false) {
        guard !running, !clearing, mode != .speed || speedConsent else { return }
        let chosenProfile = profile
        let prefs = preferences
        let targets = catalog.services.filter { service in
            service.enabled && (forcedIDs?.contains(service.id) ?? true) && !snapshotOnly
        }
        var selected = targets
        if automated {
            // Reserve room for a three-attempt Deep Test without producing bursts.
            var budget = mode == .blep ? 20 : 48
            selected = targets.prefix(20).compactMap { service in
                guard budget > 0 else { return nil }
                var service = service
                service.endpoints = Array(service.endpoints.prefix(budget))
                budget -= service.endpoints.count
                return service
            }
        }
        if mode == .speed { selected = [] }
        let credentials: Credentials?
        do { credentials = chosenProfile.proxy == nil ? nil : try SecureStorage.read(chosenProfile.id) }
        catch { report(error, key: "error.keychain"); return }
        let transport = HTTPTransport(proxy: chosenProfile.proxy, credentials: credentials)
        let now = Date()
        liveRun = Run(started: now, finished: now, mode: mode, profileID: chosenProfile.id,
            profileName: chosenProfile.name, automatic: automated)
        expectedProbes = selected.reduce(0) { $0 + $1.endpoints.count } * (mode == .blep ? 3 : 1)
        pendingServiceIDs = mode == .speed ? [] : Set(selected.map(\.id))
        cancelling = false
        runTask = Task { [weak self] in
            guard let self else { return }
            await execute(mode, profile: chosenProfile, preferences: prefs, services: selected,
                automated: automated, speedConsent: speedConsent, resolverConsent: resolverConsent, transport: transport)
        }
    }

    func cancel() {
        guard running else { return }
        cancelling = true
        runTask?.cancel()
    }

    private func execute(_ mode: TestMode, profile: Profile, preferences prefs: Preferences, services: [Service],
                         automated: Bool, speedConsent: Bool, resolverConsent: Bool, transport: HTTPTransport) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(max(1, min(prefs.derpMinutes, 360)) * 60))
        let initial = await refreshSnapshot()
        liveRun?.snapshot = initial
        if prefs.externalIP, !Task.isCancelled {
            await observePublic(transport: transport, preferences: prefs, profile: profile, continuous: mode == .derp || automated)
        }
        if resolverConsent, !Task.isCancelled {
            let observation = await inspector.observedDNS()
            if !Task.isCancelled {
                observedDNS = observation
                liveRun?.observedDNS = observation
            }
        }
        let checker = ServiceChecker(transport: transport, allowsFamilyProbes: !initial.systemProxy && !automated)
        if mode == .derp {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in
                    guard let self else { return }
                    await continuous(checker, services: services, deadline: deadline, transport: transport,
                        preferences: prefs, profile: profile)
                }
                group.addTask {
                    try? await clock.sleep(until: deadline)
                }
                _ = await group.next()
                group.cancelAll()
            }
        } else if mode != .speed {
            await checker.check(services, deep: mode == .blep) { [weak self] probe in await self?.record(probe) }
        }
        if speedConsent, !Task.isCancelled {
            let speed = await SpeedTester(transport: transport).measure(server: prefs.speedServer,
                mib: prefs.speedMiB, seconds: prefs.speedSeconds, allowsEcho: profile.proxy == nil && !initial.systemProxy) { [weak self] result in
                await self?.updateSpeed(result)
            }
            updateSpeed(speed)
        }

        if var finished = liveRun {
            finished.finished = Date()
            finished.cancelled = Task.isCancelled
            if !finished.cancelled, automated {
                finished.events += await changes(for: finished, profile: profile)
            }
            if !clearing {
                do {
                    try await storage.save(finished)
                    runs.insert(finished, at: 0)
                    if runs.count > 160 { runs.removeLast(runs.count - 160) }
                } catch { report(error, key: "error.history") }
            }
        }
        if !clearing, Date.now.timeIntervalSince(lastPrune) > 86400 { await prune() }
        liveRun = nil
        pendingServiceIDs.removeAll()
        runTask = nil
        cancelling = false
        if !clearing, !automated, prefs.recognizeProfile, !Task.isCancelled,
           let recognized = ConnectionIntegrity.recognize(profiles, snapshot: snapshot, network: publicNetwork, current: profile),
           recognized.id != profile.id {
            changeProfile(recognized.id)
        }
    }

    private func continuous(_ checker: ServiceChecker, services: [Service], deadline: ContinuousClock.Instant,
                            transport: HTTPTransport, preferences: Preferences, profile: Profile) async {
        let clock = ContinuousClock()
        var lastLookup = clock.now
        let endpoints = services.reduce(0) { $0 + $1.endpoints.count }
        let rateLimitedInterval = Int(ceil(Double(endpoints) * 60 / 48))
        var previousRound: Run?
        var roundNumber = 0
        while clock.now < deadline, !Task.isCancelled {
            let began = clock.now
            let previousCount = liveRun?.probes.count ?? 0
            pendingServiceIDs = Set(services.map(\.id))
            let measuredRound = roundNumber
            await checker.check(services, deep: false) { [weak self] sample in
                var sample = sample
                sample.round = measuredRound
                await self?.record(sample)
            }
            roundNumber += 1
            if var round = liveRun, !Task.isCancelled {
                round.probes = Array(round.probes.dropFirst(previousCount))
                if let previousRound {
                    let events = await changes(for: round, profile: profile, previous: previousRound)
                    liveRun?.events += events
                }
                previousRound = round
            }
            if preferences.externalIP, !Task.isCancelled, lastLookup.duration(to: clock.now) >= .seconds(60) {
                lastLookup = clock.now
                await observePublic(transport: transport, preferences: preferences, profile: profile, continuous: true)
            }
            let interval = began.advanced(by: .seconds(max(10, preferences.derpIntervalSeconds, rateLimitedInterval)))
            do { try await clock.sleep(until: min(deadline, max(clock.now.advanced(by: .seconds(1)), interval))) }
            catch { return }
        }
    }

    private func record(_ probe: Probe) {
        liveRun?.probes.append(probe)
        guard let run = liveRun,
              let service = catalog.services.first(where: { $0.id == probe.serviceID }) else { return }
        let count = run.probes.count { $0.serviceID == probe.serviceID }
        if run.mode == .derp || count >= service.endpoints.count * (run.mode == .blep ? 3 : 1) {
            pendingServiceIDs.remove(probe.serviceID)
        }
    }

    private func updateSpeed(_ result: SpeedResult) {
        liveRun?.speed = result
    }

    @discardableResult private func refreshSnapshot() async -> NetworkSnapshot {
        let current = await inspector.snapshot(path)
        if let last = snapshot, current.date < last.date { return last }
        let last = snapshot
        if last == nil || last?.matchesConfiguration(current) == false {
            snapshot = current
            if last != nil { observedDNS = nil }
        }
        if let last, !last.matchesConfiguration(current), profile.monitor.enabled || liveRun?.mode == .derp {
            await recordEvent(.init(date: current.date, kind: .configuration))
            if last.connected == true && current.connected == false {
                await recordEvent(.init(date: current.date, kind: .wentDown))
            } else if last.connected == false && current.connected == true {
                await recordEvent(.init(date: current.date, kind: .recovered))
            }
        }
        return current
    }

    private func observePublic(transport: HTTPTransport, preferences: Preferences, profile: Profile, continuous: Bool) async {
        let network = await inspector.publicNetwork(transport: transport, geoEnabled: preferences.geolocation)
        guard !Task.isCancelled else { return }
        let last = publicNetwork
        previousPublicNetwork = last
        publicNetwork = network
        liveRun?.publicNetwork = network
        if continuous, let last,
           [(last.ipv4, network.ipv4), (last.ipv6, network.ipv6)].contains(where: { old, new in
               guard let old, let new else { return false }
               return !NetworkInspector.equalIP(old, new)
           }) {
            await recordEvent(.init(date: Date(), kind: .ipChanged))
        }
    }

    private func changes(for run: Run, profile: Profile, previous: Run? = nil) async -> [NetworkEvent] {
        let recent = runs.filter { $0.profileID == profile.id && !$0.cancelled && !$0.probes.isEmpty }
        let reference: Run?
        if let previous { reference = previous }
        else { reference = try? await storage.runs(.init(profile: profile.id, limit: 25))
            .first { !$0.cancelled && !$0.probes.isEmpty } }
        guard let reference else { return [] }
        var events: [NetworkEvent] = []
        for (service, probes) in Dictionary(grouping: run.probes, by: \.serviceID) {
            let old = reference.probes.filter { $0.serviceID == service }
            let prior = old.isEmpty && previous == nil ? (recent.first { $0.probes.contains { $0.serviceID == service } }?
                .probes.filter { $0.serviceID == service } ?? []) : old
            guard !prior.isEmpty else { continue }
            let comparable = ComparisonEngine.comparableProbes([prior, probes])
            let earlier = ServiceSummary(probes: comparable[0])
            let now = ServiceSummary(probes: comparable[1])
            guard !now.probes.isEmpty else { continue }
            var kinds: [NetworkEvent.Kind] = []
            if earlier.state != .down && now.state == .down { kinds.append(.wentDown) }
            if earlier.state == .down && now.state != .down { kinds.append(.recovered) }
            if let was = earlier.latency.median, let isNow = now.latency.median {
                let threshold = profile.monitor.latencyThreshold
                if was < threshold && isNow >= threshold { kinds.append(.slow) }
                if was >= threshold && isNow < threshold { kinds.append(.normalLatency) }
            }
            for kind in kinds {
                let event = NetworkEvent(date: Date(), kind: kind, serviceID: service,
                    serviceName: probes.first?.serviceName, profileID: profile.id)
                events.append(event)
                await notify(event, profile: profile)
            }
        }
        return events
    }

    private func recordEvent(_ event: NetworkEvent) async {
        guard !clearing else { return }
        var event = event
        event.profileID = profile.id
        do { try await storage.saveEvent(event) } catch { report(error, key: "error.history") }
        guard !clearing else { return }
        events.insert(event, at: 0)
        if events.count > 500 { events.removeLast(events.count - 500) }
        liveRun?.events.append(event)
        await notify(event, profile: profile)
    }

    func handleSleep() async {
        pausedForSleep = true
        monitorTask?.cancel()
        if liveRun?.automatic == true { cancel() }
        if profile.monitor.enabled || liveRun?.mode == .derp {
            await recordEvent(.init(date: Date(), kind: .slept))
        }
    }

    func handleWake() async {
        pausedForSleep = false
        await refreshSnapshot()
        if profile.monitor.enabled || liveRun?.mode == .derp {
            await recordEvent(.init(date: Date(), kind: .woke))
        }
        schedule(afterWake: true)
    }

    private func schedule(afterWake: Bool = false) {
        monitorTask?.cancel()
        guard profile.monitor.enabled, !pausedForSleep, !isolated else { return }
        let options = profile.monitor
        monitorTask = Task { [weak self] in
            if afterWake { try? await Task.sleep(for: .seconds(5)) }
            while !Task.isCancelled {
                guard let self else { return }
                start(options.mode, services: options.serviceIDs.isEmpty ? nil : options.serviceIDs, automated: true)
                do { try await Task.sleep(for: .seconds(max(1, options.intervalMinutes) * 60)) } catch { return }
            }
        }
    }

    func refreshNotificationPermission() async {
        guard !isolated else { return }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsAllowed = status == .authorized || status == .provisional
    }

    func requestNotifications() {
        guard !isolated else { return }
        Task {
            do {
                notificationsAllowed = try await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound])
                if !notificationsAllowed { notice = .init(key: "error.notificationPermission") }
            } catch { report(error, key: "error.notifications") }
        }
    }

    private func notify(_ event: NetworkEvent, profile: Profile) async {
        guard notificationsAllowed, profile.monitor.notifications, !isolated else { return }
        let allowed: [NetworkEvent.Kind] = [.wentDown, .recovered, .slow, .normalLatency, .ipChanged]
        guard allowed.contains(event.kind) else { return }
        let now = Date()
        let key = "\(profile.id)-\(event.kind)-\(event.serviceID?.uuidString ?? "network")"
        if let last = notificationDates[key], now.timeIntervalSince(last) < 900 { return }
        notificationDates = notificationDates.filter { now.timeIntervalSince($0.value) < 900 }
        notificationDates[key] = now
        let content = UNMutableNotificationContent()
        content.title = event.serviceName ?? "Mlem Network Inspector"
        content.body = l("event." + event.kind.rawValue)
        try? await UNUserNotificationCenter.current().add(.init(identifier: event.id.uuidString, content: content, trigger: nil))
    }

    func setLogin(_ enabled: Bool) {
        guard !isolated else { return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { report(error, key: "error.login") }
        loginStatus = SMAppService.mainApp.status
        if loginStatus == .requiresApproval { notice = .init(key: "settings.loginApproval") }
    }

    func history(_ filter: HistoryStorage.Filter) async -> [Run] {
        do { return try await storage.runs(filter) }
        catch { report(error, key: "error.history"); return [] }
    }

    func networkEvents(since: Date, until: Date) async -> [NetworkEvent] {
        do { return try await storage.events(since: since, until: until) }
        catch { report(error, key: "error.history"); return [] }
    }

    private func reload() async {
        runs = await history(.init(limit: 160))
        events = await networkEvents(since: .distantPast, until: .distantFuture)
        await loadPublicHistory()
    }

    private func loadPublicHistory() async {
        guard preferences.externalIP else { return }
        let currentID = profile.id
        let records = await history(.init(profile: currentID, limit: 100))
        guard currentID == profile.id, preferences.externalIP, !running else { return }
        let networks = records.compactMap(\.publicNetwork)
        publicNetwork = networks.first
        previousPublicNetwork = networks.dropFirst().first
    }

    func refreshPrivacy() {
        if preferences.externalIP { Task { await loadPublicHistory() } }
        else { publicNetwork = nil; previousPublicNetwork = nil }
    }

    func prune() async {
        lastPrune = Date()
        do {
            let days = max(1, preferences.retainDays)
            try await storage.prune(before: Date.now.addingTimeInterval(-Double(days) * 86400))
            await reload()
        } catch { report(error, key: "error.history") }
    }

    func markBaseline(_ run: Run) async {
        var run = run
        run.baseline.toggle()
        do {
            try await storage.save(run)
            if let index = runs.firstIndex(where: { $0.id == run.id }) { runs[index] = run }
        } catch { report(error, key: "error.history") }
    }

    func deleteRun(_ run: Run) async {
        do {
            try await storage.delete(run.id)
            runs.removeAll { $0.id == run.id }
        } catch { report(error, key: "error.history") }
    }

    func erase(reset: Bool) async {
        clearing = true
        monitorTask?.cancel()
        let active = runTask
        cancel()
        await active?.value
        defer { clearing = false }
        do {
            try await storage.clear()
            if reset {
                for profile in profiles where profile.proxy != nil { try SecureStorage.set(nil, for: profile.id) }
                if !isolated, loginStatus != .notRegistered { try await SMAppService.mainApp.unregister() }
                profiles = [Profile(id: Profile.systemID)]
                globalCatalog = builtIn
                preferences = Preferences()
                loginStatus = .notRegistered
                notificationDates.removeAll()
                if !isolated { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
            }
            runs = []
            events = []
            publicNetwork = nil
            previousPublicNetwork = nil
            observedDNS = nil
        } catch {
            report(error, key: "error.erase")
        }
        schedule()
    }

    func report(_ error: any Error, key: String) {
        if let input = error as? InputError {
            notice = .init(key: "error." + String(describing: input))
        } else if let storage = error as? StorageError {
            notice = .init(key: key, code: String(storage.code))
        } else {
            let err = error as NSError
            notice = .init(key: key, code: "\(err.domain) \(err.code)")
        }
    }

    private func persist<T: Encodable>(_ value: T, key: String) {
        do { defaults.set(try JSONEncoder().encode(value), forKey: key) }
        catch { report(error, key: "error.settings") }
    }
}

struct AppNotice: Identifiable {
    var id = UUID()
    let key: String
    var code: String?
}

private final class ForegroundNotifications: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions { [.banner, .list] }
}
