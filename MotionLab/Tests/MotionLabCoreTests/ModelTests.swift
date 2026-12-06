import Foundation
import Testing
@testable import MotionLabCore

@Suite("Models and validation")
struct ModelTests {
    @Test func defaultProfilesAreValid() {
        let profiles = AutomationProfile.defaultProfiles()
        #expect(profiles.count == 2)
        for profile in profiles {
            #expect(profile.isValid, "\(profile.name): \(profile.validationIssues)")
        }
    }

    @Test func validationRejectsEmptyNameAndNoActions() {
        var profile = AutomationProfile(name: "  ")
        profile.mouse.isEnabled = false
        profile.keyboard.isEnabled = false
        #expect(profile.validationIssues.count == 2)
        #expect(!profile.isValid)
    }

    @Test func validationRejectsUntypeableKeyboardText() {
        var profile = AutomationProfile(name: "Keys")
        profile.keyboard.isEnabled = true
        profile.keyboard.testText = "\n\t"
        profile.keyboard.allowReturnAndTab = false
        #expect(profile.validationIssues.contains { $0.contains("no typeable characters") })
        profile.keyboard.allowReturnAndTab = true
        #expect(profile.isValid)
    }

    @Test func clampingKeepsValuesInRange() {
        var profile = AutomationProfile(name: " Clamp ")
        profile.mouse.movementDuration = -3
        profile.mouse.interval = .infinity
        profile.mouse.edgeInset = 10_000
        profile.keyboard.interval = 0
        profile.schedule.sessionDuration = 1
        profile.schedule.pauseBetweenSessions = -1
        profile.schedule.sessionCount = 1_000
        let clamped = profile.clamped()
        #expect(clamped.name == "Clamp")
        #expect(clamped.mouse.movementDuration == MouseSettings.movementDurationRange.lowerBound)
        #expect(clamped.mouse.interval == MouseSettings.intervalRange.lowerBound)
        #expect(clamped.mouse.edgeInset == MouseSettings.edgeInsetRange.upperBound)
        #expect(clamped.keyboard.interval == KeyboardSettings.intervalRange.lowerBound)
        #expect(clamped.schedule.sessionDuration == ScheduleSettings.sessionDurationRange.lowerBound)
        #expect(clamped.schedule.pauseBetweenSessions == 0)
        #expect(clamped.schedule.sessionCount == ScheduleSettings.sessionCountRange.upperBound)
    }

    @Test func profileCodableRoundTrip() throws {
        var profile = AutomationProfile.defaultProfiles(now: Date(timeIntervalSince1970: 1_700_000_000))[1]
        profile.preferredTarget = TargetDescriptor(bundleIdentifier: "com.apple.TextEdit", name: "TextEdit")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(AutomationProfile.self, from: encoder.encode(profile))
        #expect(decoded == profile)
    }

    @Test func plannedTotalDuration() {
        let schedule = ScheduleSettings(sessionDuration: 60, pauseBetweenSessions: 10, sessionCount: 3)
        #expect(schedule.plannedTotalDuration == 200)
    }

    @Test func phaseLabels() {
        #expect(EnginePhase.idle.statusLabel == "Idle")
        #expect(EnginePhase.running.statusLabel == "Running")
        #expect(EnginePhase.betweenSessions.statusLabel == "Running")
        #expect(EnginePhase.paused(.user).statusLabel == "Paused")
        #expect(EnginePhase.paused(.targetInactive).statusLabel == "Paused")
        #expect(EnginePhase.paused(.user).isPaused)
        #expect(!EnginePhase.idle.isActive)
    }

    @Test func endReasonInterruptionClassification() {
        #expect(!EndReason.completed.isInterruption)
        #expect(!EndReason.userStopped.isInterruption)
        for reason in [EndReason.emergencyStop, .targetLost, .targetTerminated, .permissionDenied,
                       .appTerminated, .error, .crashRecovered] {
            #expect(reason.isInterruption, "\(reason)")
        }
    }

