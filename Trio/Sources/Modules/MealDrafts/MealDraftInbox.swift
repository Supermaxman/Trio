import Combine
import CryptoKit
import Foundation

@MainActor final class MealDraftInbox: ObservableObject {
    private struct Decision: Codable, Equatable {
        enum Delivery: String, Codable { case waiting, acknowledged, conflict }
        let outcome: MealDraftOutcome
        var delivery: Delivery = .waiting
    }

    private struct Archive: Codable, Equatable {
        var drafts: [UUID: MealDraft] = [:]
        var confirming: Set<UUID> = []
        var decisions: [UUID: Decision] = [:]
        var accessDenied = false

        mutating func resolve(_ id: UUID, as outcome: MealDraftOutcome) {
            drafts[id] = nil
            confirming.remove(id)
            decisions[id] = Decision(outcome: outcome)
        }
    }

    @Published private var archive = Archive()
    @Published private(set) var message: String?
    @Published private(set) var saving: UUID?
    @Published private(set) var denied = false
    @Published private var refreshTask: Task<Bool, Never>?
    var refreshing: Bool { refreshTask != nil }
    private(set) var pollSeconds = 5
    private var loaded = false
    private let file: URL
    private let remote: MealDraftRemote
    private let saveReviewed: (MealDraft) async throws -> Void
    private let hasSaved: (UUID) async throws -> Bool
    let mealSettings: () -> TrioSettings

    init(
        file: URL, remote: MealDraftRemote, settings: @escaping () -> TrioSettings,
        save: @escaping (MealDraft) async throws -> Void, hasSaved: @escaping (UUID) async throws -> Bool
    ) {
        self.file = file
        self.remote = remote
        mealSettings = settings
        saveReviewed = save
        self.hasSaved = hasSaved
        // Size the Home banner from the protected cache before first layout.
        // A locked file is retried by refresh, and links still require a fresh response.
        try? load()
    }

