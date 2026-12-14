import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var serverText = ""
    @State private var confirmReset = false
    @AppStorage(OnDeviceCoach.Feature.dailyNote.rawValue) private var aiNote = true
    @AppStorage(OnDeviceCoach.Feature.analysis.rawValue) private var aiAnalysis = true
    @AppStorage(OnDeviceCoach.Feature.lighter.rawValue) private var aiLighter = true

    var body: some View {
        NavigationStack {
            Form {
                appleIntelligenceSection

                Section {
                    if let url = model.connectorURL {
                        Text(url).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                        Button("Copier l'adresse", systemImage: "doc.on.doc") { UIPasteboard.general.string = url }
                        ShareLink(item: url) { Label("Partager", systemImage: "square.and.arrow.up") }
                    }
                    Button("Ouvrir Claude", systemImage: "sparkles") { ClaudeLink.openApp() }
                } header: {
                    Text("Connecteur Claude")
                } footer: {
                    Text("À ajouter dans Claude : Paramètres › Connecteurs › Ajouter un connecteur personnalisé. Garde cette adresse secrète : elle donne accès à tes données. Claude construit et ajuste ton programme ; il peut réécrire ce qu'Apple Intelligence a rédigé, et sa version la remplace.")
                }

                Section {
                    Button { Task { await model.refresh() } } label: {
                        HStack {
                            Label("Synchroniser maintenant", systemImage: "arrow.triangle.2.circlepath")
                            if model.isRefreshing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(model.isRefreshing)
                    if let sync = model.lastSync {
                        LabeledContent("Dernière synchro", value: sync.formatted(date: .abbreviated, time: .shortened))
                    }
                    LabeledContent("Séances Apple Santé", value: "\(model.workouts.count)")
                } header: {
                    Text("Données")
                }

                Section {
                    TextField("URL du serveur", text: $serverText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Appliquer") {
                        if let url = URL(string: serverText.trimmingCharacters(in: .whitespaces)), url.scheme != nil {
                            model.serverURL = url
                            model.resetAccount()
                            dismiss()
                            Task { await model.bootstrap() }
                        }
                    }
                    .disabled(serverText == model.serverURL.absoluteString)
                } header: {
                    Text("Serveur")
                } footer: {
                    Text("Changer de serveur crée un nouveau compte et un nouveau connecteur.")
                }

                #if DEBUG
                Section("Développement") {
                    Button {
                        Task { await model.seedDemoData() }
                    } label: {
                        HStack {
                            Label("Générer des données de démo (Apple Santé)", systemImage: "wand.and.stars")
                            if model.isSeeding { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(model.isSeeding)
                    Button("Revoir l'écran de connexion", systemImage: "arrow.uturn.backward") {
                        model.onboarded = false
                        dismiss()
                    }
                }
                #endif

                Section {
                    Button("Réinitialiser le compte", role: .destructive) { confirmReset = true }
                }
            }
            .navigationTitle("Réglages")
            .onChange(of: [aiNote, aiAnalysis, aiLighter]) { Task { await model.runOnDeviceCoach() } }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
            .onAppear { serverText = model.serverURL.absoluteString }
            .confirmationDialog("Réinitialiser ?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Réinitialiser", role: .destructive) {
                    model.resetAccount()
                    dismiss()
                    Task { await model.bootstrap() }
                }
            } message: {
                Text("Un nouveau compte et un nouveau connecteur seront créés. Il faudra reconnecter Claude.")
            }
        }
    }

    // MARK: Apple Intelligence

    private var appleIntelligenceSection: some View {
        let unavailable = OnDeviceCoach.unavailableReason
        let available = unavailable == nil
        return Section {
            HStack(spacing: DS.Spacing.s) {
                AuthorMark(author: .apple, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(available ? String(localized: "Apple Intelligence") : String(localized: "Apple Intelligence indisponible"))
                        .font(.dsCallout.weight(.semibold))
                    Text(unavailable ?? String(localized: "Sur l'appareil · fonctionne hors ligne"))
                        .font(.dsCaption).foregroundStyle(.dsTextSecondary)
                }
            }
            Toggle("Mot du jour chaque matin", isOn: available ? $aiNote : .constant(false)).disabled(!available)
            Toggle("Analyse après chaque séance", isOn: available ? $aiAnalysis : .constant(false)).disabled(!available)
            Toggle("Proposer d'alléger quand la forme est basse", isOn: available ? $aiLighter : .constant(false)).disabled(!available)
        } header: {
            Text("Apple Intelligence")
        } footer: {
            Text(available
                 ? String(localized: "Apple Intelligence écrit ces textes sur ton iPhone : rien n'est envoyé à Claude. Les changements de séance ne s'appliquent qu'avec ton accord.")
                 : String(localized: "Ces textes restent écrits par Claude, comme aujourd'hui."))
        }
        .studioComponent("Section · Apple Intelligence")
    }
}
