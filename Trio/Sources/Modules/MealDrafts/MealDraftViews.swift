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
    @Environment(AppState.self) private var appState
    let origin: MealDraftOrigin

    init(origin: MealDraftOrigin, resolver: Resolver) {
        self.origin = origin
        _inbox = StateObject(wrappedValue: MealDraftInboxes.inbox(for: origin, resolver: resolver))
    }

    var body: some View {
        VStack(spacing: 0) {
            if !inbox.pending.isEmpty || inbox.needsAttention {
                Button { appState.mealDraftRoute = MealDraftRoute(inbox: origin) } label: {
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
    }
}

/// Present above the tabs so a link also works from History or Settings without resetting the tab.
struct MealDraftPresenter: ViewModifier {
    let address: String
    let resolver: Resolver
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var appeared = false

    func body(content: Content) -> some View {
        @Bindable var appState = appState
        let origin = MealDraftOrigin(address)
        // On a cold launch the tester warning is requested as the loading screen disappears.
        let ready = appeared && !DevelopmentBranchAlerter.shared.isPresented
        return content
            .onAppear { appeared = true }
            .task(id: scenePhase == .active ? origin?.url : nil) {
                guard scenePhase == .active, let origin else { return }
                let inbox = MealDraftInboxes.inbox(for: origin, resolver: resolver)
                while !Task.isCancelled {
                    await inbox.refresh()
                    do { try await Task.sleep(for: .seconds(inbox.pollSeconds)) } catch { return }
                }
            }
            .onChange(of: address) { appState.mealDraftRoute = nil }
            .sheet(isPresented: ready ? $appState.showingMealDraft : .constant(false)) {
                MealDraftSheet(origin: origin, resolver: resolver)
            }
    }
}

/// Keep one navigation bar alive when another link arrives during review.
/// Only the inbox uses a back stack. A link always replaces its contents at the root.
private struct MealDraftSheet: View {
    let origin: MealDraftOrigin?
    let resolver: Resolver
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var inboxPath: [UUID] = []
    @State private var lastRoute: MealDraftRoute?

    var body: some View {
        // SwiftUI clears the presentation binding before the sheet slides away.
        // Keep the outgoing content mounted, but always prefer an incoming link.
        let route = appState.mealDraftRoute ?? lastRoute
        NavigationStack(path: route?.destination == .inbox ? $inboxPath : .constant([])) {
            if let route {
                if route.destination == .inbox, let origin, origin == route.origin {
                    MealDraftList(inbox: MealDraftInboxes.inbox(for: origin, resolver: resolver))
                } else {
                    linkedDraft(route)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { dismiss() }
                            }
                        }
                }
            }
        }
        .onChange(of: route?.id, initial: true) { lastRoute = route }
        .privacySensitive()
        // System link confirmation can snapshot the outgoing editor. Cover it
        // while inactive without tearing down the form or discarding edits.
        .accessibilityHidden(scenePhase != .active)
        .overlay {
            if scenePhase != .active {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()
                    .overlay { ProgressView() }
            }
        }
    }

    @ViewBuilder private func linkedDraft(_ route: MealDraftRoute) -> some View {
        if route.destination == .invalidLink {
            ContentUnavailableView("Invalid meal link", systemImage: "link",
                                   description: Text("Open the draft again from Home."))
        } else if case let .review(id) = route.destination, let origin, origin == route.origin {
            LinkedMealDraft(inbox: MealDraftInboxes.inbox(for: origin, resolver: resolver), id: id)
                .id(route.id)
        } else {
            ContentUnavailableView("Connect to Home", systemImage: "fork.knife",
                                   description: Text("Open Settings → Services → Meal drafts in Trio."))
        }
    }
}

private struct LinkedMealDraft: View {
    let inbox: MealDraftInbox
    let id: UUID
    @State private var result: MealDraftInbox.LinkResult?
    @State private var attempt = 0
    @State private var loading = true

    var body: some View {
        ZStack {
            switch result {
            case nil:
                ProgressView("Opening meal draft…")
            case .found:
                MealDraftReview(inbox: inbox, id: id)
            case .missing:
                ContentUnavailableView("Draft no longer pending", systemImage: "fork.knife",
                                       description: Text("Check Meals in History for saved meals."))
            case let .unavailable(message):
                ContentUnavailableView {
                    Label("Can’t open meal draft", systemImage: "fork.knife")
                } description: {
                    Text(message)
                } actions: {
                    Button {
                        loading = true
                        attempt += 1
                    } label: {
                        Text("Try again").opacity(loading ? 0 : 1)
                            .overlay { if loading { ProgressView() } }
                    }
                    .disabled(loading)
                }
            }
        }
        .task(id: attempt) {
            guard loading else { return }
            let response = await inbox.lookup(id)
            guard !Task.isCancelled else { return }
            result = response
            loading = false
        }
    }
}

private struct MealDraftList: View {
    @ObservedObject var inbox: MealDraftInbox
    @Environment(\.dismiss) private var dismiss

    var body: some View {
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
}

struct MealDraftReview: View {
    private enum Field: Hashable {
        case text(WritableKeyPath<MealDraft, String>)
        case food(Int), portion(Int)
    }

    @ObservedObject var inbox: MealDraftInbox
    let id: UUID
    @State private var reviewed: MealDraft?
    @State private var lastDraft: MealDraft?
    @State private var choosingTime = false
    @State private var chosenTime = Date()
    @FocusState private var focusedField: Field?
    @Environment(\.dismiss) private var dismiss

    // A local save or dismissal removes the draft before the closing animation.
    // Keep the final values read-only for that transition. Never restore a revoked draft.
    private var displayedDraft: MealDraft? {
        if let draft = inbox.draft(id) { return draft }
        guard lastDraft?.id == id, inbox.didResolve(id) else { return nil }
        return lastDraft
    }

    /// Use the latest draft for every keystroke so independent text fields never overwrite each other.
    private func field<Value>(_ path: WritableKeyPath<MealDraft, Value>, default fallback: Value) -> Binding<Value> {
        Binding(
            get: { displayedDraft?[keyPath: path] ?? fallback },
            set: {
                guard var draft = inbox.draft(id) else { return }
                draft[keyPath: path] = $0
                inbox.edit(draft)
            }
        )
    }

    private func item(_ index: Int, _ path: WritableKeyPath<DashboardMealDraft.Item, String?>) -> Binding<String> {
        Binding(get: {
            guard let draft = displayedDraft, draft.items.indices.contains(index) else { return "" }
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
            if let draft = displayedDraft {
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
                .disabled(inbox.saving != nil || inbox.draft(id) == nil)
            } else {
                Color.clear
            }
        }
        .onChange(of: inbox.draft(id), initial: true) { _, draft in
            if let draft { lastDraft = draft } else { dismiss() }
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
