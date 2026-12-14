import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// Apple Intelligence on the iPhone (Foundation Models, iOS 26+): writes the daily note, workout analyses and
// the reason for a lighter session, and runs the plan chat. Claude keeps the plan itself and the conversation.
// Everything checks `OnDeviceCoach.isAvailable` first; on older iPhones the app works as before.

enum OnDeviceCoach {
    // MARK: Availability

    /// Nil when Apple Intelligence can be used, else why not (shown in Réglages).
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(.deviceNotEligible):
                return String(localized: "Cet iPhone n'est pas compatible avec Apple Intelligence")
            case .unavailable(.appleIntelligenceNotEnabled):
                return String(localized: "Active Apple Intelligence dans les Réglages de l'iPhone")
            case .unavailable(.modelNotReady):
                return String(localized: "Apple Intelligence se prépare (téléchargement en cours)")
            case .unavailable:
                return String(localized: "Apple Intelligence est indisponible")
            }
        }
        #endif
        return String(localized: "Nécessite iOS 26 ou plus récent")
    }

    static var isAvailable: Bool { unavailableReason == nil }

    // MARK: Settings (Réglages › Apple Intelligence)

    enum Feature: String, CaseIterable {
        case dailyNote = "ai.dailyNote"
        case analysis = "ai.analysis"
        case lighter = "ai.lighter"
    }

    static func isOn(_ feature: Feature) -> Bool {
        isAvailable && (UserDefaults.standard.object(forKey: feature.rawValue) as? Bool ?? true)
    }

    // MARK: Writing

    static var languageRule: String {
        Bundle.main.preferredLocalizations.first == "en"
            ? "Write in English."
            : "Write in French and address the athlete with « tu »."
    }

    static func instructions(_ task: String) -> String {
        """
        You are the athlete's personal multisport coach (running, cycling, swimming, strength), writing inside their training app. \
        Direct and warm, no fluff. \(languageRule) Only use the numbers you are given; never invent data. \
        Talk about each session in terms of its sport: pace, speed and heart-rate zones only for running, cycling and swimming; \
        a strength session is exercises and sets, so talk about effort, volume and form, never pace or zones.
        \(task)
        """
    }

    /// 2–3 sentences for the top of Aujourd'hui.
    static func dailyNote(facts: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            let session = LanguageModelSession(instructions: instructions(
                "Write the morning note: your verdict on today's form with the key numbers, then how to approach today's session (or rest). " +
                "If today's session is marked already done, say a word about it being done instead of how to approach it. " +
                "Never tell the athlete to skip a planned session: when form is low, back the lighter version if one is suggested, otherwise advise easing off."
            ))
            return try await session.respond(to: facts, generating: NoteDraft.self, options: GenerationOptions(temperature: 0.5)).content.text
        }
        #endif
        throw CancellationError()
    }

    static func analysis(facts: String) async throws -> (text: String, keyPoints: [KeyPoint]) {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            let session = LanguageModelSession(instructions: instructions(
                "Analyse the workout the athlete just did, compared with what was planned when there was a plan. " +
                "Comment on what the numbers show; don't remark on data that isn't given. " +
                "Without a \"Planned\" line there was no plan: never compare with a target."
            ))
            let draft = try await session.respond(to: facts, generating: AnalysisDraft.self, options: GenerationOptions(temperature: 0.4)).content
            return (draft.text, draft.keyPoints.map { KeyPoint(kind: $0.kind, text: $0.text) })
        }
        #endif
        throw CancellationError()
    }

    /// Why today's session should be lighter (1–2 sentences).
    static func lighterReason(facts: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            let session = LanguageModelSession(instructions: instructions(
                "This morning's numbers are low. In one or two short sentences, tell the athlete why you suggest a lighter version of today's session rather than skipping it. Quote one or two of the numbers."
            ))
            return try await session.respond(to: facts, generating: ReasonDraft.self, options: GenerationOptions(temperature: 0.5)).content.text
        }
        #endif
        throw CancellationError()
    }
}

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
struct NoteDraft {
    @Guide(description: "2 or 3 short sentences, at most 450 characters")
    var text: String
}

