import Combine
import Foundation
import LoopKit
import LoopKitUI
import Swinject
import Testing
import UserNotifications

@testable import Trio

/// Records `issueAlert` / `retractAlert` calls in order so tests can assert
/// the retract-then-issue re-arm semantics of `NotLoopingMonitor`. Every
/// other `TrioAlertManager` member is a no-op stub.
final class SpyAlertManager: TrioAlertManager {
    enum Call: Equatable {
        case retract(Alert.Identifier)
        case issue(Alert)
    }

    private(set) var callLog: [Call] = []
    private(set) var issuedAlerts: [Alert] = []
    private(set) var retractedIdentifiers: [Alert.Identifier] = []
    /// Runs once, just before the next alert is recorded.
    var beforeNextIssue: (() -> Void)?

    func issueAlert(_ alert: Alert) {
        let hook = beforeNextIssue
        beforeNextIssue = nil
        hook?()
        callLog.append(.issue(alert))
        issuedAlerts.append(alert)
    }

    func retractAlert(identifier: Alert.Identifier) {
        callLog.append(.retract(identifier))
        retractedIdentifiers.append(identifier)
    }

    // MARK: - No-op stubs

    func register(responder _: AlertResponder, for _: String) {}
    func register(soundVendor _: AlertSoundVendor, for _: String) {}
    func unregister(managerIdentifier _: String) {}

    func handleAcknowledgement(identifier _: Alert.Identifier) {}
    func handleNotificationResponse(_: UNNotificationResponse) {}
    func acknowledgeAllOutstanding() {}
    func replayUnacknowledgedAlerts() {}
    @MainActor func applySnooze(for _: TimeInterval) async {}
    func clearPendingNonCriticalNotifications() {}

    var muter: AlertMuter { AlertMuter() }
    let modalScheduler = TrioModalAlertScheduler()

    func soundURL(for _: Alert) -> URL? { nil }
}

@Suite("Trio Alerts: NotLoopingMonitor") struct NotLoopingMonitorTests {
    /// Reconstructed locally from the private statics in the source.
    private let criticalID = Alert.Identifier(
        managerIdentifier: "trio.aps",
        alertIdentifier: "loop.notActive"
    )
    private func warningID(_ step: Int) -> Alert.Identifier {
        Alert.Identifier(managerIdentifier: "trio.aps", alertIdentifier: "loop.notActive.w\(step)")
    }

    /// Steps are anchored to the last loop date, so the armed interval is a
    /// few milliseconds short of the nominal value by the time it is built.
    private func expectDelay(_ trigger: Alert.Trigger, _ minutes: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case let .delayed(interval) = trigger else {
            Issue.record("expected a delayed trigger, got \(trigger)", sourceLocation: sourceLocation)
            return
        }
        #expect(abs(interval - TimeInterval(minutes * 60)) < 5, sourceLocation: sourceLocation)
    }

    private func armLadder() -> SpyAlertManager {
        let subject = PassthroughSubject<Date, Never>()
        let spy = SpyAlertManager()
        let monitor = NotLoopingMonitor(loopDates: subject.eraseToAnyPublisher(), trioAlertManager: spy)
        subject.send(Date())
        _ = monitor // retain through the synchronous send
        return spy
    }

    @Test("A loop success arms five warnings and one critical") func armsFullLadder() {
        let spy = armLadder()
        #expect(spy.issuedAlerts.count == 6)

        let warnings = spy.issuedAlerts.filter { $0.identifier != criticalID }
        #expect(warnings.count == 5)
        for (index, minutes) in [20, 40, 60, 80, 100].enumerated() {
            let alert = warnings[index]
            #expect(alert.identifier == warningID(index + 1))
            expectDelay(alert.trigger, minutes)
            #expect(alert.interruptionLevel == .timeSensitive)
        }
    }

    @Test("The sixth step is critical at 120 minutes") func criticalStepAtTwoHours() {
        let spy = armLadder()
        guard let critical = spy.issuedAlerts.first(where: { $0.identifier == criticalID }) else {
            Issue.record("expected a critical escalation alert")
            return
        }
        expectDelay(critical.trigger, 120)
        #expect(critical.interruptionLevel == .critical)
    }

