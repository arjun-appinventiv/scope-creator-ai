# CLAUDE.md

Guidance for Claude Code sessions working in this repository. Read it fully before changing anything.

## 1. What is in this repository

| Path | What it is |
|---|---|
| `MotionLab/` | **The main project.** A native macOS app (Swift 6, SwiftUI, Core Graphics, Accessibility API, SQLite, no third-party dependencies). All recent work is here. |
| everything else at the root (`src/`, `package.json`, `vite.config.ts`, ...) | An unrelated Vite/React/Tailwind starter that was in the repository first. MotionLab does not use it. Do not modify or delete it unless asked. |

Detailed user documentation: `MotionLab/README.md`. Test record: `MotionLab/TEST_RESULTS.md`.

MotionLab has two parts:

- **Automation**: generates synthetic pointer movement and keystrokes inside **one test application the user
  explicitly selects** (no clicks or scrolling there, by design).
- **Diagnostics Lab**: generates tagged moves, clicks, scrolls and keystrokes **only into MotionLab's own Test
  Window**, records what was generated and what the window received in separate SQLite logs, and reports
  delivery rate, missing / rejected / failed / duplicate events, mean and P95 latency (end to end, dispatch,
  delivery), per-type classification, live rates, focus and permission events, and multi-session comparison.

## 2. Non-negotiable rules

These were agreed with the owner. Keep them in every change.

1. **No simulated employee activity.** Never build, extend or tune anything whose purpose is to make a person
   look active to monitoring, time-tracking or productivity software (for example WebWork "activity level").
   Do not add clicks, scrolling or typing into third-party apps to the Automation Engine, and do not use any
   third-party activity score as a target. If a request has that purpose, decline it, whatever it is called.
2. **Diagnostics stay inside MotionLab's Test Window.** Pointer events are posted only after `CGWindowList`
   confirms the Test Window is frontmost at that point; keystrokes go to MotionLab's own process
   (`postToPid(getpid())`). Never widen this.
3. **Preserve the Automation Engine's behaviour** unless the owner asks for a specific, legitimate change.
4. **Keep the global emergency STOP working**: the STOP button (window, banner, floating panel, menu bar),
   ⌘. in the app, ⌃⌥⌘. globally. It must stop automation *and* diagnostics. `KillSwitch` is checked
   synchronously before every event; keep it that way.
5. **SQLite migrations are additive only** (`ALTER TABLE ... ADD COLUMN`, `CREATE TABLE IF NOT EXISTS`, new
   indexes). Never drop, rename or rewrite existing tables or columns. Existing profiles and session history
   must survive every upgrade. Add a migration test for every new schema version.
