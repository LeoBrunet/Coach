import Foundation

// Plan changes made in the app (lighter session, Apple Intelligence chat).
// Everything here is plain Swift: the model only picks a change and words it; the numbers come from here.

/// One "before → after" line of a proposed change.
struct PlanChangeLine: Codable, Hashable, Identifiable {
    var label: String
    var before: String
    var after: String
    var id: String { label + before + after }
}

/// A change to the plan, shown before it is applied and kept afterwards to undo it.
struct PlanChange: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case lighter, chat }

    var id = UUID().uuidString
    var kind: Kind
    var title: String
    /// The sessions as they were (restored by "Annuler").
    var before: [Session]
    /// The new versions of those sessions (same ids). A session in `before` and not here is deleted.
    var after: [Session]
    var lines: [PlanChangeLine]
    var appliedAt: Date?

    var deletedIds: [String] { before.map(\.id).filter { id in !after.contains { $0.id == id } } }
    var changedDates: Set<String> { Set(before.map(\.date) + after.map(\.date)) }
}

// MARK: - Low form

/// Morning signals behind a "lighter session" suggestion.
struct LowForm: Hashable {
    var hrvMs: Double?
    var hrvDeltaPct: Int?
    var sleepMin: Double?
    var sleepDeltaMin: Int?
    var acwr: Double?
    var isLow: Bool

    var hrvLow: Bool { (hrvDeltaPct ?? 0) <= -15 }
    var sleepShort: Bool { (sleepMin.map { $0 < 360 } ?? false) || (sleepDeltaMin ?? 0) <= -60 }
    var loadHigh: Bool { (acwr ?? 0) > 1.3 }

    /// "VFC basse, nuit courte"
    var shortReason: String {
        var parts: [String] = []
        if hrvLow { parts.append(String(localized: "VFC basse")) }
        if sleepShort { parts.append(String(localized: "nuit courte")) }
        if loadHigh { parts.append(String(localized: "charge élevée")) }
        return parts.joined(separator: ", ")
    }

    /// Facts for the model, in plain words.
    var facts: String {
        var lines: [String] = []
        if let hrvMs, let hrvDeltaPct { lines.append("HRV last night: \(Int(hrvMs)) ms (\(hrvDeltaPct)% vs 60-day average)") }
        if let sleepMin { lines.append("Sleep last night: \(Fmt.duration(minutes: Int(sleepMin)))" + (sleepDeltaMin.map { " (\($0) min vs 30-day average)" } ?? "")) }
        if let acwr { lines.append("Training load, last 7 days vs 28-day weekly average: ×\(Fmt.number(acwr, decimals: 1))") }
        return lines.joined(separator: "\n")
    }

    /// Today's numbers vs the athlete's own baselines. Nil until last night is synced.
    static func evaluate(metrics: [DailyMetrics], workouts: [WorkoutSummary], maxHr: Int, today: String = Day.today) -> LowForm? {
        guard let night = metrics.first(where: { $0.date == today }), night.hrvMs != nil || night.sleepMin != nil else { return nil }
        let past = metrics.filter { $0.date < today }.sorted { $0.date > $1.date }
        func average(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }

        var form = LowForm(isLow: false)
        if let hrv = night.hrvMs, let base = average(past.prefix(60).compactMap(\.hrvMs)), base > 0 {
            form.hrvMs = hrv
            form.hrvDeltaPct = Int(((hrv / base - 1) * 100).rounded())
        }
        if let sleep = night.sleepMin {
            form.sleepMin = sleep
            if let base = average(past.prefix(30).compactMap(\.sleepMin)) { form.sleepDeltaMin = Int((sleep - base).rounded()) }
        }
        form.acwr = acuteChronicRatio(workouts, maxHr: maxHr)
        form.isLow = (form.hrvLow && (form.sleepShort || form.loadHigh)) || (form.sleepShort && form.loadHigh) || (form.hrvDeltaPct ?? 0) <= -25
        return form
    }

