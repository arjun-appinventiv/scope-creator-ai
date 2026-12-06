# MotionLab

MotionLab is a native macOS app that generates synthetic mouse and keyboard events inside **one application
you explicitly select**, for authorised UI automation, testing and interaction experiments.

It is built with Swift 6, SwiftUI, Core Graphics, the Accessibility API and SQLite, with no third-party
dependencies.

> **Authorised use only.** MotionLab tags every event it generates as synthetic and must not be used to
> simulate a person's presence or activity, for example to look active to monitoring, attendance or
> time-tracking software. The app asks you to accept this before automation can start.

---

## Features

| Area | What you get |
|---|---|
| **Dashboard** | Status (Idle / Running / Paused), live session timer, lifetime mouse and keyboard event totals, completed sessions, current profile, quick controls, recent sessions |
| **Mouse automation** | Straight-line or curved (cubic Bézier, eased) movement, configurable movement duration, pause between movements (frequency), edge inset. The pointer is confined to the target's front window |
| **Keyboard automation** | Configurable test text and interval. Keystrokes go to the target process only, never to password fields or while macOS Secure Input is on, and by default only into text inputs. Return/Tab are skipped unless allowed |
| **Scheduler** | Session duration, number of sessions (1 to 100), pause between sessions, manual start/pause/resume/stop. Runs are always finite |
| **Profiles** | Any number of named profiles with mouse, keyboard and schedule settings and an optional remembered target app. Create, edit, duplicate, delete |
| **Activity history** | SQLite: start/end time, active duration, event counts, withheld keystrokes, profile, target, outcome, and a per-session log of errors and interruptions. Filter, inspect, delete |
| **Diagnostics Lab** | A dedicated **Test Window** inside MotionLab. Generates tagged mouse moves, clicks, scrolls and keystrokes into that window only, captures what the window actually receives, and keeps the generated-event and received-event logs separately in SQLite. Live counts and millisecond timestamps, delivery rate, processing latency (mean, median, p95), missing, rejected, failed and duplicate events, four charts and a session history |
| **Safety** | Emergency STOP button (always visible), ⌘. in the app, ⌃⌥⌘. from anywhere, immediate stop when the target quits, events suspended the instant the target leaves the foreground, floating non-activating controls, menu bar status item, optional stop-on-physical-input, denylist of sensitive apps |

## Requirements

- macOS 14 Sonoma or later
- Swift 6 toolchain: Xcode 16 or later, or just the Command Line Tools (`xcode-select --install`).
  `swift build`, `swift test` and `scripts/build-app.sh` work with the Command Line Tools alone;
  the XcodeGen project needs full Xcode.
- Accessibility permission for MotionLab (requested in the app)

## Setup and build

There are three equivalent ways to build. All use the same sources.

### 1. Xcode project (recommended for development)

The `.xcodeproj` is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen), so it
never drifts from the source tree:

```bash
brew install xcodegen
```

```bash
cd MotionLab && xcodegen generate && open MotionLab.xcodeproj
```

Select the **MotionLab** scheme and press ⌘R. Set your team under *Signing & Capabilities* if Xcode asks.
⌘U runs the unit tests.

### 2. Open the Swift package directly

```bash
open MotionLab/Package.swift
```

Xcode opens the package with `MotionLab` (app) and `MotionLabCore` schemes. This runs the app as a bare
executable rather than a `.app` bundle, which is fine for development. "Open at login" needs a bundle and is
unavailable this way.

### 3. Command line

```bash
cd MotionLab && swift build && swift test
```

```bash
cd MotionLab && scripts/build-app.sh && open build/MotionLab.app
```

## First run

1. Read and accept the authorised-use notice.
2. **Settings > Request Permission**, then enable MotionLab in *System Settings > Privacy & Security >
   Accessibility*, and press **Check Again**. (When running from Xcode or Terminal, the entry may appear as
   Xcode or Terminal instead.)
