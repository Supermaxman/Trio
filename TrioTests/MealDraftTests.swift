import Foundation
import Testing
@testable import Trio

private actor DraftServer: MealDraftRemote {
    var entries: [DashboardMealDraft]
    var responses: [MealDraftOutcome] = []
    var unavailable = false
    var deny = false
    var rejectDecision = true
    var reads = 0
    var delay: Duration = .zero

    init(_ entry: DashboardMealDraft) { entries = [entry, entry] }
    func list(_ values: [DashboardMealDraft], delay: Duration = .zero) {
        entries = values
        self.delay = delay
    }

    func setOffline(_ value: Bool) { unavailable = value }
    func setDenied(_ value: Bool) { deny = value }
    func acceptDecisions() { rejectDecision = false }
    func pending() async throws -> [DashboardMealDraft] {
        reads += 1
        let snapshot = entries
        if delay > .zero { try await Task.sleep(for: delay) }
        if deny { throw MealDraftError.denied }
        if unavailable { throw URLError(.notConnectedToInternet) }
        return snapshot
    }

    func resolve(_: UUID, as outcome: MealDraftOutcome) throws {
        responses.append(outcome)
        if rejectDecision { throw URLError(.timedOut) }
    }
}

@Suite("Private meal drafts") @MainActor struct MealDraftTests {
    static let fixture = """
    {"id":"84bb6dfb-5b68-4fd4-a4c9-8d7904914549","mealTime":"2025-06-03T19:15:00.123Z",
    "name":"Rice bowl","items":[{"food":"Rice","portion":"1 cup"}],"carbsGrams":42,
    "fatGrams":4,"proteinGrams":null,"assumptions":[],"sources":[]}
    """

