# Project day overview tasks

Scope: improve project visibility and editing for a selected workday in Tracy.

At intake, neither the web nor iOS editor offered a way to append a timed project session.

- [x] Show the selected day's billable time by project in an expandable overview, including timed sessions and manual project bookings.
- [x] Add previous-week and next-week navigation to the web day picker, and position “Go to today” with the date controls.
- [x] Add an “Add session” action to the web and iOS timed-session editors.
- [x] Autosave valid web day edits and provide an undo action that restores the previous saved version.

Cover project totals, weekly navigation, adding sessions, autosave and undo in JavaScript and browser tests. Exercise the native editor on iOS.

## Evidence

- Checklist committed before implementation.
- Project breakdown covers timed sessions, manual allocations, unassigned time, and daily rounding in web and iOS views.
- `.venv/bin/inv check-js` and `.venv/bin/inv check-ios-package` passed.
- Week-jump navigation passed `.venv/bin/inv check-js` (16 tests).
- Web session editing passed `.venv/bin/inv check-js`; the iOS editor passed `.venv/bin/inv check-ios-ui --only TracyUITests/TracyUITests/testAddProjectSessionFromEntryEditor`.
- Autosave and undo passed `.venv/bin/inv check-js` (17 tests), including restoring a saved version and discarding a pending edit.
- `.codex/setup.sh --ios` and `.venv/bin/inv check-ios-package` passed (32 tests).

## Follow-up for the pull request

