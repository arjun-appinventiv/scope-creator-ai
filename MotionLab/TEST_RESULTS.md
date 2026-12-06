# MotionLab test results

Run: `swift test` in the Swift 6.0.3 Linux toolchain (`swift:6.0-noble`), Swift 6 language mode,
strict concurrency checking. 2026-12-06.

**Result: 69 tests, 0 failures.** The suite was also run 5 times in a row to check for flakiness: 5/5 green.

## Scope

| Layer | Verified here | How |
|---|---|---|
| `MotionLabCore` (models, SQLite persistence, automation engine, scheduler, safety policy, view models) | Yes | Compiled in Swift 6 mode and unit-tested (below) |
| `MotionLabMac` (Core Graphics posting, Accessibility focus checks, hotkey, login item) | Syntax only | `swiftc -parse`; needs a Mac to type-check and run |
| `MotionLab` app (SwiftUI views, app delegate) | Syntax only | `swiftc -parse`; needs a Mac to type-check and run |

The macOS-specific layers depend on AppKit, SwiftUI, ApplicationServices and Carbon, which do not
exist on Linux. Run `swift test` and `scripts/build-app.sh` on a Mac to complete verification (see README,
"Verifying on a Mac").

## Bugs found and fixed by the tests

1. **Stale emergency stop could cancel the next run.** The asynchronous half of an emergency stop could
   arrive after a new run had started and stop it. Fixed with a per-run generation on the kill switch
   (`testEngineCanRestartAfterStop`, `KillSwitchTests`).
2. **Profile timestamps lost precision in the JSON round trip**, so a saved profile never compared equal
   to the reloaded copy (the editor would always show "Unsaved changes"). Fixed by storing whole
   milliseconds (`testProfileCRUD`).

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