    @Test("Every step is retracted before anything is re-armed") func retractsWholeLadderFirst() {
        let spy = armLadder()
        let firstIssue = spy.callLog.firstIndex { if case .issue = $0 { return true }
            return false }
        let lastRetract = spy.callLog.lastIndex { if case .retract = $0 { return true }
            return false }
        guard let firstIssue, let lastRetract else {
            Issue.record("expected both retracts and issues")
            return
        }
        #expect(lastRetract < firstIssue)
        #expect(spy.retractedIdentifiers.count == 6)
        #expect(Set(spy.retractedIdentifiers) == Set([criticalID] + (1 ... 5).map(warningID)))
    }

    @Test("A recovered loop re-arms the whole ladder again") func reArmsOnEachSuccess() {
        let subject = PassthroughSubject<Date, Never>()
        let spy = SpyAlertManager()
        let monitor = NotLoopingMonitor(loopDates: subject.eraseToAnyPublisher(), trioAlertManager: spy)

        subject.send(Date())
        subject.send(Date())

        #expect(spy.issuedAlerts.count == 12)
        #expect(spy.retractedIdentifiers.count == 12)
        _ = monitor
    }

    @Test("Warning identifiers resolve to the Time-Sensitive tier") func warningsAreCatalogedTimeSensitive() {
        for step in 1 ... 5 {
            guard let entry = AlertCatalogRegistry.lookup(warningID(step)) else {
                Issue.record("warning step \(step) has no catalog entry")
                return
            }
            #expect(entry.interruptionLevel == .timeSensitive)
            #expect(entry.concept == .notLooping)
        }
        #expect(AlertCatalogRegistry.lookup(criticalID)?.interruptionLevel == .critical)
    }

    @Test("Every step is delayed, never immediate") func allStepsDelayed() {
        for alert in armLadder().issuedAlerts {
            #expect(alert.trigger != .immediate)
        }
    }

    // MARK: - Snoozing after a relaunch

    /// Starts the monitor the way an app launch does, with `savedLoopDate` stored by an earlier run.
    private func relaunch(savedLoopDate: Date) -> (monitor: NotLoopingMonitor, aps: StubAPSManager, spy: SpyAlertManager) {
        let aps = StubAPSManager(lastLoopDate: savedLoopDate)
        let spy = SpyAlertManager()
        let container = Container()
        container.register(APSManager.self) { _ in aps }
        container.register(TrioAlertManager.self) { _ in spy }
        container.register(SettingsManager.self) { _ in StubSettingsManager() }
        container.register(Broadcaster.self) { _ in StubBroadcaster() }
        return (NotLoopingMonitor(resolver: container), aps, spy)
    }

    private func minutesAgo(_ minutes: Double) -> Date { Date(timeIntervalSinceNow: -minutes * 60) }

    @Test("A snooze after a relaunch keeps the saved loop's schedule") @MainActor func snoozeAfterRelaunch() throws {
        // Last loop 1:00, relaunch 2:30, snooze 2:35: the alarm stays due at 3:00.
        let app = relaunch(savedLoopDate: minutesAgo(95))
        app.monitor.snoozeDidChange(Date())

        try #require(app.spy.issuedAlerts.map(\.identifier) == [warningID(5), criticalID])
        expectDelay(app.spy.issuedAlerts[0].trigger, 5)
        expectDelay(app.spy.issuedAlerts[1].trigger, 25)
    }

    @Test("A snooze leaves an overdue critical alarm, the next loop clears it") @MainActor func snoozeWhenOverdue() {
        let app = relaunch(savedLoopDate: minutesAgo(125))
        app.monitor.snoozeDidChange(Date())

        #expect(!app.spy.retractedIdentifiers.contains(criticalID))
        #expect(app.spy.issuedAlerts.isEmpty)

        app.aps.lastLoopDateSubject.send(Date())
        #expect(app.spy.retractedIdentifiers.contains(criticalID))
        #expect(app.spy.issuedAlerts.count == 6)
    }

