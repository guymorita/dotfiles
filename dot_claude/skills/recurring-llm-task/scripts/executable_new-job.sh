#!/usr/bin/env bash
# Scaffold a recurring job: generates jobs/<name>.sh, registers the LaunchAgent, runs a selftest.
#
#   new-job.sh <name> --mode daily-file|weekly-section|interval --outdir "<dir>" \
#              [--days all|weekdays|mon,thu] [--hours 11-17] [--interval 3600]
#
# The generated script is self-contained and meant to be hand-edited: the dedup/backfill plumbing
# is already correct, and the parts you need to fill in are marked FILL IN.

set -euo pipefail

SKILL="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIGEST="$HOME/.claude/hooks/digest"
[[ -x "$DIGEST/run.sh" ]] || { echo "run $SKILL/install-runtime.sh first"; exit 1; }

NAME="${1:?usage: new-job.sh <name> --mode <mode> --outdir <dir>}"; shift
MODE=daily-file; OUTDIR=""; DAYS=all; HOURS=11-17; INTERVAL=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="$2"; shift 2;;
    --outdir) OUTDIR="$2"; shift 2;;
    --days) DAYS="$2"; shift 2;;
    --hours) HOURS="$2"; shift 2;;
    --interval) INTERVAL="$2"; shift 2;;
    *) echo "unknown arg: $1"; exit 1;;
  esac
done
[[ -n "$OUTDIR" || "$MODE" == "interval" ]] || { echo "--outdir required for $MODE"; exit 1; }

JOB="$DIGEST/jobs/$NAME.sh"
[[ -e "$JOB" ]] && { echo "$JOB already exists — edit it instead"; exit 1; }
TODAY=$(/bin/date +%Y-%m-%d)

# Shared header. /bin/date explicitly: homebrew coreutils gnubin shadows BSD date, and GNU date
# has no -v/-j, which kills the generator under set -e and looks like "nothing to do".
header() {
cat <<HDR
#!/usr/bin/env bash
# $NAME — recurring job prompt generator ($MODE).
# Prints a prompt on stdout, or nothing to skip. Run by ~/.claude/hooks/digest/run.sh.
set -euo pipefail
source "\$HOME/.claude/hooks/digest/config.sh"
DATE=/bin/date
OUTDIR="$OUTDIR"
mkdir -p "\$OUTDIR"
HDR
}

# Shared prompt rules. These two exist because headless Claude, blocked on a missing tool, will
# otherwise print "Options: 1... 2... 3... Which do you want?" and exit 0 having written nothing —
# and because an unwritten file means dedup never advances and the failure stays invisible.
rules() {
cat <<'RULES'
HEADLESS RUN — nobody can answer you. Never ask a clarifying question and never stop to present
options; there is no one on the other end and the run dies silently if you do. You MUST finish by
writing the file described below, even if every source failed — in that case replace the normal
sections with "## Blocked" naming the exact error. Never invent facts, names or quotes: a
confident-sounding fabrication is worse than an honest blocked note.
RULES
}

case "$MODE" in