    static func cacheFile(origin: MealDraftOrigin) -> URL {
        let key = SHA256.hash(data: Data(origin.url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "PrivateMealDrafts").appending(path: key + ".json")
    }

    var pending: [MealDraft] {
        guard !denied else { return [] }
        return archive.drafts.values.filter { !archive.confirming.contains($0.id) }
            .sorted { ($0.date ?? .distantPast, $0.id.uuidString) > ($1.date ?? .distantPast, $1.id.uuidString) }
    }

    var hasConflict: Bool { archive.decisions.values.contains { $0.delivery == .conflict } }
    var hasUnsent: Bool { archive.decisions.values.contains { $0.delivery == .waiting } }
    var needsAttention: Bool { !denied && (hasConflict || !archive.confirming.isEmpty || (message != nil && hasUnsent)) }

    func draft(_ id: UUID) -> MealDraft? { denied ? nil : archive.drafts[id] }
    func didResolve(_ id: UUID) -> Bool { !denied && archive.decisions[id] != nil }

    private func load() throws {
        guard !loaded else { return }
        do {
            archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            archive = Archive()
        }
        denied = archive.accessDenied
        loaded = true
    }

    /// Publish only after a protected atomic write. A failed write never replaces previously saved edits.
    private func change(_ update: (inout Archive) -> Void) throws {
        guard loaded else { throw MealDraftError.incomplete }
        var next = archive
        update(&next)
        guard next != archive else { return }
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtection])
        archive = next
    }

    func edit(_ draft: MealDraft) {
        guard !denied, archive.drafts[draft.id] != nil, !archive.confirming.contains(draft.id) else { return }
        do {
            try change { $0.drafts[draft.id] = draft }
        } catch {
            message = String(localized: "Couldn’t keep this edit. Check iPhone storage and try again.")
        }
    }

    func dismiss(_ id: UUID) async {
        guard !denied, draft(id) != nil, !archive.confirming.contains(id) else { return }
        do {
            try change { $0.resolve(id, as: .dismissed) }
            await refresh()
        } catch {
            message = String(localized: "Couldn’t dismiss this draft. Try again.")
        }
    }

    /// The review is bound to the exact values on screen, including all manual corrections.
    func save(_ reviewed: MealDraft) async {
        let id = reviewed.id
        guard !denied, saving == nil, draft(id) == reviewed, !archive.confirming.contains(id) else { return }
        if let error = reviewed.validationMessage(settings: mealSettings()) {
            message = error
            return
        }
        saving = id
        defer { saving = nil }
        do {
            try change { $0.confirming.insert(id) }
            try await saveReviewed(reviewed)
            try change { $0.resolve(id, as: .saved) }
        } catch {
            // An interruption after the native transaction (including a History edit/deletion)
            // is distinguishable from a failed save. Recovery never creates a treatment.
            do { try await reconcile(id) } catch {}
            if case let MealDraftError.review(reason) = error { message = reason }
            else { message = String(localized: "Check the meal draft again. Trio will verify whether it was saved.") }
            return
        }
        await refresh()
    }

    private func reconcile(_ id: UUID) async throws {
        guard archive.confirming.contains(id) else { return }
        if try await hasSaved(id) {
            try change { $0.resolve(id, as: .saved) }
        } else {
            try change { $0.confirming.remove(id) }
        }
    }

    enum LinkResult: Equatable {
        case found, missing, unavailable(String)
    }

    func lookup(_ id: UUID) async -> LinkResult {
        // A poll already on the wire may predate the new draft. Check once more on a miss.
        let joinedPoll = refreshing
        var current = await refresh()
        if joinedPoll, current, archive.drafts[id] == nil, archive.decisions[id] == nil, !Task.isCancelled {
            current = await refresh()
        }
        guard current, !denied else {
            return .unavailable(message ?? String(localized: "Couldn’t check this draft. Try again."))
        }
        guard archive.drafts[id] != nil, !archive.confirming.contains(id) else { return .missing }
        return .found
    }

    /// Foreground polling, manual refresh and links all wait for the same protected update.
    @discardableResult func refresh() async -> Bool {
        if let refreshTask { return await refreshTask.value }
        let task = Task {
            let success = await performRefresh()
            pollSeconds = success ? 5 : min(pollSeconds * 2, 60)
            refreshTask = nil
            return success
        }
        refreshTask = task
        return await task.value
    }

    private func performRefresh() async -> Bool {
        do {
            try load()
            for id in archive.confirming where id != saving { try await reconcile(id) }
        } catch {
            message = String(localized: "Unlock your iPhone and retry to open the saved drafts.")
            return false
        }

        do {
            let entries = try await remote.pending()
            let ids = Set(entries.map(\.id))
            // A successful GET is the current pending list. Duplicate deliveries never replace local edits.
            try change { next in
                next.accessDenied = false
                next.drafts = next.drafts.filter { ids.contains($0.key) || next.confirming.contains($0.key) }
                for entry in entries where next.drafts[entry.id] == nil && next.decisions[entry.id] == nil {
                    next.drafts[entry.id] = MealDraft(entry)
                }
            }
            denied = false
            for (id, decision) in archive.decisions where decision.delivery == .waiting {
                do {
                    try await remote.resolve(id, as: decision.outcome)
                    try change { $0.decisions[id]?.delivery = .acknowledged }
                } catch MealDraftError.conflict {
                    try change { $0.decisions[id]?.delivery = .conflict }
                }
            }
            message = nil
            return true
        } catch MealDraftError.denied {
            denied = true
            do { try change { $0.accessDenied = true } } catch { /* Keep hidden in memory as well. */ }
            message = String(localized: "Connect with the dashboard owner’s Tailscale account and retry.")
        } catch {
            message = String(localized: "Dashboard unavailable. Check your Tailscale connection and retry.")
        }
        return false
    }
}
