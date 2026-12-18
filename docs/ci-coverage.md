# Reproducing Tracy checks

Run `.codex/setup.sh` and `.venv/bin/inv verify` from the repository root.
The browser flow uses a temporary SQLite database, real HTTP requests, a virtual
WebAuthn authenticator and the Chromium revision selected by `package-lock.json`.
The browser clock stays on a Wednesday in Berlin through navigation and reloads.
Authentication and the server clock run normally. Node tests control debounce
timers and explicitly release a blocked save to exercise concurrent edits.

| Area | Automated checks |
| --- | --- |
| Day editor | Browser and API check date jumps, pending edits, undo, checkout correction, notes and revision conflicts. Native tests cover relaunch, session editing, resume and undo. |
| Projects | Create, select, archive, restore, retain historical bookings, append sessions, prepend, switch projects and check in on another project. Test the same overnight switch and daily rounding in JavaScript, Python and Swift. |
| Calculation | Exact and rounded totals, automatic six-hour break threshold, manual deductions, gaps, next-day checkout, live estimates, project allocation and target balance. |
| Calendar and reports | Week, month and year, forecast visibility, settings persistence, holidays, vacation ranges, project summaries and the contents of the downloaded CSV. |
| Accounts and synchronization | Passkey registration, login, rename and removal, admin enrollment, mobile token exchange, conflicts, retries, queued changes across restarts, expired sessions and account deletion. |
| Native presentation | Light and dark accessibility audits, clipping and contrast controls, large text, navigation, reminders and checkout correction. Ten scenes on each of four displays and six Duo hinge positions with an unsaved draft. |
| Deployment | Migration tests, publishing and review configuration checks, both container architectures and the review image job. |

## Native verification

Use the [pinned runtime matrix](ios-27.1-duo-migration.md) and Xcode 27.1.
CI uses `scripts/setup_ios_ci.sh` to verify the SDK and install XcodeGen 2.46.0
by checksum. To reproduce a full run on an isolated iPad with that toolchain,
run the following in a fresh checkout after setup.

```bash
set -euo pipefail
export DEVELOPER_DIR=/Applications/Xcode_27.1.app/Contents/Developer
.venv/bin/inv check-ios-package
.venv/bin/inv build-ios-simulator --for-testing
model='iPad Pro 13-inch (M5)'
python3 scripts/ensure_ios_runtimes.py 27.2 --device "$model"
runtime=$(PYTHONPATH=scripts python3 -c 'from ensure_ios_runtimes import runtime_path
import sys
print(runtime_path("27.2", sys.argv[1]))' "$model")
device=$(xcrun simctl create "Tracy verification" "$model" "$runtime")
trap 'xcrun simctl delete "$device"' EXIT
xcrun simctl bootstatus "$device" -b
xcrun simctl spawn "$device" launchctl disable system/com.apple.PosterBoard
xcrun simctl reboot "$device"
xcrun simctl bootstatus "$device"
xcrun simctl spawn "$device" launchctl print-disabled system | grep -F '"com.apple.PosterBoard" => disabled'
xcrun simctl install "$device" e2e-artifacts/ios-derived-data/Build/Products/Debug-iphonesimulator/Tracy.app
xcrun simctl get_app_container "$device" de.malaber.tracy app
for suite in TracyUITests TracyAccessibilityTests; do
  if [[ "$suite" == TracyAccessibilityTests ]]; then
    xcrun simctl reboot "$device"
    xcrun simctl bootstatus "$device"
    xcrun simctl get_app_container "$device" de.malaber.tracy app
  fi
  .venv/bin/inv check-ios-ui --prebuilt --destination="platform=iOS Simulator,id=$device" \
    --only="TracyUITests/$suite"
done
python3 scripts/verify_ios_results.py --device-id "$device" --build 24B8117 \
  e2e-artifacts/ios-derived-data/Logs/Test/Tracy-*.xcresult
```

Only the disposable UI simulator has wallpaper rendering disabled. The setting
is discarded when the device is deleted. Screenshot jobs retain the normal
simulator configuration. The interaction suite must pass before the device
reboots to give the audits a fresh simulator session with the same UDID.
In an existing checkout, pass only the two result
paths printed by Xcode for this run. Every UI test must run once on the selected
simulator. Only the deliberately low-contrast fixture must produce an expected
failure. CI keeps the test log and result bundle for diagnosis. Inspect the
first failing action and device metadata before changing a deadline.

Use `.venv/bin/inv capture-ios-screenshots --device=ipad-13` or
`--device=iphone-6.3` for local scene checks. The hosted jobs also verify Duo.
Physical-device passkeys, notification delivery, VoiceOver usability, final
visual review and TestFlight installation still need device review.
