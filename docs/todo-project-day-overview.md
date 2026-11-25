# Project day overview tasks

Scope: improve project visibility and editing for a selected workday in Tracy.

Reported failures: none. The current web and iOS editors do not offer a way to append a timed project session.

- [x] Show the selected day's billable time by project in an expandable overview, including timed sessions and manual project bookings.
- [x] Add previous-week and next-week navigation to the web day picker, and position “Go to today” with the date controls.
- [x] Add an “Add session” action to the web and iOS timed-session editors.
- [ ] Autosave valid web day edits and provide an undo action that restores the previous saved version.

Regression coverage: focused JavaScript/browser tests for project totals, weekly navigation, adding sessions, autosave, and undo; native UI coverage for adding a session on iOS.

Validation: run `.codex/setup.sh`, then the shared Invoke checks that cover JavaScript and iOS UI behavior. Inspect the final diff and keep this batch on its feature branch. No release or deployment is in scope.

## Evidence

- Checklist committed before implementation.
- Project breakdown covers timed sessions, manual allocations, unassigned time, and daily rounding in web and iOS views.
- `.venv/bin/inv check-js` and `.venv/bin/inv check-ios-package` passed.
- Week-jump navigation passed `.venv/bin/inv check-js` (16 tests).
- Web session editing passed `.venv/bin/inv check-js`; the iOS editor passed `.venv/bin/inv check-ios-ui --only TracyUITests/TracyUITests/testAddProjectSessionFromEntryEditor`.
- `.codex/setup.sh` could not reach PyPI for an editable-install build dependency; the preinstalled Invoke and JavaScript dependencies still allowed both focused checks to run.
- Validation results and any remaining limitations will be recorded here after implementation.