    /// Same load as the server (server/src/readiness.ts): Edwards TRIMP, 7 days vs 28-day weekly average.
    static func acuteChronicRatio(_ workouts: [WorkoutSummary], maxHr: Int) -> Double? {
        func load(_ w: WorkoutSummary) -> Double {
            if let zones = w.details.zonesMin, !zones.isEmpty {
                return zones.enumerated().reduce(0) { $0 + $1.element * Double($1.offset + 1) }
            }
            let minutes = w.durationS / 60
            guard let avg = w.avgHr else { return minutes * 2 }
            let pct = avg / Double(maxHr)
            let zone: Double = pct < 0.6 ? 1 : pct < 0.7 ? 2 : pct < 0.8 ? 3 : pct < 0.9 ? 4 : 5
            return minutes * zone
        }
        let now = Date()
        let acute = workouts.filter { $0.start > Day.add(-7, to: now) }.reduce(0) { $0 + load($1) }
        let chronic = workouts.filter { $0.start > Day.add(-28, to: now) }.reduce(0) { $0 + load($1) } / 4
        return chronic > 0 ? acute / chronic : nil
    }
}

// MARK: - Editing sessions

enum PlanEdits {
    /// A lighter version of `session`: about a third fewer repetitions (or a shorter main block),
    /// one zone easier on hard efforts, a slower target. Nil when there is nothing to lighten.
    static func lighter(_ session: Session, reason: String) -> (Session, [PlanChangeLine])? {
        guard session.sport != .repos, !session.isDone, var steps = session.steps, !steps.isEmpty else { return nil }
        var lines: [PlanChangeLine] = []
        var result = session

        if let index = steps.indices.filter({ steps[$0].repeatCount > 1 }).max(by: { steps[$0].zone < steps[$1].zone }) {
            let old = steps[index].repeatCount
            let new = max(1, Int((Double(old) * 2 / 3).rounded()))
            if new < old {
                steps[index].repeat_ = new
                steps[index].name = renameCount(steps[index].name, from: old, to: new)
                result.title = renameCount(result.title, from: old, to: new)
                lines.append(PlanChangeLine(label: String(localized: "Répétitions"), before: StepText.amount(session.steps![index], sport: session.sport), after: StepText.amount(steps[index], sport: session.sport)))
            }
        } else if let index = steps.indices.filter({ (steps[$0].kind ?? "work") == "work" }).max(by: { (stepSeconds(steps[$0], sport: session.sport)) < (stepSeconds(steps[$1], sport: session.sport)) }) {
            let before = StepText.amount(steps[index], sport: session.sport)
            if let minutes = steps[index].durationMin { steps[index].durationMin = (minutes * 0.75).rounded() }
            if let seconds = steps[index].durationSec { steps[index].durationSec = Int(Double(seconds) * 0.75) }
            if let meters = steps[index].distanceM { steps[index].distanceM = (meters * 0.75 / 100).rounded() * 100 }
            lines.append(PlanChangeLine(label: steps[index].name, before: before, after: StepText.amount(steps[index], sport: session.sport)))
        }

        // Hard efforts one zone easier, targets slower.
        let hardestBefore = steps.map(\.zone).max() ?? 1
        for i in steps.indices where steps[i].zone >= 4 {
            steps[i].zone -= 1
            steps[i].target = slower(steps[i].target)
        }
        result.target = slower(result.target)
        let hardestAfter = steps.map(\.zone).max() ?? 1
        if let before = paceText(session), let after = paceText(Session(id: "", date: "", sport: session.sport, title: "", durationMin: 0, target: result.target, steps: steps, status: "", updatedAt: "")), before != after {
            lines.append(PlanChangeLine(label: String(localized: "Allure"), before: before, after: after))
        } else if hardestAfter < hardestBefore {
            lines.append(PlanChangeLine(label: String(localized: "Zone"), before: "Z\(hardestBefore)", after: "Z\(hardestAfter)"))
        }
        guard !lines.isEmpty else { return nil }

        result.steps = steps
        let oldTotal = stepsTotal(session.steps ?? [], sport: session.sport), newTotal = stepsTotal(steps, sport: session.sport)
        if oldTotal > 0 { result.durationMin = max(10, Int((Double(session.durationMin) * newTotal / oldTotal / 5).rounded()) * 5) }
        if result.durationMin != session.durationMin {
            lines.append(PlanChangeLine(label: String(localized: "Durée"), before: Fmt.duration(minutes: session.durationMin), after: Fmt.duration(minutes: result.durationMin)))
        }
        result.load = session.load?.lowercased().hasPrefix("é") == true ? "Modérée" : "Faible"
        result.subtitle = String(localized: "Version allégée · \(reason)")
        return (result, lines)
    }