    @Test func unknownsDatesAndLimitsRequireCorrection() throws {
        let raw = try JSONDecoder().decode(DashboardMealDraft.self, from: Data(Self.fixture.utf8))
        var draft = MealDraft(raw)
        let now = try #require(draft.date)
        var settings = TrioSettings()
        #expect(draft.protein == "")
        #expect(throws: MealDraftError.self) { try draft.reviewedEntry(settings: settings, now: now) }
        draft.protein = "0"
        for invalid in ["", "-1", "unknown", "42 g", "1e3", "2\n", "NaN"] {
            #expect(MealDraft.grams(invalid) == nil)
        }
        settings.maxCarbs = 40
        #expect(draft.validationMessage(settings: settings, now: now) != nil)
        draft.carbs = "39.5"
        draft.items[0].portion = "half a bowl"
        draft.note = "Label checked"
        let entry = try draft.reviewedEntry(settings: settings, now: now)
        #expect(entry.id == raw.id.uuidString)
        #expect(entry.actualDate == now)
        #expect(entry.carbs == 39.5 && entry.protein == 0 && entry.fat == 4)
        #expect(entry.note?.contains("half a bowl") == true && entry.note?.contains("Label checked") == true)
        #expect(entry.fpuID == nil)
        #expect(draft.validationMessage(settings: settings, now: now.addingTimeInterval(-1)) != nil)
        for bad in ["null", #""2025-06-03T19:15:00""#, #""2025-02-31T19:15:00Z""#, #""2025-06-03T19:15:00Zgarbage""#] {
            let json = Self.fixture.replacingOccurrences(of: #""2025-06-03T19:15:00.123Z""#, with: bad)
            let estimate = try JSONDecoder().decode(DashboardMealDraft.self, from: Data(json.utf8))
            #expect(MealDraft(estimate).date == nil)
        }
    }

    @Test func originsAndSources() throws {
        let origin = try #require(MealDraftOrigin(" HTTPS://dashboard.example.ts.net:443/ "))
        #expect(origin.url.absoluteString == "https://dashboard.example.ts.net")
        for address in ["http://dashboard.example.ts.net", "https://public.example", "https://a.b.ts.net/path",
                        "https://user@a.b.ts.net", "https://a.b.ts.net?x", "https://a.b.ts.net#section",
                        "https://a.b.ts.net.example.org", "https://a.b.ts.net:8080"] {
            #expect(MealDraftOrigin(address) == nil)
        }
        #expect(DashboardMealDraft.Source(title: "Label", url: "file:///private/test").webURL == nil)
    }

    @Test func linksAcceptOnlyTheExactDraftURLAndConfiguredOrigin() throws {
        let address = "https://dashboard.example.ts.net"
        let id = "84bb6dfb-5b68-4fd4-a4c9-8d7904914549"
        let link = "trio://meal-draft/" + id
        let url = try #require(URL(string: link))
        let route = MealDraftRoute(url: url, configured: address)
        #expect(route.destination == .review(UUID(uuidString: id)!))
        #expect(route.origin == MealDraftOrigin(address))
        #expect(route.id != MealDraftRoute(url: url, configured: address).id)
        #expect(MealDraftRoute(url: url, configured: "").origin == nil)
        for invalid in [
            "https://meal-draft/" + id, "trio://other/" + id, "trio://meal-draft", "trio://meal-draft/not-a-uuid",
            "trio://meal-draft/" + id.uppercased(), "trio://user@meal-draft/" + id, "trio://meal-draft:443/" + id,
            "trio://meal-draft//" + id, "trio://meal-draft/%38" + String(id.dropFirst()), link + "/", link + "#",
            link + "?", link + "?origin=https://other.example.ts.net", link + "/save"
        ] {
            let candidate = try #require(URL(string: invalid))
            let rejected = MealDraftRoute(url: candidate, configured: address)
            #expect(rejected.destination == .invalidLink)
            #expect(rejected.origin == route.origin)
        }
    }

    @Test func aNewLinkReplacesTheInboxRouteUntilTheSheetCloses() throws {
        let origin = try #require(MealDraftOrigin("https://dashboard.example.ts.net"))
        let state = AppState()
        #expect(!state.showingMealDraft)
        state.mealDraftRoute = MealDraftRoute(inbox: origin)
        #expect(state.showingMealDraft)
        let link = try #require(URL(string: "trio://meal-draft/84bb6dfb-5b68-4fd4-a4c9-8d7904914549"))
        let review = MealDraftRoute(url: link, configured: origin.url.absoluteString)
        state.mealDraftRoute = review
        #expect(state.showingMealDraft && state.mealDraftRoute?.id == review.id)
        state.showingMealDraft = false
        #expect(state.mealDraftRoute == nil)
    }

    @Test func linkWaitsForThePollAndKeepsEditsOnlyOnTheMatchingPendingDraft() async throws {
        let raw = try JSONDecoder().decode(DashboardMealDraft.self, from: Data(Self.fixture.utf8))
        let other = try JSONDecoder().decode(DashboardMealDraft.self, from: Data("""
        {"id":"8655945c-cb3c-4c11-990b-b848b998ac69","name":"Toast","mealTime":"2025-06-04T19:15:00Z"}
        """.utf8))
        let remote = DraftServer(raw)
        await remote.list([other, raw], delay: .milliseconds(150))
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let inbox = MealDraftInbox(file: dir.appending(path: "inbox"), remote: remote, settings: { TrioSettings() },
                                   save: { _ in Issue.record("Unexpected save") }, hasSaved: { _ in false })
        async let poll = inbox.refresh()
        async let link = inbox.lookup(raw.id)
        let (success, result) = await (poll, link)
        #expect(success && result == .found)
        #expect(await remote.reads == 1)
        #expect(inbox.pending.first?.id == other.id)
        var draft = try #require(inbox.draft(raw.id))
        draft.note = "Half a bowl"
        inbox.edit(draft)
        await remote.list([raw, other])
        #expect(await inbox.lookup(raw.id) == .found)
        #expect(inbox.draft(raw.id) == draft)
        await remote.list([other])
        #expect(await inbox.lookup(raw.id) == .missing)
        #expect(inbox.draft(raw.id) == nil)
        #expect(!inbox.didResolve(raw.id))
        #expect(inbox.pending.map(\.id) == [other.id])
        #expect(await remote.responses.isEmpty)
        await remote.acceptDecisions()
        await inbox.dismiss(other.id)
        #expect(await inbox.lookup(other.id) == .missing)
        #expect(inbox.didResolve(other.id))
        #expect(await remote.responses == [.dismissed])
        await remote.setDenied(true)
        await inbox.refresh()
        #expect(!inbox.didResolve(other.id))
    }

    @Test func offlineAndDeniedLinksDoNotReopenTheCacheAndBackoffResets() async throws {
        let raw = try JSONDecoder().decode(DashboardMealDraft.self, from: Data(Self.fixture.utf8))
        let remote = DraftServer(raw)
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        func open() -> MealDraftInbox {
            MealDraftInbox(file: dir.appending(path: "inbox"), remote: remote, settings: { TrioSettings() },
                           save: { _ in Issue.record("Unexpected save") }, hasSaved: { _ in false })
        }
        let inbox = open()
        #expect(await inbox.lookup(raw.id) == .found)
        #expect(inbox.pollSeconds == 5)
        await remote.setOffline(true)
        for seconds in [10, 20, 40, 60, 60] {
            guard case .unavailable = await inbox.lookup(raw.id) else {
                Issue.record("Opened a cached draft from a link")
                return
            }
            #expect(inbox.pollSeconds == seconds)
            #expect(inbox.pending.map(\.id) == [raw.id])
        }
        await remote.setDenied(true)
        guard case .unavailable = await inbox.lookup(raw.id) else {
            Issue.record("Opened a denied draft")
            return
        }
        #expect(inbox.denied && inbox.pending.isEmpty)
        await remote.setDenied(false)
        let reopened = open()
        #expect(reopened.denied && reopened.pending.isEmpty)
        await reopened.refresh()
        #expect(reopened.denied && reopened.draft(raw.id) == nil)
        await remote.setOffline(false)
        #expect(await reopened.lookup(raw.id) == .found)
        #expect(reopened.pollSeconds == 5)
        #expect(await remote.responses.isEmpty)
    }

    @Test func editsSurviveOfflineAndDismissalNeverSaves() async throws {
        let raw = try JSONDecoder().decode(DashboardMealDraft.self, from: Data(Self.fixture.utf8))
        let remote = DraftServer(raw)
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "inbox")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var saves = 0
        func open() -> MealDraftInbox {
            MealDraftInbox(file: file, remote: remote, settings: { TrioSettings() }, save: { _ in saves += 1 }, hasSaved: { _ in false })
        }
        let inbox = open()
        await inbox.refresh()
        var draft = try #require(inbox.pending.first)
        #expect(inbox.pending.count == 1)
        draft.items[0].portion = "2 spoons"
        draft.note = "Check the package"
        inbox.edit(draft)
        await inbox.refresh()
        await remote.setOffline(true)
        let reopened = open()
        #expect(reopened.pending == [draft])
        await reopened.refresh()
        #expect(reopened.draft(draft.id) == draft)
        await reopened.save(draft)
        #expect(saves == 0)
        await reopened.dismiss(draft.id)
        await remote.setOffline(false)
        await remote.acceptDecisions()
        let retry = open()
        await retry.refresh()
        await retry.refresh()
        #expect(retry.pending.isEmpty && !retry.hasUnsent)
        #expect(await remote.responses == [.dismissed])
        #expect(saves == 0)
    }

