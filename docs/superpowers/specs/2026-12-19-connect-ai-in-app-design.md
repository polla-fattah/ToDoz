# Connect an AI assistant, inside the app

Approved by the owner on 2026-12-19.

## Why
Connecting Claude, Gemini or ChatGPT meant making an "API token" (a long key shown once), building an address on a
website, then guessing where to paste it. The owner found the words unclear, the key hard to copy, and the steps
spread over popups and web pages. Everything needed should be in Settings, in plain words.

## Goals
- Settings, Calendar and integrations, top section **Connect an AI assistant** with Claude, Gemini and ChatGPT.
- One screen per assistant: a choice (can it change your tasks, or only look), one button that makes the access, the
  private link with a one-tap **Copy link**, and plain numbered steps for that assistant with a button that opens it.
- Gemini also gets **Copy the command** (the command-line tool, link already inside).
- Connected assistants are listed with **Disconnect**. **Connect again** makes a new link and cancels the old one.
- No server change: uses the existing API-token calls.

## Non-goals
- A Share button (no sharing package in the app; Copy then paste anywhere works). Own call, noted.
- Changing the web client, or the existing "API access" section (kept for scripts).

## Anti-goals
- The words "token", "MCP", "API" on the new screens.
- Making a new access every time a screen is opened: access is made only by the button.
- Showing the full secret link on screen: it shows the start only, copies the whole.

## Approaches
1. **In-app guided screen (chosen).** 2. Only improve the website guide: still two places and a hand-made key.

## Design
- `lib/sync/ai_connect.dart` (pure + tested): `Assistant` (claude, gemini, chatgpt) with label, site and steps;
  `aiLink(Uri base, String secret)`, `geminiCommand(...)`; `AiConnector(AiTokenApi)` with `connected()`,
  `connect(assistant, canChange)` (cancels this assistant's earlier access, makes a new one named `<Label> (AI)`,
  read-only unless canChange) and `disconnect(assistant)`. Other tokens are never touched.
- `lib/ui/ai_connect_screen.dart`: `AiAssistantsSection` (the three buttons and the connected list) and
  `AiConnectScreen`.
- `ServerApi implements AiTokenApi`.
- Website guide (`#connect-ai` in help.html) leads with the in-app way; the address builder stays as the other way.
