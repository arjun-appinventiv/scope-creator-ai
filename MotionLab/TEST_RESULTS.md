# MotionLab test results

Framework: Swift Testing (`import Testing`). The suite was ported from XCTest because XCTest ships only
with full Xcode; Swift Testing also ships with the Command Line Tools and the Linux toolchain.

| Platform | Toolchain | Result |
|---|---|---|
| macOS 26.3.1, Apple silicon | Swift 6.1.2 (Command Line Tools) | **69 tests passed** |
| Linux (Ubuntu 24.04) | Swift 6.0.3 | **69 tests passed** (5 consecutive runs green) |

Swift 6 language mode with strict concurrency checking on both. 2026-12-06.

## Scope

| Layer | Verified here | How |
|---|---|---|
| `MotionLabCore` (models, SQLite persistence, automation engine, scheduler, safety policy, view models) | Yes | Compiled in Swift 6 mode and unit-tested (below) |
| `MotionLabMac` (Core Graphics posting, Accessibility focus checks, hotkey, login item) | Compiles on macOS | `swift build`, no errors or warnings |
| `MotionLab` app (SwiftUI views, app delegate) | Builds, signs, launches | `scripts/build-app.sh`; launched, database created and seeded, quit cleanly |

Not yet checked by hand: generating events in a real target app (needs Accessibility permission granted
interactively). See the README checklist, "Verifying on a Mac".

## Bugs found and fixed by the tests

1. **Stale emergency stop could cancel the next run.** The asynchronous half of an emergency stop could
   arrive after a new run had started and stop it. Fixed with a per-run generation on the kill switch
   (`testEngineCanRestartAfterStop`, `KillSwitchTests`).
2. **Profile timestamps lost precision in the JSON round trip**, so a saved profile never compared equal
   to the reloaded copy (the editor would always show "Unsaved changes"). Fixed by storing whole
   milliseconds (`testProfileCRUD`).

3. **macOS-only compile errors** (CGRect geometry needs `import CoreGraphics` on macOS; a main-actor
   isolation error in the hotkey monitor) and a `build-app.sh` failure under macOS's bash 3.2.

## Individual results

```
passed  AppModelTests.testBootstrapSeedsProfilesAndSelectsOne
passed  AppModelTests.testCrashRecoveryOnBootstrap
passed  AppModelTests.testDashboardMetricsAddLiveSessionToTotals
passed  AppModelTests.testFullRunUpdatesDashboardAndHistory
passed  AppModelTests.testPreferredTargetIsAdoptedWhenProfileIsLoaded
passed  AppModelTests.testProfileEditorModel
passed  AppModelTests.testProfileManagement
passed  AppModelTests.testSelectedProfileAndSettingsPersistAcrossModels
passed  AppModelTests.testShutdownRecordsInterruptedSessionAndStopsEvents
passed  AppModelTests.testStartIsBlockedUntilConsentPermissionAndTarget
passed  AutomationEngineTests.testCannotStartOverlappingRuns
passed  AutomationEngineTests.testCompletesSessionAndKeepsPointerInsideWindow
passed  AutomationEngineTests.testEmergencyStopHaltsEventsImmediately
passed  AutomationEngineTests.testEngineCanRestartAfterStop
passed  AutomationEngineTests.testFocusLossSuspendsEventsThenEndsAfterGrace
passed  AutomationEngineTests.testFocusReturningWithinGraceContinuesSession
passed  AutomationEngineTests.testGuardedSinkRefusesAfterKillSwitch
passed  AutomationEngineTests.testKeystrokesGoToTargetProcessOnly
passed  AutomationEngineTests.testNoWindowMeansNoPointerEvents
passed  AutomationEngineTests.testPasswordFieldNeverReceivesKeystrokes
passed  AutomationEngineTests.testPauseSuspendsEventsAndResumeContinues
passed  AutomationEngineTests.testPermissionRevokedMidSessionStops
passed  AutomationEngineTests.testRunsConfiguredNumberOfSessionsWithPauses
passed  AutomationEngineTests.testSecureInputAndForeignFocusAreWithheld
passed  AutomationEngineTests.testSnapshotsArePublished
passed  AutomationEngineTests.testStartActivatesBackgroundTarget
passed  AutomationEngineTests.testStartPreconditions
passed  AutomationEngineTests.testStopDuringPauseBetweenSessions
passed  AutomationEngineTests.testStrictModeEndsSessionOnFirstFocusLoss
passed  AutomationEngineTests.testTargetTerminationStopsImmediately
passed  AutomationEngineTests.testTargetThatNeverActivatesIsRejected
passed  KeyboardFocusPolicyTests.testDecisions
passed  KeystrokePlannerTests.testEmptyPlanner
passed  KeystrokePlannerTests.testFiltersControlCharactersAndLoops
passed  KeystrokePlannerTests.testReturnAndTabWhenAllowed
passed  KeystrokePlannerTests.testUnicodeAndRewind
passed  KillSwitchTests.testGenerationAdvancesOnReset
passed  ModelTests.testClampingKeepsValuesInRange
passed  ModelTests.testDefaultProfilesAreValid
passed  ModelTests.testEndReasonInterruptionClassification
passed  ModelTests.testFormatting
passed  ModelTests.testHistoryFilter
passed  ModelTests.testPhaseLabels
passed  ModelTests.testPlannedTotalDuration
passed  ModelTests.testProfileCodableRoundTrip
passed  ModelTests.testSafetyPolicyFromSettingsIsClamped
passed  ModelTests.testTargetMatcher
passed  ModelTests.testValidationRejectsEmptyNameAndNoActions
passed  ModelTests.testValidationRejectsUntypeableKeyboardText
passed  MotionPathGeneratorTests.testCurvedPathDeviatesFromStraightLineAndStaysInBounds
passed  MotionPathGeneratorTests.testDeterministicForSameSeed
passed  MotionPathGeneratorTests.testEndOutsideBoundsIsClamped
passed  MotionPathGeneratorTests.testMinimumTwoSteps
passed  MotionPathGeneratorTests.testMovementBoundsFallsBackWhenInsetTooLarge
passed  MotionPathGeneratorTests.testRandomPointInsideRect
passed  MotionPathGeneratorTests.testStepCountAndEndpoint
passed  MotionPathGeneratorTests.testStraightPathIsCollinearAndMonotonic
passed  PersistenceTests.testBadSQLThrows
passed  PersistenceTests.testCrashRecoveryClosesOpenSessions
passed  PersistenceTests.testDeleteCascadesToLog
passed  PersistenceTests.testFinishedSessionIsNotOverwritten
passed  PersistenceTests.testHistoryAndProfilesPersistAcrossReopen
passed  PersistenceTests.testMigrationIsIdempotent
passed  PersistenceTests.testProfileCRUD
passed  PersistenceTests.testSaveClampsValues
passed  PersistenceTests.testSessionLifecycleAndSummary
passed  PersistenceTests.testSettingsRoundTrip
passed  PersistenceTests.testTransactionRollsBack
passed  TargetSafetyListTests.testSensitiveAppsAreRefused
```
