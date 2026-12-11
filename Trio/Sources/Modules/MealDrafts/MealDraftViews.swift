import SwiftUI
import Swinject

/// Use one writer per origin, including when a sheet remains mounted during a tab change.
@MainActor private enum MealDraftInboxes {
    static let active = NSMapTable<NSString, MealDraftInbox>.strongToWeakObjects()

    static func inbox(for origin: MealDraftOrigin, resolver: Resolver) -> MealDraftInbox {
        let key = origin.url.absoluteString as NSString
        if let inbox = active.object(forKey: key) { return inbox }
        let storage = resolver.resolve(CarbsStorage.self)!
        let settings = resolver.resolve(SettingsManager.self)!
        let inbox = MealDraftInbox(
            file: MealDraftInbox.cacheFile(origin: origin), remote: MealDraftClient(origin: origin),
            settings: { settings.settings }, save: storage.saveMealDraft, hasSaved: storage.hasSavedMealDraft
        )
        active.setObject(inbox, forKey: key)
        return inbox
    }
}

struct MealDraftConnectionView: View {
    let resolver: Resolver
    @AppStorage(MealDraftOrigin.setting) private var configured = ""
    @State private var address = ""

    var body: some View {
        Form {
            Section("Dashboard") {
                TextField("Tailscale HTTPS address", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .privacySensitive()
                Button(configured.isEmpty ? "Connect" : "Update address") {
                    if let origin = MealDraftOrigin(address) { configured = origin.url.absoluteString }
                }
                .disabled(MealDraftOrigin(address) == nil || MealDraftOrigin(address)?.url.absoluteString == configured)
                if !address.isEmpty, MealDraftOrigin(address) == nil {
                    Text("Enter the dashboard’s HTTPS ts.net address without a path.").foregroundStyle(.secondary)
                }
            }
            if let origin = MealDraftOrigin(configured) {
                let inbox = MealDraftInboxes.inbox(for: origin, resolver: resolver)
                Section {
                    MealDraftRefreshButton(inbox: inbox)
                    Button("Disconnect", role: .destructive) { configured = ""; address = "" }
                } footer: {
                    MealDraftConnectionStatus(inbox: inbox)
                }
            }
        }
        .navigationTitle("Meal drafts")
        .onAppear { address = configured }
    }
}

private struct MealDraftConnectionStatus: View {
    @ObservedObject var inbox: MealDraftInbox
    var body: some View {
        if let message = inbox.message { Text(message).foregroundStyle(.secondary) }
    }
}

private struct MealDraftRefreshButton: View {
    @ObservedObject var inbox: MealDraftInbox

    var body: some View {
        Button {
            Task { await inbox.refresh() }
        } label: {
            HStack {
                Text("Refresh drafts")
                Spacer()
                if inbox.refreshing {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
            }
        }
        .disabled(inbox.refreshing)
        .accessibilityValue(inbox.refreshing ? Text("Refreshing") : Text(""))
    }
}

struct MealDraftHomeBanner: View {
    @StateObject private var inbox: MealDraftInbox
    @Environment(\.scenePhase) private var scenePhase
    @State private var showing = false

    init(origin: MealDraftOrigin, resolver: Resolver) {
        _inbox = StateObject(wrappedValue: MealDraftInboxes.inbox(for: origin, resolver: resolver))
    }

