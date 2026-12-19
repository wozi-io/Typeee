import Foundation
import Testing
@testable import Typeee

@MainActor
struct AccessTests {
    @Test func actualReadCanSucceedBeforeTrustFlagUpdates() {
        var starts = 0
        let state = Access.status(trusted: false, readable: true, paused: false) {
            starts += 1
            return true
        }
        #expect(state == .working)
        #expect(starts == 1)
    }

    @Test func trustWithoutReadCannotCompleteSetup() {
        var starts = 0
        for trusted in [false, true] {
            let state = Access.status(trusted: trusted, readable: false, paused: false) {
                starts += 1
                return true
            }
            #expect(state == (trusted ? .broken : .missing))
        }
        #expect(starts == 0)
    }

    @Test func reportsKeyboardFailureSeparately() {
        let state = Access.status(trusted: true, readable: true, paused: false) { false }
        #expect(state == .shortcutUnavailable)
        #expect(Access.status(trusted: true, readable: true, paused: true) {
            Issue.record("A paused app must not restart the shortcut")
            return false
        } == .working)
    }

    @Test func activeRecoveryChecksEverySecond() {
        #expect(Access.pollInterval(visible: true, status: .missing) == .seconds(1))
        #expect(Access.pollInterval(visible: true, status: .broken) == .seconds(1))
        #expect(Access.pollInterval(visible: true, status: .shortcutUnavailable) == .seconds(1))
        #expect(Access.pollInterval(visible: true, status: .working) == .seconds(3))
        #expect(Access.pollInterval(visible: false, status: .missing) == .seconds(3))
    }

    @Test func automaticGrantAdvancesOnceAndRevocationReturnsToSetup() throws {
        let suite = "TypeeeAccessTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let model = AppModel(preferences: preferences)
        #expect(model.stage == .permission)
        model.requestedAccess = true
        model.receiveAccess(.missing)
        #expect(model.waitingForAccess)
        model.receiveAccess(.shortcutUnavailable)
        #expect(model.stage == .permission)
        // Input Monitoring is a second switch. Ask for it first, then wait for it the same way.
        #expect(!model.waitingForAccess && !model.access.needsRelaunch)
        #expect(SetupHeader.title(for: .permission, access: model.access) == "Allow Input Monitoring")
        model.requestedAccess = true
        model.receiveAccess(.shortcutUnavailable)
        #expect(model.waitingForAccess)
        model.receiveAccess(.working)
        #expect(model.stage == .provider)
        #expect(!model.waitingForAccess && !model.access.needsRelaunch)
        model.stage = .practice
        model.receiveAccess(.working)
        #expect(model.stage == .practice)
        model.receiveAccess(.broken)
        #expect(model.stage == .permission)
        #expect(model.access.needsRelaunch)
        preferences.set(true, forKey: "complete")
        model.stage = .settings
        model.receiveAccess(.missing)
        model.receiveAccess(.working)
        #expect(model.stage == .settings)
    }
}