3. Open a test application, for example **TextEdit** with a new document.
4. **Automation**: pick the test application and a profile (try *Gentle Curves* first, then *Typing Smoke
   Test* with the cursor in the TextEdit document).
5. Press **Start**. MotionLab brings the target to the front and starts generating events. The floating
   control panel and the banner show what is happening. Press **Pause**, **Stop**, or the red **STOP**.

## Safety model

| Rule | Implementation |
|---|---|
| Events only in the selected app | Before every tick the engine checks the target is the system-wide focused app (Accessibility). Pointer positions are generated inside, and checked against, the target's front window frame. Keystrokes are posted with `CGEvent.postToPid` to the target process only |
| Stop when the target is lost | Target quits: the session ends immediately (`Target quit`). Target leaves the foreground: events are suspended at once, and the session ends if it does not return within the grace period (Settings, default 10 s, 0 = strict) |
| Never type into password fields | Keystrokes are withheld when the focused element is an `AXSecureTextField`, when macOS Secure Event Input is active, when focus is in another process, when nothing is focused, and (default) when the focused element is not a text input. Withheld keystrokes are counted and logged |
| Immediate emergency stop | A lock-protected kill switch is checked synchronously before every event, so STOP takes effect before the engine actor is even scheduled. Triggers: STOP button (window, banner, floating panel, menu bar), ⌘., ⌃⌥⌘. globally, optional physical input |
| No overlapping sessions | One `actor` owns all run state; `start` throws `alreadyRunning` while a run exists; sessions in a run execute sequentially |
| No hidden operation | Status in the toolbar, a banner on every screen, a floating panel and a menu bar item while running |
| No background or automatic startup | Nothing starts automatically. Closing the window quits the app. Quitting trips the kill switch and records the running session as `MotionLab quit`. "Open at login" is off by default, only changes when you flip it, and never starts automation |
| Not disguised | Every event carries `0x4D4F544E4C4142` ("MOTNLAB") in `kCGEventSourceUserData`. Mouse and key timing is regular and visibly synthetic |
| Diagnostics stay in MotionLab | Diagnostics events target only MotionLab's own Test Window. Pointer events are posted only after `CGWindowList` confirms the Test Window is the frontmost window at that point (otherwise the event is *rejected*, never posted); keystrokes go to MotionLab's own process. The session ends if the window closes, or stays inactive for 5 s. The global STOP, ⌘. and ⌃⌥⌘. stop diagnostics too, and automation and diagnostics can never run at the same time |
| Sensitive apps refused | Password managers, Keychain Access, System Settings, loginwindow and SecurityAgent are never offered and are rejected by the engine |

## Architecture

```
MotionLab/
├── Package.swift                 Swift package: 3 targets + tests
├── project.yml                   XcodeGen spec → MotionLab.xcodeproj (app bundle)
├── Sources/
│   ├── CSQLite/                  SQLite module map (Linux only; macOS uses the SDK's SQLite3)
│   ├── MotionLabCore/            Platform-independent, fully unit-tested
│   │   ├── Models/               AutomationProfile, SessionRecord, EngineSnapshot, AppSettings, DiagnosticsModels
│   │   ├── Persistence/          SQLiteDatabase wrapper, migrations, repositories, DiagnosticsRepository
│   │   ├── Automation/           AutomationEngine and DiagnosticsEngine (actors), MotionPathGenerator, KeystrokePlanner, KillSwitch, protocols
│   │   ├── Services/             Formatting, TargetMatcher, HistoryFilter, TargetSafetyList, DiagnosticsAggregator
│   │   └── ViewModels/           AppModel (@Observable root model), ProfileEditorModel, DiagnosticsModel
│   ├── MotionLabMac/             macOS adapters (Services layer)
│   │   ├── MacTargetEnvironment  Accessibility + CGWindowList: frontmost app, window frame, focus, activation
│   │   ├── MacEventSink          CGEvent posting with the synthetic marker
│   │   ├── DiagnosticsMac        Test Window probe and the tagged diagnostics event poster
│   │   └── SystemServices        Accessibility permission, login item, hotkey and physical-input monitors
│   └── MotionLab/                The app
│       ├── App/                  @main App, AppDelegate (lifecycle, monitors, floating panel)
│       └── Views/                Dashboard, Automation, Profiles, History, Diagnostics Lab, Test Window, Settings, components
├── Tests/MotionLabCoreTests/     Swift Testing (runs with Xcode or the Command Line Tools alone)
├── Packaging/                    Info.plist, entitlements
└── scripts/                      build-app.sh, package-dmg.sh, test-linux.sh
```

