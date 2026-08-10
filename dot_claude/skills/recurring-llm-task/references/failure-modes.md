# Failure modes

Every one of these was found the hard way on a job that looked healthy. They share a theme: a
scheduled job runs as a **different principal** than your terminal — different PATH, different
file-access identity, no human attached. Anything verified interactively is unverified.

Diagnostic order when a job "isn't firing":

```bash
launchctl print gui/$(id -u)/<label> | grep -E "runs|last exit code|program"
tail -50 ~/.claude/logs/<job>.log
cat ~/.claude/logs/digest-failures.log
```

`runs = N` with `last exit code = 0` and no output is the *worst* signal — see "silent exit 0".

---

## 1. launchd PATH is nearly empty

launchd gives `PATH=/usr/bin:/bin:/usr/sbin:/sbin` and never sources your login shell. Homebrew
(`/opt/homebrew/bin`) and `~/.local/bin` are absent, so `claude`, `codex`, `gh` and any corp CLI
all vanish.

Managed settings pointing `apiKeyHelper` at a token-minting CLI make this especially nasty: the
helper exits 127, so there's no token, and what you actually see downstream is
`401 Invalid JWT: Not enough segments` → `ConnectionRefused` → exit 1, every run, for weeks. The
error never mentions PATH.

**Fix:** `run.sh` exports a full PATH. Preflight verifies the tools resolve before invoking Claude.

## 2. TCC file access — and why the .app exists

macOS gates `~/Documents`, `~/Desktop`, `~/Downloads`. A launchd agent with no grant behaves
asymmetrically, which makes it easy to misdiagnose:

| Operation on a protected dir | Result |
|---|---|
| create a **new** file | allowed |
| `ls` / `find` / read / **append to existing** | `Operation not permitted` |

So a job writing a fresh file daily half-works, while one appending to a weekly file is hard-blocked.

**Never grant access to the `claude` binary path.** TCC keys grants by path and Claude auto-updates
into `~/.local/share/claude/versions/<n>`, so the grant dies on the next update. The TCC database
accumulates dead rows proving it (`2.1.205`, `2.1.219`, `2.1.220`...). Granting `/bin/bash` is both
too broad and unreliable.

**Fix:** run jobs through a small ad-hoc-signed `.app` whose inner executable is a real Mach-O
(a shell script would attribute to `/bin/bash` instead). The grant lands on the bundle ID and child
processes inherit it. `install-runtime.sh` builds it.

Inspect grants:
```bash
sqlite3 ~/Library/Application\ Support/com.apple.TCC/TCC.db \
  "select service,client,auth_value from access where client like '%DigestRunner%';"
```
`auth_value=2` means allowed.

**Simplest alternative:** keep output outside protected dirs. Moving an Obsidian vault from
`~/Documents/Obsidian` to `~/Obsidian` (symlink back for compatibility) sidesteps TCC entirely.

## 3. Silent exit 0 — the worst one

Headless Claude, blocked on a missing tool, writes:

> Options: 1. You run these searches yourself... 2. ... 3. Skip today. Which do you want?

…and exits **0**. No file, no failure logged, `last exit code = 0`. A job sat like this for weeks
looking perfectly healthy.

**Fix, in the prompt:** say it's headless and nobody can answer; forbid questions and option-lists;
require the output file be written even on total failure, with a `## Blocked` section naming the
error. The written file both advances dedup and makes the failure visible where you'd look.

## 4. `<<ccr:...>>` opaque tool payloads

Large MCP results come back as `<<ccr:8272e0d69acf,string,1.0KB>>` with no tool able to expand them
(`ReadMcpResourceTool` is for MCP resource URIs, not these). It's the harness output compressor, not
a permissions problem, and it hits interactive sessions too. Lowering result limits doesn't help —
it isn't a size threshold.

Measured: **Slack MCP search → wrapped, unusable. Claude's `WebSearch` → readable, fine.**

**Fix for Slack:** pre-gather in bash, embed as plain text.
```bash
slack=$(timeout 300 codex exec --skip-git-repo-check "Search Slack ... return PLAIN TEXT only")
```
Generalizes: if a source returns `ccr` refs, move it out of Claude's runtime into bash.

## 5. Tool-name typos fail quietly

`mcp__codex-apps-proxy____search` (four underscores) vs the real
`mcp__codex-apps-proxy___search` (three) produced 14 "not found" errors and no digest. Prompt-named
tools aren't validated anywhere. Grep the generated prompt for the exact tool name before trusting it.

## 6. zsh doesn't word-split — corrupt plists

Claude Code's Bash tool runs **zsh**. `for h in $hour_list` iterates once with the whole string, so
a heredoc plist generator emits `<integer>11 12 13</integer>`. launchd bootstraps the malformed
plist without complaint; only `plutil -lint` catches it.

**Fix:** generate plists with `python3 plistlib` (`scripts/gen-plist.py`), always `plutil -lint`.

## 7. GNU vs BSD `date`

Homebrew coreutils `gnubin` on PATH shadows `/bin/date`, and GNU date has no `-v`/`-j`. Under
`set -e` the generator dies, prints nothing, and `run.sh` reads that as "nothing to do" — another
silent lost day.

**Fix:** `DATE=/bin/date` explicitly. And in `run.sh`, distinguish generator *crash* (nonzero exit
→ notify) from intentional *skip* (exit 0 + empty stdout).

## 8. Interactive auth can never succeed headless

A corp auth CLI may try to open a browser for OIDC login, or refuse outright when the VPN isn't
connected. A background job can satisfy neither.

Not fixable in the job — which is the real argument for a wide retry window. Spread slots across
hours so the job outlives a VPN gap. These recover on their own; only all-day repetition is real.

## 9. Missed slots are not backfilled by launchd

`StartCalendarInterval` fires on wake from sleep, but a slot missed while the machine is **powered
off** is simply skipped. launchd will not catch up.

**Fix:** application-level backfill — target the oldest unwritten day within a trailing window
rather than assuming "today". Bound it (7 days) so a long vacation doesn't trigger a stampede of
Claude runs.