    var body: some View {
        VStack(spacing: 0) {
            if !inbox.pending.isEmpty || inbox.needsAttention {
                Button { showing = true } label: {
                    HStack {
                        Image(systemName: "fork.knife").foregroundStyle(Color.loopYellow)
                        if inbox.pending.count == 1 { Text("Review meal draft") }
                        else if inbox.pending.isEmpty { Text("Check meal draft sync") }
                        else { Text("Review meal drafts (\(inbox.pending.count))") }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .padding(.horizontal).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await inbox.refresh()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .sheet(isPresented: $showing) { MealDraftList(inbox: inbox) }
    }
}

private struct MealDraftList: View {
    @ObservedObject var inbox: MealDraftInbox
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !inbox.denied {
                    ForEach(inbox.pending) { draft in
                        NavigationLink(value: draft.id) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(draft.name.isEmpty ? String(localized: "Unnamed meal") : draft.name).font(.headline)
                                if let date = draft.date {
                                    Text(date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if inbox.pending.isEmpty { Text("No meals to review").foregroundStyle(.secondary) }
                }
                MealDraftRefreshButton(inbox: inbox)
                if !inbox.denied {
                    if inbox.hasConflict {
                        Text("The dashboard has a different decision or no longer has this draft. Check Meals in History.")
                    } else if inbox.hasUnsent {
                        Text("Waiting to sync your decision.").foregroundStyle(.secondary)
                    }
                }
                if let message = inbox.message { Text(message).foregroundStyle(.secondary) }
            }
            .navigationDestination(for: UUID.self) { id in MealDraftReview(inbox: inbox, id: id) }
            .navigationTitle("Meal drafts")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .privacySensitive()
    }
}

struct MealDraftReview: View {
    private enum Field: Hashable {
        case text(WritableKeyPath<MealDraft, String>)
        case food(Int), portion(Int)
    }

    @ObservedObject var inbox: MealDraftInbox
    let id: UUID
    @State private var reviewed: MealDraft?
    @State private var choosingTime = false
    @State private var chosenTime = Date()
    @FocusState private var focusedField: Field?
    @Environment(\.dismiss) private var dismiss

    /// Use the latest draft for every keystroke so independent text fields never overwrite each other.
    private func field<Value>(_ path: WritableKeyPath<MealDraft, Value>, default fallback: Value) -> Binding<Value> {
        Binding(
            get: { inbox.draft(id)?[keyPath: path] ?? fallback },
            set: {
                guard var draft = inbox.draft(id) else { return }
                draft[keyPath: path] = $0
                inbox.edit(draft)
            }
        )
    }

    private func item(_ index: Int, _ path: WritableKeyPath<DashboardMealDraft.Item, String?>) -> Binding<String> {
        Binding(get: {
            guard let draft = inbox.draft(id), draft.items.indices.contains(index) else { return "" }
            return draft.items[index][keyPath: path] ?? ""
        }, set: {
            guard var draft = inbox.draft(id), draft.items.indices.contains(index) else { return }
            draft.items[index][keyPath: path] = $0
            inbox.edit(draft)
        })
    }

    private func grams(_ label: LocalizedStringKey, _ key: WritableKeyPath<MealDraft, String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("Unknown", text: field(key, default: ""))
                .focused($focusedField, equals: .text(key))
                .accessibilityLabel(label).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            Text("g").foregroundStyle(.secondary)
        }
    }

    private func mealTime(_ date: Date?) -> some View {
        // Give the unknown-time action the picker's native size, including at larger text sizes.
        ZStack(alignment: .leading) {
            DatePicker("Meal time", selection: Binding(
                get: { date ?? chosenTime },
                set: { newDate in
                    guard date != nil else { return }
                    field(\.date, default: nil).wrappedValue = newDate
                }
            ), in: ...max(Date(), date ?? chosenTime))
                .opacity(date == nil ? 0 : 1)
                .accessibilityHidden(date == nil)
                .allowsHitTesting(date != nil)
            if date == nil {
                Button("Choose meal time") { chosenTime = Date(); choosingTime = true }
            }
        }
    }

    var body: some View {
        Group {
            if let draft = inbox.draft(id) {
                let issue = draft.validationMessage(settings: inbox.mealSettings())
                Form {
                    Section("Meal") {
                        TextField("Meal name", text: field(\.name, default: ""))
                            .focused($focusedField, equals: .text(\.name))
                        mealTime(draft.date)
                    }
                    Section("Foods and portions") {
                        ForEach(draft.items.indices, id: \.self) { index in
                            VStack(alignment: .leading, spacing: 6) {
                                TextField("Food", text: item(index, \.food)).font(.headline)
                                    .focused($focusedField, equals: .food(index))
                                    .accessibilityLabel("Food")
                                TextField("Portion eaten", text: item(index, \.portion)).font(.subheadline)
                                    .focused($focusedField, equals: .portion(index))
                                    .accessibilityLabel("Portion eaten")
                            }
                        }
                    }
                    Section {
                        grams("Carbs", \.carbs)
                        grams("Protein", \.protein)
                        grams("Fat", \.fat)
                    } header: { Text("Estimated meal totals") } footer: {
                        Text("Changing a portion leaves the grams unchanged. Adjust the totals for what you ate.")
                    }
                    Section {
                        TextField("Note", text: field(\.note, default: ""), axis: .vertical)
                            .focused($focusedField, equals: .text(\.note))
                            .accessibilityLabel("Note")
                            .accessibilityIdentifier("mealDraftNote")
                        if !draft.assumptions.isEmpty || !draft.sources.isEmpty {
                            DisclosureGroup("Assumptions and sources") {
                                ForEach(draft.assumptions.indices, id: \.self) { Text(draft.assumptions[$0]) }
                                ForEach(0 ..< draft.sources.count, id: \.self) { index in
                                    let source = draft.sources[index]
                                    if let url = source.webURL {
                                        SwiftUI.Link(destination: url) {
                                            VStack(alignment: .leading) {
                                                Text(source.title)
                                                Text(url.host() ?? "").font(.caption)
                                            }
                                        }
                                    } else { Text(source.title) }
                                }
                            }
                        }
                    }
                    Section {
                        Button("Review totals") {
                            UIApplication.shared.endEditing()
                            reviewed = draft
                        }.disabled(issue != nil)
                        Button("Dismiss draft", role: .destructive) { Task { await inbox.dismiss(id) } }
                    } footer: {
                        VStack(alignment: .leading) {
                            if let message = inbox.message { Text(message) }
                            if let issue { Text(issue) }
                        }
                    }
                }
                .disabled(inbox.saving != nil)
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .navigationTitle("Review meal").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            if focusedField != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { focusedField = nil } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                    }
                    .accessibilityLabel("Dismiss keyboard")
                }
            }
        }
        .alert(
            "Save this meal?",
            isPresented: Binding(get: { reviewed != nil }, set: { if !$0 { reviewed = nil } }),
            presenting: reviewed
        ) { snapshot in
            Button("Keep editing", role: .cancel) {}
            Button("Save meal") { Task { await inbox.save(snapshot) } }
        } message: { snapshot in
            if let date = snapshot.date {
                Text("\(snapshot.name)\n\(date.formatted(date: .abbreviated, time: .shortened))\n\nCarbs \(snapshot.carbs) g\nProtein \(snapshot.protein) g\nFat \(snapshot.fat) g")
            }
        }
        .sheet(isPresented: $choosingTime) {
            NavigationStack {
                Form {
                    DatePicker("Date", selection: $chosenTime, in: ...Date(), displayedComponents: .date)
                    DatePicker("Time", selection: $chosenTime, in: ...Date(), displayedComponents: .hourAndMinute)
                        .accessibilityIdentifier("mealDraftTime")
                }
                .datePickerStyle(.compact)
                .navigationTitle("Meal time").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosingTime = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Use this time") { field(\.date, default: nil).wrappedValue = chosenTime; choosingTime = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}