The engine talks to the outside world only through three protocols: `TargetEnvironment`, `EventSink` and
`AutomationClock`. The app injects the macOS implementations; tests inject fakes and a fast clock. That is
why the automation and safety logic is tested end to end without a Mac.

**Data flow.** Views call `AppModel` (main actor) → `AutomationEngine` (actor) runs the session loop at 60 Hz
→ publishes `EngineSnapshot`s on an `AsyncStream` → `AppModel` updates observable state → SwiftUI re-renders.
The engine writes session start, periodic checkpoints (every 2 s), log lines and the final result through
the `SessionRecorder` protocol, implemented by `HistoryRepository` (SQLite).

**Database.** `~/Library/Application Support/MotionLab/motionlab.sqlite` (WAL). Tables: `profiles` (JSON
payload), `sessions`, `session_log` (cascade delete), `settings`. Schema version is tracked with
`PRAGMA user_version`; version 2 adds `diag_sessions`, `diag_generated` and `diag_received` for the
Diagnostics Lab; version 3 adds the `dispatched_at` and `reason` columns to `diag_generated` and the
`diag_session_events` table. Migrations are additive only: existing profiles and history are kept, and
rows from older sessions read with the new columns empty. At launch, sessions left open by a crash or force quit are closed and marked
*Interrupted (recovered)*.

## Design decisions (ambiguous requirements)

- **"Stop when the app loses its authorised target."** Losing the target suspends event generation at once.
  Quitting the target ends the session immediately. Leaving the foreground ends the session after a
  configurable grace period (default 10 s; set 0 for strict). A short grace period is needed because
  pressing Pause in MotionLab's main window itself moves focus away from the target; the floating panel is
  non-activating so it avoids that entirely.
- **Pause and focus.** While the user has paused, focus loss is expected and does not end the session.
  Resume re-activates the target before any event is sent.
- **Event counts.** A "mouse event" is one posted pointer-move event (about 60 per second of movement). A
  "keyboard event" is one keystroke (a key-down/key-up pair). Withheld keystrokes are counted separately.
- **Session duration** is active time. Time paused or with the target in the background does not count.
- **Dashboard totals** come from finished sessions in SQLite plus the live counters of the session in progress.
  "Completed sessions" counts sessions that ran to their full duration.
- **No clicks or scrolling in automation.** Automation profiles generate pointer movement and keystrokes only.
  Random clicks in a test app can trigger destructive actions, so they are deliberately not implemented there.
  The Diagnostics Lab does generate clicks and scrolls, but only into MotionLab's own Test Window.
- **Return and Tab** are skipped by default so typing tests cannot submit forms or move focus.
- **Not sandboxed.** Posting events to other apps and reading their Accessibility tree is impossible in the
  App Sandbox, so MotionLab is distributed outside the Mac App Store (Developer ID).
- **Xcode project generated by XcodeGen** rather than a hand-maintained `.pbxproj`, so it is reproducible and
  reviewable. `Package.swift` also opens directly in Xcode.

## Diagnostics Lab

Open **Diagnostics Lab** in the sidebar, choose the event types, duration (5 s to 10 min), rate (1 to 60
events per second) and settle time, then **Start Session**. The Test Window opens and must stay in front.

