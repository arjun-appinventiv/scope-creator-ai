import XCTest
@testable import MotionLabCore

final class ModelTests: XCTestCase {
    func testDefaultProfilesAreValid() {
        let profiles = AutomationProfile.defaultProfiles()
        XCTAssertEqual(profiles.count, 2)
        for profile in profiles {
            XCTAssertTrue(profile.isValid, "\(profile.name): \(profile.validationIssues)")
        }
    }

    func testValidationRejectsEmptyNameAndNoActions() {
        var profile = AutomationProfile(name: "  ")
        profile.mouse.isEnabled = false
        profile.keyboard.isEnabled = false
        let issues = profile.validationIssues
        XCTAssertEqual(issues.count, 2)
        XCTAssertFalse(profile.isValid)
    }

    func testValidationRejectsUntypeableKeyboardText() {
        var profile = AutomationProfile(name: "Keys")
        profile.keyboard.isEnabled = true
        profile.keyboard.testText = "\n\t"
        profile.keyboard.allowReturnAndTab = false
        XCTAssertTrue(profile.validationIssues.contains { $0.contains("no typeable characters") })
        profile.keyboard.allowReturnAndTab = true
        XCTAssertTrue(profile.isValid)
    }

    func testClampingKeepsValuesInRange() {
        var profile = AutomationProfile(name: " Clamp ")
        profile.mouse.movementDuration = -3
        profile.mouse.interval = .infinity
        profile.mouse.edgeInset = 10_000
        profile.keyboard.interval = 0
        profile.schedule.sessionDuration = 1
        profile.schedule.pauseBetweenSessions = -1
        profile.schedule.sessionCount = 1_000
        let clamped = profile.clamped()
        XCTAssertEqual(clamped.name, "Clamp")
        XCTAssertEqual(clamped.mouse.movementDuration, MouseSettings.movementDurationRange.lowerBound)
        XCTAssertEqual(clamped.mouse.interval, MouseSettings.intervalRange.lowerBound)
        XCTAssertEqual(clamped.mouse.edgeInset, MouseSettings.edgeInsetRange.upperBound)
        XCTAssertEqual(clamped.keyboard.interval, KeyboardSettings.intervalRange.lowerBound)
        XCTAssertEqual(clamped.schedule.sessionDuration, ScheduleSettings.sessionDurationRange.lowerBound)
        XCTAssertEqual(clamped.schedule.pauseBetweenSessions, 0)
        XCTAssertEqual(clamped.schedule.sessionCount, ScheduleSettings.sessionCountRange.upperBound)
    }

    func testProfileCodableRoundTrip() throws {
        var profile = AutomationProfile.defaultProfiles(now: Date(timeIntervalSince1970: 1_700_000_000))[1]
        profile.preferredTarget = TargetDescriptor(bundleIdentifier: "com.apple.TextEdit", name: "TextEdit")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(AutomationProfile.self, from: encoder.encode(profile))
        XCTAssertEqual(decoded, profile)
    }

    func testPlannedTotalDuration() {
        let schedule = ScheduleSettings(sessionDuration: 60, pauseBetweenSessions: 10, sessionCount: 3)
        XCTAssertEqual(schedule.plannedTotalDuration, 200)
    }

    func testPhaseLabels() {
        XCTAssertEqual(EnginePhase.idle.statusLabel, "Idle")
        XCTAssertEqual(EnginePhase.running.statusLabel, "Running")
        XCTAssertEqual(EnginePhase.betweenSessions.statusLabel, "Running")
        XCTAssertEqual(EnginePhase.paused(.user).statusLabel, "Paused")
        XCTAssertEqual(EnginePhase.paused(.targetInactive).statusLabel, "Paused")
        XCTAssertTrue(EnginePhase.paused(.user).isPaused)
        XCTAssertFalse(EnginePhase.idle.isActive)
    }

    func testEndReasonInterruptionClassification() {
        XCTAssertFalse(EndReason.completed.isInterruption)
        XCTAssertFalse(EndReason.userStopped.isInterruption)
        for reason in [EndReason.emergencyStop, .targetLost, .targetTerminated, .permissionDenied,
                       .appTerminated, .error, .crashRecovered] {
            XCTAssertTrue(reason.isInterruption, "\(reason)")
        }
    }