@available(iOS 26, *)
@Generable
struct AnalysisDraft {
    @Guide(description: "3 or 4 sentences: what went well, what to watch, at most 700 characters")
    var text: String
    @Guide(description: "2 or 3 short key points", .count(2...3))
    var keyPoints: [KeyPointDraft]
}

@available(iOS 26, *)
@Generable
struct KeyPointDraft {
    @Guide(description: "good: went well, warning: to watch, next: advice for the next sessions", .anyOf(["good", "warning", "next"]))
    var kind: String
    @Guide(description: "A few words")
    var text: String
}

@available(iOS 26, *)
@Generable
struct ReasonDraft {
    @Guide(description: "1 or 2 short sentences, at most 220 characters")
    var text: String
}
#endif

// MARK: - Facts given to the model

extension OnDeviceCoach {
    private static let englishDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.dateFormat = "EEEE yyyy-MM-dd"
        return formatter
    }()

    static func dayLabel(_ date: String) -> String {
        Day.date(date).map { englishDay.string(from: $0) } ?? date
    }

    /// "Running · Fractionné 6 × 800 m · 55 min · 6 × 800 m (4:05 /km · Z4 · récup 2 min)"
    /// "Strength · Push léger · 30 min · exercises: Pompes 2 sets, Gainage 3 × 30 s (Charge légère)"
    static func describe(_ session: Session) -> String {
        var parts = ["\(session.sport.label) · \(session.title) · \(session.durationMin) min"]
        let steps = session.steps ?? []
        if session.sport == .muscu {
            // Sets and exercises: zones and paces mean nothing here and get misread as a run.
            let exercises = steps.filter { $0.kind != "warmup" && $0.kind != "cooldown" }.map { step in
                var text = step.name
                let one = step.distanceM.map { "\(Int($0)) m" } ?? step.seconds.map { Fmt.duration(seconds: $0) }
                if let one { text += step.repeatCount > 1 ? " \(step.repeatCount) × \(one)" : " \(one)" }
                else if step.repeatCount > 1 { text += " \(step.repeatCount) sets" }
                if let detail = step.detail, !detail.isEmpty { text += " (\(detail))" }
                return text
            }
            if !exercises.isEmpty { parts.append("exercises: " + exercises.joined(separator: ", ")) }
        } else {
            let main = steps.filter { ($0.kind ?? "work") == "work" || $0.repeatCount > 1 }
            if !main.isEmpty {
                parts.append(main.map { "\(StepText.amount($0, sport: session.sport)) (\(StepText.detail($0, sport: session.sport)))" }.joined(separator: ", "))
            }
        }
        if session.isDone { parts.append("already done") }
        return parts.joined(separator: " · ")
    }

    static func noteFacts(today: [Session], lighter: Session?, metrics: [DailyMetrics], form: LowForm?, profile: Profile) -> String {
        var lines = ["Today: \(dayLabel(Day.today))"]
        if let recovery = Insights.recovery(metrics) {
            lines.append("Recovery score: \(recovery.score)/100 (\(recovery.label))")
        }
        if let form { lines.append(form.facts) }
        if let rhr = metrics.first(where: { $0.date == Day.today })?.restingHr { lines.append("Resting HR: \(Int(rhr)) bpm") }
        lines.append(today.isEmpty ? "Today's plan: rest day" : "Today's plan: " + today.map(describe).joined(separator: " | "))
        if let lighter { lines.append("Lighter version the app suggests for today: " + describe(lighter)) }
        if let goal = profile.goal { lines.append("Goal: \(goal.title)\(goal.targetTime.map { " in \($0)" } ?? "")\(goal.date.map { " on \($0)" } ?? "")") }
        if let injuries = profile.injuries, !injuries.isEmpty { lines.append("Watch out for: \(injuries)") }
        return lines.joined(separator: "\n")
    }

    static func workoutFacts(_ w: WorkoutSummary, planned: Session?, rpe: Int?) -> String {
        var lines = ["Workout: \(w.sport.label), \(dayLabel(w.localDate)), \(Fmt.clock(w.durationS))"]
        if let d = w.distanceM { lines.append(w.sport == .natation ? "Distance: \(Int(d)) m" : "Distance: \(Fmt.km(d, decimals: 1)) km") }
        if w.sport == .course, let pace = w.paceSecPerKm { lines.append("Average pace: \(Fmt.pace(pace)) /km") }
        if w.sport == .velo, let speed = w.speedKmh { lines.append("Average speed: \(Fmt.number(speed, decimals: 1)) km/h") }
        if let avg = w.avgHr { lines.append("Heart rate: average \(Int(avg)) bpm" + (w.maxHr.map { ", max \(Int($0)) bpm" } ?? "")) }
        if let zones = w.details.zonesMin, zones.count == 5 {
            // Only the zones actually used, with their share: a bare list of zeros gets misread.
            let total = max(zones.reduce(0, +), 1)
            let used = zones.enumerated().filter { $0.element >= 1 }.map { index, minutes in
                "Z\(index + 1) \(Int(minutes.rounded())) min (\(Int((minutes / total * 100).rounded()))%)"
            }
            if !used.isEmpty { lines.append("Time in heart-rate zones: " + used.joined(separator: ", ")) }
        }
        if w.sport == .course, let laps = w.details.laps, laps.count > 1 {
            let shown = laps.prefix(16).map { lap in
                lap.paceSecPerKm.map { "\(Fmt.pace($0)) /km" } ?? Fmt.clock(lap.durationS)
            }
            lines.append("Laps: " + shown.joined(separator: ", "))
        }
        if let rpe { lines.append("Perceived effort: \(rpe)/10") }
        if let planned { lines.append("Planned: " + describe(planned)) }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Plan chat

/// The plan the chat may touch and the changes its tools propose. Tools only propose; the athlete applies.
final class PlanToolbox: @unchecked Sendable {
    let sessions: [Session]
    let days: [String]
    private let codes: [String: Session]
    private let lock = NSLock()
    private var changes: [PlanChange] = []
    private var claudeRequest: String?

    init(sessions: [Session], days: [String]) {
        self.days = days
        self.sessions = sessions.filter { days.contains($0.date) }.sorted { $0.date < $1.date }
        var codes: [String: Session] = [:]
        for (index, session) in self.sessions.enumerated() { codes["S\(index + 1)"] = session }
        self.codes = codes
    }

    func code(of session: Session) -> String { codes.first { $0.value.id == session.id }?.key ?? "?" }

    /// One line per day, for the model.
    var digest: String {
        days.map { day in
            let items = sessions.filter { $0.date == day }
            let label = OnDeviceCoach.dayLabel(day)
            if items.isEmpty { return "\(label): rest" }
            return items.map { "\(code(of: $0)) · \(label): \(OnDeviceCoach.describe($0))" }.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    func take() -> (changes: [PlanChange], claudeRequest: String?) {
        lock.lock(); defer { lock.unlock() }
        defer { changes = []; claudeRequest = nil }
        return (changes, claudeRequest)
    }

    private func propose(_ change: PlanChange) -> String {
        lock.lock(); defer { lock.unlock() }
        changes.append(change)
        let summary = change.lines.map { "\($0.label): \($0.before) → \($0.after)" }.joined(separator: "; ")
        return "Proposed to the athlete (not applied yet, they confirm in the app): \(change.title). \(summary)"
    }

    private func session(_ code: String) -> Session? {
        codes[code.trimmingCharacters(in: .whitespaces).uppercased()]
    }

    private func validDay(_ day: String) -> String? {
        let day = day.trimmingCharacters(in: .whitespaces)
        return days.contains(day) ? day : nil
    }

    private static func shortDay(_ date: String) -> String {
        Day.date(date).map { "\(Day.weekdayShort($0)) \(Day.calendar.component(.day, from: $0))" } ?? date
    }

    // MARK: Tool actions

    func swapDays(_ first: String, _ second: String) -> String {
        guard let a = validDay(first), let b = validDay(second), a != b else { return "Error: both days must be different dates from the plan (YYYY-MM-DD)." }
        let (before, after) = PlanEdits.swap(a, b, in: sessions)
        guard !before.isEmpty else { return "Error: there is nothing to swap on these days." }
        let lines = zip(before, after).map { PlanChangeLine(label: $0.title, before: Self.shortDay($0.date), after: Self.shortDay($1.date)) }
        return propose(PlanChange(kind: .chat, title: String(localized: "Échanger \(Self.shortDay(a)) et \(Self.shortDay(b))"), before: before, after: after, lines: lines))
    }

    func move(_ code: String, to day: String) -> String {
        guard let session = session(code) else { return "Error: unknown session code \(code)." }
        guard !session.isDone else { return "Error: \(code) is already done." }
        guard let day = validDay(day) else { return "Error: the new day must be a date from the plan (YYYY-MM-DD)." }
        var moved = session
        moved.date = day
        let line = PlanChangeLine(label: session.title, before: Self.shortDay(session.date), after: Self.shortDay(day))
        return propose(PlanChange(kind: .chat, title: String(localized: "Déplacer « \(session.title) »"), before: [session], after: [moved], lines: [line]))
    }

    func edit(_ code: String, _ edit: PlanEdits.Edit) -> String {
        guard let session = session(code) else { return "Error: unknown session code \(code)." }
        guard !session.isDone else { return "Error: \(code) is already done." }
        let (edited, lines) = PlanEdits.apply(edit, to: session)
        guard !lines.isEmpty || edited.title != session.title else { return "Error: nothing would change. Give the new duration, repetitions, pace, zone or sport." }
        return propose(PlanChange(kind: .chat, title: "\(edited.title) · \(Self.shortDay(session.date))", before: [session], after: [edited], lines: lines))
    }

    func remove(_ code: String) -> String {
        guard let session = session(code) else { return "Error: unknown session code \(code)." }
        guard !session.isDone else { return "Error: \(code) is already done." }
        let line = PlanChangeLine(label: Self.shortDay(session.date), before: session.title, after: String(localized: "Repos"))
        return propose(PlanChange(kind: .chat, title: String(localized: "Repos \(Self.shortDay(session.date))"), before: [session], after: [], lines: [line]))
    }

    func askClaude(_ request: String) -> String {
        lock.lock(); defer { lock.unlock() }
        claudeRequest = request
        return "A button to send this to Claude is shown to the athlete."
    }
}

#if canImport(FoundationModels)
@available(iOS 26, *)
struct SwapDaysTool: Tool {
    let box: PlanToolbox
    let name = "swap_days"
    let description = "Swap all the sessions of two days of the plan."

    @Generable
    struct Arguments {
        @Guide(description: "First day, YYYY-MM-DD")
        var firstDay: String
        @Guide(description: "Second day, YYYY-MM-DD")
        var secondDay: String
    }

    func call(arguments: Arguments) async throws -> String { box.swapDays(arguments.firstDay, arguments.secondDay) }
}

@available(iOS 26, *)
struct MoveSessionTool: Tool {
    let box: PlanToolbox
    let name = "move_session"
    let description = "Move one session to another day of the plan."

    @Generable
    struct Arguments {
        @Guide(description: "Session code, like S3")
        var session: String
        @Guide(description: "New day, YYYY-MM-DD")
        var newDay: String
    }

    func call(arguments: Arguments) async throws -> String { box.move(arguments.session, to: arguments.newDay) }
}

@available(iOS 26, *)
struct EditSessionTool: Tool {
    let box: PlanToolbox
    let name = "edit_session"
    let description = "Change one session: total duration, number of repetitions, target pace, intensity zone or sport. Leave out what does not change."

    @Generable
    struct Arguments {
        @Guide(description: "Session code, like S3")
        var session: String
        @Guide(description: "New total duration in minutes", .range(10...360))
        var durationMinutes: Int?
        @Guide(description: "New number of repetitions of the main interval", .range(1...30))
        var repetitions: Int?
        @Guide(description: "New running pace in seconds per km, e.g. 245 for 4:05 /km", .range(150...600))
        var paceSecondsPerKm: Int?
        @Guide(description: "New intensity zone of the main effort, 1 (very easy) to 5 (max)", .range(1...5))
        var zone: Int?
        @Guide(description: "New sport", .anyOf(["course", "velo", "natation", "muscu"]))
        var sport: String?
        @Guide(description: "New short title, only when the session changes nature")
        var title: String?
    }

    func call(arguments: Arguments) async throws -> String {
        box.edit(arguments.session, PlanEdits.Edit(
            durationMin: arguments.durationMinutes,
            repetitions: arguments.repetitions,
            paceSecPerKm: arguments.paceSecondsPerKm,
            zone: arguments.zone,
            sport: arguments.sport.flatMap(Sport.init(rawValue:)),
            title: arguments.title
        ))
    }
}

@available(iOS 26, *)
struct RemoveSessionTool: Tool {
    let box: PlanToolbox
    let name = "remove_session"
    let description = "Replace one session with rest."

    @Generable
    struct Arguments {
        @Guide(description: "Session code, like S3")
        var session: String
    }

    func call(arguments: Arguments) async throws -> String { box.remove(arguments.session) }
}

@available(iOS 26, *)
struct AskClaudeTool: Tool {
    let box: PlanToolbox
    let name = "ask_claude"
    let description = "Hand the request to Claude, the athlete's main coach: changing the goal or target time, rebuilding weeks, injuries or pain, training questions."

    @Generable
    struct Arguments {
        @Guide(description: "The athlete's request, rewritten in one sentence in the athlete's language")
        var request: String
    }

    func call(arguments: Arguments) async throws -> String { box.askClaude(arguments.request) }
}

/// One conversation with Apple Intelligence about the plan.
@available(iOS 26, *)
final class PlanChatEngine {
    private var session: LanguageModelSession
    private let box: PlanToolbox

    init(sessions: [Session], days: [String]) {
        box = PlanToolbox(sessions: sessions, days: days)
        session = Self.makeSession(box)
        session.prewarm()
    }

    private static func makeSession(_ box: PlanToolbox) -> LanguageModelSession {
        LanguageModelSession(
            tools: [SwapDaysTool(box: box), MoveSessionTool(box: box), EditSessionTool(box: box), RemoveSessionTool(box: box), AskClaudeTool(box: box)],
            instructions: """
            You change the athlete's training plan in their app, with your tools only. \(OnDeviceCoach.languageRule)
            Today is \(OnDeviceCoach.dayLabel(Day.today)). The plan, from today to the end of next week (code · day: sport · title · duration · details):
            \(box.digest)

            - swap_days swaps two days, move_session moves one session, edit_session changes a session, remove_session turns it into rest.
            - Refer to sessions by their code (S1, S2…). Sessions marked [done] cannot change.
            - Tools only propose: nothing changes until the athlete taps Apply. After a tool call, describe it as a suggestion ("I suggest…", never "I've done it") in one or two short sentences saying why it works for their training.
            - Changing the goal or target time, rebuilding weeks, injuries or pain, training questions: call ask_claude and say Claude will take it from there.
            - If the request is unclear, ask one short question instead of guessing.
            """
        )
    }

    func send(_ text: String) async throws -> (reply: String, changes: [PlanChange], claudeRequest: String?) {
        do {
            let reply = try await session.respond(to: text, options: GenerationOptions(temperature: 0.3)).content
            let taken = box.take()
            return (reply, taken.changes, taken.claudeRequest)
        } catch {
            // Start over with a clean context next time (e.g. after the context window is full).
            _ = box.take()
            session = Self.makeSession(box)
            throw error
        }
    }
}
#endif