    /// Changes asked in the chat. Nil fields are left as they are.
    struct Edit {
        var durationMin: Int?
        var repetitions: Int?
        var paceSecPerKm: Int?
        var zone: Int?
        var sport: Sport?
        var title: String?
    }

    static func apply(_ edit: Edit, to session: Session) -> (Session, [PlanChangeLine]) {
        var result = session
        var steps = session.steps ?? []
        var lines: [PlanChangeLine] = []

        if let sport = edit.sport, sport != session.sport {
            result.sport = sport
            // Pace targets don't carry over to another sport.
            if sport != .course {
                result.target?.paceSecPerKm = nil
                for i in steps.indices { steps[i].target?.paceSecPerKm = nil }
            }
            lines.append(PlanChangeLine(label: String(localized: "Sport"), before: session.sport.label, after: sport.label))
        }
        if let reps = edit.repetitions, reps > 0, let index = steps.firstIndex(where: { $0.repeatCount > 1 }) {
            let old = steps[index].repeatCount
            if reps != old {
                let before = StepText.amount(steps[index], sport: session.sport)
                steps[index].repeat_ = reps
                steps[index].name = renameCount(steps[index].name, from: old, to: reps)
                result.title = renameCount(result.title, from: old, to: reps)
                lines.append(PlanChangeLine(label: String(localized: "Répétitions"), before: before, after: StepText.amount(steps[index], sport: session.sport)))
            }
        }
        if let pace = edit.paceSecPerKm, pace > 0 {
            let before = paceText(session) ?? "–"
            result.target = (result.target ?? Target())
            result.target?.paceSecPerKm = pace
            for i in steps.indices where steps[i].target?.paceSecPerKm != nil || (steps[i].kind ?? "work") == "work" && steps[i].zone >= 3 {
                if steps[i].target == nil { steps[i].target = Target() }
                steps[i].target?.paceSecPerKm = pace
            }
            lines.append(PlanChangeLine(label: String(localized: "Allure"), before: before, after: "\(Fmt.pace(pace)) /km"))
        }
        if let zone = edit.zone, (1...5).contains(zone) {
            let hardest = steps.map(\.zone).max()
            for i in steps.indices where (steps[i].kind ?? "work") == "work" { steps[i].zone = zone }
            if steps.isEmpty { steps = [Step(name: result.title, zone: zone, durationMin: Double(result.durationMin))] }
            lines.append(PlanChangeLine(label: String(localized: "Zone"), before: hardest.map { "Z\($0)" } ?? "–", after: "Z\(zone)"))
        }
        if let minutes = edit.durationMin, minutes > 0, minutes != session.durationMin {
            // Scale the longest work step so the steps still add up.
            let total = stepsTotal(steps, sport: result.sport) / 60
            if total > 0, let index = steps.indices.max(by: { stepSeconds(steps[$0], sport: result.sport) < stepSeconds(steps[$1], sport: result.sport) }) {
                let delta = Double(minutes) - total
                let current = stepSeconds(steps[index], sport: result.sport) / 60
                let factor = max(0.2, (current + delta) / max(current, 1))
                if let m = steps[index].durationMin { steps[index].durationMin = (m * factor).rounded() }
                if let d = steps[index].distanceM { steps[index].distanceM = (d * factor / 100).rounded() * 100 }
                if steps[index].repeatCount == 1, let s = steps[index].durationSec { steps[index].durationSec = Int(Double(s) * factor) }
            }
            result.durationMin = minutes
            lines.append(PlanChangeLine(label: String(localized: "Durée"), before: Fmt.duration(minutes: session.durationMin), after: Fmt.duration(minutes: minutes)))
        }
        if let title = edit.title?.trimmingCharacters(in: .whitespaces), !title.isEmpty, title != result.title {
            result.title = title
        }
        result.steps = steps.isEmpty ? session.steps : steps
        return (result, lines)
    }

