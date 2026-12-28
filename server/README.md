# TaskFlow sync server

One small Dart program on SQLite. It stores each person's tasks separately and merges edits from their devices. It does not serve a website, and apps have no passwords: people are created by you on the server, and a device joins with a one-time pairing code (the only password is for the optional `/admin` page).

## Deploying

The step-by-step guide, including how to keep the server **private** (reachable only from your own devices through Tailscale), is in [`deploy/DEPLOY.md`](deploy/DEPLOY.md). The short version, from `server/deploy`:

```sh
./deploy.sh private                      # or: ./deploy.sh public sync.example.com
sudo tailscale serve --bg 8080           # private mode only
./deploy.sh invite Alice                 # prints a one-time pairing code
```

Without Docker (Debian/Ubuntu): `sudo TASKFLOW_DOMAIN=sync.example.com bash server/deploy/install.sh`, or `sudo TASKFLOW_MODE=private bash server/deploy/install.sh`.

## Add people and pair devices

```text
taskflow_server user add <name>        create a person (no password)
taskflow_server user password <name>   set an admin's email and password for /admin (--email, --remove)
taskflow_server invite <name>          print a pairing code: works once, expires in 10 minutes
taskflow_server user list              people and how much each stores
taskflow_server revoke <name> <id>     sign one device out at once (the app can do this too)
taskflow_server user delete <name> --yes
taskflow_server user admin <name> [--remove]   let a person run the server from the web page (People)
taskflow_server token <name> <label> [--read-only]   a token for a script or an AI assistant
taskflow_server backup <file>          consistent copy, safe while the server runs
taskflow_server serve [--port 8080 --host 127.0.0.1 --trust-proxy]
      [--blobs <folder> --max-file-mb 100 --quota-mb 5120]                attachment files
      [--google-client-id .. --google-client-secret .. --public-url ..]   Google Calendar connection
      [--allow-private-webhooks]                                          webhooks may call addresses on your own network
```

### The People page (admins)

The server is invite-only. Make yourself an admin with `user admin <name>`, sign in at `/app`, and open **People**: add people, make one-time sign-in codes (10 minutes, 1 hour, 1 day or 7 days), see tasks, devices, storage and last activity per person and for the whole server, sign someone out everywhere when they lose a device (ToDoz has no passwords, so a new code is the "forgot password"), rename or delete a person, and download a backup of the whole database. The routes are under `/v1/admin/`. They work only for an admin with a sign-in made on the web page; a script or assistant token is refused even when it belongs to an admin.

The same page is also at **`/admin`**, behind an email and password, so an admin who is signed out everywhere can get back in without the server's command line. Set the password there once with `user password <name> --email <address>` (or `./deploy.sh password <name> <email>`); it is typed at a hidden prompt. Details are in [`DEPLOYMENT.md`](../DEPLOYMENT.md).

The database path is `--db <file>` or the `TASKFLOW_DB` variable (default `data/taskflow.sqlite`).

In the app: Settings, Sync, enter `https://sync.example.com` (or just the name), the code, and a name for the device.

## What else the server does

