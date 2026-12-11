import Foundation
import Testing
@testable import Trio

private actor DraftServer: MealDraftRemote {
    var entries: [DashboardMealDraft]
    var responses: [MealDraftOutcome] = []
    var unavailable = false
    var deny = false
    var rejectDecision = true

    init(_ entry: DashboardMealDraft) { entries = [entry, entry] }
    func setOffline(_ value: Bool) { unavailable = value }
    func setDenied(_ value: Bool) { deny = value }
    func acceptDecisions() { rejectDecision = false }
    func pending() throws -> [DashboardMealDraft] {
        if deny { throw MealDraftError.denied }
        if unavailable { throw URLError(.notConnectedToInternet) }
        return entries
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