**How it works.** The `DiagnosticsEngine` actor cycles through the selected event types at a fixed rate.
Each event carries a tag in `kCGEventSourceUserData`: `"MLDG"` in the high 32 bits and the event's sequence
number in the low 32 bits. Every attempt is written to the **generated-event log** (`diag_generated`) as
*posted*, *rejected* (withheld by a safety check, such as the Test Window being inactive or covered) or
*failed* (macOS refused the event). Independently, the Test Window's capture view records every mouse move,
click, scroll and key it actually receives, tagged or not, in the **received-event log** (`diag_received`).
Received events are written in batches every 0.5 s and only while a session is collecting.

**Metrics** (`DiagnosticsAggregator`, computed from the two logs):

| Metric | Definition |
|---|---|
| Delivery rate | Posted events that were received / posted events |
| Processing latency | Receipt time in the Test Window minus generation time, per delivered event; mean, median, p95, min, max |
| Dispatch latency | Generation to dispatch (macOS accepted the event): mean and p95 |
| Delivery latency | Dispatch to receipt in the Test Window: mean and p95 |
| Missing | Posted, never received. During a live session, events younger than 2 s count as *in flight* instead |
| Rejected / failed | From the generated-event log, as above, each with a reason: Test Window inactive, closed or covered, emergency stop, permission denied, refused by macOS |
| Duplicates | A tag received more than once, or a tag from no posted event |
| Independent input | Untagged events, for example your own mouse movement |

Received events are matched to generated events by tag. If a session received no tagged events at all
(the tag was stripped somewhere), untagged events are matched in order, per type, within 1 s; this is
reported separately as *delivered by order*. After generation ends, the window keeps listening for the
settle time so late events are not counted as missing.

**Timestamps.** Every generated event records when it was generated and, if posted, when macOS accepted it
(dispatched); the Test Window records when it received it. All three come from `DiagnosticTime`: a
wall-clock anchor plus the monotonic system uptime, so intervals are exact to well under a millisecond
and never go backwards when the clock is adjusted.

**Focus and permission tracking.** The engine checks Accessibility permission before every event. When the
Test Window loses or regains focus, is closed, or permission is revoked, a *session event* is written to
`diag_session_events` and shown in the report. Losing permission ends the session as *Permission denied*.

**Event classification.** Mouse movement, clicks, scrolling and keyboard each have their own tile: received
count, live rate per second, generated count, delivery rate, mean and p95 latency, and missing events.
The per-type table also shows p95 and delivery latency.

**Live performance.** During a session: generated, dispatched, received and failure rates per second (over
the last 3 s), mean and p95 latency of the last 50 delivered events, rejected and failed counts, failures
by reason, whether the Test Window is focused, focus changes and permission failures. The **event monitor**
lists generated and received events as they happen, newest first, with problems highlighted.

**Session comparison.** Select two or more sessions in the history (Command-click) to compare delivery
rate, mean and p95 latency, dropped events (missing + rejected + failed), duplicates, focus changes and
permission failures side by side, in a table and three charts.

**Charts**: posted vs delivered by type, events per second (generated and received), latency over time with
the mean, and the outcome of generated events. **Session history** lists every session with its start and
end timestamps, counts, delivery rate and outcome; select one to see its full report, or several to compare
them. There is no export.

## Testing

```bash
cd MotionLab && swift test
```

On Linux (Docker; builds and tests `MotionLabCore` only):

```bash
cd MotionLab && scripts/test-linux.sh
```

