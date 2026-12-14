import SwiftUI

// Pieces shared by the screens where Apple Intelligence writes (design: UI Studio "Coach sur l'iPhone").

/// Apple Intelligence or Claude mark.
struct AuthorMark: View {
    let author: CoachAuthor
    var size: CGFloat = 14

    var body: some View {
        switch author {
        case .apple:
            Image(systemName: "apple.intelligence")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [.orange, .pink, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                .accessibilityLabel("Apple Intelligence")
        case .claude:
            ClaudeMark().frame(width: size, height: size)
        }
    }
}

/// "Rédigé via Apple Intelligence · 7:02" / "Rédigé par Claude · 8:15"
struct AuthorLine: View {
    let author: CoachAuthor
    var createdAt: String?
    var verb = String(localized: "Rédigé")

    var body: some View {
        HStack(spacing: 6) {
            AuthorMark(author: author, size: 12)
            Text(text)
        }
        .font(.dsCaption)
        .foregroundStyle(.dsTextSecondary)
        .studioComponent("Signature auteur")
    }

    private var text: String {
        let who = author == .apple ? String(localized: "\(verb) via Apple Intelligence") : String(localized: "\(verb) par Claude")
        guard let createdAt, !Fmt.time(isoString: createdAt).isEmpty else { return who }
        return "\(who) · \(Fmt.time(isoString: createdAt))"
    }
}

/// Grey lines while Apple Intelligence writes.
struct WritingPlaceholder: View {
    var lines = 3
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(0..<lines, id: \.self) { index in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.dsSurface)
                    .frame(height: 12)
                    .frame(maxWidth: index == lines - 1 ? 180 : .infinity)
            }
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(message)
            }
            .font(.dsCaption)
            .foregroundStyle(.dsTextSecondary)
            .padding(.top, 2)
        }
        .studioComponent("Rédaction en cours")
    }
}

/// "Répétitions  6 × 800 m → 4 × 800 m"
struct ChangeLines: View {
    let lines: [PlanChangeLine]

    var body: some View {
        VStack(spacing: DS.Spacing.xs) {
            ForEach(lines) { line in
                HStack(spacing: 6) {
                    Text(line.label).font(.dsCallout).foregroundStyle(.dsTextSecondary).lineLimit(1)
                    Spacer(minLength: DS.Spacing.xs)
                    Text(line.before).font(.dsCallout).strikethrough().foregroundStyle(.dsTextSecondary).lineLimit(1)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.dsTextSecondary)
                    Text(line.after).font(.dsCallout.weight(.semibold)).lineLimit(1)
                }
            }
        }
        .padding(DS.Spacing.s)
        .background(Color.dsSurface, in: RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
        .studioComponent("Changements")
    }
}

/// "Jeudi et samedi échangés · Modifié via Apple Intelligence · Annuler"
struct AppliedChangeBanner: View {
    let change: PlanChange
    var detail: String?
    let onUndo: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: DS.Spacing.s) {
            AuthorMark(author: .apple, size: 14)
            VStack(alignment: .leading, spacing: 4) {
                Text(change.kind == .lighter ? String(localized: "Séance allégée via Apple Intelligence") : change.title)
                    .font(.dsCallout.weight(.semibold))
                Text(detail ?? String(localized: "Modifié via Apple Intelligence\(change.appliedAt.map { " · " + $0.formatted(date: .omitted, time: .shortened) } ?? "")"))
                    .font(.dsCaption)
                    .foregroundStyle(.dsTextSecondary)
            }
            Spacer()
            Button("Annuler", action: onUndo)
                .font(.dsCallout.weight(.semibold))
                .foregroundStyle(.dsAccent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard(padding: DS.Spacing.s)
        .studioComponent("Changement appliqué")
    }
}

// MARK: - Lighter session (Aujourd'hui)

struct LighterSessionCard: View {
    let suggestion: LighterSuggestion
    @Environment(AppModel.self) private var model
    @State private var isApplying = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack(spacing: 6) {
                AuthorMark(author: .apple, size: 14)
                Text(suggestion.change.title).font(.dsHeadline)
            }
            HStack(spacing: DS.Spacing.xs) {
                if let hrv = suggestion.form.hrvMs {
                    signal(String(localized: "VFC"), "\(Int(hrv)) ms", suggestion.form.hrvDeltaPct.map { "\($0 > 0 ? "+" : "")\($0) %" }, low: suggestion.form.hrvLow)
                }
                if let sleep = suggestion.form.sleepMin {
                    signal(String(localized: "Sommeil"), Fmt.duration(minutes: Int(sleep)), suggestion.form.sleepDeltaMin.map { delta in
                        (delta < 0 ? "−" : "+") + Fmt.duration(minutes: abs(delta))
                    }, low: suggestion.form.sleepShort)
                }
                if let acwr = suggestion.form.acwr {
                    signal(String(localized: "Charge"), "×\(Fmt.number(acwr, decimals: 1))", String(localized: "7 j / 28 j"), low: suggestion.form.loadHigh)
                }
            }
            if let reason = suggestion.reason {
                Text(reason).font(.dsCallout)
            } else {
                WritingPlaceholder(lines: 2, message: String(localized: "Apple Intelligence rédige…"))
            }
            ChangeLines(lines: suggestion.change.lines)
            HStack(spacing: DS.Spacing.s) {
                Button("Garder la séance") { model.dismissLighter() }.buttonStyle(.dsSecondary)
                Button {
                    isApplying = true
                    Task { _ = await model.apply(suggestion.change); isApplying = false }
                } label: {
                    if isApplying { ProgressView().tint(.white) } else { Text("Appliquer") }
                }
                .buttonStyle(.dsPrimary)
                .disabled(isApplying)
            }
            AuthorLine(author: .apple, verb: String(localized: "Proposé"))
        }
        .dsCard()
        .studioComponent("Proposition d'ajustement")
    }

    private func signal(_ label: String, _ value: String, _ delta: String?, low: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.dsCaption).foregroundStyle(.dsTextSecondary)
            Text(value).font(.dsHeadline)
            if let delta { Text(delta).font(.dsCaption).foregroundStyle(low ? .orange : .dsTextSecondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.xs)
        .background(Color.dsSurface, in: RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous))
    }
}

// MARK: - Programme: text field that opens the chat

struct PlanChatField: View {
    let onSubmit: (String) -> Void
    @State private var text = ""

    var body: some View {
        HStack(spacing: DS.Spacing.xs) {
            AuthorMark(author: .apple, size: 14)
            TextField("Échanger deux jours, raccourcir une séance…", text: $text, axis: .vertical)
                .lineLimit(1...3)
                .submitLabel(.send)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel("Envoyer")
        }
        .font(.dsCallout)
        .padding(.leading, DS.Spacing.s)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Color.dsSurface, in: Capsule())
        .studioComponent("Saisie Apple Intelligence")
    }

    private func send() {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        text = ""
        onSubmit(message)
    }
}