- [x] Show checkout actions in a menu on web and iOS. Switch at one shared boundary when checking into a different project, preserving the previous project and breaks.
- [x] Prepend a completed session before the day's first check-in. Default to 30 minutes, preview the interval, and keep the running session open.
- [x] Verify desktop undo with the real API, including actions that convert a single time range to timed sessions.
- [x] Support “Add session” after a manually entered time range on web and iOS. Preserve existing project allocations by keeping allocated ranges in the manual editor.
- [x] Diagnose [the scheduled Dependabot sync failure](https://github.com/Malaber/tracy/actions/runs/49220179446) and prevent the workflow from trying to rewrite itself.

Cover session boundaries, invalid durations, project selection, revision conflicts, and offline persistence. Run Tracy's web, browser and native checks with Xcode 27.1. Open a PR containing both batches, verify its head and monitor all expected checks on standard runners. Leave merging to the maintainer.

The follow-up setup succeeded. Project switching passed 18 JavaScript tests, 33 Swift package tests and three focused iPhone UI tests for the menu, project selection, and resuming work.

Prepending passed 19 JavaScript tests and 34 Swift tests, including the 07:51–08:21 example, invalid intervals and persistence after an offline restart. Three iPhone UI tests covered prepend, switching and adding a session. The Chromium flow exercised these actions against the API on a temporary database.

Undo now restores a complete snapshot only against the matching revision. The API rejects incomplete or stale restores and stale deletions. The Python checks passed with 107 tests, the 19 JavaScript tests passed, and Chromium verified a round trip from a time range to sessions and back.

Both iPhone editor tests passed for adding another project after a completed session or a manual range. The Chromium test now waits for the editor to become interactive after checkout. It verified that appending a session preserves the first range and that Undo restores the original entry.

The scheduled sync tried to update its own workflow pin after an unrelated change to the shared repository. GitHub rejected the workflow edit. Tracy's Dependabot configuration already matched the live template. The selected shared workflow revision still reads that template each week and limits its commits to `.github/dependabot.yml`. Repository permissions are unchanged.

## PR verification

- [x] [Run the updated sync on the branch](https://github.com/Malaber/tracy/actions/runs/49928452124). The configuration matched and the job finished successfully.
- [x] Address the iPad simulator launch failure and Duo outer-display timeout. Each job installs only the runtime for its device and launches the prebuilt test bundle. The screenshot test reverses the actual list scrolls instead of pulling to refresh repeatedly. Local iPad and Duo outer-display captures each produced all ten images. The 109 Python tests passed, including runtime selection and prebuilt launch coverage.
- [x] Keep session controls clear of the iPad sheet toolbar during UI tests and reduce recording overhead between launches. Both Add session scenarios, project check-in and editing, and resume with Undo passed together on the iPad Pro 13-inch simulator with iOS 27.0.
- [x] Account for cold iPhone simulator startup. The hosted iPhone took almost 24 minutes to reach the first scene. The capture now builds only arm64 and has 35 minutes within a bounded standard runner job. All ten scenes passed locally on iPhone 18 Pro along with 109 Python tests.
- [x] Build native UI tests before booting the simulator. Check the same twelve layout measurements from one accessibility snapshot per viewport and limit break-editor queries to the form. Light, dark and large-text checks passed on iPhone and iPad, along with the iPhone clipping negative control and iPad break persistence test. All 110 Python tests passed.
- [x] Keep Notes accessible when folding the Duo. The editor offers Hide keyboard while typing. The capture checks the draft before folding and finds the visible Notes control again after each display change. Local iPhone and iPad tests verified dismissal, draft visibility and offline relaunch.
- [x] Release simulator resources before exporting screenshots. Xcode sometimes stops the simulator itself, so cleanup deletes the dedicated device directly. The iPad test passed and all ten images validated after removal. The reduced-recording UI scheme passed the iPad offline and clipping tests. Both the test result bundle and the text log are retained in CI.
- [x] Reduce repeated accessibility queries for missing split columns and offscreen project labels. The contrast audits, their negative control and the three project workflows passed on both iPhone and iPad. Each project must be reachable and hittable.
- [x] Let Xcode select the native UI test destination before boot. A fresh iPad on iOS 27.0 passed the switch-project and light contrast tests from a cold start. Leave the Duo display checks to hosted CI to reduce local exposure to the PosterBoard issue.
- [ ] Confirm every required job passes on the same PR head. Record the final result on the PR.

## CI reliability and coverage

- [x] Pin XcodeGen by checksum and select simulator bundles by build and supported model on standard runners. Xcode 27.1 resolved iPhone and iPad on 27.2 (24B8117) and Duo on 27.1 (24A94425). Three focused UI tests passed on both ordinary devices. All 111 Python tests passed, including duplicate runtime and missing device cases.
- [x] Require complete Xcode results with the intended device ID and OS build. Reject skipped or duplicate cases, invalid scenes and missing fold transitions. Verified against a hosted result and six real Duo frames. All 128 Python tests passed, including failure cases. Keep Xcode logs and results on failure.
- [x] Audit coverage across the web, API and iOS. Added regressions for navigation while saving, concurrent edits, archive and restore, CSV, settings, project totals after relaunch and overnight rounding. Local checks passed for 129 Python tests, 20 JavaScript tests, the Chromium end-to-end flow, 35 Swift tests, 30 UI tests per ordinary device and ten scenes per ordinary device. See the [coverage guide](ci-coverage.md).
- [x] Follow up on the [iPad capture timeout](https://github.com/Malaber/tracy/actions/runs/50165413185/job/154699174905). All three native jobs passed. The iPad capture now shares the native cold start, uses the simulator's primary display directly and defers PNG decoding until cleanup. Ten scenes each passed on fresh iPhone and iPad simulators, along with 130 Python tests.
- [x] After the iPad passed, [the Duo outer capture](https://github.com/Malaber/tracy/actions/runs/50178976582/job/154746548480) stalled while enumerating Today buttons. Use a single named button on compact devices, keep the iPad duplicate handling and capture all displays as native PNG data. Local iPhone and iPad each completed ten scenes. All 131 Python tests passed, including display routing.
- [x] Isolate simulator readiness from the first XCTest launch. Return to SpringBoard between fixtures and verify process exit during relaunch checks. Each of two fresh devices passed all 30 UI cases with verified device ID and runtime.
- [x] All native and capture checks passed on `8caa8df`. The [browser run](https://github.com/Malaber/tracy/actions/runs/50190883198/job/154787602232) exposed a settings click before preferences loaded. Disable both settings buttons until ready. The Chromium flow now holds the real response to verify this timing. Local verification passed with 131 Python and 20 JavaScript tests and the complete browser flow.
- [x] Isolate interaction tests from accessibility audits after the [iPad query timeout](https://github.com/Malaber/tracy/actions/runs/50283223813/job/155094501578). Wait for Today to load before using its toolbar. Locally both iPad and iPhone passed 17 interaction tests and 13 accessibility tests, with 30 verified results per device. All 132 Python tests passed.
- [x] Reduce repeated accessibility queries and unnecessary scrolling before the [Duo checkout launch](https://github.com/Malaber/tracy/actions/runs/50293577308/job/155129562132). Both break removal and checkout after relaunch passed on fresh iPhone and iPad simulators, including new intermediate duration assertions.
- [x] Isolate each native PNG and coordinate simulator and client deadlines after [Duo frame timeouts](https://github.com/Malaber/tracy/actions/runs/50293577353). Retain per-scene diagnostics and fail immediately on missing or invalid data. All 134 Python tests and ten native captures per ordinary device passed locally.
- [x] Move boot and installation outside XCTest after [iPad launch stalled](https://github.com/Malaber/tracy/actions/runs/50309504849/job/155183833324). All 135 Python tests and ten scenes each on fresh iPhone and iPad simulators passed.
- [x] Avoid a navigation bar tap when expanding totals on [compact Duo](https://github.com/Malaber/tracy/actions/runs/50309504819/job/155183833987). Verify both projects after expanding and collapsing. The relaunch scenario passed on iPhone and iPad.
- [x] Reboot the same simulator after interactions pass to clear stale XCTest process state. The [iPad log](https://github.com/Malaber/tracy/actions/runs/50309504819/job/155183833887) shows an app process update arriving after the deadline. Both audit controls passed after a local reboot on iPad and iPhone.
- [x] Synchronize both foreground transitions after the [iPhone audit failure](https://github.com/Malaber/tracy/actions/runs/50321821815/job/155226381418). Xcode recorded process exit while XCTest still saw Tracy in the foreground. Full runs on fresh iPhone and iPad simulators verified 30 results each across the reboot, including the large-text test.
- [x] The [iPhone and iPad logs](https://github.com/Malaber/tracy/actions/runs/50336597087) show repeated hierarchy snapshots in process and layout waits. Use a state predicate and typed readiness query. Preserve all twelve layout measurements and both negative controls. All 30 cases passed locally on both ordinary devices.
- [x] Keep PosterBoard off after the initial boot on disposable UI simulators. Verify the setting and remove the device after use. Xcode verified 30 results on each fresh iPhone and iPad with this setup. Keep all four standard screenshot jobs unchanged.
- [x] Run the local checks and push to [PR #39](https://github.com/Malaber/tracy/pull/39). Record the hosted result in the PR description to keep the tested commit unchanged.
