---
name: recurring-llm-task
description: Create, install, and verify a recurring headless Claude job on macOS via launchd — a scheduled digest, daily/weekly summary, monitor, or research roundup that runs unattended and writes to Obsidian, Discord, or Todoist. Use this whenever the user wants something to "run every day/week", "on a schedule", "automatically each morning", "in the background", or mentions cron, launchd, LaunchAgents, a recurring digest, or automating a report they currently trigger by hand. Also use when debugging an existing scheduled Claude job that stopped firing or silently produces nothing, since the failure modes here are non-obvious.
---

# Recurring LLM Task

Scheduled headless Claude jobs on macOS. Each job is: **bash pre-gathers facts → Claude
synthesizes → a file gets written → optional extra sinks.**

That shape exists for a reason. A scheduled job has no human to answer questions, no login shell,
and no terminal's permissions. Every part of this skill is a response to a specific way that bites.
Read `references/failure-modes.md` before debugging anything — those failures are hard to guess at
and most present as "it exits 0 and does nothing."

## Architecture

```
LaunchAgent (plist)  →  DigestRunner.app  →  run.sh <job>  →  jobs/<job>.sh  →  claude -p
   when to fire          stable TCC id       shared runtime    prompt gen      the work
```

- **`~/.claude/hooks/digest/run.sh`** — shared runtime. Sets PATH, runs preflight, invokes the job
  script, feeds its stdout to `claude -p`, notifies on failure. Job-agnostic.
- **`~/.claude/hooks/digest/jobs/<name>.sh`** — per job. Gathers facts, prints a prompt to stdout.
  Prints *nothing* to skip (already done today). Owns its own dedup.
- **`~/Applications/DigestRunner.app`** — tiny signed C shim. Only reason it exists: macOS TCC
  keys file-access grants to a binary path, and `claude` auto-updates into a new versioned path
  every week, so a grant on it dies almost immediately. A bundle ID is stable.

## Creating a job

Run the installer first if `~/.claude/hooks/digest/run.sh` doesn't exist (new machine):

```bash
~/.claude/skills/recurring-llm-task/scripts/install-runtime.sh
```

Then scaffold:

```bash
~/.claude/skills/recurring-llm-task/scripts/new-job.sh <name> \
  --mode daily-file|weekly-section|interval \
  --outdir "<where output goes>" \
  [--days all|weekdays|mon,thu] [--hours 11-17] [--interval 3600]
```

This writes the job script and plist, registers the agent, and runs a selftest. Then **edit the
generated `jobs/<name>.sh`** — the scaffold leaves marked sections for what to gather and what to
tell Claude. Finally verify (see below).

### Choosing a mode

| Mode | Dedup ledger | Use for |
|---|---|---|
| `daily-file` | one file per day exists? | a daily/Mon-Thu report — leadership pulse |
| `weekly-section` | `## <Weekday> <date>` heading present in the weekly file? | an ongoing log — daily activity |
| `interval` | none, runs every time | monitors, watchers, anything not date-keyed |

The first two get free 7-day backfill: each run targets the **oldest unwritten day**, so a laptop
that was off for three days fills its gaps as it comes back. This is why the output file matters
so much — the file *is* the ledger. There's no separate state to desync.

### Scheduling

Default to **hourly slots 11:00–17:00**, every day. Not one slot — several, because each run
dedups and later ones become no-ops. On Guy's work laptop, measured activity was 85% at 11:00 and
82% at 16:00 but only 65% at 18:00; a single evening slot lost roughly a day a week. Retry slots
plus backfill are what make it reliable, not picking the perfect hour.

To measure a different machine instead of guessing:
`scripts/laptop-hours.py` builds an hour-of-day histogram from shell history and Claude transcripts.

## Writing the job script

Gather in bash, synthesize in Claude. Anything deterministic — git log, `gh`, `find`, `curl`,
`codex exec` — belongs in bash, embedded into the prompt as plain text. This keeps the fragile part
(tool availability in a headless session) out of Claude's runtime, where it fails silently.

Two rules the prompt must always follow, both learned the hard way:

**State that it's headless.** Blocked on a missing tool, Claude will otherwise print
"Options: 1... 2... 3... Which do you want?" and exit 0. Nobody answers, nothing is written, and
the exit code says success. Say plainly: nobody can answer you, never ask a question, never stop
to present options.

**Require the file to be written even on total failure** — a `## Blocked` section naming the exact
error. If nothing is written, dedup never advances, the job retries forever, and the failure is
invisible in the vault. A visible blocked file is far better than silence.

Also tell it not to invent content. A digest of fabricated quotes attributed to real people is
worse than no digest.

### Sources

| Source | How | Notes |
|---|---|---|
| git / files / `gh` | bash in the job script | timeout `gh`; it hangs |
| Web research | Claude's `WebSearch` tool | verified readable headless |
| Slack | `codex exec` in bash | **not** the Slack MCP — see failure-modes |
| Datadog, Jira, Confluence | MCP tools in the prompt | fine for small payloads |

## Sinks

Always write the file first — it's the dedup ledger — then fan out. See `references/sinks.md` for
Discord webhook and Todoist details. Sinks are instructed in the prompt rather than bolted onto
`run.sh`, so each job can shape its own message.

## Verifying — do not skip this

A terminal run proves nothing. It inherits your PATH and your terminal's file-access grants, so it
succeeds in conditions the scheduled run will never see. This is exactly how two jobs sat dead for
a month while manual runs looked perfect.

```bash
# 1. environment, through the real app bundle
launchctl kickstart -w gui/$(id -u)/com.<user>.selftest

# 2. the honest test: a real calendar slot ~2 min out, then leave it alone
scripts/smoke-test.sh <job-name>
```

`smoke-test.sh` arms a temporary wall-clock slot, waits, reports the outcome, and restores the real
schedule. Even `launchctl kickstart` can inherit the caller's permissions, so a genuine
`StartCalendarInterval` firing is the only airtight proof.

Check afterward: `last exit code = 0`, the output file exists, `~/.claude/logs/digest-failures.log`
is empty.

## Failure surfacing

`run.sh` notifies on every failed run — appends to `~/.claude/logs/digest-failures.log` and fires a
desktop notification. Loud on purpose. A scheduled job nobody watches is a job that rots: there's a
Homebrew git agent on this machine that has failed 342 consecutive times with no log configured and
no one noticing.

Expect occasional noise from transient auth (corp VPN drops, expired tokens). Those self-heal on
the next slot. Failures that repeat across a whole day are real.

## Reference files

- `references/failure-modes.md` — read when a job misbehaves, or before writing a new one. TCC,
  launchd PATH, `ccr` payloads, silent exit-0, zsh word-splitting in plist generation.
- `references/sinks.md` — Discord, Todoist, Obsidian frontmatter conventions.
