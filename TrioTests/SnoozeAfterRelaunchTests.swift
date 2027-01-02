import Foundation
import Swinject
import Testing

@testable import Trio

/// Every screen reads the end of a snooze from `UserDefaults.standard`, so these tests use it too and put back what was there.
@MainActor @Suite("Trio Alerts: a snooze survives a relaunch", .serialized) struct SnoozeAfterRelaunchTests {
    private let key = "UserNotificationsManager.snoozeUntilDate"
    private var savedEnd: Date? { UserDefaults.standard.object(forKey: key) as? Date }

    /// Builds the services again in the order the app does: the alert manager, then the notifications manager.
    private func relaunch() async throws -> TrioAlertManager {
        let coreDataStack = try await CoreDataStack.createForTests()
        let resolver = TrioApp.makeResolver(adding: [TestAssembly(testContext: coreDataStack.newTaskContext())])
        let alertManager = try #require(resolver.resolve(TrioAlertManager.self))
        _ = try #require(resolver.resolve(UserNotificationsManager.self))
        return alertManager
    }

    /// Regression: the notifications manager overwrote the saved end at launch. The first relaunch showed no
    /// snooze while alerts stayed muted, and the second one ended the snooze early.
    @Test("Two relaunches keep the end time and the mute") func snoozeSurvivesTwoRelaunches() async throws {
        let original = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }

        try await relaunch().applySnooze(for: 6 * 60 * 60)
        let end = try #require(savedEnd)

        for relaunchNumber in 1 ... 2 {
            let alertManager = try await relaunch()
            #expect(savedEnd == end, "relaunch \(relaunchNumber)")
            #expect(Home.StateModel().alarmsSnoozeUntil == end, "relaunch \(relaunchNumber)")
            #expect(alertManager.muter.shouldMute(at: end.addingTimeInterval(-60)), "relaunch \(relaunchNumber)")
            #expect(!alertManager.muter.shouldMute(at: end.addingTimeInterval(60)), "relaunch \(relaunchNumber)")
        }
    }

    /// Older builds left "no snooze" under this key in the JSON format of `@Persisted`.
    @Test("\"No snooze\" saved by an older build still reads as no snooze") func olderBuildSavedNoSnooze() async throws {
        let original = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }

        UserDefaults.standard.removeObject(forKey: key)
        _ = Persisted(wrappedValue: Date.distantPast, key: key)
        try #require(UserDefaults.standard.data(forKey: key) != nil)

        let alertManager = try await relaunch()
        #expect(savedEnd == nil)
        #expect(Home.StateModel().alarmsSnoozeUntil == .distantPast)
        #expect(!alertManager.muter.shouldMute(at: Date()))

        await alertManager.applySnooze(for: 60 * 60)
        let newEnd = try #require(savedEnd)
        #expect(newEnd > Date())
    }
}
