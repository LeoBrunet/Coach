import SwiftUI
import HealthKit
import os

let log = Logger(subsystem: "com.leobrunet.coach", category: "app")

@MainActor @Observable
final class AppModel {
    // MARK: Configuration

    static let defaultServerURL: URL = {
        let value = Bundle.main.object(forInfoDictionaryKey: "CoachServerURL") as? String
        return URL(string: value ?? "") ?? URL(string: "http://localhost:8787")!
    }()

    var serverURL: URL {
        didSet { UserDefaults.standard.set(serverURL.absoluteString, forKey: "serverURL") }
    }

    var onboarded: Bool {
        didSet { UserDefaults.standard.set(onboarded, forKey: "onboarded") }
    }

    private(set) var token: String? = Keychain.get("appToken")

    // MARK: Data

    var state: ServerState? {
        // Popote reads the plan to set daily calorie and carb targets.
        didSet { if let state { PlanShare.write(sessions: state.sessions, goal: state.profile.goal) } }
    }
    var workouts: [WorkoutSummary] = []
    var metrics: [DailyMetrics] = []
    var connectorURL: String?
    var healthAsked = false
    var isRefreshing = false
    var lastError: String?
    var lastSync: Date?
    var isSeeding = false
    var selectedTab = Tab.today

    // MARK: Apple Intelligence (on the iPhone)

    var isWritingNote = false
    var writingAnalyses: Set<String> = []
    /// A lighter version of today's session, suggested when the morning numbers are low.
    var lighter: LighterSuggestion?
    /// The last plan change made in the app, kept for "Annuler".
    var lastChange: PlanChange? {
        didSet { UserDefaults.standard.set(lastChange.flatMap { try? JSONEncoder().encode($0) }, forKey: "ai.lastChange") }
    }
    private var onDeviceRunning = false
    private var noteTried: String?
    private var analysesTried: Set<String> = []

    enum Tab: Hashable { case today, program, progress, profile }

    let health = HealthService()

    init() {
        serverURL = UserDefaults.standard.string(forKey: "serverURL").flatMap(URL.init(string:)) ?? Self.defaultServerURL
        onboarded = UserDefaults.standard.bool(forKey: "onboarded")
        lastChange = UserDefaults.standard.data(forKey: "ai.lastChange").flatMap { try? JSONDecoder().decode(PlanChange.self, from: $0) }
    }

    private var api: APIClient { APIClient(baseURL: serverURL, token: token) }

    // MARK: Lifecycle

    func bootstrap() async {
        log.info("bootstrap: start (server \(self.serverURL.absoluteString, privacy: .public))")
        // Never let a slow HealthKit status call block registration.
        healthAsked = await withTimeout(seconds: 3, fallback: false) { [health] in await health.hasBeenAsked() }
        log.info("bootstrap: healthAsked=\(self.healthAsked)")
        do {
            try await ensureRegistered()
            // The coach writes in the language the app is shown in.
            let language = Bundle.main.preferredLocalizations.first ?? "fr"
            if state?.profile.timezone != TimeZone.current.identifier || state?.profile.language != language {
                var patch = Profile()
                patch.timezone = TimeZone.current.identifier
                patch.language = language
                try await api.patchProfile(patch)
            }
        } catch {
            log.error("bootstrap: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
        log.info("bootstrap: registered, refreshing")
        await refresh()
    }

    func ensureRegistered() async throws {
        if token == nil {
            let registration = try await api.register()
            token = registration.appToken
            Keychain.set("appToken", registration.appToken)
            connectorURL = registration.connectorUrl
        }
        if connectorURL == nil {
            connectorURL = try await api.me().connectorUrl
        }
    }

    /// Reads Apple Health, uploads it, then fetches what the coach wrote.
    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            try await ensureRegistered()
            state = try await api.state()
            if healthAsked, HealthService.isAvailable {
                do {
                    async let workouts = health.workouts(since: Day.add(-180, to: Date()), maxHr: maxHr)
                    async let metrics = health.dailyMetrics(days: 60)
                    (self.workouts, self.metrics) = try await (workouts, metrics)
                    try await api.sync(workouts: self.workouts, metrics: self.metrics)
                    lastSync = Date()
                } catch let error as HKError where error.code == .errorDatabaseInaccessible {
                    // Health is locked while the iPhone is: not an error, the next refresh (on unlock) syncs.
                    log.notice("refresh: Health locked, sync skipped")
                }
            }
            state = try await api.state()
            log.notice("refresh: sessions=\(self.state?.sessions.count ?? -1) analyses=\(self.state?.analyses.count ?? -1)")
            connectorURL = state?.connectorUrl
            lastError = nil
            Task { await runOnDeviceCoach() }
        } catch {
            log.error("refresh: \(String(describing: error), privacy: .public)")
            lastError = error.localizedDescription
        }
    }

