# Sinks

Always write the Markdown file first, then fan out. The file is the dedup ledger — if a job posts
to Discord but writes no file, the next slot has no way to know the work is done and will post
again every hour.

Sinks are instructed in the **prompt**, not bolted onto `run.sh`, so each job can shape its own
message. Secrets live in `~/.claude/hooks/digest/config.sh` (mode 600, never committed) and are
interpolated into the prompt by the job script.

## Markdown / Obsidian

The default. In the Datadog vault (`~/Obsidian/Datadog`), docs are expected to carry `obsidian-doc`
frontmatter — vault search and Dataview indexes degrade without it. Have the prompt emit:

```yaml
---
type: report
project: <project>
summary: <one line>
status: done
tags: [<tag>]
created: <YYYY-MM-DD>
---
```

Vault layout is PARA (`Areas/`, `Projects/`, `Reference/`, `Archive/`); recurring output belongs
under `Areas/<Topic>/`. Don't write into `Notes/` — it's generated from backlinks.

## Discord

Add to `config.sh`:
```bash
DISCORD_WEBHOOK="https://discord.com/api/webhooks/..."
```

Job script sources config and interpolates, so the URL never lands in a committed file:

```bash
cat <<EOF
...
=== Then post ===
After writing the file, post a short summary to Discord with Bash:

curl -sS -X POST -H 'Content-Type: application/json' \\
  -d "\$(jq -Rn --arg c "<your 1-3 sentence summary>" '{content:\$c}')" \\
  "${DISCORD_WEBHOOK}"

Build the JSON with jq, not string interpolation — digest text contains quotes, newlines and
backticks that will produce invalid JSON otherwise. Discord caps content at 2000 characters, so
summarize rather than pasting the file. If the post fails, say so in your final output; the file
is already written, so the run still counts.
EOF
```

Note the escaping: `\\` and `\$` keep `curl`/`jq` literal inside the heredoc while
`${DISCORD_WEBHOOK}` expands. Test the generated prompt with
`jobs/<name>.sh | grep -A3 curl` before scheduling.

## Todoist

Use the MCP tools (`mcp__todoist__create_tasks`) rather than the REST API — no token to manage, and
writes are small payloads so the `ccr` problem doesn't apply.

Project IDs are stable and listed in the Todoist MCP server description; grab the one you want
from there (or `mcp__todoist__get_projects_list`) and pass it explicitly, otherwise tasks land in
Inbox. Keep the ID in the job script, not here.

**Priority is inverted** in the API: P1 (urgent) = `4`, P4 (normal) = `1`.

Guard against duplicates — a job that creates tasks every run gets unbearable fast:

```
Before creating anything, call mcp__todoist__get_tasks for project <id> and skip any task whose
content already matches. Create at most 3 tasks per run, only for genuinely actionable items —
this runs unattended every day and a noisy task list gets ignored, which defeats the point.
```

## Desktop notification

For "tell me now" jobs, no file needed beyond the ledger:

```bash
osascript -e 'display notification "..." with title "..."'
```

Fails silently with no GUI session logged in, so never rely on it as the only sink.