    @Test("With no loop ever saved, a snooze arms the ladder from launch") @MainActor func snoozeBeforeFirstLoop() throws {
        let app = relaunch(savedLoopDate: .distantPast)
        app.monitor.snoozeDidChange(Date())

        try #require(app.spy.issuedAlerts.count == 6)
        for (alert, minutes) in zip(app.spy.issuedAlerts, [20, 40, 60, 80, 100, 120]) {
            expectDelay(alert.trigger, minutes)
        }
    }

    @Test("A loop that finishes during a snooze sets the final schedule") @MainActor func loopFinishesDuringSnooze() throws {
        // Only the critical step is still ahead, so it is the alert the loop races with.
        let app = relaunch(savedLoopDate: minutesAgo(110))
        app.aps.lastLoopDateSubject.send(minutesAgo(110))
        let loop = DispatchGroup()
        app.spy.beforeNextIssue = {
            DispatchQueue.global().async(group: loop) { app.aps.lastLoopDateSubject.send(Date()) }
            // Times out when the loop has to wait for the snooze, as it should.
            _ = loop.wait(timeout: .now() + 1)
        }
        app.monitor.snoozeDidChange(Date())
        #expect(loop.wait(timeout: .now() + 10) == .success)

        let critical = try #require(app.spy.issuedAlerts.last { $0.identifier == criticalID })
        expectDelay(critical.trigger, 120)
    }
}

// MARK: - Stand-ins for the services the monitor resolves at launch

private final class StubAPSManager: APSManager {
    let lastLoopDate: Date
    let lastLoopDateSubject = PassthroughSubject<Date, Never>()
    let isManualTempBasal = false
    let isSuspended = false

    init(lastLoopDate: Date) { self.lastLoopDate = lastLoopDate }

    // MARK: - Unused by the monitor

    var pumpManager: PumpManagerUI?
    let bluetoothManager: BluetoothStateManager? = nil
    let pumpDisplayState = CurrentValueSubject<PumpDisplayState?, Never>(nil)
    let pumpName = CurrentValueSubject<String, Never>("")
    let isLooping = CurrentValueSubject<Bool, Never>(false)
    let bolusProgress = CurrentValueSubject<Decimal?, Never>(nil)
    let pumpExpiresAtDate = CurrentValueSubject<Date?, Never>(nil)
    let pumpActivatedAtDate = CurrentValueSubject<Date?, Never>(nil)
    let lastError = CurrentValueSubject<Error?, Never>(nil)
    let iobFileDidUpdate = PassthroughSubject<Void, Never>()

    func heartbeat(date _: Date) {}
    func markNextLoopUserInitiated() {}
    func enactBolus(amount _: Double, isSMB _: Bool, completion _: ((BolusEnactmentResult) -> Void)?) async {}
    func determineBasalSync() async throws {}
    func simulateDetermineBasal(
        simulatedCarbsAmount _: Decimal,
        simulatedBolusAmount _: Decimal,
        simulatedCarbsDate _: Date?
    ) async -> Determination? { nil }
    func roundBolus(amount: Decimal) -> Decimal { amount }
    func cancelBolus(_: ((Bool, String) -> Void)?) async {}
}

private final class StubSettingsManager: SettingsManager {
    var settings: TrioSettings = {
        var settings = TrioSettings()
        settings.dosingMode = .closed
        return settings
    }()

    var preferences = Preferences()
    let pumpSettings = PumpSettings(insulinActionCurve: 10, maxBolus: 10, maxBasal: 2)
    func updateInsulinCurve(_: InsulinType?) {}
}

/// Keeps other suites' snoozes away from the monitor under test.
private struct StubBroadcaster: Broadcaster {
    func register<T>(_: T.Type, observer _: T) {}
    func unregister<T>(_: T.Type, observer _: T) {}
    func unregister<T>(_: T.Type) {}
    func notify<T>(_: T.Type, on _: DispatchQueue, block _: @escaping (T) -> Void) {}
}
