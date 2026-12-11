# Verification record

Local verification on October 26, 2026:

- React/TypeScript production build.
- macOS Debug build with Xcode, signing disabled.
- iOS Simulator Debug build with Xcode, signing disabled.
- API test suite on SQLite, including resource ownership, input validation, cookie Origin checks, optimistic concurrency, recurrence, pagination, project deletion, credential scopes/revocation, and account deletion.
- Apple integration tests against the included Postman HTTP simulation, using ephemeral signed RSA ID tokens and an ephemeral ES256 client key. Covers valid native and web sign-in, nonce mismatch, wrong audience/issuer, expiry, bad signatures, replay, provider failure, browser binding, unknown bundle ID, and grant revocation.
- Both MCP transports exercised against the running local API with the official MCP client SDK: tool discovery, create, update, stale-version conflict, complete and delete. Temporary API credentials revoked afterward.
- DigitalOcean specification schema validation. This checks the template's structure, not whether placeholder resources exist in an account.
- Docker production image build and production-mode container smoke test: compiled web assets served, PostgreSQL health verified, HTTPS security headers present, demo login disabled, and unauthenticated REST/MCP requests rejected.
- Initial migration applied to local PostgreSQL 17; `alembic check` reports no schema differences.

Final outcomes:

- 32 API and Apple simulation tests passed on SQLite.
- The same 32 tests passed on PostgreSQL 17.
- The browser workflow passed task creation, editing, persistence after reload, completion, restoration, deletion, project creation/deletion, API-token use and revocation, search, mobile navigation, and a 390-pixel overflow check. No browser page errors were reported.
- Desktop and mobile screenshots were reviewed locally.
- Both MCP transports passed the end-to-end smoke script.

The test runner reports an upstream Starlette deprecation warning about its HTTPX test adapter; it does not affect the passing test results.

Not yet verified: real Apple sign-in, provisioning or distribution to a physical Apple device, App Store/TestFlight submission, DigitalOcean deployment, production DNS/TLS, or restoration of a production database backup. These require the target accounts, credentials and domain.

The Apple simulation was authored from Apple's public token contract and the Orbit integration brief. No owner-published Apple mock was available in a connected workspace, so the fixture is local project-owned test code. Passing it verifies our application against those contract fixtures, not Apple's live service.

## Personal-tool interface update, October 27, 2026

Removed the web promotional landing page, motivational copy, banners, decorative overview panel, and corresponding native copy. New local workspaces start empty. The project instructions now record the personal-tool scope.

Verified the web production build, the browser task/project/token workflow and mobile layout, 22 core API tests, and both macOS and iOS Simulator builds. The ten Apple-provider simulation cases were skipped on this run because the provider simulation was not running; the previous simulated-provider results above remain the most recent authentication integration evidence.

## Task checklists, October 27, 2026

Added task checklists across web, macOS, iOS, REST, and both MCP transports. Completing the parent checks remaining items; recurring successors receive unchecked copies. Checklist writes use the parent version to reject stale changes.

- 34 core tests passed on SQLite and PostgreSQL 17. Ten Apple simulation tests were skipped because the provider simulation was not running; authentication behavior was unchanged.
- Migration tests cover new databases, repeat startup, and backup/adoption of the original unversioned SQLite database with task content and versions preserved. PostgreSQL migration from 0001 to 0002 preserved an existing task, backfilled an empty checklist, and passed `alembic check`.
- Browser workflow passed checklist creation, editing, persistence, completion, restoration, removal, and progress counts, alongside existing task/project/token and mobile checks. No page errors were reported.
- Both MCP transports passed checklist creation, editing, stale-version rejection, completion, and deletion against the local API.
- Web production build and unsigned macOS and iOS Simulator builds passed.
- Checklist editor screenshot was reviewed locally.
- Updated Docker image built successfully. Container checks confirmed compiled web assets, checklist OpenAPI schema, and fresh migrations; local databases and migration backups are excluded from the image.

## Blue theme, quick entry, reminders and push, October 31, 2026

Changed the web and native accent colors and app icons to blue. Added a shared English quick-entry parser, preview controls, task wall times and IANA time zones, reminder offsets, per-device push subscriptions, and a durable reminder delivery loop. The API and MCP expose the same scheduling behavior.

- 58 API and push simulation tests passed on SQLite on October 30; the final PostgreSQL run passed 59 tests including an added parsing case on October 31. The ten Apple sign-in simulation tests were skipped because that separate simulation was not running.
- PostgreSQL migration 0002 to 0003 preserved an existing task and its version, defaulted its time zone to UTC without enabling a reminder, and passed `alembic check`.
- APNs and encrypted Web Push requests ran over real HTTP to the local Postman fixtures. Request logs recorded acceptance, temporary 503 failures, expired-token 410 responses, and permanent 403 failures. Tests verified retries, deduplication, ownership, rescheduling/completion cancellation, active leases and endpoint cleanup.
- The web quick-entry/reminder workflow and existing task/project/token workflow passed, including persistence, manual correction, mobile overflow and notification settings. A separate service-worker contract test verified notification content and task-link construction with simulated browser APIs. Browser-injected notification display could not be established in headless Chromium, so OS notification display is not claimed.
- Both MCP transports passed discovery, parsing, timed task creation, reminder edits, checklist changes, conflict handling, completion and deletion.
- Final macOS Debug and iOS Simulator builds passed with signing disabled. Native UI interaction and live APNs registration remain unverified.
- Web production build and Docker image build passed. An isolated container verified fresh migrations, time-zone data, push dependencies, the service worker, manifest and icons, and absence of local databases/backups.
- Blue desktop, mobile, quick-entry and reminder editor screenshots were reviewed. Temporary browser-test tasks were removed.

Live Web Push, Apple push, Apple sign-in and DigitalOcean deployment remain pending credentials and deployment. Provider simulation acceptance does not prove notification display on a device. See [reminder setup](reminders.md) for activation and delivery limitations.

## Native iOS interaction, October 31, 2026

Ran `bash scripts/test-ios.sh 6DEF783D-47A6-4469-BAF1-A793A86AC64E` on the iPhone 18 Pro simulator with iOS 27.2. The full XCTest UI workflow passed in 57 seconds against an isolated SQLite backend:

- Temporary development session entered through the native login form, stored in Keychain, and restored after app relaunch.
- Quick entry extracted Friday at 15:00 and an at-due-time reminder, then persisted those values through the API.
- Search found the created task; editing preserved its title and changed its description and reminder to 15 minutes before.
- Completion changed the native control to Restore and persisted `completed=true`.
- Enabling notifications without APNs configuration displayed the expected message while keeping Settings open.
- Removing the local session returned to login; teardown deleted the test task and revoked the session. The script stopped the backend and removed its isolated database.

Testing exposed and fixed stale task/project editor selection and error alerts dismissing the active sheet. The server URL field now disables correction/capitalization, and Settings has an explicit accessibility label. Simulator UI runs use ad hoc signing so Keychain entitlements are present; earlier unsigned build checks did not establish runtime sign-in behavior. The shared changes also passed a macOS Debug compile.

Result: `apple/DerivedData-iOS/Logs/Test/Test-Tasks-iOS-2026.10.31_22-54-48--0400.xcresult`. This verifies local native UI and API integration, not live Apple authentication, physical-device provisioning, or APNs delivery.

## Code review fixes, November 6, 2026

Fixed the High and Medium findings from a full code review: open sign-up, the shared rate limit behind a proxy, the chunked body limit bypass, one task stopping all reminders, ended sessions trapping native users, unresolvable version conflicts, MCP path traversal, the Q shortcut replacing an open editor, past reminders firing, unreadable stored tasks, recurrence drift, cold-launch notification taps, stale assets after a deploy, skipped provider tests, tests touching the development database, and native actions dropped while busy.

- 96 API tests passed on SQLite and on PostgreSQL 17, with none skipped. Apple sign-in and push delivery now run against in-process fake providers over real HTTP. The Apple and push tests also passed against the Postman mock scripts run directly with Node, not through the Postman CLI.
- `alembic check` reported no differences on SQLite and PostgreSQL 17, through revision 0004. The OpenAPI snapshot is now compared by a test.
- Nine browser tests passed against the built web app, including new regressions for shortcuts, conflicts, ended sessions and refused accounts. Both MCP transports passed the smoke script, and a crafted task ID no longer reaches other routes.
- The production image ran behind real Caddy through Compose, on a loopback port: migrations reached 0004, requests with spoofed `X-Forwarded-For` values shared one limit, a second client kept its own limit, a 5 MB chunked request received 413, and caching headers were correct. Production startup refused an empty or placeholder `ALLOWED_APPLE_ACCOUNTS`. A chunked 30 MB request to the API process directly received 413 with memory unchanged.
- macOS Debug and iOS Simulator builds passed. Four iOS UI tests passed on an iPhone 18 Pro simulator, covering a session ended on activation, sign-out and local removal with push enabled, and a conflict that keeps the draft.
- Two one-off simulator checks compared fixed and previous code. A notification delivered with `simctl push` and tapped while the app was not running opened the task only with the fix. A swipe to complete during a slowed refresh took effect only with the fix.

Not verified: `do-connecting-ip` on a real App Platform deployment, the updated GitHub Actions workflow on GitHub, live Apple sign-in, live APNs or Web Push, and physical devices.

## Remaining review fixes, November 6, 2026

Fixed the Low findings from the same review: unhandled server errors on bad input, repeated native date formatters and push registrations, full task downloads on every poll, unbounded expired data, label filter case, project PATCH resetting color, inconsistent configuration parsing, the service worker's notification click, Upcoming grouping across years, a garbled heading after a project is deleted elsewhere, the UTC time zone picker, API docs in production, session listing and revocation, Host-based origin trust in development, dead code, stale documentation, and the size of `web/src/main.tsx`.

