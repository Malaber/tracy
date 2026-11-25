# Project day overview tasks

Scope: improve project visibility and editing for a selected workday in Tracy.

Reported failures: none. The current web and iOS editors do not offer a way to append a timed project session.

- [ ] Show the selected day's billable time by project in an expandable overview, including timed sessions and manual project bookings.
- [ ] Add previous-week and next-week navigation to the web day picker, and position “Go to today” with the date controls.
- [ ] Add an “Add session” action to the web and iOS timed-session editors.
- [ ] Autosave valid web day edits and provide an undo action that restores the previous saved version.

Regression coverage: focused JavaScript/browser tests for project totals, weekly navigation, adding sessions, autosave, and undo; native UI coverage for adding a session on iOS.

Validation: run `.codex/setup.sh`, then the shared Invoke checks that cover JavaScript and iOS UI behavior. Inspect the final diff and keep this batch on its feature branch. No release or deployment is in scope.

## Evidence

- Checklist committed before implementation.
- Validation results and any remaining limitations will be recorded here after implementation.