daily-file)
{ header
cat <<HDR

# Backfill: target the OLDEST unwritten day in the trailing week. launchd does not replay slots
# missed while the machine was off, so "today only" quietly loses days.
BACKFILL_DAYS=7
FLOOR="$TODAY"          # never reach back before the job existed
DAYS_FILTER="$DAYS"     # all | weekdays | mon,thu

want_day() {  # \$1=YYYY-MM-DD -> 0 if this weekday is in scope
  [[ "\$DAYS_FILTER" == "all" ]] && return 0
  local dow; dow=\$("\$DATE" -j -f "%Y-%m-%d" "\$1" +%a | tr 'A-Z' 'a-z')
  [[ "\$DAYS_FILTER" == "weekdays" ]] && { [[ "\$dow" =~ ^(mon|tue|wed|thu|fri)\$ ]]; return; }
  [[ ",\$DAYS_FILTER," == *",\$dow,"* ]]
}

target=""
for ((i=BACKFILL_DAYS; i>=1; i--)); do
  day=\$("\$DATE" -v-\${i}d +%Y-%m-%d)
  [[ "\$day" < "\$FLOOR" ]] && continue
  want_day "\$day" || continue
  [[ -f "\$OUTDIR/\${day}.md" ]] && continue
  target="\$day"; break
done
[[ -z "\$target" ]] && exit 0

weekday=\$("\$DATE" -j -f "%Y-%m-%d" "\$target" +%A)
outfile="\$OUTDIR/\${target}.md"

# ---------------- FILL IN: gather facts in bash ----------------
# Deterministic sources belong here, not in Claude's runtime, where a missing tool fails silently.
#   git:    git -C ~/repo log --since="\$target 00:00" --until="\$target 23:59:59" --pretty='- %h %s'
#   slack:  timeout 300 codex exec --skip-git-repo-check "Search Slack ... PLAIN TEXT only"
#   web:    leave to Claude's WebSearch tool below (verified readable headless)
facts=""
# ---------------------------------------------------------------

cat <<EOF
$NAME: Build the report for \${weekday} \${target}. Today is \$("\$DATE" +%A) \$("\$DATE" +%Y-%m-%d);
you are writing up a PAST day, so it is complete — do not describe it as in progress.

$(rules)

=== Pre-gathered facts ===
\${facts:-  (none)}

=== FILL IN: what to produce ===
<what should Claude do with these facts? be concrete about length and structure>

=== Write ===
Write to: \${outfile}
EOF
HDR
} > "$JOB";;

weekly-section)
{ header
cat <<HDR

# Appends one section per day to a weekly file. The heading is the dedup ledger — no separate state.
BACKFILL_DAYS=7
FLOOR="$TODAY"
weekly_for() { echo "\$OUTDIR/\$("\$DATE" -j -f "%Y-%m-%d" "\$1" '+%G-W%V') (\$("\$DATE" -j -f "%Y-%m-%d" "\$1" '+%b')).md"; }

target=""
for ((i=BACKFILL_DAYS; i>=1; i--)); do
  day=\$("\$DATE" -v-\${i}d +%Y-%m-%d)
  [[ "\$day" < "\$FLOOR" ]] && continue
  w=\$(weekly_for "\$day")
  dow=\$("\$DATE" -j -f "%Y-%m-%d" "\$day" +%A)
  [[ -f "\$w" ]] && grep -qF "## \$dow \$day" "\$w" && continue
  target="\$day"; break
done
[[ -z "\$target" ]] && exit 0

weekday=\$("\$DATE" -j -f "%Y-%m-%d" "\$target" +%A)
weekly=\$(weekly_for "\$target")
heading="## \${weekday} \${target}"

# ---------------- FILL IN: gather facts in bash ----------------
facts=""
# ---------------------------------------------------------------

cat <<EOF
$NAME: Build the section for \${weekday} \${target}.

$(rules)

=== Pre-gathered facts ===
\${facts:-  (none)}

=== FILL IN: what to produce ===
<concise themed bullets? 3-6? links inline?>

=== Write ===
APPEND to \${weekly} (create with a title line if missing). Append exactly one section at the end:

\${heading}
- <bullets>

Do not rewrite or reorder existing sections. If every source was empty, still write the section
with "- No recorded activity." so the backfill treats this day as done and stops retrying it.
EOF
HDR
} > "$JOB";;

interval)
{ header
cat <<HDR

# No dedup: this runs every slot. Add your own guard if repeat work is expensive.
# ---------------- FILL IN: gather facts in bash ----------------
facts=""
# ---------------------------------------------------------------

cat <<EOF
$NAME: \$("\$DATE" '+%F %T')

$(rules)

=== Pre-gathered facts ===
\${facts:-  (none)}

=== FILL IN: what to do ===
<what to check, and what to do about it>
EOF
HDR
} > "$JOB";;

*) echo "unknown mode: $MODE (daily-file|weekly-section|interval)"; exit 1;;
esac

chmod +x "$JOB"
echo "wrote $JOB"

if [[ -n "$INTERVAL" ]]; then
  python3 "$SKILL/gen-plist.py" "$NAME" --interval "$INTERVAL"
else
  python3 "$SKILL/gen-plist.py" "$NAME" --hours "$HOURS" --days "$DAYS"
fi

echo
echo "Next:"
echo "  1. edit $JOB — fill in the FILL IN sections"
echo "  2. dry run:  $JOB | head -40"
echo "  3. verify:   $SKILL/smoke-test.sh $NAME"