- 108 API tests passed on SQLite, with one PostgreSQL-only test skipped, and 109 passed on PostgreSQL 17. The Apple and push tests also passed against the Postman mock scripts run directly with Node.
- 16 browser tests passed against the built web app, and both MCP transports passed the smoke script.
- The production image ran behind real Caddy through Compose: the API schema was not served, MCP rejected missing and invalid tokens, `/%00` returned 404, and the background worker logged no failures on PostgreSQL.
- macOS Debug and iOS Simulator builds passed, and six iOS UI tests passed on an iPhone 18 Pro simulator.
- A one-off simulator check counted push registrations across seven refreshes: one with the fix, six with the previous code.

Not verified: the purge running on its hourly schedule in a long-lived process (tests call it directly and it ran once at startup), the macOS app's interface, and everything listed as not verified in the previous section.

## Sign-in screen and authentication, November 7, 2026

The Mac and iPhone sign-in screen now asks the server which methods it offers, as the web does, instead of always requesting an Apple challenge. Development servers offer **Open local workspace** to the apps through a new native route. Development sign-in answers only this computer, and production cookies use the `__Host-` prefix. [Authentication design](authentication.md) records the reasoning.

- 130 API tests passed on SQLite with one PostgreSQL-only test skipped. New tests cover development sign-in being off by default, refused from other addresses and from any request with an Origin header on the native route, honoring the proxy-reported address, issuing a full native session, and the production cookie name and attributes.
- macOS Debug and iOS Simulator builds passed. Seven iOS UI tests, including a new local workspace sign-in and sign-out test, passed twice in a row on an iPhone 17 simulator with iOS 27.2 against an isolated backend.
- Manual simulator checks against a backend with this code: a new server, local workspace sign-in creating one `native` session, a session revoked on the server returning to the card with an inline message and the saved server's options, an unreachable server, and dark mode.
- The built web app signed in to the local workspace against the same backend.

Testing found and fixed three problems in the first version of the new screen: the server field had no VoiceOver label, a scroll view swallowed taps made just after typing, and re-centering the card while the keyboard was up sometimes stalled the interface.

Not verified: real Sign in with Apple on either platform, which needs the Apple Developer configuration; the macOS sign-in screen interactively, which shares the iOS view code but was only compiled; and PostgreSQL for the new tests.

## Smarter notifications, November 12, 2026

Added notification actions (Complete, Snooze, Tomorrow), server-side snooze delivered to every device, project grouping, Time Sensitive urgency by priority, relevance scores, badges, replacement of earlier notifications for the same task, background pushes that remove notifications for tasks finished elsewhere, an optional morning summary and overdue follow-up, App Intents for Siri and Shortcuts, a notification service extension that tags pushed reminders with the task's entity (iOS 27 `appEntityIdentifiers`), and AlarmKit alarm-style reminders on iPhone. The Apple apps now require iOS 27 and macOS 27. See [reminders](reminders.md).

- 147 API tests passed on SQLite with one PostgreSQL-only test skipped. 16 new tests cover snooze validation and delivery, snooze clearing, overdue follow-ups once per occurrence, summaries at local time across DST and skipped when empty, APNs payload keys and headers, the Time Sensitive setting, armed-alarm suppression per device, and background sync pushes, including after deletion. The in-process fake APNs provider and the Postman mock script now reject invalid interruption levels, relevance scores and background push formats.
- Migration 0005 upgraded, backfilled delivery keys in the format the delivery loop uses, downgraded and upgraded again on SQLite. Ruff and the OpenAPI snapshot are current.
- 18 browser tests passed against an isolated backend, including new tests for the snooze menu, notification settings persistence, and the service worker's actions, badge and stale-notification removal with simulated browser APIs.
- iOS Simulator and macOS Debug builds passed with no warnings, including both notification service extensions. All 7 iOS UI tests passed on an iPhone 17 simulator with iOS 27.2, including new checks for the Alert picker and saving the morning summary setting. The tests now dismiss the simulator's own "Save Password?" sheet, which covered the app after the token was typed. A refresh that waited on notification and alarm calls kept the task list busy; that work now runs separately.
- The simulator's system log showed the notification service extension registered with the system.

Not verified: notification display, actions, extension entity tagging and badge on a device or simulator (the permission prompt did not appear in the simulator and automated input stopped registering), AlarmKit alarms ringing, Siri acting on notifications or alarms, the Time Sensitive capability with real provisioning, live APNs and Web Push, PostgreSQL for migration 0005, and the MCP smoke script for the new `snooze_task` tool.

## Code review fixes on the rebuilt web app

Fixed the findings from a full code review, on top of the rebuilt web app and Personal Command support. The review itself covered the code before that rebuild. Each web finding was then rechecked against the rebuilt app and fixed there, or dropped where the rebuild had already fixed it. `contract.py`, `events.py`, `search.py` and the rebuilt web code as a whole have not had a review of their own.

- 155 API tests passed on SQLite, with one PostgreSQL-only test skipped, and 156 passed on PostgreSQL 17, with none needing a running simulation. Apple sign-in and push delivery run against in-process fake providers over real HTTP. The Apple and push tests also passed against the Postman mock scripts run directly with Node, not through the Postman CLI.
- `alembic check` reported no differences on PostgreSQL 17 through revision 0005. A test now compares the OpenAPI snapshot with the running API.
- 18 browser tests passed against the built web app in six consecutive runs, on a heavily loaded machine. 27 parser unit tests passed, and both MCP transports passed the smoke script. A crafted task ID no longer reaches other routes.
- The production image ran behind real Caddy through Compose, on a loopback port. Migrations reached 0005, requests with spoofed `X-Forwarded-For` values shared one limit, a second client kept its own limit, a 5 MB chunked request received 413, caching headers were correct, the API schema was not served, MCP rejected missing and invalid tokens, `/%00` returned 404, and the background worker logged no failures on PostgreSQL. Production startup refused a standalone server with no `ALLOWED_APPLE_ACCOUNTS`, and accepted one inside the shell without it.
- macOS Debug and iOS Simulator builds passed, and six iOS UI tests passed on an iPhone 18 Pro simulator, covering a session ended on activation, sign-out and local removal with push enabled, a conflict that keeps the draft, a task in UTC, and ending another device's session.
- Three one-off simulator checks compared fixed and previous code. A notification delivered with `simctl push` and tapped while the app was not running opened the task only with the fix. A swipe to complete during a slowed refresh took effect only with the fix. Across seven refreshes, the app registered for push once with the fix and six times without it. These ran before moving onto the rebuild, whose Apple code is unchanged.

Not verified: `do-connecting-ip` on a real App Platform deployment, the updated GitHub Actions workflow on GitHub, sign-in through a real Personal Command shell, live Apple sign-in, live APNs or Web Push, physical devices, the macOS interface, and the hourly purge in a long-lived process (tests call it directly and it runs once at startup).

## Merging the rebuilt web app with notifications, links and the agent, November 17, 2026

`dev` had rebuilt the web app (offline replica, live updates, Personal Command shell support) while this branch added smarter notifications, links, the Flesh out agent, the API reference page and the Clean design. Where both rebuilt the same files, dev's version was kept. This branch's web features were moved into the rebuilt app: links and Flesh out in the task detail, links in the project editor, the alert style and a snooze note in the task detail, Snooze in the task menu, notification preferences and an API reference link in Settings, and Complete and Snooze actions, badge and stale-notification removal in the service worker. The Apple apps keep this branch's features and return to the Glassive tokens, matching the web app. The in-app checkmark was removed from the web sign-in and sidebar, as AGENTS.md asks.

Both branches numbered migrations 0004 and 0005 differently. The chain is now 0004 recurrence anchors, 0005 notifications, 0006 links, 0007 agent runs and 0008 the shell user id. A database created on the shell's branch is recognized and restarted after 0003; 0004 and 0008 skip columns it already has. `/resolve` and `/references` follow the app contract's shape, and `/references` also returns stored links. The schema moved to `/api/v1/openapi.json` for the shell manifest too, and `/docs` redirects to `/docs/` so the page's relative asset URLs work under `/apps/tasks/`.

- 238 API tests passed on SQLite with one PostgreSQL-only test skipped, and 239 passed on PostgreSQL 17. `alembic check` reported no differences on SQLite and PostgreSQL 17. Databases created at the shell branch's 0004 and 0005 upgraded to 0008 and matched the models.
- 30 browser tests passed against the built web app, including a new test for links, alert style, snooze, notification settings and the API reference. 49 web unit tests passed. Both MCP transports passed the smoke script.
- macOS Debug and iOS Simulator builds passed.
- Testing found that posting open tasks to the service worker on every change crashed headless Chromium once the rebuilt app installs its worker at startup. The message is now sent only with notification permission, and only when the list or badge changes.

Not verified: iOS UI tests on a simulator, live push and alarms, sign-in through a real Personal Command shell, and the GitHub Actions run.

## Task view and the Clean design on dev, November 19, 2026

The local `claude/code-review-fixes` branch had the Clean design, and dev had links, Flesh out, the rebuilt web app (with the Glassive look) and, since version 0.2.0, multi-select. This branch starts from dev and brings Clean back:

- Web: `clean.css` and `clean-bridge.css` give the Glassive variable names Clean values, so the rebuilt app draws in Clean. Medium priority, the open row and multi-selected rows use Clean's blue.
- Apple: `Clean.swift` replaces `Glassive.swift`, and the views use the Clean colors again, including dev's unreachable-server banner.
- The task view is now a large view with the task's content on the left (title, description, checklist, links, Flesh out) and its details on the right (project, date, priority, labels, reminder). It saves as you edit. On the web it opens over the list on screens 700px and wider and moves between tasks with J/K or its arrows. On macOS and iPad it is a large sheet with two columns, and on iPhone the details follow the content. Adding a task still uses the add form.
- Multi-select is dev's own. An earlier port of it on this branch was replaced by dev's when merging.

Results after merging dev at ca79875:
- Web: typecheck clean, 49 unit tests passed, and 31 browser tests passed. The integrations and scheduling specs were updated because the task view is now a dialog.
- iOS UI tests on iPhone 17 (iOS 27.2): 8 of 8 passed. Two were rewritten for the new view: edits save as you type and keep another device's change, and the time zone shows in the details.
- iPad Pro 13-inch, before the merge: the task view test passed in two columns. `testQuickEntryAndPersistence` failed at "Use details and edit" in the add form, which this change does not touch; it passes on iPhone.
- macOS Debug build passed. The Mac app was not run, because a test build shares the installed app's settings and sign-in.
- `scripts/test-ios.sh` takes `TASKS_TEST_PORT` when another worktree's run holds port 8002.

