# Lineup

A macOS menu bar app for the work in front of you: the open tasks of your Obsidian vault by
priority, your meetings, and the notifications your tools post, in one panel.

- **List**: the tasks with a block in your calendar, soonest first, then the others, highest
  priority first. Check a task off (its note gets `status: done` and `done_at`), raise or lower
  its priority, take its block out of the calendar, or hide it: a hidden task leaves the list
  and is never planned, until shown again from the folded "Masqués" section. A key opens the
  task's note in Obsidian.
- **Agenda**: today and the next days, from your calendars, with a button to join the video
  call.
- **Plan with Claude** (`⌘P`, or ✨ on a task): Claude proposes a slot and a duration for
  each unscheduled task, highest priority first and before its due date, around your meetings
  and inside your working hours. You review the proposals, untick the ones you do not want,
  pick the calendar, and apply: each becomes an event of its duration, titled with the task key
  alone and linking to its note. The list then shows the task under "Dans l'agenda" until the
  block is over.
- **Search** (`⌘F`): narrows the list and the agenda to what matches every word typed.
- **Notifs**: an inbox any script, CI job, hook or agent posts to with `lineup-notify`, and
  that Claude reads and writes through a local MCP server. The menu bar shows how many are
  unread. See [Notifications](#notifications).
- **Quick add** (`⌘N`): a task note in the vault, with the next free id. Add `@ 14h`,
  `@ demain 10h` or `@ 2026-10-22 09:00` to also block an hour for it in the calendar.

It reads local files and the tools you already use:

| What | Through | Needs |
| --- | --- | --- |
| Tasks | the notes of the vault's tasks folder | access to the folder granted on first launch when it is in `~/Documents` |
| Agenda | macOS Calendar (EventKit) | your calendars added in Calendar; access granted on first launch |
| Planning | the `claude` CLI, print mode | Claude Code installed and signed in |
| Notifications | `~/.config/lineup/inbox.json` | nothing |

### Tasks

One note per task in the tasks folder, named after its id (`tasks/t-042.md`), whose
frontmatter is the source of truth:

```yaml
---
id: T-042
title: "Topic: action (requester)"
status: todo            # todo | doing | waiting | done | dropped
priority: medium        # highest | high | medium | low | lowest
created: 2026-11-19
due:                    # optional, YYYY-MM-DD
done_at:                # set when status becomes done or dropped
sensitive: false
---
```

The list shows the `todo`, `doing` and `waiting` ones and reloads within two seconds of a
change to a note. Lineup edits only the frontmatter lines it changes and leaves the body and
the other keys as they are. A calendar event whose title is a key (`T-042`) is that task's
block. A task with `sensitive: true` shows as its key and a lock: its title is never sent to
the planner nor written to the calendar.

## Install

Requires macOS 14 and the Swift toolchain (Xcode or the Command Line Tools).

```bash
scripts/install.sh --open
```

This builds the app, installs it in `~/Applications/Lineup.app`, links
`~/.local/bin/lineup-notify` to the command line inside it, and launches it. To start it
at login, add it in System Settings › General › Login Items.

## Configure

The first launch writes `~/.config/lineup/config.json`; **Réglages** in the panel opens it.
Every key is optional:

| Key | Default | Meaning |
| --- | --- | --- |
| `vaultPath` | `~/Documents/Vaults/brain` | The Obsidian vault |
| `tasksFolder` | `tasks` | Its folder of task notes |
| `agendaDays` | `3` | Days the agenda shows |
| `refreshMinutes` | `5` | How often the panel refreshes |
| `workdayStart`, `workdayEnd` | `09:00`, `18:30` | Hours the planner fits tasks into, Monday to Friday |
| `planDays` | `5` | Days ahead the planner may use |
| `maxPlanned` | `8` | Most tasks one "plan everything" run takes |
| `planModel` | `sonnet` | Model the planner asks |
| `claudePath` | `~/.local/bin/claude` | Where the `claude` CLI is |

For example:

```json
{
  "vaultPath": "~/Notes/work",
  "agendaDays": 5
}
```

Keys of earlier versions (`jiraSite`, `jql`, `createProjects`...) are ignored.

### How planning works

The app runs `claude -p` with a system prompt of its own, no tools, no MCP server and no
settings, and asks for a structured answer validated against a JSON schema. Claude only sees
the tasks to plan (key, title, priority, status, due date; the key alone for a sensitive one),
the busy slots of the coming days and the
working hours, which keeps a run around 1,500 tokens. The app then checks every proposal itself
(future, weekday, inside working hours, no overlap with a meeting, a block or another
proposal) and lists the ones it dropped and why. Nothing is written until you apply, and then only to the calendar you picked.

## Notifications

The inbox is one JSON file, `~/.config/lineup/inbox.json` (or `$LINEUP_INBOX`). The app,
the command line and the MCP server each change it under a lock, so any number of them can
post at once; the app shows a new notification within two seconds. It keeps the last 500, and
drops the read ones after 14 days.

### From a script

```bash
lineup-notify post "Pipeline main failed" --source ci --level error --url https://… --key main
lineup-notify post "Nightly export done" --body "12,408 rows" --source cron --level success
lineup-notify list            # unread; --all for every one, --json for the raw records
lineup-notify read --all      # or read ID…
lineup-notify dismiss --read  # or dismiss ID…
lineup-notify version         # the installed version
```

`--level` is `info` (the default), `success`, `warning` or `error`. A `--key` makes the posting
replace the earlier one of the same source and key, unread again: a job that reports on every
run leaves one notification, its latest.

### From Claude

`lineup-notify mcp` serves the inbox over MCP on stdin and stdout. It is local and has no
authentication: Claude Code starts it as a child process and nothing listens on the network.
Register it once, from **Réglages › Installer le serveur MCP** in the panel, or from a
terminal:

```bash
lineup-notify install-mcp
```

Both register it with Claude Code for every project (`claude mcp add --scope user inbox`; the
`claudePath` setting says where `claude` is), and, when Claude Desktop is installed, declare it
in `~/Library/Application Support/Claude/claude_desktop_config.json` too, since Claude Desktop's
chat does not read Claude Code's servers. The other servers and settings of that file are kept,
and the file as it was is saved next to it as `claude_desktop_config.json.lineup-backup`.
Restart Claude Desktop to load the server. The menu shows where the server is registered and
the version installed; `lineup-notify version` prints it too.

Claude then has four tools:

| Tool | Does |
| --- | --- |
| `list_notifications` | The newest notifications, unread only by default, with the unread count; `source`, `limit` narrow it |
| `post_notification` | Posts one; `source` defaults to `claude` |
| `mark_read` | Marks `ids`, or `all: true` |
| `dismiss_notifications` | Removes `ids`, or every read one with `all: true` |

So "what's new in my inbox?" works in any session, and so does "tell me in the inbox when the
migration is done". To have Claude Code post on its own when it waits for you, a hook in
`~/.claude/settings.json` is enough:

```json
{
  "hooks": {
    "Notification": [
      { "hooks": [{ "type": "command", "command": "~/.local/bin/lineup-notify post \"Claude Code is waiting\" --source claude-code --key \"$CLAUDE_PROJECT_DIR\" --body \"$CLAUDE_PROJECT_DIR\"" }] }
    ]
  }
}
```

## Develop

```bash
swift build                  # build everything
swift run lineup-checks     # run the checks of LineupCore
swift run lineup-checks --live   # also ask the real claude to plan made-up tasks
swift run Lineup         # run the app without a bundle (no calendar access)
swift run lineup-notify list     # the inbox's command line
```

`LineupCore` holds everything testable: the models, the quick add parser, the configuration,
the task vault, the planner, and the inbox with its MCP server. `lineup-notify` is the
inbox's command line. `Lineup` is the SwiftUI app. The checks are a
plain executable because XCTest and Swift Testing both need Xcode.

## License

[MIT](LICENSE)
