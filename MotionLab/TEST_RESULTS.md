# MotionLab test results

Framework: Swift Testing (`import Testing`). The suite was ported from XCTest because XCTest ships only
with full Xcode; Swift Testing also ships with the Command Line Tools and the Linux toolchain.

| Platform | Toolchain | Result |
|---|---|---|
| macOS 26.3.1, Apple silicon | Swift 6.1.2 (Command Line Tools) | **120 tests passed** (`swift build`: 0 warnings) |
| Linux (Ubuntu 24.04) | Swift 6.0.3 | **120 tests passed** (3 consecutive runs green) |

120 = the original 69 (unchanged) + 29 for the Diagnostics Lab + 22 for diagnostics analytics.

Swift 6 language mode with strict concurrency checking on both. 2026-12-06.

## Scope

| Layer | Verified here | How |
|---|---|---|
| `MotionLabCore` (models, SQLite persistence, automation engine, scheduler, safety policy, view models) | Yes | Compiled in Swift 6 mode and unit-tested (below) |
| `MotionLabMac` (Core Graphics posting, Accessibility focus checks, hotkey, login item) | Compiles on macOS | `swift build`, no errors or warnings |
| `MotionLab` app (SwiftUI views, app delegate) | Builds, signs, launches | `scripts/build-app.sh`; launched, database created and seeded, quit cleanly |
| Diagnostics Lab (Test Window, Lab screen, charts) | Builds with no warnings; schema migration verified | Relaunched against the existing version 1 database: migrated to version 2, the three `diag_` tables created, both profiles kept, quit cleanly |
| Diagnostics analytics (schema v3, Lab screen) | Builds with no warnings; migration verified on a real database | Backed up, then launched against the user's version 2 database: migrated to version 3, `diag_session_events` created, 2 profiles, 4 automation sessions and 1 diagnostics session kept, old rows read with empty `dispatched_at` |

Not yet checked by hand: generating events in a real target app or the Test Window (needs Accessibility
permission granted interactively). See the README checklist, "Verifying on a Mac".

## Bugs found and fixed by the tests

1. **Stale emergency stop could cancel the next run.** The asynchronous half of an emergency stop could
   arrive after a new run had started and stop it. Fixed with a per-run generation on the kill switch
   (`testEngineCanRestartAfterStop`, `KillSwitchTests`).
2. **Profile timestamps lost precision in the JSON round trip**, so a saved profile never compared equal
   to the reloaded copy (the editor would always show "Unsaved changes"). Fixed by storing whole
   milliseconds (`testProfileCRUD`).

3. **The model learned about a newly started run only from the update stream**, so for a moment after
   Start it still looked idle and the other mode (automation or diagnostics) could have been started too.
   Both models now take the engine's state directly when start returns
   (`automationAndDiagnosticsAreMutuallyExclusive`, `fullSessionThroughTheModel`).

4. **macOS-only compile errors** (CGRect geometry needs `import CoreGraphics` on macOS; a main-actor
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

Diagnostics Lab (Swift Testing names):

```
passed  Diagnostics models / tagRoundTrip(sequence:)  [4 arguments]
passed  Diagnostics models / foreignTagsAreNotDecoded
passed  Diagnostics models / planValidationAndClamping
passed  Diagnostics models / eventTimestampsHaveMilliseconds
passed  Diagnostics aggregator / matchesByTagAndMeasuresLatency
passed  Diagnostics aggregator / rejectedFailedDuplicatesAndIndependentInput
passed  Diagnostics aggregator / untaggedEventsAreMatchedInOrderOnlyWithoutTags
passed  Diagnostics aggregator / recentUnmatchedEventsAreInFlightWhileLive
passed  Diagnostics aggregator / perKindStatsAndTimeline
passed  Diagnostics aggregator / emptyReport
passed  Diagnostics repository / logsAreStoredSeparatelyAndCompared
passed  Diagnostics repository / recoveryAndPlanPersistence
passed  Diagnostics repository / migrationKeepsExistingData
passed  Diagnostics engine / generatesEveryKindAndEveryEventIsDelivered
passed  Diagnostics engine / droppedEventsAreReportedMissing
passed  Diagnostics engine / failingSinkIsRecordedAsFailed
passed  Diagnostics engine / obstructedEventsAreRejectedNotFailed
passed  Diagnostics engine / inactiveWindowRejectsEventsThenEnds
passed  Diagnostics engine / closedWindowEndsTheSession
passed  Diagnostics engine / emergencyStopHaltsImmediately
passed  Diagnostics engine / userStopEndsEarly
passed  Diagnostics engine / refusesOverlapsInvalidPlansAndMissingPermission
passed  Diagnostics engine / inactiveWindowIsActivatedBeforeStarting
passed  Diagnostics model / fullSessionThroughTheModel
passed  Diagnostics model / eventsOutsideASessionAreShownButNotStored
passed  Diagnostics model / automationAndDiagnosticsAreMutuallyExclusive
passed  Diagnostics model / globalEmergencyStopStopsDiagnostics
passed  Diagnostics model / shutdownRecordsTheSessionAsInterrupted
passed  Diagnostics model / crashedSessionsAreRecoveredAtLaunch
```

Diagnostics analytics (Swift Testing names):

```
passed  Diagnostics schema v3 / upgradeFromVersion2KeepsEverything
passed  Diagnostics schema v3 / newColumnsAndSessionEventsRoundTrip
passed  Diagnostics analytics / diagnosticTimeIsMonotonicAndFine
passed  Diagnostics analytics / latencyIsSplitIntoDispatchAndDelivery
passed  Diagnostics analytics / recentLatencyCoversOnlyTheLastSamples
passed  Diagnostics analytics / perKindStatsAreClassifiedSeparately
passed  Diagnostics analytics / missingRejectedDuplicatedAndReasons
passed  Diagnostics analytics / sessionEventsAreCounted
passed  Diagnostics analytics / latencyStats
passed  Diagnostics live metrics / rateTrackerUsesASlidingWindow
passed  Diagnostics live metrics / rateTrackerNeverReportsNegativeRates
passed  Diagnostics live metrics / monitorEntriesDescribeEachEvent
passed  Diagnostics engine analytics / everyGeneratedEventHasTimestampsAndOutcome
passed  Diagnostics engine analytics / focusLossAndRecoveryAreRecorded
passed  Diagnostics engine analytics / permissionLostMidSessionEndsIt
passed  Diagnostics engine analytics / closedWindowIsRecordedAsASessionEvent
passed  Diagnostics engine analytics / emergencyStopStillWorks
passed  Diagnostics model analytics / liveFeedAndRates
passed  Diagnostics model analytics / sampledRatesFollowTheCounters
passed  Diagnostics model analytics / comparingHistoricalSessions
passed  Diagnostics model analytics / singleSelectionDrivesTheDetailReport
passed  Diagnostics model analytics / existingProfilesAndHistorySurviveDiagnostics
```