    func testSafetyPolicyFromSettingsIsClamped() {
        XCTAssertEqual(AppSettings(focusLossGracePeriod: -5).safetyPolicy.focusLossGracePeriod, 0)
        XCTAssertEqual(AppSettings(focusLossGracePeriod: 500).safetyPolicy.focusLossGracePeriod, 60)
    }

    func testFormatting() {
        XCTAssertEqual(Formatting.clock(45), "0:45")
        XCTAssertEqual(Formatting.clock(723), "12:03")
        XCTAssertEqual(Formatting.clock(3723), "1:02:03")
        XCTAssertEqual(Formatting.shortDuration(30), "30 s")
        XCTAssertEqual(Formatting.shortDuration(120), "2 min")
        XCTAssertEqual(Formatting.shortDuration(5400), "1 h 30 min")
        XCTAssertEqual(Formatting.count(1_234_567), "1,234,567")
        XCTAssertEqual(Formatting.count(12), "12")
    }

    func testHistoryFilter() {
        let base = SessionRecord(profileID: nil, profileName: "P", targetName: "T", targetBundleIdentifier: nil,
                                 startedAt: Date())
        var completed = base; completed.endReason = .completed
        var stopped = base; stopped.endReason = .userStopped
        var lost = base; lost.endReason = .targetLost
        let all = [completed, stopped, lost]
        XCTAssertEqual(HistoryFilter.all.apply(to: all).count, 3)
        XCTAssertEqual(HistoryFilter.completed.apply(to: all).count, 1)
        XCTAssertEqual(HistoryFilter.interrupted.apply(to: all).map(\.endReason), [.targetLost])
    }

    func testTargetMatcher() {
        let apps = [testTarget, TargetApplication(processIdentifier: 1, bundleIdentifier: "com.other", name: "Other")]
        XCTAssertEqual(TargetMatcher.match(TargetDescriptor(bundleIdentifier: "com.other", name: "x"), in: apps)?
            .processIdentifier, 1)
        XCTAssertNil(TargetMatcher.match(TargetDescriptor(bundleIdentifier: "com.none", name: "x"), in: apps))
        XCTAssertNil(TargetMatcher.match(nil, in: apps))
    }
}

final class KeystrokePlannerTests: XCTestCase {
    func testFiltersControlCharactersAndLoops() {
        var planner = KeystrokePlanner(text: "a\nb\tc\u{07}", allowReturnAndTab: false)
        XCTAssertEqual(planner.keystrokes, [.text("a"), .text("b"), .text("c")])
        XCTAssertEqual((0..<5).compactMap { _ in planner.next() },
                       [.text("a"), .text("b"), .text("c"), .text("a"), .text("b")])
    }

    func testReturnAndTabWhenAllowed() {
        let planner = KeystrokePlanner(text: "a\nb\t", allowReturnAndTab: true)
        XCTAssertEqual(planner.keystrokes, [.text("a"), .returnKey, .text("b"), .tab])
    }

    func testUnicodeAndRewind() {
        var planner = KeystrokePlanner(text: "é👍🏽", allowReturnAndTab: false)
        XCTAssertEqual(planner.keystrokes.count, 2)
        XCTAssertEqual(planner.next(), .text("é"))
        planner.rewind()
        XCTAssertEqual(planner.next(), .text("é"))
        XCTAssertEqual(planner.next(), .text("👍🏽"))
    }

    func testEmptyPlanner() {
        var planner = KeystrokePlanner(text: "", allowReturnAndTab: true)
        XCTAssertTrue(planner.isEmpty)
        XCTAssertNil(planner.next())
    }
}

final class KeyboardFocusPolicyTests: XCTestCase {
    func testDecisions() {
        XCTAssertEqual(KeyboardFocusPolicy.decide(.textInput(role: "AXTextField"), requireTextInput: true), .deliver)
        XCTAssertEqual(KeyboardFocusPolicy.decide(.nonTextElement(role: "AXButton"), requireTextInput: false), .deliver)
        let withheld: [FocusAssessment] = [.secureField, .secureInputActive, .otherApplication, .noFocusedElement,
                                           .unavailable("x"), .nonTextElement(role: "AXButton")]
        for focus in withheld {
            guard case .withhold = KeyboardFocusPolicy.decide(focus, requireTextInput: true) else {
                return XCTFail("\(focus) should be withheld")
            }
        }
        // Password fields are never typed into, even when text-input focus is not required.
        guard case .withhold = KeyboardFocusPolicy.decide(.secureField, requireTextInput: false) else {
            return XCTFail("secure field must be withheld")
        }
    }
}