6. **No export functionality** in the Diagnostics Lab (owner's instruction).
7. **Sensitive apps stay refused** (`TargetSafetyList`: password managers, Keychain Access, System Settings,
   loginwindow, SecurityAgent). Never type into secure text fields or while Secure Event Input is on.
8. **Every synthetic event stays tagged**: automation uses `SyntheticEventMarker.userData` ("MOTNLAB"),
   diagnostics uses `DiagnosticTag` (`"MLDG" << 32 | sequence`) in `kCGEventSourceUserData`.
9. Add tests for every change, run the **full** suite (Linux and macOS when a Mac is available) and fix
   regressions before calling work complete.

## 3. Requirements

| Need | Version | Notes |
|---|---|---|
| macOS | 14 Sonoma or later | The app's deployment target |
| Swift toolchain | Swift 6 (Swift 6.0.3+; tested with 6.1.2 on macOS) | Xcode 16+, **or just the Command Line Tools**: `xcode-select --install` |
| Xcode (optional) | 16+ | Only for the XcodeGen project or Product > Archive |
| XcodeGen (optional) | any | `brew install xcodegen`, only for the `.xcodeproj` |
| Docker (optional) | any | To run the test suite on Linux (`scripts/test-linux.sh`) |

No package manager, no API keys, no secrets, no network access needed at runtime.

## 4. Install from scratch on a Mac

Run each step from Terminal. Use a fresh folder if an older copy with uncommitted changes exists.

```bash
xcode-select --install
```

```bash
git clone https://github.com/arjun-appinventiv/scope-creator-ai.git ~/motionlab-repo
```

```bash
cd ~/motionlab-repo && git checkout claude/elegant-feynman-nkepto
```

(Once the work is merged to `main`, skip the checkout.)

```bash
cd ~/motionlab-repo/MotionLab && swift build
```

```bash
cd ~/motionlab-repo/MotionLab && swift test
```

Expected: `Test run with 120 tests passed` (the count grows as tests are added; it must never shrink).

```bash
cd ~/motionlab-repo/MotionLab && ./scripts/build-app.sh
```

Expected last lines: `valid on disk`, `satisfies its Designated Requirement`, `Done: build/MotionLab.app`.

Install it so it appears in Launchpad, Spotlight and Finder > Applications (quit any running MotionLab first):

```bash
osascript -e 'tell application id "dev.motionlab.MotionLab" to quit'
```

```bash
rm -rf /Applications/MotionLab.app && cp -R ~/motionlab-repo/MotionLab/build/MotionLab.app /Applications/
```

```bash
open /Applications/MotionLab.app
```

### First run

1. Accept the authorised-use notice.
2. Grant Accessibility (see section 5).
3. Automation: open a test app you own (TextEdit with a new document is the reference), pick it and the
   *Gentle Curves* profile, press Start.
4. Diagnostics Lab: press Start Session; the Test Window opens and must stay frontmost.

## 5. Accessibility permission (the most common problem)

MotionLab needs *System Settings > Privacy & Security > Accessibility*. The local build is signed **ad hoc**
(`SIGN_IDENTITY=-`), so macOS identifies it by its code hash (cdhash). **Every rebuild is a new app to macOS
and needs the permission granted again**, and the grant is also tied to the app's location
(`build/` and `/Applications/` are different entries).

Steps after every rebuild or reinstall:

1. Quit MotionLab.
2. System Settings > Privacy & Security > Accessibility: select every MotionLab entry and remove it with "−".
3. Click "+", choose `/Applications/MotionLab.app` (or `build/MotionLab.app` if you run it from there), turn it on.
4. Open MotionLab. It polls the permission every second and the callout disappears on its own.

Shortcut: the **Reset and Grant Again** button (Settings, and the permission callout on Dashboard /
Automation / Diagnostics Lab) runs `tccutil reset Accessibility dev.motionlab.MotionLab` and re-requests.
The same from Terminal:

```bash
tccutil reset Accessibility dev.motionlab.MotionLab
```

If MotionLab does not appear in the list at all after "Request Permission", add it manually with "+".
When running from Xcode or `swift run`, the entry is Xcode or Terminal instead of MotionLab.

A Developer ID signature (`SIGN_IDENTITY="Developer ID Application: ..."`) makes the grant survive rebuilds.

## 6. Data, files and configuration

| Item | Location |
|---|---|
| Database | `~/Library/Application Support/MotionLab/motionlab.sqlite` (WAL mode, plus `-wal` and `-shm` files) |
| Settings, profiles, diagnostics plan | In that database (`settings`, `profiles` tables) |
| Bundle identifier | `dev.motionlab.MotionLab` (`project.yml`, `Packaging/Info.plist`) |
| Entitlements | `Packaging/MotionLab.entitlements` (App Sandbox **off**: posting events to other apps needs it) |
| Built app | `MotionLab/build/MotionLab.app` (git-ignored) |
| SwiftPM build output | `MotionLab/.build/` (macOS), `MotionLab/.build-linux/` (Docker); both git-ignored |

Rebuilding never touches the database. To move data to another Mac, quit MotionLab and copy
`motionlab.sqlite` (after quitting, the `-wal` file is checkpointed; copy all three files if unsure).

**Always back up before anything that may migrate or alter the database:**

```bash
sqlite3 "$HOME/Library/Application Support/MotionLab/motionlab.sqlite" ".backup '$HOME/Library/Application Support/MotionLab/motionlab-backup.sqlite'"
```

### Schema versions (`PRAGMA user_version`, `Sources/MotionLabCore/Persistence/Migrations.swift`)

| Version | Adds |
|---|---|
| 1 | `profiles`, `sessions`, `session_log`, `settings` |
| 2 | `diag_sessions`, `diag_generated`, `diag_received` |
| 3 | `diag_generated.dispatched_at`, `diag_generated.reason`, `diag_session_events` |

Migrations run at launch inside one transaction. To add version N: bump `Migrations.currentVersion`, add
step N to `Migrations.steps` (additive SQL only), update the `currentVersion` assertion in
`DiagnosticsTests.migrationKeepsExistingData`, and add an upgrade test modelled on
`DiagnosticsSchemaTests.upgradeFromVersion2KeepsEverything` (build the old schema from `steps[1...N-1]`,
`setUserVersion(N-1)`, insert data, reopen, assert everything survived).

## 7. Testing

### macOS (authoritative; also builds the macOS adapters and the SwiftUI app)

```bash
cd MotionLab && swift build 2>&1 | grep -c "warning:"
```

Must print `0`. Then:

```bash
cd MotionLab && swift test
```

### Linux (Docker; only `MotionLabCore` and its tests compile there)

```bash
cd MotionLab && ./scripts/test-linux.sh
```

The script builds `motionlab-swift-test:6.0` (`swift:6.0-noble` + `libsqlite3-dev`) on first use and runs
`swift test --build-path /src/.build-linux`. `--rebuild` rebuilds the image. If Docker is not running in
a cloud container, start the daemon first (`dockerd > /tmp/dockerd.log 2>&1 &`, then wait for
`docker info` to succeed).

Linux cannot compile `MotionLabMac` or the `MotionLab` app target (AppKit, SwiftUI, Core Graphics). A green
Linux run does **not** prove the UI compiles; always confirm with `swift build` on macOS.

### Test layout (`MotionLab/Tests/MotionLabCoreTests/`, Swift Testing: `@Suite`, `@Test`, `#expect`)

| File | Covers |
|---|---|
| `TestDoubles.swift` | `FakeEnvironment`, `RecordingSink`, `FastClock(factor:)` (runs sessions 20x faster), `eventually(timeout:)` |
| `ModelTests`, `PersistenceTests`, `MotionPathGeneratorTests`, `AutomationEngineTests`, `AppModelTests` | Automation, profiles, history, safety policy (the original 69 tests) |
| `DiagnosticsTests.swift` | `FakeTestWindow`, `LoopbackSink` (drop/fail/obstruct every n-th event, strip tags); tag format, aggregator, repository, engine, view model |
| `DiagnosticsAnalyticsTests.swift` | Schema v3 upgrade, `DiagnosticTime`, dispatch/delivery latency, per-type P95, reasons, focus/permission session events, live rates, event monitor, comparison |

Suites that drive real engines are `.serialized`. Timing-based tests use `FastClock` and `eventually`;
run the suite three times in a row after touching engine timing to catch flakiness.

## 8. Architecture quick reference

```
MotionLab/Sources/
  CSQLite/          SQLite module map (Linux only)
  MotionLabCore/    platform-independent; everything here is unit-tested
    Models/         AutomationProfile, SessionRecord, EngineSnapshot, AppSettings, DiagnosticsModels
    Persistence/    SQLiteDatabase, Migrations, Repositories (profiles, history, settings), DiagnosticsRepository
    Automation/     AutomationEngine + DiagnosticsEngine (actors), MotionPathGenerator, KeystrokePlanner, KillSwitch, protocols
    Services/       Formatting, TargetMatcher, HistoryFilter, TargetSafetyList, DiagnosticsAggregator, DiagnosticsLiveMetrics
    ViewModels/     AppModel (root, @MainActor @Observable), ProfileEditorModel, DiagnosticsModel
  MotionLabMac/     macOS adapters: MacTargetEnvironment, MacEventSink, DiagnosticsMac, SystemServices
  MotionLab/        @main app, AppDelegate, Views (Dashboard, Automation, Profiles, History, DiagnosticsLab, TestWindow, Settings)
```

Key points:

- Engines see the outside world only through protocols (`TargetEnvironment`, `EventSink`, `AutomationClock`,
  `DiagnosticTargetProbe`, `DiagnosticEventSink`, `DiagnosticsRecorder`), so tests inject fakes.
- Engines publish snapshots on an `AsyncStream`; models apply them on the main actor. After `start` returns,
  models also apply `engine.currentSnapshot` immediately (prevents automation and diagnostics both starting).
- Automation and diagnostics are mutually exclusive (`AppModel.startBlocker`).
- Diagnostics timestamps use `DiagnosticTime.now()` (wall-clock anchor + monotonic `systemUptime`), never
  `Date()`, for generated, dispatched and received times, so intervals are exact.
- The generated-event and received-event logs are separate tables, joined only at report time
  (`DiagnosticsAggregator.report`). Matching: by tag; if no tags arrived at all, in order per type within 1 s.
- `DiagnosticsModel.historySelection` (multi-select) drives comparison when 2+ sessions are selected;
  a single selection drives `selectedSessionID` and the detail report.
- Swift 6 strict concurrency is on. Do not add `@unchecked Sendable` or `nonisolated(unsafe)` to production
  code to silence errors; fix the isolation.

## 9. Diagnosing problems

Start with what the app tells you: Start buttons are disabled with a reason (hover), the permission callout
explains itself, every automation session has a log in Activity History, and every diagnostics session
records outcome, reasons and focus/permission events.

| Symptom | Likely cause | Fix / check |
|---|---|---|
| Start does nothing / is disabled | Notice not accepted, no Accessibility, no target, invalid profile, or the other mode is running | Hover Start for the reason. Check the permission callout. |
| "Accessibility not granted" although it is on | Stale grant from an earlier build (cdhash changed) or a different path | Section 5: remove all MotionLab entries, re-add the copy you are running. `Reset and Grant Again`. |
| MotionLab missing from the Accessibility list | Ad-hoc build not registered yet | Add it manually with "+". |
| Pointer does not move in the target | Target has no visible window, or it is not frontmost | The session log says so. Bring the target to the front; check grace period in Settings. |
| Session ends after a few seconds as *Target lost focus* | Another app took focus longer than the grace period | Keep the target frontmost; raise the grace period (Settings, default 10 s). |
| No keystrokes | No text field focused, *Only type into text fields* on, password field, Secure Input on | The log lists every withheld keystroke and why. |
| Diagnostics: everything *rejected: Window covered* | Another window overlaps the Test Window at the event point | Move other windows away; keep the Test Window frontmost. |
| Diagnostics session ends as *Test Window inactive* | Test Window not frontmost for 5 s | Do not click other apps during a session. |
| Diagnostics session ends as *Permission denied* | Accessibility revoked mid-session (or stale after rebuild) | Section 5. The *Focus and permission events* card shows when it happened. |
| Delivery rate below 100% with *missing* events | Events posted but never received (system load, window moved) | Check the Event monitor and per-type tiles; compare with earlier sessions. |
| Dashboard / Diagnostics Lab looks old after an update | You are running an older copy | `pgrep -lf MotionLab.app` shows the path; quit it and open the new build. |
| App will not open: "damaged" or "unidentified developer" | Gatekeeper on an ad-hoc build copied from elsewhere | Right-click > Open once, or build locally with `scripts/build-app.sh`. |
| `swift build`: "no such module SQLite3" or toolchain errors | Command Line Tools missing or outdated | `xcode-select --install`; `swift --version` must report 6.x. |
| `build-app.sh` fails at codesign | Keychain or identity issue | Use the default ad-hoc identity (`SIGN_IDENTITY=-`) for local builds. |
| Database errors at launch | Corrupt or newer-than-app database | Restore the backup; never edit `user_version` by hand. |
| Tests flaky on a loaded machine | Timing tests with `FastClock` | Rerun; if it repeats, raise the `eventually` timeout in that test, never delete the assertion. |

### Useful commands (macOS)

Which MotionLab is running, and from where:

```bash
pgrep -lf MotionLab.app
```

Is the installed app the latest build (identical checksums = yes):

```bash
md5 -q /Applications/MotionLab.app/Contents/MacOS/MotionLab ~/motionlab-repo/MotionLab/build/MotionLab.app/Contents/MacOS/MotionLab
```

Signature and designated requirement:

```bash
codesign -dv --verbose=2 /Applications/MotionLab.app
```

Database health (read-only):

```bash
sqlite3 -readonly "$HOME/Library/Application Support/MotionLab/motionlab.sqlite" "PRAGMA user_version; PRAGMA integrity_check; SELECT COUNT(*) FROM profiles; SELECT COUNT(*) FROM sessions; SELECT COUNT(*) FROM diag_sessions;"
```

Last diagnostics sessions with outcome:

```bash
sqlite3 -readonly -header -column "$HOME/Library/Application Support/MotionLab/motionlab.sqlite" "SELECT datetime(started_at,'unixepoch','localtime') AS started, outcome, error_message FROM diag_sessions ORDER BY started_at DESC LIMIT 10;"
```

Why events were rejected or failed in the latest diagnostics session:

```bash
sqlite3 -readonly -header -column "$HOME/Library/Application Support/MotionLab/motionlab.sqlite" "SELECT status, reason, COUNT(*) AS n FROM diag_generated WHERE session_id = (SELECT id FROM diag_sessions ORDER BY started_at DESC LIMIT 1) GROUP BY status, reason;"
```

Focus and permission events of the latest diagnostics session:

```bash
sqlite3 -readonly -header -column "$HOME/Library/Application Support/MotionLab/motionlab.sqlite" "SELECT datetime(timestamp,'unixepoch','localtime') AS at, kind, detail FROM diag_session_events WHERE session_id = (SELECT id FROM diag_sessions ORDER BY started_at DESC LIMIT 1);"
```

Log of the latest automation session:

```bash
sqlite3 -readonly -header -column "$HOME/Library/Application Support/MotionLab/motionlab.sqlite" "SELECT datetime(timestamp,'unixepoch','localtime') AS at, level, message FROM session_log WHERE session_id = (SELECT id FROM sessions ORDER BY started_at DESC LIMIT 1);"
```

App crash reports and console output:

```bash
ls -t ~/Library/Logs/DiagnosticReports | grep -i motionlab | head
```

```bash
log show --last 10m --predicate 'process == "MotionLab"' --style compact | tail -50
```

## 10. Working conventions

- Develop on a feature branch; never push to `main` directly. Open a pull request only when asked.
- Before finishing: `swift build` with 0 warnings on macOS, full `swift test` on macOS, `scripts/test-linux.sh`,
  `scripts/build-app.sh`, and a launch against a **backed-up** real database to confirm migrations.
- Update `MotionLab/README.md` (features, schema, testing) and `MotionLab/TEST_RESULTS.md` (counts, new test
  names, what was verified by hand) with every feature.
- Keep `.gitignore`d build folders (`.build`, `.build-linux`, `build`) out of commits.
- **Cloud sessions with the owner's Mac attached:** the Mac holds a separate copy of the project and nothing
  syncs automatically. Do the work and commit in the session's own checkout, then mirror to the Mac by
  pushing the branch and letting the owner pull it, or by careful file edits. Compare both copies with a
  source fingerprint before building there:
  - Linux: `find Sources Tests scripts -type f | sort | xargs md5sum | md5sum`
  - macOS: `find Sources Tests scripts -type f | sort | xargs md5 -r | awk '{print $1"  "$2}' | md5 -q`
  Never check out, merge or pull on the owner's Mac without showing them first.
- Remind the owner after any rebuild that Accessibility must be granted again (section 5).