## Siri, Spotlight and on-screen tasks, November 19, 2026

Added the Add Task and Move Task to Space intents, Snooze Task until a time, a project entity, Spotlight indexing of tasks as App Intents entities, on-screen task annotations, and Siri donations for completing and snoozing in the app. See [reminders](reminders.md).

- iOS Simulator and macOS Debug builds passed with the iOS 27.2 SDK (Xcode 27.2).
- `testSiriAddsFindsAndMovesATask` (AppIntentsTesting) passed on its own in 30 seconds. It ran Add Task with "tomorrow at 3pm" in the title and got the right date, time and space. A Spotlight query for "dentist forms" found the task, the Upcoming row was reported as an on-screen entity, Move Task sent it to Work, and a second Add Task joined the Work space.
- In the full UI suite, five tests passed. Three tests, including the Siri test on a second run, finished their steps without an assertion failure and then went over the 3-minute limit in `tearDown`, which cleans up through the test backend. The Mac's load average was between 14 and 79 at the time, with XProtect and the Spotlight indexer using most of the CPU.
- Rerun an hour later, those three passed: quick entry in 66 seconds, select several in 55, and the Siri test in 30, each with `tearDown` under a second. All eight UI tests have now passed.

Not verified: all eight UI tests in a single run, Siri AI's natural language requests (they need the iOS 27.3 Developer Preview and an Apple Intelligence device), Spotlight search results on a device, and donations showing up as Siri suggestions.

## Reminders schema for Siri, November 19, 2026

Tasks now follow Apple's reminders schema domain, so Siri can offer the app for requests that name no app, such as "Remind me to take out the trash". Tasks are reminder entities, projects and both Inboxes are list entities, and the app has Create Reminder, Update Reminder, Delete Reminders and Create List intents. Add Task also gained "Remind me in Tasks" phrases. See [reminders](reminders.md).

- iOS Simulator and macOS Debug builds passed with the iOS 27.2 SDK, with no warnings. The built metadata lists every schema intent and entity under the `reminders` domain.
- `testReminderSchemaCreatesChangesAndDeletesTasks` (AppIntentsTesting) passed in 24 seconds. Create Reminder saved the title, Work Inbox, note, tag, flag (priority 1), link, due time with a reminder at that time, and a weekly repeat. Create List made a project, and a reminder created in it landed there. Update Reminder renamed the task, cleared the flag, moved it to the Personal Inbox and completed it. Delete Reminders deleted a task.
- `testSiriAddsFindsAndMovesATask` also passed, now including a task added with a separate due time that reminds at that time.
- The full iOS UI suite passed in a single run: all ten tests.

Not verified: Siri offering the app in its list for "Remind me to..." (it needs a device with Siri AI), Siri filling the schema parameters from speech, and the Shortcuts app showing the schema intents.

## Completing the API and MCP tools, December 2, 2026

Added what integrations such as Notebook's checkbox-to-task flow were missing, on both REST and MCP: creating up to 100 tasks in one request (`POST /tasks/create`, MCP `create_tasks`), reopening a task (`POST /tasks/{id}/reopen`, MCP `reopen_task`), listing labels with counts (`GET /labels`, MCP `list_labels`), and a `due_after` filter (`GET /tasks`, MCP `list_tasks`). MCP tools that take a task or project id now also accept its `pc://tasks/...` ref.

- `pytest`: 275 passed, 1 skipped. New tests cover per-task results, retries with chosen ids, another account's id, request validation, reopen with and without undo, label counts by space, and date bounds, over REST and MCP.
- `ruff check` and `ruff format --check` clean. `docs/openapi.json` regenerated.
- `scripts/check_mcp.py`, extended for the new tools, passed over stdio and HTTP against a test backend on port 8011 with a temporary SQLite database.

Not verified: PostgreSQL (tests ran on SQLite), and the apps, which do not use the new endpoints yet.

## Centered empty state on Mac and iPad, December 2, 2026

The "No tasks", "Nothing found" and "Search tasks" placeholders sat left of center in the task column on macOS, because the column stacks from the top left and the placeholder took only its own width. They now take the column's width and sit centered near the top, as on the web.

- macOS Debug build and the app on marvin-01, checked against the Inbox with no tasks (see the PR for the result).

Not verified: iPad, and the iOS UI tests.

## Narrow Mac window shows the tasks, December 2, 2026

On the Mac, a window narrower than 720 points now hides the sidebar and shows the task list across the window, as Todoist does. The sidebar button still opens the sidebar, and picking a list there closes it again. Widening the window brings the sidebar back. The task column also has a minimum width, so the sidebar can no longer squeeze it out. iPad and iPhone are unchanged: iPad already shows the tasks first, and iPhone uses tabs. The web app switches to its phone layout at narrow widths.

- macOS build in CI and on marvin-01 (see the PR for results).

Not verified: UI tests for the Mac app (there are none), and window widths near the 720-point boundary while the sidebar is open.

## Mac sidebar and empty list polish, December 4, 2026

The Personal and Work switch in the Apple apps is now drawn to match the web's: a quiet track with a raised segment instead of the system segmented control. On Mac it is pinned above the sidebar lists. Add project is a plain sidebar row, project icons use the `number` symbol, an empty Labels section is hidden, and the task list's background runs under the Mac toolbar. An empty list says what it means ("Nothing due today.") and on Mac offers an Add task button.

- macOS Debug build (Xcode 27, `CODE_SIGNING_ALLOWED=NO`) succeeded on a Mac, and the app ran against a local backend. Screenshots showed the switch spanning exactly the width of the selected sidebar row, the toolbar and task list as one surface, and the Add task button.
- A fresh review of the diff found no compile problems. Its findings (an ambiguous Add task button in an iOS UI test, the whole workspace animating on a space change, VoiceOver semantics) were fixed.

Not verified: clicking between Personal and Work and the Space switch in the project editor, because screen control was not available; the final Add task button color (system accent) after the last change; light mode; iOS and iPad builds, layout and UI tests.

## Voice task creation, December 4, 2026

A microphone button next to Add task on web, Mac and iPhone. Speech becomes a transcript (on device with SpeechAnalyzer in the Apple apps; ElevenLabs Scribe v3 or OpenAI through `POST /voice/transcribe` on the web), the server turns the transcript into draft tasks with Claude (`POST /voice/parse`, MCP `parse_tasks`), and a review sheet lets the user edit titles and drop drafts before they are created.

- API: `tests/test_voice.py` (11 tests) with a fake model and a mocked transcription service: drafts are cleaned of fields the API would refuse, projects are limited to the caller's, the drafts go straight into `POST /tasks/create`, refusals and service errors map to short messages. The full API suite, ruff and the OpenAPI snapshot pass.
- Web: build and unit tests pass, including `tests/unit/voice.test.ts`. Five Playwright tests in `tests/voice.spec.ts` replace the microphone and the voice endpoints and pass against a temporary backend: record, review, untick and rename, add; a 503 falls back to typed text; Esc cancels without uploading; a denied microphone; no button without a transcription service.
- Apple: macOS (`CODE_SIGNING_ALLOWED=NO`) and iOS Simulator builds succeed on a Mac with Xcode 27. The UI test `testVoiceDraftsAreReviewedBeforeAdding` passes through `scripts/test-ios.sh` on a throwaway simulator, using the `-voice-stub` launch argument for a fake transcript and parse.

Not verified: a real microphone in any client, on-device transcription accuracy and the speech model download, the permission prompts on a real iPhone or Mac, real ElevenLabs or OpenAI transcription, parsing with a real Anthropic key (prompt quality on long rambles is untested), Safari's `audio/mp4` recording, recordings over a minute, and the Mac review sheet by eye. Xcode warns that the microphone permission call is deprecated; the replacement is not yet usable from Swift.

## Stacked checkmark app icon, December 7, 2026

Replaced the blue checkbox app icon with the red-orange stacked checkmark from `design/app-icon/task-stack.svg`, the same art in light and dark (only the ground behind it changes). `design/app-icon/task-stack.mjs` writes the Icon Composer bundle, flattened SVGs, 1024 PNGs, `web/public/favicon.svg` and the 192 and 512 web icons. The favicon is the art alone on a transparent background.

- Checked: the generator runs; the light and dark grid renders, tiles and favicon (on light and dark tab colours) were inspected as PNGs; web production build.
- Not verified: the Xcode build and the system's Liquid Glass render of `AppIcon.icon` in Icon Composer, the Home Screen, Dock and Clear and Tinted appearances. Those need a Mac.

## Checklist book app icon, December 8, 2026

Replaced the stacked checkmark with a full-face planner cover holding two checked task lines: red in light (`design/app-icon/tasks-book-light.svg`) and charcoal with red marks in dark (`tasks-book-dark.svg`). Each drawing brings its own background. `design/app-icon/tasks-book.mjs` replaces `task-stack.mjs` and writes the Icon Composer bundle (one layer per appearance, the other hidden with `hidden-specializations`), flattened SVGs, 1024 PNGs, `web/public/favicon.svg` and the 192 and 512 web icons. The favicon is a squircle crop that switches between the two drawings with `prefers-color-scheme`.

