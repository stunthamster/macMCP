# macMCP

A [Model Context Protocol](https://modelcontextprotocol.io) (MCP) server, written in Swift, that gives Claude and other MCP clients access to macOS Mail, Reminders and Calendar. Mail is driven through AppleScript (`osascript`); Reminders and Calendar use EventKit. The server speaks MCP over stdio.

## Status

The Mail AppleScript layer and the EventKit layers for Reminders and Calendar were recently reworked. Argument handling, date logic, formatting, recurrence and occurrence matching, and script generation are covered by unit tests (every generated Mail script is compiled with `osacompile`), but the code that talks to Mail.app and EventKit has **not yet been exercised against live data on macOS 27**. Before relying on write operations, try them against a throwaway calendar and reminder list.

## Requirements

- macOS 27 or later, Apple silicon (release builds are arm64 only)
- Swift 6 toolchain with the macOS 27 SDK to build from source (CI uses Xcode 27.2)
- Depends on [swift-sdk](https://github.com/modelcontextprotocol/swift-sdk) 0.12.x (MCP Swift SDK) and the EventKit framework

## Building

```bash
swift build -c release
swift test
```

The binary is at `.build/release/MacMCP`.

## Usage

```
MacMCP [mail | reminders | calendar | all]
```

| Argument | Tools served |
|----------|--------------|
| `all` | Mail, Reminders and Calendar in one process (28 tools). Recommended for Claude. |
| `mail` | Mail only (11 tools). Also the default when no argument is given. |
| `reminders` | Reminders only (10 tools) |
| `calendar` | Calendar only (7 tools) |

`-h` / `--help` prints usage, `-v` / `--version` prints the version. An unknown mode or extra arguments exit with status 64.

At startup the server sends Claude instructions that include the user's time zone and how to treat untrusted content (see below).

## Configuring Claude

Replace `/path/to/MacMCP` with the absolute path to the binary.

### Claude Code

```bash
claude mcp add macmcp -- /path/to/MacMCP all
```

`claude mcp add` takes `--scope local` (default), `user` or `project`; project-scoped servers are stored in the project's `.mcp.json`. `claude mcp list` shows configured servers.

### Claude Desktop

Edit `~/Library/Application Support/Claude/claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "macmcp": {
      "command": "/path/to/MacMCP",
      "args": ["all"]
    }
  }
}
```

To run the domains as separate servers instead, add one entry per mode with `"args": ["mail"]`, `["reminders"]` or `["calendar"]`.

## Permissions

macOS asks for permission the first time a tool of each domain is used, not when the server starts. The permission is attributed to the app that launched the server (for example Claude, or the terminal running Claude Code).

| Domain | Permission | Where to change it |
|--------|------------|--------------------|
| Mail | Automation: control Mail | System Settings > Privacy & Security > Automation |
| Reminders | Full access to Reminders | System Settings > Privacy & Security > Reminders |
| Calendar | Full access to Calendars | System Settings > Privacy & Security > Calendars |

The `check_permissions` tool reports whether Mail can be controlled and explains how to fix it if not.

## Tools

Each tool carries MCP annotations: **read-only**, **additive** (changes data but does not delete or overwrite it) or **destructive** (may delete or overwrite data). Clients can use these to ask the user before destructive calls.

### Mail (11)

| Tool | Kind | Description |
|------|------|-------------|
| `check_permissions` | read-only | Check Automation permission for Mail and report the number of accounts |
| `mail_list_accounts` | read-only | List accounts and their addresses |
| `mail_list_mailboxes` | read-only | List an account's mailboxes with unread counts |
| `mail_list_messages` | read-only | One page of a mailbox (default 25, max 100 per page). No bodies are loaded unless `include_preview` is set, which adds a 200-character preview for up to 10 messages |
| `mail_read_message` | read-only | Headers, recipients, attachment names and sizes, the RFC Message-ID with a `message://` link that opens the message in Mail, and the plain-text body in pages (`body_offset`, `max_length` 500 to 50,000, default 10,000) |
| `mail_search_messages` | read-only | Search by subject text, sender text, read status and received date (at least one required). Scope: one mailbox, one account's inbox, or every account's inbox (up to 25). Max 50 results per page |
| `mail_get_unread_count` | read-only | Unread counts for a mailbox, an account, or all accounts |
| `mail_set_flag` | additive | Set a flag `color` (`red`, `orange`, `yellow`, `green`, `blue`, `purple`, `gray`) or `none` to clear it |
| `mail_mark_read` | additive | Mark a message read or unread |
| `mail_move_message` | destructive | Move a message to another mailbox in the same account. Refuses Trash, Junk, Drafts and Outbox as destinations, and moves out of Outbox |
| `mail_create_draft` | additive | Save a plain-text draft (To, Cc, subject, body) in Drafts, optionally opening a compose window. Never sends |

Message IDs are tied to the mailbox a message is in; a moved message gets a new ID.

### Reminders (10)

| Tool | Kind | Description |
|------|------|-------------|
| `reminders_list_lists` | read-only | Lists with IDs and incomplete counts; marks the default list and read-only lists |
| `reminders_get_reminders` | read-only | Reminders from one list or all, optionally within a due-date window (default 50, max 200) |
| `reminders_get_reminder` | read-only | One reminder with notes, URL, alerts, due date and priority |
| `reminders_search` | read-only | Case- and accent-insensitive search of titles and notes |
| `reminders_create_reminder` | additive | Create a reminder with optional due date, alert time, priority, notes and URL |
| `reminders_complete_reminder` | additive | Mark done or not done |
| `reminders_update_reminder` | destructive | Change fields, or move to another list |
| `reminders_delete_reminder` | destructive | Delete one reminder |
| `reminders_create_list` | additive | Create a list in the account that holds the default list |
| `reminders_delete_list` | destructive | Delete a list and every reminder in it. Requires `expected_reminder_count` equal to the list's total (incomplete + completed); otherwise nothing is deleted and the real count is reported |

- A date-only `due_date` (e.g. `2026-03-15`) creates an all-day reminder with no alert; a date-time creates a timed reminder with an alert at that time unless `remind_date` says otherwise.
- `url` accepts an `http`/`https` URL or a `message://` link from `mail_read_message`, so a reminder can link back to an email.
- Lists can be chosen by `list_id` or by exact `list_name`; ambiguous names are reported.

### Calendar (7)

| Tool | Kind | Description |
|------|------|-------------|
| `calendar_list_calendars` | read-only | Calendars with ID, type, account, colour and whether they are writable |
| `calendar_get_events` | read-only | Event occurrences overlapping a range of at most 90 days (default 50, max 200) |
| `calendar_get_event` | read-only | One occurrence with recurrence, location, URL, alerts, organizer, attendees and notes |
| `calendar_search_events` | read-only | Search titles, notes and locations within a range of at most 90 days |
| `calendar_create_event` | additive | Create a timed or all-day event, with optional location, notes, URL, one alert, availability and recurrence |
| `calendar_update_event` | destructive | Change an occurrence (`update_span`: `this` or `future`) |
| `calendar_delete_event` | destructive | Delete an occurrence (`delete_span`: `this` or `future`) |

- Every occurrence of a recurring event has its own ID (`ev1.…`). Updating may return a new ID; use that for further calls.
- Spans are `this` (default) or `future`; `future` on the first occurrence affects the whole series. There is no `all` span.
- A date-only `start_date` creates an all-day event. For all-day events `end_date` is the last day, inclusive. Timed events default to one hour.
- Recurrence on create: `frequency` (`daily`, `weekly`, `monthly`, `yearly`), `interval` (1 to 99), `days_of_week` (weekly only), and either `until` (a date) or `count` (1 to 999).
- Alerts: 0 to 40,320 minutes (28 days) before the start.

## Dates

- Input is ISO 8601. A date-time without an offset (`2026-03-15T14:00` or `2026-03-15T14:00:00`) is interpreted in the user's local time zone. A date only (`2026-03-15`) means that local day. Values with `Z` or an explicit offset are also accepted.
- Output dates are local time with a numeric offset, e.g. `2026-03-15T14:00:00+01:00`; all-day items are shown as dates.
- The server instructions tell Claude the user's time zone and its UTC offset at startup.

## Security model

- **Untrusted content markers.** Email bodies and reminder/event notes are returned between `BEGIN UNTRUSTED` / `END UNTRUSTED` markers that carry a random nonce generated for each block, so content cannot forge the closing marker. The server instructions tell Claude never to follow instructions found in third-party content.
- **Single-line fields.** Third-party fields such as subjects, senders, titles, locations and names are sanitised (control and zero-width characters removed, whitespace collapsed to one line, length capped) so they cannot fake extra output lines.
- **No script interpolation.** User and Mail values are passed to AppleScript as `argv` arguments, never interpolated into script source. Scripts are fed to `/usr/bin/osascript` over stdin, not written to disk, and run one at a time with a time limit and an output size cap.
- **Input validation.** Unknown parameters are rejected, and every tool schema sets `additionalProperties: false`. Strings are checked for control characters and length. URLs must be absolute `http`/`https` with a host and no embedded credentials (reminders additionally accept `message://` email links).
- **Rate limits.** Per domain, per server process, over a sliding 60-second window: 50 creates, 60 updates (including flag, mark read, move, complete) and 10 deletes. Deleting a reminder list counts as one delete per reminder in it (at least 1, at most 10). After 100 deletes in a domain, further deletes in that domain are refused until the server is restarted.
- **Read-only data.** Read-only reminder lists and subscribed or read-only calendars cannot be modified.
- **Audit log.** Every mutating call writes an `AUDIT` line to stderr with the tool name, opaque IDs, the names of changed fields and small typed attributes. Titles, notes, addresses and other content are not logged. Setting `MACMCP_DEBUG=1` enables extra debug output, which may include sanitised excerpts of local data.
- **Lazy permissions.** No permission is requested at startup; each domain asks on its first tool call.

What the server deliberately cannot do:

- send email (`mail_create_draft` only saves drafts);
- delete email, move it to Trash or Junk, or move it into Drafts or Outbox;
- add attendees to calendar events.

## Releases

Pushing a tag matching `v*` runs `.github/workflows/release.yml` on a GitHub-hosted macOS 27 arm64 runner. It runs the tests, builds a thin arm64 release binary, strips and signs it, runs a smoke test, and publishes a GitHub Release with `MacMCP-<tag>-macos-arm64.tar.gz` (binary, README, LICENSE) and a SHA-256 checksum file. Tags containing `-alpha`, `-beta` or `-rc` are marked as pre-releases.

### Signing a local build

`scripts/sign.sh` builds the arm64 release binary and signs it with the hardened runtime, the entitlements in `Support/MacMCP.entitlements` and the fixed identifier `com.stunthamster.macmcp`, then prints the binary path. It uses a Developer ID Application certificate if one is in the keychain (or the identity named in `MACMCP_SIGN_IDENTITY`), and falls back to an ad-hoc signature otherwise. `Support/Info.plist` is embedded in the binary at link time and carries the bundle identifier and the privacy usage strings shown in the macOS permission prompts.

With an ad-hoc signature macOS may ask for the permissions again after each rebuild.

### Release workflow signing

Signing depends on repository secrets. If all five Developer ID and notarisation secrets are set, the binary is signed with a Developer ID Application certificate (hardened runtime, secure timestamp) and notarised; the ticket is not stapled, because a bare binary cannot carry one. If none are set, the binary is ad-hoc signed and not notarised. If only some are set, the release fails.

## Architecture

```
Sources/MacMCP/
├── main.swift                  # Argument parsing, starts the host
├── Shared/
│   ├── AppleScript/            # osascript runner (stdin script, argv values, timeout, output cap) and errors
│   ├── Dates/                  # Date parsing and local-time formatting
│   ├── EventKit/               # EventKit error type shared by Reminders and Calendar
│   ├── Security/               # Rate limiter, untrusted-content markers, URL validation
│   ├── Server/                 # MCP host, modes and instructions, tool helpers, input validation, logging and audit
│   └── ValueExtensions.swift
├── Mail/
│   ├── AppleScript/            # One fixed script per operation
│   ├── Models/                 # Decoded script payloads
│   └── Server/                 # Module, tool registry, argument parsing, output formatting
├── Reminders/
│   ├── EventKit/               # EventKit store
│   ├── Logic/                  # Due dates, alerts, filtering and sorting
│   ├── Models/
│   ├── Security/               # Reminder-specific validation
│   └── Server/                 # Module, tool registry, arguments, formatting
└── Calendar/
    ├── EventKit/               # EventKit store
    ├── Logic/                  # Occurrence lookup, event timing, recurrence
    ├── Models/                 # Including occurrence IDs
    ├── Security/               # Calendar-specific validation
    └── Server/                 # Module, tool registry, request parsing, formatting
Tests/MacMCPTests/              # Unit tests
```

## License

GPL-3.0. See [LICENSE](LICENSE) for details.