    /// Every not-done session of `a` goes to `b` and the other way round.
    static func swap(_ a: String, _ b: String, in sessions: [Session]) -> (before: [Session], after: [Session]) {
        let touched = sessions.filter { ($0.date == a || $0.date == b) && !$0.isDone }
        let after = touched.map { s -> Session in
            var copy = s
            copy.date = s.date == a ? b : a
            return copy
        }
        return (touched, after)
    }

    // MARK: Helpers

    static func paceText(_ session: Session) -> String? {
        if let pace = session.target?.paceSecPerKm ?? session.steps?.compactMap({ $0.target?.paceSecPerKm }).min() { return "\(Fmt.pace(pace)) /km" }
        if let swim = session.target?.swimPaceSecPer100m ?? session.steps?.compactMap({ $0.target?.swimPaceSecPer100m }).min() { return "\(Fmt.pace(swim)) /100 m" }
        if let speed = session.target?.speedKmh ?? session.steps?.compactMap({ $0.target?.speedKmh }).max() { return "\(Fmt.number(speed, decimals: 1)) km/h" }
        return nil
    }

    private static func slower(_ target: Target?) -> Target? {
        guard var t = target else { return nil }
        t.paceSecPerKm = t.paceSecPerKm.map { $0 + 10 }
        t.swimPaceSecPer100m = t.swimPaceSecPer100m.map { $0 + 4 }
        t.speedKmh = t.speedKmh.map { ($0 * 0.92 * 10).rounded() / 10 }
        t.hrMin = t.hrMin.map { $0 - 5 }
        t.hrMax = t.hrMax.map { $0 - 5 }
        return t
    }

    /// "6 × 800 m" → "4 × 800 m"
    private static func renameCount(_ text: String, from old: Int, to new: Int) -> String {
        text.replacingOccurrences(of: "\(old) ×", with: "\(new) ×").replacingOccurrences(of: "\(old)x", with: "\(new)x")
    }

    static func stepsTotal(_ steps: [Step], sport: Sport) -> Double {
        steps.reduce(0) { $0 + stepSeconds($1, sport: sport) }
    }

    /// Estimated seconds of a step, repetitions and recoveries included.
    static func stepSeconds(_ step: Step, sport: Sport) -> Double {
        func distanceSeconds(_ meters: Double, target: Target?) -> Double {
            if let pace = target?.paceSecPerKm { return meters / 1000 * Double(pace) }
            if let swim = target?.swimPaceSecPer100m { return meters / 100 * Double(swim) }
            if let speed = target?.speedKmh, speed > 0 { return meters / 1000 / speed * 3600 }
            switch sport {
            case .velo: return meters / 1000 * 144
            case .natation: return meters / 100 * 120
            default: return meters / 1000 * 330
            }
        }
        let one = step.seconds.map(Double.init) ?? step.distanceM.map { distanceSeconds($0, target: step.target) } ?? 0
        let recovery = step.recovery.map { r in r.seconds.map(Double.init) ?? r.distanceM.map { distanceSeconds($0, target: nil) } ?? 0 } ?? 0
        let count = Double(step.repeatCount)
        return one * count + recovery * max(count - 1, 0)
    }
}
