# ToDoz AI tools: manage everything in conversation

Status: approved by the owner as a written request (2026-12-19); rulings below are mine and listed for review.

## Why

The server's AI endpoint (`/mcp`) can only add, list and complete tasks. An assistant in a real conversation also has to
fix, move, reschedule, reopen and delete tasks, look at what is already done, and tidy projects, sections and labels.
The data layer (`server/lib/model.dart`) already does all of this for the REST API; this work exposes it to assistants
and makes the answers readable (names, not only ids).

## Goals

- Tasks: `get_task`, `update_task`, `delete_task`, `reopen_task`, `bulk_update_tasks`, `bulk_delete_tasks`.
- Finding: `list_tasks` gains status (open / completed / all), text search, date presets and ranges, priority,
  section, parent, repeat filters, paging.
- Projects, sections, labels: create / update / delete each, plus `list_sections` and `list_labels`.
- Richer answers: project name, section name, label names, created / updated / completed times, always `is_completed`.
- Read-only tokens still see only the tools that read.

## Non-goals

- No new REST routes, no app changes, no change to how tokens work.
- No comments writing, reminders, filters or sharing tools (comments are read in `get_task`).

## Approaches considered

1. Add the tools inside `mcp.dart` (it grows to about 800 lines).
2. Split: `mcp.dart` keeps the protocol, new `mcp_tools.dart` holds the tools. **Chosen**: the protocol is stable and the
   tools will keep growing; each file has one job.
3. Fewer, broader tools (one `manage_task` with an action field). Rejected: assistants pick the right tool more reliably
   from clear single-purpose names, as the request asked for.

## Rulings (my calls, change any)

- **Delete means the trash.** The apps keep deleted items for 30 days; the tool descriptions say so and carry the
  "destructive" hint so assistants ask first. `delete_project` moves its tasks to the Inbox unless `delete_tasks` is true.
  `delete_label` takes it off its tasks. `delete_section` leaves its tasks without a section.
  `delete_task` deletes subtasks too unless `with_subtasks` is false, then they move up one level.
- **Dates are inclusive.** `due_after` is "on or after", `due_before` is "on or before". "Today" is the date of
  `local_now` when given, else the server's date.
- **Presets** in `when`: `overdue` (open tasks due before today), `today`, `tomorrow`, `next_7_days` (today up to 7 days
  ahead), `no_due_date`.
- **Clearing a field** means passing `null` explicitly (`due_date: null` also clears the time and repeat).
- **Names work as well as ids** for projects, sections and labels. Sections are looked up inside the task's project.
- **Labels**: `labels` replaces the list; `add_labels` and `remove_labels` change it without touching the rest (useful for bulk).
- **Bulk**: at most 50 tasks per call. Every id must exist or nothing changes. Then each task is changed on its own and
  any that fail for their own reasons are reported in `failed`.
- **Order of lists**: open tasks by due date (no date last), then priority; completed tasks newest first. 100 per page,
  `limit` and `offset` to page.
- **Project colours** may be written `#RRGGBB` or as the number the apps store.
- Adding `update_label` needs one small addition to the data layer (`UserModel.updateLabel`).