    func refreshState() async {
        do {
            state = try await api.state()
            log.notice("refreshState: sessions=\(self.state?.sessions.count ?? -1) analyses=\(self.state?.analyses.count ?? -1)")
            lastError = nil
        } catch {
            log.error("refreshState: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
    }

    func requestHealthAccess() async {
        do {
            try await health.requestAuthorization()
            healthAsked = true
            await refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Used by the onboarding screen to detect Claude's first call to the connector.
    func checkClaudeConnection() async -> Bool {
        guard let me = try? await api.me() else { return false }
        connectorURL = me.connectorUrl
        if me.claude.isConnected { await refreshState() }
        return me.claude.isConnected
    }

    func resetAccount() {
        Keychain.set("appToken", nil)
        token = nil
        connectorURL = nil
        state = nil
        onboarded = false
    }

    // MARK: Actions

    func saveProfile(_ profile: Profile) async -> Bool {
        do {
            try await api.patchProfile(profile)
            await refreshState()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func sendCheckin(feeling: Int, note: String?, session: Session?) async -> Bool {
        do {
            try await api.checkin(date: Day.today, feeling: feeling, note: note, sessionId: session?.id)
            await refreshState()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func setRPE(_ rpe: Int, for workoutId: String) async {
        do {
            try await api.setRPE(workoutId: workoutId, rpe: rpe)
            state?.rpe[workoutId] = rpe
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Apple Intelligence

    /// After each sync: lighter session, morning note, analyses of new workouts. Never replaces what Claude wrote.
    func runOnDeviceCoach() async {
        guard OnDeviceCoach.isAvailable, state != nil, !onDeviceRunning else { return }
        onDeviceRunning = true
        defer { onDeviceRunning = false }
        await suggestLighterSession()
        await writeDailyNote()
        await writeAnalyses()
    }

    private var lowForm: LowForm? {
        LowForm.evaluate(metrics: metrics, workouts: workouts, maxHr: maxHr)
    }

    private func writeDailyNote() async {
        let today = Day.today
        guard OnDeviceCoach.isOn(.dailyNote), note == nil, noteTried != today,
              metrics.contains(where: { $0.date == today && ($0.sleepMin != nil || $0.hrvMs != nil) }) else { return }
        noteTried = today
        isWritingNote = true
        defer { isWritingNote = false }
        do {
            let facts = OnDeviceCoach.noteFacts(today: sessions(on: Date()), lighter: lighter?.change.after.first, metrics: metrics, form: lowForm, profile: profile)
            #if DEBUG
            log.notice("on-device note facts:\n\(facts, privacy: .public)")
            #endif
            let text = try await OnDeviceCoach.dailyNote(facts: facts)
            if try await api.putNote(date: today, text: String(text.prefix(600))) { await refreshState() }
        } catch {
            log.error("on-device note: \(String(describing: error), privacy: .public)")
        }
    }

    private func writeAnalyses() async {
        guard OnDeviceCoach.isOn(.analysis) else { return }
        let since = Day.string(Day.add(-2, to: Date()))
        let pending = workouts
            .filter { $0.localDate >= since && analysis(for: $0.id) == nil && !analysesTried.contains($0.id) }
            .sorted { $0.start > $1.start }
            .prefix(2)
        for workout in pending {
            analysesTried.insert(workout.id)
            writingAnalyses.insert(workout.id)
            do {
                let facts = OnDeviceCoach.workoutFacts(workout, planned: session(forWorkout: workout.id), rpe: state?.rpe[workout.id])
                let result = try await OnDeviceCoach.analysis(facts: facts)
                _ = try await api.putAnalysis(workoutId: workout.id, text: String(result.text.prefix(1500)), keyPoints: Array(result.keyPoints.prefix(5)))
                await refreshState()
            } catch {
                log.error("on-device analysis: \(String(describing: error), privacy: .public)")
            }
            writingAnalyses.remove(workout.id)
        }
    }

    private func suggestLighterSession() async {
        let today = Day.today
        guard OnDeviceCoach.isOn(.lighter), let form = lowForm, form.isLow,
              let session = sessions(on: Date()).first(where: { !$0.isDone && $0.sport != .repos && !$0.isEditedOnDevice }),
              UserDefaults.standard.string(forKey: "ai.lighter.dismissed") != "\(today)/\(session.id)",
              lighter?.change.before.first?.id != session.id,
              let lightened = PlanEdits.lighter(session, reason: form.shortReason)
        else {
            if let shown = lighter?.change.before.first, !(sessions.contains { $0.id == shown.id && !$0.isEditedOnDevice }) { lighter = nil }
            return
        }
        let (light, lines) = lightened
        let change = PlanChange(kind: .lighter, title: String(localized: "Alléger la séance du jour ?"), before: [session], after: [light], lines: lines)
        lighter = LighterSuggestion(change: change, form: form, reason: nil)
        let facts = form.facts + "\nToday's session: " + OnDeviceCoach.describe(session) + "\nLighter version: " + OnDeviceCoach.describe(light)
        let reason = (try? await OnDeviceCoach.lighterReason(facts: facts))
            ?? String(localized: "Tes chiffres du matin sont bas (\(form.shortReason)) : mieux vaut alléger la séance que la sauter.")
        if lighter?.change.id == change.id { lighter?.reason = reason }
    }

    func dismissLighter() {
        if let session = lighter?.change.before.first {
            UserDefaults.standard.set("\(Day.today)/\(session.id)", forKey: "ai.lighter.dismissed")
        }
        lighter = nil
    }

    /// Saves a change proposed by Apple Intelligence (marked on the server so Claude knows).
    func apply(_ change: PlanChange) async -> Bool {
        do {
            if !change.after.isEmpty { try await api.upsertSessions(change.after.map(\.upload)) }
            for id in change.deletedIds { try await api.deleteSession(id: id) }
            var applied = change
            applied.appliedAt = Date()
            lastChange = applied
            if lighter?.change.id == change.id { lighter = nil }
            await refreshState()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Puts the sessions back as they were before `change`.
    func undo(_ change: PlanChange) async {
        do {
            for session in change.after where !change.before.contains(where: { $0.id == session.id }) {
                try await api.deleteSession(id: session.id)
            }
            if !change.before.isEmpty { try await api.upsertSessions(change.before.map(\.upload), restore: true) }
            if lastChange?.id == change.id { lastChange = nil }
            if change.kind == .lighter, let session = change.before.first {
                // Don't suggest it again today.
                UserDefaults.standard.set("\(Day.today)/\(session.id)", forKey: "ai.lighter.dismissed")
            }
            await refreshState()
        } catch {
            lastError = error.localizedDescription
        }
    }

    #if DEBUG
    func seedDemoData() async {
        isSeeding = true
        defer { isSeeding = false }
        do {
            try await health.requestAuthorization()
            healthAsked = true
            try await DemoData.seed(into: health.store, maxHr: maxHr)
            log.notice("demo data written")
            await refresh()
        } catch {
            lastError = String(localized: "Données de démo : \(error.localizedDescription)")
        }
    }
    #endif

    // MARK: Derived data

    var profile: Profile { state?.profile ?? Profile() }
    var claude: ClaudeStatus { state?.claude ?? ClaudeStatus() }
    var sessions: [Session] { state?.sessions ?? [] }

    /// Profile value, else the highest HR seen recently (never below 185: easy sessions underestimate it).
    var maxHr: Int {
        if let max = profile.maxHr { return max }
        let observed = workouts.compactMap(\.maxHr).max().map { Int($0.rounded()) } ?? 0
        return max(observed, 185)
    }

    func sessions(on date: Date) -> [Session] {
        let day = Day.string(date)
        return sessions.filter { $0.date == day }
    }

    func workouts(on date: Date) -> [WorkoutSummary] {
        let day = Day.string(date)
        return workouts.filter { $0.localDate == day }
    }

    func workout(id: String?) -> WorkoutSummary? {
        guard let id else { return nil }
        return workouts.first { $0.id == id }
    }

    func session(forWorkout id: String) -> Session? {
        sessions.first { $0.workoutId == id }
    }

    func analysis(for workoutId: String) -> Analysis? {
        state?.analyses.first { $0.workoutId == workoutId }
    }

    var note: CoachNote? { state?.note }

    /// Last time Claude wrote the plan (changes made in the app with Apple Intelligence don't count).
    var programUpdatedAt: Date? {
        sessions.filter { !$0.isEditedOnDevice }.compactMap { ISO8601DateFormatter.flexible.date(from: $0.updatedAt) }.max()
    }
}

struct LighterSuggestion {
    var change: PlanChange
    var form: LowForm
    /// Written by Apple Intelligence; nil while it writes.
    var reason: String?
}

/// Runs `operation`, giving up after `seconds` with `fallback`.
/// (Unstructured on purpose: a task group would still wait for a call that never returns.)
func withTimeout<T: Sendable>(seconds: Double, fallback: T, _ operation: @escaping @Sendable () async -> T) async -> T {
    let once = OnceFlag()
    return await withCheckedContinuation { continuation in
        Task {
            let value = await operation()
            if once.claim() { continuation.resume(returning: value) }
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if once.claim() { continuation.resume(returning: fallback) }
        }
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