- **NoteDo for the web** at `/app` (the server's root address goes there): a React page that works only online and reads and writes through the REST API, with nothing kept in the browser except the sign-in. Sign in with a one-time code from `invite <name>` (or the app); the code becomes an API token named "Web browser ..." that you can revoke in the app under Settings, Calendar and integrations, API access. It has lists and a board with drag and drop, Quick Add with a live preview, a **Calendar** (Day, 3 days, Week, Month: drag a task to another time or day, drag its bottom edge to change its duration, click an empty slot to add; keys d, 3, w, m), a task panel that saves as you type, a command palette (Ctrl+K) and keyboard shortcuts (Q add, / search, g then t/i/u/c to go to Today, Inbox, Upcoming, Completed). Turn it off with `serve --no-web`. The source is in `web/` (React, TypeScript, Vite); `python tool/embed_web.py` builds it and embeds the result in the server (`lib/web_assets.dart`, commit it), so the compiled server and the Docker image need no Node. A test fails if the embedded copy is out of date.

- **Attachments** (`/v1/blobs`): content-addressed files, one copy per content, with a per-file limit and a per-person quota. They live in a `blobs` folder beside the database.
- **REST API** (`/v1/...`) with personal API tokens (`tf_...`, created in the app under Settings, Calendar and integrations) for scripts and automations.
- **Webhooks:** outgoing, signed with HMAC-SHA256, retried, and refused for private addresses unless you pass `--allow-private-webhooks`; one incoming signed webhook that creates tasks, with replay protection.
- **Calendar feed:** a secret `/ical/<token>.ics` address with a person's dated tasks, for any calendar app that can subscribe to a link.
- **Google Calendar** (two-way, optional): needs your own Google OAuth client; steps in `deploy/DEPLOY.md`. Tested against a fake Google only.
- **Places and alarms on a task:** REST and the MCP tools (`add_task`, `update_task`, `bulk_create_tasks`, `bulk_update_tasks`) take `location` (`{"name", "lat", "lng", "radius_m": 250, "trigger": "enter"}`, a Google Maps `url` instead of the numbers, or just the `name` of a saved place; `null` removes it), `alert_mode` (`notification` or `alarm`) and `speak_title`. Tasks from before these fields read as `location: null` and `alert_mode: "notification"`. An app that does not know a field is never sent it.
- **Reminders at a time:** REST tasks have `reminders`, a list such as `["30m", "14:00"]`: minutes before the due time, or a time on the due day. Creating or updating a task takes the same list, and it replaces the one the task has. A Quick Add line sets them with `!30 min before`. `place_reminders` works the same way for places: a list of `{"place_id", "trigger"}`, with the saved places at `GET` and `POST /api/v1/places`.
- **Filters, views and files over REST:** `GET` and `POST /api/v1/filters`, `POST` and `DELETE /api/v1/filters/<id>`, and `POST /api/v1/filters/run` with a `query` in the filter language (a wrong query answers with what was not understood). Projects and filters carry `view_options` (layout, grouping, sorting), and projects a `parent_id` (three levels at most). Tasks carry `assignee_id`, which must be a member of the shared project. A comment can carry an `attachment` of `file_name`, `mime_type` and `hash`; the bytes go to `/v1/blobs/<hash>` first, and the same address gives them back to every member of the project. An ordinary API token can read shares but not change who is in them; only the apps and the signed-in web page can.
- **Sharing projects:** invitation codes, roles (owner, admin, member, viewer), assignment, comments and reactions. Shared rows are copied into each member's own space; personal fields (reminders, labels and the like) are not shared.

## Security notes

- The server is the only place your data is readable by someone else. It is **not end-to-end encrypted**: whoever controls the server can read the tasks. Keep the machine to yourself and keep its disk encrypted (SEC-10); if it is a shared host, do not use it.
- Always put HTTPS in front. The apps refuse plain `http://` except to addresses on your own network. The `--trust-proxy` flag makes the server believe `X-Forwarded-For`, so use it **only** behind your own proxy (the Docker and install scripts do).
- Device tokens are random 32-byte values and only a hash is stored, so a copy of the database cannot be used to sign in. Revoking a device takes effect on its next request.
- Pairing is rate limited (5 wrong codes from one address locks it for 15 minutes), sync is rate limited per device, and request bodies are capped.
- The access log records the time, route, status and address but never bodies or tokens.
- To keep it only on a private network (SEC-11) use `./deploy.sh private` with Tailscale (see `deploy/DEPLOY.md`): no port is open to the internet.
- Update at least monthly (SEC-15): `./deploy.sh update` (Docker) or `sudo bash server/deploy/update.sh`.

## Backups

The nightly script keeps 14 copies of the database in `/var/backups/taskflow` (without Docker), plus the attachment files in `blobs/`. With Docker run `./deploy.sh backup`. Copy backups off the machine, ideally encrypted (for example with `age`). Restoring is copying a backup over the database file while the server is stopped.

## Developing the web client

```sh
cd server/web
npm install
npm test            # unit tests of the drag-and-drop, date and task logic
npm run typecheck
npm run dev         # the page on its own port; API calls go to a server on 127.0.0.1:18099
python ../tool/embed_web.py     # build and embed into the server before committing
```

## Developing the server

```sh
dart pub get
dart test
dart run bin/taskflow_server.dart --db data/dev.sqlite serve --port 8080
```

## What has and has not been tested

The server and its security rules have automated tests (store, HTTP API, and the app's sync over real HTTP). The compiled server (`dart build cli`) was started and checked on Windows. Sharing, the REST API, webhooks, attachments and the iCal feed are covered by tests, including two simulated devices over real HTTP. The **Google connection has only been tested against a fake Google.** The **Docker files, `deploy.sh`, install script, systemd unit and Caddy configuration have not been run on a real Linux machine** (`deploy.sh` was only checked against a stubbed `docker`); treat their first run as a test and read the output.