    @Test func interruptedSaveReconcilesAfterMealDeletionAndLostReply() async throws {
        let raw = try JSONDecoder().decode(DashboardMealDraft.self, from: Data(Self.fixture.utf8))
        let remote = DraftServer(raw)
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let file = dir.appending(path: "inbox")
        let interrupted = dir.appending(path: "interrupted")
        defer { try? FileManager.default.removeItem(at: dir) }
        var saves = 0
        var confirmed = false
        let inbox = MealDraftInbox(file: file, remote: remote, settings: { TrioSettings() }, save: { _ in
            try FileManager.default.copyItem(at: file, to: interrupted)
            saves += 1
            confirmed = true
        }, hasSaved: { _ in confirmed })
        await inbox.refresh()
        var draft = try #require(inbox.pending.first)
        draft.protein = "7"
        inbox.edit(draft)
        await inbox.save(draft)
        #expect(saves == 1 && inbox.pending.isEmpty && inbox.hasUnsent)
        #expect(inbox.didResolve(draft.id))
        let reopened = MealDraftInbox(file: interrupted, remote: remote, settings: { TrioSettings() },
                                      save: { _ in saves += 1 }, hasSaved: { _ in confirmed })
        await remote.acceptDecisions()
        await reopened.refresh()
        await reopened.save(draft)
        await reopened.dismiss(draft.id)
        await reopened.refresh()
        #expect(reopened.pending.isEmpty && !reopened.hasUnsent && saves == 1)
        #expect(await remote.responses == [.saved, .saved])
    }
}