120 tests cover models and validation, the SQLite layer (CRUD, migrations, transactions, crash recovery,
persistence across reopen), path generation (bounds, curvature, determinism), keystroke planning, the
focus policy, and the engine end to end: start/pause/resume/stop, emergency stop, overlapping runs,
target quit, focus loss with and without grace, permission revoked mid-run, password fields, secure input,
multi-session scheduling, and the app model (dashboard metrics, profiles, settings, shutdown, recovery).
29 of them cover the Diagnostics Lab: the tag format, the aggregator (tag and order matching, latency,
missing, in flight, rejected, failed, duplicates, independent input, per-type stats, timeline), the
diagnostics tables and migration from version 1, and the engine against a loopback Test Window (dropped,
failed and obstructed events, window inactive or closed, user stop, emergency stop, overlap refusal,
crash recovery, and that automation and diagnostics exclude each other). 22 more cover the analytics: the
version 2 to 3 migration keeping profiles, automation history and old diagnostics rows, timestamp
monotonicity and resolution, dispatch and delivery latency, p95 per type, failure reasons, focus and
permission session events (including permission revoked mid-session), live rates, the event monitor,
and session comparison.
See [TEST_RESULTS.md](TEST_RESULTS.md).

## Packaging and distribution

```bash
cd MotionLab && UNIVERSAL=1 SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" scripts/build-app.sh
```

```bash
cd MotionLab && scripts/package-dmg.sh
```

Notarize the disk image (one-time: `xcrun notarytool store-credentials motionlab-notary`):

```bash
xcrun notarytool submit MotionLab/build/MotionLab.dmg --keychain-profile motionlab-notary --wait
```

```bash
xcrun stapler staple MotionLab/build/MotionLab.dmg
```

From Xcode instead: *Product > Archive*, then *Distribute App > Developer ID*.

Notes:
- Without a Developer ID, `build-app.sh` signs ad hoc (`-`). That runs locally, but macOS ties Accessibility
  permission to the signature, so you may need to re-grant permission after each rebuild. Remove the old
  MotionLab entry in System Settings if it stops working.
- The bundle identifier is `dev.motionlab.MotionLab`. Change it in `project.yml` and `Packaging/Info.plist`.

## Verifying on a Mac (acceptance checklist)

| Criterion | How to check |
|---|---|
| App launches | `scripts/build-app.sh && open build/MotionLab.app` |
| Dashboard metrics update | Run *Gentle Curves* against TextEdit; watch the timer and mouse count rise, then *Completed sessions* increment |
| Start, pause, stop | Use the floating panel: Pause (counts freeze), Resume, Stop (history shows *Stopped by user*) |
| Events in the designated app | The pointer stays inside the TextEdit window; *Typing Smoke Test* types into the document |
| Profiles save and load | Edit a profile, Save, quit, relaunch, reselect it |
| History persists | Quit and relaunch: *Activity History* still lists every session |
| Emergency STOP | Press ⌃⌥⌘. while TextEdit is frontmost: movement stops instantly, history shows *Emergency stop* |
| Nothing continues after exit | Quit MotionLab mid-run: movement stops; the session is recorded as *MotionLab quit* |
| Password safety | Focus a password field (for example in a browser login form) with a keyboard profile: no characters appear; *Withheld* rises |
| Target loss | Click another app mid-run: events stop at once; after the grace period the session ends as *Target lost focus* |
| Diagnostics Lab | Start a 20 s session at 10 events/s: the Test Window counts rise, the delivery rate is near 100% and latency is a few ms. Click another app mid-session: events become *rejected* and the session ends as *Test Window inactive* after 5 s. Press ⌃⌥⌘.: the session ends as *Emergency stop* |

## Troubleshooting

- **Start is disabled.** Hover over it: the tooltip states the reason (notice not accepted, no permission,
  no target, invalid profile).
- **"Accessibility permission not granted" after granting it.** Remove MotionLab from the Accessibility list,
  add it again, and press *Check Again*. Rebuilt ad-hoc binaries count as new apps.
- **Pointer does not move.** The target must have a visible window. The log says so if it has none.
- **No keystrokes.** Click into a text field of the target first, or turn off *Only type into text fields*.
  The log explains every withheld keystroke.
- **Stop on physical input stops immediately.** This option relies on the synthetic marker being visible to
  global event monitors; if your macOS version strips it, leave the option off (it is off by default).
