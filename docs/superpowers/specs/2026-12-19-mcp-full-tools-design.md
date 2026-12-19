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

## Addendum: fewer approvals (bulk reading and writing)

Approved by the owner on 2026-12-19. Assistants ask for approval per tool call, so the goal is to do more per call.

- **`get_workspace_overview`** (read): projects with open-task counts, sections, labels, counts of open / overdue / today /
  Inbox tasks, and with `include_tasks` (`overdue`, `today`, `inbox`) those lists, 50 each.
- **`list_tasks`** gains `task_ids` (fetch exactly these; status defaults to `all`; unknown ids come back as `missing`),
  `project_ids` (any of), `labels` (any of, or all with `match_all`). The single `project_id` and `label` still work and combine with them.
- **New bulk tools**, each up to 50 items: `bulk_create_tasks` (Quick Add lines plus any `update_task` field),
  `bulk_complete_tasks` (`completed: false` reopens), `bulk_create_projects` (a later item may name an earlier one as its
  parent), `bulk_create_labels`. Plain strings are accepted in place of objects.
- **`bulk_update_tasks`** also takes `items: [{task_id, changes}]` so each task can change differently. Label
  set / add / remove and moving projects were already there through `labels`, `add_labels`, `remove_labels` and `project_id`.
- **`project_id: null` means the Inbox** in `update_task` and bulk changes.
- **`atomic: true`** on every bulk write: the first failure undoes everything (`Store.batch`, a transaction that also holds
  back webhook and calendar notices until it succeeds) and the error names the item. Without it, each item stands alone,
  a failed item leaves nothing half-written, and failures are listed under `failed` next to the successes.
- Names keep the `bulk_` prefix of the existing tools instead of a `_bulk` suffix, so connected assistants keep working.
- Not changed: the stdio proxy in `tool/mcp` still exposes only its five original tools.
