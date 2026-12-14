import SwiftUI

/// Small plan edits with Apple Intelligence (swap days, change a session). Every change is applied only with "Appliquer".
/// Design: UI Studio "Chat · modifier le programme".
struct PlanChatView: View {
    let firstMessage: String?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var chat = PlanChat()
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Spacing.m) {
                        if chat.items.isEmpty { intro }
                        ForEach(chat.items) { item in
                            row(item).id(item.id)
                        }
                        if chat.isThinking {
                            HStack(spacing: DS.Spacing.xs) {
                                AuthorMark(author: .apple, size: 18).frame(width: 22)
                                ProgressView().controlSize(.small)
                            }
                            .id("thinking")
                        }
                    }
                    .padding(.horizontal, DS.Spacing.m)
                    .padding(.vertical, DS.Spacing.s)
                }
                .onChange(of: chat.items.count) {
                    withAnimation { proxy.scrollTo(chat.items.last?.id, anchor: .bottom) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { inputBar }
            .navigationTitle("Modifier le programme")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
        .task {
            chat.start(sessions: model.sessions)
            if let firstMessage { await chat.send(firstMessage) } else { focused = true }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ item: PlanChat.Item) -> some View {
        switch item.content {
        case .user(let text):
            HStack {
                Spacer(minLength: 60)
                Text(text)
                    .font(.dsBody)
                    .foregroundStyle(.white)
                    .padding(.horizontal, DS.Spacing.s)
                    .padding(.vertical, DS.Spacing.xs)
                    .background(Color.dsAccent, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        case .assistant(let text):
            HStack(alignment: .top, spacing: DS.Spacing.xs) {
                AuthorMark(author: .apple, size: 18).frame(width: 22)
                Text(text).font(.dsBody)
                Spacer(minLength: 0)
            }
        case .change(let change):
            changeCard(change, item: item)
        case .claude(let request):
            CoachButton(title: String(localized: "Demander à Claude"), kind: .primary, showsHint: true) {
                ClaudeLink.open(ClaudeLink.planRequest(request))
            }
            .padding(.leading, 30)
        }
    }

    @ViewBuilder
    private func changeCard(_ change: PlanChange, item: PlanChat.Item) -> some View {
        switch item.status {
        case .applied:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("\(change.title) · appliqué")
                Spacer()
                Button("Annuler") { Task { await model.undo(change); chat.mark(item, .cancelled) } }
                    .foregroundStyle(.dsAccent)
            }
            .font(.dsCaption.weight(.semibold))
            .padding(.leading, 30)
        case .cancelled:
            Text("\(change.title) · annulé")
                .font(.dsCaption)
                .foregroundStyle(.dsTextSecondary)
                .padding(.leading, 30)
        case .proposed, .applying:
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                Text(change.title).font(.dsHeadline)
                ChangeLines(lines: change.lines)
                HStack(spacing: DS.Spacing.s) {
                    Button("Annuler") { chat.mark(item, .cancelled) }.buttonStyle(.dsSecondary)
                    Button {
                        chat.mark(item, .applying)
                        Task {
                            let ok = await model.apply(change)
                            chat.mark(item, ok ? .applied : .proposed)
                            if ok { chat.start(sessions: model.sessions) }
                        }
                    } label: {
                        if item.status == .applying { ProgressView().tint(.white) } else { Text("Appliquer") }
                    }
                    .buttonStyle(.dsPrimary)
                    .disabled(item.status == .applying)
                }
            }
            .dsCard()
            .padding(.leading, 30)
            .studioComponent("Proposition de changement")
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                AuthorMark(author: .apple, size: 28)
                Text("Qu'est-ce qu'on change ?").font(.dsTitle)
                Text("Déplace ou modifie des séances d'ici la fin de la semaine prochaine. Tu valides chaque changement avant qu'il s'applique.")
                    .font(.dsCallout).foregroundStyle(.dsTextSecondary)
            }
            .padding(.top, DS.Spacing.l)
            ForEach(PlanChat.suggestions, id: \.text) { suggestion in
                Button { Task { await chat.send(suggestion.text) } } label: {
                    HStack(spacing: DS.Spacing.s) {
                        Image(systemName: suggestion.icon).foregroundStyle(.dsAccent).frame(width: 22)
                        Text(suggestion.text).font(.dsCallout).foregroundStyle(.dsTextPrimary).multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "arrow.up.left").font(.caption).foregroundStyle(.dsTextSecondary)
                    }
                    .padding(DS.Spacing.s)
                    .background(Color.dsSurface, in: RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.xs) {
                AuthorMark(author: .apple, size: 14)
                TextField("Demande un changement…", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit(send)
            }
            .font(.dsBody)
            .padding(.horizontal, DS.Spacing.s)
            .padding(.vertical, 10)
            .background(Color.dsSurface, in: Capsule())
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
            }
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || chat.isThinking)
            .accessibilityLabel("Envoyer")
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.xs)
        .background(.bar)
    }

    private func send() {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !chat.isThinking else { return }
        text = ""
        Task { await chat.send(message) }
    }
}

/// The conversation. The model runs in `PlanChatEngine` (iOS 26+).
@MainActor @Observable
final class PlanChat {
    struct Item: Identifiable {
        enum Content {
            case user(String), assistant(String), change(PlanChange), claude(String)
        }
        enum Status { case proposed, applying, applied, cancelled }

        let id = UUID()
        var content: Content
        var status = Status.proposed
    }

    static let suggestions: [(icon: String, text: String)] = [
        ("arrow.left.arrow.right", String(localized: "Échanger jeudi et samedi")),
        ("timer", String(localized: "Raccourcir la sortie longue")),
        ("figure.outdoor.cycle", String(localized: "Remplacer la natation par du vélo")),
        ("bed.double", String(localized: "Ajouter un jour de repos cette semaine")),
    ]

    private(set) var items: [Item] = []
    private(set) var isThinking = false
    private var engine: AnyObject?

    /// (Re)starts the model with the current plan: today → end of next week.
    func start(sessions: [Session]) {
        #if canImport(FoundationModels)
        if #available(iOS 26, *), OnDeviceCoach.isAvailable {
            let end = Day.add(13, to: Day.weekStart(Date()))
            var days: [String] = []
            var day = Day.calendar.startOfDay(for: Date())
            while day <= end { days.append(Day.string(day)); day = Day.add(1, to: day) }
            engine = PlanChatEngine(sessions: sessions, days: days)
        }
        #endif
    }

    func mark(_ item: Item, _ status: Item.Status) {
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index].status = status }
    }

    func send(_ text: String) async {
        items.append(Item(content: .user(text)))
        isThinking = true
        defer { isThinking = false }
        #if canImport(FoundationModels)
        if #available(iOS 26, *), let engine = engine as? PlanChatEngine {
            do {
                let result = try await engine.send(text)
                let reply = result.reply.trimmingCharacters(in: .whitespacesAndNewlines)
                if !reply.isEmpty { items.append(Item(content: .assistant(reply))) }
                items += result.changes.map { Item(content: .change($0)) }
                if let request = result.claudeRequest { items.append(Item(content: .claude(request))) }
            } catch {
                log.error("plan chat: \(String(describing: error), privacy: .public)")
                items.append(Item(content: .assistant(String(localized: "Je n'ai pas réussi à traiter ta demande. Reformule-la, ou demande à Claude."))))
                items.append(Item(content: .claude(text)))
            }
            return
        }
        #endif
        items.append(Item(content: .claude(text)))
    }
}
