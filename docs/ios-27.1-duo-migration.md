# Moving a SwiftUI app to iPhone Duo

## Development baseline

Use **Xcode 27.1 and the iOS 27.1 SDK for all new iOS development**. Tracy pins
Xcode build `27A9275` in screenshot automation. This is a tooling baseline, not a
requirement to raise the deployment target: Tracy still supports iOS 17, with
availability checks for newer controls.

Select the installation once:

```sh
sudo xcode-select --switch /Applications/Xcode_27.1.app/Contents/Developer
sudo xcodebuild -runFirstLaunch
xcodebuild -version
xcodebuild -checkFirstLaunchStatus
```

For a single shell or CI job, set
`DEVELOPER_DIR=/Applications/Xcode_27.1.app/Contents/Developer` instead.
Do not silently fall back to an older Xcode on CI.

### Keep the runtimes you actually need

SDK version and simulator runtime version are different. The iOS 27.1
runtime supports Duo only. Both ordinary device types now support 27.2 under
Xcode 27.1. The [runner image incident](https://github.com/actions/runner-images/issues/15374)
describes the iOS 27.0 iPad hangs and missing destinations on image
`20261216.0451.1`. Build against SDK 27.1 and launch these pinned runtimes.

| Capture profile | Runtime build | Native screenshot pixels |
| --- | --- | --- |
| iPhone 18 Pro | iOS 27.2, `24B8117` | 1206 × 2622 |
| iPad Pro 13-inch (M5) | iOS 27.2, `24B8117` | 2064 × 2752 |
| Duo closed, outer screen | iOS 27.1, `24A94425` | 1398 × 2034 |
| Duo open, inner screen, landscape | iOS 27.1, `24A94425` | 2853 × 2007 |

Install the exact runtime builds, then inspect `xcrun simctl list runtimes --json`
and each runtime's supported device types before deleting older runtimes.

```sh
xcodebuild -downloadPlatform iOS -buildVersion 24B8117 -architectureVariant arm64
xcodebuild -downloadPlatform iOS -buildVersion 24A94425 -architectureVariant arm64
```

Delete obsolete archives, downloaded installers and disposable DerivedData only
after the new installation builds successfully. Preserve signing credentials,
release archives needed for symbols, and simulator data you still use. Keep
the older runtime installed if needed for compatibility checks.

## Migrate the interface

1. Use native `TabView`, `NavigationStack`, `NavigationSplitView`, `List`, `Form`,
   sheets and toolbars. The system adapts navigation to the active display.
   Give toolbar actions both a title and SF Symbol; use semantic placements.
2. Design from available space and size classes, not device names, idiom checks,
   fixed screen dimensions or an assumption that all phones are narrow.
   Tracy uses a split Today layout at regular width and a single scrolling list
   at compact width or accessibility text sizes. Explicitly use a title-and-icon
   label style for content: a sidebar can otherwise change inherited label presentation.
3. Keep shared app state and sheet presentation above layout branches. Opening
   the device must not discard an entry, selection or pending offline mutation.
4. Keep content cards opaque with semantic backgrounds. Reserve Liquid Glass
   for navigation and controls. Let system containers handle safe areas and
   fold-related layout; do not paint a custom tab bar over content.
5. Use adaptive stacks for competing headline/status content. Switch controls
   to vertical layouts at accessibility text sizes; do not compress button labels.
   Supply both title and SF Symbol for toolbar buttons. On Duo's vertical bar,
   text-only Save/Cancel actions can move into overflow or disappear from direct
   automation queries. Use `cancellationAction` for Cancel and, on iOS 27+,
   `topBarPinnedTrailing` for Save. Retain `confirmationAction` on older systems.
   Verify these controls after scrolling a sheet and with the keyboard visible.
6. Scale typography and avoid fixed-height text rows. Give icon-only controls
   VoiceOver labels. Pair status colors with text and symbols; verify light,
   dark, Increase Contrast, Reduce Transparency and accessibility text sizes.
7. Consider `ArrangementView` on iOS 27.1 only if your content needs independent
   fold-aware split/overlay regions. Do not nest it casually inside another
   scroll or navigation layout. A native split view is sufficient for Tracy.

Apple references: [Prepare for Duo](https://developer.apple.com/iphone-duo/prepare/),
[Duo Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo),
[Technology overview](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo),
[Apple's Duo talk](https://developer.apple.com/videos/play/tech-talks/111461/),
[Raise the bar with Duo](https://developer.apple.com/videos/play/tech-talks/111462/).

## Automate real screenshots

Use a fresh simulator for each device/display profile, stable fixture data,
fixed locale, appearance and status-bar time. Build with the same Xcode used for
release. Capture the actual application, not a resized screenshot or mockup.
Run Xcode build/test jobs sequentially when they share a local Swift package.
Keep DerivedData outside the Swift package directory; generated files under the
package root can trigger repeated resolution. Tracy puts build outputs under
`e2e-artifacts/`, and native jobs run sequentially.

Tracy's entrypoint:

```sh
.codex/setup.sh --ios
.venv/bin/inv capture-ios-screenshots
# Focused iteration, same capture pipeline:
.venv/bin/python scripts/capture_ios_screenshots.py --version 0.3.0 --device iphone-duo-inner
```

The GitHub screenshot workflow includes both Duo displays plus iPhone and iPad.
For routine local validation, use `.venv/bin/inv capture-ios-screenshots --device=iphone-6.3`
or `--device=ipad-13` and leave Duo captures to the hosted jobs. A fresh Duo during a local
iOS 27.1 capture triggered an Apple PosterBoard crash while initializing
the wallpaper store. The simulator still launched that service with
`--disabledJob=com.apple.PosterBoard`. Keep crash reporting enabled and compare
the simulator identifier in a report with the device in the build log.

On the disposable native UI test devices, CI disables PosterBoard through
the simulator's launchctl after first boot, then reboots and checks the
override before installing Tracy. During two Duo failures, the renderer used
2.2–3.3 GB while several wallpaper extensions were running. See the
[reproduction steps](ci-coverage.md). This cannot prevent a first-boot
PosterBoard crash. Screenshot jobs still use the standard simulator settings.

Ten scenes cover Today, editing, Recent Days, pending sync, dark mode,
Statistics, Settings, an empty day, a completed day and the month forecast. Packaging rejects missing,
duplicate, failed, black or incorrectly sized images and produces opaque PNGs
with a manifest and hashes.

Duo has two displays. Powering the inner screen via `simctl io screenConfig`
alone does **not** open the hinge; it can produce a black frame. Our simulator-only
`scripts/duo_hinge.m` sends the hinge input event used by
[Appium's Duo support](https://appium.github.io/appium-xcuitest-driver/latest/guides/duo/).
The capture script compiles and runs it inside the simulator: 0° for closed,
180° for open. This helper uses simulator-specific interfaces and must never be
linked into or shipped with an App Store app. Its failure should fail capture,
not silently substitute an outer-screen image. XCTest's image API rounds the inner panel's odd dimensions down by one pixel.
For every profile, a temporary localhost server runs `simctl io screenshot`
exactly when the UI test requests each scene. The test waits
for that PNG and attaches its original bytes. The ephemeral port is injected
into the test bundle only; neither server nor capture code ships in the app.
Before each capture run, wait for the dedicated simulator to finish booting,
install the prebuilt Tracy app and verify its container before launching XCTest.
The first scene sets the status bar after app launch. All ten scenes use the
same capture bridge on the primary display. The host logs each frame and
checks the full-resolution images after releasing simulator resources.
The screenshot packager still requires full native dimensions.
After a hinge transition, `XCUIScreen.main.screenshot()` can still capture the
inactive panel and return a black image even while accessibility queries succeed.
Choose `primary` for the closed outer display and `primary-1` for the open or
partially folded inner display. Capture through the same native bridge and reject
black frames for transition evidence as well as marketing images.

## Review before release

Inspect screenshots at readable size, not just dimensions. Check billable total,
status, break deduction, goal and primary action first. Check scrollable content
is not hidden under navigation; forms, lists and secondary screens must follow
the same spacing and typography. Look for truncated statuses and oversized empty
space on the inner display.

Exercise closed → open → partially folded → closed while editing and while a
session is running. Check selection, draft, focus, sheets and scroll position.
Tracy's inner-display capture test also opens an editor during an active session,
types an unsaved note, and changes the hinge through 0°, 180°, 90°, 180°, 0° and 180°.
It waits for the real display-size transition, verifies the draft and Save action,
then saves and checks that the session remains active. Pose evidence is packaged
under `review/duo-transitions`, separately from the forty App Store scenes.
The hinge bridge runs only on localhost inside the test setup; it is absent from
the production app. Static screenshots alone do not establish that transitions
preserve state. The native contrast
service can report text partially hidden by floating system bars. Recheck such rows
fully onscreen; never discard a visible contrast failure. Tracy uses a fresh app launch
per audited viewport, with deterministic scrolling, and a deliberately low-contrast
control to ensure real failures remain detectable. Account for top-aligned iPad tabs,
vertical Duo tabs, and navigation bars belonging to separate columns; one column's
bar must not mark the other column's content as obscured. Audit findings can identify
buttons as well as text, so preserve the reported element's identity when rechecking.
Add UI
assertions for important transitions and run VoiceOver/accessibility audits with
large text separately from normal-size marketing screenshots.

Avoid deferred app termination at test-case exit. An iPad hit-region audit passed,
then its redundant `terminate()` failed with a stale-PID error. Each scenario must
still call [`launch()`](https://developer.apple.com/documentation/xcuiautomation/xcuiapplication/launch()),
which replaces an existing instance and reports launch failures. Keep explicit
termination where persistence or a within-test fixture relaunch is being tested;
do not suppress termination errors or retry failed audits into passing results.
The CI job removes its dedicated simulator after the suite.

The full UI suite boots and installs the app before the first launch, with a
separate deadline for simulator readiness. Return to Home when Tracy is still
in the foreground. Activate SpringBoard explicitly and wait for both SpringBoard
to enter the foreground and Tracy to leave it. XCTest can report the two state
changes several seconds apart. Starting a new launch while the previous app
still reports foreground can make XCTest lose its exit notification. The
simulator reboots before the separate audit suite. For persistence tests, wait for
editor dismissal and require the previous app process to stop before relaunch.
After relaunch, wait for visible app content before querying
navigation. Prefer typed queries over whole-tree `.any` lookups. For multiline
editor fields, enumerate TextField and TextView snapshots scoped to the editor
collection, then scroll that collection until the identified field is hittable.
A whole-app Notes query hung the iPad snapshot evaluator for four minutes even
though the editor had opened correctly. For adaptive containers,
enumerate existing lists instead of asking whether a named split column's
`firstMatch` exists: that column is absent on compact Duo, and even a typed exact
identifier query stalled the CI accessibility service. Return immediately when the
target is already visible. Keep independent fixture scenarios in separate tests so
one scenario's navigation state cannot leak into the next. Keep disk-persistence assertions;
do not turn lifecycle failures into silently retried passes.

Run local tests and fix failures before archiving. Upload the exact reviewed
source revision to TestFlight. Keep CI screenshot artifacts for review; do not
claim a GitHub run or Apple processing completed merely because a push/upload
was accepted.

## Keep screenshot CI bounded per device

Capture each device profile in its own matrix job with
`inv capture-ios-screenshots --device=iphone-duo-inner` (or the other profile names).
A combined four-device run exceeded the hosted runner's 45-minute job limit even
though its first three profiles completed. A cold iPhone simulator took almost
24 minutes to reach the first scene. Each device now has a 35-minute capture
step inside a 44-minute job, leaving time to upload diagnostics after a step timeout.
Build only the arm64 test runner and use its generated `.xctestrun` file so that
Xcode does not need to resolve the project again with a running simulator.
The final artifact requires all four successful device archives; filenames include
the profile so parallel downloads cannot overwrite each other. The release workflow
continues to consume `tracy-app-store-screenshots`, containing four ZIPs.

For forecast rows, use their typed static-text identifier instead of a whole-tree
query for an offscreen element. For native swipe actions, gesture across the row's
empty trailing area, away from nested pickers and steppers. A full swipe can delete
immediately; a partial swipe requires Delete. Assert the row is gone in either case.

Native tab accessibility containers differ across iPhone, iPad and Duo; do not
assume every tab is under `TabBar` (Duo vertical tabs appear under `Toolbar`).
Tap the named button directly on iPhone and Duo. Enumerating all matches after
the appearance change stalled the Duo accessibility service. Only iPad exposes
multiple matches for a tab, so there use `allElementsBoundByIndex` and stop at
the first hittable match. Always verify destination content before capturing.
Lazy `.firstMatch` traversal has also stalled after scrolling Statistics on Duo.

Test global banners with top-mounted tabs too. A safe-area inset attached outside
TabView covered iPad navigation when authentication expired. Give the banner its
own layout space above TabView, and assert that selecting Settings actually shows
Settings content while the banner remains visible.

Capture all marketing scenes in one app launch. Change appearance through Settings,
check out through the real action, and clear the demo entry through its editor.
Assert each resulting state before capturing it. When clearing an entry through
the UI, remove its breaks before its times, verify each switch value changes, and
wait for Save to dismiss the editor; a tappable button does not prove a valid save. Do not restart the app between
scenes: both XCTest termination and host-side simctl termination have stalled on
Duo CI; even the launchctl fallback timed out. A second termination mechanism
does not remove dependence on the same busy simulator service. Keep process
cleanup outside XCTest: the capture task deletes its dedicated simulator in
finally. Reset Today scroll positions explicitly after navigating between tabs;
a control behind a translucent toolbar may still report itself as hittable.
Do not pin appearance in launch arguments when a single-launch test later changes
it through Settings: the UserDefaults argument domain overrides the saved choice.
Start a fresh light simulator and select Dark through the app. Packaging checks
that the light and dark Today captures have a substantial luminance difference.

The Duo transition sequence returns to the inner display and restores landscape
before later captures. Form rows are virtualized: reveal Notes again after each
fold before reading its value, while still asserting that the draft survives.

Scope confirmation-dialog actions to the presented sheet or popover. On iPad,
cancel by dismissing outside the confirmation popover and verify both dismissal
and that the editor remains open. Never select a global `Cancel` by array position:
it can resolve to the editor toolbar instead of the confirmation UI.

### Match CI capacity to the simulator

Do not treat a pass on a 16 GiB developer Mac as evidence that a 7 GiB hosted
runner can sustain the same capture workload. The Duo outer failure on
`bd1b695` recorded a 3-CPU, 7 GB VM, only 1.62% shared-cache residency, and heavy
VM-compressor activity. Tracy still existed in the stackshot while XCTest
reported no process ID. The inner job stalled in native screenshot capture.
These observations point to host resource pressure; they do not establish an
application crash or prove that a longer timeout fixes it.

The project has a cost cap: use standard `xcode-27` runners for every device.
Billed larger runners are not authorized. A larger machine is not proven necessary;
the earlier memory-floor requirement was removed.

The marketing scheme disables automatic screen capture/video recording through
XcodeGen's `captureScreenshotsAutomatically: false` and explicitly selects
`preferredScreenCaptureFormat: screenshots`. Tests still attach every required
native PNG and all six fold-transition images. This removes continuous recording
and redundant automatic attachments while retaining the deliverable and assertions.
See [XcodeGen test-action settings](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md#test-action).

`host-resources.log` records RAM, CPUs, virtual-memory counters and memory pressure
before build, when the simulator is ready and during cleanup. Delete the dedicated
simulator before exporting the test attachments and decoding the full-resolution
images. A separate shutdown command can fail if Xcode already stopped the device.
CI uploads the resource measurements with build logs. The capture bridge uses
a fresh temporary PNG for each frame and logs the duration and any
failure by scene. A frame has 120 seconds. XCTest allows 180 seconds for the
request including the initial 30-second status bar override. The 20-minute
test budget still applies to all frames together. Failed frames fail the job.

Keep all scene assertions, ten-image validation, native dimensions and fold-draft
checks enabled. Do not convert failures to retries or publish partial archives.
A local capture verifies code and artifacts; only a completed hosted run verifies
the runner configuration. Inspect that result once it is available.
