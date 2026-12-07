# Deep think in the apps

How the web, macOS and iOS apps show deep think plans (2026-12-07). Keep the three in step with this page. Field names follow the schema thread's contract (migrations 0011 to 0013).

## When it shows
Everything below shows only when `GET /api/v1/planning/settings` returns `phase` 2 or more ("Plans in the app"). Below that the apps look exactly as before. Settings has a Planning choice: History only (0), Goals in Claude (1), Plans in the app (2), Follow-ups (3), saved with `PUT /api/v1/planning/settings {phase}`. The web keeps the last value so a reload does not flash.

## Terms
- **Goal**: a project whose `state` is set (the server sets `active` when an outcome or final task is set on a plain project). Only `active` goals put a next step in Today; `someday` and `dropped` goals show their progress and state on their own page only. A plain project behaves exactly as today.
- **Waiting**: a task with the label `waiting` (any letter case).
- **Next step** of a goal: `next_task_id` if that task is open and not waiting. Otherwise the first open, non-waiting task in project order (tasks without a heading first, then headings by position; inside each, due date, then time, then priority, then created), skipping the final task unless it is the only one left. No next step when nothing is open.
- **Progress** of a goal: over the project's tasks, leaving out a completed recurring task once its next occurrence exists (`successor_id` set). `done` = completed, `total` = all.

## Today
- A group titled **Next steps** comes first, above Overdue and the day group. It holds one row per goal in the shown space(s): that goal's next step, whether or not it has a date.
- Each next-step row is the normal task row, plus a goal line in its meta: target icon, goal name, then ` · ` and the why line when there is one.
- A task shown under Next steps is not repeated in Overdue or the day group.
- Next steps hides while searching, and when no goal has a next step.
- A next step just checked stays in place, shown checked, until its finish animation ends; then the goal's new next step takes its place.
- Reschedule (move overdue to today) includes overdue tasks shown under Next steps.
- Waiting tasks stay out of Today altogether (Next steps, Overdue, the day group, the Today count and the app badge). When any due-today-or-earlier task is waiting, Today ends with a quiet line **"N waiting"** that opens the `waiting` label view. Upcoming, projects, labels and search still show waiting tasks.
- Everything else in Today is unchanged.

## Task rows (every view)
- The **cue** shows as a meta chip with its text (for example "After lunch, I send the NDA").
- The goal's **final task** shows a "Final" chip with a flag icon.
- A task with `push_count` >= 3 that is open shows a muted chip **"Pushed N times"**.

## Project view (goals only)
- Above the task list, under the title: the list pie (same as lists in the sidebar) plus the progress text.
  - Until half are done: **"3 of 9 done"**.
  - From half on, with a final task: **"2 left, then: Submit the return"** where 2 counts open tasks other than the final one.
  - Only the final task open: **"Last step: Submit the return"**.
  - No final task, from half on: **"2 left"**.
  - Everything done: **"All done"**.
- Then, muted, "Done when <outcome>" and "Why <why>" when set. Someday and dropped goals show the state as a small pill after the progress.
- Turning a goal into a list clears its state: a list is never a goal.
- The project editor gets a Goal choice (Not a goal, Active, Someday, Dropped) and, for a goal, "Done when" and "Why" fields. Only changed fields are sent.
- A task's More menu in a goal has **Make next step** and **Make final task** (checked when it already is; choosing again clears it).
- Task detail gets a **Cue** field in the side column.

## Completion line
- Completing a task in a goal replaces the usual "Task completed" toast with one line, using the state after the completion:
  **"<Goal>: 4 of 9 done. Next: <next step title>"**.
  With no next step left: **"<Goal>: 9 of 9 done"**. Completing the final task: **"<Goal>: done"**.
- A recurring task gives way to its next occurrence, as the server does: the finished one stops counting, the new one takes over the goal's next step or final task, and a recurring final task never says done.
- Same toast, same Undo, same 7 seconds as other undoable toasts.

## Stuck
- Shown only for an open task with `push_count` >= 3.
- Task detail gets a **Stuck** section above Flesh out: heading "Stuck", subtitle "Pushed back N times", and three buttons: **Split it**, **Draft the message**, **Set a time limit**. Each starts `POST /tasks/{id}/agent-runs {mode: split|draft|time_limit}` and polls the run. When it is done with a pending proposal the section shows the hard part, then an editable proposal (split: the 2 to 5 step titles; draft: the message text; time limit: minutes) and an editable Cue, with **Discard** (`/reject`) and **Accept** (`/accept` with the edited fields). A pending proposal comes back when the task is opened again. If Accept returns 409 (the task was deleted or done meanwhile) the message shows and the proposal closes. Without the agent on the server, the section says "The agent is not set up on this server."
- Flesh out shows only its own runs (mode `flesh_out` or none).
- The row's More menu gets **Stuck...**, which opens the detail at that section. Only when the task qualifies.

## Not changed
Quick add, voice capture, Upcoming, Inbox, labels and filters. Nothing asks a question during capture.