    @Test func safetyPolicyFromSettingsIsClamped() {
        #expect(AppSettings(focusLossGracePeriod: -5).safetyPolicy.focusLossGracePeriod == 0)
        #expect(AppSettings(focusLossGracePeriod: 500).safetyPolicy.focusLossGracePeriod == 60)
    }

    @Test func formatting() {
        #expect(Formatting.clock(45) == "0:45")
        #expect(Formatting.clock(723) == "12:03")
        #expect(Formatting.clock(3723) == "1:02:03")
        #expect(Formatting.shortDuration(30) == "30 s")
        #expect(Formatting.shortDuration(120) == "2 min")
        #expect(Formatting.shortDuration(5400) == "1 h 30 min")
        #expect(Formatting.count(1_234_567) == "1,234,567")
        #expect(Formatting.count(12) == "12")
    }

    @Test func historyFilter() {
        let base = SessionRecord(profileID: nil, profileName: "P", targetName: "T", targetBundleIdentifier: nil,
                                 startedAt: Date())
        var completed = base; completed.endReason = .completed
        var stopped = base; stopped.endReason = .userStopped
        var lost = base; lost.endReason = .targetLost
        let all = [completed, stopped, lost]
        #expect(HistoryFilter.all.apply(to: all).count == 3)
        #expect(HistoryFilter.completed.apply(to: all).count == 1)
        #expect(HistoryFilter.interrupted.apply(to: all).map(\.endReason) == [.targetLost])
    }

    @Test func targetMatcher() {
        let apps = [testTarget, TargetApplication(processIdentifier: 1, bundleIdentifier: "com.other", name: "Other")]
        #expect(TargetMatcher.match(TargetDescriptor(bundleIdentifier: "com.other", name: "x"), in: apps)?
            .processIdentifier == 1)
        #expect(TargetMatcher.match(TargetDescriptor(bundleIdentifier: "com.none", name: "x"), in: apps) == nil)
        #expect(TargetMatcher.match(nil, in: apps) == nil)
    }
}

@Suite("Keystroke planner")
struct KeystrokePlannerTests {
    @Test func filtersControlCharactersAndLoops() {
        var planner = KeystrokePlanner(text: "a\nb\tc\u{07}", allowReturnAndTab: false)
        #expect(planner.keystrokes == [.text("a"), .text("b"), .text("c")])
        #expect((0..<5).compactMap { _ in planner.next() }
            == [.text("a"), .text("b"), .text("c"), .text("a"), .text("b")])
    }

    @Test func returnAndTabWhenAllowed() {
        let planner = KeystrokePlanner(text: "a\nb\t", allowReturnAndTab: true)
        #expect(planner.keystrokes == [.text("a"), .returnKey, .text("b"), .tab])
    }

    @Test func unicodeAndRewind() {
        var planner = KeystrokePlanner(text: "é👍🏽", allowReturnAndTab: false)
        #expect(planner.keystrokes.count == 2)
        #expect(planner.next() == .text("é"))
        planner.rewind()
        #expect(planner.next() == .text("é"))
        #expect(planner.next() == .text("👍🏽"))
    }

    @Test func emptyPlanner() {
        var planner = KeystrokePlanner(text: "", allowReturnAndTab: true)
        #expect(planner.isEmpty)
        #expect(planner.next() == nil)
    }
}

@Suite("Keyboard focus policy")
struct KeyboardFocusPolicyTests {
    @Test func decisions() {
        #expect(KeyboardFocusPolicy.decide(.textInput(role: "AXTextField"), requireTextInput: true) == .deliver)
        #expect(KeyboardFocusPolicy.decide(.nonTextElement(role: "AXButton"), requireTextInput: false) == .deliver)
        let withheld: [FocusAssessment] = [.secureField, .secureInputActive, .otherApplication, .noFocusedElement,
                                           .unavailable("x"), .nonTextElement(role: "AXButton")]
        for focus in withheld {
            #expect(KeyboardFocusPolicy.decide(focus, requireTextInput: true) != .deliver, "\(focus) should be withheld")
        }
        // Password fields are never typed into, even when text-input focus is not required.
        #expect(KeyboardFocusPolicy.decide(.secureField, requireTextInput: false) != .deliver)
    }
}