- Checked: the generator runs; the light and dark grid renders, tiles and favicon at 64 and 32 px were inspected as PNGs; web production build.
- Not verified: the Xcode build and how Icon Composer and the system read `hidden-specializations` (the key comes from third-party documentation of the `.icon` format, not Apple's), the Home Screen, Dock and Clear and Tinted appearances. Those need a Mac.

## Lists and headings, December 7, 2026

Lists (packing, meeting prep, gifts) are projects with `kind: "list"`, shown in their own Lists section on web, Mac and iPhone, each with a pie that fills as items are checked. List pages keep checked items in view, and Uncheck all resets them. Headings group tasks in any project or list, with a "..." menu to rename or delete and an add per heading. Migration `0010` adds `projects.kind`, the `headings` table and `tasks.heading_id`. MCP has `add_heading`, `update_heading` and `delete_heading`, and task and project tools take `heading_id` and `kind`. Siri's Create List makes a list, and reminder sections map to headings.

- API: `tests/test_lists.py` (heading rules, bulk moves, deletes, privacy, a heading deleted on another device) and a new MCP test pass with the full suite, ruff and the OpenAPI snapshot. The migration upgrades, downgrades to 0009 and upgrades again on SQLite with foreign keys on and a sent reminder in the database, and keeps that reminder's record (`test_0010_keeps_reminder_deliveries_with_foreign_keys_on`). A first version rebuilt the tasks table, which deleted those records and would have resent recent reminders.
- Web: build and unit tests (62, including `tests/unit/headings.test.ts`) pass. The full Playwright suite (40, including `tests/lists.spec.ts`) passes against a temporary backend.
- A fresh review of the diff found no serious problems. Its findings (a task saved under a heading deleted elsewhere was refused, Undo after a move lost the heading, the web replica ordered the space and heading rules differently from the server) were fixed.
- Apple: macOS (`CODE_SIGNING_ALLOWED=NO`) and iOS Simulator builds succeed in CI and on a Mac with Xcode 27. On a throwaway simulator, the full iOS UI suite passes (12 of 12), including the new `testListKeepsCheckedItemsUntilUncheckAll` and the Siri schema test, which now creates a list and files a reminder under a heading. Screenshots showed the pie one third full in Browse and a checked item crossed out under its heading.

Not verified: the Mac app by eye or by UI test, iPad, Siri sections on a device, offline replay of heading changes, and reordering headings (the API takes `position`; no app offers it yet). A checked recurring item whose next occurrence exists is hidden in lists, left out of the pie and skipped by Uncheck all (tasks now return `successor_id`).

A second review found and fixed: the migration above; a queued move merged into an earlier change still carrying the old heading (the server refused it, and a new task could be lost); Uncheck all reopening recurring items and leaving two open copies; Flesh out being offered `add_heading`, `update_heading` and `uncheck_list`; a heading id replayed into another project; a heading and a space that disagree; "open tasks" wording for lists in summaries, embeds and the list toolbar; Siri suggesting headings from the other space first.

## Release builds for TestFlight and the Mac, December 7, 2026

`scripts/apple-release.sh` archives the iPhone app for TestFlight and the Mac app for Developer ID, with the `com.westley.tasks` bundle ids. Setup is in `docs/apple-release.md`.

- iOS 0.3.0 (129) from the v0.3.0 tag uploaded to App Store Connect ("Westley Tasks") with the API key, from marvin-01.
- macOS 0.3.0 (129) exported with Developer ID, notarized (Accepted) and stapled; `spctl` reports "Notarized Developer ID". Installed in `~/Applications` on marvin-01, where it kept the server URL.
- The placeholder bundle ids were replaced with `com.westley.tasks` everywhere, Debug builds included.

Not verified: TestFlight processing and install on a phone, the release script on the second Mac, and signing in to the released Mac app (it has no Sign in with Apple).

## Old build cleanup, December 7, 2026

`scripts/clean-builds.sh` removes older Tasks archives, stale DerivedData, build output in other worktrees, stray app copies and old start.sh logs, keeping the newest build. `scripts/start.sh` now runs it after building.

Verified on the owner's Mac: a dry run, then a real run that removed three empty Xcode DerivedData folders and build output in two idle worktrees (355 MB). It kept the 0.3.0 (122) archives, the marked release worktree, the main checkout's builds and `~/Applications/Tasks.app`. Archive selection was also checked with a dry run against made-up archives under a temporary home folder: older build numbers were listed for removal per app, across the old and new bundle ids, and other apps' archives were left out.

- Web production build and unit tests.
- New browser test `web/tests/appearance.spec.ts` against a temporary SQLite backend: Dark overrides a light system and survives a reload, and System follows a system change again.
- Screenshots of Today and the task detail in dark mode reviewed.

Not verified: the macOS and iOS builds (no Xcode in the cloud; CI builds both), how the picker looks in native Settings, and dark mode on a physical iPhone.

## Task history and progress figures, December 7, 2026

Phase 0 of the deep think plan: the app now records how tasks change, so a baseline exists before any planning feature ships. Nothing in the interface changes.

- Migration 0011 adds `task_events` (one row per created, completed, reopened, rescheduled, snoozed, edited or deleted task, with old and new values, the task's project and space, and the client), `tasks.push_count`, and `planning_settings.phase` (0 to 3).
- Events are written in the same transaction as the change, in the API's task routes, so web, Apple, Siri, MCP and the agent are all covered. The client comes from the credential (an agent run is always `agent`) or an `X-Tasks-Client` header (`web`, `apple`, `siri`, `voice`, `mcp`); the MCP server sends `mcp`.
- Tasks moved by a project's space change, a project delete or a heading delete get an "edited" event too.
- A push is a due date moved to a later day. Adding, removing or bringing a date forward is recorded but not counted. Descriptions are recorded only as changed, and checklist ticks are not recorded.
- New endpoints: `GET /api/v1/progress`, `GET /api/v1/tasks/{id}/events`, `GET` and `PUT /api/v1/planning/settings`. New MCP tool: `get_progress`.

Verified in the cloud:

- API suite on SQLite (ruff, format check, pytest), including new tests for push counting, every event kind and source, bulk edits, recurring successors and undo, progress figures by space, the phase setting, stale versions recording nothing, and privacy between accounts.
- Migration 0011 upgrade and downgrade on SQLite with foreign keys on: existing tasks keep their versions and reminder deliveries survive.
- MCP over HTTP in process: `get_progress`, and changes made through MCP recorded as `mcp`.

Not verified: PostgreSQL, the migration on the owner's real `api/tasks.db` (back it up to `api/.backups/` first), `scripts/check_mcp.py` against a running backend, and the web and Apple clients sending `X-Tasks-Client` (they do not yet; their changes are recorded as `web` and `apple` from the credential, Siri as `apple`).

## Goal fields, plan drafts and follow-up tables, December 7, 2026

Schema for phases 1 to 3 of the deep think plan. Routes and interfaces come from their own branches.

- Migration 0012: projects get `outcome`, `why`, `state` (active, someday, dropped; null for a plain project), `final_task_id` and `next_task_id`; tasks get `cue`, `effort_minutes` and `origin`; new `plan_drafts` table. Setting an outcome or final task on a plain project makes it an active goal, unless the same request sets the state. The final task and next step must be tasks of that project, and are cleared when the task is deleted or moves out. Empty planning text clears a field.
- Migration 0013: `notification_settings.checkin_time` and `followups`, a `followups` table, and `agent_runs.mode`, `proposal` and `proposal_status`.
- All new columns are plain and nullable (or have a server default), added in place on SQLite without rebuilding `tasks` or `projects`.

Verified in the cloud:

- API suite on SQLite, with new `tests/test_goals.py` (goal state rules in both spaces, task membership checks, clearing on move and delete, task planning fields and their history, recurring successors keeping the cue).
- 0012 and 0013 upgrade and downgrade on SQLite with foreign keys on and existing rows in every touched table; reminder deliveries survive. A new test compares the migrated schema with the models.

Not verified: PostgreSQL, and the migrations on the owner's real `api/tasks.db` (back it up first).

## Deep think plans on macOS and iOS, December 7, 2026

Phase 2 of the deep think plan in the shared `apple/Tasks` code, matching the web (docs/deep-think-ui.md in the web PR). Everything shows only when `GET /api/v1/planning/settings` returns phase 2 or more; below that the apps look as before.

- Today starts with a Next steps group: each active goal's next step with a goal line (goal name and why), not repeated below. Waiting tasks (label `waiting`, any case) stay out of Today, which ends with an "N waiting" row that opens the label. They also leave the app badge.
- A goal's page shows the pie and "3 of 9 done", then "2 left, then: <final task>", "Last step: ...", "All done", with Done when and Why lines and a pill for someday or dropped goals. The final task sorts last and shows a Final chip.
- Completing a step of a goal shows "<Goal>: 4 of 9 done. Next: <step>" for 7 seconds, with Undo.
- Rows show the cue and, for open tasks pushed back 3 or more times, "Pushed N times". Task detail has a Cue field and a Stuck section (Split it, Draft the message, Set a time limit) whose proposal can be edited, then accepted or discarded. The row menu has Stuck..., Make next step and Make final task. Flesh out shows only its own runs.
- Settings has a Planning choice (History only, Goals in Claude, Plans in the app, Follow-ups). The project editor has a Goal choice with Done when and Why.
- The apps send `X-Tasks-Client`: `apple`, `siri` from App Intents and `voice` for voice capture.
- New UI test `testGoalNextStepLeadsTodayAndCompletionSaysWhatIsNext`.

Verified: CI's macOS and iOS Simulator builds (see the PR). A fresh review of the diff for compile and logic errors.

Not verified: running either app, the new UI test (needs `scripts/test-ios.sh` on a Mac with a backend that has migrations 0012 and 0013), the Stuck flow against a real model, VoiceOver, iPad layout, and how the Next steps group and completion line look on a Mac.

## Deep think follow-ups, December 7, 2026

Added Phase 3 follow-ups: start checks, stuck, almost done and a daily check-in, with notification answers on Apple and web, back-off after 3 unanswered in a row, and check-in time and per-kind settings. Built on the schema branch (migration 0013 holds the `followups` table and settings columns).

- API: 19 new tests in `api/tests/test_followups.py` with the in-process APNs fake: each kind's timing and text, phase gating, a follow-up replacing the reminder at the same moment (including ticks up to a day later), stuck at 09:00 for date-only tasks and once per 3 pushes, almost done only after a step is done and dropped when no longer true, check-in counts per space, answers (done, not_today, started, opened, ownership, refused answers, first answer stands), pause after 3 ignored, the one-time paused note on every device, resume, and settings that keep follow-up fields when an older client saves. Full API suite: 348 passed, 1 skipped. OpenAPI snapshot regenerated.
- Web: production build, and 71 unit tests including new service worker tests for follow-up buttons, answers, the failure fallback and opening Today for a check-in.
- A separate review of the diff found and fixed: a replaced reminder going out 2 hours later, an earlier stuck follow-up suppressing a start check, the paused note reaching only one device, almost done firing on a freshly planned goal, resume alone turning a kind on, and later answers overwriting the first.

- CI on PR #41: API, web (including Playwright) and Apple jobs passed; the Apple job builds the macOS and iOS Simulator apps with Xcode 27.2.

Not verified: the Apple changes were not run, the iOS settings UI test was not run, live Web Push and APNs delivery of the new categories and actions (APNs credentials are not set up), how many buttons each browser shows, and the web settings layout in a browser. The Apple settings screen saves `checkin_time` and every kind's on/off from its loaded copy, so a stale screen can undo a change made on another device, as it already can for the summary settings. Several follow-ups of one kind sent at the same moment count separately toward the pause.

Not verified: removal of stray app copies (none existed), removal of real older archives (none existed), and `scripts/start.sh` calling the script end to end.

## Stale app copies in Spotlight, December 8, 2026

Spotlight still listed four Tasks apps after the first cleanup: the installed app, an old Debug build in the main checkout's `apple/DerivedData`, and two iOS Simulator builds (shown as broken icons) in `apple/DerivedData-iOS` and Xcode's own DerivedData. The first script skipped DerivedData folders and the main checkout. Now build folders are named `*.noindex` so Spotlight skips them, the script removes old-named build folders everywhere, Xcode's Tasks DerivedData, and every other Tasks app copy that Spotlight or LaunchServices knows about, and a build phase on both app targets runs it after every build.

Verified on the owner's Mac: the real run freed 800 MB and removed eight stale LaunchServices records. Afterwards `mdfind` lists only `~/Applications/Tasks.app` and the two 0.3.0 (122) archives, which Spotlight did not show as apps before either. A macOS Debug build with `xcodebuild` into `apple/DerivedData.noindex` ran the build phase, the background cleanup finished after the build and kept the new build, and the new `Tasks.app` did not appear in `mdfind`.

Not verified: the build phase from the Xcode app itself, during an archive, or in CI (it exits when `CI` is set); the iOS Simulator build path through `start.sh` and `test-ios.sh`; and the Launchpad view itself, which was checked through `mdfind` only. The release worktree is still marked to keep its builds, so its four registered app copies remain until the mark is removed.

## Hosting on DigitalOcean with the database in a Space, December 8, 2026

App Platform spec for `awestley/tasks-app` on `main`, SQLite kept in a Space by Litestream 0.5.19, a lease that hands the database from one container to the next, `scripts/upload_database.py` for moving existing data, and Sign in with Apple in the apps without a Services ID (`apple_native_enabled` in `/auth/config`).

- 14 tests in `api/tests/test_replica.py`: first start, a confirmed copy becoming the source, waiting for the old container to release its copy, failing the handover when the old one cannot finish sending, not waiting for a stopped container, a container that fails before confirming losing nothing, pruning old copies, starting from an uploaded database and keeping it until confirmed, the old container taking the lease back, a container that never owned the database restarting, refusing writes while the Space is unreachable and during a handover (reads still work), the 503 response, and the production rules for SQLite with a Space and native-only Apple sign-in.
- `python -m tasks.replica boot` ran against a local S3-compatible server (moto) with a stand-in `litestream` that writes to standard output: standard output held only the configuration path, real migrations ran on the first start, and a failed migration exited non-zero. `scripts/upload_database.py` uploaded a migrated database to the same server.
- The Litestream 0.5.19 source confirms the `logging.stderr` and `socket` settings and `litestream sync -wait -socket`. The Dockerfile's checksums match the release's `checksums.txt` (checked in review).
- The full API suite passed on SQLite, including the Dockerfile shutdown test.
- A separate review of the change found that Litestream's restore logs reach standard output, that an early failure could start empty and delete the good copy, and that releasing after a fixed delay could drop the last writes. All three are fixed and covered above.

Not verified: the Docker image build, Litestream itself (this environment could not run the downloaded binary), a real Space, App Platform's deploy overlap and the handover timing on it, `do-connecting-ip`, the iPhone and Mac builds with the `AuthConfig` change, and the PostgreSQL test run (CI covers it).

## Mac app sign-in through the web, December 8, 2026

The released Mac app is signed with Developer ID and cannot use native Sign in with Apple (Apple allows it only for Mac App Store apps), so its button now opens the server's web sign-in in an `ASWebAuthenticationSession` sheet. The server hands back a one-time code, redeemed at `POST /auth/apple/handoff` with the app's secret.

- 4 new tests in `api/tests/test_apple_simulation.py` against the simulated Apple provider: the full Mac flow (no session cookie, the code refused with a wrong secret and after one use), a missing app cookie, a refused account reaching the app as `error=denied`, and a malformed hash. The full API suite passed on SQLite.

Not verified: the Swift change was not compiled here (CI builds both apps), and the sheet, the `com.westley.tasks` callback and Keychain storage were not tried on a Mac against the hosted server.

## Deep think on Mac and iPhone, one approach, December 8, 2026

The Apple apps follow the single deep think design (`/mnt/project-files/deep-think/ui-spec.md`, to land in `docs/deep-think-ui.md`): the Planning setting and every planning phase check are gone, goals, chips, waiting and the completion line are always on, and one conversation sheet (`apple/Tasks/DeepThink.swift`) opens from the project toolbar, the task context menu and swipe, the "Pushed N times" chip, the task detail's Stuck line ("Talk it through", replacing the three Stuck buttons), and the check-in and stuck notifications. Settings renames Morning summary to Daily check-in with Start checks, Stuck and Almost done below it; task detail gains a Waiting on someone toggle.

- macOS (`CODE_SIGNING_ALLOWED=NO`) and iOS Simulator (`CODE_SIGN_IDENTITY=-`) Debug builds succeeded on a Mac with Xcode 27, with no new warnings.
- On a dedicated simulator, `testDeepThinkPlanFromProjectAndUnstickFromTask` passed in light and dark: a plan conversation from the project toolbar through quick replies, the 0 to 10 row and the Plan (4) segment with its dot, leaving one step out and adding 3 tasks, the goal-set line, Added items, Resume deep think; then unstick from the row's chip with a Copy block, and the task detail's Stuck line resuming it. `testGoalNextStepLeadsTodayAndCompletionSaysWhatIsNext` passed.
- These ran against the in-app stub (`-deep-think-stub YES`, scripted replies), because the conversation server (PR #55) had not merged. Mac sheets were captured with `-deep-think-open`, `-deep-think-replies` and `-snapshot-dir`. Screenshots in light and dark: `docs/screenshots/deep-think-*.png`.

Not verified: any conversation against the real server or a real model; the 503 not-set-up path; notification taps routing to the check-in and unstick conversations (no push was sent); the Settings section and task detail on the Mac (no screen capture permission); dictation in the conversation; iPad's two-column sheet; and `testQuickEntryAndPersistence` with its Daily check-in change.

## Deep think always on, with one daily check-in, December 8, 2026

There is no planning phase any more. Every deep think route, tool and follow-up works for everyone, and the morning summary and the check-in are one notification at `summary_time`.

- `GET /planning/settings` answers `{phase: 3}` and `PUT` is accepted and ignored, so 0.5.1 apps show everything; a phase stored earlier turns nothing off (tests in `test_progress.py`, `test_planning.py`, `test_followups.py`).
- The daily check-in at the summary time leads with each goal's next step, names two and counts the rest, adds the day's counts, has no separate summary, stays Passive without goals, is not sent when it has nothing to say or no summary time is set, and never pauses; `checkin_time` and `followups.checkin` are ignored; a summary queued before the change is cancelled.
- Payloads carry `open` (check-in conversation, unstick conversation for the task, the goal, or the task) and `answers` on start checks, in both APNs and Web Push.
- The full API suite passed on SQLite; ruff check and format passed; `docs/openapi.json` regenerated.
- Web unit tests and all 43 browser tests passed against a test backend with these changes. The browser test for "planning off" was removed, since planning can no longer be off. The service worker now shows a passive notification silently.

Not verified: the PostgreSQL test run and `scripts/check_mcp.py` (CI covers both), real APNs or Web Push delivery, and the clients' handling of `open` and `answers`, which the web and Apple work builds. The web service worker still opens the task or Today on a tap until then.

## Deep think conversation server, December 8, 2026

The server side of the in-app deep think conversation: `POST/GET /conversations`, `GET /conversations/{id}`, `POST /conversations/{id}/messages` (202, then poll), `/close` and `/changes/{id}/undo`, migration 0014 (`conversations`, `conversation_messages`, `conversation_changes`, `plan_drafts.task_id`). Plan and check-in conversations open with a model turn; unstick opens with "This has moved N times. What's the hard part?" and its four quick replies, without a model call. The plan lives in a plan draft tied to the conversation and replaced as it changes; `POST /plans/{id}/apply` now moves the task a plan started from into the new goal (item `task`, unless renamed), applies an unstick split by writing the first step onto the stuck task (push count back to 0) and the rest beside it without making a project, and leaves a closing message in the conversation.

- API: 18 new tests in `api/tests/test_conversations.py` with a fake model whose tools call the real API in process with the turn's own credential: the offered tools (no `apply_plan`, no other servers), resume and 200, the scale and quick reply rules, the draft updated in place, the history the model sees (text, scale, changes, undone, current Plan), apply from a project, from a task (task moved in as the final task; renamed item makes a new task), an unstick split in a goal and in Inbox, change summaries, undo of dates, cue, labels, next step, completion of a recurring task (successor removed), a deleted task, a goal's state, undo refused after a later edit, the delete confirm, one turn at a time, close during a turn, ownership, listing with the space filter, stale check-ins, a text-only answer, a failed turn, the restart rule, and 503 without an API key. The conversation tests use a database file, so the background turn and the test's requests have separate connections. Full API suite: 402 passed, 1 skipped on SQLite; 403 passed on a local PostgreSQL 16, where `alembic upgrade head` and `alembic check` were clean. OpenAPI snapshot regenerated.
- A separate review of the diff found and fixed: task ids given as `pc://tasks/task/` refs skipping the delete confirm and the change record, proposing a plan again after Add writing duplicate tasks, a database transaction held open during the model call on PostgreSQL, a close overwritten by a finishing turn, two devices retrying a failed opening at once, a repeated split apply failing, the push count reset reaching clients without a new version, a split renaming a goal's final task, changes of a turn cut off by a restart staying hidden, and an Undo of a changed snooze reporting success.

Not verified: a real model (no API key here), so the prompts, the reply tool closing the turn in the real SDK runner and the time a turn takes are untested; the web and Apple clients, which are other workstreams. A restored deleted task comes back without its links. Two requests that open a conversation for the same target at the same moment can create two. Pressing Add while the assistant is updating the same plan can lose one of the two writes. Conversations use their own fixed tool list, so `AGENT_BLOCKED_TOOLS` (which by default blocks tools a conversation needs) does not apply to them.

## Mac main window in the Todoist layout, December 8, 2026

The Mac window is drawn by hand instead of with a split view (`apple/Tasks/MainWindow.swift`): a warm sidebar running full height under the traffic lights with Add task, Search, the views with colored icons and counts, projects, lists and labels; a large title with the task count; Overdue and per-day sections with hairlines; priority-tinted round checkboxes; dates colored by distance (overdue red, today green, tomorrow orange, this week purple); the project at the right of each row; and "+ Add task" at the end of the list. Within a day, tasks with a time now come first in time order. Command-N and Command-F move to the top bar while the sidebar is hidden. Signed-in launches show the window's own color while the saved session loads, instead of the sign-in card; the first sign-in offers the hosted server.

- macOS (`CODE_SIGNING_ALLOWED=NO`) and iOS Simulator (`CODE_SIGN_IDENTITY=-`) Debug builds succeeded.
- Screenshots against a temporary backend with sample data, in light and dark: `docs/screenshots/main-window-mac-{today,upcoming,project}-{light,dark}.png` and `main-window-iphone-today-{light,dark}.png`. The Mac shots use the new `-open-list` and `-sidebar hidden` launch arguments.
- Five signed-in Mac launches, captured about 15 times each in the first seconds, never showed the sign-in card.
- `testListKeepsCheckedItemsUntilUncheckAll` passed on a dedicated simulator, including Add heading and the sign-in card with the hosted server prefilled.

Not verified: clicking a task to open the detail sheet, hover buttons beyond one capture where the pointer happened to rest on a row, Command-N, Command-F and Control-Command-S on the Mac (no input control was available), the first-run sign-in card on the Mac, and the full iOS UI test suite.

## Add task composer on macOS and iOS, December 8, 2026

The add task sheet on Mac and iPhone was a stock settings form. It is now a composer like the web's quick add: a large name field, a description line, chips for date, priority, reminder (once there is a time), labels and checklist, and the project and heading in the footer. The server's reading of the name fills the chips as you type, and the words it picked out are tinted in the name itself, as in Todoist (the date in its chip's color, priority red, labels purple, projects blue, reminders orange). The name is a platform text view (`NameField.swift`) so the tints stay under the right words when the name wraps; a tint drawn behind a SwiftUI field drifted on the second line. "Keep text as typed" saves the name as written. Empty checklist items are dropped instead of blocking the save. The edit form it replaced was no longer used: existing tasks open in the task view.

- macOS and iOS Simulator builds on a Mac with Xcode 27.
- The Mac app, driven by hand against a backend on current `dev` with a temporary database, in light and dark appearance: the name has focus when the sheet opens; "Eat chips tomorrow at 7am p1 @snacks !10m before and then call the plumber about the kitchen sink" wrapped onto two lines with the five detected phrases tinted in place, and saved as "Eat chips and then call the plumber about the kitchen sink" for tomorrow at 7:00 with priority 1, a 10 minute reminder and the label; checklist items take focus when added and Return adds the next one; Escape closes the sheet; the date popover's quick choices, calendar, time and repeat.
- iPhone UI tests on a dedicated simulator: `testQuickEntryAndPersistence` (light and dark) and `testListKeepsCheckedItemsUntilUncheckAll` passed. The quick entry test attaches a screenshot of the composer; a run with a name long enough to wrap showed the tints in place.

Not verified: iPad, and Dynamic Type sizes other than the default.

## Project and list icons, December 9, 2026

A project or list can show an icon from a fixed set of 59 (`Icon` in `api/tasks/schemas.py`) in its color, in place of its # or progress pie. The icon is a nullable `icon` on projects (migration 0015); `PATCH` with `icon: null` puts the default mark back. `create_project` and `update_project` take `icon` (an empty string clears it). Each app draws the names with its own icons: Lucide on web (`web/src/projectIcons.ts`), SF Symbols on Apple (`ProjectIcon` in `Models.swift`). The project editor on web, Mac and iPhone has an Icon grid under Color: Default first, then every icon in the chosen color. A list with an icon still shows its pie in its page header, beside the item count.

- API tests: icons on create and edit, other edits keep the icon, null clears it, unknown names are refused; MCP set and clear; the migration test reaches 0015. Full suite passed.
- Web build and unit tests, including a test that the web catalog matches the API's names in order.
- The web app against a temporary backend, in light, dark and at phone width: picking an icon and Default in the editor saves and clears it on the server, arrow keys move the choice, lists with an icon keep the pie in the header.
- macOS and iOS Simulator Debug builds. Against a temporary backend with four projects (three with icons) and two lists (one with an icon), the Mac app was shot in light and dark with `-open-list` and the new `-edit-project`: the sidebar, the Groceries header with its pie beside the count, and the editors for Home renovation and Groceries. All 59 SF Symbols draw. On iPhone the Browse list, a list page, and the editor with an icon and with Default were checked in light and dark, and choosing an icon and then Default in the editor saved and cleared it on the server. A project without an icon now draws # as the `number` symbol, so it sizes like the icons in iPhone list rows, and the list page's icon and pie sit inside the toolbar capsule with room at its edge.

Not verified: the Apple UI tests, saving from the Mac editor (the same view as on iPhone), iPad, and the icons in web menus, quick add and task detail by eye (same component as the sidebar); the browser test suite.
## Note links in task descriptions on Mac and iPhone, December 9, 2026

Task descriptions on Mac and iPhone now show a Linked section under the description, like the web's (`Linked` in `web/src/pieces.tsx`). It finds `[[note:id|Title]]`, `[[task:id]]` and `[[project:id]]` links and `![[note:id]]` embeds with the same pattern and type owners as `findShortRefs`; other `[[wikilinks]]` stay plain text. Links show as accent-colored rows and embeds as cards. A note opens in Notebook in the browser at `NOTEBOOK_WEB_URL/#note/<id>`; the apps get that address from the new `GET /api/v1/open?ref=<pc:// ref>`, which returns `{ref, url}` from the same `url_for` that fills link addresses, and 404 with "No app is set up to open this link" when `NOTEBOOK_WEB_URL` is not set. A task link shows that task in the same view after saving the current one; a project link closes the task and shows the project, changing space first when the project is in the other one. Leaving a field now saves to the task the fields were loaded from, so switching tasks (Previous, Next or a link) never writes one task's text into another. A link without a label shows the task or project name, or `type/id` for a note.

- API tests on SQLite (`tests/test_links.py`: open for a note, own task, unknown app, not a ref, and a note with no Notebook address); `ruff check` and `ruff format --check`; `docs/openapi.json` regenerated.
- macOS and iOS Simulator builds in CI (`apple` job).

Not verified: tapping a link in a running Mac or iPhone app, how the section looks in light and dark, embeds showing a live preview of the note (the web's `PcEmbed` card; the apps show the title and "Note" instead), and VoiceOver reading of the section.
## Flesh out kept to its own task, December 9, 2026

A first attempt to run Flesh out against the real model on the owner's Mac (current `dev`, temporary database, port 8011) stopped before any run: the Mac's `api/.env` has no `ANTHROPIC_API_KEY`, so `GET /api/v1/agent` reported it unavailable. Reading the code for that run found two problems, fixed here:

- Flesh out was offered `create_tasks`, `reopen_task` and `propose_plan`, which `AGENT_BLOCKED_TOOLS` missed, and `update_task`, `link_item` and `unlink_item` accepted any task. Only the prompt kept it on its task. Now, of this app's own tools that change something, it gets only those three, whatever `AGENT_BLOCKED_TOOLS` says, and a call naming another task or a project is refused and recorded on the run. The three missed tools are also in the default block list. `update_task` is also refused when it would complete, reopen (`undo`) or move the task to another project, heading or space, because those change other records: a repeating task's next occurrence, or a project's next step and final task.
- A server token named by `AGENT_MCP_SERVERS` (such as `NOTEBOOK_TOKEN`) was read only from the process environment, so one kept in `api/.env` beside the API key was ignored and Notebook was called without a token. It is now read from the environment or else from `api/.env`.
- API: 2 new tests in `api/tests/test_agent.py` (the offered tools and the refusals, tokens from the environment and the file).

Not verified: a real model run of Flesh out or the Stuck modes, which still waits for an API key on the Mac; Notebook through the agent.

## Flesh out and Stuck against the real model, December 9, 2026

First runs with the real model (`claude-opus-5-5`) on the owner's Mac, on `dev` at `bd1cb47` (with PR #68), against a temporary database on port 8011:

- Flesh out on a vague task: done in 16 s with a description, 7 checklist steps and an effort guess. Its first `update_task` failed with a 422 (`checklist.0.title: Field required`, a guessed item shape) and the retry worked.
- Flesh out with an instruction on a task with one checked checklist item: done in 14 s with 9 steps; the existing item kept its id and checked state.
- Split, Draft and Time limit on a task due 4 days earlier: done in 11 s, 11 s and 6 s. Split and Draft were accepted; a second accept gave 409.
- No invented deadlines, refusals, step-limit stops or version conflicts, and the own-task guard never had to refuse a call. 20 model calls in all.
- With Notebook in `AGENT_MCP_SERVERS` and Notebook answering 401, the run failed in 1 s (`The agent stopped: HTTPStatusError.`) instead of going on without Notebook.

Fixed here:
- An optional MCP server that refuses the connection, answers 401 or has a bad address is now skipped with a warning. The MCP HTTP client reports those from a background task by cancelling the task waiting on `initialize`, so the old `except Exception` never saw them and the whole run, and Deep think, ended. Each session now opens on its own exit stack, and a failure closes it and raises the real error. Checked against a live server: a refused port, a 401 and a working second server, with only the working ones offered and a clean close.
- A server that accepts the connection and never answers held the run before the model was called, past the 10 minute limit, which covers only the model loop (found on a second Mac run that stopped it at 100 s). Opening a session and listing its tools now has its own limit, `AGENT_CONNECT_TIMEOUT_SECONDS` (10 s), after which the server is skipped. Checked against a live server that never answers: skipped after 10 s, the other servers worked.
- A run that went on without a server said nothing about it, so "no related notes" read as if the notes had been searched. The request now tells the model which servers could not be reached, and the run's summary ends with "Could not reach notebook."
- Accepting a split on an overdue task gave the first step the old, past date. It now gets today in the task's time zone.
- `update_task`'s description now gives the checklist item shape (`{id, title, completed}`, id left out for a new item).
- Prompts: no em dashes (one appeared in a description), one short line after `propose` (Split's summary ran to several paragraphs), and one pair of brackets per gap in drafts (a draft nested them).
- API: 3 new tests in `api/tests/test_agent.py` (a server failing from a background task or never answering is skipped, the summary names unreached servers, this app's own server is still required; an overdue task's first step starts today). The split tests now use a date ahead of the run instead of a fixed one. Full API suite: 414 passed, 1 skipped. OpenAPI snapshot regenerated.

A second real-model run on the Mac at `695889f`, with Notebook configured and answering 401: Flesh out, Split (accepted) and Draft all finished in 8 to 12 s, Notebook was skipped with a warning, the overdue split's first step was due today, the checklist save worked first time, summaries were one sentence, and there were no em dashes or nested brackets.

A third real-model run at `8e246fb`: with Notebook answering 401, Flesh out was done in 12 s; with a local server that never answers, in 27 s including the wait. Both summaries end with "Could not reach notebook." (the model also says so in its own words), and both changed only their own task. Listing tools was then moved inside the same limit.

A separate review of the branch then found and fixed: closing a server that answered initialize and then hung took about 5 minutes (the client's goodbye request and a hung read each wait up to 300 s), so the 10 s limit did not hold; a failed connection is now torn down at once inside its own cancel scope (checked against a local server doing exactly that: skipped in 2 s with a 2 s limit). A cancellation of the run itself that arrived while a connection was failing could be logged as a skipped server and lost; it now propagates (checked). A failure to open this app's own MCP endpoint read as "Stopped after the time limit." with nothing logged; it now says "Could not open the connection to this app's own tools." and is logged. A run with an unreached server and no text from the model now keeps the hard part as its summary.

Not verified: listing tools inside the limit against the real model, and Notebook through the agent, which needs a valid `NOTEBOOK_TOKEN` in `api/.env` on the Mac (Notebook answered 401). Python 3.14 on the Mac and 3.13 here; the hosted image's 3.12 was not tried.

## Same 11 project colors on every platform, December 9, 2026

The Mac and iPhone project editor offered 5 muted colors while the web offered 11. Both now offer the web's 11 (red, orange, yellow, lime, green, teal, sky, blue, purple, magenta, gray), in the same order. On Apple the colors have their own section above Icon and use the icon grid's columns, so each swatch sits over an icon and the colors wrap the way the icons do. A custom color picked on the web still shows first as "Current color". The web swatches are now named for screen readers and on hover.

- Web build and unit tests.
- macOS and iOS Simulator Debug builds. Against a temporary backend, the Mac editor was shot in light and dark for an orange project with the hammer icon and for a project with a custom color (#8b5a2b), which shows "Current color" first and ringed.

Not verified here: the iPhone editor, which waits for simulator access.

## Ad Hoc install from Safari, December 9, 2026

`scripts/apple-release.sh adhoc` exports the iPhone app Ad Hoc and `scripts/publish_adhoc.py` uploads it with an `itms-services` install page to the app's Space, so a registered iPhone installs from Safari without TestFlight. The page sits under a folder nobody can guess, because the build lists device UDIDs, and always offers the newest build.

- Built v0.6.1 (259) from the tag. The app and its notification extension carry "iOS Team Ad Hoc Provisioning Profile" profiles that list the registered iPhone and Mac. The app keeps Sign in with Apple and `aps-environment` production.
- The ipa, both manifests and both pages answer 200 over HTTPS with the right content types. The stable page and manifest are `no-cache`. Listing the bucket anonymously answers 403.
- Ruff check and format on the new script.

Not verified: installing from the page on the iPhone, or push on the installed build.

## Priority and dictated phrases in quick add, December 10, 2026

Quick add now reads priority in words ("Respond to Nelson tomorrow, high priority" sets High and saves "Respond to Nelson"), and the phrases dictation writes: `3 p.m.`, `at 3`, `7 in the morning`, `Monday night`, `in two days`, `in an hour`, `due Friday`, `by tomorrow`, `on the 15th`, `12/15`, `end of week`, `hashtag Work`, `in the Work project`, `with a reminder half an hour before`, and a leading `Remind me to`. Commas and dictation's full stop that went with removed words go too. Spoken priority is read only where the phrase ends, so "Review high priority bugs" and "Mark email as important" keep their words. The server parser (iPhone, Mac, Siri, MCP) and the browser parser follow the same rules; the server's answer now also carries `tokens` (each recognized word with its kind), and the Apple composer uses them to colour priority words as priority and takes the server's tidied title.

- 67 new cases in `api/tests/quick_add_cases.json` (102 in all), run by both `pytest` and `npm run test:unit`. Full API suite: 483 passed, 1 skipped. Web build and unit tests (170).
- About 300 more phrases, realistic titles and dictated sentences, run through both parsers side by side, including a leap-year date: no differences, no exceptions. A separate review found crashes on look-alike letters (`ſ`, `İ`) in the server parser and a handful of titles that lost words; all fixed and covered by cases. Server matching is now ASCII like the browser's.
- Web quick add shot on a phone layout (dark) and desktop (light) against a temporary backend: `tomorrow` and `high priority` highlight, the chips show Tomorrow and P2.
- OpenAPI snapshot regenerated.

Not verified: the Mac and iPhone builds (no Xcode here) and the Apple composer against the new `tokens` field, which is optional so older servers still decode. Bare hours are a guess: `at 1` to `at 6` mean PM, `at 7` to `at 11` AM.
## Sign-in screen cleanup, December 10, 2026

The iPhone sign-in screen is a full-screen page with the Sign in with Apple button at the bottom and the server behind Change. The Mac keeps a card with the same structure.

- Tasks-iOS (Simulator) and Tasks-macOS (signing disabled) built on marvin-01.
- Passed on a dedicated iPhone 18 Pro simulator: testLocalWorkspaceSignInAndSignOut, testEndedSessionReturnsToSignInOnActivation, testSignOutAndRemoveSessionWorkAfterSessionEndsWithPushOn, testQuickEntryAndPersistence.
- iPhone screenshots reviewed in light and dark, signed out and with the server field open, against a local backend offering Apple sign-in.

Not verified: the screen against the hosted server (the test simulator could not resolve its hostname), a real Apple sign-in from this screen, the Mac sign-in window (the Mac build shares the running app's session), and a physical iPhone.
## No "cancelled" alert on the task screen, December 10, 2026

On iPhone the task screen could show "Something needs your attention: cancelled". The Links section loads a task's links in a SwiftUI `.task`, and SwiftUI cancels that work when the view goes away or the task changes before the request returns. `URLSession` then throws `URLError.cancelled`, whose text is "cancelled", and `Store.report` showed it as an alert. `Store.report` now ignores cancellations (`URLError.cancelled` and `CancellationError`), which covers every `store.perform` and `.task` load, including pull to refresh. Deep think's first load ignores them too, so closing it while it opens does not leave "cancelled" behind.

- Read every place that reports an error on Mac and iPhone; all of `store.perform`, the Links sections and pull to refresh go through `Store.report`.

Not verified: reproducing the alert, which depends on timing, and a UI test for it.

## Date scheduler on iPhone and Mac, December 10, 2026

On iPhone the task view's date popover became a sheet with a 300-point calendar floating in empty space. The task view and quick add now share one scheduler, after Todoist's: a field at the top for a typed date or pattern ("every wed 9am", "next fri", "in 3 days"), quick choices (Today, Tomorrow, This weekend, Next week, No date) with their dates, a weekday row and a scrolling list of months that fills the screen, and Time and Repeat at the foot. On iPhone it is a full-height sheet; on iPad and Mac a popover. Typed text is read with the server's quick add rules (`/api/v1/tasks/parse`, the same rules as the web's typed date), and only text that is all date, time and repeat is taken. "Every Wednesday" is a weekly series starting on the next Wednesday. Repeat names say the day they keep ("Every Wednesday", "Every month on the 16th"), in the scheduler and in the task view's date.

- A separate review of the diff for compile and logic problems; its findings (priority or labels in typed text, a server error shown as "Not a date I know", the month range for far dates, a wrong comment) were fixed.
- Built Tasks-macOS and Tasks-iOS on the Mac, then drove the iPhone 18 Pro Simulator (iOS 27.2) in light and dark against a temporary backend with a throwaway UI test: the sheet fills the screen and opens at the chosen month (March 2027 for a task due March 12); "every wed 9am" reads "Wed, Dec 16, 9:00 AM" with "Every Wednesday" under it, and Return saves December 16, 09:00, weekly and closes the sheet; picking December 23 closes the sheet and keeps the weekly repeat. The screenshots showed three problems, now fixed: the typed result wrapped over three lines (the repeat now has its own line in place of the full date), the Time popover's wheel was wider than the popover and cut off "Time zone" and "Remove time", with the calendar showing through the popover, and each month's name sat against the weekday row.

Not verified: the Mac popover by eye (only its build), and iPad. Recurrence is still daily, weekly or monthly, so patterns such as "every weekday" or "every 2 weeks" are not read.

## The web app in the iPhone and Mac apps, December 10, 2026

The iPhone, iPad and Mac apps show the server's web app in a web view (`docs/apple-apps.md`), with sign-in, Siri, Spotlight, notifications and alarms kept native. The app hands its session to the web view with a one-time code (`/auth/web-handoff`). Every page notices a new deploy and reloads when nobody is using it, or offers Reload. The web app took the native main window's look in browsers and in the apps: red accent, warm sidebar with colored view icons and a red Add task, Search in the sidebar, quiet top bar with sort and filter in the ... menu, Todoist-style rows with dates colored by nearness and the project at the right, the iPhone's large title, top-right + and ... group and floating tab bar.

Verified on December 10: API tests (418 passed, 1 skipped), including the handoff (single use, expiry, native credentials only, base path) and the APNs `url`; web build, 107 unit tests (new `appUpdate.test.ts`) and 48 Playwright tests; CI builds of both apps; on a Mac, the five iOS UI tests on a dedicated iPhone 18 Pro simulator (web app shows and follows changes, opening a task from outside, ended session returns to sign-in, Siri intents and Spotlight, the reminders schema); Playwright screenshots of the web desktop and phone layouts beside the native screenshots, light and dark.

Not verified: Sign in with Apple and APNs delivery on a device with the shell; notification taps opening places in the page on a device; the Update ready notice after a real deploy; voice capture's microphone permission in the web view; iPad; the task detail, quick add, settings and dialogs screen by screen in the new look.

## Date scheduler and colored priority flags on the web, December 10, 2026

The iPhone and Mac apps are moving to the web app, so the web now has the native date scheduler (PRs 80 and 85) and colored priority flags (PR 77). The task view, quick add, More dates in the date menu and the multi-select bar share one scheduler (`DatePicker` in `web/src/ui.tsx`, with its words and calendar in `web/src/scheduler.ts`). A field at the top takes a typed date or pattern ("every wed 9am", "next fri", "in 3 days"), read with quick add's rules in `parse.ts`, which runs the server's `quick_add_cases.json`, so it answers at once and offline. The result shows as "Wed, Dec 16, 9:00 AM" with "Every Wednesday" under it, and Enter or a tap sets it; only text that is all date, time and repeat is taken. Below it: Today, Tomorrow, This weekend, Next week and No date with their dates and a check on the current one, a weekday row starting on the browser's first day of the week, a scrolling list of months that opens on the chosen month, and Time and Repeat at the foot. Time opens a panel with Set time and Remove time, and the task's time zone when one task is scheduled; Repeat names the day it keeps. A day, a quick choice or a typed date applies and closes; time and repeat keep it open. It is a popover on wider screens and a full-height sheet on a phone. The task view's date names the repeat too. Priority flags now use the priority colors in every menu: Medium had been drawn in the red accent, Urgent and High in the danger and warning colors, and Normal in the text color.

- Web build, 184 unit tests (new `scheduler.test.ts`) and 49 Playwright tests (a new scheduler test in `scheduling.spec.ts`; the flag colors checked in `context-menu.spec.ts`) against a temporary SQLite backend with local sign-in.
- Playwright screenshots of the scheduler from the task view on desktop and from the task view and quick add on a phone, light and dark, one with the apps' `window.tasksNative` bridge emulated, and of the priority menus on desktop and phone.

Not verified: the scheduler inside the iPhone and Mac apps' web view (only emulated in Chromium), Safari and WebKit, an on-screen keyboard over the sheet, and screen readers.

## List items left out of All tasks, December 10, 2026

All tasks (its rows and its count, on desktop and phone) now leaves out the items of lists. Lists, Today, Upcoming, labels and search still show them, and Completed still holds checked list items.

- Web unit tests (185) and the production build passed. A unit test covers `inAllTasks` and `listIdsOf`.
- `lists.spec.ts` passed against a local backend on a temporary SQLite database. Its new step opens All tasks and checks that the list's items are not there; with the filter removed, that step fails.
- Phone-width screenshots of All tasks in light and dark were reviewed.

Not verified: the iPhone and Mac apps themselves (they show the web app once the web shell ships), and the hosted server.

## Mac title bar and the Personal and Work switch, December 10, 2026

In 0.7.0 a native window-drag strip over the Mac app's web view took clicks meant for the sidebar, so Work did nothing. The strip is gone; the page asks the app to drag or zoom the window for presses in its title bar away from controls. The Mac UI tests now build the app under its own bundle id (`com.westley.tasks.uitesting.macos`), so they no longer change the installed app's saved server or clear its web session, they run without the hardened runtime, which refused the ad hoc signed test bundle, and the script removes the test backend's session from the login keychain before and after each run, since a keychain prompt for the next ad hoc build kept the app from launching. The sign-in card keeps Continue for a typed server while the saved one is still being checked.

- `scripts/test-macos.sh -only-testing:Tasks-macOS-UITests/MacShellTests/testSpaceSwitchChangesSpace` with `Shell.swift` and `native.ts` from 0.7.0 failed with "Clicking Work did not switch spaces".
- The four Mac UI tests passed on the fix: add and complete a task, hide and show the sidebar, the space switch, and dragging the title bar (now a held click and drag; `press(forDuration:thenDragTo:)` sends no mouse down on the Mac).
- The six iOS UI tests passed on a new dedicated simulator after two test fixes: the server field is cleared from its end, and the space switch is found inside the Space group (WebKit on iOS does not report the radios as radio buttons).
- By hand on the iPhone simulator against a temporary backend: Personal and Work, Inbox, Today, Upcoming, All tasks, Completed, a project, a label, quick add with "tomorrow p1 @smoke", complete and restore, the date sheet with a typed date, priority, a new List with items checked off, search, Settings, and sign out and back in all worked. The Settings sheet's title and close button sit under the status bar.

Not verified: the hand smoke pass of the Mac app (screen control was not approved in time), double click to zoom on the Mac, and the hosted server.

## Main flows in the browser, the Mac app and the iPhone app, December 10, 2026

v0.7.0 shipped the apps as web views with a Work switch that did nothing on the Mac, and no test ran the web app the way the apps show it. `web/tests/main-flows.spec.ts` now runs the main flows in three shells: a 1440-pixel desktop browser; the Mac app at its default 1180 by 760 window with `window.tasksNative` = `{platform: "macos", top: "28px"}`; and the iPhone app (iPhone 15 touch and viewport) with `{platform: "ios", top: "env(safe-area-inset-top)"}`, as `apple/Tasks/Shell.swift` sets them. The emulated bridge answers like the app (signIn signs the page in and reloads it, pushState, enablePush, disablePush) and records every call, so the tests check that the page tells the app about sign-out and changed tasks. Every step is a click, or a tap on the iPhone, through the screen. Flows: sign in and out, Personal and Work (and the space kept after a reload), moving between views and hiding the sidebar, adding a task (Return and the Add task button, with typed date and priority), completing and Undo, the date sheet (typed "every wed 9am", then Tomorrow), priority in quick add and the task view, a list with items and its pie, search, settings and the app's notification switch, links the app opens (a task, a task in the other space, a project), and the keyboard on desktop and Mac.

Found and fixed: on the iPhone, the Browse tab did nothing from a view opened in Browse (All tasks, Completed, a project); it only scrolled to the top. It now goes back to Browse, as a tab bar does on iOS.

- 36 new tests (35 run, the keyboard test skips on the iPhone) and the full Playwright suite (84 passed) against a temporary SQLite backend with local sign-in, in Chromium. CI runs all three shells again in WebKit.

Not verified: the native layer itself (the Mac title bar strip, WKWebView's handling of clicks and touches, the real sign-in handoff); those need the apps' UI tests. WebKit was not available here, so the WebKit run is verified only by CI. Some older specs (lists, spaces, a reminders regression) fail when run again on a database that already holds their data from an earlier run; on a fresh database, as in CI, all pass.

## Smarter snooze from notifications, December 11, 2026

Task notifications on Apple devices now offer the next sensible time for the time of day (This evening by day, Tomorrow morning from 17:00, This morning after midnight), chosen by the notification service extension on the device, and Snooze until..., a reply field for a typed time. `POST /api/v1/tasks/{id}/snooze` and the MCP `snooze_task` tool take that `text`, read with the quick add rules. The web task menu gained the same later-today choice.

- API suite (ruff, format check, pytest): 502 passed, 1 skipped, including new tests for twelve typed phrases on a fixed Friday afternoon, unreadable and past times, the 7 day limit, ownership, an explicit time zone and the task's own zone.
- `scripts/check_mcp.py` passed against a temporary backend, with a new typed snooze step and a refused unreadable one, over stdio and HTTP.
- Web build and 189 unit tests passed, including `tests/unit/snooze.test.ts` (later today by hour, the offset across daylight saving time). `tests/integrations.spec.ts` (snooze from the task menu) passed in Chromium. Screenshots of the Snooze menu in light and dark at desktop and phone width were checked.

Not verified: the Apple changes on a device or simulator. Notification actions, the category swap in the service extension and the reply field need a real push (or a simulator push) and were not run; CI builds both apps. Apple Watch double tap. How many actions macOS shows before folding the rest under Options.

## Move and reschedule from notifications, December 11, 2026

Task notifications on Apple devices gained Move to tomorrow and Reschedule... (a reply field for a date), after the snoozes. The daily check-in gained an Add task reply field, which takes quick add text. The server's new `POST /api/v1/tasks/{id}/reschedule` reads the typed date without needing the task's version, and the MCP `reschedule_task` tool calls it. A weekday that is today, with a time that has passed, now means next week, for both snooze and reschedule.

- API suite: 511 passed, 1 skipped. New tests cover seven typed dates on a fixed Friday afternoon, unreadable and past dates, ownership, completed tasks, keeping the time and reminder for a date alone, setting the zone for a typed time, a reminder for a task that had none, and clearing a snooze.
- `scripts/check_mcp.py` passed over stdio and HTTP. It now checks that `snooze_task` and `reschedule_task` are listed, and reschedules a task to "tomorrow 8am".

Not verified: the Apple changes on a device or simulator, because no real push was sent. That covers the new buttons, the reply fields, and the check-in's category swap in the service extension. CI builds both apps.
